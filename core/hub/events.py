"""Bounded SSE fan-out and reactive Strand Event Bus (UNIX domain socket + SSE)."""

import json
import logging
import os
import queue
import socket
import sys
import threading
import time
from collections import OrderedDict
from datetime import datetime, timezone
from typing import Any, Optional

logger = logging.getLogger("knot-hub")

MAX_SSE_SUBSCRIBERS = 128
MAX_STRAND_SUBSCRIBERS = 128
MAX_EVENT_SOCK_CLIENTS = 64

_subscribers_lock = threading.Lock()
_subscribers: "OrderedDict[queue.Queue, None]" = OrderedDict()

_strand_subscribers_lock = threading.Lock()
_strand_subscribers: "OrderedDict[tuple[queue.Queue, Optional[str]], None]" = OrderedDict()

_events_socket_clients_lock = threading.Lock()
_events_socket_clients: "OrderedDict[socket.socket, None]" = OrderedDict()
_events_socket_server: Optional[socket.socket] = None
_events_socket_path: Optional[str] = None
_events_socket_stop_event = threading.Event()


def register_sse_subscriber(sub_queue: queue.Queue) -> None:
    """Register a global SSE subscriber queue with bounded oldest-eviction."""
    with _subscribers_lock:
        while len(_subscribers) >= MAX_SSE_SUBSCRIBERS:
            _subscribers.popitem(last=False)
        _subscribers[sub_queue] = None


def unregister_sse_subscriber(sub_queue: queue.Queue) -> None:
    """Remove a global SSE subscriber queue."""
    with _subscribers_lock:
        _subscribers.pop(sub_queue, None)


def register_strand_subscriber(sub_entry: tuple[queue.Queue, Optional[str]]) -> None:
    """Register a strand SSE subscriber entry with bounded oldest-eviction."""
    with _strand_subscribers_lock:
        while len(_strand_subscribers) >= MAX_STRAND_SUBSCRIBERS:
            _strand_subscribers.popitem(last=False)
        _strand_subscribers[sub_entry] = None


def unregister_strand_subscriber(sub_entry: tuple[queue.Queue, Optional[str]]) -> None:
    """Remove a strand SSE subscriber entry."""
    with _strand_subscribers_lock:
        _strand_subscribers.pop(sub_entry, None)


def _register_socket_client(client: socket.socket) -> None:
    """Add a UNIX domain socket client, evicting and closing the oldest if full."""
    evicted: list[socket.socket] = []
    with _events_socket_clients_lock:
        while len(_events_socket_clients) >= MAX_EVENT_SOCK_CLIENTS:
            old_sock, _ = _events_socket_clients.popitem(last=False)
            evicted.append(old_sock)
        _events_socket_clients[client] = None
    for old_sock in evicted:
        try:
            old_sock.close()
        except OSError as exc:
            sys.stderr.write(f"[knot-hub] Evicted event socket close notice: {exc}\n")


def broadcast_event(event_type: str, data: dict[str, Any]) -> None:
    """Broadcast a JSON event payload to all connected global SSE subscribers."""
    payload = f"event: {event_type}\ndata: {json.dumps(data)}\n\n".encode("utf-8")
    with _subscribers_lock:
        dead: list[queue.Queue] = []
        for sub_queue in list(_subscribers.keys()):
            try:
                sub_queue.put_nowait(payload)
            except queue.Full:
                dead.append(sub_queue)
            except (TypeError, RuntimeError) as exc:
                sys.stderr.write(f"[knot-hub] Dropping failed SSE subscriber: {exc}\n")
                dead.append(sub_queue)
        for item in dead:
            _subscribers.pop(item, None)


def _fanout_strand_sse(payload: dict[str, Any]) -> None:
    sse_line = f"event: {payload['event']}\ndata: {json.dumps(payload)}\n\n".encode("utf-8")
    with _strand_subscribers_lock:
        dead_subs: list[tuple[queue.Queue, Optional[str]]] = []
        for item in list(_strand_subscribers.keys()):
            sub_queue, req_run_id = item
            if req_run_id and req_run_id != payload["run_id"]:
                continue
            try:
                sub_queue.put_nowait(sse_line)
            except queue.Full:
                logger.debug("Strand subscriber queue full, dropping frame")
            except (TypeError, RuntimeError) as exc:
                sys.stderr.write(f"[knot-hub] Dropping failed strand SSE subscriber: {exc}\n")
                dead_subs.append(item)
        for item in dead_subs:
            _strand_subscribers.pop(item, None)


def _fanout_unix_sockets(payload: dict[str, Any]) -> None:
    json_line = (json.dumps(payload) + "\n").encode("utf-8")
    with _events_socket_clients_lock:
        dead_clients: list[socket.socket] = []
        for client_sock in list(_events_socket_clients.keys()):
            try:
                client_sock.sendall(json_line)
            except (BrokenPipeError, ConnectionResetError, OSError) as exc:
                logger.debug("Socket client disconnected during send: %s", exc)
                dead_clients.append(client_sock)
        for dead in dead_clients:
            _events_socket_clients.pop(dead, None)
            try:
                dead.close()
            except OSError as exc:
                sys.stderr.write(f"[knot-hub] Dead client socket close notice: {exc}\n")


def publish_strand_event(event_data: dict[str, Any]) -> dict[str, Any]:
    """Validate and fan out a reactive strand event to SSE and UNIX socket clients."""
    if not isinstance(event_data, dict):
        raise ValueError("Event data must be a dictionary")

    event_type = event_data.get("event")
    if not event_type:
        raise ValueError("Field 'event' is required")

    details = event_data.get("details", {})
    if not isinstance(details, dict):
        details = {"raw": details}

    payload = {
        "run_id": str(event_data.get("run_id", "")),
        "node_id": str(event_data.get("node_id", "unknown")),
        "event": str(event_type),
        "timestamp": event_data.get("timestamp") or datetime.now(timezone.utc).isoformat(),
        "details": details,
    }

    _fanout_strand_sse(payload)
    broadcast_event("strand_event", payload)
    _fanout_unix_sockets(payload)
    return payload


def _events_socket_loop(server_sock: socket.socket) -> None:
    while not _events_socket_stop_event.is_set():
        try:
            client, _ = server_sock.accept()
            _register_socket_client(client)
            try:
                init_line = (
                    json.dumps({"event": "CONNECTED", "time": int(time.time())}) + "\n"
                ).encode("utf-8")
                client.sendall(init_line)
            except OSError as exc:
                sys.stderr.write(f"[knot-hub] Socket handshake write notice: {exc}\n")
        except socket.timeout:
            continue
        except OSError as exc:
            if _events_socket_stop_event.is_set():
                break
            sys.stderr.write(f"[knot-hub] UNIX events socket accept error: {exc}\n")
            time.sleep(0.05)


def start_events_socket_server(sock_path: Optional[str] = None) -> Optional[threading.Thread]:
    """Bind and start the local UNIX domain socket server for strand event streaming."""
    global _events_socket_server, _events_socket_path
    if sock_path is None:
        sock_path = os.environ.get(
            "KNOT_EVENTS_SOCK",
            os.path.expanduser("~/.config/knot/events.sock"),
        )

    _events_socket_path = sock_path
    sock_dir = os.path.dirname(sock_path)
    if sock_dir:
        os.makedirs(sock_dir, exist_ok=True)

    if os.path.exists(sock_path):
        try:
            os.unlink(sock_path)
        except OSError as exc:
            sys.stderr.write(f"[knot-hub] Unlink existing socket notice: {exc}\n")

    try:
        server_sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        server_sock.bind(sock_path)
        server_sock.listen(16)
        server_sock.settimeout(0.5)
        _events_socket_server = server_sock
        _events_socket_stop_event.clear()
    except OSError as exc:
        sys.stderr.write(
            f"Warning: [hub] Failed to bind events UNIX socket at {sock_path}: {exc}\n"
        )
        return None

    thread = threading.Thread(
        target=_events_socket_loop,
        args=(server_sock,),
        daemon=True,
        name="knot-events-socket",
    )
    thread.start()
    return thread


def stop_events_socket_server() -> None:
    """Stop the UNIX domain socket server and close all active client sockets."""
    global _events_socket_server, _events_socket_path
    _events_socket_stop_event.set()
    with _events_socket_clients_lock:
        for client_sock in list(_events_socket_clients.keys()):
            try:
                client_sock.close()
            except OSError as exc:
                sys.stderr.write(f"[knot-hub] Client socket close notice: {exc}\n")
        _events_socket_clients.clear()

    if _events_socket_server is not None:
        try:
            _events_socket_server.close()
        except OSError as exc:
            sys.stderr.write(f"[knot-hub] Events server close notice: {exc}\n")
        _events_socket_server = None

    if _events_socket_path and os.path.exists(_events_socket_path):
        try:
            os.unlink(_events_socket_path)
        except OSError as exc:
            sys.stderr.write(f"[knot-hub] Unlink events socket notice: {exc}\n")
        _events_socket_path = None

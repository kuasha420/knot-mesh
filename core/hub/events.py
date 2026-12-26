"""Bounded global Server-Sent Events (SSE) fan-out."""

import json
import queue
import sys
import threading
from collections import OrderedDict
from typing import Any

MAX_SSE_SUBSCRIBERS = 128

_subscribers_lock = threading.Lock()
_subscribers: "OrderedDict[queue.Queue, None]" = OrderedDict()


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

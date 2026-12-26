"""HTTP GET route handlers and dispatch table for Knot Hub."""

import json
import os
import queue
import socket
import subprocess
import sys
import time
from typing import Any, Callable

from core.hub.events import (
    register_sse_subscriber,
    unregister_sse_subscriber,
)
from core.hub.models import DEFAULT_SWARM_MODEL, get_available_models
from core.hub.onboarding import (
    DEFAULT_PORT,
    REPO_ROOT,
    enrollment_coordinator,
    get_active_swarm_info,
    get_distribution_bundle,
    render_bootstrap_script,
    render_onboarding_html,
)
from core.hub.screen import resolve_hub_attr

QueryDict = dict[str, list[str]]
GetHandlerFn = Callable[[Any, str, QueryDict], None]


def _get_health(handler: Any, _path: str, _query: QueryDict) -> None:
    nodes = handler.db.list_nodes()
    online_nodes = [n for n in nodes if n["status"] == "ONLINE"]
    tasks = handler.db.list_tasks(limit=100)
    handler._send_json({
        "status": "OK",
        "service": "knot-hub",
        "timestamp": int(time.time()),
        "mesh_nodes": len(nodes),
        "online_nodes": len(online_nodes),
        "tasks_queued": sum(1 for t in tasks if t["status"] == "QUEUED"),
        "tasks_active": sum(1 for t in tasks if t["status"] in ("CLAIMED", "RUNNING")),
        "tasks_blocked_dag": sum(1 for t in tasks if t["status"] == "BLOCKED_ON_DEPS"),
        "total_tasks_tracked": len(tasks),
    })


def _get_dist_bundle(handler: Any, _path: str, _query: QueryDict) -> None:
    bundle_fn = resolve_hub_attr("get_distribution_bundle", get_distribution_bundle)
    handler._send_bytes(
        bundle_fn(),
        content_type="application/gzip",
        status_code=200,
        headers={"Content-Disposition": 'attachment; filename="knot-mesh.tar.gz"'},
    )


def _get_dist_deskflow_pem(handler: Any, _path: str, _query: QueryDict) -> None:
    pem_path = os.path.expanduser("~/.config/Deskflow/tls/deskflow.pem")
    if os.path.exists(pem_path):
        try:
            with open(pem_path, "rb") as handle:
                pem_data = handle.read()
            handler._send_bytes(
                pem_data,
                content_type="application/x-pem-file",
                status_code=200,
                headers={"Content-Disposition": 'attachment; filename="deskflow.pem"'},
            )
            return
        except OSError as exc:
            sys.stderr.write(f"[knot-hub] Error reading deskflow.pem: {exc}\n")
    handler._send_error("Deskflow certificate not found on Anchor", 404)


def _send_invalid_token(handler: Any, is_terminal: bool) -> None:
    if is_terminal:
        handler._send_text(
            "#!/usr/bin/env bash\n"
            "echo -e '\\033[1;31m[✗] Error: Invalid or expired Knot pairing token.\\033[0m' >&2\n"
            "echo -e 'Please generate a new invitation on the Anchor using: knot-installer invite' >&2\n"
            "exit 1\n",
            content_type="application/x-sh",
            status_code=404,
        )
        return
    handler._send_html(
        "<!DOCTYPE html><html><head><title>Invalid Token — Knot Swarm</title>"
        "<style>body{background:#0b0f19;color:#f3f4f6;font-family:sans-serif;display:flex;"
        "align-items:center;justify-content:center;height:100vh;margin:0;}"
        ".box{background:#111827;border:1px solid #1f293d;border-radius:12px;padding:32px;"
        "max-width:480px;text-align:center;box-shadow:0 10px 25px rgba(0,0,0,0.5);}"
        "h2{color:#f87171;margin-bottom:12px;}code{background:#030712;padding:4px 8px;"
        "border-radius:6px;color:#38bdf8;font-family:monospace;}</style></head>"
        "<body><div class='box'><h2>Invalid or Expired Pairing Token</h2>"
        "<p>This invitation token does not exist or has expired.</p>"
        "<p style='margin-top:16px;'>Generate a fresh invite on the Swarm Anchor:"
        "<br><br><code>knot-installer invite</code></p></div></body></html>",
        status_code=404,
    )


def _get_join(handler: Any, path: str, _query: QueryDict) -> None:
    raw_token = path.replace("/join/", "", 1).strip()
    if not raw_token:
        handler._send_error("Pairing token required", 400)
        return

    pin = raw_token.split(".")[0].strip()
    coord = resolve_hub_attr("enrollment_coordinator", enrollment_coordinator)
    with coord.lock:
        session = coord.sessions.get(pin)

    ua = handler.headers.get("User-Agent", "").lower()
    accept = handler.headers.get("Accept", "").lower()
    is_terminal = any(t in ua for t in ("curl", "wget", "httpie")) or "application/x-sh" in accept

    if not session or time.time() > session["expires_at"]:
        _send_invalid_token(handler, is_terminal)
        return

    host_hdr = handler.headers.get("Host", "").strip()
    if host_hdr:
        if ":" in host_hdr:
            req_host, req_port_str = host_hdr.split(":", 1)
        else:
            req_host, req_port_str = host_hdr, str(DEFAULT_PORT)
    else:
        req_host = session.get("anchor_ip") or "127.0.0.1"
        req_port_str = str(DEFAULT_PORT)

    swarm_info_fn = resolve_hub_attr("get_active_swarm_info", get_active_swarm_info)
    _, swarm_name = swarm_info_fn()
    render_kwargs = {
        "swarm_name": swarm_name,
        "anchor_host": req_host,
        "anchor_port": req_port_str,
        "token": session["token"],
        "pin": session["pin"],
        "fp_short": session["fingerprint_short"],
    }

    is_browser = not is_terminal and (
        "text/html" in accept or any(b in ua for b in ("mozilla", "chrome", "safari", "webkit"))
    )
    if is_browser:
        html_fn = resolve_hub_attr("render_onboarding_html", render_onboarding_html)
        handler._send_html(html_fn(**render_kwargs), 200)
    else:
        script_fn = resolve_hub_attr("render_bootstrap_script", render_bootstrap_script)
        handler._send_text(script_fn(**render_kwargs), content_type="application/x-sh", status_code=200)


def _get_tasks_list(handler: Any, _path: str, query: QueryDict) -> None:
    status_filter = query.get("status", [None])[0]
    batch_filter = query.get("batch_id", [None])[0]
    limit = int(query.get("limit", [50])[0])
    handler._send_json(
        handler.db.list_tasks(status=status_filter, batch_id=batch_filter, limit=limit)
    )


def _get_tasks_subpath(handler: Any, path: str, _query: QueryDict) -> None:
    if path.startswith("/tasks/batch/"):
        batch_id = path.replace("/tasks/batch/", "", 1).strip()
        handler._send_json(handler.db.get_batch_status(batch_id))
        return
    task_id = path.replace("/tasks/", "", 1).strip()
    task = handler.db.get_task(task_id)
    if task:
        handler._send_json(task)
    else:
        handler._send_error("Task not found", 404)


def _get_nodes(handler: Any, _path: str, _query: QueryDict) -> None:
    handler._send_json(handler.db.list_nodes())


def _get_swarm_models(handler: Any, _path: str, _query: QueryDict) -> None:
    handler._send_json({
        "available_models": get_available_models(),
        "default_model": handler.db.get_setting("default_swarm_model", DEFAULT_SWARM_MODEL),
        "node_models": handler.db.get_all_node_models(),
    })


def _get_topology(handler: Any, _path: str, _query: QueryDict) -> None:
    active_swarm, swarm_name = get_active_swarm_info()
    swarm_dir = os.path.expanduser(f"~/.config/knot/swarms/{active_swarm}")
    topo_path = os.path.join(swarm_dir, "topology.json")
    nodes_dir = os.path.join(swarm_dir, "nodes")

    topo: dict[str, Any] = {
        "swarm_id": active_swarm,
        "swarm_name": swarm_name,
        "anchor": "desktop",
        "screens": [],
        "layout": {},
        "locked": False,
        "nodes": {},
    }
    if os.path.exists(topo_path):
        try:
            with open(topo_path, "r", encoding="utf-8") as handle:
                topo.update(json.load(handle))
        except (OSError, json.JSONDecodeError) as exc:
            sys.stderr.write(f"[knot-hub] Error reading topology {topo_path}: {exc}\n")

    db_nodes = {n["id"]: n for n in handler.db.list_nodes()}
    if os.path.isdir(nodes_dir):
        for fname in sorted(os.listdir(nodes_dir)):
            if not fname.endswith(".json"):
                continue
            fpath = os.path.join(nodes_dir, fname)
            try:
                with open(fpath, "r", encoding="utf-8") as handle:
                    mdata = json.load(handle)
                nid = mdata.get("id") or fname[:-5]
                db_n = db_nodes.get(nid, {})
                topo["nodes"][nid] = {
                    "id": nid,
                    "hostname": mdata.get("hostname", nid),
                    "role": mdata.get("role", "strand"),
                    "display": mdata.get("display", {}),
                    "user": mdata.get("user", ""),
                    "status": db_n.get("status", "unknown"),
                    "ip_hint": mdata.get("ip_hint", db_n.get("ip_hint", "")),
                }
            except (OSError, json.JSONDecodeError) as exc:
                sys.stderr.write(f"[knot-hub] Error reading node manifest {fpath}: {exc}\n")

    anchor_nid = topo.get("anchor")
    if anchor_nid and anchor_nid not in topo["nodes"]:
        topo["nodes"][anchor_nid] = {
            "id": anchor_nid,
            "hostname": socket.gethostname(),
            "role": "anchor",
            "display": {},
            "status": "online",
        }

    if anchor_nid and anchor_nid in topo["nodes"] and not topo["nodes"][anchor_nid].get("display", {}).get("outputs"):
        disp_script = os.path.join(REPO_ROOT, "core/installer/display.sh")
        if os.path.exists(disp_script):
            try:
                res = subprocess.run([disp_script, "--json"], capture_output=True, text=True, timeout=2, check=False)
                if res.returncode == 0:
                    topo["nodes"][anchor_nid]["display"] = json.loads(res.stdout)
            except (OSError, subprocess.SubprocessError, json.JSONDecodeError) as exc:
                sys.stderr.write(f"[knot-hub] Could not auto-populate anchor display: {exc}\n")

    handler._send_json(topo)


def _get_swarm_activity(handler: Any, _path: str, query: QueryDict) -> None:
    raw_timeout = query.get("timeout", query.get("timeout_sec", ["1800"]))[0]
    try:
        timeout = int(raw_timeout)
    except (ValueError, TypeError):
        handler._send_error("Invalid timeout parameter", 400)
        return
    handler._send_json(handler.db.get_swarm_activity(idle_timeout_sec=timeout))


def _get_power_status(handler: Any, _path: str, _query: QueryDict) -> None:
    nodes = handler.db.list_nodes()
    activity = handler.db.get_swarm_activity()
    handler._send_json({
        "swarm_active": activity["active"],
        "activity": activity,
        "nodes": [
            {
                "id": n["id"],
                "hostname": n.get("hostname", n["id"]),
                "status": n["status"],
                "last_heartbeat": n["last_heartbeat"],
                "power": n.get("power", {}),
            }
            for n in nodes
        ],
    })


def _stream_sse_loop(handler: Any, sub_queue: queue.Queue, init_payload: dict[str, Any]) -> None:
    handler.send_response(200)
    handler.send_header("Content-Type", "text/event-stream")
    handler.send_header("Cache-Control", "no-cache")
    handler.send_header("Connection", "keep-alive")
    handler.send_header("Access-Control-Allow-Origin", "*")
    handler.end_headers()

    init_msg = f"event: connected\ndata: {json.dumps(init_payload)}\n\n".encode("utf-8")
    handler.wfile.write(init_msg)
    handler.wfile.flush()
    while True:
        try:
            msg = sub_queue.get(timeout=15.0)
            handler.wfile.write(msg)
            handler.wfile.flush()
        except queue.Empty:
            handler.wfile.write(b": heartbeat\n\n")
            handler.wfile.flush()


def _get_sse_stream(handler: Any, _path: str, _query: QueryDict) -> None:
    sub_queue: queue.Queue = queue.Queue(maxsize=100)
    register_sse_subscriber(sub_queue)
    try:
        _stream_sse_loop(handler, sub_queue, {"time": int(time.time())})
    except (ConnectionResetError, BrokenPipeError, ConnectionAbortedError, TimeoutError, OSError) as exc:
        sys.stderr.write(f"Notice: [hub] SSE subscriber disconnected: {exc}\n")
    finally:
        unregister_sse_subscriber(sub_queue)


GET_ROUTES: dict[str, GetHandlerFn] = {
    "/health": _get_health,
    "/dist/knot-mesh.tar.gz": _get_dist_bundle,
    "/dist/deskflow.pem": _get_dist_deskflow_pem,
    "/tasks": _get_tasks_list,
    "/tasks/list": _get_tasks_list,
    "/nodes": _get_nodes,
    "/swarm/models": _get_swarm_models,
    "/topology": _get_topology,
    "/swarm/activity": _get_swarm_activity,
    "/power/status": _get_power_status,
    "/stream": _get_sse_stream,
    "/events": _get_sse_stream,
}


def dispatch_get(handler: Any, path: str, query: QueryDict) -> None:
    """Dispatch an HTTP GET request to its domain handler or return JSON 404."""
    exact_fn = GET_ROUTES.get(path)
    if exact_fn is not None:
        exact_fn(handler, path, query)
        return

    if path.startswith("/join/"):
        _get_join(handler, path, query)
    elif path.startswith("/tasks/"):
        _get_tasks_subpath(handler, path, query)
    else:
        handler._send_error("Not found", 404)

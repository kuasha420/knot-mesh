"""HTTP POST route handlers and dispatch table for Knot Hub."""

import json
import os
import shutil
import socket
import subprocess
import sys
import time
import uuid
from datetime import datetime, timezone
from typing import Any, Callable

from core.hub.db.tasks import DEFAULT_LEASE_TTL
from core.hub.events import broadcast_event, publish_strand_event
from core.hub.models import DEFAULT_SWARM_MODEL
from core.hub.onboarding import (
    DEFAULT_PORT,
    REPO_ROOT,
    enrollment_coordinator,
    get_active_swarm_info,
)
from core.hub.screen import (
    KNOT_ROOT,
    install_authorized_key,
    recompile_and_restart_deskflow,
    resolve_hub_attr,
    sync_ssh_config,
)

PostHandlerFn = Callable[[Any, str, Any], None]


def _post_strand_event(handler: Any, _path: str, body: Any) -> None:
    if not isinstance(body, dict):
        handler._send_error("Request body must be a JSON object", 400)
        return
    if not body.get("event"):
        handler._send_error("Field 'event' is required", 400)
        return
    try:
        pub_fn = resolve_hub_attr("publish_strand_event", publish_strand_event)
        handler._send_json({"status": "ok", "event": pub_fn(body)}, 200)
    except (ValueError, TypeError, OSError) as exc:
        handler._send_error(f"Failed to publish strand event: {exc}", 500)


def _apply_strand_manifest(
    sreq: dict[str, Any],
    active_swarm: str,
    topo_path: str,
    anchor_id: str,
    placement: str,
) -> None:
    node_id = sreq.get("node_id") or sreq.get("hostname") or "strand"
    nodes_dir = os.path.expanduser(f"~/.config/knot/swarms/{active_swarm}/nodes")
    os.makedirs(nodes_dir, exist_ok=True)
    manifest_data = {
        "id": node_id,
        "hostname": sreq.get("hostname", node_id),
        "role": sreq.get("role", "strand"),
        "user": sreq.get("user", os.environ.get("USER", "knot")),
        "ip_hint": sreq.get("ip_hint", ""),
        "port": sreq.get("port", 22),
        "pubkey": sreq.get("pubkey", ""),
        "display": sreq.get("display", {}),
        "capabilities": sreq.get("capabilities", ["strand"]),
    }
    try:
        with open(os.path.join(nodes_dir, f"{node_id}.json"), "w", encoding="utf-8") as handle:
            json.dump(manifest_data, handle, indent=2)
    except OSError as exc:
        sys.stderr.write(f"[knot-hub] Error writing strand manifest: {exc}\n")

    if manifest_data["pubkey"].strip():
        install_authorized_key(manifest_data["pubkey"].strip())

    if placement in ("left", "right", "above", "below", "up", "down") and os.path.exists(topo_path):
        try:
            norm_p = {"above": "up", "below": "down"}.get(placement, placement)
            opp_p = {"left": "right", "right": "left", "up": "down", "down": "up"}.get(norm_p, "right")
            with open(topo_path, "r", encoding="utf-8") as handle:
                topo_data = json.load(handle)
            topo_data.setdefault("screens", [anchor_id])
            if node_id not in topo_data["screens"]:
                topo_data["screens"].append(node_id)
            layout = topo_data.setdefault("layout", {})
            layout.setdefault(anchor_id, {})[norm_p] = {"node": node_id, "span": [0, 100]}
            layout.setdefault(node_id, {})[opp_p] = {"node": anchor_id, "span": [0, 100]}
            with open(topo_path, "w", encoding="utf-8") as handle:
                json.dump(topo_data, handle, indent=2)
            recompile_and_restart_deskflow(topo_path, nodes_dir, mode="unlocked")
        except (OSError, json.JSONDecodeError) as exc:
            sys.stderr.write(f"[knot-hub] Error auto-updating topology/deskflow: {exc}\n")

    sync_ssh_config()


def _post_enroll_approve(handler: Any, _path: str, body: dict[str, Any]) -> None:
    pin = body.get("pin", "").strip()
    placement = body.get("placement", "left").strip()
    if not pin:
        handler._send_error("Field 'pin' is required", 400)
        return

    active_swarm, _ = get_active_swarm_info()
    topo_path = os.path.expanduser(f"~/.config/knot/swarms/{active_swarm}/topology.json")
    anchor_id = "desktop"
    if os.path.exists(topo_path):
        try:
            with open(topo_path, "r", encoding="utf-8") as handle:
                anchor_id = json.load(handle).get("anchor", "desktop")
        except (OSError, json.JSONDecodeError) as exc:
            sys.stderr.write(f"[knot-hub] Error reading topology {topo_path}: {exc}\n")

    anchor_pubkey = ""
    pub_path = os.path.expanduser("~/.ssh/id_ed25519.pub")
    if os.path.exists(pub_path):
        try:
            with open(pub_path, "r", encoding="utf-8") as handle:
                anchor_pubkey = handle.read().strip()
        except OSError as exc:
            sys.stderr.write(f"[Knot Hub] Failed to read SSH public key at {pub_path}: {exc}\n")

    anchor_meta = {
        "swarm_id": active_swarm,
        "anchor_id": anchor_id,
        "anchor_hostname": socket.gethostname(),
        "anchor_pubkey": anchor_pubkey,
        "hub_port": DEFAULT_PORT,
    }
    coord = resolve_hub_attr("enrollment_coordinator", enrollment_coordinator)
    with coord.lock:
        session = coord.sessions.get(pin)
        sreq = session.get("strand_request") if session else None
    if sreq:
        _apply_strand_manifest(sreq, active_swarm, topo_path, anchor_id, placement)

    ok, msg = coord.approve_enrollment(pin, placement, anchor_meta)
    if ok:
        handler._send_json({"status": "approved", "placement": placement}, 200)
    else:
        handler._send_error(msg, 400)


def _post_enroll(handler: Any, path: str, body: dict[str, Any]) -> None:
    coord = resolve_hub_attr("enrollment_coordinator", enrollment_coordinator)
    if path == "/swarm/enroll/invite":
        expires_in = int(body.get("expires_in", 600))
        session = coord.create_invite(expires_in=expires_in, anchor_ip=body.get("anchor_ip", "").strip())
        handler._send_json(
            {
                "pin": session["pin"],
                "token": session["token"],
                "fingerprint": session["fingerprint"],
                "fingerprint_short": session["fingerprint_short"],
                "expires_in": expires_in,
            },
            201,
        )
        return

    pin = body.get("pin", "").strip()
    if not pin:
        handler._send_error("Field 'pin' is required", 400)
        return

    if path == "/swarm/enroll/rendezvous/wait":
        strand_req = coord.wait_rendezvous(pin, timeout=float(body.get("timeout", 120.0)))
        if strand_req:
            handler._send_json({"status": "connected", "strand": strand_req}, 200)
        else:
            handler._send_json({"status": "timeout"}, 408)
        return

    body["ip_hint"] = body.get("ip_hint") or handler.client_address[0]
    ok, msg, result = coord.join_request(pin, body)
    if ok:
        handler._send_json(result, 200)
    else:
        handler._send_error(msg, 403)


def _post_tasks_create(handler: Any, path: str, body: dict[str, Any]) -> None:
    if path == "/tasks/fanout":
        tasks = body.get("tasks", [])
        if not tasks:
            handler._send_error("Field 'tasks' array is required and cannot be empty", 400)
            return
        res = handler.db.post_fanout(
            tasks=tasks,
            barrier_task=body.get("barrier_task"),
            batch_id=body.get("batch_id"),
        )
        handler._send_json(res, 201)
        return

    prompt = body.get("prompt", "").strip()
    if not prompt:
        handler._send_error("Field 'prompt' is required", 400)
        return
    task = handler.db.post_task(
        title=body.get("title", "").strip() or "Autonomous Swarm Task",
        prompt=prompt,
        target_plane=body.get("target_plane", "any").strip(),
        lease_ttl=int(body.get("lease_ttl", DEFAULT_LEASE_TTL)),
        batch_id=body.get("batch_id"),
        parent_id=body.get("parent_id"),
        dependencies=body.get("dependencies", []),
        meta=body.get("meta", {}),
    )
    handler._send_json(task, 201)


def _post_tasks_lifecycle(handler: Any, path: str, body: dict[str, Any]) -> None:
    if path == "/tasks/claim":
        node_id = body.get("node_id", "").strip()
        if not node_id:
            handler._send_error("Field 'node_id' is required", 400)
            return
        task = handler.db.claim_task(node_id, body.get("capabilities", []))
        handler._send_json(task or {"message": "no matching queued tasks", "task": None}, 200)
        return

    task_id = body.get("task_id", "").strip()
    node_id = body.get("node_id", "").strip()
    if not task_id or not node_id:
        handler._send_error("Fields 'task_id' and 'node_id' are required", 400)
        return

    if path == "/tasks/heartbeat":
        handler._send_json({"ok": handler.db.task_heartbeat(task_id, node_id), "task_id": task_id})
        return

    task = handler.db.complete_task(
        task_id=task_id,
        node_id=node_id,
        status=body.get("status", "COMPLETED").strip(),
        result=body.get("result", ""),
        session_id=body.get("session_id", ""),
        duration_seconds=float(body.get("duration_seconds", 0.0)),
        tokens_used=int(body.get("tokens_used", 0)),
    )
    if task:
        handler._send_json(task, 200)
    else:
        handler._send_error("Failed to record result or task not found", 404)


def _post_node_lifecycle(handler: Any, path: str, body: Any) -> None:
    if not isinstance(body, dict):
        handler._send_error("Request body must be a JSON object", 400)
        return
    raw_node_id = body.get("node_id")
    node_id = raw_node_id.strip() if isinstance(raw_node_id, str) else ""
    if not node_id:
        handler._send_error("Field 'node_id' is required", 400)
        return

    if path in ("/node/remove", "/nodes/remove"):
        deleted = handler.db.delete_node(node_id)
        broadcast_event("node_removed", {"node_id": node_id})
        handler._send_json({"ok": True, "node_id": node_id, "deleted": deleted}, 200)
        return

    if path == "/node/activity":
        activity = body.get("activity", {})
        handler.db.set_node_activity(node_id, activity)
        broadcast_event("node_activity", {"node_id": node_id, "activity": activity})
        handler._send_json({"ok": True}, 200)
        return

    client_ip = (
        handler.client_address[0]
        if hasattr(handler, "client_address") and handler.client_address
        else ""
    )
    resp = handler.db.register_node_heartbeat(
        node_id=node_id,
        hostname=body.get("hostname", "").strip() or node_id,
        capabilities=body.get("capabilities", []),
        agy_ver=body.get("agy_version", ""),
        agy_auth=body.get("agy_auth", ""),
        quota=body.get("quota"),
        power=body.get("power"),
        ip=client_ip,
    )
    handler._send_json(resp, 200)


def _post_swarm_control(handler: Any, path: str, body: dict[str, Any]) -> None:
    if path == "/swarm/wake":
        duration = int(body.get("duration_sec", 3600))
        handler.db._manual_wake_until = int(time.time()) + duration
        broadcast_event("swarm_wake_hold", {"duration_sec": duration, "until": handler.db._manual_wake_until})
        handler._send_json({"ok": True, "manual_wake_until": handler.db._manual_wake_until})
        return

    if path == "/swarm/sleep-allow":
        handler.db._manual_wake_until = 0
        broadcast_event("swarm_wake_released", {})
        handler._send_json({"ok": True, "manual_wake_until": 0})
        return

    model = body.get("model", "").strip()
    if not model:
        handler._send_error("Field 'model' is required", 400)
        return
    node_id = body.get("node_id", "").strip() or None
    apply_to_all = bool(body.get("apply_to_all", False))
    if apply_to_all:
        handler.db.set_all_node_models(model)
    elif node_id:
        handler.db.set_node_model(node_id, model)
    else:
        handler.db.set_setting("default_swarm_model", model)

    default_model = handler.db.get_setting("default_swarm_model", DEFAULT_SWARM_MODEL)
    node_models = handler.db.get_all_node_models()
    payload = {
        "default_model": default_model,
        "node_models": node_models,
        "updated_node": node_id if (node_id and not apply_to_all) else None,
        "model": model,
        "apply_to_all": apply_to_all,
    }
    broadcast_event("model_updated", payload)
    handler._send_json({"ok": True, **payload, "updated_node": node_id}, 200)


def _post_mesh_action(handler: Any, _path: str, body: dict[str, Any]) -> None:
    action = body.get("action", "").strip()
    target = body.get("target", "").strip() or "--all"
    allowed = {
        "restart_kvm": ["knot", "kvm", "restart"],
        "screen_lock": ["knot", "screen", "lock", target],
        "screen_unlock": ["knot", "screen", "unlock", target],
        "screen_status": ["knot", "screen", "status", target],
        "doctor": ["knot", "doctor", target],
    }
    if action not in allowed:
        handler._send_error(f"Unsupported action '{action}'. Allowed: {list(allowed.keys())}", 400)
        return

    cmd = list(allowed[action])
    cmd[0] = shutil.which("knot") or os.path.join(KNOT_ROOT, "bin", "knot")
    try:
        proc = subprocess.run(cmd, capture_output=True, text=True, timeout=45.0, check=False)
        output = proc.stdout + (("\n" + proc.stderr) if proc.stderr else "")
        handler._send_json(
            {"ok": proc.returncode == 0, "action": action, "target": target, "exit_code": proc.returncode, "output": output.strip()},
            200,
        )
    except subprocess.TimeoutExpired:
        handler._send_json(
            {"ok": False, "action": action, "target": target, "exit_code": -1, "output": "Action timed out after 45 seconds"},
            504,
        )
    except OSError as exc:
        handler._send_json(
            {"ok": False, "action": action, "target": target, "exit_code": -1, "output": str(exc)},
            500,
        )


def _post_mesh_exec(handler: Any, _path: str, body: dict[str, Any]) -> None:
    target = (body.get("target") or body.get("node") or "").strip()
    command = body.get("command", "").strip()
    timeout = float(body.get("timeout", 30))
    if not target or not command:
        handler._send_error("Fields 'target' and 'command' are required", 400)
        return

    knot_path = shutil.which("knot") or os.path.join(KNOT_ROOT, "bin", "knot")
    try:
        proc = subprocess.run([knot_path, "exec", target, command], capture_output=True, text=True, timeout=timeout, check=False)
        handler._send_json(
            {"ok": proc.returncode == 0, "target": target, "command": command, "exit_code": proc.returncode, "stdout": proc.stdout, "stderr": proc.stderr},
            200,
        )
    except subprocess.TimeoutExpired:
        handler._send_json(
            {"ok": False, "target": target, "command": command, "exit_code": -1, "stdout": "", "stderr": f"Command timed out after {timeout} seconds on {target}"},
            200,
        )
    except OSError as exc:
        handler._send_json(
            {"ok": False, "target": target, "command": command, "exit_code": -1, "stdout": "", "stderr": str(exc)},
            500,
        )


def _post_projects(handler: Any, _path: str, body: dict[str, Any]) -> None:
    pid = body.get("id", "").strip() or str(uuid.uuid4())
    proj = handler.db.create_project(
        project_id=pid,
        name=body.get("name", pid).strip() or pid,
        description=body.get("description", "").strip(),
        folders=body.get("folders", []),
    )
    handler._send_json(proj, 201)


def _post_council(handler: Any, path: str, body: dict[str, Any]) -> None:
    if path == "/council/threads":
        tid = body.get("id", "").strip() or str(uuid.uuid4())
        res = handler.db.create_council_thread(
            tid,
            body.get("run_id", tid).strip(),
            body.get("title", tid).strip(),
            body.get("body", "").strip(),
            body.get("category", "general").strip(),
            body.get("url", f"knot://mesh/council/{tid}").strip(),
        )
        handler._send_json(res, 201)
        return

    tid = path.replace("/council/threads/", "", 1).replace("/reply", "").strip()
    msg_id = (
        body.get("id", "").strip()
        or f"msg_{datetime.now(timezone.utc).strftime('%Y%m%d_%H%M%S')}_{uuid.uuid4().hex[:6]}"
    )
    run_id = body.get("run_id", tid).strip()
    node_id = body.get("node_id", "desktop").strip()
    status = body.get("status", "PROGRESS").strip()
    res = handler.db.post_council_message(
        msg_id, tid, run_id, node_id, status, body.get("body", "").strip(), body.get("created_at", "").strip()
    )
    try:
        pub_fn = resolve_hub_attr("publish_strand_event", publish_strand_event)
        pub_fn({
            "run_id": run_id,
            "node_id": node_id,
            "event": "ACK",
            "details": {"status": status, "msg_id": msg_id, "thread_id": tid},
        })
    except (ValueError, TypeError, OSError) as exc:
        sys.stderr.write(f"[knot-hub] Failed to publish council reply strand event: {exc}\n")
    handler._send_json(res, 201)


def _post_topology_identify(handler: Any, _path: str, body: Any) -> None:
    if not isinstance(body, dict):
        handler._send_error("Request body must be a JSON object", 400)
        return
    bg = str(body.get("bg", "white")).strip().lower()
    if bg not in ("white", "black", "neon"):
        bg = "white"
    try:
        duration = max(1, min(120, int(body.get("duration", 15))))
    except (ValueError, TypeError):
        handler._send_error("Field 'duration' must be an integer", 400)
        return
    payload = {"bg": bg, "duration": duration, "timestamp": int(time.time())}
    broadcast_event("display_identify", payload)
    handler._send_json({"ok": True, **payload}, 200)


def _post_topology(handler: Any, path: str, body: dict[str, Any]) -> None:
    if path == "/topology/align":
        knot_bin = shutil.which("knot") or os.path.expanduser("~/.local/bin/knot")
        if knot_bin and os.path.exists(knot_bin):
            res = subprocess.run([knot_bin, "topology", "align-internal"], capture_output=True, text=True, check=False)
        else:
            topo_script = os.path.join(REPO_ROOT, "core/modules/topology.sh")
            res = subprocess.run(
                ["bash", "-c", f"source {topo_script} && topology_align_internal"],
                capture_output=True,
                text=True,
                check=False,
            )
        handler._send_json({"ok": res.returncode == 0, "output": res.stdout, "error": res.stderr}, 200 if res.returncode == 0 else 500)
        return

    anchor = body.get("anchor")
    if not anchor:
        handler._send_error("Field 'anchor' is required", 400)
        return
    active_swarm, _ = get_active_swarm_info()
    swarm_dir = os.path.expanduser(f"~/.config/knot/swarms/{active_swarm}")
    topo_path = os.path.join(swarm_dir, "topology.json")
    topo_data = {
        "anchor": anchor,
        "screens": body.get("screens", []),
        "layout": body.get("layout", {}),
        "locked": bool(body.get("locked", False)),
    }
    os.makedirs(os.path.dirname(topo_path), exist_ok=True)
    with open(topo_path, "w", encoding="utf-8") as handle:
        json.dump(topo_data, handle, indent=2)

    recompiled = recompile_and_restart_deskflow(
        topo_path=topo_path,
        nodes_dir=os.path.join(swarm_dir, "nodes"),
        mode="locked" if topo_data["locked"] else "unlocked",
        restart_stripd=True,
    )
    broadcast_event("topology_updated", topo_data)
    handler._send_json({"ok": True, "recompiled": recompiled, "topology": topo_data})


POST_ROUTES: dict[str, PostHandlerFn] = {
    "/strand/event": _post_strand_event,
    "/strand/events": _post_strand_event,
    "/swarm/enroll/invite": _post_enroll,
    "/swarm/enroll/rendezvous/wait": _post_enroll,
    "/swarm/enroll/join": _post_enroll,
    "/swarm/enroll/approve": _post_enroll_approve,
    "/tasks/post": _post_tasks_create,
    "/tasks/fanout": _post_tasks_create,
    "/tasks/claim": _post_tasks_lifecycle,
    "/tasks/heartbeat": _post_tasks_lifecycle,
    "/tasks/result": _post_tasks_lifecycle,
    "/node/heartbeat": _post_node_lifecycle,
    "/node/remove": _post_node_lifecycle,
    "/nodes/remove": _post_node_lifecycle,
    "/node/activity": _post_node_lifecycle,
    "/swarm/wake": _post_swarm_control,
    "/swarm/sleep-allow": _post_swarm_control,
    "/swarm/model": _post_swarm_control,
    "/mesh/action": _post_mesh_action,
    "/mesh/exec": _post_mesh_exec,
    "/projects": _post_projects,
    "/council/threads": _post_council,
    "/topology": _post_topology,
    "/topology/align": _post_topology,
    "/topology/identify": _post_topology_identify,
}


def dispatch_post(handler: Any, path: str, body: Any) -> None:
    """Dispatch an HTTP POST request to its domain handler."""
    exact_fn = POST_ROUTES.get(path)
    if exact_fn is not None:
        exact_fn(handler, path, body)
        return
    if path.startswith("/council/threads/") and path.endswith("/reply"):
        _post_council(handler, path, body)
    else:
        handler._send_error("Not found", 404)

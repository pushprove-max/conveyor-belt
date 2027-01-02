# SPDX-License-Identifier: Apache-2.0
"""Interactive Antigravity delivery. All state transitions hold claim.lock."""
import hashlib
import json
import os
import sys
import time
from pathlib import Path

from ..snapshot import wakes
from ..snapshot.facts import writeatomic
from ..snapshot.procs import started
from ..snapshot.timesplan import bashq
from . import common, common_claim, delivery, step
from .context import owner_rules_update


def _save(name, data):
    if not writeatomic(os.path.join(common.FD, name), json.dumps(data)):
        raise OSError(f"Could not save {name}")


def _generation():
    return wakes.generation(os.stat(common.MARK))


def begin(sid):
    now = int(time.time())
    lease = {"session": sid, "mark": _generation(), "generation": str(time.time_ns()), "activity": now,
             "heartbeat": now, "state": "DEGRADED", "repaired": False, "repaired_consumer": None}
    _save("delivery.json", lease)
    return lease


def current(sid):
    lease = wakes.read(common.FD, "delivery.json")
    if lease and lease["session"] == sid and common.marked() == sid and lease["mark"] == _generation():
        return lease
    return None


def _status(lease, now):
    return wakes.evaluate(common.FD, lease, now)


def _activity(lease, prompt, now):
    if prompt:
        digest = hashlib.sha256(prompt.encode()).hexdigest()
        if digest != lease.get("input"):
            if lease["state"] == "EXPIRED":
                lease = begin(lease["session"])
            lease.update(activity=now, input=digest, repaired=False, repaired_consumer=None)
    return lease


def _command(lease):
    return (f"CONVEYOR_FOREMAN_GENERATION={lease['generation']} bash {bashq(common.ENGINE)} "
            f"foreman wait --session {lease['session']}")


def _consumer_id(consumer):
    pid, birth = consumer.get("pid"), consumer.get("started")
    return [pid, birth] if pid is not None and birth is not None else None


def _ack(lease, consumer, tool):
    # Only a completed command with its actual output proves delivery. A daemon launch does not.
    tool_input = tool.get("tool_input")
    if not isinstance(tool_input, dict):
        return
    if (tool_input.get("CommandLine") or tool_input.get("command")) != _command(lease):
        return
    files = consumer.get("files")
    response = tool.get("tool_response")
    if not isinstance(response, str) or not delivery.valid(files):
        return
    if hashlib.sha256(response.encode()).hexdigest() == consumer.get("output"):
        delivery.settle("native", files)


def _settle_delivered(lease, consumer):
    """Settle a wake batch the finished daemon already printed and recorded, without re-injecting it."""
    if consumer.get("generation") != lease["generation"]:
        return False
    files = consumer.get("files")
    output = consumer.get("output")
    if not delivery.valid(files) or not isinstance(output, str):
        return False
    paths = [Path(common.PENDING, name) for name in files]
    if not all(not p.is_symlink() and p.is_file() for p in paths):
        return False
    try:
        text = "".join(p.read_bytes().decode() for p in paths)
    except (OSError, UnicodeDecodeError):
        return False
    if hashlib.sha256(text.encode()).hexdigest() == output:
        delivery.settle("native", files)
        return True
    return False


def _arm(lease, drain):
    if drain and any(Path(common.PENDING).glob("*.wake")):
        batch = delivery.batch(lease["session"])
        if batch:
            print(batch["text"], flush=True)
            delivery.settle("native", batch["files"])
    print(f"Use run_command once with CommandLine: `{_command(lease)}`, "
          "IsDaemon: true, WaitMsBeforeAsync: 500. Leave it running in the background.")


def _unsettled(consumer):
    files = consumer.get("files")
    if not delivery.valid(files):
        return False
    return any(not (p := Path(common.PENDING, name)).is_symlink() and p.is_file() for name in files)


def _dispatch(event, lease, consumer, arm):
    if event == "tick":
        # A wait that returned files still needs the tool response to acknowledge them.
        print("armed" if lease["state"] == "ACTIVE" or _unsettled(consumer) else "missing")
        return
    if arm:
        _arm(lease, event == "PreInvocation")


def _skip_reactive(event, lease, consumer, cid):
    if lease["state"] != "DEGRADED":
        return True
    if _unsettled(consumer):
        return False
    return not (event == "Stop" and cid is not None and cid != lease.get("repaired_consumer"))


def _update_repair(event, lease, state, settled, cid):
    if lease.get("repaired") and (
        state == "ACTIVE" or settled or (cid is not None and cid != lease.get("repaired_consumer"))
    ):
        lease["repaired"] = False
        lease["repaired_consumer"] = None
    arm = state == "DEGRADED" and (event == "PreInvocation" or event == "Stop" and not lease.get("repaired"))
    if arm and event == "Stop":
        lease["repaired"] = True
        lease["repaired_consumer"] = cid
    return arm


def _hook(event, sid, prompt, tool=None, reactive=False):
    if common.marked() != sid or common.terminal(sid):
        return int(event == "tick")
    lease = current(sid)
    if not lease:
        if event == "tick" or reactive:
            return int(event == "tick")
        lease = begin(sid)
    before = lease.copy()
    now = int(time.time())
    consumer = _status(lease, now)
    if tool:
        _ack(lease, consumer, tool)
    if not reactive:
        lease = _activity(lease, prompt, now)
    state = lease["state"]
    updated = owner_rules_update(sid, locked=True) if event == "PreInvocation" and reactive and state != "EXPIRED" else ""
    cid = _consumer_id(consumer)
    if reactive and _skip_reactive(event, lease, consumer, cid):
        if updated:
            print(updated, flush=True)
        return int(state == "EXPIRED")
    settled = state == "DEGRADED" and event in ("PreInvocation", "Stop") and _settle_delivered(lease, consumer)
    if settled or (event == "PostToolUse" and state != "EXPIRED"):
        lease["activity"] = now
    arm = _update_repair(event, lease, state, settled, cid)
    if before != lease:
        _save("delivery.json", lease)
    if updated:
        print(updated, flush=True)
    _dispatch(event, lease, consumer, arm)
    return int(state == "EXPIRED")


def _poll(sid, own):
    lease = current(sid)
    if not lease or os.environ.get("CONVEYOR_FOREMAN_GENERATION", lease["generation"]) != lease["generation"]:
        return 0
    now = int(time.time())
    consumer = _status(lease, now)
    if lease["state"] == "EXPIRED":
        return 0
    if not own:
        if lease["state"] == "ACTIVE":
            raise step.Pause("A Foreman wait is already running for this session.")
        pid = os.getpid()
        birth = started(pid)
        if not birth:
            raise step.Pause("Cannot verify the Foreman wait process.")
        own.update(session=sid, generation=lease["generation"], pid=pid, started=birth, heartbeat=now)
        _save("wait-consumer.json", own)
    elif own != consumer:
        return 0
    elif now - own["heartbeat"] >= 15:
        own["heartbeat"] = now
        _save("wait-consumer.json", own)
    if any(Path(common.PENDING).glob("*.wake")):
        batch = delivery.batch(sid)
        if batch:
            # The next PreInvocation delivers from disk even if the daemon died during this write.
            print(batch["text"], end="", flush=True)
            own["heartbeat"] = now
            own["files"] = batch["files"]
            own["output"] = hashlib.sha256(batch["text"].encode()).hexdigest()
            _save("wait-consumer.json", own)
            return 0
    return None


def run(event, sid):
    try:
        if event == "--session":
            own = {}
            while (result := common.locked(_poll, sid, own)) is None:
                time.sleep(1)  # sleep: poll the inbox without holding claim.lock
            return result
        if event == "tick":
            # A takeover holds claim.lock while it waits for this waiter to stop.
            fd = common_claim._lockfile(common.FD + "/claim.lock", 0)
            if fd is None:
                return 0
            try:
                return _hook(event, sid, "")
            finally:
                os.close(fd)
        data = json.load(sys.stdin) if event in ("PreInvocation", "PostToolUse") else {}
        reactive = event in ("PreInvocation", "Stop") and os.environ.get("CONVEYOR_FOREMAN_REACTIVE") == "1"
        prompt = data.get("prompt") if event == "PreInvocation" and not reactive else ""
        return common.locked(_hook, event, sid, prompt if isinstance(prompt, str) and prompt.strip() else "",
                             data if event == "PostToolUse" else None, reactive)
    except (OSError, ValueError, step.Pause) as exc:
        print(f"foreman wait: {exc}", file=sys.stderr)
        return 1

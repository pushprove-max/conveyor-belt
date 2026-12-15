# SPDX-License-Identifier: Apache-2.0
"""The waiter signals availability. Only the holder reads or settles a batch, under claim.lock."""
import os
import re
import subprocess
from contextlib import contextmanager
from pathlib import Path

from ..snapshot.facts import writeatomic
from ..tables import dirflushed
from . import common, common_claim, step, watch_idle


def _env():
    return dict(os.environ, CONVEYOR_FOREMAN_DIR=common.FD, CONVEYOR_MAIN=common.CONVEYOR_MAIN,
                CONVEYOR_FOREMAN_SESSION_PID=str(os.getpid()))


@contextmanager
def listen(sid):
    args = ["bash", common.FHERE + "/waiter.sh", "--terminal", sid]
    with subprocess.Popen(args, stdin=subprocess.PIPE, stdout=subprocess.PIPE, env=_env(), bufsize=0) as proc:
        try:
            if not proc.stdout or proc.stdout.readline() != b"listening\n":
                raise step.Pause("The Foreman waiter did not start. Check waiter.log.")
            yield proc.stdout
        finally:
            if proc.stdin:
                proc.stdin.close()
            if proc.poll() is None and common_claim.waiter_matches(str(proc.pid), signaling=True):
                proc.terminate()


def valid(names):
    return (isinstance(names, list) and bool(names)
            and all(isinstance(n, str) and re.fullmatch(r"[A-Za-z0-9_-][A-Za-z0-9_.-]*\.wake", n) for n in names)
            and len(set(names)) == len(names))


def batch(session=None):
    result = subprocess.run(["bash", common.FHERE + "/waiter.sh", "--pending", session or common_claim.terminal_sid],
                            env=_env(), stdout=subprocess.PIPE, stdin=subprocess.DEVNULL, check=False)
    if result.returncode:
        raise step.Pause("Could not check pending wakes.")
    files, parts, seen = [], [], []
    for raw in result.stdout.split(b"\0"):
        if not raw:
            continue
        name = os.fsdecode(raw)
        if not valid([name]):
            raise step.Pause("Check the pending wake filenames.")
        seen.append(name)
        text = Path(common.PENDING, name).read_bytes().decode()
        if not text.strip() or watch_idle.PING_RE.fullmatch(text.rstrip("\n")) or text.startswith("Renew: "):
            continue
        files.append(name)
        parts.append(text)
    # Rearm the pipe for new arrivals only, even if this batch contained only Claude pings.
    if session is None and not writeatomic(common.FD + "/terminal-seen", "".join(name + "\n" for name in seen)):
        raise step.Pause("Could not signal the Foreman waiter.")
    return {"files": files, "text": "".join(parts)} if files else None


def save(data):
    if not writeatomic(common.FD + "/last-wake.txt", data["text"]):
        raise step.Pause("Could not save last-wake.txt.")


def settle(mark, files):
    for name in files:
        path = Path(common.PENDING, name)
        if path.exists():
            path.rename(f"{path}.sent-{mark}.{os.getpid()}").unlink()
    dirflushed(common.PENDING)


def transfer():
    from .history import History

    if not common.PENDING or not os.path.isdir(common.PENDING):
        return
    pending = Path(common.PENDING)
    history = History("")
    history._load()
    for path in pending.glob("*.wake.sent-*"):
        name = path.name.rsplit(".sent-", 1)[0]
        if name in history.accepted:
            path.unlink()
        else:
            path.rename(pending / name)
    for path in pending.glob("*.wake"):
        if path.name in history.accepted:
            path.unlink()
    dirflushed(common.PENDING)

# SPDX-License-Identifier: Apache-2.0
"""The machine as the snapshot reads it: processes (p_started, p_alive, p_stopped, p_stoppedtree, lib/portable.sh),
free disk (p_dfk), the cores (p_ncpu) and the test-slot pool (slot_pool(), slot_used(), slot_reserve_why(),
lib/slots.sh). On Linux the processes are read from /proc; elsewhere from ps, as the shell reads them."""
import contextlib
import fcntl
import json
import os
import shutil
import subprocess
import sys
import time

from ..cardruns import isnum
from .facts import writeatomic

_BOOT = None


def _ps(args):
    try:
        r = subprocess.run(["ps", *args], capture_output=True, text=True, env={**os.environ, "LC_ALL": "C"}, check=False)
    except OSError:
        return None
    return r.stdout if r.returncode == 0 else None


def _stat(pid):
    """/proc/<pid>/stat's fields past the command, None when there is none."""
    try:
        with open(f"/proc/{int(pid)}/stat", encoding="utf-8", errors="replace") as f:
            t = f.read()
    except (OSError, ValueError):
        return None
    return t[t.rindex(")") + 2:].split()


def started(pid):
    """When pid started, as ps -o lstart= writes it ("Wed Dec  2 08:02:22 2026"); None when it does not run."""
    global _BOOT
    if not os.path.isdir("/proc/self"):
        o = _ps(["-o", "lstart=", "-p", str(pid)])
        return o.strip() if o and o.strip() else None
    s = _stat(pid)
    if s is None:
        return None
    if _BOOT is None:
        with open("/proc/stat", encoding="utf-8") as f:
            _BOOT = next(int(l.split()[1]) for l in f if l.startswith("btime "))
    t = _BOOT + int(s[19]) // os.sysconf("SC_CLK_TCK")
    return time.strftime("%a %b %e %H:%M:%S %Y", time.localtime(t))


def state(pid):
    """The process's state letter (R, S, T, Z...), None when it does not run."""
    if not os.path.isdir("/proc/self"):
        o = _ps(["-o", "stat=", "-p", str(pid)])
        return o.strip()[:1] if o and o.strip() else None
    s = _stat(pid)
    return s[0] if s else None


def alive(pid, start):
    """p_alive: pid runs, started at start, and is no zombie."""
    return bool(start) and started(pid) == start and state(pid) != "Z"


def kill0(p):
    """kill -0 <p> of a pid as jq prints it: the process is there and may be signalled (a number jq prints with a
    point, or too large, is no pid kill takes)."""
    if not isinstance(p, int) or isinstance(p, bool):
        return False
    try:
        os.kill(p, 0)
    except (OSError, OverflowError):
        return False
    return True


def stopped(pid):
    """p_stopped: held by a stop signal (state T)."""
    return state(pid) == "T"


def _table():
    """[(pid, ppid, state)] of every process."""
    if not os.path.isdir("/proc/self"):
        o = _ps(["-A", "-o", "pid=", "-o", "ppid=", "-o", "stat="]) or ""
        return [(int(a), int(b), c) for a, b, c in (l.split()[:3] for l in o.splitlines() if len(l.split()) >= 3)]
    out = []
    for d in os.listdir("/proc"):
        if d.isdigit():
            s = _stat(d)
            if s:
                out.append((int(d), int(s[1]), s[0]))
    return out


def stoppedtree(pid):
    """p_stoppedtree: pid and each process under it held by a stop signal, pid first."""
    t = _table()
    tree, grew = {pid}, True
    while grew:
        grew = False
        for p, pp, _ in t:
            if pp in tree and p not in tree:
                tree.add(p)
                grew = True
    return [p for p, _, s in t if p == pid and s.startswith("T")] + [p for p, _, s in t if p != pid and p in tree and s.startswith("T")]


def dfk(path):
    """The free KB of the file system of path (p_dfk's last field), None when it cannot be read."""
    try:
        s = os.statvfs(path)
    except OSError:
        return None
    return s.f_bavail * s.f_frsize // 1024


def snaphook(f, point):
    """The build's pause point, for the test cases (snaphook(), lib/views.sh): with the fact snaphook (the caller's
    CONVEYOR_SNAP_HOOK, facts.py) not empty, the program it names is run with point as its one argument, and waited
    for; its output is not the snapshot's, and its exit is not read. With it empty or not given, nothing runs. Read from
    the facts, never from this process's environment: the daemon's build (stdb_rpc -m snapshot) has not the caller's.
    The points: copied, rows, health, cardruns and, when the tests part is computed (not kept), tests (tests.parts():
    just after the tests part is made, before it is kept)."""
    h = f.o.get("snaphook")
    if h:
        with contextlib.suppress(OSError):
            subprocess.run([h, point], stdout=subprocess.DEVNULL, check=False)


# The stage times of the build that runs now (one at a time: assemble.LOCK), in seconds by stage: assemble.run() empties
# it before the build and gives it on its snaptimes line (with the fact times=1).
TIMES = {}
# The fact stages (facts.py) of the build that runs now, set by assemble.run(): empty for none.
STAGESFILE: str = ""


@contextlib.contextmanager
def stage(name):
    """Adds the time.monotonic() time the block takes, raise or not, to that stage of TIMES. With STAGESFILE, TIMES
    then goes to that file whole (writeatomic) as one line {<stage>: seconds}: a build the live feed kills at its limit
    gives no snaptimes line, and the feed's line for it reads the stages it finished there (killed_line). A write that
    fails leaves them out of that line only; it is not said, as the build's stderr is its error (snapfailed)."""
    t = time.monotonic()
    try:
        yield
    finally:
        TIMES[name] = TIMES.get(name, 0.0) + time.monotonic() - t
        if STAGESFILE:
            writeatomic(STAGESFILE, json.dumps({k: round(v, 3) for k, v in TIMES.items()}, separators=(",", ":")) + "\n")


def ncpu():
    return os.cpu_count() or 1


def hostjson(f):
    """The host file (HOST, which slot_pool reads as $XDG_CONFIG_HOME/conveyor/host.json), None when it does not read."""
    try:
        with open(f.host, encoding="utf-8") as h:
            return json.load(h)
    except (OSError, ValueError):
        return None


def reserved(h, n):
    """slot_reserved: the cores the host file keeps for the user."""
    if shutil.which("taskset") is None or not isinstance(h, dict):
        return []
    r = h.get("reserveCores")
    if isnum(r):
        k = int(r // 1)
        return list(range(max(n - k, 1), n)) if k > 0 else []
    if isinstance(r, list):
        v = sorted({int(x // 1) for x in r if isnum(x) and 0 <= x // 1 < n})
        return v[1:] if len(v) >= n else v
    return []


def reserve_why():
    """slot_reserve_why: why this machine cannot keep cores ("" when it can)."""
    if shutil.which("taskset") is not None:
        return ""
    return "macOS lets no program keep a process off a core" if sys.platform == "darwin" else "taskset (util-linux) is not installed"


class Pool:
    """The test-slot pool (slot_pool()): dir, n (slots), kept (the cores kept for the user)."""

    def __init__(self, f, env=os.environ):
        h = hostjson(f)
        d = h.get("testSlotsDir") if isinstance(h, dict) else None
        sl = h.get("testSlots") if isinstance(h, dict) else None
        p = None
        if isinstance(d, str) and d.startswith("/"):
            self.dir = d
        else:
            tp = env.get("CONVEYOR_TEST_POOL", "")
            a, _, b = tp.partition(":")
            if a.isdigit() and 1 <= len(a) <= 6 and a[0] != "0" and b.startswith("/"):
                p, self.dir = int(a), b
            else:
                self.dir = "/tmp/conveyor-test-slots"
        n = ncpu()
        self.kept = reserved(h, n) if shutil.which("taskset") else []
        cores = [c for c in range(n) if c not in self.kept] or list(range(n))
        n = len(cores)
        want = p if p is not None else (int(sl // 1) if isnum(sl) and sl >= 1 else None)
        self.n = want if want is not None and want <= n else n
        os.makedirs(self.dir, exist_ok=True)
        for i in range(1, self.n + 1):
            q = os.path.join(self.dir, str(i))
            if not os.path.exists(q):
                open(q, "a").close()

    def used(self):
        """slot_used: how many of the slots a test run holds now."""
        n = 0
        for i in range(1, self.n + 1):
            try:
                fd = os.open(os.path.join(self.dir, str(i)), os.O_RDONLY | os.O_CLOEXEC)
            except OSError:
                continue
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                n += 1
            finally:
                os.close(fd)
        return n


def pool(f):
    """The pool, None when it cannot be read (slot_pool fails)."""
    try:
        return Pool(f)
    except OSError:
        return None

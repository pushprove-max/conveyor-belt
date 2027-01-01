# SPDX-License-Identifier: Apache-2.0
"""The engine's daemon: it serves the calls of its Python modules on one Unix socket, with no process start for each
call. Each call is one connection in the stdb_rpc wire format (tools/sh-accel/conveyor_builtins.c).

Usage: python3 -S -m pylib.daemon <sock>                        (state.py --daemon <sock> runs it too)
       python3 -S -m pylib.daemon --loop <sock> <parent-pid> [<records> <control> <released> <ghlimit> <host>]
       python3 -S -m pylib.daemon --ask <sock> <folder> [args]  (calls the records module; exit 69 on transport error)

A call: 'M' <module>, optional, first (with none, the module is state); 'F' <folder>; 'A' <arg> for each arg; 'D';
then, when the module reads the call's stdin (its reads(args)), 'I' <stdin bytes> until 'E'.
For records, 'D' with payload 'H' permits empty 'H' progress frames. Older servers ignore the payload.
A call whose module
does not read its stdin is answered without waiting for its end. The answer is the call's stderr ('R', each write sent
as it is made), its stdout ('O') and its exit code ('X'), as a call of the module run on its own gives them. A module the daemon does not serve, and
any other frame order, are refused with exit 2. The daemon prints "ready" on stdout once it listens, and runs until a
SIGTERM, a SIGINT, or (with --loop) its parent process ends; the socket file is removed then. A path it is given (the folder, a path in the args that the
module checks with mine()) must be absolute, and not under /dev or /proc: it has not the caller's working folder or
files.

Modules (MODULES): records, card histories and turn questions (pylib/recordserver.py, with stdin for live state,
prices and dependencies); state, the state database (pylib/state.py: see its usage); control, the control record's
actions (pylib/control/: see its usage), which reads no stdin; views, the views of the card records
(pylib/views.py: see its usage; stdb_rpc -m views); claim, the merge at a card's landing claim
(pylib/claim/settle.py: see its usage), which reads no stdin either: its folder is the cards folder; claimstate,
claim records and wait order (pylib/claim/state.py: see its usage; stdin for live, claim and orderfix), its folder
the cards folder; fastfit, the fast resolver's text work (pylib/fastfit.py: stdin for changed); fences, Markdown code
fence stripping (pylib/fences.py: stdin); filing_data, the Data check (pylib/foreman/filing_data.py: stdin, its folder
the main checkout); snapshot, the
snapshot (pylib/snapshot/assemble.py: see its usage), which reads no stdin: its folder is the state folder,
its args the facts; testdeps, batched test-cache verification (pylib/testdeps.py: JSON stdin, its folder the cache dir);
work, the price of steps, as `dashboard_limit.py work` gives it (JSON stdin, no folder read). A module is added with one call of
register(<name>, <run>, <reads>, <setup>): run(folder, args) gives the call's exit code, reads(args) tells whether the
call sends stdin, and setup() runs once before the daemon listens. A module reads the call's stdin with stdin().
"""
import collections
import io
import os
import sqlite3
import struct
import sys
import threading
from time import monotonic
from typing import Any

HEARTBEAT = 5
IDLE = 30
TOTAL = 300

# A module the daemon serves: run(folder, args) -> exit code, reads(args) -> whether the call sends stdin, setup().
Module = collections.namedtuple("Module", "run reads setup")
MODULES = {}
# Each request's own (threading.local), set in start(): its stdin (data), stdout (out) and stderr (err); None outside
# the daemon.
REQ: Any = None


def fail(msg):
    print("daemon.py: " + msg, file=sys.stderr)
    sys.exit(2)


def register(name, run, reads=lambda args: False, setup=lambda: None):
    """The module name, served by run (see the usage); a later call of the same name takes its place."""
    MODULES[name] = Module(run, reads, setup)


def stdin():
    """The call's stdin: the request's in the daemon, else this process's."""
    return REQ.data if REQ is not None else sys.stdin.buffer.read()


def mine(path):
    """path; in the daemon it must be absolute and not under /dev or /proc, as a relative path or a /dev/fd/<n> names
    the caller's own working folder or open file, which the daemon has not: another path is refused (fail())."""
    if REQ is not None and (not os.path.isabs(path) or path.split("/")[1] in ("dev", "proc")):
        fail(f"the daemon has not the caller's working folder or open files: not an absolute path outside /dev and /proc: {path}")
    return path


class Stream:
    """sys.stdout or sys.stderr in the daemon: the request's own (REQ.out, REQ.err) in a request's thread, else real."""
    def __init__(self, name, real):
        self.name, self.real = name, real

    def __getattr__(self, a):
        s = getattr(REQ, self.name, None)
        return getattr(self.real if s is None else s, a)


def remaining(deadline):
    left = deadline - monotonic()
    if left <= 0:
        raise TimeoutError("record server timed out")
    return left


def frame(c, deadline=None):
    """The next frame of the connection c, as (type, payload); (None, b"") when it ends first."""
    got = []
    for n in (5, None):
        b = bytearray()
        n = n or struct.unpack(">I", got[0][1:])[0]
        while len(b) < n:
            if deadline is not None:
                c.settimeout(remaining(deadline))
            x = c.recv(min(n - len(b), 1 << 20))
            if not x:
                return None, b""
            b += x
        got.append(bytes(b))
    return got[0][:1], got[1]


def frames(c, more, end, what):
    """The payloads of the frames of type more that come next on c, up to the frame of type end; another frame (or
    the end of the connection) is refused (fail()), what naming the part of the call that belongs there."""
    got = []
    t, p = frame(c)
    while t == more:
        got.append(p)
        t, p = frame(c)
    if t != end:
        fail(f"the daemon got the frame {t!r} where {what} belongs")
    if end == b"D" and p == b"H":
        REQ.heartbeat = True
    return got


def called(c):
    """The call read from the connection c (see the usage), as (module, folder, args); the stdin it sends is REQ.data.
    A module not in MODULES, or any other frame order, is refused (fail())."""
    t, folder = frame(c)
    name = "state"
    if t == b"M":
        name = os.fsdecode(folder)
        if name not in MODULES:
            fail(f"the daemon serves no module {name!r}, only: {' '.join(sorted(MODULES))}")
        t, folder = frame(c)
    if t != b"F":
        fail(f"the daemon got the frame {t!r} where the state folder belongs")
    m = MODULES[name]
    args = [os.fsdecode(p) for p in frames(c, b"A", b"D", "an arg or the end of the args")]
    folder = mine(os.fsdecode(folder))
    if m.reads(args):
        REQ.data = b"".join(frames(c, b"I", b"E", "stdin or its end"))
    return m, folder, args


class Live(io.TextIOBase):
    """A call's stderr in the daemon: each write goes to the caller at once, as one 'R' frame on the connection c, as
    a module run on its own writes its stderr while it runs: a notice given before slow work (that the snapshot is made
    from the whole card records, and takes longer) reaches the caller before that work, not once the call ends."""
    def __init__(self, c):
        super().__init__()
        self.c = c
        self.nextbeat = monotonic() + HEARTBEAT

    def progress(self):
        if (now := monotonic()) >= self.nextbeat:
            self.nextbeat = now + HEARTBEAT
            if turn := getattr(REQ, "turn", None):
                with turn:
                    turn.notify_all()
            if REQ.heartbeat:
                self.c.sendall(wire((b"H", b"")))

    def writable(self):
        return True

    def write(self, s):
        b = s.encode("utf-8", "surrogateescape")
        if b:
            try:
                self.c.sendall(b"R" + struct.pack(">I", len(b)) + b)
            except OSError:
                pass  # the caller is gone: no one reads the answer
        return len(s)


def request(c):
    """One call on the connection c (called()), answered as the module run on its own answers it: 'R' <stderr> as it
    is written (Live), then 'O' <stdout>, 'X' <exit code>. A database or file error that would end the module with a
    traceback ends the call with 1."""
    REQ.data, REQ.out, REQ.err = None, io.StringIO(), Live(c)
    REQ.heartbeat = False
    try:
        m, folder, args = called(c)
        code = m.run(folder, args)
    except SystemExit as x:
        code = x.code if isinstance(x.code, int) else 0 if x.code is None else 1
    except (sqlite3.Error, OSError, ValueError, LookupError):
        import traceback
        traceback.print_exc(file=sys.stderr)
        code = 1
    try:
        b = REQ.out.getvalue().encode("utf-8", "surrogateescape")
        if b:
            c.sendall(b"O" + struct.pack(">I", len(b)) + b)
        c.sendall(b"X" + struct.pack(">I", 4) + struct.pack(">I", code))
    except OSError:
        pass  # the caller is gone: no one reads the answer
    finally:
        c.close()


def start():
    """The daemon's state before its first request: REQ, each module's setup(), and sys.stdout and sys.stderr as each
    request's own (Stream)."""
    global REQ
    REQ = threading.local()
    for m in MODULES.values():
        m.setup()
    sys.stdout, sys.stderr = Stream("out", sys.stdout), Stream("err", sys.stderr)


def filemarks(paths):
    marks = []
    for path in paths:
        try:
            st = os.stat(path)
        except FileNotFoundError:
            marks.append(None)
        else:
            marks.append((st.st_ino, st.st_size, st.st_mtime_ns, st.st_ctime_ns))
    return marks


def _listen(path, parent, paths):
    import socket
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    try:
        s.bind(path)
    except OSError:
        # A socket file no daemon listens on (one killed) is taken; one a daemon listens on, or a file of another
        # kind, is not.
        import stat
        if not stat.S_ISSOCK(os.stat(path).st_mode):
            fail(f"{path} is there and is not a socket")
        try:
            socket.socket(socket.AF_UNIX, socket.SOCK_STREAM).connect(path)
            fail(f"a daemon already listens on {path}")
        except ConnectionRefusedError:
            os.remove(path)
            s.bind(path)
    s.listen(64)
    if parent:
        s.settimeout(0.1 if paths else 5)
    return s


def serve(path, parent=None, paths=()):
    """The daemon (see the usage), on the Unix socket path, until a SIGTERM, a SIGINT, or (when parent is set) its
    parent process ends; the socket file is removed then."""
    import signal
    import socket
    from pathlib import Path
    s = _listen(path, parent, paths)
    marks = filemarks(paths)
    stopping = False

    def drain(*_):
        nonlocal stopping
        if not stopping:
            # New calls fall back before sending. Drain queued calls without replaying a possible write.
            stopping = True
            # recordend also removes the socket when it cleans up the loop's folder.
            Path(path).unlink(missing_ok=True)
            s.setblocking(False)

    signal.signal(signal.SIGTERM, drain if parent else lambda *_: sys.exit(0))
    start()
    print("ready", file=sys.__stdout__, flush=True)
    timedout = socket.timeout  # Python 3.9: not an alias of TimeoutError there
    try:
        while not parent or os.getppid() == parent:
            if not stopping and parent and paths and (current := filemarks(paths)) != marks:
                other_changed = current[1:] != marks[1:]
                marks = current
                os.kill(parent, signal.SIGUSR2 if other_changed else signal.SIGUSR1)
            try:
                c, _ = s.accept()
            except timedout:
                continue
            except BlockingIOError:
                if stopping:
                    return 0
                raise
            threading.Thread(target=request, args=(c,), daemon=not parent).start()
    except KeyboardInterrupt:
        return 0
    finally:
        s.close()
        if not stopping:
            os.remove(path)


# The daemon shares state.db with standalone calls. Serialize its record cache per folder.
def statemod():
    from . import state
    return state


class FolderTurn:
    """Wake queued questions only when this folder's holder advances or finishes."""
    def __init__(self):
        self.changed = threading.Condition()
        self.busy = False

    def __enter__(self):
        while True:
            with self.changed:
                if not self.busy:
                    self.busy = True
                    REQ.turn = self.changed
                    return self
                self.changed.wait()
            # Send outside the condition. A slow reader must not block the holder.
            if getattr(REQ, "heartbeat", False):
                REQ.err.progress()

    def __exit__(self, *_):
        with self.changed:
            REQ.turn = None
            self.busy = False
            self.changed.notify_all()


def statesetup():
    st = statemod()
    st.tables.MEMLOCK, st.tables.NEWLOCK, st.DAEMON = threading.Lock(), FolderTurn, sys.modules[__name__]


def staterun(folder, args):
    """The exit of state.main() on args, in folder's turn (one call of a folder at a time): its database's transaction
    is never left open."""
    st = statemod()
    if args == ["--rebuild"]:
        # The builder owns its own connection and lock. Leave the folder turn free for appends.
        return st.main(["state.py", folder] + args)
    with st.tables.turn(folder):
        return st.main(["state.py", folder] + args)


# Only append, rewrite, and pickindex <source> append read stdin: another call answers without waiting for its end.
register(
    "state",
    staterun,
    lambda args: args[:1] in (["append"], ["rewrite"]) or (len(args) == 3 and args[0] == "pickindex" and args[2] == "append"),
    statesetup,
)


def controlrun(folder, args):
    """The exit of the control module (pylib/control/) on args: each path it is given is checked with mine()."""
    from . import control
    return control.run(folder, args, mine)


register("control", controlrun)


def viewsrun(folder, args):
    """The views module (pylib/views.py) on the call's stdin: it reads no folder."""
    from . import views
    return views.run(args, stdin())


# Each view reads the card lines on its stdin.
register("views", viewsrun, lambda args: True)


def recordsrun(folder, args):
    from . import recordserver
    return recordserver.run(folder, args, stdin())


register("records", recordsrun, lambda args: args and args[0] in ("urgent", "redfix", "upnext", "ovlended", "dayspent", "queued", "queuedwas"))


def claimrun(folder, args):
    """The exit of the claim module's merge commands (pylib/claim/settle.py) on args: each path is checked with mine()."""
    from .claim import settle
    return settle.main([folder, *args], mine)


register("claim", claimrun)


def claimstatereads(args):
    return args[:1] in (["live"], ["claim"], ["orderfix"])


def claimstaterun(folder, args):
    """The claim state module (pylib/claim/state.py) on args: each path is checked with mine()."""
    from .claim import state as claimstate
    argv = [args[0], folder, *args[1:]] if args else []
    return claimstate.main(argv, data=stdin() if claimstatereads(args) else None, mine=mine)


register("claimstate", claimstaterun, claimstatereads)


def fastfitrun(folder, args):
    """The fast resolver's text work (pylib/fastfit.py) on args: each path is checked with mine()."""
    from . import fastfit
    return fastfit.main(args, data=stdin() if args == ["changed"] else None, mine=mine)


register("fastfit", fastfitrun, lambda args: args == ["changed"])


def fencesrun(folder, args):
    """The Markdown code fence reader (pylib/fences.py) on the call's stdin: it reads no folder."""
    from . import fences
    return fences.main(args, stdin())


register("fences", fencesrun, lambda args: True)


def filing_datarun(folder, args):
    """The Data check (pylib/foreman/filing_data.py) on the call's stdin and checkout folder."""
    from .foreman import filing_data
    return filing_data.main([folder, *args], stdin())


register("filing_data", filing_datarun, lambda args: True)


def snapshotrun(folder, args):
    """The snapshot (pylib/snapshot/assemble.py) of the state folder, of the facts in args: each path it is
    given is checked with mine(). Its reads of the state database take the folder's turn, each on its own."""
    from .snapshot import assemble
    return assemble.run(folder, args, mine)


register("snapshot", snapshotrun)


def testdepsrun(folder, args):
    """The batched test-cache verifier (pylib/testdeps.py) on args and JSON stdin: no FolderTurn lock."""
    from . import testdeps
    return testdeps.main(folder, args, stdin(), mine=mine)


register("testdeps", testdepsrun, lambda args: True)


def workrun(folder, args):
    """The price of the steps on the call's stdin, as `dashboard_limit.py work` prints it: it reads no folder. The
    price tables are this process's, and each call puts its own pack's prices in them (work_cost), as the snapshot
    and `records dayspent` do: PRICE_LOCK, which they take too, is held from there to the answer."""
    import json
    from types import SimpleNamespace

    from . import summaries
    from .snapshot import healthin
    part = json.loads(stdin())
    code = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    with summaries.PRICE_LOCK:
        cost = healthin.dashboard(SimpleNamespace(code=code)).work_cost(part)
    json.dump(cost, sys.stdout)
    return 0


register("work", workrun, lambda args: True)


def wire(*fs):
    """The stdb_rpc frames, each with a type byte and a four-byte big-endian length."""
    return b"".join(t + struct.pack(">I", len(p)) + p for t, p in fs)


def ask(path, folder, *args):
    """Bound the loop's read even if the server stops responding. Only transport failures return 69."""
    import socket
    request = wire((b"M", b"records"), (b"F", os.fsencode(folder)),
                   *((b"A", os.fsencode(a)) for a in args), (b"D", b"H"))
    if MODULES["records"].reads(args):
        request += wire((b"I", sys.stdin.buffer.read()), (b"E", b""))
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as c:
        start = monotonic()
        limit = start + TOTAL
        deadline = min(limit, start + IDLE)
        try:
            c.settimeout(remaining(deadline))
            c.connect(path)
            c.settimeout(remaining(deadline))
            c.sendall(request)
            while True:
                kind, data = frame(c, deadline)
                remaining(deadline)
                deadline = min(limit, monotonic() + IDLE)
                if kind == b"H" and not data:
                    continue
                if kind == b"X" and len(data) == 4:
                    return struct.unpack(">I", data)[0]
                if kind not in (b"O", b"R"):
                    raise OSError("missing or invalid reply")
                (sys.stdout if kind == b"O" else sys.stderr).buffer.write(data)
        except OSError as e:
            print(f"record server {path}: {e}", file=sys.stderr)
            return 69


if __name__ == "__main__":
    if sys.argv[1:2] == ["--ask"]:
        sys.exit(ask(*sys.argv[2:]))
    if sys.argv[1:2] == ["--loop"]:
        sys.exit(serve(sys.argv[2], int(sys.argv[3]), sys.argv[4:]))
    if len(sys.argv) != 2:
        fail("usage: python3 -S -m pylib.daemon <sock> | --loop <sock> <parent-pid> [<records> <other-files>...] | --ask <sock> <folder> [args]")
    sys.exit(serve(sys.argv[1]))

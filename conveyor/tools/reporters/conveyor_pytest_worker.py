# SPDX-License-Identifier: Apache-2.0
"""A persistent pytest worker for the pack's test.poolCommand (docs/configuration.md, Which tests a card runs).

Started in the repository root, as `python3 conveyor_pytest_worker.py [pytest arguments]`. It imports pytest once and
runs the root's conftest.py once, so the modules it imports are loaded before the first file (pytest still runs
conftest.py itself for each file, and finds those imports done). Then it reads test file paths on stdin, one a line, and for each prints on stdout:

    == <file>
    <the output of pytest on the file>
    TESTRUN sec<TAB><file><TAB><clock seconds><TAB><CPU seconds>
    -- ok <file>            (or `-- FAIL <file>` when pytest's exit status is not 0)

pytest gets the worker's own arguments, then the file's path. On Linux each file runs in a fork() of the worker: the
child starts with the imports already made (copy on write), and the module globals a file sets end with its child, so
no file sees another's. Elsewhere (macOS, where fork() after some system imports is not safe) the file runs in the
worker itself, and the modules its run imported from files of the repository (not of an installed package) are taken
out of sys.modules after it, so the next file imports them again. An empty line is skipped. At the end of stdin the worker exits with status 0.

The file's output (its stdout and stderr, one stream) goes to the worker's stdout through a pipe the worker reads, as
it comes, a whole line at a time: a line that starts as an end line does (`-- ok `, `-- FAIL `, `-- timeout `) gets a
space before it, so no output of a test is read as the file's end (fp_end(), lib/fileeach.sh). The pipe is read until
it ends or, once the file's run has ended, until nothing more waits in it: a process a test left running cannot hold
the worker, and what it writes after that is lost. Outside a file's run the worker's descriptors 1 and 2 are not its
stdout (the result stream) but a file of its own (_Stray), set before pytest and conftest.py are imported: what
project code writes there (conftest.py as it is imported, a thread or process a test left) reaches stdout only
between the worker's own lines, escaped as a file's output is. A file forked on Linux gets no descriptor of the
worker's saved stdout or stderr. The worker itself holds both (it writes its lines through one, and gives both back
at its end), so code that runs in its own process (conftest.py's import; a file, off Linux) can still write to them
by their numbers.
"""

import os
import resource
import select
import sys
import threading
import time
import traceback

# The starts of the end lines the pool reads (fileeach.sh's fe_pool()): a line of a file's output never starts so.
_ENDS = (b'-- ok ', b'-- FAIL ', b'-- timeout ')


def _forks():
    return sys.platform.startswith('linux') and hasattr(os, 'fork')


def _conftest():
    """Imports the root's conftest.py once, so that each file's run finds its imports done. pytest imports the file
    again itself for each run; a conftest.py that fails here is only noted, as pytest then shows its error for each file."""
    path = os.path.join(os.getcwd(), 'conftest.py')
    if not os.path.isfile(path):
        return
    import importlib.util
    if os.getcwd() not in sys.path:
        sys.path.insert(0, os.getcwd())
    try:
        spec = importlib.util.spec_from_file_location('_conveyor_conftest', path)
        spec.loader.exec_module(importlib.util.module_from_spec(spec))
    except BaseException:  # noqa: BLE001 - a conftest.py may raise anything, even SystemExit
        sys.stderr.write('conveyor_pytest_worker: conftest.py could not be imported once:\n' + traceback.format_exc())


def _pytest(pytest, args):
    """pytest's exit status on the args; 1 when pytest itself raises."""
    try:
        return int(pytest.main(args))
    except BaseException:  # noqa: BLE001 - a test can raise SystemExit or KeyboardInterrupt past pytest
        traceback.print_exc()
        return 1


def _cpu(who):
    r = resource.getrusage(who)
    return r.ru_utime + r.ru_stime


def _tree_cpu():
    """The CPU seconds of the worker and of the subprocesses it has waited for: the file's whole process tree."""
    return _cpu(resource.RUSAGE_SELF) + _cpu(resource.RUSAGE_CHILDREN)


def _ours(name, root):
    """True for a module loaded from a file under root, not from an installed package there (a .venv)."""
    f = getattr(sys.modules.get(name), '__file__', None) or ''
    return f.startswith(root + os.sep) and 'site-packages' not in f and 'dist-packages' not in f


def _write(fd, data):
    while data:
        data = data[os.write(fd, data):]


def _escaped(buf, data):
    """(the whole lines of buf + data, each that starts as an end line does (_ENDS) with a space before it; the rest)."""
    *lines, rest = (buf + data).split(b'\n')
    return b''.join((b' ' + x if x.startswith(_ENDS) else x) + b'\n' for x in lines), rest


class _Stray:
    """The worker's descriptors 1 and 2 outside a file's run: an unlinked file, so what project code writes there (the
    root's conftest.py as it is imported, a thread or process a test left running) never reaches the result stream as
    it is. drain() copies what came since its last call to the result stream, escaped as _relay() escapes a file's
    output, only at the worker's own points between its lines."""

    def __init__(self):
        import tempfile
        self.fd, name = tempfile.mkstemp(prefix='conveyor_pytest_worker.')
        os.unlink(name)
        self.pos, self.buf = 0, b''

    def drain(self, to):
        sys.stdout.flush()
        sys.stderr.flush()
        while True:
            data = os.pread(self.fd, 65536, self.pos)
            if not data:
                return
            self.pos += len(data)
            out, self.buf = _escaped(self.buf, data)
            _write(to, out)


def _relay(r, to, done):
    """Copies the file's output from the pipe r to the descriptor to, each line that starts as an end line does
    (_ENDS) with a space before it, until the pipe ends or, once done() is true, nothing more waits in it. Closes r."""
    buf = b''
    try:
        while True:
            fin = done()
            if select.select([r], [], [], 0 if fin else 0.05)[0]:
                data = os.read(r, 65536)
                if not data:
                    break
                out, buf = _escaped(buf, data)
                _write(to, out)
            elif fin:
                break
        if buf:
            _write(to, b' ' + buf if buf.startswith(_ENDS) else buf)
    finally:
        os.close(r)


def _child_fds(r, w, shut):
    """In a file's fork: its stdout and stderr are the pipe's write end w; it keeps no descriptor of the pipe's read
    end r or of the worker's saved stdout and stderr (shut: the result stream, and the pool's log they share), so the
    file's code cannot write to the stream past the relay."""
    os.close(r)
    for fd in shut:
        if fd > 2:
            os.close(fd)
    os.dup2(w, 1)
    os.dup2(w, 2)
    os.close(w)


def _run(pytest, args, res=1, hide=()):
    """Runs one file, its output relayed (_relay) to the result stream res; a fork for the file closes res and each
    descriptor in hide (_child_fds). Returns (passed, clock seconds, CPU seconds)."""
    t0 = time.monotonic()
    sys.stdout.flush()
    sys.stderr.flush()
    r, w = os.pipe()
    if _forks():
        pid = os.fork()
        if pid == 0:
            code = 1
            try:
                _child_fds(r, w, (res, *hide))
                code = _pytest(pytest, args)
            finally:
                sys.stdout.flush()
                sys.stderr.flush()
                os._exit(code if 0 <= code < 256 else 1)
        os.close(w)
        end = []

        def ended():
            if not end:
                p, status, use = os.wait4(pid, os.WNOHANG)
                if p:
                    end.append((status, use))
            return bool(end)
        _relay(r, res, ended)
        status, use = end[0] if end else os.wait4(pid, 0)[1:]
        return os.waitstatus_to_exitcode(status) == 0, time.monotonic() - t0, use.ru_utime + use.ru_stime
    # In the worker itself: its stdout and stderr are the pipe while the file runs, which a thread relays to res.
    c0, before, saved = _tree_cpu(), set(sys.modules), (os.dup(1), os.dup(2))
    os.dup2(w, 1)
    os.dup2(w, 2)
    os.close(w)
    ran = threading.Event()
    relay = threading.Thread(target=_relay, args=(r, res, ran.is_set), daemon=True)
    relay.start()
    try:
        code = _pytest(pytest, args)
    finally:
        sys.stdout.flush()
        sys.stderr.flush()
        os.dup2(saved[0], 1)
        os.dup2(saved[1], 2)
        ran.set()
        relay.join()
        os.close(saved[0])
        os.close(saved[1])
        root = os.getcwd()
        for m in [m for m in set(sys.modules) - before if _ours(m, root)]:
            del sys.modules[m]
    return code == 0, time.monotonic() - t0, _tree_cpu() - c0


def main(argv):
    # res, the result stream, is the worker's stdout as started; descriptors 1 and 2 are _Stray's file from here on,
    # before pytest or the root's conftest.py is imported, so only the worker's own lines reach res as they are.
    sys.stdout.flush()
    sys.stderr.flush()
    res, err, stray = os.dup(1), os.dup(2), _Stray()
    os.dup2(stray.fd, 1)
    os.dup2(stray.fd, 2)
    try:
        import pytest
        _conftest()
        for line in sys.stdin:
            path = line.rstrip('\r\n')
            if not path.strip():
                continue
            stray.drain(res)
            _write(res, os.fsencode(f'== {path}\n'))
            ok, sec, cpu = _run(pytest, list(argv) + [path], res, (err,))
            stray.drain(res)
            _write(res, os.fsencode(f'TESTRUN sec\t{path}\t{sec:.3f}\t{cpu:.3f}\n-- {"ok" if ok else "FAIL"} {path}\n'))
    except BaseException:  # noqa: BLE001 - pytest not importable, or the worker's own fault: shown, escaped, then exit 1
        traceback.print_exc()
        return 1
    finally:
        stray.drain(res)
        if stray.buf:
            _write(res, _escaped(b'', stray.buf + b'\n')[0])
        # Each file has ended: descriptors 1 and 2 are given back, for the interpreter's exit and a caller in process.
        os.dup2(res, 1)
        os.dup2(err, 2)
        os.close(res)
        os.close(err)
        os.close(stray.fd)
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))

# SPDX-License-Identifier: Apache-2.0
"""A persistent pytest worker for the pack's test.poolCommand (docs/configuration.md, Which tests a card runs).

Started in the repository root, as `python3 conveyor_pytest_worker.py [pytest arguments]`. It imports pytest once and
runs the root's conftest.py once, so the modules it imports are loaded before the first file (pytest still runs
conftest.py itself for each file, and finds those imports done). Then it reads test file paths on stdin, one a line, and for each prints on stdout:

    == <file>
    <the output of pytest on the file>
    TESTRUN sec<TAB><file><TAB><clock seconds><TAB><CPU seconds>
    -- ok <file>            (or `-- FAIL <file>` when pytest's exit status is not 0)

pytest gets the worker's own arguments, then the file's path, and with CONVEYOR_TEST_RED set the plugin _Red, which
makes that file at the file's first failed case. On Linux each file runs in a fork() of the worker: the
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
worker's saved stdout or stderr. The process the pool starts runs no project code (_guard()): the worker is its child,
whose stdout and stderr are a pipe, and it keeps as they are only the worker's own lines: the part of a line from a
random key on, which the child alone gets. The rest is escaped, so code that writes to every descriptor it holds
(conftest.py's import; a file, off Linux) still cannot give a file's end line.
"""

import os
import resource
import select
import subprocess
import sys
import threading
import time
import traceback

# The starts of the end lines the pool reads (fileeach.sh's fe_pool()): a line of a file's output never starts so.
_ENDS = (b'-- ok ', b'-- FAIL ', b'-- timeout ')
# Set by _guard() for its child alone: the descriptor of the pipe that gives the child its key.
_KEY = 'CONVEYOR_PYTEST_WORKER_KEY_FD'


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


class _Red:
    """A pytest plugin for CONVEYOR_TEST_RED, the path a pool worker gets under the rule Stop a card's tests at the
    first failure: it makes that file at the file's first failed report (a case's call, setup or teardown; an xfail is
    none), so the pool stops its other workers then, while this file runs to its end (conveyor/README.md, Control)."""

    def __init__(self, path):
        self.path = path

    def pytest_runtest_logreport(self, report):
        if self.path and report.failed:
            try:
                with open(self.path, 'a'):
                    pass
            except OSError:
                pass  # the run goes on, and the file's end line still stops the others
            self.path = ''


def _pytest(pytest, args):
    """pytest's exit status on the args, with _Red when CONVEYOR_TEST_RED is set; 1 when pytest itself raises."""
    red = os.environ.get('CONVEYOR_TEST_RED', '')
    try:
        return int(pytest.main(args, plugins=[_Red(red)]) if red else pytest.main(args))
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


def _escaped(buf, data, key=b''):
    """(the whole lines of buf + data, each that starts as an end line does (_ENDS) with a space before it; the rest).
    With a key, a line's part from the key on is a line of the worker's own (_guard()): kept as it is, the key cut."""
    *lines, rest = (buf + data).split(b'\n')
    out = []
    for x in lines:
        x, _, mine = x.partition(key) if key else (x, b'', b'')
        out.append((b' ' + x if x.startswith(_ENDS) else x) + mine + b'\n')
    return b''.join(out), rest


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


def _relay(r, to, done, key=b''):
    """Copies the file's output from the pipe r to the descriptor to, each line that starts as an end line does
    (_ENDS) with a space before it (a worker's line kept, with a key: _escaped()), until the pipe ends or, once done()
    is true, nothing more waits in it. Closes r."""
    buf = b''
    try:
        while True:
            fin = done()
            if select.select([r], [], [], 0 if fin else 0.05)[0]:
                data = os.read(r, 65536)
                if not data:
                    break
                out, buf = _escaped(buf, data, key)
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


def _guard(argv):
    """The worker as the pool starts it, which runs no project code: it starts its own command line again as a child
    (_serve()), whose stdout and stderr are one pipe, and gives the child a random key through a pipe of its own. Of
    each line the child writes, only the part from the key on is a line of the child's own, kept as it is; the rest is
    escaped (_relay()). Code in the child (the root's conftest.py, a file off Linux) can write to each descriptor it
    holds, but none of them reaches the result stream as it is. Returns the child's exit status (1 for a signal)."""
    key = os.urandom(16).hex().encode()
    # The command line as started, the interpreter's options with it; before Python 3.10 (no sys.orig_argv), the
    # script and its arguments alone.
    again = sys.orig_argv[1:] if hasattr(sys, 'orig_argv') else sys.argv
    kr, kw = os.pipe()
    r, w = os.pipe()
    try:
        p = subprocess.Popen([sys.executable, *again], stdout=w, stderr=w, pass_fds=(kr,),
                             env=dict(os.environ, **{_KEY: str(kr)}))
    except BaseException:
        for fd in (r, w, kr, kw):
            os.close(fd)
        raise
    os.close(w)
    os.close(kr)
    try:
        _write(kw, key)
    except OSError:
        pass  # the child ended before it read its key: its exit status says why
    os.close(kw)
    _relay(r, 1, lambda: p.poll() is not None, key)
    code = p.wait()
    return code if code >= 0 else 1


def main(argv):
    """The guard (_guard()) as the pool starts the worker; in the guard's child, the worker itself (_serve())."""
    fd = os.environ.pop(_KEY, None)
    if fd is None:
        return _guard(argv)
    with os.fdopen(int(fd), 'rb') as f:
        key = f.read()
    if len(key) != 32:
        sys.stderr.write(f'conveyor_pytest_worker: the key from descriptor {fd} is {len(key)} bytes, not 32\n')
        return 1
    return _serve(argv, key)


def _serve(argv, key=b''):
    """Runs each file read on stdin; each line of the worker's own (`==`, `TESTRUN sec`, the end line) starts with key."""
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
            _write(res, key + os.fsencode(f'== {path}\n'))
            ok, sec, cpu = _run(pytest, list(argv) + [path], res, (err,))
            stray.drain(res)
            _write(res, key + os.fsencode(f'TESTRUN sec\t{path}\t{sec:.3f}\t{cpu:.3f}\n') +
                   key + os.fsencode(f'-- {"ok" if ok else "FAIL"} {path}\n'))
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

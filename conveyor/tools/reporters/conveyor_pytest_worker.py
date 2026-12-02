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
"""

import os
import resource
import sys
import time
import traceback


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


def _run(pytest, args):
    """Runs one file; returns (passed, clock seconds, CPU seconds)."""
    t0 = time.monotonic()
    if _forks():
        pid = os.fork()
        if pid == 0:
            code = 1
            try:
                code = _pytest(pytest, args)
            finally:
                sys.stdout.flush()
                sys.stderr.flush()
                os._exit(code if 0 <= code < 256 else 1)
        _, status, use = os.wait4(pid, 0)
        return os.waitstatus_to_exitcode(status) == 0, time.monotonic() - t0, use.ru_utime + use.ru_stime
    c0, before = _tree_cpu(), set(sys.modules)
    try:
        code = _pytest(pytest, args)
    finally:
        root = os.getcwd()
        for m in [m for m in set(sys.modules) - before if _ours(m, root)]:
            del sys.modules[m]
    return code == 0, time.monotonic() - t0, _tree_cpu() - c0


def main(argv):
    import pytest
    _conftest()
    out = sys.stdout
    for line in sys.stdin:
        path = line.rstrip('\r\n')
        if not path.strip():
            continue
        out.write(f'== {path}\n')
        out.flush()
        sys.stderr.flush()
        ok, sec, cpu = _run(pytest, list(argv) + [path])
        sys.stderr.flush()
        out.write(f'TESTRUN sec\t{path}\t{sec:.3f}\t{cpu:.3f}\n-- {"ok" if ok else "FAIL"} {path}\n')
        out.flush()
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))

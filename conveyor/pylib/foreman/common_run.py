# SPDX-License-Identifier: Apache-2.0
"""One command run for the Foreman, with or without a time limit (_limited). common.py gives these names to its callers."""
import os
import signal
import subprocess
import sys
import threading

# The processes _limited waits on now: a watcher stopped by TERM (watch_conveyor.py) ends them with it, as one with a
# limit has a process group of its own (start_new_session), which the TERM a stop sends to the watcher's does not reach.
LIVE = []


def _errpipe(err):
    """The stderr of a run that sends it to err: (the fd the run writes, the fd read, or None, the file to close)."""
    if callable(err):
        r, w = os.pipe()
        return w, r
    try:
        return os.open(err, os.O_WRONLY | os.O_APPEND | os.O_CREAT | os.O_CLOEXEC, 0o666), None
    except OSError:
        return subprocess.DEVNULL, None


def _hear(r, sink):
    """Calls sink with each line read from fd r (less its newline) as it comes, until the pipe ends."""
    with os.fdopen(r, "rb") as f:
        for line in f:
            sink(line.decode("utf-8", "surrogateescape").rstrip("\n"))


INHERIT = object()  # err=INHERIT: the run's stderr is this process's own, as a bash command's is


class _NoInput(OSError):
    """The file a run's stdin comes from could not be opened: bash ends such a command 1, before it runs."""


def _start(argv, infile, inherit, w, env, limit):
    """Starts argv for _limited, its stdin the file infile names (else none), its stderr w, which is closed here once
    the run has it, as is the stdin file."""
    try:
        try:
            sin = open(infile, "rb") if infile else subprocess.DEVNULL  # noqa: SIM115 - closed below, once the run has it
        except OSError as e:
            print(f"bash: {infile}: {e.strerror}", file=sys.stderr)
            raise _NoInput(e.errno, e.strerror) from e
        try:
            return subprocess.Popen(argv, stdin=sin, stdout=None if inherit else subprocess.PIPE, stderr=w, env=env,
                                    start_new_session=limit is not None)
        finally:
            if not isinstance(sin, int):
                sin.close()
    finally:
        if isinstance(w, int) and w >= 0:
            os.close(w)


def _signal(p, sig):
    """Sends sig to the process group of p. macOS gives EPERM for a group whose processes have ended and are not yet
    collected, or may not be signaled: the caller's next wait, which has a limit, covers both."""
    try:
        os.killpg(p.pid, sig)
    except (ProcessLookupError, PermissionError):
        pass


def _limited(argv, limit=None, merge=False, env=None, err=None, infile=None, inherit=False):
    """Runs argv with no stdin (or the file infile names, as `< "$ASK_IN"`), as `timeout -k 2 <limit>` does with a
    limit: in a process group of its own, which is sent TERM at the limit (exit 124) and KILL 2 s after (exit 137, with
    the output so far when a process still holds the pipe 2 s after that);
    with no limit, in this process's group, as bash runs a command, so a TERM to the group (a waiter's stop of the
    watcher, sent from an ask of the tests' seam too) reaches both. (exit, stdout); with inherit, stdout is this
    process's own and comes back "". stderr on stdout with merge, else to err: dropped (None), this process's own
    (INHERIT), added to the file err names, or each line given to the function err as it comes (`2> >(...)`)."""
    w, r = ((subprocess.STDOUT, None) if merge else (subprocess.DEVNULL, None) if err is None
            else (None, None) if err is INHERIT else _errpipe(err))
    try:
        p = _start(argv, infile, inherit, w, env, limit)
    except OSError as e:
        if r is not None:
            os.close(r)
        return (1 if isinstance(e, _NoInput) else 127), ""
    hear = None
    if r is not None:
        hear = threading.Thread(target=_hear, args=(r, err), daemon=True)
        hear.start()
    LIVE.append(p)
    grace = 2
    try:
        out, _ = p.communicate(timeout=limit)
        rc = p.returncode
    except subprocess.TimeoutExpired:
        _signal(p, signal.SIGTERM)
        rc = 124
        try:
            out, _ = p.communicate(timeout=2)
        except subprocess.TimeoutExpired:
            _signal(p, signal.SIGKILL)
            rc = 137
            try:
                out, _ = p.communicate(timeout=2)
            except subprocess.TimeoutExpired as e:
                out, grace = e.output, 0  # the thread had these 2 s too
                p.poll()  # collects the run when only a process left under it holds the pipe
                if p.stdout:
                    p.stdout.close()
    finally:
        LIVE.remove(p)
    if hear is not None:
        hear.join(grace)  # a process left under the run can hold the pipe open: its lines after that are not waited for
    return rc, (out or b"").decode("utf-8", "surrogateescape")

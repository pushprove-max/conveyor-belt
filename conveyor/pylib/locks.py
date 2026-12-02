# SPDX-License-Identifier: Apache-2.0
"""The engine's file locks, for its Python modules: the same flock(2) lock on the same file as the bash engine's
`flock <fd>` on `<fd>>><file>` (locked(), lib/records.sh, and each other lock file of the engine), so a Python caller
and a bash one exclude each other while the port from bash goes on. The file is opened for append and made when it
is missing, as `>>` does; the lock is let go when the block ends (the file is closed).

A caller that runs inside a bash caller's lock (a module that claim.sh runs under locked()) never takes it again: a
second flock on a file opened again waits for the first one to be let go, for ever."""
import contextlib
import fcntl
import os


@contextlib.contextmanager
def held(path, shared=False, wait=True):
    """The lock on path held through the block: exclusive (flock -x, the bash default) or shared (flock -s). With wait
    false it is not waited for: BlockingIOError when another holder has it (flock -n). Yields the file's descriptor."""
    fd = os.open(path, os.O_WRONLY | os.O_APPEND | os.O_CREAT | os.O_CLOEXEC, 0o666)
    try:
        fcntl.flock(fd, (fcntl.LOCK_SH if shared else fcntl.LOCK_EX) | (0 if wait else fcntl.LOCK_NB))
        yield fd
    finally:
        os.close(fd)

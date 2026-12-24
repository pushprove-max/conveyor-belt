# SPDX-License-Identifier: Apache-2.0
"""Keep fixture cleanup outside the process tree that Conveyor freezes and kills."""
import os
import signal
import socket
import subprocess
import sys
import tempfile
from contextlib import ExitStack


def fixture_dir(add_cleanup, prefix, limit=None):
    owner = subprocess.Popen([sys.executable, '-S', __file__, prefix, '' if limit is None else str(limit)],
                             stdin=subprocess.PIPE, stdout=subprocess.PIPE)

    def finish():
        owner.stdin.close()
        if owner.wait():
            raise RuntimeError(f'failed to clean up {prefix} fixture')

    add_cleanup(finish)
    with owner.stdout:
        path = os.fsdecode(owner.stdout.readline().removesuffix(b'\n'))
    if not path:
        raise RuntimeError(f'failed to create {prefix} fixture')
    return path


# test-file.sh also invokes helpers in this folder with no arguments.
if __name__ == '__main__' and sys.argv[1:]:
    # Keep a waitable child for Popen and Bash coproc. Only create files once
    # the intermediate parent has exited and freeze() cannot reach the worker.
    launcher, worker = socket.socketpair()
    pid = os.fork()
    if pid:
        worker.close()
        if os.waitpid(pid, 0)[1]:
            sys.exit(1)
        launcher.sendall(b'1')
        sys.exit(0 if launcher.recv(1) == b'1' else 1)
    launcher.close()
    os.setsid()
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
    if os.fork():
        os._exit(0)
    if worker.recv(1) != b'1':
        sys.exit(1)
    base = os.path.realpath(os.environ.get('TMPDIR') or tempfile.gettempdir())
    with ExitStack() as stack:
        for i in range(1, len(sys.argv), 2):
            prefix, limit = sys.argv[i:i + 2]
            folder = tempfile.TemporaryDirectory(prefix=prefix, dir=base)
            # A zero limit tests the literal /tmp/ct-<uid> fallback.
            if limit and len(os.fsencode(folder.name)) > int(limit):
                folder.cleanup()
                folder = tempfile.TemporaryDirectory(prefix=prefix, dir='/tmp')
            print(stack.enter_context(folder), flush=True)
        sys.stdin.buffer.read()
    try:
        worker.sendall(b'1')
    except BrokenPipeError:
        pass  # The test tree was killed, so nobody is waiting for the result.

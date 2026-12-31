# SPDX-License-Identifier: Apache-2.0
"""Fixture folders of the Board tests are removed even when Conveyor kills the whole test process tree."""
import json
import os
import subprocess
import sys
import unittest

from fixture_dir import fixture_dir

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(HERE)))


class FixtureDirTests(unittest.TestCase):
    def test_kill_removes_read_only_project_and_short_socket(self):
        # Killing just the test process misses owners that die in Conveyor's recursive shutdown.
        base = fixture_dir(self.addCleanup, 'long-' + 'x' * 90)
        # The owners inherit stderr, so EOF waits for cleanup without polling.
        child = subprocess.run(['bash', '-ec', """
HERE=$1/conveyor
. "$HERE/lib/run.sh"
. ./socket_fixture.sh
shift
coproc {
    socket_test_dirs /tmux.sock
    echo "$SOCKET_FIXTURE"
    echo "$T"
    "$@"
    socket_finish
}
pid=$COPROC_PID
read -r folder <&"${COPROC[0]}"
read -r work <&"${COPROC[0]}"
read -r paths <&"${COPROC[0]}"
echo "$folder"
echo "$work"
echo "$paths"
kill -KILL $(freeze "$pid")
wait "$pid"
""", 'shutdown', ROOT, sys.executable, '-c', """
import atexit, json, os, signal, socket, sys
sys.path.insert(0, sys.argv[1])
from fixture_dir import fixture_dir
top = fixture_dir(atexit.register, 'project.')
sock_path = os.path.join(fixture_dir(atexit.register, 'ct-', 96), 't.sock')
sock = socket.socket(socket.AF_UNIX)
sock.bind(sock_path)
data = os.path.join(top, 'data')
os.makedirs(os.path.join(data, 'versions'))
os.chmod(data, 0o500)
print(json.dumps([top, sock_path]), flush=True)
signal.pause()
""", HERE], cwd=HERE, env=dict(os.environ, TMPDIR=base),
                               capture_output=True, timeout=15, check=False)
        self.assertEqual(child.returncode, 137, child.stderr)
        folder, work, paths = child.stdout.splitlines()
        self.assertFalse(os.path.lexists(folder), folder)
        self.assertFalse(os.path.lexists(work), work)
        top, sock = json.loads(paths)
        self.assertEqual(os.path.dirname(top), base)
        self.assertFalse(os.path.lexists(top), top)
        self.assertFalse(os.path.lexists(os.path.dirname(sock)), sock)


if __name__ == '__main__':
    unittest.main()

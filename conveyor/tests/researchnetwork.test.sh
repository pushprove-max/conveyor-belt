#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Engine cases: research shell network access.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=researchnetwork \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# The network block stopped HTTP clones. Opening HTTP must not expose host sockets or tracked files.
t_researchnetwork() {
  setup '[]'
  local -x CONVEYOR_RESEARCH_REPORTS=$R/reports CONVEYOR_RESEARCH_DIR=$T/$CASE/lanes/research TMPDIR=$T/$CASE/tmp
  mkdir -p "$CONVEYOR_RESEARCH_REPORTS" "$CONVEYOR_RESEARCH_DIR" "$TMPDIR" || fail "make research folders"
  git -C "$R" update-server-info || fail "prepare fixture for HTTP clone"
  (cd "$R" && NO_PROXY=127.0.0.1 no_proxy=127.0.0.1 python3 - "$SRC/lanes/research-bash" <<'PY'
import functools
import http.server
import socket
import subprocess
import sys
import threading

handler = functools.partial(http.server.SimpleHTTPRequestHandler, directory=".git")
with http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler) as server, socket.socket(socket.AF_UNIX) as listener:
    listener.bind("test.sock")
    listener.listen()
    thread = threading.Thread(target=server.serve_forever, args=(0.05,))
    thread.start()
    try:
        subprocess.run([sys.argv[1], "-c", 'python3 - "$1"', "research", f"http://127.0.0.1:{server.server_port}"],
                       check=True, timeout=30, text=True, input="""
import errno
import os
import pathlib
import socket
import subprocess
import sys
import urllib.request

try:
    with socket.socket(socket.AF_UNIX) as client:
        client.connect("test.sock")
except PermissionError:
    pass
else:
    raise AssertionError("research shell reached the host Unix socket")
try:
    with open("a.txt", "a") as tracked:
        tracked.write("changed")
except OSError as error:
    if error.errno not in (errno.EROFS, errno.EACCES, errno.EPERM):
        raise
else:
    raise AssertionError("research shell wrote to tracked a.txt")
url = sys.argv[1]
with urllib.request.urlopen(url + "/HEAD", timeout=5) as response:
    assert response.read() == pathlib.Path(".git/HEAD").read_bytes()
clone = pathlib.Path(os.environ["CONVEYOR_RESEARCH_DIR"]) / "clone"
subprocess.run(["git", "clone", url, clone], check=True)
assert (clone / "a.txt").read_bytes() == pathlib.Path("a.txt").read_bytes()
""")
    finally:
        server.shutdown()
        thread.join()
PY
  ) || fail "research shell HTTP, clone or isolation check failed"
}

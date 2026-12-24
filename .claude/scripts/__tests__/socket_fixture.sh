# SPDX-License-Identifier: Apache-2.0
# The coprocess pipe belongs to this shell alone. Its owner removes the socket even on SIGKILL.
socket_fixture() {
  coproc SOCKET_OWNER { exec python3 -S "${BASH_SOURCE[0]%/*}/fixture_dir.py" "$@"; }
  socket_pid=$SOCKET_OWNER_PID
  socket_fd=${SOCKET_OWNER[1]}
  IFS= read -r SOCKET_FIXTURE <&"${SOCKET_OWNER[0]}" && [ -d "$SOCKET_FIXTURE" ]
}

# Own both the literal /tmp/ct- fallback and the test tree with its longest socket.
socket_test_dirs() {
  local LC_ALL=C
  socket_fixture ct- 0 cts. "$((103 - ${#1}))"
  IFS= read -r T <&"${SOCKET_OWNER[0]}" && [ -d "$T" ]
}

socket_finish() {
  exec {socket_fd}>&-
  wait "$socket_pid"
}

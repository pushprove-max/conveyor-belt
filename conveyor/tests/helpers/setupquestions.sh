# SPDX-License-Identifier: Apache-2.0
# Case helpers of the setup questions (setupquestions.test.sh, setupdetect.test.sh).

# Build failing claude/codex stubs so every setup --questions --json run proves zero model or route calls.
sq_nocli() { # <bin-dir> <log-file>
  mkdir -p "$1"; : > "$2"
  # stub: records and fails any non-version claude call so tests prove setup makes no model calls.
  printf '#!/bin/sh\n[ "${1:-}" = --version ] && { echo "2.1.337 (Claude Code)"; exit 0; }\necho "claude $*" >> "%s"\nexit 1\n' "$2" > "$1/claude"
  # stub: records and fails any codex call so tests prove setup makes no model calls.
  printf '#!/bin/sh\necho "codex $*" >> "%s"\nexit 1\n' "$2" > "$1/codex"
  chmod +x "$1/claude" "$1/codex" || fail "could not chmod nocli stubs"
}

# A claude whose login works, on its own and through the proxy.
sq_okcli() { # <bin-dir>
  mkdir -p "$1"
  # stub: answers OK to each route check, so a test needs no login and makes no paid call.
  printf '#!/bin/sh\n[ "${1:-}" = --version ] && { echo "2.1.337 (Claude Code)"; exit 0; }\nprintf '\''{"type":"result","result":"OK"}\\n'\''\n' > "$1/claude"
  chmod +x "$1/claude" || fail "could not chmod okcli claude stub"
}

# A local server that setup takes for Claude's API proxy, and for the Anthropic API when CONVEYOR_ANTHROPIC_API names it:
# its port in PXPORT, its process in PXPID, which the case stops.
sq_proxy() {
  exec 3< <(exec python3 -u -c 'import http.server
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200); self.end_headers(); self.wfile.write(b"{}")
    def do_POST(self):
        self.send_response(400); self.end_headers(); self.wfile.write(b"{\"type\":\"error\"}")
    def log_message(self, *a): pass
s = http.server.HTTPServer(("127.0.0.1", 0), H)
print(s.server_port, flush=True)
s.serve_forever()')
  PXPID=$!
  read -r PXPORT <&3 || { exec 3<&-; fail "could not start the stub proxy"; }
  exec 3<&-
}

# Run setup in $S with optional env vars, saving stdout in OUT, stderr in ERR, and exit code in RC.
sq_run() {
  local o=$T/$CASE/sq.out e=$T/$CASE/sq.err
  RC=0
  (cd "$S" && "$@") >"$o" 2>"$e" || RC=$?
  OUT=$(cat "$o"); ERR=$(cat "$e")
}

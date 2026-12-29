#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Real-caller tests for issue #3958: setup, heldstart, doctor, control, presetnewestgh, and requires.sh
# across all five issue trackers (github, gitlab, azure-devops, linear, local) and local folder origins.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/doctor.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/linear.sh"
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Shared failing gh stub: logs every invocation and exits 99 so non-GitHub tests prove gh is never called.
st_fail_gh() { # <bin-dir> <log-file>
  mkdir -p "$1"
  # stub: fails on every call to prove non-GitHub trackers and forge=none never invoke gh
  cat > "$1/gh" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> ${2@Q}
echo "unexpected gh call: \$*" >&2
exit 99
EOF
  chmod +x "$1/gh" || fail "could not chmod failing gh stub"
}

# Start a Python stdlib HTTPServer from <script> in the background, receiving its bound port over a FIFO.
st_start_server() { # <script> <port-fifo> <log-file> -> sets ST_PID and ST_PORT
  local script=$1 portf=$2 logf=$3
  rm -f "$portf" "$logf"
  mkfifo "$portf" || fail "could not create port FIFO"
  python3 "$script" "$portf" "$logf" </dev/null >/dev/null 2>&1 &
  ST_PID=$!
  ST_PORT=$(cat "$portf")
  rm -f "$portf"
  [ -n "$ST_PORT" ] || { st_stop_pid "$ST_PID"; fail "stand-in server did not report port"; }
}

# Stand-in Azure DevOps REST 7.1 server: returns work items [4 (open), 9 (closed)] in ascending ID order.
st_write_azdo_server() { # <file>
  cat > "$1" <<'PY'
import http.server, json, sys, urllib.parse
port_file, log_file = sys.argv[1], sys.argv[2]
ITEMS = {
    4: {"id": 4, "fields": {"System.Title": "Open ADO", "System.State": "New", "System.WorkItemType": "Issue", "System.Tags": "bug", "System.CreatedBy": {"uniqueName": "owner@example.com"}}, "relations": []},
    9: {"id": 9, "fields": {"System.Title": "Closed ADO", "System.State": "Closed", "System.WorkItemType": "Issue", "System.Tags": "", "System.CreatedBy": {"uniqueName": "owner@example.com"}}, "relations": []},
}
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): return
    def _send(self, code, data):
        raw = json.dumps(data).encode("utf-8")
        self.send_response(code); self.send_header("Content-Type", "application/json"); self.send_header("Content-Length", str(len(raw))); self.end_headers(); self.wfile.write(raw)
    def _log(self, body=None):
        with open(log_file, "a", encoding="utf-8") as f:
            f.write(json.dumps({"method": self.command, "path": self.path, "body": body}) + "\n")
    def do_GET(self):
        self._log(); p = urllib.parse.urlsplit(self.path).path
        if p.endswith("/_apis/projects/myproj/teams"): self._send(200, {"value": []})
        elif p.endswith("/_apis/projects/myproj"): self._send(200, {"name": "myproj", "visibility": "private"})
        elif p.endswith("/_apis/wit/workitemtypes/Issue/states"): self._send(200, {"value": [{"name": "New"}, {"name": "Closed"}]})
        elif "/_apis/wit/workitems/" in p and p.endswith("/updates"): self._send(200, {"value": []})
        elif p.endswith("/_apis/wit/tags"): self._send(200, {"value": [{"name": "bug"}]})
        else: self._send(404, {"message": f"unexpected GET {p}"})
    def do_POST(self):
        n = int(self.headers.get("Content-Length") or 0)
        body = json.loads(self.rfile.read(n).decode("utf-8")) if n else {}
        self._log(body); p = urllib.parse.urlsplit(self.path).path
        if p.endswith("/_apis/wit/wiql"):
            q = body.get("query", "")
            ids = [4] if "'New'" in q else [4, 9]
            self._send(200, {"workItems": [{"id": i} for i in ids]})
        elif p.endswith("/_apis/wit/workitemsbatch"):
            ids = body.get("ids") or []
            self._send(200, {"value": [ITEMS[i] for i in ids if i in ITEMS]})
        else: self._send(404, {"message": f"unexpected POST {p}"})
srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), H)
with open(port_file, "w", encoding="utf-8") as f: f.write(str(srv.server_address[1]) + "\n")
srv.serve_forever()
PY
}

# Stand-in Linear issues JSON: open issue ENG-6 and closed issue ENG-12 for lin_write_server() (helpers/linear.sh).
st_lin_issues_json() {
  cat <<'JSON'
[
  {"id": "i-6", "identifier": "ENG-6", "number": 6, "title": "Open Lin", "description": "", "url": "http://127.0.0.1/ENG-6", "priority": 2, "state": {"id": "st-todo", "name": "Todo", "type": "unstarted", "position": 0}, "labels": {"nodes": [{"id": "lb-1", "name": "bug"}]}, "creator": {"id": "u-1", "displayName": "owner"}, "createdAt": "2026-12-01T00:00:00Z", "updatedAt": "2026-12-01T00:00:00Z", "project": null, "projectMilestone": null, "cycle": null, "parent": null},
  {"id": "i-12", "identifier": "ENG-12", "number": 12, "title": "Closed Lin", "description": "", "url": "http://127.0.0.1/ENG-12", "priority": 0, "state": {"id": "st-done", "name": "Done", "type": "completed", "position": 1}, "labels": {"nodes": []}, "creator": {"id": "u-1", "displayName": "owner"}, "createdAt": "2026-12-02T00:00:00Z", "updatedAt": "2026-12-02T00:00:00Z", "project": null, "projectMilestone": null, "cycle": null, "parent": null}
]
JSON
}

# Python wrapper serving GitLab REST/GraphQL via urllib.request.build_opener while real pylib.tracker runs end to end.
st_write_gitlab_py() { # <bin-dir> <log-file>
  local real_py
  real_py=$(type -P python3) || fail "python3 not found"
  mkdir -p "$1"
  cat > "$1/python3" <<EOF
#!/usr/bin/env bash
set -u
REAL_PY=${real_py@Q}
if [ -n "\${ST_GL_LOG:-}" ] && [ "\${1:-}" = -S ] && [ "\${2:-}" = -c ] && { [ "\${4:-}" = pylib.tracker ] || [ "\${4:-}" = pylib.tracker.cli ]; }; then
  shift 3
  exec "\$REAL_PY" -S -c '
import io, json, os, runpy, sys, urllib.parse
if sys.path[:1] == [""]: del sys.path[0]
mod = sys.argv.pop(1)
from pylib.forge import gitlab as fg
log_path = os.environ["ST_GL_LOG"]
lbl_path = log_path + ".labels"
if not os.path.exists(lbl_path):
    with open(lbl_path, "w", encoding="utf-8") as f: json.dump([{"name": "bug", "color": "#ff0000", "description": ""}], f)
ISSUES = [
    {"iid": 2, "title": "Open GL", "description": "", "state": "opened", "labels": ["bug"], "web_url": "https://gitlab.example.com/acme/app/-/issues/2", "author": {"username": "owner"}, "created_at": "2026-12-01T00:00:00Z", "updated_at": "2026-12-01T00:00:00Z"},
    {"iid": 8, "title": "Closed GL", "description": "", "state": "closed", "labels": [], "web_url": "https://gitlab.example.com/acme/app/-/issues/8", "author": {"username": "owner"}, "created_at": "2026-12-02T00:00:00Z", "updated_at": "2026-12-02T00:00:00Z"},
]
class _Resp:
    def __init__(self, body):
        self._buf = io.BytesIO(json.dumps(body).encode("utf-8"))
        self.headers = {}
    def read(self, n=-1): return self._buf.read(n)
    def __enter__(self): return self
    def __exit__(self, *a): return None
class _Opener:
    def open(self, req, timeout=None):
        u = urllib.parse.urlsplit(req.full_url); p = u.path; q = urllib.parse.parse_qs(u.query)
        raw = req.data.decode("utf-8") if req.data else ""
        body = json.loads(raw) if raw else None
        with open(log_path, "a", encoding="utf-8") as f:
            f.write(json.dumps({"method": req.get_method(), "path": p, "body": body}) + "\n")
        if p == "/api/v4/user": return _Resp({"username": "owner"})
        if p.endswith("/api/v4/projects/acme%2Fapp"): return _Resp({"path_with_namespace": "acme/app", "visibility": os.environ.get("ST_GL_VIS", "private")})
        if p.endswith("/members/all"): return _Resp([])
        if p.endswith("/notes"): return _Resp([])
        if p.endswith("/api/graphql"): return _Resp({"data": {"project": {"workItems": {"nodes": [], "pageInfo": {"hasNextPage": False, "endCursor": None}}}}})
        if p.endswith("/labels"):
            with open(lbl_path, "r", encoding="utf-8") as f: lbls = json.load(f)
            if req.get_method() == "POST":
                item = {"name": body["name"], "color": body.get("color"), "description": body.get("description") or ""}
                lbls.append(item)
                with open(lbl_path, "w", encoding="utf-8") as f: json.dump(lbls, f)
                return _Resp(item)
            return _Resp(lbls)
        if p.endswith("/issues"):
            st = (q.get("state") or ["opened"])[0]
            return _Resp([i for i in ISSUES if st == "all" or i["state"] == st])
        return _Resp({})
fg.urllib.request.build_opener = lambda *a: _Opener()
runpy.run_module(mod, run_name="__main__", alter_sys=True)
' "\$@"
fi
exec "\$REAL_PY" "\$@"
EOF
  chmod +x "$1/python3" || fail "could not chmod gitlab python3 wrapper"
}

# Prepare a fresh copy of the un-setup sample repo + host file + origin.git in $S.
st_fresh_sample() { # <name> [remote-url]
  export CASE=$1
  doctor_sample
  cp -a "$FIXTURE.sample/origin.git" "$T/$CASE/origin.git" \
    || fail "could not copy origin.git"
  if [ -n "${2-}" ]; then
    git -C "$S" remote set-url origin "$2" && git -C "$S" update-ref refs/remotes/origin/trunk HEAD \
      && git -C "$S" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/trunk \
      || fail "could not set remote url $2"
  else
    git -C "$S" remote set-url origin "$T/$CASE/origin.git" || fail "could not set local origin"
  fi
}

# Seed an open issue (#3) and a closed issue (#7) in Local tracker state storage before setup runs.
st_seed_local() { # <repo>
  local d=$1/conveyor/state/local-issues
  mkdir -p "$d"
  cat > "$d/0003.md" <<'EOF'
---
number: 3
title: "Open local issue"
state: "open"
stateReason: null
labels: ["bug"]
milestone: null
createdAt: "2026-12-01T00:00:00Z"
closedAt: null
author: "owner"
---
Open body
<!-- conveyor:comments -->
EOF
  cat > "$d/0007.md" <<'EOF'
---
number: 7
title: "Closed local issue"
state: "closed"
stateReason: "COMPLETED"
labels: []
milestone: null
createdAt: "2026-12-02T00:00:00Z"
closedAt: "2026-12-02T01:00:00Z"
author: "owner"
---
Closed body
<!-- conveyor:comments -->
EOF
  printf '8\n' > "$d/.next-id"
}

st_stop_pid() { # <pid>
  [ -z "${1-}" ] || { kill "$1" 2>/dev/null || :; wait "$1" 2>/dev/null || :; }
}

# Bug caught (D1, D3): GitHub setup with --tracker-file failed to keep the tracker block or hold open issues.
t_setuptrackergithub() {
  local base=$CASE tf out rc
  st_fresh_sample "${base}" "https://github.com/example/sample.git"
  printf '[{"number":2,"state":"open"},{"number":5,"state":"closed"}]\n' > "$G/issues"
  tf=$T/$CASE/tracker.json
  printf '{"type":"github"}\n' > "$tf"
  out=$(cd "$S" && bash "$X" setup --owner Dana --product src/ --test t --tracker-file "$tf" --fast-lane no --research-lane no --spine no --survey no --pin 2>&1); rc=$?
  [ "$rc" = 0 ] || fail "github setup failed: rc=$rc out=$out"
  jq -e '.tracker == {"type":"github"}' "$S/.conveyor/project.json" >/dev/null \
    || fail "github pack tracker mismatch: $(cat "$S/.conveyor/project.json")"
  jq -e '.start == "held" and .held == [2] and .startHeld == [{"from":5,"to":null}]' "$S/conveyor/state/control.json" >/dev/null \
    || fail "github control record mismatch: $(cat "$S/conveyor/state/control.json")"
}

# Bug caught (D1, D2, D3): Local setup invoked gh, dropped the tracker block, missed labels, or failed to hold open issues.
t_setuptrackerlocal() {
  local fbin ghlog tf out rc
  st_fresh_sample "$CASE"
  fbin=$T/$CASE/failgh; ghlog=$T/$CASE/gh.log
  st_fail_gh "$fbin" "$ghlog"
  st_seed_local "$S"
  tf=$T/$CASE/tracker.json
  printf '{"type":"local","storage":"state","forge":"none"}\n' > "$tf"
  out=$(cd "$S" && PATH="$fbin:$PATH" bash "$X" setup --owner Dana --product src/ --test t --tracker-file "$tf" --fast-lane no --research-lane no --spine no --survey no --pin 2>&1); rc=$?
  [ "$rc" = 0 ] || fail "local setup failed: rc=$rc out=$out"
  [ ! -e "$ghlog" ] || fail "local setup invoked gh: $(cat "$ghlog")"
  jq -e '.tracker == {"type":"local","storage":"state","forge":"none"}' "$S/.conveyor/project.json" >/dev/null \
    || fail "local pack tracker mismatch: $(cat "$S/.conveyor/project.json")"
  jq -e '.start == "held" and .held == [3] and .startHeld == [{"from":7,"to":null}]' "$S/conveyor/state/control.json" >/dev/null \
    || fail "local control record mismatch: $(cat "$S/conveyor/state/control.json")"
  [ -f "$S/conveyor/state/local-issues/labels.json" ] && jq -e 'map(.name) | index("awaiting-deploy") != null' "$S/conveyor/state/local-issues/labels.json" >/dev/null \
    || fail "local setup did not create awaiting-deploy label"
}

# Bug caught (D1, D2, D3, D4): Azure DevOps setup invoked gh, picked the oldest ID from ascending WIQL output,
# or tried to create labels despite create_label=false instead of printing one skip line.
t_setuptrackerazdo() {
  local base=$CASE ST_PID='' ST_PORT='' fbin ghlog srvlog portf tf out rc want
  trap 'st_stop_pid "${ST_PID:-}"; chmod -R u+w "$T/$base" 2>/dev/null || :' EXIT
  st_fresh_sample "$base" "https://dev.azure.com/acme/myproj/_git/app"
  fbin=$T/$CASE/failgh; ghlog=$T/$CASE/gh.log; portf=$T/$CASE/az.fifo; srvlog=$T/$CASE/az.log
  st_fail_gh "$fbin" "$ghlog"
  st_write_azdo_server "$T/$CASE/az.py"
  st_start_server "$T/$CASE/az.py" "$portf" "$srvlog"
  want=$(jq -cn --arg h "http://127.0.0.1:$ST_PORT" '{type:"azure-devops",host:$h,org:"acme",project:"myproj",authRef:"ado-test"}')
  tf=$T/$CASE/tracker.json
  printf '%s\n' "$want" > "$tf"
  printf 'ado_tok_1234\n' | (cd "$S" && bash "$X" tracker auth set ado-test --type azure-devops --method token --host "http://127.0.0.1:$ST_PORT" --org acme --token-stdin) >/dev/null \
    || fail "azdo tracker auth set failed"
  out=$(cd "$S" && PATH="$fbin:$PATH" bash "$X" setup --owner Dana --product src/ --test t --tracker-file "$tf" --fast-lane no --research-lane no --spine no --survey no --pin 2>&1); rc=$?
  st_stop_pid "$ST_PID"; ST_PID=''
  [ "$rc" = 0 ] || fail "azdo setup failed: rc=$rc out=$out"
  [ ! -e "$ghlog" ] || fail "azdo setup invoked gh: $(cat "$ghlog")"
  jq -e --argjson w "$want" '.tracker == $w' "$S/.conveyor/project.json" >/dev/null \
    || fail "azdo pack tracker mismatch: $(cat "$S/.conveyor/project.json")"
  jq -e '.start == "held" and .held == [4] and .startHeld == [{"from":9,"to":null}]' "$S/conveyor/state/control.json" >/dev/null \
    || fail "azdo control record mismatch (expected held=[4], from=9): $(cat "$S/conveyor/state/control.json")"
  [ "$(grep -c 'skipping label creation: azure-devops does not support creating labels' <<<"$out")" = 1 ] \
    || fail "azdo setup did not print one skip-label line: $out"
  ! grep -q '/_apis/wit/tags' "$srvlog" \
    || fail "azdo setup unexpectedly called tags endpoint: $(cat "$srvlog")"
}

# Bug caught (D1, D2, D3): Linear setup (forge=none) invoked gh, failed to hold open issues, or skipped creating labels.
t_setuptrackerlinear() {
  # shellcheck disable=SC2034 # set by lin_mock_start and read by lin_mock_stop
  local base=$CASE LIN_PID='' LIN_PORT='' LIN_URL='' LIN_PORT_FILE='' LIN_LOG='' fbin ghlog srvlog tf out rc want
  trap 'lin_mock_stop; chmod -R u+w "$T/$base" 2>/dev/null || :' EXIT
  st_fresh_sample "$base"
  fbin=$T/$CASE/failgh; ghlog=$T/$CASE/gh.log; srvlog=$T/$CASE/lin.log
  st_fail_gh "$fbin" "$ghlog"
  LIN_ISSUES_JSON=$(st_lin_issues_json) lin_mock_start "$T/$CASE/linmock" "$srvlog"
  want=$(jq -cn --arg h "$LIN_URL" '{type:"linear",host:$h,team:"ENG",forge:"none",authRef:"lin-test"}')
  tf=$T/$CASE/tracker.json
  printf '%s\n' "$want" > "$tf"
  printf 'lin_tok_5678\n' | (cd "$S" && bash "$X" tracker auth set lin-test --type linear --method token --host "$LIN_URL" --token-stdin) >/dev/null \
    || fail "linear tracker auth set failed"
  out=$(cd "$S" && PATH="$fbin:$PATH" bash "$X" setup --owner Dana --product src/ --test t --tracker-file "$tf" --fast-lane no --research-lane no --spine no --survey no --pin 2>&1); rc=$?
  lin_mock_stop
  [ "$rc" = 0 ] || fail "linear setup failed: rc=$rc out=$out"
  [ ! -e "$ghlog" ] || fail "linear setup invoked gh: $(cat "$ghlog")"
  jq -e --argjson w "$want" '.tracker == $w' "$S/.conveyor/project.json" >/dev/null \
    || fail "linear pack tracker mismatch: $(cat "$S/.conveyor/project.json")"
  jq -e '.start == "held" and .held == [6] and .startHeld == [{"from":12,"to":null}]' "$S/conveyor/state/control.json" >/dev/null \
    || fail "linear control record mismatch: $(cat "$S/conveyor/state/control.json")"
  jq -se 'any(.[]; .query == "mutation" and .variables.input.name == "awaiting-deploy")' "$srvlog" >/dev/null \
    || fail "linear setup did not create awaiting-deploy label: $(cat "$srvlog")"

  # Bug caught (E1): setup --tracker-file on an existing GitHub pack (no tracker block) switched trackers
  # while cards ran or without holding the new tracker's open issues and updating startHeld.
  st_fresh_sample "${base}-switch" "https://github.com/example/sample.git"
  out=$(cd "$S" && bash "$X" setup --owner Dana --product src/ --test t --fast-lane no --research-lane no --spine no --survey no --pin 2>&1) \
    || fail "switch-baseline github setup failed: $out"
  jq -c '.start = "held" | .startHeld = [{"from":500,"to":null}] | .held = []' "$S/conveyor/state/control.json" > "$S/conveyor/state/control.tmp" \
    && mv "$S/conveyor/state/control.tmp" "$S/conveyor/state/control.json" || fail "could not seed github control.json"
  LIN_ISSUES_JSON=$(st_lin_issues_json) lin_mock_start "$T/$CASE/linmock2" "$T/$CASE/lin2.log"
  want=$(jq -cn --arg h "$LIN_URL" '{type:"linear",host:$h,team:"ENG",forge:"none",authRef:"lin-sw"}')
  tf=$T/$CASE/tracker-sw.json
  printf '%s\n' "$want" > "$tf"
  printf 'lin_tok_sw\n' | (cd "$S" && bash "$X" tracker auth set lin-sw --type linear --method token --host "$LIN_URL" --token-stdin) >/dev/null \
    || fail "linear switch auth set failed"
  # Active card must refuse the switch without modifying pack or control record.
  printf '{"card":"c20261222T000000-sample-99","issue":99,"step":"picked","time":"2026-12-22T00:00:00Z","result":"ok","sha":"","reason":"","repo":"sample"}\n' > "$S/conveyor/state/cards.jsonl"
  out=$(cd "$S" && bash "$X" setup --owner Dana --product src/ --test t --tracker-file "$tf" --fast-lane no --research-lane no --spine no --survey no --pin 2>&1); rc=$?
  [ "$rc" != 0 ] && grep -q 'c20261222T000000-sample-99' <<<"$out" \
    && ! jq -e 'has("tracker")' "$S/.conveyor/project.json" >/dev/null 2>&1 \
    && jq -e '.startHeld == [{"from":500,"to":null}] and .held == []' "$S/conveyor/state/control.json" >/dev/null \
    || fail "switch did not refuse while card ran: rc=$rc out=$out"
  printf '{"card":"ask-filing","issue":0,"step":"ask","time":"2026-12-22T00:00:00Z","result":"ok","sha":"","reason":"","repo":"sample"}\n' > "$S/conveyor/state/cards.jsonl"
  printf '{"card":"seats-99","issue":99,"step":"seats","time":"2026-12-22T00:00:01Z","result":"ok","sha":"","reason":"","repo":"sample"}\n' >> "$S/conveyor/state/cards.jsonl"
  out=$(cd "$S" && bash "$X" setup --owner Dana --product src/ --test t --tracker-file "$tf" --fast-lane no --research-lane no --spine no --survey no --pin 2>&1); rc=$?
  lin_mock_stop
  [ "$rc" = 0 ] || fail "filing or Pick for me usage blocked the tracker switch: rc=$rc out=$out"
  jq -e --argjson w "$want" '.tracker == $w' "$S/.conveyor/project.json" >/dev/null \
    || fail "linear switch pack mismatch: $(cat "$S/.conveyor/project.json")"
  jq -e '.start == "held" and .held == [6] and .startHeld == [{"from":12,"to":null}]' "$S/conveyor/state/control.json" >/dev/null \
    || fail "linear switch control record did not hold new tracker's open issues: $(cat "$S/conveyor/state/control.json")"
  CASE=$base
}

# Bug caught (D1, D2, D3): GitLab setup invoked gh, failed to hold open issues, or skipped creating labels.
t_setuptrackergitlab() {
  local fbin ghlog srvlog tf out rc want got
  st_fresh_sample "$CASE" "https://gitlab.example.com/acme/app.git"
  fbin=$T/$CASE/failgh; ghlog=$T/$CASE/gh.log; srvlog=$T/$CASE/gl.log
  st_fail_gh "$fbin" "$ghlog"
  st_write_gitlab_py "$fbin" "$srvlog"
  want='{"type":"gitlab","host":"gitlab.example.com","repo":"acme/app","authRef":"gl-test"}'
  tf=$T/$CASE/tracker.json
  printf '%s\n' "$want" > "$tf"
  printf 'gl_tok_9999\n' | (cd "$S" && bash "$X" tracker auth set gl-test --type gitlab --method token --host gitlab.example.com --token-stdin) >/dev/null \
    || fail "gitlab tracker auth set failed"
  out=$(cd "$S" && ST_GL_LOG="$srvlog" PATH="$fbin:$PATH" bash "$X" setup --owner Dana --product src/ --test t --tracker-file "$tf" --fast-lane no --research-lane no --spine no --survey no --pin 2>&1); rc=$?
  [ "$rc" = 0 ] || fail "gitlab setup failed: rc=$rc out=$out"
  [ ! -e "$ghlog" ] || fail "gitlab setup invoked gh: $(cat "$ghlog")"
  jq -e --argjson w "$want" '.tracker == $w' "$S/.conveyor/project.json" >/dev/null \
    || fail "gitlab pack tracker mismatch: $(cat "$S/.conveyor/project.json")"
  jq -e '.start == "held" and .held == [2] and .startHeld == [{"from":8,"to":null}]' "$S/conveyor/state/control.json" >/dev/null \
    || fail "gitlab control record mismatch: $(cat "$S/conveyor/state/control.json")"
  got=$(cat "$srvlog.labels" 2>/dev/null || echo '[]')
  jq -e 'map(.name) | index("awaiting-deploy") != null' <<<"$got" >/dev/null \
    || fail "gitlab setup did not create awaiting-deploy label: $got"
}

# Bug caught (D5): doctor demanded gh and GitHub sign-in even for a Local project with forge=none.
t_setuptrackerdoctor() {
  local base=$CASE fbin ghlog srvlog out rc
  # GitHub project with missing sign-in reports missing: gh signed in.
  st_fresh_sample "${base}-gh" "https://github.com/example/sample.git"
  bash -c 'cd "$1" && bash "$2" setup --owner Dana --product src/ --test t --fast-lane no --research-lane no --spine no --survey no --pin >/dev/null' _ "$S" "$X" \
    || fail "github setup failed"
  : > "$G/out"
  out=$(cd "$S" && bash "$X" doctor 2>&1); rc=$?
  [ "$rc" != 0 ] && grep -q '^missing: gh signed in;' <<<"$out" \
    || fail "doctor did not report missing gh sign-in for GitHub project: rc=$rc out=$out"

  # Local project with forge=none and failing gh never checks gh or gh signed in.
  st_fresh_sample "${base}-local"
  fbin=$T/$CASE/failgh; ghlog=$T/$CASE/gh.log
  st_fail_gh "$fbin" "$ghlog"
  printf '{"type":"local","storage":"state","forge":"none"}\n' > "$T/$CASE/tracker.json"
  out=$(cd "$S" && PATH="$fbin:$PATH" bash "$X" setup --owner Dana --product src/ --test t --tracker-file "$T/$CASE/tracker.json" --fast-lane no --research-lane no --spine no --survey no --pin 2>&1) \
    || fail "local setup failed: $out"
  out=$(cd "$S" && PATH="$fbin:$PATH" bash "$X" doctor 2>&1) || :
  [ ! -e "$ghlog" ] || fail "doctor invoked gh for local forge=none project: $(cat "$ghlog")"
  ! grep -qE '^(ok|missing): gh(,| signed in| )' <<<"$out" \
    || fail "doctor checked gh for local forge=none project: $out"

  # Bug caught (E3): doctor skipped the terms file check for non-GitHub public trackers even though tracker_write needs it.
  st_fresh_sample "${base}-glpub" "https://gitlab.example.com/acme/app.git"
  fbin=$T/$CASE/failgh; ghlog=$T/$CASE/gh.log; srvlog=$T/$CASE/gl.log
  st_fail_gh "$fbin" "$ghlog"
  st_write_gitlab_py "$fbin" "$srvlog"
  printf '{"type":"gitlab","host":"gitlab.example.com","repo":"acme/app","authRef":"gl-pub"}\n' > "$T/$CASE/tracker.json"
  printf 'gl_tok_pub\n' | (cd "$S" && bash "$X" tracker auth set gl-pub --type gitlab --method token --host gitlab.example.com --token-stdin) >/dev/null \
    || fail "gitlab pub auth set failed"
  out=$(cd "$S" && ST_GL_VIS=public ST_GL_LOG="$srvlog" PATH="$fbin:$PATH" bash "$X" setup --owner Dana --product src/ --test t --tracker-file "$T/$CASE/tracker.json" --fast-lane no --research-lane no --spine no --survey no --pin 2>&1) \
    || fail "gitlab pub setup failed: $out"
  jq --arg t "$T/$CASE/no-such-terms" '.terms = $t' "$XDG_CONFIG_HOME/conveyor/host.json" > "$T/$CASE/host.tmp" \
    && mv "$T/$CASE/host.tmp" "$XDG_CONFIG_HOME/conveyor/host.json" || fail "could not update host.json terms"
  out=$(cd "$S" && ST_GL_VIS=public ST_GL_LOG="$srvlog" PATH="$fbin:$PATH" bash "$X" doctor 2>&1); rc=$?
  [ "$rc" != 0 ] && grep -q '^missing: a readable terms file' <<<"$out" \
    || fail "doctor did not report missing readable terms file for public GitLab project: rc=$rc out=$out"
  CASE=$base
}

# Bug caught (D6, E2, E4): setup did not default a folder origin to local+forge=none (failing at gh) or overwrite forge=auto.
t_setuptrackerlocalorigin() {
  local base=$CASE fbin ghlog tf out rc
  st_fresh_sample "${base}-local"
  fbin=$T/$CASE/failgh; ghlog=$T/$CASE/gh.log
  st_fail_gh "$fbin" "$ghlog"
  tf=$T/$CASE/tracker.json
  printf '{"type":"local","storage":"state"}\n' > "$tf"
  out=$(cd "$S" && PATH="$fbin:$PATH" bash "$X" setup --owner Dana --product src/ --test t --tracker-file "$tf" --fast-lane no --research-lane no --spine no --survey no --pin 2>&1); rc=$?
  [ "$rc" = 0 ] || fail "local-origin setup failed: rc=$rc out=$out"
  [ ! -e "$ghlog" ] || fail "local-origin setup invoked gh: $(cat "$ghlog")"
  jq -e '.tracker == {"type":"local","storage":"state","forge":"none"}' "$S/.conveyor/project.json" >/dev/null \
    || fail "local-origin setup did not write forge=none: $(cat "$S/.conveyor/project.json")"
  # Bug caught (E4): tracker file with forge=auto must still get forge=none when origin is a local folder.
  st_fresh_sample "${base}-override"
  fbin=$T/$CASE/failgh; ghlog=$T/$CASE/gh.log
  st_fail_gh "$fbin" "$ghlog"
  tf=$T/$CASE/tracker.json
  printf '{"type":"local","storage":"state","forge":"auto"}\n' > "$tf"
  out=$(cd "$S" && PATH="$fbin:$PATH" bash "$X" setup --owner Dana --product src/ --test t --tracker-file "$tf" --fast-lane no --research-lane no --spine no --survey no --pin 2>&1); rc=$?
  [ "$rc" = 0 ] || fail "local-origin forge override setup failed: rc=$rc out=$out"
  jq -e '.tracker == {"type":"local","storage":"state","forge":"none"}' "$S/.conveyor/project.json" >/dev/null \
    || fail "local-origin setup kept forge=auto instead of none: $(cat "$S/.conveyor/project.json")"
  # Bug caught (E2): without --tracker-file, local folder origin finishes setup without calling gh and sets forge=none.
  st_fresh_sample "${base}-default"
  fbin=$T/$CASE/failgh; ghlog=$T/$CASE/gh.log
  st_fail_gh "$fbin" "$ghlog"
  out=$(cd "$S" && PATH="$fbin:$PATH" bash "$X" setup --owner Dana --product src/ --test t --fast-lane no --research-lane no --spine no --survey no --pin 2>&1); rc=$?
  [ "$rc" = 0 ] || fail "default local-origin setup failed: rc=$rc out=$out"
  [ ! -e "$ghlog" ] || fail "default local-origin setup invoked gh: $(cat "$ghlog")"
  jq -e '.tracker == {"type":"local","storage":"state","forge":"none"}' "$S/.conveyor/project.json" >/dev/null \
    || fail "default local-origin setup did not write local+forge=none: $(cat "$S/.conveyor/project.json")"
  CASE=$base
}

# Bug caught: req_names() kept requiring gh for non-GitHub projects or dropped gh when no project was known;
# control filing/start and presetnewestgh() called gh on non-GitHub trackers; bad --tracker-file wrote a pack.
t_setuptrackerreqandctrl() {
  local base=$CASE repo=$T/$CASE/repo fbin=$T/$CASE/failgh ghlog=$T/$CASE/gh.log out rc r=$SRC/lib/requires.sh
  mkdir -p "$repo/.conveyor"
  git init -q "$repo"
  git -C "$repo" remote add origin https://github.com/acme/widget.git
  # No pack: gh stays required.
  out=$(env -u PACK CONVEYOR_MAIN="$repo" bash -c '. "$1" && req_names' _ "$r") || fail "req_names failed (no pack)"
  grep -qwF gh <<<"$out" || fail "req_names dropped gh when no pack exists: $out"
  # Disabled pairing omits gh even on a GitHub remote.
  local cfg
  for cfg in \
    '{"tracker":{"type":"local","storage":"state","forge":"none"}}' \
    '{"tracker":{"type":"linear","team":"ENG","forge":"none"}}'; do
    printf '%s\n' "$cfg" > "$repo/.conveyor/project.json"
    out=$(env -u PACK CONVEYOR_MAIN="$repo" bash -c '. "$1" && req_names' _ "$r") || fail "req_names failed for $cfg"
    ! grep -qwF gh <<<"$out" || fail "req_names required gh for $cfg: $out"
  done
  # Setup used to skip gh and its login when only the code was on GitHub.
  for cfg in \
    '{"tracker":{"type":"gitlab","host":"gitlab.example.com","repo":"acme/app"}}' \
    '{"tracker":{"type":"azure-devops","org":"acme","project":"p"}}' \
    '{"tracker":{"type":"local","forge":"auto"}}' \
    '{"tracker":{"type":"linear","team":"ENG"}}'; do
    printf '%s\n' "$cfg" > "$repo/.conveyor/project.json"
    out=$(env -u PACK CONVEYOR_MAIN="$repo" bash -c '. "$1" && req_names && req_need_gh_login' _ "$r") || fail "setup skipped gh login for $cfg"
    grep -qwF gh <<<"$out" || fail "req_names dropped gh for $cfg paired with GitHub remote: $out"
  done
  # Linear with GitLab remote: gh omitted.
  git -C "$repo" remote set-url origin https://gitlab.example.com/acme/app.git
  out=$(env -u PACK CONVEYOR_MAIN="$repo" bash -c '. "$1" && req_names' _ "$r") || fail "req_names failed for linear+gitlab"
  ! grep -qwF gh <<<"$out" || fail "req_names required gh for linear paired with GitLab remote: $out"
  # GitHub default: gh required.
  printf '{"owners":["acme"]}\n' > "$repo/.conveyor/project.json"
  out=$(env -u PACK CONVEYOR_MAIN="$repo" bash -c '. "$1" && req_names' _ "$r") || fail "req_names failed for github default"
  grep -qwF gh <<<"$out" || fail "req_names dropped gh for default github pack: $out"

  # control filing on, control start queue/held, and presetnewestgh() on Local tracker with failing gh.
  st_fresh_sample "${base}-ctrl"
  st_fail_gh "$fbin" "$ghlog"
  st_seed_local "$S"
  printf '{"type":"local","storage":"state","forge":"none"}\n' > "$T/$CASE/tracker.json"
  out=$(cd "$S" && PATH="$fbin:$PATH" bash "$X" setup --owner Dana --product src/ --test t --tracker-file "$T/$CASE/tracker.json" --fast-lane no --research-lane no --spine no --survey no --pin 2>&1) \
    || fail "local setup for control test failed: $out"
  # CONVEYOR_MAIN=$S targets the sample repo (since $X sits inside $DOCTORTPL/code);
  # CONVEYOR_RERAN=1 runs this worktree's control.sh instead of handing off to the pre-edit pinned commit $B.
  out=$(cd "$S" && CONVEYOR_MAIN="$S" CONVEYOR_RERAN=1 PATH="$fbin:$PATH" bash "$X" control filing on 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$(jq -r .filing "$S/conveyor/state/control.json")" = 7 ] \
    || fail "control filing on failed or wrote wrong number: rc=$rc out=$out ctl=$(cat "$S/conveyor/state/control.json")"
  out=$(cd "$S" && CONVEYOR_MAIN="$S" CONVEYOR_RERAN=1 PATH="$fbin:$PATH" bash "$X" control start queue 2>&1); rc=$?
  [ "$rc" = 0 ] && jq -e '.start == "queue" and .startHeld[-1].to == 7' "$S/conveyor/state/control.json" >/dev/null \
    || fail "control start queue failed or wrote wrong to: rc=$rc out=$out"
  out=$(cd "$S" && CONVEYOR_MAIN="$S" CONVEYOR_RERAN=1 PATH="$fbin:$PATH" bash "$X" control start held 2>&1); rc=$?
  [ "$rc" = 0 ] && jq -e '.start == "held" and .startHeld[-1] == {"from":7,"to":null}' "$S/conveyor/state/control.json" >/dev/null \
    || fail "control start held failed or wrote wrong from: rc=$rc out=$out"
  out=$(cd "$S" && CONVEYOR_MAIN="$S" HERE="$SRC" CODE="$SRC" PATH="$fbin:$PATH" bash -c '. "$CODE/lib/portable.sh" && . "$CODE/lib/paths.sh" && . "$CODE/lib/prompts.sh" && . "$CODE/lib/control.sh" && . "$CODE/lib/issues.sh" && . "$CODE/lib/preset.sh" && presetnewestgh' 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$out" = 7 ] || fail "presetnewestgh returned rc=$rc out=$out (want 0, 7)"
  [ ! -e "$ghlog" ] || fail "control/preset invoked gh for local tracker: $(cat "$ghlog")"

  # Invalid --tracker-file (missing, non-object JSON, secret field) must refuse without writing a pack.
  st_fresh_sample "${base}-bad"
  out=$(cd "$S" && bash "$X" setup --owner Dana --product src/ --test t --tracker-file "$T/$CASE/missing.json" --fast-lane no --research-lane no --spine no --pin 2>&1); rc=$?
  [ "$rc" != 0 ] && [ ! -e "$S/.conveyor/project.json" ] || fail "missing --tracker-file did not refuse: rc=$rc out=$out"
  printf '[]\n' > "$T/$CASE/bad.json"
  out=$(cd "$S" && bash "$X" setup --owner Dana --product src/ --test t --tracker-file "$T/$CASE/bad.json" --fast-lane no --research-lane no --spine no --pin 2>&1); rc=$?
  [ "$rc" != 0 ] && [ ! -e "$S/.conveyor/project.json" ] || fail "non-object --tracker-file did not refuse: rc=$rc out=$out"
  printf '{"type":"gitlab","token":"secret_val_999"}\n' > "$T/$CASE/secret.json"
  out=$(cd "$S" && bash "$X" setup --owner Dana --product src/ --test t --tracker-file "$T/$CASE/secret.json" --fast-lane no --research-lane no --spine no --pin 2>&1); rc=$?
  [ "$rc" != 0 ] && [ ! -e "$S/.conveyor/project.json" ] && [[ $out != *secret_val_999* ]] \
    || fail "secret --tracker-file did not refuse cleanly: rc=$rc out=$out"
  CASE=$base
}

# Bug caught (F1): setup wrote tracker to the pack before heldstart(), so retrying after a failed tracker read
# saw no switch and exited 0 with the new tracker's open issues unheld.
t_setuptrackerswitchretry() {
  # shellcheck disable=SC2034 # set by lin_mock_start and read by lin_mock_stop
  local base=$CASE LIN_PID='' LIN_PORT='' LIN_URL='' LIN_PORT_FILE='' LIN_LOG='' tf out rc want
  trap 'lin_mock_stop; chmod -R u+w "$T/$base" 2>/dev/null || :' EXIT
  st_fresh_sample "$base" "https://github.com/example/sample.git"
  out=$(cd "$S" && bash "$X" setup --owner Dana --product src/ --test t --fast-lane no --research-lane no --spine no --survey no --pin 2>&1) \
    || fail "baseline github setup failed: $out"
  jq -c '.start = "held" | .startHeld = [{"from":500,"to":null}] | .held = []' "$S/conveyor/state/control.json" > "$S/conveyor/state/control.tmp" \
    && mv "$S/conveyor/state/control.tmp" "$S/conveyor/state/control.json" || fail "could not seed control.json"
  LIN_ISSUES_JSON=$(st_lin_issues_json) lin_mock_start "$T/$CASE/linmock" "$T/$CASE/lin.log"
  want=$(jq -cn --arg h "$LIN_URL" '{type:"linear",host:$h,team:"ENG",forge:"none",authRef:"lin-retry"}')
  tf=$T/$CASE/tracker-retry.json
  printf '%s\n' "$want" > "$tf"
  # First run without saved authRef credential fails after writing the pack tracker block.
  out=$(cd "$S" && bash "$X" setup --owner Dana --product src/ --test t --tracker-file "$tf" --fast-lane no --research-lane no --spine no --survey no --pin 2>&1); rc=$?
  [ "$rc" != 0 ] && jq -e --argjson w "$want" '.tracker == $w' "$S/.conveyor/project.json" >/dev/null \
    || fail "first switch run did not fail after writing tracker: rc=$rc out=$out"
  printf 'lin_tok_retry\n' | (cd "$S" && bash "$X" tracker auth set lin-retry --type linear --method token --host "$LIN_URL" --token-stdin) >/dev/null \
    || fail "linear auth set failed"
  # Retry with identical command must still complete the control switch and clear the pending marker.
  out=$(cd "$S" && bash "$X" setup --owner Dana --product src/ --test t --tracker-file "$tf" --fast-lane no --research-lane no --spine no --survey no --pin 2>&1); rc=$?
  lin_mock_stop
  [ "$rc" = 0 ] || fail "retry switch setup failed: rc=$rc out=$out"
  jq -e '.start == "held" and .held == [6] and .startHeld == [{"from":12,"to":null}]' "$S/conveyor/state/control.json" >/dev/null \
    || fail "retry switch left new tracker open issues unheld: $(cat "$S/conveyor/state/control.json")"
  [ ! -e "$S/conveyor/state/control.json.tracker-switch" ] \
    || fail "pending tracker-switch marker was not removed"
}

# Bug caught (F2): heldswitch() kept the old tracker's startSeen and released entries, so adopted() skipped
# a newly opened issue (ENG-40) whose number matched an old startSeen entry above the new tracker's top issue.
t_setuptrackerswitchclean() {
  # shellcheck disable=SC2034 # set by lin_mock_start and read by lin_mock_stop
  local base=$CASE LIN_PID='' LIN_PORT='' LIN_URL='' LIN_PORT_FILE='' LIN_LOG='' tf out rc want ctl_after ad
  trap 'lin_mock_stop; chmod -R u+w "$T/$base" 2>/dev/null || :' EXIT
  st_fresh_sample "$base" "https://github.com/example/sample.git"
  out=$(cd "$S" && bash "$X" setup --owner Dana --product src/ --test t --fast-lane no --research-lane no --spine no --survey no --pin 2>&1) \
    || fail "baseline github setup failed: $out"
  jq -c '.model = {cli:"codex",model:"gpt-5"} | .start = "held" | .startHeld = [{"from":500,"to":null}] | .held = [] | .startSeen = [40] | .released = {"40":"2026-12-01T00:00:00Z"}' \
    "$S/conveyor/state/control.json" > "$S/conveyor/state/control.tmp" \
    && mv "$S/conveyor/state/control.tmp" "$S/conveyor/state/control.json" || fail "could not seed control.json"
  LIN_ISSUES_JSON=$(st_lin_issues_json) lin_mock_start "$T/$CASE/linmock" "$T/$CASE/lin.log"
  want=$(jq -cn --arg h "$LIN_URL" '{type:"linear",host:$h,team:"ENG",forge:"none",authRef:"lin-clean"}')
  tf=$T/$CASE/tracker-clean.json
  printf '%s\n' "$want" > "$tf"
  printf 'lin_tok_clean\n' | (cd "$S" && bash "$X" tracker auth set lin-clean --type linear --method token --host "$LIN_URL" --token-stdin) >/dev/null \
    || fail "linear auth set failed"
  out=$(cd "$S" && bash "$X" setup --board-only --owner Dana --product src/ --test t --tracker-file "$tf" --fast-lane no --research-lane no --spine no --survey no --pin 2>&1); rc=$?
  lin_mock_stop
  [ "$rc" = 0 ] || fail "linear switch setup failed: rc=$rc out=$out"
  ctl_after=$(cat "$S/conveyor/state/control.json")
  jq -e '.model.model == "gpt-5" and .mode != "pause" and .start == "held" and .held == [6] and .startHeld == [{"from":12,"to":null}] and .startSeen == [] and .released == {}' <<<"$ctl_after" >/dev/null \
    || fail "heldswitch kept stale startSeen or released: $ctl_after"
  ad=$(CONVEYOR_MAIN="$S" HERE="$SRC" CODE="$SRC" bash -c '. "$CODE/lib/portable.sh" && . "$CODE/lib/paths.sh" && . "$CODE/lib/prompts.sh" && . "$CODE/lib/control.sh" && FOLLOWUP=conveyor-followup && adopted "$1" '\''[{"number":6,"labels":[]},{"number":40,"labels":[]}]'\''' _ "$ctl_after") \
    || fail "adopted() failed after switch"
  jq -e '(.held | index(40) != null) and (.startSeen | index(40) != null)' <<<"$ad" >/dev/null \
    || fail "adopted() skipped new issue ENG-40 after switch: $ad"
}

# Bug caught (F3): req_need_gh() ignored CONVEYOR_TRACKER_FILE when no pack existed yet (or had no tracker block),
# and commands/setup.md did not pass it to requires.sh install or the req_need_gh sign-in check.
t_setuptrackerreqfile() {
  local repo=$T/$CASE/repo r=$SRC/lib/requires.sh sm=$SRC/../commands/setup.md
  mkdir -p "$repo"
  git init -q "$repo"
  git -C "$repo" remote add origin https://github.com/acme/widget.git
  printf '{"type":"local","storage":"state","forge":"none"}\n' > "$T/$CASE/local.json"
  printf '{"type":"linear","team":"ENG","forge":"none"}\n' > "$T/$CASE/lin-none.json"
  printf '{"type":"linear","team":"ENG"}\n' > "$T/$CASE/lin-gh.json"
  printf '[]\n' > "$T/$CASE/bad.json"
  ! env -u PACK CONVEYOR_MAIN="$repo" CONVEYOR_TRACKER_FILE="$T/$CASE/local.json" bash -c '. "$1" && req_need_gh' _ "$r" \
    || fail "req_need_gh required gh for local tracker file with no pack"
  ! env -u PACK CONVEYOR_MAIN="$repo" CONVEYOR_TRACKER_FILE="$T/$CASE/lin-none.json" bash -c '. "$1" && req_need_gh' _ "$r" \
    || fail "req_need_gh required gh for linear forge=none tracker file with no pack"
  env -u PACK CONVEYOR_MAIN="$repo" CONVEYOR_TRACKER_FILE="$T/$CASE/lin-gh.json" bash -c '. "$1" && req_need_gh' _ "$r" \
    || fail "req_need_gh dropped gh for linear tracker file paired with GitHub remote"
  env -u PACK CONVEYOR_MAIN="$repo" CONVEYOR_TRACKER_FILE="$T/$CASE/missing.json" bash -c '. "$1" && req_need_gh' _ "$r" \
    || fail "req_need_gh did not fail safe for missing tracker file"
  env -u PACK CONVEYOR_MAIN="$repo" CONVEYOR_TRACKER_FILE="$T/$CASE/bad.json" bash -c '. "$1" && req_need_gh' _ "$r" \
    || fail "req_need_gh did not fail safe for non-object tracker file"
  mkdir -p "$repo/.conveyor"
  printf '{"owners":["acme"]}\n' > "$repo/.conveyor/project.json"
  ! env -u PACK CONVEYOR_MAIN="$repo" CONVEYOR_TRACKER_FILE="$T/$CASE/local.json" bash -c '. "$1" && req_need_gh' _ "$r" \
    || fail "req_need_gh ignored tracker file on pack with no tracker block"
  printf '{"tracker":{"type":"github"}}\n' > "$repo/.conveyor/project.json"
  env -u PACK CONVEYOR_MAIN="$repo" CONVEYOR_TRACKER_FILE="$T/$CASE/local.json" bash -c '. "$1" && req_need_gh' _ "$r" \
    || fail "CONVEYOR_TRACKER_FILE overrode existing pack tracker block"
  printf '[]\n' > "$repo/.conveyor/project.json"
  env -u PACK CONVEYOR_MAIN="$repo" CONVEYOR_TRACKER_FILE="$T/$CASE/local.json" bash -c '. "$1" && req_need_gh' _ "$r" \
    || fail "req_need_gh did not fail safe for corrupt pack"
  # commands/setup.md is an instruction prompt, not executable code, so verify the text wires CONVEYOR_TRACKER_FILE.
  grep -q 'CONVEYOR_TRACKER_FILE' "$sm" && [ "$(grep -c 'CONVEYOR_TRACKER_FILE' "$sm")" -ge 2 ] \
    || fail "commands/setup.md does not pass CONVEYOR_TRACKER_FILE to both requires.sh install and req_need_gh"
}

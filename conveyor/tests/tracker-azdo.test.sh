#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Real-caller integration tests for the Azure DevOps Boards tracker driver (`conveyor.sh tracker test --json`,
# `tracker capabilities --json`, and `conveyor/lib/tracker.sh` bridge) against a local stdlib HTTPServer mock
# of Azure DevOps REST API 7.1.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/doctor.sh"
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

az_write_stub() {
  # stub: fake Azure CLI returning a canned Entra access token JSON payload
  cat > "$AZ_BIN/az" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-} ${2:-}" = "account get-access-token" ]; then
  [ "${AZ_CLI_FAIL:-0}" = 0 ] || { echo "Please run 'az login'" >&2; exit 1; }
  printf '{"accessToken":"%s","tokenType":"Bearer"}\n' "${AZ_CLI_TOKEN:-entra_stub_secret_5555}"
  exit 0
fi
echo "unexpected az args: $*" >&2
exit 1
EOF
  chmod +x "$AZ_BIN/az"
}

az_write_forge_routes() {
  cat > "$AZ_DIR/mock_azdo_forge.py" <<'PY'
import base64, os

EXPECT_PAT = os.environ.get("AZ_EXPECT_PAT", "")
EXPECT_BASIC = ("Basic " + base64.b64encode(f":{EXPECT_PAT}".encode()).decode("ascii")) if EXPECT_PAT else ""

def auth_ok(header):
    return not EXPECT_BASIC or header == EXPECT_BASIC

def handle_get(p):
    if p.endswith("/_apis/git/repositories/app/pullrequests"):
        return 200, {"value": [{
            "pullRequestId": 7, "title": "Add widget", "status": "active",
            "sourceRefName": "refs/heads/feat/widget", "targetRefName": "refs/heads/main",
            "lastMergeCommit": {"commitId": "deadbeef"},
            "lastMergeSourceCommit": {"commitId": "srcsha123"},
        }]}
    if p.endswith("/_apis/git/repositories/app/pullrequests/7"):
        return 200, {
            "pullRequestId": 7, "title": "Add widget", "description": "PR body",
            "status": "active", "sourceRefName": "refs/heads/feat/widget",
            "targetRefName": "refs/heads/main",
            "lastMergeSourceCommit": {"commitId": "srcsha123"},
        }
    if p.endswith("/_apis/git/repositories/app/commits/abc123/statuses"):
        return 200, {"value": [
            {"state": "succeeded", "context": {"genre": "ci", "name": "build"}},
        ]}
    return None

def handle_post(p, body):
    if p.endswith("/_apis/git/repositories/app/pullrequests"):
        return 201, {"pullRequestId": 7, "title": body.get("title", "")}
    if p.endswith("/_apis/git/repositories/app/commits/abc123/statuses"):
        return 201, {"state": body.get("state"), "context": body.get("context")}
    return None

def handle_patch(p, body):
    if p.endswith("/_apis/git/repositories/app/pullrequests/7"):
        return 200, {"pullRequestId": 7, "status": body.get("status", "active")}
    return None

def handle_get_tracker(p, visibility):
    if p.endswith("/_apis/wit/workitemtypes/Issue/states"):
        return 200, {"value": [
            {"name": "New"}, {"name": "Active"}, {"name": "Closed"}, {"name": "Removed"},
            {"name": "To Do"}, {"name": "Doing"}, {"name": "Done"},
            {"name": "Approved"}, {"name": "Committed"},
        ]}
    if p.endswith("/_apis/projects/myproj"):
        return 200, {"name": "myproj", "visibility": visibility}
    if p.endswith("/_apis/projects/myproj/teams"):
        return 200, {"value": [{"id": "team-1", "name": "Core"}]}
    if p.endswith("/teams/team-1/members"):
        return 200, {"value": [{"identity": {"uniqueName": "member@example.com", "displayName": "Member"}}]}
    if p.endswith("/_apis/wit/workitems/42/updates"):
        return 200, {"value": [
            {
                "id": 1, "rev": 1, "revisedDate": "2026-12-01T00:00:00Z",
                "revisedBy": {"uniqueName": "owner@example.com"},
                "fields": {"System.Tags": {"oldValue": None, "newValue": "bug; benefit-approved"}},
            },
            {
                "id": 2, "rev": 2, "revisedDate": "2026-12-02T00:00:00Z",
                "revisedBy": {"uniqueName": "member@example.com"},
                "fields": {"System.State": {"oldValue": "Closed", "newValue": "Active"}},
            },
        ]}
    return None

def handle(method, p, body):
    res = handle_get(p) if method == "GET" else (handle_post(p, body) if method == "POST" else handle_patch(p, body))
    return res if res is not None else (404, {"message": f"unexpected {method} {p}"})
PY
}

az_write_server() {
  cat > "$AZ_DIR/mock_azdo.py" <<'PY'
import http.server, json, sys, urllib.parse
import mock_azdo_forge as forge_routes

port_file, log_file, visibility = sys.argv[1], sys.argv[2], sys.argv[3]

class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        return

    def _reply(self, code, payload):
        raw = json.dumps(payload).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    def _read_body(self):
        length = int(self.headers.get("Content-Length") or 0)
        return json.loads(self.rfile.read(length).decode("utf-8")) if length else {}

    def _record(self, body=None):
        with open(log_file, "a", encoding="utf-8") as f:
            f.write(json.dumps({
                "method": self.command,
                "path": self.path,
                "auth": self.headers.get("Authorization", ""),
                "body": body,
            }) + "\n")

    def _check_auth(self):
        if not forge_routes.auth_ok(self.headers.get("Authorization", "")):
            self._reply(401, {"message": "Invalid PAT"})
            return False
        return True

    def do_GET(self):
        self._record()
        if not self._check_auth():
            return
        p = urllib.parse.urlsplit(self.path).path
        res = forge_routes.handle_get_tracker(p, visibility)
        self._reply(*(res if res is not None else forge_routes.handle("GET", p, {})))

    def do_POST(self):
        body = self._read_body()
        self._record(body)
        if not self._check_auth():
            return
        p = urllib.parse.urlsplit(self.path).path
        if p.endswith("/_apis/wit/wiql"):
            self._reply(200, {"workItems": [{"id": 42}]})
        elif p.endswith("/_apis/wit/workitemsbatch"):
            self._reply(200, {"value": [{
                "id": 42,
                "fields": {
                    "System.Title": "Legacy HTML work item",
                    "System.Description": "<h2>Done when</h2><ul><li>Works &amp; cleans up</li></ul>",
                    "System.State": "Active",
                    "System.Tags": "bug; P1",
                    "System.IterationPath": "myproj\\Release 1\\Sprint 7",
                    "System.CreatedBy": {"uniqueName": "member@example.com"},
                    "System.WorkItemType": "Issue",
                },
                "multilineFieldsFormat": {"System.Description": "Html"},
                "relations": [],
            }]})
        else:
            self._reply(*forge_routes.handle("POST", p, body))

    def do_PATCH(self):
        body = self._read_body()
        self._record(body)
        self._reply(*forge_routes.handle("PATCH", urllib.parse.urlsplit(self.path).path, body))

srv = http.server.HTTPServer(("127.0.0.1", 0), Handler)
with open(port_file, "w", encoding="utf-8") as f:
    f.write(str(srv.server_address[1]) + "\n")
srv.serve_forever()
PY
}

az_start_mock() {
  AZ_DIR=$T/$CASE
  AZ_BIN=$AZ_DIR/bin
  AZ_HOME=$AZ_DIR/home
  AZ_XDG=$AZ_DIR/xdg
  AZ_REPO=$AZ_DIR/repo
  AZ_PORT_FILE=$AZ_DIR/mock.fifo
  AZ_PID_FILE=$AZ_DIR/mock.pid
  AZ_REQ_LOG=$AZ_DIR/req.log
  mkdir -p "$AZ_BIN" "$AZ_HOME" "$AZ_XDG" "$AZ_REPO/.conveyor"
  mkfifo "$AZ_PORT_FILE"
  git init -q "$AZ_REPO"
  git -C "$AZ_REPO" remote add origin https://dev.azure.com/wrongorg/wrongproj/_git/wrongrepo
  git -C "$AZ_REPO" remote add upstream https://dev.azure.com/acme/myproj/_git/app
  az_write_stub
  az_write_forge_routes
  az_write_server
  python3 "$AZ_DIR/mock_azdo.py" "$AZ_PORT_FILE" "$AZ_REQ_LOG" "${AZ_VIS:-private}" >/dev/null 2>&1 &
  AZ_MOCK_PID=$!
  printf '%s\n' "$AZ_MOCK_PID" > "$AZ_PID_FILE"
  read -r -t 10 AZ_PORT < "$AZ_PORT_FILE" || fail "mock Azure DevOps HTTP server did not start"
  [ -n "$AZ_PORT" ] || fail "mock Azure DevOps HTTP server did not report a port"
}

az_stop_mock() {
  if [ -n "${AZ_MOCK_PID:-}" ]; then
    kill "$AZ_MOCK_PID" 2>/dev/null || true
    wait "$AZ_MOCK_PID" 2>/dev/null || true
    AZ_MOCK_PID=''
  fi
}

az_seed_auth_refs() {
  local pat_secret=$1
  # Bind mock-server authRefs to http://127.0.0.1:$AZ_PORT and a separate ref to dev.azure.com for host-mismatch checks.
  env -u CONVEYOR_MAIN PATH="$AZ_BIN:$PATH" HOME="$AZ_HOME" XDG_CONFIG_HOME="$AZ_XDG" \
    bash "$SRC/conveyor.sh" tracker auth set ado-pat --type azure-devops --method env --env-var AZDO_PAT --host "http://127.0.0.1:$AZ_PORT" >/dev/null \
    || fail "tracker auth set ado-pat failed"
  env -u CONVEYOR_MAIN PATH="$AZ_BIN:$PATH" HOME="$AZ_HOME" XDG_CONFIG_HOME="$AZ_XDG" \
    bash "$SRC/conveyor.sh" tracker auth set ado-cli --type azure-devops --method cli --host "http://127.0.0.1:$AZ_PORT" >/dev/null \
    || fail "tracker auth set ado-cli failed"
  printf '%s\n' "$pat_secret" | env -u CONVEYOR_MAIN PATH="$AZ_BIN:$PATH" HOME="$AZ_HOME" XDG_CONFIG_HOME="$AZ_XDG" \
    bash "$SRC/conveyor.sh" tracker auth set ado-tok --type azure-devops --method token --host "http://127.0.0.1:$AZ_PORT" --token-stdin >/dev/null \
    || fail "tracker auth set ado-tok failed"
  printf '%s\n' "$pat_secret" | env -u CONVEYOR_MAIN PATH="$AZ_BIN:$PATH" HOME="$AZ_HOME" XDG_CONFIG_HOME="$AZ_XDG" \
    bash "$SRC/conveyor.sh" tracker auth set ado-cloud --type azure-devops --method token --host dev.azure.com --token-stdin >/dev/null \
    || fail "tracker auth set ado-cloud failed"
}

az_check_host_refusals() {
  local pat_secret=$1 entra_secret=$2 out rc
  # Host-mismatch protection: dev.azure.com authRef, bare AZDO_PAT, and bare az CLI must not send credentials to mock host.
  : > "$AZ_REQ_LOG"
  printf '{"tracker":{"type":"azure-devops","host":"http://127.0.0.1:%s","org":"acme","project":"myproj","authRef":"ado-cloud"}}\n' \
    "$AZ_PORT" > "$AZ_REPO/.conveyor/project.json"
  out=$(cd "$AZ_REPO" && env -u CONVEYOR_MAIN -u AZDO_PAT PATH="$AZ_BIN:$PATH" HOME="$AZ_HOME" XDG_CONFIG_HOME="$AZ_XDG" \
    bash "$SRC/conveyor.sh" tracker test --json 2>&1); rc=$?
  [ "$rc" = 1 ] && [[ $out != *"$pat_secret"* ]] \
    && jq -e '.ok == false and ([.checks[] | select(.name == "auth" and .ok == false and (.detail | contains("scoped to")))] | length > 0)' <<<"$out" >/dev/null \
    || fail "expected host-mismatch refusal for ado-cloud: rc=$rc out=$out"
  [ ! -s "$AZ_REQ_LOG" ] || fail "ado-cloud sent HTTP request to mismatched host: $(cat "$AZ_REQ_LOG")"

  printf '{"tracker":{"type":"azure-devops","host":"http://127.0.0.1:%s","org":"acme","project":"myproj"}}\n' \
    "$AZ_PORT" > "$AZ_REPO/.conveyor/project.json"
  out=$(cd "$AZ_REPO" && env -u CONVEYOR_MAIN PATH="$AZ_BIN:$PATH" HOME="$AZ_HOME" XDG_CONFIG_HOME="$AZ_XDG" \
    AZDO_PAT="$pat_secret" bash "$SRC/conveyor.sh" tracker test --json 2>&1); rc=$?
  [ "$rc" = 1 ] && [[ $out != *"$pat_secret"* ]] \
    && jq -e '.ok == false and ([.checks[] | select(.name == "auth" and .ok == false and (.detail | contains("AZDO_PAT")))] | length > 0)' <<<"$out" >/dev/null \
    || fail "expected host-mismatch refusal for bare AZDO_PAT: rc=$rc out=$out"
  [ ! -s "$AZ_REQ_LOG" ] || fail "bare AZDO_PAT sent HTTP request to non-default host: $(cat "$AZ_REQ_LOG")"

  out=$(cd "$AZ_REPO" && env -u CONVEYOR_MAIN -u AZDO_PAT PATH="$AZ_BIN:$PATH" HOME="$AZ_HOME" XDG_CONFIG_HOME="$AZ_XDG" \
    AZ_CLI_TOKEN="$entra_secret" bash "$SRC/conveyor.sh" tracker test --json 2>&1); rc=$?
  [ "$rc" = 1 ] && [[ $out != *"$entra_secret"* ]] \
    && jq -e '.ok == false and ([.checks[] | select(.name == "auth" and .ok == false and (.detail | contains("az CLI")))] | length > 0)' <<<"$out" >/dev/null \
    || fail "expected host-mismatch refusal for bare az CLI: rc=$rc out=$out"
  [ ! -s "$AZ_REQ_LOG" ] || fail "bare az CLI sent HTTP request to non-default host: $(cat "$AZ_REQ_LOG")"
}

# Bug caught: `conveyor.sh tracker test --json` failed to verify host-bound PAT/Entra auth, WIQL execution, Agile/Basic/Scrum
# stateMap presets, or project visibility, sent credentials to a mismatched host, leaked tokens, or broke the `lib/tracker.sh` bridge.
t_trackerazdocli() {
  local AZ_DIR AZ_BIN AZ_HOME AZ_XDG AZ_REPO AZ_PORT_FILE AZ_PID_FILE AZ_REQ_LOG AZ_PORT AZ_MOCK_PID
  local out rc pat_secret entra_secret
  az_start_mock
  trap 'az_stop_mock' RETURN
  pat_secret='pat_never_leak_9876'
  entra_secret='entra_never_leak_5555'
  az_seed_auth_refs "$pat_secret"

  # 1. Capabilities check + host-bound PAT auth + Agile preset + private visibility.
  printf '{"remote":"upstream","tracker":{"type":"azure-devops","host":"http://127.0.0.1:%s","org":"acme","project":"myproj","workItemType":"Issue","authRef":"ado-pat","stateMap":{"open":"New, Active","closed":"Closed","notPlanned":"Removed"}}}\n' \
    "$AZ_PORT" > "$AZ_REPO/.conveyor/project.json"

  out=$(cd "$AZ_REPO" && env -u CONVEYOR_MAIN PATH="$AZ_BIN:$PATH" HOME="$AZ_HOME" XDG_CONFIG_HOME="$AZ_XDG" \
    AZDO_PAT="$pat_secret" bash "$SRC/conveyor.sh" tracker capabilities --json 2>&1); rc=$?
  [ "$rc" = 0 ] && jq -e '.type == "azure-devops" and .capabilities.label_events == true and .capabilities.edit_history == false and .capabilities.close_on_push == false and .capabilities.subissues == true' <<<"$out" >/dev/null \
    || fail "capabilities azure-devops failed: rc=$rc out=$out"

  out=$(cd "$AZ_REPO" && env -u CONVEYOR_MAIN PATH="$AZ_BIN:$PATH" HOME="$AZ_HOME" XDG_CONFIG_HOME="$AZ_XDG" \
    AZDO_PAT="$pat_secret" bash "$SRC/conveyor.sh" tracker test --json 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out != *"$pat_secret"* ]] \
    && jq -e '.ok == true and .type == "azure-devops" and .visibility == "private" and ([.checks[].name] | index("auth") != null and index("access") != null and index("states") != null and index("labels") != null and index("visibility") != null)' <<<"$out" >/dev/null \
    || fail "tracker test PAT failed or leaked secret: rc=$rc out=$out"
  grep -q '"auth": "Basic ' "$AZ_REQ_LOG" || fail "expected Basic auth header for AZDO_PAT: $(cat "$AZ_REQ_LOG")"

  # 2. Entra bearer token via host-bound az CLI authRef + Scrum preset.
  : > "$AZ_REQ_LOG"
  printf '{"tracker":{"type":"azure-devops","host":"http://127.0.0.1:%s","org":"acme","project":"myproj","workItemType":"Issue","authRef":"ado-cli","stateMap":{"open":"New, Approved, Committed","closed":"Done","notPlanned":"Removed"}}}\n' \
    "$AZ_PORT" > "$AZ_REPO/.conveyor/project.json"
  out=$(cd "$AZ_REPO" && env -u CONVEYOR_MAIN -u AZDO_PAT PATH="$AZ_BIN:$PATH" HOME="$AZ_HOME" XDG_CONFIG_HOME="$AZ_XDG" \
    AZ_CLI_TOKEN="$entra_secret" bash "$SRC/conveyor.sh" tracker test --json 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out != *"$entra_secret"* ]] \
    && jq -e '.ok == true and (.checks[] | select(.name == "states") | .detail | contains("Scrum preset"))' <<<"$out" >/dev/null \
    || fail "tracker test Entra/Scrum failed or leaked secret: rc=$rc out=$out"
  grep -q '"auth": "Bearer ' "$AZ_REQ_LOG" || fail "expected Bearer auth header for az token: $(cat "$AZ_REQ_LOG")"

  # 3. Missing stateMap state fails tracker test.
  printf '{"tracker":{"type":"azure-devops","host":"http://127.0.0.1:%s","org":"acme","project":"myproj","workItemType":"Issue","authRef":"ado-pat","stateMap":{"open":"New, Bogus","closed":"Closed","notPlanned":"Removed"}}}\n' \
    "$AZ_PORT" > "$AZ_REPO/.conveyor/project.json"
  out=$(cd "$AZ_REPO" && env -u CONVEYOR_MAIN PATH="$AZ_BIN:$PATH" HOME="$AZ_HOME" XDG_CONFIG_HOME="$AZ_XDG" \
    AZDO_PAT="$pat_secret" bash "$SRC/conveyor.sh" tracker test --json 2>&1); rc=$?
  [ "$rc" = 1 ] && jq -e '.ok == false and (.checks[] | select(.name == "states") | .ok == false and (.detail | contains("Bogus")))' <<<"$out" >/dev/null \
    || fail "tracker test did not fail on missing state: rc=$rc out=$out"

  # 4. Bridge reads open issues with HTML->Markdown conversion, milestone leaf, member association, and /updates label events.
  printf '{"tracker":{"type":"azure-devops","host":"http://127.0.0.1:%s","org":"acme","project":"myproj","workItemType":"Issue","authRef":"ado-pat","stateMap":{"open":"New, Active","closed":"Closed","notPlanned":"Removed"}}}\n' \
    "$AZ_PORT" > "$AZ_REPO/.conveyor/project.json"
  out=$(cd "$AZ_REPO" && env -u CONVEYOR_MAIN PATH="$AZ_BIN:$PATH" HOME="$AZ_HOME" XDG_CONFIG_HOME="$AZ_XDG" \
    AZDO_PAT="$pat_secret" CODE="$SRC" bash -c '. "$CODE/lib/tracker.sh"; tracker_openissues' 2>&1); rc=$?
  [ "$rc" = 0 ] && jq -e 'length == 1 and .[0].number == 42 and .[0].key == "#42" and .[0].state == "OPEN" and .[0].milestone.title == "Sprint 7" and .[0].authorAssociation == "MEMBER" and (.[0].body | contains("## Done when") and contains("- Works & cleans up"))' <<<"$out" >/dev/null \
    || fail "tracker_openissues azdo failed: rc=$rc out=$out"

  out=$(cd "$AZ_REPO" && env -u CONVEYOR_MAIN PATH="$AZ_BIN:$PATH" HOME="$AZ_HOME" XDG_CONFIG_HOME="$AZ_XDG" \
    AZDO_PAT="$pat_secret" CODE="$SRC" bash -c '. "$CODE/lib/tracker.sh"; tracker_call label_events "{\"number\":42}"' 2>&1); rc=$?
  [ "$rc" = 0 ] && jq -e 'length == 2 and .[1].__typename == "LabeledEvent" and .[1].label.name == "benefit-approved"' <<<"$out" >/dev/null \
    || fail "tracker_call label_events azdo failed: rc=$rc out=$out"

  # 5. Honor pack.remote ("upstream") when org/project are omitted from tracker block.
  printf '{"remote":"upstream","tracker":{"type":"azure-devops","host":"http://127.0.0.1:%s","workItemType":"Issue","authRef":"ado-pat"}}\n' \
    "$AZ_PORT" > "$AZ_REPO/.conveyor/project.json"
  out=$(cd "$AZ_REPO" && env -u CONVEYOR_MAIN PATH="$AZ_BIN:$PATH" HOME="$AZ_HOME" XDG_CONFIG_HOME="$AZ_XDG" \
    AZDO_PAT="$pat_secret" bash "$SRC/conveyor.sh" tracker test --json 2>&1); rc=$?
  [ "$rc" = 0 ] && jq -e '.ok == true and .repo == "app" and .visibility == "private"' <<<"$out" >/dev/null \
    || fail "tracker test ignored pack.remote upstream for azdo: rc=$rc out=$out"

  # 6. Host-bound authRef token authenticates without AZDO_PAT and stays masked.
  : > "$AZ_REQ_LOG"
  printf '{"tracker":{"type":"azure-devops","host":"http://127.0.0.1:%s","org":"acme","project":"myproj","authRef":"ado-tok"}}\n' \
    "$AZ_PORT" > "$AZ_REPO/.conveyor/project.json"
  out=$(cd "$AZ_REPO" && env -u CONVEYOR_MAIN -u AZDO_PAT PATH="$AZ_BIN:$PATH" HOME="$AZ_HOME" XDG_CONFIG_HOME="$AZ_XDG" \
    bash "$SRC/conveyor.sh" tracker test --json 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out != *"$pat_secret"* ]] && [[ $out == *'****9876'* ]] \
    && jq -e '.ok == true and .visibility == "private"' <<<"$out" >/dev/null \
    || fail "tracker test authRef token failed or leaked secret: rc=$rc out=$out"
  grep -q '"auth": "Basic ' "$AZ_REQ_LOG" || fail "expected Basic auth header for authRef token"

  # 7. Host-mismatch protection checks.
  az_check_host_refusals "$pat_secret" "$entra_secret"
}

# Bug caught: `conveyor/lib/tracker.sh` forge.* bridge failed to dispatch Azure Repos PR create/edit/list/view/merge,
# commit statuses, or repo visibility/slug through `get_forge`, sent malformed completion payloads, or leaked tokens.
t_trackerazdoforge() {
  local AZ_DIR AZ_BIN AZ_HOME AZ_XDG AZ_REPO AZ_PORT_FILE AZ_PID_FILE AZ_REQ_LOG AZ_PORT AZ_MOCK_PID
  local out rc pat_secret
  az_start_mock
  trap 'az_stop_mock' RETURN
  pat_secret='pat_forge_secret_4321'
  az_seed_auth_refs "$pat_secret"
  printf '%s\n' '{"remote":"upstream","tracker":{"type":"azure-devops","org":"acme","project":"myproj","repo":"app","authRef":"ado-cloud"}}' \
    > "$AZ_REPO/.conveyor/project.json"

  # Keep the real Azure remote and host-bound login. Send only the HTTP requests to the test server.
  local PYMOD transport
  eval "$(sed -n '/^PYMOD=/,/^import runpy/p' "$SRC/lib/records.sh")"
  transport='import urllib.request, os
open_request = urllib.request.OpenerDirector.open
def local_open(self, req, *args, **kwargs):
    assert req.host == "dev.azure.com"
    req.full_url = "http://127.0.0.1:" + os.environ["AZ_PORT"] + req.selector
    return open_request(self, req, *args, **kwargs)
urllib.request.OpenerDirector.open = local_open'
  PYMOD="${PYMOD%import runpy*}$transport"$'\n'"${PYMOD##*$'\n'}"

  az_forge_call() {
    (cd "$AZ_REPO" && env -u CONVEYOR_MAIN PATH="$AZ_BIN:$PATH" HOME="$AZ_HOME" XDG_CONFIG_HOME="$AZ_XDG" \
      PYMOD="$PYMOD" AZ_PORT="$AZ_PORT" CODE="$SRC" bash -c '. "$CODE/lib/tracker.sh"; tracker_call "$@"' _ "$@")
  }

  out=$(az_forge_call forge.repo_slug 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$out" = '"acme/myproj/app"' ] || fail "forge.repo_slug failed: rc=$rc out=$out"

  out=$(az_forge_call forge.repo_visibility 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$out" = '"private"' ] || fail "forge.repo_visibility failed: rc=$rc out=$out"

  out=$(az_forge_call forge.pr_create '{"title":"Add widget","body":"Desc","head":"feat/widget","base":"main"}' 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out != *"$pat_secret"* ]] && jq -e '.number == 7 and (.url | endswith("/_git/app/pullrequest/7"))' <<<"$out" >/dev/null \
    || fail "forge.pr_create failed: rc=$rc out=$out"

  out=$(az_forge_call forge.pr_edit '{"number":7,"title":"Renamed"}' 2>&1); rc=$?
  [ "$rc" = 0 ] && jq -e '.number == 7 and .updated == true' <<<"$out" >/dev/null \
    || fail "forge.pr_edit failed: rc=$rc out=$out"

  out=$(az_forge_call forge.pr_list '{"state":"open","head":"feat/widget","base":"main"}' 2>&1); rc=$?
  [ "$rc" = 0 ] && jq -e 'length == 1 and .[0].number == 7 and .[0].state == "OPEN" and .[0].headRefName == "feat/widget"' <<<"$out" >/dev/null \
    || fail "forge.pr_list failed: rc=$rc out=$out"
  local head
  head=$(jq -er '.[0].headRefOid' <<<"$out") || fail "forge.pr_list omitted the head: $out"

  out=$(az_forge_call forge.pr_view '{"number":7}' 2>&1); rc=$?
  [ "$rc" = 0 ] && jq -e '.number == 7 and .body == "PR body"' <<<"$out" >/dev/null \
    || fail "forge.pr_view failed: rc=$rc out=$out"

  # The bridge must reject a moved head before sending the completion PATCH.
  out=$(az_forge_call forge.pr_merge '{"number":7,"head":"old"}' 2>&1); rc=$?
  [ "$rc" != 0 ] && [[ $out == *"moved from old to $head"* ]] &&
    jq -se 'all(.body.status != "completed")' "$AZ_REQ_LOG" >/dev/null || fail "merged a moved head: $out"
  out=$(az_forge_call forge.pr_merge "$(jq -cn --arg head "$head" '{number:7,method:"squash",head:$head}')" 2>&1); rc=$?
  [ "$rc" = 0 ] && jq -e '.number == 7 and .merged == true and .method == "squash"' <<<"$out" >/dev/null \
    || fail "forge.pr_merge failed: rc=$rc out=$out"
  jq -e 'select(.method == "PATCH" and .body.status == "completed" and .body.lastMergeSourceCommit.commitId == "srcsha123" and .body.completionOptions.mergeStrategy == "squash")' \
    "$AZ_REQ_LOG" >/dev/null || fail "missing PR completion PATCH payload in log: $(cat "$AZ_REQ_LOG")"

  out=$(az_forge_call forge.commit_status_set '{"ref":"abc123","state":"success","context":"ci/build","description":"ok"}' 2>&1); rc=$?
  [ "$rc" = 0 ] && jq -e '.state == "success" and .context == "ci/build"' <<<"$out" >/dev/null \
    || fail "forge.commit_status_set failed: rc=$rc out=$out"

  out=$(az_forge_call forge.commit_status_get '{"ref":"abc123"}' 2>&1); rc=$?
  [ "$rc" = 0 ] && jq -e 'length == 1 and .[0].state == "success" and .[0].context == "ci/build"' <<<"$out" >/dev/null \
    || fail "forge.commit_status_get failed: rc=$rc out=$out"
  grep -q '"auth": "Basic ' "$AZ_REQ_LOG" || fail "expected Basic auth header on forge requests"
}

# Bug caught: `tracker test --config <file> --token-stdin --json` failed host-binding for unsaved Azure DevOps config,
# left `auth` ok on HTTP 401 with a bad PAT, leaked the PAT, or left credential/state files behind.
t_trackerazdounsaved() {
  local AZ_DIR AZ_BIN AZ_HOME AZ_XDG AZ_REPO AZ_PORT_FILE AZ_PID_FILE AZ_REQ_LOG AZ_PORT AZ_MOCK_PID
  local out rc good bad cfg fresh_xdg
  good='azdo_unsaved_good_1234'
  bad='azdo_unsaved_bad_9999'
  AZ_EXPECT_PAT="$good" az_start_mock
  trap 'az_stop_mock' RETURN
  cfg="$AZ_DIR/azdo-draft.json"
  fresh_xdg="$AZ_DIR/fresh-xdg"
  mkdir -p "$fresh_xdg"
  printf '{"type":"azure-devops","host":"http://127.0.0.1:%s","org":"acme","project":"myproj","workItemType":"Issue"}\n' "$AZ_PORT" > "$cfg"

  out=$(cd "$AZ_REPO" && env -u CONVEYOR_MAIN -u AZDO_PAT PATH="$AZ_BIN:$PATH" HOME="$AZ_HOME" XDG_CONFIG_HOME="$fresh_xdg" \
    bash "$SRC/conveyor.sh" tracker test --config "$cfg" --token-stdin --json <<<"$good" 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out != *"$good"* ]] \
    && jq -e '.ok == true and .type == "azure-devops" and .visibility == "private" and .authRef == null' <<<"$out" >/dev/null \
    || fail "unsaved azdo good token failed or leaked: rc=$rc out=$out"

  out=$(cd "$AZ_REPO" && env -u CONVEYOR_MAIN -u AZDO_PAT PATH="$AZ_BIN:$PATH" HOME="$AZ_HOME" XDG_CONFIG_HOME="$fresh_xdg" \
    bash "$SRC/conveyor.sh" tracker test --config "$cfg" --token-stdin --json <<<"$bad" 2>&1); rc=$?
  [ "$rc" = 1 ] && [[ $out != *"$bad"* ]] \
    && jq -e '.ok == false and ([.checks[] | select(.name == "auth" and .ok == false)] | length == 1)' <<<"$out" >/dev/null \
    || fail "unsaved azdo bad token did not fail auth check cleanly: rc=$rc out=$out"
  [ ! -e "$fresh_xdg/conveyor/tracker-auth.json" ] || fail "tracker test created tracker-auth.json"
  [ ! -e "$AZ_REPO/conveyor/state" ] || fail "tracker test created conveyor/state"
}

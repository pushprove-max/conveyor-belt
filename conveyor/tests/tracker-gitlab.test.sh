#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Real-caller tests for GitLab Tracker CLI (`conveyor.sh tracker capabilities|test`), the `conveyor/lib/tracker.sh`
# bridge, and `tracker_write` privacy enforcement on public vs private/internal GitLab projects.
# Only the HTTPS transport (`urllib.request.build_opener`) is intercepted; real `pylib.tracker`, `GitLabTracker`,
# `GitLabForge`, `writegate.py`, and `privacy/check.sh` run end to end.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/doctor.sh"
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

tgl_setup() {
  local real_py
  TGL_BIN=$T/$CASE/bin
  TGL_HOME=$T/$CASE/home
  TGL_XDG=$T/$CASE/xdg
  TGL_REPO=$T/$CASE/repo
  TGL_STATE=$T/$CASE/state
  TGL_CARDS=$T/$CASE/cards
  TGL_LOG=$T/$CASE/http.log
  mkdir -p "$TGL_BIN" "$TGL_HOME" "$TGL_XDG" "$TGL_REPO/.conveyor" "$TGL_STATE/s" "$TGL_CARDS"
  git init -q "$TGL_REPO"
  git -C "$TGL_REPO" remote add origin https://gitlab.com/acme/alpha.git
  real_py=$(type -P python3) || fail "python3 not found on PATH"

  # Write a python3 wrapper that runs the real pylib.tracker module with only urllib.request.build_opener
  # mocked to serve canned GitLab REST/GraphQL responses and record every HTTP request to TGL_LOG.
  cat > "$TGL_BIN/python3" <<EOF
#!/usr/bin/env bash
set -u
REAL_PY=${real_py@Q}
if [ -n "\${TGL_LOG:-}" ] && [ "\${1:-}" = -S ] && [ "\${2:-}" = -c ] && { [ "\${4:-}" = pylib.tracker ] || [ "\${4:-}" = pylib.tracker.cli ]; }; then
  shift 3
  exec "\$REAL_PY" -S -c '
import email.message, io, json, os, runpy, sys, urllib.error, urllib.parse
if sys.path[:1] == [""]: del sys.path[0]
mod = sys.argv.pop(1)
from pylib.forge import gitlab as fg

class _Resp:
    def __init__(self, body, headers=None):
        self._buf = io.BytesIO(json.dumps(body).encode("utf-8"))
        self.headers = headers or {}
    def read(self, n=-1): return self._buf.read(n)
    def __enter__(self): return self
    def __exit__(self, *a): return None

def _err(url, code, msg):
    m = email.message.Message()
    return urllib.error.HTTPError(url, code, "Error", m, io.BytesIO(json.dumps({"message": msg}).encode("utf-8")))

log_path = os.environ["TGL_LOG"]
expected_repo = os.environ.get("TGL_EXPECTED_REPO", "acme/alpha")
enc_repo = urllib.parse.quote(expected_repo, safe="")
vis = os.environ.get("TGL_VIS", "public")
auth_fail = os.environ.get("TGL_AUTH_FAIL", "0") == "1"
label_fail = os.environ.get("TGL_LABEL_FAIL", "0") == "1"

class _Opener:
    def open(self, req, timeout=None):
        method = req.get_method()
        parsed = urllib.parse.urlparse(req.full_url)
        body = json.loads(req.data.decode("utf-8")) if req.data is not None else None
        auth = dict(req.header_items()).get("Authorization", "")
        with open(log_path, "a", encoding="utf-8") as lf:
            lf.write(json.dumps({"method": method, "host": parsed.netloc, "path": parsed.path, "query": parsed.query, "auth": auth, "body": body}) + "\n")
        if auth_fail:
            raise _err(req.full_url, 401, "Unauthorized")
        p = parsed.path
        if p == "/api/v4/user":
            return _Resp({"username": "owner_gl"})
        if p == f"/api/v4/projects/{enc_repo}":
            return _Resp({"path_with_namespace": expected_repo, "visibility": vis})
        if p == f"/api/v4/projects/{enc_repo}/labels":
            if label_fail:
                raise _err(req.full_url, 403, "Forbidden")
            return _Resp([{"name": "P1", "color": "#ff0000", "description": ""}])
        if p == f"/api/v4/projects/{enc_repo}/members/all":
            return _Resp([{"username": "owner_gl", "access_level": 50}])
        if p == f"/api/v4/projects/{enc_repo}/issues" and method == "GET":
            return _Resp([{"iid": 7, "title": "GitLab issue", "description": "Body text", "labels": ["P1"], "state": "opened", "author": {"username": "owner_gl"}}])
        if p == f"/api/v4/projects/{enc_repo}/issues/7/notes" and method == "GET":
            return _Resp([{"id": 1, "system": True, "body": "reopened"}])
        if p == f"/api/v4/projects/{enc_repo}/issues/7/notes" and method == "POST":
            return _Resp({"id": 99, "body": body["body"], "created_at": "2026-12-20T00:00:00Z"})
        if p == "/api/graphql":
            return _Resp({"data": {"project": {"workItems": {"nodes": [], "pageInfo": {"hasNextPage": False, "endCursor": None}}}}})
        raise _err(req.full_url, 404, f"unmocked {method} {p}")

fg.urllib.request.build_opener = lambda *a: _Opener()
runpy.run_module(mod, run_name="__main__", alter_sys=True)
' "\$@"
fi
exec "\$REAL_PY" "\$@"
EOF
  chmod +x "$TGL_BIN/python3"
}

# Bug caught: `conveyor.sh tracker capabilities --json` or `tracker test --json` failed for gitlab.com or self-hosted
# nested subgroup projects, leaked raw tokens, ignored pack.remote, or passed on 403 labels / invalid host.
t_trackergitlabcli() {
  local TGL_BIN TGL_HOME TGL_XDG TGL_REPO TGL_STATE TGL_CARDS TGL_LOG out rc secret
  tgl_setup
  secret='glpat_never_leak_9876'

  # gitlab.com via GITLAB_TOKEN.
  printf '{"tracker":{"type":"gitlab"}}\n' > "$TGL_REPO/.conveyor/project.json"
  out=$(cd "$TGL_REPO" && env -u CONVEYOR_MAIN -u GITLAB_HOST PATH="$TGL_BIN:$PATH" HOME="$TGL_HOME" XDG_CONFIG_HOME="$TGL_XDG" \
    GITLAB_TOKEN="$secret" TGL_LOG="$TGL_LOG" TGL_EXPECTED_REPO="acme/alpha" TGL_VIS="public" \
    bash "$SRC/conveyor.sh" tracker capabilities --json 2>&1); rc=$?
  [ "$rc" = 0 ] && jq -e '.type == "gitlab" and .capabilities.edit_history == false and .capabilities.close_on_push == true and .capabilities.subissues == true and .capabilities.forge == true' <<<"$out" >/dev/null \
    || fail "capabilities gitlab failed: rc=$rc out=$out"

  out=$(cd "$TGL_REPO" && env -u CONVEYOR_MAIN -u GITLAB_HOST PATH="$TGL_BIN:$PATH" HOME="$TGL_HOME" XDG_CONFIG_HOME="$TGL_XDG" \
    GITLAB_TOKEN="$secret" TGL_LOG="$TGL_LOG" TGL_EXPECTED_REPO="acme/alpha" TGL_VIS="public" \
    bash "$SRC/conveyor.sh" tracker test --json 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out != *"$secret"* ]] \
    && jq -e '.ok == true and .type == "gitlab" and .host == "gitlab.com" and .repo == "acme/alpha" and .visibility == "public" and ([.checks[].name] | index("auth") != null and index("repo") != null and index("labels") != null and index("visibility") != null)' <<<"$out" >/dev/null \
    || fail "tracker test gitlab.com failed or leaked token: rc=$rc out=$out"

  # Self-hosted hostname with nested subgroup path, authRef token masking, internal->private visibility, and pack.remote.
  : > "$TGL_LOG"
  out=$(cd "$TGL_REPO" && env -u CONVEYOR_MAIN HOME="$TGL_HOME" XDG_CONFIG_HOME="$TGL_XDG" \
    bash "$SRC/conveyor.sh" tracker auth set gl-corp --type gitlab --method token --host gitlab.corp.example.com --token-stdin <<<"$secret" 2>&1); rc=$?
  [ "$rc" = 0 ] || fail "tracker auth set failed: rc=$rc out=$out"

  git -C "$TGL_REPO" remote set-url origin https://gitlab.corp.example.com/me/fork.git
  git -C "$TGL_REPO" remote add upstream https://gitlab.corp.example.com/platform/core/infra-api.git
  printf '{"remote":"upstream","tracker":{"type":"gitlab","host":"gitlab.corp.example.com","authRef":"gl-corp"}}\n' > "$TGL_REPO/.conveyor/project.json"
  out=$(cd "$TGL_REPO" && env -u CONVEYOR_MAIN PATH="$TGL_BIN:$PATH" HOME="$TGL_HOME" XDG_CONFIG_HOME="$TGL_XDG" \
    TGL_LOG="$TGL_LOG" TGL_EXPECTED_REPO="platform/core/infra-api" TGL_VIS="internal" \
    bash "$SRC/conveyor.sh" tracker test --json 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out != *"$secret"* ]] && [[ $out == *'****9876'* ]] \
    && jq -e '.ok == true and .type == "gitlab" and .host == "gitlab.corp.example.com" and .repo == "platform/core/infra-api" and .visibility == "private"' <<<"$out" >/dev/null \
    || fail "tracker test self-hosted nested subgroup failed: rc=$rc out=$out"
  grep -q 'platform%2Fcore%2Finfra-api' "$TGL_LOG" \
    || fail "expected URL-encoded nested subgroup path in HTTP log: $(cat "$TGL_LOG")"

  # 403 on labels must fail tracker test.
  out=$(cd "$TGL_REPO" && env -u CONVEYOR_MAIN PATH="$TGL_BIN:$PATH" HOME="$TGL_HOME" XDG_CONFIG_HOME="$TGL_XDG" \
    TGL_LOG="$TGL_LOG" TGL_EXPECTED_REPO="platform/core/infra-api" TGL_VIS="public" TGL_LABEL_FAIL=1 \
    bash "$SRC/conveyor.sh" tracker test --json 2>&1); rc=$?
  [ "$rc" = 1 ] && jq -e '.ok == false and (first(.checks[] | select(.name == "labels")).ok == false)' <<<"$out" >/dev/null \
    || fail "403 labels did not fail tracker test: rc=$rc out=$out"

  # 401 auth failure must fail tracker test without leaking secret.
  out=$(cd "$TGL_REPO" && env -u CONVEYOR_MAIN PATH="$TGL_BIN:$PATH" HOME="$TGL_HOME" XDG_CONFIG_HOME="$TGL_XDG" \
    TGL_LOG="$TGL_LOG" TGL_EXPECTED_REPO="platform/core/infra-api" TGL_AUTH_FAIL=1 \
    bash "$SRC/conveyor.sh" tracker test --json 2>&1); rc=$?
  [ "$rc" = 1 ] && [[ $out != *"$secret"* ]] \
    && jq -e '.ok == false and (first(.checks[] | select(.name == "auth")).ok == false)' <<<"$out" >/dev/null \
    || fail "401 auth failure did not fail tracker test cleanly: rc=$rc out=$out"

  # Invalid host fails closed.
  printf '{"tracker":{"type":"gitlab","host":"https://gitlab.corp.example.com"}}\n' > "$TGL_REPO/.conveyor/project.json"
  out=$(cd "$TGL_REPO" && env -u CONVEYOR_MAIN PATH="$TGL_BIN:$PATH" HOME="$TGL_HOME" XDG_CONFIG_HOME="$TGL_XDG" \
    TGL_LOG="$TGL_LOG" bash "$SRC/conveyor.sh" tracker test --json 2>&1); rc=$?
  [ "$rc" = 1 ] && [[ $out == *'invalid GitLab host'* ]] \
    || fail "invalid tracker.host was not refused: rc=$rc out=$out"
}

# Bug caught: `tracker test --config <file> --token-stdin --json` failed for an unsaved GitLab block (using `repo`
# as written by the Board form), passed on a bad token, leaked the token, or left files behind.
t_trackergitlabunsaved() {
  local TGL_BIN TGL_HOME TGL_XDG TGL_REPO TGL_STATE TGL_CARDS TGL_LOG out rc good bad cfg fresh_xdg
  tgl_setup
  good='glpat_unsaved_good_1234'
  bad='glpat_unsaved_bad_9999'
  cfg="$T/$CASE/gitlab-draft.json"
  fresh_xdg="$T/$CASE/fresh-xdg"
  mkdir -p "$fresh_xdg"
  printf '{"type":"gitlab","host":"gitlab.corp.example.com","repo":"platform/core/infra-api","useWorkItems":true}\n' > "$cfg"

  out=$(cd "$TGL_REPO" && env -u CONVEYOR_MAIN -u GITLAB_TOKEN PATH="$TGL_BIN:$PATH" HOME="$TGL_HOME" XDG_CONFIG_HOME="$fresh_xdg" \
    TGL_LOG="$TGL_LOG" TGL_EXPECTED_REPO="platform/core/infra-api" TGL_VIS="private" \
    bash "$SRC/conveyor.sh" tracker test --config "$cfg" --token-stdin --json <<<"$good" 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out != *"$good"* ]] \
    && jq -e '.ok == true and .type == "gitlab" and .host == "gitlab.corp.example.com" and .repo == "platform/core/infra-api" and .visibility == "private" and .authRef == null' <<<"$out" >/dev/null \
    || fail "unsaved gitlab good token failed or leaked: rc=$rc out=$out"
  grep -q "\"auth\": \"Bearer $good\"" "$TGL_LOG" || fail "expected Bearer token header in HTTP log"

  out=$(cd "$TGL_REPO" && env -u CONVEYOR_MAIN -u GITLAB_TOKEN PATH="$TGL_BIN:$PATH" HOME="$TGL_HOME" XDG_CONFIG_HOME="$fresh_xdg" \
    TGL_LOG="$TGL_LOG" TGL_EXPECTED_REPO="platform/core/infra-api" TGL_AUTH_FAIL=1 \
    bash "$SRC/conveyor.sh" tracker test --config "$cfg" --token-stdin --json <<<"$bad" 2>&1); rc=$?
  [ "$rc" = 1 ] && [[ $out != *"$bad"* ]] \
    && jq -e '.ok == false and (first(.checks[] | select(.name == "auth")).ok == false)' <<<"$out" >/dev/null \
    || fail "unsaved gitlab bad token did not fail auth check cleanly: rc=$rc out=$out"
  [ ! -e "$fresh_xdg/conveyor/tracker-auth.json" ] || fail "tracker test created tracker-auth.json"
  [ ! -e "$TGL_REPO/conveyor/state" ] || fail "tracker test created conveyor/state"
}

# Bug caught: `tracker_write` failed to enforce privacy checks on a public GitLab project (or posted a dirty comment),
# or blocked a write on an internal (private) GitLab project.
t_trackergitlabwrite() {
  local TGL_BIN TGL_HOME TGL_XDG TGL_REPO TGL_STATE TGL_CARDS TGL_LOG out rc sample_email
  tgl_setup
  sample_email="dev$(printf '@')corp.invalid"
  git -C "$TGL_REPO" remote set-url origin https://gitlab.corp.example.com/platform/core/infra-api.git
  printf '{"tracker":{"type":"gitlab","host":"gitlab.corp.example.com","repo":"platform/core/infra-api"}}\n' > "$TGL_REPO/.conveyor/project.json"

  # Public project: private email must be blocked with exit 3 and zero POST requests sent.
  : > "$TGL_LOG"
  out=$(cd "$TGL_REPO" && env -u CONVEYOR_MAIN PATH="$TGL_BIN:$PATH" HOME="$TGL_HOME" XDG_CONFIG_HOME="$TGL_XDG" \
    GITLAB_TOKEN="glpat_write_tok" TGL_LOG="$TGL_LOG" TGL_EXPECTED_REPO="platform/core/infra-api" TGL_VIS="public" \
    STATE="$TGL_STATE/s" CARDS="$TGL_CARDS" CODE="$SRC" \
    bash -c 'eval "$(sed -n "/^PYMOD=/,/^import runpy/p" "$CODE/lib/records.sh")"; . "$CODE/lib/tracker.sh"; tracker_write comment_issue "$1"' _ "{\"number\":7,\"body\":\"Contact ${sample_email}\"}" 2>&1); rc=$?
  [ "$rc" = 3 ] && [[ $out == *'nothing posted'* ]] \
    || fail "tracker_write did not block private email on public GitLab project: rc=$rc out=$out"
  ! grep -q '"method": "POST"' "$TGL_LOG" \
    || fail "tracker_write sent POST despite privacy hit: $(cat "$TGL_LOG")"

  # Public project: clean comment succeeds and posts with Bearer token.
  : > "$TGL_LOG"
  out=$(cd "$TGL_REPO" && env -u CONVEYOR_MAIN PATH="$TGL_BIN:$PATH" HOME="$TGL_HOME" XDG_CONFIG_HOME="$TGL_XDG" \
    GITLAB_TOKEN="glpat_write_tok" TGL_LOG="$TGL_LOG" TGL_EXPECTED_REPO="platform/core/infra-api" TGL_VIS="public" \
    STATE="$TGL_STATE/s" CARDS="$TGL_CARDS" CODE="$SRC" \
    bash -c 'eval "$(sed -n "/^PYMOD=/,/^import runpy/p" "$CODE/lib/records.sh")"; . "$CODE/lib/tracker.sh"; tracker_write comment_issue '\''{"number":7,"body":"Clean public comment"}'\''' 2>&1); rc=$?
  [ "$rc" = 0 ] && jq -e '.number == 7 and .id == 99' <<<"$out" >/dev/null \
    || fail "tracker_write refused clean comment on public GitLab project: rc=$rc out=$out"
  grep -q '"method": "POST".*platform%2Fcore%2Finfra-api/issues/7/notes' "$TGL_LOG" \
    || fail "expected POST note request in log: $(cat "$TGL_LOG")"
  grep -q '"auth": "Bearer glpat_write_tok"' "$TGL_LOG" \
    || fail "expected Bearer token header in log: $(cat "$TGL_LOG")"

  # Internal GitLab project maps to private -> private email is allowed without public privacy block.
  : > "$TGL_LOG"
  out=$(cd "$TGL_REPO" && env -u CONVEYOR_MAIN PATH="$TGL_BIN:$PATH" HOME="$TGL_HOME" XDG_CONFIG_HOME="$TGL_XDG" \
    GITLAB_TOKEN="glpat_write_tok" TGL_LOG="$TGL_LOG" TGL_EXPECTED_REPO="platform/core/infra-api" TGL_VIS="internal" \
    STATE="$TGL_STATE/s" CARDS="$TGL_CARDS" CODE="$SRC" \
    bash -c 'eval "$(sed -n "/^PYMOD=/,/^import runpy/p" "$CODE/lib/records.sh")"; . "$CODE/lib/tracker.sh"; tracker_write comment_issue "$1"' _ "{\"number\":7,\"body\":\"Contact ${sample_email}\"}" 2>&1); rc=$?
  [ "$rc" = 0 ] && jq -e '.number == 7 and .id == 99' <<<"$out" >/dev/null \
    || fail "tracker_write blocked comment on internal (private) GitLab project: rc=$rc out=$out"
}

# Bug caught: `conveyor/lib/tracker.sh` bridge functions failed for GitLab (dropped reopened state, authorAssociation,
# edit_history=false, or nested subgroup issue_url).
t_trackergitlabbridge() {
  local TGL_BIN TGL_HOME TGL_XDG TGL_REPO TGL_STATE TGL_CARDS TGL_LOG out rc
  tgl_setup
  git -C "$TGL_REPO" remote set-url origin https://gitlab.corp.example.com/platform/core/infra-api.git
  printf '{"tracker":{"type":"gitlab","host":"gitlab.corp.example.com","repo":"platform/core/infra-api"}}\n' > "$TGL_REPO/.conveyor/project.json"

  out=$(cd "$TGL_REPO" && env -u CONVEYOR_MAIN PATH="$TGL_BIN:$PATH" HOME="$TGL_HOME" XDG_CONFIG_HOME="$TGL_XDG" \
    GITLAB_TOKEN="glpat_bridge_tok" TGL_LOG="$TGL_LOG" TGL_EXPECTED_REPO="platform/core/infra-api" \
    CODE="$SRC" bash -c '. "$CODE/lib/tracker.sh"; tracker_caps' 2>&1); rc=$?
  [ "$rc" = 0 ] && jq -e '.edit_history == false and .close_on_push == true and .subissues == true' <<<"$out" >/dev/null \
    || fail "tracker_caps failed: rc=$rc out=$out"

  out=$(cd "$TGL_REPO" && env -u CONVEYOR_MAIN PATH="$TGL_BIN:$PATH" HOME="$TGL_HOME" XDG_CONFIG_HOME="$TGL_XDG" \
    GITLAB_TOKEN="glpat_bridge_tok" TGL_LOG="$TGL_LOG" TGL_EXPECTED_REPO="platform/core/infra-api" \
    CODE="$SRC" bash -c '. "$CODE/lib/tracker.sh"; tracker_openissues' 2>&1); rc=$?
  [ "$rc" = 0 ] && jq -e 'length == 1 and .[0].key == "#7" and .[0].url == "https://gitlab.corp.example.com/platform/core/infra-api/-/issues/7" and .[0].authorAssociation == "OWNER" and .[0].stateReason == "REOPENED"' <<<"$out" >/dev/null \
    || fail "tracker_openissues failed: rc=$rc out=$out"

  out=$(cd "$TGL_REPO" && env -u CONVEYOR_MAIN PATH="$TGL_BIN:$PATH" HOME="$TGL_HOME" XDG_CONFIG_HOME="$TGL_XDG" \
    GITLAB_TOKEN="glpat_bridge_tok" TGL_LOG="$TGL_LOG" TGL_EXPECTED_REPO="platform/core/infra-api" \
    CODE="$SRC" bash -c '. "$CODE/lib/tracker.sh"; tracker_call issue_url "{\"number\":\"#42\"}"' 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$out" = '"https://gitlab.corp.example.com/platform/core/infra-api/-/issues/42"' ] \
    || fail "tracker_call issue_url failed: rc=$rc out=$out"
}

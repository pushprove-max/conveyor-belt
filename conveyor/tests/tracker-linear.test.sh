#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Real-caller integration tests for the Linear GraphQL tracker driver (`conveyor.sh tracker capabilities|test`,
# `conveyor/lib/tracker.sh` bridge, and `pushclosed()` explicit close-on-push) against a local stdlib HTTPServer
# mock of Linear's `/graphql` endpoint.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/doctor.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/landas.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/linear.sh"
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

lin_install_pairing_wrappers() {
  local real_py
  LIN_BIN=$T/$CASE/linbin
  LIN_FORGE_LOG=$T/$CASE/forge.log
  LIN_GH_LOG=$T/$CASE/gh.log
  mkdir -p "$LIN_BIN"
  : > "$LIN_FORGE_LOG"
  real_py=$(type -P python3) || fail "python3 not found on PATH"

  # stub: records gh calls and serves GitHubForge repo/pr calls when LIN_GH_ALLOW=1.
  cat > "$LIN_BIN/gh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${LIN_GH_LOG}"
if [ "${LIN_GH_ALLOW:-0}" != 1 ]; then
  echo "unexpected gh call: $*" >&2
  exit 99
fi
case "$1 ${2:-}" in
  "issue close") exit 0 ;;
  "repo view")
    [ "${LIN_GH_VIS_FAIL:-0}" = 0 ] || { echo "gh repo view failed" >&2; exit 1; }
    printf '{"visibility":"%s"}\n' "${LIN_GH_VIS:-PUBLIC}" ;;
  "pr list")
    printf '%s\n' "${LIN_GH_PRS:-[]}" ;;
  "pr create")
    cat > "${LIN_GH_BODY:-/dev/null}"
    printf 'https://github.com/acme/widget/pull/17\n' ;;
  "pr edit")
    cat > "${LIN_GH_BODY:-/dev/null}" ;;
  *)
    echo "unexpected allowed gh call: $*" >&2; exit 1 ;;
esac
EOF
  chmod +x "$LIN_BIN/gh"
  lin_write_forge_py_wrapper "$real_py"
}

lin_write_forge_py_wrapper() {
  local real_py=$1
  # Wrap python3 so real pylib.tracker, LinearTracker, GitLabForge, AzdoForge, and writegate run end to end
  # while only HTTPS calls to gitlab.example.com and dev.azure.com are served locally.
  cat > "$LIN_BIN/python3" <<EOF
#!/usr/bin/env bash
set -u
REAL_PY=${real_py@Q}
if [ -n "\${LIN_FORGE_LOG:-}" ] && [ "\${1:-}" = -S ] && [ "\${2:-}" = -c ] && { [ "\${4:-}" = pylib.tracker ] || [ "\${4:-}" = pylib.tracker.cli ]; }; then
  shift 3
  exec "\$REAL_PY" -S -c '
import json, os, runpy, sys, urllib.parse, urllib.request
if sys.path[:1] == [""]: del sys.path[0]
from pylib.tests.httphelp import FakeResponse, http_error
mod = sys.argv.pop(1)
orig_build = urllib.request.build_opener
log_path = os.environ["LIN_FORGE_LOG"]
gl_vis = os.environ.get("LIN_GL_VIS", "public")
az_vis = os.environ.get("LIN_AZ_VIS", "public")
gl_prs = json.loads(os.environ.get("LIN_GL_PRS", "[]"))
az_prs = json.loads(os.environ.get("LIN_AZ_PRS", "[]"))
vis_fail = os.environ.get("LIN_FORGE_VIS_FAIL", "0") == "1"

class _ForgeOpener:
    def __init__(self, real_opener): self._real = real_opener
    def open(self, req, timeout=None):
        u = urllib.parse.urlparse(req.full_url)
        if u.hostname not in ("gitlab.example.com", "dev.azure.com"):
            return self._real.open(req, timeout=timeout)
        m = req.get_method()
        auth = dict(req.header_items()).get("Authorization", "")
        body = json.loads(req.data.decode("utf-8")) if req.data is not None else None
        with open(log_path, "a", encoding="utf-8") as lf:
            lf.write(json.dumps({"host": u.hostname, "method": m, "path": u.path, "query": u.query, "auth": auth, "body": body}) + "\n")
        if u.hostname == "gitlab.example.com":
            if u.path.endswith("/issues"):
                return FakeResponse([{"iid": 42, "title": "T42", "state": "opened"}])
            if u.path.endswith(("/members/all", "/issues/42/notes")):
                return FakeResponse([])
            if u.path.endswith("/projects/group%2Fsub%2Fapp"):
                if vis_fail:
                    raise http_error(req.full_url, 500, "{\"message\":\"boom\"}")
                return FakeResponse({"id": 10, "visibility": gl_vis, "merge_method": "merge"})
            if u.path.endswith("/merge_requests") and m == "GET":
                return FakeResponse(gl_prs)
            if u.path.endswith("/merge_requests") and m == "POST":
                return FakeResponse({"iid": 11, "web_url": "https://gitlab.example.com/group/sub/app/-/merge_requests/11", "title": body["title"]})
            if "/merge_requests/" in u.path and u.path.endswith("/merge") and m == "PUT":
                return FakeResponse({"iid": 11, "state": "merged"})
            if "/merge_requests/" in u.path and m == "PUT":
                return FakeResponse({"iid": 11, "state": "opened"})
            if "/merge_requests/" in u.path and m == "GET":
                return FakeResponse(gl_prs[0] if gl_prs else {"iid": 11, "state": "merged", "merged_at": "2026-12-20T05:00:00Z", "closed_at": "2026-12-20T05:00:00Z", "source_project_id": 10, "target_project_id": 10})
        if u.hostname == "dev.azure.com":
            if "/_apis/projects/" in u.path:
                if vis_fail:
                    raise http_error(req.full_url, 500, "{\"message\":\"boom\"}")
                return FakeResponse({"name": "proj", "visibility": az_vis})
            if u.path.endswith("/pullrequests") and m == "GET":
                return FakeResponse({"value": az_prs})
            if u.path.endswith("/pullrequests") and m == "POST":
                return FakeResponse({"pullRequestId": 21, "title": body["title"], "_links": {"web": {"href": "https://dev.azure.com/acme/proj/_git/app/pullrequest/21"}}})
        raise http_error(req.full_url, 404, "{}")

def _patched_build(*handlers):
    return _ForgeOpener(orig_build(*handlers))

urllib.request.build_opener = _patched_build
sys.argv = [mod] + sys.argv[1:]
runpy.run_module(mod, run_name="__main__")
' "\$@"
fi
exec "\$REAL_PY" "\$@"
EOF
  chmod +x "$LIN_BIN/python3"
}

lin_start_mock() {
  LIN_DIR=$T/$CASE
  LIN_HOME=$LIN_DIR/home
  LIN_XDG=$LIN_DIR/xdg
  LIN_REPO=$LIN_DIR/repo
  LIN_STATE=$LIN_DIR/state
  LIN_CARDS=$LIN_DIR/cards
  mkdir -p "$LIN_HOME" "$LIN_XDG" "$LIN_REPO/.conveyor" "$LIN_STATE/s" "$LIN_CARDS"
  git init -q "$LIN_REPO"
  git -C "$LIN_REPO" remote add upstream https://github.com/acme/widget.git
  lin_mock_start "$LIN_DIR" "$LIN_DIR/req.log"
}

lin_stop_mock() {
  lin_mock_stop
}

# Bug caught: `conveyor.sh tracker capabilities` or `tracker test --json` failed to verify Linear auth, team,
# project filter, stateMap, labels, and paired forge using the pack's remote setting, leaked the API key,
# or sent bare LINEAR_API_KEY to a non-Linear host.
t_trackertestlinear() {
  # shellcheck disable=SC2034 # set by lin_mock_start and read by lin_mock_stop
  local LIN_DIR LIN_HOME LIN_XDG LIN_REPO LIN_STATE LIN_CARDS LIN_PORT_FILE LIN_LOG LIN_PID='' LIN_PORT LIN_URL
  local secret='lin_api_cli_secret_6789' out rc
  lin_start_mock
  trap 'lin_stop_mock' RETURN

  out=$(cd "$LIN_REPO" && env -u CONVEYOR_MAIN HOME="$LIN_HOME" XDG_CONFIG_HOME="$LIN_XDG" \
    bash "$SRC/conveyor.sh" tracker auth set lin-ref --type linear --method token --host "$LIN_URL" --token-stdin <<<"$secret" 2>&1); rc=$?
  [ "$rc" = 0 ] || fail "auth set failed: rc=$rc out=$out"

  printf '{"remote":"upstream","tracker":{"type":"linear","host":"%s","team":"ENG","project":"Core","stateMap":{"done":"Done","canceled":"Canceled"},"forge":"auto","authRef":"lin-ref"}}\n' "$LIN_URL" > "$LIN_REPO/.conveyor/project.json"
  out=$(cd "$LIN_REPO" && env -u CONVEYOR_MAIN HOME="$LIN_HOME" XDG_CONFIG_HOME="$LIN_XDG" \
    bash "$SRC/conveyor.sh" tracker capabilities --json 2>&1); rc=$?
  [ "$rc" = 0 ] && jq -e '.type == "linear" and .capabilities.edit_history == false and .capabilities.close_on_push == false and .capabilities.rate_limit == true' <<<"$out" >/dev/null \
    || fail "capabilities linear --json wrong: rc=$rc out=$out"

  out=$(cd "$LIN_REPO" && env -u CONVEYOR_MAIN HOME="$LIN_HOME" XDG_CONFIG_HOME="$LIN_XDG" \
    bash "$SRC/conveyor.sh" tracker test --json 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out != *"$secret"* ]] && [[ $out == *'****6789'* ]] \
    && jq -e '.ok == true and .type == "linear" and .authRef == "lin-ref"
      and (.checks[] | select(.name == "team") | .ok == true and .team == "ENG")
      and (.checks[] | select(.name == "project") | .ok == true and .project == "Core")
      and (.checks[] | select(.name == "states") | .ok == true and .done == "Done" and .canceled == "Canceled")
      and (.checks[] | select(.name == "labels") | .ok == true)
      and (.checks[] | select(.name == "forge") | .ok == true and .provider == "github" and .remote == "upstream")' <<<"$out" >/dev/null \
    || fail "tracker test linear failed or leaked secret: rc=$rc out=$out"

  # Bare LINEAR_API_KEY without authRef must be refused for non-default hosts.
  printf '{"tracker":{"type":"linear","host":"%s","team":"ENG","forge":"none"}}\n' "$LIN_URL" > "$LIN_REPO/.conveyor/project.json"
  out=$(cd "$LIN_REPO" && env -u CONVEYOR_MAIN HOME="$LIN_HOME" XDG_CONFIG_HOME="$LIN_XDG" LINEAR_API_KEY="$secret" \
    bash "$SRC/conveyor.sh" tracker test --json 2>&1); rc=$?
  [ "$rc" != 0 ] && [[ $out != *"$secret"* ]] \
    && jq -e '.ok == false and (.checks[] | select(.name == "auth") | .ok == false and (.detail | contains("LINEAR_API_KEY")) and (.detail | contains("https://api.linear.app")))' <<<"$out" >/dev/null \
    || fail "bare LINEAR_API_KEY was not refused on non-default host: rc=$rc out=$out"

  # forge=none passes without needing a git remote, using a host-scoped env authRef for LINEAR_API_KEY.
  out=$(cd "$LIN_REPO" && env -u CONVEYOR_MAIN HOME="$LIN_HOME" XDG_CONFIG_HOME="$LIN_XDG" \
    bash "$SRC/conveyor.sh" tracker auth set lin-env --type linear --method env --env-var LINEAR_API_KEY --host "$LIN_URL" 2>&1); rc=$?
  [ "$rc" = 0 ] || fail "auth set env failed: rc=$rc out=$out"
  printf '{"tracker":{"type":"linear","host":"%s","team":"ENG","forge":"none","authRef":"lin-env"}}\n' "$LIN_URL" > "$LIN_REPO/.conveyor/project.json"
  out=$(cd "$LIN_REPO" && env -u CONVEYOR_MAIN HOME="$LIN_HOME" XDG_CONFIG_HOME="$LIN_XDG" LINEAR_API_KEY="$secret" \
    bash "$SRC/conveyor.sh" tracker test --json 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out != *"$secret"* ]] \
    && jq -e '.ok == true and (.checks[] | select(.name == "forge") | .ok == true and .mode == "none")' <<<"$out" >/dev/null \
    || fail "tracker test linear forge=none failed: rc=$rc out=$out"
}

# Bug caught: pushclosed() failed to explicitly close a Linear issue and post its landed-commit comment when
# close_on_push=false, or bridge ops dropped ENG-42 keys, Depends on merging, label_events, or rate_limit.
t_linearbridgeandpushclosed() {
  # shellcheck disable=SC2034 # set by lin_mock_start and read by lin_mock_stop
  local LIN_DIR LIN_HOME LIN_XDG LIN_REPO LIN_STATE LIN_CARDS LIN_PORT_FILE LIN_LOG LIN_PID='' LIN_PORT LIN_URL
  local secret='lin_api_push_5555' out rc
  lin_start_mock
  trap 'lin_stop_mock' RETURN
  out=$(cd "$LIN_REPO" && env -u CONVEYOR_MAIN HOME="$LIN_HOME" XDG_CONFIG_HOME="$LIN_XDG" \
    bash "$SRC/conveyor.sh" tracker auth set lin-env --type linear --method env --env-var LINEAR_API_KEY --host "$LIN_URL" 2>&1); rc=$?
  [ "$rc" = 0 ] || fail "auth set env failed: rc=$rc out=$out"
  printf '{"tracker":{"type":"linear","host":"%s","team":"ENG","project":"Core","forge":"none","authRef":"lin-env"}}\n' "$LIN_URL" > "$LIN_REPO/.conveyor/project.json"

  out=$(cd "$LIN_REPO" && env -u CONVEYOR_MAIN HOME="$LIN_HOME" XDG_CONFIG_HOME="$LIN_XDG" LINEAR_API_KEY="$secret" \
    bash -c '. "$1/lib/tracker.sh"; tracker_call list_issues '\''{"state":"open"}'\''' _ "$SRC" 2>&1); rc=$?
  [ "$rc" = 0 ] && jq -e '.[0].number == 42 and .[0].key == "ENG-42" and .[0].stateReason == "REOPENED" and (.[0].labels | map(.name) | index("P1")) and (.[0].body | contains("Depends on: #10"))' <<<"$out" >/dev/null \
    || fail "list_issues via tracker.sh failed: rc=$rc out=$out"

  out=$(cd "$LIN_REPO" && env -u CONVEYOR_MAIN HOME="$LIN_HOME" XDG_CONFIG_HOME="$LIN_XDG" LINEAR_API_KEY="$secret" \
    bash -c '. "$1/lib/tracker.sh"; tracker_call label_events '\''{"number":"ENG-42"}'\''' _ "$SRC" 2>&1); rc=$?
  [ "$rc" = 0 ] && jq -e '.[0].__typename == "LabeledEvent" and .[0].label.name == "benefit-approved"' <<<"$out" >/dev/null \
    || fail "label_events via tracker.sh failed: rc=$rc out=$out"

  out=$(cd "$LIN_REPO" && env -u CONVEYOR_MAIN HOME="$LIN_HOME" XDG_CONFIG_HOME="$LIN_XDG" LINEAR_API_KEY="$secret" \
    bash -c '. "$1/lib/tracker.sh"; tracker_call rate_limit' _ "$SRC" 2>&1); rc=$?
  [ "$rc" = 0 ] && jq -e '.limit == 1500 and .remaining == 1499 and .resetEpoch == 1766188800' <<<"$out" >/dev/null \
    || fail "rate_limit via tracker.sh failed: rc=$rc out=$out"

  # Exercise real pushclosed() from conveyor/lib/push.sh.
  out=$(cd "$LIN_REPO" && env -u CONVEYOR_MAIN HOME="$LIN_HOME" XDG_CONFIG_HOME="$LIN_XDG" LINEAR_API_KEY="$secret" \
    bash -c '
      CODE="$1"; HERE="$1"; STATE="$2/s"; CARDS="$3"; BRANCH="main"
      packget() { [ "$1" = tracker.type ] && { printf -v "$2" linear; return 0; }; return 1; }
      dwkept() { :; }
      record() { printf "%s\t%s\t%s\t%s\t%s\n" "$1" "$2" "$3" "$4" "${5:-}"; }
      eval "$(sed -n "/^PYMOD=/,/^import runpy/p" "$1/lib/records.sh")"
      . "$1/lib/tracker.sh"
      # Load only pushclosed() from lib/push.sh so the real function runs without full loop state.
      eval "$(sed -n "/^pushclosed() {/,/^}/p" "$1/lib/push.sh")"
      pushclosed "card-42 42 abc123def"
    ' _ "$SRC" "$LIN_STATE" "$LIN_CARDS" 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out == *$'card-42\t42\tissue\tok'* ]] \
    || fail "pushclosed() did not close Linear issue 42: rc=$rc out=$out"
  jq -se 'any(.[]; .variables.input.stateId == "st-done")' < "$LIN_LOG" >/dev/null \
    || fail "pushclosed() did not transition Linear issue to Done: $(cat "$LIN_LOG")"
  jq -se 'any(.[]; .variables.input.body == "Landed on main in abc123def.")' < "$LIN_LOG" >/dev/null \
    || fail "pushclosed() did not post landed-commit comment: $(cat "$LIN_LOG")"
}

lin_forge_write() { # <payload>
  ( PATH="$LIN_BIN:$PATH" HOME="$LIN_HOME" XDG_CONFIG_HOME="$LIN_XDG" \
    LINEAR_API_KEY="lin_api_vis_1" LIN_FORGE_LOG="$LIN_FORGE_LOG" LIN_GH_LOG="$LIN_GH_LOG" \
    la_eng tracker_write forge.pr_create "$1" ) 2>&1
}

# Bug caught: Linear reach_check() omitting visibility or get_forge() failing/forwarding Linear authRef,
# so tracker_write forge.* skipped privacy checks on public GitHub/GitLab/Azure Repos remotes or blocked private/internal ones.
t_linearforgevis() {
  # shellcheck disable=SC2034 # set by lin_mock_start and read by lin_mock_stop
  local LIN_DIR LIN_HOME LIN_XDG LIN_REPO LIN_STATE LIN_CARDS LIN_PORT_FILE LIN_LOG LIN_PID='' LIN_PORT LIN_URL
  local LIN_BIN LIN_FORGE_LOG LIN_GH_LOG out rc sample_email payload
  sample_email="dev$(printf '@')corp.invalid"
  payload="{\"title\":\"T\",\"body\":\"Contact ${sample_email}\",\"head\":\"conveyor/landing\",\"base\":\"main\"}"
  setup '[]'
  lin_start_mock
  lin_install_pairing_wrappers
  trap 'lin_mock_stop' RETURN

  out=$(cd "$R" && HOME="$LIN_HOME" XDG_CONFIG_HOME="$LIN_XDG" \
    bash "$SRC/conveyor.sh" tracker auth set lin-ref --type linear --method env --env-var LINEAR_API_KEY --host "$LIN_URL" 2>&1); rc=$?
  [ "$rc" = 0 ] || fail "auth set env failed: rc=$rc out=$out"

  # 1) GitHub remote: public blocks email, private allows, visibility failure fails closed.
  git -C "$R" remote set-url origin https://github.com/acme/widget.git
  tune --arg u "$LIN_URL" '.remote = "origin" | .tracker = {type:"linear",host:$u,team:"ENG",forge:"auto",authRef:"lin-ref"}'
  : > "$LIN_GH_LOG"
  out=$(LIN_GH_ALLOW=1 LIN_GH_VIS=PUBLIC lin_forge_write "$payload"); rc=$?
  [ "$rc" = 3 ] && [[ $out == *'nothing posted'* ]] && ! grep -q '^pr create' "$LIN_GH_LOG" \
    || fail "GitHub public paired repo did not block email: rc=$rc out=$out gh=$(cat "$LIN_GH_LOG")"
  out=$(LIN_GH_ALLOW=1 LIN_GH_VIS=PRIVATE lin_forge_write "$payload"); rc=$?
  [ "$rc" = 0 ] && jq -e '.number == 17' <<<"$out" >/dev/null \
    || fail "GitHub private paired repo blocked email: rc=$rc out=$out"
  out=$(LIN_GH_ALLOW=1 LIN_GH_VIS_FAIL=1 lin_forge_write "$payload"); rc=$?
  [ "$rc" = 3 ] && [[ $out == *'nothing posted'* ]] \
    || fail "GitHub visibility failure did not fail closed: rc=$rc out=$out"

  # 2) GitLab nested subgroup remote: public blocks, internal (private) allows using GITLAB_TOKEN (not Linear authRef).
  git -C "$R" remote set-url origin https://gitlab.example.com/group/sub/app.git
  : > "$LIN_FORGE_LOG"; : > "$LIN_GH_LOG"
  out=$(GITLAB_TOKEN="glpat_pair_tok" LIN_GL_VIS=public lin_forge_write "$payload"); rc=$?
  [ "$rc" = 3 ] && ! grep -q '"method": "POST"' "$LIN_FORGE_LOG" && [ ! -s "$LIN_GH_LOG" ] \
    || fail "GitLab public paired repo did not block email or called gh: rc=$rc out=$out log=$(cat "$LIN_FORGE_LOG")"
  out=$(GITLAB_TOKEN="glpat_pair_tok" LIN_GL_VIS=internal lin_forge_write "$payload"); rc=$?
  [ "$rc" = 0 ] && jq -e '.number == 11' <<<"$out" >/dev/null \
    && grep -q '"auth": "Bearer glpat_pair_tok"' "$LIN_FORGE_LOG" && [ ! -s "$LIN_GH_LOG" ] \
    || fail "GitLab internal paired repo failed: rc=$rc out=$out log=$(cat "$LIN_FORGE_LOG")"

  # 3) Azure Repos remote: public blocks, private allows using AZDO_PAT (not Linear authRef).
  git -C "$R" remote set-url origin https://dev.azure.com/acme/proj/_git/app
  : > "$LIN_FORGE_LOG"; : > "$LIN_GH_LOG"
  out=$(AZDO_PAT="azdo_pair_pat" LIN_AZ_VIS=public lin_forge_write "$payload"); rc=$?
  [ "$rc" = 3 ] && ! grep -q '"method": "POST"' "$LIN_FORGE_LOG" && [ ! -s "$LIN_GH_LOG" ] \
    || fail "Azure public paired repo did not block email or called gh: rc=$rc out=$out log=$(cat "$LIN_FORGE_LOG")"
  out=$(AZDO_PAT="azdo_pair_pat" LIN_AZ_VIS=private lin_forge_write "$payload"); rc=$?
  [ "$rc" = 0 ] && jq -e '.number == 21' <<<"$out" >/dev/null \
    && grep -q '"auth": "Basic ' "$LIN_FORGE_LOG" && [ ! -s "$LIN_GH_LOG" ] \
    || fail "Azure private paired repo failed: rc=$rc out=$out log=$(cat "$LIN_FORGE_LOG")"
}

lin_pair_eng() { # <la_eng args...>
  ( PATH="$LIN_BIN:$PATH" HOME="$LIN_HOME" XDG_CONFIG_HOME="$LIN_XDG" \
    LINEAR_API_KEY="lin_api_pr_1" LIN_FORGE_LOG="$LIN_FORGE_LOG" LIN_GH_LOG="$LIN_GH_LOG" \
    la_eng "$@" ) 2>&1
}

# A push to another repository on the same host must close only the tracker issue.
t_splitrepoclose() {
  local LIN_BIN LIN_FORGE_LOG LIN_GH_LOG LIN_HOME=$T/$CASE/home LIN_XDG=$T/$CASE/xdg out
  setup '[]'
  lin_install_pairing_wrappers
  tune '.tracker = {type:"github",repo:"issues/board"}'
  git -C "$R" remote set-url origin https://github.com/code/app.git
  out=$(LIN_GH_ALLOW=1 lin_pair_eng eval 'closetrailer 42 && pushclosed "c42 42 abc123"') || fail "split push failed: $out"
  [[ $out == 'Issue #42' ]] && grep -q '^issue close 42 --repo issues/board ' "$LIN_GH_LOG" \
    || fail "wrong repository for issue 42: $out $(cat "$LIN_GH_LOG")"
  git -C "$R" remote set-url origin https://github.com/issues/board.git
  out=$(lin_pair_eng closetrailer 42) && [ "$out" = 'Closes #42' ] || fail "same repository lost auto-close: $out"
  # An SSH alias cannot prove a match, but must not block the commit or explicit tracker closure.
  git -C "$R" remote set-url origin git@github-work:issues/board.git
  out=$(LIN_GH_ALLOW=1 lin_pair_eng eval 'closetrailer 43 "#43" && pushclosed "c43 43 abc123"') || fail "alias blocked push: $out"
  [[ $out == 'Issue #43' ]] && grep -q '^issue close 43 --repo issues/board ' "$LIN_GH_LOG" \
    || fail "alias lost explicit closure: $out $(cat "$LIN_GH_LOG")"
  # A local bare remote cannot prove a match either.
  git -C "$R" remote set-url origin "$T/$CASE/app.git"
  out=$(LIN_GH_ALLOW=1 lin_pair_eng eval 'closetrailer 44 "#44" && pushclosed "c44 44 abc123"') || fail "local remote blocked push: $out"
  [[ $out == 'Issue #44' ]] && grep -q '^issue close 44 --repo issues/board ' "$LIN_GH_LOG" \
    || fail "local remote lost explicit closure: $out $(cat "$LIN_GH_LOG")"
}

# A non-Linear tracker used to bypass the remote driver and landpr required a Linear team for numeric issues.
t_mixedtrackerlandpr() {
  local LIN_BIN LIN_FORGE_LOG LIN_GH_LOG LIN_HOME=$T/$CASE/home LIN_XDG=$T/$CASE/xdg issues number sha out
  setup '[]'
  lin_install_pairing_wrappers
  tune '.tracker = {type:"gitlab",host:"gitlab.example.com",repo:"group/sub/app",useWorkItems:false}'
  git -C "$R" remote set-url origin https://github.com/acme/widget.git
  issues=$(GITLAB_TOKEN=gl-test lin_pair_eng tracker_call list_issues) || fail "GitLab issue read failed: $issues"
  number=$(jq -er '.[0].number' <<<"$issues") || fail "missing GitLab issue: $issues"
  # Neither an explicit #42 key in the commit nor a numeric PR entry may close GitHub issue 42.
  out=$(GITLAB_TOKEN=gl-test LIN_GH_ALLOW=1 lin_pair_eng cardsubject c42 "$(jq -c '.[0]' <<<"$issues")") || fail "commit failed: $out"
  [[ $out == *$'\nIssue #42\n'* && $out != *'Closes #42'* ]] || fail "unsafe mixed commit: $out"
  la_land "$number"
  sha=$(git -C "$R" rev-parse HEAD)
  out=$(GITLAB_TOKEN=gl-test LIN_GH_ALLOW=1 LIN_GH_BODY="$T/$CASE/body" lin_pair_eng eval \
    'prfetch() { git rev-parse refs/heads/main; }; landpr "c42 42 '"$sha"'"') || fail "mixed landing failed: $out"
  [ "$out" = 17 ] && grep -q '/projects/group%2Fsub%2Fapp/issues"' "$LIN_FORGE_LOG" \
    && grep -q '^pr create --repo acme/widget ' "$LIN_GH_LOG" && grep -q '^## #42 T42$' "$T/$CASE/body" \
    && grep -q '^Issue #42$' "$T/$CASE/body" && ! grep -q 'Closes #42' "$T/$CASE/body" \
    || fail "GitLab issue did not reach GitHub landing PR: $out $(cat "$LIN_GH_LOG")"
}

# Bug caught: push.sh landAs="pr" functions called gh directly instead of the paired Forge driver for Linear,
# wrote Closes #N instead of Closes ENG-N, skipped close on forge-UI merge, or left relatmerge on gh.
t_linearlandasprandnone() {
  # shellcheck disable=SC2034 # set by lin_mock_start and read by lin_mock_stop
  local LIN_DIR LIN_HOME LIN_XDG LIN_REPO LIN_STATE LIN_CARDS LIN_PORT_FILE LIN_LOG LIN_PID='' LIN_PORT LIN_URL
  local LIN_BIN LIN_FORGE_LOG LIN_GH_LOG out rc sha sha43 pt gh_body
  setup '[]'
  lin_start_mock
  lin_install_pairing_wrappers
  trap 'lin_mock_stop' RETURN

  out=$(cd "$R" && HOME="$LIN_HOME" XDG_CONFIG_HOME="$LIN_XDG" \
    bash "$SRC/conveyor.sh" tracker auth set lin-env --type linear --method env --env-var LINEAR_API_KEY --host "$LIN_URL" 2>&1); rc=$?
  [ "$rc" = 0 ] || fail "auth set env failed: rc=$rc out=$out"

  # 1) GitLab paired landAs=pr lifecycle through real push.sh (landpr -> pr_create/pr_edit, prclosed/mergeone -> close_issue, relatmerge -> pr_view, zero gh calls).
  tune --arg u "$LIN_URL" '.remote = "origin" | .push.landAs = "pr" | .tracker = {type:"linear",host:$u,team:"ENG",forge:"auto",authRef:"lin-env"}'
  git -C "$R" remote set-url origin https://gitlab.example.com/group/sub/app.git
  la_land 42
  sha=$(git -C "$R" rev-parse HEAD)
  : > "$LIN_FORGE_LOG"; : > "$LIN_GH_LOG"; : > "$LIN_LOG"
  out=$(GITLAB_TOKEN="glpat_pr_tok" LIN_GL_VIS=internal lin_pair_eng eval 'prfetch() { git rev-parse refs/heads/main; }; landpr "c42 42 '"$sha"'"'); rc=$?
  [ "$rc" = 0 ] && [ "$out" = 11 ] && [ ! -s "$LIN_GH_LOG" ] \
    && jq -se 'any(.[]; .method == "POST" and (.path | endswith("/merge_requests")) and (.body.description | contains("## ENG-42 T42") and contains("Closes ENG-42") and (contains("Closes #42") | not) and (contains("## #42 ") | not)))' "$LIN_FORGE_LOG" >/dev/null \
    || fail "landpr() with Linear+GitLab failed, used #42, or called gh: rc=$rc out=$out forge=$(cat "$LIN_FORGE_LOG") gh=$(cat "$LIN_GH_LOG")"
  # prtext() preserves ENG-42 key when redacting a flagged heading line.
  pt=$(GITLAB_TOKEN="glpat_pr_tok" LIN_GL_VIS=public lin_pair_eng prtext $'Conveyor: 1 card landed on main\nConveyor closes their issues after it merges.\n\n## ENG-42 Contact dev'"${AT}"$'corp.invalid\n') \
    || fail "prtext() with ENG-42 failed: $pt"
  [[ $pt == *'## ENG-42 (no title)'* ]] || fail "prtext() stripped ENG-42 from redacted heading: $pt"
  la_eng eval "record c42 42 pushed ok '{\"sha\":\"$sha\",\"pr\":11}'" || fail "could not seed pushed line"
  out=$(GITLAB_TOKEN="glpat_pr_tok" LIN_GL_VIS=internal \
    LIN_GL_PRS='[{"iid":11,"title":"T","state":"opened","sha":"'"$sha"'","source_branch":"conveyor/landing","target_branch":"main","source_project_id":10,"target_project_id":10,"web_url":"https://gitlab.example.com/group/sub/app/-/merge_requests/11"}]' \
    lin_pair_eng eval 'prfetch() { git rev-parse refs/heads/main; }; landpr "c42 42 '"$sha"'"'); rc=$?
  [ "$rc" = 0 ] && [ "$out" = 11 ] && [ ! -s "$LIN_GH_LOG" ] \
    && grep -q '"method": "PUT".*/merge_requests/11"' "$LIN_FORGE_LOG" \
    || fail "landpr() edit with Linear+GitLab failed: rc=$rc out=$out forge=$(cat "$LIN_FORGE_LOG")"
  # prclosed() detects a merge made in GitLab UI and closes the Linear issue (E2).
  : > "$LIN_LOG"
  out=$(GITLAB_TOKEN="glpat_pr_tok" LIN_GL_VIS=internal \
    LIN_GL_PRS='[{"iid":11,"title":"T","state":"merged","source_branch":"conveyor/landing","target_branch":"main","source_project_id":10,"target_project_id":10,"merged_at":"2026-12-20T05:00:00Z","closed_at":"2026-12-20T05:00:00Z","merge_commit_sha":"'"$sha"'"}]' \
    lin_pair_eng eval 'exec {lk}>>"$PUSHED.lock"; prclosed 11; exec {lk}>&-' ); rc=$?
  [ "$rc" = 0 ] && [ ! -s "$LIN_GH_LOG" ] \
    && la_eng eval 'jq -e '\''.number == 11 and .merged == "2026-12-20T05:00:00Z"'\'' "$LANDPR" >/dev/null' \
    && jq -se 'any(.[]; .variables.input.stateId == "st-done")' < "$LIN_LOG" >/dev/null \
    || fail "prclosed() with Linear+GitLab failed or did not close Linear issue: rc=$rc out=$out landpr=$(la_eng eval 'cat "$LANDPR" 2>/dev/null') lin=$(cat "$LIN_LOG")"
  # relatmerge() reads the merge commit through forge.pr_view on GitLab with zero gh calls (E3).
  : > "$LIN_GH_LOG"
  out=$(GITLAB_TOKEN="glpat_pr_tok" LIN_GL_VIS=internal \
    LIN_GL_PRS='[{"iid":11,"title":"T","state":"merged","source_branch":"conveyor/landing","target_branch":"main","source_project_id":10,"target_project_id":10,"merged_at":"2026-12-20T05:00:00Z","closed_at":"2026-12-20T05:00:00Z","merge_commit_sha":"'"$sha"'"}]' \
    lin_pair_eng eval 'eval "$(sed -n "/^relatmerge() {/,/^}/p" "$HERE/commands/release-prep.sh")"; relatmerge 11'); rc=$?
  [ "$rc" = 0 ] && [ "$out" = "$sha" ] && [ ! -s "$LIN_GH_LOG" ] \
    || fail "relatmerge() with Linear+GitLab failed or called gh: rc=$rc out=$out gh=$(cat "$LIN_GH_LOG")"
  # pushfill pr routes merged MR lookup through forge.pr_list with zero gh calls.
  la_land 43
  sha43=$(git -C "$R" rev-parse HEAD)
  git -C "$R" update-ref refs/remotes/origin/main "$sha43"
  : > "$LIN_FORGE_LOG"; : > "$LIN_GH_LOG"
  out=$(GITLAB_TOKEN="glpat_pr_tok" LIN_GL_VIS=internal \
    LIN_GL_PRS='[{"iid":11,"title":"T","state":"merged","source_branch":"conveyor/landing","target_branch":"main","source_project_id":10,"target_project_id":10,"merged_at":"2026-12-20T06:00:00Z","closed_at":"2026-12-20T06:00:00Z","merge_commit_sha":"'"$sha43"'"}]' \
    lin_pair_eng pushfill pr); rc=$?
  [ "$rc" = 0 ] && [ "$out" = 1 ] && [ ! -s "$LIN_GH_LOG" ] \
    && grep -q '"method": "GET".*/merge_requests"' "$LIN_FORGE_LOG" \
    && jq -se 'any(.card == "c43" and .step == "pushed" and .pr == 11)' "$ST/cards.jsonl" >/dev/null \
    || fail "pushfill pr with Linear+GitLab failed: rc=$rc out=$out forge=$(cat "$LIN_FORGE_LOG") gh=$(cat "$LIN_GH_LOG")"
  : > "$LIN_LOG"
  out=$(GITLAB_TOKEN="glpat_pr_tok" LIN_GL_VIS=internal \
    LIN_GL_PRS='[{"iid":11,"title":"T","state":"opened","sha":"'"$sha"'","source_branch":"conveyor/landing","target_branch":"main","source_project_id":10,"target_project_id":10,"web_url":"https://gitlab.example.com/group/sub/app/-/merge_requests/11"}]' \
    lin_pair_eng eval 'prmain() { :; }; mergeone button 11'); rc=$?
  [ "$rc" = 0 ] && [ ! -s "$LIN_GH_LOG" ] \
    && jq -se --arg h "$sha" 'any(.method == "PUT" and (.path | endswith("/merge_requests/11/merge")) and .body.sha == $h)' "$LIN_FORGE_LOG" >/dev/null \
    && jq -se 'any(.[]; .variables.input.stateId == "st-done")' < "$LIN_LOG" >/dev/null \
    || fail "mergeone() with Linear+GitLab failed: rc=$rc out=$out forge=$(cat "$LIN_FORGE_LOG") lin=$(cat "$LIN_LOG")"

  # 2) Azure Repos paired landpr() -> AzdoForge pr_create with zero gh calls.
  git -C "$R" remote set-url origin https://dev.azure.com/acme/proj/_git/app
  : > "$LIN_FORGE_LOG"; : > "$LIN_GH_LOG"
  out=$(AZDO_PAT="azdo_pr_pat" LIN_AZ_VIS=private lin_pair_eng eval 'prfetch() { git rev-parse refs/heads/main; }; landpr "c42 42 '"$sha"'"'); rc=$?
  [ "$rc" = 0 ] && [ "$out" = 21 ] && [ ! -s "$LIN_GH_LOG" ] \
    && grep -q '"host": "dev.azure.com".*"method": "POST"' "$LIN_FORGE_LOG" \
    || fail "landpr() with Linear+Azure failed or called gh: rc=$rc out=$out forge=$(cat "$LIN_FORGE_LOG")"

  # 3) GitHub paired landpr() -> GitHubForge pr_create via gh stub writes Closes ENG-42, never Closes #42 (E1).
  gh_body=$T/$CASE/gh.body
  git -C "$R" remote set-url origin https://github.com/acme/widget.git
  : > "$LIN_GH_LOG"; : > "$gh_body"
  out=$(LIN_GH_BODY="$gh_body" LIN_GH_ALLOW=1 LIN_GH_VIS=PRIVATE lin_pair_eng eval 'prfetch() { git rev-parse refs/heads/main; }; landpr "c42 42 '"$sha"'"'); rc=$?
  [ "$rc" = 0 ] && [ "$out" = 17 ] && grep -q '^pr create ' "$LIN_GH_LOG" \
    && grep -q '^## ENG-42 T42$' "$gh_body" && grep -q '^Closes ENG-42$' "$gh_body" \
    && ! grep -q '^Closes #42$' "$gh_body" && ! grep -q '^## #42 ' "$gh_body" \
    || fail "landpr() with Linear+GitHub failed or wrote #42: rc=$rc out=$out gh=$(cat "$LIN_GH_LOG") body=$(cat "$gh_body")"
}

# Bug caught: Linear with forge="none" and landAs="main" triggered forge/gh calls, or with landAs="pr"
# fell back to gh instead of failing closed.
t_linearforgenone() {
  # shellcheck disable=SC2034 # set by lin_mock_start and read by lin_mock_stop
  local LIN_DIR LIN_HOME LIN_XDG LIN_REPO LIN_STATE LIN_CARDS LIN_PORT_FILE LIN_LOG LIN_PID='' LIN_PORT LIN_URL
  local LIN_BIN LIN_FORGE_LOG LIN_GH_LOG out rc sha44
  setup '[]'
  lin_start_mock
  lin_install_pairing_wrappers
  trap 'lin_mock_stop' RETURN

  out=$(cd "$R" && HOME="$LIN_HOME" XDG_CONFIG_HOME="$LIN_XDG" \
    bash "$SRC/conveyor.sh" tracker auth set lin-env --type linear --method env --env-var LINEAR_API_KEY --host "$LIN_URL" 2>&1); rc=$?
  [ "$rc" = 0 ] || fail "auth set env failed: rc=$rc out=$out"

  # tracker.forge="none" with landAs="main": push directly to origin/main, close Linear issue, zero forge/gh calls.
  tune --arg u "$LIN_URL" '.remote = "origin" | .push.landAs = "main" | .tracker = {type:"linear",host:$u,team:"ENG",forge:"none",authRef:"lin-env"}'
  la_land 44
  sha44=$(git -C "$R" rev-parse HEAD)
  : > "$LIN_FORGE_LOG"; : > "$LIN_GH_LOG"; : > "$LIN_LOG"
  out=$(PATH="$LIN_BIN:$PATH" HOME="$LIN_HOME" XDG_CONFIG_HOME="$LIN_XDG" \
    LINEAR_API_KEY="lin_api_pr_1" LIN_FORGE_LOG="$LIN_FORGE_LOG" LIN_GH_LOG="$LIN_GH_LOG" \
    la_eng push c44 44 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$(git -C "$T/$CASE/origin" rev-parse main)" = "$sha44" ] \
    && [ ! -s "$LIN_FORGE_LOG" ] && [ ! -s "$LIN_GH_LOG" ] \
    && jq -se 'any(.[]; .variables.input.stateId == "st-done")' < "$LIN_LOG" >/dev/null \
    || fail "forge=none landAs=main failed or called forge/gh: rc=$rc out=$out forge=$(cat "$LIN_FORGE_LOG") gh=$(cat "$LIN_GH_LOG")"

  # tracker.forge="none" with landAs="pr" fails closed instead of falling back to gh.
  tune '.push.landAs = "pr"'
  : > "$LIN_GH_LOG"
  out=$(PATH="$LIN_BIN:$PATH" HOME="$LIN_HOME" XDG_CONFIG_HOME="$LIN_XDG" \
    LINEAR_API_KEY="lin_api_pr_1" LIN_FORGE_LOG="$LIN_FORGE_LOG" LIN_GH_LOG="$LIN_GH_LOG" \
    la_eng landingprs 2>&1); rc=$?
  [ "$rc" != 0 ] && [[ $out == *'forge is disabled'* ]] && [ ! -s "$LIN_GH_LOG" ] \
    || fail "forge=none landAs=pr did not fail closed: rc=$rc out=$out gh=$(cat "$LIN_GH_LOG")"
}

# Bug caught: `tracker test --config <file> --token-stdin --json` failed host-binding for unsaved Linear config,
# passed on a bad API key, leaked the key, or left credential/state files behind.
t_trackerlinearunsaved() {
  # shellcheck disable=SC2034 # set by lin_mock_start and read by lin_mock_stop
  local LIN_DIR LIN_HOME LIN_XDG LIN_REPO LIN_STATE LIN_CARDS LIN_PORT_FILE LIN_LOG LIN_PID='' LIN_PORT LIN_URL
  local good bad cfg fresh_xdg out rc
  good='lin_api_unsaved_good_1234'
  bad='lin_api_unsaved_bad_9999'
  LIN_EXPECT_AUTH="$good" lin_start_mock
  trap 'lin_mock_stop' RETURN
  cfg="$LIN_DIR/linear-draft.json"
  fresh_xdg="$LIN_DIR/fresh-xdg"
  mkdir -p "$fresh_xdg"
  printf '{"type":"linear","host":"%s","team":"ENG","project":"Core","forge":"none"}\n' "$LIN_URL" > "$cfg"

  out=$(cd "$LIN_REPO" && env -u CONVEYOR_MAIN -u LINEAR_API_KEY HOME="$LIN_HOME" XDG_CONFIG_HOME="$fresh_xdg" \
    bash "$SRC/conveyor.sh" tracker test --config "$cfg" --token-stdin --json <<<"$good" 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out != *"$good"* ]] \
    && jq -e '.ok == true and .type == "linear" and .authRef == null and (.checks[] | select(.name == "team") | .ok == true)' <<<"$out" >/dev/null \
    || fail "unsaved linear good token failed or leaked: rc=$rc out=$out"

  out=$(cd "$LIN_REPO" && env -u CONVEYOR_MAIN -u LINEAR_API_KEY HOME="$LIN_HOME" XDG_CONFIG_HOME="$fresh_xdg" \
    bash "$SRC/conveyor.sh" tracker test --config "$cfg" --token-stdin --json <<<"$bad" 2>&1); rc=$?
  [ "$rc" = 1 ] && [[ $out != *"$bad"* ]] \
    && jq -e '.ok == false and ([.checks[] | select(.name == "auth" and .ok == false)] | length == 1)' <<<"$out" >/dev/null \
    || fail "unsaved linear bad token did not fail auth check cleanly: rc=$rc out=$out"
  [ ! -e "$fresh_xdg/conveyor/tracker-auth.json" ] || fail "tracker test created tracker-auth.json"
  [ ! -e "$LIN_REPO/conveyor/state" ] || fail "tracker test created conveyor/state"
}

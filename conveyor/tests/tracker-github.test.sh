#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Real-caller tests for GitHub and GHES Tracker/Forge drivers, `conveyor.sh tracker capabilities|test`,
# the `conveyor/lib/tracker.sh` Bash bridge (`python3 -S -c "$PYMOD" pylib.tracker`), and GHES host
# parsing parity with `conveyor/lib/ghremote.sh`.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/doctor.sh"
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

tg_setup() {
  TG_BIN=$T/$CASE/bin
  TG_HOME=$T/$CASE/home
  TG_XDG=$T/$CASE/xdg
  TG_REPO=$T/$CASE/repo
  TG_LOG=$T/$CASE/gh.log
  mkdir -p "$TG_BIN" "$TG_HOME" "$TG_XDG" "$TG_REPO/.conveyor"
  git init -q "$TG_REPO"
  git -C "$TG_REPO" remote add origin https://github.com/Acme/Alpha.git
  # stub: records GH_HOST and argv and returns canned responses for auth token, repo view, label list, issue list, and graphql
  cat > "$TG_BIN/gh" <<'EOF'
#!/usr/bin/env bash
printf '%s\t%s\n' "${GH_HOST:-<unset>}" "$*" >> "${TG_LOG:?}"
case "$1 ${2:-}" in
  'auth token')
    [ "${TG_AUTH_FAIL:-0}" = 0 ] || { echo "no oauth token found" >&2; exit 1; }
    printf '%s\n' "${TG_TOKEN:-gho_stub_secret_4321}"
    ;;
  'repo view')
    [ "${TG_REPO_FAIL:-0}" = 0 ] || { echo "HTTP 404: Not Found" >&2; exit 1; }
    printf '{"nameWithOwner":"%s","visibility":"%s"}\n' "${TG_NWO:-Acme/Alpha}" "${TG_VIS:-PRIVATE}"
    ;;
  'label list')
    [ "${TG_LABEL_FAIL:-0}" = 0 ] || { echo "HTTP 403: Forbidden" >&2; exit 1; }
    printf '[{"name":"P1","color":"ff0000","description":"high"}]\n'
    ;;
  'issue list')
    printf '[{"number":7,"title":"Hello","body":"same","labels":[{"name":"P1"}],"milestone":null,"createdAt":"2026-12-20T00:00:00Z","stateReason":null}]\n'
    ;;
  'api -i')
    [ "${TG_RL_FAIL:-0}" = 0 ] || { echo "no oauth token found" >&2; exit 1; }
    printf 'HTTP/2.0 200 OK\r\nX-RateLimit-Remaining: 100\r\n\r\n{"data":{"rateLimit":{"remaining":100,"resetAt":"2027-01-01T00:00:00Z"}}}\n'
    ;;
  'api graphql')
    printf '{"data":{"repository":{"nameWithOwner":"%s","issues":{"nodes":[{"number":7,"body":"same","authorAssociation":"OWNER","author":{"login":"o"},"editor":{"login":"e"},"parent":null,"subIssues":{"nodes":[{"number":8,"state":"OPEN","repository":{"nameWithOwner":"%s"}}]}}],"pageInfo":{"hasNextPage":false,"endCursor":null}}}}}\n' "${TG_NWO:-Acme/Alpha}" "${TG_NWO:-Acme/Alpha}"
    ;;
  *)
    echo "unexpected gh args: $*" >&2
    exit 1
    ;;
esac
EOF
  chmod +x "$TG_BIN/gh"
}

# Bug caught: `conveyor.sh tracker capabilities --json` or `tracker test --json` failed on github.com or
# configured GHES host `git.corp.example.com`, dropped GH_HOST propagation, leaked the auth token, or accepted
# an invalid tracker.host.
t_trackergithubcli() {
  local TG_BIN TG_HOME TG_XDG TG_REPO TG_LOG out rc secret
  tg_setup
  secret='gho_never_leak_7777'

  # Default github.com (no tracker block in project.json).
  printf '{}\n' > "$TG_REPO/.conveyor/project.json"
  out=$(cd "$TG_REPO" && env -u CONVEYOR_MAIN -u GH_HOST PATH="$TG_BIN:$PATH" HOME="$TG_HOME" XDG_CONFIG_HOME="$TG_XDG" \
    TG_LOG="$TG_LOG" TG_TOKEN="$secret" bash "$SRC/conveyor.sh" tracker capabilities --json 2>&1); rc=$?
  [ "$rc" = 0 ] && jq -e '.type == "github" and (.capabilities | length == 12 and all(.[]; . == true))' <<<"$out" >/dev/null \
    || fail "capabilities github.com failed: rc=$rc out=$out"

  out=$(cd "$TG_REPO" && env -u CONVEYOR_MAIN -u GH_HOST PATH="$TG_BIN:$PATH" HOME="$TG_HOME" XDG_CONFIG_HOME="$TG_XDG" \
    TG_LOG="$TG_LOG" TG_TOKEN="$secret" bash "$SRC/conveyor.sh" tracker test --json 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out != *"$secret"* ]] \
    && jq -e '.ok == true and .type == "github" and .host == "github.com" and .visibility == "private" and ([.checks[].name] | index("auth") != null and index("repo") != null and index("labels") != null and index("visibility") != null)' <<<"$out" >/dev/null \
    || fail "tracker test github.com failed or leaked token: rc=$rc out=$out"

  # Configured GHES host `git.corp.example.com`, overriding an ambient GH_HOST.
  : > "$TG_LOG"
  git -C "$TG_REPO" remote set-url origin https://git.corp.example.com/corp/widget.git
  printf '{"tracker":{"type":"github","host":"git.corp.example.com"}}\n' > "$TG_REPO/.conveyor/project.json"
  out=$(cd "$TG_REPO" && env -u CONVEYOR_MAIN GH_HOST="wrong.example.com" PATH="$TG_BIN:$PATH" HOME="$TG_HOME" XDG_CONFIG_HOME="$TG_XDG" \
    TG_LOG="$TG_LOG" TG_TOKEN="$secret" TG_NWO="corp/widget" TG_VIS="PUBLIC" bash "$SRC/conveyor.sh" tracker capabilities --json 2>&1); rc=$?
  [ "$rc" = 0 ] && jq -e '.type == "github" and .capabilities.edit_history == true and .capabilities.subissues == true and .capabilities.forge == true' <<<"$out" >/dev/null \
    || fail "capabilities GHES failed: rc=$rc out=$out"

  out=$(cd "$TG_REPO" && env -u CONVEYOR_MAIN GH_HOST="wrong.example.com" PATH="$TG_BIN:$PATH" HOME="$TG_HOME" XDG_CONFIG_HOME="$TG_XDG" \
    TG_LOG="$TG_LOG" TG_TOKEN="$secret" TG_NWO="corp/widget" TG_VIS="PUBLIC" bash "$SRC/conveyor.sh" tracker test --json 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out != *"$secret"* ]] \
    && jq -e '.ok == true and .type == "github" and .host == "git.corp.example.com" and .repo == "corp/widget" and .visibility == "public"' <<<"$out" >/dev/null \
    || fail "tracker test GHES failed or leaked token: rc=$rc out=$out"
  [ "$(cut -f1 "$TG_LOG" | sort -u)" = 'git.corp.example.com' ] \
    || fail "expected GH_HOST=git.corp.example.com on every gh call, got: $(cat "$TG_LOG")"

  # Invalid tracker.host fails closed.
  printf '{"tracker":{"type":"github","host":"https://git.corp.example.com"}}\n' > "$TG_REPO/.conveyor/project.json"
  out=$(cd "$TG_REPO" && env -u CONVEYOR_MAIN PATH="$TG_BIN:$PATH" HOME="$TG_HOME" XDG_CONFIG_HOME="$TG_XDG" \
    TG_LOG="$TG_LOG" bash "$SRC/conveyor.sh" tracker test --json 2>&1); rc=$?
  [ "$rc" = 1 ] && [[ $out == *'invalid GitHub host'* ]] \
    || fail "invalid tracker.host was not refused: rc=$rc out=$out"

  # Bug caught: `conveyor.sh tracker test --json` ignoring pack.remote ("upstream") and probing origin fork instead.
  : > "$TG_LOG"
  git -C "$TG_REPO" remote set-url origin https://git.corp.example.com/me/fork.git
  git -C "$TG_REPO" remote add upstream https://git.corp.example.com/corp/widget.git
  printf '{"remote":"upstream","tracker":{"type":"github","host":"git.corp.example.com"}}\n' > "$TG_REPO/.conveyor/project.json"
  out=$(cd "$TG_REPO" && env -u CONVEYOR_MAIN PATH="$TG_BIN:$PATH" HOME="$TG_HOME" XDG_CONFIG_HOME="$TG_XDG" \
    TG_LOG="$TG_LOG" TG_NWO="corp/widget" TG_VIS="PRIVATE" bash "$SRC/conveyor.sh" tracker test --json 2>&1); rc=$?
  [ "$rc" = 0 ] && jq -e '.ok == true and .repo == "corp/widget"' <<<"$out" >/dev/null \
    || fail "tracker test ignored pack remote upstream: rc=$rc out=$out"
  grep -q $'git.corp.example.com\trepo view corp/widget ' "$TG_LOG" \
    || fail "expected gh repo view corp/widget (upstream), got: $(cat "$TG_LOG")"
}

# Bug caught: `conveyor/lib/tracker.sh` bridge functions failed through `python3 -S -c "$PYMOD" pylib.tracker`,
# lost GHES host/key/URL normalization, or allowed unknown `tracker_call` ops.
t_trackergithubbridge() {
  local TG_BIN TG_HOME TG_XDG TG_REPO TG_LOG out rc
  tg_setup
  git -C "$TG_REPO" remote set-url origin https://git.corp.example.com/corp/widget.git
  printf '{"tracker":{"type":"github","host":"git.corp.example.com","repo":"corp/widget"}}\n' > "$TG_REPO/.conveyor/project.json"

  out=$(cd "$TG_REPO" && env -u CONVEYOR_MAIN PATH="$TG_BIN:$PATH" HOME="$TG_HOME" XDG_CONFIG_HOME="$TG_XDG" \
    TG_LOG="$TG_LOG" TG_NWO="corp/widget" CODE="$SRC" bash -c '. "$CODE/lib/tracker.sh"; tracker_caps' 2>&1); rc=$?
  [ "$rc" = 0 ] && jq -e 'length == 12 and .subissues == true and .close_on_push == true' <<<"$out" >/dev/null \
    || fail "tracker_caps failed: rc=$rc out=$out"

  out=$(cd "$TG_REPO" && env -u CONVEYOR_MAIN PATH="$TG_BIN:$PATH" HOME="$TG_HOME" XDG_CONFIG_HOME="$TG_XDG" \
    TG_LOG="$TG_LOG" TG_NWO="corp/widget" CODE="$SRC" bash -c '. "$CODE/lib/tracker.sh"; tracker_auth_ok' 2>&1); rc=$?
  [ "$rc" = 0 ] && jq -e '.ok == true and .host == "git.corp.example.com"' <<<"$out" >/dev/null \
    || fail "tracker_auth_ok failed: rc=$rc out=$out"

  out=$(cd "$TG_REPO" && env -u CONVEYOR_MAIN PATH="$TG_BIN:$PATH" HOME="$TG_HOME" XDG_CONFIG_HOME="$TG_XDG" \
    TG_LOG="$TG_LOG" TG_NWO="corp/widget" CODE="$SRC" bash -c '. "$CODE/lib/tracker.sh"; tracker_reach' 2>&1); rc=$?
  [ "$rc" = 0 ] && jq -e '.ok == true and .host == "git.corp.example.com" and .repo == "corp/widget"' <<<"$out" >/dev/null \
    || fail "tracker_reach failed: rc=$rc out=$out"

  out=$(cd "$TG_REPO" && env -u CONVEYOR_MAIN PATH="$TG_BIN:$PATH" HOME="$TG_HOME" XDG_CONFIG_HOME="$TG_XDG" \
    TG_LOG="$TG_LOG" TG_NWO="corp/widget" CODE="$SRC" bash -c '. "$CODE/lib/tracker.sh"; tracker_openissues number,title,body,labels,milestone,createdAt,authorAssociation,stateReason' 2>&1); rc=$?
  [ "$rc" = 0 ] && jq -e 'length == 1 and .[0].key == "#7" and .[0].url == "https://git.corp.example.com/corp/widget/issues/7" and .[0].authorAssociation == "OWNER" and .[0].editor == "e" and .[0].parts[0].ref == "#8"' <<<"$out" >/dev/null \
    || fail "tracker_openissues failed: rc=$rc out=$out"

  out=$(cd "$TG_REPO" && env -u CONVEYOR_MAIN PATH="$TG_BIN:$PATH" HOME="$TG_HOME" XDG_CONFIG_HOME="$TG_XDG" \
    TG_LOG="$TG_LOG" TG_NWO="corp/widget" CODE="$SRC" bash -c '. "$CODE/lib/tracker.sh"; tracker_call issue_url "{\"number\":\"#42\"}"' 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$out" = '"https://git.corp.example.com/corp/widget/issues/42"' ] \
    || fail "tracker_call issue_url failed: rc=$rc out=$out"

  out=$(cd "$TG_REPO" && env -u CONVEYOR_MAIN PATH="$TG_BIN:$PATH" HOME="$TG_HOME" XDG_CONFIG_HOME="$TG_XDG" \
    TG_LOG="$TG_LOG" CODE="$SRC" bash -c '. "$CODE/lib/tracker.sh"; tracker_call bogus_op' 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *'unknown tracker op'* ]] \
    || fail "tracker_call did not refuse unknown op: rc=$rc out=$out"

  # Bug caught: `tracker_call rate_limit` exiting 0 with all-null fields when gh failed with empty stdout.
  out=$(cd "$TG_REPO" && env -u CONVEYOR_MAIN PATH="$TG_BIN:$PATH" HOME="$TG_HOME" XDG_CONFIG_HOME="$TG_XDG" \
    TG_LOG="$TG_LOG" TG_RL_FAIL=1 CODE="$SRC" bash -c '. "$CODE/lib/tracker.sh"; tracker_call rate_limit' 2>&1); rc=$?
  [ "$rc" = 1 ] && [[ $out == *'no oauth token found'* ]] \
    || fail "tracker_call rate_limit hid gh failure: rc=$rc out=$out"
}

# Bug caught: GHES host parsing disagreed between `conveyor/lib/ghremote.sh` and Python `pylib.forge.github.detect_repo`.
t_trackerghesparity() {
  local TG_BIN TG_HOME TG_XDG TG_REPO TG_LOG sh_out py_out
  tg_setup
  git -C "$TG_REPO" remote set-url origin https://git.corp.example.com/Corp/Widget.git
  sh_out=$(GH_HOST=git.corp.example.com bash -c '. "$1/lib/ghremote.sh"; ghparse "$2"' _ "$SRC" "https://git.corp.example.com/Corp/Widget.git") \
    || fail "ghparse failed on GHES URL"
  [ "$sh_out" = $'git.corp.example.com\tCorp/Widget' ] || fail "unexpected ghparse output: $sh_out"

  py_out=$(PYTHONPATH="$SRC" python3 -S -c 'import sys
if sys.path[:1] == [""]: del sys.path[0]
from pylib.forge.github import detect_repo
print(detect_repo(host="git.corp.example.com", repo_root=sys.argv[1]) or "")' "$TG_REPO") \
    || fail "detect_repo failed on GHES remote"
  local sh_slug=${sh_out#*$'\t'}
  [ "${py_out,,}" = "${sh_slug,,}" ] \
    || fail "ghparse/detect_repo mismatch: sh=$sh_out py=$py_out"

  if GH_HOST=other.example.com bash -c '. "$1/lib/ghremote.sh"; ghparse "$2"' _ "$SRC" "https://git.corp.example.com/Corp/Widget.git" >/dev/null 2>&1; then
    fail "ghparse accepted unconfigured GHES host"
  fi
  py_out=$(PYTHONPATH="$SRC" python3 -S -c 'import sys
if sys.path[:1] == [""]: del sys.path[0]
from pylib.forge.github import detect_repo
print(detect_repo(host="other.example.com", repo_root=sys.argv[1]) or "NONE")' "$TG_REPO") \
    || fail "detect_repo mismatched-host call errored"
  [ "$py_out" = "NONE" ] || fail "detect_repo accepted mismatched GHES host: $py_out"
}

# Write the stand-in gh stub recording GH_HOST, token var name, and argv for authRef tests.
tg_write_auth_stub() {
  # stub: records GH_HOST, GH_TOKEN, GH_ENTERPRISE_TOKEN, and argv while simulating another machine gh login.
  cat > "$TG_BIN/gh" <<'EOF'
#!/usr/bin/env bash
tok_state=none
if [ -n "${GH_TOKEN:-}" ]; then tok_state="GH_TOKEN"; elif [ -n "${GH_ENTERPRISE_TOKEN:-}" ]; then tok_state="GH_ENTERPRISE_TOKEN"; fi
printf '%s\t%s\t%s\t%s\n' "${GH_HOST:-<unset>}" "$tok_state" "${TG_ACCEPT_TOK:+checked}" "$(printf '%s' "$*" | tr '\n' ' ')" >> "${TG_LOG:?}"
if [ "${GH_TOKEN:-}" != "${TG_ACCEPT_TOK:-}" ]; then
  if [ -z "${GH_TOKEN:-}" ] && [ -z "${GH_ENTERPRISE_TOKEN:-}" ]; then
    echo "ambient-gh-login"
    exit 0
  fi
  echo "HTTP 401: Bad credentials for ${GH_TOKEN:-$GH_ENTERPRISE_TOKEN}" >&2
  exit 1
fi
case "$1 ${2:-}" in
  'api user') printf 'saved-bot\n' ;;
  'repo view') printf '{"nameWithOwner":"Acme/Alpha","visibility":"PRIVATE"}\n' ;;
  'label list') printf '[{"name":"P1","color":"ff0000","description":"high"}]\n' ;;
  'issue list') printf '[{"number":7,"title":"Hello","body":"same","labels":[{"name":"P1"}],"milestone":null,"createdAt":"2026-12-20T00:00:00Z","stateReason":null}]\n' ;;
  'issue view') printf '{"number":7,"state":"OPEN"}\n' ;;
  'pr list') printf '[{"number":12,"title":"PR","state":"OPEN"}]\n' ;;
  'api graphql') printf '{"data":{"repository":{"nameWithOwner":"Acme/Alpha","issues":{"nodes":[{"number":7,"body":"same","authorAssociation":"OWNER","author":{"login":"o"},"editor":{"login":"e"},"parent":null,"subIssues":{"nodes":[]}}],"pageInfo":{"hasNextPage":false,"endCursor":null}}}}}\n' ;;
  *) echo "unexpected gh args: $*" >&2; exit 1 ;;
esac
EOF
  chmod +x "$TG_BIN/gh"
}

# A direct gh call in triage or split-part reads would bypass the project's profile.
tg_read() { # <accepted token> <library> <function> [args...]
  (cd "$TG_REPO" && env -u CONVEYOR_MAIN -u GH_TOKEN -u GH_ENTERPRISE_TOKEN PATH="$TG_BIN:$PATH" HOME="$TG_HOME" XDG_CONFIG_HOME="$TG_XDG" \
    TG_LOG="$TG_LOG" TG_ACCEPT_TOK="$1" CODE="$SRC" bash -o pipefail -c '. "$CODE/lib/$0.sh" && "$@"' "${@:2}")
}

tg_check_state() { # <accepted token> <sign-in description>
  local out
  out=$(tg_read "$1" needsask mainstate 7 2>&1) && [ "$out" = OPEN ] || fail "triage could not read state $2"
  out=$(tg_read "$1" partwait issuesread state 30 7 2>&1) && jq -e '.["7"].state == "OPEN"' <<<"$out" >/dev/null \
    || fail "split-part read failed $2"
}

# Bug caught: GitHub tracker test, issue list, PR list, and bash gh_run used the machine gh login instead of the
# project's saved tracker.authRef token, fell back to gh login on an invalid token, or leaked the token.
t_trackergithubauthref() {
  local TG_BIN TG_HOME TG_XDG TG_REPO TG_LOG out rc saved bad
  tg_setup
  saved='ghp_saved_e2e_secret_5555'
  bad='ghp_bad_e2e_secret_6666'
  tg_write_auth_stub

  # Save valid and invalid token profiles in tracker-auth.json.
  printf '%s\n' "$saved" | env -u CONVEYOR_MAIN HOME="$TG_HOME" XDG_CONFIG_HOME="$TG_XDG" \
    bash "$SRC/conveyor.sh" tracker auth set gh-good --type github --method token --token-stdin >/dev/null \
    || fail "tracker auth set gh-good failed"
  printf '%s\n' "$bad" | env -u CONVEYOR_MAIN HOME="$TG_HOME" XDG_CONFIG_HOME="$TG_XDG" \
    bash "$SRC/conveyor.sh" tracker auth set gh-bad --type github --method token --token-stdin >/dev/null \
    || fail "tracker auth set gh-bad failed"

  # 1) Saved token: test, openissues, forge.pr_list, and bash gh_run all use GH_TOKEN and never leak it.
  printf '{"tracker":{"type":"github","repo":"Acme/Alpha","authRef":"gh-good"}}\n' > "$TG_REPO/.conveyor/project.json"
  : > "$TG_LOG"
  out=$(cd "$TG_REPO" && env -u CONVEYOR_MAIN -u GH_TOKEN -u GH_ENTERPRISE_TOKEN PATH="$TG_BIN:$PATH" HOME="$TG_HOME" XDG_CONFIG_HOME="$TG_XDG" \
    TG_LOG="$TG_LOG" TG_ACCEPT_TOK="$saved" bash "$SRC/conveyor.sh" tracker test --json 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out != *"$saved"* ]] \
    && jq -e '.ok == true and (.checks[] | select(.name == "auth") | .login == "saved-bot")' <<<"$out" >/dev/null \
    || fail "tracker test with saved token failed or leaked token: rc=$rc out=$out"

  out=$(cd "$TG_REPO" && env -u CONVEYOR_MAIN -u GH_TOKEN -u GH_ENTERPRISE_TOKEN PATH="$TG_BIN:$PATH" HOME="$TG_HOME" XDG_CONFIG_HOME="$TG_XDG" \
    TG_LOG="$TG_LOG" TG_ACCEPT_TOK="$saved" CODE="$SRC" bash -c '. "$CODE/lib/tracker.sh"; tracker_openissues' 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out != *"$saved"* ]] && jq -e '.[0].key == "#7"' <<<"$out" >/dev/null \
    || fail "tracker_openissues with saved token failed: rc=$rc out=$out"

  out=$(cd "$TG_REPO" && env -u CONVEYOR_MAIN -u GH_TOKEN -u GH_ENTERPRISE_TOKEN PATH="$TG_BIN:$PATH" HOME="$TG_HOME" XDG_CONFIG_HOME="$TG_XDG" \
    TG_LOG="$TG_LOG" TG_ACCEPT_TOK="$saved" CODE="$SRC" bash -c '. "$CODE/lib/tracker.sh"; tracker_call forge.pr_list "{\"state\":\"open\"}"' 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out != *"$saved"* ]] && jq -e '.[0].number == 12' <<<"$out" >/dev/null \
    || fail "tracker_call forge.pr_list with saved token failed: rc=$rc out=$out"

  # OpenCode builder precheck used the linked config folder and failed the no-follow auth check.
  mkdir "$TG_HOME/build.ochome" && ln -s "$TG_XDG/conveyor" "$TG_HOME/build.ochome/conveyor" || fail "builder config link"
  out=$(cd "$TG_REPO" && env -u CONVEYOR_MAIN -u GH_TOKEN -u GH_ENTERPRISE_TOKEN PATH="$TG_BIN:$PATH" HOME="$TG_HOME" \
    CLAUDE_PROJECT_DIR="$TG_HOME/build" XDG_CONFIG_HOME="$TG_HOME/build.ochome" CONVEYOR_OC_CONFIG_HOME="$TG_XDG" \
    TG_LOG="$TG_LOG" TG_ACCEPT_TOK="$saved" CODE="$SRC" bash -c '. "$CODE/lib/tracker.sh"; gh_run --timeout 10 issue view 7 --json number' 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out != *"$saved"* ]] && jq -e '.number == 7' <<<"$out" >/dev/null \
    || fail "gh_run with saved token failed: rc=$rc out=$out"

  # Bug caught: splithelpers.sh and ghlimit.sh called gh_run without sourcing tracker.sh, breaking standalone callers.
  out=$(cd "$TG_REPO" && env -u CONVEYOR_MAIN -u GH_TOKEN -u GH_ENTERPRISE_TOKEN PATH="$TG_BIN:$PATH" HOME="$TG_HOME" XDG_CONFIG_HOME="$TG_XDG" \
    TG_LOG="$TG_LOG" TG_ACCEPT_TOK="$saved" CODE="$SRC" bash -c '. "$CODE/lib/splithelpers.sh" && ghissues open number' 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out != *"$saved"* ]] && jq -e '.[0].number == 7' <<<"$out" >/dev/null \
    || fail "standalone splithelpers.sh ghissues with saved token failed: rc=$rc out=$out"

  out=$(cd "$TG_REPO" && env -u CONVEYOR_MAIN -u GH_TOKEN -u GH_ENTERPRISE_TOKEN PATH="$TG_BIN:$PATH" HOME="$TG_HOME" XDG_CONFIG_HOME="$TG_XDG" \
    TG_LOG="$TG_LOG" TG_ACCEPT_TOK="$saved" CODE="$SRC" bash -c '. "$CODE/lib/ghlimit.sh" && ghissue 7 fresh' 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out != *"$saved"* ]] && jq -e '.number == 7' <<<"$out" >/dev/null \
    || fail "standalone ghlimit.sh ghissue with saved token failed: rc=$rc out=$out"

  tg_check_state "$saved" "with the saved token"
  [ "$(cut -f2 "$TG_LOG" | sort -u)" = 'GH_TOKEN' ] \
    || fail "expected GH_TOKEN on every gh call for gh-good, got: $(cat "$TG_LOG")"
  ! grep -qF "$saved" "$TG_LOG" || fail "saved token appeared in gh log"

  # 1b) No authRef: standalone splithelpers.sh and ghlimit.sh still work using the ambient gh login.
  printf '{"tracker":{"type":"github","repo":"Acme/Alpha"}}\n' > "$TG_REPO/.conveyor/project.json"
  : > "$TG_LOG"
  out=$(cd "$TG_REPO" && env -u CONVEYOR_MAIN -u GH_TOKEN -u GH_ENTERPRISE_TOKEN PATH="$TG_BIN:$PATH" HOME="$TG_HOME" XDG_CONFIG_HOME="$TG_XDG" \
    TG_LOG="$TG_LOG" TG_ACCEPT_TOK="" CODE="$SRC" bash -c '. "$CODE/lib/splithelpers.sh" && ghissues open number' 2>&1); rc=$?
  [ "$rc" = 0 ] && jq -e '.[0].number == 7' <<<"$out" >/dev/null \
    || fail "standalone splithelpers.sh ghissues with no authRef failed: rc=$rc out=$out"

  out=$(cd "$TG_REPO" && env -u CONVEYOR_MAIN -u GH_TOKEN -u GH_ENTERPRISE_TOKEN PATH="$TG_BIN:$PATH" HOME="$TG_HOME" XDG_CONFIG_HOME="$TG_XDG" \
    TG_LOG="$TG_LOG" TG_ACCEPT_TOK="" CODE="$SRC" bash -c '. "$CODE/lib/ghlimit.sh" && ghissue 7 fresh' 2>&1); rc=$?
  [ "$rc" = 0 ] && jq -e '.number == 7' <<<"$out" >/dev/null \
    || fail "standalone ghlimit.sh ghissue with no authRef failed: rc=$rc out=$out"
  tg_check_state "" "without authRef"
  [ "$(cut -f2 "$TG_LOG" | sort -u)" = 'none' ] \
    || fail "expected no GH_TOKEN when authRef is unset, got: $(cat "$TG_LOG")"

  # 2) Invalid saved token: fails naming gh-bad, redacts token, and never falls back to gh login.
  printf '{"tracker":{"type":"github","repo":"Acme/Alpha","authRef":"gh-bad"}}\n' > "$TG_REPO/.conveyor/project.json"
  : > "$TG_LOG"
  out=$(cd "$TG_REPO" && env -u CONVEYOR_MAIN -u GH_TOKEN -u GH_ENTERPRISE_TOKEN PATH="$TG_BIN:$PATH" HOME="$TG_HOME" XDG_CONFIG_HOME="$TG_XDG" \
    TG_LOG="$TG_LOG" TG_ACCEPT_TOK="$saved" bash "$SRC/conveyor.sh" tracker test --json 2>&1); rc=$?
  [ "$rc" = 1 ] && [[ $out == *'gh-bad'* ]] && [[ $out != *"$bad"* ]] \
    || fail "invalid saved token test failed: rc=$rc out=$out"
  [ "$(cut -f2 "$TG_LOG" | sort -u)" = 'GH_TOKEN' ] \
    || fail "invalid saved token fell back to gh login: $(cat "$TG_LOG")"

  : > "$TG_LOG"
  out=$(cd "$TG_REPO" && env -u CONVEYOR_MAIN -u GH_TOKEN -u GH_ENTERPRISE_TOKEN PATH="$TG_BIN:$PATH" HOME="$TG_HOME" XDG_CONFIG_HOME="$TG_XDG" \
    TG_LOG="$TG_LOG" TG_ACCEPT_TOK="$saved" CODE="$SRC" bash -c '. "$CODE/lib/tracker.sh"; gh_run issue view 7 --json number' 2>&1); rc=$?
  [ "$rc" != 0 ] && [[ $out == *'gh-bad'* ]] && [[ $out != *"$bad"* ]] \
    || fail "gh_run invalid saved token failed: rc=$rc out=$out"
  [ "$(cut -f2 "$TG_LOG" | sort -u)" = 'GH_TOKEN' ] \
    || fail "gh_run invalid saved token fell back to gh login: $(cat "$TG_LOG")"

  : > "$TG_LOG"
  out=$(tg_read "$saved" needsask mainstate 7 2>&1); rc=$?
  [ "$rc" != 0 ] && [ -z "$out" ] && [ "$(cut -f2 "$TG_LOG")" = GH_TOKEN ] \
    || fail "triage must fail after one refused token without retrying as the machine login"

  : > "$TG_LOG"
  out=$(tg_read "$saved" partwait issuesread state 30 7 2>&1) && [ "$out" = '{}' ] && [ "$(cut -f2 "$TG_LOG")" = GH_TOKEN ] \
    || fail "split-part read must omit the unread issue without retrying as the machine login"
}

# Bug caught (E7, E9): bash ghok() made a live network call for authRef so a failed gh read as signed out, and
# req_need_gh_login() must skip gh auth login for token/env/missing authRef and require it only for cli or unset authRef.
t_trackergithublocalandsetup() {
  local TG_BIN TG_HOME TG_XDG TG_REPO TG_LOG out saved ref tf
  tg_setup
  saved='ghp_saved_e2e_secret_5555'
  tg_write_auth_stub
  printf '%s\n' "$saved" | env -u CONVEYOR_MAIN HOME="$TG_HOME" XDG_CONFIG_HOME="$TG_XDG" \
    bash "$SRC/conveyor.sh" tracker auth set gh-good --type github --method token --token-stdin >/dev/null \
    || fail "tracker auth set gh-good failed"
  printf '{"tracker":{"type":"github","repo":"Acme/Alpha","authRef":"gh-good"}}\n' > "$TG_REPO/.conveyor/project.json"
  : > "$TG_LOG"
  out=$(cd "$TG_REPO" && env -u CONVEYOR_MAIN -u GH_TOKEN -u GH_ENTERPRISE_TOKEN PATH="$TG_BIN:$PATH" HOME="$TG_HOME" XDG_CONFIG_HOME="$TG_XDG" \
    TG_LOG="$TG_LOG" TG_ACCEPT_TOK="down" CODE="$SRC" HERE="$SRC" bash -c '. "$CODE/lib/portable.sh"; . "$CODE/lib/tracker.sh"; . "$CODE/lib/issues.sh"; GITHUB=""; ghok; echo "ok=$? why=$GHWHY"; ghreach; echo "reach=$?"' 2>&1)
  [[ $out == *'ok=0'* && $out == *'reach=1'* ]] \
    || fail "ghok/ghreach wrong when network fails with valid saved token: $out"
  [ "$(cut -f4 "$TG_LOG")" = 'api user --jq .login' ] \
    || fail "ghok() should not call gh for saved token, got: $(cat "$TG_LOG")"

  printf '%s\n' "$saved" | env -u CONVEYOR_MAIN HOME="$TG_HOME" XDG_CONFIG_HOME="$TG_XDG" \
    bash "$SRC/conveyor.sh" tracker auth set gh-cli --type github --method cli >/dev/null \
    || fail "tracker auth set gh-cli failed"
  env -u CONVEYOR_MAIN HOME="$TG_HOME" XDG_CONFIG_HOME="$TG_XDG" \
    bash "$SRC/conveyor.sh" tracker auth set gh-env --type github --method env --env-var MY_GH_TOK >/dev/null \
    || fail "tracker auth set gh-env failed"
  for ref in gh-good gh-env gh-missing; do
    printf '{"type":"github","authRef":"%s"}\n' "$ref" > "$T/$CASE/tf-$ref.json"
    env -u PACK CONVEYOR_MAIN="$TG_REPO" CONVEYOR_TRACKER_FILE="$T/$CASE/tf-$ref.json" HOME="$TG_HOME" XDG_CONFIG_HOME="$TG_XDG" \
      bash -c '. "$1" && req_need_gh' _ "$SRC/lib/requires.sh" \
      || fail "req_need_gh should stay 0 for github authRef $ref"
    ! env -u PACK CONVEYOR_MAIN="$TG_REPO" CONVEYOR_TRACKER_FILE="$T/$CASE/tf-$ref.json" HOME="$TG_HOME" XDG_CONFIG_HOME="$TG_XDG" \
      bash -c '. "$1" && req_need_gh_login' _ "$SRC/lib/requires.sh" \
      || fail "req_need_gh_login should return 1 for github authRef $ref"
  done
  printf '{"type":"github","authRef":"gh-cli"}\n' > "$T/$CASE/tf-cli.json"
  printf '{"type":"github"}\n' > "$T/$CASE/tf-plain.json"
  printf '{}\n' > "$TG_REPO/.conveyor/project.json"
  for tf in "$T/$CASE/tf-cli.json" "$T/$CASE/tf-plain.json"; do
    env -u PACK CONVEYOR_MAIN="$TG_REPO" CONVEYOR_TRACKER_FILE="$tf" HOME="$TG_HOME" XDG_CONFIG_HOME="$TG_XDG" \
      bash -c '. "$1" && req_need_gh_login' _ "$SRC/lib/requires.sh" \
      || fail "req_need_gh_login should return 0 for $tf"
  done
  # The setup prompt is prose, so only the helper above can run in this test.
  grep -q 'req_need_gh_login' "$SRC/../commands/setup.md" \
    || fail "commands/setup.md does not gate gh auth login with req_need_gh_login"
}

# Bug caught (E6): history-scan.sh called plain gh api without the project's tracker.authRef token.
t_historyscanauthref() {
  local TG_BIN TG_HOME TG_XDG TG_REPO TG_LOG out rc saved terms
  tg_setup
  command -v gitleaks >/dev/null || return 0
  saved='ghp_hscan_secret_8888'
  printf '%s\n' "$saved" | env -u CONVEYOR_MAIN HOME="$TG_HOME" XDG_CONFIG_HOME="$TG_XDG" \
    bash "$SRC/conveyor.sh" tracker auth set gh-hs --type github --method token --token-stdin >/dev/null \
    || fail "tracker auth set gh-hs failed"
  # stub: records token env var name and returns an empty JSON array for every gh api call.
  cat > "$TG_BIN/gh" <<'EOF'
#!/usr/bin/env bash
tok=none; [ -z "${GH_TOKEN:-}" ] || tok=GH_TOKEN
printf '%s\t%s\n' "$tok" "$*" >> "${TG_LOG:?}"
[ "${GH_TOKEN:-}" = "${TG_ACCEPT_TOK:-}" ] || { echo "wrong token" >&2; exit 1; }
printf '[]\n'
EOF
  chmod +x "$TG_BIN/gh"
  printf '{"tracker":{"type":"github","repo":"Acme/Alpha","authRef":"gh-hs"}}\n' > "$TG_REPO/.conveyor/project.json"
  git -C "$TG_REPO" config user.email t@example.com
  git -C "$TG_REPO" config user.name T
  git -C "$TG_REPO" add .conveyor/project.json
  git -C "$TG_REPO" commit -qm init
  terms=$T/$CASE/terms; : > "$terms"
  : > "$TG_LOG"
  out=$(env -u CONVEYOR_MAIN -u GH_TOKEN -u GH_ENTERPRISE_TOKEN PATH="$TG_BIN:$PATH" HOME="$TG_HOME" XDG_CONFIG_HOME="$TG_XDG" \
    TG_LOG="$TG_LOG" TG_ACCEPT_TOK="$saved" bash "$SRC/tools/history-scan.sh" --terms "$terms" "$TG_REPO" 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out != *"$saved"* ]] \
    || fail "history-scan with saved token failed: rc=$rc out=$out"
  [ "$(cut -f1 "$TG_LOG" | sort -u)" = 'GH_TOKEN' ] \
    || fail "history-scan did not use GH_TOKEN on all gh api calls: $(cat "$TG_LOG")"
}

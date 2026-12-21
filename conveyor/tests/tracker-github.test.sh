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

#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Real-caller tests for the offline Local Markdown tracker driver:
# `conveyor.sh tracker capabilities|test`, `conveyor/lib/tracker.sh` bridge,
# `pushclosed()` explicit close-on-push, and `benefityes()` with edit_history=false.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/landas.sh"
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

tl_install_gh_spy() {
  TL_BIN=$T/$CASE/bin
  TL_GH_LOG=$T/$CASE/gh.log
  mkdir -p "$TL_BIN"
  # stub: records any gh call so tests prove the local tracker never invokes gh.
  cat > "$TL_BIN/gh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${TL_GH_LOG:?}"
echo "unexpected gh call: $*" >&2
exit 99
EOF
  chmod +x "$TL_BIN/gh"
}

# Bug caught: `conveyor.sh tracker capabilities|test` or `conveyor/lib/tracker.sh` failed on tracker.type='local',
# ignored storage='state' / 'repo', returned a non-null issue_url, allowed symlinked storage, or invoked gh.
t_trackerlocalcli() {
  local TL_BIN TL_GH_LOG repo xdg home outside out rc
  tl_install_gh_spy
  repo=$T/$CASE/repo
  xdg=$T/$CASE/xdg
  home=$T/$CASE/home
  outside=$T/$CASE/outside
  mkdir -p "$repo/.conveyor" "$xdg" "$home" "$outside"
  git init -q "$repo"

  # storage: state (default <main>/conveyor/state/local-issues before state dir exists).
  printf '{"tracker":{"type":"local","storage":"state","forge":"none"}}\n' > "$repo/.conveyor/project.json"
  out=$(cd "$repo" && env -u CONVEYOR_MAIN PATH="$TL_BIN:$PATH" HOME="$home" XDG_CONFIG_HOME="$xdg" \
    TL_GH_LOG="$TL_GH_LOG" bash "$SRC/conveyor.sh" tracker capabilities --json 2>&1); rc=$?
  [ "$rc" = 0 ] && jq -e '.type == "local" and .capabilities.close_on_push == false and .capabilities.edit_history == false and .capabilities.subissues == false and .capabilities.issue_url == false and .capabilities.auth_required == false and .capabilities.forge == false' <<<"$out" >/dev/null \
    || fail "capabilities local failed: rc=$rc out=$out"

  out=$(cd "$repo" && env -u CONVEYOR_MAIN PATH="$TL_BIN:$PATH" HOME="$home" XDG_CONFIG_HOME="$xdg" \
    TL_GH_LOG="$TL_GH_LOG" bash "$SRC/conveyor.sh" tracker test --json 2>&1); rc=$?
  [ "$rc" = 0 ] && jq -e '.ok == true and .type == "local" and ([.checks[].name] == ["config", "auth", "storage"])' <<<"$out" >/dev/null \
    || fail "tracker test local state failed: rc=$rc out=$out"
  [ ! -e "$repo/conveyor/state" ] || fail "tracker test unexpectedly created state directory"

  # Bridge calls create, edit, comment, label_events, search, issue_url=null, close, reopen offline.
  out=$(cd "$repo" && env -u CONVEYOR_MAIN PATH="$TL_BIN:$PATH" HOME="$home" XDG_CONFIG_HOME="$xdg" \
    TL_GH_LOG="$TL_GH_LOG" CODE="$SRC" bash -c '
      set -e
      . "$CODE/lib/tracker.sh"
      c=$(tracker_call create_issue '\''{"title":"Local task","body":"offline markdown body","labels":["P1"]}'\'')
      [ "$(jq -r .number <<<"$c")" = 1 ]
      [ "$(tracker_call issue_url '\''{"number":1}'\'')" = null ]
      tracker_call create_label '\''{"name":"awaiting-deploy","color":"00aa00"}'\'' >/dev/null
      tracker_call edit_issue '\''{"number":1,"labels":["awaiting-deploy"]}'\'' >/dev/null
      tracker_call comment_issue '\''{"number":1,"body":"first note"}'\'' >/dev/null
      tracker_openissues | jq -e "length == 1 and .[0].key == \"#1\" and .[0].url == null and .[0].authorAssociation == \"OWNER\"" >/dev/null
      tracker_call label_events '\''{"number":1}'\'' | jq -e "length == 3 and .[1].label.name == \"awaiting-deploy\" and .[2].event == \"unlabeled\"" >/dev/null
      tracker_call search_issues '\''{"query":"first note"}'\'' | jq -e "length == 1 and .[0].number == 1" >/dev/null
      tracker_call close_issue '\''{"number":1,"reason":"completed","comment":"done"}'\'' | jq -e ".state == \"CLOSED\" and .stateReason == \"COMPLETED\"" >/dev/null
      tracker_call reopen_issue '\''{"number":1}'\'' | jq -e ".state == \"OPEN\" and .stateReason == \"REOPENED\"" >/dev/null
      tracker_auth_ok | jq -e ".ok == true and .method == \"none\"" >/dev/null
      tracker_reach | jq -e ".ok == true and .visibility == \"private\"" >/dev/null
    ' 2>&1); rc=$?
  [ "$rc" = 0 ] || fail "local tracker bridge workflow failed: rc=$rc out=$out"
  [ -f "$repo/conveyor/state/local-issues/0001.md" ] || fail "expected 0001.md in state/local-issues"
  [ -f "$repo/conveyor/state/local-issues/events.jsonl" ] || fail "expected events.jsonl in state/local-issues"

  # storage: repo writes under <main>/.conveyor/issues/ and fails closed when symlinked.
  printf '{"tracker":{"type":"local","storage":"repo","forge":"none"}}\n' > "$repo/.conveyor/project.json"
  out=$(cd "$repo" && env -u CONVEYOR_MAIN PATH="$TL_BIN:$PATH" HOME="$home" XDG_CONFIG_HOME="$xdg" \
    TL_GH_LOG="$TL_GH_LOG" CODE="$SRC" bash -c '
      set -e
      . "$CODE/lib/tracker.sh"
      tracker_reach | jq -e ".ok == true and .visibility == \"public\" and .path == \".conveyor/issues\"" >/dev/null
      tracker_call create_issue '\''{"title":"Repo task","body":"tracked"}'\'' | jq -e ".number == 1" >/dev/null
    ' 2>&1); rc=$?
  [ "$rc" = 0 ] && [ -f "$repo/.conveyor/issues/0001.md" ] \
    || fail "local repo storage failed: rc=$rc out=$out"

  ln -s "$outside" "$repo/.conveyor/alt-issues"
  printf '{"tracker":{"type":"local","storage":"repo","path":".conveyor/alt-issues","forge":"none"}}\n' > "$repo/.conveyor/project.json"
  out=$(cd "$repo" && env -u CONVEYOR_MAIN PATH="$TL_BIN:$PATH" HOME="$home" XDG_CONFIG_HOME="$xdg" \
    TL_GH_LOG="$TL_GH_LOG" bash "$SRC/conveyor.sh" tracker test --json 2>&1); rc=$?
  [ "$rc" = 1 ] && [[ $out == *'symlink'* ]] \
    || fail "tracker test did not refuse symlinked repo storage: rc=$rc out=$out"
  [ ! -e "$TL_GH_LOG" ] || fail "local tracker unexpectedly called gh: $(cat "$TL_GH_LOG")"
}

# Bug caught: pushclosed() failed to close a local issue when close_on_push=false, or benefityes() called gh
# instead of reading local issue comments and label_events with edit_history=false.
t_trackerlocalintegration() {
  local TL_BIN TL_GH_LOG cid=c20261221T020000-proj-1 sha out issues
  setup '[]'
  tl_install_gh_spy
  jq '.tracker = {"type": "local", "storage": "state", "forge": "none"}' "$R/.conveyor/project.json" > "$T/$CASE/p.json" \
    && mv "$T/$CASE/p.json" "$R/.conveyor/project.json"
  sha=$(git -C "$R" rev-parse HEAD) || fail "rev-parse failed"

  # Create issue #1 with a benefit claim and approve it via owner label event.
  out=$(PATH="$TL_BIN:$PATH" TL_GH_LOG="$TL_GH_LOG" la_eng tracker_call create_issue '{"title":"Local feat","body":"Benefit: Not measured","labels":[]}' 2>&1) \
    || fail "create_issue failed: $out"
  out=$(PATH="$TL_BIN:$PATH" TL_GH_LOG="$TL_GH_LOG" la_eng tracker_call edit_issue '{"number":1,"labels":["benefit-approved"]}' 2>&1) \
    || fail "edit_issue failed: $out"

  issues=$(PATH="$TL_BIN:$PATH" TL_GH_LOG="$TL_GH_LOG" la_eng tracker_openissues 2>&1) \
    || fail "tracker_openissues failed: $issues"
  out=$(PATH="$TL_BIN:$PATH" TL_GH_LOG="$TL_GH_LOG" PACKOWNERS='["owner"]' la_eng benefityes "$issues" 2>&1) \
    || fail "benefityes failed on local tracker: $out"
  jq -e 'length == 1 and .[0].benefitYes == true' <<<"$out" >/dev/null \
    || fail "expected benefitYes=true from local label_events: $out"

  # Live feed and standalone health used to probe GitHub for local issues.
  local feed=$T/$CASE/feed
  mkdir "$feed" && touch "$feed"/{gh,ghwhy,ghreach,labelled} || fail "could not seed stale feed"
  (export PATH="$TL_BIN:$PATH" TL_GH_LOG && loop github "$feed" && loop health > "$feed/health") \
    || fail "local feed or health failed"
  # Skipping GitHub left Foreman seeing a signed-out local tracker with no read time.
  jq -e '.gh == true and .ghReached == true and .ghWhy == null and (.ghRead | length > 0)' "$feed/health" >/dev/null \
    || fail "local tracker health: $(jq '{gh,ghReached,ghWhy,ghRead}' "$feed/health")"
  jq -e 'any(.[]; .number == 1)' "$feed/issues" >/dev/null && [ ! -e "$feed/gh" ] && [ ! -e "$feed/labelled" ] \
    && [ ! -e "$feed/ghwhy" ] && [ ! -e "$feed/ghreach" ] || fail "local feed kept stale GitHub answers or lost issues"

  # pushclosed() closes issue #1 explicitly with a landed-commit comment and records `issue ok`.
  la_eng locked append "$(la_eng line "$cid" 1 landed ok '{}')" || fail "seed landed record failed"
  out=$(PATH="$TL_BIN:$PATH" TL_GH_LOG="$TL_GH_LOG" la_eng pushclosed "$cid 1 $sha" 2>&1) \
    || fail "pushclosed failed on local tracker: $out"
  jq -e 'select(.step == "issue" and .result == "ok")' "$ST/cards.jsonl" >/dev/null \
    || fail "expected issue ok record after pushclosed: $(cat "$ST/cards.jsonl")"
  out=$(PATH="$TL_BIN:$PATH" TL_GH_LOG="$TL_GH_LOG" la_eng tracker_call get_issue '{"number":1}' 2>&1) \
    || fail "get_issue after pushclosed failed: $out"
  jq -e --arg s "$sha" '.state == "CLOSED" and .stateReason == "COMPLETED" and (.closedAt | strings | length > 0) and (.comments | last | .body | contains($s))' <<<"$out" >/dev/null \
    || fail "pushclosed did not close local issue #1 with landed-commit note: $out"
  [ ! -e "$TL_GH_LOG" ] || fail "local tracker integration called gh: $(cat "$TL_GH_LOG")"
}

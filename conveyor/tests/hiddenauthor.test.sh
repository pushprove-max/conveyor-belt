#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: opt-in pre-build hidden-test author pilot (rules.hiddenauthor, lib/hiddenauthor.sh): gating on
# bug cards with Done-when criteria, candidate submission through real `conveyor.sh hidden put`, pilot yield recording
# in $ST/kept/<card>/<card>.hiddenauthor.json (including defectsCaught from hiddentest(), falsePositives from
# `hidden drop --false-positive`, and spend recorded as a `hiddenauthor` step line), and graceful continue when the
# author returns no valid candidate or fails.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Helper: bug issue JSON with optional custom body/labels/title.
ha_issue() { # <num> <title> <body> [<labels json>]
  local l=${4:-}
  [ -n "$l" ] || l='[{"name":"bug"}]'
  jq -cn --argjson n "$1" --arg t "$2" --arg b "$3" --argjson l "$l" \
    '{number: $n, title: $t, body: $b, labels: $l, milestone: null}'
}

# Helper: runs cardbuild() up to buildsession() (stubbed so no real builder session runs), printing whether
# buildsession ran and whether cardbuild returned cleanly with go=''.
ha_cardbuild() { # <issue json> <cardctl json> <author cmd>
  printf '%s' "$1" > "$T/$CASE/ha.issue"
  printf '%s' "$2" > "$T/$CASE/ha.ctl"
  printf '%s' "$3" > "$T/$CASE/ha.cmd"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'cd "$R"
    c=c7 issue=$(<"$T/$CASE/ha.issue") n=$(jq -r .number "$T/$CASE/ha.issue") wt=$FXWT
    CARDCTL=$(<"$T/$CASE/ha.ctl")
    CONVEYOR_HIDDEN_AUTHOR_CMD=$(<"$T/$CASE/ha.cmd")
    export CONVEYOR_HIDDEN_AUTHOR_CMD
    br="" mode="" sf="" sprompt="BUILDER_SECRET_PROMPT" from="" slicej="" mk="" pk="" pt="" ps="" sk="" plan=0
    depsback() { return 0; }; began() { :; }; planneed() { echo 0; }; redbrief() { :; }
    mockupshots() { :; }; willcheck() { :; }; willsplit() { wct=""; }; mutsession() { printf "%s" "$7"; }
    causekept() { :; }; checked() { return 0; }; bugfirst() { return 1; }; surveytimes() { return 0; }
    bugproofed() { return 0; }; bugstep() { :; }
    block() { printf "%s" "$4" > "$T/$CASE/block"; go=end; }
    buildsession() { echo built > "$T/$CASE/built"; echo "{}"; }
    go=end; cardbuild; echo "go=$go"'
}

# Bugs it catches: the pilot runs when rules.hiddenauthor is off or absent; runs on a non-bug card; runs on a bug card
# with no Done-when criteria; runs when hidden.json already exists; or runs on a FIXFAILS special proof card.
t_hiddenauthoroff() {
  local mark=$T/$CASE/called
  setup '[]'
  tune '.test.fileCommand = "bash"'
  fx_wt "echo six > s.txt" s.txt six
  local dw_body=$'Bug in s.txt.\n\n## Done when\n- s.txt holds seven'
  local bug_iss feat_iss nodw_iss fixf_iss
  bug_iss=$(ha_issue 7 'Fix s.txt' "$dw_body")
  feat_iss=$(ha_issue 7 'Add s.txt' "$dw_body" '[]')
  nodw_iss=$(ha_issue 7 'Fix s.txt' 'Bug in s.txt with no criteria.')
  fixf_iss=$(ha_issue 7 'Fix the failures of the test file tests/a.test.sh' "$dw_body")

  # Default control (hiddenauthor absent).
  ha_cardbuild "$bug_iss" '{"rules":{}}' "echo x > $mark; echo '{\"candidates\":[]}'"
  [ "$RC" = 0 ] && [ ! -e "$mark" ] && [ ! -e "$ST/kept/c7/c7.hiddenauthor.json" ] \
    || fail "hidden author ran when rules.hiddenauthor was absent: $(cat "$T/$CASE/run.out")"

  # Explicitly off.
  ha_cardbuild "$bug_iss" '{"rules":{"hiddenauthor":false}}' "echo x > $mark; echo '{\"candidates\":[]}'"
  [ "$RC" = 0 ] && [ ! -e "$mark" ] && [ ! -e "$ST/kept/c7/c7.hiddenauthor.json" ] \
    || fail "hidden author ran when rules.hiddenauthor was false"

  # Non-bug card with flag on.
  ha_cardbuild "$feat_iss" '{"rules":{"hiddenauthor":true}}' "echo x > $mark; echo '{\"candidates\":[]}'"
  [ "$RC" = 0 ] && [ ! -e "$mark" ] || fail "hidden author ran on a non-bug card"

  # Bug card with no Done-when items.
  ha_cardbuild "$nodw_iss" '{"rules":{"hiddenauthor":true}}' "echo x > $mark; echo '{\"candidates\":[]}'"
  [ "$RC" = 0 ] && [ ! -e "$mark" ] || fail "hidden author ran on a bug card with no Done-when criteria"

  # Special FIXFAILS proof card.
  ha_cardbuild "$fixf_iss" '{"rules":{"hiddenauthor":true}}' "echo x > $mark; echo '{\"candidates\":[]}'"
  [ "$RC" = 0 ] && [ ! -e "$mark" ] || fail "hidden author ran on a FIXFAILS proof card"

  # Existing hidden.json prevents re-authoring / overwriting owner-supplied files.
  mkdir -p "$ST/hidden/7" && echo '{"files":[]}' > "$ST/hidden/7/hidden.json"
  ha_cardbuild "$bug_iss" '{"rules":{"hiddenauthor":true}}' "echo x > $mark; echo '{\"candidates\":[]}'"
  [ "$RC" = 0 ] && [ ! -e "$mark" ] || fail "hidden author ran when hidden.json already existed"
  rm -rf "$ST/hidden/7"
}

# Bugs it catches: the author sees the builder prompt or card worktree instead of baseline main; accepted tests are not
# stored via `hidden put`; passing tests or empty-file-identical runner failures are accepted or block the build; temp
# worktrees leak; pilot metrics are missing, live under $HIDDEN where `hidden drop` deletes them, default
# falsePositives to 0, count owner-supplied hidden tests, miss defects caught on a retried card, or omit author spend
# from spent()/usdstop().
t_hiddenauthorput() {
  local seen_p=$T/$CASE/prompt seen_pwd=$T/$CASE/pwd runner=$T/$CASE/runner.sh ownerf=$T/$CASE/owner.sh
  setup '[]'
  # Custom runner: rejects .json files with exit 2 (same output for empty file), runs bash on .sh files.
  printf 'case $1 in *.json) echo "runner: $1 is unknown" >&2; exit 2 ;; esac\nexec bash "$1"\n' > "$runner"
  tune ".test.fileCommand = \"bash $runner\""
  fx_wt "echo stillsix > s.txt" s.txt six
  local iss
  iss=$(ha_issue 7 'Fix s.txt' $'s.txt must hold seven.\n\n## Done when\n- s.txt holds seven')
  # Author stub records its prompt and cwd, writes usage meta for pricing (~$1+ so spent() rounds > 0), and emits 3 candidates:
  # 1) valid failing test, 2) passing test on main, 3) unknown .json file failing identically to empty file.
  local acmd
  acmd="cat > $seen_p; pwd > $seen_pwd
echo '{\"model\":\"claude-sonnet-5-5\",\"effort\":\"medium\",\"cli\":\"claude\",\"sec\":2,\"tokens\":{\"claude\":100100,\"codex\":0},\"usage\":{\"input\":100,\"write\":0,\"write1h\":0,\"read\":0,\"output\":100000}}' > ../\$(basename \"\$PWD\").meta
jq -cn '{candidates: [
  {path: \"tests/ha_valid.test.sh\", says: \"s.txt holds seven.\", content: \"grep -qx seven s.txt\\n\"},
  {path: \"tests/ha_pass.test.sh\", says: \"Passes on main.\", content: \"exit 0\\n\"},
  {path: \"tests/ha_empty.test.json\", says: \"Runner rejects json.\", content: \"exit 1\\n\"}
]}'"
  ha_cardbuild "$iss" '{"rules":{"hiddenauthor":true}}' "$acmd"
  [ "$RC" = 0 ] && [ -e "$T/$CASE/built" ] && [ ! -e "$T/$CASE/block" ] \
    || fail "card build did not continue after hidden author rejected bad candidates: $(cat "$T/$CASE/run.out" "$T/$CASE/block" 2>&1)"
  # Author ran in detached hiddenauthor worktree, not builder worktree, and did not see builder prompt.
  [[ $(cat "$seen_pwd") == */hiddenauthor/c7.* ]] && [ "$(cat "$seen_pwd")" != "$FXWT" ] \
    || fail "hidden author did not run in its own detached baseline worktree: $(cat "$seen_pwd")"
  grep -q 's.txt holds seven' "$seen_p" && ! grep -q 'BUILDER_SECRET_PROMPT' "$seen_p" \
    || fail "hidden author prompt leaked builder text or omitted Done-when: $(cat "$seen_p")"
  # Temp worktree removed.
  [[ $(git -C "$R" worktree list) != */hiddenauthor/* ]] || fail "hidden author left its temp worktree behind: $(git -C "$R" worktree list)"
  # Only the valid candidate is stored in hidden.json.
  [ "$(jq -c '[.files[].path]' "$ST/hidden/7/hidden.json" 2>&1)" = '["tests/ha_valid.test.sh"]' ] \
    || fail "hidden.json did not keep only the valid failing candidate: $(cat "$ST/hidden/7/hidden.json" 2>&1)"
  # Pilot yield artifact lives in $ST/kept/<card>/, starts falsePositives as null, and records acceptedSha256 and costUsd.
  local af=$ST/kept/c7/c7.hiddenauthor.json
  [ ! -e "$ST/hidden/7/author" ] || fail "pilot yield artifact was still placed inside $ST/hidden/7"
  jq -e '.card == "c7" and .issue == 7 and .status == "ok"
    and .submitted == 3 and .accepted == 1 and .rejected == 2
    and .acceptedPaths == ["tests/ha_valid.test.sh"]
    and (.acceptedSha256["tests/ha_valid.test.sh"] | type == "string" and length > 0)
    and (.rejections | length) == 2
    and .defectsCaught == 0 and .caughtPaths == []
    and .falsePositives == null and .falsePositivePaths == []
    and (.costUsd | type == "number" and . > 0)' "$af" >/dev/null \
    || fail "pilot yield artifact missing expected metrics: $(cat "$af" 2>&1)"
  # Rejections explain both pass-on-main and empty-file-identical runner refusal.
  jq -e '[.rejections[].reason] | any(test("passes on")) and any(test("empty file"))' "$af" >/dev/null \
    || fail "rejection reasons missing pass-on-main or empty-file detail: $(cat "$af" 2>&1)"
  # E3: `hiddenauthor` step line is in card records, so spent() and usdstop() deduct the author call's spend from cardusd.
  (cd "$R" && loop control rules cardusd=5) > "$T/$CASE/ctl.out" 2>&1 || fail "could not set cardusd=5: $(cat "$T/$CASE/ctl.out")"
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in 'cd "$R"; s=$(spent c7 7); echo "spent=$s"; SEATCARD=7 usdstop "$CARDS/c7" >/dev/null; echo "stop=$? base=$USDBASE"'
  local cost want_rem
  cost=$(jq -r '.costUsd | (. * 100 | round) / 100' "$af")
  want_rem=$(jq -rn --argjson c "$cost" '((5 - $c) * 100 | round) / 100')
  grep -qF "\"card\":$cost" "$T/$CASE/run.out" && grep -qF "\"issue\":$cost" "$T/$CASE/run.out" \
    || fail "spent() did not count hidden-test author cost ($cost): $(cat "$T/$CASE/run.out")"
  grep -qx "stop=0 base=$want_rem" "$T/$CASE/run.out" \
    || fail "usdstop() did not deduct author spend ($cost) from cardusd=5 (want base=$want_rem): $(cat "$T/$CASE/run.out")"
  # E1: owner stores a second hidden test; failing both counts only the author's file, with no double-count across runs.
  printf 'grep -qx seven s.txt\n' > "$ownerf"
  (cd "$R" && loop hidden put 7 tests/owner.test.sh "$ownerf" --says "Owner check.") > "$T/$CASE/owner.out" 2>&1 \
    || fail "owner hidden put failed: $(cat "$T/$CASE/owner.out")"
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in 'cd "$R"; hiddentest c7 7 "$FXWT" "$(jq -cn "{number:7,body:\"\"}")"; echo "rc1=$?"
    hiddentest c7 7 "$FXWT" "$(jq -cn "{number:7,body:\"\"}")"; echo "rc2=$?"'
  grep -qx 'rc1=1' "$T/$CASE/run.out" && grep -qx 'rc2=1' "$T/$CASE/run.out" \
    || fail "hiddentest did not fail on still-broken change: $(cat "$T/$CASE/run.out")"
  jq -e '.defectsCaught == 1 and .caughtPaths == ["tests/ha_valid.test.sh"]' "$af" >/dev/null \
    || fail "defectsCaught counted owner test or double-counted: $(cat "$af" 2>&1)"
  # E1 & E5: `retry 7 --fresh` moves c7's records to retried.jsonl and moves $ST/kept/c7 into $ST/kept-dropped/<time>-7/;
  # a retried card c7r failing the authored file still updates c7's moved artifact (catches silent drop after retry --fresh).
  jq '.caughtPaths = [] | .defectsCaught = 0' "$af" > "$af.tmp" && mv -f "$af.tmp" "$af"
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in 'cd "$R"; record c7 7 blocked "failed"'
  (cd "$R" && loop retry 7 --fresh) > "$T/$CASE/retry.out" 2>&1 \
    || fail "retry 7 --fresh failed: $(cat "$T/$CASE/retry.out")"
  local m af_drop=()
  for m in "$ST"/kept-dropped/*-7/c7/c7.hiddenauthor.json; do [ ! -f "$m" ] || af_drop+=("$m"); done
  [ ! -e "$af" ] && [ "${#af_drop[@]}" = 1 ] \
    || fail "retry --fresh did not move c7 artifact into kept-dropped: $(ls -la "$ST/kept/c7" "$ST/kept-dropped" 2>&1)"
  af=${af_drop[0]}
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in 'cd "$R"; hiddentest c7r 7 "$FXWT" "$(jq -cn "{number:7,body:\"\"}")"; echo "rc3=$?"'
  grep -qx 'rc3=1' "$T/$CASE/run.out" || fail "hiddentest on retried card failed unexpectedly: $(cat "$T/$CASE/run.out")"
  jq -e '.defectsCaught == 1 and .caughtPaths == ["tests/ha_valid.test.sh"]' "$af" >/dev/null \
    || fail "defectsCaught did not update c7 artifact in kept-dropped from retried card c7r: $(cat "$af" 2>&1)"
  # E2, E4 & E5: `hidden drop 7 --false-positive` removes the store, keeps the moved artifact, and marks only the authored file.
  (cd "$R" && loop hidden drop 7 --false-positive) > "$T/$CASE/drop.out" 2>&1 \
    || fail "hidden drop --false-positive failed: $(cat "$T/$CASE/drop.out")"
  [ ! -e "$ST/hidden/7" ] && [ -f "$af" ] || fail "hidden drop deleted card artifact or kept store"
  jq -e '.falsePositives == 1 and .falsePositivePaths == ["tests/ha_valid.test.sh"]' "$af" >/dev/null \
    || fail "falsePositives did not record only authored file on --false-positive drop after retry --fresh: $(cat "$af" 2>&1)"
  # E5: when a recorded author artifact is missing from both kept and kept-dropped, hiddenauthormark warns without failing.
  rm -f "$af"
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in 'cd "$R"; hiddenauthormark 7 "[]" caught 2>"$T/$CASE/miss.err"; echo "miss_rc=$?"'
  grep -qx 'miss_rc=0' "$T/$CASE/run.out" && grep -q 'not found in' "$T/$CASE/miss.err" \
    || fail "missing author artifact did not warn with rc 0: $(cat "$T/$CASE/run.out" "$T/$CASE/miss.err" 2>&1)"
}

# Bugs it catches: card build blocks or leaves hidden.json behind when the author emits invalid JSON, emits an empty
# candidates list, or exits non-zero; plain `hidden drop` removes the card artifact or marks falsePositives.
t_hiddenauthornone() {
  setup '[]'
  tune '.test.fileCommand = "bash"'
  fx_wt "echo six > s.txt" s.txt six
  local iss af=$ST/kept/c7/c7.hiddenauthor.json
  iss=$(ha_issue 7 'Fix s.txt' $'s.txt must hold seven.\n\n## Done when\n- s.txt holds seven')

  # Empty candidates list.
  rm -f "$T/$CASE/built" "$T/$CASE/block"
  ha_cardbuild "$iss" '{"rules":{"hiddenauthor":true}}' 'echo "{\"candidates\":[]}"'
  [ "$RC" = 0 ] && [ -e "$T/$CASE/built" ] && [ ! -e "$ST/hidden/7/hidden.json" ] \
    && jq -e '.status == "empty" and .submitted == 0 and .accepted == 0 and .falsePositives == null' "$af" >/dev/null \
    || fail "empty candidates did not continue gracefully (RC=$RC, built=$([ -e "$T/$CASE/built" ] && echo y || echo n)): $(cat "$T/$CASE/run.out" "$af" 2>&1)"

  # Invalid JSON shape (candidate missing content string).
  rm -f "$T/$CASE/built" "$T/$CASE/block"
  ha_cardbuild "$iss" '{"rules":{"hiddenauthor":true}}' 'echo "{\"candidates\":[{\"path\":\"tests/x.test.sh\",\"says\":\"Check.\"}]}"'
  [ "$RC" = 0 ] && [ -e "$T/$CASE/built" ] && [ ! -e "$ST/hidden/7/hidden.json" ] \
    && jq -e '.status == "invalid" and (.reason | test("candidate 1")) and .accepted == 0 and .falsePositives == null' "$af" >/dev/null \
    || fail "invalid JSON did not continue gracefully or name candidate 1: $(cat "$T/$CASE/run.out" "$af" 2>&1)"

  # Non-zero exit from author command.
  rm -f "$T/$CASE/built" "$T/$CASE/block"
  ha_cardbuild "$iss" '{"rules":{"hiddenauthor":true}}' 'echo "boom" >&2; exit 1'
  [ "$RC" = 0 ] && [ -e "$T/$CASE/built" ] && [ ! -e "$ST/hidden/7/hidden.json" ] \
    && jq -e '.status == "failed" and .accepted == 0 and .falsePositives == null' "$af" >/dev/null \
    || fail "failed author call did not continue gracefully: $(cat "$T/$CASE/run.out" "$af" 2>&1)"

  # Plain `hidden drop` keeps the card artifact and leaves falsePositives as null.
  mkdir -p "$ST/hidden/7" && echo '{"files":[]}' > "$ST/hidden/7/hidden.json"
  (cd "$R" && loop hidden drop 7) > "$T/$CASE/drop.out" 2>&1 || fail "plain hidden drop failed: $(cat "$T/$CASE/drop.out")"
  [ ! -e "$ST/hidden/7" ] && [ -f "$af" ] && jq -e '.falsePositives == null' "$af" >/dev/null \
    || fail "plain hidden drop removed artifact or set falsePositives: $(cat "$af" 2>&1)"
}

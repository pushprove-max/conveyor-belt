#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Split judge answers and checks on later cards of the same issue.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/slices.sh"

# A folder caused a second call even when its name was only a prefix of another folder.
t_splitfolder() {
  local CONVEYOR_SPLIT_CMD
  slices shadow "$(jq -c '.slices[0].files = ["src/"] | .slices[1].files = ["src2/test.sh"]' <<<"$SPLIT2")" "[$(big 7)]"
  fx_in 'splitcheck c1-7 7'
  [ "$RC" = 0 ] && [ "$(judged)" = 1 ] &&
    st 'select(.step == "split")' | jq -e '.split.verdict == "split"' >/dev/null ||
    fail "expected one call for separate folders: $(st 'select(.step == "split")')"
}

# A folder must not hide a shared file on either side of a dependency.
t_splitfolderoverlap() {
  local CONVEYOR_SPLIT_CMD
  splitseq shadow "$(jq -c '.slices[0].files = ["src/"]' <<<"$SPLIT2")" "$(jq -c '.slices[1].files = ["src/"]' <<<"$SPLIT2")"
  fx_in 'splitcheck c1-7 7'
  [ "$RC" = 0 ] && [ "$(judged)" = 2 ] &&
    st 'select(.step == "split")' | jq -e '.split.verdict == "invalid" and
      ([.split.first.why, .split.why] | all(contains("with slice 1")))' >/dev/null ||
    fail "missed a folder shared with a dependency: $(st 'select(.step == "split")')"
}

# The judge has no tools, and got the rule on core paths without the list of them: it could not tell that
# conveyor/lib/session.sh is core and the Board file beside it is not. The pack has no Spine, as the rule needs none.
t_splitcorepaths() {
  local CONVEYOR_SPLIT_CMD want
  slices shadow "$SPLIT2" "[$(big 7 | jq -c '.body |= sub("src/app.sh"; "`conveyor/lib/session.sh` and `.claude/dashboard/parts/heals-sheet.js`")')]"
  mkdir -p "$R/rules" && printf '# State\n\nCore: yes\n' > "$R/rules/state.md" && printf '# Board\n' > "$R/rules/board.md" || fail "area rule files"
  mkdir -p "$R/conveyor/lib" "$R/.claude/dashboard/parts" && echo 'engine text' > "$R/conveyor/lib/session.sh" &&
    echo 'board text' > "$R/.claude/dashboard/parts/heals-sheet.js" &&
    git -C "$R" add -f conveyor/lib .claude/dashboard && git -C "$R" commit -qm named || fail "the files the issue names"
  tune '.pipelineFiles = ["conveyor/lib/"] | .areas = {"lib/state/*": "rules/state.md", ".claude/dashboard/*": "rules/board.md"}'
  fx_in 'splitcheck c1-7 7'
  want=$'The core paths of this project, each with what makes it core:\nconveyor/lib/  pipelineFiles\nlib/state/*  rules/state.md\n\n# The issue: #7 '
  [ "$RC" = 0 ] && [ "$(judged)" = 1 ] && [[ $(<"$STUB/prompt") == *'- Tests a change needs: '*"$want"*'board text'*'engine text'* ]] ||
    fail "the judge's prompt does not list just the core paths after the rule: $(head -c 6000 "$STUB/prompt")"
}

# A failed call counted as a completed check and suppressed the next card's call.
splitafterfailure() {
  local CONVEYOR_SPLIT_CMD
  slices shadow "$SPLIT2" "[$(big 7)]"
  if [ "$1" = forced ]; then
    tune '.split.doneWhen = 4'
    jq -cn '1,2 | {card: "cb\(.)-7", issue: 7, step: "blocked", time: "2026-01-01T00:00:0\(.)Z",
      result: "blocked", reason: "build failed", tokens: {claude: 0, codex: 0}, sha: ""}' >> "$ST/retried.jsonl" || fail "blocked cards"
  fi
  CONVEYOR_SPLIT_CMD+='; [ "$(wc -l < "$STUB/judged")" -gt 1 ]'
  fx_in 'splitcheck c1-7 7 && splitcheck c2-7 7 && splitcheck c3-7 7'
  [ "$RC" = 0 ] && [ "$(judged)" = 2 ] &&
    [ "$(st 'select(.step == "split") | [.card, .split.verdict] | join(" ")')" = $'c1-7 failed\nc2-7 split' ] ||
    fail "$1 check should retry only the failed call on the next card: $(st 'select(.step == "split")')"
}

t_splitfailedhash() { splitafterfailure ordinary; }
t_splitfailedforcedhash() { splitafterfailure forced; }

# Bug caught: splitcheck threw away a split whose slice had "covers": [] instead of asking the judge once more with the
# reason and first answer, so a fixable invalid answer built the whole issue as one card.
t_splitretryok() {
  local bad='{"verdict":"split","why":"prep slice","slices":[{"title":"prep","doneWhen":["prep done"],"covers":[]},{"title":"rest","doneWhen":["rest done"],"covers":[1,2,3],"dependsOn":[1]}]}'
  local why='a slice covers none of the Done-when items of the issue'
  local ask='Answer again with one JSON object. Correct that fault and keep what was right. A slice that covers no Done-when item of the issue is not allowed: put its work in the slice that needs it.'
  splitseq on "$bad" "$SPLIT2"
  fx_in 'read -r c _ < <(locked pick "" "" "$(cat "$STUB/issues.json")") && splitcheck "$c" 7'
  [ "$RC" = 1 ] && [ "$(judged)" = 2 ] \
    || fail "splitcheck did not retry invalid split and file slices (exit $RC, judged $(judged)): $(cat "$T/$CASE/run.out")"
  [ "$(jq -s length "$STUB/filed" 2>/dev/null)" = 2 ] \
    || fail "expected 2 filed slices after valid second answer: $(cat "$STUB/filed" 2>&1)"
  [[ $(<"$STUB/p2") == "$(<"$STUB/p1")"$'\n\n# Your last answer broke a rule\n'"$why"$'\n\n'"$bad"$'\n\n'"$ask" ]] \
    || fail "second prompt did not carry first prompt, heading, reason, first answer and guidance: $(<"$STUB/p2")"
  st 'select(.step == "split")' | jq -e --arg w "$why" --arg a "$bad" \
    '.result == "split" and .split.verdict == "split" and .split.first == {why: $w, answer: $a}' >/dev/null \
    || fail "split line missing valid verdict or first field: $(st 'select(.step == "split")')"
}

# A suite check used to mask a one-item slice that waits to edit the same file.
t_splitsamefile() {
  local bad
  bad=$(jq -c '.slices[1].files += .slices[0].files | .slices[1].doneWhen += ["`scripts/ci/local-checks.sh --full` passes"]' <<<"$SPLIT2")
  splitseq on "$bad" "$bad"
  fx_in 'splitcheck c1-7 7'
  [ "$RC" = 0 ] && [ "$(judged)" = 2 ] && [ ! -s "$STUB/filed" ] &&
    [[ $(<"$STUB/p1") == *"single file, 150 changed lines or fewer"*"Return keep"*"same files"* ]] &&
    st 'select(.step == "split")' | jq -e '.result == "kept" and .split.verdict == "invalid" and
      .split.first.why == .split.why and (.split.why | contains("one Done-when item and changes src/app.sh with slice 1"))' >/dev/null ||
    fail "splitcheck did not warn, retry once and keep the shared file together: $(st 'select(.step == "split")')"
}

# Bug caught: a non-JSON answer in shadow mode was not retried once, and a long first answer was not cut at 6,000 chars
# in the second prompt or 2,000 chars in split.first.answer.
t_splitretryshadow() {
  local raw; raw=$(printf 'x%.0s' {1..6100})
  splitseq shadow "$raw" "$SPLIT2"
  fx_in 'read -r c _ < <(locked pick "" "" "$(cat "$STUB/issues.json")") && splitcheck "$c" 7'
  [ "$RC" = 0 ] && [ "$(judged)" = 2 ] && [ ! -s "$STUB/filed" ] \
    || fail "shadow splitcheck did not retry non-JSON answer without filing (exit $RC, judged $(judged)): $(cat "$T/$CASE/run.out")"
  [[ $(<"$STUB/p2") == *"${raw:0:6000}"* ]] && [[ $(<"$STUB/p2") != *"${raw:0:6001}"* ]] \
    || fail "second prompt did not cut first answer at 6,000 characters"
  st 'select(.step == "split")' | jq -e --arg a "${raw:0:2000}" \
    '.result == "split" and .split.mode == "shadow" and .split.verdict == "split" and .split.first.why == "the answer held no JSON object" and .split.first.answer == $a' >/dev/null \
    || fail "shadow split line did not record second verdict and truncated first answer: $(st 'select(.step == "split")')"
}

# Bug caught: when both answers are invalid, splitcheck must ask at most twice, keep the issue whole, and record the
# second reason plus the first reason and answer in split.first.
t_splitretrybothbad() {
  local b1='{"verdict":"split","why":"one","slices":[{"title":"a","doneWhen":["x"],"covers":[]},{"title":"b","doneWhen":["y"],"covers":[1,2,3]}]}'
  local b2='{"verdict":"split","why":"two","slices":[{"title":"only","doneWhen":["x"],"covers":[1,2,3]}]}'
  splitseq on "$b1" "$b2"
  fx_in 'read -r c _ < <(locked pick "" "" "$(cat "$STUB/issues.json")") && splitcheck "$c" 7'
  [ "$RC" = 0 ] && [ "$(judged)" = 2 ] && [ ! -s "$STUB/filed" ] \
    || fail "both-invalid splitcheck did not stop at 2 calls and keep whole (exit $RC, judged $(judged)): $(cat "$T/$CASE/run.out")"
  st 'select(.step == "split")' | jq -e --arg b1 "$b1" --arg b2 "$b2" \
    '.result == "kept" and .split.verdict == "invalid" and .split.why == "1 slices, not 2 to 6" and .split.answer == $b2 and .split.first == {why: "a slice covers none of the Done-when items of the issue", answer: $b1}' >/dev/null \
    || fail "both-invalid split line mismatch: $(st 'select(.step == "split")')"
}

# Bug caught: a keep verdict must not trigger a second judge call or add a first field.
t_splitretrykeep() {
  splitseq on '{"verdict":"keep","why":"coherent"}' "$SPLIT2"
  fx_in 'read -r c _ < <(locked pick "" "" "$(cat "$STUB/issues.json")") && splitcheck "$c" 7'
  [ "$RC" = 0 ] && [ "$(judged)" = 1 ] \
    || fail "keep verdict asked judge $(judged) times (exit $RC): $(cat "$T/$CASE/run.out")"
  st 'select(.step == "split")' | jq -e '.split.verdict == "keep" and (.split | has("first") | not)' >/dev/null \
    || fail "keep split line should not have first: $(st 'select(.step == "split")')"
}

# Bug caught: a failed judge call must not trigger a second judge call or add a first field.
t_splitretryfail() {
  slices on "$SPLIT2" "[$(big 7)]"
  export CONVEYOR_SPLIT_CMD='echo x >> "$STUB/judged"; exit 1'
  fx_in 'read -r c _ < <(locked pick "" "" "$(cat "$STUB/issues.json")") && splitcheck "$c" 7'
  [ "$RC" = 0 ] && [ "$(judged)" = 1 ] \
    || fail "failed judge call asked judge $(judged) times (exit $RC): $(cat "$T/$CASE/run.out")"
  st 'select(.step == "split")' | jq -e '.split.verdict == "failed" and (.split | has("first") | not)' >/dev/null \
    || fail "failed split line should not have first: $(st 'select(.step == "split")')"
}

# A retried split dropped the first call's safety checks and their tokens.
t_splitretrychecks() {
  slices shadow "$SPLIT2" "[$(big 7)]"
  fx_in 'splitcall() {
    local checks=2
    if [ -n "$use" ]; then checks=1; ans=$(cat "$STUB/answer"); else ans=invalid; fi
    model=m1
    use=$(jq -cn --argjson n "$checks" "{cli: \"codex\", sec: 1, stats: {approvals: {checks: \$n,
      parts: [{model: \"codex-auto-review\", checks: \$n, usage: {input: (100 * \$n), read: 0, write: 0, output: 1}}]}}}")
  }
  read -r c _ < <(locked pick "" "" "$(cat "$STUB/issues.json")") && splitcheck "$c" 7'
  [ "$RC" = 0 ] && st 'select(.step == "split")' | jq -e '.stats.approvals | .checks == 3 and ([.parts[].usage.input] | add) == 300' >/dev/null \
    || fail "split retry lost safety checks: $(st 'select(.step == "split")')"
}

# Bug caught: a retried split call dropped the first call's sec, tokens and usage instead of summing both calls.
t_splitretrysum() {
  slices shadow "$SPLIT2" "[$(big 7)]"
  fx_in 'splitcall() {
    local n=0; [ ! -f "$STUB/calls" ] || n=$(wc -l < "$STUB/calls" | tr -d " ")
    echo x >> "$STUB/calls"
    if [ "$n" = 0 ]; then
      ans='\''{"verdict":"split","why":"bad","slices":[{"title":"p","doneWhen":["d"],"covers":[]},{"title":"q","doneWhen":["e"],"covers":[1,2,3]}]}'\''
      model=m1
      use='\''{"model":"m1","effort":"medium","sec":4,"tokens":{"claude":100,"codex":0},"usage":{"input":80,"write":10,"write1h":5,"read":20,"output":5},"cli":"claude"}'\''
    else
      ans=$(cat "$STUB/answer")
      model=m1
      use='\''{"model":"m1","effort":"medium","sec":7,"tokens":{"claude":150,"codex":0},"usage":{"input":120,"write":0,"write1h":10,"read":30,"output":20},"cli":"claude"}'\''
    fi
  }
  read -r c _ < <(locked pick "" "" "$(cat "$STUB/issues.json")") && splitcheck "$c" 7'
  [ "$RC" = 0 ] && [ "$(wc -l < "$STUB/calls" | tr -d ' ')" = 2 ] \
    || fail "sum case did not call splitcall twice (exit $RC): $(cat "$T/$CASE/run.out")"
  st 'select(.step == "split")' | jq -e \
    '.sec == 11 and .tokens == {claude: 250, codex: 0} and .usage == {input: 200, write: 10, write1h: 15, read: 50, output: 25} and .model == "m1" and .cli == "claude" and .split.first.why == "a slice covers none of the Done-when items of the issue"' >/dev/null \
    || fail "split line did not sum sec, tokens and usage across both calls: $(st 'select(.step == "split")')"
}

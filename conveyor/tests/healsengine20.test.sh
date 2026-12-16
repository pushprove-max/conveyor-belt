#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases of one self-heals batch of area:engine, each by a direct call of the function that had the fault: the
# release fix exception of the follow-up filing (followups()) and the labels of a follow-up filed as a card with no
# GitHub issue, the Test step's start line before the push checks
# (cardtest()) and the Serena line of a Claude session's prompt (serenaargs()).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# shellcheck source=conveyor/tests/helpers/serena.sh
. "$(dirname "${BASH_SOURCE[0]}")/helpers/serena.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testcards.sh" # nicards: the record of the cards with no GitHub issue

# Bug it catches: followups() read an issue as a release fix card from a `Release fix: <version>` line inside a fenced
# example of its body, so a finding on a pipeline file became a held follow-up, not a self-heals entry (PIPEHEAL); the
# body's HTML comment, which the fence reader refuses, once made it read the whole body, fence and all.
t_h20relfence() {
  setup "[$(issue 7 2026-01-01 | jq -c '.body = "Fix it. The fix card body looks like this:\n\n<!-- Example follows -->\n```\nRelease fix: 1.2.0\n```\n"')]"
  tune '.pipelineFiles = ["b.txt"]'
  printf '%s\n' '[P1] b.txt:1 the loop reads the wrong file. Proof: b.txt:1' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/r.review"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'followups c1-7 "$(jq -c ".[0]" "$STUB/issues.json")" "$STUB/r.review" && echo "pipeheal=$PIPEHEAL"'
  local w; w=$(sed -n 's/^pipeheal=//p' "$T/$CASE/run.out")
  [ "$RC" = 0 ] && [ -n "$w" ] && grep -qF "$w" "$ST/selfheals.jsonl" 2> /dev/null && [ ! -s "$STUB/filed" ] \
    || fail "followups() on an issue that quotes 'Release fix: 1.2.0' in a fence did not put its pipeline-file finding on the self-heals list (exit $RC): $(cat "$T/$CASE/run.out" "$ST/selfheals.jsonl" "$STUB/filed" 2>&1)"
}

# Self-heals entry h6ab7f127388c. Bug it catches: unfencedkind() blanked a refused `<!--` line with awk, so a multiline
# HTML comment containing `~~~` opened a fence that the example's opening `~~~` closed, leaving `Release fix: 1.2.0`
# unfenced so followups() filed a held follow-up instead of a self-heals entry.
t_h20relcommentfence() {
  setup "[$(issue 7 2026-01-01 | jq -c '.body = "<!--\n~~~\n-->\n~~~\nRelease fix: 1.2.0\n~~~"')]"
  tune '.pipelineFiles = ["b.txt"]'
  printf '%s\n' '[P1] b.txt:1 the loop reads the wrong file. Proof: b.txt:1' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/r.review"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'followups c1-7 "$(jq -c ".[0]" "$STUB/issues.json")" "$STUB/r.review" && echo "pipeheal=$PIPEHEAL"'
  local w; w=$(sed -n 's/^pipeheal=//p' "$T/$CASE/run.out")
  [ "$RC" = 0 ] && [ -n "$w" ] && grep -qF "$w" "$ST/selfheals.jsonl" 2> /dev/null && [ ! -s "$STUB/filed" ] \
    || fail "followups() on an issue with a multiline HTML comment containing ~~~ before a fenced Release fix did not list the pipeline finding on selfheals (exit $RC): $(cat "$T/$CASE/run.out" "$ST/selfheals.jsonl" "$STUB/filed" 2>&1)"
}

# Self-heals list. Bug it would catch: with rules.followupissues off, the follow-up of #7 is a card with no GitHub issue
# (fufile(), lib/fufile.sh), and no case read its labels, so a filing that dropped the parent's area label (filearea(),
# lib/areas.sh) passed: the card then sorted under no area. t_leftover (review.test.sh) reads only a GitHub issue's.
t_h20fulocalarea() {
  setup "[$(issue 7 2026-01-01 area:billing P3)]"
  loop control rules followupissues=off > /dev/null || fail "control rules did not take followupissues=off"
  echo "$NOGO3" > "$STUB/r.review"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'followups c1-7 "$(jq -c ".[0]" "$STUB/issues.json")" "$STUB/r.review"'
  [ "$RC" = 0 ] && [ ! -s "$STUB/filed" ] \
    && [ "$(jq -c '[.cards[] | .labels]' "$(nicards)" 2>&1)" = '[["conveyor-followup","bug","P0","area:billing"]]' ] \
    || fail "the follow-up card of #7 (area:billing) with followupissues off lacks its labels (exit $RC): $(cat "$(nicards)" "$T/$CASE/run.out" 2>&1)"
}

# Bug it catches: cardtest() ran the push checks (pushgate()) before the Test step's start line, so the push check's
# live record (step test) did not match the card's last line and the Board showed no slot wait or hook run. The hook
# notes the card's last line as it runs.
t_h20pushlive() {
  ckpt after_build
  local h; h=$(cd "$R" && git rev-parse --path-format=absolute --git-path hooks/pre-push) || fail "the pre-push hook's path"
  mkdir -p "${h%/*}" && printf '%s\n' '#!/usr/bin/env bash' '# CONVEYOR_PUSH_GATE' \
    "jq -c 'select(.card == \"c7\") | [.step, .of]' \"$ST/cards.jsonl\" | tail -n 1 > \"$T/$CASE/seen\"" > "$h" && chmod +x "$h" || fail "the pre-push hook"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R"; c=c7 n=7 wt=$FXWT issue="{}" sprompt="Build it." br="" parsecheck="" tmain=""
    mergeparse() { :; }; lintgate() { :; }; contractgate() { :; }; checks() { return 1; }; block() { echo "blocked: $4"; }
    go=end; cardtest; echo "go=$go"'
  [ "$(cat "$T/$CASE/seen" 2>/dev/null)" = '["start","test"]' ] \
    || fail "the push check's hook ran while the card's last line was not the Test step's start (exit $RC): $(cat "$T/$CASE/seen" "$T/$CASE/run.out" 2>&1)"
}

# Bug it catches: a Claude review or judge, whose tools hold no ToolSearch (reviewtools()) and get Serena's tools at
# once, was told to load them with a ToolSearch call; and each Serena line sent file name searches to grep, which reads
# file contents, not to Glob. A Claude build still gets the line that loads deferred tools, but not one through a proxy
# whose toolSearch is "false", which has no ToolSearch tool either.
t_h20serenasay() {
  local w=$T/$CASE/cards/c7-7 r
  serenacase '["review", "judge", "build"]' serena
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in "$SERENAWT"' && for r in review judge build; do reviewtools; serenaargs "$w" $r claude; printf "%s" "$SERENA_SAY" > "$T/$CASE/$r.say"; done
    mkdir -p "${HOST%/*}" && jq -n "{claudeProxy: {kind: \"proxy\", baseUrl: \"http://127.0.0.1:9\", toolSearch: \"false\", roles: {builder: \"proxy\"}}}" > "$HOST" \
      && serenaargs "$w" build claude && printf "%s" "$SERENA_SAY" > "$T/$CASE/nosearch.say"'
  [ "$RC" = 0 ] || fail "serenaargs failed (exit $RC): $(cat "$T/$CASE/run.out")"
  for r in review judge; do
    grep -qF 'find_symbol' "$T/$CASE/$r.say" && ! grep -qF 'ToolSearch' "$T/$CASE/$r.say" \
      || fail "a Claude $r with Serena was told to call ToolSearch, a tool it does not have, or got no Serena line: $(cat "$T/$CASE/$r.say")"
  done
  grep -qF 'ToolSearch' "$T/$CASE/build.say" || fail "a Claude build with Serena lost the line that loads its deferred tools: $(cat "$T/$CASE/build.say")"
  grep -qF 'find_symbol' "$T/$CASE/nosearch.say" && ! grep -qF 'ToolSearch' "$T/$CASE/nosearch.say" \
    || fail "a Claude build through a proxy whose toolSearch is \"false\" was told to call ToolSearch, or got no Serena line: $(cat "$T/$CASE/nosearch.say")"
  for r in review judge build; do
    grep -qF 'Glob' "$T/$CASE/$r.say" && ! grep -qiE 'grep for [^.]*file names' "$T/$CASE/$r.say" \
      || fail "the Claude $r's Serena line sends file name searches to grep, not to Glob: $(cat "$T/$CASE/$r.say")"
  done
}

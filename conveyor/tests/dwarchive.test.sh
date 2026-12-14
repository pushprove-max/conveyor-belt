#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: carry Done-when evidence across fixes and archived patches without blocking issue closure.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# A card line of #7: <card> <step> [<more fields json>].
dwline() { local x=${3:-null}; jq -cn --arg c "$1" --arg s "$2" --argjson x "$x" '{card: $c, issue: 7, step: $s, time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""} + $x'; }

# Bug caught (self-heals): card A, blocked for the owner's yes with its fix line saying D2 not met, was shut, and the
# archive run moved its lines to the archive, keeping its picked, blocked and closed lines in the ended list; retry
# moved those to the retried file. Card c7, ready to land A's kept patch with no Done-when check of its own, read A's
# lines without the archive and lost D2. Reporting D2 must not suppress GitHub's closing line.
t_dwarchiveretry() {
  ckpt ready_to_land
  local a=c20261101T000000-main-7 msg
  {
    dwline "$a" picked
    dwline "$a" fix '{"doneWhen": {"items": 2, "met": 1, "failed": []}, "doneWhenItems": [{"n": 1, "text": "first", "said": "D1 met: done"}, {"n": 2, "text": "second", "said": "D2 not met: left for later"}]}'
    dwline "$a" blocked '{"result": "fail", "reason": "waits for the owner'"'"'s yes"}'
    dwline "$a" closed '{"reason": "shut by the owner"}'
  } > "$STUB/a.lines"
  grep -E '"step":"(picked|blocked|closed)"' "$STUB/a.lines" >> "$ST/retried.jsonl"
  dwline c7 worktree '{"reason": "resumed from the kept patch of card '"$a"': the owner approved it"}' >> "$ST/cards.jsonl"
  msg=$(jq -r .msg "$FXWT.ready") && [[ $msg == *$'\nCloses #7'* ]] || fail "c7's ready message has no Closes #7 line: $msg"
  fx_in 'mkdir -p "$ARCHIVE" && gzip -c "$STUB/a.lines" > "$ARCHIVE/cards-2026-11.jsonl.gz" || exit 4; land c7 7 "$FXWT" "$(jq -r .msg "$FXWT.ready")"'
  msg=$(git -C "$R" log -1 --format=%B main)
  [ "$RC" = 0 ] && grep -qx 'Closes #7' <<<"$msg" || fail "archived D2 blocked closure of #7: $msg $(cat "$T/$CASE/run.out")"
  echo CLOSED > "$STUB/state.7"
  fx_in 'push c7 7'
  [ "$RC" = 0 ] && grep -qxF -- '- D2: second' "$STUB/comments" && ! grep -q 'stays open' "$STUB/comments" \
    && grep -qx 7 "$STUB/state-viewed" && [ "$(st 'select(.card == "c7" and .step == "issue") | .result')" = ok ] \
    || fail "push did not report archived D2 and check closure: $(cat "$STUB/comments" "$T/$CASE/run.out" 2>&1)"
}

# A fix that only reports D2 must keep D1 from build and the next fix must keep D2.
t_dwcarry() {
  ckpt ready_to_land
  {
    dwline c7 fix '{"doneWhen":{"items":2,"met":1,"failed":["D1: no `D1 met:` or `D1 not met:` line in the `## Done when` section that ends the reply"]},"doneWhenItems":[
      {"n":1,"text":"first","said":null},{"n":2,"text":"second","said":"D2 met: fixed"}]}'
    dwline c7 fix '{"doneWhen":{"items":2,"met":0,"failed":[]},"doneWhenItems":[
      {"n":1,"text":"first","said":null},{"n":2,"text":"second","said":null}]}'
    # An older record can come last when dwopen reads the retried rows.
    dwline c7 build '{"time":"2026-10-31T23:59:59Z","doneWhen":{"items":2,"met":1,"failed":[]},"doneWhenItems":[
      {"n":1,"text":"first","said":"D1 met: built"},{"n":2,"text":"second","said":"D2 not met: pending"}]}'
  } >> "$ST/cards.jsonl"
  fx_in 'dwopen c7 > "$STUB/open"'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/open")" = '[]' ] || fail "fix lost earlier checks: $(cat "$STUB/open")"
}

# Neither a retracted result nor failed evidence may survive as met when the next fix omits both.
t_dwoverride() {
  ckpt ready_to_land
  {
    dwline c7 build '{"doneWhen":{"items":3,"met":3,"failed":[]},"doneWhenItems":[
      {"n":1,"text":"first","said":"D1 met: built"},{"n":2,"text":"second","said":"D2 met: built"},{"n":3,"text":"third","said":"D3 met: built"}]}'
    dwline c7 fix '{"doneWhen":{"items":3,"met":1,"failed":["D2: met, with no evidence"]},"doneWhenItems":[
      {"n":1,"text":"first","said":"D1 not met: broken"},{"n":2,"text":"second","said":"D2 met: none"},{"n":3,"text":"third","said":"D3 met: checked"}]}'
    dwline c7 fix '{"doneWhen":{"items":3,"met":0,"failed":[]},"doneWhenItems":[
      {"n":1,"text":"first","said":null},{"n":2,"text":"second","said":null},{"n":3,"text":"third","said":null}]}'
  } >> "$ST/cards.jsonl"
  fx_in 'dwopen c7 > "$STUB/open"'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/open")" = '["D1: first","D2: second"]' ] || fail "wrong overrides: $(cat "$STUB/open")"
}

# Self-heals entry h5315ebd106e1. Bug it catches: dwopen() read every row of the retried table (`stdb ask lines
# retried`) on each landing and each hop of a kept-patch chain, under the landing lock, to keep one card's rows. It
# asks for the card's own rows (retriedcard) now, and still finds the unmet D2 of the card whose kept patch c7 carries.
t_dwopenretriedcard() {
  ckpt ready_to_land
  local a=c20261101T000000-main-7
  {
    dwline "$a" fix '{"doneWhen": {"items": 2, "met": 1, "failed": []}, "doneWhenItems": [{"n": 1, "text": "first", "said": "D1 met: done"}, {"n": 2, "text": "second", "said": "D2 not met: left for later"}]}'
    dwline c8 picked
  } >> "$ST/retried.jsonl"
  dwline c7 worktree '{"reason": "resumed from the kept patch of card '"$a"': the owner approved it"}' >> "$ST/cards.jsonl"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'eval "$(declare -f stdb | sed "1s/^stdb/stdbreal/")"; stdb() { echo "$*" >> "$STUB/asked"; stdbreal "$@"; }
    dwopen c7 > "$STUB/open"'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/open")" = '["D2: second"]' ] || fail "dwopen c7 did not name D2 of card $a from its retried rows (exit $RC): $(cat "$STUB/open" "$T/$CASE/run.out" 2>&1)"
  ! grep -qx 'ask lines retried' "$STUB/asked" || fail "dwopen c7 read the whole retried table: $(cat "$STUB/asked")"
}

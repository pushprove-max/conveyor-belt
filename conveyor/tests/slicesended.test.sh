#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the umbrella of a split whose slices are cards with no GitHub issue (umbrellas(), lib/slices.sh), when
# the split line and the slices' lines are only in the ended list and the slices' entries are gone from the record of
# the cards with no GitHub issue (tcput(), lib/testaction.sh, trims done entries).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# endedline <card> <issue> <step> [<extra json>]: one line of the ended list, as the archive run moves it there.
endedline() {
  local x='{}'; [ -z "${4:-}" ] || x=$4
  jq -cn --arg c "$1" --argjson n "$2" --arg s "$3" --argjson x "$x" --arg repo "${R##*/}" \
    '{card: $c, issue: $n, step: $s, time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", repo: $repo} + $x'
}

# Bug caught (#1913): the umbrella #7 of a split into the slice cards sA and sB stayed open for good once their entries
# were trimmed from the record (cards.json) and their lines went to the ended list: umbrellas() counted a slice card
# as landed only through its entry, while the status reader counts its own id. With sB not landed yet, #7 stays open.
# endedsplit: the open umbrella #7, its split line into sA and sB, and sA landed at main's commit, all only in the
# ended list; the record of the cards with no GitHub issue holds another card's entry only.
endedsplit() {
  setup "[$(issue 7 2026-11-01)]"; mkdir -p "$ST/archive" "$ST/testactions"; : > "$ST/cards.jsonl"
  set -- "$(git -C "$R" rev-parse HEAD)"
  jq -cn '{cards: [{file: null, title: "other", body: "Do it.", time: "2026-11-01T00:00:00Z", id: "cX", card: "cX"}]}' > "$ST/testactions/cards.json"
  { endedline c1-7 7 split '{"result": "split", "split": {"mode": "on", "verdict": "split", "cards": ["sA", "sB"], "filed": []}}'
    endedline c1-7 7 closed '{"reason": "split into sA, sB"}'
    endedline sA 0 picked; endedline sA 0 landed "$(jq -cn --arg h "$1" '{sha: $h}')"; endedline sB 0 picked; } > "$ST/archive/ended.jsonl"
}

t_slicesendedclose() {
  local h; endedsplit; h=$(git -C "$R" rev-parse HEAD)
  fx_in 'umbrellas "$(asked)"'
  [ "$RC" = 0 ] && [ ! -e "$STUB/closed" ] || fail "umbrellas() closed #7 with its slice sB not landed (exit $RC): $(cat "$STUB/closed" 2>&1) $(cat "$T/$CASE/run.out")"
  endedline sB 0 landed "$(jq -cn --arg h "$h" '{sha: $h}')" >> "$ST/archive/ended.jsonl"
  fx_in 'umbrellas "$(asked)"'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/closed" 2>/dev/null)" = 7 ] \
    || fail "umbrellas() left #7 open though its slices sA and sB landed on main, their lines only in the ended list (exit $RC): $(cat "$STUB/closed" 2>&1) $(cat "$T/$CASE/run.out")"
}

# Bug caught (review of #1913): with push off and defaultBranch at a branch without sB's landed commit, the status
# reader counts the archived sB as landed and umbrellas() left #7 open saying nothing. It must stay open, and one line
# names #7 and sB, the slice read as not landed.
t_slicesendedoffmain() {
  local b; endedsplit
  jq -c '.rules.push = false' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json"
  git -C "$R" branch old && git -C "$R" commit -q --allow-empty -m 'slice sB' && b=$(git -C "$R" rev-parse HEAD) || fail "main's commit of the slice sB"
  endedline sB 0 landed "$(jq -cn --arg h "$b" '{sha: $h}')" >> "$ST/archive/ended.jsonl"
  tune '.defaultBranch = "old"'
  fx_in 'umbrellas "$(asked)"'
  [ "$RC" = 0 ] && [ ! -e "$STUB/closed" ] || fail "umbrellas() closed #7 with sB landed at $b, off main (old) (exit $RC): $(cat "$STUB/closed" 2>&1) $(cat "$T/$CASE/run.out")"
  grep -qxF 'conveyor: #7 is not closed: each of its slices has a landed line, but the landed commit of sB is not on main (old), so it is read as not landed' "$T/$CASE/run.out" \
    || fail "umbrellas() with sB landed off main (old) did not name #7 and sB in one line: $(cat "$T/$CASE/run.out")"
}

# Bug caught: slice sA was retried and landed as cR, a later card of its entry, and an older engine trimmed sA's entry,
# so no entry linked sA to cR, and #7 stayed open for good. cR's picked line names sA as its entry: #7 is closed.
t_slicesendedretried() {
  local h; endedsplit; h=$(git -C "$R" rev-parse HEAD)
  grep -vF '"card":"sA"' "$ST/archive/ended.jsonl" > "$STUB/e.new" && mv "$STUB/e.new" "$ST/archive/ended.jsonl" || fail "sA's lines could not be taken out"
  { endedline cR 0 picked '{"entry": "sA"}'; endedline cR 0 landed "$(jq -cn --arg h "$h" '{sha: $h}')"
    endedline sB 0 landed "$(jq -cn --arg h "$h" '{sha: $h}')"; } >> "$ST/archive/ended.jsonl"
  fx_in 'umbrellas "$(asked)"'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/closed" 2>/dev/null)" = 7 ] \
    || fail "umbrellas() left #7 open though sA landed as cR (picked with entry sA) and sB landed (exit $RC): $(cat "$STUB/closed" 2>&1) $(cat "$T/$CASE/run.out")"
}

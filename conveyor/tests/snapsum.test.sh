#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: what a snapshot build keeps between two builds of the card records (its copy, the running summary of
# the rows, rowsio.keptrows() of pylib.snapshot) and the bytes of the records it asks the state database for. The
# summary called directly is in pylib/tests/test_snapshot_rowsum.py.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/snapboth.sh"

# Every case file is sourced into one shell (conveyor.test.sh), so these helpers carry the file's name: a plain name
# such as ran() would replace another file's helper of that name (rerun.test.sh has its own ran()).
snapsum_line() { printf '{"card":"%s","issue":%s,"step":"%s","time":"%s","tokens":{"claude":0,"codex":0},"result":"%s","sha":"","reason":"%s","repo":"r"}\n' "$@"; }
# The offset the summary of a records file has read to (the second of its first line's numbers past the key).
snapsum_offset() { head -n 1 "$1.rows" | cut -d' ' -f3; }
# A long history: 80 cards, 79 landed with five lines each and the last on the belt, one issue each.
snapsum_history80() {
  jq -cn 'range(1; 81) as $i | ("2026-03-01T00:00:00Z" | fromdate) + $i * 600 as $t
    | (if $i == 80 then ["picked", "worktree", "brief"] else ["picked", "worktree", "brief", "build", "landed"] end) | to_entries[]
    | {card: "c\($i)", issue: $i, step: .value, time: ($t + .key * 60 | todate), tokens: {claude: 1, codex: 0}, result: "ok", sha: "", reason: ""}
      + ({picked: {title: "card \($i)"}, landed: {sha: "abc\($i)", product: false}}[.value] // {})' > "$ST/cards.jsonl"
}

# The cases run a whole build: what a direct call to keptrows() (pylib/tests/test_snapshot_rowsum.py) cannot show is
# what a build keeps between two builds (its copy of the card records, $STATE.copy, the rows' summary, $STATE.rows, and
# the check's and other summaries of the copy) and the bytes of the records it asks the state database for. A python3
# stub runs the real one and notes the first line of each `since` answer the state database gives (state.py: from, end,
# mark and the bytes of the lines it gave) in $D/<name>.since: the answer of `stdb ask` when a program asks it, and of
# state.since(), which pylib.snapshot calls in its own process (records.ask()) and the stub wraps there. The first run
# build's pause point rows (snaphook(), pylib/snapshot/procs.py: CONVEYOR_SNAP_HOOK names the program it runs) after the
# case makes $STUB/hold waits there (snapsum_hold renames hold to held, then waits for $STUB/go) with no lock held and
# the build's link to the kept copy made: pylib.snapshot makes the rows in its own process, so no program of the rows
# runs that a stub could hold.
# snapsum_build <log name>: one build (snapfresh, helpers/snapboth.sh). snapsum_whole <log name>: a whole build of the same records, with no copy or summary of them kept.
# snapsum_kept: the summary's lines now; snapsum_rows: the rows in them.
snapsum_builds() {
  local py
  setup "[$(issue 1 2026-01-01)]"; mkdir -p "$ST"; D=$T/$CASE; snapsum_history80
  # pylib.snapshot run with its state.since() wrapped: each answer's first line noted, the answer given on unchanged.
  py='import os, runpy
from pylib import state
real = state.since
def since(*a):
    r = real(*a)
    with open(os.environ["SNAPSUM_SINCE"], "a", encoding="utf-8") as o:
        o.write(r[0] + "\n")
    return r
state.since = since
runpy.run_module("pylib.snapshot", run_name="__main__", alter_sys=True)'
  # stub: a python3 that runs the real one and logs the first line of each `since` answer (`stdb ask` writes it to its
  # -o file; pylib.snapshot gets it from state.since(), wrapped above).
  { printf '#!/usr/bin/env bash\n'
    # The build as snapfresh runs it (-S -m pylib.snapshot) and as `conveyor.sh snapshot` does (-S -c "$PYMOD" pylib.snapshot.__main__, snappy()).
    printf '[ "$1 $2 $3" != "-S -m pylib.snapshot" ] || { shift 3; SNAPSUM_SINCE=%q exec %q -S -c %q "$@"; }\n' "$STUB/since" "$(command -v python3)" "$py"
    printf '[ "$1 $2 $4" != "-S -c pylib.snapshot.__main__" ] || { shift 4; SNAPSUM_SINCE=%q exec %q -S -c %q "$@"; }\n' "$STUB/since" "$(command -v python3)" "$py"
    printf '%q "$@"; rc=$?; o=\nfor a in "$@"; do case $a in --) o= ;; since) [ -z "$o" ] || head -n 1 "$o" >> "$STUB/since" ;; esac; [ "$p" != -o ] || o=$a; p=$a; done\nexit $rc\n' \
      "$(command -v python3)"; } > "$STUB/python3" && chmod +x "$STUB/python3" || fail "the python3 stub could not be made"
  # The pause hook: at the point rows, once the case made $STUB/hold, held until $STUB/go (at most 120 s).
  { printf '#!/usr/bin/env bash\n[ "$1" = rows ] && mv %q %q 2>/dev/null || exit 0\n' "$STUB/hold" "$STUB/held"
    printf 'k=0; while [ ! -e %q ] && [ $k -lt 1200 ]; do k=$((k + 1)); sleep 0.1; done\n' "$STUB/go"; } > "$D/hold" && chmod +x "$D/hold" \
    || fail "the pause hook could not be made"
}
# Bug (#1564 review): on macOS p_path puts Homebrew's programs (python3, jq, the GNU tools) ahead of $STUB on PATH, so
# the stub never ran there and the cases saw no `since` answer. The stub is also an exported function of its name,
# which the engine's bash runs before any program on PATH.
snapsum_route() { eval "python3() { $(printf %q "$STUB/python3") \"\$@\"; }; export -f python3"; }
# pylib.snapshot called directly keeps no snapshot: it writes its line counts of the cards (SNAPCOUNTS) where
# `conveyor.sh snapshot` keeps its own build's (KEPTREAD, commands/snapshot.sh).
snapsum_build() {
  : > "$STUB/since"
  ( snapsum_route && export SNAPCOUNTS=$ST/snapshot.json.records && snapfresh > /dev/null ) \
    || fail "the $1 build exited non-zero"
  cp "$STUB/since" "$D/$1.since"
}
snapsum_whole() { rm -f "$ST/cards.jsonl.rows" "$ST/cards.jsonl.copy" "$ST/cards.jsonl.copy.at" "$ST/cards.jsonl.copy.counts" && snapsum_build "$1"; }
snapsum_kept() { tail -n +2 "$ST/cards.jsonl.rows"; }
snapsum_rows() { cut -f2 <<<"$1"; }
# The first line of a build's `since` answer as `<from> <bytes>`: the byte it read the records from, and how many.
snapsum_since() { cut -d' ' -f1,4 "$D/$1.since"; }

# Bug (#1335, #1564): a snapshot build copied the whole card records from the state database each time, checksummed
# the copy, counted each card's lines in the records, searched the copy for the older lines of each card a new line
# names, and rows.jq read all of them: its time grew with every card ever run (31,612 lines, 34 MB, and the Board
# minutes behind). The first build asks the state database for the whole records; the second, after one more line of
# c80 (three lines before it), asks from the byte the first read to and gets that line's bytes alone, and its rows'
# summary reads on to the records' end. Its rows, and the line counts of the cards (snapshot.json.records), are the ones
# a whole build makes.
# Bugs (#1564 review): the new line is a landed one, as a card's end is: the drift watch, made again when a card starts
# or ends, was given the whole copy. And `conveyor.sh history test` and `health` run between the builds, as the Board
# and the owner run them: each wrote its summary of the records over the snapshot's, which then read the whole copy.
# Run by snapboth (helpers/snapboth.sh): the build reads the records in its own process, so the case reads the offset
# each build asked for and the rows it kept, and counts no program run.
t_snapbuilds() { snapboth snapsum_buildscase; }
snapsum_buildscase() {
  local size one two nl dk ko km
  snapsum_builds; snapsum_build first; size=$(wc -c < "$ST/cards.jsonl")
  dk=$(head -n 1 "$ST/cards.jsonl.drift") || fail "the first build kept no drift watch: $(ls "$ST" | tr '\n' ' ')"
  rm -f "$ST/cards.jsonl.tests" "$ST/cards.jsonl.health"
  loop history test a.test.sh > /dev/null && loop health > /dev/null && [ -s "$ST/cards.jsonl.tests" ] && [ -s "$ST/cards.jsonl.health" ] \
    || fail "\`history test a.test.sh\` and \`health\` did not run or kept no summary of the records: $(ls "$ST" | tr '\n' ' ')"
  # Bug (self-heals list): a second build that drops the rows' summary and makes every row again from the kept copy
  # still asks the state database for the new line alone and ends with a whole build's rows. So a space goes after the
  # first { of c1's kept row, a mark no build writes: it stays only when the build keeps the rows of the cards the new
  # line does not name.
  ko=$(awk -F'\t' 'NR > 1 && index($2, "{\"card\":\"c1\"") == 1' "$ST/cards.jsonl.rows") && [ "$(grep -c . <<<"$ko")" = 1 ] \
    || fail "the first build kept not one row of c1: $(cut -c1-200 "$ST/cards.jsonl.rows" | head -n 4)"
  km=$(awk -F'\t' -v OFS='\t' '{ sub(/^\{/, "{ ", $2) } 1' <<<"$ko") \
    && awk -F'\t' -v OFS='\t' 'NR > 1 && index($2, "{\"card\":\"c1\"") == 1 { sub(/^\{/, "{ ", $2) } 1' "$ST/cards.jsonl.rows" > "$D/rows.marked" \
    && cat "$D/rows.marked" > "$ST/cards.jsonl.rows" || fail "c1's kept row could not be marked"
  # A landed line names its commit and whether it changed the product (pylib/schema.py).
  nl=$(snapsum_line c80 80 landed 2026-03-01T14:00:00Z ok '' | jq -c '.sha = "abc80" | .product = false') && printf '%s\n' "$nl" >> "$ST/cards.jsonl" \
    || fail "the landed line could not be written"
  snapsum_build second; two=$(snapsum_kept)
  grep -qxF -- "$km" <<<"$two" || fail "the second build made the rows of cards the new line does not name again (c1's marked row is gone): $(grep -F '"c1"' <<<"$two" | cut -c1-200)"
  two=${two/"$km"/"$ko"}
  # Bug (#1564 review): with a retried file that holds no worktree or end line, the drift watch's key failed
  # (pipefail) and the watch was never made. The landed line makes it again, on a new key.
  [ "$(head -n 1 "$ST/cards.jsonl.drift")" != "$dk" ] || fail "the second build did not make the drift watch again after the landed line (key $dk)"
  [ "$(grep -cxF $'4\tc80' "$ST/snapshot.json.records")" = 1 ] && [ "$(grep -cxF $'5\tc1' "$ST/snapshot.json.records")" = 1 ] && [ "$(wc -l < "$ST/snapshot.json.records")" = 80 ] \
    || fail "the second build's line counts are not the records' (4 of c80, 5 of c1, 80 cards): $(sort -k2 "$ST/snapshot.json.records" | tail -n 3 | tr '\t\n' ': ')"
  [ "$(snapsum_since first)" = "0 $size" ] \
    || fail "the first build did not ask the state database for the whole $size bytes of the records (its answer: $(cat "$D/first.since"))"
  one=$(printf '%s\n' "$nl" | wc -c)
  [ "$(snapsum_since second)" = "$size $one" ] \
    || fail "the second build read other than the new line's $one bytes past byte $size of the records (the database's answer: $(cat "$D/second.since"))"
  [ "$(snapsum_offset "$ST/cards.jsonl")" = "$((size + one))" ] \
    || fail "the second build's rows' summary did not read on to the records' end, byte $((size + one)): offset $(snapsum_offset "$ST/cards.jsonl")"
  [ "$(snapsum_rows "$two" | jq -r 'select(.card == "c80") | .step')" = landed ] || fail "the second build's rows do not show c80's new line: $(grep '"c80"' <<<"$two" | cut -f2)"
  snapsum_whole whole
  [ "$(snapsum_since whole)" = "0 $((size + one))" ] || fail "the reference build was not a whole one (the database's answer: $(cat "$D/whole.since"))"
  [ "$two" = "$(snapsum_kept)" ] || fail "the rows of the second build differ from a whole build's: $(diff <(echo "$two") <(snapsum_kept) | head -n 6)"
}

# Bug (#1564): a copy and a summary kept from before a rewrite of the card records (`retry` moves a card's lines
# out, a bad line is set aside) are not the records' first bytes any more, and reading on past their end would keep
# the moved card and lose or garble lines. In place, as the state database rewrites the file, with lines added past
# the old end since: the next build reads the whole records, and its rows are a whole build's.
# Run by snapboth (helpers/snapboth.sh): the case reads the files the build writes (its kept copy,
# cards.jsonl.copy, and its rows' summary, cards.jsonl.rows), and counts no program run.
t_snaprewrite() { snapboth snapsum_rewritecase; }
snapsum_rewritecase() {
  local size two t whole
  snapsum_builds; snapsum_build first; size=$(wc -c < "$ST/cards.jsonl")
  grep -v '"card":"c1"' "$ST/cards.jsonl" > "$D/rest" && cat "$D/rest" > "$ST/cards.jsonl" || fail "the fixture's rewrite failed"
  for t in 0 1 2 3 4 5 6 7 8 9; do snapsum_line c90 90 picked "2026-03-01T15:0${t}:00Z" ok '' >> "$ST/cards.jsonl"; done
  whole=$(wc -c < "$ST/cards.jsonl")
  [ "$whole" -gt "$size" ] || fail "the fixture is wrong: the rewritten records are not longer than the first build's"
  snapsum_build second; two=$(snapsum_kept)
  cmp -s "$ST/cards.jsonl.copy" "$ST/cards.jsonl" || fail "the kept copy is not the rewritten records: $(diff "$ST/cards.jsonl.copy" "$ST/cards.jsonl" | head -n 4)"
  [ "$(snapsum_since second)" = "0 $whole" ] \
    || fail "the second build did not read the whole rewritten records (the database's answer: $(cat "$D/second.since"))"
  [ "$(snapsum_offset "$ST/cards.jsonl")" = "$whole" ] \
    || fail "the rows' summary was not made anew to the rewritten records' end, byte $whole: offset $(snapsum_offset "$ST/cards.jsonl")"
  [ "$(snapsum_rows "$two" | jq -sc '[any(.card == "c1"), any(.card == "c90")]')" = '[false,true]' ] || fail "the second build's rows keep the moved card or miss the new one: $(snapsum_rows "$two" | jq -sc 'map(.card)')"
  snapsum_whole whole
  [ "$two" = "$(snapsum_kept)" ] || fail "the rows after the rewrite differ from a whole build's: $(diff <(echo "$two") <(snapsum_kept) | head -n 6)"
}

# Bug (#1564 review): a build reads the kept copy through its link ($STATE.copy.r<pid>), the same file. A second
# build that adds a new line while the first still runs must write the copy anew (records.keepcopy()), never append in place:
# else the running build's copy changes under it. `history` builds through `conveyor.sh snapshot --fresh`, under the
# kept snapshot's lock (since the bash build was removed), so the second build is pylib.snapshot called directly
# (snapsum_build), which takes no such lock; the first is held at its pause point rows (the hook $D/hold), past its copy
# and its check, and the second runs then. A direct call of keepcopy() cannot show it: what is checked is the link the
# real build keeps.
t_snapcopyheld() {
  local pa l rc
  snapsum_builds; snapsum_build first
  snapsum_line c80 80 build 2026-03-01T14:00:00Z ok '' >> "$ST/cards.jsonl" && cp "$ST/cards.jsonl" "$D/a.records" && rm -f "$ST/history.json" \
    && : > "$STUB/hold" || fail "the fixture's first new line could not be written"
  ( snapsum_route && CONVEYOR_SNAP_HOOK=$D/hold loop history > /dev/null ) & pa=$!
  wait_until "[ -e '$STUB/held' ]" "ls '$ST'" || { touch "$STUB/go"; fail "the history build did not reach its pause point rows"; }
  l=$(printf '%s\n' "$ST"/cards.jsonl.copy.r*)
  [ -f "$l" ] && [ "$l" -ef "$ST/cards.jsonl.copy" ] && cmp -s "$l" "$D/a.records" \
    || { touch "$STUB/go"; fail "the fixture is wrong: the held build's link is not the kept copy of the records then: $l"; }
  snapsum_line c80 80 review 2026-03-01T14:10:00Z GO '' >> "$ST/cards.jsonl"
  ( snapsum_route && snapfresh > /dev/null ) || { touch "$STUB/go"; fail "the second build exited non-zero"; }
  cmp -s "$l" "$D/a.records" || { touch "$STUB/go"; fail "the held build's copy changed under it: $(diff "$D/a.records" "$l" | head -n 4)"; }
  cmp -s "$ST/cards.jsonl.copy" "$ST/cards.jsonl" || { touch "$STUB/go"; fail "the kept copy is not the records after the second build: $(diff "$ST/cards.jsonl.copy" "$ST/cards.jsonl" | head -n 4)"; }
  touch "$STUB/go"; wait "$pa"; rc=$?
  [ "$rc" = 0 ] && [ ! -e "$l" ] || fail "the held build exited $rc, or left its link $l"
}

#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the running summaries of the card records and the retried file that health and the Tests part read in place of every line (lib/records.sh linesum, HEALTHLINE, TESTLINE;
# the snapshot's, pylib/snapshot/linesum.py), and the cards priced at the last snapshot (dashboard_limit.py cardlines). The card runs kept by issue
# (pylib/snapshot/runskept.py, linesum.runs()) and the summaries' offsets are tested in-process: pylib/tests/test_snapshot_kept.py, test_snapshot_linesum.py.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# A line of the records: <card> <issue> <step> <result> <minute of 2026-11-17T10> [extra json]. Every case file is
# sourced into one shell (conveyor.test.sh), so the helpers carry the file's name.
snaplines_line() {
  jq -cn --arg c "$1" --argjson i "$2" --arg s "$3" --arg r "$4" --arg t "2026-11-17T10:$5:00Z" --argjson x "${6:-{\}}" \
    '{card: $c, issue: $i, step: $s, time: $t, tokens: {claude: 1, codex: 0}, result: $r, sha: "", reason: "", repo: "r"} * $x'
}

# Bug: health, the Tests part, the pricing and the final assembly read every line of the records,
# or priced and measured every card, on each snapshot (most of the snapshot's growth with the history). Read from
# summaries kept beside the records, brought up to date with the lines appended since (a card priced again only when
# its line changed, an issue's metrics made again only when its cards changed), a field one of
# them reads but the summary left out, a line it left out, or a card's price kept from before it changed, changes what the snapshot
# shows: here the whole snapshot from the summaries is compared with the one read from scratch. The records hold each
# field those readers read: a dead worktree (gone), a failed test step with its cases, verdicts and output, a run
# again, test times and clocks, a refused full run, a review's COVERED-BY line, a speed proof, a landed line with its
# follow-ups and test edits, a failed push, a main-red card, a blocked one and issues that wait on each other (cycles).
t_snaplinessame() {
  local a b h hs ts s='a.test.sh' f m='del(.health.diskFreeKb, .health.cores, .health.ghRead, .testSlots, .snapshotAt, .snapshotAge)'
  export TZ=UTC CONVEYOR_NOW=1794918000
  setup "$(jq -cs . <(issue 2 2026-11-01) <(issue 7 2026-11-01 | jq -c '.body = "Depends on: #8"') <(issue 8 2026-11-01 | jq -c '.body = "Depends on: #7"'))"
  f=$(jq -cn --arg s "$s" '{of: 1, files: [{file: $s, cases: [{line: "", name: "one"}]}], timeout: null}')
  # c1's landed commit is in main and not pushed (unpushed, and the failed push after it).
  echo one > "$R/one.txt" && git -C "$R" add one.txt && git -C "$R" commit -qm one && h=$(git -C "$R" rev-parse HEAD) || fail "the fixture's commit failed"
  {
    snaplines_line c1 1 picked ok 00 '{"title": "one"}'
    snaplines_line c1 1 worktree ok 01 '{"pid": 999999999, "started": "x"}'
    snaplines_line c1 1 review NO-GO 02 '{"reason": "P1 a finding\nCOVERED-BY: b.test.sh: it still runs the case\nmore"}'
    snaplines_line c1 1 test fail 03 "$(jq -cn --arg s "$s" --argjson f "$f" '{failures: $f, verdicts: [{case: "\($s): one", verdict: "card"}], tail: "boom", times: {($s): 1.5}}')"
    snaplines_line c1 1 test pass 04 "$(jq -cn --arg s "$s" --argjson f "$f" '{times: {($s): 1.2}, clocks: {"b.test.sh": 2}, rerun: {exit: 1, failures: $f, tail: "first run"}, wait: 1, run: 3}')"
    snaplines_line c1 1 bugproof ok 05 "$(jq -cn --arg s "$s" '{speed: {file: $s, before: 2, after: 1, fix: "sped up", into: []}}')"
    snaplines_line c1 1 landed ok 06 "$(jq -cn --arg s "$s" --arg h "$h" '{sha: $h, product: false, followups: [9],
      testedits: [{file: $s, read: true, removedAsserts: 1, changedExpected: 0, skipsAdded: 0, timeoutsRaised: 0, casesDeleted: 0}]}')"
    snaplines_line c1 1 push fail 07 "$(jq -cn --arg h "$h" '{sha: $h, kind: "transport", check: null, reason: "no network"}')"
    snaplines_line c2 2 picked ok 08 '{"title": "two"}'
    snaplines_line c2 2 worktree ok 09 '{"pid": 999999998, "started": "y"}'
    snaplines_line c2 2 test pass 10 '{"refused": "refused full run: too many files", "selected": {"files": 2, "filesOf": null, "cases": null, "casesOf": null}}'
    snaplines_line c3 0 picked ok 11 '{"mainRed": "abcdef0123456789", "title": "red"}'
    snaplines_line c3 0 blocked blocked 12 '{"reason": "build: failed"}'
    snaplines_line c2 2 test pass 13 "$(jq -cn --arg s "$s" '{times: {($s): 0.5}}')"
    snaplines_line c2 2 landed ok 14 '{"sha": "1123456789012345678901234567890123456789", "product": false}'
  } > "$ST/cards.jsonl"
  { snaplines_line c0 2 picked ok 00 '{"title": "two"}'; snaplines_line c0 2 blocked blocked 01 '{"reason": "brief: failed"}'; } > "$ST/retried.jsonl"
  a=$(loop snapshot --fresh) || fail "the first snapshot exited non-zero"
  # The snapshot's summaries of the card records and the retried lines are kept apart from the shell readers' (<kept>.copy:
  # linesum(), pylib/snapshot/linesum.py).
  [ -s "$ST/cards.jsonl.health.copy" ] && [ -s "$ST/cards.jsonl.tests.copy" ] && [ -s "$ST/retried.jsonl.health.copy" ] && [ -s "$ST/retried.jsonl.tests.copy" ] && [ -s "$ST/cards.jsonl.priced" ] && [ -s "$ST/cards.jsonl.cardruns" ] \
    || fail "the first snapshot kept no summary of the records: $(ls "$ST")"
  # 3 lines appended since: a new card and c3 reviewed. Bug: the second build's health and tests summaries left out
  # the lines added since the first, or held other lines than a build from scratch makes.
  {
    snaplines_line c4 4 picked ok 15 '{"title": "four"}'
    snaplines_line c4 4 worktree ok 16 '{"pid": 999999997, "started": "z"}'
    snaplines_line c3 0 review GO 17 '{"reason": "COVERED-BY: a.test.sh: the case", "model": "claude-opus-5-5", "usage": {"input": 1000000, "write": 0, "read": 0, "output": 0}}'
  } >> "$ST/cards.jsonl"
  a=$(loop snapshot --fresh) || fail "the snapshot from the summaries exited non-zero"
  [ "$(head -n 1 "$ST/cards.jsonl.health.copy" | cut -d' ' -f1)" = "$(wc -c < "$ST/cards.jsonl")" ] || fail "the health summary was not brought up to the records' end"
  # Health keeps each line; the Tests part a picked and a review line, not a worktree line.
  [ "$(tail -n 3 "$ST/cards.jsonl.health.copy" | jq -c '[.card, .step]' | paste -sd' ' -)" = '["c4","picked"] ["c4","worktree"] ["c3","review"]' ] \
    && [ "$(tail -n 2 "$ST/cards.jsonl.tests.copy" | jq -c '[.card, .step]' | paste -sd' ' -)" = '["c4","picked"] ["c3","review"]' ] \
    || fail "the second build's summaries do not end with the 3 lines added: $(tail -n 3 "$ST/cards.jsonl.health.copy" "$ST/cards.jsonl.tests.copy" | cut -c1-200)"
  hs=$(tail -n +2 "$ST/cards.jsonl.health.copy") && ts=$(tail -n +2 "$ST/cards.jsonl.tests.copy") || fail "the summaries could not be read"
  rm -f "$ST"/*.jsonl.health "$ST"/*.jsonl.tests "$ST"/*.jsonl.rows "$ST"/*.jsonl.priced "$ST"/*.jsonl.cardruns "$ST"/*.jsonl.judged "$ST"/*.jsonl.*.copy
  b=$(loop snapshot --fresh) || fail "the snapshot read from scratch exited non-zero"
  [ "$hs" = "$(tail -n +2 "$ST/cards.jsonl.health.copy")" ] && [ "$ts" = "$(tail -n +2 "$ST/cards.jsonl.tests.copy")" ] \
    || fail "the summaries brought up to date differ from those a build from scratch makes: $(diff <(printf '%s\n' "$hs" "$ts") <(tail -q -n +2 "$ST/cards.jsonl.health.copy" "$ST/cards.jsonl.tests.copy") | head -n 10)"
  # What the fields the summaries keep give, as the lines say it (a summary that left one out would give it in both
  # snapshots alike): the dead worktree, the landed commit not pushed and the push that failed, the refused run, the
  # cycle, the main-red card's name and blocked reason, and of the test file its
  # newest time, the failure the landed commit left the file as it was in (caught), each failed run (newest first:
  # the run again's first run, then the failed step) with its verdict, cases and output, and the landed test edits.
  jq -e --arg s "$s" --arg h "$h" '(.health.stuck | map(.card) | index("c4")) != null and (.health.unpushed | map(.sha)) == [$h] and .health.pushError.reason == "no network"
      and (.health.refused | map(.card)) == ["c2"] and .health.cycles == [[7, 8]]
      and (.health.blocked | map([.card, .reason, .name])) == [["c3", "build: failed", "Main is red (abcdef012345)"]]
      and (.tests.files[] | select(.file == $s) | [.cpu, .caught, [.failures[] | [.verdict, .cases, .tail]]]) == [0.5, 1, [[null, ["one"], "first run"], ["card", ["one"], "boom"]]]
      and (.tests.edits | map(.file)) == [$s]' <<<"$a" > /dev/null \
    || fail "the snapshot does not show what the records say: $(jq -c --arg s "$s" '{stuck: .health.stuck, unpushed: .health.unpushed, pushError: .health.pushError, refused: .health.refused,
      cycles: .health.cycles, blocked: .health.blocked, file: (.tests.files[] | select(.file == $s) | {cpu, caught, failures}), edits: .tests.edits}' <<<"$a")"
  # The machine's own readings (free disk, cores, test slots) and the GitHub read (ghRead: with no feed, the call's own
  # time) are read anew by each snapshot.
  [ "$(jq -c "$m" <<<"$a")" = "$(jq -c "$m" <<<"$b")" ] || fail "the snapshot from the summaries differs from the one read from scratch: $(diff <(jq -S "$m" <<<"$a") <(jq -S "$m" <<<"$b") | head -n 20)"
}

# Bug: the shell's readers (`conveyor.sh health`, `history test`, the landed issues) kept a summary reader of their
# own beside the snapshot's, in the files they share (retried.jsonl.health and .tests). linesum() now runs the
# snapshot's (pylib/snapshot/linesum.py): health's filter as its form health, the Tests part's as its form tests, any
# other as jq -cR. Each must give what the shell's filter makes of the whole file, after the file grew and after
# `retry` rewrote it shorter (c1 moved out: read again from the start, c1 gone). Which bytes each call reads is tested
# in-process (pylib/tests/test_snapshot_linesum.py).
t_snaplinesshort() {
  # shellcheck disable=SC2034 # read as ${!n} below
  local D=$T/$CASE n LANDEDLINE='fromjson? | objects | select(.step == "landed") | .issue'
  mkdir -p "$D" || fail "the case's folder could not be made"
  eval "$(sed -n '/^linesum() {/,/^}/p; /^PYMOD=/,/^import runpy/p' "$SRC/lib/records.sh"; sed -n "/^HEALTHLINE='/,/'$/p" "$SRC/lib/views.sh"; sed -n "/^TESTLINE='/,/'$/p" "$SRC/lib/testfiles.sh")"
  declare -F linesum > /dev/null && [ -n "$HEALTHLINE" ] && [ -n "$TESTLINE" ] || fail "linesum or the filters were not found in the engine"
  # shellcheck disable=SC2034 # read by the engine's linesum(), eval'd above: python3 on this folder
  local CODE=$SRC
  for n in HEALTHLINE TESTLINE LANDEDLINE; do
    { for c in 1 2 3; do snaplines_line "c$c" "$c" picked ok 0$c; snaplines_line "c$c" "$c" test pass 1$c '{"times": {"a.test.sh": 1}}'; done; } > "$D/rec"
    rm -f "$D/rec.sum"
    linesum "$D/rec" "$D/rec.sum" "$D/out" "${!n}" && snaplines_line c3 3 landed ok 20 >> "$D/rec" && linesum "$D/rec" "$D/rec.sum" "$D/out" "${!n}" \
      || fail "$n: the summary of the file, then of the file grown, failed"
    [ "$(jq -cS . "$D/out")" = "$(jq -cR "${!n}" "$D/rec" | jq -cS .)" ] || fail "$n: the summary of the grown file differs from the filter's reading of it: $(cat "$D/out")"
    grep -v '"card":"c1"' "$D/rec" > "$D/short" && mv "$D/short" "$D/rec" && linesum "$D/rec" "$D/rec.sum" "$D/out" "${!n}" || fail "$n: the summary of the shorter file failed"
    [ "$(jq -cS . "$D/out")" = "$(jq -cR "${!n}" "$D/rec" | jq -cS .)" ] && ! grep -q '"c1"' "$D/out" \
      || fail "$n: the summary of a file rewritten shorter differs from the filter's reading of it: $(cat "$D/out")"
  done
}

# Bug: the snapshot priced every card of the history again on each run (dashboard_limit.py cards), and grew with the
# card count. A card whose line is as it was is taken from the summary of the last call: here a kept price changed
# by hand (99) shows that it was not priced again, and the cards whose line changed are. The summary is not used, and
# every card is priced anew, when the pack's prices change or its body is not the one its first line names.
t_snaplinesprice() {
  local D=$T/$CASE b
  mkdir -p "$D" || fail "the case's folder could not be made"
  snaplines_card() { jq -cn --arg c "$1" --argjson n "$2" '{card: $c, models: {}, steps: [range($n) | {step: "build", time: "2026-11-17T10:0\(.):00Z", model: "claude-opus-5-5",
    usage: {input: 1000000, write: 0, read: 0, output: 0}}]}'; }
  snaplines_price() { # <prices json>: the part on stdout, the cards in $D/priced (one array; cardlines writes one a line)
    jq -cn --argjson p "$1" '{prices: $p, since: "2026-11-01T00:00:00Z"}' | python3 "$SRC/../.claude/scripts/dashboard_limit.py" cardlines "$D/all" "$D/kept" "$D/lines" \
      && jq -cs . "$D/lines" > "$D/priced"
  }
  # The kept price of card a set to 99, with the summary's first line made right for its new body.
  snaplines_tamper() {
    python3 -c 'import hashlib, json, sys
p = sys.argv[1]; head, body = open(p, "rb").read().split(b"\n", 1)
def one(l):
    f = l.split(b"\t"); c = json.loads(f[1])
    if c["card"] == "a": c["usd"] = 99; f[1] = json.dumps(c, separators=(",", ":")).encode()
    return b"\t".join(f)
body = b"".join(one(l) + b"\n" for l in body.split(b"\n")[:-1])
open(p, "wb").write(head.split()[0] + b" " + hashlib.sha256(body).hexdigest().encode() + b"\n" + body)' "$D/kept"
  }
  { snaplines_card a 1; snaplines_card b 1; } > "$D/all"
  snaplines_price '{}' > /dev/null && [ -s "$D/kept" ] || fail "the first pricing failed or kept no summary"
  # What the stdin form prices of the same cards, as the snapshot priced them before.
  [ "$(jq -c '.cards' < <(jq -cs '{cards: ., prices: {}, since: "2026-11-01T00:00:00Z"}' "$D/all" | python3 "$SRC/../.claude/scripts/dashboard_limit.py" cards))" = "$(jq -c . "$D/priced")" ] \
    || fail "the cards priced from their lines differ from the same cards priced whole: $(cat "$D/priced")"
  snaplines_tamper
  # b grows a step and c is new: both are priced; a is kept, and seen counts every step.
  { snaplines_card a 1; snaplines_card b 2; snaplines_card c 1; } > "$D/all"
  b=$(snaplines_price '{}') || fail "the second pricing failed"
  [ "$(jq -c 'map([.card, .usd])' "$D/priced")" = "$(jq -cs '{cards: ., prices: {}}' "$D/all" | python3 "$SRC/../.claude/scripts/dashboard_limit.py" cards | jq -c '.cards | .[0].usd = 99 | map([.card, .usd])')" ] \
    && [ "$(jq -c '.seen[0].sessions' <<<"$b")" = 4 ] || fail "only the changed cards were not priced again: $(jq -c 'map([.card, .usd])' "$D/priced") $(jq -c .seen <<<"$b")"
  # Other prices: every card priced anew.
  snaplines_price '{"claude-opus-5-5": {"input": 1, "output": 1, "cacheRead": 1}}' > /dev/null && [ "$(jq -c 'map(.usd) == [1, 2, 1]' "$D/priced")" = true ] \
    || fail "a kept price was used under other prices: $(jq -c 'map(.usd)' "$D/priced")"
  # A body that is not the one its first line names: not used.
  snaplines_price '{}' > /dev/null && snaplines_tamper && printf 'x' >> "$D/kept" && snaplines_price '{}' > /dev/null && [ "$(jq -c '.[0].usd != 99' "$D/priced")" = true ] \
    || fail "a summary whose body is not the one it names was used: $(jq -c 'map(.usd)' "$D/priced")"
}

# The per-card figures kept by issue (pylib/snapshot/runskept.py; linesum.runs()) are checked in-process, against
# metrics.cardruns() from scratch: conveyor/pylib/tests/test_snapshot_kept.py Runs and test_snapshot_linesum.py.

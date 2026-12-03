#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: `conveyor.sh pitfalls` (pitfalls(), lib/pitfalls.sh): the classes of accepted review findings that
# repeat across cards, each with a proposed card rule line from the judge's seat.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

PITMAP='{"paths": {"lib/": "area:engine", "docs/": "area:docs", "tests/": "area:tests"}, "other": "area:plugin"}'
# pitrecs <spec json> [<retried spec json>]: the case's main, its pack with PITMAP, and the card records of review lines
# built from <spec>, a list of [<card>, <hours ago>, <finding>, <effect or null>, <cost or null>, <declined: true>,
# <the line's answers, as answers() in lib/donewhen.sh writes them>]: each a review line whose judge accepted (or
# declined) that one finding; the retried records' (a card `retry` gave back) from <retried spec>, the same way.
pitrecs() {
  local s f=cards
  setup '[]'; tune --argjson m "$PITMAP" '.labels.areaPaths = $m'
  for s in "$1" "${2:-[]}"; do
    jq -cn --argjson s "$s" '$s[] | {card: .[0], issue: 1, step: "review", time: (now - .[1] * 3600 | todate), result: "ok",
      judge: ({n: 1, finding: .[2], reason: "real", cost: .[4], effect: .[3]} as $f | if .[5] then {accepted: [], declined: [$f]} else {accepted: [$f]} end)}
      + (if .[6] then {answers: .[6]} else {} end)' \
      > "$ST/$f.jsonl" || fail "the $f records could not be written"
    f=retried
  done
}
# The judge's seat, stubbed in the shell that runs pitfalls(): it answers one rule line naming how many examples it was
# given, and two lines (an answer that is not read) for the docs group; each call leaves a line in calls, the proxy
# route and the account it was asked on.
PITASK='askmodel() { echo "${PROXY_ROLE:-none} $(jq -r ".account // \"none\"" <<<"$4")" >> "$T/$CASE/calls"; if grep -q "docs/" <<<"$5"; then printf -- "- one\n- two\n"; else printf -- "- rule from %s examples\n" "$(grep -c "^- " <<<"$5")"; fi > "$1/answer"; }'

# Bugs: a class repeated on 3 cards is not printed, or printed out of order (largest first, then by area); a finding
# counts twice when a later review line of its card gives it again; a finding older than 30 days, one the judge
# declined, or one it accepted with no cost counts; a class of 3 findings from 2 cards counts; more than 3 groups are
# printed; the examples are not the newest of 3 different cards; the judge's answer of two lines is printed as a rule,
# or the command ends 0 when a rule could not be had. Also: a card given back by `retry` (its review line moved to the
# retried records) drops out (c3); a later review's finding that names an earlier one by its id mark ([E1]) counts
# again (c4); a `LIMIT CONFLICT:` finding is put in the area of the file its quoted listed line names, not of its own
# input (c7); the judge is asked on the builder's account or off the reviewer's proxy route, not as a review's judge is.
t_pitfallsgroups() {
  pitrecs '[
    ["c1", 9, "[P2] lib/a.sh:1 the lock is read twice", "harm", "c"], ["c1", 8, "[P2] [E1] lib/a.sh:1 the lock is read twice", "harm", "c"],
    ["c2", 7, "[P2] lib/b.sh:2 a retry drops the card", "harm", "c"],
    ["c4", 5, "[P2] lib/d.sh:4 a stuck card", "harm", "c"], ["c4", 2, "[P2] [E1] lib/d.sh:4 the card is still stuck", "harm", "c"],
    ["c5", 800, "[P2] lib/e.sh:5 an old finding", "harm", "c"],
    ["c7", 0.5, "[P3] LIMIT CONFLICT: lib/q.sh:9 the names are kept | a run of tests/d.sh:2 -> an unused name is kept", "cleanup", "c"],
    ["c1", 4, "[P3] docs/a.md:1 stale text", "docs drift", "c"], ["c2", 4, "[P3] docs/b.md:1 stale text", "docs drift", "c"],
    ["c3", 4, "[P3] docs/c.md:1 stale text", "docs drift", "c"], ["c7", 4, "[P3] docs/d.md:1 no cost given", "docs drift", null],
    ["c8", 4, "[P3] docs/e.md:1 declined", "docs drift", "c", true],
    ["c4", 3, "[P3] tests/a.sh:1 unused name", "cleanup", "c"], ["c5", 2, "[P3] tests/b.sh:1 unused name", "cleanup", "c"],
    ["c6", 1, "[P3] tests/c.sh:1 unused name", "cleanup", "c"],
    ["c1", 3, "[P3] lib/x.sh:1 a stale comment", "cleanup", "c"], ["c1", 2, "[P3] lib/y.sh:1 a stale comment", "cleanup", "c"],
    ["c2", 1, "[P3] lib/z.sh:1 a stale comment", "cleanup", "c"],
    ["c1", 3, "[P2] the run is slow", "harm", "c"], ["c2", 3, "[P2] the run is slower", "harm", "c"], ["c3", 3, "[P2] the run is slowest", "harm", "c"]]' '[
    ["c3", 6, "[P1] lib/c.sh:3 the state is lost", "harm", "c"]]'
  # A Claude reviewer with a review account of its own: a review's judge runs on that account, by the reviewer's route.
  loop control reviewer claude claude-opus-5-5 > /dev/null || fail "control reviewer claude was refused"
  jq '.account = "second" | .reviewAccount = "first"' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json" || fail "the accounts were not set"
  fx_in ". \"\$SRC/lib/pitfalls.sh\"; $PITASK; pitfalls"
  [ "$RC" = 1 ] && [ "$(cat "$T/$CASE/run.out")" = "area:engine, harm: 4 findings from 4 cards
  c4: [P2] lib/d.sh:4 a stuck card
  c3: [P1] lib/c.sh:3 the state is lost
  c2: [P2] lib/b.sh:2 a retry drops the card
  proposed rule: - rule from 3 examples
area:tests, cleanup: 4 findings from 4 cards
  c7: [P3] LIMIT CONFLICT: lib/q.sh:9 the names are kept | a run of tests/d.sh:2 -> an unused name is kept
  c6: [P3] tests/c.sh:1 unused name
  c5: [P3] tests/b.sh:1 unused name
  proposed rule: - rule from 3 examples
area:docs, docs drift: 3 findings from 3 cards
  c3: [P3] docs/c.md:1 stale text
  c2: [P3] docs/b.md:1 stale text
  c1: [P3] docs/a.md:1 stale text
  no proposed rule: the judge's answer is not one line that starts with \"- \", of 300 characters at most" ] \
    || fail "pitfalls over the spec above (exit $RC) printed: $(cat "$T/$CASE/run.out")"
  [ "$(sort -u "$T/$CASE/calls")" = "reviewer first" ] && [ "$(wc -l < "$T/$CASE/calls")" -eq 3 ] \
    || fail "pitfalls asked the judge for 3 groups as (route account): $(cat "$T/$CASE/calls"), not 3 times as reviewer first"
}

# Bug: the command does not load what the judge call needs (loginfallback(), lib/session.sh; ocrun(), lib/review.sh),
# so a report with a group prints "command not found" on the default Claude judge. It runs the real command, as only
# its own loader shows what it loads; the judge is the shared claude stub, which answers $STUB/claude-answer.
t_pitfallscmd() {
  pitrecs '[["c1", 3, "[P2] lib/a.sh:1 a lost card", "harm", "c"], ["c2", 2, "[P2] lib/b.sh:1 a lost card", "harm", "c"],
    ["c3", 1, "[P2] lib/c.sh:1 a lost card", "harm", "c"]]'
  echo '- Name the other writer of each lock.' > "$STUB/claude-answer"
  # Bug: the records were read through the state database, which that read brings up to date: the command that
  # writes no file wrote state.db.
  rm -f "$ST"/state.db*
  out=$(loop pitfalls 2> "$T/$CASE/err"); rc=$?
  [ "$rc" = 0 ] && [ ! -s "$T/$CASE/err" ] && [ "$(tail -n 1 <<<"$out")" = "  proposed rule: - Name the other writer of each lock." ] \
    || fail "conveyor.sh pitfalls over 3 harm findings on 3 cards (exit $rc) printed: $out; stderr: $(cat "$T/$CASE/err")"
  [ -z "$(find "$ST" -name 'state.db*')" ] || fail "conveyor.sh pitfalls wrote $(find "$ST" -name 'state.db*' | paste -sd' ' -)"
}

# Bug: the command does not load slot_keepwords() (lib/slots.sh), which ocrun() (lib/review.sh) and agyro()
# (lib/agy.sh) call, so an OpenCode or Antigravity judge is never started and no rule is printed. Each case runs the
# real command, as only its own loader shows what it loads.
# pitcmdjudge <cli> <model> <the file the stub logs its arguments in> <the arguments it must be run with>: the
# command over PITLOST (3 harm findings on 3 cards, put in by pitrecs before the case writes its stub, as setup makes
# $STUB), with <cli> as the judge at effort high, prints the stub's rule line.
PITLOST='[["c1", 3, "[P2] lib/a.sh:1 a lost card", "harm", "c"], ["c2", 2, "[P2] lib/b.sh:1 a lost card", "harm", "c"],
  ["c3", 1, "[P2] lib/c.sh:1 a lost card", "harm", "c"]]'
pitcmdjudge() {
  local out rc
  tune --arg c "$1" --arg m "$2" '.models.allowed[$c] = [$m]'
  jq -c --arg c "$1" --arg m "$2" '.judge = {cli: $c, model: $m, effort: "high"}' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json"
  out=$(loop pitfalls 2> "$T/$CASE/err"); rc=$?
  [ "$rc" = 0 ] && [ "$(tail -n 1 <<<"$out")" = "  proposed rule: - Name the other writer of each lock." ] && grep -q -- "$4" "$3" \
    || fail "conveyor.sh pitfalls with a $1 judge over 3 harm findings on 3 cards (exit $rc) printed: $out; stderr: $(cat "$T/$CASE/err"); $1 was run as: $(cat "$3" 2>/dev/null)"
}
# The judge is the shared opencode stub, which answers $STUB/opencode-answer and logs its arguments in $STUB/sessions.
t_pitfallscmdoc() {
  pitrecs "$PITLOST"
  echo '- Name the other writer of each lock.' > "$STUB/opencode-answer"
  pitcmdjudge opencode opencode:prov/mod-1 "$STUB/sessions" '-m prov/mod-1 --variant high'
}
# The judge is agy, which runs agyro() through agyready() (lib/agy.sh).
t_pitfallscmdagy() {
  pitrecs "$PITLOST"
  # stub: agy is not installed where the tests run, and a real one would call Google's API
  printf '%s\n' '#!/usr/bin/env bash' '[ "$1" != models ] || { echo "gem-1                Gem 1"; exit 0; }' \
    "echo \"\$*\" >> '$STUB/agy-args'; cat > /dev/null" \
    'echo '"'"'{"event":"result","result":{"response":"- Name the other writer of each lock."}}'"'" > "$STUB/agy"
  chmod +x "$STUB/agy"
  pitcmdjudge antigravity gem-1 "$STUB/agy-args" '--model gem-1 --effort high'
}

# Bug: a later review of c1 gives its finding again at lib/a.sh:11, where the fix round moved line 10, with no id
# mark; numbered() (lib/donewhen.sh) joins it to E1 by its moved key, and the review line's answers give it with E1's
# first line, but the report reads the two texts as two findings and prints 4 findings from 3 cards. Bug caught too:
# the unmarked finding took the first answer (E2, another finding's), not the one whose text it is: 4 from 3 again.
t_pitfallsmoved() {
  pitrecs '[["c1", 6, "[P2] lib/a.sh:10 the lock is read twice", "harm", "c"],
    ["c1", 4, "[P2] lib/a.sh:11 the lock is read twice", "harm", "c", false,
      [{"id": "E2", "answer": "[P2] lib/d.sh:5 a slot is freed twice", "first": {"round": 1, "at": "lib/d.sh:4", "line": "[P2] lib/d.sh:4 a slot is freed twice"}},
       {"id": "E1", "answer": "[P2] lib/a.sh:11 the lock is read twice", "first": {"round": 1, "at": "lib/a.sh:10", "line": "[P2] lib/a.sh:10 the lock is read twice"}}]],
    ["c2", 3, "[P2] lib/b.sh:1 a retry drops the card", "harm", "c"], ["c3", 2, "[P2] lib/c.sh:1 a stuck card", "harm", "c"]]'
  fx_in ". \"\$SRC/lib/pitfalls.sh\"; pitfallgroups | jq -r '.[] | \"\(.area) \(.effect) \(.count) \(.cards)\"'"
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = "area:engine harm 3 3" ] \
    || fail "pitfallgroups over an unmarked repeat at a moved line, with its answer (exit $RC), printed: $(cat "$T/$CASE/run.out")"
}

# Bugs: records under the thresholds (3 findings from 2 cards, 2 findings from 2 cards, 3 cards of which one is older
# than 30 days, no review line at all on a card) print a group, or ask the judge.
t_pitfallsnone() {
  pitrecs '[
    ["c1", 3, "[P3] lib/x.sh:1 a stale comment", "cleanup", "c"], ["c1", 2, "[P3] lib/y.sh:1 a stale comment", "cleanup", "c"],
    ["c2", 1, "[P3] lib/z.sh:1 a stale comment", "cleanup", "c"],
    ["c3", 1, "[P3] docs/a.md:1 stale text", "docs drift", "c"], ["c4", 1, "[P3] docs/b.md:1 stale text", "docs drift", "c"],
    ["c5", 1, "[P2] lib/a.sh:1 a lost card", "harm", "c"], ["c6", 1, "[P2] lib/b.sh:1 a lost card", "harm", "c"],
    ["c7", 721, "[P2] lib/c.sh:1 a lost card", "harm", "c"]]'
  echo '{"card":"c9","issue":2,"step":"picked","time":"2026-12-01T00:00:00Z","result":"ok"}' >> "$ST/cards.jsonl"
  fx_in ". \"\$SRC/lib/pitfalls.sh\"; $PITASK; pitfalls"
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = "No class of accepted finding repeats: none has 3 findings from 3 cards in the last 30 days." ] \
    || fail "pitfalls over records under the thresholds (exit $RC) printed: $(cat "$T/$CASE/run.out")"
  [ ! -e "$T/$CASE/calls" ] || fail "pitfalls asked the judge with no group to write a rule for"
}

# Bugs: the report groups by the pack's labels.areaPaths alone, so findings in two engine areas that main's
# .conveyor/engine-areas.json tells apart (lib/r.sh in records, lib/v.sh in review, both under the pack's lib/) make
# one group of 5 from 5 cards; a line of that map that is not one of its shapes, or puts a file in a second area, is
# passed over and not refused with its number.
t_pitfallsengine() {
  local good b
  pitrecs '[["c1", 3, "[P2] lib/r.sh:1 a lost line", "harm", "c"], ["c2", 3, "[P2] lib/r.sh:2 a lost line", "harm", "c"],
    ["c3", 3, "[P2] lib/v.sh:1 a lost card", "harm", "c"], ["c4", 2, "[P2] lib/v.sh:2 a lost card", "harm", "c"],
    ["c5", 1, "[P2] lib/v.sh:3 a lost card", "harm", "c"]]'
  good='{"outside": "lib/README.md"}
{"area": "records", "file": "lib/r.sh"}
{"area": "records", "test": "r.test.sh"}

{"area": "review", "file": "lib/v.sh"}
{"area": "review", "why": "the judge"}
{"area": "base", "tests": "all"}'
  printf '%s\n' "$good" > "$R/.conveyor/engine-areas.json"
  fx_in ". \"\$SRC/lib/pitfalls.sh\"; $PITASK; pitfalls"
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = "review, harm: 3 findings from 3 cards
  c5: [P2] lib/v.sh:3 a lost card
  c4: [P2] lib/v.sh:2 a lost card
  c3: [P2] lib/v.sh:1 a lost card
  proposed rule: - rule from 3 examples" ] || fail "pitfalls over the engine area map {$good} (exit $RC) printed: $(cat "$T/$CASE/run.out")"
  for b in '{"area": "records", "files": "lib/r.sh"}' '{"area": "x", "file": "lib/r.sh"}' '{"area": 1, "file": "lib/z.sh"}' 'not json'; do
    printf '%s\n%s\n' "$good" "$b" > "$R/.conveyor/engine-areas.json"
    fx_in ". \"\$SRC/lib/pitfalls.sh\"; pitfallgroups"
    [ "$RC" != 0 ] && grep -qF "engine-areas.json line 8 " "$T/$CASE/run.out" \
      || fail "pitfallgroups over a map whose line 8 is \"$b\" (exit $RC) did not refuse that line: $(cat "$T/$CASE/run.out")"
  done
}

# Bugs: a finding a later review names by its id mark ([E1]) is dropped when its card's first review line in the
# window is another one, though the line it was first recorded with (the review line's answers) is older than the
# window (c1); such a finding counts twice when its first line is in the window too (c2); the judge's line that names
# the project is printed as a rule; the name check passes a URL, an e-mail address, an @login, a login of the pack's
# owners or a commit author's name, or refuses a line that names none (main's commits are by "t" too).
t_pitfallsidmark() {
  local chk
  pitrecs '[["c1", 800, "[P2] lib/a.sh:1 the lock is read twice", "harm", "c"], ["c1", 6, "[P3] docs/a.md:1 stale text", "docs drift", "c"],
    ["c1", 5, "[P2] [E1] lib/a.sh:3 the lock is still read twice", "harm", "c", false,
      [{"id": "E1", "answer": "x", "first": {"round": 1, "at": "lib/a.sh:1", "line": "[P2] lib/a.sh:1 the lock is read twice"}}]],
    ["c2", 7, "[P2] lib/b.sh:1 a retry drops the card", "harm", "c"],
    ["c2", 4, "[P2] [E2] lib/b.sh:1 a retry still drops the card", "harm", "c", false,
      [{"id": "E2", "answer": "x", "first": {"round": 1, "at": "lib/b.sh:1", "line": "[P2]  lib/b.sh:1 a retry drops the card "}}]],
    ["c3", 3, "[P2] lib/c.sh:1 a stuck card", "harm", "c"]]'
  tune '.owners = ["octo-dev"]'
  GIT_AUTHOR_NAME='Ann Example' git -C "$R" commit --allow-empty -qm 'an author of two words' || fail "main's commit"
  chk=$(cat <<'EOF'
for l in '- Read https://example.com/guide first.' '- Mail dev@example.com first.' '- Ask @someone first.' \
  '- Ask Octo-Dev first.' '- Ask ann example first.' "- Keep each test's name, and name the other writer of each lock."; do
  printf '[%s]\n' "$(pitfallnamed "$l")"
done
EOF
)
  fx_in ". \"\$SRC/lib/pitfalls.sh\"; askmodel() { printf -- '- Keep each lock of ${R##*/} named.\n' > \"\$1/answer\"; }; pitfalls; echo \"exit \$?\"; $chk"
  [ "$(cat "$T/$CASE/run.out")" = "area:engine, harm: 3 findings from 3 cards
  c3: [P2] lib/c.sh:1 a stuck card
  c1: [P2] [E1] lib/a.sh:3 the lock is still read twice
  c2: [P2] lib/b.sh:1 a retry drops the card
  no proposed rule: the judge's line names ${R##*/}: - Keep each lock of ${R##*/} named.
exit 1
[https://example.com/guide]
[dev@example.com]
[@someone]
[octo-dev]
[Ann Example]
[]" ] || fail "pitfalls over [E1] and [E2] findings with their answers, then pitfallnamed over 6 lines, printed: $(cat "$T/$CASE/run.out")"
}

# Bugs: nothing runs the report weekly, puts its lines to the owner or files the card on a yes; the procedure's dated
# item is not one the Foreman's start names when it is over 7 days old (state_old(), pylib/foreman/context.py), so the
# week passes with nothing to say so. The weekly run, the picker and the card are the Foreman's Claude session's,
# steered only by `foreman.sh procedures`, so those are read from what it prints; the item is run through state_old.
t_pitfallsforeman() {
  local p s item d note r
  p=$(bash "$SRC/foreman/foreman.sh" procedures) || fail "foreman.sh procedures failed: $p"
  s=$(sed -n '/^## Findings that repeat$/,/^## /p' <<<"$p")
  for r in 'Once a week, run `conveyor.sh pitfalls`' 'ask the owner by the picker' 'word for word' 'On yes, file an issue' \
    '`.conveyor/card-rules.md`' 'Do not ask about a line that names a project, a product, a person or an outside source'; do
    grep -qF -- "$r" <<<"$s" || fail "foreman.sh procedures, section Findings that repeat, does not print \"$r\": $s"
  done
  item=$(grep -o -- '`- <date of the last run> [^`]*`' <<<"$s" | tr -d '`')
  [ -n "$item" ] || fail "the section Findings that repeat gives no dated item for the saved state: $s"
  d=$(TZ=America/New_York p_date "@$(($(date +%s) - 8 * 86400))" +%F)
  printf '%s\n' "${item/<date of the last run>/$d}" > "$T/$CASE/state.md"
  note=$(PYTHONPATH=$SRC python3 -S -c 'import sys; from pylib.foreman.context import state_old; sys.stdout.write(state_old(sys.argv[1]))' "$T/$CASE/state.md")
  [ "$note" = "# Note: 1 open item(s) are older than 7 days: $d" ] \
    || fail "the start's old-item note over the item \"${item/<date of the last run>/$d}\" is: $note"
}

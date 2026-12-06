#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: dependencies, the dependency guard, follow-ups' dependencies, `--only` lists and overlapping changes.
# drypicks and readopen are used by startrule.test.sh too.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/ctlrec.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/deps.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Dependencies. Bugs: an issue picked while an issue it depends on is open, or not picked once it closes; two
# independent issues not built side by side while a third waits on them; the snapshot not saying what a waiting
# issue waits on; a dependency cycle not reported by health; a run over a list of four with a limit of two leaving
# one unbuilt, building more than two at once, or not saying that a listed issue waits on one outside the list.
# GitHub closes an issue when the commit that names it reaches origin: here, origin's post-receive hook does.
deps_setup() { # <issues json>
  setup "$1"
  printf '%s\n' '#!/usr/bin/env bash' 'while read -r old new ref; do' \
    '  for n in $(git log --format=%s "$old..$new" | grep -oE "\(#[0-9]+\)" | tr -d "(#)"); do' \
    '    jq -c --argjson n "$n" "map(select(.number != \$n))" "$ISSUES" > "$ISSUES.new" && mv "$ISSUES.new" "$ISSUES"' \
    '  done' 'done' > "$T/$CASE/origin/hooks/post-receive"
  sed -i "2i ISSUES=$STUB/issues.json" "$T/$CASE/origin/hooks/post-receive"; chmod +x "$T/$CASE/origin/hooks/post-receive"
  for i in $(seq 1 20); do echo "$GO" > "$STUB/review.$i"; done
  # Each card adds a file of its own, so cards built side by side do not conflict.
  echo 'echo x > "f${PWD##*-}.txt"' > "$STUB/build"
}
order() { st 'select(.step == "picked" or .step == "landed") | "\(.step):\(.issue)"' | tr '\n' ' '; }
t_depends() {
  # #7 is held: the snapshot still says what it waits on, on its held entry. The control record holds #2 and #7; their
  # backlog labels hold nothing. Bug it catches (issue 383): held #7, with its Depends on line, was in queue.waiting, so
  # the Board and /units showed it as waiting on a card, as if queued, though the loop would not pick it.
  setup "$(jq -cs . <(dep "$(issue 1 2026-01-01 P1)" 'Depends on: #2') <(issue 2 2026-01-01 backlog) <(dep "$(issue 7 2026-01-01 backlog)" 'Depends on: #2'))"
  loop control hold 2 7 >/dev/null
  drypicks; [ -z "$p" ] || fail "an issue whose dependency is open was picked: $p"
  out=$(loop snapshot --fresh)
  [ "$(jq -c '[(.queue.waiting | map([.issue, .waitsFor])), (.queue.holding | map([.issue, .waitsFor])), .queue.order, .queue.next, .health.cycles]' <<<"$out")" \
    = '[[[1,[2]]],[[2,[]],[7,[2]]],[],[],[]]' ] \
    || fail "queue.waiting is not the unheld waiting issue alone, or a held entry does not say what it waits on: $(jq -c '[.queue, .health.cycles]' <<<"$out")"
  # #1 waits only on #2: it is not queued but held, its reason the wait; the four counts add up.
  [ "$(jq -c '.open | [.count, .split, (.held | map([.issue, (.reasons | map(.label // .kind) | join(","))]))]' <<<"$out")" \
    = '[3,{"queued":0,"you":1,"labelOrRule":2,"landed":0,"landedOpen":0,"belt":0},[[1,"waits"],[2,"you"],[7,"you,waits"]]]' ] \
    || fail "an issue held only by a dependency is not in Held, or is counted as queued: $(jq -c .open <<<"$out")"
  # #2 closed (as not planned too: closed is closed): #1 is picked.
  echo "[$(dep "$(issue 1 2026-01-01 P1)" 'Depends on: #2')]" > "$STUB/issues.json"
  drypicks; [ "$p" = "1 " ] || fail "the issue was not picked once its dependency closed: $p"
}
# The forms a Depends on: line takes: several issues, each with its own #, split by spaces or by commas, are waited on
# each; a line that is not a list of #N (`# 2 3`, `#2 3`) keeps its issue from the pick for good, and the rule it is
# skipped by names that line. #4 to #9 are older than #2 and #3, so a dependency read as none picks them first.
# Bug caught (#1008): `Depends on: # 2 3` was read as no dependency, and its issue started before #2 and #3 landed.
# #9's `conveyor-belt #1993oops` catches letters after a #N taken out with it: the line was read as conveyor-belt
# #1993, never named, and the issue picked once that closed.
t_dependsforms() {
  setup "$(jq -cs . <(dep "$(issue 4 2026-01-01)" 'Depends on: #2 #3') <(dep "$(issue 5 2026-01-01)" 'Depends on: #2, #3') \
    <(dep "$(issue 6 2026-01-01)" 'Depends on: # 2 3') <(dep "$(issue 8 2026-01-01)" 'Depends on: #2 3') \
    <(dep "$(issue 9 2026-01-01)" 'Depends on: conveyor-belt #1993oops') <(issue 2 2026-01-02) <(issue 3 2026-01-02))"
  drypicks; [ "$p" = '2 3 4 5 ' ] || fail "an issue was picked before both issues its Depends on: line names had landed, or a line that is not a list of #N was taken: $p"
  fx_in 'upnext "$(cat "$STUB/issues.json")" "" all | jq -c "map(select(.rule != null) | [.number, .rule])"'
  [ "$(cat "$T/$CASE/run.out")" = '[[6,"the line \"Depends on: # 2 3\", not a list of issues in the form #N"],[8,"the line \"Depends on: #2 3\", not a list of issues in the form #N"],[9,"the line \"Depends on: conveyor-belt #1993oops\", not a list of issues in the form #N"]]' ] \
    || fail "an issue with a Depends on: line that is not a list of #N is not skipped by a rule that names the line: $(cat "$T/$CASE/run.out")"
}
# Bug: DEPS read only lines that start `Depends on:`, so a line in a near form (no colon, a list item, bold, lower
# case) gave no wait and no hold, and its issue started at once. Each near form with a #N is now a bad-form line
# (baddeps), and still no wait (needs); the exact form still waits and is not held; a line that names a #N not at its
# start, and prose with no #N, are neither; a body with an exact and a near line waits on the one and is held by the other;
# two spaces between the words (`Depends  on: #12`) is a near form too, not a line that is ignored.
t_dependsnear() {
  setup "$(jq -cs . <(dep "$(issue 20 2026-01-01)" 'Depends on #12') <(dep "$(issue 21 2026-01-01)" '- Depends on: #12') \
    <(dep "$(issue 22 2026-01-01)" '**Depends on:** #12') <(dep "$(issue 23 2026-01-01)" 'depends on: #12') \
    <(dep "$(issue 24 2026-01-01)" 'Depends on: #12') <(dep "$(issue 25 2026-01-01)" 'This depends on #12 landing') \
    <(dep "$(issue 26 2026-01-01)" 'Depends on how we ship') <(dep "$(issue 27 2026-01-01)" $'Depends on: #12\n  * depends on #13') \
    <(dep "$(issue 28 2026-01-01)" 'Depends  on: #12'))"
  fx_in 'jq -c "$DEPS"'"'"'map([.number, needs, baddeps])'"'"' "$STUB/issues.json"'
  [ "$(cat "$T/$CASE/run.out")" = '[[20,[],["Depends on #12"]],[21,[],["- Depends on: #12"]],[22,[],["**Depends on:** #12"]],[23,[],["depends on: #12"]],[24,[12],[]],[25,[],[]],[26,[],[]],[27,[12],["* depends on #13"]],[28,[],["Depends  on: #12"]]]' ] \
    || fail "a Depends on line in a near form was not read as a bad-form line, or another line changed how it reads: $(cat "$T/$CASE/run.out")"
}
# landed($cards) gives the issues whose newest card has a landed line (#1); it must keep that answer while the cards it
# has seen are a set (#2561). Bug caught: an older card's late landed line after a newer card's first line marks its
# issue landed (#2); a card that is a number and the same text as a string (#3), a null card and the string "null"
# (#4), or a line with no card and an empty card (#5) taken for one card, so a waiting issue starts or stays held.
t_landedset() {
  setup '[]'
  fx_in 'jq -nc "$DEPS"'"'"'[{card: "a", issue: 1, step: "picked"}, {card: "a", issue: 1, step: "landed"},
    {card: "a", issue: 2, step: "picked"}, {card: "b", issue: 2, step: "picked"}, {card: "a", issue: 2, step: "landed"},
    {card: 5, issue: 3, step: "picked"}, {card: "5", issue: 3, step: "picked"}, {card: "5", issue: 3, step: "landed"},
    {card: "null", issue: 4, step: "picked"}, {card: null, issue: 4, step: "picked"}, {card: "null", issue: 4, step: "landed"},
    {card: "", issue: 5, step: "picked"}, {issue: 5, step: "picked"}, {card: "", issue: 5, step: "landed"}] as $c
    | [landed($c), landed([])]'"'"''
  [ "$(cat "$T/$CASE/run.out")" = '[[1,3],[]]' ] \
    || fail "landed() gave a wrong set: an older card's late line counted, or a number, null or missing card was taken for a string one: $(cat "$T/$CASE/run.out")"
}
# Bug: an issue whose Depends on line had no colon was picked at once. #20 is P0 and older than #12, so an issue whose
# line is ignored is picked first; held, it is not picked even once #12 has landed, and its rule quotes the line.
t_dependsnearpick() {
  setup "$(jq -cs . <(dep "$(issue 20 2026-01-01 P0)" 'Depends on #12') <(issue 12 2026-01-02))"
  drypicks; [ "$p" = '12 ' ] || fail "an issue with the line \"Depends on #12\" was picked: $p"
  fx_in 'upnext "$(cat "$STUB/issues.json")" "" all | jq -c "map(select(.rule != null) | [.number, .rule])"'
  [ "$(cat "$T/$CASE/run.out")" = '[[20,"the line \"Depends on #12\", not a list of issues in the form #N"]]' ] \
    || fail "an issue with the line \"Depends on #12\" is not held by a rule that quotes the line: $(cat "$T/$CASE/run.out")"
}
t_dependsside() {
  # The third waits for both: #12, P0 and so first if it did not wait, is picked only once the last of #10 and #11 has
  # landed. Each of the two is landed first in turn, so a #12 that waits for only one of them is picked first, ahead of
  # the open P2 issue, in the run where that one has landed. That two independent issues build side by side is t_only's run.
  setup "$(jq -cs . <(issue 10 2026-01-01 P2) <(issue 11 2026-01-02 P2) <(dep "$(issue 12 2026-01-03 P0)" 'Depends on: #10, #11'))"
  mkdir -p "$ST"; landed 10 > "$ST/cards.jsonl"
  drypicks; [ "$p" = "11 12 " ] || fail "with #10 landed, #12 was picked before #11 landed: $p"
  landed 11 > "$ST/cards.jsonl"
  drypicks; [ "$p" = "10 12 " ] || fail "with #11 landed, #12 was picked before #10 landed: $p"
}
t_dependscycle() {
  # A cycle: health names its issues, and an issue waiting on it is never picked.
  setup "$(jq -cs . <(dep "$(issue 3 2026-01-01)" 'Depends on: #4') <(dep "$(issue 4 2026-01-01)" 'Depends on: #3') <(dep "$(issue 5 2026-01-01)" 'Depends on: #4') \
    <(dep "$(issue 6 2026-01-01)" 'Depends on: #6'))"
  [ "$(loop health | jq -c .cycles)" = '[[3,4],[6]]' ] || fail "health does not report the cycles: $(loop health | jq -c .cycles)"
  drypicks; [ -z "$p" ] || fail "an issue in a cycle, or waiting on one, was picked: $p"
}
# The dependency guard. Bugs: a record written before the guard (no depGuard, no forced) not read as a whole record,
# or read with the guard off; with the guard on, an issue whose dependency is open picked once released from a hold and
# pinned first, or `control force` taken, or refused without naming the guard; with it off, a forced issue not picked
# while its dependency is open, an issue not forced picked, or the snapshot not saying which is forced, or its queued
# row (order, next) dropping what it waits on, so the Board draws it "ready" with no tag; a forced entry
# left in the record once its card has landed (its issue still open) or its issue has closed (never built).
# The Board's "Depends on…" (`control depends`): the issue's body on GitHub, the line pick reads. Bugs: an add not
# written as the `Depends on:` line pick reads (the snapshot then shows no wait), a second dependency on a line of its
# own instead of the same one, a remove that changes other bytes of the body (its trailing newline among them) or leaves
# an empty line; and a self-dependency, a closed or unknown issue, a cycle, a dependency added to an issue whose card
# runs, or a remove of a number the body does not name, written all the same, or refused with no reason.
# A dependency in another repository: `Depends on: other/repo#600` names that repository's #600, asked of GitHub with
# gh issue view --repo. Bug it catches (issue 605): the line was read as this repository's #600, closed here, so the
# issue was picked at once, before the other repository's issue landed.
t_fardeps() {
  setup "[$(dep "$(issue 1 2026-01-01 P1)" 'Depends on: other/repo#600 landing')]"
  echo OPEN > "$STUB/repo.other_repo.600"
  # The far state is read with the open issues (asked()), so the snapshot's pick order, not `pick --dry` on the
  # file, shows what the loop would take: nothing (this repository has no open #600).
  [ "$(loop snapshot --fresh | jq -c '[(.queue.order | map(.issue)), (.queue.waiting | map([.issue, .waitsFor])), (.open.issues | map(.dependsOn))]')" = '[[],[[1,["other/repo#600"]]],[["other/repo#600"]]]' ] \
    || fail "#1 is queued while other/repo#600 is open, or the snapshot does not say it waits on it: $(loop snapshot --fresh | jq -c '[.queue, .open.issues]')"
  # Closed: the dry pick on the open issues as asked() hands them to the loop's pick, each with its far state, takes #1.
  echo CLOSED > "$STUB/repo.other_repo.600"
  fx_in 'asked > "$STUB/asked.json"'; [ "$RC" = 0 ] || fail "asked() failed (exit $RC): $(cat "$T/$CASE/run.out")"
  p=$(loop pick --dry --issues "$STUB/asked.json" --state "$ST") && [ "$p" = 1 ] || fail "#1 was not picked once other/repo#600 closed: $p"
}
# Both repositories at once: `Depends on: #5, other/repo#7` waits on both. Bug it catches: one of the two read and the
# other dropped, so the issue is queued while one of them is still open.
t_fardepsboth() {
  setup "$(jq -cs . <(dep "$(issue 1 2026-01-01 P1)" 'Depends on: #5, other/repo#7') <(issue 5 2026-01-01 backlog))"
  loop control hold 5 >/dev/null; echo OPEN > "$STUB/repo.other_repo.7"
  waits() { loop snapshot --fresh | jq -c '[(.queue.waiting | map([.issue, .waitsFor])), (.queue.order | map(.issue))]'; }
  [ "$(waits)" = '[[[1,[5,"other/repo#7"]]],[]]' ] || fail "#1 does not wait on both #5 and other/repo#7: $(waits)"
  jq -c 'map(select(.number != 5))' "$STUB/issues.json" > "$STUB/i" && mv "$STUB/i" "$STUB/issues.json"
  [ "$(waits)" = '[[[1,["other/repo#7"]]],[]]' ] || fail "#5 closed: #1 does not still wait on other/repo#7: $(waits)"
  echo CLOSED > "$STUB/repo.other_repo.7"
  [ "$(waits)" = '[[],[1]]' ] || fail "both closed: #1 is not queued: $(waits)"
}
# A repository gh cannot read (no access, not found) counts as open: the issue waits, and Needs you names the issue,
# the line and what gh said. Bug it catches: a failed read taken as closed, so the issue is picked at once, or a wait
# nobody is told of, as the other repository's issue may be closed long ago.
t_fardepsfail() {
  setup "[$(dep "$(issue 1 2026-01-01 P1)" 'Depends on: other/repo#600')]"
  touch "$STUB/repo-fail.other_repo"
  out=$(loop snapshot --fresh) # its pick order is what the loop would take (t_fardeps)
  [ "$(jq -c '[(.queue.order | map(.issue)), (.queue.waiting | map([.issue, .waitsFor]))]' <<<"$out")" = '[[],[[1,["other/repo#600"]]]]' ] \
    || fail "#1 is queued though other/repo cannot be read, or does not wait on other/repo#600: $(jq -c .queue <<<"$out")"
  jq -e '.needsYou.farDeps == [{issue: 1, title: "title 1", ref: "other/repo#600", line: "Depends on: other/repo#600",
      reason: "GraphQL: Could not resolve to a Repository with the name '"'other/repo'"'. (repository)"}]' <<<"$out" >/dev/null \
    || fail "Needs you does not name the dependency that cannot be read: $(jq -c .needsYou.farDeps <<<"$out")"
}
# `Depends on: conveyor-belt #1993` names #1993 of the repository conveyor-belt of this repository's owner (o, as gh
# repo view gives it), as `o/conveyor-belt#1993` does: both wait while it is open and are picked once it closes. Bug it
# catches (issue 2000): the line was read as this repository's #1993, not open here, so the issue was picked at once.
# #3's `3d-tools #7` catches a name that starts with a digit read as this repository's #7 with a 3 left over, so the
# line was bad and #3 never picked, even once o/3d-tools#7 closed.
t_fardepsrepo() {
  setup "$(jq -cs . <(dep "$(issue 1 2026-01-01 P1)" 'Depends on: conveyor-belt #1993') <(dep "$(issue 2 2026-01-02 P1)" 'Depends on: o/conveyor-belt#1993') \
    <(dep "$(issue 3 2026-01-03 P1)" 'Depends on: 3d-tools #7'))"
  echo OPEN > "$STUB/repo.o_conveyor-belt.1993"; echo OPEN > "$STUB/repo.o_3d-tools.7"
  q() { loop snapshot --fresh | jq -c '[(.queue.order | map(.issue)), (.queue.waiting | map([.issue, .waitsFor]))]'; }
  [ "$(q)" = '[[],[[1,["conveyor-belt #1993"]],[2,["o/conveyor-belt#1993"]],[3,["3d-tools #7"]]]]' ] \
    || fail "with o/conveyor-belt#1993 and o/3d-tools#7 open, #1 (conveyor-belt #1993), #2 (o/conveyor-belt#1993) or #3 (3d-tools #7) is queued, or does not wait on it: $(q)"
  echo CLOSED > "$STUB/repo.o_conveyor-belt.1993"; echo CLOSED > "$STUB/repo.o_3d-tools.7"
  [ "$(q)" = '[[1,2,3],[]]' ] || fail "o/conveyor-belt#1993 and o/3d-tools#7 closed: #1, #2 and #3 are not all queued: $(q)"
}
# The owner of `conveyor-belt #1993` cannot be read: the issue waits, and Needs you names the issue, the line and why.
# Bug it catches: a failed read taken as closed, so the issue is picked at once, or a wait nobody is told of.
t_fardepsrepofail() {
  setup "[$(dep "$(issue 1 2026-01-01 P1)" 'Depends on: conveyor-belt #1993')]"
  touch "$STUB/owner-fail"
  out=$(loop snapshot --fresh)
  [ "$(jq -c '[(.queue.order | map(.issue)), (.queue.waiting | map([.issue, .waitsFor]))]' <<<"$out")" = '[[],[[1,["conveyor-belt #1993"]]]]' ] \
    || fail "#1 is queued though the owner of conveyor-belt cannot be read, or does not wait on conveyor-belt #1993: $(jq -c .queue <<<"$out")"
  jq -e '.needsYou.farDeps == [{issue: 1, title: "title 1", ref: "conveyor-belt #1993", line: "Depends on: conveyor-belt #1993",
      reason: "this repository'"'"'s owner could not be read (gh repo view): HTTP 502: Bad Gateway"}]' <<<"$out" >/dev/null \
    || fail "Needs you does not name the dependency whose owner cannot be read: $(jq -c .needsYou.farDeps <<<"$out")"
}
t_dependsedit() {
  local orig=$'Fix the thing.\n\nIt says more.\n' b
  setup "$(jq -cs --arg b "$orig" '.[0].body = $b' <(issue 12 2026-01-01) <(issue 7 2026-01-01) <(issue 9 2026-01-01) <(dep "$(issue 5 2026-01-01)" 'Depends on: #12') <(issue 3 2026-01-01))"
  echo '[{"number":40}]' > "$STUB/closed-issues.json"
  ghedits
  body() { jq -j --argjson n "$1" '.[] | select(.number == $n) | .body' "$STUB/issues.json"; echo .; }
  is() { b=$(body 12); [ "${b%.}" = "$1" ] || fail "$2: the body of #12 is $(jq -c '.[] | select(.number == 12) | .body' "$STUB/issues.json")"; }
  out=$(loop control depends 12 add 7 2>&1) && grep -q '#12 now waits on #7' <<<"$out" || fail "depends 12 add 7: $out"
  is "${orig}Depends on: #7"$'\n' "add 7 did not append the line"
  loop snapshot --fresh | jq -e '.queue.waiting | any(.issue == 12 and .waitsFor == [7])' >/dev/null || fail "the line added is not the one pick reads: #12 does not wait on #7"
  loop control depends 12 add 9 >/dev/null 2>&1; is "${orig}Depends on: #7, #9"$'\n' "a second dependency did not extend the same line"
  loop control depends 12 remove 7 >/dev/null 2>&1; is "${orig}Depends on: #9"$'\n' "remove 7 left the line wrong"
  out=$(loop control depends 12 remove 9 2>&1) && grep -q '#12 no longer depends on #9' <<<"$out" || fail "depends 12 remove 9: $out"
  is "$orig" "removing the last dependency did not give the body back byte for byte"
  # Refused, each with its reason, and nothing written.
  printf '%s\n' '{"card":"c1-3","issue":3,"step":"picked","time":"2026-11-01T00:00:00Z","tokens":{"claude":0,"codex":0},"result":"","sha":"","reason":""}' >> "$ST/cards.jsonl"
  cp "$STUB/issues.json" "$STUB/before.json"; : > "$STUB/edits"
  for c in '12 add 12|#12 cannot depend on itself' '12 add 40|#40 is not an open issue of this project' '12 add 99|#99 is not an open issue of this project' \
      '12 add 5|would make a dependency cycle (#5, #12)' '3 add 7|#3: its card is already running; the dependency would not stop it' \
      '12 remove 7|#12 has no Depends on: line naming #7' '40 remove 7|#40 is not an open issue of this project' '12 add|usage:' '12 drop 7|usage:'; do
    # shellcheck disable=SC2086
    out=$(loop control depends ${c%%|*} 2>&1); [ $? = 2 ] && grep -qF "${c#*|}" <<<"$out" || fail "depends ${c%%|*} was not refused with \"${c#*|}\": $out"
  done
  cmp -s "$STUB/issues.json" "$STUB/before.json" && [ ! -s "$STUB/edits" ] || fail "a refused change was written: $(cat "$STUB/edits")"
  # A card of the issue that ended (here, blocked) is not running: the dependency is added.
  printf '%s\n' '{"card":"c1-3","issue":3,"step":"blocked","time":"2026-11-01T00:01:00Z","tokens":{"claude":0,"codex":0},"result":"blocked","sha":"","reason":"x"}' >> "$ST/cards.jsonl"
  loop control depends 3 add 7 >/dev/null 2>&1 && [ "$(body 3)" = $'body of 3\nDepends on: #7.' ] || fail "an issue whose card ended was refused: $(body 3)"
  # Removing #7 leaves another repository's o/r#7 and r #7 on the line (bugs: issue 605, it was cut to "o/r"; issue
  # 2000, "r #7" was cut to "r").
  jq -c 'map(if .number == 3 then .body += ", o/r#7, r #7" else . end)' "$STUB/issues.json" > "$STUB/i" && mv "$STUB/i" "$STUB/issues.json"
  loop control depends 3 remove 7 >/dev/null 2>&1 && [ "$(body 3)" = $'body of 3\nDepends on: o/r#7, r #7.' ] || fail "removing #7 changed o/r#7 or r #7: $(body 3)"
}
# Bug it catches (#2621, review E3): add put ", #7" at the end of a last Depends on: line of one card id, a line the
# pick then refuses, so #12 was held on it after both had landed. add writes its own line, and extends that one next.
t_dependsaddcard() {
  local c=c20261202T123937-main-0 b
  setup "$(jq -cs --arg c "$c" '.[0].body = "Do it.\nDepends on: \($c)"' <(issue 12 2026-01-01) <(issue 7 2026-01-01) <(issue 9 2026-01-01))"
  ghedits
  for b in "7|Do it."$'\n'"Depends on: $c"$'\n'"Depends on: #7" "9|Do it."$'\n'"Depends on: $c"$'\n'"Depends on: #7, #9"; do
    loop control depends 12 add "${b%%|*}" >/dev/null 2>&1 && [ "$(jq -r '.[] | select(.number == 12) | .body' "$STUB/issues.json")" = "${b#*|}" ] \
      || fail "control depends 12 add ${b%%|*} did not give the body \"${b#*|}\": $(jq -c '.[] | select(.number == 12) | .body' "$STUB/issues.json")"
  done
}
# The loop's own issue list (ISSUES) beside the feed's copy (#2005). GitHub's #5 now reads "Depends on: #12"; the
# loop's list, from before the edit, still has "Depends on: 12". stalefeed builds the snapshot with the feed folder
# given its copy of GitHub's list (older than ISSUES) or none, as after a failed read, and prints #5's rule holds.
stalefeed() { # <keep the feed's issues file: 1 or ''>
  setup "$(jq -cs . <(issue 12 2026-01-01) <(dep "$(issue 5 2026-01-01)" 'Depends on: #12'))"
  local g=$T/$CASE/feed; mkdir -p "$g"
  if [ -n "$1" ]; then cp "$STUB/issues.json" "$g/issues"; touch -t 202601010000 "$g/issues"; fi
  jq -c 'map(if .number == 5 then .body = "body\nDepends on: 12" else . end)' "$STUB/issues.json" > "$ST/issues.json"
  local out; out=$(CONVEYOR_GITHUB=$g loop snapshot --fresh) || { echo "$out"; return 1; }
  jq -c '[.open.held // [] | .[] | select(.issue == 5) | .reasons[] | select(.kind == "rule") | .rule]' <<<"$out"
}
t_depsstalefeed() {
  # Bug it catches: with no feed copy (a failed read deleted it) ISSUES was taken however old, so #5 stayed held on the
  # line its owner had fixed on GitHub, with no word that the issues could not be read.
  local r; r=$(stalefeed '') || fail "the snapshot with no feed issues file failed: $r"
  [ "$r" = '[]' ] || fail "with no feed issues file, the old ISSUES copy still holds #5 on its old Depends on: line: $r"
}
t_depsnewissues() {
  # ISSUES newer than a feed copy is still read (a new issue shows at the loop's next pick): the fix keeps that.
  local r; r=$(stalefeed 1) || fail "the snapshot with an older feed issues file failed: $r"
  [ "$r" = '["the line \"Depends on: 12\", not a list of issues in the form #N"]' ] || fail "ISSUES, newer than the feed's issues file, was not read: $r"
}
t_depguard() {
  setup "$(jq -cs . <(issue 2 2026-01-01 P2) <(dep "$(issue 3 2026-01-02 P1)" 'Depends on: #2') \
    <(dep "$(issue 4 2026-01-03 P1)" 'Depends on: #2') <(dep "$(issue 5 2026-01-04 P1)" 'Depends on: #2'))"
  C=$ST/control.json; ctl() { loop control "$@" 2>&1; }
  [ "$(jq 'has("depGuard") or has("forced")' "$C")" = false ] || fail "the case's record is not one written before the guard: $(cat "$C")"
  [ "$(ctl | jq -c '[.depGuard, .forced]')" = '[true,[]]' ] && [ "$(loop health | jq -r .state)" = running ] \
    || fail "a record without the guard does not read whole with the guard on: $(ctl) $(loop health | jq -r .state)"
  for bad in 'dep-guard' 'dep-guard maybe' 'dep-guard on off' 'force' 'force x' 'force 3 4'; do
    # shellcheck disable=SC2086
    out=$(ctl $bad); [ $? = 2 ] && [ "$(jq 'has("depGuard")' "$C")" = false ] || fail "control $bad was not refused with nothing changed: $out"
  done
  # On: #3, released from a hold and pinned first, waits for #2 (held); force is refused, naming the guard.
  ctl hold 2 3 >/dev/null; ctl release 3 >/dev/null; ctl order 3 >/dev/null
  out=$(ctl force 3); [ $? = 2 ] && grep -q 'dependency guard is on' <<<"$out" && [ "$(ctl | jq -c .forced)" = '[]' ] || fail "control force with the guard on: $out"
  drypicks; [ -z "$p" ] || fail "with the guard on, an issue whose dependency is open was picked: $p"
  # Off: #3 forced is picked; #4 and #5, not forced, still wait.
  [ "$(ctlrec dep-guard off | jq .depGuard)" = false ] && [ "$(ctlrec force 3 | jq -c .forced)" = '[3]' ] || fail "the guard off and #3 forced: $(cat "$C")"
  out=$(loop snapshot --fresh)
  [ "$(jq -c '[(.queue.order | map(.issue)), (.queue.waiting | map([.issue, .forced]))]' <<<"$out")" = '[[3],[[3,true],[4,false],[5,false]]]' ] \
    || fail "the snapshot does not queue the forced issue, or does not say it is forced: $(jq -c .queue <<<"$out")"
  # Queued, the forced issue keeps what it waits on (Next up and Control tag it by them), in order and in next alike.
  [ "$(jq -c '[.queue.order, .queue.next] | map(map([.issue, .forced, .waitsFor]))' <<<"$out")" = '[[[3,true,[2]]],[[3,true,[2]]]]' ] \
    || fail "the queued forced issue lost what it waits on: $(jq -c .queue <<<"$out")"
  drypicks; [ "$p" = "3 " ] || fail "with the guard off, the forced issue was not picked, or one not forced was: $p"
  # #3's card landed (drypicks' landed line) and its issue closed; #4's card landed with its issue still open; #5
  # closed without a card: each leaves forced at the next read of the open issues (adopt(), as the snapshot reads them).
  ctl force 4 >/dev/null; ctl force 5 >/dev/null; landed 4 >> "$ST/cards.jsonl"
  jq -c 'map(select(.number != 3 and .number != 5))' "$STUB/issues.json" > "$STUB/issues.new" && mv "$STUB/issues.new" "$STUB/issues.json"
  # shellcheck disable=SC2333 # the read of the open issues between the two reads of the control record rewrites it
  [ "$(jq -c .forced "$C")" = '[3,4,5]' ] && readopen && [ "$(jq -c .forced "$C")" = '[]' ] \
    || fail "a forced issue that landed, or whose issue closed, is still forced: $(cat "$C")"
}
# Bug: the snapshot's Held list (queue.holding) dropped forced, so the Board hid Start now on a held issue that
# `control force` sent past its open dependency, while `control now` takes it. One held and not forced has no forced.
t_depguardheld() {
  setup "$(jq -cs . <(issue 2 2026-01-01 P2) <(dep "$(issue 3 2026-01-02 P1)" 'Depends on: #2') <(dep "$(issue 4 2026-01-03 P1)" 'Depends on: #2'))"
  local out
  ctl() { loop control "$@" 2>&1; }
  ctl dep-guard off >/dev/null && ctl hold 3 4 >/dev/null && [ "$(ctlrec force 3 | jq -c '[.forced, .held]')" = '[[3],[3,4]]' ] \
    || fail "the guard off, #3 and #4 held and #3 forced: $(cat "$ST/control.json")"
  out=$(loop snapshot --fresh)
  [ "$(jq -c '.queue.holding | map([.issue, .forced, .waitsFor])' <<<"$out")" = '[[3,true,[2]],[4,null,[2]]]' ] \
    || fail "the held issue forced past #2 is not forced in the snapshot's holding, or the one not forced is: $(jq -c .queue.holding <<<"$out")"
}
# Bug (#1359): a pinned issue (control order) stayed in the record's order for ever after its issue closed or its card
# landed, so the Rules tab listed a finished issue as pinned. adopt() takes it out, as it does a forced one, and changes
# nothing when the open issues could not be listed (no text at all is what a failed gh read gives). A closed issue
# newer than every open one is the exception: see t_adoptpinnew.
t_adoptorder() {
  setup "$(jq -cs . <(issue 1 2026-01-01 P1) <(issue 2 2026-01-02 P1) <(issue 3 2026-01-03 P1))"
  C=$ST/control.json; ctl() { loop control "$@" 2>&1; }
  ctl order 1 2 >/dev/null
  fx_in 'locked adopt ""'; [ "$RC" != 0 ] && [ "$(jq -c .order "$C")" = '[1,2]' ] || fail "with no list of open issues, the pins changed: $(cat "$C")"
  jq -c 'map(select(.number != 2))' "$STUB/issues.json" > "$STUB/issues.new" && mv "$STUB/issues.new" "$STUB/issues.json"
  readopen; [ "$(jq -c .order "$C")" = '[1]' ] || fail "the pin of a closed issue is still in order: $(cat "$C")"
  landed 1 >> "$ST/cards.jsonl"
  readopen; [ "$(jq -c .order "$C")" = '[]' ] || fail "the pin of an issue whose card landed is still in order: $(cat "$C")"
}
# Bug (#1558): the pin of an issue filed after the open list was read (#9, above every number in it) was dropped at the
# next adopt as if it were closed, so the issue waited behind the rest. It stays, also when the list is empty (the
# first issue filed in an empty queue); a pin inside the list's range that is not open (#2) still goes.
t_adoptpinnew() {
  setup "$(jq -cs . <(issue 1 2026-01-01 P1) <(issue 4 2026-01-04 P1))"
  C=$ST/control.json; ctl() { loop control "$@" 2>&1; }
  ctl order 2 9 >/dev/null
  readopen; [ "$(jq -c .order "$C")" = '[9]' ] || fail "order 2 9 with #1 and #4 open: the pin of the closed #2 stayed or that of the newer #9 went: $(cat "$C")"
  fx_in 'locked adopt "[]"'
  [ "$RC" = 0 ] && [ "$(jq -c .order "$C")" = '[9]' ] || fail "an empty list of open issues dropped the pin of #9, filed after it was read (exit $RC): $(cat "$C")"
  landed 9 >> "$ST/cards.jsonl"
  readopen; [ "$(jq -c .order "$C")" = '[]' ] || fail "the pin of #9, whose card landed, is still in order: $(cat "$C")"
}
# Bugs: an issue that depends on #50 is picked while a follow-up filed from #50, or one filed from that
# follow-up, is open (held here: one kept off the belt is still waited for), or not picked once each is closed (a
# withdrawn one too); the snapshot does not name the open follow-ups in waitsFor; an issue with no Depends on line
# waits for any of it. The case checks what is picked, not what lands: it asks the dry pick (drypicks()).
depfu() { issue "$1" 2026-01-01 conveyor-followup P1 | jq -c --arg p "$2" '.body = "Follow-up to #\($p) (Conveyor card c0-\($p)): a finding\nFollow-up depth: 1"'; } # <number> <issue it follows>
t_followdeps() {
  setup "$(jq -cs . <(dep "$(issue 60 2026-01-01 P0)" 'Depends on: #50') <(depfu 100101 50) <(depfu 100102 50) <(issue 70 2026-01-02 P2))"
  mkdir -p "$ST"; landed 50 '[100101,100102]' > "$ST/cards.jsonl"
  loop control hold 100101 100102 >/dev/null
  out=$(loop snapshot --fresh)
  [ "$(jq -c '.queue.waiting | map([.issue, .waitsFor])' <<<"$out")" = '[[60,[100101,100102]]]' ] \
    || fail "waitsFor does not name the open follow-ups of the dependency: $(jq -c .queue <<<"$out")"
  # The Board's × (control depends remove) takes what the issue's own line names (open.issues dependsOn), #50, which
  # waitsFor leaves out; a × built from waitsFor sends removals the host refuses.
  [ "$(jq -c '.open.issues | map(select(.issue == 60 or .issue == 70) | [.issue, .dependsOn])' <<<"$out")" = '[[60,[50]],[70,[]]]' ] \
    || fail "open.issues does not carry the numbers each issue's Depends on: line names: $(jq -c .open.issues <<<"$out")"
  drypicks; [ "$p" = "70 " ] || fail "#60 picked while #50's follow-ups are open, or #70 not picked: $p"
  # #100101 closes: #100102 still holds #60. #100102 has landed with a follow-up of its own, #100103: it holds #60 too.
  jq -cs . <(dep "$(issue 60 2026-01-01 P0)" 'Depends on: #50') <(depfu 100102 50) <(depfu 100103 100102) > "$STUB/issues.json"
  drypicks; [ -z "$p" ] || fail "#60 picked while #100102 is open: $p"
  jq -c '.card = "c1-100102"' <(landed 100102 '[100103]') >> "$ST/cards.jsonl"; loop control hold 100103 >/dev/null
  jq -c 'map(select(.number != 100102))' "$STUB/issues.json" > "$STUB/issues.new" && mv "$STUB/issues.new" "$STUB/issues.json"
  [ "$(loop snapshot --fresh | jq -c '.queue.waiting | map([.issue, .waitsFor])')" = '[[60,[100103]]]' ] \
    || fail "waitsFor does not name the follow-up of a follow-up: $(loop snapshot --fresh | jq -c .queue)"
  drypicks; [ -z "$p" ] || fail "#60 picked while #100102's follow-up #100103 is open: $p"
  # Bug: the rule Follow-up depth lowered to 1 cut the wait read (ups() of DEPS) to one level, so #100103, two levels
  # below #50 and filed under the higher rule, left the wait list and #60 was picked before it landed.
  loop control rules followupdepth=1 >/dev/null || fail "control rules followupdepth=1 was refused"
  [ "$(loop snapshot --fresh | jq -c '.queue.waiting | map([.issue, .waitsFor])')" = '[[60,[100103]]]' ] \
    || fail "with followupdepth=1, waitsFor does not name #100103, two levels below #50: $(loop snapshot --fresh | jq -c .queue)"
  drypicks; [ -z "$p" ] || fail "with followupdepth=1, #60 picked while #100103, two levels below #50, is open: $p"
  # Bug: a wait read of a fixed number of levels (three, the default rule) missed a follow-up four levels below #50,
  # filed under followupdepth=5: #100103 landed with #100104, which landed with #100105, still open and held.
  loop control rules followupdepth=5 >/dev/null || fail "control rules followupdepth=5 was refused"
  jq -c '.card = "c1-100103"' <(landed 100103 '[100104]') >> "$ST/cards.jsonl"
  jq -c '.card = "c1-100104"' <(landed 100104 '[100105]') >> "$ST/cards.jsonl"; loop control hold 100105 >/dev/null
  jq -cs . <(dep "$(issue 60 2026-01-01 P0)" 'Depends on: #50') <(depfu 100105 100104) > "$STUB/issues.json"
  [ "$(loop snapshot --fresh | jq -c '.queue.waiting | map([.issue, .waitsFor])')" = '[[60,[100105]]]' ] \
    || fail "with followupdepth=5, waitsFor does not name #100105, four levels below #50: $(loop snapshot --fresh | jq -c .queue)"
  drypicks; [ -z "$p" ] || fail "with followupdepth=5, #60 picked while #100105, four levels below #50, is open: $p"
  # #100105 is withdrawn (closed as not planned): nothing holds #60 now, and it is picked.
  echo "[$(dep "$(issue 60 2026-01-01 P0)" 'Depends on: #50')]" > "$STUB/issues.json"
  drypicks; [ "$p" = "60 " ] || fail "#60 not picked once every follow-up closed: $p"
}
# A dependency whose card landed and was not pushed (push off: its issue stays open until the push). Bug (issue 356):
# its issue being open held every issue that depends on it, though its change is on the main they are built from, so
# the queue showed "Waits for #N" and the belt sat empty until the push. One case a fixture: #80 open, #81 depends on it.
landdeps() { # <#80's card lines after its picked line, as jq -c objects>
  deps_setup "$(jq -cs . <(issue 80 2026-01-01 P2) <(dep "$(issue 81 2026-01-02 P2)" 'Depends on: #80'))"
  mkdir -p "$ST"; jq -cn --arg c c0-80 '{card: $c, issue: 80, step: "picked", time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""}' > "$ST/cards.jsonl"
  printf '%s\n' "$@" >> "$ST/cards.jsonl"
  pick=$(loop pick --dry --issues "$STUB/issues.json" --state "$ST" 2>&1); snap=$(loop snapshot --fresh); waits=$(jq -c '[.queue.order, .queue.waiting] | map(map([.issue, (.waitsFor // [])]))' <<<"$snap")
}
t_depslanded() {
  # #80's card has its landed line and no pushed line: #81 is picked, and the queue shows it next, waiting on nothing.
  landdeps "$(landed 80)"
  [ "$pick" = 81 ] || fail "#81 is not picked while #80's card has landed, not pushed, and #80 is open: $pick"
  [ "$waits" = '[[[81,[]]],[]]' ] || fail "the snapshot has #81 waiting on #80, which has landed: $waits"
}
t_depsblocked() {
  # #80's card is blocked (it never landed), #80 open: #81 still waits on it.
  landdeps "$(landed 80 | jq -c '.step = "blocked" | .reason = "tests failed"')"
  [ -z "$pick" ] || fail "#81 was picked while #80's card is blocked and #80 is open: $pick"
  [ "$waits" = '[[],[[81,[80]]]]' ] || fail "the snapshot does not have #81 waiting on #80, whose card is blocked: $waits"
  # Bug (issue 439): the wait named #80 only, not why #80 does not move.
  local on; on=$(jq -c '.queue.waiting[0].waitsOn' <<<"$snap")
  [ "$on" = '[{"issue":80,"state":"blocked"}]' ] || fail "the snapshot does not say #80, which #81 waits on, is blocked: $on"
}
# Bug (#1677): a dependency's card was shut, so no turn picks the dependency and nothing will build it, but #81 read as
# a plain wait for it, with nothing in Needs you, for days. The shut dependency is named as such and Needs you lists the
# wait. One case a fixture: #81 depends on #80; the card of <issue> (picked, then blocked) is the shut one.
shutfix() { # <issues json> <issue of the card>
  setup "$1"; mkdir -p "$ST"
  jq -cn --argjson n "$2" '{card: "c0-\($n)", issue: $n, step: "picked", time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""}
    | ., (.step = "blocked" | .time = "2026-11-01T00:10:00Z" | .result = "blocked" | .reason = "tests failed")' > "$ST/cards.jsonl"
}
t_depsshut() {
  local out on ny
  shutfix "$(jq -cs . <(issue 80 2026-01-01 P2) <(dep "$(issue 81 2026-01-02 P2)" 'Depends on: #80'))" 80
  out=$(loop shut 80 2>&1) || fail "shut 80, of the blocked card of the open #80, exited non-zero: $out"
  snap=$(loop snapshot --fresh)
  on=$(jq -c '.queue.waiting | map([.issue, .waitsOn])' <<<"$snap")
  [ "$on" = '[[81,[{"issue":80,"state":"shut"}]]]' ] || fail "after shut 80, the snapshot does not say #80, which #81 waits on, is shut: $on"
  ny=$(jq -c '.needsYou.shutDeps | map({issue, title, dependency, card, reason, since: (.since | type)})' <<<"$snap")
  [ "$ny" = '[{"issue":81,"title":"title 81","dependency":80,"card":"c0-80","reason":"#81 waits for #80, but the owner shut its card c0-80, so no card builds #80. Run conveyor.sh retry 80 to build it, or remove #80 from the Depends on: line of #81.","since":"string"}]' ] \
    || fail "after shut 80, Needs you does not list #81's wait on #80 as one that cannot end: $ny"
  # Bug: #81 forced past its wait (dependency guard off, control force 81) is picked all the same, yet Needs you still
  # told the owner its wait cannot end.
  loop control dep-guard off >/dev/null && loop control force 81 >/dev/null || fail "control dep-guard off, then force 81, failed"
  snap=$(loop snapshot --fresh)
  [ "$(jq -c '[(.queue.order | map(.issue)), .needsYou.shutDeps]' <<<"$snap")" = '[[81],[]]' ] \
    || fail "after dep-guard off and force 81, #81 is not in the pick order, or Needs you still lists its wait on the shut #80: $(jq -c '[.queue, .needsYou.shutDeps]' <<<"$snap")"
}
# The engine shut the card (shut() engine, as privshut() does: a closed line with ENGSHUT), and the shut one is an open
# follow-up of #80, which #81 waits on though its Depends on: line names only #80. Bugs: a card the engine shut was not
# read as shut; the alert told the owner to remove #100101 from a line that does not name it.
t_depsshutengine() {
  local ny
  shutfix "$(jq -cs . <(dep "$(issue 81 2026-01-02 P2)" 'Depends on: #80') <(depfu 100101 80))" 100101
  { landed 80 '[100101]'; jq -cn '{card: "c0-100101", issue: 100101, step: "closed", time: "2026-11-01T00:20:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "shut by the engine"}'; } >> "$ST/cards.jsonl"
  ny=$(loop snapshot --fresh | jq -c '.needsYou.shutDeps | map({issue, dependency, card, reason})')
  [ "$ny" = '[{"issue":81,"dependency":100101,"card":"c0-100101","reason":"#81 waits for #100101, an open follow-up of a dependency on its Depends on: line, but the engine shut its card c0-100101, so no card builds #100101. Run conveyor.sh retry 100101 to build it, or close #100101."}]' ] \
    || fail "with the card of #80's follow-up #100101 shut by the engine, Needs you does not list #81's wait on it, or names a line that does not hold it: $ny"
}
# What a waiting issue waits on, with no card of it (issue 439). Bug: the snapshot named #80 only, so a queue of
# waiting issues did not say whether #80 is held or only queued. One case a fixture: #80 open, #81 depends on it.
depstate() { # <control args, or none>
  deps_setup "$(jq -cs . <(issue 80 2026-01-01 P2) <(dep "$(issue 81 2026-01-02 P2)" 'Depends on: #80'))"; mkdir -p "$ST"
  [ $# = 0 ] || loop control "$@" >/dev/null
  loop snapshot | jq -c '.queue.waiting | map([.issue, .waitsOn])'
}
t_depsheld() {
  local s; s=$(depstate hold 80)
  [ "$s" = '[[81,[{"issue":80,"state":"held"}]]]' ] || fail "the snapshot does not say #80, which #81 waits on, is held: $s"
}
t_depsqueued() {
  local s; s=$(depstate)
  [ "$s" = '[[81,[{"issue":80,"state":"queued"}]]]' ] || fail "the snapshot does not say #80, which #81 waits on, is queued (not picked, not held): $s"
}
t_depsrepushed() {
  # #80's first card landed, a second card for #80 blocked, then a push-now wrote the first card's pushed line. Bug: that
  # later line made the old card newest again, so #81 was picked though #80's newest card is blocked.
  local c1='{card: "c1-80", issue: 80, time: "2026-11-02T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""}'
  landdeps "$(landed 80)" "$(jq -cn "$c1 + {step: \"picked\"}")" "$(jq -cn "$c1 + {step: \"blocked\", reason: \"tests failed\"}")" \
    "$(landed 80 | jq -c '.step = "pushed"')"
  [ -z "$pick" ] || fail "#81 was picked while #80's newest card is blocked (an older card's pushed line came after it): $pick"
  [ "$waits" = '[[],[[81,[80]]]]' ] || fail "the snapshot does not have #81 waiting on #80, whose newest card is blocked: $waits"
}
t_followdepscycle() {
  # A cycle through a follow-up: #60 depends on #50, whose follow-up #100101 depends on #60. Health names it, and a run
  # limited to #60 says so at its start and ends instead of polling for it forever.
  deps_setup "$(jq -cs . <(dep "$(issue 60 2026-01-01 P0)" 'Depends on: #50') <(depfu 100101 50 | jq -c '.body += "\nDepends on: #60"'))"
  mkdir -p "$ST"; landed 50 '[100101]' > "$ST/cards.jsonl"
  [ "$(loop health | jq -c .cycles)" = '[[60,100101]]' ] || fail "health does not report a cycle through a follow-up: $(loop health | jq -c .cycles)"
  # loop: only a run shows it ends instead of polling; one that polls forever ends at its own time limit (exit 124).
  tune '.tunables.poll = 1'; CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards timeout "$(loadlimit 60)" bash "$SRC/conveyor.sh" run --only 60 1 > "$STUB/cyc.out" 2>&1
  [ $? != 124 ] || fail "a run limited to an issue in a cycle through a follow-up polls forever: $(cat "$STUB/cyc.out")"
  grep -q '#60 is in a dependency cycle' "$STUB/cyc.out" || fail "a run limited to an issue in a cycle through a follow-up does not say so: $(cat "$STUB/cyc.out")"
  [ "$(order)" = "landed:50 " ] || fail "an issue in a cycle through a follow-up was picked: $(order)"
}
# "File as issue" on a declined finding (declinedbuild(), followups.sh). Bugs: the issue filed for a finding whose source
# issue is open (its card not landed) has no `Depends on` line, so it is picked at once, built on main without the
# code the finding is about, and blocked with no change; a finding whose source is closed waits on it all the same;
# a source whose state cannot be read is not waited on.
t_declineddeps() {
  local id body
  setup "[$(issue 7 2026-01-01 P2)]"
  echo OPEN > "$STUB/state.7"; : > "$STUB/state.9" # #7 open; #9's state reads empty: unknown. #8 reads CLOSED.
  for n in 7 8 9; do loop declined add "c1-$n" "$n" judge 'no proof' "[P2] f$n.txt:1 a nit" || fail "the finding of #$n was not declined"; done
  for n in 7 8 9; do
    id=$(jq -r --argjson n "$n" 'select(.issue == $n) | .id' "$ST/declined.jsonl")
    loop declined build "$id" >/dev/null || fail "build this of #$n's finding failed"
  done
  body() { jq -r --arg t "[P2] f$1.txt:1 a nit" 'select(.title == $t) | .body' "$STUB/filed"; }
  [[ $(body 7) == *$'\n\nDepends on: #7' ]] || fail "the finding of the open #7 was filed with no Depends on line at its end: $(body 7)"
  ! grep -q 'Depends on' <<<"$(body 8)" || fail "the finding of the closed #8 was filed waiting on it: $(body 8)"
  [[ $(body 9) == *$'\n\nDepends on: #9' ]] || fail "the finding of #9, whose state could not be read, was filed with no Depends on line: $(body 9)"
  # Pick does not take the new issue (#100101) while #7 is open (held here, so the pick has nothing else to take).
  loop control hold 7 >/dev/null; jq -c 'select(.number == 100101)' "$STUB/filed" | jq -cs '$i + .' --argjson i "$(cat "$STUB/issues.json")" > "$STUB/issues.new" \
    && mv "$STUB/issues.new" "$STUB/issues.json"
  drypicks; [ -z "$p" ] || fail "the issue filed from the open #7's finding was picked: $p"
  [ "$(loop snapshot --fresh | jq -c '.queue.waiting | map([.issue, .waitsFor])')" = '[[100101,[7]]]' ] || fail "the filed issue is not shown waiting on #7: $(loop snapshot --fresh | jq -c .queue)"
}
t_only() {
  deps_setup "$(jq -cs . <(issue 21 2026-01-01 P2) <(issue 22 2026-01-02 P2) <(issue 23 2026-01-03 P2) <(dep "$(issue 26 2026-01-06 P0)" 'Depends on: #21'))"
  # Three issues free to build and a limit of two, so a loop that builds past the limit builds three at once, and one
  # that does not build independent issues side by side builds one. #21 to
  # #23 each wait for two to have come before counting (or for the stub folder to go: the test's end), so a loaded
  # machine that starts or runs cards slowly still shows two side by side: a here.<n> mark is never removed, so one that
  # is paused while the other finishes still sees both; a loop that builds one at a time never reaches two. The first
  # to count does so before either has removed its in.<n> mark, so it counts both. Only #21, which #26 waits on, has to
  # land: the other builds change nothing, so those cards end after their build (blocked: no change to review).
  echo 'n=${PWD##*-}; mkdir "$STUB/in.$n" "$STUB/here.$n"; while [ -d "$STUB" ]; do [ "$n" -gt 23 ] || [ "$(ls -d "$STUB"/here.* | wc -l)" -ge 2 ] && break; sleep 0.1; done
    ls -d "$STUB"/in.* | wc -l >> "$STUB/conc"; rmdir "$STUB/in.$n"; [ "$n" != 21 ] || echo x > "f$n.txt"' > "$STUB/build"
  # loop: only a run shows two cards built side by side under its limit, and #26 started only after #21's card landed
  out=$(tune '.tunables.poll = 1'; loop run --only 21,22,23,26 2) || fail "run exited non-zero: $out"
  [ "$(st 'select(.step == "landed" or .step == "blocked") | "\(.issue):\(.step)"' | sort -n | tr '\n' ' ')" = "21:landed 22:blocked 23:blocked 26:blocked " ] \
    || fail "the run did not build all four: $(order) $out"
  [ "$(sort -n "$STUB/conc" | tail -1)" = 2 ] || fail "not two at once, or more: $(cat "$STUB/conc")"
  [ "$(order | grep -oE '(landed:21|picked:26)' | tr '\n' ' ')" = "landed:21 picked:26 " ] || fail "#26 was picked before #21 landed: $(order)"
}
t_onlyheld() {
  # A listed issue that depends on an issue outside the list is reported at the start, not silently skipped. A held
  # listed issue is neither landed, closed nor blocked: the run waits for its release, then builds it. Each build
  # changes nothing, so its card ends after it (blocked: no change to review): the case reads what is built, not
  # what lands.
  deps_setup "$(jq -cs . <(issue 30 2026-01-01 backlog) <(dep "$(issue 31 2026-01-01)" 'Depends on: #30') <(issue 33 2026-01-01))"
  loop control hold 33 >/dev/null; echo : > "$STUB/build"
  # loop: only a run shows it polling on across turns while a listed issue is held or waits, then building it
  tune '.tunables.poll = 1'; watchturns; loop run --only 31,32,33 4 > "$STUB/only.out" 2>&1 & pid=$!
  said() { grep -q '#31 depends on #30, outside this run' "$STUB/only.out" && grep -q '#33 is held: the run waits until it is released' "$STUB/only.out" && grep -q '#32 is not open' "$STUB/only.out"; }
  until said || ! kill -0 $pid 2>/dev/null; do sleep 0.1; done # its three lines, or the run's end
  ! kill -0 $pid 2>/dev/null || turns 2 # then a whole turn of the loop with nothing built
  out=$(cat "$STUB/only.out")
  grep -q '#31 depends on #30, outside this run' <<<"$out" && grep -q '#33 is held: the run waits until it is released' <<<"$out" && grep -q '#32 is not open' <<<"$out" \
    || fail "the start of the run does not report the listed issues it will not build: $out"
  kill -0 $pid 2>/dev/null && [ ! -s "$ST/cards.jsonl" ] || fail "the run ended, or built, with #33 held and #31 waiting: $out $(order)"
  loop control release 33 >/dev/null
  until [ -n "$(st 'select(.issue == 33 and .step == "blocked")')" ] || ! kill -0 $pid 2>/dev/null; do sleep 0.1; done
  kill -0 $pid 2>/dev/null || fail "the run ended once the held #33 was built, with #31 still waiting on #30: $(cat "$STUB/only.out")"
  jq -c 'map(select(.number != 30))' "$STUB/issues.json" > "$STUB/issues.new" && mv "$STUB/issues.new" "$STUB/issues.json"
  wait $pid || fail "the run exited non-zero: $(cat "$STUB/only.out")"
  [ "$(st 'select(.step == "build") | .issue' | sort -n | tr '\n' ' ')" = "31 33 " ] || fail "the run did not build the released and the cleared issue: $(order)"
}
# The same-file check before a pick (overlap(), pick.sh). #1's card is on the belt (picked, not ended) and changes
# upnext() in conveyor/lib/pick.sh; #2 (P0) names the same function in the same file, #3 only the folder, #4 only
# README.md. The judgement is CONVEYOR_OVERLAP_CMD (<command>): it is given the prompt on stdin. Each build changes
# nothing: the cases read what is picked, not what a card does.
overlapsetup() { # <the judgement's command>
  setup "$(jq -cs . <(issue 1 2026-01-01 P2 | jq -c '.body = "Change upnext() in conveyor/lib/pick.sh"') \
    <(issue 2 2026-01-02 P0 | jq -c '.body = "Make upnext() in conveyor/lib/pick.sh skip a held issue"') \
    <(issue 3 2026-01-03 P1 | jq -c '.body = "Add a new file under conveyor/lib/"') <(issue 4 2026-01-04 P2 | jq -c '.body = "Fix a typo in README.md"'))"
  echo '{"card":"c1-1","issue":1,"step":"picked","time":"2026-11-01T00:00:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"","reason":""}' > "$ST/cards.jsonl"
  echo : > "$STUB/build"; ghedits; export CONVEYOR_OVERLAP_CMD=$1
  picks() { st 'select(.step == "picked" and .issue != 1) | .issue' | sort -n | tr '\n' ' '; }
}
# Bugs: #2 picked beside #1's card (the two clash when the second lands), or held with no Depends on line pick reads,
# or no comment naming the file and the card; #3 or #4 held back; the judgement not shown the queued issue and the
# belt card's own text, or asked about the same issue again at every turn.
t_overlap() {
  # A stand-in for the model: a DEPENDS line for each queued issue that names upnext(), as #1's card does; else NONE.
  overlapsetup '. "$STUB/judge"'
  printf '%s\n' 'p=$(cat); s=$(sed -n "/^# The queued issues$/,/^# The cards on the belt$/p" <<<"$p")' \
    'for n in $(grep -oE "^#[0-9]+" <<<"$s"); do echo "$n" >> "$STUB/judged"; printf "%s\n" "$p" > "$STUB/prompt.${n#\#}"; done' \
    'a=$(awk "/^#[0-9]+ /{n=\$1} /upnext[(][)]/ && n {print n \" DEPENDS #1: conveyor/lib/pick.sh\"}" <<<"$s"); echo "${a:-NONE}"' > "$STUB/judge"
  # The loop is stopped once it has picked and judged, two of its turns (the second whole after the picks, so a check
  # asked again would show): bug it catches, the case waited for both cards to load the engine and build, work no
  # assertion reads, which a loaded machine stretched past the file's timeout.
  tune '.tunables.poll = 1'; watchturns
  # loop: only a run shows the cards started beside #1's, and each queued issue judged once across the loop's turns
  loop run > "$STUB/run.out" 2>&1 & pid=$!
  wait_until "[ \"\$(grep -cxF '$R' '$TURNS')\" -ge 2 ] || ! kill -0 $pid 2>/dev/null" || { wait_end $pid; wait $pid; fail "the loop took no two turns: $(cat "$STUB/run.out")"; }
  wait_end $pid; wait $pid 2>/dev/null || :
  [ "$(picks)" = "3 4 " ] || fail "the issue changing the same function was picked, or one sharing only a folder or README.md was not: $(picks)"
  [ "$(jq -r '.[] | select(.number == 2) | .body' "$STUB/issues.json")" = $'Make upnext() in conveyor/lib/pick.sh skip a held issue\nDepends on: #1' ] \
    || fail "#2 did not get the Depends on line pick reads: $(jq -c '.[] | select(.number == 2)' "$STUB/issues.json")"
  grep -q '^2 --body Conveyor: this issue now waits on #1, .*conveyor/lib/pick.sh' "$STUB/comments" || fail "no comment on #2 naming the file and the card: $(cat "$STUB/comments" 2>/dev/null)"
  grep -q 'Change upnext() in conveyor/lib/pick.sh' "$STUB/prompt.2" && grep -q 'README.md is not enough' "$STUB/prompt.2" \
    || fail "the judgement was not given the belt card's text and the rule: $(cat "$STUB/prompt.2")"
  [ "$(sort "$STUB/judged" | tr '\n' ' ')" = "#2 #3 #4 " ] || fail "each queued issue was not judged exactly once: $(cat "$STUB/judged")"
}
# Bug: a judgement that fails holds the issue back, or adds a dependency all the same. overlap() itself, as the loop
# calls it before a pick (t_overlap runs the loop): the open issues it gives back are the pick's, so unchanged ones
# leave every issue to be picked as it is.
t_overlapfail() {
  overlapsetup ': > "$STUB/judged"; cat > /dev/null; exit 1'
  fx_in 'overlap "$(cat "$STUB/issues.json")" "" "$(ctl)"; printf "%s\n" "$OVL" > "$STUB/ovl"'
  [ "$RC" = 0 ] && [ -e "$STUB/judged" ] || fail "overlap() failed (exit $RC), or did not ask the judgement: $(cat "$T/$CASE/run.out")"
  [ "$(jq -c . "$STUB/ovl")" = "$(jq -c . "$STUB/issues.json")" ] && [ ! -s "$STUB/edits" ] \
    || fail "with the judgement failing, an issue was changed or got a dependency: $(cat "$STUB/ovl") $(cat "$STUB/edits" 2>/dev/null)"
}
# The same-file check asked of the builder's Claude seat itself (askmodel(), no CONVEYOR_OVERLAP_CMD), whose stub
# answers as Claude Code does with --output-format json: a result record. Bug (issue 881's lead): a stub, or an
# askmodel(), out of step with that form fails every check, and each card is picked without it.
t_overlapseat() {
  setup "[$(issue 1 2026-01-01), $(issue 2 2026-01-02)]"
  printf '%s\n' '#!/usr/bin/env bash' 'cat > "$STUB/asked"; echo "$*" > "$STUB/args"' \
    'j=$(jq -cn '"'"'{type: "result", is_error: false, subtype: "success", result: "#2 DEPENDS #1: conveyor/lib/pick.sh", num_turns: 1}'"'"')' \
    '[[ " $* " == *" --output-format json "* ]] && echo "$j" || jq -r .result <<<"$j"' > "$STUB/claude"
  fx_in 'unset CONVEYOR_OVERLAP_CMD; overlapcall "[2]" "[1]" "$(cat "$STUB/issues.json")" ""'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = $'2\t1\tconveyor/lib/pick.sh' ] \
    || fail "the same-file check on the Claude seat gave no answer (exit $RC): $(cat "$T/$CASE/run.out") (asked with: $(cat "$STUB/args" 2>/dev/null))"
  grep -q '^# The queued issues$' "$STUB/asked" || fail "the seat was not asked the same-file question: $(head -c 300 "$STUB/asked")"
}

#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine case: the snapshot's lookups of a card or an issue in a list ($later in lib/snapshot.sh and rates() of
# jq/metrics.jq, $taken in health() of lib/views.sh and in jq/upnext.jq), made by key so a fresh build stays fast as the
# record grows, give the same snapshot as the whole-list scans they replace.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# The fixed record, its snapshot taken at 2026-03-02 12:30 UTC:
#   c1: issue 5, built ($2) and blocked; a later run of issue 5 (c2) follows it, so c1 is in $later.
#   c2: issue 5, built ($2) and landed.
#   c3: issue 6, on the belt in its build: issue 6 is in $taken.
#   c4: issue 9, blocked: issue 9 is in $taken. 9 names no visible change, so only upnext's $taken keeps it from the queue.
#   c2's lint was skipped (health's unchecked); p1 has only a push line, which health's stuck cards leave out.
# c1 and c2 run on the same auto pick (the cost's picks and trials). Issues 6, 7, 8 and 9 are open; 6 and 7 name a
# visible change, so each waits for the owner's yes before its build (health's before) unless a card has it.
snapkeyed_fx() {
  local B P
  snapkeyed_vis() { issue "$1" 2026-01-01 | jq -c '.body = "Make Pay green.\n\n## What customers or staff will see\nThe Pay page: today a grey Pay button; it will show a green one."'; }
  export TZ=UTC; setup "$(jq -cn --argjson a "$(snapkeyed_vis 6)" --argjson b "$(snapkeyed_vis 7)" --argjson c "$(issue 8 2026-01-01)" --argjson d "$(issue 9 2026-01-01)" '[$a, $b, $c, $d]')"; mkdir -p "$ST"
  seatset model claude-sonnet-5-5
  B='{"tokens":{"claude":1000000,"codex":0},"usage":{"input":1000000,"write":0,"write1h":0,"read":0,"output":0},"model":"claude-sonnet-5-5"}'
  P='{"pick":{"group":"small code","choice":{"model":"claude-sonnet-5-5","effort":"medium"},"by":"auto","trial":true,"mode":"on"}}'
  jq -cn --argjson B "$B" --argjson P "$P" '
    def l($c; $i; $hm; $s; $r; $x): {card: $c, issue: $i, step: $s, time: "2026-03-02T\($hm):00Z", tokens: {claude: 0, codex: 0}, result: $r, sha: "", reason: ""} * $x;
    l("c1"; 5; "09:00"; "picked"; "ok"; {title: "T5"}), l("c1"; 5; "09:00"; "worktree"; "ok"; $P), l("c1"; 5; "09:10"; "build"; "ok"; $B),
    l("c1"; 5; "09:20"; "blocked"; "fail"; {reason: "build: failed"}),
    l("c2"; 5; "10:00"; "picked"; "ok"; {title: "T5"}), l("c2"; 5; "10:00"; "worktree"; "ok"; $P), l("c2"; 5; "10:10"; "build"; "ok"; $B),
    l("c2"; 5; "10:20"; "lint"; "pass"; {lint: {commands: [{n: 1, run: "x", result: "skipped: missing shellcheck", sec: 0, findings: 0}], asInstalled: false, gate: "land"}}), l("c2"; 5; "10:30"; "landed"; "ok"; {sha: "s2", product: false}),
    l("c3"; 6; "11:00"; "picked"; "ok"; {title: "T6"}), l("c3"; 6; "11:00"; "start"; "ok"; {of: "build"}),
    l("c4"; 9; "11:30"; "picked"; "ok"; {title: "T9"}), l("c4"; 9; "11:40"; "blocked"; "fail"; {reason: "build: failed"}),
    l("p1"; 0; "12:00"; "push"; "fail"; {})' > "$ST/cards.jsonl"
  # The snapshot reads the case's own test-slot pool, so the case can hold one of its slots (t_snapkeyedsame).
  mkdir -p "$T/$CASE/pool" && : >> "$T/$CASE/pool/1" || fail "the case's test-slot pool $T/$CASE/pool cannot be made"
  snapkeyed_snap() { (unset CONVEYOR_TEST_SLOT; CONVEYOR_TEST_POOL=${1:-2}:$T/$CASE/pool CONVEYOR_NOW=$(date -u -d 2026-03-02T12:30:00Z +%s) loop snapshot --fresh); }
  out=$(snapkeyed_snap) || fail "snapshot of the fixed record exited non-zero"
}

# The snapshot with what this machine or this run sets in place of the record taken out, sorted: the case's folder
# shows as $T; the wall-clock time and age, the free disk and the gh read mark, the test repo's commit shas (their
# times), the engine's release tags (bench), Serena's install, the signed-in account's email (the user's home), and
# the test slots held now and the pool's size and kept cores (testSlots, health.cores, and the Tests page's
# tests.suiteNow.cores and whether a tmpfs is found for its test runs, testTmpfs.on: other runs and this machine's cores
# and folders). Some fields added after the first golden sha (controlNewer, needsYou.blocked[].waitsOn,
# control.rules.dayusd, health.unknownRecords, health.guard.said, belt[].followup) are taken out too.
snapkeyed_norm() {
  jq -S --arg t "$T/$CASE" 'del(.snapshotAt, .snapshotAge, .health.diskFreeKb, .health.ghRead, .release.head,
      .release.commits[].sha, .bench, .serena, .limits[].email, .testSlots, .health.cores, .controlNewer,
      .needsYou.blocked[].waitsOn, .control.rules.dayusd, .health.unknownRecords, .health.guard.said, .belt[].followup,
      .tests.suiteNow.cores, .tests.suiteNow.accelerators.testTmpfs.on)
    | walk(if type == "string" then split($t) | join("$T") else . end)'
}

# Bug it catches (#1934): a keyed lookup that differs from the scan it replaced (a key of the wrong type, a card whose
# lines are all push lines given an empty group, the one grouping read where its input changed) changes what the
# snapshot shows. D1: the whole snapshot of the fixed record, through snapkeyed_norm(), has the sha256 of the one the
# whole-list scans made of it: any byte that differs changes it. A failure prints the new one, to diff with
# snapkeyed_norm() of that the engine before the change makes. The sha was taken again from pylib.snapshot's build
# (commit 0ec7475dd): against the last bash build its output differs only in the fields added since (modelEfforts,
# queue.laneBusy, release.patternWarnings, repeatNotes, tests.patternScan) and in a whole price written 8, not 8.0. Taken
# again after commit 3da053989's: no value differs, and the fields added since are needsYou's paths, packReviews,
# reviewStops, the metrics' firstReviewGo and firstReviewOf, the presets' review rules and selfheals.check. D2: a keyed lookup that misses its key
# keeps what the scan left out: c1, which a later run of issue 5 follows ($later), would show in the cost rows, the
# picks and the costly cards beside c2, its dollars counted twice; issue 6 ($taken in health()) would wait for the
# owner's yes, and issue 9 ($taken in upnext.jq) would be listed to pick again. One that finds a key it should not
# leaves out c2 or issues 7 and 8. Also (#1934 review): the sha256 must not change when another run holds a test slot
# or the machine has other cores; the case takes the snapshot again while it holds slot 1 of a pool of one slot (the
# first was of two: on a machine of two or more cores its pool size differs too) and it must give the same sha256.
# Bug the pool of one catches: a sha that kept the pool's size (testSlots.of, health.cores.slots) passed while both
# snapshots had a pool of two.
t_snapkeyedsame() {
  local got sum held fd
  snapkeyed_fx
  got=$(snapkeyed_norm <<<"$out") || fail "the snapshot of the fixed record is not JSON: $out"
  sum=$(p_sha256 <<<"$got")
  [ "$sum" = 7567e1a972464c42f1cb82fc7f1cd3a3066f4e8e1df1ae3d7badd09cde07d462 ] \
    || fail "snapshot --fresh of the fixed record (snapkeyed_fx) differs from the one the whole-list scans made (sha256 $sum, not 7567e1a9…): $(jq -c . <<<"$got")"
  exec {fd}<"$T/$CASE/pool/1" && flock -n "$fd" || fail "the case cannot hold slot 1 of its pool $T/$CASE/pool"
  held=$(snapkeyed_snap 1); exec {fd}<&-
  [ "$(jq -c '[.testSlots, .health.cores.slots]' <<<"$held")" = '[{"used":1,"of":1},1]' ] \
    || fail "the snapshot with slot 1 held of a pool of one does not show that slot and pool: $(jq -c '[.testSlots, .health.cores]' <<<"$held")"
  [ "$(jq -c '[.testSlots.used, .health.cores.slots > 0]' <<<"$out")$(jq -c '[.testSlots.used]' <<<"$held")" = '[0,true][1]' ] \
    || fail "the snapshot does not count slot 1 of the case's pool as held only while the case holds it: $(jq -c .testSlots <<<"$out") then $(jq -c .testSlots <<<"$held")"
  [ "$(snapkeyed_norm <<<"$held" | p_sha256)" = "$sum" ] \
    || fail "snapshot --fresh of the fixed record changes while another run holds a test slot: $(snapkeyed_norm <<<"$held" | jq -c .)"
  [ "$(jq -c '[.metrics.rates.h24.costly, .metrics.rates.d7.costly, .cost.cards] | map(map(.card))' <<<"$out")" = '[["c2"],["c2"],["c2"]]' ] \
    || fail "the costly cards and cost rows do not list c2 alone (c1 has a later run): $(jq -c '[.metrics.rates.h24.costly, .metrics.rates.d7.costly, .cost.cards]' <<<"$out")"
  [ "$(jq -c '[.cost.picks[].cards, .cost.trials.groups[].trial.cards]' <<<"$out")" = '[1,1]' ] \
    || fail "the picks and trials count c1 (it has a later run) as a card: $(jq -c '{picks: .cost.picks, trials: .cost.trials}' <<<"$out")"
  [ "$(jq -c '[(.queue.order, .queue.next, .health.before) | map(.issue)]' <<<"$out")" = '[[8],[8],[7]]' ] \
    || fail "issue 6 (c3 has it) or 9 (c4 has it) is listed to pick or to approve, or 7 or 8 is missing: $(jq -c '{queue: .queue | {order, next}, before: .health.before}' <<<"$out")"
}

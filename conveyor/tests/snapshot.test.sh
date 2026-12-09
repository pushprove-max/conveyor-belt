#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: what the snapshot (lib/snapshot.sh) reads of the machine beyond the cards' records: the test slots, and
# a bug card's proof run on main's code, a step's wait for its seat's CLI; and the rule Skip the Test step (testSkip).
# Also the kept snapshot (commands/snapshot.sh): what a reader prints of it, and the inputs that make its writer build.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/snapboth.sh"

# Board 3D's deck shows the machine's free test slots (issue 393): the snapshot's testSlots must be the pool's own
# count, read as a test run reads it (the host file's testSlots and testSlotsDir), and change as a slot is taken and
# given back; a count of the card cap or a fixed figure would show slots free while every test run waits for one.
t_snapslots() {
  local f
  export XDG_CONFIG_HOME=$T/$CASE/config
  mkdir -p "$XDG_CONFIG_HOME/conveyor" && echo "{\"testSlots\": 2, \"testSlotsDir\": \"$T/$CASE/slots\"}" > "$XDG_CONFIG_HOME/conveyor/host.json"
  setup "[]"
  [ "$(loop snapshot --fresh | jq -c .testSlots)" = '{"used":0,"of":2}' ] || fail "with no slot held: $(loop snapshot --fresh | jq -c .testSlots)"
  # A test run holds slot 1, as slot_try takes it: a lock on its file.
  exec {f}>>"$T/$CASE/slots/1"; flock -n "$f" || fail "slot 1 could not be taken"
  [ "$(loop snapshot --fresh | jq -c .testSlots)" = '{"used":1,"of":2}' ] || fail "with slot 1 held: $(loop snapshot --fresh | jq -c .testSlots)"
  exec {f}>&-
  [ "$(loop snapshot --fresh | jq -c .testSlots)" = '{"used":0,"of":2}' ] || fail "once slot 1 was given back: $(loop snapshot --fresh | jq -c .testSlots)"
}

# Bug it catches (#1923): the snapshot did not say whether the project skips its Test step, so /units drew a Test
# column whose cells only ever said skipped. testSkip is the control record's rule Skip the Test step: true once it is
# turned on, false once off again, and null when the record cannot be read (/units then shows the column, as before).
t_snaptestskip() {
  local got
  setup "[]"
  loop control rules testskip=on > /dev/null || fail "control rules testskip=on failed"
  got=$(loop snapshot --fresh | jq -c .testSkip)
  [ "$got" = true ] || fail "with the rule on (control rules testskip=on), the snapshot's testSkip is $got"
  loop control rules testskip=off > /dev/null || fail "control rules testskip=off failed"
  got=$(loop snapshot --fresh | jq -c .testSkip)
  [ "$got" = false ] || fail "with the rule off (control rules testskip=off), the snapshot's testSkip is $got"
  echo '{"mode": ' > "$ST/control.json"
  got=$(loop snapshot --fresh | jq -c .testSkip)
  [ "$got" = null ] || fail "with a control record cut short ({\"mode\": ), the snapshot's testSkip is $got"
}

# Bug (#359): `foreman status` failed with "FileNotFoundError: .../T/tmp.XXXXXXXXXX/cardruns.jq" while the loop worked.
# The cause: the Foreman's ask stops a snapshot past its wait with `timeout`, which sends TERM to the snapshot's whole
# process group. When it comes as the snapshot's shell starts cardruns.py, the shell takes it only once the fork is
# made, and the new cardruns.py never gets it. With no TERM trap of its own, the shell then runs its EXIT trap at once
# and removes the scratch folder under cardruns.py, which fails on its first file, as reported. Here two snapshots run
# at once, each a job of its own process group (set -m), as the ask's `timeout` makes one; the first to reach the
# build's pause point cardruns (CONVEYOR_SNAP_HOOK, snaphook(), lib/views.sh), just before the card runs are read,
# sends that TERM to its own group from the hook, which ignores it, as a step started after the TERM was sent: it never
# gets it. The hook stands for that step for 1 s and notes whether the snapshot's scratch folder (in its own TMPDIR)
# was still there all that time (snapboth, helpers/snapboth.sh). Bug it catches: a stopped
# snapshot that removes its folder while the step it runs still reads it, or a stop that ends the snapshot made
# beside it.
t_snapstop() { snapboth snapstopcase; }
snapstopcase() {
  local i stopped='' made='' hook=$T/$CASE/hook
  setup "[]"
  mkdir -p "$T/$CASE/tmp1" "$T/$CASE/tmp2" || fail "the scratch folders could not be made"
  # The first hook at cardruns (the mkdir of stop) stops its group; each later one, and each other point, does nothing.
  # shellcheck disable=SC2016 # the hook's own variables
  local held='a=$(ls -A "$TMPDIR"); kill -TERM 0; sleep 1; b=$(ls -A "$TMPDIR")' # sleep: the hook is the step that runs on for 1 s after the stop
  # shellcheck disable=SC2016 # the hook's own variables
  printf '#!/usr/bin/env bash\n[ "$1" = cardruns ] && mkdir %q 2> /dev/null || exit 0\ntrap "" TERM\n%s\n[ "$a" = "$b" ] && echo 0 > %q || echo "1 (${a:-nothing}, then ${b:-nothing})" > %q\n' \
    "$T/$CASE/stop" "$held" "$T/$CASE/stop.rc" "$T/$CASE/stop.rc" > "$hook" && chmod +x "$hook" || fail "the hook could not be written"
  for i in 1 2; do
    ( set -m; CONVEYOR_SNAP_HOOK=$hook TMPDIR=$T/$CASE/tmp$i snapfresh > "$T/$CASE/out$i" 2>&1 & wait $!; echo $? > "$T/$CASE/rc$i" ) &
  done 2>/dev/null
  wait
  # wait: the stopped snapshot's shell outlives its group's TERM (it ends once the hook it runs ends) and no process of
  # the case is its parent, so the case polls for its end: the hook's note and both scratch folders empty.
  wait_until "[ -e '$T/$CASE/stop.rc' ] && [ -z \"\$(ls -A '$T/$CASE/tmp1')\" ] && [ -z \"\$(ls -A '$T/$CASE/tmp2')\" ]" \
    || fail "the stopped snapshot did not end, or left its scratch folder: $(ls -AR "$T/$CASE/tmp1" "$T/$CASE/tmp2")"
  # Bug (self-heals list): the Python build, stopped by TERM, ended with no cleanup run and left its own link to the
  # kept copy of the card records (cards.jsonl.copy.r<pid>, made before cardruns) in the state folder for good. Both
  # builds have ended here (the case waited for the one made, and the stopped one emptied its scratch folder).
  [ -z "$(find "$ST" -maxdepth 1 -name 'cards.jsonl.copy.r*')" ] \
    || fail "a snapshot left its link to the kept copy of the card records in the state folder: $(find "$ST" -maxdepth 1 -name 'cards.jsonl.copy.r*')"
  for i in 1 2; do
    if [ "$(cat "$T/$CASE/rc$i")" = 143 ]; then stopped+="$i"
    elif [ "$(cat "$T/$CASE/rc$i")" = 0 ] && jq -e '.belt | arrays' "$T/$CASE/out$i" >/dev/null 2>&1; then made+="$i"; fi
  done
  [ ${#stopped} = 1 ] && [ ${#made} = 1 ] \
    || fail "not one snapshot stopped and one made (exits $(cat "$T/$CASE/rc1") and $(cat "$T/$CASE/rc2")): $(cat "$T/$CASE/out1" "$T/$CASE/out2")"
  [ "$(cat "$T/$CASE/stop.rc")" = 0 ] || fail "the stopped snapshot changed its scratch folder while its step ran: $(cat "$T/$CASE/stop.rc")"
}

# Bug (#281): while a bug card's new tests ran on main's code without its fix (bugproof.sh bugproof(), its live record
# $CARDS/mainrun/<card>.unfixed.live), the card's records ended with its build line, so the snapshot named the review
# after it ("review 1 of 3", the reviewer's model) though no review ran. That run is the card's step in progress: proof,
# on Build, with its files run. Once the review starts, a proof record left behind is not shown over it.
t_snapproof() {
  local s c=c20261117T100000-r-7
  setup "[]"
  # A line of the card's records: <step> <result> <minute of 2026-11-17T10> [extra json].
  snapproof_line() { jq -cn --arg c "$c" --arg s "$1" --arg r "$2" --arg t "2026-11-17T10:$3:00Z" --argjson x "${4:-{\}}" \
    '{card: $c, issue: 7, step: $s, time: $t, tokens: {claude: 0, codex: 0}, result: $r, sha: "", reason: "", repo: "r"} * $x'; }
  { snapproof_line picked ok 00 '{"title": "a bug", "created": "2026-11-17T09:59:00Z"}'; snapproof_line worktree ok 01
    snapproof_line deps ok 01; snapproof_line brief ok 02; snapproof_line start ok 02 '{"of": "build"}'; snapproof_line build ok 05; } > "$ST/cards.jsonl"
  mkdir -p "$T/$CASE/cards/mainrun"
  echo '{"step": "test", "at": "2026-11-17T10:06:00Z", "last": null, "turns": 0, "files": {"run": 297, "of": 1161}, "tests": null}' \
    > "$T/$CASE/cards/mainrun/$c.unfixed.live"
  s=$(loop snapshot --fresh | jq -c '.belt[0] | [.step, .review, .model, .track.label, .track.at, .track.detailAt, .track.files, .track.since]')
  [ "$s" = '["proof",null,null,"proof run",0,5,{"run":297,"of":1161},"2026-11-17T10:06:00Z"]' ] || fail "a card in its proof run: $s"
  # While it waits for a test slot (testrun.sh writes that action, no file run), the belt says so, not that tests run.
  echo '{"step": "test", "at": "2026-11-17T10:06:00Z", "last": null, "turns": 0, "files": {"run": 0, "of": null}, "tests": null, "action": "waiting for a test slot (2 of 2 in use)"}' \
    > "$T/$CASE/cards/mainrun/$c.unfixed.live"
  s=$(loop snapshot --fresh | jq -c '.belt[0] | [.step, .live.action]')
  [ "$s" = '["proof","waiting for a test slot (2 of 2 in use)"]' ] || fail "a proof run waiting for a test slot: $s"
  snapproof_line start ok 30 '{"of": "review"}' >> "$ST/cards.jsonl"
  s=$(loop snapshot --fresh | jq -c '.belt[0] | [.step, .review, .track.label, .track.files]')
  [ "$s" = '["review",1,"review 1 of 3",null]' ] || fail "a proof record left behind is shown over the review: $s"
}

# Bug (#320): the Board showed a card as testing for 46 minutes while a fix session ran. A card's step and its time came
# from its last step line (start lines left out): a test run after a GO was timed from the review's end, a fix after a
# failed test run from that run's end, and a session that fits a card onto main after its GO (claim.sh settle(), no
# test line) was shown as its tests. While its step runs, the live record names that step and when it began.
t_snapfixlive() {
  local s a=c20261117T100000-r-8 b=c20261117T100000-r-9
  setup "[]"
  # A line of the card's records: <card> <step> <result> <time of 2026-11-17T, hh:mm> [extra json].
  snapfixlive_line() { jq -cn --arg c "$1" --arg s "$2" --arg r "$3" --arg t "2026-11-17T$4:00Z" --argjson x "${5:-{\}}" \
    '{card: $c, issue: ($c | ltrimstr("c20261117T100000-r-") | tonumber), step: $s, time: $t, tokens: {claude: 0, codex: 0}, result: $r, sha: "", reason: "", repo: "r"} * $x'; }
  # Built, reviewed with a GO, then its changed tests.
  snapfixlive_go() { snapfixlive_line "$1" picked ok 10:00 '{"title": "t", "created": "2026-11-17T09:59:00Z"}'; snapfixlive_line "$1" worktree ok 10:01
    snapfixlive_line "$1" deps ok 10:01; snapfixlive_line "$1" brief ok 10:02; snapfixlive_line "$1" start ok 10:02 '{"of": "build"}'
    snapfixlive_line "$1" build ok 10:05; snapfixlive_line "$1" start ok 10:05 '{"of": "review"}'; snapfixlive_line "$1" review GO 10:28
    snapfixlive_line "$1" start ok 10:28 '{"of": "land"}'; }
  { snapfixlive_go "$a"; snapfixlive_line "$a" start ok 10:30 '{"of": "test"}'; } > "$ST/cards.jsonl"
  mkdir -p "$T/$CASE/cards"
  echo '{"step": "test", "at": "2026-11-17T10:30:07Z", "last": null, "turns": 0, "files": {"run": 4, "of": 6}, "tests": null}' > "$T/$CASE/cards/$a.live"
  s=$(loop snapshot --fresh | jq -c --arg a "$a" '.belt[] | select(.card == $a) | [.step, .stepAt, .track.since, .track.files]')
  [ "$s" = '["tests","2026-11-17T10:30:07Z","2026-11-17T10:30:07Z",{"run":4,"of":6}]' ] || fail "a test run after a GO: $s"
  # Its test run failed and its fix runs; card b's session fits it onto main after its GO, with no test run.
  { snapfixlive_line "$a" test fail 11:13; snapfixlive_line "$a" start ok 11:14 '{"of": "fix"}'
    snapfixlive_go "$b"; snapfixlive_line "$b" start ok 10:41 '{"of": "fix"}'; } >> "$ST/cards.jsonl"
  # Issue 1085: the effort the live record names goes with its model, for the Board to show beside it; a record that
  # names none gives null (the Board shows the model alone).
  echo '{"step": "fix", "at": "2026-11-17T11:14:11Z", "last": null, "turns": 2, "model": "claude-x", "effort": "high"}' > "$T/$CASE/cards/$a.live"
  echo '{"step": "fix", "at": "2026-11-17T10:41:05Z", "last": null, "turns": 1, "model": "claude-x"}' > "$T/$CASE/cards/$b.live"
  s=$(loop snapshot --fresh | jq -c '[.belt[] | [.card[-1:], .step, .stepAt, .track.since, .review, .model, .effort]]')
  [ "$s" = '[["8","fix","2026-11-17T11:14:11Z","2026-11-17T11:14:11Z",null,"claude-x","high"],["9","fix","2026-11-17T10:41:05Z","2026-11-17T10:41:05Z",null,"claude-x",null]]' ] \
    || fail "a fix after failed tests, and one that fits a card onto main after its GO (with its model's effort when its live record names one): $s"
}

# Bug (#839): the judge's check of a test file for hollow cases (testrun.sh, judgecall()) runs after the card's build
# line, with no start line of its own, so the snapshot left out its live record: a wait there for the judge's CLI
# (seatwait(), its live record's cli) was shown neither on the Board nor in /units.
t_snapcliwait() {
  local s c=c20261117T100000-r-7
  setup "[]"
  snapproof_line() { jq -cn --arg c "$c" --arg s "$1" --arg r "$2" --arg t "2026-11-17T10:$3:00Z" --argjson x "${4:-{\}}" \
    '{card: $c, issue: 7, step: $s, time: $t, tokens: {claude: 0, codex: 0}, result: $r, sha: "", reason: "", repo: "r"} * $x'; }
  { snapproof_line picked ok 00 '{"title": "a test-speed fix", "created": "2026-11-17T09:59:00Z"}'; snapproof_line worktree ok 01
    snapproof_line deps ok 01; snapproof_line brief ok 02; snapproof_line start ok 02 '{"of": "build"}'; snapproof_line build ok 05; } > "$ST/cards.jsonl"
  mkdir -p "$T/$CASE/cards"
  echo '{"step": "build", "at": "2026-11-17T10:06:00Z", "last": null, "turns": 0, "cli": "codex", "action": "waiting for codex: the judge is set to codex, and codex is not on PATH on this host now"}' \
    > "$T/$CASE/cards/$c.live"
  s=$(loop snapshot --fresh | jq -c '.belt[0].live.action')
  [ "$s" = '"waiting for codex: the judge is set to codex, and codex is not on PATH on this host now"' ] || fail "a judge's wait for its CLI after the build line is not shown: $s"
}

# Bug it catches (issue 1538): the Board and /units took a card in the step "landing" as one the card cap leaves out, but
# that step also shows a card rebuilt after a landing conflict and one that waits for a release run, which the loop
# counts, so they showed a free slot the loop did not have. A card is offCap only while the loop's land mark stands
# (<worktree>.nocap holds land, capmark(), lib/run.sh) and it does not wait (<worktree>.idle).
t_snapoffcap() {
  local s c=c20261117T100000-r-7
  setup "[]"
  snapoff_line() { jq -cn --arg c "$c" --arg s "$1" --arg r "$2" --arg t "2026-11-17T10:$3:00Z" --argjson x "${4:-{\}}" \
    '{card: $c, issue: 7, step: $s, time: $t, tokens: {claude: 0, codex: 0}, result: $r, sha: "", reason: "", repo: "r"} * $x'; }
  { snapoff_line picked ok 00 '{"title": "t", "created": "2026-11-17T09:59:00Z"}'; snapoff_line worktree ok 01; snapoff_line deps ok 01; snapoff_line brief ok 02
    snapoff_line start ok 02 '{"of": "build"}'; snapoff_line build ok 05; snapoff_line start ok 05 '{"of": "review"}'; snapoff_line review GO 28
    snapoff_line start ok 28 '{"of": "land"}'; } > "$ST/cards.jsonl"
  mkdir -p "$T/$CASE/cards"
  echo '{"step": "land", "at": "2026-11-17T10:29:00Z", "last": null, "turns": 0}' > "$T/$CASE/cards/$c.live"
  s=$(loop snapshot --fresh | jq -c '.belt[0] | [.step, .offCap]')
  [ "$s" = '["landing",false]' ] || fail "a card in the step landing with no land mark (rebuilt, or waiting for a release run) is left out of the cap: $s"
  echo land > "$T/$CASE/cards/$c.nocap"
  s=$(loop snapshot --fresh | jq -c '.belt[0] | [.step, .offCap]')
  [ "$s" = '["landing",true]' ] || fail "a card in its land step, marked land, is not left out of the cap: $s"
  : > "$T/$CASE/cards/$c.idle"
  s=$(loop snapshot --fresh | jq -c '.belt[0].offCap')
  [ "$s" = false ] || fail "a card in its land step that waits (<worktree>.idle) is left out of the cap: $s"
}

# Bug (#1947): with the rule Skip the Test step on, a card whose test line was skipped waits to land in the step tests,
# and the Board said "running tests" for it: its belt entry did not say that no test ran. testSkipped reads the card's
# last test line only: none yet, or one that ran after a skipped one, is false.
t_snaptestskipped() {
  local s
  setup "[]"
  # A line of a card's records: <issue> <step> <result> <minute of 2026-11-17T10> [extra json].
  snaptestskipped_line() { jq -cn --argjson n "$1" --arg s "$2" --arg r "$3" --arg t "2026-11-17T10:$4:00Z" --argjson x "${5:-{\}}" \
    '{card: "c20261117T100000-r-\($n)", issue: $n, step: $s, time: $t, tokens: {claude: 0, codex: 0}, result: $r, sha: "", reason: "", repo: "r"} * $x'; }
  # Built and reviewed with a GO: issue 1 has no test line yet, 2 a failed run then a skipped one, 3 a skipped run then
  # a passed one, 4 one skipped run.
  { for n in 1 2 3 4; do snaptestskipped_line $n picked ok 00 '{"title": "t", "created": "2026-11-17T09:59:00Z"}'; snaptestskipped_line $n worktree ok 01
      snaptestskipped_line $n deps ok 01; snaptestskipped_line $n brief ok 02; snaptestskipped_line $n build ok 05; snaptestskipped_line $n review GO 08; done
    snaptestskipped_line 2 test fail 10; snaptestskipped_line 2 test skipped 12 '{"reason": "the rule Skip the Test step is on"}'
    snaptestskipped_line 3 test skipped 10 '{"reason": "the rule Skip the Test step is on"}'; snaptestskipped_line 3 test pass 12
    snaptestskipped_line 4 test skipped 10 '{"reason": "the rule Skip the Test step is on"}'; } > "$ST/cards.jsonl"
  s=$(loop snapshot --fresh | jq -c '[.belt[] | [.issue, .testSkipped]] | sort')
  [ "$s" = '[[1,false],[2,true],[3,false],[4,true]]' ] || fail "testSkipped of cards whose last test line is none, skipped after a fail, passed after a skip, skipped: $s"
}

# Bug it catches (#2004): a review follow-up that Conveyor picked as a GitHub issue has cardKind issue, so the Board's
# follow-up counts lost it once it left Queue. followup is true for a card of kind followup and for a card whose open
# issue has the follow-up label; false for a plain issue and for an issue that is not open.
t_snapbeltfollowup() {
  local s
  setup "$(jq -cs . <(issue 1 2026-11-01 conveyor-followup P2) <(issue 2 2026-11-01 P2))"
  # A card's picked line: <issue> <card> [extra json].
  snapbeltfollowup_line() { jq -cn --argjson n "$1" --arg c "$2" --argjson x "${3:-{\}}" \
    '{card: $c, issue: $n, step: "picked", time: "2026-11-17T10:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", repo: "r", title: "t"} * $x'; }
  { snapbeltfollowup_line 1 c20261117T100000-r-1 '{"cardKind": "issue"}'; snapbeltfollowup_line 2 c20261117T100000-r-2 '{"cardKind": "issue"}'
    snapbeltfollowup_line 3 c20261117T100000-r-3 '{"cardKind": "issue"}'
    snapbeltfollowup_line 0 c20261117T100000-r-0 '{"cardKind": "followup", "noIssue": "Review follow-up of #2"}'; } > "$ST/cards.jsonl"
  s=$(loop snapshot --fresh | jq -c '[.belt[] | [.card[-1:], .followup]] | sort')
  [ "$s" = '[["0",true],["1",true],["2",false],["3",false]]' ] \
    || fail "followup of a no-issue follow-up card, of #1 (follow-up label), of #2 (plain) and of #3 (not open): $s"
}

# Bug it catches: the Board's live feed reads the kept snapshot (no --fresh), which adds a card picked since to its
# belt from the records; that card had no followup, so a follow-up issue picked from Queue left both the Queue count
# and the belt count until the next full build. #1 has the follow-up label, #2 has not, and the card of no GitHub
# issue is of kind followup. The kept snapshot is read with its lock held, so no build replaces it.
t_snapkeptfollowup() {
  local s t lk now
  setup "$(jq -cs . <(issue 1 2026-11-01 conveyor-followup P2) <(issue 2 2026-11-01 P2))"
  loop snapshot --fresh > /dev/null || fail "no snapshot"
  printf -v t '%(%Y%m%d%H%M.%S)T' $(($(date +%s) - 20)); now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  touch -t "$t" "$ST/snapshot.json" "$ST/snapshot.json.at" || fail "the kept snapshot's time could not be set"
  jq -cn --arg t "$now" '({issue: 1, card: "c20261117T100000-r-1", cardKind: "issue"}, {issue: 2, card: "c20261117T100000-r-2", cardKind: "issue"},
      {issue: 0, card: "c20261117T100000-r-0", cardKind: "followup", noIssue: "Review follow-up of #2"})
    | {card} + . + {step: "picked", time: $t, tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", repo: "r", title: "t"}' >> "$ST/cards.jsonl"
  exec {lk}>>"$ST/snapshot.json.lock" && flock "$lk" || fail "the kept lock could not be held"
  s=$(loop snapshot | jq -c '[.belt[] | select(.fromRecords) | [.issue, .followup]] | sort')
  exec {lk}>&-
  [ "$s" = '[[0,true],[1,true],[2,false]]' ] \
    || fail "followup of the cards the kept snapshot adds to its belt: the follow-up card, #1 (follow-up label), #2 (plain): $s"
}

# snapage <seconds>: the kept snapshot and its build's start dated that many seconds back, and every file of the state,
# cards and .conveyor folders that the setup and the build wrote (each an input, snapinputs) dated in 2000, so a change
# the case makes next is the one input newer than the kept snapshot. KEPT.gh, its GitHub sum, stays as its build dated
# it, so the writer may still keep it as current (snapsame).
snapage() {
  local t; printf -v t '%(%Y%m%d%H%M.%S)T' $(($(date +%s) - $1))
  find "$ST" "$T/$CASE/cards" "$R/.conveyor" -maxdepth 1 ! -name 'snapshot.json*' -exec touch -t 200001010000 {} + \
    && touch -t "$t" "$ST/snapshot.json" "$ST/snapshot.json.at" || fail "the kept snapshot or its inputs could not be dated"
}
# snapwrote <what changed>: a plain read of the kept snapshot must start the writer, and the writer must build. The
# build's pause hook at its copy signals the event `built`; the build lock is then taken, so no writer outlives the case.
# The real reader and its writer, not a call of snapinputs or snapsame: only they show that the change is seen.
snapwrote() {
  local h=$T/$CASE/hook evp lk
  ev_pipe built && printf '#!/bin/sh\n[ "$1" = copied ] || exit 0\necho built > %q\n' "$evp" > "$h" && chmod +x "$h" || fail "the hook could not be written"
  CONVEYOR_SNAP_HOOK=$h loop snapshot > /dev/null || fail "the read after $1 exited non-zero"
  ev_wait built 30 || fail "the kept snapshot was not built again after $1"
  exec {lk}>>"$ST/snapshot.json.lock" && flock -w 120 "$lk"; exec {lk}>&-
}

# Bug it catches: the writer saw no edit in place of the pack (its test.map turned off, say), of the map file the
# project keeps itself (test.map names it, here in .conveyor as .conveyor/engine-areas.json is), or of the release
# run's record (`release-run stop` writes it alone), so /units and the Board kept the old map or a stopped release's
# wait until the kept snapshot was SNAPOLD old. Each file is written in place (no rename: no folder's time moves) after
# the kept snapshot's build, dated 20 s back (under SNAPOLD: due on a changed input alone).
t_snapkeptinputs() {
  local f
  setup '[]'
  tune '.test.map = ".conveyor/own-map.json"'
  echo '{}' > "$R/.conveyor/own-map.json" && mkdir -p "$T/$CASE/cards/release" && echo '{}' > "$T/$CASE/cards/release/run.json" \
    || fail "the map or the release run's record could not be written"
  loop snapshot --fresh > /dev/null || fail "no snapshot"
  for f in "$R/.conveyor/project.json" "$R/.conveyor/own-map.json" "$T/$CASE/cards/release/run.json"; do
    snapage 20
    cat "$f" > "$T/$CASE/was" && cat "$T/$CASE/was" > "$f" || fail "$f could not be written in place"
    snapwrote "$f was written in place"
  done
}

# Bug it catches: the writer of a snapshot due on the clock alone kept it (snapsame) while GitHub's answers, but for
# each issue's readAt, were the same. It did not read $LANDPR, which prsync() brings to GitHub's state as it asks, so a
# landing pull request merged on GitHub showed only after SNAPIDLE; and a read that began in a later second than the
# records' last change can clear a resumed slice's hold (upnext.jq), which the kept snapshot still showed. The case
# writes GitHub's answers itself (SNAPGH, its asking time in the future: nothing is asked), the issue read 60 s back and
# the records changed 40 s back, so the kept snapshot's read is older than the records.
t_snapkeptgh() {
  local g t r
  setup '[]'
  g=$ST/snapgh; mkdir -p "$g" || fail "SNAPGH could not be made"
  r=$(export TZ=UTC; printf '%(%Y-%m-%dT%H:%M:%SZ)T' $(($(date +%s) - 60)))
  issue 1 2026-11-01 P2 | jq -c --arg r "$r" '[. + {readAt: $r}]' > "$g/issues" || fail "the issues could not be written"
  printf -v t '%(%Y%m%d%H%M.%S)T' $(($(date +%s) + 3600)); touch -t "$t" "$g/at" || fail "SNAPGH/at could not be dated"
  loop snapshot --fresh > /dev/null || fail "no snapshot"
  printf -v t '%(%Y%m%d%H%M.%S)T' $(($(date +%s) - 40))
  snapage 35; touch -t "$t" "$ST/cards.jsonl" || fail "the records could not be dated"
  echo '{"number": 7, "url": null, "merge": null, "merged": "2026-12-01T00:00:00Z", "closed": null}' > "$ST/landingpr.json"
  snapwrote "the landing pull request was recorded merged"
  snapage 35; touch -t "$t" "$ST/cards.jsonl" || fail "the records could not be dated"
  r=$(export TZ=UTC; printf '%(%Y-%m-%dT%H:%M:%SZ)T' $(($(date +%s) - 1)))
  jq -c --arg r "$r" 'map(.readAt = $r)' "$g/issues" > "$g/issues.new" && mv "$g/issues.new" "$g/issues" || fail "the issues could not be read again"
  snapwrote "the issues were read in a later second than the records' last change"
}

# Bug it catches: a land-branch card of a branch that names no issue, picked and blocked after the kept snapshot's
# build, had no name in recordsNow (recordsnow()), so `foreman status` called it #0 and the Board showed its card id.
t_snapkeptbranch() {
  local lk out now
  setup '[]'
  loop snapshot --fresh > /dev/null || fail "no snapshot"
  snapage 20; now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  jq -cn --arg t "$now" '({step: "picked", branch: "feat-x", title: "t"}, {step: "blocked", reason: "the branch does not merge"})
    | {card: "c20261117T100000-r-0", issue: 0} + . + {time: $t, tokens: {claude: 0, codex: 0}, result: "ok", sha: "", repo: "r"} | .reason //= ""' >> "$ST/cards.jsonl"
  exec {lk}>>"$ST/snapshot.json.lock" && flock "$lk" || fail "the kept lock could not be held"
  out=$(loop snapshot | jq -c '[.recordsNow.blocked[] | .name]')
  exec {lk}>&-
  [ "$out" = '["Branch: feat-x"]' ] || fail "the name of a land-branch card blocked since the kept snapshot's build: $out"
}

# Bug it catches: after the loop restarted on new code (loop.json written since the kept snapshot's build), the reader
# gave the new health.loop with the old health.commit, so the Board's state named the code the old loop started on.
t_snapkeptcommit() {
  local lk out s c=0123456789abcdef0123456789abcdef01234567
  setup '[]'
  loop snapshot --fresh > /dev/null || fail "no snapshot"
  snapage 20
  s=$(LC_ALL=C ps -o lstart= -p "$$") && read -r s <<<"$s" || fail "this shell's start could not be read"
  jq -cn --argjson p "$$" --arg s "$s" --arg c "$c" '{pid: $p, started: $s, commit: $c, checkout: null}' > "$ST/loop.json" || fail "loop.json could not be written"
  exec {lk}>>"$ST/snapshot.json.lock" && flock "$lk" || fail "the kept lock could not be held"
  out=$(loop snapshot | jq -c '[.health.loop, .health.commit]')
  exec {lk}>&-; rm -f "$ST/loop.json"
  [ "$out" = "[true,\"$c\"]" ] || fail "health's loop and commit, read after loop.json named a loop on commit $c: $out"
}

# The kept-snapshot cases below write the kept snapshot by hand and read it as a reader does (snapprint), with no build.
utcat() { (export TZ=UTC; printf '%(%Y-%m-%dT%H:%M:%SZ)T' "$1"); } # <epoch seconds>: that time as a record line has it
# keptsnap <json>: the kept snapshot <json>, one line as a build writes it, dated 20 s ago; KEPTAT is its snapshotAt.
keptsnap() {
  local e=$((EPOCHSECONDS - 20)) t
  printf -v t '%(%Y%m%d%H%M.%S)T' "$e"; KEPTAT=$(utcat "$e")
  jq -c . <<<"$1" > "$ST/snapshot.json" && touch -t "$t" "$ST/snapshot.json" || fail "the kept snapshot $1 could not be written"
}
# keptline <card> <issue> <step> <time> [<json>]: a card line appended to the records, its fields after the line's own.
keptline() {
  jq -cn --arg c "$1" --argjson n "$2" --arg s "$3" --arg t "$4" --argjson x "${5:-{\}}" \
    '{card: $c, issue: $n, step: $s, time: $t, tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", repo: "r"} * $x' >> "$ST/cards.jsonl" \
    || fail "the line $3 of $1 could not be written"
}
# keptread: `loop snapshot` while the build lock and the GitHub lock are held: the writer the read starts ends at its
# GitHub ask (snapask nowait) and never replaces the kept snapshot written by hand.
keptread() {
  local a b rc
  exec {a}>>"$ST/snapshot.json.lock" {b}>>"$ST/snapgh.lock" && flock "$a" && flock "$b" || fail "the snapshot locks could not be held"
  loop snapshot; rc=$?
  exec {a}>&- {b}>&-
  return "$rc"
}

# Bug it catches: a follow-up issue that the Follow-ups rule skipped sits in queue.skipped, with no followup flag, and
# the kept snapshot read followup only from queue.next, order, holding and waiting: picked once the rule was turned on,
# it joined the belt as followup false until the next build. Its held row (open.held) has followup true.
t_snapkeptskipfu() {
  local s
  setup '[]'
  keptsnap '{"belt": [], "queue": {"next": [], "order": [], "skipped": [{"issue": 1, "title": "t", "rule": "followups"}]},
    "open": {"held": [{"issue": 1, "followup": true, "reasons": [{"kind": "rule", "rule": "followups"}]}]}}'
  keptline c20261117T100000-r-1 1 picked "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '{"cardKind": "issue", "title": "t"}'
  s=$(keptread | jq -c '[.belt[] | select(.fromRecords) | [.issue, .followup]]')
  [ "$s" = '[[1,true]]' ] || fail "followup of #1, a follow-up skipped by a rule in the kept snapshot, picked since: $s"
}

# Bug it catches: a push block's fix card on the kept belt (pushError.fix in build, needsYou false) that blocked since
# kept that state, as PUSHFIXNOW changed only a card started since: the Foreman's wake said nothing was asked of you.
t_snapkeptfixblocked() {
  local s
  setup '[]'
  keptsnap '{"belt": [{"card": "c20261117T100000-r-0", "issue": 0, "name": "Main is red (aaaa)", "step": "build"}],
    "health": {"loop": true, "pushError": {"kind": "check", "check": "x", "sha": "aaaa", "fix": {"card": "c20261117T100000-r-0", "issue": 0, "state": "build", "name": "Main is red (aaaa)", "needsYou": false}}}}'
  keptline c20261117T100000-r-0 0 picked 2026-11-17T10:00:00Z '{"mainRed": "aaaa"}'
  keptline c20261117T100000-r-0 0 blocked "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '{"result": "", "reason": "the build failed"}'
  s=$(keptread | jq -c '.health.pushError.fix | [.state, .needsYou]')
  [ "$s" = '["blocked",true]' ] || fail "the push block's fix card on the kept belt, blocked since: its state and needsYou are $s"
}

# Bug it catches: a fix card picked since with a brief line and no build start got the belt's projected step (build)
# as its pushError.fix state, where health (holder()) reads brief.
t_snapkeptfixstep() {
  local s now
  setup '[]'; now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  keptsnap '{"belt": [], "health": {"loop": true, "pushError": {"kind": "check", "check": "x", "sha": "aaaa", "fix": {"card": null, "state": "queued", "needsYou": false}}}}'
  keptline c20261117T100000-r-0 0 picked "$now" '{"mainRed": "aaaa"}'
  keptline c20261117T100000-r-0 0 brief "$now"
  s=$(keptread | jq -c '.health.pushError.fix | [.card, .state, .needsYou]')
  [ "$s" = '["c20261117T100000-r-0","brief",false]' ] || fail "the fix card picked since, at its brief: pushError.fix is $s"
}

# Bug it catches (#2038): a follow-up held by you alone ({kind: you}) and released since lost that reason and got
# none, so `foreman status` said "you released it" and not that it still waits for its parent to land, as a build says.
t_snapkeptreleased() {
  local s
  setup '[]'
  keptsnap '{"queue": {"holding": []}, "open": {"held": [{"issue": 51, "followup": true, "reasons": [{"kind": "you"}], "released": null}]}}'
  jq -cn '{held: [], released: {"51": {at: "2026-12-01T00:00:00Z"}}}' > "$ST/control.json" || fail "the control record could not be written"
  s=$(keptread | jq -c '.open.held[0] | [.reasons, .released]')
  [ "$s" = '[[{"kind":"parent"}],"2026-12-01T00:00:00Z"]' ] || fail "the released follow-up #51 of the kept snapshot: reasons and released are $s"
}

# Bug it catches: a `control now` given after the kept snapshot's build began was in no `now:` line of `foreman
# status` (its control.now) until the next build; a record whose order does not read leaves the kept order.
t_snapkeptnow() {
  local s c=c20261117T100000-r-0
  setup '[]'
  keptsnap '{"control": {"now": [], "order": [4]}}'
  jq -cn --arg c "$c" '{now: [$c, 7], order: "x"}' > "$ST/control.json" || fail "the control record could not be written"
  s=$(keptread | jq -c '.control | [.now, .order]')
  [ "$s" = "[[\"$c\",7],[4]]" ] || fail "the kept snapshot after control now $c 7 (order not a list): now and order are $s"
}

# Bug it catches: a question asked in the second the kept snapshot's build began is in that snapshot, and its line
# counts as one since (time at snapshotAt or later), so ASKSNOW took the unanswered question out of needsYou.asks.
t_snapkeptasksame() {
  local s
  setup '[]'
  keptsnap '{"needsYou": {"asks": [{"card": "c20261117T100000-r-3", "issue": 3, "question": "q", "since": "PH"}]}}'
  jq -c --arg t "$KEPTAT" '.needsYou.asks[0].since = $t' "$ST/snapshot.json" > "$ST/snapshot.json.new" \
    && touch -r "$ST/snapshot.json" "$ST/snapshot.json.new" && mv -f "$ST/snapshot.json.new" "$ST/snapshot.json" || fail "the ask's time could not be set"
  keptline c20261117T100000-r-3 3 picked 2026-11-17T10:00:00Z
  keptline c20261117T100000-r-3 3 decision "$KEPTAT" '{"result": "", "decision": {"question": "q", "options": ["a", "b"]}}'
  s=$(keptread | jq -c '[.needsYou.asks[].card]')
  [ "$s" = '["c20261117T100000-r-3"]' ] || fail "the ask of the kept snapshot, its decision line of snapshotAt's second ($KEPTAT): asks are $s"
}

# Bug it catches: a card the kept snapshot holds blocked as its filing failed after it landed stays blocked when its
# push ends (rows.jq filingfail), but recordsNow took the pushed line since as its closing line and left it out of
# blocked, so the Board and the Foreman showed it unblocked until the next build.
t_snapkeptpushfiling() {
  local s c=c20261117T100000-r-5 why='the card landed, but its filing failed'
  setup '[]'
  keptsnap "$(jq -cn --arg c "$c" --arg w "$why" '{health: {blocked: [{card: $c, issue: 5, reason: $w, since: "2026-11-17T10:03:00Z"}]}, needsYou: {blocked: []}}')"
  keptline "$c" 5 picked 2026-11-17T10:00:00Z; keptline "$c" 5 landed 2026-11-17T10:02:00Z
  keptline "$c" 5 blocked 2026-11-17T10:03:00Z "$(jq -cn --arg w "$why" '{result: "", reason: $w, filing: true}')"
  keptline "$c" 5 pushed "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  s=$(keptread | jq -c '[.recordsNow.blocked[] | [.card, .since]]')
  [ "$s" = "[[\"$c\",\"2026-11-17T10:03:00Z\"]]" ] || fail "recordsNow.blocked after the push of a card blocked on its failed filing: $s"
}

# The writer cases below build a snapshot, then run a reader, whose background writer (snapwriter) finds the kept
# snapshot due on the clock. writerkept <seconds>: marks the kept snapshot (a field kept, which no build writes), dates
# every file of the case and the state folder <seconds> ago and the GitHub answers' sum (KEPT.gh) now, as a build that
# ended now leaves them. writerend: runs the reader, waits for its writer to end (it dated KEPT.checked under the build
# lock and let go of the lock), and prints true when the kept snapshot is still the one marked: the writer built none.
# writersetup: the case's setup with one open issue: an empty issues list dates ISSUESREAD at each ask of GitHub, an
# input, so the writer would build every time.
writersetup() { setup "$(jq -cs . <(issue 1 2026-11-01 P2))"; }
writerkept() {
  local t
  jq -c '. + {kept: true}' "$ST/snapshot.json" > "$ST/snapshot.json.new" && mv -f "$ST/snapshot.json.new" "$ST/snapshot.json" \
    || fail "the kept snapshot could not be marked"
  printf -v t '%(%Y%m%d%H%M.%S)T' $((EPOCHSECONDS - $1))
  find "$T/$CASE" "$ST" -exec touch -h -t "$t" {} + && touch "$ST/snapshot.json.gh" || fail "the case's files could not be dated $1 s ago"
  # The last writer's look: writerend waits for the next writer's.
  rm -f "$ST/snapshot.json.checked" || fail "the last writer's look could not be removed"
}
# hourmid: a TZ whose local time now is mid-hour (minute 30), so a time minutes ago and the writer's look share one
# local hour: snapsame() builds an idle snapshot of an earlier hour again for that alone (with the survey on), so a
# case of another input that crossed the hour would pass with no check of that input.
hourmid() { local m=$(((90 - 10#$(export TZ=UTC; printf '%(%M)T' -1)) % 60)); printf '<+00%02d>-00:%02d' "$m" "$m"; }
writerend() {
  loop snapshot > /dev/null || fail "the reader failed"
  # wait: the writer runs in the background of the reader; its end is seen only from outside, as its lock let go.
  wait_until "[ -e '$ST/snapshot.json.checked' ] && flock -n '$ST/snapshot.json.lock' true" || fail "the writer did not end"
  jq -r '.kept // false' "$ST/snapshot.json"
}

# Bug it catches: snapsame() kept an idle snapshot built in an earlier hour only when the test-speed survey, whose
# next date moves at the hour, was on; with the survey off (the setup's pack), the snapshot was built again each hour.
# With a weekly survey at 03:00 it still builds again: kept at 03:30 on a Monday (CONVEYOR_NOW, read in UTC), the
# snapshot names that Monday, and at 04:30 the next Monday; a writer that kept it would name a date already gone.
t_snapwritehour() {
  local -x TZ=UTC
  local mon s
  mon=$(jq -n '"2026-11-30T03:30:00Z" | fromdate') || fail "Monday 03:30 could not be read"
  writersetup
  loop snapshot --fresh > /dev/null || fail "no snapshot"
  writerkept 7200
  [ "$(writerend)" = true ] || fail "the writer built an idle snapshot of an earlier hour with the survey off"
  loop test-settings survey weekly > /dev/null && loop test-settings survey-hour 3 > /dev/null || fail "the weekly survey at 03:00 could not be set"
  s=$(CONVEYOR_NOW=$mon loop snapshot --fresh | jq -r '.tests.settings.survey.next')
  [ "$s" = 2026-11-30 ] || fail "the survey's next date of a snapshot at Monday 03:30: $s"
  writerkept 7200
  s=$(CONVEYOR_NOW=$((mon + 3600)) writerend)
  [ "$s" = false ] || fail "the writer kept an idle snapshot of an earlier hour with the weekly survey on"
  s=$(jq -r '.tests.settings.survey.next' "$ST/snapshot.json")
  [ "$s" = 2026-12-07 ] || fail "the survey's next date of the snapshot the writer built at Monday 04:30: $s"
}

# Bug it catches: GitHub's limit (GHLIMIT) ended after the kept snapshot's build, and no input changed, so the writer
# kept the snapshot whose health said picking waits for GitHub's limit until the next GitHub answer changed.
t_snapwriteghlimit() {
  local -x TZ
  TZ=$(hourmid)
  writersetup
  jq -cn --arg u "$(utcat $((EPOCHSECONDS + 3600)))" '{until: $u}' > "$ST/ghlimit" || fail "ghlimit could not be written"
  loop snapshot --fresh | jq -e '.health.reason | strings | contains("GitHub")' > /dev/null || fail "the snapshot's reason does not name GitHub's limit"
  jq -cn --arg u "$(utcat $((EPOCHSECONDS - 10)))" '{until: $u}' > "$ST/ghlimit" || fail "ghlimit could not be written"
  writerkept 120
  [ "$(writerend)" = false ] || fail "the writer kept a snapshot whose GitHub limit ended after its build"
  jq -e '(.health.reason // "") | contains("GitHub") | not' "$ST/snapshot.json" > /dev/null && return
  fail "the snapshot built after GitHub's limit ended still names it: $(jq -c .health.reason "$ST/snapshot.json")"
}

# Bug it catches (#2627): `bench swe runs archive` changes only bench/swe/runs.jsonl, which snapinputs() did not
# watch, so an idle belt kept a snapshot with the old bench.runsKey and the Board went on counting the archived run.
# `bench swe runs delete` of the last run removes the file, which is newer than nothing: the deleted run was kept.
t_snapwriteruns() {
  writersetup
  loop snapshot --fresh > /dev/null || fail "no snapshot"
  mkdir -p "$ST/bench/swe" || fail "the bench folder could not be made"
  writerkept 120
  echo '{}' > "$ST/bench/swe/runs.jsonl" || fail "runs.jsonl could not be written"
  [ "$(writerend)" = false ] || fail "the writer kept the snapshot after runs.jsonl changed"
  writerkept 120
  rm "$ST/bench/swe/runs.jsonl" || fail "runs.jsonl could not be removed"
  [ "$(writerend)" = false ] || fail "the writer kept the snapshot after runs.jsonl was removed"
}

# Bug it catches: a `watch` feed's refresh removes its issues file when gh cannot list the issues (github(),
# lib/issues.sh), and a build from that live feed was refused whole as if the feed folder were removed. The build's
# pause hook (CONVEYOR_SNAP_HOOK, at copied) removes the file as the refresh does.
t_snapfeedissues() {
  local f=$T/$CASE/feed out
  setup "$(jq -cs . <(issue 1 2026-11-01 P2))"
  mkdir -p "$f" && loop github "$f" && [ -e "$f/issues" ] || fail "the feed could not be read"
  printf '#!/bin/sh\n[ "$1" != copied ] || rm -f "%s/issues"\n' "$f" > "$T/$CASE/hook" && chmod +x "$T/$CASE/hook" || fail "the hook could not be written"
  out=$(CONVEYOR_GITHUB=$f CONVEYOR_SNAP_HOOK=$T/$CASE/hook loop snapshot --fresh 2>&1) || fail "the build from the live feed whose issues file a refresh removed failed: $out"
  [ ! -e "$f/issues" ] || fail "the hook did not remove the feed's issues file"
}

# snapback: the kept snapshot dated 20 s back, so a line stamped now is one since its build. snapkept: a plain
# `snapshot` read with the kept lock held, so no build replaces the kept snapshot while it is read.
snapback() {
  local t; printf -v t '%(%Y%m%d%H%M.%S)T' $(($(date +%s) - 20))
  touch -t "$t" "$ST/snapshot.json" "$ST/snapshot.json.at" || fail "the kept snapshot's time could not be set"
}
snapkept() {
  local lk rc; exec {lk}>>"$ST/snapshot.json.lock" && flock "$lk" || fail "the kept lock could not be held"
  loop snapshot; rc=$?; exec {lk}>&-; return $rc
}

# Self-heals list, two bugs of snapsame() (commands/snapshot.sh), which keeps an idle kept snapshot for up to SNAPIDLE
# seconds while its inputs are the same. It is called as `conveyor.sh snapshot` loads it (its EXIT trap, after
# `snapshot --times` exits): the writer that calls it runs in the background, and its one outcome a read could see is
# a build that did not happen. Bug 1: the sum of GitHub's answers counted a cardparents.new that `conveyor.sh github`
# had not yet moved into place, so an idle belt was built again. Bug 2: another project's day file (the all-projects
# daily limit of the host file, which health reads) was no input, so health said the loop runs for minutes after the
# other project's spend passed the limit; and, the review's, the other project's day file was looked for in its main's
# conveyor/state when the host file's stateDir is its state folder: the host file's main is that project's real path,
# and its record names it by a link (`conveyor.sh state-dir` follows it).
t_snapsamesums() {
  local o=$T/$CASE/other sd=$T/$CASE/otherstate
  setup '[]'
  mkdir -p "$XDG_CONFIG_HOME/conveyor" "$o/conveyor/state" "$sd" && ln -s "$o" "$T/$CASE/otherlink" && echo '{"usd":0.5}' > "$sd/cards.jsonl.day" \
    && jq -n --arg m "$R" --arg o "$o" --arg l "$T/$CASE/otherlink" --arg sd "$sd" \
      '{main: $o, stateDir: $sd, dayUsd: 1, records: [{repo: "belt", main: $m}, {repo: "other", main: $l}]}' > "$XDG_CONFIG_HOME/conveyor/host.json" \
    || fail "the host file could not be made"
  loop snapshot --fresh > /dev/null || fail "no snapshot"
  snapsamenow() { ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards; trap 'if snapsame; then echo same >&3; else echo due >&3; fi' EXIT
    . "$SRC/conveyor.sh" snapshot --times > /dev/null 2>&1 ) 3>&1; }
  [ "$(snapsamenow)" = same ] || fail "snapsame() did not keep the snapshot it had just built"
  echo '{"x":1}' > "$ST/snapgh/cardparents.new" || fail "the half-written answer could not be made"
  [ "$(snapsamenow)" = same ] || fail "snapsame() counted a cardparents.new that github() had not moved into place"
  echo '{"usd":0.9}' > "$sd/cards.jsonl.day" || fail "the other project's day file could not be written"
  [ "$(snapsamenow)" = due ] || fail "snapsame() kept the snapshot after another project's day spend changed in the host file's stateDir $sd"
}

# Self-heals list. Bug: after a retry gave back a blocked card of an issue the owner holds, the kept snapshot moved
# that issue from open.split's labelOrRule to you but left its countIn (the Board's count filters) at labelOrRule; a
# card that then started rebuilt open.split from those countIn, and put the issue back under labelOrRule. #7 is held
# by the owner and has a blocked card; the Foreman's retry (CONVEYOR_RETRYBY=foreman, as foreman/lib.sh ask() gives
# it) takes the card's lines out and leaves the owner's hold, and a card of #8 starts.
t_snapgoneowner() {
  local s c=c20261101T000000-belt-7
  setup "$(jq -cs . <(issue 7 2026-11-01 P2) <(issue 8 2026-11-01 P2))"
  loop control hold 7 > /dev/null || fail "control hold 7 failed"
  jq -cn --arg c "$c" '({step: "picked", result: "ok", reason: ""}, {step: "blocked", result: "blocked", reason: "build: stuck"})
    | {card: $c, issue: 7} + . + {time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, sha: ""}' >> "$ST/cards.jsonl"
  s=$(loop snapshot --fresh) && jq -e '.open | ([.issues[] | select(.issue == 7) | .countIn] == ["labelOrRule"]) and .split.labelOrRule == 1' <<<"$s" > /dev/null \
    || fail "the build did not count #7, held by the owner and its blocked card, under labelOrRule: $(jq -c '.open | {split, held}' <<<"$s")"
  CONVEYOR_RETRYBY=foreman loop retry 7 --no-decision > /dev/null 2>&1 && ! grep -q "\"card\":\"$c\"" "$ST/cards.jsonl" || fail "the Foreman's retry 7 left the card's lines: $(cat "$ST/cards.jsonl")"
  snapback
  jq -cn --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '{card: "c20261101T000000-belt-8", issue: 8, step: "picked", time: $t, tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", title: "t"}' >> "$ST/cards.jsonl"
  s=$(snapkept) && jq -e '.open | ([.issues[] | select(.issue == 7) | .countIn] == ["you"]) and .split.you == 1 and .split.labelOrRule == 0 and .split.belt == 1' <<<"$s" > /dev/null \
    || fail "the kept snapshot after the retry and #8's start does not count #7 as held by you in both its countIn and open.split: $(jq -c '.open | {split, issues: [.issues[] | {issue, countIn}]}' <<<"$s")"
}

# Self-heals list. Bug it would catch: a card that starts on an issue held only as landed and open (open.held's
# landedOpen) in a kept snapshot whose issues have no countIn (an older build's) must move that count from
# split.landedOpen to belt; with no test, a reader that took it from labelOrRule, or from nothing, passed.
t_snapstartlandedopen() {
  local s
  setup "$(jq -cs . <(issue 9 2026-11-01 P2))"
  loop snapshot --fresh > /dev/null || fail "no snapshot"
  jq -c '.open.held = [{issue: 9, reasons: [{kind: "card", step: "landed", card: "c0-9"}], landedOpen: {unmet: 1}}] | .open.issues |= map(del(.countIn))
      | .open.split = {queued: 0, you: 0, labelOrRule: 2, landed: 0, landedOpen: 1, belt: 0}' "$ST/snapshot.json" > "$ST/snapshot.json.new" \
    && mv "$ST/snapshot.json.new" "$ST/snapshot.json" || fail "the kept snapshot could not be set"
  snapback
  jq -cn --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '{card: "c20261101T000000-belt-9", issue: 9, step: "picked", time: $t, tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", title: "t"}' >> "$ST/cards.jsonl"
  s=$(snapkept) && [ "$(jq -c '.open.split | [.landedOpen, .labelOrRule, .belt]' <<<"$s")" = '[0,2,1]' ] \
    || fail "the card started on #9 (landed and open) did not move its count from landedOpen to belt: $(jq -c '.open.split' <<<"$s")"
}

# Self-heals review, two bugs of a kept belt row that a step line since moves (STEPSNOW, commands/snapshot.sh). Bug 1:
# a test pass before the first review (pretest()'s line, before: "review", lib/cardland.sh) put the row at landing
# while that review ran, not at review as rows.jq does. Bug 2: the row took the new step but kept the time of its step
# before as stepAt, the Board's "At this step since".
t_snapstepnow() {
  local s t c=c20261101T000000-belt-7
  setup "$(jq -cs . <(issue 7 2026-11-01 P2))"
  jq -cn --arg c "$c" '({step: "picked", time: "2026-11-01T00:00:00Z"}, {step: "brief", time: "2026-11-01T00:00:30Z"})
    | {card: $c, issue: 7} + . + {tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""}' >> "$ST/cards.jsonl"
  s=$(loop snapshot --fresh) && jq -e --arg c "$c" 'any(.belt[]; .card == $c and .step == "build")' <<<"$s" > /dev/null \
    || fail "the snapshot built while $c builds has no build row of it: $(jq -c '.belt' <<<"$s")"
  snapback; t=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  jq -cn --arg c "$c" --arg t "$t" '{card: $c, issue: 7, step: "test", time: $t, tokens: {claude: 0, codex: 0}, result: "pass", sha: "", reason: "", before: "review"}' >> "$ST/cards.jsonl"
  s=$(snapkept) && jq -e --arg c "$c" --arg t "$t" 'any(.belt[]; .card == $c and .step == "review" and .stepAt == $t)' <<<"$s" > /dev/null \
    || fail "the kept snapshot read after $c's test pass before its first review (at $t) does not show it at review since then: $(jq -c --arg c "$c" '[.belt[] | select(.card == $c) | {step, stepAt}]' <<<"$s")"
}

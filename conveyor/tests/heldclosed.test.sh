#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the control record's held list as adopted() (lib/control.sh) keeps it against the open issues: a
# closed issue leaves it, and a reopened one comes back held.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/heals.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/judge.sh"

# The control record of the case with <jq filter> applied to it, saved where the engine reads it.
heldrec() { # <jq filter>
  local c; c=$(loop control) && jq -c "$1" <<<"$c" > "$ST/control.json" || fail "the control record could not be set to $1: $c"
}

# Bug caught: a number left held only on a release, never when its issue closed, so the held list grew to hundreds of
# closed issues and every read of the record carried them. Open issues #5 and #7; held and startSeen have #3 (closed),
# #5 (open) and #9 (above every open issue: filed after the list was read). adopt(), as a pick saves it, drops #3 from
# both and keeps #5 and #9; an empty list (no open issue read) drops nothing, and a saved record with no held or
# startSeen (read through ctl, as every caller reads it) adopts with both empty.
t_heldclosed() {
  setup "[$(issue 5 2026-01-01), $(issue 7 2026-01-01)]"
  heldrec 'del(.held, .startSeen)'
  fx_in 'adopted "$(ctl)" "$(cat "$STUB/issues.json")" | jq -c "[.held, .startSeen]"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '[[],[]]' ] \
    || fail "a saved record with no held or startSeen did not adopt with both empty (exit $RC): $(cat "$T/$CASE/run.out")"
  heldrec '.held = [3, 5, 9] | .startSeen = [3, 5, 9]'
  fx_in 'adopted "$(ctl)" "[]" "$(ctl)" | jq -c "[.held, .startSeen]"
    locked adopt "$(cat "$STUB/issues.json")" "$(ctl)" && ctl | jq -c "[.held, .startSeen]"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '[[3,5,9],[3,5,9]]
[[5,9],[5,9]]' ] || fail "held and startSeen against the open issues 5 and 7 (an empty list, then adopt; exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug caught: the Board's snapshot, building from a list read before `control hold 5` (or `control release 5`) of a
# reopened #5, dropped the hold (or the release, so a later read held #5 again); and, with that fixed by dropping
# nothing from a kept list, it never let a closed issue leave, so a reopened one stayed queued. Only #7 is open. The
# snapshot's list (SNAPGH, --fresh) is read at CONVEYOR_NOW, in 2001: before the hold and the release, which keep #5.
# Then the record is dated 2000, before the list: #5 leaves startSeen, and once reopened it is held again.
# The real `control` and `snapshot` commands run here: the loss was in what the snapshot read against what control wrote.
t_heldclosedboard() {
  local out
  setup "[$(issue 7 2026-01-01)]"
  heldrec '.held = [] | .startSeen = []'
  snapheld() { # <CONVEYOR_NOW> <[held, startSeen] expected> <what happened>
    out=$(CONVEYOR_NOW=$1 loop snapshot --fresh 2>&1 >/dev/null) || fail "the snapshot at $1 failed ($3): $out"
    [ "$(jq -c '[.held, .startSeen]' "$ST/control.json")" = "$2" ] || fail "$3: held and startSeen are $(jq -c '[.held, .startSeen]' "$ST/control.json"), not $2"
  }
  out=$(loop control hold 5 2>&1) || fail "control hold 5 failed: $out"
  snapheld 1000000000 '[[5],[]]' "a snapshot from a list read before control hold 5 dropped the hold"
  out=$(loop control release 5 2>&1) || fail "control release 5 failed: $out"
  snapheld 1000000060 '[[],[5]]' "a snapshot from a list read before control release 5 dropped the release"
  touch -t 200001010000 "$ST/control.json" || fail "the record's time could not be set"
  snapheld 1000000120 '[[],[]]' "a snapshot from a list read after the record's last write kept the closed #5"
  jq -c ". + [$(issue 5 2026-01-01) + {stateReason: \"REOPENED\"}]" "$STUB/issues.json" > "$STUB/i.new" \
    && mv "$STUB/i.new" "$STUB/issues.json" || fail "#5 could not be reopened"
  snapheld 1000000180 '[[5],[5]]' "a snapshot after #5 was reopened did not hold it again"
}

# The snapshot at <CONVEYOR_NOW> (its list of open issues, SNAPGH, read then), and the record's [held, startSeen] after
# it. The real `snapshot` command runs: the loss was in what the snapshot read against what control wrote.
snapcap() { # <CONVEYOR_NOW> <[held, startSeen] expected> <what happened>
  local out
  out=$(CONVEYOR_NOW=$1 loop snapshot --fresh 2>&1 >/dev/null) || fail "the snapshot at $1 failed ($3): $out"
  [ "$(jq -c '[.held, .startSeen]' "$ST/control.json")" = "$2" ] || fail "$3: held and startSeen are $(jq -c '[.held, .startSeen]' "$ST/control.json"), not $2"
}

# Runs `control <args>`, each in turn at <CONVEYOR_NOW>, inside the next snapshot's read of the open issues: the gh
# stub sources $STUB/list-cmd in `gh issue list --state open`, after openissues() (lib/issues.sh) dated the read and
# before the snapshot adopts. So the writer acts while the real reader is in flight. inflightran checks they ran there.
inflight() { # <CONVEYOR_NOW> <control args> [<control args> ...]
  local now=$1 a cmd=; shift
  for a; do cmd+=" && CONVEYOR_NOW=$now CONVEYOR_MAIN=${R@Q} CONVEYOR_CARDS=${T@Q}/${CASE@Q}/cards bash ${SRC@Q}/conveyor.sh control $a"; done
  rm -f "$STUB/inflight.rc"
  echo "[ \"\$4\" != open ] || { rm -f \"\$STUB/list-cmd\"; { true$cmd; } > \"\$STUB/inflight.out\" 2>&1; echo \$? > \"\$STUB/inflight.rc\"; }" > "$STUB/list-cmd"
}
inflightran() { # <what ran>
  [ ! -e "$STUB/list-cmd" ] && [ "$(cat "$STUB/inflight.rc" 2>&1)" = 0 ] \
    || fail "$1 did not run inside the snapshot's read of the open issues (exit $(cat "$STUB/inflight.rc" 2>&1)): $(cat "$STUB/inflight.out" 2>&1)"
}

# Bug caught (E1): a write to the record after the list was read that holds and releases nothing (`control cap 2`)
# made the snapshot keep a closed #5 in startSeen, as for a hold or release, so #5 reopened before the next read showed
# queued. Only #7 is open. #5 is released at 2001-09-09T01:46:40Z, with no snapshot after it; the list is read a
# minute later, and `control cap 2` writes the record during that snapshot, after its read began (inflight). The
# snapshot drops #5 from startSeen and keeps the cap; once reopened, #5 is held again.
t_heldclosedcap() {
  local out
  setup "[$(issue 7 2026-01-01)]"
  heldrec '.held = [5] | .startSeen = []'
  out=$(CONVEYOR_NOW=1000000000 loop control release 5 2>&1) || fail "control release 5 failed: $out"
  inflight 1000000060 'cap 2'
  snapcap 1000000060 '[[],[]]' "after control cap 2 during the snapshot, a snapshot from a list read after the release kept the closed #5"
  inflightran "control cap 2"
  [ "$(jq -c .cap "$ST/control.json")" = 2 ] || fail "the snapshot lost the cap written during its read: $(jq -c .cap "$ST/control.json")"
  jq -c ". + [$(issue 5 2026-01-01) + {stateReason: \"REOPENED\"}]" "$STUB/issues.json" > "$STUB/i.new" \
    && mv "$STUB/i.new" "$STUB/issues.json" || fail "#5 could not be reopened"
  snapcap 1000000120 '[[5],[5]]' "a snapshot after #5 was reopened did not hold it again"
}

# Bug caught: the first `control cap` after an upgrade, on a record an older engine wrote (no hold time beside it), left
# no hold time and made the record newer than the list, so the snapshot kept the closed #5 in startSeen and it came back
# queued once reopened. #5 is released at 2001-09-09T01:46:40Z by the old engine (its hold time removed); the list is
# read a minute later, and `control cap 2` (now) writes after that read: #5 leaves startSeen, and is held once reopened.
t_heldclosedupgrade() {
  local out
  setup "[$(issue 7 2026-01-01)]"
  heldrec '.held = [5] | .startSeen = []'
  out=$(CONVEYOR_NOW=1000000000 loop control release 5 2>&1) || fail "control release 5 failed: $out"
  rm -f "$ST/control.json.heldat" && touch -d @1000000000 "$ST/control.json" || fail "the old engine's record could not be set"
  out=$(loop control cap 2 2>&1) || fail "control cap 2 failed: $out"
  snapcap 1000000060 '[[],[]]' "after the first control cap 2 on an old record, a snapshot from a list read after the release kept the closed #5"
  jq -c ". + [$(issue 5 2026-01-01) + {stateReason: \"REOPENED\"}]" "$STUB/issues.json" > "$STUB/i.new" \
    && mv "$STUB/i.new" "$STUB/issues.json" || fail "#5 could not be reopened"
  snapcap 1000000120 '[[5],[5]]' "a snapshot after #5 was reopened did not hold it again"
}

# Bug caught (E2): a release then a hold after the list was read put held, startSeen and released back as a snapshot
# before the read had seen them, and the snapshot took the list as fresh and dropped the hold. #5 is held and in
# startSeen, with no release; a snapshot at 2001-09-09T01:45:40Z reads #5 and #7 open. #5 closes; the next snapshot
# reads the list at 01:46:40Z (#7 alone), and during it, after its read began (inflight), `control release 5` and
# `control hold 5` run at 01:47:10Z: #5 stays held.
t_heldclosedrehold() {
  setup "[$(issue 5 2026-01-01), $(issue 7 2026-01-01)]"
  heldrec '.held = [5] | .startSeen = [5] | del(.released)'
  snapcap 999999940 '[[5],[5]]' "a snapshot with #5 open dropped it"
  jq -c 'map(select(.number != 5))' "$STUB/issues.json" > "$STUB/i.new" && mv "$STUB/i.new" "$STUB/issues.json" || fail "#5 could not be closed"
  inflight 1000000030 'release 5' 'hold 5'
  snapcap 1000000000 '[[5],[5]]' "a snapshot from a list read before control release 5 and hold 5 dropped the hold"
  inflightran "control release 5 and hold 5"
}

# Bug caught: the engine's own writes (ctlput()) of held, startSeen or released left no time beside the record, so the
# snapshot took a list read before them as fresh, or one that changes none of them (cap) dated the record's lists.
# Bug caught too: the first cap on a record with no hold time (an older engine's) left none, so a cap after the list was
# read hid a close; it is stamped at the record's own time (01:30:00Z), and the hold and the next cap date it as before.
# The record has no released key, as an older engine wrote it: the cap stamped now, as if it changed released.
t_heldclosedstamp() {
  setup "[$(issue 7 2026-01-01)]"
  heldrec '.held = [] | .startSeen = [] | del(.released)'
  fx_in 'at() { [ -e "$CONTROL.heldat" ] && cat "$CONTROL.heldat" || echo none; }
    rm -f "$CONTROL.heldat"; touch -d @999999000 "$CONTROL"
    export CONVEYOR_NOW=1000000000; ctlput "$(ctl)" "$(ctl | jq -c ".cap = 2")" && echo "cap: $(at)"
    export CONVEYOR_NOW=1000000060; ctlput "$(ctl)" "$(ctl | jq -c ".held = [9]")" && echo "held: $(at)"
    export CONVEYOR_NOW=1000000120; ctlput "$(ctl)" "$(ctl | jq -c ".cap = 3")" && echo "cap: $(at) $(jq -c "[.cap, .held]" "$CONTROL")"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = 'cap: 2001-09-09T01:30:00Z
held: 2001-09-09T01:47:40Z
cap: 2001-09-09T01:47:40Z [3,[9]]' ] || fail "ctlput's hold times (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug caught: a list read while #3 was closed dropped #3 after the owner reopened it and ran `control hold 3` or
# `control release 3` before the next read, so the hold was lost, or the release was and the next read held #3 again.
# The turn's record (seen) is read before the list (#5 and #7 open); hold 3, then adopt with it: #3 stays held. Then
# release 3 the same way: #3 stays in startSeen. With no seen (a list of unknown age) nothing leaves either.
t_heldclosedafter() {
  local seen out
  setup "[$(issue 5 2026-01-01), $(issue 7 2026-01-01)]"
  heldrec '.held = [] | .startSeen = []'
  seen=$(jq -c . "$ST/control.json")
  out=$(loop control hold 3 2>&1) || fail "control hold 3 failed: $out"
  fx_in "locked adopt \"\$(cat \"\$STUB/issues.json\")\" '$seen' && ctl | jq -c '[.held, .startSeen]'
    loop control release 3 >/dev/null 2>&1 && locked adopt \"\$(cat \"\$STUB/issues.json\")\" '$seen' && ctl | jq -c '[.held, .startSeen]'
    adopted \"\$(ctl)\" \"\$(cat \"\$STUB/issues.json\")\" | jq -c '[.held, .startSeen]'"
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '[[3],[]]
[[],[3]]
[[],[3]]' ] || fail "a hold, then a release, of #3 after the list was read (adopt with the record read before it; exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug caught: a closed issue opened again was never held again, as nothing read why an issue was open. asked() reads
# each issue's stateReason (the stub gives only the fields asked for), and adopt() holds #6 (REOPENED, not in
# startSeen) and adds it to startSeen; #5 (REOPENED but in startSeen: released before) and #7 (no stateReason) stay
# queued. After `control release 6`, the next turn's adopt does not hold #6 again.
t_heldreopened() {
  setup "[$(issue 5 2026-01-01), $(issue 6 2026-01-01), $(issue 7 2026-01-01)]"
  jq -c 'map(if .number == 5 or .number == 6 then .stateReason = "REOPENED" else . end)' "$STUB/issues.json" > "$STUB/i.new" \
    && mv "$STUB/i.new" "$STUB/issues.json" || fail "the issues could not be marked reopened"
  heldrec '.held = [] | .startSeen = [5]'
  local turn='i=$(asked) && locked adopt "$i" && ctl | jq -c "[.held, .startSeen]"' out
  fx_in "$turn"
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '[[6],[5,6]]' ] \
    || fail "a turn did not hold the reopened #6 alone (exit $RC): $(cat "$T/$CASE/run.out")"
  out=$(loop control release 6 2>&1) || fail "control release 6 failed: $out"
  fx_in "$turn"
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '[[],[5,6]]' ] \
    || fail "the turn after control release 6 held #6 again (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug caught: the self-heals sort read the open issues with no stateReason, so it took a reopened finding issue the
# next pick holds as not held, and could move its finding off and close it. #6 is REOPENED and not in startSeen: the
# sort passes over it. #7, the same finding issue with no stateReason, is sorted: the sort did read the issues.
t_heldreopenedsort() {
  local b out
  b=$(fubody '[P2] a.txt:1 a stale label until the next poll. Proof: a.txt:1')
  judging "[$(hissue 6 '[P2] a.txt:1 a stale label until the next poll' "$b" bug P2), $(hissue 7 '[P2] a.txt:1 a stale label until the next poll' "$b" bug P2)]"
  jq -c 'map(if .number == 6 then .stateReason = "REOPENED" else . end)' "$STUB/issues.json" > "$STUB/i.new" \
    && mv "$STUB/i.new" "$STUB/issues.json" || fail "#6 could not be marked reopened"
  rm -f "$ST/healssort.jsonl"
  out=$(loop heals sort 2>&1) || fail "heals sort failed: $out"
  [ "$(jq -c '[.items[].issue]' "$ST/healssort.jsonl" 2>&1)" = '[7]' ] \
    || fail "the sort did not sort #7 alone, passing over the reopened #6: $out $(cat "$ST/healssort.jsonl" 2>&1)"
}

# Bug caught: a release stamped ($CONTROL.heldat, ctlstamp()) in the second the loop's read of the open issues began
# gave the list a readAt equal to the stamp, and the Board's snapshot (listsseen()) takes that as a write after the
# read: a closed issue stayed in startSeen and went to Queue, not held, once reopened. openissues() now begins its read
# in a later second. Also caught: a release that ends after that check and before GitHub's answer (gh below stamps
# it inside the first ask) ties with readAt the same way; the list is read again, so readAt is past it, after two asks.
# A fixed clock (CONVEYOR_NOW) never moves, so it does not wait: readAt is then that clock's second.
# The first two parts read the real clock, as the stamp and the read are ordered by its seconds alone.
t_heldreadstart() {
  setup "[$(issue 7 2026-01-01)]"
  fx_in 'unset CONVEYOR_NOW; clock > "$CONTROL.heldat" && h=$(cat "$CONTROL.heldat") && r=$(openissues number | jq -r ".[0].readAt") \
      && { [[ $r > $h ]] && echo later || echo "readAt $r, stamp $h"; }
    echo 2001-09-09T01:46:40Z > "$CONTROL.heldat"; asks=$T/$CASE/asks; : > "$asks"
    gh() { [ -s "$asks" ] || clock > "$CONTROL.heldat"; echo ask >> "$asks"; command gh "$@"; }
    r=$(openissues number | jq -r ".[0].readAt") && h=$(cat "$CONTROL.heldat") && { [[ $r > $h ]] && echo later || echo "readAt $r, stamp $h"; }
    wc -l < "$asks"; unset -f gh
    export CONVEYOR_NOW=1000000000; clock > "$CONTROL.heldat" && openissues number | jq -r ".[0].readAt"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = 'later
later
2
2001-09-09T01:46:40Z' ] || fail "the read of the open issues against a hold stamped in its second, then a release during its first ask (exit $RC): $(cat "$T/$CASE/run.out")"
}

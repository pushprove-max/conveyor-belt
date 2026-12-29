#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: cards with no GitHub issue depending on a landed card's follow-ups, and issuesread.json freshness.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/pick.sh" # pickfn()

# depfu: a card with no GitHub issue whose text says `Depends on: #7`, released for the pick, and #7's card landed with
# its follow-ups to file, then filed its one follow-up, #9, at 00:00:02 (as cardland() writes the lines).
depfu() {
  setup '[]'
  local out id; loop control rules foremanissues=off > /dev/null || fail "control rules foremanissues=off was refused"
  out=$(loop card 'Use 7' $'Build on #7.\n\nDepends on: #7' 2>&1) || fail "card queued no card with no issue: $out"
  id=$(jq -r '.cards[0].id' "$ST/testactions/cards.json") && loop control release "$id" > /dev/null 2>&1 || fail "the queued card could not be released: $out"
  jq -cn '{card: "k7", issue: 7, tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""} as $b
    | ($b + {step: "picked", time: "2026-11-01T00:00:00Z"}), ($b + {step: "landed", time: "2026-11-01T00:00:01Z", sha: "abc1234", product: false, filing: true}),
      ($b + {step: "filed", time: "2026-11-01T00:00:02Z", followups: [9]})' >> "$ST/cards.jsonl" || fail "the fixture could not be made"
}
# Bug caught (#3050): #9 was closed on GitHub without landing and no open issue was left; an empty list has no readAt,
# so the card that depends on #7 waited for good. The read's time (issuesread.json, after the filed line) frees it.
t_depfuclosed() {
  depfu
  printf '{"readAt":"2026-11-01T00:00:05Z"}\n' > "$ST/issuesread.json"
  fx_in 'locked pick "" "" "[]"'
  [[ $(cat "$T/$CASE/run.out") == c*-0\ 0\ false ]] \
    || fail "with #7 landed, its one follow-up #9 closed and no open issue, the pick did not take the card that depends on #7: $(cat "$T/$CASE/run.out")"
}
# Bug it would catch: a read time that frees the card while the follow-up #9 is still open (held, so not picked itself).
t_depfuopen() {
  depfu
  printf '{"readAt":"2026-11-01T00:00:05Z"}\n' > "$ST/issuesread.json"
  loop control hold 9 > /dev/null || fail "control hold 9 was refused"
  fx_in 'locked pick "" "" "$(issue 9 2026-11-01T00:00:02Z P1 | jq -c "[. + {readAt: \"2026-11-01T00:00:05Z\"}]")"'
  [ "$RC" = 0 ] && ! grep -q '^c' "$T/$CASE/run.out" \
    || fail "with #7's follow-up #9 open, the pick took the card that depends on #7, or failed (exit $RC): $(cat "$T/$CASE/run.out")"
}
# Bug it would catch: an empty list read as free with no read time at all; with no issuesread.json, as before, the card waits.
t_depfunofile() {
  depfu
  rm -f "$ST/issuesread.json"
  fx_in 'locked pick "" "" "[]"'
  [ "$RC" = 0 ] && ! grep -q '^c' "$T/$CASE/run.out" \
    || fail "with no issuesread.json, the pick took the card that depends on #7, or failed (exit $RC): $(cat "$T/$CASE/run.out")"
}
# Bug it would catch: an empty answer that keeps no read time. openissues() writes the time its read began to
# issuesread.json when a full read finds no open issue; a failed read, a filtered read (gh arguments: `pushable`'s
# --label read of the follow-ups, which can be empty while #9 is open) and a read that finds an issue open leave it.
t_depfuread() {
  setup '[]'
  CONVEYOR_NOW=1764590400 pickfn openissues number,title,body > /dev/null || fail "the open issues could not be listed: $(cat "$T/$CASE/err")"
  [ "$(cat "$ST/issuesread.json")" = '{"readAt":"2025-12-01T12:00:00Z"}' ] || fail "an empty read did not keep its time: $(cat "$ST/issuesread.json" 2>&1)"
  CONVEYOR_NOW=1764594000 pickfn openissues number --label follow-up > /dev/null || fail "the filtered read failed: $(cat "$T/$CASE/err")"
  [ "$(cat "$ST/issuesread.json")" = '{"readAt":"2025-12-01T12:00:00Z"}' ] || fail "a filtered read wrote its time: $(cat "$ST/issuesread.json")"
  issue 9 2025-12-01T00:00:00Z | jq -cs . > "$STUB/issues.json"
  CONVEYOR_NOW=1764594000 pickfn openissues number,title,body > /dev/null || fail "the read of #9 failed: $(cat "$T/$CASE/err")"
  [ "$(cat "$ST/issuesread.json")" = '{"readAt":"2025-12-01T12:00:00Z"}' ] || fail "a read that found #9 open wrote its time: $(cat "$ST/issuesread.json")"
  echo '[]' > "$STUB/issues.json"; echo 'exit 1' > "$STUB/list-cmd" # the stub's gh issue list fails
  ! CONVEYOR_NOW=1764594000 pickfn openissues number,title,body > /dev/null || fail "openissues passed with gh failing"
  [ "$(cat "$ST/issuesread.json")" = '{"readAt":"2025-12-01T12:00:00Z"}' ] || fail "a failed read wrote its time: $(cat "$ST/issuesread.json")"
}
# Bug it would catch (self-heals): each empty full read wrote a new time to issuesread.json, so the Board's feed
# (watch.py github_files) and the kept snapshot's inputs (snapinputs) saw a change at every poll of an idle belt and
# built the snapshot again. A kept time after the card records' last write (11:00) frees no card that a newer time
# would: the 13:00 read keeps 12:00. After a record line at 12:30, the 14:00 read writes its time again.
t_depfuidle() {
  setup '[]'
  TZ=UTC touch -t 202512011100.00 "$ST/cards.jsonl" || fail "the card records could not be dated"
  CONVEYOR_NOW=1764590400 pickfn openissues number,title,body > /dev/null || fail "the 12:00 read failed: $(cat "$T/$CASE/err")"
  CONVEYOR_NOW=1764594000 pickfn openissues number,title,body > /dev/null || fail "the 13:00 read failed: $(cat "$T/$CASE/err")"
  [ "$(cat "$ST/issuesread.json")" = '{"readAt":"2025-12-01T12:00:00Z"}' ] \
    || fail "with records last written at 11:00, the 13:00 empty read did not keep the 12:00 time: $(cat "$ST/issuesread.json" 2>&1)"
  TZ=UTC touch -t 202512011230.00 "$ST/cards.jsonl" || fail "the card records could not be dated"
  CONVEYOR_NOW=1764597600 pickfn openissues number,title,body > /dev/null || fail "the 14:00 read failed: $(cat "$T/$CASE/err")"
  [ "$(cat "$ST/issuesread.json")" = '{"readAt":"2025-12-01T14:00:00Z"}' ] \
    || fail "with a record line at 12:30, the 14:00 empty read kept the older time: $(cat "$ST/issuesread.json")"
  # Bug it catches: an idle full-suite run writes fulltest.jsonl without touching cards.jsonl; keeping an older
  # issuesread.json timestamp left the closed fix issue open in parts.fulltest().
  echo '{"time":"2025-12-01T14:30:00Z"}' > "$ST/fulltest.jsonl" \
    && TZ=UTC touch -t 202512011430.00 "$ST/fulltest.jsonl" || fail "fulltest.jsonl could not be dated"
  CONVEYOR_NOW=1764601200 pickfn openissues number,title,body > /dev/null || fail "the 15:00 read failed: $(cat "$T/$CASE/err")"
  [ "$(cat "$ST/issuesread.json")" = '{"readAt":"2025-12-01T15:00:00Z"}' ] \
    || fail "with fulltest.jsonl at 14:30 and cards.jsonl at 12:30, the 15:00 empty read kept 14:00: $(cat "$ST/issuesread.json")"
  CONVEYOR_NOW=1764604800 pickfn openissues number,title,body > /dev/null || fail "the 16:00 read failed: $(cat "$T/$CASE/err")"
  [ "$(cat "$ST/issuesread.json")" = '{"readAt":"2025-12-01T15:00:00Z"}' ] \
    || fail "after fulltest.jsonl was covered by 15:00, the idle 16:00 empty read rewrote issuesread.json: $(cat "$ST/issuesread.json")"
}
# Bug it would catch (#3050 review): an empty list paired with the time of another read. The loop's read finds none at
# 00:00:01, before #7 files #9 (00:00:02); the Board's read at 00:00:05 finds #9 open. The loop's stale empty list
# must still wait (no time later than the filing); once a read at 00:00:06 finds none (#9 closed), it is picked.
t_depfurace() {
  depfu
  rm -f "$ST/issuesread.json"
  CONVEYOR_NOW=1793491201 pickfn openissues number,title,body > /dev/null || fail "the loop's read failed: $(cat "$T/$CASE/err")"
  issue 9 2026-11-01T00:00:02Z | jq -cs . > "$STUB/issues.json"
  CONVEYOR_NOW=1793491205 pickfn openissues number,title,body > /dev/null || fail "the Board's read failed: $(cat "$T/$CASE/err")"
  fx_in 'locked pick "" "" "[]"'
  [ "$RC" = 0 ] && ! grep -q '^c' "$T/$CASE/run.out" \
    || fail "with #9 open at the last read, the pick took the card that depends on #7 on a stale empty list, or failed (exit $RC): $(cat "$T/$CASE/run.out")"
  echo '[]' > "$STUB/issues.json"
  CONVEYOR_NOW=1793491206 pickfn openissues number,title,body > /dev/null || fail "the read after #9 closed failed: $(cat "$T/$CASE/err")"
  fx_in 'locked pick "" "" "[]"'
  [[ $(cat "$T/$CASE/run.out") == c*-0\ 0\ false ]] \
    || fail "after a read found #9 closed and none open, the pick did not take the card that depends on #7: $(cat "$T/$CASE/run.out")"
}

#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: recurring UTC quiet hours rule (`control rules quiet=<HH:MM-HH:MM|off>`), state() reporting, holding
# new picks while in-flight cards finish, and automatic resumption outside the window (lib/control.sh, lib/pick.sh, lib/run.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
# shellcheck disable=SC2034 # named for tools/closure.sh
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Bug it catches: `conveyor.sh control rules quiet=<HH:MM-HH:MM|off>` failed to default rules.quiet to null, failed to
# accept valid same-day or overnight UTC windows, accepted malformed/out-of-range/equal-endpoint values, modified
# control.json on refusal, failed to clear to null on off, or ctlcheck() accepted a bad stored rules.quiet.
t_quietcontrol() {
  local before out bad
  setup '[]'
  [ "$(loop control | jq -c '.rules | [has("quiet"), .quiet]')" = '[true,null]' ] \
    || fail "rules.quiet did not default to null: $(loop control | jq -c .rules)"
  loop control rules quiet=13:00-21:00 >/dev/null || fail "control rules quiet=13:00-21:00 failed"
  [ "$(jq -c '.rules.quiet' "$ST/control.json")" = '"13:00-21:00"' ] \
    || fail "same-day quiet window saved wrong: $(cat "$ST/control.json")"
  loop control rules quiet=22:00-06:00 >/dev/null || fail "control rules quiet=22:00-06:00 failed"
  [ "$(jq -c '.rules.quiet' "$ST/control.json")" = '"22:00-06:00"' ] \
    || fail "overnight quiet window saved wrong: $(cat "$ST/control.json")"
  loop control rules quiet=13:00-13:30 >/dev/null || fail "same-hour distinct-minute quiet window failed"
  [ "$(jq -c '.rules.quiet' "$ST/control.json")" = '"13:00-13:30"' ] \
    || fail "same-hour quiet window saved wrong: $(cat "$ST/control.json")"
  before=$(cat "$ST/control.json")
  for bad in "06:00-06:00" "24:00-06:00" "22:60-06:00" "06:00-24:00" "6:00-9:00" "22:00" "22:00-06:00-07:00" "off-06:00" ""; do
    if out=$(loop control rules "quiet=$bad" 2>&1); then
      fail "control rules quiet=$bad unexpectedly succeeded: $out"
    fi
    [ "$(cat "$ST/control.json")" = "$before" ] || fail "rejected control rules quiet=$bad changed control.json"
  done
  loop control rules quiet=off >/dev/null || fail "control rules quiet=off failed"
  [ "$(jq -c '.rules.quiet' "$ST/control.json")" = 'null' ] \
    || fail "quiet=off did not clear rules.quiet to null: $(cat "$ST/control.json")"
  # Stored record validation via ctlcheck()
  fx_in 'for v in "\"06:00-06:00\"" "\"25:00-06:00\"" "\"22:00-06:99\"" "123" "true"; do
    ! ctlcheck <<<"{\"rules\":{\"quiet\":$v}}" >/dev/null || { echo "bad stored quiet accepted: $v"; exit 1; }
  done'
  [ "$RC" = 0 ] || fail "ctlcheck accepted bad stored rules.quiet: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: state() failed to report 'paused by quiet hours (until <HH:MM> UTC)' for same-day and overnight wrap
# windows (including exact start, midnight wrap, and exact end resumption), overrode manual pause/stop/guard, picked
# new cards during quiet hours, stopped an in-flight card in turnended(), or failed to resume automatically after the window.
t_quietwindow() {
  local p rc
  setup "[$(issue 5 2026-01-01 P2)]"
  # Same-day window 13:00-21:00 UTC on 2026-01-01 (1767225600 == 2026-01-01T00:00:00Z).
  loop control rules quiet=13:00-21:00 >/dev/null || fail "control rules quiet=13:00-21:00 failed"
  # 12:59Z -> running; 13:00Z -> paused; 20:59Z -> paused; 21:00Z -> running.
  fx_in 'c=$(ctl)
    for pair in "1767272340:running" "1767272400:paused by quiet hours (until 21:00 UTC)" \
      "1767301140:paused by quiet hours (until 21:00 UTC)" "1767301200:running"; do
      t=${pair%%:*}; want=${pair#*:}
      got=$(CONVEYOR_NOW=$t state "$c" "")
      [ "$got" = "$want" ] || { echo "same-day $t: got=[$got] want=[$want]"; exit 1; }
    done'
  [ "$RC" = 0 ] || fail "same-day quiet window boundary check failed: $(cat "$T/$CASE/run.out")"

  # Overnight wrap window 22:00-06:00 UTC:
  # 21:59Z (1767304740) -> running; 22:00Z (1767304800) -> paused; 00:00Z (1767225600) -> paused;
  # 05:59Z (1767247140) -> paused; 06:00Z (1767247200) -> running.
  loop control rules quiet=22:00-06:00 >/dev/null || fail "control rules quiet=22:00-06:00 failed"
  fx_in 'c=$(ctl)
    for pair in "1767304740:running" "1767304800:paused by quiet hours (until 06:00 UTC)" \
      "1767225600:paused by quiet hours (until 06:00 UTC)" "1767247140:paused by quiet hours (until 06:00 UTC)" \
      "1767247200:running"; do
      t=${pair%%:*}; want=${pair#*:}
      got=$(CONVEYOR_NOW=$t state "$c" "")
      [ "$got" = "$want" ] || { echo "overnight $t: got=[$got] want=[$want]"; exit 1; }
    done'
  [ "$RC" = 0 ] || fail "overnight quiet window boundary check failed: $(cat "$T/$CASE/run.out")"

  # Precedence: manual pause, stop, and usage guard stand over quiet hours.
  fx_in 'c=$(ctl)
    [ "$(CONVEYOR_NOW=1767225600 state "$(jq -c ".mode=\"pause\"" <<<"$c")" "")" = "paused" ] \
      && [ "$(CONVEYOR_NOW=1767225600 state "$(jq -c ".mode=\"stop\"" <<<"$c")" "")" = "stopped" ] \
      && [ "$(CONVEYOR_NOW=1767225600 state "$(jq -c ".guard=90" <<<"$c")" 95)" = "paused by guard" ]'
  [ "$RC" = 0 ] || fail "quiet hours overrode pause/stop/guard: $(cat "$T/$CASE/run.out")"

  # Hold new picks during quiet hours while leaving an in-flight card alive, then resume automatically outside.
  sleep 600 & p=$! # sleep: stand-in for an in-flight card process that turnended() must leave running
  fx_in "declare -A mine=([$p]='c20260101T000000-t-7 7') took=() ranon=() kids=()
    now=\$(CONVEYOR_NOW=1767225600 state \"\$(ctl)\" '')
    turnended
    [ \"\$now\" = 'paused by quiet hours (until 06:00 UTC)' ] && kill -0 $p
    got=\$(CONVEYOR_NOW=1767225600 drypick \"\$STUB/issues.json\" \"\${CONTROL%/*}\")
    [ -z \"\$got\" ] || { echo \"picked during quiet hours: \$got\"; exit 1; }
    got=\$(CONVEYOR_NOW=1767247200 drypick \"\$STUB/issues.json\" \"\${CONTROL%/*}\")
    [ \"\$got\" = 5 ] || { echo \"did not resume after quiet hours: \$got\"; exit 1; }"
  rc=$RC
  kill "$p" 2>/dev/null || :
  wait "$p" 2>/dev/null || :
  [ "$rc" = 0 ] || fail "quiet hours pick hold / in-flight / resume failed: $(cat "$T/$CASE/run.out")"
  # Verify loop health reports the quiet-hours state string too.
  [ "$(CONVEYOR_NOW=1767225600 loop health | jq -r .state)" = "paused by quiet hours (until 06:00 UTC)" ] \
    || fail "loop health did not report quiet hours: $(CONVEYOR_NOW=1767225600 loop health)"
  [ "$(CONVEYOR_NOW=1767247200 loop health | jq -r .state)" = "running" ] \
    || fail "loop health did not resume after quiet hours: $(CONVEYOR_NOW=1767247200 loop health)"
}

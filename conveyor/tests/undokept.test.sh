#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the change a Board Undo of a setting undoes (CONVEYOR_UNDOES, undokept() in lib/control.sh), which the
# Undo's write checks: made again now, it must leave each value the Undo changes as it is.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug it catches: a Board Undo wrote its value over a newer save from another tab. Self-heals expiry 45 to 14 days,
# its Undo (back to 45), 60 days saved in another tab, then the Undo of that Undo sent healsdays=14 over the 60. Also a
# save that changed nothing (card limit 10 saved over 10), whose Undo wrote 10 over a later 20, and an Undo refused for
# a Never build label the other tab did not touch. The check runs in control(), under the records' lock.
t_undokeptrules() {
  setup '[]'
  local out
  rul() { loop control | jq -c ".rules.$1"; }
  loop control rules healsdays=45 > /dev/null && loop control rules healsdays=14 > /dev/null || fail "the setup's saves failed"
  out=$(CONVEYOR_UNDOES='[["rules",["healsdays=14"]]]' loop control rules healsdays=45 2>&1) && [ "$(rul healsdays)" = 45 ] \
    || fail "an Undo with no save since was refused, or did not save: $out; healsdays $(rul healsdays)"
  loop control rules healsdays=60 > /dev/null  # saved in another tab
  out=$(CONVEYOR_UNDOES='[["rules",["healsdays=45"]]]' loop control rules healsdays=14 2>&1); [ $? = 3 ] && [ "$(rul healsdays)" = 60 ] \
    && [[ $out == *'another save changed this setting since the change this undoes (rules.healsdays is 60 now, not 45); nothing changed'* ]] \
    || fail "CONVEYOR_UNDOES=[[rules,[healsdays=45]]] control rules healsdays=14 over 60 was not refused with exit 3 and nothing changed: $out; healsdays $(rul healsdays)"
  loop control rules cardusd=10 > /dev/null && loop control rules cardusd=20 > /dev/null  # 10 saved over 10, then 20 in another tab
  out=$(CONVEYOR_UNDOES='[["rules",["cardusd=10"]]]' loop control rules cardusd=10 2>&1); [ $? = 3 ] && [ "$(rul cardusd)" = 20 ] \
    || fail "CONVEYOR_UNDOES=[[rules,[cardusd=10]]] control rules cardusd=10 over 20 was not refused: $out; cardusd $(rul cardusd)"
  loop control rules area:board=off > /dev/null && loop control rules area:engine=off > /dev/null  # area:engine in another tab
  out=$(CONVEYOR_UNDOES='[["rules",["area:board=off"]]]' loop control rules area:board=on 2>&1) && [ "$(rul never)" = '["area:engine"]' ] \
    || fail "CONVEYOR_UNDOES=[[rules,[area:board=off]]] control rules area:board=on, with area:engine added since, was refused or cut it: $out; never $(rul never)"
  # Steps of no shape it reads, or of an action that is no setting, are refused, and the record is kept.
  for v in '' '[]' '[["rules"]]' '[["rules","healsdays=7"]]' '[["hold",["5"]]]' '{"rules":1}'; do
    out=$(CONVEYOR_UNDOES=$v loop control rules healsdays=7 2>&1); [ $? = 1 ] && [ "$(rul healsdays)" = 60 ] \
      || fail "CONVEYOR_UNDOES='$v' control rules healsdays=7 was not refused with nothing changed: $out; healsdays $(rul healsdays)"
  done
  # The host's read after the Undo (`control && control`) goes with it too: a read is not checked.
  out=$(CONVEYOR_UNDOES='[["rules",["healsdays=1"]]]' loop control | jq -c .rules.healsdays) && [ "$out" = 60 ] || fail "a read with CONVEYOR_UNDOES was refused: $out"
  out=$(CONVEYOR_UNDOES='[["cap",["3"]]]' loop health 2>&1); [ $? = 2 ] || fail "CONVEYOR_UNDOES on a command other than a setting's was not refused: $out"
}

# Bug it catches: an Undo of a setting the pack holds (split-limits, auto standing) wrote with no check, so the split
# file limit 6 to 8 in one tab, 8 to 10 in another, and the first tab's Undo sent files=6 over the 10. The check runs
# in conveyor.sh under the pack's lock, which the command's own write (packset()) then keeps.
t_undokeptpack() {
  setup '[]'
  local out
  files() { jq -c '.split.files' "$R/.conveyor/project.json"; }
  loop split-limits files=6 > /dev/null && loop split-limits files=8 > /dev/null && loop split-limits files=10 > /dev/null || fail "the setup's saves failed"
  out=$(CONVEYOR_UNDOES='[["split-limits",["files=8"]]]' loop split-limits files=6 2>&1); [ $? = 3 ] && [ "$(files)" = 10 ] \
    && [[ $out == *'(split.files is 10 now, not 8)'* ]] \
    || fail "CONVEYOR_UNDOES=[[split-limits,[files=8]]] split-limits files=6 over 10 was not refused with exit 3 and nothing changed: $out; files $(files)"
  out=$(CONVEYOR_UNDOES='[["split-limits",["files=10"]]]' loop split-limits files=6 2>&1) && [ "$(files)" = 6 ] \
    || fail "an Undo of split-limits with no save since was refused, or did not save: $out; files $(files)"
  # A standing kind turned on, another turned on in another tab: the Undo of the first takes out only it.
  loop auto standing asked-fix on > /dev/null && loop auto standing review-retry on > /dev/null || fail "the standing kinds could not be set"
  out=$(CONVEYOR_UNDOES='[["standing",["asked-fix","on"]]]' loop auto standing asked-fix off 2>&1) \
    && [ "$(jq -c .auto.standing "$R/.conveyor/project.json")" = '["review-retry"]' ] \
    || fail "CONVEYOR_UNDOES=[[standing,[asked-fix,on]]] auto standing asked-fix off was refused, or cut review-retry: $out; $(jq -c .auto.standing "$R/.conveyor/project.json")"
}

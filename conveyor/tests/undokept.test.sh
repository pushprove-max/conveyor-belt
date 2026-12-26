#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the change a Board Undo of a setting undoes (CONVEYOR_UNDOES, undokept() in lib/control.sh), which the
# Undo's write checks: made again now, it must leave each value the Undo changes as it is.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Self-heals entry h9ed3536a0da0. What stays true: the Undo's check and its write are made under one hold of the card
# records' lock, so a save from another tab waits for the Undo to end and is never written between them. Bug it
# catches: a check made outside that lock let another save land after the check and under the Undo's value. The real
# command is paused just after its check (undokept() removes its copies: an rm on PATH waits on a FIFO there); then
# the lock must be held, and a second real `control rules` is started and goes as far as its own take of that lock (a
# flock on its PATH says so on a FIFO) before the Undo goes on: it ends with its own value kept.
t_undokeptlock() {
  setup '[]'
  local b=$T/$CASE/rmbin s=$T/$CASE/flockbin p=$T/$CASE/paused g=$T/$CASE/go w=$T/$CASE/waits first held=no
  rul() { loop control | jq -c ".rules.$1"; }
  loop control rules healsdays=45 > /dev/null && loop control rules healsdays=14 > /dev/null || fail "the setup's saves failed"
  mkdir -p "$b" "$s" && mkfifo "$p" "$g" "$w" && printf '%s\n' '#!/usr/bin/env bash' \
    "[ \"\${1:-}\" = -rf ] && [ -d \"\${2:-}/u\" ] && [ -d \"\${2:-}/r\" ] && { echo paused > '$p'; read -r _ < '$g'; }" \
    "exec $(type -P rm) \"\$@\"" > "$b/rm" && chmod +x "$b/rm" || fail "the rm that pauses the Undo could not be made"
  printf '%s\n' '#!/usr/bin/env bash' \
    "if [ \"\$*\" = 9 ] && [ /dev/fd/9 -ef '$ST/cards.jsonl' ] && [ ! -e '$s/said' ]; then" \
    "  $(type -P flock) -n 9 && exit 0" \
    "  [ \$? = 1 ] && : > '$s/said' && echo waits > '$w'" \
    'fi' \
    "exec $(type -P flock) \"\$@\"" > "$s/flock" && chmod +x "$s/flock" || fail "the flock that says the save waits could not be made"
  # ZYG_LOOP='': a process of its own, which takes the PATH that holds the pausing rm.
  ( ZYG_LOOP='' PATH=$b:$PATH CONVEYOR_UNDOES='[["rules",["healsdays=14"]]]' loop control rules healsdays=45 > "$T/$CASE/undo.out" 2>&1
    echo $? > "$T/$CASE/undo.rc"; echo end > "$p" ) &
  read -r first < "$p"
  [ "$first" = paused ] || fail "the Undo ended before it removed its copies: $(cat "$T/$CASE/undo.out")"
  flock -n "$ST/cards.jsonl" true || held=yes
  # ZYG_LOOP='': as above, with the PATH that holds the flock which says the save is at the records' lock.
  ( ZYG_LOOP='' PATH=$s:$PATH loop control rules healsdays=60 > "$T/$CASE/save.out" 2>&1; echo $? > "$T/$CASE/save.rc"
    [ -e "$s/said" ] || echo none > "$w" ) & local sp=$!
  read -r first < "$w"
  [ "$first" = waits ] || fail "the save ended without taking the card records' lock: $(cat "$T/$CASE/save.out")"
  echo go > "$g"; read -r first < "$p"; wait "$sp"
  [ "$held" = yes ] || fail "the card records' lock was free after the Undo's check, before its write"
  [ "$(cat "$T/$CASE/undo.rc")" = 0 ] && [ "$(cat "$T/$CASE/save.rc")" = 0 ] && [ "$(rul healsdays)" = 60 ] \
    || fail "the Undo or the save that came to the lock while the Undo held it failed, or the save's 60 was not kept: $(cat "$T/$CASE/undo.out" "$T/$CASE/save.out" 2>&1); healsdays $(rul healsdays)"
}

# A checked Board Undo must reset the notes seat without turning notes back on.
t_undokeptrelnotes() {
  setup '[]'
  loop control rules relnotes=off >/dev/null && loop control relnotes claude sample low >/dev/null &&
    CONVEYOR_UNDOES='[["relnotes",["claude","sample","low"]]]' loop control relnotes default >/dev/null &&
    jq -e 'has("relnotes") and .relnotes == null and .rules.relnotes == false' "$ST/control.json" >/dev/null ||
    fail "Undo refused the saved release notes seat or changed the rule"
}

# The engine refused the Board's checked Undo of the 5-hour guard even with no intervening save.
t_undokeptguard5h() {
  setup '[]'
  loop control guard-5h 80 > /dev/null || fail "could not set the 5-hour guard"
  CONVEYOR_UNDOES='[["guard-5h",["80"]]]' loop control guard-5h off > /dev/null &&
    loop control | jq -e 'has("guard5h") and .guard5h == null' > /dev/null || fail "Undo did not turn off the 5-hour guard"
}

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
  # Bug it catches too: the Undo of an Auto-pick models by card group save (pick models) wrote the old Reviewer list
  # with no check, over a newer list saved in another tab. F2's proof: one tab adds a model to the Reviewer list, another
  # tab adds a different model, then the first tab's Undo.
  : # codex models come from catalogue
  rev() { jq -c '.pick.reviewer' "$R/.conveyor/project.json"; }
  loop pick models reviewer gpt-6-sol > /dev/null && loop pick models reviewer gpt-6-sol gpt-6-luna > /dev/null || fail "the Reviewer lists could not be saved"
  out=$(CONVEYOR_UNDOES='[["pick-models",["reviewer","gpt-6-sol"]]]' loop pick models reviewer clear 2>&1); [ $? = 3 ] \
    && [ "$(rev)" = '{"gpt-6-sol":{},"gpt-6-luna":{}}' ] \
    || fail "CONVEYOR_UNDOES=[[pick-models,[reviewer,gpt-6-sol]]] pick models reviewer clear over gpt-6-luna added in another tab was not refused with exit 3 and nothing changed: $out; reviewer $(rev)"
  out=$(CONVEYOR_UNDOES='[["pick-models",["reviewer","gpt-6-sol","gpt-6-luna"]]]' loop pick models reviewer gpt-6-sol 2>&1) \
    && [ "$(rev)" = '{"gpt-6-sol":{}}' ] \
    || fail "an Undo of pick models with no save since was refused, or did not save: $out; reviewer $(rev)"
}

# Bug it catches: the Undo of a lanes shape (All open, `lanes edit <next> from <held>`) was refused with no save since,
# as its change, made again with its `from` over the lanes it already saved, failed; the Board now sends it without
# `from`. And the Undo of `judge rare P2` wrote `judge rare none` over P3 turned on in another tab.
t_undokeptlanesrare() {
  setup '[]'
  local out
  lanes() { loop control | jq -c .lanes; }
  loop control cap 2 > /dev/null && loop control lanes '[["issue"],["test"]]' > /dev/null \
    && loop control lanes edit '[[],[]]' from '[["issue"],["test"]]' > /dev/null || fail "the setup's lanes were refused"
  out=$(CONVEYOR_UNDOES='[["lanes",["edit","[[],[]]"]]]' loop control lanes edit '[["issue"],["test"]]' from '[[],[]]' 2>&1) \
    && [ "$(lanes)" = '[["issue"],["test"]]' ] || fail "the Undo of All open with no save since was refused, or did not save: $out; lanes $(lanes)"
  loop control lanes edit '[[],[]]' > /dev/null && loop control lanes '[["red"],[]]' > /dev/null  # All open, then another tab
  out=$(CONVEYOR_UNDOES='[["lanes",["edit","[[],[]]"]]]' loop control lanes edit '[["issue"],["test"]]' 2>&1); [ $? = 3 ] \
    && [ "$(lanes)" = '[["red"],[]]' ] || fail "the Undo of All open over another tab's lanes was not refused with exit 3: $out; lanes $(lanes)"
  rare() { loop control | jq -c .judgeRare; }
  loop control judge rare P2 > /dev/null && loop control judge rare P2 P3 > /dev/null || fail "the rare levels could not be saved"
  out=$(CONVEYOR_UNDOES='[["judge",["rare","P2"]]]' loop control judge rare none 2>&1); [ $? = 3 ] && [ "$(rare)" = '["P2","P3"]' ] \
    || fail "CONVEYOR_UNDOES=[[judge,[rare,P2]]] control judge rare none over P3 was not refused with exit 3: $out; judgeRare $(rare)"
}

# Bug it catches (self-heals list): the Board's Undo of a lower cap sent the cap and the lanes that cap cut as two
# steps, so a save made since that the host refused one step for left the other saved: at cap 3 with
# [[],[],["test"]], cap 2 from the Board, then `control cap 4`, its lanes step put Card 3's kinds back and its cap step
# was refused. One step, `cap <n> keep edit <lanes> from <lanes>`, now saves both, or nothing when either the cap
# (exit 3, undokept()) or the lanes (exit 2, its from check) changed since.
t_undokeptcapedit() {
  setup '[]'
  local out u='[["cap",["2"]]]'
  rec() { loop control | jq -c '[.cap, .lanes]'; }
  undo() { CONVEYOR_UNDOES=$u loop control cap 3 keep edit '[null,null,["test"]]' from '[[],[]]' 2>&1; }
  loop control cap 3 > /dev/null && loop control lanes '[[],[],["test"]]' > /dev/null && loop control cap 2 > /dev/null \
    || fail "the setup's cap and lanes were refused"
  out=$(undo) && [ "$(rec)" = '[3,[[],[],["test"]]]' ] || fail "the Undo of cap 2 with no save since was refused, or did not put back both: $out; $(rec)"
  loop control cap 2 > /dev/null && loop control cap 4 > /dev/null || fail "cap 2, then cap 4 from the command, were refused"
  out=$(undo); [ $? = 3 ] && [ "$(rec)" = '[4,[[],[]]]' ] \
    || fail "the Undo of cap 2 after \`control cap 4\` was not refused with exit 3, or saved its lanes alone: $out; $(rec)"
  loop control cap 2 > /dev/null && loop control lanes '[["red"],[]]' > /dev/null || fail "cap 2, then Card 1's lanes from another tab, were refused"
  out=$(undo); [ $? = 2 ] && [ "$(rec)" = '[2,[["red"],[]]]' ] \
    || fail "the Undo of cap 2 after Card 1 changed was not refused with exit 2, or saved its cap alone: $out; $(rec)"
  # Bug it catches: a lane saved past the old cap (Card 4 at cap 3) made the one step refuse the cap, as its keep read
  # the lanes after the edit; the two steps an older Board kept put back cap 3 and all four lanes.
  loop control cap 3 > /dev/null && loop control lanes '[[],[],["test"],["red"]]' > /dev/null && loop control cap 2 > /dev/null \
    || fail "cap 3, four lanes, then cap 2, were refused"
  out=$(CONVEYOR_UNDOES=$u loop control cap 3 keep edit '[null,null,["test"],["red"]]' from '[[],[]]' 2>&1) \
    && [ "$(rec)" = '[3,[[],[],["test"],["red"]]]' ] \
    || fail "control cap 3 keep edit '[null,null,[\"test\"],[\"red\"]]' from '[[],[]]' did not put back cap 3 and Card 4: $out; $(rec)"
}

# Bug it catches (#3923 D4): `heals` was absent from UNDOACTS, so CONVEYOR_UNDOES refused a `control heals` undo with
# exit 1 instead of checking for intervening saves and refusing a stale undo with exit 3.
t_undokeptheals() {
  setup '[]'
  local out rc
  echo OK > "$STUB/opencode-answer"
  hstep() { loop control | jq -c ".heals.check.$1"; }
  loop control heals check.second opencode prov/mod-1 high > /dev/null || fail "initial heals save failed"
  out=$(CONVEYOR_UNDOES='[["heals",["check.second","opencode","prov/mod-1","high"]]]' loop control heals check.second default 2>&1) \
    && [ "$(hstep second)" = null ] \
    || fail "fresh heals undo was refused or did not clear check.second: $out; $(hstep second)"
  loop control heals check.second opencode prov/mod-1 high > /dev/null \
    && loop control heals check.second codex gpt-6.1-sol medium > /dev/null || fail "setup of competing heals saves failed"
  out=$(CONVEYOR_UNDOES='[["heals",["check.second","opencode","prov/mod-1","high"]]]' loop control heals check.second default 2>&1); rc=$?
  [ "$rc" = 3 ] && [ "$(hstep second)" = '{"cli":"codex","model":"gpt-6.1-sol","effort":"medium"}' ] \
    && [[ $out == *'another save changed this setting since the change this undoes'* ]] \
    || fail "stale heals undo was not refused with exit 3 and nothing changed (rc=$rc): $out; $(hstep second)"
  # A save to a sibling step does not block undoing check.second.
  loop control heals check.first claude claude-haiku-5-5 low > /dev/null || fail "sibling heals save failed"
  out=$(CONVEYOR_UNDOES='[["heals",["check.second","codex","gpt-6.1-sol","medium"]]]' loop control heals check.second default 2>&1) \
    && [ "$(hstep second)" = null ] && [ "$(hstep first)" = '{"cli":"claude","model":"claude-haiku-5-5","effort":"low"}' ] \
    || fail "heals undo was blocked by or dropped sibling check.first: $out; $(loop control | jq -c .heals)"
  # Non-step heals arguments in CONVEYOR_UNDOES are refused without changing control.json.
  out=$(CONVEYOR_UNDOES='[["heals",["batch","area:engine"]]]' loop control heals check.first default 2>&1); rc=$?
  [ "$rc" = 3 ] && [ "$(hstep first)" = '{"cli":"claude","model":"claude-haiku-5-5","effort":"low"}' ] \
    || fail "non-step heals undo was not refused (rc=$rc): $out; $(hstep first)"
}

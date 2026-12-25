#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Engine cases for waits shared by the pick, the Board and a restarted loop.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/records.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/pickplan.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/snapboth.sh"

# Each call runs in a fresh shell, as after the loop reloads its code.
ovlcheck() {
  fx_in 'cd "$R" &&
    c=$(ctl) && is=$(asked) && overlap "$is" "" "$c" 3'
  [ "$RC" = 0 ] || fail "overlap failed: $(cat "$T/$CASE/run.out")"
}

# The pick must see the covering wait saved after the first server answer.
t_ovlreadywait() {
  local id=c20261101T000000-p-0
  setup "[$(issue 5 2000-01-01T00:00:00Z P1),$(issue 7 2000-01-02T00:00:00Z P1)]"
  cardrecline "$id" 0 picked 2026-11-01T00:00:00Z '{"title":"Cover","noIssue":"Card"}'
  export CONVEYOR_OVERLAP_CMD="printf '%s\n' NONE '#5 OUTCOME complete BY $id: same'"
  fx_in 'cd "$R" && ctl=$(ctl) && issues=$(asked) &&
    upnext "$issues" | jq -e "map(.number) == [5,7]" >/dev/null || exit 1
    declare -A mine=() ranon=()
    cardrun() { :; }
    asking=1 urgent= red= redtc= building=1 others=0 cap=3 left=5 pct= now=running inuse=1 running=0
    serve=1 pusher= started=0 waits= ONLY= self= why= blockrun=0 rev=0 tst=0 said=
    turnpicks; wait'
  [ "$RC" = 0 ] && jq -es 'any(.[]; any(.verdicts[]; .did == "waits"))' "$ST/overlap.jsonl" >/dev/null &&
    jq -es '[.[] | select(.step == "picked" and .issue != 0) | .issue] == [7]' "$ST/cards.jsonl" >/dev/null ||
    fail "the ready plan did not skip covered #5 and start #7: $(cat "$T/$CASE/run.out")"
}

# A restart lost both the issue wait and the second check of a card after the last landing.
t_ovlrestart() {
  local id=c20261101T000000-p-0
  setup "[$(issue 5 2000-01-01T00:00:00Z P1)]"
  cardrecline "$id" 0 picked 2026-11-01T00:00:00Z '{"title":"Cover","noIssue":"Card"}'
  ppcards <<<"cQ 2026-11-01T00:00:01Z"
  export CONVEYOR_OVERLAP_CMD="printf '%s\n' NONE '#5 OUTCOME complete BY $id: same' 'cQ OUTCOME complete BY $id: same'"
  ovlcheck
  # Only the snapshot process exercises the Board's independent queue reader.
  snapfresh | jq -e --arg id "$id" '.queue | .order == [] and any(.waiting[]; .issue == 5 and .waitsFor == [$id])' >/dev/null ||
    fail "the Board did not show #5 waiting for $id"
  fx_in '
    asked >/dev/null && sample 0 4 running && stdb ask samples'
  jq -es 'last.wait == {"5":"overlap"}' "$T/$CASE/run.out" >/dev/null || fail "sample lost the overlap wait: $(cat "$T/$CASE/run.out")"
  cardrecline "$id" 0 landed 2026-11-01T00:05:00Z "{\"sha\":\"$(git -C "$R" rev-parse HEAD)\",\"product\":false}"
  export CONVEYOR_OVERLAP_CMD='echo NONE'
  ovlcheck
  jq -es 'length == 2 and last.queued == [5] and last.queuedCards == ["cQ"]' "$ST/overlap.jsonl" >/dev/null ||
    fail "a fresh loop skipped the second check: $(cat "$ST/overlap.jsonl")"
}

ovlwaitpick() { # <covering card's last step>
  setup '[]'
  cardrecline "$id" 0 picked 2026-11-01T00:00:00Z '{"title":"Cover","noIssue":"Card"}'
  ppcards <<<"cQ 2026-11-01T00:00:01Z"
  export CONVEYOR_OVERLAP_CMD="printf '%s\n' 'cQ DEPENDS $id: pick.sh' 'cQ OUTCOME large BY $id: shared parser'"
  fx_in 'cd "$R" || exit 1
    declare -A mine=() ranon=()
    cardrun() { :; }
    asking=1 urgent= red= building=1 cap=4 left=-1 pct= running=0 serve=1 pusher= started=0
    ctl=$(ctl) issues=$(asked) waits= picked=; turnpick
    [ "$started" = 0 ] || exit 1
    if [ "'"$1"'" = landed ]; then
      cardrecline "'"$id"'" 0 landed 2026-11-01T00:05:00Z "{\"sha\":\"$(git rev-parse HEAD)\",\"product\":false}"
      CONVEYOR_OVERLAP_CMD="echo NONE; echo cQ OUTCOME large BY '"$id"': shared parser landed"
    else
      cardrecline "'"$id"'" 0 blocked 2026-11-01T00:05:00Z "{\"result\":\"blocked\",\"reason\":\"tests: failed\"}"
    fi
    ctl=$(ctl) issues=$(asked) waits= picked=; turnpick; wait
    [ "$started" = 1 ] && brief cQ "$(testcardissue cQ)" build'
}

# A non-engine landing moves RAN, but the model's explicit OUTCOME none still clears cQ.
t_ovlaheadoutcome() {
  local id=c20261101T000000-p-0
  setup '[]'
  cardrecline "$id" 0 picked 2026-11-01T00:00:00Z '{"title":"Cover","noIssue":"Card"}'
  ppcards <<<"cQ 2026-11-01T00:00:01Z"
  export CONVEYOR_OVERLAP_CMD='cat >/dev/null; echo asked >> "$STUB/calls"; echo NONE; echo cQ OUTCOME none: distinct'
  fx_in 'cd "$R" || exit 1
    declare -A mine=() ranon=()
    cardrun() { :; }
    RAN=$(git rev-parse HEAD^) || exit 1
    OWN=$RAN
    ovlfile=$STUB/early
    asking=1 urgent= red= building=1 cap=1 left=-1 pct= running=1 serve=1 pusher= started=0
    ctl=$(ctl) issues=$(asked) waits= picked=
    ovlahead "$issues" "$ctl" || exit 1
    sha=$(git rev-parse HEAD) && samecode "$R" "$sha" || exit 1
    cardrecline "'"$id"'" 0 landed 2026-11-01T00:05:00Z "{\"sha\":\"$sha\",\"product\":false}"
    building=0 running=0
    turnpick; wait
    [ "$started" = 1 ]'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/calls")" = asked ] &&
    jq -es 'any(.entry == "cQ" and .overlapAhead == "used")' "$ST/cards.jsonl" >/dev/null &&
    jq -e '.verdicts[0].verdict == "none"' "$ST/overlap.jsonl" >/dev/null ||
    fail "cQ lost its early OUTCOME none after a non-engine landing: $(cat "$T/$CASE/run.out" "$ST/cards.jsonl" "$ST/overlap.jsonl")"
}

# After a DEPENDS wait the brief must carry the fresh judgement of the landed work.
t_ovlwaitbrief() {
  local id=c20261101T000000-p-0
  ovlwaitpick landed
  [ "$RC" = 0 ] && grep -q "$id.*large.*shared parser landed" "$T/$CASE/run.out" &&
    jq -es --arg id "$id" 'map([.admission, .verdicts[0].did]) == [["DEPENDS","told"],["NONE","told"]]
      and last.history == [$id]' "$ST/overlap.jsonl" >/dev/null ||
    fail "cQ lost the partial match across its wait for $id: $(cat "$T/$CASE/run.out" "$ST/overlap.jsonl")"
}

# A blocked dependency left a false instruction to skip work in the picked line and brief.
t_ovlwaitblocked() {
  local id=c20261101T000000-p-0
  ovlwaitpick blocked
  [ "$RC" = 0 ] && jq -es 'any(.[]; .card == "cQ" and .step == "picked" and (has("overlap") | not))' "$ST/cards.jsonl" >/dev/null &&
    ! grep -q 'shared parser' "$T/$CASE/run.out" ||
    fail "cQ should start without crediting blocked $id: $(cat "$T/$CASE/run.out" "$ST/cards.jsonl")"
}

# The now card must start before any check. The next check must log started for a refused parent wait.
t_ovlqueuednow() {
  local id=c20261101T000001-p-0
  setup "[$(issue 5 2000-01-01T00:00:00Z P1)]"
  qrec 5 > "$ST/cards.jsonl"
  ppcards <<<"$id 2026-11-01T00:00:01Z
cQ 2026-11-01T00:00:02Z
cR 2026-11-01T00:00:03Z"
  local file=$ST/testactions/cards.json
  jq '.cards[1] += {parent:5, label:"Split part of #5"}' "$file" > "$file.new" && mv "$file.new" "$file" || fail "cannot set cQ's parent"
  loop control now "$id" >/dev/null || fail "control now $id was refused"
  export CONVEYOR_OVERLAP_CMD="cat > \"$STUB/asked\"; printf '%s\n' 'cQ DEPENDS #5: pick.sh' 'cR DEPENDS #5: pick.sh' 'cQ OUTCOME none: distinct' 'cR OUTCOME none: distinct'"
  ovlcheck
  [ ! -e "$STUB/asked" ] || fail "the same-file check ran before $id started"
  fx_in 'cd "$R" && is=$(asked) && pick "" "" "$is"'
  [ "$RC" = 0 ] && jq -es --arg id "$id" '.[-1] | .step == "picked" and .entry == $id' "$ST/cards.jsonl" >/dev/null ||
    fail "the now card $id did not start: $(cat "$T/$CASE/run.out")"
  ovlcheck
  jq -e '.queuedCards == ["cQ","cR"] and [.verdicts[].did] == ["started","waits"]' "$ST/overlap.jsonl" >/dev/null ||
    fail "the check judged $id or logged an unapplied wait: $(cat "$ST/overlap.jsonl")"
}

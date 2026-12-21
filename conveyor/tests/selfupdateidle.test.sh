#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases for #3921 slice 2: automatic self-update requires an idle belt across all projects.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/install.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/selfupdate.sh"

_sui_assert_busy() { # <sf> <rf> <hist> <svc_log> <out> <rc> <label> [match]
  local sf=$1 rf=$2 hist=$3 svcl=$4 out=$5 rc=$6 lbl=$7 pat=${8:-}
  [ "$rc" = 0 ] \
    && [ "$(jq -r '[.state, .reason, (.error == null), (.completedAt != null)] | join("|")' "$sf" 2>/dev/null)" = "idle|belt-busy|true|true" ] \
    && [ ! -e "$rf" ] && [ ! -e "$svcl" ] && [ ! -e "$hist" ] \
    || fail "$lbl (rc=$rc): out=$out sf=$(cat "$sf" 2>/dev/null) rf=$(cat "$rf" 2>/dev/null) hist=$(cat "$hist" 2>/dev/null) svc=$(cat "$svcl" 2>/dev/null)"
  if [ -n "$pat" ]; then
    [[ $(jq -r '.busyCards | join("; ")' "$sf" 2>/dev/null) == *"$pat"* ]] \
      || fail "$lbl busyCards missing '$pat': $(cat "$sf" 2>/dev/null)"
  fi
}

# Bug caught (#3921): apply --auto entered the waiting drain and wrote restart.json while a card ran or a released
# issue or queued card was ready, holding back every new card across all projects.
t_selfupdateautoidle() {
  local d=$T/$CASE SU_OLD SU_NEW host mach sf rf hist started out rc picked cards
  _su_apply_setup
  host=$XDG_CONFIG_HOME/conveyor/host.json; mach=${host%/*}/machine
  sf=$mach/self-update.json; rf=$mach/restart.json; hist=$mach/self-update-history.jsonl
  started=$(. "$SRC/lib/portable.sh" && p_started "$$") || fail "p_started failed"

  # 1. Running card blocks apply --auto with state=idle, reason=belt-busy, no restart marker, no history entry.
  jq -cn --argjson p "$$" --arg s "$started" --arg c "$SU_OLD" '{pid:$p,started:$s,commit:$c,running:1}' > "$ST/loop.json"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update apply --target "$SU_NEW" --auto 2>&1); rc=$?
  _sui_assert_busy "$sf" "$rf" "$hist" "$d/svc.log" "$out" "$rc" "running card did not defer" "1 card running"
  rm -f "$ST/loop.json" "$sf"

  # 2. Ready released issue blocks apply --auto, and the loop's next pick starts that ready card with no restart marker.
  printf '[%s]\n' "$(issue 1 2026-01-01)" > "$STUB/issues.json"
  jq '.released = {"1":"2026-12-21T00:00:00Z"} | .held = []' "$ST/control.json" > "$d/c.new" && mv -f "$d/c.new" "$ST/control.json"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update apply --target "$SU_NEW" --auto 2>&1); rc=$?
  _sui_assert_busy "$sf" "$rf" "$hist" "$d/svc.log" "$out" "$rc" "ready released issue did not defer" "#1"
  fx_in 'cd "$R" && RUNNING=0 locked pick "" "" "$(asked)"'
  [ "$RC" = 0 ] && picked=$(awk '{print $2}' "$T/$CASE/run.out") && [ "$picked" = 1 ] \
    && [ ! -e "$ST/room.json" ] \
    && jq -e 'select(.step == "picked" and .issue == 1)' "$ST/cards.jsonl" >/dev/null 2>&1 \
    || fail "loop next pick did not start ready issue #1 (rc=$RC): out=$(cat "$T/$CASE/run.out" 2>/dev/null) room=$(cat "$ST/room.json" 2>/dev/null)"
  # Clean up #1 (and the slot file pick() wrote) so subsequent sub-cases start idle with no open issues.
  echo '[]' > "$STUB/issues.json"; : > "$ST/cards.jsonl"; rm -f "$sf" "$mach/slots/"*.json

  # 3. Ready queued card in testactions/cards.json blocks apply --auto; held card does not.
  mkdir -p "$ST/testactions"
  jq -cn '{cards:[{id:"ta-1",card:null,held:false,title:"queued fix",body:"",label:"Bug",labels:["Bug"],parent:0}]}' > "$ST/testactions/cards.json"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update apply --target "$SU_NEW" --auto 2>&1); rc=$?
  _sui_assert_busy "$sf" "$rf" "$hist" "$d/svc.log" "$out" "$rc" "ready queued card did not defer" "ta-1"
  jq '.cards[0].held = true' "$ST/testactions/cards.json" > "$d/ta.new" && mv -f "$d/ta.new" "$ST/testactions/cards.json"
  # Bug caught (#3921 E1): _ready called rellimit() without DRYPICK=1, overwriting release-limit.txt and hiding the
  # loop's log line on its next pick.
  cards=${CONVEYOR_CARDS:-$(dirname "$R")/conveyor-cards}
  mkdir -p "$cards/release"
  jq -cn '{version:"v0.1.0",step:"release",state:"passed",ended:"2026-12-21T00:00:00Z"}' > "$cards/release/run.json"
  printf 'previous reason\n' > "$ST/release-limit.txt"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update _ready 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$(cat "$ST/release-limit.txt")" = "previous reason" ] \
    || fail "held queued card was reported busy or _ready wrote release-limit.txt (rc=$rc): out=$out rel=$(cat "$ST/release-limit.txt" 2>/dev/null)"
  rm -f "$cards/release/run.json" "$ST/release-limit.txt" "$ST/testactions/cards.json" "$sf"

  # 4. With when=window inside windowUtc, a ready released issue still defers with belt-busy and no restart marker.
  printf '[%s]\n' "$(issue 2 2026-01-01)" > "$STUB/issues.json"
  jq '.released = {"2":"2026-12-21T00:00:00Z"} | .held = []' "$ST/control.json" > "$d/c.new" && mv -f "$d/c.new" "$ST/control.json"
  jq '.updates = {when:"window",windowUtc:"00:00-23:59"}' "$host" > "$d/h.new" && mv -f "$d/h.new" "$host"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update apply --target "$SU_NEW" --auto 2>&1); rc=$?
  _sui_assert_busy "$sf" "$rf" "$hist" "$d/svc.log" "$out" "$rc" "when=window ready issue did not defer" "#2"
  echo '[]' > "$STUB/issues.json"; jq '.updates = {when:"idle"}' "$host" > "$d/h.new" && mv -f "$d/h.new" "$host"; rm -f "$sf"

  chmod -R u+w "$V" 2>/dev/null || :
}

# Bug caught (#3921): a card starting after pre-flight staging caused an auto worker to enter the waiting drain,
# and a busy second project in host.json was ignored when checking from an idle project.
t_selfupdateautoidlerace() {
  local d=$T/$CASE SU_OLD SU_NEW host mach sf rf hist started out rc job r2 r2s
  _su_apply_setup
  host=$XDG_CONFIG_HOME/conveyor/host.json; mach=${host%/*}/machine
  sf=$mach/self-update.json; rf=$mach/restart.json; hist=$mach/self-update-history.jsonl
  started=$(. "$SRC/lib/portable.sh" && p_started "$$") || fail "p_started failed"

  # 1. Worker with auto=true checks belt again in _su_phase_drain and exits idle/belt-busy with no restart.json.
  jq -cn --argjson p "$$" --arg s "$started" --arg c "$SU_OLD" '{pid:$p,started:$s,commit:$c,running:1}' > "$ST/loop.json"
  job=$mach/self-update.job.autorace
  jq -cn --arg s "$SU_NEW" --arg v "${SU_NEW:0:7}" --arg fs "$SU_OLD" --arg fv "${SU_OLD:0:7}" \
    '{kind:"update",sha:$s,ver:$v,now:0,autoPin:false,auto:true,by:"cli",reason:"",fromSha:$fs,fromVer:$fv,startedAt:"2026-12-21T00:00:00Z"}' > "$job"
  # shellcheck disable=SC2016 # expanded inside fx_load
  out=$(XDG_CONFIG_HOME=$d/config XDG_DATA_HOME=$d/data SU_TEST_JOB=$job fx_load '
    . "$HERE/lib/prompts.sh"; . "$HERE/lib/pick.sh"; . "$HERE/lib/run.sh"
    . "$HERE/lib/machine.sh"; . "$HERE/lib/install.sh"; . "$HERE/lib/selfupdateapply.sh"
    selfupdate_worker "$SU_TEST_JOB"
  ' 2>&1); rc=$?
  [ "$rc" = 1 ] && [ "$(jq -r '[.state, .step, .reason, (.error == null)] | join("|")' "$sf" 2>/dev/null)" = "idle|3|belt-busy|true" ] \
    && [ ! -e "$rf" ] && [ ! -e "$d/svc.log" ] && [ ! -e "$hist" ] \
    || fail "auto worker entered drain or wrote restart marker (rc=$rc): out=$out sf=$(cat "$sf" 2>/dev/null) rf=$(cat "$rf" 2>/dev/null)"
  rm -f "$ST/loop.json" "$sf"

  # 2. A second project in host.json with a running card blocks apply --auto started from the idle first project.
  r2=$d/second-repo; r2s=$r2/conveyor/state
  mkdir -p "$r2/.conveyor" "$r2s"
  jq -cn --argjson p "$$" --arg s "$started" --arg c "$SU_OLD" '{pid:$p,started:$s,commit:$c,running:1}' > "$r2s/loop.json"
  jq -cn --arg r "$(basename "$R")" --arg m "$R" --arg m2 "$r2" \
    '{records:[{repo:$r,main:$m},{repo:"second-repo",main:$m2}]}' > "$host"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update apply --target "$SU_NEW" --auto 2>&1); rc=$?
  _sui_assert_busy "$sf" "$rf" "$hist" "$d/svc.log" "$out" "$rc" "busy second project did not defer" "second-repo"

  chmod -R u+w "$V" 2>/dev/null || :
}

# Bug caught (#3921): fixing auto-update to refuse draining must not break manual apply draining on a busy belt.
t_selfupdatemanualdrain() {
  local d=$T/$CASE SU_OLD SU_NEW host mach sf rf started out rc
  _su_apply_setup
  host=$XDG_CONFIG_HOME/conveyor/host.json; mach=${host%/*}/machine
  sf=$mach/self-update.json; rf=$mach/restart.json
  started=$(. "$SRC/lib/portable.sh" && p_started "$$") || fail "p_started failed"
  jq -cn --argjson p "$$" --arg s "$started" --arg c "$SU_OLD" '{pid:$p,started:$s,commit:$c,running:1}' > "$ST/loop.json"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update apply --target "$SU_NEW" 2>&1); rc=$?
  [ "$rc" = 0 ] || fail "manual apply failed to start (rc=$rc): $out"
  wait_until "[ \"\$(jq -r '.state // \"\"' '$sf' 2>/dev/null)\" = draining ] && [ -f '$rf' ]" "cat '$sf' '$mach/self-update.log' 2>/dev/null" \
    || fail "manual apply did not enter draining with restart.json: sf=$(cat "$sf" 2>/dev/null)"
  CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update cancel >/dev/null 2>&1 || :
  _su_wait_done "$sf" || fail "cancelled manual apply did not finish"
  rm -f "$ST/loop.json"
  chmod -R u+w "$V" 2>/dev/null || :
}

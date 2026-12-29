#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 180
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

# A temporary PICKPARENTS leaked its cache and lock and made each readiness check fetch the parent again.
t_selfupdateparentcache() {
  setup '[]'
  mkdir -p "$ST/testactions" "$STUB/probe" || fail "create the queue and temporary folder"
  echo '[{"number":7,"body":"Depends on: #5"}]' > "$STUB/closed-issues.json"
  echo '{"cards":[{"id":"ta-1","card":null,"held":false,"title":"fix","body":"","label":"Review follow-up of #7","labels":[],"parent":7}]}' > "$ST/testactions/cards.json"
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in '. "$HERE/lib/selfupdateapply.sh" || exit 9
    export TMPDIR="$STUB/probe"
    touch "$STATE" "$RETRIED" || exit 2
    selfupdate_project_ready
    [ "$?" = 1 ] || exit 2
    nowcardwhy ta-1 "[{\"number\":5}]" "$(ctl)"'
  [ "$RC" = 0 ] && grep -qx "queued card ta-1 is ready" "$T/$CASE/run.out" && grep -q "waits on an open issue its parent" "$T/$CASE/run.out" \
    || fail "self-update and control now did not check the follow-up: $(cat "$T/$CASE/run.out")"
  [ "$(cat "$STUB/body-asked")" = 7 ] && ! compgen -G "$STUB/probe/*.cache*" >/dev/null \
    || fail "the probes fetched #7 twice or left temporary cache files: $(cat "$STUB/body-asked"); $(ls "$STUB/probe")"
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

# Stubs systemctl/launchctl to fail restarts so real selfupdate_worker ends failed at step 4.
_sui_fail_svc_stub() {
  # stub: fail systemctl/launchctl restart so real selfupdate_worker ends failed at step 4.
  printf '#!/usr/bin/env bash\ncase "$*" in *show-environment*) exit 0 ;; *) exit 1 ;; esac\n' > "$STUB/systemctl" && chmod +x "$STUB/systemctl"
  printf '#!/usr/bin/env bash\nexit 1\n' > "$STUB/launchctl" && chmod +x "$STUB/launchctl"
}

# Bug caught (#3921): automatic self-update repeated a failed target.
t_selfupdateautonorepeat() {
  local SU_OLD SU_NEW mach sf hist out rc n_hist
  _su_apply_setup
  mach=$XDG_CONFIG_HOME/conveyor/machine
  sf=$mach/self-update.json; hist=$mach/self-update-history.jsonl

  _sui_fail_svc_stub
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update apply --target "$SU_NEW" --auto 2>&1); rc=$?
  [ "$rc" = 0 ] && _su_wait_done "$sf" || fail "auto apply SU_NEW did not finish (rc=$rc): $out"
  [ "$(jq -r '[.state, .auto, .target.commit] | join("|")' "$hist")" = "failed|true|$SU_NEW" ] \
    || fail "failed auto attempt did not record auto:true in history: $(cat "$hist" 2>/dev/null)"
  n_hist=$(wc -l < "$hist")
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update apply --target "$SU_NEW" --auto 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out == *'(failed-before)'* ]] && [ "$(wc -l < "$hist")" = "$n_hist" ] \
    || fail "failed auto target was not skipped with failed-before (rc=$rc): out=$out hist=$(cat "$hist")"

  chmod -R u+w "$V" 2>/dev/null || :
}

_sui_failed_history() {
  jq -cn --arg s "$SU_NEW" --arg v "${SU_NEW:0:7}" --arg fs "$SU_OLD" --arg fv "${SU_OLD:0:7}" \
    '{state:"failed",kind:"update",step:4,from:{version:$fv,commit:$fs},target:{version:$v,commit:$s},autoPin:false,auto:true,reason:"",busyCards:[],error:"restart failed",startedAt:"2026-12-21T00:00:00Z",updatedAt:"2026-12-21T00:00:00Z",completedAt:"2026-12-21T00:00:00Z"}' > "$hist" || fail "failed history setup"
}

# Bug caught (#3921): automatic self-update repeated a cancelled target, skipped a new one or ignored corrupt history.
t_selfupdateautonewtarget() {
  local SU_OLD SU_NEW SU_CANC SU_NEW2 mach sf hist job out rc n_hist
  _su_apply_setup
  mach=$XDG_CONFIG_HOME/conveyor/machine
  sf=$mach/self-update.json; hist=$mach/self-update-history.jsonl
  # Keep both prior targets in history without running a second install and service restart in this case.
  _sui_failed_history
  printf '#!/bin/sh\n# launcher v3\n' > "$D/bin/conveyor"
  git -C "$D" add bin/conveyor && git -C "$D" commit -qm "launcher v3" && SU_CANC=$(git -C "$D" rev-parse HEAD) || fail "SU_CANC failed"
  printf '#!/bin/sh\n# launcher v4\n' > "$D/bin/conveyor"
  git -C "$D" add bin/conveyor && git -C "$D" commit -qm "launcher v4" && SU_NEW2=$(git -C "$D" rev-parse HEAD) || fail "SU_NEW2 failed"
  git -C "$D" push -q origin main || fail "push failed"

  # Cancelled auto attempt for SU_CANC records auto:true, state:idle, error:cancelled, then skips repeat.
  job=$mach/self-update.job.cancel
  : > "$mach/self-update.cancel"
  jq -cn --arg s "$SU_CANC" --arg v "${SU_CANC:0:7}" --arg fs "$SU_OLD" --arg fv "${SU_OLD:0:7}" \
    '{kind:"update",sha:$s,ver:$v,now:0,autoPin:false,auto:true,by:"cli",reason:"",fromSha:$fs,fromVer:$fv,startedAt:"2026-12-21T00:00:00Z"}' > "$job"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update _worker "$job" 2>&1); rc=$?
  [ "$rc" = 1 ] && [ "$(tail -n 1 "$hist" | jq -r '[.state, .error, .auto, .target.commit] | join("|")')" = "idle|cancelled|true|$SU_CANC" ] \
    || fail "cancelled auto worker did not record auto:true cancelled history (rc=$rc): out=$out hist=$(cat "$hist" 2>/dev/null)"
  n_hist=$(wc -l < "$hist")
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update apply --target "$SU_CANC" --auto 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out == *'(cancelled-before)'* ]] && [ "$(wc -l < "$hist")" = "$n_hist" ] \
    || fail "cancelled auto target was not skipped with cancelled-before (rc=$rc): out=$out hist=$(cat "$hist")"

  # Corrupt history JSONL fails closed instead of running apply --auto for SU_NEW2.
  cp "$hist" "$hist.ok"
  printf '{broken\n' >> "$hist"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update apply --target "$SU_NEW2" --auto 2>&1); rc=$?
  [ "$rc" = 1 ] && [[ $out == *'self-update-history.jsonl'* ]] \
    || fail "corrupt history did not fail closed (rc=$rc): out=$out"
  mv -f "$hist.ok" "$hist"

  # A new target commit (SU_NEW2) is not blocked by SU_NEW's failed-before or SU_CANC's cancelled-before entry.
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update apply --target "$SU_NEW2" --auto 2>&1); rc=$?
  [ "$rc" = 0 ] && _su_wait_done "$sf" \
    && [ "$(jq -r '[.state, .target.commit] | join("|")' "$sf")" = "done|$SU_NEW2" ] \
    && [ "$(tail -n 1 "$hist" | jq -r '[.state, .auto, .target.commit] | join("|")')" = "done|true|$SU_NEW2" ] \
    || fail "new target SU_NEW2 did not run (rc=$rc): out=$out sf=$(cat "$sf")"

  chmod -R u+w "$V" 2>/dev/null || :
}

# Bug caught (#3921): a manual apply for a target with failed-before did not clear the automatic skip for that target
# (even when the manual attempt also ended failed).
t_selfupdateautoclear() {
  local d=$T/$CASE SU_OLD SU_NEW host mach sf hist out rc
  _su_apply_setup
  host=$XDG_CONFIG_HOME/conveyor/host.json; mach=${host%/*}/machine
  sf=$mach/self-update.json; hist=$mach/self-update-history.jsonl
  _sui_failed_history

  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update apply --target "$SU_NEW" --auto 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out == *'(failed-before)'* ]] \
    || fail "seeded failed-before target was not skipped (rc=$rc): out=$out"

  _sui_fail_svc_stub
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update apply --target "$SU_NEW" --now 2>&1); rc=$?
  [ "$rc" = 0 ] && _su_wait_done "$sf" || fail "manual apply SU_NEW did not run (rc=$rc): $out"
  [ "$(tail -n 1 "$hist" | jq -r '[.state, .auto, .target.commit] | join("|")')" = "failed|false|$SU_NEW" ] \
    || fail "manual apply did not append auto:false history: $(tail -n 1 "$hist")"

  _su_svc_stub "$d" "$host"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update apply --target "$SU_NEW" --auto 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out != *'(failed-before)'* ]] && _su_wait_done "$sf" \
    && [ "$(jq -r '[.state, .target.commit] | join("|")' "$sf")" = "done|$SU_NEW" ] \
    || fail "auto apply SU_NEW stayed skipped after manual apply (rc=$rc): out=$out sf=$(cat "$sf")"

  chmod -R u+w "$V" 2>/dev/null || :
}

# Bug caught (#3921 E2): cancelling a stale manual drain (state=draining, no lock held) via self-update cancel
# must append the manual cancelled entry to history so it clears an earlier auto skip for that target.
t_selfupdatecancelclear() {
  local d=$T/$CASE SU_OLD SU_NEW host mach sf hist job out rc n_hist
  _su_apply_setup
  host=$XDG_CONFIG_HOME/conveyor/host.json; mach=${host%/*}/machine
  sf=$mach/self-update.json; hist=$mach/self-update-history.jsonl

  job=$mach/self-update.job.stale
  : > "$mach/self-update.cancel"
  jq -cn --arg s "$SU_NEW" --arg v "${SU_NEW:0:7}" --arg fs "$SU_OLD" --arg fv "${SU_OLD:0:7}" \
    '{kind:"update",sha:$s,ver:$v,now:0,autoPin:false,auto:true,by:"cli",reason:"",fromSha:$fs,fromVer:$fv,startedAt:"2026-12-21T00:00:00Z"}' > "$job"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update _worker "$job" 2>&1); rc=$?
  [ "$rc" = 1 ] && [ "$(tail -n 1 "$hist" | jq -r '[.state, .error, .auto, .target.commit] | join("|")')" = "idle|cancelled|true|$SU_NEW" ] \
    || fail "cancelled auto worker for SU_NEW did not record history (rc=$rc): out=$out hist=$(cat "$hist" 2>/dev/null)"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update apply --target "$SU_NEW" --auto 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out == *'(cancelled-before)'* ]] \
    || fail "SU_NEW was not skipped with cancelled-before before stale-drain cancel (rc=$rc): out=$out"

  jq -cn --arg s "$SU_NEW" --arg v "${SU_NEW:0:7}" --arg fs "$SU_OLD" --arg fv "${SU_OLD:0:7}" \
    '{state:"draining",kind:"update",step:3,from:{version:$fv,commit:$fs},target:{version:$v,commit:$s},autoPin:false,auto:false,reason:"",busyCards:["1 card running"],error:null,startedAt:"2026-12-21T00:00:00Z",updatedAt:"2026-12-21T00:00:00Z",completedAt:null}' > "$sf"
  jq -cn '{pid:999999,started:"",since:"2026-12-21T00:00:00Z"}' > "$mach/restart.json"
  n_hist=$(wc -l < "$hist")
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update cancel 2>&1); rc=$?
  [ "$rc" = 0 ] && [ ! -e "$mach/restart.json" ] && [ "$(wc -l < "$hist")" = "$((n_hist + 1))" ] \
    && [ "$(jq -r '[.state, .error, .auto, .target.commit] | join("|")' "$sf")" = "idle|cancelled|false|$SU_NEW" ] \
    && [ "$(tail -n 1 "$hist" | jq -r '[.state, .error, .auto, .target.commit] | join("|")')" = "idle|cancelled|false|$SU_NEW" ] \
    || fail "stale-drain self-update cancel did not append manual cancelled history (rc=$rc): out=$out sf=$(cat "$sf" 2>/dev/null) hist=$(cat "$hist" 2>/dev/null)"

  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update apply --target "$SU_NEW" --auto 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out != *'(cancelled-before)'* ]] && _su_wait_done "$sf" \
    && [ "$(jq -r '[.state, .target.commit] | join("|")' "$sf")" = "done|$SU_NEW" ] \
    && [ "$(tail -n 1 "$hist" | jq -r '[.state, .auto, .target.commit] | join("|")')" = "done|true|$SU_NEW" ] \
    || fail "auto apply SU_NEW stayed skipped after stale-drain manual cancel (rc=$rc): out=$out sf=$(cat "$sf")"

  chmod -R u+w "$V" 2>/dev/null || :
}

# Bug caught (#3999 slice 2): self-update status printed stopped instead of checkout for a live no-commit machine
# process, _su_running_commit() fell back to project/install commits so apply --auto skipped updating, or failed-before
# stopped being honored in the checkout state.
t_selfupdatecheckout() {
  local d=$T/$CASE SU_OLD SU_NEW SU_NEW2 host mach sf hist started out rc run_out
  _su_apply_setup
  host=$XDG_CONFIG_HOME/conveyor/host.json; mach=${host%/*}/machine
  sf=$mach/self-update.json; hist=$mach/self-update-history.jsonl
  started=$(. "$SRC/lib/portable.sh" && p_started "$$") || fail "p_started failed"
  printf '#!/bin/sh\n# launcher v3\n' > "$D/bin/conveyor"
  git -C "$D" add bin/conveyor && git -C "$D" commit -qm "launcher v3" && SU_NEW2=$(git -C "$D" rev-parse HEAD) \
    && git -C "$D" push -q origin main || fail "push SU_NEW2 failed"

  # 1. Stopped (no machine/loop.json) prints machine: stopped and machineState=stopped, machineCommit=null.
  rm -f "$mach/loop.json"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update status 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out == *'machine: stopped'* ]] \
    || fail "stopped status did not print machine: stopped (rc=$rc): $out"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update status --json 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$(jq -r '[.running.machineState, (.running.machineCommit == null)] | join("|")' <<<"$out")" = "stopped|true" ] \
    || fail "stopped status --json mismatch (rc=$rc): $out"

  # 2. Live no-commit machine/loop.json prints full 'checkout' (not truncated) and machineState=checkout, machineCommit=null.
  jq -cn --argjson p "$$" --arg s "$started" '{pid:$p,started:$s}' > "$mach/loop.json"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update status 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out == *'machine: checkout  '* ]] \
    || fail "checkout status did not print machine: checkout (rc=$rc): $out"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update status --json 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$(jq -r '[.running.machineState, (.running.machineCommit == null)] | join("|")' <<<"$out")" = "checkout|true" ] \
    || fail "checkout status --json mismatch (rc=$rc): $out"

  # 3. _su_running_commit() returns empty in checkout state even with OWN, ENGINE, default-version, and RAN set.
  jq -n --arg c "$SU_NEW" '{commit:$c,taken:[$c]}' > "$R/.git/conveyor-engine.json"
  # shellcheck disable=SC2016 # expanded inside fx_load
  run_out=$(XDG_CONFIG_HOME=$d/config XDG_DATA_HOME=$d/data fx_load '
    . "$HERE/lib/machine.sh"; . "$HERE/lib/install.sh"; . "$HERE/lib/selfupdateapply.sh"
    OWN='"$SU_NEW"'; RAN='"$SU_NEW"'; _su_running_commit
  ' 2>&1); rc=$?
  [ "$rc" = 0 ] && [ -z "$run_out" ] \
    || fail "_su_running_commit fell back in checkout state (rc=$rc): [$run_out]"

  # A live checkout must neither mark the project version running nor silently pin it without a switch.
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update versions --json 2>&1) \
    && jq -e '.running == null and (.versions | length > 0) and all(.versions[]; .running == false)' <<<"$out" >/dev/null \
    || fail "checkout versions marked an install running: $out"
  # shellcheck disable=SC2016 # expanded inside fx_load
  run_out=$(XDG_CONFIG_HOME=$d/config XDG_DATA_HOME=$d/data fx_load '
    . "$HERE/lib/machine.sh"; . "$HERE/lib/install.sh"; . "$HERE/lib/selfupdateapply.sh"
    OWN='"$SU_NEW"'
    _su_start_switch() { echo "$1 $2"; }
    selfupdate_pin "$OWN"
  ' 2>&1) && [ "$run_out" = "pin $SU_NEW" ] || fail "checkout pin skipped the switch: $run_out"

  # 4. apply --auto starts an update even when ENGINE already names SU_NEW, restarting the checkout process onto SU_NEW.
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update apply --target "$SU_NEW" --auto 2>&1); rc=$?
  [ "$rc" = 0 ] && _su_wait_done "$sf" \
    && [ "$(jq -r '[.state, .target.commit] | join("|")' "$sf")" = "done|$SU_NEW" ] \
    && [ "$(jq -r '.commit' "$mach/loop.json")" = "$SU_NEW" ] \
    || fail "apply --auto did not start/complete from checkout (rc=$rc): out=$out sf=$(cat "$sf" 2>/dev/null) loop=$(cat "$mach/loop.json" 2>/dev/null)"

  # 5. failed-before is still honored in checkout state.
  jq -cn --argjson p "$$" --arg s "$started" '{pid:$p,started:$s}' > "$mach/loop.json"
  jq -cn --arg s "$SU_NEW2" --arg v "${SU_NEW2:0:7}" '{state:"failed",kind:"update",step:4,from:{version:null,commit:null},target:{version:$v,commit:$s},autoPin:false,auto:true,reason:"",busyCards:[],warnings:[],error:"boom",startedAt:"2026-12-23T00:00:00Z",updatedAt:"2026-12-23T00:00:00Z",completedAt:"2026-12-23T00:00:00Z"}' > "$hist"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update apply --target "$SU_NEW2" --auto 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out == *'(failed-before)'* ]] \
    || fail "failed-before was not enforced in checkout state (rc=$rc): out=$out"

  # 6. Bug caught (#3999 E1): rollback with no target in checkout state picked SU_NEW instead of SU_OLD.
  jq -cn --arg old "$SU_OLD" --arg new "$SU_NEW" '{commit:$new,taken:[$old,$new]}' > "$R/.git/conveyor-engine.json"
  rm -f "$sf"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update rollback --reason bad 2>&1); rc=$?
  [ "$rc" = 0 ] && _su_wait_done "$sf" \
    && [ "$(jq -r '[.state, .target.commit, .autoPin] | join("|")' "$sf")" = "done|$SU_OLD|true" ] \
    && [ "$(jq -r '.updates.pin.commit' "$host")" = "$SU_OLD" ] \
    || fail "rollback in checkout state did not pick previous commit SU_OLD (rc=$rc): out=$out sf=$(cat "$sf" 2>/dev/null) host=$(cat "$host" 2>/dev/null)"

  chmod -R u+w "$V" 2>/dev/null || :
}

# Bug caught (#3999 slice 2): _su_phase_apply() restarted a checkout machine process under updates.mode=off or with no
# installed version, failed _su_phase_verify(), or omitted the machine-restart warning on skipped/failed restarts.
t_selfupdatecheckoutskip() {
  local d=$T/$CASE SU_OLD SU_NEW host mach sf started out rc missing=eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee
  _su_apply_setup
  host=$XDG_CONFIG_HOME/conveyor/host.json; mach=${host%/*}/machine
  sf=$mach/self-update.json
  started=$(. "$SRC/lib/portable.sh" && p_started "$$") || fail "p_started failed"
  bash "$D/conveyor/conveyor.sh" install "$SU_NEW" >/dev/null 2>&1 || fail "install SU_NEW failed"

  # 1. mode=off leaves checkout process running and records machine-restart warning; _su_phase_verify still passes.
  jq -cn --argjson p "$$" --arg s "$started" '{pid:$p,started:$s}' > "$mach/loop.json"
  jq '.updates = {mode:"off"}' "$host" > "$d/h.new" && mv -f "$d/h.new" "$host"
  # shellcheck disable=SC2016 # expanded inside fx_load
  out=$(XDG_CONFIG_HOME=$d/config XDG_DATA_HOME=$d/data HOME=$d/home fx_load '
    . "$HERE/lib/prompts.sh"; . "$HERE/lib/pick.sh"; . "$HERE/lib/run.sh"
    . "$HERE/lib/machine.sh"; . "$HERE/lib/install.sh"; . "$HERE/lib/selfupdateapply.sh"
    SU_J_KIND=update SU_J_SHA='"$SU_NEW"' SU_J_VER='"${SU_NEW:0:7}"' SU_J_NOW=0 SU_J_AUTOPIN=false SU_J_AUTO=0
    SU_J_BY=cli SU_J_REASON="" SU_J_FROM_SHA="" SU_J_FROM_VER="" SU_J_STARTED=2026-12-23T00:00:00Z
    SU_J_WARNINGS="[]" SU_MINE_MARKER="" SU_GO_MARKER="" SU_SVC_MAIN=""
    _su_phase_apply && _su_phase_verify
  ' 2>&1); rc=$?
  [ "$rc" = 0 ] && ! grep -qF 'conveyor-machine' "$d/svc.log" 2>/dev/null \
    && [ "$(jq -r 'has("commit")' "$mach/loop.json")" = false ] \
    && [ "$(jq -r '[.state, (.warnings | map(select(.step == "machine-restart")) | length > 0)] | join("|")' "$sf")" = "done|true" ] \
    || fail "mode=off did not skip checkout restart with machine-restart warning (rc=$rc): out=$out sf=$(cat "$sf" 2>/dev/null) svc=$(cat "$d/svc.log" 2>/dev/null)"

  # 2. No installed version for target leaves checkout process running and records machine-restart warning.
  jq '.updates = {mode:"auto"}' "$host" > "$d/h.new" && mv -f "$d/h.new" "$host"
  rm -f "$sf" "$d/svc.log"
  printf '#!/bin/sh\n# regular launcher\n' > "$d/home/.local/bin/conveyor" && chmod 755 "$d/home/.local/bin/conveyor"
  # shellcheck disable=SC2016 # expanded inside fx_load
  out=$(XDG_CONFIG_HOME=$d/config XDG_DATA_HOME=$d/data HOME=$d/home fx_load '
    . "$HERE/lib/prompts.sh"; . "$HERE/lib/pick.sh"; . "$HERE/lib/run.sh"
    . "$HERE/lib/machine.sh"; . "$HERE/lib/install.sh"; . "$HERE/lib/selfupdateapply.sh"
    SU_J_KIND=update SU_J_SHA='"$missing"' SU_J_VER='"${missing:0:7}"' SU_J_NOW=0 SU_J_AUTOPIN=false SU_J_AUTO=0
    SU_J_BY=cli SU_J_REASON="" SU_J_FROM_SHA="" SU_J_FROM_VER="" SU_J_STARTED=2026-12-23T00:00:00Z
    SU_J_WARNINGS="[]" SU_MINE_MARKER="" SU_GO_MARKER="" SU_SVC_MAIN=""
    _su_phase_apply
  ' 2>&1); rc=$?
  [ "$rc" = 0 ] && [ ! -e "$d/svc.log" ] \
    && [ "$(jq -r 'has("commit")' "$mach/loop.json")" = false ] \
    && [ "$(jq -r '.warnings | map(select(.step == "machine-restart")) | length > 0' "$sf")" = true ] \
    || fail "no-version did not skip checkout restart with machine-restart warning (rc=$rc): out=$out sf=$(cat "$sf" 2>/dev/null) svc=$(cat "$d/svc.log" 2>/dev/null)"

  # 3. Failed restart records machine-restart warning on the failed state.
  _sui_fail_svc_stub
  rm -f "$sf" "$d/home/.local/bin/conveyor"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update apply --target "$SU_NEW" --now 2>&1); rc=$?
  [ "$rc" = 0 ] && _su_wait_done "$sf" \
    && [ "$(jq -r '[.state, (.warnings | map(select(.step == "machine-restart")) | length > 0)] | join("|")' "$sf")" = "failed|true" ] \
    || fail "failed checkout restart did not record machine-restart warning (rc=$rc): out=$out sf=$(cat "$sf" 2>/dev/null)"

  # 4. Bug caught (#3999 E3, E10, E11): checkout machine with no unpinned non-checkout project ended done with no
  # warning and repeated on every auto pass; the fixture must use host.json records (not projects) with a working svc stub.
  local pinr=$d/pinned hist=$mach/self-update-history.jsonl
  _su_svc_stub "$d" "$host"
  mkdir -p "$pinr/.conveyor" "$pinr/conveyor/state"
  git -C "$pinr" init -q && echo '[]' > "$pinr/conveyor/state/issues.json"
  cp "$ST/control.json" "$pinr/conveyor/state/control.json"
  jq --arg c "$SU_OLD" 'del(.plugin.follow) | .plugin.commit = $c' "$R/.conveyor/project.json" > "$pinr/.conveyor/project.json"
  jq -cn --arg r1 "$R" --arg r2 "$pinr" \
    '{records:[{repo:"proj-ck",main:$r1,engine:"checkout"},{repo:"proj-pin",main:$r2}],updates:{mode:"auto"}}' > "$host"
  jq -cn --argjson p "$$" --arg s "$started" '{pid:$p,started:$s}' > "$mach/loop.json"
  rm -f "$sf" "$hist" "$d/svc.log"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update apply --target "$SU_NEW" --auto 2>&1); rc=$?
  [ "$rc" = 0 ] && _su_wait_done "$sf" \
    && [ "$(jq -r '[.state, .auto, (.warnings | map(select(.step == "machine-restart")) | length > 0)] | join("|")' "$sf")" = "failed|true|true" ] \
    && [[ $(jq -r '.warnings | map(select(.step == "machine-restart") | .message) | join("; ")' "$sf") == *'no unpinned, non-checkout project'*'pins or follows a commit'* ]] \
    && [ ! -e "$d/svc.log" ] \
    && [ "$(jq -r 'has("commit")' "$mach/loop.json")" = false ] \
    || fail "checkout with no eligible project did not fail with machine-restart warning (rc=$rc): out=$out sf=$(cat "$sf" 2>/dev/null) svc=$(cat "$d/svc.log" 2>/dev/null)"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update apply --target "$SU_NEW" --auto 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out == *'(failed-before)'* ]] \
    || fail "checkout with no eligible project did not stop auto retry via failed-before (rc=$rc): out=$out"

  # 5. Bug caught (#3999 E9): an automatic belt-busy deferral erased the machine-restart warning left by a blocked
  # manual apply while the machine process still ran with no commit.
  jq -cn --arg r "$(basename "$R")" --arg m "$R" '{records:[{repo:$r,main:$m}],updates:{mode:"auto"}}' > "$host"
  jq -cn --argjson p "$$" --arg s "$started" '{pid:$p,started:$s}' > "$mach/loop.json"
  jq -cn --argjson p "$$" --arg s "$started" --arg c "$SU_OLD" '{pid:$p,started:$s,commit:$c,running:1}' > "$ST/loop.json"
  rm -f "$sf" "$hist" "$d/svc.log"
  _sui_fail_svc_stub
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update apply --target "$SU_NEW" --now 2>&1); rc=$?
  [ "$rc" = 0 ] && _su_wait_done "$sf" \
    && [ "$(jq -r '.warnings | map(select(.step == "machine-restart")) | length' "$sf")" = 1 ] \
    || fail "manual apply --now did not record machine-restart warning before belt-busy check (rc=$rc): out=$out sf=$(cat "$sf" 2>/dev/null)"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update apply --target "$SU_NEW" --auto 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$(jq -r '[.state, .reason, (.warnings | map(select(.step == "machine-restart")) | length)] | join("|")' "$sf")" = "idle|belt-busy|1" ] \
    || fail "belt-busy auto apply erased machine-restart warning in checkout state (rc=$rc): out=$out sf=$(cat "$sf" 2>/dev/null)"
  rm -f "$ST/loop.json"

  chmod -R u+w "$V" 2>/dev/null || :
}

# Bug caught (#3999 F1): auto-update early ends (stage failure, precheck refusal, drain blocked/failed/cancelled)
# went through _su_write_phase(), which wrote empty SU_J_WARNINGS instead of carrying SU_J_PREV_WARNS, erasing the
# machine-restart warning while the machine still ran with no commit.
t_selfupdatecheckoutwarn() {
  local d=$T/$CASE SU_OLD SU_NEW SU_REF host mach sf started out rc prev_msg warn_json job bad=dddddddddddddddddddddddddddddddddddddddd
  _su_apply_setup
  host=$XDG_CONFIG_HOME/conveyor/host.json; mach=${host%/*}/machine; sf=$mach/self-update.json
  started=$(. "$SRC/lib/portable.sh" && p_started "$$") || fail "p_started failed"
  { printf '#!/usr/bin/env bash\n[ "${BASH_SOURCE[0]}" = "$0" ] && [ "${1:-}" = check ] && { echo "refused by pack check" >&2; exit 1; }\n'; sed '1d' "$D/conveyor/lib/pack.sh"; } > "$d/pack.sh.ref"
  mv -f "$d/pack.sh.ref" "$D/conveyor/lib/pack.sh" && chmod +x "$D/conveyor/lib/pack.sh"
  git -C "$D" add conveyor/lib/pack.sh && git -C "$D" commit -qm "refuse pack check" && SU_REF=$(git -C "$D" rev-parse HEAD) \
    && git -C "$D" push -q origin main || fail "push SU_REF failed"
  jq '.updates = {mode:"auto"}' "$host" > "$d/h.new" && mv -f "$d/h.new" "$host"
  jq -cn --argjson p "$$" --arg s "$started" '{pid:$p,started:$s}' > "$mach/loop.json"

  # 1. Exact proof input: blocked apply --now leaves machine-restart warning; idle apply --auto hits precheck refusal.
  _sui_fail_svc_stub
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update apply --target "$SU_NEW" --now 2>&1); rc=$?
  [ "$rc" = 0 ] && _su_wait_done "$sf" \
    && prev_msg=$(jq -r '.warnings | map(select(.step == "machine-restart") | .message)[0] // ""' "$sf") && [ -n "$prev_msg" ] \
    || fail "blocked apply --now did not record machine-restart warning (rc=$rc): out=$out sf=$(cat "$sf" 2>/dev/null)"
  _su_svc_stub "$d" "$host"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update apply --target "$SU_REF" --auto 2>&1); rc=$?
  [ "$rc" = 0 ] && _su_wait_done "$sf" \
    && [ "$(jq -r '[.state, .step, .auto, (.warnings | map(select(.step == "machine-restart")) | length)] | join("|")' "$sf")" = "blocked|2|true|1" ] \
    && [ "$(jq -r '.warnings[0].message' "$sf")" = "$prev_msg" ] \
    && [ "$(jq -r '.refused.commit // ""' "$R/.git/conveyor-engine.json")" = "$SU_REF" ] \
    || fail "precheck-refused auto apply erased machine-restart warning (rc=$rc): out=$out sf=$(cat "$sf" 2>/dev/null) eng=$(cat "$R/.git/conveyor-engine.json" 2>/dev/null)"

  # 2. Stage failure (step 1) preserves prevMrWarnings while in checkout.
  warn_json='[{"step":"machine-restart","message":"machine process runs with no commit and test"}]'
  job=$mach/self-update.job.stagefail
  jq -cn --arg s "$bad" --arg v "${bad:0:7}" --argjson pw "$warn_json" \
    '{kind:"update",sha:$s,ver:$v,now:0,autoPin:false,auto:true,by:"cli",reason:"",fromSha:"",fromVer:"",startedAt:"2026-12-23T00:00:00Z",prevMrWarnings:$pw}' > "$job"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update _worker "$job" 2>&1); rc=$?
  [ "$rc" = 1 ] && [ "$(jq -r '[.state, .step, (.warnings | map(select(.step == "machine-restart")) | length)] | join("|")' "$sf")" = "failed|1|1" ] \
    || fail "stage failure erased machine-restart warning (rc=$rc): out=$out sf=$(cat "$sf" 2>/dev/null)"

  # 3a. Drain cancelled (step 3) preserves prevMrWarnings.
  job=$mach/self-update.job.dcancel; : > "$mach/self-update.cancel"
  jq -cn --arg s "$SU_NEW" --arg v "${SU_NEW:0:7}" --argjson pw "$warn_json" \
    '{kind:"update",sha:$s,ver:$v,now:0,autoPin:false,auto:true,by:"cli",reason:"",fromSha:"",fromVer:"",startedAt:"2026-12-23T00:00:00Z",prevMrWarnings:$pw}' > "$job"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update _worker "$job" 2>&1); rc=$?
  [ "$rc" = 1 ] && [ "$(jq -r '[.state, .step, .error, (.warnings | map(select(.step == "machine-restart")) | length)] | join("|")' "$sf")" = "idle|3|cancelled|1" ] \
    || fail "drain cancel erased machine-restart warning (rc=$rc): out=$out sf=$(cat "$sf" 2>/dev/null)"

  # 3b. Drain blocked by existing restart marker (step 3) preserves prevMrWarnings.
  job=$mach/self-update.job.dblock
  jq -cn --argjson p "$$" --arg s "$started" '{pid:$p,started:$s,since:"2026-12-23T00:00:00Z"}' > "$mach/restart.json"
  jq -cn --arg s "$SU_NEW" --arg v "${SU_NEW:0:7}" --argjson pw "$warn_json" \
    '{kind:"update",sha:$s,ver:$v,now:0,autoPin:false,auto:true,by:"cli",reason:"",fromSha:"",fromVer:"",startedAt:"2026-12-23T00:00:00Z",prevMrWarnings:$pw}' > "$job"
  out=$(CONVEYOR_MAIN=$R bash "$D/conveyor/conveyor.sh" self-update _worker "$job" 2>&1); rc=$?
  rm -f "$mach/restart.json"
  [ "$rc" = 1 ] && [ "$(jq -r '[.state, .step, (.warnings | map(select(.step == "machine-restart")) | length)] | join("|")' "$sf")" = "blocked|3|1" ] \
    || fail "drain blocked erased machine-restart warning (rc=$rc): out=$out sf=$(cat "$sf" 2>/dev/null)"

  # 3c. Drain failed (invalid CONVEYOR_RESTART_LIMIT, step 3) preserves prevMrWarnings.
  job=$mach/self-update.job.dfail
  jq -cn --arg s "$SU_NEW" --arg v "${SU_NEW:0:7}" --argjson pw "$warn_json" \
    '{kind:"update",sha:$s,ver:$v,now:0,autoPin:false,auto:true,by:"cli",reason:"",fromSha:"",fromVer:"",startedAt:"2026-12-23T00:00:00Z",prevMrWarnings:$pw}' > "$job"
  out=$(CONVEYOR_MAIN=$R CONVEYOR_RESTART_LIMIT=bad bash "$D/conveyor/conveyor.sh" self-update _worker "$job" 2>&1); rc=$?
  [ "$rc" = 1 ] && [ "$(jq -r '[.state, .step, (.warnings | map(select(.step == "machine-restart")) | length)] | join("|")' "$sf")" = "failed|3|1" ] \
    || fail "drain failed erased machine-restart warning (rc=$rc): out=$out sf=$(cat "$sf" 2>/dev/null)"

  # 4. Resolved warnings are dropped: no-commit warning on another commit, target warning on target commit, and on done.
  jq -cn --argjson p "$$" --arg s "$started" --arg c "$SU_OLD" '{pid:$p,started:$s,commit:$c}' > "$mach/loop.json"
  # shellcheck disable=SC2016 # expanded inside fx_load
  out=$(XDG_CONFIG_HOME=$d/config XDG_DATA_HOME=$d/data fx_load '
    . "$HERE/lib/machine.sh"; . "$HERE/lib/install.sh"; . "$HERE/lib/selfupdateapply.sh"
    SU_J_KIND=update SU_J_SHA='"$SU_NEW"' SU_J_VER='"${SU_NEW:0:7}"' SU_J_AUTOPIN=false SU_J_AUTO=1
    SU_J_REASON="" SU_J_FROM_SHA='"$SU_OLD"' SU_J_FROM_VER='"${SU_OLD:0:7}"' SU_J_STARTED=2026-12-23T00:00:00Z
    SU_J_WARNINGS="[]" SU_J_PREV_WARNS='\''[{"step":"machine-restart","message":"machine process runs with no commit and test"}]'\''
    _su_write_phase failed 4 "[]" "boom" 1
  ' 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$(jq -r '.warnings | length' "$sf")" = 0 ] \
    || fail "resolved no-commit warning was resurrected on commit SU_OLD (rc=$rc): out=$out sf=$(cat "$sf" 2>/dev/null)"

  jq -cn --argjson p "$$" --arg s "$started" --arg c "$SU_NEW" '{pid:$p,started:$s,commit:$c}' > "$mach/loop.json"
  # shellcheck disable=SC2016 # expanded inside fx_load
  out=$(XDG_CONFIG_HOME=$d/config XDG_DATA_HOME=$d/data fx_load '
    . "$HERE/lib/machine.sh"; . "$HERE/lib/install.sh"; . "$HERE/lib/selfupdateapply.sh"
    SU_J_KIND=update SU_J_SHA='"$SU_NEW"' SU_J_VER='"${SU_NEW:0:7}"' SU_J_AUTOPIN=false SU_J_AUTO=1
    SU_J_REASON="" SU_J_FROM_SHA='"$SU_OLD"' SU_J_FROM_VER='"${SU_OLD:0:7}"' SU_J_STARTED=2026-12-23T00:00:00Z
    SU_J_WARNINGS="[]" SU_J_PREV_WARNS='\''[{"step":"machine-restart","message":"install-service failed: boom"}]'\''
    _su_write_phase failed 4 "[]" "board restart failed" 1
  ' 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$(jq -r '.warnings | length' "$sf")" = 0 ] \
    || fail "resolved target warning was resurrected on target commit SU_NEW (rc=$rc): out=$out sf=$(cat "$sf" 2>/dev/null)"

  # Keep the machine on SU_NEW for done after a successful service check.
  # shellcheck disable=SC2016 # expanded inside fx_load
  out=$(XDG_CONFIG_HOME=$d/config XDG_DATA_HOME=$d/data fx_load '
    . "$HERE/lib/machine.sh"; . "$HERE/lib/install.sh"; . "$HERE/lib/selfupdateapply.sh"
    SU_J_KIND=update SU_J_SHA='"$SU_NEW"' SU_J_VER='"${SU_NEW:0:7}"' SU_J_AUTOPIN=false SU_J_AUTO=1
    SU_J_REASON="" SU_J_FROM_SHA="" SU_J_FROM_VER="" SU_J_STARTED=2026-12-23T00:00:00Z
    SU_J_WARNINGS="[]" SU_J_PREV_WARNS='\''[{"step":"machine-restart","message":"install-service failed: boom"}]'\''
    _su_write_phase done 5 "[]" "" 1
  ' 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$(jq -r '.warnings | length' "$sf")" = 0 ] \
    || fail "old warning was copied onto terminal done state (rc=$rc): out=$out sf=$(cat "$sf" 2>/dev/null)"

  chmod -R u+w "$V" 2>/dev/null || :
}

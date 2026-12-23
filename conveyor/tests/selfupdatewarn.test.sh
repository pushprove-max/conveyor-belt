#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine case for carrying and clearing per-warning target commits on machine-restart warnings.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/install.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/selfupdate.sh"

# Bug caught (E1, E2): carrying a machine-restart warning for target A onto target B lost A's commit so it stayed
# after running A (E1), and comparing only against A's commit kept it after running the state's target B (E2).
t_selfupdatewarncommit() {
  local d=$T/$CASE SU_OLD SU_NEW other=cccccccccccccccccccccccccccccccccccccccc mach sf started out rc
  _su_apply_setup
  mach=$XDG_CONFIG_HOME/conveyor/machine; sf=$mach/self-update.json
  started=$(. "$SRC/lib/portable.sh" && p_started "$$") || fail "p_started failed"
  # shellcheck disable=SC2016 # expanded inside fx_load
  out=$(XDG_CONFIG_HOME=$d/config XDG_DATA_HOME=$d/data fx_load '
    . "$HERE/lib/machine.sh"; . "$HERE/lib/install.sh"; . "$HERE/lib/selfupdateapply.sh"
    SU_J_KIND=update SU_J_SHA='"$SU_OLD"' SU_J_VER='"${SU_OLD:0:7}"' SU_J_AUTOPIN=false SU_J_AUTO=1
    SU_J_REASON="" SU_J_FROM_SHA="" SU_J_FROM_VER="" SU_J_STARTED=2026-12-23T00:00:00Z SU_J_WARNINGS="[]"
    _su_add_warning machine-restart "install-service failed: boom"
    [ "$(jq -r ".[0].commit" <<<"$SU_J_WARNINGS")" = "'"$SU_OLD"'" ] || exit 10
    jq -cn --argjson p "$$" --arg s "'"$started"'" "{pid:\$p,started:\$s}" > "'"$mach"'/loop.json"
    jq -cn --arg c "'"$SU_OLD"'" "{target:{commit:\$c},warnings:[{step:\"machine-restart\",message:\"install-service failed: boom\"}]}" > "$SU_STATE"
    SU_J_PREV_WARNS=$(_su_carry_mr_warnings)
    [ "$(jq -r ".[0].commit" <<<"$SU_J_PREV_WARNS")" = "'"$SU_OLD"'" ] || exit 11
    SU_J_SHA='"$SU_NEW"' SU_J_VER='"${SU_NEW:0:7}"' SU_J_WARNINGS="[]"
    _su_write_phase blocked 2 "[]" "refused" 1
    [ "$(jq -r ".warnings[0].commit" "$SU_STATE")" = "'"$SU_OLD"'" ] || exit 12
    _su_write_belt_busy 3 "'"${SU_OLD:0:7}"'" "'"$SU_OLD"'" "'"${SU_NEW:0:7}"'" "'"$SU_NEW"'" "[\"c1\"]" "$SU_J_STARTED" "$SU_J_PREV_WARNS"
    [ "$(jq -r ".warnings[0].commit" "$SU_STATE")" = "'"$SU_OLD"'" ] || exit 13
    # Running a third commit neither A nor B keeps A warning with commit A.
    jq -cn --argjson p "$$" --arg s "'"$started"'" --arg c "'"$other"'" "{pid:\$p,started:\$s,commit:\$c}" > "'"$mach"'/loop.json"
    _su_write_phase blocked 2 "[]" "refused" 1
    [ "$(jq -r ".warnings[0].commit" "$SU_STATE")" = "'"$SU_OLD"'" ] || exit 14
    # E2: running the state target B clears carried warning for A (e.g. board restart fails after servicecheck on B).
    jq -cn --argjson p "$$" --arg s "'"$started"'" --arg c "'"$SU_NEW"'" "{pid:\$p,started:\$s,commit:\$c}" > "'"$mach"'/loop.json"
    _su_write_phase failed 4 "[]" "board restart failed: boom" 1
    [ "$(jq -r ".warnings | length" "$SU_STATE")" = 0 ] || exit 15
    jq -cn --arg c1 "'"$SU_NEW"'" --arg c2 "'"$SU_OLD"'" "{target:{commit:\$c1},warnings:[{step:\"machine-restart\",message:\"install-service failed: boom\",commit:\$c2}]}" > "$SU_STATE"
    [ "$(_su_carry_mr_warnings | jq -r "length")" = 0 ] || exit 16
    # E1: running warning commit A clears A warning even while state target is B.
    jq -cn --argjson p "$$" --arg s "'"$started"'" --arg c "'"$SU_OLD"'" "{pid:\$p,started:\$s,commit:\$c}" > "'"$mach"'/loop.json"
    _su_write_phase blocked 2 "[]" "refused" 1
    [ "$(jq -r ".warnings | length" "$SU_STATE")" = 0 ] || exit 17
    # Verify a warning for A carried through a third state B still retains A when read back with no args.
    jq -cn --arg c1 "'"$SU_NEW"'" --arg c2 "'"$SU_OLD"'" "{target:{commit:\$c1},warnings:[{step:\"machine-restart\",message:\"install-service failed: boom\",commit:\$c2}]}" > "$SU_STATE"
    jq -cn --argjson p "$$" --arg s "'"$started"'" "{pid:\$p,started:\$s}" > "'"$mach"'/loop.json"
    [ "$(_su_carry_mr_warnings | jq -r ".[0].commit")" = "'"$SU_OLD"'" ] || exit 18
  ' 2>&1); rc=$?
  [ "$rc" = 0 ] || fail "warning commit carry/clear failed (rc=$rc): out=$out sf=$(cat "$sf" 2>/dev/null)"
  chmod -R u+w "$V" 2>/dev/null || :
}

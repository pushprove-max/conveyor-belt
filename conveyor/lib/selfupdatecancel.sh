# SPDX-License-Identifier: Apache-2.0
# Cancel precheck and command for machine-wide self-update (sourced by lib/selfupdateapply.sh).

_su_cancel_precheck() {
  local cur_st='' locked=0
  if restartgoing; then
    echo "conveyor: the machine's Conveyor restarts already: the switch cannot be cancelled" >&2
    return 1
  fi
  if [ -f "$SU_LOCK" ] && ! ( flock -n 9 ) 9<"$SU_LOCK" 2>/dev/null; then
    locked=1
  fi
  if [ -f "$SU_STATE" ]; then
    cur_st=$(jq -r '.state // ""' "$SU_STATE" 2>/dev/null || :)
    if [ "$locked" = 1 ] && { [ "$cur_st" = applying ] || [ "$cur_st" = verifying ]; }; then
      echo "conveyor: self-update is already in $cur_st: it cannot be cancelled" >&2
      return 1
    fi
    if [ "$locked" = 1 ] && { [ "$cur_st" = staging ] || [ "$cur_st" = precheck ]; }; then
      : > "$SU_CANCEL" || return 1
      return 0
    fi
  fi
  return 3
}

# `conveyor.sh self-update cancel`
selfupdate_cancel() {
  local rc=0 cur_st='' js=''
  [ $# = 0 ] || { echo "usage: conveyor.sh self-update cancel" >&2; return 2; }
  mlocked _su_cancel_precheck; rc=$?
  case $rc in
    0) echo "conveyor: self-update cancel requested"; return 0 ;;
    1) return 1 ;;
    3) ;;
    *) return 1 ;;
  esac
  machinerestart --cancel || return 1
  if [ -f "$SU_STATE" ]; then
    cur_st=$(jq -r '.state // ""' "$SU_STATE" 2>/dev/null || :)
    if [ "$cur_st" = draining ]; then
      if [ ! -f "$SU_LOCK" ] || ( flock -n 9 ) 9<"$SU_LOCK" 2>/dev/null; then
        js=$(jq -c --arg now "$(_su_now_utc)" '.state = "idle" | .busyCards = [] | .error = "cancelled" | .updatedAt = $now | .completedAt = $now' "$SU_STATE" 2>/dev/null) \
          && _su_history_append "$js" && _su_state_write "$js" || :
      fi
    fi
  fi
  return 0
}

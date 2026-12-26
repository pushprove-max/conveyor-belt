# SPDX-License-Identifier: Apache-2.0
pushbusy() { [ -n "${worker:-}" ] && [ -e "$PUSHSTATE.busy" ]; }
# Only the parent reports pack and engine changes (packturn and samecode).
pushstart() {
  rm -f "$PUSHSTATE.busy" || return 1
  coproc PUSHWORK { inpushworker=1 pushworker >&2; }
  worker=$!
}
# The loop forwards card and control wakes through the coprocess pipe. A burst needs only one check.
pushwake() {
  [ -n "${PUSHWORK[1]:-}" ] && [ "${pushwoke:-}" != "$EPOCHSECONDS" ] || return 0
  pushwoke=$EPOCHSECONDS
  echo wake >&"${PUSHWORK[1]}"
}

# How many of the loop's cards in progress run no builder session: alive, with <worktree>.nocap standing (capmark()).
# Prints "<those in their land step, not waiting> <those that wait (<worktree>.idle)> <in their review step, not
# waiting> <in their test step, not waiting> [landing card ids]".
offcap() { # <the loop's own cards in progress, "<pid> <card>" one a line>
  local p c s n=0 w=0 r=0 t=0 landing=''
  while read -r p c; do
    [ -n "$c" ] && kill -0 "$p" 2>/dev/null || continue
    read -r s 2>/dev/null < "$CARDS/$c.nocap" || continue
    if [ -e "$CARDS/$c.idle" ]; then w=$((w + 1)); else
      case $s in land) n=$((n + 1)); landing+=" $c" ;; review) r=$((r + 1)) ;; test) t=$((t + 1)) ;; esac
    fi
  done <<<"$1"
  echo "$n $w $r $t$landing"
}
# Check the cards even when a different job or signal ended the wait first.
dispatchready() { # <pid to card map> <cards already landing> <last control record> <card file mark>
  local -n owned=$1
  local pid card
  [ -z "$dispatch" ] || return 0
  # Any writer can send URG before the record server sees the write.
  [ "$(p_filekey "$STATE")" = "$4" ] || return 0
  if ctlread 2>/dev/null; then [ "$CTL_V" = "$3" ] || return 0
  elif [ -n "$3" ]; then return 0; fi
  for pid in "${!owned[@]}"; do
    kill -0 "$pid" 2>/dev/null || return 0
    card=${owned[$pid]% *}
    # cardrun signals just before exiting. cardsbusy still counts any live process.
    [ ! -s "$CARDS/$card.exit" ] || return 0
    if [[ " $2 " != *" $card "* && -e "$CARDS/$card.nocap" && $(offcap "$pid $card") == "1 "* ]]; then return 0; fi
  done
  return 1
}

dispatchpick() { # <starts left> <record server folder>
  turnmark picks
  pushensure event || return 1
  packturn
  pickcontrol
  # A dead card's block counts towards blockrun before its slot can be used.
  turnended || return 1
  cardsbusy wake || return 1
  blockhold
  turnsay
  # Once a bounded run has spent its starts, only retried issues can use a slot.
  if [ "$1" != 0 ] || [ -s "$RETRIED" ]; then
    turneligible event || return 1
    [ -z "$asking" ] || turnpickstep
  fi
  [ ! -e "$2/failed" ]
}

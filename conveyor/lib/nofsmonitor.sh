#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# core.fsmonitor=false for every git this shell and its children run, whatever the checkout's config says. Sourced,
# never run: by conveyor.sh (the engine and its card sessions) and by shim.sh (each plugin hook). A monitor daemon (or
# a core.fsmonitor hook) that git talks to as it reads the index can hang a git call with no error: a card's
# `git write-tree` for 44 minutes, and the guard hook's `git ls-files` past its 30 s limit, which blocked the call.

# nofsmonitor [<array name>]: one pair goes after the pairs already in GIT_CONFIG_COUNT (a later pair wins), none when
# the last one is already this one (a nested call). An empty count is none, as git reads it. A count that is not a
# number fails (1) with nothing set, as git would refuse every call with it. With no array, the pair is exported to
# this shell. With an array, it goes on the array, for a git run under `env "${<array>[@]}"` (the pack's push.env:
# pushenv(), lib/push.sh; the repair lane's clean run: cleanrun(), lib/mainred.sh): its NAME=value items take the
# place of this shell's own, so its count and pairs are read from it first (a GIT_CONFIG_COUNT there hid the engine's
# pair, and the push and its hook read core.fsmonitor from the checkout), and a bad count is refused with an error.
nofsmonitor() {
  local n=${GIT_CONFIG_COUNT:-0} k v i p
  [ -z "${1:-}" ] || { local -n nfa=$1; for i in "${nfa[@]}"; do [[ $i != GIT_CONFIG_COUNT=* ]] || n=${i#*=}; done; n=${n:-0}; }
  [[ $n =~ ^(0|[1-9][0-9]{0,5})$ ]] || { [ -z "${1:-}" ] || echo "conveyor: GIT_CONFIG_COUNT=$n is not a count" >&2; return 1; }
  if ((n > 0)); then
    k=GIT_CONFIG_KEY_$((n - 1)) v=GIT_CONFIG_VALUE_$((n - 1)); k=${!k-} v=${!v-}
    [ -z "${1:-}" ] || for i in "${nfa[@]}"; do case $i in "GIT_CONFIG_KEY_$((n - 1))="*) k=${i#*=} ;; "GIT_CONFIG_VALUE_$((n - 1))="*) v=${i#*=} ;; esac; done
    [ "$k=$v" != core.fsmonitor=false ] || return 0
  fi
  p=("GIT_CONFIG_COUNT=$((n + 1))" "GIT_CONFIG_KEY_$n=core.fsmonitor" "GIT_CONFIG_VALUE_$n=false")
  if [ -n "${1:-}" ]; then nfa+=("${p[@]}"); else export "${p[@]}"; fi
}

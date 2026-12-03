#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# core.fsmonitor=false for every git this shell and its children run, whatever the checkout's config says. Sourced,
# never run: by conveyor.sh (the engine and its card sessions) and by shim.sh (each plugin hook). A monitor daemon (or
# a core.fsmonitor hook) that git talks to as it reads the index can hang a git call with no error: a card's
# `git write-tree` for 44 minutes, and the guard hook's `git ls-files` past its 30 s limit, which blocked the call.

# nofsmonitor: one pair goes after the pairs already in GIT_CONFIG_COUNT (a later pair wins), none when the last one
# is already this one (a nested call). An empty count is none, as git reads it. A count that is not a number fails (1)
# with nothing set, as git would refuse every call with it.
nofsmonitor() {
  local n=${GIT_CONFIG_COUNT:-0} k v
  [[ $n =~ ^(0|[1-9][0-9]{0,5})$ ]] || return 1
  k=GIT_CONFIG_KEY_$((n - 1)) v=GIT_CONFIG_VALUE_$((n - 1))
  if ((n == 0)) || [ "${!k-}=${!v-}" != core.fsmonitor=false ]; then
    export GIT_CONFIG_COUNT=$((n + 1)) "GIT_CONFIG_KEY_$n=core.fsmonitor" "GIT_CONFIG_VALUE_$n=false"
  fi
}

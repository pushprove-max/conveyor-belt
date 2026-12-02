#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Helpers of the perf cases (perf.test.sh, perfstreams.test.sh): lib/perf.sh's functions in a subshell, and the files
# of a range's readers in place of the state folder's. SRC is the engine folder, which the case file sets.

# <command> [<argument>...] with lib/perf.sh's functions (and lib/tuning.sh's, which perf_tuning reads), in a subshell,
# as on <os> (Linux or Darwin) with the host's /proc and /sys under <root> and the case's stubs ($T/$CASE/bin) first on
# PATH.
perffn() { # <os> <root> <command> [<argument>...]
  local os=$1 root=$2; shift 2
  ( export P_OS=$os P_HOSTROOT=$root PATH=$T/$CASE/bin:$PATH; . "$SRC/lib/tuning.sh" && . "$SRC/lib/testfiles.sh" && . "$SRC/lib/perf.sh" && "$@" )
}
# Writes <text> to the file <path>, making its folder.
put() { mkdir -p "$(dirname "$1")" && printf '%b' "$2" > "$1"; } # <path> <text>

# <command> [<argument>...] with the session file reader that the range's readers call (rollout(), lib/claudelast.sh), and
# the case's files in place of the state folder's readers: the card records ($T/$CASE/recs, recs()), the loop's
# samples ($T/$CASE/samples, stdb ask samples) and a test-slot pool of 4 slots, 2 of them held; no busy processes. The
# cards folder is $T/$CASE/cards, the state folder (its kept folder) $T/$CASE/state, Codex's home $T/$CASE/codex, and
# $HOME (the hooks' fire log) $T/$CASE. In perffn's subshell.
rangefix() {
  export HERE=$SRC CODE=$SRC ST=$T/$CASE/state STATE=$T/$CASE/state/cards.jsonl CARDS=$T/$CASE/cards CODEX_HOME=$T/$CASE/codex HOME=$T/$CASE PERF_LOOK=0
  . "$SRC/lib/session.sh" || return 1
  recs() { cat "$T/$CASE/recs"; }; stdb() { cat "$T/$CASE/samples"; }
  slot_pool() { export SLOT_N=4; }; slot_used() { echo 2; }; busy_table() { return 1; }
  "$@"
}
# A UTC time, as the records write it, <seconds> ago.
perfago() { jq -rn --argjson s "$((EPOCHSECONDS - $1))" '$s | todate'; } # <seconds>
# A line of a Codex session file (put's text), written <seconds> ago: its turn's start (task_started), or with <type> a
# response_item of that type, with <call id> its call_id.
rollline() { # <seconds> [<type> [<call id>]]
  if [ -n "${3:-}" ]; then printf '{"timestamp":"%s","type":"response_item","payload":{"type":"%s","call_id":"%s"}}\\n' "$(perfago "$1")" "$2" "$3"
  elif [ -n "${2:-}" ]; then printf '{"timestamp":"%s","type":"response_item","payload":{"type":"%s"}}\\n' "$(perfago "$1")" "$2"
  else printf '{"timestamp":"%s","type":"event_msg","payload":{"type":"task_started"}}\\n' "$(perfago "$1")"; fi
}
# perf_ai of <records> from <since>, with perf_streams' readings of the session outputs from <since> on.
aiof() { perf_streams "$(jq -n --arg s "$1" '$s | fromdate')" > "$T/$CASE/streams" && perf_ai "$1" "$T/$CASE/streams" < "$2"; } # <since> <records>

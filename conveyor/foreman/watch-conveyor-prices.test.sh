#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# The Foreman's Conveyor watcher, watch-conveyor.sh, on Needs you's models with no price: one poll (--once) of a
# snapshot given by CONVEYOR_FOREMAN_ASK. Each check has a Foreman folder of its own.
# Bug caught (#2008): the line was cut at 240 characters, so with many long names it ended in the middle of a name, lost
# the advice at its end and did not say how many names it left out.
# conveyor/foreman/ is outside the area map: .conveyor/test-links.json links watch-conveyor.sh to this file, so a change
# to watch-conveyor.sh alone runs it. The name watch-conveyor-<rest> follows its siblings'.
set -uo pipefail
SRC=$(cd "$(dirname "$0")" && pwd -P)
T=$(mktemp -d) || exit 1
trap 'rm -rf "$T"' EXIT
fails=0 M=$T/alpha
export HOME=$T/home XDG_CONFIG_HOME=$T/config
unset CONVEYOR_FOREMAN CONVEYOR_FOREMAN_DIR CONVEYOR_FOREMAN_ASK CLAUDE_PROJECT_DIR
mkdir -p "$HOME" "$XDG_CONFIG_HOME/conveyor" && jq -n --arg m "$M" '{records: [{repo: "alpha", main: $m}]}' > "$XDG_CONFIG_HOME/conveyor/host.json" \
  && git init -q "$M" && mkdir -p "$M/.conveyor" && jq -n '{plugin: {follow: "main"}}' > "$M/.conveyor/project.json" \
  || { echo "FAIL [watch-conveyor-prices]: the fixture was not made" >&2; exit 1; }
ADVICE='have no price; add them on the Board (Rules, Model prices) or with conveyor.sh prices add or prices alias'
# One poll of <case>'s Foreman, its snapshot's Needs you giving <models> (a JSON list) with no price; 0 with a wake,
# whose prices line (without its "alpha: ") is in line.
poll() { # <case> <models>
  local fd=$T/$1/foreman
  jq -cn --argjson m "$2" '{belt: [{card: "x"}], queue: {next: []}, health: {time: "2026-11-20T12:00:00Z", loop: true, gh: true,
    ghReached: true, state: "running", stuck: [], waiting: [], blocked: []},
    needsYou: {prices: {models: $m}}}' > "$T/$1.snap"
  line=; CONVEYOR_FOREMAN_DIR=$fd CONVEYOR_MAIN=$M CONVEYOR_FOREMAN_ASK="cat $T/$1.snap" bash "$SRC/watch-conveyor.sh" --once 2>> "$T/$1.err" || return
  line=$(grep -h ' models the belt runs or offers ' "$fd"/pending/*.wake); line=${line#alpha: }
}
check() { if "${@:2}"; then echo "ok [watch-conveyor-prices]: $1"; else echo "FAIL [watch-conveyor-prices]: $1: ${line:-no line} $(cat "$T"/*.err 2>/dev/null)" >&2; fails=$((fails + 1)); fi; }

# D2: 27 long names give at most 240 characters, the advice first, as many whole names as fit, no comma at the end,
# then how many more and the command that lists them. The names shown are the first ones whole and nothing else: a cut
# name before them (`cl, claude-...-0`) was not counted, so a line that held one passed.
many() {
  poll many "$(jq -cn '[range(27) | "claude-experimental-long-model-name-\(.)"]')" || return 1
  local list shown want
  list=$(sed 's/.*prices alias: //; s/ and [0-9]* more .*//' <<<"$line")
  shown=$(sed 's/, /\n/g' <<<"$list" | grep -c .)
  want=$(jq -rn --argjson n "$shown" '[range($n) | "claude-experimental-long-model-name-\(.)"] | join(", ")')
  local next=", claude-experimental-long-model-name-$shown" # the name after the last one shown: it must not fit too
  [ "${#line}" -le 240 ] && [[ $line == "27 models the belt runs or offers $ADVICE: "* ]] && [ "$shown" -gt 0 ] && [ "$list" = "$want" ] && [ $((${#line} + ${#next})) -gt 240 ] \
    && [[ $line == *[0-9]" and $((27 - shown)) more (conveyor.sh prices missing lists them)" ]]
}
check '27 long names give the advice, whole names that fit in 240 characters, and how many more' many
# A name longer than the line is not cut into it: the advice and the command alone.
long() { poll long "$(jq -cn --arg n "$(printf 'x%.0s' {1..300})" '[$n]')" && [ "$line" = "1 models the belt runs or offers $ADVICE (conveyor.sh prices missing lists them)" ]; }
check 'a name longer than the line gives the advice and the command alone' long
# An empty list gives no wake (before, the line "0 models ... have no price: "), and no error.
none() { ! poll none '[]' && [ ! -s "$T/none.err" ]; }
check 'an empty list of models with no price gives no wake' none

[ "$fails" = 0 ] || exit 1
echo "ok watch-conveyor-prices" # the pass of the case its FAIL lines name, as the main-red proof reads it

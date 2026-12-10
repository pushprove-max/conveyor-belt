#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# lib.sh pending_fresh, as waiter.sh deliver runs it before a stop relays the pending wakes: a wake this checkout
# queued under its folder name, before a record named it, is checked against the health of the record mine takes as
# this checkout's own. Each case calls pending_fresh directly on a wake file in the Foreman's pending folder, with
# `conveyor.sh health` a stub (CONVEYOR_FOREMAN_ASK) that prints $T/health.<repo>.
set -uo pipefail
SRC=$(cd "$(dirname "$0")" && pwd -P)
B=$(mktemp -d) || exit 1
trap 'rm -rf "$B"' EXIT
cd "$B" || exit 1
unset CONVEYOR_FOREMAN CONVEYOR_FOREMAN_ASK CONVEYOR_MAIN CLAUDE_PROJECT_DIR
fail() { echo "FAIL [$CASE]: $*"; exit 1; }

# Bug caught (review finding): the checkout "Alpha: Work" queued a wake of #7 blocked; then the host file got a record
# shop whose main is on another host, which mine takes as this checkout's own by its origin's name (repo_name).
# pending_fresh linked the folder name to a record by its path alone, so the line read no health and the wake was
# relayed after #7 was retried under shop.
t_remotename() {
  CASE=remotename T=$B/remotename M="$B/remotename/Alpha: Work"
  export XDG_CONFIG_HOME=$T/config HOME=$T/home CONVEYOR_FOREMAN_DIR=$T/fd CONVEYOR_MAIN=$M
  export CONVEYOR_FOREMAN_ASK="[ \"\$CONVEYOR_CMD\" = health ] || exit 3; cat \"$T/health.\$CONVEYOR_REPO\""
  mkdir -p "$XDG_CONFIG_HOME/conveyor" "$HOME" "$T/fd/pending" "$M/.conveyor" && echo '{}' > "$M/.conveyor/project.json" \
    || fail "the fixture was not made"
  git -C "$M" init -q && git -C "$M" remote add origin git@example.com:owner/shop.git || fail "the checkout's origin was not set"
  jq -n --arg m "$T/elsewhere/shop" '{records: [{repo: "shop", main: $m}]}' > "$XDG_CONFIG_HOME/conveyor/host.json" \
    || fail "the host file was not made"
  echo '{"blocked": []}' > "$T/health.shop"
  local f=$T/fd/pending/20261209T000000Z-1-a.wake
  printf '%s\n' "Conveyor: Alpha: Work: blocked: #7" "Alpha: Work: #7 is blocked since 2026-12-08T09:58:00Z: tests failed" > "$f" \
    || fail "the wake was not put"
  (. "$SRC/lib.sh" && pending_fresh) || fail "pending_fresh failed"
  [ ! -e "$f" ] || fail "the wake of 'Alpha: Work' queued before its origin's name shop was registered was kept after shop's health no longer holds #7 blocked: '$(cat "$f")'"
}

cases=(remotename)
# The cases CONVEYOR_SHELL_TEST_CASE names (comma-separated), as the runner selects them; all of them with none set.
SEL=${CONVEYOR_SHELL_TEST_CASE:-${cases[*]}}; SEL=${SEL//,/ }
for c in $SEL; do case " ${cases[*]} " in *" $c "*) ;; *) echo "unknown case $c" >&2; exit 2 ;; esac; done
read -ra cases <<<"$SEL"
for c in "${cases[@]}"; do (t_"$c" && : > "$B/$c.passed") > "$B/$c.out" 2>&1 & done
wait
. "$SRC/tests/casesreport-helper.sh"
casesreport "$B" '' "${cases[@]}" || exit 1
echo "ok [pending-alias]"

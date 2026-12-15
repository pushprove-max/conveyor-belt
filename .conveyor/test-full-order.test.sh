#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Only the runner shows whether dispatch uses the history in parallel and leaves serial order alone.
set -eu
here=$(cd "$(dirname "$0")" && pwd -P)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
git init -q
touch {a..h}.test.sh
git add -- *.test.sh
export XDG_CONFIG_HOME=$tmp CONVEYOR_SUITE_RECORD=$tmp/record CONVEYOR_TEST_SLOTS=$tmp/slots
unset CONVEYOR_TEST_LOG CONVEYOR_TEST_SHARES CONVEYOR_TEST_SLOTWAIT
# One slot makes completion order equal dispatch order without taking a real slot.
printf '%s\n' 'slot_pool() { SLOT_N=1 SLOT_DIR=$PWD; }' 'slot_take() { :; }' \
  'slot_mine() { :; }' 'slot_free() { :; }' > slots

# a drops the oldest 100 (median 3), b resists the newest spike (1), h averages the middle pair (6).
# c uses its second time (8), d and e tie at 4. Only ineligible samples name f, and g is new.
jq -cn '
  def run($times): {how:"full", wall:200, files:($times | with_entries(
    .key += ".test.sh" | .value = {result:"ok",sec:.value}))};
  run({a:100}), run({a:1}), run({a:2,h:2}), run({a:3,h:2,b:1}),
  run({a:40,h:10,b:1,c:1}), (run({a:50,h:10,b:99,c:8,d:4,e:4}) | .how="release" | .yieldSec=0),
  (run({f:1}) | .how="hand"), (run({f:1}) | .yieldSec=1), (run({f:1}) | .wall=null),
  (run({f:1}) | .files["f.test.sh"].result="fail"), run({f:"1"})
' > record

check() {
  local got
  CONVEYOR_SUITE_MODE=$1 bash "$here/test-full.sh" > out || { cat out; exit 1; }
  got=$(sed -n 's/^-- ok \(.\)\.test\.sh$/\1/p' out | paste -sd ' ' -)
  [ "$got" = "$2" ] || { echo "not ok - $1 expected $2, got $got"; exit 1; }
  echo "ok - $1 suite order"
}
check parallel 'f g c h d e a b'
check serial 'a b c d e f g h'

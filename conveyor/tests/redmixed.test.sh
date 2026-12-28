#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/pushtests.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/mainredproof.sh"

mixedbuild() {
  pushfix true
  echo 'grep -qx good lib/cart.js' > "$R/lib/second.test.js"
  printf '%s\n' 'grep -qx good lib/third || { echo "third broken"; exit 1; }' \
    'if [ -e "$STUB/vary" ] && ! grep -qx good lib/cart.js; then mkdir "$STUB/once"; fi' > "$R/lib/third.test.js"
  echo bad > "$R/lib/third"
  git -C "$R" add lib && batchlanding broken 3
  loop control rules push=on pushbatch=on pushbatchwhen=5 pushbatchtests=all >/dev/null || fail "batch rules"
  pushnow
  jq -e '.reds[0].cases | length == 3' "$ST/mainred.json" >/dev/null || fail "three failures: $(cat "$T/$CASE/push.out")"
  pickbatchfix
  echo good > "$R/lib/third"
  batchlanding other 4
  wt=$T/$CASE/cards/$c
  git -C "$R" worktree add -q --detach "$wt" HEAD || fail "fix worktree"
  echo "$1" > "$STUB/scenario"
  pushnow '
    c=$(jq -r ".reds[0].card" "$MAINRED")
    n=0 br="" from="" mode="" wt=$CONVEYOR_CARDS/$c sf="" waitsec=0 mainsec=0 go=end fixed=0
    issue=$(redissue "$c") && sprompt=$(issuepart "$issue") && rprompt=$sprompt || exit 1
    session() {
      if [ "${3:-build}" = build ]; then
        echo good > "$1/lib/cart.js"
        case $(cat "$STUB/scenario") in
          break) echo bad > "$1/lib/third" ;;
          vary) touch "$STUB/vary" ;;
        esac
      else echo "$2" > "$STUB/fixprompt"; fi
      echo "{}"
    }
    checked() { record "$1" "$2" "$6" ok "$7"; }
    block() { echo "$4" > "$STUB/block"; }
    cardbuild
    echo "$go" > "$STUB/route"'
}

# A passing file used to block the repair of the other two and hold the push.
t_redmixedpush() {
  local c wt tip
  mixedbuild repair
  [ -z "$(cat "$STUB/route")" ] && grep -Fq "passed on main at $tip without the change: \`lib/third.test.js\`" "$wt.unfixed" &&
    jq -e --arg sha "$tip" '.reds[0] | .repaired == [{case:"lib/third.test.js", sha:$sha}]
      and ([.cases[].file] | sort) == ["lib/cart.test.js","lib/second.test.js"]' "$ST/mainred.json" >/dev/null ||
    fail "mixed proof: $(cat "$T/$CASE/push.out" "$wt.unfixed" "$ST/mainred.json")"
  git -C "$wt" diff --cached | git -C "$R" apply || fail "apply proved patch"
  batchlanding "$c" 0
  pushnow "$STUBPUSH$PUSHTURN"
  [ "$(cat "$STUB/pushcalls")" = "$c 0" ] || fail "fix did not trigger push: $(cat "$T/$CASE/push.out")"
}

# Dropping a passing file from the patched run would land a regression.
t_redmixedbreak() {
  local c wt tip
  mixedbuild break
  grep -q 'third broken' "$STUB/fixprompt" && grep -q 'third.test.js.*still fails' "$STUB/block" &&
    [ "$(cat "$STUB/route")" = end ] || fail "regression missed: $(cat "$T/$CASE/push.out" "$wt.unfixed")"
}

# One lucky pass cannot clear a file that failed both push runs.
t_redmixedvary() {
  local c wt tip
  mixedbuild vary
  [ -d "$STUB/once" ] && grep -q 'passes with it: .*third.test.js' "$wt.unfixed" &&
    jq -e '.reds[0].cases | length == 3' "$ST/mainred.json" >/dev/null ||
    fail "split result dropped: $(cat "$T/$CASE/push.out" "$wt.unfixed")"
}

# A fresh report of a repaired flaky case must not be consumed by the earlier proof at landing.
t_redmixedlate() {
  local got
  redsetup one
  redworktree
  echo '{"entries":[{"case":"a.test: one","source":"earlier"}],"filed":[]}' > "$ST/flaky.json"
  tune '.test.fileCommand = "echo \"$CONVEYOR_TEST_FILE\" >> \"$STUB/runs\"; " + .test.fileCommand'
  got=$(eng '
    c=cfix n=0 wt=$CONVEYOR_CARDS/cfix notesctl="" extra="{}"
    echo c.test >> "$wt/ok.txt"
    bugproof "$c" "$wt" "$(redissue "$c")" || exit 1
    mainred later "a.test: one" a.test "$(git rev-parse HEAD)" || exit 1
    landfile() { :; }
    landfinish
    [ "$go" = landed ]' 2>&1) || fail "late report: $got"
  [ "$(grep -cxF a.test "$STUB/runs")" = 3 ] &&
    jq -e '.reds[0] | .card == "" and [.cases[].by] == ["later"]' "$ST/mainred.json" >/dev/null ||
    fail "missed confirmation or lost the new failure: $(cat "$STUB/runs" "$ST/mainred.json")"
}

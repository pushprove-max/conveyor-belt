#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# A post-landing failure can share a main-red entry with test cases.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/mainredreplaced.sh"

postentry() {
  jq -c '.reds[0] |= (.post = {base: .sha, checks: ["test.checkCommand"], output: "broken", landings: ""})' \
    "$ST/mainred.json" > "$STUB/red.new" && mv "$STUB/red.new" "$ST/mainred.json" || fail "could not add the check failure"
}

# Passing cases alone must not close a card before the build or waive its bug proof.
t_postbuild() {
  local out
  redsetup $'one\nc.test'
  postentry
  out=$(redbuild)
  [ -s "$STUB/sessions" ] && [ -z "$(st 'select(.step == "closed")')" ] ||
    fail "passing cases closed the fix before its build: $out"
}

# The ordinary bug proof must not return the cases-only "already done" result.
t_postproof() {
  local got
  redsetup $'one\nc.test'
  postentry
  got=$(redcheck changed)
  [[ $got == exit\ [01]* && $got != *"closes as already done"* ]] ||
    fail "passing cases replaced the bug proof for a post-landing fix: $got"
}

# A worker that records a failure just before redclosed takes the lock must keep the fix open.
t_postjoined() {
  local out
  replfix '[]' '[]' $'one\nc.test'
  tune '.test.checkCommand = "echo broken; exit 1"'
  # shellcheck disable=SC2016 # expanded in eng
  out=$(eng 'flock() {
      if [ "${FUNCNAME[1]}" = redclosed ]; then
        base=$(git rev-parse HEAD~1)
        postrun "$base" "$base" "$(git rev-parse HEAD)"
      fi
      command flock "$@"
    }
    nochange cfix 0 "$CONVEYOR_CARDS/cfix" brief' 2>&1)
  [[ $(st 'select(.step == "blocked") | .reason') == *"checks after landing joined"* ]] &&
    jq -e '.reds[0] | .card == "cfix" and (.post.output | contains("broken"))' "$ST/mainred.json" >/dev/null ||
    fail "the passing cases closed a fix that gained a failed check: $out"
}

# Newer cards cover both cases but neither owns the check. The fix must stay blocked.
t_postreplaced() {
  local out
  replfix '[{"sha":"new","cases":[{"case":"a.test: one","file":"a.test"},{"case":"c.test","file":"c.test"}],"card":"cnew"}]' \
    '[{"card":"cnew","step":"picked"}]'
  postentry
  out=$(eng 'nochange cfix 0 "$CONVEYOR_CARDS/cfix" brief; redstale' 2>&1)
  [ -n "$(st 'select(.card == "cfix" and .step == "blocked")')" ] && [ -z "$(st 'select(.step == "closed")')" ] ||
    fail "newer case fixes took over an outstanding check: $out"
}

# An owner question takes precedence over running the cases again.
t_postowner() {
  local out
  replfix '[]' '[]'
  postentry
  out=$(eng 'asks() { echo "Which choice?"; }; ownerwait cfix 0 "$CONVEYOR_CARDS/cfix" build' 2>&1)
  [[ $(st 'select(.step == "blocked") | .reason') == *"Which choice?"* ]] ||
    fail "the post-landing fix ignored the owner question: $out"
}

# No test cases are owed on a check-only card. A passing recheck must close it.
t_postclose() {
  local out
  replfix '[]' '[]'
  postentry
  tune '.test.checkCommand = "echo checked > $STUB/rechecked"'
  jq -c '.reds[0].cases = []' "$ST/mainred.json" > "$STUB/red.new" && mv "$STUB/red.new" "$ST/mainred.json" || fail "could not clear cases"
  out=$(eng 'nochange cfix 0 "$CONVEYOR_CARDS/cfix" brief' 2>&1)
  [ -s "$STUB/rechecked" ] && [[ $(st 'select(.step == "closed") | .reason') == *"checks after landing pass"* ]] ||
    fail "the fix did not close after a passing recheck: $out"
}

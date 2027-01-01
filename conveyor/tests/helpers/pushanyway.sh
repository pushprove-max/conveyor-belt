# SPDX-License-Identifier: Apache-2.0
# Case helpers of `conveyor.sh push-anyway` (pushanyway.test.sh, pushanywayaddr.test.sh, pushanywayforeman.test.sh). A
# file that uses one sources this file after helpers/engine.sh, serve.sh, fulltest.sh, landas.sh and pushtests.sh.

# c2's push failed on its one test file, lib/cart.test.js (pushfix). Sets base, l1 and l2, and drops the note of its runs.
pafailed() {
  pushfix true
  pahook 'exit 1'
  pushnow 'push c2 2'
  [ "$(st 'select(.step == "push") | "\(.result) \(.failedChecks)"')" = 'fail ["lib/cart.test.js"]' ] && [ "$(ftorigin)" = "$base" ] \
    || fail "the push before it did not fail on its test file: $(paout)"
  rm -f "$STUB/ran"
}

# Blocks until the push that a Push anyway started has ended: it holds this lock to its end.
paended() { flock -w "${WAIT_CEILING:-120}" "$ST/pushed.anyway" true || fail "the push of push-anyway did not end: $(cat "$ST/pushanyway.log" 2>&1)"; }
paout() { cat "$ST/pushanyway.log" "$T/$CASE"/*.out 2>/dev/null; }
# The files on record as skipped: "<commit> <by> <failed> / <not run>", a line a push.
paskips() { jq -r '"\(.sha) \(.by) \(.failed | join(",")) / \(.notRun | join(","))"' "$ST/pushed.skipped" 2>/dev/null; }
# The full suite is this script, in a file: a test file that the command itself names counts as its runner, not as a test.
pafull() { # <script> <jq filter of the pack>
  printf '%s\n' "$1" > "$STUB/full-cmd" && tune "$2"' | .test.full = ". \"$STUB/full-cmd\""' || fail "no suite"
}
# A command in the shell of `conveyor.sh push-anyway`: commands/full-test.sh's engine files, so a case can wrap one of its functions.
pashell() { # <commands>
  local code=$1
  # shellcheck disable=SC2034 # HERE is read by the lines run by the eval
  ( HERE=$SRC; export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards; set --
    eval "$(sed -n '/^\. "\$HERE\/lib\/portable.sh"/,/^# Checkout-independent commands/p; /^\. "\$HERE\/lib\/paths.sh"/,/^\. "\$HERE\/lib\/records.sh"/p' "$SRC/conveyor.sh")"
    eval "$(grep '^\. "\$HERE/lib/' "$SRC/commands/full-test.sh")"
    names || exit 1; eval "$code" )
}
# A terms file with the private name Zed, as the host file names it.
paterms() {
  mkdir -p "$XDG_CONFIG_HOME/conveyor" && echo 'case:Zed' > "$STUB/terms" && jq -n --arg t "$STUB/terms" '{terms: $t}' > "$XDG_CONFIG_HOME/conveyor/host.json" || fail "no terms file"
}
# A pre-push hook of these lines, each after the note of its run.
pahook() { # <line>...
  printf '%s\n' '#!/usr/bin/env bash' 'echo run >> "$STUB/hookruns"' "$@" > "$R/.git/hooks/pre-push" && chmod +x "$R/.git/hooks/pre-push" || fail "no hook"
}

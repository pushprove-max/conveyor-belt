# SPDX-License-Identifier: Apache-2.0
# Case helpers from stall.test.sh that other case files use too (sessionenv.test.sh): each file that uses one sources
# this file.

# Issue 1896: a fix (step fix) resumes the card's last Claude session while its prompt cache is warm, and starts fresh
# when that session is too old, too big, on another model or account, or not known. A build session runs alone
# (session1()), its last answer's context <ctx>, and writes <worktree>.claudelast; <change> (shell, with cl <jq filter>
# to edit that file, and resumed <shell> to put <shell> first in the stub's session when it is asked to resume) runs;
# then the fix session runs on <seat> (fix, a review fix, by default; testFix, a test fix), and exits <exit> (0 by
# default). Each session's claude arguments are in $STUB/sessions, one a line; the fix's fields in $T/$CASE/fix. The
# build's stream has two answers, the first of context 500000: a .claudelast that took its context from the first
# answer, not the last, fails each case.
warmfix() { # <ctx> <change> [<exit>] [<seat>]
  setup "[$(issue 7 2026-01-01)]"; mkdir -p "$T/$CASE/cards"
  jq -cn --argjson c "$1" '{type: "system", subtype: "init", session_id: "b1-2"},
    {type: "assistant", session_id: "b1-2", message: {usage: {input_tokens: 10, cache_read_input_tokens: 498990, cache_creation_input_tokens: 1000, output_tokens: 5}}},
    {type: "assistant", session_id: "b1-2", message: {usage: {input_tokens: 10, cache_read_input_tokens: ($c - 1010), cache_creation_input_tokens: 1000, output_tokens: 5}}},
    {type: "result", is_error: false, session_id: "b1-2", num_turns: 1, usage: {input_tokens: 10, cache_creation_input_tokens: 20, cache_read_input_tokens: 999, output_tokens: 5}}' > "$STUB/claude-usage"
  fx_in 'w=$CONVEYOR_CARDS/c7; git -C "$R" worktree add -q --detach "$w" && echo "{}" > "$w.settings" || exit 3
    cl() { jq -c "$1" "$w.claudelast" > "$w.cl.new" && mv "$w.cl.new" "$w.claudelast"; }
    resumed() { { printf "case \" \$* \" in *\" --resume \"*) %s ;; esac\n" "$1"; cat "$STUB/build"; } > "$STUB/build.new" && mv "$STUB/build.new" "$STUB/build"; }
    fixrun() { session1 "$@"; }
    session1 "$w" brief build > /dev/null || exit 4
    jq -e ".id == \"b1-2\" and .ctx == '"$1"' and .step == \"build\" and (.end | type) == \"number\"" "$w.claudelast" > /dev/null || { echo "claudelast: $(cat "$w.claudelast")"; exit 5; }
    '"$2"'
    fixrun "$w" "the fix brief" fix '"${4:-fix}"' > "$T/$CASE/fix" || exit 6'
  [ "$RC" = "${3:-0}" ] || fail "warmfix $1 '$2' (seat ${4:-fix}): the build or the fix exited $RC, not ${3:-0}: $(cat "$T/$CASE/run.out")"
}
# What the fix's claude call (line <n> of $STUB/sessions, 2 by default) was given: resumed, or fresh.
warmcall() { sed -n "${1:-2}p" "$STUB/sessions"; }
# Fails when the record check (jq/check.jq) refuses the fix's fields ($T/$CASE/fix) on a whole fix step line: a check
# that did not know resumedFix or resumeLost set each such line aside, and reading the fields alone does not show that.
# The fields go on the line with `*`, as the step writer puts them on (lib/records.sh).
warmrecok() {
  jq -c '{card: "c7", issue: 7, reason: "", result: "ok", sha: "", step: "fix", time: "2026-01-01T00:00:00Z", tokens: {claude: 0, codex: 0}} * .' \
    "$T/$CASE/fix" > "$T/$CASE/fixrec" || fail "the fix's fields are not one JSON object: $(cat "$T/$CASE/fix")"
  recok "$T/$CASE/fixrec" "the fix step"
}

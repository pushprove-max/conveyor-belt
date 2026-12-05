# SPDX-License-Identifier: Apache-2.0
# Case helpers from stall.test.sh that other case files use too (sessionenv.test.sh): each file that uses one sources
# this file.

# Issue 1896: a fix (step fix) resumes the card's last Claude session while its prompt cache is warm, and starts fresh
# when that session is too old, too big, on another model or account, or not known. A build session runs alone
# (session1()), its last answer's context <ctx>, and writes <worktree>.claudelast; <change> (shell, with cl <jq filter>
# to edit that file, and resumed <shell> to put <shell> first in the stub's session when it is asked to resume) runs;
# then the fix session runs on <seat> (fix, a review fix, by default; testFix, a test fix), and exits <exit> (0 by
# default). Each session's claude arguments are in $STUB/sessions, one a line; the fix's fields in $T/$CASE/fix. With
# WARMREC set (a case that calls warmrecok), the fix's fields then go to the card records through checked(), as
# cardland.sh and card.sh write a fix's step line: only then, as checked() stages the worktree's whole change, and the
# keep-warm ping checked() starts then ends there (warmoff), as card()'s return ends it, so none outlives the case. The
# build's stream has two answers, the first of context 500000: a .claudelast that took its context from the first
# answer, not the last, fails each case.
warmfix() { # <ctx> <change> [<exit>] [<seat>]
  setup "[$(issue 7 2026-01-01)]"; mkdir -p "$T/$CASE/cards"; buildstream "$1"
  fx_in 'w=$CONVEYOR_CARDS/c7; git -C "$R" worktree add -q --detach "$w" && echo "{}" > "$w.settings" || exit 3
    cl() { jq -c "$1" "$w.claudelast" > "$w.cl.new" && mv "$w.cl.new" "$w.claudelast"; }
    resumed() { { printf "case \" \$* \" in *\" --resume \"*) %s ;; esac\n" "$1"; cat "$STUB/build"; } > "$STUB/build.new" && mv "$STUB/build.new" "$STUB/build"; }
    fixrun() { session1 "$@"; }
    session1 "$w" brief build > /dev/null || exit 4
    jq -e ".id == \"b1-2\" and .ctx == '"$1"' and .step == \"build\" and (.end | type) == \"number\"" "$w.claudelast" > /dev/null || { echo "claudelast: $(cat "$w.claudelast")"; exit 5; }
    '"$2"'
    fixrun "$w" "the fix brief" fix '"${4:-fix}"' > "$T/$CASE/fix" || exit 6
    '"${WARMREC:+checked c7 7 \"\$w\" \"\$(issue 7 2026-01-01)\" \"the fix brief\" fix \"\$(cat \"\$T/\$CASE/fix\")\" || exit 7; warmoff}"
  [ "$RC" = "${3:-0}" ] || fail "warmfix $1 '$2' (seat ${4:-fix}): the build or the fix exited $RC, not ${3:-0}: $(cat "$T/$CASE/run.out")"
}
# The stream the shared claude stub gives each session ($STUB/claude-usage), as session b1-2: two answers, the first of
# context 500000 and the last of context <ctx>, then its result.
buildstream() { # <ctx>
  jq -cn --argjson c "$1" '{type: "system", subtype: "init", session_id: "b1-2"},
    {type: "assistant", session_id: "b1-2", message: {usage: {input_tokens: 10, cache_read_input_tokens: 498990, cache_creation_input_tokens: 1000, output_tokens: 5}}},
    {type: "assistant", session_id: "b1-2", message: {usage: {input_tokens: 10, cache_read_input_tokens: ($c - 1010), cache_creation_input_tokens: 1000, output_tokens: 5}}},
    {type: "result", is_error: false, session_id: "b1-2", num_turns: 1, usage: {input_tokens: 10, cache_creation_input_tokens: 20, cache_read_input_tokens: 999, output_tokens: 5}}' > "$STUB/claude-usage"
}
# What the fix's claude call (line <n> of $STUB/sessions, 2 by default) was given: resumed, or fresh.
warmcall() { sed -n "${1:-2}p" "$STUB/sessions"; }
# Fails when the fix step line that checked() wrote to the card records (WARMREC=1 warmfix, above) lacks the fix's resumedFix or resumeLost ($T/$CASE/fix), or the record check (pylib/schema.py) refuses
# it: a writer that dropped them, or a check that did not know them and set each such line aside, loses them.
warmrecok() {
  local want got
  want=$(jq -c '[.resumedFix, .resumeLost]' "$T/$CASE/fix") || fail "the fix's fields are not one JSON object: $(cat "$T/$CASE/fix")"
  jq -c 'select(.card == "c7" and .step == "fix")' "$ST/cards.jsonl" > "$T/$CASE/fixrec"
  [ "$(wc -l < "$T/$CASE/fixrec")" = 1 ] || fail "checked c7 7 <worktree> <issue 7> \"the fix brief\" fix <fields $(cat "$T/$CASE/fix")> did not write one fix line: $(cat "$T/$CASE/fixrec")"
  got=$(jq -c '[.resumedFix, .resumeLost]' "$T/$CASE/fixrec")
  [ "$got" = "$want" ] || fail "checked c7 7 <worktree> <issue 7> \"the fix brief\" fix <fields $(cat "$T/$CASE/fix")> wrote resumedFix, resumeLost $got, not $want: $(cat "$T/$CASE/fixrec")"
  recok "$T/$CASE/fixrec" "the fix step"
}

#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Engine cases: a build session that ends with exit 0, no reply and no change (session1(), lib/session.sh), resumed
# once by its session id, then blocked by nochange() (lib/followups.sh) when it ends so again; and one that ends so
# with 0 output tokens, retried as a model API failure (apitries()).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# The build stub's try: an answer of the model in session 0aa1-b2 (its try number in it), then a result of 9 turns
# more than its try number (10, then 11), whose reply is <reply>, after <shell> ran in the worktree. exit: the shared
# claude stub prints no result of its own. Its 100000 output tokens give each try a price.
emptybuild() { # <shell> <reply>
  # shellcheck disable=SC2016 # expanded by the stub's shell, in the worktree
  printf '%s\n' 'echo "{\"type\":\"assistant\",\"session_id\":\"0aa1-b2\",\"try\":$(wc -l < "$STUB/sessions")}"' "$1" \
    "jq -cn --arg r $(printf %q "$2")"' --argjson n "$((9 + $(wc -l < "$STUB/sessions")))" '\''{type: "result", is_error: false, result: $r, num_turns: $n, usage: {input_tokens: 1, cache_creation_input_tokens: 0, cache_read_input_tokens: 0, output_tokens: 100000}}'\''; exit 0' > "$STUB/build"
}

# Issue 2624. Bug it catches: a build session that ended after a few turns with exit 0, an empty result and no change
# was taken for one that ended well, and the card blocked with nothing to review. The engine resumes it once by its
# session id (claude --resume, told the resume brief first), its line has resumedEmpty true, and when the resumed try
# leaves a change the card has a change to review (emptychange() exit 1, as cardreview() reads it, lib/card.sh).
# Bug it catches too: the resumed try was given the card's whole dollars left again (--max-budget-usd 5), not less
# what the first try spent.
t_emptyresume() {
  local c1 c2
  setup "[$(issue 7 2026-01-01)]"; fx_wt : b.txt one
  emptybuild '[ "$(wc -l < "$STUB/sessions")" = 1 ] || echo two >> a.txt' ''
  # cardusd 5, which usdstop() (lib/records.sh) reads, on a claude that takes --max-budget-usd; the first try's 100000
  # output tokens on claude-opus-5-5 cost $2 (usdline(), helpers/records.sh), so the resumed try's cap is 3.
  seatset model claude-opus-5-5; loop control rules cardusd=5 issueusd=off >/dev/null || fail "the rules could not be set"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'export CONVEYOR_CLAUDEHEADLESS=0001; f=$(session "$FXWT" "Build the issue.") && printf "line=%s\n" "$f"; emptychange c7 7 "$FXWT" ""; echo "empty=$?"'
  c1=$(sed -n '1s/.* --max-budget-usd \([^ ]*\).*/\1/p' "$STUB/sessions"); c2=$(sed -n '2s/.* --max-budget-usd \([^ ]*\).*/\1/p' "$STUB/sessions")
  [ "$c1" = 5 ] && [ "$c2" = 3 ] \
    || fail "with \$5 left, the first try's cap ('$c1') is not 5 or the resumed try's ('$c2') is not 3, less the \$2 the first spent: $(cat "$STUB/sessions")"
  [ "$(wc -l < "$STUB/sessions")" = 2 ] && ! sed -n 1p "$STUB/sessions" | grep -q -- --resume && sed -n 2p "$STUB/sessions" | grep -q -- '--resume 0aa1-b2 ' \
    || fail "a build that ended with exit 0, no reply and no change was not resumed once by its session id: $(cat "$STUB/sessions") / $(cat "$T/$CASE/run.out")"
  grep -q '^Your session was cut off' "$STUB/brief" || fail "the resumed session was not told first that it was cut off (the resume brief): $(head -c 300 "$STUB/brief")"
  [ "$(sed -n 's/^line=//p' "$T/$CASE/run.out" | jq -c '[.resumedEmpty, .resumed]')" = '[true,null]' ] \
    || fail "the build's line does not have resumedEmpty true (and no resumed): $(cat "$T/$CASE/run.out")"
  grep -qx 'empty=1' "$T/$CASE/run.out" || fail "the resumed build's change is not a change to review: $(cat "$T/$CASE/run.out")"
}

# Issue 2624. Bug it catches: the resumed build that again ended with no reply and no change was resumed again, or the
# card blocked with the reason that the session ended well, which does not say it ended early twice. The second such
# end is not resumed; nochange() blocks with the reason that names the last try's turns (11, the first try's 10), and
# both tries' outputs are kept.
t_emptyblock() {
  setup "[$(issue 7 2026-01-01)]"; fx_wt : b.txt one
  emptybuild : ''
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'f=$(session "$FXWT" "Build the issue.") || exit 1; record c7 7 build ok "$f"; emptychange c7 7 "$FXWT" "" && nochange c7 7 "$FXWT" brief'
  [ "$(wc -l < "$STUB/sessions")" = 2 ] || fail "the build was not run exactly twice (resumed once, never a second time): $(cat "$STUB/sessions")"
  st 'select(.step == "blocked") | .reason' | head -n 1 | grep -qF 'The build session ended with exit 0 and no reply after 11 turns, twice (resumed once).' \
    || fail "the blocked reason does not say the build ended with no reply twice: $(st 'select(.step == "blocked") | .reason') / $(cat "$T/$CASE/run.out")"
  # The first try's output (outfirst()) is kept by the build line's record (outkeep(), lib/records.sh), the last try's by block().
  grep -qF '"try":1' "$ST/kept/c7/c7.build.out" 2>/dev/null && grep -qF '"try":2' "$ST/kept/c7/c7.out" 2>/dev/null \
    || fail "the blocked card did not keep the output of each try: $(ls "$ST/kept/c7" 2>&1)"
}

# Issue 2624. Bug it catches: a build that ended with a reply and no change (an ALREADY-DONE line, which nochange()
# reviews) was resumed as if it had ended with no reply. It runs once, and its line has no resumedEmpty.
t_emptyreplied() {
  setup "[$(issue 7 2026-01-01)]"; fx_wt : b.txt one
  emptybuild : 'ALREADY-DONE: a.txt on main holds it'
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'session "$FXWT" "Build the issue."'
  [ "$(wc -l < "$STUB/sessions")" = 1 ] && ! grep -q -- --resume "$STUB/sessions" \
    || fail "a build that ended with an ALREADY-DONE reply and no change was resumed: $(cat "$STUB/sessions")"
  [ "$(head -n 1 "$T/$CASE/run.out" | jq -r '.resumedEmpty')" = null ] || fail "the replied build's line has resumedEmpty: $(cat "$T/$CASE/run.out")"
}

# Issue 2624. Bug it catches: the model API refused the resumed try (a 429), and apitries() ran the step again in a
# new session1() call, which did not know the step had had its one empty-end resume: that try, again with no reply and
# no change, was resumed a second time. Tries: 1 ends empty, 2 (its resume) is refused, 3 (the API retry's resume)
# ends empty and is not resumed; the line keeps resumedEmpty.
t_emptyapi() {
  setup "[$(issue 7 2026-01-01)]"; fx_wt : b.txt one; tune '.tunables.apiPause = 0.02'
  # shellcheck disable=SC2016 # expanded by the stub's shell
  emptybuild '[ "$(wc -l < "$STUB/sessions")" != 2 ] || { echo "{\"type\":\"result\",\"is_error\":true,\"result\":\"API Error: 429 Too Many Requests\",\"usage\":{\"input_tokens\":3,\"output_tokens\":1}}"; exit 1; }' ''
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'f=$(session "$FXWT" "Build the issue.") && printf "line=%s\n" "$f"'
  [ "$(wc -l < "$STUB/sessions")" = 3 ] || fail "after its empty-end resume was refused by the API, the build was not run exactly 3 times (resumed for an empty end a second time): $(cat "$STUB/sessions") / $(cat "$T/$CASE/run.out")"
  [ "$(sed -n 's/^line=//p' "$T/$CASE/run.out" | jq -r '.resumedEmpty')" = true ] || fail "the build's line lost resumedEmpty after the API retry: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: a build that stalled after $1 of recorded usage, whose stall resume then spent $2 and ended with exit
# 0, no reply and no change, got an empty-end resume capped at 3 (--max-budget-usd 3): the cap left out the stalled
# try's dollars (x.spent, session1(), lib/session.sh), as watch() clears the stall marker for the next try. Tries: 1
# answers with 50000 output tokens ($1 on claude-opus-5-5) and stalls (a real stall: watch() must end it and clear its
# marker on the next try, which a stub of watch() cannot show); 2 (the stall's resume) costs $2 and ends empty; 3 (the
# empty-end resume) makes a change. Its cap is 5 less 1 less 2: 2.
t_emptystallusd() {
  local c2 c3
  setup "[$(issue 7 2026-01-01)]"; fx_wt : b.txt one; tune '.tunables.stuck = 2 | .tunables.reviewPause = 1'
  cat > "$STUB/build" <<'EOT'
n=$(wc -l < "$STUB/sessions")
[ "$n" != 1 ] || { echo '{"type":"assistant","session_id":"0aa1-b2","message":{"id":"m1","model":"claude-opus-5-5","usage":{"input_tokens":1,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":50000}}}'; exec sleep 60; } # sleep: a stalled try, ended by the engine
echo '{"type":"assistant","session_id":"0aa1-b2"}'; [ "$n" != 3 ] || echo two >> a.txt
jq -cn '{type: "result", is_error: false, result: "", num_turns: 10, usage: {input_tokens: 1, cache_creation_input_tokens: 0, cache_read_input_tokens: 0, output_tokens: 100000}}'; exit 0
EOT
  seatset model claude-opus-5-5; loop control rules cardusd=5 issueusd=off >/dev/null || fail "the rules could not be set"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'export CONVEYOR_CLAUDEHEADLESS=0001; f=$(session "$FXWT" "Build the issue.") && printf "line=%s\n" "$f"'
  c3=$(sed -n '3s/.* --max-budget-usd \([^ ]*\).*/\1/p' "$STUB/sessions")
  # Bug it catches too: the stall retry (try 2) got the card's whole $5 again, not 5 less the stalled try's 1.
  c2=$(sed -n '2s/.* --max-budget-usd \([^ ]*\).*/\1/p' "$STUB/sessions"); [ "$c2" = 4 ] || fail "the stall retry's cap ('$c2') is not 4 of the card's \$5 after the stalled try spent \$1: $(cat "$STUB/sessions")"
  [ "$(wc -l < "$STUB/sessions")" = 3 ] && [ "$c3" = 2 ] \
    || fail "after a stalled try spent \$1 and its resume \$2 with no reply, the empty-end resume's cap ('$c3') is not 2 of the card's \$5: $(cat "$STUB/sessions") / $(cat "$T/$CASE/run.out")"
}
# Bug it catches: a stalled try spent $1 and its stall retry was refused by the API (429, no usage), so the step's
# record was marked unread (BOTHTRIES); the caps priced it as an estimate and dropped it as $0. The API retry got
# --max-budget-usd 5, not 4, and the empty-end resume after that retry spent $2 got 3, not 2.
t_emptystallapiusd() {
  local c3 c4
  setup "[$(issue 7 2026-01-01)]"; fx_wt : b.txt one; tune '.tunables.stuck = 2 | .tunables.reviewPause = 1 | .tunables.apiPause = 0.02'
  cat > "$STUB/build" <<'EOT'
n=$(wc -l < "$STUB/sessions")
[ "$n" != 1 ] || { echo '{"type":"assistant","session_id":"0aa1-b2","message":{"id":"m1","model":"claude-opus-5-5","usage":{"input_tokens":1,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":50000}}}'; exec sleep 60; } # sleep: a stalled try, ended by the engine
[ "$n" != 2 ] || { echo '{"type":"result","is_error":true,"result":"API Error: 429 Too Many Requests"}'; exit 1; }
echo '{"type":"assistant","session_id":"0aa1-b2"}'; [ "$n" != 4 ] || echo two >> a.txt
jq -cn --arg r "$([ "$n" != 4 ] || echo Built.)" '{type: "result", is_error: false, result: $r, num_turns: 10, usage: {input_tokens: 1, cache_creation_input_tokens: 0, cache_read_input_tokens: 0, output_tokens: 100000}}'; exit 0
EOT
  seatset model claude-opus-5-5; loop control rules cardusd=5 issueusd=off >/dev/null || fail "the rules could not be set"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'export CONVEYOR_CLAUDEHEADLESS=0001; f=$(session "$FXWT" "Build the issue.") && printf "line=%s\n" "$f"'
  c3=$(sed -n '3s/.* --max-budget-usd \([^ ]*\).*/\1/p' "$STUB/sessions"); c4=$(sed -n '4s/.* --max-budget-usd \([^ ]*\).*/\1/p' "$STUB/sessions")
  [ "$(wc -l < "$STUB/sessions")" = 4 ] && [ "$c3" = 4 ] && [ "$c4" = 2 ] \
    || fail "a stalled try spent \$1, its retry was refused with no usage: the API retry's cap ('$c3') is not 4 or, after it spent \$2 with no reply, the empty-end resume's ('$c4') is not 2: $(cat "$STUB/sessions") / $(cat "$T/$CASE/run.out")"
}
# Bug it catches: a try on claude-sonnet-5-5 spent $1 (100k output at $10/M) and was refused (429); staff changed the
# builder model, and the next try on claude-opus-5-5 spent $2 (100k at $20/M) and was refused too. APIFOLD keeps the
# first try in alsoUsed, which the pricer reads only with unread set, and the caps' floor (stepswork floor, apitries(),
# session1()) deleted unread: the tries counted $2, not $3, so the next try's cap was $3 of $5, not $2.
t_emptyfloormodels() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'p="{\"step\":\"build\",\"model\":\"claude-sonnet-5-5\",\"sec\":1,\"usage\":{\"input\":0,\"write\":0,\"write1h\":0,\"read\":0,\"output\":100000}}"
    f=$(jq -c --argjson p "$p" "$APIFOLD" <<<"${p/sonnet/opus}") && printf "fold=%s\n" "$(jq -c "[(.unread | type), (.alsoUsed | length)]" <<<"$f")" \
    && printf "floor=%s\n" "$(jq -cn --argjson f "$f" "[\$f]" | stepswork floor | jq -c "[.usd == 3, .state]")"'
  grep -qx 'fold=\["string",1\]' "$T/$CASE/run.out" || fail "the fold of a sonnet try into an opus one is not unread with the sonnet try in alsoUsed: $(cat "$T/$CASE/run.out")"
  grep -qx 'floor=\[true,"known"\]' "$T/$CASE/run.out" || fail "the floor of a \$1 sonnet try folded into a \$2 opus one is not \$3, known: $(cat "$T/$CASE/run.out")"
}

# The build stub's try that ran no model turn: a session id, then a result with no reply and 0 output tokens, exit 0
# at once. Tries up to <empty> end so; a later one makes a change and replies, with output tokens.
nooutbuild() { # <empty tries>
  # shellcheck disable=SC2016 # expanded by the stub's shell, in the worktree
  printf '%s\n' 'echo "{\"type\":\"assistant\",\"session_id\":\"0aa1-b2\"}"; n=$(wc -l < "$STUB/sessions")' \
    "if [ \"\$n\" -le $1 ]; then jq -cn '{type: \"result\", is_error: false, result: \"\", num_turns: 1, usage: {input_tokens: 0, cache_creation_input_tokens: 0, cache_read_input_tokens: 0, output_tokens: 0}}'; exit 0; fi" \
    'echo two >> a.txt; jq -cn '\''{type: "result", is_error: false, result: "Built.", num_turns: 5, usage: {input_tokens: 1, cache_creation_input_tokens: 0, cache_read_input_tokens: 0, output_tokens: 100}}'\''; exit 0' > "$STUB/build"
}

# Issue 2701. Bug it catches: a build try that ended with exit 0 at once, 0 output tokens, no reply and no change (no
# model turn ran) was taken for a session that chose to do nothing: resumed once as an empty end (resumedEmpty), or
# dropped and blocked. It is retried as a model API failure (apitries(): its wait says why), and the retry builds.
# The build starts on a staged change (a kept patch, as cardbuild() gives a card that resumes a blocked one). Bug it
# catches too: that change, still there after the empty try, was read as the try's own, so the try was not retried.
t_emptynoout() {
  setup "[$(issue 7 2026-01-01)]"; fx_wt 'echo kept > k.txt' b.txt one; tune '.tunables.apiPause = 0.02'; nooutbuild 1
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'sleep() { [ "${FUNCNAME[1]}" != apitries ] || cat "$FXWT.live" >> "$STUB/waits"; command sleep "$@"; }; f=$(session "$FXWT" "Build the issue.") && printf "line=%s\n" "$f"; echo "rc=$?"' # sleep: the engine's own wait, passed on unchanged, after its live record is kept
  [ "$(wc -l < "$STUB/sessions")" = 2 ] && grep -qx rc=0 "$T/$CASE/run.out" && grep -qx two "$FXWT/a.txt" \
    || fail "a build that returned no output was not run again to build its change: $(cat "$STUB/sessions") / $(cat "$T/$CASE/run.out")"
  jq -e '.step == "build" and (.action | startswith("waiting: the model call returned no output (claude, exit 0, 0 output tokens, no reply); trying again at "))' "$STUB/waits" >/dev/null 2>&1 \
    || fail "the build that returned no output was not retried as a model API failure (apitries()'s wait): $(cat "$STUB/waits" 2>&1)"
  [ "$(sed -n 's/^line=//p' "$T/$CASE/run.out" | jq -r '.resumedEmpty')" = null ] && ! grep -q 'no reply and no change: resumed once' "$T/$CASE/run.out" \
    || fail "the build that returned no output was resumed as an empty session: $(cat "$T/$CASE/run.out")"
}

# Issue 2701. Bug it catches: a build that returned no output at each try blocked with the reason that the session
# ended well but left no reply, which hides that no model turn ran. After apitries()'s 5 tries the card blocks with
# the reason that the model call returned no output, with the CLI and its exit, in the class api error.
t_emptynooutblock() {
  setup "[$(issue 7 2026-01-01)]"; fx_wt : b.txt one; tune '.tunables.apiPause = 0.02'; nooutbuild 99
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 't=$(session "$FXWT" "Build the issue.") && exit 1; BLOCKCLASS=$(failclass "$t") block c7 7 "$FXWT" "build: $t"'
  [ "$(wc -l < "$STUB/sessions")" = 5 ] || fail "a build that returned no output at each try was not run 5 times (apitries()): $(cat "$STUB/sessions")"
  st 'select(.step == "blocked") | [.class, .reason] | join(" / ")' | head -n 1 \
    | grep -qF 'api error / build: the model call returned no output (claude, exit 0, 0 output tokens, no reply) at each of 5 tries' \
    || fail "the blocked reason does not say the model call returned no output, with the CLI and its exit: $(st 'select(.step == "blocked")') / $(cat "$T/$CASE/run.out")"
}

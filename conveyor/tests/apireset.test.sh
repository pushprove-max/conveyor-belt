#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: a usage limit's wait (apimark(), apiuntil(), apihold(), apitries(), lib/session.sh): its reset as cards
# on the engine before APIRESET mark and read it in APIERR's second line, during an upgrade, and a warm-only fix round
# whose session goes cold in that wait.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

. "$(dirname "${BASH_SOURCE[0]}")/helpers/codex.sh"

# A Codex status error before thread.started used to send the next fix try to a fresh thread.
t_fixapicodex() {
  mkdir -p "$T/$CASE/stub" || fail "could not prepare the Codex stub directory"
  G=$T/$CASE/stub sandboxstubs
  cxwarm 'API_PAUSE=0
    fixrun() { session "$@"; }
    echo "echo last status: 503; rm -f \"\$STUB/cx-resume\"; exit 1" > "$STUB/cx-resume"'
  [ "$(grep -c ' resume th-1 ' "$STUB/cx-calls")" = 2 ] && jq -e '.resumedFix and (.resumeLost == null)' "$T/$CASE/fix" >/dev/null ||
    fail "Codex lost the resumed fix on a 503: $(cat "$STUB/cx-calls" "$T/$CASE/fix")"
}

# Bug it catches: the engine before APIRESET keeps a usage limit's reset as APIERR's second line. A reset a card on it
# marked there did not hold a retry on this engine, which read APIRESET alone; and a reset this engine marked was not
# in APIERR's second line, which that engine's retry reads (jq's $u[1] of APIERR). The old write here is that engine's
# two numbers: the queue's short mark already passed, the reset two days ahead. sleep: ends the retry's wait at once,
# saying how long it was to be.
t_apiresetmain() {
  local r
  setup '[]'; r=$(($(date +%s) + 2 * 86400))
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'printf "%s\n" "$(($(date +%s) - 1))" '"$r"' > "$APIERR" || exit 3
    (sleep() { echo "retry waits $1"; exit 0; }; apihold "$T/$CASE/wt" fix "" 1; echo "retry not held")
    rm -f "$APIERR" "$APIRESET"; apimark '"$r"'; echo "second line $(jq -s ".[1]" "$APIERR")"'
  jq -Rne 'any(inputs | capture("^retry waits (?<s>[0-9.]+)$").s | tonumber; . > 86400)' "$T/$CASE/run.out" > /dev/null 2>&1 \
    || fail "a reset two days ahead in APIERR's second line, as the engine before APIRESET marks it, did not hold a retry: $(cat "$T/$CASE/run.out")"
  grep -qx "second line $r" "$T/$CASE/run.out" \
    || fail "a reset marked here is not APIERR's second line, which the engine before APIRESET reads: $(cat "$T/$CASE/run.out")"
}
# Bug it catches: a fix round of a review's P2 findings that runs only while the build session is warm (.p2warm,
# session1()) hit the usage limit, and the session went cold in apitries()'s wait (fixresume() names none after it):
# session1() ran no session and marked .p2cold, but apitries() read the first try's refusal again, still in the output,
# and waited to its fifth try. The round ends at the second try, after one wait. fixresume(): names the warm session
# s-warm until the wait; sleep: that wait, the backoff, recorded and ended at once.
t_apiresetp2cold() {
  setup '[]'; tune '.tunables.apiPause = 0.02'; fx_wt : b.txt one; echo '{}' > "$FXWT.settings"
  jq -cn --arg r "You've hit your weekly limit" '{type: "result", subtype: "success", is_error: true, num_turns: 23, result: $r}' > "$STUB/limit.json"
  # stub: a resumed session hits the usage limit, as Claude Code ends one; any other ends well
  echo 'case " $* " in *" --resume "*) cat "$STUB/limit.json"; exit 1 ;; esac' > "$STUB/build"
  # shellcheck disable=SC2016 # expanded in the engine shell
  local clock='sleep() { [ "${FUNCNAME[1]}" = apirun ] || { command sleep "$@"; return; }; echo wait >> "$T/$CASE/waits"; rm -f "$FXWT.warm"; }; ' # sleep: the backoff of apirun() waits no time; any other wait is the engine's own, passed on
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in "$clock"': > "$FXWT.p2warm"; : > "$FXWT.warm"; fixresume() { [ ! -e "$FXWT.warm" ] || echo s-warm; }
    session "$FXWT" "Fix the findings." fix fix > "$T/$CASE/fix"; echo "rc=$?"; [ ! -e "$FXWT.p2cold" ] || echo p2cold'
  [ "$(wc -l < "$STUB/sessions")" = 1 ] && [ "$(wc -l < "$T/$CASE/waits")" = 1 ] && grep -qx p2cold "$T/$CASE/run.out" \
    || fail "a warm P2 round that went cold in the usage limit's wait did not end at its next try: $(cat "$STUB/sessions" "$T/$CASE/waits" "$T/$CASE/run.out" "$T/$CASE/fix" 2>&1)"
}

# Self-heals entry h1e36d4f2f959. Bug it catches: apimark() wrote APIRESET only when its own <reset> was nonzero, so an
# ordinary 429 (apimark 0) preserved a #3108 card's reset in APIERR's second line without copying it to APIRESET; a
# later pre-#3108 single-number write to APIERR then erased the only copy of the weekly reset.
t_apiresetcopy() {
  local r
  setup '[]'; r=$(($(date +%s) + 2 * 86400))
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'printf "%s\n%s\n" "$(($(date +%s) - 1))" '"$r"' > "$APIERR" && rm -f "$APIRESET" || exit 3
    apimark 0 || exit 4
    printf "%s\n" "$(($(date +%s) - 1))" > "$APIERR.old" && mv -f "$APIERR.old" "$APIERR" || exit 5
    apiuntil 1 || echo gone'
  [ "$RC" = 0 ] && [ "$(tail -n 1 "$T/$CASE/run.out")" = "$r" ] \
    || fail "an ordinary 429 did not copy APIERR's reset to APIRESET before an old single-number write overwrote APIERR (exit $RC): $(cat "$T/$CASE/run.out")"
}

#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: a failed group call of a `heals check` (healscheckstep(), lib/healscheck.sh) gets one more try, a
# reason with the call's own words, and its output kept in healscheck-failed/ of the state folder.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# The list h-1, h-2, h-3 and the stand-in claude's session ($STUB/build): each call (one entry a group) answers OPEN,
# but the call of h-2, for its first $STUB/failn tries, prints $STUB/failout (a JSON line, or nothing) and
# $STUB/failerr on stderr and exits 1; at its try n, $STUB/failout.n and $STUB/failerr.n in their place when they are
# there. Each call adds a line to $STUB/tries-<id>.
hcr_setup() {
  local i
  setup '[]'
  : > "$ST/selfheals.jsonl"
  for i in 1 2 3; do
    jq -cn --arg i "h-$i" '{id: $i, card: "c1-7", issue: 7, repo: "r", area: "area:engine", finding: ("F " + $i), why: "w",
      effect: "self-heals", from: "review", time: "2026-11-30T00:00:00Z", batched: null}' >> "$ST/selfheals.jsonl"
  done
  # shellcheck disable=SC2016 # run by the stand-in claude
  printf '%s\n' 'id=$(grep -oE "^h-[0-9]+" "$STUB/brief" | sed -n 1p); echo x >> "$STUB/tries-$id"
u="{\"input_tokens\":100000,\"cache_creation_input_tokens\":0,\"cache_read_input_tokens\":0,\"output_tokens\":1000}"
if [ "$id" = h-2 ] && [ "$(wc -l < "$STUB/tries-$id")" -le "$(cat "$STUB/failn" 2>/dev/null || echo 0)" ]; then
  n=$(wc -l < "$STUB/tries-$id"); o=$STUB/failout; e=$STUB/failerr; [ ! -e "$o.$n" ] || o=$o.$n; [ ! -e "$e.$n" ] || e=$e.$n
  cat "$o" 2>/dev/null; cat "$e" >&2 2>/dev/null; exit 1; fi
jq -cn --arg r "$id OPEN: main still has it at a.sh:1" --argjson u "$u" "{type: \"result\", is_error: false, subtype: \"success\", result: \$r, usage: \$u}"; exit 0' > "$STUB/build"
}
# One check, run to its end with umask 022: groups of one entry, the second try at once; <commands> run before it.
hcr_check() { # [<commands>]
  rm -f "$STUB"/tries-*
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in '. "$HERE/lib/healscheck.sh" || exit 9 # as commands/heals.sh sources it
    HEALSCHECKGROUP=1 HEALSCHECKAGAIN=0; umask 022; '"${1:-}"'
    healscheckstart && exec {HCLOCK}>&- && flock "$HEALSCHECKLOCK" true'
}
hcr_fail() { # <the failed try's JSON output> [<the file it goes to>]
  jq -cn --arg r "$1" '{type: "result", is_error: true, subtype: "error_during_execution", result: $r,
    usage: {input_tokens: 100000, cache_creation_input_tokens: 0, cache_read_input_tokens: 0, output_tokens: 1000}}' > "${2:-$STUB/failout}"
}

# Bug it catches: one call of 79 that failed once (a short API error) ended the whole check, Failed.
t_healscheckretryonce() {
  local u3 u4
  hcr_setup
  hcr_check
  u3=$(jq -r .models.first.usd "$ST/healscheck.json")
  echo 1 > "$STUB/failn"; hcr_fail 'API Error: Connection error.'; echo 'some error' > "$STUB/failerr"
  hcr_check
  [ "$RC" = 0 ] && [ "$(jq -r .state "$ST/healscheck.json")" = "done" ] && [ "$(jq -c '.steps[0] | [.done, .of]' "$ST/healscheck.json")" = '[3,3]' ] \
    || fail "group 2, failed once, did not get its second try, or the check did not end done with all 3 entries: $(cat "$T/$CASE/run.out" "$ST/healscheck.json" 2>&1)"
  [ "$(wc -l < "$STUB/tries-h-2")" = 2 ] || fail "group 2 was not called 2 times: $(wc -l < "$STUB/tries-h-2")"
  # The record names the readers by their step, first and second, not by a model (the Board reads these names).
  [ "$(jq -c '[[.steps[].name], (.models | keys)]' "$ST/healscheck.json")" = '[["first","second","files"],["first","second"]]' ] \
    || fail "the check's record does not name its steps first and second: $(cat "$ST/healscheck.json")"
  u4=$(jq -r .models.first.usd "$ST/healscheck.json")
  jq -en --argjson a "$u3" --argjson b "$u4" '$a > 0 and ($b - $a * 4 / 3 | fabs) < 0.00001' > /dev/null \
    || fail "the cost does not have both tries of group 2: 3 calls cost $u3, the check with 4 cost $u4"
  [ ! -e "$ST/healscheck-failed" ] && [ "$(jq -r '.failedAt // "none"' "$ST/healscheck.json")" = none ] \
    || fail "a check that passed kept a failed call's output"
}

# Bug it catches: the reason quoted the empty error output, and the failed call's output went with the work folder.
t_healscheckretrytwice() {
  local why f o modes='' k=sk-ant-hcr0secret0token0abcdefghijklmnop kept=$T/$CASE/kept
  hcr_setup
  echo 2 > "$STUB/failn"; hcr_fail 'API Error: Connection error, first' "$STUB/failout.1"; echo 'err one' > "$STUB/failerr.1"
  hcr_fail "API Error: 500 second {\"headers\":{\"Authorization\":\"Bearer $k\"}}" "$STUB/failout.2"; printf 'err two\n' > "$STUB/failerr.2"
  hcr_check
  why=$(jq -r .reason "$ST/healscheck.json")
  [ "$(jq -r .state "$ST/healscheck.json")" = failed ] && [[ $why == "the first reader's call of group 2 of 3 failed 2 times; the last ended with exit 1: API Error: 500 second "* ]] \
    || fail "a group that failed 2 times did not fail the check with its second try's result text: $(cat "$ST/healscheck.json")"
  # The reason is shown on the Board: a credential in the call's output is left out of it.
  [[ $why != *"$k"* && $why == *'[left out]'* ]] || fail "the reason shows the credential of the call's output: $why"
  [ "$(jq -r .failedAt "$ST/healscheck.json")" = "$ST/healscheck-failed" ] && grep -q '^h-2 ' "$ST/healscheck-failed/ask" \
    && cmp -s "$STUB/failout.2" "$ST/healscheck-failed/out" && cmp -s "$STUB/failerr.2" "$ST/healscheck-failed/err" \
    || fail "healscheck-failed/ does not hold the ask, out and err of group 2's second try: $(ls -l "$ST/healscheck-failed" 2>&1; cat "$ST/healscheck.json")"
  # Kept as private as the work folder was, under umask 022.
  for f in '' /ask /out /err; do o=$(p_owner "$ST/healscheck-failed$f"); modes+="${o##* } "; done
  [ "$modes" = '700 600 600 600 ' ] \
    || fail "healscheck-failed/ can be read by other users: $(ls -la "$ST/healscheck-failed")"
  # A check that passes leaves it as it is, byte for byte.
  cp -a "$ST/healscheck-failed" "$kept" || fail "no copy of healscheck-failed/"
  echo 0 > "$STUB/failn"
  hcr_check
  [ "$(jq -r .state "$ST/healscheck.json")" = "done" ] && diff -r "$kept" "$ST/healscheck-failed" > /dev/null \
    || fail "a check that passed changed healscheck-failed/: $(cat "$ST/healscheck.json")"
  # A later failed check writes over it.
  rm -f "$STUB"/failout.* "$STUB"/failerr.*
  echo 2 > "$STUB/failn"; hcr_fail 'API Error: 500 third'; echo 'err three' > "$STUB/failerr"
  hcr_check
  [ "$(jq -r .result "$ST/healscheck-failed/out")" = 'API Error: 500 third' ] && [ "$(cat "$ST/healscheck-failed/err")" = 'err three' ] \
    || fail "a second failed check did not write over healscheck-failed/: $(cat "$ST/healscheck-failed/out" "$ST/healscheck-failed/err" 2>&1)"
}

# Bug it catches: a failed call's files that could not be kept (a full disk) left a part of them and no word of it.
t_healscheckretrynokeep() {
  hcr_setup
  echo 2 > "$STUB/failn"; hcr_fail 'API Error: 500 down'; echo 'err' > "$STUB/failerr"
  # The copy of err fails (a full disk) after ask and out are copied.
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  hcr_check 'cp() { case $2 in */healscheck-failed/err) return 1;; esac; command cp "$@"; };'
  [ "$(jq -r .state "$ST/healscheck.json")" = failed ] && [ "$(jq -r '.failedAt // "none"' "$ST/healscheck.json")" = none ] \
    && [[ $(jq -r .reason "$ST/healscheck.json") == *"API Error: 500 down; its output could not be kept in $ST/healscheck-failed" ]] \
    || fail "a failed call's output that could not be kept is not said so: $(cat "$ST/healscheck.json")"
  [ ! -e "$ST/healscheck-failed" ] || fail "a part of a failed call's output was left: $(ls -la "$ST/healscheck-failed")"
}

t_healscheckretrysilent() {
  hcr_setup
  echo 2 > "$STUB/failn"; : > "$STUB/failout"; : > "$STUB/failerr"
  hcr_check
  [ "$(jq -r .reason "$ST/healscheck.json")" = "the first reader's call of group 2 of 3 failed 2 times; the last ended with exit 1: it printed nothing" ] \
    || fail "a call that printed nothing is not said so: $(cat "$ST/healscheck.json")"
}

t_healscheckretrylimit() {
  hcr_setup
  echo 2 > "$STUB/failn"; hcr_fail 'API Error: 429 {"type":"error","error":{"type":"rate_limit_error","message":"usage limit"}}'; : > "$STUB/failerr"
  hcr_check
  [ "$(wc -l < "$STUB/tries-h-2")" = 1 ] || fail "a first try that said a usage limit was tried again"
  [ "$(jq -r .state "$ST/healscheck.json")" = failed ] && [[ $(jq -r .reason "$ST/healscheck.json") == "the first reader's call of group 2 of 3 ended with exit 1 and no answer: API Error: 429 "* ]] \
    || fail "a usage limit did not fail the check as before: $(cat "$ST/healscheck.json")"
}

#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: a failed group call of a `heals check` (healscheckstep(), lib/healscheck.sh) gets one more try, a
# reason with the call's own words, and its output kept in healscheck-failed/ of the state folder; and the check's
# steps run on the CLI and model `control heals` sets (healsmodel(), healsrun()), read-only.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# The list h-1, h-2, h-3 and the stand-in claude's session ($STUB/build): each call (one entry a group) answers OPEN,
# but the call of h-2, for its first $STUB/failn tries, prints $STUB/failout (a JSON line, or nothing) and
# $STUB/failerr on stderr and exits 1; at its try n, $STUB/failout.n and $STUB/failerr.n in their place when they are
# there. Each call adds a line to $STUB/tries-<id>. With $STUB/clverdict, each answers that verdict in place of OPEN.
hcr_setup() {
  local i
  setup '[]'
  : > "$ST/selfheals.jsonl"
  for i in 1 2 3; do
    jq -cn --arg i "h-$i" '{id: $i, card: "c1-7", issue: 7, repo: "r", area: "area:engine", finding: ("F " + $i), why: "w",
      effect: "self-heals", from: "review", time: "2026-11-30T00:00:00Z", batched: null}' >> "$ST/selfheals.jsonl"
  done
  # shellcheck disable=SC2016 # run by the stand-in claude
  { hcr_write claude; printf '%s\n' 'id=$(grep -oE "^h-[0-9]+" "$STUB/brief" | sed -n 1p); echo x >> "$STUB/tries-$id"
u="{\"input_tokens\":100000,\"cache_creation_input_tokens\":0,\"cache_read_input_tokens\":0,\"output_tokens\":1000}"
if [ "$id" = h-2 ] && [ "$(wc -l < "$STUB/tries-$id")" -le "$(cat "$STUB/failn" 2>/dev/null || echo 0)" ]; then
  n=$(wc -l < "$STUB/tries-$id"); o=$STUB/failout; e=$STUB/failerr; [ ! -e "$o.$n" ] || o=$o.$n; [ ! -e "$e.$n" ] || e=$e.$n
  cat "$o" 2>/dev/null; cat "$e" >&2 2>/dev/null; exit 1; fi
jq -cn --arg r "$id $(cat "$STUB/clverdict" 2>/dev/null || echo OPEN): main still has it at a.sh:1" --argjson u "$u" "{type: \"result\", is_error: false, subtype: \"success\", result: \$r, usage: \$u}"; exit 0'; } > "$STUB/build"
}
# The stand-in's try of a write in its working folder (the copy of main), when $STUB/trywrite is there: a line
# "changed <folder>" or "unchanged <folder>" added to $STUB/write-<cli>.
hcr_write() { # <cli>
  # shellcheck disable=SC2016 # run by the stand-in
  printf '%s\n' '[ ! -e "$STUB/trywrite" ] || { f=$(find . -type f -print -quit); if { echo x >> "$f" || : > hcr-new; } 2>/dev/null; then echo "changed $PWD"; else echo "unchanged $PWD"; fi >> "$STUB/write-'"$1"'"; }'
}
# The OpenCode model opencode:prov/mod-1 allowed, its stand-in answering OPEN for each entry, and a stand-in codex:
# each call adds its arguments to $STUB/codex-args and a line to $STUB/cxtries-<id>, and answers for the one entry it
# is asked about, h-1 OPEN and the rest FIXED. With $STUB/cxfail, its first call of h-2 fails with a usage limit, in
# the words a Claude call's errors say it (healschecklimit() reads them as one). With $STUB/cxcut, its first call of h-2
# is cut off before its turn completed (exit 124), after the session file Codex keeps under $CODEX_HOME had a running
# total of 100000 input and 1000 output tokens; with "nofile" in $STUB/cxcut, with no such file. With $STUB/occut, the
# first OpenCode call of h-2 adds a line to $STUB/octries-h-2 and is cut off (exit 124) after one whole step and the
# start of a second, which never finishes.
hcr_clis() {
  local s
  # no-op: opencode models come from catalogue
  printf 'h-%s OPEN: main still has it at a.sh:1\n' 1 2 3 > "$STUB/opencode-answer"
  # shellcheck disable=SC2016 # run by the stand-in codex
  s=$(printf '%s\n' '#!/usr/bin/env bash' '[ "${1:-}" != --version ] || { echo "codex-cli 0.130.0"; exit 0; }' '[ "${1:-}" = exec ] && [ "${2:-}" != --help ] || exit 1' \
    'printf "%s\n" "$*" >> "$STUB/codex-args"; id=$(grep -oE "^h-[0-9]+" | sed -n 1p); echo x >> "$STUB/cxtries-$id"'
    hcr_write codex
    printf '%s\n' 'out=; while [ $# -gt 0 ]; do [ "$1" = -o ] && out=$2; shift; done' \
      'if [ -e "$STUB/cxfail" ] && [ "$id" = h-2 ] && [ "$(wc -l < "$STUB/cxtries-$id")" = 1 ]; then echo "API Error: 429 {\"type\":\"error\",\"error\":{\"type\":\"rate_limit_error\",\"message\":\"usage limit\"}}" >&2; exit 1; fi' \
      'if [ -e "$STUB/cxcut" ] && [ "$id" = h-2 ] && [ "$(wc -l < "$STUB/cxtries-$id")" = 1 ]; then echo "{\"type\":\"thread.started\",\"thread_id\":\"th-cut\"}"' \
      '  mkdir -p "$CODEX_HOME/sessions/2026" || exit 1' \
      '  [ "$(cat "$STUB/cxcut")" = nofile ] || echo "{\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"info\":{\"total_token_usage\":{\"input_tokens\":100000,\"cached_input_tokens\":0,\"output_tokens\":1000}}}}" > "$CODEX_HOME/sessions/2026/rollout-2026-01-01T00-00-00-th-cut.jsonl"' \
      '  exit 124; fi' \
      'v=FIXED; [ "$id" != h-1 ] || v=OPEN; echo "$id $v: main shows it at a.sh:1" > "$out"' \
      'echo "{\"type\":\"turn.completed\",\"usage\":{\"input_tokens\":100000,\"cached_input_tokens\":0,\"output_tokens\":1000}}"')
  # stub: a codex whose answer names the entry of its call (the shared one answers the same text to every call)
  printf '%s\n' "$s" > "$STUB/codex" && chmod +x "$STUB/codex" || fail "no stand-in codex"
  # shellcheck disable=SC2016 # run by the stand-in opencode
  s=$(printf '%s\n' '#!/usr/bin/env bash' 'in=$(cat); [[ $in != *"open finding of the self-heals list"* ]] || {'; hcr_write opencode
    printf '%s\n' '}' 'if [ -e "$STUB/occut" ]; then id=$(grep -oE "^h-[0-9]+" <<<"$in" | sed -n 1p); echo x >> "$STUB/octries-$id"' \
      '  if [ "$id" = h-2 ] && [ "$(wc -l < "$STUB/octries-$id")" = 1 ]; then echo "{\"type\":\"step_start\",\"part\":{}}"' \
      '    echo "{\"type\":\"step_finish\",\"part\":{\"cost\":0.01,\"tokens\":{\"input\":100,\"output\":20,\"reasoning\":0,\"cache\":{\"read\":0,\"write\":0}}}}"' \
      '    echo "{\"type\":\"step_start\",\"part\":{}}"; exit 124; fi; fi' 'case " $* " in *"#medium "*) echo "{\"type\":\"error\",\"error\":{\"message\":\"Variant unavailable for prov/mod-1: medium\"}}"; exit 1 ;;' \
      '  *" -m prov/no-such "*) echo "{\"type\":\"error\",\"error\":{\"message\":\"Invalid model reference: prov/no-such\"}}"; exit 1 ;; esac' \
      "exec \"$SRC/tests/stubs/opencode\" \"\$@\""' <<<"$in"')
  # The model has no variant medium (occheck() runs it so).
  # stub: the shared opencode, after a call of the check tried a write (the shared one has no hook to run before it answers)
  printf '%s\n' "$s" > "$STUB/opencode" && chmod +x "$STUB/opencode" || fail "no stand-in opencode"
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

# Stop used to discard every outstanding group's usage, leaving a zero price.
t_healscheckstopcost() {
  hcr_setup
  mkfifo "$STUB/paid" "$STUB/hold" || fail "no check barrier"
  # Only the runner knows which calls are still outstanding when TERM interrupts wait.
  hcr_check 'HEALSCHECKAT=3
    exec 7<>"$STUB/paid"
    healsrun() {
      echo "{\"step\":\"judge\",\"model\":\"claude-haiku-5-5\",\"usage\":{\"input\":100000,\"write\":0,\"write1h\":0,\"read\":0,\"output\":0}}" > "$3.use"
      if [[ $3 == *.2 ]]; then
        read -rt 10 _ <&7 && read -rt 10 _ <&7 && kill -TERM "$me"
      else
        echo paid >&7
      fi
      read -rt 15 _ <> "$STUB/hold"
    }'
  jq -e '.state=="stopped" and .models.first.usd==0.03 and .usd==0.03' "$ST/healscheck.json" >/dev/null ||
    fail "Stop lost paid check groups: $(cat "$ST/healscheck.json")"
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
  local why f o modes='' k=sk-ant-hcr0 kept=$T/$CASE/kept
  k+=secret0token0abcdefghijklmnop # put together here, so this file holds no token itself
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

# Bug it catches: a Codex call that failed with a usage-limit text was read as a Claude call's limit and not tried
# again (t_healscheckretrylimit keeps a Claude call's limit with no second try).
t_healscheckretrycodex() {
  hcr_setup; hcr_clis
  loop control heals check.first gpt-6.1-sol > /dev/null || fail "control heals check.first gpt-6.1-sol was refused"
  touch "$STUB/cxfail"
  hcr_check
  [ "$(wc -l < "$STUB/cxtries-h-2")" = 2 ] && [ "$(jq -r .state "$ST/healscheck.json")" = "done" ] \
    || fail "a failed Codex call was not tried one more time: $(cat "$STUB/cxtries-h-2" "$ST/healscheck.json" 2>&1)"
}

# Bug it catches: a Codex call cut off before its turn completed was left out of the cost, though its session file held
# what it used, and one whose usage could not be read at all left the check a known cost.
t_healscheckcodexusage() {
  local u3 u4
  hcr_setup; hcr_clis
  export CODEX_HOME=$T/$CASE/codex-home
  loop control heals check.first gpt-6.1-sol > /dev/null || fail "control heals check.first gpt-6.1-sol was refused"
  hcr_check
  u3=$(jq -r .models.first.usd "$ST/healscheck.json")
  rm -f "$STUB"/cxtries-*; echo file > "$STUB/cxcut"
  hcr_check
  u4=$(jq -r .models.first.usd "$ST/healscheck.json")
  [ "$(wc -l < "$STUB/cxtries-h-2")" = 2 ] && jq -en --argjson a "$u3" --argjson b "$u4" '$a > 0 and ($b - $a * 4 / 3 | fabs) < 0.00001' > /dev/null \
    || fail "the cost does not have the cut call's usage from its session file: 3 calls cost $u3, the check with 4 cost $u4"
  fx_in 'rm "$(cxroll th-cut "")"'
  [ "$RC" = 0 ] || fail "cannot remove the cut session: $(cat "$T/$CASE/run.out")"
  rm -f "$STUB"/cxtries-*; echo nofile > "$STUB/cxcut"
  hcr_check
  [ "$(jq -c '[.state, .models.first.usd, .usd]' "$ST/healscheck.json")" = '["done",null,null]' ] \
    || fail "a call whose usage could not be read left the check a known cost: $(cat "$ST/healscheck.json")"
}

# Bug it catches: an OpenCode call cut off after one step finished and before the next step finished was read
# (OPENCODEREAD) as the finished step alone, with no unread, so the check gave a known cost that left out the
# unfinished step.
t_healscheckocusage() {
  hcr_setup; hcr_clis; : > "$STUB/occut"
  loop control heals check.first opencode:prov/mod-1 > /dev/null || fail "control heals check.first opencode:prov/mod-1 was refused"
  hcr_check
  [ "$(wc -l < "$STUB/octries-h-2")" = 2 ] && [ "$(jq -c '[.state, .models.first.usd, .usd]' "$ST/healscheck.json")" = '["done",null,null]' ] \
    || fail "a cut OpenCode call with a step that did not finish left the check a known cost: $(cat "$ST/healscheck.json")"
}

# Bug it catches: the check's two steps ran on claude with fixed models, whatever the owner set, and a step's call
# could change the copy of main it reads.
t_healscheckclis() {
  local out rc
  hcr_setup; hcr_clis
  # control heals: a model name with no known CLI, and an OpenCode effort its CLI does not take, are refused;
  # an unlisted OpenCode model is checked by occheck() directly; a model is saved with its cli and effort; default takes it off.
  out=$(loop control heals check.first nope-1 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"cannot tell which CLI runs nope-1: name its CLI"* ]] || fail "a model name with no known CLI was not refused (exit $rc): $out"
  out=$(loop control heals check.second opencode:prov/mod-1 turbo 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"opencode takes no effort turbo"* ]] || fail "an OpenCode effort it does not take was not refused (exit $rc): $out"
  # An effort OpenCode takes but this model does not (Variant unavailable), refused as the builder seat refuses it.
  out=$(loop control heals check.second opencode:prov/mod-1 medium 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"prov/mod-1 has no effort medium on OpenCode"* ]] && [ "$(loop control | jq -c .heals)" = null ] \
    || fail "an effort the OpenCode model does not take was saved (exit $rc): $out / $(loop control 2>&1 | jq -c .heals)"
  loop control heals check.first gpt-6.1-sol high > /dev/null && [ "$(loop control | jq -c .heals)" = '{"check":{"first":{"cli":"codex","model":"gpt-6.1-sol","effort":"high"}}}' ] \
    || fail "control heals check.first did not save {cli, model, effort}: $(loop control 2>&1 | jq -c .heals)"
  loop control heals check.first default > /dev/null && [ "$(loop control | jq -c .heals)" = null ] || fail "default did not take the setting off: $(loop control 2>&1 | jq -c .heals)"
  # The first reader on Codex, the second on OpenCode: each CLI called with its model, read-only, and its verdicts read.
  loop control heals check.first gpt-6.1-sol > /dev/null && loop control heals check.second opencode:prov/mod-1 > /dev/null || fail "the settings were not saved"
  touch "$STUB/trywrite"; : > "$STUB/sessions"
  hcr_check
  [ "$(jq -c '[.state, .counts.open, .models.first.open, .models.second.entries, .models.second.open]' "$ST/healscheck.json")" = '["done",3,1,2,2]' ] \
    || fail "the Codex and OpenCode verdicts were not read (h-1 open by the first, h-2 and h-3 by the second): $(cat "$ST/healscheck.json")"
  # Bug: read-only heals checks omitted the automatic approval reviewer.
  [ "$(grep -c -- '-s read-only -c approvals_reviewer="auto_review" .*-m gpt-6.1-sol -c model_reasoning_effort="medium"' "$STUB/codex-args")" = 3 ] \
    || fail "expected 3 read-only Codex calls with automatic approval review and gpt-6.1-sol at medium: $(cat "$STUB/codex-args")"
  [ "$(grep -c '^run .*-m prov/mod-1$' "$STUB/sessions")" = 2 ] && ! grep -q -- '--model' "$STUB/sessions" \
    || fail "opencode was not called 2 times with prov/mod-1, or claude was called: $(cat "$STUB/sessions")"
  jq -e '[.models.first.usd, .models.second.usd] | all(type == "number" and . > 0)' "$ST/healscheck.json" > /dev/null \
    || fail "the record has not both steps' usage: $(cat "$ST/healscheck.json")"
  # Bug it catches (#3087 review): the record kept no reader's model, so the Board named the readers chosen since and
  # priced the next check from a check on other models.
  [ "$(jq -c '[.models.first.model, .models.second.model]' "$ST/healscheck.json")" = '["gpt-6.1-sol","opencode:prov/mod-1"]' ] \
    || fail "the record does not keep the model each reader ran on: $(jq -c .models "$ST/healscheck.json")"
  # With both settings absent, the same check calls claude with claude-haiku-5-5, then claude-sonnet-5-6.
  loop control heals check.first default > /dev/null && loop control heals check.second default > /dev/null || fail "default was refused"
  echo FIXED > "$STUB/clverdict"; : > "$STUB/sessions"
  hcr_check
  [ "$(grep -c -- '--model claude-haiku-5-5 ' "$STUB/sessions")" = 3 ] && [ "$(grep -c -- '--model claude-sonnet-5-6 ' "$STUB/sessions")" = 3 ] \
    && grep -q -- '--tools Read,Grep,Glob' "$STUB/sessions" || fail "claude was not called with the two default models: $(cat "$STUB/sessions")"
  # A read-only step on each CLI tried a write in the copy of main, and the copy is unchanged.
  for out in claude codex opencode; do
    [ -s "$STUB/write-$out" ] && ! grep -v "^unchanged .*/main$" "$STUB/write-$out" > /dev/null \
      || fail "the $out step changed the copy of main, or tried no write: $(cat "$STUB/write-$out" 2>&1)"
  done
}

# Bug caught: healscheckrun() called claudedyn() unconditionally even when both readers used non-Claude CLIs, and did
# not short-circuit cleanly without invoking/retrying claude when a reader used claude while claude was absent.
t_healscheckclaudeabsent() {
  local noclaude
  hcr_setup; hcr_clis
  noclaude=$(. "$SRC/tests/helpers/doctor.sh" && without claude) || fail "without claude failed"
  # 1. Both readers on non-Claude CLIs run cleanly without claude on PATH or calling claudedyn.
  loop control heals check.first gpt-6.1-sol >/dev/null || fail "control heals check.first failed"
  loop control heals check.second opencode:prov/mod-1 >/dev/null || fail "control heals check.second failed"
  : > "$STUB/claudedyn-called"
  rm -f "$STUB/claudedyn-called"
  PATH=$noclaude hcr_check 'claudedyn() { echo called >> "$STUB/claudedyn-called"; }'
  [ "$RC" = 0 ] && [ "$(jq -r .state "$ST/healscheck.json")" = 'done' ] && [ ! -e "$STUB/claudedyn-called" ] \
    || fail "non-Claude heals check called claudedyn or failed (rc=$RC): $(cat "$ST/healscheck.json")"
  # 2. Default Claude readers with claude absent fail cleanly without invoking claude, retrying, or marking entries.
  cp "$ST/selfheals.jsonl" "$T/$CASE/sh-before.jsonl"
  loop control heals check.first default >/dev/null && loop control heals check.second default >/dev/null || fail "default reset failed"
  PATH=$noclaude hcr_check 'claudedyn() { echo called >> "$STUB/claudedyn-called"; }'
  [ "$RC" = 0 ] && [ "$(jq -r .state "$ST/healscheck.json")" = failed ] \
    && [[ $(jq -r .reason "$ST/healscheck.json") == *'skipped: Claude Code is not installed'* ]] \
    && [ ! -e "$STUB/claudedyn-called" ] && [ ! -e "$STUB/tries-h-1" ] \
    && [ "$(jq -r '.failedAt // "none"' "$ST/healscheck.json")" = none ] \
    && cmp -s "$T/$CASE/sh-before.jsonl" "$ST/selfheals.jsonl" \
    || fail "heals check with absent claude did not skip cleanly: $(cat "$ST/healscheck.json")"
}

# Bug it catches (#3923 D1-D3): CLI-explicit `control heals <step> <cli> <model> [effort]` did not refresh `hostclis <cli>`
# before occheck()/lock, or failed to validate Antigravity per-model efforts, uninstalled CLIs, OpenCode variants/unlisted
# models before the lock, and `healsmodel()` resolution without requiring models.allowed.
t_healscheckcliexplicit() {
  local out rc noagy
  . "$SRC/tests/helpers/agy.sh"
  hcr_setup; agystub
  echo OK > "$STUB/opencode-answer"
  # stub: opencode that lists prov/mod-1, records whether cards.jsonl is locked during run, and fails #medium and prov/no-such
  cat > "$STUB/opencode" <<EOF && chmod +x "$STUB/opencode" || fail "no stand-in opencode"
#!/usr/bin/env bash
if [ "\${1:-}" = models ]; then echo 'prov/mod-1'; exit 0; fi
if [ "\${1:-}" = run ]; then
  echo "\$*" >> "$STUB/oc-calls"
  if flock -n "$ST/cards.jsonl" true 2>/dev/null; then echo free > "$STUB/oc-lock"; else echo locked > "$STUB/oc-lock"; fi
  case " \$* " in
    *"#medium "*) echo '{"type":"error","error":{"message":"Variant unavailable for prov/mod-1: medium"}}'; exit 1 ;;
    *" -m prov/no-such "*) echo '{"type":"error","error":{"message":"Invalid model reference: prov/no-such"}}'; exit 1 ;;
  esac
fi
exec "$SRC/tests/stubs/opencode" "\$@"
EOF
  # D1: narrow legacy models.allowed does not block an unlisted OpenCode model with explicit CLI; ctlcheck and healsmodel pass.
  tune '.models = {allowed: {claude: ["claude-old-only"]}}'
  loop control heals check.second opencode openrouter/deepseek/deepseek-v4.1-flash-1017 high > /dev/null \
    || fail "CLI-explicit opencode heals step was refused"
  [ "$(loop control | jq -c .heals.check.second)" = '{"cli":"opencode","model":"openrouter/deepseek/deepseek-v4.1-flash-1017","effort":"high"}' ] \
    || fail "heals.check.second did not store cli/model/effort: $(loop control | jq -c .heals.check.second)"
  fx_in 'ctlcheck "$CONTROL" > /dev/null && . "$HERE/lib/healscheck.sh" && healsmodel check.second'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '{"agent":"opencode","model":"opencode:openrouter/deepseek/deepseek-v4.1-flash-1017","effort":"high"}' ] \
    || fail "ctlcheck or healsmodel check.second failed (rc=$RC): $(cat "$T/$CASE/run.out")"
  # D2: Antigravity per-model effort validation via modeleffs() and uninstalled CLI refusal with exit 2 and no write.
  loop control heals check.first antigravity gem-2 high > /dev/null \
    && [ "$(loop control | jq -c .heals.check.first)" = '{"cli":"antigravity","model":"gem-2","effort":"high"}' ] \
    || fail "valid Antigravity effort was refused: $(loop control | jq -c .heals.check.first)"
  cp "$ST/control.json" "$T/$CASE/ctl-before.json"
  out=$(loop control heals check.first antigravity gem-2 low 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"gem-2 takes no effort low (it takes high)"* ]] \
    && cmp -s "$T/$CASE/ctl-before.json" "$ST/control.json" \
    || fail "unsupported Antigravity effort was not refused with exit 2 and no write (rc=$rc): $out"
  noagy=$(. "$SRC/tests/helpers/doctor.sh" && without agy) || fail "without agy failed"
  out=$(PATH=$noagy loop control heals check.first antigravity gem-1 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"antigravity (agy) is not installed"* ]] \
    && cmp -s "$T/$CASE/ctl-before.json" "$ST/control.json" \
    || fail "uninstalled Antigravity CLI was not refused with exit 2 and no write (rc=$rc): $out"
  # D3: stale clis.json is refreshed for opencode before occheck(); listed model without effort skips opencode run.
  rm -f "$STUB/oc-calls" "$STUB/oc-lock"
  printf '%s\n' '{"at":9999999999,"clis":{"opencode":["prov/old"]},"seen":["opencode"]}' > "$ST/clis.json"
  loop control heals check.second opencode prov/mod-1 > /dev/null \
    || fail "listed OpenCode model without effort was refused"
  [ ! -e "$STUB/oc-calls" ] \
    || fail "listed OpenCode model without effort still ran occheck (or did not refresh hostclis opencode): $(cat "$STUB/oc-calls")"
  # D3: effort given and unlisted model run occheck() before taking the records' lock and refuse with exit 2 and no write.
  cp "$ST/control.json" "$T/$CASE/ctl-before.json"
  out=$(loop control heals check.second opencode prov/mod-1 medium 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"prov/mod-1 has no effort medium on OpenCode"* ]] \
    && [ "$(cat "$STUB/oc-lock" 2>/dev/null)" = free ] && cmp -s "$T/$CASE/ctl-before.json" "$ST/control.json" \
    || fail "invalid OpenCode variant was not refused before lock (rc=$rc, lock=$(cat "$STUB/oc-lock" 2>/dev/null)): $out"
  rm -f "$STUB/oc-calls" "$STUB/oc-lock"
  out=$(loop control heals check.second opencode prov/no-such 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"OpenCode has no model prov/no-such"* ]] \
    && [ "$(cat "$STUB/oc-lock" 2>/dev/null)" = free ] && cmp -s "$T/$CASE/ctl-before.json" "$ST/control.json" \
    || fail "unlisted invalid OpenCode model was not refused before lock (rc=$rc, lock=$(cat "$STUB/oc-lock" 2>/dev/null)): $out"
}

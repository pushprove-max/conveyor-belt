#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the record check (pylib/schema.py) of a session's diag, and a Codex session's diag on its step line.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/codex.sh" # cxsetup(), cxstart(), cxrollof()

# Issue 2596 (D1): the record check takes a step line's diag of the keys and types SESSIONREAD and CODEXREAD write, and
# refuses any other, naming the line and the field.
# Bug it catches: a diag with a key the record check does not know (one that could carry raw text, such as a prompt) or of a
# wrong type passed the check, or a whole diag was refused.
t_checkdiag() {
  local base='{"card":"c7","issue":7,"step":"build","time":"2026-01-01T00:00:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"","reason":""' got
  mkdir -p "$T/$CASE"
  printf '%s,"diag":%s}\n' "$base" '{"toolsExposed":4,"toolsExtra":{"TodoWrite":1},"compactions":0,"toolOutMax":3,"toolOutBytes":5,"cli":"2.1.334","serviceTier":"flex"}' \
    "$base" '{}' "$base" '{"prompt":"the brief"}' "$base" '{"toolsExtra":{"TodoWrite":"1"}}' "$base" '{"cli":2}' "$base" '{"compactions":"1"}' "$base" '[]' > "$T/$CASE/lines"
  got=$(checkrecs < "$T/$CASE/lines")
  [ "$got" = "$(printf '%s\tdiag\tbad\n' 3 4 5 6 7)" ] || fail "the record check of the diag lines $(cat "$T/$CASE/lines") gave: $got"
}

# The diag lines thread th-1's session file (cxrollof()) gets: its CLI version; a requested tier in a turn_context line
# (flex), then in a thread_settings_applied event, the shape the Board reads (priority, the later one, wins); one
# compaction; and text that must never reach the records.
cxdiagroll() {
  printf '%s\n' '{"type":"session_meta","payload":{"id":"th-1","cli_version":"0.171.0","instructions":"SECRET-PROMPT"}}' '{"type":"turn_context","payload":{"service_tier":"flex"}}' \
    '{"type":"event_msg","payload":{"type":"thread_settings_applied","thread_settings":{"model":"cx-1","service_tier":"priority"}}}' \
    '{"type":"compacted","payload":{"message":"SECRET-SUMMARY"}}' >> "$(cxrollof th-1)"
}
# Two completed commands of the Codex stream, their outputs 13 and 3 bytes.
cxdiagitems() {
  echo '{"type":"item.completed","item":{"id":"item_1","type":"command_execution","command":"cat SECRET-CMD","aggregated_output":"SECRET-OUTPUT","exit_code":0,"status":"completed"}}'
  echo '{"type":"item.completed","item":{"id":"item_2","type":"command_execution","command":"ls","aggregated_output":"abc","exit_code":0,"status":"completed"}}'
}
CXDIAG='{"toolOutMax":13,"toolOutBytes":16,"compactions":1,"cli":"0.171.0","serviceTier":"priority"}'

# Issue 2596 (D1): a Codex build's step line keeps diag (CODEXREAD): its commands' largest and total output bytes, and,
# from the session file Codex keeps, its compactions, CLI version and requested service tier; and none of their text.
# Bug it catches: the Codex line lost diag or one of its fields (the session file was not read, or was removed before
# it was, or its thread_settings_applied tier was not read), the record writer or the record check refused it, or the prompt,
# a command, its output or the session file's text reached the records.
t_codexdiag() {
  cxsetup; export -f cxstart cxrollof cxdiagroll cxdiagitems; mkdir -p "$T/$CASE/cards"
  # stub: one Codex turn of two commands, its session file of the diag lines (cxdiagroll())
  cat > "$STUB/cx-cmd" <<'EOF'
cxstart th-1 900 400 90; cxdiagroll
echo two >> a.txt
cxdiagitems
echo '{"type":"turn.completed","usage":{"input_tokens":900,"cached_input_tokens":400,"output_tokens":90}}'
EOF
  fx_in 'w=$CONVEYOR_CARDS/c7; git -C "$R" worktree add -q --detach "$w" && echo "{}" > "$w.settings" || exit 3
    f=$(session1 "$w" "SECRET-BRIEF" build) || exit 4
    record c7 7 build ok "$f"'
  [ "$RC" = 0 ] || fail "the Codex build session or its record exited $RC: $(cat "$T/$CASE/run.out")"
  grep -q SECRET-BRIEF "$STUB/cx-brief" || fail "the Codex stub was not given the prompt the leak check looks for: $(cat "$STUB/cx-brief")"
  jq -c 'select(.card == "c7" and .step == "build")' "$ST/cards.jsonl" > "$T/$CASE/rec"
  recok "$T/$CASE/rec" "the Codex build"
  [ "$(jq -c .diag "$T/$CASE/rec")" = "$CXDIAG" ] || fail "the Codex build of $(cat "$STUB/cx-cmd") recorded: $(cat "$T/$CASE/rec")"
  ! grep -q SECRET "$ST/cards.jsonl" || fail "the card records hold the prompt, a command, its output or the session file's text: $(grep SECRET "$ST/cards.jsonl")"
}

# Issue 2596 (D1): a Codex build stopped before its turn completed (stopped(), as `control stop` calls it) keeps the
# same diag on its stopped line, read from its output and its session file before stopped() removes that file.
# Bug it catches: stopped() read the Codex output with no session file, or not as CODEXREAD reads it, so the stopped
# line lost diag; or the line held a command, its output or the session file's text.
t_codexdiagstop() {
  cxsetup; mkdir -p "$T/$CASE/cards"; local w=$T/$CASE/cards/c7
  jq -cn '{card: "c7", issue: 7, time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, sha: "", reason: "", step: "start", result: "", of: "build"}' >> "$ST/cards.jsonl"
  { cxstart th-1 900 400 90; cxdiagitems; } > "$w.out"; cxdiagroll; echo '{"model":"cx-1"}' > "$w.live"
  fx_in 'stopped c7 7'; [ "$RC" = 0 ] || fail "stopped() exited $RC: $(cat "$T/$CASE/run.out")"
  jq -c 'select(.card == "c7" and .step == "build" and .result == "stopped")' "$ST/cards.jsonl" > "$T/$CASE/rec"
  recok "$T/$CASE/rec" "the stopped Codex build"
  [ "$(jq -c .diag "$T/$CASE/rec")" = "$CXDIAG" ] || fail "the Codex build stopped with output $(cat "$w.out") recorded: $(cat "$T/$CASE/rec")"
  ! grep -q SECRET "$ST/cards.jsonl" || fail "the stopped line holds a command, its output or the session file's text: $(grep SECRET "$ST/cards.jsonl")"
}

# Issue 2907 (D2): the record check takes zeroTests: true on a landed line (a card that landed with no linked test
# after it went back once for one: lib/zerotests.sh) and refuses it on another step or with another value, naming the line.
# Bug it catches: the landed line of such a card was refused as a whole by the record check, or zeroTests passed on a
# test line, or as false, where no reader of it looks.
t_checkzerotests() {
  local base='"card":"c7","issue":7,"time":"2026-01-01T00:00:00Z","tokens":{"claude":0,"codex":0},"reason":""' got
  mkdir -p "$T/$CASE"
  printf '{%s,%s}\n' "$base" '"step":"landed","result":"ok","sha":"abc","product":true,"zeroTests":true' "$base" '"step":"test","result":"pass","sha":"","zeroTests":true' \
    "$base" '"step":"landed","result":"ok","sha":"abc","product":true,"zeroTests":false' > "$T/$CASE/lines"
  got=$(checkrecs < "$T/$CASE/lines" | cut -f1 | tr '\n' ' ')
  [ "$got" = '2 3 ' ] || fail "the record check of a landed line with zeroTests, a test line with it and a landed line with it false ($(cat "$T/$CASE/lines")) refused the lines: '$got' (expected '2 3 ')"
}

# Issue 2942 (D3): the record check takes the judge call's model, effort, sec, tokens and usage on a fit line (fitrec(),
# lib/claim.sh: the fast resolver's call, with its stats) and on a grown line, kept or split (growcheck(), lib/slices.sh),
# as on a split line, and refuses such a line whose sec or model is not of its type, naming the line (a fit line's sec is
# its step's rule: the field named is step; a model of the wrong type is named model).
# Bug it catches: the fit and grown lines that now hold their judge's usage were refused by the record check (the engine's
# append refuses them, so the paid call is on no record), or a sec or model of the wrong type passed on them.
t_checkjudgeuse() {
  local base='"card":"c7","issue":7,"time":"2026-01-01T00:00:00Z","sha":"","reason":""' got
  local u='"model":"claude-opus-5-5","effort":"high","tokens":{"claude":50000,"codex":0},"usage":{"input":0,"write":0,"write1h":0,"read":0,"output":50000},"stats":{"models":["claude-opus-5-5"]}'
  local g='"grown":{"mode":"shadow","files":5,"limit":3,"verdict":"failed","why":"the judge call failed (exit 1)"}'
  mkdir -p "$T/$CASE"
  printf '{%s,%s}\n' "$base" '"step":"fit","result":"failed","fitKind":"judge","sec":2,'"$u" "$base" '"step":"fit","result":"ok","fitKind":"judge","sec":4,'"$u" \
    "$base" '"step":"grown","result":"kept","sec":4,'"$u,$g" "$base" '"step":"grown","result":"split","sec":4,'"$u,${g/\"failed\"/\"split\"}" \
    "$base" '"step":"fit","result":"ok","fitKind":"judge","sec":"4",'"$u" "$base" '"step":"grown","result":"kept","sec":4,"model":5,'"${u#*,},$g" > "$T/$CASE/lines"
  got=$(checkrecs < "$T/$CASE/lines" | cut -f1,2 | tr '\t\n' ': ')
  [ "$got" = '5:step 6:model ' ] || fail "the record check of fit and grown lines with their judge's usage ($(cat "$T/$CASE/lines")) gave: '$got' (expected '5:step 6:model ')"
}

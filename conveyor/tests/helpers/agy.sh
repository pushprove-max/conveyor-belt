# SPDX-License-Identifier: Apache-2.0
# Case helpers of antigravity-opt.test.sh, antigravity-resume.test.sh and antigravity.test.sh (agyruns() of healsengine39.test.sh too), kept apart so that the case files stay under their size limit.

# Check the MCP calls in both session modes through the real guard in one Node process.
agymcpcheck() {
  local d=$1 i=0 at ro p want got
  node --input-type=module -e 'import { readFileSync } from "node:fs"
const { ismcp } = await import(process.argv[1])
const { decide } = await import(process.argv[2])
for (const l of readFileSync(0, "utf8").split("\n").filter(Boolean)) {
  const [at, ro, p] = l.split("\t"), c = JSON.parse(p)
  if (!ismcp(c.tool)) { console.log("not mcp"); continue }
  const a = decide(ro === "1" ? "--readonly" : process.argv[3], at, () => JSON.stringify({toolCall: {name: c.tool, args: c.args}}))
  console.log(a.decision === "auto_approve" ? "ok" : a.reason)
}' "$SRC/agy/mcp.mjs" "$SRC/agy/guard.mjs" "$SRC/card-settings.json" < "$d/calls" > "$d/answers" 2>&1 || fail "the guard failed: $(cat "$d/answers")"
  [ "$(wc -l < "$d/answers")" = "$(wc -l < "$d/calls")" ] || fail "the guard's MCP decision gave $(wc -l < "$d/answers") answers to $(wc -l < "$d/calls") calls: $(cat "$d/answers")"
  while IFS=$'\t' read -r at ro p want; do
    i=$((i + 1)); got=$(sed -n "${i}p" "$d/answers")
    if [[ $want == @(ok|not mcp) ]]; then [ "$got" = "$want" ]; else [[ $got == *"$want"* && $got != ok ]]; fi \
      || fail "the guard's MCP decision, given $p in $at (read-only: $ro): not \"$want\": $got"
  done < "$d/calls"
}

# A stub `agy` on PATH ($STUB): `agy models` lists two models, as agy does (a slug, then its name); `agy conversations
# clean <id>` (tidy() after a card lands, agypurge() in lib/claudelast.sh) does nothing, so it does not write over the
# session's files that the cases read. Release notes calls (--sandbox in draft or rewrite) return a fixed result
# without recording the call or running $STUB/agy-cmd. Any other call
# keeps its arguments, one a line (agy-args), its folder (agy-dir) and what it was given on stdin (agy-in), then runs
# $STUB/agy-cmd, its output kept in agy-out too.
agysetup() { # <issues json>
  setup "$1"; agystub
}
agystub() {
  # stub: agy is not installed where the tests run, and a real one would call Google's API
  cat > "$STUB/agy" <<'EOF'
#!/usr/bin/env bash
set -o pipefail
[ "$1" != models ] || { printf '%s\n' 'gem-1                Gem 1' 'gem-2-high           Gem 2 (High)'; exit 0; }
[ "$1" != conversations ] || exit 0
# Release notes after landing must not replay the build or replace its recorded arguments.
if [[ " $* " == *' --sandbox '* && ( ${PWD##*/} == draft || ${PWD##*/} == rewrite ) ]]; then
  echo '{"event":"result","result":{"status":"SUCCESS","response":"{\"built\":[\"Added a second line to a.txt.\"],\"decisions\":[]}","usage":{"input_tokens":1,"output_tokens":1}}}'
  exit 0
fi
printf '%s\n' "$@" > "$STUB/agy-args"; pwd > "$STUB/agy-dir"; cat > "$STUB/agy-in"
. "$STUB/agy-cmd" | tee "$STUB/agy-out"
EOF
  chmod +x "$STUB/agy"
}

# A card stopped by `control stop` in an agy session: the stopped line's model and usage, read from <worktree><file>
# (the events on stdin) as stopped() (lib/session.sh) reads them, the step <of> and the live file naming gem-1; with
# nolive, no live file (watch() removed it, as in session1()'s wait before a stalled step runs again).
agystopcase() { # <of: build, review or test> <file: .out or .events> [nolive]
  local w=$T/$CASE/cards/c1-7
  setup '[]'; mkdir -p "$w"; cat > "$w$2"; [ "${3:-}" = nolive ] || echo '{"model":"gem-1"}' > "$w.live"
  jq -cn --arg of "$1" '{card: "c1-7", issue: 7, time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, sha: "", reason: "", step: "start", result: "", of: $of}' >> "$ST/cards.jsonl"
  fx_in 'stopped c1-7 7'; [ "$RC" = 0 ] || fail "stopped() exited $RC: $(cat "$T/$CASE/run.out")"
  # shellcheck disable=SC2034 # LINE is read by the t_agystop* cases of antigravity-opt.test.sh and antigravity.test.sh
  LINE=$(st "select(.step == \"$1\")" | jq -c '[.result, .model, .tokens.claude, .usage, has("unread")]')
}

# AGYREAD (lib/agy.sh) on the agy events given on stdin: [tokens, usage, cache hit, unread, ok].
agyreadof() {
  local AGYREAD; CODE=$SRC eval "$(grep '^AGYREAD=' "$SRC/lib/agy.sh")"
  jq -cRn --arg m gem-1 --arg e '' --argjson s 1 "$AGYREAD" | jq -c '[.tokens.claude, .usage, .stats.cacheHit, .unread, .ok]'
}
# Card c7's build session on agy (gem-1), as the build step starts it (session(), through apitries()): what it prints,
# then its exit, in run.out. The stub agy lists gem-1 for `agy models`; each try records its arguments in $STUB/calls,
# starts conversation cv-<its number> (its init event), then ends with exit 1 on the first result left in
# $STUB/agy-errors (as its last event), else adds a line to a.txt and ends with a SUCCESS result.
agysession() { # <the result of each failed try, in order>
  setup '[]'; tune '.tunables.apiPause = 0.02'; fx_wt : b.txt one; echo '{}' > "$FXWT.settings"
  jq -c '.model = {cli: "antigravity", model: "gem-1"}' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json"
  printf '%s\n' "$@" > "$STUB/agy-errors"
  # stub: agy is not installed where the tests run, and a real one would call Google's API
  cat > "$STUB/agy" <<'SH'
#!/usr/bin/env bash
[ "$1" != models ] || { echo 'gem-1                Gem 1'; exit 0; }
cat > /dev/null; echo "$*" >> "$STUB/calls"; echo "{\"event\":\"init\",\"conversation_id\":\"cv-$(($(wc -l < "$STUB/calls")))\",\"init\":{\"model\":\"gem-1\"}}"
e=$(head -n 1 "$STUB/agy-errors"); tail -n +2 "$STUB/agy-errors" > "$STUB/agy-errors.new"; mv "$STUB/agy-errors.new" "$STUB/agy-errors"
[ -z "$e" ] || { echo "$e"; exit 1; }
echo two >> a.txt
echo '{"event":"step_update","step_update":{"state":"DONE","usage":{"input_tokens":30,"output_tokens":4}}}'
echo '{"event":"result","result":{"status":"SUCCESS","response":"done","num_turns":1,"usage":{"input_tokens":30,"output_tokens":4}}}'
SH
  chmod +x "$STUB/agy"; : > "$STUB/calls"
  fx_in 'session "$FXWT" "Build the issue."; echo "rc=$?"'
}
# Card c7 of issue 7, its worktree with a change and no agy run yet. The stub agy runs `agy conversations clean <id>`
# alone: it records its arguments in $STUB/agy-clean, and fails for cv-1.
agycleanfx() {
  setup "[$(issue 7 2026-01-01)]"; fx_wt 'echo two >> a.txt' b.txt one
  # stub: agy is not installed where the tests run; tidy() calls it only to clean conversations
  printf '#!/usr/bin/env bash\n[ "$1 $2" = "conversations clean" ] || exit 9\necho "$*" >> "$STUB/agy-clean"; [ "$3" != cv-1 ]\n' > "$STUB/agy"
  chmod +x "$STUB/agy"
}
# A virtual clock for the start of fx_in's commands: it notes each wait of apihold() (its seconds, the limit marks and
# the card's live line) in $STUB/holds and then ends the limit. Each wait of apirun() before a retry ends at once, its
# seconds in $STUB/backoffs.
# shellcheck disable=SC2016,SC2034 # expanded in the engine shell, by the cases that source this file
AGYCLOCK='held() { jq -cn --argjson s "$1" --slurpfile m "$ACCTSTATE" --slurpfile l "$FXWT.live" "{s: \$s, marks: (\$m[0] | map_values(.why)), say: \$l[0].action}" >> "$STUB/holds"; rm -f "$ACCTSTATE"; }
  sleep() { case ${FUNCNAME[1]} in apihold) held "$1" ;; apirun) echo "$1" >> "$STUB/backoffs" ;; *) command sleep "$@" ;; esac; }; ' # sleep: the virtual clock above; any other wait is the engine's own
# Card c7 on agy (gem-1), its worktree with no agy run yet. Each run of the stub agy adds its arguments to $STUB/calls
# and its stdin (the prompt as one stream-JSON user message) to $STUB/brief<n> (run <n>), names conversation cv-<n>
# (the one --conversation names, when given), sources $STUB/agy-<n> when it is there (the case's own events, or an
# exit), then reports three steps: a tool step of a context of 9000, one of 60000 (input_tokens holds the 59000 cache
# reads on odd runs, leaves them out on even ones) and an answer with no usage, so only the last step that reports a
# usage gives 60000; and a SUCCESS result of the session's sum, 500000 in: over FIXRESUMECTX, so a record of that sum
# would resume nothing.
agywarm() {
  setup "[$(issue 7 2026-01-01)]"; tune '.tunables.apiPause = 0.02'; fx_wt : b.txt one; echo '{}' > "$FXWT.settings"
  jq -c '.model = {cli: "antigravity", model: "gem-1"}' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json"
  # stub: agy is not installed where the tests run, and a real one would call Google's API
  cat > "$STUB/agy" <<'SH'
#!/usr/bin/env bash
[ "$1" != models ] || { echo 'gem-1                Gem 1'; exit 0; }
echo "$*" >> "$STUB/calls"; n=$(wc -l < "$STUB/calls"); cat > "$STUB/brief$n"; c=cv-$n a="$* "; [[ " $a" != *" --conversation "* ]] || { c=${a##*--conversation }; c=${c%% *}; }
echo "{\"event\":\"init\",\"conversation_id\":\"$c\",\"init\":{\"model\":\"gem-1\"}}"
[ ! -f "$STUB/agy-$n" ] || . "$STUB/agy-$n"
i=60000; [ $((n % 2)) = 1 ] || i=1000
echo '{"event":"step_update","step_update":{"state":"DONE","step_type":"tool","tool_name":"list_dir","usage":{"input_tokens":9000,"output_tokens":5}}}'
echo "{\"event\":\"step_update\",\"step_update\":{\"state\":\"DONE\",\"step_type\":\"tool\",\"tool_name\":\"view_file\",\"usage\":{\"input_tokens\":$i,\"cache_read_tokens\":59000,\"output_tokens\":5}}}"
echo '{"event":"step_update","step_update":{"state":"DONE","step_type":"agent_response"}}'
echo '{"event":"result","result":{"status":"SUCCESS","response":"done","num_turns":1,"usage":{"input_tokens":500000,"output_tokens":9}}}'
SH
  chmod +x "$STUB/agy"; : > "$STUB/calls"
}

# agydecide <worktree>: each line on stdin, <the settings file or --readonly> TAB <the call>, answered by guard.mjs's
# decide() in one Node run, a line each: the hook's JSON answer, or an empty line for none. AGYCALL holds the line's
# number (from 1) while its call is decided, so a stub on PATH that the call starts can tell its call apart. A case
# checks guard decisions this way, not one Node a call: that only starts the CLI again; t_agyguardtools keeps two
# smoke calls of the hook as agy starts it (valid settings and a missing settings file).
agydecide() {
  node --input-type=module -e '
const { decide } = await import(process.argv[1])
const { readFileSync } = await import("node:fs")
let n = 0
for (const l of readFileSync(0, "utf8").split("\n").filter((x) => x !== "")) {
  process.env.AGYCALL = String(++n)
  const t = l.indexOf("\t"), a = decide(l.slice(0, t), process.argv[2], () => l.slice(t + 1))
  console.log(a ? JSON.stringify(a) : "")
}' "$SRC/agy/guard.mjs" "$1"
}
# Writes $T/$CASE/bin/node, the real node that first notes each start in $T/$CASE/nodes: a case puts $T/$CASE/bin
# first on PATH to count the Node starts of its guard calls.
agynodes() {
  mkdir -p "$T/$CASE/bin" && printf '#!/bin/sh\necho node >> "%s/nodes"\nexec %s "$@"\n' "$T/$CASE" "$(command -v node)" > "$T/$CASE/bin/node" \
    && chmod +x "$T/$CASE/bin/node" || fail "the node that notes its starts was not written"
}
# The read-only guard's answers in the worktree $w to run_command calls, one Node run for all (agydecide): each line on
# stdin, <command line> [TAB <Cwd>], answered on a line of its own.
agyruns() {
  jq -Rr 'split("\t") as [$c, $d] | "--readonly\t" + ({toolCall: {name: "run_command",
    args: ({CommandLine: ($c // "")} + if ($d // "") == "" then {} else {Cwd: $d} end)}} | tojson)' | agydecide "$w"
}
# The fixture: a git worktree $w with a.txt, a link link.txt to a file outside it and the folder $w.rv beside it.
agyrofx() {
  w=$T/$CASE/wt
  command -v node >/dev/null || fail "node is needed to run the guard hook as agy would"
  mkdir -p "$w.rv" && git init -q "$w" && echo two > "$w/a.txt" && echo s > "$T/$CASE/secret.txt" \
    && ln -s "$T/$CASE/secret.txt" "$w/link.txt" && echo d > "$w.rv/staged.diff" \
    && git -C "$w" add a.txt && git -C "$w" -c user.name=t -c user.email=t@example.com commit -qm a \
    || fail "the worktree fixture was not made"
}

# Runs stdin's shell, which prints agy's events (`agy -p --output-format stream-json`), under the engine's watch() as
# an agy build (6th argument antigravity), with STUCK=1 and a look every 0.2 s, its output beside a fresh worktree
# folder. Sets W (the worktree), RC (watch()'s exit) and REC (WATCHED: the last live record, which watch() removes).
agywatched() {
  local p o; p=$(cat); W=$T/$CASE/wt; mkdir -p "$W" || fail "the case's worktree folder could not be made"
  printf '%s\n' "$p" > "$T/$CASE/step.sh"
  o=$( . "$SRC/lib/claudelast.sh"; eval "$(sed -n '/^holds() {/,/^}/p; /^watch() {/,/^}/p' "$SRC/lib/session.sh")" # claudelast.sh: rollout() and its cxthread() and cxroll()
    # shellcheck disable=SC2034 # LIVE, STUCK and SESSION_STUCK are read by watch(), defined by the eval
    LIVE=0.2 STUCK=1 SESSION_STUCK=600; bash "$T/$CASE/step.sh" > "$W.out" 2> /dev/null < /dev/null &
    watch $! "$W.out" "$W.live" build gem-1 antigravity > /dev/null 2>&1; echo "$?"; printf '%s\n' "$WATCHED" )
  # shellcheck disable=SC2034 # REC is read by t_agylive and t_agystall (antigravity-opt.test.sh)
  RC=${o%%$'\n'*} REC=${o#*$'\n'}
}

# Asserts watch()'s live .turns and .action for one agy tool step_update followed by a DONE "other" step, so a bad
# parameter shape that dropped the batch leaves turns at 0 instead of 1.
agywatchact() {
  local ev=$1 want=$2 got
  agywatched <<SH
printf '%s\n' '$ev'
echo '{"event":"step_update","step_update":{"step_index":2,"state":"DONE","step_type":"other"}}'
exec sleep 20 # sleep: agy that stalls after its events, ended by watch()
SH
  got=$(jq -c '[.turns, .action]' <<<"$REC" 2>/dev/null)
  [ "$got" = "$want" ] || fail "watch() of agy tool event $ev: expected $want, got $got ($REC)"
}

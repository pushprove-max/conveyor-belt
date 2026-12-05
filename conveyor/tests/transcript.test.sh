#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: a Claude build whose output holds no token usage, and a Claude step's prompt-cache misses read from
# its transcript.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# shellcheck disable=SC2034 # the closure tool reads this line; the cases here do not use SRC, their helpers do
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
. "$(dirname "${BASH_SOURCE[0]}")/helpers/perf.sh" # perffn, which t_apisecfold reads a folded line's split through
. "$(dirname "${BASH_SOURCE[0]}")/helpers/warmfix.sh" # warmfix, which t_transcriptwarmmark runs a real warm fix through

# One card of issue 10, its build on the default login, whose folder is the loop's own $HOME/.claude here: the build's
# output names its session and holds no usage (its result has none). With <transcript>, the stub writes that file as
# Claude Code's transcript of the session, in the projects folder of the worktree it runs in. No push, and no test
# run (no test is linked).
TSID=0b7c2a4e-1f3d-4c5b-9a8e-6d2f1e3c4b5a
tsrun() { # [transcript]
  setup "[$(issue 10 2026-01-04)]"
  jq -c '.rules.push = false' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json" || fail "the control record"
  echo "$GO" > "$STUB/review.1"
  [ -z "${1:-}" ] || printf '%s\n' "$1" > "$STUB/transcript"
  cat > "$STUB/claude" <<EOF
#!/usr/bin/env bash
[ "\${1:-}" != --version ] || { echo '2.1.322 (Claude Code)'; exit 0; }
cat > /dev/null; echo four >> b.txt
if [ -e "$STUB/transcript" ]; then
  d=\$HOME/.claude/projects/\$(pwd -P | sed 's/[^A-Za-z0-9]/-/g'); mkdir -p "\$d" && cp "$STUB/transcript" "\$d/$TSID.jsonl"
fi
echo '{"type":"system","subtype":"init","session_id":"$TSID","model":"m"}'
echo '{"type":"result","subtype":"success","is_error":false,"session_id":"$TSID","result":"done","num_turns":2}'
EOF
  mkdir -p "$T/$CASE/home"
  HOME=$T/$CASE/home loop run --only 10 > /dev/null 2> "$STUB/run.err" || fail "run of #10 exited non-zero: $(cat "$STUB/run.err")"
  [ -n "$(st 'select(.issue == 10 and .step == "landed") | .sha')" ] || fail "#10 did not land: $(st 'select(.issue == 10)')"
  card=$(st 'select(.issue == 10 and .step == "build") | .card')
}
tsbuild() { loop snapshot | jq -c '.landed[] | select(.issue == 10) | .metrics.timeline[] | select(.step == "build")'; }

# Bug (issue 452): a Claude build whose output held no usage was left unpriced, while Claude's own transcript of the
# session held every answer's usage. The step is recorded with the transcript's totals, each answer counted once
# (msg_1 has two events, the last one whole: counted twice, input would be 8 and output 101), and priced on the Board.
t_transcript() {
  tsrun "$(jq -cn --arg s "$TSID" '
    {type: "user", sessionId: $s, message: {role: "user", content: "the brief"}},
    {type: "assistant", sessionId: $s, message: {id: "msg_1", model: "claude-sonnet-5-5", usage: {input_tokens: 3, cache_creation_input_tokens: 100, cache_read_input_tokens: 0, output_tokens: 1}}},
    {type: "assistant", sessionId: $s, message: {id: "msg_1", model: "claude-sonnet-5-5", usage: {input_tokens: 3, cache_creation_input_tokens: 100, cache_read_input_tokens: 0, output_tokens: 40}}},
    {type: "assistant", sessionId: $s, message: {id: "msg_2", model: "claude-sonnet-5-5", usage: {input_tokens: 2, cache_creation_input_tokens: 50, cache_read_input_tokens: 100, output_tokens: 60}}}')"
  [ "$(st 'select(.issue == 10 and .step == "build") | [.model, .usage, .tokens.claude, .stats.models, has("unread")]' | jq -c .)" \
    = '["m",{"input":5,"write":150,"write1h":0,"read":100,"output":100},255,["claude-sonnet-5-5"],false]' ] \
    || fail "the build line does not hold the transcript's totals: $(st 'select(.issue == 10 and .step == "build")')"
  # Bug (E1): transcribed() dropped cacheFirst, so a build priced from its transcript had no record of its first answer's cache.
  [ "$(st 'select(.issue == 10 and .step == "build") | .cacheFirst' | jq -c .)" = '{"read":0,"write":100}' ] \
    || fail "the build line does not hold the transcript's first answer cache (cacheFirst): $(st 'select(.issue == 10 and .step == "build")')"
  [ "$(tsbuild | jq -c '[(.usd | type == "number" and . > 0), .unpriced]')" = '[true,null]' ] || fail "the build is not priced on the Board: $(tsbuild)"
  [ ! -e "$ST/kept/$card/$card.build.out" ] || fail "the output of a build priced from its transcript was kept"
}

# Bug (issue 452): a build with no usage in its output or a transcript is unpriced, and its output, removed as the card
# lands, was the only place its cause could be read. It is kept beside the card's kept work, and the Board says why
# the step has no price.
t_transcriptnone() {
  tsrun
  [ "$(st 'select(.issue == 10 and .step == "build") | [has("usage"), .unread] | tostring')" = '[false,"the session output holds no token usage"]' ] \
    || fail "the build line does not say its usage could not be read: $(st 'select(.issue == 10 and .step == "build")')"
  [ ! -e "$T/$CASE/cards/$card.out" ] && grep -q "\"session_id\":\"$TSID\"" "$ST/kept/$card/$card.build.out" \
    || fail "the build's output was not kept beside the card's kept work: $(ls -R "$ST/kept" 2>&1)"
  [ "$(tsbuild | jq -c '[.usd, .unpriced]')" = '[null,"its token usage could not be read: the session output holds no token usage"]' ] \
    || fail "the Board does not list the build as unpriced with its reason: $(tsbuild)"
}

# Card c1-7's build stopped by `control stop` (stopped(), called as the loop calls it) when its output holds only the
# init event, naming its session. With <transcript>, Claude Code's transcript of that session is in the default
# login's projects folder ($HOME/.claude, here $T/$CASE/home) for the card's worktree. With <account>, the card's
# worktree line names that account, the host file gives it the folder $T/$CASE/acct, and the transcript is there.
# With <answer ids> (space-separated), the output also names those answers, and the card settings set the cache time 5m.
# With <resumed>, <worktree>.out.resumed holds it, as session1() writes it for a try that resumed a session. <step> is
# the running step's start line's of (build when none is given).
stoprun() { # [transcript] [account] [answer ids] [resumed: warm or retry] [step: build, fix or rebase]
  local w=$T/$CASE/cards/c1-7 d=$T/$CASE/home/.claude
  setup '[]'; mkdir -p "$w" "$T/$CASE/home" || fail "the card's worktree"
  if [ -n "${2:-}" ]; then
    d=$T/$CASE/acct; mkdir -p "$XDG_CONFIG_HOME/conveyor" && jq -n --arg n "$2" --arg d "$d" '{accounts: [{name: $n, configDir: $d}]}' > "$XDG_CONFIG_HOME/conveyor/host.json" || fail "the host file"
    jq -cn --arg a "$2" '{card: "c1-7", issue: 7, time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, sha: "", reason: "", step: "worktree", result: "ok", account: $a}' >> "$ST/cards.jsonl"
  fi
  jq -cn --arg of "${5:-build}" '{card: "c1-7", issue: 7, time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, sha: "", reason: "", step: "start", result: "", of: $of}' >> "$ST/cards.jsonl"
  echo "{\"type\":\"system\",\"subtype\":\"init\",\"session_id\":\"$TSID\",\"model\":\"m\"}" > "$w.out"; [ -z "${4:-}" ] || echo "$4" > "$w.out.resumed"
  local i cs=''; for i in ${3:-}; do jq -cn --arg i "$i" '{type: "assistant", message: {id: $i}}' >> "$w.out"; done
  [ -z "${3:-}" ] || { cs="CARD_SETTINGS=$T/$CASE/settings.json; "; jq -cn '{env: {CLAUDE_CODE_PROMPT_CACHE_TTL: "5m"}}' > "$T/$CASE/settings.json"; }
  if [ -n "${1:-}" ]; then d=$d/projects/$(cd "$w" && pwd -P | sed 's/[^A-Za-z0-9]/-/g'); mkdir -p "$d" && printf '%s\n' "$1" > "$d/$TSID.jsonl" || fail "the transcript"; fi
  HOME=$T/$CASE/home fx_in "${cs}stopped c1-7 7"; [ "$RC" = 0 ] || fail "stopped() exited $RC: $(cat "$T/$CASE/run.out")"
}

# R117. Bug it catches: a Claude build that `control stop` ended after its init event and before its first usage
# event had a stopped line with no usage, as stopped() read only its output, not the session's transcript, as a
# session's own line does (transcribed()). The stopped line holds the transcript's usage.
t_transcriptstop() {
  stoprun "$(jq -cn --arg s "$TSID" '{type: "assistant", sessionId: $s, message: {id: "msg_1", model: "claude-sonnet-5-5", usage: {input_tokens: 3, cache_creation_input_tokens: 100, cache_read_input_tokens: 0, output_tokens: 40}}}')"
  [ "$(st 'select(.step == "build") | [.result, .usage, has("unread")]' | jq -c .)" = '["stopped",{"input":3,"write":100,"write1h":0,"read":0,"output":40},false]' ] \
    || fail "the stopped build's line does not hold the transcript's usage: $(st 'select(.step == "build")')"
  [ ! -e "$ST/kept/c1-7/c1-7.build.out" ] || fail "the output of a stopped build priced from its transcript was kept"
}

# Bug it catches: a fix that resumed the build's session warm (<worktree>.out.resumed warm), stopped after its init
# event and before its first answer, had a stopped line of the transcript's usage and requests: the build's answers,
# which the build's own line holds. Its line has no usage of its own yet. The marker is given here; that the real warm
# fix writes it is t_transcriptwarmmark's. The running step is a fix (its start line's of), as a warm resume is.
t_transcriptstopwarm() {
  stoprun "$(jq -cn --arg s "$TSID" '{type: "assistant", sessionId: $s, message: {id: "msg_1", model: "claude-sonnet-5-5", usage: {input_tokens: 3, cache_creation_input_tokens: 100, cache_read_input_tokens: 0, output_tokens: 40}}}')" '' '' warm fix
  [ "$(st 'select(.step == "fix") | [.result, has("usage"), .stats.requests]' | jq -c .)" = '["stopped",false,null]' ] \
    || fail "the stopped warm fix's line took the resumed session's transcript: $(st 'select(.step == "fix")' | jq -c .)"
}
# Bug it catches: a real warm fix (session1() resuming the build's session, warmfix) that did not write
# <worktree>.out.resumed warm while it ran: stopped() then read the build's answers from the transcript as the fix's.
# The resumed claude stub copies the marker as it starts, the moment a stop would read it.
t_transcriptwarmmark() {
  warmfix 60000 "cl \".end -= 100\"; resumed 'cp \"$T/$CASE/cards/c7.out.resumed\" \"\$STUB/resumed-live\"'"
  [[ $(warmcall) == *"--resume b1-2 "* ]] || fail "the fix did not resume the warm build: $(cat "$STUB/sessions")"
  [ "$(cat "$STUB/resumed-live" 2>&1)" = warm ] || fail "a running warm fix's <worktree>.out.resumed is not warm: $(cat "$STUB/resumed-live" 2>&1)"
}

# Bug it catches: stopped() looked for the transcript of a card started on a named account (`control account`) under
# the loop's own account, the default login, as the loop that calls it never takes the card's: the stopped line had
# no usage. The transcript is read from the folder of the account the card's worktree line names.
t_transcriptstopacct() {
  stoprun "$(jq -cn --arg s "$TSID" '{type: "assistant", sessionId: $s, message: {id: "msg_1", model: "claude-sonnet-5-5", usage: {input_tokens: 3, cache_creation_input_tokens: 100, cache_read_input_tokens: 0, output_tokens: 40}}}')" second
  [ "$(st 'select(.step == "build") | [.result, .usage.output]' | jq -c .)" = '["stopped",40]' ] \
    || fail "the stopped build of a card on the account 'second' does not hold its transcript's usage: $(st 'select(.step == "build")')"
}

# R117. Bug it catches: a stopped build with no usage in its output or a transcript lost its output as the card was
# cleaned up, as stopped() wrote its line with no outkeep(), as a session's line has: the output is kept beside the
# card's kept work, so the cause can be read.
t_transcriptstopnone() {
  stoprun
  [ "$(st 'select(.step == "build") | [.result, has("usage")]' | jq -c .)" = '["stopped",false]' ] || fail "the stopped build's line: $(st 'select(.step == "build")')"
  grep -q "\"session_id\":\"$TSID\"" "$ST/kept/c1-7/c1-7.build.out" || fail "the stopped build's output was not kept beside the card's kept work: $(ls -R "$ST/kept" 2>&1)"
}

# A step's prompt-cache misses (cachemisses(), lib/claudelast.sh), called directly. msev: the transcript lines of
# session TSID made of <event>s, each `<id> <time> <cache read> <cache write> [tool]` for an answer (tool: it calls a
# tool) or `user <time> [tool]` (tool: a tool result, else a text). msfix: card c7's worktree, and those lines as the
# transcript in the account folder $T/$CASE/acct. mscall: the output of the step names TSID and the answers <ids>, it
# ran under the cache time <ttl> (the card settings'), and $T/$CASE/run.out holds what cachemisses() gives for <agent>.
msfix() { # [event...]
  local w=$T/$CASE/cards/c7 d
  setup '[]'; mkdir -p "$w"; d=$T/$CASE/acct/projects/$(cd "$w" && pwd -P | sed 's/[^A-Za-z0-9]/-/g'); mkdir -p "$d"
  msev "$@" > "$d/$TSID.jsonl" || fail "the transcript fixture"
}
msev() { # [event...]
  printf '%s\n' "$@" | jq -cR --arg s "$TSID" 'split(" ") as $f | ("2026-12-01T" + $f[1] + ".250Z") as $ts
    | if $f[0] == "user" then {type: "user", sessionId: $s, timestamp: $ts, message: {role: "user",
        content: [if $f[2] == "tool" then {type: "tool_result", tool_use_id: "t1", content: "ok"} else {type: "text", text: "a background run ended"} end]}}
      else {type: "assistant", sessionId: $s, timestamp: $ts, message: {id: $f[0], model: "claude-opus-5-5",
        content: [if $f[4] == "tool" then {type: "tool_use", id: "t1", name: "Bash", input: {}} else {type: "text", text: "ok"} end],
        usage: {input_tokens: 2, cache_read_input_tokens: ($f[2] | tonumber), cache_creation_input_tokens: ($f[3] | tonumber), output_tokens: 10}}} end'
}
mscall() { # <agent> <ttl> [id...]
  local a=$1 w=$T/$CASE/cards/c7; jq -cn --arg t "$2" '{env: {CLAUDE_CODE_PROMPT_CACHE_TTL: $t}}' > "$T/$CASE/settings.json"; shift 2
  { echo "{\"type\":\"system\",\"subtype\":\"init\",\"session_id\":\"$TSID\"}"; for i in "$@"; do jq -cn --arg i "$i" '{type: "assistant", message: {id: $i}}'; done; } > "$w.out"
  fx_in "CARD_SETTINGS=$T/$CASE/settings.json; cachemisses '{\"model\":\"m\"}' '$w.out' '$w' '$T/$CASE/acct' '$a'"
  [ "$RC" = 0 ] || fail "cachemisses() for $a exited $RC: $(cat "$T/$CASE/run.out")"
}
MSNONE='{"n":0,"tokens":0}'
# D1. Bug it catches: a request that wrote its whole prompt again after a 6-minute tool call, past the 5m cache
# time, was not recorded: the step's line had no misses, or counted it under another cause or with other tokens.
t_missestool() {
  msfix 'a1 10:00:00 0 1000 tool' 'user 10:06:00 tool' 'a2 10:06:02 0 1200' 'a2 10:06:03 0 1200'
  mscall claude 5m a1 a2
  [ "$(jq -cS .misses "$T/$CASE/run.out")" = "{\"prefix\":$MSNONE,\"tool\":{\"n\":1,\"tokens\":1200},\"wait\":$MSNONE}" ] \
    || fail "a 6-minute tool call (transcript a1 at 10:00:00 with a tool call, its result at 10:06:00, a2 at 10:06:02) under 5m gave: $(cat "$T/$CASE/run.out")"
}
# D2. Bug it catches: a prompt start that changed 1 minute after the request before was not counted as prefix, or a
# 6-minute gap with no tool result in it was not counted as wait; or a miss of an earlier step of the same session (a1,
# a wait miss 10 minutes after a0, neither of which the output names) was counted on this step's line, or a hit (a4)
# was counted at all.
t_missesprefixwait() {
  msfix 'a0 09:50:00 0 900' 'a1 10:00:00 0 1000' 'a2 10:01:00 500 700' 'user 10:07:00' 'a3 10:07:00 0 1300' 'a4 10:07:30 1300 50'
  mscall claude 5m a2 a3 a4
  [ "$(jq -cS .misses "$T/$CASE/run.out")" = "{\"prefix\":{\"n\":1,\"tokens\":700},\"tool\":$MSNONE,\"wait\":{\"n\":1,\"tokens\":1300}}" ] \
    || fail "a2 (cache read 500 of 1000, 1 minute after a1) and a3 (6 minutes after a2, a user text between) under 5m gave: $(cat "$T/$CASE/run.out")"
}
# D3. Bug it catches: a misses field on the line of a Codex or OpenCode step, of a step with no transcript or whose
# output names no answer, or of one whose cache time cannot be read, all of which cachemisses() must leave as they are.
t_missesnone() {
  msfix 'a1 10:00:00 0 1000 tool' 'user 10:06:00 tool' 'a2 10:06:02 0 1200'
  local a; for a in codex opencode; do
    mscall "$a" 5m a1 a2; [ "$(cat "$T/$CASE/run.out")" = '{"model":"m"}' ] || fail "a $a step got: $(cat "$T/$CASE/run.out")"
  done
  mscall claude 5m; [ "$(cat "$T/$CASE/run.out")" = '{"model":"m"}' ] || fail "a step whose output names no answer got: $(cat "$T/$CASE/run.out")"
  mscall claude forever a1 a2; [ "$(cat "$T/$CASE/run.out")" = '{"model":"m"}' ] || fail "a step with cache time 'forever' got: $(cat "$T/$CASE/run.out")"
  rm -f "$T/$CASE/acct/projects/"*/"$TSID.jsonl"
  mscall claude 5m a1 a2; [ "$(cat "$T/$CASE/run.out")" = '{"model":"m"}' ] || fail "a step with no transcript got: $(cat "$T/$CASE/run.out")"
}
# Bugs it catches: a build step's fields, as session() gives them to the card's build line, had no misses (session1()
# did not call cachemisses()), or only the last try's: the model API refused the first try after a tool miss (a1, its
# output is replaced by the next try's), and the resumed try then missed after a wait (a2). The step has both.
t_missesretried() {
  setup '[]'; tune '.tunables.apiPause = 0.02'; fx_wt : b.txt one
  msev 'a0 10:00:00 0 1000 tool' 'user 10:06:00 tool' 'a1 10:06:02 0 1200' > "$STUB/ms1" && msev 'a2 10:20:00 0 1300' > "$STUB/ms2" || fail "the transcript fixtures"
  jq -cn '{env: {CLAUDE_CODE_PROMPT_CACHE_TTL: "5m"}}' > "$T/$CASE/settings.json"
  # Each try adds its part to the session's transcript and prints its answer: the first is refused, the second succeeds.
  cat > "$STUB/build" <<EOF
d=\${CLAUDE_CONFIG_DIR:-\$HOME/.claude}/projects/\$(pwd -P | sed 's/[^A-Za-z0-9]/-/g'); mkdir -p "\$d"; n=\$(cat "\$STUB/tries" 2>/dev/null || echo 1)
echo \$((n + 1)) > "\$STUB/tries"; cat "\$STUB/ms\$n" >> "\$d/$TSID.jsonl"
echo '{"type":"system","subtype":"init","session_id":"$TSID"}'
jq -cn --arg i "a\$n" '{type: "assistant", session_id: "$TSID", message: {id: \$i, model: "claude-opus-5-5", content: [{type: "text", text: "ok"}]}}'
u='"usage":{"input_tokens":3,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":1}'
[ "\$n" != 1 ] || { echo "{\"type\":\"result\",\"is_error\":true,\"result\":\"Failed to authenticate. API Error: 403 Attention Required! | Cloudflare\",\$u}"; exit 1; }
echo two >> a.txt; echo "{\"type\":\"result\",\"subtype\":\"success\",\"is_error\":false,\"session_id\":\"$TSID\",\"result\":\"done\",\$u}"; exit 0
EOF
  fx_in "export HOME=$T/$CASE/home CARD_SETTINGS=$T/$CASE/settings.json; session \"\$FXWT\" 'Build the issue.' > '$STUB/fields'; echo \"rc=\$?\""
  [ "$(tail -n 1 "$T/$CASE/run.out")" = rc=0 ] && [ "$(cat "$STUB/tries")" = 3 ] || fail "the build did not run twice and succeed: $(cat "$T/$CASE/run.out")"
  [ "$(jq -cS .misses "$STUB/fields")" = "{\"prefix\":$MSNONE,\"tool\":{\"n\":1,\"tokens\":1200},\"wait\":{\"n\":1,\"tokens\":1300}}" ] \
    || fail "a build refused after a tool miss (a1) and resumed to a wait miss (a2), under 5m, gave: $(cat "$STUB/fields")"
}
# Bug it catches: a Claude build stopped by `control stop` after its second answer (a2) wrote its prompt again past
# the 5m cache time after a 6-minute tool call had a stopped line with no misses, as stopped() never read them
# (cachemisses()), though a build that ends on its own has them.
t_missesstop() {
  stoprun "$(msev 'a1 10:00:00 0 1000 tool' 'user 10:06:00 tool' 'a2 10:06:02 0 1200')" '' 'a1 a2'
  [ "$(st 'select(.step == "build") | [.result, .misses.tool, .misses.wait]' | jq -c .)" = "[\"stopped\",{\"n\":1,\"tokens\":1200},$MSNONE]" ] \
    || fail "a build stopped after a1 (tool call), its result 6 minutes later and a2 (cache write 1200), under 5m, gave: $(st 'select(.step == "build")')"
}
# Card c7's build (session(), in the background as the loop runs it) stopped by `control stop` (stopped(), called as
# the loop calls it) in its second try, after that try wrote its init event and before it wrote an answer (with
# <when> early: before it wrote its init event, its output still empty). The first
# try writes a tool miss (a1, cache write 1200, 6 minutes after a0's tool call, under 5m) to the transcript, names a1
# in its output and then ends as <first try's end> says: refused (the model API answers 429) or stalled (no output
# for `stuck` seconds). FIFOs, not a poll, hold the second try until stopped() has written its line. With <when>
# answered, the second try answers once (a2, one request reading 80000 from the cache) before the stop.
msstoptry() { # <first try's end: refused or stalled> [<when>: early or answered]
  setup '[]'; tune '.tunables.apiPause = 0.02 | .tunables.stuck = 2 | .tunables.reviewPause = 1'; fx_wt : b.txt one
  msev 'a0 10:00:00 0 1000 tool' 'user 10:06:00 tool' 'a1 10:06:02 0 1200 tool' > "$STUB/ms1" && mkfifo "$STUB/up" "$STUB/go" || fail "the fixtures"
  jq -cn '{env: {CLAUDE_CODE_PROMPT_CACHE_TTL: "5m"}}' > "$T/$CASE/settings.json"; echo "$1" > "$STUB/end"; echo "${2:-}" > "$STUB/at"
  jq -cn '{card: "c7", issue: 7, time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, sha: "", reason: "", step: "start", result: "", of: "build"}' >> "$ST/cards.jsonl"
  cat > "$STUB/build" <<EOF
n=\$(cat "\$STUB/tries" 2>/dev/null || echo 1); echo \$((n + 1)) > "\$STUB/tries"
hold() { exec 4<> "\$STUB/go"; echo up > "\$STUB/up"; read -r -t 60 _ <&4; }
[ "\$n" = 1 ] || [ "\$(cat "\$STUB/at")" != early ] || hold
echo '{"type":"system","subtype":"init","session_id":"$TSID"}'
if [ "\$n" = 1 ]; then
  d=\${CLAUDE_CONFIG_DIR:-\$HOME/.claude}/projects/\$(pwd -P | sed 's/[^A-Za-z0-9]/-/g'); mkdir -p "\$d" && cat "\$STUB/ms1" >> "\$d/$TSID.jsonl"
  echo '{"type":"assistant","session_id":"$TSID","message":{"id":"a1","model":"claude-opus-5-5","content":[{"type":"text","text":"ok"}]}}'
  [ "\$(cat "\$STUB/end")" = refused ] || exec sleep 60 # sleep: a stalled try, which the engine ends after stuck seconds with no output
  echo '{"type":"result","is_error":true,"result":"API Error: 429 {\"type\":\"error\",\"error\":{\"type\":\"rate_limit_error\",\"message\":\"Rate limited\"}}"}'; exit 1
fi
[ "\$(cat "\$STUB/at")" != answered ] || echo '{"type":"assistant","session_id":"$TSID","message":{"id":"a2","model":"claude-opus-5-5","usage":{"input_tokens":1,"cache_creation_input_tokens":0,"cache_read_input_tokens":80000,"output_tokens":1},"content":[{"type":"text","text":"ok"}]}}'
[ "\$(cat "\$STUB/at")" = early ] || hold
echo two >> a.txt; echo '{"type":"result","subtype":"success","is_error":false,"session_id":"$TSID","result":"done","usage":{"input_tokens":3,"output_tokens":1}}'
EOF
  fx_in "export HOME=$T/$CASE/home CARD_SETTINGS=$T/$CASE/settings.json; session \"\$FXWT\" 'Build the issue.' > /dev/null & p=\$!
    read -r -t 60 _ <> '$STUB/up' || echo 'the second try never began'; stopped c7 7; echo go > '$STUB/go'; wait \$p"
  [ "$(cat "$STUB/tries")" = 3 ] || fail "the build did not run a second try after its first was $1: $(cat "$T/$CASE/run.out")"
  [ "$(st 'select(.step == "build") | [.result, .misses]' | jq -cS .)" = "[\"stopped\",{\"prefix\":$MSNONE,\"tool\":{\"n\":1,\"tokens\":1200},\"wait\":$MSNONE}]" ] \
    || fail "a build whose first try missed (a1: tool, 1200 under 5m) and was $1, stopped in its second try $([ "${2:-}" = early ] && echo before || echo after) its init event, gave: $(st 'select(.step == "build")')"
}
# Bug it catches: stopped() read the misses of the try running at the stop alone (the output names only its answers),
# so a build the model API refused (429) after a miss, stopped as its retry began, had a stopped line with no misses.
t_missesstopapi() { msstoptry refused; }
# Bug it catches: the same, for a build stopped as the try after a stall began. Also: that stop, before the retry's
# first answer, counted the first try's two requests twice: once from the transcript of the resumed session, which
# stopped() reads (transcribed()), and again from <worktree>.out.tried.
t_missesstopstall() {
  msstoptry stalled
  [ "$(st 'select(.step == "build") | .stats.requests')" = 2 ] || fail "a build stopped in its stall retry before an answer gave requests $(st 'select(.step == "build") | .stats.requests'), want 2 (a0 and a1)"
}
# Bug it catches: a build the model API refused (429) after a miss, stopped as its retry began but before that retry
# wrote its init event (its output emptied, the miss kept in <worktree>.out.tried), had no stopped line at all, as
# stopped() found no output to read and returned.
t_missesstopearly() { msstoptry refused early; }
# Bug it catches: a build stopped in its stall retry after that retry's one request (a2, 80000 read) had a stopped
# line of that request alone: session1() kept only the misses of the earlier try in <worktree>.out.tried, so the
# first try's requests and their read bands were lost. The line counts both tries' requests, band by band: the first
# try's two (a0 and a1 of its transcript, under 50K each) and a2.
t_reqsstopstall() {
  local want='[3,{"gt150k":{"n":0,"read":0},"k50to150k":{"n":1,"read":80000},"lt50k":{"n":2,"read":0}}]'
  msstoptry stalled answered
  [ "$(st 'select(.step == "build") | .stats | [.requests, .readBands]' | jq -cS .)" = "$want" ] \
    || fail "a build stopped in its stall retry after a2 gave [requests, readBands] $(st 'select(.step == "build") | .stats | [.requests, .readBands]' | jq -cS .), want $want"
}
# Bug it catches: a build whose first try missed on m-y and was refused, then switched to m-x (`control model` in the
# retry's wait) and stopped, had a stopped line with m-y's misses and m-x as its one model, so `history misses` priced
# them at m-x; the cost of misses of tries on two models must be null. Misses of tries on one model stay priced. The
# earlier tries are folded as session1() writes <worktree>.out.tried and stopped() adds it to the stopped line.
t_missesmodels() {
  local u='"usage":{"input":1,"write":900,"write1h":0,"read":5,"output":2}' o='{"n":1,"tokens":1000000}' out want
  setup '[]'
  tune '.prices["m-x"] = {input: 2, output: 4, cacheRead: 0.2} | .prices["m-y"] = {input: 4, output: 8, cacheRead: 0.4}'
  printf '%s\n' "{\"model\":\"m-y\",$u,\"misses\":{\"prefix\":$MSNONE,\"tool\":$o,\"wait\":$MSNONE}}" > "$T/$CASE/try1" \
    && printf '%s\n' "{\"model\":\"m-x\",$u,\"misses\":{\"prefix\":$MSNONE,\"tool\":$o,\"wait\":$MSNONE}}" > "$T/$CASE/try2" \
    && printf '%s\n' "{\"card\":\"c1\",\"issue\":1,\"step\":\"build\",\"result\":\"stopped\",\"time\":\"2026-11-29T01:00:00Z\",\"model\":\"m-x\",$u}" > "$T/$CASE/line" \
    || fail 'the fixtures'
  fx_in "for n in 1 2; do jq -cn --slurpfile a '$T/$CASE/try'\$n \"\$TRYFOLD\"' {} | addmisses(\$a[0]) | select(.misses)' > '$T/$CASE/tried'
    jq -c --slurpfile p '$T/$CASE/tried' \"\$TRYFOLD\"' addmisses(\$p[0]) | .time = \"2026-11-29T0\(.missModels | length):00:00Z\"' '$T/$CASE/line'; done"
  [ "$(jq -c .missModels "$T/$CASE/run.out" | tr '\n' ' ')" = '["m-x","m-y"] ["m-x"] ' ] \
    || fail "the stopped m-x line with an earlier try's misses on m-y, then on m-x, did not name the models of the misses: $(cat "$T/$CASE/run.out")"
  jq -c . "$T/$CASE/run.out" >> "$ST/cards.jsonl" || fail "the folded lines: $(cat "$T/$CASE/run.out")"
  out=$(loop history misses c1) || fail "history misses c1 exited non-zero: $out"
  want='[{"time":"2026-11-29T01:00:00Z","usd":2.5},{"time":"2026-11-29T02:00:00Z","usd":null}]'
  jq -e --argjson w "$want" '[.steps[] | {time, usd: .misses.tool.usd}] == $w' <<<"$out" > /dev/null \
    || fail "history misses must price the misses of tries on m-x alone (2.5) and give null for those of tries on m-x and m-y: $out"
}
# Bug it catches: a stalled try's misses, or those of a session that asked the owner, were left off the step's line
# when BOTHTRIES (lib/review.sh) folded that try into the next; or a fold of tries with no misses made one up.
t_missesfold() {
  setup '[]'; local o='{"n":1,"tokens":5}' z='{"n":0,"tokens":0}'
  fx_in "jq -cS --argjson f '{\"reason\":\"r\",\"spent\":{\"misses\":{\"tool\":$o,\"wait\":$z,\"prefix\":$z}}}' \"\$BOTHTRIES | .misses\" <<<'{\"misses\":{\"tool\":$o,\"wait\":$o,\"prefix\":$z}}'
    jq -cS --argjson f '{\"reason\":\"r\",\"spent\":{\"misses\":{\"tool\":$o,\"wait\":$z,\"prefix\":$z}}}' \"\$BOTHTRIES | .misses\" <<<'{}'
    jq -cS --argjson f '{\"reason\":\"r\",\"spent\":{}}' \"\$BOTHTRIES | has(\\\"misses\\\")\" <<<'{}'"
  [ "$(cat "$T/$CASE/run.out")" = "{\"prefix\":$z,\"tool\":{\"n\":2,\"tokens\":10},\"wait\":$o}
{\"prefix\":$z,\"tool\":$o,\"wait\":$z}
false" ] || fail "BOTHTRIES of a first try with a tool miss into a try with a tool and a wait miss, into one with none, and of two with none, gave: $(cat "$T/$CASE/run.out")"
}
# Bug it catches: both folds of a step's tries (BOTHTRIES of a mutation resume, a stall or a review retry, and
# APIFOLD) added the earlier try's sec but kept the last try's stats.apiSec alone, so perf_pipe() counted the earlier
# try's model time as Hooks & tools: a 60 s try with 50 s of API time and a 10 s one with 8 s read 8 s and 62 s, not 58
# and 12. And: a 60 s try that stalled with no apiSec, folded into one with 8 s, recorded 68 s of API time, its wall time
# taken as measured model time (perf_ai() model speed, perf_pipe() AI wait). And then (bug): such a fold dropped the
# measured 8 s, so perf_pipe() read 70 s of AI wait and no Hooks & tools, though the 10 s try spent 2 s on them. The
# seconds of a try with no apiSec are the line's apiLessSec, whichever try it is, in neither reading; two with none give
# none; a try with no seconds adds 0. perf_ai() reads no model speed from a line with apiLessSec.
t_apisecfold() {
  setup '[]'; local e='{"sec":60,"stats":{"apiSec":50}}' l='{"step":"build","sec":10,"tokens":{"claude":5,"codex":0},"usage":{"output":1},"stats":{"apiSec":8}}' line out
  fx_in "jq -c --argjson f '{\"reason\":\"r\",\"spent\":$e}' \"\$BOTHTRIES\" <<<'$l'; jq -c --argjson p '$e' \"\$APIFOLD\" <<<'$l'
    jq -c --argjson f '{\"reason\":\"stalled\",\"spent\":{\"sec\":60}}' \"\$BOTHTRIES\" <<<'$l'; jq -c --argjson p '$e' \"\$APIFOLD\" <<<'{\"sec\":10}'
    jq -c --argjson p '{\"sec\":60}' \"\$APIFOLD\" <<<'{\"sec\":10}'; jq -c --argjson p '{\"sec\":0}' \"\$APIFOLD\" <<<'$l'"
  [ "$(sed -n '3,$p' "$T/$CASE/run.out" | jq -c '[.stats.apiSec, .stats.apiLessSec]' | tr '\n' ' ')" = '[8,60] [50,10] [null,null] [8,null] ' ] \
    || fail "BOTHTRIES of a stalled 60 s try with no apiSec into one with 8 s, APIFOLD of a try with 50 s into a 10 s one with none, of two with none, and of a 0 s try with none into one with 8 s, gave [apiSec, apiLessSec] (want [8,60] [50,10] [null,null] [8,null]): $(cat "$T/$CASE/run.out")"
  for line in 1:58,12 2:58,12 3:8,2; do
    out=$(sed -n "${line%:*}p" "$T/$CASE/run.out" | jq -c '{card: "c1", time: "2026-12-01T00:10:00Z"} + .' \
      | perffn Linux "$T/$CASE" perf_pipe 2026-12-01T00:00:00Z null null null | jq -c '[.wallSec.aiWait, .wallSec.hooksTools]')
    [ "$out" = "[${line#*:}]" ] || fail "perf_pipe() of the folded line ${line%:*} ($(sed -n "${line%:*}p" "$T/$CASE/run.out")) gave [AI wait, Hooks & tools] $out, want [${line#*:}]"
  done
  echo '[]' > "$T/$CASE/streams"
  out=$(sed -n 3p "$T/$CASE/run.out" | jq -c '{card: "c1", time: "2026-12-01T00:10:00Z"} + .' | perffn Linux "$T/$CASE" perf_ai 2026-12-01T00:00:00Z "$T/$CASE/streams" | jq -c '.claude.outputTokPerSec')
  [ "$out" = null ] || fail "perf_ai() read a model speed $out from a line with apiLessSec (a stalled try's tokens over the other's API time): $(sed -n 3p "$T/$CASE/run.out")"
}
# Bug it catches: the record check (pylib/schema.py) did not know misses, so a Claude step's line that held it was set
# aside and the step was gone from the card's records. A whole misses passes; a cause missing, a cause with no tokens,
# a text count or one that is not an object is refused.
t_missescheck() {
  local b='{"card":"c1","issue":1,"reason":"","result":"ok","sha":"","step":"build","time":"2026-11-01T00:00:00Z","tokens":{"claude":1,"codex":0}' o='{"n":1,"tokens":5}' bad
  bad=$(printf '%s\n' "$b,\"misses\":{\"tool\":$o,\"wait\":$o,\"prefix\":$o}}" "$b,\"misses\":{\"tool\":$o,\"wait\":$o}}" "$b,\"misses\":{\"tool\":{\"n\":1},\"wait\":$o,\"prefix\":$o}}" \
    "$b,\"misses\":{\"tool\":{\"n\":\"1\",\"tokens\":5},\"wait\":$o,\"prefix\":$o}}" "$b,\"misses\":[]}" | checkrecs) || fail "the record check did not run"
  [ "$(cut -f1 <<<"$bad" | tr '\n' ' ')" = '2 3 4 5 ' ] || fail "the check does not pass a whole misses (line 1) and refuse lines 2 to 5; it refused: $bad"
}

# `conveyor.sh history misses [<card>]` (missdetail(), lib/claudelast.sh), run as the command on card lines. The pack
# prices m-x at $2 input ($2.50 a million 5-minute writes, $4 a million 1-hour ones) and m-y at $4 ($5 a million). c1:
# its build (5-minute writes, live); its review (1-hour writes only), in the retried file as `retry` leaves it; a fix
# that asked for m-x and ran on m-y (its stats); a fix that two models ran; a rebase that wrote at both cache times; a
# build that failed on m-y and blocked the card (its fields under spent); and a line with no misses. c2's build is of
# 11 days ago, c3's fix is on a model with no price, and c5's 400 builds of today have no misses (their 1,200 prices
# are more than one argument can hold).
# Bugs it catches: the command not run by `history misses`; a step's causes not printed each with its count, tokens and
# cost; a 1-hour write priced as a 5-minute one; a cost guessed for a step that wrote at both cache times; the steps
# not oldest first; a line `retry` moved out left out; a failed step's misses on its blocked line left out; a step
# priced at the model it asked for, not the one that ran it; a step that two models ran priced at one of them; a line
# with no misses listed; a card's line from another card listed; the sum with no card id counting a line older than 7
# days, or giving a cost for a cause one of whose steps has no price (it is not known), or no cost for a cause whose only
# unpriced step wrote no tokens for it (that costs $0 at any price), or failing on a week of many steps.
t_missesdetail() {
  local z='{"n":0,"tokens":0}' u='"usage":{"input":1,"write":900,"write1h":0,"read":5,"output":2}' m='{"input":1,"write":900,"read":5,"output":2}' want out
  setup '[]'
  tune '.prices["m-x"] = {input: 2, output: 4, cacheRead: 0.2} | .prices["m-y"] = {input: 4, output: 8, cacheRead: 0.4}'
  jq -c . >> "$ST/cards.jsonl" <<EOF
{"card":"c1","issue":1,"step":"build","time":"2026-11-28T00:00:00Z","model":"m-x",$u,"misses":{"prefix":$z,"tool":{"n":1,"tokens":1000000},"wait":{"n":2,"tokens":200000}}}
{"card":"c1","issue":1,"step":"test","time":"2026-11-28T01:00:00Z"}
{"card":"c2","issue":2,"step":"build","time":"2026-11-20T00:00:00Z","model":"m-x",$u,"misses":{"prefix":{"n":4,"tokens":40},"tool":$z,"wait":$z}}
{"card":"c1","issue":1,"step":"fix","time":"2026-11-29T12:00:00Z","model":"m-x",$u,"stats":{"byModel":{"m-y":$m}},"misses":{"prefix":$z,"tool":{"n":1,"tokens":100000},"wait":$z}}
{"card":"c1","issue":1,"step":"fix","time":"2026-11-29T18:00:00Z","model":"m-x",$u,"stats":{"byModel":{"m-x":$m,"m-y":$m}},"misses":{"prefix":$z,"tool":$z,"wait":{"n":1,"tokens":10}}}
{"card":"c1","issue":1,"step":"rebase","time":"2026-11-29T20:00:00Z","model":"m-x","usage":{"input":1,"write":900,"write1h":900,"read":5,"output":2},"misses":{"prefix":$z,"tool":$z,"wait":{"n":1,"tokens":20}}}
{"card":"c1","issue":1,"step":"blocked","time":"2026-11-29T22:00:00Z","result":"blocked","spent":{"step":"build","model":"m-y",$u,"misses":{"prefix":$z,"tool":{"n":1,"tokens":200000},"wait":$z}}}
{"card":"c3","issue":3,"step":"fix","time":"2026-11-30T00:00:00Z","model":"no-such-model",$u,"misses":{"prefix":$z,"tool":$z,"wait":{"n":1,"tokens":100}}}
EOF
  jq -cn "{card: \"c5\", issue: 5, step: \"build\", time: \"2026-11-30T01:00:00Z\", model: \"m-x\", $u, misses: {prefix: $z, tool: $z, wait: $z}} | range(400) as \$i | ." >> "$ST/cards.jsonl"
  jq -c . >> "$ST/retried.jsonl" <<EOF
{"card":"c1","issue":1,"step":"review","time":"2026-11-29T00:00:00Z","model":"m-x","usage":{"input":1,"write":0,"write1h":700,"read":5,"output":2},"misses":{"prefix":{"n":1,"tokens":500000},"tool":$z,"wait":$z}}
EOF
  out=$(loop history misses c1) || fail "history misses c1 exited non-zero: $out"
  want='{"card":"c1","steps":[{"step":"build","time":"2026-11-28T00:00:00Z","model":"m-x","misses":{"prefix":{"n":0,"tokens":0,"usd":0},"tool":{"n":1,"tokens":1000000,"usd":2.5},"wait":{"n":2,"tokens":200000,"usd":0.5}}},
    {"step":"review","time":"2026-11-29T00:00:00Z","model":"m-x","misses":{"prefix":{"n":1,"tokens":500000,"usd":2},"tool":{"n":0,"tokens":0,"usd":0},"wait":{"n":0,"tokens":0,"usd":0}}},
    {"step":"fix","time":"2026-11-29T12:00:00Z","model":"m-x","misses":{"prefix":{"n":0,"tokens":0,"usd":0},"tool":{"n":1,"tokens":100000,"usd":0.5},"wait":{"n":0,"tokens":0,"usd":0}}},
    {"step":"fix","time":"2026-11-29T18:00:00Z","model":"m-x","misses":{"prefix":{"n":0,"tokens":0,"usd":0},"tool":{"n":0,"tokens":0,"usd":0},"wait":{"n":1,"tokens":10,"usd":null}}},
    {"step":"rebase","time":"2026-11-29T20:00:00Z","model":"m-x","misses":{"prefix":{"n":0,"tokens":0,"usd":0},"tool":{"n":0,"tokens":0,"usd":0},"wait":{"n":1,"tokens":20,"usd":null}}},
    {"step":"build","time":"2026-11-29T22:00:00Z","model":"m-y","misses":{"prefix":{"n":0,"tokens":0,"usd":0},"tool":{"n":1,"tokens":200000,"usd":1},"wait":{"n":0,"tokens":0,"usd":0}}}]}'
  jq -e --argjson w "$want" '. == $w' <<<"$out" > /dev/null || fail "history misses c1 did not print each step's three causes with count, tokens and cost: $out"
  out=$(loop history misses c9) && [ "$out" = '{"card":"c9","steps":[]}' ] || fail "history misses of a card with no lines is not an empty list: $out"
  out=$(CONVEYOR_NOW=1796083200 loop history misses) || fail "history misses with no card exited non-zero: $out"
  want='{"since":"2026-11-24T00:00:00Z","cards":3,"misses":{"prefix":{"n":1,"tokens":500000,"usd":2},"tool":{"n":3,"tokens":1300000,"usd":4},"wait":{"n":5,"tokens":200130,"usd":null}}}'
  jq -e --argjson w "$want" '. == $w' <<<"$out" > /dev/null || fail "history misses with no card did not sum each cause over the last 7 days: $out"
}

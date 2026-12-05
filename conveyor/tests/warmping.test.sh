#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the keep-warm ping (keepwarm(), warmping(), warmstop(), warmon() and warmoff(), lib/claudelast.sh): from
# the build's end through the checks before the review, and while a card's review and judge run, the card's last Claude session, one a fix would resume, gets one short --resume request
# once it has been idle FIXWARMPING seconds, at most twice a review, so the fix after the review still resumes it.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/warmfix.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/records.sh" # usdline()
. "$(dirname "${BASH_SOURCE[0]}")/helpers/serena.sh" # serenacase, SERENAWT

# Puts a claude before the shared stub (moved to $STUB/claude.shared, which answers every other call) that answers a
# keep-warm ping, a call that resumes a session for one turn with the builder's --disallowedTools (warmping()): its
# arguments are added to $STUB/pings (its --settings value to $STUB/pingsettings, its --disallowedTools value to
# $STUB/pingtools, its --mcp-config value to $STUB/pingmcp and its route, ANTHROPIC_BASE_URL or subscription, to
# $STUB/pingroutes), it
# signals the case's event pinged when that pipe is made (ev_pipe, tests/lib.sh), and it answers as that session, in a
# stream: one answer of context 60043 (60000 of it a cache read) and its result; with $STUB/claude-ping-miss, the same
# answer with no cache read (all 60040 a cache write: the cache had gone cold); with $STUB/claude-ping-lost, the error
# of a session the CLI does not find (no turns); with $STUB/claude-ping-events, the events that file holds.
pingstub() {
  mv "$STUB/claude" "$STUB/claude.shared" || return 1
  # stub: the shared claude answers a call with no tools as no session (no session id, no usage); a ping resumes one
  cat > "$STUB/claude" <<'EOF' || return 1
#!/usr/bin/env bash
[[ " $* " == *" --max-turns 1 "* && " $* " == *" --resume "* && " $* " == *" --disallowedTools "* ]] || exec "$STUB/claude.shared" "$@"
cat > /dev/null; echo "$*" >> "$STUB/pings"; echo "${ANTHROPIC_BASE_URL:-subscription}" >> "$STUB/pingroutes"; ev=${STUB%/*}/ev/pinged; [ ! -p "$ev" ] || echo pinged > "$ev"
id='' p=''; for a in "$@"; do [ "$p" != --resume ] || id=$a; [ "$p" != --settings ] || printf '%s\n' "$a" >> "$STUB/pingsettings"
  [ "$p" != --disallowedTools ] || printf '%s\n' "$a" >> "$STUB/pingtools"; [ "$p" != --mcp-config ] || printf '%s\n' "$a" >> "$STUB/pingmcp"; p=$a; done
[ ! -f "$STUB/claude-ping-lost" ] || { jq -cn --arg id "$id" '{type: "result", is_error: true, subtype: "error_during_execution", num_turns: 0, session_id: $id}'; exit 1; }
[ ! -f "$STUB/claude-ping-events" ] || exec cat "$STUB/claude-ping-events"
rd=60000 wr=40; [ ! -f "$STUB/claude-ping-miss" ] || { rd=0; wr=60040; }
jq -cn --arg id "$id" --argjson rd "$rd" --argjson wr "$wr" '{input_tokens: 3, cache_read_input_tokens: $rd, cache_creation_input_tokens: $wr, output_tokens: 1} as $u
  | {type: "system", subtype: "init", session_id: $id}, {type: "assistant", session_id: $id, message: {id: "msg-ping", model: "m", usage: $u}},
    {type: "result", is_error: false, subtype: "success", result: "OK", num_turns: 1, session_id: $id, usage: $u}'
EOF
  chmod +x "$STUB/claude"
}

# Bug it catches: a review that ran past FIXWARMPING left the build's session to go cold, so the fix after the review
# started fresh (no ping, or a ping whose answer read 60000 of the session's cache that did not move .end); or the ping was not one --resume of that session with
# --max-turns 1 and the build's tools, ran more than once, left its files, or its usage was not on the card's records; or
# cardreview() did not start the ping while its review ran, or did not end and record it before the next step; or the
# ping loaded the card's hooks (a Stop hook that runs the project's lint again); or spent() (cardsteps(), the view
# steps of pylib.views) left the warm line out of the card's dollars. The build ended 250 s
# before the review (FIXWARMPING 240: the ping is due at once). The real cardreview() runs one review pass on a staged
# change; its review session waits until the ping has begun (the event pinged, which the claude stub signals), and
# the pass stops after the judge (minor(), the next call): only cardreview() itself starts and ends the ping. The fix
# starts 50 s after the ping, 300 s after the build, past FIXRESUMEAGE: only the end the ping wrote lets it resume
# (t_warmfixlate in stall.test.sh: a fix 300 s after the build starts fresh).
t_warmpingresume() {
  WARMREC=1 warmfix 60000 "$(declare -f ev_pipe ev_wait pingstub); declare -gA EV_FD=()"'
    pingstub || exit 8
    jq -n "{hooks: {Stop: [{hooks: [{type: \"command\", command: \"lint-again\"}]}]}, permissions: {allow: [\"Bash\", \"Edit\"], defaultMode: \"bypassPermissions\", additionalDirectories: [\"/\"], deny: [\"Read(**/package-lock.json)\", \"Read(**/.env)\"], ask: [\"WebFetch\", \"WebSearch\"]}}" > "$w.settings" || exit 8
    FIXWARMPING=240; cl ".end -= 250"; jq .end "$w.claudelast" > "$T/$CASE/end0"; ev_pipe pinged || exit 8
    echo warm > "$w/a.txt" && git -C "$w" add -A || exit 8
    ( c=c7 n=7 wt=$w br="" sprompt="" sf="" sk="" pk="" pt="" ps="" mode="" kept="" grown=1 fin="" pretold="" refix="" fixtree="" vmode="" rounds=0 rv=$REVIEW prv="" pass=1 go=end
      issue=$(jq -c ".[0]" "$STUB/issues.json")
      redbrief() { :; }; trialflag() { :; }; lintgate() { return 0; }; began() { :; }
      reviewed() { ev_wait pinged || return 9; echo "{\"model\":\"m\",\"usage\":{\"input\":7,\"output\":1},\"sec\":9}"; }
      judged() { printf "%s\n" "$5"; }
      minor() { exit 0; }
      cardreview; echo "cardreview ended before its judge" >&2; exit 9 ) || exit 9
    jq -c "{end, ctx}" "$w.claudelast" > "$T/$CASE/after"; ls -d "$w".warm* > "$T/$CASE/left" 2>/dev/null
    cardsteps c7 > "$T/$CASE/steps" || exit 10
    cl ".end -= 50"'
  jq -e 'map(.step) == ["warm"]' "$T/$CASE/steps" > /dev/null || fail "cardsteps c7 does not price the warm line: $(cat "$T/$CASE/steps")"
  jq -e '.disableAllHooks == true' "$STUB/pingsettings" > /dev/null \
    || fail "the ping on a card whose settings hold a Stop hook did not turn all hooks off (disableAllHooks): $(cat "$STUB/pingsettings" 2>&1)"
  # With the card's guards off, a ping whose settings still allow Bash and Edit could run them unguarded (git checkout of a
  # tracked file); one that dropped the card's deny or ask rules could read a file the card denies (package-lock.json).
  # Two rules in each list: a ping that kept only the first of each passed with one.
  jq -e '.permissions == {deny: ["Read(**/package-lock.json)", "Read(**/.env)"], ask: ["WebFetch", "WebSearch"]}' "$STUB/pingsettings" > /dev/null && [[ " $(cat "$STUB/pings") " == *" --permission-mode default "* ]] \
    || fail "the ping on a card whose settings allow Bash and Edit in bypassPermissions (with additionalDirectories), deny Read(**/package-lock.json) and Read(**/.env) and ask WebFetch and WebSearch did not keep only all the deny and ask rules, or did not run in --permission-mode default: settings $(cat "$STUB/pingsettings" 2>&1), pings $(cat "$STUB/pings" 2>&1)"
  # A build with no Serena: a ping that added an MCP server would have other tools than the session, and miss its cache.
  [ ! -e "$STUB/pingmcp" ] && [[ " $(cat "$STUB/pings") " != *" --mcp-config "* ]] \
    || fail "the ping after a build with no Serena (record mcp null) passed --mcp-config: $(cat "$STUB/pings" 2>&1)"
  [ -s "$STUB/pings" ] && [ "$(wc -l < "$STUB/pings")" = 1 ] && [[ " $(cat "$STUB/pings") " == *" --resume b1-2 "* ]] \
    && [[ " $(cat "$STUB/pings") " == *" --max-turns 1 "* ]] && [[ " $(cat "$STUB/pings") " != *" --tools "* ]] \
    && [ "$(cat "$STUB/pingtools")" = "$(sed -n '1s/.* --disallowedTools \([^ ]*\) .*/\1/p' "$STUB/sessions")" ] \
    || fail "a review past FIXWARMPING 240 on a build session ended 250 s before did not run one ping claude --resume b1-2 --max-turns 1 with the build's --disallowedTools and no --tools: build $(head -n 1 "$STUB/sessions"), pings $(cat "$STUB/pings" 2>&1)"
  jq -e --argjson e0 "$(cat "$T/$CASE/end0")" '.end >= $e0 + 250 and .ctx == 60043' "$T/$CASE/after" > /dev/null \
    || fail "after the ping, <worktree>.claudelast's end (before: $(cat "$T/$CASE/end0")) did not move to the ping's time, or its ctx to the ping's answer's 60043: $(cat "$T/$CASE/after")"
  [ ! -s "$T/$CASE/left" ] || fail "warmstop() left the ping's files: $(cat "$T/$CASE/left")"
  jq -c 'select(.card == "c7" and .step == "warm")' "$ST/cards.jsonl" > "$T/$CASE/warmrec"
  [ "$(wc -l < "$T/$CASE/warmrec")" = 1 ] && jq -e '.result == "ok" and (.model | type == "string" and . != "") and .tokens.claude > 0 and (.usage | type) == "object"' "$T/$CASE/warmrec" > /dev/null \
    || fail "warmstop c7 7 <worktree> <pid> did not record one warm line, result ok, with the ping's model, tokens and usage: $(cat "$T/$CASE/warmrec")"
  # Bug caught: the warm line had no time of the ping's end, so the Board drew the ping at the end of the review.
  jq -e '(.pingedAt | type == "string" and test("Z$")) and (.pingedAt | fromdate) <= (.time | fromdate)' "$T/$CASE/warmrec" > /dev/null \
    || fail "warmstop c7 7 <worktree> <pid> recorded a warm line with no pingedAt at or before its time: $(cat "$T/$CASE/warmrec")"
  recok "$T/$CASE/warmrec" "warmstop()"
  [[ $(warmcall) == *"--resume b1-2 "* ]] || fail "the fix 50 s after the ping (300 s after the build) did not resume the pinged session: $(cat "$STUB/sessions")"
  [ "$(jq -c '[.resumedFix, .resumeLost]' "$T/$CASE/fix")" = '[true,null]' ] || fail "the fix after the ping has no resumedFix true: $(cat "$T/$CASE/fix")"
  warmrecok
}

# Bug it catches: keepwarm() pinged a session no fix resumes, or pinged with the pings off: a context at FIXRESUMECTX
# (or over it, or not read), an OpenCode, Codex or agy session, FIXWARMPING 0 (or not set), a session past
# FIXRESUMEAGE, a missing record or a file of two records, or a record whose tools are not on record (no disallowed,
# an empty one, an mcp that is not an object or null, no proxyNow: a ping with other tools or on another route misses
# the session's cache). Each record ended 250 s ago, so a ping would be due at once
# (FIXWARMPING 240): a keepwarm() that is wrong pings before any wait. The last try, an eligible record, must ping once
# and then stop, as the context its ping answered with is at FIXRESUMECTX: a stub that took no ping would pass the others.
t_warmpingnone() {
  setup "[$(issue 7 2026-01-01)]"; pingstub || fail "the ping stub could not be put in $STUB"
  fx_in "$(cat <<'EOF'
    w=$T/$CASE/wt; mkdir -p "$w"
    r() { jq -cn --argjson e "$((EPOCHSECONDS - 250))" "{id: \"b1-2\", agent: \"claude\", end: \$e, ctx: 60000, compacted: false, model: \"m\", account: \"\", step: \"build\", told: \"\", disallowed: \"Agent\", mcp: null, proxyNow: false} | $1"; }
    try() { # <label> <FIXWARMPING> <the record file's text, - for none>
      rm -f "$w.claudelast" "$STUB/pings"; [ "$3" = - ] || printf '%s\n' "$3" > "$w.claudelast"
      FIXWARMPING=$2 keepwarm "$w"; echo "$1: $(cat "$STUB/pings" 2>/dev/null | wc -l)"
    }
    try "ctx at FIXRESUMECTX" 240 "$(r '.ctx = 120000')"
    try "ctx over FIXRESUMECTX" 240 "$(r '.ctx = 500000')"
    try "ctx null" 240 "$(r '.ctx = null')"
    try opencode 240 "$(r '.agent = "opencode"')"
    try codex 240 "$(r '.agent = "codex"')"
    try antigravity 240 "$(r '.agent = "antigravity"')"
    try "FIXWARMPING 0" 0 "$(r .)"
    try "FIXWARMPING empty" "" "$(r .)"
    try "past FIXRESUMEAGE" 240 "$(r '.end -= 50')"
    try "no record" 240 -
    try "two records" 240 "$(r .)"$'\n'"$(r .)"
    try "no tools on record" 240 "$(r 'del(.disallowed)')"
    try "disallowed empty" 240 "$(r '.disallowed = ""')"
    try "mcp not an object" 240 "$(r '.mcp = "x"')"
    try "no route on record" 240 "$(r 'del(.proxyNow)')"
    # The ping's answer (context 60043) leaves the session at FIXRESUMECTX 60001, so keepwarm() ends after it, not 240 s on.
    FIXRESUMECTX=60001 try eligible 240 "$(r .)"
EOF
)"
  [ "$RC" = 0 ] || fail "the keepwarm() tries exited $RC: $(cat "$T/$CASE/run.out")"
  local want
  want=$(printf '%s: 0\n' "ctx at FIXRESUMECTX" "ctx over FIXRESUMECTX" "ctx null" opencode codex antigravity "FIXWARMPING 0" "FIXWARMPING empty" \
    "past FIXRESUMEAGE" "no record" "two records" "no tools on record" "disallowed empty" "mcp not an object" "no route on record"; echo "eligible: 1")
  [ "$(grep -E '^[a-zA-Z].*: [0-9]+$' "$T/$CASE/run.out")" = "$want" ] \
    || fail "keepwarm <worktree> pinged where no fix resumes, or did not ping an eligible session (each try: its pings): $(cat "$T/$CASE/run.out")"
}

# Bug it catches: keepwarm() pinged more than twice in one review, or only once: with FIXWARMPING 1, the second ping is
# due 1 s after the first, and a third would be due 1 s after that. Each ping is recorded as its own warm line.
t_warmpingtwice() {
  setup "[$(issue 7 2026-01-01)]"; pingstub || fail "the ping stub could not be put in $STUB"
  fx_in "$(cat <<'EOF'
    w=$T/$CASE/wt; mkdir -p "$w"
    jq -cn --argjson e "$((EPOCHSECONDS - 250))" '{id: "b1-2", agent: "claude", end: $e, ctx: 60000, compacted: false, model: "m", account: "", step: "build", told: "", disallowed: "Agent", mcp: null, proxyNow: false}' > "$w.claudelast"
    FIXWARMPING=1; keepwarm "$w" & kwp=$!; wait "$kwp"; warmstop c7 7 "$w" "$kwp"
EOF
)"
  [ "$RC" = 0 ] || fail "keepwarm() exited $RC: $(cat "$T/$CASE/run.out")"
  [ "$(wc -l < "$STUB/pings")" = 2 ] || fail "keepwarm <worktree> with FIXWARMPING 1 did not ping exactly twice: $(cat "$STUB/pings")"
  jq -c 'select(.card == "c7" and .step == "warm")' "$ST/cards.jsonl" > "$T/$CASE/warmrec"
  [ "$(jq -r .result "$T/$CASE/warmrec" | tr '\n' ' ')" = 'ok ok ' ] || fail "the two pings were not recorded as two warm lines, result ok: $(cat "$T/$CASE/warmrec")"
  recok "$T/$CASE/warmrec" "warmstop()"
}

# Bug it catches: a ping the CLI found no session for moved .end (the fix would then resume a lost session), was not
# recorded as a failed warm line with its reason, or was tried again in the same review.
t_warmpinglost() {
  setup "[$(issue 7 2026-01-01)]"; pingstub || fail "the ping stub could not be put in $STUB"; : > "$STUB/claude-ping-lost"
  fx_in "$(cat <<'EOF'
    w=$T/$CASE/wt; mkdir -p "$w"
    jq -cn --argjson e "$((EPOCHSECONDS - 250))" '{id: "b1-2", agent: "claude", end: $e, ctx: 60000, compacted: false, model: "m", account: "", step: "build", told: "", disallowed: "Agent", mcp: null, proxyNow: false}' > "$w.claudelast"
    cp "$w.claudelast" "$T/$CASE/before"
    FIXWARMPING=1; keepwarm "$w" & kwp=$!; wait "$kwp"; warmstop c7 7 "$w" "$kwp"
    spent c7 7 > "$T/$CASE/spent" || exit 3
EOF
)"
  [ "$RC" = 0 ] || fail "keepwarm() exited $RC: $(cat "$T/$CASE/run.out")"
  [ "$(wc -l < "$STUB/pings")" = 1 ] || fail "keepwarm <worktree> pinged again after a ping that found no session: $(cat "$STUB/pings")"
  # A failed ping with no usage reached no model: a total it left unpriced (null) would turn the dollar limits off (usdstop()).
  jq -e '.card == 0' "$T/$CASE/spent" > /dev/null || fail "spent c7 7, after one ping that found no session (no usage), is no priced 0: $(cat "$T/$CASE/spent")"
  cmp -s "$T/$CASE/before" "$T/$CASE/wt.claudelast" || fail "a ping that found no session changed <worktree>.claudelast: $(cat "$T/$CASE/wt.claudelast")"
  jq -c 'select(.card == "c7" and .step == "warm")' "$ST/cards.jsonl" > "$T/$CASE/warmrec"
  [ "$(wc -l < "$T/$CASE/warmrec")" = 1 ] && jq -e '.result == "failed" and (.reason | length > 0)' "$T/$CASE/warmrec" > /dev/null \
    || fail "a ping that found no session was not recorded as one warm line, result failed, with its reason: $(cat "$T/$CASE/warmrec")"
  recok "$T/$CASE/warmrec" "warmstop()"
}

# Bug it catches: a ping whose answer read none of the session's cache (cache_read_input_tokens 0, the whole context
# a cache write: the cache had gone cold) moved .end as if it kept the cache warm, so the fix resumed a cold session
# past FIXRESUMEAGE; or it was recorded ok, or with no reason; or keepwarm() pinged again, paying a second full write.
# FIXWARMPING 1: a second ping would be due 1 s after the first.
t_warmpingmiss() {
  setup "[$(issue 7 2026-01-01)]"; pingstub || fail "the ping stub could not be put in $STUB"; : > "$STUB/claude-ping-miss"
  fx_in "$(cat <<'EOF'
    w=$T/$CASE/wt; mkdir -p "$w"
    jq -cn --argjson e "$((EPOCHSECONDS - 250))" '{id: "b1-2", agent: "claude", end: $e, ctx: 60000, compacted: false, model: "m", account: "", step: "build", told: "", disallowed: "Agent", mcp: null, proxyNow: false}' > "$w.claudelast"
    cp "$w.claudelast" "$T/$CASE/before"
    FIXWARMPING=1; keepwarm "$w" & kwp=$!; wait "$kwp"; warmstop c7 7 "$w" "$kwp"
EOF
)"
  [ "$RC" = 0 ] || fail "keepwarm() exited $RC: $(cat "$T/$CASE/run.out")"
  [ "$(wc -l < "$STUB/pings")" = 1 ] || fail "keepwarm <worktree> with FIXWARMPING 1 pinged again after a ping that read no cache (cache read 0, write 60040): $(cat "$STUB/pings")"
  cmp -s "$T/$CASE/before" "$T/$CASE/wt.claudelast" || fail "a ping that read no cache (cache read 0, write 60040) changed <worktree>.claudelast: before $(cat "$T/$CASE/before"), after $(cat "$T/$CASE/wt.claudelast")"
  jq -c 'select(.card == "c7" and .step == "warm")' "$ST/cards.jsonl" > "$T/$CASE/warmrec"
  [ "$(wc -l < "$T/$CASE/warmrec")" = 1 ] && jq -e '.result == "failed" and (.reason | test("cache"))' "$T/$CASE/warmrec" > /dev/null \
    || fail "a ping that read no cache (cache read 0, write 60040) was not recorded as one warm line, result failed, with a reason that names the cache: $(cat "$T/$CASE/warmrec")"
  recok "$T/$CASE/warmrec" "warmstop()"
}

# Bug it catches: warmping() took the cache read from the result's usage, not the last answer's: here each result's
# usage says the opposite of the answers (the stub's own fixtures copy one into the other, so they cannot tell). Odd
# data: an answer with no usage, or an empty one, is no cache read; of two answers, the last one decides (a stale first
# answer that read the cache does not). Each try must keep <worktree>.claudelast as it was unless the ping is ok (its result gives no
# modelUsage, so a failed ping has no session totals to record: t_warmfixbymodelcold).
t_warmpingusage() {
  setup "[$(issue 7 2026-01-01)]"; pingstub || fail "the ping stub could not be put in $STUB"
  fx_in "$(cat <<'EOF'
    w=$T/$CASE/wt; mkdir -p "$w"
    u() { jq -cn --argjson rd "$1" '{input_tokens: 3, cache_read_input_tokens: $rd, cache_creation_input_tokens: (60040 - $rd), output_tokens: 1}'; }
    try() { # <label> <the result's usage> <each answer's message usage, - for none>...
      local l=$1 r=$2 a; shift 2
      { jq -cn '{type: "system", subtype: "init", session_id: "b1-2"}'
        for a in "$@"; do jq -cn --arg a "$a" '{type: "assistant", session_id: "b1-2", message: ({id: "msg-ping", model: "m"} + if $a == "-" then {} else {usage: ($a | fromjson)} end)}'; done
        jq -cn --argjson u "$r" '{type: "result", is_error: false, subtype: "success", result: "OK", num_turns: 1, session_id: "b1-2", usage: $u}'; } > "$STUB/claude-ping-events"
      jq -cn --argjson e "$((EPOCHSECONDS - 250))" '{id: "b1-2", agent: "claude", end: $e, ctx: 60000, compacted: false, model: "m", account: "", step: "build", told: "", disallowed: "Agent", mcp: null, proxyNow: false}' > "$w.claudelast"
      cp "$w.claudelast" "$T/$CASE/before"; rm -f "$w.warm" "$w.warm.out"
      if warmping "$w"; then a=ok; else a=failed; fi
      cmp -s "$T/$CASE/before" "$w.claudelast" && echo "$l: $a, kept" || echo "$l: $a, $(jq -c .ctx "$w.claudelast")"
    }
    try "answer hit, result miss" "$(u 0)" "$(u 60000)"
    try "answer miss, result hit" "$(u 60000)" "$(u 0)"
    try "answer with no usage" "$(u 60000)" -
    try "answer with empty usage" "$(u 60000)" '{}'
    try "stale hit, last miss" "$(u 60000)" "$(u 60000)" "$(u 0)"
    try "stale miss, last hit" "$(u 0)" "$(u 0)" "$(u 60000)"
EOF
)"
  [ "$RC" = 0 ] || fail "the warmping() tries exited $RC: $(cat "$T/$CASE/run.out")"
  local want
  want=$(printf '%s\n' "answer hit, result miss: ok, 60043" "answer miss, result hit: failed, kept" "answer with no usage: failed, kept" \
    "answer with empty usage: failed, kept" "stale hit, last miss: failed, kept" "stale miss, last hit: ok, 60043")
  [ "$(grep -E '^[a-z].*: (ok|failed), ' "$T/$CASE/run.out")" = "$want" ] \
    || fail "warmping <worktree> did not take the cache read of the last answer alone (each try: its result, the record kept or its new ctx): $(cat "$T/$CASE/run.out")"
}

# Bug it catches: the ping resumed the session with other tools than the build had (--tools "", no --disallowedTools,
# or no Serena), so it missed the session's prompt cache, as the tools are part of its key; or it ran on the route of
# the reviewer whose review it runs beside, not the builder's, or on the subscription after a build that ran through
# the builder's fallback proxy. The build runs with the rule Serena on build, through the fallback proxy of the
# builder's role (PROXY_NOW=1, as session() reruns session1() after a failed login; the reviewer's role is the
# subscription); its <worktree>.mcp.json is then removed, as a judge's serenaargs() can remove it, so only the record
# can give the ping its Serena; warmping() runs where PROXY_ROLE is reviewer and PROXY_NOW is not set, as in a review.
t_warmpingtools() {
  serenacase '["build"]' serena; pingstub || fail "the ping stub could not be put in $STUB"; buildstream 60000
  tune '.models.claudeProxy = {baseUrl: "http://192.0.2.1:4141", roles: {builder: "fallback", reviewer: "subscription"}}'
  fx_in "$SERENAWT"' && echo "{}" > "$w.settings" && PROXY_NOW=1 session1 "$w" brief build > /dev/null || exit 3
    jq -c . "$w.mcp.json" > "$T/$CASE/mcp" && rm -f "$w.mcp.json" || exit 4
    PROXY_ROLE=reviewer warmping "$w"'
  [ "$RC" = 0 ] || fail "session1 <worktree> brief build, then warmping <worktree>, exited $RC: $(cat "$T/$CASE/run.out")"
  local b; b=$(sed -n '1s/.* --disallowedTools \([^ ]*\) .*/\1/p' "$STUB/sessions")
  [[ $b == *",mcp__serena__"* ]] || fail "the build with the rule Serena on build was not refused Serena's write tools: $(head -n 1 "$STUB/sessions")"
  [ "$(cat "$STUB/pingtools" 2>&1)" = "$b" ] && [[ " $(cat "$STUB/pings") " != *" --tools "* ]] \
    || fail "warmping <worktree> after a build with Serena did not pass the build's --disallowedTools $b, or passed --tools: $(cat "$STUB/pings" 2>&1)"
  jq -e --slurpfile w "$T/$CASE/mcp" '. == $w[0] and (.mcpServers | keys) == ["serena"]' "$STUB/pingmcp" > /dev/null 2>&1 \
    || fail "warmping <worktree> after a build with Serena did not pass the build's MCP config $(cat "$T/$CASE/mcp") as --mcp-config: $(cat "$STUB/pingmcp" 2>&1)"
  [ "$(cat "$STUB/pingroutes")" = http://192.0.2.1:4141 ] \
    || fail "warmping <worktree>, run where PROXY_ROLE is reviewer (subscription) and PROXY_NOW is not set, after a build through the builder's fallback proxy, did not take the build's route: $(cat "$STUB/pingroutes")"
}

# Bug it catches: warmping() took its route from the fallback proxy the pack configures, or from a PROXY_NOW set where
# it runs, not from the build's record: a build that ran on the subscription was pinged through the fallback proxy,
# which misses the session's cache. The builder's role has a fallback proxy, the build runs with PROXY_NOW not set, and
# warmping() runs where PROXY_NOW is 1.
t_warmpingsubscription() {
  serenacase '[]'; pingstub || fail "the ping stub could not be put in $STUB"; buildstream 60000
  tune '.models.claudeProxy = {baseUrl: "http://192.0.2.1:4141", roles: {builder: "fallback", reviewer: "subscription"}}'
  fx_in "$SERENAWT"' && echo "{}" > "$w.settings" && PROXY_NOW="" session1 "$w" brief build > /dev/null || exit 3
    PROXY_ROLE=builder PROXY_NOW=1 warmping "$w"'
  [ "$RC" = 0 ] || fail "session1 <worktree> brief build, then warmping <worktree>, exited $RC: $(cat "$T/$CASE/run.out")"
  [ "$(cat "$STUB/pingroutes" 2>&1)" = subscription ] \
    || fail "warmping <worktree>, run where PROXY_NOW is 1, after a build on the subscription (PROXY_NOW not set, a builder fallback proxy configured), did not take the subscription: $(cat "$STUB/pingroutes" 2>&1)"
}

# Bug it catches: the warm line's pingedAt was not the ping's end, so the Board drew the ping's bar after it ended:
# warmping() took the time after it read the ping's output (a read that crosses a second), or warmstop() wrote the
# record's own time (after the judge) there. The clock is a plain EPOCHSECONDS at 1800000000 that each jq call of
# warmping()'s own shell moves 5 s on (its first one reads the ping's output), and warmstop() records the line now.
t_warmpingendtime() {
  serenacase '[]'; pingstub || fail "the ping stub could not be put in $STUB"; buildstream 60000
  fx_in "$SERENAWT"' && echo "{}" > "$w.settings" && session1 "$w" brief build > /dev/null || exit 3
    unset EPOCHSECONDS; EPOCHSECONDS=1800000000; jq() { EPOCHSECONDS=$((EPOCHSECONDS + 5)); command jq "$@"; }
    warmping "$w" || exit 4; unset -f jq; : & p=$!; wait "$p"; warmstop c7 7 "$w" "$p"'
  [ "$RC" = 0 ] || fail "session1 <worktree> brief build, then warmping <worktree> and warmstop c7 7 <worktree> <pid>, exited $RC: $(cat "$T/$CASE/run.out")"
  jq -c 'select(.card == "c7" and .step == "warm")' "$ST/cards.jsonl" > "$T/$CASE/warmrec"
  [ "$(wc -l < "$T/$CASE/warmrec")" = 1 ] && jq -e '.pingedAt == "2027-01-15T08:00:00Z" and .sec == 0 and .time != .pingedAt' "$T/$CASE/warmrec" > /dev/null \
    || fail "warmping <worktree> on a ping that ended at 1800000000 (2027-01-15T08:00:00Z), its output read 5 s later, then warmstop c7 7 <worktree> <pid>, did not record one warm line with pingedAt the ping's end and sec 0: $(cat "$T/$CASE/warmrec")"
}

# Bug it catches: spent() (SPEND of pylib/views.py) left the dollars of a keep-warm ping out of the card's and the issue's totals, so the dollar limits
# (usdstop()) did not see them; or priced a ping with no usage, which reached no model. c7: a $5 build, two answered
# pings ($2 and $1) and one with no usage; c8, the issue's retried card, one $1 ping.
t_warmpingspent() {
  setup "[$(issue 7 2026-01-01)]"
  usdline c7 7 build 5; usdline c7 7 warm 2; usdline c7 7 warm 1; usdline c8 7 warm 1
  jq -cn --arg repo "${R##*/}" '{card:"c7",issue:7,step:"warm",time:"2026-11-01T00:00:00Z",tokens:{claude:0,codex:0},result:"failed",sha:"",reason:"the ping got no answer",repo:$repo,model:"m",sec:2}' >> "$ST/cards.jsonl"
  fx_in 'spent c7 7'
  [ "$RC" = 0 ] && [ "$(jq -c . "$T/$CASE/run.out")" = '{"card":8,"issue":9}' ] \
    || fail "spent c7 7 <c7: build \$5, warm \$2, warm \$1, warm with no usage; c8: warm \$1> is not {card: 8, issue: 9}, rc $RC: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: the Board's rows (rows(): pylib/rowsview.py) took a warm line, written right before the judge and review lines, as the end of the step before the review: the
# review's time read 0 s and the ping's took the review's 30 s; or the ping's cost was no step of the card; or a failed
# ping with no usage (it reached no model) was a step with no price, which leaves the Board's cost of the card unknown;
# or the card's track (jq/track.jq, and its port pylib/snapshot/track.py) drew a ping with no seconds, as it read the
# took a warm line has none of, not its sec.
t_warmpingrows() {
  setup "[$(issue 7 2026-01-01)]"
  jq -nc 'def g($s; $t; $x): {card: "c1", issue: 7, step: $s, time: "2026-11-01T00:00:\($t)Z", result: "ok", tokens: {claude: 0, codex: 0}, sha: "", reason: "", repo: "r"} + $x;
    g("picked"; "00"; {}), g("build"; "20"; {}), g("warm"; "50"; {result: "failed", model: "m", sec: 2, reason: "the ping got no answer"}),
    g("warm"; "50"; {model: "m", sec: 3, usage: {input: 3, output: 1}}),
    g("judge"; "50"; {of: "review", model: "m", sec: 25}), g("review"; "50"; {result: "NO-GO"})' > "$T/$CASE/rec" || fail "the fixture could not be written"
  fx_in 'rows "$T/$CASE/rec" > "$T/$CASE/rows"'
  [ "$RC" = 0 ] || fail "rows <picked, build, failed warm, warm, judge, review> exited $RC: $(cat "$T/$CASE/run.out")"
  [ "$(jq -c '.[0].steps | map([.step, .sec])' "$T/$CASE/rows")" = '[["build",20],["warm",3],["judge",25],["review",30]]' ] \
    || fail "rows <build at :20, a failed warm with no usage, warm sec 3, judge sec 25 and review at :50> did not give the review its 30 s, the warm step its own 3 s and the failed ping no step: $(jq -c '.[0].steps' "$T/$CASE/rows")"
  local jt pt
  jt=$(jq -c "$(<"$SRC/jq/track.jq")"' .[0] | track(null; null) | [.records[] | select(.name | test("^warm")) | .sec]' "$T/$CASE/rows") \
    || fail "jq/track.jq could not draw the track of the rows: $jt"
  pt=$(python3 -S -c 'import json, sys; sys.path.insert(0, sys.argv[1]); from pylib.snapshot import track
print(json.dumps([r.get("sec") for r in track.track(json.load(open(sys.argv[2]))[0], None, None)["records"] if r["name"].startswith("warm")], separators=(",", ":")))' "$SRC" "$T/$CASE/rows") \
    || fail "pylib/snapshot/track.py could not draw the track of the rows: $pt"
  [ "$jt" = '[2,3]' ] && [ "$pt" = '[2,3]' ] \
    || fail "the track of the rows <a failed warm sec 2, a warm sec 3> did not show each ping's own seconds: jq $jt, Python $pt"
}

# Bug it catches: rows() (pylib/rowsview.py) took a warm line as
# the card's last step (l) or as the end of the step before the review: a card whose last line is a ping read as
# picked, not at its fix, or its review's seconds moved to the ping. The same card with and without its warm lines
# gives one stage, one step and one review time.
t_warmpingstage() {
  setup "[$(issue 7 2026-01-01)]"
  jq -nc 'def g($s; $t; $x): {card: "c1", issue: 7, step: $s, time: "2026-11-01T00:00:\($t)Z", result: "ok", tokens: {claude: 0, codex: 0}, sha: "", reason: "", repo: "r"} + $x;
    g("picked"; "00"; {}), g("build"; "20"; {}), g("warm"; "50"; {model: "m", sec: 3, usage: {input: 3, output: 1}}),
    g("judge"; "50"; {of: "review", model: "m", sec: 25}), g("review"; "50"; {result: "NO-GO"}),
    g("warm"; "59"; {model: "m", sec: 4, usage: {input: 2, output: 1}})' > "$T/$CASE/warm" || fail "the fixture could not be written"
  jq -c 'select(.step != "warm")' "$T/$CASE/warm" > "$T/$CASE/cold" || fail "the fixture with no warm line could not be written"
  fx_in 'rows "$T/$CASE/warm" > "$T/$CASE/rows.warm" && rows "$T/$CASE/cold" > "$T/$CASE/rows.cold"'
  [ "$RC" = 0 ] || fail "rows <picked, build, warm, judge, review NO-GO, warm> and the same with no warm line: one exited $RC: $(cat "$T/$CASE/run.out")"
  local q='.[0] | {step, stage, review: [.steps[] | select(.step == "review") | .sec]}' w c
  w=$(jq -c "$q" "$T/$CASE/rows.warm") && c=$(jq -c "$q" "$T/$CASE/rows.cold") || fail "the rows could not be read: $(cat "$T/$CASE/rows.warm" "$T/$CASE/rows.cold")"
  [ "$c" = '{"step":"fix","stage":3,"review":[30]}' ] || fail "rows <picked, build at :20, judge, review NO-GO at :50> with no warm line did not give the fix stage and a 30 s review: $c"
  [ "$w" = "$c" ] || fail "rows <picked, build at :20, warm, judge, review NO-GO at :50, warm at :59> did not give the stage, step and review time of the same card with no warm line: with warm $w, with none $c"
}

# Issue 2881. Bug it catches: a fix that resumed the build's session kept its result's modelUsage, the session's
# totals so far (the build's and the ping's with it), as stats.byModel, so the fix counted the build and the ping
# again. The build's result gives the session's totals on Opus and Haiku, which claudelast() keeps (mu); the real
# warmping() then pings that session (its result: the totals with the ping's, on Opus), and the resumed fix's result
# gives those and its own (read 100 on Opus, 50 on Haiku). The build's output (<worktree>.out) still has the build's
# totals, smaller than the ping's: the fix's line's byModel is its own tokens alone, read 150 in all as its usage, only
# when clbase() takes the record's newer totals; with the build's, Opus has the ping's tokens too. The record then
# keeps the session's new totals for the next resume. Writes the ping's exit status to $T/$CASE/pingrc, the record's
# end (set 60 s back, so a fresh one shows) and ctx before the ping to $T/$CASE/preping, and its end, ctx and Opus
# totals after the ping, before the fix replaces the record, to $T/$CASE/postping.
pingfix() { # <ping usage: input write read output, as JSON> <the ping's Opus totals: input write read output>
  warmfix 60000 "$(declare -f pingstub)"'
    pingstub || exit 8
    mu() { jq -cn --argjson i "$1" --argjson w "$2" --argjson r "$3" --argjson o "$4" "{inputTokens: \$i, cacheCreationInputTokens: \$w, cacheReadInputTokens: \$r, outputTokens: \$o}"; }
    out() { # <message id> <the call usage: input write read output> <the result modelUsage>
      jq -cn --arg id "$1" --argjson u "$2" --argjson m "$3" "{input_tokens: \$u[0], cache_creation_input_tokens: \$u[1], cache_read_input_tokens: \$u[2], output_tokens: \$u[3]} as \$u
        | {type: \"system\", subtype: \"init\", session_id: \"b1-2\"}, {type: \"assistant\", session_id: \"b1-2\", message: {id: \$id, usage: \$u}},
          {type: \"result\", is_error: false, subtype: \"success\", result: \"OK\", session_id: \"b1-2\", num_turns: 1, usage: \$u, modelUsage: \$m}"; }
    hk=$(mu 4 20 500 3)
    out b-m1 "[10,50,1000,5]" "{\"claude-opus-5-5\": $(mu 10 50 1000 5), \"claude-haiku-5-5\": $hk}" > "$w.out"
    claudelast "$w" claude "$(jq -r .model "$w.claudelast")" "$(jq -r .account "$w.claudelast")" build || exit 8
    jq -c .mu "$w.claudelast" > "$T/$CASE/buildmu"
    cl ".end -= 60" && jq -c "{end, ctx}" "$w.claudelast" > "$T/$CASE/preping" || exit 8
    out msg-ping "'"$1"'" "{\"claude-opus-5-5\": $(mu '"$2"'), \"claude-haiku-5-5\": $hk}" > "$STUB/claude-ping-events"
    warmping "$w"; echo $? > "$T/$CASE/pingrc"; rm -f "$STUB/claude-ping-events"
    jq -c "{end, ctx, opus: .mu[\"claude-opus-5-5\"]}" "$w.claudelast" > "$T/$CASE/postping" || exit 8
    out f-m1 "[2,0,150,4]" "{\"claude-opus-5-5\": $(mu '"$2"' | jq -c ".inputTokens += 2 | .cacheReadInputTokens += 100 | .outputTokens += 3"), \"claude-haiku-5-5\": $(mu 4 20 550 4)}" > "$STUB/fixout"
    resumed "cat \"\$STUB/fixout\"; exit 0"
'
  [ "$(wc -l < "$STUB/pings" 2>/dev/null)" = 1 ] || fail "warmping() did not ping the build's session once: $(cat "$STUB/pings" 2>&1)"
  [[ $(warmcall 2) == *"--resume b1-2 "* ]] || fail "the fix did not resume the build's session: $(cat "$STUB/sessions")"
  [ "$(jq -c 'keys' "$T/$CASE/buildmu")" = '["claude-haiku-5-5","claude-opus-5-5"]' ] || fail "claudelast() did not keep the build's totals by model (mu): $(cat "$T/$CASE/buildmu")"
  [ "$(jq -cS '[.usage.read, ([.stats.byModel[].read] | add), (.stats.byModel | map_values({input, write, read, output}))]' "$T/$CASE/fix")" \
    = '[150,150,{"claude-haiku-5-5":{"input":0,"output":1,"read":50,"write":0},"claude-opus-5-5":{"input":2,"output":3,"read":100,"write":0}}]' ] \
    || fail "after a ping of usage $1 (Opus totals $2), the resumed fix's byModel is not its own tokens (read 100 on Opus, 50 on Haiku): $(cat "$T/$CASE/fix")"
  [ "$(jq -c '.mu["claude-opus-5-5"].cacheReadInputTokens' "$T/$CASE/cards/c7.claudelast" 2>&1)" = "$(($(cut -d' ' -f3 <<<"$2") + 100))" ] \
    || fail "after a ping of Opus totals $2, the record does not keep the session's totals after the fix (Opus read 100 more): $(cat "$T/$CASE/cards/c7.claudelast" 2>&1)"
}
# Issue 2881, E2. Bug it catches: clbase() took the build's totals in <worktree>.out over the newer ones a ping that
# kept the session warm (read 600 on Opus) wrote to the record, so the fix counted the ping again.
t_warmfixbymodel() {
  pingfix '[3,40,600,1]' '13 90 1600 6'
  [ "$(cat "$T/$CASE/pingrc")" = 0 ] || fail "warmping() of a warm session (read 600) failed: $(cat "$T/$CASE/run.out")"
}
# Issue 2881, E1. Bug it catches: a ping that found the cache cold (read 0, write 600 on Opus) failed and left the
# record's totals as the build's, yet a fix within FIXRESUMEAGE still resumes the session, so it counted the ping's
# writes again. And a failed ping that saved its totals (mu) wrote a fresh end or its own ctx too, so a fix resumed
# a session whose cache had gone cold.
t_warmfixbymodelcold() {
  pingfix '[3,600,0,1]' '13 650 1000 6'
  [ "$(cat "$T/$CASE/pingrc")" = 1 ] || fail "warmping() of a ping that read no cache (write 600) did not fail: $(cat "$T/$CASE/run.out")"
  local pre post
  pre=$(cat "$T/$CASE/preping") && post=$(cat "$T/$CASE/postping") || fail "the record before or after the ping was not read: $(cat "$T/$CASE/run.out")"
  [ "$(jq -c '{end, ctx}' <<<"$post")" = "$pre" ] \
    || fail "warmping() of a ping that read no cache changed the record's end or ctx: before $pre, after $post"
  [ "$(jq -c '.opus | [.cacheCreationInputTokens, .cacheReadInputTokens]' <<<"$post")" = '[650,1000]' ] \
    || fail "warmping() of a ping that read no cache did not save its result's Opus totals (write 650, read 1000) as mu: $post"
}

# Issue 2881. Bug it catches: a warm ping's line kept its result's modelUsage, the session's totals so far, as
# stats.byModel (a ping of 600 tokens read counted as the build's 1600), and a ping that kept the session warm did not
# move the record's totals (mu), so the fix after it would count the ping again.
t_warmpingbymodel() {
  setup "[$(issue 7 2026-01-01)]"; pingstub || fail "the ping stub could not be put in $STUB"
  fx_in "$(cat <<'EOF'
    w=$T/$CASE/wt; mkdir -p "$w"
    mu() { jq -cn --argjson i "$1" --argjson w "$2" --argjson r "$3" --argjson o "$4" '{"claude-opus-5-5": {inputTokens: $i, cacheCreationInputTokens: $w, cacheReadInputTokens: $r, outputTokens: $o}}'; }
    jq -cn --argjson m "$(mu 13 90 1600 6)" '{input_tokens: 3, cache_creation_input_tokens: 40, cache_read_input_tokens: 600, output_tokens: 1} as $u
      | {type: "system", subtype: "init", session_id: "b1-2"}, {type: "assistant", session_id: "b1-2", message: {id: "msg-ping", usage: $u}},
        {type: "result", is_error: false, subtype: "success", result: "OK", num_turns: 1, session_id: "b1-2", usage: $u, modelUsage: $m}' > "$STUB/claude-ping-events"
    jq -cn --argjson e "$((EPOCHSECONDS - 250))" --argjson mu "$(mu 10 50 1000 5)" '{id: "b1-2", agent: "claude", end: $e, ctx: 60000, compacted: false, model: "m", account: "", step: "build", told: "", disallowed: "Agent", mcp: null, proxyNow: false, mu: $mu}' > "$w.claudelast"
    warmping "$w" || exit 4
    jq -c '.stats.byModel | map_values({input, write, read, output})' "$w.warm" > "$T/$CASE/bm"
    jq -c '.mu["claude-opus-5-5"].cacheReadInputTokens' "$w.claudelast" > "$T/$CASE/mu"
EOF
)"
  [ "$RC" = 0 ] || fail "warmping() of a warm session exited $RC: $(cat "$T/$CASE/run.out")"
  [ "$(cat "$T/$CASE/bm")" = '{"claude-opus-5-5":{"input":3,"write":40,"read":600,"output":1}}' ] \
    || fail "the ping's byModel is not its own tokens (input 3, write 40, read 600, output 1): $(cat "$T/$CASE/bm")"
  [ "$(cat "$T/$CASE/mu")" = 1600 ] || fail "the ping did not move the record's totals to its result's (read 1600): $(cat "$T/$CASE/mu")"
}

# Issue 2928. Bug it catches: claudelast() stamped end when the CLI exited, after a Stop hook that ran its lint 120 s
# past the last answer, so the cache looked 120 s fresher than it was and the ping at FIXWARMPING 240 came 360 s after
# the cache was last written, past its 5-minute TTL. Each stream is one session on the fix seat's model and account:
# - skew: two answers (200 s and 120 s ago, the last at .500 of its second) and an API error note (<synthetic>) 5 s
#   ago: end is the last answer's second, and the ping is due 240 - 120 = 120 s on (warmdue());
# - none: an answer with no timestamp: end is now (the run's clock), as it was;
# - future: an answer stamped an hour on: end is now, never later.
t_warmpingstopskew() {
  setup "[$(issue 7 2026-01-01)]"
  fx_in "$(cat <<'EOF'
    w=$T/$CASE/wt; mkdir -p "$w"; s=$(seat fix) && r=$(seatroute "$(jq -r .agent <<<"$s")" "$(jq -r .model <<<"$s")") || exit 3
    { read -r m; read -r a; } <<<"$r"
    at() { [ "$1" = - ] && echo null || jq -cn --argjson t "$((EPOCHSECONDS + $1))" '$t | todate | .[0:19] + ".500Z"'; }
    say() { jq -cn --argjson t "$(at "$1")" --arg m "$2" '{type: "assistant", session_id: "b1-2", message: {model: $m, usage: {input_tokens: 3, cache_read_input_tokens: 60000, cache_creation_input_tokens: 40}}} + if $t == null then {} else {timestamp: $t} end'; }
    try() { # <label> <assistant events, a line each: seconds from now (- for no timestamp) and model>
      local l=$1 n; shift; rm -f "$w.claudelast"
      { echo '{"type":"system","subtype":"init","session_id":"b1-2"}'; for e in "$@"; do say $e; done; } > "$w.out"
      n=$EPOCHSECONDS; claudelast "$w" claude "$m" "$a" build || exit 4
      echo "$l: $(( $(jq .end "$w.claudelast") - n )) due $(FIXWARMPING=240 warmdue "$w" || echo none)"
    }
    try skew "-200 m" "-120 m" "-5 <synthetic>"
    try none "- m"
    try future "3600 m"
EOF
)"
  [ "$RC" = 0 ] || fail "claudelast() on the three streams exited $RC: $(cat "$T/$CASE/run.out")"
  # The skew answer is stamped at .500 of its second (end 120 s back, or 121 when the clock crossed a second since the
  # stream was written); the due time follows end; none and future read now (0 s back, or 1 crossing a second).
  grep -qxE 'skew: -12[01] due 1(19|20|21)' "$T/$CASE/run.out" \
    || fail "claudelast() on a stream whose last real answer was 120 s ago and a <synthetic> note 5 s ago did not stamp end from that answer, due in 120 s: $(cat "$T/$CASE/run.out")"
  grep -qxE 'none: -?[01] due 2(39|40)' "$T/$CASE/run.out" && grep -qxE 'future: -?[01] due 2(39|40)' "$T/$CASE/run.out" \
    || fail "claudelast() on an answer with no timestamp, or one stamped an hour on, did not stamp end now: $(cat "$T/$CASE/run.out")"
}

# Issue 2928. Bug it catches: warmdue() pinged a warm session that the review fix does not resume (fixcanresume()), as
# the fix seat runs another model or account, so the ping's dollars bought nothing. Each record is eligible on every other
# count (it ended 250 s ago, FIXWARMPING 240); only the one on the fix seat's model and account may ping, once (its ping's
# context, 60043, is at FIXRESUMECTX 60001).
t_warmpingseat() {
  setup "[$(issue 7 2026-01-01)]"; pingstub || fail "the ping stub could not be put in $STUB"
  fx_in "$(cat <<'EOF'
    w=$T/$CASE/wt; mkdir -p "$w"; s=$(seat fix) && r=$(seatroute "$(jq -r .agent <<<"$s")" "$(jq -r .model <<<"$s")") || exit 3
    { read -r m; read -r a; } <<<"$r"
    try() { # <label> <jq filter on the record>
      rm -f "$STUB/pings"; jq -cn --argjson e "$((EPOCHSECONDS - 250))" --arg m "$m" --arg a "$a" "{id: \"b1-2\", agent: \"claude\", end: \$e, ctx: 60000, compacted: false, model: \$m, account: \$a, step: \"build\", told: \"\", disallowed: \"Agent\", mcp: null, proxyNow: false} | $2" > "$w.claudelast"
      FIXRESUMECTX=60001 FIXWARMPING=240 keepwarm "$w"; echo "$1: $(cat "$STUB/pings" 2>/dev/null | wc -l)"
    }
    try "other model" '.model += "-other"'
    try "other account" '.account = "/elsewhere"'
    try "fix seat" .
EOF
)"
  [ "$RC" = 0 ] || fail "the keepwarm() tries exited $RC: $(cat "$T/$CASE/run.out")"
  [ "$(grep -E '^[a-z].*: [0-9]+$' "$T/$CASE/run.out")" = "$(printf '%s\n' 'other model: 0' 'other account: 0' 'fix seat: 1')" ] \
    || fail "keepwarm <worktree> pinged a session the fix seat does not resume, or did not ping one it does (each try: its pings): $(cat "$T/$CASE/run.out")"
}

# Bug it catches (#2930): keepwarm() started only with the review session (cardreview()), so the checks before it
# (bugproofed(), lintgate(), growcheck(), pretest()) ran with no ping; or a repair session among them (here the bug
# check's rebuild, BUGBUILD) started while the ping still ran (began() did not end and join it): two writers of
# <worktree>.claudelast; or no ping ran again after that repair, so the checks after it went cold. The real
# cardbuild() runs a bug card (its sessions and the Done-when, docs and project checks stubbed; the real checked()):
# its first bug check fails, so the real rebuild runs, and its second holds. Each bug check must find a live
# keepwarm() in kwp that pings (the event pinged); the rebuild's session must find the first one ended (its process
# gone, kwp empty); the first ping's warm line must come before the rebuild's start line; and no <worktree>.warm file
# is left once the second ping is ended (warmoff).
t_warmprebuild() {
  warmfix 60000 "$(declare -f ev_pipe ev_wait pingstub); declare -gA EV_FD=()"'
    pingstub || exit 8; FIXWARMPING=240; cl ".end -= 250"; ev_pipe pinged || exit 8; p="" k=0
    c=c7 n=7 wt=$w br="" mode="" from="" sf="" more="" sprompt="" rep="" plan=0 kwp="" go=end issue=$(jq -c --arg t "$TYPE" ".[0] | .labels = [{name: \$t}]" "$STUB/issues.json")
    dwallgone() { return 1; }; keptrep() { rep=""; }; bugfirst() { return 1; }; surveytimes() { :; }; startbrief() { :; }; depsback() { :; }
    planneed() { echo 0; }; redbrief() { :; }; mockupshots() { :; }; willcheck() { :; }; willsplit() { wct=""; }; planbrief() { :; }
    mutsession() { echo "{}"; }; willtimed() { echo "$2"; }; causekept() { :; }; dwchecked() { :; }; docschecked() { :; }; treecheck() { :; }
    speedfile() { return 1; }; alonefile() { return 1; }
    buildsession() { [ -z "$kwp" ] && { [ -z "$p" ] || ! kill -0 "$p" 2>/dev/null; } || echo "the ping (kwp \"$kwp\") still ran at the build session after bug check $k" >> "$T/$CASE/bad"; [ "$k" = 0 ] || cl ".end -= 250"; echo "{}"; }
    bugproofed() { k=$((k + 1)); p=${kwp%% *}
      [ -n "$p" ] && kill -0 "$p" 2>/dev/null || { echo "no keepwarm ran in bug check $k: kwp \"$kwp\"" >> "$T/$CASE/bad"; return 2; }
      ev_wait pinged || { echo "no ping in bug check $k" >> "$T/$CASE/bad"; return 2; }; [ "$k" = 2 ] || { BUGWHY="the new tests pass without the fix"; echo "$BUGWHY" > "$2.unfixed"; return 1; }; }
    cardbuild 2>/dev/null; [ ! -s "$T/$CASE/bad" ] || exit 0; [ -z "$go" ] || exit 9; [ "$k" = 2 ] || echo "cardbuild ran $k bug checks, not 2" >> "$T/$CASE/bad"
    warmoff; ls -d "$w".warm* > "$T/$CASE/left" 2>/dev/null; jq -c "select(.card == \"c7\") | [.step, .of]" "$ST/cards.jsonl" > "$T/$CASE/steps"; exit 0'
  [ ! -s "$T/$CASE/bad" ] || fail "cardbuild of a bug card: $(cat "$T/$CASE/bad")"
  [ ! -s "$T/$CASE/left" ] || fail "warmoff left the ping's files: $(cat "$T/$CASE/left")"
  jq -se '(map(.[0] == "warm") | index(true)) as $w | (map(. == ["start", "build"]) | indices(true)) as $b
    | (map(select(.[0] == "warm")) | length) == 2 and $w != null and ($b | length) == 2 and $w < $b[1]' "$T/$CASE/steps" > /dev/null \
    || fail "the pings of the two bug checks are not two warm lines, the first before the rebuild's start line (began build did not end it first): $(cat "$T/$CASE/steps")"
}

# Bug it catches (#2930): a card that ended while its keep-warm ping ran (a block in the checks before its review, a
# give-back) left that ping running past it: a process that pings and writes <worktree>.claudelast after the card; or
# the card's block removed the ping's <worktree>.warm (tidy()) before it was recorded, so its cost was lost. The real
# card(), its first step (cardtree) stubbed to start a ping, wait for it (the event pinged) and return 3 with go end,
# must return 3 with the ping ended and its warm line recorded. Then a ping started again (its session idle 250 s once
# more) that has ended (it failed, so its keepwarm() returned) must be recorded by the real block c7 7, whose tidy()
# removes <worktree>.warm: its warm line just before the blocked line.
t_warmcardend() {
  warmfix 60000 "$(declare -f ev_pipe ev_wait pingstub); declare -gA EV_FD=()"'
    pingstub || exit 8; FIXWARMPING=240; cl ".end -= 250"; ev_pipe pinged || exit 8
    cardtree() { warmon "$c" "$n" "$wt"; ev_wait pinged || return 9; echo "${kwp%% *}" > "$T/$CASE/pid"; go=end; return 3; }
    card c7 7; rc=$?; [ "$rc" = 3 ] || { echo "card c7 7 exited $rc, not its step'"'"'s 3" >&2; exit 9; }
    p=$(cat "$T/$CASE/pid"); [ -n "$p" ] || exit 10
    ! kill -0 "$p" 2>/dev/null || { echo "keepwarm $p still runs after card() returned" >&2; kill "$p"; exit 11; }
    [ "$(jq -c "select(.card == \"c7\" and .step == \"warm\")" "$ST/cards.jsonl" | wc -l)" = 1 ] || { echo "card() did not record its ping" >&2; exit 12; }
    cl ".end -= 250"; kwp=""; : > "$STUB/claude-ping-lost"; warmon c7 7 "$w"; p=${kwp%% *}; wait "$p" # a failed ping ends keepwarm(): wait joins it with its warm line in <worktree>.warm, as a ping that ended before a block leaves it
    block c7 7 "$w" "test"
    jq -c "select(.card == \"c7\" and (.step == \"warm\" or .step == \"blocked\")) | .step" "$ST/cards.jsonl" | paste -sd " " > "$T/$CASE/last"; exit 0'
  [ "$(cat "$T/$CASE/last")" = '"warm" "warm" "blocked"' ] \
    || fail "block c7 7 did not record the second ping's warm line before the blocked line (tidy() removed <worktree>.warm first?): warm and blocked steps: $(cat "$T/$CASE/last")"
}

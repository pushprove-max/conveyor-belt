#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: a mechanical gate fix (the docs, project checks, lint, persisted-contract, zero-tests, size-split and
# trailer fixes) resumes the card's warm build session on the builder seat (WARMRESUME, session1(), lib/session.sh),
# told only its delta while the session still holds the card prompt, and starts fresh with the whole prompt when the
# session is too old or too big; a Claude session is resumed only with the tools, Serena and route it had (fixresume()
# with cltools(), lib/claudelast.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/warmfix.sh" # warmfix, buildstream, warmcall
. "$(dirname "${BASH_SOURCE[0]}")/helpers/serena.sh" # serenacase, SERENAWT

# GATERUN: the real docs gate (docschecked(), lib/donewhen.sh) on <worktree> $1, its card prompt "brief" (the build's
# prompt), with one docs hit; began() and dwagain() are stubs, dwagain() printing the fix session's fields. The fix seat
# is set to its own model m2 first: a gate fix on the fix seat, not the builder's, misses the build's model m and starts fresh.
# The seat names its CLI: m2 is not an allowed model, and fixseat() (pylib/control/seats.py) drops a seat with neither.
GATERUN='began() { :; }; dwagain() { printf "%s\n" "$7"; }; docdrift() { echo "docs/a.md:1: names foo"; }
  fixrun() { jq -c ".fix = {cli: \"claude\", model: \"m2\", effort: \"high\"}" "$ST/control.json" > "$ST/c.new" && mv "$ST/c.new" "$ST/control.json" || return 1
    docschecked c7 7 "$1" brief "{}" tree reply; }; '
# Fails when brief <file> is not the docs gate's delta alone: DOCSFIX's heading first, the hit last, no card prompt.
gatedelta() { # <file> <what it was told on>
  [ "$(head -n 1 "$1")" = '# Docs lines that name a changed name' ] && ! grep -qx brief "$1" && [ "$(tail -n 1 "$1")" = 'docs/a.md:1: names foo' ] \
    || fail "$2: the docs fix was not told its delta alone (DOCSFIX, the hit, no card prompt): $(cat "$1")"
}
# Fails when brief <file> is not the docs gate's whole prompt: the card prompt first, then DOCSFIX and the hit.
gatewhole() { # <file> <what it was told on>
  [ "$(head -n 1 "$1")" = brief ] && grep -qx '# Docs lines that name a changed name' "$1" && grep -q 'docs/a.md:1: names foo' "$1" \
    || fail "$2: the docs fix was not told the whole prompt (card prompt, DOCSFIX, the hit): $(cat "$1")"
}

# Bug it catches: a docs gate fix 100 s after a warm build started a fresh session (session1() resumed only on the
# fix and testFix seats, or the gate ran it on the fix seat, whose model m2 is not the build's), was told the card
# prompt again, or its line lacks resumedFix.
t_gatewarm() {
  warmfix 60000 'cl ".end -= 100"; '"$GATERUN"
  [[ $(warmcall) == *"--resume b1-2 "* ]] || fail "a docs gate fix 100 s after a build of context 60000 did not resume it: $(cat "$STUB/sessions")"
  gatedelta "$STUB/brief" "a docs gate fix that resumed a warm build"
  [ "$(jq -c .resumedFix "$T/$CASE/fix")" = true ] || fail "the resumed docs gate fix's line has no resumedFix true: $(cat "$T/$CASE/fix")"
}
# Bug it catches: a docs gate fix resumed a session whose cache had gone cold (older than FIXRESUMEAGE), or a fresh
# one was told the delta alone, without the card prompt.
t_gatewarmlate() {
  warmfix 60000 'cl ".end -= 300"; '"$GATERUN"
  [ "$(wc -l < "$STUB/sessions")" = 2 ] && [[ $(warmcall) != *--resume* ]] || fail "a docs gate fix 300 s after the build resumed it: $(cat "$STUB/sessions")"
  gatewhole "$STUB/brief" "a fresh docs gate fix after a cold build"
}
# Bug it catches: a docs gate fix resumed a session whose context is at or over FIXRESUMECTX (120000).
t_gatewarmbig() {
  warmfix 120000 'cl ".end -= 100"; '"$GATERUN"
  [[ $(warmcall) != *--resume* ]] || fail "a docs gate fix after a build of context 120000 resumed it: $(cat "$STUB/sessions")"
  gatewhole "$STUB/brief" "a fresh docs gate fix after a big build"
}

# A build with the rule Serena on <roles>, then the docs gate fix 100 s later; the build's brief in $T/$CASE/buildbrief.
serenagate() { # <roles>
  serenacase "$1" serena; buildstream 60000
  fx_in "$SERENAWT"' && echo "{}" > "$w.settings" && session1 "$w" brief build > /dev/null || exit 3
    cp "$STUB/brief" "$T/$CASE/buildbrief"; jq -c ".end -= 100" "$w.claudelast" > "$w.cl.new" && mv "$w.cl.new" "$w.claudelast" || exit 4
    '"$GATERUN"'fixrun "$w" > "$T/$CASE/fix" || exit 5'
  [ "$RC" = 0 ] || fail "the build with the rule Serena $1 or its docs gate fix exited $RC: $(cat "$T/$CASE/run.out")"
  grep -q 'Serena finds code by symbol' "$T/$CASE/buildbrief" || fail "the build with the rule Serena $1 was not told the Serena line: $(cat "$T/$CASE/buildbrief")"
}
# Bug it catches: a warm Claude gate fix with the same Serena as its build was told the Serena line again after its
# delta (SERENA_SAY), or the tools check refused a session whose tools, MCP config and route are the same.
t_gatewarmserena() {
  serenagate '["build","fix"]'
  [[ $(warmcall) == *"--resume b1-2 "* ]] || fail "a docs gate fix with the same Serena as its build did not resume it: $(cat "$STUB/sessions")"
  gatedelta "$STUB/brief" "a docs gate fix that resumed a build with the same Serena"
  ! grep -q 'Serena finds code by symbol' "$STUB/brief" || fail "the warm docs gate fix told its delta was told the Serena line again: $(cat "$STUB/brief")"
}
# Bug it catches: session1() read the tools for fixresume() before serenaargs() set the fix's own (the build's Serena
# still in the shell), so a gate fix with no Serena resumed a build that had it: other tools miss its whole prompt cache.
t_gatewarmserenaoff() {
  serenagate '["build"]'
  [ "$(wc -l < "$STUB/sessions")" = 2 ] && [[ $(warmcall) != *--resume* ]] || fail "a docs gate fix with no Serena resumed a build that had Serena: $(cat "$STUB/sessions")"
  gatewhole "$STUB/brief" "a fresh docs gate fix after a build with other tools"
}
# Bug it catches: a gate fix resumed a build whose route was another: the host file's claudeProxy moved the builder
# to another baseUrl after the build, while PROXY_NOW stayed unset, and a check of proxyNow alone took it as the same.
t_gatewarmroute() {
  setup "[$(issue 7 2026-01-01)]"; buildstream 60000
  fx_in 'w=$CONVEYOR_CARDS/c7; git -C "$R" worktree add -q --detach "$w" && echo "{}" > "$w.settings" || exit 3
    px() { mkdir -p "${HOST%/*}" && jq -cn --arg b "$1" "{claudeProxy: {kind: \"proxy\", baseUrl: \$b, roles: {builder: \"proxy\"}}}" > "$HOST"; }
    px http://192.0.2.1:4141 && session1 "$w" brief build > /dev/null || exit 4
    jq -e ".route.baseUrl == \"http://192.0.2.1:4141\"" "$w.claudelast" > /dev/null || { echo "claudelast: $(cat "$w.claudelast")"; exit 5; }
    jq -c ".end -= 100" "$w.claudelast" > "$w.cl.new" && mv "$w.cl.new" "$w.claudelast" && px http://192.0.2.2:4141 || exit 6
    '"$GATERUN"'fixrun "$w" > "$T/$CASE/fix" || exit 7'
  [ "$RC" = 0 ] || fail "the build on one proxy or its docs gate fix on another exited $RC: $(cat "$T/$CASE/run.out")"
  [ "$(wc -l < "$STUB/sessions")" = 2 ] && [[ $(warmcall) != *--resume* ]] || fail "a docs gate fix on another proxy baseUrl resumed the build: $(cat "$STUB/sessions")"
  gatewhole "$STUB/brief" "a fresh docs gate fix on another route"
}

# Bug it catches: fixresume() given the tools of the session about to start (cltools()) resumed a Claude session whose
# record has other disallowed tools, another MCP config, another fallback flag (proxyNow) or route, or no tools on
# record, or took a <tools> that is not the four fields; or it refused a session of matching tools, a non-Claude one,
# or one asked with no <tools> (fixcanresume(), which asks before the fix's serenaargs()); or cltools() left out the
# claudeProxy of the builder's proxy route.
t_fixresumeparity() {
  setup "[$(issue 7 2026-01-01)]"
  fx_in 'w=$T/$CASE/w tl="{\"disallowed\":\"X\",\"mcp\":null,\"proxyNow\":false,\"route\":\"\"}"
    ok=$(jq -c --argjson t "$tl" --argjson e "$EPOCHSECONDS" "{id: \"s-1\", agent: \"claude\", end: (\$e - 10), ctx: 1000, model: \"m\", account: \"\", step: \"build\"} + \$t" <<<null)
    r() { printf "%s\n" "$2" > "$w.claudelast"; printf "%s=[%s]\n" "$1" "$(fixresume "$w" m "" "${4:-claude}" "${@:3:1}")"; }
    r same "$ok" "$tl"; r dis "$(jq -c ".disallowed = \"Y\"" <<<"$ok")" "$tl"; r mcp "$(jq -c ".mcp = {mcpServers: {}}" <<<"$ok")" "$tl"
    r now "$(jq -c ".proxyNow = true" <<<"$ok")" "$tl"; r route "$(jq -c ".route = \"subscription\"" <<<"$ok")" "$tl"
    r noroute "$(jq -c "del(.route)" <<<"$ok")" "$(jq -c "del(.route)" <<<"$tl")"; r notools "$(jq -c "del(.disallowed, .mcp, .proxyNow, .route)" <<<"$ok")" "$tl"
    r nomcp "$(jq -c "del(.mcp)" <<<"$ok")" "$(jq -c "del(.mcp)" <<<"$tl")"; r badarg "$ok" nope; r emptyarg "$ok" ""
    r extra "$ok" "$(jq -c ".x = 1" <<<"$tl")"; r opencode "$(jq -c ".agent = \"opencode\" | .id = \"s_1\"" <<<"$ok")" "$tl" opencode
    printf "%s\n" "$(jq -c "del(.disallowed, .mcp, .proxyNow, .route)" <<<"$ok")" > "$w.claudelast"; echo "noarg=[$(fixresume "$w" m "" claude)]"
    SERENA_A=(serena) SERENA_NO=",mcp__serena__x"; cltools "$w" > /dev/null 2>&1 || echo nomcpfile=fails
    mkdir -p "${HOST%/*}" && echo "{\"claudeProxy\":{\"kind\":\"api\",\"baseUrl\":\"http://192.0.2.1:4141\",\"keyEnv\":\"K\",\"roles\":{\"builder\":\"fallback\"}}}" > "$HOST"
    echo "{\"mcpServers\":{\"serena\":{}}}" > "$w.mcp.json"; PROXY_NOW=1 cltools "$w" \
      | jq -r --arg d "$BUILDNOTOOLS,mcp__serena__x" "if . == {disallowed: \$d, mcp: {mcpServers: {serena: {}}}, proxyNow: true, route: {kind: \"api\", baseUrl: \"http://192.0.2.1:4141\", keyEnv: \"K\"}} then \"cltools=ok\" else \"cltools=\(.)\" end"
    echo "sub=$(cltools "$w" | jq -c .route)"'
  [ "$(cat "$T/$CASE/run.out")" = "$(printf '%s\n' 'same=[s-1]' 'dis=[]' 'mcp=[]' 'now=[]' 'route=[]' 'noroute=[]' 'notools=[]' 'nomcp=[]' 'badarg=[]' 'emptyarg=[]' 'extra=[]' 'opencode=[s_1]' 'noarg=[s-1]' nomcpfile=fails cltools=ok 'sub="subscription"')" ] \
    || fail "fixresume() or cltools() on records of other tools or routes: $(cat "$T/$CASE/run.out")"
}

#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the rule Build prompt (buildPrompt of the control record the card started on, CARDCTL): how a
# build or fix session starts with it full, absent or lean (buildlean(), leanprompt() and buildargs(),
# lib/buildprompt.sh; session1() and builder(), lib/session.sh), and the command that sets it, `control build-prompt`
# (lib/control.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# shellcheck source=conveyor/tests/helpers/serena.sh
. "$(dirname "${BASH_SOURCE[0]}")/helpers/serena.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/codex.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/opencode.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/agy.sh"

# Issue 7, the rule Serena on for build and fix sessions with a stub serena on PATH (so a session that keeps Serena
# shows it in its arguments), the builder model m, and card c7's worktree ($FXWT).
bpsetup() {
  serenacase '["build", "fix"]' serena; seatset model m; fx_wt : b.txt one
  issue 7 2026-01-01 > "$T/$CASE/issue7"
}
# One session on c7's worktree as card() runs it, with CARDCTL the control record changed by the jq filter <filter>:
# its prompt is the card prompt cardopen() makes (cardrules(), cardprompt()), kept in $T/$CASE/<name>.card; its card
# settings file (cardsettings()) is copied to $T/$CASE/<name>.settings. The CLI stub's prompt is then copied to
# $T/$CASE/<name>.brief and its arguments, with the worktree's path as WT, to $T/$CASE/<name>.args.
bprun() { # <name> <filter> [<step> <seat> [<brief file> <args file>]]
  printf '%s' "$2" > "$T/$CASE/$1.filter"; rm -f "$STUB/sessions" "$STUB/brief"
  fx_in 'CONVEYOR_CLAUDEAPPEND='"$CONVEYOR_CLAUDEAPPEND"'; CARDCTL=$(ctl | jq -c -f "$T/$CASE/'"$1"'.filter") && [ -n "$CARDCTL" ] || exit 3
    cardsettings "$FXWT.settings" && cp "$FXWT.settings" "$T/$CASE/'"$1"'.settings" || exit 4
    p=$(cardprompt c7 "the header" "$(cardrules "$(cat "$T/$CASE/issue7")")" "the brief") && printf "%s" "$p" > "$T/$CASE/'"$1"'.card" || exit 5
    t=$(session "$FXWT" "$p" '"${3:-build} ${4:-builder}"') || exit 6
    record c7 7 '"${3:-build}"' ok "$t"' # the card's step line, as checked() writes it from session()'s fields
  [ "$RC" = 0 ] || fail "the $1 session or its step line failed ($RC): $(cat "$T/$CASE/run.out")"
  cp "$STUB/${5:-brief}" "$T/$CASE/$1.brief" && sed "s|$FXWT|WT|g" "$STUB/${6:-sessions}" > "$T/$CASE/$1.args" || fail "the $1 session did not start its CLI"
  # The step line's buildPrompt, or null with none.
  jq -r --arg s "${3:-build}" 'select(.card == "c7" and .step == $s) | .buildPrompt' "$ST/cards.jsonl" | tail -n 1 > "$T/$CASE/$1.bp"
}
# Bug it catches: the step line of the session <name> did not keep buildPrompt <want> (null: none), or the record check
# refused the line, so perf's builds by prompt could not tell full builds from lean ones, or counted a fix as a build.
bprec() { [ "$(cat "$T/$CASE/$1.bp")" = "$2" ] || fail "the $1 step line's buildPrompt is '$(cat "$T/$CASE/$1.bp")', not $2"; }

# Bug it catches: a control record with buildPrompt full, or with no such key (each record before the rule), changed
# a Claude build's start: its prompt (the full card rules), its arguments (all tools, Serena) or its settings.
t_buildpromptfull() {
  bpsetup
  bprun absent 'del(.buildPrompt)'; bprun full '.buildPrompt = "full"'; bprec absent full; bprec full full
  # The tools it may not use: BUILDNOTOOLS, then each of Serena's write tools (SERENAWRITE, lib/serena.sh), as before:
  # the whole list, so a full build that lost any Serena restriction fails here.
  fx_in 'printf "%s" "$BUILDNOTOOLS$(printf ",mcp__serena__%s" "${SERENAWRITE[@]}")" > "$T/$CASE/notools"'
  local nt; nt=$(cat "$T/$CASE/notools"); [[ $nt == ?*,mcp__serena__?* ]] || fail "BUILDNOTOOLS or SERENAWRITE could not be read (exit $RC): $nt"
  [ "$(grep -o -- '--disallowedTools [^ ]*' "$T/$CASE/absent.args")" = "--disallowedTools $nt" ] \
    && [ "$(sed -E 's/--disallowedTools [^ ]+/--disallowedTools D/' "$T/$CASE/absent.args")" = "-p --model m --effort medium --permission-mode bypassPermissions --disallowedTools D --setting-sources  --strict-mcp-config --settings WT.settings --mcp-config WT.mcp.json --output-format stream-json --verbose" ] \
    || fail "a build with no buildPrompt key was not launched as before: $(cat "$T/$CASE/absent.args")"
  cmp -s "$T/$CASE/absent.args" "$T/$CASE/full.args" && cmp -s "$T/$CASE/absent.settings" "$T/$CASE/full.settings" \
    || fail "buildPrompt full launched otherwise than no key: $(cat "$T/$CASE/full.args")"
  for k in absent full; do
    [[ "$(cat "$T/$CASE/$k.brief")" == "$(cat "$T/$CASE/$k.card")"* && "$(cat "$T/$CASE/$k.card")" == $'# Rules\n\n'"$(cat "$SRC/rules/card-core.md")"* ]] \
      || fail "the $k build's prompt is not the card prompt with the core rules: $(head -c 400 "$T/$CASE/$k.brief")"
    # Bug it catches too: a build session at the size limit was not told to split the file, or not told that joined
    # lines, packed statements and cut comments are not allowed, so it joined lines to fit. The whole line, fixed here
    # and not read from card-core.md, so a shortened rule fails.
    grep -qxF -- "- When your change puts a file over the project's size limit (the lint's size finding), move one whole part of the file to a new file: functions that belong together, with their comments, loaded where the old file's code is loaded. Do not join lines, put two statements on one line, or cut comments to make the file fit." "$T/$CASE/$k.brief" \
      || fail "the $k build's prompt lacks the card rule on a file over the size limit"
    # Bug it catches too: the Done-when check reads an issue's inline `Done when:` line (dwinline), but the rule asked
    # for D<n> lines only with a `## Done when` section, so a main-red fix's build left them out and a DWFIX session
    # ran. A rule's words have no behaviour to run, so the text the build is told is checked.
    grep -qF -- "- When the issue has a \`## Done when\` section or \`Done when:\` line, a build, fix or rebase session's final reply ends with a \`## Done when\` section" "$T/$CASE/$k.brief" \
      || fail "the $k build's prompt does not ask for D<n> lines when the issue has an inline Done when: line"
  done
}
# A full build must share only the rendered core and pack rules, leaving the area and brief in stdin.
t_buildpromptappend() {
  bpsetup
  tune '.areas = {"area.txt": ".conveyor/area.md"}'
  echo 'Area only' > "$R/.conveyor/area.md"
  printf '\nYour own test runs, in a build or fix session:\nOld pack instructions\n' >> "$R/.conveyor/card-rules.md"
  # Capture the single argument, including its line breaks, before the stub joins the command words.
  echo 'while [ $# -gt 1 ]; do if [ "$1" = --append-system-prompt ]; then printf "%s" "$2" > "$STUB/system"; break; fi; shift; done' > "$STUB/build"
  fx_in 'CONVEYOR_CLAUDEAPPEND=1
    CARDCTL=$(ctl | jq -c ".buildPrompt = \"full\" | .rules.teststeponly = true")
    issue="{\"title\":\"area.txt\"}" vrule="" hdr="header"
    rules=$(cardrules "$issue") && cardsettings "$FXWT.settings" || exit 3
    p=$(cardprompt c7 "$hdr" "$rules" "private brief")
    session "$FXWT" "$p" || exit 4
    sys=$(cat "$STUB/system") || exit 5
    core=$(cardrulesout "$(cat "$RULES")")
    [[ $sys == "$(printf "# Rules\n\n%s\n\n%s" "$core" "$(cat "$SRC/lib/test-card-rules.md")")" && $sys == *"$TESTSTEP"* ]] || exit 6
    # Removing the pack test paragraph can leave a blank line before the area rule.
    [[ $(cat "$STUB/brief") =~ ^[[:space:]]*"Area only".*"Conveyor card c7. header".*"private brief" ]] || exit 7'
  [ "$RC" = 0 ] || fail "Claude system rules (6 content, 7 stdin), exit $RC: $(cat "$T/$CASE/run.out")"
}

# A ping must replay the build rules, and a switch of those rules must invalidate the cached session.
t_buildpromptswitch() {
  bpsetup
  : > "$STUB/build"
  printf '%s\n' '{"type":"system","subtype":"init","session_id":"s-build"}' \
    '{"type":"assistant","session_id":"s-build","message":{"model":"m","usage":{"input_tokens":3,"cache_read_input_tokens":50,"cache_creation_input_tokens":7}}}' \
    '{"type":"result","session_id":"s-build","is_error":false,"result":"done","usage":{"input_tokens":3,"output_tokens":1}}' > "$STUB/claude-usage"
  fx_in 'CONVEYOR_CLAUDEAPPEND=1
    CARDCTL=$(ctl | jq -c ".buildPrompt = \"full\" | .rules.teststeponly = true")
    issue="{\"title\":\"area.txt\"}" vrule="" hdr="header"
    rules=$(cardrules "$issue") && cardsettings "$FXWT.settings" || exit 3
    p=$(cardprompt c7 "$hdr" "$rules" "private brief")
    buildargs claude "$FXWT" "$p" || exit 4
    sys=$SYSRULES
    hash=$(printf "%s" "$sys" | p_sha256) || exit 5
    cat "$STUB/claude-usage" > "$FXWT.out"
    claudelast "$FXWT" claude m "" build "${BUILDARGS[1]}" "" "$(cltools "$FXWT")"
    jq -e --arg h "$hash" ".sysRulesHash == \$h" "$FXWT.claudelast" || exit 8
    warmping "$FXWT" && [[ $(cat "$STUB/sessions") == *"--append-system-prompt $sys "* ]] || exit 6
    [[ $(fixresume "$FXWT" m "" claude "$(cltools "$FXWT")") == s-build ]] && fixwarm "$FXWT" "$p" || exit 7
    echo "Changed pack rule" >> "$MAIN/.conveyor/card-rules.md"
    RAN=old OWN=1
    noengine() { return 0; }
    echo "{\"pid\":$$,\"commit\":\"new\"}" > "$SAYS"
    switchcode c7 fix
    [[ $rules == *"Changed pack rule"* ]] || exit 12
    newtexts p
    buildargs claude "$FXWT" "$p" && [[ $SYSRULES == *"Changed pack rule"* ]] || exit 13
    [ -z "$(fixresume "$FXWT" m "" claude "$(cltools "$FXWT")")" ]'
  [ "$RC" = 0 ] || fail "Claude rules (8 hash, 6 ping, 7 warm resume, 12 switch, 13 new rules, 1 stale resume), exit $RC: $(cat "$T/$CASE/run.out")"
}
# The lines of card-core.md, not empty, that card-lean.md does not have, in $T/$CASE/coreonly.
bpcoreonly() { grep -vxF -f "$SRC/rules/card-lean.md" "$SRC/rules/card-core.md" | grep -v '^[[:space:]]*$' > "$T/$CASE/coreonly"; [ -s "$T/$CASE/coreonly" ] || fail "card-core.md has no line card-lean.md lacks"; }
# The <name> session started lean: its arguments give the tools LEANTOOLS, the text of lean-system.md as its system
# prompt and no Serena, and its prompt holds the short rules (with <TESTSTEP or no>) and no line of the core rules that
# card-lean.md does not have.
bplean() { # <name> [teststep]
  local nt; nt=$(sed -n 's/^BUILDNOTOOLS=//p' "$SRC/lib/session.sh")
  # Bugs it catches too: a lean session kept the default tools (Grep, Glob and more), or lost Read, which Edit needs
  # before it changes a file.
  grep -qF -- ' --tools Bash,Read,Edit,Write ' "$T/$CASE/$1.args" && grep -qF -- "--disallowedTools $nt " "$T/$CASE/$1.args" \
    && ! grep -qiE -- '--mcp-config|serena|--resume' "$T/$CASE/$1.args" || fail "the $1 session was not launched lean, with no Serena: $(cat "$T/$CASE/$1.args")"
  # Bug it catches too: a lean session started without the card's settings file (its guard hooks): the settings
  # cmp in t_buildpromptlean reads the file cardsettings() made, not the claude call.
  grep -qF -- ' --settings WT.settings ' "$T/$CASE/$1.args" || fail "the $1 session was not given the card settings file WT.settings: $(cat "$T/$CASE/$1.args")"
  # Bug it catches too: a lean session kept Claude Code's own system prompt in place of lean-system.md's.
  [[ "$(cat "$T/$CASE/$1.args")" == *" --system-prompt $(cat "$SRC/rules/lean-system.md") "* ]] || fail "the $1 session did not get lean-system.md as its system prompt: $(cat "$T/$CASE/$1.args")"
  ! grep -xF -f "$T/$CASE/coreonly" "$T/$CASE/$1.brief" > "$T/$CASE/$1.core" || fail "the $1 prompt holds lines of card-core.md: $(head -n 3 "$T/$CASE/$1.core")"
  [[ "$(cat "$T/$CASE/$1.brief")" == *$'\n\nConveyor card c7. the header'*'the brief' ]] || fail "the $1 prompt lost the part after its rules: $(cat "$T/$CASE/$1.brief")"
  if [ "${2:-}" = teststep ]; then
    # The whole TESTSTEP text (lib/buildprompt.sh) is in the prompt, and no line of the lean own-test paragraph (the
    # lines after its heading TESTRUNS up to the next empty line): a heading swapped alone still tells it to run tests.
    fx_in 'printf "%s" "$TESTSTEP" > "$T/$CASE/teststep"; awk -v h="$TESTRUNS" '"'"'$0 == h { on = 1; next } on && !NF { on = 0 } on'"'"' "$SRC/rules/card-lean.md" > "$T/$CASE/leanruns"'
    [ -s "$T/$CASE/teststep" ] && [ -s "$T/$CASE/leanruns" ] || fail "TESTSTEP or the lean own-test paragraph could not be read (exit $RC): $(cat "$T/$CASE/run.out")"
    [[ "$(cat "$T/$CASE/$1.brief")" == *"$(cat "$T/$CASE/teststep")"* ]] && ! grep -qF 'Your own test runs' "$T/$CASE/$1.brief" \
      && ! grep -qxF -f "$T/$CASE/leanruns" "$T/$CASE/$1.brief" \
      && grep -qxF -- "$(head -n 1 "$SRC/rules/card-lean.md")" "$T/$CASE/$1.brief" || fail "the $1 prompt did not swap the lean own-test rule for TESTSTEP: $(cat "$T/$CASE/$1.brief")"
  else
    [[ "$(cat "$T/$CASE/$1.brief")" == $'# Rules\n\n'"$(cat "$SRC/rules/card-lean.md")"$'\n\nConveyor card c7. '* ]] || fail "the $1 prompt does not start with the text of card-lean.md: $(head -c 600 "$T/$CASE/$1.brief")"
  fi
}

# Bug: a non-Claude builder got full rules on lean cards or received Claude's tool and system prompt flags.
bpcli() {
  issue 7 2026-01-01 > "$T/$CASE/issue7"
  CONVEYOR_CLAUDEAPPEND=1 bprun "$1" '.buildPrompt = "lean"' build builder "$2" "$3"
  bprec "$1" lean
  local prompt
  if [ "$1" = antigravity ]; then
    prompt=$(jq -ser 'select(length == 1 and .[0].event == "user") | .[0].message.content' "$T/$CASE/$1.brief") || fail "expected one agy user message"
  else
    prompt=$(cat "$T/$CASE/$1.brief")
  fi
  [[ $prompt == *$'# Rules\n\n'"$(cat "$SRC/rules/card-lean.md")"$'\n\nConveyor card c7. the header'*'the brief'* ]] \
    || fail "$1 did not get the lean rules and brief"
  [ -s "$T/$CASE/$1.args" ] && ! grep -Eq -- '--(tools|system-prompt|append-system-prompt)([ =]|$)' "$T/$CASE/$1.args" || fail "$1 arguments: $(cat "$T/$CASE/$1.args")"
}
t_buildpromptcodex() {
  cxsetup; fx_wt : b.txt one
  export -f cxstart cxrollof
  cat > "$STUB/cx-cmd" <<'EOF'
cxstart th-1 100 60 7
echo '{"type":"turn.completed","usage":{"input_tokens":100,"cached_input_tokens":60,"output_tokens":7}}'
EOF
  bpcli codex cx-brief cx-args
}
t_buildpromptopencode() {
  ocwarm
  bpcli opencode oc-brief oc-run
}
t_buildpromptagy() {
  agywarm
  bpcli antigravity brief1 calls
}

# Bug it catches: with buildPrompt lean, a Claude build still got the full card rules, all tools or Serena; or the
# card's settings and hooks changed with it; or the card prompt a review and the judge read lost the full rules.
t_buildpromptlean() {
  bpsetup; bpcoreonly
  bprun full '.buildPrompt = "full"'; CONVEYOR_CLAUDEAPPEND=1 bprun lean '.buildPrompt = "lean"'
  ! grep -qF -- '--append-system-prompt' "$T/$CASE/lean.args" || fail "lean Claude also got full system rules"
  bplean lean; bprec lean lean
  cmp -s "$T/$CASE/full.settings" "$T/$CASE/lean.settings" || fail "the card settings file differs with buildPrompt lean: $(diff "$T/$CASE/full.settings" "$T/$CASE/lean.settings" | head -n 5)"
  cmp -s "$T/$CASE/full.card" "$T/$CASE/lean.card" || fail "the card prompt a review reads changed with buildPrompt lean"
  [ "$(wc -c < "$SRC/rules/card-lean.md")" -le 2500 ] || fail "card-lean.md is over 2,500 bytes: $(wc -c < "$SRC/rules/card-lean.md")"
  # Bug it catches (#3662): card-lean.md omitted the reuse rule or dropped required decision/reply markers or one-line Assumed form when tightened to fit 2,500 bytes.
  grep -qF -- "find and use the project's existing helper, parser, formatter, style, or fact; read each fact from its one source" "$T/$CASE/lean.brief" \
    && grep -qF -- 'on one line `Assumed: <the reading>: <why>`' "$T/$CASE/lean.brief" \
    && grep -qF -- 'WONT-FIX: ' "$T/$CASE/lean.brief" && grep -qF -- 'FILE: ' "$T/$CASE/lean.brief" \
    && grep -qF -- '`filings`' "$T/$CASE/lean.brief" && grep -qF -- 'DONE-OUTSIDE:' "$T/$CASE/lean.brief" \
    || fail "the lean build prompt lacks the reuse rule or a required decision/reply marker: $(cat "$T/$CASE/lean.brief")"
  [ "$(wc -c < "$SRC/rules/lean-system.md")" -le 2000 ] || fail "lean-system.md is over 2,000 bytes: $(wc -c < "$SRC/rules/lean-system.md")"
  # Bug it catches too: the keep-warm ping of the lean session (warmping(), lib/claudelast.sh) went with all tools, so
  # it missed that session's prompt cache (the tools are part of its key) and did not keep it warm for the fix.
  # The record of a warm lean session s-lean, as claudelast() writes it (FSWARM, fixsession.test.sh, does the same).
  rm -f "$STUB/sessions"; fx_in 'CARDCTL=$(ctl | jq -c ".buildPrompt = \"lean\"") && s=$(seat builder) && jqget "$s" model model agent agent && r=$(seatroute "$agent" "$model") || exit 3
    { read -r model; read -r dir; read -r _; } <<<"$r"
    jq -cn --arg m "$model" --arg d "$dir" --argjson t "$(cltools "$FXWT")" --argjson e "$EPOCHSECONDS" \
      "{id: \"s-lean\", agent: \"claude\", model: \$m, account: \$d, end: \$e, ctx: 1, step: \"build\"} + \$t" > "$FXWT.claudelast" || exit 4
    warmping "$FXWT"; :'
  grep -qF -- ' --resume ' "$STUB/sessions" && grep -qF -- ' --tools Bash,Read,Edit,Write ' "$STUB/sessions" \
    && [[ "$(cat "$STUB/sessions")" == *" --system-prompt $(cat "$SRC/rules/lean-system.md") "* ]] \
    || fail "the lean session's keep-warm ping did not resume it with its tools and system prompt (exit $RC): $(cat "$STUB/sessions" "$T/$CASE/run.out" 2>/dev/null)"
}
# Bug it catches: a fix round of a card built lean that starts a fresh session (fixSession fresh) started with the full
# rules, all tools or Serena; or, with the rule Only the Test step runs tests on, the lean rules kept their own-test rule.
t_buildpromptfix() {
  bpsetup; bpcoreonly
  loop control fix-session fresh > /dev/null || fail "control fix-session fresh was refused"
  bprun fix '.buildPrompt = "lean" | .rules.teststeponly = true' fix fix
  bplean fix teststep; bprec fix null
}

# Bug it catches: a Claude build that `control stop` ended with session output got a stopped build line from stopped()
# (lib/session.sh) with no buildPrompt, so perf's builds by prompt left it out. stopped() is called as the loop calls
# it on a stop (run.sh), with no CARDCTL: c7-7 stopped under the rule lean, then c8-8 under full.
t_buildpromptstop() {
  setup '[]'
  for c in c7-7 c8-8; do
    jq -c --arg c "$c" '{card: $c, issue: 7, time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, sha: "", reason: ""} + .' \
      <<<'{"step":"start","result":"","of":"build"}' >> "$ST/cards.jsonl"
  done
  fx_in 'mkdir -p "$CARDS" && for w in "$CARDS/c7-7" "$CARDS/c8-8"; do echo "{\"model\":\"claude-m\"}" > "$w.live"
    echo "{\"type\":\"system\",\"subtype\":\"init\",\"session_id\":\"s\"}" > "$w.out"; done
    loop control build-prompt lean > /dev/null && stopped c7-7 7 && loop control build-prompt full > /dev/null && stopped c8-8 7'
  [ "$(st 'select(.step == "build") | "\(.card) \(.result) \(.buildPrompt)"' | paste -sd ' ')" = 'c7-7 stopped lean c8-8 stopped full' ] \
    || fail "stopped c7-7 under lean and c8-8 under full: their build lines lack the buildPrompt in force (exit $RC): $(st 'select(.step == "build")') $(cat "$T/$CASE/run.out")"
}

# Bug it catches: perf --range left a stopped build out of its builds by prompt. A stop (turnended(), run.sh) writes
# the build line (stopped()) and then moves the card's lines to the retried file (moveout), and perf read only the card
# records. c7-7 is stopped under lean and moved out as the loop does; perf_rangejson 24h must count its build.
t_buildpromptstopperf() {
  setup '[]'
  jq -c '{card: "c7-7", issue: 7, time: (now | floor | todate), tokens: {claude: 0, codex: 0}, sha: "", reason: ""} + .' \
    <<<'{"step":"start","result":"","of":"build"}' >> "$ST/cards.jsonl"
  : > "$T/$CASE/hooks.jsonl"
  fx_in '. "$HERE/lib/busy.sh" && . "$HERE/lib/tuning.sh" && . "$HERE/lib/perf.sh" || exit 9
    mkdir -p "$CARDS" && echo "{\"model\":\"claude-m\"}" > "$CARDS/c7-7.live"
    echo "{\"type\":\"system\",\"subtype\":\"init\",\"session_id\":\"s\"}" > "$CARDS/c7-7.out"
    loop control build-prompt lean > /dev/null && stopped c7-7 7 && locked moveout ".card == \$c" --arg c c7-7 || exit 8
    perf_json() { echo "{}"; }; CONVEYOR_HOOK_FIRE_LOG='"$T/$CASE/hooks.jsonl"' perf_rangejson 24h "$ST/perf.jsonl"'
  [ "$RC" = 0 ] || fail "the stop, its move or perf_rangejson 24h failed ($RC): $(cat "$T/$CASE/run.out")"
  [ -z "$(st 'select(.card == "c7-7")')" ] || fail "moveout left c7-7's lines in the card records: $(st 'select(.card == "c7-7")')"
  local got; got=$(tail -n 1 "$T/$CASE/run.out" | jq -c '.buildsByPrompt // {} | map_values(.builds)' 2>&1)
  [ "$got" = '{"lean":1}' ] || fail "perf's builds by prompt after a stopped lean build moved to the retried file: $got"
}

# Bug it catches: perf --range left out the builds by prompt, counted a build before the range, a build that names no
# buildPrompt or a review before the build, or mixed the two values' cards; or printed a part for a value with no build.
t_buildpromptperf() {
  setup '[]'
  # A card line: <card> <seconds ago> <step> <extra fields, JSON>. Output tokens alone (claude-opus-5-5), so a build
  # of o tokens costs o at the model's output price.
  bl() { jq -cn --arg c "$1" --argjson ago "$2" --arg s "$3" --argjson x "${4:-{\}}" \
    '{card: $c, issue: 1, step: $s, time: (now - $ago | floor | todate), tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "",
      model: "claude-opus-5-5", sec: 900} + $x'; }
  b() { bl "$1" "$2" build "{\"buildPrompt\": \"$3\", \"tokens\": {\"claude\": $4, \"codex\": 0}, \"usage\": {\"input\": 0, \"write\": 0, \"write1h\": 0, \"read\": 0, \"output\": $4}, \"stats\": {\"apiSec\": $5, \"turns\": $6}}"; }
  : > "$T/$CASE/hooks.jsonl"
  # perf --range 24h --json's own function (perf_rangejson(), as commands/perf.sh calls it), with the host's readings
  # (perf_json(): /proc, ps) stubbed and the hook log an empty file of the case's. Its buildsByPrompt in $T/$CASE/got.
  bpperf() {
    fx_in '. "$HERE/lib/busy.sh" && . "$HERE/lib/tuning.sh" && . "$HERE/lib/perf.sh" || exit 9
      perf_json() { echo "{}"; }; CONVEYOR_HOOK_FIRE_LOG='"$T/$CASE/hooks.jsonl"' perf_rangejson 24h "$ST/perf.jsonl"'
    [ "$RC" = 0 ] || fail "perf_rangejson 24h failed: $(cat "$T/$CASE/run.out")"
    jq -c .buildsByPrompt "$T/$CASE/run.out" > "$T/$CASE/got"
  }
  # First full builds alone in range: lean's only build is before it, so lean has no part.
  {
    b c3 7000 full 20000 200 20; b c4 6000 full 40000 400 40; b c5 5000 full 60000 600 60
    b c0 172800 lean 90000 900 90 # before the range
    bl c9 4000 build '{"usage": {"input": 0, "write": 0, "write1h": 0, "read": 0, "output": 90000}}' # names no buildPrompt
  } >> "$ST/cards.jsonl"
  bpperf
  [ "$(jq -c 'keys' "$T/$CASE/got")" = '["full"]' ] || fail "perf's builds by prompt gave a part for a value with no build in range: $(cat "$T/$CASE/got")"
  {
    b c1 9000 lean 10000 100 10; b c2 8000 lean 30000 300 30
    bl c1 8500 review '{"result": "NO-GO"}'; bl c1 8000 review '{"result": "GO"}'
    bl c2 9500 review '{"result": "GO"}'; bl c2 7500 review '{"result": "NO-GO"}' # c2's GO is before its build
    bl c3 6500 review '{"result": "GO"}'; bl c4 5500 review '{"result": "NO-GO"}' # c5 has no review
    bl c2 7000 fix '{"reason": "lint: 2 finding(s) of the change"}'; bl c3 6000 fix '{"reason": "review: P1"}'
  } >> "$ST/cards.jsonl"
  bpperf
  local got; got=$(cat "$T/$CASE/got")
  [ "$got" = '{"full":{"builds":3,"usdP50":0.8,"aiSecP50":400,"turnsP50":40,"firstNoGo":0.5,"lintFix":0},"lean":{"builds":2,"usdP50":0.4,"aiSecP50":200,"turnsP50":20,"firstNoGo":1,"lintFix":0.5}}' ] \
    || fail "perf's builds by prompt of 2 lean and 3 full builds in range: $got"
}
# Bug it catches: `control build-prompt lean` is refused or not saved (the record a card starts on, CARDCTL, still reads
# full), `control build-prompt full` does not set it back, a word other than full or lean is saved or refused without
# the usage text, or a record that holds such a word by hand reads as whole (ctlcheck()), so a card would start on it.
t_buildpromptcmd() {
  setup '[]'
  local out rc w
  loop control build-prompt lean > /dev/null || fail "control build-prompt lean was refused"
  [ "$(loop control | jq -r .buildPrompt)" = lean ] || fail "control build-prompt lean left: $(jq -c .buildPrompt "$ST/control.json")"
  loop control build-prompt full > /dev/null || fail "control build-prompt full was refused"
  [ "$(loop control | jq -r .buildPrompt)" = full ] || fail "control build-prompt full left: $(jq -c .buildPrompt "$ST/control.json")"
  for w in half 'lean extra' ''; do
    # shellcheck disable=SC2086 # each word of $w is its own argument: '' gives none, 'lean extra' two
    out=$(loop control build-prompt $w 2>&1); rc=$?
    [ "$rc" = 2 ] && [[ $out == *"usage: conveyor.sh control"*"build-prompt <full|lean>"* ]] \
      || fail "control build-prompt '$w' was not refused with the usage text (exit $rc): $out"
    [ "$(jq -r .buildPrompt "$ST/control.json")" = full ] || fail "control build-prompt '$w' changed the record: $(jq -c .buildPrompt "$ST/control.json")"
  done
  jq -c '.buildPrompt = "half"' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json"
  ! loop control > /dev/null 2>&1 || fail "a record with buildPrompt half reads as whole: $(loop control)"
}
# Bug it catches: a trim of card-core.md dropped the rule that a card session puts CONVEYOR_WHOLE=1 in a command only
# when it needs the whole output, while the command guard still prints such a command whole, so a session that sees it
# in the guard's note sets it on every long command. A text check: the rule is prompt text, which no case can run.
t_bpwholerule() {
  local g=$SRC/guards/lib/card-commands.sh
  [ -s "$g" ] || fail "the command guard $g is not there"
  ! grep -qF 'CONVEYOR_WHOLE=1' "$g" || grep -qF 'Use `CONVEYOR_WHOLE=1` only when needed.' "$SRC/rules/card-core.md" \
    || fail "the guard prints a CONVEYOR_WHOLE=1 command whole, but card-core.md does not say to use it only when needed"
}

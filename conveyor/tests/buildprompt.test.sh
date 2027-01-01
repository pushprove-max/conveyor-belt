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
. "$(dirname "${BASH_SOURCE[0]}")/helpers/codex.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/opencode.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/agy.sh"

# Issue 7, the builder model m, and card c7's worktree ($FXWT).
bpsetup() {
  setup "[$(issue 7 2026-01-01)]"; seatset model m; fx_wt : b.txt one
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
# a Claude build's start: its prompt (the full card rules), its arguments (all tools, no MCP config) or its settings.
t_buildpromptfull() {
  bpsetup
  bprun absent 'del(.buildPrompt)'; bprun full '.buildPrompt = "full"'; bprec absent full; bprec full full
  fx_in 'printf "%s" "$BUILDNOTOOLS" > "$T/$CASE/notools"'
  local nt; nt=$(cat "$T/$CASE/notools"); [ -n "$nt" ] || fail "BUILDNOTOOLS could not be read (exit $RC): $nt"
  [ "$(grep -o -- '--disallowedTools [^ ]*' "$T/$CASE/absent.args")" = "--disallowedTools $nt" ] \
    && [ "$(sed -E 's/--disallowedTools [^ ]+/--disallowedTools D/' "$T/$CASE/absent.args")" = "-p --model m --effort medium --permission-mode bypassPermissions --disallowedTools D --setting-sources  --strict-mcp-config --settings WT.settings --output-format stream-json --verbose" ] \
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
    [[ $(cat "$STUB/brief") =~ ^[[:space:]]*"$AREAHEAD"[[:space:]]*"Area only".*"Conveyor card c7. header".*"private brief" ]] || exit 7'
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
# Bug: another card landed a change to long rules that a lean brief only names, and the fix told its warm session the
# delta alone, so the builder kept the old rules. Must stay true: a fix gets the delta alone only while the card's rules
# are those its session was told. The other writer is the card that lands; each brief here goes through session().
t_leanfixnewrules() {
  bpsetup
  G=$STUB sandboxstubs
  : > "$STUB/build"
  printf '%s\n' '{"type":"system","subtype":"init","session_id":"s-build"}' \
    '{"type":"assistant","session_id":"s-build","message":{"model":"m","usage":{"input_tokens":3,"cache_read_input_tokens":50,"cache_creation_input_tokens":7}}}' \
    '{"type":"result","session_id":"s-build","is_error":false,"result":"done","usage":{"input_tokens":3,"output_tokens":1}}' > "$STUB/claude-usage"
  for i in {1..40}; do echo "- Long rule $i of this project, which each builder obeys."; done >> "$R/.conveyor/card-rules.md"
  fx_in 'CARDCTL=$(ctl | jq -c ".buildPrompt = \"lean\"") issue="{\"title\":\"area.txt\"}" vrule="" hdr="header"
    rules=$(cardrules "$issue") && cardsettings "$FXWT.settings" || exit 3
    p=$(cardprompt c7 "$hdr" "$rules" "private brief")
    path() { grep -o "$FXWT\.ownrules\.[0-9a-f]*\.md" "$STUB/brief"; }
    fixit() { rm -f "$STUB/sessions"; session "$FXWT" "$p"$'"'\n\n'"'"$1" fix "$2" "$1" "$p" && grep -q -- "--resume s-build" "$STUB/sessions"; }
    session "$FXWT" "$p" && told=$(path) && ! grep -q "Long rule" "$STUB/brief" || exit 4
    echo "- Landed rule" >> "$MAIN/.conveyor/card-rules.md"
    # Bug: after that landing, before the card takes the new rules, a fix held all of its long rules again, or the file
    # its brief names got the new rules while the reviews judge by the old ones.
    fixit "first finding" fix && grep -q "first finding" "$STUB/brief" && ! grep -q "private brief" "$STUB/brief" || exit 5
    [[ $(<"$told") == *"Long rule 40 "* && $(<"$told") != *"Landed rule"* ]] || exit 6
    RAN=old OWN=1
    noengine() { return 0; }
    echo "{\"pid\":$$,\"commit\":\"new\"}" > "$SAYS"
    switchcode c7 fix
    [[ $rules == *"Landed rule"* ]] || exit 7
    fixit "second finding" testFix && grep -q "second finding" "$STUB/brief" && now=$(path) || exit 8
    grep -q "private brief" "$STUB/brief" && ! grep -q "Long rule" "$STUB/brief" || exit 9
    [[ $(<"$now") == *"Landed rule"* && $(<"$told") != *"Landed rule"* ]] || exit 10
    # Bug: the copies stayed in the cards folder after the card ended.
    tidy "$FXWT"; [ ! -e "$told" ] && [ ! -e "$now" ] || exit 11'
  [ "$RC" = 0 ] || fail "lean fix with long rules (4 build, 5 delta before the switch, 6 the named file has a rule landed since, 7 switch, 8 no new path in the fix after the switch, 9 not the whole brief, 10 the files, 11 copies left), exit $RC: $(cat "$T/$CASE/run.out" "$STUB/brief")"
}
# The rules a lean build gets: card-lean.md with the core's rule on tests in its <testneed> place, then the test pack's own
# rules (lib/test-card-rules.md), whole.
bpleanrules() {
  local r need
  r=$(<"$SRC/rules/card-lean.md") && need=$(grep '^- Tests a change needs: ' "$SRC/rules/card-core.md") && [[ $r == *'- <testneed>'* ]] || fail "no rule on tests in the lean or core rules"
  printf '%s\n\n%s\n\n%s' "${r/'- <testneed>'/"$need"}" "The project's own rules, which win over \`Tests a change needs\`:" "$(<"$SRC/lib/test-card-rules.md")"
}
# The lines of card-core.md, not empty, that a lean build's rules do not have, in $T/$CASE/coreonly.
bpcoreonly() { grep -vxF -f <(bpleanrules) "$SRC/rules/card-core.md" | grep -v '^[[:space:]]*$' > "$T/$CASE/coreonly"; [ -s "$T/$CASE/coreonly" ] || fail "card-core.md has no line card-lean.md lacks"; }
# The <name> session started lean: its arguments give the tools LEANTOOLS, the text of lean-system.md as its system
# prompt and no MCP config, and its prompt holds the short rules (with <TESTSTEP or no>) and no line of the core rules that
# card-lean.md does not have.
bplean() { # <name> [teststep]
  local nt; nt=$(sed -n 's/^BUILDNOTOOLS=//p' "$SRC/lib/session.sh")
  # Bugs it catches too: a lean session kept the default tools (Grep, Glob and more), or lost Read, which Edit needs
  # before it changes a file.
  grep -qF -- ' --tools Bash,Read,Edit,Write ' "$T/$CASE/$1.args" && grep -qF -- "--disallowedTools $nt " "$T/$CASE/$1.args" \
    && ! grep -qiE -- '--mcp-config|--resume' "$T/$CASE/$1.args" || fail "the $1 session was not launched lean, with no MCP config: $(cat "$T/$CASE/$1.args")"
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
    [[ "$(cat "$T/$CASE/$1.brief")" == $'# Rules\n\n'"$(bpleanrules)"$'\n\nConveyor card c7. '* ]] || fail "the $1 prompt does not start with the lean rules: $(head -c 600 "$T/$CASE/$1.brief")"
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
  [[ $prompt == *$'# Rules\n\n'"$(bpleanrules)"$'\n\nConveyor card c7. the header'*'the brief'* ]] \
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

# Bug it catches: with buildPrompt lean, a Claude build still got the full card rules, all tools or MCP config; or the
# card's settings and hooks changed with it; or the card prompt a review and the judge read lost the full rules.
t_buildpromptlean() {
  bpsetup; bpcoreonly
  bprun full '.buildPrompt = "full"'; CONVEYOR_CLAUDEAPPEND=1 bprun lean '.buildPrompt = "lean"'
  ! grep -qF -- '--append-system-prompt' "$T/$CASE/lean.args" || fail "lean Claude also got full system rules"
  bplean lean; bprec lean lean
  cmp -s "$T/$CASE/full.settings" "$T/$CASE/lean.settings" || fail "the card settings file differs with buildPrompt lean: $(diff "$T/$CASE/full.settings" "$T/$CASE/lean.settings" | head -n 5)"
  cmp -s "$T/$CASE/full.card" "$T/$CASE/lean.card" || fail "the card prompt a review reads changed with buildPrompt lean"
  [ "$(wc -c < "$SRC/rules/card-lean.md")" -le 2500 ] || fail "card-lean.md is over 2,500 bytes: $(wc -c < "$SRC/rules/card-lean.md")"
  # The lean shared rules lost reply markers or leaked build-only instructions. promptcond checks the build section.
  grep -qF -- "find and use the project's existing helper, parser, formatter, style, or fact; read each fact from its one source" "$T/$CASE/lean.brief" \
    && grep -qF -- 'on one line `Assumed: <the reading>: <why>`' "$T/$CASE/lean.brief" \
    && grep -qF -- 'DONE-OUTSIDE:' "$T/$CASE/lean.brief" && ! grep -Fq '.conveyor/decision.json' "$T/$CASE/lean.brief" \
    || fail "wrong shared rules in the lean prompt: $(cat "$T/$CASE/lean.brief")"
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
# rules, all tools or MCP config; or, with the rule Only the Test step runs tests on, the lean rules kept their own-test rule.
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

# Bug it catches (#3665): pack.schema.json rejected valid 0-10 relative ruleFiles, lacked default [], or accepted
# absolute paths, non-strings, empty strings, or > 10 entries.
t_rulefilesschema() {
  setup '[]'
  local base=$R/.conveyor/project.json p=$T/$CASE/p.json out
  fx_in 'packget ruleFiles f && [ "$f" = "[]" ]'
  [ "$RC" = 0 ] || fail "omitted ruleFiles did not default to []: $(cat "$T/$CASE/run.out")"
  jq '.ruleFiles = []' "$base" > "$p" && bash "$SRC/lib/pack.sh" check "$p" >/dev/null 2>&1 || fail "pack.sh check rejected empty ruleFiles"
  jq '.ruleFiles = ["a.md","b.md","c.md","d.md","e.md","f.md","g.md","h.md","i.md","j.md"]' "$base" > "$p" \
    && bash "$SRC/lib/pack.sh" check "$p" >/dev/null 2>&1 || fail "pack.sh check rejected 10 relative ruleFiles"
  jq '.ruleFiles = ["/etc/passwd"]' "$base" > "$p"
  out=$(bash "$SRC/lib/pack.sh" check "$p" 2>&1) && fail "pack.sh check accepted absolute ruleFiles path"
  grep -qF '.ruleFiles[0]' <<<"$out" || fail "absolute path error did not name .ruleFiles[0]: $out"
  jq '.ruleFiles = [123]' "$base" > "$p"
  out=$(bash "$SRC/lib/pack.sh" check "$p" 2>&1) && fail "pack.sh check accepted non-string ruleFiles entry"
  grep -qF '.ruleFiles[0]' <<<"$out" || fail "non-string error did not name .ruleFiles[0]: $out"
  jq '.ruleFiles = [""]' "$base" > "$p"
  out=$(bash "$SRC/lib/pack.sh" check "$p" 2>&1) && fail "pack.sh check accepted empty string ruleFiles entry"
  grep -qF '.ruleFiles[0]' <<<"$out" || fail "empty string error did not name .ruleFiles[0]: $out"
  jq '.ruleFiles = ["a","b","c","d","e","f","g","h","i","j","k"]' "$base" > "$p"
  out=$(bash "$SRC/lib/pack.sh" check "$p" 2>&1) && fail "pack.sh check accepted 11 ruleFiles entries"
  grep -qF 'more than 10 items' <<<"$out" || fail "> 10 entries error did not mention limit: $out"
}

# Bug it catches (#3665): cardstatic() silently skipped or hung on invalid ruleFiles (missing, traversal, empty part,
# control chars, secret paths, symlink file/dir, FIFO, directory, > 32,768 bytes) instead of failing loud with path and reason.
t_rulefilesreject() {
  setup '[]'
  mkdir -p "$R/docs/adir" "$R/tls" "$R/.ssh" "$R/.config/gh"
  echo "outside secret" > "$T/$CASE/outside.md"
  echo "inside" > "$R/docs/ok.md"
  echo "project rule doc" > "$R/.conveyor/ssot.md"
  ln -s "$T/$CASE/outside.md" "$R/docs/link.md"
  ln -s "$T/$CASE" "$R/docs/linkdir"
  mkfifo "$R/docs/pipe"
  echo "SECRET=1" > "$R/.env"
  echo "PRIVATE" > "$R/.ssh/id_rsa"
  echo "KEY" > "$R/tls/private.key"
  echo "oauth_token: x" > "$R/.config/gh/hosts.yml"
  echo "{}" > "$R/settings.json"
  echo "{}" > "$R/control.json"
  python3 -c 'import sys; open(sys.argv[1], "wb").write(b"x" * 32768)' "$R/docs/exact.md"
  python3 -c 'import sys; open(sys.argv[1], "wb").write(b"y" * 32769)' "$R/docs/over.md"
  echo "z" > "$R/docs/one.md"
  # .conveyor/ docs stay allowed for project rules; exact 32,768-byte deduplicated ruleFiles must succeed.
  tune '.ruleFiles = [".conveyor/ssot.md"]'
  fx_in 'cardstatic'
  [ "$RC" = 0 ] && grep -qF 'project rule doc' "$T/$CASE/run.out" \
    || fail ".conveyor/ ruleFile was rejected or omitted: $(cat "$T/$CASE/run.out")"
  tune '.ruleFiles = ["docs/exact.md", "docs/exact.md"]'
  fx_in 'cardstatic >/dev/null'
  [ "$RC" = 0 ] || fail "exact 32,768-byte deduplicated ruleFiles failed: $(cat "$T/$CASE/run.out")"
  # Check each violation fails loud naming path and reason.
  local cases=(
    '["docs/missing.md"]|docs/missing.md|missing'
    '["../outside.md"]|../outside.md|traversal'
    '["docs/../ok.md"]|docs/../ok.md|traversal'
    '["./docs/ok.md"]|./docs/ok.md|traversal'
    '["docs//ok.md"]|docs//ok.md|empty'
    '["docs/a\nb.md"]|docs/a\nb.md|control'
    '["docs/a\u0000b.md"]|docs/a\x00b.md|control'
    '[".env"]|.env|secret'
    '[".ssh/id_rsa"]|.ssh/id_rsa|secret'
    '[".config/gh/hosts.yml"]|.config/gh/hosts.yml|secret'
    '["settings.json"]|settings.json|secret'
    '["control.json"]|control.json|secret'
    '["tls/private.key"]|tls/private.key|secret'
    '["docs/link.md"]|docs/link.md|symlink'
    '["docs/linkdir/outside.md"]|docs/linkdir/outside.md|symlink'
    '["docs/pipe"]|docs/pipe|FIFO'
    '["docs/adir"]|docs/adir|regular'
    '["docs/over.md"]|docs/over.md|32768'
    '["docs/exact.md","docs/one.md"]|docs/one.md|32768'
  )
  local c rf wantp wantr out
  for c in "${cases[@]}"; do
    IFS='|' read -r rf wantp wantr <<<"$c"
    tune ".ruleFiles = $rf" || fail "could not set ruleFiles=$rf"
    fx_in 'cardstatic'
    out=$(cat "$T/$CASE/run.out")
    [ "$RC" != 0 ] && [[ $out == *"$wantp"* && $out == *"$wantr"* ]] \
      || fail "ruleFiles=$rf did not fail naming '$wantp' and '$wantr' (rc=$RC): $out"
  done
}

# Bug it catches (#3665): ruleFiles were dropped, duplicated, missing from reviews, not fallen back when static rules
# exceed SYSRULES_MAX or drift from cardrules(), or failed to invalidate warm Claude hashes. Bug (#4813): a lean build
# lost a project rule that asks for more tests in words that no list of keywords has, or that the core rules have too.
t_rulefilesprompt() {
  bpsetup
  mkdir -p "$R/docs"
  printf 'SSOT_ALPHA rule\n' > "$R/docs/alpha.md"
  printf 'SSOT_BETA rule\n' > "$R/docs/beta.md"
  tune '.ruleFiles = ["docs/alpha.md", "docs/beta.md", "docs/alpha.md"]'
  echo 'while [ $# -gt 1 ]; do if [ "$1" = --append-system-prompt ]; then printf "%s" "$2" > "$STUB/system"; break; fi; shift; done' > "$STUB/build"
  printf '%s\n' '{"type":"system","subtype":"init","session_id":"s-rf"}' \
    '{"type":"assistant","session_id":"s-rf","message":{"model":"m","usage":{"input_tokens":3,"cache_read_input_tokens":50,"cache_creation_input_tokens":7}}}' \
    '{"type":"result","session_id":"s-rf","is_error":false,"result":"done","usage":{"input_tokens":3,"output_tokens":1}}' > "$STUB/claude-usage"
  # This repository's own Board state rules and the paths its pack maps to them, for the last lean check below.
  mkdir -p "$R/.conveyor/rules" && cp "$SRC/../.conveyor/rules/board-state.md" "$R/.conveyor/rules/" \
    && jq '.areas | with_entries(select(.value == ".conveyor/rules/board-state.md"))' "$SRC/../.conveyor/project.json" > "$T/$CASE/areas" \
    || fail "this repository's Board state rules could not be read"
  # 1. Ordinary inclusion + deduplication + Claude append + hash invalidation on edit.
  fx_in 'CONVEYOR_CLAUDEAPPEND=1
    CARDCTL=$(ctl | jq -c ".buildPrompt = \"full\"")
    issue=$(cat "$T/$CASE/issue7") vrule="" hdr="header"
    rules=$(cardrules "$issue") && cardsettings "$FXWT.settings" || exit 3
    p=$(cardprompt c7 "$hdr" "$rules" "private brief")
    buildargs claude "$FXWT" "$p" || exit 4
    sys=$SYSRULES
    [[ $sys == *"SSOT_ALPHA rule"*"SSOT_BETA rule"* ]] || exit 5
    [ "$(grep -cF "SSOT_ALPHA rule" <<<"$sys")" = 1 ] || exit 6
    [[ ${BUILDARGS[1]} != *"SSOT_ALPHA rule"* && ${BUILDARGS[1]} == *"private brief"* ]] || exit 7
    hash=$(printf "%s" "$sys" | p_sha256)
    cat "$STUB/claude-usage" > "$FXWT.out"
    claudelast "$FXWT" claude m "" build "${BUILDARGS[1]}" "" "$(cltools "$FXWT")"
    jq -e --arg h "$hash" ".sysRulesHash == \$h" "$FXWT.claudelast" >/dev/null || exit 8
    [[ $(fixresume "$FXWT" m "" claude "$(cltools "$FXWT")") == s-rf ]] || exit 9
    # Edit ruleFile without switchcode: drift falls back to stdin (no duplicate rules) and warmping/fixresume invalidate.
    printf "SSOT_ALPHA v2\n" > "$MAIN/docs/alpha.md"
    ! warmping "$FXWT" || exit 10
    SYSRULES="" BUILDARGS=()
    buildargs claude "$FXWT" "$p" || exit 11
    [ -z "$SYSRULES" ] && [[ ${BUILDARGS[1]} == *"SSOT_ALPHA rule"* && ${BUILDARGS[1]} != *"SSOT_ALPHA v2"* ]] || exit 12
    [ -z "$(fixresume "$FXWT" m "" claude "$(cltools "$FXWT")")" ] || exit 13
    # After switchcode + newtexts, SYSRULES gets v2 and warm session stays invalidated.
    RAN=old OWN=1; noengine() { return 0; }; echo "{\"pid\":$$,\"commit\":\"new\"}" > "$SAYS"
    switchcode c7 fix && newtexts p || exit 14
    SYSRULES="" BUILDARGS=()
    buildargs claude "$FXWT" "$p" && [[ $SYSRULES == *"SSOT_ALPHA v2"* && ${BUILDARGS[1]} != *"SSOT_ALPHA v2"* ]] || exit 15
    [ -z "$(fixresume "$FXWT" m "" claude "$(cltools "$FXWT")")" ] || exit 16
    # 2. Fallback when total assembled static rules exceed SYSRULES_MAX: stays in stdin, no --append-system-prompt.
    SYSRULES_MAX=100 SYSRULES="" BUILDARGS=()
    buildargs claude "$FXWT" "$p" || exit 17
    [ -z "$SYSRULES" ] && [[ ${BUILDARGS[1]} == *"SSOT_ALPHA v2"* ]] || exit 18
    jq -e ".sysRulesHash == null" <<<"$(cltools "$FXWT")" >/dev/null || exit 19
    # 3. Lean: the builder gets ruleFiles in its message, with no --append-system-prompt.
    CARDCTL=$(ctl | jq -c ".buildPrompt = \"lean\"")
    SYSRULES_MAX=65536 SYSRULES="" BUILDLEAN="" LEANSYS="" BUILDARGS=()
    buildargs claude "$FXWT" "$p" || exit 20
    [ "$BUILDLEAN" = 1 ] && [ -z "$SYSRULES" ] && [ -n "$LEANSYS" ] || exit 21
    [[ ${BUILDARGS[1]} == *"win over \`Tests a change needs\`:"*"SSOT_ALPHA v2"*"SSOT_BETA rule"*"private brief"* ]] || exit 22
    [[ $p == *"SSOT_ALPHA v2"* ]] || exit 23
    # An area rule file whose rules name no test, one of them a line that the core rules have too.
    same=$(grep -m 1 "^- Validate untrusted input" "$RULES") || exit 24
    printf "%s\n- Each new column has its fixture.\n" "$same" > "$MAIN/docs/area.md"
    want=$(printf "SSOT_BETA rule\n\n%s" "$(<"$MAIN/docs/area.md")")
    jq ".areas = {\"area.txt\": \"docs/area.md\"}" "$PACK" > "$PACK.new" && mv "$PACK.new" "$PACK" || exit 25
    rules=$(cardrules "{\"number\":7,\"title\":\"area.txt\",\"body\":\"change\"}") || exit 26
    lean=$(leanprompt "$(cardprompt c7 "$hdr" "$rules" "private brief")" c7) || exit 27
    [[ $lean == *"$want"$'"'"'\n\nConveyor card c7. '"'"'* ]] || exit 28
    # Bug it catches (#4813): an issue that names board.js got a lean brief without the redraw and refresh rules of
    # board-state.md, which ask for jsdom checks but have no word a keyword filter looked for.
    want=$(printf "SSOT_BETA rule\n\n%s" "$(<"$MAIN/.conveyor/rules/board-state.md")")
    jq --slurpfile a "$T/$CASE/areas" ".areas = \$a[0]" "$PACK" > "$PACK.new" && mv "$PACK.new" "$PACK" || exit 29
    rules=$(cardrules "{\"number\":7,\"title\":\"Board\",\"body\":\"change .claude/dashboard/panels/board.js\"}") || exit 30
    lean=$(leanprompt "$(cardprompt c7 "$hdr" "$rules" "private brief")" c7) || exit 31
    [[ $lean == *"$want"$'"'"'\n\nConveyor card c7. '"'"'* ]] || { echo "the lean brief for board.js lacks a rule of board-state.md: $lean"; exit 32; }'
  [ "$RC" = 0 ] || fail "ruleFiles prompt/fallback/lean/hash check failed (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug it catches (#3665): agentfiles() failed to mention ruleFiles when card-rules.md was absent and ruleFiles was
# empty, printed the note when card-rules.md existed or ruleFiles was set, or falsely claimed ruleFiles was empty when
# the pack failed validation.
t_rulefilesagent() {
  setup '[]'
  rm -f "$R/.conveyor/card-rules.md"
  fx_in '. "$HERE/lib/setup.sh" && agentfiles'
  grep -qF 'card-rules.md and ruleFiles' "$T/$CASE/run.out" \
    || fail "agentfiles() omitted note when card-rules.md absent and ruleFiles empty: $(cat "$T/$CASE/run.out")"
  mkdir -p "$R/docs" && echo "rule" > "$R/docs/ssot.md"
  tune '.ruleFiles = ["docs/ssot.md"]'
  fx_in '. "$HERE/lib/setup.sh" && agentfiles'
  ! grep -qF 'ruleFiles is empty' "$T/$CASE/run.out" \
    || fail "agentfiles() printed empty-ruleFiles note when ruleFiles is set: $(cat "$T/$CASE/run.out")"
  # Bug caught (E2): an unreadable/invalid pack must not print the false "ruleFiles is empty" note.
  cp "$R/.conveyor/project.json" "$T/$CASE/good.json"
  fx_in 'jq ".bogusField = 1" "$PACK" > "$PACK.tmp" && mv "$PACK.tmp" "$PACK" && . "$HERE/lib/setup.sh" && CMD_RUN=setup.sh agentfiles'
  ! grep -qF 'ruleFiles is empty' "$T/$CASE/run.out" && grep -qF 'not checked: ruleFiles' "$T/$CASE/run.out" \
    || fail "agentfiles() hid pack read failure behind an empty-ruleFiles note: $(cat "$T/$CASE/run.out")"
  mv "$T/$CASE/good.json" "$R/.conveyor/project.json"
  tune '.ruleFiles = []'
  echo "pack rule" > "$R/.conveyor/card-rules.md"
  fx_in '. "$HERE/lib/setup.sh" && agentfiles'
  ! grep -qF 'no .conveyor/card-rules.md' "$T/$CASE/run.out" \
    || fail "agentfiles() printed missing card-rules note when card-rules.md exists: $(cat "$T/$CASE/run.out")"
}

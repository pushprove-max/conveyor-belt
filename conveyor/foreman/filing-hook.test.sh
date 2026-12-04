#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# The plugin's filing and filed hook lines (hooks/hooks.json, filing-hook.sh), as Claude Code runs them, with the shim
# stubbed: the stub notes each start of the engine, then runs this checkout's.
# Bug (#610): every Bash call of the Foreman waited for both hooks' shim to find the project's engine, though nearly
# every call files no issue and the two had nothing to do for it.
set -uo pipefail
SRC=$(cd "$(dirname "$0")" && pwd -P)
ROOT=$(cd "$SRC/../.." && pwd -P)
. "$SRC/../lib/portable.sh"; p_tools # GNU touch -d, as on macOS from Homebrew
B=$(mktemp -d) || exit 1
trap 'rm -rf "$B"' EXIT
cd "$B" || exit 1
unset CONVEYOR_FOREMAN CONVEYOR_FOREMAN_DIR CONVEYOR_FOREMAN_ASK CONVEYOR_MAIN CONVEYOR_MACHINE_ID CLAUDE_PROJECT_DIR
# line <event>: the plugin's one Bash hook line of that event that is filing's or filed's.
line() { jq -er --arg e "$1" '[.hooks[$e][] | select(.matcher == "Bash") | .hooks[].command | select(test("\\bfil(ing|ed)$"))] | select(length == 1)[0]' "$ROOT/hooks/hooks.json"; }
# input <command> [<more, as jq>]: a Bash hook input whose output links issue 41 of example/alpha.
input() { jq -cn --arg c "$1" '{session_id: "s1", tool_use_id: "x", tool_input: {command: $c},
  tool_response: {stdout: "https://github.com/example/alpha/issues/41\n", stderr: ""}} + '"${2:-"{}"}"; }
# case_ <name>: the plugin folder P (the Foreman's scripts, the stub shim) and a project alpha with a research lane's
# folder, which runs filing and filed with no session marked; each record command is noted in calls.
case_() {
  T=$B/$1 M=$B/$1/alpha P=$B/$1/plugin
  fail() { echo "FAIL [$CASE]: $*" >&2; exit 1; }
  export XDG_CONFIG_HOME=$T/config HOME=$T/home CONVEYOR_LANE=research CONVEYOR_FOREMAN_DIR=$T/fd CONVEYOR_MAIN=$M CLAUDE_PROJECT_DIR=$M CLAUDE_PLUGIN_ROOT=$P
  export CONVEYOR_FOREMAN_ASK="echo \"\$CONVEYOR_REPO \$CONVEYOR_CMD\" >> $T/calls; case \$CONVEYOR_CMD in control) echo '{\"start\":\"queue\"}' ;; 'control adopt'*) echo '{\"held\":[41]}' ;; esac"
  mkdir -p "$XDG_CONFIG_HOME/conveyor" "$HOME" "$T/fd" "$P/conveyor" && git init -q "$M" && cp -R "$SRC" "$P/conveyor/foreman" \
    && printf '#!/usr/bin/env bash\necho "$*" >> %q\nexec bash %q/"$1" "${@:2}"\n' "$T/marks" "$ROOT" > "$P/shim.sh" && chmod +x "$P/shim.sh" \
    && jq -n --arg m "$M" '{records: [{repo: "alpha", main: $m}]}' > "$XDG_CONFIG_HOME/conveyor/host.json" || fail "the fixture was not made"
}
. "$SRC/tests/hookout-helper.sh"
run() { hook_stdout "$M" sh -c "$1" <<<"$2"; } # <hook line> <input>: as Claude Code runs a hook; its stdout only

# D1: a Bash call that files no issue: each of the three lines exits 0, prints nothing and starts no engine.
t_quiet() {
CASE=quiet; case_ quiet
for e in PreToolUse PostToolUse PostToolUseFailure; do
  h=$(line "$e") || fail "no one filing or filed Bash hook line of $e in hooks.json"
  out=$(run "$h" "$(input ls "{hook_event_name: \"$e\"}")" 2>"$T/err"); rc=$?
  [ "$rc" = 0 ] && [ -z "$out" ] && [ ! -s "$T/err" ] || fail "the $e line for ls did not end quietly (exit $rc): $out; stderr: $(cat "$T/err")"
done
[ ! -e "$T/marks" ] || fail "a Bash call that files no issue started the engine: $(cat "$T/marks")"
[ ! -e "$T/calls" ] || fail "a Bash call that files no issue reached a record: $(cat "$T/calls")"
}

# D2: a call that files an issue still reaches foreman.sh filing and filed, and the issue is held as before; one run in
# the background is still refused.
t_files() {
CASE=files; case_ files
local c='gh issue create -R example/alpha --title example --body-file body.md'
out=$(run "$(line PreToolUse)" "$(input "$c" '{hook_event_name: "PreToolUse"}')")
[ -z "$out" ] || fail "filing an issue was refused: $out"
grep -qx 'conveyor/foreman/foreman.sh filing' "$T/marks" 2>/dev/null || fail "the filing line did not start foreman.sh filing: $(cat "$T/marks" 2>/dev/null)"
grep -qx 'alpha control start held' "$T/calls" || fail "new issues do not start held before the filing command runs: $(cat "$T/calls")"
out=$(run "$(line PostToolUse)" "$(input "$c" '{hook_event_name: "PostToolUse"}')")
grep -qx 'conveyor/foreman/foreman.sh filed' "$T/marks" || fail "the filed line did not start foreman.sh filed: $(cat "$T/marks")"
grep -qx 'alpha control adopt 41' "$T/calls" || fail "the issue filed is not held: $(cat "$T/calls")"
[ "$(tail -n 1 "$T/calls")" = 'alpha control start queue filed' ] || fail "new issues are not set back to the queue once the filed one is held: $(cat "$T/calls")"
jq -e '.hookSpecificOutput.additionalContext | test("Held in Conveyor \\(alpha: 41\\)")' <<<"$out" >/dev/null || fail "filed did not say the issue is held: $out"
out=$(run "$(line PreToolUse)" "$(input "$c" '{hook_event_name: "PreToolUse", tool_input: {command: $c, run_in_background: true}}')")
jq -e '.hookSpecificOutput.permissionDecision == "deny"' <<<"$out" >/dev/null || fail "a filing command run in the background was not refused: $out"
}

# Bug caught: the hook runner of the filing tests (hook_stdout, tests/hookout-helper.sh) took the hook's stderr in with
# its stdout, so a deny printed only to stderr passed each check that a filing was refused, though Claude Code reads a
# PreToolUse deny on stdout only. A hook line that prints a deny on stderr gives no output, and the deny is on stderr.
t_stderr() {
CASE=stderr; case_ stderr
local h='printf %s\\n "{\"hookSpecificOutput\":{\"permissionDecision\":\"deny\"}}" >&2'
out=$(run "$h" '{}' 2>"$T/err")
[ -z "$out" ] || fail "a deny printed to stderr was taken as the hook's output; hook line: $h; output: $out"
jq -e '.hookSpecificOutput.permissionDecision == "deny"' "$T/err" >/dev/null || fail "the hook's stderr was not passed on; hook line: $h; stderr: $(cat "$T/err")"
}

# A testissue command files through the engine, not gh: its filing hook still starts foreman.sh filing (which refuses a
# fix issue with no Cause section, filing-cause.test.sh), and its filed hook has nothing to do.
t_testissue() {
CASE=testissue; case_ testissue
local c='foreman.sh ask alpha testissue conveyor/x.test.sh Slow body'
out=$(run "$(line PreToolUse)" "$(input "$c" '{hook_event_name: "PreToolUse"}')")
grep -qx 'conveyor/foreman/foreman.sh filing' "$T/marks" 2>/dev/null || fail "the filing line did not start foreman.sh filing; command: $c; marks: $(cat "$T/marks" 2>/dev/null)"
: > "$T/marks"
out=$(run "$(line PostToolUse)" "$(input "$c" '{hook_event_name: "PostToolUse"}')")
[ ! -s "$T/marks" ] || fail "the filed line started the engine; command: $c; marks: $(cat "$T/marks")"
}

# gh's help text, as it prints on a bad flag: an example links issue 42 of another repository.
HELP='unknown flag: --bogus\n\nUsage:  gh issue create [flags]\n\nEXAMPLES\n  # Create an issue under a parent\n  $ gh issue create --parent https://github.com/cli/go-gh/issues/42\n\nLEARN MORE\n'
# hook <event> <command> <tool output as jq>: run the filed line of that event on a command and its output.
hook() { run "$(line "$1")" "$(jq -cn --arg c "$2" --arg e "$1" '{session_id: "s1", tool_use_id: "x", hook_event_name: $e, tool_input: {command: $c}} + '"$3")"; }
# Bug (#1703): a `gh issue create` that failed on a bad flag printed gh's help text, whose example links issue 42 of
# another repository, and filed told the Foreman that issue was not held.
t_failed() {
CASE=failed; case_ failed
local c='gh issue create -R example/alpha --bogus --title example'
out=$(hook PostToolUseFailure "$c" "{error: \"Exit code 1\\n$HELP\"}")
case $out in *'Not held in Conveyor'*) fail "the example link in gh's help text was taken for a filed issue; command: $c; output: $out" ;; esac
! grep -q 'control adopt' "$T/calls" 2>/dev/null || fail "the example link in gh's help text was held; command: $c; calls: $(cat "$T/calls")"
}
# Bug (#1703): with 2>&1 gh's help text is on stdout of a call that ends well (|| true), and a call whose first create
# failed and whose second worked has the help text before the link of the issue it filed (issue 41): that one is held, 42 is not.
t_helpout() {
CASE=helpout; case_ helpout
local c='gh issue create -R example/alpha --bogus --title example 2>&1 || true'
out=$(hook PostToolUse "$c" "{tool_response: {stdout: \"$HELP\", stderr: \"\"}}")
case $out in *'Not held in Conveyor'*) fail "the example link in gh's help text on stdout was taken for a filed issue; command: $c; output: $out" ;; esac
! grep -q 'control adopt' "$T/calls" 2>/dev/null || fail "the example link in gh's help text on stdout was held; command: $c; calls: $(cat "$T/calls")"
c='gh issue create -R example/alpha --bogus --title a 2>&1; gh issue create -R example/alpha --title b --body b'
out=$(hook PostToolUse "$c" "{tool_response: {stdout: \"${HELP}https://github.com/example/alpha/issues/41\\n\", stderr: \"\"}}")
case $out in *'Not held in Conveyor'*) fail "the issue the second create filed was not held; command: $c; output: $out" ;; esac
grep -qx 'alpha control adopt 41' "$T/calls" || fail "the issue the second create filed was not held; command: $c; calls: $(cat "$T/calls" 2>/dev/null)"
! grep -q 'control adopt.* 42\|cli' "$T/calls" || fail "the example link in gh's help text was held; command: $c; calls: $(cat "$T/calls")"
}
# A command that files an issue and then fails (PostToolUseFailure) still holds the issue its output links, in JSON as
# gh api prints it: a filter that kept only a link alone on its line would drop it.
t_failedfiled() {
CASE=failedfiled; case_ failedfiled
local c='gh api repos/example/alpha/issues -f title=example -f body=example; false'
out=$(hook PostToolUseFailure "$c" '{error: "Exit code 1\n{\"url\":\"https://api.github.com/repos/example/alpha/issues/41\",\"html_url\":\"https://github.com/example/alpha/issues/41\",\"number\":41}\n"}')
grep -qx 'alpha control adopt 41' "$T/calls" || fail "an issue filed by a command that then failed was not held; command: $c; output: $out; calls: $(cat "$T/calls" 2>/dev/null)"
}

# Bug (#1917): a filing call another PreToolUse hook refused after filing ran got no filed hook, so its line stayed in
# $SF/in for good, no filing ended with none in flight, and new issues started held for good. refused <age> [legacy]:
# such a call (x1) added that many seconds ago (legacy: by an older engine, its line with no time, the file that old),
# then another filing (x2) runs and ends, the clock set (CONVEYOR_NOW) so its age is exact; the stub keeps alpha's
# start as the control commands set it.
startstub() {
  export CONVEYOR_FOREMAN_ASK="echo \"\$CONVEYOR_REPO \$CONVEYOR_CMD\" >> $T/calls; case \$CONVEYOR_CMD in control) printf '{\"start\":\"%s\"}\n' \"\$(cat $T/start)\" ;; 'control start '*) set -- \$CONVEYOR_CMD; echo \"\$3\" > $T/start ;; 'control adopt'*) echo '{\"held\":[41]}' ;; esac"
  echo queue > "$T/start"
}
refused() {
  local c='gh issue create -R example/alpha --title example --body-file body.md' in now
  startstub; in=$XDG_CONFIG_HOME/conveyor/filing/in; now=$(date +%s)
  out=$(CONVEYOR_NOW=$now run "$(line PreToolUse)" "$(input "$c" '{hook_event_name: "PreToolUse", tool_use_id: "x1"}')")
  [ -z "$out" ] && [ "$(cat "$T/start")" = held ] || fail "the first filing did not set start held; command: $c; output: $out; calls: $(cat "$T/calls")"
  # Bug: a line written with no time never ages out; the filing hook adds its line with the time it was added.
  [ "$(cut -f3,4 "$in")" = "x1"$'\t'"$now" ] || fail "the filing hook did not add its line with its time $now; command: $c; in: $(cat "$in")"
  [ "${2:-}" != legacy ] || { cut -f1-3 "$in" > "$in.new" && mv "$in.new" "$in" && touch -d "@$now" "$in"; } || fail "the older engine's line was not made"
  out=$(CONVEYOR_NOW=$((now + $1)) run "$(line PreToolUse)" "$(input "$c" '{hook_event_name: "PreToolUse", tool_use_id: "x2"}')" 2>>"$T/err")
  case $out in *permissionDecision*) fail "the second filing was refused; command: $c; output: $out" ;; esac
  out+=$(CONVEYOR_NOW=$((now + $1)) run "$(line PostToolUse)" "$(input "$c" '{hook_event_name: "PostToolUse", tool_use_id: "x2"}')" 2>>"$T/err")
}
# D1: a refused filing 601 s old no longer holds start: the next filing's end sets it back to queue, and says so.
t_refusedold() {
CASE=refusedold; case_ refusedold; refused 601
[ "$(cat "$T/start")" = queue ] || fail "a refused filing 601 s old kept start held after another filing ended; command: gh issue create; output: $out; in: $(cat "$XDG_CONFIG_HOME/conveyor/filing/in"); calls: $(cat "$T/calls")"
case $(cat "$T/err") in *'session s1 had no filed hook'*) ;; *) fail "dropping the refused filing's line was not said with its session on stderr; command: gh issue create; stderr: $(cat "$T/err")" ;; esac
[ ! -s "$XDG_CONFIG_HOME/conveyor/filing/in" ] || fail "the refused filing's line was not dropped: $(cat "$XDG_CONFIG_HOME/conveyor/filing/in")"
}
# A refused filing 599 s old may still be in flight: start stays held.
t_refusednew() {
CASE=refusednew; case_ refusednew; refused 599
[ "$(cat "$T/start")" = held ] || fail "a filing 599 s old, maybe still in flight, did not keep start held; output: $out; calls: $(cat "$T/calls")"
}
# An older engine's line has no time: the file's mtime, 601 s ago, counts as its time.
t_refusedlegacy() {
CASE=refusedlegacy; case_ refusedlegacy; refused 601 legacy
[ "$(cat "$T/start")" = queue ] || fail "an older engine's refused filing line, the file 601 s old, kept start held; output: $out; calls: $(cat "$T/calls")"
}
# Bug: ends gave an older engine's line, not yet 600 s old, a time, so that engine (which ends its own filing only by
# its whole 3-field line) could no longer end it, and start stayed held. A line kept is kept whole.
t_refusedlegacynew() {
CASE=refusedlegacynew; case_ refusedlegacynew; refused 599 legacy
local in=$XDG_CONFIG_HOME/conveyor/filing/in
[ "$(cat "$T/start")" = held ] || fail "an older engine's filing 599 s old did not keep start held; output: $out; calls: $(cat "$T/calls")"
[ "$(cat "$in")" = "s1"$'\t'"$T/fd"$'\t'"x1" ] || fail "another filing's end rewrote an older engine's 3-field line it kept; command: gh issue create; in: $(cat "$in")"
}

# A session no longer in the filing role still ends its own filing in flight: filed finds the call's line in $SF/in by
# its first 3 fields, the 4th being its time; an exact match of the whole line would miss it and keep start held.
t_filedmoved() {
CASE=filedmoved; case_ filedmoved; startstub
local c='gh issue create -R example/alpha --title example --body-file body.md'
out=$(run "$(line PreToolUse)" "$(input "$c" '{hook_event_name: "PreToolUse"}')")
[ "$(cat "$T/start")" = held ] || fail "the filing did not set start held; command: $c; output: $out"
out=$(unset CONVEYOR_LANE; run "$(line PostToolUse)" "$(input "$c" '{hook_event_name: "PostToolUse"}')")
[ "$(cat "$T/start")" = queue ] || fail "filed of a session no longer filing did not end its filing; command: $c; output: $out; calls: $(cat "$T/calls")"
}

# The plan gate (pylib/foreman/filing_plan.py): once the Foreman's session opened a plan file, a feature issue filed
# any way but `ask <project> planissues` is refused. Bug caught: the hook refused only a body with a `Plan:` line, so a
# Foreman that read a plan could file its issues one at a time with gh issue create or ask card, and skip the check that
# each item of the plan is in a body. Each case runs the plugin's filing line as the Foreman's (CONVEYOR_FOREMAN=1).
# plancase <name>: case_, the Foreman's session, the plan file $T/plans/plan.md (2 Done-when lines) and the bodies FEAT
# (a feature issue) and FIX (a fix issue: `## What happens now`) in M, which body_read allows. LAUNCHER is the
# foreman.sh path the Foreman's start gives, under the case's own XDG_DATA_HOME.
plancase() {
  CASE=$1; case_ "$1"; export CONVEYOR_FOREMAN=1 XDG_DATA_HOME=$T/data; unset CONVEYOR_LANE
  LAUNCHER=$T/data/conveyor/foreman.sh
  mkdir -p "$T/plans" && printf '# Plan\n## Done when\n- The list loads.\n**Done when:** the page shows.\n' > "$T/plans/plan.md" \
    && printf '## Cause\nThe list is slow.\nBenefit: the list loads fast.\n## Done when\n- The list loads in one second.\n' > "$M/feat.md" \
    && printf '## What happens now\nThe list is empty.\n## Cause\nThe file is never read.\nBenefit: the list shows.\n## Done when\n- The list shows.\n' > "$M/fix.md" \
    || fail "the plan fixture was not made"
  FEAT=$(cat "$M/feat.md") FIX=$(cat "$M/fix.md") TR=$T/t.jsonl
  : > "$TR"
}
# tr_call <id> <tool> <input, as jq>: a tool call of the session, run in $T, added to the transcript TR; with TS set,
# the entry's timestamp is TS.
tr_call() { jq -cn --arg i "$1" --arg n "$2" --arg d "$T" --arg ts "${TS:-}" "{type: \"assistant\", cwd: \$d, message: {content: [{type: \"tool_use\", id: \$i, name: \$n, input: $3}]}} + if \$ts == \"\" then {} else {timestamp: \$ts} end" >> "$TR"; }
# tr_bash <id> <command>: a Bash call of the session, run in $T, added to TR.
tr_bash() { tr_call "$1" Bash "{command: $(jq -cn --arg c "$2" '$c')}"; }
# tr_result <id> <is_error> <output>: the call's result, added to TR.
tr_result() { jq -cn --arg i "$1" --argjson e "$2" --arg o "$3" '{type: "user", message: {content: [{type: "tool_result", tool_use_id: $i, is_error: $e, content: $o}]}}' >> "$TR"; }
# gate <command>: the filing line's output for the command, with TR as the session's transcript.
gate() { run "$(line PreToolUse)" "$(jq -cn --arg c "$1" --arg t "$TR" --arg d "$M" '{session_id: "s1", tool_use_id: "x", hook_event_name: "PreToolUse", cwd: $d, transcript_path: $t, tool_input: {command: $c}}')"; }
# denied <output> <jq test of the reason>: the hook output denies the call (a reason alone does not stop Claude Code
# from running it) with a reason that passes the test.
denied() { jq -e '.hookSpecificOutput | .permissionDecision == "deny" and (.permissionDecisionReason | '"$2"')' <<<"$1" >/dev/null; }
# planned <command> <what> [<plan path>]: the gate denies the command, naming the plan's path ($T/plans/plan.md by
# default) and ask <project> planissues.
planned() {
  local out p=${3:-$T/plans/plan.md}; out=$(gate "$1")
  denied "$out" "contains($(jq -cn --arg p "$p" '$p')) and contains(\"ask <project> planissues\")" \
    || fail "$2 was not denied by the plan gate naming the plan $p and ask <project> planissues; command: $1; transcript: $(cat "$TR"); output: $out"
}
# passes <command> <what>: the gate lets the command through.
passes() { local out; out=$(gate "$1"); [ -z "$out" ] || fail "$2 was refused; command: $1; transcript: $(cat "$TR"); output: $out"; }
GH_FEAT='gh issue create -R example/alpha --title Feature --body-file feat.md'
GH_FIX='gh issue create -R example/alpha --title Fix --body-file fix.md'

t_planread() {
plancase planread
tr_call r1 Read "{file_path: \"$T/plans/plan.md\"}"
planned "$GH_FEAT" "gh issue create of a feature body after a Read of the plan"
planned "foreman.sh ask alpha card Feature '$FEAT'" "ask card of a feature body"
planned "foreman.sh ask alpha testissue conveyor/x.test.sh Feature '$FEAT'" "ask testissue of a feature body"
# A fix issue is not a plan's work: it goes through.
passes "$GH_FIX" "gh issue create of a fix body"
passes "foreman.sh ask alpha card Fix '$FIX'" "ask card of a fix body"
# Bug caught: a card's fix body that quotes the testissue command was read as a testissue filing, and refused.
passes "foreman.sh ask alpha card Fix '${FIX/$'\n'## Cause/$'\n'The ask alpha testissue command fails.$'\n'## Cause}'" \
  "ask card of a fix body that mentions ask alpha testissue"
# Bug caught: a search whose quoted pattern is the words `ask alpha card` was read as a card filing, and refused.
passes "grep -F 'ask alpha card' conveyor/foreman/filing-hook.test.sh" "a grep for the words ask alpha card"
passes "rg -n 'ask alpha card' conveyor/foreman/filing-hook.test.sh" "an rg for the words ask alpha card"
passes "grep -q 'ask alpha card' conveyor/foreman/filing-hook.test.sh && echo found" "a grep for ask alpha card and an echo"
passes "grep -F \"ask alpha card\" ../conveyor/foreman/filing-hook.test.sh" "a grep in double quotes of a path with .."
passes "grep -F 'ask alpha card' x | wc -l" "a grep for ask alpha card into a pipe"
# Only the search's own pattern is text: a card filed after it, piped to, in a heredoc's command, in a $(...) or in
# bash -c is still a filing.
planned "grep -F 'ask alpha card' x; foreman.sh ask alpha card Feature '$FEAT'" "ask card of a feature body after a grep"
planned "grep -F 'ask alpha card' x && foreman.sh ask alpha card Feature '$FEAT'" "ask card of a feature body after grep &&"
planned "grep -F 'ask alpha card' x | foreman.sh ask alpha card Feature '$FEAT'" "ask card of a feature body after grep |"
planned "grep -f - x <<'EOF'"$'\n'"y"$'\n'"EOF"$'\n'"foreman.sh ask alpha card Feature '$FEAT'" \
  "ask card of a feature body after a grep with a heredoc"
planned "grep -F 'ask alpha card' ../x && ../foreman.sh ask alpha card Feature '$FEAT'" "ask card of a feature body by a path with .."
# Bug caught: a grep in a comment, or in a quote after `;`, was read as a search, and the card words after it as its
# pattern, so the card filing went through.
planned "# ; grep -F '"$'\n'"foreman.sh ask alpha card Feature '$FEAT'" "ask card of a feature body after a comment with a grep"
planned "X='a;grep -F '; foreman.sh ask alpha card Feature '$FEAT'" "ask card of a feature body after a quote with a grep"
planned "grep -F x \"\$(foreman.sh ask alpha card Feature '$FEAT')\"" "ask card of a feature body in a grep's \$(...)"
planned "bash -c \"foreman.sh ask alpha card Feature '$FEAT'\"" "ask card of a feature body in bash -c"
}

# Each Bash way of opening the plan, its path relative to the call's folder; a Markdown file with one Done-when line is
# no plan, and a path that is no longer there is one. Bug caught too: an opener after a prefix (`LC_ALL=C sed`) was not
# read as one, as only a command's first word counted, so that read let the next feature filing through.
t_planbash() {
plancase planbash
local c
for c in 'cat plans/plan.md' 'sed -n 1,5p plans/plan.md' 'head -n 3 plans/plan.md' 'tail plans/plan.md' 'less plans/plan.md' \
  "awk '{print}' plans/plan.md" 'cp plans/plan.md /tmp/x.txt' 'git status && cat plans/plan.md | wc -l' \
  "LC_ALL=C sed -n '1,80p' plans/plan.md"; do
  : > "$TR"; tr_bash b1 "$c"
  planned "$GH_FEAT" "a feature filing after the Bash call $c"
done
: > "$TR"; printf '## Done when\n- One line.\n' > "$T/plans/one.md"; tr_bash b1 'cat plans/one.md'
passes "$GH_FEAT" "a feature filing after a cat of a file with one Done-when line (no plan)"
: > "$TR"; tr_bash b1 'cat plans/gone.md'
planned "$GH_FEAT" "a feature filing after a cat of a path that is no longer there" "$T/plans/gone.md"
}

# A later planissues run of the plan that ended with exit 0 files it, while the plan is as that run's Plan filed: line
# says. Each run is recorded as the real one runs: the launcher's path, each body from a file, and the output
# planissues prints (an issue link, then the Plan filed: line with the plan's absolute path).
t_planfiled() {
plancase planfiled
local sha run abs; sha=$(p_sha256 < "$T/plans/plan.md" | cut -c1-12) abs=$(cd "$T/plans" && pwd -P)/plan.md
run="bash $LAUNCHER ask alpha planissues $T/plans/plan.md One \"\$(cat feat.md)\""
tr_call r1 Read "{file_path: \"$T/plans/plan.md\"}"
# Bug caught: a run that failed (here it lost its connection after it printed the line) taken as filing the plan.
tr_bash p1 "$run"
tr_result p1 true "Exit code 255"$'\n'"https://github.com/example/alpha/issues/7"$'\n'"Plan filed: $abs $sha"
planned "$GH_FEAT" "a feature filing after a planissues run that failed"
tr_bash p2 "$run"
tr_result p2 false "https://github.com/example/alpha/issues/7"$'\n'"Plan filed: $abs $sha"
passes "$GH_FEAT" "gh issue create of a feature body after the plan was filed"
passes "foreman.sh ask alpha card Feature '$FEAT'" "ask card of a feature body after the plan was filed"
passes "foreman.sh ask alpha testissue conveyor/x.test.sh Feature '$FEAT'" "ask testissue of a feature body after the plan was filed"
printf -- '- A new item.\n' >> "$T/plans/plan.md"
planned "$GH_FEAT" "a feature filing after the plan changed since its planissues run"
planned "foreman.sh ask alpha card Feature '$FEAT'" "ask card of a feature body after the plan changed"
# A planissues run before the plan was opened does not file it.
: > "$TR"; sha=$(p_sha256 < "$T/plans/plan.md" | cut -c1-12)
tr_bash p1 "$run"
tr_result p1 false "https://github.com/example/alpha/issues/8"$'\n'"Plan filed: $abs $sha"
tr_call r1 Read "{file_path: \"$T/plans/plan.md\"}"
planned "$GH_FEAT" "a feature filing after a planissues run that came before the plan was opened"
}

# The ask runs in the project's main checkout, so the run's plan path is read there, not in the session's folder: a
# plan in M read by its absolute path and filed as `planissues plan.md` from the session's folder T is filed. Bug
# caught: the gate made the run's path absolute against T, so it named another file and kept refusing feature filings
# after the real run ended with exit 0.
t_planmain() {
plancase planmain
local sha; cp "$T/plans/plan.md" "$M/plan.md" && sha=$(p_sha256 < "$M/plan.md" | cut -c1-12) || fail "the plan in M was not made"
tr_call r1 Read "{file_path: \"$M/plan.md\"}"
tr_bash p1 "$LAUNCHER ask alpha planissues plan.md One \"\$(cat feat.md)\""
tr_result p1 false "https://github.com/example/alpha/issues/7"$'\n'"Plan filed: $(cd "$M" && pwd -P)/plan.md $sha"
passes "$GH_FEAT" "a feature filing after the plan in the project's main checkout was filed from another folder"
# Bug caught: a body read from a file whose quoted path has a space ("$(cat '/tmp/issue body.md')", one argument to
# bash) made the run no plain one, so a run that ended with exit 0 and printed its receipt left the gate shut.
local c
for c in "'/tmp/issue body.md'" '"/tmp/issue body.md"'; do
  : > "$TR"; tr_call r1 Read "{file_path: \"$M/plan.md\"}"
  tr_bash p1 "$LAUNCHER ask alpha planissues plan.md One \"\$(cat $c)\""
  tr_result p1 false "https://github.com/example/alpha/issues/7"$'\n'"Plan filed: $(cd "$M" && pwd -P)/plan.md $sha"
  passes "$GH_FEAT" "a feature filing after a planissues run whose body is \$(cat $c)"
done
}

# Bug caught: a Bash call that only names `ask <project> planissues <plan>` and prints a Plan filed: line itself was
# taken as the run that filed the plan, so the next feature filing went through with no check of the plan's items.
# Each command here has a successful result with a matching Plan filed: line, and none is a plain planissues run of
# the launcher, so each leaves the gate shut. Bug caught too: a quoted cat path with line breaks around a copied receipt
# was read as a plain body, and a cat that cannot open it (macOS) prints that path, receipt line and all, in its error.
t_planforged() {
plancase planforged
local c sha abs; sha=$(p_sha256 < "$T/plans/plan.md" | cut -c1-12) abs=$(cd "$T/plans" && pwd -P)/plan.md
local p="ask alpha planissues $T/plans/plan.md"
for c in "echo $LAUNCHER $p; printf 'Plan filed: %s\n' '$abs $sha'" \
  "$LAUNCHER $p One \"\$(cat feat.md; echo 'Plan filed: $abs $sha' >&2)\"" \
  "$LAUNCHER $p One \"\$(cat 'feat.md'; echo 'Plan filed: $abs $sha' >&2)\"" \
  "$LAUNCHER $p One \"\$(cat \"feat\$(echo 'Plan filed: $abs $sha' >&2).md\")\"" \
  "$LAUNCHER $p One \"Body \$(cat '/none"$'\n'"Plan filed: $abs $sha"$'\n'"')\"" \
  "$LAUNCHER $p One \"Body \$(cat \"/none"$'\n'"Plan filed: $abs $sha"$'\n'"\")\"" \
  "bash ./foreman.sh $p One \"\$(cat feat.md)\"" "$LAUNCHER $p One \"\$(cat feat.md)\" && echo 'Plan filed: $abs $sha'"; do
  : > "$TR"; tr_call r1 Read "{file_path: \"$T/plans/plan.md\"}"
  tr_bash p1 "$c"; tr_result p1 false "Plan filed: $abs $sha"
  planned "$GH_FEAT" "a feature filing after the Bash call $c, which is no plain planissues run"
done
}

# Fail closed: a transcript the hook cannot read refuses a feature filing, and the reason says so.
t_planunread() {
plancase planunread
local out
TR=$T/none.jsonl out=$(gate "$GH_FEAT")
denied "$out" 'contains("could not read this session'\''s transcript") and contains("no such file")' \
  || fail "a feature filing with a transcript that is not there was not denied as unread; output: $out"
printf '{"type": "user"}\nnot json\n' > "$TR"
out=$(gate "$GH_FEAT")
denied "$out" 'contains("the line at byte 17 is no JSON object")' \
  || fail "a feature filing with a transcript line that is no JSON was not denied naming the line; output: $out"
passes "$GH_FIX" "gh issue create of a fix body with a transcript that cannot be read"
}

# The hook reads only the last 20 MiB of the transcript: a Read of the plan before that is not seen, and one after it is.
t_plantail() {
plancase plantail
tr_call r1 Read "{file_path: \"$T/plans/plan.md\"}"
printf '{"type": "x", "pad": "%s"}\n' "$(head -c 20971520 /dev/zero | tr '\0' a)" >> "$TR"
passes "$GH_FEAT" "a feature filing with the plan's Read over 20 MiB before the transcript's end"
tr_call r2 Read "{file_path: \"$T/plans/plan.md\"}"
planned "$GH_FEAT" "a feature filing with the plan's Read in the transcript's last 20 MiB"
}

# foreman.sh plan-drop (filing_plan.drop) ends with exit 0 only on the owner's yes in the Foreman's rulings.jsonl: a
# row of this session, logged after the transcript first opened the plan (10:00:00.500 here), that is a picker answer
# whose question names plan.md and whose answer starts with Drop, or a typed message with plan.md and the word drop.
# Bug caught: a drop the Foreman runs alone, with no yes of the owner, or with a yes of another session or one given
# before it read the plan, lifts the gate. This shell stands for the session's Claude process (common.py cc_pid finds
# Claude Code's sessions/<pid>.json of an ancestor), and the transcript is where Claude Code keeps session s1's.
t_plandrop() {
plancase plandrop
local cc=$T/cc R=$T/fd/rulings.jsonl before out
export CLAUDE_CONFIG_DIR=$cc; TR=$cc/projects/p/s1.jsonl
mkdir -p "$cc/sessions" "$cc/projects/p" && jq -cn --argjson p $$ '{pid: $p, sessionId: "s1"}' > "$cc/sessions/$$.json" \
  || fail "the session fixture was not made"
TS=2026-12-04T10:00:00.500Z tr_call r1 Read "{file_path: \"$T/plans/plan.md\"}"
# ruling <session> <utc> <source> <question, "" for none> <answer>: a row of the log ruling-log.sh writes.
ruling() { jq -cn --arg s "$1" --arg u "$2" --arg src "$3" --arg q "$4" --arg a "$5" \
  '{id: "r-\($u)", utc: $u, session: $s, source: $src, question: (if $q == "" then null else $q end), answer: $a}' >> "$R"; }
drop() { (cd "$T" && bash "$SRC/foreman.sh" plan-drop plans/plan.md) 2>"$T/err"; }
snap() { ls -lR "$T/fd" "$cc" "$T/plans"; }
before=$(snap)
out=$(drop) && fail "plan-drop with no rulings.jsonl ended with exit 0; command: plan-drop plans/plan.md; output: $out"
grep -qF "$R holds no row of session s1 logged after 2026-12-04T10:00:00Z" "$T/err" && grep -qF '("source": "ask") whose question names plan.md and whose answer starts with "Drop"' "$T/err" \
  && grep -qF '("source": "prompt") that holds plan.md and the word "drop"' "$T/err" \
  || fail "plan-drop with no yes did not name what it looked for; command: plan-drop plans/plan.md; stderr: $(cat "$T/err")"
[ "$(snap)" = "$before" ] || fail "plan-drop with no yes wrote a file; command: plan-drop plans/plan.md; before: $before; after: $(snap)"
# No row here is a yes: another session's, one before the plan was opened, one in the second it was opened (a utc is
# whole seconds), a picker answer that does not start with Drop, a question with no file name, typed messages
# with no file name or with no word drop, and a picker answer and a typed message that name only other-plan.md (bug
# caught: the owner's yes to drop another plan whose name ends with plan.md taken as a yes to drop plan.md).
ruling s1 2026-12-04T10:00:05Z ask 'Drop other-plan.md?' 'Drop it'
ruling s1 2026-12-04T10:00:05Z prompt '' 'drop other-plan.md'
ruling s2 2026-12-04T10:00:05Z ask 'Drop plan.md?' 'Drop it'
ruling s1 2026-12-04T09:59:00Z ask 'Drop plan.md?' 'Drop it'
ruling s1 2026-12-04T10:00:00Z prompt '' 'drop plan.md'
ruling s1 2026-12-04T10:00:05Z ask 'Drop plan.md?' 'Keep it, drop nothing'
ruling s1 2026-12-04T10:00:05Z ask 'Drop the plan?' 'Drop'
ruling s1 2026-12-04T10:00:05Z prompt '' 'drop the plan'
ruling s1 2026-12-04T10:00:05Z prompt '' 'plan.md: dropping it is fine'
cp "$R" "$T/noyes" && before=$(snap) || fail "the rulings fixture was not kept"
out=$(drop) && fail "plan-drop ended with exit 0 on rows that are no yes; command: plan-drop plans/plan.md; rulings: $(cat "$R"); output: $out"
[ "$(snap)" = "$before" ] || fail "plan-drop with no yes wrote a file; command: plan-drop plans/plan.md; after: $(snap)"
ruling s1 2026-12-04T10:00:01Z ask 'File plan.md, or drop it?' 'drop: file none of it'
out=$(drop) || fail "plan-drop with the owner's picker yes did not end with exit 0; command: plan-drop plans/plan.md; rulings: $(cat "$R"); stderr: $(cat "$T/err")"
case $out in *"$(cd "$T/plans" && pwd -P)/plan.md is dropped"*) ;; *) fail "plan-drop with a picker yes did not name the plan; command: plan-drop plans/plan.md; output: $out" ;; esac
cp "$T/noyes" "$R" && ruling s1 2026-12-04T10:00:09Z prompt '' 'Please DROP plan.md, we will not build it' && before=$(snap) || fail "the typed yes was not made"
out=$(drop) || fail "plan-drop with the owner's typed yes did not end with exit 0; command: plan-drop plans/plan.md; rulings: $(cat "$R"); stderr: $(cat "$T/err")"
[ "$(snap)" = "$before" ] || fail "plan-drop with a yes wrote a file; command: plan-drop plans/plan.md; after: $(snap)"
# Fail closed with the yes still logged: an opening entry with no time cannot be ordered before the yes, and with no
# transcript there is no opening to order it after.
: > "$TR"; tr_call r1 Read "{file_path: \"$T/plans/plan.md\"}"
out=$(drop) && fail "plan-drop ended with exit 0 though the entry that opened the plan gives no time; command: plan-drop plans/plan.md; output: $out"
grep -qF 'first opened' "$T/err" && grep -qF 'gives no time' "$T/err" || fail "plan-drop did not say the opening gives no time; stderr: $(cat "$T/err")"
rm -f "$TR"; out=$(drop) && fail "plan-drop with no transcript ended with exit 0; command: plan-drop plans/plan.md; output: $out"
grep -qF 'no transcript of session s1' "$T/err" || fail "plan-drop with no transcript did not say so; stderr: $(cat "$T/err")"
}

# The filing hook counts a plan as done once a later plan-drop run of its path ended with exit 0, and only a plain run
# of the launcher counts. Bug caught: a failed run, a drop of another plan, or a command that only names plan-drop and
# ends with exit 0 taken as the owner's yes, so the Foreman could drop a plan alone.
t_plandropgate() {
plancase plandropgate
local d="bash $LAUNCHER plan-drop plans/plan.md" c ok
# ok: the result of a plan-drop run that ended with exit 0, as plan-drop prints it (filing_plan.DROPPED).
ok="plan-drop: $(cd "$T/plans" && pwd -P)/plan.md is dropped in this session by the owner's yes (r-1, 2026-12-04T10:00:01Z): feature filings go through again once no other plan this session opened is left unfiled"
tr_call r1 Read "{file_path: \"$T/plans/plan.md\"}"
tr_bash d1 "$d"; tr_result d1 true "Exit code 1"$'\n'"plan-drop: refused, nothing changed"
planned "$GH_FEAT" "a feature filing after a plan-drop run that failed"
for c in "$LAUNCHER plan-drop plans/other.md" "echo $d" "$d; true" "bash ./foreman.sh plan-drop plans/plan.md" "$LAUNCHER plan-drop \$HOME/plan.md"; do
  tr_bash d2 "$c"; tr_result d2 false "$ok"
  planned "$GH_FEAT" "a feature filing after the Bash call $c, which is no plain plan-drop run of the plan"
done
# Bug caught: a run that only started is taken as one that ended with exit 0. A Bash call run in the background has a
# result that is no error as soon as it starts, and its result has no line of plan-drop's; nor does one whose output
# names another plan as dropped.
tr_bash d4 "$d"; tr_result d4 false "Command running in background with ID: b1. Output is being written to: /tmp/b1.output"
planned "$GH_FEAT" "a feature filing after a plan-drop run that was only started in the background"
tr_bash d5 "$d"; tr_result d5 false "${ok/plan.md is/other.md is}"
planned "$GH_FEAT" "a feature filing after a plan-drop run whose output names another plan as dropped"
tr_bash d3 "$d"; tr_result d3 false "$ok"
passes "$GH_FEAT" "gh issue create of a feature body after the plan was dropped"
passes "foreman.sh ask alpha card Feature '$FEAT'" "ask card of a feature body after the plan was dropped"
# A drop before the plan was opened does not drop it.
: > "$TR"; tr_bash d1 "$d"; tr_result d1 false "$ok"; tr_call r1 Read "{file_path: \"$T/plans/plan.md\"}"
planned "$GH_FEAT" "a feature filing after a plan-drop run that came before the plan was opened"
}

cases=(quiet files stderr testissue failed helpout failedfiled refusedold refusednew refusedlegacy refusedlegacynew filedmoved planread planbash planfiled planmain planforged planunread plantail plandrop plandropgate)
# The cases CONVEYOR_SHELL_TEST_CASE names (comma-separated), as the runner selects them; all of them with none set.
SEL=${CONVEYOR_SHELL_TEST_CASE:-${cases[*]}}; SEL=${SEL//,/ }
for c in $SEL; do case " ${cases[*]} " in *" $c "*) ;; *) echo "unknown case $c" >&2; exit 2 ;; esac; done
read -ra cases <<<"$SEL"
for c in "${cases[@]}"; do (t_"$c" && : > "$B/$c.passed") > "$B/$c.out" 2>&1 & done
wait
. "$SRC/tests/casesreport-helper.sh"
casesreport "$B" '' "${cases[@]}" || exit 1
echo "ok [filing-hook]"

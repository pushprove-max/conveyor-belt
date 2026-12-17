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
# folder, which runs filing and filed with no session marked; each record command is noted in calls. alpha holds the
# body.md the filings name so the research lane can check it.
fail() { echo "FAIL [$CASE]: $*" >&2; exit 1; }
case_() {
  T=$B/$1 M=$B/$1/alpha P=$B/$1/plugin
  export XDG_CONFIG_HOME=$T/config HOME=$T/home CONVEYOR_LANE=research CONVEYOR_FOREMAN_DIR=$T/fd CONVEYOR_MAIN=$M CLAUDE_PROJECT_DIR=$M CLAUDE_PLUGIN_ROOT=$P
  # The judge of a filing in a host project (plugin-issue --judge, pylib/foreman/plugin_issue.py) answers that the issue is
  # the project's own.
  export CONVEYOR_FOREMAN_ASK="echo \"\$CONVEYOR_REPO \$CONVEYOR_CMD\" >> $T/calls; case \$CONVEYOR_CMD in control) echo '{\"start\":\"queue\"}' ;; 'control adopt'*) echo '{\"held\":[41]}' ;; 'plugin-issue --judge') echo 'project: it is about the project code' ;; esac"
  mkdir -p "$XDG_CONFIG_HOME/conveyor" "$HOME" "$T/fd" "$P/conveyor" && git init -q "$M" && cp -R "$SRC" "$P/conveyor/foreman" \
    && printf '#!/usr/bin/env bash\necho "$*" >> %q\nexec bash %q/"$1" "${@:2}"\n' "$T/marks" "$ROOT" > "$P/shim.sh" && chmod +x "$P/shim.sh" \
    && jq -n --arg m "$M" '{records: [{repo: "alpha", main: $m}]}' > "$XDG_CONFIG_HOME/conveyor/host.json" \
    && printf 'Benefit: the pane fits.\n## Done when\n- The pane fits the window.\n' > "$M/body.md" || fail "the fixture was not made"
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

# The dispatcher skipped ordinary and Fast sessions before the filing checks could refuse a malformed issue.
t_interactive() {
CASE=interactive; case_ interactive
local c='gh issue create -R example/alpha --title example --body-file body.md' out
unset CONVEYOR_LANE CONVEYOR_FOREMAN
out=$(run "$(line PreToolUse)" "$(input "$c")")
[ -z "$out" ] && [ ! -e "$XDG_CONFIG_HOME/conveyor/filing/in" ] || fail "unexpected refusal or hold for $c: $out"
printf 'Benefit: the pane fits.\n' > "$M/body.md"
for lane in ordinary fast; do
  if [ "$lane" = fast ]; then export CONVEYOR_LANE=fast; fi
  out=$(run "$(line PreToolUse)" "$(input "$c")")
  jq -e '.hookSpecificOutput | .permissionDecision == "deny" and (.permissionDecisionReason | contains("Done when"))' <<<"$out" >/dev/null \
    || fail "$lane session skipped Done when for $c: $out"
done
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
# Bug caught: the watcher's wake of new held issues the Foreman did not file named the Foreman's own filing too, as
# nothing noted which issues its filing hook filed (filed.txt, read by common.filed_of()).
grep -qx 'alpha 41' "$T/fd/filed.txt" 2>/dev/null || fail "filed did not note issue 41 of alpha as the Foreman's own: $(cat "$T/fd/filed.txt" 2>&1)"
out=$(run "$(line PreToolUse)" "$(input "$c" '{hook_event_name: "PreToolUse", tool_input: {command: $c, run_in_background: true}}')")
jq -e '.hookSpecificOutput.permissionDecision == "deny"' <<<"$out" >/dev/null || fail "a filing command run in the background was not refused: $out"
}

# Bug caught: the hook runners of the filing tests (run() and hook(), before tests/hookout-helper.sh's hook_stdout) ran
# the hook with 2>&1, so a deny printed only to stderr passed each check that a filing was refused, though Claude Code
# reads a PreToolUse deny on stdout only. A hook line that prints a deny on stderr gives no output, and the deny is on
# stderr. The line goes through run(), the runner the filing cases use; it runs only printf, so it needs no filing
# fixture: the file's own folder B is its working folder (M, which run() reads).
t_stderr() {
CASE=stderr
local h='printf %s\\n "{\"hookSpecificOutput\":{\"permissionDecision\":\"deny\"}}" >&2' M=$B
out=$(run "$h" '{}' 2>"$B/stderr.err")
[ -z "$out" ] || fail "a deny printed to stderr was taken as the hook's output; hook line: $h; output: $out"
jq -e '.hookSpecificOutput.permissionDecision == "deny"' "$B/stderr.err" >/dev/null || fail "the hook's stderr was not passed on; hook line: $h; stderr: $(cat "$B/stderr.err")"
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
case $out in *'Not held in Conveyor'*) fail "filed named an issue as not held (the example link in gh's help text taken for a filed issue?); command: $c; output: $out" ;; esac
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
# start as the control commands set it. BASE, when set, is the time x1 is added at (default now).
startstub() {
  export CONVEYOR_FOREMAN_ASK="echo \"\$CONVEYOR_REPO \$CONVEYOR_CMD\" >> $T/calls; case \$CONVEYOR_CMD in control) printf '{\"start\":\"%s\"}\n' \"\$(cat $T/start)\" ;; 'control start '*) set -- \$CONVEYOR_CMD; echo \"\$3\" > $T/start ;; 'control adopt'*) echo '{\"held\":[41]}' ;; 'plugin-issue --judge') echo 'project: it is about the project code' ;; esac"
  echo queue > "$T/start"
}
refused() {
  local c='gh issue create -R example/alpha --title example --body-file body.md' in now
  startstub; in=$XDG_CONFIG_HOME/conveyor/filing/in; now=${BASE:-$(date +%s)}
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

# Bug caught (self-heals list): an older engine's line takes its age from $SF/in's mtime, and each filing of this
# engine wrote the file, so it made that line young again: with filings under 600 s apart, the refused line stayed and
# start stayed held. x1, the older engine's, is added 601 s ago (the file that old: the mtime is real time); x2 runs
# and ends 300 s later, then x3 now, 601 s after x1: x1's line goes and x3's end sets start back to queue.
t_refusedlegacyreset() {
CASE=refusedlegacyreset; case_ refusedlegacyreset
local c='gh issue create -R example/alpha --title example --body-file body.md' at
at=$(($(date +%s) - 601)); BASE=$at refused 300 legacy
[ "$(cat "$T/start")" = held ] || fail "an older engine's filing 300 s old did not keep start held; output: $out; calls: $(cat "$T/calls")"
out=$(CONVEYOR_NOW=$((at + 601)) run "$(line PreToolUse)" "$(input "$c" '{hook_event_name: "PreToolUse", tool_use_id: "x3"}')" 2>>"$T/err")
out+=$(CONVEYOR_NOW=$((at + 601)) run "$(line PostToolUse)" "$(input "$c" '{hook_event_name: "PostToolUse", tool_use_id: "x3"}')" 2>>"$T/err")
[ "$(cat "$T/start")" = queue ] || fail "an older engine's refused filing 601 s old kept start held, as x2's filing 300 s later made its file young; command: $c; output: $out; in: $(cat "$XDG_CONFIG_HOME/conveyor/filing/in"); calls: $(cat "$T/calls")"
}

# Self-heals entry hb46a1151133c. Bug caught: a pinned older engine writes $SF/in without keep_mtime(), so once this
# engine saw a refused 3-field row at at+100 (mtime at) and the pinned engine later ran a filing at at+300 (resetting
# $SF/in's mtime to at+300), ends() read only the new mtime at at+601 and left start Held.
t_refusedlegacypinned() {
CASE=refusedlegacypinned; case_ refusedlegacypinned
local c='gh issue create -R example/alpha --title example --body-file body.md' in=$XDG_CONFIG_HOME/conveyor/filing/in at
at=$(($(date +%s) - 601)); BASE=$at refused 100 legacy
[ "$(cat "$T/start")" = held ] || fail "an older engine's filing 100 s old did not keep start held; output: $out; calls: $(cat "$T/calls")"
# Pinned older engine starts and ends another filing at at+300 without keep_mtime(), advancing $SF/in's mtime.
touch -d "@$((at + 300))" "$in" || fail "could not advance mtime of $in"
out=$(CONVEYOR_NOW=$((at + 601)) run "$(line PreToolUse)" "$(input "$c" '{hook_event_name: "PreToolUse", tool_use_id: "x3"}')" 2>>"$T/err")
out+=$(CONVEYOR_NOW=$((at + 601)) run "$(line PostToolUse)" "$(input "$c" '{hook_event_name: "PostToolUse", tool_use_id: "x3"}')" 2>>"$T/err")
[ "$(cat "$T/start")" = queue ] || fail "an older engine's refused filing 601 s old kept start held after a pinned engine reset mtime at +300; command: $c; output: $out; in: $(cat "$in"); calls: $(cat "$T/calls")"
[ ! -e "$XDG_CONFIG_HOME/conveyor/filing/seen" ] || fail "seen sidecar was not cleaned up once no legacy row remained"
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

# The plan gate is off (owner 2026-12-04): it counted any Markdown file the session read, and paths that are not there,
# as open plans, and it refused fix issues filed with ask card. A Foreman that opened a plan still files feature issues.
# plancase <name>: case_, the Foreman's session, the plan file $T/plans/plan.md (2 Done-when lines) and the bodies FEAT
# (a feature issue) and FIX (a fix issue: `## What happens now`) in M, which body_read allows. LAUNCHER is the
# foreman.sh path the Foreman's start gives, under the case's own XDG_DATA_HOME.
plancase() {
  CASE=$1; case_ "$1"; export CONVEYOR_FOREMAN=1 XDG_DATA_HOME=$T/data; unset CONVEYOR_LANE
  LAUNCHER=$T/data/conveyor/foreman.sh
  mkdir -p "$T/plans" && printf '# Plan\n## Done when\n- The list loads.\n**Done when:** the page shows.\n' > "$T/plans/plan.md" \
    && printf '## Cause\nThe list is slow.\nBenefit: the list loads fast.\n## Done when\n- The list loads in one second.\n' > "$M/feat.md" \
    && printf '## What happens now\nThe list is empty.\n## Cause\nThe file is never loaded.\nBenefit: the list shows.\n## Done when\n- The list shows.\n' > "$M/fix.md" \
    || fail "the plan fixture was not made"
  FEAT=$(cat "$M/feat.md") FIX=$(cat "$M/fix.md") TR=$T/t.jsonl
  : > "$TR"
}
# tr_call <id> <tool> <input, as jq>: a tool call of the session, run in $T, added to the transcript TR; with TS set,
# the entry's timestamp is TS.
tr_call() { jq -cn --arg i "$1" --arg n "$2" --arg d "$T" --arg ts "${TS:-}" "{type: \"assistant\", cwd: \$d, message: {content: [{type: \"tool_use\", id: \$i, name: \$n, input: $3}]}} + if \$ts == \"\" then {} else {timestamp: \$ts} end" >> "$TR"; }
# gate <command>: the filing line's output for the command, with TR as the session's transcript.
gate() { run "$(line PreToolUse)" "$(jq -cn --arg c "$1" --arg t "$TR" --arg d "$M" '{session_id: "s1", tool_use_id: "x", hook_event_name: "PreToolUse", cwd: $d, transcript_path: $t, tool_input: {command: $c}}')"; }
# passes <command> <what>: the gate lets the command through.
passes() { local out; out=$(gate "$1"); [ -z "$out" ] || fail "$2 was refused; command: $1; transcript: $(cat "$TR"); output: $out"; }
GH_FEAT='gh issue create -R example/alpha --title Feature --body-file feat.md'
GH_FIX='gh issue create -R example/alpha --title Fix --body-file fix.md'

# The plan gate is off: a session that read a plan file, and one more Markdown path that is not there, files a feature
# issue by gh and by ask card, and a fix issue by ask card. Bug caught: the gate refused these filings (owner 2026-12-04).
t_plangateoff() {
plancase plangateoff
tr_call r1 Read "{file_path: \"$T/plans/plan.md\"}"; tr_call r2 Read "{file_path: \"$T/plans/gone.md\"}"
passes "$GH_FEAT" "gh issue create of a feature body after the session read a plan"
passes "foreman.sh ask alpha card Feature '$FEAT'" "ask card of a feature body after the session read a plan"
passes "foreman.sh ask alpha card Fix '$FIX'" "ask card of a fix body after the session read a plan"
}

# The mockup Controls check (pylib/foreman/filing_actions.py), before the Data check, through the plugin's hook line.
# Bug caught: an issue that builds mockup lines passed every check with no word on what its buttons do and Done-when
# lines that only test what the Board shows, so a card built buttons that called the wrong thing or nothing.
# refuses <file> <text>: the filing of the body file in M is denied with exactly that reason.
refuses() {
  local c="gh issue create -R example/alpha --title Panel --body-file $1" out
  out=$(gate "$c")
  [ "$(jq -r '.hookSpecificOutput.permissionDecision' <<<"$out")" = deny ] \
    && [ "$(jq -r '.hookSpecificOutput.permissionDecisionReason' <<<"$out")" = "$2" ] \
    || fail "the filing was not refused with the expected text; command: $c; body: $(cat "$M/$1"); output: $out"
}
t_actions() {
plancase actions
local base=$'## Cause\nThe plan panel has no buttons.\nBenefit: the owner reviews a plan.\n' act
act=$'## Controls\n- "Review plan": starts a review round; the panel shows its status.\n- "Plan": no action\n'
printf '%sMockup lines: M3-M9\n## Done when\n- The panel shows.\n' "$base" > "$M/none.md" \
  && printf '%sMockup lines: M3-M9\n%s## Done when\n- A test clicks "Review Plan" and sees the round.\n- The panel shows "Review plan".\n' "$base" "$act" > "$M/nowork.md" \
  && printf '%sMockup lines: M3-9\n%s## Data\n- none: this part draws no data\n## Done when\n- A test clicks "Review plan" and sees the review round start.\n' "$base" "$act" > "$M/good.md" \
  && sed 's/^Mockup lines: M3-9$/Mockup lines: M3-M9/' "$M/good.md" > "$M/nonemform.md" \
  && printf '%sMockup lines: M3-M9\n%s## Done when\n- The panel shows.\n  - A test clicks "Review plan" and sees the review round start.\n' "$base" "$act" > "$M/nested.md" \
  && printf '%sMockup lines: M3-M9\n%s## Done when\n- A test clicks "Review plan" and sees the review round start.\n' "$base" "${act/- \"Review/* \"Review}" > "$M/star.md" \
  && printf '%sMockup lines: M3-M9\n%s## Done when\n- A test clicks "Review plan" and sees the review round start.\n' "$base" "${act/- \"Plan/1. \"Plan}" > "$M/numbered.md" \
  && printf '%s```\nMockup lines: M3-M9\n```\n## Done when\n- The panel shows.\n' "$base" > "$M/fenced.md" \
  && printf '%s## Done when\n- The panel shows.\n' "$base" > "$M/plain.md" || fail "the bodies were not made"
local none='Not run: this issue builds mockup lines, and has no "## Controls" section that says what each control does. Add "## Controls" with one bullet for each control: - "<label>": <what it sends or changes, and what the user then sees>, or - "<label>": no action. Then file it again.'
local nowork='Not run: the "## Controls" section names "Review plan", and no "## Done when" bullet operates it. Add a bullet with "Review plan" and one of clicks, presses, types, selects, submits, and the result the test checks. Then file it again.'
refuses none.md "$none"
# The one bullet with the label in another case, and the one with no operating word, do not operate it.
refuses nowork.md "$nowork"
# A click bullet nested under another is not a Done-when item the card gets (DONEWHEN keeps the least indent).
refuses nested.md "$nowork"
# A Controls bullet with a `*` or a numbered marker is not of the form `- "<label>": <text>`.
refuses star.md "$none"
refuses numbered.md "$none"
passes "gh issue create -R example/alpha --title Panel --body-file good.md" "a mockup issue whose Done when operates each action ($(cat "$M/good.md"))"
# Bug caught: the none bullet passed good.md with `Mockup lines: M3-M9`, a line planissues --mockup refuses.
refuses nonemform.md 'Not run: the line "Mockup lines: M3-M9" is not a comma-separated list of `M<a>-<b>` or `M<a>`, each line 1 or later and the first line first: write it so. Then file it again.'
passes "gh issue create -R example/alpha --title Panel --body-file fenced.md" "an issue with Mockup lines only in a fence ($(cat "$M/fenced.md"))"
# No `Mockup lines:` line and no `## Controls` section: it draws no data, so it needs no `## Data` section either.
passes "gh issue create -R example/alpha --title Panel --body-file plain.md" "an issue with no Mockup lines, no Controls and no Data section ($(cat "$M/plain.md"))"
}

# The Data check (pylib/foreman/filing_data.py), after the Controls check, through the plugin's hook line, read in the
# main checkout of the record the command files in (alpha's, M). Bug caught: a part that draws data passed each check
# with no word on what writes that data in a real run, so its tests wrote the data themselves and the user saw an
# empty stage. CONVEYOR_MAIN names another checkout ($T/other, as the Foreman's launch checkout), which has lib/gone.sh and no
# lib/store.sh: a hook that reads it in place of the target's refuses good.md and passes gone.md. The bodies are in
# $T/other, as the hook reads a body file only in CONVEYOR_MAIN or the temp folder.
# denies <file> <text>: the filing of the body file in $T/other is denied with a reason that holds the text.
denies() {
  local c="gh issue create -R example/alpha --title Panel --body-file $T/other/$1" out
  out=$(gate "$c")
  [ "$(jq -r '.hookSpecificOutput.permissionDecision' <<<"$out")" = deny ] \
    && [[ $(jq -r '.hookSpecificOutput.permissionDecisionReason' <<<"$out") == *"$2"* ]] \
    || fail "the filing was not refused with a reason that holds: $2; command: $c; body: $(cat "$T/other/$1"); output: $out"
}
# The bodies have a `## Controls` section and no `Mockup lines:` line: they draw data, and (D5 of #3213) are asked for
# no mockup range and no `read again:` trigger, so good.md passes with the plain writer form (t_refresh has the rest).
t_data() {
plancase data
local body f o
body=$'## Cause\nThe plan panel shows no decisions.\nBenefit: the owner decides.\n## Controls\n- "Plan": no action\n## Done when\n- The panel shows the decisions.\n'
mkdir -p "$M/lib" "$M/tests" && printf 'store_put() { :; }\n' > "$M/lib/store.sh" && printf 'store_put\n' > "$M/lib/store.test.sh" \
  && printf 'store_put\n' > "$M/tests/fill.sh" && printf 'store_put\n' > "$T/outside.sh" && ln -s "$T/outside.sh" "$M/lib/link.sh" \
  && git -C "$M" add lib tests || fail "the checkout files were not made"
o=$T/other
mkdir -p "$o/lib" && printf 'store_put\n' > "$o/lib/gone.sh" && export CONVEYOR_MAIN=$o || fail "the other checkout was not made"
for f in nodata:'' test:'lib/store.test.sh:store_put' testdir:'tests/fill.sh:store_put' gone:'lib/gone.sh:store_put' \
  nofunc:'lib/store.sh:store_get' out:'../alpha/lib/store.sh:store_put' link:'lib/link.sh:store_put' good:'lib/store.sh:store_put' issue:'#12' \
  gitmeta:'.git/config:repositoryformatversion'; do
  if [ -n "${f#*:}" ]; then printf '%s## Data\n- decisions: written by %s\n' "$body" "${f#*:}"; else printf '%s' "$body"; fi > "$o/${f%%:*}.md" \
    || fail "the body ${f%%:*} was not made"
done
printf '%s## Data\n- none: this part draws no data\n' "$body" > "$o/none.md" || fail "the none body was not made"
local gh="gh issue create -R example/alpha --title Panel --body-file $o"
denies nodata.md 'the issue draws data and names no writer: add a `## Data` section with `- <data name>: written by <file>:<function>` for each piece'
denies test.md 'a test is not a writer: `lib/store.test.sh`'
denies testdir.md 'a test is not a writer: `tests/fill.sh`'
denies gone.md 'names `lib/gone.sh`, which is not a file of the main checkout'
# A path with a `..` part is no file of the checkout, even when it comes back in; nor is a link to a file outside it.
denies out.md 'names `../alpha/lib/store.sh`, which is not a file of the main checkout'
denies link.md 'names `lib/link.sh`, which is not a file of the main checkout'
# Bug caught: git's own config, in the checkout's folder and holding the text, was taken as a writer; git tracks no file
# of .git, so it is none.
denies gitmeta.md 'names `.git/config`, which is not a file of the main checkout'
denies nofunc.md 'names `store_get`, which is not in `lib/store.sh`'
passes "$gh/good.md" "a writer that is a file and function of the checkout ($(cat "$o/good.md"))"
passes "$gh/issue.md" "a writer that is an issue ($(cat "$o/issue.md"))"
# none.md has a `## Controls` section and no Mockup lines: it draws data, and the none bullet passes it.
passes "$gh/none.md" "the none bullet ($(cat "$o/none.md"))"
}

# The refresh part of the Data check (filing_data._refresh, _no_again) of a body with a `Mockup lines:` line, through
# the plugin's hook line. Bug caught (#3213): an issue built from a mockup that holds its own sample data said nothing on
# when the live page reads each piece again, so the cards built the look and the page showed old data with no sign.
# The writer is an issue (#12), so no checkout file is read; the bodies are in $T/other, which CONVEYOR_MAIN names.
t_refresh() {
plancase refresh
local o=$T/other base f gh l=$'Mockup lines: M3-9\n' m=$'Mockup lines: M3-M9\n' two=$'Mockup lines: M3-5\nMockup lines: M7-9\n'
local dw=$'## Done when\n- A test clicks "Reload" and sees the decisions.\n'
mkdir -p "$o" && export CONVEYOR_MAIN=$o || fail "the other checkout was not made"
base=$'## Cause\nThe plan panel shows old decisions.\nBenefit: the owner sees each new decision.\n'"$l"$'## Controls\n- "Plan": no action\n- "Reload": reads the decisions again; the panel shows them.\n## Data\n'
for f in outside:'decisions (M2-M9): written by #12; read again: page load only' \
  timer0:'decisions (M3-M9): written by #12; read again: timer 0 s' timer61:'decisions (M3-M9): written by #12; read again: timer 61 s' \
  nolabel:'decisions (M3-M9): written by #12; read again: click "Refresh"' timer2:'decisions (M3-M9): written by #12; read again: timer 2 s'; do
  printf '%s- %s\n%s' "$base" "${f#*:}" "$dw" > "$o/${f%%:*}.md" || fail "the body ${f%%:*} was not made"
done
# notrigger is the body of D1 of #3213, with `Mockup lines: M3-M9`. mform has that line and a good bullet: `M3-M9` is
# not a range planissues --mockup reads (mockupranges(), commands/parts.sh), nor are two lines (twolines), so the hook
# refuses both. nodata has no Data section: its refusal must give the bullet form of a mockup issue, not the plain one.
printf '%s- decisions (M3-M9): written by #12\n%s' "${base/"$l"/"$m"}" "$dw" > "$o/notrigger.md" \
  && printf '%s- decisions (M3-M9): written by #12; read again: page load only\n%s' "${base/"$l"/"$m"}" "$dw" > "$o/mform.md" \
  && printf '%s- decisions (M7-M9): written by #12; read again: page load only\n%s' "${base/"$l"/"$two"}" "$dw" > "$o/twolines.md" \
  && printf '%s%s' "${base%$'## Data\n'}" "$dw" > "$o/nodata.md" || fail "the bodies of the Mockup lines line were not made"
printf '%s- decisions (M3-M9): written by #12; read again: timer 2 s\n%s- A test adds a decision and the panel shows the decisions again.\n' "$base" "$dw" > "$o/timer2dw.md" \
  && printf '%s- decisions (M3-M9): written by #12; read again: page load only\n- rounds (M4-M5): written by #13; read again: page load only\n%s' "$base" "$dw" > "$o/loadonly.md" \
  || fail "the passing bodies were not made"
# plain: a writer bullet with neither range nor trigger must still get the missing-trigger reason that names the data.
# gaindw: the name `gain` sits inside the word `again`; a check that cut the name out of the bullet lost the word.
printf '%s- decisions: written by #12\n%s' "$base" "$dw" > "$o/plain.md" \
  && printf '%s- gain (M3-M9): written by #12; read again: timer 2 s\n%s- The chart shows the gain again.\n' "$base" "$dw" > "$o/gaindw.md" \
  || fail "the plain and gain bodies were not made"
gh="gh issue create -R example/alpha --title Panel --body-file $o"
denies notrigger.md 'decisions does not say when the page reads it again: add `; read again:` with a timer, an end of an event, a click or `page load only`'
denies mform.md 'the line "Mockup lines: M3-M9" is not a comma-separated list of `M<a>-<b>` or `M<a>`'
denies twolines.md 'the issue has more than one `Mockup lines:` line'
denies nodata.md 'add a `## Data` section with `- <data name> (M<a>-M<b>): written by <file>:<function>; read again: <trigger>` for each piece'
denies outside.md 'names mockup lines that are not inside one range of the issue'\''s `Mockup lines:` line'
# A timer is a whole number of seconds from 1 to 60: 0 and 61 are refused.
denies timer0.md '"- decisions (M3-M9): written by #12; read again: timer 0 s" has a `read again:` that is not one of'
denies timer61.md '"- decisions (M3-M9): written by #12; read again: timer 61 s" has a `read again:` that is not one of'
denies nolabel.md 'names the click of "Refresh", which is not a label of the `## Controls` section'
# A timer needs a Done-when bullet that holds the data name and "again"; with one, the same bullet passes.
denies timer2.md 'no `## Done when` bullet holds "decisions" and the word again'
passes "$gh/timer2dw.md" "a timer bullet with a Done-when bullet that sees the data again ($(cat "$o/timer2dw.md"))"
denies plain.md 'decisions does not say when the page reads it again'
passes "$gh/gaindw.md" "a Done-when bullet whose word again holds the data name gain ($(cat "$o/gaindw.md"))"
passes "$gh/loadonly.md" "page load only on each bullet ($(cat "$o/loadonly.md"))"
}

# Bug (#3674): _linked() read only stdout/stderr from a tool_response dict, missing URLs in {"output": ...} or nested
# response structures while still needing to skip `$ ` gh help-text example lines.
t_dictoutput() {
CASE=dictoutput; case_ dictoutput
local c='gh issue create -R example/alpha --title example --body-file body.md'
out=$(hook PostToolUse "$c" '{tool_response: {output: "Created\nhttps://github.com/example/alpha/issues/41\n"}}')
grep -qx 'alpha control adopt 41' "$T/calls" || fail "issue in tool_response.output was not adopted; command: $c; output: $out; calls: $(cat "$T/calls" 2>/dev/null)"
jq -e '.hookSpecificOutput.additionalContext | test("Held in Conveyor \\(alpha: 41\\)")' <<<"$out" >/dev/null || fail "filed did not report adopt from tool_response.output: $out"
: > "$T/calls"
out=$(hook PostToolUse "$c" '{tool_response: {result: [{text: "https://github.com/example/alpha/issues/41\n"}]}}')
grep -qx 'alpha control adopt 41' "$T/calls" || fail "issue in nested tool_response list/dict was not adopted; command: $c; output: $out; calls: $(cat "$T/calls" 2>/dev/null)"
: > "$T/calls"
out=$(hook PostToolUse "$c" "{tool_response: {output: \"$HELP\"}}")
case $out in *'Not held in Conveyor'*) fail "gh help-text example in tool_response.output was taken for a filed issue; command: $c; output: $out" ;; esac
! grep -q 'control adopt' "$T/calls" 2>/dev/null || fail "gh help-text example in tool_response.output was held; command: $c; calls: $(cat "$T/calls")"
}

# Bug (#3674, E1): when a tool response reports the filing command was backgrounded before completing, filed() ran
# queue_again() prematurely; and once skipped, leaving the call in $SF/in caused the next foreground filing within 600 s
# to leave the project silently Held, while leaving the record in $SF/held let another repo's filing clear its hold.
# A synchronous foreground failure must still run queue_again() so start: held is not left stuck.
t_backgrounded() {
CASE=backgrounded; case_ backgrounded
export CONVEYOR_FOREMAN_ASK="echo \"\$CONVEYOR_REPO \$CONVEYOR_CMD\" >> $T/calls; case \$CONVEYOR_CMD in control) printf '{\"start\":\"%s\"}\n' \"\$(cat $T/start.\$CONVEYOR_REPO)\" ;; 'control start '*) set -- \$CONVEYOR_CMD; echo \"\$3\" > $T/start.\$CONVEYOR_REPO ;; 'control adopt'*) echo '{\"held\":[41]}' ;; 'plugin-issue --judge') echo 'project: it is about the project code' ;; esac"
echo queue > "$T/start.alpha"; echo queue > "$T/start.beta"
local c='gh issue create -R example/alpha --title example --body-file body.md' sf=$XDG_CONFIG_HOME/conveyor/filing
local in=$sf/in held=$sf/held marked=$sf/marked
out=$(run "$(line PreToolUse)" "$(input "$c" '{hook_event_name: "PreToolUse", tool_use_id: "bg1"}')")
[ -z "$out" ] && [ "$(cat "$T/start.alpha")" = held ] || fail "PreToolUse did not set start held; command: $c; output: $out"
: > "$T/calls"
out=$(hook PostToolUse "$c" '{tool_use_id: "bg1", tool_response: {output: "Tool is running as a background task (task_id: t1)"}}')
[ "$(cat "$T/start.alpha")" = held ] || fail "backgrounded PostToolUse prematurely restored start to $(cat "$T/start.alpha"); calls: $(cat "$T/calls")"
! grep -qE 'control (start queue|filing off)' "$T/calls" || fail "backgrounded PostToolUse ran queue_again: $(cat "$T/calls")"
! grep -q 'bg1' "$in" 2>/dev/null || fail "backgrounded PostToolUse left its stale entry in $in: $(cat "$in")"
! grep -qx 'alpha' "$held" 2>/dev/null || fail "backgrounded PostToolUse left alpha in $held: $(cat "$held")"
! grep -qx 'alpha' "$marked" 2>/dev/null || fail "backgrounded PostToolUse left alpha in $marked: $(cat "$marked")"
jq -e '.decision == "block" and (.reason | contains("still running in the background") and contains("control hold") and contains("control filing off"))' <<<"$out" >/dev/null \
  || fail "backgrounded PostToolUse did not emit block warning; output: $out"
# While bg1 is still running on alpha, another repo's foreground filing must restore only beta, not alpha.
local bdir=$T/beta cb='gh issue create -R example/beta --title example --body-file body.md'
mkdir -p "$bdir" && git init -q "$bdir" && cp "$M/body.md" "$bdir/body.md"
jq -n --arg a "$M" --arg b "$bdir" '{records: [{repo: "alpha", main: $a}, {repo: "beta", main: $b}]}' > "$XDG_CONFIG_HOME/conveyor/host.json"
: > "$T/calls"
out=$(run "$(line PreToolUse)" "$(input "$cb" '{hook_event_name: "PreToolUse", tool_use_id: "b1"}')")
[ -z "$out" ] && [ "$(cat "$T/start.beta")" = held ] || fail "beta PreToolUse did not set held while alpha backgrounded: $out"
out=$(hook PostToolUse "$cb" '{tool_use_id: "b1", tool_response: {stdout: "https://github.com/example/beta/issues/9\n"}}')
[ "$(cat "$T/start.beta")" = queue ] && [ "$(cat "$T/start.alpha")" = held ] || fail "beta filing left beta=$(cat "$T/start.beta") alpha=$(cat "$T/start.alpha"); calls: $(cat "$T/calls")"
! grep -qE '^alpha control (start queue|filing off)' "$T/calls" || fail "beta filing cleared alpha's background hold: $(cat "$T/calls")"
# After the Foreman clears alpha's manual hold, the next foreground filing within 600 s must restore queue (E1).
jq -n --arg a "$M" '{records: [{repo: "alpha", main: $a}]}' > "$XDG_CONFIG_HOME/conveyor/host.json"
echo queue > "$T/start.alpha"; : > "$T/calls"
out=$(run "$(line PreToolUse)" "$(input "$c" '{hook_event_name: "PreToolUse", tool_use_id: "fg2"}')")
[ -z "$out" ] && [ "$(cat "$T/start.alpha")" = held ] || fail "PreToolUse after backgrounded filing did not set held: $out"
out=$(hook PostToolUse "$c" '{tool_use_id: "fg2", tool_response: {output: "https://github.com/example/alpha/issues/41\n"}}')
[ "$(cat "$T/start.alpha")" = queue ] || fail "foreground filing after backgrounded filing stayed stuck at $(cat "$T/start.alpha"); in: $(cat "$in" 2>/dev/null); calls: $(cat "$T/calls")"
grep -qx 'alpha control start queue filed' "$T/calls" || fail "foreground filing after backgrounded filing did not restore queue: $(cat "$T/calls")"
# Synchronous failure on a clean filing still restores start to queue.
rm -rf "$sf"; echo queue > "$T/start.alpha"; : > "$T/calls"
out=$(run "$(line PreToolUse)" "$(input "$c" '{hook_event_name: "PreToolUse", tool_use_id: "fg1"}')")
[ -z "$out" ] && [ "$(cat "$T/start.alpha")" = held ] || fail "PreToolUse for sync failure did not set start held; output: $out"
out=$(hook PostToolUseFailure 'gh issue create -R example/alpha --bogus --title example' "{tool_use_id: \"fg1\", error: \"Exit code 1\\n$HELP\"}")
[ "$(cat "$T/start.alpha")" = queue ] || fail "synchronous PostToolUseFailure left start at $(cat "$T/start.alpha"); calls: $(cat "$T/calls")"
}

cases=(quiet interactive files stderr testissue failed helpout failedfiled refusedold refusednew refusedlegacy refusedlegacynew refusedlegacyreset refusedlegacypinned filedmoved plangateoff actions data refresh dictoutput backgrounded)
# The cases CONVEYOR_SHELL_TEST_CASE names (comma-separated), as the runner selects them; all of them with none set.
SEL=${CONVEYOR_SHELL_TEST_CASE:-${cases[*]}}; SEL=${SEL//,/ }
for c in $SEL; do case " ${cases[*]} " in *" $c "*) ;; *) echo "unknown case $c" >&2; exit 2 ;; esac; done
read -ra cases <<<"$SEL"
for c in "${cases[@]}"; do (t_"$c" && : > "$B/$c.passed") > "$B/$c.out" 2>&1 & done
wait
. "$SRC/tests/casesreport-helper.sh"
casesreport "$B" '' "${cases[@]}" || exit 1
echo "ok [filing-hook]"

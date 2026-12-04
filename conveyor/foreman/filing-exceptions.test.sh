#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# The Foreman's filing hook (foreman.sh filing, filing-exceptions.sh issue_no_exceptions, after issue_no_design) refuses an
# issue whose `## Done when` asks a doc or the brief for a flat rule ("docs/x.md says no tests run") unless its
# `## Design` section has an `Exceptions:` line.
# Bug caught: such an issue was filed with no exceptions named, and each review of its card found another case the one
# flat docs line did not cover, so the card was blocked by docs drift again and again.
set -uo pipefail
SRC=$(cd "$(dirname "$0")" && pwd -P)
B=$(mktemp -d) || exit 1
trap 'rm -rf "$B"' EXIT
cd "$B" || exit 1
unset CONVEYOR_FOREMAN CONVEYOR_FOREMAN_DIR CONVEYOR_FOREMAN_ASK CONVEYOR_LANE CONVEYOR_MAIN CONVEYOR_MACHINE_ID CLAUDE_PROJECT_DIR
CASE=fixture
fail() { echo "FAIL [$CASE]: $*" >&2; exit 1; }
# One project alpha (its main checkout M) and a host file naming it; the record asks go to the tests' seam, which
# answers that new issues start in the queue.
T=$B/t M=$B/t/alpha
export XDG_CONFIG_HOME=$T/config HOME=$T/home CONVEYOR_FOREMAN_DIR=$T/fd CONVEYOR_MAIN=$M
export CONVEYOR_FOREMAN_ASK="case \$CONVEYOR_CMD in control) echo '{\"start\":\"queue\"}' ;; 'plugin-issue --judge') echo 'project: it is about the project code' ;; esac" # the judge of a filing in a host project
mkdir -p "$XDG_CONFIG_HOME/conveyor" "$HOME" "$T/fd" && git init -q "$M" \
  && jq -n --arg m "$M" '{records: [{repo: "alpha", main: $m}]}' > "$XDG_CONFIG_HOME/conveyor/host.json" || fail "the fixture was not made"
# hook <command>: foreman.sh filing's output for the command as the Foreman's PreToolUse hook sees it in M.
. "$SRC/tests/hookout-helper.sh"
# The session's transcript is empty: it opened no plan, so the plan gate (filing_plan.py) lets each filing through.
: > "$B/transcript.jsonl"
hook() { jq -cn --arg c "$1" --arg t "$B/transcript.jsonl" '{session_id: "s1", tool_use_id: "x", hook_event_name: "PreToolUse", transcript_path: $t, tool_input: {command: $c}}' | hook_stdout "$M" env CONVEYOR_FOREMAN=1 bash "$SRC/foreman.sh" filing; }
CMD='gh issue create --title x --body-file body.md'
# body <design lines> <done-when lines> [<more>]: writes M/body.md, an issue with every other section the hook asks for.
body() { printf '## What to build\nA check.\n## Design\n%s\n%s## Done when\n%s\n%s' "$1" 'Benefit: a live case.
' "$2" "${3-}" > "$M/body.md"; }
# refused <line>: the hook refuses CMD with NO_EXCEPTIONS, quoting the line.
refused() {
  out=$(hook "$CMD")
  jq -e --arg l "$1" '.hookSpecificOutput.permissionDecision == "deny" and (.hookSpecificOutput.permissionDecisionReason
    | startswith("Not run: a \"## Done when\" line asks the docs or the brief to state a flat rule") and contains("Exceptions: none, checked in <file:function>") and endswith("The line: \"" + $l + "\""))' <<<"$out" >/dev/null \
    || fail "the issue was not refused with NO_EXCEPTIONS quoting '$1'; command: $CMD; body: $(cat "$M/body.md"); output: $out"
}
# filed: the hook lets CMD through with no word.
filed() { out=$(hook "$CMD"); [ -z "$out" ] || fail "the issue was refused; command: $CMD; body: $(cat "$M/body.md"); output: $out"; }

CASE=flat-docs-line-refused
body 'Notes are kept in notes.json.' '- docs/x.md says no tests run'
refused '- docs/x.md says no tests run'

CASE=exceptions-line-files
body $'Notes are kept in notes.json.\n- Exceptions: none, checked in conveyor/lib/x.sh:f()' '- docs/x.md says no tests run'
filed
body $'Notes are kept in notes.json.\nExceptions: the build session\'s own tests.' '- docs/x.md says no tests run'
filed

CASE=behaviour-line-files
body 'Notes are kept in notes.json.' '- no card starts while paused'
filed

# Odd data: each of these is still refused, as no line of the right shape names the exceptions.
CASE=empty-exceptions-line
body $'Notes are kept in notes.json.\nExceptions:' '- docs/x.md says no tests run'
refused '- docs/x.md says no tests run'
# Bug caught (review F2 of the Python port): `Exceptions:` and an em space alone (U+2003, as UTF-8 bytes) was read as
# naming an exception, where bash's [[:space:]] took the em space as a blank and refused the issue.
CASE=em-space-exceptions-line
body $'Notes are kept in notes.json.\nExceptions:\xe2\x80\x83' '- docs/x.md says no tests run'
refused '- docs/x.md says no tests run'
# Bug caught (review E1): widening the blanks before `Exceptions:` too let `-` and a no-break space (U+00A0, as UTF-8
# bytes), which is no list marker's gap, pass as an exceptions line.
CASE=nbsp-after-dash
body $'Notes are kept in notes.json.\n-\xc2\xa0Exceptions: none.' '- docs/x.md says no tests run'
refused '- docs/x.md says no tests run'
CASE=exceptions-outside-design
body 'Notes are kept in notes.json.' $'- docs/x.md says no tests run\n- Exceptions: none.'
refused '- docs/x.md says no tests run'
CASE=exceptions-in-fence
body $'```\nExceptions: none.\n```' '- docs/x.md says no tests run'
refused '- docs/x.md says no tests run'
CASE=no-design-section
printf '## Cause\nStale.\nBenefit: a live case.\n## Done when\n- The README says it never runs.\n' > "$M/body.md"
refused '- The README says it never runs.'

# Two or more lines: the first flat docs line is quoted, after a behaviour line, and cut to 200 characters.
CASE=first-line-quoted-and-cut
long="- The brief says every $(printf 'x%.0s' {1..300})"
body 'Notes are kept in notes.json.' $'- The row shows.\n'"$long"$'\n- docs/y.md says nothing else'
refused "${long:0:200}"

# What does not count: a flat docs line outside the Done-when section (before it, or under a later `## ` heading), in
# a fence, a doc word with no whole flat word ("nowhere", "notes"), and an issue with no Done-when section.
CASE=outside-done-when
body $'docs/x.md says no tests run.' '- The row shows.' $'## Notes\n- docs/x.md says no tests run\n'
filed
CASE=fenced-done-when-line
body 'Notes are kept in notes.json.' $'- The row shows.\n```\n- docs/x.md says no tests run\n```'
# The fenced flat line is no Done-when line, so the Exceptions check passes the body on; the Done-when check, which
# reads the body file too, then refuses its fenced bullet (gh_write's issueform rule), not the Exceptions check.
out=$(hook "$CMD")
jq -e '.hookSpecificOutput.permissionDecisionReason | startswith("Not run: each issue you file needs one \"## Done when\" section")' <<<"$out" >/dev/null \
  || fail "a fenced flat docs line was read as a Done-when line; command: $CMD; body: $(cat "$M/body.md"); output: $out"
CASE=no-whole-flat-word
body 'Notes are kept in notes.json.' '- docs/x.md says the notes show nowhere else'
filed
CASE=no-done-when-section
printf '## What to build\nA check.\n## Design\nKept.\nBenefit: a case.\ndocs/x.md says no tests run\n' > "$M/body.md"
out=$(hook "$CMD")
jq -e '.hookSpecificOutput.permissionDecisionReason | startswith("Not run: each issue you file needs one \"## Done when\" section")' <<<"$out" >/dev/null \
  || fail "an issue with no Done-when section was not passed on to the Done-when check; body: $(cat "$M/body.md"); output: $out"

# Bug caught (review E2): a lowercase `## done when` heading, which the Done-when check accepts, was not read.
CASE=lowercase-heading
CMD='gh issue create --title x --body-file body.md'
body 'Notes are kept in notes.json.' '- docs/x.md says no tests run'
sed -i.bak 's/^## Done when$/## done when/' "$M/body.md"
refused '- docs/x.md says no tests run'
body $'Notes are kept in notes.json.\nExceptions: none, checked in conveyor/lib/x.sh:f()' '- docs/x.md says no tests run'
sed -i.bak 's/^## Done when$/## done when/' "$M/body.md"
filed
# Bug caught (review E3): `## ` after a quote in prose (`See "## Notes`) ended the Done-when section early.
CASE=quoted-heading-in-prose
body 'Notes are kept in notes.json.' $'- The row shows.\nSee "## Notes\n- docs/x.md says no tests run'
refused '- docs/x.md says no tests run'
# Bug caught (review E5): a `###` subheading ended the Done-when section, so a flat docs line after it was not read.
CASE=subheading-in-done-when
body 'Notes are kept in notes.json.' $'- The row shows.\n### Docs\n- docs/x.md says no tests run'
refused '- docs/x.md says no tests run'
# Bug caught (review E5, the same mistake in Design): a `###` subheading ended the Design section, so an Exceptions line
# under it was not read and the issue was refused.
CASE=subheading-in-design
body $'Notes are kept in notes.json.\n### Notes\nExceptions: none, checked in conveyor/lib/x.sh:f()' '- docs/x.md says no tests run'
filed
# Bug caught (review E6): a `## Design` heading with spaces before it, which issue_no_design accepts, was not read, so its
# Exceptions line did not count and the issue was refused.
CASE=indented-design-heading
body $'Notes are kept in notes.json.\n- Exceptions: none, checked in conveyor/lib/x.sh:f()' '- docs/x.md says no tests run'
sed -i.bak 's/^## Design$/  ## Design/' "$M/body.md"
filed
# Bug caught (review F3 of the Python port): no test ran filing-exceptions.sh itself, as the hook imports its module in
# process, so a broken command-line entry (the wrapper or main()) passed each case above. One CLI smoke case: the
# process start is what is under test; a flat docs line with no exceptions ends 1 quoting it, a body with them 0.
CASE=command-line
body 'Notes are kept in notes.json.' '- docs/x.md says no tests run'
out=$(bash "$SRC/filing-exceptions.sh" < "$M/body.md"); rc=$?
[ "$rc" = 1 ] && [[ $out == 'Not run: a "## Done when" line asks the docs or the brief'*'The line: "- docs/x.md says no tests run"' ]] \
  || fail "filing-exceptions.sh < a body with no Exceptions line did not end 1 with NO_EXCEPTIONS (exit $rc); body: $(cat "$M/body.md"); output: $out"
body $'Notes are kept in notes.json.\nExceptions: none, checked in conveyor/lib/x.sh:f()' '- docs/x.md says no tests run'
out=$(bash "$SRC/filing-exceptions.sh" < "$M/body.md"); rc=$?
[ "$rc" = 0 ] && [ -z "$out" ] || fail "filing-exceptions.sh < a body with an Exceptions line did not end 0 with no word (exit $rc); body: $(cat "$M/body.md"); output: $out"
echo "filing-exceptions: ok"

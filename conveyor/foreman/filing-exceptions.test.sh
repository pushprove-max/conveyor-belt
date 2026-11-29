#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# The Foreman's filing hook (foreman.sh filing, filing-exceptions.sh no_exceptions, after no_design) refuses an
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
export CONVEYOR_FOREMAN_ASK="case \$CONVEYOR_CMD in control) echo '{\"start\":\"queue\"}' ;; esac"
mkdir -p "$XDG_CONFIG_HOME/conveyor" "$HOME" "$T/fd" && git init -q "$M" \
  && jq -n --arg m "$M" '{records: [{repo: "alpha", main: $m}]}' > "$XDG_CONFIG_HOME/conveyor/host.json" || fail "the fixture was not made"
# hook <command>: foreman.sh filing's output for the command as the Foreman's PreToolUse hook sees it in M.
hook() { (cd "$M" && jq -cn --arg c "$1" '{session_id: "s1", tool_use_id: "x", hook_event_name: "PreToolUse", tool_input: {command: $c}}' | CONVEYOR_FOREMAN=1 bash "$SRC/foreman.sh" filing 2>&1); }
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
filed
CASE=no-whole-flat-word
body 'Notes are kept in notes.json.' '- docs/x.md says the notes show nowhere else'
filed
CASE=no-done-when-section
printf '## What to build\nA check.\n## Design\nKept.\nBenefit: a case.\ndocs/x.md says no tests run\n' > "$M/body.md"
out=$(hook "$CMD")
jq -e '.hookSpecificOutput.permissionDecisionReason | startswith("Not run: each issue you file needs one \"## Done when\" section")' <<<"$out" >/dev/null \
  || fail "an issue with no Done-when section was not passed on to the Done-when check; body: $(cat "$M/body.md"); output: $out"

# Other shapes: an inline body, and a command that files two issues, the second of which lacks the line.
# Bug caught (review E1): the quote that closes an inline body was read as part of the line and quoted in the refusal.
CASE=inline-body
CMD="gh issue create --title x --body '## Design
Kept.
Benefit: a case.
## Done when
- docs/x.md says no tests run'"
refused '- docs/x.md says no tests run'
# Bug caught (review E1): the check read every body of the command, but gh files only the last of a repeated `--body`,
# so an Exceptions line in an earlier body passed a last body that has none.
CASE=last-body-counts
CMD="gh issue create --title x --body \$'## Design\nExceptions: none.\nBenefit: a case.\n## Done when\n- The row shows.' --body \$'## Design\nKept.\nBenefit: a case.\n## Done when\n- docs/x.md says no tests run'"
refused '- docs/x.md says no tests run'
# Bug caught (review E1): a `## Done when` heading at the start of a `body=` field was not read as a heading.
CASE=body-field
CMD="gh api repos/example/alpha/issues -f title=x -f 'body=## Done when
- docs/x.md says no tests run
## Design
Kept.
Benefit: a case.'"
refused '- docs/x.md says no tests run'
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
# Bug caught (review E6): a `## Design` heading with spaces before it, which no_design accepts, was not read, so its
# Exceptions line did not count and the issue was refused.
CASE=indented-design-heading
body $'Notes are kept in notes.json.\n- Exceptions: none, checked in conveyor/lib/x.sh:f()' '- docs/x.md says no tests run'
sed -i.bak 's/^## Design$/  ## Design/' "$M/body.md"
filed
# Bug caught (review F1 of #1942): filing_part added an earlier, overridden `"$(cat old.md)"` body's file to FT_DW, so
# its `## Design` with an Exceptions line passed a last body, the one gh files, that has none.
CASE=superseded-file-body
printf '## Design\nExceptions: none.\n' > "$M/old.md"
body 'Notes are kept in notes.json.' '- docs/x.md says no tests run'
CMD='gh issue create --title x --body "$(cat old.md)" --body "$(cat body.md)"'
refused '- docs/x.md says no tests run'
CMD="gh issue create --title x --body \"\$(< old.md)\" -b \$'## What to build\nA check.\n## Design\nKept.\nBenefit: a.\n## Done when\n- docs/x.md says no tests run'"
refused '- docs/x.md says no tests run'
# The same file as the last body is the one gh files, so its Exceptions line counts.
body $'Notes are kept in notes.json.\nExceptions: none.' '- docs/x.md says no tests run'
printf 'Benefit: a.\n' > "$M/old.md"
CMD='gh issue create --title x --body "$(cat old.md)" --body "$(cat body.md)"'
filed
CASE=two-issues
CMD="gh issue create --title a --body \$'## Design\nExceptions: none.\nBenefit: a.\n## Done when\n- docs/a.md says no tests run'; gh issue create --title b --body \$'## Design\nKept.\nBenefit: b.\n## Done when\n- docs/b.md says no tests run'"
out=$(hook "$CMD")
jq -e '.hookSpecificOutput.permissionDecisionReason | startswith("Not run: a \"## Done when\" line asks the docs") and contains("docs/b.md")' <<<"$out" >/dev/null \
  || fail "the second issue's flat docs line was not refused, as the first issue's Exceptions line counted for it; command: $CMD; output: $out"
echo "filing-exceptions: ok"

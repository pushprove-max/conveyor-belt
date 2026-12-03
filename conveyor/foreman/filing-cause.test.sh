#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 240
# The Foreman's filing hook (foreman.sh filing, filing-cause.sh no_cause, no_design) refuses a fix issue with no `## Cause` section (#1293)
# and an issue with a `## What to build` section and no `## Design` section (#1730), and an issue with no `Benefit:` or
# `Guards:` line (no_benefit).
# Bug caught: the Foreman filed a fix that named a symptom ("the reader is over its size cap") and never the source of
# the problem, because nothing in the filing path asked for the cause.
# The time limit above covers the test step's whole run of this file (#2134): the run under strace and the read of its
# trace (.conveyor/test-changed.sh inputsof), about a million file calls from the hook's 230 and more runs. On a busy
# host the traced run took 79 s, and with the read the file passed 120 s after every case printed ok.
set -uo pipefail
SRC=$(cd "$(dirname "$0")" && pwd -P)
B=$(mktemp -d) || exit 1
trap 'rm -rf "$B"' EXIT
cd "$B" || exit 1
unset CONVEYOR_FOREMAN CONVEYOR_FOREMAN_DIR CONVEYOR_FOREMAN_ASK CONVEYOR_LANE CONVEYOR_MAIN CONVEYOR_MACHINE_ID CLAUDE_PROJECT_DIR
# case_ <name>: a project alpha and a host file naming it; every record command is noted in calls. alpha is a copy of
# the empty checkout made once below (ALPHA, by tpl_init, with no global git config), not a git init of its own.
case_() {
  T=$B/$1 M=$B/$1/alpha CASE=$1
  export XDG_CONFIG_HOME=$T/config HOME=$T/home CONVEYOR_FOREMAN_DIR=$T/fd CONVEYOR_MAIN=$M
  export CONVEYOR_FOREMAN_ASK="echo \"\$CONVEYOR_REPO \$CONVEYOR_CMD\" >> $T/calls; case \$CONVEYOR_CMD in control) echo '{\"start\":\"queue\"}' ;; esac"
  mkdir -p "$XDG_CONFIG_HOME/conveyor" "$HOME" "$T/fd" && cp -a "$ALPHA" "$M" \
    && jq -n --arg m "$M" '{records: [{repo: "alpha", main: $m}]}' > "$XDG_CONFIG_HOME/conveyor/host.json" || fail "the fixture was not made"
}
fail() { echo "FAIL [$CASE]: $*" >&2; exit 1; }
. "$SRC/tests/tplgit-helper.sh"
ALPHA=$B/.alpha; tpl_init "$ALPHA" ||{ echo "FAIL: the checkout alpha was not made" >&2; exit 1; }
# hook <command>: foreman.sh filing's output for the command as the Foreman's PreToolUse hook sees it.
hook() { (cd "$M" && jq -cn --arg c "$1" '{session_id: "s1", tool_use_id: "x", hook_event_name: "PreToolUse", tool_input: {command: $c}}' | CONVEYOR_FOREMAN=1 bash "$SRC/foreman.sh" filing 2>&1); }
refused() { # <command>: the refusal says what the Cause section holds
  out=$(hook "$1")
  jq -e '.hookSpecificOutput.permissionDecision == "deny" and (.hookSpecificOutput.permissionDecisionReason | test("## Cause") and test("where the bad data or behaviour comes from and why it is there at all") and test("already solves the same problem, or that none was found") and test("stale or missing"))' <<<"$out" >/dev/null \
    || fail "a fix issue with no Cause section was not refused with what the section holds; command: $1; output: $out"
}
# lastonly: 0 when $out is only the Done-when refusal (no_donewhen), the last check: every check here let it through.
lastonly() { jq -e '.hookSpecificOutput.permissionDecisionReason | startswith("Not run: each issue you file needs one \"## Done when\" section")' <<<"$out" >/dev/null; }
# passes <command>: the Cause and Design checks let it through: no word, or only the later benefit refusal or lastonly.
passes() {
  out=$(hook "$1"); [ -z "$out" ] || lastonly || jq -e '.hookSpecificOutput.permissionDecisionReason | startswith("Not run: each issue you file needs a line \"Benefit:")' <<<"$out" >/dev/null \
    || fail "the command was refused though it needed no Cause section; command: $1; output: $out"
}
# nobenefit <command>: the hook refuses it, saying a benefit line is missing.
nobenefit() {
  out=$(hook "$1")
  jq -e '.hookSpecificOutput.permissionDecision == "deny" and (.hookSpecificOutput.permissionDecisionReason | test("needs a line \"Benefit: <the live case it fixes, or the gain as measured>\" or \"Guards: <the risk>\""))' <<<"$out" >/dev/null \
    || fail "an issue with no benefit line was not refused for it; command: $1; output: $out"
}
# filed <command>: the hook lets it through with no word, or with lastonly (filing-donewhen.test.sh checks that check).
filed() { out=$(hook "$1"); [ -z "$out" ] || lastonly || fail "an issue with a benefit line was refused; command: $1; output: $out"; }
# untargeted <command>: every body check lets it through, then the hook denies it as the project it files in cannot
# be read (filing_targets), with one record in the host file too: that record is not always where it files.
untargeted() {
  out=$(hook "$1")
  jq -e '.hookSpecificOutput.permissionDecision == "deny" and (.hookSpecificOutput.permissionDecisionReason | startswith("Not run: the project this command files an issue in could not be read ("))' <<<"$out" >/dev/null \
    || fail "an issue whose project cannot be read was not denied for that alone; command: $1; output: $out"
}
body() { printf 'gh issue create --title "Fix it" %s --body "$(cat <<'"'EOF'"'\n%s\nEOF\n)"' "${2:-}" "$1"; }

# D1: `## What happens now` with no `## Cause` is refused (gh and `ask <project> testissue`); the same body with one passes.
t_what() {
case_ what
refused "$(body $'## What happens now\nThe pane shows no board.')"
refused "foreman.sh ask alpha testissue conveyor/x.test.sh 'Slow' '## What happens now
It is slow.'"
refused "gh issue create --title 'Fix it' --body \$'## What happens now\nIt breaks.\n## Causes\nnone'"
passes "$(body $'## What happens now\nThe pane shows no board.\n## Cause\nThe file is never trimmed.')"
passes "foreman.sh ask alpha testissue conveyor/x.test.sh 'Slow' '## What happens now
It is slow.
## Cause
The file grows.'"
printf '## What happens now\nIt breaks.\n' > "$T/body.md"
refused "gh issue create --title 'Fix it' --body-file $T/body.md"
printf '## What happens now\nIt breaks.\n## Cause\nThe cache is stale.\n' > "$T/body.md"
passes "gh issue create --title 'Fix it' --body-file $T/body.md"
# Bug (#1405): a body read from stdin (`--body-file -`) was never read, so a fix with no Cause passed. The `< file`
# redirect names its file, which is read as a named body file is.
printf '## What happens now\nIt breaks.\n' > "$T/fix.md"
refused "gh issue create --title x --body-file - < $T/fix.md"
refused "gh issue create --title x -F - <$T/fix.md"
passes "gh issue create --title x --body-file - < $T/body.md"
# Bug (#1518): the redirect was the first `<` anywhere, so a `<` in the title named the wrong file ('redirection'), and a
# file name with a space was cut at the space ('fix'): both passed without the body being read.
printf '## What happens now\nIt breaks.\n' > "$T/fix notes.md"
refused "gh issue create --title 'Handle < redirection' --body-file - < $T/fix.md"
refused "gh issue create --title \"it's <b>\" --body-file - < $T/fix.md"
refused "gh issue create --title x --body-file - < '$T/fix notes.md'"
refused "gh issue create --title x --body-file - < \"$T/fix notes.md\""
# Bug: a backslash and newline (a line continuation, which bash removes) was kept in the name, so no file was read.
refused "gh issue create --title x --body-file - < $T/\\"$'\n'"'fix notes.md'"
refused "gh issue create --title x --body-file - < \"$T/\\"$'\n'"fix notes.md\""
passes "gh issue create --title 'Handle < redirection' --body-file - < $T/body.md"
# Bug (#1518): a backslash was read as a plain character: an escaped quote in a title ended the quote early, so a `<`
# after it was missed, and `fix\ notes.md` was cut at the space and kept its backslash.
refused "gh issue create --title \"Fix \\\"quote < x\" --body-file - < $T/fix.md"
refused "gh issue create --title x --body-file - < $T/fix\\ notes.md"
passes "gh issue create --title \"Fix \\\"quote < x\" --body-file - < $T/body.md"
# Bug (#1518): a file name of an unquoted part and a quoted part (`dir/'fix notes.md'`) was cut after the unquoted part
# (`dir/`), so the body was not read.
refused "gh issue create --title x --body-file - < $T/'fix notes.md'"
refused "gh issue create --title x --body-file - < $T/\"fix notes.md\""
}

# Bug (#1405): the headings were found anywhere in the text, so '### Cause' counted as a Cause section and a sentence
# that quotes '## What happens now' made a new-work issue a fix issue. A heading is a line of its own with two hashes.
t_heading() {
case_ heading
refused "$(body $'## What happens now\nIt breaks.\n### Cause\nThe file is never trimmed.')"
refused "gh issue create --title 'Fix it' --body \$'## What happens now\nIt breaks.\n### Cause\nnone'"
passes "$(body $'A fix issue has a \'## What happens now\' section, and the form should say so.')"
passes "gh issue create --title 'Form' --body 'Each fix has a \`## What happens now\` section.'"
# Bug (#1405 review): a heading with up to three spaces before it is still a Markdown heading; it was not seen, so a
# fix with an indented Cause was refused and one with an indented What happens now passed with no Cause.
refused "$(body $'  ## What happens now\nIt breaks.')"
passes "$(body $'## What happens now\nIt breaks.\n  ## Cause\nThe file grows.')"
# Bug (#1510): a `## Cause` line inside a fenced code block counted as the heading, so a fix with no Cause section
# passed. A real heading after the block still counts, and a fence of tildes or one closed by the body's quote also ends.
refused "$(body $'## What happens now\nThe form drops the heading.\n\n```md\n ## Cause\n```')"
refused "$(body $'## What happens now\nIt breaks.\n~~~\n## Cause\n~~~')"
refused "gh issue create --title 'Fix it' --body \$'## What happens now\nIt breaks.\n\`\`\`\n## Cause\n\`\`\`'"
passes "$(body $'## What happens now\nIt breaks.\n```md\n## Cause\n```\n## Cause\nThe file grows.')"
passes "$(body $'## What happens now\nIt breaks.\n````\n```\n````\n## Cause\nThe file grows.')"
# A fence that opens on the line of the command (right after the quote that opens the body) hides its heading too.
refused "gh issue create --label bug --body \$'\`\`\`md\n ## Cause\n\`\`\`'"
# In a here-document a quote ends no fence: the text after "```\"" is still inside the block (Markdown: a closing fence has no text after it).
refused "$(body $'## What happens now\nThe form drops the heading.\n```md\n```"\n ## Cause\n```')"
# In a here-document or a body file a written \n is text, not a line break: it makes no fence that hides a real heading.
passes "$(body $'## What happens now\nThe form prints \\n~~~ as text.\n## Cause\nThe cache is stale.')"
printf '## What happens now\nIt prints \\n```\\n as text.\n## Cause\nThe cache is stale.\n' > "$T/fenced.md"
passes "gh issue create --title 'Fix it' --body-file $T/fenced.md"
# A body file is read without its fences too (#1510 review): read with them, a `## Cause` inside its code block would
# count as the heading and a fix with no Cause section would pass.
printf '## What happens now\nThe form drops the heading.\n\n~~~md\n## Cause\n~~~\n' > "$T/hidden.md"
refused "gh issue create --title 'Fix it' --body-file $T/hidden.md"
# Up to three spaces may stand between the quote that opens the body and its fence.
refused "gh issue create --label bug --body \$'  ~~~\n ## Cause\n~~~'"
# A double quote inside a single-quoted body ends no fence: the heading after it is still inside the block.
refused "gh issue create --label bug --body \$'~~~\n~~~\"\n ## Cause\n~~~'"
# Bug (#1510 review): `testissue` has no --body, so either quote ended its fence and this hidden heading counted.
refused "foreman.sh ask alpha testissue conveyor/x.test.sh 'Slow tests' \$'~~~\n~~~\"\n ## Cause\n~~~'"
# Bug: a `--body "` written in a testissue body's text set the body quote, so `~~~"` closed the fence again.
refused "foreman.sh ask alpha testissue conveyor/x.test.sh 'Slow tests' \$'The runner logs --body \"missing\".\n~~~\n~~~\"\n ## Cause\n~~~'"
# Bug: a title with a backslash-escaped space split into two words, so the body quote was never found.
refused "foreman.sh ask alpha testissue conveyor/x.test.sh Slow\\ tests \$'~~~\n~~~\"\n ## Cause\n~~~'"
# Bug: a line continuation (backslash, newline) before the body or its --body broke the word match, so the body quote
# was never found and `~~~"` closed the fence; before `testissue` it hid that the command files an issue at all.
refused "foreman.sh ask alpha testissue conveyor/x.test.sh 'Slow tests' \\
\$'~~~\n~~~\"\n ## Cause\n~~~'"
refused "gh issue create --label bug --body \\
\$'~~~\n~~~\"\n ## Cause\n~~~'"
refused "foreman.sh ask alpha \\
testissue conveyor/x.test.sh 'Slow tests' 'It is slow.'"
# A `<<` inside a quoted title is no here-document: the body's written \n are still line breaks, so its fence is read.
refused "gh issue create --label bug --title 'Fix << handling' --body \$'~~~\n ## Cause\n~~~'"
# Bug: a fence after the quote of a title ('~~~ handling') opened a block that never closed, so the body's real Cause
# and What happens now were hidden and a valid fix was refused. A quoted text that closes on its line holds no block.
passes "gh issue create --label bug --title '~~~ handling' --body \$'## What happens now\nThe form fails.\n## Cause\nThe cache is stale.'"
# Bug: a written \n in that title became a line break before the scan, so its quote closed on the next line and the
# block it opened hid the body's Cause. The block ends at the title's closing quote, not at its line.
passes "gh issue create --label bug --title '~~~ followed by \\n' --body \$'## What happens now\nThe form fails.\n## Cause\nThe cache is stale.'"
# After such a title closes, the rest of its line is read again: a body fence there still hides the Cause inside it.
refused "gh issue create --label bug --title '~~~ x\\n' --body \$'~~~\n## Cause\n~~~'"
# Bug: the rest of an opener after a quote was read as a closing fence, so `~~~ ~~~` (a tilde fence whose info string
# is ~~~) closed its own block and the Cause inside it counted. Only the closing quote ends the block on that line.
refused "gh issue create --label bug --title 'Fix the form' --body \$'~~~ ~~~\n## Cause\nThe cache is stale.\n~~~'"
# A `\\n` in an inline body is a backslash and an n: it makes no fence that hides a real Cause heading.
passes "gh issue create --label bug --body \$'The form prints \\\\n~~~ as text.\n## Cause\nThe cache is stale.'"
# Bug: a `\n` in a plain single quote is a backslash and an n to bash, but it was read as a line break, so `~~~ as
# text.'` opened a fence that hid the real Cause heading of the `$'...'` part after it, and a valid fix was refused.
passes "gh issue create --label bug --body 'The form prints \\n~~~ as text.'\$'\\n## Cause\\nThe cache is stale.'"
# Bug: that mark was turned back into a line break before the headings were read, so a `\n## Cause\n` written in a
# plain or double-quoted body (one line of text to gh) counted as a Cause heading and a fix with no Cause passed.
refused "gh issue create --title 'Fix the form' --label bug --body 'The form prints \\n~~~\\n## Cause\\n~~~ as text.'"
refused "gh issue create --title 'Fix the form' --label bug --body \"The form prints \\n## Cause\\n as text.\""
# A backtick opener with a backtick in its info string is no fence, so the heading after it counts.
passes "$(body $'## What happens now\nThe form prints this line:\n``` `name`\n## Cause\nThe cache is stale.')"
}

# A fence in a list item hides the `## Cause` in its block; a line outside the list is read as no item.
t_list() {
case_ list
# Bug (#1510 review): a fence after a list marker was no fence, so the indented `## Cause` in the item's code block
# counted as the heading and a fix with no Cause section passed. A heading after the item still counts.
refused "$(body $'## What happens now\nThe form prints an example.\n\n- ~~~\n  ## Cause\n  ~~~')"
refused "gh issue create --label bug --body \$'1. \`\`\`\n   ## Cause\n   \`\`\`'"
passes "$(body $'## What happens now\nIt breaks.\n- ~~~\n  x\n## Cause\nThe cache is stale.')"
# Bug (E1): a tab-indented line in the item's block ended it, so the `## Cause` after it counted.
refused "$(body $'## What happens now\nThe form prints an example.\n\n- ~~~\n\tExample output\n  ## Cause\n  ~~~')"
# Bug (#1510 review): a tab after the item indent was kept before the closing fence, so `  \t~~~` (two columns past the
# indent) did not close the block, the real `## Cause` after it was hidden and a valid fix was refused.
passes "$(body $'## What happens now\n- ~~~\n  Example output\n  \t~~~\n  ## Cause\n  The cache is stale.')"
# Bug (E2): an ordered list that starts at 2 cannot interrupt a paragraph, so `2. ~~~` there is text, not a fence,
# and the heading after it counts; one that starts at 1 can, and hides it; so can a later item of a list.
passes "$(body $'## What happens now\nThe form prints this line:\n2. ~~~\n   ## Cause\nThe cache is stale.')"
refused "$(body $'## What happens now\nThe form prints this line:\n1. ~~~\n   ## Cause\n   ~~~')"
refused "$(body $'## What happens now\n1. It breaks.\n2. ~~~\n   ## Cause\n   ~~~')"
# Bug (#1510 follow-up): a fence on the line after a list marker, indented past the item's text, was read with only
# three spaces cut, so it was no fence and the `## Cause` in the item's code block counted.
refused "$(body $'## What happens now\nThe form prints an example.\n\n- Example:\n    ~~~\n  ## Cause\n    ~~~')"
# Bug (E1 of the follow-up): a fence indented less than a nested item ended it but also lost the outer item, so the
# fence, in the outer item, was no fence and the `## Cause` in its block counted.
refused "$(body $'## What happens now\nThe form prints an example.\n\n- Outer:\n  1. Inner:\n    ~~~\n  ## Cause\n    ~~~')"
# Bug (E2 of the follow-up): a thematic break did not end the list, so an indented code line after it was read as a
# fence in the item and hid the real `## Cause` heading.
passes "$(body $'## What happens now\nThe form fails.\n\n- Example\n***\n\n    ~~~\n  ## Cause\nThe cache is stale.')"
# Bug (E2, follow-up): only a paragraph at column 0 ended the list, so after a paragraph indented 1 (left of the item
# text at 2, so outside the list) `2. ~~~` was still a fence and hid the heading. A paragraph at the item text stays in it.
passes "$(body $'## What happens now\n- One example.\n\n A separate paragraph.\n2. ~~~\n   ## Cause\nThe cache is stale.')"
refused "$(body $'## What happens now\n- One example.\n\n  More of the item.\n2. ~~~\n   ## Cause\n   ~~~')"
# Bug (E1): the list kept the text indent of its first item (2), not of its last (3), so a paragraph at 2 after the
# second item stayed in the list and `2. ~~~` hid the heading after it.
passes "$(body $'## What happens now\n- First example.\n-  Second example.\n\n  A separate paragraph.\n2. ~~~\n   ## Cause\nThe cache is stale.')"
# Bug (E2): the spaces that start an indented code block after `1.` counted as item indent (6, not 3), so the
# paragraph at 3 left the list and `2. ~~~` was read as text: the heading inside its fence counted.
refused "$(body $'## What happens now\n1.     Example output\n\n   More of the item.\n2. ~~~\n   ## Cause\n   ~~~')"
}

# The quote that opens a gh body comes from the real `--body`: an `ask ... testissue` or a `--body "` in the title is text.
t_quote() {
case_ quote
# Bug (#1510 review): `ask ... testissue` in a gh title was read as the command, so `--body` was skipped: no body quote
# was set and `~~~"` closed the fence; in the second, the title's `'c'` set it to `'`, so the `"~~~` fence was none.
refused "gh issue create --label bug --title 'Fix ask conveyor-belt testissue' --body \$'~~~\n~~~\"\n ## Cause\n~~~'"
refused "gh issue create --label bug --title \"Fix ask p testissue a b 'c'\" --body \"~~~
 ## Cause
~~~\""
# Bug (review E1): a `--body "` inside the title set the body quote to `"`, so the `$'...'` body's fence was not read.
refused "gh issue create --label bug --title 'Document ask conveyor-belt testissue and the --body \"flag\"' --body \$'~~~\n ## Cause\n~~~'"
# Bug (review E2): in a command that files two issues, the last body's quote (`"`) was used for both, so the first
# body's `$'~~~` fence was none and its ` ## Cause` counted; the same with an `ask ... testissue` body's quote, and
# line continuations before the second issue's words.
refused "gh issue create --label bug --title Fix --body \$'~~~\n ## Cause\n~~~'; gh issue create --title Docs --body \"Summary\""
refused "gh issue create --label bug --title Fix \\
--body \$'~~~\n ## Cause\n~~~'; \\
foreman.sh ask alpha testissue conveyor/x.test.sh Slow \"Summary\""
# #1623: the issue's proof, a fenced `## Cause` after a shell comment that holds a double quote, is refused.
refused $'# The form prints a literal "\ngh issue create --label bug --title Example --body \'~~~\n## Cause\n~~~\''
# Bug (#1623 review E1): the comment's `"` was read as an open quote, so no body quote was found and `~~~"` (text in the
# `'...'` body) closed the fence: the fenced `## Cause` counted. The same with a `'` in the comment and a `"..."` body.
refused $'# The form prints a literal "\ngh issue create --label bug --title Example --body \'~~~\n~~~"\n## Cause\n~~~\''
refused $'# it\'s\ngh issue create --label bug --title Example --body "~~~\n~~~\'\n## Cause\n~~~"'
# Bug (#1623): with no body quote, `x "```` (text in the `'...'` body) opened a fence, so the real fence after it was
# read as its end and the `## Cause` in the real fence counted.
refused $'# The form prints a literal "\ngh issue create --label bug --title Example --body \'## What happens now\nx "```\n```\n## Cause\n```\n```\''
# Bug (#1623): a `<<EOF` in a comment made the command read as a here-document, where a quote opens no fence; and a
# `## Cause` comment line counted as the body's Cause section.
refused $'# use <<EOF\ngh issue create --label bug --title Example --body \'~~~\n## Cause\n~~~\''
refused $'## Cause\ngh issue create --label bug --title Example --body \'## What happens now\nx\''
# Bug (#1623 review E2): a `<<EOF` in a quote, with the comment after it made spaces, ended its line, so the command was
# read as a here-document and the fenced `## Cause` counted. A `<<` in a quote is text.
refused $'echo \'Use <<EOF\' # example\ngh issue create --label bug --title Example --body \'~~~\n## Cause\n~~~\''
# Bug (#1623 review E3): the last two `<` of a `<<<` here-string, before a quote made x, were read as a here-document,
# where a quote opens no fence, so the fenced `## Cause` counted. A `<<<` is no here-document.
refused $'gh issue create --label bug --title Example --body-file - <<< \'~~~\n## Cause\n~~~\'\n# example'
# Bug (#1623 review, follow-up): a line continuation splitting `<<<` (`<\` at a line end, `<<` on the next line) left
# the last two `<` read as a here-document; Bash removes the continuation and reads one `<<<` here-string.
refused $'gh issue create --label bug --title Example --body-file - <\\\n<< \'~~~\n## Cause\n~~~\'\n# example'
# Bug (#1623 review, follow-up): a `<<<` here-string set no body quote, so `~~~"` (text in the `'...'` here-string)
# closed the fence and the fenced `## Cause` counted; the same with `~~~'` in a `"..."` here-string.
refused $'gh issue create --label bug --title Example --body-file - <<< \'~~~\n~~~"\n## Cause\n~~~\'\n# example'
refused $'gh issue create --label bug --title Example --body-file - <<< "~~~\n~~~\'\n## Cause\n~~~"'
# Bug (follow-up review E1): Bash reads the same here-string with no space around `<<<`, but a word touching `<<<` hid
# its body quote, and a quote touching `<<<` was no place a fence may follow, so the fenced `## Cause` counted.
refused $'gh issue create --label bug --title Example --body-file -<<< \'~~~\n~~~"\n## Cause\n~~~\'\n# example'
refused $'gh issue create --label bug --title Example --body-file - <<<\'~~~\n## Cause\n~~~\'\n# example'
# Bug (#1623 review, follow-up E1): a command with a here-document was read whole as written, so a `## Cause` shell
# comment after the body's end word counted as the body's Cause section; split (`<\` and `<EOF`) or not. Bash reads
# only the lines up to the end word as the body.
refused $'gh issue create --label bug --title Example --body-file - <\\\n<EOF\nThe form fails.\nEOF\n## Cause'
refused $'gh issue create --label bug --title Example --body-file - <<EOF\nThe form fails.\nEOF\n## Cause'
# Bug (#1623 review, follow-up 2, E1): the text after a body was read from a new start, so the `"` that closes a
# `"$(cat <<EOF` quote opened one and the `## Cause` comment after it counted; split (`<\` and `<EOF`) or not.
refused $'gh issue create --label bug --title Example --body "$(cat <\\\n<EOF\nThe form fails.\nEOF\n)"\n## Cause'
refused $'gh issue create --label bug --title Example --body "$(cat <<EOF\nThe form fails.\nEOF\n)"\n## Cause'
# Bug (#1623 review, follow-up 3, E1): a `$(...)` in a double quote was read as quoted text, so a `## Cause` comment
# inside it, after the body's end word, counted. Bash reads shell text there, where a `#` starts a comment.
refused $'gh issue create --label bug --title Example --body "$(cat <<EOF\nThe form fails.\nEOF\n## Cause\n)"'
# A comment in a backquote part ends at its closing backquote, as Bash finds that end first: the real Cause section
# after it is body text and lets the issue through.
passes $'gh issue create --label bug --title Example --body "The form fails. `true # x`\n## Cause\ny"'
# Bug (#1623 review, follow-up): in a UTF-8 locale awk (mawk) counted the bytes of the `<<EOF` line and Bash cut the
# command at that many characters, so the `é` in the title moved the cut into the body: `## Cause` read as `# Cause`.
# mb, not c: the runner below names each case in c, and its `.passed` mark is written with it. Any UTF-8 locale the
# host has is used: a host with no C.UTF-8 (macOS) gave Bash's locale warning as the hook's output, read as a refusal.
mb=$'gh issue create --label bug --title \'Café fails\' --body-file - <<EOF\n## Cause\nThe cache is stale.\nBenefit: the form works.\nEOF'
u=$(locale -a 2>/dev/null); u=$(grep -im1 'utf-\{0,1\}8$' <<<"$u") || u=${LC_ALL:-${LANG:-C}}
out=$(LC_ALL=$u hook "$mb"); [ -z "$out" ] || lastonly || fail "a Cause section after a multibyte title was refused in locale $u; command: $mb; output: $out"
# The body of a split `<\` `<EOF` here-document is still read: its real Cause section lets the issue through.
passes $'gh issue create --label bug --title Example --body-file - <\\\n<EOF\nThe form fails.\n## Cause\nx\nEOF'
# Bug (#1623): a `#` after a line continuation starts a comment as bash reads it (the continuation is no character).
refused $'echo a \\\n# "\ngh issue create --label bug --title Example --body \'~~~\n~~~"\n## Cause\n~~~\''
# A comment ends at its line end: the body after it is read, and its real Cause section lets the issue through.
passes $'# a comment "\ngh issue create --label bug --title Example --body \'## What happens now\nx\n## Cause\ny\''
# Bug (#1623 review, follow-up): a `## Cause` comment before a here-document body counted as its Cause section (the
# here-document path read the command with its comments); heredocs makes the comment spaces.
refused $'## Cause\ngh issue create --title Example --body "$(cat <<\'EOF\'\n## What happens now\nIt breaks.\nEOF\n)"'
# Bug (#1623 review, follow-up): the options were read from the command with its comments, so a `--body-file` in a
# comment hid the real body file (the fix passed), and a `--label bug` or an `ask ... testissue` in a comment made an
# issue with no fix in it a fix (refused).
printf '## What happens now\nIt breaks.\n' > "$T/fix.md"
refused "# --body-file $T/none.md"$'\n'"gh issue create --title Example --body-file $T/fix.md"
refused "# < $T/none.md"$'\n'"gh issue create --title Example --body-file - < $T/fix.md"
passes $'# --label bug\ngh issue create --title Example --body \'A note.\''
passes $'gh issue create --title Example --body \'A note.\' # -l bug'
passes $'# ask alpha testissue conveyor/x.test.sh Slow x\ngh issue create --title Example --body \'A note.\''
# Bug (#1623 review, follow-up, E1): the options were read from the command with its here-document bodies, so the quote
# of `It's` in a body opened a quote that ran on past the end word and made the comment after it a `--label bug`
# (refused), or hid the real `< file` behind a commented one.
passes $'gh issue create --title Example --body-file - <<\'EOF\'\nIt\'s a note.\nEOF\n# --label bug'
# Bug (#1623 review, follow-up): a `--label bug` written in a here-document body is body text, not an option; read
# from the command with its bodies kept (heredocs "$cmd"), the label scan made an issue with no fix in it a fix (refused).
passes $'gh issue create --title Example --body-file - <<\'EOF\'\nExample: --label bug\nEOF'
refused "gh issue create --title Example --body-file - <<'EOF'"$'\n'"It's a note."$'\n'"EOF"$'\n'"# < $T/none.md"$'\n'"gh issue create --title Example --body-file - < $T/fix.md"
}

# unfenced <inline> <quote> <text> keeps what is outside the fences and reads on after each block ends.
t_fence() {
CASE=fence
. "$SRC/filing-cause.sh"
local o
o=$(unfenced 0 "" $'a\n~~~\nx\n~~~\nb\nc') || fail "unfenced failed"
[ "$o" = $'a\nb\nc' ] || fail "text after a closing tilde fence was not read on; got: $o"
o=$(unfenced 1 "" $'a\n```\nx\n```\nb') || fail "unfenced failed"
[ "$o" = $'a\nb' ] || fail "text after a closing backtick fence was not read on; got: $o"
o=$(unfenced 1 "'" $'x $\'```md\ny\n```\'\nafter') || fail "unfenced failed"
[ "$o" = $'\'\nafter' ] || fail "an inline body's closing quote did not end the block, or its opener was not found; got: $o"
o=$(unfenced 0 "" $'a\n```\nx\n```"\ny\n```\nz') || fail "unfenced failed"
[ "$o" = $'a\nz' ] || fail "a here-document fence was closed by a quote, or not by the real fence; got: $o"
o=$(unfenced 1 "'" $'x $\'~~~\n~~~"\nz\n~~~\'\nafter') || fail "unfenced failed"
[ "$o" = $'\'\nafter' ] || fail "a double quote ended a block of a single-quoted body; got: $o"
o=$(unfenced 0 "" $'a\n``` `x`\nb') || fail "unfenced failed"
[ "$o" = $'a\n``` `x`\nb' ] || fail "a backtick opener with a backtick in its info string hid text; got: $o"
# A fence in a (nested) list item closes at its fence read after the item's indent, and a blank line stays inside it.
# The line `    z` after the closing fence is still in the item: it is read only if that fence closed the block.
o=$(unfenced 0 "" $'a\n- * ~~~\n    x\n\n    y\n    ~~~\n    z\nb') || fail "unfenced failed"
[ "$o" = $'a\n    z\nb' ] || fail "a fence in a nested list item was not hidden, or not closed after the item's indent; got: $o"
# Bug (E1): a tab counted as no indent, so a tab-indented line in the item ended its block early.
o=$(unfenced 0 "" $'- ~~~\n\tx\n  y\n  ~~~\nb') || fail "unfenced failed"
[ "$o" = $'b' ] || fail "a tab-indented line ended the block of its list item; got: $o"
# A fence four columns past the item indent (`  \t` then two spaces) is code in the block, not its closing fence.
o=$(unfenced 0 "" $'- ~~~\n  \t  ~~~\n  x\n  ~~~\nb') || fail "unfenced failed"
[ "$o" = $'b' ] || fail "a fence four columns past the item indent closed its block; got: $o"
# A line indented less than the item ends the item and its block: the text from it on is read.
o=$(unfenced 0 "" $'- ```\n  x\nb\n- c') || fail "unfenced failed"
[ "$o" = $'b\n- c' ] || fail "a line indented less than the list item did not end its block; got: $o"
# Bug (#1510 follow-up): a fence on a later line of a list item is read after the item's indent, so it hides its block.
o=$(unfenced 0 "" $'- Example:\n    ~~~\n  x\n    ~~~\nb') || fail "unfenced failed"
[ "$o" = $'- Example:\nb' ] || fail "a fence on the line after a list marker was not read after the item's indent; got: $o"
# A paragraph after a blank line, indented less than the item, ends it: a fence 4 columns in after that is no fence.
o=$(unfenced 0 "" $'- a\n\nb\n    ~~~\nx') || fail "unfenced failed"
[ "$o" = $'- a\n\nb\n    ~~~\nx' ] || fail "a list item went on past a paragraph that ended it; got: $o"
# With <mark> 1 (the benefit hold reads fences only this way) every line is kept: a line in a block gets \001, its
# opening fence \002 and its closing fence nothing, for a block in a list item and one left open at the end too.
# Bug: without the mode, the benefit hold kept its own fence reader apart from this one.
o=$(unfenced 0 "" $'a\n- ~~~\n  x\n\n  ~~~\nb\n```\ny' 1) || fail "unfenced failed"
[ "$o" = $'a\n\002- ~~~\n\001  x\n\001\n  ~~~\nb\n\002```\n\001y' ] || fail "unfenced 0 \"\" <text> 1 did not mark each fenced line; got: $(printf '%s' "$o" | od -c)"
}

# D2: a `bug` label makes it a fix issue, whatever its body. `testissue` files with the pack's type label (`bug` here),
# so a testissue with no Cause section is refused though its body has no `## What happens now` either.
t_bug() {
case_ bug
refused "foreman.sh ask alpha testissue conveyor/x.test.sh 'Speed up tests' 'Measured: 12 CPU s.'"
passes "foreman.sh ask alpha testissue conveyor/x.test.sh 'Speed up tests' 'Measured: 12 CPU s.
## Cause
The suite runs twice.'"
refused "$(body $'Something is wrong.' '--label bug')"
refused "$(body $'Something is wrong.' '-l priority,bug')"
refused "$(body $'Something is wrong.' '--label=Bug')"
passes "$(body $'Something is wrong.\n## Cause\nA stale file.' '--label bug')"
passes "$(body $'Something is wrong.' '--label debugging')"
}

# D3: ordered new work with neither passes, and so does a fix issue of a session that is not the Foreman's: the engine
# files its follow-ups, release fixes and main fixes itself, through no Foreman hook, and a hook of another session
# does nothing.
t_new() {
case_ new
passes "$(body $'## Done when\nThe page shows the new row.' '--label enhancement')"
passes "gh issue view 7 --label bug"
# Bug caught (#1347): `ask <project> card` (a Foreman's order, or with --release a release fix card) was checked for a Cause section
# as a fix issue is, so the Foreman could not order a card with no GitHub issue, whatever its Rules switch; the engine itself asks an order that files an issue for its Cause section (cardnew(), testcards.test.sh nioff).
passes "foreman.sh ask alpha card 'Add a row' 'Make it so.'"
passes "foreman.sh ask alpha card --release 1.1.0 'Fix a.test.sh' 'It fails.'"
out=$(cd "$M" && jq -cn --arg c "$(body $'## What happens now\nIt breaks.')" '{session_id: "s2", tool_use_id: "x", tool_input: {command: $c}}' | bash "$SRC/foreman.sh" filing 2>&1)
[ -z "$out" ] || fail "a fix issue filed in a session that is not the Foreman's was checked; command: $(body $'## What happens now\nIt breaks.'); output: $out"
}

# Bug caught: only `ask <project> card` and `testissue` (lib.sh benefit_line) asked for a benefit line, so a Foreman's
# `gh issue create` with a Cause section and no `Benefit:` or `Guards:` line was filed, and the benefit hold could not
# read why the issue is worth building. The hook now asks it of every issue the Foreman files.
t_benefit() {
case_ benefit
nobenefit "$(body $'Something is wrong.\n## Cause\nA stale file.' '--label bug')"
nobenefit "foreman.sh ask alpha testissue conveyor/x.test.sh 'Speed up tests' 'Measured: 12 CPU s.
## Cause
The suite runs twice.'"
nobenefit "$(body $'## Done when\nThe row shows.\nBenefit:\n## Cause\nNone.')"
nobenefit "gh issue create --title x --body 'Benefit:'"
nobenefit "$(body $'```\nBenefit: a row\n```\n## Done when\nThe row shows.')"
nobenefit "gh issue create --title One --body 'Benefit: a row'; gh issue create --title Two --body 'No line.'"
nobenefit "gh -R example/alpha issue 'create' --title x --body 'No line.'"
nobenefit "conveyor.sh gh-write issue --repo example/alpha new --title x"
# Bug caught (E1, E2): a direct `conveyor.sh testissue`, a `gh api` post to an issues list and a subcommand made by an
# expansion that carries a body filed with no benefit line, as only `gh issue create` and `ask ... testissue` were read.
nobenefit "bash \"\$HOME/conveyor/conveyor.sh\" testissue conveyor/x.test.sh 'Speed up tests' \$'Measured: 12 CPU s.\n## Cause\nThe suite runs twice.'"
# A `${name}/` directory first is a script path too: the allowlist for bash's script word keeps it.
nobenefit "bash \"\${HOME}/conveyor/conveyor.sh\" testissue conveyor/x.test.sh 'Speed up tests' \$'Measured: 12 CPU s.\n## Cause\nThe suite runs twice.'"
# A direct testissue files a fix issue, as `ask <project> testissue` does: it needs its Cause section first.
refused "conveyor.sh testissue conveyor/x.test.sh 'Speed up tests' \$'Measured: 12 CPU s.\nBenefit: 12 CPU s less a run.'"
nobenefit 'gh api repos/example/alpha/issues -f title=example -f body=example'
nobenefit 'gh api -f title=example repos/example/alpha/issues'
nobenefit 'sub=create; gh issue "$sub" --title example --body example'
filed "conveyor/conveyor.sh testissue conveyor/x.test.sh 'Speed up tests' \$'Measured: 12 CPU s.\nBenefit: 12 CPU s less a run.\n## Cause\nThe suite runs twice.'"
filed "gh api repos/example/alpha/issues -f title=example -f 'body=Benefit: the owner asked for it.'"
filed "sub=create; gh issue \"\$sub\" --title example --body 'Guards: data loss on restart.'"
# A command taken for filing whose body cannot be read (another client, a subcommand made by an expansion with no body)
# passes the body checks: refusing it there would block the Foreman's reads of the issues list too. Where its project
# cannot be read too (the expanded subcommand), the target check then refuses it.
filed "curl --netrc https://api.github.com/repos/example/alpha/issues"
filed 'gh api repos/example/alpha/issues'
untargeted 'sub=create; gh issue "$sub" --title x'
untargeted 'gh issue "$sub" 7'
filed "$(body $'Something is wrong.\n## Cause\nA stale file.\nBenefit: the owner saw the pane empty.' '--label bug')"
filed "$(body $'## Done when\nThe row shows.\n  Guards: data loss on restart.')"
filed "gh issue create --title x --body 'Benefit: the owner asked for it.'"
filed "foreman.sh ask alpha testissue conveyor/x.test.sh 'Speed up tests' \$'Measured: 12 CPU s.\nBenefit: 12 CPU s less a run.\n## Cause\nThe suite runs twice.'"
printf 'Benefit: a row.\n' > "$T/good.md"
filed "gh issue create --title x --body-file $T/good.md"
# A body file that cannot be read is refused with its path, as its line could not be seen.
out=$(hook "gh issue create --title x --body-file $T/none.md")
jq -e --arg p "$T/none.md" '.hookSpecificOutput.permissionDecision == "deny" and (.hookSpecificOutput.permissionDecisionReason | contains("cannot be read") and contains($p) and contains("Benefit:"))' <<<"$out" >/dev/null \
  || fail "an unreadable body file was not refused with its path named; command: gh issue create --title x --body-file $T/none.md; output: $out"
}

# Bug (#1850): a `gh api` field `-F body=@<file>` was read as a file named `body=@<file>`, so a post of an issue whose
# body file has a Benefit line was refused as unreadable. The file after the `@` is read; a `title=` field is no body file.
# The value is one shell word: a quote after the `@` (`body=@"<file>"`) and a field joined to `-F` (`-Fbody=@<file>`)
# name the file too. An option quoted in an inline body is text: it names no file to refuse as unreadable. A `title=@`
# field names a missing file here: the post is let through only when that field is not read as the body file.
t_apifield() {
case_ apifield
printf 'Depends on: #1\nBenefit: a row.\n' > "$T/good.md"
printf 'Depends on: #1\n' > "$T/bad.md"
local c u
for c in "-F title=@$T/none.md -F body=@$T/good.md" "--field 'body=@$T/good.md'" "-F body=@\"$T/good.md\"" "-Fbody=@$T/good.md"; do
  filed "gh api repos/example/alpha/issues $c"
done
# Bug (E4): in a UTF-8 locale mawk counts the bytes of `é` and Bash counts one character, so the file name was cut one
# byte late (its leading `/` lost) and the file was refused as unreadable. Any UTF-8 locale the host has is used.
u=$(locale -a 2>/dev/null | grep -im1 'utf-\{0,1\}8$') || u=${LC_ALL:-${LANG:-C}}
for c in "gh issue create --title 'Café fails' --body-file $T/good.md" "gh api repos/example/alpha/issues -F title='Café' -F body=@$T/good.md"; do
  out=$(LC_ALL=$u hook "$c")
  [ -z "$out" ] || lastonly || fail "a body file after a non-ASCII title was not read in locale $u; command: $c; output: $out"
done
nobenefit "gh api repos/example/alpha/issues -F title=x -F body=@$T/bad.md"
# Bug caught (review F3): with no body option the check read the command whole, where a `body=` inside the field's
# Markdown started a line, so `See body=Benefit:` passed. Two `body=` fields give no body each gh files (one gh refuses
# them), so the Benefit check refuses them by name, in either order (filing-donewhen.test.sh t_lastfile).
nobenefit "gh api repos/example/alpha/issues -f title=x -f body=\$'See body=Benefit: example\n## Done when\n- The row shows.'"
for c in "-f body=\$'Benefit: a row.\n## Done when\n- The row shows.' -f body='See body=Benefit: x'" \
  "-f body='See body=Benefit: x' -f body=\$'Benefit: a row.\n## Done when\n- The row shows.'"; do
  out=$(hook "gh api repos/example/alpha/issues $c")
  jq -e '.hookSpecificOutput.permissionDecisionReason | startswith("Not run: the command gives the body field more than once: ") and contains("\"Benefit:\" line")' <<<"$out" >/dev/null \
    || fail "two body= fields were not refused by the Benefit check; command: gh api repos/example/alpha/issues $c; output: $out"
done
# Bug (E3): another command's `--body-file` gave a `gh api` post the Benefit line its own body file does not have.
nobenefit "printf '%s\n' --body-file \"$T/good.md\"; gh api repos/example/alpha/issues -F body=@$T/bad.md"
# Bug (E3): `gh issue create` or `gh api` in a later printf's words was taken for the filing command, so its
# `--body-file` or `body=@` gave the post that runs first the Benefit line its own body does not have.
nobenefit "gh api repos/example/alpha/issues -f body='No benefit line.'; printf '%s\n' gh issue create --body-file \"$T/good.md\""
nobenefit "printf '%s\n' gh api -F body=@$T/good.md; gh api repos/example/alpha/issues -F body=@$T/bad.md"
# Bug: a `gh issue comment` with a body option was taken for the filing command before `gh api`, so the API body file
# was not read and the issue was refused for a missing Benefit line. A written subcommand files no issue.
for c in "gh issue comment 7 --body 'Thanks.'" "gh issue -R \"\$repo\" comment 7 --body 'Thanks.'"; do
  filed "gh api repos/example/alpha/issues -f title=example -F body=@$T/good.md; $c"
done
nobenefit "gh api repos/example/alpha/issues -f title=example -F body=@$T/bad.md; gh issue comment 7 --body-file $T/good.md"
# Bug: with the comment first, its inline body was read from place 0 of the text before the filing command, so the
# comment's `Benefit:` line let through an issue whose own body (with a valid Done-when section) has none.
printf 'Depends on: #1\n\n## Done when\n- It works.\n' > "$T/issue.md"
for c in "gh api repos/example/alpha/issues -f title=example -F body=@$T/issue.md" "gh issue create --title example --body-file $T/issue.md"; do
  nobenefit "gh issue comment 7 --body 'Benefit: a row.'; $c"
done
# Bug (E1): a filing command behind a wrapper (`command gh`, `env X=1 /usr/bin/gh`, `conveyor.sh gh-write`) did not
# match at its start, so the whole text was read and the later printf's `--body-file` gave it the Benefit line. A
# wrapper no pattern knows (`xargs`) still makes its own command the one read, as it names gh before the printf.
u='api repos/example/alpha/issues -f body=x' p='api -X PATCH repos/example/alpha/issues/7 -f body=x $X'
# fixed limit: `timeout 60` is text of a command the hook reads, never run; it is the wrapper under test.
for c in "command gh $u" "env X=1 /usr/bin/gh $u" "timeout 60 gh $u" "xargs gh $u" "bash conveyor/conveyor.sh gh-write $u"; do
  nobenefit "$c; printf '%s\n' gh issue create --body-file \"$T/good.md\""
done
# Bug (E2): `bash -c ':'`, `sh -s` and `command -v` run no gh, but were taken for wrappers, so the body file in their
# words gave the post the Benefit line. Bug (E3): with no command that starts with gh, the first one that names gh
# (a printf) was read, not the xargs that runs the post. Bug (E3): a later direct post was read for the
# xargs post too, so good.md gave the xargs post's body the Benefit line.
# Bug (E2): `bash /usr/bin/gh` and `sh gh` run no gh (bash cannot run the gh binary as a script), but `bash` and `sh`
# were wrappers before any word, so their body file gave the post the Benefit line. Bug (E1): `sh` before
# conveyor.sh or foreman.sh runs no gh (a POSIX sh such as dash stops in these bash scripts), but was read as their
# runner, so a later `sh conveyor.sh gh-write` or `testissue` gave the post its Benefit line. Bug (E2, round 2):
# `bash --conveyor.sh` runs nothing (bash refuses the option), but a word that ends in conveyor.sh or foreman.sh was
# read as the script. Bug (E3, round 2): a later `sh conveyor.sh testissue` made the post a testissue, so it was
# refused for its Cause section, not its Benefit line. Bug (E2, round 3): `bash $'--conveyor.sh'` (or `$"--…"`, or
# `$'\x2d-…'`) is the same refused option, but the read kept the `$` and took the word for a script. Bug (E1, round
# 4): `bash +Zconveyor.sh` and `opt=--; bash "${opt}conveyor.sh"` are refused options too, but were read as scripts.
# Bug (F1, round 5): `opt=--; bash "${opt}/conveyor.sh"` (or `$opt/`) is `--/conveyor.sh`, refused too, but a `$name/` or
# `${name}/` start was still read as a script directory, so its body file gave the post the Benefit line. A testissue
# line keeps a PATCH of one issue ($p): the testissue word has the hook read the command, and the PATCH is its one gh
# command, a filing only by its unquoted `$X` (which can split into `-X POST` and the list; a PATCH with none files
# nothing and is passed over: follow-up F2 of #2034); a post to the issues list beside a testissue word is refused for
# its Cause section first.
for c in "gh $u; bash --conveyor.sh gh-write issue create --body-file \"$T/good.md\"" \
  "gh $u; opt=--; bash \"\${opt}/conveyor.sh\" gh-write issue create --body-file \"$T/good.md\"" \
  "gh $p; opt=--; bash \$opt/conveyor.sh testissue conveyor/x.test.sh Slow 'Benefit: a row.'" \
  "gh $p; opt=--; bash \"\${opt}/foreman.sh\" ask alpha testissue conveyor/x.test.sh Slow 'Benefit: a row.'" \
  "gh $u; bash \$'--conveyor.sh' gh-write issue create --body-file \"$T/good.md\"" \
  "gh $u; bash \$\"--conveyor.sh\" gh-write issue create --body-file \"$T/good.md\"" \
  "gh $u; bash \$'\\x2d-conveyor.sh' gh-write issue create --body-file \"$T/good.md\"" \
  "gh $u; bash +Zconveyor.sh gh-write issue create --body-file \"$T/good.md\"" \
  "gh $u; opt=--; bash \"\${opt}conveyor.sh\" gh-write issue create --body-file \"$T/good.md\"" \
  "gh $p; bash +Zconveyor.sh testissue conveyor/x.test.sh Slow 'Benefit: a row.'" \
  "gh $p; opt=--; bash \"\${opt}foreman.sh\" ask alpha testissue conveyor/x.test.sh Slow 'Benefit: a row.'" \
  "gh $p; bash \$'--conveyor.sh' testissue conveyor/x.test.sh Slow 'Benefit: a row.'" \
  "gh $p; bash \$'--foreman.sh' ask alpha testissue conveyor/x.test.sh Slow 'Benefit: a row.'" \
  "gh $p; bash --conveyor.sh testissue conveyor/x.test.sh Slow 'Benefit: a row.'" \
  "gh $p; bash --foreman.sh ask alpha testissue conveyor/x.test.sh Slow 'Benefit: a row.'" \ "gh $u; bash -c ':' gh issue create --body-file \"$T/good.md\"" "gh $u; sh -s gh issue create --body-file \"$T/good.md\"" \
  "printf '%s\n' body=x | xargs gh api repos/example/alpha/issues -f; gh api repos/example/alpha/issues -F body=@\"$T/good.md\"" \
  "gh $u; bash /usr/bin/gh issue create --body-file \"$T/good.md\"" "gh $u; sh gh issue create --body-file \"$T/good.md\"" \
  "gh $u; sh conveyor/conveyor.sh gh-write issue create --body-file \"$T/good.md\"" \
  "gh $p; sh conveyor/conveyor.sh testissue conveyor/x.test.sh Slow 'Benefit: a row.'" \
  "gh $p; sh conveyor/foreman/foreman.sh ask alpha testissue conveyor/x.test.sh Slow 'Benefit: a row.'" \
  "command -v gh api -F body=@$T/good.md; gh $u" "printf '%s\n' gh api -F body=@$T/good.md; printf '%s\n' body=x | xargs gh api repos/example/alpha/issues -f"; do
  nobenefit "$c"
done
filed "command gh issue create --title x --body-file \"$T/good.md\""
# The one command that names gh (behind xargs) is still read alone: the printf's bad.md is not its body.
filed "printf '%s\n' --body-file $T/bad.md | xargs gh api repos/example/alpha/issues -F body=@$T/good.md"
nobenefit "gh issue create --title x --body 'Use --field body=@$T/none.md'"
nobenefit "gh issue create --title x --body 'Use -F $T/none.md'"
}

# Bug (#1730): an issue that asks for new work (`## What to build`) left its design to the builder (where data is kept, its
# key, its limits), and the review found fault with those choices. The filing check now asks for a `## Design` section.
t_design() {
case_ design
design_refused() { # <command>: refused with the NO_DESIGN text, which names the four things the section decides
  out=$(hook "$1")
  jq -e '.hookSpecificOutput.permissionDecision == "deny" and (.hookSpecificOutput.permissionDecisionReason | test("## Design") and test("where each new piece of data is kept \\(the file or record\\) and its key") and test("each limit as a number with its unit") and test("the one place that reads it") and test("for example") and test("A or B"))' <<<"$out" >/dev/null \
    || fail "an issue with What to build and no Design section was not refused with the Design text; command: $1; output: $out"
}
design_refused "$(body $'## What to build\nA note is kept for each card.')"
design_refused "$(body $'## Done when\nx\n## What to build\nA note.' '--label enhancement')"
design_refused "gh issue create --title 'New' --body \$'## What to build\nA note.\n### Design\nnone'"
design_refused "foreman.sh ask alpha testissue conveyor/x.test.sh 'Slow' '## Cause
Stale.
## What to build
A note.'"
printf '## What to build\nA note.\n' > "$T/new.md"
design_refused "gh issue create --title 'New' --body-file $T/new.md"
# A `## Design` line in a fenced block is no heading, and the fix issue with neither section is told about Cause first.
design_refused "$(body $'## What to build\nA note.\n```md\n## Design\n```')"
refused "$(body $'## What happens now\nIt breaks.\n## What to build\nA note.')"
passes "$(body $'## What to build\nA note.\n## Design\nThe note is kept in notes.json, keyed by card, 200 characters.')"
passes "$(body $'## What happens now\nIt breaks.\n## Cause\nStale.\n## Design\nx\n## What to build\ny')"
printf '## What to build\nA note.\n## Design\nNotes are kept in notes.json.\n' > "$T/new.md"
passes "gh issue create --title 'New' --body-file $T/new.md"
}

# Bug (#1730 review): a command that files two issues was read as one text, so a `## Design` (or `## Cause`) in one
# issue, or a `bug` label on one, counted for the other: an issue with no Design, or a fix with no Cause, passed.
# Each issue is now read in its own part (filing_parts).
t_two() {
case_ two
out=$(hook "gh issue create --title One --body \$'## What to build\nA note.'; gh issue create --title Two --body \$'## Design\nUse notes.json.'")
jq -e '.hookSpecificOutput.permissionDecision == "deny" and (.hookSpecificOutput.permissionDecisionReason | test("## Design"))' <<<"$out" >/dev/null \
  || fail "the first issue's missing Design section was not refused, as the second's Design counted for it; output: $out"
refused "gh issue create --title One --body \$'## What happens now\nIt breaks.'; gh issue create --title Two --body \$'## Cause\nStale.'"
refused "gh issue create --label bug --title One --body 'It breaks.' && gh issue create --title Two --body \$'## Cause\nStale.'"
refused "$(body $'## What happens now\nIt breaks.'); $(body $'## Cause\nStale.')"
refused "gh issue create --title One --body \$'## Cause\nStale.'; foreman.sh ask alpha testissue conveyor/x.test.sh Slow 'It is slow.'"
passes "gh issue create --title One --body \$'## What to build\nA.\n## Design\nB.'; gh issue create --label bug --title Two --body \$'## Cause\nStale.'"
# Bug (#1730 review): a quoted `create` or a line continuation in the second filing hid it from the split, so the
# second issue's sections still counted for the first. Each form is read as Bash reads it.
refused "gh issue create --label bug --title One --body 'It breaks.'; gh issue 'create' --title Two --body \$'## Cause\nStale.'"
refused "gh issue create --label bug --title One --body 'It breaks.'; gh \\
 issue create --title Two --body \$'## Cause\nStale.'"
# Bug (#1730 review): a line continuation in a double quote (`"crea\<newline>te"`, which Bash reads as `create`) was
# made x with the quoted text, so the split missed the second issue and its Design or Cause counted for the first.
cmd="gh issue create --title One --body \$'## What to build\nA note.'; gh issue \"crea\\
te\" --title Two --body \$'## Design\nUse notes.json.'"
out=$(hook "$cmd")
jq -e '.hookSpecificOutput.permissionDecision == "deny" and (.hookSpecificOutput.permissionDecisionReason | test("## Design"))' <<<"$out" >/dev/null \
  || fail "the first issue's missing Design section was not refused, as the second's Design counted for it; command: $cmd; output: $out"
refused "gh issue create --label bug --title One --body 'It breaks.'; gh issue \"crea\\
te\" --title Two --body \$'## Cause\nStale.'"
# A `gh issue create` in a title, a quote or a here-document body starts no issue: the body's Cause after it counts.
passes "gh issue create --label bug --title 'x; gh issue create' --body \$'Run\ngh issue create\n## Cause\nStale.'"
# The body has no quote mark of its own, so only the here-document mask (heredocs 2) keeps its line from a split.
passes "$(body $'Run it:\ngh issue create\n## Cause\nStale.' '--label bug')"
}

# Bug (#1702): the body file path was read up to the next space or quote, so `--body-file x.md)` closing a `$( )` named the
# file `x.md)`, which does not exist: its Cause section was never seen and the hook refused a good body. `;`, `|` and `&`
# after the path were taken in the same way. A body with no Cause is still refused in each form, and a body file that
# cannot be read is refused with its path named, not with the missing-section text.
t_closer() {
case_ closer
printf '## What happens now\nIt breaks.\n## Cause\nThe cache is stale.\n' > "$T/good.md"
printf '## What happens now\nIt breaks.\n' > "$T/bad.md"
local c
for c in ')' ' && echo ok)' ';' '; echo ok' '|' ' | cat' '&' ' & echo ok' ' >/dev/null)' '>/dev/null)'; do
  passes "u=\$(gh issue create --title x --label bug --body-file $T/good.md$c"
  refused "u=\$(gh issue create --title x --label bug --body-file $T/bad.md$c"
done
# A closing backtick ends the path as `)` does: read as part of it, the file `good.md`` ` does not exist and a good body
# is refused.
passes "u=\`gh issue create --title x --label bug --body-file $T/good.md\` && echo \"\$u\""
refused "u=\`gh issue create --title x --label bug --body-file $T/bad.md\` && echo \"\$u\""
passes "u=\$(gh issue create --title x --body-file=$T/good.md) && echo \"\$u\""
refused "u=\$(gh issue create --title x --body-file=$T/bad.md) && echo \"\$u\""
# A quoted path ends at its closing quote: a `)` or `;` inside it is part of the name, not the end of the word.
cp "$T/good.md" "$T/a(1);b.md"; cp "$T/bad.md" "$T/c(1);d.md"
passes "u=\$(gh issue create --title x --label bug --body-file \"$T/a(1);b.md\") && echo \"\$u\""
refused "u=\$(gh issue create --title x --label bug --body-file '$T/c(1);d.md') && echo \"\$u\""
c="u=\$(gh issue create --title x --label bug --body-file $T/none.md) && echo \"\$u\""
out=$(hook "$c")
jq -e --arg p "$T/none.md" '.hookSpecificOutput.permissionDecision == "deny" and (.hookSpecificOutput.permissionDecisionReason | contains("cannot be read") and contains($p) and (contains("where the bad data") | not))' <<<"$out" >/dev/null \
  || fail "an unreadable body file was not refused with its path named; command: $c; output: $out"
}

# Bug (#1861): a `testissue` body given as `"$(cat <file>)"` was not read, so a body file with a Cause section was
# refused as having none. Its file is now read as a body file, in the `$(< file)` form and after `--body` too.
t_catbody() {
case_ catbody
printf '## Cause\nThe cache is stale.\nBenefit: the live case.\n' > "$T/good.md"
printf '## What happens now\nIt breaks.\nBenefit: the live case.\n' > "$T/bad.md"
filed "foreman.sh ask alpha testissue conveyor/x.test.sh 'Slow' \"\$(cat $T/good.md)\""
filed "foreman.sh ask alpha testissue conveyor/x.test.sh 'Slow' \"\$(< '$T/good.md')\""
filed "gh issue create --title x --label bug --body \"\$(cat $T/good.md)\""
refused "foreman.sh ask alpha testissue conveyor/x.test.sh 'Slow' \"\$(cat $T/bad.md)\""
refused "gh issue create --title x --body \"\$(cat $T/bad.md)\""
# Bug: a body option outside the filing command's own body stood in for it: a second `--body`, one in a later command
# (a bad body passed, a good one was refused), in a `printf` of the quoted words `gh issue create` (E1), in a title's `$(...)` (E2).
refused "foreman.sh ask alpha testissue conveyor/x.test.sh 'Slow' \"\$(cat $T/bad.md)\"; printf '%s\n' --body \"\$(cat $T/good.md)\""
refused "gh issue create --title x --label bug --body \"\$(cat $T/good.md)\" --body \"\$(cat $T/bad.md)\""
refused "foreman.sh ask alpha testissue conveyor/x.test.sh 'Slow' \"\$(cat $T/bad.md)\"; printf '%s\n' --body-file \"$T/good.md\""
refused "gh issue create --title x --label bug --body 'It breaks.'; printf '%s\n' --body-file $T/good.md"
# Bug caught: with the subcommand in a variable no command matched, so the whole text was read and a later command's
# `--body-file` stood in for the body.
refused "sub=create; gh issue \"\$sub\" --title x --label bug --body 'It breaks.'; printf '%s\n' --body-file \"$T/good.md\""
# Bug caught: a `gh issue "$sub"` was taken only when no `issue create` or `api` command came, so a later filing's
# `--body-file` or `body=@` stood in for its body; and a `gh issue view` before it was taken in its place, so its own
# good body was not read.
refused "sub=create; gh issue \"\$sub\" --title x --label bug --body 'It breaks.'; gh issue create --title y --label bug --body-file \"$T/good.md\""
refused "sub=create; gh issue \"\$sub\" --title x --label bug --body 'It breaks.'; gh api repos/example/alpha/issues -F body=@$T/good.md"
filed "gh issue view 7; sub=create; gh issue \"\$sub\" --title x --label bug --body-file \"$T/good.md\""
# Bug caught: the `$repo` of a `--repo "$repo"` was taken for the subcommand, so the read before the filing was taken
# in its place and the filing's good body was not read. An option's value or `--name=value` before `"$sub"` still files.
filed "repo=example/alpha; gh issue --repo \"\$repo\" view 7; sub=create; gh issue \"\$sub\" --title x --label bug --body-file \"$T/good.md\""
refused "gh issue -R \"\$repo\" \"\$sub\" --title x --label bug --body 'It breaks.'; gh issue create --title y --label bug --body-file \"$T/good.md\""
refused "gh issue --repo=example/alpha \"\$sub\" --title x --label bug --body 'It breaks.'; gh issue create --title y --label bug --body-file \"$T/good.md\""
# Bug caught (E1): an option with its value attached (`--repo="$repo"`, `-Rexample/alpha`) was read as taking the next
# word, so `view` was its value and `"$n"` the subcommand, and a `-R<repo>` before `"$sub"` hid that filing.
filed "repo=example/alpha n=7; gh issue --repo=\"\$repo\" view \"\$n\"; sub=create; gh issue \"\$sub\" --title x --label bug --body-file \"$T/good.md\""
refused "gh issue -Rexample/alpha \"\$sub\" --title x --label bug --body 'It breaks.'; gh issue create --title y --label bug --body-file \"$T/good.md\""
# Bug caught: the splitter cut no part at a `gh issue "$sub"`, so a good first filing hid a later one with no Cause.
refused "sub=create; gh issue \"\$sub\" --title x --label bug --body-file \"$T/good.md\"; gh issue create --title y --label bug --body-file \"$T/bad.md\""
# Bug caught: a backquoted subcommand and a `$noun` in the place of `issue` started no part either.
refused "gh issue create --title x --label bug --body-file \"$T/good.md\"; gh issue \`echo create\` --title y --label bug --body-file \"$T/bad.md\""
refused "gh issue create --title x --label bug --body-file \"$T/good.md\"; noun=issue sub=create; gh \"\$noun\" \"\$sub\" --title y --label bug --body-file \"$T/bad.md\""
# Bug caught (E1): a `$(...)` or backquote word with a blank in it was cut at the blank, so it started no part and the
# good first filing hid the second.
refused "gh issue create --title x --label bug --body-file \"$T/good.md\"; gh \"\$(printf %s issue)\" create --title y --label bug --body-file \"$T/bad.md\""
refused "gh issue create --title x --label bug --body-file \"$T/good.md\"; gh \"\`printf %s issue\`\" create --title y --label bug --body-file \"$T/bad.md\""
# With two good bodies the split pair still files: the wider word makes no part refuse a good body.
filed "gh issue create --title x --label bug --body-file \"$T/good.md\"; gh \"\$(printf %s issue)\" create --title y --label bug --body-file \"$T/good.md\""
# Bug caught: `--repo` was read as a flag with no value, so `$repo` was taken for a subcommand and the list was refused.
passes "gh issue create --title x --label bug --body-file \"$T/good.md\"; repo=example/alpha; gh issue --repo \"\$repo\" list --label bug"
filed "foreman.sh ask alpha testissue conveyor/x.test.sh 'Slow' \"\$(cat $T/good.md)\"; printf '%s\n' --body \"\$(cat $T/bad.md)\""
refused "printf 'It breaks.' | gh issue create --title x --label bug --body-file -; wc -l < $T/good.md"
refused "printf '%s\n' 'gh issue create' --body-file \"$T/good.md\"; gh issue create --title x --label bug --body 'It breaks.'"
refused "gh issue create --title \"\$(printf '%s ' --body-file \"$T/good.md\")\" --label bug --body 'It breaks.'"
# Bug: a backquote in a title ended the filing command, so the `--body-file` after it was not read and a good body was
# refused; the backquote part is nested as a `$(...)` is, so a `--body-file` inside it is no body of the issue.
filed "gh issue create --title \"\`printf x\`\" --label bug --body-file \"$T/good.md\""
refused "gh issue create --title \"\`printf '%s ' --body-file $T/good.md\`\" --label bug --body 'It breaks.'"
refused "printf 'It breaks.' | gh issue create --title \$(head -c 3 < $T/good.md) --label bug --body-file -"
# A `--body "$(cat <file>)"` in a title's `$(...)` is no body of the issue (E2): its file neither supplies nor lacks one.
refused "gh issue create --title \$(printf %s --body \"\$(cat $T/good.md)\" | wc -c) --label bug --body 'It breaks.'"
filed "gh issue create --title \$(printf %s --body \"\$(cat $T/bad.md)\" | wc -c) --label bug --body \"\$(cat $T/good.md)\""
local c="foreman.sh ask alpha testissue conveyor/x.test.sh 'Slow' \"\$(cat $T/none.md)\""
out=$(hook "$c")
jq -e --arg p "$T/none.md" '.hookSpecificOutput.permissionDecisionReason | contains("cannot be read") and contains($p)' <<<"$out" >/dev/null \
  || fail "a \$(cat <file>) body that cannot be read was not refused with its path named; command: $c; output: $out"
}

# Bug: a card that changed only no_cause did not run this file. The Foreman folder is outside the engine's area map and
# no test is named after foreman.sh, so only its test links chose this file, one of six, and a card's Test step runs
# five (CARDLINKED): the cap left it out. The case stages a change to no_cause in a copy of the files of this checkout
# that the list reads (below) and asks the engine for the card's list as its Test step does (testsel narrow, then testcap with CARDLINKED; neither runs a
# test): the list comes from the links, the name lookup and the cap together, which the link text alone does not show.
# It then asks the project's selector (.conveyor/test-changed.sh) for its list of the same change.
t_linked() {
CASE=linked
local root W=$B/linked R=$B/linked/r f=conveyor/foreman/filing-cause.sh p t
root=$(cd "$SRC/../.." && pwd -P)
grep -q '^no_cause()' "$root/$f" || fail "$f no longer defines no_cause(): name the file that does here"
# The copy holds only the files the engine and the project's selector read for this change, not the whole checkout: a
# test run traces what each test file reads (.conveyor/test-changed.sh inputsof), and a whole copy named every file of
# the checkout an input, so a change to any file ran this one. A file the engine comes to read is added here; the
# error the list then gives names it. The test files of the name lookup are only listed, never read: each is an empty
# file of its name, so the copy reads none of them.
for p in conveyor/conveyor.sh conveyor/commands/{run,state-dir}.sh conveyor/lib/{control-defaults.json,code.awk} .conveyor/funcs.awk \
  conveyor/lib/{agy,archive,areas,attempts,benefit,bugproof,card,cardland,cardlanes,cardlist,claim,claudelast,contract}.sh \
  conveyor/lib/{control,donewhen,dwwhy,failat,fileeach,flaky,followups,fufile,fullcache,fulltest,ghlimit,gitkeep,grow}.sh \
  conveyor/lib/{heals,healsharmbatch,healslist,healspos,install,issueform,issues,lane,limitcut,lint,loadfactor,machine}.sh \
  conveyor/lib/{mainred,modelpick,needsask,pack,packread,partwait,paths,pick,portable,prompts,push,pushrun,records}.sh \
  conveyor/lib/{redfix,relfix,repeats,review,run,serena,session,slices,slots,speedproof,standing,survey,testaction}.sh \
  conveyor/lib/{testcache,testfiles,testgit,testlines,testlist,testmap,testrules,testrun,testtmpfs,trust,views}.sh \
  conveyor/jq/{agyread,codexread,linkslive,metrics,opencoderead,ranlines,sessionread,tryfold}.jq \
  conveyor/schema/pack.schema.json conveyor/unit/unit.sh package.json \
  conveyor/foreman/filing-{cause,cause-case,cause-rest,donewhen,escape,exceptions}.sh \
  .conveyor/{engine-areas.json,project.json,test-links.json} \
  .conveyor/{lint-shell,no-browser-tests,no-records-split,test-changed,test-full,test-lint}.sh; do
  mkdir -p "$R/${p%/*}" && cp -p "$root/$p" "$R/$p" || fail "$p was not copied from the checkout"
done
for t in "$root"/conveyor/foreman/filing-cause*.test.sh; do : > "$R/${t#"$root/"}" || fail "${t#"$root/"} was not made in the copy"; done
mkdir -p "$W/home"
git -C "$R" init -q && git -C "$R" add -A && git -C "$R" -c user.name=t -c user.email=t@example.com commit -qm base \
  || fail "the copy was not committed"
sed 's/^no_cause() {/no_cause() { :;/' "$R/$f" > "$W/f.tmp" && mv "$W/f.tmp" "$R/$f" && git -C "$R" add -A || fail "no_cause was not changed"
# The engine of the copy, on the copy as its main, with no host file, so its state folder is the copy's own.
( unset "${!CONVEYOR_TEST_@}" CAPMAX
  export HOME=$W/home XDG_CONFIG_HOME=$W/config CONVEYOR_MAIN=$R CONVEYOR_CARDS=$W/cards
  . "$R/conveyor/conveyor.sh" state-dir > /dev/null && eval "$(grep '^\. "\$HERE/lib/' "$R/conveyor/commands/run.sh")" || exit 1
  s=$(testsel "$R" narrow) || exit 1; mapfile -t a < <(tail -n +2 <<<"$s")
  CAPMAX=$CARDLINKED testcap "${a[@]}"; echo "$CAPLEFT"; printf '%s\n' "${CAPFILES[@]}" ) > "$W/list" 2> "$W/err" \
  || fail "the card's list of tests was not made for a change to no_cause in $f: $(tail -5 "$W/err")"
grep -qxF conveyor/foreman/filing-cause.test.sh <(tail -n +2 "$W/list") \
  || fail "a card that changes only no_cause in $f does not run conveyor/foreman/filing-cause.test.sh; its list: $(tr '\n' ' ' < "$W/list")"
# The copy has no test records, so the cap keeps the given order; a card's records put the files that failed last first
# (testcap), and any of them can push this file out. Only a list the cap leaves whole runs it whatever the records say.
[ "$(head -1 "$W/list")" = 0 ] \
  || fail "the cap leaves files out of the list of a card that changes only no_cause in $f, so its records can drop conveyor/foreman/filing-cause.test.sh; left out: $(head -1 "$W/list"), list: $(tail -n +2 "$W/list" | tr '\n' ' ')"
# The project's own selector picks the tests the Test step runs. It finds a test by name only when the test's name
# starts with the source's stem (`cause.sh` does not find `filing-cause.test.sh`, though the engine's lookup above does),
# so a rename or a dropped link can leave this file out there alone. Its listing (CONVEYOR_TEST_LIST) runs no test.
( unset "${!CONVEYOR_TEST_@}" CONVEYOR_SHELL_TEST_CASE BASH_ENV; cd "$R" && CONVEYOR_TEST_LIST=$W/plist bash .conveyor/test-changed.sh ) > "$W/pout" 2>&1 \
  || fail "the project's selector made no list for a change to no_cause in $f: $(tail -5 "$W/pout")"
grep -qxF conveyor/foreman/filing-cause.test.sh "$W/plist" \
  || fail "the project's selector (.conveyor/test-changed.sh) does not select conveyor/foreman/filing-cause.test.sh for a change to no_cause in $f; its list: $(tr '\n' ' ' < "$W/plist")"
}

# uncommented, called directly in C.UTF-8 on a comment with a multibyte character: one comment on its own, two `é` in
# one, and text after its line. Bug caught: uncommented masks a comment with one space a character, not a byte, if its
# awk (gawk) reads C.UTF-8, so `# Café` gives six spaces for its seven bytes and each later offset in the command is one
# short; the multibyte title in t_quote is copied unchanged, so only a comment shows it. mawk counts bytes in any locale,
# so the byte count alone passes there with no override: the `awk` on PATH here notes the LC_ALL it is run in (C, as
# uncommented sets it, in place of the caller's C.UTF-8) and runs gawk when it is installed, else the awk found first.
t_mbcomment() {
CASE=mbcomment
. "$SRC/filing-cause.sh" || fail "filing-cause.sh was not sourced"
local mb cmd n rest got want real s=$B/mbcomment
real=$(command -v gawk || command -v awk) || fail "no awk was found"
mkdir -p "$s" && printf '#!/usr/bin/env bash\nprintf "%%s\\n" "${LC_ALL-}" >> %q\nexec %q "$@"\n' "$s/locale" "$real" > "$s/awk" \
  && chmod +x "$s/awk" || fail "the awk shim was not made"
for mb in '# Café|7|' $'# Café é\nx|10|\nx'; do
  IFS='|' read -r -d '' cmd n rest <<<"$mb"; rest=${rest%$'\n'}
  : > "$s/locale"
  got=$(PATH=$s:$PATH LC_ALL=C.UTF-8 uncommented "$cmd"); want=$(printf "%${n}s%s" '' "$rest")
  [ "$got" = "$want" ] || fail "uncommented in C.UTF-8 did not keep the byte length; command: $cmd; got: '$got'; want: '$want'"
  [ "$(sort -u "$s/locale")" = C ] || fail "uncommented, called in C.UTF-8, ran awk in LC_ALL '$(sort -u "$s/locale" | tr '\n' ' ')', not C only; command: $cmd"
done
}
# Bug caught: the empty checkout this file and foreman-session.test.sh make once (tpl_init), before any case sets its
# scratch HOME, read the build user's git config: its init.defaultBranch named the branch, its init.templateDir filled
# .git. Planted as ~/.gitconfig and $XDG_CONFIG_HOME/git/config, and as the GIT_CONFIG_GLOBAL the test step sets.
t_tplhome() {
CASE=tplhome; local h=$B/tplhome how
mkdir -p "$h/xdg/git" "$h/tpl" && : > "$h/tpl/host-marker" && git config -f "$h/.gitconfig" init.defaultBranch host-home \
  && git config -f "$h/xdg/git/config" init.templateDir "$h/tpl" && git config -f "$h/global.gitconfig" init.defaultBranch host-global \
  && git config -f "$h/global.gitconfig" init.templateDir "$h/tpl" || fail "the planted git config was not made"
for how in home global; do
  if [ "$how" = home ]; then (unset GIT_CONFIG_GLOBAL; HOME=$h XDG_CONFIG_HOME=$h/xdg tpl_init "$h/$how")
  else GIT_CONFIG_GLOBAL=$h/global.gitconfig tpl_init "$h/$how"; fi || fail "tpl_init failed under the planted $how config"
  [ ! -e "$h/$how/.git/host-marker" ] && ! grep -q host- "$h/$how/.git/HEAD" \
    || fail "tpl_init read the planted $how config (init.defaultBranch host-$how, init.templateDir $h/tpl): HEAD $(cat "$h/$how/.git/HEAD"), marker $(ls "$h/$how/.git/host-marker" 2>&1)"
done
}

cases=(what heading list quote fence bug new benefit apifield design two closer catbody linked mbcomment tplhome)
SEL=${CONVEYOR_SHELL_TEST_CASE:-${cases[*]}}; SEL=${SEL//,/ }
for c in $SEL; do case " ${cases[*]} " in *" $c "*) ;; *) echo "unknown case $c" >&2; exit 2 ;; esac; done
read -ra cases <<<"$SEL"
for c in "${cases[@]}"; do (t_"$c" && : > "$B/$c.passed") > "$B/$c.out" 2>&1 & done
wait
. "$SRC/tests/casesreport-helper.sh"
casesreport "$B" '' "${cases[@]}" || exit 1
echo "ok [filing-cause]"

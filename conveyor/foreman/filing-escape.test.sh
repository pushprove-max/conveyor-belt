#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# The Foreman's filing hook (foreman.sh filing, filing-escape.sh breaks) reads a `$'...'` body as Bash makes it: a `\t`,
# and a `\x`, octal or `\u` code of a tab, is a tab, so a list item's fence opened after it hides the lines in its block.
# Bug caught: breaks decoded only `\n`, so `$'-\t~~~\n    Benefit: x\n    ~~~'` passed the benefit check, though the
# `Benefit:` line GitHub shows is in a code block.
set -uo pipefail
SRC=$(cd "$(dirname "$0")" && pwd -P)
B=$(mktemp -d) || exit 1
trap 'rm -rf "$B"' EXIT
cd "$B" || exit 1
unset CONVEYOR_FOREMAN CONVEYOR_FOREMAN_DIR CONVEYOR_FOREMAN_ASK CONVEYOR_LANE CONVEYOR_MAIN CONVEYOR_MACHINE_ID CLAUDE_PROJECT_DIR
fail() { echo "FAIL [$CASE]: $*" >&2; exit 1; }
# case_ <name>: a project alpha and a host file naming it; record asks answer that new issues start in the queue.
case_() {
  T=$B/$1 M=$B/$1/alpha CASE=$1
  export XDG_CONFIG_HOME=$T/config HOME=$T/home CONVEYOR_FOREMAN_DIR=$T/fd CONVEYOR_MAIN=$M
  export CONVEYOR_FOREMAN_ASK="case \$CONVEYOR_CMD in control) echo '{\"start\":\"queue\"}' ;; esac"
  mkdir -p "$XDG_CONFIG_HOME/conveyor" "$HOME" "$T/fd" && git init -q "$M" \
    && jq -n --arg m "$M" '{records: [{repo: "alpha", main: $m}]}' > "$XDG_CONFIG_HOME/conveyor/host.json" || fail "the fixture was not made"
}
# hook <command>: foreman.sh filing's output for the command as the Foreman's PreToolUse hook sees it.
hook() { (cd "$M" && jq -cn --arg c "$1" '{session_id: "s1", tool_use_id: "x", hook_event_name: "PreToolUse", tool_input: {command: $c}}' | CONVEYOR_FOREMAN=1 bash "$SRC/foreman.sh" filing 2>&1); }
# nobenefit <command>: the hook refuses it, saying a benefit line is missing.
nobenefit() {
  out=$(hook "$1")
  jq -e '.hookSpecificOutput.permissionDecision == "deny" and (.hookSpecificOutput.permissionDecisionReason | test("needs a line \"Benefit: "))' <<<"$out" >/dev/null \
    || fail "a Benefit: line in a fence or outside the body was counted; command: $1; output: $out"
}
# hasbenefit <command>: the hook raises no benefit refusal (another check, such as Done when, may still speak).
hasbenefit() {
  out=$(hook "$1")
  ! jq -e '.hookSpecificOutput.permissionDecisionReason // "" | test("needs a line \"Benefit: ")' <<<"$out" >/dev/null \
    || fail "a Benefit: line outside the fence was not counted; command: $1; output: $out"
}

# A written tab in an ANSI-C body opens the list item's fence; the Benefit: line in its block is not counted.
t_tabfence() {
  local e
  case_ tabfence
  # Bug caught: `\411` (bash keeps an octal code's low 8 bits) and `\cI`, `\ci`, `\c)` (control codes) stayed as written.
  for e in '\t' '\x09' '\x9' '\011' '\u0009' '\411' '\cI' '\ci' '\c)'; do
    nobenefit "gh issue create --title Example --body \$'-${e}~~~\n    Benefit: example\n    ~~~'"
  done
  # Two items: the second's fence opens after its tab too.
  nobenefit "gh issue create --title Example --body \$'- a\n-\t~~~\n    Benefit: example\n    ~~~'"
  # A Benefit: line after the block still counts.
  hasbenefit "gh issue create --title Example --body \$'-\t~~~\n    x\n    ~~~\nBenefit: example'"
}

# A body word of quotes put side by side is read as Bash joins them: the marker and the tab make one list item.
# Bug caught: the reader looked for the marker only right after a quote, so the fence after `'-'$'\t` was missed.
t_joinedfence() {
  case_ joinedfence
  nobenefit "gh issue create --title Example --body '-'\$'\t~~~\n    Benefit: example\n    ~~~\n\n## Done when\n- Check the example'"
  nobenefit "gh issue create --title Example --body \"-\"\$'\t~~~\n    Benefit: example\n    ~~~'"
  # Two bodies: gh files the last, read as its own joined word.
  nobenefit "gh issue create --title Example --body 'a' --body '-'\$'\t~~~\n    Benefit: example\n    ~~~'"
  # Bug caught: every body was read, so an earlier body gh never files supplied the line.
  nobenefit "gh issue create --title Example --body 'Benefit: example' --body \$'Details\n\n## Done when\n- Check the example'"
  hasbenefit "gh issue create --title Example --body 'Details' --body 'Bene'\$'fit: example'"
  hasbenefit "gh issue create --title Example --body 'Bene''fit: '\"example\""
  # Bug caught: the joined body word was read with the `body=` and quote line starts of a `gh api` field's command text,
  # so `body=` or a quote inside its Markdown started a line, though the filed line starts with `See`.
  nobenefit "gh issue create --title Example --body 'See body=Bene''fit: example'\$'\n\n## Done when\n- Check the example'"
  nobenefit "gh issue create --title Example --body 'See \"Bene''fit: example\"'\$'\n\n## Done when\n- Check the example'"
}

# Only the body word is body text: a line of the title, or of a word after the body, is not.
# Bug caught: the text before the first body was read with it, so a title's `\x0a` or `\n` line supplied `Benefit:`.
t_titleline() {
  case_ titleline
  nobenefit "gh issue create --title \$'Example\x0aBenefit: example' --body \$'Details\n\n## Done when\n- Check the example'"
  nobenefit "gh issue create --title \$'Example\nBenefit: example' --body 'Details'"
  nobenefit "gh issue create --body 'Details' --title \$'Example\nBenefit: example'"
  nobenefit "gh issue create --title Example --body-file - <<<'Details' --label \$'x\nBenefit: example'"
  hasbenefit "gh issue create --title \$'Example\nx' --body \$'Details\nBenefit: example'"
  # Bug caught: a `-b` value attached to the option (`-b$'...'`) was no body, so the whole command was read and the
  # title's line, or an earlier `--body` gh never files, supplied `Benefit:`.
  nobenefit "gh issue create --title \$'Example\x0aBenefit: example' -b\$'Details\n\n## Done when\n- Check the example'"
  nobenefit "gh issue create --title Example --body 'Benefit: example' -b\$'Details\n\n## Done when\n- Check the example'"
  hasbenefit "gh issue create --title Example --body 'Details' -b'Benefit: example'"
  # Bug caught: a `-b` value that opens with bare text (`-bDetails$'...'`) was no body, so an earlier `--body` supplied
  # `Benefit:`; a title that starts with `-b` (`--title -b$'...'`) was taken for the last body.
  nobenefit "gh issue create --title Example --body 'Benefit: example' -bDetails\$'\n\n## Done when\n- Check the example'"
  nobenefit "gh issue create --body \$'Details\n\n## Done when\n- Check the example' --title -b\$'Benefit: example\n\n## Done when\n- Check the example'"
  hasbenefit "gh issue create --body 'Benefit: example' --title -bDetails"
}

# breaks makes only a tab, a line break or a space of a code in `$'...'`; other quotes and codes stay as written.
t_breaks() {
  local o
  CASE=breaks
  . "$SRC/filing-escape.sh"
  o=$(breaks "\$'a\\tb\\x41c\\u0020d\\U0000000ae\\012f\\\\tg'")
  [ "$o" = $'$\'a\tb\\x41c d\ne\nf\\\\tg\'' ] || fail "breaks read a \$'...' quote's codes wrongly; input: \$'a\\tb\\x41c\\u0020d\\U0000000ae\\012f\\\\tg'; got: $o"
  o=$(breaks "'a\\tb' \"c\\x09d\" e\\tf")
  [ "$o" = "'a\\tb' \"c\\x09d\" e\\tf" ] || fail "breaks made a tab outside a \$'...' quote; input: 'a\\tb' \"c\\x09d\" e\\tf; got: $o"
  # Control and wide octal codes of a line break or a space are made; `\cA`, a tab-less control code, stays as written.
  local q
  for q in '\cJ' '\cj' '\c*' '\412'; do
    o=$(breaks "\$'a${q}b'")
    [ "$o" = $'$\'a\nb\'' ] || fail "breaks did not make a line break; input: \$'a${q}b'; got: $o"
  done
  o=$(breaks "\$'a\\440b'"); [ "$o" = "\$'a b'" ] || fail "breaks did not make a space; input: \$'a\\440b'; got: $o"
  o=$(breaks "\$'a\\cAb'"); [ "$o" = "\$'a\\cAb'" ] || fail "breaks changed a control code; input: \$'a\\cAb'; got: $o"
  o=$(breaks "\$'a\\c"); [ "$o" = "\$'a\\c" ] || fail "breaks changed a closing \\c; input: \$'a\\c; got: $o"
  o=$(breaks "") && [ -z "$o" ] || fail "breaks of an empty command gave text; got: $o"
}

cases=(tabfence joinedfence titleline breaks)
SEL=${CONVEYOR_SHELL_TEST_CASE:-${cases[*]}}; SEL=${SEL//,/ }
for c in $SEL; do case " ${cases[*]} " in *" $c "*) ;; *) echo "unknown case $c" >&2; exit 2 ;; esac; done
read -ra cases <<<"$SEL"
for c in "${cases[@]}"; do (t_"$c" && : > "$B/$c.passed") > "$B/$c.out" 2>&1 & done
wait
. "$SRC/tests/casesreport-helper.sh"
casesreport "$B" '' "${cases[@]}" || exit 1
echo "ok [filing-escape]"

#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# The Foreman's filing hook (foreman.sh filing, filing-cause.sh filing_part) reads an issue's sections only in the
# command that files it: a later command's inline text or here-document on the same command line is no text of the issue,
# and nor is an earlier command's that does not pipe into it.
# Bug caught: `gh issue create --body 'It breaks.'; printf '%s\n' $'## Cause\n...'` passed, as the heading scan read
# from the body quote to the end of the command line, and a here-document of a later `cat` was read as the issue's body.
set -uo pipefail
SRC=$(cd "$(dirname "$0")" && pwd -P)
B=$(mktemp -d) || exit 1
trap 'rm -rf "$B"' EXIT
cd "$B" || exit 1
unset CONVEYOR_FOREMAN CONVEYOR_FOREMAN_DIR CONVEYOR_FOREMAN_ASK CONVEYOR_LANE CONVEYOR_MAIN CONVEYOR_MACHINE_ID CLAUDE_PROJECT_DIR
# case_ <name>: a project alpha and a host file naming it.
case_() {
  T=$B/$1 M=$B/$1/alpha CASE=$1
  export XDG_CONFIG_HOME=$T/config HOME=$T/home CONVEYOR_FOREMAN_DIR=$T/fd CONVEYOR_MAIN=$M
  export CONVEYOR_FOREMAN_ASK="echo \"\$CONVEYOR_REPO \$CONVEYOR_CMD\" >> $T/calls; case \$CONVEYOR_CMD in control) echo '{\"start\":\"queue\"}' ;; esac"
  mkdir -p "$XDG_CONFIG_HOME/conveyor" "$HOME" "$T/fd" && git init -q "$M" \
    && jq -n --arg m "$M" '{records: [{repo: "alpha", main: $m}]}' > "$XDG_CONFIG_HOME/conveyor/host.json" || fail "the fixture was not made"
}
fail() { echo "FAIL [$CASE]: $*" >&2; exit 1; }
# hook <command>: foreman.sh filing's output for the command as the Foreman's PreToolUse hook sees it.
hook() { (cd "$M" && jq -cn --arg c "$1" '{session_id: "s1", tool_use_id: "x", hook_event_name: "PreToolUse", tool_input: {command: $c}}' | CONVEYOR_FOREMAN=1 bash "$SRC/foreman.sh" filing 2>&1); }
# refused <command>: the hook refuses it for its missing Cause section.
refused() {
  out=$(hook "$1")
  jq -e '.hookSpecificOutput.permissionDecision == "deny" and (.hookSpecificOutput.permissionDecisionReason | test("## Cause"))' <<<"$out" >/dev/null \
    || fail "a fix issue whose Cause section is only in another command was not refused; command: $1; output: $out"
}
# stdinref <command> <words>: the hook refuses it with the text for a stdin body it cannot read (unread_refusal), which
# names the words (its stdin redirections), not a missing section.
stdinref() {
  out=$(hook "$1")
  jq -e --arg w "gives stdin with $2. " '.hookSpecificOutput.permissionDecision == "deny" and (.hookSpecificOutput.permissionDecisionReason | contains($w) and contains("its \"## Cause\" section could not be checked"))' <<<"$out" >/dev/null \
    || fail "a stdin body that cannot be read was not refused with its redirections ($2) named; command: $1; output: $out"
}
# lastonly: 0 when $out is only the Done-when refusal (no_donewhen), the last check, after the ones these cases check
# (filing-donewhen.test.sh checks that one).
lastonly() { jq -e '.hookSpecificOutput.permissionDecisionReason | startswith("Not run: each issue you file needs one \"## Done when\" section")' <<<"$out" >/dev/null; }
# filed <command>: the hook lets it through with no word, or with lastonly.
filed() { out=$(hook "$1"); [ -z "$out" ] || lastonly || fail "an issue with its own Cause section and benefit line was refused; command: $1; output: $out"; }
# passes <command>: the hook lets it through with no word: its Cause, benefit line and Done-when section are all read.
passes() { out=$(hook "$1"); [ -z "$out" ] || fail "an issue with its own Cause, benefit line and Done-when section was refused; command: $1; output: $out"; }
# untargeted: 0 when $out denies the command only as the project it files in cannot be read (filing_targets), the
# check after every body check, with one record in the host file too: that record is not always where it files.
untargeted() { jq -e '.hookSpecificOutput.permissionDecision == "deny" and (.hookSpecificOutput.permissionDecisionReason | startswith("Not run: the project this command files an issue in could not be read ("))' <<<"$out" >/dev/null; }

# The issue's own proof: the Cause text is given to a later `printf`.
t_inline() {
case_ inline
refused "gh issue create --title x --label bug --body 'It breaks.'; printf '%s\n' \$'## Cause\nThe cache is stale.\nBenefit: The form works.'"
}
# Bug caught (E1): with its subcommand made by an expansion, no `issue create` matched, so the whole line was read as the
# filing command and the later `printf`'s Cause passed. The same command with its own Cause still passes.
# Bug caught (E1): with a later `gh issue create` on the line, filing_parts started a part only at that one, so the first
# issue was read in one part with the `printf` and the second issue, and the `printf` gave it its Cause. The second
# issue has its own Cause, so only the first issue can be the one refused. filing_cmd's pick of the first filing
# command in a part also hides that cut, so filing_parts is checked alone too: two parts, the second at the later issue.
t_subvar() {
case_ subvar
refused "sub=create; gh issue \"\$sub\" --title x --label bug --body 'It breaks.'; printf '%s\n' \$'## Cause\nThe cache is stale.\nBenefit: The form works.'"
local two="gh issue create --title second --label bug --body \$'## Cause\nThe file is old.\nBenefit: The second form works.'"
local one="sub=create; gh issue \"\$sub\" --title x --label bug --body 'It breaks.'; printf '%s\n' \$'## Cause\nThe cache is stale.\nBenefit: The form works.'; "
refused "$one$two"
local parts=()
mapfile -d '' parts < <(source "$SRC/filing-cause.sh" && filing_parts "$one$two")
[ "${#parts[@]}" -eq 2 ] && [ "${parts[0]}" = "$one" ] && [ "${parts[1]}" = "$two" ] \
  || fail "filing_parts did not cut the command into one part per issue; command: $one$two; parts: $(printf '[%s] ' "${parts[@]}")"
filed "sub=create; gh issue \"\$sub\" --title x --label bug --body \$'## Cause\nThe cache is stale.\nBenefit: The form works.'; printf '%s\n' done"
# Bug caught: with `issue` also from a variable (`gh "$noun" "$sub"`), filing_cmd matched no filing command and read the
# whole line, so the later `printf` gave a body with valid Benefit and Done when sections its Cause. Alone and as the
# first of two filings; the same command with its own Cause still passes.
local dw=$'\nBenefit: The form works.\n## Done when\n- The form works.' c
local nv="noun=issue sub=create; gh \"\$noun\" \"\$sub\" --title x --label bug --body \$'It breaks.$dw'; printf '%s\n' \$'## Cause\nThe cache is stale.'"
refused "$nv"
refused "$nv; gh issue create --title second --label bug --body \$'## Cause\nThe file is old.$dw'"
c="noun=issue sub=create; gh \"\$noun\" \"\$sub\" --title x --label bug --body \$'## Cause\nThe cache is stale.$dw'; printf '%s\n' done"
out=$(hook "$c"); untargeted || fail "an issue with its own Cause section and benefit line was refused by a body check; command: $c; output: $out"
# Bug caught: as an `if` condition with a backquoted subcommand, no scan matched the gh call (`if` is no command start,
# and the later-word scan left out the backquoted subcommand), so the whole line was read as the filing command and a
# body option of the `printf` in the `then` branch (`--body`, `--body-file`) gave the Cause. The finding's own input
# (a bare `printf` word) first; then with `issue` from a variable and written; the same filing with its own Cause passes.
refused "noun=issue; if gh \"\$noun\" \`echo create\` --title x --label bug --body \$'It breaks.$dw'; then printf '%s\n' \$'## Cause\nThe cache is stale.'; fi"
refused "noun=issue; if gh \"\$noun\" \`echo create\` --title x --label bug --body \$'It breaks.$dw'; then printf '%s\n' --body \$'## Cause\nThe cache is stale.'; fi"
printf '## Cause\nThe cache is stale.\n' > "$M/good.md"
refused "if gh issue \`echo create\` --title x --label bug --body \$'It breaks.$dw'; then printf '%s\n' --body-file good.md; fi"
c="if gh issue \`echo create\` --title x --label bug --body \$'## Cause\nThe cache is stale.$dw'; then printf '%s\n' done; fi"
out=$(hook "$c"); untargeted || fail "an issue with its own Cause section and benefit line was refused by a body check; command: $c; output: $out"
}
# A later command's here-document (on the next line, or on the filing command's line after a `;`) is no body.
t_heredoc() {
case_ heredoc
refused "gh issue create --title x --label bug --body 'It breaks.'"$'\ncat <<EOF\n## Cause\nThe cache is stale.\nBenefit: The form works.\nEOF'
refused "gh issue create --title x --label bug --body-file - <<EOF; cat <<B"$'\nIt breaks.\nBenefit: The form works.\nEOF\n## Cause\nThe cache is stale.\nB'
}
# Bug caught: with a `;` after the here-document opener in `--body "$(cat <<'EOF'; ...)"`, the opener was not seen, so
# the body's real `## Cause` heading was read as a shell comment and the issue was refused. Each quote form of the
# word, and a body with no Cause in the same form, which must still be read and refused.
t_semi() {
case_ semi
local w
for w in "'EOF';" '"EOF";' 'EOF ;' "'EOF'; true;"; do
  filed "gh issue create --title 'Fix it' --label bug --body \"\$(cat <<$w"$'\n## What happens now\nIt breaks.\n## Cause\nThe file is never trimmed.\nBenefit: The form works.\nEOF\n)"'
done
refused "gh issue create --title 'Fix it' --label bug --body \"\$(cat <<'EOF';"$'\n## What happens now\nIt breaks.\nBenefit: The form works.\nEOF\n)"'
}
# The filing command's own body is still read: its here-document with a later command on its line, an inline body with
# a later here-document (which made the whole line read as written, so its `\n` broke no line), and a filing command
# after multibyte text (its place is counted in bytes).
t_own() {
case_ own
filed "gh issue create --title x --label bug --body-file - <<EOF; echo done"$'\n## Cause\nThe cache is stale.\nBenefit: The form works.\nEOF'
filed "gh issue create --title x --label bug --body \$'## Cause\nThe cache is stale.\nBenefit: The form works.'; cat <<EOF"$'\nhi\nEOF'
local u c
u=$(locale -a 2>/dev/null | grep -im1 'utf-\{0,1\}8$') || u=${LC_ALL:-${LANG:-C}}
c="echo $(printf 'é%.0s' {1..40}); gh issue create --title x --label bug --body \$'## Cause\nThe cache is stale.\nBenefit: The form works.'"
out=$(LC_ALL=$u hook "$c"); [ -z "$out" ] || lastonly || fail "an issue after multibyte text was refused in $u; command: $c; output: $out"
}

C=$'## Cause\nThe cache is stale.\nBenefit: The form works.'
G='gh issue create --title x --label bug'
# Bug caught: an earlier command's here-document or here-string that does not pipe into the filing command was read
# as the issue's body: `cat <<EOF; gh issue create --body "It breaks."` with the Cause and Benefit lines in the `cat`
# body passed (filing_part read every here-document from the start of the command line). The issue's own proof (`;`),
# then each other end of a pipeline: `&&`, `||`, `&`, a line break, a here-string, and a pipe into another command.
t_earlier() {
case_ earlier
refused "cat <<EOF; $G --body \"It breaks.\""$'\n'"$C"$'\nEOF'
refused "cat <<EOF && $G --body \"It breaks.\""$'\n'"$C"$'\nEOF'
refused "cat <<EOF || $G --body \"It breaks.\""$'\n'"$C"$'\nEOF'
refused "cat <<EOF & $G --body \"It breaks.\""$'\n'"$C"$'\nEOF'
refused "cat <<EOF"$'\n'"$C"$'\nEOF\n'"$G --body \"It breaks.\""
refused "cat <<<\$'${C//$'\n'/\\n}'; $G --body-file -"
refused "cat <<EOF | wc -l; $G --body \"It breaks.\""$'\n'"$C"$'\nEOF'
# Bug caught: a piped command whose output a redirection sends away (`&>/dev/stderr`, `>x`, one in a `( )` part) or a
# command two steps back (`| wc -l |`) leaves the filing command's stdin without its here-document, yet it was read.
refused "cat <<EOF &>/dev/stderr | $G --body-file -"$'\n'"$C"$'\nEOF'
refused "cat <<EOF >/tmp/x | $G --body-file -"$'\n'"$C"$'\nEOF'
refused "(cat <<EOF >&2) | $G --body-file -"$'\n'"$C"$'\nEOF'
refused "cat <<EOF | wc -l | $G --body-file -"$'\n'"$C"$'\nEOF'
# Bug caught: a here-document piped in was read as the body, yet gh files the inline body (`--body "It breaks."`), or the
# piped command's output, not its input (`wc -l`, `cat x.md`, `\cat`); a here-string piped in the same way.
refused "cat <<EOF | $G --body \"It breaks.\""$'\n'"$C"$'\nEOF'
refused "wc -l <<EOF | $G --body-file -"$'\n'"$C"$'\nEOF'
refused "cat x.md <<EOF | $G --body-file -"$'\n'"$C"$'\nEOF'
refused "\\cat <<EOF | $G --body-file -"$'\n'"$C"$'\nEOF'
refused "cat <<<\$'${C//$'\n'/\\n}' | $G --body \"It breaks.\""
refused "wc -l <<<\$'${C//$'\n'/\\n}' | $G --body-file -"
# Bug caught: Bash gives stdin only the last here-document, so a later `<<BAD` (on `cat` or on the filing command)
# replaced the piped body that has the sections, yet the hook read that body.
refused "cat <<'GOOD' <<'BAD' | $G --body-file -"$'\n'"$C"$'\nGOOD\nIt breaks.\nBAD'
refused "cat <<'GOOD' | $G --body-file - <<'BAD'"$'\n'"$C"$'\nGOOD\nIt breaks.\nBAD'
# Bug caught: a here-document of the filing command itself was read as the body, yet gh files the inline body when it
# has no `--body-file -` (quoted and bare word), and Bash gives stdin only the last of two (`<<GOOD <<BAD`).
refused "$G --body \"It breaks.\" <<'EOF'"$'\n'"$C"$'\nEOF'
refused "$G --body \"It breaks.\" <<EOF"$'\n'"$C"$'\nEOF'
refused "$G --body-file - <<GOOD <<BAD"$'\n'"$C"$'\nGOOD\nIt breaks.\nBAD'
# Bug caught: Bash gives stdin only the last of two stdin redirections, yet the hook read an earlier one: the
# here-string of `<<<'...' <<BAD` (inline_bodies) and the file of `< good.md <<BAD`, `< good.md <<<'...'` and
# `< good.md < bad.md` (stdin_file reads the first `< file`). One stdin redirection is still read.
# Bug caught (the refusal): the Foreman was told to add a Cause section the body already has (`< good.md < good.md`),
# not which redirections the hook cannot tell apart. Bug caught (`2>&1`): the `&` of a redirection ended the filing
# command, so a `< bad.md` after it was not counted and `good.md` was read.
printf '%s\n' "$C" > "$M/good.md" && printf 'It breaks.\n' > "$M/bad.md" || fail "the body files were not made"
stdinref "$G --body-file - <<<'$C' <<BAD"$'\nIt breaks.\nBAD' "<<<'## Cause The cache is stale. Benefit..., <<BAD"
stdinref "$G --body-file - < good.md <<BAD"$'\nIt breaks.\nBAD' '< good.md, <<BAD'
stdinref "$G --body-file - < good.md <<<'It breaks.'" "< good.md, <<<'It breaks.'"
stdinref "$G --body-file - < good.md < bad.md" '< good.md, < bad.md'
stdinref "$G --body-file - < good.md < good.md" '< good.md, < good.md'
stdinref "$G --body-file - < good.md 2>&1 < bad.md" '< good.md, < bad.md'
stdinref "$G --body-file - < good.md &>/dev/null 0<&3" '< good.md, 0<&3'
# Bug caught (F1): a line continuation between `>` and `&` (`2>\`, a newline, `&1`) hid the redirection, so its `&`
# ended the filing command and `< bad.md` was not counted. Bug caught (F2): `0>&3` copies fd 3 to stdin, yet only `<`
# was counted. Bug caught (F3): the escaped blank of `--title Fix\ 3` was read as a word end, so `3< bad.md` was taken
# as fd 3, when Bash gives `< bad.md` to stdin.
stdinref "$G --body-file - < good.md 2>\\"$'\n''&1 < bad.md' '< good.md, < bad.md'
stdinref "$G --body-file - < good.md 3< bad.md 0>&3" '< good.md, 0>&3'
stdinref "gh issue create --label bug --body-file - < good.md --title Fix\\ 3< bad.md" '< good.md, < bad.md'
# Bug caught (F4): the body was read from the first `<` (stdin_file) and the first `<<<` (inline_bodies, dw_bodies),
# even after an fd number (`3< good.md`, `3<<<'...'`), when gh reads the one of stdin: `bad.md`, `It breaks.`.
refused "$G --body-file - 3< good.md < bad.md"
refused "$G --body-file - <<< 'It breaks.' 3<<<'$C'"
filed "$G --body-file - 3< bad.md < good.md"
filed "$G --body-file - 3<<< 'It breaks.' <<<'$C'"
# Bug caught (E1): a piped body was read when the filing command copies another fd to stdin (`0>&3`), as only a `<<`
# there was looked for; gh reads `bad.md`. A redirection of another fd (`3< bad.md 2>&1`) keeps the piped body.
refused "cat <<GOOD | $G --body-file - 3< bad.md 0>&3"$'\n'"$C"$'\nGOOD'
filed "cat <<GOOD | $G --body-file - 3< bad.md 2>&1"$'\n'"$C"$'\nGOOD'
filed "$G --body-file - < good.md 2>&1"
filed "$G --body-file - < good.md"
# A `3<<A` beside the here-string is no stdin, yet stdin_reds cannot tell what Bash gives stdin there, so the body is
# not read and the refusal names both.
stdinref "$G --body-file - <<<'$C' 3<<A"$'\nIt breaks.\nA' "<<<'## Cause The cache is stale. Benefit..., <<A"
# Bug caught: the fallback read a here-string gh never files (`--body "It breaks." <<EOF <<<'...'`: gh reads no stdin
# without `--body-file -`), and a stdin body that a later redirection replaces, as Bash gives stdin only the last
# (`<<<'...' <<BAD`, `< good.md <<BAD`, `< good.md < bad.md`). The last case: with two `< file` no file is read, so a
# piped body is still none when the filing command has stdin redirections of its own (piped_from).
refused "$G --body \"It breaks.\" <<EOF <<< \$'${C//$'\n'/\\n}'"$'\nUnused\nEOF'
refused "$G --body-file - <<< \$'${C//$'\n'/\\n}' <<BAD"$'\nIt breaks.\nBAD'
refused "$G --body-file - < good.md <<BAD"$'\nIt breaks.\nBAD'
refused "$G --body-file - < good.md < bad.md"
refused "cat <<EOF | $G --body-file - < bad.md < bad.md"$'\n'"$C"$'\nEOF'
# Bug caught (E2): the refusal of a stdin body the hook cannot read was the missing-Cause text, which names no
# redirection, so the Foreman was told to add a section, not to give stdin once.
stdinref "$G --body-file - <<< \$'${C//$'\n'/\\n}' 3<&0" "<<< \$'## Cause\\nThe cache is stale.\\nBen..., <&0"
# Bug caught (E1): filing_cmd ended the filing command at the `&` of `2>&1`, so a later `<<BAD` was no redirection of
# it: the hook read good.md, or the piped here-document, and gh filed `It breaks.`.
stdinref "$G --body-file - < good.md 2>&1 <<BAD"$'\nIt breaks.\nBAD' '< good.md, <<BAD'
refused "cat <<EOF | $G --body-file - 2>&1 <<BAD"$'\n'"$C"$'\nEOF\nIt breaks.\nBAD'
refused "cat <<EOF | $G --body-file - &>/dev/null <<BAD"$'\n'"$C"$'\nEOF\nIt breaks.\nBAD'
# Bug caught: a here-document in the title (`--title "$(cat <<GOOD ...)"`) was read as part of the body, yet gh files
# only the filing command's own here-document, its inline body, its last `--body`, a body file or the piped body.
local T="--title \"\$(cat <<'GOOD'"$'\n'"$C"$'\nGOOD\n)"'
refused "gh issue create $T --label bug --body-file - <<BAD"$'\nIt breaks.\nBAD'
refused "gh issue create $T --label bug --body \"It breaks.\""
refused "gh issue create $T --label bug --body \"\$(cat <<B"$'\nIt breaks.\nB\n)"'
refused "gh issue create --label bug --body \"\$(cat <<A"$'\n'"$C"$'\nA\n)" --body "$(cat <<B\nIt breaks.\nB\n)" --title x'
# Bug caught: a title value that starts with `-b` (`--title -b`) was read as the last body option.
refused "gh issue create --label bug --body \"\$(cat <<A"$'\nIt breaks.\nA\n)" --title -b"$(cat <<B'$'\n'"$C"$'\nB\n)"'
refused "cat <<BAD |"$'\nIt breaks.\nBAD\n'"gh issue create $T --label bug --body-file -"
printf '%s\n' 'It breaks.' > "$M/b.md"
refused "gh issue create $T --label bug --body-file b.md"
}
# A title's here-document next to the real body, and a title option written in quotes.
t_titledoc() {
case_ titledoc
local D=$C$'\n## Done when\n- The form works.' T="--title \"\$(cat <<'GOOD'"$'\n'"$C"$'\nGOOD\n)"' c
# Bug caught: a quoted option word (`"--title"`) was skipped as a plain word, so its value `-b"$(cat <<B ...)"` was
# read as the last body option, and the title's here-document passed while gh files `It breaks.`.
refused "gh issue create --label bug --body \"\$(cat <<A"$'\nIt breaks.\nA\n)" "--title" -b"$(cat <<B'$'\n'"$D"$'\nB\n)"'
# Bug caught: a title's here-document sent the hook to its here-document branch, so a valid `$'...'` inline body was
# read as raw shell text and a `"$(cat good.md)"` body was not read: both were refused. A bad one is still refused.
printf '%s\n' "$D" > "$M/good.md"
passes "gh issue create $T --label bug --body \$'${D//$'\n'/\\n}'"
passes "gh issue create $T --label bug --body \"\$(cat good.md)\""
refused "gh issue create $T --label bug --body \$'It breaks.'"
# Bug caught (E1): a stderr redirection after the body made body_word refuse the words, so the body's here-document
# was dropped and a valid issue refused.
c="gh issue create $T --label bug --body \"\$(cat <<EOF"$'\n'"$D"$'\nEOF\n)" 2>/dev/null'
out=$(hook "$c"); untargeted || fail "a body here-document before a stderr redirection was refused by a body check; command: $c; output: $out"
# Bug caught (F1): the `|` of `>|` ended the filing command, so the `-bBroken` gh files after `2>|/dev/null` was cut
# off and the earlier here-document body was checked.
refused "gh issue create $T --label bug --body \"\$(cat <<EOF"$'\n'"$D"$'\nEOF\n)" 2>|/dev/null -bBroken'
# Bug caught (F2): body_word split the target `out\ --title` (one file name to Bash) at its escaped space, so
# `-bBroken`, the body gh files, was read as the value of `--title` and the earlier body was checked.
refused "gh issue create $T --label bug --body \"\$(cat <<EOF"$'\n'"$D"$'\nEOF\n)" 2> out\\ --title -bBroken'
# Bug caught (E2): in a UTF-8 locale the span of the body's `<<EOF` was cut in characters, not bytes, so 40 `é` before
# it moved the cut past it and the body went to the inline reader, which refused it.
local u
u=$(locale -a 2>/dev/null); u=$(grep -im1 'utf-\{0,1\}8$' <<<"$u") || u=${LC_ALL:-${LANG:-C}}
c="echo $(printf 'é%.0s' {1..40}); gh issue create $T --label bug --body \"\$(cat <<EOF"$'\n'"$D"$'\nEOF\n)"'
out=$(LC_ALL=$u hook "$c"); untargeted || fail "a body here-document after multibyte text was refused by a body check in $u; command: $c; output: $out"
}
# The text gh files with `< good.md` beside other redirections: a `>|` and a here-string of fd 3.
t_clobber() {
case_ clobber
printf '%s\n' "$C" > "$M/good.md" && printf 'It breaks.\n' > "$M/bad.md" || fail "the body files were not made"
# Bug caught: filing_cmd ended the filing command at the `|` of `>|`, so `< bad.md` after it was not counted and
# good.md was checked, when Bash gives gh bad.md.
stdinref "$G --body-file - < good.md 2>|/dev/null < bad.md" '< good.md, < bad.md'
# Bug caught: clobber took `\\>|` (a literal backslash, then `>|`) for an escaped `>` and a pipe, so `< bad.md` was lost.
stdinref "$G --body-file - < good.md --title x\\\\>|/dev/null < bad.md" '< good.md, < bad.md'
# Bug caught: with a body file and no body option, all the command's text was read, also a here-string of fd 3 that
# gh never files, so its `## What to build` heading asked for a `## Design` section good.md does not need.
filed "$G --body-file - 3<<<\$'## What to build\nA row.' < good.md"
filed "$G --body-file good.md 3<<<\$'## What to build\nA row.'"
# Bug caught (E4): nohere ended the fd 3 word at an escaped blank, so the `## What to build` after `x\ ` was still read.
filed "$G --body-file - 3<<<x\\ \$'## What to build\nA row.' < good.md"
# Bug caught: nohere kept the fd 3 here-string when a line continuation split its `<<<`, as Bash joins the two lines.
filed "$G --body-file - 3<\\"$'\n'"<<\$'## What to build\nA row.' < good.md"
# Bug caught: nohere joined every line continuation, so a title split as `"Bene\<newline>fit: example"` gave the body
# file, which has no Benefit line, the `Benefit:` line it lacks.
printf '## Cause\nThe cache is stale.\n\n## Done when\n- The form works.\n' > "$M/nob.md" || fail "the body file was not made"
local nb="gh issue create --label bug --body-file nob.md --title \"Bene\\"$'\n'"fit: example\""
out=$(hook "$nb")
jq -e '.hookSpecificOutput.permissionDecision == "deny" and (.hookSpecificOutput.permissionDecisionReason | contains("Benefit"))' <<<"$out" >/dev/null \
  || fail "a body file with no Benefit line was not refused when the title splits 'Benefit:' with a line continuation; command: $(printf '%q' "$nb"); output: $out"
# Bug caught: nohere kept each line continuation as written, so a title `"Fix the cache\<newline>Benefit: example"`,
# which Bash joins into one line, gave the body file the `Benefit:` line it lacks at the start of a line.
nb="gh issue create --label bug --body-file nob.md --title \"Fix the cache\\"$'\n'"Benefit: example\""
out=$(hook "$nb")
jq -e '.hookSpecificOutput.permissionDecision == "deny" and (.hookSpecificOutput.permissionDecisionReason | contains("Benefit"))' <<<"$out" >/dev/null \
  || fail "a body file with no Benefit line was not refused when a line continuation in the title puts 'Benefit:' on a new line; command: $(printf '%q' "$nb"); output: $out"
# Bug caught (E1): with a body file and no body option, inline_bodies read all the command's text and let any quote open
# the body, so a title (one quoted part, two parts joined by a continuation, or with `--body-file - < nob.md`) gave the
# file its `Benefit:` line. gh files the file alone. Bug caught (E2): a title `"$(printf ...)"` whose inner quote was
# taken as its end gave a `--body 'Benefit: example'` that inline_bodies read as a real body option.
for nb in "gh issue create --label bug --body-file nob.md --title \"Benefit: example\"" \
  "gh issue create --label bug --body-file nob.md --title \"\$(printf '%s' \" \\"$'\n'"--body 'Benefit: example' \")\"" \
  "gh issue create --label bug --body-file nob.md --title \"Fix the cache \"\\"$'\n'"\"Benefit: example\"" \
  "gh issue create --label bug --body-file - --title 'Benefit: example' < nob.md"; do
  out=$(hook "$nb")
  jq -e '.hookSpecificOutput.permissionDecision == "deny" and (.hookSpecificOutput.permissionDecisionReason | contains("Benefit"))' <<<"$out" >/dev/null \
    || fail "a body file with no Benefit line was not refused when only the title has 'Benefit:'; command: $(printf '%q' "$nb"); output: $out"
done
}
# A body piped into the filing command is still its body: with `|`, `|&`, a `2>&1` or `2>file` redirection before the
# pipe, a line break after it, a `( )` part, a here-string, and a pipeline after an earlier command.
t_piped() {
case_ piped
filed "cat <<EOF | $G --body-file -"$'\n'"$C"$'\nEOF'
filed "cat <<EOF |& $G --body-file -"$'\n'"$C"$'\nEOF'
filed "cat <<EOF 2>&1 | $G --body-file -"$'\n'"$C"$'\nEOF'
filed "cat <<EOF 2>/dev/null | $G --body-file -"$'\n'"$C"$'\nEOF'
filed "cat <<EOF |"$'\n'"$C"$'\nEOF\n'"$G --body-file -"
filed "(cat <<EOF) | $G --body-file -"$'\n'"$C"$'\nEOF'
filed "cat - <<'EOF' 2>>/tmp/e | $G --body-file -"$'\n'"$C"$'\nEOF'
filed "echo start; cat <<EOF | $G --body-file -"$'\n'"$C"$'\nEOF'
# The body's own here-document is still read next to a title's: its own `<<BAD`, a `--body`, `--body=` or `-b` word
# (the last of two).
local T="--title \"\$(cat <<'X'"$'\nIt breaks.\nX\n)"'
filed "gh issue create $T --label bug --body-file - <<EOF"$'\n'"$C"$'\nEOF'
filed "gh issue create $T --label bug --body \"\$(cat <<EOF"$'\n'"$C"$'\nEOF\n)"'
filed "gh issue create $T --label bug --body=\"\$(cat <<EOF"$'\n'"$C"$'\nEOF\n)"'
filed "gh issue create $T --label bug --body x -b\"\$(cat <<EOF"$'\n'"$C"$'\nEOF\n)"'
# Bug caught: a title value after the body that starts with `-b` (`--title -billing`) was read as the last body
# option, so the real body's here-document was dropped and the issue refused.
filed "gh issue create --label bug --body=\"\$(cat <<EOF"$'\n'"$C"$'\nEOF\n)" --title -billing'
# Bug caught: a `<<` in the title's `$(...)` was read as the filing command's own stdin, so the piped body was dropped.
filed "cat <<EOF |"$'\n'"$C"$'\nEOF\n'"gh issue create $T --label bug --body-file -"
# The one stdin redirection of the filing command is still its body: a here-string, a `< file` and a piped
# here-string. Bug caught (E3): these cases used a body with no Done-when section and let the Done-when refusal pass, so
# a Done-when reader that dropped a here-string gh reads went unseen; here the whole body must pass every check.
D=$C$'\n## Done when\n- The form saves.'
passes "$G --body-file - <<< \$'${D//$'\n'/\\n}'"
passes "cat <<<\$'${D//$'\n'/\\n}' | $G --body-file -"
printf '%s\n' "$D" > "$M/good.md"
passes "$G --body-file - < good.md"
passes "$G --body-file - < good.md 2>&1"
# Bug caught (E1): `Fix<VT>3< bad.md` is one title word to Bash, which gives stdin bad.md, yet the hook read the
# vertical tab as a word break, took `3<` as fd 3 and approved the piped body gh never reads.
local vt="cat <<<\$'${D//$'\n'/\\n}' | $G --body-file - --title Fix"$'\v'"3< bad.md"
out=$(hook "$vt")
jq -e '.hookSpecificOutput.permissionDecision == "deny"' <<<"$out" >/dev/null \
  || fail "a piped body that a title word's vertical tab and '3< bad.md' replace was not refused; command: $(printf '%q' "$vt"); output: $out"
}
# Bash gives stdin only the last redirection of the filing command, and gh files that one; the review's proofs.
# Bug caught (F1): filing_cmd ended the filing command at the `|` of `2>|`, also when a line continuation splits
# `2>` and `|`, so a later `<<BAD` was no redirection of it: the hook read good.md, or the piped here-document, and gh
# filed `It breaks.`. One `< good.md` with a `2>|` is still read. Bug caught (F2): `0>&3` copies fd 3 (bad.md) to
# stdin, yet only `< good.md` was counted. Bug caught (F3): the attached `-b$'...'` was missed, so its Cause was read
# from the here-string that the later `<<EOF` replaces, when gh files only the `-b` body, which has none.
t_stdinlast() {
case_ stdinlast
printf '%s\n' "$C"$'\n## Done when\n- The form saves.' > "$M/good.md" && printf 'It breaks.\n' > "$M/bad.md" || fail "the body files were not made"
stdinref "$G --body-file - < good.md 2>|/dev/null <<BAD"$'\nIt breaks.\nBAD' '< good.md, <<BAD'
stdinref "$G --body-file - < good.md 2>\\"$'\n''|/dev/null <<BAD'$'\nIt breaks.\nBAD' '< good.md, <<BAD'
refused "cat <<EOF | $G --body-file - 2>|/dev/null <<BAD"$'\n'"$C"$'\nEOF\nIt breaks.\nBAD'
passes "$G --body-file - < good.md 2>|/dev/null"
# An escaped `>` is part of a word: `\>|` and `\>&` end the filing command, so the later `cat < good.md` is no body.
refused "cat <<<'It breaks.' | $G --body-file - --title \\>| cat < good.md"
refused "cat <<<'It breaks.' | $G --body-file - --title \\>& cat < good.md"
passes "cat <<<'It breaks.' | $G --body-file - --title \\\\>|/dev/null < good.md"
# Bug caught (E1): filing_parts read an escaped or quoted `>` as a redirection, so `\>|`, `\>&` and `'>'|` ran its
# part on past the pipe and the second issue, with no Cause, was never checked.
local esc two="gh issue create --label bug --title second --body 'It breaks.'" parts=()
for esc in '\>|' '\>&' "'>'|" '\<&'; do
  refused "gh issue create --label bug --body-file good.md --title $esc $two"
  mapfile -d '' parts < <(source "$SRC/filing-cause.sh" && filing_parts "gh issue create --label bug --body-file good.md --title $esc $two")
  [ "${#parts[@]}" -eq 2 ] && [ "${parts[1]}" = "$two" ] \
    || fail "filing_parts did not start a part at the second issue; command: gh issue create --label bug --body-file good.md --title $esc $two; parts: $(printf '[%s] ' "${parts[@]}")"
done
stdinref "exec 3<bad.md; $G --body-file - < good.md 0>&3" '< good.md, 0>&3'
refused "$G -b\$'Benefit: The form works.\\n## Done when\\n- It saves.' <<EOF <<< \$'\\n## Cause\\nThe cache is stale.\\n'"$'\nUnused\nEOF'
}

cases=(inline subvar heredoc semi own earlier titledoc clobber piped stdinlast)
SEL=${CONVEYOR_SHELL_TEST_CASE:-${cases[*]}}; SEL=${SEL//,/ }
for c in $SEL; do case " ${cases[*]} " in *" $c "*) ;; *) echo "unknown case $c" >&2; exit 2 ;; esac; done
read -ra cases <<<"$SEL"
for c in "${cases[@]}"; do (t_"$c" && : > "$B/$c.passed") > "$B/$c.out" 2>&1 & done
wait
. "$SRC/tests/casesreport-helper.sh"
casesreport "$B" '' "${cases[@]}" || exit 1
echo "ok [filing-cause-later]"

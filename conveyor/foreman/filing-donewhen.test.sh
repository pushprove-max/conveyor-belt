#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# The Foreman refuses an issue with no `## Done when` section that holds a `- <text>` bullet: its filing hook
# (foreman.sh filing, filing-donewhen.sh no_donewhen, after no_benefit) and its filing ask (foreman/lib.sh ask: `card`,
# `testissue` and each body of `parts <parent> --new`, issueform after benefit_line).
# Bug caught: only gh_write asked for the section, after the Foreman's issue had passed every check of its own, so a
# Foreman's `gh issue create` or `ask <project> card` with a Cause, a Benefit line and no Done-when items got no word
# from the hook or the ask, and a card built from it had no item a test could show.
set -uo pipefail
SRC=$(cd "$(dirname "$0")" && pwd -P)
B=$(mktemp -d) || exit 1
trap 'rm -rf "$B"' EXIT
cd "$B" || exit 1
unset CONVEYOR_FOREMAN CONVEYOR_FOREMAN_DIR CONVEYOR_FOREMAN_ASK CONVEYOR_LANE CONVEYOR_MAIN CONVEYOR_MACHINE_ID CLAUDE_PROJECT_DIR
fail() { echo "FAIL [$CASE]: $*" >&2; exit 1; }
# case_ <name>: a project alpha (its main checkout M) and a host file naming it, with no ssh host.
case_() {
  T=$B/$1 M=$B/$1/alpha CASE=$1
  export XDG_CONFIG_HOME=$T/config HOME=$T/home CONVEYOR_FOREMAN_DIR=$T/fd CONVEYOR_MAIN=$M
  mkdir -p "$XDG_CONFIG_HOME/conveyor" "$HOME" "$T/fd" && git init -q "$M" \
    && jq -n --arg m "$M" '{records: [{repo: "alpha", main: $m}]}' > "$XDG_CONFIG_HOME/conveyor/host.json" || fail "the fixture was not made"
}
WHY='Not run: each issue you file needs one "## Done when" section'
# hook <command>: foreman.sh filing's output for the command as the Foreman's PreToolUse hook sees it in M. The record
# asks (control) go to the tests' seam, which answers that new issues start in the queue.
hook() {
  (cd "$M" && jq -cn --arg c "$1" '{session_id: "s1", tool_use_id: "x", hook_event_name: "PreToolUse", tool_input: {command: $c}}' \
    | CONVEYOR_FOREMAN=1 CONVEYOR_FOREMAN_ASK="case \$CONVEYOR_CMD in control) echo '{\"start\":\"queue\"}' ;; esac" bash "$SRC/foreman.sh" filing 2>&1)
}
nodonewhen() { # <command>: the hook refuses it with the Done-when refusal
  out=$(hook "$1")
  jq -e --arg w "$WHY" '.hookSpecificOutput.permissionDecision == "deny" and (.hookSpecificOutput.permissionDecisionReason | startswith($w))' <<<"$out" >/dev/null \
    || fail "an issue with no Done-when section was not refused for it; command: $1; output: $out"
}
oddbody() { # <command> <word>: the hook refuses it by the body option word it cannot read
  out=$(hook "$1")
  jq -e --arg w "$2" '.hookSpecificOutput.permissionDecision == "deny" and (.hookSpecificOutput.permissionDecisionReason | contains("body option " + $w + " ") and contains("## Done when"))' <<<"$out" >/dev/null \
    || fail "a quoted body option word was not refused by name; command: $1; output: $out"
}
dupbody() { # <command> <fields>: the hook refuses it by the two or more `body=` fields it names
  out=$(hook "$1")
  jq -e --arg w "Not run: the command gives the body field more than once: $2. " '.hookSpecificOutput.permissionDecision == "deny" and (.hookSpecificOutput.permissionDecisionReason | startswith($w))' <<<"$out" >/dev/null \
    || fail "a command with more than one body= field was not refused by those fields ($2); command: $1; output: $out"
}
emptydw() { # <command>: the body text the Done-when check reads for it (filing_part's FT_DW) is empty
  out=$(source "$SRC/filing-cause.sh" && filing_part "$1" && printf '%s' "$FT_DW")
  [[ $out != *[![:space:]]* ]] || fail "the Done-when check read a body gh does not file; command: $1; body read: $out"
}
refused() { # <reason start> <what> <command>: the hook refuses the command with the reason that starts so
  out=$(hook "$3")
  jq -e --arg w "$1" '.hookSpecificOutput.permissionDecision == "deny" and (.hookSpecificOutput.permissionDecisionReason | startswith($w))' <<<"$out" >/dev/null \
    || fail "an issue with no $2 in the body gh files was not refused for it; command: $3; output: $out"
}
nobenefit() { refused 'Not run: each issue you file needs a line "Benefit:' 'Benefit: line' "$1"; }
nocause() { refused "$(source "$SRC/filing-cause.sh" && printf '%s' "${NO_CAUSE:0:40}")" '## Cause section' "$1"; }
filed() { out=$(hook "$1"); [ -z "$out" ] || fail "an issue with a Done-when section was refused; command: $1; output: $out"; }
# untargeted <command>: every body check lets it through, then the hook denies it as the project it files in cannot
# be read (filing_targets), with one record in the host file too: that record is not always where it files.
untargeted() {
  out=$(hook "$1")
  jq -e '.hookSpecificOutput.permissionDecision == "deny" and (.hookSpecificOutput.permissionDecisionReason | startswith("Not run: the project this command files an issue in could not be read ("))' <<<"$out" >/dev/null \
    || fail "an issue whose project cannot be read was not denied for that alone; command: $1; output: $out"
}

t_hook() {
case_ hook
printf '## Cause\nThe cache is stale.\nBenefit: the form works.\n' > "$M/body.md"
nodonewhen 'gh issue create --title x --body-file body.md'
printf '## Cause\nThe cache is stale.\nBenefit: the form works.\n## Done when\n- The form saves.\n' > "$M/body.md"
filed 'gh issue create --title x --body-file body.md'
# Bug caught (E3): body_file took a `--body-file=` word that is the title's value as the body file, so the hook read
# the good body.md and skipped the inline body gh files, with two Done-when sections.
nodonewhen "gh issue create --title --body-file=body.md --body \$'Benefit: a row.\n## Done when\n- First.\n## Done when\n- Second.'"
# Odd shapes: a heading with no bullet, a bullet after the next heading, a bullet that is only the closing quote, a
# section only in a fenced block, a `###` heading, and a second issue with none are each refused.
nodonewhen "gh issue create --title x --body \$'Benefit: a row.\n## Done when\nThe row shows.'"
nodonewhen "gh issue create --title x --body \$'Benefit: a row.\n## Done when\n## Notes\n- The row shows.'"
nodonewhen "gh issue create --title x --body \$'Benefit: a row.\n## Done when\n- '"
nodonewhen "gh issue create --title x --body \$'Benefit: a row.\n\`\`\`\n## Done when\n- The row shows.\n\`\`\`'"
nodonewhen "gh issue create --title x --body \$'Benefit: a row.\n### Done when\n- The row shows.'"
nodonewhen "gh issue create --title One --body \$'Benefit: a row.\n## Done when\n- It shows.'; gh issue create --title Two --body 'Benefit: a row.'"
nodonewhen "foreman.sh ask alpha testissue conveyor/x.test.sh 'Speed up tests' \$'Benefit: 12 CPU s less a run.\n## Cause\nThe suite runs twice.'"
nodonewhen "gh api repos/example/alpha/issues -f title=example -f 'body=Benefit: the owner asked for it.'"
# Bug caught: dw_bodies read a here-string as the last body, though gh reads no stdin without `--body-file -` and files
# the `--body` text.
nodonewhen "gh issue create --title x --body 'Benefit: a row.' <<< \$'Benefit: a row.\n## Done when\n- The row shows.'"
# Bug caught: the hook took a heading after any quote, or indented, as a section, and read the bullet of a second
# section, so a body issueform and DONEWHEN read no item of was filed: each of these body files is refused.
printf 'Benefit: a row.\nSee "## Done when\n- The row shows.\n' > "$M/body.md"
nodonewhen 'gh issue create --title x --body-file body.md'
# Bug caught: with a body file, dw_bodies still read the command, so a title whose text holds a body option (the inner
# quote of `"$(printf ...)"` taken as its end) gave the file the Done-when section it lacks. gh files the file alone.
nodonewhen "gh issue create --body-file body.md --title \"\$(printf '%s' \" --body \$'## Done when\\n- It works.' \")\""
printf 'Benefit: a row.\n  ## Done when\n- The row shows.\n' > "$M/body.md"
nodonewhen 'gh issue create --title x --body-file body.md'
printf 'Benefit: a row.\n## Done when\n## Done when\n- The row shows.\n' > "$M/body.md"
nodonewhen 'gh issue create --title x --body-file body.md'
# Bug caught: the hook took `--body "` or `body=` anywhere in a body file line as the start of an inline body, so a
# heading named in prose was a section.
printf 'Benefit: a row.\nSee --body "## Done when\n- The row shows.\n' > "$M/body.md"
nodonewhen 'gh issue create --title x --body-file body.md'
printf 'Benefit: a row.\nSee body=## Done when\n- The row shows.\n' > "$M/body.md"
nodonewhen 'gh issue create --title x --body-file body.md'
# Bug caught: the hook counted the headings with the fenced blocks taken out, so a fenced `## Done when` before the
# real one was not a second heading, though issueform refuses it and DONEWHEN reads the fenced one, with no item.
printf 'Benefit: a row.\n```\n## Done when\n```\n## Done when\n- The row shows.\n' > "$M/body.md"
nodonewhen 'gh issue create --title x --body-file body.md'
nodonewhen "gh issue create --title x --body \$'Benefit: a row.\n\`\`\`\n## Done when\n\`\`\`\n## Done when\n- The row shows.'"
# Bug caught: the hook read the options after an inline body's closing quote as the text of its last bullet.
nodonewhen "gh issue create --body \$'Benefit: a row.\n## Done when\n- ' --title x"
filed "gh issue create --body \$'Benefit: a row.\n## Done when\n- The row shows.' --title x"
filed 'gh issue create --body "Benefit: a row.
## Done when
- \"Save\" shows the row." --title x'
# Bug caught: the hook took a bullet that starts with a quote for no text, though a quote in a body file ends nothing.
printf 'Benefit: a row.\n## Done when\n- "Save" shows the new row.\n' > "$M/body.md"
filed 'gh issue create --title x --body-file body.md'
filed "foreman.sh ask alpha testissue conveyor/x.test.sh 'Speed up tests' \$'## Done when\n- The run is 12 CPU s faster.\nBenefit: 12 CPU s less a run.\n## Cause\nThe suite runs twice.'"
# The section at the start of an inline body, after the quote that opens it, and the section in a `body=` field pass.
filed "gh issue create --title x --body '## Done when
- The row shows.
Benefit: a row.'"
filed "gh issue create --title One --body \$'Benefit: a row.\n## Done when\n- It shows.'; gh issue create --title Two --body \$'Guards: a loss.\n## done when\n- It is kept.'"
filed "gh api repos/example/alpha/issues -f title=example -f 'body=## Done when
- The row shows.
Benefit: the owner asked for it.'"
# Bug caught: dw_bodies cut the text before an option by the BASH_REMATCH of its field match, not of the body match, so
# a body before a later field (`-f title=x`) was never read and the issue was refused (with set -u on bash 5.1, every
# inline body was).
filed "gh api repos/example/alpha/issues -f 'body=## Done when
- The row shows.
Benefit: the owner asked for it.' -f title=example"
# Bug caught (review E2): dw_bodies joined every body of the command, but gh files only the last of a repeated `--body`,
# `-b` or `body=` field, so an earlier body with a section passed a last one without (two `body=` fields: t_lastfile).
nodonewhen "gh issue create --title x --body \$'Benefit: a row.\n## Done when\n- The row shows.' --body 'Benefit: a row.'"
nodonewhen "gh issue create --title x -b \$'Benefit: a row.\n## Done when\n- The row shows.' -b 'Benefit: a row.'"
dupbody "gh api repos/example/alpha/issues -f \$'body=Benefit: a row.\n## Done when\n- The row shows.' -f title=x -f 'body=Benefit: a row.'" \
  "-f \$'body=Benefit: a row.\n## Done when\..., -f 'body=Benefit: a row.'"
filed "gh issue create --title x --body 'Benefit: a row.' --body \$'Benefit: a row.\n## Done when\n- The row shows.'"
# Bug caught: dw_bodies read `--body` and `-b` only with a blank or `=` and a character after, but gh's flag parser also
# takes `-b<v>`, `-b=<v>` and an empty `--body=`, so an earlier body with a section passed a last one without.
nodonewhen "gh issue create --title x --body \$'Benefit: a row.\n## Done when\n- The row shows.' -b'Benefit: a row.'"
nodonewhen "gh issue create --title x --body \$'Benefit: a row.\n## Done when\n- The row shows.' -b='Benefit: a row.'"
# An empty last body has no Benefit: line either, so the hook stops at the benefit check: the body the Done-when check
# reads (filing_part's FT_DW) is checked directly.
emptydw "gh issue create --title x --body \$'Benefit: a row.\n## Done when\n- The row shows.' --body="
emptydw "gh issue create --title x --body= \$'Benefit: a row.\n## Done when\n- The row shows.'"
filed "gh issue create --title x --body 'Benefit: a row.' -b\$'Benefit: a row.\n## Done when\n- The row shows.'"
# A command taken for filing whose body cannot be read (another client, a subcommand made by an expansion with no body)
# passes the Done-when check, as the benefit check leaves it: refusing it would block the Foreman's reads of the issues
# list. Where its project cannot be read too (the expanded subcommand), the target check then refuses it.
filed "curl --netrc https://api.github.com/repos/example/alpha/issues"
filed 'gh api repos/example/alpha/issues'
untargeted 'sub=create; gh issue "$sub" --title x'
# A body file that cannot be read is refused by its path, as its section could not be seen. Through the hook the
# benefit check, which runs first, refuses it (a title is no body line), so the Done-when text is read from
# donewhen_refusal itself.
local c="gh issue create --title 'Benefit: a row.' --body-file none.md"
out=$(hook "$c")
jq -e '.hookSpecificOutput.permissionDecision == "deny" and (.hookSpecificOutput.permissionDecisionReason | contains("none.md") and contains("cannot be read"))' <<<"$out" >/dev/null \
  || fail "an unreadable body file was not refused by its path; command: $c; output: $out"
out=$(source "$SRC/filing-cause.sh" && FT_UNREAD=none.md FT_STDIN='' FT_DWODD='' donewhen_refusal)
[[ $out == *none.md*'cannot be read'*'## Done when'* ]] || fail "donewhen_refusal with the unread body file none.md did not name it; output: $out"
}
# Only the last body counts, as gh files the last of a repeated `--body` or `-b`.
# Bug caught: GH_FIELDOPT read a field option only with a blank or `=` after it, but gh's flag parser also takes a
# field joined to it (`-fbody=<v>`), so both body readers took an earlier `body=` field and a last body with no
# Benefit: line (inline_bodies) or no section (dw_bodies) passed. A joined field is now counted as a second `body=`
# field, which is refused by name (t_lastfile). A field option word written with a quote (`'-f'`) is one dw_bodies
# cannot read: it is refused by that word, not read past.
t_joinfield() {
case_ joinfield
# good: the proof input's first field value, written as the proof writes it (`body=$'...'`).
local good="body=\$'Benefit: a row.\n## Done when\n- The row shows.'" gw="-f body=\$'Benefit: a row.\n## Done when\..."
dupbody "gh api repos/example/alpha/issues -f title=x -f $good -fbody='See body=Benefit: example'" "$gw, -fbody='See body=Benefit: example'"
dupbody "gh api repos/example/alpha/issues -f title=x -f $good -Fbody='Benefit: a row.'" "$gw, -Fbody='Benefit: a row.'"
oddbody "gh api repos/example/alpha/issues -f title=x '-f' body='See body=Benefit: example'" "'-f'"
filed "gh api repos/example/alpha/issues -f title=x -f$good"
}
t_lastfile() {
case_ lastfile
# Bug caught (follow-up of a review finding): the hook checked the last of two or more `body=` fields, but gh does not
# file it: gh 2.106 refuses a repeated field, and gh 2.45 files a `-F` field over any `-f` one, so a `-F body=@plain.md`
# before a good `-f body=` was filed with no Done-when section. Each such command is refused by its body fields: blank,
# joined, quoted or `--raw-field`.
printf 'Benefit: a row.\n## Done when\n- The row shows.\n' > "$M/good.md"
printf 'Benefit: a row.\n' > "$M/plain.md"
dupbody "gh api repos/example/alpha/issues -F title=x -F body=@plain.md -f body=\$'Benefit: a row.\n## Done when\n- The row shows.'" \
  "-F body=@plain.md, -f body=\$'Benefit: a row.\n## Done when\..."
# Bug caught (follow-up of a review finding): shell_word decoded only \n, \t, \r and quotes in a `$'...'` quote, so
# `$'\x62ody=@plain.md'` stayed `\x62ody=...` and was skipped, though Bash gives gh `body=@plain.md`.
dupbody "gh api repos/example/alpha/issues -F title=x -F \$'\\x62ody=@plain.md' -f body=\$'Benefit: a row.\n## Done when\n- The row shows.'" \
  "-F \$'\\x62ody=@plain.md', -f body=\$'Benefit: a row.\n## Done when\..."
dupbody "gh api repos/example/alpha/issues -F title=x -F body=@good.md -Fbody='Benefit: a row.'" "-F body=@good.md, -Fbody='Benefit: a row.'"
dupbody "gh api repos/example/alpha/issues -F title=x -F body=@good.md --raw-field body='Benefit: a row.'" "-F body=@good.md, --raw-field body='Benefit: a row.'"
dupbody "gh api repos/example/alpha/issues -F title=x -F body=@good.md -f body=\$'Details.\n## Done when\n- The row shows.'" \
  "-F body=@good.md, -f body=\$'Details.\n## Done when\n- The ..."
dupbody "gh api repos/example/alpha/issues -F title=x -F body=@good.md '-f' body='Benefit: a row.'" "-F body=@good.md, '-f' body='Benefit: a row.'"
dupbody 'gh api repos/example/alpha/issues -F title=x -F body=@plain.md -F body=@good.md' '-F body=@plain.md, -F body=@good.md'
dupbody "gh api repos/example/alpha/issues -F title=x -f body='Benefit: a row.' -Fbody=@good.md" "-f body='Benefit: a row.', -Fbody=@good.md"
# One body field among other repeated fields is no repeated body.
filed 'gh api repos/example/alpha/issues -f title=x -f title=y -F body=@good.md'
# Bug caught (review E1): body_file took any later field option word with a quote for a quoted option, so a bare `-F`
# with a quoted title value dropped the good body file and the post was refused.
filed "gh api repos/example/alpha/issues -F body=@good.md -Ftitle='Fix the cache'"
# Bug caught (review E2): body_file read the raw text, not the word gh is given, so a quoted `=` (`-F'=body=x'`, which
# gh's parser reads as `-F body=x`) hid a later body field and the file's section passed it.
dupbody "gh api repos/example/alpha/issues -F title=x -F body=@good.md -F'=body=Benefit: a row.'" "-F body=@good.md, -F'=body=Benefit: a row.'"
}
t_lastbody() {
case_ lastbody
# Bug caught: filing_part added a `"$(cat <file>)"` body's file to the Done-when text even when a later `--body`
# overrode it, so the file's section passed a last body without one.
printf 'Benefit: a row.\n## Done when\n- The row shows.\n' > "$M/good.md"
nodonewhen 'gh issue create --title x --body "$(cat good.md)" --body '\''Benefit: a row.'\'
# Bug caught: when the last `"$(cat <file>)"` body could not be read, the first entry (good.md) read nothing for it
# and the hook refused with the missing-section text, so the Foreman was told to add a section, not to fix the path.
local c="gh issue create --title 'Benefit: a row.' --body \"\$(cat good.md)\" -b\"\$(cat none.md)\""
out=$(hook "$c")
jq -e '.hookSpecificOutput.permissionDecision == "deny" and (.hookSpecificOutput.permissionDecisionReason | contains("none.md") and contains("cannot be read"))' <<<"$out" >/dev/null \
  || fail "an unreadable last body file was not refused by its path; command: $c; output: $out"
# Bug caught (follow-up F2 of #2034): filing_cmd took the first `gh api` of the line as the filing, so a PATCH of one
# issue before a valid post to the issues list had its body file read, and the post was refused.
printf 'It breaks.\n' > "$M/a.md"
filed 'gh api -X PATCH repos/example/alpha/issues/7 -F body=@a.md; gh api repos/example/alpha/issues -F body=@good.md'
nodonewhen 'gh issue create --title x -b"$(< good.md)" -b'\''Benefit: a row.'\'
filed 'gh issue create --title x --body '\''Benefit: a row.'\'' -b"$(cat good.md)"'
filed 'gh issue create --title x --body '\''Benefit: a row.'\'' --body="$(cat good.md)"'
filed 'gh issue create --title x -b'\''Benefit: a row.'\'' -b "$(< good.md)"'
# Bug caught (review E1): with a last `"$(cat <file>)"` body each such body's entry checked its own file, so an earlier,
# overridden `"$(cat old.md)"` with no section refused a last file gh files whole; an earlier one with a section still
# passes no last file without one.
printf 'Benefit: a row.\n' > "$M/old.md"
filed 'gh issue create --title x --body "$(cat old.md)" -b"$(cat good.md)"'
filed 'gh issue create --title x --body "$(cat old.md)" --body "$(cat old.md)" --body "$(< good.md)"'
nodonewhen 'gh issue create --title x --body "$(cat good.md)" -b"$(cat old.md)"'
nodonewhen 'gh issue create --title x --body "$(cat good.md)" --body "$(cat good.md)" --body "$(cat old.md)"'
# Bug caught (review E1): dw_bodies took any last `"$(cat ` body for the file filing_part reads, which reads only a cat of
# one plain file name, so `"$(cat old.md old.md)"` was checked as the earlier good.md; such a body is refused by name.
# The overridden good.md gives no check its text, so the joined text holds the line the benefit check reads.
oddbody 'gh issue create --title x --body "$(cat good.md)" -b"$(cat old.md old.md)"$'\''\nBenefit: a row.'\' '-b"$(cat old.md old.md)"$'\''\nBenefit: a row.'\'
# Bug caught (review E1): a `"$(cat good.md)"` body with more text joined to its word was checked as good.md alone, but
# gh files both, here with a second Done-when heading; a cat body that is no whole word is refused by name. Its file is
# then not read for any check, so the joined text holds the line the benefit check reads (a title's is none of the body).
oddbody "gh issue create --title x -b\"\$(cat good.md)\"\$'\\nBenefit: a row.\\n## Done when'" "-b\"\$(cat good.md)\"\$'\\nBenefit: a row.\\n## Done when'"
# Bug caught: a body option word that is the value of the option before it (`--title -b...`) was read as the last body,
# so its section passed the body gh files without one; the same for a `"$(cat <file>)"` word in that place.
nodonewhen "gh issue create --title x --body 'Benefit: a row.' --title -b\$'Benefit: a row.\\n## Done when\\n- The row shows.'"
nodonewhen "gh issue create --title x --body 'Benefit: a row.' --title -b\"\$(cat good.md)\""
# Bug caught: owned and the dw_bodies word walk took a redirect between `--title` and its value for that value, so the
# `-b` word gh takes for the title passed the body checks: inline, with its target in the next word, and as a cat body.
nodonewhen "gh issue create --title x --body 'Benefit: a row.' --title 2>/dev/null -b\$'Benefit: a row.\\n## Done when\\n- The row shows.'"
nodonewhen "gh issue create --title x --body 'Benefit: a row.' -t 2> /dev/null -b\$'Benefit: a row.\\n## Done when\\n- The row shows.'"
nodonewhen "gh issue create --title x --body 'Benefit: a row.' --title >/dev/null -b\"\$(cat good.md)\""
filed "gh issue create --body \$'Benefit: a row.\n## Done when\n- The row shows.' --title 2>/dev/null '-bBenefit: a row.'"
# A redirect after a title value leaves the next `-b` word the body.
filed "gh issue create --title x --body 'Benefit: a row.' --title y 2>/dev/null -b\$'Benefit: a row.\\n## Done when\\n- The row shows.'"
# Bug caught: the word walks (dw_word) read a redirect joined to `--title` (`--title>/dev/null`) as part of one word,
# so `--title` was no option and the `-b` word gh takes for the title passed the body checks; `&>` the same, as a cat
# body. A redirect joined to a title value leaves the next `-b` word the body.
nodonewhen "gh issue create --title x --body 'Benefit: a row.' --title>/dev/null -b\$'Benefit: a row.\\n## Done when\\n- The row shows.'"
nodonewhen "gh issue create --title x --body 'Benefit: a row.' --title&>/dev/null -b\"\$(cat good.md)\""
filed "gh issue create --title x --body 'Benefit: a row.' --title y>/dev/null -b\$'Benefit: a row.\\n## Done when\\n- The row shows.'"
# Bug caught: dw_word kept a redirect with a second operator joined to its target (`</dev/null>`) as one redirect, so the
# `/dev/null` Bash takes for the `>` target was read as the title, and the `-b` word gh takes for the title passed the
# body checks: inline and as a cat body.
nodonewhen "gh issue create --title x --body 'Benefit: a row.' --title</dev/null> /dev/null -b\$'Benefit: a row.\\n## Done when\\n- The row shows.'"
nodonewhen "gh issue create --title x --body 'Benefit: a row.' --title</dev/null> /dev/null -b\"\$(cat good.md)\""
nobenefit "gh issue create --title x --body 'Details.' --title</dev/null> /dev/null -b\$'Benefit: a row.\\n## Done when\\n- The row shows.'"
# Bug caught (review F1): the cases above only check refusals. A valid body followed by that title takes the quoted
# `'-b title'` as the title; filing_words kept `--title</dev/null>` one word, so the `/dev/null` Bash takes for the `>`
# target was a third gh word and the project target reader refused the valid filing.
filed "gh issue create --title x --body \$'Benefit: a row.\\n## Done when\\n- The row shows.' --title</dev/null> /dev/null '-b title'"
# Bug caught: the cases above give the real body a `Benefit:` line, so a benefit check that read the `-b` word gh takes
# for the title (inline_bodies without owned) still passed them. Here only that word has one (`--title -b...` with no
# redirect: filing-escape.test.sh).
nobenefit "gh issue create --title x --body 'Details.' --title 2>/dev/null -b\$'Benefit: a row.\\n## Done when\\n- The row shows.'"
nobenefit "gh issue create --title x --body 'Details.' --title>/dev/null -b\$'Benefit: a row.\\n## Done when\\n- The row shows.'"
# Bug caught (review E2): dw_bodies took a quoted body option word (`'-bText'`) for text, though Bash takes its quotes
# out and gh files it as the last body; such a word is refused by name. One that is the value of an option is text.
oddbody "gh issue create --title x --body \$'Benefit: a row.\n## Done when\n- The row shows.' '-bBenefit: a row.'" "'-bBenefit: a row.'"
oddbody "gh issue create --title x --body \$'Benefit: a row.\n## Done when\n- The row shows.' \"--body\" 'Benefit: a row.'" '"--body"'
oddbody "gh issue create --title x --body \$'Benefit: a row.\n## Done when\n- The row shows.' \\-b'Benefit: a row.'" "\\-b'Benefit: a row.'"
filed "gh issue create --title '-b is a flag' --body \$'Benefit: a row.\n## Done when\n- The row shows.'"
# Bug caught (review E2): the scan took an option's value that starts with a dash (`'-b is a flag'`) for an option
# whose value the next word may be, so a quoted last body option after it was skipped.
oddbody "gh issue create --body \$'Benefit: a row.\n## Done when\n- The row shows.' --title '-b is a flag' '-bBenefit: a row.'" "'-bBenefit: a row.'"
# Bug caught (review E2): the scan took any word with a leading dash for an option whose value the next word may be,
# so `-b<v>`, which holds its own value, let a quoted last body option after it through, and made `--title` a value,
# so its value `'-b is a flag'` was refused as a body option.
oddbody "gh issue create --title x -b\$'Benefit: a row.\n## Done when\n- The row shows.' '-bBenefit: a row.'" "'-bBenefit: a row.'"
filed "gh issue create -b'Benefit: a row.' --title '-b is a flag' --body \$'Benefit: a row.\n## Done when\n- The row shows.'"
# Bug caught: filing_part added an overridden `"$(cat <file>)"` body's file to the text the Benefit and heading checks
# read, so good.md's `Benefit:` line or cause.md's `## Cause` passed a later inline body without one, though gh files
# only the last body.
nobenefit 'gh issue create --title x --body "$(cat good.md)" -b$'\''Details\n\n## Done when\n- The row shows.'\'
printf '## Cause\nThe cache is stale.\nBenefit: a row.\n## Done when\n- The row shows.\n' > "$M/cause.md"
nocause 'gh issue create --title x --label bug --body "$(cat cause.md)" --body '\''Benefit: a row.'\'
# Bug caught: an earlier `"$(cat <file>)"` body's entry read its own file for those checks, so good.md, which has no
# `## Cause`, refused a last cause.md gh files whole; the entry reads the last file in its place.
filed 'gh issue create --title x --label bug --body "$(cat good.md)" -b"$(cat cause.md)"'
# Bug caught: dw_bodies read the last `<<<` here-string, also one of fd 3 (`3<<<`), when gh reads the one of stdin.
nodonewhen "gh issue create --title x --body-file - <<< 'Benefit: a row.' 3<<<\$'Benefit: a row.\n## Done when\n- The row shows.'"
filed "gh issue create --title x --body-file - 3<<< 'Benefit: a row.' <<<\$'Benefit: a row.\n## Done when\n- The row shows.'"
}

# askd <ask arguments>: foreman/lib.sh ask alpha M <arguments> with the real ask (no seam), where M's engine is a stub
# that notes each run in $T/ran. Sets rc and err (its stderr).
askd() {
  rm -f "$T/ran"
  err=$( (unset CONVEYOR_FOREMAN_ASK; . "$SRC/lib.sh" && ASK_LIMIT=20 GHWAIT=0 ask alpha "$M" "$@" > /dev/null) 2>&1); rc=$?
}
t_ask() {
case_ ask
# stub: the main checkout's engine (engine_at runs a pack with no plugin key on its own conveyor/conveyor.sh) notes
# that it was asked to file, so a refused ask is seen to file nothing; it is not gh, the ask is what is under test.
mkdir -p "$M/.conveyor" "$M/conveyor" && echo '{}' > "$M/.conveyor/project.json" \
  && printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$1" >> %q\necho https://github.com/example/alpha/issues/5\n' "$T/ran" > "$M/conveyor/conveyor.sh" \
  || fail "the stub engine was not made"
local no=$'Make it so.\nBenefit: the owner asked for the row.\n## Cause\nNo row exists.' yes
yes=$no$'\n## Done when\n- The row shows.'
askd card "Add a Rules row" "$no"
[ "$rc" = 2 ] && [[ $err == *"$WHY"* ]] && [ ! -e "$T/ran" ] \
  || fail "ask alpha card 'Add a Rules row' with no Done-when section did not end 2 with the refusal and nothing filed (exit $rc): $err $(cat "$T/ran" 2>&1)"
askd card "Add a Rules row" "$yes"
[ "$rc" = 0 ] && [ "$(cat "$T/ran" 2>&1)" = card ] || fail "ask alpha card 'Add a Rules row' with a Done-when section was not filed (exit $rc): $err $(cat "$T/ran" 2>&1)"
askd card "Add a Rules row" "$no"$'\n```\n## Done when\n- The row shows.\n```'
[ "$rc" = 2 ] && [ ! -e "$T/ran" ] || fail "ask alpha card with its Done-when section only in a fenced block was filed (exit $rc): $err"
askd testissue conveyor/x.test.sh "Speed up tests" "$no"
[ "$rc" = 2 ] && [[ $err == *"$WHY"* ]] && [ ! -e "$T/ran" ] \
  || fail "ask alpha testissue conveyor/x.test.sh with no Done-when section did not end 2 with nothing filed (exit $rc): $err"
askd parts 7 --new "Part one" "$yes" "Part two" "$no" "Part three" "$yes"
[ "$rc" = 2 ] && [[ $err == *"part 2: $WHY"* ]] && [ ! -e "$T/ran" ] \
  || fail "ask alpha parts 7 --new, part two with no Done-when section, did not end 2 naming part 2 with nothing filed (exit $rc): $err"
}

cases=(hook joinfield lastfile lastbody ask)
SEL=${CONVEYOR_SHELL_TEST_CASE:-${cases[*]}}; SEL=${SEL//,/ }
for c in $SEL; do case " ${cases[*]} " in *" $c "*) ;; *) echo "unknown case $c" >&2; exit 2 ;; esac; done
read -ra cases <<<"$SEL"
for c in "${cases[@]}"; do (t_"$c" && : > "$B/$c.passed") > "$B/$c.out" 2>&1 & done
wait
. "$SRC/tests/casesreport-helper.sh"
casesreport "$B" '' "${cases[@]}" || exit 1
echo "ok [filing-donewhen]"

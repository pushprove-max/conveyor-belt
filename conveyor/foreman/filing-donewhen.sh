#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# filing-donewhen.sh: the filing hook's Done-when check (no_donewhen), the last of the four checks of filing-cause.sh,
# which sources this file. It reads the issues filing_read (filing-cause.sh) read, with issueform and ISSUEFORM_WHY of
# lib/issueform.sh. Its name selects its tests (filing-donewhen.test.sh) by its stem.
# dw_bodies <text> <pre> <ask> <word>: prints the inline body of the text (us of filing_part: u up to the end of its
# filing command) as gh is given it, for the Done-when check (issue_no_donewhen). A body is the word after `--body`,
# `-b`, the title of `ask <project> testissue` or a `<<<`, or the word `body=<text>` after `-f`, `-F`, `--field` or
# `--raw-field`, read as Bash reads it (shell_word): the text after the quote that closes it (`' --title x`) is none of
# it. Only the last body counts, as gh files the last of a repeated `--body` or `body=` field: an earlier one with a
# section never stands in for a last one without. A last `body=@<file>` field names a body file, so it prints no text.
# The words before the option are matched whole from the text start (pre), as in inline_bodies, so an option written
# inside a quote (a title's `--body "`) is text. A body in any other place (a `printf` piped in) is not read, so the
# check refuses it.
dw_bodies() {
  local rest=${1//$'\\\n'/} pre=$2 ask=$3 w=$4 fo='(-f|-F|--field|--raw-field)[[:space:]=]+' at n v
  # The longest match finds the last option first; the text before it is searched again only past a field that is no
  # body (`-f title=x`).
  while [[ $rest =~ ${pre}(${ask}|(--body|-b)[[:space:]=]+|${w}?<<<[[:space:]]*|${fo})[^[:space:]] ]]; do
    # n: the length of the text before the option, kept now, as the field match below sets BASH_REMATCH again (and a
    # failed one unsets it, which set -u makes an error).
    at=$((${#BASH_REMATCH[0]} - 1)) n=${#BASH_REMATCH[1]}; v=$(shell_word "${rest:at}")
    if ! [[ ${rest:0:at} =~ ${fo}$ ]]; then printf '%s\n' "$v"; return 0
    elif [[ $v == body=@* ]]; then return 0
    elif [[ $v == body=* ]]; then printf '%s\n' "${v#body=}"; return 0; fi
    rest=${rest:0:n}
  done
}
# no_donewhen: 0 when the command filing (read by filing_read) files an issue in a form that can be read (issue_files)
# whose body, as gh is given it (FT_DW: filing_part, dw_bodies), does not pass gh_write's issueform (lib/issueform.sh):
# one `## Done when` line followed, before the next heading, by a line `- <text>`, and no second `# Done when` or
# `## Done when` line, fenced or not, as DONEWHEN reads the first section alone. A heading is read at a line start of
# the body only: one in prose (`See --body "## Done when` in a body file) is none, and the text after the quote that
# closes an inline body (`- ' --title x`) is no bullet text. FT_UNREAD is then that issue's.
no_donewhen() { filing_each issue_no_donewhen; }
issue_no_donewhen() {
  issue_files || return 1
  ! issueform "$FT_DW" > /dev/null
}
# donewhen_refusal: the refusal text of no_donewhen: ISSUEFORM_WHY (lib/issueform.sh, which lib.sh sources), the text
# gh_write gives, or, when the body file the command names cannot be read, a text that names its path (FT_UNREAD).
donewhen_refusal() {
  if [ -n "$FT_UNREAD" ]; then
    printf 'Not run: the body file %s cannot be read, so its "## Done when" section could not be checked. Write the file there, or name the path of a file that exists, and run the command again.' "$FT_UNREAD"
  else printf '%s' "$ISSUEFORM_WHY"; fi
}

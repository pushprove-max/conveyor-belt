#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# filing-exceptions.sh: no_exceptions, the filing hook's check that a Done-when line which asks a doc or the brief for a
# flat rule comes with its exceptions. filing-cause.sh sources this file (it is a file of its own as that file is at its
# size limit); foreman.sh filing calls it after no_design. Its name selects its tests (filing-exceptions.test.sh) by its
# stem; a name that starts `filing-cause` would put one more test file before filing-cause.test.sh in a card's capped
# list of linked tests (CARDLINKED), and push that one out of it.
# NO_EXCEPTIONS: the refusal text of no_exceptions, with the first such Done-when line quoted (set by no_exceptions).
NO_EXCEPTIONS=''
# no_exceptions: 0 when the command filing (read by filing_read) files an issue that issue_no_exceptions refuses.
no_exceptions() { filing_each issue_no_exceptions; }
# issue_no_exceptions: 0 when the command files an issue in a form that can be read (issue_files) whose body, as gh is
# given it (FT_DW, the body no_donewhen reads: the last inline body or `body=` field, or the body file), with its
# fenced code left out (unfenced), has a line in its `## Done when` section with a doc word (`docs/`, `README`, `.md`,
# `brief`, `guide`, `help text`, `say`, which `says` holds, read in any case, also inside a longer word) and a flat word
# as a whole word in any case (`no`, `never`, `only`, `every`, `all`, `nothing`, `none`, `always`), and its `## Design`
# section has no line `Exceptions: <text>` or `- Exceptions: <text>` (spaces before it allowed). A section heading is
# `## <name>` at a line start of the body, after at most 3 spaces as has_heading (filing-cause.sh) reads the Design
# heading, the name in any case; a section runs up to the next `#` or `##` heading, so a `###` subheading is in it. A
# heading in prose (`See "## Notes`) is none.
# A line with a flat word and no doc word ("no card starts") is a test of behaviour, and does not count; nor does an
# issue with no `## Done when` section. NO_EXCEPTIONS then quotes the first such line, cut to 200 characters.
issue_no_exceptions() {
  issue_files || return 1
  local l lc sec='' hit='' ex=0
  local hd='^[ ]{0,3}##[[:space:]]+(.*[^[:space:]])[[:space:]]*$' end='^[ ]{0,3}##?([[:space:]]|$)'
  local dw='(docs/|readme|\.md|brief|guide|help text|say)'
  local fw='(^|[^[:alnum:]_])(no|never|only|every|all|nothing|none|always)([^[:alnum:]_]|$)'
  local el='^[[:space:]]*(-[[:space:]]+)?Exceptions:[[:space:]]*[^[:space:]]'
  while IFS= read -r l; do
    l=${l%$'\r'}
    if [[ $l =~ $hd ]]; then sec=${BASH_REMATCH[1],,}; continue; fi
    if [[ $l =~ $end ]]; then sec=''; continue; fi
    case $sec in
      'done when')
        lc=${l,,}
        if [ -z "$hit" ] && [[ $lc =~ $dw ]] && [[ $lc =~ $fw ]]; then
          hit=${l#"${l%%[![:space:]]*}"}
        fi ;;
      design) [[ $l =~ $el ]] && ex=1 ;;
    esac
  done < <(unfenced 0 "" "$FT_DW")
  [ -n "$hit" ] && [ "$ex" = 0 ] || return 1
  printf -v NO_EXCEPTIONS 'Not run: a "## Done when" line asks the docs or the brief to state a flat rule (a rule with no, never, only, every, all, nothing, none or always), and the "## Design" section has no "Exceptions:" line. Each review then finds another case the rule does not cover. Add a line "Exceptions:" to the "## Design" section that names each case the rule does not cover, or "Exceptions: none, checked in <file:function>", and file the issue again. The line: "%s"' "${hit:0:200}"
  # 0 once the refusal text is made (foreman.sh filing gives it to deny).
  [ -n "$NO_EXCEPTIONS" ]
}

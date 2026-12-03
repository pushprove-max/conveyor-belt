# SPDX-License-Identifier: Apache-2.0
# shellcheck shell=bash
# owed.sh -- the owed-check lines of the Foreman's saved state ($FD/state.md); watch-conveyor.sh sources it. The stop
# hook (stop.sh, pylib/foreman/stop.py) reads the same rule in Python: OPENAWK and owed_is as open_lines and owed_is of
# pylib/foreman/common.py.
# An owed-check line names a check the Foreman owes once an issue lands: the word OWED, in capitals, and "check",
# "beside", "compare" or "list differences". The landing does not end it, as the check is still to do: overlines()
# (pylib/foreman/overlines.py) never names it as over, the stop archives it only once the Foreman marks it done, and the
# landing of each issue it names wakes the Foreman (watch-conveyor.sh) with "a check is owed for #<n>: <the line>".
# Bug (#2042): such a line was named as over when its issue landed, so the check was marked done and never made.

# OPENAWK: the open lines of state.md, from the same split archive.py makes: an item starts at a line beginning
# '- DONE', or beginning '- ' and ending ' - DONE', and runs over the indented lines after it; those items are left out.
OPENAWK='/^- DONE/ || /^- .* - DONE[ \t]*$/ { skip = 1; next } /^[ \t]/ { if (!skip) print; next } { skip = 0; print }'
OWED_WORD='(^|[^[:alnum:]])OWED([^[:alnum:]]|$)'
# Each term is a whole word: "checklist" names no check.
OWED_CHECK='(^|[^[:alnum:]])(check|beside|compare|list differences)([^[:alnum:]]|$)'
# An issue reference owed_lines found, as "<project or owner/name>", "'s", " issue" and "#<n>": the spaces before
# "issue" and "#" may be more than one, as the stop's matcher (pylib/foreman/unreported.py names(), \s+issue and \s*#)
# reads them.
OWED_REF="^([A-Za-z0-9./_-]*)('s)?([[:space:]]+issue)?[[:space:]]*#([0-9]+)\$"

owed_is() { # <line>: 0 when the line names an owed check
  [[ $1 =~ $OWED_WORD ]] && [[ ${1,,} =~ $OWED_CHECK ]]
}

# owed_lines <state.md> <repo> <the group's records, "<repo> TAB <main>" as records prints them>: [[<issue>, <line>,
# <sum>], ...]: each issue (#<n>, n > 0) of the project <repo> that an open owed-check line names, in the file's order,
# with the line and its cksum, so each line of an issue has a wake of its own that stays with the line when lines are
# added or moved; [] when there are none or the file does not read. An issue with a project of the group before it
# ("beta #5", "beta's #5", "beta issue #5") is of that project alone; one of a repository ("example/beta#5",
# "example/beta #5", a link ".../example/beta/issues/5") is of the record that holds that repository's issues
# (lib.sh record_of) alone, and of none when no record does; any other is of each project.
owed_lines() {
  local l m n w s
  local -A of=() # record_of of each repository named, read once
  while IFS= read -r l; do
    owed_is "$l" || continue
    s=$(printf '%s' "$l" | cksum); s=${s%% *}
    while IFS= read -r m; do
      if [[ $m =~ ^(.+)/issues/([0-9]+)$ ]]; then w=${BASH_REMATCH[1]} n=${BASH_REMATCH[2]}
      elif [[ $m =~ $OWED_REF ]]; then w=${BASH_REMATCH[1]} n=${BASH_REMATCH[4]}
      else continue; fi
      if [[ $w == */* ]]; then
        [ -n "${of[$w]+x}" ] || of[$w]=$(record_of "$w" "$3" | cut -f1)
        [ "${of[$w]}" = "$2" ] || continue
      else
        [ -z "$w" ] || [ "$w" = "$2" ] || ! cut -f1 <<<"$3" | grep -qxF -- "$w" || continue
      fi
      printf '%s\t%s\t%s\n' "$n" "$s" "$l"
    done < <(grep -oE "([A-Za-z0-9._-]+/)*[A-Za-z0-9._-]+('s)?([[:space:]]+issue)?[[:space:]]*#[1-9][0-9]*|[A-Za-z0-9._-]+/[A-Za-z0-9._-]+/issues/[1-9][0-9]*|#[1-9][0-9]*" <<<"$l")
  done < <(LC_ALL=C awk "$OPENAWK" "$1" 2>/dev/null) | awk -F'\t' '!seen[$1 FS $2]++' | jq -Rsc 'split("\n") | map(select(. != "") | split("\t")
    | [(.[0] | tonumber), (.[2:] | join("\t")), .[1]])' 2>/dev/null || echo '[]'
}

# owed_jq: prints def owed($pushed), the wake rows (watch-conveyor.sh PROBLEMS, after its def one) of the owed-check
# lines (--argjson owed, owed_lines) whose issue is pushed: "<key> TAB check owed TAB #<n> TAB <text>"; none with no owed.
owed_jq() {
  printf '%s' 'def owed($pushed): $ARGS.named.owed // [] | .[] | select(.[0] | IN($pushed[]))
  | ["owed:\(.[0]):\(.[2])", # the issue and the cksum of the line: a line added above another takes none of its key
    "check owed", "#\(.[0])", "a check is owed for #\(.[0]): \(.[1] | one)"];'
}

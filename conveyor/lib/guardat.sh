# SPDX-License-Identifier: Apache-2.0
# Whether <reason> names, as file:line, code within one line of a guard: the check an already-guarded finding names
# as the one that stops its outcome. A path that leaves the worktree (a leading / or a .. part) names none. An
# already-guarded ruling whose reason names no such line is harm (guardless()).
guardat() { # <worktree> <reason>
  local w f l
  while IFS= read -r w; do
    f=${w%:*} l=$((10#${w##*:})) f=${f#./}
    [[ $f != /* && /$f/ != */../* && $l -ge 1 ]] && [ -f "$1/$f" ] || continue
    awk -v line="$l" '
      {
        if (NR > line+1) exit
        if (block && !sub(/^([^*]|\*+[^*/])*\*+\//, "")) next
        block = 0
        gsub(/"([^"\\]|\\.)*"|\047([^\047\\]|\\.)*\047/, " ")
        if (FILENAME ~ /\.sh$/) {
          # Inside shell commands, /* and // can be globs and substitutions.
          if (/^[[:space:]]*\/[*/]/) next
          sub(/(^|[[:space:]])#.*/, "")
        } else {
          gsub(/\/\*([^*]|\*+[^*/])*\*+\//, " ")
          sub(/((^|[[:space:]])#|\/\/).*/, "")
          if (sub(/\/\*.*/, "")) block = 1
        }
        if (NR == line && /[^[:space:]]/) cited = 1
        if (NR >= line-1 && /[|][|]|&&|(^|[^[:alnum:]_])(if[[:space:](]|(select|test)[[:space:]]*\(|(return|exit|throw|raise|assert|check|guard|validate|match)([^[:alnum:]_]|$))/) guard = 1
      }
      END { exit !(cited && guard) }' "$1/$f" 2>/dev/null && return 0
  done < <(grep -oE '[A-Za-z0-9_./-]+:[0-9]{1,9}' <<<"$2")
  return 1
}
# The rulings read from stdin, "<n>\t<reason>" a line, of already-guarded findings: prints the JSON list of the n whose
# reason names no guard found in <worktree> (guardat()). judged() (lib/review.sh) and healsjudge() (lib/heals.sh) rule them harm.
guardless() { # <worktree>
  local n r
  while IFS=$'\t' read -r n r; do guardat "$1" "$r" || printf '%s\n' "$n"; done | jq -cs 'map(tonumber? // empty)'
}
# The reason a guardless already-guarded ruling gets added, as it becomes harm.
# shellcheck disable=SC2034 # read by guardsaid() (lib/review.sh) and healsjudge() (lib/heals.sh)
GUARDLESS=' (it names no check found at a file:line of the code that stops the outcome, so it is harm)'

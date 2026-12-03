# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh parts <parent> <issue>...`: the issues given attached to <parent> as its GitHub sub-issues (its parts,
# attachparts(), lib/slices.sh), for a split the Foreman makes itself. A pick never takes the parent, and the loop
# closes it once its parts are all closed (umbrellas()). Sourced by conveyor.sh.
# `conveyor.sh parts <parent> --new <title> <body> <title> <body>...`: the Foreman's split of an approved issue into
# ordered parts (newparts()), which it runs as `foreman.sh ask <project> parts <parent> --new ...`.
. "$HERE/lib/prompts.sh" || exit 1
. "$HERE/lib/control.sh" || exit 1
. "$HERE/lib/issues.sh" || exit 1
. "$HERE/lib/pick.sh" || exit 1
. "$HERE/lib/run.sh" || exit 1
. "$HERE/lib/machine.sh" || exit 1
. "$HERE/lib/install.sh" || exit 1
. "$HERE/lib/slices.sh" || exit 1
. "$HERE/foreman/filing-cause.sh" || exit 1
# Files each part, in the order given, as a GitHub issue whatever rules.foremanissues says (a card with no issue cannot
# be named in a `Depends on: #N` line nor made a sub-issue), with the labels, hold and Cause check of a Foreman order
# (cardnew(), lib/testaction.sh), and the Design check of the Foreman's filing hook (a part with a `## What to build`
# section needs a `## Design` section, filing-cause.sh no_design), and the Done-when check gh_write makes of each
# issue it files (issueform(), lib/issueform.sh). Fenced blocks are taken out as that hook takes
# them out (its unfenced): a heading in a fenced block, a list item's block too, is no heading, and a part whose body
# the fence reader refuses (UNFENCED_WHY, which names the line) is not filed. A heading is a whole
# line, so a `## Design` after a quote in a prose line is none (the hook's has_heading also reads one after a quote,
# for a body in a shell quote, which a part's body is not). Each part
# after the first gets the line `Depends on: #<the part before it>`, so they land in order. Each is attached to
# <parent> before its hold: the hold wakes the loop, and a parent with no sub-issue yet is an issue it can pick
# (upnext.jq). Every part is checked before the first is filed. Prints each issue's link as it is filed; when one
# cannot be filed or attached, says which were filed and fails.
newparts() { # <parent> <title> <body> [<title> <body>]...
  local p=$1 i j t body h out rc u n a nums=()
  shift
  [ $# -ge 4 ] && [ $(($# % 2)) = 0 ] || { echo "usage: conveyor.sh parts <parent> --new <title> <body> <title> <body>..." >&2; return 2; }
  for ((i = 1; i < $#; i += 2)); do
    t=${!i} j=$((i + 1)); body=${!j}
    [[ -n ${t//[[:space:]]/} && $t != *$'\n'* && -n ${body//[[:space:]]/} ]] || { echo "usage: conveyor.sh parts <parent> --new <title> <body> <title> <body>... (part $(((i + 1) / 2)): a title of one line and a body)" >&2; return 2; }
    # shellcheck disable=SC2059 # UNFENCED_WHY is the format, with one %s
    h=$(unfenced 0 "" "$body") || { printf -v h "$UNFENCED_WHY" "$h"; echo "conveyor: part $(((i + 1) / 2)): $h Nothing filed." >&2; return 2; }
    grep -qE '^[[:space:]]*##[[:space:]]+Cause[[:space:]]*$' <<<"$h" || { echo "conveyor: part $(((i + 1) / 2)) has no \"## Cause\" section, which its fix issue needs (it has the pack's type label, as a Foreman order's has): add it and run the command again; nothing filed" >&2; return 2; }
    ! grep -qE '^[[:space:]]*##[[:space:]]+What to build[[:space:]]*$' <<<"$h" || grep -qE '^[[:space:]]*##[[:space:]]+Design[[:space:]]*$' <<<"$h" \
      || { echo "conveyor: part $(((i + 1) / 2)) has a \"## What to build\" section and no \"## Design\" section, which decides what it leaves open (where new data is kept and its key, each limit with its unit, the one place that reads it): add it and run the command again; nothing filed" >&2; return 2; }
    issueform "$body" > /dev/null || { echo "conveyor: part $(((i + 1) / 2)): $ISSUEFORM_WHY Nothing filed." >&2; return 2; }
  done
  while [ $# -gt 0 ]; do
    body=$2; [ ${#nums[@]} = 0 ] || body+=$'\n\nDepends on: #'"${nums[-1]}"
    a=$(cardarea "$1" "$body") || a=''
    # Made with the built label, which the pick skips, until the hold is in the control record (as cardnew() does).
    out=$(gh_write issue create --title "${1:0:200}" --label "$TYPE" --label "$(jq -r '.[-1]' <<<"$PRIOS")" ${a:+--label "$a"} --label "$BUILT" --body "$body" 2>&1); rc=$?
    u=$(grep -oE '[^[:space:]]*/issues/[0-9]+' <<<"$out" | tail -n 1); n=${u##*/}
    [ -n "$n" ] || { echo "conveyor: part $((${#nums[@]} + 1)) could not be filed (gh ended $rc; when it was stopped at its time limit, look for the issue in GitHub before you file it again): ${out:0:300}" >&2; [ ${#nums[@]} = 0 ] || echo "conveyor: the parts filed before it: $(printf '#%s ' "${nums[@]}")" >&2; return 1; }
    echo "$u" # at once: an ask stopped at its limit still has the link (askfiling(), foreman/lib.sh)
    out=$(attachparts "$p" "$n") || { echo "conveyor: #$n is filed with the $BUILT label, but $out: attach it (conveyor.sh parts $p $n), hold it (conveyor.sh control hold $n) and take the label off" >&2; [ ${#nums[@]} = 0 ] || echo "conveyor: the parts filed and attached before it: $(printf '#%s ' "${nums[@]}")" >&2; return 1; }
    if ! locked control hold "$n" > /dev/null 2>&1; then echo "conveyor: #$n is filed, but could not be held: hold it (conveyor.sh control hold $n) unless the owner has said yes to it, and take the $BUILT label off it" >&2
    elif ! gh_write issue edit "$n" --remove-label "$BUILT" > /dev/null 2>&1; then echo "conveyor: #$n is held, but the $BUILT label could not be taken off it: take it off before you release it, as the belt skips an issue with it" >&2; fi
    nums+=("$n"); shift 2
  done
  echo "conveyor: $(printf '#%s, ' "${nums[@]}" | sed 's/, $//') filed held, each after the one before it, and attached to #$p as its parts: release them (conveyor.sh control release <issue>) once the owner says yes"
}
shift
[[ ${1:-} =~ ^[1-9][0-9]*$ && ${2:-} == --new ]] && { p=$1; shift 2; names || exit 1; newparts "$p" "$@"; exit; }
[ $# -ge 2 ] && ! printf '%s\n' "$@" | grep -qvE '^[1-9][0-9]*$' || { echo "usage: conveyor.sh parts <parent> <issue>... | parts <parent> --new <title> <body> <title> <body>..." >&2; exit 2; }
p=$1; shift
for n; do [ "$n" != "$p" ] || { echo "conveyor: #$p cannot be a part of itself; nothing attached" >&2; exit 2; }; done
x=$(attachparts "$p" "$@") || { echo "conveyor: $x" >&2; exit 1; }
echo "conveyor: $(printf '#%s, ' "$@" | sed 's/, $//') attached to #$p as its parts"

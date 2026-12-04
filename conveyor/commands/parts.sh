# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh parts <parent> <issue>...`: the issues given attached to <parent> as its GitHub sub-issues (its parts,
# attachparts(), lib/slices.sh), for a split the Foreman makes itself. A pick never takes the parent, and the loop
# closes it once its parts are all closed (umbrellas()). Sourced by conveyor.sh.
# `conveyor.sh parts <parent> --new <title> <body> <title> <body>...`: the Foreman's split of an approved issue into
# ordered parts (newparts()), which it runs as `foreman.sh ask <project> parts <parent> --new ...`.
# `conveyor.sh planissues <plan-file> <title> <body> [<title> <body>]...`: the Foreman's filing of the issues of an
# approved plan (planissues()), which it runs as `foreman.sh ask <project> planissues ...`.
. "$HERE/lib/prompts.sh" || exit 1
. "$HERE/lib/control.sh" || exit 1
. "$HERE/lib/issues.sh" || exit 1
. "$HERE/lib/pick.sh" || exit 1
. "$HERE/lib/run.sh" || exit 1
. "$HERE/lib/machine.sh" || exit 1
. "$HERE/lib/install.sh" || exit 1
. "$HERE/lib/slices.sh" || exit 1
. "$HERE/lib/issueform.sh" || exit 1
# heldissues <usage> <parent | -> <tail> <title> <body> [<title> <body>]...: the one check and filing of newparts()
# and planissues(), as below. With <parent> `-` (a plan's issues) no issue is attached to a parent and none gets a
# `Depends on:` line of its own; in place of that, each `@<k>` in a `Depends on:` line of a body (the line as the engine
# reads one, upnext.jq) names the k-th issue of the command, with k lower than that body's own index, and is written as
# `#<its number>` before the body is filed. A `Depends on:` line with an `@` must be a list of `@<k>` and `#N` alone
# (ATDEPS), so each one is a reference the engine's reader takes (DEPS depref, lib/prompts.sh); any other such line,
# and an `@<k>` of an issue not before the body, refuse the command before it files any issue.
# <tail>, when not empty, is added to each body as its last line. <usage> is the usage message of a title or body that
# is empty. The callers check the number of arguments.
# Files each part, in the order given, as a GitHub issue whatever rules.foremanissues says (a card with no issue cannot
# be named in a `Depends on: #N` line nor made a sub-issue), with the labels, hold and Cause check of a Foreman order
# (cardnew(), lib/testaction.sh), and the Design check of the Foreman's filing hook (a part with a `## What to build`
# section needs a `## Design` section, pylib/foreman/filing_cause.py issue_no_design), and the Done-when check gh_write
# makes of each issue it files (issueform(), lib/issueform.sh). Fenced blocks are taken out as that hook takes
# them out (unfenced(), lib/issueform.sh): a heading in a fenced block, a list item's block too, is no heading, and a part whose body
# the fence reader refuses (UNFENCED_WHY, which names the line) is not filed. A heading is a whole
# line, so a `## Design` after a quote in a prose line is none, as the hook reads it (common.sections). Each part
# after the first gets the line `Depends on: #<the part before it>`, so they land in order. Each is attached to
# <parent> before its hold: the hold wakes the loop, and a parent with no sub-issue yet is an issue it can pick
# (upnext.jq). Every part is checked before the first is filed. Prints each issue's link as it is filed; when one
# cannot be filed or attached, says which were filed and fails.
ATDEPS='^[[:space:]]*Depends on:[[:space:]]*(@[1-9][0-9]?|#[0-9]+)(([[:space:]]*,[[:space:]]*|[[:space:]]+)(@[1-9][0-9]?|#[0-9]+))*[[:space:]]*$'
heldissues() { # <usage> <parent | -> <tail> <title> <body> [<title> <body>]...
  local use=$1 p=$2 tail=$3 i j k t body h out rc u n a l r w=part nums=()
  shift 3
  [ "$p" != - ] || w=issue
  for ((i = 1; i < $#; i += 2)); do
    t=${!i} j=$((i + 1)); body=${!j} k=$(((i + 1) / 2))
    [[ -n ${t//[[:space:]]/} && $t != *$'\n'* && -n ${body//[[:space:]]/} ]] || { echo "usage: $use ($w $k: a title of one line and a body)" >&2; return 2; }
    # shellcheck disable=SC2059 # UNFENCED_WHY is the format, with one %s
    h=$(unfenced 0 "" "$body") || { printf -v h "$UNFENCED_WHY" "$h"; echo "conveyor: $w $k: $h Nothing filed." >&2; return 2; }
    grep -qE '^[[:space:]]*##[[:space:]]+Cause[[:space:]]*$' <<<"$h" || { echo "conveyor: $w $k has no \"## Cause\" section, which its fix issue needs (it has the pack's type label, as a Foreman order's has): add it and run the command again; nothing filed" >&2; return 2; }
    ! grep -qE '^[[:space:]]*##[[:space:]]+What to build[[:space:]]*$' <<<"$h" || grep -qE '^[[:space:]]*##[[:space:]]+Design[[:space:]]*$' <<<"$h" \
      || { echo "conveyor: $w $k has a \"## What to build\" section and no \"## Design\" section, which decides what it leaves open (where new data is kept and its key, each limit with its unit, the one place that reads it): add it and run the command again; nothing filed" >&2; return 2; }
    issueform "$body" > /dev/null || { echo "conveyor: $w $k: $ISSUEFORM_WHY Nothing filed." >&2; return 2; }
    [ "$p" = - ] || continue
    while IFS= read -r l; do
      [[ $l =~ ^[[:space:]]*Depends\ on: && $l == *@* ]] || continue
      r=${l%$'\r'}
      [[ $r =~ $ATDEPS ]] || { echo "conveyor: issue $k: the line \"${l:0:200}\" is not a list of @<k> and #N, each after a comma or a space: write it so; nothing filed" >&2; return 2; }
      while [[ $r == *@* ]]; do
        r=${r#*@}
        [[ $r =~ ^([1-9][0-9]?) ]] && [ "${BASH_REMATCH[1]}" -lt "$k" ] \
          || { echo "conveyor: issue $k: the line \"${l:0:200}\" names @${BASH_REMATCH[1]:-?}, not an issue of this command before it (@1 to @$((k - 1))); nothing filed" >&2; return 2; }
      done
    done <<<"$body"
  done
  while [ $# -gt 0 ]; do
    body=$2
    if [ "$p" != - ]; then [ ${#nums[@]} = 0 ] || body+=$'\n\nDepends on: #'"${nums[-1]}"
    else
      out=
      while IFS= read -r l; do
        if [[ $l =~ ^[[:space:]]*Depends\ on: ]]; then for ((k = ${#nums[@]}; k >= 1; k--)); do l=${l//@$k/#${nums[k - 1]}}; done; fi
        out+=$l$'\n'
      done <<<"$body"
      body=${out%$'\n'}
    fi
    [ -z "$tail" ] || body+=$'\n\n'"$tail"
    a=$(cardarea "$1" "$body") || a=''
    # Made with the built label, which the pick skips, until the hold is in the control record (as cardnew() does).
    out=$(gh_write issue create --title "${1:0:200}" --label "$TYPE" --label "$(jq -r '.[-1]' <<<"$PRIOS")" ${a:+--label "$a"} --label "$BUILT" --body "$body" 2>&1); rc=$?
    u=$(grep -oE '[^[:space:]]*/issues/[0-9]+' <<<"$out" | tail -n 1); n=${u##*/}
    [ -n "$n" ] || { echo "conveyor: $w $((${#nums[@]} + 1)) could not be filed (gh ended $rc; when it was stopped at its time limit, look for the issue in GitHub before you file it again): ${out:0:300}" >&2; [ ${#nums[@]} = 0 ] || echo "conveyor: the ${w}s filed before it: $(printf '#%s ' "${nums[@]}")" >&2; return 1; }
    echo "$u" # at once: an ask stopped at its limit still has the link (askfiling(), foreman/lib.sh)
    [ "$p" = - ] || out=$(attachparts "$p" "$n") || { echo "conveyor: #$n is filed with the $BUILT label, but $out: attach it (conveyor.sh parts $p $n), hold it (conveyor.sh control hold $n) and take the label off" >&2; [ ${#nums[@]} = 0 ] || echo "conveyor: the parts filed and attached before it: $(printf '#%s ' "${nums[@]}")" >&2; return 1; }
    if ! locked control hold "$n" > /dev/null 2>&1; then echo "conveyor: #$n is filed, but could not be held: hold it (conveyor.sh control hold $n) unless the owner has said yes to it, and take the $BUILT label off it" >&2
    elif ! gh_write issue edit "$n" --remove-label "$BUILT" > /dev/null 2>&1; then echo "conveyor: #$n is held, but the $BUILT label could not be taken off it: take it off before you release it, as the belt skips an issue with it" >&2; fi
    nums+=("$n"); shift 2
  done
  if [ "$p" = - ]; then echo "conveyor: $(printf '#%s, ' "${nums[@]}" | sed 's/, $//') filed held, in the order given: release them (conveyor.sh control release <issue>) once the owner says yes"
  else echo "conveyor: $(printf '#%s, ' "${nums[@]}" | sed 's/, $//') filed held, each after the one before it, and attached to #$p as its parts: release them (conveyor.sh control release <issue>) once the owner says yes"; fi
}
newparts() { # <parent> <title> <body> [<title> <body>]...
  local p=$1 use='conveyor.sh parts <parent> --new <title> <body> <title> <body>...'
  shift
  [ $# -ge 4 ] && [ $(($# % 2)) = 0 ] || { echo "usage: $use" >&2; return 2; }
  heldissues "$use" "$p" "" "$@"
}
# The items of a plan, from the plan's text with each line kept (unfenced with <mark> 1): `I<TAB><line><TAB><text>` for
# each item and `N<TAB><line><TAB><text>` for each bullet of its `## Not filed` section. An item is a line outside a
# fenced block that starts, after any indent, with `- `, `* ` or `<n>. `; its text is the rest of the line with each run
# of white space made one space and the ends trimmed (a line with no text is none). The `## Not filed` section runs to
# the next `# ` or `## ` heading. A heading, that one too, can have up to three spaces before it, as Markdown reads one.
PLANITEMS='/^[\001\002]/ { next }
/^ ? ? ?##?[ \t]/ { nf = ($0 ~ /^ ? ? ?##[ \t]+Not filed[ \t]*$/); next }
match($0, /^[ \t]*([-*]|[0-9]+\.) /) {
  t = substr($0, RLENGTH + 1); gsub(/[[:space:]]+/, " ", t); sub(/^ /, "", t); sub(/ $/, "", t)
  if (t != "") printf "%s\t%d\t%s\n", (nf ? "N" : "I"), NR, t
}'
# planissues <plan file> <title> <body> [<title> <body>]...: the issues of an approved plan, filed by heldissues (held,
# in the order given, each `@<k>` of a `Depends on:` line as its number), each body ending with the line
# `Plan: <plan file name> <first 12 hex of the plan's sha256>`. Before it files any issue, each item of the plan
# (PLANITEMS) must be in a body: the item's text a part of the body's with each run of white space made one space, case
# and punctuation as they are. An item whose text a bullet of `## Not filed` gives is not needed, and is printed after
# the filing. Once all are filed it prints the line `Plan filed: <the plan's absolute path> <the same 12 hex>`: the
# Foreman's filing hook reads it in the session's transcript to know the plan is filed, the path being where this
# command, run in the project's main checkout, read the plan (pylib/foreman/filing_plan.py). A `## Not filed` bullet that names
# no item refuses the command. With an item in no body it files nothing,
# prints the first 50 of them with their plan line numbers and the count, and returns 1. A plan over 1 MiB, one that
# cannot be read or whose real path holds a control character, one the fence reader refuses or one with no item, and
# over 40 issues, return 2, nothing filed.
planissues() { # <plan file> <title> <body> [<title> <body>]...
  local f=$1 use='conveyor.sh planissues <plan-file> <title 1> <body 1> [<title 2> <body 2>]...' plan m bodies='' i j b s nm rp
  local kind ln t miss=0 shown=0 nf=() items=() lines=()
  local -A have=() named=()
  shift
  [ $# -ge 2 ] && [ $# -le 80 ] && [ $(($# % 2)) = 0 ] || { echo "usage: $use (at most 40 issues)" >&2; return 2; }
  nm=${f##*/} rp=$(p_realpath "$f")
  # A control character anywhere in the plan's real path (a folder name with a line break) is refused: the Plan filed:
  # line prints that path, and a line break in it would print a second line that the filing hook reads as a receipt.
  [ -f "$f" ] && [ -r "$f" ] && [[ $rp != *[[:cntrl:]]* ]] || { echo "conveyor: planissues: ${f//[[:cntrl:]]/?} is not a plan file that can be read; nothing filed" >&2; return 2; }
  s=$(wc -c < "$f") && [ "$s" -le 1048576 ] || { echo "conveyor: planissues: $f is over 1 MiB (1048576 bytes); nothing filed" >&2; return 2; }
  plan=$(<"$f") || return 2
  m=$(unfenced 0 "" "$plan" 1) || { m=$(unfenced 0 "" "$plan"); echo "conveyor: planissues: the fence reader cannot read the plan $f ($m); nothing filed" >&2; return 2; }
  for ((i = 2; i <= $#; i += 2)); do b=$(printf '%s' "${!i}" | LC_ALL=C tr -s '[:space:]' ' '); bodies+=$b$'\n'; done
  while IFS=$'\t' read -r kind ln t; do
    if [ "$kind" = N ]; then nf+=("$t"); lines+=("$ln"); else items+=("$ln"$'\t'"$t"); have[$t]=1; fi
  done < <(LC_ALL=C awk "$PLANITEMS" <<<"$m")
  [ ${#items[@]} -gt 0 ] || { echo "conveyor: planissues: the plan $f has no item (a line that starts with \"- \", \"* \" or \"<n>. \" outside a fenced block); nothing filed" >&2; return 2; }
  for i in "${!nf[@]}"; do
    [ -n "${have[${nf[i]}]:-}" ] || { echo "conveyor: planissues: plan line ${lines[i]}: the \"## Not filed\" bullet \"${nf[i]:0:300}\" names no item of the plan by its exact text; nothing filed" >&2; return 2; }
    named[${nf[i]}]=1
  done
  for j in "${items[@]}"; do
    ln=${j%%$'\t'*} t=${j#*$'\t'}
    [ -z "${named[$t]:-}" ] && [[ $bodies != *"$t"* ]] || continue
    miss=$((miss + 1))
    [ $shown -ge 50 ] || { echo "conveyor: plan line $ln: ${t:0:300}" >&2; shown=$((shown + 1)); }
  done
  [ $miss = 0 ] || { echo "conveyor: planissues: $miss item(s) of the plan $f are in no body and not in its \"## Not filed\" section; nothing filed. Put each in the body of its issue, or ask the owner to put it in \"## Not filed\"" >&2; return 1; }
  m="Plan: $nm $(p_sha256 < "$f" | cut -c1-12)"
  heldissues "$use" - "$m" "$@" || return
  echo "Plan filed: $rp ${m##* }"
  for t in "${nf[@]}"; do echo "conveyor: not filed, as the plan's \"## Not filed\" section says (tell the owner): $t"; done
}
[ "$1" != planissues ] || { shift; names || exit 1; planissues "$@"; exit; }
shift
[[ ${1:-} =~ ^[1-9][0-9]*$ && ${2:-} == --new ]] && { p=$1; shift 2; names || exit 1; newparts "$p" "$@"; exit; }
[ $# -ge 2 ] && ! printf '%s\n' "$@" | grep -qvE '^[1-9][0-9]*$' || { echo "usage: conveyor.sh parts <parent> <issue>... | parts <parent> --new <title> <body> <title> <body>..." >&2; exit 2; }
p=$1; shift
for n; do [ "$n" != "$p" ] || { echo "conveyor: #$p cannot be a part of itself; nothing attached" >&2; exit 2; }; done
x=$(attachparts "$p" "$@") || { echo "conveyor: $x" >&2; exit 1; }
echo "conveyor: $(printf '#%s, ' "$@" | sed 's/, $//') attached to #$p as its parts"

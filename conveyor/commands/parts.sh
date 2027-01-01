# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh parts <parent> <issue>...`: the issues given attached to <parent> as its GitHub sub-issues (its parts,
# attachparts(), lib/slices.sh), for a split the Foreman makes itself. A pick never takes the parent, and the loop
# closes it once its parts are all closed (umbrellas()). Sourced by conveyor.sh.
# `conveyor.sh parts <parent> --new <title> <body> <title> <body>...`: the Foreman's split of an approved issue into
# ordered parts (newparts()), which it runs as `foreman.sh ask <project> parts <parent> --new ...`.
# `conveyor.sh planissues <plan-file> [--mockup <file>] [--umbrella] [--filed <n>[,<n>...] | --check] <title> <body> [<title> <body>]...`: the
# Foreman's filing of the issues of an approved plan (planissues()), which it runs as `foreman.sh ask <project>
# planissues ...`; with --check, its checks alone (`conveyor.sh plan preflight`), with --filed, the rest of a filing
# that stopped (`conveyor.sh plan file`, commands/plan-file.sh).
declare -F names >/dev/null || . "$HERE/lib/prompts.sh" || exit 1
declare -F control >/dev/null || . "$HERE/lib/control.sh" || exit 1
declare -F gh_write >/dev/null || . "$HERE/lib/issues.sh" || exit 1
declare -F cardheld >/dev/null || . "$HERE/lib/pick.sh" || exit 1
declare -F run >/dev/null || . "$HERE/lib/run.sh" || exit 1
declare -F hostset >/dev/null || . "$HERE/lib/machine.sh" || exit 1
declare -F installed >/dev/null || . "$HERE/lib/install.sh" || exit 1
declare -F attachparts >/dev/null || . "$HERE/lib/slices.sh" || exit 1
declare -F issueform >/dev/null || . "$HERE/lib/issueform.sh" || exit 1
declare -F mockupnot >/dev/null || . "$HERE/commands/mockup.sh" || exit 1
collect=''
[ "$1" != draftissues ] || collect=1
# heldissues <usage> <parent | -> <tail> <title> <body> [<title> <body>]...: the one check and filing of newparts()
# and planissues(), as below. With <parent> `-` (a plan's issues) heldissues leaves attachment to planissues and adds no
# `Depends on:` line of its own; in place of that, each `@<k>` in a `Depends on:` line of a body (the line as the engine
# reads one, snapshot/upnext/) names the k-th issue of the command, with k lower than that body's own index, and is written as
# `#<its number>` before the body is filed. A `Depends on:` line with an `@` must be one the engine's reader takes
# (DEPS baddeps and depref, lib/prompts.sh) once each `@<k>` is such a number, each `@<k>` read as an issue of this
# repository, not as one of a repository named before it (ATDEPS); any other such line,
# and an `@<k>` of an issue not before the body, refuse the command before it files any issue.
# <tail>, when not empty, is added to each body as its last line. <usage> is the usage message of a title or body that
# is empty. The callers check the number of arguments.
# Files each part, in the order given, as a GitHub issue whatever rules.foremanissues says (a card with no issue cannot
# be named in a `Depends on: #N` line nor made a sub-issue), with the hold and Cause check of a Foreman order
# (cardnew(), lib/testaction.sh) and the pack's type label, last priority and cardarea's area label, but a plan's
# issue (<parent> `-`) gets the pack's type label only when its body's
# `Labels:` line names it, and the area label that line names in place of cardarea's (planlabels()); and the Design
# check of the Foreman's filing hook (a part with a `## What to build` section needs a `## Design` section, pylib/foreman/filing_cause.py issue_no_design), and the Done-when check gh_write
# makes of each issue it files (issueform(), lib/issueform.sh). Fenced blocks are taken out as that hook takes
# them out (unfenced(), lib/issueform.sh): a heading in a fenced block, a list item's block too, is no heading, and a part whose body
# the fence reader refuses (UNFENCED_WHY, which names the line) is not filed. A heading is a whole
# line, so a `## Design` after a quote in a prose line is none, as the hook reads it (common.sections). Each part
# after the first gets the line `Depends on: #<the part before it>`, so they land in order. Each is attached to
# <parent> before its hold: the hold wakes the loop, and a parent with no sub-issue yet is an issue it can pick
# (snapshot/upnext/). Every part is checked before the first is filed. Prints each issue's link as it is filed; when one
# cannot be filed or attached, says which were filed and fails.
# ATDEPS, a jq filter on DEPS with $l, the line: true when it passes. Each `@<k>` (not after a name's character) is
# `#0000<k>`, a number no real reference of the line has, so a placeholder read as another repository's is found.
# The whole line after `Depends on:` must be depref references, each after a comma or white space: text the pick
# skips (`other/repo #600`, whose `#600` it reads as this repository's) refuses the line.
ATDEPS='{body: ($l | gsub("(?<![A-Za-z0-9_./#@-])@(?<k>[1-9][0-9]?)(?![0-9A-Za-z_])"; "#0000\(.k)"))}
  | (.body | test("@") | not) and baddeps == []
  and (.body | test("^\\s*Depends on:\\s*(?:\(depref))(?:(?:\\s*,\\s*|\\s+)(?:\(depref)))*\\s*$"))
  and all(deprefs[]; (.[2] | startswith("0000") | not) or (.[0] == null and .[1] == null))'
# heldcheck <usage> <parent | -> <title> <body> [<title> <body>]...: the checks heldissues makes of each part before
# it files the first, with no write, the mockup Controls check of the Foreman's filing hook among them (a body with a
# `Mockup lines:` line needs a `## Controls` section, pylib/foreman/filing_actions.py issue_no_actions) and the Data check
# (issuedata(), lib/issueform.sh, in MAIN: a body that draws data names each writer; `written by part <k>` another body of this command;
# not in a plan's filing that goes on, HELDDONE, as its bodies are frozen and a newer Data rule must not stop the rest),
# then the Chain check of all the bodies (pylib/foreman/filing_chain.py: each `written by part <k>` data name has a
# bullet in the last body's `## Chain` section); for a plan's issue (<parent> `-`) it sets the caller's labs[k] (planlabels()), and
# makes the checks that would stop the filing part way: the Foreman's benefit line (benefit_line(),
# pylib/foreman/common_filing.py: a line that starts `Benefit:` or `Guards:` and some text) and the two of gh_write
# (lib/issues.sh): in a public repository (privmode()), the privacy check of the title and body (privwords()), and the
# check that it is not about Conveyor itself (pluginissue(), lib/issueform.sh), each of the title as filed (its first
# 200 characters).
heldcheck() { # <usage> <parent | -> <title> <body> [<title> <body>]...
  local use=$1 p=$2 i j k t body h l r ty w=part pm='' pf ca
  shift 2
  [ "$p" != - ] || { w=issue; pm=$(if [ "$(_tracker_type)" = github ]; then privmode; else _tracker_vis; fi) || draftpoint check null null "conveyor: privacy: the check could not be made; nothing filed" || return; }
  for ((i = 1; i < $#; i += 2)); do
    t=${!i} j=$((i + 1)); body=${!j} k=$(((i + 1) / 2))
    [[ -n ${t//[[:space:]]/} && $t != *$'\n'* && -n ${body//[[:space:]]/} ]] || { draftpoint shape "$k" null "usage: $use ($w $k: a title of one line and a body)" || return; }
    # shellcheck disable=SC2059 # UNFENCED_WHY is the format, with one %s
    h=$(unfenced 0 "" "$body") || { printf -v h "$UNFENCED_WHY" "$h"; draftpoint fence "$k" null "conveyor: $w $k: $h Nothing filed." || return; continue; }
    grep -qE '^[[:space:]]*##[[:space:]]+Cause[[:space:]]*$' <<<"$h" || { [ "$p" = - ] && ty='which each issue of a plan needs' || ty="which its fix issue needs (it has the pack's type label)"
      draftpoint cause "$k" null "conveyor: $w $k has no \"## Cause\" section, $ty: add it and run the command again; nothing filed" || return; }
    ! grep -qE '^[[:space:]]*##[[:space:]]+What to build[[:space:]]*$' <<<"$h" || grep -qE '^[[:space:]]*##[[:space:]]+Design[[:space:]]*$' <<<"$h" \
      || { draftpoint design "$k" null "conveyor: $w $k has a \"## What to build\" section and no \"## Design\" section, which decides what it leaves open (where new data is kept and its key, each limit with its unit, the one place that reads it): add it and run the command again; nothing filed" || return; }
    # issueform()'s own reason, which names the lines it can (ISSUEFORM_TWICE, ISSUEFORM_FENCED). Bug: this printed
    # ISSUEFORM_WHY for each refusal, which tells the filer to add a section the body has.
    r=$(issueform "$body") || { draftpoint form "$k" null "conveyor: $w $k: $r Nothing filed." || return; }
    # The Foreman's mockup Controls check (filing_actions.issue_no_actions): planissues run directly (plan preflight,
    # plan file) never reaches the Foreman's check of an ask's bodies. Its output goes in ca, not h: planlabels reads h.
    ca=$(printf '%s' "$body" | PYTHONPATH=${FENCES_PY%/pylib/*} python3 -S -c "$PYMOD" pylib.foreman.filing_actions 2>&1) \
      || { draftpoint controls "$k" null "conveyor: $w $k: ${ca//$'\n'/; } Nothing filed." || return; }
    # Then issueform()'s Data check, as the Foreman's checks order them, in MAIN with this body's place of $# / 2, so
    # `written by part <k>` names another body of this command. A plan's filing that goes on (HELDDONE) skips it, as it
    # skips the Chain check: its bodies are frozen and passed the check of the code that froze them. Bug: a resumed
    # `plan file` refused an issue frozen before the Data rule changed (a mockup issue's `read again:`), filed or not,
    # so the rest of the plan was never filed.
    { [ "$p" = - ] && [ -n "${HELDDONE:-}" ]; } || r=$(issuedata "$body" "$MAIN" "$k" $(($# / 2))) || { draftpoint data "$k" null "conveyor: $w $k: $r Nothing filed." || return; }
    [ "$p" = - ] || continue
    labs[k]=$(planlabels "$k" "$h" 2>&1) || draftpoint labels "$k" null "${labs[k]}" || return
    # The Foreman's own benefit_line(): exit 3 when the body has no such line, any other failure when it cannot be read.
    r=0; printf '%s' "$body" | PYTHONPATH=${FENCES_PY%/pylib/*} python3 -S -c 'import sys
if sys.path[:1] == [""]: del sys.path[0]
from pylib.foreman.common_filing import benefit_line
sys.exit(0 if benefit_line(sys.stdin.buffer.read().decode("utf-8", "surrogateescape")) else 3)' 2>/dev/null || r=$?
    [ "$r" != 3 ] || { draftpoint benefit "$k" null "conveyor: issue $k has no line \"Benefit: <the live case it fixes, or the gain as measured>\" or \"Guards: <the risk>\": add one and run the command again; nothing filed" || return; r=0; }
    [ "$r" = 0 ] || draftpoint check "$k" null "conveyor: issue $k: its benefit line could not be checked (exit $r); nothing filed" || return
    t=${t:0:200} # the title as heldissues files it, so an address the cut leaves is flagged before any issue is filed
    if [ "$pm" = public ]; then
      if ! pf=$(privwords "$t"$'\n'"$body" 2>&1); then
        draftpoint check "$k" null "conveyor: issue $k: the privacy check could not be made: $pf; nothing filed" || return
      elif [ -n "$pf" ]; then
        draftpoint privacy "$k" null "conveyor: privacy: issue $k: the check flags $(cut -f1 <<<"$pf" | sort -u | paste -sd, -) in its title or body: take it out and run the command again; nothing filed" || return
      fi
    fi
    r=$(pluginissue - <(printf '%s\n%s\n' "$t" "$body") 2>&1) || draftpoint plugin "$k" null "$r" || return
    while IFS= read -r l; do
      [[ $l =~ ^[[:space:]]*Depends\ on: && $l == *@* ]] || continue
      r=${l%$'\r'}
      jq -en --arg l "$r" "$DEPS$ATDEPS" > /dev/null || { draftpoint dependency "$k" null "conveyor: issue $k: the line \"${l:0:200}\" is not a list of @<k> and issues in the forms #N, <owner>/<repo>#N and <repo> #N, each @<k> after a comma or a space: write it so; nothing filed" || return; continue; }
      while [[ $r == *@* ]]; do
        r=${r#*@}
        [[ $r =~ ^([1-9][0-9]?) ]] && [ "${BASH_REMATCH[1]}" -lt "$k" ] \
          || { draftpoint dependency "$k" null "conveyor: issue $k: the line \"${l:0:200}\" names @${BASH_REMATCH[1]:-?}, not an issue of this command before it (@1 to @$((k - 1))); nothing filed" || return; }
      done
    done <<<"$body"
  done
  # The Chain check of the whole filing (pylib/foreman/filing_chain.py): each `written by part <k>` data name has a
  # `## Chain` bullet in the last part, a behavior that joins the writer part to the reader part. The bodies go on stdin,
  # each ended by a NUL, as one argument over 128 KiB is refused by Linux. A plan's filing that goes on (HELDDONE, the
  # frozen bodies of `plan file`) skips it: a filing that began after this check passed it, and the frozen bodies of
  # one that began before cannot be given a Chain bullet, so the refusal would leave the plan half filed.
  [ -z "${HELDDONE:-}" ] || return 0
  r=$(for ((i = 2; i <= $#; i += 2)); do printf '%s\0' "${!i}"; done | PYTHONPATH=${FENCES_PY%/pylib/*} python3 -S -c "$PYMOD" pylib.foreman.filing_chain 2>&1) \
    || { draftpoint chain null null "conveyor: ${r//$'\n'/; } Nothing filed." || return; }
}
# HELDDONE (a plan's issues alone, <parent> `-`): the numbers, comma-separated, of the first issues, filed before
# (planissues --filed): they are checked with the rest, not filed again, and each `Depends on: @<k>` names them. With
# it set, heldcheck() makes no Data check and no Chain check of any body, as the bodies are frozen.
heldissues() { # <usage> <parent | -> <tail> <title> <body> [<title> <body>]...
  # The caller's nums keeps the filing order, including the issues filed before.
  local use=$1 p=$2 tail=$3 t body out rc u n a l ty w=part labs=() all pr tt name k key=''
  # The tracker that planissues() bound. The parts of a split are GitHub issues, whatever tracker the project has (attachparts()).
  tt=${TRACKERTARGET:-github} tt=${tt%%:*}
  name=$(tracker_name "$tt") || return 1
  shift 3
  all=$(($# / 2))
  [ "$p" != - ] || w=issue
  heldcheck "$use" "$p" "$@" || return
  [ "$p" != - ] || [ -z "${HELDDONE:-}" ] || { IFS=, read -ra nums <<<"$HELDDONE"; shift $((2 * ${#nums[@]})); }
  while [ $# -gt 0 ]; do
    body=$2
    if [ "$p" != - ]; then [ ${#nums[@]} = 0 ] || body+=$'\n\nDepends on: #'"${nums[-1]}"; heldform t body "$1" "$body" "$tail"
    else heldform t body "$1" "$body" "$tail" "${nums[@]}"; fi
    ty=$TYPE a=''
    [ "$p" != - ] || { l=${labs[${#nums[@]} + 1]:-}; ty=${l%%$'\t'*} a=${l#*$'\t'}; }
    [ -n "$a" ] || a=$(cardarea "$1" "$body") || a=''
    # Made with the built label, which the pick skips, until the hold is in the control record (as cardnew() does).
    # gh_write's Data check reads its place, so a `written by part <k>` bullet heldcheck passed is not refused there;
    # in a plan's filing that goes on (HELDDONE), ISSUEFROZEN, so it makes no Data check of a frozen body, as heldcheck.
    pr=$(jq -r '.[-1]' <<<"$PRIOS") k=$((${#nums[@]} + 1))
    if [ "$tt" = github ]; then
      out=$(ISSUEFROZEN=$([ "$p" != - ] || echo "${HELDDONE:+1}") ISSUEPART=$k ISSUEPARTS=$all gh_write issue create --title "$t" ${ty:+--label "$ty"} --label "$pr" ${a:+--label "$a"} --label "$BUILT" --body "$body" 2>&1); rc=$?
      u=$(grep -oE '[^[:space:]]*/issues/[0-9]+' <<<"$out" | tail -n 1); n=${u##*/}
    else
      out=$(printf '%s\0' "$t" "$body" "$ty" "$pr" "$a" "$BUILT" | jq -Rsc 'split("\u0000")[:-1] | {title: .[0], body: .[1], labels: [.[2:][] | select(. != "")]}' \
        | TRACKER_TIMEOUT=60 ISSUEFROZEN=$([ "$p" != - ] || echo "${HELDDONE:+1}") ISSUEPART=$k ISSUEPARTS=$all tracker_ask "$tt" 'new issue' tracker_write create_issue - 2>&1); rc=$?
      # The answer pfcreate() (commands/plan-file.sh) reads: the key, whose last digits are the number, then the link if the tracker has one.
      u=''; [ "$rc" != 0 ] || u=$(jq -r '"conveyor: filed \(.key)" + (if .url then " \(.url)" else "" end)' <<<"$out" 2>/dev/null)
      [[ $u =~ ^conveyor:\ filed\ (#|[A-Za-z][A-Za-z0-9_]*-)([1-9][0-9]*)(\ [^[:space:]]+)?$ ]] && n=${BASH_REMATCH[2]} key=${BASH_REMATCH[1]}$n || n=''
    fi
    [ -n "$n" ] || { echo "conveyor: $w $k could not be filed ($([ "$tt" = github ] && echo gh || echo "$name") ended $rc; when it was stopped at its time limit, look for the issue in $name before you file it again): ${out:0:300}" >&2; [ ${#nums[@]} = 0 ] || echo "conveyor: the ${w}s filed before it: $(printf '#%s ' "${nums[@]}")" >&2; return 1; }
    echo "$u" # at once: an ask stopped at its limit still has the link (askfiling(), foreman/lib.sh)
    [ "$p" = - ] || out=$(attachparts "$p" "$n") || { echo "conveyor: #$n is filed with the $BUILT label, but $out: attach it (conveyor.sh parts $p $n), hold it (conveyor.sh control hold $n) and take the label off" >&2; [ ${#nums[@]} = 0 ] || echo "conveyor: the parts filed and attached before it: $(printf '#%s ' "${nums[@]}")" >&2; return 1; }
    if ! locked control hold "$n" > /dev/null 2>&1; then echo "conveyor: #$n is filed, but could not be held: hold it (conveyor.sh control hold $n) unless the owner has said yes to it, and take the $BUILT label off it" >&2
    elif ! out=$(TRACKERTARGET=${TRACKERTARGET:-github} tracker_unlabel "$n" "$BUILT" "$key" 2>&1 > /dev/null); then echo "conveyor: #$n is held, but the $BUILT label could not be taken off it: take it off before you release it, as the belt skips an issue with it${out:+ (${out:0:300})}" >&2; fi
    nums+=("$n"); shift 2
  done
  if [ "$p" = - ]; then echo "conveyor: $(printf '#%s, ' "${nums[@]}" | sed 's/, $//') filed held, in the order given: release them (conveyor.sh control release <issue>) once the owner says yes"
  else echo "conveyor: $(printf '#%s, ' "${nums[@]}" | sed 's/, $//') filed held, each after the one before it, and attached to #$p as its parts: release them (conveyor.sh control release <issue>) once the owner says yes"; fi
}
newparts() { # <parent> <title> <body> [<title> <body>]...
  local p=$1 nums=() use='conveyor.sh parts <parent> --new <title> <body> <title> <body>...'
  shift
  [ $# -ge 4 ] && [ $(($# % 2)) = 0 ] || { echo "usage: $use" >&2; return 2; }
  heldissues "$use" "$p" "" "$@"
}
# <what cannot be done>: exit 1, saying it, when the project's tracker has no sub-issues. Asked before the first issue is
# filed, as the attachment comes after it.
attachable() {
  [ "$(_tracker_type)" = github ] || [ "$(_tracker_cap subissues)" != false ] \
    || { echo "conveyor: $(tracker_name) has no sub-issues, so $1" >&2; return 1; }
}
# MOCKUPCTL: a line of a mockup that draws a control, as awk reads the line after tolower(): `<button`, `<h1` to `<h6`,
# `<a`, `<select`, `<summary` or `<nav` as a whole tag name, or `role="tab"`. A line in a script counts too: a mockup
# often builds its views from template strings.
MOCKUPCTL='<(button|h[1-6]|a|select|summary|nav)([^a-z0-9_]|$)|role="tab"'
# mockupcover <mockup file> <plan, fences marked (unfenced with <mark> 1)> <body>...: the check of planissues --mockup.
# The mockup has the limits of `conveyor.sh mockup` (mockupnot(), commands/mockup.sh); a body has at most one line outside
# fenced blocks (unfenced()) that starts with `Mockup lines:`, and the plan any number outside fenced blocks that start with `Mockup not built:`, each
# read by mockupranges. Each mockup line that draws a control (MOCKUPCTL) must be in a range of one of them. Prints each
# `Mockup not built:` line of the plan when all are; else prints the first 50 lines that are not, each with its line
# number and its first 100 characters with each run of white space made one space, and the count, on stderr, and
# returns 1. Then each control drawn in an issue's `Mockup lines:` ranges must have its label on a bullet
# of that issue's `## Controls` section (mockuplabels), and a control a script draws never has: else it
# prints the first 50 that are not, each with its mockup line and issue, and the count, on stderr, and returns 1.
# A mockup or a range it refuses, or a check whose awk fails, returns 2. Nothing is filed by it. A mockup
# file `-` is read from stdin, as `conveyor.sh mockup <issue> -` reads it: the Foreman's ask sends its own file so
# (pylib/foreman/main.py ask_cmd), which reaches the build machine over ssh too.
mockupcover() { # <mockup file | -> <plan> <body>...
  [ "$1" = - ] || { mockupfile "$1" "$1" "${@:2}"; return; }
  local tmp rc=0
  tmp=$(mktemp) || { echo "conveyor: planissues: no temporary file for the mockup on stdin; nothing filed" >&2; return 2; }
  # One byte over the limit is read, so a larger mockup shows as larger without reading all of it (as mockupput).
  head -c $((MOCKUP_MAX + 1)) > "$tmp" || { rm -f "$tmp"; echo "conveyor: planissues: the mockup on stdin could not be read; nothing filed" >&2; return 2; }
  mockupfile "$tmp" "on stdin" "${@:2}" || rc=$?
  rm -f "$tmp"
  return "$rc"
}
mockupfile() { # <mockup file> <its name in a reason> <plan> <body>...: mockupcover of a file
  local mk=$1 name=${2//[[:cntrl:]]/?} plan=$3 why last k=0 n l u r ranges='' nb='' miss err rc shown=0
  local irs=()
  shift 3
  [ -f "$mk" ] && [ -r "$mk" ] || { draftpoint mockup null null "conveyor: planissues: the mockup $name is not a file that can be read; nothing filed"; return; }
  why=$(mockupnot "$mk") || { draftpoint mockup null null "conveyor: planissues: the mockup $name $why; nothing filed"; return; }
  last=$(LC_ALL=C awk 'END { print NR }' "$mk")
  for l; do
    # A `Mockup lines:` line in a fenced block is an example, not a range of the body (the Foreman's check reads it so).
    k=$((k + 1))
    u=$(unfenced 0 "" "$l") || { [ -z "$collect" ] || continue; printf -v u "$UNFENCED_WHY" "$u"; echo "conveyor: planissues: issue $k: $u Nothing filed." >&2; return 2; }
    n=$(grep -c '^Mockup lines:' <<<"$u")
    [ "$n" -le 1 ] || { draftpoint range "$k" null "conveyor: planissues: issue $k has $n lines that start with \"Mockup lines:\", not one; nothing filed" || return; continue; }
    [ "$n" = 0 ] || { r=$(mockupranges "issue $k" "$last" "$(grep -m 1 '^Mockup lines:' <<<"$u")" 2>&1) && ranges+=$r$'\n' irs[$k]=$r; } || draftpoint range "$k" null "$r" || return
  done
  while IFS=$'\t' read -r n l; do
    r=$(mockupranges "plan line $n" "$last" "$l" 2>&1) && ranges+=$r$'\n' nb+=$l$'\n' || draftpoint range null "$n" "$r" || return
  done < <(LC_ALL=C awk '/^Mockup not built:/ { printf "%d\t%s\n", NR, $0 }' <<<"$plan")
  # The ranges, a line each, reach awk through the environment: the awk of macOS refuses a newline in a -v value.
  # Its stderr goes to a file, so a failed check is named as one and not read as a list of missing lines.
  err=$(mktemp) || { draftpoint check null null "conveyor: planissues: no temporary file for the mockup check; nothing filed"; return; }
  miss=$(MOCKUP_RANGES=$ranges LC_ALL=C awk -v all="$collect" -v ctl="$MOCKUPCTL" '
    BEGIN { n = split(ENVIRON["MOCKUP_RANGES"], w, "\n"); for (i = 1; i <= n; i++) if (split(w[i], p, " ") == 2) { lo[i] = p[1] + 0; hi[i] = p[2] + 0 } }
    tolower($0) ~ ctl { for (i in lo) if (NR >= lo[i] && NR <= hi[i]) next
      if (++m <= 50 || all) { t = $0; gsub(/[[:space:]]+/, " ", t); sub(/^ /, "", t); printf "%d\t%s\n", NR, t } }
    END { print m + 0 }' "$mk" 2> "$err") || {
    rc=$? why=$(tr -s '\n\t' '  ' < "$err"); rm -f "$err"; why=${why% } why=${why:0:300}
    draftpoint check null null "conveyor: planissues: the mockup check failed: ${why:-awk exited $rc with no message}; nothing filed"
    return
  }
  rm -f "$err"
  if [ "${miss##*$'\n'}" != 0 ]; then
    if [ -n "$collect" ]; then
      while IFS=$'\t' read -r n l; do
        draftpoint uncovered null "$n" "mockup line $n: ${l:0:100}" || return
      done <<<"${miss%$'\n'*}"
    else
      while IFS=$'\t' read -r n l; do echo "conveyor: mockup line $n: ${l:0:100}" >&2; done <<<"${miss%$'\n'*}"
      echo "conveyor: planissues: ${miss##*$'\n'} line(s) of the mockup $name draw a control and are in no body's \"Mockup lines:\" range and not on the plan's \"Mockup not built:\" line; nothing filed. Add each to the \"Mockup lines:\" line of the issue that builds it, or ask the owner to put it on a \"Mockup not built:\" line of the plan" >&2
      return 1
    fi
  fi
  miss=''
  for k in "${!irs[@]}"; do
    r=$(mockuplabels "$mk" "${irs[k]}" "${!k}") || { draftpoint check "$k" null "conveyor: planissues: issue $k: ${r:-the check of the labels of its controls failed}; nothing filed" || return; continue; }
    [ -z "$r" ] || miss+=$(sed "s/^/$k"$'\t/' <<<"$r")$'\n'
  done
  [ -n "$miss" ] || { [ -n "$collect" ] || printf '%s' "$nb"; return 0; }
  # Split by hand: read with IFS=tab joins the two tabs round the empty label of a script control that has no text.
  while IFS= read -r l; do
    shown=$((shown + 1))
    [ -n "$collect" ] || [ "$shown" -le 50 ] || break
    k=${l%%$'\t'*} l=${l#*$'\t'} n=${l%%$'\t'*} l=${l#*$'\t'} u=${l##*$'\t'} l=${l%$'\t'*}
    if [ "$u" = script ]; then
      r="conveyor: mockup line $n: \"${l:0:100}\" is drawn by a script, which can change its label when it runs, so no \"## Controls\" bullet of issue $k can be shown to have it"
    else
      r="conveyor: mockup line $n: \"${l:0:100}\" is the label of no \"## Controls\" bullet of issue $k"
    fi
    if [ -n "$collect" ]; then draftpoint control "$k" "$n" "$r" || return
    else echo "$r" >&2; fi
  done <<<"${miss%$'\n'}"
  [ -z "$collect" ] || return 0
  echo "conveyor: planissues: $(grep -c . <<<"$miss") control(s) that the mockup $name draws in an issue's \"Mockup lines:\" range are the label of no \"## Controls\" bullet of that issue; nothing filed. Add to that issue's \"## Controls\" section a bullet - \"<label>\": <what it sends or changes, and what the user then sees>, or - \"<label>\": no action. Write a control that a script draws as text in the mockup" >&2
  return 1
}
# mockuplabels <mockup file> <ranges, `<a> <b>` a line each> <body>: each control that the mockup draws on a line in
# the ranges whose label no bullet of the body's `## Controls` section gives, `<line number>\t<label>\t<why>` a line
# (why `script` for a control a script draws, whose label no bullet can be shown to give, else `label`), read by
# pylib/foreman/mockup_labels.py (the HTML parser of Python, so a label is the text a browser shows); returns 1, saying
# why on stdout, when the body or the mockup cannot be read.
mockuplabels() { # <mockup file> <ranges> <body>
  local out
  out=$(printf '%s' "$3" | PYTHONPATH=${FENCES_PY%/pylib/*} python3 -S -c "$PYMOD" pylib.foreman.mockup_labels "$1" "$2" 2>&1) \
    || { printf '%s' "${out//$'\n'/; }" | cut -c1-300; return 1; }
  printf '%s' "$out"
}
# planissues <plan file> <title> <body> [<title> <body>]...: the issues of an approved plan, filed by heldissues (held,
# in the order given, each `@<k>` of a `Depends on:` line as its number), each body ending with the line
# `Plan: <plan file name> <first 12 hex of the plan's sha256>`. Before it files any issue, each item of the plan
# (PLANITEMS) must be in a body: the item's text a part of the body's with each run of white space made one space, case
# and punctuation as they are. An item whose text a bullet of `## Not filed` gives is not needed, and is printed after
# the filing. With --umbrella it then attaches the other issues to the first. On success it prints the line
# `Plan filed: <the plan's absolute path> <the same 12 hex>`: the
# Foreman's filing hook reads it in the session's transcript to know the plan is filed, the path being where this
# command, run in the project's main checkout, read the plan (pylib/foreman/filing_plan.py). A `## Not filed` bullet that names
# no item refuses the command. With an item in no body it files nothing,
# prints the first 50 of them with their plan line numbers and the count, and returns 1. A plan over 1 MiB, one that
# cannot be read or whose real path holds a control character, one the fence reader refuses or one with no item, and
# over 40 issues, return 2, nothing filed.
# With `--mockup <file>` after the plan file, the bodies must also build the mockup (mockupcover, which prints each
# `Mockup not built:` line of the plan after the filing). Without it, a plan with a line that names a `.html` file (a
# word that ends in `.html`, any case) is refused, exit 2, nothing filed: such a plan has a mockup to check.
# A body with a line outside fenced blocks that starts with `Mockup lines:` (mockuplined(), lib/issueform.sh) and no
# --mockup is refused too, exit 2: its ranges are of a mockup.
# With `--check` after the plan file and optional flags it makes each check above and each of heldissues (heldcheck()), files nothing and
# writes nothing to GitHub, and prints one line when all pass (`conveyor.sh plan preflight`, commands/plan-file.sh).
# With `--filed <n>[,<n>...]` there, fewer numbers than issues: the first issues were filed before as those numbers (a
# filing that stopped, `conveyor.sh plan file`): each check is made of all but the Chain check and the Data check
# (skipped for every body in heldcheck(), and in gh_write via ISSUEFROZEN), and only the issues after them are filed
# (heldissues' HELDDONE).
planissues() { # <plan file> [--mockup <file>] [--umbrella] [--filed <n>[,<n>...] | --check] <title> <body> [<title> <body>]...
  local f=$1 use='conveyor.sh planissues <plan-file> [--mockup <file>] [--umbrella] [--filed <n>[,<n>...] | --check] <title 1> <body 1> [<title 2> <body 2>]...' plan m bodies='' i j b s nm rp
  local kind ln t miss=0 shown=0 nf=() items=() lines=() mk='' nb='' raw=() chk='' labs=() fl=''
  local umbrella='' nums=() out
  local -A have=() named=()
  shift
  [ "${1-}" != --mockup ] || { [ $# -ge 2 ] && [ -n "$2" ] || { echo "usage: $use" >&2; return 2; }; mk=$2; shift 2; }
  [ "${1-}" != --umbrella ] || { umbrella=1; shift; }
  if [ "${1-}" = --check ]; then chk=1; shift
  elif [ "${1-}" = --filed ]; then [[ ${2-} =~ ^[1-9][0-9]*(,[1-9][0-9]*)*$ ]] || { echo "usage: $use" >&2; return 2; }; fl=$2; shift 2; fi
  [ $# -ge 2 ] && [ $# -le 80 ] && [ $(($# % 2)) = 0 ] || { echo "usage: $use (at most 40 issues)" >&2; return 2; }
  [ -z "$umbrella" ] || [ $# -ge 4 ] || { echo "usage: $use (--umbrella needs 2 to 40 issues)" >&2; return 2; }
  [ -z "$fl" ] || [ $(($(tr -cd , <<<"$fl" | wc -c) + 1)) -lt $(($# / 2)) ] || { echo "usage: $use (--filed names fewer issues than are given)" >&2; return 2; }
  [ -z "$umbrella" ] || attachable "no issue can be attached to the first; nothing filed. Run the command without --umbrella to file separate issues" || return
  nm=${f##*/} rp=$(p_realpath "$f")
  # A control character anywhere in the plan's real path (a folder name with a line break) is refused: the Plan filed:
  # line prints that path, and a line break in it would print a second line that the filing hook reads as a receipt.
  [ -f "$f" ] && [ -r "$f" ] && [[ $rp != *[[:cntrl:]]* ]] || { echo "conveyor: planissues: ${f//[[:cntrl:]]/?} is not a plan file that can be read; nothing filed" >&2; return 2; }
  s=$(wc -c < "$f") || return 1
  [ "$s" -le 1048576 ] || draftpoint size null null "conveyor: planissues: $f is over 1 MiB (1048576 bytes); nothing filed" || return
  plan=$(<"$f") || return 2
  if ! m=$(unfenced 0 "" "$plan" 1); then
    m=$(unfenced 0 "" "$plan")
    draftpoint fence null null "conveyor: planissues: the fence reader cannot read the plan $f ($m); nothing filed" || return
    heldcheck "$use" - "$@"
    return
  fi
  if [ -z "$mk" ] && t=$(LC_ALL=C grep -Eanim 1 '[^[:space:]]\.html([^A-Za-z0-9_-]|$)' <<<"$plan"); then
    draftpoint mockup null "${t%%:*}" "conveyor: planissues: plan line ${t%%:*} names an HTML file, so the plan has a mockup: give it with --mockup <file> after the plan file; nothing filed" || return;
  fi
  for ((i = 2; i <= $#; i += 2)); do
    [ -n "$mk" ] || ! mockuplined "${!i}" \
      || { draftpoint mockup "$((i / 2))" null "conveyor: planissues: issue $((i / 2)) has a \"Mockup lines:\" line, so the plan has a mockup: give it with --mockup <file> after the plan file; nothing filed" || return; }
    b=$(printf '%s' "${!i}" | LC_ALL=C tr -s '[:space:]' ' '); bodies+=$b$'\n'; raw+=("${!i}")
  done
  while IFS=$'\t' read -r kind ln t; do
    if [ "$kind" = N ]; then nf+=("$t"); lines+=("$ln"); else items+=("$ln"$'\t'"$t"); have[$t]=1; fi
  done < <(LC_ALL=C awk "$PLANITEMS" <<<"$m")
  [ ${#items[@]} -gt 0 ] || { draftpoint items null null "conveyor: planissues: the plan $f has no item (a line that starts with \"- \", \"* \" or \"<n>. \" outside a fenced block); nothing filed" || return; }
  for i in "${!nf[@]}"; do
    [ -n "${have[${nf[i]}]:-}" ] || { draftpoint notFiled null "${lines[i]}" "conveyor: planissues: plan line ${lines[i]}: the \"## Not filed\" bullet \"${nf[i]:0:300}\" names no item of the plan by its exact text; nothing filed" || return; }
    named[${nf[i]}]=1
  done
  for j in "${items[@]}"; do
    ln=${j%%$'\t'*} t=${j#*$'\t'}
    [ -z "${named[$t]:-}" ] && [[ $bodies != *"$t"* ]] || continue
    if [ -n "$collect" ]; then
      draftpoint planItem null "$ln" "This part of the plan is in no issue yet: ${t:0:300}" || return
      continue
    fi
    miss=$((miss + 1))
    [ $shown -ge 50 ] || { echo "conveyor: plan line $ln: ${t:0:300}" >&2; shown=$((shown + 1)); }
  done
  [ $miss = 0 ] || { echo "conveyor: planissues: $miss item(s) of the plan $f are in no body and not in its \"## Not filed\" section; nothing filed. Put each in the body of its issue, or ask the owner to put it in \"## Not filed\"" >&2; return 1; }
  if [ -n "$collect" ]; then
    [ -z "$mk" ] || mockupcover "$mk" "$m" "${raw[@]}" || return
    heldcheck "$use" - "$@"
    return
  fi
  [ -z "$mk" ] || nb=$(mockupcover "$mk" "$m" "${raw[@]}") || return
  if [ -n "$chk" ]; then heldcheck "$use" - "$@" || return; echo "conveyor: planissues: the plan $nm and its $(($# / 2)) issues pass each check; nothing filed"; return 0; fi
  local tmp h
  mkdir -p "$FILEDPLANS" && tmp=$(mktemp "$FILEDPLANS/.plan.XXXXXXXX") && cat "$f" > "$tmp" && chmod 600 "$tmp" \
    && h=$(p_sha256 < "$tmp") && [ ! -d "$FILEDPLANS/${h:0:12}.md" ] && mv -f "$tmp" "$FILEDPLANS/${h:0:12}.md" || {
      [ -z "${tmp:-}" ] || rm -f "$tmp"
      echo "conveyor: planissues: cannot store $nm in $FILEDPLANS; nothing filed" >&2
      return 1
    }
  m="Plan: $nm ${h:0:12}"
  local hrc=0 arc=0
  # For the writes of the issues and of their attachments. A `plan file` has both (pfparts(), commands/plan-file.sh).
  [ -n "${TRACKERTARGET:-}" ] || { local TRACKERTARGET=''; tracker_bind || { echo "conveyor: planissues: nothing filed" >&2; return 1; }; }
  [ -n "${TRACKERVIS:-}" ] || { local TRACKERVIS; tracker_visonce; }
  HELDDONE=$fl heldissues "$use" - "$m" "$@" || hrc=$?
  if [ "$hrc" = 0 ] && [ -n "$umbrella" ]; then
    for ((i = 1; i < ${#nums[@]}; i++)); do
      out=$(attachparts "${nums[0]}" "${nums[i]}") || {
        # `conveyor.sh parts` attaches on GitHub alone (attachparts()).
        if [ "$TRACKERTARGET" = github ]; then t="with conveyor.sh parts ${nums[0]} ${nums[*]:i}"
        else t="to #${nums[0]} in $(tracker_name): $(printf '#%s ' "${nums[@]:i}")"; fi
        echo "conveyor: $out. All issues were filed. Attach the remaining children ${t% }" >&2
        arc=1
        break
      }
    done
  fi
  [ "${#nums[@]}" = 0 ] || waketouch
  [ "$hrc" = 0 ] || return "$hrc"
  [ "$arc" = 0 ] || return "$arc"
  echo "Plan filed: $rp ${m##* }"
  for t in "${nf[@]}"; do echo "conveyor: not filed, as the plan's \"## Not filed\" section says (tell the owner): $t"; done
  [ -z "$nb" ] || while IFS= read -r t; do echo "conveyor: mockup not built, as the plan says (tell the owner): $t"; done <<<"$nb"
}
[[ $1 != planissues && $1 != draftissues ]] || { shift; names || exit 1; planissues "$@"; exit; }
shift
[[ ${1:-} =~ ^[1-9][0-9]*$ && ${2:-} == --new ]] && { p=$1; shift 2; names || exit 1; newparts "$p" "$@"; exit; }
[ $# -ge 2 ] && ! printf '%s\n' "$@" | grep -qvE '^[1-9][0-9]*$' || { echo "usage: conveyor.sh parts <parent> <issue>... | parts <parent> --new <title> <body> <title> <body>..." >&2; exit 2; }
p=$1; shift
for n; do [ "$n" != "$p" ] || { echo "conveyor: #$p cannot be a part of itself; nothing attached" >&2; exit 2; }; done
x=$(attachparts "$p" "$@") || { echo "conveyor: $x" >&2; exit 1; }
echo "conveyor: $(printf '#%s, ' "$@" | sed 's/, $//') attached to #$p as its parts"

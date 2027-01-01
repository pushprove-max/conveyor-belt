# SPDX-License-Identifier: Apache-2.0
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
# Keep the same line numbers and whitespace as the filing check.
plandraftitems() {
  local marked
  marked=$(unfenced 0 "" "$1" 1) || return
  LC_ALL=C awk "$PLANITEMS" <<<"$marked"
}

# Only a draft check continues after a refusal. Positions start at one, null means no single issue or line.
draftpoint() { # <kind> <issue|null> <line|null> <reason>
  if [ "${collect:-}" != 1 ]; then printf '%s\n' "$4" >&2; return 2; fi
  printf '%s' "${4#conveyor: }" | jq -Rsc --arg kind "$1" --argjson issue "$2" --argjson line "$3" '{ $kind, $issue, $line, text: . }'
}
# The form of an issue's Done-when items. Sourced by lib/slices.sh (SPLITSIZE) and lib/donewhen.sh (DONEWHEN).
# DWINLINE is the jq def dwinline, which both readers use when an issue's Done-when section gives no item: the old
# inline form. Its input is the issue's body; it gives the items as a list of strings ([] with no such line). The
# first line that starts with "Done when:" (any case) and has text after the colon is read: its text runs from the
# colon to the next empty line or heading. It is cut at each "; ", a leading "and " is dropped from each piece, and
# each piece that has text is one item.
# unfenced <inline> <quote> <text> [<mark> [<code>]]: the text without its fenced code blocks, as the one fence reader,
# pylib/fences.py, reads it (its text says which shapes it reads, and what <inline>, <quote>, <mark> and <code> do; with
# <code> 1, the readers of a slice's note, ownbodied() in lib/splithelpers.sh, and unfencedkind() in lib/followups.sh, its indented code is left out too, and with 2
# its loose read refuses nothing): each line it
# keeps, with a \n after it, and 0. A text with a shape the reader does not read (a carriage return not in a CRLF line
# end, a line that can open an HTML block, or a code fence in a quote) is refused: it prints the refusal, `line <n>: <what is there>`, and
# returns 2. With <mark> 1 (the benefit hold, BENEFIT in lib/benefit.sh) each line is kept: a line in a block gets \001
# before it and its opening fence \002, and a refusal is printed in the hold's line (HELD in pylib/fences.py). The text
# goes to the reader on stdin, never in its arguments, which any local account can read. issueform() below reads the
# body through it, as do conveyor.sh parts and the benefit hold; the Foreman's filing checks (pylib/foreman/) run the
# same reader in-process.
FENCES_PY=$(cd "${BASH_SOURCE[0]%/*}/../pylib" && pwd -P)/fences.py || return 1
# Each CRLF line end is read as LF first, the last line's too (a command substitution that read a body file took its LF
# and left its CR), as GitHub reads it; a CR anywhere else is refused.
unfenced() {
  local t=${3//$'\r\n'/$'\n'} run=(python3 -I -S "$FENCES_PY")
  if [ -n "${CONVEYOR_STDB_SOCK:-}" ] && [ -z "${CONVEYOR_STDB_DIRECT:-}" ] && type -t stdbrpc >/dev/null; then
    run=(stdbrpc fences "$CONVEYOR_STDB_SOCK" "${#run[@]}" "${run[@]}" /)
  fi
  "${run[@]}" "$1" "$2" "${4:-0}" "${5:-0}" <<<"${t%$'\r'}"
}
# <body>: exit 0 when the body has a line that starts with `Mockup lines:` outside fenced blocks, as planissues reads
# its ranges (mockupfile(), commands/parts.sh): a line in a fenced block is an example. Exit 1 when it has none, or when
# the fence reader refuses the body (planissues refuses that body itself, heldcheck()).
mockuplined() { mockupline "$1" > /dev/null; }
# <body>: prints the first such line (mockuplined()), whose ranges planissues reads; exit 1 with none.
mockupline() { local u; u=$(unfenced 0 "" "$1") && grep -m 1 '^Mockup lines:' <<<"$u"; }
# mockupranges <where> <last line of the mockup> <line>: the ranges of a `Mockup lines:` or `Mockup not built:` line,
# `<a> <b>` a line each. The text after the first `:` is a list, comma-separated, of `M<a>-<b>` (`-` or `–`) or `M<a>`
# (a to a), blanks around each allowed. Any other text, an empty item, an a below 1, a b below a or a b past the
# mockup's last line refuse it, naming <where> and the line, with exit 2. planissues (commands/parts.sh) reads each
# range by it, and the plan list's batch (pfuiranges(), commands/plan-file.sh) for the Board's Mockup control map.
mockupranges() { # <where> <last line of the mockup> <line>
  local t=${3#*:} r a b out='' rs=()
  [[ $t =~ [^[:space:]] ]] && ! [[ $t =~ ,[[:space:]]*$ ]] && IFS=, read -ra rs <<<"$t" \
    || { echo "conveyor: planissues: $1: \"${3:0:300}\" is not a comma-separated list of M<a>-<b> or M<a>; nothing filed" >&2; return 2; }
  for r in "${rs[@]}"; do
    r=${r#"${r%%[![:space:]]*}"} r=${r%"${r##*[![:space:]]}"}
    if [[ $r =~ ^M([0-9]{1,9})$ ]]; then a=${BASH_REMATCH[1]} b=$a
    elif [[ $r =~ ^M([0-9]{1,9})(-|–)([0-9]{1,9})$ ]]; then a=${BASH_REMATCH[1]} b=${BASH_REMATCH[3]}
    else echo "conveyor: planissues: $1: \"${3:0:300}\": \"${r:0:100}\" is not M<a>-<b> or M<a>; nothing filed" >&2; return 2; fi
    a=$((10#$a)) b=$((10#$b))
    [ "$a" -ge 1 ] && [ "$b" -ge "$a" ] && [ "$b" -le "$2" ] \
      || { echo "conveyor: planissues: $1: \"${3:0:300}\": the range ${r:0:100} is not within lines 1 to $2 of the mockup, first line first; nothing filed" >&2; return 2; }
    out+="$a $b"$'\n'
  done
  printf '%s' "$out"
}
# UNFENCED_WHY: the refusal of a body the fence reader does not read; %s is unfenced's refusal, which names the line.
# Its Python twin, for the filing checks, is pylib/foreman/common.py UNFENCED_WHY.
UNFENCED_WHY='Not run: the fence reader cannot read this body (%s), so its sections could not be checked. Change that line and file it again.'
# planlabels <k> <body of issue k, fenced blocks out>: the labels its `Labels:` line (after any indent) asks for,
# as `<type label or empty><TAB><area label or empty>`; nothing with no such line. The line is a comma-separated list
# of the pack's type label (TYPE) and one area label (the pack's areaPrefix, AREA, and more text with no white space
# or comma), each at most once. A second such line, an empty item or any other label refuses it, naming the line,
# exit 2: a plan's issue is a feature unless its body asks for the type label (bug: every one was filed as a bug).
# Read for a plan's issues (heldcheck(), commands/parts.sh) and a Foreman order (cardnew(), lib/testaction.sh).
planlabels() { # <k> <body>
  local l n x ty='' a='' xs=() ls=()
  mapfile -t ls < <(grep '^[[:space:]]*Labels:' <<<"$2")
  n=${#ls[@]}
  if [ "$n" -gt 1 ]; then
    printf -v l '"%.200s", ' "${ls[@]%$'\r'}"
    echo "conveyor: issue $1 has $n lines that start with \"Labels:\", not one: ${l%, }; keep one; nothing filed" >&2; return 2
  fi
  [ "$n" = 1 ] || return 0
  l=$(grep -m 1 '^[[:space:]]*Labels:' <<<"$2"); l=${l%$'\r'}
  [[ $l =~ ,[[:space:]]*$ ]] || IFS=, read -ra xs <<<"${l#*:}"
  [ ${#xs[@]} -gt 0 ] || xs=('')
  for x in "${xs[@]}"; do
    x=${x#"${x%%[![:space:]]*}"} x=${x%"${x##*[![:space:]]}"}
    if [ -z "$ty" ] && [ "$x" = "$TYPE" ]; then ty=$x
    elif [ -z "$a" ] && [ -n "$AREA" ] && [[ $x == "$AREA"?* && $x != *[[:space:][:cntrl:],]* ]]; then a=$x
    else echo "conveyor: issue $1: the line \"${l:0:200}\" is not a comma-separated list of the type label $TYPE and one area label that starts with $AREA, each at most once: write it so; nothing filed" >&2; return 2; fi
  done
  printf '%s\t%s\n' "$ty" "$a"
}
# fixbody <body, fenced blocks out (unfenced() above)>: exit 0 when the body is a fix issue's, 3 when it is not, by the
# reader of the Foreman's filing checks and `conveyor.sh foreman check-issue` (filing_cause.issue_no_cause): it has a
# `## What happens now` section (common.has_heading). Any other exit is a failure. The text goes on stdin.
fixbody() { # <body, fenced blocks out>
  printf '%s' "$1" | PYTHONPATH=${FENCES_PY%/pylib/*} python3 -S -c 'import sys
if sys.path[:1] == [""]: del sys.path[0]
from pylib.foreman import common
sys.exit(0 if common.has_heading(sys.stdin.read(), "What happens now") else 3)'
}
# shellcheck disable=SC2034 # DWINLINE is read by SPLITSIZE (lib/slices.sh) and DONEWHEN (lib/donewhen.sh)
DWINLINE='def dwinline: [splits("\r?\n")] as $l
    | ([range($l | length) | select($l[.] | test("^\\s*Done when:\\s*\\S"; "i"))] | first) as $i
    | if $i == null then [] else
        [($l[$i] | sub("^\\s*Done when:\\s*"; ""; "i")),
         ($l[($i + 1):] | (map(test("^\\s*$|^\\s*#{1,6}\\s")) | index(true)) as $e | if $e == null then . else .[:$e] end | .[])]
        | join(" ") | [splits("; ")] | map(sub("^\\s+"; "") | sub("^and\\s+"; "") | sub("\\s+$"; "")) | map(select(length > 0)) end;'
# DWSECT is the jq defs dwhead, true of a "#" or "##" Done-when heading line; dwheads($t), the line numbers (from 1) of
# each such line of the text $t; dwat($l; $atend), the index of the first (else the last) such line of the lines $l
# (null with none); sectto($t; $atend; $end), the lines of the first (else the last) Done-when section of $t up to the
# next line that matches the regex $end (null with none); sect($t; $atend), that section up to the next "#" or "##"
# line; bulletpos($s), the bullets of the lines $s at their least indent as {at, i, m, t} (line index, indent, marker,
# text); bulletsof($s), their texts (a bullet indented more is part of an item); and dwbullets($t), bulletsof that first
# section, [] with none. DONEWHEN (lib/donewhen.sh) reads an issue's items and a reply's D<n> lines by them, and
# issueform() below reads by them what DONEWHEN would.
# The Foreman's filing checks read by their Python twins, with issueform's texts below (pylib/foreman/filing_donewhen.py).
# shellcheck disable=SC2034 # DWSECT is read by DWITEMS (lib/donewhen.sh)
DWSECT='def dwhead: test("^#{1,2}\\s+Done when\\s*$"; "i");
  def dwheads($t): [$t | splits("\r?\n")] as $l | [range($l | length) | select($l[.] | dwhead) | . + 1];
  def dwat($l; $atend): [range($l | length) | select($l[.] | dwhead)] | if $atend then last else first end;
  def sectto($t; $atend; $end): [$t | splits("\r?\n")] as $l | dwat($l; $atend) as $i
    | if $i == null then null else $l[($i + 1):] | (map(test($end)) | index(true)) as $e | if $e == null then . else .[:$e] end end;
  def sect($t; $atend): sectto($t; $atend; "^#{1,2}\\s");
  def bulletpos($s): [$s | to_entries[] | {at: .key} + (.value | capture("^(?<i>\\s*)(?<m>[-*+])\\s+(?<t>\\S.*?)\\s*$"))]
    | (map(.i | length) | min // 0) as $min
    | map(select((.i | length) == $min));
  def bulletsof($s): bulletpos($s) | map(.t);
  def dwbullets($t): bulletsof(sect($t; false) // []);'
# Strict allowlist for Conveyor-owned full-suite certification Done-when items (verified by Conveyor's out-of-sandbox
# Test and Push-check stages). Shared by lib/donewhen.sh (DWITEMS) and lib/slices.sh (SPLITREAD, splitprompt).
DWPASSRE='(?:pass(?:es|ing)?(?:\s+(?:cleanly|without\s+errors?|with\s+(?:no|zero)\s+(?:errors?|failures?)|with\s+exit\s+(?:code\s+)?0|\(exit\s+(?:code\s+)?0\)|cleanly\s+\(exit\s+(?:code\s+)?0\)))?|exits?\s+(?:with\s+)?(?:code\s+)?0|returns?\s+0|succeeds?|succeed|(?:is|remains?|stays?)\s+green|green|(?:runs?|completes?)\s+cleanly|runs?\s+and\s+pass(?:es)?)'
# shellcheck disable=SC2034 # DWFULLSUITE is read by DWITEMS (lib/donewhen.sh) and slices (lib/slices.sh)
DWFULLSUITE='def normcmd: gsub("^\\s+|\\s+$"; "") | gsub("\\s+"; " ") | sub("^(?:bash|sh)\\s+(?=[^-])"; "") | sub("^\\./"; "");
  def fullsuitecmd($cmds): normcmd as $c
    | ($c != "")
    and ($c | test("[;&|<>`$\\r\\n]|(^|/)\\.\\.(/|$)") | not)
    and (any($cmds[]; . as $p | ($p | IN("true", "false", ":") | not)
           and ($c == $p or $c == ($p + " --full") or $c == ($p + " --all")))
         or ($c | test("^(?:[A-Za-z0-9_.-]+/)*(?:local-checks\\.sh\\s+--(?:full|all)|(?:push|ci)-checks?\\.sh(?:\\s+--(?:full|all))?|(?:test-full|full-checks?)\\.sh)$"))
         or ($c | test("^(?:npm|pnpm|yarn|bun)\\s+(?:run\\s+)?(?:test:full|check:full|ci:full|full-checks?)$"))
         or ($c | test("^make\\s+(?:test-full|full-test|check-full|full-check)$")));
  def fullsuiteitem($cmds): gsub("^\\s+|\\s+$"; "")
    | sub("^\\*{0,2}[A-Za-z][A-Za-z0-9 _-]{0,40}\\*{0,2}:\\*{0,2}\\s+"; "")
    | sub("^(?:running|run|the\\s+(?:full(?:[- ]suite)?|repo|repository|certification|push)\\s+(?:check|checks|suite|test\\s+suite|command))\\s+"; ""; "i")
    | sub("[.!]+$"; "")
    | if startswith("`") then
        (capture("^`(?<cmd>[^`]+)`(?:\\s+(?<tail>.+))?$") // null) as $m
        | $m != null and (($m.tail // "") == "" or ($m.tail | gsub("^\\s+|\\s+$"; "") | test("^'"${DWPASSRE//\\/\\\\}"'$"; "i"))) and ($m.cmd | fullsuitecmd($cmds))
      elif fullsuitecmd($cmds) then true
      else
        (capture("^(?<cmd>.+?)\\s+(?<tail>'"${DWPASSRE//\\/\\\\}"')$"; "i") // null) as $m
        | $m != null and ($m.cmd | fullsuitecmd($cmds))
      end;
  def dwfullsuite: ($ARGS.named.fullcmds // []) as $cmds | [range(length) as $i | select(.[$i] | fullsuiteitem($cmds)) | $i + 1];'
# Default capture widths of conveyor.sh shots (SHOTS_WIDTHS in commands/shots.sh), shared by prompt constants so
# planners and UI briefs do not drift from the default capture set.
# shellcheck disable=SC2034 # read by lib/slices.sh, lib/suiteplan.sh and lib/mockup.sh
DWSHOTWIDTHS='1280px, 660px, 390px'
# Shared Done-when verifiability rule for planners (SPLITASKDONE in lib/slices.sh, SPASK in lib/suiteplan.sh).
# shellcheck disable=SC2034 # read by lib/slices.sh and lib/suiteplan.sh
DWSANDBOXRULE="Do not write Done-when items that require host-only or sandbox-blocked runners (such as \`systemd-run --user\` or full-suite chains that cannot run in the card sandbox). For UI checks, \`conveyor.sh shots\` captures only $DWSHOTWIDTHS; do not require uncaptured viewport widths unless the issue explicitly defines a custom check command."
# Shared sandbox-blocked-runner reporting rule for builders (header() and DWFIX in lib/prompts.sh).
# shellcheck disable=SC2034 # read by lib/prompts.sh
DWSANDBOXBLOCK='If only the sandbox blocks the runner (such as `systemd-run --user`) and Conveyor will run that test outside it, inspect the changed code and test assertions.
If they support the test-passing item, report `D<n> met: [likely] <test file:case> (sandbox blocked runner, pending Conveyor Test)`. Actual failures and unmet requirements stay `not met`.'
# Full-suite certification commands from the project pack (test.full, test.main, test.wholeCommands, and test.command
# when distinct from test.changed and test.checkCommand), normalized as a JSON array for DWFULLSUITE. Fails with
# packget's diagnostic on stderr when the pack cannot be read.
fullsuitecmds() {
  local tf='' tm='' tc='' tg='' tk='' tw='[]'
  packget test.full tf test.main tm test.command tc test.changed tg test.checkCommand tk test.wholeCommands tw || return 1
  jq -cn --arg tf "$tf" --arg tm "$tm" --arg tc "$tc" --arg tg "$tg" --arg tk "$tk" --argjson tw "${tw:-[]}" "$DWFULLSUITE"'
    ($tg | normcmd) as $chg | ($tk | normcmd) as $chk
    | ([$tf, $tm, (if ($tc | normcmd) != "" and ($tc | normcmd) != $chg and ($tc | normcmd) != $chk then $tc else empty end)]
       + (if ($tw | type) == "array" then [$tw[] | strings] else [] end))
    | map(normcmd | select(. != "" and (IN("true", "false", ":") | not))) | unique'
}
# The text issueform() prints when an issue's body has no Done-when section with an item (gh_write(), lib/issues.sh).
ISSUEFORM_WHY='Not run: each issue you file needs one "## Done when" section: the line "## Done when" at the start of a line, then one bullet "- <the behavior a user or caller sees>" for each item, with no heading or bullet in a fenced code block among them. Add the section and file it again.'
# The text issueform() prints when the body has more than one Done-when heading; <lines> becomes their line numbers.
ISSUEFORM_TWICE='Not run: this issue has more than one "Done when" heading, at lines <lines> of its body (a heading in a fenced code block counts too when it is before the section or before one of its bullets). Keep one "## Done when" section with all its bullets, take out each other "Done when" heading and file it again.'
# The text issueform() prints when a fenced line in the one Done-when section changes its items; <line> becomes the
# line number of the first such line.
ISSUEFORM_FENCED='Not run: line <line> of this issue'"'"'s body is in a fenced code block in its "## Done when" section and changes the items read from that section: a "#" or "##" line in a code block ends the section, and a bullet in a code block is read as an item. Move the code block out of the section and file it again.'
# issueform <body> [<main> [<part> <parts>]]: 0 when the body has a line "## Done when" (any case, at the start of the line; an indented, bold
# or "###" one does not pass) followed, before the next heading, by a line "- <text>", and DONEWHEN (lib/donewhen.sh)
# reads at least one item there, before that heading. Text in a fenced code block is
# not read, a list item's block too, as the Foreman's filing hook takes them out (unfenced() above, pylib/fences.py),
# so a quoted example of a section does not pass. A body with a second unfenced "# Done when" or "## Done when" line,
# or with a fenced one before the first unfenced one or before one of its bullets, does not pass: the Done-when check
# of a card's reply reads only the first such line, fenced or not, up to the next "#" or "##" line, fenced too
# (DONEWHEN, lib/donewhen.sh), and keeps only its bullets at the least indent. A fenced one after the last bullet of
# the section hides no bullet and passes, and so does a fenced bullet indented more than the section's own. A body
# with one Done-when heading whose section has a fenced "#" or "##" line before a bullet, or a fenced bullet at the
# indent of the section's own bullets, does not pass: DONEWHEN ends the section at that line, or reads that bullet as an item.
# With one Done-when heading, a bullet after a "###" (or deeper) heading that follows the fenced line is no item of the
# section, so that body passes when DONEWHEN reads the section's own bullets. A CRLF
# body is read as LF. It prints ISSUEFORM_TWICE with the line numbers of each Done-when heading, fenced too, and
# returns 1; with one heading, ISSUEFORM_FENCED with the line number of the first such fenced line, and returns 1. A
# body the fence reader refuses prints UNFENCED_WHY (above), which names the line, and returns 1.
# Otherwise prints ISSUEFORM_WHY and returns 1. With <main> (gh_write() gives MAIN), a body that passes
# must pass the Data check in that checkout too (issuedata() below, with <part> of <parts>, 0 and 0 when not given).
issueform() { # <body> [<main> [<part> <parts>]]
  local b twice dw=$DWSECT'dwheads(.)' sect u own got mine at
  b=${1//$'\r\n'/$'\n'}; b=${b%$'\r'} # unfenced() refuses a CR
  # The Done-when headings, by DONEWHEN's own rule (DWSECT's dwhead): its whitespace is jq's. Bug: an awk copy read a
  # no-break space as no space, so a second "## Done when<no-break space>" heading passed, and DONEWHEN read the first
  # section alone.
  twice=$(jq -Rsr "$dw"' | select(length > 1) | map(tostring) | join(", ")' <<<"$b") || { printf '%s\n' "$ISSUEFORM_WHY"; return 1; }
  # The bullets DONEWHEN reads, read by its own rule (DWSECT): its whitespace is jq's, a no-break space among it, which
  # an awk copy of the rule did not read as a space. Bug: a fenced "-<no-break space>text" passed here and was an item there.
  sect=$DWSECT'dwbullets(.)'
  # The body with its fenced text out, read once, its own last line breaks kept (the x). A body the fence reader
  # refuses does not pass: it prints UNFENCED_WHY, which names the line.
  # shellcheck disable=SC2059 # UNFENCED_WHY is the format, with one %s
  u=$(unfenced 0 "" "$b" && printf x) || { printf "$UNFENCED_WHY"'\n' "$u"; return 1; }
  u=${u%x}
  # DONEWHEN must read the same bullets with the fenced text taken out as with it in: a fenced heading that it reads in
  # place of the section, or a fenced "#" or "##" line (a "## Example", a shell comment) that ends the section before
  # a bullet, changes them. With a second heading that is the cause, and a second heading that is not fenced is
  # refused too; with one heading the section has no bullet DONEWHEN reads as it is. Bug: the section with the fenced
  # text out ran past a "###" line, so a fenced "## Example" after the last bullet, then "### Notes" and a bullet, was
  # refused though DONEWHEN read the section's one bullet: that is passed when DONEWHEN reads the bullets of the
  # section as the awk below ends it, at any heading (own). That reading is for one heading alone: with a second one,
  # DONEWHEN may read a fenced section in place of the real one, and its bullets matched the real one's up to its
  # "###" line. Bug: `~~~`, a fenced "## Done when" section with `- x`, `~~~`, then the real one with `- x`, "### Notes"
  # and `- y` passed, and DONEWHEN read the fenced section.
  if [ -n "$twice" ] && [ "$(printf '%s' "$u" | jq -Rs "$dw"' | length')" -gt 1 ]; then
    printf '%s\n' "${ISSUEFORM_TWICE//<lines>/$twice}"; return 1
  fi
  own=$DWSECT'bulletsof(sectto(.; false; "^[ \\t]*#+([ \\t]|$)") // [])'
  got=$(jq -Rsc "$sect" <<<"$b")
  mine=$(printf '%s' "$u" | jq -Rsc "$own")
  if [ "$got" != "$(printf '%s' "$u" | jq -Rsc "$sect")" ] && { [ -n "$twice" ] || [ "$got" != "$mine" ]; }; then
    if [ -n "$twice" ]; then printf '%s\n' "${ISSUEFORM_TWICE//<lines>/$twice}"; return 1; fi
    # With one heading, the first line of DONEWHEN's section, its ending line too, that is fenced (marked by the fence
    # reader) and is a "#" or "##" line or a bullet at the section's least indent. Bug: the refusal named no line and
    # said to add the section the body has. None (the heading itself is fenced: there is no section): ISSUEFORM_WHY.
    # The body goes to jq by a file, never as an argument: another account on the host can read a process's arguments.
    at=$(unfenced 0 "" "$b" 1 | jq -Rsr --rawfile b <(printf '%s' "$b") "$DWSECT"'[$b | splits("\r?\n")] as $l | [splits("\n")] as $f
      | def fenced: ($f[.] // "") | test("^[\u0001\u0002]");
      dwat($l; false) as $i
      | if $i == null or ($i | fenced) then empty else
          [range($i + 1; [$i + 2 + (sect($b; false) | length), ($l | length)] | min)] as $r
          | ([$r[] | $l[.] | capture("^(?<i>\\s*)[-*+]\\s+\\S") | .i | length] | min) as $min
          | first($r[] | select(fenced and ($l[.] | test("^#{1,2}\\s") or ((capture("^(?<i>\\s*)[-*+]\\s+\\S") | .i | length) // -1) == $min))) + 1
        end')
    if [ -n "$at" ]; then printf '%s\n' "${ISSUEFORM_FENCED//<line>/$at}"; else printf '%s\n' "$ISSUEFORM_WHY"; fi
    return 1
  fi
  # The awk reads its input to the end: an exit at the first bullet closed the pipe, and with pipefail (the filing hook,
  # gh_write) the writer's SIGPIPE on a long body made a good body fail at random. DONEWHEN's rule must read an item
  # too, in its own section (got) and in the section as the awk ends it, at any heading (mine). Bugs: a
  # `- <no-break space>` bullet, then "##<no-break space>Notes" and `- y`, passed: the awk counted the no-break space
  # bullet as text (stopping there), while DONEWHEN dropped it, ended the section at the Notes heading and read no item.
  # With "### Notes" in place of that heading, it passed too: the awk counted the no-break space bullet as text, and
  # DONEWHEN read no item of the section's own, only `- y` after the "###" line.
  [ "$got" != "[]" ] && [ "$mine" != "[]" ] && printf '%s' "$u" | awk '
    ok { next }
    { l = $0; sub(/\r$/, "", l) }
    tolower(l) ~ /^##[ \t]+done when[ \t]*$/ { s = 1; next }
    l ~ /^[ \t]*#+([ \t]|$)/ { s = 0; next }
    s && l ~ /^[ \t]*-[ \t]+[^ \t]/ { ok = 1 }
    END { exit !ok }' || { printf '%s\n' "$ISSUEFORM_WHY"; return 1; }
  [ $# -lt 2 ] || issuedata "$b" "$2" "${3:-0}" "${4:-0}"
}
# issuedata <body> <main> <part> <parts>: issueform()'s Data check (pylib/foreman/filing_data.py, the one the
# Foreman's filing checks run): a body with a `Mockup lines:` line or a `## Controls` section names in a `## Data`
# section what writes each piece of data in a real run, a file git tracks in the checkout <main> and a function in it, an issue, or in a
# filing of <parts> bodies (<part> is this one's place, from 1) another part. 0 when it passes; else prints the refusal
# (the check's own text, which names the bullet, and <main> with REPO for a missing file or function) on one line and returns 1. The body goes on stdin. heldcheck()
# (commands/parts.sh) runs it on its own, after the mockup Controls check, as the Foreman's checks order the two.
issuedata() {
  local w p=() run=(python3 -S -c "$PYMOD" pylib.foreman.filing_data)
  [ -z "${REPO:-}" ] || p=(--project "$REPO")
  if [ -n "${CONVEYOR_STDB_SOCK:-}" ] && [ -z "${CONVEYOR_STDB_DIRECT:-}" ] && type -t stdbrpc >/dev/null; then
    run=(stdbrpc filing_data "$CONVEYOR_STDB_SOCK" "${#run[@]}" "${run[@]}")
  fi
  w=$(printf '%s' "$1" | PYTHONPATH=${FENCES_PY%/pylib/*} "${run[@]}" "$2" "$3" "$4" "${p[@]}" 2>&1) && return 0
  printf '%s\n' "${w//$'\n'/; }"; return 1
}
# pluginissue <owner/name | -> <text file>: the path check of an issue gh_write() files (pylib/foreman/plugin_issue.py,
# the one check the Foreman's filings run too). In a project that runs Conveyor and is not the plugin's repository, an
# issue whose text (the write's every argument and body file, in <text file>) names a tracked file of the plugin, by a
# path with a folder in it, that MAIN's checkout does not have is about Conveyor itself: refused, said with the path on stderr and on the engine's own
# stderr (LOGFD, its log), and returns 1. <owner/name> is the write's --repo, - for the repository of MAIN's remote; in
# the plugin's own repository nothing is refused. The plugin's files and its plugin.json are read from the engine
# install HERE is in (an install or a checkout, a git checkout of its own), not from the Python it runs: a card's copy
# of its commit's engine (cardload(), lib/install.sh) has no .git and no plugin.json. A check that cannot be made
# refuses too, saying why.
pluginissue() {
  local w rc
  w=$(PYTHONPATH=${FENCES_PY%/pylib/*} python3 -S -c "$PYMOD" pylib.foreman.plugin_issue "$1" "$MAIN" "${HERE%/*}" 2>&1 < "$2"); rc=$?
  case $rc in
    0) return 0 ;;
    1) w="conveyor: not filed: the issue names $w, a file of the Conveyor plugin that this project's checkout does not have, so it is about Conveyor itself. It goes to the plugin's repository as a Plugin problem, not into this project's issues" ;;
    *) w="conveyor: not filed: the check whether the issue is about Conveyor itself could not be made (exit $rc): ${w//$'\n'/; }" ;;
  esac
  printf '%s\n' "$w" >&2; [ -z "${LOGFD:-}" ] || printf '%s\n' "$w" >&"$LOGFD"; return 1
}
# The Foreman's model check of an issue it files in a host project (`conveyor.sh plugin-issue --judge`; judge(),
# pylib/foreman/plugin_issue.py, reads the answer, which must hold exactly one line `conveyor: <reason>` or
# `project: <reason>`; its other lines, a warning too, are not read).
PLUGINJUDGE_TIMEOUT=30
PLUGINJUDGEASK='An issue is about to be filed in a project that runs Conveyor, a plugin that turns issues into commits.
Decide whether the issue is about Conveyor itself (its engine, Foreman, hooks, Board or lane commands), which belongs in
the plugin'"'"'s own repository, or about the project'"'"'s own code, its Conveyor pack (.conveyor/) or its own scripts.
Answer with one line and nothing else: "conveyor: <one sentence why>" or "project: <one sentence why>". The issue follows.'
# pluginjudge < <the issue's title and body>: the judge's seat's answer, from a call of PLUGINJUDGE_TIMEOUT seconds with
# no tools (askmodel(), lib/askmodel.sh, on the reviewer's route, as pitfallrule() runs it), printed whole; fails with why
# on stdout when the call failed or gave no answer.
pluginjudge() {
  local s effort=medium d rc t
  t=$(cat) || return 1
  s=$(SEATCARD='' seat judge 2>/dev/null) && jqget "$s" effort effort || effort=medium
  d=$(mktemp -d) || { echo "no folder for the judge call"; return 1; }
  s=$(SEATCARD='' PROXY_ROLE=reviewer ASKSEAT=judge ASKSPEND=filing askmodel "$d" "$PLUGINJUDGE_TIMEOUT" "$effort" "" "$PLUGINJUDGEASK"$'\n\n'"$t"); rc=$?
  if [ "$rc" = 0 ] && [ -z "$s" ] && [ -s "$d/answer" ]; then cat "$d/answer"; rm -rf "$d"; return 0; fi
  rm -rf "$d"; echo "the judge call failed (${s:-exit $rc; 124 is the ${PLUGINJUDGE_TIMEOUT}s limit})"; return 1
}
# <title name> <body name> <title> <body> <tail> [<n>...]: an issue as heldissues() (commands/parts.sh) gives it to
# gh_write(), into the two variables: its title cut at 200 characters; its body with each `@<k>` of a `Depends on:`
# line as #<the k-th n> (the issues filed before it), then the tail after a blank line (none when the tail is empty).
# The one form of a filed issue, which the preview of a plan's batch (planbatch(), lib/planrun.sh) and `plan file
# --found` (pfclaim(), commands/plan-file.sh) read too; gh_write() then names its folders (ghnamed(), lib/issues.sh).
heldform() {
  local hf_l hf_k hf_r hf_o='' hf_n=("${@:6}")
  while IFS= read -r hf_l; do
    # Each `@<digits>` is read whole: `@<k>` with k from 1 to the count of numbers given becomes its number, any other
    # stays as it is. Bug: `@1` was replaced inside `@10` when only @1 had a number, so `@10` became `#<n>0`.
    if [[ $hf_l =~ ^[[:space:]]*Depends\ on: ]]; then
      hf_r=''
      while [[ $hf_l =~ @([0-9]+) ]]; do
        hf_k=${BASH_REMATCH[1]} hf_r+=${hf_l%%"${BASH_REMATCH[0]}"*}; hf_l=${hf_l#*"${BASH_REMATCH[0]}"}
        if [[ $hf_k =~ ^[1-9][0-9]{0,5}$ ]] && ((hf_k <= ${#hf_n[@]})); then hf_r+="#${hf_n[hf_k - 1]}"; else hf_r+=@$hf_k; fi
      done
      hf_l=$hf_r$hf_l
    fi
    hf_o+=$hf_l$'\n'
  done <<<"$4"
  hf_o=${hf_o%$'\n'}
  [ -z "$5" ] || hf_o+=$'\n\n'"$5"
  printf -v "$1" '%s' "${3:0:200}"
  printf -v "$2" '%s' "$hf_o"
}
# Shared pre-edit plan heading allowlist and section parser (guards/plan-before-edit.sh and planreuse()/reviewseen()).
# A heading counts only on its own line outside a code fence and a quote; a level-1 or level-2 heading ends a section.
# A required heading may carry a leading number (`## 1. Design`) and a trailing colon (`## Cause:`).
# Refuses unparseable Markdown (unfenced()) and duplicate required headings, naming the line in PLAN_ERR (exit 2).
# Populates caller associative arrays PLAN_AT (<section> -> 1-based line) and PLAN_BODY (<section> -> lines; keeps
# unfenced()'s \001/\002 markers when <keepmarks> is 1, else strips them). Review reads only Reuse and joins
# repeated sections in plan order. The pre-edit guard checks the whole plan and rejects duplicates.
PLAN_HEAD_RE='^ {0,3}##?([[:space:]]|$)'
PLAN_NEED_RE='^ {0,3}##[[:space:]]+([0-9]+\.[[:space:]]+)?(Cause|Design|Invariants|Reuse|Tests):?[[:space:]]*$'
PLAN_MAX_BYTES=65536
PLAN_REUSE_MAX=1500
plansections() { # <text> [<only section>] [<keepmarks: 0|1>]
  local marked line sec='' ln=0 only=${2:-} marks=${3:-0} err
  PLAN_AT=() PLAN_BODY=() PLAN_ERR=''
  if ! marked=$(unfenced 0 '' "$1" 1); then
    err=$(unfenced 0 '' "$1")
    PLAN_ERR="cannot be read: ${err:-invalid markdown}"
    return 2
  fi
  while IFS= read -r line; do
    ln=$((ln + 1))
    case $line in
      $'\002'*) [ "$marks" = 1 ] || line=${line#$'\002'} ;;
      $'\001'*) [ "$marks" = 1 ] || line=${line#$'\001'} ;;
      *)
        if [[ $line =~ $PLAN_HEAD_RE ]]; then
          sec=''
          if [[ $line =~ $PLAN_NEED_RE ]] && { [ -z "$only" ] || [ "${BASH_REMATCH[2]}" = "$only" ]; }; then
            sec=${BASH_REMATCH[2]}
            if [ -n "${PLAN_AT[$sec]:-}" ]; then
              [ "$only" = Reuse ] && continue
              PLAN_ERR="line $ln: a second '## $sec' heading (the first is on line ${PLAN_AT[$sec]}); keep one of each."
              return 2
            fi
            PLAN_AT[$sec]=$ln PLAN_BODY[$sec]=''
          fi
          continue
        fi ;;
    esac
    [ -n "$sec" ] || continue
    PLAN_BODY[$sec]+=$line$'\n'
  done <<<"$marked"
  return 0
}
# Safe bounded reader for <worktree>.briefs/plan (planreuse()): rejects unsafe worktree path components, opens the
# briefs directory and plan file with O_NOFOLLOW|O_NONBLOCK so symlinks are never followed and FIFOs never block,
# verifies the open fd is a regular file matching lstat and inside realpath(briefs), bounds size to PLAN_MAX_BYTES
# before and during reading, and validates UTF-8. Exit 0 with text on stdout; exit 3 when absent; exit 2 with an
# explicit unsafe-plan diagnostic on stdout (never printing the briefs path).
planread() { # <worktree>
  python3 -I -S - "$1" "$PLAN_MAX_BYTES" <<'PYEOF'
import errno, os, stat, sys
wt, max_bytes = sys.argv[1], int(sys.argv[2])
def fail(msg):
    sys.stdout.write("unsafe build plan: " + msg + "\n")
    sys.exit(2)
if not wt or "\x00" in wt or "\n" in wt or "\r" in wt or wt.endswith("/") or wt == "." or wt.endswith("/."):
    fail("invalid worktree path")
if ".." in wt.split("/"):
    fail("path contains unsafe parent component '..'")
briefs = wt + ".briefs"
dflags = os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0)
fflags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0)
dir_fd = fd = -1
try:
    try:
        dir_fd = os.open(briefs, dflags)
    except FileNotFoundError:
        sys.exit(3)
    except OSError as e:
        if e.errno in (errno.ELOOP, errno.ENOTDIR): fail("briefs folder is a symlink or not a directory")
        fail("cannot open briefs folder safely (%s)" % (e.strerror or e.errno))
    dst = os.fstat(dir_fd)
    if not stat.S_ISDIR(dst.st_mode): fail("briefs path is not a directory")
    try:
        dlst = os.lstat(briefs)
    except OSError as e:
        fail("briefs folder changed after open (%s)" % (e.strerror or e.errno))
    if stat.S_ISLNK(dlst.st_mode) or (dst.st_dev, dst.st_ino) != (dlst.st_dev, dlst.st_ino):
        fail("briefs folder is a symlink or changed after open")
    try:
        fd = os.open("plan", fflags, dir_fd=dir_fd)
    except FileNotFoundError:
        sys.exit(3)
    except OSError as e:
        if e.errno == errno.ELOOP: fail("plan file is a symlink")
        fail("cannot open plan file safely (%s)" % (e.strerror or e.errno))
    st = os.fstat(fd)
    if stat.S_ISFIFO(st.st_mode): fail("plan file is a FIFO, not a regular file")
    if not stat.S_ISREG(st.st_mode): fail("plan file is not a regular file")
    if st.st_size > max_bytes: fail("plan file exceeds the %d-byte size limit" % max_bytes)
    try:
        lst = os.lstat("plan", dir_fd=dir_fd)
    except OSError as e:
        fail("plan file changed after open (%s)" % (e.strerror or e.errno))
    if stat.S_ISLNK(lst.st_mode) or (st.st_dev, st.st_ino) != (lst.st_dev, lst.st_ino):
        fail("plan file is a symlink or changed after open")
    if os.path.realpath(os.path.join(briefs, "plan")) != os.path.join(os.path.realpath(briefs), "plan"):
        fail("plan file escapes the briefs folder")
    chunks, total = [], 0
    try:
        while True:
            chunk = os.read(fd, min(8192, max_bytes + 1 - total))
            if not chunk: break
            chunks.append(chunk)
            total += len(chunk)
            if total > max_bytes: fail("plan file exceeds the %d-byte size limit" % max_bytes)
    except OSError as e:
        fail("cannot read plan file safely (%s)" % (e.strerror or e.errno))
    data = b"".join(chunks)
finally:
    if fd >= 0: os.close(fd)
    if dir_fd >= 0: os.close(dir_fd)
if b"\x00" in data: fail("plan file contains a NUL byte")
try:
    text = data.decode("utf-8")
except UnicodeDecodeError:
    fail("plan file is not valid UTF-8")
sys.stdout.buffer.write(text.encode("utf-8"))
PYEOF
}
# Extracts the builder's optional `## Reuse` section from <worktree>.briefs/plan for reviewseen(), capped at
# PLAN_REUSE_MAX UTF-8 characters and quoted line-by-line under REUSEREVIEW without exposing the briefs path.
# Prints nothing and exits 0 when the plan or section is absent or blank; prints an explicit diagnostic and exits 1
# when the plan is unsafe or unparseable.
planreuse() { # <worktree>
  local text rc=0 body
  text=$(planread "$1"); rc=$?
  case $rc in
    3) return 0 ;;
    0) ;;
    *) printf '%s\n' "${text:-unsafe build plan: could not read the build plan}"; return 1 ;;
  esac
  local -A PLAN_AT=() PLAN_BODY=()
  local PLAN_ERR=''
  plansections "$text" Reuse 0 || { printf 'unsafe build plan: %s\n' "$PLAN_ERR"; return 1; }
  [ -n "${PLAN_AT[Reuse]:-}" ] || return 0
  body=$(jq -Rrs --argjson lim "$PLAN_REUSE_MAX" 'sub("^(?:[ \t]*\n)+"; "") | sub("(?:\n[ \t]*)+$"; "")
    | if test("\\S") | not then ""
      else (length > $lim) as $cut
        | (if $cut then .[:$lim] | sub("(?:\n[ \t]*)+$"; "") else . end)
        | split("\n") | map(if . == "" then ">" else "> " + . end) | join("\n")
        | if $cut then . + "\n[truncated to \($lim) characters]" else . end
      end' <<<"${PLAN_BODY[Reuse]}") || { printf 'unsafe build plan: could not format the ## Reuse section\n'; return 1; }
  [ -n "$body" ] || return 0
  printf '%s\n%s' "$REUSEREVIEW" "$body"
}
# Exact path this file was last loaded from: sibling libraries skip re-sourcing within the same engine directory
# while still reloading from a new engine directory during switchcode()/codeload().
# shellcheck disable=SC2034 # read by lib/prompts.sh, lib/mockup.sh and lib/slices.sh
ISSUEFORM_SRC=${BASH_SOURCE[0]}

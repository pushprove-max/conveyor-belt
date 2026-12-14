# SPDX-License-Identifier: Apache-2.0
# The Done-when items a card lands with unmet, which keep its issue open (issue 2706). Sourced by lib/push.sh. An item
# stays met through later checks that omit its line. A later not-met line or failed claim clears that result. A
# withdrawn item counts as met (lib/dwgone.sh), and so does an item that asks only that a test command of the pack
# passes, when the rule Skip the Test step skipped the card's Test step (DWRULED). A card with unmet items lands with
# `Refs #<issue>` in place of its `Closes #<issue>` line (landone(), lib/claim.sh) and with those items on its landed line (open); its part of the
# pull request's body says `Refs #<issue>` too (landpr()), and the merge of that pull request does not close its issue
# (mergeone()). Once the push carries it, its issue gets a comment that names them (dwkept()). A card with no Done-when
# check (its issue has no item, and it carries no kept patch with one) closes its issue as before.

# The jq filter from a card's lines (a JSON list) to its unmet items, each `D<n>: <the issue's text of it>` (white
# space made one space, cut to 200 characters). The line's doneWhen gives the count (items, met: counts; failed); its
# doneWhenItems ({n, text, said: the reply's D<n> line or null}) gives each reply. The last check with a D<n> line
# decides that item. A `not met` line or a failure that starts `D<n>:` leaves it unmet, as does no line in any check.
# A bad shape or a count the items do not add up to is an error that names the line.
# The jq def item: of a doneWhenItems entry ({n, text}), its `D<n>: <text>` as DWOPEN and DWRULED give it; dwopen()
# takes the second from the first, so both are this one def.
DWITEM='def item: "D\(.n): " + (.text | gsub("\\s+"; " ") | .[0:200]);'
. "${BASH_SOURCE[0]%/*}/dwwhy.sh" || return 1 # DWLINE, the parser used by DONEWHEN
DWOPEN=$DWITEM$DWLINE'[.[] | objects | select(.doneWhen != null)] | sort_by(.time)
  | reduce .[] as $l ([]; . as $previous
    | $l.doneWhen as $k | $l.doneWhenItems as $d
    | "the \($l.step) line of \($l.time) of the card" as $at
    | if ($k | type) != "object" or ($k.items | type) != "number" or ($k.met | type) != "number" or ($k.failed | type) != "array"
        or any($k.failed[]; type != "string")
      then error("\($at) holds a Done-when check the engine does not read: \($k | tojson | .[0:200])")
      elif ($d | type) != "array" or ($d | length) != $k.items
        or any($d[]; type != "object" or (.text | type) != "string" or (has("said") | not) or (.said | type | IN("string", "null") | not))
        or [$d[].n] != [range(1; $k.items + 1)]
      then error("\($at) counts \($k.items - $k.met) Done-when items not met, but its item list (doneWhenItems) cannot be read: \($d | tojson | .[0:200])")
      else $d | map(. as $i
          | if .said == null then .met = false
            else ((.said | dwline) // null) as $line
            | if $line.n != .n then error("\($at) has an invalid reply for D\(.n)")
              else .met = ($line.k == "met" and all($k.failed[]; startswith("D\($i.n):") | not)) end end)
        | (map(select(.met | not)) | length) as $open
        | if $open != $k.items - $k.met
          then error("\($at) counts \($k.items - $k.met) Done-when items not met, but its item lines show \($open)")
          else map(if .said == null then .met = $previous[.n - 1].met else . end) end
      end)
  | [.[] | select(.met | not) | item]'
# A line of a commit message that GitHub reads as the close of an issue: one of its closing words (close, closes,
# closed, fix, fixes, fixed, resolve, resolves, resolved, in any case, a colon after it or not) before an issue's
# reference (#N, <owner>/<repo>#N, or a link to an issue). landone() refuses to land a card with unmet items whose
# message, once its own Closes line says Refs, still has one. The closing word (DWCLOSEWORD) and the # reference
# (DWCLOSEREF) are the ones noclose below rewrites; a link to a pull request closes no issue, so it is not refused.
DWCLOSEWORD='\b(?<k>close[sd]?|fix(?:e[sd])?|resolve[sd]?)\b'
DWCLOSEREF='(?<r>[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)?#'
# shellcheck disable=SC2034 # read by landone(), lib/claim.sh
DWCLOSES=$DWCLOSEWORD'\s*:?\s+(?:https?://\S+/issues/|'$DWCLOSEREF')[0-9]+'
# The jq def noclose: the string with each closing word's issue (#N, <owner>/<repo>#N, or a link to an issue or pull
# request: DWCLOSEWORD and DWCLOSEREF, their backslashes doubled in the jq string) named without its # or address
# ("Fixes #7" is "Fixes issue 7"), so GitHub closes none on a push or a merge.
# A text Conveyor copies from a card into a commit message (cardsubject(), lib/card.sh) or a pull request's body
# (landpr(), lib/push.sh) goes through it. Bug: a builder's `D2 not met: Fixes #7` in a landing pull request's body
# closed #7 on the merge.
# shellcheck disable=SC2034 # read by cardsubject() and landpr()
DWNOCLOSE='def noclose: gsub("(?i)'"${DWCLOSEWORD//\\/\\\\}"'(?<s>:?\\s+)(?:https?://\\S+/(?:issues|pull)/|'"${DWCLOSEREF//\\/\\\\}"')(?<n>[0-9]+)";"\(.k)\(.s)issue \(if .r then .r + " " else "" end)\(.n)");'
# The card whose kept patch a card with no Done-when check of its own carries, from its worktree line's note
# (resumeplan(), lib/card.sh: "... the kept patch of card <id>: ...", not one built from nothing); empty when it has a
# check, or carries no kept patch.
DWFROM='if any(.[] | objects; .doneWhen != null) then "" else
  ([.[] | objects | select(.step == "worktree")] | last | .reason // "" | strings | select(test("built from nothing") | not)
    | capture("kept patch of card (?<c>c[A-Za-z0-9-]+)").c) // "" end'
# The items of the last Done-when check in its card's lines (its input, as DWOPEN reads them), each `D<n>: <text>` as
# DWOPEN gives it, met by the session's line or not, that the rule Skip the Test step meets, from $l (the landing card's
# own lines, a JSON list) and $c (the pack's test.changed, test.command and test.checkCommand, those set): none unless
# the card's last test line is skipped with the rule's reason ($on, TESTSKIPON, lib/testrun.sh, a mutation note after
# it or not). Such an item is the test command only: after an optional leading label (`Tests:`, bold or not), one of $c
# in code marks, then passes, pass or passes cleanly (a full stop after it or not), and nothing else. An item with one
# more clause, or one that names a test file of its own, is judged by the session's D<n> line, as with the rule off.
# An item list (doneWhenItems) of any other shape is an error that names the line.
DWRULED=$DWITEM'([$l[] | objects | select(.step == "test")] | last) as $t
  | if ($t | type) != "object" or $t.result != "skipped" or (($t.reason | type) != "string") or ($t.reason | startswith($on) | not) then []
    else [.[] | objects | select(.doneWhen != null)] | last
    | if . == null then [] else . as $w | ($w.doneWhenItems // []) as $d
      | if ($d | type) != "array" or any($d[]; type != "object" or (.n | type) != "number" or (.text | type) != "string")
        then error("the \($w.step) line of \($w.time) of the card holds a Done-when item list (doneWhenItems) the engine does not read: \($d | tojson | .[0:200])")
        else [$d[] | item] end end
    | [.[] | select(sub("^D[0-9]+: "; "") | sub("^\\*{0,2}[A-Za-z][A-Za-z0-9 -]{0,40}:\\*{0,2}\\s+"; "") as $x
        | any($c[]; . as $k | $x | startswith("`" + $k + "`")
            and (.[($k | length) + 2:] | gsub("^\\s+|[\\s.]+$"; "") | ascii_downcase | IN("passes", "pass", "passes cleanly"))))] end'
# The archive's lines card <card> can have (archsince(), lib/records.sh, of retried, then of cards): an id that starts
# with its date (c<YYYYMMDD>T) reads no month older than its own, as a card's lines go to the month of its last line;
# any other id reads them all. dwopen() below and cardlines() (lib/donewhen.sh) read a card's lines so. Fails when a
# file cannot be read, both read all the same.
cardarch() { # <card>
  local m=0000-00 r=0; [[ $1 =~ ^c([0-9]{4})([0-9]{2})[0-9]{2}T ]] && m=${BASH_REMATCH[1]}-${BASH_REMATCH[2]}
  archsince retried "$m" || r=1; archsince cards "$m" || r=1; return "$r"
}
# Every record line of <card>, as `history records` and `diag` (commands/history.sh, commands/diag.sh) print them, from
# cardlines() (lib/donewhen.sh). A retry copies an archived card's lines to the retried file, its blocked line with the
# fields MOVETAG (lib/issues.sh) adds: each line once, ordered by time. A blocked line and its copy are one line less
# those fields (RETRYTAGS, lib/lane.sh, which the caller loads); the copy, which holds when and why the card was given
# back (retriedAt), is the one kept, else the first.
cardrecords() { # <card>
  cardlines "$1" 2>/dev/null | jq -cRn --arg c "$1" '[inputs | fromjson? | objects | select(.card == $c)] | to_entries
    | group_by(.value | if .step == "blocked" then '"$RETRYTAGS"' else . end | tojson)
    | map(sort_by(.value.retriedAt == null) | .[0]) | sort_by(.value.time, .key)[].value'
}
# The unmet items across card <card>'s Done-when checks, as a JSON list (DWOPEN; [] when every item is met or there is
# no check), less those the rule Skip the Test step meets for card <card> (DWRULED); with ruled, each item the rule
# meets, met by the session's line or not, so the closing comment names them all (dwkept()). A retry that lands, or tests, a kept patch with no build has no check of its own: the check of the card
# whose patch it carries counts, and so on back up the chain (DWFROM, at most 20 cards). A card's lines are those of
# the archive (cardarch() above, from the month of its id, as cardlines() in lib/donewhen.sh reads them:
# the ended list keeps no build, fix nor worktree line of an archived card. Bug: a retry that landed the kept patch of
# an archived card with an item not met closed its issue), the ended list and the card records (cardall(),
# lib/records.sh), then those of the retried file, where retry() (lib/issues.sh) moved the lines of the card whose
# patch a retry carries. The retried file is read last: a move between the reads shows a line twice, never loses it.
# Prints why and fails when its lines cannot be read, or the chain is longer or goes round.
dwopen() { # <card> [ruled]
  local l o c=$1 f seen=" $1 " i own='' r tc tm tk
  for ((i = 0; i < 20; i++)); do
    l=$({ cardarch "$c" && cardall "$c" && stdb ask retriedcard "$c"; } | jq -Rc --arg c "$c" 'fromjson? | objects | select(.card == $c)') || { echo "the lines of card $c could not be read, so the Done-when check of card $1 is not known"; return 1; }
    [ "$i" != 0 ] || own=$l # the test line is the landing card's own, not that of the card whose patch it carries
    f=$(jq -rs "$DWFROM" <<<"$l" 2>&1) || { echo "the worktree line of card $c could not be read, so the Done-when check of card $1 is not known: ${f:0:400}"; return 1; }
    if [ -z "$f" ]; then
      o=$(jq -cs "$DWOPEN" <<<"$l" 2>&1) || { echo "the Done-when check of card $c could not be read: ${o:0:400}"; return 1; }
      packget test.changed tc test.command tm test.checkCommand tk || { echo "the project pack's test commands could not be read, so the Done-when check of card $1 is not known"; return 1; }
      r=$(jq -cs --slurpfile l <(printf '%s\n' "$own") --arg on "$TESTSKIPON" '$ARGS.positional as $p | [$p[] | select(. != "")] as $c | '"$DWRULED" --args "$tc" "$tm" "$tk" <<<"$l" 2>&1) \
        || { echo "the test line or the Done-when items of card $1 could not be read, so its Done-when check is not known: ${r:0:400}"; return 1; }
      if [ "${2:-}" = ruled ]; then printf '%s\n' "$r"; else jq -c --argjson r "$r" '. - $r' <<<"$o"; fi; return 0
    fi
    [[ $seen != *" $f "* ]] || { echo "card $c carries the kept patch of card $f, which is already in the chain of card $1, so its Done-when check is not known"; return 1; }
    seen+="$f "; c=$f
  done
  echo "the kept patches card $1 carries go back more than 20 cards, so its Done-when check is not known"; return 1
}
# After the push that carries card <card>'s commit <sha>: when its landed line names unmet items (open), its issue
# gets a comment that names them, and its issue line says the issue stays open (ok), or that the comment failed
# (fail), so the push waits for no close. Fails (1) when the landed line names none, or cannot be read: the push then
# waits for the issue to close as before, and when it names none the issue first gets a comment that names each item
# the rule Skip the Test step met (dwopen() ruled), when there is one.
dwkept() { # <card> <issue> <sha>
  local l o err
  l=$(stdb ask card "$1") && o=$(jq -cs '[.[] | objects | select(.step == "landed")] | last | .open // []
    | if type == "array" and all(.[]; type == "string") then . else error("open is not a list of texts") end' <<<"$l" 2>/dev/null) || return 1
  if [ "$o" = '[]' ]; then
    # No item keeps the issue open (its close comes with the commit, or with the merge of its pull request with Land as
    # pr, so the comment says neither): the items the rule Skip the Test step met (dwopen() ruled) are named in a comment as not run.
    o=$(dwopen "$1" ruled 2>/dev/null) && [ "$o" != '[]' ] && ! gh_write issue comment "$2" --body "$(jq -r --arg c "$1" --arg s "${3:0:12}" \
      '"Conveyor card \($c) landed a change for this issue in \($s). The engine did not run these Done-when items, and counts them as met:\n" + (map("- \(.): not run by the engine (the rule Skip the Test step is on)") | join("\n"))' <<<"$o")" >/dev/null 2>&1 \
      && echo "conveyor: card $1: #$2 closes, but no comment could name the Done-when items the rule Skip the Test step met" >&2
    return 1
  fi
  err=$(gh_write issue comment "$2" --body "$(jq -r --arg c "$1" --arg s "${3:0:12}" '"Conveyor card \($c) landed a change for this issue in \($s), but these Done-when items are not met, so the issue stays open:\n" + (map("- " + .) | join("\n"))' <<<"$o")" 2>&1 >/dev/null) \
    || { record "$1" "$2" issue fail "$(jq -cn --argjson o "$o" --arg e "${err:0:400}" '{open: $o, reason: "the issue stays open: \($o | length) Done-when items are not met, but the comment that names them could not be added: \($e)"}')"; return 0; }
  record "$1" "$2" issue ok "$(jq -cn --argjson o "$o" '{open: $o, reason: "the issue stays open: \($o | length) Done-when items are not met, named in a comment on it"}')"
}

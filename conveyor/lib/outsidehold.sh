# SPDX-License-Identifier: Apache-2.0
# The hold of each issue a DONE-OUTSIDE line names, for its review (outsidefacts(), lib/followups.sh, which sources
# this file; #2726: the reviewer could not see a filed issue's hold and blocked the card for lack of proof).

# Prints each issue <line> names, a number a line, in order, once each, at most 50: `#a to #b` (or through, -, –, ..)
# gives each issue from a to b when b is above a and at most 50 more, else a and b.
outsidenums() { # <DONE-OUTSIDE line>
  grep -oE '#[0-9]+( *(to|through|-|–|\.\.) *#?[0-9]+)?' <<<"$1" | awk '{ a = substr($0, 2) + 0; match($0, /[0-9]+$/)
      b = substr($0, RSTART) + 0; if (b > a && b - a <= 50) for (; a <= b; a++) print a; else { print a; print b } }' \
    | awk '!s[$0]++ && ++n <= 50'
}

# A path in the state folder a DONE-OUTSIDE line can name, the folder itself too: outsidefacts() (lib/followups.sh)
# reads each, and outsidebad() takes each (bug: outsidebad() refused the bare `conveyor/state/` that the review reads).
OUTSIDESTATEPATH='conveyor/state/[^[:space:]`"'"'"',;:)]*'
# A comment link a DONE-OUTSIDE line can name: https://github.com/<owner>/<repo>/issues/<n>#issuecomment-<id>.
OUTSIDECOMMENTLINK='https://github\.com/[^/[:space:]]+/[^/[:space:]]+/issues/[0-9]+#issuecomment-[0-9]+'
# Prints `<issue> TAB <comment id> TAB <owner>/<repo>` for each issue comment <line> names, as `#<n> comment <id>` (no
# owner and repository: the card's own) or by its link (OUTSIDECOMMENTLINK), in order, once each id (#3160: the review
# of a card whose work was a comment could not read it). Bug: a link's owner and repository were dropped, so a link to
# another repository's issue of the same number showed this repository's comment as its evidence.
outsidecomments() { # <DONE-OUTSIDE line>
  grep -oE "#[0-9]+ +comment +[0-9]+|$OUTSIDECOMMENTLINK" <<<"$1" \
    | sed -E 's/^#([0-9]+) +comment +([0-9]+)$/\1\t\2\t/; s/^https:\/\/github\.com\/([^/]+\/[^/]+)\/issues\/([0-9]+)#issuecomment-([0-9]+)$/\2\t\3\t\1/' \
    | awk -F'\t' '!s[$2]++'
}

# The snapshot the Board reads (`conveyor.sh snapshot --live`, commands/snapshot.sh, the reader `foreman status` asks), at most
# OUTSIDEAGE seconds old: the kept one, else one built fresh (`snapshot --live --fresh`); both within OUTSIDEWAIT seconds in
# all. Fails when none could be read in that time (#3049).
OUTSIDEAGE=60 OUTSIDEWAIT=90
outsidesnap() {
  local s t=$SECONDS
  s=$(timeout "$OUTSIDEWAIT" bash "$HERE/conveyor.sh" snapshot --live 2>/dev/null </dev/null) \
    && jq -e --argjson a "$OUTSIDEAGE" '.snapshotAge | numbers | . <= $a' <<<"$s" >/dev/null 2>&1 \
    || { t=$((OUTSIDEWAIT - (SECONDS - t))); [ "$t" -gt 0 ] && s=$(timeout "$t" bash "$HERE/conveyor.sh" snapshot --live --fresh 2>/dev/null </dev/null); } \
    || return 1
  printf '%s\n' "$s"
}

# Prints `<issue> TAB <hold>` for each <issue>, as the snapshot on stdin (outsidesnap()) holds it, its one source
# (#3049: the review worked the holds out by rules of its own, and said "not in the control record" for an issue
# the Board showed held by its label): one in its held list (open.held, heldrow() in pylib/snapshot/snapopen.py) is
# held with the text `foreman status` gives it (heldtext() of HELDWHY, pylib/foreman/watch_jq.py: its reasons and
# when you released it);
# any other is not held (queued, on the belt or closed). No snapshot, or one with no held list: "hold not read".
outsideholds() { # <issues, a number a line> < <snapshot>
  local w
  w=$(PYTHONPATH="$HERE" python3 -S -c 'import sys
if sys.path[:1] == [""]: del sys.path[0]
from pylib.foreman.watch_jq import HELDWHY; print(HELDWHY)') || w=''
  jq -rn --arg ns "$1" --argjson w "$([ -n "$w" ] && echo true || echo false)" "${w:-def heldtext(\$h): \"\";}"'
    ([(try input catch null) | objects | .open | objects | .held | arrays] | first) as $held
    | $ns | splits("\n") | select(test("^[0-9]+$")) as $k | ($k | tonumber) as $i
    | "\($k)\t" + if $held == null or ($w | not) then "hold not read"
      else (first($held[] | objects | select(.issue == $i)) // null) as $h
        | if $h == null then "not held"
          else heldtext($h) | if . == "" then "held" else "held (\(.))" end end end'
}

# The line a no-change reply ends with: its last line that holds more than white space, before a trailing `## Done
# when` section (nochange(), lib/followups.sh, reads the ALREADY-DONE or DONE-OUTSIDE line so).
endline() { # <reply>
  sed '/^## Done when[[:space:]]*$/,$d' <<<"$1" | grep -v '^[[:space:]]*$' | tail -n 1
}

# Without a separate evidence field, the whole reply line after DONE-OUTSIDE: supplies evidence.
outsideevidence() { # <DONE-OUTSIDE line>
  local ev=${1#DONE-OUTSIDE:}
  [[ ! $ev =~ (^|;)[[:space:]]*evidence:(.*) ]] || ev=${BASH_REMATCH[2]}
  printf '%s\n' "$ev"
}

# What a reply's DONE-OUTSIDE line (endline()) names that its review cannot read, one problem a line; nothing when the
# reply ends with no DONE-OUTSIDE line or the line holds. The review is shown only records in conveyor/state/, issues
# named as #<number> and issue comments (outsidecomments()) (outsidefacts(), lib/followups.sh), so the line must name
# one of them, and each path it names must be under conveyor/state/ or be a comment link (#2961: lines that named a picture in /tmp, a card's .trailers file or no evidence at
# all each went to a review that blocked the card). A path is a word with a `/`, or a file name with no folder (a
# name, a dot and an extension of two or more characters that starts with a letter, an optional `:<line>`; #2971: a
# bare `c1.trailers` passed). When the line has an evidence part (`; evidence:`, or `evidence:` first on the line, as
# rules/card-core.md writes it), only the words after its first one are read as evidence: the text before it is the
# description (#3179: `A/B/C` in a description blocked the card; a word such as `counterevidence:` is no separator). Precheck
# prints these (commands/precheck.sh), and nochange() blocks such a line before its review (lib/followups.sh).
outsidebad() { # <reply>
  local said ev w ok=''
  local hint='Make the change in the repository, or name the record, issue or comment. For an issue, use DONE-OUTSIDE: <what>; evidence: #<issue>'
  said=$(endline "$1")
  [[ $said == "DONE-OUTSIDE:"* ]] || return 0
  ev=$(outsideevidence "$said")
  [ -z "$(outsidenums "$ev")" ] && [ -z "$(outsidecomments "$ev")" ] || ok=1
  while IFS= read -r w; do
    if [[ $w =~ ^$OUTSIDESTATEPATH$ && $w != *..* ]] || [[ $w =~ ^$OUTSIDECOMMENTLINK$ ]]; then ok=1
    else printf 'The DONE-OUTSIDE line names %s, which is not in conveyor/state/. The review reads only state records, issues and issue comments named as #<number> comment <id> or by their link. %s\n' "$w" "$hint"; fi
  done < <(tr -s '[:space:]' '\n' <<<"$ev" | sed -E "s/^[\`\"'(<[]+//; s/[\`\"'),;:.>]+\$//" | grep -E '/|[^.]\.[[:alpha:]][[:alnum:]]+(:[0-9]+)?$')
  [ -n "$ok" ] || echo "The DONE-OUTSIDE line names no record in conveyor/state/, no issue as #<number> and no issue comment. $hint"
}

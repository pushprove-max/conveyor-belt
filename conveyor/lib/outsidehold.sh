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

# Prints `<issue> TAB <hold>` for each <issue>, read at the review as the snapshot's held list reads its reasons
# (reasons(), pylib/snapshot/snapopen.py; their text as `foreman status` words them): held with its reasons (your
# hold, or "changed by @<login> after your yes" when the pick held it again after an edit, edited() in lib/pick.sh;
# "waits for #n ..." for its open dependencies not landed, waits() of DEPS in lib/prompts.sh), else released at its
# time, else not in the control record. <control record> empty: the record could not be read, and the hold of each is
# not known. <open issues> empty: they could not be read, and the line says whether it waits is not known.
outsideholds() { # <control record> <open issues json> <issues, a number a line>
  local c=$1 o=$2 n
  [ -n "$c" ] || { while read -r n; do [ -z "$n" ] || printf '%s\thold not known (the control record could not be read)\n' "$n"; done <<<"$3"; return 0; }
  jq -r --argjson c "$c" --arg ns "$3" --argjson known "$([ -n "$o" ] && echo true || echo false)" --slurpfile cards <(recs 2>/dev/null) "$DEPS"'
    map(.number) as $o | (map({key: (.number | tostring), value: .}) | from_entries) as $by
    | $ns | splits("\n") | select(test("^[0-9]+$")) as $k | ($k | tonumber) as $i | ($c.released // {})[$k] as $r
    | [if $i | IN(($c.held // [])[]) then (if ($r | type) == "object" and ($r.changed | type) == "string" then "changed by @\($r.changed) after your yes" else "your hold" end) else empty end,
       ($by[$k] | objects | waits($cards; $o) | select(. != []) | "waits for \(map(if type == "number" then "#\(.)" else . end) | join(" "))")] as $why
    | "\($k)\t" + (if $why != [] then "held (\($why | join("; ")))" elif $r != null then "released at \($r | if type == "object" then .at else . end)"
      else "not in the control record" end)
      + (if $known then "" else "; whether it waits for a dependency is not known (the open issues could not be read)" end)' \
    <<<"${o:-[]}"
}

# The line a no-change reply ends with: its last line that holds more than white space, before a trailing `## Done
# when` section (nochange(), lib/followups.sh, reads the ALREADY-DONE or DONE-OUTSIDE line so).
endline() { # <reply>
  sed '/^## Done when[[:space:]]*$/,$d' <<<"$1" | grep -v '^[[:space:]]*$' | tail -n 1
}

# What a reply's DONE-OUTSIDE line (endline()) names that its review cannot read, one problem a line; nothing when the
# reply ends with no DONE-OUTSIDE line or the line holds. The review is shown only records in conveyor/state/ and issues
# named as #<number> (outsidefacts(), lib/followups.sh), so the line must name one of them, and each path it names
# must be under conveyor/state/ (#2961: lines that named a picture in /tmp, a card's .trailers file or no evidence at
# all each went to a review that blocked the card). A path is a word with a `/`, or a file name with no folder (a
# name, a dot and an extension of two or more characters that starts with a letter, an optional `:<line>`; #2971: a
# bare `c1.trailers` passed). Precheck prints these (commands/precheck.sh), and nochange() blocks such a line before
# its review (lib/followups.sh).
outsidebad() { # <reply>
  local said w ok=''
  said=$(endline "$1")
  [[ $said == "DONE-OUTSIDE:"* ]] || return 0
  [ -z "$(outsidenums "$said")" ] || ok=1
  while IFS= read -r w; do
    if [[ $w == conveyor/state/?* && $w != *..* ]]; then ok=1
    else printf 'The DONE-OUTSIDE line names %s, which is not in conveyor/state/: its review reads only records in conveyor/state/ and issues named as #<number>. Make the change in the repository, or name the record or the issue.\n' "$w"; fi
  done < <(tr -s '[:space:]' '\n' <<<"${said#DONE-OUTSIDE:}" | sed -E "s/^[\`\"'(<[]+//; s/[\`\"'),;:.>]+\$//" | grep -E '/|[^.]\.[[:alpha:]][[:alnum:]]+(:[0-9]+)?$')
  [ -n "$ok" ] || echo 'The DONE-OUTSIDE line names no record in conveyor/state/ and no issue as #<number>: its review has no evidence to read. Make the change in the repository, or name the record or the issue.'
}

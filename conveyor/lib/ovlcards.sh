# SPDX-License-Identifier: Apache-2.0
# The same-file check's one model call and its waits on cards with no GitHub issue (sourced by lib/pick.sh, whose
# overlap() runs them): overlapcall() judges the queued issues and cards, tcovl() writes or takes out a card's
# `Depends on:` line, and ovlended() takes out each such line whose card or issue ended without landing, or that names
# the entry's own parent.

# The call's time limit in seconds, and the prompt it sends before the cards (overlapcall()).
OVERLAP_TIMEOUT=90
OVERLAP='Queued issues are about to be built while other cards are being built (the cards on the belt). Two cards that
change the same lines of a file clash when the second one lands. Decide, for each queued issue in order, whether it
must wait for one of the cards on the belt or for a queued issue listed before it. The queued cards with no GitHub
issue, and the cards on the belt with no GitHub issue, are named by their card id (c<date>T<time>-<project>-0): a
queued card may wait only for a card on the belt, and a queued issue never waits for a card named by its card id.
Answer DEPENDS only when the queued issue or card and that card or issue clearly change the same part of the same
file: both name the same function, the same test file or the same panel, for example. Sharing an area, a folder, or a
file many changes touch such as README.md is not enough. When in doubt, leave the issue or card out.
Answer with one line for each queued issue or card that must wait, and nothing else:
#<the queued issue> DEPENDS #<the number of the card'"'"'s issue, or of a queued issue before it>: <the file both change>
<the queued card'"'"'s id> DEPENDS <#the number of the card'"'"'s issue, or the card id of the card on the belt>: <the file both change>
When no queued issue or card must wait, answer with exactly one line:
NONE'

# One same-file judgement of every queued issue and queued card with no GitHub issue (overlap()): prints NONE, or one
# "<issue>\t<N>\t<file>" line for each issue that waits, N a card's issue on the belt or a queued issue before it, and
# one "c:<entry id>\t<N, or a card id>\t<file>" line for each such card that waits, on a card on the belt; else why not and fails.
overlapcall() { # <the queued issues, a JSON array in queue order> <the belt's issues, a JSON array> <open issues json> <the control record> [<the queued cards' entry ids, a JSON array>] [<the belt's cards with no GitHub issue: {card, title, entry} list>]
  local p d rc s a qc=${5:-[]} bc=${6:-[]}
  p=$OVERLAP$'\n\n'$(jq -r --argjson q "$1" --argjson b "$2" --argjson qc "$qc" --argjson bc "$bc" --slurpfile r <(jq -c '.cards | arrays' "${TACARDS:-/dev/null}" 2>/dev/null || echo '[]') '
    def show: "#\(.number) \(.title // "")\n\((.body // "")[0:4000])\n"; def showc($id): "\($id) \(.title // "")\n\((.body // "")[0:4000])\n"; . as $is | ($r[0] // []) as $r |
    "# The queued issues\n" + ([$q[] as $n | $is[] | select(.number == $n)] | map(show) | join("\n"))
    + (if $qc == [] then "" else "\n# The queued cards with no GitHub issue\n" + ([$qc[] as $e | first($r[] | objects | select(.id == $e)) | showc($e)] | join("\n")) end)
    + "\n# The cards on the belt\n" + (map(select(.number | IN($b[]))) | map(show) | join("\n"))
    + ([$bc[] | . as $c | (first($r[] | objects | select(.card == $c.card or (.id == $c.entry and $c.entry != null))) // {}) | .title = (.title // $c.title) | showc($c.card)] | if . == [] then "" else "\n" + join("\n") end)' <<<"$3") \
    || { echo "the issues could not be read"; return 1; }
  d=$(mktemp -d) || { echo "no scratch folder"; return 1; }
  if [ -n "${CONVEYOR_OVERLAP_CMD:-}" ]; then
    (cd "$d" && exec timeout --kill-after=10 "$OVERLAP_TIMEOUT" bash -c "$CONVEYOR_OVERLAP_CMD" <<<"$p" > "$d/answer" 2>/dev/null 8>&- 9>&-); rc=$?
  else
    s=$(askmodel "$d" "$OVERLAP_TIMEOUT" low "$4" "$p"); rc=$?
    [ -z "$s" ] || { rm -rf "$d"; echo "$s"; return 1; }
  fi
  # Its lines (backticks and spaces around each dropped): NONE alone, or DEPENDS lines, each of a queued issue or card
  # named once, and one file: an issue on a card's issue on the belt or a queued issue before it; a card with no GitHub
  # issue on a card's issue on the belt or a card on the belt by its id. Any other line fails the whole answer.
  a=$(jq -Rrsn --argjson b "$2" --argjson q "$1" --argjson qc "$qc" --argjson bc "$(jq -c 'map(.card)' <<<"$bc")" 'input | split("\n") | map(gsub("^[[:space:]`*]+|[[:space:]`*]+$"; "") | select(. != "")) as $l
      | def num: if test("^#[0-9]+$") then .[1:] | tonumber else null end;
      if $l == ["NONE"] then "NONE" else
        [$l[] | capture("^(?<q>[^[:space:]:]+) DEPENDS (?<n>[^[:space:]:]+):[[:space:]]*(?<f>[^[:space:]][^\t]{0,198})$")] as $c
        | select($l != [] and ($c | length) == ($l | length) and ($c | map(.q) | unique | length) == ($c | length))
        | select(all($c[]; (.n | num) as $y | (.q | num) as $x
          | if $x != null then ($q | index([$x])) as $i | $y != null and $i != null and (($y | IN($b[])) or (($q | index([$y])) as $j | $j != null and $j < $i))
            else (.q | IN($qc[])) and (($y != null and ($y | IN($b[]))) or (.n | IN($bc[]))) end))
        | $c | sort_by((.q | num) as $x | if $x == null then [1, 0] else [0, ($q | index([$x]))] end) | .[]
        | if (.q | num) != null then "\(.q | num)\t\(.n | num)\t\(.f)" else "c:\(.q)\t\(.n | ltrimstr("#"))\t\(.f)" end end' "$d/answer" 2>/dev/null)
  rm -rf "$d"
  [ "$rc" = 0 ] || { echo "exit $rc; 124 is the ${OVERLAP_TIMEOUT}s timeout"; return 1; }
  [ -n "$a" ] || { echo "the answer was not NONE or DEPENDS lines, each of a queued issue on a card on the belt or an issue queued before it, or of a queued card on a card on the belt"; return 1; }
  printf '%s\n' "$a"
}
# The same-file check's own wait in the record of the cards with no GitHub issue (TACARDS): add puts the line
# `Depends on: <card id>` (or `Depends on: #N` for an issue number) at the end of the body of the entry <entry id> and
# the card id or number in its ovlDeps; drop takes out that line and that item, only one ovlDeps lists. A line the body
# has already is not added or listed, so a drop never takes out a line the check did not write. Nor is the entry's
# own parent (its `parent`: a split part's umbrella, which waits for its parts): both would wait with no end. testpick()
# (lib/testaction.sh) waits on the line. One writer at a time, as tcadd() is. Fails when the record cannot be locked,
# read or written, or has no entry <entry id>.
tcovl() { # add|drop <entry id> <card id, or issue number>
  local lock rec
  { exec {lock}>>"$TACARDS.lock"; } 2>/dev/null && flock "$lock" || return 1
  rec=$(jq -ce '.cards | arrays' "$TACARDS" 2>/dev/null) && jq -e --arg e "$2" 'any(.[]; .id == $e)' <<<"$rec" >/dev/null || { exec {lock}>&-; return 1; }
  jq -c --arg o "$1" --arg e "$2" --arg d "$3" '($d | if test("^[0-9]+$") then tonumber else . end) as $v | ("Depends on: " + if ($v | type) == "number" then "#\($v)" else $v end) as $l
    | {cards: map(if .id != $e then . else (.body // "" | split("\n")) as $b | (.ovlDeps // [] | arrays) as $w
      | if $o == "add" then (if ($b | index([$l])) != null or $v == .parent then . else .body = ((.body // "") + "\n" + $l) | .ovlDeps = ($w + [$v] | unique) end)
        elif ($w | index([$v])) == null then .
        else .body = ($b | map(select(. != $l)) | join("\n")) | .ovlDeps = ($w - [$v]) | if .ovlDeps == [] then del(.ovlDeps) else . end end end)}' <<<"$rec" > "$TACARDS.new" \
    && mv -f "$TACARDS.new" "$TACARDS" || { rm -f "$TACARDS.new"; exec {lock}>&-; return 1; }
  exec {lock}>&-
}
# The waits the same-file check put on cards with no GitHub issue (overlap(), lib/pick.sh: each entry's ovlDeps) whose
# card or issue ended without landing go: a card id whose lines have a blocked or closed line and no landed one; an
# issue no longer open, or whose newest card has such lines; the entry's own parent (tcovl() no longer adds it, but a
# record can hold one from before). The lines of the retried cards are read too: a retry
# (`conveyor.sh retry`) moves a blocked card's lines there. Else the card would wait on it with no end. A line that
# cannot be taken out, or a retried file that cannot be read, is said in the log, and the next turn tries again.
ovlended() { # <open issues json> <the card records' lines>
  local e x r
  [ -s "${TACARDS:-}" ] && jq -e 'any(.cards[]?; (.ovlDeps // []) != [])' "$TACARDS" >/dev/null 2>&1 || return 0
  r=$(stdb ask lines retried) || { echo "conveyor: the retried card records could not be read; the same-file check's Depends on: lines stay this turn" >&2; return 0; }
  while IFS=$'\t' read -r e x; do
    [ -z "$e" ] || tcovl drop "$e" "$x" || echo "conveyor: the same-file check's Depends on: line for $x could not be taken out of card $e; it waits on it" >&2
  done < <(printf '%s\n%s\n' "$2" "$r" | jq -Rc 'fromjson? | objects' | jq -rn --slurpfile r "$TACARDS" --argjson open "$(jq -c 'map(.number)' <<<"$1" 2>/dev/null || echo null)" '
    ([inputs | objects] | group_by(.card)) as $g
    | def over: any(.[]; .step | IN("blocked", "closed")) and all(.[]; .step != "landed");
    $r[0].cards[]? | objects | select(.id | strings) | .id as $e | (.ovlDeps // [] | arrays)[] as $x
    | select(if ($x | type) == "string" then any($g[]; .[0].card == $x and over)
      elif ($x | type) == "number" then $x == .parent or ($open != null and ($open | index([$x])) == null) or ([$g[] | select(.[0].issue == $x)] | max_by(.[0].time) // null | . != null and over)
      else false end)
    | "\($e)\t\($x)"' 2>/dev/null)
}

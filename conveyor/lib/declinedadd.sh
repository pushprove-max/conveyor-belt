# SPDX-License-Identifier: Apache-2.0
# How a finding that is not built goes to the declined list: declined(). Sourced by lib/followups.sh, which holds what
# else reads and changes the list (declinedbuild(), declineddismiss(), donotraise()).

# A finding that is not built goes to the declined list (DECLINED), once: declined again for the same card (the
# reviewer raised it again in a later round), it is the line it has (id names the card and the finding). Declined again
# with another kind (or none after one), that line takes the later kind, its reason and who declined it, and keeps the rest (time,
# built, dismissed), so donotraise() reads the later kind and the Board has one row, and one "File as issue", for the
# finding. The line keeps when the later ruling was made (ruled) and the rulings it replaced (was: [{time, by, why,
# kind}], oldest first), so a replay (replaycases(), lib/replay.sh) gives a judge only the ruling made before it ran.
# Bug: the line kept only the first time, so a replay gave an earlier judge a later kind and reason. Bug: each kind
# was a line of its own, so the finding could be filed twice, and filing one row left the other on the do-not-raise
# list. The review's judge (judged()) and `conveyor.sh declined add` are its callers. The finding
# and the reason are each one line; kind, when given, is the kind of the reason (JUDGE in review.sh), which donotraise()
# reads. Bug: a declined finding left no trace, and the next review raised it again.
# With - in place of <why> <finding> [<kind>], it takes a list on stdin, `<why>TAB<finding>TAB<kind>` a line (kind may
# be empty), in order, as if each were declined in turn: all of a review's declined findings (judged()) take the lock
# once, read the list once and are written in one append (or one rewrite, when one takes a later kind). A line not of
# that shape refuses the whole list, and its error names the line. Bug: each finding took the lock and read the whole
# list again.
declined() { # <card> <issue> <code | judge | owner> <why> <finding> [<kind>] | <card> <issue> <code | judge | owner> -
  local items x bad
  [[ $2 =~ ^[0-9]+$ && $3 =~ ^(code|judge|owner)$ && $1 == *[![:space:]]* ]] \
    && { [[ $# = 4 && $4 = - ]] || { [[ $# =~ ^[56]$ && $4 == *[![:space:]]* && $5 == *[![:space:]]* ]] \
      && [[ $# = 5 || $6 =~ ^(claim wrong|cannot happen|fixed|rare case|not this change|other)$ ]]; }; } \
    || { echo "usage: conveyor.sh declined add <card> <issue> <code | judge | owner> <why> <finding> [claim wrong | cannot happen | fixed | rare case | not this change | other]" >&2; return 2; }
  if [ $# = 4 ]; then items=$(jq -cR 'split("\t")') || return 2
  else items=$(jq -cn --arg why "$4" --arg f "$5" --arg kind "${6:-}" '[$why, $f, $kind]') || return 1; fi
  items=$(jq -cn --arg c "$1" --argjson n "$2" --arg by "$3" --arg repo "$REPO" \
    "$HEALSONE"'
     foreach inputs as $x (0; . + 1; if ($x | length) == 3 and ($x[0] | test("[^[:space:]]")) and ($x[1] | test("[^[:space:]]"))
       and ($x[2] | IN("", "claim wrong", "cannot happen", "fixed", "rare case", "not this change", "other"))
       then {card: $c, issue: $n, finding: ($x[1] | one), by: $by, why: ($x[0] | one)} + (if $x[2] == "" then {} else {kind: $x[2]} end) + {repo: $repo}
       else {bad: .} end)' <<<"$items") || return 1
  bad=$(jq -rn 'first(inputs | select(.bad) | .bad)' <<<"$items") || return 1
  [ -z "$bad" ] || { echo "conveyor: line $bad of the declined findings is not <why> TAB <finding> TAB <kind>; nothing declined" >&2; return 2; }
  [ -n "$items" ] || return 0
  # Each line's id names its card and its finding.
  items=$(while IFS= read -r x; do
      jq -c --arg id "d$(jq -j '.card, "\n", .finding' <<<"$x" | git hash-object --stdin | cut -c1-12)" '{id: $id} + .' <<<"$x" || exit 1
    done <<<"$items") && ! jq -e 'select(.id | length != 13)' <<<"$items" >/dev/null || return 1
  # The time is read once the lock is held, so a ruling is never dated before a writer that held the lock (a
  # `declined build` on its GitHub calls) let it be saved. Bug: dated before the wait, a replay gave a judge that read
  # the list during the wait the ruling it had not seen. A finding the list has already (by id) keeps its line, which
  # takes a later kind (or none after one), its reason and who declined it; a finding it has not is appended.
  ( flock 9 || exit 1
    t=$(clock) || exit 1
    stdb ask lines declined > "$DECLINED.read" 2>/dev/null || : > "$DECLINED.read"
    jq -rnR --arg t "$t" --slurpfile new <(printf '%s\n' "$items") '[inputs | select(test("[^[:space:]]")) | {v: (try fromjson catch null)}] as $o | ($o | length) as $n0
      | reduce ($new[] | {id, time: $t} + del(.id)) as $l ({o: $o, changed: false};
        (first(.o | to_entries[] | select(.value.v | type == "object" and .id == $l.id) | .key) // null) as $i
        | if $i == null then .o += [{v: $l}]
          elif (.o[$i].v.kind // "") == ($l.kind // "") then .
          else .changed = (.changed or $i < $n0) | .o[$i].v |= (((.was // []) + [{time: (.ruled // .time), by, why} + if .kind then {kind} else {} end]) as $w
            | del(.kind) + ($l | {by, why} + if .kind then {kind} else {} end) + {ruled: $l.time, was: $w}) end)
      | if .changed then (if any(.o[]; .v == null) then error("a line of the declined list is not JSON") else "rewrite", (.o[] | .v | tojson) end)
        else "append", (.o[$n0:][] | .v | tojson) end' < "$DECLINED.read" > "$DECLINED.new" \
      && case $(head -n 1 "$DECLINED.new") in
        rewrite) tail -n +2 "$DECLINED.new" | stdb rewrite declined ;;
        append) [ "$(wc -l < "$DECLINED.new")" = 1 ] || tail -n +2 "$DECLINED.new" | stdb append declined ;;
        *) false ;;
      esac
    x=$?; rm -f "$DECLINED.read" "$DECLINED.new"; exit "$x" ) 9>>"$DECLINED.lock"
}

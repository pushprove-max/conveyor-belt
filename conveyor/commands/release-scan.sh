# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh release-scan dismiss <pattern id> <file> <line> --why <reason>` and `conveyor.sh release-scan keep
# <pattern id> <file> <line>`: the one writer of the diff scan's store of dismissals ($CARDS/$RELSCANSTORE,
# lib/relscan.sh), which relscan() reads. The last scan is the patternWarnings of the release run's record
# ($CARDS/release/run.json); the key of a dismissal is the pattern id, the file and the text of the line at the
# commit that scan read (relscanline()). dismiss adds one entry, after it drops one of the same key and, past
# RELSCANKEEP entries, the oldest; keep removes the entry. Each refuses with exit 2, and writes nothing, a warning
# that the last scan does not hold (dismiss: none of its items has that pattern id, file and line; keep: none of its
# items or dismissedItems has them, or the store has no entry of that line's key). Sourced by conveyor.sh.
. "$HERE/lib/relscan.sh" || exit 1
RSUSAGE='usage: conveyor.sh release-scan dismiss <pattern id> <file> <line> --why <reason> | release-scan keep <pattern id> <file> <line>'
case ${2:-}:$# in dismiss:7) [ "$6" = --why ] && [ -n "$7" ] ;; keep:5) ;; *) false ;; esac && [ -n "$3" ] && [ -n "$4" ] && [[ $5 =~ ^[1-9][0-9]*$ ]] \
  || { echo "$RSUSAGE" >&2; exit 2; }
# <dismiss | keep> <pattern id> <file> <line> [<reason>]: run under the records' lock, so two writes never race.
rswrite() {
  local sha t s new run=$CARDS/release/run.json
  sha=$(jq -er '.patternWarnings | select(type == "object") | .sha | strings' "$run" 2>/dev/null) \
    || { echo "conveyor: release-scan: there is no diff scan in $run, so no warning $2 at $3:$4 to $1; nothing changed" >&2; return 2; }
  if ! jq -e --arg i "$2" --arg f "$3" --argjson l "$4" --arg k "$1" '.patternWarnings | [.items[]?, (if $k == "keep" then .dismissedItems[]? else empty end)]
      | any(.[]; .id == $i and .file == $f and .line == $l)' "$run" > /dev/null 2>&1; then
    echo "conveyor: release-scan: the last diff scan (${sha:0:12}) holds no warning $2 at $3:$4; nothing changed" >&2; return 2
  fi
  t=$(relscanline "$sha" "$3" "$4") || { echo "conveyor: release-scan: line $4 of $3 at ${sha:0:12} cannot be read; nothing changed" >&2; return 1; }
  s=$(relscanstore) || { echo "conveyor: release-scan: $s; nothing changed" >&2; return 1; }
  if [ "$1" = keep ]; then
    jq -e --arg i "$2" --arg f "$3" --arg t "$t" 'any(.[]; .id == $i and .file == $f and .text == $t)' <<<"$s" > /dev/null \
      || { echo "conveyor: release-scan: no dismissal of $2 at $3:$4 is kept; nothing changed" >&2; return 2; }
    new=$(jq -c --arg i "$2" --arg f "$3" --arg t "$t" 'map(select((.id == $i and .file == $f and .text == $t) | not))' <<<"$s")
  else
    new=$(jq -c --arg i "$2" --arg f "$3" --arg t "$t" --arg w "$5" --argjson k "$RELSCANKEEP" \
      'map(select((.id == $i and .file == $f and .text == $t) | not)) + [{id: $i, file: $f, text: $t, why: $w, time: (now | todate)}] | .[-$k:]' <<<"$s")
  fi
  mkdir -p "$CARDS/release" && printf '%s\n' "$new" > "$CARDS/$RELSCANSTORE.new" && mv -f "$CARDS/$RELSCANSTORE.new" "$CARDS/$RELSCANSTORE" \
    || { echo "conveyor: release-scan: $CARDS/$RELSCANSTORE could not be written" >&2; return 1; }
  if [ "$1" = keep ]; then echo "conveyor: release-scan: $2 at $3:$4 is no longer dismissed: the next diff scan gives it again"
  else echo "conveyor: release-scan: dismissed $2 at $3:$4: the diff scan leaves it out while that line stays as it is"; fi
}
locked rswrite "$2" "$3" "$4" "$5" "${7:-}"

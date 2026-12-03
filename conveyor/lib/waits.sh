# SPDX-License-Identifier: Apache-2.0
# A wait of the card that a kill can cut short (caphold(), lib/cardland.sh), kept in <card>.waits.<name> as one line:
# {name, sec: the seconds of the waits of that name that ended, since: when the one under way began (date +%s)}.
# line() (lib/records.sh, which sources this file) counts sec only, as it counts a note of waitnote(), so a line
# written after a kill never counts the time from the kill on. waitend() ends the wait in one write (a temp file, then
# mv), so a kill at any point leaves it open or ended, never lost or counted twice; endcard() (lib/run.sh) ends it at
# the kill. append() removes it once a line is written, as it removes waitnote()'s notes; clean() (lib/push.sh) too.
waitopen() { # <card> <name>
  local f=$CARDS/$1.waits.$2 s t
  s=$(jq -r 'select(.sec | type == "number") | .sec' "$f" 2>/dev/null | tail -n 1); t=$(date +%s)
  [[ $t =~ ^[0-9]+$ ]] || { echo "conveyor: waitopen: no time for the wait $2 of card $1: '$t'" >&2; return 1; }
  jq -cn --arg n "$2" --argjson s "${s:-0}" --argjson t "$t" '{name: $n, sec: $s, since: $t}' > "$f.$BASHPID" && mv -f "$f.$BASHPID" "$f"
}
waitend() { # <card> <name>
  local f=$CARDS/$1.waits.$2 o t
  o=$(jq -c 'select((.sec | type == "number") and (.since | type == "number"))' "$f" 2>/dev/null | tail -n 1); [ -n "$o" ] || return 0
  t=$(date +%s); [[ $t =~ ^[0-9]+$ ]] || { echo "conveyor: waitend: no time for the wait $2 of card $1: '$t'" >&2; return 1; }
  jq -c --argjson t "$t" '{name, sec: (.sec + ([$t - .since, 0] | max))}' <<<"$o" > "$f.$BASHPID" && mv -f "$f.$BASHPID" "$f"
}

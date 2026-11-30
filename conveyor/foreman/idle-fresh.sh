#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# idle-fresh.sh -- run by waiter.sh deliver, after lib.sh pending_fresh, before it relays the pending wakes. A wake's idle line
# ("<repo>: Conveyor is idle: ...", watch-conveyor.sh, its text IDLETEXT in lib/reidle.sh) whose record's snapshot
# (`conveyor.sh snapshot`), read now, shows it busy is taken out, and "idle" with it from that repo's part of the
# wake's first line; a wake left with no other line is removed. A wake can wait in pending through a whole turn (the
# held waiter) and a /restart, and a `control release` or a `shut --done` in that time makes an issue ready to pick:
# relayed as it was put, the wake told the Foreman that Conveyor was idle when it was not. Prints the number of wakes
# removed whole.
# Only a snapshot built after the last change of the control record and the card records (controlNewer and
# recordsNewer not true, commands/snapshot.sh) tells: the kept one, read first, can be older than a release made while
# the wake waited, and its empty queue then reads idle. Such a snapshot is read again with --fresh. A record whose
# snapshot does not read, is no JSON object, or is still older than such a change, keeps its line: the watcher marked
# the idle key reported when it put the wake (lib/reidle.sh putnow), so a line taken out on a guess would never wake
# again while the project stays idle (a `control cap` changes the control record and frees no issue).
# The records are read one after another, and a release can come while a later record is read: each record read idle
# is read again once the others were, so its last read comes after every slower read. deliver runs this last.
# fd 7 (the waiter's waiter.lock) is closed first: a read of a kept snapshot that is due starts its rebuild in the
# background (commands/snapshot.sh), which would hold the lock past the waiter's end, and the next stop would wait on it.
set -u
exec 7>&-
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh" && . "$(dirname "${BASH_SOURCE[0]}")/../lib/reidle.sh" || { echo 0; exit 1; }
# busy <repo>: 0 when its snapshot, built after the last change, is not idle by the watcher's idle test (IDLE); 1 when
# it is idle; 2 when no such snapshot reads.
busy() {
  local main snap new='type == "object" and .controlNewer != true and .recordsNewer != true'
  main=$(recmain "$1") && snap=$(ASK_LIMIT=10 ask "$1" "$main" snapshot 2>/dev/null) || return 2
  jq -e 'type == "object"' <<<"$snap" > /dev/null 2>&1 || return 2
  jq -e "$new" <<<"$snap" > /dev/null 2>&1 || snap=$(ask "$1" "$main" snapshot --fresh 2>/dev/null) && jq -e "$new" <<<"$snap" > /dev/null 2>&1 || return 2
  ! jq -e "$IDLE"' idle' <<<"$snap" > /dev/null 2>&1 || return 1
}
repos=$(cat "$PENDING"/*.wake 2>/dev/null | jq -Rr --arg t ": $IDLETEXT" 'select(endswith($t)) | rtrimstr($t) | select(test("^[A-Za-z0-9._-]+$"))' 2>/dev/null | sort -u)
[ -n "$repos" ] || { echo 0; exit 0; }
gone='[]' idle=''
while IFS= read -r repo; do
  busy "$repo"; case $? in 0) gone=$(jq -c --arg r "$repo" '. + [$r]' <<<"$gone") ;; 1) idle+=$repo$'\n' ;; esac
done <<<"$repos"
[ "$(grep -c . <<<"$repos")" -lt 2 ] || while IFS= read -r repo; do
  [ -z "$repo" ] || ! busy "$repo" || gone=$(jq -c --arg r "$repo" '. + [$r]' <<<"$gone")
done <<<"$idle"
n=0
if [ "$gone" != '[]' ]; then
  for f in "$PENDING"/*.wake; do
    [ -f "$f" ] && grep -qF -- ": $IDLETEXT" "$f" || continue
    t=$(jq -Rrs --arg t "$IDLETEXT" --argjson gone "$gone" 'split("\n") | (if .[-1] == "" then .[:-1] else . end)
      | [.[1:][] | select(. as $s | any($gone[]; $s == "\(.): \($t)"))] as $out
      | if $out == [] then join("\n")
        else [.[1:][] | select(IN($out[]) | not)] as $keep
          | if $keep == [] then ""
            else (.[0] | if startswith("Conveyor: ") then "Conveyor: " + (ltrimstr("Conveyor: ") | split(" | ")
                | map(index(": ") as $i | if $i != null and (.[:$i] | IN($gone[])) then .[:$i] as $r
                    | (.[$i + 2:] | split("; ") | map(select(. != "idle"))) as $k | if $k == [] then empty else "\($r): \($k | join("; "))" end
                  else . end) | join(" | ")) else . end) as $h | [$h] + $keep | join("\n") end end' "$f" 2>/dev/null) || continue
    if [ -z "$t" ]; then rm -f "$f" && n=$((n + 1)); elif [ "$t" != "$(cat "$f")" ]; then printf '%s\n' "$t" > "$f.tmp" && mv -f "$f.tmp" "$f"; fi
  done
fi
echo "$n"

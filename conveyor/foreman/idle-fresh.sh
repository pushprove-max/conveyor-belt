#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# idle-fresh.sh -- run by waiter.sh deliver, after lib.sh pending_fresh, before it relays the pending wakes. A wake's idle line
# ("<repo>: Conveyor is idle: ...", watch-conveyor.sh, its text IDLETEXT in lib/reidle.sh) whose record's snapshot
# (`conveyor.sh snapshot`), read now, shows it busy is taken out, and "idle" with it from that repo's part of the
# wake's first line; a wake left with no other line is removed. A wake can wait in pending through a whole turn (the
# held waiter) and a /restart, and a `control release` or a `shut --done` in that time makes an issue ready to pick:
# relayed as it was put, the wake told the Foreman that Conveyor was idle when it was not. Prints the wakes it listed
# (below), then, on the last line, the number of wakes removed whole.
# Only a snapshot shown built after the last change of the control record and the card records (controlNewer and
# recordsNewer both false, commands/snapshot.sh) tells: the kept one, read first, can be older than a release made while
# the wake waited, and its empty queue then reads idle; an engine pinned from before controlNewer gives no controlNewer. Any
# other one is read again with --fresh. A record whose snapshot does not read, or is no JSON object, keeps its line: the
# watcher marked the idle key reported when it put the wake (lib/reidle.sh putnow), so a line taken out on a guess would
# never wake again while the project stays idle. A record whose fresh read fails too (past ask's limit, as a long
# rebuild is) has only a snapshot that can be stale: its line is neither relayed nor lost, but held back (below). A line
# held back so stays held back while its record does not read: no read has shown that project idle.
# The records are read one after another, and a release can come while a later record is read: as in reidle, no read of
# another record may come between an idle line's last read and the relay. So only the idle line of the record read
# last goes now: the last one read idle is read again until it is the last read. Each other idle line is held back:
# it leaves its wake and goes in a file of its own, pending/<name>.later, which the next run puts back in pending, as
# <name>.wake, before it reads, so the next stop reads it again. deliver runs this last.
# A wake the watcher puts after the list below (during a record's read, or after the last one) was read by no check
# here, and a release can have come since its idle line was put: it is not changed here, and pending_run (given the
# list) does not relay it when it has an idle line; the next deliver reads it.
# fd 7 (the waiter's waiter.lock) is closed first: a read of a kept snapshot that is due starts its rebuild in the
# background (commands/snapshot.sh), which would hold the lock past the waiter's end, and the next stop would wait on it.
set -u
exec 7>&-
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh" && . "$(dirname "${BASH_SOURCE[0]}")/../lib/reidle.sh" || { echo 0; exit 1; }
# The repos of the lines held back before: such a line was held back as its snapshot could be stale, so a record that
# does not read now (2 below) holds it back again, in place of keeping it, as no read has shown the project idle.
held=$(cat "$PENDING"/*.later 2>/dev/null | jq -Rr --arg t ": $IDLETEXT" 'select(endswith($t)) | rtrimstr($t)' 2>/dev/null)
for f in "$PENDING"/*.later; do [ ! -f "$f" ] || mv -f "$f" "${f%.later}.wake"; done
# busy <repo>: 0 when its snapshot, built after the last change, is not idle by the watcher's idle test (IDLE); 1 when
# it is idle; 2 when no snapshot reads; 3 when the one that reads is not shown built after the last change and no
# fresh one reads, or when none reads and the repo's line was held back before.
busy() {
  local main snap unread=2
  ! grep -qxF -- "$1" <<<"$held" || unread=3
  main=$(recmain "$1") && snap=$(ASK_LIMIT=10 ask "$1" "$main" snapshot 2>/dev/null) || return $unread
  jq -e 'type == "object"' <<<"$snap" > /dev/null 2>&1 || return $unread
  if ! jq -e '.controlNewer == false and .recordsNewer == false' <<<"$snap" > /dev/null 2>&1; then
    snap=$(ask "$1" "$main" snapshot --fresh 2>/dev/null) \
      && jq -e 'type == "object" and .controlNewer != true and .recordsNewer != true' <<<"$snap" > /dev/null 2>&1 || return 3
  fi
  ! jq -e "$IDLE"' idle' <<<"$snap" > /dev/null 2>&1 || return 1
}
# The wakes read here, listed before any snapshot read: printed, a path a line, for deliver's pending_run.
wakes=("$PENDING"/*.wake)
for f in "${wakes[@]}"; do [ ! -f "$f" ] || printf '%s\n' "$f"; done
repos=$(cat "${wakes[@]}" 2>/dev/null | jq -Rr --arg t ": $IDLETEXT" 'select(endswith($t)) | rtrimstr($t) | select(test("^[A-Za-z0-9._-]+$"))' 2>/dev/null | sort -u)
[ -n "$repos" ] || { echo 0; exit 0; }
gone='[]' later='' idle='' last=''
while IFS= read -r repo; do
  busy "$repo"; case $? in 0) gone=$(jq -c --arg r "$repo" '. + [$r]' <<<"$gone") ;; 1) idle+=$repo$'\n' ;; 3) later+=$repo$'\n' ;; esac
  last=$repo
done <<<"$repos"
while r=$(grep . <<<"$idle" | tail -n 1) && [ -n "$r" ] && [ "$r" != "$last" ]; do
  idle=$(grep -vxF -- "$r" <<<"$idle")$'\n'
  busy "$r"; case $? in 0) gone=$(jq -c --arg r "$r" '. + [$r]' <<<"$gone") ;; 1) idle+=$r$'\n' ;; 3) later+=$r$'\n' ;; esac
  last=$r
done
later+=$(grep . <<<"$idle" | sed '$d')
# The held-back lines, in the form of the watcher's wake (watch-conveyor.sh wake) for idle rows alone, are written
# before they leave their wakes: lines not written stay where they are, as a record's that does not read.
if [ -n "$(grep . <<<"$later")" ]; then
  f=$PENDING/$(date -u +%Y%m%dT%H%M%SZ)-$$-idle
  jq -Rrs --arg t "$IDLETEXT" 'split("\n") | map(select(. != "")) | unique
    | "Conveyor: " + (map("\(.): idle") | join(" | ")), (.[] | "\(.): \($t)")' <<<"$later" > "$f.tmp" && mv -f "$f.tmp" "$f.later" \
    || { rm -f "$f.tmp"; later=''; }
fi
out=$(jq -c --arg l "$later" '. + ($l | split("\n") | map(select(. != "")))' <<<"$gone")
n=0
if [ "$out" != '[]' ]; then
  for f in "${wakes[@]}"; do
    [ -f "$f" ] && grep -qF -- ": $IDLETEXT" "$f" || continue
    t=$(jq -Rrs --arg t "$IDLETEXT" --argjson gone "$out" 'split("\n") | (if .[-1] == "" then .[:-1] else . end)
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

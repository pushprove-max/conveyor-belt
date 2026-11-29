#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# flaky-fresh.sh -- run by lib.sh pending_fresh before a stop relays the pending wakes. A wake's flaky push line
# (watch-conveyor.sh, health pushFlaky: "<repo>: push went on: ..., flaky: passed alone[; flaky issue: #a, ...]; held
# for the owner: #b, ...") is said again as the control record (`conveyor.sh control`, its held list) holds that push's
# issues now: one it no longer holds (released since the watcher put the wake, which can wait through a /restart) is a
# flaky issue, not held. No later poll would say it: the watcher wakes once a push (its key is the push time).
# The push's issues are read from the wake's first line ("<repo>: ...; push flaky: #a #b"), which is not cut: the
# watcher cuts the line itself to 240 characters, which can clip its last issue number (#2001 to #200). A line is said
# again only when its issues are those of the first line: all of them, at any length, or each one it shows whole when
# it is the watcher's cut (240 characters: its last one may be clipped). The line said again is not cut: a cut could
# clip a number still held (#2002 to #200), and the waiter relays a wake whole. So it is said again at a later stop
# too. A record whose control record does not read, or holds no list of numbers, and a line or first line of any other
# shape, keep the line as it is.
set -u
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh" || exit 1
# The line; its held list as cut at any character (a whole list is one form of it), checked against the length below.
RE='^(?<r>[A-Za-z0-9._-]+): (?<h>push went on: the pre-push hook failed naming .*, flaky: passed alone)(?:; flaky issue: (?<fi>#[0-9]+(?:, #[0-9]+)*))?; held for the owner: (?<hi>(?:#[0-9]+, )*(?:#(?:[0-9]+,?)?)?)$'
repos=$(cat "$PENDING"/*.wake 2>/dev/null | jq -Rr --arg re "$RE" 'capture($re) | .r' 2>/dev/null | sort -u)
[ -n "$repos" ] || exit 0
now='{}'
while IFS= read -r repo; do
  # `conveyor.sh control` with no action takes no engine lock (commands/control.sh), so a command that holds it while
  # GitHub answers does not run this read past its limit.
  main=$(recmain "$repo") && c=$(ASK_LIMIT=10 ask "$repo" "$main" control 2>/dev/null) || continue
  n=$(jq -ce --arg r "$repo" --arg c "${c##*$'\n'}" '($c | fromjson | objects | .held
      | select(type == "array" and all(type == "number"))) as $h | .[$r] = $h' <<<"$now" 2>/dev/null) && now=$n
done <<<"$repos"
[ "$now" != '{}' ] || exit 0
for f in "$PENDING"/*.wake; do
  [ -f "$f" ] || continue
  # $p: each repo's push flaky issues on the first line, a repo left out whose part is not of that shape.
  t=$(jq -Rrs --arg re "$RE" --argjson now "$now" 'split("\n") | (if .[-1] == "" then .[:-1] else . end)
    | ([.[0] // "" | ltrimstr("Conveyor: ") | split(" | ")[] | capture("^(?<r>[A-Za-z0-9._-]+): (?<k>.*)$")
        | {key: .r, value: [.k | split("; ")[] | capture("^push flaky: (?<i>#[0-9]+(?: #[0-9]+)*)$") | .i | split(" ")]}
        | select(.value | length == 1) | .value |= .[0]] | from_entries) as $p
    | .[0:1] + (.[1:] | map(. as $s | (capture($re) // null) as $c
      | if $c == null or $now[$c.r] == null or $p[$c.r] == null then $s
        else $p[$c.r] as $i | ($s | length - ($c.r | length) - 2) as $len
          | ($c.fi // "" | split(", ")) as $f | ($c.hi | split(", ")) as $hs
          | if ($f + $hs | sort) == ($i | sort) or ($len == 240 and ($f + $hs[:-1] | all(IN($i[])))) then
              [$i[] | select(ltrimstr("#") | tonumber | IN($now[$c.r][]))] as $hi | ($i - $hi) as $fi
              | "\($c.r): \($c.h)\(if $fi == [] then "" else "; flaky issue: \($fi | join(", "))" end)\(if $hi == [] then "" else "; held for the owner: \($hi | join(", "))" end)"
            else $s end
        end)) | join("\n")' "$f" 2>/dev/null) || continue
  [ "$t" = "$(cat "$f")" ] || { printf '%s\n' "$t" > "$f.tmp" && mv -f "$f.tmp" "$f"; }
done

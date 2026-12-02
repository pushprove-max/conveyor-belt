# SPDX-License-Identifier: Apache-2.0
# shellcheck shell=bash
# pushblock.sh -- pushsame(), the Foreman's Conveyor watcher's record of a push blocked by its check; watch-conveyor.sh
# sources it.

# pushsame: a push blocked by its check (health pushError, kind check) after another landing is a new commit, so a new
# push:<sha> key and a new wake, but the same block when its check and error are the same: that wake's line names the
# first block, so it does not read as a new one (issue 1683). The error is the reason's lines that say where the hook's
# tests failed (lib/push.sh failat()), else the whole reason less the push's time limit, which push.sh sets by the
# machine's load. $FD/conveyor-pushblock-<repo>.json holds the first block since the last push that went through
# ({check, error, sha, name, since, woken, again}); a block with another check or error takes its place, and does not
# keep its woken: only its own push: line with a wake text sets it. Else woken is set by that line, by the block's
# woken, or by its push:<sha> key in $SEEN, and it stays set until the push goes through: a poll while the fix card is
# queued or landed (needsYou false) has no push: line, so $SEEN alone forgets the wake. A snapshot with no push failing
# removes the file, and, when it is woken, adds one problem: the push went through.
# A block in the place of one on the same commit (a second Push now before main moves, pushbatchtests=all) has the
# same push:<sha> key, which the watcher skips once reported. Its again ({check, name, since} of the block it replaced
# and its key, pushagain:<sha>:<since>) makes a line of that key, with its push: line's text, on each poll whose push:
# key is reported and pushagain key is not. The watcher puts a wake in pending before it saves its keys in $SEEN, so a
# watcher stopped after this file is saved and before that wake is put wakes on its next poll. again is dropped once
# its key is reported, or once a push: line wakes on a key not reported (main moved, or the line came back after a
# poll without it). Called by watch-conveyor.sh record() with its $rec, $repo, $SEEN and $cur, which it changes.
pushsame() {
  : "${repo:?}" "${rec?}" # record()'s, as its caller
  local f=$FD/conveyor-pushblock-$repo.json e first old line n a w=false
  e=$(jq -c '.health | objects | .pushError | objects | select(.kind == "check")
    | {check, error: ((.reason // "" | tostring | [splits("\n")] | map(select(startswith("conveyor: a test of the hook failed at "))) | join("\n"))
        as $at | if $at == "" then .reason // "" | tostring | sub("^exit (?<c>[0-9]+) \\(124 is the [0-9]+s timeout\\): "; "exit \(.c): ") else $at end),
      sha, name: ((.name | strings) // (.issue | numbers | select(. > 0) | "#\(.)") // .card // "the last landing"), since: .time}' <<<"$rec" 2>/dev/null)
  if [ -z "$e" ]; then
    jq -e '.health | objects | .pushFailingSince == null' <<<"$rec" >/dev/null 2>&1 && [ -e "$f" ] || return 0
    jq -e '.woken == true' "$f" >/dev/null 2>&1 \
      && cur+=$'\n'$(jq -r '["pushok:\(.sha):\(.since)", "push went through", "", "the push went through: the push block of \(.check) failed after \(.name) (since \(.since)) is cleared"] | join("\t")' "$f" 2>/dev/null)
    rm -f "$f"; return 0
  fi
  old=$(jq -c 'objects' "$f" 2>/dev/null)
  first=$(jq -c --argjson e "$e" 'select(.check == $e.check and .error == $e.error)' <<<"$old" 2>/dev/null)
  line=$(awk -F'\t' '$1 ~ /^push:/ && $4 != "" { print; exit }' <<<"$cur")
  if [ -n "$line" ]; then w=true
  elif { [ -z "$old" ] || [ -n "$first" ]; } && { jq -e '.woken == true' <<<"${first:-null}" >/dev/null 2>&1 \
    || grep -qE "^$repo/push:$(jq -r '.sha' <<<"$e")(:|\$)" "$SEEN" 2>/dev/null; }; then w=true; fi
  n=$(jq -cn --argjson e "$e" --argjson f "${first:-null}" --argjson o "${old:-null}" --argjson w "$w" '($f // ($e
    + {again: [$o | objects | select(.sha == $e.sha) | {check, name, since, key: "pushagain:\($e.sha):\($e.since)"}][0]})) + {woken: $w}') || return 0
  a=$(jq -r '.again.key // empty' <<<"$n")
  if [ -n "$a" ] && [ -n "$line" ] && ! grep -qxF "$repo/$a" "$SEEN" && grep -qxF "$repo/${line%%$'\t'*}" "$SEEN"; then
    cur+=$'\n'$(jq -rR --argjson a "$(jq -c '.again' <<<"$n")" 'split("\t") | [$a.key, .[1], .[2], .[3]
      + "; another check or error on the same commit as the push block of \($a.check) after \($a.name) (since \($a.since)): a new block"] | join("\t")' <<<"$line")
  elif [ -n "$a" ] && { [ -n "$line" ] || grep -qxF "$repo/$a" "$SEEN"; }; then n=$(jq -c 'del(.again)' <<<"$n"); fi
  printf '%s\n' "$n" > "$f.tmp" && mv "$f.tmp" "$f"
  [ -n "$first" ] || return 0
  cur=$(jq -rR --argjson e "$e" --argjson f "$first" 'split("\t") | if length == 4 and (.[0] | startswith("push:\($e.sha)")) and $f.sha != $e.sha and .[3] != ""
    then .[3] += "; the same check and error as the push block of \($f.sha[0:12]) after \($f.name) (since \($f.since)): a repeat of that block, not a new one" else . end | join("\t")' <<<"$cur")
}

# SPDX-License-Identifier: Apache-2.0
# The release limit's readers of the issues the owner released (sourced by lib/pick.sh): the fix list reads each one
# with the text the owner said yes to.
# The input of the release limit's fix list (relfixlist(), lib/fulltest.sh: relfixes() and rellimit()), each issue the
# owner released (released, lib/control.sh) read with the text the owner said yes to, as relbody() gives it to the
# card: a `Release fix: <version>` line added after the yes makes no fix, open or closed (else an outsider could hold
# the queue by editing an issue the owner let start for other work), and an edit that keeps the line keeps the fix.
# - {at, sum}: the body now when it has that sum, else the body kept in RELBODIES (kept while the entry has its sum:
#   rehold()); with neither, the text of the yes is not known, and the issue is left out.
# - the time alone: the owner's own issue (openedby(), lib/paths.sh) is kept as it is; any other is left out, as the
#   text of the yes is not known (`control release` keeps no sum for a closed issue, nor did older copies). Who opened
#   it is the input's authorAssociation and author, else asked of GitHub (gh issue list gives no authorAssociation).
# An issue not released is kept as it is. Fails when the control record or who opened an issue cannot be read, or the
# input is not an array of issues. The record and the kept texts reach jq as files, never as one argument: a few long
# bodies are over the size of one argument (128 KiB on Linux).
relfixtexts() { # <issues json, with body>
  local c x n e s a out='{}'
  c=$(ctl) && x=$(jq -ce --slurpfile c <(printf '%s' "$c") '$c[0] as $c | arrays | [.[] | ($c.released[.number | tostring] // null) as $r | select($r != null)
      | {n: .number, sum: (if ($r | type) == "object" then $r.sum else null end), body: (.body // ""), who: (if (.authorAssociation | type) == "string" then {authorAssociation, author} else null end)}]' <<<"$1") || return 1
  for n in $(jq -r '.[].n' <<<"$x"); do
    e=$(jq -c --argjson n "$n" 'first(.[] | select(.n == $n))' <<<"$x") && s=$(jq -r '.sum // ""' <<<"$e") || return 1
    if [ -n "$s" ]; then
      a=$(jq -j .body <<<"$e" | p_sha256) && [ -n "$a" ] || return 1
      [ "$a" != "$s" ] || continue
      if [ "$(p_sha256 2>/dev/null < "$RELBODIES/$n.md")" = "$s" ]; then out=$(jq -c --arg k "$n" --rawfile b "$RELBODIES/$n.md" '.[$k] = $b' <<<"$out")
      else out=$(jq -c --arg k "$n" '.[$k] = null' <<<"$out"); fi || return 1
      continue
    fi
    a=$(jq -c .who <<<"$e") || return 1
    [ "$a" != null ] || a=$(timeout 60 gh api "repos/{owner}/{repo}/issues/$n" < /dev/null 2>/dev/null \
      | jq -ce '{authorAssociation: (.author_association | strings), author: {login: (.user.login | strings)}}') \
      || { echo "conveyor: who opened #$n cannot be read (gh api), so its release cannot be checked" >&2; return 1; }
    a=$(jq -r --argjson ow "${PACKOWNERS:-[]}" "$OPENEDBY"'openedby($ow).role' <<<"$a") || return 1
    [ "$a" = you ] || out=$(jq -c --arg k "$n" '.[$k] = null' <<<"$out") || return 1
  done
  jq -c --slurpfile o <(printf '%s' "$out") '$o[0] as $o | map((.number | tostring) as $k | if $o | has($k) | not then . elif $o[$k] == null then empty else .body = $o[$k] end)' <<<"$1"
}
# The issues relfixes() (lib/fulltest.sh) found by GitHub's search for `Release fix: <version>`, and each issue the
# search left out that the owner released with its sum after the red run ended (released {at, sum}) and whose kept text
# (RELBODIES) has that line: the search reads the body now, so an edit that took the line out after the yes would
# leave out a fix whose card builds the text of the yes (relbody()). An issue released before the run ended was opened
# before it too, so it is no fix (relfixlist()), and is not asked. An issue the pick held again after an edit (its
# entry has changed, or the record holds it: edited(), lib/pick.sh) is no fix when its body now has no such line, found
# by the search (which also finds the words inside other text) or not: no card builds the text of the yes, and the
# owner's next release keeps the body now, so it would be an open fix no card can close. One whose body now still has
# the line is left to relfixtexts(), as found. Each is asked of GitHub (gh api), as gh issue list
# gives it, with who opened it; relfixtexts() then reads it by the text of the yes. Such an issue deleted on GitHub (gh api
# says HTTP 404 or 410) is a closed fix with its kept text when the last read of the fixes (the run record's fixes)
# found it, as that read found it opened after the run's end (its createdAt here is its release time, also after the
# end); one that read did not find is left out, as when the time it was opened is not known. Fails when the control
# record, the last read's fixes or such an issue cannot be read (another gh failure), or the issues given are not an array.
relkept() { # <version> <the run's end> <issues json> [the last read's fixes json, as the run record keeps them]
  local c is ns n i add='' t e f at
  c=$(ctl) && is=$(jq -ce --arg v "$1" --slurpfile c <(printf '%s' "$c") "$RELFIXJQ"'$c[0] as $c | ($c.held // []) as $held | arrays
      | map(select((($c.released[.number | tostring] // null) as $r | ($r | type) == "object" and ($r.changed != null or (.number | IN($held[]))))
        and ((.body // "") | test(relfixre($v)) | not) | not))' <<<"$3") \
    && ns=$(jq -r --arg e "$2" --slurpfile is <(printf '%s' "$is") '($is[0] | arrays | map(.number)) as $have | (.held // []) as $held | .released | to_entries[]
      | select((.value | type) == "object" and .value.at > $e and .value.changed == null and (.key | tonumber | IN($have[], $held[]) | not)) | .key' <<<"$c") || return 1
  for n in $ns; do
    [ -f "$RELBODIES/$n.md" ] && jq -en --arg v "$1" --rawfile b "$RELBODIES/$n.md" "$RELFIXJQ"'$b | test(relfixre($v))' > /dev/null || continue
    t=$(mktemp) || return 1
    i=$(timeout 60 gh api "repos/{owner}/{repo}/issues/$n" < /dev/null 2>"$t" | jq -ce '{number: (.number | numbers), body: (.body // ""), createdAt: (.created_at | strings),
        state: (.state | strings | ascii_upcase), authorAssociation: (.author_association | strings), author: {login: (.user.login | strings)}}' 2>/dev/null)
    e=$(cat "$t" 2>/dev/null); rm -f "$t"
    if [ -z "$i" ] && [[ $e =~ \(HTTP\ (404|410)\) ]]; then
      f=$(jq -r --argjson n "$n" 'if type == "array" and all(.[]; type == "object") then any(.[]; .issue == $n) else error("not a list of fixes") end' <<<"${4:-[]}") \
        || { echo "conveyor: the last read of release $1's fixes (the run record's fixes) is not a list of fixes: ${4:0:200}" >&2; return 1; }
      at=$(jq -r --arg k "$n" '.released[$k] | select(.sum | strings) | .at' <<<"$c") || return 1
      [ "$f" = true ] && [ -n "$at" ] || { echo "conveyor: #$n, released with the line Release fix: $1, was deleted on GitHub before a read found it a fix: it is no fix" >&2; continue; }
      i=$(jq -cn --argjson n "$n" --arg at "$at" --rawfile b "$RELBODIES/$n.md" '{number: $n, body: $b, createdAt: $at, state: "CLOSED"}') || return 1
    fi
    [ -n "$i" ] || { echo "conveyor: #$n, released with the line Release fix: $1, cannot be read (gh api)${e:+: $e}" >&2; return 1; }
    add+=$i$'\n'
  done
  [ -n "$add" ] || { printf '%s\n' "$is"; return 0; }
  printf '%s\n%s' "$is" "$add" | jq -cs '.[0] + .[1:]'
}

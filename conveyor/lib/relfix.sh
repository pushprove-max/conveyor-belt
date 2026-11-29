# SPDX-License-Identifier: Apache-2.0
# The release limit's readers of the issues the owner released (sourced by lib/pick.sh): the fix list reads each one
# with the text the owner said yes to, and relyes() adds the approval lines the owner wrote since the release; ovlrel() gives the pick the text of a release made during the same-file check.
# relissue <n>: issue <n> of this repository with who opened it, as GitHub gives it to a graphql read (outside
# gh_write, the engine asks GitHub's API by graphql reads alone: t_ghwrite), {number, body, createdAt, state, authorAssociation, author:
# {login}}, the login null for an account deleted on GitHub. Returns 2 and prints nothing when GitHub answers that the
# repository has no such issue (deleted, or the number of a pull request); returns 1 and prints nothing when gh fails
# in another way or the answer is not of that shape, with gh's error text on stderr.
relissue() {
  local r j
  r=$(timeout 60 gh api graphql -F owner='{owner}' -F repo='{repo}' -F n="$1" -f query='query relIssue($owner: String!, $repo: String!, $n: Int!) {
    repository(owner: $owner, name: $repo) { nameWithOwner issue(number: $n) { number body createdAt state authorAssociation author { login } } } }' < /dev/null) || :
  j=$(jq -ce --argjson n "$1" 'if (.errors // []) == [] then .data.repository.issue | objects
      | select(.number == $n and (.createdAt | strings) and (.state | strings) and (.authorAssociation | strings))
      | {number, body: (.body // ""), createdAt, state, authorAssociation, author: {login: ((.author.login? | strings) // null)}}
    elif (.data.repository.nameWithOwner | strings) and .data.repository.issue == null and all(.errors[]; .type == "NOT_FOUND") then "NOT_FOUND"
    else empty end' <<<"$r" 2>/dev/null) || return 1
  [ "$j" != '"NOT_FOUND"' ] || return 2
  printf '%s\n' "$j"
}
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
    [ "$a" != null ] || a=$(relissue "$n" 2>/dev/null | jq -ce '{authorAssociation, author}') \
      || { echo "conveyor: who opened #$n cannot be read (gh api graphql), so its release cannot be checked" >&2; return 1; }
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
# the line is left to relfixtexts(), as found. Each is asked of GitHub (relissue()), as gh issue list
# gives it, with who opened it; relfixtexts() then reads it by the text of the yes. Such an issue deleted on GitHub
# (GitHub answers NOT_FOUND) is a closed fix with its kept text when the last read of the fixes (the run record's fixes)
# found it, as that read found it opened after the run's end (its createdAt here is its release time, also after the
# end); one that read did not find is left out, as when the time it was opened is not known. Fails when the control
# record, the last read's fixes or such an issue cannot be read (another gh failure), or the issues given are not an array.
relkept() { # <version> <the run's end> <issues json> [the last read's fixes json, as the run record keeps them]
  local c is ns n i add='' t e f at rc
  c=$(ctl) && is=$(jq -ce --arg v "$1" --slurpfile c <(printf '%s' "$c") "$RELFIXJQ"'$c[0] as $c | ($c.held // []) as $held | arrays
      | map(select((($c.released[.number | tostring] // null) as $r | ($r | type) == "object" and ($r.changed != null or (.number | IN($held[]))))
        and ((.body // "") | test(relfixre($v)) | not) | not))' <<<"$3") \
    && ns=$(jq -r --arg e "$2" --slurpfile is <(printf '%s' "$is") '($is[0] | arrays | map(.number)) as $have | (.held // []) as $held | .released | to_entries[]
      | select((.value | type) == "object" and .value.at > $e and .value.changed == null and (.key | tonumber | IN($have[], $held[]) | not)) | .key' <<<"$c") || return 1
  for n in $ns; do
    [ -f "$RELBODIES/$n.md" ] && jq -en --arg v "$1" --rawfile b "$RELBODIES/$n.md" "$RELFIXJQ"'$b | test(relfixre($v))' > /dev/null || continue
    t=$(mktemp) || return 1
    i=$(relissue "$n" 2>"$t"); rc=$?
    e=$(cat "$t" 2>/dev/null); rm -f "$t"
    if [ $rc = 2 ]; then
      f=$(jq -r --argjson n "$n" 'if type == "array" and all(.[]; type == "object") then any(.[]; .issue == $n) else error("not a list of fixes") end' <<<"${4:-[]}") \
        || { echo "conveyor: the last read of release $1's fixes (the run record's fixes) is not a list of fixes: ${4:0:200}" >&2; return 1; }
      at=$(jq -r --arg k "$n" '.released[$k] | select(.sum | strings) | .at' <<<"$c") || return 1
      [ "$f" = true ] && [ -n "$at" ] || { echo "conveyor: #$n, released with the line Release fix: $1, was deleted on GitHub before a read found it a fix: it is no fix" >&2; continue; }
      i=$(jq -cn --argjson n "$n" --arg at "$at" --rawfile b "$RELBODIES/$n.md" '{number: $n, body: $b, createdAt: $at, state: "CLOSED"}') || return 1
    fi
    [ -n "$i" ] || { echo "conveyor: #$n, released with the line Release fix: $1, cannot be read (gh api graphql)${e:+: $e}" >&2; return 1; }
    add+=$i$'\n'
  done
  [ -n "$add" ] || { printf '%s\n' "$is"; return 0; }
  printf '%s\n%s' "$is" "$add" | jq -cs '.[0] + .[1:]'
}
# relbody()'s issue json with its body as kept at the release, then each `Visible change approved:` line of the text
# now that the release text has fewer of, as many more as it has, but no more than the owner's copies of it: those
# saved by the account gh is signed in as (the Board's) or by the repository's owner, as who opened or last saved the
# issue says nothing of who wrote a line (as benefityes(), lib/benefit.sh). The owner's copies are counted, from the
# last version with the released text, in each step to the next version with text: the owner's
# save adds each copy it adds and takes off each copy it removes (theirs first, as it cannot be told which copy went);
# an outsider's adds none, and its removal leaves the owner's copies while the text has that many. A version deleted
# from the history has no text: a step over one is taken as one save, and when an outsider saved in it, it leaves no
# owner's copy (it may have removed them and written its own); a deleted version before it leaves the yes. A version
# deleted after the last one with the released text, and saved (editedAt, not when it was deleted) no later than the
# kept text was written (the mtime of RELBODIES/<issue>.md: at the release, or when the same-file check's own Depends
# on line replaced it, relkeep() in lib/pick.sh, each after GitHub saved that text; the release time in the control
# record stays at the release), may have been the kept text, and the owner's saves before it then came before it: the
# count is the least of those from each such start. One saved after that is not a start. History that cannot be read
# (more than 100 versions, a version with no save time, a kept text with no mtime, a version with no text that is not deleted, a newest version that is
# not the text, a first not saved by the author, no version with the released text, as when it was deleted: the
# owner's copies before the release would count again) adds no line, nor does gh failing (said on stderr): the card then
# waits for the yes, and the next turn reads again.
relyes() { # <issue> <the issue json>
  local q t
  [[ $1 =~ ^[0-9]+$ ]] || { echo "conveyor: relyes: '$1' is no issue number" >&2; return 1; }
  t=$(p_stat "$RELBODIES/$1.md") && t=${t##* } && [[ $t =~ ^[0-9]+$ ]] \
    || { echo "conveyor: relyes: #$1: when its kept text ($RELBODIES/$1.md) was written cannot be read" >&2; return 1; }
  q=$(gh api graphql -F owner='{owner}' -F repo='{repo}' -f query="query(\$owner: String!, \$repo: String!) { viewer { login }
    repository(owner: \$owner, name: \$repo) { owner { login } i$1: issue(number: $1) { number body author { login } userContentEdits(first: 100) { totalCount nodes { editedAt deletedAt diff editor { login } } } } } }") \
    && jq -e '.data.viewer.login | strings' >/dev/null 2>&1 <<<"$q" || { echo "conveyor: #$1: who wrote its approval lines since your yes could not be read (gh api graphql); none is counted" >&2; q='{}'; }
  jq -c --rawfile b "$RELBODIES/$1.md" --slurpfile r <(printf '%s\n' "$q") --arg k "i$1" --argjson kt "$t" '$r[0] as $r | ($kt | todate) as $at
    | def yes: [splits("\r?\n") | select(startswith("Visible change approved:"))];
    def times($a): [yes[] | select(. == $a)] | length;
    ($r.data.repository[$k]? // null) as $i | [$r.data.viewer.login?, $r.data.repository.owner.login? | strings] as $who
    | ($i.body? // "") as $now | ($i.userContentEdits.totalCount? // -1) as $n
    | (if $i == null then [] elif $n == 0 then [{by: $i.author.login?, at: "", text: $now}]
      else $i.userContentEdits.nodes // [] | sort_by(.editedAt) | map({by: .editor.login?, at: .editedAt, gone: (.deletedAt != null), text: (if .deletedAt == null then .diff else null end)}) end) as $v
    | (if $v != [] and $n == (if $n == 0 then 0 else $v | length end) and all($v[]; .at | type == "string")
        and all($v[]; if .gone == true then .text == null else .text | type == "string" end)
        and $v[-1].text == $now and $v[0].by == $i.author.login?
      then ([range($v | length) | select($v[.].gone != true and $v[.].text == $b)] | last) as $s | if $s == null then [] else
        [$now | yes | unique[] | . as $a | ($now | times($a)) - ($b | times($a)) as $more | select($more > 0)
        | (def c($j; $g): if $j == $g then $b | times($a) elif $v[$j].gone == true then null else $v[$j].text | times($a) end;
            [($s, (range($s + 1; $v | length) | select($v[.].gone == true and $v[.].at <= $at))) as $g
            | [$g, (range($g + 1; $v | length) | select(c(.; $g) != null))] as $k
            | reduce range(1; $k | length) as $i (0; $v[$k[$i - 1] + 1:$k[$i] + 1] as $r | (c($k[$i]; $g) - c($k[$i - 1]; $g)) as $d
              | all($r[]; .by | IN($who[])) as $own
              | (if $own then (if $d > 0 then . + $d else [. + $d, 0] | max end) elif any($r[]; .gone == true) then 0 else . end)
              | [., c($k[$i]; $g)] | min)] | min) as $t
        | range([$more, $t] | min) as $_ | $a] end
      else [] end) as $add
    | .body = $b + (if $add == [] then "" else "\n\n" + ($add | join("\n")) end)' <<<"$2"
}
# After the same-file check's call (overlap(), lib/pick.sh): an issue the owner released again while it ran (its entry,
# not held, has a sum or a time (at: a release of the old text) the record overlap() was given did not have) has in OVL
# its old text, which the pick holds (edited()), or a text the check did not judge. It gets the text kept at that
# release (RELBODIES); unless the check judged that text, the turn starts no
# card (OVLN 0) and waits (run()'s waits: else a `run` ends here, runends()), and the next one judges it (OVL_SEEN),
# unless this check's answer made it wait (overlap(): OVL_SEEN[<issue>]).
# shellcheck disable=SC2034 # waits is run()'s (lib/run.sh)
ovlrel() { # <the control record overlap() was given> <the cards on the belt json> <the issues judged json>
  local c x n s f
  c=$(ctl 2>/dev/null) && [ -n "$c" ] || return 0
  x=$(jq -r --argjson c "$c" --argjson o "${1:-null}" '.[] | .number as $n | ($n | tostring) as $k
      | ($c.released[$k] // null) as $r | ($o.released[$k]? // null) as $p
      | select(($r | type) == "object" and $r.changed == null and ($r.sum | type) == "string"
        and ($n | IN(($c.held // [])[]) | not)
        and (($p | type) != "object" or $p.changed != null or $p.sum != $r.sum or $p.at != $r.at or ($n | IN(($o.held? // [])[]))))
      | "\($n)\t\($r.sum)"' <<<"$OVL" 2>/dev/null) || return 0
  while IFS=$'\t' read -r n s; do
    f=$RELBODIES/$n.md; [ -n "$n" ] && [ "$(p_sha256 < "$f" 2>/dev/null)" = "$s" ] || continue
    # OVL has that text already: the check judged it when it queued the issue (<the issues judged>); else (held in the
    # check's record, so not queued) the pick would start it unjudged.
    if [ "$(jq -j --argjson n "$n" '.[] | select(.number == $n) | .body // ""' <<<"$OVL" | p_sha256)" = "$s" ]; then
      ! jq -e --argjson n "$n" 'index($n) != null' <<<"${3:-[]}" >/dev/null 2>&1 || continue
    else OVL=$(jq -c --argjson n "$n" --rawfile b "$f" 'map(if .number == $n then .body = $b else . end)' <<<"$OVL") || return 0; fi
    OVLN=0 waits=1; unset 'OVL_SEEN[$n $2]'
    echo "conveyor: you released a new text of #$n while the same-file check ran; no card starts in this turn, and the next turn picks from that text" >&2
  done <<<"$x"
}

# SPDX-License-Identifier: Apache-2.0

# Quote the report and state files so neither can supply an engine heading or hold.
outsidequote() { # <variable>
  local -n value=$1
  value=${value//$'\r\n'/$'\n'}
  value=${value//$'\r'/$'\n'}
  value="> ${value//$'\n'/$'\n'> }"
}

# The evidence a DONE-OUTSIDE line names, as its reviewer is given it: a Claude or OpenCode reviewer has no shell or
# web, and reads no folder outside the worktree. Each issue it names (#<n>, of the first 50 distinct numbers, the
# card's own then left out) as GitHub gives it, its body cut to 2000 characters; a range (#<a> to #<b>, through, - or
# .., of at most 50) is each issue in it. Each path under conveyor/state/ it names (a file, or a folder's files), read from the state folder,
# 4000 characters a file and 40000 in all: the files it names first, in the order it names them, so a big folder named
# before a file does not leave the file out, then the folders. In a folder, the files the session changed (at or after
# its start, the time of the <worktree>.before that session() writes as it begins) first, the smallest first, so the
# records it wrote come before older files and session logs; the files the limit leaves out are counted. What cannot
# be read says so. Each issue comment it names (outsidecomments(), the first 10, the count of the rest given) as GitHub
# gives it, read from this repository's remote: its author, time and body cut to 4000 characters, under the issue it is
# on, the card's own too (#3160); "GitHub did not give this comment." when it cannot be read; with no text, the issue
# GitHub gives it on when that is not the issue the line names it under (its `issue_url`), or, for a link, when that
# issue is not in the link's owner and repository (bug: a link to another repository's issue of the same number showed
# this repository's comment). Each issue ends with its hold, as the snapshot's held list gives it, read once at the review (outsidesnap(), outsideholds()); "hold not read" when no snapshot read, and the review goes on. Each line of an issue's text or a file is quoted (`> `; bug: one forged a `Conveyor:` hold line and an issue heading).
outsidefacts() { # <DONE-OUTSIDE line> <the card's issue> [<the session's start, epoch seconds>]
  local w i j f p s m o='' left=40000 more ns hs h q nm cs c k ev
  ev=$(outsideevidence "$1")
  ns=$(outsidenums "$ev")
  [ -z "$ns" ] || hs=$(outsidesnap | outsideholds "$ns" 2>/dev/null) || hs=''
  for i in $ns; do
    [ "$i" != "$2" ] || continue
    j=$(gh_run --timeout 20 issue view "$i" --json number,title,state,body 2>/dev/null </dev/null \
      | jq -er 'objects | select(.number) | "\(.title) (\(.state))\n\(.body // "" | .[0:2000])" | [splits("\r\n|\r|\n") | "> " + .] | join("\n")' 2>/dev/null) || j="GitHub did not give this issue."
    h=$(awk -F'\t' -v i="$i" '$1 == i { print $2; exit }' <<<"${hs:-}"); o+=$'\n\n## Issue #'"$i"$'\n'"$j"$'\n'"Conveyor: ${h:-hold not read}"
  done
  while IFS= read -r w; do
    p=$ST/${w#conveyor/state/}; p=${p%/}
    [[ $w != *..* ]] && [ -e "$p" ] || { o+=$'\n\n## '"$w"$'\nThe state folder has no such file.'; continue; }
    more=0
    while read -r s m f; do
      [ "$left" -gt 0 ] || { more=$((more + 1)); continue; }
      j=$(head -c 4000 "$f" 2>/dev/null) && q=1 || { j="It cannot be read."; q=''; }
      j=${j:0:$left}
      left=$((left - ${#j}))
      [ -z "$q" ] || outsidequote j
      nm=${f#"$ST"/}; o+=$'\n\n## conveyor/state/'"${nm//[[:cntrl:]]/?}"$'\n'"$j" # a control character of the name shows as ? (bug: a CR forged a heading)
    done < <(find "$p" -type f 2>/dev/null | while IFS= read -r f; do s=$(p_stat "$f") && echo "$s $f"; done \
      | awk -v t="${3:-0}" '{ print ($2 >= t ? 0 : 1), $0 }' | LC_ALL=C sort -k1,1n -k2,2n -k4 | cut -d' ' -f2-)
    [ "$more" = 0 ] || o+=$'\n\n'"The limit of 40000 characters left out $more more files of $w."
  done < <(grep -oE "$OUTSIDESTATEPATH" <<<"$ev" | awk '!s[$0]++ && ++n <= 20' \
    | while IFS= read -r w; do p=$ST/${w#conveyor/state/}; s=1; [[ $w == *..* ]] || [ ! -f "${p%/}" ] || s=0; echo "$s $w"; done \
    | LC_ALL=C sort -s -k1,1n | cut -d' ' -f2-)
  cs=$(outsidecomments "$ev"); k=0
  while IFS=$'\t' read -r i c rp; do
    [ -n "$c" ] || continue; k=$((k + 1)); [ "$k" -le 10 ] || continue
    # The gh call ends its line at the ), the one REST read shape the privacy scan (t_ghwrite) accepts.
    j=$(</dev/null gh_run --timeout 20 api "repos/{owner}/{repo}/issues/comments/$c" 2>/dev/null) \
      && j=$(jq -er --arg i "$i" --arg rp "$rp" 'objects | select(.id) | (.issue_url // "" | strings | capture("/repos/(?<r>[^/]+/[^/]+)/issues/(?<n>[0-9]+)$") // {r: "", n: ""}) as $u
        | ($u.n // "") as $on | ($u.r // "") as $or
        | if $on != $i then "GitHub gives this comment on \(if $on == "" then "no issue it names" else "issue #\($on)" end), not on issue #\($i): its text is not shown."
          elif $rp != "" and ($or | ascii_downcase) != ($rp | ascii_downcase) then "GitHub gives this comment on \(if $or == "" then "no repository it names" else "\($or)#\($on)" end), not on \($rp)#\($i), which the link names: its text is not shown."
          else "By \(.user.login // "an unknown author") at \(.created_at // "an unknown time"):\n\(.body // "" | .[0:4000])" | [splits("\r\n|\r|\n") | "> " + .] | join("\n") end' 2>/dev/null <<<"$j") \
      || j="GitHub did not give this comment."
    o+=$'\n\n## Comment '"$c on issue #$i"$'\n'"$j"
  done <<<"$cs"
  [ "$k" -le 10 ] || o+=$'\n\n'"The line named $((k - 10)) more comments, which the engine did not read: it reads at most 10."
  [ -z "$o" ] || printf '\n\n# The evidence the line names, read by the engine: the issues and comments from GitHub, the files from the state folder%s' "$o"
}

# A card whose session did the issue's work outside the repository, and whose reviewer confirmed it: the issue is
# closed with the session's report as its comment, then the closed line, its reason saying the work was done
# outside the repository, is written; a card of issue 0 closes no issue. Prints the reason when it fails.
doneoutside() { # <card> <issue> <DONE-OUTSIDE line> <the session's report>
  local err l
  l=$(line "$1" "$2" closed ok "$(jq -cn --arg r "Done outside the repository: $3" --argjson e "$(ending)" --argjson w "$(waited)" '{reason:$r} + $e + $w')") \
    || { echo "the engine cannot make the closed line, so it did not close the issue"; return 1; }
  [ "$2" = 0 ] || err=$(gh_write issue close "$2" --comment "Conveyor card $1 changed no tracked file: it did this issue's work outside the repository, and the reviewer confirmed it."$'\n\n'"${4:0:60000}" 2>&1 >/dev/null) \
    || { echo "the reviewer confirmed that the work was done outside the repository. The engine could not close the issue:${err:0:400}"; return 1; } # issue 0 (a follow-up with no issue): no close
  append "$l" || { echo "the engine closed the issue, but it could not write the closed line"; return 1; }
}

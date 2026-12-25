# SPDX-License-Identifier: Apache-2.0
declare -F gh_run >/dev/null 2>&1 || . "${BASH_SOURCE[0]%/*}/tracker.sh" || return 1 # gh_run()
# The release limit's readers of the issues the owner released (sourced by lib/pick.sh): the fix list reads each one
# with the text the owner said yes to, and relyes() adds the approval lines the owner wrote since the release; ovlrel() gives the pick the text of a release made during the same-file check.
# relissue <n>: issue <n> of this repository with who opened it, as GitHub gives it to a graphql read (outside
# gh_write, the engine asks GitHub's API by graphql reads alone: t_ghwrite), {number, body, createdAt, state, authorAssociation, author:
# {login}}, the login null for an account deleted on GitHub. Returns 2 and prints nothing when GitHub answers that the
# repository has no such issue (deleted, or the number of a pull request); returns 1 and prints nothing when gh fails
# in another way or the answer is not of that shape, with gh's error text on stderr.
relissue() {
  local r j tt=github err
  if declare -F _tracker_type >/dev/null 2>&1; then tt=$(_tracker_type); fi
  if [ "$tt" != github ] && declare -F tracker_call >/dev/null 2>&1; then
    err=$(mktemp) || return 1
    r=$(tracker_call get_issue "{\"number\": $1}" 2>"$err"); local rc=$?
    if [ "$rc" != 0 ]; then
      if grep -qiE 'not[ _-]?found|HTTP 404' "$err"; then rm -f "$err"; return 2; fi
      cat "$err" >&2; rm -f "$err"; return 1
    fi
    rm -f "$err"
    jq -ce --argjson n "$1" 'objects | select(.number == $n and (.createdAt | strings) and (.state | strings))
      | {number, body: (.body // ""), createdAt, state, authorAssociation: (.authorAssociation // "NONE"), author: {login: ((.author.login? | strings) // null)}}' <<<"$r" 2>/dev/null || return 1
    return 0
  fi
  r=$(gh_run --timeout 60 api graphql -F owner='{owner}' -F repo='{repo}' -F n="$1" -f query='query relIssue($owner: String!, $repo: String!, $n: Int!) {
    repository(owner: $owner, name: $repo) { nameWithOwner issue(number: $n) { number body createdAt state authorAssociation author { login } } } }' < /dev/null) || :
  j=$(jq -ce --argjson n "$1" 'if (.errors // []) == [] then .data.repository.issue | objects
      | select(.number == $n and (.createdAt | strings) and (.state | strings) and (.authorAssociation | strings))
      | {number, body: (.body // ""), createdAt, state, authorAssociation, author: {login: ((.author.login? | strings) // null)}}
    elif (.data.repository.nameWithOwner | strings) and .data.repository.issue == null and all(.errors[]; .type == "NOT_FOUND") then "NOT_FOUND"
    else empty end' <<<"$r" 2>/dev/null) || return 1
  [ "$j" != '"NOT_FOUND"' ] || return 2
  printf '%s\n' "$j"
}
# relfixown <fixes json> <control record>: the closed fix issues whose author the control record lets start (heldnew()
# not true, adopted(), lib/control.sh), asked of GitHub (relissue(), above) as gh issue list has no author
# association; one deleted on GitHub is left out (a card of it still holds the pick). Else a failure fails, naming it.
# Called by relfixes() (lib/fulltest.sh).
relfixown() {
  local n a out='[]'
  for n in $(jq -r '.[] | select(.state == "closed") | .issue | numbers' <<<"$1"); do
    a=$(relissue "$n" 2>/dev/null) || { [ $? = 2 ] && continue; false; } \
      && out=$(jq -ce --argjson n "$n" --argjson ow "${PACKOWNERS:-[]}" --argjson c "$2" --argjson o "$out" "$OPENEDBY"'
        if heldnew($ow; $c) then $o else $o + [$n] end' <<<"$a") \
      || { echo "conveyor: who opened fix issue #$n could not be read (gh api graphql, issue $n)" >&2; return 1; }
  done
  printf '%s\n' "$out"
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
# search left out that the owner released with its sum (released {at, sum}) and whose kept text (RELBODIES) has that
# line: the search reads the body now, so an edit that took the line out after the yes would leave out a fix whose
# card builds the text of the yes (relbody()). An issue released after the run started is always asked; one released
# before the start is asked when the last read's fixes list it, when a card for it landed or closed after the start,
# or when a card for it has not landed or closed yet (active or blocked). One released before the start with no such
# card and not in the last read's fixes is skipped. An issue the pick held again after an edit (its entry has changed,
# or the record holds it: edited(), lib/pick.sh) is no fix when its body now has no such line, found by the search
# (which also finds the words inside other text) or not: no card builds the text of the yes, and the owner's next
# release keeps the body now, so it would be an open fix no card can close. One whose body now still has the line is
# left to relfixtexts(), as found. Each is asked of GitHub (relissue()), as gh issue list gives it, with who opened
# it; relfixtexts() then reads it by the text of the yes. Such an issue deleted on GitHub (GitHub answers NOT_FOUND)
# is emitted as a closed fix with its kept text and release time when the last read of the fixes (the run record's
# fixes) found it, so relfixlist() keeps it via that list even when released before the run's start; one that read
# did not find is left out. Fails when the control record, the card records, the last read's fixes or such an issue
# cannot be read (another gh failure), or the issues given are not an array.
relkept() { # <version> <the run's start> <issues json> [the last read's fixes json, as the run record keeps them]
  local c is ns n i add='' t e f at rc cs ce seen
  c=$(ctl) && is=$(jq -ce --arg v "$1" --slurpfile c <(printf '%s' "$c") "$RELFIXJQ"'$c[0] as $c | ($c.held // []) as $held | arrays
      | map(select((($c.released[.number | tostring] // null) as $r | ($r | type) == "object" and ($r.changed != null or (.number | IN($held[]))))
        and ((.body // "") | test(relfixre($v)) | not) | not))' <<<"$3") \
    && ns=$(jq -r --slurpfile is <(printf '%s' "$is") '($is[0] | arrays | map(.number)) as $have | (.held // []) as $held | .released | to_entries[]
      | select((.value | type) == "object" and .value.changed == null and (.key | tonumber | IN($have[], $held[]) | not))
      | "\(.key)\t\(.value.at // "")"' <<<"$c") || return 1
  while IFS=$'\t' read -r n at; do
    [ -n "$n" ] || continue
    [ -f "$RELBODIES/$n.md" ] && jq -en --arg v "$1" --rawfile b "$RELBODIES/$n.md" "$RELFIXJQ"'$b | test(relfixre($v))' > /dev/null || continue
    if [ -z "$at" ] || [[ ! "$at" > "$2" ]]; then
      if [ -z "${seen+x}" ]; then
        f=$(jq -c 'if type == "array" and all(.[]; type == "object") then map(.issue | numbers) else error("not a list of fixes") end' <<<"${4:-[]}") \
          || { echo "conveyor: the last read of release $1's fixes (the run record's fixes) is not a list of fixes: ${4:0:200}" >&2; return 1; }
        cs=$(stdb ask lines cards) && ce=$(endedrecs) || return 1
        seen=$(printf '%s\n%s' "$ce" "$cs" | jq -cs --arg s "$2" --argjson f "$f" '($f
          + map(select((.step | IN("landed", "closed")) and (.time // "") > $s) | .issue | numbers)
          + (map(select(.step | IN("push", "pushed", "issue", "bugproof", "whole") | not)) | group_by(.card)
            | map(select(any(.[]; .step | IN("filed", "landed", "closed")) | not) | .[].issue | numbers))) | unique') || return 1
      fi
      jq -en --argjson n "$n" --argjson s "$seen" '$n | IN($s[])' > /dev/null || continue
    fi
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
  done <<<"$ns"
  [ -n "$add" ] || { printf '%s\n' "$is"; return 0; }
  printf '%s\n%s' "$is" "$add" | jq -cs '.[0] + .[1:]'
}
# relbody()'s issue json with its body as kept at the release, then each `Visible change approved:` line of the text
# now, as many times as the owner's copies of it counted since the kept text, but no more than the text now has: those
# saved by the account gh is signed in as (the Board's) or by the repository's owner, as who opened or last saved the
# issue says nothing of who wrote a line (as benefityes(), lib/benefit.sh). The owner's copies are counted, from the
# kept text's place in the history (below; a later version with the same text is no start), in each step to the next
# version with text: the owner's
# save adds each copy it adds and takes off each copy it removes (theirs first, as it cannot be told which copy went);
# an outsider's adds none, and its removal leaves the owner's copies while the text has that many. A version deleted
# from the history has no text: a step over one is taken as one save. When only outsiders saved in it, it is an
# outsider's save; when the owner and an outsider both saved in it, or a save in it has no known login, it leaves no
# owner's copy (the owner may have taken theirs out and the outsider written its own); a deleted version before it
# leaves the yes. The count
# starts at the kept text's place in the history, RELBODIES/<issue>.rev (relrev()), with the text at that place
# (RELBODIES/<issue>.revtext when the kept text is not that version, as after the owner's decision: relrevput()),
# and the lines follow the kept text: that version may be deleted since,
# and any other version, deleted or not, is not a start. No clock is read. History that cannot be read (more than 100
# versions, a version with no save time, a version with no text that is not deleted, a newest version that is not the
# text, a first not saved by the author; said on stderr, also when it grew past 100 since the place was kept), no kept
# place (an empty one: the history had more than 100 versions when it was read, relrev()), or a kept place that is past the history or whose version
# still has text that is not the kept text (the owner's copies before the release would count again) adds no line, nor
# does gh failing. For a queue refresh, a failed or incomplete read leaves the saved queue untouched.
relyes() { # <issue> <the issue json> [release record for the queue]
  local q p t long="conveyor: #$1: its edit history has more than 100 versions, so no line added since your yes counts"
  [[ $1 =~ ^[0-9]+$ ]] || { echo "conveyor: relyes: '$1' is no issue number" >&2; return 1; }
  p=$(cat "$RELBODIES/$1.rev" 2>/dev/null) && [[ $p =~ ^[0-9]+$ ]] \
    || { if [ -z "$p" ] && [ -e "$RELBODIES/$1.rev" ]; then echo "$long" >&2
      else echo "conveyor: #$1: the place of the text you said yes to in its edit history is not kept, so no line added since counts; release it again" >&2; fi; p=''; }
  # No kept place: no line can count, so GitHub is not asked (bug: each check of the changed body asked it for nothing).
  if [ -z "$p" ]; then q='{}'
  elif q=$(relhist "$1"); then
    # A kept place with a history that grew past relhist()'s read since, or that is not whole now: say why no line counts.
    local history
    history=$(jq -r --arg k "i$1" "$RELVJQ"'(.data.repository[$k]? // null) as $i
        | if rellong($i) then "long" elif relv($i) == null then "part" else "" end' <<<"$q") || return 1
    case $history in
      long) echo "$long" >&2 ;;
      part)
        if [ -n "${3:-}" ]; then
          echo "conveyor: #$1: its edit history could not be read whole, so the saved queue stays as it was" >&2
          return 1
        fi
        echo "conveyor: #$1: its edit history could not be read whole, so no line added since your yes counts" >&2 ;;
    esac
  else
    if [ -n "${3:-}" ]; then
      echo "conveyor: #$1: who wrote its approval lines since your yes could not be read (gh api graphql), so the saved queue stays as it was" >&2
      return 1
    fi
    echo "conveyor: #$1: who wrote its approval lines since your yes could not be read (gh api graphql); none is counted" >&2
    q='{}'
  fi
  t=$RELBODIES/$1.md; [ ! -e "$RELBODIES/$1.revtext" ] || t=$RELBODIES/$1.revtext
  jq -c --argjson release "${3:-null}" --rawfile b "$t" --rawfile kept "$RELBODIES/$1.md" --slurpfile r <(printf '%s\n' "$q") --arg k "i$1" --arg p "$p" "$RELVJQ"'$r[0] as $r
    | def yes: [splits("\r?\n") | select(startswith("Visible change approved:"))];
    def times($a): [yes[] | select(. == $a)] | length;
    ($r.data.repository[$k]? // null) as $i | [$r.data.viewer.login?, $r.data.repository.owner.login? | strings] as $who
    | ($i.body? // "") as $now | (relv($i) // []) as $v
    | (if $v != [] then (($p | select(test("^[0-9]+$")) | tonumber) // null) as $s
        | if $s == null or $s >= ($v | length) or ($v[$s].gone != true and $v[$s].text != $b) then [] else
        [$now | yes | unique[] | . as $a
        | (def c($j): if $j == $s then $b | times($a) elif $v[$j].gone == true then null else $v[$j].text | times($a) end;
            [$s, (range($s + 1; $v | length) | select(c(.) != null))] as $k
            | reduce range(1; $k | length) as $i (0; $v[$k[$i - 1] + 1:$k[$i] + 1] as $r | (c($k[$i]) - c($k[$i - 1])) as $d
              | all($r[]; .by | IN($who[])) as $own
              | (if $own then (if $d > 0 then . + $d else [. + $d, 0] | max end)
                elif any($r[]; .gone == true) and any($r[]; (.by | type) != "string" or (.by | IN($who[]))) then 0 else . end)
              | [., c($k[$i])] | min)) as $t
        | range($t) as $_ | $a] end
      else [] end) as $add
    | (if $add == [] then "" else "\n\n" + ($add | join("\n")) end) as $extra
    | if $release == null then .body = $kept + $extra else {$release, $extra} end' <<<"$2"
}
# <issue>'s edit history as GitHub's GraphQL API gives it, with who asks (viewer) and the repository's owner; fails
# when gh fails or gives no viewer.
relhist() { # <issue>
  local q
  q=$(gh_run api graphql -F owner='{owner}' -F repo='{repo}' -f query="query(\$owner: String!, \$repo: String!) { viewer { login }
    repository(owner: \$owner, name: \$repo) { owner { login } i$1: issue(number: $1) { number body createdAt author { login } userContentEdits(first: 100) { totalCount nodes { editedAt deletedAt diff editor { login } } } } } }") \
    && jq -e '.data.viewer.login | strings' >/dev/null 2>&1 <<<"$q" && printf '%s\n' "$q"
}
# relv(<the issue of relhist()>): its versions oldest first, [{by, at, gone, text}] (with no edit, the text as opened;
# a deleted version has no text), or null when the history cannot be read whole (relyes()). rellong(<the issue>): true
# when GitHub gives more versions than relhist() reads (100), as relyes() and relrev() both read it.
RELVJQ='def rellong($i): ($i.userContentEdits.totalCount? // 0) as $t | ($t | type) == "number" and $t > 100;
  def relv($i): ($i.body? // "") as $now | ($i.userContentEdits.totalCount? // -1) as $n
  | (if $i == null then [] elif $n == 0 then [{by: $i.author.login?, at: "", text: $now}]
    else $i.userContentEdits.nodes // [] | sort_by(.editedAt) | map({by: .editor.login?, at: .editedAt, gone: (.deletedAt != null), text: (if .deletedAt == null then .diff else null end)}) end)
  | if . != [] and $n == (if $n == 0 then 0 else length end) and all(.[]; .at | type == "string")
      and all(.[]; if .gone == true then .text == null else .text | type == "string" end)
      and .[-1].text == $now and .[0].by == $i.author.login? then . else null end; '
# The place (from 0, oldest first) in <issue>'s history (relyes()) of <the text file>, the text the release (relsums(),
# lib/control.sh) or the same-file check's own Depends on line (relkeep(), lib/pick.sh) is about to keep, or kept with
# no place (later: relrevs(), below), as RELBODIES/<issue>.rev: the newest version, read in the same answer as the
# issue's body now, which must be that text. That version was saved at or after the one whose text was kept, with the
# same text, so an older version with that text (a copy saved before the release) is never taken for it, even when
# GitHub gives the kept version as deleted (the history is then not read whole: relv()); no clock is compared. With
# later, the body now may be another text (the owner's yes added since): the place is the newest version with that
# text, and none when a version after it is deleted, as the kept version may be that one and the found one a copy
# saved before it. Prints the place. Fails
# with 2, said on stderr and nothing printed, when GitHub gives more than 100 versions (relhist() reads 100, and the
# count only grows): no place can be read, the caller keeps an empty one (relyes() then counts no line) and the
# release goes on. Fails with 1, said on stderr, when gh fails, the history cannot be read whole, or no version gives
# the place: the caller keeps the text with no place, and the issue reader tries again (relrevs(), below); until then,
# no line counts.
relrev() { # <issue> <the text file> [later]
  local q p
  q=$(relhist "$1") && p=$(jq -ern --rawfile b "$2" --slurpfile r <(printf '%s\n' "$q") --arg k "i$1" --arg later "${3:-}" "$RELVJQ"'($r[0].data.repository[$k]? // null) as $i
      | if rellong($i) then "long" else relv($i) | arrays | . as $v
        | ([range(length) | select($v[.].text == $b)] | last) as $j
        | select($j != null and ($j == ($v | length) - 1 or ($later == "later" and all($v[$j + 1:][]; .gone != true)))) | $j end') \
    || { echo "conveyor: #$1: its edit history could not be read whole (gh api graphql), or its text changed since it was read, so the place of the text you said yes to is not known yet; the issue reader tries again" >&2; return 1; }
  [ "$p" != long ] || { echo "conveyor: #$1: its edit history has more than 100 versions, so a line added to it later does not count as your yes" >&2; return 2; }
  printf '%s\n' "$p"
}
# The place relrev() reads for <the text file>, written beside the kept one as RELBODIES/<issue>.rev.new: the place, or
# an empty line when the history has more than 100 versions; no file when it could not be read. Fails only when the
# file cannot be written. relrevput() then keeps it, or, with no file, removes the kept place: it was the place of the
# text kept before.
relrevnew() { # <issue> <the text file> [later] [the file to write, in place of RELBODIES/<issue>.rev.new]
  local p r f=${4:-$RELBODIES/$1.rev.new}
  rm -f "$f" || return 1
  p=$(relrev "$1" "$2" "${3:-}"); r=$?
  case $r in 0 | 2) printf '%s\n' "$p" > "$f" ;; 1) return 0 ;; *) return 1 ;; esac
}
# With [the text file], the text at that place is kept as RELBODIES/<issue>.revtext, when the kept text is not that
# version (the owner's decision added to the text of the yes: carddecideissue(), lib/testcardact.sh); with none, it is
# removed, as the kept text is the version at the place.
relrevput() { # <issue> [the file relrevnew() wrote, in place of RELBODIES/<issue>.rev.new] [the text file]
  local f=$RELBODIES/$1.rev n=${2:-$RELBODIES/$1.rev.new} t=${3:-}
  if [ -z "$t" ]; then rm -f "$f"text || return 1; elif [ "$t" != "$f"text ]; then mv -f "$t" "$f"text || return 1; fi
  if [ -e "$n" ]; then mv -f "$n" "$f"; else rm -f "$f"; fi
}
# The pick's read again (rehold(), lib/pick.sh) of the place of each kept text (RELBODIES) that has none, as its read at
# the release (relsums(), lib/control.sh) or at the same-file check's Depends on line (relkeep(), lib/pick.sh) failed:
# read for each open issue whose kept text has the sum of its released entry in <the control record>, which does not
# hold it or mark it changed, also when the body now is another text (relrev() later), so one failed read of GitHub,
# or a release kept before places were, does not lose the owner's yes added since. A failed read is said on stderr
# and the reader reads again. An empty place (more than 100 versions) is not read again. Under the records' lock,
# but for the read of GitHub: the reader (queueissues()) or a standalone plan asks with read outside the lock, which
# writes each place as RELBODIES/<issue>.rev.pick, then with put under it, which keeps each such place and reads none.
# The text read for is the one at the place (RELBODIES/<issue>.revtext, relrevput()) when it is kept, else the kept text.
relrevs() { # <open issues json> <the control record> [read | put]
  local n f s t
  [[ $2 == *'"sum":"'* ]] || return 0 # no release keeps a sum: no jq for it, as in edited()
  for n in $(jq -r --argjson c "$2" '.[] | (.number | tostring) as $k | select(($c.released[$k] | objects | .sum | type) == "string"
      and $c.released[$k].changed == null and (.number | IN(($c.held // [])[]) | not)) | $k' <<<"$1"); do
    f=$RELBODIES/$n
    [ -e "$f.md" ] && [ ! -e "$f.rev" ] || continue
    s=$(p_sha256 < "$f.md") && [ -n "$s" ] && [ "$s" = "$(jq -r --arg k "$n" '.released[$k].sum' <<<"$2")" ] || continue
    t=''; [ ! -e "$f.revtext" ] || t=$f.revtext
    case ${3:-} in
      read) relrevnew "$n" "${t:-$f.md}" later "$f.rev.pick" ;;
      put) [ ! -e "$f.rev.pick" ] || relrevput "$n" "$f.rev.pick" ${t:+"$t"} ;;
      *) relrevnew "$n" "${t:-$f.md}" later && relrevput "$n" "" ${t:+"$t"} ;;
    esac || echo "conveyor: #$n: the place of the text you said yes to could not be kept in $RELBODIES; the reader reads it again" >&2
  done
}
# Read the release history outside the pick. Keep only the extra approval lines for this release.
queueissues() { # <control values before the read>
  local FIELDS=$FIELDS,comments list n release yes checks
  list=$(openissues "$FIELDS") || return 1
  if [[ $1 == *'"sum":'* ]]; then
    relrevs "$list" "$1" read || return 1
    if compgen -G "$RELBODIES/*.rev.pick" >/dev/null; then
      lockedfor issues relrevs "$list" "$1" put || return 1
    fi
    checks=$(jq -r --slurpfile c <(printf '%s' "$1") "$SEE"'.[] | select(approvals > 0) | .number as $n
      | $c[0].released[$n | tostring] | objects | select(.sum | strings) | "\($n) \(tojson)"' <<<"$list") || return 1
    while read -r n release; do
      [ -n "$n" ] || continue
      yes=$(relyes "$n" '{}' "$release") &&
        list=$(jq -c --argjson n "$n" --slurpfile yes <(printf '%s' "$yes") 'map(if .number == $n then .queueYes = $yes[0] else . end)' <<<"$list") || return 1
    done <<<"$checks"
  fi
  printf '%s\n' "$list"
}
# After the same-file check's call (overlap(), lib/pick.sh): an issue the owner released again while it ran (its entry,
# not held, has a sum or a time (at: a release of the old text) the record overlap() was given did not have) has in OVL
# its old text, which the pick holds (edited()), or a text the check did not judge. It gets the text kept at that
# release (RELBODIES); unless the check judged that text, or the check's record released it unheld with that text (a
# new time alone), or a run's --only (ONLY) leaves the issue out, the turn's pick
# from the queue starts no card (OVLN 0; the urgent pick, turnpick(), still can) and waits (run()'s waits: else a `run` ends here, runends()), and the next one judges it (OVL_SEEN),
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
      | "\($n)\t\($r.sum)\t\(($p | type) == "object" and $p.changed == null and $p.sum == $r.sum and ($n | IN(($o.held? // [])[]) | not))"' <<<"$OVL" 2>/dev/null) || return 0
  while IFS=$'\t' read -r n s same; do
    f=$RELBODIES/$n.md; [ -n "$n" ] && [ "$(p_sha256 < "$f" 2>/dev/null)" = "$s" ] || continue
    # OVL has that text already: the check judged it when it queued the issue (<the issues judged>), or the check's
    # record released it with that text and did not hold it (same: only the release's time is new), so the check left it
    # out by the queue's order alone, as the pick does; else (held in the check's record, so not queued) the pick would
    # start it unjudged. Bug: an issue released again with the same text past the free slots stopped the turn's picks.
    if [ "$(jq -j --argjson n "$n" '.[] | select(.number == $n) | .body // ""' <<<"$OVL" | p_sha256)" = "$s" ]; then
      [ "$same" != true ] || continue
      ! jq -e --argjson n "$n" 'index($n) != null' <<<"${3:-[]}" >/dev/null 2>&1 || continue
    else OVL=$(jq -c --argjson n "$n" --rawfile b "$f" 'map(if .number == $n then .body = $b else . end)' <<<"$OVL") || return 0; fi
    unset 'OVL_SEEN[$n $2]'
    # An issue outside a run's --only (ONLY) gets its text for rehold() alone: the run cannot pick it, so its picks go on.
    [ -z "${ONLY:-}" ] || jq -e --argjson n "$n" 'index($n) != null' <<<"$ONLY" >/dev/null 2>&1 || continue
    OVLN=0 waits=1
    echo "conveyor: you released a new text of #$n while the same-file check ran; the queue starts no card in this turn (a card that a card on the belt waits on still can), and the next turn picks from that text" >&2
  done <<<"$x"
}
# The notes card a pause lets through: the card release-prep started that the project's release record waits on (state
# waiting, ended, not started again or stopped, notes.card: a record an older engine left). Prints its id, or nothing
# when no record is there or it waits on no notes card. A record that is not a JSON object, or that waits on notes with
# no card id, fails, and the log names the file: the pause then holds every card.
pausenotes() {
  local f=$CARDS/release/run.json r
  [ -e "$f" ] || return 0
  r=$(jq -r --arg re "$CARDIDRE" 'if type != "object" then error("not an object") else . end
    | select(.step == "release-prep" and .state == "waiting" and (.ended | type) == "string" and .restarted == null and .waitStopped == null and .notes != null)
    | .notes.card | if type == "string" and test($re) then . else error("no card id") end' "$f" 2>/dev/null) \
    || { echo "conveyor: the release record $f could not be read as a release that waits on its notes card; the pause holds every card" >&2; return 1; }
  printf '%s' "$r"
}
# The one place a pause lets a red release's or a refused release step's fix cards through. Prints <control record> with its pause lifted (no
# mode) when the owner paused the belt (`control pause`: mode pause, no signin) and the project's release record is a
# run that failed or a `release` step that was refused and waits on its fix cards (ended, not started again, its wait not stopped), as the release limit
# reads it (rellimit(), lib/pick.sh); else prints the record as it is. Each reader that would let those cards start
# judges the lifted record as a running belt's, with every other hold of it: the pick (pickrun()) and the dry pick
# (drypick(), lib/pick.sh), the seats' guard (cardheld(), lib/pick.sh), the same-file check's lanes (overlap(),
# lib/pick.sh: no lane kept for a main-red fix, as pickstate() below) and the loop's turn, which asks for the issues
# and a machine slot (turnask(), lib/run.sh). The release limit, which reads the record's mode itself, then takes the
# fix cards alone (pausefixes(), below), or nothing. A pause after a failed sign-in (signinpause(), lib/control.sh)
# is never lifted: each card would meet the same failure.
pauselift() { # <control record>
  if jq -e 'objects | .mode == "pause" and .signin == null' <<<"${1:-null}" > /dev/null 2>&1 \
    && jq -e 'objects | (.state == "failed" or (.step == "release" and .state == "refused")) and (.ended | type) == "string" and .restarted == null and .waitStopped == null' "$CARDS/release/run.json" > /dev/null 2>&1; then
    jq -c 'del(.mode)' <<<"$1"
  else printf '%s\n' "${1:-}"; fi
}
# pickrun()'s state of its control record c (lib/pick.sh), in s. A pause a red release or a refused release step lifts (pauselift(), above) is
# picked as a running belt, with all its holds, under the release limit (pickrel(), lib/pick.sh), which then takes the
# fix cards alone: an empty MAINRED leaves the main-red fix card out of the whole pick (its pick, redpick(), and the
# kinds the lanes keep a place for, lanequeue(), lib/cardlanes.sh), and PAUSEONLY gives no other card back and blocks
# no part (testpick(), lib/testaction.sh). Not in a `pick retried`, beyond the cap or in the now pick.
# shellcheck disable=SC2034 # c, s, MAINRED and PAUSEONLY are pickrun()'s locals (lib/pick.sh)
pickstate() { # <the reading's percent> <retried or "">
  local k
  [ -n "${2:-}${BEYOND:-}${NOWONLY:-}" ] || { k=$(pauselift "$c") && [ "$k" != "$c" ] && c=$k MAINRED='' PAUSEONLY=1; } || :
  s=$(state "$c" "${1:-}")
}
# The red release's limit set (rellimit(), lib/pick.sh): {issues, cards} while any fix is open and not held, or while
# an open, unheld, non-ended review follow-up issue or TACARDS follow-up card of the fixes remains; "wait" once each
# qualifying fix and its follow-ups have ended; nothing when no qualifying fix exists.
relfixset() { # <the release record file> <the open issues> <the open issues, by the text of the yes> <the cards with no GitHub issue> <the held issues> <the card records' lines>
  jq -c --arg fu "$FOLLOWUP" --argjson held "$5" --slurpfile is <(printf '%s' "$2") --slurpfile ys <(printf '%s' "$3") --slurpfile lines <(printf '%s' "$6") --slurpfile ta <(printf '%s' "$4") "$DEPS$RELFIXJQ"'
    $ta[0] as $ta | ($lines | map(select(.followups))) as $fc | def grow: . as $s
      | ($s.issues + [$fc[] | select((.issue | IN($s.issues[])) or (.card | IN($s.cards[]))) | .followups[] | numbers]
          + [$is[0][] | select(.number | IN($s.issues[])) | (.parts // [])[] | .number | numbers]
          + [$is[0][] | select(.umbrella | numbers | IN($s.issues[])) | .number] | unique) as $i
      | ($s.cards + [$ta[] | [.id, .card, (.was // [])[] | strings] as $ids | select(any($ids[]; IN($s.cards[])) or (.parent | IN($i[]))
          or ((.labels // []) | index($fu) != null) and any(carddeps[]; IN($s.cards[])))
          | $ids[]] | unique) as $c
      | {issues: $i, cards: $c} | if . == $s then . else grow end;
    ($is[0] | map(.number)) as $open | [$ta[] | .id, .card, (.was // [])[] | strings] as $tids
    | ($lines | map(select(.step | IN("landed", "closed", "blocked")) | .card | strings) | INDEX(.)) as $endedc
    | (reduce ($lines[] | select((.issue | type) == "number" and (.card | type) == "string" and .card != "" and (.step | IN("push", "pushed", "issue", "bugproof") | not))) as $l ({};
        ($l.issue | tostring) as $k | if .[$k].s[$l.card] then . else .[$k].s[$l.card] = true | .[$k].c = $l.card end)
      | map_values(.c)) as $curc
    | .version as $v | (.since // .ended) as $s | (.notes.card // "") as $n
    | (.fixesOwn // [] | if type == "array" and all(.[]; type == "number") then . else error("its fixesOwn is not a list of issue numbers") end) as $own
    | (if .fixes | type == "array" then .fixes else [] end) as $prev
    | ($prev | map(select(if .issue | type == "number" then .issue | IN($open[]) | not else [.card, (.ids // [])[] | strings] | any(IN($tids[])) | not end))) as $old
    | (if $n != "" then [] else $ys[0] | map(.state = "OPEN") end | relfixlist($v; $s; $n; $lines; $ta; $prev)) as $now
    | ($old + $now) as $all
    | def seed: {issues: ([.[].issue | numbers] | unique), cards: ([.[] | .card, (.ids // [])[] | strings] | unique)} | grow;
    if any($now[]; .state == "open" and (.issue | IN($held[]) | not)) then $all | seed
    elif any($all[]; .issue == null or (.issue as $i | ($i | IN($held[]) | not) and (($i | IN($own[])) or any($lines[]; .issue == $i)))) then
      ($all | seed) as $g
      | if any($is[0][]; (.number | IN($g.issues[])) and (.number | IN($held[]) | not) and (($curc[.number | tostring] // null) as $c | $c == null or $endedc[$c] == null))
          or any($ta[]; (.held | not) and ([.id, .card, (.was // [])[] | strings] | any(IN($g.cards[]))) and ((first((.card, .id) | strings | select(. != "")) // null) as $c | $c != null and $endedc[$c] == null))
        then $g else "wait" end
    else empty end' "$1"
}
# The release limit under a pause (rellimit(), lib/pick.sh, with the control record's mode pause) of a red run or a refused `release` step whose
# fix cards hold it: those fix cards alone, with none of their follow-ups. They are those relfixlist() (lib/fulltest.sh) counts and that are still
# open: the open issues, by the text of the owner's yes (relfixtexts()), and the cards with no GitHub issue, each not
# held and of kind release (cardkind(), lib/cardlanes.sh). So a land-branch card (kind hand) whose commit message has
# the line `Release fix: <version>` waits. Prints {issues, cards} as rellimit() does.
pausefixes() { # <the release record file> <the open issues, by the text of the yes> <the cards with no GitHub issue> <the held issues> <the card records' lines>
  jq -ce --arg fu "$FOLLOWUP" --argjson held "$4" --slurpfile ys <(printf '%s' "$2") --slurpfile ta <(printf '%s' "$3") --slurpfile lines <(printf '%s' "$5") "$RELFIXJQ$CARDKIND"'
    def fix: (.held | not) and cardkind($fu) == "release";
    .version as $v | (.since // .ended) as $s
    | ($ys[0] | map(select(fix and (.number | IN($held[]) | not)) | .state = "OPEN") | relfixlist($v; $s; ""; $lines; [$ta[0][] | select(fix)]; []))
    | map(select(.state == "open")) | {issues: ([.[].issue | numbers] | unique), cards: ([.[] | (.ids // [])[] | strings] | unique)}' "$1"
}
# pick()'s pick (lib/pick.sh) while the control record says paused (`control pause`; a stop, a guard or a full disk
# holds every card): the notes card of the release under way (pausenotes()) alone, by the pick of the cards with no
# GitHub issue (testpick(), lib/testaction.sh) under a release limit of that one card. Every other card waits, so a
# release started on a paused belt gets its notes with no resume (#1986). The fix cards of a red release pass the pause
# by the pick's own path (pauselift(), above; pickrun(), lib/pick.sh), not here. A `pick retried` takes none, as it takes no
# card with no issue when the loop runs. The guard and the disk floor hold it as they hold a running loop's pick: the
# record read as if it ran (state(), lib/control.sh). The lanes hold it too: below the cap (LANESHELD), with lanes that
# have kinds, it starts only on a free lane that takes its kind (lanejq(), lib/cardlanes.sh). PAUSEONLY tells testpick()
# to write nothing for the other cards (no card given back, no part blocked): they wait as the pause says. The notes
# card, blocked on its first build, is given back as a running loop gives it back, so the release does not wait on a retry.
pausepick() { # <control record> <the reading's percent> <retried or "">
  local k l r on='' of='' take=''
  [ -z "${3:-}" ] && [ -z "${BEYOND:-}" ] && k=$(pausenotes) && [ -n "$k" ] || return 0
  [ "$(state "$(jq -c 'del(.mode)' <<<"$1")" "${2:-}")" = running ] || return 0
  r=$(jq -cn --arg k "$k" '{issues: [], cards: [$k]}') || return 1
  # The pick's plan (PICKPASS plan, lib/pickplan.sh) reads the cards outside the records' lock and keeps that reading,
  # which its commit takes (tcq()), reading them no more.
  [ "${PICKPASS:-}" != plan ] || { planput tcpause "$(PAUSEONLY=1 RELONLY=$r TCKEEP=1 testpick '[]')" || return 1; echo plan; return 0; }
  if [ -n "${LANESHELD:-}" ]; then
    k=$(PAUSEONLY=1 RELONLY=$r TCPROBE=1 tcq '[]') && l=$(lanejq "$1" "$LANESHELD" "$(jq -Rsc '[splits("\n") | select(. != "")] | unique' <<<"$k")") \
      && of=$(jq -c .of <<<"$l") && k=$(jq -r .narrow <<<"$l") || return 1
    [ "$k" != true ] || { on=1; take=" $(jq -r '.take | join(" ")' <<<"$l") "; }
  fi
  PAUSEONLY=1 RELONLY=$r LANEON=$on LANEOF=$of LANETAKE=$take tcq '[]'
}

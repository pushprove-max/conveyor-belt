# SPDX-License-Identifier: Apache-2.0
declare -F gh_run >/dev/null 2>&1 || . "${BASH_SOURCE[0]%/*}/tracker.sh" || return 1 # gh_run()
. "${BASH_SOURCE[0]%/*}/lanenote.sh" || return 1 # lanenote(), shared with lanes/research.sh
. "${BASH_SOURCE[0]%/*}/../foreman/lanefast.sh" || return 1 # lanefastmain(), shared with foreman/filing-hook.sh
# What stands in for the issue of a branch that names none: its first commit's subject as the title, and its commit
# messages as the body, so the reviewer has something to hold the change against and the owner's
# `Visible change approved:` line has a place to be. Its one label is the area of the first file the card lands, the
# tip squash-merged into main (branchrange()), so a file of the branch that main holds already gives none (the map's
# other when that file has no area; nothing with no map: filearea(), lib/areas.sh), the area the review reads (judged(),
# lib/review.sh). With <no area> set (a caller that reads only the title and the body, or takes the area of a kept
# patch), no label, and no squash merge to find one. Retry uses the original branch tip against the base of the pick,
# so files added in review cannot change the area.
branchissue() { # <branch> <tip> [no area] [base]
  local a='' r=''
  if [ -z "${3:-}" ]; then r=$(branchrange "$2" "${4:-}") || return 1; fi
  [ -z "$r" ] || a=$(filearea "" "$(head -n 1 <(git diff --name-only "${r% *}" "${r#* }"))") || a=''
  # The subject and the messages go to jq as files: Linux refuses an argument over 128 KiB.
  jq -cn --arg a "$a" --rawfile t <(git log --reverse --format=%s "refs/heads/$BRANCH..$2" | head -n 1) --arg b "$1" --rawfile m <(git log --reverse --format='%B' "refs/heads/$BRANCH..$2") \
    '{number: 0, title: ($t | sub("\n$"; ""))[0:200], body: "No issue: this card lands the change of branch \($b) against main. The commit messages of the branch say what the change is for:\n\n\($m | sub("\n+$"; ""))", labels: [$a | select(. != "") | {name: .}], milestone: null}'
}

# Under the lock: the picked line of a land-branch card, with main's commit the branch was weighed against (base: Needs
# you reads from it what the card was picked to land, branchon(), lib/snapshot.sh). Prints the card id. An issue with
# an open card is refused: that card (in flight in the loop, or stopped mid-card) is building the same issue.
# With <slice>, the card lands as that slice of a split (slicetake()), and its picked line names the slice's entry
# (entry), as testpick()'s does: the pick (snapshot/upnext/) counts the entry done once this card lands. Bug: with none, an
# issue whose `Depends on:` line named a card the slice had before (given back by `retry --fresh`) waited with no end.
# With <tip>, the line names the branch's commit the card lands (tip), which branchkepttip() reads.
pickbranch() ( # <branch> <issue> <title> <main's commit> [<slice: its card id>] [<tip>]
  local card l lock='' rc=0 ent='' redlock reds red='' got
  check || return 1
  [ "$2" = 0 ] || ! stdb ask issue cards "$2" | jq -es --argjson n "$2" 'map(select(.issue == $n)) | group_by(.card) | any(all(.step | IN("landed", "closed", "blocked") | not))' >/dev/null \
    || { echo "conveyor: issue #$2 has a card that is still open; nothing recorded" >&2; return 1; }
  # A card id is its second, its project and its issue: a second landing in the same second waits for the next one, so
  # no two cards share their lines.
  if [ -z "${5:-}" ] && [ "$2" != 0 ]; then
    while card="c$(date -u +%Y%m%dT%H%M%S)-$CTAG-$2"; [ -n "$(stdb ask card "$card")" ]; do sleep 1; done
  else
    # A card of issue 0 (every branch that names no issue, and a slice) takes an id no entry of the record of the cards
    # with no GitHub issue holds either (tcfree()): a queued entry may hold a later second (tcadd()), and a slice's entry
    # is found by its ids. The record's lock is held from that id to the line or the entry that keeps it, so tcadd()
    # (tcfree() under the same lock) gives no new entry the same id.
    # Match redpick's lock order. A branch named for the current blocked repair takes its entry.
    if [ -z "${5:-}" ] && [[ $1 =~ ^c[0-9]{8}T[0-9]{6}-"$CTAG"-0$ ]] && [ -e "$MAINRED" ]; then
      { exec {redlock}>>"$MAINRED.lock"; } 2>/dev/null && flock "$redlock" \
        || { echo "conveyor: the main-is-red record could not be locked; nothing recorded" >&2; return 1; }
      reds=$(jq -ce '.reds | arrays' "$MAINRED") && red=$(jq -r --arg c "$1" 'first(.[] | select(.card == $c) | .sha) // ""' <<<"$reds") \
        || { echo "conveyor: the main-is-red record could not be read; nothing recorded" >&2; return 1; }
      if [ -n "$red" ]; then
        got=$(cardall "$1") || { echo "conveyor: the lines of card $1 could not be read; nothing recorded" >&2; return 1; }
        jq -es 'any(.step == "blocked") and (any(.step | IN("landed", "closed")) | not)' <<<"$got" >/dev/null || red=''
      fi
    fi
    mkdir -p "${TACARDS%/*}" 2>/dev/null
    { exec {lock}>>"$TACARDS.lock"; } 2>/dev/null && flock "$lock" \
      || { echo "conveyor: the record of the cards with no GitHub issue could not be locked; nothing recorded" >&2; return 1; }
    card=$(tcfree "$(jq -ce '.cards | arrays' "$TACARDS" 2>/dev/null || echo '[]')") && { [ -z "${5:-}" ] || { slicetake "$5" "$card" && ent=$SLICEENT; }; } || rc=1
    [ "$rc" = 0 ] || { exec {lock}>&-; return 1; }
  fi
  [ -z "$red" ] || redassign "$red" "$card" "$reds" "$card" \
    || { echo "conveyor: the repair of main at $red could not be assigned to $card" >&2; return 1; }
  l=$(line "$card" "$2" picked ok "$(jq -cn --arg t "${3:0:200}" --arg b "$1" --arg m "$4" --arg p "${6:-}" --arg e "$ent" --arg r "$red" --arg fu "${FOLLOWUP:-}" "$CARDKIND"'{title:$t,branch:$b,base:$m} | .origin = cardorigin($fu) | . + (if $p == "" then {} else {tip:$p} end) + (if $e == "" then {} else {entry:$e} end) + (if $r == "" then {} else {mainRed:$r} end)')") && pickedput "$l" "$2" "$card" || rc=1
  [ -z "$lock" ] || exec {lock}>&-
  [ "$rc" = 0 ] && echo "$card"
)
# Of the landed commits on stdin (one a line; a line that is no whole commit id is left out), those that main
# (<main's commit>) does not hold: those git does not have, and those one rev-list finds off main (it prints whole ids,
# as a landed line holds). umbrellas() (lib/slices.sh) and the snapshot's slice cards (lib/snapshot.sh) count a card
# landed only while main holds its commit. The ids are read and set apart in the shell: with none, no program starts.
offmain() { # <main's commit>
  local l miss off; local -A ids=()
  while IFS= read -r l || [ -n "$l" ]; do [[ ! $l =~ ^([0-9a-f]{40}|[0-9a-f]{64})$ ]] || ids[$l]=1; done
  [ ${#ids[@]} != 0 ] || return 0
  miss=$(printf '%s\n' "${!ids[@]}" | git cat-file --batch-check='%(objectname) %(objecttype)' | awk '$NF != "commit" {print $1}') || return 1
  for l in $miss; do unset "ids[$l]"; done
  off=$([ ${#ids[@]} = 0 ] || printf '%s\n' "${!ids[@]}" | git rev-list --stdin "^$1") || return 1
  printf '%s\n%s' "$miss" "$off"
}
# Of the card records on stdin (JSON lines), the landed commits of the cards with no GitHub issue that main ($BRANCH)
# does not hold (offmain()): the pick (snapshot/upnext/) and the Tests page's pick (testpick(), lib/testaction.sh)
# count such a card not done. Main unread, or a read that fails: a status other than 0, and the caller reads none.
offlanded() {
  local b
  b=$(git rev-parse -q --verify "refs/heads/$BRANCH^{commit}") || return 1
  jq -rR 'fromjson? | objects | select(.issue == 0 and .step == "landed") | .sha | strings' | offmain "$b"
}
# Under the lock and the record's lock (TACARDS.lock), from pickbranch(): the entry of a split's slice (the one whose id, card or one of whose was is <slice>,
# in the record of the cards with no GitHub issue) takes <card> as its card, the card it had going to its was, as
# testpick() does for a card given back. So the slice is done once <card> lands: its umbrella closes (umbrellas(),
# lib/slices.sh) and a card that depends on the slice by its id starts (testpick()). Refused while the slice's own
# card is open (no landed, closed or blocked line): the loop is building it; and once that card, or an earlier card of
# the slice (its id or a was), is done (TADONE), its lines archived or not (cardall(), lib/records.sh), as umbrellas()
# and the Board count the slice done by any of them. A landed line whose commit main does not hold (offmain()) is
# not done, as umbrellas() and the snapshot do not count it: with push off and the pack's defaultBranch set to a branch
# from before the slice landed, the slice waits, and land-branch lands it again. Main unread: each landed line is done.
# Sets SLICEENT to the entry's id, which pickbranch() puts on the card's picked line: a variable, not its output, as
# pickbranch() holds the record's lock while it runs, and a $(...) around it would wait, the lock held, for every
# process that keeps its output open (bug: a writer it started that waited for that lock deadlocked the pick).
slicetake() { # <slice: its card id> <card>
  local rec ent cur got='' all c fin rc=1
  SLICEENT=''
  # The slice's entry, found once: its card, the cards it has had and its id are read from it.
  if ! rec=$(jq -ce '.cards | arrays' "$TACARDS" 2>/dev/null) \
    || ! ent=$(jq -ce --arg s "$1" 'first(.[] | select(. as $e | $s | IN($e.id, $e.card, ($e.was // [])[])))' <<<"$rec") \
    || ! cur=$(jq -r '.card // ""' <<<"$ent"); then
    echo "conveyor: slice $1 is not in the record of the cards with no GitHub issue; nothing recorded" >&2
  elif [ -n "$cur" ] && ! got=$(cardall "$cur"); then
    echo "conveyor: the lines of card $cur, slice $1's card, could not be read; nothing recorded" >&2
  elif [ -n "$got" ] && ! jq -es 'any(.[]; .step | IN("landed", "closed", "blocked"))' <<<"$got" > /dev/null; then
    echo "conveyor: slice $1 has its card $cur still open; nothing recorded" >&2
  # A slice already done stays done: a second landing of its branch would make the slice's card one that may block,
  # and a card that depends on the slice (testpick()) or its umbrella (umbrellas()) would wait on that card again.
  # Each card the slice has had (its id, its card and its was), as umbrellas() and the Board count the slice done by any of them.
  elif ! all=$(for c in $(jq -r '[.id, .card] + (.was // []) | map(strings) | unique[]' <<<"$ent"); do
      if [ "$c" = "$cur" ]; then printf '%s\n' "$got"; else cardall "$c" || exit 1; fi; done); then
    echo "conveyor: the lines of slice $1's earlier cards could not be read; nothing recorded" >&2
  elif ! fin=$(jq -rs --arg shut "$SHUT" --arg own "$OWNSHUT" --arg eng "$ENGSHUT" \
      --rawfile off <(b=$(git rev-parse -q --verify "refs/heads/$BRANCH^{commit}") && jq -r 'select(.step == "landed") | .sha | strings' <<<"$all" | offmain "$b") \
      '($off | split("\n") - [""]) as $off | first(.[] | select('"$TADONE"' and (.step != "landed" or (.sha | IN($off[]) | not))) | .card) // ""' <<<"$all"); then
    echo "conveyor: the lines of slice $1's cards could not be read; nothing recorded" >&2
  elif [ -n "$fin" ]; then
    echo "conveyor: slice $1 is done already, as card $fin; land the further change on a branch with another name; nothing recorded" >&2
  elif jq -c --arg s "$1" --arg c "$2" '{cards: map(if . as $e | $s | IN($e.id, $e.card, ($e.was // [])[]) then (if .card == null then . else .was = (.was // []) + [.card] end) | .card = $c else . end)}' <<<"$rec" > "$TACARDS.new" \
    && mv -f "$TACARDS.new" "$TACARDS"; then rc=0
    SLICEENT=$(jq -r '.id // empty | strings' <<<"$ent")
  else rm -f "$TACARDS.new"; echo "conveyor: the record of the cards with no GitHub issue could not be written; nothing recorded" >&2; fi
  return $rc
}

# Whether <branch> (its tip <tip>, or none when the branch is gone) carries the fast lane's change: the lane's branch, or
# any branch that holds the change of any of the lane's tips (lanetips, lanein), the lane's own branch renamed included.
# landbranch() and branchback() land such a branch on the owner's command alone (owneronly()).
laneheld() { # <branch> <tip>
  local t
  [ "$1" != "$LANEBR" ] || return 0
  [ -n "$2" ] || return 1
  while read -r t; do lanein "$2" "$t" && return 0; done < <(lanetips | sort -u)
  return 1
}

# One branch landed as one card (the rule is in README.md). Everything that can be refused is refused before
# the picked line, so a refusal leaves no card. The tip is read once: the card lands that commit's change, whatever
# the branch gains meanwhile. The card's issue is the one of a branch named as the engine names a card of this
# project (c<time>-<project>-<issue>), else 0: a number elsewhere in a name (hand/snapexec-290) is no issue, as the
# engine would review the branch against that issue and could close it. With heals-fix (`heals fix`'s own branch,
# healsfixlandok(), lib/healsfix.sh: comment and doc text that passed its proof, checks and judge), the card runs its
# lint gate (a finding blocks it, with no fix session: lintgate(), lib/lint.sh) and lands with no review session and no Test step (LANDHEALSFIX, read by cardreview(), lib/card.sh, and
# cardtest(), lib/cardland.sh); a retry of such a card is reviewed as any land-branch card is.
# With lint-yes (`--lint-policy yes`), the caller's yes to the lint policy files (lintpolicy(), lib/lint.sh) that the
# branch's change, merged with main, changes at the call: LANDLINTYES, those paths one a line, read by lintcalled(), so
# the card does not stop for them in any round. A file a fix round adds to them still stops; a retry of the card has no yes.
landbranch() { # <branch> [heals-fix | lint-yes]
  local br=$1 tip n s title c end m d pl
  local LANDHEALSFIX='' LANDLINTYES=''
  # shellcheck disable=SC2034 # LANDHEALSFIX: read by card()'s steps, which run in this function's scope
  [ "${2:-}" != heals-fix ] || LANDHEALSFIX=1
  # A branch name only: revision syntax (fast-lane~0, @{-1}) names no branch.
  [ "$br" != "$BRANCH" ] && git check-ref-format "refs/heads/$br" && tip=$(branchtip "$br") \
    || { echo "conveyor: no branch $br to land" >&2; return 2; }
  # main is read once too: the checks below and the picked line's base are of the same commit.
  m=$(branchtip "$BRANCH") || { echo "conveyor: no branch $BRANCH to land on" >&2; return 2; }
  local healsbase=''
  if [ -n "$LANDHEALSFIX" ]; then
    healsbase=$(git rev-parse "$tip^") && [ "$m" = "$healsbase" ] || { echo "conveyor: main moved before the fix landed" >&2; return 1; }
  fi
  # The fast lane's change lands on the owner's command alone, under whatever name it is asked for: its branch, or
  # any branch that holds the change of any of its tips (lanetips, lanein), the lane's own branch renamed included.
  ! laneheld "$br" "$tip" || owneronly land || return 2
  # Its stdout alone: the first line is the tree id, so a warning on stderr must not come ahead of it.
  end=$(git merge-tree --write-tree "$m" "$tip") \
    || { echo "conveyor: branch $br does not merge into main as it stands; rebase it on main first. Nothing recorded: $(tail -n +2 <<<"$end" | head -c 600)" >&2; return 1; }
  [ "$(head -n 1 <<<"$end")" != "$(git rev-parse "$m^{tree}")" ] || { echo "conveyor: nothing to land: branch $br holds no change against main"; return 0; }
  # The policy files are read from an index of that merged tree, as the card's worktree stages it.
  if [ "${2:-}" = lint-yes ]; then
    # shellcheck disable=SC2034 # LANDLINTYES: read by card()'s steps, which run in this function's scope
    d=$(mktemp -d) && GIT_INDEX_FILE=$d/index git -C "$MAIN" read-tree "$(head -n 1 <<<"$end")" && packget lint pl \
      && LANDLINTYES=$(GIT_INDEX_FILE=$d/index lintpolicy "$MAIN" "$m" "$pl") && LANDLINTYES=$(tail -n +2 <<<"$LANDLINTYES") \
      || { [ -z "$d" ] || rm -rf "$d"; echo "conveyor: the lint policy files that branch $br changes could not be read; nothing recorded" >&2; return 1; }
    rm -rf "$d"
  fi
  n=0; s=''; ! [[ $br =~ ^c[0-9]{8}T[0-9]{6}-"$CTAG"-([1-9][0-9]{0,8})$ ]] || n=${BASH_REMATCH[1]}
  # A branch named as the card id of a split's slice with no GitHub issue (an entry splitcards() made, lib/slices.sh)
  # lands as that slice (slicetake()).
  [ "$n" != 0 ] || ! [[ $br =~ ^c[0-9]{8}T[0-9]{6}-"$CTAG"-0$ ]] \
    || ! jq -e --arg s "$br" 'any(.cards[]?; . as $e | ($e.label // "" | startswith("Split part of #")) and ($s | IN($e.id, $e.card, ($e.was // [])[])))' "$TACARDS" > /dev/null 2>&1 \
    || s=$br
  if [ "$n" = 0 ]; then title=$(git log --reverse --format=%s "refs/heads/$BRANCH..$tip" | head -n 1)
  else title=$(gh_run --timeout 60 issue view "$n" --json title | jq -er .title) \
    || { echo "conveyor: branch $br lands as issue #$n, which cannot be read; nothing recorded" >&2; return 1; }
  fi
  c=$(codexready) || { echo "conveyor: $c; nothing recorded" >&2; return 1; }
  c=$(locked pickbranch "$br" "$n" "$title" "$m" "$s" "$tip") || return 1
  # Each process the card starts carries its mark, as a card of the loop's does (cardrun(), lib/run.sh): a review left
  # running when this shell is gone is ended by retry or shut before its worktree is taken (leftin()).
  CONVEYOR_CARDRUN=$c card "$c" "$n" "$br" "$tip"
  end=$(jq -rs --arg c "$c" 'map(select(.card == $c and (.step | IN("landed", "closed", "blocked")))) | last | select(.) | "\(.step) \(.sha) \(.reason | gsub("\n"; "; "))"' < <(stdb ask card "$c"))
  echo "conveyor: card $c, branch $br: ${end:-no closing line}"
  [[ $end == landed\ * ]]
}
# The land branch of a card of issue 0, from <its lines>: its first picked line's branch; nothing for any other card.
# Read by branchback() and by retry()'s refusal (freshsay(), lib/issues.sh).
cardbranch() { jq -rs 'map(select(.step == "picked")) | first | select(.issue == 0) | .branch | strings' <<<"$1"; } # <its lines>
# The commit at the tip of local branch <branch>; fails when the branch is gone.
branchtip() { git rev-parse -q --verify "refs/heads/$1^{commit}"; } # <branch>
# Under the lock, from retry() (lib/issues.sh) before it moves the lines out: a blocked land-branch card of issue 0 (its
# picked line names its branch) given back by its card id joins the record of the cards with no GitHub issue (TACARDS)
# as the card of a new entry named "Branch: <branch>", so the loop picks it again (testpick()) and its next card starts
# from its kept work (testcardwas(), resumeplan(), lib/card.sh). With no kept patch, the branch's change is kept as the
# card's patch (BACKKEPT, which retry() writes on its blocked line), so the next card lands the branch's tip, as
# land-branch does; with no branch either, nothing is given back. With a dated folder as the third argument (`retry
# --fresh`: the kept work is dropped), the branch's change is written whole first, then the card's kept folder moves
# there, whether or not it held a patch, and the new patch takes its place (a write that fails moves nothing): the next card lands the branch's tip, and a branch that is gone
# leaves nothing to land, so it is refused. A branch that carries the fast lane's change is given
# back on the owner's command alone, as land-branch lands it (laneheld(), owneronly()). A card the record already holds
# (a split's slice landed by hand: slicetake(); or one that joined it with the owner's yes: cardyes(),
# lib/testcardact.sh) gets the same patch but no new entry: its entry picks it again.
# Sets BACKID to the entry it added, for branchdrop() if the move fails.
branchback() { # <card> <its lines> [the dated folder that --fresh drops kept work to] [non-empty: given back already]
  local br k tip held='' r from to made='' bi='' old='' new
  br=$(cardbranch "$2") || return 1
  [ -n "$br" ] || return 0
  # BRANCH, main's name, is the pack's (names(), lib/prompts.sh): `retry` reads no pack names before this, and
  # laneheld() (lanein()), the kept patch and branchissue() all read it.
  names || return 1
  tip=$(branchtip "$br") || tip=''
  ! laneheld "$br" "$tip" || owneronly land || return 1
  # A card given back already (the fourth argument, from retry(), which found its entry) never joins: that entry was read
  # once there, and a shut (testcardact(), not under this command's lock) can take it off before this read (#1863).
  if [ -n "${4:-}" ] || jq -e --arg c "$1" 'any(.cards[]?; .card == $c)' "$TACARDS" >/dev/null 2>&1; then held=1; fi
  k=$(keptof "$2")
  if [ -n "${3:-}" ] || ! keptpatch "$1" "$k"; then
    [ -n "$tip" ] || { echo "conveyor: card $1 has no kept patch${3:+ left after --fresh}, and its branch $br is gone: nothing to land; nothing changed" >&2; return 1; }
    r=$(branchrange "$tip") || { echo "conveyor: branch $br shares no commit with $BRANCH; nothing changed" >&2; return 1; }
    from=${r% *}; to=${r#* }; k=kept/$1
    # A card with an entry gets the body of this tip (below): it is read before the kept work moves, so a body that
    # cannot be read changes nothing.
    [ -z "$held" ] || bi=$(branchissue "$br" "$tip") \
      || { echo "conveyor: the commit messages of branch $br could not be read for the entry of card $1; nothing changed" >&2; return 1; }
    # The new patch is written whole beside the state folder's kept work before that work moves: a write that fails (a
    # full disk) leaves the old patch in place, never an empty or cut one the loop would pick under the old body.
    new=$ST/.$1.patch.new
    git diff --binary "$from" "$to" > "$new" \
      || { rm -f "$new"; echo "conveyor: the change of branch $br could not be kept as the patch of card $1; nothing changed" >&2; return 1; }
    [ -z "${3:-}" ] || [ ! -e "$ST/$k" ] || { mkdir -p "$3" && mv "$ST/$k" "$3/" && old=$3/$1; } \
      || { rm -f "$new"; echo "conveyor: $ST/$k could not be moved to $3; nothing changed" >&2; return 1; }
    if ! { mkdir -p "$ST/$k" && mv -f "$new" "$ST/$k/$1.patch"; }; then
      rm -f "$new"
      if [ -n "$old" ]; then rm -rf "${ST:?}/$k" && mv "$old" "$ST/kept/" \
          || { echo "conveyor: the new patch of card $1 could not be put in place, and its kept work could not be moved back from $old" >&2; return 1; }
      fi
      echo "conveyor: the new patch of card $1 could not be put in place; nothing changed" >&2; return 1
    fi
    # shellcheck disable=SC2034 # BACKKEPT: retry()'s, read by its MOVETAG (lib/issues.sh)
    BACKKEPT=$k; made=1
  fi
  # redpick owns this retry and its approval. Keep the patch above without queuing a second card.
  if jq -se 'any(.step == "picked" and .mainRed != null)' <<<"$2" >/dev/null; then return 0; fi
  # A card with an entry already (its yes given, or given back before) whose patch is made again from the branch's tip
  # now (--fresh, or no kept patch) gets that tip's body, so a `Depends on:` the new patch carries holds its next card,
  # and that tip's area label, not the one of the patch it drops.
  # A body that could not be written takes the new patch out again and puts back the kept work --fresh moved: the
  # entry keeps its old body with the patch that body was of (or no patch, which a later plain `retry` makes again with
  # its body), never the new patch under the old body's `Depends on:` lines. A card given back already (the fourth
  # argument) has its lines marked as carrying the new patch only once its body is written.
  # A "Branch: <branch>" entry whose kept patch stays gets the body of the tip that patch was made from
  # (branchkepttip()), its yes lines kept: an older engine's Approve or `retry` made the entry from the branch's tip at
  # that time (renamed: no commit messages at all), which can lack a `Depends on:` line the patch needs. A tip that
  # cannot be read refuses the card, as with no entry; the entry and the patch stay. Another entry stays as it is.
  if [ -n "$held" ]; then
    if [ -z "$made" ]; then
      branchentry "$1" "$br" || return 0
      tip=$(branchkepttip "$1" "$2" "$tip") || return 1
      bi=$(branchissue "$br" "$tip" 1) \
        || { echo "conveyor: the commit messages of branch $br could not be read for the entry of card $1; nothing changed" >&2; return 1; }
      branchrebody "$1" "$br" "$bi"; return
    fi
    if ! branchrebody "$1" "$br" "$bi" made; then
      if [ -n "$old" ]; then rm -rf "${ST:?}/$k" && mv "$old" "$ST/kept/" \
          || { echo "conveyor: the new patch of card $1 is taken out again, but its kept work could not be moved back from $old" >&2; return 1; }
      else rm -f "$ST/$k/$1.patch"; fi
      echo "conveyor: the new patch of card $1 is taken out again${old:+, and its kept work is back}; its entry is unchanged" >&2; return 1
    fi
    [ -z "${4:-}" ] || branchmark "$1"
    return
  fi
  # The patch its block kept holds the change of the tip the card was picked at, not what the branch gained since.
  [ -n "$made" ] || tip=$(branchkepttip "$1" "$2" "$tip") || return 1
  branchjoin "$1" "$2" "$br" "$tip" "$ST/$k/$1.patch"
}
# The commit whose messages stand in for the issue of land-branch card <card> (branchjoin()) when the next card lands
# the patch its block kept: the tip its picked line names (landbranch() read it once, and the card's work was built on
# it), not the branch's tip now. A commit the branch gained since is not in that patch, and its `Depends on:` line
# would make the next card wait for an issue the patch does not need (testpick()). A picked line that names no tip (a
# card picked before the line named one) or a tip git no longer has is refused (exit 1) with a line that names the
# card, the branch there or gone (<tip now> ""): the branch can have been amended or renamed since, before or after the
# pick, so neither its tip now nor its reflog tells which tip the patch was made from, and the wrong one, or none, can
# lose a `Depends on:` line the patch needs. `retry --fresh` lands the branch's tip now instead; with the branch gone,
# once it is back. A body with no commit messages drops every `Depends on:` line the patch needs, and the next card
# could be picked while that issue is open. A tip of any other shape is refused with a line that names it. Nothing
# changes on a refusal.
branchkepttip() { # <card> <its lines> <tip now>
  local t fresh="\`retry $1 --fresh\` lands the branch's tip now"
  [ -n "$3" ] || fresh="its branch is gone: put the branch back, then \`retry $1 --fresh\` lands its tip, or shut the card"
  t=$(jq -rs 'map(select(.step == "picked")) | first | .tip // "" | strings' <<<"$2") || t=''
  if [ -z "$t" ]; then
    echo "conveyor: card $1 was picked before its picked line named the tip of its branch: the \`Depends on:\` lines of the patch it kept cannot be read; nothing changed. $fresh" >&2; return 1
  elif ! [[ $t =~ ^([0-9a-f]{40}|[0-9a-f]{64})$ ]]; then
    echo "conveyor: the picked line of card $1 names tip $t, which is no commit id; nothing changed" >&2; return 1
  elif git cat-file -e "$t^{commit}" 2>/dev/null; then echo "$t"
  else echo "conveyor: the picked line of card $1 names tip $t, which git no longer has: the \`Depends on:\` lines of the patch it kept cannot be read; nothing changed. $fresh" >&2; return 1; fi
}
# The reads of a land-branch card's lines that branchback() and Approve and decide (cardyeson(), cardjoin(),
# lib/testcardact.sh) share, so they judge a card by the same inputs: the branch its picked line names (pickedbranch),
# the kept folder its last blocked line names (keptof), whether that folder holds a patch of the card that is not empty
# (keptpatch), and whether its entry of TACARDS is named "Branch: <branch>", as an older engine's Approve or `retry`
# made it (branchentry).
pickedbranch() { jq -rs 'map(select(.step == "picked")) | first | .branch | strings' <<<"$1"; } # <its lines>
keptof() { jq -rs 'map(select(.step == "blocked") | .kept // "" | select(. != "")) | last // ""' <<<"$1"; } # <its lines>
keptpatch() { [ -n "$2" ] && [ -s "$ST/$2/$1.patch" ]; } # <card> <kept folder>
branchentry() { jq -e --arg c "$1" --arg b "Branch: $2" 'any(.cards[]?; .card == $c and .label == $b)' "$TACARDS" >/dev/null 2>&1; } # <card> <branch>

# The body of the entry of TACARDS that land-branch card <card> joined as "Branch: <branch>" set to the body of
# <issue>, branchissue()'s json, the owner's `Visible change approved:` and `Visible change declined:` lines on it kept after it, as cardyes()
# (lib/testcardact.sh) adds them. A line of the old body that the new body holds already (a yes in a commit message,
# from git again) is kept once, not added a second time: visplan() (lib/card.sh) counts each approval line. The owner's
# decisions (the old body from the section carddecide() wrote, DECIDESEC, or its first DECIDEAT line, whichever comes first: lib/testcardact.sh) end the new body, those lines
# left out: bug, a decision kept on the card was lost when `retry` gave it back. Bug too: a DECIDEHEAD line of the
# branch's commit message counted as that section, so `retry --fresh` kept the old message's lines after it (a
# `Depends on:` the branch had since removed); and a decision an older engine left before that section (a second
# decide adds the section after it) was lost. An entry of another name (a split part landed by hand: its body is the part's own)
# stays as it is. From branchback(), either when it has just made the card's patch again from the tip of <issue> (the
# fourth argument: its labels too), or when the kept patch stays and <issue> is the tip that patch was
# made from (branchkepttip()). Takes TACARDS.lock itself, but
# with TACARDSHELD set: testpick() holds it while it gives a card back (retry()), and a second lock of the same file
# would wait on that one for ever.
# The heading of the owner's decisions on a card with no GitHub issue (carddecide(), lib/testcardact.sh, which is
# sourced with this file), which branchrebody() keeps, and in the brief of a GitHub issue's card (saidbody(), below). Each decision under it has a heading of DECIDEAT and its time
# (DECIDEJQ, below), which `retry` reads (ownerdecided(), commands/retry.sh).
# shellcheck disable=SC2034 # DECIDEAT is read in lib/testcardact.sh and commands/retry.sh
DECIDEHEAD='## Owner decisions' DECIDEAT="### The owner's decision of "
# The jq def decidesec($h): of a body's lines (its input), the index of the section of the owner's decisions that
# carddecide() wrote (DECIDEJQ, below): a <h> line (DECIDEHEAD), a blank line, then the scope line of the
# card's kind (DECIDENOTE, DECIDEPART, DECIDENOTES or DECIDECARD); null when it has none. A DECIDEHEAD line of the
# card's own text (a land-branch card's commit message) is not that section.
DECIDESEC='def decidesec($h): . as $o | first(range(0; length) | select($o[.] == $h and $o[. + 1] == ""
  and ($o[. + 2] // "" | test("^Scope: .* Each decision below is the owner'"'"'s, recorded after it at the time its heading names; ")))) // null;'
# The scope line of a card that has none of its own kind (carddecide(), lib/testcardact.sh), and of a GitHub issue's
# card (saidbody(), below).
DECIDECARD='Scope: the text above is the card, as it was filed. Each decision below is the owner'"'"'s, recorded after it at the time its heading names; where a decision and that text differ, do what the decision says.'
# A text with decision <d> of time <at> added at its end, under heading <h> and scope line <n> when it has no section
# of the owner's decisions yet (decidesec(), DECIDESEC above: a <h> line of the card's own text is none).
# The decision's own heading is $ap (the caller's --arg ap: DECIDEAT, above) and <at>. decidedonce() leaves a text that
# has that very decision (its time and its words, whatever the line ends) as it is: <at> is then the key of a write that
# is done again, after one that failed or whose end is not known.
DECIDEJQ='def decision($at; $d): $ap + $at + "\n\n" + ($d | sub("\n+\\z"; "") | split("\n") | map(if test("^\\s*$") then ">" else "> " + . end) | join("\n")) + "\n";
  def decided($h; $n; $at; $d): sub("\n+\\z"; "") + (if split("\n") | decidesec($h) then "" else "\n\n" + $h + "\n\n" + $n end) + "\n\n" + decision($at; $d);
  def decidedonce($h; $n; $at; $d): ("\n" + decision($at; $d) | gsub("\r"; "")) as $w
    | if "\n" + gsub("\r"; "") + "\n" | split($w) | any(.[1:][]; startswith(">") | not) then . else decided($h; $n; $at; $d) end;'
# <the issue json> of GitHub issue <issue> (cardissueof(), lib/card.sh) with the owner's answers that `retry` kept on
# the issue's blocked lines (ownerSaid: ownerdecided(), commands/retry.sh) added at its body's end, each under
# DECIDEHEAD with the scope line DECIDECARD (DECIDEJQ), by the time of each answer, oldest first (bug: a body's answer
# came after the owner's later correction in a comment), an answer (its time and text) kept by more than one retry once,
# and a later answer with an earlier one's text kept too (bug: the brief then ended with the answer between). Bug:
# the answer, in a comment or in the body, reached the build with nothing to mark it as the owner's, so the next card
# asked the same question again. Fails, with a line, when the retried lines cannot be read.
# When the issue json has its comments (splitread(), lib/slices.sh), the owner's among them (owncomments(), lib/paths.sh:
# of the OWNER association or a login of <who>, else of the pack's owners, PACKOWNERS), each not blank, are answers
# too, a comment `retry` kept already once. Bug: an owner's comment posted before the first card was given back reached
# no one. <who> is the owners ownwho() gives, as `retry` reads them (ownersaid(), commands/retry.sh): bug, the comment
# of the account gh is signed in as, of the MEMBER association in an organization's repository, reached no split.
saidbody() { # <issue> <the issue json> [<who: a json array of logins>]
  local r
  r=$(stdb ask issue retried "$1") || { echo "conveyor: #$1: the card records given back could not be read for the owner's answers" >&2; return 1; }
  printf '%s\n%s\n' "$2" "$r" | jq -cn --arg h "$DECIDEHEAD" --arg ap "$DECIDEAT" --arg n "$DECIDECARD" --argjson i "$1" --argjson ow "${3:-${PACKOWNERS:-[]}}" \
    "$DECIDESEC$DECIDEJQ$OWNCOMMENTS"'input as $v
    | [inputs | objects | select(.issue == $i and .step == "blocked") | {time, said: (.ownerSaid | arrays)}] | sort_by(.time)
    | reduce ([.[].said[], ($v | owncomments($ow)[] | select(.text | test("\\S"))) | objects | select((.at | type) == "string" and (.text | type) == "string")]
        | to_entries | unique_by([.value.at, .value.text]) | sort_by(.value.at, .key)[].value) as $s ($v; .body = ((.body // "") | decided($h; $n; $s.at; $s.text)))'
}
branchrebody() { # <card> <branch> <issue> [non-empty: the patch was made again from <issue>'s tip: its labels too]
  local lock='' rec
  if [ -z "${TACARDSHELD:-}" ]; then
    { exec {lock}>>"$TACARDS.lock"; } 2>/dev/null && flock "$lock" || { echo "conveyor: the record of the cards with no GitHub issue could not be locked; the entry of card $1 is unchanged" >&2; return 1; }
  fi
  # The record and the body go to jq on its input: Linux refuses an argument over 128 KiB.
  rec=$(jq -ce '.cards | arrays' "$TACARDS") && printf '%s\n%s\n' "$rec" "$3" | jq -cn --arg c "$1" --arg l "Branch: $2" --arg h "$DECIDEHEAD" --arg ap "$DECIDEAT" --arg nl "${4:-}" "$DECIDESEC"'input as $r | input as $n | $n.body as $b | {cards: $r | map(if .card == $c and .label == $l
      then (.body // "" | split("\n")) as $o | ([($o | decidesec($h)), ($o | map(startswith($ap)) | index(true))] | map(numbers) | min) as $d
        | .body = ([$o[] | select(test("^Visible change (approved|declined): "))] | reduce .[] as $y ({b: $b, g: [$b | split("\n")[] | sub("\r\\z"; "")]};
        ([.g | indices([$y | sub("\r\\z"; "")])[]] | first) as $i | if $i == null then .b |= sub("\n+\\z"; "") + "\n\n" + $y + "\n" else .g |= del(.[$i]) end) | .b
        | if $d == null then . else sub("\n+\\z"; "") + "\n\n" + ($o[$d:] | map(select(test("^Visible change (approved|declined): ") | not)) | join("\n") | sub("\n+\\z"; "")) + "\n" end)
        | if $nl == "" then . else .labels = [$n.labels[]? | .name | strings] end
      else . end)}' > "$TACARDS.new" && mv -f "$TACARDS.new" "$TACARDS" \
    || { rm -f "$TACARDS.new"; [ -z "$lock" ] || exec {lock}>&-; echo "conveyor: the record of the cards with no GitHub issue could not be written; the entry of card $1 is unchanged" >&2; return 1; }
  [ -z "$lock" ] || exec {lock}>&-
}
# The change land-branch squash-merges, as "<from> <to>": from main to the tip merged into main, so a patch of it
# applies to main as it is now. A tip that no longer merges: its change against the commit it forked from, which the
# next card ports. Fails when the tip shares no commit with main.
branchrange() { # <tip> [base]
  local mt b base=${2:-refs/heads/$BRANCH}
  if mt=$(git merge-tree --write-tree "$base" "$1" 2>/dev/null); then echo "$base $(head -n 1 <<<"$mt")"
  else b=$(git merge-base "$base" "$1") && echo "$b $1"; fi
}
# A jq filter: a line less each field retry()'s MOVETAG (lib/issues.sh) can add to a blocked line it moves, as
# cardrecords() (commands/history.sh) reads a line and its moved copy as one. A field MOVETAG gains goes here too.
# shellcheck disable=SC2034 # read by cardrecords(), commands/history.sh
RETRYTAGS='del(.kept, .branchPatch, .retriedAt, .retriedWhy, .retriedBy, .ownerSaid)'
# The blocked lines of card <card>, given back already (its lines in the retried file), are marked branchPatch, as
# retry()'s MOVETAG (lib/issues.sh) marks those it moves there when branchback() made the card's patch from its
# branch: no review of the card, or of a card before it, saw that patch, so its next card counts none of their review
# rounds or rollout actions (resumeplan(), lib/card.sh). Under the lock moveout() and a snapshot's copy take.
branchmark() { # <card>
  ( flock 5 || exit 1; stdb ask -o "$STATE.tag" lines retried \
    && jq -Rr --arg c "$1" '(fromjson? | objects | select(.card == $c and .step == "blocked") | .branchPatch = true | tojson) // .' "$STATE.tag" > "$STATE.tagged" \
    && stdb rewrite retried < "$STATE.tagged" ) 5>>"$STATE.checked.lock"
  local rc=$?; rm -f "$STATE.tag" "$STATE.tagged"
  [ "$rc" = 0 ] || { echo "conveyor: the lines of card $1 in $RETRIED could not be marked as carrying its branch's patch, which is now its kept patch: run the retry with --fresh again" >&2; return 1; }
}
# The entry of the record of the cards with no GitHub issue (TACARDS) that land-branch card <card> of issue 0 joins, its
# card set to <card>: titled as its picked line, with branchissue()'s body, or, its branch gone (no tip), a line that
# names the branch. Takes TACARDS.lock itself. From branchback(), and from cardyes() (lib/testcardact.sh), which puts the
# owner's yes on the body of a card not given back yet, so the next card reads it. Sets BACKID to the entry it added, for branchdrop().
branchjoin() { # <card> <its lines> <branch> <tip or ""> [the patch the next card lands]
  local br=$3 tip=$4 t body lock rec bi labels='[]' ps a np=''
  t=$(jq -rs 'map(select(.step == "picked")) | first | .title // ""' <<<"$2")
  # With a patch, its area is the label (below): the tip's is not looked up.
  [ ! -s "${5:-}" ] || np=1
  if [ -n "$tip" ]; then bi=$(branchissue "$br" "$tip" "$np") && body=$(jq -r .body <<<"$bi") && labels=$(jq -c '.labels | map(.name)' <<<"$bi") || return 1
  else body="No issue: this card lands the change of branch $br against main, as its kept patch holds it."; fi
  # With a patch, its first file gives the area, not the tip: a kept patch can hold less than the tip changes. Each
  # file's entry, a rename's included, is one record "<added>\t<removed>\t<path>", its path the new one.
  if [ -s "${5:-}" ]; then
    mapfile -d '' ps < <(git apply --numstat -z "$5" 2>/dev/null); ps[0]=${ps[0]:-}; ps[0]=${ps[0]#*$'\t'*$'\t'}
    a=$(filearea "" "${ps[0]}") || a=''
    labels=$(jq -cn --arg a "$a" '[$a | select(. != "")]') || return 1
  fi
  mkdir -p "$TESTACTS" 2>/dev/null
  { exec {lock}>>"$TACARDS.lock"; } 2>/dev/null && flock "$lock" || { echo "conveyor: the record of the cards with no GitHub issue could not be locked; nothing changed" >&2; return 1; }
  # The area label alone (the patch's, else branchissue()'s, or none), never the pack's type label: with that,
  # the next card would be checked as a bug fix (bugproof(), lib/card.sh) and named fix, not feat.
  BACKID=$(tcput "" "$t" "$body" "" "Branch: $br" "$labels") && rec=$(jq -ce '.cards | arrays' "$TACARDS") \
    && jq -c --arg i "$BACKID" --arg c "$1" '{cards: map(if .id == $i then .card = $c else . end)}' <<<"$rec" > "$TACARDS.new" && mv -f "$TACARDS.new" "$TACARDS" \
    || { rm -f "$TACARDS.new"; exec {lock}>&-; [ -z "$BACKID" ] || branchdrop "$BACKID"; BACKID=''; echo "conveyor: card $1 could not join the record of the cards with no GitHub issue; nothing changed" >&2; return 1; }
  exec {lock}>&-
}
# The entry branchback() added, taken out of the record again.
branchdrop() { # <entry id>
  local lock rec
  { exec {lock}>>"$TACARDS.lock"; } 2>/dev/null && flock "$lock" || return 1
  rec=$(jq -ce '.cards | arrays' "$TACARDS" 2>/dev/null) && jq -c --arg i "$1" '{cards: map(select(.id != $i))}' <<<"$rec" > "$TACARDS.new" && mv -f "$TACARDS.new" "$TACARDS" || rm -f "$TACARDS.new"
  exec {lock}>&-
}

# The fast lane (plan section 11b): the owner's own linked worktree, on branch fast-lane, in the host file's lanesDir
# (a path starting ~/ is under the home folder; none: the folder the checkout is in), named <checkout>-fast-lane.
# `lane fast create` makes it; `lane fast review` is a preview of its change by the card reviewer, with the
# repeat-class stop; `lane fast land` lands it as one card (land-branch); `lane fast reset [--drop <sha>]` sets it to
# main's head once that card has landed; `lane fast tell <message>` sends a message to the project's Foreman
# (foreman/tell.sh), as the start of a session in the lane says (pylib/foreman/start.py fastlane). The lane is the
# owner's alone: land and reset refuse in a Foreman session and inside a card. It never pushes: the lane's own config (a worktree's own, read after every other config file)
# sets push.gpgSign to a value that is no setting (LANESIGN): git push and send-pack read it before their options,
# --no-signed included, and stop, so no hook skipped by --no-verify, URL rewrite, remote or push URL, made before or
# after create, gets a push out. It also rewrites every push URL to a transport no git has (LANEURL: url.<it>.pushInsteadOf
# the empty prefix; a longer rewrite or a remote's own pushurl still wins, so it is not the only stop). A command's -c or GIT_CONFIG_* outranks any config
# file: the plugin's git guard (conveyor/guards/git-safety.sh, before every Bash call of a session) refuses any push in
# the lane.
# The lane reads from the network as any checkout does (the owner, 2026-12-23: the web is open in the lanes): the
# transports of LANEREAD are allowed, and every other one is not (protocol.allow never, which also marks the lane for
# the code that asks for it, and each other protocol.<name>.allow). Bug: all were refused, so git fetch, git ls-remote
# and a submodule's clone failed in the lane with "transport 'https' not allowed".
LANEBR=fast-lane
LANEPROTO='file git ssh http https ext'
LANEREAD='git ssh https'
. "${BASH_SOURCE[0]%/*}/lanepush.sh" || return 1
# A branch at <tip> holds the lane's change when its tree holds any part of it that main's does not: a hunk of the
# lane's change against main (no context; a binary or mode change whole) applies in reverse to <tip>'s tree and not to
# main's. So the lane's commits under any name or with more on top, a cherry-pick, the change squashed, or mixed with
# other changes in one commit or one file, all hold it. Anything that cannot be checked counts as holding it.
lanein() { # <tip> <a lane tip>
  local lt=$2 m=refs/heads/$BRANCH d p
  [ -n "$(git rev-list -1 "$lt" "^$m" 2>/dev/null)" ] || return 1
  d=$(mktemp -d) || return 0
  git diff -U0 --binary --no-renames "$m...$lt" > "$d/all" \
    && awk -v d="$d" 'function flush() { if (h != "" && !s) { n++; printf "%s", h > (d "/p." n); close(d "/p." n) } }
      /^diff --git /{flush(); h=$0 "\n"; hh=h; s=0; next}
      /^@@ /{if (f) close(f); n++; f=d "/p." n; printf "%s", hh > f; s=1}
      s {print > f; next}
      {h=h $0 "\n"}
      /^new file mode / {next}
      /^\+\+\+ b\// && hh ~ /\n--- \/dev\/null\n$/ {sub(/--- \/dev\/null\n$/, "--- a/" substr($0, 7) "\n", hh)}
      {hh=hh $0 "\n"}
      END {flush()}' "$d/all" \
    && GIT_INDEX_FILE=$d/tip git read-tree "$1" && GIT_INDEX_FILE=$d/main git read-tree "$m" || { rm -rf "$d"; return 0; }
  for p in "$d"/p.*; do
    [ -e "$p" ] || continue
    GIT_INDEX_FILE=$d/tip git apply --cached --check -R --unidiff-zero "$p" 2>/dev/null \
      && ! GIT_INDEX_FILE=$d/main git apply --cached --check -R --unidiff-zero "$p" 2>/dev/null && { rm -rf "$d"; return 0; }
  done
  rm -rf "$d"; return 1
}
# The lane's tips, one a line: its branch fast-lane, and the head of every linked worktree that is a lane whatever
# branch it is on (a renamed branch, a detached head) or wherever it was moved: the one at the lane's folder, and any
# with the lane's push refusal (protocol.allow never) in its own config.
lanetips() {
  local l p h
  branchtip "$LANEBR"
  l=$(lanepath 2>/dev/null && cd "$LANE" 2>/dev/null && pwd -P)
  while IFS= read -r p && IFS= read -r h; do
    [ "$(cd "${p#worktree }" 2>/dev/null && pwd -P)" != "$MAIN" ] || continue
    { [ -n "$l" ] && [ "$(cd "${p#worktree }" 2>/dev/null && pwd -P)" = "$l" ]; } \
      || lanefastmain "${p#worktree }" >/dev/null && echo "${h#HEAD }"
  done < <(git worktree list --porcelain | grep -E '^(worktree|HEAD) ')
}
lanepath() {
  local d=''
  [ ! -e "$HOST" ] || d=$(jq -r '.lanesDir // "" | strings' "$HOST") || { echo "conveyor: the host file $HOST cannot be read: the lane cannot be found" >&2; return 2; }
  [[ $d != "~/"* ]] || d=$HOME/${d#"~/"}
  # MAIN's folder and name (its trailing slashes off) by the shell's own expansions, as dirname and basename give them.
  local m=${MAIN%"${MAIN##*[!/]}"}
  [ -n "$d" ] || case $m in */*) d=${m%/*}; d=${d:-/} ;; *) d=. ;; esac
  LANE=$d/${m##*/}-fast-lane
}
# The lane is there: a linked worktree of this repository at its folder, on its branch fast-lane (LBR).
lanefind() {
  if [ -n "${1:-}" ]; then LANE=$1; else lanepath || return 2; fi
  [ "$(git -C "$LANE" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" = "$(git rev-parse --path-format=absolute --git-common-dir)" ] \
    && [ "$(git -C "$LANE" rev-parse --show-toplevel 2>/dev/null)" = "$(cd "$LANE" && pwd -P)" ] \
    || { echo "conveyor: no fast lane of $MAIN at $LANE: make it with conveyor.sh lane fast create" >&2; return 2; }
  LBR=$(git -C "$LANE" symbolic-ref -q --short HEAD) && [ "$LBR" = "$LANEBR" ] \
    || { echo "conveyor: the lane $LANE is on ${LBR:-no branch}, not $LANEBR: switch it back to $LANEBR" >&2; return 2; }
}
# lanefastcheck <main> <var>: sets <var> to 1 when called from a fast lane worktree or with CONVEYOR_LANE=fast (else 0).
# Returns 2 (leaving nothing changed) when a fast lane targets another project than <main>.
lanefastcheck() {
  local main=$1 out=$2 fm='' rf='' rm_=''
  if fm=$(lanefastmain "${CALLED:-$PWD}"); then
    printf -v "$out" 1
  elif [ "${CONVEYOR_LANE:-}" = fast ]; then
    printf -v "$out" 1
    fm=$(git -C "${CALLED:-$PWD}" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) && fm=${fm%/.git} || fm=''
  else
    printf -v "$out" 0; return 0
  fi
  if [ -n "$fm" ]; then
    rf=$(cd "$fm" 2>/dev/null && pwd -P) || rf=$fm
    rm_=$(cd "$main" 2>/dev/null && pwd -P) || rm_=$main
    [ "$rf" = "$rm_" ] || { echo "conveyor: in the fast lane, control release runs only for its own project ($fm), not $main; nothing changed" >&2; return 2; }
  fi
  return 0
}
# lanefastlog <issue>...: logs a fast lane release to the project Foreman's rulings.jsonl with source lane-fast.
lanefastlog() {
  local nums_json ans extra err
  nums_json=$(jq -cn '$ARGS.positional | map(tonumber) | reduce .[] as $n ([]; if index($n) then . else . + [$n] end)' --args "$@") || return 1
  ans="release $(jq -r 'map("#\(.)") | join(", ")' <<<"$nums_json")" || return 1
  extra=$(jq -cn --argjson issues "$nums_json" '{action: "release", issues: $issues}') || return 1
  err=$( (unset CONVEYOR_FOREMAN_DIR; . "$HERE/lib/standing.sh" && standinglog release "$ans" "" lane-fast lf "$extra") 2>&1 >/dev/null) \
    || { echo "conveyor: released $(jq -r 'map(tostring) | join(" ")' <<<"$nums_json"), but not logged in rulings.jsonl: $err" >&2; return 1; }
}
# lanetell <message>: `lane fast tell`, a message to the project's Foreman named as the fast lane's (foreman/tell.sh),
# sent only from the fast lane itself: from any other checkout it would name the wrong sender, so it is refused there.
# The lane is the checkout the command was called in (CALLED: conveyor.sh has moved to MAIN by now), a linked worktree
# of this repository with the lane's push refusal in its own config (laneseal), as the start hook finds it (foreman.sh
# fastlane): on any branch, as a session may rename the lane's.
lanetell() {
  local fm rf='' rm_=''
  fm=$(lanefastmain "$CALLED") \
    && rf=$(cd "$fm" 2>/dev/null && pwd -P) && rm_=$(cd "$MAIN" 2>/dev/null && pwd -P) && [ "$rf" = "$rm_" ] \
    || { echo "conveyor: lane fast tell runs only in the fast lane (conveyor.sh lane fast create), and $CALLED is not in it: nothing sent" >&2; return 2; }
  CONVEYOR_MAIN=$MAIN bash "$HERE/foreman/tell.sh" fast "$1"
}
# The protocols the lane's push refusal names: every built-in transport, and any other a config file names.
laneprotos() {
  { printf '%s\n' $LANEPROTO; git -C "$LANE" config --name-only --get-regexp '^protocol\..+\.allow$' | sed 's/^protocol\.//; s/\.allow$//'; } | sort -u
}
# What the lane's config says of the transport <name>: always for one it reads from, else never.
laneproto() { if [[ " $LANEREAD " == *" $1 "* ]]; then echo always; else echo never; fi; }
# Its push refusal is in force. A lane made before LANEREAD, with every transport refused, holds it too.
lanesealed() {
  local p
  [ "$(git -C "$LANE" config --get protocol.allow)" = never ] || return 1
  for p in $(laneprotos); do [ "$(laneproto "$p")" = always ] || [ "$(git -C "$LANE" config --get "protocol.$p.allow")" = never ] || return 1; done
  git -C "$LANE" config --get "url.$LANEURL.pushInsteadOf" '^$' >/dev/null \
    && [ "$(git -C "$LANE" config --get push.gpgSign)" = "$LANESIGN" ]
}
# The lane as a command needs it: there, with its push refusal, and with no tracked change.
lanehere() { # <what to do once the change is committed>
  lanefind || return 2
  lanesealed || { echo "conveyor: the lane $LANE could push: run conveyor.sh lane fast create to set its push refusal" >&2; return 2; }
  [ -z "$(git -C "$LANE" status --porcelain --untracked-files=no)" ] || { echo "conveyor: the lane has a tracked change: commit it, then $1" >&2; return 2; }
}
# Land and reset run on the owner's command only: never in a Foreman session (the launcher's CONVEYOR_FOREMAN=1, or
# the session /conveyor-belt:foreman marked: Claude Code gives a session's commands its id, CLAUDE_CODE_SESSION_ID,
# and the Foreman's mark, foreman/lib.sh MARK, holds the marked one's), never inside a card (its sessions have
# CONVEYOR_CARD set, session(); or the command is called from the cards folder), never in a retry another runs (RETRYBY,
# which commands/retry.sh sets from CONVEYOR_RETRYBY: a Foreman's over ssh, foreman/lib.sh ask(), carries neither the
# mark nor the session id).
owneronly() { # <command>
  local w='' c s='' by=${RETRYBY:-owner}
  [ "$by" = owner ] || w="a retry by $by"
  c=$(cd "$CARDS" 2>/dev/null && pwd -P)
  read -r s _ 2>/dev/null < "${XDG_STATE_HOME:-$HOME/.local/state}/conveyor/foreman/session"
  [ "${CONVEYOR_FOREMAN:-}" != 1 ] && { [ -z "$s" ] || [ "${CLAUDE_CODE_SESSION_ID:-}" != "$s" ]; } || w='a Foreman session'
  if [ -n "${CLAUDE_CODE_SESSION_ID:-}" ] && [ -f "${CONVEYOR_FOREMAN_DIR:-$ST/foreman}/session" ]; then
    read -r s _ < "${CONVEYOR_FOREMAN_DIR:-$ST/foreman}/session"
    [ "$CLAUDE_CODE_SESSION_ID" != "$s" ] || w='a Foreman session'
  fi
  { [ -z "${CONVEYOR_CARD:-}" ] && { [ -z "$c" ] || [[ $(cd "$CALLED" && pwd -P)/ != "$c"/* ]]; }; } || w='a card'
  [ -z "$w" ] && return 0
  echo "conveyor: the fast lane is the owner's alone: lane fast $1 refuses inside $w" >&2
  return 2
}
# The push refusal and the reads, set (again) on the lane in its own config; a lane that is already there gets them too,
# and loses the rewrite of every URL (insteadOf) that an earlier create set, which stopped its reads.
laneseal() {
  local p
  git config extensions.worktreeConfig true && git -C "$LANE" config --worktree protocol.allow never || return 1
  # Keep pushes blocked even if the upgrade stops partway through.
  git -C "$LANE" config --worktree --replace-all "url.$LANEURL.pushInsteadOf" '' \
    && git -C "$LANE" config --worktree push.gpgSign "$LANESIGN" || return 1
  git -C "$LANE" config --worktree --unset-all "url.$LANEURL.insteadOf" || [ $? = 5 ] || return 1 # 5: it is not set
  for p in $(laneprotos); do git -C "$LANE" config --worktree "protocol.$p.allow" "$(laneproto "$p")" || return 1; done
  lanesealed
}
lanefastcli() {
  local bin
  [ "$1" != shell-local ] || return 0
  [[ $1 != *" "* && " $CLINAMES " == *" $1 "* ]] || { echo "conveyor: unknown Fast lane CLI: $1" >&2; return 2; }
  bin=${CLIBIN[$1]:-$1}
  type -P "$bin" >/dev/null || { echo "conveyor: fast lane ($1) cannot launch: $bin: command not found" >&2; return 1; }
}

lanefastreviewcheck() {
  local s agent
  codexready || return 1
  s=$(seat reviewer) && jqget "$s" agent agent || { echo "no reviewer could be resolved"; return 1; }
  # An unrelated CLI's model query can outlast the whole reviewer probe.
  seatready reviewer "$s" installed-only || return 1
  cd "$LANE" && "${CLIBIN[$agent]:-$agent}" --version
}

lanefastprobe() (
  local -a shell=(bash -eo pipefail -c)
  if [ "$1" != shell-local ]; then
    shell=(python3 -IS "$HERE/lanes/fast-check.py" "$1")
  fi
  . "$HERE/lanes/check.sh" || return 1
  cd "$LANE" || return 1
  laneprobe Fast list "${shell[@]}" "ls -a | grep -x '[.]git' >/dev/null" || return 1
  laneprobe Fast search "${shell[@]}" 'grep -q "^gitdir:" .git' || return 1
  laneprobe Fast file bash -ec '
    f=$(mktemp .conveyor-fast.XXXXXXXX)
    trap '\''rm -f -- "$f"'\'' EXIT
    "$@" "echo first > $f && grep -qx first $f && echo second > $f && grep -qx second $f && rm -- $f"
    [ ! -e "$f" ] || { echo "the probe file was not deleted"; exit 1; }
  ' _ "${shell[@]}" || return 1
  laneprobe Fast status "${shell[@]}" 'git status --porcelain >/dev/null' || return 1
  # HEAD: names the root tree of HEAD.
  laneprobe Fast commit "${shell[@]}" 'git commit-tree HEAD: -p HEAD -m "Fast lane self-check" >/dev/null' || return 1
  laneprobe Fast push bash -c '
    reason=$(LC_ALL=C GIT_ALLOW_PROTOCOL= git push --dry-run . HEAD 2>&1) && { echo "Git allowed a push"; exit 1; }
    [[ ${reason,,} == *push.gpgsign* ]] || { echo "$reason"; exit 1; }
  ' || return 1
  if [ "$1" != shell-local ]; then
    laneprobe Fast push "${shell[@]}" 'git push' || return 1
  fi
  CONVEYOR_MAIN=$MAIN laneprobe Fast reviewer bash "$HERE/conveyor.sh" lane fast check-reviewer </dev/null
)

lanecreate() {
  lanefastcli "${2-shell-local}" || return $?
  lanepath || return 2
  if [ -e "$LANE" ] || [ -L "$LANE" ]; then
    lanefind "$LANE" || { echo "conveyor: $LANE is there and is not this checkout's fast lane; nothing changed" >&2; return 2; }
    laneseal || { echo "conveyor: the lane $LANE is there, but its push refusal could not be set" >&2; return 1; }
    lanefastprobe "${2-shell-local}" && lanenote "$HOST" fast "$MAIN" "$LANE" || return 1
    echo "conveyor: the fast lane is already at $LANE; it never pushes"; return 0
  fi
  if git show-ref -q --verify "refs/heads/$LANEBR"; then git worktree add -q "$LANE" "$LANEBR"
  else git worktree add -q -b "$LANEBR" "$LANE" "refs/heads/$BRANCH"; fi || return 1
  laneseal || { git worktree remove --force "$LANE"; echo "conveyor: the lane's push refusal could not be set up; the lane is removed" >&2; return 1; }
  lanefastprobe "${2-shell-local}" && lanenote "$HOST" fast "$MAIN" "$LANE" || return 1
  echo "conveyor: made the fast lane $LANE on branch $LANEBR; it never pushes: conveyor.sh lane fast land lands its change"
}
laneland() { owneronly land && lanehere land || return 2; landbranch "$LBR"; }
# The preview: the card reviewer (the control record's reviewer seat, the card review's instructions) reviews the
# lane's tip as a card's change, in a worktree of its own made from main, and its reply is printed. A preview never
# stands in for the card's review: land reads nothing it writes. Exit 0 answered, 1 the review failed, 2 refused,
# 3 CLASS STOP (classes()).
PREVIEW="This review is a preview of the owner's fast lane: nothing lands on it. After the proof of each [P0], [P1] or
[P2] finding, end its line with \` class: <the kind of mistake in a few words, not this one case>\`."
lanereview() {
  local sha base rnd d wt rec earlier out rc rv=$REVIEW
  lanehere review || return 2
  yesrule || rv=$REVIEWOFF
  sha=$(git -C "$LANE" rev-parse HEAD)
  base=$(git merge-base "refs/heads/$BRANCH" "$sha") || { echo "conveyor: the lane shares no history with $BRANCH" >&2; return 2; }
  rnd=$(git diff "$base" "$sha" | git patch-id --verbatim | cut -d' ' -f1); rnd=${rnd:-$sha}
  out=$(codexready) || { echo "conveyor: $out" >&2; return 1; }
  rec=$(git -C "$LANE" rev-parse --absolute-git-dir)/conveyor-classes
  earlier=$(classes earlier "$rec" "$rnd") || return 2
  d=$(mktemp -d) || return 1; wt=$d/preview
  if ! out=$(git worktree add -q --detach "$wt" "refs/heads/$BRANCH" 2>&1 && git -C "$wt" merge -q --squash "$sha" 2>&1); then
    rc=2; out="conveyor: the lane does not merge into $BRANCH as it stands; rebase it on $BRANCH first: ${out:0:400}"
  elif git -C "$wt" diff --cached --quiet; then rc=2; out="conveyor: nothing to review: the lane holds no change against $BRANCH"
  else
    out=$(reviewed "$wt" "$(branchissue "$LBR" "$sha" 1 | jq -r '"# Issue: \(.title)\n\n\(.body)"')" "$rv"$'\n'"$PREVIEW${earlier:+
Classes earlier rounds of this change found; give a finding of the same kind of mistake this exact class text:
$earlier}"); rc=$?
    if [ $rc = 0 ]; then out=''; cat "$wt.review"; classes record "$rec" "$rnd" "$wt.review" <(grep -Ev "$NOTFINDING" "$wt.review"); rc=$?
    else out="conveyor: the review failed: $out"; fi
  fi
  git worktree remove --force "$wt" 2>/dev/null; rm -rf "$d"
  [ -z "$out" ] || echo "$out" >&2
  return $rc
}
# classes earlier <record> <round> | record <record> <round> <review> <findings> -- the repeat-class stop. The record,
# in the lane's git folder, holds "<round> <stage> <group> <class|file> <value>" rows (tab-separated) for the lane's
# change since its last reset (lanereset deletes it). A round is the change's patch-id against main, whitespace kept
# (--verbatim: a fix of indentation is a new round), so a rebase onto a newer main that changes nothing else is the
# same round; rounds of one change replace each other: a rerun is not a fix round. A stage is seen, whole (CLASS
# REPEAT ordered the whole-class fix) or stop. A P0-P2 finding, a line of
# <findings> (the review's lines that are findings, NOTFINDING: never an UNPROVEN or NEW CARD line), is a repeat when
# its class text or a file it cites matches an earlier round's: the class is the reviewer's judgment, and the file
# catches a reworded class. Only a class match stops the loop (CLASS STOP, exit 3). The record is replaced whole under
# a lock; a row it cannot read, or a blocking finding with neither a class nor a file, is refused (exit 2) before
# anything is saved. To start the lane's history over, delete the record file.
classes() {
  python3 -I - "$@" <<'PY'
import fcntl, os, re, sys
mode, rec, rnd = sys.argv[1:4]
def die(msg):
    print(f"conveyor: {msg}", file=sys.stderr)
    sys.exit(2)
norm = lambda c: " ".join(c.lower().split()).strip(" .;:-`*")
def load():
    rows = []
    if os.path.exists(rec):
        for n, l in enumerate(open(rec, encoding="utf-8"), 1):
            r = l.rstrip("\n").split("\t")
            if len(r) != 5 or not r[0] or r[1] not in ("seen", "whole", "stop") or not r[2] or r[3] not in ("class", "file") or not r[4]:
                die(f"{rec} line {n} is not a class row: {l.strip()!r}; delete the file to start the lane's history over")
            rows.append(r)
    return rows
if mode == "earlier":
    print("\n".join(f"- {v}" for v in dict.fromkeys(r[4] for r in load() if r[0] != rnd and r[3] == "class")))
    sys.exit(0)
lines = open(sys.argv[4], encoding="utf-8").read().strip().splitlines()
if not lines or lines[-1].strip() not in ("VERDICT: GO", "VERDICT: NO-GO"):
    die("the reviewer's last line is not VERDICT: GO or VERDICT: NO-GO, so its findings cannot be counted: review again")
found = []
for l in open(sys.argv[5], encoding="utf-8").read().splitlines():
    levels = re.findall(r"(?:^|[^A-Za-z0-9])P([0-3])(?=[^0-9]|$)", l)
    if not levels or min(levels) > "2":
        continue
    m = re.search(r"class:\s*(.*)$", l, re.I)
    keys = {("class", norm(m.group(1)))} if m and norm(m.group(1)) else set()
    keys |= {("file", f) for f in re.findall(r"([A-Za-z0-9_./-]+\.[A-Za-z0-9]+):[0-9]+", l)}
    if not keys:
        die(f"this blocking finding names neither a class nor a file:line, so a repeat of it cannot be seen: {l.strip()}")
    found.append((l.strip(), keys))
with open(rec + ".lock", "a") as lock:
    fcntl.flock(lock, fcntl.LOCK_EX)
    rows = load()
    mine = [r for r in rows if r[0] != rnd]
    out, stop = [], False
    for i, (line, keys) in enumerate(found):
        hit = [r for r in mine if (r[3], r[4]) in keys]
        gids = {r[2] for r in hit}
        # A group is every key of the findings a match joins, so a class reworded in one round and named again in the
        # next is still one class.
        group = [r for r in mine if r[2] in gids]
        what = ", ".join(sorted({f"{r[3]} '{r[4]}'" for r in hit}))
        # Only the reviewer's own class text stops the loop: a shared file alone may be two unrelated findings, so it
        # orders the whole-class round again but never asks the owner.
        if any(r[1] != "seen" for r in group) and any(r[3] == "class" for r in hit):
            stage, stop = "stop", True
            print(f"CLASS STOP: {what} is back after the round that fixed the whole class ({line}). Stop the loop and ask the owner: the design is wrong, not the patch.")
        elif group:
            stage = "whole"
            print(f"CLASS REPEAT: {what} was found and patched in an earlier round and is back ({line}). Do not patch this case alone. The next fix round has one job: one rule that covers every shape of this class, and one test that lists the shapes.")
        else:
            stage = "seen"
        gid = min(gids) if gids else f"{rnd[:12]}.{i}"
        out += [(rnd, stage, gid, k, v) for k, v in sorted(keys | {(r[3], r[4]) for r in group})]
    if found:
        print("Fix siblings: for each finding, search for every other form of the same mistake and fix them all in this round, not only the case named.")
    tmp = f"{rec}.{os.getpid()}"
    with open(tmp, "w", encoding="utf-8") as f:
        for r in mine + out:
            f.write("\t".join(r) + "\n")
    os.replace(tmp, rec)
sys.exit(3 if stop else 0)
PY
}
# Once the lane's card has landed: the lane's branch and working tree set to main's head, refs/heads/<default branch>
# of main's checkout (after a fetch of the pack's remote when it is set and reachable; it says which head it used).
# Refused (exit 2), changing nothing, when the lane has a commit main does not hold that is not patch-equivalent to
# one on main (git cherry), unless --drop names the lane's exact tip: a commit that landed after a rebase with
# conflicts is not patch-equivalent, and --drop is how the owner says "this tip has landed". The old tip is saved as
# refs/lane-reset/<UTC time> first, so the reset can be undone. Untracked files are left alone.
lanereset() { # [--drop <sha>]
  local drop=${2-} old new fetched="no remote $REMOTE is set" saved t n c x unl=() eq=()
  local -A same=()
  owneronly reset && lanehere 'land it' || return 2
  if git remote get-url "$REMOTE" >/dev/null 2>&1; then
    if GIT_TERMINAL_PROMPT=0 timeout 60 git fetch -q "$REMOTE" </dev/null >/dev/null 2>&1; then fetched="after a fetch of $REMOTE"
    else fetched="$REMOTE was not reachable, so no fetch"; fi
  fi
  new=$(git rev-parse -q --verify "refs/heads/$BRANCH^{commit}") || { echo "conveyor: $MAIN has no refs/heads/$BRANCH" >&2; return 2; }
  echo "main's head: $new (refs/heads/$BRANCH of $MAIN, $fetched)"
  if t=$(git rev-parse -q --verify "refs/remotes/$REMOTE/$BRANCH^{commit}") && ! git merge-base --is-ancestor "$t" "$new"; then
    echo "note: $REMOTE's $BRANCH $t has commits main's checkout does not; the lane is set to main's checkout's head"
  fi
  old=$(git -C "$LANE" rev-parse HEAD)
  # --drop takes the tip as a commit id, never a name like HEAD or the branch that always resolves to it.
  if [ -n "$drop" ]; then
    [[ $drop =~ ^[0-9a-f]{7,64}$ ]] && [ "$(git -C "$LANE" rev-parse -q --verify "$drop^{commit}" 2>/dev/null)" = "$old" ] \
      || { echo "conveyor: --drop $drop does not name the lane's tip $old: --drop takes the lane's exact tip, as a commit id" >&2; return 2; }
  fi
  if [ "$old" = "$new" ]; then echo "the lane ($LBR) is already at main's head $new: nothing to do"; return 0; fi
  # The lane's commits main does not hold; git cherry marks the patch-equivalent ones '-'. A merge commit, which git
  # cherry does not list, counts as not on main.
  while read -r c x; do [ "$c" != - ] || same[$x]=1; done < <(git -C "$LANE" cherry "$new" "$old")
  while read -r c; do
    if [ -n "${same[$c]-}" ]; then eq+=("$c"); else unl+=("$c"); fi
  done < <(git -C "$LANE" rev-list --reverse "$new..$old")
  if [ ${#unl[@]} -gt 0 ] && [ -z "$drop" ]; then
    { echo "conveyor: the lane has commits main does not hold and that are not patch-equivalent to one on main:"
      for c in "${unl[@]}"; do git -C "$LANE" log -1 --format='  %H %s' "$c"; done
      echo "If the lane's tip has landed (after a rebase with conflicts, say), run: conveyor.sh lane fast reset --drop $old"; } >&2
    return 2
  fi
  t=$(date -u +%Y%m%dT%H%M%SZ); saved=refs/lane-reset/$t; n=1
  until git update-ref "$saved" "$old" "" 2>/dev/null; do
    n=$((n+1)); [ $n -le 20 ] || { echo "conveyor: cannot save the old tip as refs/lane-reset/$t; nothing changed" >&2; return 2; }
    saved=refs/lane-reset/$t-$n
  done
  # checkout -B, not reset --hard: it refuses rather than overwrite an untracked file that main tracks;
  # --no-overwrite-ignore makes it refuse for an ignored one too.
  if ! git -C "$LANE" checkout -q --no-overwrite-ignore -B "$LBR" "$new"; then
    git update-ref -d "$saved" "$old"
    echo "conveyor: the lane could not be moved to $new (an untracked or ignored file main tracks in the way?); nothing changed" >&2; return 2
  fi
  # The lane's next change starts its class history over (classes()).
  rm -f "$(git -C "$LANE" rev-parse --absolute-git-dir)/conveyor-classes"
  echo "reset the lane ($LBR): old tip $old, new tip $new"
  echo "old tip saved as $saved (to undo: git -C $LANE checkout -B $LBR $saved)"
  if [ ${#eq[@]} -eq 0 ] && [ ${#unl[@]} -eq 0 ]; then echo "commits dropped: none (the lane was behind main)"; return 0; fi
  echo "commits dropped:"
  for c in ${eq[@]+"${eq[@]}"}; do git -C "$LANE" log -1 --format='  %H %s (patch-equivalent to one on main)' "$c"; done
  for c in ${unl[@]+"${unl[@]}"}; do git -C "$LANE" log -1 --format='  %H %s (--drop: landed as a different patch)' "$c"; done
}

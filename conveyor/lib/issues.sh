# SPDX-License-Identifier: Apache-2.0
. "${BASH_SOURCE[0]%/*}/tracker.sh" && . "${BASH_SOURCE[0]%/*}/issueform.sh" && . "${BASH_SOURCE[0]%/*}/privmode.sh" && . "${BASH_SOURCE[0]%/*}/grow.sh" || return 1 # tracker_write(), gh_run() and UNESCAPE; issueform(); privmode(); ghissues(), the paged list openissues() reads
# The state folders other than ST that an older engine may have written this checkout's card records to, each that
# holds card records, one a line: the checkout's own conveyor/state when the host file names another state folder for
# it, and /conveyor/state, where an engine whose project path came out empty wrote (`//conveyor`). This belt reads
# neither: retry names one that holds a card of the issue it is asked for, and doctor names each.
strays() {
  local s; for s in "$MAIN/conveyor/state" /conveyor/state; do
    [ -s "$s/cards.jsonl" ] && [ "$(p_realpath "$s")" != "$(p_realpath "$ST")" ] && printf '%s\n' "$s"
  done
  return 0
}
# Under the lock: every line of the issue's blocked card (of each, when it was blocked more than once) moves from the
# card records to the retried file, so the issue has no card and pick takes it again. A card that ended closed because
# its issue was closed while it was blocked, or that the owner shut (shut()), counts as blocked. Nothing changes when the issue
# has no card, or a card of it is still open (in flight, or stopped mid-card), has landed (or was pushed) or has closed it,
# or a blocked card's process is still alive. The records are
# rewritten in place, never replaced: the lock is held on the file itself, and a writer waiting for it must find the same file when its turn comes.
# A main-red fix card (issue 0, mainred.sh redpick()) is given back by its card id: its lines move out the same way, and the loop
# picks its main commit's entry again, resuming kept work only after a hand landing. So is a card of no issue (a Tests page card, a Foreman order, a review follow-up, a release fix card or a split part: testpick(),
# lib/testaction.sh): the loop picks its action again, a new card that starts from its kept work (resumeplan()). So is a land-branch card of issue 0 (branchback(), lib/lane.sh). A card of no issue with no lines that its entry of TACARDS still names was given back already (by retry, or by testpick()'s own retry): it is refused, and the refusal says so and how to hold or shut it (#1863), but with fresh its kept work (and that of the cards given back before it) moves out as below, so its next card builds from nothing, or, of a land-branch card, from its branch's tip (branchback() reads the card's lines in the retried file, and is told the card was given back, so it adds no entry: a shut that took the entry off meanwhile stays done); a held one stays held. Named by its entry's id after a later pick gave the entry a new card, the retry is of that card. The ended list's lines (endedrecs(), lib/records.sh) count as the card's: an archived card that landed is refused, and one shut is given back, its lines moving from the list (moveout()).
# RETRYWHY, when set, is why the loop retried the card itself (speedretry()): its blocked line keeps it as retriedWhy. RETRYBY, who gave it back (commands/retry.sh), as retriedBy (reviewretried(), lib/views.sh), or RETRYREC when set (yes for the owner's answer to a wait for their yes), which the Board does not show. HELDSTAYS, when set: the issue is held and this retry leaves it held (retryagain(), commands/retry.sh), so it is said to be given back, not picked again (bug: both were said). OWNHOLD, when set: the issue's hold is the caller's own, put on just before and taken off again when the retry is refused (commands/unblock.sh), so a refusal does not say the issue is held.
# What retry()'s refusal of <card>, given back already, says --fresh would do, from <its lines>. --fresh is named only
# where branchback() (lib/lane.sh) takes it: a land-branch card's branch must still be there.
freshsay() { # <card> <its lines>
  local br
  br=$(cardbranch "$2")
  if [ -z "$br" ]; then echo "to have its next card build from nothing, run \`conveyor.sh retry $1 --fresh\`"
  elif branchtip "$br" >/dev/null; then echo "to have its next card start from its branch's tip, run \`conveyor.sh retry $1 --fresh\`"
  else echo "its branch $br is gone, so its next card cannot start from that branch"; fi
}
# How retry() reads the ends of the cards of its card lines (stdin) that <key> (a jq filter, with the args after it)
# selects: none, open, landed, swapped, moved or blocked.
# A card with a pushed line has landed, whatever line follows it and whatever their times: its commit is on main. So has a split part shut as done on main (done "main", partdone(), lib/partwait.sh): its archived shut line is read after it here.
# A split part dropped as moved out (MOVEDOUT, partdone(), lib/partwait.sh) is "moved": it did not land. Bug: retry said it landed.
retryends() { # <key> <jq args>...
  jq -rs "${@:2}" --arg shut "$SHUT" --arg own "$OWNSHUT" --arg eng "$ENGSHUT" --arg swap "$SWAPPED" --arg mv "$MOVEDOUT" "$CARDEND map(select($1))"' | group_by(.card)
    | map(if any(.step == "pushed" or (.step == "landed" and .done == "main")) then "landed" else cardend
        | if . == null then "open" elif .step == "closed" and (.reason | IN($shut, $own, $eng)) then "blocked" elif .step == "closed" and ((.reason // "") | startswith($swap)) then "swapped" elif .step == "closed" and .reason == $mv then "moved" else .step end end)
    | if length == 0 then "none" elif index("open") then "open" elif index("landed") or index("closed") then "landed" elif index("swapped") then "swapped" elif index("moved") then "moved" else "blocked" end'
}
# The refusal line for a card closed as replaced by a push block (SWAPPED: redswapped(), lib/redfix.sh): checks the
# replacement card named by its main-red entry (live or archived via cardall()) so it does not report main stays red
# once that card has already landed or closed, or when the entry is no longer in MAINRED.
retryswapped() { # <what> <card lines>
  local s rc lines state
  s=$(jq -rs 'map(select(.step == "picked") | .mainRed | strings) | first // ""' <<<"$2" 2>/dev/null)
  rc=$(jq -r --arg s "$s" '([.reds[]? | select($s != "" and .sha == $s)] | first) | if . == null then "missing" else (.card // "") end' "$MAINRED" 2>/dev/null) || rc=missing
  if [ "$rc" = missing ]; then
    echo "conveyor: $1 closed as replaced: a push block gave its main-red entry a new fix card; nothing changed" >&2; return 1
  elif [ -z "$rc" ]; then
    echo "conveyor: $1 closed as replaced: a push block gave its main-red entry a new fix card, and main stays red until that card lands; nothing changed" >&2; return 1
  fi
  lines=$(cardall "$rc" 2>/dev/null) || { echo "conveyor: $1 closed as replaced: a push block gave its main-red entry a new fix card ($rc); nothing changed" >&2; return 1; }
  state=$(retryends '.card == $c' --arg c "$rc" <<<"$lines" 2>/dev/null) || state=''
  if [ "$state" = landed ]; then
    if jq -se 'any(.step == "landed" or .step == "pushed")' <<<"$lines" >/dev/null 2>&1; then
      echo "conveyor: $1 closed as replaced: a push block gave its main-red entry a new fix card ($rc), which has already landed; nothing changed" >&2
    else
      echo "conveyor: $1 closed as replaced: a push block gave its main-red entry a new fix card ($rc), which closed as already done; nothing changed" >&2
    fi
  elif [ -n "$state" ]; then
    echo "conveyor: $1 closed as replaced: a push block gave its main-red entry a new fix card ($rc), and main stays red until that card lands; nothing changed" >&2
  else
    echo "conveyor: $1 closed as replaced: a push block gave its main-red entry a new fix card ($rc); nothing changed" >&2
  fi
  return 1
}
retry() { # <issue, or the card id of a card with no GitHub issue> [fresh: the next card builds from nothing]
  local n=$1 ends l what k='.issue == $n' a p f c d='' g='' BACKID='' BACKKEPT='' # BACKID, BACKKEPT: the record entry and the kept folder branchback() made; d: the folder fresh drops kept work to; g: the card was given back already
  check || return 1
  # No issue is #0: every main-red fix card is of issue 0, so a retry of it would give back each of them. Said: how to
  # name one, and the blocked ones by card id beside the name they are shown by.
  if [[ $1 =~ ^0+$ ]]; then
    l=$(stdb ask issue cards 0) || return 1
    l=$(jq -rs 'map(select(.step != "push")) | [group_by(.card)[] | (map(select(.step == "picked")) | first) as $p
      | select((($p.mainRed | type) == "string" or ($p.testFile | type) == "string" or ($p.noIssue | type) == "string" or ($p.branch | type) == "string") and last.step == "blocked")
      | "\(.[0].card) (\(if ($p.mainRed | type) == "string" then "Main is red (\($p.mainRed[0:12]))" elif ($p.testFile | type) == "string" then "Tests page: \($p.testFile)" elif ($p.noIssue | type) == "string" then $p.noIssue else "Branch: \($p.branch)" end))"]
      | if . == [] then "none is blocked now" else "blocked now: " + join(", ") end' <<<"$l") || return 1
    echo "conveyor: no issue is #0. A main-red fix card, shown as \"Main is red (<commit>)\", a Tests page card, shown as \"Tests page: <file>\", a land-branch card of a branch that names no issue, shown as \"Branch: <branch>\", or another card with no GitHub issue (a Foreman order, a review follow-up, a release fix card, a split part) has no issue: retry it by its card id, \`conveyor.sh retry <card id>\` ($l); nothing changed" >&2
    return 1
  fi
  if [[ $1 =~ ^[0-9]+$ ]]; then
    what="issue #$1"; a=(--argjson n "$1"); l=$(stdb ask issue cards "$1" && endedrecs | jq -c "${a[@]}" "select($k)") || return 1
  else
    what="card $1"; k='.card == $n'; a=(--arg n "$1"); l=$(stdb ask card "$1" && endedrecs | jq -c "${a[@]}" "select($k)") || return 1
    [ -z "$l" ] || jq -se 'any(.step == "picked" and (.mainRed or .testFile or .noIssue or (.issue == 0 and (.branch | type) == "string")))' <<<"$l" >/dev/null \
      || { echo "conveyor: card $1 is no main-red fix card, no land-branch card and no card with no GitHub issue: retry takes a card's issue number; nothing changed" >&2; return 1; }
    c=$(partsib "$l") && [ -n "$c" ] && { retry "$c" "${@:2}"; return; } # a part blocked on a sibling shut without landing: the sibling is retried, which gives the part back (lib/partwait.sh)
  fi
  ends=$(retryends "$k" "${a[@]}" <<<"$l") || return 1
  case $ends in
    none) if [ "$k" != '.issue == $n' ] && [ -n "${TACARDS:-}" ] && p=$(jq -ce --arg c "$1" 'first(.cards[]? | select((.card | type) == "string" and (.id == $c or .card == $c)))' "$TACARDS" 2>/dev/null); then
        f=$(jq -r .card <<<"$p"); [ "$f" = "$1" ] || { retry "$f" "${@:2}"; return; }; l=$(stdb ask lines retried | jq -Rc --arg n "$1" 'fromjson? | objects | select(.card == $n)') || return 1; g=1
        [ -n "${2:-}" ] || { echo "conveyor: $what was given back already: its old lines are in $RETRIED, and the loop picks it again in its turn unless it is held; to stop it, hold it with \`conveyor.sh control hold $1\` or shut it with \`conveyor.sh shut $1\`; $(freshsay "$1" "$l"); nothing changed" >&2; return 1; }; if jq -e '.held == true' <<<"$p" >/dev/null; then local HELDSTAYS=1; fi
      else [ "$k" = '.issue == $n' ] || { partrestore "$1"; f=$?; [ "$f" != 0 ] || { [ -n "${2:-}" ] || { echo "conveyor: $what can be picked again; its old lines are in $RETRIED"; partback "$1"; return 0; }; retry "$1" "${@:2}"; return; }; [ "$f" = 2 ] || echo "conveyor: $what has no card; nothing to retry" >&2; return 1; } # a split part whose entry a shut took off gets it back from its split line (partrestore(), lib/partwait.sh)
        # The state folder read is named, and any other folder (strays) that holds a card of the issue: two commands that disagree on a card have read two folders. An issue the control record holds is said to be held there, never to have no card (#2699: retry and the status each sent the owner to the other).
        p=$(strays | while IFS= read -r f; do jq -Rne --argjson n "$n" 'any(inputs | fromjson? | objects; .issue == $n)' "$f/cards.jsonl" >/dev/null 2>&1 && printf ' %s' "$f"; done)
        if [ -z "${OWNHOLD:-}" ] && ctl 2>/dev/null | jq -e --argjson n "$n" '.held | arrays | index($n) != null' >/dev/null 2>&1; then echo "conveyor: $what is held in the control record $CONTROL, with no card of it in the state folder $ST to give back.${p:+ A card of it is in another state folder, which an older engine wrote to and this belt does not read:$p (doctor names it).} Release it with \`conveyor.sh control release $n\`, which starts a new card; nothing changed" >&2; else echo "conveyor: $what has no card in the state folder $ST; nothing to retry.${p:+ A card of it is in another state folder, which an older engine wrote to and this belt does not read:$p (doctor names it).} If the issue is held, release it with \`conveyor.sh control release $n\`, which starts a new card" >&2; fi; return 1; fi ;;
    # A card whose process is gone or stopped was ended before the lock (unstick(), lib/stuck.sh; one that ended at its pick: pickgone(), commands/retry.sh): one still open runs. One health lists as stuck, its own process alive (STUCKALIVE, commands/retry.sh: "<card> TAB <pid>"), is named, with the shut of that card. One in a step shut leaves open (SHUTLEAVES, commands/retry.sh: "<card> TAB <step>") is named with no shut.
    open) local lv oc='($s | split("\n") | map(split("\t") | select(length == 2) | {key: .[0], value: .[1]}) | from_entries) as $a | [group_by(.card)[] | select(all(.step | IN("landed", "closed", "blocked", "pushed") | not)) | .[0].card | select($a[.]) | "\(.) \($a[.])"] | first // empty'; c=$(jq -rs --arg s "${STUCKALIVE:-}" "$oc" <<<"$l" 2>/dev/null) || c=''; lv=$(jq -rs --arg s "${SHUTLEAVES:-}" "$oc" <<<"$l" 2>/dev/null) || lv=''; { cardprocs <<<"$l"; if [ -n "$c" ]; then echo "conveyor: $what has a card that health lists as stuck, card ${c% *}, its own process ${c#* } alive; nothing changed. To end it, run \`conveyor.sh shut ${c% *}\`, then retry"; elif [ -n "$lv" ]; then echo "conveyor: $what has a card that is still open, card ${lv% *}, its process running in its ${lv#* } step, which shut leaves to finish; nothing changed: retry once it has ended"; else echo "conveyor: $what has a card that is still open, its process running; nothing changed. To stop it, run \`conveyor.sh shut $1\` first, then retry"; fi; } >&2; return 1 ;; # cardprocs(): its pid and the processes under it; the reason last, the line the Board shows
    landed) echo "conveyor: $what has a card that landed, or that closed it as already fixed; nothing changed" >&2; return 1 ;;
    moved) echo "conveyor: $what was dropped as moved out of its issue (\`conveyor.sh shut <card id> --moved\`): it did not land, and its work is now another card's; nothing changed" >&2; return 1 ;;
    swapped) retryswapped "$what" "$l"; return ;; # redswapped(), lib/redfix.sh
  esac; [ "$k" != '.issue == $n' ] || splitrefuse "{\"held\": [$n]}" "$n" || return # a split's umbrella: splitrefuse()
  # A blocked card's process can still be ending (stopped by TERM, say): it writes a second blocked line and keeps its
  # change as a patch from its worktree. Its lines moved out and its worktree taken before that, its change was lost
  # (#585). The card's process is the pid (with its start time) of its last worktree line (cardsending(), lib/partwait.sh).
  ends=$(cardsending <<<"$l" | while IFS=$'\t' read -r _ p; do printf ' %s' "$p"; done) || return 1
  [ -z "$ends" ] || { echo "conveyor: $what has a blocked card whose process is still ending (pid$ends); nothing changed: retry once it has ended" >&2; return 1; }
  [ -z "${2:-}" ] || d=$ST/kept-dropped/$(date -u +%Y%m%dT%H%M%SZ)-$n
  # A shut self-heals batch card or docs sweep card takes its entries back, or is refused if another card has one (healstake()).
  if [ "$k" = '.issue == $n' ]; then healstake "" "$1"; else healstake "$1" 0 && branchback "$1" "$l" "$d" "$g"; fi || return 1
  # fresh (`retry <issue | card id> --fresh`): the kept work (kept folder, review beside the worktree) of every blocked card of
  # the issue, or of the card and those given back before it (testcardwas(), read by resumeplan()), moves to a dated folder
  # under the state folder, not deleted. Done after branchback()'s refusals, before the lines move out (a failed move leaves
  # it blocked). A card with a branch had its own kept folder moved by branchback(), which put the branch's patch in its place.
  if [ -n "${2:-}" ]; then
    ends=$({ printf '%s\n' "$l"; stdb ask lines retried; } | jq -r --arg n "$n" --arg was "$([ "$k" = '.issue == $n' ] || resumewas "$n")" \
      'select(.step == "blocked" and ((.issue | tostring) == $n or .card == $n or (.card | IN($was | split("\n")[])))) | .card' | sort -u) || { [ -z "$BACKID" ] || branchdrop "$BACKID"; return 1; }
    for c in $ends; do
      for f in "$ST/kept/$c" "$CARDS/$c.review"; do
        [ -e "$f" ] && [ "$f" != "$ST/$BACKKEPT" ] || continue
        mkdir -p "$d" && mv "$f" "$d/" || { [ -z "$BACKID" ] || branchdrop "$BACKID"; echo "conveyor: $f could not be moved to $d; $what is still blocked" >&2; return 1; }
      done
    done
  fi
  # The blocked line carries when the owner gave the card back (retriedAt): the wait ends there, not at the next pick. The blocked line of card SAIDCARD carries the owner's answers in SAIDFILE as ownerSaid (ownerdecided(), commands/retry.sh; saidbody(), lib/lane.sh). A card whose kept patch branchback() made from its branch (BACKKEPT) is marked branchPatch (branchmark(), lib/lane.sh). A field it adds goes in RETRYTAGS (lib/lane.sh) too.
  MOVETAG='(if $bk != "" and .step == "blocked" then (if (.kept // "") == "" then .kept = $bk else . end) | .branchPatch = true else . end) | if .step == "blocked" and .retriedAt == null then . + {retriedAt: $at} + (if $why == "" then {} else {retriedWhy: $why} end) + (if $by == "" then {} else {retriedBy: $by} end) + (if .card == $sc and ($sd[0] // []) != [] then {ownerSaid: $sd[0]} else {} end) else . end' \
    moveout "$k" "${a[@]}" --arg why "${RETRYWHY:-}" --arg by "${RETRYREC:-${RETRYBY:-}}" --arg bk "$BACKKEPT" --arg sc "${SAIDCARD:-}" --slurpfile sd "${SAIDFILE:-/dev/null}" || { [ -z "$BACKID" ] || branchdrop "$BACKID"; return 1; }
  echo "conveyor: $what $([ -n "${HELDSTAYS:-}" ] && echo 'is given back, and stays held' || echo 'can be picked again'); its old lines are in $RETRIED"; [ "$k" = '.issue == $n' ] || partback "$n" # the parts blocked waiting on this card wait on it again (lib/partwait.sh)
  [ -z "${2:-}" ] || { [ ! -d "$d" ] || freshattempt "$([ "$k" = '.issue == $n' ] && echo "$n" || attemptkey "$(jq -rs 'map(.issue | numbers) | first // 0' <<<"$l")" "$n")" "$d" "$ends" || :; echo "conveyor: its next card $([ -n "$BACKKEPT" ] && echo "starts from its branch's tip" || echo 'builds from nothing'); $([ -d "$d" ] && echo "its kept work is in $d" || echo "it had no kept work")"; return 0; } # freshattempt(): the line of the attempts record of the issue, or of the key its card's lines give (attemptkey(), lib/attempts.sh)
  [ "$k" = '.issue == $n' ] || return 0
  p=$(prior "$n"); ends=$(jq -r 'select(.kept != "") | "\(.kept)/\(.card).patch"' <<<"$p")
  [ -n "$ends" ] && [ -s "$ends" ] || return 0
  # A patch stopped for the owner's yes: what card() does with it, by the issue as its next card reads it (keptway()), and by the
  # check card() makes after it: with the rule "visible changes need the owner's yes" off, nothing waits for the yes,
  # but for a lint policy change (the body kept its policy hash: lintyes()) with the rule Lint check on; on, a yes with
  # a condition has the kept patch reviewed against it with no build. A card stopped for its lint policy change alone
  # (LINTYES) waits for no yes once the rule Lint check is off.
  # The issue is read as the next card reads it (cardissueof(), lib/card.sh): a released outside issue's body as the owner released it (relbody(), lib/pick.sh).
  if names 2>/dev/null && yeskept "$p" && l=$(gh_run --timeout 20 issue view "$n" --json number,title,body,labels,milestone 2>/dev/null) && l=$(relbody "$n" "$l" 2>/dev/null); then
    what=$(keptway "$l" "${ends%.patch}.body")
    if ! yesrule && { ! lintrule || ! jq -e '.policy | strings' "${ends%.patch}.body" >/dev/null 2>&1; }; then [ "$what" != wait ] && [ "$what" != land ] || what=off
    elif [ "$what" = wait ] && ! lintrule && [[ $(jq -r .reason <<<"$p") == "$LINTYES"* ]]; then what=lintoff
    elif [ "$what" = land ] && yesrule && conditional "$l"; then what=held
    fi
    case $what in
      held) echo "conveyor: its next card reviews the kept patch $ends against $OWNER's yes as the issue now gives it, with no build: the patch lands only after that review"; return 0 ;;
      off) echo "conveyor: its next card lands from the kept patch $ends, with no build and no review while it still applies to main: the rule \"visible changes need the owner's yes\" is off, and the issue is the one its review read"; return 0 ;;
      lintoff) echo "conveyor: its next card lands from the kept patch $ends, with no build and no review while it still applies to main: the rule Lint check is off, so its lint policy change waits for no yes, and the issue is the one its review read"; return 0 ;;
      land) echo "conveyor: its next card lands from the kept patch $ends, with no build and no review while it still applies to main: an approval line has come since its review, and the issue is the one that review read"; return 0 ;;
      wait) echo "conveyor: its next card stops again for $OWNER's yes on the kept patch $ends: the issue is the one its review read, with no approval line since"; return 0 ;;
      review) echo "conveyor: its next card starts from the kept patch $ends, with one session, then a review against the issue as it is now: the issue changed since that patch was reviewed"; return 0 ;;
      build) echo "conveyor: its next card is built from nothing: the issue's section of what customers or staff will see changed since the kept patch $ends was reviewed"; return 0 ;;
    esac
  fi
  # A patch kept on a landing conflict (with the body its review read, landconflict()): a port of it is built from
  # nothing once the issue's section of what customers or staff will see has changed (card.sh resumeplan()).
  if [[ $(jq -r .reason <<<"$p") == "rebase onto main conflicts: "* ]] && [ -s "${ends%.patch}.body" ] && names 2>/dev/null \
    && l=$(gh_run --timeout 20 issue view "$n" --json number,title,body,labels,milestone 2>/dev/null) && l=$(relbody "$n" "$l" 2>/dev/null) && [ "$(keptway "$l" "${ends%.patch}.body")" = build ]; then
    echo "conveyor: its next card starts from the kept patch $ends only if it now applies to main; if not, it is built from nothing: the issue's section of what customers or staff will see changed since that patch was reviewed"; return 0
  fi
  echo "conveyor: its next card starts from the kept patch $ends: applied if it still applies to main; if not, merged onto main three ways (a card that would land with no review gets one review of the merged change, and no session), and brought onto main by a session when that merge fails or leaves a conflict"
}
# Under the lock, at a turn of the loop that found a blocked card's issue closed: a blocked card whose issue is closed
# (among the issue numbers given), for whatever reason, is done waiting on the owner. It ends with a closed line whose
# reason is SHUT, as a card that found its issue already fixed ends closed, so it leaves the blocked and waiting lists
# and pick does not take the issue again from an open list asked before it closed. Its kept work stays where it is:
# Once the issue is opened again, a turn of the loop gives it back as `retry` does (reopened()), the new card starting from that work.
# A main-red fix card (issue 0, mainred.sh redpick()), which has no issue to close, is shut by its card id: its main commit then
# starts no card again, and `retry <card id>` gives it back. So is a card of no issue (a Tests page card, a Foreman order, a review follow-up, a release fix card or a split part: testpick(),
# lib/testaction.sh): its action then starts no card again until `retry <card id>`. So is a land-branch card of issue 0 (landbranch(), a
# branch that names no issue), whose change landed some other way: its kept work stays where block() put it, and its
# branch is left alone.
# A card the owner stopped with `shut` (shutopen(), lib/stuck.sh), named in <own> (a json array of card ids), ends with a
# closed line whose reason is OWNSHUT: its issue is still open, so no turn of the loop gives it back; `retry` does.
# It is known by the list, not by its blocked line: the loop can block the card first, with its own reason, once
# shutopen() kills it, and block() can add to a reason (a comment GitHub refused). A blocked line whose reason starts
# with OWNSHUT (a shut that ended the card but did not close it) counts as the owner's too. Such a card is shut by its
# card id whatever its issue.
SHUT='the issue was closed by hand while the card was blocked'
OWNSHUT='shut by the owner'
shut() { # <closed issue numbers, a json array, or a card id: of a card of an issue, or of a main-red fix card, a Tests page card or a land-branch card of issue 0> [own] [engine]
  local closed=$1 own=${2:-[]} c n b o l who='by the owner' ownr=$OWNSHUT t='.[0].issue | IN($closed[])' found=''; [ "${3:-}" != engine ] || { who='by the engine'; ownr=$ENGSHUT; }
  check || return 1
  [[ $1 == '['* ]] || { closed=$(jq -cn --arg c "$1" '$c'); t='.[0].card == $closed and (.[0].issue != 0 or any(.[]; .step == "picked" and (.mainRed or .testFile or .noIssue or .branch)))'; }
  while read -r c n b o; do
    l=$(line "$c" "$n" closed ok "$(jq -cn --arg r "$([ "$o" = own ] && echo "$ownr" || echo "$SHUT")" '{reason: $r}')") && append "$l" || return 1
    found=1
    # A self-heals batch card or docs sweep card shut before it lands gives its entries back to their list (healsfree(), lib/followups.sh).
    healsfree "$c" "$n" || echo "conveyor: card $c was shut, but the list entries it holds could not be given back to their list" >&2
    # A land-branch card of issue 0 is no main-red fix card: `retry <card id>` refuses it, so no retry is named.
    if [ "$b" = branch ]; then echo "conveyor: card $c was shut $([ "$o" = own ] && echo "$who" || echo "while it was blocked"); the card is closed, its kept work where it was, and its branch left as it is"
    elif [ "$o" = own ]; then echo "conveyor: card $c was shut $who; the card is closed, its kept work where it was, and \`retry $([ "$n" = 0 ] && echo "$c" || echo "$n")\` takes it again"
    elif [ "$n" = 0 ]; then echo "conveyor: card $c was shut while it was blocked; the card is closed, and \`retry $c\` takes it again"
    else echo "conveyor: issue #$n was closed while card $c was blocked; the card is closed, its kept work where it was, and the issue is picked again once it is open"; fi
  done < <(jq -rs --argjson closed "$closed" --argjson own "$own" --arg ownshut "$OWNSHUT" 'map(select(.step != "push")) | group_by(.card)[]
    | select((map(select(.step | IN("landed", "closed", "blocked", "pushed"))) | . as $e
        | [range(length) as $i | $e[$i] | select(.step != "pushed" and (.step != "blocked" or ($e[$i + 1:] | all(.step == "blocked"))))] | last | .step) == "blocked"
      and ('"$t"'))
    | "\(.[0].card) \(.[0].issue) \(if .[0].issue == 0 and any(.[]; .step == "picked" and .branch) then "branch" else "-" end) \(if (.[0].card | IN($own[])) or (map(select(.step == "blocked")) | last | .reason // "" | startswith($ownshut)) then "own" else "-" end)"' < <(stdb ask lines cards))
  [[ $1 == '['* ]] || [ -n "$found" ] || { echo "conveyor: card $1 is no open or blocked card (one of issue 0 must be a main-red fix card, a Tests page card or a land-branch card): it has no card lines, or it landed, closed or was shut already; nothing changed" >&2; return 1; }
}
# At a turn of the loop, outside the lock: an issue of the open list given whose newest card was shut (above) is given
# back with `retry` (under the lock) once GitHub says the issue itself is open: a stale open list alone gives nothing
# back. Its lines move to the retried file and its next card starts from the kept work. An issue with a card that
# landed, was pushed or closed it as already fixed is not asked: its work is on main, and retry refuses it. retry
# also leaves a card whose process is still ending; a later turn gives it back once that process has ended.
reopened() { # <open issues, a json list>
  local n t
  while read -r n; do
    t=$(gh_run --timeout 20 issue view "$n" --json closed 2>/dev/null | jq -r '.closed' 2>/dev/null) || t=''
    [ "$t" != false ] || { locked retry "$n"; stdbkeeps; } || true
  # The open list goes in by file, not as an argument: one argument over 128 KiB (a few long bodies) fails to start jq on Linux.
  done < <(jq -rs --arg shut "$SHUT" --slurpfile open <(printf '%s' "$1") '$open[0] as $open | map(select(.step != "push")) | group_by(.issue)[]
    | select((.[0].issue | IN($open[].number)) and all(.step != "landed" and .step != "pushed" and (.step != "closed" or .reason == $shut)))
    | group_by(.card) | max_by(.[0].time) | select(any(.step == "closed" and .reason == $shut)) | .[0].issue' < <(endedrecs; echo; turncards history) 2>/dev/null)
}
# At a turn of the loop, outside the lock: an issue of the open list given whose newest card stopped for the owner's
# yes (to a visible change, YES, or to a lint policy change, LINTYES) is given back with `retry` (under the lock) once its body, as the list has it (relbody(), lib/pick.sh: a released outside issue's counts only the owner's lines), holds more approval lines than
# the body that card's review read (the .body file it kept: keptway()): a line added after the stop. The next card then takes up the kept patch as `retry` would have it. A card that kept no body is left for `retry`. A card an engine before #349 stopped for a budget of its own for its test file (OLDOWN: that stop is gone) is given back with no approval line, its patch kept or not, whenever it was blocked: a project upgrades after #349 lands. Once only: an issue that approved() gave back so before (a retried blocked line with OLDOWNWHY as its retriedWhy) already waits for the yes, given back as above once its body holds a new approval line, as this engine writes no such stop and a visible change worded as one must not be built again at each turn. An old block that an older engine's retry moved to the retried file (the stop an approval with a condition followed) has no such mark and does not count. OLDOWN: a reason such an engine wrote: `<the yes form, or "the build changed nothing and proposes ">a budget of its own for the test file <file>: <CPU s> CPU s: `, `<owner>'s yes to a budget of its own for <file>, <CPU s> CPU s, gives a condition, ` or `the owner's yes to a budget of its own for <file> could not be saved in the pack: `.
OLDOWN='def oldown($yes): . as $r | any(($yes, "the build changed nothing and proposes ") + "a budget of its own for the test file "; . as $p | $r | startswith($p) and (.[($p | length):] | test("^\\S+: [0-9.]+ CPU s: "))) or test("^.+'"'"'s yes to a budget of its own for \\S+, [0-9.]+ CPU s, gives a condition, ") or test("^the owner'"'"'s yes to a budget of its own for \\S+ could not be saved in the pack: "); '
OLDOWNWHY='retried: a budget of its own for a test file no longer needs the owner'"'"'s yes'
approved() { # <open issues, a json list>
  local n c k o r w i; [ -n "${YES:-}" ] || return 0
  while read -r n c k o; do
    w=''; if [ "$o" = old ]; then r=$(stdb ask issue retried "$n" 2>/dev/null) && ! jq -se --arg why "$OLDOWNWHY" 'any(.[]; .step == "blocked" and .retriedWhy == $why)' <<<"$r" >/dev/null 2>&1 && w=$OLDOWNWHY; fi
    [ -n "$w" ] || { [ "$k" != - ] && i=$(jq -ce --argjson n "$n" 'map(select(.number == $n)) | first' <<<"$1") && i=$(relbody "$n" "$i") && jq -en --slurpfile now <(printf '%s' "$i") --slurpfile was "$ST/$k/$c.body" "$SEE"' ($was[0] | type) == "object" and ($now[0] | approvals) > ($was[0] | approvals)' >/dev/null 2>&1; } || continue
    { RETRYWHY=$w locked retry "$n"; stdbkeeps; } || true
  done < <(jq -rs --arg yes "$YES" --arg lintyes "$LINTYES" --slurpfile open <(printf '%s' "$1") "$OLDOWN"'$open[0] as $open | map(select(.step != "push")) | group_by(.issue)[]
    | select((.[0].issue | IN($open[].number)) and all(.step != "landed" and .step != "pushed" and .step != "closed"))
    | group_by(.card) | max_by(.[0].time) | map(select(.step == "blocked")) | last | select(. != null) | (.reason // "") as $r
    | ($r | oldown($yes)) as $o | select($o or (($r | startswith($yes) or startswith($lintyes)) and (.kept // "") != ""))
    | "\(.issue) \(.card) \(if (.kept // "") == "" then "-" else .kept end) \(if $o then "old" else "-" end)"' < <(turncards history) 2>/dev/null)
}
# At a turn of the loop, outside the lock: an issue of the open list given whose newest card was blocked by a session
# or review that never began its work (nostart(): its spent names the seat, CLI, model and account it ran on), or by a
# session the model API refused at each of its tries (apitries(), lib/session.sh: its spent names them too), is given
# back with `retry` (under the lock) once a check session starts (startcheck()) on its seat's CLI and model as set now
# (startnow(): a model changed since is the one checked; the issue's own seat when it has one), a login made since, say. Once
# only (startonce()). So is each such card of issue 0 by its card id, as signinback() gives it: startonce() lets only a
# main-red fix card and a card with no GitHub issue (a Self-heals batch, a review follow-up) through, never a Tests
# page card (bug: one was never read here, so a main-red fix the API refused at each try stayed
# blocked once the API answered again). The checks start API_PAUSE after the block at the soonest, and at most once every API_PAUSE
# ($ST/startcheck holds when the last ones ran), one for each CLI, model and account.
startagain() { # <open issues, a json list>
  local n s last ok
  declare -A tried=()
  last=$(cat "$ST/startcheck" 2>/dev/null); [[ $last =~ ^[0-9]+$ ]] || last=0
  # A whole number of seconds is compared in the shell: no jq at each turn of the loop (#1542).
  if [[ $API_PAUSE =~ ^[0-9]+$ ]]; then [ $((last + API_PAUSE)) -le "$EPOCHSECONDS" ] || return 0
  else jq -en --argjson l "$last" --argjson p "$API_PAUSE" '$l + $p <= now' >/dev/null 2>&1 || return 0; fi
  while IFS=$'\t' read -r n s; do
    startonce "$n" && s=$(startnow "$s" "$n") || continue
    [ -n "${tried[$s]+1}" ] || { echo "$EPOCHSECONDS" > "$ST/startcheck"; if startcheck "$s"; then tried[$s]=1; else tried[$s]=''; fi; }
    ok=${tried[$s]}; [ -n "$ok" ] || continue
    echo "conveyor: a check session on $(jq -r '"\(.cli) \(.model)"' <<<"$s") started: $([[ $n =~ ^[0-9]+$ ]] && echo "issue #$n" || echo "card $n"), whose card stopped before any work or when the model API refused each try, is put back"
    { locked retry "$n"; stdbkeeps; } || true
  done < <(jq -rs --slurpfile open <(printf '%s' "$1") --argjson p "$API_PAUSE" '$open[0] as $open | def open: all(.step != "landed" and .step != "pushed" and .step != "closed");
    map(select(.step != "push")) | group_by(.issue)[]
    | if .[0].issue == 0 then group_by(.card)[] | select(open) else select((.[0].issue | IN($open[].number)) and open) | group_by(.card) | max_by(.[0].time) end
    | map(select(.step == "blocked")) | last | select(. != null)
    | select((.spent.start | type) == "object" and (try (.time | fromdate) catch now) + $p <= now) | "\(if .issue == 0 then .card else .issue end)\t\(.spent.start | tojson)"' < <(turncards history) 2>/dev/null)
}
# Under the lock, at `control resume` (the Board's Resume too), as a sign-in failure paused the loop (signinpause()):
# each issue whose newest card was blocked by a session whose sign-in failed (nostart(): its spent's start has signin) is given back with
# `retry`, once (startonce()); so is each such card of issue 0 (main-red: retry takes no issue 0), by its card id. What retry says goes to stderr: control prints the record alone.
signinback() {
  local n
  while read -r n; do ! startonce "$n" || retry "$n" >&2 || true; done < <(stdb ask lines cards | jq -rs 'def open: all(.step | IN("landed", "pushed", "closed") | not); def signin: map(select(.step == "blocked")) | last | .spent.start.signin? == true;
    map(select(.step != "push")) | group_by(.issue)[] | if .[0].issue == 0 then group_by(.card)[] | select(open and signin) | .[0].card
      else select(open) | group_by(.card) | max_by(.[0].time) | select(signin) | .[0].issue end' 2>/dev/null)
}
# Under the lock, on the owner's `control release` (the Board's Queue too): each released issue whose cards in the
# records (and archived ended list, ignoring push lines) all ended shut (step "closed" with reason SHUT, OWNSHUT or
# ENGSHUT, and no landed, pushed, open, blocked or already-fixed card) is given back with `retry`, so the next pick
# starts a new card instead of skipping it. What retry prints goes to stderr: control prints its saved line alone.
shutback() { # <issue>...
  local n l
  for n; do
    l=$(endedrecs | jq -c --argjson n "$n" 'select(.issue == $n)' && stdb ask issue cards "$n") \
      || { echo "conveyor: cannot read the card records of issue #$n to check for a shut card" >&2; continue; }
    [ -n "$l" ] || continue
    jq -se --argjson n "$n" --arg shut "$SHUT" --arg own "$OWNSHUT" --arg eng "$ENGSHUT" "$CARDEND"'
      map(select(.issue == $n and .step != "push")) | group_by(.card)
      | length > 0 and all((any(.step == "landed" or .step == "pushed") | not)
          and (cardend | . != null and .step == "closed" and (.reason | IN($shut, $own, $eng))))' <<<"$l" >/dev/null \
      || continue
    retry "$n" >&2 || true
  done
}
# Under the lock: the lines the jq test picks (asked of each record, with the jq arguments given) move from the card
# records, and from the ended list (ENDED, lib/records.sh: an archived card's), to the retried file; MOVETAG, when set, is a jq filter each moved line goes through ($at: now).
moveout() { # <jq test> <jq arguments>...
  local t=$1 e=/dev/null w; shift; [ ! -e "$ENDED" ] || e=$ENDED
  # The records as the state database (state.py) holds them, read once; both files are written through it.
  stdb ask -o "$STATE.all" lines cards \
    && { if [ -n "${MOVETAG:-}" ]; then jq -c "$@" --arg at "$(date -u +%FT%TZ)" "select($t) | $MOVETAG" "$STATE.all" "$e"; else jq -Rr "$@" "select(fromjson | $t)" "$STATE.all" "$e"; fi; } > "$STATE.moved" \
    && jq -Rr "$@" "select(fromjson | $t | not)" "$STATE.all" > "$STATE.rest" && { [ "$e" = /dev/null ] || jq -Rr "$@" "select(fromjson | $t | not)" "$e" > "$ENDED.rest"; } \
    || { rm -f "$STATE.all" "$STATE.moved" "$STATE.rest" "$ENDED.rest"; echo "conveyor: cannot read the card records; nothing changed" >&2; return 1; }
  rm -f "$STATE.all"
  # The files change under the one lock a snapshot's copy takes (snapcopy), so it never holds a moved line twice. The moved lines are on disk (append ... sync) before the records lose them: one can be a synced line (a split's plan, a grown filing's record), which a power cut that kept the rewrite and lost the append would leave in neither file. An append that fails (1, or 3: a sync that fails) leaves the records unchanged, and the retried file goes back to what it held before it ($STATE.was): a moved line left there marks the blocked card as given back (review-retry), and a later retry would move its history again, counted twice (spent()). That rewrite is synced too (rewrite ... sync): a moved line can reach the disk despite the failed sync, and a power cut that lost an unsynced rollback would keep it. Exit 4: that rewrite or its sync failed too.
  ( flock 5 || exit 1; stdb ask -o "$STATE.was" lines retried || exit 1; stdb append retried sync < "$STATE.moved" || { w=$?; stdb rewrite retried sync < "$STATE.was" || exit 4; [ "$w" = 3 ] && exit 3; exit 1; }; stdb rewrite cards < "$STATE.rest" || exit 2; [ "$e" = /dev/null ] || { mv -f -- "$ENDED.rest" "$ENDED" && { stdb pickindex ended rewrite || echo "conveyor: retry could not update the ended pick index in state.db" >&2; }; } || exit 2 ) 5>>"$STATE.checked.lock"
  w=$?; rm -f "$STATE.was"; [ "$w" != 3 ] || set -- "the moved lines could not be synced to disk and were taken out of $RETRIED again"; [ "$w" != 1 ] || set -- "cannot write $RETRIED"; [ "$w" != 4 ] || set -- "the moved lines could not be written to $RETRIED whole and synced, nor taken out of it again: take them out of $RETRIED by hand"; case $w in 0) ;; 1|3|4) rm -f "$STATE.moved" "$STATE.rest" "$ENDED.rest"; echo "conveyor: $1; the card records are unchanged" >&2; return 1 ;; *) false ;; esac || { echo "conveyor: the card records or the ended list were not rewritten whole; what they held is in $STATE.rest and $ENDED.rest, and the moved lines are in $RETRIED" >&2; return 1; }
  rm -f "$STATE.moved" "$STATE.rest"
}

# A hand landing supersedes earlier repair attempts. Resume only work from that branch onward.
resumewas() { # <card>
  [ ! -e "$TACARDS" ] || testcardwas "$1" || return 1
  [ ! -e "$MAINRED" ] || jq -r --arg c "$1" '.reds[] | select(.card == $c and .branchCard != null)
    | .branchCard as $b | .was | index($b) as $i | select($i != null) | .[$i:][]' "$MAINRED"
}
# The kept work of the issue's blocked cards that `retry` gave back, as {card, kept, reason, by, review}: the last card
# that holds a kept patch (card is "" when none does), who gave it back (its retriedBy; "" when a later card was given back since), and the last kept review, which may be a later card's.
# Nothing when there is neither. Not simply the last blocked card: a retry that blocks before it takes up the kept
# work (its worktree could not be made, its dependencies not linked) keeps nothing, and the work is still there.
# A review that block() could not move into the kept folder is still beside the card's worktree, whether or not the
# line names a folder: it is read there, before the kept folder, since it is there only when the move failed.
# Of issue 0 (no issue), only the cards named count. With none named, there is nothing.
prior() { # <issue> [cards of issue 0, one a line]
  local l k c patch='' rev='' last=''
  [ "$1" != 0 ] || [ -n "${2:-}" ] || return 0
  while IFS= read -r l; do
    k=$(jq -r .kept <<<"$l"); c=$(jq -r .card <<<"$l"); last=$c
    [ -z "$k" ] || [ ! -f "$k/$c.patch" ] || [ ! -s "$k/$c.patch" ] || patch=$l
    if [ -f "$CARDS/$c.review" ] && [ -s "$CARDS/$c.review" ]; then rev=$CARDS/$c.review
    elif [ -n "$k" ] && [ -f "$k/$c.review" ] && [ -s "$k/$c.review" ]; then rev=$k/$c.review; fi
  done < <(jq -c --argjson n "$1" --arg st "$ST" --arg cs "${2:-}" '($cs | split("\n") | map(select(. != ""))) as $cs | select(.issue == $n and .step == "blocked" and ($n != 0 or (.card | IN($cs[]))))
    | {card, kept: (.kept // "" | if . == "" then . else $st + "/" + . end), reason, by: (.retriedBy // "")}' < <(stdb ask issue retried "$1" 2>/dev/null) 2>/dev/null)
  [ -n "$patch$rev" ] || return 0
  jq -cn --argjson p "${patch:-null}" --arg r "$rev" --arg l "$last" '{card: ($p.card // ""), kept: ($p.kept // ""), reason: ($p.reason // ""), by: (if $p.card == $l then $p.by // "" else "" end), review: $r}'
}
# Whether the kept patch of prior() ($1) is one card() would land with no build and no review: its card stopped for
# the owner's yes (YES or LINTYES) after a review of that patch (the kept review is that card's own) that gave a
# verdict and said whether the change is visible.
yeskept() { # <prior json>
  local from was rev
  from=$(jq -r .card <<<"$1"); was=$(jq -r .reason <<<"$1"); rev=$(jq -r .review <<<"$1")
  [ -n "$from" ] && [[ $was == "$YES"* || $was == "$LINTYES"* ]] && { [ "$rev" = "$(jq -r .kept <<<"$1")/$from.review" ] || [ "$rev" = "$CARDS/$from.review" ]; } \
    && [ -s "$rev" ] && [ "$(verdict "$rev")" != none ] && [ -n "$(visible "$rev" any)" ]
}
# Whether the kept patch of prior() ($1) is one card() takes up at its tests, with no build and no review: its card blocked
# in its Test step (tests failed again after their fix rounds or the same way as before an earlier one, attempts.sh testrepeatwhy(), or no result 3 times in a row) after its own review's verdict. Not one that blocked in its tests before its first review (its last test line marked before "review", cardland.sh pretest()): the review it kept is one it carried, another patch's.
testkept() { # <prior json> <issue>
  local from was rev
  from=$(jq -r .card <<<"$1"); was=$(jq -r .reason <<<"$1"); rev=$(jq -r .review <<<"$1")
  [ -n "$from" ] && { [[ $was == "the changed tests failed again after their "* ]] || [[ $was == "the changed tests failed again $(testrepeatwhy)"* ]] || [[ $was == "the changed tests gave no result 3 times in a row"* ]]; } \
    && { [ "$rev" = "$(jq -r .kept <<<"$1")/$from.review" ] || [ "$rev" = "$CARDS/$from.review" ]; } && [ -s "$rev" ] && [ "$(verdict "$rev")" != none ] && stdb ask issue retried "$2" 2>/dev/null | jq -se --arg c "$from" '[.[] | select(.card == $c and .step == "test")] | last | .before != "review"' > /dev/null
}
# How the next card takes up such a kept patch, from the issue as it is now ($1, its json) and the issue as the
# review of that patch read it (the .body file its card kept when it stopped for the yes, on a landing conflict or in its Test step, $2). Approval lines aside:
# land: the body is the one the review read and an approval line has come since; wait: no approval line has come, and
# a card stopped for the yes stops again, a card blocked in its Test step starts at its tests (no build and no review); review: the body changed, or cannot be compared, with the
# same section of what customers or staff will see, so the patch is built on and reviewed against the issue as it
# is now; build: that section changed, so the issue asks for another change and the card is built from nothing.
keptway() { # <issue json> <kept body file>
  local was
  was=$(jq -ce 'objects' "$2" 2>/dev/null) || { echo review; return 0; }
  jq -rn --argjson now "$1" --argjson was "$was" "$SEE"'
    def asks: [.body // "" | splits("\r?\n") | select(startswith("Visible change approved:") | not) | sub("\\s+\\z"; "") | select(. != "")];
    if ($now | section) != ($was | section) then "build" elif ($now | asks) != ($was | asks) then "review"
    elif ($now | approvals) > ($was | approvals) then "land" else "wait" end'
}
# What the brief of a retried issue's card carries: the latest entries of the issue's attempts record (attempts(), lib/attempts.sh; kept by `retry --fresh` too), the findings of the review now beside the worktree (the
# blocked card's last one, put there by card()) and the finding of every follow-up withdrawn for the issue.
# Every finding is carried, none cut: when they are too many for a brief (a prompt must not grow without bound), the
# brief holds the first of them, whole lines, and names the file beside the worktree that holds them all.
# The withdrawn follow-ups are read from two places, each once (by issue number): the .withdrawn files of the issue's
# blocked cards, and GitHub, for an issue that `retry` gave back: withdrawn() below. The files alone miss a follow-up
# withdrawn before they were written (withdrawn and closed as "completed") or on another machine.
# When GitHub does not answer, the brief says the list may be short and where to look. Of a card with no GitHub issue (issue 0), only its attempts record, read by <card> (attemptkey()).
carried() { # <issue> <worktree> [<card>]
  local f w k g='' miss='' all head max=60000 old at # at: the latest entries of the issue's attempts record (lib/attempts.sh), first, apart from the findings: it has a limit of its own, so it is never cut with them nor put in their file
  at=$(attempts "$(attemptkey "$1" "${3:-}")"); [ -z "$at" ] || printf '%s\n\n' "$at"; [ "$1" != 0 ] || return 0; f=$(grep -Ev "$NOTFINDING" "$2.review" 2>/dev/null)
  old=$(stdb ask issue retried "$1" 2>/dev/null)
  w=$(jq -r --argjson n "$1" --arg st "$ST" 'select(.issue == $n and .step == "blocked" and (.kept // "") != "") | "\($st)/\(.kept)/\(.card).withdrawn"' <<<"$old" 2>/dev/null \
    | while IFS= read -r k; do cat "$k" 2>/dev/null; done)
  if jq -es --argjson n "$1" 'any(.issue == $n)' <<<"$old" >/dev/null 2>&1; then
    g=$(withdrawn "$1") || { g=''; miss=$'\n## The withdrawn follow-ups of this issue could not be read from GitHub\nThe list here may be short. Look for them yourself before you change anything: the closed issues labelled '"$FOLLOWUP"$' whose body starts "Follow-up to #'"$1"$' (", each with a `Finding:` line.\n'; }
    # A follow-up holds one or more findings: each line of the files is kept; GitHub's only for a follow-up the files do not name.
    w=$(printf '%s\n\001\n%s\n' "$w" "$g" | awk '$0 == "\001" { gh = 1; next } NF && !(gh && ($1 in file)) && !seen[$0]++ { if (!gh) file[$1] = 1; print }')
  fi
  [ -n "$f$w$miss" ] || return 0
  all=$(printf '# Findings carried over from the blocked cards of this issue\nThe change for this issue must not have these problems. Nothing else holds them now: fix each one, or leave it fixed.\n'
    [ -z "$f" ] || printf '\n## The last review of the blocked card\n%s\n' "$f"
    [ -z "$w" ] || printf '\n## Follow-ups that were filed for a finding and withdrawn when the card did not land\n%s\n' "$w"
    printf '%s' "$miss")
  [ ${#all} -gt $max ] || { printf '%s\n' "$all"; return 0; }
  head=${all:0:max}; head=${head%$'\n'*}
  if printf '%s\n' "$all" > "$2.carried"; then
    printf '%s\n\n## The list above is cut short: it is too long for this brief\nAll of it, %s lines, is in the file %s. Read that whole file, in parts, before you change anything: every finding in it counts, not only the ones above.\n' "$head" "$(wc -l < "$2.carried")" "$2.carried"
  else
    printf '%s\n\n## The list above is cut short: it is too long for this brief\nThe whole list could not be written to %s. The rest is in the .review and .withdrawn files of the blocked cards of this issue, in the folders under %s: read them before you change anything.\n' "$head" "$2.carried" "$ST/kept"
  fi
}
# What the brief of an issue's card says of the findings of the issue that a sort moved to the self-heals list or the
# docs list (healsmove(), lib/heals.sh, from: sort): the body still holds them, as the sort never edits a body, but a
# batch card or a docs sweep card fixes them. The builder, the reviewer and the judge read the same brief, so none of
# them holds the card to them.
healsbrief() { # <issue>
  cat "$SELFHEALS" "$HEALSDROPPED" "$DOCSDRIFT" 2>/dev/null | jq -rs --argjson n "$1" --arg repo "$REPO" 'map(objects | select(.from == "sort" and .issue == $n and (.repo // $repo) == $repo)) | select(length > 0)
    | "# Findings of this issue that the sort moved to the self-heals list or the docs list\nThe sort moved the findings below from this issue to the self-heals list, or to the docs list (an entry that starts with d), and said so in a comment on the issue. A batch card or a docs sweep card of their area fixes those still on a list, and an entry marked expired left the list unfixed; all of them are out of this card'"'"'s scope, whatever the issue'"'"'s body or its Done when says: do not fix them here, and a Done-when line is met without them. Name them in the reply as moved.\n"
      + (map("- \(.finding) (list entry \(.id)\(if .dropped then ", expired" else "" end))") | join("\n"))' 2>/dev/null || :
}

# The follow-ups withdrawn for an issue, as GitHub holds them, one line a finding: `#<follow-up> <its finding>`. Such a
# follow-up is closed, labelled conveyor-followup, its body starts "Follow-up to #<issue> (" (followups() wrote it)
# and no card of its own landed it or closed it as already fixed (a card shut() closed fixed nothing): nothing fixed its finding, however it was closed
# (a withdrawn follow-up once closed as "completed"). Exit 1 when GitHub or the card records do not answer.
withdrawn() { # <issue>
  local out cards
  out=$(gh_run --timeout 60 issue list --state closed --limit 1000 --json number,title,body --label "$FOLLOWUP" --search "\"Follow-up to #$1\" in:body" 2>/dev/null) || return 1
  cards=$(stdb ask lines cards 2>/dev/null) || return 1
  jq -r --argjson n "$1" --arg shut "$SHUT" --arg own "$OWNSHUT" --arg eng "$ENGSHUT" --slurpfile cards <(printf '%s\n' "$cards") '($cards | map(select((.step == "landed" or .step == "closed" and (.reason | IN($shut, $own, $eng) | not))) | .issue)) as $done
    | sort_by(.number)[] | select((.body // "" | startswith("Follow-up to #\($n) (")) and (.number | IN($done[]) | not))
    | . as $i | [.body // "" | scan("(?:^|\n)Finding: ([^\n]*[^[:space:]])")[0]] | (if . == [] then [$i.title] else . end)[] | "#\($i.number) \(.)"' <<<"$out" 2>/dev/null
}

# Test files: the one place that says which paths are the project's tests. A path one of the pack's tests.patterns
# matches (TESTRX, made by names(); the schema's default when the pack sets none) is a test file. Of the paths on stdin
# (one a line; with -z, each ended by a NUL), prints those that are test files; with -v, those that are not. Every
# line is read, so a pipe into it never ends early. TESTRX is the one names() made last, as PRODUCT is (a pack a card
# changed counts from the loop's next turn); with none made yet, names() makes it here. Fails when the pack cannot be
# read. A file the pack's test commands run as the runner (TESTRUNNERS, runnerfiles() in lib/prompts.sh) is no test file
# though a pattern matches it (#350): run alone, as a test, it would run every test. Nor is a document (.md, .txt,
# .rst; #367), though it is in a test folder (tests/speed/<page>.md): run as a test, it fails, and was taken for main red.
# TESTDOCRX is that document test, which bugproof() reads too.
TESTDOCRX='\.([Mm][Dd]|[Tt][Xx][Tt]|[Rr][Ss][Tt])$'
testpaths() { # [-v] [-z]
  [ -n "${TESTRX:-}" ] || names || { cat > /dev/null; return 1; }
  local a v='' z=() zf=() l rs=() t dx=$TESTDOCRX
  local -A rn=()
  # The flags may come together, as bugproof.sh bugproof()'s -vz (#365).
  for a; do [[ $a != -*v* ]] || v=1; [[ $a != -*z* ]] || { z=(-d ''); zf=(-z); }; done
  [ -z "${TESTRUNNERS:-}" ] || while IFS= read -r l; do rn[$l]=1; rs+=(-e "$l"); done <<<"$TESTRUNNERS"
  if [ -z "$v" ]; then
    grep -E "$@" -e "$TESTRX" | if [ ${#rs[@]} = 0 ]; then grep -vE "${zf[@]}" -e "$dx" || :; else
      { grep -vE "${zf[@]}" -e "$dx" || :; } | { grep -vxF "${zf[@]}" "${rs[@]}" || :; }; fi
    return 0
  fi
  while IFS= read -r "${z[@]}" l || [ -n "$l" ]; do
    t=''; [ -n "$l" ] && [[ $l =~ $TESTRX ]] && ! [[ $l =~ $dx ]] && [ -z "${rn[$l]:-}" ] && t=1
    [ -n "$t" ] || if [ ${#z[@]} = 0 ]; then printf '%s\n' "$l"; else printf '%s\0' "$l"; fi
  done
}
# 0 when the pack itself sets tests.patterns (not the schema's default): then the files they match (testpaths()) are
# test files of the Tests page (testspart(), lib/testfiles.sh), of a test file's Run (tafile(), lib/testaction.sh) and
# of its check with mutants (mutfile(), lib/mutate.sh), beside the files named *.test.* (#1036).
# Read by names() (TESTOWN, lib/prompts.sh), with the pack's other names: no program of its own once they are read.
haspatterns() { names > /dev/null 2>&1 && [ -n "${TESTOWN:-}" ]; }
# 0 when <path>, one line, is a test file the pack's own tests.patterns match (haspatterns()).
patterntest() { haspatterns && [ "$(printf '%s\n' "$1" | testpaths 2> /dev/null)" = "$1" ]; } # <path>
# Runnable test files among the paths on stdin (one a line; with -z, each ended by a NUL), or after `--` as arguments:
# when the pack sets tests.patterns (haspatterns()), paths containing .test. and those testpaths() matches (sorted and
# deduplicated); else *.test.* files and Python test_*.py modules outside fixture/helper folders and runner files
# (SUITERUNNERS), matching pylib/snapshot/testfiles.py testtracked() (preserving sorted git input order, skipping
# adjacent duplicates). Prints each kept path one a line (with -z, NUL-ended).
testrunnable() { # [-z] [-- <path>...]
  local nul='' z=() fs=() f l='' out=() r
  [ "${1:-}" != -z ] || { nul=1; z=(-d ''); shift; }
  if [ "${1:-}" = -- ]; then shift; fs=("$@")
  else mapfile "${z[@]}" -t fs; fi
  [ ${#fs[@]} != 0 ] || return 0
  if haspatterns; then
    # *.test.* as git's glob takes it (its * also matches a /): a path with .test. in it.
    { printf '%s\0' "${fs[@]}" | grep -zF .test.
      printf '%s\0' "${fs[@]}" | testpaths -z 2> /dev/null; } | LC_ALL=C sort -zu | if [ -n "$nul" ]; then cat; else tr '\0' '\n'; fi
    return 0
  fi
  local -A rn=()
  [ -z "${SUITERUNNERS:-}" ] || while IFS= read -r r; do [ -z "$r" ] || rn[$r]=1; done <<<"$SUITERUNNERS"
  # *.test.* files and Python test_*.py modules (outside fixture/helper folders and runner files), by the shell: git
  # lists the paths sorted as `LC_ALL=C sort` sorts them, a path of the index once a stage, so each path is kept once
  # and in that order.
  for f in "${fs[@]}"; do
    [ -n "$f" ] && [ "$f" != "$l" ] || continue
    if [[ $f == *.test.* ]] || { [[ $f == *.py && $f =~ (^|/)test_[A-Za-z0-9_]+\.py$ ]] && [ -z "${rn[$f]:-}" ] \
        && ! [[ ${f,,} =~ (^|/)(__mocks__|__fixtures__|fixtures?|helpers?|support|testdata|mocks?|stubs?)/ ]]; }; then
      out+=("$f"); l=$f
    fi
  done
  [ ${#out[@]} = 0 ] || if [ -n "$nul" ]; then printf '%s\0' "${out[@]}"; else printf '%s\n' "${out[@]}"; fi
}
# The one list of the project's test files for every place that looks for one by its path: the tracked files of
# <checkout> (main's, $MAIN, by default; with <commit>, those of that commit) named *.test.*, and those the pack's own
# tests.patterns match (testpaths()) when it sets them (haspatterns(); #1048: a project's test-*.mjs files were not
# found). With none set, not the schema's default patterns, whose tests/ and test/ take in fixtures and helpers: the
# *.test.* files and Python test_*.py modules outside fixture/helper folders and runner files (testrunnable(), matching
# pylib/snapshot/testfiles.py testtracked()). Each path once, sorted, one a line; with -z, each ended by a NUL. Fails
# when <checkout> is no git checkout or <commit> is not in it, with Git's error on stderr (the Done-when block reason
# shows it, dwchecked()).
testtracked() { # [-z] [<checkout> [<commit>]]
  local z=() d ls=(ls-files -z) fs=()
  [ "${1:-}" != -z ] || { z=(-z); shift; }
  d=${1:-$MAIN}
  [ -z "${2:-}" ] || ls=(ls-tree -r -z --name-only "$2")
  mapfile -d '' -t fs < <(git -C "$d" -c core.quotePath=false "${ls[@]}"); wait $! || return 1
  [ ${#fs[@]} != 0 ] || return 0
  testrunnable "${z[@]}" -- "${fs[@]}"
}
# The JavaScript files <file>... load, each ended by a NUL: each <file>, with the local modules it imports (also by a
# dynamic import(), as `await import('./x.mjs')`) or requires by a relative path (./ or ../; with no extension, the
# .js, .mjs or .cjs file of that name), and theirs in turn, each once. A <file> is a path with a /.
jsloads() { # <file>...
  local f m p e q=("$@"); local -A seen=()
  while [ ${#q[@]} != 0 ]; do
    f=${q[0]}; q=("${q[@]:1}")
    [ -z "${seen[$f]:-}" ] || continue
    seen[$f]=1; printf '%s\0' "$f"
    while IFS= read -r m; do
      p=$(cd "${f%/*}/${m%/*}" 2>/dev/null && pwd -P) || continue
      for e in '' .js .mjs .cjs; do [ ! -f "$p/${m##*/}$e" ] || { q+=("$p/${m##*/}$e"); break; }; done
    done < <(grep -oE "(from|import[[:space:]]*\(?|require[[:space:]]*\()[[:space:]]*['\"]\.\.?/[^'\"]+['\"]" -- "$f" 2>/dev/null | sed -E "s/^[^'\"]*['\"]//; s/['\"]$//")
  done
}
# The test.fileCommand that fits the test files tracked in <checkout> (testpaths()) when each runs alone as a plain
# script: node when every one is JavaScript (.js, .cjs, .mjs) that loads node:test or assert and names no other test
# runner (vitest, jest, mocha), itself or through the local modules it loads (jsloads()), as a test file that takes its
# cases from a shared helper does; bash when every one is a shell script whose first line runs bash; python3 when every
# one is Python that runs itself (an `if __name__ == "__main__":` line). Nothing for any other mix, or for no test file.
fileguess() { # <checkout>
  local fs=() k f l=()
  mapfile -d '' -t fs < <(git -C "$1" -c core.quotePath=false ls-files -z 2>/dev/null | testpaths -z)
  [ ${#fs[@]} != 0 ] || return 0
  k=$(printf '%s\n' "${fs[@]}" | sed -E 's/.*\.[cm]?js$/node/; s/.*\.(sh|bash)$/bash/; s/.*\.py$/python3/; /^(node|bash|python3)$/!s/.*/-/' | sort -u)
  # Each check finds the files that fail it: the guess holds when none does. A file that cannot be read fails it.
  case $k in
    # Each test file with the local modules it loads: one of them loads node:test or assert, and none names another runner.
    node) for f in "${fs[@]}"; do
            mapfile -d '' -t l < <(jsloads "$1/$f")
            grep -qE "node:test|node:assert|['\"]assert(/strict)?['\"]" -- "${l[@]}" 2>/dev/null \
              && ! grep -qE "['\"](vitest|jest|@jest/globals|mocha)['\"]" -- "${l[@]}" 2>/dev/null || return 0
          done ;;
    bash) [ -z "$(cd "$1" && printf '%s\0' "${fs[@]}" | xargs -0 awk 'FNR == 1 && !/^#!.*bash/ { print FILENAME } { nextfile }' 2>&1)" ] ;;
    python3) [ -z "$(cd "$1" && printf '%s\0' "${fs[@]}" | xargs -0 grep -LE "^if __name__ == ['\"]__main__['\"]:" -- 2>&1)" ] ;;
    *) false ;;
  esac && echo "$k"
}
# The runner a test command starts, and how it takes a list of test files, as one line `<mode> <runner>`: args for a
# runner that takes test files as arguments (node --test, vitest, jest, mocha, pytest, rspec), runner for one that
# takes packages or test targets, not files (go test, cargo test); `named <runner> <word>` when the command already names what an
# args runner runs (<word>: a glob, a path with a /, or a file or folder in <folder>), as `node --test checks/*.js`
# does, so paths added at its end would not narrow it. Nothing for a runner it does not know. A command that runs a
# package.json script (npm, yarn, pnpm or bun: `npm test`, `npm run <name>`) is read as that script, in <folder>.
testrunner() { # <test command> <folder>
  local s=$1 r w ws=()
  if [[ $1 =~ ^(npm|yarn|pnpm|bun)[[:space:]]+(run[[:space:]]+)?([A-Za-z0-9:_-]+)[[:space:]]*$ ]]; then
    s=$(jq -r --arg n "${BASH_REMATCH[3]}" '.scripts[$n] | strings' "$2/package.json" 2>/dev/null) || return 0
  fi
  if [[ $s =~ (^|[;&|[:space:]])(node([[:space:]]+-[^[:space:]]+)*[[:space:]]+--test|vitest|jest|mocha|pytest|rspec)([[:space:]]|$) ]]; then
    r=${BASH_REMATCH[2]}; s=${s#*"${BASH_REMATCH[0]}"}; [[ $r != node* ]] || r='node --test'
    # The words after the runner, to the end of its command (; & | or a closing parenthesis): vitest's own commands
    # (run, watch) and options aside, a word that names files.
    read -ra ws <<<"${s%%[;&|)]*}"
    for w in "${ws[@]}"; do
      w=${w//[\"\']/}; [[ $w != -* && ! ( $r = vitest && $w =~ ^(run|watch|related)$ ) ]] || continue
      if [[ $w == *[*?/]* ]] || [ -e "$2/$w" ]; then echo "named $r $w"; return 0; fi
    done
    echo "args $r"
  elif [[ $s =~ (^|[;&|[:space:]])(go[[:space:]]+test|cargo[[:space:]]+test)([[:space:]]|$) ]]; then
    echo "runner ${BASH_REMATCH[2]}"
  fi
}
# Product code: the one place that says which paths count. A file under one of the pack's productPaths
# (PRODUCT, made by names()) is product code, its tests (testpaths()) aside. Both product() and the visible-change check
# ask this of a list of paths (one per line, on stdin); every line is read, so a pipe into it never ends early.
productpaths() { [ "$(testpaths -v | grep -Ec "$PRODUCT")" != 0 ]; }
# Did this commit change product code (tests aside)?
product() { git show --name-only --format= "$1" 2>/dev/null | productpaths; }

# gh signed in: gh holds a token for the host. `gh auth token` (or `gh_auth_local` when tracker.authRef is set: checking
# the stored token or env var, or `gh auth token` for method cli) reads it without the network, so a slow GitHub never
# reads as signed out; a read that takes over 20 s (a loaded machine, a locked keyring) does. With a feed ($GITHUB), its answer (gh, and ghwhy when false); a feed with
# no answer yet (watch.py's folder until its first GitHub read ends) reads gh itself: an answer not there is not a
# signed-out gh (#490). When not signed in, GHWHY says why: a timeout, an empty token, or gh's own error text.
# GHREAD names the read the answer is from: the feed's gh file time (nanoseconds; github() writes it new on each read),
# else this call's own time. Snapshots built again from one feed read give the same GHREAD (health ghRead), so the
# Foreman counts that read once (#490).
GHWHY='' GHREAD=''
# shellcheck disable=SC2034 # GHREAD is read by health() in lib/views.sh
ghok() {
  local o rc _GH_AUTH_HAS=0 _GH_AUTH_REF='' _GH_AUTH_HOST=''; GHWHY=
  if [ -n "$GITHUB" ] && [ -e "$GITHUB/gh" ]; then
    GHREAD=$(p_mtimens "$GITHUB/gh")
    { o=$(<"$GITHUB/gh"); } 2>/dev/null; [ "$o" = true ] && return 0
    GHWHY=$(head -c 300 "$GITHUB/ghwhy" 2>/dev/null); GHWHY=${GHWHY:-the GitHub folder says signed out, with no reason}; return 1
  fi
  GHREAD=${EPOCHREALTIME/[.,]/}
  _gh_auth_read
  if [ "$_GH_AUTH_HAS" = 1 ]; then
    o=$(gh_auth_local 2>&1); rc=$?
    [ "$rc" != 0 ] || return 0
    GHWHY=${o//[$'\n\t\r']/ }
    GHWHY=${GHWHY:-"authRef '$_GH_AUTH_REF' check failed (exit $rc)"}
    GHWHY=${GHWHY:0:200}
    return 1
  fi
  o=$(timeout 20 gh auth token 2>&1); rc=$?
  [ "$rc" != 0 ] || [ -z "$o" ] || return 0
  if [ "$rc" = 124 ] || [ "$rc" = 137 ]; then GHWHY='gh auth token timed out after 20 s'
  elif [ "$rc" = 0 ]; then GHWHY='gh auth token gave an empty token'
  else o=${o//[$'\n\t\r']/ }; GHWHY="gh auth token failed (exit $rc)${o:+: ${o:0:200}}"; fi
  return 1
}
# GitHub reached: `gh auth status` (or `tracker_auth_ok` / `gh api user` when tracker.authRef is set) checks the token
# over the network. It fails when GitHub is slow, down or refuses the token; health gives that as ghReached false, never
# as signed out.
ghreach() {
  local r _GH_AUTH_HAS=0 _GH_AUTH_REF='' _GH_AUTH_HOST=''
  if [ -n "$GITHUB" ]; then { r=$(<"$GITHUB/ghreach"); } 2>/dev/null; [ "$r" = true ]; return; fi
  _gh_auth_read
  if [ "$_GH_AUTH_HAS" = 1 ]; then
    TRACKER_TIMEOUT=20 tracker_auth_ok >/dev/null 2>&1
    return
  fi
  timeout 20 gh auth status >/dev/null 2>&1
}
# UNESCAPE is defined in lib/tracker.sh (sourced above) so tracker_write() and gh_write() share the single jq decoder.
# jq's row: a text as the check reads it, on one line: it, then each decoding (UNESCAPE); privwords(), prtext().
PRIVROW='def row: [., ('"$UNESCAPE"')] | map(gsub("[\\n\\r]"; " ")) | join(" ");'
# Every GitHub write the engine and the Board make (`gh-write`) goes through here (plan section 8, P5): a test fails on
# a gh write anywhere else. The state and cards folders are written as <state> and <cards>, and kept work as
# <state>/kept, never as absolute paths. The text (every argument, and every file gh would read: --body-file, -F,
# --input, release's --notes-file, or api's -F/--field <key>=@<file>, in each of their forms: -F <x>, -F<x>, -F=<x>, -wF
# <x>, --field=<x>, --input=<x>, --notes-file=<x>; - is standard input; and all of it again with its string escapes
# decoded) is checked by privacy/check.sh, with the terms file the host file names (terms; ~/ is the user's home); a
# file that cannot be read posts nothing. The terms file is optional: with no host file, or one that names none, the
# check runs with no word list. In a public repository (privmode(); any repository but the pack remote's: privhere()), an unaccepted hit (any hit without PRIVACY_ACCEPT_FILE, or any token hit), or a terms file named and not readable (or a
# host file that does not read, which may name one), posts nothing: the text is kept in <state>/privacy/, the reason
# goes to stderr, and it returns 3. With private, the check does not run (unless PRIVACY_ACCEPT_FILE is set, which still rejects token accepts and non-issue-create calls) and the text is posted, with no warning.
# Before that check, an `issue create` whose last --body, -b or
# --body-file text fails issueform() posts nothing: it prints issueform()'s reason (ISSUEFORM_WHY, ISSUEFORM_TWICE for two Done-when headings, or ISSUEFORM_FENCED for a fenced line that changes the section's items, or the Data check's, read in MAIN, with ISSUEPART of ISSUEPARTS when heldissues() files a part, and none with ISSUEFROZEN) on stderr and returns 1; so does one about Conveyor itself in a host project (pluginissue(), lib/issueform.sh, given its --repo). The argument after
# one of GHVALUE (a gh option that takes the next argument as its value) is that value, never a flag. GHVALUE holds the
# options that take a value in every gh write command; ghvalue adds those whose name is a switch in another command (pr
# review's --comment, -c, -a; pr merge's -m). A switch named as a value option would hide a real -F after it from the
# check, so an option goes in only for the commands where gh says it takes a value. A group of short options is read as
# gh reads it: letter by letter, the first F or value option takes the rest of the group (an = first is dropped), or the
# next argument when the group ends with it (-cb <text>, -wF <file>).
# Argument parsing, flag extraction, and raw privacy-scan input preparation live in pylib/tracker/writegate.py (the single
# source of truth for GHVALUE and per-command value options). tracker_write() (lib/tracker.sh) keeps GHGATE callbacks,
# GHGATEFD lock ownership, issueform()/pluginissue(), jq escape decoding (UNESCAPE), privmode()/privhere(), exact stdin
# passthrough, final gh/tracker exec, and exit codes in Bash. gh_write() delegates directly to tracker_write gh.
ghvalue() { # <gh arguments>: the value options of this command, space-separated
  { [ $# -eq 0 ] || printf '%s\0' "$@"; } | PYTHONPATH="$HERE" python3 -S -c "$PYMOD" pylib.tracker.writegate value
}
# The terms file the host file names: termsfile(), lib/records.sh.
# Whether the host file may name a terms file: 1 only when there is no host file or it is one object with no terms.
termsnamed() { [ -e "$HOST" ] && ! jq -se 'length == 1 and (.[0] | type == "object" and (.terms // "") == "")' "$HOST" >/dev/null 2>&1; }
ghnamed() { local -n gn_v=$1; gn_v=${2//"$CARDS"/<cards>}; gn_v=${gn_v//"${STATE%/*}"/<state>}; } # <name> <text>: the text as gh_write() posts it, into <name>: the cards and state folders named <cards> and <state>
# Check one check.sh --json scan result against an accepted-hits file. Prints only redacted
# '<field> line <n>: <kind>' lines on failure; fails closed on any error or token accept.
privcheck_accept_scan() { # <root> <accept_file> <field> <scan_rc> <scan_json>
  PYTHONPATH="$1" python3 -S -c 'import sys
if sys.path[:1] == [""]: del sys.path[0]
from pylib.privacy import check_accepted_hits, load_accepted_file, validate_scan_output, PrivacyError
try:
    raw_s = sys.stdin.read()
    validate_scan_output(raw_s, int(sys.argv[3]))
    b = check_accepted_hits(raw_s, sys.argv[2], load_accepted_file(sys.argv[1]))
except (OSError, ValueError, PrivacyError) as e:
    sys.stdout.write(str(e)); sys.exit(2)
if b:
    sys.stdout.write("\n".join(b)); sys.exit(1)' "$2" "$3" "$4" <<<"$5" 2>/dev/null
}
# Check one split field file (raw, then UNESCAPE-decoded, using UNESCAPE_TRACE edit provenance when raw hits
# may explain non-token decoded differences). Prints redacted '<field> line <n>: <kind>' lines on failure.
privcheck_accept_field() { # <root> <terms> <accept_file> <field> <field_file>
  local root=$1 terms=$2 accept_file=$3 field=$4 f=$5 dec=$5.dec trace=$5.trace.json scan rc dec_rc dec_rc_py blocked py
  py='import sys
if sys.path[:1] == [""]: del sys.path[0]
import json
from pylib.privacy import check_decoded_hits, load_accepted_file, validate_scan_output, PrivacyError
try:
    with open(sys.argv[1], encoding="utf-8") as rf:
        raw_hits = validate_scan_output(rf.read(), int(sys.argv[5]))
    with open(sys.argv[2], encoding="utf-8", errors="replace", newline="") as tf:
        raw_text = tf.read()
    with open(sys.argv[7], encoding="utf-8", errors="replace", newline="") as df:
        dec_text = df.read()
    with open(sys.argv[8], encoding="utf-8") as sf:
        dec_scan = sf.read()
    trace_passes = None
    if len(sys.argv) > 9:
        with open(sys.argv[9], encoding="utf-8") as trf:
            trace_passes = json.load(trf)
    b, needs_trace = check_decoded_hits(
        raw_text, raw_hits, dec_text, dec_scan, int(sys.argv[6]),
        sys.argv[4], load_accepted_file(sys.argv[3]), trace_passes,
    )
except (OSError, ValueError, PrivacyError) as e:
    sys.stdout.write(str(e)); sys.exit(2)
if b:
    sys.stdout.write("\n".join(b)); sys.exit(1)
if needs_trace:
    sys.exit(10)'
  scan=$("$root/privacy/check.sh" ${terms:+--terms "$terms"} --json "$f"); rc=$?
  if [ "$rc" -ne 0 ] && [ "$rc" -ne 1 ]; then
    echo "the privacy check failed"; return 1
  fi
  printf '%s' "$scan" > "$f.raw.json" || { echo "the privacy check failed"; return 1; }
  if ! blocked=$(privcheck_accept_scan "$root" "$accept_file" "$field" "$rc" "$scan"); then
    printf '%s\n' "${blocked:-the privacy check failed}"; return 1
  fi
  jq -Rrs "$UNESCAPE" "$f" > "$dec" || { echo "the privacy check failed"; return 1; }
  [ -s "$dec" ] || return 0
  scan=$("$root/privacy/check.sh" ${terms:+--terms "$terms"} --json "$dec"); dec_rc=$?
  if [ "$dec_rc" -ne 0 ] && [ "$dec_rc" -ne 1 ]; then
    echo "the privacy check failed"; return 1
  fi
  printf '%s' "$scan" > "$dec.json" || { echo "the privacy check failed"; return 1; }
  blocked=$(PYTHONPATH="$root" python3 -S -c "$py" "$f.raw.json" "$f" "$accept_file" "$field" "$rc" "$dec_rc" "$dec" "$dec.json" 2>/dev/null); dec_rc_py=$?
  [ "$dec_rc_py" -ne 0 ] || return 0
  if [ "$dec_rc_py" -ne 10 ]; then
    printf '%s\n' "${blocked:-the privacy check failed}"; return 1
  fi
  jq -Rrs "$UNESCAPE_TRACE" "$f" > "$trace" || { echo "the privacy check failed"; return 1; }
  blocked=$(PYTHONPATH="$root" python3 -S -c "$py" "$f.raw.json" "$f" "$accept_file" "$field" "$rc" "$dec_rc" "$dec" "$dec.json" "$trace" 2>/dev/null); dec_rc_py=$?
  [ "$dec_rc_py" -ne 0 ] || return 0
  printf '%s\n' "${blocked:-the privacy check failed}"; return 1
}
# Validate an accepted-hits file (non-token {field, kind, text} objects) and check each issue-create field
# (title, body, other) with UNESCAPE decoding and check.sh --json. Prints only redacted '<field> line <n>: <kind>'
# lines on failure; fails closed on any error or token accept.
privcheck_accept() { # <root> <mode> <terms> <h> <accept_file> <cmd> <args...>
  local root=$1 mode=$2 terms=$3 h=$4 accept_file=$5 cmd=$6 out field f hits blocked; shift 6
  if ! out=$(PYTHONPATH="$root" python3 -S -c 'import sys
if sys.path[:1] == [""]: del sys.path[0]
from pylib.privacy import load_accepted_file, PrivacyError
try: load_accepted_file(sys.argv[1])
except PrivacyError as e: sys.stdout.write(str(e)); sys.exit(1)' "$accept_file" 2>/dev/null); then
    printf '%s\n' "${out:-the accepted privacy hits file cannot be read}"; return 1
  fi
  if [[ $cmd != "issue create" && $cmd != "issue new" ]]; then
    echo "accepted privacy hits are only valid for issue create"; return 1
  fi
  [ "$mode" = public ] || return 0
  if [ -z "$terms" ] && declare -F termsnamed >/dev/null 2>&1 && termsnamed; then
    echo "the host file's terms file cannot be read"; return 1
  fi
  if ! PYTHONPATH="$root" python3 -S -c "$PYMOD" pylib.tracker.writegate split-fields "$h.body.f" \
      3< <([ $# -eq 0 ] || printf '%s\0' "$@") 2>/dev/null; then
    echo "the privacy check failed"; return 1
  fi
  hits=''
  for field in title body other; do
    f=$h.body.f.$field
    [ -s "$f" ] || continue
    if ! blocked=$(privcheck_accept_field "$root" "$terms" "$accept_file" "$field" "$f"); then
      hits+="${hits:+$'\n'}${blocked:-the privacy check failed}"
    fi
  done
  [ -z "$hits" ] || { printf '%s\n' "$hits"; return 1; }
  return 0
}
# Compatibility wrapper delegating every GitHub write through the unified tracker_write() privacy gate (lib/tracker.sh).
gh_write() { PRIVACY_ACCEPT_FILE=${PRIVACY_ACCEPT_FILE:-} tracker_write gh "$@"; }
# <file> [<terms file>]: each "<line> <name>" the check finds in the file (privwords(), prtext()); fails if not made.
privhit() {
  local hits; hits=$("$HERE/privacy/check.sh" ${2:+--terms "$2"} "$1"); [ $? -le 1 ] || return 1
  jq -rn --arg h "$hits" --arg t "$1:" '$h | split("\n")[] | select(startswith($t)) | ltrimstr($t)
    | capture("^(?<l>[0-9]+): (?<n>[^(]*[^ (])") | "\(.l) \(.n)"'
}
# <text>: each word of the text (a run of characters that are not spaces) the privacy check flags, once, as
# "<the hit's name>\t<word>"; the check reads the text as gh_write does: the <cards> and <state> folders so named, each
# word with its string escapes decoded as well, the host's terms file. Fails when the check could not be made, as when
# the host file names a terms file that cannot be read. A hit that only words together make (a private key header, a
# term of two words) is printed as the shortest run of words of one line that holds it, those words with the spaces
# between them as the text has them. A second argument (any text) lets it run without a terms file it cannot read: the
# built-in patterns only (privown()).
privwords() {
  local a t terms w l rc
  local row=$PRIVROW
  ghnamed a "$1"
  # A terms file the host file names that cannot be read: its terms are unknown, so the check cannot be made (as
  # gh_write holds a public write). Bug: the check ran with no terms, and a public rollout's commit carried a term.
  # With a second argument the terms file is not used at all: one that passes termsfile() can still fail to open (a
  # socket), and the check would fail again.
  terms=''; [ -n "${2:-}" ] || terms=$(termsfile)
  [ -n "$terms" ] || [ -n "${2:-}" ] || ! termsnamed || { echo "conveyor: privacy: the host file's terms file cannot be read" >&2; return 1; }
  t=$(mktemp) || return 1
  # One line per word: the word, then each decoding of it (line breaks made spaces). jq reads the text from a file (bug: a big diff passed one argument over Linux's 128 KiB limit).
  jq -rn --rawfile a <(printf '%s' "$a") "$row"' $a | [scan("\\S+")] | unique[] | row' > "$t" && l=$(privhit "$t" "$terms") \
    && w=$(jq -rn --rawfile a <(printf '%s' "$a") --arg l "$l" '[$a | scan("\\S+")] | unique as $w
      | [$l | split("\n")[] | select(. != "") | capture("^(?<l>[0-9]+) (?<n>.*)") | {w: $w[(.l | tonumber) - 1], n}]
      | unique_by(.w)[] | "\(.n)\t\(.w)"') || { rm -f "$t"; return 1; }
  # Each line of the text with the words found made "_": a line that still hits holds a hit of several words.
  local wins='($w | split("\n") | map(select(. != "") | split("\t") | {key: .[1], value: 1}) | from_entries) as $s
    | [$a | split("\n") | to_entries[] | .key as $k | .value | [scan("\\s+|\\S+")] | . as $tok
      | [range(length) | select($tok[.] | test("^\\S"))] as $p | {k: $k, tok: $tok, p: $p,
        masked: ([$tok[] | if $s[.] then "_" else . end] | join(""))}]'
  jq -rn --rawfile a <(printf '%s' "$a") --arg w "$w" "$row$wins"'[] | .masked | row' > "$t" && l=$(privhit "$t" "$terms") || { rm -f "$t"; return 1; }
  if [ -n "$l" ]; then
    # Every run of two or more words of those lines that holds no word found, each checked as a piece.
    local runs="$wins"' | ($l | split("\n") | map(select(. != "") | split(" ")[0] | tonumber - 1)) as $hl
      | [.[] | select(IN(.k; $hl[])) | . as $x | range($x.p | length) as $i | range($i + 1; $x.p | length) as $j
        | select(all($x.p[$i:$j + 1][]; $s[$x.tok[.]] | not))
        | {k: $x.k, i: $i, j: $j, r: ($x.tok[$x.p[$i]:$x.p[$j] + 1] | join(""))}]'
    jq -rn --rawfile a <(printf '%s' "$a") --arg w "$w" --arg l "$l" "$row$runs"'[] | .r | row' > "$t" && rc=$(privhit "$t" "$terms") \
      && w+=$'\n'$(jq -rn --rawfile a <(printf '%s' "$a") --arg w "$w" --arg l "$l" --arg rc "$rc" "$runs"' as $r
        | [$rc | split("\n")[] | select(. != "") | capture("^(?<l>[0-9]+) (?<n>.*)") | $r[(.l | tonumber) - 1] + {n}]
        | unique_by(.k, .i, .j) | . as $h
        | .[] | . as $x | select(any($h[]; .k == $x.k and .i >= $x.i and .j <= $x.j and (.i != $x.i or .j != $x.j)) | not)
        | "\(.n)\t\(.r)"') || { rm -f "$t"; return 1; }
  fi
  rm -f "$t"; printf '%s\n' "$w" | grep -v '^$'; return 0
}
# <text>: the text as gh_write posts it, with each word the privacy check flags (privwords()) written as a neutral
# mark of what it is (<home path>, <email>, <private term>), and a whole private key as one <token>. Fails when the
# check could not be made (privwords() fails too when the host file names a terms file that cannot be read, as its
# terms are unknown; gh_write posts nothing then either). Only a public repository masks (its callers, privmode()).
privmask() {
  local w a
  w=$(privwords "$1") || return 1
  ghnamed a "$1"
  # A private key is masked whole first, from its BEGIN line to its END line, as one mark: the check flags its BEGIN
  # line alone, and its body and END line are the key. Bug: only the BEGIN line was masked. Then a run of several
  # words (privwords()) is masked, then each word (PRIVMARKS, lib/records.sh).
  jq -rn --rawfile a <(printf '%s' "$a") --arg w "$w" "$PRIVMARKS"'($w | split("\n") | map(select(. != "") | split("\t") | {key: .[1], value: .[0]})) as $e
    | $a | gsub("-----BEGIN [A-Z ]*PRIVATE KEY-----[\\s\\S]*?-----END [A-Z ]*PRIVATE KEY-----"; "<token>")
    | privmarks($e; "<\(.)>")'
}
# github <folder> -- the GitHub reads of a snapshot, each written whole into the folder for `watch`: issues (the
# open issues with the snapshot's fields; no file when gh did not list them, so the queue is not read, as it would not
# be), labelled, gh (signed in: true or false), ghwhy (why not signed in: ghok()'s GHWHY) and ghreach (GitHub reached: true or false). It also keeps the host's report of its CLIs and their models (hostclis()), and
# the landing pull request's state (prsync(), lib/push.sh, which `conveyor.sh github` loads).
github() {
  local d=$1 i o=
  # An answer the same as the kept one is not written again: its time is an input of the kept snapshot (snapinputs,
  # commands/snapshot.sh). Bug: an idle belt with no open issue wrote [] at each poll, and each made a build due.
  { o=$(<"$d/issues"); } 2>/dev/null
  if i=$(openissues "$FIELDS" 2>/dev/null); then { [ -f "$d/issues" ] && [ "$o" = "$i" ]; } || { printf '%s\n' "$i" > "$d/issues.new" && mv -f "$d/issues.new" "$d/issues"; }
    flakyreopened "$d/issues" || : # a flaky issue open again: its kept closing time goes (lib/flaky.sh)
  else rm -f "$d/issues"; fi
  labelled > "$d/labelled.new" && mv -f "$d/labelled.new" "$d/labelled"
  # ghwhy first, so a reader that finds gh false finds its reason.
  { ghok && echo true || echo false; } > "$d/gh.new" && printf '%s\n' "$GHWHY" > "$d/ghwhy.new" && mv -f "$d/ghwhy.new" "$d/ghwhy" \
    && mv -f "$d/gh.new" "$d/gh"
  { ghreach && echo true || echo false; } > "$d/ghreach.new" && mv -f "$d/ghreach.new" "$d/ghreach"
  prsync # the landing pull request's state, which health reads from $LANDPR (lib/push.sh)
  # On this slower timer too, never in a snapshot the feed builds: the CLIs' models, read again once the host's report
  # is CLI_TTL old (a snapshot with no feed reads them itself, as it reads GitHub).
  hostclis due >/dev/null 2>&1 || :
}

# Every open issue, with the fields asked for.
# When each open awaiting-deploy issue last got that label: {"<number>": <time>}, from one GraphQL question (the issue
# list does not say when a label was added). {} when GitHub does not answer: the snapshot then gives since as null.
labelled() {
  [ -z "$GITHUB" ] || { cat "$GITHUB/labelled" 2>/dev/null || echo '{}'; return 0; }
  gh_run api graphql -F owner='{owner}' -F repo='{repo}' -f label="$BUILT" -f query='query($owner: String!, $repo: String!, $label: String!) {
    repository(owner: $owner, name: $repo) { issues(labels: [$label], states: OPEN, first: 100) { nodes { number
      timelineItems(itemTypes: [LABELED_EVENT], last: 100) { nodes { ... on LabeledEvent { createdAt label { name } } } } } } } }' 2>/dev/null \
    | jq -ce --arg l "$BUILT" '[.data.repository.issues.nodes[] | {key: (.number | tostring), value: ([.timelineItems.nodes[] | select(.label.name == $l) | .createdAt] | max)}
        | select(.value)] | from_entries' 2>/dev/null || echo '{}'
}

# authorAssociation, which gh issue list cannot give, is asked of GitHub's GraphQL API, every open issue's in one
# question (paged), after the list, with its author's login (author: {login}, null for a deleted account); a listed
# issue the second answer leaves out (closed between the two questions) is left without them (OPENEDBY: outside). An issue whose text was edited gets editor, the login of who last edited it (edited(), lib/pick.sh). The same question gives each issue's GitHub sub-issues (its parts): an
# issue that is a part gets umbrella (its parent's number, when the parent is an issue of this repository), and a
# parent gets parts ([{ref: "#N", or "owner/repo#N" for another repository's, number: N, null for another
# repository's, open}]; GitHub allows 100 a parent). A pick never takes a parent (jq/upnext.jq), and umbrellas()
# (lib/slices.sh) closes one whose parts are each closed or landed. With NOFAR set, the far states of other
# repositories' issues are not asked (farstates()), and no issue has far. The same issues with a benefit claim then get benefitYes (lib/benefit.sh). Each gets readAt, when the read began (this host's clock, as a record line's time; CONVEYOR_NOW as clock(), lib/control.sh): splitwait (jq/upnext.jq) tells a read begun after a split line from an older one. readAt is past the second of the last hold or release ($CONTROL.heldat, ctlstamp()), as readstart() (pylib/snapshot/issues.py) makes it: the Board's listsseen() (pylib/snapshot/records.py) takes a stamp of the list's own second as after the read, so a release stamped in that second before it kept a closed issue in startSeen. Such a read waits for the next second, and a list read while the stamp changed is read again (a release before GitHub's answer ties with readAt); a fixed clock (CONVEYOR_NOW) does neither.
. "$HERE/lib/benefit.sh" || exit 1
# issuesreadput <time>: the time of a full read that found no open issue, written to ISSUESREAD (lib/paths.sh), except
# while the kept time is after the second of the card records' last write: a read time counts only against a filed
# line at or after it (filingnow, lib/prompts.sh; pickinputs, lib/turns.sh), and no filed line is newer than that
# write, so a newer time frees no more. Bug: each empty read wrote a new time, and the Board's feed (watch.py
# github_files) and the kept snapshot's inputs (snapinputs, commands/snapshot.sh) built the snapshot again at each poll.
issuesreadput() {
  local k m
  k=$(issuesreadat) && m=$(p_stat "$STATE") && m=$(export TZ=UTC; printf '%(%Y-%m-%dT%H:%M:%SZ)T' "${m#* }") && [[ $k > $m ]] && return 0
  { printf '{"readAt":"%s"}\n' "$1" > "$ISSUESREAD.new" && mv -f "$ISSUESREAD.new" "$ISSUESREAD"; } 2>/dev/null
}
openissues() { # <json fields> [gh issue list arguments]
  local out f=$1 a t h tt=github; shift
  [ -z "$GITHUB" ] || { [ -s "$GITHUB/issues" ] && cat "$GITHUB/issues"; return; }  # the snapshot's fields, as `github` kept them
  if declare -F _tracker_type >/dev/null 2>&1; then tt=$(_tracker_type); fi
  if [ "$tt" != github ]; then
    t=$(clock) || return 1
    out=$(tracker_openissues "$@") || { echo "conveyor: tracker open issues failed" >&2; return 1; }
    out=$(benefityes "$out") || return 1
    { [ -n "${NOFAR:-}" ] || out=$(farstates "$out"); } && out=$(jq -c --arg t "$t" 'map(. + {readAt: $t})' <<<"$out") || return 1
    [ $# -gt 0 ] || [ "$out" != '[]' ] || issuesreadput "$t"
    printf '%s\n' "$out"
    return 0
  fi
  # The field is cut out of the list in the shell (no tr, grep and paste start for it).
  [[ ,$f, != *,authorAssociation,* ]] || { a=1; f=,$f,; while [[ $f == *,authorAssociation,* ]]; do f=${f/,authorAssociation,/,}; done; f=${f#,}; f=${f%,}; }
  while :; do t=$(clock) || return 1; h=$(head -c 64 "$CONTROL.heldat" 2>/dev/null); if [ -z "${CONVEYOR_NOW:-}" ] && [ "$h" = "$t" ]; then sleep "$(jq -rn 'now as $n | ($n | floor) + 1 - $n')" || return 1; continue; fi # t: when the read began, h: the hold stamp then
    out=$(ghissues open "$f" "$@") || { echo "conveyor: gh issue list failed" >&2; return 1; } # every page (ghissues(), lib/grow.sh)
    [ -n "${CONVEYOR_NOW:-}" ] || [ "$(head -c 64 "$CONTROL.heldat" 2>/dev/null)" = "$h" ] && break; done # a stamp new since the read began: read again
  if [ -n "${a:-}" ]; then
    a=$(gh_run api graphql --paginate -F owner='{owner}' -F repo='{repo}' -f query='query($owner: String!, $repo: String!, $endCursor: String) {
      repository(owner: $owner, name: $repo) { nameWithOwner issues(states: OPEN, first: 100, after: $endCursor) { nodes { number body authorAssociation author { login } editor { login }
        parent { number repository { nameWithOwner } } subIssues(first: 100) { nodes { number state repository { nameWithOwner } } } }
        pageInfo { hasNextPage endCursor } } } }') \
      && a=$(jq -cse '
        if (.[-1].data.repository.issues.pageInfo.hasNextPage == false
            and all(.[:-1][]; .data.repository.issues.pageInfo.hasNextPage == true)
            and all(.[]; (.errors // []) == [] and (.data.repository.issues.nodes | type) == "array")
            and all(.[].data.repository.issues.nodes[]; (.number | type) == "number"
              and (.authorAssociation | type) == "string" and (.subIssues.nodes | type) == "array"))
        then . else error("incomplete GitHub issue pages or GraphQL errors") end
        | [.[].data.repository | .nameWithOwner as $me | .issues.nodes[] | {key: (.number | tostring), value: {body, repoOwner: ($me | split("/")[0]), authorAssociation, author: (.author | if . == null then null else {login} end), editor: (.editor.login? // null),
          umbrella: (.parent | if . != null and .repository.nameWithOwner == $me then .number else null end),
          parts: [(.subIssues.nodes // [])[] | (.repository.nameWithOwner == $me) as $here
            | {ref: (if $here then "#\(.number)" else "\(.repository.nameWithOwner)#\(.number)" end), number: (if $here then .number else null end), open: (.state == "OPEN")}]}}]
        | from_entries' <<<"$a") || { echo "conveyor: who opened the open issues could not be read (gh api graphql)" >&2; return 1; }
    # Never credit an earlier body to the editor of a later version.
    out=$(printf '%s\n' "$a" "$out" | jq -cs '.[0] as $a | .[1] | map($a[.number | tostring] as $x | .authorAssociation = $x.authorAssociation | .author = $x.author
      | if $x.editor != null and .body == $x.body then .editor = $x.editor | .repoOwner = $x.repoOwner else del(.editor) end
      | if $x.umbrella != null then .umbrella = $x.umbrella else . end | if ($x.parts // []) != [] then .parts = $x.parts else . end)') && out=$(benefityes "$out") || return 1
  fi
  { [ -n "${NOFAR:-}" ] || out=$(farstates "$out"); } && out=$(jq -c --arg t "$t" 'map(. + {readAt: $t})' <<<"$out") || return 1; [ $# -gt 0 ] || [ "$out" != '[]' ] || issuesreadput "$t"; printf '%s\n' "$out" # ISSUESREAD (lib/paths.sh): the time of a full read (no gh arguments) that found none; bug: a filtered read's, or one that found #9 open, was given to an empty list read before #9 was filed
}
# The open issues given, each whose `Depends on:` lines name an issue of another repository (owner/repo#N, farneeds
# in DEPS) with far: {"owner/repo#N": {open}}, its state asked with `gh issue view --repo`. One that cannot be read (no
# access, not found, gh failing) is {open: true, error: what gh said}: the issue waits, and Needs you names it.
# "repo #N" (farneeds keeps its one space) is a repository of this repository's owner, asked of gh once a call; when
# that owner cannot be read, each such issue is {open: true, error} that says so.
farstates() { # <open issues json>
  local refs r p o='' out st e s='{}'
  refs=$(jq -r "$DEPS"'[.[] | farneeds[]] | unique[]' <<<"$1") || return 1
  [ -n "$refs" ] || { printf '%s\n' "$1"; return; }
  e=$(mktemp) || return 1
  while IFS= read -r r; do
    p=${r%#*}
    if [ "${p% }" != "$p" ]; then
      [ -n "$o" ] || { o=$(gh_run --timeout 30 repo view --json owner --jq .owner.login 2>"$e") && [ -n "$o" ] \
        || o="!this repository's owner could not be read (gh repo view): $(tr '\n' ' ' < "$e")"; }
      [ "${o:0:1}" = '!' ] && p=$o || p=$o/${p% }
    fi
    # stdout alone is the answer: gh may write a notice to stderr even when it answers.
    if [ "${p:0:1}" != '!' ] && out=$(gh_run --timeout 30 issue view "${r##*#}" --repo "$p" --json state 2>"$e") && st=$(jq -er '.state | strings' <<<"$out" 2>/dev/null); then
      s=$(jq -c --arg r "$r" --arg st "$st" '.[$r] = {open: ($st | IN("CLOSED", "MERGED") | not)}' <<<"$s")
    else
      [ "${p:0:1}" = '!' ] && out=${p:1} || out=$(tr '\n' ' ' < "$e"); s=$(jq -c --arg r "$r" --arg e "${out:0:300}" '.[$r] = {open: true, error: ($e | if test("^\\s*$") then "gh gave no answer" else sub("\\s+$"; "") end)}' <<<"$s")
    fi || { rm -f "$e"; return 1; }
  done <<<"$refs"
  rm -f "$e"
  jq -c --argjson s "$s" "$DEPS"'map(([farneeds[] | {key: ., value: $s[.]}] | from_entries) as $f | if $f == {} then . else .far = $f end)' <<<"$1"
}
# The list ONLY is at a turn of a run limited by --only that asks for the open issues (turnask(), lib/run.sh): the
# issues the run names (ONLYNAMED, given) and the closed GitHub sub-issues of this repository under them now, at any
# depth, printed. The pick grows ONLY from the open issues alone (jq/upnext.jq, testpick(): the parts of an open one,
# and each whose parent, its umbrella, is in ONLY), so a closed part gave no follow-up and no part of its own. Read
# again at each turn: a part that closes during the run (landed and closed by its push) is taken in, and one moved to
# another parent is let go. An open part is left to that pick, which reads its parent as GitHub has it then. A deleted
# issue (gh fails, its answer on stdout: the repository, the issue NOT_FOUND) has no parts, so the others are still read;
# any other read that fails prints nothing and fails, so ONLY stays as it is, and says so.
onlyparts() { # <the named issues json>
  local n p r i=0 walk=$1 only=$1
  # The walk, by index: the named issues and each part found under them, open or closed, read in turn and none twice.
  while n=$(jq -r --argjson i "$i" '.[$i] // empty' <<<"$walk") && [ -n "$n" ]; do i=$((i + 1))
    r=$(gh_run api graphql -F owner='{owner}' -F repo='{repo}' -F n="$n" -f query='query onlyParts($owner: String!, $repo: String!, $n: Int!) {
      repository(owner: $owner, name: $repo) { nameWithOwner issue(number: $n) { subIssues(first: 100) { nodes { number state repository { nameWithOwner } } } } } }' 2>/dev/null) || :
    p=$(jq -ce --argjson q "$walk" 'if (.errors // []) == [] then .data.repository | .nameWithOwner as $me | [.issue.subIssues.nodes[] | select(.repository.nameWithOwner == $me and (.number | numbers | IN($q[]) | not)) | {number, state}] elif (.data.repository.nameWithOwner | strings) and .data.repository.issue == null and all(.errors[]; .type == "NOT_FOUND") then [] else empty end' <<<"$r" 2>/dev/null) \
      && walk=$(jq -c --argjson p "$p" '. + [$p[].number]' <<<"$walk") \
      && only=$(jq -c --argjson p "$p" '. + [$p[] | select(.state == "CLOSED") | .number]' <<<"$only") \
      || { echo "conveyor: the parts of #$n could not be read: the run keeps the parts it read before" >&2; return 1; }
  done
  printf '%s\n' "$only"
}
# Publish the control values last. A turn reads them first, so it never treats a request
# made during or after the GitHub read as one the saved list could have answered.
asked() {
  local i seen closedparents='' mode=${now:-running}
  seen=$(ctl | jq -ce --argjson began "${EPOCHREALTIME//[!0-9]/}" '{held,startSeen,released,order,nowAsked,forced,$began}') && i=$(openissues "$FIELDS") || return 1
  # Keep the time of the answer even if filing follow-ups takes time.
  printf '%s\n' "$seen" > "$ISSUES.seen.new" || return 1
  [ -z "${loopid:-}" ] || mode=$(jq -er '.state' "$SAYS") || return 1
  if [ "$mode" = running ]; then
    if [ -n "${wrpid:-}" ] && ! p_jobruns "$wrpid"; then
      wait "$wrpid" || echo "conveyor: the whole-feature review worker stopped with status $?" >&2
      wrpid=''
    fi
    umbrellas "$i" || return 1
    # A finite run needs another read to act on the result before it stops the reader.
    if [ -n "${wrpid:-}" ]; then
      jq -c '.wholePending = true' <<<"$seen" > "$ISSUES.seen.pending" &&
        touch -r "$ISSUES.seen.new" "$ISSUES.seen.pending" &&
        mv -f "$ISSUES.seen.pending" "$ISSUES.seen.new" || return 1
    fi
    [ -z "$closedparents" ] || i=$(issueswithout "[${closedparents#,}]" <<<"$i") || return 1
  fi
  ( flock 6 && printf '%s\n' "$i" > "$ISSUES.new" && touch -r "$ISSUES.seen.new" "$ISSUES.new" &&
    mv -f "$ISSUES.new" "$ISSUES" && mv -f "$ISSUES.seen.new" "$ISSUES.seen" ) 6>>"$ISSUES.lock" || return 1
  printf '%s\n' "$i"
}
issueswithout() { jq -c --argjson s "$1" 'map(select(.number | IN($s[]) | not))'; } # <closed issue numbers>
issuesdrop() ( # <closed issue numbers>
  flock 6 || return 1
  [ -s "$ISSUES" ] || return 0
  issueswithout "$1" < "$ISSUES" > "$ISSUES.new" &&
    touch -r "$ISSUES" "$ISSUES.new" && mv -f "$ISSUES.new" "$ISSUES"
) 6>>"$ISSUES.lock"

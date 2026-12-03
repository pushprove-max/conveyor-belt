#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# stop.sh state | reply -- the Foreman's Stop hooks (the Foreman session only; every other session passes).
# state: each stop first archives the '- DONE' items of the saved state ($FD/state.md), with their indented lines
#   (archive.py; a failure blocks the stop once with its error). While the open lines (all but those items) are over the
#   cap (CAP in foreman.sh), the stop is blocked once with their size and a request to cut them to TRIM bytes; the
#   second stop (stop_hook_active) passes, so it never loops. A warning at startup alone was ignored. So are open lines that wait
#   on something that is over (overlines(): an issue no longer open, a commit origin has, a path to remove that is gone; never an owed-check line, owed.sh), with each line and why. First, each stop
#   sends the owner's profile items to the build hosts when they changed since last sent (`conveyor.sh auto send`); when
#   that fails (a host not reached), the stop is blocked once with its error, so the owner is told.
# reply: the turn's last reply (every text block after its last tool call or user entry, such as a refused stop's
#   feedback) is refused once per turn (the turn is its opening entry: the newest user entry that is
#   not a tool result, nor meta unless it holds the wake; a refused turn is marked in reply-mark, so its next stop passes) when it
#   - answers a wake (the turn's opening entry holds the first line of last-wake.txt, waiter.sh) with more than what
#     needs the owner: a still-running line, a progress count, a "nothing needs you", a reply that never says you,
#     your or owner, or a sentence reporting a card (landed, merged, done ...) without them; a reply to a wake says only
#     what needs the owner (and a "Done without asking (<kind>): ...; logged as <id>" line, the standing-yes receipt, and one push-block line), otherwise one word (Idle); a turn in which the owner typed a message (a queued_command
#     entry of human origin after the opening) or answered a picker (an AskUserQuestion tool result, no error, that holds
#     "answered") answers the owner, so its reply is not judged as a wake reply;
#   - leaves the Foreman's own work undone ("haven't filed it", "I still need to file", "I'll fix", "want me to ..."); an "I'll <verb>" in a
#     sentence that ties it to a later event or a standing rule (when, once, after, until, every, if ...) is not that.
#   A line in the plugin-problem form (PLUG: "Plugin problem (for the conveyor-belt repo): <the command or step>, <what it did>, <what was expected>") reports a
#   suspected defect in Conveyor itself, which the owner fixes (the owner files it too, except in the plugin's own
#   repository, where the Foreman files it): it needs the owner, so the wake and
#   unfinished-work checks read the reply without it, and each such line is noted once in $FD/plugin-bugs.md (time,
#   card, what was seen, evidence path) before any check, so the finding outlives a refused or short reply. In the
#   plugin's own repository (lib.sh plugin_home) the Foreman files it there itself, so a line that does not hold
#   "filed as #<n>" (any words may follow the number) is refused too, at every stop of the turn (not only once, as the checks above are).
#   A plugin-problem line may carry a part "cause not checked: <text>" before its card and evidence: a guess at the cause.
#   No line is refused for [likely]: a clause that holds it outside that part is noted moved into the part (plug_cause),
#   with the clauses before it that it goes on (one with no subject, "is stale", or a hedge word, "maybe", takes the
#   clause before it),
#   so the marker is never lost and the report shows the text as a cause that was not checked.
#   A turn that opens with a wake naming a card of this Foreman's projects "not yet reported: blocked" (watch-conveyor.sh
#   unreported) is refused at every stop until, for each such card, an act naming it was logged since it blocked (`auto act`, read back from the ruling
#   log), the turn asked the owner about it (AskUserQuestion), or its record no longer holds it blocked (retried, shut,
#   landed): a reply ("Idle", or a plan to act later) alone is not that. So is any turn, whatever opened it, while
#   `foreman status` names a card of this Foreman's projects "not yet reported: blocked", and while a card of them has
#   waited 2 minutes or more on the decision its build session asked the owner ("not yet reported: asks"), until it
#   leaves that step, the turn asks the owner about it, or the owner's live answer (a ruling not void) to a question naming
#   it was logged since it asked (a standing act does not count), or, with auto on in full, `auto decide` listed its
#   question under "## Waiting for the owner" in the auto log.
# Each refused stop is noted in $FD/refused-stops (lib.sh refused_put), which waiter.sh reads.
set -uo pipefail
INPUT=$(cat)
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh" && . "$(dirname "${BASH_SOURCE[0]}")/owed.sh" || exit 0
foreman "$(jq -r '.session_id // empty | strings' <<<"$INPUT" 2>/dev/null)" || exit 0
# block <reason>: refuses the stop, noted by its stop_key (lib.sh), so the waiter relays again a wake it relayed at it.
block() {
  refused_put "$(stop_key "$(jq -r '.transcript_path // empty | strings' <<<"$INPUT" 2>/dev/null)")"
  jq -cn --arg r "$1" '{decision: "block", reason: $r}'; exit 0
}

# overlines: of the open lines of state.md (stdin), each whose own words name a wait that is over, as `"<its first 50
# characters>": <why>`, joined by "; "; nothing when none is. An issue it waits on ("after|once|when|until #<n>
# lands|landed|closes|is closed", or "close #<n>") that no kept snapshot of this Foreman's records (mine: for each of
# its projects, $FD/conveyor-snapshot-<repo>.json, open.issues) holds open; a snapshot whose open.issues is empty holds
# none open, and when a project has no snapshot with the list (or one does not read, or mine does not read), no issue is
# judged, as the issue can be that project's; nor is an issue above the highest number one snapshot names (open
# or landed; any issue, when it names none) on a line that may be newer than that snapshot (its item's "YYYY-MM-DD HH:MM ET" time is not a full minute
# before that snapshot's snapshotAt, or one of the two does not read). Each project's snapshot is held to its own numbers:
# a line names no repository, and issue numbers are per repository, so the issue may be a new one of any project.
# A wait on several issues (ov_waits) is over only when each of them is judged and none is open. A commit it waits on
# ("once origin has <sha>") that a branch of origin holds, in the main checkout on this machine of one of its projects
# (ov_onorigin). A path it says to remove ("remove [the] [worktree|clone|folder|file]
# <path>") that is gone: from this machine, and from the host file's ssh target when it names one (askrun: the build
# host's folders, /mnt/..., are not on this machine); when that host does not answer in 10 s, no path is judged.
# An owed-check line (owed.sh owed_is) is never named.
# Bug (the owner, 2026-11-27): finished items stayed open in state.md until it filled its cap again, as nothing but its
# size was checked.
# ov_waits <line>: each wait on issues the line names, a line apiece of its issue numbers: "after|once|when|until #<n>
# lands|landed|closes|is closed" and "close #<n>" (one issue), "after #<a>, #<b> and #<c> land(s)" (the issues
# listed), and "after it lands", "after both land", "after each lands" (every issue the line names: none, so an empty
# line, when it names none). Bug (#2042): only the first two were read, so "after both land" stayed open in state.md.
ov_waits() {
  local m all
  all=$(grep -oE '#[0-9]+' <<<"$1" | tr -d '#' | sort -un | tr '\n' ' ')
  grep -oiE '(after|once|when|until|till) #[0-9]+ (lands|landed|closes|is closed)|close #[0-9]+|after #[0-9]+((,|,? and) #[0-9]+)+ lands?([^[:alnum:]]|$)|after (it|both|each) lands?([^[:alnum:]]|$)' <<<"$1" \
    | while IFS= read -r m; do
      if [[ ${m,,} =~ ^after\ (it|both|each)\  ]]; then printf '%s\n' "$all"; else tr -cs '0-9' ' ' <<<"$m"; echo; fi
    done
}
# ov_closed <n>: 0 when issue #n is judged (overlines: each snapshot's limit in lims, the line's time in at) and no
# snapshot holds it open (ids).
ov_closed() {
  local top built
  while read -r top built; do
    # n is judged only when each snapshot was built after the line's minute ended, or names a number at or above n. A
    # snapshot that names no issue has no top, so only its time can say (bug: alpha's empty snapshot let its #12,
    # filed after it, be named "no longer open").
    { [ -n "$at" ] && [ "$built" != - ] && [ $((at + 60)) -le "$built" ]; } || { [ "$top" != - ] && [ "$1" -le "$top" ]; } || return 1
  done <<<"$lims"
  ! grep -qx "$1" <<<"$ids"
}
# ov_onorigin <sha>: 0 when a branch of origin (refs/remotes/origin/*, as last fetched) holds the commit, in one of the
# checkouts on this machine of its projects (overlines: mains, each project's ledger() checkout: its main, or this
# checkout for the record of its repository whose belt runs on another host). A commit no checkout has, or a sha that
# names none, is not. Bug: with the belt on a host, the record's main is the host's path, so no checkout was read.
ov_onorigin() {
  local m ref
  for m in "${mains[@]}"; do
    while IFS= read -r ref; do
      [ "$ref" = refs/remotes/origin/HEAD ] || ! git -C "$m" merge-base --is-ancestor "$1" "$ref" 2>/dev/null || return 0
    done < <(git -C "$m" for-each-ref --format='%(refname)' refs/remotes/origin 2>/dev/null)
  done
  return 1
}
overlines() {
  local open l n p g c r m s ids='' lims='' at itemat='' host gone='' asked=0 snaps=() mains=() miss=() lost=() why=() res=()
  open=$(cat)
  # snaps: the snapshot of each project mine names, not the files on disk: a project of the group with no snapshot yet
  # can own the issue, and a project that left the group does not (bug: with only beta's snapshot, alpha's new #13 was
  # named "no longer open"). Empty when one of them has no open list to read (open null: gh did not list them), or does
  # not read, so no issue is judged: its record may hold any issue open (bug: alpha's open null let beta's 10:10 ET
  # snapshot judge its #12).
  while IFS=$'\t' read -r r m; do
    [ -z "$r" ] || snaps+=("$FD/conveyor-snapshot-$r.json"); ! m=$(ledger "$r" "$m") || mains+=("$m")
  done < <(mine 2>/dev/null)
  for p in "${snaps[@]}"; do jq -e '.open.issues | arrays' "$p" >/dev/null 2>&1 || { snaps=(); break; }; done
  # ids: "read" for each snapshot, then the issues it holds open; empty when no issue is judged.
  [ ${#snaps[@]} = 0 ] || ids=$(jq -r '.open.issues | arrays | "read", (.[].issue? | numbers)' "${snaps[@]}" 2>/dev/null)
  # lims: a line "<top> <built>" for each snapshot: the highest issue number it names (open or landed) and its
  # snapshotAt in epoch seconds, "-" for one it does not have. Each project of a group has its own snapshot and its own
  # numbers, so each snapshot is a limit of its own (bug: beta's #20 was the limit for alpha too, so alpha's #12 and #13,
  # filed after alpha's snapshot ended at #7, were named "no longer open"; and an old beta snapshot let alpha's lines
  # through). An issue above a snapshot's top, on a line written after that snapshot was built, may be filed after it,
  # so its absence there says nothing (bug: #1840, filed 15 min after the snapshot, was named "no longer open"). A line
  # written before the snapshot names an issue that was there then, so one above top is judged too: an issue closed by
  # hand while it was the highest open one is in no snapshot built after. A snapshot with no top (it names no issue) has
  # every issue above it.
  [ ${#snaps[@]} = 0 ] || lims=$(jq -r '[(.open.issues | arrays | .[].issue?), (.landed | arrays | .[].issue?) | numbers] as $n
    | "\($n | max // "-") \((.snapshotAt | strings | fromdate?) // "-")"' "${snaps[@]}" 2>/dev/null)
  rmpaths() { grep -oiE 'remove (the )?(worktree |clone |folder |file )?(~|/)[^ ,;:()]*' | awk '{print $NF}' | sed -e 's/[.]$//' -e "s#^~#$HOME#"; }
  while IFS= read -r p; do [ -z "$p" ] || [ -e "$p" ] || miss+=("$p"); done < <(rmpaths <<<"$open" | sort -u)
  host=$(host_ssh)
  if [ ${#miss[@]} != 0 ] && [ -n "$host" ]; then
    printf -v c '%q ' "${miss[@]}"
    gone=$(ASK_LIMIT=10 askrun "for p in $c; do [ -e \"\$p\" ] || printf '%s\\n' \"\$p\"; done" 2>/dev/null) && asked=1
  fi
  for p in "${miss[@]}"; do
    if [ -z "$host" ]; then lost+=("$p")
    elif [ "$asked" = 1 ]; then ! grep -qxF -- "$p" <<<"$gone" || lost+=("$p"); fi
  done
  while IFS= read -r l; do
    why=()
    if [ -n "$ids" ]; then
      # at: the time of the item the line is in, in epoch seconds; empty when it does not read. An indented line
      # continues the item above it (the split in `state)` below), so it has that item's time (bug: `after #12 lands`
      # on a continuation of a dated item was let through as written after the snapshot).
      if [[ $l =~ ^[[:space:]] ]]; then at=$itemat; else
        at=''
        [[ $l =~ ^-\ ([0-9]{4}-[0-9]{2}-[0-9]{2}\ [0-9]{2}:[0-9]{2})\ ET[:\ ] ]] \
          && at=$(TZ=America/New_York p_date "${BASH_REMATCH[1]}" +%s 2>/dev/null) || at=''
        itemat=$at
      fi
    fi
    # An owed-check line (owed.sh) is not over when its issue lands: the check is still to do. Its time above still
    # goes to its indented lines, which are read as any line.
    ! owed_is "$l" || continue
    if [ -n "$ids" ]; then
      # A wait is over when it names an issue and each issue it names is closed; each is named once on the line.
      while read -r g; do
        [ -n "$g" ] || continue
        for n in $g; do ov_closed "$n" || continue 2; done
        for n in $g; do [[ " ${why[*]} " == *" #$n is no longer open "* ]] || why+=("#$n is no longer open"); done
      done < <(ov_waits "$l")
    fi
    while IFS= read -r m; do
      # The match ends with the character after the sha (a space, a period, a backtick) or with the line: cut it first.
      s=${m%[^0-9a-fA-F]}; s=${s##* }; s=${s#\`}
      ov_onorigin "$s" && why+=("$s is on origin")
    done < <(grep -oiE 'once origin has `?[0-9a-f]{7,40}([^[:alnum:]]|$)' <<<"$l" | sort -u)
    while IFS= read -r p; do
      for g in "${lost[@]}"; do [ "$g" != "$p" ] || why+=("$p is gone"); done
    done < <(rmpaths <<<"$l" | sort -u)
    [ ${#why[@]} = 0 ] || res+=("\"${l:0:50}\": $(printf '%s, ' "${why[@]}" | sed 's/, $//')")
  done <<<"$open"
  [ ${#res[@]} = 0 ] || printf '%s; ' "${res[@]}" | sed 's/; $//'
}
case ${1:-} in
  state)
    # An item the turn added to the owner's profile goes to the build hosts now (commands/auto.sh send), not at the next
    # `auto decide`: the engine there decides while this session is closed. A host it did not reach decides by the items
    # it last got, so the stop is refused once with why, for the owner; each later stop sends them again. Only exit 1 is
    # that failure (a host not reached, the profile not read): another code (no conveyor.sh beside it) is not.
    sent=$(bash "$(dirname "${BASH_SOURCE[0]}")/../conveyor.sh" auto send 2>&1 < /dev/null > /dev/null); rc=$?
    # Every stop, the second one too, moves the finished items out, so the open lines counted below are what is left.
    # A missing state.md has nothing to archive; archive.py's last line says why it failed.
    arch=''
    if [ -e "$FD/state.md" ] && ! arch=$(python3 -I "$(dirname "${BASH_SOURCE[0]}")/archive.py" "$FD/state.md" 2>&1); then
      arch="The DONE items of state.md were not archived: ${arch##*$'\n'}"
    else arch=''; fi
    [ "$(jq -r '.stop_hook_active // false' <<<"$INPUT" 2>/dev/null)" != true ] || exit 0
    [ "$rc" != 1 ] || block "The owner's profile items (owner-way.md) did not reach a build host, so the engine there can still decide what a new item holds, until a later stop sends them: ${sent//$'\n'/ } Tell the owner."
    cap=$(sed -n 's/^CAP=\([0-9][0-9]*\)[ ;].*/\1/p' "$(dirname "${BASH_SOURCE[0]}")/foreman.sh" 2>/dev/null)
    [ -n "$cap" ] || { echo "stop.sh: no CAP=<bytes> line in foreman.sh" >&2; exit 2; }
    # Over the cap, the open lines are cut well under it, so the next turns have room before it refuses a stop again.
    TRIM=5500
    # The open lines: the same split archive.py makes (OPENAWK, owed.sh).
    open=$(LC_ALL=C awk "$OPENAWK" "$FD/state.md" 2>/dev/null)
    n=$(LC_ALL=C awk "$OPENAWK" "$FD/state.md" 2>/dev/null | wc -c | tr -d ' ')
    msg=$arch
    [ "${n:-0}" -le "$cap" ] || msg="${msg:+$msg. }state.md has $n bytes of open lines, over its $cap-byte cap: cut them to $TRIM bytes: begin the line of a finished item with '- DONE', as '- DONE 2026-11-21 08:20 ET: ...' (they are archived at the next stop) and shorten the rest"
    over=$(overlines <<<"$open")
    [ -z "$over" ] || msg="${msg:+$msg. }These open lines of state.md wait on something that is over: $over. Do what each still owes now, then begin its line with '- DONE', or write in it what is still owed"
    [ -z "$msg" ] || block "$msg"
    exit 0 ;;
  reply) ;;
  *) echo "usage: stop.sh state | reply" >&2; exit 2 ;;
esac

T=$(jq -r '.transcript_path // empty' <<<"$INPUT" 2>/dev/null)
[ -n "$T" ] && [ -f "$T" ] || exit 0
W=$(head -n 1 "$FD/last-wake.txt" 2>/dev/null)
# The whole transcript is read: a long turn's opening entry may be thousands of entries back.
TURN=$(jq -cs --arg w "$W" 'def txt: .message.content | if type == "string" then . else ([.[]? | select(.type == "text") | .text] | join("\n")) end;
  (map(.type == "user" and (((.isMeta // false) | not) or ($w != "" and (txt | contains($w))))
       and ((.message.content | type) != "array" or all(.message.content[]?; .type != "tool_result"))) | rindex(true)) as $i
  | if $i == null then empty else
    # ok: the tool calls of the turn whose result is no error: a picker a hook denied (auto on in full, hooks/auto.tsx)
    # never reached the owner.
    [.[$i + 1:][] | select(.type == "user") | .message.content | arrays | .[] | objects | select(.type == "tool_result" and .is_error != true) | .tool_use_id] as $ok
    # picked: the tool calls of the turn that were an AskUserQuestion: a result of one that holds the word answered
    # (no error) is the answer of the owner, so the turn answers the owner, as with a queued command.
    | [.[$i + 1:][] | select(.type == "assistant") | .message.content[]? | objects | select(.type == "tool_use" and .name == "AskUserQuestion") | .id] as $picked
    | {uuid: (.[$i].uuid // ""), opening: (.[$i] | txt), meta: (.[$i].isMeta // false),
      owner: (any(.[$i + 1:][]; .type == "attachment" and .attachment.type? == "queued_command" and .attachment.origin.kind? == "human")
        or any(.[$i + 1:][] | select(.type == "user") | .message.content | arrays | .[] | objects;
          .type == "tool_result" and .is_error != true and (.tool_use_id | IN($picked[]))
          and (.content | if type == "string" then . else ([.[]? | objects | select(.type == "text") | .text] | join("\n")) end | contains("answered")))),
      # asks: each question of each AskUserQuestion of the turn that the owner was asked (its result is no error), as
      # JSON (its text and options), one apiece, so a card and a project are matched within one question.
      asks: [.[$i + 1:][] | select(.type == "assistant") | .message.content[]? | objects
        | select(.type == "tool_use" and .name == "AskUserQuestion" and (.id | IN($ok[])))
        | .input | if (.questions? | type) == "array" then .questions[] | tojson else tojson end],
      # reply: the text after the last tool call or user entry (a refused stop adds its feedback as a user
      # entry), so a refused reply is never checked or noted again at the next stop.
      reply: ([.[$i + 1:][] | if .type == "user" then {cut: true} elif .type == "assistant" then (.message.content[]? | if .type == "tool_use" then {cut: true} else . end) else empty end] as $c
        | ($c | map(.cut == true) | rindex(true)) as $k | [$c[(if $k == null then 0 else $k + 1 end):][] | select(.type == "text") | .text] | join("\n"))} end' "$T" 2>/dev/null)
U=$(jq -r '.uuid // empty' <<<"$TURN" 2>/dev/null); REPLY=$(jq -r '.reply // empty' <<<"$TURN" 2>/dev/null)
[ -n "$U" ] && [ -n "$REPLY" ] || exit 0
PLUG='^[[:space:]*_>-]*plugin problem \(for the conveyor-belt repo\):[[:space:]*_]*'
FORM="'Plugin problem (for the conveyor-belt repo): <the command or step>, <what it did>, <what you expected>[, cause not checked: <what you think the cause is>], card <card>, evidence <path>'"
# Each plugin-problem line is noted once: a reply that says it again (after a refusal) adds no second note. A line
# that holds "filed as #<n>", with any words after the number, names the issue it was filed as; in the plugin's own repository, said after the same line
# without it (or as the line context gives a listed note), it takes that note's place, so the note names the issue
# (context lists those with none).
# An issue number is 1 or more: "filed as #0" names no issue, so that line is refused and noted without it, as unfiled.
NOTES=$FD/plugin-bugs.md
FILED='[,;]?[[:space:]]*filed as #([1-9][0-9]*)([^0-9]|$)'
NOISSUE='[,;]?[[:space:]]*filed as #[0-9]+([^0-9].*)?$'
UNFILED=()
# plug_cause <text>: sets BODY, the text with each clause that holds [likely] moved into its "cause not checked: <text>"
# part (put before the card, evidence and filed clauses), and BASE, the text without that part (where the card and the
# evidence path are read). A text with neither [likely] nor that part is both, as it is. Clauses end at ", " or "; ".
plug_cause() {
  BODY=$1 BASE=$1
  [[ ${1,,} == *'[likely]'* || ${1,,} == *'cause not checked:'* ]] || return 0
  # A card, evidence or filed clause is only one that has the field's own shape (a card id or "-", one path with a "/"
  # or "-"), so a cause that says ", card lookups use old data" stays in the cause, and an empty field ends it.
  local TAILRE='^(card[[:space:]]+(c[0-9]{8}T[0-9]{6}-[^[:space:]]+|-)|evidence[[:space:]]+([^[:space:]]*/[^[:space:]]*|-)|filed as #.*)$'
  local s=${1//; /, } c p before after first cause='' moved=0 incause=0 intail=0 tailtag=0
  local -a cl=() head=() tail=()
  while [[ $s == *', '* ]]; do cl+=("${s%%, *}"); s=${s#*, }; done; cl+=("$s")
  for c in "${cl[@]}"; do
    p=${c,,}; p=${p%%\[likely\]*}; before=$(plug_join "${c:0:${#p}}")
    if [[ ${c,,} == 'cause not checked:'* ]]; then incause=1; cause=$(plug_join "$cause" "${c#*:}"); continue; fi
    if ((incause)) && ! [[ $before =~ $TAILRE ]]; then cause=$(plug_join "$cause" "$(plug_untag "$c")"); continue; fi
    incause=0
    if [[ ${c,,} == *'[likely]'* ]]; then
      moved=1; after=$(plug_untag "${c:${#p}+8}")
      if [[ $before =~ $TAILRE ]]; then   # a card, evidence or filed clause keeps its text before the tag
        c=$before
        # A tag that ends a field has no claim of its own to mark: it marks the line's text before the fields.
        if [ -n "$after" ]; then cause=$(plug_join "$cause" "$after"); else tailtag=1; fi
      else
        # A tagged clause with no subject of its own ("is stale") or a hedge word ("maybe") goes on the clause before
        # it, so that clause is part of the same guess and goes into the cause too ("the cache, maybe, is stale"). A
        # one-word guess that is no hedge ("timeout") has its own subject: the clause before it stays outside the cause.
        c=$(plug_untag "$c"); first=$c
        while ((${#head[@]} && !intail)) && [[ ${first,,} =~ ^((is|are|was|were|has|have|had|seems?|may|might|can|could|will|would|does|do|did)([[:space:]]|$)|(maybe|perhaps|probably|possibly|likely|apparently)$) ]]; do
          first=${head[-1]}; c=$(plug_join "$first" "$c"); unset 'head[-1]'
        done
        cause=$(plug_join "$cause" "$c"); continue
      fi
    fi
    [[ $c =~ $TAILRE ]] && intail=1
    if ((intail)); then tail+=("$c"); else head+=("$c"); fi
  done
  BASE=$(plug_join "${head[@]}" "${tail[@]}")
  ((moved)) || return 0
  if ((tailtag)); then cause=$(plug_join "${head[@]}" "$cause"); head=(); fi
  BODY=$(plug_join "${head[@]}" "cause not checked: ${cause:-not stated}" "${tail[@]}")
}
# plug_join <part>...: the non-empty parts, each trimmed, joined with ", ".
plug_join() { local o='' x; for x; do x=${x#"${x%%[![:space:]]*}"}; x=${x%"${x##*[![:space:]]}"}; [ -z "$x" ] || o=${o:+$o, }$x; done; printf '%s' "$o"; }
# plug_untag <text>: the text without any [likely] tag, trimmed.
plug_untag() { local s=$1 p; while [[ ${s,,} == *'[likely]'* ]]; do p=${s,,}; p=${p%%\[likely\]*}; s=${s:0:${#p}}${s:${#p}+8}; done; plug_join "$s"; }
# The notes file is read and rewritten by the Board's Dismiss and appended to by serve's price notes, all under
# noprice.lock beside it (noprice(), lib/control.sh): the loop holds that lock, so a note it writes is not lost under
# the Board's older copy. Only a reply with a plugin-problem line takes it (plug_lock, at its first such line). A lock
# that cannot be taken in 30 s is dropped and the loop runs without it: the hook never blocks.
plug_lock() {
  [ -z "${NLTRIED:-}" ] || return 0
  NLTRIED=1
  mkdir -p "$FD" 2>/dev/null && exec {NL}>>"$FD/noprice.lock" 2>/dev/null && { flock -w 30 "$NL" || { exec {NL}>&-; unset NL; }; } 2>/dev/null
  return 0
}
shopt -s nocasematch
while IFS= read -r l; do
  [[ $l =~ $PLUG ]] || continue
  seen=${l:${#BASH_REMATCH[0]}}; seen=${seen%"${seen##*[![:space:]]}"}; [ -n "$seen" ] || continue
  plug_lock
  # The "filed as #<n>" end is set aside, so a cause part never swallows it. A number that names no issue is left out
  # of the note, so the line with a valid number later takes its place.
  sfx=; [[ $seen =~ $NOISSUE ]] && { sfx=${BASH_REMATCH[0]}; seen=${seen:0:${#seen}-${#sfx}}; }
  plug_cause "$seen"; seen=$BODY
  # A filed end keeps only its part up to the number in the note: words after it ("(first in the queue).") would hide
  # the issue from the notes' readers (context_notes, the Board's NOTE_FILED).
  if [[ $sfx =~ $FILED ]]; then sfx=${sfx%"${sfx#*"#${BASH_REMATCH[1]}"}"}; seen=$seen$sfx; what=$BODY
  else
    # A line whose only text is an end that names no issue ("filed as #0 (x)") has no problem to note, but it is still
    # not filed: it is refused as unfiled, not skipped.
    [ -n "$seen" ] || { UNFILED+=("${sfx:-$l}"); continue; }
    what=$seen; UNFILED+=("$what")
  fi
  ! grep -qF -- " · $seen · evidence: " "$NOTES" 2>/dev/null || continue
  # The card of the "card <card>" field, a part of its own between commas (the last such part: the fields end the
  # line), none when that field is "card -"; with no such field, the first card id that is no file's name (after a /
  # or ending in an extension): the text before the fields may name another card ("compare card <card>") or a card's
  # evidence file, ~/cards/<card>.err.
  card='' field=''; IFS=, read -ra parts <<<"$BASE"
  for x in "${parts[@]}"; do [[ $x =~ ^[[:space:]]*card[[:space:]]+(-|c[0-9]{8}T[0-9]{6}-[A-Za-z0-9._-]*[A-Za-z0-9])[[:space:]]*$ ]] && field=1 card=${BASH_REMATCH[1]#-}; done
  [ -n "$field" ] || card=$(grep -oE '(^|[^/])\bc[0-9]{8}T[0-9]{6}-[A-Za-z0-9._-]*[A-Za-z0-9]' <<<"$BASE" | grep -oE 'c[0-9]{8}T[0-9]{6}-.*' | grep -vE '\.[A-Za-z]+$' | head -n 1)
  ev=$(grep -oE "(~|\.{1,2})?/[^[:space:],;()'\"\`]+|[A-Za-z0-9._-]+/[^[:space:],;()'\"\`]+" <<<"$BASE" | head -n 1); ev=${ev%.}
  # In the plugin's own repository (plugin_home) a filed line takes the place of the first note that names no issue
  # and says the same thing: its own text (the line the start-up list gives for it), or that text with its own card
  # and evidence fields after it. Never a note that only shares a card or path: that may be a different problem. In
  # any other project the owner files it, and a filed line is noted as its own row, as before.
  if [ "$what" != "$seen" ] && [ -s "$NOTES" ] && plugin_home \
    && W="$what" S="$seen" LC_ALL=C awk '
      BEGIN { D = " · "; C = " · card "; E = " · evidence: " }
      !done && /^- / && tolower($0) !~ /[ ,;]filed as #[1-9][0-9]*[[:space:]]*\.? · evidence: / && (i = index($0, C)) {
        r = substr($0, i + length(C)); j = index(r, D); card = substr(r, 1, j - 1); t = substr(r, j + length(D))
        k = 0; while ((m = index(substr(t, k + 1), E))) k += m
        if (j && k) { ev = substr(t, k + length(E)); t = substr(t, 1, k - 1)
          if (t == ENVIRON["W"] || t ", card " card ", evidence " ev == ENVIRON["W"]) {
            $0 = substr($0, 1, i - 1) C card D ENVIRON["S"] E ev; done = 1 } } }
      { print } END { exit !done }' "$NOTES" > "$NOTES.new" 2>/dev/null; then
    mv -f "$NOTES.new" "$NOTES" 2>/dev/null
    continue
  fi
  rm -f "$NOTES.new" 2>/dev/null
  { mkdir -p "$FD" && { [ -s "$NOTES" ] || printf '# Plugin problems the Foreman noted (for the conveyor-belt repo)\n\n'
    printf -- '- %s · card %s · %s · evidence: %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "${card:--}" "$seen" "${ev:--}"; } >> "$NOTES"; } 2>/dev/null
done < <(grep -iE "${PLUG}[^[:space:]]" <<<"$REPLY")
shopt -u nocasematch
[ -z "${NL:-}" ] || exec {NL}>&-
# The wake and unfinished-work checks below read the reply without its plugin-problem lines.
# A "Done without asking" line (the standing-yes rule's one line to the owner) is read out of it too: it is how the
# owner hears of an act taken for them, so a wake reply may carry it. It must have the whole form, kind and id.
DONE='^[[:space:]*_>-]*done without asking \([^)]+\):.*; logged as [^[:space:]]+[[:space:]*_]*$'
REST=$(grep -viE "$PLUG" <<<"$REPLY" | grep -viE "$DONE")
# So is one push-block line (issue 1683): while a push is blocked, what blocks it and which card clears it ("Push
# blocked: <check> failed after <card>; cleared by <fix card>"), or, once it is pushed, "Push went through: <what>".
# Each is one sentence (a dot only inside a name, such as a file's), and a second such line is read as narration. With
# it taken out, PUSHW is 0, so even one word left beside it (Working.) is judged as the reply, not passed as Idle.
PUSHW=1 PUSHL='^[[:space:]*_>-]*(push blocked: ([^;.!?]|\.[^[:space:]])+; cleared by ([^;.!?]|\.[^[:space:]])+|push went through(: ([^;.!?]|\.[^[:space:]])+)?)[.[:space:]*_]*$'
[ "$(grep -ciE "$PUSHL" <<<"$REST")" != 1 ] || { REST=$(grep -viE "$PUSHL" <<<"$REST"); PUSHW=0; }
# In the plugin's own repository (plugin_home) a plugin problem is the Foreman's to file there: a line naming no
# issue is refused at every stop, not once per turn (reply-mark is not read or set here), so a reply never ends with it
# unfiled; filing it, or leaving the line out (its note stays listed at start-up), lets the stop pass. In any other
# project the owner files it, and the line passes as it is.
if [ ${#UNFILED[@]} != 0 ] && plugin_home; then
  block "This project is the plugin's own repository, so a plugin problem is a defect you file here yourself, as any issue you file (it starts held until the owner says yes). File it now, then name the issue at the end of the line: 'Plugin problem (for the conveyor-belt repo): <the command or step>, <what it did>, <what you expected>[, cause not checked: <what you think the cause is>], card <card>, evidence <path>, filed as #<n>'. Not filed: ${UNFILED[0]}"
fi
# A card the wake names "<repo>: not yet reported: blocked <ref>" (watch-conveyor.sh unreported), or names in its own
# first wake as "<repo>: <ref> is blocked since <time>: <why>" (watch-conveyor.sh record, read here as the same
# "not yet reported" line: the ref before the first " is blocked since "), needs, since it
# blocked, a change of its state (health no longer holds it blocked as the line says: lib.sh blocked_now and FRESH),
# an act logged under a standing kind (a row of a ruling log written at or after the block time health gives, and not
# marked void, nor the engine's log of a follow-up it let through, which quotes findings that can name any card:
# lib.sh ACTROW) or an AskUserQuestion of this turn whose one question names it and whose result is no error (one a hook
# denied never reached the owner). The lines are read from last-wake.txt (the text the waiter relayed) only in a turn
# that the wake opens: a meta entry (the waiter's hook feedback, which no owner types) that holds W, and only for a
# project this Foreman watches (mine): wake text the owner pastes or quotes in a prompt is no wake, and another
# Foreman's project is not this one's. A card whose record's health does not read
# (the build host not reached) is still held, as it may still be blocked: its block time is then read from the
# snapshot the watcher kept of that record ($FD/conveyor-snapshot-<repo>.json, watch-conveyor.sh keepsnap) for the
# card id its line names ("(card <id>)", watch-conveyor.sh unreported), and only when that snapshot does not list that
# card (one kept before the card was retried lists the card before it) does its act count from the wake's time
# (last-wake.txt's), as the card blocked before its wake was put.
# The ruling logs read are this Foreman's own ($FD/rulings.jsonl, .claude/hooks/lib/rulings.sh rulings_log) and the
# one of the record's host (lib.sh hostacts, read as it is, so an act logged there by an engine of any pin counts).
# Only a ruling log counts as an act, not a receipt line, which any command can print. A text names the card only by
# its id (the line's, or else health's), or, for a card the line names by its issue ("#<n>"), by its project with that
# issue written together ("<project> #<n>", "<project> issue #<n>", not after a "/"), or by the GitHub repository of
# the record's main checkout where its belt runs (lib.sh host_slug on the host file's ssh target, else repo_slug here;
# never a checkout of this machine's that only shares the project's name, which can be the owner's fork), owner and
# name, with the issue: "<owner>/<name>#<n>" or the issue's link, ".../<owner>/<name>/issues/<n>". Not by a card's name: the follow-ups of
# one issue share one, and so can cards of two projects. Not by "#<n>" alone, nor by a project and an issue named
# apart, nor by a fork's link: two projects can each have an issue #7, and the Foreman's records share one ruling log
# on a machine. A plan in prose is none of these. Refused at every stop, as an unfiled plugin problem is: retrying or
# shutting the card is always open (asking the owner too, unless auto is on in full), so the turn can always end.
LEFT=''
if [ -n "$W" ] && jq -e --arg w "$W" '.meta == true and (.opening | contains($w))' <<<"$TURN" > /dev/null 2>&1; then
  LEFT=$(awk '/^[A-Za-z0-9._-]+: not yet reported: blocked .+$/ { l = $0 }
      match($0, /^[A-Za-z0-9._-]+: /) && (i = index($0, " is blocked since ")) > RLENGTH + 1 && substr($0, i + 18) ~ /^[0-9T:-]+Z: / {
        l = substr($0, 1, RLENGTH) "not yet reported: blocked " substr($0, RLENGTH + 1, i - RLENGTH - 1) }
      l != "" && !s[l]++ { print l } { l = "" }' "$FD/last-wake.txt" 2>/dev/null \
    | awk -F': ' 'NR == FNR { w[$1]; next } $1 in w' <(mine 2>/dev/null | cut -f1) -)
fi
# A card `foreman status` names "not yet reported" (watch-conveyor.sh unreported) is held so too, whatever opened the
# turn: one health lists blocked for two of the watcher's polls (2 x 60 s) or more that no wake was put for (its key is
# not in conveyor-reported.txt), or that a wake still pending, or one relayed at a stop a hook refused, names. Bug (issue
# 1657): the status named such a card while the Foreman replied "Idle", so the owner was never asked.
# So is a card health lists in its asks (blocked_now's entries whose why starts "asks: ") for 2 minutes or more, named
# "not yet reported: asks <ref> (card <id>)" whatever the watcher reported: no wake names such a card, so it waited
# unseen until the owner looked at the Board. Only the owner's answer clears it: this turn's AskUserQuestion that names
# it, or an owner's ruling (source "ask", not void: OWN below) since it asked whose question names it; a standing act does not.
# With auto on in full the owner is away and the picker is refused, so its question listed for the owner in the auto
# log (AUTOWAIT below) clears it too (bug, issue 2675: a reserved question could clear no way, so the Foreman decided it).
# Its age is read on the clock filing_now gives (CONVEYOR_NOW when set).
# A record whose health does not read (its build host down) gives the blocked cards of the watcher's kept snapshot, as
# `foreman status` then lists them (lib.sh keptblocked). Only health read now (NOWH) tells FRESH below that a card is no
# longer blocked: a kept snapshot is older than the wake, and a card blocked after it is not in it. A pending line names
# a card whole: "#7" is not "#70", and a card named by its name (which the follow-ups of one issue share) only with its
# card id.
NOWH=''
if MINE_R=$(mine 2>/dev/null | cut -f1) && [ -n "$MINE_R" ]; then
  NOWH=$(blocked_now <<<"$MINE_R") PEND=$(cat "$PENDING"/*.wake 2>/dev/null) k=''
  NOWALL=$(keptblocked "$NOWH" <<<"$MINE_R" | jq -c --argjson b "$NOWH" '. + $b' 2>/dev/null) || NOWALL=$NOWH
  { read -r k < "$FD/sent-stop"; } 2>/dev/null
  [ -z "$k" ] || ! grep -qxF -- "$k" "$REFUSED" 2>/dev/null || PEND+=$'\n'$(cat "$PENDING"/*.wake.sent-* 2>/dev/null)
  t=$(jq -rn --argjson b "$NOWALL" --argjson now "$(filing_now)" --arg seen "$(cat "$FD/conveyor-reported.txt" 2>/dev/null)" --arg pend "$PEND" --arg left "$LEFT" '
    ($seen | split("\n")) as $seen | ($left | split("\n") | map(select(. != ""))) as $l | ($pend | split("\n")) as $pend
    | $l[], ([$b | to_entries[] | .key as $r | .value[] | objects | select($now - (.since | strings | fromdate? // $now) >= 120) | . as $i
      | if (($i.why | strings) // "" | startswith("asks: ")) then "\($r): not yet reported: asks \($i.ref) (card \($i.card))" else
      "\($r): not yet reported: blocked \($i.ref)" as $nr
      | ($i.ref | test("^#[0-9]+$")) as $byissue
      | select(("\($r)/blocked:\($i.card)" | IN($seen[]) | not) or any($pend[]; ($byissue and (startswith("\($r): \($i.ref) is blocked since \($i.since):") or . == $nr))
        or startswith("\($r): \($i.ref) (card \($i.card)) is blocked since \($i.since):") or . == "\($nr) (card \($i.card))"))
      | "\($r): not yet reported: blocked \($i.ref) (card \($i.card))" end | select(IN($l[]) | not)] | unique[])' 2>/dev/null) && LEFT=$t
fi
if [ -n "$LEFT" ]; then
  now=${NOWH:-$(cut -d: -f1 <<<"$LEFT" | sort -u | blocked_now)}
  t=$(printf 'x\n%s\n' "$LEFT" | jq -Rrs --argjson now "$now" "$FRESH" 2>/dev/null) && LEFT=$(tail -n +2 <<<"$t")
  ASKS=$(jq -c '.asks // []' <<<"$TURN" 2>/dev/null) || ASKS='[]'
  # The blocked cards of the watcher's kept snapshot of each record whose health did not read, as blocked_now gives
  # them (lib.sh keptblocked): {<repo>: [{ref, card, since, why}]}.
  KEPT=$(cut -d: -f1 <<<"$LEFT" | sort -u | keptblocked "$now")
  # NAMES: true when a text of its input (a JSON list) names the card id $c, or the issue $n with the project $r, or
  # with the repository $g ("owner/name", lower case), written together; a word is matched whole, as #7 is not #70, c7
  # is not c70 and alpha is not alpha-2, and a project's name not after a "/", as fork/alpha is another repository.
  NAMES='def esc: gsub("(?<c>[.*+?()\\[\\]{}|^$\\\\])"; "\\\(.c)");
    def word($w): test("(?<![A-Za-z0-9._-])" + $w + "(?![A-Za-z0-9_-]|\\.[A-Za-z0-9_-])");
    any(.[] | strings; ($c != "" and word($c | esc))
      or ($n != "" and (word("(?<!/)" + ($r | esc) + "(?:'\''s)?(?:\\s+issue)?\\s*#" + $n)
        or ($g != "" and test("(?:^|[^A-Za-z0-9._/-]|://[A-Za-z0-9.-]+/)" + ($g | esc) + "(?:#|/issues/)" + $n + "(?![0-9])"; "i")))))'
  # This Foreman's own ruling log, read once: rows of an act (lib.sh ACTROW), {utc, answer}.
  MINE=$(jq -cRs '[split("\n")[] | fromjson? | objects | '"$ACTROW"' | {utc, answer}]' "$FD/rulings.jsonl" 2>/dev/null) || MINE='[]'
  # And its owner's live rulings, {utc, answer: the question}: the only rows that answer a card that asks the owner.
  # A row of the owner's answer to a picker (.claude/hooks/ruling-log.sh, source "ask") with an answer given, a question
  # as text, and no void mark of any value (as ruling-cite-gate.sh ruling_id_ok reads one): a ruling the owner withdrew
  # answers nothing. A standing act is the Foreman's own step, not the owner's answer, and its text can name any card.
  OWN=$(jq -cRs '[split("\n")[] | fromjson? | objects
    | select(.source == "ask" and (.void | not) and (.answer | type == "string" and . != "") and (.question | type == "string"))
    | {utc, answer: .question}]' "$FD/rulings.jsonl" 2>/dev/null) || OWN='[]'
  declare -A ACTS=() SLUG=() HOSTWAIT=()
  # The wake's time, as a ruling row's utc: the time an act counts from when health gives no block time.
  WT=$(p_mtimes "$FD/last-wake.txt" | jq -Rr 'split(" ")[0] | tonumber | todate' 2>/dev/null) || WT=''
  KEEP=''
  while IFS= read -r l; do
    [[ $l =~ ^([A-Za-z0-9._-]+):\ not\ yet\ reported:\ (blocked|asks)\ (.+)$ ]] || continue
    r=${BASH_REMATCH[1]} kind=${BASH_REMATCH[2]} ref=${BASH_REMATCH[3]} c='' n='' since='' hc=''
    [[ $ref =~ ^(.+)\ \(card\ ([A-Za-z0-9._-]+)\)$ ]] && ref=${BASH_REMATCH[1]} c=${BASH_REMATCH[2]}
    # Only a line that names the card by its issue gives one: a named card's issue (a follow-up's) is its parent's.
    [[ $ref =~ ^#([0-9]+)$ ]] && n=${BASH_REMATCH[1]}
    # The repository of the record where its belt runs, read once: empty when it does not read, and then only the
    # project's name counts.
    if [ -n "$n" ] && [ -z "${SLUG[$r]+x}" ]; then
      SLUG[$r]=''; m=$(recmain "$r") && SLUG[$r]=$(if [ -n "$(host_ssh)" ]; then host_slug "$m"; else repo_slug "$m"; fi)
    fi
    # The block time and the id health gives for the card, or else the kept snapshot's for the card of the line's id
    # alone: a snapshot kept before the card was retried names the card before it (each retry is a new card), whose
    # block time is older and whose act is no step on this one. The fields are split on a unit separator, as a tab is
    # white space to read.
    # An asks line takes the entry of the card's asking, and its why (hw), which holds the question.
    IFS=$'\x1f' read -r since hc hw < <(jq -r --arg r "$r" --arg ref "$ref" --arg c "$c" --arg kind "$kind" --argjson k "$KEPT" 'first((.[$r] // (if $c == "" then null else $k[$r] end))[]?
      | select(.ref == $ref and ($c == "" or .card == $c)) | select($kind != "asks" or ((.why | strings) // "" | startswith("asks: "))))
      | [(.since | strings) // "", (.card | strings) // "", (.why | strings) // ""] | join("\u001f")' <<<"$now" 2>/dev/null)
    since=${since:-$WT}
    # A line that names no card id takes health's.
    c=${c:-${hc:-}}
    a=(--arg c "$c" --arg r "$r" --arg n "$n" --arg g "${SLUG[$r]:-}")
    jq -e "${a[@]}" "$NAMES" <<<"$ASKS" > /dev/null 2>&1 && continue
    if [ "$kind" = asks ]; then
      [ -z "${since:-}" ] || ! jq -e "${a[@]}" --arg s "$since" "[.[] | select((.utc | strings) >= \$s) | .answer] | $NAMES" <<<"$OWN" > /dev/null 2>&1 || continue
      # With auto on in full in this session's project (its state folder's auto/mode.json, as `auto band` reads it for
      # the picker hook), the picker is refused and the owner is away: a question `auto decide` listed under "## Waiting
      # for the owner" in the mode's log ("- ask-<card id>: Card <card id> (#<issue>) asks: <question> (<why>)": the
      # ledger's question, lib/needsask.sh askcards, as commands/auto.sh hold writes it) is left for the owner, so it
      # clears the card. A line without that label is not the engine's and clears nothing. The listed question must be
      # the one the card asks now (health's, cut to 200 characters; the ledger's may be cut shorter, ending "…"),
      # compared on the length both have: a line left from an older asking of the card clears nothing. Read once (the
      # mode by lib/standing.sh automode, the lines by lib.sh AUTOWAITAWK); empty when auto is not on in full or the log
      # does not read. With an ssh build host, the record's card decisions are in the host's ledger and the engine there
      # runs auto decide into the host's own log (commands/auto.sh tohosts), so that log's lines count too (lib.sh
      # hostautowait, read once a record).
      if [ -z "${AUTOFULL+x}" ]; then
        AUTOFULL='' AUTOWAIT='' t=$(bash "$ENGINE" state-dir 2> /dev/null) && t=$(automode "$t/auto/mode.json" | jq -re 'select(.scope == "full") | .log') \
          && AUTOFULL=1 && AUTOWAIT=$(awk "$AUTOWAITAWK" "$t" 2> /dev/null)
      fi
      if [ -n "$AUTOFULL" ] && [ -n "$c" ] && [ -z "${HOSTWAIT[$r]+x}" ]; then
        HOSTWAIT[$r]=''; [ -z "$(host_ssh)" ] || { m=$(recmain "$r") && HOSTWAIT[$r]=$(hostautowait "$m" 2> /dev/null); } || :
      fi
      w=$AUTOWAIT${HOSTWAIT[$r]:+$'\n'${HOSTWAIT[$r]}}
      [ -z "$AUTOFULL" ] || [ -z "$w" ] || [ -z "$c" ] || [[ $hw != "asks: "* ]] || ! jq -en --arg w "$w" --arg p "- ask-$c: Card $c (#" --arg q "${hw#asks: }" '
        def norm: gsub("\\s+"; " ") | sub("^ "; "") | sub(" $"; "");
        ($q | norm) as $q | any($w | split("\n")[] | select(startswith($p)) | .[($p | length):] | select(test("^[^)]*\\) asks: "))
          | sub("^[^)]*\\) asks: "; "") | sub(" \\([^()]*\\)$"; "") | sub("…$"; "") | norm;
          . as $l | ([($l | length), ($q | length)] | min) as $n | $n > 0 and $l[0:$n] == $q[0:$n])' > /dev/null 2>&1 || continue
    elif [ -n "${since:-}" ]; then
      [ -n "${ACTS[$r]+x}" ] || { m=$(recmain "$r") && ACTS[$r]=$(hostacts "$m" 2>/dev/null | jq -cs .); } || ACTS[$r]='[]'
      jq -e "${a[@]}" --arg s "$since" -s "[add[] | select((.utc | strings) >= \$s) | .answer] | $NAMES" <<<"$MINE${ACTS[$r]}" > /dev/null 2>&1 && continue
    fi
    KEEP+=$l$'\n'
  done <<<"$LEFT"
  KEEP=${KEEP%$'\n'} KB=$(grep -F ': not yet reported: blocked ' <<<"$KEEP") KA=$(grep -F ': not yet reported: asks ' <<<"$KEEP") t=''
  [ -z "$KB" ] || t="A blocked card is not yet reported: ${KB//$'\n'/; }. Before the turn ends, take a step on each one: retry or shut it, or take a standing kind and log it with \`auto act <kind> \"<what you did>\"\`, or ask the owner with AskUserQuestion. Name the card in the act or the question by its card id, or, for a card named here by its issue, by its project with its issue written together, as \`<project> #<n>\`. A plan to do it later is not a step."
  [ -z "$KA" ] || t+="${t:+ }A card that asks the owner a decision is not yet reported: ${KA//$'\n'/; }. Before the turn ends, ask the owner its question with AskUserQuestion, or answer its decision so that the card leaves its decision step. Name the card in the question by its card id. With auto on in full, run \`auto decide\`: a question it lists under \"## Waiting for the owner\" in the auto log waits for the owner, and the turn can end."
  [ -z "$t" ] || block "$t"
fi
MARK=$FD/reply-mark
[ "$(cat "$MARK" 2>/dev/null)" != "$U" ] || exit 0
refuse() { { mkdir -p "$FD" && printf '%s\n' "$U" > "$MARK"; } 2>/dev/null || exit 0; block "$1"; }

if [ -n "$W" ] && jq -e --arg w "$W" '(.opening | contains($w)) and (.owner | not)' <<<"$TURN" >/dev/null 2>&1 && [ "$(wc -w <<<"$REST")" -gt "$PUSHW" ]; then
  # What needs the owner is said to them: a reply that never says you, your or owner reports, and so does a sentence
  # that gives a card's progress without them.
  HIT=$(grep -oiE 'still (running|working|in progress)|not done yet|\b[0-9]+ ?(of|/) ?[0-9]+\b[^.]*\b(done|passed|landed|tests?)\b|nothing (needs|for) you|no action (needed|required)' <<<"$REST" | head -3 | paste -sd'|' -)
  [ -n "$HIT" ] || grep -qiwE "you|your|owner('?s)?" <<<"$REST" || HIT="a report"
  [ -n "$HIT" ] || HIT=$(tr '\n' ' ' <<<"$REST" | grep -oE '[^.!?]+' | grep -viwE "you|your|owner('?s)?" \
    | grep -iwE 'landed|merged|pushed|passed|succeeded|finished|completed|released|deployed|done|running|in progress' | sed 's/^ *//' | head -3 | paste -sd'|' -)
  [ -z "$HIT" ] || refuse "A reply to a wake says only what needs the owner to act or decide ($HIT is not that). Rewrite it without that, or reply with the one word Idle if nothing needs them and no act is left to tell them of (that line, \"Done without asking (<kind>): <what>; logged as <id>.\", is kept, and so is one line \"Push blocked: <check> failed after <card>; cleared by <fix card>.\" or \"Push went through: <what>.\"). A suspected defect in Conveyor itself needs the owner: keep it, as its own line in the form $(plugin_home && echo "${FORM%\'}, filed as #<n>' (this is the plugin's own repository: file it here first)" || echo "$FORM")."
fi
# The unfinished-work check reads SENT: the reply's sentences, one a line (a closing quote stays with its sentence),
# each with its quoted text taken out (straight, curly and single quotes, and backticks): a reply about a phrase names it without
# leaving work undone. The quotes come out before the split, so a sentence end inside a quote ("Stop. Want me to file
# it?") does not leave half of it outside; a quote whose text ends a sentence ("No action.") leaves that end mark, so
# the split still ends its sentence there. Quoted text whose reading is unsure is never taken out (and gives no
# reason, see bare). A straight quote opens only when no quote of its kind is left before it on the line (each pair
# comes out from the left), and only at a line's start or after a space, "(" or "["; it closes at the next quote of
# its kind, only at a line's end or before a space, or before a run of ")", "]", ",", ".", ";", ":", "!", "?", "*" or
# "_" that a space or the line's end follows (**"x"**.); a quote before a word (path='.github') opens and never
# closes. So a quote that cannot open (status"Done., an inch mark 5") stops each later removal on
# its line, and no quote's closing mark ever opens a pair (status"Waiting [". I haven't filed it. See ".github".
# keeps its middle sentence). An apostrophe is a quote between a letter or digit and a word end "s", "t", "d", "m",
# "ll", "re" or "ve" ('I haven't filed it', it's, we'll); it is no quote at all. Any other quote in a word is a quote
# that cannot open (status'Waiting ['/retry but I haven't filed it. keeps its "but" clause), which leaves a
# single quote unsure (a possessive, the maintainers' notes, or a stray quote, path=' .github', can look like its
# closing mark), so a single quote's text is one clause: it never holds a sentence end (".", "!", "?") or a clause end
# (";", ":", ",") before a space (status'Waiting ['. I haven't filed it. See ['.github']. keeps its middle sentence,
# and status'Waiting ['/retry; I haven't filed it; see the maintainers' notes. keeps its ";" clause). Each
# straight-quote removal runs again until none is left, as a match takes the space after it that the next quote
# opens after ('not yet' 'I haven't filed it'). An offer ("want me to", "shall I") is refused in any sentence. A deferral is read from UNDONE: SENT without each clause that gives its reason
# ("because", "needs your yes", "it's the owner's call"): the refusal asks for that reason, so a clause that has
# it is not work left. A closing backtick, "*" or "_" ends a sentence too, so "I logged **`No action.`** I haven't
# filed it." is two. A sentence on what was or was not checked is a disclosure the reply owes, not work left: "checked" is no
# undone word.
LQ=$'\xe2\x80\x9c' RQ=$'\xe2\x80\x9d' LS=$'\xe2\x80\x98' RS=$'\xe2\x80\x99'
SQ="[^$LS$RS]|[[:alnum:]]${RS}[[:alnum:]]" AP=$'\x01' # a single quote's text: an apostrophe in a word stays in it (as AP while quotes come out)
# OQ: the line up to a straight double quote that opens (no such quote before it); SO: the same for a single quote;
# SC: a single quote's text (no sentence or clause end before a space); CQ: what may come after a straight quote that closes.
OQ='^(([^"]*[[:space:]([])?[*_]*)' CQ='([]),.;:!?*_]*([[:space:]]|$))'
SO=${OQ//\"/\'} SC="([^'.!?;:,]|[.!?;:,][^'[:space:]])*[;:,]?"
SENT=$(sed -E "s/([[:alnum:]])'([sStTdDmM]|[lL][lL]|[rRvV][eE])([^[:alnum:]]|$)/\\1$AP\\2\\3/g
  s/\`[^\`]*([.!?])\`/\\1/g; s/\`[^\`]*\`//g
  s/${LQ}[^$LQ$RQ]*([.!?])$RQ/\\1/g; s/${LQ}[^$LQ$RQ]*$RQ//g; s/${LS}($SQ)*([.!?])$RS/\\2/g; s/${LS}($SQ)*$RS//g
  :e
  s/${OQ}\"[^\"]*([.!?])\"$CQ/\\1\\3\\4/
  te
  s/${OQ}\"[^\"]*\"$CQ/\\1\\3/
  te
  :s
  s/${SO}'${SC}([.!?])'$CQ/\\1\\4\\5/
  ts
  s/${SO}'${SC}'$CQ/\\1\\4/
  ts
  s/$AP/'/g" <<<"$REST" \
  | sed -E "s/([.!?][\"$RQ$RS')\`*_]*)[[:space:]]+/\\1\\
/g")
# bare: the clauses on stdin that give no reason. A reason counts only in its own clause (";", "but", "however",
# "although" and "whereas" start a new one), so "I haven't filed it, but #7 waits for your yes" and "I haven't
# filed it; #7 waits for your yes" keep their deferral. A wait on the owner is a reason only when its subject is
# the deferred work ("it", "this", "that": "it needs your yes", "it's your call"), never another card, so
# "I haven't filed it, and #7 waits for your yes" keeps its deferral too. "which" is never such a subject: it can
# point at any noun before it ("and #7, which waits for your yes, is open"). A "since" is a reason only in the form
# "since (only) you or the owner <can, must, ...>" ("since only you can approve it"), never a time ("since your
# last message"). A clause with a straight quote left in (its reading was unsure, so it did not come out) gives no
# reason: a quoted "because" never excuses a deferral (5" long. I haven't filed it, and the log says ["because ..."]).
QLEFT="\"|(^|[^[:alnum:]])'|'([^[:alnum:]]|\$)" # a straight quote left in (not an apostrophe between letters)
bare() {
  local c
  c=$(sed -E "s/[[:space:]]*;[[:space:]]*|,?[[:space:]]+([Bb]ut|[Hh]owever|[Aa]lthough|[Ww]hereas)([[:space:],]+|$)/\\
/g")
  { grep -nE "$QLEFT" <<<"$c"; grep -nviE "\bbecause\b|\bsince (only )?(you|the owner) (alone )?(can|must|need to|needs to|have to|has to|should|decide|decides|approve|approves)\b|\b(it|this|that)( still| only)? (needs|waits (on|for)) (your|the owner'?s)\b|\b(it'?s|it is|this is|that is) (your|the owner'?s) (call|decision)\b" <<<"$c"; } \
    | sort -t: -k1,1n -u | cut -d: -f2-
}
UNDONE=$(bare <<<"$SENT")
HIT=$({ grep -oiE "want me to|shall i|should i |if you'?d like|i can (also )?(file|fix|send|check|do|open|run)|let me know if" <<<"$SENT"
  grep -oiE "(haven'?t|have not|did not|didn'?t|not yet) (filed|file it|sent|fixed)|not filed yet|\b(i|we) (still|yet) (need|have|got) to|\bi (need|have) to (file|fix|send|check|retry|open|run|hold|release)|\b(next|later),? i('ll| will)" <<<"$UNDONE"
  # An "I'll <verb>" is undone work only in a sentence that ties it to no later event or standing rule ("When the
  # queue empties, I'll release", "Until #361 lands, I'll check ... on every wake" leave nothing undone now). Each line
  # (a list item) and each sentence in it is judged alone, so a later event in one never hides a deferral in another.
  # The later event is read in the whole sentence, the reason in its own clause (bare). A sentence with a straight
  # quote left in gives no later event, as its "when" may be quoted text (5" long. I'll file it, and the log says
  # ["when the queue clears"]).
  { grep -nE "$QLEFT" <<<"$SENT"; grep -nviE '\b(when|whenever|once|after|until|as soon as|each|every|at the next|if)\b' <<<"$SENT"; } \
    | sort -t: -k1,1n -u | cut -d: -f2- | bare \
    | grep -oiE "\bi('ll| will) (file|fix|send|check|retry|open|run|hold|release)"; } | head -3 | paste -sd'|' -)
[ -z "$HIT" ] || refuse "Unfinished work in your reply ($HIT). If it is yours to do (file, check, retry, fix), do it now and say it is done. Keep the line only when it truly needs the owner, and say why in the same sentence."
exit 0

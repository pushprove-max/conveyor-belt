# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh retry <issue | card id>`: a blocked card's issue queued again, or a blocked main-red fix card, Tests
# page card or land-branch card of issue 0 by its card id (retry(), lib/issues.sh), sourced by conveyor.sh. `retry <issue | card id> --fresh` drops the card's or issue's kept work first (moved
# to a dated folder under the state folder): its next card builds from nothing (a card of a branch, a land-branch card or
# a split part landed by hand: from its branch's tip, refused when the branch is gone). `retry <issue> --usd <dollars>`
# raises the issue's limit (its parent's for a filed slice) and gives a blocked card back. `retry <umbrella>` of a split
# into cards with no GitHub issue gives back each of its slices that is blocked, shut or gone from the queue
# (umbrellaback(), lib/partwait.sh). A card blocked on the owner's question is given back only with a decision kept
# since it blocked, or with `--no-decision` (ownerdecided(), below). A card blocked on filing after landing runs
# that step again and ends landed without another build (refiling(), below).
. "$HERE/lib/prompts.sh" || exit 1
# What health() reads (the test-slot pool), for the stuck cards whose own process is alive (stuckalive(), below).
. "$HERE/lib/slots.sh" || exit 1
. "$HERE/lib/views.sh" || exit 1
. "$HERE/lib/issues.sh" || exit 1
. "$HERE/lib/pick.sh" || exit 1
# What block() and gonewt() need, to end a card stuck in flight first (unstick(), lib/stuck.sh).
. "$HERE/lib/session.sh" || exit 1
. "$HERE/lib/review.sh" || exit 1
. "$HERE/lib/testrun.sh" || exit 1
. "$HERE/lib/claim.sh" || exit 1
. "$HERE/lib/push.sh" || exit 1
. "$HERE/lib/followups.sh" || exit 1
. "$HERE/lib/control.sh" || exit 1
# The rule Lint check (lintrule()), which retry() reads of a card stopped for its lint policy change.
. "$HERE/lib/lint.sh" || exit 1
. "$HERE/lib/run.sh" || exit 1
. "$HERE/lib/machine.sh" || exit 1
. "$HERE/lib/install.sh" || exit 1
# The record of the cards with no GitHub issue, which a land-branch card given back joins (branchback(), lib/lane.sh).
. "$HERE/lib/testaction.sh" || exit 1
. "$HERE/lib/lane.sh" || exit 1
# The filed list's reader (askedfiled()), for refiling() below.
. "$HERE/lib/decision.sh" || exit 1
# The filing step of a card that landed (landfile(), landfail(), lib/cardland.sh), which refileup() below runs again, and
# the issue a card was built on (cardissueof()); the self-heals list that landfile()'s capheals() writes at the follow-up
# depth cap (capown(), healscap()).
. "$HERE/lib/card.sh" && . "$HERE/lib/heals.sh" || exit 1
# --usd <dollars>: the issue's raised dollar limit, a whole number from 1 to 100000 (the range of cardusd), of an issue
# named by its number of up to 9 digits (the keys ctlcheck(), lib/control.sh, reads: a longer one would make the control
# record unreadable); USDRAISE holds it for retryagain(), FRESH the --fresh of the other form, and NODECISION its
# --no-decision (ownerdecided(), below), each given once at most, in either order.
USDRAISE='' FRESH='' NODECISION='' OWNERLAND='' NOTESARG='' NOTESFILE='' NOTESPATCH='' NOTESIDEM=''
trap 'rm -f "${NOTESFILE:-}" "${SAIDFILE:-}"' EXIT
if [ "${3:-}" = --land ]; then
  [ $# = 3 ] && [[ $2 =~ ^([1-9][0-9]{0,8}|c[0-9]{8}T[0-9]{6}-[A-Za-z0-9._-]+-0)$ ]] \
    || { echo "usage: conveyor.sh retry <issue | card id> --land" >&2; exit 2; }
  OWNERLAND=1
elif [ "${3:-}" = --usd ]; then
  [ $# = 4 ] && [[ $2 =~ ^[1-9][0-9]{0,8}$ ]] && [[ $4 =~ ^[1-9][0-9]{0,5}$ ]] && [ "$4" -le 100000 ] \
    || { echo "usage: conveyor.sh retry <issue> --usd <dollars>; the issue is its number (up to 9 digits), and the dollars a whole number from 1 to 100000; nothing changed" >&2; exit 2; }
  USDRAISE=$4
else
  argok=1; [[ ${2:-} =~ ^([0-9]+|c[0-9]{8}T[0-9]{6}-[A-Za-z0-9._-]+-0)$ ]] || argok=''
  ai=3
  while [ "$ai" -le $# ]; do
    o=${!ai}
    case $o in
      --fresh) [ -z "$FRESH" ] || argok=''; FRESH=fresh ;;
      --no-decision) [ -z "$NODECISION" ] || argok=''; NODECISION=1 ;;
      --notes)
        ai=$((ai + 1))
        if [ -z "$NOTESARG" ] && [ "$ai" -le $# ] && [ "${!ai}" = - ]; then NOTESARG=1; else argok=''; fi ;;
      --patch)
        ai=$((ai + 1))
        if [ -z "$NOTESPATCH" ] && [ "$ai" -le $# ] && [[ ${!ai} =~ ^[0-9a-f]{40,64}$ ]]; then NOTESPATCH=${!ai}; else argok=''; fi ;;
      *) argok='' ;;
    esac
    ai=$((ai + 1))
  done
  # --fresh drops the patch that --patch names, so only notes with no patch go with it (the Foreman's question's answer
  # "start over with an instruction", foremanstep() in lib/foremanfirst.sh).
  if [ -n "$NOTESPATCH" ] && { [ -z "$NOTESARG" ] || [ -n "$FRESH" ]; }; then
    echo "usage: conveyor.sh retry <issue | card id> --notes - [--patch <sha>]; --notes cannot be combined with --land, --patch requires --notes -, and --patch cannot be combined with --fresh, which drops the patch; nothing changed" >&2
    exit 2
  fi
  [ -n "$argok" ] || { echo "usage: conveyor.sh retry <issue | card id> [--fresh] [--no-decision] [--notes - [--patch <sha>]] | retry <issue | card id> --land | retry <issue> --usd <dollars>; a card id is the one of a main-red fix card, a Tests page card, a land-branch card or another card with no GitHub issue (a Foreman order, a review follow-up, a release fix card, a split part)" >&2; exit 2; }
  if [ -n "$NOTESARG" ]; then
    NOTESFILE=$(mktemp) || { echo "conveyor: a temporary file could not be made; nothing changed" >&2; exit 1; }
    python3 -S -c '
import sys
cap = 65536
data = sys.stdin.buffer.read(cap + 1)
if not data:
    sys.stderr.write("conveyor: --notes - received empty input; nothing changed\n")
    sys.exit(2)
if len(data) > cap:
    sys.stderr.write(f"conveyor: --notes - input exceeds {cap} bytes; nothing changed\n")
    sys.exit(2)
with open(sys.argv[1], "wb") as f:
    f.write(data)
' "$NOTESFILE" || exit 2
    # A payload that is no JSON is refused where it is read (retrynotes_check(), lib/retrynotes.sh).
    [ -z "$FRESH" ] || ! jq -e '(.patch? // "") != ""' "$NOTESFILE" >/dev/null 2>&1 \
      || { echo "conveyor: the notes name a kept patch, which --fresh drops: leave patch out; nothing changed" >&2; exit 2; }
  fi
fi
# A card whose last blocked line's reason (after its "<step>: ") starts with ASKSOWNER or NEEDSOWNER (lib/records.sh):
# its session changed nothing and asks the owner, or waits for the owner's decision. Given back with no decision kept
# since, its next card asks the same again. Prints {card, time} of that blocked line, or nothing when the last blocked
# line of <issue | card id> is another (a card that asked through ASKFILE options, lib/decision.sh, among them) or
# there is none; fails when the records cannot be read. A card id that has no lines and names an entry of TACARDS
# whose card is another is read by that card, as retry() gives back that one.
ownerblock() { # <issue | card id>
  local l e
  if [[ $1 =~ ^[0-9]+$ ]]; then l=$(stdb ask issue cards "$1" && endedrecs | jq -c --argjson n "$1" 'select(.issue == $n)') || return 1
  else
    l=$(stdb ask card "$1" && endedrecs | jq -c --arg n "$1" 'select(.card == $n)') || return 1
    if [ -z "$l" ] && [ -e "$TACARDS" ]; then
      e=$(tcentry "$1" "$(jq -c '.cards | arrays' "$TACARDS")" | jq -r '.card | strings') || return 1
      [ -z "$e" ] || [ "$e" = "$1" ] || { ownerblock "$e"; return; }
    fi
  fi
  jq -cs --arg a "$ASKSOWNER" --arg n "$NEEDSOWNER" "$OWNERQ" <<<"$l"
}
# The {card, time} of the last blocked line of the lines read, when it is the owner's question's (ownerblock()).
OWNERQ='[.[] | objects | select(.step == "blocked")] | last
  | select(. != null and (.reason | strings | (index(": ") // -2) as $i | .[$i + 2:] | startswith($a) or startswith($n))) | {card, time}'
# The {card, time} of <issue>'s card blocked on the owner's question (ownerblock()) that a retry gave back already
# (its lines in the retried records), when the issue has no line of its own since; nothing else. Fails when the records
# cannot be read. An engine before ASKHELD gave such a card back on a Foreman's retry and left the question's hold.
ownerback() { # <issue>
  local l
  l=$(stdb ask issue cards "$1" && endedrecs | jq -c --argjson n "$1" 'select(.issue == $n)') || return 1
  [ -z "$l" ] || return 0
  l=$(stdb ask issue retried "$1") || return 1
  jq -cs --arg a "$ASKSOWNER" --arg n "$NEEDSOWNER" "$OWNERQ" <<<"$l"
}
# The jq filter of a body's sections under a heading written by hand, `## Owner decision` or `## Owner decisions` (any
# case, a colon after it too), each up to the next heading of level 1 or 2, a JSON array of their texts ([] with none). Its
# input is the body as unfenced() marks it (lib/issueform.sh, the one fence reader): a line of a fenced code block
# (\001 or \002 before it) is no heading, and is kept as text without its mark. Bug: a heading in a fenced example was
# read as the owner's answer, and a heading line in a fenced example in the answer cut it.
OWNSECJQ='split("\n") as $l
  | [range(0; $l | length) | select($l[.] | test("^##[ \t]+owner decisions?[ \t]*:?[ \t]*$"; "i")) as $i | $l[$i + 1:]
    | (first(range(0; length) as $j | select(.[$j] | test("^#{1,2}[ \t]")) | $j) // length) as $e
    | .[:$e] | map(sub("^[\u0001\u0002]"; "")) | join("\n") | sub("^\\s+"; "") | sub("\\s+$"; "") | select(. != "")]'
# The owner's answer in an issue's body, of <its versions> (relv(), RELVJQ in lib/relfix.sh: oldest first) and <the
# owner's logins>, a JSON array of {at, text, body: true}: each section OWNSECJQ reads in the body as it is now, with
# the time and author of the oldest version of the run of versions up to now that each hold a section of that same
# text: the one that wrote it. A section is left out when a login not the owner's wrote it, or its run reaches a deleted
# version or one the fence reader refuses (who wrote it is then not known); [] with none. Bugs: the body's last editor
# was taken for the section's author, so another login's section the owner only fixed a typo in became the owner's
# decision; and all sections were read as one text, credited to the author of the newest change to any of them, so
# another login's section became the owner's decision when the owner added one after it, and the owner's was dropped
# when another login added one after it. A body now that names an owner decision (any case) and that the fence reader
# refuses fails, printing `refused: <the reader's refusal, which names the line>`. The body's text goes to jq on its
# input, never as an argument: the process list shows arguments to other local accounts.
ownbodysec() { # <versions json> <logins json>
  local n i t m s run=''
  n=$(jq length <<<"$1") || return 1
  for ((i = n - 1; i >= 0; i--)); do
    s=null
    if t=$(jq -er --argjson i "$i" '.[$i].text | strings' <<<"$1"); then
      if m=$(unfenced 0 "" "$t" 1); then s=$(jq -Rsc "$OWNSECJQ" <<<"$m") || return 1
      elif [ "$i" = $((n - 1)) ] && grep -qi 'owner decision' <<<"$t"; then printf 'refused: %s\n' "$(unfenced 0 "" "$t")"; return 1; fi
    fi
    # run: [{text, by, at, ver, pos, open}], each section of the body now with the author, time, place in the history
    # (ver) and place among its sections (pos) of the oldest version so far that holds it; open while each version back
    # to this one holds it. A version of no known sections ends each run and leaves its author unknown ("").
    run=$(printf '%s\n' "${run:-null}" "$s" "$1" | jq -cn --argjson i "$i" 'input as $r | input as $s | input as $v
      | if $r == null then [$s // [] | to_entries[] | {text: .value, by: ($v[$i].by // ""), at: $v[$i].at, ver: $i, pos: .key, open: true}]
        else $r | map(.text as $x | if .open | not then . elif $s != null and ($x | IN($s[])) then .by = ($v[$i].by // "") | .at = $v[$i].at | .ver = $i | .pos = ($s | index($x))
          else .open = false | if $s == null then .by = "" else . end end) end') || return 1
    jq -e 'any(.[]; .open)' >/dev/null <<<"$run" || break
  done
  # In the order the owner wrote them: by the place in the history of the version that wrote each, then by its place in
  # that version; never by time, the label only (bugs: sections the owner wrote in one edit kept the order of the body
  # now, which another login could change; and of two edits in one second, the older answer came last).
  jq -c --argjson w "$2" 'sort_by(.ver, .pos) | map(select(.by != "" and (.by | IN($w[]))) | {at, text, body: true})' <<<"${run:-[]}"
}
# What the owner said on <issue>, {at, edited, said}: at, the times of the owner's edits of its body and of the owner's
# comments on it, as GitHub gives them; edited, the times of those edits alone; said, [{at, text}], each such comment's
# time and text, then the owner's answers in the body (ownbodysec() above), with body true and the time of the version
# that wrote each (when the body was never edited, the time the issue was opened: bug, an answer in the body as opened
# was dated at the retry, so it came after the owner's later comment that corrects it). When ownbodysec() refuses the
# body: refused, its refusal. Fails when GitHub cannot be read. The owner is the
# account gh is signed in as (GitHub's viewer, the one the
# Foreman answers with: in an organization's repository the owner login is the organization's), the repository's owner
# or a login of the pack's owners (PACKOWNERS), and a comment of the OWNER association. The engine's own block comment ("**Blocked: ", blockcomment(),
# lib/push.sh), which the same account can post, is no decision. Read before the lock: a GitHub call can take as long
# as the network does.
ownersaid() { # <issue>
  local h c w v b r=null
  names && h=$(relhist "$1") && c=$(gh_run --timeout 60 issue view "$1" --json comments) || return 1
  w=$(jq -c --argjson ow "${PACKOWNERS:-[]}" "$OWNCOMMENTS"'ownwho($ow)' <<<"$h") \
    && v=$(jq -c --arg k "i$1" "$RELVJQ"'.data.repository[$k]? as $i | relv($i) // []
      | map(if .at == "" then .at = ($i.createdAt | if type == "string" then . else error("no createdAt") end) else . end)' <<<"$h") || return 1
  if b=$(ownbodysec "$v" "$w"); then :; elif [[ $b == refused:* ]]; then r=$(printf %s "${b#refused: }" | jq -Rs .) && b='[]' || return 1; else return 1; fi
  # The history, the comments and the body's answer go to jq on its input, never as arguments: the process list shows
  # arguments to other local accounts, and a private issue's text is not theirs to read.
  printf '%s\n' "$h" "$c" "$b" "$r" | jq -cen --argjson who "$w" --arg k "i$1" "$OWNCOMMENTS"'input as $h | input as $c | input as $b | input as $r
    | ($c | owncomments($who)) as $cm
    | [($h.data.repository[$k].userContentEdits.nodes? // [])[] | select(.editor.login? | IN($who[])) | .editedAt | strings] as $ed
    | {at: ($ed + [$cm[].at]), edited: $ed, said: ([$cm[] | select(.text | test("\\S"))] + $b)}
    + if $r != null then {refused: $r} else {} end'
}
# The owner's answers that <card> of <issue>, blocked on the owner's question at <time>, goes on with, kept on the
# blocked line that retry() moves (SAIDCARD, SAIDFILE: MOVETAG, lib/issues.sh) or saidback() marks, for the next card's
# brief (saidbody(), lib/lane.sh): each comment since the block, and the body's sections of the owner's decision, each
# dated by the version that wrote it (OWNERSAID). A body the fence reader refuses (refused, ownbodysec()) keeps nothing
# from the body. When the owner edited that body since the block, the answer may be there: its line is named, status 1,
# and nothing changes; else the owner's comments since go on (bug: a body the owner never touched since the block
# refused a valid answer in a comment).
saidkeep() { # <issue> <card> <time>
  local d
  d=$(jq -r --arg t "$3" 'select(any(.edited[]; . > $t)) | .refused // empty' <<<"$OWNERSAID") \
    || { echo "conveyor: the owner's answers on issue #$1 could not be read; nothing changed" >&2; return 1; }
  [ -z "$d" ] || { echo "conveyor: card $2 of issue #$1 waits for the owner's decision, and the fence reader cannot read the body of issue #$1 ($d), so an owner decision in it could not be kept for its next card; nothing changed: change that line, then retry, or give it back with no decision with \`conveyor.sh retry $1 --no-decision\`" >&2; return 1; }
  # shellcheck disable=SC2034 # SAIDCARD is read by retry()'s MOVETAG (lib/issues.sh)
  SAIDCARD=$2; jq -c --arg t "$3" '[.said[] | select(.body == true or .at > $t) | {at, text}]' <<<"$OWNERSAID" > "$SAIDFILE" \
    || { echo "conveyor: the owner's answers on issue #$1 could not be kept for its next card; nothing changed" >&2; return 1; }
}
# Under the lock: the owner's answers to the question of <card> of <issue>, which an engine before ASKHELD gave back
# already with none kept (askheld(): back), kept as ownerSaid on its blocked line in the retried records, as retry()
# keeps them on a line it moves (saidkeep()). Its line is rewritten under the lock the snapshot's copy takes, as
# moveout() (lib/issues.sh) writes the retried records; a line with ownerSaid already is left. Fails, saying why, when
# a record cannot be read or written: nothing changed then. Bug: the hold was released with no answer kept, so the
# next card's brief had none and asked the same again.
saidback() { # <issue> <card>
  local t w
  t=$(ownerback "$1" | jq -r --arg c "$2" 'select(.card == $c) | .time') && [ -n "$t" ] \
    || { echo "conveyor: the card records of #$1 could not be read; nothing changed" >&2; return 1; }
  saidkeep "$1" "$2" "$t" || return 1
  ( flock 5 || exit 1; stdb ask -o "$STATE.said" lines retried \
    && jq -Rr --arg c "$2" --arg t "$t" --slurpfile sd "$SAIDFILE" '(fromjson? // null) as $o
      | if ($o | type) == "object" and $o.card == $c and $o.step == "blocked" and $o.time == $t and $o.ownerSaid == null
        and ($sd[0] // []) != [] then $o + {ownerSaid: $sd[0]} | tojson else . end' "$STATE.said" > "$STATE.said.new" \
    && stdb rewrite retried sync < "$STATE.said.new" ) 5>>"$STATE.checked.lock"; w=$?
  rm -f "$STATE.said" "$STATE.said.new"
  [ "$w" = 0 ] || { echo "conveyor: the owner's answers on issue #$1 could not be kept on card $2's line in $RETRIED; nothing changed" >&2; return 1; }
}
# Under the lock: retry of a card blocked on the owner's question (ownerblock()) goes on only with a decision kept after
# that block: of a GitHub issue, an edit of its body or a comment of the owner since (OWNERSAID, read before the lock);
# of a card with no GitHub issue, a decision under the DECIDEHEAD of its entry's body in TACARDS, or of its main-red
# entry's decided in MAINRED, of a later time (decide, carddecide(), lib/testcardact.sh). With none: exit 2 and a line
# naming the way to keep one, and --no-decision; 1 when a record cannot be read. Nothing changes then.
ownerdecided() { # <issue | card id>
  local b c t d
  b=$(ownerblock "$1") || { echo "conveyor: the card records of $1 could not be read; nothing changed" >&2; return 1; }
  [ -n "$b" ] || return 0
  c=$(jq -r .card <<<"$b"); t=$(jq -r .time <<<"$b")
  if [[ $1 =~ ^[0-9]+$ ]]; then
    [ "$OWNERSAID" != unread ] || { echo "conveyor: card $c of issue #$1 waits for the owner's decision, and issue #$1 could not be read on GitHub to find one given since it blocked at $t; nothing changed: try again, or give it back with no decision with \`conveyor.sh retry $1 --no-decision\`" >&2; return 1; }
    if jq -e --arg t "$t" 'any(.at[]; . > $t)' <<<"$OWNERSAID" >/dev/null; then saidkeep "$1" "$c" "$t"; return; fi
    echo "conveyor: card $c of issue #$1 waits for the owner's decision, and no edit of the issue's body and no comment of the owner on it came after it blocked at $t: answer in issue #$1, or keep the answer with \`conveyor.sh decide $c <decision>\`, then retry, or give it back with no decision with \`conveyor.sh retry $1 --no-decision\`; nothing changed" >&2
    return 2
  fi
  d=$( { jq -r --arg c "$c" 'first(.reds[]? | select(.card == $c) | .decided | strings) // empty' "$MAINRED" 2>/dev/null
    [ ! -e "$TACARDS" ] || tcentry "$c" "$(jq -c '.cards | arrays' "$TACARDS")" | jq -r '.body? | strings'; } ) \
    || { echo "conveyor: the record of the cards with no GitHub issue could not be read; nothing changed" >&2; return 1; }
  ! jq -Rse --arg h "$DECIDEHEAD" --arg p "$DECIDEAT" --arg t "$t" 'split("\n") | index([$h]) as $i
    | $i != null and any(.[$i:][]; startswith($p) and .[($p | length):] > $t)' <<<"$d" >/dev/null || return 0
  echo "conveyor: card $c waits for the owner's decision, and none was kept on it after it blocked at $t: keep it with \`conveyor.sh decide $c <decision>\`, then retry, or give it back with no decision with \`conveyor.sh retry $1 --no-decision\`; nothing changed" >&2
  return 2
}
# The check before a raise, which writes nothing: refused when the issue's cards have spent <dollars> or more, or when
# what they spent is not known: then no card of it could go on. What they spent is spent()'s issue total (live and
# given-back lines) with the lines of archived cards too: an archived card that was shut is given back by retry(), and
# its cost counts. The archive run keeps a moved card's end lines in the ended list (endedrecs(), lib/records.sh) and
# all its lines, its build, fix and rebase lines too, in cards-YYYY-MM.jsonl.gz and retried-YYYY-MM.jsonl.gz
# (archrecs(), lib/records.sh; archwrite(), lib/archive.sh). A line of the archive files is read from them; its copy
# (the same card, step and time) in the ended list, or in the retried file once retry() moved it there, is not read
# again. An archive file that cannot be read leaves the spend not known, and gzip's error before the refusal names it. Bugs: the archived card's spend was left
# out, so a raise below it was kept; then its build lines, which go to the archive files alone, were still left out.
# A failed session of a card not yet blocked keeps what it spent in <worktree>.spent alone, which block() puts on the
# card's blocked line (lib/push.sh) when unstick() ends the card: it counts as that line, dated now. One that holds no
# single JSON object (a write cut short) leaves the spend not known, and the refusal names it. Bugs: the check
# before unstick() left it out, so unstick() blocked the card and the check under the lock refused the raise; then a
# partial object counted as no spend, block() dropped it as null, and the raise was kept. A card with its blocked line
# has that spend on the line: a .spent still beside it (block() takes it away only after the line is written, and the
# loop stopped in between) is not counted again.
usdcheck() { # <issue> <dollars>
  local l s f c parts live
  local mine='select(.repo == $repo and ((.issue | IN($p.issues[])) or (.issue == 0 and (.card | IN($p.cards[])))))'
  parts=$(usdparts "$1") && live=$(usdlines "$parts") && l=$(endedrecs) && l+=$'\n'$live \
    && for c in $(jq -rs 'group_by(.card)[] | select(all(.step != "blocked")) | .[0].card' <<<"$live"); do
      [ ! -e "$CARDS/$c.spent" ] || l+=$'\n'$(jq -ces --arg c "$c" --argjson n "$1" --arg repo "$REPO" \
        'if length == 1 and (.[0] | type) == "object" then {card: $c, issue: $n, repo: $repo, step: "blocked", time: (now | todate), spent: .[0]} else error end' "$CARDS/$c.spent" 2>/dev/null) \
        || { echo "conveyor: what card $c spent is not known: $CARDS/$c.spent does not hold one JSON object (a write cut short?), so the raise cannot be checked; nothing changed" >&2; return 1; }
    done \
    && s=$(jq -Rcs --argjson p "$parts" --arg repo "$REPO" --slurpfile a <(set -o pipefail
      { archrecs && for f in "$ARCHIVE"/retried-[0-9][0-9][0-9][0-9]-[0-9][0-9].jsonl.gz; do [ ! -e "$f" ] || gzip -dc -- "$f" || exit 1; done; } \
        | jq -cR --argjson p "$parts" --arg repo "$REPO" "fromjson? | objects | $mine" || echo '"unreadable"') \
      "$ARCHLESS if \$a | any(type != \"object\") then error(\"an archive file cannot be read\") else
        [split(\"\n\")[] | fromjson? | objects | $mine] | archless(\$a) + \$a | $SPENTSTEPS end" <<<"$l" \
      | stepsusd | jq -er 'numbers | (. * 100 | round) / 100') \
    || { echo "conveyor: what the cards of issue #$1 spent is not known (the cost of one of its steps is not known, or its lines could not be read), so the raise cannot be checked; nothing changed" >&2; return 1; }
  jq -en --argjson s "$s" --argjson u "$2" '$u > $s' >/dev/null \
    || { echo "conveyor: the cards of issue #$1 spent $(jq -rn --argjson s "$s" "$USDFMT"'$s | usd') already, so a dollar limit of \$$2 lets none of them go on: give more than that; nothing changed" >&2; return 1; }
}
# Restore only this issue on failure. Other control settings can change during the give-back.
usdraise() { # <issue> <dollars or null to remove>
  local c new
  c=$(ctl) && new=$(jq -c --arg n "$1" --argjson u "$2" '
    if $u != null then .usdraise[$n] = $u
    else del(.usdraise[$n]) | if .usdraise == {} then del(.usdraise) else . end end' <<<"$c") && ctlput "$c" "$new"
}
# After review-retry gives an issue back once, a second review block goes to the owner in Needs you, even with auto on.
# Only the legacy review-land path checks these conditions under the lock.
# Auto must be on (scope full) with the standing kind review-retry on; the issue's last blocked card is blocked by
# its review after review-retry gave the issue back, and no retry by review-land came since (reviewlanded()); its
# reason has no missing approval mark, P0, reserved word or profile item (landable(), lib/views.sh); its issue
# is under the follow-up depth cap, as at the cap its finding could not be filed (fudepth(), lib/fufile.sh: RLDEPTH,
# read from GitHub before the lock); and the owner gave its decision (needsask()'s blocked-<card>) in the ledger RLLED
# no answer: that answer is theirs, never overridden; that open decision is then closed (below). Not a fresh retry,
# which drops the kept patch. Its next card lands the kept patch (resumeplan(), lib/card.sh). Prints why not and fails,
# or prints the id of the decision it closed, or nothing.
landable() { # <issue> [fresh]
  local c r_ rows='[]'
  [[ $1 =~ ^[0-9]+$ ]] && [ -z "${2:-}" ] || { echo "a retry by review-land takes an issue number, and no --fresh"; return 1; }
  automode "$ST/auto/mode.json" | jq -e '.scope == "full"' >/dev/null && standingon review-retry \
    || { echo "auto is not on (scope full) with the standing kind review-retry on, so review-land does not land issue #$1"; return 1; }
  heldlist r_ || { echo "the pack's auto.reserved or the owner's profile could not be read"; return 1; }
  c=$({ stdb ask issue cards "$1" && stdb ask issue retried "$1"; } | jq -rs --argjson n "$1" --arg rb "$REVIEWBLOCK" --argjson r "$r_" "$REVIEWAGAIN"'retrylines([]) as $all
    | select(reviewretried($n; $all) != null and (reviewlanded($n; $all) | not))
    | [.[] | select(.issue == $n and .step == "blocked" and .retriedAt == null)] | last | select(. != null and (.reason | strings | test($rb)))
    | if .reason | approvalblock then "approval" else "\(.card)\t\(landable($r; $rb))" end') || { echo "the card records of issue #$1 could not be read"; return 1; }
  [ "$c" != approval ] || { echo "a visible change is not approved"; return 1; }
  [ -n "$c" ] || { echo "issue #$1 has no card blocked by its review after review-retry gave it back once, or review-land already gave it back once to land"; return 1; }
  [ "${c#*$'\t'}" = true ] || { echo "the block reason of card ${c%%$'\t'*} names a P0, or a word of auto.reserved or an item of the owner's profile"; return 1; }
  c=${c%%$'\t'*}
  [[ $RLDEPTH =~ ^[0-9]+$ ]] || { echo "the follow-up depth of issue #$1 could not be read"; return 1; }
  [ "$RLDEPTH" -lt "$MAX_DEPTH" ] || { echo "issue #$1 is a follow-up at the depth cap of $MAX_DEPTH, so the finding of card $c could not be filed"; return 1; }
  [ ! -e "$RLLED" ] || rows=$(CONVEYOR_MAIN=$MAIN bash "$HERE/../.claude/scripts/decision.sh" list) || { echo "the decision ledger $RLLED could not be read"; return 1; }
  ! jq -e --arg id "blocked-$c" 'any(.[]; .id == $id and (.answer // "") != "")' <<<"$rows" >/dev/null \
    || { echo "the owner answered decision blocked-$c, so the engine takes that answer"; return 1; }
  # The open decision is answered RLCLOSED before the card is given back: decision.sh answer writes one answer only, so
  # the owner's answer, when it came first, refuses this retry, and when it comes after, is refused. Bug: the decision
  # stayed open, and needsask() takes no step for an answer to a card no longer blocked, so the card landed over the
  # owner's "Leave it held". Prints the decision's id for retryagain() to reopen if the retry then fails.
  jq -e --arg id "blocked-$c" 'any(.[]; .id == $id)' <<<"$rows" >/dev/null || return 0
  r_=$(CONVEYOR_MAIN=$MAIN bash "$HERE/../.claude/scripts/decision.sh" answer "blocked-$c" "$RLCLOSED" 2>&1 >/dev/null) \
    || { echo "decision blocked-$c could not be closed (the owner may have answered it): ${r_//$'\n'/ }"; return 1; }
  echo "blocked-$c"
}
# Under the lock: "<card> TAB <how> TAB <where>" for the card blocked on the owner's question of held <issue>
# (ownerblock()) whose question holds it, or nothing. <how>: note when ASKHELD notes the hold as that card's (askhold(),
# lib/control.sh); old when, with no note at all, an engine before ASKHELD held it: its Held entry in MOVED
# (movedhold(), lib/control.sh), not left since, is dated from the card's block to ASKOLDSEC after it, as ownerwait()
# held it then. <where>: live, or back when that old engine's Foreman retry gave the card back already and left the
# hold (ownerback()): then only with an answer of the owner after its block (OWNERSAID), as ownerdecided() asks of a
# live card. Fails, saying why, when a record cannot be read. Bug (#2723): a Foreman's retry after the owner's answer
# left the question's hold, so the card never started; and so for a hold made before ASKHELD came in, and for one whose
# card a Foreman's retry on that engine gave back. An owner's hold that engine made on top of the question's changed
# nothing on disk, so it is released too.
ASKOLDSEC=600
askheld() { # <issue>
  local b c k o g=live
  b=$(ownerblock "$1") && k=$(askheldby "$1") && { [ -n "$b" ] || [ "$k" != null ] || { b=$(ownerback "$1") && g=back; }; } \
    && c=$(jq -r '.card // empty' <<<"$b") \
    || { echo "conveyor: the card records of #$1 or $ASKHELD could not be read; nothing changed" >&2; return 1; }
  [ -n "$c" ] || return 0
  [ "$g" = live ] || { [ "$OWNERSAID" != unread ] && jq -e --arg t "$(jq -r .time <<<"$b")" 'any(.at[]; . > $t)' <<<"$OWNERSAID" >/dev/null; } || return 0
  if [ "$k" = null ]; then
    o=$(movedread | jq -r --arg k "$1" --arg t "$(jq -r .time <<<"$b")" --argjson w "$ASKOLDSEC" '.[$k]
      | if type == "object" and .col == "held" and .left == null and .at != null then (.at | fromdate) - ($t | fromdate) else null end
      | if . != null and . >= 0 and . <= $w then "old" else "" end') \
      || { echo "conveyor: $MOVED, or the time of card $c's block, could not be read as dates; nothing changed" >&2; return 1; }
    [ -z "$o" ] || printf '%s\told\t%s\n' "$c" "$g"
  elif [ "$k" = "$(jq -cn --arg c "$c" '$c')" ]; then printf '%s\tnote\tlive\n' "$c"; fi
}
# Under the lock: <issue>'s released entry, which an engine before ASKHELD took out when its card's question held the
# issue (an old hold: askheld()), put back as the owner's release wrote it (relsums(), lib/control.sh): the sum of the
# body kept in RELBODIES then, dated when that body was kept. Bug: the release of such a hold left no entry beside the
# kept body, so the next card's relbody() (lib/pick.sh) refused the issue the owner had said yes to. An issue with an
# entry, or with no kept body (the owner's own), is left as it is. Fails when the record cannot be read or written.
relback() { # <issue>
  local c new s m
  c=$(ctl) || return 1
  jq -e --arg k "$1" '.released[$k] == null' <<<"$c" >/dev/null && [ -e "$RELBODIES/$1.md" ] || return 0
  s=$(p_sha256 < "$RELBODIES/$1.md") && [ -n "$s" ] && read -r m _ < <(p_mtimes "$RELBODIES/$1.md") && [[ $m =~ ^[0-9]+$ ]] \
    && new=$(jq -c --arg k "$1" --arg s "$s" --argjson m "$m" '.released[$k] = {at: ($m | todate), sum: $s}' <<<"$c") && ctlput "$c" "$new"
}
# Whether <card id>, a card with no GitHub issue, is held in its entry of TACARDS (`control hold <card id>`,
# testcardact()) once retryagain() gave it back: a retry leaves that hold, so the card cannot be picked. Fails for an
# issue number, an entry not held, and a record not there or unread. Bug: its retry woke the loop with nothing to pick.
retryheld() { # <issue | card id>
  [[ ! $1 =~ ^[0-9]+$ ]] && [ -s "$TACARDS" ] \
    && tcentry "$1" "$(jq -c '.cards | arrays' "$TACARDS" 2> /dev/null)" | jq -e '.held == true' > /dev/null 2>&1
}
# Under the lock: a card of <issue | card id> blocked on filing after landing reads the list of held issues
# its FILE answers filed again (askedfiled(),
# lib/decision.sh): its filed line is written, as landfile() writes it, and its blocked line moves to the retried file,
# so the card ends landed, with no build and no second landing. A card whose landing left more to file (filing or
# leftover on its landed line) is 4 here, once the refusals below pass: its whole filing step runs again outside this
# lock (refileout()), as GitHub is asked. Not issue 0, which retry() refuses with the card
# ids to name. One with findings outside
# its change in <card>.outside, or in its kept folder once block() moved it there (capheals() of them never ran either),
# is refused, naming that file, as are --fresh and --usd for such a card: there is no card to give back. 2 when there is
# no such card; 1, the cause said, when the read fails again, the card or an option is refused or a write fails. A
# filed line of the same asked list that an earlier retry wrote (its blocked line not moved then) is not written again.
# Bug: retry gave such a card back to be built again, or, once it was pushed, refused it as landed, so it stayed
# blocked for good. Bug (#3242): one whose landing left follow-ups to file was refused as landed, its findings never filed.
refiling() { # <issue | card id>
  local l c n fa o f k
  [[ ! $1 =~ ^0+$ ]] || return 2
  l=$(refrecs "$1") || return 1
  IFS=$'\t' read -r c n f k < <(refound <<<"$l")
  [ -n "${c:-}" ] || return 2
  # landfinish failed before filing. Only the landing had the proof list for redpending.
  case $f in
    asked|file) ;;
    *) echo "conveyor: card $c: $f Retry cannot release those cases. The card stays blocked." >&2; return 1 ;;
  esac
  for o in "$CARDS/$c.outside" "$ST/kept/$c/$c.outside"; do
    [ ! -s "$o" ] || { echo "conveyor: card $c landed, but the findings outside its change in $o were not filed either, so retry does not end it; file them by hand, remove that file and retry it again; nothing changed" >&2; return 1; }
  done
  [ -z "$FRESH$USDRAISE$NOTESFILE" ] || { echo "conveyor: card $c landed and its filing failed, so there is no card to give back: --fresh, --usd and --notes do not apply; retry it without them; nothing changed" >&2; return 1; }
  [ "$f" != file ] || return 4
  fa=$(askedfiled "$c" "$n") || { echo "conveyor: card $c landed, and its filing step failed again: $fa; nothing changed" >&2; return 1; }
  [ "$fa" = '[]' ] || jq -se --arg c "$c" --argjson a "$fa" 'any(.[]; .card == $c and .step == "filed" and .asked == $a)' <<<"$l" > /dev/null 2>&1 \
    || { l=$(line "$c" "$n" filed ok "{\"asked\":$fa}") && append "$l"; } \
    || { echo "conveyor: card $c landed, but its filed line could not be written; nothing changed" >&2; return 1; }
  refmove "$c" "$(jq -r 'map(if type == "number" then "#\(.)" else . end) | join(", ")' <<<"$fa")"
}
# The card lines of <issue | card id>, for refiling() and refileout(); fails, the cause said, when they cannot be read.
refrecs() { # <issue | card id>
  if [[ $1 =~ ^[0-9]+$ ]]; then stdb ask issue cards "$1"; else stdb ask card "$1"; fi \
    || { echo "conveyor: the card records of $1 could not be read; nothing changed" >&2; return 1; }
}
# For refiling() and refileout(): a push does not clear a filing block. For each card that landed once and is still
# blocked on filing, give its card, issue, the main-red release error or file when its landed line has filing or leftover (else
# asked) and its kept folder under the state folder (kept/<card> when its blocked line names none), tab-separated.
refound() {
  jq -rs --arg release "$REDRELEASEFAIL " 'map(select(.step | IN("landed", "closed", "blocked"))) | group_by(.card)[]
  | select((last | .step == "blocked" and .filing == true)
    and (map(select(.step == "landed")) | length == 1))
  | [.[0].card, (last | .issue), (if (last.reason // "" | startswith($release)) then last.reason
      elif any(.[]; .step == "landed" and (.filing == true or .leftover == true)) then "file" else "asked" end),
    (last | if (.kept | type) == "string" and .kept != "" then .kept else "kept/\(.card)" end)] | @tsv' | tail -n 1
}
# Under the lock: the blocked line of landed <card>, its filing run again, moves to the retried file, so it ends landed.
refmove() { # <card> <what its filed line names, or nothing>
  MOVETAG='if .retriedAt == null then . + {retriedAt: $at} + (if $by == "" then {} else {retriedBy: $by} end) else . end' \
    moveout '.card == $c and .step == "blocked"' --arg c "$1" --arg by "${RETRYREC:-${RETRYBY:-}}" \
    || { echo "conveyor: card $1 landed and its filed line is written, but its blocked line could not be moved to $RETRIED, so it is still blocked" >&2; return 1; }
  echo "conveyor: card $1 landed, and its filing step ran again${2:+, its filed line naming $2}: it ends landed, with no build and no second landing; its blocked line is in $RETRIED"
}
# After refiling()'s 4, outside the records' lock, as GitHub is asked: the card's filing step runs again (refileup()),
# then its blocked line moves out (refmove(), under the lock). It holds the card's block lock (<cards>/<card>.block, as
# gonewt() does, lib/gonewt.sh) from its read of the card's lines to its end, so a second retry of it waits and then
# finds its filed line, and files nothing twice. 1, the cause said, when the card is no longer blocked so, or a step
# fails; the card then stays blocked.
refileout() { # <issue | card id>
  local l c n f k bl='' fa rc=0
  l=$(refrecs "$1") || return 1
  IFS=$'\t' read -r c n f k < <(refound <<<"$l")
  [ -n "${c:-}" ] && { exec {bl}>>"$CARDS/$c.block" && flock "$bl"; } 2>/dev/null \
    && l=$(refrecs "$c") && IFS=$'\t' read -r c n f k < <(refound <<<"$l") && [ "${f:-}" = file ] \
    || { [ -z "$bl" ] || exec {bl}>&-; echo "conveyor: $1 has no landed card blocked on its filing now (another retry ended it, or its block lock could not be taken); nothing changed" >&2; return 1; }
  refileup "$c" "$n" "$ST/$k/$c" "$l" || rc=1
  if [ "$rc" = 0 ]; then
    fa=$(stdb ask card "$c" 2>/dev/null | jq -rs --arg c "$c" '[.[] | select(.card == $c and .step == "filed")] | last // {} | [(.followups // [])[], (.asked // [])[]]
      | map(if type == "number" then "#\(.)" else . end) | join(", ")' 2>/dev/null) || fa=''
    locked refmove "$c" "$fa" || rc=1
  fi
  exec {bl}>&-; return "$rc"
}
# For refileout(): the filing step of landed card <card> of <issue> whose landing left follow-ups or leftover findings
# to file, run again by landfile() (lib/cardland.sh) on its kept review (<kept>.review: block() moved it there) as the
# landing runs it. Below the follow-up depth cap of its issue, its findings are filed as follow-ups (fileup). At the cap,
# or with a depth that cannot be read, they go on the self-heals list (dec), as card() sorts them (isfu, lib/card.sh).
# Its issue is the one the card was built on: for a card with no GitHub issue, the record cardissueof() (lib/card.sh)
# reads for it (its entry in TACARDS, its branch, its main-red run): a branch's with the branch and tip of its picked
# line (cardbranch(), branchkepttip(), lib/lane.sh: a tip git no longer has is refused), against the picked base
# (the landing parent for older records without a base); else GitHub, read before the lock (GHISSUE).
# Follow-ups that an earlier try left open are withdrawn first, as
# revivefiling() (lib/gonewt.sh) withdraws them. A card with a filed line already (a retry whose blocked line was not
# moved) files nothing again. A failed filing withdraws what it filed and writes no second blocked line (REFILE,
# landfail()). Fails, the cause said, when the kept review or the issue cannot be read, or a step fails.
# shellcheck disable=SC2034 # its locals are landfile()'s inputs and outputs (lib/cardland.sh), read there by bash's dynamic scope
refileup() { # <card> <issue> <kept review, less .review> <the card's lines>
  local c=$1 n=$2 wt=$3 issue fileup='' dec='' res='' earlyend='' ended ups='' fe d br tip='' ls base REFILE=1 rland=''
  rland=$(jq -rs --arg c "$c" 'if any(.[]; .card == $c and .step == "landed" and .ownerLand == true) then "owner-land" else "" end' <<<"$4") || return 1
  ! jq -se --arg c "$c" 'any(.[]; .card == $c and .step == "filed")' <<<"$4" > /dev/null 2>&1 || return 0
  [ -s "$wt.review" ] || { echo "conveyor: card $c landed, but its kept review $wt.review is not there, so its findings cannot be filed; nothing changed" >&2; return 1; }
  # The pack's labels (names(), lib/prompts.sh) that followups() and testcardissue() read.
  names || { echo "conveyor: card $c landed, but the pack could not be read, so its findings cannot be filed; nothing changed" >&2; return 1; }
  if [ "$n" = 0 ]; then
    br=$(cardbranch "$4") ls=$(jq -rs '[.[] | select(.step == "landed")] | last | .sha // "" | strings' <<<"$4" 2>/dev/null)
    [ -z "$br" ] || testcardissue "$c" > /dev/null 2>&1 || { tip=$(branchkepttip "$c" "$4" "" 2>/dev/null) && git cat-file -e "$ls^{commit}" 2>/dev/null; } \
      || { echo "conveyor: card $c landed, but git no longer has the tip of branch $br that its picked line names, or the commit it landed, so the issue its follow-ups are filed under cannot be read; nothing changed" >&2; return 1; }
    base=$(jq -rs 'map(select(.step == "picked")) | first | .base // empty' <<<"$4") || return 1
    if [ -n "$tip" ] && [ -n "$base" ] && ! [[ $base =~ ^([0-9a-f]{40}|[0-9a-f]{64})$ ]]; then
      echo "conveyor: the picked line of card $c names base $base, which is no commit id; nothing changed" >&2; return 1
    fi
    issue=$(cardissueof "$c" 0 "$br" "$tip" "${base:-$ls^}" 2>/dev/null)
  else issue=${GHISSUE:-}; fi
  jq -e --argjson n "$n" 'objects | .number == $n' <<<"$issue" > /dev/null 2>&1 || {
    if [ "$n" = 0 ]; then echo "conveyor: card $c landed, but the record that stands in for its issue (its entry in $TACARDS, its branch or its main-red run), which its follow-ups are filed under, could not be read; nothing changed" >&2
    else echo "conveyor: card $c landed, but issue #$n, which its follow-ups are filed under, could not be read from GitHub; nothing changed: run \`conveyor.sh retry $n\` once GitHub answers" >&2; fi
    return 1; }
  { unfile "$n" "$wt.review" && unfile "$n" "$CARDS/$c.review"; } \
    || { echo "conveyor: card $c landed, but a follow-up that an earlier retry filed could not be withdrawn; nothing changed: retry it again once GitHub answers" >&2; return 1; }
  ended=$(jq -cs --arg c "$c" '[.[] | select(.card == $c and .step == "review")] | last // {} | if (.stop | type) == "string" then {stop, pass, rounds} else {} end' <<<"$4" 2>/dev/null) || ended='{}'
  if [ "$rland" = owner-land ] || { d=$(fudepth "$issue") && [ "$d" -lt "$MAX_DEPTH" ] 2>/dev/null; }; then fileup=1; else dec=$(tofile "$wt.review"); fi
  landfile || { echo "conveyor: card $c landed, and its filing step failed again: $REFILE; it stays blocked" >&2; return 1; }
  landgone "$n" "$c" || echo "conveyor: card $c: its attempts record could not be removed" >&2
}
# A held issue (setup holds every open one) would stay off the belt once its card is given back: the owner's retry
# releases it too, under the same lock, once the retry is done. A refused retry leaves the hold as it was. Its name is
# not again(): lib/donewhen.sh, which this command loads, has an again() that card.sh calls (tools/fnclash.sh).
retryagain() { # <issue | card id> [fresh]
  local held=false c u hs='' ab ah aw pl='' # hs: the issue is held and this retry leaves it held (below); pl: the pack's lock, for review-retry
  [[ ! $1 =~ ^[0-9]+$ ]] || held=$(ctl | jq -r --argjson n "$1" '.held | index($n) != null') \
    || { echo "conveyor: cannot read the control record; nothing changed" >&2; return 1; }
  # The standing review-retry's retry (RETRYBY review-retry) gives an issue back once (reviewretried(), lib/views.sh),
  # read here under the lock: the watcher picks its card from a snapshot that can be older than a review-retry the
  # engine ran (needsretry()), or the other way round, and would then give back a later card of the issue.
  # The card it was asked to give back (CONVEYOR_REVIEWRETRY holds its card id) already given back by review-retry: the
  # other of its two runners came first. Nothing failed, and the act is logged once, by that one: status 3, which both
  # read as done. Bug (#1601): it failed, and the watcher woke the Foreman with a failed retry of a card building again.
  # That card is found among all its issue's lines, as an owner's retry or a landed card after it drops it from
  # reviewretried(). And a card review-retry did not give back is retried only while it is blocked in the records and
  # not given back: retry() gives back every blocked card of the issue. Bug: a late review-retry of a card given back
  # before (its replacement landed, or the owner retried it) gave back a newer blocked card of the issue, logged with
  # the old card's id, or with none blocked failed and woke the Foreman. A card the owner shut (a closed line with
  # OWNSHUT after its blocked one, or a blocked line whose reason starts with it: shut(), lib/issues.sh) is refused too:
  # retry() counts it as blocked and gives it back. Bug: a stale review-retry undid the owner's `shut`.
  # A card with no GitHub issue (its card id, issue 0) is counted so by the cards of its part alone (retrykeys(),
  # jq/reviewretried.jq), as each retry gives the part a new card id. Its retry gives back that card alone, so an approval that
  # an earlier card of the part still waits for (land-branch took the part over: slicetake(), lib/lane.sh) does not stop it.
  # A card whose work a later card took over (replaced, jq/rows.jq, as health leaves it out) is not given back. Bug: the
  # block of a part's card before land-branch took the part over was retried, which spent the one retry of its card now.
  # The pack's lock (packlock(), lib/packread.sh) is held from here until the card's lines have moved, and the switch and
  # the words that wait for the owner (heldlist(), lib/standing.sh) are read under it for each card, as both runners read
  # them once, before a list of cards: what the owner turned off or reserved holds for each give-back after it. Lock
  # order: the records' lock, then the pack's. Bugs: the owner's `off`, `auto reserved add`, then `auto rulings` (the
  # profile's items, sent to this host) ended while a retry waited (for a snapshot's copy: moveout(), lib/issues.sh),
  # and the card went back all the same.
  if [ "$RETRYBY" = review-retry ]; then
    local n=0 what="the work of card $1" of='' by='a retry' tc=/dev/null mr=/dev/null res
    [[ ! $1 =~ ^[0-9]+$ ]] || { n=$1; what="issue #$1"; of=" of issue #$1" by=review-retry; }
    [ ! -e "$TACARDS" ] || tc=$TACARDS
    [ ! -e "$MAINRED" ] || mr=$MAINRED
    packlock pl || { echo "conveyor: the pack could not be locked, so card $CONVEYOR_REVIEWRETRY is not given back; nothing changed" >&2; return 1; }
    heldlist res || { echo "conveyor: the pack's auto.reserved or the owner's profile could not be read, so card $CONVEYOR_REVIEWRETRY is not given back; nothing changed" >&2; return 1; }
    c=$({ stdb ask issue cards "$n" | jq -c '. + {now: true}' && stdb ask issue retried "$n"; } | jq -rs --argjson n "$n" --argjson res "$res" --slurpfile tc "$tc" --slurpfile mr "$mr" --arg k "$CONVEYOR_REVIEWRETRY" --arg own "$OWNSHUT" "$REVIEWAGAIN$ROWDEFS"'
      def mine: .card == $k and .step == "blocked";
      retrykeys([]; $tc[0]) as $ks | ($n == 0) as $alone | (if $alone then $ks[$k] // $k else $n end) as $n | map(select(retrykey($ks) == $n))
      | [.[] | select(.now == true and (.card == $k or ($alone | not)) and .step == "blocked" and .retriedAt == null) | .reason | strings] as $why
      | if any(.[]; mine and .retriedBy == "review-retry" and (.retriedAt | type) == "string") then "gave\t\($k)"
      elif ($tc[0] + $mr[0] | replaced)[$k] != null then "replaced\t\($k)"
      elif any($why[]; approvalblock) then "approval"
      elif any($why[]; heldin($res)) then "held\t\([$why[] | heldnames($res)[]] | unique | join(", ") | gsub("\\s+"; " "))"
      elif any(.[]; .card == $k and .now == true and .retriedAt == null
        and (.step == "closed" and .reason == $own or .step == "blocked" and (.reason // "" | tostring | startswith($own)))) then "shut\t\($k)"
      else (partlines([]; $ks) as $all | reviewretried($n; $all) | .card // "") as $g
        | if $g != "" and $g != $k then "once\t\($g)" elif any(.[]; mine and .now == true and .retriedAt == null) then "" else "gone\t\($k)" end end') \
      || { echo "conveyor: the card records of $what could not be read; nothing changed" >&2; return 1; }
    case ${c%%$'\t'*} in
      approval) echo "conveyor: review-retry left $what for the owner: a visible change is not approved" >&2; return 1 ;;
      gave) echo "conveyor: review-retry already gave back card ${c#*$'\t'}$of; nothing changed" >&2; return 3 ;;
      replaced) echo "conveyor: a later card took over the work of card ${c#*$'\t'}$of, so review-retry does not give it back; nothing changed" >&2; return 1 ;;
      held) echo "conveyor: review-retry left $what for the owner: its block reason names ${c#*$'\t'}, which waits for the owner (auto.reserved or the owner's profile); nothing changed" >&2; return 1 ;;
      once) echo "conveyor: $by already gave $what back once (its card ${c#*$'\t'} was blocked by its review), and neither the owner's retry nor a landed card came after; nothing changed: it waits for the owner" >&2; return 1 ;;
      shut) echo "conveyor: the owner shut card ${c#*$'\t'}$of, so review-retry does not give it back; nothing changed: a retry by the owner or the Foreman does" >&2; return 1 ;;
      gone) echo "conveyor: card ${c#*$'\t'}$of is not blocked now (it was given back${of:+, or is not a card of the issue}), so review-retry gives back no other card; nothing changed" >&2; return 1 ;;
    esac
    standingon review-retry || { echo "conveyor: the standing kind review-retry is not on in the pack (auto.standing), so card $CONVEYOR_REVIEWRETRY is not given back; nothing changed: it waits for the owner" >&2; return 1; }
  fi
  # The retry of an approval or the Board's Decline (yescards(), lib/needsask.sh; CONVEYOR_RETRYYES, the card answered) goes on only while that
  # card still waits for the yes (yeswaits(), lib/views.sh), read here under the lock. Bug: the approval line's write
  # lets the lock go when gh ends, a `shut` waiting for it then closed the card, and this retry, which counts a card
  # the owner shut as blocked, gave it back: an approval undid the owner's shut.
  if [ -n "${CONVEYOR_RETRYYES:-}" ]; then
    yeswaits "$CONVEYOR_RETRYYES"; case $? in
      0) ;;
      1) echo "conveyor: card $CONVEYOR_RETRYYES no longer waits for your yes (shut, given back or landed since your answer was written); nothing changed" >&2; return 1 ;;
      *) echo "conveyor: the records of card $CONVEYOR_RETRYYES could not be read; nothing changed" >&2; return 1 ;;
    esac
  fi
  # ab: the card whose question holds the issue (askheld(), above), when the owner's decision on it is read below
  # (ownerdecided(): not --no-decision): this retry releases that hold too, whoever asks it. Read before landable()
  # closes a decision, so its failure changes nothing. ah: how askheld() knew the hold (old: an engine before ASKHELD
  # made it, and took out the released entry); aw: back when that engine's Foreman retry gave the card back already.
  ab='' ah='' aw=''
  if [ "$held" = true ] && [ "$RETRYBY" != owner ] && [ -z "$NODECISION" ]; then ab=$(askheld "$1") || return 1; IFS=$'\t' read -r ab ah aw <<<"$ab"; fi
  [ "$held" != true ] || [ "$RETRYBY" = owner ] || [ -n "$ab" ] || hs=1
  # landable() closes the card's decision before retry() moves the card's lines, so no answer of the owner is written
  # between the two (the Board's answer is refused as already answered). A retry that then fails reopens the decision,
  # so the card that stays blocked is asked again; one stopped first (a restart) leaves that to needsask() (rlreopen()).
  c=''
  if [ "$RETRYBY" = review-land ]; then
    c=$(landable "$@") || { echo "conveyor: $c; nothing changed: it waits for the owner" >&2; return 1; }
  fi
  # A card blocked on the owner's question goes back only with a decision kept since, or with --no-decision; --usd
  # too, as a card its dollar limit stopped has another reason (ownerblock()). Each slice umbrellaback() gives back is
  # checked so too. Bug: --usd, and the umbrella's retry of its slices, gave back such a card with no decision.
  [ -n "$NODECISION" ] || ownerdecided "$1" || return
  # The umbrella of a split into cards with no GitHub issue gives back its slices that did not land (umbrellaback(),
  # lib/partwait.sh): its own card closed when it split. A raise covers those slices too.
  # A card given back already (aw back) gets the owner's answers on its line first (saidback()). With --fresh it has
  # no line left for retry() to move, so it is refused before that write. Bug: saidback() wrote ownerSaid, then
  # retry() refused for no card and said nothing changed.
  [ "$aw" != back ] || [ -z "${2:-}" ] || { echo "conveyor: card $ab of issue #$1 was given back already, so --fresh has no card to give back; nothing changed: retry it without --fresh, which releases its hold" >&2; return 1; }
  # A stop or a partial give-back must leave the new limit for the next pick.
  local oldusd USDONLY='' USDONLYMSG='' fuback=''
  [ -z "$USDRAISE" ] || usdcheck "$USDISSUE" "$USDRAISE" || return 1
  [ "$aw" != back ] || { issuesdrop "[$1]" retry && saidback "$1" "$ab"; } || return 1
  if [ -n "$USDRAISE" ]; then
    oldusd=$(ctl | jq -r --arg n "$USDISSUE" '.usdraise[$n]') && usdraise "$USDISSUE" "$USDRAISE" \
      || { echo "conveyor: could not save the dollar limit of issue #$USDISSUE in the control record" >&2; return 1; }
  fi
  u=1; [ -n "$OWNERLAND$NOTESFILE" ] || [[ ! $1 =~ ^[0-9]+$ ]] || { umbrellaback "$@"; u=$?; }
  if [ "$u" = 1 ] && [ -n "$USDRAISE" ] && [[ $1 =~ ^[0-9]+$ ]] && [ "$aw" != back ]; then
    local _el _ee
    _el=$(stdb ask issue cards "$1" && endedrecs | jq -c --argjson n "$1" 'select(.issue == $n)') || _el=''
    _ee=$(retryends '.issue == $n' --argjson n "$1" <<<"$_el" 2>/dev/null) || _ee=''
    if [ "$_ee" = landed ]; then
      usdfulocal "$USDISSUE"; _ee=$?
      if [ "$_ee" != 1 ]; then u=$_ee; fuback=1; fi
    fi
  fi
  # A card given back already (aw back) has no line to move: its hold alone is released below. Bug: retry() refused it
  # as a held issue with no card, so the hold stayed for good.
  if [ "$aw" = back ]; then echo "conveyor: card $ab of issue #$1 was given back already; its old lines are in $RETRIED"
  elif { [ "$u" = 0 ] || { [ "$u" = 1 ] && HELDSTAYS=$hs retry "$@"; }; }; then :; else
    if [ -n "$USDRAISE" ]; then
      if [ "$u" = 3 ]; then echo "conveyor: only some slices went back. The dollar limit of issue #$USDISSUE stays at \$$USDRAISE" >&2
      elif usdraise "$USDISSUE" "$oldusd"; then echo "conveyor: give-back failed. Restored the previous dollar limit of issue #$USDISSUE" >&2
      else echo "conveyor: give-back failed and the control record could not restore the previous dollar limit of issue #$USDISSUE" >&2; fi
    fi
    [ -z "$c" ] || CONVEYOR_MAIN=$MAIN bash "$HERE/../.claude/scripts/decision.sh" reopen "$c" >/dev/null \
      || echo "conveyor: decision $c could not be reopened; reopen it with \`decision.sh reopen $c\`" >&2; return 1; fi
  [ -z "$pl" ] || exec {pl}>&- # a return before this ends the shell of `locked`, which frees the pack's lock too
  [ -z "$USDRAISE" ] || echo "conveyor: the dollar limit of issue #$USDISSUE is \$$USDRAISE (raised for this issue): each of its cards, and all of them together, may spend up to it"
  [ -z "$USDONLY" ] || { echo "conveyor: no card was given back. ${USDONLYMSG:-A card of issue #$1 is in the queue or on the belt}"; return 0; }
  [ -z "$NOTESIDEM" ] || return 0
  # A card given back of an issue not held can be picked now: the retry wakes the loop (wakeloop(), lib/control.sh),
  # its lines written. A held one wakes it only when its hold is released below (control()). Bug: the loop slept on.
  # A card with no GitHub issue held by its card id (retryheld()) wakes nothing either.
  [ "$held" = true ] || { retryheld "$1" || wakeloop; return 0; }
  # An umbrella whose slices umbrellaback() gave back stays held: its split holds it until each slice lands, is done
  # on main or has its current card shut by the owner (not a slice cut from a grown slice: umbrellas()), and
  # umbrellas() then closes and releases it (splitrefuse(), lib/control.sh, refuses the release). Bug: the retry gave
  # the slices back, then failed on that refusal of the umbrella's release.
  [ "$u" != 0 ] || [ -n "$fuback" ] || { echo "conveyor: #$1 stays held by its split until each of its slices lands, is done on main or has its current card shut by you (a slice cut from a grown slice must land)"; return 0; }
  [ -z "$fuback" ] || { echo "conveyor: issue #$1 stays held; the review follow-up was given back"; return 0; }
  # A retry by the Foreman, by review-retry (the watcher's and needsretry()'s), by legacy review-land or by auto
  # decide's answer to a decision (decision, needsask()) gives the card back and leaves the hold: only the owner's retry
  # releases an issue the owner held, dated in released as the owner's (control()). Bug: they released the hold, so
  # the loop picked an issue the owner never released. The hold of the card's question the owner answered (ab, above)
  # is the engine's: any retry releases it, logged as that retry's (CONVEYOR_RELEASEBY). An old one (ah old) gets back
  # the released entry it took out first (relback()).
  [ "$RETRYBY" = owner ] || [ -n "$ab" ] || { echo "conveyor: issue #$1 is held, and stays held: a retry by $RETRYBY does not release it; the owner releases it with \`conveyor.sh control release $1\`"; return 0; }
  [ "$ah" != old ] || relback "$1" || { echo "conveyor: issue #$1 is held, and the text you said yes to could not be dated again in the control record; release it with \`conveyor.sh control release $1\`" >&2; return 1; }
  CONVEYOR_RELEASEBY=${ab:+$RETRYBY} control release "$1" >/dev/null || { echo "conveyor: issue #$1 is held; release it with \`conveyor.sh control release $1\`" >&2; return 1; }
  echo "conveyor: issue #$1 was held${ab:+ for the question of card $ab, which the owner answered}; it is released, so the loop picks it again"
}
# A card whose last line is its picked line names no process (its worktree line, which does, comes later): it runs
# only as a card of the loop (cardrun(), lib/run.sh), whose process and cards hold the run lock ($STATE.run). It ended
# at its pick, its process gone, when nothing holds that lock, or when the loop's list of its cards (SAYS, turnsay(),
# lib/run.sh) was written in a later second than the picked line and leaves it out. A list with no cards (sayself(),
# a loop that has not reported its first count yet) or of that second, or a lock and list that cannot be read, leave it running.
# A land-branch card (its picked line names a branch: landbranch(), lib/lane.sh) runs in its own command, and is left.
# Bug (#2731): such a card was open for good, and retry said its process ran, though none did.
pickgone() { # <card>
  local t m
  t=$(stdb ask card "$1" 2>/dev/null | jq -rs --arg c "$1" 'map(objects | select(.card == $c and .step != "push")) | last
    | select(. != null and .step == "picked" and (.branch | type) != "string") | .time | fromdate? // empty' 2>/dev/null) && [ -n "$t" ] || return 1
  ! ( flock -n 9 ) 9>>"$STATE.run" 2>/dev/null || return 0
  jq -e --arg c "$1" '(.cards | type) == "array" and (.cards | index($c) == null)' "$SAYS" >/dev/null 2>&1 \
    && read -r m _ < <(p_mtimes "$SAYS") && [[ $m =~ ^[0-9]+$ ]] && [ "$m" -gt "$t" ]
}
PICKGONE='pick: its process was gone after its pick, before its first step, and no line said why'
# An issue's card stuck in flight (its process gone or stopped, or no process of its step for the pack's stuck) is ended first,
# blocked with its work kept, outside the lock (unstick(), lib/stuck.sh): retry then takes it as a blocked card. So is one
# that ended at its pick (pickgone(), above), as endcard() ends a card whose process is gone. A raise is checked first
# (usdcheck(), which writes nothing; again under the lock): one refused ends no card. It is checked again in unstick(),
# once the stuck cards' processes can write no more spend to <card>.spent, before it ends one. Bugs: a refused raise
# blocked a stuck card, then said nothing changed; then so did one whose worker wrote its .spent after the first check.
if [ -n "$USDRAISE" ]; then
  # Retry the requested issue, but check and raise the limit its sessions read.
  USDISSUE=$(splitroot "$2") \
    || { echo "conveyor: could not read the split records for issue #$2; nothing changed" >&2; exit 1; }
  usdcheck "$USDISSUE" "$USDRAISE" || exit 1
fi
if [ -z "$OWNERLAND" ] && [[ $2 =~ ^[0-9]+$ ]]; then
  if [ -n "$USDRAISE" ]; then unstick "$2" usdcheck "$USDISSUE" "$USDRAISE" || exit 1; else unstick "$2"; fi
  for pc in $(stdb ask issue cards "$2" 2>/dev/null | jq -r '.card' 2>/dev/null | sort -u); do
    ! pickgone "$pc" || ! endcard "$pc" "$2" "" pick "$PICKGONE" || echo "conveyor: card $pc ended at its pick: no line came after its picked line, and no process of it runs; it is blocked"
  done
fi
# The open cards of <issue | card id> that health lists as stuck while their own process is alive (its stuck entry's
# alive, with shut true), "<card> TAB <pid>" a line: retry() refuses such a card naming `conveyor.sh shut <card>`, the
# step that ends it, after which retry takes it. A card shut leaves open (alive.shut false: aliveshut(), lib/views.sh),
# or one health does not list, is refused as before. Read before the lock, and only when one of them has its own process
# running (stuckcard()). Health reads every record and nothing of GitHub: no issue (ISSUESJSON) and a feed folder that
# says signed out (GITHUB, as `watch` gives one), so it neither waits on GitHub (ghreach()) nor writes the landing pull
# request's record (prsync()) before a refusal that changes nothing.
stuckalive() { # <issue | card id>
  local c k='' how f
  [ -n "${NAMED:-}" ] || names || return 0
  if [[ $1 =~ ^[0-9]+$ ]]; then c=$(stdb ask issue cards "$1" 2>/dev/null | jq -r '.card' 2>/dev/null | sort -u); else c=$1; fi
  for c in $c; do read -r _ _ how < <(stuckcard "$c" any) && [ "$how" = running ] && k+=$c$'\n'; done
  [ -n "$k" ] || return 0
  f=$(mktemp -d) && echo false > "$f/gh" && echo 'retry reads health with no GitHub' > "$f/ghwhy" || { rm -rf "${f:-}"; return 0; }
  ( whole && GITHUB=$f ISSUESJSON=null health ) 2>/dev/null | jq -r --arg k "$k" '($k | split("\n") | map(select(. != ""))) as $k
    | .stuck[]? | objects | select((.card | IN($k[])) and (.alive.pid | type) == "number" and .alive.shut == true) | "\(.card)\t\(.alive.pid)"' 2>/dev/null
  rm -rf "$f"; return 0
}
# The open cards of <issue | card id> whose own process runs in a step that `conveyor.sh shut` leaves open (shutends(),
# lib/stuck.sh: its land step, its filing of follow-ups or slices), "<card> TAB <step>" a line: retry() refuses such a
# card naming no shut, as that shut would end nothing. Bug: retry told the operator to run `conveyor.sh shut <issue>`
# for a card filing its follow-ups. Read before the lock, as stuckalive() is.
shutleaves() { # <issue | card id>
  local c s how
  [ -n "${NAMED:-}" ] || names || return 0
  if [[ $1 =~ ^[0-9]+$ ]]; then c=$(stdb ask issue cards "$1" 2>/dev/null | jq -r '.card' 2>/dev/null | sort -u); else c=$1; fi
  for c in $c; do read -r _ s how < <(stuckcard "$c" any) && [ "$how" = running ] && ! shutends "$c" "$s" >/dev/null 2>&1 && printf '%s\t%s\n' "$c" "$s"; done
  return 0
}
# shellcheck disable=SC2034 # read by retry() in lib/issues.sh
STUCKALIVE=$(stuckalive "$2") SHUTLEAVES=$(shutleaves "$2")
# Who runs this retry, kept as the blocked line's retriedBy (retry(), lib/issues.sh): review-retry for the standing
# review-retry's (CONVEYOR_REVIEWRETRY, the card id it gives back: the watcher's, over ssh too, and needsretry()'s);
# review-land for the legacy CONVEYOR_REVIEWLAND flag; CONVEYOR_RETRYBY when set
# (needsask()'s answer to a decision, lib/needsask.sh; a Foreman's command, foreman/lib.sh ask()). Else the owner's
# (the command line, the Board's Retry and Fix): only the owner's own retry lets review-retry give the issue back once
# more (REVIEWAGAIN, lib/views.sh). The Board clears CONVEYOR_FOREMAN for owner actions.
if [ -n "${CONVEYOR_REVIEWRETRY:-}" ]; then RETRYBY=review-retry; elif [ -n "${CONVEYOR_REVIEWLAND:-}" ]; then RETRYBY=review-land; else RETRYBY=${CONVEYOR_RETRYBY:-owner}; fi
# The owner's answer to a card waiting for their yes (CONVEYOR_RETRYYES: the Board's Approve and Decline, the decision's
# "Approve and retry", yescards(), lib/needsask.sh) is kept as retriedBy yes (RETRYREC, read by retry(), lib/issues.sh),
# so it is no reset of review-retry's count; RETRYBY stays owner, so it still releases a hold as the owner's retry.
# Bug: it was kept as owner, and review-retry gave the issue back a second time.
# shellcheck disable=SC2034 # read by retry() in lib/issues.sh
if [ -n "${CONVEYOR_RETRYYES:-}" ] && [ "$RETRYBY" = owner ]; then RETRYREC=yes; else RETRYREC=$RETRYBY; fi
if [ -n "$OWNERLAND" ]; then
  [ "$RETRYREC" = owner ] || { echo "conveyor: only the owner can retry with --land" >&2; exit 1; }
  RETRYREC=owner-land
fi
# A retry by review-land reads its issue's follow-up depth from GitHub here, before the lock: every card's record
# writes wait on that lock, and a GitHub call can take as long as the network does. Bug: it ran under the lock.
RLDEPTH='' RLLED=${CONVEYOR_LEDGER:-$MAIN/.claude/metrics/decisions.jsonl}
[ "$RETRYBY" != review-land ] || [[ ! $2 =~ ^[0-9]+$ ]] || RLDEPTH=$(fudepth "$(gh_run issue view "$2" --json number,title,body,labels,milestone)") || RLDEPTH=''
# So is what the owner said on an issue whose card waits for the owner's decision (ownersaid(), ownerdecided()), or
# whose card a retry gave back with the question's hold left (ownerback(), askheld()): unread when it is not asked or
# cannot be read. SAIDFILE holds the answers ownerdecided() keeps for that card, SAIDCARD.
# shellcheck disable=SC2034 # SAIDCARD is read by retry()'s MOVETAG (lib/issues.sh)
OWNERSAID=unread SAIDCARD=''
SAIDFILE=$(mktemp) || { echo "conveyor: a temporary file could not be made; nothing changed" >&2; exit 1; }
[ -n "$NODECISION" ] || [[ ! $2 =~ ^[0-9]+$ ]] || [ -z "$(ownerblock "$2" 2>/dev/null; ownerback "$2" 2>/dev/null)" ] || OWNERSAID=$(ownersaid "$2" 2>/dev/null) || OWNERSAID=unread
# The two forms of a block for the owner's yes (yesforms(), the pack's owner.name), which retryagain() reads for an
# approval's retry (CONVEYOR_RETRYYES).
[ -z "${CONVEYOR_RETRYYES:-}" ] || { packget owner.name RYOWNER && yesforms "$RYOWNER"; } \
  || { echo "conveyor: the pack's owner.name could not be read; nothing changed" >&2; rm -f "$SAIDFILE"; exit 1; }
# The `Depends on:` line that holds the issue (cardbaddeps | badrule: DEPS, lib/prompts.sh), as the pick and the
# snapshot's held list name it (snapshot/upnext/): an empty one among them. Read of GitHub before the lock, and said on
# stderr before the retry, whatever the retry does: a card given back is not picked while that line stands. A refusal
# stays the last stderr line, the one the Board shows (dashboard_server_handler.py). Nothing when no such line holds
# it, or the issue cannot be read. Bug (#2731): retry named a card's process, not that line. A retry that succeeds says
# it again as its last stdout line, the one the Board shows then. Bug: the Board said the issue can be picked again.
GHISSUE=''; [[ ! $2 =~ ^[0-9]+$ ]] || GHISSUE=$(ghissue "$2" fresh 2>/dev/null) || GHISSUE=''
DEPSHOLD=$(jq -r "$DEPS"'cardbaddeps | badrule // empty' <<<"$GHISSUE" 2>/dev/null) || DEPSHOLD=''
[ -z "$DEPSHOLD" ] || echo "conveyor: issue #$2 waits on $DEPSHOLD; the pick does not take it while that line stands" >&2
# The labels of the parent issue of a split part that the retry puts back (partrestore(), lib/partwait.sh), read of
# GitHub here, before the lock, and of the issue read above for an umbrella: never under the lock (partlabels()).
# shellcheck disable=SC2034 # read by partrestore() (lib/partwait.sh)
PARTLABELS=$(partlabels "$2" "$GHISSUE")
# A landed card blocked on filing retries that step (refiling()). One
# whose landing left follow-ups to file runs its whole filing step again outside the lock (4: refileout()).
rc=2
[ -n "$OWNERLAND" ] || { locked refiling "$2"; rc=$?; }
[ "$rc" != 4 ] || { refileout "$2"; rc=$?; }
[ "$rc" != 2 ] || { locked retryagain "$2" ${FRESH:+fresh}; rc=$?; }
rm -f "$SAIDFILE"
[ "$rc" != 0 ] || [ -z "$DEPSHOLD" ] || echo "conveyor: issue #$2 waits on $DEPSHOLD; the pick does not take it while that line stands"
exit "$rc"

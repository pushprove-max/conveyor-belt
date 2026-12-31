# SPDX-License-Identifier: Apache-2.0
declare -F gh_run >/dev/null 2>&1 || . "${BASH_SOURCE[0]%/*}/tracker.sh" || return 1 # gh_run()
# The engine's needs-you items as open decisions in the owner's decision ledger (.claude/scripts/decision.sh), and the
# step an answer names, sourced by the loop (commands/run.sh). Four kinds: a card blocked with its work kept (needsask()),
# a card that waits on the owner's answer to its decision (askcards(), which needsask() runs), a card held for the
# owner's yes (yescards(), which needsask() runs too), and a held issue of the
# nightly whole test (needsmain(), below); and the auto pass that answers them while auto is on
# (needsauto(), at the end), with the standing review-retry (needsretry()) and, when the host file names a webhook,
# one notice for each card that waits for the owner (needsnotify(), below). The loop runs them as one job (needsjob()).
# needsask() skips unchanged records and decisions after a successful pass. The loop (`serve`) calls it once a minute, a job beside
# the cards. A `run` calls only askcards(), for its own cards (runasks(), below).
#   - Each card blocked with a kept patch (an issue's card, not one stopped for the owner's yes: yescards(), below) that
#     has no decision yet gets one, id `blocked-<card>`, once: its recommended option is NEEDSASK_RETRY, the others NEEDSASK_FRESH and
#     NEEDSASK_HELD. A card blocked by its review after review-retry gave its issue back (reviewretried(), lib/views.sh) is
#     asked as RRAGAIN (lib/standing.sh) says, with its kept patch and both block reasons, this one and the one
#     review-retry gave back: auto decide leaves that decision to the owner.
#   - An open decision whose card is no longer blocked with its kept patch (retried or shut by hand, or landed some other
#     way) is answered NEEDSASK_GONE: a closed decision names no step, so it is never taken later.
#   - A decision answered NEEDSASK_RETRY or NEEDSASK_FRESH whose card is still blocked has the step taken, as
#     `conveyor.sh retry <issue>` (with --fresh for the second) does; the card then leaves the blocked cards, so a
#     later pass takes no second step. NEEDSASK_HELD takes none. The retry is the owner's own (CONVEYOR_RETRYBY owner,
#     commands/retry.sh), which lets review-retry give the issue back once more and releases a held issue, only for an
#     answer decision.sh marked as the owner's (the Board's). Another answer (auto decide's, a Foreman's, or one that
#     names no one, to a question asked as RRAGAIN says too) is the engine's (decision): its retry leaves a held issue held,
#     but for the hold of its card's question once the owner answered it in the issue (askhold(), lib/control.sh).
#   - A decision answered RLCLOSED (lib/standing.sh) whose card is still blocked is reopened (rlreopen()): the retry by
#     review-land that closed it ended before it moved the card's lines, leaving the card blocked with no one asked.
#   - The Foreman gets each blocked card first (lib/foremanfirst.sh): while it has the card, the engine asks nothing, but
#     for the first question while auto is on, which auto decide takes or leaves; one it left is closed as
#     NEEDSASK_FOREMAN, and asked again once the Foreman no longer has the card. The Foreman's own question takes the
#     place of the engine's under the same id, on any blocked card, and foremanstep() runs the step of its answer. An
#     answer of the owner's own words to the engine's question goes to the Foreman (foremanback()).
# Test seam: CONVEYOR_LEDGER (decision.sh's).
. "${BASH_SOURCE[0]%/*}/foremanfirst.sh" || return 1 # NEEDSASK_*, askput()
# askcut <id> <text>: the text's first 300 characters, as the question of decision <id> to the owner gives it. auto
# decide holds a question that holds a word of the pack's auto.reserved or an item of the owner's profile (lib/standing.sh
# heldlist), so each such word or item of a longer text is named after the cut, where the cut would hide it; with the
# list unread, the whole text. The list can grow after the question is put (the owner's profile reaches a host later), so
# the whole text of a question that may be cut (300 characters or more) is kept first in $ST/auto/asked/<id>.txt
# (askkeep), where auto decide reads it; it fails, and gives no question, when that file cannot be written.
askcut() {
  local l w
  askkeep "$1" "$2" || return 1
  [ ${#2} -gt 300 ] || { printf %s "$2"; return 0; }
  heldlist l 2>/dev/null && w=$(jq -rRs --argjson l "$l" "$HELDIN"'heldnames($l) | join(", ")' <<<"$2" 2>/dev/null) || { printf %s "$2"; return 0; }
  printf %s "${2:0:300}${w:+ (it names: $w)}"
}
# askkeep <id> <text>: a text of 300 characters or more kept whole in $ST/auto/asked/<id>.txt. auto decide holds such a
# question while that file is not there, as its text cannot show whether it was cut, so one of exactly 300 is kept too.
# needsask() and needsmain() also run it for a decision already in the ledger, each pass before auto decide: one put by an
# engine that kept no whole text (before this file was kept) gets it there, so an item the profile holds past the cut
# still holds the decision. Written to a new file, then renamed: auto decide may read the file at the same time, and must
# never read it empty or in part.
askkeep() {
  [ ${#2} -ge 300 ] || return 0
  askput "$1.txt" "$2"
}
# askthis <id> <reason>: the block reason alone of a question asked as RRAGAIN says ("this block: <reason>; the block
# review-retry gave back: <reason>"), kept in $ST/auto/asked/<id>.this.txt, where auto decide reads it (bkey): when
# either reason quotes that separator, the question's text does not say where "this block:" ends.
askthis() { askput "$1.this.txt" "$2"; }
# recsboth <name> <name>: the card records into the first variable and the retried lines into the second, both read
# under a shared lock on $STATE.checked.lock, the lock a retry moves a card's lines under (moveout(), lib/issues.sh), as
# willcheck() reads them (lib/willcheck.sh): the move never falls between the two reads. The lock is freed before the
# caller reads them. Fails when either cannot be read. Bug: a review-retry between two reads left a card blocked in the
# records and retried in the retried file, and needsask() asked it as blocked by its review again, with its own block
# as the block review-retry gave back. Each read goes straight into its variable, the lock held by this shell (the
# group's fd 5) for both. Bug: the two were read as one text and split by bash pattern removal, whose time grows with
# the square of the text's length, so on large records each needs job (a fork of `serve`) spun on a core for good.
recsboth() {
  local -n rb_cs=$1 rb_old=$2
  # shellcheck disable=SC2034 # rb_cs and rb_old name the caller's variables (local -n)
  { flock -s 5 && rb_cs=$(stdb ask lines cards) && rb_old=$(stdb ask lines retried); } 5>>"$STATE.checked.lock"
}
# A job runs in a fresh fork. Keep the pre-read key only after a successful pass.
# Attempts to change a decision or retry a card require another look, even if
# the action failed before it could change the ledger or the records.
needsask() {
  local led=${CONVEYOR_LEDGER:-$MAIN/.claude/metrics/decisions.jsonl} key f=$ST/needsask.key needs_pending=0
  # Whether a Foreman runs counts too: it can start or stop with no change of a file.
  foremanstate || return 1
  key=$(p_filekeys "$STATE" "$RETRIED" "$led" "${led%.jsonl}.answeredby.jsonl" "$NOTES") && key+=$'\n'${FOREMANNOW%%,*} || return 1
  [ ! -f "$f" ] || [ "$key" != "$(<"$f")" ] || return 0
  needsaskpass || return 1
  [ "$needs_pending" = 0 ] || return 0
  printf '%s\n' "$key" > "$f.$BASHPID" && mv -f "$f.$BASHPID" "$f"
}
# autoleft <id>: whether auto mode is off, or a pass of auto decide left this open decision to the owner as it stands
# (its line in the log's .seen, hold() in commands/auto.sh).
autoleft() {
  local led=${CONVEYOR_LEDGER:-$MAIN/.claude/metrics/decisions.jsonl} log n
  log=$(automode "$ST/auto/mode.json" | jq -r .log) && [ -n "$log" ] || return 0
  n=$(jq -s --arg id "$1" 'map(select(.id == $id)) | length' "$led") || return 1
  grep -qxF -e "$1 $n" -e "$1 $n kept" -- "$log.seen" 2>/dev/null
}
needsaskpass() {
  local dec=$HERE/../.claude/scripts/decision.sh led=${CONVEYOR_LEDGER:-$MAIN/.claude/metrics/decisions.jsonl}
  local cs old candidates rows='[]' c n k r r1 e id ans asked by at opts q h lines row f
  local -A issue=() blocked=() fore=() # blocked: the issue of each blocked card; fore: a card the Foreman has or asks about
  # The cards blocked now: a card's last closing line is a blocked one, so a card retried (its lines moved to the
  # retried file), shut or landed is not here. Not a card of a main-red fix (issue 0), nor one stopped for the owner's yes,
  # nor one blocked to be shut for a privacy hit (PRIVSHUT, privshut()) or by a shut (OWNSHUT, ENGSHUT): this job can read it before the closed line, and nothing waits for the owner there.
  recsboth cs old || { echo "conveyor: the card records could not be read; no blocked card was put to the owner" >&2; return 1; }
  askcards "$cs" || needs_pending=1
  yescards "$cs" || needs_pending=1
  [ ! -e "$led" ] || rows=$(CONVEYOR_MAIN=$MAIN bash "$dec" list) || { echo "conveyor: the decision ledger $led could not be read" >&2; return 1; }
  candidates=$(jq -rs --arg yes "$YES" --arg lintyes "$LINTYES" --arg priv "$PRIVSHUT" --arg ownshut "$OWNSHUT" --arg engshut "$ENGSHUT" --arg rb "$REVIEWBLOCK" --slurpfile old <(printf '%s' "$old") "$REVIEWAGAIN$ROWDEFS"'retrylines($old) as $all
    | group_by(.card)[] | select(all(.step != "pushed"))
    | map(select(.step | IN("landed", "closed", "blocked"))) | last | select(. != null and .step == "blocked" and .issue > 0 and (.kept // "") != ""
      and ((.reason // "") | startswith($yes) or startswith($lintyes) | not) and (tobeshut([$priv, $ownshut, $engshut]) | not))
    | [.card, .issue, .kept, ((.reason // "") | gsub("\\s+"; " ")),
       (if (.reason // "" | test($rb)) then reviewretried(.issue; $all).reason // "" | gsub("\\s+"; " ") else "" end)] | join("\t")' <<<"$cs") || return 1
  # Every blocked card but one stopped for the owner's yes or to be shut: the Foreman can ask about any of them.
  lines=$(jq -rs --arg yes "$YES" --arg lintyes "$LINTYES" --arg priv "$PRIVSHUT" --argjson f "$FOREMANNOW" "$FOREMANJQ"'group_by(.card)[] | select(all(.step != "pushed"))
    | map(select(.step | IN("landed", "closed", "blocked"))) | last | select(. != null and .step == "blocked"
      and ((.reason // "") | startswith($yes) or startswith($lintyes) or startswith($priv) | not))
    | .issue as $n | {card, since: .time} | foremanhas($f) | "\(.card) \($n) \(if .foreman then "foreman" else "owner" end)"' <<<"$cs") || return 1
  while read -r c n k; do
    [ -n "$c" ] || continue
    blocked[$c]=$n
    # The Foreman's time runs out, or its session ends, with no change of a file this pass reads.
    [ "$k" != foreman ] || { fore[$c]=1; needs_pending=1; }
  done <<<"$lines"
  for f in "$ASKED"/blocked-*.back.json; do
    [ ! -e "$f" ] || { c=${f##*/blocked-}; c=${c%.back.json}; [ -n "${blocked[$c]+1}" ] || rm -f "$f"; }
  done
  while IFS=$'\t' read -r c n k r r1; do
    [ -n "$c" ] || continue
    [ -s "$ST/$k/$c.patch" ] && issue[$c]=$n || continue
    [ ! -e "$ASKED/blocked-$c.ask.json" ] || continue # the Foreman's question: its answer is read below
    row=$(jq -c --arg id "blocked-$c" 'first(.[] | select(.id == $id)) // null' <<<"$rows") || return 1
    if [ -n "${fore[$c]:-}" ]; then
      if [ "$row" = null ]; then
        # Auto mode gets the question first, and the Foreman the card it leaves.
        automode "$ST/auto/mode.json" >/dev/null || continue
      elif jq -e '.answer == null' <<<"$row" >/dev/null && autoleft "blocked-$c"; then
        e=$(foremandec answer "blocked-$c" "$NEEDSASK_FOREMAN" --asked-at "$(jq -r .askedAt <<<"$row")" --by engine 2>&1 >/dev/null) \
          && echo "conveyor: decision blocked-$c is closed: the Foreman has card $c (#$n)" >&2 \
          || echo "conveyor: decision blocked-$c could not be closed for the Foreman: ${e//$'\n'/ }" >&2
        continue
      fi
    fi
    # r1: the block review-retry gave back, when this card came after that retry: both reasons are asked. The row is
    # joined with tabs, not @tsv: the reasons hold no tab or line break (gsub below), and @tsv doubles each backslash.
    h="Card $c (#$n) is blocked with its work kept:"
    # The reason of this block alone is kept on each pass (askthis), for a question put before it was kept too.
    [ -z "$r1" ] || { h="Card $c (#$n) $RRAGAIN, its work kept in $ST/$k/$c.patch:"
      askthis "blocked-$c" "$r" || { needs_pending=1; echo "conveyor: the block reason of decision blocked-$c could not be kept in $ST/auto/asked" >&2; }
      r="this block: $r; the block review-retry gave back: $r1"; }
    # Asked once, but again when the Foreman had the card since, or the owner's answer, and has it no longer.
    if [ "$row" != null ] && { [ -n "${fore[$c]:-}" ] || ! jq -e --arg g "$NEEDSASK_FOREMAN" --argjson b "$(jq -c --arg c "$c" '.back[$c]' <<<"$FOREMANNOW")" \
      '.answer == $g or (.answer != null and .answeredAt == $b)' <<<"$row" >/dev/null; }; then
      askkeep "blocked-$c" "$r" || { needs_pending=1; echo "conveyor: the whole block reason of decision blocked-$c could not be kept in $ST/auto/asked" >&2; }
      continue
    fi
    # --reask: decision.sh refuses as a repeat a question like one answered in the last 24 hours (the issue's earlier
    # card, retried by hand): this card is a new one, and its id is the check that it is put once.
    needs_pending=1
    opts=$(jq -cn --arg a "$NEEDSASK_RETRY" --arg b "$NEEDSASK_FRESH" --arg c "$NEEDSASK_HELD" '[$a, $b, $c]')
    # The two reasons after a review-retry are asked whole, not cut (askcut()): card.sh names a new P0 before the
    # finding whose fix did not hold, so a cut can drop that finding. auto decide holds such a question whatever it holds.
    if [ -n "$r1" ]; then askkeep "blocked-$c" "$r" && q=$r; else q=$(askcut "blocked-$c" "$r"); fi \
      || { echo "conveyor: decision blocked-$c was not put to the owner: the whole block reason could not be kept in $ST/auto/asked" >&2; continue; }
    e=$(CONVEYOR_MAIN=$MAIN bash "$dec" add "blocked-$c" "$h $q. What should the engine do with it?" \
      "$NEEDSASK_RETRY" "conveyor engine: card $c blocked" --options "$opts" --reask "a new card, $c, is blocked" --prev "$row" 2>&1 >/dev/null) \
      && echo "conveyor: card $c (#$n) is blocked with its work kept: put to the owner as decision blocked-$c" >&2 \
      || echo "conveyor: decision blocked-$c could not be put to the owner: ${e//$'\n'/ }" >&2
  done <<<"$candidates"
  [ -e "$led" ] || return 0
  rows=$(CONVEYOR_MAIN=$MAIN bash "$dec" list) || { echo "conveyor: the decision ledger $led could not be read" >&2; return 1; }
  # Split on the unit separator, not on a tab: read joins tabs, so an empty answer would move the asking time into it.
  # by: owner for an answer decision.sh marked as the owner's (answer --by owner: the Board's), else decision. Only the
  # owner's retry releases a held issue (retryagain(), commands/retry.sh), but for the hold of a card's question the owner
  # answered in the issue (askhold(), lib/control.sh). Bugs: auto decide's answer released an issue the
  # owner held, and so did an answer that named no one to a question asked as RRAGAIN says (auto decide holds those,
  # but a Foreman can answer one).
  rows=$(askedby "$led" "$rows") && lines=$(jq -r '.[] | select(.id | startswith("blocked-"))
    | [.id, ((.answer // "") | gsub("[\r\n\u001f]+"; " ")), .askedAt, ._by, (.answeredAt // ""), (.question | gsub("[\r\n\u001f]+"; " "))] | join("\u001f")' <<<"$rows") \
    || { echo "conveyor: the decision ledger $led or its mark file could not be read; no blocked decision is read in this pass" >&2; return 1; }
  while IFS=$'\x1f' read -r id ans asked by at q; do
    [ -n "$id" ] || continue # no decision: the one empty line of an empty list
    c=${id#blocked-} f=$ASKED/$id.ask.json
    if [ -e "$f" ] && [ -n "${blocked[$c]+1}" ]; then
      [ -z "$ans" ] || { needs_pending=1; foremanstep "$c" "${blocked[$c]}" "$ans" "$by" "$at"; }
    elif [ -z "$ans" ] && [ -z "${issue[$c]:-}" ]; then
      needs_pending=1
      CONVEYOR_MAIN=$MAIN bash "$dec" answer "$id" "$NEEDSASK_GONE" --asked-at "$asked" >/dev/null 2>&1 \
        && { [ ! -e "$f" ] || foremanclear "$c"; } \
        && echo "conveyor: decision $id is closed: card $c is no longer blocked with its work kept" >&2
    elif [ -e "$f" ]; then foremanclear "$c"
    # An answer that went to the Foreman, kept with the time it was given, is taken: its words are never a choice here too.
    elif [ -n "$ans" ] && [ -n "${issue[$c]:-}" ] && [ "$(jq -r --arg c "$c" '.back[$c] // ""' <<<"$FOREMANNOW")" != "$at" ]; then
      foremansaid "$ans" "$by"
      case $FSAID in
        "$NEEDSASK_RETRY") needs_pending=1; echo "conveyor: decision $id is answered \"$ans\": retry ${issue[$c]}" >&2
          CONVEYOR_RETRYBY=$FSAIDBY bash "$HERE/conveyor.sh" retry "${issue[$c]}" < /dev/null ;;
        "$NEEDSASK_FRESH") needs_pending=1; echo "conveyor: decision $id is answered \"$ans\": retry ${issue[$c]} --fresh" >&2
          CONVEYOR_RETRYBY=$FSAIDBY bash "$HERE/conveyor.sh" retry "${issue[$c]}" --fresh < /dev/null ;;
        "$NEEDSASK_HELD") ;;
        *) if [ "$FSAIDBY:$ans" = "decision:$RLCLOSED" ]; then needs_pending=1; locked rlreopen "$id" "$c" "${issue[$c]}"
          elif ! foremanended; then needs_pending=1; foremanback "$c" "$ans" "$at" "$q"; fi ;; # the owner's own words
      esac
    fi
  done <<<"$lines"
  return 0
}
# askcards <card records> [<card ids, one a line>], in each pass of needsask(): a card whose build session asked the
# owner a decision and waits on it (askowner(), lib/decision.sh), its last line a decision step (the Board's
# needsYou.asks, lib/snapshot.sh). With card ids (a `run`'s, runasks()), only those cards' decisions are put and read.
#   - Each asking (the card and the time of its decision line) gets one decision, id `ask-<card>`, once: the card's
#     question, its options in order, and as its recommended option the one the session marked "(Recommended)" at its
#     end, as AskUserQuestion's picker marks one (recindex and unmarked, conveyor/guards/lib/decision-id.jq), the
#     marker cut from the options; with no marked option, "none", so auto decide leaves it to the owner. Each option
#     goes to the ledger as "<its number>. <its text>", each character the ledger refuses (a tab, a line break) made a
#     space, whole (askread()'s ASKOMAX leaves room for the number under the ledger's limit): so every question
#     askread() takes is put, with each option's full text, and each answer names one option,
#     even of two options that read the same once the marker is cut. An option over ASKOMAX characters, of a card
#     asked before askread() took ASKOMAX at most (it took 500, the ledger's limit), goes whole with no number. When
#     that makes two options the same (a long one reads as another's number and text), no option is numbered; when
#     that too makes two the same, only each option whose text another option has is numbered (one over ASKOMAX
#     characters cut to the ledger's limit, its end "…"), unless its numbered form is another option's text; when that
#     too makes two the same, all are numbered, each over ASKOMAX characters cut so: its number keeps it apart from
#     the others, so the ledger takes the decision. The card's second asking is
#     put under the same id again. The decision's source names the asking's time: the check that each asking is put
#     once. Only a decision with an id of a card's form and such a source is the engine's: a picker's `ask-<day>`
#     decision (decision-id.jq) is never read here.
#   - Answered with one of its options while the card still waits on that asking, the pass runs `conveyor.sh decide
#     <card> <option number> --asked <time>`, as the Board's button does, unless the card has an answer already. An
#     answer decision.sh did not mark as the owner's (auto decide's, a Foreman's) goes with CONVEYOR_DECIDEBY decision
#     (decideanswer(), lib/decision.sh), so a won't-fix close never says the owner chose it.
#     Answered with other text (the Board's answer field takes any), it is opened again: the card still waits.
#   - An open decision whose card no longer waits on that asking (answered on the Board, shut or blocked) is answered
#     NEEDSASK_ASKGONE.
# Test seam: CONVEYOR_LEDGER (decision.sh's).
NEEDSASK_ASKGONE='Closed: the card no longer waits on this decision'
askcards() {
  local dec=$HERE/../.claude/scripts/decision.sh led=${CONVEYOR_LEDGER:-$MAIN/.claude/metrics/decisions.jsonl}
  local candidates rows='[]' a c t e row id ans k by
  local -A at=()
  [ ! -e "$led" ] || rows=$(CONVEYOR_MAIN=$MAIN bash "$dec" list) || { echo "conveyor: the decision ledger $led could not be read; no card's decision was put to the owner" >&2; return 1; }
  candidates=$(jq -cs -L "$HERE/guards/lib" --argjson m "$ASKOMAX" 'include "decision-id";
    group_by(.card)[] | last | select(.step == "decision" and (.decision | type) == "object" and (.decision.options | type) == "array" and all(.decision.options[]; type == "string"))
    | (.decision.options | recindex) as $r
    | (.decision.options | unmarked | to_entries | map(.value |= gsub("[\\p{C}\\p{Z}]"; " "))) as $e
    | ($e | map(.value as $x | "\(.key + 1). " as $p | if ($x | length) <= $m then $p + $x else $p + $x[:$m - 1] + "…" end)) as $n
    | ($e | map(if (.value | length) > $m then .value else "\(.key + 1). \(.value)" end)) as $l
    | ($e | map(.value)) as $v
    | ($e | map(.value as $x | $n[.key] as $y
        | if ([$v[] | select(. == $x)] | length) > 1 and ($y | IN($v[]) | not) then $y else $x end)) as $d
    | (first($l, $v, $d | select((unique | length) == length)) // $n) as $o
    | {card, time, question: "Card \(.card) (#\(.issue)) asks: \(.decision.question)",
       default: (if $r == null then "none" else $o[$r] end), options: $o}' <<<"$1") || return 1
  while IFS= read -r a; do
    [ -n "$a" ] || continue
    c=$(jq -r .card <<<"$a") t=$(jq -r .time <<<"$a"); at[$c]=$t
    [ -z "${2:-}" ] || grep -qxF -- "$c" <<<"$2" || continue
    jq -e --arg id "ask-$c" --arg s "conveyor engine: card $c asked at $t" 'any(.[]; .id == $id and (.source == $s or (.source | startswith($s + ";"))))' <<<"$rows" >/dev/null && continue
    needs_pending=1
    e=$(CONVEYOR_MAIN=$MAIN bash "$dec" add "ask-$c" "$(jq -r .question <<<"$a")" "$(jq -r .default <<<"$a")" "conveyor engine: card $c asked at $t" \
      --options "$(jq -c .options <<<"$a")" --reask "card $c asked at $t" 2>&1 >/dev/null) \
      && echo "conveyor: card $c asks the owner a decision: put to the owner as decision ask-$c" >&2 \
      || echo "conveyor: decision ask-$c could not be put to the owner: ${e//$'\n'/ }" >&2
  done <<<"$candidates"
  [ -e "$led" ] || return 0
  rows=$(CONVEYOR_MAIN=$MAIN bash "$dec" list) || { echo "conveyor: the decision ledger $led could not be read; no card's decision is read in this pass" >&2; return 1; }
  rows=$(askedby "$led" "$rows") || { echo "conveyor: the decision ledger $led or its mark file could not be read; no card's decision is read in this pass" >&2; return 1; }
  candidates=$(jq -c --arg re "$CARDIDRE" '.[] | .id as $i | select(($i | startswith("ask-")) and ($i[4:] | test($re)) and (.source | startswith("conveyor engine: card " + $i[4:] + " asked at ")))' <<<"$rows") || return 1
  while IFS= read -r row; do
    [ -n "$row" ] || continue
    id=$(jq -r .id <<<"$row") ans=$(jq -r '.answer // ""' <<<"$row") by=$(jq -r ._by <<<"$row"); c=${id#ask-}
    [ -z "${2:-}" ] || grep -qxF -- "$c" <<<"$2" || continue
    if [ -n "${at[$c]:-}" ] && jq -e --arg s "conveyor engine: card $c asked at ${at[$c]}" '.source == $s or (.source | startswith($s + ";"))' <<<"$row" >/dev/null; then
      [ -n "$ans" ] && [ -e "$CARDS/$c/$ASKFILE" ] && [ ! -e "$CARDS/$c.decided" ] || continue
      k=$(jq -r --arg a "$ans" '.options // [] | index($a) // empty | . + 1' <<<"$row")
      needs_pending=1
      [ -n "$k" ] || {
        CONVEYOR_MAIN=$MAIN bash "$dec" reopen "$id" >/dev/null 2>&1 \
          && echo "conveyor: decision $id is open again: its answer \"$ans\" is none of its options, and card $c still waits" >&2 \
          || echo "conveyor: decision $id is answered \"$ans\", which is none of its options, and could not be opened again: card $c waits for the owner" >&2
        continue; }
      echo "conveyor: decision $id is answered \"$ans\": decide $c $k" >&2
      [ "$by" != owner ] || by=''
      CONVEYOR_DECIDEBY=$by bash "$HERE/conveyor.sh" decide "$c" "$k" --asked "${at[$c]}" < /dev/null >&2
    elif [ -z "$ans" ]; then
      needs_pending=1
      CONVEYOR_MAIN=$MAIN bash "$dec" answer "$id" "$NEEDSASK_ASKGONE" --asked-at "$(jq -r .askedAt <<<"$row")" >/dev/null 2>&1 \
        && echo "conveyor: decision $id is closed: card $c no longer waits on it" >&2
    fi
  done <<<"$candidates"
  return 0
}
# yescards <card records>, in each pass of needsask(): a card, of a GitHub issue or of none (issue 0), whose last
# closing line is its block for the owner's yes, to a lint policy change (LINTYES) or a visible change (YES), the cards
# the Board's Approve takes (control_script(), dashboard_server_control.py).
#   - Each such card with no decision yet gets one, id `yes-<card>`, once: its question names the kind first, "needs
#     your yes on a lint policy change: <the files>. <title>." or "on a visible change: <the sentence of its stop>.",
#     whole (auto decide reads no kept text of a yes- question), so its reserved and profile checks read all of it.
#     A "condition:" in the stop's text loses its colon: the approval line below repeats that text, and conditional()
#     (lib/prompts.sh) reads "condition:" there as the owner's condition, which the owner never gave.
#     Its recommended option is NEEDSASK_YES, the other NEEDSASK_HELD.
#   - Answered NEEDSASK_YES while the card is still held, the pass takes the Board's Approve with the line "Visible
#     change approved: <what the question names after "on ">": a card with no issue gets it by `cardyes <card> <line>`
#     (lib/testcardact.sh) and is given back by `retry <card>`; a card of issue <n> gets it at the end of the issue's
#     body, after a blank line (gh_write, lib/issues.sh), only while it is still held (yesgate(), below), and is given
#     back by `retry <n>`. The retry follows the same
#     rule as NEEDSASK_RETRY (CONVEYOR_RETRYBY owner only for the Board's answer). The card then leaves the held cards, so a later pass takes no
#     second step. The line is written once for each asking: its id and asking time go to $ST/auto/yes-written, so a
#     retry refused (the card's process still ending, a held lane) is tried again in the next pass with no second line.
#     NEEDSASK_HELD takes none. Another answer (the Board's answer field takes any text) opens the decision again.
#   - An open decision whose card no longer waits for the yes (approved on the Board, retried or shut by hand) is
#     answered NEEDSASK_YESGONE.
# Test seam: CONVEYOR_LEDGER (decision.sh's).
NEEDSASK_YES='Approve and retry' NEEDSASK_YESGONE='Closed: the card no longer waits for your yes'
yescards() {
  local dec=$HERE/../.claude/scripts/decision.sh led=${CONVEYOR_LEDGER:-$MAIN/.claude/metrics/decisions.jsonl}
  local candidates rows='[]' c n w t e id ans asked by lines opts b rc
  local -A what=() iss=()
  [ ! -e "$led" ] || rows=$(CONVEYOR_MAIN=$MAIN bash "$dec" list) || { echo "conveyor: the decision ledger $led could not be read; no card held for your yes was put to the owner" >&2; return 1; }
  opts=$(jq -cn --arg a "$NEEDSASK_YES" --arg b "$NEEDSASK_HELD" '[$a, $b]')
  candidates=$(jq -rs --arg yes "$YES" --arg lintyes "$LINTYES" '
    group_by(.card)[] | (map(select(.step == "picked")) | first) as $p | select(all(.step != "pushed") and ($p.issue | type) == "number")
    | map(select(.step | IN("landed", "closed", "blocked"))) | last | select(. != null and .step == "blocked")
    | (.reason // "" | gsub("[\\p{C}\\s]+"; " ") | gsub("(?<k>condition)\\s*:"; "\(.k)"; "i")) as $r
    | (if ($r | startswith($lintyes)) then "a lint policy change: " + ($r[($lintyes | length):] | sub("^it changes lint policy: "; ""))
       elif ($r | startswith($yes)) then "a visible change: " + $r[($yes | length):] else empty end) as $w
    | [.card, $p.issue, ($w | sub("[. ]+$"; "")),
       (if ($r | startswith($lintyes)) then $p.title // "" | gsub("[\\p{C}\\s]+"; " ") | sub("[. ]+$"; "") else "" end)] | map(tostring) | join("\t")' <<<"$1") || return 1
  while IFS=$'\t' read -r c n w t; do
    [ -n "$c" ] || continue
    what[$c]=$w iss[$c]=$n
    jq -e --arg id "yes-$c" 'any(.[]; .id == $id)' <<<"$rows" >/dev/null && continue
    needs_pending=1
    e=$(CONVEYOR_MAIN=$MAIN bash "$dec" add "yes-$c" "Card $c (#$n) needs your yes on $w.${t:+ $t.}" "$NEEDSASK_YES" "conveyor engine: card $c held for your yes" \
      --options "$opts" --reask "a new card, $c, is held for your yes" 2>&1 >/dev/null) \
      && echo "conveyor: card $c (#$n) is held for your yes: put to the owner as decision yes-$c" >&2 \
      || echo "conveyor: decision yes-$c could not be put to the owner: ${e//$'\n'/ }" >&2
  done <<<"$candidates"
  [ -e "$led" ] || return 0
  rows=$(CONVEYOR_MAIN=$MAIN bash "$dec" list) && rows=$(askedby "$led" "$rows") \
    && lines=$(jq -r --arg re "$CARDIDRE" '.[] | select((.id | startswith("yes-")) and (.id[4:] | test($re)))
      | [.id, (.answer // ""), .askedAt, ._by] | join("\u001f")' <<<"$rows") \
    || { echo "conveyor: the decision ledger $led or its mark file could not be read; no yes decision is read in this pass" >&2; return 1; }
  while IFS=$'\x1f' read -r id ans asked by; do
    [ -n "$id" ] || continue # no decision: the one empty line of an empty list
    c=${id#yes-}
    if [ -z "${what[$c]+held}" ]; then
      [ -z "$ans" ] || continue
      needs_pending=1
      CONVEYOR_MAIN=$MAIN bash "$dec" answer "$id" "$NEEDSASK_YESGONE" --asked-at "$asked" >/dev/null 2>&1 \
        && echo "conveyor: decision $id is closed: card $c no longer waits for your yes" >&2
    elif [ "$ans" = "$NEEDSASK_YES" ]; then
      needs_pending=1
      n=${iss[$c]}; [ "$n" != 0 ] || n=$c # what `retry` takes: the issue, or the card with no issue
      echo "conveyor: decision $id is answered \"$ans\": approve and retry $n" >&2
      if ! grep -qxF -- "$id"$'\t'"$asked" "$ST/auto/yes-written" 2>/dev/null; then
        if [ "$n" = "$c" ]; then
          bash "$HERE/conveyor.sh" cardyes "$c" "Visible change approved: ${what[$c]}" < /dev/null >&2 || continue
        # The issue as GitHub holds it now (ghissue fresh, lib/ghlimit.sh: its exit 3 is a read GitHub's limit refused),
        # in a bash of its own, so the read has a time limit.
        elif b=$(timeout 60 bash -c '. "$1/lib/ghlimit.sh" && ghissue "$2" fresh' _ "$HERE" "$n" < /dev/null); rc=$?
          [ "$rc" != 0 ] || ! b=$(jq -er '.body | strings' <<<"$b"); then
          if [ "$rc" = 3 ]; then echo "conveyor: GitHub's limit for this account is used up, so the body of #$n could not be read; the approval of $id waits for the next pass" >&2
          else echo "conveyor: the body of #$n could not be read; the approval of $id waits for the next pass" >&2; fi
          continue
        elif ! printf '%s\n\nVisible change approved: %s\n' "$b" "${what[$c]}" | YESCARD=$c GHGATE=yesgate gh_write issue edit "$n" --body-file - >/dev/null; then
          echo "conveyor: the approval line of $id could not be written on #$n; it is tried again in the next pass" >&2; continue
        fi
        { mkdir -p "$ST/auto" && printf '%s\t%s\n' "$id" "$asked" >> "$ST/auto/yes-written"; } \
          || { echo "conveyor: the approval of $id could not be marked in $ST/auto/yes-written; the retry waits for the next pass" >&2; continue; }
      fi
      # CONVEYOR_RETRYYES: the retry gives back nothing once the card no longer waits for the yes (retry.sh retryagain()).
      CONVEYOR_RETRYBY=$by CONVEYOR_RETRYYES=$c bash "$HERE/conveyor.sh" retry "$n" < /dev/null >&2 \
        || echo "conveyor: card $c holds its approval line, and its retry was refused; it is tried again in the next pass" >&2
    elif [ -n "$ans" ] && [ "$ans" != "$NEEDSASK_HELD" ]; then
      needs_pending=1
      CONVEYOR_MAIN=$MAIN bash "$dec" reopen "$id" >/dev/null 2>&1 \
        && echo "conveyor: decision $id is open again: its answer \"$ans\" is none of its options, and card $c still waits for your yes" >&2 \
        || echo "conveyor: decision $id is answered \"$ans\", which is none of its options, and could not be opened again: card $c waits for the owner" >&2
    fi
  done <<<"$lines"
  return 0
}
# gh_write()'s GHGATE for yescards()' approval line on an issue: the card records lock, left in GHGATEFD and held until
# gh has ended (as umbrellagate(), lib/partwait.sh), and card YESCARD's last end line (landed, pushed, closed or
# blocked) still its block for the owner's yes. shut() and retry() (lib/issues.sh) end or give back a card under that
# lock, as cardyes (lib/testcardact.sh) checks the same for a card with no issue. Bug: a `shut` after needsask() read
# the records and before the line was written was undone: the line went on the issue and the retry queued it again.
yesgate() {
  recordsgate || { echo "conveyor: the card records lock could not be taken" >&2; return 1; }
  yeswaits "$YESCARD"; case $? in
    0) ;;
    1) echo "conveyor: card $YESCARD no longer waits for your yes (shut, given back or landed since this pass read it); no approval line was written" >&2; return 1 ;;
    *) echo "conveyor: the records of card $YESCARD could not be read; no approval line was written" >&2; return 1 ;;
  esac
}
# rlreopen <id> <card> <issue>, under the records' lock: decision <id>, closed RLCLOSED, is reopened when <card>'s last
# closing line is still a blocked one. The retry by review-land closes the decision and moves the card's lines under
# that same lock (retryagain(), commands/retry.sh), so a card blocked here was not given back: that retry was stopped
# between the two. Bug guarded: a restart there left the card blocked with its decision closed, and no one was asked.
rlreopen() {
  local e
  stdb ask issue cards "$3" | jq -se --arg c "$2" 'map(select(.card == $c and (.step | IN("landed", "closed", "blocked")))) | last | .step == "blocked"' >/dev/null || return 0
  e=$(CONVEYOR_MAIN=$MAIN bash "$HERE/../.claude/scripts/decision.sh" reopen "$1" 2>&1 >/dev/null) \
    && echo "conveyor: decision $1 is open again: the retry by review-land that closed it did not give card $2 back" >&2 \
    || echo "conveyor: decision $1 could not be reopened: ${e//$'\n'/ }" >&2
}

# The second kind: an issue the nightly whole test filed for a test that fails on main (maintest(), lib/followups.sh;
# the record $MAINTEST names it in `filed`) that the control record holds and GitHub has open. needsmain() looks once, as
# needsask() does.
#   - Each such issue with no decision yet gets one, id `mainred-<issue>`, once: its recommended option is
#     NEEDSMAIN_RELEASE, the other NEEDSMAIN_HELD. One whose decision was answered NEEDSMAIN_GONE (the issue was closed,
#     or released by hand) is asked again, under the same id, once the issue is held and open again.
#   - An open decision whose issue is no longer held (released by hand), or is closed, is answered NEEDSMAIN_GONE.
#   - A decision answered NEEDSMAIN_RELEASE whose issue is still held and open has the step taken: the issue goes first in
#     the control record's `order`, then is released, as `control order` and `control release` do. An answer
#     decision.sh marked as the owner's (answer --by owner: the Board's) makes it the owner's release, dated in `released`
#     (foreman status: "you released it"); any other (`auto decide`'s, or one that names no one) makes it the engine's
#     (CONVEYOR_RELEASEBY decision), so the owner is never credited with auto's pick. The decision's id and
#     its asking number (MAINASKS) are then written to the file $ST/mainred-released, and that answer is read no more, so
#     a later hold of the issue is not released again by the old answer; the answer itself is left as the owner gave it.
#     The same decision asked again (reopened, or asked again as above) has a new asking number, so its answer is read,
#     in the asking's own second too.
#     NEEDSMAIN_HELD takes no step.
# Test seam: CONVEYOR_LEDGER (decision.sh's).
NEEDSMAIN_RELEASE='Release it, first in the order' NEEDSMAIN_HELD='Leave it held'
NEEDSMAIN_GONE='Closed: the issue is no longer held and open'
# MAINASKS, a jq def put before a filter: asks gives each mainred decision's ledger rows (the ledger only grows; each
# asking, decision.sh's add and reopen, writes one row with no answer, and each answer and correction one with its
# answer), in the order written, each with _k: the number of its asking (1 for the first). Two askings in one second
# have two numbers, where their askedAt, whole seconds, can be the same.
MAINASKS='def asks: [.[] | select(.id | type == "string" and startswith("mainred-"))] | group_by(.id)
  | map(reduce .[] as $r ({k: 0, a: []}; .k += (if $r.answeredAt == null then 1 else 0 end) | .a += [$r + {_k: .k}]) | .a); '
# mainstate <issue>: GitHub's state of the issue, OPEN or CLOSED; nothing for an issue it cannot read.
mainstate() { gh_run --timeout 20 issue view "$1" --json state 2>/dev/null | jq -r '.state // ""' 2>/dev/null; }
# mainclose <id> <asked> <answer> <text>: a decision with no answer is answered <text>; one with <answer> has it replaced by <text>.
mainclose() { local dec=$HERE/../.claude/scripts/decision.sh
  if [ -n "$3" ]; then CONVEYOR_MAIN=$MAIN bash "$dec" answer "$1" "$4" --correct >/dev/null 2>&1
  else CONVEYOR_MAIN=$MAIN bash "$dec" answer "$1" "$4" --asked-at "$2" >/dev/null 2>&1; fi
}
needsmain() {
  local dec=$HERE/../.claude/scripts/decision.sh led=${CONVEYOR_LEDGER:-$MAIN/.claude/metrics/decisions.jsonl}
  local c rows='[]' mk lines n cases id ans asked opts e st q why by rb rest=()
  c=$(ctl) || { echo "conveyor: the control record could not be read; no held issue was put to the owner" >&2; return 1; }
  [ ! -e "$led" ] || rows=$(CONVEYOR_MAIN=$MAIN bash "$dec" list) || { echo "conveyor: the decision ledger $led could not be read" >&2; return 1; }
  # A short run (a run that skipped cases) files an issue too, but names no test that fails: left out.
  while IFS=$'\t' read -r n cases; do
    # A decision the engine closed as gone (NEEDSMAIN_GONE) is asked again: its issue is held and open again.
    if jq -e --arg id "mainred-$n" --arg gone "$NEEDSMAIN_GONE" 'any(.[]; .id == $id and .answer != $gone)' <<<"$rows" >/dev/null; then
      askkeep "mainred-$n" "$cases" || echo "conveyor: the whole list of tests of decision mainred-$n could not be kept in $ST/auto/asked" >&2
      continue
    fi
    [ "$(mainstate "$n")" = OPEN ] || continue
    why="a new issue, #$n, is held"; ! jq -e --arg id "mainred-$n" 'any(.[]; .id == $id)' <<<"$rows" >/dev/null || why="issue #$n is held and open again"
    opts=$(jq -cn --arg a "$NEEDSMAIN_RELEASE" --arg b "$NEEDSMAIN_HELD" '[$a, $b]')
    q=$(askcut "mainred-$n" "$cases") || { echo "conveyor: decision mainred-$n was not put to the owner: its whole list of tests could not be kept in $ST/auto/asked" >&2; continue; }
    e=$(CONVEYOR_MAIN=$MAIN bash "$dec" add "mainred-$n" "Issue #$n was filed by the nightly whole test for a test that fails on main ($q), and the engine holds it. What should the engine do with it?" \
      "$NEEDSMAIN_RELEASE" "conveyor engine: issue #$n held" --options "$opts" --reask "$why" 2>&1 >/dev/null) \
      && echo "conveyor: issue #$n, filed by the nightly whole test, is held: put to the owner as decision mainred-$n" >&2 \
      || echo "conveyor: decision mainred-$n could not be put to the owner: ${e//$'\n'/ }" >&2
  done < <(jq -r --slurpfile m <(cat "$MAINTEST" 2>/dev/null; true) '.held as $h | ($m | .[0] // {} | .filed // [])[]
    | select(.issue | IN($h[])) | select((.cases | length) > 0 and (.cases[0] | startswith("a short run") | not)) | [.issue, (.cases | join(", "))] | @tsv' <<<"$c")
  [ -e "$led" ] || return 0
  # A line that names the issue alone was written by an engine that did not keep which asking it released for. That
  # engine released the issue once, for the asking of mainred-<issue> that stood answered NEEDSMAIN_RELEASE when it
  # looked, and read no answer of that decision after. The line becomes a line of each asking ever answered so (a ledger
  # row of that asking with that answer: the ledger keeps every row, a corrected answer too), so no answer that engine
  # may have taken releases the issue again. No time is read to tell which one it took: the file's and the ledger's are
  # whole seconds, and the ledger can be written on another machine. When the decision's last asking is one of two or
  # more so answered, the records fit two histories that need different acts (that engine took an earlier one, and the
  # last one's answer is unread; or it took the last one), so that asking gets the line "ask <id> <asking number>" in
  # place of its own: its answer is not read, and the decision is put to the owner again (below). All such lines at
  # once: one rewrite.
  if grep -qx '[0-9][0-9]*' "$ST/mainred-released" 2>/dev/null; then
    { q=$(jq -rs --arg r "$NEEDSMAIN_RELEASE" --rawfile old "$ST/mainred-released" "$MAINASKS"'
           [$old | splits("\n") | select(test("^[0-9]+$")) | "mainred-" + .] as $ids
           | asks[] | select(.[0].id | IN($ids[])) | .[0].id as $id | last._k as $l
           | ([.[] | select(.answer == $r) | ._k] | unique) as $a | (($a | length) > 1 and ($l | IN($a[]))) as $two
           | ($a[] | select($two and . == $l | not) | "\($id) \(.)"), (select($two) | "ask \($id) \($l)")' "$led") \
      && { grep -vx '[0-9][0-9]*' "$ST/mainred-released"; sed '/^$/d' <<<"$q"; } > "$ST/mainred-released.new" \
      && mv -f "$ST/mainred-released.new" "$ST/mainred-released"; } \
      || { echo "conveyor: the old lines of $ST/mainred-released could not be rewritten; no mainred decision is read in this pass" >&2; return 1; }
  fi
  # decision.sh's read of the whole ledger, which fails on a row it does not take, then the rows read again by
  # MAINASKS, which numbers each asking.
  CONVEYOR_MAIN=$MAIN bash "$dec" list > /dev/null && rows=$(jq -cs "$MAINASKS"'asks' "$led") \
    || { echo "conveyor: the decision ledger $led could not be read" >&2; return 1; }
  # Each "ask <id> <asking number>" line: while that asking, answered, is still the decision's last (the line keeps its
  # answer from being read, below), the decision is asked again under its id, a new open asking whose answer is read
  # as any other, in the same second too. The owner's answers stay in the ledger, and the question names the latest. It
  # has no recommended option, so the auto pass (`auto decide`) leaves it to the owner. The line goes once the decision
  # has another asking (this one, or the owner's reopen); a line whose asking failed stays, for the next pass.
  if grep -q '^ask ' "$ST/mainred-released" 2>/dev/null; then
    e=''
    while read -r _ id asked; do
      st='' ans=''; IFS=$'\x1f' read -r st ans < <(jq -r --arg id "$id" '.[] | last | select(.id == $id and .answeredAt != null)
        | [._k, (.answer // "no answer" | gsub("[\r\n\u001f]+"; " "))] | map(tostring) | join("\u001f")' <<<"$rows")
      [ "$st" = "$asked" ] || continue
      n=${id#mainred-}; opts=$(jq -cn --arg a "$NEEDSMAIN_RELEASE" --arg b "$NEEDSMAIN_HELD" '[$a, $b]')
      if CONVEYOR_MAIN=$MAIN bash "$dec" add "$id" "An older engine released issue #$n once on an answer to this decision, and its records do not show which answer. Your latest answer was \"$ans\": the engine cannot tell whether it was acted on, so it takes no step until you answer. What should the engine do with the issue?" \
        none "conveyor engine: issue #$n held" --options "$opts" --reask "an older engine's records do not show which answer it acted on" > /dev/null; then
        echo "conveyor: decision $id is put to the owner again: an older engine's line in $ST/mainred-released does not show which of its answers was acted on" >&2
      else echo "conveyor: decision $id could not be put to the owner again" >&2; e+="ask $id $asked"$'\n'; fi
    done < <(grep '^ask ' "$ST/mainred-released")
    { grep -v '^ask ' "$ST/mainred-released"; printf %s "$e"; } > "$ST/mainred-released.new" && mv -f "$ST/mainred-released.new" "$ST/mainred-released" \
      || { echo "conveyor: $ST/mainred-released could not be rewritten" >&2; return 1; }
    rows=$(jq -cs "$MAINASKS"'asks' "$led") || { echo "conveyor: the decision ledger $led could not be read" >&2; return 1; }
  fi
  # The rows decision.sh marked as the owner's answers (answer --by owner, the Board's), from the mark file beside the
  # ledger. jq reads the file itself (--slurpfile): as one argument, a long history of marks passes the length an argument
  # may have (128 KiB on Linux), and no decision is read.
  mk=${led%.jsonl}.answeredby.jsonl; [ -e "$mk" ] || mk=/dev/null
  lines=$(jq -r --slurpfile m "$mk" '[$m[] | select(.by == "owner") | .row] as $o | .[] | last
    | (del(._k) as $r | if any($o[]; . == $r) then "owner" else "" end) as $by
    | [.id, (.answer // ""), .askedAt, ._k, $by] | map(tostring) | join("\u001f")' <<<"$rows") \
    || { echo "conveyor: the decision ledger $led or $mk could not be read; no mainred decision is read in this pass" >&2; return 1; }
  while IFS=$'\x1f' read -r id ans asked k by; do
    [ -n "$id" ] || continue # no decision: the one empty line of an empty list
    # An answer that names no step (leave it held, closed, done) is left as it is.
    [ -z "$ans" ] || [ "$ans" = "$NEEDSMAIN_RELEASE" ] || continue
    n=${id#mainred-}
    ! grep -qxF -e "$id $k" -e "ask $id $k" "$ST/mainred-released" 2>/dev/null || continue
    # The record as it stands now: an earlier release of this pass has moved `order`.
    c=$(ctl) || { echo "conveyor: the control record could not be read; decision $id waits" >&2; return 1; }
    if jq -e --argjson n "$n" '.held | index($n) | not' <<<"$c" >/dev/null; then st=CLOSED; else st=$(mainstate "$n"); fi
    case $st in
      CLOSED) mainclose "$id" "$asked" "$ans" "$NEEDSMAIN_GONE" && echo "conveyor: decision $id is closed: issue #$n is no longer held and open" >&2 ;;
      OPEN) [ "$ans" = "$NEEDSMAIN_RELEASE" ] || continue
        echo "conveyor: decision $id is answered \"$ans\": order $n first, release $n" >&2
        mapfile -t rest < <(jq -r --argjson n "$n" '.order[] | select(. != $n)' <<<"$c")
        # The owner's answer (its row marked owner) is the owner's release, dated; any other is the engine's.
        rb=decision; [ "$by" != owner ] || rb=''
        bash "$HERE/conveyor.sh" control order "$n" "${rest[@]}" > /dev/null < /dev/null && CONVEYOR_RELEASEBY=$rb bash "$HERE/conveyor.sh" control release "$n" > /dev/null < /dev/null \
          && echo "$id $k" >> "$ST/mainred-released" ;;
    esac
  done <<<"$lines"
  return 0
}

# The auto pass on the machine that has the record: while /conveyor-belt:auto is on or narrow in this state folder
# (commands/auto.sh, $ST/auto/mode.json), the engine decides as the Foreman's `auto decide` would, so auto goes on when the
# Foreman session is not running or the owner's machine is off. needsauto() runs `conveyor.sh auto decide` (its rules, its
# log, its lock) once when the ledger holds an open decision no pass has left for the owner as it stands (a new one,
# or one asked again or reopened under its id, in the same second too: a decided one is no longer open, and each pass
# writes the id and the count of ledger rows of each one it leaves to <log>.seen, whoever runs it; the ledger only
# grows), and fails when it did not run it. The open decisions and their counts come from one read of the ledger, so a
# count is never older than the row it goes with. A decision whose whole text is kept ($ST/auto/asked/<id>.txt, askkeep)
# counts as left only by a line "<id> <count> kept", which a pass writes only when it read that text: one held while
# its text was not kept (by this engine or one before it, "<id> <count>") gets a pass once the text is kept.
# Test seam: CONVEYOR_LEDGER (decision.sh's).
needsauto() {
  local led=${CONVEYOR_LEDGER:-$MAIN/.claude/metrics/decisions.jsonl} log row new=
  log=$(automode "$ST/auto/mode.json" | jq -r .log) && [ -f "$log" ] && [ -e "$led" ] || return 1
  while IFS= read -r row; do
    [ -s "$ST/auto/asked/${row% *}.txt" ] && row+=' kept'
    grep -qxF -- "$row" "$log.seen" 2>/dev/null || { new=1; break; }
  done \
    < <(jq -rs 'group_by(.id)[] | select(last.answeredAt == null) | "\(.[0].id | gsub("[\r\n]+"; " ")) \(length)"' "$led" 2>/dev/null)
  [ -n "$new" ] || return 1
  bash "$HERE/conveyor.sh" auto decide < /dev/null | sed 's/^/conveyor: /' >&2
}
# The standing kind review-retry (lib/standing.sh) while auto is on or narrow here: the Foreman's watcher takes it
# (foreman/watch-conveyor.sh reviewretry()), and needsretry() takes it too, so it goes on while the watcher is down. Each
# card blocked by its review (the reason the watcher reads: "the fix for [P1] ... did not hold after <n> rounds", with
# any notes after it in brackets; card.sh no longer writes it since issue 1670, so only a block already in the card records has it), and whose reason holds no word of the pack's auto.reserved and no item of the owner's
# profile (lib/standing.sh heldlist: that one waits for the owner), is given back with `conveyor.sh retry <issue>`, and
# the act is logged by `conveyor.sh auto act review-retry`, as the watcher logs it. The retry is marked as review-retry's
# (CONVEYOR_REVIEWRETRY, commands/retry.sh), and each issue is given back once: a later card of the issue, blocked by
# its review again (reviewretried(), REVIEWAGAIN, lib/views.sh), goes to the owner with both block reasons. A card with
# no GitHub issue goes back with `conveyor.sh retry <card>`, once for its part (retrykeys(), jq/reviewretried.jq). A card
# whose work a later card took over (replaced, jq/rows.jq) is left out, as health leaves it out. `auto act` gets
# CONVEYOR_REVIEWRETRY too, so it logs a give-back also when the owner turned the kind off right after it.
# Each card is tried once ($ST/auto/review-retry.cards): one whose retry failed stays blocked,
# and needsask() puts it to the owner. The watcher can give the card back between this read and this retry: `retry`
# then says so with status 3 (retryagain(), commands/retry.sh), and that is no failure, and no second act to log.
needsretry() {
  local cs old c n name out res rc ref of did defs rows tc=/dev/null mr=/dev/null
  automode "$ST/auto/mode.json" >/dev/null && standingon review-retry || return 0
  recsboth cs old || { echo "conveyor: the card records could not be read; no card was given back by review-retry" >&2; return 0; }
  # A block reason that holds a word of the pack's auto.reserved (a finding tagged [security], say) or an item of the
  # owner's profile, as a whole word (HELDIN, lib/standing.sh), waits for the owner.
  heldlist res || { echo "conveyor: the pack's auto.reserved or the owner's profile could not be read; no card was given back by review-retry" >&2; return 0; }
  # A card's name is written as the watcher writes it: by who and squeeze of pylib/foreman/watch_jq.py.
  defs=$(PYTHONPATH="$HERE" python3 -S -c 'import sys
if sys.path[:1] == [""]: del sys.path[0]
from pylib.foreman.watch_jq import ONE, REF; print(REF + ONE)') || { echo "conveyor: the names of the cards could not be made; no card was given back by review-retry" >&2; return 0; }
  [ ! -e "$TACARDS" ] || tc=$TACARDS
  [ ! -e "$MAINRED" ] || mr=$MAINRED
  rows=$(jq -rs --argjson r "$res" --arg rb "$REVIEWBLOCK" --slurpfile tc "$tc" --slurpfile mr "$mr" --slurpfile old <(printf '%s' "$old") "$REVIEWAGAIN$ROWDEFS$defs"'retrykeys($old; $tc[0]) as $ks | cardnames($old) as $names | partlines($old; $ks) as $all
    | ($tc[0] + $mr[0] | replaced) as $replaced
    | group_by(.card)[] | select($replaced[.[0].card] == null and all(.step != "pushed")) | map(select(.step | IN("landed", "closed", "blocked"))) | last
    | select(. != null and .step == "blocked" and ((.issue | numbers) > 0 or $ks[.card] != null) and (.reason | strings | test($rb))
      and (.reason | approvalblock or heldin($r) | not)
      and reviewretried(retrykey($ks); $all) == null) | "\(.card)\t\(.issue)\t\({card, issue, name: $names[.card]} | who | squeeze)"' <<<"$cs") \
    || { echo "conveyor: the card records, the record of the cards with no GitHub issue or the main-red record could not be read; no card was given back by review-retry" >&2; return 0; }
  while IFS=$'\t' read -r c n name; do
    [ -n "$c" ] || continue
    ! grep -qxF -- "$c" "$ST/auto/review-retry.cards" 2>/dev/null || continue
    printf '%s\n' "$c" >> "$ST/auto/review-retry.cards" || continue
    if [ "$n" = 0 ]; then n=$c ref="card $c" of='' did="retried $name: it was blocked by its review"
    else ref="#$n (card $c)" of=" of issue #$n" did="retried #$n: its card $c was blocked by its review"; fi
    out=$(CONVEYOR_REVIEWRETRY=$c bash "$HERE/conveyor.sh" retry "$n" < /dev/null 2>&1); rc=$?
    if [ "$rc" = 0 ]; then
      CONVEYOR_REVIEWRETRY=$c bash "$HERE/conveyor.sh" auto act review-retry "$did" < /dev/null 2>&1 | sed 's/^/conveyor: /' >&2
    elif [ "$rc" = 3 ] && [[ $out == *"review-retry already gave back card $c$of;"* ]]; then :
    else echo "conveyor: the review-retry of $ref failed, so it waits for the owner: ${out//$'\n'/ }" >&2; fi
  done <<<"$rows"
}
# needsnotify: one notice to a webhook for each card that waits for the owner, so an owner away from the Board and the
# Foreman learns of it. Off unless the host file's notify.webhookEnv names an environment variable that holds an https
# address (it is the one reader of that setting). A card is one that is blocked now and has an open decision
# blocked-<card>, or whose block reason blockhead() reads as a stop for the owner's yes. One POST of {"text": "Conveyor:
# card <card> (#<issue>) waits for the owner: <reason>"}, the reason being the block reason's first line cut to 200
# characters: no diff, no project name, no machine name. The card id goes into $ST/notify/sent, one a line, only after a
# 2xx answer, and a card in it is never sent again; a failed send is tried again the next pass. The address is given to
# curl on its standard input (curl --config -), never in its arguments, and no log line holds it.
needsnotify() {
  local dec=$HERE/../.claude/scripts/decision.sh led=${CONVEYOR_LEDGER:-$MAIN/.claude/metrics/decisions.jsonl}
  local var url cs rows='[]' open c n r o body code sent=$ST/notify/sent tmp
  var=$(jq -r '.notify.webhookEnv? // empty | strings' "$HOST" 2>/dev/null) || var=''
  [[ $var =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || return 0
  url=${!var:-}
  # No character a curl config line would read otherwise (a quote, a backslash, a space or a control character).
  [[ $url =~ ^https://[^[:space:][:cntrl:]\\\"]+$ ]] || return 0
  cs=$(stdb ask lines cards) || { echo "conveyor: the card records could not be read; no notice was sent" >&2; return 1; }
  [ ! -e "$led" ] || rows=$(CONVEYOR_MAIN=$MAIN bash "$dec" list) || { echo "conveyor: the decision ledger $led could not be read; no notice was sent" >&2; return 1; }
  open=$(jq -c '[.[] | select((.id | startswith("blocked-")) and (.answer // "") == "") | .id]' <<<"$rows") || return 1
  tmp=$(mktemp "${TMPDIR:-/tmp}/conveyor-notify.XXXXXX") || return 1
  while IFS=$'\t' read -r c n o r; do
    [ -n "$c" ] || continue
    grep -qxF -- "$c" "$sent" 2>/dev/null && continue
    [ "$o" = open ] || [[ $(blockhead "$r") == *'needs a yes' ]] || continue
    body=$(jq -cn --arg t "Conveyor: card $c (#$n) waits for the owner: $r" '{text: $t}')
    printf '%s' "$body" > "$tmp"
    code=$(printf 'url = "%s"\n' "$url" | curl -q --config - -sS -o /dev/null -w '%{http_code}' --max-time 10 --proto '=https' \
      -X POST -H 'Content-Type: application/json' --data-binary "@$tmp" 2>/dev/null) && code="HTTP $code" || code="curl exit $?"
    if [[ $code == "HTTP 2"?? ]]; then
      mkdir -p "$ST/notify" && echo "$c" >> "$sent" && echo "conveyor: card $c (#$n) waits for the owner: the notice was sent" >&2 \
        || echo "conveyor: the notice for card $c was sent, but $sent could not be written" >&2
    else echo "conveyor: the notice for card $c (#$n) was not sent ($code); it is tried again in the next pass" >&2; fi
  done < <(jq -rs --argjson open "$open" '
    group_by(.card)[] | select(all(.step != "pushed"))
    | map(select(.step | IN("landed", "closed", "blocked"))) | last | select(. != null and .step == "blocked")
    | ("blocked-" + .card) as $id
    | [.card, .issue, (if ($open | index($id)) != null then "open" else "-" end),
       ((.reason // "") | split("\n")[0] | gsub("\t"; " ") | .[0:200])] | map(tostring) | join("\t")' <<<"$cs")
  rm -f "$tmp"
}
# askheldgone: each Needs-you item of a follow-up filed held (id filedheld-<card>-<key>, askfiled() in lib/decision.sh,
# its question names the follow-up as "the follow-up <#issue or card id> ") but one the engine closed (ASKHELDGONE, not
# marked the owner's). Held: an issue the control record's held has, a card whose entry on the Tests page's record is
# held. Released since: an issue with any drop of its hold in HOLDLOG (read by holddrops(), lib/control.sh), so
# the hold the item asks about is gone though a later `control hold` holds it again; a card whose entry is reheld (held
# again by `control hold`, testcardact()): a card's release leaves no HOLDLOG line. A card's hold is the one the item
# asks about only when its entry is filedheld (tcput() marks an entry filed held, a release takes the mark away). A held
# card with neither mark (old) was saved by an engine before the filedheld mark, which may have released it and held
# it again since the answer: it is never released by the answer, and is asked again as below; then askheldmark() marks
# it, as the item asked again is about the hold it has now. No time is compared: the follow-up was filed held when the
# item was asked, so each drop or new hold came after it, and a clock set back would date a new hold before the item.
# One whose hold or HOLDLOG cannot be read is left as it is, and said.
#   - Not held, or released since, the item open or answered ASKHELDREL: answered ASKHELDGONE. Bugs it stops: the owner
#     ran the `control release` the item asked for, and Needs you kept asking; an old answer released a new hold.
#   - Held, answered ASKHELDREL as decision.sh marked the owner's (askedby()): the owner's `control release` of the
#     follow-up, then the answer is made ASKHELDGONE, so it is not read again.
#   - Held, answered any other text but ASKHELDKEEP, or ASKHELDREL not marked the owner's (auto decide's, a Foreman's:
#     only the owner releases a held follow-up): asked again with the options. The answer is matched as it is, control
#     characters too. Bug it stops: that answer closed the item and the follow-up stayed held with nothing in Needs you.
#   - Old, answered any text but ASKHELDKEEP: asked again with the options, then marked. Bug it stops: an old answer
#     released a hold the owner set again before the upgrade.
ASKHELDGONE='Closed: the follow-up is no longer held'
# askheldmark <card id>: marks the card's entry filedheld under the record's lock, as testcardact() writes it, while it
# is still held and not reheld (a release and hold since the read leaves it unmarked). Exit 1 when it could not.
askheldmark() {
  local lock rc=0
  { exec {lock}>>"$TACARDS.lock"; } 2>/dev/null && flock "$lock" || return 1
  jq -c --arg c "$1" '.cards |= map(if (.id == $c or .card == $c) and .held == true and .reheld != true then .filedheld = true else . end)' \
    "$TACARDS" > "$TACARDS.new" 2>/dev/null && mv -f "$TACARDS.new" "$TACARDS" || { rm -f "$TACARDS.new"; rc=1; }
  exec {lock}>&-; return $rc
}
askheldgone() {
  local dec=$HERE/../.claude/scripts/decision.sh led=${CONVEYOR_LEDGER:-$MAIN/.claude/metrics/decisions.jsonl} rows c id asked f kind ans q h e drops
  [ -e "$led" ] || return 0
  rows=$(CONVEYOR_MAIN=$MAIN bash "$dec" list) && rows=$(askedby "$led" "$rows") && c=$(ctl) \
    || { echo "conveyor: the decision ledger $led or the control record could not be read; no held follow-up's Needs-you item is read" >&2; return 1; }
  drops=$(holddrops) || drops=''
  while IFS=$'\x1f' read -r id asked f kind ans q; do
    if [[ $f == \#* ]]; then
      [ -n "$drops" ] || { echo "conveyor: $HOLDLOG could not be read; decision $id waits" >&2; continue; }
      # The drops are read from a file: as one argument, a long HOLDLOG is over the system's argument limit.
      h=$(jq -r --argjson n "${f#\#}" --slurpfile d <(printf '%s' "$drops") 'if any($d[0][]; .issue == $n) then false
        else .held | index($n) != null end' <<<"$c" 2>/dev/null) \
        || { echo "conveyor: the hold of $f could not be read; decision $id waits" >&2; continue; }
    else h=$(jq -r --arg c "$f" '[.cards[] | select((.id == $c or .card == $c) and .held == true and .reheld != true) | .filedheld == true]
      | if any then true elif length > 0 then "old" else false end' "$TACARDS" 2>/dev/null) \
      || { echo "conveyor: the hold of $f could not be read; decision $id waits" >&2; continue; }; fi
    case $h:$kind in
      false:open | false:release)
        mainclose "$id" "$asked" "$ans" "$ASKHELDGONE" && echo "conveyor: decision $id is closed: the follow-up $f is no longer held, or was released since" >&2 ;;
      true:release)
        if e=$(CONVEYOR_RELEASEBY='' bash "$HERE/conveyor.sh" control release "${f#\#}" 2>&1 > /dev/null < /dev/null); then
          echo "conveyor: decision $id is answered \"$ans\" by the owner: the follow-up $f is released" >&2
          mainclose "$id" "$asked" "$ans" "$ASKHELDGONE" || echo "conveyor: decision $id could not be closed after the release of $f" >&2
        else echo "conveyor: decision $id is answered \"$ans\", but the follow-up $f could not be released: ${e//$'\n'/ }; it is tried again in the next pass" >&2; fi ;;
      true:other | true:notowner | old:release | old:other | old:notowner)
        case $kind in
          other) e="its answer \"${ans:0:200}\" released nothing" ;;
          notowner) e="its answer \"${ans:0:200}\" is not the owner's, and only the owner releases it" ;;
          *) e="its answer \"${ans:0:200}\" released nothing, as an older engine saved the hold, and it cannot be told from a hold set again after the answer" ;;
        esac
        if e=$(CONVEYOR_MAIN=$MAIN bash "$dec" add "$id" "$q" none "conveyor engine: askheldgone" --options "[\"$ASKHELDREL\", \"$ASKHELDKEEP\"]" \
           --reask "$e; the follow-up $f is still held" 2>&1 >/dev/null); then
          echo "conveyor: decision $id is asked again: its answer \"$ans\" released nothing, and the follow-up $f is still held" >&2
          [ "$h" != old ] || askheldmark "$f" \
            || echo "conveyor: the follow-up $f could not be marked as the hold decision $id asks about; its next answer is asked again too" >&2
        else echo "conveyor: decision $id could not be asked again: ${e//$'\n'/ }; the follow-up $f is still held" >&2; fi ;;
    esac
  done < <(jq -r --arg gone "$ASKHELDGONE" --arg rel "$ASKHELDREL" --arg keep "$ASKHELDKEEP" '.[]
    | select((.id | type) == "string" and (.id | startswith("filedheld-")) and (.answer != $gone or ._by == "owner"))
    | [.id, .askedAt, ((.question // "") | capture("the follow-up (?<f>#[0-9]+|c[0-9]{8}T[0-9]{6}-[^ ]+-0) ").f),
       (if .answer == null then "open" elif .answer == $keep then "keep" elif ._by != "owner" then "notowner"
        elif .answer == $rel then "release" else "other" end), (.answer // ""), .question]
    | select(length == 6) | map(tostring | gsub("[[:cntrl:]]"; " ")) | join("\u001f")' <<<"$rows")
}
# needsjob: the loop's job beside the cards: the standing review-retry, the
# items put to the owner (and the Needs-you items of held follow-ups released since, askheldgone()), the auto pass,
# and, when it ran, the steps its answers name at once (a second needsask and needsmain).
needsjob() { needsretry; needsask; needsmain; askheldgone; needsnotify || :; ! needsauto || { needsask; needsmain; }; }
# runasks <card ids, one a line>: a `run`'s needs job (askjob(), lib/run.sh): only the decisions of its own cards'
# questions (askcards()), none of needsjob()'s other steps, which act on any issue (an approval's retry, a review-retry).
runasks() {
  local cs
  cs=$(stdb ask lines cards) || { echo "conveyor: the card records could not be read; no card's decision was put to the owner" >&2; return 1; }
  askcards "$cs" "$1"
}

# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh pitfalls` (commands/pitfalls.sh): the classes of accepted review findings that repeat across cards,
# each with a proposed line for the project's card rules, for the owner to approve. It reads the review lines of the
# card records, the archive's and the retried records' too (allrecs(), olds()), of the last PITFALLS_DAYS days, and
# takes each finding the judge accepted (judge.accepted with its reason and cost, as the fix round reads it,
# lib/review.sh). A finding kept on several review lines of one card counts once: a later round's review that gives it
# again with the same text (its leading marks aside), or names it by its id mark ([E1], IDMARK, lib/limitcut.sh; such a
# finding counts only on the card's first review line read, when its first report is older or gone). It groups them by
# the area of the file the finding names (the pack's labels.areaPaths, lib/areas.sh: "no area" for one that names no
# file, or a pack with no map; a `LIMIT CONFLICT:` finding is read without the listed line it quotes, LIMITCUT) and by
# the judge's effect kind (harm when it gave none). A group counts when it holds
# PITFALLS_MIN findings or more from PITFALLS_MIN cards or more. It prints at most PITFALLS_TOP groups, the largest
# first, each with its count, PITFALLS_MIN examples (the newest, each of another card) and one line written by one
# call of the judge's seat (askmodel(), lib/pick.sh) from those examples. It writes no file: the owner puts a line
# into the card rules by a card.
. "${BASH_SOURCE[0]%/*}/limitcut.sh" || return 1 # LIMITCUT and IDMARK, which pitfallgroups() reads each finding through
PITFALLS_DAYS=30 PITFALLS_MIN=3 PITFALLS_TOP=3 PITFALLS_TIMEOUT=300
PITFALLSASK='Each finding below was accepted by the review of a different card, and all are of one class: the same
area of the project and the same kind of effect. Write one rule line that a builder reads before the build and that
stops this class of mistake. Answer with that line alone: it starts with "- ", is plain English, says what to do, and
is at most 300 characters. It names no project, product, person or outside source.'
# The groups that count, as a JSON list of {area, effect, count, cards, examples: [{card, finding}]}, largest first.
pitfallgroups() {
  local m
  m=$(areamap) || return 1
  { allrecs && olds; } | jq -cRn --argjson m "$m" --arg c "${CARDS:-}" --argjson d "$PITFALLS_DAYS" --argjson k "$PITFALLS_MIN" \
    --argjson top "$PITFALLS_TOP" "$AREAJQ$LIMITCUT$IDMARK"'
    [inputs | (try fromjson catch null) | objects | select(.step == "review" and (.card | type) == "string")
      | select((try (.time | fromdateiso8601) catch null) as $t | $t != null and $t >= now - $d * 86400)
      | .card as $card | .time as $time | .judge | objects | .accepted | arrays | .[] | objects
      | select((.finding | type) == "string" and .finding != "" and .reason != null and .cost != null)
      | (.finding | limitcut) as $f
      | {card: $card, time: $time, finding, effect: ((.effect | strings) // "harm"), area: (($f | areatext($m; $c)) // "no area"),
         named: ($f | idmark), text: ($f | sub("^(\\[[^\\]]*\\][[:space:]]*)*"; ""))}]
    | (group_by(.card) | map({key: .[0].card, value: (map(.time) | min)}) | from_entries) as $first
    | map(select(.named == null or .time == $first[.card])) | unique_by([.card, .named // .text]) | group_by([.area, .effect])
    | map(select(length >= $k and (map(.card) | unique | length) >= $k))
    | sort_by([-length, .[0].area, .[0].effect]) | .[:$top]
    | map({area: .[0].area, effect: .[0].effect, count: length, cards: (map(.card) | unique | length),
        examples: (sort_by(.time) | reverse | reduce .[] as $f ([]; if length < $k and (map(.card) | index($f.card)) == null
          then . + [{card: $f.card, finding: ($f.finding | gsub("\\s+"; " ") | .[0:300])}] else . end))})'
}
# One proposed rule line for <group> (one of pitfallgroups()'s) from the judge's seat: prints it, else why not and fails.
# The answer is read only as one non-empty line that starts with "- ", of 300 characters at most.
pitfallrule() { # <group json> <the control record, or "">
  local s effort=medium d rc a x
  s=$(SEATCARD='' seat judge "$2" 2>/dev/null) && jqget "$s" effort effort || effort=medium
  d=$(mktemp -d) || { echo "no folder for the judge call"; return 1; }
  # The judge is the review's, as pickcall() (lib/control.sh) runs it: on the reviewer's route (proxyroute()) and on
  # the account a card's review uses (cardaccts(), lib/paths.sh: its second line, else the builder's).
  mapfile -t x < <(SEATCARD='' cardaccts "$2" 2>/dev/null)
  s=$(SEATCARD='' PROXY_ROLE=reviewer ASKSEAT=judge askmodel "$d" "$PITFALLS_TIMEOUT" "$effort" \
    "$(jq -c --arg a "${x[1]-${x[0]-}}" '.account = (if $a == "" then null else $a end)' <<<"$2" 2>/dev/null)" \
    "$PITFALLSASK"$'\n\n'"$(jq -r '.examples | map("- " + .finding) | join("\n")' <<<"$1")"); rc=$?
  a=$(jq -Rrs 'split("\n") | map(gsub("^\\s+|\\s+$"; "") | select(. != "")) | select(length == 1 and (.[0] | startswith("- ") and length <= 300)) | .[0]' "$d/answer" 2>/dev/null)
  rm -rf "$d"
  [ "$rc" = 0 ] && [ -z "$s" ] || { echo "the judge call failed (${s:-exit $rc; 124 is the ${PITFALLS_TIMEOUT}s timeout})"; return 1; }
  [ -n "$a" ] || { echo "the judge's answer is not one line that starts with \"- \", of 300 characters at most"; return 1; }
  printf '%s\n' "$a"
}
# The report: each group with its proposed line. Fails when the records cannot be read, or a line could not be had
# (the group is printed with why).
pitfalls() {
  local g gs c r rc=0
  gs=$(pitfallgroups) || { echo "conveyor: the card records could not be read; nothing printed" >&2; return 1; }
  if [ "$gs" = '[]' ]; then
    echo "No class of accepted finding repeats: none has $PITFALLS_MIN findings from $PITFALLS_MIN cards in the last $PITFALLS_DAYS days."
    return 0
  fi
  c=$(ctl 2>/dev/null) || c=''
  while IFS= read -r g; do
    jq -r '"\(.area), \(.effect): \(.count) findings from \(.cards) cards", (.examples[] | "  \(.card): \(.finding)")' <<<"$g"
    if r=$(pitfallrule "$g" "$c"); then echo "  proposed rule: $r"; else echo "  no proposed rule: $r"; rc=1; fi
  done < <(jq -c '.[]' <<<"$gs")
  return $rc
}

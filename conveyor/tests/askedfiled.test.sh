#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the held issues that the owner's FILE answers filed (askfiled(), lib/decision.sh) are named on the
# filed line of the card that lands (askedfiled(); landfile(), lib/cardland.sh), or that a won't-fix answer closes
# (wontclose()).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# #3235 slice 1. Bug it catches: a card with no GitHub issue whose FILE answer became a follow-up card landed and then
# ended blocked, as askedfiled() read only "#<issue>" lines and its kept filed list had the follow-up's card id. c7, at
# the ready-to-land checkpoint, lands as a card with no GitHub issue (n=0) through the real cardland(), with the kept
# list the filing step before #3231 wrote for such a card (`printf '%s\t%s\n' "$k" "$id"`, $id the follow-up card's
# id; askfiled() now writes only "#<issue>" lines). It must end landed (go=landed, a landed line, no blocked line) with
# a filed line whose asked names that card id.
t_askedfiledcard() {
  ckpt ready_to_land
  local fu=c20261101T000001-main-0 l
  # The list beside the kept question (askkept(): $ST/kept/<card>/decision.json).
  mkdir -p "$ST/kept/c7" && printf '%s\t%s\n' "$(printf '%064d' 0 | tr 0 a)" "$fu" > "$ST/kept/c7/filed" || fail "the kept filed list could not be written"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" || exit 3
    c=c7 n=0 br="" wt=$FXWT rc=0 own="" sec=1 issue="" go=end last="" fileup="" dec="" left="" yesfrom="" ro="[]" cwaived="" tskip="" cmsg=$(jq -r .msg "$FXWT.ready") redt="" redout=""
    cardland; echo "go=$go"'
  l=$(st 'select(.card == "c7" and (.step == "landed" or .step == "filed" or .step == "blocked")) | [.step, .asked, .reason]' | jq -sc .)
  grep -qx 'go=landed' "$T/$CASE/run.out" && [ "$l" = "[[\"landed\",null,\"\"],[\"filed\",[\"$fu\"],\"\"]]" ] \
    || fail "cardland() of c7 (no GitHub issue), whose kept filed list names the follow-up card $fu, did not end landed with a filed line naming it (exit $RC): $l $(cat "$T/$CASE/run.out")"
}

# #3235 slice 2. Bug it catches: a card that landed and was then blocked only as its filed list could not be read could
# not be ended: `retry` gave it back to be built and landed again (or, once pushed, refused it as landed). c7, the card
# of #7, lands through the real cardland() with the kept list of t_askedfiledcard (a hex<TAB>card-id line), read by the
# reader before slice 1 (askfiledre() of "#<issue>" lines alone), so it ends blocked as the card of the incident did.
# A retry while the list has a line of another shape is refused, c7 still blocked. Then, the list put back,
# `retry 7` (the command's form for a card of a GitHub issue; c7 is no card id it takes), with the reader of now,
# must end it landed: one picked, one build and one landed line, then a filed line naming the follow-up card, no blocked
# line left in the records, and that blocked line in the retried file. Review E1, E3, E4 and E5 are checked on the way.
t_askedfiledretryland() {
  ckpt ready_to_land
  local fu=c20261101T000001-main-0 l
  mkdir -p "$ST/kept/c7" && printf '%s\t%s\n' "$(printf '%064d' 0 | tr 0 a)" "$fu" > "$ST/kept/c7/filed" || fail "the kept filed list could not be written"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" || exit 3
    askfiledre() { printf "%s" "[0-9a-f]+$(printf "\t")#[1-9][0-9]*"; }
    c=c7 n=7 br="" wt=$FXWT rc=0 own="" sec=1 issue="" go=end last="" fileup="" dec="" left="" yesfrom="" ro="[]" cwaived="" tskip="" cmsg=$(jq -r .msg "$FXWT.ready") redt="" redout=""
    cardland; echo "go=$go"'
  l=$(st 'select(.card == "c7" and .step == "blocked") | .filing' | jq -sc .)
  [ "$l" = '[true]' ] || fail "cardland() of c7 under the reader before slice 1 did not block its filing (exit $RC): $l $(cat "$T/$CASE/run.out")"
  # A list that still cannot be read refuses the retry and leaves c7 blocked, not given back to be built again.
  cp "$ST/kept/c7/filed" "$T/$CASE/filed" && echo 'not a line' >> "$ST/kept/c7/filed" || fail "the kept filed list could not be spoiled"
  ! loop retry 7 > "$T/$CASE/retry.out" 2>&1 && grep -q 'its filing step failed again: .*not a line; nothing changed' "$T/$CASE/retry.out" \
    && [ "$(st 'select(.card == "c7" and .step == "blocked") | .filing' | jq -sc .)" = '[true]' ] \
    || fail "retry 7 with a filed list that still cannot be read did not refuse and leave c7 blocked: $(cat "$T/$CASE/retry.out")"
  mv -f "$T/$CASE/filed" "$ST/kept/c7/filed" || fail "the kept filed list could not be put back"
  # Review E5. Bug: `retry 7 --fresh` said it succeeded and dropped the option. It is refused, c7 still blocked.
  ! loop retry 7 --fresh > "$T/$CASE/retry.out" 2>&1 && grep -q 'do not apply; retry it without them; nothing changed' "$T/$CASE/retry.out" \
    && [ "$(st 'select(.card == "c7" and .step == "blocked") | .filing' | jq -sc .)" = '[true]' ] \
    || fail "retry 7 --fresh of c7, landed and blocked on its filed list, was not refused with c7 left blocked: $(cat "$T/$CASE/retry.out")"
  # Review E1. Bug: findings outside its change, moved to its kept folder by block(), were left unfiled as the retry
  # ended c7 landed. With them kept, the retry is refused, naming that file, and c7 stays blocked with no filed line.
  echo '[P3] a.txt:1 wrong word' > "$ST/kept/c7/outside" || fail "the kept outside findings could not be written"
  ! loop retry 7 > "$T/$CASE/retry.out" 2>&1 && grep -qF "outside its change in $ST/kept/c7/outside were not filed" "$T/$CASE/retry.out" \
    && [ "$(st 'select(.card == "c7" and (.step | IN("filed", "blocked"))) | [.step]' | jq -sc .)" = '[["blocked"]]' ] \
    || fail "retry 7 of c7 with findings outside its change kept was not refused with c7 left blocked: $(cat "$T/$CASE/retry.out")"
  rm -f "$ST/kept/c7/outside"
  loop retry 7 > "$T/$CASE/retry.out" 2>&1 || fail "retry 7 failed: $(cat "$T/$CASE/retry.out")"
  l=$(st 'select(.card == "c7" and (.step | IN("picked", "build", "landed", "filed", "blocked"))) | [.step, .asked]' | jq -sc .)
  [ "$l" = "[[\"picked\",null],[\"build\",null],[\"landed\",null],[\"filed\",[\"$fu\"]]]" ] \
    && jq -e 'select(.card == "c7" and .step == "blocked" and (.retriedAt | type) == "string")' "$ST/retried.jsonl" > /dev/null \
    || fail "retry 7 did not end c7 landed, with no build or landing again and a filed line naming $fu: $l $(cat "$T/$CASE/retry.out")"
  # Review E3. Bug: the snapshot listed c7 twice, its landed row and its moved blocked line as a retried row. The real
  # snapshot is built, as the rows it lists come from the live and the retried records together (assemble.py).
  loop snapshot --fresh > "$T/$CASE/snap.json" || fail "the snapshot failed"
  l=$(jq -c '[.metrics.cards[] | select(.card == "c7") | .state]' "$T/$CASE/snap.json")
  [ "$l" = '["landed"]' ] || fail "the snapshot after the retry did not list c7 once, as landed: $l"
  # Review E4. Bug: a retry whose blocked line was not moved (its move failed) wrote the same filed line again the next
  # time. The blocked line is put back in the records, and a second retry writes no second filed line.
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'jq -c "select(.card == \"c7\" and .step == \"blocked\") | del(.retriedAt, .retriedBy)" "$ST/retried.jsonl" | stdb append cards sync'
  loop retry 7 > "$T/$CASE/retry.out" 2>&1 || fail "the second retry 7 failed: $(cat "$T/$CASE/retry.out")"
  l=$(st 'select(.card == "c7" and (.step | IN("filed", "blocked"))) | [.step]' | jq -sc .)
  [ "$l" = '[["filed"]]' ] || fail "a second retry 7 of c7, its blocked line put back, did not leave one filed line and no blocked line: $l"
}

# Review E2. Bug: `retry 0` ended a card with no GitHub issue landed, though the command takes such a card by its card id
# alone. c7 lands as a card with no GitHub issue under the reader before slice 1 and ends blocked; `retry 0` is refused,
# naming how to retry it, and c7 stays blocked with no filed line.
t_askedfiledretryzero() {
  ckpt ready_to_land
  mkdir -p "$ST/kept/c7" && printf '%s\t%s\n' "$(printf '%064d' 0 | tr 0 a)" c20261101T000001-main-0 > "$ST/kept/c7/filed" || fail "the kept filed list could not be written"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" || exit 3
    askfiledre() { printf "%s" "[0-9a-f]+$(printf "\t")#[1-9][0-9]*"; }
    c=c7 n=0 br="" wt=$FXWT rc=0 own="" sec=1 issue="" go=end last="" fileup="" dec="" left="" yesfrom="" ro="[]" cwaived="" tskip="" cmsg=$(jq -r .msg "$FXWT.ready") redt="" redout=""
    cardland'
  [ "$(st 'select(.card == "c7" and .step == "blocked") | .filing' | jq -sc .)" = '[true]' ] || fail "cardland() of c7 did not block its filing: $(cat "$T/$CASE/run.out")"
  ! loop retry 0 > "$T/$CASE/retry.out" 2>&1 && grep -q 'no issue is #0' "$T/$CASE/retry.out" \
    && [ "$(st 'select(.card == "c7" and (.step | IN("filed", "blocked"))) | [.step]' | jq -sc .)" = '[["blocked"]]' ] \
    || fail "retry 0 was not refused with c7 left blocked: $(cat "$T/$CASE/retry.out")"
}

# Review follow-up of #3235, F1 and F2. Bugs it catches: no case ran `retry <card id>` (refiling()'s card branch), and
# tcput()'s trim (lib/testaction.sh) dropped the entry of a card with no GitHub issue that landed and was then blocked
# (a landed line is TADONE), so askedfiled() lost the earlier card of the entry (.was) and the filed line named only the
# last card's follow-up. The entry is {card: c2, was: [c1]}, each with a kept filed list (#100101, #100102); c2 landed
# and then was blocked as its list could not be read. 200 newer picked entries put it outside the newest 200, and a real
# tcadd() trims. `retry <c2>` must succeed and write one filed line naming #100101 and #100102, and leave no blocked line.
t_askedfiledretrycard() {
  local c1=c20261101T000000-belt-0 c2=c20261102T000000-belt-0 l
  setup "[]"
  export CONVEYOR_LEDGER=$T/$CASE/decisions.jsonl
  for l in "$c1 picked" "$c1 blocked" "$c2 picked" "$c2 landed" "$c2 blocked"; do
    jq -cn --arg c "${l% *}" --arg s "${l#* }" \
      '{card: $c, issue: 0, step: $s, time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: (if $s == "landed" then "abc" else "" end), reason: ""}
      + (if $s == "landed" then {product: true} elif $s == "blocked" and $c == "'"$c2"'" then {filing: true, reason: "UNREAD"} else {} end)' >> "$T/$CASE/recs"
  done
  mkdir -p "$ST/kept/$c1" "$ST/kept/$c2" && printf '%064d\t#100101\n' 1 > "$ST/kept/$c1/filed" && printf '%064d\t#100102\n' 2 > "$ST/kept/$c2/filed" \
    || fail "the kept filed lists could not be written"
  # c2's blocked line has the reason landfile() gives it (ASKEDUNREAD, lib/decision.sh), the one refiling() reads.
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'jq -c --arg r "$ASKEDUNREAD" "if .reason == \"UNREAD\" then .reason = \$r + \": a line of another shape\" else . end" "$T/$CASE/recs" >> "$ST/cards.jsonl" \
    && mkdir -p "$TESTACTS" && jq -cn --arg c1 '"$c1"' --arg c2 '"$c2"' "{cards: ([{id: \"e0\", card: \$c2, was: [\$c1], title: \"t\", body: \"b\", time: \"2026-11-01T00:00:00Z\"}]
      + [range(200) | {id: \"n\\(.)\", card: \"c20261103T000000-n\\(.)-0\", title: \"t\", body: \"b\", time: \"2026-11-01T00:00:00Z\"}])}" > "$TACARDS" \
    && tcadd "" "new card" "body" held "Card" >/dev/null && jq -e --arg c '"$c2"' "any(.cards[]; .card == \$c)" "$TACARDS" >/dev/null'
  [ "$RC" = 0 ] || fail "the trim of tcadd() dropped the entry of $c2, landed and then blocked (exit $RC): $(cat "$T/$CASE/run.out")"
  loop retry "$c2" > "$T/$CASE/retry.out" 2>&1 || fail "retry $c2 failed: $(cat "$T/$CASE/retry.out")"
  l=$(st "select(.card == \"$c2\" and (.step | IN(\"filed\", \"blocked\"))) | [.step, .asked]" | jq -sc .)
  [ "$l" = '[["filed",[100101,100102]]]' ] \
    || fail "retry $c2 did not end it with one filed line naming #100101 and #100102 (those of its entry's earlier card too): $l $(cat "$T/$CASE/retry.out")"
}

# #3231 D3, review E1. Bug it catches: the card's record named no issue that a FILE answer filed: the answer to a
# blocked card (decide) printed the numbers alone, and its issue's next card, after a retry, is another card. Issue 7
# has card c0, landed, then c1, blocked, then c2, landed; a FILE answer filed one held issue for each (#100101 to
# #100103). landfile() of c2, with no follow-up of a review to file, writes a filed line that names c1's and c2's
# issues, in order, and not c0's, which an earlier landing owned.
t_askedfiledretry() {
  local c0=c20261101T000000-belt-7 c1=c20261102T000000-belt-7 c2=c20261103T000000-belt-7 l
  setup "[$(issue 7 2026-01-01 'type: bug' 'area: engine')]"
  export CONVEYOR_LEDGER=$T/$CASE/decisions.jsonl
  for l in "$c0 picked" "$c0 landed" "$c1 picked" "$c1 blocked" "$c2 picked" "$c2 landed"; do
    jq -cn --arg c "${l% *}" --arg s "${l#* }" '{card: $c, issue: 7, step: $s, time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0},
      result: "ok", sha: (if $s == "landed" then "abc" else "" end), reason: ""} + (if $s == "landed" then {product: true} else {} end)' >> "$ST/cards.jsonl"
  done
  fx_in 'for c in '"$c0 $c1 $c2"'; do askfiled "$c" "FILE: split it" "Split a.txt?" "[{\"title\": \"Split for $c\", \"body\": \"## Done when\\n- a.txt is split\"}]" || exit 1; done
    c='"$c2"' n=7 wt=$CARDS/'"$c2"' issue={} fileup="" dec=""; landfile'
  l=$(st "select(.card == \"$c2\" and .step == \"filed\") | [.asked, .followups]" | jq -sc .)
  [ "$RC" = 0 ] && [ "$l" = '[[[100102,100103],null]]' ] \
    || fail "landfile() of $c2 did not write one filed line naming #100102 and #100103 alone (exit $RC): $l $(cat "$T/$CASE/run.out")"
}

# #3231 D3, review E1. Bug it catches: a card at the follow-up depth cap whose findings all go on the self-heals list
# (capheals(), lib/fufile.sh) wrote no filed line, so the issue its FILE answer filed was named on none. landfile() of
# the landed card of #7, with one P3 finding, writes a filed line with no follow-up that names #100101.
t_askedfiledcap() {
  local c=c20261101T000000-belt-7 l
  setup "[$(issue 7 2026-01-01 'type: bug' 'area: engine')]"
  export CONVEYOR_LEDGER=$T/$CASE/decisions.jsonl
  jq -cn --arg c "$c" '{card: $c, issue: 7, time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", reason: ""}
    | (. + {step: "picked", sha: ""}), (. + {step: "landed", sha: "abc", product: true})' >> "$ST/cards.jsonl"
  fx_in 'askfiled '"$c"' "FILE: split it" "Split a.txt?" "[{\"title\": \"Split a.txt\", \"body\": \"## Done when\\n- a.txt is split\"}]" || exit 1
    c='"$c"' n=7 wt=$CARDS/'"$c"' issue=$(jq -c ".[0]" "$STUB/issues.json") fileup="" dec="[P3] a.txt:1 wrong word"; landfile'
  l=$(st "select(.card == \"$c\" and .step == \"filed\") | [.asked, .followups]" | jq -sc .)
  [ "$RC" = 0 ] && [ "$l" = '[[[100101],[]]]' ] \
    || fail "landfile() of $c at the depth cap did not write one filed line naming #100101 (exit $RC): $l $(cat "$T/$CASE/run.out")"
}

# Review follow-up of #3231, F1. Bug it catches: a card that a WONT-FIX: FILE: answer closed with no change wrote no
# filed line, as only landfile() names the issues its FILE answer filed, so its record named none. The card of #7 has a
# build line with that answer and an untouched worktree; its answer filed #100101. wontfix() closes it, and its records
# end with a filed line that names #100101, then the closed line.
t_askedfiledwontfix() {
  local c=c20261101T000000-belt-7 l
  setup "[$(issue 7 2026-01-01 'type: bug' 'area: engine')]"
  export CONVEYOR_LEDGER=$T/$CASE/decisions.jsonl
  jq -cn --arg c "$c" '{card: $c, issue: 7, time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", reason: "", sha: ""}
    | (. + {step: "picked"}), (. + {step: "build", wontfix: "option 2: WONT-FIX: FILE: split it"})' >> "$ST/cards.jsonl"
  git init -q "$T/$CASE/cards/$c" || fail "the worktree of $c could not be made"
  fx_in 'askfiled '"$c"' "WONT-FIX: FILE: split it" "Split a.txt?" "[{\"title\": \"Split a.txt\", \"body\": \"## Done when\\n- a.txt is split\"}]" || exit 1
    wontfix '"$c"' 7 "$CARDS/'"$c"'"'
  l=$(st "select(.card == \"$c\") | [.step, .asked]" | jq -sc '.[-2:]')
  [ "$RC" = 0 ] && [ "$l" = '[["filed",[100101]],["closed",null]]' ] \
    || fail "wontfix() of $c, whose WONT-FIX: FILE: answer filed #100101, did not end its records with a filed line naming it, then the closed line (exit $RC): $l $(cat "$T/$CASE/run.out")"
}

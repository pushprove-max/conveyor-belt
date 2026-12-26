#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: `heals harm --again <id>` (healsharmagain(), lib/healsharmagain.sh; issue 3052) on an entry of the
# dropped record moved up to harm. Its blocked card is given back, as `retry` gives it; a card with no record gets a
# new card, which the dropped line's filed names; a card in flight files nothing (exit 2), and so does a second ask
# right after a first. Bug it catches: an entry moved up to harm whose card blocked and never landed could not be
# filed again: `heals harm` takes only an open entry of the self-heals list (exit 2).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# One dropped record line moved up to harm: <id> <filed: JSON>
aline() { jq -cn --arg i "$1" --argjson f "$2" '{id: $i, card: "c1-7", issue: 7, repo: "r", area: "area:engine", finding: "a.txt:1 F \($i) [P2]", why: "w",
  effect: "self-heals", from: "review", time: "2026-11-20T00:00:00Z", dropped: {time: "2026-11-29T00:00:00Z", why: "harm", filed: $f}}'; }
# One card record line: <card> <issue> <step>
arec() { jq -cn --arg c "$1" --argjson n "$2" --arg s "$3" '{card: $c, issue: $n, step: $s, time: "2026-11-29T12:00:00Z", tokens: {claude: 0, codex: 0},
  result: "ok", sha: "", reason: (if $s == "blocked" then "build: tests failed" else "" end), repo: "main"}'; }
filedof() { jq -c --arg i "$1" 'select(.id == $i) | .dropped.filed' "$ST/healsdropped.jsonl"; } # <id>
filedn() { cat "$STUB/filed" 2>/dev/null | wc -l | tr -d ' '; } # the issues the stub filed

# A gone id used to veto the whole drop. Held entries stay put even when the rest can leave.
t_healsdropleft() {
  local out rc
  setup '[]'
  { aline h-one null; aline h-two null; aline h-held null; aline h-three null; } |
    jq -c 'del(.dropped) | if .id == "h-held" then .batched = "c1" else . end' > "$ST/selfheals.jsonl"
  out=$(loop heals drop h-one h-gone h-two 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out == *"dropped 2 entries"*"1 no longer on the list"* ]] &&
    jq -se 'map(.id) == ["h-one","h-two"] and all(.dropped.why == "dropped")' "$ST/healsdropped.jsonl" >/dev/null ||
    fail "one missing id prevented the two open drops or their counts (exit $rc): $out"
  out=$(loop heals drop h-held h-three 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out == *"dropped 1 entry"*"batch cards hold 1"* ]] ||
    fail "the drop did not skip and report the held entry (exit $rc): $out"
  out=$(loop heals drop h-held h-gone 2>&1); rc=$?
  [ "$rc" = 2 ] && jq -se 'map(.id) == ["h-held"] and .[0].batched == "c1"' "$ST/selfheals.jsonl" >/dev/null &&
    jq -se 'map(.id) == ["h-one","h-two","h-three"]' "$ST/healsdropped.jsonl" >/dev/null ||
    fail "a drop with no open id changed the lists or did not exit 2 (exit $rc): $out"
}

t_healsharmagain() {
  local out rc gone=c20261129T095122-main-0
  setup '[]'
  { aline h-blocked 9; aline h-flight 11; aline h-gone "\"$gone\""; aline h-shut 12; aline h-norety '"c13"'; } > "$ST/healsdropped.jsonl"
  { arec c9 9 picked; arec c9 9 blocked; arec c11 11 picked; arec c12 12 picked; arec c12 12 blocked; arec c13 0 picked; arec c13 0 blocked; } >> "$ST/cards.jsonl"
  jq -c '.reason = "the issue was closed by hand while the card was blocked"' <(arec c12 12 closed) >> "$ST/cards.jsonl"
  echo OPEN > "$STUB/state.9"
  # A blocked card goes back to the queue: retry moves its lines to the retried file.
  out=$(loop heals harm --again h-blocked 2>&1); rc=$?
  [ "$rc" = 0 ] && [ -z "$(jq -c 'select(.card == "c9")' "$ST/cards.jsonl")" ] && jq -e 'select(.card == "c9" and .step == "blocked")' "$ST/retried.jsonl" >/dev/null \
    && grep -qF 'it is given back' <<<"$out" && [ "$(filedn)" = 0 ] || fail "heals harm --again on the blocked card #9 did not give it back (exit $rc): $out $(cat "$ST/cards.jsonl")"
  out=$(loop heals harm --again h-blocked 2>&1); rc=$?
  [ "$rc" = 2 ] && grep -qF 'is queued; nothing filed' <<<"$out" && [ "$(filedn)" = 0 ] \
    || fail "a second heals harm --again on the card #9 just given back did not refuse it as queued (exit $rc): $out"
  # Its issue closed on GitHub after the retry: closed, not queued.
  echo CLOSED > "$STUB/state.9"
  out=$(loop heals harm --again h-blocked 2>&1); rc=$?
  [ "$rc" = 2 ] && grep -qF 'is closed; nothing filed' <<<"$out" && [ "$(filedn)" = 0 ] \
    || fail "heals harm --again on the card #9 given back, its issue closed since, did not refuse it as closed (exit $rc): $out"
  # A blocked card whose issue was closed by hand (its closed line's reason SHUT) is closed: it is not given back.
  out=$(loop heals harm --again h-shut 2>&1); rc=$?
  [ "$rc" = 2 ] && grep -qF 'is closed; nothing filed' <<<"$out" && [ "$(filedn)" = 0 ] && [ "$(jq -c 'select(.card == "c12")' "$ST/cards.jsonl" | wc -l | tr -d ' ')" = 3 ] \
    || fail "heals harm --again on the card #12 closed by hand gave it back or did not refuse it as closed (exit $rc): $out"
  # A blocked card retry refuses (no card of an issue, no card with no issue) is not said to be given back.
  out=$(loop heals harm --again h-norety 2>&1); rc=$?
  [ "$rc" != 0 ] && ! grep -qF 'it is given back' <<<"$out" && [ "$(filedn)" = 0 ] \
    || fail "heals harm --again said it gave back the card c13 that retry refused (exit $rc): $out"
  # A card in flight files nothing.
  out=$(loop heals harm --again h-flight 2>&1); rc=$?
  [ "$rc" = 2 ] && grep -qF 'is in flight; nothing filed' <<<"$out" && [ "$(filedn)" = 0 ] && [ "$(filedof h-flight)" = 11 ] \
    && [ "$(jq -c 'select(.card == "c11")' "$ST/cards.jsonl" | wc -l | tr -d ' ')" = 1 ] \
    || fail "heals harm --again on the card #11 in flight did not refuse it (exit $rc): $out"
  # A card with no record gets one new card, and the dropped line names it.
  out=$(loop heals harm --again h-gone 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$(filedn)" = 1 ] && [ "$(filedof h-gone)" = 100101 ] && [ "$(filedof h-blocked)" = 9 ] \
    && jq -e '.body | contains("Finding: a.txt:1 F h-gone [P2]")' "$STUB/filed" >/dev/null \
    || fail "heals harm --again on the card $gone with no record did not file one card named by the dropped line (exit $rc): $out $(cat "$ST/healsdropped.jsonl")"
  echo OPEN > "$STUB/state.100101"
  out=$(loop heals harm --again h-gone 2>&1); rc=$?
  [ "$rc" = 2 ] && [ "$(filedn)" = 1 ] && [ "$(filedof h-gone)" = 100101 ] \
    || fail "a second heals harm --again right after the first filed a second card (exit $rc): $out $(cat "$STUB/filed")"
  # An id with no dropped harm line files nothing.
  out=$(loop heals harm --again h-none 2>&1); rc=$?
  [ "$rc" = 2 ] && [ "$(filedn)" = 1 ] || fail "heals harm --again on an id the dropped record does not hold did not exit 2: $out"
}

# Issue 3211. Bug it catches: with rules.followupissues off, healsharmone() labelled the card of a P0 or P1 finding of a
# review at the follow-up depth cap (harmcap, as healscap() sets it) "Self-heals moved up to harm", as if the owner had
# moved it up from the list; it is "Review follow-up of #<issue>", else of the card id. The lanes still read all as followup.
t_healsharmlabel() {
  local want='[["Review follow-up of #7","followup"],["Review follow-up of c0-none","followup"],["Self-heals moved up to harm","followup"]]'
  setup '[]'
  loop control rules followupissues=off > /dev/null || fail "control rules did not take followupissues=off"
  mkdir -p "$ST/testactions"; echo '{"cards": []}' > "$ST/testactions/cards.json"
  aline h-cap7 null | jq -c 'del(.dropped)' > "$ST/selfheals.jsonl"
  aline h-capnone null | jq -c 'del(.dropped) | .issue = 0 | .card = "c0-none"' >> "$ST/selfheals.jsonl"
  aline h-list null | jq -c 'del(.dropped)' >> "$ST/selfheals.jsonl"
  fx_in 'harmcap="[P1] a.txt:1 cap seven" healsharm h-cap7 && harmcap="[P1] a.txt:2 cap none" healsharm h-capnone && healsharm h-list \
    && jq -c --arg fu "$FOLLOWUP" "$CARDKIND"'"'"'[.cards[] | [.label, cardkind($fu)]]'"'"' "$TACARDS"'
  [ "$RC" = 0 ] && [ "$(tail -n 1 "$T/$CASE/run.out")" = "$want" ] || fail "heals harm did not label the depth-cap cards as review follow-ups (exit $RC): $(cat "$T/$CASE/run.out")"
}

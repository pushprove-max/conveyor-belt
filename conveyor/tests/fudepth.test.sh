#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the follow-up depth of an issue (fudepth(), lib/fufile.sh), a primary slice of a split at depth 0, and
# the filed line capheals() writes for the GitHub issues it files at the follow-up depth cap.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# fudepth() on issue 7 with the follow-up label and each body in $STUB/bodies (one JSON string a line): its depths, one a line.
depths() {
  fx_in 'while IFS= read -r b; do fudepth "$(jq -c --arg fu "$FOLLOWUP" --argjson b "$b" ".[0] | .body = \$b | .labels = [{name: \$fu}]" "$STUB/issues.json")"; done < "$STUB/bodies"'
}
slicebody() { printf 'Follow-up of #7: slice %s of 2. Conveyor card c20261201T000000-r-7 split #7 under the rule Split large issues.\n\n## Done when\n- it works' "$1"; }

# Bug it catches: fudepth() gave each slice of a split at least 1, as each has the follow-up label, so the P2 harm
# findings of a primary slice went to the self-heals list (FULOW) and no blocking follow-up held its later slices.
# A review follow-up, with its label and no depth line, still counts as depth 1.
t_fudepthslice() {
  setup "[$(issue 7 2026-01-01)]"
  jq -cn --arg a "$(slicebody 1)" --arg b "$(slicebody 2 | sed '1s/split #7 under.*/moved this part out of its change for #7, which grew./')" \
    '$a, $b, "Follow-up to #7 (Conveyor card c0-7): a finding"' > "$STUB/bodies"
  depths
  [ "$RC" = 0 ] && [ "$(tr '\n' ' ' < "$T/$CASE/run.out")" = '0 0 1 ' ] \
    || fail "fudepth() of a split slice, a grown-change slice and a review follow-up (each with the follow-up label) was not 0, 0 and 1 (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug it catches: a body that only quotes the slice header (mid-body, after a blank line, or with a depth line of its
# own) would pass for a primary slice at depth 0, so a deep follow-up chain could reset its depth past the cap.
t_fudepthspoof() {
  setup "[$(issue 7 2026-01-01)]"
  jq -cn --arg s "$(slicebody 1)" '"A finding.\n" + $s, "\n" + $s, " " + $s, $s + "\nFollow-up depth: 3", ($s | sub("Conveyor card c[^ ]+"; "Conveyor card x"))' > "$STUB/bodies"
  depths
  [ "$RC" = 0 ] && [ "$(tr '\n' ' ' < "$T/$CASE/run.out")" = '1 1 1 3 1 ' ] \
    || fail "fudepth() of bodies quoting the slice header (mid-body, after a newline, after a space, with Follow-up depth: 3, with no card id) was not 1 1 1 3 1 (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug it catches: capheals() dropped the numbers of the P0 and P1 issues it filed at the depth cap, so no filed line
# named them and an issue that depends on the card's issue (#60 on #7) was picked while they were open. A P2 (listed,
# no issue) adds no number.
t_fucapfiled() {
  local p='[P1] a.txt:1 the count is off by one' q='[P2] a.txt:2 the word is wrong'
  # #7 has landed and closed; #60 waits on it. The P1's issue, #100101, is open once filed.
  setup "[$(issue 60 2026-01-02 | jq -c '.body = "Depends on: #7"')]"
  mkdir -p "$ST"; landed 7 | jq -c '.card = "c1-7"' > "$ST/cards.jsonl"
  fx_in 'upnext "$(cat "$STUB/issues.json")" | jq -c "map(.number)"'
  [ "$(cat "$T/$CASE/run.out")" = '[60]' ] || fail "#60 is not up next once #7 has landed, before any filing: $(cat "$T/$CASE/run.out")"
  issue 7 2026-01-01 | jq -c '.body = "Follow-up depth: 3"' > "$STUB/i7.json"
  fx_in 'printf "%s\n" "$q" "$p" | capheals c1-7 7 "$(cat "$STUB/i7.json")"'
  local why="capheals c1-7 7 at the cap with the findings '$q' and '$p'"
  [ "$RC" = 0 ] && [ "$(jq -sc 'map(select(.step == "filed") | [.card, .issue, .followups])' "$ST/cards.jsonl")" = '[["c1-7",7,[100101]]]' ] \
    || fail "$why wrote no filed line of c1-7 with followups [100101] (exit $RC): $(cat "$T/$CASE/run.out") cards: $(cat "$ST/cards.jsonl")"
  jq -c '. + [.[0] | .number = 100101 | .body = "a P1 at the cap"]' "$STUB/issues.json" > "$STUB/issues.new" && mv -f "$STUB/issues.new" "$STUB/issues.json"
  fx_in 'upnext "$(cat "$STUB/issues.json")" | jq -c "map(.number)"'
  [ "$(cat "$T/$CASE/run.out")" = '[100101]' ] || fail "#60 is up next while #100101, filed by $why, is open: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: a card id that healscap() prints (a follow-up card with no GitHub issue) went into the integer-only
# followups of the filed line. Two numbers filed keep both, in order; a cap with no number filed writes no filed line.
t_fucapfiledids() {
  setup "[$(issue 7 2026-01-01)]"
  fx_in 'healscap() { case $4 in *one*) echo "#100201" ;; *two*) echo "c20261201T000000-r-9" ;; *three*) echo "#100202" ;; esac; }
    printf "%s\n" "[P1] one" "[P1] two" "[P1] three" | capheals c1-7 7 "{}" && printf "%s\n" "[P2] four" | capheals c2-7 7 "{}"'
  [ "$RC" = 0 ] && [ "$(jq -sc 'map(select(.step == "filed") | [.card, .followups])' "$ST/cards.jsonl" 2>&1)" = '[["c1-7",[100201,100202]]]' ] \
    || fail "capheals of #100201, a card id and #100202, then of a finding that files none, did not write one filed line with followups [100201,100202] (exit $RC): $(cat "$T/$CASE/run.out") cards: $(cat "$ST/cards.jsonl" 2>&1)"
}

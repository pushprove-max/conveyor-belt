#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the follow-up depth of an issue (fudepth(), lib/fufile.sh), a primary slice of a split at depth 0, and
# the filed line capheals() writes for the GitHub issues it files at the follow-up depth cap, and the filing of the
# landed line before it (cardland(), capfiles()).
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

# Bug it catches: cardland() wrote c7's landed line at the depth cap with no filing, so while capheals() filed its
# second P1 a pick took #60 (Depends on: #7), with the first P1's issue, #100301, open. healscap() here files each P1
# as an open issue and reads Up next while it files the second, at that weak point. A card id it files ends the filing too.
t_fucapfilingnow() {
  ckpt ready_to_land
  jq -c '(.[0] | .body = "Follow-up depth: 3") as $i | [$i, ($i | .number = 60 | .body = "Depends on: #7")]' "$STUB/issues.json" > "$STUB/issues.new" \
    && mv -f "$STUB/issues.new" "$STUB/issues.json" || fail "the issues of #7 and #60 could not be written"
  printf '%s\n' '[P1] a.txt:1 the count is off by one' '[P1] a.txt:2 the word is wrong' 'VERDICT: NO-GO' > "$FXWT.review"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'releasewait() { :; }; landwait() { :; }; landgone() { :; }
    healscap() { local k; k=$(jq length "$STUB/issues.json"); [ "$k" = 2 ] || upnext "$(cat "$STUB/issues.json")" | jq -c "map(.number)" > "$STUB/mid"
      jq -c --argjson k "$((100299 + k))" ". + [.[0] | .number = \$k | .body = \"a P1 at the cap\"]" "$STUB/issues.json" > "$STUB/issues.new" && mv -f "$STUB/issues.new" "$STUB/issues.json" && echo "#$((100299 + k))"; }
    cd "$R" && c=c7 n=7 wt=$FXWT issue=$(jq -c ".[0]" "$STUB/issues.json") last=1 isfu=1 res=NO-GO merged=1 earlier="" br="" mates=() me="" yesfrom="" ro="[]" cwaived="" tskip="" cmsg=$(jq -r .msg "$FXWT.ready"); cardland; echo "go $go"'
  grep -qx 'go landed' "$T/$CASE/run.out" || fail "c7 at the cap with two P1 findings did not land: $(cat "$T/$CASE/run.out")"
  [ "$(cat "$STUB/mid" 2>&1)" = '[100301]' ] \
    || fail "#60 (Depends on: #7) was up next while capheals() filed c7's second P1, with #100301 open: $(cat "$STUB/mid" 2>&1) cards: $(cat "$ST/cards.jsonl")"
  [ "$(jq -sc 'map(select(.card == "c7" and (.step | IN("landed", "filed"))) | [.step, .filing, .followups])' "$ST/cards.jsonl")" = '[["landed",true,null],["filed",null,[100301,100302]]]' ] \
    || fail "c7's landed line has no filing, or no filed line of #100301 and #100302 follows it: $(cat "$ST/cards.jsonl")"
}
# Bug it catches: cardland() gave the landed line filing for any finding at the depth cap, so a card with only a P2 and
# a P3 (each goes on the self-heals list, no card of its own, and no filed line ends that filing) held each issue that
# depends on it for good. The real cardland() and healscap() at the cap: each finding goes on the list, no issue filed.
t_fucaplowland() {
  ckpt ready_to_land
  jq -c '.[0].body = "Follow-up depth: 3"' "$STUB/issues.json" > "$STUB/issues.new" && mv -f "$STUB/issues.new" "$STUB/issues.json" \
    || fail "the issue of #7 could not be written"
  printf '%s\n' '[P2] a.txt:1 the count is off by one' '[P3] a.txt:2 the word is wrong' 'VERDICT: NO-GO' > "$FXWT.review"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'releasewait() { :; }; landwait() { :; }; landgone() { :; }
    cd "$R" && c=c7 n=7 wt=$FXWT issue=$(jq -c ".[0]" "$STUB/issues.json") last=1 isfu=1 res=NO-GO merged=1 earlier="" br="" mates=() me="" yesfrom="" ro="[]" cwaived="" tskip="" cmsg=$(jq -r .msg "$FXWT.ready"); cardland; echo "go $go"'
  grep -qx 'go landed' "$T/$CASE/run.out" || fail "c7 at the cap with a P2 and a P3 did not land: $(cat "$T/$CASE/run.out")"
  [ "$(jq -sc 'map(select(.card == "c7" and (.step | IN("landed", "filed"))) | [.step, .filing])' "$ST/cards.jsonl")" = '[["landed",null]]' ] \
    || fail "c7's landed line, at the cap with only a P2 and a P3, has filing, or a filed line follows it: $(cat "$ST/cards.jsonl")"
  [ "$(jq -sc 'map(.finding[:4]) | sort' "$ST/selfheals.jsonl" 2>&1)" = '["[P2]","[P3]"]' ] \
    || fail "the P2 and the P3 of c7 at the cap are not both on the self-heals list: $(cat "$ST/selfheals.jsonl" 2>&1)"
}

# Bug it catches: the landed line got filing (capfiles()) for findings that file no card of their own, so nothing ended
# it, or not for a finding that does; and a P1 that files only a card id wrote no filed line, so its filing never
# ended and each issue that depends on the card's issue waited for good. A finding with no level counts as P1.
t_fucapfilingends() {
  setup "[$(issue 7 2026-01-01)]"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'for d in "" "[P2] a" "[P3] a [P1] b" $'"'"'[P2] a\n[P0] b'"'"' "a finding with no level"; do capfiles <<<"$d" && echo y || echo n; done
    healscap() { echo "c20261201T000000-r-9"; }; printf "%s\n" "[P1] one" | capheals c1-7 7 "{}"'
  [ "$RC" = 0 ] && [ "$(tr '\n' ' ' < "$T/$CASE/run.out")" = 'n n n y y ' ] \
    || fail "capfiles of no finding, a P2, a P3 naming P1 later, a P2 and a P0, and one with no level was not n n n y y (exit $RC): $(cat "$T/$CASE/run.out")"
  [ "$(jq -sc 'map(select(.step == "filed") | [.card, .followups])' "$ST/cards.jsonl" 2>&1)" = '[["c1-7",[]]]' ] \
    || fail "capheals of a P1 that filed only a card id wrote no filed line of c1-7 with followups []: $(cat "$ST/cards.jsonl" 2>&1)"
}

#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases (#1891): a split part (a card with no GitHub issue) whose `Depends on:` line names a sibling part that
# ended shut, with no landed line. The pick (testpick(), lib/testaction.sh) blocked nothing and waited with no end, as
# a shut card never lands; now the part is blocked once, for Needs you, naming the sibling (partshut(),
# lib/partwait.sh), and a retry of the sibling gives the part back to wait on it again (partback(), lib/issues.sh retry()).
# The runner, ../conveyor.test.sh, sources this file after lib.sh and runs its cases; run alone, it runs them through it.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  exec bash "$(dirname "$0")/../conveyor.test.sh"

# The helpers are named pw*: every case file is sourced into one shell.
PWA=c20261101T000000-main-0 PWB=c20261101T000001-main-0
PWWHY="waits on $PWA (Part one), which was shut without landing: retry the sibling, or shut this part"
# Parts A (PWA) and B (PWB) of #7, B depending on A; A picked, as its id, and then ended by <A's last line>, which
# pwsetup writes to the records file as it is given (a line that does not read stays one).
pwsetup() { # <A's last line>
  setup '[]'; mkdir -p "$ST/testactions"
  jq -cn --arg a "$PWA" --arg b "$PWB" '{cards: [
    {title: "Part one", body: "Do a.", time: "2026-11-01T00:00:00Z", id: $a, card: null, label: "Split part of #7", parent: 7},
    {title: "Part two", body: "Do b.\n\nDepends on: \($a)", time: "2026-11-01T00:00:01Z", id: $b, card: null, label: "Split part of #7", parent: 7}]}' > "$ST/testactions/cards.json"
  pwpick; [ "$(cat "$T/$CASE/run.out")" = "pick: $PWA 0 false" ] || fail "part A was not picked first, as its id: $(cat "$T/$CASE/run.out")"
  printf '%s\n' "$1" >> "$ST/cards.jsonl"
}
# One turn's pick; run.out holds what it picked, and nothing when the pick failed (a failed pick is no wait).
pwpick() { fx_in 'p=$(locked pick "" "" "[]" 2>/dev/null) && echo "pick: $p"'; }
pwshut() { pwsetup "$(jq -cn --arg a "$PWA" '{card: $a, issue: 0, step: "closed", time: "2026-11-01T00:01:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "shut by the owner", repo: "main"}')"; }

# D1. Bug it catches: B waited on A, shut, with no end and no sign. At the next turn B is blocked with the reason that
# names A and its title, its blocked line names A's card for Retry, and it is not picked; a second turn writes no
# second blocked line.
t_pwblock() {
  pwshut; pwpick
  [ "$(cat "$T/$CASE/run.out")" = 'pick: ' ] || fail "with A shut, the pick took a card: $(cat "$T/$CASE/run.out")"
  [ "$(st "select(.card == \"$PWB\" and .step == \"blocked\") | [.reason, .waitsOn] | @json")" = "$(jq -cn --arg r "$PWWHY" --arg a "$PWA" '[$r, $a]')" ] \
    || fail "B was not blocked with the reason that names A: $(st "select(.card == \"$PWB\")")"
  pwpick
  [ "$(cat "$T/$CASE/run.out")" = 'pick: ' ] && [ "$(st "select(.card == \"$PWB\" and .step == \"blocked\") | .card" | wc -l)" = 1 ] \
    || fail "a second turn picked a card or blocked B again: $(cat "$T/$CASE/run.out") $(st "select(.card == \"$PWB\")")"
}

# D2. Bug it catches: a retry of A left B blocked, or B blocked again at once. `retry A` gives B back too: its
# blocked line goes out with the retry's time, and the next turn picks A again, while B waits on it, unblocked.
t_pwretry() {
  local out
  pwshut; pwpick
  out=$(loop retry "$PWA" 2>&1); grep -qF "card $PWB, which waits on $PWA, waits on it again" <<<"$out" || fail "retry $PWA did not give B back: $out"
  [ -z "$(st "select(.card == \"$PWB\")")" ] && jq -e --arg b "$PWB" 'select(.card == $b and .step == "blocked") | .retriedAt | strings' "$ST/retried.jsonl" > /dev/null \
    || fail "after retry $PWA, B's blocked line is not closed by the retry: $(st "select(.card == \"$PWB\")") $(cat "$ST/retried.jsonl" 2>&1)"
  pwpick
  [ "$(cat "$T/$CASE/run.out")" = "pick: $(jq -r --arg a "$PWA" '.cards[] | select(.id == $a) | .card' "$ST/testactions/cards.json") 0 false" ] \
    && [ -z "$(st "select(.card == \"$PWB\")")" ] || fail "after retry $PWA, the next turn did not pick A again with B waiting: $(cat "$T/$CASE/run.out") $(st "select(.card == \"$PWB\")")"
}

# A shut, B blocked on it; then A's branch lands by hand as A: `land-branch <A>` picks its card as the slice
# (pickbranch(), which gives A's entry that card: slicetake(), lib/lane.sh), and the card lands. The next turn picks:
# run.out holds what it picked.
pwhandland() {
  pwshut; pwpick
  fx_in "c=\$(pickbranch $PWA 0 'Part one' \"\$(git -C \"\$CONVEYOR_MAIN\" rev-parse HEAD)\" $PWA) && append \"\$(line \"\$c\" 0 landed ok \"{\\\"sha\\\":\\\"\$(git -C \"\$CONVEYOR_MAIN\" rev-parse HEAD)\\\",\\\"product\\\":true}\")\""
  [ "$RC" = 0 ] || fail "A could not land by hand: $(cat "$T/$CASE/run.out")"
  pwpick
}
pwcard() { jq -r --arg i "$1" '.cards[] | select(.id == $i) | .card' "$ST/testactions/cards.json"; } # <entry id>: its card now

# Bug it catches: B stayed blocked after A landed by hand, as only a retry of A gave B back. The next turn gives B back
# (its blocked line closed by the retry's time) and picks it.
t_pwhandland() {
  local b
  pwhandland; b=$(pwcard "$PWB")
  [ "$(cat "$T/$CASE/run.out")" = "pick: $b 0 false" ] && [ "$b" != "$PWB" ] \
    && jq -e --arg b "$PWB" 'select(.card == $b and .step == "blocked") | .retriedAt | strings' "$ST/retried.jsonl" > /dev/null \
    || fail "after A landed by hand, the next turn did not give B back and pick it: $(cat "$T/$CASE/run.out") $(st "select(.card == \"$PWB\")")"
}

# Bug it catches: the card B was blocked as, waiting on A, counted as B's first try (its entry's was), so B's first
# build, once blocked, went to the owner with no automatic retry (TCRETRY) that any first build gets.
t_pwfirsttry() {
  local b
  pwhandland; b=$(pwcard "$PWB")
  [ "$(cat "$T/$CASE/run.out")" = "pick: $b 0 false" ] || fail "after A landed, B was not picked: $(cat "$T/$CASE/run.out")"
  fx_in "append \"\$(line $b 0 blocked ok '{\"reason\":\"the build failed\"}')\""; [ "$RC" = 0 ] || fail "B's build could not be blocked: $(cat "$T/$CASE/run.out")"
  pwpick
  jq -e --arg b "$b" 'select(.card == $b and .step == "blocked") | .retriedWhy | strings | startswith("retried once with its kept work")' "$ST/retried.jsonl" > /dev/null \
    || fail "B's first build, blocked, was not retried once: $(st "select(.card == \"$b\")") $(grep -F "$b" "$ST/retried.jsonl" 2>&1)"
}

# Bug it catches: Retry of B (the Needs you action on the blocked part) gave B back alone, so the next turn blocked it
# again on A, still shut. It retries A, which gives B back.
t_pwretrypart() {
  local out
  pwshut; pwpick
  out=$(loop retry "$PWB" 2>&1)
  grep -qF "card $PWA can be picked again" <<<"$out" && [ -z "$(st "select(.card == \"$PWA\" or .card == \"$PWB\")")" ] \
    || fail "retry $PWB did not retry A and give both back: $out $(st "select(.card == \"$PWA\" or .card == \"$PWB\")")"
}

# D3. Bug it catches: a sibling not known to be shut counted as shut, so a part was blocked while its sibling could
# still land. A's closed line does not read (cut short): the pick runs (pwpick() prints nothing when it fails), and B
# waits, as before, neither blocked nor picked.
t_pwunread() {
  pwsetup "{\"card\":\"$PWA\",\"issue\":0,\"step\":\"closed\",\"reason\":\"shut by"
  pwpick
  [ "$(cat "$T/$CASE/run.out")" = 'pick: ' ] && [ -z "$(st "select(.card == \"$PWB\")" 2>/dev/null)" ] \
    || fail "with A's last line unread, B was picked or blocked: $(cat "$T/$CASE/run.out") $(grep -F "$PWB" "$ST/cards.jsonl")"
}

# D4. Bug it catches: the part waited out of sight. Needs you (needsYou.blocked) and `foreman status`
# (watch-conveyor.sh --status, on the engine's own snapshot) list B under blocked with the reason.
t_pwstatus() {
  local snap out
  pwshut; pwpick
  snap=$T/$CASE/snap.json; loop snapshot --fresh > "$snap" || fail "the snapshot failed"
  [ "$(jq -c --arg b "$PWB" '[.needsYou.blocked[] | select(.card == $b) | .reason]' "$snap")" = "$(jq -cn --arg r "$PWWHY" '[$r]')" ] \
    || fail "Needs you does not list B blocked with the reason: $(jq -c .needsYou.blocked "$snap")"
  mkdir -p "$T/$CASE/xdg/conveyor" && jq -n --arg m "$R" '{records: [{repo: "alpha", main: $m}]}' > "$T/$CASE/xdg/conveyor/host.json" || fail "the host file could not be written"
  out=$(XDG_CONFIG_HOME=$T/$CASE/xdg CONVEYOR_FOREMAN_DIR=$T/$CASE/foreman CONVEYOR_FOREMAN_ASK="cat $snap" CONVEYOR_MAIN=$R bash "$SRC/foreman/watch-conveyor.sh" --status 2>&1)
  grep -F "(card $PWB)" <<<"$out" | grep -qF "is blocked since" && grep -qF "$PWWHY" <<<"$out" \
    || fail "foreman status (watch-conveyor.sh --status on the snapshot with B blocked) does not list B under blocked with the reason: $out"
}

#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: a landed card whose process was gone before it filed its follow-ups (revivefiling(), lib/gonewt.sh):
# each follow-up card with no GitHub issue that it filed is withdrawn before its filing ends. (Its issues: revive.test.sh.)
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/revive.sh"

# landedgone <card> <findings>...: card <card> of #7 landed, its filing open, its process gone; its review has <findings>.
landedgone() {
  local ended c=$1; shift
  setup "[$(issue 7 2026-01-01)]"
  sleep 0 & ended=$!; wait $ended # sleep: a stand-in for the card's process, ended
  gonecard "$c" 7 $ended "$(date)" land
  jq -cn --arg c "$c" '{card: $c, issue: 7, time: "2026-01-01T00:01:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "abc1234", reason: "", step: "landed", filing: true}' >> "$ST/cards.jsonl"
  mkdir -p "$T/$CASE/cards"; printf '%s\n' "$@" 'VERDICT: NO-GO' > "$T/$CASE/cards/$c.review"
}
# Code for fx_in, before its commands: gh_write() runs as before, but once GitHub has made the <n>th issue (a line of
# $STUB/filed), it kills the shell fx_in runs and each subshell down to its own, as a stop right after that create.
stopaftercreate() { # <n>
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  printf '%s; ' 'top=$BASHPID; eval "$(declare -f gh_write | sed "1s/gh_write/gh_write0/")"
    gh_write() { local o rc p pids=(); o=$(gh_write0 "$@"); rc=$?; [ "$(wc -l < "$STUB/filed" 2>/dev/null)" -ge '"$1"' ] || { printf "%s\n" "$o"; return $rc; }
      p=$BASHPID; while [ -n "$p" ] && [ "$p" -gt 1 ] && [ "$p" != "$top" ]; do pids+=("$p"); p=$(ps -o ppid= -p "$p" | tr -d " "); done; kill -KILL "$top" "${pids[@]}"; }'
}

# Review finding E2. Bug it catches: at the follow-up depth cap with rules.followupissues off, capheals() filed a P1
# finding of landed card c as a card with no GitHub issue (healscap() prints its card id) and kept the id in memory
# alone; the process stopped before its filed line (here record() ends the shell), so revivefiling() found nothing to
# withdraw, blocked c, and the follow-up card stayed queued. capheals() now notes the id in <card>.fucards as well.
t_revivefilingcapcard() {
  local c=c20260101T000000-t-7
  landedgone $c '[P1] a.txt:1 wrong word'
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'tcadd "" "wrong word" "[P1] a.txt:1 wrong word" held "Follow-up of #7" > "$STUB/cid" || exit 8
    healscap() { cat "$STUB/cid"; }; record() { exit 7; }
    echo "[P1] a.txt:1 wrong word" | capheals '"$c"' 7 "{}"'
  [ "$RC" = 7 ] && [ -s "$STUB/cid" ] || fail "the follow-up card could not be added, or capheals() did not reach its filed line (exit $RC): $(cat "$T/$CASE/run.out")"
  fx_in 'revivefiling ""'
  [ "$RC" = 0 ] && [ "$(st "select(.card == \"$c\" and .step == \"blocked\") | .filing")" = true ] \
    && jq -e --arg i "$(cat "$STUB/cid")" '.cards | all(.id != $i)' "$ST/testactions/cards.json" > /dev/null \
    || fail "revivefiling did not withdraw the card $(cat "$STUB/cid"), which capheals() filed before the process stopped (exit $RC): $(st "select(.card == \"$c\")") $(cat "$ST/testactions/cards.json" "$T/$CASE/run.out")"
}

# Review finding F1. Bug it catches: at the follow-up depth cap, the real healscap() had GitHub create the P1 finding's
# issue, and the process stopped inside healscap(), right after the create (gh_write() kills the shell and each of its
# subshells, as a stop does), so <card>.fucards had no line and revivefiling() blocked c with the issue left open.
# healsharmone() now notes a pending line before the create, and unfile() finds the issue GitHub made by its title
# and card, and closes it. A pending line written after the create is never written here, so that order fails too.
t_revivefilingcapstop() {
  local c=c20260101T000000-t-7
  landedgone $c '[P1] a.txt:1 wrong word'; touch "$STUB/list-filed"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in "$(stopaftercreate 1)"'echo "[P1] a.txt:1 wrong word" | capheals '"$c"' 7 "{}"'
  [ "$RC" = 137 ] && [ "$(jq -r .number "$STUB/filed" 2>&1)" = 100101 ] || fail "healscap() did not file the P1 finding, or the stop did not come after its create (exit $RC): $(cat "$T/$CASE/run.out")"
  fx_in 'revivefiling ""'
  [ "$RC" = 0 ] && grep -qxF 100101 "$STUB/closed" 2>/dev/null && [ "$(st "select(.card == \"$c\" and .step == \"blocked\") | .filing")" = true ] \
    || fail "revivefiling did not withdraw #100101, which GitHub made before healscap() returned (exit $RC): $(st "select(.card == \"$c\")") $(cat "$T/$CASE/cards/$c.fucards" "$T/$CASE/run.out" 2>&1)"
}

# Review finding F1. Bug it catches: followups() had GitHub create a follow-up issue, and its reply was lost (as when
# the process stops right after the create), so no line named the issue and the failed filing withdrew nothing.
# fufile() now notes a pending line before the create, which unfile() reads to close the issue GitHub made.
t_revivefilinglostreply() {
  local c=c20260101T000000-t-7
  landedgone $c '[P2] a.txt:1 wrong word'; touch "$STUB/list-filed"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'eval "$(declare -f gh_write | sed "1s/gh_write/gh_write0/")"; gh_write() { gh_write0 "$@" > /dev/null; }
    followups '"$c"' "$(jq -c ".[0]" "$STUB/issues.json")" "$CARDS/'"$c"'.review"'
  [ "$RC" != 0 ] && [ "$(jq -r .number "$STUB/filed" 2>&1)" = 100101 ] && grep -qxF 100101 "$STUB/closed" 2>/dev/null \
    || fail "followups() did not withdraw #100101, whose create reply was lost (exit $RC): $(cat "$STUB/closed" "$T/$CASE/run.out" 2>&1)"
}

# Review finding E2. Bug it catches: one group of four findings, two follow-ups of FUMAX (here 2) with one title; the
# process stopped right after GitHub made the second, before its number was noted. Each pending line of the first
# issue matched the second too, so .withdrawn put all four findings under #100102. Now each finding is under its own.
t_revivefilingsametitle() {
  local c=c20260101T000000-t-7 f=('[P2] a.txt:1 one' '[P2] a.txt:2 two' '[P2] a.txt:3 three' '[P2] a.txt:4 four')
  landedgone $c "${f[@]}"; touch "$STUB/list-filed"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in "$(stopaftercreate 2)"'FUMAX=2; followups '"$c"' "$(jq -c ".[0]" "$STUB/issues.json")" "$CARDS/'"$c"'.review"'
  [ "$RC" = 137 ] && [ "$(jq -sr 'map(.title) | unique | length' "$STUB/filed" 2>&1)" = 1 ] \
    || fail "followups() did not file two follow-ups of one title before the stop (exit $RC): $(cat "$STUB/filed" "$T/$CASE/run.out" 2>&1)"
  fx_in 'revivefiling ""'
  [ "$RC" = 0 ] && [ "$(sort "$ST/kept/$c/$c.withdrawn" 2>&1)" = "#100101 ${f[0]}"$'\n'"#100101 ${f[1]}"$'\n'"#100102 ${f[2]}"$'\n'"#100102 ${f[3]}" ] \
    || fail "revivefiling put the findings under the wrong withdrawn issue (exit $RC): $(cat "$ST/kept/$c/$c.withdrawn" "$T/$CASE/run.out" 2>&1)"
}

# Review finding E3. Bug it catches: tcdrop() returned 0 when its write of the record failed (here <record>.new is a
# folder), so unfile() counted the follow-up card withdrawn, removed <card>.fucards, and revivefiling() ended the
# filing with the card still queued. Now the card stays as it was and its .fucards line is kept for the next try.
t_revivefilingdropfail() {
  local c=c20260101T000000-t-7 id
  landedgone $c '[P2] a.txt:1 wrong word'
  fx_in 'tcadd "" "wrong word" "[P2] a.txt:1 wrong word" held "Follow-up of #7"'; id=$(cat "$T/$CASE/run.out")
  [ "$RC" = 0 ] && [ -n "$id" ] || fail "the follow-up card could not be added (exit $RC): $id"
  printf '%s\t[P2] a.txt:1 wrong word\n' "$id" > "$T/$CASE/cards/$c.fucards"; mkdir "$ST/testactions/cards.json.new"
  fx_in 'revivefiling ""'
  [ "$RC" = 0 ] && [ -z "$(st "select(.card == \"$c\" and .step == \"blocked\")")" ] && [ "$(cat "$T/$CASE/cards/$c.fucards" 2>&1)" = "$id"$'\t[P2] a.txt:1 wrong word' ] \
    && jq -e --arg i "$id" 'any(.cards[]; .id == $i)' "$ST/testactions/cards.json" > /dev/null \
    || fail "revivefiling ended the filing of $c though its card $id could not be taken out of the record (exit $RC): $(st "select(.card == \"$c\")") $(cat "$T/$CASE/cards/$c.fucards" 2>&1) $(cat "$T/$CASE/run.out")"
  rmdir "$ST/testactions/cards.json.new"
}

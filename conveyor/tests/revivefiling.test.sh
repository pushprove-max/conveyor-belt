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
# Code for fx_in, as stopaftercreate's: the shell is killed when tcput() is asked to queue a card with no GitHub
# issue, <when> it has queued it (after) or before it does (before).
stopqueue() { # <when>
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  printf '%s; ' 'top=$BASHPID; eval "$(declare -f tcput | sed "1s/tcput/tcput0/")"
    tcput() { local p pids=(); '"$([ "$1" = before ] || echo 'tcput0 "$@" || return;')"' p=$BASHPID; while [ -n "$p" ] && [ "$p" -gt 1 ] && [ "$p" != "$top" ]; do pids+=("$p"); p=$(ps -o ppid= -p "$p" | tr -d " "); done; kill -KILL "$top" "${pids[@]}"; }'
}
# A power cut, modelled on one file each: code for fx_in that copies each file `stdb sync` puts on disk to <file>.disk,
# and powercut <file>, which then gives the file back as it was at its last sync (none: it is lost).
ondisk() {
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  printf '%s; ' 'eval "$(declare -f stdb | sed "1s/stdb/stdb0/")"; stdb() { stdb0 "$@" || return; [ "$1" != sync ] || [ ! -f "$2" ] || cp "$2" "$2.disk"; }'
}
powercut() { if [ -f "$1.disk" ]; then cp "$1.disk" "$1"; else rm -f "$1"; fi; }
# Code for fx_in: landfile()'s locals (cardland(), lib/cardland.sh) for landed card <card> of #7, with <dec>, its
# findings at the depth cap (none: its last review's follow-ups are filed).
landfilein() { # <card> [<dec>]
  printf 'c=%q n=7 wt=$CARDS/%q issue=$(jq -c ".[0]" "$STUB/issues.json") fileup=%q dec=%q ended="" res=NO-GO earlyend=""; landfile' "$1" "$1" "$([ -n "${2:-}" ] || echo 1)" "${2:-}"
}

# Review finding (cardland.sh:645). Bug it catches: followups() filed #100101, then GitHub refused the next create
# and the close of #100101. landfile() blocked the card anyway, which ended its filing (a blocked line), and
# revivefiling() skips a blocked card, so an issue that depends on #7 could start with #100101 still open. Now the
# card is not blocked while a follow-up is left in <card>.fucards; revivefiling() withdraws it once GitHub takes the
# close, and blocks the card then.
t_revivefilingshutfail() {
  local c=c20260101T000000-t-7
  landedgone $c '[P2] a.txt:1 one' '[P2] a.txt:2 two'
  echo '[ "$n" != 100102 ] || { echo "gh: HTTP 503" >&2; exit 1; }' > "$STUB/create-cmd"
  echo 'echo "gh: HTTP 503" >&2; exit 1' > "$STUB/close-cmd"
  fx_in "FUMAX=1; $(landfilein $c)"
  [ "$RC" != 0 ] && [ "$(jq -r .number "$STUB/filed" 2>&1)" = 100101 ] && [ -z "$(st "select(.card == \"$c\" and .step == \"blocked\")")" ] \
    && grep -q '^#100101'$'\t' "$T/$CASE/cards/$c.fucards" \
    || fail "landfile() ended the filing of $c with #100101 open (exit $RC): $(st "select(.card == \"$c\")") $(cat "$T/$CASE/cards/$c.fucards" "$T/$CASE/run.out" 2>&1)"
  rm -f "$STUB/close-cmd"
  fx_in 'revivefiling ""'
  [ "$RC" = 0 ] && grep -qxF 100101 "$STUB/closed" && [ "$(st "select(.card == \"$c\" and .step == \"blocked\") | .filing")" = true ] \
    || fail "revivefiling did not withdraw #100101 and block $c once GitHub took the close (exit $RC): $(st "select(.card == \"$c\")") $(cat "$T/$CASE/run.out")"
}

# Review finding (cardland.sh:662). Bug it catches: at the follow-up depth cap, GitHub made the P1 finding's issue but
# its reply was lost, so capheals() failed, and landfile() blocked the card with no unfile(): the pending line was
# never read, and #100101 stayed open, named on no line. Now landfile() withdraws it before it blocks.
t_revivefilingcaplost() {
  local c=c20260101T000000-t-7
  landedgone $c '[P1] a.txt:1 wrong word'; touch "$STUB/list-filed"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'eval "$(declare -f gh_write | sed "1s/gh_write/gh_write0/")"; gh_write() { gh_write0 "$@" > /dev/null; }; '"$(landfilein $c '[P1] a.txt:1 wrong word')"
  [ "$RC" != 0 ] && [ "$(jq -r .number "$STUB/filed" 2>&1)" = 100101 ] && grep -qxF 100101 "$STUB/closed" 2>/dev/null \
    && [ "$(st "select(.card == \"$c\" and .step == \"blocked\") | .filing")" = true ] \
    || fail "landfile() blocked $c with #100101, whose create reply was lost, still open (exit $RC): $(st "select(.card == \"$c\")") $(cat "$STUB/closed" "$T/$CASE/run.out" 2>&1)"
}

# Review findings (fufile.sh:34, E1, E4). Bugs it catches: with rules.followupissues off, capheals() queued the P1
# finding as a card with no GitHub issue before a line of <card>.fucards on disk named it, so a power cut after the
# queue left revivefiling() nothing to withdraw (E4: the pending line not synced before tcput()); and revivefiling()
# took the card out of the queue without a sync, then wrote the parent's blocked line, so a power cut kept the card
# queued while the blocked line ended the filing (E1: tcdrop() not synced). Each power cut here keeps only what was
# synced (ondisk(), powercut()); the queued card is taken as on disk, the worst case.
t_revivefilingcapqueued() {
  local c=c20260101T000000-t-7 q
  landedgone $c '[P1] a.txt:1 wrong word'; q=$ST/testactions/cards.json
  loop control rules followupissues=off > /dev/null || fail "control rules did not take followupissues=off"
  fx_in "$(ondisk)$(stopqueue after)"'echo "[P1] a.txt:1 wrong word" | capheals '"$c"' 7 "{}"'
  [ "$RC" = 137 ] && jq -e '[.cards[] | select(.card == null)] | length == 1' "$q" > /dev/null \
    || fail "capheals() did not queue the P1 finding's card before the stop (exit $RC): $(cat "$q" "$T/$CASE/run.out" 2>&1)"
  powercut "$T/$CASE/cards/$c.fucards"; cp "$q" "$q.disk"
  fx_in "$(ondisk)"'revivefiling ""'
  powercut "$q"
  [ "$RC" = 0 ] && jq -e '.cards | length == 0' "$q" > /dev/null && [ "$(st "select(.card == \"$c\" and .step == \"blocked\") | .filing")" = true ] \
    || fail "after the power cuts, the card capheals() queued is still queued, or $c not blocked (exit $RC): $(cat "$q") $(st "select(.card == \"$c\")") $(cat "$T/$CASE/run.out")"
}

# Review finding (fufile.sh:72, F1). Bug it catches: with rules.followupissues off and only a pending `~` line,
# tcdrop() took the card out of the record but its sync failed; on the next turn fulost() found no card of the title
# in the record and returned 0 with no sync, so the parent's blocked line was synced and a power cut brought the card
# back queued under a blocked parent. fulost() now syncs the record on that path too.
t_revivefilingsyncretry() {
  local c=c20260101T000000-t-7 q
  landedgone $c '[P1] a.txt:1 wrong word'; q=$ST/testactions/cards.json
  loop control rules followupissues=off > /dev/null || fail "control rules did not take followupissues=off"
  fx_in "$(stopqueue after)"'echo "[P1] a.txt:1 wrong word" | capheals '"$c"' 7 "{}"'
  [ "$RC" = 137 ] && grep -q '^~' "$T/$CASE/cards/$c.fucards" && jq -e '[.cards[] | select(.card == null)] | length == 1' "$q" > /dev/null \
    || fail "capheals() did not leave a pending ~ line and a queued card (exit $RC): $(cat "$T/$CASE/cards/$c.fucards" "$q" 2>&1)"
  cp "$q" "$q.disk"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'eval "$(declare -f stdb | sed "1s/stdb/stdb0/")"; stdb() { [ "$1:$2" != "sync:$TACARDS" ] || return 1; stdb0 "$@"; }; revivefiling ""'
  [ -z "$(st "select(.card == \"$c\" and .step == \"blocked\")")" ] && jq -e '.cards | length == 0' "$q" > /dev/null \
    || fail "the first revivefiling did not take the card out of the record unsynced and keep $c unblocked (exit $RC): $(cat "$q") $(st "select(.card == \"$c\")")"
  fx_in "$(ondisk)"'revivefiling ""'
  powercut "$q"
  [ "$RC" = 0 ] && jq -e '.cards | length == 0' "$q" > /dev/null && [ "$(st "select(.card == \"$c\" and .step == \"blocked\") | .filing")" = true ] \
    || fail "after the failed sync and a power cut, the withdrawn card is queued again, or $c not blocked (exit $RC): $(cat "$q") $(st "select(.card == \"$c\")") $(cat "$T/$CASE/run.out")"
}

# Review finding E2. Bug it catches: with rules.followupissues off, a stop after the pending line of the P1 finding's
# card was on disk and before tcput() queued it left a line that revivefiling() looked up on GitHub too, so a GitHub
# that could not be read kept the filing open, and each dependent waiting, though no follow-up was made. Now the line
# says it is a card's, and only the queue is read.
t_revivefilingcaplocal() {
  local c=c20260101T000000-t-7
  landedgone $c '[P1] a.txt:1 wrong word'
  loop control rules followupissues=off > /dev/null || fail "control rules did not take followupissues=off"
  fx_in "$(stopqueue before)"'echo "[P1] a.txt:1 wrong word" | capheals '"$c"' 7 "{}"'
  [ "$RC" = 137 ] && [ -s "$T/$CASE/cards/$c.fucards" ] || fail "capheals() did not stop at the queue with its pending line written (exit $RC): $(cat "$T/$CASE/run.out")"
  echo 'echo "gh: HTTP 503" >&2; exit 1' > "$STUB/list-cmd"
  fx_in 'revivefiling ""'
  [ "$RC" = 0 ] && [ "$(st "select(.card == \"$c\" and .step == \"blocked\") | .filing")" = true ] \
    || fail "revivefiling kept $c's filing open on a GitHub it could not read, with no follow-up made (exit $RC): $(st "select(.card == \"$c\")") $(cat "$T/$CASE/cards/$c.fucards" "$T/$CASE/run.out" 2>&1)"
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

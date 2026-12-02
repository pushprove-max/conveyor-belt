#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the one-time pass that asks the judge the way of healing (heal) of each open self-heals entry written
# before the judge named it (healsrejudge(), lib/healsrejudge.sh; its mark HEALSHEALED, lib/paths.sh). Bug they catch:
# the entries listed before the judge named heal stayed with no way of healing, or the pass called the model at every turn.
# judging() is helpers/judge.sh's; heals() helpers/heals.sh's. setup() marks the pass as run: each case takes the mark off.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/heals.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/judge.sh"

# The list of these cases: a and b open self-heals entries with no way of healing (their why names none); c one with
# heal again; d one with no way that a batch card holds; e a harm entry with no way. Only a and b go to the judge.
rjlist() {
  local l='{"card": "c1-7", "issue": 7, "repo": "r", "area": "area:engine", "why": "w", "effect": "self-heals", "from": "review"}'
  jq -c '. + {id: "h-a", finding: "F-a the count is off"}' <<<"$l"
  jq -c '. + {id: "h-b", finding: "F-b the label is old"}' <<<"$l"
  jq -c '. + {id: "h-c", finding: "F-c a step runs twice", heal: "again"}' <<<"$l"
  jq -c '. + {id: "h-d", finding: "F-d held by a batch", batched: 100101}' <<<"$l"
  jq -c '. + {id: "h-e", finding: "F-e a record is lost", effect: "harm"}' <<<"$l"
}
rjstart() { judging '[]'; rm -f "$ST/selfheals.healed"; rjlist > "$ST/selfheals.jsonl"; } # a judge case with the list and no mark
rjheals() { heals '[.id, (.heal // "-")] | join(":")' | paste -sd' ' -; } # each entry's id and heal, in list order
rjcalls() { { wc -l < "$STUB/judges"; } 2>/dev/null || echo 0; } # how many judge calls the stub took

# The Done-when case: of three open entries, two with no way of healing go to the judge in one call and both get its
# answers; the one with heal, the batched one and the harm one are not sent and do not change. The mark is written,
# and a second run calls no model. Bug: an entry with a way, or one a batch card holds, was sent or changed, or the
# pass ran again after its mark.
t_healsrejudge() {
  rjstart
  printf '%s\n' 'F1: wait' 'F2: text' > "$STUB/judge.1"
  fx_in 'healsrejudge'
  [ "$RC" = 0 ] && [ "$(rjcalls)" = 1 ] && [ "$(rjheals)" = 'h-a:wait h-b:text h-c:again h-d:- h-e:-' ] && [ "$(cat "$ST/selfheals.healed")" = 1 ] \
    || fail "healsrejudge on the list of h-a to h-e (judge: $(cat "$STUB/judge.1")) did not fill h-a and h-b alone in one call and write the mark (rc $RC, calls $(rjcalls)): $(rjheals) $(cat "$T/$CASE/run.out")"
  grep -q 'F1 F-a the count is off' "$STUB/judge-asked" && grep -q 'F2 F-b the label is old' "$STUB/judge-asked" && ! grep -q 'F-[cde]' "$STUB/judge-asked" \
    || fail "the judge was not given h-a and h-b alone: $(cat "$STUB/judge-asked")"
  grep -q 'filled heal on 2 entries' "$T/$CASE/run.out" || fail "healsrejudge did not say it filled 2 entries: $(cat "$T/$CASE/run.out")"
  jq -c 'del(.heal)' "$ST/selfheals.jsonl" > "$ST/selfheals.new" && mv -f "$ST/selfheals.new" "$ST/selfheals.jsonl" || fail "the heals could not be taken off"
  fx_in 'healsrejudge'
  [ "$RC" = 0 ] && [ "$(rjcalls)" = 1 ] || fail "healsrejudge after its mark called the judge again (rc $RC, calls $(rjcalls)): $(cat "$T/$CASE/run.out")"
}

# A judge call that fails writes no mark and no heal, and the pass does not run again within the hour, also in a new
# engine shell (each fx_in is one, as the loop's restart is); after the hour it does. Bug: a failed pass wrote its
# mark, so the entries never got a way; or it called the model at every turn, or again at once after a restart.
t_healsrejudgefail() {
  rjstart
  echo 'exit 1' > "$STUB/judge-cmd"
  fx_in 'healsrejudge'
  [ "$RC" = 1 ] && [ "$(rjcalls)" = 1 ] && [ ! -e "$ST/selfheals.healed" ] && [ "$(rjheals)" = 'h-a:- h-b:- h-c:again h-d:- h-e:-' ] \
    || fail "healsrejudge with a failing judge (judge-cmd: exit 1) did not fail with one call, no mark and no heal (rc $RC, calls $(rjcalls)): $(rjheals) $(cat "$T/$CASE/run.out")"
  fx_in 'healsrejudge'
  [ "$RC" = 0 ] && [ "$(rjcalls)" = 1 ] || fail "healsrejudge in a new shell within the hour after a failed pass called the judge again (rc $RC, calls $(rjcalls)): $(cat "$T/$CASE/run.out")"
  fx_in 'touch -t "$(p_date "@$(($(date +%s) - 3601))" +%Y%m%d%H%M.%S)" "$HEALSHEALTRY" && healsrejudge'
  [ "$RC" = 1 ] && [ "$(rjcalls)" = 2 ] || fail "healsrejudge an hour after a failed pass did not call the judge again (rc $RC, calls $(rjcalls)): $(cat "$T/$CASE/run.out")"
}

# The judge's answer is read as an allowlist: a way not of the five (F1's only line), a number past the call's
# findings (F4) and a finding given two ways (F2) fill nothing; a line with a list mark and a full stop (F3, h-f added
# to the list) is read. The call answered, so the mark is written. Bug: an unknown way, a doubtful answer or one past
# the call was written, or a mark was not written after every call answered.
t_healsrejudgeodd() {
  rjstart
  jq -c 'select(.id == "h-a") | .id = "h-f" | .finding = "F-f a note is late"' "$ST/selfheals.jsonl" >> "$ST/selfheals.jsonl" || fail "h-f could not be added"
  printf '%s\n' 'F1: nope' 'F2: wait' 'F2 extra' '- F3 docs.' 'F4: wait' > "$STUB/judge.1"
  fx_in 'healsrejudge'
  [ "$RC" = 0 ] && [ "$(rjheals)" = 'h-a:- h-b:- h-c:again h-d:- h-e:- h-f:docs' ] && [ "$(cat "$ST/selfheals.healed")" = 1 ] \
    || fail "healsrejudge with the answer $(paste -sd'|' "$STUB/judge.1") did not fill h-f alone with docs and write the mark (rc $RC): $(rjheals) $(cat "$T/$CASE/run.out")"
}

# The weak point: a pass read that it was due, and before it took the pass's lock an earlier pass (an old loop's,
# after a restart) failed and wrote the retry time, then let the lock go. flock, the call between the two, stands for
# that earlier pass: it writes HEALSHEALTRY, then locks. What must stay true: no judge call within the hour of a failed
# pass. Bug it catches: the pass read the retry time only before its lock, so it called the judge at once.
t_healsrejudgelate() {
  rjstart
  printf '%s\n' 'F1: wait' 'F2: text' > "$STUB/judge.1"
  fx_in 'flock() { [ -e "$HEALSHEALTRY" ] || : > "$HEALSHEALTRY"; command flock "$@"; }; healsrejudge'
  [ "$RC" = 0 ] && [ "$(rjcalls)" = 0 ] && [ ! -e "$ST/selfheals.healed" ] && [ "$(rjheals)" = 'h-a:- h-b:- h-c:again h-d:- h-e:-' ] \
    || fail "healsrejudge, with a failed pass's retry time written just before it took its lock, called the judge or filled heal (rc $RC, calls $(rjcalls)): $(rjheals) $(cat "$T/$CASE/run.out")"
}

# The commands of t_healsrejudgesight, in the engine shell: the loop's call starts the pass; once the judge is asked
# (the stub writes to the fifo asked, then waits on go), a sighting of h-b with heal again comes through healsadd()
# under the list's lock (flock -n, so a held lock is seen, not waited for), and the judge is then let go.
rjsight() {
  jq -c --arg r "$REPO" '.repo = $r' "$SELFHEALS" > "$SELFHEALS.new" && mv -f "$SELFHEALS.new" "$SELFHEALS" || { echo "no repo"; exit 1; }
  healsrejudgeturn; echo "turn returned"
  exec 3<>"$d/asked"; read -r -t 30 _ <&3 || { echo "the judge was not asked"; exit 1; }
  local -A mine=() took=(); local running runcards; cardsrun; echo "running $running of ${#mine[@]} held (${#took[@]} taken over):${runcards//$'\n'/ }"
  ( flock() { command flock -n "$@" || { : > "$d/blocked"; return 1; }; }; healsadd c1-7 7 area:engine w 'F-b the label is old' review self-heals again ); echo "add $?"
  exec 4<>"$d/go"; echo go >&4; wait "$HEALSREJUDGER"; echo "pass $?"
}
# The weak point: the judge runs, and a new sighting (healsadd(), the real writer) gives h-b a way. What must stay
# true: the pass holds neither the loop's turn nor the list's lock while the judge runs, it is not counted as a card
# (cardsrun(), lib/run.sh, with no card held), and its write keeps the way the sighting gave. Bug it catches: the turn
# waited minutes in the judge (where a signal to the loop ended it), the pass took a builder slot, the lock held over
# the call blocked the sighting, or the pass wrote over the sighting's way. FIFOs hold the judge at that point.
t_healsrejudgesight() {
  local d=$T/$CASE
  rjstart
  mkfifo "$d/asked" "$d/go" || fail "the case's fifos were not made"
  printf '%s\n' 'F1: wait' 'F2: text' > "$STUB/judge.1"
  printf 'exec 3<>%q 4<>%q; echo asked >&3; if read -r -t 30 _ <&4; then echo released; else echo "timed out"; fi >> %q\n' "$d/asked" "$d/go" "$d/judgelog" > "$STUB/judge-cmd"
  fx_in "d=$d; $(declare -f rjsight); rjsight"
  [ "$(cat "$d/judgelog")" = released ] && grep -q '^add 0$' "$d/run.out" && grep -q '^pass 0$' "$d/run.out" && [ ! -e "$d/blocked" ] \
    && grep -qx 'running 0 of 0 held (0 taken over):' "$d/run.out" && [ "$(rjheals)" = 'h-a:wait h-b:again h-c:again h-d:- h-e:-' ] \
    || fail "a sighting of h-b (heal again) while the judge ran was blocked or overwritten, the pass was counted as a card, or the turn waited for the judge (judge: $(cat "$d/judgelog" 2>&1); blocked: $([ -e "$d/blocked" ] && echo yes)): $(rjheals) $(cat "$d/run.out")"
}

# A list of 41 entries whose findings pass Linux's 128 KiB limit for one argument goes to the judge in two calls, of 40
# and of 1, and each gets its answer. Bug: all the entries went to jq as one argument, so the pass filled nothing on a
# real list of some hundred entries; or the calls were not cut at 40.
t_healsrejudgebig() {
  judging '[]'; rm -f "$ST/selfheals.healed"
  jq -cn '"x" * 4000 as $x | range(1; 42) | {id: "h-\(.)", card: "c1-7", issue: 7, repo: "r", why: "w", effect: "self-heals", from: "review", finding: "F-\(.) \($x)"}' > "$ST/selfheals.jsonl"
  seq 1 40 | sed 's/.*/F&: wait/' > "$STUB/judge.1"; echo 'F1: text' > "$STUB/judge.2"
  echo 'cp "$STUB/judge-asked" "$STUB/judge-asked.$(wc -l < "$STUB/judges")"' > "$STUB/judge-cmd" # each call's findings, kept apart
  fx_in 'healsrejudge'
  [ "$RC" = 0 ] && [ "$(rjcalls)" = 2 ] && [ "$(heals '.heal' | sort | uniq -c | awk '{print $2 $1}' | paste -sd' ' -)" = 'text1 wait40' ] \
    && [ "$(heals 'select(.id == "h-41") | .heal')" = text ] && [ "$(cat "$ST/selfheals.healed")" = 1 ] \
    || fail "healsrejudge on 41 entries of 4000-character findings did not fill 40 with wait and h-41 with text in two calls (rc $RC, calls $(rjcalls)): $(heals '.heal' | sort | uniq -c) $(cut -c1-300 "$T/$CASE/run.out")"
  [ "$(grep -o '^F[0-9]* F-[0-9]* ' "$STUB/judge-asked.1" | paste -sd' ' -)" = "$(seq 1 40 | sed 's/.*/F& F-& /' | paste -sd' ' -)" ] \
    || fail "the first call was not given h-1 to h-40 alone: $(grep -o '^F[0-9]* F-[0-9]* ' "$STUB/judge-asked.1" | paste -sd' ' -)"
  grep -q '^F1 F-41 ' "$STUB/judge-asked.2" && ! grep -q '^F2 ' "$STUB/judge-asked.2" || fail "the second call was not given h-41 alone: $(cut -c1-80 "$STUB/judge-asked.2")"
}

# An empty or missing list calls no judge, writes the mark and says nothing. Bug: the pass called the model with no
# findings, never wrote its mark (so it ran at every turn), or put a line in every new loop's log.
t_healsrejudgeempty() {
  judging '[]'; rm -f "$ST/selfheals.healed" "$ST/selfheals.jsonl"
  fx_in 'healsrejudge'
  [ "$RC" = 0 ] && [ "$(rjcalls)" = 0 ] && [ "$(cat "$ST/selfheals.healed")" = 1 ] && [ ! -s "$T/$CASE/run.out" ] \
    || fail "healsrejudge with no self-heals list called the judge, wrote no mark or said something (rc $RC, calls $(rjcalls)): $(cat "$T/$CASE/run.out")"
}

# turnask() runs the pass at a turn, as the loop does. The turn is called whole, as t_healsexpireturn does: a call of
# healsrejudge() alone cannot show that the turn calls it.
t_healsrejudgeturn() {
  rjstart
  printf '%s\n' 'F1: wait' 'F2: text' > "$STUB/judge.1"
  fx_in 'declare -A shuts=() mine=() took=(); cap=1 building=1 now=running inuse=1 running=1 sampled=$SECONDS old= nopack= nocli= mhold= guard= waits= issues= ctl=$(ctl)
    turnask; wait "$HEALSREJUDGER"'
  [ "$(rjheals)" = 'h-a:wait h-b:text h-c:again h-d:- h-e:-' ] && [ "$(cat "$ST/selfheals.healed")" = 1 ] \
    || fail "a turn did not run the pass that fills heal (rc $RC, calls $(rjcalls)): $(rjheals) $(cat "$T/$CASE/run.out")"
}

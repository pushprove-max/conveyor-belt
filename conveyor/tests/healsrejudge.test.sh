#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the one-time pass that asks the judge the way of healing (heal) of each open self-heals entry written
# before the judge named it (healsrejudge(), lib/healsrejudge.sh; its mark HEALSHEALED, lib/paths.sh). Bug they catch:
# the entries listed before the judge named heal stayed with no way of healing, or the pass called the model at every turn.
# The t_healsfixed cases: the pass after landings that closes the entries main now fixes (healsfixed()).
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
rjcalls() { local n; n=$(wc -l 2> /dev/null < "$STUB/judges") || n=0; echo "${n// /}"; } # how many judge calls the stub took (macOS wc pads the count with spaces)

# The Done-when case: of three open entries, two with no way of healing go to the judge in one call and both get its
# answers; the one with heal, the batched one and the harm one are not sent and do not change. The mark is written,
# and a second run calls no model. Bug: an entry with a way, or one a batch card holds, was sent or changed, or the
# pass ran again after its mark.
t_healsrejudge() {
  rjstart
  printf '%s\n' 'F1: wait' 'F2: text' > "$STUB/judge.1"
  fx_in 'healsrejudge'
  # The separate sort judge discarded its usage when the answer was read; #4530 preserves of: "sort".
  jq -se 'length == 1 and .[0].step.step == "judge" and .[0].step.of == "sort" and .[0].step.usage != null' "$ST/heals-spend.jsonl" >/dev/null \
    || fail "healsrejudge lost judge usage: $(cat "$ST/heals-spend.jsonl")"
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
  echo 'cp "$STUB/judge-asked" "$STUB/judge-asked.$(wc -l < "$STUB/judges" | tr -d " ")"' > "$STUB/judge-cmd" # each call's findings, kept apart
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

# A call of healsrejudge() alone cannot show that the turn calls it.
t_healsrejudgeturn() {
  rjstart
  printf '%s\n' 'F1: wait' 'F2: text' > "$STUB/judge.1"
  kturn
  [ "$(rjheals)" = 'h-a:wait h-b:text h-c:again h-d:- h-e:-' ] && [ "$(cat "$ST/selfheals.healed")" = 1 ] \
    || fail "a turn did not run the pass that fills heal (rc $RC, calls $(rjcalls)): $(rjheals) $(cat "$T/$CASE/run.out")"
}

# The pass that closes the entries main now fixes (healsfixed()). Its fixture: main holds a.sh (old_x=1, keep_y=2 and
# log `old`) and b.sh (old_b=1); card c9-9 then lands a commit that drops old_x=1 from a.sh and makes its last line
# log `new`, after the pass's mark (a.sh's first commit is $FXBASE). The list holds the entries
# <id>|<finding>[|batched] given; the judge's answer is $STUB/judge.1.
fxstart() { # <id>|<finding>[|batched]...
  local e s i t b
  judging '[]'; rm -f "$ST/selfheals.fixedmark" "$ST/selfheals.fixedtry" "$ST/selfheals.jsonl"
  printf 'old_x=1\nkeep_y=2\nlog `old`\n' > "$R/a.sh"; echo 'old_b=1' > "$R/b.sh"
  git -C "$R" add a.sh b.sh && git -C "$R" commit -qm base && FXBASE=$(git -C "$R" rev-parse HEAD) \
    && printf 'keep_y=2\nlog `new`\n' > "$R/a.sh" && git -C "$R" commit -qam 'Fix the count' \
    && s=$(git -C "$R" rev-parse HEAD) || fail "main's commits could not be made"
  echo '2026-12-01T00:00:00Z' > "$ST/selfheals.fixedmark"
  jq -cn --arg s "$s" '{card: "c9-9", issue: 9, step: "landed", time: "2026-12-02T10:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: $s, reason: ""}' >> "$ST/cards.jsonl"
  for e in "$@"; do
    IFS='|' read -r i t b <<<"$e"
    jq -cn --arg i "$i" --arg t "$t" --arg b "$b" '{id: $i, card: "c1-7", issue: 7, repo: "r", why: "w", effect: "cleanup", from: "review", finding: $t}
      + if $b == "" then {} else {batched: ($b | tonumber)} end' >> "$ST/selfheals.jsonl"
  done
}
fxids() { heals '.id' | paste -sd' ' -; } # the ids left on the list, in order

# Done when D1 and D2: of entries that name a.sh, the one whose quoted line a.sh no longer has is asked and, judged
# FIXED, leaves for the dropped record with why fixed and card c9-9; the one whose quoted line a.sh still has stays and
# is not asked; one that names only b.sh (not changed) and one a batch card holds stay and are not asked. The mark
# moves to the landed line. Bug: a fixed entry stayed on the list until it expired, so a batch
# card was sent to fix code already fixed; or an entry main still has, or of a file the card did not change, was asked.
# Its drop has batch false: the Board's batch sheet (listNow(), parts/heals-sheet.js) counted it as a batch filing.
t_healsfixed() {
  fxstart 'h-a|[P2] a.sh:1 the count is off. Proof: At a.sh:1: `old_x=1`' 'h-k|a.sh:2 the y is odd. Proof: At a.sh:2: `keep_y=2`' \
    'h-b|b.sh:1 the b is off. Proof: At b.sh:1: `old_x=1`' 'h-d|a.sh:1 held. Proof: At a.sh:1: `old_x=1`|100101'
  echo 'h-a FIXED c9-9' > "$STUB/judge.1"
  fx_in 'healsfixed'
  [ "$RC" = 0 ] && [ "$(rjcalls)" = 1 ] && [ "$(fxids)" = 'h-k h-b h-d' ] \
    && [ "$(jq -r 'select(.id == "h-a") | "\(.dropped.why) \(.dropped.filed) \(.dropped.batch)"' "$ST/healsdropped.jsonl")" = 'fixed c9-9 false' ] \
    && [ "$(cat "$ST/selfheals.fixedmark")" = '2026-12-02T10:00:00Z c9-9' ] \
    || fail "healsfixed after c9-9 changed a.sh (judge: h-a FIXED) did not close h-a alone as fixed by c9-9 in one call and move the mark (rc $RC, calls $(rjcalls)): list $(fxids); dropped $(cat "$ST/healsdropped.jsonl" 2>&1); mark $(cat "$ST/selfheals.fixedmark") $(cat "$T/$CASE/run.out")"
  grep -q '^h-a: ' "$STUB/judge-asked" && grep -q 'Landed card: c9-9: Fix the count' "$STUB/judge-asked" && ! grep -q '^h-[kbd]: ' "$STUB/judge-asked" \
    || fail "the judge was not asked about h-a alone, with c9-9 and its subject: $(cat "$STUB/judge-asked")"
}
# The two jqs that read the fixed file in healsfixed()'s write under the list's lock (the card list, and each card's
# fixed ids, `jq -sc .`; each is given "$w/fixed") run on until the expiry writes (jqlinger), as a loaded machine can leave them. Bug it catches:
# either jq kept the lock's fd 9, so the turn's healsexpire() (flock -n), run after the pass, found the list locked and
# h-old (31 days, self-heals) stayed.
t_healsfixedlockfree() {
  fxstart 'h-a|[P2] a.sh:1 the count is off. Proof: At a.sh:1: `old_x=1`'
  jq -cn '{id: "h-old", card: "c1-7", issue: 7, repo: "r", why: "w", effect: "self-heals", from: "review", finding: "F-old", time: "2026-10-31T00:00:00Z"}' >> "$ST/selfheals.jsonl"
  echo 'h-a FIXED c9-9' > "$STUB/judge.1"
  fx_in 'export WAIT_CEILING=10; jqlinger "/fixed" "[ -s \"\$HEALSDROPPED\" ] && grep -q h-old \"\$HEALSDROPPED\""
    healsfixed; echo "fixed $?"; CONVEYOR_NOW=$(jq -rn "\"2026-12-01T00:00:00Z\" | fromdateiso8601") healsexpire; echo "expire $?"'
  grep -qx 'fixed 0' "$T/$CASE/run.out" && [ "$(fxids)" = '' ] && [ "$(jq -r .id "$ST/healsdropped.jsonl" | paste -sd' ' -)" = 'h-a h-old' ] \
    || fail "healsexpire right after healsfixed (its card jq still running) did not expire h-old: list $(fxids); dropped $(cat "$ST/healsdropped.jsonl" 2>&1) $(cat "$T/$CASE/run.out")"
}

# Move the scan clock past the cooldown without changing the cursor or the input records.
fxnext() {
  touch -t 200001010000 "$ST/selfheals.fixedmark.scan" || fail "could not age the scan"
  fx_in "$1"
}

fxunchanged() {
  fxnext 'turncards() { echo read >> "$STUB/reads"; return 1; }; healsfixed'
  [ "$RC" = 0 ] && [ ! -e "$STUB/reads" ] || fail "unchanged pass read card history"
}
# Closing an entry must not invalidate the pass's own scan.
t_healsfixedclean() {
  fxstart 'h-a|a.sh:1 stale. Proof: At a.sh:1: `old_x=1`'
  echo 'h-a FIXED c9-9' > "$STUB/judge.1"
  fx_in 'healsfixed'
  [ "$RC" = 0 ] && [ "$(fxfixed)" = h-a:c9-9 ] || fail "entry not closed"
  fxunchanged
}

# OPEN must survive later landings on the same blob, but a change to that blob needs a new ruling.
t_healsfixedopen() {
  # Passing the absolute review path to ls-tree stalled the mark instead of tracking main's a.sh blob.
  fxstart "h-a|a.sh:1 the count is off. Proof: At $T/$CASE/cards/c1-7/a.sh:1: "'`old_x=1`' 'h-n|a.sh:1 the count is off, with no quote'
  printf '%s\n' 'h-a OPEN' 'h-x FIXED' > "$STUB/judge.1"
  fx_in 'healsfixed'
  [ "$RC" = 0 ] && [ "$(rjcalls)" = 1 ] && [ "$(fxids)" = 'h-a h-n' ] && [ ! -s "$ST/healsdropped.jsonl" ] && [ "$(cat "$ST/selfheals.fixedmark")" = '2026-12-02T10:00:00Z c9-9' ] \
    || fail "healsfixed with the answer $(paste -sd'|' "$STUB/judge.1") closed an entry or did not move the mark (rc $RC, calls $(rjcalls)): list $(fxids); dropped $(cat "$ST/healsdropped.jsonl" 2>&1) $(cat "$T/$CASE/run.out")"
  grep -q '^h-a: ' "$STUB/judge-asked" && ! grep -q '^h-n: ' "$STUB/judge-asked" || fail "wrong entries asked: $(cat "$STUB/judge-asked")"
  fxland c10-1 2026-12-02T10:01:00Z "$(git -C "$R" rev-parse HEAD)"
  fx_in '[ "$HEALSFIXEDINTERVAL" = 21600 ] && touch -t "$(p_date "@$(($(date +%s) - 21540))" +%Y%m%d%H%M.%S)" "$HEALSFIXEDMARK.scan" && healsfixed'
  [ "$RC" = 0 ] && grep -q ' c9-9$' "$ST/selfheals.fixedmark" || fail "automatic check ran within six hours"
  tune '.tunables.healsFixedInterval = 60' || fail "set one-minute wait"
  fx_in 'healsfixed'
  [ "$RC" = 0 ] && [ "$(rjcalls)" = 1 ] && grep -q ' c10-1$' "$ST/selfheals.fixedmark" || fail "landing skipped after pack wait or unchanged OPEN asked again"
  tune '.tunables.healsFixedInterval = 0' || fail "disable wait"
  fx_in 'touch -t 203701010000 "$HEALSFIXEDMARK.scan" && healsfixeddue'
  [ "$RC" = 0 ] || fail "zero interval still waited for the scan clock"
  fxunchanged
  fxthird
  echo 'h-a FIXED c10-10' > "$STUB/judge.2"
  fx_in 'healsfixed'
  [ "$RC" = 0 ] && [ "$(rjcalls)" = 2 ] && [ "$(fxids)" = h-n ] || fail "changed blob was not checked: $(cat "$T/$CASE/run.out")"
}

# Done when D3, second part: a failed judge call closes nothing, leaves the mark where it was and writes
# selfheals.fixedtry, so a second pass within the hour calls no model. Bug: a failed pass moved the mark past the
# landing (its entries never checked), or called the model again at every turn.
t_healsfixedfail() {
  fxstart 'h-a|a.sh:1 the count is off. Proof: At a.sh:1: `old_x=1`'
  echo 'exit 1' > "$STUB/judge-cmd"
  fx_in 'healsfixed; echo "rc $?"; healsfixed'
  grep -qx 'rc 1' "$T/$CASE/run.out" && [ "$(rjcalls)" = 1 ] && [ "$(fxids)" = h-a ] && [ -e "$ST/selfheals.fixedtry" ] && [ "$(cat "$ST/selfheals.fixedmark")" = 2026-12-01T00:00:00Z ] \
    || fail "healsfixed with a failing judge (judge-cmd: exit 1) did not fail once, keep h-a and the mark and write selfheals.fixedtry (calls $(rjcalls)): list $(fxids); mark $(cat "$ST/selfheals.fixedmark") $(cat "$T/$CASE/run.out")"
}

# With no mark, a turn (turnask(), called whole as t_healsrejudgeturn calls it: a call of healsfixed() alone cannot show
# that the turn starts it) writes the newest landed line's time with its card and asks nothing. Bug: the turn never
# started the pass, or a first pass checked the whole history of landings.
t_healsfixedturn() {
  fxstart 'h-a|a.sh:1 the count is off. Proof: At a.sh:1: `old_x=1`'
  rm -f "$ST/selfheals.fixedmark"; echo 1 > "$ST/selfheals.healed"
  kturn
  [ "$(cat "$ST/selfheals.fixedmark")" = '2026-12-02T10:00:00Z c9-9' ] && [ "$(rjcalls)" = 0 ] && [ "$(fxids)" = h-a ] \
    || fail "a turn with no mark did not write the newest landed time with its card c9-9 (calls $(rjcalls)): mark $(cat "$ST/selfheals.fixedmark" 2>&1); list $(fxids) $(cat "$T/$CASE/run.out")"
}

# A landing with more entries to ask than a pass may (the limit made 1 here): the first pass asks h-a alone and keeps
# the mark's time, with the line `c9-9 h-a` under it; the second asks h-n alone, closes it and moves the mark past the landing.
# Bug: the pass moved the mark past the landing after asking only part of its entries, so h-n was never checked; or
# the next pass asked h-a again and never got past the landing.
t_healsfixedpart() {
  fxstart 'h-a|a.sh:1 the count is off. Proof: At a.sh:1: `old_x=1`' 'h-n|a.sh:1 the count is off. Proof: At a.sh:1: `old_x=1`'
  printf '%s\n' 'h-a OPEN' > "$STUB/judge.1"; printf '%s\n' 'h-n FIXED c9-9' > "$STUB/judge.2"
  echo 'cp "$STUB/judge-asked" "$STUB/judge-asked.$(wc -l < "$STUB/judges" | tr -d " ")"' > "$STUB/judge-cmd" # each call's prompt, kept apart
  fx_in 'HEALSREJUDGEMAX=1 HEALSFIXEDCALLS=1; healsfixed'
  [ "$RC" = 0 ] && [ "$(rjcalls)" = 1 ] && [ "$(paste -sd' ' "$ST/selfheals.fixedmark")" = '2026-12-01T00:00:00Z c9-9 h-a' ] \
    || fail "a pass that may ask 1 entry, of a landing with 2, did not ask one and keep the mark's time with h-a (rc $RC, calls $(rjcalls)): mark $(paste -sd' ' "$ST/selfheals.fixedmark") $(cat "$T/$CASE/run.out")"
  fxnext 'HEALSREJUDGEMAX=1 HEALSFIXEDCALLS=1; healsfixed'
  [ "$RC" = 0 ] && [ "$(rjcalls)" = 2 ] && [ "$(fxids)" = h-a ] && [ "$(cat "$ST/selfheals.fixedmark")" = '2026-12-02T10:00:00Z c9-9' ] \
    && grep -q '^h-a: ' "$STUB/judge-asked.1" && grep -q '^h-n: ' "$STUB/judge-asked.2" && ! grep -q '^h-a: ' "$STUB/judge-asked.2" \
    || fail "the second pass did not ask h-n alone, close it and move the mark past the landing (rc $RC, calls $(rjcalls)): list $(fxids); mark $(paste -sd' ' "$ST/selfheals.fixedmark"); asked $(grep -h '^h-' "$STUB"/judge-asked.* | paste -sd'|' -) $(cat "$T/$CASE/run.out")"
}

# Cards land in one second out of card order: c9-a (b.sh, h-b) and c9-b (c.sh, h-c) are in the log, and c9-9 (a.sh,
# h-a: it drops the line h-a quotes) is appended only after the first pass, as landone() appends a batch's records one
# at a time; a pass may ask 1 entry. The first pass asks h-b and stops before c9-b; the second asks h-a with c9-9,
# though c9-9 sorts before the card the mark names; the third asks h-c with c9-b. The mark names each card of that
# second it finished. A mark line not of the shape `<time> <card>...` fails the pass with no call. Bug: the mark kept
# the time alone, so the pass after it skipped c9-b of the same second; or it kept (time, last card), so it skipped
# c9-9, appended later with a card id that sorts first, and never asked about h-a.
t_healsfixedsamesecond() {
  local s
  fxstart 'h-a|a.sh:1 the count is off. Proof: At a.sh:1: `old_x=1`' 'h-b|b.sh:1 the b is off. Proof: At b.sh:1: `old_b=1`' 'h-c|c.sh:1 the c is off. Proof: At c.sh:1: `old_c=1`'
  grep -F '"card":"c9-9"' "$ST/cards.jsonl" > "$ST/c9-9.held" && { grep -vF '"card":"c9-9"' "$ST/cards.jsonl" > "$ST/cards.rest" || :; } && mv "$ST/cards.rest" "$ST/cards.jsonl" \
    || fail "c9-9's landed line could not be held back from the card log"
  echo 'new_b=1' > "$R/b.sh" && git -C "$R" commit -qam 'Fix the b' && s=$(git -C "$R" rev-parse HEAD) || fail "main's commit of c9-a could not be made"
  fxland c9-a 2026-12-02T10:00:00Z "$s"
  echo 'new_c=1' > "$R/c.sh" && git -C "$R" add c.sh && git -C "$R" commit -qm 'Fix the c' && s=$(git -C "$R" rev-parse HEAD) || fail "main's commit of c9-b could not be made"
  fxland c9-b 2026-12-02T10:00:00Z "$s"
  echo 'h-b FIXED c9-a' > "$STUB/judge.1"; echo 'h-a FIXED c9-9' > "$STUB/judge.2"; echo 'h-c FIXED c9-b' > "$STUB/judge.3"
  fx_in 'HEALSREJUDGEMAX=1 HEALSFIXEDCALLS=1; healsfixed'
  [ "$RC" = 0 ] && [ "$(rjcalls)" = 1 ] && [ "$(fxfixed)" = h-b:c9-a ] && [ "$(cat "$ST/selfheals.fixedmark")" = '2026-12-02T10:00:00Z c9-a' ] \
    || fail "the first pass of limit 1, after c9-a and c9-b landed in one second, did not close h-b alone and mark c9-a (rc $RC, calls $(rjcalls)): list $(fxids); dropped $(fxfixed); mark $(paste -sd' ' "$ST/selfheals.fixedmark") $(cat "$T/$CASE/run.out")"
  cat "$ST/c9-9.held" >> "$ST/cards.jsonl"
  fxnext 'HEALSREJUDGEMAX=1 HEALSFIXEDCALLS=1; healsfixed'
  fxnext 'HEALSREJUDGEMAX=1 HEALSFIXEDCALLS=1; healsfixed'
  [ "$RC" = 0 ] && [ "$(rjcalls)" = 3 ] && [ "$(fxfixed)" = 'h-a:c9-9 h-b:c9-a h-c:c9-b' ] && [ -z "$(fxids)" ] \
    && [ "$(cat "$ST/selfheals.fixedmark")" = '2026-12-02T10:00:00Z c9-a c9-9 c9-b' ] \
    || fail "after c9-9 was appended in the second c9-a and c9-b landed, two more passes of limit 1 did not close h-a with c9-9 and h-c with c9-b (rc $RC, calls $(rjcalls)): list $(fxids); dropped $(fxfixed); mark $(paste -sd' ' "$ST/selfheals.fixedmark") $(cat "$T/$CASE/run.out")"
  echo '2026-12-02T10:00:00Z  c9-a' > "$ST/selfheals.fixedmark"
  fxnext 'healsfixed'
  [ "$RC" = 1 ] && [ "$(rjcalls)" = 3 ] && grep -q 'line 1 of .*selfheals.fixedmark' "$T/$CASE/run.out" \
    || fail "healsfixed with the mark line '2026-12-02T10:00:00Z  c9-a' (two spaces) did not fail with no call and name the line (rc $RC, calls $(rjcalls)): $(cat "$T/$CASE/run.out")"
}

# A pass that asks part of a landing's entries, then a record of the same second appended after it: c9-a (a change to
# a.sh that fixes nothing) is in the log, and c9-9 (it drops the line h-a quotes) is appended after the first pass; a
# pass may ask 1 entry, and h-a and h-o name a.sh. The first pass asks h-a with c9-a alone (OPEN) and keeps `c9-a h-a`;
# the second asks h-a again, now with c9-9 (first in order), and closes it as fixed by c9-9; the mark keeps both lines.
# A mark line after the first of another shape fails the pass with no call. Bug: the ids asked of c9-a were applied to
# the first landing of the next pass, c9-9, so h-a was not asked again with the card that fixed it.
t_healsfixedsamesecondpart() {
  fxstart 'h-a|a.sh:1 the count is off. Proof: At a.sh:1: `old_x=1`' 'h-o|a.sh:2 the y is odd. Proof: At a.sh:1: `old_x=1`'
  grep -F '"card":"c9-9"' "$ST/cards.jsonl" > "$ST/c9-9.held" && { grep -vF '"card":"c9-9"' "$ST/cards.jsonl" > "$ST/cards.rest" || :; } && mv "$ST/cards.rest" "$ST/cards.jsonl" \
    || fail "c9-9's landed line could not be held back from the card log"
  fxcount c9-a 2026-12-02T10:00:00Z
  echo 'h-a OPEN' > "$STUB/judge.1"; echo 'h-a FIXED c9-9' > "$STUB/judge.2"
  fx_in 'HEALSREJUDGEMAX=1 HEALSFIXEDCALLS=1; healsfixed'
  [ "$RC" = 0 ] && [ "$(rjcalls)" = 1 ] && [ "$(paste -sd' ' "$ST/selfheals.fixedmark")" = '2026-12-01T00:00:00Z c9-a h-a' ] \
    || fail "the first pass of limit 1, with c9-a alone landed, did not ask h-a and keep the line 'c9-a h-a' (rc $RC, calls $(rjcalls)): mark $(paste -sd' ' "$ST/selfheals.fixedmark") $(cat "$T/$CASE/run.out")"
  # The earlier OPEN applies until a.sh changes.
  echo 'new=1' >> "$R/a.sh" && git -C "$R" commit -qam 'Change a' || fail "cannot change a.sh"
  cat "$ST/c9-9.held" >> "$ST/cards.jsonl"
  fxnext 'HEALSREJUDGEMAX=1 HEALSFIXEDCALLS=1; healsfixed'
  [ "$RC" = 0 ] && [ "$(rjcalls)" = 2 ] && [ "$(fxfixed)" = h-a:c9-9 ] && [ "$(fxids)" = h-o ] && grep -q 'Landed card: c9-9' "$STUB/judge-asked" \
    && [ "$(paste -sd' ' "$ST/selfheals.fixedmark")" = '2026-12-01T00:00:00Z c9-a h-a c9-9 h-a' ] \
    || fail "after c9-9 was appended in c9-a's second, the second pass of limit 1 did not ask h-a again with c9-9 and close it (rc $RC, calls $(rjcalls)): list $(fxids); dropped $(fxfixed); mark $(paste -sd' ' "$ST/selfheals.fixedmark"); asked $(grep -e '^h-' -e 'Landed' "$STUB/judge-asked" | paste -sd'|' -) $(cat "$T/$CASE/run.out")"
  printf '%s\n' '2026-12-01T00:00:00Z' 'c9-a h-a extra' > "$ST/selfheals.fixedmark"
  fxnext 'HEALSREJUDGEMAX=1 HEALSFIXEDCALLS=1; healsfixed'
  [ "$RC" = 1 ] && [ "$(rjcalls)" = 2 ] && grep -q 'line 2 of .*selfheals.fixedmark' "$T/$CASE/run.out" \
    || fail "healsfixed with the mark line 2 'c9-a h-a extra' did not fail with no call and name the line (rc $RC, calls $(rjcalls)): $(cat "$T/$CASE/run.out")"
}

# Three cards land in one second (records hold whole seconds): c9-9 changes a.sh (h-a), c90-90 changes b.sh (h-b),
# and c10-10, whose id sorts first, adds c.sh (h-c) but writes its landed line while the first pass's judge call runs,
# after that pass read the log (the batch lander writes one line a card). The first pass, of limit 1, asks h-a alone
# and its mark names the time with c9-9; the second asks h-c and h-b; a third asks nothing. Bug: the mark kept the time
# alone, so the next pass skipped c90-90's h-b; or it kept the last card alone and read only greater ids, so c10-10's
# h-c was never asked.
t_healsfixedsamesecondlate() {
  local s
  fxstart 'h-a|a.sh:1 the count is off. Proof: At a.sh:1: `old_x=1`' 'h-b|b.sh:1 the b is off. Proof: At b.sh:1: `old_b=1`' \
    'h-c|c.sh:1 the c is off. Proof: At c.sh:1: `old_c=1`'
  echo 'new_b=1' > "$R/b.sh" && git -C "$R" commit -qam 'Fix the b' && s=$(git -C "$R" rev-parse HEAD) || fail "main's commit of c90-90 could not be made"
  fxland c90-90 2026-12-02T10:00:00Z "$s"
  echo 'c=1' > "$R/c.sh" && git -C "$R" add c.sh && git -C "$R" commit -qm 'Add the c' && s=$(git -C "$R" rev-parse HEAD) || fail "main's commit of c10-10 could not be made"
  jq -cn --arg s "$s" '{card: "c10-10", issue: 8, step: "landed", time: "2026-12-02T10:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: $s, reason: ""}' > "$STUB/late.jsonl"
  printf '%s\n' 'h-a OPEN' > "$STUB/judge.1"; printf '%s\n' 'h-b FIXED c90-90' 'h-c OPEN' > "$STUB/judge.2"
  # each call's prompt, kept apart; the first call, after the pass read the log, appends c10-10's landed line to it
  echo 'cp "$STUB/judge-asked" "$STUB/judge-asked.$(wc -l < "$STUB/judges" | tr -d " ")"; [ "$(wc -l < "$STUB/judges" | tr -d " ")" != 1 ] || cat "$STUB/late.jsonl" >> '"'$ST/cards.jsonl'" > "$STUB/judge-cmd"
  fx_in 'HEALSREJUDGEMAX=1 HEALSFIXEDCALLS=1; healsfixed'
  [ "$RC" = 0 ] && [ "$(rjcalls)" = 1 ] && [ "$(cat "$ST/selfheals.fixedmark")" = '2026-12-02T10:00:00Z c9-9' ] && grep -q '^h-a: ' "$STUB/judge-asked.1" \
    && grep -q '"c10-10"' "$ST/cards.jsonl" \
    || fail "a pass of limit 1, of c9-9 and c90-90 landed in one second, did not ask h-a and mark c9-9 with its time, or c10-10 did not land during its call (rc $RC, calls $(rjcalls)): mark $(paste -sd' ' "$ST/selfheals.fixedmark") $(cat "$T/$CASE/run.out")"
  fxnext 'HEALSREJUDGEMAX=2 HEALSFIXEDCALLS=1; healsfixed'
  [ "$RC" = 0 ] && [ "$(rjcalls)" = 2 ] && grep -q '^h-b: ' "$STUB/judge-asked.2" && grep -q '^h-c: ' "$STUB/judge-asked.2" && [ "$(fxfixed)" = h-b:c90-90 ] \
    && [ "$(cat "$ST/selfheals.fixedmark")" = '2026-12-02T10:00:00Z c9-9 c10-10 c90-90' ] \
    || fail "the second pass did not ask h-c of c10-10 and h-b of c90-90, landed in c9-9's second, and close h-b (rc $RC, calls $(rjcalls)): list $(fxids); dropped $(fxfixed); mark $(paste -sd' ' "$ST/selfheals.fixedmark"); asked $(grep -h '^h-' "$STUB"/judge-asked.* | paste -sd'|' -) $(cat "$T/$CASE/run.out")"
  fxnext 'HEALSREJUDGEMAX=2 HEALSFIXEDCALLS=1; healsfixed'
  [ "$RC" = 0 ] && [ "$(rjcalls)" = 2 ] && [ "$(fxids)" = 'h-a h-c' ] \
    || fail "a third pass, after all three cards of the second were asked, asked again (rc $RC, calls $(rjcalls)): list $(fxids) $(cat "$T/$CASE/run.out")"
}

# E3 of the review, first input: with no mark, the first pass reads c9-9 alone and marks the time with c9-9; c90-90,
# of the same second, writes its landed line after that pass read the log; the next pass asks its entry h-b. Bug: the
# first pass wrote the time alone, which read as all of that second done, so h-b of c90-90 was never asked.
t_healsfixedfirstlate() {
  local s
  fxstart 'h-b|b.sh:1 the b is off. Proof: At b.sh:1: `old_b=1`'
  rm -f "$ST/selfheals.fixedmark"
  fx_in 'healsfixed'
  echo 'new_b=1' > "$R/b.sh" && git -C "$R" commit -qam 'Fix the b' && s=$(git -C "$R" rev-parse HEAD) || fail "main's commit of c90-90 could not be made"
  fxland c90-90 2026-12-02T10:00:00Z "$s"
  echo 'h-b FIXED c90-90' > "$STUB/judge.1"
  fxnext 'healsfixed'
  [ "$RC" = 0 ] && [ "$(rjcalls)" = 1 ] && [ "$(fxfixed)" = h-b:c90-90 ] && [ "$(cat "$ST/selfheals.fixedmark")" = '2026-12-02T10:00:00Z c9-9 c90-90' ] \
    || fail "after a first pass with no mark, c90-90 landed in c9-9's second was not asked and closed h-b (rc $RC, calls $(rjcalls)): list $(fxids); dropped $(fxfixed); mark $(paste -sd' ' "$ST/selfheals.fixedmark") $(cat "$T/$CASE/run.out")"
}

# E3 of the review, second input: a mark of a time alone, as older code wrote it, names no card, so c9-9, landed in that
# second, is read and h-a asked. Bug: a time alone read as all of that second done, so a card of that second that the
# old pass had not read was never asked.
t_healsfixedoldmark() {
  fxstart 'h-a|a.sh:1 the count is off. Proof: At a.sh:1: `old_x=1`'
  echo '2026-12-02T10:00:00Z' > "$ST/selfheals.fixedmark"
  echo 'h-a OPEN' > "$STUB/judge.1"
  fx_in 'healsfixed'
  [ "$RC" = 0 ] && [ "$(rjcalls)" = 1 ] && grep -q '^h-a: ' "$STUB/judge-asked" && [ "$(cat "$ST/selfheals.fixedmark")" = '2026-12-02T10:00:00Z c9-9' ] \
    || fail "a mark of the time 2026-12-02T10:00:00Z alone did not let the pass ask h-a of c9-9, landed at that time (rc $RC, calls $(rjcalls)): mark $(paste -sd' ' "$ST/selfheals.fixedmark") $(cat "$T/$CASE/run.out")"
}

# A partial mark as older code wrote it: the time, then a line of an id alone for each entry it asked (`h-a`, `h-n`).
# The upgraded pass drops those lines, asks the landing's entries again (limit 1: h-a) and writes the new shape
# `c9-9 h-a`. Bug: without the bare-id branch at healsrejudge.sh's mark reader, the first pass after the upgrade failed
# on line 2 with no call and touched selfheals.fixedtry, so the pass failed again at every hour and closed no entry.
t_healsfixedoldpart() {
  fxstart 'h-a|a.sh:1 the count is off. Proof: At a.sh:1: `old_x=1`' 'h-n|a.sh:1 the count is off. Proof: At a.sh:1: `old_x=1`'
  printf '%s\n' '2026-12-01T00:00:00Z' 'h-a' 'h-n' > "$ST/selfheals.fixedmark"
  echo 'h-a OPEN' > "$STUB/judge.1"
  fx_in 'HEALSREJUDGEMAX=1 HEALSFIXEDCALLS=1; healsfixed'
  [ "$RC" = 0 ] && [ "$(rjcalls)" = 1 ] && grep -q '^h-a: ' "$STUB/judge-asked" && [ ! -e "$ST/selfheals.fixedtry" ] \
    && [ "$(paste -sd' ' "$ST/selfheals.fixedmark")" = '2026-12-01T00:00:00Z c9-9 h-a' ] \
    || fail "a pass of limit 1 on the old partial mark '2026-12-01T00:00:00Z|h-a|h-n' did not ask h-a again and write the line 'c9-9 h-a' (rc $RC, calls $(rjcalls)): mark $(paste -sd' ' "$ST/selfheals.fixedmark"); try $([ -e "$ST/selfheals.fixedtry" ] && echo written) $(cat "$T/$CASE/run.out")"
}

fxfixed() { jq -r 'select(.dropped.why == "fixed") | "\(.id):\(.dropped.filed)"' "$ST/healsdropped.jsonl" 2>/dev/null | sort | paste -sd' ' -; } # each closed entry and the card it names, by id
fxland() { # <card> <time> <sha>: a landed line of the card log
  jq -cn --arg c "$1" --arg t "$2" --arg s "$3" '{card: $c, issue: 8, step: "landed", time: $t, tokens: {claude: 0, codex: 0}, result: "ok", sha: $s, reason: ""}' >> "$ST/cards.jsonl"
}
fxthird() { # after fxstart: card c10-10 lands a commit that changes a.sh's line keep_y, an hour after c9-9
  local s
  printf 'keep_y=3\nlog `new`\n' > "$R/a.sh" && git -C "$R" commit -qam 'Fix the y' && s=$(git -C "$R" rev-parse HEAD) || fail "main's third commit could not be made"
  fxland c10-10 2026-12-02T11:00:00Z "$s"
}

# Two cards land in one pass: c8-8 (a.sh's first commit) before c9-9, which drops the line h-a quotes. The judge is
# given both cards and names c9-9, so h-a is closed as fixed by c9-9. Bug: the entry was credited to the first card
# that changed its file, not the one the fix is in.
t_healsfixedlater() {
  fxstart 'h-a|a.sh:1 the count is off. Proof: At a.sh:1: `old_x=1`'
  fxland c8-8 2026-12-02T09:00:00Z "$FXBASE"
  echo 'h-a FIXED c9-9' > "$STUB/judge.1"
  fx_in 'healsfixed'
  [ "$RC" = 0 ] && [ "$(fxfixed)" = h-a:c9-9 ] \
    && grep -q 'Landed card: c9-9: Fix the count' "$STUB/judge-asked" && grep -q 'Landed card: c8-8: base' "$STUB/judge-asked" \
    || fail "h-a, after c8-8 and then c9-9 changed a.sh (judge: h-a FIXED c9-9), was not closed as fixed by c9-9 with both cards asked (rc $RC): dropped $(fxfixed); asked $(grep 'Landed' "$STUB/judge-asked") $(cat "$T/$CASE/run.out")"
}

# The finding's proof, both ways: c9-9 drops the line h-a and h-b quote, then c10-10 changes another line of a.sh. The
# judge, given both cards for each, names c9-9 for h-a and c10-10 for h-b (c9-9 only renamed the quoted line; c10-10
# fixed the count), and each is closed as fixed by the card it names. Bug: h-a was credited to the last card that
# changed a.sh (c10-10), or h-b to the card that removed its quoted line (c9-9): neither of them is sure to be the fix.
t_healsfixedjudgecard() {
  fxstart 'h-a|a.sh:1 the count is off. Proof: At a.sh:1: `old_x=1`' 'h-b|a.sh:1 the count is wrong. Proof: At a.sh:1: `old_x=1`'
  fxthird
  printf '%s\n' 'h-a FIXED c9-9' 'h-b FIXED c10-10' > "$STUB/judge.1"
  fx_in 'healsfixed'
  [ "$RC" = 0 ] && [ "$(fxfixed)" = 'h-a:c9-9 h-b:c10-10' ] && [ "$(grep -c 'Landed card: c9-9: Fix the count' "$STUB/judge-asked")" = 2 ] \
    && [ "$(grep -c 'Landed card: c10-10: Fix the y' "$STUB/judge-asked")" = 2 ] \
    || fail "with the answer $(paste -sd'|' "$STUB/judge.1"), h-a and h-b were not closed as fixed by the card the judge named, each asked with c9-9 and c10-10 (rc $RC): dropped $(fxfixed); asked $(grep -e '^h-' -e 'Landed' "$STUB/judge-asked" | paste -sd'|' -) $(cat "$T/$CASE/run.out")"
}

# The judge's answer from the evidence it is given, as a judge that reads each card's change answers: an entry is FIXED
# by the card whose change (the file its Landed card line names) adds the line count=2, the fix, and OPEN when no card's
# change does. A change file it cannot read (missing or empty) makes it OPEN: it cannot tell. When no Landed card line
# names a change, it guesses the first card, as a judge with only the cards' ids and subjects can only guess. Its answer goes to $STUB/judge.<the call's number>, from judge-cmd.
fxjudge() {
  awk 'function out() { if (id != "") print id (bad ? " OPEN" : c != "" ? " FIXED " c : any ? " OPEN" : " FIXED " first) }
    /^h-[0-9A-Za-z-]+: / { out(); id = $1; sub(/:$/, "", id); c = ""; any = 0; bad = 0; first = ""; next }
    /^  Landed card: / { k = $3; sub(/:$/, "", k); if (first == "") first = k
      if ($0 ~ /; its change \(git show\) is the file [^ ]+$/) { any = 1; p = $NF; r = 0
        while ((getline x < p) > 0) { r++; if (x ~ /^\+count=2$/) c = k }
        close(p); if (r == 0) bad = 1 } }
    END { out() }' "$STUB/judge-asked" > "$STUB/judge.$(wc -l < "$STUB/judges" | tr -d ' ')"
}
fxjudging() { echo "$(declare -f fxjudge); fxjudge" > "$STUB/judge-cmd"; } # the judge answers as fxjudge() does
fxcount() { # <card> <time> [<file>...]: the card lands a commit that adds the line count=2 to a.sh, the fix, and changes each file given
  local s f
  echo 'count=2' >> "$R/a.sh"; for f in "${@:3}"; do echo 'new_b=1' > "$R/$f"; done
  git -C "$R" commit -qam 'Tidy the file' && s=$(git -C "$R" rev-parse HEAD) || fail "main's commit of $1 could not be made"
  fxland "$1" "$2" "$s"
}

# F2 of the review of #2618: c9-9 (drops the line h-a quotes) and then c10-10 (the fix, in a.sh, and a change to b.sh)
# land, and the pass may ask 1 entry: c9-9's landing fills it with h-a, and c10-10's landing (h-b, of b.sh) passes the
# limit, so it waits for the next pass. h-a is still asked with c10-10's change too (main holds it), and is closed as
# fixed by c10-10; h-b is not asked, and the mark stays at c9-9. Bug: the pass gave the judge only the landings it took
# (c9-9), so the fix was not in front of the judge, and h-a was credited to c9-9 or left open.
t_healsfixedpastlimit() {
  fxstart 'h-a|a.sh:1 the count is off. Proof: At a.sh:1: `old_x=1`' 'h-b|b.sh:1 the b is off. Proof: At b.sh:1: `old_b=1`'
  fxcount c10-10 2026-12-02T11:00:00Z b.sh; fxjudging
  fx_in 'HEALSREJUDGEMAX=1 HEALSFIXEDCALLS=1; healsfixed'
  [ "$RC" = 0 ] && [ "$(rjcalls)" = 1 ] && [ "$(fxfixed)" = h-a:c10-10 ] && [ "$(fxids)" = h-b ] && ! grep -q '^h-b: ' "$STUB/judge-asked" \
    && [ "$(cat "$ST/selfheals.fixedmark")" = '2026-12-02T10:00:00Z c9-9' ] \
    || fail "h-a, asked in a pass of limit 1 that took only c9-9's landing, was not closed as fixed by c10-10 (past the limit) with h-b left for the next pass (rc $RC, calls $(rjcalls)): list $(fxids); dropped $(fxfixed); mark $(cat "$ST/selfheals.fixedmark"); asked $(grep -e '^h-' -e 'Landed' "$STUB/judge-asked" | paste -sd'|' -) $(cat "$T/$CASE/run.out")"
}

# F1 of the review of #2618, its proof: c9-9 drops the line h-a quotes (the count is still off), then c10-10 fixes the
# count in another line. The judge reads main and has no shell, so each Landed card line names the file that holds that
# card's change, and the judge credits c10-10 from it. Bug: the judge was given only each card's id and subject, so it
# could not tell which card made the fix, and guessed a card or left the fixed entry open.
t_healsfixeddiff() {
  fxstart 'h-a|a.sh:1 the count is off. Proof: At a.sh:1: `old_x=1`'
  fxcount c10-10 2026-12-02T11:00:00Z; fxjudging
  fx_in 'healsfixed'
  [ "$RC" = 0 ] && [ "$(fxfixed)" = h-a:c10-10 ] \
    || fail "h-a, after c9-9 dropped its line and c10-10 fixed the count, was not closed as fixed by c10-10 (rc $RC): dropped $(fxfixed); asked $(grep -e '^h-' -e 'Landed' "$STUB/judge-asked" | paste -sd'|' -) $(cat "$T/$CASE/run.out")"
}

# Two judge calls in one pass (1 entry a call): h-a (a.sh) and h-c (b.sh), both fixed by c10-10, which changes both
# files, are asked one in each call. The first call can read c9-9's and c10-10's changes, the second c10-10's alone
# (c9-9 changed only a.sh), and both are closed as fixed by c10-10. Bug: the changes were written once before the first
# call, and the judge call's clean of the worktree (git clean, judgecall()) deleted them, so the second call named files
# that were gone and h-c stayed open; or the folder was not emptied between calls, so the second call's judge also read
# c9-9's change, which no entry of that call is asked with.
t_healsfixeddiffcalls() {
  local s9 s10 PATH=$PATH w
  # a wc that pads its count to 8 places as macOS wc does, first on PATH for the stub and the case's own counts, so a
  # Linux run reads padded counts too: without it the case passed on Linux, where wc gives 2, while on macOS
  # rjcalls() gave '       2', not 2, and the stub read judge.       1
  w=$(command -v wc) && mkdir -p "$T/$CASE/macwc" && printf '#!/usr/bin/env bash\nset -o pipefail; %q "$@" | awk %q\n' "$w" '{n = $1; $1 = ""; printf "%8s%s\n", n, $0}' > "$T/$CASE/macwc/wc" \
    && chmod +x "$T/$CASE/macwc/wc" && export PATH=$T/$CASE/macwc:$PATH && [ "$(wc -l <<<x)" = '       1' ] || fail "the macOS-like wc was not made"
  fxstart 'h-a|a.sh:1 the count is off. Proof: At a.sh:1: `old_x=1`' 'h-c|b.sh:1 the b is wrong. Proof: At b.sh:1: `old_b=1`'
  fxcount c10-10 2026-12-02T11:00:00Z b.sh; s9=$(git -C "$R" rev-parse HEAD~1) s10=$(git -C "$R" rev-parse HEAD)
  # each call's folder of changes, listed: the folder is the one the call's first Landed card line names; the call's
  # count read with `wc -l | tr -d ' '`, as macOS wc pads it with spaces (landed.1, not landed.      1)
  fxlanded() { ls "$(sed -n 's/^  Landed card: .* is the file \(.*\)\/[^/]*$/\1/p' "$STUB/judge-asked" | sed -n 1p)" > "$STUB/landed.$(wc -l < "$STUB/judges" | tr -d ' ')"; }
  echo "$(declare -f fxjudge fxlanded); fxlanded; fxjudge" > "$STUB/judge-cmd"
  fx_in 'HEALSREJUDGEMAX=1 HEALSFIXEDCALLS=2; healsfixed'
  unset -f fxlanded
  [ "$RC" = 0 ] && [ "$(rjcalls)" = 2 ] && [ "$(fxfixed)" = 'h-a:c10-10 h-c:c10-10' ] \
    && [ "$(paste -sd' ' "$STUB/landed.1")" = "$(printf '%s\n' "$s9.diff" "$s10.diff" | sort | paste -sd' ' -)" ] \
    && [ "$(paste -sd' ' "$STUB/landed.2")" = "$s10.diff" ] \
    || fail "h-a (a.sh) and h-c (b.sh), asked in two calls of 1 entry after c10-10 fixed the count, were not both closed as fixed by c10-10 with the second call's folder holding c10-10's change alone ($s10.diff) (rc $RC, calls $(rjcalls)): dropped $(fxfixed); folders $(paste -sd' ' "$STUB/landed.1" 2>&1) | $(paste -sd' ' "$STUB/landed.2" 2>&1); last asked $(grep -e '^h-' -e 'Landed' "$STUB/judge-asked" | paste -sd'|' -) $(cat "$T/$CASE/run.out")"
}

# As t_healsfixeddiffcalls, with the second call's first try stalled: the watch ends it after STUCK seconds and
# judgecall() runs the same prompt once more, which must still find the changes it names. Bug: each try's clean of the
# worktree (git clean, judgetry()) deleted the changes and only the pass wrote them, once a call, so the try after the
# stall named files that were gone and h-c stayed open. A real stall, not a written stall mark: the watch's end of the
# try and its clean are the path under test.
t_healsfixeddiffstall() {
  fxstart 'h-a|a.sh:1 the count is off. Proof: At a.sh:1: `old_x=1`' 'h-c|a.sh:1 the count is wrong. Proof: At a.sh:1: `old_x=1`'
  fxcount c10-10 2026-12-02T11:00:00Z
  # The judge makes no progress on the second call's first try, and the watch ends it.
  echo "$(declare -f fxjudge); [ \"\$(wc -l < \"\$STUB/judges\" | tr -d ' ')\" != 2 ] || exec sleep 60; fxjudge" > "$STUB/judge-cmd" # sleep: a stall the watch ends
  fx_in 'STUCK=2 HEALSREJUDGEMAX=1 HEALSFIXEDCALLS=2; healsfixed'
  [ "$RC" = 0 ] && [ "$(rjcalls)" = 3 ] && [ "$(fxfixed)" = 'h-a:c10-10 h-c:c10-10' ] \
    || fail "h-a and h-c, asked in two calls of 1 entry after c10-10 fixed the count, the second call stalled once, were not both closed as fixed by c10-10 (rc $RC, tries $(rjcalls)): dropped $(fxfixed); last asked $(grep -e '^h-' -e 'Landed' "$STUB/judge-asked" | paste -sd'|' -) $(cat "$T/$CASE/run.out")"
}

# F3 of the review of #2618, its proof: a commit made outside Conveyor removes the line h-a quotes and fixes it (c9-9's
# commit with its landed line taken out), and then c10-10 changes another line of a.sh. The judge, given c10-10's
# change, says OPEN, and h-a is credited to no card. Bug: h-a was credited to c10-10, the last card that changed a.sh,
# which did not fix it.
t_healsfixedoutside() {
  fxstart 'h-a|a.sh:1 the count is off. Proof: At a.sh:1: `old_x=1`'
  jq -c 'select(.card != "c9-9")' "$ST/cards.jsonl" > "$T/$CASE/cards.new" && mv -f "$T/$CASE/cards.new" "$ST/cards.jsonl" || fail "c9-9's landed line could not be taken out"
  fxthird; fxjudging
  fx_in 'healsfixed'
  [ "$RC" = 0 ] && [ "$(rjcalls)" = 1 ] && [ "$(fxids)" = h-a ] && [ -z "$(fxfixed)" ] \
    || fail "h-a, fixed outside Conveyor and then c10-10 changed another line of a.sh, was credited to a card (rc $RC, calls $(rjcalls)): list $(fxids); dropped $(fxfixed); asked $(grep -e '^h-' -e 'Landed' "$STUB/judge-asked" | paste -sd'|' -) $(cat "$T/$CASE/run.out")"
}

# Odd answers with two cards asked: FIXED with no card (h-a), with a card not asked (h-b) or with two cards (h-c)
# leaves the entry open, and nothing is closed. Bug: such an answer closed the entry, credited to a card the judge
# did not name, or to one that did not land.
t_healsfixedcardodd() {
  fxstart 'h-a|a.sh:1 the count is off. Proof: At a.sh:1: `old_x=1`' 'h-b|a.sh:1 the count is wrong. Proof: At a.sh:1: `old_x=1`' \
    'h-c|a.sh:1 the count is bad. Proof: At a.sh:1: `old_x=1`'
  fxthird
  printf '%s\n' 'h-a FIXED' 'h-b FIXED c7-7' 'h-c FIXED c9-9 c10-10' > "$STUB/judge.1"
  fx_in 'healsfixed'
  [ "$RC" = 0 ] && [ "$(rjcalls)" = 1 ] && [ "$(fxids)" = 'h-a h-b h-c' ] && [ -z "$(fxfixed)" ] \
    || fail "the answer $(paste -sd'|' "$STUB/judge.1"), with c9-9 and c10-10 asked, closed an entry (rc $RC, calls $(rjcalls)): list $(fxids); dropped $(fxfixed) $(cat "$T/$CASE/run.out")"
}

# Skip the unquoted audit entry but read a quote containing a backtick to its end.
t_healsfixedforms() {
  fxstart 'h-r|R1 [P2] `a.sh:1`: the count is off - How: the turn waits.' 'h-t|a.sh:3 the log is old. Proof: At a.sh:3: `log `old``'
  printf '%s\n' 'h-r OPEN' 'h-t OPEN' > "$STUB/judge.1"
  fx_in 'healsfixed'
  [ "$RC" = 0 ] && [ "$(rjcalls)" = 1 ] && ! grep -q '^h-r: ' "$STUB/judge-asked" && grep -q '^h-t: ' "$STUB/judge-asked" \
    || fail "expected only the backtick quote h-t: $(cat "$STUB/judge-asked" "$T/$CASE/run.out")"
}

# The commands of t_healsfixedslot, in the engine shell: the loop's call starts the pass; once the judge is asked (the
# stub writes to the fifo asked, then waits on go), the loop counts its cards, and the judge is then let go.
fxslot() {
  healsfixedturn
  exec 3<>"$d/asked"; read -r -t 30 _ <&3 || { echo "the judge was not asked"; exit 1; }
  local -A mine=() took=(); local running runcards; cardsrun; echo "running $running"
  exec 4<>"$d/go"; echo go >&4; wait "$HEALSFIXER"; echo "pass $?"
}
# The weak point: the pass's judge runs while the loop counts its running cards (cardsrun(), lib/run.sh, its real
# caller's count). What must stay true: the pass is not counted as a card, so it takes no builder slot. FIFOs hold the
# judge at that point. Bug: with cap 1, the pick waited minutes for the judge though no card ran.
t_healsfixedslot() {
  local d=$T/$CASE
  fxstart 'h-a|a.sh:1 the count is off. Proof: At a.sh:1: `old_x=1`'
  mkfifo "$d/asked" "$d/go" || fail "the case's fifos were not made"
  echo 'h-a FIXED c9-9' > "$STUB/judge.1"
  printf 'exec 3<>%q 4<>%q; echo asked >&3; read -r -t 30 _ <&4\n' "$d/asked" "$d/go" > "$STUB/judge-cmd"
  fx_in "d=$d; $(declare -f fxslot); fxslot"
  grep -qx 'running 0' "$d/run.out" && grep -qx 'pass 0' "$d/run.out" && [ -z "$(fxids)" ] \
    || fail "while the pass's judge ran, cardsrun counted it as a card, or the pass did not close h-a: list $(fxids) $(cat "$d/run.out")"
}

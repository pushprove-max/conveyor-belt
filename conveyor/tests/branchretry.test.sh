#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: a blocked land-branch card of a branch that names no issue, given back by `retry <card id>` and named
# by its branch.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/branchretry.sh" # brsetup(), brnext(), brnext_in(), brretrynext(), brretry_in(), brdecide_in(), brcommit(), brpatch(), bramend(), brlater(), brbody(), broldentry()
. "$(dirname "${BASH_SOURCE[0]}")/helpers/loopstdb.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# #1673 D1. Bug it catches: `retry <card id>` refused a blocked land-branch card of issue 0 ("no main-red fix card and
# no card with no GitHub issue"), `retry 0` did not list it, and no card ever started from its kept work: the owner
# had to shut it and land the branch again, reviewed from the start. Now `retry 0` names it by its branch, `retry
# <card id>` gives it back, the loop's pick takes it again as a new card named by its branch, and that card starts
# from the kept patch ("kept"), not from the branch's tip ("tip").
t_branchretry() {
  local out c2
  brsetup keep
  out=$(loop retry 0 2>&1); grep -qF "blocked now: $BRC (Branch: lb)" <<<"$out" || fail "retry 0 does not name the blocked land-branch card $BRC by its branch: $out"
  # A fast lane holding another change: retry checks branch lb against it (laneheld(), lanein()), which reads main's
  # name. Bug it catches: retry read no pack names first, so it stopped with "BRANCH: unbound variable", and the
  # entry's brief (branchissue()) lost the branch's commit messages.
  brcommit fast-lane main f.txt lane || fail "the fast lane could not be made"
  out=$(loop retry "$BRC" 2>&1) && [ -z "$(st "select(.card == \"$BRC\")")" ] || fail "retry $BRC (fast-lane present) did not give back the blocked land-branch card: $out"
  jq -e 'any(.cards[]; .label == "Branch: lb" and (.body | contains("fix(tooling): lb change")))' "$ST/testactions/cards.json" > /dev/null \
    || fail "retry $BRC: the entry of branch lb does not carry its commit message fix(tooling): lb change: $(cat "$ST/testactions/cards.json")"
  brnext; c2=$(head -n 1 "$T/$CASE/run.out")
  [ "$c2" != "$BRC" ] && [ "$(st "select(.card == \"$c2\" and .step == \"picked\") | [.issue, .noIssue] | @json")" = '[0,"Branch: lb"]' ] \
    || fail "after retry $BRC, the pick did not take it again as a new card named Branch: lb: $(cat "$T/$CASE/run.out") $(st 'select(.step == "picked")')"
  [ "$(sed -n 2p "$T/$CASE/run.out")" = "session $BRC kept" ] \
    || fail "the next card $c2 of $BRC did not start from its kept patch (want: session $BRC kept): $(cat "$T/$CASE/run.out")"
  # Bug it catches (#1673 review follow-up): the entry `retry` added had no labels, so the next card's stand-in issue
  # (testcardissue()) got the pack's type label, unlike the first landing (branchissue(): none), and cardbuild() then
  # held the branch's change to a bug fix's proof (bugproof()).
  [ "$(sed -n 5p "$T/$CASE/run.out")" = 'labels []' ] \
    || fail "the stand-in issue of card $c2, given back from land-branch card $BRC, has labels (want labels [], as the first landing had): $(cat "$T/$CASE/run.out")"
}

# #1673 review. What must stay true: the loop's pick commits only under the records' lock (`lockedfor pick`,
# lib/pickplan.sh), and `retry` adds the "Branch: lb" entry (branchback()) and moves the card's blocked lines out
# (moveout()) in one hold of it (`locked retryagain`, commands/retry.sh). Bug it catches: a retry without that lock let
# a pick between the two take the entry while the blocked line was still live, or a pick whose commit stopped taking
# the lock took it there. A python3 stand-in, at its first call with the entry in TACARDS and that line still in
# the records, stops retry on a FIFO; the case runs the loop's own pick there (`pick` with an issue list, as run.sh
# calls it, the lock not held), with a flock stand-in on PATH. It logs each fd lock another holds (the records' is
# fd 9) with the pick's pass, and refuses it at once, so the pick never waits on the stopped retry; the plan pass's
# own holds step alone it lets on, so the pick reaches its commit. Then the case lets retry on.
t_branchretrylock() {
  local s=$T/$CASE a g p rc
  brsetup keep
  mkdir -p "$s/bin" "$s/fbin" && mkfifo "$s/at" "$s/go" || fail "the stand-ins' folders or the FIFOs could not be made"
  cat > "$s/fbin/flock" <<'EOF' || fail "the flock stand-in could not be written"
#!/usr/bin/env bash
[[ $# = 1 && $1 =~ ^[0-9]+$ ]] || exec "$BL_FLOCK" "$@"
"$BL_FLOCK" -n "$1" && exit 0
echo "held $1 ${PICKPASS:-}" >> "$BL_S/flocked"
[ "$1 ${PICKPASS:-}" = "9 plan" ]
EOF
  cat > "$s/bin/python3" <<'EOF' || fail "the python3 stand-in could not be written"
#!/usr/bin/env bash
if [ ! -e "$BL_S/stopped" ] && [ -s "$BL_ST/testactions/cards.json" ]; then
  IFS= read -r -d '' _bl_tc < "$BL_ST/testactions/cards.json" || :
  if [[ $_bl_tc == *'"Branch: lb"'* ]] \
    && jq -e 'any(.cards[]?; .label == "Branch: lb")' "$BL_ST/testactions/cards.json" > /dev/null 2>&1 \
    && jq -e --arg c "$BL_C" 'select(.card == $c and .step == "blocked")' "$BL_ST/cards.jsonl" > /dev/null 2>&1; then
    : > "$BL_S/stopped"; exec 3<> "$BL_S/at" 4<> "$BL_S/go"; echo at >&3; read -r -t 60 _ <&4; exec 3>&- 4>&-
  fi
fi
exec "$BL_PY" "$@"
EOF
  chmod +x "$s/bin/python3" "$s/fbin/flock" || fail "the stand-ins could not be made runnable"
  exec {a}<> "$s/at" {g}<> "$s/go"
  BL_S=$s BL_ST=$ST BL_C=$BRC BL_PY=$(command -v python3) PATH=$s/bin:$PATH loop retry "$BRC" > "$s/retry.out" 2>&1 & p=$!
  if read -r -t 60 _ <&"$a"; then
    fx_in "p=\$(BL_S=$(printf %q "$s") BL_FLOCK=$(printf %q "$(command -v flock)") PATH=$(printf %q "$s/fbin"):\$PATH pick '' '' '[]'); echo \"rc \$? picked \${p:-nothing}\""
  else echo "retry never came between the entry and the move of the blocked line" > "$s/run.out"; fi
  echo go >&"$g"; wait "$p"; rc=$?; exec {a}>&- {g}>&-
  [ "$rc" = 0 ] || fail "retry $BRC of the blocked land-branch card failed: $(cat "$s/retry.out")"
  [ "$(grep -v ' plan$' "$s/flocked" 2>&1 | sed -n 1p)" = "held 9 commit" ] && grep -q 'picked nothing$' "$s/run.out" \
    || fail "the pick's commit between retry $BRC's new Branch: lb entry and the move of its blocked line did not meet a held records' lock (flock log: $(cat "$s/flocked" 2>&1)), or picked a card: $(cat "$s/run.out")"
}

# #1673, its Cause: with no kept patch, `retry <card id>` keeps the branch's change as the card's patch, so the next
# card lands the branch's tip merged into main, as land-branch squash-merges it, main's own change since the fork kept.
# Bugs it catches: the next card had no kept work and was built from nothing against the branch's commit messages;
# and the patch kept was the branch's diff against its fork point, whose context main had changed, so the next card
# took the port path with nothing staged though the tip merges cleanly.
t_branchretrytip() {
  brsetup drift
  brretrynext "$BRC"
  [ "$RC" != 11 ] || fail "retry $BRC of a land-branch card with no kept patch failed: $(cat "$T/$CASE/run.out")"
  [ "$RC" = 0 ] && [ "$(sed -n 2p "$T/$CASE/run.out")" = "session $BRC A b C" ] \
    || fail "the next card of $BRC, which kept no patch, did not start from branch lb's tip merged into main (want: session $BRC A b C; exit $RC): $(cat "$T/$CASE/run.out")"
}

# #1673, review E3. Bug it catches: a split part landed by hand (its branch named as the part's id: slicetake() makes
# the landing card the entry's card) that blocked with no kept patch was given back with no patch at all, as retry
# left a card the record already held as it was: the part's next card was built from nothing, not from the branch.
t_branchretryslice() {
  brsetup "" part
  jq -e --arg p "$PART" --arg c "$BRC" 'any(.cards[]; .id == $p and .card == $c)' "$ST/testactions/cards.json" > /dev/null \
    || fail "land-branch $PART did not land as split part $PART (its entry's card is not $BRC): $(cat "$ST/testactions/cards.json")"
  brretrynext "$BRC"
  [ "$RC" != 11 ] || fail "retry $BRC of the hand-landed split part $PART failed: $(cat "$T/$CASE/run.out")"
  [ "$RC" = 0 ] && [ "$(sed -n 2p "$T/$CASE/run.out")" = "session $BRC tip" ] \
    || fail "the next card of split part $PART, whose landing card $BRC kept no patch, did not start from its branch's tip (want: session $BRC tip; exit $RC): $(cat "$T/$CASE/run.out")"
}
# Review E2. Bug it catches: `retry <umbrella> --fresh` said each slice it gave back builds from nothing, and dropped
# the retry's own line, but a slice landed by hand whose land-branch card was shut starts from its branch's tip
# (branchback()). Now the slice's line is followed by that retry's line.
t_branchretryumbrella() {
  local out
  brsetup "" part
  fx_in 'append "$(line "'"$BRC"'" 0 closed ok "{\"reason\": \"shut by the owner\"}")" \
    && append "$(line c1-7 7 split split "$(jq -cn --arg p "'"$PART"'" "{split: {mode: \"on\", hash: \"h\", size: {areas: 1, chars: 10, doneWhen: 1, files: 1}, verdict: \"split\", why: \"\", slices: [{title: \"A part\", doneWhen: [\"it is done\"], covers: [1], dependsOn: []}], cards: [\$p], filed: []}}")")"'
  [ "$RC" = 0 ] || fail "the shut and split lines of $BRC and #7 could not be recorded: $(cat "$T/$CASE/run.out")"
  out=$(loopstdb retry 7 --fresh 2>&1) || fail "retry 7 --fresh of the umbrella of part $PART failed: $out"
  grep -qxF "conveyor: slice 1 of #7, card $BRC, is given back: it was shut without landing" <<<"$out" \
    && grep -q "^conveyor: its next card starts from its branch's tip" <<<"$out" && ! grep -q 'builds from nothing' <<<"$out" \
    || fail "retry 7 --fresh did not say that part $PART, landed by hand by the shut card $BRC, starts from its branch's tip: $out"
}

# Review F2 of #1853. Bug it catches: the pick (testpick()) holds TACARDS.lock while it gives back a card blocked the
# first time; for the hand-landed split part with no kept patch, branchback() made the patch and branchrebody() then
# waited on a second lock of the same file, so the loop hung. The pick now gives the part back and picks it again.
t_branchretryslicepick() {
  brsetup "" part
  # flock is given a ceiling of 20 s: without the fix the lock is never free, and the case would hang, not fail.
  fx_in 'flock() { command flock -w 20 "$@"; }; locked pick "" "" "[]"'
  [ "$RC" = 0 ] && [[ $(tail -n 1 "$T/$CASE/run.out") =~ ^c[0-9]{8}T[0-9]{6}-.*-0\ 0\ false$ ]] && [ -s "$ST/kept/$BRC/$BRC.patch" ] \
    && [ "$(jq -r --arg c "$BRC" 'select(.card == $c and .step == "blocked") | .retriedWhy' "$ST/retried.jsonl" 2>/dev/null)" = "retried once with its kept work: a card with no GitHub issue is tried again once before it goes to the owner" ] \
    || fail "the pick did not give back split part $PART's landing card $BRC (blocked, no kept patch) with its branch's patch and pick the part again (want a card id, then 0 false; exit $RC): $(cat "$T/$CASE/run.out") $(cat "$ST/retried.jsonl" 2>&1)"
}

# #1754. Bug it catches: `retry <card id> --fresh` of a blocked split part (a card with no GitHub issue) printed only a
# usage line that left split parts out and did nothing, though `retry <card id>` gave it back; `--fresh` took an issue
# number alone. Now the part's kept work moves to the dated folder under kept-dropped, and its next card starts from the
# branch's tip ("tip"), not from the kept patch ("kept"). The usage line, printed for a bad call, names split parts.
# Review E6, a second bug: a card that held a kept patch had no patch made from its branch (branchback() found the kept
# one), so the retry dropped the kept patch and the next card had no patch at all, not the branch's tip.
t_branchretryfresh() {
  local out
  brsetup keep part
  out=$(loopstdb retry "$BRC" nonsense 2>&1); grep -qF 'split part' <<<"$out" && grep -qF -- '--fresh' <<<"$out" \
    || fail "the usage line of a bad retry call (retry $BRC nonsense) does not name split parts and --fresh: $out"
  # The list of commands, printed for a call with no command, says `--fresh` takes a card id as it takes an issue (review E8).
  out=$(loop 2>&1); grep -qF 'retry <issue | card id> [--fresh]' <<<"$out" \
    || fail "the usage message of a call with no command (conveyor.sh) does not say retry takes --fresh with a card id: $out"
  out=$(loopstdb retry "$BRC" --fresh 2>&1) || fail "retry $BRC --fresh of the blocked split part $PART failed: $out"
  [ -z "$(st "select(.card == \"$BRC\")")" ] && [ -n "$(find "$ST/kept-dropped" -name "$BRC.patch" 2>/dev/null)" ] \
    || fail "retry $BRC --fresh did not give the card back with its kept patch moved under kept-dropped: $out $(find "$ST" -name "$BRC*" 2>&1)"
  brnext
  [ "$(sed -n 2p "$T/$CASE/run.out")" = "session $BRC tip" ] \
    || fail "the next card of split part $PART after retry $BRC --fresh did not start from its branch's tip, with the kept patch dropped (want: session $BRC tip): $(cat "$T/$CASE/run.out")"
}

# #1754, review E1. Bug it catches: `retry <card id> --fresh` of a split part's second card dropped only that card's
# kept work: the first card's kept patch, given back before it (testcardwas()), still came along, so the next card
# started from the patch the owner asked to drop. The second card has no branch (an entry's pick names none), so nothing
# is made from a branch: the next card is built from nothing. (Review E7: the second brnext_in call reuses the first one's worktree.)
t_branchretryfresh2() {
  brsetup keep part
  # shellcheck disable=SC2016 # $c expanded in fx_in's engine shell
  fx_in 'brretry_in "'"$BRC"'" > "$T/$CASE/r1.out" 2>&1 || { cat "$T/$CASE/r1.out"; exit 11; }
    brnext_in > "$T/$CASE/n1.out" || { cat "$T/$CASE/n1.out"; exit 12; }
    append "$(line "$c" 0 blocked fail "{\"reason\": \"the review found a fault\", \"kept\": \"\"}")" || exit 13
    brretry_in "$c" fresh > "$T/$CASE/r2.out" 2>&1 || { cat "$T/$CASE/r2.out"; exit 14; }
    brnext_in || exit $?'
  [ "$RC" = 0 ] || fail "retry $BRC -> pick -> retry c2 --fresh -> pick failed (exit $RC): $(cat "$T/$CASE/run.out")"
  [ -n "$(find "$ST/kept-dropped" -name "$BRC.patch" 2>/dev/null)" ] \
    || fail "retry c2 --fresh left the kept patch of the earlier card $BRC in place: $(cat "$T/$CASE/r2.out") $(find "$ST" -name "$BRC*" 2>&1)"
  [[ $(sed -n 2p "$T/$CASE/run.out") != *kept* ]] \
    || fail "the next card of split part $PART after retry --fresh still started from the kept patch of $BRC: $(cat "$T/$CASE/run.out")"
}

# #1754, review E6. Bug it catches: `retry <card id> --fresh` of a blocked land-branch card of a branch that names no
# issue, with a kept patch, dropped that patch and made none from the branch (branchback() found the kept one), so its
# entry carried no patch and the next card did not land the branch's tip.
t_branchretryfreshlb() {
  brsetup keep lb reviews
  fx_in 'brretry_in "'"$BRC"'" fresh > "$T/$CASE/r.out" 2>&1 || { cat "$T/$CASE/r.out"; exit 11; }
    [ -n "$(find "$ST/kept-dropped" -name "'"$BRC"'.patch" 2>/dev/null)" ] && jq -e --arg c "'"$BRC"'" '\''any(.cards[]; .label == "Branch: lb" and .card == $c)'\'' "$ST/testactions/cards.json" > /dev/null || exit 12
    brnext_in || exit $?'
  [ "$RC" != 11 ] || fail "retry $BRC --fresh of the blocked land-branch card failed: $(cat "$T/$CASE/run.out")"
  [ "$RC" != 12 ] || fail "retry $BRC --fresh did not move the kept patch under kept-dropped and add the entry of branch lb: $(cat "$T/$CASE/r.out" 2>&1) $(find "$ST" -name "$BRC*" 2>&1) $(cat "$ST/testactions/cards.json" 2>&1)"
  [ "$RC" = 0 ] && [ "$(sed -n 2p "$T/$CASE/run.out")" = "session $BRC tip" ] \
    || fail "the next card of $BRC after retry $BRC --fresh did not start from branch lb's tip (want: session $BRC tip; exit $RC): $(cat "$T/$CASE/run.out")"
  # Bug it catches: the two reviews of the dropped patch counted as the next card's rounds (its first NO-GO reached
  # MAX_REVIEWS) and its rollout action came along with the branch's patch.
  [ "$(sed -n 3p "$T/$CASE/run.out")" = "rounds 0 rollout []" ] \
    || fail "the next card of $BRC after retry $BRC --fresh carried the rounds or rollout of the dropped patch's two reviews (want: rounds 0 rollout []): $(cat "$T/$CASE/run.out")"
}

# #1754 review follow-up. Bug it catches: the chain of a later card stopped at a card marked branchPatch only when that
# card was $from itself (resumeplan(), lib/card.sh). Here BRC's patch is dropped by `retry --fresh` (BRC marked
# branchPatch), its next card c2 resumes the branch patch, has one review with no rollout and blocks with a patch of its
# own, and a plain retry gives c2 back. The card after it carries c2's one review, not the reviews of BRC's dropped patch.
t_branchretryfreshlater() {
  local c2 note
  brsetup keep lb reviews
  # shellcheck disable=SC2016 # $c and $note expanded in fx_in's engine shell
  fx_in 'brretry_in "'"$BRC"'" fresh > "$T/$CASE/r1.out" 2>&1 || { cat "$T/$CASE/r1.out"; exit 11; }
    brnext_in > "$T/$CASE/n1.out" || { cat "$T/$CASE/n1.out"; exit 12; }
    mkdir -p "$ST/kept/$c" && brpatch s.txt again "$ST/kept/$c/$c.patch" \
      && append "$(line "$c" 0 worktree ok "$(jq -cn --arg r "$note" "{reason: \$r}")")" \
      && append "$(line "$c" 0 review NO-GO "{}")" \
      && append "$(line "$c" 0 blocked fail "{\"reason\": \"the review found a fault\", \"kept\": \"kept/$c\"}")" || exit 13
    brretry_in "$c" > "$T/$CASE/r2.out" 2>&1 || { cat "$T/$CASE/r2.out"; exit 14; }
    brnext_in || exit $?'
  [ "$RC" = 0 ] || fail "retry $BRC --fresh -> pick -> block c2 -> retry c2 -> pick failed (exit $RC): $(cat "$T/$CASE/run.out")"
  c2=$(head -n 1 "$T/$CASE/n1.out"); note=$(sed -n 's/^note //p' "$T/$CASE/n1.out")
  [ "$(sed -n 2p "$T/$CASE/n1.out")" = "session $BRC tip" ] && [[ $note == *"kept patch of card $BRC"* ]] \
    || fail "the next card of $BRC after retry $BRC --fresh did not resume branch lb's tip from $BRC: $(cat "$T/$CASE/n1.out")"
  [ "$(sed -n 2p "$T/$CASE/run.out")" = "session $c2 again" ] \
    || fail "the next card of $c2 after retry $c2 did not start from $c2's kept patch (want: session $c2 again): $(cat "$T/$CASE/run.out")"
  [ "$(sed -n 3p "$T/$CASE/run.out")" = "rounds 1 rollout []" ] \
    || fail "the next card of $c2 (which resumed the branch patch of $BRC after retry $BRC --fresh) did not carry only $c2's one review, without the reviews of $BRC's dropped patch (want: rounds 1 rollout []): $(cat "$T/$CASE/run.out")"
}

# #1754, review E6. Bug it catches: `retry <card id> --fresh` of a card whose branch is gone would drop its kept patch,
# the only change it has, and leave the card nothing to land; the refusal leaves the kept patch and the card as they were.
t_branchretryfreshgone() {
  local out
  brsetup keep part
  git -C "$R" branch -D "$PART" > /dev/null || fail "branch $PART could not be removed"
  fx_in 'brretry_in "'"$BRC"'" fresh'; out=$(cat "$T/$CASE/run.out")
  [ "$RC" != 0 ] && grep -qF "its branch $PART is gone" <<<"$out" \
    || fail "retry $BRC --fresh of a card whose branch $PART is gone was not refused as having nothing to land: $out"
  [ -s "$ST/kept/$BRC/$BRC.patch" ] && [ -z "$(find "$ST/kept-dropped" -name "$BRC*" 2>/dev/null)" ] && [ "$(st "select(.card == \"$BRC\") | .step" | tail -n 1)" = blocked ] \
    || fail "the refused retry $BRC --fresh (branch $PART gone) moved the kept patch away or gave the card back: $out $(find "$ST" -name "$BRC*" 2>&1)"
}

# #1863, review E4. Bug it catches: `retry <card id> --fresh` of a land-branch card given back already (its lines in
# the retried file) gave branchback() no lines, so it made no patch from the branch: the kept patch was dropped and the
# next card was built from nothing. Now the kept patch moves out and the next card starts from the branch's tip.
t_branchretryfreshback() {
  local out
  brsetup keep lb reviews
  fx_in 'brretry_in "'"$BRC"'" > "$T/$CASE/r1.out" 2>&1 || { cat "$T/$CASE/r1.out"; exit 11; }
    ! brretry_in "'"$BRC"'" > "$T/$CASE/r2.out" 2>&1 || { cat "$T/$CASE/r2.out"; exit 12; }
    brretry_in "'"$BRC"'" fresh > "$T/$CASE/r3.out" 2>&1 || { cat "$T/$CASE/r3.out"; exit 13; }
    brnext_in || exit $?'
  [ "$RC" != 11 ] || fail "retry $BRC of the blocked land-branch card failed: $(cat "$T/$CASE/run.out")"
  # Review E9. Bug it catches: the refusal of a second plain retry said --fresh builds the next card from nothing.
  [ "$RC" != 12 ] || fail "retry $BRC of the land-branch card given back already was accepted: $(cat "$T/$CASE/run.out")"
  out=$(cat "$T/$CASE/r2.out")
  [[ $out == *"to have its next card start from its branch's tip, run \`conveyor.sh retry $BRC --fresh\`"* ]] \
    || fail "retry $BRC of the land-branch card given back already did not say --fresh starts its next card from the branch's tip: $out"
  [ "$RC" != 13 ] || fail "retry $BRC --fresh of the land-branch card given back was refused: $(cat "$T/$CASE/run.out")"
  out=$(cat "$T/$CASE/r3.out")
  [ -n "$(find "$ST/kept-dropped" -name "$BRC.patch" 2>/dev/null)" ] && [[ $out == *"starts from its branch's tip"* ]] \
    || fail "retry $BRC --fresh of the land-branch card given back did not drop its kept patch for the branch's tip: $out $(find "$ST" -name "$BRC*" 2>&1)"
  [ "$RC" = 0 ] && [ "$(sed -n 2p "$T/$CASE/run.out")" = "session $BRC tip" ] \
    || fail "the next card of $BRC after retry $BRC, then retry $BRC --fresh, did not start from branch lb's tip (want: session $BRC tip; exit $RC): $(cat "$T/$CASE/run.out")"
  # Bug it catches: the lines of a card given back already are in the retried file, where the move's mark never
  # reached them, so the next card carried the dropped patch's two review rounds and its rollout action.
  [ "$(sed -n 3p "$T/$CASE/run.out")" = "rounds 0 rollout []" ] \
    || fail "the next card of $BRC after retry $BRC, then retry $BRC --fresh, carried the rounds or rollout of the dropped patch's two reviews (want: rounds 0 rollout []): $(cat "$T/$CASE/run.out")"
}

# #1863, review E4. Bug it catches: `retry <card id> --fresh` of a land-branch card given back already whose branch is
# gone was accepted and dropped its kept patch, the only change it had. It is refused, and the kept patch stays.
t_branchretryfreshbackgone() {
  local out
  brsetup keep lb retried
  git -C "$R" branch -D lb > /dev/null || fail "branch lb could not be removed"
  # Self-heals entry h560006bc77a4. Bug it catches: the refusal of a second plain retry told the owner to run --fresh
  # to start from the branch's tip, though branch lb is gone and branchback() refuses that command.
  fx_in '! brretry_in "'"$BRC"'" > "$T/$CASE/r1.out" 2>&1 || exit 11
    ! brretry_in "'"$BRC"'" fresh > "$T/$CASE/r2.out" 2>&1 || exit 12'
  [ "$RC" != 11 ] || fail "retry $BRC of the land-branch card given back already was accepted: $(cat "$T/$CASE/r1.out")"
  out=$(cat "$T/$CASE/r1.out")
  [[ $out != *"--fresh"* && $out == *"its branch lb is gone"* ]] \
    || fail "retry $BRC of a land-branch card given back already, its branch lb gone, still advised --fresh or did not say the branch is gone: $out"
  out=$(cat "$T/$CASE/r2.out")
  [ "$RC" = 0 ] && grep -qF "its branch lb is gone" <<<"$out" \
    || fail "retry $BRC --fresh of a land-branch card given back, its branch lb gone, was not refused as having nothing to land: $out"
  [ -s "$ST/kept/$BRC/$BRC.patch" ] && [ -z "$(find "$ST/kept-dropped" -name "$BRC*" 2>/dev/null)" ] \
    || fail "the refused retry $BRC --fresh (branch lb gone) moved the kept patch away: $out $(find "$ST" -name "$BRC*" 2>&1)"
}

# #1863, review E8. What must stay true: a card given back already that `shut` takes off the record stays off it. The
# other writer is `shut <card id>` (testcardact()), which takes only the record's lock, not the lock `retry` runs
# under, so it can act between retry()'s read of the card's entry and branchback()'s. Bug it catches: branchback() read
# the record again, found no entry, and joined the card as a new one, so the loop picked the shut card again. The
# git stand-in runs the real shut at branchback()'s branch lookup, which comes between the two reads.
t_branchretryfreshshut() {
  local out g
  brsetup keep lb retried
  g=$(command -v git) && mkdir -p "$T/$CASE/gitbin" && touch "$T/$CASE/shut.at" || fail "the git stand-in could not be made"
  printf '#!/usr/bin/env bash\nif [ "$*" = "rev-parse -q --verify refs/heads/lb^{commit}" ] && rm "%s" 2>/dev/null; then bash "%s" shut "%s" > "%s" 2>&1; fi\nexec "%s" "$@"\n' \
    "$T/$CASE/shut.at" "$SRC/conveyor.sh" "$BRC" "$T/$CASE/shut.out" "$g" > "$T/$CASE/gitbin/git" && chmod +x "$T/$CASE/gitbin/git" || fail "the git stand-in could not be written"
  out=$(PATH=$T/$CASE/gitbin:$PATH loopstdb retry "$BRC" --fresh 2>&1)
  [ ! -e "$T/$CASE/shut.at" ] && ! jq -e --arg c "$BRC" 'any(.cards[]?; .card == $c)' "$ST/testactions/cards.json" >/dev/null \
    || fail "retry $BRC --fresh, with shut $BRC run between its read of the card's entry and branchback()'s, left the shut card on the record of the cards with no GitHub issue: retry: $out shut: $(cat "$T/$CASE/shut.out" 2>&1) record: $(cat "$ST/testactions/cards.json")"
}

# Review follow-up of #1754. What must stay true: branchmark() reads the retried file and writes it back whole under
# the lock on $STATE.checked.lock, so the snapshot's copy (snapcopy(), lib/snapshot.sh) reads that file before the
# rewrite or after it, never between. The copy takes that lock and not the records' lock that `retry` holds. Bug it
# catches: with no lock in branchmark(), a copy taken between its read and its write held the card's lines without
# the branchPatch mark. Also caught: a lock taken only after that read. A python3 stand-in runs the real read of the
# retried file by branchmark() (the state database's `ask -o <records>.tag lines retried`). Then it starts the real
# `conveyor.sh snapshot --fresh`, and does not let branchmark() go on to its write until the snapshot's first wait at
# that lock has come. The snapshot takes the lock and reads the retried file in its own Python process
# (snapcopy() of pylib/snapshot/records.py), so the stand-in runs that process through snapwrap.py: at its first take
# of that lock, the wrapper records whether the lock was free (flock.got: the stand-in then also waits for the snapshot
# to end) or held (flock.blocked). The snapshot's own read of the retried file under that lock is kept as
# snapretried.jsonl.
t_branchretryfreshsnap() {
  local out s=$T/$CASE
  brsetup keep lb retried
  mkdir -p "$s/bin" && touch "$s/mark.at" && mkfifo "$s/flock.ev" "$s/snap.ev" || fail "the stand-in's folder or FIFOs could not be made"
  # The snapshot closes fd 5 (branchmark()'s lock) and fd 9 (the records' lock): if it kept them open, they would
  # stay held while it waits for the lock, and it would never get it. The snapshot runs its build as
  # `python3 -S -c <PYMOD> pylib.snapshot.__main__ ...` (snappy(), commands/snapshot.sh): that one runs through
  # snapwrap.py, which signals flock.ev ("got" or "blocked") on its first checked-lock attempt, and runs the PYMOD it
  # is given (lib/records.sh) after its patches.
  cat > "$s/bin/python3" <<'EOF' || fail "the python3 stand-in could not be written"
#!/usr/bin/env bash
if [ -n "${BM_INSNAP:-}" ] && [ "${4:-}" = pylib.snapshot.__main__ ]; then exec "$BM_PY" -S "$BM_S/snapwrap.py" "${@:3}"; fi
"$BM_PY" "$@"; rc=$?
if [[ " $* " == *" ask -o $BM_ST/cards.jsonl.tag lines retried "* ]] && [ "$rc" = 0 ] && rm "$BM_S/mark.at" 2>/dev/null; then
  exec 7<> "$BM_S/flock.ev"
  ( BM_INSNAP=1 bash "$BM_SRC/conveyor.sh" snapshot --fresh > "$BM_S/snap.out" 2>&1 7>&-; echo $? > "$BM_S/snap.rc"; echo end >&7; echo done > "$BM_S/snap.ev" ) < /dev/null > /dev/null 2>&1 5>&- 9>&- & snp=$!
  ev=''; read -r -t 60 ev <&7
  [ "$ev" != got ] || wait "$snp"
  exec 7>&-
fi
exit "$rc"
EOF
  # Two commands, not `... && cat <<'EOF' || fail`: bash 5.2's `declare -f`, which the runner sends each case through
  # (lib.sh), prints the `||` after the here-document's end word, so the case did not load ("command not found").
  cat > "$s/snapwrap.py" <<'EOF' || fail "the snapshot's wrapper could not be written"
import contextlib, os, sys
from pylib import locks
from pylib.snapshot import records
s, lock, real, ask, inlock = os.environ["BM_S"], os.environ["BM_ST"] + "/cards.jsonl.checked.lock", locks.held, records.ask, []
@contextlib.contextmanager
def held(path, shared=False, wait=True):
    with contextlib.ExitStack() as x:
        try:
            if path != lock or not wait:
                raise FileExistsError
            os.mkdir(s + "/flock.first")
        except FileExistsError:
            yield x.enter_context(real(path, shared, wait))
            return
        try:
            fd = x.enter_context(real(path, shared, False))
            open(s + "/flock.got", "w").close()
            with open(s + "/flock.ev", "w", encoding="utf-8") as w:
                w.write("got\n")
        except BlockingIOError:
            open(s + "/flock.blocked", "w").close()
            with open(s + "/flock.ev", "w", encoding="utf-8") as w:
                w.write("blocked\n")
            fd = x.enter_context(real(path, shared, True))
        inlock.append(1)
        try:
            yield fd
        finally:
            inlock.clear()
def asked(folder, qs):
    out = ask(folder, qs)
    for (q, a), r in zip(qs, out):
        if inlock and q == "lines" and a == ["retried"]:
            with open(s + "/snapretried.jsonl", "w", encoding="utf-8") as w:
                w.writelines(l + "\n" for l in r)
    return out
locks.held, records.ask = held, asked
exec(sys.argv.pop(1), {"__name__": "__main__"})
EOF
  chmod +x "$s/bin/python3" || fail "the stand-in could not be made runnable"
  exec 6<> "$s/snap.ev"
  out=$(BM_S=$s BM_ST=$ST BM_SRC=$SRC BM_PY=$(command -v python3) PATH=$s/bin:$PATH loop retry "$BRC" --fresh 2>&1 6>&-) \
    || { exec 6>&-; fail "retry $BRC --fresh of the land-branch card given back was refused: $out"; }
  [ ! -e "$s/mark.at" ] || { exec 6>&-; fail "retry $BRC --fresh never read the retried file in branchmark(), so no snapshot ran there: $out"; }
  read -r -t 60 _ <&6 || { exec 6>&-; fail "the snapshot started at branchmark()'s read of the retried file did not end: $(cat "$s/snap.out" 2>&1)"; }
  exec 6>&-
  [ "$(cat "$s/snap.rc")" = 0 ] && [ -s "$s/snapretried.jsonl" ] \
    || fail "the snapshot started at branchmark()'s read of the retried file failed, or did not read that file: $(cat "$s/snap.out")"
  jq -se --arg c "$BRC" 'map(select(.card == $c and .step == "blocked")) | length > 0 and all(.branchPatch == true)' "$s/snapretried.jsonl" > /dev/null \
    || fail "the snapshot started during branchmark()'s rewrite of the retried file (retry $BRC --fresh) read blocked lines of $BRC without the branchPatch mark: $(cat "$s/snapretried.jsonl")"
  [ -e "$s/flock.blocked" ] || fail "the snapshot started at branchmark()'s read of the retried file (retry $BRC --fresh) got the lock on $ST/cards.jsonl.checked.lock at once: branchmark() did not hold it"
}

# #1754, review E2. Bug it catches: a refused `retry <card id> --fresh` (a Foreman session may not give back a landing
# of the fast lane's branch: owneronly()) had already moved the card's kept patch away, so the card stayed blocked
# without its work.
t_branchretryfreshlane() {
  local out
  brsetup keep fast-lane
  fx_in 'CONVEYOR_FOREMAN=1 brretry_in "'"$BRC"'" fresh'; out=$(cat "$T/$CASE/run.out")
  [ "$RC" != 0 ] && grep -qF "the owner's alone" <<<"$out" \
    || fail "retry $BRC --fresh (CONVEYOR_FOREMAN=1) of the fast-lane landing was not refused as the owner's alone: $out"
  [ -s "$ST/kept/$BRC/$BRC.patch" ] && [ -z "$(find "$ST/kept-dropped" -name "$BRC*" 2>/dev/null)" ] \
    || fail "the refused retry $BRC --fresh (CONVEYOR_FOREMAN=1) moved the kept patch away: $out $(find "$ST" -name "$BRC*" 2>&1)"
}

# #1673, review E1. Bug it catches: `retry <card id>` queued a blocked landing of the fast lane's branch from a Foreman
# session, which land-branch itself refuses there (owneronly()): the lane's change lands on the owner's command alone.
t_branchretrylane() {
  local out
  brsetup "" fast-lane
  fx_in 'CONVEYOR_FOREMAN=1 brretry_in "'"$BRC"'"'; out=$(cat "$T/$CASE/run.out")
  [ "$RC" != 0 ] && grep -qF "the owner's alone" <<<"$out" \
    || fail "retry $BRC (CONVEYOR_FOREMAN=1) of the blocked fast-lane landing was not refused as the owner's alone: $out"
  [ "$(st "select(.card == \"$BRC\") | .step" | tail -n 1)" = blocked ] && ! grep -qF "$BRC" "$ST/testactions/cards.json" 2>/dev/null \
    || fail "retry $BRC (CONVEYOR_FOREMAN=1) was refused but still gave the card back: $(st "select(.card == \"$BRC\")") $(cat "$ST/testactions/cards.json" 2>&1)"
}

# Review follow-up of #1673. Bug it catches: a Foreman's `retry <card id>` over ssh (foreman/lib.sh ask() sets
# CONVEYOR_RETRYBY=foreman, not CONVEYOR_FOREMAN=1, and its session id does not reach the host) queued the blocked
# fast-lane landing, as owneronly() read neither.
t_branchretrylaneby() {
  local out
  brsetup "" fast-lane
  out=$(CONVEYOR_RETRYBY=foreman loopstdb retry "$BRC" 2>&1); [ $? != 0 ] && grep -qF "the owner's alone" <<<"$out" \
    || fail "retry $BRC (CONVEYOR_RETRYBY=foreman) of the blocked fast-lane landing was not refused as the owner's alone: $out"
  [ "$(st "select(.card == \"$BRC\") | .step" | tail -n 1)" = blocked ] && ! grep -qF "$BRC" "$ST/testactions/cards.json" 2>/dev/null \
    || fail "retry $BRC (CONVEYOR_RETRYBY=foreman) was refused but still gave the card back: $(st "select(.card == \"$BRC\")") $(cat "$ST/testactions/cards.json" 2>&1)"
}

# #1673 D2. Bug it catches: Needs you and `foreman status` named a blocked land-branch card of issue 0 "#0", which
# `retry 0` refuses. Health's blocked list names it "Branch: lb", and the Foreman's status (watch-conveyor.sh --status)
# shows that name with its card id, read from the engine's own snapshot.
t_branchneeds() {
  local snap out h
  brsetup
  snap=$T/$CASE/snap.json; loop snapshot --fresh > "$snap" || fail "the snapshot failed"
  h=$(jq -c --arg c "$BRC" '[.health.blocked[] | select(.card == $c) | .name]' "$snap")
  [ "$h" = '["Branch: lb"]' ] || fail "health's blocked list does not name card $BRC Branch: lb: $h"
  # The Board's Needs you reads its cards' names from needsYou.blocked (rows.jq row()), not from health.
  h=$(jq -c --arg c "$BRC" '[.needsYou.blocked[] | select(.card == $c) | .name]' "$snap")
  [ "$h" = '["Branch: lb"]' ] || fail "the Board's Needs you (needsYou.blocked) does not name card $BRC Branch: lb: $h"
  mkdir -p "$T/$CASE/xdg/conveyor" && jq -n --arg m "$R" '{records: [{repo: "alpha", main: $m}]}' > "$T/$CASE/xdg/conveyor/host.json" || fail "the host file could not be written"
  out=$(XDG_CONFIG_HOME=$T/$CASE/xdg CONVEYOR_FOREMAN_DIR=$T/$CASE/foreman CONVEYOR_FOREMAN_ASK="cat $snap" CONVEYOR_MAIN=$R bash "$SRC/foreman/watch-conveyor.sh" --status 2>&1)
  grep -qF "Branch: lb (card $BRC)" <<<"$out" && ! grep -qF '#0' <<<"$out" \
    || fail "foreman status (watch-conveyor.sh --status on the snapshot of blocked card $BRC) does not name it Branch: lb (card $BRC), or says #0: $out"
}

# Bug it catches: `retry <card id>` of a blocked land-branch card that kept a patch built the entry's body from the
# branch's tip now, so a commit the branch gained after the landing put its `Depends on: #9` on the entry, and the
# next card waited for #9 (testpick()) though its kept patch holds none of that commit. The body now holds the commit
# messages up to the tip the card was picked at (its picked line's tip, landbranch()).
t_branchretrylater() {
  local b tip
  brsetup keep; tip=$(git -C "$R" rev-parse lb); brlater
  [ "$(st "select(.card == \"$BRC\" and .step == \"picked\") | .tip")" = "$tip" ] || fail "the picked line of land-branch card $BRC does not name the tip $tip it was picked at: $(st "select(.card == \"$BRC\")")"
  fx_in 'brretry_in "'"$BRC"'"'
  [ "$RC" = 0 ] || fail "retry $BRC failed: $(cat "$T/$CASE/run.out")"
  b=$(brbody "$BRC")
  grep -qF 'fix(tooling): lb change' <<<"$b" && ! grep -qF 'Depends on' <<<"$b" \
    || fail "after retry $BRC, whose kept patch is of tip $tip, and a later commit with Depends on: #9 on lb, the entry's body is not that of tip $tip (want its commit message, no Depends on): $b"
}

# Bug it catches: the Board's Approve (cardyes) of a land-branch card held for the yes, not given back yet, built the
# body of the entry it joins from the branch's tip now (cardyeson(), lib/testcardact.sh), as retry did: the later
# commit's `Depends on: #9` made the next card wait for #9. cardyeson() is under test on the lines the real landing
# wrote, then the real `retry` calls that follow the yes.
t_branchyeslater() {
  local b
  brsetup keep; brlater
  fx_in '. "$SRC/lib/testcardact.sh"
    append "$(line "'"$BRC"'" 0 blocked fail "$(jq -cn --arg r "${YES}x" --arg k "kept/'"$BRC"'" "{reason: \$r, kept: \$k}")")" \
      && cardyeson "'"$BRC"'" "Visible change approved: x" || exit 11
    brbody "'"$BRC"'" > "$T/$CASE/b1"
    brretry_in "'"$BRC"'" && brretry_in "'"$BRC"'" fresh || exit 12'
  b=$(cat "$T/$CASE/b1" 2>/dev/null)
  [ "$RC" != 11 ] && grep -qF 'fix(tooling): lb change' <<<"$b" && grep -qF 'Visible change approved: x' <<<"$b" && ! grep -qF 'Depends on' <<<"$b" \
    || fail "cardyeson $BRC 'Visible change approved: x', its kept patch of lb's tip at landing and lb then given a commit with Depends on: #9, gave the body (want the landing tip's commit message and the yes, no Depends on; exit $RC): $b $(cat "$T/$CASE/run.out")"
  # Review E2. Bug it catches: `retry <card id>` after the yes, then `retry <card id> --fresh`, made the patch from lb's
  # tip now, its later commit included, but left the entry's body of the older tip: testpick() did not wait for #9.
  [ "$RC" = 0 ] || fail "retry $BRC, then retry $BRC --fresh, after its yes failed: $(cat "$T/$CASE/run.out")"
  b=$(brbody "$BRC")
  grep -qF 'fix(tooling): lb more' <<<"$b" && grep -qF 'Depends on: #9' <<<"$b" && grep -qF 'Visible change approved: x' <<<"$b" \
    || fail "after cardyeson $BRC, retry $BRC and retry $BRC --fresh (the patch now of lb's tip, with its Depends on: #9), the entry's body lacks that tip's commit message, its Depends on: #9 or the yes: $b"
}

# D1 of #2586, review E1 and E2. Bugs it catches: decide refused a blocked land-branch card not given back yet, as it
# has no entry of the cards with no GitHub issue; and `retry`, then `retry --fresh`, made the entry's body again from
# the branch's commit messages (branchrebody()) and dropped the owner's decision while decide said it was kept. Now the
# card joins an entry named by its branch (cardjoin()), and its body keeps the decision, once, through both retries.
t_branchdecide() {
  local out b
  brsetup keep
  out=$(CONVEYOR_NOW=1764470580 loopstdb decide "$BRC" 'Keep the kept patch.' 2>&1) && [[ $out == *"card $BRC keeps the owner's decision of 2025-11-30T02:43:00Z"* ]] \
    || fail "decide $BRC of a blocked land-branch card not given back yet failed: $out"
  [ "$(jq -c --arg c "$BRC" '[.cards[] | select(.card == $c) | .label]' "$ST/testactions/cards.json")" = '["Branch: lb"]' ] \
    || fail "decide $BRC did not join the land-branch card to one entry named Branch: lb: $(cat "$ST/testactions/cards.json")"
  fx_in 'brretry_in "'"$BRC"'" && brretry_in "'"$BRC"'" fresh'
  [ "$RC" = 0 ] || fail "retry $BRC, then retry $BRC --fresh, after decide $BRC failed: $(cat "$T/$CASE/run.out")"
  b=$(brbody "$BRC")
  [[ $b == *"change of branch lb"*"## Owner decisions"$'\n\n'"Scope: the text above is the card, as it was filed."*"### The owner's decision of 2025-11-30T02:43:00Z"$'\n\n'"> Keep the kept patch." ]] \
    && [ "$(grep -c '^## Owner decisions$' <<<"$b")" = 1 ] \
    || fail "after decide $BRC, retry $BRC and retry $BRC --fresh, the entry's body lacks the branch's text or the decision, or holds the decisions twice: $b"
}

# BRDEPMSG: a commit message whose own text has the owner's decisions heading, then a `Depends on: #9`.
BRDEPMSG=$'fix(tooling): lb change\n\n## Owner decisions\nDepends on: #9'
# Bug it catches: a `## Owner decisions` line of the branch's commit message counted as the section decide writes. The
# first decide then added no heading nor scope line (DECIDEJQ), and once the branch was amended to drop its
# `Depends on: #9`, `retry --fresh` kept the old message from that line on (branchrebody()), so the next card still
# waited for #9. Now decide writes its own section, and `retry --fresh` keeps it alone.
t_branchdecidedep() {
  local b
  BRMSG=$BRDEPMSG brsetup keep
  fx_in 'CONVEYOR_NOW=1764470580 brdecide_in "'"$BRC"'" "Keep the kept patch." || exit 11
    brbody "'"$BRC"'" > "$T/$CASE/b1"
    bramend lb "fix(tooling): lb change" || exit 12
    brretry_in "'"$BRC"'" fresh || exit 13'
  [ "$RC" != 11 ] || fail "decide $BRC failed: $(cat "$T/$CASE/run.out")"
  [[ $(cat "$T/$CASE/b1") == *"Depends on: #9"*"## Owner decisions"$'\n\n'"Scope: the text above is the card, as it was filed."*"> Keep the kept patch." ]] \
    || fail "decide $BRC, whose commit message has '## Owner decisions' then Depends on: #9, wrote no section of its own after that text: $(cat "$T/$CASE/b1")"
  [ "$RC" = 0 ] || fail "retry $BRC --fresh after amend failed (exit $RC): $(cat "$T/$CASE/run.out")"
  b=$(brbody "$BRC")
  ! grep -qF 'Depends on' <<<"$b" && [ "$(grep -c '^## Owner decisions$' <<<"$b")" = 1 ] \
    && [[ $b == *"## Owner decisions"$'\n\n'"Scope: the text above is the card, as it was filed."*"### The owner's decision of 2025-11-30T02:43:00Z"$'\n\n'"> Keep the kept patch." ]] \
    || fail "retry $BRC --fresh after decide $BRC and an amend of lb that drops '## Owner decisions' and Depends on: #9 kept that dependency, or lost the decision: $b"
}
# Bug it catches (stale data): an entry an older engine's decide left with no section of its own (the decision under
# the commit message's `## Owner decisions` line, no scope line) still gave `retry --fresh` the old message's
# `Depends on: #9`; the decision is kept from its own heading (DECIDEAT) on, once.
t_branchdecidedepold() {
  local b
  BRMSG=$BRDEPMSG brsetup keep lb decided
  broldentry "$BRC"
  bramend lb 'fix(tooling): lb change' || fail "branch lb could not be amended"
  fx_in 'brretry_in "'"$BRC"'" fresh'
  [ "$RC" = 0 ] || fail "retry $BRC --fresh failed: $(cat "$T/$CASE/run.out")"
  b=$(brbody "$BRC")
  ! grep -qF 'Depends on' <<<"$b" && [ "$(grep -c "^### The owner's decision of 2025-11-30T02:43:00Z$" <<<"$b")" = 1 ] && [[ $b == *"> Keep the kept patch." ]] \
    || fail "retry $BRC --fresh of an older entry (its decision under the commit message's '## Owner decisions' and Depends on: #9) kept that dependency, or lost the decision: $b"
}
# Bug it catches (stale data, two items): a second decide on an entry an older engine left puts a section of its own
# after the first decision, and `retry --fresh` kept only that section, losing the first decision.
t_branchdecidedepold2() {
  local b
  BRMSG=$BRDEPMSG brsetup keep lb decided
  broldentry "$BRC"
  fx_in 'CONVEYOR_NOW=1764470640 brdecide_in "'"$BRC"'" "Use the current branch tip." || exit 11
    bramend lb "fix(tooling): lb change" || exit 12
    brretry_in "'"$BRC"'" fresh || exit 13'
  [ "$RC" = 0 ] || fail "second decide or retry $BRC --fresh failed (exit $RC): $(cat "$T/$CASE/run.out")"
  b=$(brbody "$BRC")
  ! grep -qF 'Depends on' <<<"$b" && [ "$(grep -c '^> Keep the kept patch.$' <<<"$b")" = 1 ] && [[ $b == *"> Keep the kept patch."*"> Use the current branch tip." ]] \
    || fail "retry $BRC --fresh of an older entry with a second decision (decide 'Use the current branch tip.' after 'Keep the kept patch.') kept Depends on: #9, or lost or doubled a decision: $b"
}

# Review F1 of #2586's follow-up. Bug it catches: decide on a blocked land-branch card picked before picked lines named
# their tip, with a kept patch, exited 1 and kept nothing (cardjoin() refused it through branchkepttip()), though
# `retry --fresh` still takes the card. Now the decision joins an entry, the kept patch stays, a plain `retry` still
# refuses the card (the patch's `Depends on:` lines cannot be read), and `retry --fresh` keeps the decision.
t_branchdecideoldtip() {
  local b
  brsetup keep
  fx_in 'stdb ask lines cards | jq -c "if .card == \"'"$BRC"'\" and .step == \"picked\" then del(.tip) else . end" | stdb rewrite cards \
      && [ -z "$(st "select(.card == \"'"$BRC"'\" and .step == \"picked\") | .tip // empty")" ] || exit 11
    CONVEYOR_NOW=1764470580 brdecide_in "'"$BRC"'" "Use the current branch tip." > "$T/$CASE/d.out" 2>&1 \
      && [ -s "$ST/kept/'"$BRC"'/'"$BRC"'.patch" ] || { cat "$T/$CASE/d.out"; exit 12; }
    brbody "'"$BRC"'" > "$T/$CASE/b1"
    ! brretry_in "'"$BRC"'" > "$T/$CASE/r1.out" 2>&1 || { cat "$T/$CASE/r1.out"; exit 13; }
    brretry_in "'"$BRC"'" fresh > "$T/$CASE/r2.out" 2>&1 || { cat "$T/$CASE/r2.out"; exit 14; }'
  [ "$RC" != 11 ] || fail "the tip of the picked line of $BRC could not be dropped: $(cat "$T/$CASE/run.out")"
  [ "$RC" != 12 ] && [[ $(cat "$T/$CASE/d.out") == *"card $BRC keeps the owner's decision of 2025-11-30T02:43:00Z"* ]] \
    && [[ $(cat "$T/$CASE/b1") == *"> Use the current branch tip." ]] \
    || fail "decide $BRC 'Use the current branch tip.', its picked line naming no tip and its kept patch in place, did not keep the decision on an entry with the patch left in place: $(cat "$T/$CASE/d.out" 2>&1) $(cat "$ST/testactions/cards.json" 2>&1)"
  [ "$RC" != 13 ] && [[ $(cat "$T/$CASE/r1.out") == *"retry $BRC --fresh"* ]] \
    || fail "plain retry $BRC after the decision, its picked line naming no tip, was not refused naming retry --fresh: $(cat "$T/$CASE/r1.out" 2>&1)"
  [ "$RC" = 0 ] && b=$(brbody "$BRC") && [[ $b == *"change of branch lb"*"> Use the current branch tip." ]] \
    || fail "retry $BRC --fresh after decide $BRC, its picked line naming no tip, failed or dropped the decision: $(cat "$T/$CASE/r2.out" 2>&1) $b"
}

# Review F2 of #2586's follow-up. Bug it catches: decide on a shut land-branch card whose lines the archive moved to
# the ended list read the live records alone, found no branch and exited 2, though `retry` still takes the card from
# that list. Now its lines are read from the ended list too (cardall()), and the decision joins an entry `retry` keeps.
t_branchdecideended() {
  local b
  brsetup keep
  # The archive run's move of the card, as archwrite() (lib/archive.sh) makes it: its ENDSEL lines to the ended list.
  fx_in 'locked shut "'"$BRC"'" "[]" || exit 11
    mkdir -p "${ENDED%/*}" && stdb ask lines cards > "$T/$CASE/all" && grep -F "\"card\":\"'"$BRC"'\"," "$T/$CASE/all" | jq -c "select($ENDSEL)" > "$ENDED" \
      && { grep -vF "\"card\":\"'"$BRC"'\"," "$T/$CASE/all" || [ $? = 1 ]; } | stdb rewrite cards \
      && [ -z "$(st "select(.card == \"'"$BRC"'\")")" ] && grep -qF "\"step\":\"picked\"" "$ENDED" || exit 12
    CONVEYOR_NOW=1764470580 brdecide_in "'"$BRC"'" "Keep the change." > "$T/$CASE/d.out" 2>&1 || { cat "$T/$CASE/d.out"; exit 13; }
    brretry_in "'"$BRC"'" > "$T/$CASE/r.out" 2>&1 || { cat "$T/$CASE/r.out"; exit 14; }'
  [ "$RC" != 11 ] || fail "shut $BRC failed: $(cat "$T/$CASE/run.out")"
  [ "$RC" != 12 ] || fail "the lines of shut card $BRC could not be moved to the ended list: $(cat "$T/$CASE/run.out")"
  [ "$RC" != 13 ] && [[ $(cat "$T/$CASE/d.out") == *"card $BRC keeps the owner's decision of 2025-11-30T02:43:00Z"* ]] \
    || fail "decide $BRC 'Keep the change.' of a shut land-branch card whose lines are in the ended list alone did not keep the decision: $(cat "$T/$CASE/d.out" 2>&1)"
  [ "$RC" = 0 ] && b=$(brbody "$BRC") && [[ $b == *"change of branch lb"*"> Keep the change." ]] \
    || fail "retry $BRC after decide $BRC, its lines in the ended list alone, failed or dropped the decision: $(cat "$T/$CASE/r.out" 2>&1) $b"
}

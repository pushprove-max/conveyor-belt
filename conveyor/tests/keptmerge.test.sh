#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: a card that starts from a blocked card's kept patch that no longer applies to main merges it three ways
# before it takes the port path (resumeplan(), lib/card.sh; keptmerge(), lib/claim.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/resume.sh"

# #12's first card changes line 5 of m.txt and its build fails, so it blocks with that change as its kept patch. Main
# then changes line 2, inside the patch's context but not next to its line, so the patch no longer applies plainly and
# git merges it three ways with no conflict. Bug it catches: the retried card took the port path, a model session paid
# only to run that merge (its brief told it to bring the kept patch onto main), and it did not start from the change.
t_keptmergenear() {
  local old
  setup "[$(issue 12 2026-01-01)]"
  printf '%s\n' 1 2 3 4 5 6 > "$R/m.txt"
  git -C "$R" add m.txt && git -C "$R" commit -qm m && git -C "$R" push -q origin main || fail "main's m.txt could not be made"
  echo "printf '%s\n' 1 2 3 4 five 6 > m.txt; exit 3" > "$STUB/build"
  # loop: the block of a failed build, which keeps the patch the next card starts from
  loop run >/dev/null; old=$(st 'select(.issue == 12 and .step == "blocked") | .card')
  [ -n "$old" ] && [ -s "$ST/kept/$old/$old.patch" ] || fail "#12 was not blocked with a kept patch: $(st 'select(.issue == 12) | .step' | tr '\n' ,)"
  printf '%s\n' 1 TWO 3 4 5 6 > "$R/m.txt"
  git -C "$R" commit -qam near && git -C "$R" push -q origin main || fail "main could not be moved"
  git -C "$R" apply --check "$ST/kept/$old/$old.patch" 2>/dev/null && fail "the kept patch still applies plainly to main: the case tests nothing"
  echo "$GO" > "$STUB/review.1"; echo 'cp "$STUB/brief" "$STUB/brief.12"; git diff --cached > "$STUB/staged.12"; cat m.txt > "$STUB/m.12"' > "$STUB/build"
  # loop: the card's start from the kept patch through card() up to its build session's brief and its landing
  loop retry 12 >/dev/null && loop run >/dev/null || fail "run of the retried #12 exited non-zero"
  [ "$(st "select(.issue == 12 and .step == \"worktree\" and .card != \"$old\") | .reason")" = "merged the kept patch of card $old onto main: one session, then review" ] \
    || fail "the retried card's note does not say the kept patch was merged onto main: $(st 'select(.issue == 12) | "\(.step) \(.result) \(.reason)"' | tr '\n' ,)"
  grep -qx '+five' "$STUB/staged.12" && grep -qx ' TWO' "$STUB/staged.12" \
    || fail "the retried card's session did not start with the merged change staged: $(cat "$STUB/staged.12" 2>&1)"
  [ "$(cat "$STUB/m.12" 2>&1)" = "$(printf '%s\n' 1 TWO 3 4 five 6)" ] \
    || fail "the retried card's session did not start with the merged change in its worktree: $(cat "$STUB/m.12" 2>&1)"
  ! grep -q "^# This card brings the change of blocked card" "$STUB/brief.12" || fail "the retried card's session was a port session: $(cat "$STUB/brief.12")"
}

# #9's kept patch changes line 1 of a.txt, and main changes the same line, so the three-way merge conflicts. Bug it
# catches: the try's conflict markers or staged files were left in the worktree that the port session starts from,
# or the card did not take the port path.
t_keptmergesame() {
  resumesetup 9
  portkept 9 c1-9 'the build failed (exit 3)' 'echo uno > a.txt'
  echo ONE > "$R/a.txt"; git -C "$R" commit -qam same || fail "main could not be moved"
  loop retry 9 >/dev/null || fail "retry of #9 exited non-zero"
  resumed 9 'git -C "$wt" status --porcelain > "$T/$CASE/status"; cat "$wt/a.txt" > "$T/$CASE/a"'
  [ "$(jq -c '[.rc, .mode, .note, .staged]' <<<"$RESUMED")" = '[0,"port","the kept patch of card c1-9 no longer applies to main: one session brings it onto main, then review",[]]' ] \
    || fail "a kept patch whose three-way merge conflicts did not take the port path with today's note: $RESUMED"
  [ ! -s "$T/$CASE/status" ] && [ "$(cat "$T/$CASE/a")" = ONE ] \
    || fail "the worktree is not as main before the port session: $(cat "$T/$CASE/status" "$T/$CASE/a" 2>&1)"
}

# #9's card stopped for the owner's yes after its review, and the issue was edited since (its kept body asks another
# thing), so a plain apply would give one session, then review (keptway() review). Main changes line 2, near the
# patch's line 5. Bug it catches: the yes-stop check skipped the three-way try, so the card took the port path (a
# session paid only to merge) instead of starting a session from the merged change.
t_keptmergeyes() {
  local yes
  resumesetup 9
  FXWT=$T/$CASE/none fx_in 'printf %s "$YES"'; yes=$(cat "$T/$CASE/run.out")
  [[ $yes == "visible to customers or staff: needs "* ]] || fail "the engine's yes reason could not be read: $yes"
  printf '%s\n' 1 2 3 4 5 6 > "$R/m.txt"; git -C "$R" add m.txt && git -C "$R" commit -qm m || fail "main's m.txt could not be made"
  portkept 9 c1-9 "${yes}guests see a new Pay button" "printf '%s\n' 1 2 3 4 five 6 > m.txt" "$YES"$'\nVERDICT: GO'
  issue 9 2026-01-01 | jq -c '.body = "an older ask"' > "$K/c1-9.body" || fail "the kept body could not be written"
  printf '%s\n' 1 TWO 3 4 5 6 > "$R/m.txt"; git -C "$R" commit -qam near || fail "main could not be moved"
  git -C "$R" apply --check "$K/c1-9.patch" 2>/dev/null && fail "the kept patch still applies plainly to main: the case tests nothing"
  loop retry 9 >/dev/null || fail "retry of #9 exited non-zero"
  resumed 9 'cat "$wt/m.txt" > "$T/$CASE/m"'
  [ "$(jq -c '[.rc, .mode, .note, .staged]' <<<"$RESUMED")" = '[0,"session","merged the kept patch of card c1-9 onto main: one session, then review",["m.txt"]]' ] \
    || fail "a yes-stopped card whose issue changed since its review did not start a session from the merged kept patch: $RESUMED"
  [ "$(cat "$T/$CASE/m")" = "$(printf '%s\n' 1 TWO 3 4 five 6)" ] || fail "the worktree does not hold the merged change: $(cat "$T/$CASE/m")"
}

# #9's card stopped for the owner's yes after a GO review, and the issue is as that review read it, so a plain apply
# would land it with no build and no review. Main changes line 2, near the patch's line 5. Bug it catches: such a card
# took the port path (a session paid only to merge), or landed the merged change on the kept review, which never read
# it: it must start no session and get one review of the merged change (mode merge, fin the kept verdict).
t_keptmergeland() {
  local yes
  resumesetup 9
  FXWT=$T/$CASE/none fx_in 'printf %s "$YES"'; yes=$(cat "$T/$CASE/run.out")
  [[ $yes == "visible to customers or staff: needs "* ]] || fail "the engine's yes reason could not be read: $yes"
  printf '%s\n' 1 2 3 4 5 6 > "$R/m.txt"; git -C "$R" add m.txt && git -C "$R" commit -qm m || fail "main's m.txt could not be made"
  portkept 9 c1-9 "${yes}guests see a new Pay button" "printf '%s\n' 1 2 3 4 five 6 > m.txt" "$YES"$'\nVERDICT: GO'
  issue 9 2026-01-01 > "$K/c1-9.body" || fail "the kept body could not be written"
  printf '%s\n' 1 TWO 3 4 5 6 > "$R/m.txt"; git -C "$R" commit -qam near || fail "main could not be moved"
  git -C "$R" apply --check "$K/c1-9.patch" 2>/dev/null && fail "the kept patch still applies plainly to main: the case tests nothing"
  loop retry 9 >/dev/null || fail "retry of #9 exited non-zero"
  resumed 9 'cat "$wt/m.txt" > "$T/$CASE/m"'
  [ "$(jq -c '[.rc, .mode, .fin, .note, .staged]' <<<"$RESUMED")" = '[0,"merge","GO","merged the kept patch of card c1-9 onto main: no session, one review of the merged change",["m.txt"]]' ] \
    || fail "a yes-stopped card whose kept patch merges three ways did not take one review of the merged change with no session: $RESUMED"
  [ "$(cat "$T/$CASE/m")" = "$(printf '%s\n' 1 TWO 3 4 five 6)" ] || fail "the worktree does not hold the merged change: $(cat "$T/$CASE/m")"
}

# Land it at the limit must review the merge once, without treating the kept GO as a finding to file.
t_ownerlandmerge() {
  resumesetup 9
  loop control rules reviewsmin=1 reviewsmax=1 >/dev/null || fail "could not set the review limit"
  printf '%s\n' 1 2 3 4 5 6 > "$R/m.txt"
  git -C "$R" add m.txt && git -C "$R" commit -qm m || fail "could not make the base"
  portkept 9 c1-9 'review 2: the change needs another review after 1 reviews' "printf '%s\n' 1 2 3 4 five 6 > m.txt" "$GO" "$(kline c1-9 9 review GO)"
  printf '%s\n' 1 TWO 3 4 5 6 > "$R/m.txt"
  git -C "$R" commit -qam near && git -C "$R" push -q origin main || fail "main could not be moved"
  echo "$GO" > "$STUB/review.1"
  # loop: the pick must carry the spent review into the merge and land after its one new review.
  loop retry 9 --land && loop run >/dev/null || fail "could not resume #9: $(steps 9)"
  [ "$(git -C "$R" show main:m.txt)" = "$(printf '%s\n' 1 TWO 3 4 five 6)" ] &&
    jq -se 'map(select(.issue == 9)) | any(.step == "landed") and all(.step != "build") and (map(select(.step == "review")) | length == 1)' "$ST/cards.jsonl" >/dev/null ||
    fail "the merged change did not land after one review: $(steps 9)"
}

# #9's card finished its review loop with a GO and was blocked only by a landing conflict. Main then changes line 2,
# near the patch's line 5, so the patch no longer applies plainly but merges three ways. Bug it catches: the retried
# card started a port session only to run that merge, or landed the merged change with no review of it; it must start
# no session, run one review of the merged change, and land only after it.
t_keptmergefin() {
  local steps
  resumesetup 9
  printf '%s\n' 1 2 3 4 5 6 > "$R/m.txt"
  git -C "$R" add m.txt && git -C "$R" commit -qm m && git -C "$R" push -q origin main || fail "main's m.txt could not be made"
  # The patch changes a test file too, a.test.sh, so pretest() (lib/cardland.sh) has a test of the card's own to run
  # before the review (owntests(), lib/cardlist.sh): a change of m.txt alone runs none there, guard or no guard.
  portkept 9 c1-9 'rebase onto main conflicts: CONFLICT (content): Merge conflict in m.txt' "printf '%s\n' 1 2 3 4 five 6 > m.txt; echo '# m.txt too' >> a.test.sh" "$GO"
  printf '%s\n' 1 TWO 3 4 5 6 > "$R/m.txt"
  git -C "$R" commit -qam near && git -C "$R" push -q origin main || fail "main could not be moved"
  git -C "$R" apply --check "$K/c1-9.patch" 2>/dev/null && fail "the kept patch still applies plainly to main: the case tests nothing"
  echo 'touch "$STUB/built.9"' > "$STUB/build"; echo "$GO" > "$STUB/review.1"
  echo 'git diff --cached > "$STUB/reviewed.9"' > "$STUB/review-cmd"
  # A run of a.test.sh before the review leaves tested-unreviewed (bug: tests ran first). $STUB/pretests makes a
  # pretest() run call test-cmd, which the fixture's file-cmd otherwise skips (lib.sh fixture()).
  linkset '{"a.txt": ["a.test.sh"], "m.txt": ["a.test.sh"]}'
  echo '[ -e "$STUB/reviewed.9" ] || touch "$STUB/tested-unreviewed"' >> "$STUB/test-cmd"; touch "$STUB/pretests"
  # stub: the review keeps its prompt, to read what the merge's one review is told
  sed -i 's|^cat > /dev/null; echo x|cat > "$STUB/asked"; echo x|' "$STUB/codex"
  # loop: the order of the retried card's steps (its one review before its tests and its landing) needs card() whole
  loop retry 9 >/dev/null && loop run >/dev/null || fail "run of the retried #9 exited non-zero: $(steps 9)"
  [ "$(st 'select(.issue == 9 and .step == "worktree" and .card != "c1-9") | .reason')" = "merged the kept patch of card c1-9 onto main: no session, one review of the merged change" ] \
    || fail "the retried card's note does not say the kept patch was merged with no session: $(steps 9)"
  [ ! -e "$STUB/built.9" ] || fail "the retried card started a session to bring a cleanly merged kept patch onto main: $(steps 9)"
  steps=$(st 'select(.issue == 9 and .card != "c1-9") | .step' | tr '\n' ,)
  [[ $steps == *,review,*,test,*landed,* ]] && [ "$(grep -o ',review,' <<<"$steps" | wc -l)" = 1 ] \
    || fail "the retried card did not run one review of the merged change, then its tests, before it landed: $steps"
  [ -s "$STUB/tests" ] && [ ! -e "$STUB/tested-unreviewed" ] || fail "the retried card's tests did not run, or ran before its review: $steps"
  # bug: the merge's review was told a session had ported the patch after a landing conflict (PORTREVIEW)
  grep -q '^# This review is of a three-way merge alone' "$STUB/asked" && ! grep -q 'A session has since brought' "$STUB/asked" \
    || fail "the merge's one review was not told that git merged the kept patch with no session: $(grep -n '^# This review' "$STUB/asked" 2>&1)"
  grep -qx '+five' "$STUB/reviewed.9" && grep -qx ' TWO' "$STUB/reviewed.9" \
    || fail "the review did not read the merged change: $(cat "$STUB/reviewed.9" 2>&1)"
}

# Self-heals entry ha5b3f0e80cf0. Bug it catches: c7 began as a merge (mode merge, its one review told MERGEREVIEW:
# git merged the kept patch, no session changed it); its landing then conflicted after its rebuild, and landconflict()
# ran a port session, but the port's one review was still told MERGEREVIEW, not PORTREVIEW. The port's session and the
# checks after it are stubbed; landconflict() is the real one.
t_keptmergeport() {
  ckpt after_build
  git -C "$FXWT" diff --cached --binary > "$FXWT.patch" && [ -s "$FXWT.patch" ] || fail "c7's reviewed patch could not be written"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'c=c7 n=7 wt=$FXWT br="" sprompt="Build it." issue="{}" mode=merge rebased=1 last="" ported="" was="" res=GO ended="{}" fin=GO finend="{}"
    t="rebase onto main conflicts: CONFLICT (content): Merge conflict in a.txt" caught="" pass=1 rounds=0 tfix="" pretfix="" kp="" left="" dec="" fileup=""
    why="" old="" parsecheck="" docpass="" prv=$MERGEREVIEW
    locked() { :; }; caphold() { :; }; began() { :; }; redbrief() { :; }; session() { echo "{}"; }; checked() { :; }; block() { echo "block: $4"; }
    go=end; landconflict; echo "go=$go"; head -n 1 <<<"$prv"'
  grep -qx 'go=next' "$T/$CASE/run.out" || fail "landconflict() did not run the port of c7's conflict: $(cat "$T/$CASE/run.out")"
  grep -qx '# This review is of a port alone' "$T/$CASE/run.out" \
    || fail "the port's one review of a card that began as a merge was not told PORTREVIEW: $(cat "$T/$CASE/run.out")"
}

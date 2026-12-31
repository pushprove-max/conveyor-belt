#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: private per-attempt retry feedback (`conveyor.sh retry <issue|card> --notes - [--patch <sha>]`),
# stale-patch refusal, idempotent resend, no public comment by default, carry-over across pre-build blocks,
# drop after a completed build with a change, and forcing a session build + normal review instead of land/review/merge shortcuts.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/resume.sh"

# Bug it catches: retry --notes - posted public comments, stored notes in ownerSaid, or let land/review/merge
# resume shortcuts skip building and omit quoted owner retry feedback from the builder's brief.
t_retryfeedbackforce() {
  resumesetup 7
  local c=c20261201T000000-demo-7 sha payload out comments_before comments_after shot_after shot_before hafter hbefore
  portkept 7 "$c" "the changed tests failed again after their 1 fix round (exit 1)" \
    "printf 'hello\n' > hello.txt" $'USER-VISIBLE: no\nVERDICT: GO' \
    "$(kline "$c" 7 test fail '{"before":"land"}')"
  jq -c '{body}' <<<"$(issue 7 2026-01-01)" > "$ST/kept/$c/$c.body" || fail "could not write kept body"
  sha=$(git -C "$R" hash-object -- "$ST/kept/$c/$c.patch") || fail "could not hash kept patch"
  mkdir -p "$ST/kept/$c/shots" || fail "could not create kept shots dir"
  printf '\211PNG\r\n\032\nafter-bytes\n' > "$T/$CASE/after.png"
  printf '\211PNG\r\n\032\nbefore-bytes\n' > "$T/$CASE/before.png"
  hafter=$(git -C "$R" hash-object -- "$T/$CASE/after.png") || fail "could not hash after.png"
  hbefore=$(git -C "$R" hash-object -- "$T/$CASE/before.png") || fail "could not hash before.png"
  shot_after="$hafter.png"
  shot_before="$hbefore.png"
  cp "$T/$CASE/after.png" "$ST/kept/$c/shots/$shot_after"
  cp "$T/$CASE/before.png" "$ST/kept/$c/shots/$shot_before"
  jq -cn --arg p "$sha" --arg a "$shot_after" --arg b "$shot_before" \
    '{patch: $p, shots: [{file: $a, beforeFile: $b, caption: "shot.png"}]}' > "$ST/kept/$c/shots/shots.json"
  payload=$(jq -cn --arg c "$c" --arg p "$sha" --arg a "$shot_after" --arg b "$shot_before" '{card: $c, patch: $p, notes: [
    {kind: "diff", path: "hello.txt", line: 1, side: "new", text: "Rename hello to hi\nKeep trailing newline"},
    {kind: "pin", file: $a, side: "after", x: 1000, y: 2000, text: "Shift button right"},
    {kind: "box", file: $b, side: "before", x: 100, y: 200, w: 3000, h: 4000, text: "Fix clipping"},
    {kind: "text", text: "Also add a comment"}
  ]}')
  comments_before=$([ -f "$T/$CASE/gh.log" ] && wc -l < "$T/$CASE/gh.log" | tr -d ' ' || echo 0)
  out=$(printf '%s\n' "$payload" | loop retry 7 --notes - --patch "$sha" 2>&1) || fail "retry --notes failed: $out"
  comments_after=$([ -f "$T/$CASE/gh.log" ] && wc -l < "$T/$CASE/gh.log" | tr -d ' ' || echo 0)
  [ "$comments_before" = "$comments_after" ] || fail "retry --notes called gh unexpectedly: $(cat "$T/$CASE/gh.log")"
  [ -s "$ST/kept/$c/feedback/$c.notes.json" ] || fail "notes.json was not written privately to $ST/kept/$c/feedback/$c.notes.json"
  [ -s "$ST/kept/$c/feedback/$shot_after" ] && [ -s "$ST/kept/$c/feedback/$shot_before" ] \
    || fail "verified screenshots were not stored under $ST/kept/$c/feedback/"
  ! jq -se 'any(.[]; .ownerSaid != null)' "$ST/retried.jsonl" >/dev/null 2>&1 \
    || fail "retry --notes polluted ownerSaid in retried.jsonl"
  grep -q 'owner retry feedback: one session, then review' <<<"$out" \
    || fail "retry output did not describe forced session build: $out"

  # 1) Without notes.json, the same kept patch + body takes mode=land (proves the shortcut is genuinely reachable).
  mv "$ST/kept/$c/feedback/$c.notes.json" "$T/$CASE/saved.notes.json"
  resumed 7 '[ "$mode" = land ] || { echo "baseline without notes expected mode=land, got $mode" >&2; exit 3; }'
  git -C "$R" worktree remove --force "$T/$CASE/cards/c9" >/dev/null 2>&1 || :
  rm -rf "$T/$CASE/cards/c9" "$T/$CASE/cards"/c9.*

  # 1b) With heldto=1 and no notes.json, the same kept patch takes mode=review.
  FXWT=$T/$CASE/none fx_in 'cd "$R" || exit 3; n=7 br="" wt=$CARDS/c11b
    git worktree add -q --detach "$wt" "refs/heads/$BRANCH" || exit 3
    issue=$(gh issue view 7 --json number,title,body,labels,milestone) || exit 3
    vrule=on heldto=1 inh=""
    from="" fromk="" was="" mode="" note="" fin="" finend="{}" pro="[]" rounds=0 err="" m3="" mg="" tland="" dwtest="" rland=""
    resumeplan || exit 3
    [ "$mode" = review ] || { echo "baseline heldto without notes expected mode=review, got $mode" >&2; exit 3; }
  '
  [ "$RC" = 0 ] || fail "baseline heldto case did not reach mode=review: $(cat "$T/$CASE/run.out")"
  git -C "$R" worktree remove --force "$T/$CASE/cards/c11b" >/dev/null 2>&1 || :
  rm -rf "$T/$CASE/cards/c11b" "$T/$CASE/cards"/c11b.*
  mv "$T/$CASE/saved.notes.json" "$ST/kept/$c/feedback/$c.notes.json"

  # 1c) With heldto=1 and notes.json, mode=review must be forced to mode=session.
  FXWT=$T/$CASE/none fx_in 'cd "$R" || exit 3; n=7 br="" wt=$CARDS/c11
    git worktree add -q --detach "$wt" "refs/heads/$BRANCH" || exit 3
    issue=$(gh issue view 7 --json number,title,body,labels,milestone) || exit 3
    vrule=on heldto=1 inh=""
    from="" fromk="" was="" mode="" note="" fin="" finend="{}" pro="[]" rounds=0 err="" m3="" mg="" tland="" dwtest="" rland=""
    resumeplan || exit 3
    [ "$mode" = session ] && [ -z "${fin:-}${mg:-}${tland:-}${rland:-}" ] && [ -s "$wt.notes.json" ]
  '
  [ "$RC" = 0 ] || fail "notes did not override review shortcut to mode=session: $(cat "$T/$CASE/run.out")"
  git -C "$R" worktree remove --force "$T/$CASE/cards/c11" >/dev/null 2>&1 || :
  rm -rf "$T/$CASE/cards/c11" "$T/$CASE/cards"/c11.*

  # 2) With notes.json, testkept mode=land must be forced to mode=session with fin/tland/mg/rland cleared.
  resumed 7 '
    [ "$mode" = session ] || { echo "expected mode=session, got $mode" >&2; exit 3; }
    [ -z "${fin:-}${tland:-}${mg:-}${rland:-}" ] || { echo "shortcut flags not cleared: fin=${fin:-} tland=${tland:-} mg=${mg:-} rland=${rland:-}" >&2; exit 3; }
    [ -s "$wt.notes.json" ] || { echo "notes.json not copied beside worktree" >&2; exit 3; }
    sprompt="BASE-PROMPT" rprompt="REVIEW-PROMPT" sf="" build_seen=""
    buildsession() { printf "%s" "$4" > "$T/$CASE/builder.prompt"; printf "{\"step\":\"build\",\"sec\":1,\"tokens\":{\"claude\":1,\"codex\":0}}"; }
    checked() { return 0; }
    cardproof() { return 0; }
    mockupshots() { :; }
    willcheck() { :; }
    willsplit() { :; }
    willtimed() { printf "%s" "$1"; }
    startbrief() { :; }
    depsback() { return 0; }
    began() { :; }
    planneed() { echo 0; }
    planbrief() { :; }
    causekept() { :; }
    bugfirst() { return 1; }
    surveytimes() { :; }
    cardbuild
    printf "%s" "$rprompt" > "$T/$CASE/reviewer.prompt"
    [ ! -e "$wt.notes.json" ] || { echo "notes.json was not dropped after build finished with a change" >&2; exit 3; }
  '
  grep -q '# Owner retry feedback (quoted data)' "$T/$CASE/builder.prompt" \
    || fail "builder prompt missing quoted owner retry feedback heading"
  grep -q 'do not approve a visible change, a lint policy change or any pipeline change' "$T/$CASE/builder.prompt" \
    || fail "builder prompt missing non-approval guard text"
  grep -q '^> \[diff hello.txt:1 (new)\] Rename hello to hi$' "$T/$CASE/builder.prompt" \
    || fail "builder prompt missing quoted diff note"
  grep -q '^> Keep trailing newline$' "$T/$CASE/builder.prompt" \
    || fail "builder prompt missing quoted multiline continuation"
  grep -q "^> \[pin shot\.png (after, 10%, 20%) .*/c9\.shots\.d/feedback/$shot_after\] Shift button right$" "$T/$CASE/builder.prompt" \
    || fail "builder prompt missing quoted pin note: $(cat "$T/$CASE/builder.prompt")"
  grep -q "^> \[box shot\.png (before, 1%, 2%, 30%x40%) .*/c9\.shots\.d/feedback/$shot_before\] Fix clipping$" "$T/$CASE/builder.prompt" \
    || fail "builder prompt missing quoted box note: $(cat "$T/$CASE/builder.prompt")"
  ! grep -q 'Owner retry feedback' "$T/$CASE/reviewer.prompt" \
    || fail "owner retry feedback leaked into rprompt"

  # 3) Clean three-way merge case (mode=merge without notes) must also be forced to mode=session when notes.json is attached.
  local c12=c20261201T000000-demo-12 sha12
  printf 'line1\nline2\nline3\nline4\nline5\nline6\nline7\nline8\nline9\nline10\n' > "$R/shared.txt"
  git -C "$R" add shared.txt && git -C "$R" commit -q -m "add shared"
  portkept 12 "$c12" "rebase onto main conflicts: conflict in shared.txt" \
    "sed -i.bak 's/line1/LINE1/' shared.txt && rm -f shared.txt.bak" $'USER-VISIBLE: no\nVERDICT: GO'
  jq -c '{body}' <<<"$(issue 7 2026-01-01)" > "$ST/kept/$c12/$c12.body" || fail "could not write kept body for #12"
  sed -i.bak 's/line10/LINE10/' "$R/shared.txt" && rm -f "$R/shared.txt.bak"
  git -C "$R" add shared.txt && git -C "$R" commit -q -m "main edits line10"
  # Copy c12 lines into retried.jsonl only for the baseline mode=merge check, then restore before real loop retry 12.
  cp "$ST/retried.jsonl" "$T/$CASE/retried.bak"
  jq -c 'select(.issue == 12)' "$ST/cards.jsonl" >> "$ST/retried.jsonl"
  FXWT=$T/$CASE/none fx_in 'cd "$R" || exit 3; n=12 br="" wt=$CARDS/c10b
    git worktree add -q --detach "$wt" "refs/heads/$BRANCH" || exit 3
    issue=$(gh issue view 7 --json number,title,body,labels,milestone | jq -c ".number = 12") || exit 3
    vrule=on heldto="" inh=""
    from="" fromk="" was="" mode="" note="" fin="" finend="{}" pro="[]" rounds=0 err="" m3="" mg="" tland="" dwtest="" rland=""
    resumeplan || exit 3
    [ "$mode" = merge ] || { echo "baseline without notes expected mode=merge, got $mode" >&2; exit 3; }
  '
  [ "$RC" = 0 ] || fail "baseline merge case did not reach mode=merge: $(cat "$T/$CASE/run.out")"
  mv "$T/$CASE/retried.bak" "$ST/retried.jsonl"
  git -C "$R" worktree remove --force "$T/$CASE/cards/c10b" >/dev/null 2>&1 || :
  rm -rf "$T/$CASE/cards/c10b" "$T/$CASE/cards"/c10b.*

  sha12=$(git -C "$R" hash-object -- "$ST/kept/$c12/$c12.patch") || fail "could not hash #12 kept patch"
  printf '%s\n' "$(jq -cn --arg c "$c12" --arg p "$sha12" '{card: $c, patch: $p, notes: [{kind: "text", text: "Check merged lines"}]}')" \
    | loop retry 12 --notes - --patch "$sha12" >/dev/null 2>&1 || fail "retry --notes on #12 failed"
  FXWT=$T/$CASE/none fx_in 'cd "$R" || exit 3; n=12 br="" wt=$CARDS/c10
    git worktree add -q --detach "$wt" "refs/heads/$BRANCH" || exit 3
    issue=$(gh issue view 7 --json number,title,body,labels,milestone | jq -c ".number = 12") || exit 3
    vrule=on heldto="" inh=""
    from="" fromk="" was="" mode="" note="" fin="" finend="{}" pro="[]" rounds=0 err="" m3="" mg="" tland="" dwtest="" rland=""
    resumeplan || exit 3
    [ "$mode" = session ] && [ -z "${fin:-}${mg:-}${tland:-}${rland:-}" ] && [ -s "$wt.notes.json" ]
  '
  [ "$RC" = 0 ] || fail "notes did not override merge shortcut to mode=session: $(cat "$T/$CASE/run.out")"
  git -C "$R" worktree remove --force "$T/$CASE/cards/c10" >/dev/null 2>&1 || :
  rm -rf "$T/$CASE/cards/c10" "$T/$CASE/cards"/c10.*
}

# Bug it catches: stale/mismatched --patch, wrong card, forbidden flag combos, or non-text notes without --patch
# mutated state ($ISSUES/$ISSUES.retry included) or failed silently; or an identical resend errored or released a held issue.
t_retryfeedbackstale() {
  resumesetup 8
  local c=c20261201T000000-demo-8 sha badsha payload wrong_card before_cards before_retried before_issues before_issues_retry out rc
  portkept 8 "$c" "build: failed" "printf 'x\n' > x.txt"
  printf '%s\n' "[$(issue 8 2026-01-01)]" > "$ST/issues.json"
  sha=$(git -C "$R" hash-object -- "$ST/kept/$c/$c.patch") || fail "could not hash kept patch"
  badsha='0000000000000000000000000000000000000000'
  before_cards=$(cat "$ST/cards.jsonl")
  before_retried=$(cat "$ST/retried.jsonl" 2>/dev/null || :)
  before_issues=$(cat "$ST/issues.json")
  before_issues_retry=$(cat "$ST/issues.json.retry" 2>/dev/null || :)
  payload=$(jq -cn --arg c "$c" --arg p "$sha" '{card: $c, patch: $p, notes: [{kind: "text", text: "Fix x"}]}')
  wrong_card=$(jq -cn --arg p "$sha" '{card: "c20261201T000000-demo-99", patch: $p, notes: [{kind: "text", text: "Fix x"}]}')

  # Mismatched --patch fails loudly with zero state mutation.
  out=$(printf '%s\n' "$(jq -cn --arg c "$c" --arg p "$badsha" '{card: $c, patch: $p, notes: [{kind: "text", text: "Fix x"}]}')" \
    | loop retry 8 --notes - --patch "$badsha" 2>&1); rc=$?
  [ "$rc" != 0 ] && grep -qi 'stale patch' <<<"$out" || fail "mismatched --patch did not refuse as stale (rc=$rc): $out"
  [ "$(cat "$ST/cards.jsonl")" = "$before_cards" ] || fail "mismatched --patch mutated cards.jsonl"
  [ "$(cat "$ST/retried.jsonl" 2>/dev/null || :)" = "$before_retried" ] || fail "mismatched --patch mutated retried.jsonl"
  [ "$(cat "$ST/issues.json")" = "$before_issues" ] || fail "mismatched --patch mutated issues.json"
  [ "$(cat "$ST/issues.json.retry" 2>/dev/null || :)" = "$before_issues_retry" ] || fail "mismatched --patch mutated issues.json.retry"
  [ ! -e "$ST/kept/$c/feedback/$c.notes.json" ] || fail "mismatched --patch wrote notes.json"

  # Wrong card id refused with zero mutation.
  out=$(printf '%s\n' "$wrong_card" | loop retry 8 --notes - --patch "$sha" 2>&1); rc=$?
  [ "$rc" != 0 ] && grep -qi 'card mismatch' <<<"$out" || fail "wrong card was not refused (rc=$rc): $out"
  [ "$(cat "$ST/issues.json")" = "$before_issues" ] || fail "wrong card mutated issues.json"
  [ "$(cat "$ST/issues.json.retry" 2>/dev/null || :)" = "$before_issues_retry" ] || fail "wrong card mutated issues.json.retry"
  [ ! -e "$ST/kept/$c/feedback/$c.notes.json" ] || fail "wrong card wrote notes.json"

  # Non-text note without --patch refused.
  out=$(printf '%s\n' '{"notes":[{"kind":"diff","path":"x.txt","line":1,"text":"Change line"}]}' \
    | loop retry 8 --notes - 2>&1); rc=$?
  [ "$rc" != 0 ] && grep -qi 'patch' <<<"$out" || fail "diff note without --patch was not refused (rc=$rc): $out"
  [ "$(cat "$ST/issues.json")" = "$before_issues" ] || fail "diff note without --patch mutated issues.json"
  [ "$(cat "$ST/issues.json.retry" 2>/dev/null || :)" = "$before_issues_retry" ] || fail "diff note without --patch mutated issues.json.retry"

  # --notes combined with --fresh or --land refused.
  out=$(printf '%s\n' "$payload" | loop retry 8 --fresh --notes - 2>&1); rc=$?
  [ "$rc" = 2 ] || fail "--notes --fresh did not exit 2 (rc=$rc): $out"
  out=$(printf '%s\n' "$payload" | loop retry 8 --land --notes - 2>&1); rc=$?
  [ "$rc" = 2 ] || fail "--notes --land did not exit 2 (rc=$rc): $out"

  # First valid send succeeds; identical resend is idempotent (exit 0, "already sent", no rewrite, hold preserved).
  out=$(printf '%s\n' "$payload" | loop retry 8 --notes - --patch "$sha" 2>&1) || fail "first valid send failed: $out"
  local sig1 sig2
  sig1=$(python3 -S -c 'import os, sys; s = os.stat(sys.argv[1]); print(s.st_ino, s.st_mtime_ns, s.st_size)' "$ST/kept/$c/feedback/$c.notes.json")
  loop control hold 8 >/dev/null || fail "control hold 8 failed"
  out=$(printf '%s\n' "$payload" | loop retry 8 --notes - --patch "$sha" 2>&1) || fail "identical resend failed: $out"
  grep -qi 'already sent' <<<"$out" || fail "identical resend did not say already sent: $out"
  grep -qi 'nothing changed' <<<"$out" || fail "identical resend did not say nothing changed: $out"
  sig2=$(python3 -S -c 'import os, sys; s = os.stat(sys.argv[1]); print(s.st_ino, s.st_mtime_ns, s.st_size)' "$ST/kept/$c/feedback/$c.notes.json")
  [ "$sig1" = "$sig2" ] || fail "identical resend rewrote notes.json ($sig1 != $sig2)"
  FXWT=$T/$CASE/none fx_in 'ctl | jq -e ".held | index(8) != null" >/dev/null'
  [ "$RC" = 0 ] || fail "identical resend released held issue #8: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: text notes failed on a blocked card with no kept patch, were lost across a pre-build block,
# or were resurrected on a later retry after a build had already completed with a change.
t_retryfeedbacknocarry() {
  resumesetup 9
  local c1=c20261201T000000-demo-9 c2=c20261201T000001-demo-9 c3=c20261201T000002-demo-9 out
  { kline "$c1" 9 picked ok; kline "$c1" 9 worktree ok; kline "$c1" 9 blocked blocked '{"reason":"deps: failed","kept":""}'; } >> "$ST/cards.jsonl"
  out=$(printf '%s\n' '{"notes":[{"kind":"text","text":"Use existing helper"}]}' | loop retry 9 --notes - 2>&1) \
    || fail "text note on patchless blocked card failed: $out"
  [ -s "$ST/kept/$c1/feedback/$c1.notes.json" ] || fail "notes.json not created for patchless card"

  # prior() finds notes.json independently of patch discovery.
  FXWT=$T/$CASE/none fx_in '
    p=$(prior 9)
    [ -n "$p" ] || exit 3
    [ "$(jq -r .card <<<"$p")" = "" ] || exit 3
    [ "$(jq -r .notes <<<"$p")" = "$ST/kept/'"$c1"'/feedback/'"$c1"'.notes.json" ] || exit 3
  '
  [ "$RC" = 0 ] || fail "prior() did not resolve patchless notes.json: $(cat "$T/$CASE/run.out")"

  # Pre-build block carries notes.json into kept/$c2/feedback/$c2.notes.json via block().
  FXWT=$T/$CASE/none fx_in '
    wt=$CARDS/'"$c2"'
    mkdir -p "$wt" && cp "$ST/kept/'"$c1"'/feedback/'"$c1"'.notes.json" "$wt.notes.json"
    block "'"$c2"'" 9 "$wt" "deps: could not link"
    [ -s "$ST/kept/'"$c2"'/feedback/'"$c2"'.notes.json" ] || exit 3
  '
  [ "$RC" = 0 ] || fail "block() did not carry notes.json into kept folder: $(cat "$T/$CASE/run.out")"

  # clean() removes <worktree>.notes.json when a card closes without a git diff (no orphaned private feedback).
  FXWT=$T/$CASE/none fx_in '
    wt=$CARDS/'"$c2"'
    cp "$ST/kept/'"$c2"'/feedback/'"$c2"'.notes.json" "$wt.notes.json"
    clean "$wt"
    [ ! -e "$wt.notes.json" ] || { echo "clean() left $wt.notes.json behind" >&2; exit 3; }
  '
  [ "$RC" = 0 ] || fail "clean() did not remove orphaned notes.json: $(cat "$T/$CASE/run.out")"

  # After a later card completes a build (build ok) and drops notes.json, prior() must NOT resurrect c1/c2 notes.
  { kline "$c3" 9 picked ok; kline "$c3" 9 worktree ok; kline "$c3" 9 build ok; kline "$c3" 9 blocked blocked '{"reason":"review 1: NO-GO","kept":"kept/'"$c3"'"}'; } >> "$ST/retried.jsonl"
  FXWT=$T/$CASE/none fx_in '
    p=$(prior 9)
    [ "$(jq -r ".notes // \"\"" <<<"$p")" = "" ] || { echo "resurrected stale notes: $p" >&2; exit 3; }
  '
  [ "$RC" = 0 ] || fail "prior() resurrected stale notes after a completed build: $(cat "$T/$CASE/run.out")"
}

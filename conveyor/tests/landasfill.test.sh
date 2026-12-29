#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: with Land as pr, the pushed lines a push owes once a pull request is merged on GitHub after that push
# failed at the pull request (lib/push.sh pushfill, pushfirst; lib/fulltest.sh pushnow): issue 3153, with origin's main
# not fetched here and the landing pull request record naming an older pull request.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/landas.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/fulltestcases.sh"

# Only the real push-now command exposes a missing closetrailer in its load list.
# Pausing pushlast() before it clears pushing catches a PR lock that releases release.landing or pushed.lock early.
t_pushnowpr() {
  local body why real_mv
  setup "[$(issue 1 2026-01-01),$(issue 2 2026-01-02)]"
  la_prstub
  tune '.push.landAs = "pr"'
  la_land 1
  real_mv=$(command -v mv) || fail "mv not found"
  ev_open pushlast && ev_open pushgo || fail "the barriers could not be made"
  printf '#!/usr/bin/env bash\n%q "$@" || exit\nif [ -e %q ] && [ "${*: -1}" = %q ] && [ -e %q ]; then\n  rm -f %q\n  echo pushlast > %q\n  exec {g}<> %q\n  read -r -t %q -u "$g" _\n  exec {g}<&-\nfi\n' \
    "$real_mv" "$STUB/pushlast-hold" "$ST/pushlast" "$ST/pushing" "$STUB/pushlast-hold" \
    "$T/$CASE/ev/pushlast" "$T/$CASE/ev/pushgo" "${WAIT_CEILING:-120}" > "$STUB/mv" \
    && chmod +x "$STUB/mv" && : > "$STUB/pushlast-hold" || fail "could not install mv barrier"
  ZYG_LOOP='' loop push-now || fail "push-now did not start"
  ev_wait pushlast || fail "pushlast did not pause before clearing pushing"
  local held=''
  [ -e "$ST/pushing" ] || held+="pushing was cleared before pushlast paused; "
  ! flock -n -x "$ST/release.landing" true || held+="release.landing was unlocked before pushlast cleared pushing; "
  ! flock -n -x "$ST/pushed.lock" true || held+="pushed.lock was unlocked before pushlast cleared pushing; "
  ev_signal pushgo || fail "could not release pushlast barrier"
  ftpushdone
  rm -f "$STUB/mv"
  [ -z "$held" ] || fail "${held%; }"
  jq -e '.ok and .by == "now"' "$ST/pushlast" >/dev/null &&
    [ "$(st 'select(.card == "c1" and .step == "pushed" and .result == "ok") | .pr')" = 7 ] ||
    fail "push-now did not record the push to PR 7: $(tail -1 "$ST/cards.jsonl")"
  body=$(jq -r .body "$STUB/pr.7")
  grep -Fxq 'Closes #1' <<<"$body" || fail "push-now lost the closing line: $body"

  # A mismatched key must stop the update and keep the formatter's diagnostic.
  la_land 2
  la_rec record c2 2 picked ok '{"key":"#3"}' || fail "could not record the bad key"
  ZYG_LOOP='' loop push-now || fail "second push-now did not start"
  ftpushdone
  why=$(st 'select(.step == "push" and .result == "fail") | .reason')
  [[ $why == *'c2: conveyor: closetrailer: invalid issue reference (2 / #3)'* ]] || fail "lost the trailer error: $why"
  [ "$(jq -r .body "$STUB/pr.7")" = "$body" ] || fail "the bad key changed the pull request"
}

# Card 1 lands and is pushed into pull request 7, which is closed unmerged on GitHub, and 8 is opened there from
# conveyor/landing; cards 2 and 3 land, and their push fails once main is on conveyor/landing (the update of 8 fails:
# no pushed line, and the landing pull request record still names 7); then 8 is merged on GitHub. Origin's main is not
# fetched here after that merge.
lf_state() {
  setup "[$(issue 1 2026-01-01),$(issue 2 2026-01-01),$(issue 3 2026-01-01)]"; la_prstub; tune '.push.landAs = "pr"'
  la_land 1; la_eng push c1 1 > /dev/null 2>&1 || fail "card 1's push failed: $(tail -n 1 "$ST/cards.jsonl")"
  la_prset 7 CLOSED
  "$STUB/gh" pr create --base main --head conveyor/landing --title T --body B > /dev/null && [ -e "$STUB/pr.8" ] || fail "pull request 8 was not opened on the stub's GitHub"
  la_land 2; la_land 3
  # shellcheck disable=SC2016 # run in the loop's shell: the update of the pull request fails after git push worked
  ! la_eng eval 'landpr() { echo "pull request #8 could not be updated: HTTP 502"; return 1; }; push c3 3' > /dev/null 2>&1 \
    && [ "$(git -C "$T/$CASE/origin" rev-parse refs/heads/conveyor/landing)" = "$(git -C "$R" rev-parse HEAD)" ] \
    || fail "the push of cards 2 and 3 did not fail after main reached conveyor/landing: $(tail -n 1 "$ST/cards.jsonl")"
  [ "$(jq -r .number "$ST/landingpr.json" 2>/dev/null)" != 8 ] || fail "the landing pull request record names 8 already: the case would not show which pull request the lines name"
  "$STUB/gh" pr merge 8 --merge > /dev/null || fail "pull request 8 could not be merged on the stub's GitHub"
  ! git -C "$R" merge-base --is-ancestor "$(git -C "$R" rev-parse HEAD)" refs/remotes/origin/main || fail "origin's main as fetched here holds main already: the case would not show a stale fetch"
}
# Bug it catches: with origin's main as last fetched (before the merge on GitHub), the push turn found a push owed and
# pushed again in place of writing the lines (no pull request is open, so the push failed); and the lines named the
# pull request the landing record named (7), not 8, which merged the cards.
t_prfillturn() {
  local out
  lf_state
  # shellcheck disable=SC2016 # run in the loop's shell, as run() keeps its push turn's variables
  out=$(la_eng eval 'nopack="" new="" pusher="" tried="" triedat=0 PUSH_RETRY=600
    for i in 1 2; do pushturn; [ -z "$pusher" ] || { wait "$pusher"; pusher=""; }; done' 2>&1) || fail "the push turns failed: $out"
  [ "$(la_pushedof)" = 'c1:1:7 c2:1:8 c3:1:8' ] || fail "after two push turns, cards 2 and 3 do not have one pushed line each naming pull request 8: $(la_pushedof)"
  jq -se '[.[] | select(.step == "push" and .result == "fail")] | length == 1' "$ST/cards.jsonl" > /dev/null \
    || fail "a push turn pushed again and failed in place of writing the lines: $(jq -sc '[.[] | select(.step == "push") | .reason]' "$ST/cards.jsonl")"
}
# Bug it catches: Push now read origin's main as last fetched, found main's landings unpushed and started a push, in
# place of writing the 2 pushed lines.
t_prfillnow() {
  local out
  lf_state
  out=$(loop push-now 2>&1) && grep -q 'wrote 2 pushed lines' <<<"$out" || fail "push-now did not exit 0 saying it wrote 2 pushed lines: $out"
  [ "$(la_pushedof)" = 'c1:1:7 c2:1:8 c3:1:8' ] || fail "after push-now, cards 2 and 3 do not have one pushed line each naming pull request 8: $(la_pushedof)"
}
# Bug it catches: on a project whose first push put cards 1 and 2 on conveyor/landing and failed at the pull request,
# no push had worked, so no last push named a commit (pushed()); once the pull request was opened and merged on
# GitHub, the fill wrote no line and Push now refused. It writes a pushed line for each, naming that pull request.
t_prfillfirst() {
  local out
  setup "[$(issue 1 2026-01-01),$(issue 2 2026-01-01)]"; la_prstub; tune '.push.landAs = "pr"'
  la_land 1; la_land 2
  # shellcheck disable=SC2016 # run in the loop's shell: the pull request is not opened after git push worked
  ! la_eng eval 'landpr() { echo "pull request could not be opened: HTTP 502"; return 1; }; push c2 2' > /dev/null 2>&1 \
    || fail "the first push of cards 1 and 2 did not fail at the pull request: $(tail -n 1 "$ST/cards.jsonl")"
  "$STUB/gh" pr create --base main --head conveyor/landing --title T --body B > /dev/null && [ -e "$STUB/pr.7" ] \
    && "$STUB/gh" pr merge 7 --merge > /dev/null || fail "pull request 7 could not be opened and merged on the stub's GitHub"
  out=$(loop push-now 2>&1) && grep -q 'wrote 2 pushed lines' <<<"$out" || fail "push-now did not exit 0 saying it wrote 2 pushed lines: $out"
  [ "$(la_pushedof)" = 'c1:1:7 c2:1:7 c3:0:-' ] || fail "after push-now, cards 1 and 2 do not have one pushed line each naming pull request 7: $(la_pushedof)"
}
# Bug it catches: while GitHub's merged pull requests could not be read, the missing lines were not written and the
# error was dropped: Push now said nothing was unpushed, and the push of a newer card 4 opened pull request 9 and wrote
# the pushed lines of cards 2 and 3, which 8 merged, naming 9; later fills then skipped them.
t_prfilllookup() {
  local out
  lf_state
  touch "$STUB/merged-fail"
  ! out=$(loop push-now 2>&1) && grep -q 'merged pull requests from conveyor/landing could not be read' <<<"$out" \
    || fail "push-now did not refuse naming the failed lookup of merged pull requests: $out"
  la_land 4
  ! la_eng push c4 4 > /dev/null 2>&1 || fail "card 4's push worked while the merged pull requests could not be read"
  [ ! -e "$STUB/pr.9" ] && [ "$(la_pushedof)" = 'c1:1:7 c2:0:- c3:0:-' ] \
    || fail "card 4's push opened pull request 9 or wrote pushed lines while the lookup failed: $(la_pushedof); pull request 9: $([ -e "$STUB/pr.9" ] && echo opened || echo none)"
  # shellcheck disable=SC2016 # PUSHLAST is the engine's, read in its shell
  out=$(la_eng eval 'jq -r .why "$PUSHLAST"' 2>&1); grep -q 'merged pull requests from conveyor/landing could not be read' <<<"$out" \
    || fail "the last push does not say the merged pull requests could not be read: $out"
  rm "$STUB/merged-fail"
  la_eng push c4 4 > /dev/null 2>&1 || fail "card 4's push failed once the lookup worked: $(tail -n 1 "$ST/cards.jsonl")"
  [ "$(la_pushedof)" = 'c1:1:7 c2:1:8 c3:1:8' ] && jq -se '[.[] | select(.step == "pushed" and .card == "c4")] | length == 1 and .[0].pr == 9' "$ST/cards.jsonl" > /dev/null \
    || fail "after the lookup worked, cards 2 and 3 do not name 8 and card 4 does not name 9: $(la_pushedof) $(jq -sc '[.[] | select(.card == "c4" and .step == "pushed")]' "$ST/cards.jsonl")"
}
# Bug it catches: when the fetch of origin's main before a push failed, the push went on with origin's main as last
# fetched (behind 8): no pushed line was owed, so GitHub was not asked, and the push of card 4 opened pull request 9 and
# wrote the pushed lines of cards 2 and 3, which 8 merged, naming 9.
t_prfillfetch() {
  local out
  lf_state
  la_land 4
  # shellcheck disable=SC2016 # run in the loop's shell: the first fetch (pushfirst()'s) fails, later ones work
  ! la_eng eval 'eval "$(declare -f prfetch | sed "1s/prfetch/realfetch/")"; f=0
    prfetch() { [ $((f++)) != 0 ] || { echo "the fetch of origin/main failed: HTTP 502"; return 1; }; realfetch; }; push c4 4' > /dev/null 2>&1 \
    || fail "card 4's push worked while origin's main could not be fetched"
  [ ! -e "$STUB/pr.9" ] && [ "$(la_pushedof)" = 'c1:1:7 c2:0:- c3:0:-' ] \
    || fail "card 4's push opened pull request 9 or wrote pushed lines while the fetch failed: $(la_pushedof); pull request 9: $([ -e "$STUB/pr.9" ] && echo opened || echo none)"
  # shellcheck disable=SC2016 # PUSHLAST is the engine's, read in its shell
  out=$(la_eng eval 'jq -r .why "$PUSHLAST"' 2>&1); grep -q 'HTTP 502' <<<"$out" || fail "the last push does not say the fetch failed: $out"
  la_eng push c4 4 > /dev/null 2>&1 || fail "card 4's push failed once the fetch worked: $(tail -n 1 "$ST/cards.jsonl")"
  [ "$(la_pushedof)" = 'c1:1:7 c2:1:8 c3:1:8' ] && jq -se '[.[] | select(.step == "pushed" and .card == "c4")] | length == 1 and .[0].pr == 9' "$ST/cards.jsonl" > /dev/null \
    || fail "after the fetch worked, cards 2 and 3 do not name 8 and card 4 does not name 9: $(la_pushedof)"
}

# Bug it catches (self-heals hb4aa52a8b24b): when the serving loop's push failed at the pull request update (leaving
# tried == owed within PUSH_RETRY) and pull request 8 was then merged on GitHub with stale origin/main, the next
# pushturn() held the push behind pushRetry instead of fetching origin/main and writing the pushed lines.
t_prfillretry() {
  local out
  lf_state
  # shellcheck disable=SC2016 # run in the loop's shell with tried set as after the failed push turn
  out=$(la_eng eval 'nopack="" new="" pusher="" PUSH_RETRY=600
    readowed && [ -n "$owed" ] || exit 1
    tried=$owed triedat=$SECONDS
    pushturn && [ -z "$pusher" ] || exit 1
    jq -r .held "$PUSHWAIT"' 2>&1) || fail "pushturn failed: $out"
  [ "$out" = null ] && [ "$(la_pushedof)" = 'c1:1:7 c2:1:8 c3:1:8' ] \
    || fail "pushturn inside pushRetry did not fetch and fill pushed lines (held=$out): $(la_pushedof)"
  jq -se '[.[] | select(.step == "push" and .result == "fail")] | length == 1' "$ST/cards.jsonl" > /dev/null \
    || fail "pushturn started another failing push instead of filling the lines: $(jq -sc '[.[] | select(.step == "push")]' "$ST/cards.jsonl")"
}

# Bug it catches (self-heals hb4aa52a8b24b): with automatic pushes off (rules.push = false) and stale origin/main after
# pull request 8 merged on GitHub, pushturn() ran pushfillnow() without fetching origin/main, so cards 2 and 3 stayed
# without pushed lines.
t_prfillpushoff() {
  local out
  lf_state
  loop control rules push=off > /dev/null || fail "control rules push=off failed"
  # A gap behind the last push used to make every idle turn fetch again after the fill.
  # shellcheck disable=SC2016 # run in the loop's shell
  out=$(la_eng eval 'nopack="" new="" pusher="" tried="" triedat=0 PUSH_RETRY=600
    old=$(git rev-parse "$(pushed)^") && locked append "$(line old 0 landed ok "{\"sha\":\"$old\"}")" || exit 1
    pushturn; [ -z "$pusher" ] || { wait "$pusher"; pusher=""; }
    fillat=""
    prfetch() { echo fetch >> "$STUB/extra"; }
    pushturn' 2>&1) || fail "pushturn failed: $out"
  [ ! -e "$STUB/extra" ] || fail "the idle push worker fetched for a landing already behind the last push"
  [ "$(la_pushedof)" = 'c1:1:7 c2:1:8 c3:1:8' ] \
    || fail "pushturn with rules.push=off did not fetch origin/main and write pushed lines for cards 2 and 3: $(la_pushedof)"
}

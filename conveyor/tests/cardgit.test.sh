#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: a card's own git calls run under the pack's `tunables.stuck` (cardgit(), cardhung(), lib/cardgit.sh): one
# that hangs is stopped and blocks the card with a reason that names it, and that block keeps what retry needs. Also
# covers real-caller Optimize prompt delivery for full and lean builds (cardbuild(), speedbrief()), review (cardreview(),
# OPTREVIEW) and test-file judging (testaction judge, TAJUDGE).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Self-heals entry hfec3731dd03b. Bug it catches: a card blocked after a hung git (BLOCKLEAVE) left the landing's
# reviewed patch (<worktree>.patch, .base) beside its worktree alone, so `retry` found no kept patch in the blocked
# line's kept folder (prior(), lib/issues.sh) and `retry --fresh` left it out of its archive of the kept work. block()
# copies both to the kept folder, with no git call in the worktree, and the next card of #7 finds it there.
t_cardgitleavekept() {
  ckpt after_build
  git -C "$FXWT" diff --cached --binary > "$FXWT.patch" && git -C "$FXWT" rev-parse HEAD > "$FXWT.base" || fail "c7's landing patch could not be written"
  fx_in 'BLOCKLEAVE=1 block c7 7 "$FXWT" "rebase: git add -A did not end in 2s, so the engine stopped it"'
  [ "$RC" = 0 ] && [ "$(st 'select(.card == "c7" and .step == "blocked") | .kept')" = kept/c7 ] && cmp -s "$FXWT.patch" "$ST/kept/c7/c7.patch" \
    && cmp -s "$FXWT.base" "$ST/kept/c7/c7.base" && [ -d "$FXWT" ] && [ -s "$FXWT.patch" ] \
    || fail "block() with BLOCKLEAVE did not keep the landing's patch in kept/c7, or did not leave the worktree and its patch (exit $RC): $(cat "$T/$CASE/run.out") $(st 'select(.card == "c7")') $(ls "$ST/kept/c7" 2>&1)"
  loop retry 7 > "$T/$CASE/retry.out" 2>&1 || fail "retry 7 did not give the blocked card back: $(cat "$T/$CASE/retry.out")"
  fx_in 'prior 7 | jq -r "[.card, .kept] | @tsv"'
  [ "$(cat "$T/$CASE/run.out")" = "c7"$'\t'"$ST/kept/c7" ] || fail "the next card of #7 does not find c7's kept patch (prior 7): $(cat "$T/$CASE/run.out")"
}

# The other caller of that copy (keeplanding(), lib/push.sh): a landing's rebuild that left no change in the worktree
# blocks with no BLOCKLEAVE, and block() keeps the reviewed patch beside the worktree as the card's kept patch. Bug it
# catches: the shared copy no longer keeps that patch, and the card's only copy of its work is gone with the worktree.
t_cardgitrebuildkept() {
  ckpt after_build
  git -C "$FXWT" diff --cached --binary > "$FXWT.patch" && git -C "$FXWT" rev-parse HEAD > "$FXWT.base" \
    && cp "$FXWT.patch" "$FXWT.base" "$T/$CASE/" && git -C "$FXWT" reset -q --hard HEAD || fail "c7's landing patch could not be written, or its worktree emptied"
  fx_in 'block c7 7 "$FXWT" "rebase: the rebuild left no change"'
  [ "$RC" = 0 ] && [ "$(st 'select(.card == "c7" and .step == "blocked") | .kept')" = kept/c7 ] && cmp -s "$T/$CASE/c7.patch" "$ST/kept/c7/c7.patch" \
    && cmp -s "$T/$CASE/c7.base" "$ST/kept/c7/c7.base" \
    || fail "block() after a rebuild that left no change did not keep the reviewed patch in kept/c7 (exit $RC): $(cat "$T/$CASE/run.out") $(st 'select(.card == "c7")') $(ls "$ST/kept/c7" 2>&1)"
}

# Self-heals entry h95468f41db70. Bug it catches: after a rebuild that left no change, the sync of the copied patch
# failed, block() removed the copy, but keeplanding() had set kept and patch already: the issue comment told the owner
# `retry` builds from kept/c7/c7.patch, which is not there. The sync of the base fails here. Bug it also catches: that
# block, which holds the reviewed patch and does not call tidy(), left a lean card's rules copies beside it.
t_cardgitrebuildsyncfail() {
  ckpt after_build
  git -C "$FXWT" diff --cached --binary > "$FXWT.patch" && git -C "$FXWT" rev-parse HEAD > "$FXWT.base" \
    && git -C "$FXWT" reset -q --hard HEAD || fail "c7's landing patch could not be written, or its worktree emptied"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in "$LEANCOPY"'eval "real_$(declare -f stdb)"; stdb() { [ "$1 ${2##*/}" != "sync c7.base" ] || return 3; real_stdb "$@"; }
    block c7 7 "$FXWT" "rebase: the rebuild left no change"'
  [ "$RC" = 0 ] && [ ! -e "$ST/kept/c7/c7.patch" ] && [ -s "$FXWT.patch" ] && grep -q 'could not be kept as a patch' <<<"$(st 'select(.card == "c7" and .step == "blocked") | .reason')" \
    && ! grep -q 'kept/c7/c7\.patch\|from the kept work' "$STUB/comments" 2>/dev/null \
    || fail "block() whose patch sync failed after a rebuild still named the removed kept patch (exit $RC): $(cat "$STUB/comments" 2>&1) $(st 'select(.card == "c7")') $(ls "$ST/kept/c7" 2>&1)"
  ! compgen -G "$FXWT.ownrules.*" >/dev/null || fail "block() that held the reviewed patch left the card's rules copies: $(ls -d "$FXWT".ownrules.*)"
}

# Writes $T/$CASE/bin/git, for a case to put first on the PATH of its fx_in.
gitstandin() {
  local g
  g=$(command -v git) || fail "git is not on PATH"; mkdir -p "$T/$CASE/bin"
  # stub: the git stand-in hangs the one git call in c7's worktree that $STUB/hang names (then removed); every other call is the real git's.
  { echo '#!/usr/bin/env bash'
    printf 'if [ "$1" = -C ] && [ "$2" = %q ] && [ -s "$STUB/hang" ] && [ "$3" = "$(cat "$STUB/hang")" ]; then rm -f "$STUB/hang"; exec sleep 30; fi\n' "$FXWT" # sleep: the stand-in's git call that hangs, stopped by cardgit()
    printf 'exec %q "$@"\n' "$g"; } > "$T/$CASE/bin/git" && chmod +x "$T/$CASE/bin/git" || fail "the git stand-in could not be written"
}
# Engine code for fx_in: a lean brief of c7 writes its copy of the project's long rules beside the worktree.
# shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
LEANCOPY='leanown "$(printf -- "- Long rule %s of this project, which each builder obeys.\n" {1..40})" "$FXWT" >/dev/null && ls "$FXWT".ownrules.*.md >/dev/null || exit 9
'

# Bug it catches: git hung in a lean card's worktree, and the block that leaves the worktree (cardhung(), BLOCKLEAVE)
# left the card's rules copies (<worktree>.ownrules.*) beside it for good, as only tidy() removed them.
t_cardgitleaverules() {
  ckpt after_build; gitstandin
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in "$LEANCOPY"'export PATH='"$T/$CASE/bin"':$PATH; STUCK=1; echo add > "$STUB/hang"
    ! cardchange "$FXWT" && cardhung c7 7 "$FXWT" build'
  [ "$RC" = 0 ] && [ -d "$FXWT" ] && [[ $(st 'select(.card == "c7" and .step == "blocked") | .reason') == "build: git add -A did not end"* ]] \
    && ! compgen -G "$FXWT.ownrules.*" >/dev/null \
    || fail "a lean card blocked on a hung git did not keep its worktree, or kept its rules copies (exit $RC): $(cat "$T/$CASE/run.out") $(st 'select(.card == "c7")') $(ls -d "$FXWT"*)"
}

# Self-heals entry h0b17e0dc8349. Bug it catches: the review's `git add -A` (emptychange(), lib/card.sh) and the
# write-tree that asks whether a fix changed a Fix the waiting card (rechecked(), lib/speedproof.sh) ran with no time
# limit, so one that hung held the card with no reason. c7's review (cardreview(), its steps around it stubbed as card()
# runs them) runs three times under a stuck limit of 2 s: the first time its add -A hangs, the second time its
# write-tree does, the third time the add -A of the proof check it runs again (the real optproof(), lib/speedproof.sh,
# as the proof functions there stage the change the same way; bug: theirs had no limit either). Each time the review
# ends blocked, the worktree left (BLOCKLEAVE), with a reason that names the git call. Two more runs hang the
# `diff --cached --quiet` after an add -A that ended: the review's own (emptychange()) and the proof check's
# (optproof()). Bug they catch: `! cardgit diff` read that diff's exit 124 as a change, so the review went on
# (pretest()) and the proof ran on, and cardhung() was never asked.
t_cardgitreviewhang() {
  ckpt after_build; gitstandin
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'export PATH='"$T/$CASE/bin"':$PATH; STUCK=2 c=c7 n=7 wt=$FXWT br="" sprompt="Build it." sf="" sk="" pk="" pt="" ps="" mode="" kept="" grown=1 fin="" pass=1 issue="{}" docpass="" tsess="" cfix="" pfix="" parsecheck="" pretested="" from="" refix=""
    o=$STUB/order; eval "real$(declare -f optproof)"; redbrief() { :; }; growbeside() { :; }; bugreproof() { :; }; lintgate() { return 0; }; reviewseen() { :; }; reusable() { return 1; }
    optproof() { echo proof >> "$o"; }; nochange() { echo nochange >> "$o"; }; pretest() { echo review >> "$o"; exit 0; }
    block() { echo "block: $4 (${BLOCKLEAVE:+left})" >> "$o"; }
    echo add > "$STUB/hang"; s=$SECONDS; cardreview; echo "rc=$? in $((SECONDS - s))s" >> "$o"
    pt=$(git -C "$wt" write-tree); echo write-tree > "$STUB/hang"; s=$SECONDS; cardreview; echo "rc=$? in $((SECONDS - s))s" >> "$o"
    echo diff > "$STUB/hang"; s=$SECONDS; cardreview; echo "rc=$? in $((SECONDS - s))s" >> "$o"
    optproof() { realoptproof "$@"; }; emptychange() { return 1; }; pt=changed; echo add > "$STUB/hang"; s=$SECONDS; cardreview; echo "rc=$? in $((SECONDS - s))s" >> "$o"
    echo diff > "$STUB/hang"; s=$SECONDS; cardreview; echo "rc=$? in $((SECONDS - s))s" >> "$o"'
  ! grep -q 'unbound variable' "$T/$CASE/run.out" || fail "the engine read a card() local the case did not set: $(grep 'unbound variable' "$T/$CASE/run.out")"
  [[ $(paste -sd '|' "$STUB/order" 2>/dev/null) =~ ^'block: review 1: git add -A did not end in 2s, so the engine stopped it (left)|rc=0 in '[0-9]+s\|'block: review 1: git write-tree did not end in 2s, so the engine stopped it (left)|rc=0 in '[0-9]+s\|'block: review 1: git diff --cached --quiet did not end in 2s, so the engine stopped it (left)|rc=0 in '[0-9]+s\|'block: review 1: git add -A did not end in 2s, so the engine stopped it (left)|rc=0 in '[0-9]+s\|'block: review 1: git diff --cached --quiet HEAD did not end in 2s, so the engine stopped it (left)|rc=0 in '[0-9]+s$ ]] \
    && [ "$(grep -o 'in [0-9]*s' "$STUB/order" | tr -dc '0-9\n' | sort -n | tail -n 1)" -lt 20 ] \
    || fail "c7's review whose add -A, then whose write-tree, then whose diff, then whose proof check's (optproof()) add -A, then diff hung was not blocked within the stuck limit with a reason that names the git call: $(cat "$STUB/order" "$T/$CASE/run.out" 2>&1)"
}

# Bug it catches: the judge prescribes a rebuild or loses failure diagnosis. Optimize builds and reviews
# must still keep the bottleneck audit, invariants, anti-weakening guidance and result placement.
t_optpromptdelivery() {
  local dir=$T/$CASE p
  ckpt after_build
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'dir=$T/$CASE; . "$HERE/lib/testdebug.sh"
    control tests claude m medium >/dev/null || exit 11
    issue=$(jq -cn --arg t "$TYPE" "{number:7,title:\"Optimize the test file a.test.sh\",body:\"VERDICT: stabilise\",labels:[{name:\$t}]}")
    sf=$(speedfile "$issue" "$OPTIMIZE") || exit 12
    hdr=$(header) && rules=$(cardrules "$issue") && sprompt=$(cardprompt c7 "$hdr" "$rules" "# Issue #7: Optimize the test file a.test.sh") \
      && cardsettings "$FXWT.settings" || exit 13
    c=c7 n=7 wt=$FXWT br="" mode="" from="" rep="" sk="" pk="" pt="" ps="" kept="" grown=1 fin="" pass=1 docpass="" tsess="" cfix="" pfix="" parsecheck="" pretested="" refix="" vmode="" rv=$REVIEW prv="" pretold="" fixtree="" ftree="" rtree=""
    began() { :; }; depsback() { return 0; }; planneed() { echo 0; }; mockupshots() { :; }; willcheck() { :; }; redbrief() { :; }
    buildersandbox() { KEEP=(); }; mutsession() { echo "$7"; }; causekept() { :; }; checked() { return 0; }; surveytimes() { :; }; block() { echo "block: $4" >&2; return 1; }
    optproof() { printf "%s\n" "passed: a.test.sh took 1.0 CPU s" > "$2.unfixed"; return 0; }
    for bp in full lean; do
      CARDCTL=$(ctl | jq -c --arg b "$bp" ".buildPrompt = \$b")
      rm -f "$STUB/brief" && cardbuild && [ -s "$STUB/brief" ] && cp "$STUB/brief" "$dir/build-$bp.prompt" || exit 14
    done
    growbeside() { :; }; bugreproof() { :; }; lintgate() { return 0; }; reusable() { return 1; }
    prereview() { go=""; }; pretest() { go=""; }; warmon() { :; }; warmoff() { :; }
    reviewed() { printf "%s" "$2" > "$dir/review.prompt"; printf "USER-VISIBLE: no\nVERDICT: GO\n" > "$1.review"; echo "{}"; }
    judged() { echo "$5"; }; minor() { :; }
    cardreview || exit 15
    tarun() {
      local id; id=$(jq -r .id <<<"$1")
      printf "%s" "$3" > "$dir/judge.prompt.tmp" && mv -f "$dir/judge.prompt.tmp" "$dir/judge.prompt"
      tadrop "$2"
      taput "$TESTACTS/$id.json" "$(jq -c ". + {state: \"done\"}" <<<"$1")"
    }
    testaction judge a.test.sh >/dev/null || exit 16'
  [ "$RC" = 0 ] || fail "real-caller prompt capture failed (exit $RC): $(cat "$dir/run.out")"

  for p in "$dir/build-full.prompt" "$dir/build-lean.prompt"; do
    grep -qF "must not make it cost more than 1.10 times what it costs on main's code, run alone in the same step of the check, or, when that run gives none, more than the CPU seconds above." "$p" \
      && grep -qF "A run on main's code that fails counts as one that gives none, even when it gives CPU seconds." "$p" \
      && grep -qF "## Rebuild protocol" "$p" \
      && grep -qF "Diagnose the real bottleneck before editing" "$p" \
      && grep -qF "Map every case to its protected behavior" "$p" \
      && grep -qF "Decide redundancy versus structural rebuild" "$p" \
      && grep -qF "Never weaken assertions" "$p" \
      || fail "${p##*/} is missing stabilise wording or rebuild protocol: $(tail -n 20 "$p")"
  done
  grep -qF "Simplify a guard" "$dir/build-full.prompt" && ! grep -qF "Simplify a guard" "$dir/build-lean.prompt" \
    || fail "buildPrompt full/lean did not switch card rules as expected"

  grep -qF "# The Optimize check" "$dir/review.prompt" \
    && grep -qF "must take at most that figure plus a start-up allowance for each file the split adds." "$dir/review.prompt" \
    && grep -qF "per-case invariant retention" "$dir/review.prompt" \
    && grep -qF "real-caller, process, concurrency and error-path coverage" "$dir/review.prompt" \
    && grep -qF "repository constraints" "$dir/review.prompt" \
    && grep -qF "concrete coverage evidence for every deleted or merged case." "$dir/review.prompt" \
    && awk '/Its result:$/ { f = 1; next } f { if ($0 == "passed: a.test.sh took 1.0 CPU s") ok = 1; f = 0 } END { exit !ok }' "$dir/review.prompt" \
    || fail "review.prompt is missing OPTREVIEW guidance or Its result: placement: $(tail -n 25 "$dir/review.prompt")"

  grep -qF "diagnose flaky cases" "$dir/judge.prompt" \
    && ! grep -Eq 'speed up|split|merge|indirect|structural rebuild|DIRECT:' "$dir/judge.prompt" \
    && grep -qF "Change nothing: do not write or edit a file, do not file an issue, do not change any state." "$dir/judge.prompt" \
    && grep -qF "CAUSE:" "$dir/judge.prompt" \
    && grep -qF "HOLLOW:" "$dir/judge.prompt" && grep -qF "WAIT:" "$dir/judge.prompt" \
    && grep -qF "End your answer with one line: VERDICT: <keep | delete | stabilise>" "$dir/judge.prompt" \
    && grep -qF "Test file: a.test.sh" "$dir/judge.prompt" \
    || fail "judge.prompt is missing TAJUDGE guidance, syntax or facts: $(head -c 2500 "$dir/judge.prompt")"
}

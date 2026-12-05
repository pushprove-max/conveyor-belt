#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: a fast resolver merge (fastfit(), lib/claim.sh) of a high-consequence file, or of more than FITLINES
# conflict lines (fithigh()), gives way at its landing claim (settle()) to one review of the merged conflicts, whose
# section (<worktree>.fitseen) the next review reads (cardreview(), lib/card.sh); that review and tidy() (lib/push.sh)
# remove it. A clean fit and a small merge of ordinary files land with no review, as before.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# c7's change to <file> (its text <card's>) meets main's (<main's>), both made on <base>; settle() then fits c7 onto
# main with the real fast resolver, its judge a stub that answers <answer> and notes in $STUB/judged that it was asked.
# run.out ends with `settle: <exit>`.
fithighsettle() { # <file> <base> <card's> <main's> <answer>
  setup "[$(issue 7 2026-01-01)]"; mkdir -p "$R/$(dirname "$1")"
  fx_wt "printf '%s\n' '$3' > '$1'" "$1" "$2"
  printf '%s\n' "$4" > "$R/$1" && git -C "$R" commit -qam "title 8 (#8)" || fail "main's change of $1 could not be made"
  printf '%s\n' "$5" > "$STUB/answer"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'cd "$R" || exit 9; caught="" waitsec=0 behind="[]" parsecheck="" ph="" vl=""
    judgeon() { echo true; }
    judgecall() { : > "$STUB/judged"; cp "$STUB/answer" "$1.judge"; } # judgecall: the stub judge, its answer the case'"'"'s
    session() { : > "$STUB/sessions"; return 1; }
    settle c7 7 "$FXWT" "Build the issue." land "{}"; echo "settle: $?"'
}

# D1. Bug it catches: the judge's merge of a guard hook's conflict landed with no review at all. The merge fits, and
# settle() gives way (2) with a section that names the file as a guard hook and holds the merged diff.
t_fitreviewguard() {
  fithighsettle .claude/hooks/g.sh base card main '{"1": "main\ncard"}'
  [ -e "$STUB/judged" ] && [ ! -e "$STUB/sessions" ] && [ "$(tail -n 1 "$T/$CASE/run.out")" = 'settle: 2' ] \
    || fail "the fast resolver's merge of a guard hook did not give way to a review: $(cat "$T/$CASE/run.out")"
  grep -qxF -- '- .claude/hooks/g.sh is a guard hook or its settings' "$FXWT.fitseen" && grep -qxF -- '+++ b/.claude/hooks/g.sh' "$FXWT.fitseen" \
    || fail "the review's section does not name the guard hook or hold the merged diff: $(cat "$FXWT.fitseen" 2>&1)"
  grep -qF "c7: the fast resolver's merge goes to one review of its merged conflicts before it lands: .claude/hooks/g.sh is a guard hook" "$T/$CASE/run.out" \
    || fail "settle() did not say why the merge goes to a review: $(cat "$T/$CASE/run.out")"
}

# D1. Bug it catches: a large judge-written merge of an ordinary file landed with no review. Four lines of a.txt
# conflict; the answer rewrites them as four new lines, so the diff from the conflicts (markers left out) to it drops
# both sides' 8 lines and adds 4: 12, more than FITLINES (10).
t_fitreviewlines() {
  fithighsettle a.txt "$(seq 4 | sed 's/^/l/')" "$(seq 4 | sed 's/^/c/')" "$(seq 4 | sed 's/^/m/')" \
    "$(jq -cn --arg a "$(seq 4 | sed 's/^/mc/')" '{"1": $a}')"
  [ "$(tail -n 1 "$T/$CASE/run.out")" = 'settle: 2' ] && grep -qxF -- "- the judge's answer changed 12 lines of the conflicts, more than 10" "$FXWT.fitseen" \
    || fail "a merge of 12 conflict lines did not give way to a review naming the count: $(cat "$T/$CASE/run.out") $(cat "$FXWT.fitseen" 2>&1)"
}

# D1. Bug it catches: a high-consequence merge that also changed lint policy stopped for the owner's yes first, with
# no section kept, and the yes then landed the kept patch on the review from before the merge. .lintrc is a policy
# file and matches review.trustPaths: settle() gives way to the review (2) with its section and does not block; the
# lint gate meets it after that review (cardready()).
t_fitreviewlint() {
  setup "[$(issue 7 2026-01-01)]"
  tune '.lint = {commands: [{files: ["*.txt"], run: "true"}], policy: [".lintrc"]} | .review.trustPaths = [".lintrc"]'
  fx_wt 'echo strict > .lintrc' .lintrc old
  echo main > "$R/.lintrc" && git -C "$R" commit -qam "main sets .lintrc" || fail "main's change of .lintrc"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'cd "$R" || exit 9; caught="" waitsec=0 behind="[]" parsecheck="" ph="" vl=""
    judgeon() { echo true; }
    judgecall() { jq -cn "{\"1\": \"main\nstrict\"}" > "$1.judge"; } # judgecall: the stub judge merges both sides
    block() { echo "blocked: $4"; }
    settle c7 7 "$FXWT" "Build the issue." land "$(issue 7 2026-01-01)"; echo "settle: $?"'
  [ "$(tail -n 1 "$T/$CASE/run.out")" = 'settle: 2' ] && ! grep -q '^blocked: ' "$T/$CASE/run.out" \
    && grep -qxF -- "- .lintrc matches the pack's review.trustPaths" "$FXWT.fitseen" \
    || fail "a high-consequence merge of a lint policy file did not give way to its review before the lint stop: $(cat "$T/$CASE/run.out") $(cat "$FXWT.fitseen" 2>&1)"
}

# D1, D3. Bug it catches: the fix sent every judge merge to a review, so a small conflict in an ordinary file lost the
# fast path. One line of a.txt conflicts: settle() fits it (0) and writes no section.
t_fitreviewsmall() {
  fithighsettle a.txt "$(seq 6 | sed 's/^/l/')" "$(printf 'l1\nl2\nseven\nl4\nl5\nl6')" "$(printf 'l1\nl2\nmain3\nl4\nl5\nl6')" '{"1": "main3\nseven"}'
  [ -e "$STUB/judged" ] && [ "$(tail -n 1 "$T/$CASE/run.out")" = 'settle: 0' ] && [ ! -e "$FXWT.fitseen" ] \
    || fail "a small merge of an ordinary file did not land on the fast path: $(cat "$T/$CASE/run.out") $(cat "$FXWT.fitseen" 2>&1)"
}

# D3. Bug it catches: the fix sent a fit with no conflict to a review. c7 adds a line at a.txt's end and main changes
# its first: no judge call, settle() fits it (0) and writes no section.
t_fitreviewclean() {
  fithighsettle a.txt "$(seq 6 | sed 's/^/l/')" "$(seq 7 | sed 's/^/l/')" "$(printf 'one\nl2\nl3\nl4\nl5\nl6')" '{}'
  [ ! -e "$STUB/judged" ] && [ "$(tail -n 1 "$T/$CASE/run.out")" = 'settle: 0' ] && [ ! -e "$FXWT.fitseen" ] \
    || fail "a fit with no conflict did not land on the fast path: $(cat "$T/$CASE/run.out")"
}

# D1, odd data, through fithigh() alone, on a staged tree that is the merge's (no conflict line changed). Bugs it
# catches: a file of the pack's pipelineFiles (or under one), of review.trustPaths or of each guard path was not
# found; a guard path matched a folder of the same name deeper down; a merge whose lines could not be counted landed
# unreviewed; no file, or an ordinary one, was sent to a review; of two files, the high one was missed.
t_fitreviewpaths() {
  setup "[$(issue 7 2026-01-01)]"; fx_wt ':' x.txt one
  tune '.pipelineFiles = ["lib/"] | .review.trustPaths = ["auth/*.py"]'
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'cd "$R" || exit 9; mt=$(git -C "$FXWT" write-tree)
    for f in lib/x.sh auth/login.py .claude/hooks/a.sh hooks/b.ts conveyor/card-settings.json conveyor/guard-x.sh conveyor/opencode/screen.mjs src/hooks/c.ts a.txt "" $'"'"'a.txt\nlib/y.sh'"'"'; do
      t=$(fithigh "$FXWT" "$f" "$mt"); echo "${f//$'"'"'\n'"'"'/+}|$?|$(sed -n "/^\$/q; s/^- //p" <<<"$t" | paste -sd ";")"
    done
    t=$(fithigh "$FXWT" a.txt 0000000000000000000000000000000000000bad); echo "bad|$?|$(sed -n "/^\$/q; s/^- //p" <<<"$t")"'
  local want
  want=$(cat <<'EOF'
lib/x.sh|0|lib/x.sh is one of the pack's pipelineFiles
auth/login.py|0|auth/login.py matches the pack's review.trustPaths
.claude/hooks/a.sh|0|.claude/hooks/a.sh is a guard hook or its settings
hooks/b.ts|0|hooks/b.ts is a guard hook or its settings
conveyor/card-settings.json|0|conveyor/card-settings.json is a guard hook or its settings
conveyor/guard-x.sh|0|conveyor/guard-x.sh is a guard hook or its settings
conveyor/opencode/screen.mjs|0|conveyor/opencode/screen.mjs is a guard hook or its settings
src/hooks/c.ts|1|
a.txt|1|
|1|
a.txt+lib/y.sh|0|lib/y.sh is one of the pack's pipelineFiles
bad|0|its changed conflict lines could not be counted
EOF
)
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = "$want" ] || fail "fithigh() did not find exactly the high-consequence merges (exit $RC): $(diff <(echo "$want") "$T/$CASE/run.out")"
}

# D1, D2. Bugs it catches: the review after the give-way (or its judge) was not shown the merged conflicts; the section stayed for
# the review after it; tidy() (and clean(), which calls it) left it beside a gone card. cardreview() runs on c7's
# built change, the steps around its review session stubbed: the session's prompt is kept, and block() (the stub, after
# a review with no verdict) notes whether the section is still there.
t_fitreviewseen() {
  ckpt after_build; printf '%s\n' '## The fast resolver'"'"'s merge' 'FITNOTE' > "$FXWT.fitseen"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'c=c7 n=7 wt=$FXWT br="" sprompt="Build it." sf="" sk="" pk="" pt="" mode="" kept="" grown=1 more="" refix="" fin="" pretold="" fixtree="" vmode=any rv=$REVIEWHEAD pass=1 issue="{}"
    redbrief() { :; }; trialflag() { :; }; lintgate() { return 0; }; growbeside() { :; }; reviewseen() { echo seen; }; reusable() { return 1; }
    pretest() { go=""; }; began() { :; }; keepwarm() { :; }; warmstop() { :; }; minor() { :; }; judged() { printf "%s" "$4" > "$T/$CASE/judgeprompt"; echo "{}"; }; judgeruled() { return 1; }
    reviewed() { printf "%s" "$2" > "$T/$CASE/prompt"; echo "{}"; }
    verdict() { echo none; }; reviewlines() { :; }
    block() { [ -e "$wt.fitseen" ] && echo "after review: kept" || echo "after review: gone"; return 1; }
    cardreview; printf "%s\n" x > "$wt.fitseen"; tidy "$wt"; [ -e "$wt.fitseen" ] && echo "after tidy: kept" || echo "after tidy: gone"'
  grep -qxF FITNOTE "$T/$CASE/prompt" || fail "the review was not shown the fast resolver's merge: $(head -c 400 "$T/$CASE/prompt" 2>&1) $(cat "$T/$CASE/run.out")"
  # Bug it catches: the judge that rules on the review's findings got the review section from before the merge, not
  # the merge's, so it could not see what the resolution dropped from the card.
  grep -qxF FITNOTE "$T/$CASE/judgeprompt" || fail "the judge was not shown the fast resolver's merge: $(head -c 400 "$T/$CASE/judgeprompt" 2>&1)"
  grep -qx 'after review: gone' "$T/$CASE/run.out" && grep -qx 'after tidy: gone' "$T/$CASE/run.out" \
    || fail "the section of the fast resolver's merge stayed after its review or after tidy(): $(cat "$T/$CASE/run.out")"
}

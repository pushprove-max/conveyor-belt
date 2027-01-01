#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# The runner supplies the shared fixture when this file runs alone.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/review.sh"

promptbytes() { # <file> <reviewed byte ceiling>
  local bytes
  bytes=$(wc -c < "$1") && [ "$bytes" -gt 0 ] && [ "$bytes" -le "$2" ] || fail "${1##*/}: expected 1 to $2 bytes, got $bytes"
}

promptcount() { # <file> <count> <literal blocks...>
  local block rest n
  for block in "${@:3}"; do
    rest=$(<"$1") || exit 1
    n=0
    while [[ -n $block && $rest == *"$block"* ]]; do
      rest=${rest#*"$block"}
      n=$((n + 1))
    done
    if [[ -z $block || $n != "$2" ]]; then
      echo "FAIL [$CASE] ${1##*/}: expected $2 copies of ${block%%$'\n'*}, got $n" >&2
      exit 1
    fi
  done
}

# A card review repeated the Spine, but a standalone review needs the whole rule. Bugs (#4813): a card's brief or its
# review lacked the rule on the tests a change needs or held it twice, with or without core paths; the rule lost the
# core's check through its real caller; or a project's own rule for more tests, or the words that it wins, was missing
# from a prompt; or the lean brief held its own copy of the rule, or dropped a project rule that says no "test".
t_promptspine() {
  setup '[]'
  more='- Each feature of this project needs two tests.' row='- A new way a run ends is a new column.'
  export more row
  fx_in "$(declare -f promptcount)"'
    dir=$T/$CASE
    printf "\n# House rules\n\n%s\n%s\n" "$more" "$row" >> "$MAIN/.conveyor/card-rules.md" || exit 1
    sample() { # <name>: the brief, the lean brief, the review of the card and a review with no card rules
      rules=$(cardrules "{}") && brief=$(cardprompt c7 header "$rules" body) || exit 1
      printf "%s" "$brief" > "$dir/$1-brief"
      leanprompt "$brief" c7 > "$dir/$1-lean" || exit 1
      rulesfirst "$CARDS/c7" "$REVIEW" "$brief" > "$dir/$1-card"
      rulesfirst "$CARDS/c7" "$REVIEW" body > "$dir/$1-alone"
      for f in brief lean card alone; do
        promptcount "$dir/$1-$f" 1 "$TESTNEEDTEXT" "A core change needs a check that runs it through its real caller." "win over this, for builder and reviewer."
      done
      for f in brief lean card; do promptcount "$dir/$1-$f" 1 "$more" "$row"; done
      promptcount "$dir/$1-lean" 1 "which win over \`Tests a change needs\`:"
      promptcount "$dir/$1-lean" 0 "<testneed>" "test.cardSpine"
    }
    sample feature
    promptcount "$dir/feature-card" 0 "$SPINEBRIEF"
    tune ".pipelineFiles = [\"engine/*.sh\"] | .test.cardSpine = [\"s1.test.sh\"]" && names || exit 1
    sample core
    for f in brief card alone; do promptcount "$dir/core-$f" 1 "or a file under one (engine/*.sh)"; done
    rulesfirst "$CARDS/c7" "$REVIEW" "$brief" > "$dir/card"
    rulesfirst "$CARDS/c7" "$REVIEW" body > "$dir/standalone"
    [[ $(<"$dir/card") == "# Rules"*"$rules"*"$SPINEBRIEF"*"Conveyor card c7."* ]] || exit 1
    promptcount "$dir/card" 1 "$SPINE" "$SPINEBRIEF"
    promptcount "$dir/standalone" 1 "$SPINE"
    promptcount "$dir/standalone" 0 "$SPINEBRIEF"'
  [ "$RC" = 0 ] || fail "wrong Spine in review prompt: $(cat "$T/$CASE/run.out")"
}

# Bug (#4813): with this repository's own card-rules.md and pack (Card Spine and core paths set), the lean brief of a card
# with no matched area held nearly all of that file: 8.5 KB on rules of under 2 KB.
t_leanownrules() {
  setup '[]'
  local own=$SRC/../.conveyor
  cp "$own/card-rules.md" "$R/.conveyor/" && cp -r "$own/rules" "$R/.conveyor/" || fail "could not copy the project's rules"
  tune --slurpfile p "$own/project.json" '.test.cardSpine = $p[0].test.cardSpine | .pipelineFiles = $p[0].pipelineFiles | .areas = $p[0].areas'
  fx_in "$(declare -f promptcount)"'
    CARDCTL="{}" names && rules=$(cardrules "{\"title\":\"plain\"}") && brief=$(cardprompt c7 header "$rules" body) && lean=$(leanprompt "$brief" "$T/$CASE/c7") || exit 1
    printf "%s" "${lean%%"Conveyor card c7."*}" > "$T/$CASE/rules"
    promptcount "$T/$CASE/rules" 1 "read the file \`$T/$CASE/c7.ownrules."
    # The heading of the test-run paragraph is in the short rules too.
    ! grep -vxF "$TESTRUNS" "$MAIN/.conveyor/card-rules.md" | grep . | grep -xF -f - "$T/$CASE/rules"'
  [ "$RC" = 0 ] || fail "the lean brief holds the project's rules, or does not name their file: $(cat "$T/$CASE/run.out")"
  # The short rules (2,500 at most), the rule on tests and the name of the file.
  promptbytes "$T/$CASE/rules" 4096
}

# Bugs: a lean brief with long project rules lost the ruleFiles, gave one twice that the pack lists twice, lost the words
# that the rules win, moved the rules of the card's area (long ones too) out of the brief with the shared rules, or let
# the test paragraph of the rules it names stand against the rule Only the Test step runs tests.
t_leanlongrules() {
  setup '[]'
  tune '.ruleFiles = ["more.md", "more.md"] | .areas = {"area.txt": ".conveyor/area.md"}'
  echo 'More rules' > "$R/more.md"
  { echo 'Area only'; for i in {1..40}; do echo "- Area rule $i: each control of this area keeps its name."; done; } > "$R/.conveyor/area.md"
  { echo; for i in {1..120}; do echo "- Long rule $i: each feature of this project needs two tests, one of them a limit."; done
    printf '\nYour own test runs, in a build or fix session:\n- Own test run\n'; } >> "$R/.conveyor/card-rules.md"
  fx_in "$(declare -f promptcount)"'
    dir=$T/$CASE
    for step in false true; do
      CARDCTL="{\"rules\":{\"teststeponly\":$step}}"
      for area in none area; do
        rules=$(cardrules "{\"title\":\"$area.txt\"}") && brief=$(cardprompt c7 header "$rules" body) && leanprompt "$brief" "$dir/c7" > "$dir/$area-$step" || exit 1
        promptcount "$dir/$area-$step" 0 "Long rule" "More rules"
        promptcount "$dir/$area-$step" 1 "which win over \`Tests a change needs\`:" "read the file \`$dir/c7.ownrules."
        own=$(grep -o "$dir/c7\.ownrules\.[0-9a-f]*\.md" "$dir/$area-$step") && cp "$own" "$dir/own-$area-$step" || exit 1
        promptcount "$dir/own-$area-$step" 1 "Long rule 120:" "More rules"
        promptcount "$dir/own-$area-$step" 0 "Area only" "Area rule"
      done
      promptcount "$dir/none-$step" 0 "Area only"
      promptcount "$dir/area-$step" 1 "Area only" "Area rule 40:"
    done
    promptcount "$dir/own-none-false" 1 "Own test run"
    promptcount "$dir/own-none-true" 0 "Own test run"'
  [ "$RC" = 0 ] || fail "wrong long project rules in the lean brief: $(cat "$T/$CASE/run.out")"
}

# Catch rule growth, duplicate instructions and rules sent to the wrong role.
t_promptbudget() {
  ckpt after_nogo
  local dir=$T/$CASE core=$SRC/rules/card-core.md words limit=2,560
  # A stale guide led reviewers to flag cards below the enforced ceiling.
  promptcount "$SRC/../CONTRIBUTING.md" 1 "The core file stays at $limit words or fewer"
  words=$(wc -w < "$core") && [ "$words" -le "${limit/,/}" ] || fail "card-core.md exceeds $limit words: $words"
  issue 7 2026-01-01 > "$dir/issue" || fail "could not write the fixture issue"
  jq -r '"# Issue #\(.number): \(.title)\n\n\(.body)"' "$dir/issue" > "$dir/brief" || fail "could not make the brief"
  fx_in "$(declare -f promptcount told)"'
    dir=$T/$CASE
    issue=$(<"$dir/issue") && brief=$(<"$dir/brief") || exit 1
    # Both core and pack give test commands. Only the first paragraph gets a replacement.
    printf "\n\n%s\n%s\n" "$TESTRUNS" "- Run the pack checks." >> "$MAIN/.conveyor/card-rules.md" || exit 1
    for step in false true; do
      CARDCTL="{\"rules\":{\"teststeponly\":$step}}"
      rules=$(cardrules "$issue") && hdr=$(header) || exit 1
      cardprompt c7 "$hdr" "$rules" "$brief" > "$dir/build-$step" || exit 1
    done
    fixprompt "$(<"$dir/build-false")" "E1 [P2] a:1 missing check" > "$dir/fix" &&
    leanprompt "$(<"$dir/build-false")" c7 > "$dir/lean" &&
    printf "%s" "$REVIEWT" > "$dir/review" &&
    judgeprompt > "$dir/judge" || exit 1

    # Capture the instructions cardreview sends after a one-line fix to a two-line change.
    c=c7 n=7 wt=$FXWT br="" sprompt="" sf="" sk="" pk="" pt="" mode="" kept="" grown=1 fin="" pretold="" vmode="" pass=2 rounds=0 rv=$REVIEWT prv=""
    fixtree=$(git -C "$wt" write-tree) && told 1 "echo three >> a.txt" && refix=1 || exit 1
    # A re-review repeated its own declines under conflicting instructions.
    declined c7 7 judge own "a.txt:1 prior" fixed && declined c6 6 judge other "a.txt:2 earlier" fixed || exit 1
    apitries() { rulesfirst "$5" "$7" "$6" > "$T/$CASE/assembled"; echo "{}"; }
    reviewed() {
      printf "%s" "$3" > "$T/$CASE/fix-review" || return 1
      review "$1" "$2" "$3" >/dev/null || return 1
      printf "%s\n" "EARLIER: E1 holds" "USER-VISIBLE: no" "VERDICT: GO" > "$1.review" && echo "{}"
    }
    cardreview || exit 1
    promptcount "$dir/assembled" 1 "a.txt:1 prior" "a.txt:2 earlier" "(declined: own)"

    promptcount "$dir/build-false" 2 "$TESTRUNS"
    promptcount "$dir/build-false" 1 "Run the pack checks."
    IFS= read -r stephead <<< "$TESTSTEP"
    promptcount "$dir/build-false" 0 "$stephead"
    promptcount "$dir/build-true" 1 "$stephead" "$TESTSTEP"
    promptcount "$dir/build-true" 0 "$TESTRUNS" "Run only the cases the change adds" "Run the pack checks."
    promptcount "$dir/review" 1 "$REVIEWHEAD" "$STE"
    promptcount "$dir/review" 0 "$FIXREVIEW"
    promptcount "$dir/fix-review" 1 "$FIXREVIEW" "$STE"
    promptcount "$dir/fix-review" 0 "$REVIEWHEAD"
    promptcount "$dir/judge" 0 "$TESTRUNS" "$stephead" "$FIX"
    # Bug it catches (#4529): initial build prompts (especially lean builds without card-core.md) omitted DWFIX sandbox reporting.
    promptcount "$dir/build-false" 1 "$DWSANDBOXBLOCK"
    promptcount "$dir/build-true" 1 "$DWSANDBOXBLOCK"
    promptcount "$dir/lean" 1 "$DWSANDBOXBLOCK"
    printf "%s" "$(header review)" > "$dir/review-hdr"
    promptcount "$dir/review-hdr" 0 "$DWSANDBOXBLOCK"'
  [ "$RC" = 0 ] || fail "prompt assembly failed: $(cat "$dir/run.out")"

  # Reviewed word and UTF-8 byte limits: measured sizes plus 10%, rounded up to a multiple of 512.
  promptbytes "$core" 13312
  # Decision instructions leaked from the shared card into fixes, reviews and judges.
  promptcount "$dir/build-false" 0 ".conveyor/decision.json"
  promptcount "$dir/fix" 0 ".conveyor/decision.json"
  # Bug it catches (#3662): card-lean.md exceeded its 2,500-byte ceiling or leanprompt() omitted the SSOT reuse rule.
  promptbytes "$SRC/rules/card-lean.md" 2500
  promptcount "$dir/lean" 1 "find and use the project's existing helper, parser, formatter, style, or fact; read each fact from its one source"
  promptbytes "$dir/build-false" 15872
  promptbytes "$dir/build-true" 15872
  promptbytes "$dir/review" 7168
  promptbytes "$dir/fix-review" 7168
  promptbytes "$dir/judge" 9216

  local file
  # Neither test mode may drop or repeat a guard rule when it replaces test instructions.
  for file in "$dir/build-false" "$dir/build-true"; do
    promptcount "$file" 1 'Simplify a guard' 'Validate untrusted input at entry' \
      'Never hide a defect' 'Change unreleased internal formats directly'
  done

  # DWFIX repeats the answer format for a failed check, but must not redefine the general rules.
  local reply='In your reply: plain English' donewhen='When the issue has a `## Done when`'
  promptcount "$SRC/lib/prompts.sh" 0 "$reply" "$donewhen"
  for file in "$core" "$dir/build-false" "$dir/build-true" "$dir/fix"; do
    promptcount "$file" 1 "$reply" "$donewhen" 'D<n> met: <evidence>' 'D<n> not met: <why>'
  done
  for file in "$dir/review" "$dir/fix-review"; do
    promptcount "$file" 1 'reachable trigger path for each finding' 'flag harmful defenses' 'unproven hypotheses on an `UNPROVEN:` line'
    promptcount "$file" 1 'USER-VISIBLE: no' 'USER-VISIBLE: yes:' 'VERDICT: GO' 'VERDICT: NO-GO'
  done
  promptcount "$dir/judge" 1 'F<n> ACCEPT:' 'F<n> DECLINE:'
  promptcount "$dir/judge" 0 "$reply" '## Done when' 'D<n> met:' '# Rules' '# Reviewer findings'
}

checktesttail() { # <failures> <lines> <bytes>
  local wt=$T/$CASE/log prompt want
  # Short lines can exceed the line budget without reaching the byte limit.
  want=$(awk -v n="$2" 'BEGIN { for (i=1; i<=n; i++) print i }')
  printf 'older\n%s\n' "$want" > "$wt.test" || return 1
  prompt=$(testfixprompt brief "$wt" 1 "$1") || return 1
  [[ $prompt == *"$wt.test"* && ${prompt#*The end of the test output:$'\n'} == "$want" ]] || return 1
  # The byte cut falls inside the older line. Keep only the complete diagnostic after it.
  printf -v want '%0*d' "$(($3 - 2))" 1
  printf 'old\n%s\n' "$want" > "$wt.test" || return 1
  prompt=$(testfixprompt "" "$wt" 1 "$1") || return 1
  [[ $prompt == *"$wt.test"* && ${prompt#*The end of the test output:$'\n'} == "$want" ]]
}
t_testfixtail() {
  setup '[]'
  # A command without a runner log must keep the longer tail even when listed as failed.
  fx_in "$(declare -f checktesttail)
    checktesttail '{\"files\":[{\"file\":\"a.test\",\"cases\":[{\"name\":\"sum\",\"line\":\"FAIL [sum]\"}]}]}' 40 4000 &&
    checktesttail '{\"files\":[{\"file\":\"a\",\"cases\":[]},{\"file\":\"b\",\"cases\":[],\"output\":\"compile error\"}]}' 40 4000 &&
    checktesttail '{\"files\":[{\"file\":\"npm test\",\"cases\":[]}]}' 200 20000 &&
    checktesttail '{\"files\":[]}' 200 20000"
  [ "$RC" = 0 ] || fail "test fix lost the log path or kept the wrong raw lines"
}

# A fix must not see excluded reasons, stale locks or unstaged changes, even on a warm resume.
t_fixcontext() {
  ckpt after_nogo
  local dir=$T/$CASE file
  # A long first reason must not crowd the later findings out of either prompt.
  local extra=('[P2] c.txt:3 missing check' '[P2] d.txt:4 wrong value' '[P2] e.txt:5 stale data')
  printf '%s\n' "${extra[@]}" 'MINOR: hidden minor' 'SELFHEALS: hidden heals' 'DECLINED: hidden decline' 'OUTSIDE: hidden outside' >> "$FXWT.review"
  jq -cn --arg f "$(head -1 "$FXWT.review")" --args '{judge:{accepted:[
    {finding:"hidden minor",reason:"excluded reason",cost:1},
    {finding:$f,reason:("keep this reason " + ("x" * 3000)),cost:1},
    ($ARGS.positional[] | {finding:.,reason:("check " + split(" ")[1] + ("y" * 400)),cost:1}),
    {finding:"hidden heals",reason:"excluded reason",cost:1}],
    declined:[{finding:$f,reason:"excluded decline"}],outside:[{finding:$f,reason:"excluded outside"}]}}' "${extra[@]}" > "$dir/line"
  fx_in '
    c=c7 n=7 wt=$FXWT br="" sprompt="full only" mode="" pass=1 rounds=0 res=NO-GO issue="{}"
    priv="" p1="" rep="" ended="{}" rline=$(<"$T/$CASE/line")
    mkdir -p "$wt/.claude" && printf "%s\n" "$BUGLOCK" a.txt owner.test.sh still.test.sh > "$wt/$BUGLOCK" || exit 1
    echo unstaged >> "$wt/b.txt"
    afterreview() { atmax=""; after=fix; }
    reviewlines() { :; }
    bugdecided() { bugunlock "$1" "{\"at\":\"owner.test.sh:2\"}"; }
    willcheck() { :; }
    session() {
      printf "%s" "$2" > "$T/$CASE/full"
      printf "%s" "$5" > "$T/$CASE/delta"
      return 1
    }
    block() { echo "$4"; }
    cardfix'
  [ "$RC" = 0 ] && [ -s "$dir/delta" ] || fail "cardfix did not send both prompts: $(cat "$dir/run.out")"
  promptcount "$dir/full" 1 "full only"
  promptcount "$dir/delta" 0 "full only"
  for file in "$dir/full" "$dir/delta"; do
    promptcount "$file" 1 "E1 accepted: keep this reason" "E1 [P1] a.txt:2" "still.test.sh" "1 file changed" "1 insertion"
    promptcount "$file" 1 "E2 accepted: check c.txt:3" "E3 accepted: check d.txt:4" "E4 accepted: check e.txt:5"
    promptcount "$file" 0 "excluded" "hidden" "owner.test.sh" ".claude/bugfix-lock" "b.txt"
    ! grep -qx a.txt "$file" || fail "$file still lists the unlocked test"
    promptbytes "$file" 2560
  done
}

# Bug it catches (#3684): ASSUMEDREVIEW, BUGFIRST or BUGFIRSTSTEP grew past their tightened byte ceilings, dropped
# contradicting-code/test assumption checks, issue-support finding standard, pre-edit cause verification, test-mode rules
# or Cause: format, or broke conditional delivery in cardreview() and cardbuild().
t_promptcond() {
  ckpt after_build
  local dir=$T/$CASE f
  issue 7 2026-01-01 > "$dir/nonbug" && issue 7 2026-01-01 bug > "$dir/bug" || fail "could not write fixture issues"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'dir=$T/$CASE
    printf "%s" "$ASSUMEDREVIEW" > "$dir/assumed-review"
    printf "%s" "$BUGFIRST" > "$dir/bug-first"
    printf "%s" "$BUGFIRSTSTEP" > "$dir/bug-first-step"
    c=c7 n=7 wt=$FXWT br="" sprompt="Build it." sf="" sk="" pk="" pt="" ps="" mode="" from="" rep="" kept="" grown=1 fin="" pass=1 issue="{}" docpass="" tsess="" cfix="" pfix="" parsecheck="" pretested="" refix="" vmode="" rv=$REVIEWT prv="" pretold="" fixtree="" ftree="" rtree=""
    rprompt=$sprompt
    redbrief() { :; }; growbeside() { :; }; bugreproof() { :; }; lintgate() { return 0; }; began() { :; }
    prereview() { go=""; }; pretest() { go=""; }; warmon() { :; }; warmoff() { :; }; minor() { :; }; reusable() { return 1; }
    judged() { echo "$5"; }; block() { echo "block: $4" >&2; return 1; }
    rprompt="Review it."
    revcap=$dir/rev-none
    reviewed() { printf "%s" "$2" > "$revcap"; printf "USER-VISIBLE: no\nVERDICT: GO\n" > "$1.review"; echo "{}"; }
    rm -f "$wt.assumed" && cardreview || exit 11
    printf "Assumed: keep retry: supported by D1\n" > "$wt.assumed"
    revcap=$dir/rev-assumed && cardreview || exit 12
    rm -f "$wt.assumed"

    depsback() { return 0; }; planneed() { echo 0; }; mockupshots() { :; }; willcheck() { :; }; surveytimes() { :; }
    mutsession() { echo "$7"; }; causekept() { :; }; checked() { return 1; }
    sprompt=$(cardprompt c7 header rules "Build it.")
    buildsession() { printf "%s" "$4" > "$bcap"; leanprompt "$4" c7 > "$bcap.lean"; echo "{}"; }
    capbuild() { CARDCTL="{\"rules\":{\"teststeponly\":$1}}" issue=$2 bcap=$3 cardbuild; }
    capbuild false "$(<"$dir/nonbug")" "$dir/cb-nonbug"
    capbuild false "$(<"$dir/bug")" "$dir/cb-bug-false"
    capbuild true "$(<"$dir/bug")" "$dir/cb-bug-true"
    for kind in "$SPEEDUP:cb-speed" "$OPTIMIZE:cb-opt"; do
      ex=$(jq -cn --arg t "$TYPE" --arg s "${kind%%:*}a.test.sh" "{number:7,title:\$s,body:\"\",labels:[{name:\$t}]}")
      capbuild false "$ex" "$dir/${kind#*:}"
    done
    ! bugfirst "" >/dev/null || exit 21
    for p in "$SPEEDUP" "$OPTIMIZE" "$REWRITE" "$SPLIT" "$FIXFAILS" "$WAITFIX" "$HOLLOWFIX" "$DELFILE" "$MAKERUN" "$TRIMFIX" "$TRIMBACK"; do
      ex=$(jq -cn --arg t "$TYPE" --arg s "${p}a.test.sh" "{number:7,title:\$s,body:\"\",labels:[{name:\$t}]}")
      ! bugfirst "$ex" >/dev/null || exit 22
    done'
  [ "$RC" = 0 ] || fail "conditional prompt capture failed (exit $RC): $(cat "$dir/run.out")"

  # Tightened ceilings strictly below prior sizes (ASSUMEDREVIEW 276, BUGFIRST 220, BUGFIRSTSTEP 247).
  promptbytes "$dir/assumed-review" 230
  promptbytes "$dir/bug-first" 215
  promptbytes "$dir/bug-first-step" 244

  promptcount "$dir/rev-none" 1 "Review it."
  # Moving decisions out of shared rules must keep the filing instructions in both build modes.
  for f in "$dir/cb-nonbug" "$dir/cb-nonbug.lean"; do
    promptcount "$f" 1 '.conveyor/decision.json' '`filings`' 'ONE-WAY: ' 'with `WONT-FIX: ` (on' 'with `FILE: ` (after'
  done
  promptcount "$dir/rev-none" 0 "# The card's Assumed lines" "contradict assumed facts"
  promptcount "$dir/rev-assumed" 1 "# The card's Assumed lines" "against the issue" \
    "code or tests that contradict assumed facts" 'An `Assumed:` line the issue does not support is a finding.' \
    "Assumed: keep retry: supported by D1"

  for f in "$dir/cb-nonbug" "$dir/cb-speed" "$dir/cb-opt"; do
    promptcount "$f" 1 "Build it."
    promptcount "$f" 0 '# This is a bug' 'proposed cause'
  done
  promptcount "$dir/cb-bug-false" 1 '# This is a bug' 'Before editing, check any proposed cause against the code' \
    'write or find a failing case, and run it' 'Cause: <file>:<line> <what is wrong>' 'Fix the verified cause'
  promptcount "$dir/cb-bug-false" 0 'Do not run it: the Test step runs it.'
  promptcount "$dir/cb-bug-true" 1 '# This is a bug' 'Before editing, check any proposed cause against the code' \
    'write or find a failing case.' 'Do not run it: the Test step runs it.' \
    'Cause: <file>:<line> <what is wrong>' 'Fix the verified cause'
}

# Bug it catches (#4038): a project with no .conveyor/card-rules.md built a full or lean prompt without the fallback rule, or repeated it.
t_fallbackprompt() {
  ckpt after_nogo
  local dir=$T/$CASE
  issue 7 2026-01-01 > "$dir/issue" || fail "could not write the fixture issue"
  jq -r '"# Issue #\(.number): \(.title)\n\n\(.body)"' "$dir/issue" > "$dir/brief" || fail "could not make the brief"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in "$(declare -f promptcount)"'
    dir=$T/$CASE
    rm -f "$MAIN/.conveyor/card-rules.md"
    issue=$(<"$dir/issue") && brief=$(<"$dir/brief") || exit 1
    CARDCTL="{\"rules\":{\"teststeponly\":false}}"
    rules=$(cardrules "$issue") && hdr=$(header) || exit 1
    cardprompt c7 "$hdr" "$rules" "$brief" > "$dir/full" &&
    leanprompt "$(<"$dir/full")" c7 > "$dir/lean" || exit 1
    promptcount "$dir/full" 1 "No fallback that hides a failure. When a source, call or setting fails or is missing, say so where its result is used: name what failed and why. Do not put a typed list, a default, an old copy, another source or another model in its place in silence. A substitute is allowed only when the issue asks for it, and then the user sees that it is one."
    promptcount "$dir/lean" 1 "No fallback that hides a failure: when a source or call fails, show what failed and why. Add a substitute only when the issue asks for it, and show that it is one."'
  [ "$RC" = 0 ] || fail "fallback rule prompt check failed: $(cat "$dir/run.out")"
}

# Catch stale setting names in instructions sent to card sessions.
t_promptrulekeys() {
  local missing
  missing=$(jq -Rr --slurpfile pack "$SRC/schema/pack.schema.json" \
    --slurpfile control "$SRC/lib/control-defaults.json" '
    scan("`((?:tunables|split|test|review|push|rules)\\.[A-Za-z0-9_.-]+)`")[0] as $key
    | ($key | split(".")) as $path
    | select(($pack[0] | getpath($path | map(["properties", .]) | add)) == null)
    | select((try ($control[0] | getpath($path)) catch null) == null)
    | "\(input_filename): unknown setting \($key)"
  ' "$SRC"/rules/*.md) || fail "could not check rule settings"
  [ -z "$missing" ] || fail "$missing"
}

# Bug it catches (#4529): guarding issueform.sh with declare -F issueform broke switchcode() hot-reloads from main
# (unbound DWSANDBOXBLOCK/DWSHOTWIDTHS/DWSANDBOXRULE) and left DWFIX, SPLITASKDONE, SPLITASKMOCKUP and MOCKUPSHOTS stale,
# while unconditionally sourcing it in slices.sh broke plan preflight by re-sourcing an already-loaded issueform.sh.
t_promptreload() {
  setup '[]'
  fx_in '
    (
      set -uo pipefail
      issueform() { :; }
      unset ISSUEFORM_SRC DWSANDBOXBLOCK DWSHOTWIDTHS DWSANDBOXRULE
      codeload "$SRC" || exit 1
      [[ $ISSUEFORM_SRC == "$SRC/lib/issueform.sh" \
        && $DWFIX == *"sandbox blocks the runner"* && $MOCKUPSHOTS == *"1280px, 660px, 390px"* \
        && $SPLITASKDONE == *"host-only or sandbox-blocked runners"* \
        && $SPLITASKMOCKUP == *"1280px, 660px, 390px"* ]] || exit 2
    ) && (
      set -uo pipefail
      issueform() { :; }
      ISSUEFORM_SRC=/old/engine/lib/issueform.sh
      DWSANDBOXBLOCK=STALE DWSHOTWIDTHS=STALE DWSANDBOXRULE=STALE
      codeload "$SRC" || exit 3
      [[ $ISSUEFORM_SRC == "$SRC/lib/issueform.sh" \
        && $DWFIX != *STALE* && $MOCKUPSHOTS != *STALE* \
        && $SPLITASKDONE != *STALE* && $SPLITASKMOCKUP != *STALE* \
        && $DWFIX == *"sandbox blocks the runner"* && $MOCKUPSHOTS == *"1280px, 660px, 390px"* \
        && $SPLITASKDONE == *"host-only or sandbox-blocked runners"* \
        && $SPLITASKMOCKUP == *"1280px, 660px, 390px"* ]] || exit 4
    ) && (
      set -uo pipefail
      issueform() { :; }
      unset ISSUEFORM_SRC DWSHOTWIDTHS DWSANDBOXRULE
      . "$SRC/lib/slices.sh" || exit 5
      [[ $ISSUEFORM_SRC == "$SRC/lib/issueform.sh" \
        && $SPLITASKDONE == *"host-only or sandbox-blocked runners"* \
        && $SPLITASKMOCKUP == *"1280px, 660px, 390px"* ]] || exit 6
    ) && (
      set -uo pipefail
      issueform() { :; }
      unset ISSUEFORM_SRC DWSHOTWIDTHS
      . "$SRC/lib/mockup.sh" || exit 7
      [[ $ISSUEFORM_SRC == "$SRC/lib/issueform.sh" \
        && $MOCKUPSHOTS == *"1280px, 660px, 390px"* ]] || exit 8
    )'
  [ "$RC" = 0 ] || fail "reload with pre-existing issueform() failed (rc=$RC): $(cat "$T/$CASE/run.out")"
}

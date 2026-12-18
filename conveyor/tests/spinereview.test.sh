#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases (#2998): what the card rules (cardrules()), the card reviewer's prompt (REVIEW, names()) and the build
# brief's copy of the review's rule (reviewrule(), lib/willcheck.sh) say about a card's tests when the pack sets
# test.cardSpine (lib/spine.sh), and that they stay as they were when it does not.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# The card rules, the review prompt and the build brief's tests-and-words rule of a card with an empty issue, as files
# <name>.rules, <name>.review and <name>.brief, the brief's pointer to the Spine text (SPINEBRIEF) as pointer, and the
# build brief's section `# What the review will check` (willcheck()) of the issue SPINEISSUE as <name>.wc.
spineprompts() { # <name>
  SPINEISSUE=$SPINEISSUE fx_in 'd=$T/$CASE; export CONVEYOR_NOW=1782777600
    cardrules "{\"title\": \"t\", \"body\": \"\"}" > "$d/'"$1"'.rules" && printf "%s\n" "$REVIEW" > "$d/'"$1"'.review" \
    && reviewrule "tests and words:" > "$d/'"$1"'.brief" && printf "%s\n" "$SPINEBRIEF" > "$d/pointer" && willcheck c1-7 "$SPINEISSUE" > "$d/'"$1"'.wc"'
  [ "$RC" = 0 ] || fail "the card rules, the review prompt or the briefs could not be made ($1): $(cat "$T/$CASE/run.out")"
}

# Bug it catches: with test.cardSpine set, the reviewer still flagged every changed behaviour with no new test (so
# feature cards grew tests the Spine already covers); or the builder's rules, the review prompt and the build brief's
# `# What the review will check` said different things; or the text dropped the real-caller bar on core paths, made a
# core path depend on the issue naming it, listed a test-hygiene area glob as core, dropped the bug card's failing case
# (for a heals batch card too), asked a failing case or a real-caller check of a change the bug-card check skips (test
# files with pages no test reads, comments alone on a core path), tied that exception to what the bug-card check finds
# (it finds only JavaScript comments, so a shell comment cleanup lost it), or copied the whole text into the brief,
# where it pushed out the review's findings. With the Spine unset or [], the
# prompts changed at all, so projects without a Spine lost their behaviour-test review.
t_spinereview() {
  local d f m s SPINEISSUE
  setup "[]"
  d=$T/$CASE
  # An issue that names lib/a.sh, with a Done-when item of each kind (so the brief holds the tests-and-words rule), and
  # 5 findings the judge accepted on that file a day before CONVEYOR_NOW, each of the usual length of a review finding.
  SPINEISSUE=$(issue 7 2026-01-01 | jq -c '.body = "Fix `lib/a.sh`.\n\n## Done when\n- A test runs the fix\n- The docs page says it\n- The run keeps the state"')
  jq -cn 'range(5) as $i | {card: "c\($i)", issue: 7, step: "review", time: (1782777600 - 86400 | todate), result: "NO-GO",
    judge: {accepted: [{n: 1, finding: "[P2] lib/a.sh:\($i) Finding \($i) \("word " * 30)", reason: "real", cost: "none"}]}}' >> "$ST/cards.jsonl" \
    || fail "the review records could not be written"
  # The area glob maps only a test-hygiene rule: a Spine text that listed it made every test file a core path.
  tune '.pipelineFiles = ["engine/core.sh"] | .areas = {"*.test.sh": "rules/test-hygiene.md"}'
  spineprompts off
  tune '.test.cardSpine = []'
  spineprompts empty
  tune '.test.cardSpine = ["s1.test.sh"]'
  spineprompts on
  for f in rules review brief; do
    cmp -s "$d/off.$f" "$d/empty.$f" || fail "test.cardSpine [] changed the $f, as if a Spine were set: $(diff "$d/off.$f" "$d/empty.$f" | head -5)"
    ! grep -qF 'test.cardSpine' "$d/off.$f" || fail "with no Spine the $f names test.cardSpine: $(grep -nF 'test.cardSpine' "$d/off.$f")"
  done
  ! grep -qF '<spine>' "$d/off.review" || fail "with no Spine the review prompt keeps its <spine> place"
  grep -qF 'a changed behaviour with no test' "$d/off.review" || fail "with no Spine a changed behaviour with no test is no longer a finding"
  # Both cases compared: the Spine adds its one text and changes nothing else of the rules, the review or the brief.
  s=$(tail -c +"$(($(wc -c < "$d/off.rules") + 3))" "$d/on.rules")
  [ "$(head -c "$(wc -c < "$d/off.rules")" "$d/on.rules")" = "$(cat "$d/off.rules")" ] && [ -n "$s" ] \
    || fail "the Spine changed the card rules other than adding its text: $(diff "$d/off.rules" "$d/on.rules" | head -8)"
  [ "$(cat "$d/on.review")" = "$(m=$(cat "$d/off.review"); printf '%s' "${m/'it is one only when you show an input the change gets wrong.'/"it is one only when you show an input the change gets wrong. $s"}")" ] \
    || fail "the review prompt does not end its tests-and-words bullet with the card rules' Spine text, or changed more: $(diff "$d/off.review" "$d/on.review" | head -8)"
  # The brief points to the Spine text in its card rules, not a copy: a copy pushed the review's findings out of it.
  [ "$(cat "$d/on.brief")" = "$(cat "$d/off.brief") $(cat "$d/pointer")" ] \
    || fail "the build brief's rule for the review does not end with the short pointer to the Spine text, or changed more: $(cat "$d/on.brief")"
  # The equality above passes with any SPINEBRIEF; this runs the harm itself: Spine words too long for willcheck()'s
  # room (WILLCHECK_MAX) drop the review's findings from the brief, so with the Spine set it lists fewer than all 5.
  [ "$(grep -c '^- lib/a.sh:' "$d/off.wc")" = 5 ] && [ "$(grep '^- lib/a.sh:' "$d/on.wc")" = "$(grep '^- lib/a.sh:' "$d/off.wc")" ] \
    || fail "with test.cardSpine set the build brief's section does not list the 5 review findings it lists with no Spine: $(cat "$d/on.wc") @@ $(cat "$d/off.wc")"
  # Bug it catches (#3662): the 5-finding Spine brief omitted the reuse rule line or exceeded WILLCHECK_MAX (2,400 chars).
  grep -q '^- reuse: Search the repo for existing equivalents' "$d/on.wc" && [ "$(wc -m < "$d/on.wc")" -le 2400 ] \
    || fail "with test.cardSpine set the build brief lacks the reuse rule or exceeds 2,400 chars ($(wc -m < "$d/on.wc")): $(cat "$d/on.wc")"
  for m in 'A card that is not a bug and changes no core path needs no new test, and a missing test on it is not a finding' \
    'or a file under one (engine/core.sh), or a path that a glob of `areas` in `.conveyor/project.json` maps to an area rule file with a line that is exactly `Core: yes` in its first 10 lines (none), whether or not the issue names the path' \
    'A change to a core path needs an executable check that runs the changed code through its real caller, and one with none is a finding' \
    "that fails on main's code for the reason the issue names and passes with the fix; a bug card with none is a finding, a heals batch card too" \
    'A change with no code a caller can run (a change to test files alone, to test files and pages that no test reads, or to comments alone in product files), needs neither an executable check nor a failing case' \
    'Only the follow-up of a finding marked `[cleanup]` needs no test that must fail'; do
    grep -qF -- "$m" <<<"$s" || fail "the Spine text lacks: $m"
  done
  ! grep -qF '*.test.sh' <<<"$s" || fail "the Spine text lists the test-hygiene area glob *.test.sh as a core path"
}

# Bug it catches: the card rules and the review prompt told cards to write fewer tests while no card ran the Spine (the
# rule Skip the Test step on) or while the Spine guarded no core path (pipelineFiles empty, named as "none"); or the
# review prompt, kept by names() on an unchanged pack, still held the Spine text a turn after the rule was turned on.
t_spinegate() {
  local d n f m
  setup "[]"
  d=$T/$CASE
  tune '.pipelineFiles = ["engine/core.sh"] | .test.cardSpine = ["s1.test.sh"]'
  # One engine process: on, then the rule on (skip), then off again (back), each after names() has run on this pack.
  fx_in 'd=$T/$CASE
    p() { cardrules "{\"title\": \"t\", \"body\": \"\"}" > "$d/$1.rules" && names && printf "%s\n" "$REVIEW" > "$d/$1.review"; }
    s() { ctl | jq -c ".rules.testskip = $1" > "$d/c" && cat "$d/c" > "$CONTROL"; }
    p on && s true && p skip && s false && p back'
  [ "$RC" = 0 ] || fail "the card rules or the review prompt could not be made: $(cat "$d/run.out")"
  tune '.pipelineFiles = []'
  fx_in 'd=$T/$CASE; cardrules "{\"title\": \"t\", \"body\": \"\"}" > "$d/empty.rules" && printf "%s\n" "$REVIEW" > "$d/empty.review"'
  [ "$RC" = 0 ] || fail "the card rules or the review prompt with pipelineFiles [] could not be made: $(cat "$d/run.out")"
  m='In this project `test.cardSpine` in `.conveyor/project.json` is set'
  for f in rules review; do
    for n in on back; do grep -qF -- "$m" "$d/$n.$f" || fail "with the Spine set, the Test step on and engine/core.sh in pipelineFiles, the $f ($n) lack the Spine text"; done
    ! grep -qF -- "$m" "$d/skip.$f" || fail "with the rule Skip the Test step on, the $f hold the Spine text, which asks for fewer tests"
    ! grep -qF -- "$m" "$d/empty.$f" || fail "with pipelineFiles [], the $f hold the Spine text, which frees every card that is not a bug of its tests"
  done
}

# Bug it catches: an area was core by the words of its rule file ("keeps core state"), as each session and review read
# them, not by the fixed mark `Core: yes` in the file's first 10 lines; or the card rules and the review did not list
# the marked globs; or the review prompt, kept by names() on an unchanged pack, still held the old list a turn after a
# rule file gained the mark; or a pack with no areas named a core glob.
t_spinecore() {
  local d f m
  setup "[]"
  d=$T/$CASE
  mkdir -p "$R/rules" && printf '# State\n\nCore: yes\n\n- Keep it.\n' > "$R/rules/state.md" \
    && printf '# Words\n\n- These paths keep core state: test them through the real caller.\n' > "$R/rules/words.md" \
    && { printf '# Late\n'; printf -- '- line\n%.0s' 1 2 3 4 5 6 7 8 9; printf 'Core: yes\n'; } > "$R/rules/late.md" \
    || fail "the area rule files could not be written"
  tune '.pipelineFiles = ["engine/core.sh"] | .test.cardSpine = ["s1.test.sh"]
    | .areas = {"lib/state/*": "rules/state.md", "lib/words/*": "rules/words.md", "lib/late/*": "rules/late.md"}'
  # One engine process: the card rules and the review, then words.md gains the mark, then both again.
  fx_in 'd=$T/$CASE
    p() { cardrules "{\"title\": \"t\", \"body\": \"\"}" > "$d/$1.rules" && names && printf "%s\n" "$REVIEW" > "$d/$1.review"; }
    p before && printf "Core: yes\n" >> "$R/rules/words.md" && p after'
  [ "$RC" = 0 ] || fail "the card rules or the review prompt could not be made: $(cat "$d/run.out")"
  m='area rule file with a line that is exactly `Core: yes` in its first 10 lines'
  for f in rules review; do
    grep -qF -- "$m (lib/state/*), whether" "$d/before.$f" \
      || fail "the $f do not list only lib/state/* (Core: yes at line 3) as core; words.md says core state with no mark, late.md has the mark at line 11: $(grep -oF -- "$m (" "$d/before.$f" || cat "$d/before.$f")"
    grep -qF -- "$m (lib/state/*, lib/words/*), whether" "$d/after.$f" \
      || fail "after words.md gained Core: yes, the $f do not list lib/words/* (a kept review prompt holds the old list): $(grep -o 'first 10 lines ([^)]*)' "$d/after.$f")"
  done
  tune 'del(.areas)'
  fx_in 'cardrules "{\"title\": \"t\", \"body\": \"\"}" > "$T/$CASE/none.rules"'
  [ "$RC" = 0 ] || fail "the card rules with no areas could not be made: $(cat "$d/run.out")"
  grep -qF -- "$m (none), whether" "$d/none.rules" || fail "with no areas the card rules name a core glob: $(grep -o 'first 10 lines ([^)]*)' "$d/none.rules")"
}

# Bug it catches (#3662): willcheck() omitted REUSECHECK for behaviour Done-when items, appended it when no behaviour
# item existed, duplicated it for multiple behaviour items, or bypassed REVIEWT/reviewrule() by copying REUSECHECK text.
t_willcheckreuse() {
  local d rc
  setup '[]'
  d=$T/$CASE
  # shellcheck disable=SC2016 # expanded inside fx_in with the engine loaded
  fx_in 'd=$T/$CASE; export CONVEYOR_NOW=1782777600
    r=$(reviewrule "$REUSECHECK") || exit 11
    printf "%s\n" "$r" > "$d/rule"
    willcheck c1 "{\"title\":\"t\",\"body\":\"## Done when\\n- A test runs it\\n- Docs note it\"}" > "$d/nobeh" || exit 12
    willcheck c1 "{\"title\":\"t\",\"body\":\"## Done when\\n- A test runs it\\n- It keeps state\"}" > "$d/onebeh" || exit 13
    willcheck c1 "{\"title\":\"t\",\"body\":\"## Done when\\n- It keeps state\\n- It logs errors\"}" > "$d/twobeh" || exit 14
    REVIEWT=${REVIEWT/"- $REUSECHECK"/"- Custom reuse wording from REVIEWT. Extended in REVIEWT."} REUSECHECK="Custom reuse wording from REVIEWT." \
      willcheck c1 "{\"title\":\"t\",\"body\":\"## Done when\\n- It keeps state\"}" > "$d/live" || exit 15
    ! REVIEWT=${REVIEWT/"- $REUSECHECK"/""} willcheck c1 "{\"title\":\"t\",\"body\":\"## Done when\\n- It keeps state\"}" 2>"$d/missing.err" || exit 16
    ! REUSECHECK="" willcheck c1 "{\"title\":\"t\",\"body\":\"## Done when\\n- It keeps state\"}" 2>"$d/empty.err" || exit 17'
  [ "$RC" = 0 ] || fail "willcheck reuse checks failed (exit $RC): $(cat "$d/run.out")"
  rc=$(cat "$d/rule")
  ! grep -qF -- "- reuse:" "$d/nobeh" || fail "willcheck appended reuse rule with no behaviour item: $(cat "$d/nobeh")"
  [ "$(grep -cxF -- "- reuse: $rc" "$d/onebeh")" = 1 ] || fail "willcheck did not append REUSECHECK once for one behaviour item: $(cat "$d/onebeh")"
  [ "$(grep -cxF -- "- reuse: $rc" "$d/twobeh")" = 1 ] || fail "willcheck did not append REUSECHECK once for two behaviour items: $(cat "$d/twobeh")"
  grep -qxF -- "- reuse: Custom reuse wording from REVIEWT. Extended in REVIEWT." "$d/live" || fail "willcheck did not read live REUSECHECK from REVIEWT via reviewrule(): $(cat "$d/live")"
  grep -qF "has no reuse bullet" "$d/missing.err" && grep -qF "has no reuse bullet" "$d/empty.err" \
    || fail "willcheck did not report missing reuse bullet cleanly: $(cat "$d/missing.err" "$d/empty.err")"
}

# Bug it catches (#3722): moved/reworded equivalent findings sharing a corroborating anchor consumed separate
# willcheck slots instead of folding with ×N and the newest source; round numbers were computed after the 30-day filter
# (disagreeing with revdetail / history reviews); provenance and unfold hint were omitted; or $own exclusion failed
# once lines carried counts/provenance or moved line numbers.
t_willcheckfold() {
  local d iss own now
  setup '[]'
  d=$T/$CASE
  now=1782777600
  iss=$(issue 8 2026-01-01 | jq -c '.body = "Update `lib/a.sh` and `lib/b.sh`.\n\n## Done when\n- Keeps state"')
  jq -cn --argjson now "$now" '
    def rv($c; $dt; $f): {card: $c, issue: 8, step: "review", time: ($now - $dt | todate), result: "NO-GO",
      judge: {accepted: [{n: 1, finding: $f, reason: "real", cost: "none"}]}};
    rv("c2"; 40 * 86400; "[P2] lib/a.sh:5 old unrelated finding."),
    rv("c1"; 3 * 86400; "[P2] lib/a.sh:10 `parse()` drops empty input lines when reading stdin. Proof: lib/a.sh:10 exits early."),
    rv("c2"; 1 * 86400; "[P1] lib/a.sh:42 `parse()` drops empty input lines. Proof: lib/a.sh:42 returns early."),
    rv("c3"; 4 * 86400; "[P2] lib/a.sh:12 handle rejects blank payload. Proof: t_payload fails on blank input."),
    rv("c4"; 2 * 86400; "[P2] lib/a.sh:55 handle rejects blank payload on retry. Proof: t_payload fails on blank input."),
    rv("c5"; 5 * 86400; "[P2] lib/b.sh:8 `readlock()` fails with \"missing lock clock\" on empty input."),
    rv("c6"; 2 * 86400; "[P2] lib/a.sh:91 `readlock()` fails with \"missing lock clock\" for empty input.")' >> "$ST/cards.jsonl" \
    || fail "the fold review records could not be written"
  own='{"line":"[P2] lib/a.sh:99 `parse()` drops empty input lines."}'
  # shellcheck disable=SC2016 # expanded inside fx_in with the engine loaded
  ISS=$iss FIXOWN=$own NOW=$now fx_in 'd=$T/$CASE; export CONVEYOR_NOW=$NOW
    willcheck c99 "$ISS" > "$d/fold.wc" || exit 11
    willcheck c99 "$ISS" "$FIXOWN" > "$d/fix.wc" || exit 12
    revdetail c2 > "$d/c2.rev" || exit 13'
  [ "$RC" = 0 ] || fail "willcheck fold checks failed (exit $RC): $(cat "$d/run.out")"
  grep -qF 'unfold: conveyor.sh history reviews|excerpts <card>' "$d/fold.wc" \
    || fail "willcheck heading lacks unfold command hint: $(cat "$d/fold.wc")"
  [ "$(wc -m < "$d/fold.wc")" -le 2400 ] \
    || fail "willcheck folded brief exceeds 2,400 chars ($(wc -m < "$d/fold.wc")): $(cat "$d/fold.wc")"
  # c2's in-window review must be r2 (matching revdetail), not r1 after dropping the 40d-old review.
  [ "$(jq -r '.reviews | map(select(.verdict == "NO-GO")) | last | .round' "$d/c2.rev")" = 2 ] \
    || fail "revdetail c2 did not report round 2: $(cat "$d/c2.rev")"
  grep -qxF -- '- lib/a.sh:42 `parse()` drops empty input lines. ×2 (c2 r2)' "$d/fold.wc" \
    || fail "file+symbol equivalent findings did not fold to newest source c2 r2 ×2: $(cat "$d/fold.wc")"
  grep -qxF -- '- lib/a.sh:55 handle rejects blank payload on retry. ×2 (c4 r1)' "$d/fold.wc" \
    || fail "file+test (Proof:) equivalent findings did not fold to newest source c4 r1 ×2: $(cat "$d/fold.wc")"
  grep -qxF -- '- lib/a.sh:91 `readlock()` fails with "missing lock clock" for empty input. ×2 (c6 r1)' "$d/fold.wc" \
    || fail "error+symbol equivalent findings did not fold to newest source c6 r1 ×2: $(cat "$d/fold.wc")"
  ! grep -qF '(c1 r1)' "$d/fold.wc" && ! grep -qF '(c3 r1)' "$d/fold.wc" && ! grep -qF '(c5 r1)' "$d/fold.wc" \
    || fail "older folded sources leaked as separate entries: $(cat "$d/fold.wc")"
  ! grep -qF '(c2 r2)' "$d/fix.wc" && grep -qF '(c4 r1)' "$d/fix.wc" \
    || fail "fix session did not exclude older equivalent of \$own while keeping unrelated findings: $(cat "$d/fix.wc")"
}

# Bug it catches (#3722): over-folding collapsed distinct defects sharing a file/line/function/test, merged different
# R<n> audit findings, folded same quoted errors across different files with no shared symbol or test, or merged two
# findings of one review (in $own or in an older review) that differed only in their line numbers (E1).
t_willchecknofold() {
  local d iss own now
  setup '[]'
  d=$T/$CASE
  now=1782777600
  iss=$(issue 9 2026-01-01 | jq -c '.body = "Update `lib/a.sh` and `lib/b.sh`.\n\n## Done when\n- Keeps state"')
  jq -cn --argjson now "$now" '
    def rv($c; $dt; $fs): {card: $c, issue: 9, step: "review", time: ($now - $dt | todate), result: "NO-GO",
      judge: {accepted: [$fs | to_entries[] | {n: (.key + 1), finding: .value, reason: "real", cost: "none"}]}};
    rv("c1"; 1 * 86400; ["[P2] lib/a.sh:42 `parse()` drops empty input lines. Proof: t_payload fails."]),
    rv("c2"; 2 * 86400; ["[P2] lib/a.sh:42 `parse()` allows path traversal via ../ in filename. Proof: t_payload accepts ../x."]),
    rv("c3"; 3 * 86400; ["R1 [P2] lib/a.sh:77 verify fails."]),
    rv("c4"; 4 * 86400; ["R2 [P2] lib/a.sh:77 verify fails."]),
    rv("c5"; 5 * 86400; ["[P2] lib/a.sh:66 fails with \"bad config value\" during startup."]),
    rv("c6"; 6 * 86400; ["[P2] lib/b.sh:66 fails with \"bad config value\" during startup."]),
    rv("c7"; 7 * 86400; ["[P2] lib/a.sh:10 `y()` skips the lock.", "[P2] lib/a.sh:50 `y()` skips the lock."])' >> "$ST/cards.jsonl" \
    || fail "the nofold review records could not be written"
  own=$'{"line":"[P2] lib/a.sh:10 `x()` skips the lock."}\n{"line":"[P2] lib/a.sh:50 `x()` skips the lock."}'
  # shellcheck disable=SC2016 # expanded inside fx_in with the engine loaded
  ISS=$iss FIXOWN=$own NOW=$now fx_in 'd=$T/$CASE; export CONVEYOR_NOW=$NOW
    WILLCHECK_TOP=8 willcheck c99 "$ISS" "$FIXOWN" > "$d/nofold.wc" || exit 11'
  [ "$RC" = 0 ] || fail "willcheck nofold check failed (exit $RC): $(cat "$d/run.out")"
  [ "$(grep -cE '^- lib/[ab]\.sh:' "$d/nofold.wc")" = 10 ] \
    || fail "distinct or same-review findings were wrongly folded (expected 10): $(cat "$d/nofold.wc")"
  grep -qxF -- '- lib/a.sh:10 `x()` skips the lock.' "$d/nofold.wc" \
    && grep -qxF -- '- lib/a.sh:50 `x()` skips the lock.' "$d/nofold.wc" \
    || fail "fix session own findings differing only in line numbers were folded: $(cat "$d/nofold.wc")"
  grep -qxF -- '- lib/a.sh:10 `y()` skips the lock. (c7 r1)' "$d/nofold.wc" \
    && grep -qxF -- '- lib/a.sh:50 `y()` skips the lock. (c7 r1)' "$d/nofold.wc" \
    || fail "older review findings differing only in line numbers were folded: $(cat "$d/nofold.wc")"
  ! grep -qF '×' "$d/nofold.wc" \
    || fail "distinct or same-review findings got a recurrence count: $(cat "$d/nofold.wc")"
}

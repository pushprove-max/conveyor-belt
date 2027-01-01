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

# Bug it catches: with test.cardSpine set, the builder's rules, the review prompt and the build brief's
# `# What the review will check` said different things; or the text made a
# core path depend on the issue naming it, listed a test-hygiene area glob as core, asked a check of a change the
# bug-card check skips (test
# files with pages no test reads, comments alone on a core path), tied that exception to what the bug-card check finds
# (it finds only JavaScript comments, so a shell comment cleanup lost it), or copied the whole text into the brief,
# where it pushed out the review's findings. With the Spine unset or [], the prompts named the Spine, or the review
# prompt lost the rule on the tests a change needs.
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
  grep -qF 'A core change needs a check that runs it through its real caller.' "$d/off.review" && ! grep -qF '<testneed>' "$d/off.review" \
    || fail "with no Spine the review prompt lacks the rule on the tests a change needs"
  # Both cases compared: the Spine adds its one text and changes nothing else of the rules, the review or the brief.
  s=$(tail -c +"$(($(wc -c < "$d/off.rules") + 3))" "$d/on.rules")
  [ "$(head -c "$(wc -c < "$d/off.rules")" "$d/on.rules")" = "$(cat "$d/off.rules")" ] && [ -n "$s" ] \
    || fail "the Spine changed the card rules other than adding its text: $(diff "$d/off.rules" "$d/on.rules" | head -8)"
  [ "$(cat "$d/on.review")" = "$(m=$(cat "$d/off.review"); printf '%s' "${m/$'win over this, for builder and reviewer.\n'/"win over this, for builder and reviewer. $s"$'\n'}")" ] \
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
  for m in 'A card can change the contents of a file listed in `test.cardSpine` but cannot rename, move or delete it because the Test step reads the list from main.' \
    'or a file under one (engine/core.sh), or a path that a glob of `areas` in `.conveyor/project.json` maps to an area rule file with a line that is exactly `Core: yes` in its first 10 lines (none), whether or not the issue names the path' \
    'A change with no code a caller can run (a change to test files alone, to test files and pages that no test reads, or to comments alone in product files) needs no check, and the follow-up of a finding marked `[cleanup]` needs none'; do
    grep -qF -- "$m" <<<"$s" || fail "the Spine text lacks: $m"
  done
  ! grep -qF '*.test.sh' <<<"$s" || fail "the Spine text lists the test-hygiene area glob *.test.sh as a core path"
}

# Bug it catches: #4813's landing message left out its change to the brief's pointer (SPINEBRIEF), and the follow-up's
# own message could leave it out too. What must stay true: the follow-up's landing message has a `Rule-changed:` line
# with the old and the new words that #4813's commit has. Once it landed, that message is read from main's history.
# Before, the real landing makes it here as for the follow-up: a card with no GitHub issue and its whole trailers file.
t_spinelanding() {
  local root=${SRC%/*} at=3b772e90e277681454fab7586146d0a87c3d97ca old new msg
  # A copy with no such commit in its history (a shallow clone, an export) has no landing message to check.
  git -C "$root" merge-base --is-ancestor "$at" HEAD 2>/dev/null \
    || { echo "spinelanding: not checked, the commit of #4813 is not in this history"; return 0; }
  old=$(git -C "$root" show "$at^:conveyor/lib/spine.sh" | sed -n "s/^SPINEBRIEF='\(.*\)'\$/\1/p")
  new=$(git -C "$root" show "$at:conveyor/lib/spine.sh" | sed -n "s/^SPINEBRIEF='\(.*\)'\$/\1/p")
  [ -n "$old" ] && [ -n "$new" ] && [ "$old" != "$new" ] || fail "#4813's commit shows no change of SPINEBRIEF: '$old' -> '$new'"
  msg=$(git -C "$root" log -1 --format=%B -F --grep="\"$old\" -> \"$new\"" "$at..HEAD") || fail "the history after #4813 could not be read"
  if [ -z "$msg" ]; then
    ckpt ready_to_land
    [ ! -f "$root.trailers" ] || cp "$root.trailers" "$FXWT.trailers" || fail "the card's trailers file could not be copied"
    # shellcheck disable=SC2016 # expanded in fx_in's shell, with the engine loaded
    fx_in 'c=c7 n=0 wt=$FXWT vis=no from="" heldto="" fromk="" vrule=off nyes=0 seen=none ybase="" inh="" yesfrom="" tsess="" pro="[]" last="" waitsec=0 mainsec=0 br="" sprompt=""
      mkdir -p "${TACARDS%/*}" && jq -n "{cards: [{card: \"c7\", title: \"Follow-up\", body: \"Follow-up to #4813\"}]}" > "$TACARDS" || exit 4
      issue=$(testcardissue c7) && msg=$(cardsubject c7 "$issue") || exit 5
      block() { echo "blocked: $4"; }
      rm -f "$wt.ready"; cardready; [ -s "$wt.ready" ] || exit 3
      land c7 0 "$wt" "$(jq -r .msg "$wt.ready")"'
    msg=$(git -C "$R" log -1 --format=%B main)
    [ "$RC" = 0 ] && [[ $msg == *$'\nConveyor card c7' ]] || fail "the follow-up did not land (exit $RC): $msg @@ $(cat "$T/$CASE/run.out")"
  fi
  [[ $(grep '^Rule-changed: ' <<<"$msg") == *"\"$old\" -> \"$new\""* ]] \
    || fail "the follow-up's landing message has no Rule-changed: line with \"$old\" -> \"$new\": $msg"
}

# Bug it catches: the card rules and the review prompt named the Spine as the core's guard while no card ran it (the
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
    ! grep -qF -- "$m" "$d/skip.$f" || fail "with the rule Skip the Test step on, the $f hold the Spine text, which says its tests guard the core"
    ! grep -qF -- "$m" "$d/empty.$f" || fail "with pipelineFiles [], the $f hold the Spine text, which names a core there is none of"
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

# Off must skip the lock and scan for both prompts, even when the issue names a file.
t_willcheckrule() {
  local iss
  setup '[]'
  iss=$(issue 11 2026-01-01 | jq -c '.body = "Update lib/a.sh\n\n## Done when\n- Keeps state"')
  # shellcheck disable=SC2016 # expanded inside fx_in with the engine loaded
  ISS=$iss fx_in 'd=$T/$CASE
    CARDCTL=$(ctl | jq -c "del(.rules.willcheck)") || exit 10
    willcheck c1 "$ISS" > "$d/legacy" && grep -qxF "# What the review will check" "$d/legacy" || exit 11
    locked control rules willcheck=on >/dev/null || exit 12
    unset CARDCTL
    willcheck c1 "$ISS" > "$d/on" && cmp "$d/legacy" "$d/on" || exit 13
    locked control rules willcheck=off >/dev/null || exit 14
    CARDCTL=$(ctl) || exit 15
    locked control rules willcheck=on >/dev/null || exit 16
    flock() { exit 17; }
    for ids in "" "{\"line\":\"fix this\"}"; do
      section=$(willcheck c1 "$ISS" "$ids" times) || exit 18
      willsplit section times
      [ -z "$section" ] && [ "$times" = "{}" ] && [ "$(willtimed "$times" "{}")" = "{}" ] || exit 19
    done
    willcheck c1 "$ISS" > "$d/off" && [ ! -s "$d/off" ]'
  [ "$RC" = 0 ] || fail "willcheck changed the default prompt or scanned while off (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug it catches (#3662): willcheck() omitted REUSECHECK for behavior Done-when items, appended it when no behavior
# item existed, duplicated it for multiple behavior items, or bypassed REVIEWT/reviewrule() by copying REUSECHECK text.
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

# Bug it catches (#3974): filtering findings by path before the rest of shown(), skipping record reads when no file is
# named, or dropping non-review lines before jq changed willcheck()'s output (round numbers across archive and live
# records, ×N folding, order, tail/reason fallback less declined, reused reviews, LIMIT CONFLICT), or read archives
# when the issue names no file.
t_willcheckequiv() {
  local d iss nofile own now
  setup '[]'
  d=$T/$CASE
  now=1782777600
  iss=$(issue 10 2026-01-01 | jq -c '.body = "Update `lib/a.sh` and `lib/b.sh`.\n\n## Done when\n- Keeps state"')
  nofile='{"title":"General cleanup","body":"No paths here.\n\n## Done when\n- Keeps state"}'
  own='{"line":"[P2] lib/z.sh:3 `keep()` drops empty output."}'
  mkdir -p "$ST/archive"
  jq -cn --argjson now "$now" '
    {card: "c0", issue: 10, step: "picked", time: ($now - 40 * 86400 | todate), result: "ok"},
    {card: "c2", issue: 10, step: "review", time: ($now - 35 * 86400 | todate), result: "NO-GO",
      judge: {accepted: [{n: 1, finding: "[P2] lib/a.sh:5 older archived round.", reason: "real", cost: "none"}]}},
    {card: "c1", issue: 10, step: "review", time: ($now - 5 * 86400 | todate), result: "NO-GO",
      judge: {accepted: [{n: 1, finding: "[P2] lib/a.sh:10 `parse()` drops blank lines.", reason: "real", cost: "none"}]}},
    {card: "c3", issue: 10, step: "review", time: ($now - 6 * 86400 | todate), result: "NO-GO",
      judge: {accepted: [{n: 1, finding: "[P2] lib/other.sh:9 unnamed archived finding.", reason: "real", cost: "none"}]}}' \
    | gzip -c > "$ST/archive/cards-2026-05.jsonl.gz" || fail "cards archive could not be written"
  {
    printf '%s\n' '{"card":"c4","issue":10,"step":"blocked","time":"2026-06-25T00:00:00Z","result":"ok"}'
    printf '%s\n' '{"card": "c4", "issue": 10, "step": "review", "time": "2026-06-26T00:00:00Z", "result": "NO-GO", "tail": "[P2] lib/b.sh:14 accepted from tail.\n[P2] lib/b.sh:15 declined from tail.\n[P2] lib/other.sh:8 unnamed from tail.", "judge": {"declined": [{"n": 2, "finding": "[P2] lib/b.sh:15 declined from tail."}]}}'
  } | gzip -c > "$ST/archive/retried-2026-05.jsonl.gz" || fail "retried archive could not be written"
  jq -cn --argjson now "$now" '
    {card: "c5", issue: 10, step: "build", time: ($now - 3 * 86400 | todate), result: "ok"},
    {card: "c5", issue: 10, step: "review", time: ($now - 3 * 86400 | todate), result: "NO-GO",
      judge: {accepted: [
        {n: 1, finding: "[P2] LIMIT CONFLICT: rule line | lib/b.sh:12 -> drops trailing slash.", reason: "real", cost: "none"},
        {n: 2, finding: "[P2] LIMIT CONFLICT: rule line | lib/other.sh:12 -> unnamed conflict.", reason: "real", cost: "none"}]}},
    {card: "c6", issue: 10, step: "review", time: ($now - 3 * 86400 | todate), result: "NO-GO",
      reused: "2026-06-26T00:00:00Z", tail: "[P2] lib/b.sh:99 reused must not appear."}' \
    >> "$ST/retried.jsonl" || fail "live retried records could not be written"
  jq -cn --argjson now "$now" '
    {card: "c2", issue: 10, step: "landed", time: ($now - 2 * 86400 | todate), result: "ok", reason: "saw \"step\":\"review\""},
    {card: "c2", issue: 10, step: "review", time: ($now - 2 * 86400 | todate), result: "NO-GO",
      judge: {accepted: [{n: 1, finding: "[P1] lib/a.sh:42 `parse()` drops blank lines.", reason: "real", cost: "none"}]}},
    {card: "c7", issue: 10, step: "review", time: ($now - 1 * 86400 | todate), result: "NO-GO",
      reason: "[P2] lib/a.sh:21 fallback from reason."}' \
    >> "$ST/cards.jsonl" || fail "live card records could not be written"
  # shellcheck disable=SC2016 # expanded inside fx_in with the engine loaded
  ISS=$iss NOW=$now fx_in 'd=$T/$CASE; export CONVEYOR_NOW=$NOW
    willcheck c99 "$ISS" > "$d/got.wc" || exit 11'
  [ "$RC" = 0 ] || fail "willcheck equiv failed (exit $RC): $(cat "$d/run.out")"
  # Compare byte for byte against the exact output captured from unmodified HEAD before #3974.
  cat > "$d/exp.wc" <<'EOF'
# What the review will check
Done when (D1 first):
- D1 (behavior): wrong results, edge cases, failure paths and callers the change breaks. Trace each changed branch in the diff before you read what the issue says the change does. Trace it with a concrete input. Show a concrete, reachable trigger path for each finding, flag harmful defenses (swallowed errors, dead shims, redundant internal guards) and put unproven hypotheses on an `UNPROVEN:` line.
- reuse: Search the repo for existing equivalents before approving new helpers. A change that writes its own copy of a helper, parser, formatter or fact the project already has, in place of using it, is a P1 harm finding (a style-only copy is a P2 harm finding) that names the canonical file and line and proves it serves the same contract (a thin wrapper that delegates to the canonical implementation is valid).
Accepted findings (30d; unfold: conveyor.sh history reviews|excerpts <card>):
- lib/a.sh:21 fallback from reason. (c7 r1)
- lib/a.sh:42 `parse()` drops blank lines. ×2 (c2 r2)
- lib/b.sh:12 -> drops trailing slash. (c5 r1)
- lib/b.sh:14 accepted from tail. (c4 r1)
EOF
  cmp -s "$d/exp.wc" "$d/got.wc" \
    || fail "willcheck output changed: $(diff -u "$d/exp.wc" "$d/got.wc")"
  # Issue naming no file must read no archive at all (even when an archive is corrupt) and still show $own.
  printf 'not gzip\n' > "$ST/archive/cards-2026-06.jsonl.gz" || fail "corrupt archive could not be written"
  # shellcheck disable=SC2016 # expanded inside fx_in with the engine loaded
  NOFILE=$nofile FIXOWN=$own NOW=$now fx_in 'd=$T/$CASE; export CONVEYOR_NOW=$NOW
    willcheck c99 "$NOFILE" "$FIXOWN" > "$d/nofile.wc" || exit 12'
  [ "$RC" = 0 ] || fail "willcheck read archives for an issue naming no file (exit $RC): $(cat "$d/run.out")"
  grep -qxF -- '- lib/z.sh:3 `keep()` drops empty output.' "$d/nofile.wc" \
    || fail "willcheck dropped \$own when the issue named no file: $(cat "$d/nofile.wc")"
}

# A scan of unrelated reviews makes both calls slow. The full-scan golden stops before the long last finding.
t_willcheckindex() {
  local d own pass
  setup '[]'
  d=$T/$CASE
  mkdir -p "$ST/archive" "$ST/testactions" || fail "cannot prepare review history"
  jq -cn '
    def review($c; $t; $f): {step:"review",card:$c,time:$t,judge:{accepted:[{finding:$f}]}};
    (range(3000) | review("other\(.)"; "2026-06-25T00:00:00Z"; "[P2] lib/other.sh:8 unrelated review.")),
    review("c2"; "2026-05-01T00:00:00Z"; "[P2] lib/b.sh:1 old round."),
    review("c0"; "2026-06-21T00:00:00Z"; "[P2] lib/a.sh:1 " + ("z" * 140)),
    review("c1"; "2026-06-22T00:00:00Z"; "[P2] lib/a.sh:2 loses input."),
    review("c2"; "2026-06-23T00:00:00Z"; "[P2] lib/a.sh:3 loses input.")' \
    | gzip -c > "$ST/archive/cards-2026-06.jsonl.gz" || fail "cannot prepare archived reviews"
  jq -n '{watermarkSha:null,lastScanId:null,lastScanAt:null,patterns:[
    {id:"p1",status:"proposed",severity:"P2",target:"lib/a.sh",area:null,summary:"Check empty input."}]}' \
    > "$ST/testactions/patterns.json" || fail "cannot prepare active pattern"
  own=$(jq -cn 'range(1;15) | {line:("[P1] lib/z.sh:\(.) " + ("x" * 140))}') || fail "cannot build fix lines"
  {
    echo '# What the review will check'
    echo 'This review, active patterns, then accepted findings (30d; unfold: conveyor.sh history reviews|excerpts <card>):'
    jq -r '.line | sub("^\\[P1\\]"; "-")' <<<"$own"
    echo '- Pattern [p1]: Check empty input.'
    echo '- lib/a.sh:3 loses input. ×2 (c2 r2)'
  } > "$d/legacy"
  # shellcheck disable=SC2016 # expanded inside fx_in with the engine loaded
  FIXOWN=$own fx_in 'd=$T/$CASE; export CONVEYOR_NOW=1782777600
    for pass in cold warm; do
      start=${EPOCHREALTIME//[!0-9]/}
      willcheck c99 "{\"title\":\"lib/a.sh\",\"body\":\"\"}" "$FIXOWN" > "$d/$pass" || exit 11
      elapsed=$((${EPOCHREALTIME//[!0-9]/} - start))
      echo "$pass $elapsed us"
      [ "$elapsed" -lt 1000000 ] || exit 12
    done'
  [ "$RC" = 0 ] || fail "indexed willcheck failed or took a second: $(cat "$d/run.out")"
  for pass in cold warm; do
    cmp -s "$d/legacy" "$d/$pass" || fail "$pass output differs from full scan: $(diff -u "$d/legacy" "$d/$pass")"
  done
}

# Bug it catches (#3974): running the full text analysis (healskeys) on findings for files the card does not name, or
# swallowing archive read errors behind the review-line prefilter (grep).
t_willcheckskip() {
  local d iss now
  setup '[]'
  d=$T/$CASE
  now=1782777600
  iss=$(issue 11 2026-01-01 | jq -c '.body = "Update `lib/a.sh`.\n\n## Done when\n- Keeps state"')
  mkdir -p "$ST/archive"
  jq -cn --argjson now "$now" '
    {card: "c1", issue: 11, step: "review", time: ($now - 1 * 86400 | todate), result: "NO-GO",
      judge: {accepted: [
        {n: 1, finding: "[P2] lib/other.sh:9 UNNAMED_ANALYSED finding on other file.", reason: "real", cost: "none"},
        {n: 2, finding: "[P2] lib/a.sh:7 kept named finding.", reason: "real", cost: "none"}]}}' \
    >> "$ST/cards.jsonl" || fail "review records could not be written"
  # Wrap healskeys with halt_error (not caught by try/catch) so any full analysis of an unnamed-file finding fails.
  # shellcheck disable=SC2016 # expanded inside fx_in with the engine loaded
  ISS=$iss NOW=$now fx_in 'd=$T/$CASE; export CONVEYOR_NOW=$NOW
    HEALSKEYS="${HEALSKEYS/def healskeys: exk |/def healskeys: if contains(\"UNNAMED_ANALYSED\") then (\"healskeys-ran-on-unnamed\\n\" | halt_error(99)) else exk end |}"
    willcheck c99 "$ISS" > "$d/skip.wc" 2> "$d/skip.err" || exit 11'
  [ "$RC" = 0 ] || fail "willcheck ran full analysis on an unnamed-file finding (exit $RC): $(cat "$d/skip.err" "$d/run.out")"
  grep -qxF -- '- lib/a.sh:7 kept named finding. (c1 r1)' "$d/skip.wc" \
    && ! grep -qF 'lib/other.sh' "$d/skip.wc" \
    || fail "willcheck skip output wrong: $(cat "$d/skip.wc")"
  # Prove the sentinel fires when healskeys actually runs (named file).
  jq -cn --argjson now "$now" '
    {card: "c2", issue: 11, step: "review", time: ($now - 1 * 86400 | todate), result: "NO-GO",
      judge: {accepted: [{n: 1, finding: "[P2] lib/a.sh:8 UNNAMED_ANALYSED named sentinel.", reason: "real", cost: "none"}]}}' \
    >> "$ST/cards.jsonl" || fail "sentinel record could not be written"
  # shellcheck disable=SC2016 # expanded inside fx_in with the engine loaded
  ISS=$iss NOW=$now fx_in 'd=$T/$CASE; export CONVEYOR_NOW=$NOW
    HEALSKEYS="${HEALSKEYS/def healskeys: exk |/def healskeys: if contains(\"UNNAMED_ANALYSED\") then (\"healskeys-ran-on-unnamed\\n\" | halt_error(99)) else exk end |}"
    willcheck c99 "$ISS" > "$d/probe.wc" 2> "$d/probe.err"'
  [ "$RC" != 0 ] && grep -qF 'healskeys-ran-on-unnamed' "$d/probe.err" \
    || fail "healskeys sentinel did not fire on a named-file finding (exit $RC): $(cat "$d/probe.err")"
  # Corrupt cards and retried archives must still fail willcheck() when the issue names a file.
  printf 'not gzip\n' > "$ST/archive/cards-2026-06.jsonl.gz" || fail "corrupt cards archive could not be written"
  # shellcheck disable=SC2016 # expanded inside fx_in with the engine loaded
  ISS=$iss NOW=$now fx_in 'd=$T/$CASE; export CONVEYOR_NOW=$NOW
    willcheck c99 "$ISS" > "$d/badc.wc" 2> "$d/badc.err"'
  [ "$RC" != 0 ] && grep -qF 'willcheck: the card records could not be read' "$d/badc.err" \
    || fail "willcheck did not fail on corrupt cards archive (exit $RC): $(cat "$d/badc.err")"
  rm -f "$ST/archive/cards-2026-06.jsonl.gz"
  printf 'not gzip\n' > "$ST/archive/retried-2026-06.jsonl.gz" || fail "corrupt retried archive could not be written"
  # shellcheck disable=SC2016 # expanded inside fx_in with the engine loaded
  ISS=$iss NOW=$now fx_in 'd=$T/$CASE; export CONVEYOR_NOW=$NOW
    willcheck c99 "$ISS" > "$d/badr.wc" 2> "$d/badr.err"'
  [ "$RC" != 0 ] && grep -qF 'willcheck: the card records could not be read' "$d/badr.err" \
    || fail "willcheck did not fail on corrupt retried archive (exit $RC): $(cat "$d/badr.err")"
}

#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases (#3009): setup's Card Spine question, --spine yes|no|later, and the first list it proposes on yes
# (setup(), setupspine(), lib/setup.sh; spinepropose(), lib/spine.sh), written by `tests spine add`; and doctor's line
# after later (spinedoctor()); and the cost setup names with its test map question (mapcost()). The helpers are doctor.test.sh's and setup.test.sh's (sample). A case that checks only
# what setup asks stops at its exit 2, before it installs anything.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/doctor.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# The answers of a new project's setup but the Spine's.
SPINEARGS=(--fast-lane no --research-lane no --owner Dana --product src/ --test t --survey no --pin)
# The sample on its default branch, trunk (`tests spine add` takes only a file in a commit of it), with the test files
# t01.test.sh to t<n>.test.sh beside its a.test.sh. With <history> set, t<i> is changed in i commits; else all are in one.
spinesample() { # <n> [history]
  local i k f c=1; sample; X=$D/conveyor/conveyor.sh
  [ -z "${2:-}" ] || c=$1
  git -C "$S" checkout -q -b trunk || fail "the sample's trunk was not made"
  # Commit k changes t<k> and each one after it, so t<i> is in i commits.
  for ((k = 1; k <= c; k++)); do
    for ((i = (c > 1 ? k : 1); i <= $1; i++)); do printf -v f 't%02d.test.sh' "$i"; echo "true # $k" > "$S/$f"; done
    git -C "$S" add -A && git -C "$S" -c user.name=t -c user.email=t${AT}example.com commit -q -m "tests $k" || fail "the test files were not committed"
  done
}
# setup run in the sample with SPINEARGS and <arg>..., its output in OUT and its exit in RC.
spinesetup() { RC=0; OUT=$(cd "$S" && bash "$X" setup "${SPINEARGS[@]}" "$@" 2>&1) || RC=$?; }

# A new pack used to pin a stale research model and fail when the lane was made.
t_setupresearch() {
  local defaults model reported
  sample
  local ST=$S/conveyor/state
  mkdir -p "$ST" && clireport || fail "research model report"
  reported=$(jq -er '.clis.claude[0]' "$ST/clis.json") || fail "no Claude model reported"
  X=$D/conveyor/conveyor.sh
  defaults=$D/conveyor/lib/control-defaults.json
  jq '.defaults.research = {model:"removed", effort:"high"}' "$defaults" > "$defaults.new" && mv "$defaults.new" "$defaults" || fail "research fixture"
  spinesetup --spine no
  [ "$RC" = 0 ] || fail "research setup exited $RC: $OUT"
  model=$(jq -er '.lanes.research | select(.effort == "high") | .model' "$S/.conveyor/project.json") || fail "lost the research effort"
  [[ $model != removed && $model == "$reported" && $OUT == *"removed is not in force; $model is used"* ]] || fail "wrong research model $model: $OUT"
  jq -e '.defaults.research.model == "removed"' "$defaults" >/dev/null || fail "setup overwrote the research default"
}

# Bugs caught: on yes, setup proposed no list, or one of files with no failure on record, or not the fastest first (a
# file with no time after the ones with one), or more than 8; the list the owner confirmed did not reach the pack; it
# did not say whether the rule Run the Test step is on. Then, with a Spine set, setup asked the question again.
t_setupspineruns() {
  local i want=(t09.test.sh t10.test.sh t08.test.sh t07.test.sh t06.test.sh t04.test.sh t03.test.sh t02.test.sh) a=()
  spinesample 12
  # t01 to t09 failed in the first run, t<i> in 10 - i s, t05 with no time; t10 passed in 0.5 s and failed in 1.5 s
  # (median 1); t11 and t12, the fastest, never failed.
  mkdir -p "$S/conveyor/state" && jq -cn '{time: "2026-11-01T00:00:00Z", how: "full", sha: "abc", files: ([range(1; 10) | {key: "t0\(.).test.sh",
      value: {result: "fail", sec: (if . == 5 then null else 10 - . end)}}] | from_entries) + {"t10.test.sh": {result: "ok", sec: 0.5},
      "t11.test.sh": {result: "ok", sec: 0.1}, "t12.test.sh": {result: "ok", sec: 0.1}}},
    {time: "2026-11-02T00:00:00Z", how: "full", sha: "abd", files: {"t10.test.sh": {result: "fail", sec: 1.5}}}' > "$S/conveyor/state/suiteruns.jsonl" \
    || fail "the record of suite runs was not written"
  spinesetup --spine yes
  [ "$RC" = 2 ] || fail "setup --spine yes with no list did not ask for one (exit $RC): $OUT"
  grep -qF "setup proposes the 8 fastest test files with a failure on record: $(printf '%s, ' "${want[@]}" | sed 's/, $//');" <<<"$OUT" \
    || fail "setup did not propose the 8 fastest files with a failure on record: $OUT"
  for i in "${want[@]}"; do a+=(--spine-files "$i"); done
  spinesetup --spine yes "${a[@]}"
  [ "$RC" = 0 ] || fail "setup with the confirmed list exited $RC: $OUT"
  [ "$(jq -c '.test.cardSpine' "$S/.conveyor/project.json")" = "$(jq -cn '$ARGS.positional' --args "${want[@]}")" ] \
    || fail "the pack's Spine is not the confirmed list: $(jq -c '.test.cardSpine' "$S/.conveyor/project.json")"
  grep -qx "conveyor: a card runs the Card Spine while the rule Run the Test step is on, and it is on" <<<"$OUT" \
    || fail "setup did not say the rule Run the Test step is on: $OUT"
  RC=0; OUT=$(cd "$S" && bash "$X" setup --owner Dana 2>&1) || RC=$?
  [ "$RC" = 2 ] && grep -q -- '--fast-lane' <<<"$OUT" && ! grep -q -- '--spine' <<<"$OUT" || fail "setup asked the Spine question of a project with a Spine (exit $RC): $OUT"
}
# Bugs caught: setup did not ask the question; with no run on record it proposed nothing, or not the files git's
# history changed most often, most first, at most 8.
t_setupspinegit() {
  spinesample 10 history
  spinesetup
  [ "$RC" = 2 ] && grep -qF -- '--spine <yes, no or later: Run a short list of core tests on each card (the Card Spine), and every test at a release?>' <<<"$OUT" \
    || fail "setup did not ask the Spine question (exit $RC): $OUT"
  spinesetup --spine yes
  [ "$RC" = 2 ] && grep -qF "setup proposes the 8 test files changed most often in git in the last 90 days: t10.test.sh, t09.test.sh, t08.test.sh, t07.test.sh, t06.test.sh, t05.test.sh, t04.test.sh, t03.test.sh;" <<<"$OUT" \
    || fail "setup did not propose the 8 files git changed most often (exit $RC): $OUT"
}
# Bug caught: setup proposed a runner of the whole suite (test.wholeCommands) that a tests pattern matches, which
# `tests spine add` then refuses as no test file: spinepropose() read the test files with no runner list.
t_setupspinerunner() {
  spinesample 3 history
  # The first run writes the pack, with no Spine, so the second asks the question again.
  spinesetup --spine later
  [ "$RC" = 0 ] || fail "setup --spine later exited $RC: $OUT"
  jq '.test.wholeCommands = ["t03.test.sh"]' "$S/.conveyor/project.json" > "$T/$CASE/p" && mv "$T/$CASE/p" "$S/.conveyor/project.json" || fail "test.wholeCommands was not set"
  spinesetup --spine yes
  [ "$RC" = 2 ] && grep -qF "setup proposes the 3 test files changed most often in git in the last 90 days: t02.test.sh, a.test.sh, t01.test.sh;" <<<"$OUT" \
    || fail "setup did not propose the test files less the runner t03.test.sh (exit $RC): $OUT"
}
# Bug caught: on a first run (no pack yet), setup proposed the file --test runs, as it did not pass --test to
# spinepropose(); t_setupspinerunner writes the pack first, so it runs only the pack's runner list.
t_setupspinerunfirst() {
  spinesample 3 history
  spinesetup --test 'bash t03.test.sh' --spine yes
  [ "$RC" = 2 ] && grep -qF "setup proposes the 3 test files changed most often in git in the last 90 days: t02.test.sh, a.test.sh, t01.test.sh;" <<<"$OUT" \
    || fail "setup's first run did not propose the test files less the runner t03.test.sh that --test runs (exit $RC): $OUT"
}
# Bug caught: on a first run whose --test runs the only test file, setup proposed no list, so it skipped setupspine()
# and dropped --spine yes --spine-files <that runner> with no message; `tests spine add` must refuse it, and setup say so.
t_setupspinerunonly() {
  sample; X=$D/conveyor/conveyor.sh
  spinesetup --test 'bash a.test.sh' --spine yes --spine-files a.test.sh
  [ "$RC" != 0 ] && grep -qx 'conveyor: the Card Spine was not written' <<<"$OUT" \
    && ! jq -e '.test | has("cardSpine")' "$S/.conveyor/project.json" >/dev/null 2>&1 \
    || fail "setup with the runner a.test.sh as its Spine list did not refuse it (exit $RC): $OUT"
}
# Bugs caught: no or later wrote a Spine; after later doctor did not point to tests spine, or would say it again.
t_setupspinenolater() {
  spinesample 2
  spinesetup --spine no
  [ "$RC" = 0 ] && ! jq -e '.test | has("cardSpine")' "$S/.conveyor/project.json" >/dev/null || fail "setup --spine no exited $RC or wrote a Spine: $OUT"
  spinesetup --spine later
  [ "$RC" = 0 ] && ! jq -e '.test | has("cardSpine")' "$S/.conveyor/project.json" >/dev/null || fail "setup --spine later exited $RC or wrote a Spine: $OUT"
  OUT=$(cd "$S" && bash "$X" doctor 2>&1)
  grep -qx 'note: No Card Spine is set: see tests spine' <<<"$OUT" || fail "doctor after later did not point to tests spine: $OUT"
  [ ! -e "$S/conveyor/state/spine-later" ] || fail "doctor kept the mark of later, so it says the line again"
}
# Bug caught: with tracked tests, no run on record and no change in git in the last 90 days, setup proposes no list,
# yet it asked to confirm the list and /conveyor-belt:setup offered "Use this list", which adds no --spine-files: setup
# exited 2 with the same question again. Setup must ask the owner to type the files, and setup.md must offer no list
# to use then (a text check: Claude Code reads the command's steps, which no case can run).
t_setupspinenone() {
  GIT_COMMITTER_DATE='2020-01-01T00:00:00Z' GIT_AUTHOR_DATE='2020-01-01T00:00:00Z' spinesample 2
  spinesetup --spine yes
  [ "$RC" = 2 ] && grep -qF 'setup proposes no list, as no test file has a failure on record or a change in git in the last 90 days; type the list)' <<<"$OUT" \
    || fail "setup with no list to propose did not ask for the list to be typed (exit $RC): $OUT"
  ! grep -q 'confirm the list' <<<"$OUT" || fail "setup asked to confirm a list it did not propose: $OUT"
  local guide; guide=$(tr -s ' \n' '  ' < "$SRC/../commands/setup.md")
  grep -qF 'When setup proposes no list, do not offer Use this list: ask the user to type the test files of the first Card Spine.' <<<"$guide" \
    || fail "commands/setup.md does not leave out Use this list and ask for the files to be typed when setup proposes no list"
}
# Step 5 left the commit to the user. The slash command is a prompt with no executable caller in the test runner.
t_setupagentcommit() {
  local step
  step=$(sed -n '/^5\. /,/^6\. /p' "$SRC/../commands/setup.md" | tr -s ' \n' '  ')
  [[ $step == *'AskUserQuestion'*'Commit CLAUDE.md / AGENTS.md on <default branch> now?'*'yes / no'* &&
     $step == *'On no, stage and commit nothing.'*'On yes,'*'run `git -C <that folder> add'* &&
     $step == *'&& git -C <that folder> commit -m'*' -- CLAUDE.md AGENTS.md'* &&
     $step != *'Do not run it yourself'* ]] || fail "setup must ask before committing only the instruction files it wrote"
}
# Bug caught: setup asked the Spine question of a project with no test file.
t_setupspinenotests() {
  sample; X=$D/conveyor/conveyor.sh
  git -C "$S" rm -q a.test.sh && git -C "$S" -c user.name=t -c user.email=t${AT}example.com commit -q -m "no tests" || fail "a.test.sh was not taken out"
  RC=0; OUT=$(cd "$S" && bash "$X" setup --owner Dana --product src/ --test t --pin 2>&1) || RC=$?
  [ "$RC" = 2 ] && grep -q -- '--fast-lane' <<<"$OUT" && ! grep -q -- '--spine' <<<"$OUT" || fail "setup asked the Spine question of a project with no test file (exit $RC): $OUT"
}
# Bug caught: the description of /conveyor-belt:setup offered "a first test-speed survey if wanted", which setup files
# only with --survey yes, and did not name the Spine question. A text check: the description is read by Claude Code's
# command list, which no case can run.
t_setupspinedesc() {
  local d; d=$(sed -n 's/^description: //p' "$SRC/../commands/setup.md")
  [ -n "$d" ] || fail "commands/setup.md has no description line"
  ! grep -q 'survey if wanted' <<<"$d" || fail "the description still offers a survey if wanted: $d"
  grep -q 'Card Spine' <<<"$d" || fail "the description does not name the Card Spine question: $d"
}
# Bug caught: the cost setup names with its test map question (mapcost(), mapsuitesec(), lib/testmap.sh) read the
# newest line of suiteruns.jsonl with files, also one with wall null: after a whole-suite run of 3 + 1 s, a run by hand
# of one file with no times made it say no whole-suite run is recorded.
t_setupmapcost() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'printf "%s\n" "{\"time\": \"2026-11-09T00:00:00Z\", \"wall\": 40, \"files\": {\"t/a.test.sh\": {\"sec\": 3}, \"t/b.test.sh\": {\"sec\": 1}}}" \
      "{\"time\": \"2026-11-10T00:00:00Z\", \"how\": \"hand\", \"wall\": null, \"files\": {\"t/b.test.sh\": {\"result\": \"ok\", \"sec\": null}}}" \
      > "${STATE%/*}/suiteruns.jsonl" && mapcost'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = 'It takes about 4s or more: the last whole-suite run took 4s.' ] \
    || fail "mapcost did not name the whole-suite run's 4 s (rc $RC): $(cat "$T/$CASE/run.out")"
}
# Self-heals entry hf20a3baef70c. Bug it catches: desktopbundle() (`setup desktop`) still wrote "Conveyor /units" as
# display_name (and "/units" in user_config.checkout.description) in manifest.json instead of /pulse.
t_setupdesktop() {
  setup '[]'
  local mf
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in '. "$HERE/lib/setup.sh" && p_darwin() { return 1; } && desktopbundle'
  [ "$RC" = 0 ] && [ -f "$ST/desktop/conveyor-units.mcpb" ] || fail "desktopbundle failed (rc $RC): $(cat "$T/$CASE/run.out")"
  mf=$(python3 -c 'import sys, zipfile
with zipfile.ZipFile(sys.argv[1]) as z:
    names = z.namelist()
    assert "units-feed-dir.sh" in names and "units.tsx" not in names, names
    print(z.read("manifest.json").decode())' "$ST/desktop/conveyor-units.mcpb") \
    || fail "desktopbundle conveyor-units.mcpb missing units-feed-dir.sh, still had units.tsx, or had unreadable manifest.json"
  jq -e '.display_name == "Conveyor /pulse" and (.user_config.checkout.description | contains("/pulse")) and (.user_config.checkout.description | contains("/units") | not)' <<<"$mf" > /dev/null \
    || fail "desktopbundle manifest.json did not name /pulse or still named /units: $mf"
}
# Bug caught (#3773): conveyor.sh setup --foreman run alone on an already-configured project prompted for --fast-lane,
# --research-lane and --spine and exited 2 instead of running foreman.sh setup; with no pack it must exit 2 and write none.
t_setupforemanalone() {
  local settings
  doctordone
  settings=$S/conveyor/state/foreman/settings.json
  ! jq -e '.test.cardSpine or .fastLane or .researchLane' "$S/.conveyor/project.json" >/dev/null 2>&1 \
    || fail "fixture pack unexpectedly has cardSpine, fastLane or researchLane"
  rm -f "$settings"
  # doctormake omits hooks/ from the fixture code copy; link it so foreman.sh setup can install opencode-foreman.js.
  [ -e "$D/hooks" ] || ln -s "$SRC/../hooks" "$D/hooks" || fail "hooks dir was not linked into fixture"
  # lib.sh makes the shared CODEX_HOME read-only; give foreman.sh setup a case-local folder for interactive hooks.
  RC=0; OUT=$(cd "$S" && CODEX_HOME=$T/$CASE/codex-home CONVEYOR_AGY_HOOKS=$T/$CASE/agy-hooks.json \
    CONVEYOR_OPENCODE_PLUGINS=$T/$CASE/oc-plugins bash "$X" setup --foreman 2>&1) || RC=$?
  [ "$RC" = 0 ] || fail "setup --foreman exited $RC on configured project: $OUT"
  [ -f "$settings" ] && jq -e '.env.CONVEYOR_FOREMAN == "1"' "$settings" >/dev/null \
    || fail "setup --foreman did not write valid $settings: $OUT"
  ! grep -qE -- '--fast-lane|--research-lane|--spine' <<<"$OUT" \
    || fail "setup --foreman prompted for whole-project flags: $OUT"
  rm -f "$S/.conveyor/project.json" "$settings"
  RC=0; OUT=$(cd "$S" && CODEX_HOME=$T/$CASE/codex-home CONVEYOR_AGY_HOOKS=$T/$CASE/agy-hooks.json \
    CONVEYOR_OPENCODE_PLUGINS=$T/$CASE/oc-plugins bash "$X" setup --foreman 2>&1) || RC=$?
  [ "$RC" = 2 ] && [ ! -e "$settings" ] && grep -q '/conveyor-belt:setup' <<<"$OUT" \
    || fail "setup --foreman without a pack did not exit 2 cleanly (rc $RC): $OUT"
}

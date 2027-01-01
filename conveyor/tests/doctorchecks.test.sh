#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: doctor's checks of the pin, the Board's virtualenv, gh, the host file, the pack and the tools. Its own
# file, to keep setup.test.sh under the 600 lines a case file may have. Read-only doctor cases (doctor_ro) share the
# immutable code repo (stripped of dashboard.sh), read-only pin install, claude config and terms built once by
# doctormake (helpers/doctor.sh) while copying only the case's writable sample, gh stubs and host file; un-setup cases
# (doctor_sample) share that code repo without copying coderepo or running dashboard/Serena probes; t_doctorclimb uses
# doctor_ro with a private XDG_DATA_HOME (empty versions folder, no board-venv) under $T/$CASE. Targeted function checks
# (t_doctoraskempty, t_doctorspinecore, t_doctorreleasetier, t_doctordeadloop) run on setup '[]' through Zygote
# fx_in/loop. Doctor runs that guard full doctor exit and wiring stay: doctorversion, doctorclimb, doctorvenvnopip,
# doctorsnap, doctornopack, doctortools, doctornojq, doctorold, doctoraskerror, doctorspine, doctoropencode,
# doctorbuildcustom.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/doctor.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/setup.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/fakebrew.sh"

# Read-only source/pin doctor fixture: shares immutable code/, data/, claude/, origin.git and terms from $DOCTORTPL,
# copying only the case's writable sample, gh stubs and host.json (no full-tree copy, tree-wide grep/sed or chmod on
# shared data).
doctor_ro() {
  local e
  doctortpl; sampleenv
  export XDG_DATA_HOME=$DOCTORTPL/data CLAUDE_CONFIG_DIR=$DOCTORTPL/claude
  mkdir -p "$XDG_CONFIG_HOME/conveyor" && cp -a "$DOCTORTPL/sample" "$S" && cp -a "$DOCTORTPL/gh" "$G" \
    || fail "the set-up sample was not copied"
  e=$(printf '%s' "$DOCTORTPL/sample" | sed 's/[][\.*^$#]/\\&/g')
  sed "s#$e#$S#g" "$DOCTORTPL/config/conveyor/host.json" > "$XDG_CONFIG_HOME/conveyor/host.json" || fail "the host file was not written"
  termsock || fail "the conveyor-term socket fixture was not made"
  doctorpath "$DOCTORTPL/code"
}

# One tracked manifest is not a plugin. The warning must not fail doctor or persist once either remedy is in place.
# First check runs full doctor to verify exit 0 and wiring; both remedies run relversionwarn directly in one Zygote shell.
t_doctorversion() {
  local X out p; doctor_ro
  p=$S/.claude-plugin
  mkdir -p "$p" && echo '{}' > "$p/plugin.json" && echo '{}' > "$p/marketplace.json" \
    && git -C "$S" add .claude-plugin/plugin.json || fail "could not track the first manifest"
  out=$(cd "$S" && bash "$X" doctor) || fail "doctor failed with no version command: $out"
  grep -q '^warning: .*conveyor.sh release.*version files unchanged.*release.versionCommand in .conveyor/project.json' <<<"$out" || fail "doctor missed the warning: $out"
  XDG_CONFIG_HOME=$T/$CASE/nohost R=$S fx_in '
    . "$HERE/lib/relversion.sh" || exit 9
    git -C "$MAIN" add .claude-plugin/marketplace.json || exit 11
    relversionwarn > "$T/$CASE/v1" 2>&1 || exit 12
    git -C "$MAIN" rm -q --cached .claude-plugin/marketplace.json \
      && jq ".release.versionCommand = \"true\"" "$PACK" > "$T/$CASE/p" && mv "$T/$CASE/p" "$PACK" || exit 13
    relversionwarn > "$T/$CASE/v2" 2>&1 || exit 14
  '
  [ "$RC" = 0 ] || fail "relversionwarn remedy checks failed (exit $RC): $(cat "$T/$CASE/run.out" "$T/$CASE/v1" "$T/$CASE/v2" 2>/dev/null)"
  out=$(cat "$T/$CASE/v1")
  [ -z "$out" ] || fail "doctor warned for a plugin: $out"
  out=$(cat "$T/$CASE/v2")
  [ -z "$out" ] || fail "doctor warned with a version command: $out"
}

# A pin that is not a full commit id can climb out of the versions folder: doctor never offers a folder it names for
# removal, here one that exists outside it. Its doctor run is also of bug #17: on Debian or Ubuntu with no python3-venv,
# setup cannot make the Board's virtualenv, and doctor's fix, "run setup", failed the same way: with no virtualenv, the
# fix names python3-venv. And of a host file that does not read: doctor names it and goes on to the checks after it
# (the install's, here of the climbing pin; a private repo, as setup's public read would else ask for a terms file).
# Uses doctor_ro with a private XDG_DATA_HOME (empty versions folder, no board-venv) under $T/$CASE.
t_doctorclimb() {
  local X out rc; doctor_ro
  export XDG_DATA_HOME=$T/$CASE/data
  mkdir -p "$XDG_DATA_HOME/conveyor/versions" || fail "private versions folder was not made"
  echo '[' > "$XDG_CONFIG_HOME/conveyor/host.json"
  echo PRIVATE > "$G/visibility"; rm -f "$S/conveyor/state/privacy-visibility.json" # setup's public read is kept for an hour
  mkdir -p "$T/$CASE/outside"; cp "$S/.conveyor/project.json" "$T/$CASE/pin"
  jq --arg c "../../../../../../../../../../../../../..$T/$CASE/outside" '.plugin.commit = $c' "$T/$CASE/pin" > "$S/.conveyor/project.json"
  out=$(cd "$S" && bash "$X" doctor 2>&1); rc=$?; mv "$T/$CASE/pin" "$S/.conveyor/project.json"
  [ -d "$T/$CASE/outside" ] && ! grep -q 'rm -\|remove it' <<<"$out" || fail "doctor offered to remove a folder outside the versions folder: $out"
  [ "$rc" != 0 ] || fail "doctor passed with no Board virtualenv, a host file that does not read and a climbing pin: $out"
  grep -qxF "missing: the Board's virtualenv $XDG_DATA_HOME/conveyor/board-venv; fix: run /conveyor-belt:setup, which makes it (on Debian or Ubuntu, first install python3-venv: sudo apt install python3-venv)" <<<"$out" \
    && ! grep -q 'for the Board, in its virtualenv' <<<"$out" || fail "doctor's fix for a missing Board virtualenv does not name python3-venv: $out"
  grep -q '^missing: a readable host file .*; fix: make it a JSON object' <<<"$out" && grep -q '^missing: the install' <<<"$out" || fail "doctor stopped at, or passed, a host file that does not read: $out"
}
# Bug caught (#20): with no python3-venv, python3 -m venv makes bin/python3 and then fails in ensurepip; doctor took
# that virtualenv for made and said only to run setup again, and setup's rerun did not make it again.
t_doctorvenvnopip() {
  local X out py; doctor_sample
  py=$(type -P python3) || fail "no python3 on PATH"
  echo pip > "$G/nopkg" # the virtualenv's python3 has no pip
  # python3 as on Debian with no python3-venv: venv records its arguments and fails.
  printf '#!/usr/bin/env bash\n[ "$1 $2" != "-m venv" ] || { echo "$*" >> "%s/venv"; exit 1; }\nexec "%s" "$@"\n' "$G" "$py" > "$G/python3" && chmod +x "$G/python3"
  ! (cd "$S" && bash "$X" setup --fast-lane no --research-lane no --owner Dana --product src/ --test t --spine no --survey no --pin >/dev/null 2>&1) || fail "setup passed with a virtualenv with no pip"
  grep -qxF -- "-m venv --clear $XDG_DATA_HOME/conveyor/board-venv" "$G/venv" || fail "setup did not make again a virtualenv with no pip: $(cat "$G/venv" 2>&1)"
  out=$(cd "$S" && bash "$X" doctor 2>&1) && fail "doctor passed with a virtualenv with no pip: $out"
  grep -qxF "missing: the Board's virtualenv $XDG_DATA_HOME/conveyor/board-venv; fix: run /conveyor-belt:setup, which makes it (on Debian or Ubuntu, first install python3-venv: sudo apt install python3-venv)" <<<"$out" \
    && ! grep -q 'for the Board, in its virtualenv' <<<"$out" || fail "doctor's fix for a virtualenv with no pip does not name python3-venv: $out"
  # With no setup run before this one, doctor's failure is the virtualenv's only when nothing else is missing.
  [ "$(grep -c '^missing: ' <<<"$out")" = 1 ] || fail "doctor's failure is not the virtualenv's alone: $out"
}
# A snapshot folder that says gh is signed in is no word on this machine's gh (signed out here).
# Its doctor run also has a Board that answers but fails the certificate check (curl exit 35, as macOS's curl gives
# for a LibreSSL certificate with explicit curve parameters). Bug caught (#183): doctor said it was not running.
t_doctorsnap() {
  local X out; doctor_sample; : > "$G/out"
  mkdir -p "$T/$CASE/snap" "$T/$CASE/badcert"; echo true > "$T/$CASE/snap/gh"; printf '#!/bin/sh\nexit 35\n' > "$T/$CASE/badcert/curl"; chmod +x "$T/$CASE/badcert/curl"
  out=$(cd "$S" && CONVEYOR_GITHUB=$T/$CASE/snap PATH=$T/$CASE/badcert:$PATH bash "$X" doctor 2>&1)
  grep -qx 'missing: gh signed in; fix: run /conveyor-belt:setup, which starts gh auth login' <<<"$out" || fail "doctor took a snapshot's word that gh is signed in: $out"
  grep -qxF "warning: something answers on https://localhost:8790/ but fails the check of the Board's certificate (curl exit 35); fix: run conveyor.sh board in the project's checkout, which replaces a certificate that does not name its curve and restarts the Board" <<<"$out" \
    || fail "doctor did not name the Board's certificate problem and its fix: $out"
}
t_doctornopack() {
  local X out; doctor_sample
  out=$(cd "$S" && bash "$X" doctor 2>&1)
  grep -q "^missing: the pack $S/.conveyor/project.json; fix: run /conveyor-belt:setup" <<<"$out" || fail "doctor with no pack: $out"
}
# jq, git and gh not on PATH: each is named, and the project's checks are named as not checked; so is a valid host file.
# Bug caught: with the jq builtin loaded (tools/sh-accel/load.sh, the runner's BASH_ENV), `command -v jq` held with no
# jq on PATH, so doctor read the host file with jq and named it unreadable, with a fix, not as not checked.
t_doctortools() {
  local X out; doctor_sample
  echo '{}' > "$XDG_CONFIG_HOME/conveyor/host.json"; out=$(cd "$S" && CONVEYOR_MAIN=$S PATH=$(without jq git gh) bash "$X" doctor 2>&1) && fail "doctor passed with no jq, git or gh: $out"
  grep -q '^missing: jq 1.8 or newer (none on PATH); fix: run conveyor setup, which installs it' <<<"$out" \
    && grep -q '^missing: git (none on PATH); fix: run conveyor setup' <<<"$out" && grep -q '^missing: gh, the GitHub CLI (none on PATH); fix: run conveyor setup' <<<"$out" \
    && grep -q '^not checked: the pack' <<<"$out" && grep -q '^not checked: the host file' <<<"$out" && ! grep -q 'host file.*fix' <<<"$out" \
    || fail "doctor with no jq, git or gh: $out"
}
# jq alone not on PATH, git there. Bugs caught: the pack check, read with jq, ran when git alone was found (it named
# the pack missing); and the optional checks read with jq (the lean settings, auto-update, the loops) ran with
# no jq, so each printed a line read from nothing ("ok: one Conveyor loop ...") in
# place of no line. A loop stands in, a bash running a file named conveyor.sh with serve on the case's host file (as
# doctorloops finds one by its process, with no jq), so the loops check has a line to print when it runs.
t_doctornojq() {
  local X out sh=$T/$CASE/stand bp evp; doctor_sample
  mkdir -p "$sh/co" && ev_pipe up || fail "the stand-in's folder was not made"
  printf '%s\n' 'sleep 60 & trap "kill $!" TERM; echo up > "$UP"; wait' > "$sh/conveyor.sh" # sleep: a stand-in loop until killed below
  ( cd "$sh/co" && UP=$evp exec bash "$sh/conveyor.sh" serve ) & bp=$! # loop: a stand-in that sleeps, no loop run
  ev_wait up || { kill -TERM "$bp"; fail "the stand-in did not start"; } # the barrier: the stand-in has made its exec and set its trap
  out=$(cd "$S" && CONVEYOR_MAIN=$S PATH=$(without jq) bash "$X" doctor 2>&1); local rc=$?
  kill -TERM "$bp"; wait "$bp" 2>/dev/null
  [ "$rc" != 0 ] || fail "doctor passed with no jq: $out"
  grep -q '^not checked: the pack, its models' <<<"$out" && ! grep -q '^\(ok\|missing\): the pack' <<<"$out" \
    || fail "doctor with no jq but git checked the pack: $out"
  ! grep -qi 'lean settings\|auto-update\|Conveyor loop' <<<"$out" \
    || fail "doctor with no jq ran a check read with jq (lean settings, auto-update or loops): $(grep -i 'lean settings\|auto-update\|Conveyor loop' <<<"$out")"
}
# Bug caught: on macOS, conveyor.sh's p_path() takes Homebrew's prefix from the first gtimeout on the PATH that
# without() gave: the case folder, with no gnubin folders, so p_tools() failed (or Homebrew's bin, with jq, came back),
# and doctornojq and doctortools never saw a doctor run with no jq. A fake Homebrew (gtimeout, jq, the gnubin folders)
# and a uname that says Darwin stand in for a Mac; p_path() and p_tools() run as conveyor.sh runs them.
t_doctorwithoutbrew() {
  local b=$T/$CASE/brew t out
  fakebrew "$b" && printf '#!/bin/sh\necho Darwin\n' > "$b/bin/uname" && printf '#!/bin/sh\nexit 0\n' > "$b/bin/jq" \
    && chmod +x "$b/bin/uname" "$b/bin/jq" || fail "the fake Homebrew, its uname or its jq was not made"
  t=$(PATH=$b/bin:$PATH without jq) || fail "without jq gave no PATH"
  out=$(PATH=$t bash -c '. "$1" && p_path && p_tools && echo "jq: $(type -P jq)"' _ "$SRC/lib/portable.sh" 2>&1)
  [ "$out" = 'jq: ' ] || fail "PATH=\$(without jq) with a Homebrew gtimeout on PATH, after p_path and p_tools, had a jq or failed: $out"
}
# Bug caught (#110): a Mac ran Apple's jq 1.7.1, first on PATH, which rejects the engine's code, and doctor said only
# "ok: jq". It names jq below its minimum, with the version found and where. The stub answers --version as Apple's
# does and passes the rest to this host's jq, so the engine's own jq calls still run. A whole doctor: its exit is the
# fact, and only this case has jq present but too old.
t_doctorold() {
  local X out d=$T/$CASE/oldjq; doctor_ro
  mkdir -p "$d" && printf '#!/bin/sh\n[ "$1" != --version ] || { echo jq-1.7.1-apple; exit 0; }\nexec %s "$@"\n' "$(type -P jq)" > "$d/jq" && chmod +x "$d/jq" || fail "the jq stub was not made"
  out=$(cd "$S" && PATH=$d:$PATH bash "$X" doctor 2>&1) && fail "doctor passed with jq 1.7.1 first on PATH: $out"
  grep -qxF "missing: jq 1.8 or newer (found 1.7.1 at $d/jq); fix: run conveyor setup, which installs it" <<<"$out" \
    || fail "doctor did not name jq 1.7.1, and where it is: $out"
}
# Issue 800. Bug caught: a Claude judge whose call with no tools exits 0 with an empty result (as on one machine)
# passed doctor, and every Pick for me then failed on a format complaint about an empty text. Doctor fails, naming the
# judge seat and the empty answer. Runs askcheck() directly on setup '[]' via Zygote fx_in; doctoraskerror's doctor
# fails on its failure, and doctoropencode's 2.4.1 doctor passes with the judge that answers.
t_doctoraskempty() {
  setup '[]'
  # stub: the shared claude stub hardcodes num_turns: 1; this case checks a 2-turn empty JSON result (issue 800)
  printf '%s\n' '#!/usr/bin/env bash' 'cat >/dev/null' 'echo '\''{"type":"result","is_error":false,"subtype":"success","result":"","num_turns":2}'\''' > "$STUB/claude" && chmod +x "$STUB/claude" || fail "the claude stub was not made"
  fx_in '. "$HERE/lib/setup.sh" && askcheck'
  [ "$RC" != 0 ] || fail "doctor passed with a judge that sends back an empty answer: $(cat "$T/$CASE/run.out")"
  grep -qE '^missing: an answer from the judge \([^)]*, claude\) to a call with no tools: the judge sent back an empty answer \(exit 0, 2 turns\); no error output; fix: .*move the judge to another CLI' "$T/$CASE/run.out" \
    || fail "doctor did not name the judge and its empty answer: $(cat "$T/$CASE/run.out")"
}
# Issue 800. Bugs caught: doctor asked only the judge, so a Claude reviewer that sends back nothing passed it; and a
# Claude answer with is_error true and a result (the error's text) read as an answer. Doctor fails, naming the
# reviewer seat and its error.
t_doctoraskerror() {
  local X out; doctor_ro
  # The sample's control record sets the reviewer to Claude, so the judge runs on Codex.
  jq '.reviewer = {cli: "claude", model: "claude-opus-5-5", effort: "medium"}' "$S/conveyor/state/control.json" > "$T/$CASE/c" \
    && mv "$T/$CASE/c" "$S/conveyor/state/control.json" || fail "the control record was not rewritten"
  echo '{"is_error":true,"subtype":"success","result":"API Error: 400 refused","num_turns":1}' > "$G/ask"
  out=$(cd "$S" && bash "$X" doctor 2>&1) && fail "doctor passed with a reviewer that sends back an error: $out"
  grep -qE '^missing: an answer from the reviewer \(claude-opus-5-5, claude\) to a call with no tools: the reviewer sent back an error \(exit 0, 1 turn\): API Error: 400 refused; no error output; fix: .*move the reviewer to another CLI' <<<"$out" \
    || fail "doctor did not name the reviewer and its error: $(grep -E 'judge|reviewer|answer' <<<"$out")"
}
# Issue 3007. Bugs caught: doctor passed a Card Spine that names a file git does not track (here one in the folder but
# not in the index), at which a card's Test step stops when it runs; it said nothing of a Spine that no card runs, with the rule
# Skip the Test step on. A tracked Spine file is not named.
t_doctorspine() {
  local X out; doctor_ro
  echo true > "$S/u.test.sh"
  jq '.test.cardSpine = ["a.test.sh", "u.test.sh"]' "$S/.conveyor/project.json" > "$T/$CASE/p" && mv "$T/$CASE/p" "$S/.conveyor/project.json" \
    && jq -cn '{time: "2026-11-01T00:00:00Z", how: "full", sha: "abc", files: {"a.test.sh": {result: "ok", sec: 130}}}' >> "$S/conveyor/state/suiteruns.jsonl" \
    && jq '.rules.testskip = true' "$S/conveyor/state/control.json" > "$T/$CASE/c" && mv "$T/$CASE/c" "$S/conveyor/state/control.json" || fail "the Spine, its run or the rule Skip the Test step was not set"
  out=$(cd "$S" && bash "$X" doctor 2>&1) && fail "doctor passed with a Spine file git does not track: $out"
  [ "$(grep '^missing: ' <<<"$out")" = "missing: u.test.sh in git, which test.cardSpine in .conveyor/project.json names (each card whose Test step runs stops at a Spine file git does not track); fix: commit u.test.sh, or take it out of test.cardSpine" ] \
    || fail "doctor did not name the Spine file git does not track, alone: $out"
  grep -qx "warning: The Spine is set, but the rule Skip the Test step is on: cards do not run it, and the rules for fewer tests are off; fix: .*" <<<"$out" \
    || fail "doctor did not say the Spine is set with the Test step skipped: $out"
  # Bug it catches: with the rule Skip the Test step on, doctor said the Test step runs the Spine just after its
  # warning that no card runs it. The advice for a Spine over 120 s is t_cardspineshow's, with the rule off.
  ! grep -q "The Spine takes" <<<"$out" || fail "doctor said each card's Test step runs the Spine while the Test step is skipped: $out"
}
# Issue 3010. Bugs caught: doctor said nothing of a Spine set with pipelineFiles empty, whose cards are not told they
# need fewer tests (spinetext()); or it said one of the two Spine warnings for a project in order (the Spine set, the
# rule Skip the Test step off, a core path in pipelineFiles). Runs spinedoctor() in one Zygote fx_in shell on setup '[]',
# reloading pack state (names) when the pack changes.
t_doctorspinecore() {
  local out
  setup '[]'
  tune '.test.cardSpine = ["a.test.sh"] | .pipelineFiles = []' || fail "the Spine was not set"
  fx_in '
    spinedoctor > "$T/$CASE/s1" 2>&1 || exit 11
    mkdir -p "$R/rules" && printf "%s\n" "# Lib" "This area keeps core state." > "$R/rules/lib.md" \
      && printf "%s\n" "# Docs" > "$R/rules/docs.md" \
      && tune '\''.pipelineFiles = ["src/"] | .areas = {"lib/*": "rules/lib.md", "docs/*": "rules/docs.md"}'\'' && names || exit 12
    spinedoctor > "$T/$CASE/s2" 2>&1 || exit 13
    printf "%s\n" "# Lib" "Core: yes" > "$R/rules/lib.md" || exit 14
    spinedoctor > "$T/$CASE/s3" 2>&1 || exit 15
  '
  [ "$RC" = 0 ] || fail "spinedoctor failed (exit $RC): $(cat "$T/$CASE/run.out" "$T/$CASE/s1" "$T/$CASE/s2" "$T/$CASE/s3" 2>/dev/null)"
  out=$(cat "$T/$CASE/s1")
  grep -qx "warning: The Spine is set, but pipelineFiles names no core path: the rules for fewer tests are off; fix: .*" <<<"$out" \
    || fail "doctor did not say the Spine is set with pipelineFiles empty: $out"
  ! grep -q 'Skip the Test step is on' <<<"$out" || fail "doctor said the Test step is skipped with the rule off: $out"
  out=$(cat "$T/$CASE/s2")
  ! grep -q 'the rules for fewer tests are off' <<<"$out" || fail "doctor warned of a Spine in order: $out"
  # Issue 3012. Bug caught: doctor said nothing when no area rule file has the line `Core: yes` (the words "core state"
  # are no mark), so a user did not know that only pipelineFiles are core; or it said the line once for each area.
  [ "$(grep -cxF 'note: No area rule file is marked core (Core: yes): only pipelineFiles are core paths' <<<"$out")" = 1 ] \
    || fail "doctor did not say once that no area rule file is marked core, for two areas with no mark: $out"
  out=$(cat "$T/$CASE/s3")
  ! grep -q 'No area rule file is marked core' <<<"$out" || fail "doctor said no area is marked core with rules/lib.md marked: $out"
}

# Issue 3011. Bugs caught: with a Card Spine, doctor said nothing when the last whole-suite run was over 14 days old
# (RELEASESTALE), so Release-Tier files that no card runs went unrun unseen; it dated that run by a newer run by hand
# (wall null); it warned of a run 2 days old; or it said the line for a project with no Spine. The real snapshot's
# tests.releaseTier gives the Board the same count, date and days. Runs on setup '[]' via Zygote loop snapshot --fresh
# and one grouped Zygote fx_in calling spinedoctor() (which calls releasedoctor()), reloading pack state between edits.
t_doctorreleasetier() {
  local out r
  setup '[]'; r=$ST/suiteruns.jsonl
  local -x CONVEYOR_NOW; CONVEYOR_NOW=$(jq -n '"2026-12-06T00:00:00Z" | fromdate')
  # One test file outside the Spine: the Release Tier counts it, and not the Spine's a.test.sh.
  echo true > "$R/b.test.sh" && git -C "$R" add b.test.sh && git -C "$R" -c user.name=t -c user.email=t@example.com commit -qm b \
    && tune '.test.cardSpine = ["a.test.sh"] | .test.full = "t"' || fail "the Spine or its Release-Tier file was not set"
  # A whole run 20 days before now, then a newer run of chosen files by hand, which is no whole run.
  jq -cn '{time: "2026-11-16T00:00:00Z", how: "full", wall: 40, files: {}}, {time: "2026-12-05T00:00:00Z", how: "hand", wall: null, files: {}}' > "$r" \
    || fail "the suite runs were not written"
  out=$(cd "$R" && loop snapshot --fresh | jq -c '.tests.releaseTier') \
    || fail "the snapshot failed: $out"
  [ "$out" = '{"files":1,"lastWhole":"2026-11-16T00:00:00Z","staleDays":14}' ] || fail "the snapshot's releaseTier: $out"
  fx_in '
    spinedoctor > "$T/$CASE/r1" 2>&1 || exit 11
    tune "del(.test.full)" && names || exit 12
    spinedoctor > "$T/$CASE/r2" 2>&1 || exit 13
    jq -cn '\''{time: "2026-12-04T00:00:00Z", how: "full", wall: 40, files: {}}'\'' >> "$ST/suiteruns.jsonl" || exit 14
    spinedoctor > "$T/$CASE/r3" 2>&1 || exit 15
    tune ".test.cardSpine = []" && : > "$ST/suiteruns.jsonl" && names || exit 16
    spinedoctor > "$T/$CASE/r4" 2>&1 || exit 17
  '
  [ "$RC" = 0 ] || fail "spinedoctor failed (exit $RC): $(cat "$T/$CASE/run.out" "$T/$CASE/r1" "$T/$CASE/r2" "$T/$CASE/r3" "$T/$CASE/r4" 2>/dev/null)"
  # Its fix names --no-cache: with test.cache set, a full-test that reuses cached passes records no whole run.
  out=$(cat "$T/$CASE/r1")
  grep -qx "warning: Release Tier: 1 file, last whole run 2026-11-16; fix: run every file of the suite (conveyor.sh full-test --no-cache: .*" <<<"$out" \
    || fail "doctor did not say the Release Tier's line, with the snapshot's count and a fix that makes a whole run, for a whole run 20 days old: $out"
  # With no test.full, full-test runs nothing: the fix first names the setting it runs.
  out=$(cat "$T/$CASE/r2")
  grep -qx "warning: Release Tier: 1 file, last whole run 2026-11-16; fix: set test.full in .conveyor/project.json .*, then run .*full-test --no-cache.*" <<<"$out" \
    || fail "doctor's Release Tier fix, with no test.full, names a full-test that runs nothing: $out"
  out=$(cat "$T/$CASE/r3")
  ! grep -q "Release Tier" <<<"$out" || fail "doctor said the Release Tier's line for a whole run 2 days old: $out"
  out=$(cat "$T/$CASE/r4")
  ! grep -q "Release Tier" <<<"$out" || fail "doctor said the Release Tier's line with no Spine: $out"
}

# Bugs: doctor passes an OpenCode 2.x whose run has no --archived (2.0.3), so every OpenCode run then fails on it, or
# refuses one that has it; its fix names opencode-ai for 2.x, a package that has no 2.x release (2.x is @opencode/cli).
# The 2.0.3 run is also of a private repo with no host file: it needs no terms file, and the missing host file is named.
# The 1.4.0 refusal (issue 3067) runs ocmajor() directly via Zygote fx_in; 2.0.3 and 2.4.1 keep real doctor runs.
t_doctoropencode() {
  local X out rc b=$T/$CASE/ocbin h; doctor_ro; h=$XDG_CONFIG_HOME/conveyor/host.json
  echo PRIVATE > "$G/visibility"; rm -f "$S/conveyor/state/privacy-visibility.json" # setup's public read is kept for an hour
  # stub: OpenCode is not installed where the tests run; this one prints the version line and run --help the case gives it
  mkdir -p "$b" && printf '%s\n' '#!/bin/sh' '[ "$1" != --version ] || { echo "$OCV"; exit 0; }' '[ "$*" != "run --help" ] || { printf "%b\n" "$OCH"; exit 0; }' 'exit 1' > "$b/opencode" \
    && chmod +x "$b/opencode" || fail "the opencode stub was not made"
  # A builder on OpenCode: an OpenCode that cannot run a card is a missing item only when a seat runs on it.
  cp "$S/conveyor/state/control.json" "$T/$CASE/control.json" && jq '.model = {cli: "opencode", model: "opencode:p/m"}' "$T/$CASE/control.json" > "$S/conveyor/state/control.json" || fail "the builder was not set to OpenCode"
  mv "$h" "$T/$CASE/host.json" || fail "the host file was not moved away"
  out=$(cd "$S" && OCV='opencode v2.0.3' OCH='  --standalone' PATH=$b:$PATH bash "$X" doctor 2>&1); rc=$?
  [ "$rc" != 0 ] && ! grep -q 'terms file' <<<"$out" && grep -q "^missing: the host file $h; fix: run /conveyor-belt:setup" <<<"$out" \
    || fail "doctor, private and no host file (exit $rc): $out"
  grep -qxF 'missing: OpenCode 2.x, for the seats set to it: OpenCode opencode v2.0.3 lists no --archived for opencode run, which every OpenCode 2.x run passes, so each would fail: install a later 2.x; fix: install a 2.x release (npm install -g @opencode/cli), or use another CLI for your seats' <<<"$out" \
    && ! grep -q 'opencode-ai' <<<"$out" \
    || fail "doctor on OpenCode v2.0.3 (run --help lists --standalone alone) did not name the missing --archived and the 2.x package: $(grep -i opencode <<<"$out")"
  # Issue 3067. Bug: doctor passes an OpenCode 1.x, or still offers its 1.x install (opencode-ai@1), though Conveyor
  # runs OpenCode 2.x only. The shared stand-in (stubs/opencode) in its 1.x mode: its version file holds 1.4.0.
  # Runs ocmajor() directly while host.json is moved away (Zygote-eligible); 2.0.3 above already guards doctor's wrapper.
  mkdir -p "$T/$CASE/v1/bin" && ln -s "$SRC/tests/stubs/opencode" "$T/$CASE/v1/bin/opencode" && echo 1.4.0 > "$T/$CASE/v1/opencode-version" || fail "the 1.x stand-in was not made"
  R=$S STUB=$T/$CASE/v1 PATH=$T/$CASE/v1/bin:$PATH fx_in 'ocmajor'
  [ "$RC" != 0 ] && grep -qxF 'OpenCode 1.4.0 is 1.x, and Conveyor runs OpenCode 2.x: install a 2.x release (npm install -g @opencode/cli), or use another CLI for your seats' "$T/$CASE/run.out" \
    && ! grep -q 'opencode-ai' "$T/$CASE/run.out" \
    || fail "ocmajor on OpenCode 1.4.0 did not refuse it with the 2.x install command alone (exit $RC): $(cat "$T/$CASE/run.out")"
  mv "$T/$CASE/control.json" "$S/conveyor/state/control.json" || fail "the control record was not put back"
  mv "$T/$CASE/host.json" "$h"
  # Its pass is a whole doctor's, with the sample's judge that answers (G/ask unset): doctoraskempty's other half.
  out=$(cd "$S" && OCV='opencode v2.4.1' OCH='  --standalone\n  --archived' PATH=$b:$PATH bash "$X" doctor 2>&1) || fail "doctor failed on the sample with OpenCode v2.4.1: $out"
  grep -qxF 'ok: opencode is installed' <<<"$out" && ! grep -q '^missing: OpenCode' <<<"$out" && grep -qE '^ok: the judge \([^)]*, claude\) answers a call with no tools$' <<<"$out" \
    || fail "doctor refused OpenCode v2.4.1 (run --help lists --standalone and --archived), or did not pass its judge: $(grep -i 'opencode\|judge' <<<"$out")"
}
# Bug it catches: a project loop killed alone leaves its cards' processes holding its run lock, and doctorloops() still
# counted the lock as a loop (pid ?) beside the machine's live one, so doctor said a second loop ran. The machine's
# loop.json names this live shell; the project's names a gone process while a stand-in card holds its run lock: one
# loop, the machine's.
t_doctordeadloop() {
  local gone hp
  setup '[]'
  sleep 0 & gone=$!; wait $gone # sleep: a stand-in for the killed loop, ended
  mkfifo "$STUB/held" || fail "the barrier was not made"
  ( exec 9>>"$ST/cards.jsonl.run" && flock 9 && echo held > "$STUB/held" && exec sleep 60 ) & hp=$! # sleep: a stand-in card that holds the run lock until killed below
  read -r _ < "$STUB/held" # the barrier: the stand-in holds the lock
  # shellcheck disable=SC2016 # expanded in the engine's shell (fx_in)
  fx_in '. "$HERE/lib/machine.sh" && . "$HERE/lib/setup.sh" || exit 9; mkdir -p "$MACH"
    jq -cn --argjson p "$$" --arg t "$(p_started "$$")" "{pid: \$p, started: \$t}" > "$MACH/loop.json"
    jq -cn --argjson p '"$gone"' "{pid: \$p, started: \"Mon Jan  1 00:00:00 2026\"}" > "$ST/loop.json"
    doctorloops'
  kill "$hp"; wait "$hp" 2>/dev/null
  grep -qx "ok: one Conveyor loop on this machine: the machine's Conveyor (pid [0-9]*)" "$T/$CASE/run.out" \
    || fail "doctor counted the run lock its gone loop's card holds as a second loop (exit $RC): $(cat "$T/$CASE/run.out")"
}
# Bug it catches: with a build machine named, a host record of another name than the checkout's folder (setup's name
# collision: a record added by hand) whose main is this checkout made doctor skip the build-machine lookup, so it
# printed neither the build-machine ok line nor a missing line. The lookup now runs for a record of this checkout too.
# A whole doctor run on the set-up sample: the line is doctor's own output, not only its helper's.
t_doctorbuildcustom() {
  local X out h; doctor_ro; h=$XDG_CONFIG_HOME/conveyor/host.json
  jq -n --arg m "$S" '{host: "buildbox", ssh: "buildbox", main: "/srv/main", records: [{repo: "custom", main: $m}]}' > "$h" \
    || fail "the host file was not written"
  out=$(cd "$S" && bash "$X" doctor 2>&1)
  grep -q '^ok: the project .* is served on the build machine buildbox ' <<<"$out" \
    || fail "doctor gave no build-machine line for a record named custom whose main is the checkout $S: $out"
}

# Issue 3700 (D1), updated for #3739 and #3803. Bug caught: termdoctor() returned 0 early when dashboard-term.json is
# absent (instead of checking tmux/conveyor-term under default local mode), or ran tmux/conveyor-term checks when
# dashboard-term.json sets mode "off", or req_need_tmux() still required tmux when mode is "off".
t_doctortermoff() {
  local X out p notmux; doctor_ro
  p=$(dirname "$CONVEYOR_DASHBOARD_AUTH")/dashboard-term.json
  notmux=$(without tmux) || fail "without tmux gave no PATH"
  # Plant a terminal setting in host.json to verify doctor ignores committed/host config.
  jq '. + {terminal: {mode: "local"}}' "$XDG_CONFIG_HOME/conveyor/host.json" > "$T/$CASE/h" \
    && mv "$T/$CASE/h" "$XDG_CONFIG_HOME/conveyor/host.json" || fail "host.json was not updated"
  out=$(cd "$S" && CONVEYOR_HOST_OS=Linux CONVEYOR_TERM_TMUX_BIN='' PATH=$notmux bash "$X" doctor 2>&1) \
    && fail "doctor passed without tmux when terminal policy file is absent (default local): $out"
  grep -qF "ok: standalone terminals default to local on loopback ($p is absent;" <<<"$out" \
    && grep -q '^missing: tmux 3\.2 or newer, for standalone terminals (none on PATH);' <<<"$out" \
    && grep -q '^missing: tmux, for standalone terminals ' <<<"$out" \
    || fail "doctor did not report default local and check tmux when policy file is absent: $out"
  mkdir -p "$(dirname "$p")" && printf '{"mode":"off"}\n' > "$p" || fail "off policy file was not written"
  # Call termdoctor directly to confirm mode "off" emits no terminal checks even with tmux absent.
  # shellcheck disable=SC2016 # expanded inside fx_in
  R=$S PATH=$notmux CONVEYOR_HOST_OS=Linux CONVEYOR_TERM_TMUX_BIN='' fx_in '
    . "$HERE/lib/install.sh" && . "$HERE/lib/doctor.sh" && termdoctor
  '
  [ "$RC" = 0 ] && [ ! -s "$T/$CASE/run.out" ] \
    || fail "termdoctor ran checks or failed when terminal mode is off (exit $RC): $(cat "$T/$CASE/run.out")"
  out=$(cd "$S" && CONVEYOR_HOST_OS=Linux CONVEYOR_TERM_TMUX_BIN='' PATH=$notmux bash "$X" doctor 2>&1) \
    || fail "doctor failed without tmux when terminal mode is off: $out"
  # The browser status stays with mode off, and its daemon note names conveyor-term, so match only the service's lines.
  ! grep -qiE 'ok: standalone terminals default|^(ok|missing): the conveyor-term |tmux-256color|^(ok|missing): tmux(,| )' <<<"$out" \
    || fail "doctor ran terminal or tmux requirement checks when mode is off: $out"
  grep -qE '^(ok|note|warning): terminal browser ' <<<"$out" || fail "doctor dropped the browser status when mode is off: $out"
}

# Issue 3700 (D2). Bug caught: when terminal mode is enabled (local or admin-mfa) in dashboard-term.json beside the
# Board auth store, doctor missed absent tmux, missing -D/-N flags, missing tmux-256color terminfo, an invalid policy
# file, or a stopped conveyor-term service; or printed relative .claude/scripts/ fix paths or incomplete terminals CLI
# flags that fail when run from a host project checkout.
t_doctortermenabled() {
  local X out p notmux b=$T/$CASE/tbin sdir=$T/$CASE/tsock sock svc srv py d64
  d64=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa; doctor_ro
  p=$(dirname "$CONVEYOR_DASHBOARD_AUTH")/dashboard-term.json
  mkdir -p "$(dirname "$p")" "$b" && printf '{"mode":"local","owner":"admin","epoch":1,"mfaDigest":"%s"}\n' "$d64" > "$p" || fail "enabled policy was not written"
  notmux=$(without tmux) || fail "without tmux gave no PATH"
  out=$(cd "$S" && CONVEYOR_HOST_OS=Linux CONVEYOR_TERM_TMUX_BIN='' PATH=$notmux bash "$X" doctor 2>&1) \
    && fail "doctor passed without tmux when terminal mode is enabled: $out"
  grep -q '^missing: tmux, for standalone terminals ' <<<"$out" \
    || fail "doctor did not report missing tmux when terminal mode is enabled: $out"
  # Stub tmux and infocmp for stopped-service, live-service, terminfo fallback, and -D/-N flag checks.
  cat > "$b/tmux" <<'EOF'
#!/usr/bin/env bash
[ "${1:-}" != -V ] || { echo 'tmux 3.6'; exit 0; }
case "${TMUX_STUB_MODE:-ok}" in
  no-n) printf 'tmux: unknown option -- N\nusage: tmux [-2CDlVv]\n' >&2; exit 1 ;;
  no-d) [ "${1:-}" != -D ] || { printf 'tmux: unknown option -- D\nusage: tmux [-2ClNVv]\n' >&2; exit 1; } ;;
esac
case "${1:-}:${2:-}:${3:-}" in
  -N:-S:/dev/null/conveyor-term-probe|-D:-S:/dev/null/conveyor-term-probe)
    printf 'error connecting to /dev/null/conveyor-term-probe (Not a directory)\n' >&2; exit 1 ;;
esac
[ "${4:-}" != display-message ] || { echo 4242; exit 0; }
exit 0
EOF
  printf '#!/usr/bin/env bash\nexit "${INFOCMP_RC:-0}"\n' > "$b/infocmp"
  chmod +x "$b/tmux" "$b/infocmp" && (umask 077 && mkdir -p "$sdir") || fail "terminal stubs or socket dir failed"
  sock=$sdir/tmux.sock
  out=$(cd "$S" && CONVEYOR_TERM_SOCKET=$sock CONVEYOR_TERM_TMUX_BIN='' PATH=$b:$PATH bash "$X" doctor 2>&1) \
    && fail "doctor passed with a stopped conveyor-term service: $out"
  grep -q "^ok: tmux ($b/tmux), with -D and -N support, for standalone terminals$" <<<"$out" \
    && grep -qxF 'ok: tmux-256color terminfo, for standalone terminals' <<<"$out" \
    && grep -q "^missing: the conveyor-term service is not running on $sock (.*); fix: run bash $D/.claude/scripts/dashboard_term_service.sh install$" <<<"$out" \
    && ! grep -q 'bash \.claude/scripts/dashboard_term_service\.sh' <<<"$out" \
    || fail "doctor did not report tmux ok and stopped conveyor-term service with full engine path fix: $out"
  # Create a Unix socket file (no live server needed for the stub) to exercise admin-mfa, live-service, and invalid policy checks.
  python3 -c 'import socket, sys; s = socket.socket(socket.AF_UNIX); s.bind(sys.argv[1])' "$sock" \
    || fail "unix socket fixture was not created"
  # shellcheck disable=SC2016 # expanded inside fx_in
  R=$S PATH=$b:$PATH CONVEYOR_TERM_SOCKET=$sock CONVEYOR_TERM_TMUX_BIN='' fx_in '
    . "$HERE/lib/install.sh" && . "$HERE/lib/doctor.sh" || exit 9
    d64=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
    printf "{\"mode\":\"admin-mfa\",\"owner\":\"admin\",\"epoch\":1,\"mfaDigest\":\"%s\",\"origin\":\"https://board.example.com\"}\n" "$d64" > "$(dirname "$CONVEYOR_DASHBOARD_AUTH")/dashboard-term.json"
    termdoctor > "$T/$CASE/ok.out" 2>&1 || exit 11
    INFOCMP_RC=1 termdoctor > "$T/$CASE/noti.out" 2>&1 || exit 12
    ! TMUX_STUB_MODE=no-d termdoctor > "$T/$CASE/nod.out" 2>&1 || exit 13
    ! TMUX_STUB_MODE=no-n termdoctor > "$T/$CASE/non.out" 2>&1 || exit 14
    ! CONVEYOR_TERM_TMUX_BIN=relative/tmux termdoctor > "$T/$CASE/badprobe.out" 2>&1 || exit 18
    ! CONVEYOR_TERM_SOCKET=/tmp/bad/ termdoctor > "$T/$CASE/badsock.out" 2>&1 || exit 19
    mkdir -p "$T/$CASE/bad" "$T/$CASE/link" "$T/$CASE/two" "$T/$CASE/noorig" "$T/$CASE/slash" "$T/$CASE/incloc" "$T/$CASE/nonloop" "$T/$CASE/sp dir"
    printf "{\"mode\":\"lan\"}\n" > "$T/$CASE/bad/dashboard-term.json"
    ! CONVEYOR_DASHBOARD_AUTH=$T/$CASE/bad/dashboard-auth.json termdoctor > "$T/$CASE/bad.out" 2>&1 || exit 15
    ln -s "$T/$CASE/bad/dashboard-term.json" "$T/$CASE/link/dashboard-term.json"
    ! CONVEYOR_DASHBOARD_AUTH=$T/$CASE/link/dashboard-auth.json termdoctor > "$T/$CASE/link.out" 2>&1 || exit 16
    printf "{\"mode\":\"off\"}\n{\"mode\":\"local\"}\n" > "$T/$CASE/two/dashboard-term.json"
    ! CONVEYOR_DASHBOARD_AUTH=$T/$CASE/two/dashboard-auth.json termdoctor > "$T/$CASE/two.out" 2>&1 || exit 17
    printf "{\"mode\":\"admin-mfa\",\"owner\":\"admin\",\"epoch\":1,\"mfaDigest\":\"%s\"}\n" "$d64" > "$T/$CASE/noorig/dashboard-term.json"
    ! CONVEYOR_DASHBOARD_AUTH=$T/$CASE/noorig/dashboard-auth.json termdoctor > "$T/$CASE/noorig.out" 2>&1 || exit 20
    printf "{\"mode\":\"admin-mfa\",\"owner\":\"admin\",\"epoch\":1,\"mfaDigest\":\"%s\",\"origin\":\"https://board.example.com/\"}\n" "$d64" > "$T/$CASE/slash/dashboard-term.json"
    ! CONVEYOR_DASHBOARD_AUTH=$T/$CASE/slash/dashboard-auth.json termdoctor > "$T/$CASE/slash.out" 2>&1 || exit 21
    printf "{\"mode\":\"local\"}\n" > "$T/$CASE/incloc/dashboard-term.json"
    ! CONVEYOR_DASHBOARD_AUTH=$T/$CASE/incloc/dashboard-auth.json termdoctor > "$T/$CASE/incloc.out" 2>&1 || exit 22
    printf "{\"mode\":\"local\",\"owner\":\"admin\",\"epoch\":1,\"mfaDigest\":\"%s\",\"origin\":\"https://board.example.com\"}\n" "$d64" > "$T/$CASE/nonloop/dashboard-term.json"
    ! CONVEYOR_DASHBOARD_AUTH=$T/$CASE/nonloop/dashboard-auth.json termdoctor > "$T/$CASE/nonloop.out" 2>&1 || exit 23
    printf "{\"mode\":\"local\",\"owner\":\"admin\",\"epoch\":1,\"mfaDigest\":\"%s\",\"origin\":\"https://127.example.com\"}\n" "$d64" > "$T/$CASE/nonloop/dashboard-term.json"
    ! CONVEYOR_DASHBOARD_AUTH=$T/$CASE/nonloop/dashboard-auth.json termdoctor > "$T/$CASE/d127.out" 2>&1 || exit 27
    for o in "https://[::1]" "https://[::ffff:127.0.0.1]" "https://[::ffff:7f00:1]"; do
      printf "{\"mode\":\"local\",\"owner\":\"admin\",\"epoch\":1,\"mfaDigest\":\"%s\",\"origin\":\"%s\"}\n" "$d64" "$o" > "$T/$CASE/nonloop/dashboard-term.json"
      CONVEYOR_DASHBOARD_AUTH=$T/$CASE/nonloop/dashboard-auth.json termdoctor >> "$T/$CASE/loopok.out" 2>&1 || exit 28
    done
    : > "$T/$CASE/noexec-tmux"
    ! CONVEYOR_TERM_TMUX_BIN=$T/$CASE/noexec-tmux termdoctor > "$T/$CASE/noexec.out" 2>&1 || exit 24
    printf "{\"mode\":\"admin-mfa\"}\n" > "$T/$CASE/sp dir/dashboard-term.json"
    mkdir -p "$T/$CASE/sp dir/.claude/scripts"
    printf "#!/usr/bin/env bash\necho bad-probe\nexit 1\n" > "$T/$CASE/sp dir/.claude/scripts/dashboard_term_service.sh"
    ! HERE="$T/$CASE/sp dir/conveyor" BOARD_VENV="$T/$CASE/sp dir/venv" CONVEYOR_DASHBOARD_AUTH="$T/$CASE/sp dir/dashboard-auth.json" termdoctor > "$T/$CASE/sp.out" 2>&1 || exit 25
    ! HERE="$T/$CASE/sp dir/conveyor" CONVEYOR_TERM_TMUX_BIN=relative/tmux termdoctor > "$T/$CASE/spprobe.out" 2>&1 || exit 26
  '
  [ "$RC" = 0 ] || fail "termdoctor targeted checks failed (exit $RC): $(cat "$T/$CASE/run.out" "$T/$CASE"/*.out 2>/dev/null)"
  doctortermenabled_check "$sock"
}
doctortermenabled_check() {
  local sock=$1 svc=${SRC%/*}/.claude/scripts/dashboard_term_service.sh srv=${SRC%/*}/.claude/scripts/dashboard_server.py
  local py=$XDG_DATA_HOME/conveyor/board-venv/bin/python3
  grep -qxF "ok: the conveyor-term service (socket $sock, pid 4242)" "$T/$CASE/ok.out" \
    || fail "termdoctor did not pass for admin-mfa with a live conveyor-term socket: $(cat "$T/$CASE/ok.out")"
  grep -q '^warning: tmux-256color terminfo is missing (conveyor-term uses screen-256color); fix: ' "$T/$CASE/noti.out" \
    || fail "termdoctor did not warn on missing tmux-256color terminfo: $(cat "$T/$CASE/noti.out")"
  grep -q '^missing: tmux with -D support, for standalone terminals ' "$T/$CASE/nod.out" \
    || fail "termdoctor did not fail on missing tmux -D support: $(cat "$T/$CASE/nod.out")"
  grep -q '^missing: tmux with -N support, for standalone terminals ' "$T/$CASE/non.out" \
    || fail "termdoctor did not fail on missing tmux -N support: $(cat "$T/$CASE/non.out")"
  grep -q "; fix: install tmux 3.2 or newer and run bash $svc probe$" "$T/$CASE/badprobe.out" \
    && grep -q "; fix: set XDG_RUNTIME_DIR or CONVEYOR_TERM_SOCKET, then run bash $svc install$" "$T/$CASE/badsock.out" \
    || fail "termdoctor probe/socket fixes did not use full engine script path: $(cat "$T/$CASE/badprobe.out" "$T/$CASE/badsock.out")"
  grep -qF "missing: a valid terminal policy file ($T/$CASE/bad/dashboard-term.json sets mode lan (expected off, local, or admin-mfa)); fix: rewrite $T/$CASE/bad/dashboard-term.json with $py $srv terminals off, or terminals local --owner <admin>, or terminals admin-mfa --owner <admin> --origin <https-url>" "$T/$CASE/bad.out" \
    && grep -q "missing: a valid terminal policy file ($T/$CASE/link/dashboard-term.json is a symlink" "$T/$CASE/link.out" \
    && grep -q "missing: a valid terminal policy file ($T/$CASE/two/dashboard-term.json is not a single JSON object" "$T/$CASE/two.out" \
    && grep -qF "is missing origin for mode admin-mfa" "$T/$CASE/noorig.out" \
    && grep -qF "has invalid origin for mode admin-mfa" "$T/$CASE/slash.out" \
    && grep -qF "has missing or invalid owner for mode local" "$T/$CASE/incloc.out" \
    && grep -qF "has invalid origin for mode local" "$T/$CASE/nonloop.out" \
    && grep -qF "has invalid origin for mode local" "$T/$CASE/d127.out" \
    && [ "$(grep -c '^ok: the conveyor-term service ' "$T/$CASE/loopok.out")" = 3 ] \
    && grep -qF "missing: an executable tmux binary" "$T/$CASE/noexec.out" \
    || fail "termdoctor did not enforce invalid/loopback policies or non-executable tmux: $(cat "$T/$CASE/bad.out" "$T/$CASE/noorig.out" "$T/$CASE/slash.out" "$T/$CASE/incloc.out" "$T/$CASE/nonloop.out" "$T/$CASE/d127.out" "$T/$CASE/loopok.out" "$T/$CASE/noexec.out")"
  grep -qF "rewrite $T/$CASE/sp\ dir/dashboard-term.json with $T/$CASE/sp\ dir/venv/bin/python3 $T/$CASE/sp\ dir/.claude/scripts/dashboard_server.py terminals off" "$T/$CASE/sp.out" \
    && grep -qF "run bash $T/$CASE/sp\ dir/.claude/scripts/dashboard_term_service.sh probe" "$T/$CASE/spprobe.out" \
    || fail "termdoctor did not shell-quote paths with spaces: $(cat "$T/$CASE/sp.out" "$T/$CASE/spprobe.out")"
}

# Issue 3700 (D3), updated for #3739. Bug caught: BOARD_PKGS lacked wsproto or h11, requirements.txt did not pin them,
# setup/doctor did not validate them in the Board virtualenv after filling, or setup skipped conveyor-term install /
# terminal checks under default local mode (or ran them when mode is off).
t_setupboardpkgs() {
  local X out pkg p notmux b=$T/$CASE/tbin; doctor_sample
  out=$(R=$S bash -c 'HERE=$1; . "$1/lib/portable.sh" && . "$1/lib/paths.sh" && printf "%s\n" "$BOARD_PKGS"' _ "$D/conveyor")
  case " $out " in
    *" wsproto "*) ;; *) fail "BOARD_PKGS does not include wsproto: $out" ;;
  esac
  case " $out " in
    *" h11 "*) ;; *) fail "BOARD_PKGS does not include h11: $out" ;;
  esac
  mkdir -p "$b"
  # stub: tmux 3.6 with -D/-N support so setup runs termservice_ensure without depending on host tmux.
  cat > "$b/tmux" <<'EOF'
#!/usr/bin/env bash
[ "${1:-}" != -V ] || { echo 'tmux 3.6'; exit 0; }
case "${1:-}:${2:-}:${3:-}" in
  -N:-S:/dev/null/conveyor-term-probe|-D:-S:/dev/null/conveyor-term-probe)
    printf 'error connecting to /dev/null/conveyor-term-probe (Not a directory)\n' >&2; exit 1 ;;
esac
exit 0
EOF
  chmod +x "$b/tmux" || fail "tmux stub failed"
  out=$(cd "$S" && CONVEYOR_TERM_TMUX_BIN='' PATH=$b:$PATH bash "$X" setup --fast-lane no --research-lane no --owner Dana --product src/ --test t --spine no --survey no --pin 2>&1) \
    || fail "setup failed to validate BOARD_PKGS with wsproto and h11 present: $out"
  grep -q '^ok: standalone terminals default to local on loopback ' <<<"$out" \
    && grep -q "^ok: tmux ($b/tmux), with -D and -N support, for standalone terminals$" <<<"$out" \
    && grep -qE 'conveyor-term\.service|com\.conveyor\.term' "$G/svc" \
    || fail "setup did not check tmux and install conveyor-term under default local mode: $out $(cat "$G/svc" 2>/dev/null)"
  p=$(dirname "$CONVEYOR_DASHBOARD_AUTH")/dashboard-term.json
  rm -f "$G/svc" && mkdir -p "$(dirname "$p")" && printf '{"mode":"off"}\n' > "$p" || fail "off policy failed"
  out=$(cd "$S" && CONVEYOR_TERM_TMUX_BIN='' PATH=$b:$PATH bash "$X" setup --fast-lane no --research-lane no --spine no --pin 2>&1) \
    || fail "setup failed when terminal mode is off: $out"
  [ ! -s "$G/svc" ] && ! grep -qiE 'conveyor-term|tmux-256color|^(ok|missing|warning|not checked): tmux' <<<"$out" \
    || fail "setup installed conveyor-term or ran terminal checks when mode is off: $out $(cat "$G/svc" 2>/dev/null)"
  echo wsproto > "$G/nopkg"
  out=$(cd "$S" && bash "$X" doctor 2>&1) || fail "doctor failed when wsproto was missing and terminal mode is off: $out"
  grep -qxF 'not checked: wsproto, for standalone terminals (terminal mode is off)' <<<"$out" \
    || fail "doctor did not skip missing wsproto when terminal mode is off: $out"
  out=$(cd "$S" && CONVEYOR_TERM_TMUX_BIN='' PATH=$b:$PATH bash "$X" setup --fast-lane no --research-lane no --spine no --pin 2>&1) \
    || fail "setup failed when wsproto was missing and terminal mode is off: $out"
  rm -f "$p"
  for pkg in wsproto h11; do
    echo "$pkg" > "$G/nopkg"
    out=$(cd "$S" && bash "$X" setup --fast-lane no --research-lane no --spine no --pin 2>&1) \
      && fail "setup passed when $pkg could not be imported under default local mode: $out"
    grep -qF "lacks $pkg after filling" <<<"$out" \
      || fail "setup did not name missing $pkg: $out"
  done
  echo wsproto > "$G/nopkg"
  out=$(cd "$S" && bash "$X" doctor 2>&1) && fail "doctor passed when wsproto was missing under default local mode: $out"
  grep -qxF "missing: wsproto, for the Board, in its virtualenv $XDG_DATA_HOME/conveyor/board-venv; fix: run /conveyor-belt:setup, which installs it there" <<<"$out" \
    || fail "doctor did not report missing wsproto: $out"
  rm -f "$G/nopkg"
  out=$(cd "$S" && bash "$X" doctor 2>&1) || fail "doctor failed with wsproto and h11 installed: $out"
  grep -qxF "ok: wsproto, in the Board's virtualenv $XDG_DATA_HOME/conveyor/board-venv" <<<"$out" \
    && grep -qxF "ok: h11, in the Board's virtualenv $XDG_DATA_HOME/conveyor/board-venv" <<<"$out" \
    || fail "doctor did not report wsproto and h11 ok: $out"
  # Verify setup surfaces terminal diagnostics when dashboard-term.json enables terminals without aborting setup.
  notmux=$(without tmux) || fail "without tmux gave no PATH"
  printf '{"mode":"admin-mfa","owner":"admin","epoch":1,"mfaDigest":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","origin":"https://board.example.com"}\n' > "$p" || fail "admin-mfa policy was not written"
  out=$(cd "$S" && CONVEYOR_HOST_OS=Linux CONVEYOR_TERM_TMUX_BIN='' PATH=$notmux bash "$X" setup --fast-lane no --research-lane no --spine no --pin 2>&1) \
    || fail "setup aborted on missing tmux diagnostic when terminals are enabled: $out"
  grep -q '^missing: tmux, for standalone terminals ' <<<"$out" \
    || fail "setup did not surface missing tmux when terminals are enabled: $out"
}

# Issue 3739. Bug caught: requires.sh omitted tmux 3.2+ from req_names/req_min/req_desc or queried --version instead
# of -V, so setup never detected missing or older tmux and never installed it.
t_requirestmux() {
  local d=$T/$CASE/req b=$T/$CASE/req/bin notmux out
  mkdir -p "$b"
  notmux=$(without tmux) || fail "without tmux gave no PATH"
  # stub: Darwin uname and brew so req_install runs without root or host package managers.
  printf '#!/bin/sh\necho Darwin\n' > "$b/uname"
  printf '#!/bin/sh\necho "brew $*" >> "%s/brew"\n' "$d" > "$b/brew"
  chmod +x "$b/uname" "$b/brew" || fail "brew/uname stubs failed"
  out=$(PATH=$b:$notmux bash -c '. "$1" && req_names && req_state tmux && printf "at=%s\nver=%s\nwhy=%s\n" "$REQ_AT" "$REQ_VER" "$REQ_WHY" && req_install tmux' _ "$SRC/lib/requires.sh" 2>&1) \
    || fail "requires.sh failed for missing tmux: $out"
  grep -qwF 'tmux' <<<"$out" && grep -qxF 'why=none on PATH' <<<"$out" \
    && grep -qxF "brew install tmux" "$d/brew" \
    || fail "requires.sh did not report missing tmux and install via brew: $out $(cat "$d/brew" 2>/dev/null)"
  # Old tmux 3.1c (< 3.2) parsed via -V must be rejected; 3.8a must pass.
  printf '#!/bin/sh\n[ "$1" = -V ] && echo "tmux 3.1c" || exit 2\n' > "$b/tmux" && chmod +x "$b/tmux"
  out=$(PATH=$b:$notmux bash -c '. "$1" && req_state tmux && printf "ver=%s\nwhy=%s\n" "$REQ_VER" "$REQ_WHY" && req_report | grep tmux || true' _ "$SRC/lib/requires.sh" 2>&1)
  grep -qxF 'ver=3.1' <<<"$out" && grep -q '^why=found 3.1 at ' <<<"$out" \
    && grep -q '^missing: tmux 3.2 or newer, for standalone terminals ' <<<"$out" \
    || fail "requires.sh did not reject tmux 3.1c via -V: $out"
  printf '#!/bin/sh\n[ "$1" = -V ] && echo "tmux 3.8a" || exit 2\n' > "$b/tmux" && chmod +x "$b/tmux"
  out=$(PATH=$b:$notmux bash -c '. "$1" && req_state tmux && printf "ver=%s\nwhy=%s\n" "$REQ_VER" "$REQ_WHY" && req_report | grep tmux' _ "$SRC/lib/requires.sh" 2>&1) \
    || fail "requires.sh failed for tmux 3.8a: $out"
  grep -qxF 'ver=3.8' <<<"$out" && grep -qxF 'why=' <<<"$out" \
    && grep -q '^ok: tmux 3.8, at ' <<<"$out" \
    || fail "requires.sh did not accept tmux 3.8a via -V: $out"
}

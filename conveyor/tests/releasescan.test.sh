#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: release-prep's diff scan since the newest vX.Y.Z tag (relscan(), lib/relscan.sh), kept as
# patternWarnings in the release run's record and given by the snapshot as release.patternWarnings.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/release.sh"

# rs_commit <message>: main's changes committed, its SHA printed.
rs_commit() { git -C "$R" add -A && git -C "$R" commit -qm "$1" && git -C "$R" rev-parse HEAD || fail "the fixture's commit: $1"; }

# relscan() called directly on one fixture of main: each range is one shape the scan gives. Bugs each check catches
# are named beside it.
t_relscan() {
  local d=$T/$CASE/scan A B C D E i msg
  setup '[]'
  mkdir -p "$d" "$R/lib" && A=$(git -C "$R" rev-parse HEAD) && git -C "$R" tag v1.0.0 || fail "the fixture could not be made"
  echo hello > "$R/notes.txt"; B=$(rs_commit 'docs: a clean change')
  printf 'XYZZY here\n' > "$R/a.txt"; printf 'x=$(realpath "$1")\n' > "$R/lib/b.sh"; C=$(rs_commit 'feat: a pattern and a trap')
  for i in $(seq 22); do echo "os.fsync(fd$i)"; done > "$R/z.py"; D=$(rs_commit 'feat: 22 raw fsyncs')
  echo fix >> "$R/lib/b.sh"
  msg=$(printf 'fix(engine): Review follow-ups of c8: 5 findings\n\n## Findings\n\n'
    for i in 1 2 3 4 5; do printf '### F%s\nFinding: [P1] lib/c.sh:%s The check is weak.\nWhere: lib/c.sh:%s\n\n' "$i" "$i" "$i"; done)
  E=$(rs_commit "$msg")
  fx_in '. "$SRC/lib/relscan.sh"; mkdir -p "$TESTACTS"
    relscan '"$A"' "" > '"$d"'/notag
    relscan '"$B"' v1.0.0 > '"$d"'/clean
    printf "%s\n" "{\"patterns\": [{\"id\": \"stored\", \"signature\": \"raw-fsync\"}]}" > "$TESTACTS/patterns.json"
    relscan '"$C"' '"$B"' > '"$d"'/store
    printf "%s\n" "[{\"id\": \"xyzzy\", \"regex\": \"XYZZY\", \"reason\": \"the word is a placeholder\"}]" > "$TESTACTS/patterns.json"
    relscan '"$C"' '"$B"' > '"$d"'/kinds
    relscan '"$D"' '"$C"' > '"$d"'/cap
    relscan '"$E"' '"$D"' > '"$d"'/cascade
    printf "%s\n" "[{\"id\": \"xyzzy\", \"regex\": \"XYZZY\", \"reason\": \"r\", \"bad\": 1}]" > "$TESTACTS/patterns.json"
    relscan '"$C"' '"$B"' > '"$d"'/failed; echo $? > '"$d"'/failed.rc
    rm -f "$TESTACTS/patterns.json"; mkfifo '"$d"'/never && mkdir '"$d"'/slow
    printf "%s\n" "#!/usr/bin/env bash" "exec 3< '"$d"'/never" >'"$d"'/slow/python3 && chmod +x '"$d"'/slow/python3
    PATH='"$d"'/slow:$PATH RELSCANSECS=1 relscan '"$C"' '"$B"' > '"$d"'/slow.out; echo $? > '"$d"'/slow.rc'
  [ "$RC" = 0 ] || fail "relscan could not be run: $(cat "$T/$CASE/run.out")"
  # Bug: a project with no vX.Y.Z tag scans from nothing (or fails) instead of giving baseTag null and count 0.
  jq -e --arg a "$A" '. == {sha: $a, baseTag: null, count: 0, items: [], error: null}' "$d/notag" > /dev/null \
    || fail "relscan <A> '' (no tag) did not give baseTag null, count 0: $(cat "$d/notag")"
  # Bug: a clean diff since the tag gives warnings, or an error.
  jq -e --arg b "$B" '. == {sha: $b, baseTag: "v1.0.0", count: 0, items: [], error: null}' "$d/clean" > /dev/null \
    || fail "relscan <B> v1.0.0 (a clean diff) did not give count 0 and no error: $(cat "$d/clean")"
  # Bug: the pattern scan's store at patterns.json (an object, not a list of patterns) passed to commitaudit.py, which
  # refuses it, so every release-prep of a project that ran a pattern scan records an error and no trap.
  jq -e '.error == null and .count == 1 and .items[0].kind == "trap" and .items[0].id == "raw-realpath"' "$d/store" > /dev/null \
    || fail "relscan <C> <B> with the pattern scan's store at patterns.json did not scan with the built-in traps alone: $(cat "$d/store")"
  # Bug: a trap since the tag (realpath) not in items, or a pattern of the patterns file not told apart from a trap.
  jq -e '.error == null and .count == 2 and (.items | map([.kind, .id, .file, .line, .severity]) | sort)
      == [["pattern", "xyzzy", "a.txt", 1, null], ["trap", "raw-realpath", "lib/b.sh", 1, null]]
      and (.items | all(.summary | type == "string" and length > 0))' "$d/kinds" > /dev/null \
    || fail "relscan <C> <B> with a patterns list did not give the pattern and the realpath trap: $(cat "$d/kinds")"
  # Bug: items not cut to 20, or count cut with them, so the Board cannot say how many it does not list.
  jq -e '.count == 22 and (.items | length) == 20 and all(.items[]; .kind == "trap" and .id == "raw-fsync" and .file == "z.py")' "$d/cap" > /dev/null \
    || fail "relscan <D> <C> (22 os.fsync lines) did not give count 22 and 20 items: $(cat "$d/cap")"
  # Bug: a burst of review findings on one file since the tag is no warning.
  jq -e '.count == 1 and .items[0].kind == "cascade" and .items[0].id == null and .items[0].file == "lib/c.sh" and .items[0].severity == "P1"
      and .items[0].line == null and (.items[0].summary | test("^5 review findings"))' "$d/cascade" > /dev/null \
    || fail "relscan <E> <D> (5 P1 findings on lib/c.sh) did not give a P1 cascade: $(cat "$d/cascade")"
  # Bug: commitaudit.py's failure fails release-prep, or records no error, or one of many lines.
  [ "$(cat "$d/failed.rc")" = 0 ] && jq -e '.count == 0 and .items == [] and (.error | test("failed \\(exit 1\\): .*unknown key")) and (.error | test("\n") | not)' "$d/failed" > /dev/null \
    || fail "relscan <C> <B> with a patterns entry of an unknown key did not give a one-line error and exit 0: rc $(cat "$d/failed.rc"), $(cat "$d/failed")"
  # Bug: a scan that hangs holds release-prep with no end. The stub python3 blocks (a FIFO no one writes) for good.
  [ "$(cat "$d/slow.rc")" = 0 ] && jq -e '.count == 0 and (.error | test("ran over 1 seconds and was stopped"))' "$d/slow.out" > /dev/null \
    || fail "relscan <C> <B> with a python3 that never ends (RELSCANSECS=1) did not stop it and give the timeout error: rc $(cat "$d/slow.rc"), $(cat "$d/slow.out")"
}

# release-prep end to end: the scan is one step of the command, and its record is what the snapshot shows, so this
# runs the real command (a direct call of relscan() cannot show that release-prep keeps it, or that a warning leaves
# the run passed). Bug it catches: a trap since the tag that fails release-prep, or is not in run.json's
# patternWarnings, or not in both snapshot builds' release.patternWarnings (CONVEYOR_PY_VERIFY=1 builds both and
# fails when they differ).
t_relscanprep() {
  local out s run=$T/$CASE/cards/release/run.json
  relsetup true
  printf 'import os\nos.fsync(fd)\n' > "$R/s.py" && git -C "$R" add s.py && git -C "$R" commit -qm 'feat: a raw fsync' \
    && git -C "$R" push -q origin HEAD:main && O=$(git -C "$T/$CASE/origin" rev-parse refs/heads/main) || fail "the fixture could not be made"
  out=$(loop release-prep 1.1.0 2>&1) || fail "release-prep with a trap since v1.0.0 failed: $out"
  jq -e --arg o "$O" '.state == "passed" and .patternWarnings.sha == $o and .patternWarnings.baseTag == "v1.0.0" and .patternWarnings.error == null
      and .patternWarnings.count == 1 and .patternWarnings.items[0].id == "raw-fsync" and .patternWarnings.items[0].file == "s.py"' "$run" > /dev/null \
    && grep -qF "the diff scan of v1.0.0..${O:0:12} found 1 warning, which stop nothing" <<<"$out" \
    || fail "release-prep did not keep the os.fsync trap in run.json's patternWarnings, or say so: $out $(jq -c .patternWarnings "$run" 2>&1)"
  s=$(CONVEYOR_PY_VERIFY=1 loop snapshot --fresh) || fail "the snapshot failed, or its two builds differ: $s"
  jq -e --slurpfile r "$run" '.release.patternWarnings == $r[0].patternWarnings' <<<"$s" > /dev/null \
    || fail "the snapshot's release.patternWarnings is not run.json's: $(jq -c .release.patternWarnings <<<"$s")"
}

# release-prep end to end with a diff scan that fails: a direct call of relscan() (t_relscan) cannot show that
# release-prep keeps the scan's error, and t_relscanprep's scan ends with none. Bug it catches (self-heals list):
# release-prep that drops a patternWarnings with an error, or fails the run on it. The patterns list has an entry of an
# unknown key, which commitaudit.py refuses.
t_relscanpreperr() {
  local out run=$T/$CASE/cards/release/run.json
  relsetup true
  mkdir -p "$ST/testactions" && printf '%s\n' '[{"id": "xyzzy", "regex": "XYZZY", "reason": "r", "bad": 1}]' > "$ST/testactions/patterns.json" \
    || fail "the patterns list could not be written"
  out=$(loop release-prep 1.1.0 2>&1) || fail "release-prep with a diff scan that fails, failed: $out"
  jq -e --arg o "$O" '.state == "passed" and .patternWarnings.sha == $o and .patternWarnings.baseTag == "v1.0.0" and .patternWarnings.count == 0
      and .patternWarnings.items == [] and (.patternWarnings.error | test("failed \\(exit 1\\): .*unknown key"))' "$run" > /dev/null \
    && grep -qF 'conveyor: release-prep: no diff scan warnings: ' <<<"$out" \
    || fail "release-prep with a patterns entry of an unknown key did not pass and keep the scan's error in run.json's patternWarnings, or say so: $out $(jq -c .patternWarnings "$run" 2>&1)"
}

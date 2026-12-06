#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: a release over a red suite, the owner's choice (`conveyor.sh release <version> --anyway --by <who>`,
# and the Board's Release anyway, `conveyor.sh release-run anyway <version> --by <who>`). Their fixture is anysetup,
# below (releaseboard.test.sh's runsetup). A red suite without --anyway is refused as before: release.test.sh's
# t_cutsuite. Last, the owner's release with no suite run (`conveyor.sh release-run skip <version> --by <who>`).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/releaseanyway.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/releaseboard.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/releaseparts.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testaction.sh"

# Bugs: --anyway releases a head no release-prep suite ran on, so a commit no one tested goes out; or, over the red run
# of the head, it is still refused (no honest way to release), runs the suite again, or posts a success status the
# suite did not earn; or the release does not say who released it over which failures: the output before it goes, the
# release's record and the GitHub release's body (the notes, with a "Known test failures" section) name them.
t_relanyway() {
  local O RUN out
  anysetup
  out=$(loop release 1.1.0 --anyway --by 'the owner' 2>&1); [ $? = 1 ] && grep -q "refused, nothing tagged or released: --anyway: release-prep's suite of 1.1.0 did not run and fail on ${O:0:12}" <<<"$out" \
    || fail "--anyway with no suite run on the head was not refused: $out"
  [ ! -e "$STUB/runs" ] && [ -z "$(git -C "$T/$CASE/origin" tag -l v1.1.0)" ] && ! grep -q '^release' "$STUB/gh-calls" 2>/dev/null || fail "the refused --anyway ran the suite or released"

  out=$(loop release-prep 1.1.0 2>&1); [ $? = 1 ] && grep -q "statuses/$O -f state=failure" "$STUB/gh-calls" || fail "release-prep did not fail on the red suite: $out"
  # Bug: --by goes into the published release notes unchecked, so a home path in it is made public. (The home path and
  # the address below are put together here, so this file holds none itself.) The check runs in a public repository only.
  local hp=/ho"me/someone" by="the owner on 10.0.0".1
  echo PUBLIC > "$STUB/visibility" && rm -f "$ST/privacy-visibility.json" || fail "the fixture could not be made" # the private read above is kept for an hour
  out=$(loop release 1.1.0 --anyway --by "$hp" 2>&1); [ $? = 1 ] && grep -q "refused, nothing tagged or released: --anyway: the privacy check finds something in --by" <<<"$out" \
    && grep -q 'home path' <<<"$out" && ! grep -qF "$hp" <<<"$out" || fail "a home path in --by ($hp) was not refused before the release: $out"
  [ -z "$(git -C "$T/$CASE/origin" tag -l v1.1.0)" ] && ! grep -q '^release' "$STUB/gh-calls" || fail "the refused --by was tagged or released"
  # Bug (#821): the release refused over release-prep's failed suite lost that suite's mode, while step 2 shows it.
  jq -e '.state == "refused" and .mode == "serial"' "$RUN" > /dev/null || fail "the refused release lost the failed suite's mode: $(cat "$RUN")"
  # Bug (#1648): a private address in --by was refused as a privacy hit, though it is none; the release goes out
  # with --by as written, in its output, record and notes.
  out=$(loop release 1.1.0 --anyway --by "$by" 2>&1) || fail "--anyway over the red run of the head, --by $by, was refused: $out"
  grep -qF "1.1.0 goes out over the failed suite on ${O:0:12}, by $by; failed files: a.test; failed cases: breaks" <<<"$out" \
    || fail "release did not print the failed files and cases before it went: $out"
  [ "$(wc -l < "$STUB/runs")" = 1 ] || fail "the suite ran again: $(wc -l < "$STUB/runs") runs"
  [ "$(grep -c statuses "$STUB/gh-calls")" = 1 ] && ! grep -q 'state=success' "$STUB/gh-calls" && grep -q '"state":"failure"' "$STUB/statuses" \
    || fail "a status other than release-prep's failure was posted: $(cat "$STUB/gh-calls")"
  [ -n "$(git -C "$T/$CASE/origin" tag -l v1.1.0)" ] && grep -q '^release create v1.1.0 --verify-tag ' "$STUB/gh-calls" || fail "v1.1.0 was not tagged and released: $out"
  jq -e --arg o "$O" --arg by "$by" '.state == "released" and .anyway == {sha: $o, files: ["a.test"], cases: ["breaks"], by: $by}' "$RUN" > /dev/null \
    || fail "the release's record does not say it went over the failed suite, by whom, with what: $(cat "$RUN")"
  [ "$(head -n "$(wc -l < "$R/docs/releases/1.1.0.md")" "$STUB/body")" = "$(cat "$R/docs/releases/1.1.0.md")" ] \
    && [ "$(tail -n +"$(($(wc -l < "$R/docs/releases/1.1.0.md") + 1))" "$STUB/body")" = "
## Known test failures

1.1.0 was released over a failed suite by $by: the whole suite failed on ${O:0:12}.

Failed files:

- a.test

Failed cases:

- breaks" ] || fail "the GitHub release's body is not the notes with the known test failures: $(cat "$STUB/body" 2>&1)"
}
# In a private repository (anysetup's gh gives PRIVATE) nothing is public, so the release runs no privacy check and
# goes out with --by as written. (t_relanyway's flagged --by is in a public repository, and t_relprivate's terms file
# is readable.) anyprivate: release-prep's red suite, then release 1.1.0 --anyway over it with a home path in --by;
# it fails the case unless the release goes out, tagged, with --by in its notes and no privacy check.
anyprivate() {
  local out hp=/ho"me/someone" # put together here, so this file holds no home path itself
  out=$(loop release-prep 1.1.0 2>&1); [ $? = 1 ] || fail "release-prep 1.1.0 did not fail on the red suite: $out"
  out=$(loop release 1.1.0 --anyway --by "$hp" 2>&1) || fail "--anyway in a private repository, --by $hp, was refused: $out"
  ! grep -q 'privacy check' <<<"$out" && [ -n "$(git -C "$T/$CASE/origin" tag -l v1.1.0)" ] && grep -qF "1.1.0 was released over a failed suite by $hp:" "$STUB/body" \
    || fail "the private release ran the privacy check, was not tagged, or its notes lost --by: $out $(cat "$STUB/body" 2>&1)"
}
# Bug: in a private repository, --anyway still ran the privacy check over --by and refused the home path in it.
t_relanywayprivate() {
  local O RUN
  anysetup
  anyprivate
}
# Bug: in a private repository, the release was refused for a terms file the host file names and no one can read.
t_relanywaynoterms() {
  local O RUN
  anysetup
  mkdir -p "$XDG_CONFIG_HOME/conveyor" && jq -n --arg t "$STUB/no-terms" '{terms: $t}' > "$XDG_CONFIG_HOME/conveyor/host.json" \
    && [ ! -e "$STUB/no-terms" ] && mkdir -p "$ST/release" && printf '# 1.1.0\n\n## Fixes\n\n- A fix\n' > "$ST/release/1.1.0.md" \
    || fail "the fixture could not be made"
  anyprivate
}
# Bug: the Board's Release anyway releases a head that moved since release-prep's suite failed, so a commit that suite
# never ran on goes out over it.
t_relanywaymoved() {
  local O RUN out
  anysetup
  out=$(loop release-prep 1.1.0 2>&1); [ $? = 1 ] || fail "release-prep did not fail on the red suite: $out"
  git -C "$R" commit -q --allow-empty -m 'fix: landed after the red run' && git -C "$R" push -q origin main || fail "the fixture could not be made"
  out=$(loop release-run anyway 1.1.0 --by 'Board user u' 2>&1) && grep -q "over release-prep's failed suite, by Board user u" <<<"$out" \
    || fail "release-run anyway did not start release --anyway: $out"
  relwait "the run did not end" '.step == "release" and .ended != null'
  jq -e --arg o "${O:0:12}" '.state == "refused" and .anyway == null and any(.reasons[]; contains("failed on \($o), not on"))' "$RUN" > /dev/null \
    || fail "--anyway on a moved head was not refused for it: $(cat "$RUN") $(cat "$T/$CASE/cards/release/run.log")"
  [ -z "$(git -C "$T/$CASE/origin" tag -l v1.1.0)" ] && ! grep -q '^release' "$STUB/gh-calls" && [ "$(wc -l < "$STUB/runs")" = 1 ] \
    || fail "the moved head was tested again or released: $(cat "$STUB/gh-calls")"
}
# Bug: `release-run stop` of a failed release-prep (its wait on its fix cards, relstopwaiting(), lib/fulltest.sh)
# marked the record stopped, and release keeps a failed suite to go over only from a failed release-prep (relstart()):
# `release --anyway` on the same commit was refused, as if no suite had failed. The stop keeps the failed suite.
t_relanywaystopped() {
  local O RUN out
  anysetup
  out=$(loop release-prep 1.1.0 2>&1); [ $? = 1 ] || fail "release-prep did not fail on the red suite: $out"
  out=$(loop release-run stop 2>&1) && grep -q 'no longer waits on its fix cards' <<<"$out" || fail "release-run stop did not stop the failed run's wait: $out: $(cat "$RUN")"
  out=$(loop release 1.1.0 --anyway --by 'the owner' 2>&1) || fail "after release-run stop, release 1.1.0 --anyway over release-prep's failed suite was refused: $out"
  jq -e --arg o "$O" '.state == "released" and .anyway == {sha: $o, files: ["a.test"], cases: ["breaks"], by: "the owner"}' "$RUN" > /dev/null \
    || fail "the release after the stop does not say it went over the failed suite: $(cat "$RUN")"
}
# relskipnotes <version>: cutsetup (release.test.sh) with release notes of <version> on main too.
relskipnotes() {
  cutsetup true
  printf '# %s\n\n## Fixes\n\n- A fix\n' "$1" > "$R/docs/releases/$1.md" && git -C "$R" add -A && git -C "$R" commit -qm "docs: the notes of $1" \
    && git -C "$R" push -q origin main || fail "the fixture could not be made"
  O=$(git -C "$R" rev-parse HEAD)
}
# fakeended: the stand-in run under way (fakerun, helpers/releaseparts.sh) has ended: gone, or a zombie this shell has not reaped.
fakeended() { local st; st=$(ps -o stat= -p "$FAKE" 2>/dev/null); [ -z "$st" ] || [[ $st == Z* ]]; }
# Bugs (issue 2070): `release-run skip <version> --by <who>` leaves the release-prep of that version running, so its
# suite holds the release lock and the release is refused; or it runs the suite all the same; or the release goes out
# without saying who released it with no suite: the record names them (the Foreman's status: status-relskip.test.sh),
# and the GitHub release's body is the notes alone.
t_relskip() {
  local O RUN out FAKE
  relskipnotes 9.9.9; fakerun '.version = "9.9.9"'
  out=$(loop release-run skip 9.9.9 --by owner 2>&1) || { kill "$FAKE" 2>/dev/null; fail "release-run skip 9.9.9 --by owner was refused: $out"; }
  fakeended && grep -qF 'the release run of 9.9.9 is stopped' <<<"$out" \
    || { kill "$FAKE" 2>/dev/null; fail "release-run skip 9.9.9 --by owner did not stop the release-prep of 9.9.9 under way: $out"; }
  [ ! -e "$STUB/full-at" ] && ! grep -q 'statuses' "$STUB/gh-calls" || fail "release-run skip 9.9.9 --by owner ran the suite or posted a status: $(cat "$STUB/gh-calls")"
  [ -n "$(git -C "$T/$CASE/origin" tag -l v9.9.9)" ] && grep -q '^release create v9.9.9 --verify-tag ' "$STUB/gh-calls" \
    || fail "release-run skip 9.9.9 --by owner did not tag and release v9.9.9: $out"
  jq -e --arg o "$O" '.state == "released" and .skipped.by == "owner" and (.skipped.at | fromdate | type == "number") and .sha == $o' "$RUN" > /dev/null \
    || fail "the record of release-run skip 9.9.9 --by owner does not keep skipped {by, at}: $(cat "$RUN")"
  # Bug (issue 2578): the body had a public "Released without the test suite" section after the owner's notes.
  [ "$(cat "$STUB/body")" = "$(cat "$R/docs/releases/9.9.9.md")" ] \
    || fail "the GitHub release's body of release-run skip 9.9.9 --by owner is not the notes alone: $(cat "$STUB/body" 2>&1)"
}
# relskipgate [<gh command>]: gh waits at that command, its first two words (release create when not given): it writes
# a line to the FIFO at (the caller's fd a reads it), then waits for a line on the FIFO go (the caller's fd g writes
# it). Sets a and g, which the case declares local.
relskipgate() {
  mv "$STUB/gh" "$STUB/gh.real" && mkfifo "$STUB/at" "$STUB/go" && exec {a}<> "$STUB/at" {g}<> "$STUB/go" || fail "the fixture could not be made"
  printf '%s\n' '#!/usr/bin/env bash' "[ \"\$1 \$2\" != $(printf %q "${1:-release create}") ] || { echo > \"\$STUB/at\"; read -r _ < \"\$STUB/go\"; }" 'exec "$STUB/gh.real" "$@"' > "$STUB/gh" # stub: gh waits at the command, so the caller ends or is answered while the release is under way
  chmod +x "$STUB/gh"
}
# relskipask [<env>=<value>...]: `foreman.sh ask alpha release-run skip 9.9.9 --by owner`, the Foreman's real ask of
# the record alpha ($R, taalpha, helpers/testaction.sh) with ASK_LIMIT 60 and the environment given. Sets out (its
# stdout) and rc; its stderr is in $STUB/ask.err.
relskipask() {
  taalpha
  out=$( (cd "$R" && unset CONVEYOR_FOREMAN_ASK && export CONVEYOR_CARDS=$T/$CASE/cards CONVEYOR_MAIN=$R ASK_LIMIT=60 \
    && exec env "$@" bash "$SRC/foreman/foreman.sh" ask alpha release-run skip 9.9.9 --by owner) 2> "$STUB/ask.err"); rc=$?
}
# Bug (issue 2977): release-run skip ran release in its caller's shell and process group, so a caller that ended first
# (the Foreman's ask, stopped at its limit by timeout, which signals the whole group, or by ssh) ended the release before
# it wrote its end: no GitHub release, and the record said running, then lost. Here the caller and its group are ended
# while the release waits in gh's release create; the release must still end, make the release and say released.
t_relskipcallerends() {
  local O RUN out c rd a g rc
  relskipnotes 9.9.9; RUN=$T/$CASE/cards/release/run.json
  relskipgate; mkfifo "$STUB/end" || fail "the fixture could not be made"
  # The caller, a process group of its own, as timeout makes it. Its fd 7, the write end of end, goes to each process
  # it starts: end reads EOF once the caller and the release run have both ended.
  ( exec 7> "$STUB/end"; CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards p_execsid bash "$SRC/conveyor.sh" release-run skip 9.9.9 --by owner > "$STUB/caller.out" 2>&1 ) &
  c=$!; exec {rd}< "$STUB/end"
  read -r -t 60 -u "$a" _ || { kill -TERM -- "-$c" 2>/dev/null; exec {rd}<&- {a}<&- {g}<&-; fail "release-run skip 9.9.9 did not reach its GitHub release: $(cat "$STUB/caller.out")"; }
  kill -TERM -- "-$c"; wait "$c"
  echo >&"$g"; read -r -t 60 -u "$rd" _; rc=$?; exec {rd}<&- {a}<&- {g}<&-
  [ "$rc" = 1 ] || fail "the release run of release-run skip 9.9.9 did not end within 60 s after its caller ended (read: $rc)"
  jq -e --arg o "$O" '.state == "released" and .ended != null and .skipped.by == "owner" and .sha == $o' "$RUN" > /dev/null \
    && grep -q '^release create v9.9.9 --verify-tag ' "$STUB/gh-calls" && [ -n "$(git -C "$T/$CASE/origin" tag -l v9.9.9)" ] \
    || fail "release-run skip 9.9.9 ended with its caller, not released: $(cat "$RUN" 2>&1)"
}
# Bug (issue 2977): the Foreman's ask of release-run skip gave its caller no line when release refused (the checkout
# not on main at the head of origin/main, as on 2026-12-05) after the ask's limit: the ask, stopped at its limit, ended
# the release in its process group before it printed or wrote the refusal. Here gh holds release at repo view (the
# visibility read, privmode(), after the checkout's check and before its refusal is printed) past CONVEYOR_RELSKIP_WAIT
# (1 s) and to the end of the ask (ASK_LIMIT 10 s): the ask must end 0 with the line that names the folder of the run's
# output, and the run, let go after the ask ended, must then refuse, with the refusal in that folder and the record.
# Without relskipgo() the ask is stopped at its limit with no line, and the run with it.
t_relskiprefusalsaid() {
  local O RUN out rc a g d lk
  relskipnotes 9.9.9; RUN=$T/$CASE/cards/release/run.json; git -C "$R" checkout -q -b other || fail "the fixture could not be made"
  # A wait that is no whole number of seconds over 0 is refused before a run starts: read -t 0 would answer at once.
  relskipask CONVEYOR_RELSKIP_WAIT=0
  [ "$rc" = 1 ] && grep -qF 'conveyor: release-run: CONVEYOR_RELSKIP_WAIT 0 is not a whole number of seconds over 0; nothing run' "$STUB/ask.err" \
    && [ ! -e "$RUN" ] \
    || fail "release-run skip 9.9.9 with CONVEYOR_RELSKIP_WAIT=0 was not refused before its run (exit $rc): $(cat "$STUB/ask.err")"
  relskipgate 'repo view'
  relskipask CONVEYOR_RELSKIP_WAIT=1 ASK_LIMIT=10
  d=$(sed -n 's/^conveyor: release-run: release 9\.9\.9 is running without the test suite, by owner; its output is in \(.*\) (out and err), and its end shows in foreman status$/\1/p' <<<"$out")
  [ "$rc" = 0 ] && [ -n "$d" ] && [ -d "$d" ] \
    || { echo >&"$g"; exec {a}<&- {g}<&-; fail "foreman.sh ask of release-run skip 9.9.9, off main, with its refusal after the ask's limit, did not end 0 with its running line (exit $rc): $out $(cat "$STUB/ask.err")"; }
  read -r -t 60 -u "$a" _ || { exec {a}<&- {g}<&-; fail "release-run skip 9.9.9 did not reach gh repo view: $(cat "$d/err")"; }
  # The barrier: the release run holds the release lock (rellock()) to its end; it is free once the run has ended. go
  # stays open to then: a line in a FIFO that no process has open is lost.
  echo >&"$g"; exec {lk}>> "$T/$CASE/cards/release/lock"
  flock -w 60 "$lk"; rc=$?; exec {lk}>&- {a}<&- {g}<&-
  [ "$rc" = 0 ] || fail "the release run of release-run skip 9.9.9 did not end within 60 s after gh went on"
  jq -e '.state == "refused" and .ended != null and any(.reasons[]; . == "the checkout is not on main at the head of origin/main")' "$RUN" > /dev/null \
    && grep -qF 'conveyor: release: refused, nothing tagged or released: the checkout is not on main at the head of origin/main' "$d/err" \
    && [ -z "$(git -C "$T/$CASE/origin" tag -l v9.9.9)" ] \
    || fail "release-run skip 9.9.9, off main and answered as running, did not end refused with the refusal in $d and its record: $(cat "$RUN" "$d/err" 2>&1)"
}
# Bug (review of issue 2977): release-run skip waited for the whole release (about 2 minutes on 2026-12-05), and the
# Foreman's ask is stopped at its limit (ASK_LIMIT, 45 s when not set), so its caller got no line. Here gh holds the
# release at release create past CONVEYOR_RELSKIP_WAIT (1 s), under the ask's limit: the ask must end 0 with the line
# that the release is running and the folder of its output, and the release must then end released, its release line
# in that folder. The ask's output is read to its end, as ssh reads it: a run that still holds it keeps the ask open.
t_relskipaskwaits() {
  local O RUN out rc a g d lk
  relskipnotes 9.9.9; RUN=$T/$CASE/cards/release/run.json
  relskipgate
  relskipask CONVEYOR_RELSKIP_WAIT=1
  d=$(sed -n 's/^conveyor: release-run: release 9\.9\.9 is running without the test suite, by owner; its output is in \(.*\) (out and err), and its end shows in foreman status$/\1/p' <<<"$out")
  [ "$rc" = 0 ] && [ -n "$d" ] && [ -d "$d" ] \
    || { echo >&"$g"; exec {a}<&- {g}<&-; fail "foreman.sh ask of release-run skip 9.9.9 with the release under way did not end 0 with its running line (exit $rc): $out $(cat "$STUB/ask.err")"; }
  read -r -t 60 -u "$a" _ || { exec {a}<&- {g}<&-; fail "release-run skip 9.9.9 did not reach its GitHub release: $(cat "$d/err")"; }
  # The barrier: the release run holds the release lock (rellock()) to its end; it is free once the run has ended. go
  # stays open to then: a line in a FIFO that no process has open is lost.
  echo >&"$g"; exec {lk}>> "$T/$CASE/cards/release/lock"
  flock -w 60 "$lk"; rc=$?; exec {lk}>&- {a}<&- {g}<&-
  [ "$rc" = 0 ] || fail "the release run of release-run skip 9.9.9 did not end within 60 s after gh went on"
  jq -e --arg o "$O" '.state == "released" and .ended != null and .skipped.by == "owner" and .sha == $o' "$RUN" > /dev/null \
    && grep -q '^conveyor: release: v9\.9\.9 is released at ' "$d/out" \
    || fail "release-run skip 9.9.9, answered as running, did not end released with its release line in $d: $(cat "$RUN" "$d/out" "$d/err" "$STUB/gh-calls" 2>&1)"
}
# #2148 (D2). Bug: release-run skip released the notes on main, though the owner saved an edit of them in the state
# folder. The edit goes into the release commit as docs/releases/9.9.9.md, over main's, and is the GitHub release's body.
t_relskipsaved() {
  local O RUN out t e=$'# 9.9.9\n\n## Fixes\n\n- A fix, as the owner edited it'
  relskipnotes 9.9.9; mkdir -p "$ST/release" && printf '%s\n' "$e" > "$ST/release/9.9.9.md" || fail "the fixture could not be made"
  out=$(loop release-run skip 9.9.9 --by owner 2>&1) || fail "release-run skip 9.9.9 --by owner with an edit saved was refused: $out"
  t=$(git -C "$T/$CASE/origin" rev-parse 'v9.9.9^{commit}') && [ "$(git -C "$T/$CASE/origin" show "$t:docs/releases/9.9.9.md")" = "$e" ] \
    || fail "release-run skip 9.9.9 did not write the edit saved in the state folder over main's docs/releases/9.9.9.md: $(git -C "$T/$CASE/origin" show "$t:docs/releases/9.9.9.md" 2>&1)"
  [ "$(head -n 5 "$STUB/body")" = "$e" ] || fail "the GitHub release's body of release-run skip 9.9.9 is not the edit saved: $(cat "$STUB/body" 2>&1)"
}
# Bugs (issue 2070): with no notes of the version on main, or with its tag there, release-run skip stops the run under
# way before release refuses, or tags all the same.
t_relskipnonotes() {
  local O RUN out FAKE v
  relskipnotes 9.9.8; fakerun '.version = "9.9.9"'
  for v in 9.9.9 1.0.0; do
    out=$(loop release-run skip "$v" --by owner 2>&1); [ $? = 1 ] || { kill "$FAKE" 2>/dev/null; fail "release-run skip $v --by owner was not refused: $out"; }
    if [ "$v" = 9.9.9 ]; then grep -qF "refused, nothing stopped, tagged or released: there are no release notes: $ST/release/9.9.9.md is missing or empty, and docs/releases/9.9.9.md is not on origin/main" <<<"$out"
    else grep -qF 'refused, nothing stopped, tagged or released: the tag v1.0.0 already exists' <<<"$out"; fi \
      || { kill "$FAKE" 2>/dev/null; fail "release-run skip $v --by owner does not say why it is refused: $out"; }
    ! fakeended && jq -e '.state == "running" and .version == "9.9.9"' "$RUN" > /dev/null \
      || { kill "$FAKE" 2>/dev/null; fail "the refused release-run skip $v --by owner stopped the run under way: $out: $(cat "$RUN")"; }
  done
  kill "$FAKE" 2>/dev/null
  # The checkout's tags too: a v9.9.9 left there makes the next try refused as already tagged.
  [ "$(git -C "$T/$CASE/origin" tag -l)" = v1.0.0 ] && [ "$(git -C "$R" tag -l)" = v1.0.0 ] && ! grep -q '^release' "$STUB/gh-calls" 2>/dev/null \
    || fail "a refused release-run skip tagged or released: origin $(git -C "$T/$CASE/origin" tag -l), checkout $(git -C "$R" tag -l), $(cat "$STUB/gh-calls" 2>&1)"
}
# Bug (issue 2070): after release-prep failed on an older commit, the record of the skip keeps that suite's failed
# cases, which the Foreman's status shows against the commit released.
t_relskipstale() {
  local O RUN out old
  relskipnotes 9.9.9; old=$(git -C "$R" rev-parse HEAD~1) RUN=$T/$CASE/cards/release/run.json
  mkdir -p "${RUN%/*}" && jq -n --arg s "$old" '{kind: "release", step: "release-prep", version: "9.9.9", since: "2026-01-01T00:00:00Z", ended: "2026-01-01T00:10:00Z",
    state: "failed", suiteResult: "failed", sha: $s, mode: "parallel", done: 2, failed: 1, cases: ["breaks"], files: {failed: ["a.test"]}, reasons: ["the suite failed"]}' > "$RUN" \
    || fail "the fixture could not be made"
  out=$(loop release-run skip 9.9.9 --by owner 2>&1) || fail "release-run skip 9.9.9 --by owner was refused: $out"
  jq -e --arg o "$O" '.state == "released" and .sha == $o and .skipped.by == "owner" and .cases == [] and .failed == 0 and .done == 0 and .red == null
    and .mode == null and .files == null and .suiteResult == null' "$RUN" > /dev/null \
    || fail "the record of release-run skip 9.9.9 --by owner keeps the failed suite of ${old:0:12} against ${O:0:12}: $(cat "$RUN")"
}
# Release 1.18.0. Bug: release-run skip took no --allow-commit, so a pushed commit with a privacy hit the owner keeps
# (only a history rewrite could remove it) stopped a release with no suite, with no way past it. The hit in a commit
# not named still stops it, and the release keeps the commits passed over and who said so, as release's (t_cutallow).
t_relskipallow() {
  local O RUN out a b AT=@
  relskipnotes 9.9.9; RUN=$T/$CASE/cards/release/run.json
  tune 'del(.privacy)' && echo PUBLIC > "$STUB/visibility" || fail "the fixture could not be made"
  a=$(git -C "$R" commit -q --allow-empty -m "fix: ask someone${AT}gmail.com" && git -C "$R" rev-parse HEAD) \
    && b=$(git -C "$R" commit -q --allow-empty -m "fix: ask other${AT}gmail.com" && git -C "$R" rev-parse HEAD) \
    && git -C "$R" push -q origin main || fail "the fixture could not be made"
  out=$(loop release-run skip 9.9.9 --by owner --allow-commit "${a:0:12}" 2>&1); [ $? = 1 ] \
    && grep -q "privacy check finds something in commits since v1.0.0: ${b:0:12} (run" <<<"$out" || fail "a hit in a commit not named was passed over, or the named one still refused: $out"
  [ -z "$(git -C "$T/$CASE/origin" tag -l v9.9.9)" ] || fail "a refused release-run skip --allow-commit was tagged"
  out=$(loop release-run skip 9.9.9 --by owner --allow-commit "${a:0:12}" --allow-commit 2>&1); [ $? = 2 ] && grep -q 'usage: conveyor.sh release-run' <<<"$out" \
    || fail "release-run skip with an --allow-commit that names no commit was taken: $out"
  out=$(loop release-run skip 9.9.9 --by owner --allow-commit "${a:0:12}" --allow-commit "${b:0:12}" 2>&1) || fail "release-run skip with only named, pushed hits was refused: $out"
  grep -qF "passes over its hits in $b $a, on origin/main, by owner" <<<"$out" && [ -n "$(git -C "$T/$CASE/origin" tag -l v9.9.9)" ] && [ ! -e "$STUB/full-at" ] \
    || fail "release-run skip did not say what it passed over, was not tagged, or ran the suite: $out"
  jq -e --arg a "$a" --arg b "$b" '.state == "released" and .skipped.by == "owner" and .allowed == {by: "owner", commits: [$b, $a]}' "$RUN" > /dev/null \
    || fail "the record of release-run skip does not keep the commits passed over and who said so: $(cat "$RUN")"
}

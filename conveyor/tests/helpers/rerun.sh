# SPDX-License-Identifier: Apache-2.0
# Case helpers from rerun.test.sh that other case files use too: each file that uses one sources this file.
# shellcheck disable=SC2034 # the names set here are read by the case files that source this file
. "$(dirname "${BASH_SOURCE[0]}")/wait.sh"

# A test command of three files and four cases ($STUB/cases) that does what CONVEYOR_TEST_RERUN asks: a file that
# passed is not run, of a file it names failed cases of, only those run, and else a case it names as ok is not run;
# a file a `changed` line selects runs whole: the file itself (a test file the session changed), or the one $STUB/map
# names for the changed file (`<file> <test file>`; `<file> all`: every file, as an "all" area); `<file> <test
# file>:<case>` adds that case alone, as the engine's runner runs the cases of an area; a `main` line (a file main
# changed) selects as a `changed` line does, every file being in its selection. Its log says why each file runs when
# it was given a list (TESTRUN why). $STUB/pre, when there is one, is sourced as each run begins. A file listed as passed runs
# only when the list also names failed cases of it, or a changed file selects a case of it. Its log says how many
# cases ran and, when it was given a list, how many passes it kept, not run (TESTRUN cases= and kept=), and names the
# cases of a file it runs only some of (TESTRUN case, as .conveyor/test-changed.sh does for the engine's runner). $STUB/plan says which case fails (`<run>
# fail <case>`; `<run> bare <case>`: its file fails naming no case), hangs (`<run> hang <case>`, cut at once as the clock cuts it) or hangs until the run's own clock cuts
# it (`<run> stall <case>`) on which run; $STUB/ran is each case run, as `<run> <case>`; and
# $STUB/rerun.<run> is what the loop gave that run to go by. A run of a card's failing cases on main (mainred.sh verdicts(), in
# a worktree under cards/mainrun/) is this command too ($STUB/mainrun-cmd), numbered by no count: its run is `main`
# (`main fail <case>`, `main <case>`, $STUB/rerun.main); there, as on a clean tree, only the files a `fail` line names run.
rerunsetup() {
  setup "$(jq -cs . <(issue 7 2026-01-01))"
  # Each rerunsince() of the case also runs its bash twin (rerunsh()), and fails when pylib.testsel's list differs (#2193).
  export CONVEYOR_PY_VERIFY=1
  # The stub runs each file's cases past a failed one (it does not read CONVEYOR_TEST_FAILFAST): it is a runner of the
  # rule Stop a card's tests at the first failure off. With the rule on, the run again runs each failed file whole
  # (t_failfastrerun, failfast.test.sh), and these cases' lists of what passed and what failed would have that line too.
  loop control rules failfast=off > /dev/null || fail "control rules failfast=off was refused"
  for i in 1 2 3; do echo "$GO" > "$STUB/review.$i"; done
  printf '%s\n' 'a.test one two' 'b.test flaky' 'c.test three' > "$STUB/cases"
  printf '%s\n' 'a.txt a.test' 'core.txt all' 'x.txt a.test:one' > "$STUB/map"
  printf '%s\n' "$@" > "$STUB/plan"
  wait_fn > "$STUB/test-cmd"; cat >> "$STUB/test-cmd" <<'EOF'
L=$CONVEYOR_TEST_LOG/run.log; RR=${CONVEYOR_TEST_RERUN:-/dev/null}
p=; [ ! -e "$STUB/perfile" ] || p=1 S=$CONVEYOR_TEST_LOG/stub
# With $STUB/perfile a run's files run side by side (filecmd(), lib/fileeach.sh): the run's number n is its first
# file's, which the others wait for (in $S/n), and a file with cases to run waits below for the files before it to end
# (each leaves $S/<its place>), so $STUB/ran has one file's cases at a time, in order, as a run one at a time has them.
case $PWD in */mainrun/*) n=main ;;
  *) if [ -n "$p" ] && [ "${CONVEYOR_TEST_N:-1}" != 1 ]; then wait_poll [ -s "$S/n" ]; n=$(cat "$S/n")
     else n=$(($(cat "$STUB/n" 2>/dev/null || echo 0) + 1)); echo "$n" > "$STUB/n"; [ -z "$p" ] || { mkdir -p "$S" && echo "$n" > "$S/n"; }; fi ;;
esac
[ "$RR" = /dev/null ] || cp "$RR" "$STUB/rerun.$n"
[ ! -f "$STUB/pre" ] || . "$STUB/pre"
rc=0; k=0; fs="a.test b.test c.test"; of=4; [ -z "$p" ] || { fs=$CONVEYOR_TEST_FILE; of=$(sed -n "s/^$fs //p" "$STUB/cases" | wc -w); }
for f in $fs; do
  fr=; fc=; dn=; w=
  while read -r kind ch; do
    m=$(awk -v c="$ch" '$1 == c {print $2}' "$STUB/map"); r="main changed $ch"; [ "$kind" = main ] || r="the card changed $ch"
    if [ "$ch" = "$f" ] || [ "$m" = "$f" ] || [ "$m" = all ]; then fr=1; w="$w$r|"; elif [ "${m%%:*}" = "$f" ]; then fc="$fc ${m#*:}"; w="$w$r|"; fi
  done < <(awk -F'\t' '$1 == "changed" || $1 == "main" {print $1, $2}' "$RR")
  if [ -n "$fr" ]; then cs=$(sed -n "s/^$f //p" "$STUB/cases")
  else
    cs=$(awk -F'\t' -v f="$f" '$1 == "fail" && $2 == f {print $3}' "$RR"); dn=1
    # On main's clean tree no change selects a file: only one a `fail` line names runs (a line naming no case: whole).
    [ "$n" != main ] || awk -F'\t' -v f="$f" '$1 == "fail" && $2 == f {e = 1} END {exit !e}' "$RR" || continue
    if [ -z "$cs" ] && grep -qxF "pass	$f" "$RR"; then [ -n "$fc" ] || continue; dn=
    elif [ -z "$cs" ]; then cs=$(sed -n "s/^$f //p" "$STUB/cases" | tr ' ' '\n' | grep -vxFf <(awk -F'\t' -v f="$f" '$1 == "ok" && $2 == f {print $3}' "$RR"))
    fi
    [ -z "$fc" ] || cs=$(sed -n "s/^$f //p" "$STUB/cases" | tr ' ' '\n' | grep -xFf <(printf '%s\n' $cs $fc))
  fi
  [ "$(echo $cs)" = "$(sed -n "s/^$f //p" "$STUB/cases")" ] || for c in $cs; do printf 'TESTRUN case\t%s\t%s\n' "$f" "$c" >> "$L"; done
  [ -z "$p" ] || for ((j = 1; j < ${CONVEYOR_TEST_N:-1}; j++)); do wait_poll [ -e "$S/$j" ]; done
  echo "== $f"; echo "== $f" >> "$L"; r=ok
  [ "$RR" = /dev/null ] || { [ -z "$dn" ] || w="${w}did not pass|"; tr '|' '\n' <<<"$w" | awk -v f="$f" 'length { printf "TESTRUN why\t%s\t%s\n", f, $0 }' >> "$L"; }
  for c in $cs; do
    k=$((k + 1)); echo "$n $c" >> "$STUB/ran"
    # A case that hangs, cut as the test run's clock cuts it once testTimeout has run out: ALRM to the run's `timeout`
    # (testonce(); the command's parent, or with $STUB/perfile the first of its parents that is that `timeout`, as the
    # file's own `timeout` is the stub's parent), which ends the run with exit 124. Sent here at once, so no case sits out the
    # clock's seconds.
    if grep -qxF "$n hang $c" "$STUB/plan"; then
      t=$PPID; [ -z "$p" ] || while [ "${t:-1}" -gt 1 ] && [[ $(ps -o args= -p "$t") != *"timeout --kill-after=30 "* ]]; do t=$(ps -o ppid= -p "$t" | tr -d ' '); done
      kill -ALRM $t; sleep 30 # sleep: until timeout ends the run
    fi
    ! grep -qxF "$n stall $c" "$STUB/plan" || sleep 30 # sleep: a case that hangs, ended only by the run's clock (testclock)
    if grep -qxF "$n fail $c" "$STUB/plan"; then echo "FAIL [$c]: wrong"; r=FAIL
    elif grep -qxF "$n bare $c" "$STUB/plan"; then echo "FAIL: wrong"; r=FAIL; else echo "ok $c"; fi
  done
  echo "-- $r $f" >> "$L"; [ $r = ok ] || rc=1
done
echo "TESTRUN cases=$k of=$of" >> "$L"; [ "$RR" = /dev/null ] || echo "TESTRUN kept=$((of - k))" >> "$L"
[ -z "$p" ] || { mkdir -p "$S" && : > "$S/${CONVEYOR_TEST_N:-1}"; }
exit $rc
EOF
  echo '. "$STUB/test-cmd"' > "$STUB/mainrun-cmd"
}
# rerunsetup's main as a card runs it (#374: each test file alone, through test.fileCommand): a.test, b.test and c.test
# are files of main, test files by the pack's tests.patterns, each linked to a.txt (the build's file), and the stub
# runs only the file the run gives it (CONVEYOR_TEST_FILE), its cases' count of its own (of), a run being counted
# ($STUB/n) at its first file (CONVEYOR_TEST_N). Without it the stub runs the three files at each call: only for a
# case that calls engine functions that give the run no count of files (TEST_GIVEN; mainred.sh verdicts() in
# mainlimit.test.sh's limitjudge; voidrun(), verdicts() and mainred() in voidrun.test.sh's t_voidcommand). A card's
# run (loop run, and tests() in rerunstep, on the worktree rerunwt makes) needs it: given one file there, a stub that
# reports three is stopped by watch() as a run of files it was not given, whenever watch() looks before the stub ends,
# as it did under the load of a whole-suite run (issue 769: a rebuilt card's second run stopped, with no test line;
# issue 1241: rerunwt's steps).
rerunfiles() {
  local f
  for f in a.test b.test c.test; do echo "$f" > "$R/$f"; done; git -C "$R" add a.test b.test c.test || fail "main's test files could not be staged"
  tune '.tests.patterns = ["*.test", "*.test.*"]'; linkset '{"a.txt": ["a.test", "b.test", "c.test"]}'; : > "$STUB/perfile"
}
ran() { sed -n "s/^$1 //p" "$STUB/ran" | tr '\n' ' ' | sed 's/ $//'; } # <run>: the cases it ran
# A card's test steps without the card: its worktree $T/$CASE/cards/c7 on main, its change staged, and the engine's
# own tests() (lib/testrun.sh), with the engine's libraries sourced as conveyor.sh sources them (as slots.test.sh's
# teststep does), run on it as card() runs it at each test step; a fix session is `rerunedit <edit>` between two
# steps. What tests() alone decides (what a run after a fix keeps, runs and is told) is proved so: a whole card run
# cost each case about 3 CPU s alone and twice that beside the file's other cases, a main run of its failing cases
# among it. (What a card adds around tests(): a pass on re-run on its test line and the Board, t_rerunpass; the main
# run and the fix session, t_rerunfail; the retry, t_rerunretry, in rerunkept.test.sh. A session that moved HEAD,
# t_rerunmoved, and the rebuild onto main, t_rerunrebuilt and t_rerunmergedoubt, are tests() on a worktree too.)
# The engine is sourced into the case's own shell at its first step alone (rerunload(), #3030), and each step is a
# fork of that shell. The case's shell keeps its own options and folder; each step takes the engine's (RERUNENG).
# names(), which reads the pack, runs at each step. `rerunstep <limit>` gives the step's first run that testTimeout
# and its later runs the pack's: a run that hangs is cut there, and the run again after it has the pack's time.
rerunedit() { (cd "$T/$CASE/cards/c7" && eval "$1") && git -C "$T/$CASE/cards/c7" add -A; } # <shell edit in the worktree>: the build's or a fix's edit, staged
rerunload() { # the engine's libraries, sourced as conveyor.sh sources them; RERUNENG: the options and folder they leave
  set -- run; HERE=$SRC; export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards
  eval "$(sed -n '/^\. "\$HERE\/lib\/portable.sh"/,/^\. "\$HERE\/lib\/records.sh"/p' "$SRC/conveyor.sh"; grep '^\. "\$HERE/lib/' "$SRC/commands/run.sh")" || return 1
  eval "$(local -p | sed 's/^declare -/declare -g -/')" # a library's `declare` without -g: global, as at a script's top level
  RERUNENG=$(set +o; shopt -p; printf 'cd -- %q\n' "$PWD")
}
rerunstep() { # [<testTimeout of the step's first run>]: exits as tests() returns; its test line's part of the run (testrec()) is in c7.testrec, a failure leaves its line's carried and partial part, as cardfailed() puts it (carriedrec()), in c7.failrec, and a pass leaves its part of the first run, as card() puts it (firstrun()), in c7.firstrun, and its times part (slowtests(), slowrec()) in c7.slowrec
  local o d=$PWD lim=${1:-} rc
  [ -n "${RERUNENG:-}" ] || { o=$(set +o; shopt -p); rerunload > /dev/null 2>&1 || fail "the engine's libraries could not be loaded"; eval "$o"; cd "$d" || fail "the case's folder $d"; }
  ( eval "$RERUNENG" && exec {LOGFD}>&2 || exit 1
    [ -z "$lim" ] || { eval "rerunonce() $(declare -f testonce | sed 1d)"; testonce() { local TEST_TIMEOUT=${lim:-$TEST_TIMEOUT}; lim=; rerunonce "$@"; }; }
    names || exit 1; tests "$T/$CASE/cards/c7"; rc=$?; testrec "$T/$CASE/cards/c7" "$rc" 0 > "$T/$CASE/cards/c7.testrec"
    [ $rc = 0 ] || { carriedrec "$T/$CASE/cards/c7" > "$T/$CASE/cards/c7.failrec"; exit $rc; }; firstrun "$T/$CASE/cards/c7" pass > "$T/$CASE/cards/c7.firstrun"
    slowtests "$T/$CASE/cards/c7"; slowrec "$T/$CASE/cards/c7" > "$T/$CASE/cards/c7.slowrec" ) > /dev/null 2>&1
}
rerunwt() { # <the build's edit> <plan line>...: rerunsetup's main and stubs, and the card's worktree with its change staged
  local b=$1; shift; rerunsetup "$@"; rerunfiles
  git -C "$R" worktree add -q --detach "$T/$CASE/cards/c7" || fail "the card's worktree could not be made"
  rerunedit "$b" || fail "the build's edit could not be staged"
}
tline() { st 'select(.step == "test" and .before == null) | tojson' | sed -n "$1p" | jq -r "$2"; } # <nth test line> <jq filter>

# SPDX-License-Identifier: Apache-2.0
# The parts of a card's test run (tests(), lib/testrun.sh) that say what it runs and keep what it ran: the times it
# records, the cases and runners of the card's list, the bug-card check's run and the run's
# clock, the runner's report and coverage, and the list of what the next run need not run again. Sourced by
# lib/testrun.sh.
# The times of a card's own run (README.md, The test step), recorded and shown; no file is held to a CPU time. A
# runner times each file it runs with a log line
# `TESTRUN sec<TAB><file><TAB><seconds><TAB><CPU seconds>` as the file ends, the last such line of a file counting,
# those of the run before a run again (<worktree>.times, tests()) first.
# Written: the times of each test file the change adds or
# modifies, {file, sec, cpu}, to <worktree>.timed, for its test line (timed); and the CPU seconds of every file the run
# timed, {file: cpu}, to <worktree>.cpus, for its test line (times); and the clock seconds of every file the run
# timed, {file: sec}, to <worktree>.clocks, for its test line
# (clocks: the snapshot's tests part, testspart()), a file timed by the clock only (a runner's report, reported())
# among them. A file the step ran only some cases of (partran()) has none of them: its time is an earlier step's, not
# this one's; it goes in <worktree>.partial, for its test line (partial).
slowtests() { # <worktree>
  local c t x y p
  rm -f "$1.timed" "$1.cpus" "$1.clocks" "$1.partial"
  c=$(git -C "$1" diff --cached --no-renames --name-status -z --diff-filter=AM HEAD 2>/dev/null \
    | jq -cRs 'split("\u0000") | . as $a | [range(0; length - 1; 2) | {key: $a[. + 1], value: $a[.]}] | from_entries') || return 1
  p=$(partran "$1") || return 1; printf '%s\n' "$p" > "$1.partial"
  # The map and the list go to jq as files: as an argument, a run that timed many files passes Linux's 128 KiB limit of one (#344).
  t=$(timed "$1" | jq -c --slurpfile p "$1.partial" '$p[0] as $p | with_entries(select(.key | IN($p[]) | not))') || return 1
  jq -c --slurpfile c <(printf '%s' "$c") '$c[0] as $c | [to_entries[] | select($c[.key] != null) | {file: .key} + .value]' <<<"$t" > "$1.timed" || return 1
  { IFS= read -r x && IFS= read -r y; } < <(jq -c '(with_entries(select(.value.cpu != null)) | map_values(.cpu)), map_values(.sec)' <<<"$t") \
    && printf '%s\n' "$x" > "$1.cpus" && printf '%s\n' "$y" > "$1.clocks"
}
# The files a run in <worktree> timed, {file: {sec, cpu}} (cpu null when no line of its run gives one): its runners'
# `TESTRUN sec` lines, those of the runs before a run after a fix session (<worktree>.oldtimes, tests()) first, then
# those of the run before a run again (<worktree>.times), then those of the runner's own report (<worktree>.reported,
# reported()), the last line of a file counting: a runner's own line wins, but a line with no CPU seconds keeps those an
# earlier line of its run gave (#2187). With own, the runs before a run after a fix session are left out: this step's.
timed() { # <worktree> [own]
  local l logs=(); mapfile -t logs < <(testlogs "$1")
  { [ "${2:-}" = own ] || { printf '\nTESTRUN run\t1\n'; cat "$1.oldtimes"; }; printf '\nTESTRUN run\t2\n'; cat "$1.times"; printf '\nTESTRUN run\t3\n'; cat "$1.reported"; for l in "${logs[@]}"; do printf '\n'; cat "$l"; done; } 2>/dev/null \
    | jq -cRn 'reduce (inputs | ({g: capture("^TESTRUN run\t(?<g>[123])$").g} // (capture("^TESTRUN sec\t(?<f>[^\t]+)\t(?<s>[0-9]+(\\.[0-9]+)?)(\t(?<c>[0-9]+(\\.[0-9]+)?))?$")
      | {f, sec: (.s | tonumber), cpu: (.c | tonumber? // null)}))) as $x ({g: null, t: {}}; if $x.g then .g = $x.g
      else .g as $g | .t[$x.f] |= {g: $g, sec: $x.sec, cpu: ($x.cpu // (if . != null and .g == $g then .cpu else null end))} end) | .t | map_values({sec, cpu})'
}
# The CPU seconds, summed, of test files <file>... run alone in <worktree> on a test slot (test.fileCommand), each as its
# runner times it (timed()); nothing when one of them has none. Fails when their run fails: a runner times a failed
# file too. The merge check of an Optimize card runs it (lib/speedproof.sh optproof()).
mergecpu() { # <worktree> <file>...
  printf 'fail\t%s\n' "${@:2}" > "$1.rerun" && tests "$1" test.fileCommand alone > /dev/null 2>&1 || return 1
  timed "$1" 2>/dev/null | jq -r '. as $t | [$ARGS.positional[] | $t[.].cpu?] | if all(.[]; type == "number") then add | . * 1000 | round / 1000 else empty end' \
    --args "${@:2}" 2>/dev/null
}
# The files the step in <worktree> ran some cases of and timed none of, as a JSON list: a `TESTRUN case` line of its
# logs or of the run before a run again (<worktree>.times, tests()) names them, and no `TESTRUN sec` line of this step
# does (timed own): a runner times no file it ran in part. A time of one on record is an earlier step's. The map of
# times goes to jq as a file, as in slowtests().
partran() { # <worktree>
  local o l=()
  o=$(timed "$1" own) || return 1
  mapfile -t l < <(testlogs "$1")
  { cat "$1.times" 2>/dev/null; [ ${#l[@]} = 0 ] || cat "${l[@]}" 2>/dev/null; } \
    | jq -cRn --slurpfile o <(printf '%s' "$o") '$o[0] as $o | [inputs | capture("^TESTRUN case\t(?<f>[^\t]+)\t") | .f | select($o[.] == null)] | unique'
}
# A whole-suite run's files, for the Tests page (the snapshot's tests part, testspart() of lib/testfiles.sh): a line
# for the run appended to $SUITERUNS, {time, how (full: the Board's full test suite, lib/fulltest.sh; release:
# release-prep's, commands/release-prep.sh), sha, wall (<wall seconds>, start to end, given for a run of every file not stopped at its limit: fullwall(), lib/fulllimit.sh; else null), files: {<file>: {result: ok or fail (its `-- ok|FAIL <file>` line;
# null with none), sec (its last `TESTRUN sec` line's), cpu (its last such line's that gives one), skipped and todo
# (its last `TESTRUN skip` line's; null with none)}}}, read from the times its runner's own
# report gave (<worktree>.reported, reported()), then the logs the run in <worktree> wrote (testlogs()) and its output
# (<worktree>.test), so a runner's own line wins. A run that names no file adds no line. Given <yield seconds> (the
# Board's full run: fullyield()), the line has yieldSec, the seconds it waited for the cards (null: no whole number).
suiterec() { # <worktree> <full | release> <commit> [<wall seconds>] [<yield seconds>]
  local logs=()
  mapfile -t logs < <(testlogs "$1")
  { [ ! -f "$1.reported" ] || cat "$1.reported"; cat "${logs[@]}" "$1.test"; } 2>/dev/null | sed 's/\x1b\[[0-9;]*m//g' | jq -cRn --arg t "$(clock)" --arg h "$2" --arg s "$3" --arg w "${4:-}" --arg y "${5-}" --arg yg "${5+set}" '
    reduce (inputs | (capture("^TESTRUN sec\t(?<f>[^\t]+)\t(?<s>[0-9]+(\\.[0-9]+)?)(\t(?<c>[0-9]+(\\.[0-9]+)?))?$")
        | {f, v: ({sec: (.s | tonumber)} + if .c then {cpu: (.c | tonumber)} else {} end)}),
      (capture("^TESTRUN skip\t(?<f>[^\t]+)\t(?<s>[0-9]+)\t(?<t>[0-9]+)$") | {f, v: {skipped: (.s | tonumber), todo: (.t | tonumber)}}),
      (capture("^-- (?<r>ok|FAIL) (?<f>.+)$") | {f, v: {result: (if .r == "ok" then "ok" else "fail" end)}})
      | select(.f | endswith(" (cached)") | not)) as $x ({}; .[$x.f] += $x.v)
    | select(length > 0) | {time: $t, how: $h, sha: $s, wall: (($w | select(test("^[0-9]+$")) | tonumber) // null), files: map_values({result: null, sec: null, cpu: null, skipped: null, todo: null} + .)} | if $yg == "" then . else .yieldSec = (($y | select(test("^[0-9]+$")) | tonumber) // null) end' 2>/dev/null | suiteappend
}
# Its test line's part: {timed: <worktree>.timed} when the run timed a test file the change adds or modifies,
# {times: <worktree>.cpus, clocks: <worktree>.clocks} when it timed any file (times is {} when each was timed by the
# clock only), and carriedrec()'s part, its partial list the one slowtests() saved (<worktree>.partial), else {}.
# A jq stopped at a missing file leaves carriedrec() a closed pipe: with SIGPIPE ignored, its write error goes nowhere.
slowrec() { # <worktree>
  jq -cn --slurpfile t "$1.timed" --slurpfile c "$1.cpus" --slurpfile k "$1.clocks" --slurpfile o <(carriedrec "$1" "$1.partial" 2>/dev/null) '(if $t[0] | length > 0 then {timed: $t[0]} else {} end)
    + (if ($c[0] | length > 0) or ($k[0] | length > 0) then {times: $c[0], clocks: $k[0]} else {} end)
    + $o[0]' 2>/dev/null || echo '{}'
}
# A card's test line's part, a passing (slowrec()) or a failed one (cardfailed(), lib/cardland.sh), for the files
# whose time on record is not this step's: {carried: [file]} for those its run kept as passed and did not run, though a
# run before timed them (<worktree>.oldfiles, tests()), their times on the line the earlier run's; and {partial: [file]}
# for those it ran some cases of and timed none of (partran(), or the list <partial file> holds when given). Else {}.
# The Tests page and its judge date a carried time by the latest earlier step that ran the file whole (HISTFROM,
# lib/testfiles.sh): a failed step that ran one case of it is not one, so its line names the file partial too.
carriedrec() { # <worktree> [<partial file>]
  local p
  if [ -n "${2:-}" ]; then p=$(jq -c 'if type == "array" then . else [] end' "$2" 2>/dev/null) || p='[]'
  else p=$(partran "$1" 2>/dev/null) || p='[]'; fi
  { jq -c 'if type == "array" and length > 0 then {carried: .} else {} end' "$1.oldfiles" 2>/dev/null || echo '{}'; } \
    | jq -c --slurpfile p <(printf '%s' "$p") '. + (if $p[0] | length > 0 then {partial: $p[0]} else {} end)' 2>/dev/null || echo '{}'
}
# The lines a test file ran of a file it read (`TESTRUN lines`), which a pass keeps too, and the readers of a change by
# them (cachereaders()): lib/testlines.sh.
. "${BASH_SOURCE[0]%/*}/testlines.sh" && . "${BASH_SOURCE[0]%/*}/suiterecord.sh" || return 1 # suiterecord.sh: suiterec()'s locked append (suiteappend())
# The test results cache ($TESTCACHE, cachesums(), cachekeep(), cachehits(), cacheoff()): lib/testcache.sh, sourced
# by lib/testrun.sh.
# listcmd()'s list fs with each test file added, run whole, whose last pass in $TESTCACHE read a file the staged change
# in <worktree> touches (#1619): one of its inputs, a folder it listed (an input that ends in /) that the change adds a
# file to or deletes one from, or a path it looked for that the change adds a file under (cachereaders()). Only files
# still there. The test map and the links still
# give the tests that have no pass on record; cacheoff() keeps off a file whose inputs are the same as at a pass. One
# already on the list with only some of its cases (TEST_CASES) runs whole: a case it does not name can read that file.
# READADD: the files it added, at most test.cardFiles (lib/cardlist.sh readcap()); READLINKS: how many of them are
# linked files (lk, listcmd()'s) the cap left out; READWHOLE: set when it made one run whole (listcmd() counts these);
# READFROM: `<file>\t<src>` of each file of READADD, src the first changed file whose readers hold it (pyreaders()'s
# from), for listreasons()' reader:<src>.
# sharedin <worktree> <changes>: of the files the change touches (name-status lines), those the test map marks as
# shared (mapread()'s shared: a source of an area that runs all tests, or one that more than half the mapped tests
# touch), one a line. The last pass of each test file read such a file (the engine's conveyor/tests/lib.sh, which
# each case file sources), so by the rule of the last passes its change is a run of the whole suite, which a card
# never makes: the release's whole run covers it, as for the map's own answer to such a change (testsel(): no test).
# lessshared <worktree> <changes>: the changes less those lines.
sharedin() {
  local tm
  tm=$(mapread "$1" 2>/dev/null) && [ -n "$tm" ] || return 0
  cut -f2 <<<"$2" | grep -xF -f <(jq -r '.shared // [] | .[] | strings' <<<"$tm" 2>/dev/null) | LC_ALL=C sort -u
}
lessshared() {
  local s
  s=$(sharedin "$1" "$2")
  if [ -z "$s" ]; then printf '%s\n' "$2"; else awk -F'\t' 'NR == FNR { s[$0] = 1; next } !($2 in s)' <(printf '%s\n' "$s") <(printf '%s\n' "$2"); fi
}
# The math is pylib.testsel readers' (pyreaders(), lib/testlines.sh, #2193). Not for a file most tests read (the test map's shared,
# sharedin(), above; READSHARED names them for the list's note, SHAREDREAD). Bug: a card that changed
# conveyor/tests/lib.sh ran 97 test files, 95 of them whole: each case file's last pass read it. Not a file a run would
# start with no case (NOCASEOFF, nocaseask()).
# shellcheck disable=SC2034,SC2154 # READWHOLE is read by listcmd() (lib/cardlist.sh), and lk is its own
readersin() { # <worktree>
  local f c rs=()
  READADD=(); READOUT=(); READCAP=''; READWHOLE=''; READLINKS=0; READSHARED=''; READFROM=''
  [ -s "$TESTCACHE" ] && c=$(git -C "$1" -c core.quotePath=false diff --cached --name-status --no-renames HEAD -- 2>/dev/null) && [ -n "$c" ] || return 0
  pyreaders "$1" "$c" || return 0
  READSHARED=$(jq -r '.shared[]' <<<"$READERS")
  [ "$(jq -r .read <<<"$READERS")" = true ] || return 0
  while IFS= read -r f; do # on the list with only some cases: it runs whole, as a case it does not name can read the file
    TEST_CASES=$(awk -F'\t' -v f="$f" '$1 != f' <<<"$TEST_CASES"); TEST_CASES=${TEST_CASES:+$TEST_CASES$'\n'}; READWHOLE=1
  done < <(jq -r '.whole[]' <<<"$READERS")
  mapfile -t rs < <(jq -r '.add[]' <<<"$READERS")
  readcap "${rs[@]}"; runnersout
  [ ${#READADD[@]} = 0 ] || READFROM=$(jq -r '.from // {} | to_entries[] | "\(.key)\t\(.value)"' <<<"$READERS" \
    | awk -F'\t' 'NR == FNR { a[$0] = 1; next } ($1 in a)' <(printf '%s\n' "${READADD[@]}") -)
}
# The cases of the test file <file> that the staged change in <worktree> adds or changes (listcmd(), #414), A to Z, one
# a line: by the case scan (CASESCAN, lib/testfiles.sh) of main's file (HEAD) and of the staged one, each case of the
# staged file that holds a line the change adds, or whose case in main's file holds a line the change takes out. A
# blank line is in no case and changes none. It fails, and the file runs whole, for a file main does not have (a new
# test file), a line the change adds or takes out that is not blank and is in no case (a helper or setup outside any
# case: the file's shared part), a case whose end the scan cannot find, or a change that leaves no case to run (it
# only takes cases out). Given <tree a> and <tree b>, the same of the change from <tree a> to <tree b> in place of
# HEAD and the staged file (rerunsince(): the tree last tested and the tree now).
owncases() { # <worktree> <file> [<tree a> <tree b>]
  local c a=${3:-HEAD} b=${4:-} d=(--cached "${3:-HEAD}")
  [ -z "$b" ] || d=("$a" "$b")
  git -C "$1" cat-file -e "$a:$2" 2>/dev/null || return 1
  c=$({ git -C "$1" show "$a:$2" | awk -f "$HERE/lib/shscan.awk" -f "$HERE/lib/casescan.awk" | sed 's/^/a\t/'
    git -C "$1" show "$b:$2" | awk -f "$HERE/lib/shscan.awk" -f "$HERE/lib/casescan.awk" | sed 's/^/b\t/'
    git -C "$1" diff -U0 --no-renames --no-color --no-ext-diff --no-textconv "${d[@]}" -- "$2" | sed 's/^/d\t/'; } 2>/dev/null | awk -F'\t' '
    # The line x of side s (a: the file at HEAD, b: the staged one) that the change takes out or adds, l.
    function at(s, x, l,   i, k) {
      if (substr(l, 2) ~ /^[ \t]*$/) return
      for (i = 1; i <= n[s]; i++) { k = s SUBSEP i; if (lo[k] <= x && x <= hi[k]) { if (nm[k] in has) hit[nm[k]] = 1; return } }
      whole = 1
    }
    $1 != "d" { if ($5 == 0) whole = 1; k = $1 SUBSEP (++n[$1]); nm[k] = $3; lo[k] = $4 + 0; hi[k] = $5 + 0; if ($1 == "b") has[$3] = 1; next }
    { l = substr($0, 3) }
    l ~ /^@@ / { split(l, h, " "); split(substr(h[2], 2), o, ","); split(substr(h[3], 2), w, ","); ol = o[1] + 0; nl = w[1] + 0; ih = 1; next }
    !ih { next }
    l ~ /^-/ { at("a", ol++, l); next }
    l ~ /^\+/ { at("b", nl++, l); next }
    END { if (whole || !ih) exit 1; for (c in hit) { print c; m++ }; exit m ? 0 : 1 }') || return 1
  LC_ALL=C sort <<<"$c"
}
# Why <command> cannot be given a list of test files in the form test.list <form> names (the run before a push,
# pushtests(), lib/push.sh): no test.list, none, placeholder with no `{files}` in the command, or args with a command
# that already names the test files its runner runs (testrunner()). Nothing when it can (runner: pushtests() says).
listwhy() { # <worktree> <command> <form>
  local s
  if [ -z "$3" ]; then echo 'test.list is not set, so the test command takes no list'
  elif [ "$3" = none ]; then echo 'test.list is none: the test command takes no list'
  elif [ "$3" = placeholder ] && [[ $2 != *'{files}'* ]]; then echo 'test.list is placeholder, and test.command has no {files}'
  elif [ "$3" = args ] && s=$(testrunner "$2" "$1") && [[ $s == named* ]]; then
    echo "test.list is args, and test.command already names the tests it runs (${s##* }): use placeholder"
  fi
}
# The reason a card stops at its test step, or its bug-card check fails (NARROW), with <why>; with bare, without the
# setting that fixes it (the part after its first `;`).
narrowstop() { # <why> [bare]
  local t=$NARROW
  [ -z "${2:-}" ] || t=${t%%;*}
  printf '%s\n' "${t//'<why>'/"$1"}"
}
# The pack's suite runners (SUITERUNNERS, runnerfiles() in lib/prompts.sh) that the list <file> (CONVEYOR_TEST_RERUN)
# names on a `fail` line, a leading ./ taken off, one a line; each such line is taken off the list (#382:
# a runner run as a card's test runs the whole suite). Prints nothing, and leaves the list as it is, when it names none.
runnersoff() { # <list file>
  local rs
  [ -s "$1" ] || return 0
  names > /dev/null 2>&1 || :
  [ -n "${SUITERUNNERS:-}" ] || return 0
  rs=$(awk -F'\t' '$1 == "fail" { sub(/^\.\//, "", $2); print $2 }' "$1" | grep -xF -f <(printf '%s\n' "$SUITERUNNERS") | sort -u) || return 0
  R=$rs awk -F'\t' 'BEGIN { n = split(ENVIRON["R"], a, "\n"); for (i = 1; i <= n; i++) r[a[i]] = 1 }
    { f = $2; sub(/^\.\//, "", f) } $1 == "fail" && (f in r) { next } { print }' "$1" > "$1.new" && mv -f "$1.new" "$1"
  printf '%s\n' "$rs"
}
# listcmd()'s list fs with each suite runner (SUITERUNNERS) on it taken off, a leading ./ taken off each path; adds
# each one taken off to RUNOFF (#382).
runnersout() {
  local x
  [ ${#fs[@]} != 0 ] && [ -n "${SUITERUNNERS:-}" ] || return 0
  x=$(printf '%s\n' "${fs[@]#./}" | grep -xF -f <(printf '%s\n' "$SUITERUNNERS") | sort -u) || return 0
  mapfile -t fs < <(printf '%s\n' "${fs[@]#./}" | grep -vxF -f <(printf '%s\n' "$x"))
  RUNOFF=$(printf '%s\n' "${RUNOFF:-}" "$x" | grep . | sort -u)
}
# The output line of each runner <paths> (one a line) names, taken off a card's list (runnersoff(), listcmd()).
runnernote() { # <paths>
  local x; while IFS= read -r x; do [ -z "$x" ] || echo "conveyor: $x is left off the card's list: $RUNNERFIX"; done <<<"$1"
}
# The command a run of the test files <file>... in <worktree> gives each of them (filecmd()) when the pack sets no
# test.fileCommand (tests(), listcmd(), mainred.sh repairproof()): Conveyor's own runner, lib/filerun.sh, which runs a file with
# its language's runner from its package. Fails when that has no runner for one of them, printing the reason a run
# stops with (NORUNNER), which names the first such file.
ownrunner() { # <worktree> <file>...
  local w=$1 f r why; shift
  for f; do
    r=$(cd "$w" && bash "$HERE/lib/filerun.sh" --which "$f" 2>&1) && continue
    why=${NORUNNER//'<file>'/"$f"}; printf '%s\n' "${why//'<reason>'/"$r"}"; return 1
  done
  printf 'bash %q\n' "$HERE/lib/filerun.sh"
}
# The command tests() gives each test file when the pack sets no test.fileCommand: ownrunner()'s, except on a run that
# checks whether main fails a file (TEST_PACKONLY set: mainred.sh verdicts(), redrun(); #1275). Such a run marks main
# red, so it runs the file the way the pack's test command does: test.command given the file as test.list says
# (args: its path at the end; placeholder: in place of `{files}`; env: in CONVEYOR_TEST_FILES), in the shape
# filecmd() gives it the path. Conveyor's own runner is not the pack's way (a TypeScript file it gives node without
# the project's loader fails to load). Fails, printing why, when the test command cannot be given one file
# (listwhy(), or test.list runner).
nofilecmd() { # <worktree> <file>...
  local tc lm why
  [ -n "${TEST_PACKONLY:-}" ] || { ownrunner "$@"; return; }
  packget test.command tc test.list lm 2>/dev/null || { echo 'the pack could not be read'; return 1; }
  why=$(listwhy "$1" "$tc" "$lm")
  [ -n "$why" ] || [ "$lm" != runner ] || why='test.list is runner, so the test command reads the whole list itself'
  [ -n "$why" ] || [ -n "$tc" ] || why='the pack sets no test command'
  [ -z "$why" ] || { printf 'the pack sets no test.fileCommand, and its test command cannot be given one test file (%s), so the file did not run on main the way the pack runs it\n' "$why"; return 1; }
  case $lm in
    args) printf '%s\n' "$tc" ;;
    placeholder) printf 'packfile() {\n%s\n}; packfile\n' "${tc//'{files}'/'"$1"'}" ;;
    env) printf 'packfile() {\nexport CONVEYOR_TEST_FILES=$1\n%s\n}; packfile\n' "$tc" ;;
    *) printf 'the pack sets no test.fileCommand, and its test.list, %s, is no form a test file can be given in\n' "$lm"; return 1 ;;
  esac
}
# A run file by file (filecmd(), lib/testrun.sh) whose invocations before the k-th reported more than k - 1 test
# files: one ran files it was not given, even when it ended, and the next began, between two looks of watch()
# (lib/session.sh, for a run given TEST_GIVEN files: tests() and bugrun() below). What they reported is counted
# (testprogress()) from the logs as they were when the k-th began: its `files` log up to that `== <file>` line, each
# other log up to the size its `=@ <bytes> <log>` line gives. Each k after the first and after <read> (how many a
# call before read) is read once. The first that is over writes <worktree>.wide, the count, then the file that ran
# just before it on a second line; fails when none is, and prints how many it has read.
# A card's run starts its files side by side (fileeach() side, lib/fileeach.sh), so a file can begin before the one
# begun ahead of it reports it, and a file whose run ran another file of the list is over at no begin. A runner names
# a file once a run of it, in one of its logs (as testfails() and suiteprog() read them): a file the logs other than
# `files` name (`-- ok|FAIL <file>`), all of them together, more times than the run began it (its `== <file>` lines in
# `files`) was run by another file's run too, whether that run wrote to the same log or to one of its own. That writes
# <worktree>.wide too: how many times the logs named it, the file, then `begun <n>`, the times the run began it.
wideeach() { # <worktree> [read]
  local lg=$1.testlog/files k=0 line pre='' fs=() i n d prev='' rc=1 ls=()
  [ -s "$lg" ] || { echo "${2:-0}"; return 1; }
  while IFS= read -r line; do
    case $line in
      '=@ '*) line=${line#=@ }; fs+=("${line%% *}" "${line#* }"); continue ;;
      '== '*) k=$((k + 1))
        if [ "$k" -gt 1 ] && [ "$k" -gt "${2:-0}" ] && d=$(mktemp -d 2>/dev/null); then
          printf '%s' "$pre" > "$d/files"
          for ((i = 0; i < ${#fs[@]}; i += 2)); do [[ ${fs[i]} =~ ^[0-9]+$ ]] && [ "${fs[i + 1]}" != files ] && head -c "${fs[i]}" "$1.testlog/${fs[i + 1]}" > "$d/${fs[i + 1]}" 2>/dev/null; done
          n=$(testprogress -w "$1" /dev/null "$d"/* | jq -r '.run + (.over // 0)' 2>/dev/null); rm -rf "$d"
          [[ $n =~ ^[0-9]+$ ]] && [ "$n" -gt $((k - 1)) ] && printf '%s\n%s\n' "$n" "$prev" > "$1.wide" && rc=0 && break
        fi
        fs=(); prev=${line#== } ;;
    esac
    pre+=$line$'\n'
  done < "$lg"
  [ $rc = 0 ] || mapfile -t ls < <(find "$1.testlog" -maxdepth 1 -type f ! -name files 2>/dev/null | sort)
  if [ ${#ls[@]} -gt 0 ] && line=$(awk 'FNR == 1 { n++ } { gsub(/\033\[[0-9;]*m/, "") }
      n == 1 { if (sub(/^== +/, "")) { sub(/[ \r]+$/, ""); if ($0 != "") b[$0]++ }; next }
      /^-- (ok|FAIL) / { k = $0; sub(/^-- (ok|FAIL) +/, "", k); sub(/[ \r]+$/, "", k); while (sub(/ +[0-9][0-9.]*m?s$/, "", k)) ;
        if ((k in b) && ++c[k] > b[k]) { printf "%d\n%s\nbegun %d\n", c[k], k, b[k]; exit } }' "$lg" "${ls[@]}" 2>/dev/null) && [ -n "$line" ]; then
    printf '%s\n' "$line" > "$1.wide"; rc=0
  fi
  [ $rc = 0 ] || echo "$k"; return $rc
}
# One run of the bug-card check in <worktree>: the files <file>... each alone through test.fileCommand, each a `fail`
# line of the run's list (CONVEYOR_TEST_RERUN), its stdin from /dev/null (fileeach()); a `<file><TAB><case>` in place
# of a file runs that case of it alone (followups.sh mainholds()), as its `fail` line names it. A file that runs past its own
# time limit (its `# timeout:` line: filecmd()) is stopped, and the output says so; one still running when the run's
# own limit (the testTimeout setting) stops the run is named by the run's clock (testclock(), TEST_LATE), and the output
# ends with a line saying the run's limit stopped it. Each file a limit stopped is named in <worktree>.late, a line
# each, `<seconds><TAB><file>`, with the run's limit after a second tab for the second (its line first);
# bugproof.sh notlate() counts each as no failing test.
bugrun() { # <worktree> <file>...
  local w=$1 rc TEST_LATE=1; shift
  rm -f "$w.late"
  printf 'fail\t%s\n' "$@" > "$w.rerun" && tests "$w" test.fileCommand alone; rc=$?
  [ ! -s "$w.late" ] || latesaid "$w" >> "$w.test"
  sed -n 's/^conveyor: \(.*\) timed out: it ran past its time limit, \([0-9]*\) s, and it was stopped there\(; the limit is .*\)\{0,1\}$/\2\t\1/p' "$w.test" 2>/dev/null >> "$w.late"
  [ -s "$w.late" ] || rm -f "$w.late"
  return $rc
}
# The line that says a file of the bug-card check's run timed out (<worktree>.late, testclock()).
latesaid() { # <worktree>
  local n f r
  [ -s "$1.late" ] && IFS=$'\t' read -r n f r < "$1.late" || return 1
  if [ -n "$r" ]; then printf "conveyor: %s timed out: the run's time limit, %s s (testTimeout), stopped the run after the file ran %s s\n" "$f" "$r" "$n"
  else printf 'conveyor: %s timed out: it ran past its time limit, %s s, and the run was stopped there\n' "$f" "$n"; fi
}
# The bug-card check's result line for a run whose file timed out (<worktree>.late) and another file failed: the
# timed-out file is no failing test, so it is no proof (bugproof.sh testfailed()).
latecount() { # <worktree>
  local n f r
  [ -s "$1.late" ] && IFS=$'\t' read -r n f r < "$1.late" || return 0
  if [ -n "$r" ]; then printf "%s timed out: the run's time limit, %s s, stopped it after it ran %s s. A test that a time limit stops is no failing test, so it is no proof.\n" "$f" "$r" "$n"
  else printf '%s timed out: it ran past its time limit, %s s, and was stopped. A test that a time limit stops is no failing test, so it is no proof.\n' "$f" "$n"; fi
}
# The times the runner's own report gives (the pack's test.report: format, and path, a file or folder from the
# worktree, else <worktree>.report (and each file's <worktree>.report.<n> of a card's run) when its env or args has
# <file> (reportask()), else the run's output, <worktree>.test
# (go test -v's, which env GOFLAGS asks for);
# conveyor/README.md, Test file times), as `TESTRUN sec` lines with clock seconds only
# (tools/testreport.py), in <worktree>.reported: of the report files written since <start>, so one an earlier run left
# is not read. None when the pack names no format.
reported() { # <worktree> <the run's start, epoch seconds>
  local f p e a ps
  rm -f "$1.reported"
  packget test.report.format f test.report.path p test.report.env e test.report.args a 2>/dev/null && [ -n "$f" ] || return 0
  if [[ $e$a == *'<file>'* ]]; then p=$1.report; elif [ -z "$p" ]; then p=$1.test; elif [[ $p != /* ]]; then p=$1/$p; fi
  ps=("$p"); [ "$p" != "$1.report" ] || for e in "$1".report.[0-9]*; do [ ! -e "$e" ] || ps+=("$e"); done
  python3 -I "$CODE/tools/testreport.py" "$f" "$1" "$2" "${ps[@]}" > "$1.reported" 2>/dev/null || rm -f "$1.reported"
}
# The changed lines no test reached, from the coverage report a card's run already writes (the pack's
# test.coverage: format and path, a file or folder from the worktree; conveyor/README.md, Changed lines no test
# reached), in <worktree>.uncovered for its test line (testrec()): the lines the staged patch adds that the report
# names and no report hit (tools/uncovered.py), or why they are unknown. Only the report files written since <start>
# are read, with the first run's that covkeep() kept when the run ran again. None when the pack names no format. A
# lead for the reviewer: it never fails a run, and starts none.
uncovered() { # <worktree> <the run's start, epoch seconds>
  local f p ps
  rm -f "$1.uncovered"
  packget test.coverage.format f test.coverage.path p 2>/dev/null && [ -n "$f" ] || return 0
  [[ $p == /* ]] || p=$1/$p
  ps=("$p"); [ ! -d "$1.covfirst" ] || ps+=("$1.covfirst")
  git -C "$1" -c core.quotePath=false diff --cached -U0 --no-renames --no-color HEAD -- 2>/dev/null \
    | python3 -I "$CODE/tools/uncovered.py" "$f" "$1" "$2" "${ps[@]}" > "$1.uncovered" 2>/dev/null \
    || printf '{"unknown":"the coverage report could not be read"}\n' > "$1.uncovered"
}
# A card's run that runs again (tests()): its first run's coverage report, which the run again may write over at the
# same path (the pack's test.coverage.path), copied with its file times into <worktree>.covfirst for uncovered(), so
# the lines the first run's tests reached stay reached. None when the pack names no format or no report is there.
covkeep() { # <worktree>
  local f p
  rm -rf "$1.covfirst"
  packget test.coverage.format f test.coverage.path p 2>/dev/null && [ -n "$f" ] || return 0
  [[ $p == /* ]] || p=$1/$p
  [ ! -e "$p" ] || { mkdir "$1.covfirst" && cp -Rp "$p" "$1.covfirst/"; } 2>/dev/null || rm -rf "$1.covfirst"
}
# What the next run of the card need not run again (tests()), in <worktree>.rerun: a line `change\t<id>` (the hash of
# the staged diff), `base\t<HEAD>` and `tree\t<the index's tree>` (what rerunsince() compares), then `pass\t<file>` for
# each file that passed in this run or one before it, `ok\t<file>\t<case>` for each case that passed in a file that
# did not (in this run or one before it), and `fail\t<file>\t<case>` for each case that failed in this run, or `fail\t<file>` (no case: it runs whole) for a file
# that failed naming no case when no `fail` line names a case of it, so a Spine's list (failsleft()) brings it back (bug: it had no line). A file with no line (it never finished or never began) runs whole. Of a file that ran in this run,
# case by case, what the list said before goes only where this run says otherwise: a case that failed now is no
# longer kept as passed, and every other case it kept still is (a run after a fix runs a few cases of the engine's
# runner, and the runner's cases it did not run stay kept). A file `pass` before that now failed naming its cases keeps
# its `pass` line beside their `fail` lines: the command runs those cases alone. A file that now failed naming no case
# or never finished, when the run's log names the cases it selected of it (`TESTRUN case\t<file>\t<case>`, a file
# run in part), loses only what it kept of those cases: its `ok` lines of them go, and a `pass` line stays beside a
# `fail` line for each of them that did not print `ok` now, so its other cases, which did not run (a fix's run of the
# cases of the files the fix changed, then the run's timeout), stay kept. Else (a file run whole, or a log that names
# no case) it keeps no `pass` line, nor, in a run that was given `changed` lines (rerunsince()), its `ok` lines.
# With no HEAD or tree (git write-tree failed, as under load) it keeps no list: the next run could not compare the
# trees, so it drops its kept rerun list (tests() testkeep()) and runs the card's selection (still excluding flaky cases and valid cache hits).
rerunlist() { # <worktree> <the staged change's id> <testfails() of the run> <HEAD> <tree>
  local old ran='' sel='' logs=() ch=''
  [ -n "${4:-}" ] && [ -n "${5:-}" ] || { rm -f "$1.rerun"; return 0; }
  ! grep -q $'^changed\t' "$1.rerun" 2>/dev/null || ch=1
  mapfile -t logs < <(testlogs "$1")
  if [ ${#logs[@]} != 0 ]; then
    ran=$(cat "${logs[@]}" 2>/dev/null | sed -n 's/^== //p'); sel=$(cat "${logs[@]}" 2>/dev/null | sed -n 's/^TESTRUN case\t//p')
  fi
  old=$(jq -rRn --rawfile ran <(printf '%s' "$ran") --rawfile sel <(printf '%s' "$sel") --arg ch "$ch" --slurpfile r <(printf '%s' "$3") '
    $r[0] as $r | ($ran | split("\n") | map(select(. != ""))) as $ran
    | ($sel | split("\n") | map(select(. != "") | split("\t"))) as $sel
    | inputs | split("\t") | select(.[0] == "pass" or .[0] == "ok") | . as [$k, $f, $c]
    | [$r.files[]? | select(.file == $f)] as $fl | [$fl[].cases[].name | [.] | @tsv] as $n
    | [$sel[] | select(.[0] == $f) | .[1]] as $s
    | if IN($ran[]; $f) | not then join("\t")
      elif IN($r.passed[]?; $f) then empty
      elif $fl != [] and $n != [] then select($k == "pass" or (IN($n[]; $c) | not)) | join("\t")
      elif $s == [] then select($k == "ok" and $ch == "") | join("\t")
      elif $k == "ok" then select(IN($s[]; $c) | not) | join("\t")
      else join("\t"), ($s - [$r.okcases[]? | select(.file == $f) | .cases[] | [.] | @tsv] | unique | .[] | "fail\t\($f)\t\(.)") end' "$1.rerun" 2>/dev/null)
  { printf 'change\t%s\nbase\t%s\ntree\t%s\n' "$2" "${4:-}" "${5:-}"
    { sed -n 's/^pass\t//p' <<<"$old"; jq -r '.passed[]?' <<<"$3"; } | sort -u | sed 's/^/pass\t/'
    { sed -n 's/^ok\t//p' <<<"$old"; jq -r '.okcases[]? | .file as $f | .cases[] | "\($f)\t\([.] | @tsv)"' <<<"$3"; } | sort -u | sed 's/^/ok\t/'
    { { jq -r '.files[] | .file as $f | .cases[] | "\($f)\t\([.name] | @tsv)"' <<<"$3"; sed -n 's/^fail\t//p' <<<"$old"; } | awk '!s[$0]++'; jq -r '.files[] | select((.cases // []) == []) | .file' <<<"$3"; } | awk -F'\t' 'NF > 1 { f[$1] = 1; print; next } !($1 in f) && !s[$1]++' | sed 's/^/fail\t/'
  } > "$1.rerun.new" && mv -f "$1.rerun.new" "$1.rerun"
}
# After settle fits the card onto a new base, compare its staged diff instead of the whole tree.
# A moving main can leave the card's HEAD behind, so compare the branch tip too.
prekeep() { # <worktree>
  local base=${PREPASS[0]} tip paths='' touched='' triggers helpers tm files='' force='' file name reads nc
  nc=$(tc_nocache) || return 1
  if [ -n "$mw" ] || [ "$r" != 0 ] || [ "$p" != "${PREPASS[5]}" ] ||
    { [ "$b" = "$base" ] && [ "$t" != "${PREPASS[1]}" ]; }; then
    touched=${PREPASS[2]}
  else
    tip=$(git -C "$1" rev-parse --verify "refs/heads/$BRANCH") || return 1
    if [ "$tip" != "$base" ] || [ "$b" != "$base" ]; then
      paths=$(treediff "$1" "$base" "$tip") || return 1
      if [ "$b" != "$base" ] && [ "$b" != "$tip" ]; then
        paths+=$'\n'$(treediff "$1" "$base" "$b") || return 1
      fi
      packget test.triggers triggers test.spineHelpers helpers || return 1
      tm=$(mapread "$1") || { echo "$tm" >&2; return 1; }
      touched=$(jq -Rn -r --argjson tr "${triggers:-[]}" --argjson h "${helpers:-[]}" --slurpfile m <(printf '%s' "$tm") \
        --rawfile all <(printf '%s' "${PREPASS[2]}") --rawfile reads <(printf '%s' "${PREPASS[3]}") "$SHAREDJQ"'
        [inputs | select(. != "")] as $p | $m[0] as $m
        | if any($p[]; shared or IN($tr[], $h[], $m.shared[]?, ".conveyor/project.json", ".conveyor/test-links.json"))
          then $all else $p[], ($p[] | $m.sources[.][]?),
          ($reads | split("\n")[] | split("\t") | select(any(.[2:][]; IN($p[]))) | .[1]) end' <<<"$paths") || return 1
      touched+=$'\n'$(printf '%s\n' "$paths" | sed 'p;s/^/main:/' | linksto "$1" all | cut -d'#' -f1) || return 1
      if [ -n "${PREPASS[4]}" ] && [ -s "$1.deps/.stored" ]; then
        local TC_BATCH
        TC_BATCH=$(mktemp) || return 1
        while IFS=$'\t' read -r file name; do
          [[ $name == "$(tc_key "$file")"-* && $name != */* ]] || { rm -f "$TC_BATCH"; echo "invalid manifest name for $file" >&2; return 1; }
          if ! reads=$(tc_lines "$ST/testcache/v1/$name" check "$1") || ! tc_clean "$paths" <<<"$reads"; then
            touched+=$'\n'$file
          fi
        done < "$1.deps/.stored"
        rm -f "$TC_BATCH"
      fi
    fi
  fi
  while IFS= read -r file; do
    if grep -qxF -- "$file" <<<"${PREPASS[2]}"; then
      if grep -qxF -- "$file" <<<"$touched"$'\n'"$nc"; then
        force+=$file$'\n'
      elif grep -qxF -- "pass"$'\t'"$file" "$1.rerun"; then
        continue
      fi
    fi
    files+=${files:+$'\n'}$file
  done <<<"$TEST_FILES"
  TEST_FILES=$files
  [ -n "$force" ] || return 0
  # A whole-file retry takes precedence over case filters and cache hits.
  [ -e "$1.rerun" ] || : > "$1.rerun" || return 1
  awk -F'\t' 'FILENAME == ARGV[1] { f[$0] = 1; next }
    !($1 ~ /^(pass|ok|fail|off)$/ && ($2 in f))
    END { for (i in f) print "fail\t" i }' <(printf '%s' "$force") "$1.rerun" > "$1.rerun.new" &&
    mv -f "$1.rerun.new" "$1.rerun" && keptprune "$1"
}
# What a card's run that passed passed (tests()), kept on its <worktree>.ready (tested(), lib/claim.sh): <worktree>.passed,
# {units, cases}. units: each test file the run passed, as `<file>`, or, of a file whose log lines `ok <case>` name
# its cases, as `<file><TAB><case>` for each case; with what the run's list (<worktree>.rerun) kept as passed, and a
# file passed whole standing for its cases. A run whose command wrote no log is one file, the command (test.command).
# cases: how many cases the run ran and kept (testrec()), null when its runner does not say.
# kept: for the test line of a later reuse of this pass (testcache.sh reusedrec()), each file of units that
# <worktree>.keptat names, with the runs that passed it there (keptadd()): never a file of <worktree>.rerun the card
# did not select, nor a commit set later (tested() after a rebuild of only documentation, with no run).
passlist() { # <worktree>
  local f cmd
  if [ -n "$(testlogs "$1")" ]; then f=$(testfails "$1.test" 0) || return 1
  else packget test.command cmd && f=$(jq -cn --arg c "$cmd" '{passed: [$c], passcases: [], okcases: []}') || return 1; fi
  { awk -F'\t' '$1 == "pass" {print $2} $1 == "ok" {print $2 "\t" $3}' "$1.rerun" 2>/dev/null
    jq -r '((.passcases + .okcases)[] | .file as $f | .cases[] | "\($f)\t\([.] | @tsv)"), (.passed - [.passcases[].file])[]' <<<"$f"
  } | jq -cRn --slurpfile x <(testrec "$1" 0 0) --slurpfile k <(jq -c objects "$1.keptat" 2>/dev/null) '$x[0] as $x | [inputs | select(. != "")] | unique as $u | [$u[] | select(contains("\t") | not)] as $w
    | {units: [$u[] | select((contains("\t") | not) or (split("\t")[0] | IN($w[]) | not))],
       cases: (if $x.selected.cases == null and $x.selected.kept == null then null else ($x.selected.cases // 0) + ($x.selected.kept // 0) end),
       kept: ([$u[] | split("\t")[0]] as $uf | $k[0] // {} | with_entries(select(.key | IN($uf[]))))}' > "$1.passed"
}
# What each run of a card's tests passed, by the run that passed it, carried from run to run as the card's list
# (<worktree>.rerun) is, for passlist()'s kept: <worktree>.keptat, {file: [why]}, a why `kept from the run at
# <commit>`. Called after each run (tests(): the first run and the run again), so a file that passed in a first run
# and is not run again, or in a run before the review that the Test step keeps (pretest()), keeps that run's commit.
# Of each file the run ran (testrec()'s ran): ran whole, the run's HEAD when it passed or passed some cases (the list
# keeps them: rerunlist()), else no entry; ran in part, its HEAD added to what the entry held, the cases it did not
# run being kept from those runs: only when the run's list kept cases of it (`ok` lines) that the run did not select
# (testrec()'s ranCases), or kept the whole file's pass (a `pass` line) and the run did not run each case the file holds
# (testrec()'s ranWhole), as a runner logs `TESTRUN case` for each case it runs, of a file it ran whole too. Each file its list kept off from the cache (testrec()'s why,
# cacheoff(): only the files the card selected) gets the run that passed it. tests() drops the file with the list
# (testkeep()). A file that passed nothing (nopass()) is no pass. No HEAD, no list (rerunlist()): no run's entry.
keptadd() { # <worktree> <the run's exit> <the HEAD it ran on>
  local f
  f=$(testfails "$1.test" "$2") && f=$(nopass "$1" "$f") || { rm -f "$1.keptat"; return 0; }
  # The run's record goes to jq as a file: as an argument, a big project's passes Linux's 128 KiB limit of one.
  jq -cn --slurpfile o <(jq -c objects "$1.keptat" 2>/dev/null) --slurpfile x <(testrec "$1" 0 0) --slurpfile f <(printf '%s' "$f") --arg h "$3" \
    --rawfile ok <(awk -F'\t' '$1 == "ok" {print $2 "\t" $3}' "$1.rerun" 2>/dev/null) \
    --rawfile pass <(awk -F'\t' '$1 == "pass" {print $2}' "$1.rerun" 2>/dev/null) '
    $x[0] as $x | $f[0] as $f | ["kept from the run at \($h)"] as $at | [$ok | split("\n")[] | select(. != "") | split("\t")] as $ok
    | ($pass | split("\n") | map(select(. != ""))) as $pass
    | reduce ($x.ran // [])[] as $r ($o[0] // {};
        ($h != "" and (IN($f.passed[]?; $r) or any($f.okcases[]?; .file == $r))) as $p
        | if $x.ranCases[$r] == null
          or (if IN($pass[]; $r) then IN($x.ranWhole[]?; $r) else ([$ok[] | select(.[0] == $r) | .[1]] - ($x.ranCases[$r] | map([.] | @tsv))) == [] end)
        then (if $p then .[$r] = $at else del(.[$r]) end)
          elif $p then .[$r] = ((.[$r] // []) + $at | unique) else . end)
    + ($x.why // {} | map_values(map(select(startswith("kept from the run at ")))) | with_entries(select(.value != [])))' > "$1.keptat.new" \
    && mv -f "$1.keptat.new" "$1.keptat" || rm -f "$1.keptat.new" "$1.keptat"
}
# Whether the card of a worktree has a test line in the records: a run of its tests ended before (tests()).
testedbefore() { # <worktree>
  [ "$(stdb ask tested "${1##*/}" 2>/dev/null)" = true ]
}
# A card's list (listcmd(), at the Test step, of a list that holds a file; not before the review, which runs the own
# files alone, #2169, nor in the repair lane's run, mainred.sh repairproof()): each file of a case the last run's list
# (<worktree>.rerun) names as failed (a `fail` line with a case), that is still there, that the card's change selects
# (testsel() narrow) and that is not on the list (fs, listcmd()'s), is added to it, and RERUNWHY (listcmd()'s) says
# why: rerun:<case>, its first failed case (a fix of a test file alone lists that file, by own, so the failed case did
# not run again). A `fail` line with no case or of a file not selected adds nothing; with a Spine (TEST_SPINE: its list
# holds each file of the last run's failures) each is added, with no case too (rerun). Bug: tests() added them after
# listcmd() counted the files the caps left out (leftout()): one run again for its failed case was counted as left.
failsleft() { # <worktree>
  local f c fl s='' sp=${TEST_SPINE:+1}
  fl=$(awk -F'\t' -v sp="$sp" 'FILENAME == ARGV[1] { t[$0] = 1; next } $1 == "fail" && $2 != "" && ($3 != "" || sp) && !($2 in t) && !s[$2]++ { print $2 "\t" $3 }' \
    <(printf '%s\n' "${fs[@]}") "$1.rerun" 2>/dev/null) && [ -n "$fl" ] && { [ -n "$sp" ] || s=$(testsel "$1" narrow 2>/dev/null); } || return 0
  while IFS=$'\t' read -r f c; do
    [ -f "$1/$f" ] && { [ -n "$sp" ] || grep -qxF -- "$f" <<<"${s#*$'\n'}"; } || continue
    fs+=("$f"); RERUNWHY+=$f$'\t'rerun${c:+:$c}$'\n'
  done <<<"$fl"
}
# A card's run (tests()) after a session changed the change or main moved (the list has a `changed` or `main` line): of its
# files (TEST_FILES), the ones the list keeps something of (a `pass` line, or an `ok` or `off` line: a case that passed in a run
# killed part-way, or one kept off as flaky; no `fail` line) and that the changed-tests command (test.command) selects no case of
# are not started: each start of test.fileCommand costs its set-up and runs no case, and what the list kept stands.
# The command lists, in CONVEYOR_TEST_LIST, the test files whose cases it selects for the list (CONVEYOR_TEST_FILELIST,
# CONVEYOR_TEST_RERUN) and the cases the card named of each (CONVEYOR_TEST_CASES, as a start of a file gets them), as
# suitereuse() asks it; and it logs the cases it keeps of the files it leaves out in CONVEYOR_TEST_LOG, which testrec() sums.
# Only a pack that sets test.changed (the command reads `changed` and `main` lines) is asked; with none, or when the command
# fails or writes no list, every file is started; a list that names none of them starts none of those the list kept something of.
# A file the list holds no line of is always started, so a file the command cannot select (an engine case file with no case) fails in its own run.
# A Spine file counts as selected. A whole pass kept off by sharedtests() stays off even when selected.
# The command logs in a folder of its own; its lines go in <worktree>.testlog/runfiles and in rl (tests()'s), so the run again
# (testagain()), which starts a new log folder and does not ask the command again, still has them. Bug: the run again
# deleted that log, and the cases kept of a file the command left out were counted neither as run nor as kept.
# shellcheck disable=SC2034 # rl is tests()'s (lib/testrun.sh), read by testagain()
runfiles() { # <worktree>
  local cmd tc
  rl=''
  grep -qE $'^(changed|main)\t' "$1.rerun" 2>/dev/null && [ -n "${TEST_FILES:-}" ] && packget test.changed tc && [ -n "$tc" ] \
    && packget test.command cmd && [ -n "$cmd" ] || return 0
  rm -rf "$1.runsel" "$1.runlog"; mkdir "$1.runlog" && printf '%s\n' "$TEST_FILES" > "$1.runfiles" \
    && (cd "$1" && CONVEYOR_TEST_LIST=$1.runsel CONVEYOR_TEST_RERUN=$1.rerun CONVEYOR_TEST_FILELIST=$1.runfiles CONVEYOR_TEST_CASES=${TEST_CASES:-} CONVEYOR_TEST_LOG=$1.runlog \
      timeout 300 bash -c "$cmd" > "$1.runsel.out" 2>&1 < /dev/null 8>&-) \
    && [ -f "$1.runsel" ] && { [ -z "${TEST_SPINE:-}" ] || printf '%s\n' "$TEST_SPINE" >> "$1.runsel"; } && TEST_FILES=$(awk -F'\t' 'FILENAME == ARGV[1] { sel[$0] = 1; next }
      FILENAME == ARGV[2] {
        if ($1 == "pass") pass[$2] = 1
        if ($1 == "off" && NF == 2) off[$2] = 1
        if ($1 == "ok" || $1 == "off") partial[$2] = 1
        if ($1 == "fail") f[$2] = 1
        next
      }
      $0 in f { print; next }
      ($0 in pass) && ($0 in off) { next }
      ($0 in sel) || !(($0 in pass) || ($0 in partial))' "$1.runsel" "$1.rerun" "$1.runfiles")
  rl=$(find "$1.runlog" -maxdepth 1 -type f -exec cat {} + 2>/dev/null); [ -z "$rl" ] || printf '%s\n' "$rl" > "$1.testlog/runfiles"
  rm -rf "$1.runsel" "$1.runsel.out" "$1.runfiles" "$1.runlog"; return 0
}
# Of the test files linked to a card's change (fs, listcmd()), those the changed-tests command (test.command) selects a
# case of go first, in the order of its list, then the rest, in theirs (#1723); SELN is how many it selected, for
# testcap()'s CAPFIRST. It is asked when the linked files fit under the cap (testcap()) too: bug, it was asked only
# past the cap, so a change to one function's body (machinedown() of lib/machine.sh, its area's few files) never ran the
# case files outside them that the command's coverage map selects (serviceown.test.sh's servicereboot). The command can narrow a linked file to none of its
# cases (.conveyor/test-changed.sh, by its coverage map), so a cap that kept the first linked files by name ran files
# that ran no case, and left out the file of the cases it selected; and it lists first the files it ranks first (a hook
# library's tests that run the most of its users, test-changed.sh hooklibtests()), so a cap keeps those.
# Asked as runfiles() asks it, with the linked files as the list and no earlier run's list, with CONVEYOR_TEST_NARROWED,
# a file it makes when its list is a narrowed choice (the cases its coverage map selects), and CONVEYOR_TEST_WHY, a file
# it can write of the function that selected each listed file (COVWHY: cardlist.sh covwhy()); only a pack that sets test.changed is asked. With none, or when the command fails or writes no list, the order stays.
# shellcheck disable=SC2034 # SELN, SELALL, SELOUT and COVWHY are read by listcmd() and listreasons() (lib/cardlist.sh)
selfirst() { # <worktree>
  local cmd tc o=() l r=0 ks=() off ss=() sx=() rr=() CAPFILES CAPLEFT CAPNOTE; SELN=0; SELALL=0; SELOUT=(); COVWHY=''
  [ ${#fs[@]} != 0 ] && packget test.changed tc && [ -n "$tc" ] && packget test.command cmd && [ -n "$cmd" ] || return 0
  rm -f "$1.capsel" "$1.capnarrow" "$1.capwhy"; printf '%s\n' "${fs[@]}" > "$1.capfiles" \
    && (cd "$1" && CONVEYOR_TEST_LIST=$1.capsel CONVEYOR_TEST_NARROWED=$1.capnarrow CONVEYOR_TEST_WHY=$1.capwhy CONVEYOR_TEST_RERUN='' CONVEYOR_TEST_FILELIST=$1.capfiles CONVEYOR_TEST_CASES='' CONVEYOR_TEST_LOG='' \
      timeout 300 bash -c "$cmd" > /dev/null 2>&1 < /dev/null 8>&-) && [ -f "$1.capsel" ] \
    && mapfile -t o < <(awk 'FILENAME == ARGV[1] { l[$0] = 1; f[++n] = $0; next } $0 != "" && !($0 in s) { s[$0] = 1; print (($0 in l) ? "s" : "x") "\t" $0 }
      END { for (i = 1; i <= n; i++) if (!(f[i] in s)) print "r\t" f[i] }' "$1.capfiles" "$1.capsel") \
    && [ "$(printf '%s\n' "${o[@]}" | grep -c $'^[sr]\t')" = ${#fs[@]} ] || o=()
  [ ${#o[@]} = 0 ] || [ ! -e "$1.capnarrow" ] || r=1; [ ${#o[@]} = 0 ] || [ ! -s "$1.capwhy" ] || COVWHY=$(covwhy "$1.capwhy" "$1.capsel") || COVWHY=''
  rm -f "$1.capsel" "$1.capfiles" "$1.capnarrow" "$1.capwhy"; [ ${#o[@]} != 0 ] || return 0
  # SELALL: the command narrowed the list (it left out a linked file, or made capnarrow), so the files it selects run past
  # the cap, with each it selects that is not linked (x) but is there (its coverage map's case files; bug: with capnarrow
  # unread, a change to only the body of flaky() ran 5 of its 6 linked files and not failfast.test.sh), a cap choosing up to 3 times the
  # pack's test.cardFiles (cardfiles()) of them: those that failed most recently first, then the linked ones, then x (testcap()); SELOUT names the rest (bug:
  # a change to a line most cases run, in builder(), ran some 200 files). A list that keeps every linked file with no
  # capnarrow narrowed nothing (a whole area): the cap keeps CARDLINKED of it, and a file it adds that is not linked does not run.
  # off: the test files only a link the last passes rule out gives the change (linkslive()). The command reads the links
  # file itself, so it lists them: none is added here (readersin() adds one whose last pass read a changed file).
  # A card's own file (own, below) the command leaves out narrows no file of the map's.
  # shellcheck disable=SC2154 # own is listcmd()'s (lib/cardlist.sh)
  ! grep -qvxF -f <(printf '%s\n' "${own[@]}") < <(printf '%s\n' "${o[@]}" | sed -n $'s/^r\t//p') || r=1
  off=$(LC_ALL=C comm -23 <(changelinks "$1" all | LC_ALL=C sort -u) <(changelinks "$1" | LC_ALL=C sort -u))
  for l in "${o[@]}"; do
    # Nor one of the card's own test files (own, listcmd()), which the list holds already, of any kind: bug, it was listed
    # twice; and listown() gives them in fs too, so the command sees the whole mapped list; SELN and the cap count none.
    # shellcheck disable=SC2154 # own is listcmd()'s (lib/cardlist.sh)
    ! grep -qxF -- "${l#?$'\t'}" <<<"$(printf '%s\n' "${own[@]}")" || continue
    [[ $l != x$'\t'* ]] || { [ "$r" = 1 ] && [ -f "$1/${l#x$'\t'}" ] && ! grep -qxF -- "${l#x$'\t'}" <<<"$off"; } || continue
    ks+=("${l#??}"); case $l in s$'\t'*) ss+=("${l#??}") ;; x$'\t'*) sx+=("${l#??}") ;; *) rr+=("${l#??}") ;; esac
  done; SELN=$((${#ss[@]} + ${#sx[@]}))
  [ "$r" = 0 ] || [ "$SELN" -le $((3 * $(cardfiles))) ] || { CAPMAX=$((3 * $(cardfiles))) CAPFIRST=0 testcap "${ss[@]}" "${sx[@]}"; ks=("${CAPFILES[@]}" "${rr[@]}"); SELN=${#CAPFILES[@]}
    mapfile -t SELOUT < <(printf '%s\n' "${ss[@]}" "${sx[@]}" | grep -vxF -f <(printf '%s\n' "${CAPFILES[@]}")); }; fs=("${ks[@]}"); SELALL=$r
}
# The files that differ between two trees or commits, one a line (read NUL-separated: a name with spaces is whole).
treediff() { # <worktree> <from> <to>
  git -C "$1" diff --name-only --no-renames -z "$2" "$3" -- > "$1.rerun.new" 2>/dev/null && tr '\0' '\n' < "$1.rerun.new"
}

# The clock of a test run (tests()): TEST_TIMEOUT seconds of running times the run's load factor (testonce() scales it
# with LOADSCALE, as each file's own limit is scaled: filecmd(), lib/testrun.sh), the seconds a runner of its command waited for
# a whole-suite turn not counted (slot_whole writes them to <turn wait file>), as the wait for its slot is not (the
# owner, 2026-11-13: no time limit changes for the turns). timeout itself is given no limit; when the clock runs out
# it is sent ALRM, its own timer's signal, so it ends the run as on its own timeout: TERM to the command's group, KILL
# 30 s later, exit 124. It holds no descriptor of the loop's (a lock, the slot) while it runs.
# The clock stops while a file waits for temp room and no other file in the run is active.
# With TEST_LATE (the bug-card check's run, bugrun()), when the run's own limit ends the run, a file the runner's logs
# (testlogs(); its output when it wrote none) name as begun (`== <file>`), not ended (`-- ok|FAIL <file>`, or, in the
# output, the line that its own `# timeout:` limit stopped it, which fileeach() prints in place of `-- FAIL`) and not
# stopped by its own limit (`-- timeout <file>`, which fileeach() logs, lib/fileeach.sh) is named only if it is
# not waiting for room (`TESTRUN wait` until `TESTRUN start`). The clock writes the file name
# in <worktree>.late as `<seconds><TAB><file><TAB><limit>`: the seconds it ran (from the last look that did not see it
# begun, so never fewer than it ran, and at most a look's second more), and the run's limit (TEST_TIMEOUT, scaled).
# Bug (R332): the line held the limit as the file's seconds, so a file that began after others had used most of the
# run's time was said to have run past its time limit; timed from the first look that saw it begun, a file that began
# just after a look and ran to the limit at the next was said to have run 0 s. A file's own limit is its run's
# (filecmd()). Bug: a file its own limit stopped gets no `-- ok|FAIL` line, so it stayed open, and the proof said the
# run's limit stopped it though a later file hung, or ended its run (its runner logs `-- ok` before its own cleanup).
# Its `-- timeout` line ends it, in whatever log order. With logs, the output is not read: their `-- timeout` line says
# what its line says (bug: each look read the whole output again). Of the files left open (side by side,
# fileeach() runs more than one at a time), the one begun last is named, by the first `== ` line of each in the logs:
# the runner's log `files` has the files in the order they began and is read first, so a later `== ` line of the same
# file, in another log, does not move it; named by awk's array order, a file begun before was named in place of the
# one begun after it.
testclock() { # <timeout's pid> <turn wait file> <the run's limit: TEST_TIMEOUT, scaled>
  local s=$SECONDS w wt=${2%.turnwait} f open l=() lim=${3:-${TEST_TIMEOUT:-3600}} p
  local ROOM_ACTION='' now=$s look=$s prev
  local -A at=() # at: the last look before each file was seen begun (p: the look before this one), for its own seconds
  closefds
  exec </dev/null >/dev/null 2>&1
  while sleep 1; do
    prev=$now
    p=$look
    look=$SECONDS # A file can start after the log read but before the poll ends.
    # A file waiting for room must not stop the clock of a sibling holding the share it needs.
    if testroom "$wt" || [ -n "${TEST_LATE:-}" ]; then
      mapfile -t l < <(testlogs "$wt"); [ ${#l[@]} != 0 ] || l=("$wt.test")
      open=
      while IFS= read -r f; do open=$f; [ -n "${at[$f]:-}" ] || at[$f]=$p
      done < <(cat "${l[@]}" 2>/dev/null \
        | awk '/^== / { f = substr($0, 4); o[f] = 1; if (!(f in r)) { r[f] = ++n; b[n] = f } } /^-- ok / { delete o[substr($0, 7)] }
        /^-- FAIL / { delete o[substr($0, 9)] } /^-- timeout / { x[substr($0, 12)] = 1 }
        /^conveyor: .* timed out: it ran past its time limit, [0-9]+ s, and it was stopped there(; the limit is .*)?$/ {
          f = substr($0, 11); sub(/ timed out: it ran past its time limit, [0-9]+ s, and it was stopped there(; the limit is .*)?$/, "", f); delete o[f] }
        sub(/^TESTRUN wait\t/, "") { waiting[$0] = 1; next }
        sub(/^TESTRUN start\t/, "") { delete waiting[$0] }
        END { for (i = 1; i <= n; i++) if ((b[i] in o) && !(b[i] in x) && !(b[i] in waiting)) print b[i] }')
    fi
    now=$SECONDS
    if [ -n "$ROOM_ACTION" ] && [ -z "$open" ]; then s=$((s + now - prev)); continue; fi
    w=$(cat "$2" 2>/dev/null); [[ $w =~ ^[0-9]{1,9}$ ]] || w=0
    [ $((SECONDS - s)) -ge $((lim + w)) ] || continue
    [ -z "${TEST_LATE:-}" ] || [ -z "$open" ] || printf '%s\t%s\t%s\n' "$((SECONDS - ${at[$open]:-$s}))" "$open" "$lim" > "$wt.late"
    kill -ALRM "$1"; return
  done
}
# The list of the card's last run (testlist.sh rerunlist()) for its run now: kept as it is for the same staged change on the same
# HEAD; for a change made on the same HEAD (a fix session's), with a line `changed\t<file>` for each file whose content
# differs between the tree last tested and the tree now (the two trees compared, not the two patches; not one whose
# change is of comments or whitespace alone, codesame()), so the command runs their tests beside what had not passed.
# On another HEAD (the change moved onto a newer main, or a retried card's kept list on a main that moved since: the
# owner, 2026-11-14), `changed` lines for the files of the card's change, as it was or is now, whose content differs between the two trees, and a line `main\t<file>` for each file main changed
# between the HEAD last tested and HEAD now, whose tests the command runs when its selection for the card's change
# holds them too, and a line `from\t<the HEAD last tested>`, so the command can read what main changed in each (a
# change of text alone runs only the tests that hold the text: test-changed.sh, issue 512). Fails (1), and the whole selection would run, when there is no list, the change has no id, or the
# trees or HEADs cannot be compared, RERUN_WHY saying which (tests() refuses such a full run unless it is allowed).
# Fails (2), the whole selection to run, when HEAD moved and a file of the card's change that main did not change
# differs: the session that brought the change onto main (the rebuild, the port) edited it outside what main changed,
# a merge in doubt. Given <merged files> on another HEAD (fastfitonly(): the fast resolver's), only they drop passes and are `changed` and `main` lines (#2172), and RERUN_FF names them.
# The math is pylib.testsel rerun's (conveyor/pylib/testsel/rerun.py, #2193): rerunsince() gives it what git gives
# (its Facts: each left out when it cannot be read, in the order below, so it fails as below), the files of the last
# passes and their lines ($TESTCACHE, $TESTLINES, the hunks of each source a fix edits: lineshunks()) and their test files
# (cachetests(), lib/testlines.sh: unread, it fails, 1), and writes the list it prints. Under CONVEYOR_PY_VERIFY=1 its bash twin (rerunsh()) gives the same exit and list, or it fails (1).
# shellcheck disable=SC2034 # RERUN_WHY and RERUN_FF are read by tests() in lib/testrun.sh
rerunsince() { # <worktree> <the staged change's id> <HEAD> <tree> [<merged files>]
  local ot ob ch='' m='' c='' rd='' co='' sh='' ff='' oc='{}' has=() f rc=0 why q ts # rerunread() sets co, sh and oc
  RERUN_WHY='no list of what the last run passed'; RERUN_FF=''
  [ -n "$2" ] && [ -s "$1.rerun" ] || return 1
  ob=$(sed -n 's/^base\t//p' "$1.rerun"); ot=$(sed -n 's/^tree\t//p' "$1.rerun")
  [ "$(sed -n '1s/^change\t//p' "$1.rerun")" != "$2" ] || [ "$ob" != "$3" ] || { keptprune "$1"; return 0; }
  rm -f "$1.rerun.ffwhy" "$1.rerun.hunks" "$1.rerun.lines"
  if [ -n "$3" ] && [ -n "$4" ] && [ -n "$ot" ] && [ -n "$ob" ] && ch=$(treediff "$1" "$ot" "$4") && has+=(changed) \
    && { [ "$ob" = "$3" ] || { m=$(treediff "$1" "$ob" "$3") && has+=(main) && c=$(treediff "$1" "$ob" "$ot" && treediff "$1" "$3" "$4") && has+=(card); }; }; then
    # fastfitonly()'s line on stderr is said once pylib.testsel finds no merge in doubt (2), as it ran after that check.
    [ "$ob" = "$3" ] || [ -z "${5:-}" ] || ! ff=$(fastfitonly "$1" "$5" "$c" "$m" "$4" 2> "$1.rerun.ffwhy") || has+=(fastfit)
    # The files that differ between the two trees (status), and what rerunread() (lib/testlines.sh) reads of them.
    if rd=$(git -C "$1" -c core.quotePath=false diff --name-status --no-renames "$ot" "$4" -- 2>/dev/null); then has+=(status); rerunread "$1" "$ot" "$4"; fi
  fi
  { ts=$(cachetests "$rd") || { echo "the test files could not be told: the pack or $TESTCACHE could not be read" > "$1.rerun.why"; false; }; } && q=$(jq -cn --arg r "$1.rerun" --arg change "$2" --arg head "$3" --arg tree "$4" --arg has "${has[*]}" --arg ch "$ch" --arg m "$m" --arg c "$c" \
    --arg rd "$rd" --arg co "$co" --arg sh "$sh" --arg ff "$ff" --argjson oc "$oc" --arg p "$TESTCACHE" --arg l "$1.rerun.lines" --arg h "$1.rerun.hunks" --arg ts "$ts" \
    --argjson w "$(cachewhole "$1")" 'def files: split("\n") | map(select(. != "")); def given($k; v): if $has | split(" ") | any(.[]; . == $k) then v else null end;
    {rerun: $r, change: $change, head: $head, tree: $tree, changed: given("changed"; $ch | files), main: given("main"; $m | files),
     card: given("card"; $c | files), status: given("status"; $rd | files | map(split("\t"))), same: ($co | files), fastfit: given("fastfit"; $ff | files),
     shared: ($sh | files), owncases: $oc, passes: $p, testlines: $l, hunks: $h, whole: $w, tests: ($ts | files)}') \
    && PYTHONPATH="$CODE" python3 -S -c "$PYMOD" pylib.testsel rerun <<<"$q" > "$1.rerun.new" 2> "$1.rerun.why" || rc=$?
  why=$(cat "$1.rerun.why" 2>/dev/null)
  [ "$rc" = 2 ] || { RERUN_FF=$ff; [ ! -s "$1.rerun.ffwhy" ] || cat "$1.rerun.ffwhy" >&2; }
  if [ "${CONVEYOR_PY_VERIFY:-}" = 1 ]; then
    rerunsh "$1" "$2" "$3" "$4" "$ot" "$ob"; f=$?
    [ "$f" = "$rc" ] && { [ "$rc" != 0 ] || cmp -s "$1.rerun.sh" "$1.rerun.new"; } || {
      printf 'conveyor: CONVEYOR_PY_VERIFY: rerunsince() of %s: pylib.testsel rerun gives exit %s, its bash twin (rerunsh()) %s\n' "$1" "$rc" "$f" >&2
      [ "$rc$f" != 00 ] || diff "$1.rerun.sh" "$1.rerun.new" >&2; rc=4; why='pylib.testsel rerun and its bash twin differ (CONVEYOR_PY_VERIFY)'; }
  fi
  rm -f "$1.rerun.why" "$1.rerun.ffwhy" "$1.rerun.hunks" "$1.rerun.lines" "$1.rerun.sh"
  case $rc in
    0) mv -f "$1.rerun.new" "$1.rerun" || { RERUN_WHY="the list for this run could not be written"; return 1; }; keptprune "$1"; linesmove "$1" "$ot" "$4"; return 0 ;;
    1|2) RERUN_WHY=$why ;;
    *) RERUN_WHY="the list for this run could not be made (exit $rc): ${why:-no why}"; rc=1 ;;
  esac
  rm -f "$1.rerun.new"; return "$rc"
}
# <worktree>.keptat (keptadd()) keeps only the files the card's list (<worktree>.rerun) keeps a `pass` or `ok` line of: bug, a pass the list dropped kept its commit there, so a run that stopped before the file named
# it "kept from the run at <sha>" (testrec()); bug, on a list rerunsince() keeps as it is (a retried card's, its .keptat saved with it: resumeplan(), lib/card.sh) too. One that is no object is dropped (keptadd()).
keptprune() { [ ! -e "$1.keptat" ] || { jq -c --rawfile k <(awk -F'\t' '$1 == "pass" || $1 == "ok" { print $2 }' "$1.rerun") \
    'if type == "object" then with_entries(select(.key | IN($k | split("\n")[]))) else error("not an object") end' "$1.keptat" > "$1.keptat.new" \
    && mv -f "$1.keptat.new" "$1.keptat"; } 2>/dev/null || rm -f "$1.keptat.new" "$1.keptat"; } # <worktree>
# The test files a card's run again adds to its list on a main that moved (listcmd(): MAINFROM is the commit its list was
# tested on): the ones .conveyor/test-links.json gives under "main:<file>" for each <file> main changed since, those
# still there, each run whole. A file main changed whose tests no change of the card selects (the pack's map, whose own
# tests run when main changes it) would otherwise never run on a list of one-file runs. With key: `<file><TAB>main:<file>` lines.
# The part of a key after main: matches as a key of linksto() does (LINKRX's linkof: main:src/x/** links each file
# under src/x). Bug: the key was looked up as the changed path alone, so a main: key with a * linked nothing.
mainlinks() { # <worktree> <the commit last tested on> [key]
  git -C "$1" -c core.quotePath=false diff --name-only --no-renames "$2" HEAD -- 2>/dev/null \
    | jq -Rr --arg key "${3:-}" --slurpfile m <(cat "$1/.conveyor/test-links.json" 2>/dev/null || echo '{}') "$RX$LINKRX"'. as $f | $m[0] | objects | to_entries[]
      | .key as $p | select($p | startswith("main:") and (.[5:] | linkof($f))) | .value | arrays[] | strings | if $key == "" then . else . + "\t" + $p end' 2>/dev/null \
    | sort -u | while IFS=$'\t' read -r f k; do [ ! -f "$1/$f" ] || printf '%s\n' "$f${k:+$'\t'$k}"; done
}
# <worktree>'s .conveyor/test-links.json, on one line, less each link the last passes rule out (#1829). A link names a
# test file for files of the landing that broke it (those landingof(), lib/mainred.sh, keeps), and a pass in $TESTCACHE names the
# files the test read: readersin() can run the test when its last pass read a file the change touches (up to
# readcap()'s cap, test.cardFiles), so a link to a
# test file that has a pass there adds no test the change can reach, and with no such read it ran one the change
# cannot reach (of the 270 links to a test file with a pass, the last pass of 234 did not read the linked file; card
# #1829 ran 8 such test files). Kept: a link to a test file with no pass on record, a `main:` key (mainlinks()), and a
# link of an engine case file or library file to an engine case file, whose pass names each of those files whatever it
# runs (cachereaders()). Also kept, as cachereaders() reads no pass for them: a link of a test file (testpaths()) to another
# test file, one to a test file whose last pass names more inputs than cachewhole() allows, and one of a key with a *
# (src/x/**), as a file added under it is one no pass read. Prints nothing when the file or the pack cannot be read.
linkslive() { # <worktree>
  local s t p; t=$(awk -F'\t' -v w="$(cachewhole "$1")" '{ n[$3] = NF - 3 } END { for (f in n) if (n[f] <= w + 0) print f }' "$TESTCACHE" 2>/dev/null | LC_ALL=C sort -u)
  s=$({ jq -r 'objects | keys[]' "$1/.conveyor/test-links.json" 2>/dev/null; printf '%s\n' "$t"; } | awk NF | LC_ALL=C sort -u | testpaths) || return 0
  jqran p linkslive.jq && jq -c --rawfile t <(printf '%s\n' "$t") --rawfile s <(printf '%s\n' "$s") "$LINKBAD$p" "$1/.conveyor/test-links.json" 2>/dev/null
}
# The test files .conveyor/test-links.json in <worktree> links to each file named on stdin (one a line), those still
# there, one a line, A to Z; a link of a file to itself is left out. A link is a test file, or one case of it,
# `<file>#<case>` (the case of letters, digits, _ and -, as the case lines of TEST_CASES name it: changecases()); a
# link of any other shape after the # is left out, with an error that names it. A key with a * links each file it
# matches (LINKRX, lib/prompts.sh), the * standing for any characters but / (conveyor/tests/*.test.sh: each engine case file brings
# testcountrunner.test.sh#casefnclash, the one check of a function name that two case files define; the owner,
# 2026-11-27), and to a file it links too: bug, a change to only one other case of testcountrunner.test.sh ran that
# case alone, not t_casefnclash, so a function name the change added that another case file defines was not checked.
# A ** path part stands for any number of folders (src/x/** links each file under src/x, at any depth: #3175); a key
# whose ** is not a whole part links only a file of that very name, with an error that names the key.
# With all, each link the file holds; else only the links linkslive() keeps. With key: `<link><TAB><its key>` lines (cardlist.sh listreasons()).
linksto() { # <worktree> [all] [key]
  jq -Rr --arg key "${3:-}" --slurpfile m <(if [ "${2:-}" = all ]; then cat "$1/.conveyor/test-links.json"; else linkslive "$1" | grep .; fi 2>/dev/null || echo '{}') "$RX$LINKRX"'. as $k | $m[0] | objects | to_entries[]
    | .key as $p | (if ($p | linkbad) and (.value | type) == "array" then "\u0001\t" + $p else empty end),
      (select($p | linkof($k)) | .value | arrays[] | strings | select(. != $k or $p != $k) | if $key == "" then . else . + "\t" + $p end)' 2>/dev/null \
    | sort -u | while IFS=$'\t' read -r f k; do
        [ "$f" != $'\001' ] \
          || { printf '.conveyor/test-links.json: the key %s has ** inside a path part, so it links only a file of that very name: ** stands only as a whole part (a/**, a/**/b.ts)\n' "$k" >&2; continue; }
        [ -n "$f" ] && [ -f "$1/${f%%#*}" ] || continue
        [[ $f != *'#'* || ${f#*#} =~ ^[A-Za-z0-9_-]+$ ]] \
          || { printf '.conveyor/test-links.json: the link %s is no <file>#<case>, the case of letters, digits, _ and -\n' "$f" >&2; continue; }
        printf '%s\n' "$f${k:+$'\t'$k}"
      done
}
# The test files .conveyor/test-links.json links to each file the staged change in <worktree> touches, a test file or
# not (linksto()), each once, a case link (`<file>#<case>`) as its file. listcmd() runs each whole, but one the links
# name only by its cases (changecases(), linkcasesin()), and never leaves one out for its cap: a link says a change to
# that file broke the test before (bug: a card that changed foreman.sh and a test file ran none of foreman.sh's
# links, and with no test file the cap ran 5 of its 9).
changelinks() { # <worktree> [all]
  linkedby "$1" ${2:+"$2"} | cut -d'#' -f1 | sort -u \
    | { [ -z "${NOCASEOFF:-}" ] && cat || grep -vxF -- "$NOCASEOFF" || :; } # not a file a run would start with no case (nocaseask())
}
# linksto() of each file the staged change in <worktree> touches.
linkedby() { # <worktree> [all]
  git -C "$1" -c core.quotePath=false diff --cached --name-only --no-renames HEAD -- 2>/dev/null | linksto "$1" ${2:+"$2"}
}
# The cases the links of the staged change in <worktree> name (linksto(), the links linkslive() keeps), as TEST_CASES
# lines, `<file><TAB><case>`, A to Z: those of each file that no link of the change names whole, and that NOCASEOFF
# does not name (changelinks(); in ENVIRON, as macOS awk refuses a newline in a -v value). Bug it fixes: a link could
# name only a whole file, so each change to an engine case file ran all of testcountrunner.test.sh for t_casefnclash.
changecases() { # <worktree>
  linkedby "$1" | CC_OFF=${NOCASEOFF:-} awk 'BEGIN { n = split(ENVIRON["CC_OFF"], a, "\n"); for (i = 1; i <= n; i++) o[a[i]] = 1 }
    { i = index($0, "#"); if (!i) { w[$0] = 1; next } f = substr($0, 1, i - 1); if (!(f in o)) c[f] = c[f] f "\t" substr($0, i + 1) "\n" }
    END { for (f in c) if (!(f in w)) printf "%s", c[f] }' | LC_ALL=C sort -u
}
# NOCASEOFF: of the test files a card's list could hold (those testsel() gave, <its output>, those the links give the
# change, those whose last pass read it, and those the links give what main changed: mainlinks(), MAINFROM), each one the pack's changed-tests command says a run of the change would
# start with no case, one a line (#1829). The command is asked in its list mode (CONVEYOR_TEST_LIST, as selfirst()
# asks it) with those files as its file list and CONVEYOR_TEST_NOCASE, the file it names them in. listcmd() lists
# none of them, so none starts: bug, each linked test file started, and its one-file run made the selection again,
# found no case of the file and passed (4 files of card 1829). A file the command leaves off its list is not taken
# off for that: a command that does not know the variable writes no such file, and each file stays. Never one of the
# card's own test files (own), which run the cases the card names (TEST_CASES). The same start of the command gives
# ALSOADD (lib/cardlist.sh alsoin()).
# nocaseout <array>: takes the files of NOCASEOFF off the array (listcmd()'s fs, or its lk).
nocaseout() {
  local -n arr=$1
  local f k=()
  [ -n "${NOCASEOFF:-}" ] || return 0
  for f in "${arr[@]}"; do grep -qxF -- "$f" <<<"$NOCASEOFF" || k+=("$f"); done
  arr=("${k[@]}")
}
nocaseask() { # <worktree> <testsel's output>
  local cmd tc c
  NOCASEOFF=''; ALSOADD=''
  packget test.changed tc && [ -n "$tc" ] && packget test.command cmd && [ -n "$cmd" ] || return 0
  c=$(git -C "$1" -c core.quotePath=false diff --cached --name-status --no-renames HEAD -- 2>/dev/null) || c=''
  [ -z "$c" ] || c=$(lessshared "$1" "$c") # as readersin() reads the change
  rm -f "$1.nocase" "$1.capsel" "$1.also"
  { [[ $2 != *$'\n'* ]] || printf '%s\n' "${2#*$'\n'}"; changelinks "$1"; [ ! -s "$TESTCACHE" ] || [ -z "$c" ] || { pyreaders "$1" "$c" && jq -r '.readers[]' <<<"$READERS"; }
    [ -z "${MAINFROM:-}" ] || mainlinks "$1" "$MAINFROM"; } | grep . | LC_ALL=C sort -u > "$1.capfiles"
  # shellcheck disable=SC2034 # ALSOADD is read by alsoin() (lib/cardlist.sh). With no file the list could hold, the command gets no file list (its own selection), and is still asked for ALSOADD.
  if (cd "$1" && CONVEYOR_TEST_LIST=$1.capsel CONVEYOR_TEST_NOCASE=$1.nocase CONVEYOR_TEST_ALSO=$1.also CONVEYOR_TEST_RERUN='' \
      CONVEYOR_TEST_FILELIST=$([ ! -s "$1.capfiles" ] || echo "$1.capfiles") CONVEYOR_TEST_CASES=${TEST_CASES:-} CONVEYOR_TEST_LOG='' \
      timeout 300 bash -c "$cmd" > /dev/null 2>&1 < /dev/null 8>&-) && [ -f "$1.capsel" ]; then
    [ ! -s "$1.nocase" ] || NOCASEOFF=$(grep -xF -f "$1.capfiles" "$1.nocase" | grep -vxF -f <(printf '%s\n' "${own[@]}") | LC_ALL=C sort -u)
    [ ! -s "$1.also" ] || ALSOADD=$(awk -F'\t' '$1 != "" && NF <= 2' "$1.also" | LC_ALL=C sort -u)
  fi
  rm -f "$1.nocase" "$1.capsel" "$1.capfiles" "$1.also"
}
# listcmd()'s capped list fs with each linked file (lk, listcmd()'s) added that the cap left out and that
# changelinks() gives <worktree>'s change; KEPTLINKS: how many it added (bug: a change to foreman.sh alone ran 5 of
# the 9 test files its links name).
# shellcheck disable=SC2154 # lk is listcmd()'s
linkskept() { # <worktree>
  local f
  KEPTLINKS=0
  # A list is looked up from a here-string, here and wherever the engine asks whether a list holds a value, never as
  # `printf '%s\n' "${list[@]}" | grep -q`: under pipefail that pipe fails (141) when grep ends at its match before
  # printf has written a list of more than one buffer (4096 bytes), so a file on the list was read as not on it (20 of
  # 3000 lookups in a list of 105 files): a linked file was left off the list, or one on it was listed twice.
  while IFS= read -r f; do
    grep -qxF -- "$f" <<<"$(printf '%s\n' "${lk[@]}")" && ! grep -qxF -- "$f" <<<"$(printf '%s\n' "${fs[@]}")" || continue
    fs+=("$f"); KEPTLINKS=$((KEPTLINKS + 1))
  done < <(changelinks "$1" | grep -vxF -f <(changecases "$1" | cut -f1)) # one the links name by case: linkcasesin()
}
# A run's logs <log>... that name a file the runner did not start for a problem of the host, as no room in the temp
# space (a line `TESTRUN host<TAB><file><TAB><why>`), whatever else the run failed. Prints the first why; fails when
# no file is such a file. Bug #1662: such a file was a failed test, so it ran on main, failed there for the same want
# of room, and main was marked red with nothing to fix (voidrun(), lib/testrun.sh). Issue 1696: a run with such a file
# and a failed test was a result, so its failure ran on main, where that run waited for room too, and the card stopped
# with no process of its step; a run where a file did not start is no whole run, so it has no result.
hostonly() { # <log>...
  local h
  h=$(grep -h $'^TESTRUN host\t' "$@" 2>/dev/null | cut -f2-) && [ -n "$h" ] || return 1
  h=$(head -n 1 <<<"$h"); printf '%s\n' "${h#*$'\t'}"
}
# Whether the logs of the run in <worktree> (testlogs()) name at least one file not started for a problem of the host
# (hostonly()), and each such log has, for each such file, the line `TESTRUN wait<TAB><file>` that share_run
# (.conveyor/test-share.sh) writes when that file begins to wait for room (share_waitlog). Fails for any other
# run. cardvoid() (lib/cardland.sh) leaves only such a run out of its count of runs with no result. Bug
# it fixes: a temp file or folder that could not be made (a /tmp out of inodes: test-changed.sh nostart(), or
# share_run's own folder) logs the host line at once, with no wait, so the test step ran again with no wait and no cap.
hostwaited() { # <worktree>
  local l=()
  mapfile -t l < <(testlogs "$1")
  [ ${#l[@]} -gt 0 ] || return 1
  awk -F '\t' '$1 == "TESTRUN wait" { w[FILENAME SUBSEP $2] = 1 } $1 == "TESTRUN host" { h[FILENAME SUBSEP $2] = 1; n++ }
    END { if (!n) exit 1; for (k in h) if (!(k in w)) exit 1 }' "${l[@]}" 2>/dev/null
}

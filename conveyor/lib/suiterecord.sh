# SPDX-License-Identifier: Apache-2.0
# The writes to the record of suite runs ($SUITERUNS, lib/testlist.sh): the lock of each append, the record of a run
# of chosen test files by hand, and `tests run`, which runs chosen files and records them. Sourced, never run: by
# lib/testlist.sh, and by commands/doctor.sh for SUITERUNS. It reads $STATE and $MAIN (lib/paths.sh) and clock() (lib/control.sh); suiterun() needs the libs
# commands/tests.sh sources for it too.
SUITERUNS=${STATE%/*}/suiteruns.jsonl

# The append of lines on stdin to $SUITERUNS, under the suite record's own lock ($SUITERUNS.lock): suiterec()'s writers
# (the full run, release-prep) each hold a lock of their own, and a record of a hand run (suitehand()) holds neither, so
# two writers' lines never interleave.
suiteappend() { ( flock 9 && cat >> "$SUITERUNS" ) 9>>"$SUITERUNS.lock"; }
# The NUL-separated paths on stdin (git ls-files -z, ls-tree -z), as one JSON object {<path>: true}: suitehand()'s
# files of a commit, and healsbatchone()'s (lib/heals.sh) root files of main.
gitpathset() { jq -Rsc 'split("\u0000") | map(select(. != "") | {key: ., value: true}) | from_entries'; }
# `conveyor.sh tests record` (commands/tests.sh): the results of a run of chosen test files, one line of the results
# file a file, `<test file><TAB><ok | fail>[<TAB><clock seconds>[<TAB><CPU seconds>]]`, appended to $SUITERUNS as one
# line of suiterec()'s shape: how "hand", wall null (no whole run), sha the commit, and note when one is given. It
# writes nothing (2) and names the line when a line has any other shape, its result is not ok or fail, a time is no
# number, it names a file that git does not list at the commit or one an earlier line named; and when no line names a file.
suitehand() { # <results file> <commit of main's checkout ($MAIN)> [<note>]
  local sha out
  sha=$(git -C "$MAIN" rev-parse -q --verify "$2^{commit}" 2>/dev/null) || { echo "conveyor: tests record: $2 is not a commit; nothing recorded" >&2; return 2; }
  [ -f "$1" ] && [ -r "$1" ] || { echo "conveyor: tests record: $1 cannot be read; nothing recorded" >&2; return 2; }
  # The commit's file list goes to jq as a file: as an argument, a large tree passes Linux's 128 KiB limit of one.
  out=$(jq -cRn --arg t "$(clock)" --arg s "$sha" --arg n "${3:-}" --slurpfile g <(git -C "$MAIN" ls-tree -r -z --name-only "$sha" | gitpathset) '
    [inputs] as $in | $g[0] as $g
    | reduce range(0; $in | length) as $i ({files: {}}; if .err then . else ($in[$i] | split("\t")) as $p | "line \($i + 1)" as $at
      | if ($p | length) < 2 or ($p | length) > 4 or $p[0] == "" then .err = "\($at) is not <test file><TAB><ok | fail>[<TAB><clock seconds>[<TAB><CPU seconds>]]: \($in[$i] | @json)"
        elif ($p[1] | IN("ok", "fail") | not) then .err = "\($at): the result \($p[1] | @json) is not ok or fail"
        elif any($p[2:][]; test("^[0-9]+(\\.[0-9]+)?$") | not) then .err = "\($at): a time is not a number of seconds: \($in[$i] | @json)"
        elif $g[$p[0]] != true then .err = "\($at): git does not list \($p[0] | @json) at \($s[0:12])"
        elif .files | has($p[0]) then .err = "\($at): \($p[0] | @json) is named a second time"
        else .files[$p[0]] = {result: $p[1], sec: ($p[2] | if . == null then null else tonumber end), cpu: ($p[3] | if . == null then null else tonumber end)} end end)
    | if .err then . elif .files == {} then {err: "the results file names no test file"}
      else {time: $t, how: "hand", sha: $s, wall: null, files} + (if $n == "" then {} else {note: $n} end) end' "$1") \
    || { echo "conveyor: tests record: $1 could not be read; nothing recorded" >&2; return 1; }
  if jq -e 'has("err")' <<<"$out" > /dev/null; then echo "conveyor: tests record: $1, $(jq -r .err <<<"$out"); nothing recorded" >&2; return 2; fi
  printf '%s\n' "$out" | suiteappend || { echo "conveyor: tests record: the line could not be written to $SUITERUNS" >&2; return 1; }
  jq -r --arg r "$SUITERUNS" '"conveyor: tests record: \(.files | length) file(s), \([.files[] | select(.result == "fail")] | length) failed, on \(.sha[0:12]): recorded in \($r)"' <<<"$out"
}
SUITERUNMAX=400 # the most test files one `tests run` runs
# `conveyor.sh tests run <test file>...` (commands/tests.sh): each file alone, one at a time, through the pack's
# test.fileCommand on a test slot (tests() alone, lib/testrun.sh, as `testaction run` runs one), in one worktree of
# main's head ($CARDS/testsrun/<id>, removed at the end); then their results recorded by suitehand() on that commit:
# ok when the run passed, else fail, with the file's times as its runner timed them (timed(), lib/testlist.sh), else the
# command's clock seconds. It refuses (2) and runs nothing for more than SUITERUNMAX files, a path that is not a test
# file of main's head (testofmain(), lib/testaction.sh) or a file named twice; it does not run a file the pack marks wholeOnly
# (test.files.<file>.wholeOnly), and says so. A file that did not run at all (tests() set no TEST_RUN, or the run gave
# no result: voidrun()) or that ran when the command was stopped stops the run, and is not recorded; the files run
# before it are. Exit 1 when a file failed, did not run or was stopped.
suiterun() { # <test file>...
  local sha f wt res rc s tm tp x n=0 bad=0 stopped='' run=()
  local -A seen=()
  [ $# -le "$SUITERUNMAX" ] || { echo "conveyor: tests run: $# test files named, more than $SUITERUNMAX in one call; nothing run" >&2; return 2; }
  sha=$(git -C "$MAIN" rev-parse -q --verify "refs/heads/$BRANCH^{commit}" 2>/dev/null) || { echo "conveyor: tests run: $BRANCH has no commit; nothing run" >&2; return 1; }
  for f; do
    testofmain "$sha" "$f" || { echo "conveyor: tests run: $f is not a test file of $BRANCH; nothing run" >&2; return 2; }
    [ -z "${seen[x$f]:-}" ] || { echo "conveyor: tests run: $f is named a second time; nothing run" >&2; return 2; }
    seen[x$f]=1
    if jq -e --arg f "$f" '.test.files[$f].wholeOnly == true' "$PACK" > /dev/null 2>&1; then
      echo "conveyor: tests run: $f not run: the pack marks it wholeOnly (test.files.\"$f\".wholeOnly), so only a whole-suite run runs it"
    else run+=("$f"); fi
  done
  [ ${#run[@]} -gt 0 ] || { echo "conveyor: tests run: no test file to run; nothing run" >&2; return 2; }
  wt=$CARDS/testsrun/$(od -An -N6 -tx1 /dev/urandom | tr -d ' \n'); res=$wt.results
  mkdir -p "${wt%/*}" && f=$({ git -C "$MAIN" worktree add -q --detach "$wt" "$sha" && deps "$wt"; } 2>&1 < /dev/null) && : > "$res" \
    || { echo "conveyor: tests run: the copy of $BRANCH to run in could not be made: ${f:0:300}; nothing run" >&2; tadrop "$wt"; rm -rf "$wt".*; return 1; }
  # A stop (TERM, INT or HUP) ends the file that runs (taend(), as tarunfile() ends one) and goes on below: the files
  # that ended are recorded and the copy of main goes.
  trap 'stopped=1' TERM INT HUP
  for f in "${run[@]}"; do
    [ -z "$stopped" ] || break
    n=$((n + 1)); printf 'fail\t%s\n' "$f" > "$wt.rerun"; rm -f "$wt.res"
    ( tests "$wt" test.fileCommand alone > /dev/null 2>&1; printf '%s\t%s\n' "$?" "$TEST_RUN" > "$wt.res" ) & tp=$!
    [ -n "$stopped" ] || wait "$tp"
    if [ -n "$stopped" ]; then
      trap '' TERM INT HUP; taend "$tp"; wait "$tp" 2>/dev/null
      echo "conveyor: tests run: stopped while $f ran, so it and the files after it are not recorded" >&2; bad=1; break
    fi
    rc='' s=''; IFS=$'\t' read -r rc s < "$wt.res" 2>/dev/null
    # A run with no result (voidrun(), lib/testrun.sh: a file a host problem kept from starting, a run killed by a
    # signal, logs that name no test) is no fail of the file.
    if [ -z "$s" ]; then x=$(tail -n 3 "$wt.test" 2>/dev/null); elif ! x=$(voidrun "$wt" "$rc"); then x=''; fi
    [ -z "$x" ] || { echo "conveyor: tests run: $f did not run, so it and the files after it are not recorded: $x" >&2; bad=1; break; }
    [ "$rc" = 0 ] && x=ok || { x=fail; bad=1; }
    # Its runner's times of it; the command's clock seconds when it gave none. A time not in seconds (1e-05) is left out.
    tm=$(timed "$wt" 2>/dev/null | jq -r --arg f "$f" --arg s "$s" '.[$f] as $t | [$t.sec // ($s | tonumber), $t.cpu] | map(if . == null then "" else tostring end)
      | if (.[0] | test("^[0-9]+(\\.[0-9]+)?$") | not) then empty elif (.[1] | test("^[0-9]+(\\.[0-9]+)?$")) then join("\t") else .[0] end' 2>/dev/null)
    printf '%s\t%s%s\n' "$f" "$x" "${tm:+$'\t'$tm}" >> "$res"
    echo "conveyor: tests run: $f: $x ($n of ${#run[@]})"
  done
  trap - TERM INT HUP
  tadrop "$wt"
  [ ! -s "$res" ] || suitehand "$res" "$sha" || bad=1
  rm -rf "$wt".*
  [ "$bad" = 0 ]
}

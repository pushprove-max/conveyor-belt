#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# test-changed.sh's selection on a scratch map: which cases a change to an area's file, a case file, a Board or
# shell test file or the map itself runs, what a map line must be, the shellcheck of changed lines and the time
# lines; and this checkout's own map check (every engine source file in exactly one area).
set -u
HERE=$(cd "$(dirname "$0")" && pwd -P); ROOT=$(dirname "$HERE")
# shellcheck source=.conveyor/tests/loadlimit-helper.sh
. "$HERE/tests/loadlimit-helper.sh" # loadlimit: a time limit scaled by the run's load factor
# The scratch repo, ok/no, ran and part are in test-changed.lib.sh.
. "$HERE/test-changed.lib.sh"

# hold_parts <part>...: in this subshell, each named part calls held, which waits at the part's own gate until it is
# let go. held first adds the part to $B/on (the parts started and not ended), writes how many are there to
# $B/most, and says on $B/ready that it is held. Each time part waits for a slot, every part started so far has
# first said it is held, then only the newest one not let go is let go: so no part ends before every part started
# with it has counted it, and the largest count in $T/most is the most parts that ran at once, at every wait and
# not only the first. As the newest part goes first, the parts end in an order that is not their start order.
hold_parts() {
  mkfifo "$T/ready" && exec {HOLD_READY_FD}<> "$T/ready" && mkdir "$T/on" || return 1
  declare -gA HOLD_FD=(); HOLD_SEEN=0; HOLD_FREED=" "; HOLD_PIDS=" "; local p fd
  for p in "$@"; do mkfifo "$T/gate-$p" && exec {fd}<> "$T/gate-$p" || return 1; HOLD_FD[$p]=$fd; done
  read() { [ "$*" != "-r -u $PART_FD" ] || hold_next; builtin read "$@"; }
}
held() {
  : > "$B/on/$1"; local on=("$B"/on/*) me=$BASHPID; echo "${#on[@]}" >> "$B/most"
  # The pid of the background job part started this part in (this subshell's parent), for hold_ready: me, as $BASHPID
  # in the $() is the $()'s own.
  echo "$1 $(ps -o ppid= -p "$me" | tr -d ' ')" > "$B/ready"; builtin read -r _ < "$B/gate-$1"; rm -f "$B/on/$1"
}
# hold_ready: waits until each part started so far has said it is held, the newest job part started ($!) included,
# though PARTS does not name it yet; a part that stopped before it, or never started, fails the case (in $T/most.err)
# rather than waits for ever. Bug it catches: a part that started its job before its slot wait, and added itself to
# PARTS after it, was not waited for, so a count of 2 passed while 3 parts ran.
hold_ready() {
  local last=$! pid
  while [ "$HOLD_SEEN" -lt "${#PARTS[@]}" ] || [[ $HOLD_PIDS != *" $last "* ]]; do
    builtin read -r -t "$(loadlimit 30)" -u "$HOLD_READY_FD" _ pid \
      || { echo "only $HOLD_SEEN of the parts ${PARTS[*]} said they were held, or not the newest job started ($last)" >> "$T/most.err"; return 1; }
    HOLD_SEEN=$((HOLD_SEEN + 1)); HOLD_PIDS+="$pid "
  done
}
hold_free() { printf 'go\n' >&"${HOLD_FD[$1]}"; HOLD_FREED+="$1 "; }
# hold_next: at a slot wait, lets the newest started part go, once every started part is held.
hold_next() {
  local i; hold_ready
  for ((i = ${#PARTS[@]} - 1; i >= 0; i--)); do
    [[ $HOLD_FREED == *" ${PARTS[i]} "* ]] || { hold_free "${PARTS[i]}"; return; }
  done
}
# let_go: after the parts start, lets every part still held go, once each one is held: so a part that never waited
# for a slot still counts every part it started with, and the check fails rather than waits for ever.
let_go() { local p; hold_ready; for p in "${PARTS[@]}"; do [[ $HOLD_FREED == *" $p "* ]] || hold_free "$p"; done; }
# most: the largest count of parts that ran at once, or the error that stopped the count.
most() { [ ! -s "$T/most.err" ] && sort -n "$T/most" 2>&1 | tail -n 1 || cat "$T/most.err"; }
# part's cap (issue 2200): with CONVEYOR_TEST_PART_JOBS=2, parts c3, c4 and c5 each wait for a slot, and no more than
# 2 parts ever run at once. Bug it catches: a cap that started a part before it waited for a slot, a part that waited
# once and then started the rest with no wait, or a wait that missed a part that had ended (wait -n on a list of ids)
# and so never started the next one. The parts end c2, c3, c4, then c1 and c5 (hold_parts), so results must print
# them in the order they started, not the order they ended, and still fail a part that wrote no .end. This part
# starts real parts because the cap is what part does when its jobs run: a call of one helper cannot show it.
p_partcap() {
  (cp "$T/map" "$T/scratch.json" && hold_parts c1 c2 c3 c4 c5 || exit 1
    # shellcheck disable=SC2034 # PARTS is read by results, in test-changed.lib.sh
    PARTS=(); export CONVEYOR_TEST_PART_JOBS=2
    p_c1() { held c1; ok c1; }; p_c2() { held c2; ok c2; }; p_c3() { held c3; ok c3; }
    p_c4() { held c4; ok c4; }; p_c5() { held c5; exit 3; }
    for p in c1 c2 c3 c4 c5; do part "$p"; done; let_go
    # In this shell, not in $(): wait in a command substitution cannot wait for this shell's parts.
    results > "$T/cap.out"; rc=$?; out=$(cat "$T/cap.out")
    want=$(printf '%s\n' "ok 1 - c1" "ok 2 - c2" "ok 3 - c3" "ok 4 - c4" "not ok 5 - part c5 did not run to its end")
    [ "$(most)" = 2 ] && ok "CONVEYOR_TEST_PART_JOBS=2: at most 2 of 5 parts ran at once, at each slot wait" \
      || no "CONVEYOR_TEST_PART_JOBS=2, parts c1 to c5: the most parts that ran at once: $(most)"
    [ "$out" = "$want" ] && [ "$rc" != 0 ] && ok "under the cap, results prints the parts in start order and fails one with no .end" \
      || no "under the cap, results printed (exit $rc): $out") || no "the cap's parts stopped before their checks (exit $?)"
}
# part's cap on odd input: CONVEYOR_TEST_PART_JOBS=0 is no count (the cap is 4, not 0 or 1), and slots copied from
# the shell this subshell came from ($$, with its count of parts) are not this shell's: part opens its own.
p_partcapodd() {
  (cp "$T/map" "$T/scratch.json" && hold_parts o1 o2 o3 o4 o5 || exit 1
    # shellcheck disable=SC2034 # PARTS, PART_OWN and PART_N are read by part and results, in test-changed.lib.sh
    PARTS=() PART_OWN=$$ PART_N=99; export CONVEYOR_TEST_PART_JOBS=0
    p_o1() { held o1; ok o1; }; p_o2() { held o2; ok o2; }; p_o3() { held o3; ok o3; }
    p_o4() { held o4; ok o4; }; p_o5() { held o5; ok o5; }
    for p in o1 o2 o3 o4 o5; do part "$p"; done; let_go
    results > "$T/odd.out"; rc=$?
    [ "$(most)" = 4 ] && ok "CONVEYOR_TEST_PART_JOBS=0 and copied slots: 4 of 5 parts ran at once, and o5 waited for a slot" \
      || no "CONVEYOR_TEST_PART_JOBS=0, PART_OWN=\$\$, PART_N=99, parts o1 to o5: the most parts that ran at once: $(most)"
    [ "$rc" = 0 ] && [ "$(grep -c '^ok ' "$T/odd.out")" = 5 ] && ok "every odd-input part ran to its end" \
      || no "odd-input parts (exit $rc): $(cat "$T/odd.out")") || no "the odd-input parts stopped before their checks (exit $?)"
}

# This checkout's own map: every engine source file is in exactly one area.
p_checkout() {
  out=$(cd "$ROOT" && bash .conveyor/test-changed.sh --check 2>&1) && ok "this checkout's engine area map passes" || no "this checkout's map: $out"
}
# Bug it catches: a change to treecheck() alone (conveyor/lib/donewhen.sh) did not run packread.test.sh, whose packbroken
# and packnul cases reach it only through `eng run`, where the caller scan does not see it: its area must list them.
p_treecheckmap() {
  out=$(cd "$ROOT" && bash .conveyor/test-changed.sh --map 2>&1) \
    && jq -e '[.areas[] | select(.files | index("conveyor/lib/donewhen.sh")) | .tests == "all" or (.tests | index("packread.test.sh") != null)] | any' <<<"$out" > /dev/null \
    && ok "the area of conveyor/lib/donewhen.sh runs packread.test.sh" || no "the area of conveyor/lib/donewhen.sh does not list packread.test.sh: $(jq -c '.areas | map_values(select(.files | index("conveyor/lib/donewhen.sh")))' <<<"$out" 2>&1 | cut -c1-500)"
}

p_area() {
  echo two >> "$R/conveyor/x.sh"
  got=$(ran)
  [ "$got" = "aone atwo" ] && [ "$(cat "$T/rc")" = 0 ] && ok "a session runs only the changed area's cases" || no "session, area a changed: ran '$got', exit $(cat "$T/rc"): $(cat "$T/out")"
  got=$(CONVEYOR_TEST_LOG=$T/log ran)
  [ "$got" = "aone atwo" ] && ok "the test step, like a session, runs only the changed area's cases" || no "test step, area a changed: ran '$got': $(cat "$T/out")"
  # The test step's record of a failed run names the files that failed from this log, not from the output.
  mkdir "$T/steplog"; echo 'exit 1' > "$R/conveyor/conveyor.test.sh"
  CONVEYOR_TEST_LOG=$T/steplog ran > /dev/null
  # It says too what it selected out of how many: the runner, which changed, so all 3 cases, out of the 2 case files,
  # each a test file of its own (issue 214); why it ran (each changed file that selected it), and that it ran every
  # case file (issue 517), each as a file it started (issue 584); that the runner started it (TESTRUN start: share_run,
  # .conveyor/test-share.sh), with no TESTRUN wait line as it had room at once, so a run that ran out of time while it
  # still waited does not name it as the file that ran out of time.
  [ "$(cat "$T/rc")" = 1 ] && [ "$(tr '\n' '|' < "$T/steplog/test-changed.log")" = "TESTRUN files=1 of=2|TESTRUN cases=3 of=3|== conveyor/conveyor.test.sh|TESTRUN why	conveyor/conveyor.test.sh	the card changed conveyor/conveyor.test.sh|TESTRUN why	conveyor/conveyor.test.sh	the card changed conveyor/x.sh|TESTRUN whole-suite|TESTRUN start	conveyor/conveyor.test.sh|TESTRUN nested	conveyor/conveyor.test.sh	conveyor/tests/a.test.sh|TESTRUN nested	conveyor/conveyor.test.sh	conveyor/tests/b.test.sh|-- FAIL conveyor/conveyor.test.sh|" ] \
    && ok "the test step's log says what it selected, names each file as it begins and how it ended" || no "test step log: exit $(cat "$T/rc"): $(cat "$T/steplog/test-changed.log" 2>&1)"
}

p_selected() {
  # A change no test touches selects nothing, and its log says so (the step records "nothing selected").
  mkdir "$T/nolog"; CONVEYOR_TEST_LOG=$T/nolog ran > /dev/null
  [ "$(cat "$T/rc")" = 0 ] && [ "$(tr '\n' '|' < "$T/nolog/test-changed.log")" = "TESTRUN files=0 of=2|TESTRUN cases=0 of=3|" ] \
    && ok "the test step's log of a change no test touches says nothing was selected" || no "nothing selected: exit $(cat "$T/rc"): $(cat "$T/nolog/test-changed.log" 2>&1)"
  echo two >> "$R/conveyor/x.sh"
  mkdir "$T/alog"; CONVEYOR_TEST_LOG=$T/alog ran > /dev/null
  [ "$(head -n 2 "$T/alog/test-changed.log" | tr '\n' '|')" = "TESTRUN files=1 of=2|TESTRUN cases=2 of=3|" ] \
    && ok "the test step's log says it selected area a's 2 of the 3 cases, in its 1 of the 2 case files" || no "area a's cases: $(cat "$T/alog/test-changed.log" 2>&1)"
}

# A Board test file's cases count too, selected and in all: its 2 node tests beside area a's 2 engine cases, of 5.
p_boardcount() {
  echo two >> "$R/conveyor/x.sh"
  mkdir -p "$R/board/__tests__"; printf "import test from 'node:test';\ntest('one', () => {});\ntest('two', () => {});\n" > "$R/board/__tests__/v.test.mjs"
  mkdir "$T/blog"; CONVEYOR_TEST_LOG=$T/blog ran > /dev/null
  [ "$(head -n 2 "$T/blog/test-changed.log" | tr '\n' '|')" = "TESTRUN files=2 of=3|TESTRUN cases=4 of=5|" ] \
    && ok "the test step's log counts a Board test file's cases among those selected" || no "board cases: $(cat "$T/blog/test-changed.log" 2>&1)"
}

# A shell test file's cases count too: its 2 checks beside area a's 2 engine cases, of 5.
shellfile() { mkdir -p "$R/tool"; printf 'check() { :; }\ncheck "one" 1 1\ncheck "two" 1 1\n' > "$R/tool/s.test.sh"; }
p_shellcount() {
  echo two >> "$R/conveyor/x.sh"; shellfile
  mkdir "$T/slog"; CONVEYOR_TEST_LOG=$T/slog ran > /dev/null
  [ "$(head -n 2 "$T/slog/test-changed.log" | tr '\n' '|')" = "TESTRUN files=2 of=3|TESTRUN cases=4 of=5|" ] \
    && ok "the test step's log counts a shell test file's cases among those selected" || no "shell cases: $(cat "$T/slog/test-changed.log" 2>&1)"
  # Bug: with no time line, the loop recorded no time of a test file the card adds.
  # The engine's runner is no test file of its own: it times its case files (p_enginetime), never itself.
  [ "$(grep '^TESTRUN sec' "$T/slog/test-changed.log" | grep -cE '^TESTRUN sec	tool/s\.test\.sh	[0-9]+\.[0-9]	[0-9]+\.[0-9]$')" = 1 ] \
    && ! grep -q '^TESTRUN sec	conveyor/conveyor.test.sh' "$T/slog/test-changed.log" \
    && ok "the test step's log times the shell test file it ran, once, and not the engine's runner" || no "time line: $(cat "$T/slog/test-changed.log" 2>&1)"
}

# Bug: the cases counted above for a Board or shell test file were never recorded as ended, so the loop's live record
# showed them as not done, and their failures were not counted. Each one is now recorded when its file ends. A Board
# file of 3 tests with 2 failing (node's summary says `fail 2`) gives 2 in failed and 1 in ok. A shell file that passes
# gives both of its checks in ok.
p_ended() {
  echo two >> "$R/conveyor/x.sh"; shellfile
  mkdir -p "$R/board/__tests__"; printf "import test from 'node:test';\ntest('one', () => {});\ntest('two', () => { throw new Error('x'); });\ntest('three', () => { throw new Error('y'); });\n" > "$R/board/__tests__/v.test.mjs"
  mkdir "$T/clog"; CONVEYOR_TEST_LOG=$T/clog ran > /dev/null
  got=$(cd "$T/clog/cases" && find . -type f | sort | tr '\n' ' ')
  [ "$(cat "$T/rc")" = 1 ] && [ "$got" = "./failed/board:__tests__:v.test.mjs#1 ./failed/board:__tests__:v.test.mjs#2 ./ok/board:__tests__:v.test.mjs#3 ./ok/tool:s.test.sh#1 ./ok/tool:s.test.sh#2 " ] \
    && ok "the test step records a Board and a shell test file's cases as ended, the failed ones apart" || no "case records: exit $(cat "$T/rc"), '$got': $(cat "$T/out")"
}

# Bug (issue 452): a test run wrote a fake Foreman claim into the real main checkout's conveyor/state/foreman, and the
# run passed. A test file that writes the Foreman's mark there fails the run and is named; one beside it that does not
# is not (the mark is compared again from what the last file left).
p_realstate() {
  echo two >> "$R/conveyor/x.sh"; shellfile
  echo 'd=$(dirname "$0")/../conveyor/state/foreman; mkdir -p "$d" && echo "a3a3a3a3-0000 x" > "$d/session"' > "$R/tool/claim.test.sh"
  ran > /dev/null
  [ "$(cat "$T/rc")" = 1 ] && grep -qF "tool/claim.test.sh changed the Foreman's mark in the main checkout's state" "$T/out" \
    && [ "$(grep -c "changed the Foreman's mark" "$T/out")" = 1 ] \
    && ok "a test file that writes the Foreman's mark in the main checkout's state fails the run, and it alone is named" \
    || no "Foreman's mark written: exit $(cat "$T/rc"): $(cat "$T/out")"
}

p_filter() {
  echo two >> "$R/conveyor/x.sh"
  got=$(CONVEYOR_TEST_LOG=$T/log CONVEYOR_SHELL_TEST_CASE=aone ran)
  [ "$got" = "aone atwo" ] && ok "the test step runs the area's cases even with a case filter in its environment" || no "test step, inherited filter aone: ran '$got': $(cat "$T/out")"
}

# Bug (issue 446): Rules' Undo is tested in dashboard-view.ct2-needs.test.mjs, a file named after no Rules part, so a
# change to .claude/dashboard/panels/rules.js did not select it and landed with it failing. It is selected; a test file
# that only mentions rules.js (as a fixture's text may) is not.
p_named() {
  local n=.claude/scripts/__tests__/dashboard-view.ct2-needs.test.mjs o=.claude/scripts/__tests__/other.test.mjs
  mkdir -p "$R/.claude/scripts/__tests__" "$R/.claude/dashboard/panels"
  echo "test('x', () => {});" > "$R/$n"; echo "// .claude/dashboard/panels/rules.js" > "$R/$o"
  echo one > "$R/.claude/dashboard/panels/rules.js"
  git -C "$R" add -A && git -C "$R" commit -qm board
  echo two >> "$R/.claude/dashboard/panels/rules.js"
  mkdir "$T/nlog"; CONVEYOR_TEST_LOG=$T/nlog ran > /dev/null
  got=$(sed -n 's/^== //p' "$T/nlog/test-changed.log" | tr '\n' ' ')
  [ "$got" = "$n " ] && ok "a change to panels/rules.js selects dashboard-view.ct2-needs, and not a test file that only mentions it" \
    || no "rules.js changed: ran '$got': $(cat "$T/out")"
}

# Bug (issue 463): a test is selected by its name, <stem>-*, so a change to dashboard.sh alone selected every
# dashboard-* test: the page's dashboard-view.* and those of dashboard_server.py (43 of 90 files). A test named
# <stem>-<rest> is the longest source name's it starts with (`_` read as `-`); the page's dashboard-view names no
# file (test-changed.sh NAMED). A Board of each kind: dashboard.sh with its own test, a test of it named after
# nothing else (collector) and three it runs named after dashboard_limit.py and dashboard_server.py (TESTS_OF); one of
# dashboard_server.py's it does not run; two of the page's. And a part of dashboard.sh and one of dashboard_server.py,
# named after no test (test-changed.sh PART_OF).
board463() {
  local s=$R/.claude/scripts f
  mkdir -p "$s/__tests__"
  for f in dashboard.sh dashboard_server.py dashboard_limit.py dashboard_panels.sh dashboard_server_auth.py; do echo one > "$s/$f"; done
  for f in dashboard dashboard-limit dashboard-limit-wait dashboard-server dashboard-server-local; do echo 'exit 0' > "$s/__tests__/$f.test.sh"; done
  for f in dashboard-collector-incremental dashboard-view.needs dashboard-view.page-tabs; do echo '// none' > "$s/__tests__/$f.test.mjs"; done
  git -C "$R" add -A && git -C "$R" commit -qm board
  echo two >> "$s/$1"
  mkdir "$T/olog"; CONVEYOR_TEST_LOG=$T/olog ran > /dev/null
  sed -n 's/^== .claude\/scripts\/__tests__\///p' "$T/olog/test-changed.log" | sorted
}
p_owned() {
  got=$(board463 dashboard.sh)
  [ "$got" = "dashboard-collector-incremental.test.mjs dashboard-limit-wait.test.sh dashboard-limit.test.sh dashboard-server.test.sh dashboard.test.sh " ] \
    && ok "a change to dashboard.sh selects its own tests and those that run it, not the page's or another source file's" \
    || no "dashboard.sh changed: ran '$got': $(cat "$T/out")"
}
p_ownedpy() {
  got=$(board463 dashboard_server.py)
  [ "$got" = "dashboard-server-local.test.sh dashboard-server.test.sh " ] \
    && ok "a change to dashboard_server.py selects the dashboard-server tests, its by name" \
    || no "dashboard_server.py changed: ran '$got': $(cat "$T/out")"
}
# Bug caught: a part of a Board script is named after no test, so a change to it alone selected no test of its script.
p_partsh() {
  got=$(board463 dashboard_panels.sh)
  [ "$got" = "dashboard-collector-incremental.test.mjs dashboard-limit-wait.test.sh dashboard-limit.test.sh dashboard-server.test.sh dashboard.test.sh " ] \
    && ok "a change to a part of dashboard.sh selects dashboard.sh's tests" \
    || no "dashboard_panels.sh changed: ran '$got': $(cat "$T/out")"
}
# And a test .conveyor/test-links.json links to dashboard_server.py (page-tabs here) was skipped for a change to its part.
p_partpy() {
  echo '{".claude/scripts/dashboard_server.py": [".claude/scripts/__tests__/dashboard-view.page-tabs.test.mjs"]}' > "$R/.conveyor/test-links.json"
  got=$(board463 dashboard_server_auth.py)
  [ "$got" = "dashboard-server-local.test.sh dashboard-server.test.sh dashboard-view.page-tabs.test.mjs " ] \
    && ok "a change to a part of dashboard_server.py selects dashboard_server.py's tests and linked tests" \
    || no "dashboard_server_auth.py changed: ran '$got': $(cat "$T/out")"
}
# dashboard_server.py's handler is tested in process by files named after no part of it (TESTS_OF), beside the
# harness they share (dashboard_handlers.py). Bug it catches: a change to a part selected only the dashboard-server
# tests, so the handler's in-process tests never ran for it. dashboard-stream.test.sh runs its live feed (GET /events)
# over TLS: a change to the handler takes it too, or the feed's socket checks never ran for it. A change to dashboard.sh
# takes the one that runs its --restart and --history (TESTS_OF), and not the others by their name.
handlers463() {
  local s=$R/.claude/scripts/__tests__ f
  mkdir -p "$s"; echo 'pass' > "$s/dashboard_handlers.py"; echo 'exit 0' > "$s/dashboard-stream.test.sh"; echo one > "$s/../dashboard_stream.py"
  for f in dashboard-handlers dashboard-handlers-control dashboard-handlers-users; do echo 'pass' > "$s/$f.test.py"; done
  board463 "$1"
}
p_handlers() {
  got=$(handlers463 dashboard_server_handler.py)
  [ "$got" = "dashboard-handlers-control.test.py dashboard-handlers-users.test.py dashboard-handlers.test.py dashboard-server-local.test.sh dashboard-server.test.sh dashboard-stream.test.sh " ] \
    && ok "a change to a part of dashboard_server.py selects the handler's in-process tests" \
    || no "dashboard_server_handler.py changed: ran '$got': $(cat "$T/out")"
}
p_handlersname() {
  got=$(handlers463 dashboard.sh)
  [ "$got" = "dashboard-collector-incremental.test.mjs dashboard-handlers.test.py dashboard-limit-wait.test.sh dashboard-limit.test.sh dashboard-server.test.sh dashboard.test.sh " ] \
    && ok "a change to dashboard.sh takes the handler test that runs it, and not the others by their name" \
    || no "dashboard.sh changed with the handler's tests beside it: ran '$got': $(cat "$T/out")"
}

# A deleted engine file's area is gone from the map with it (its case file listed by another area, as the check
# asks), so its change runs every case, in a session and the step.
p_deleted() {
  rm "$R/conveyor/x.sh"; jq 'del(.areas.a) | .areas.b.tests += ["a.test.sh"]' "$T/map" | lines > "$R/.conveyor/engine-areas.json"
  got=$(ran)
  [ "$got" = ALL ] && [ "$(cat "$T/rc")" = 0 ] && ok "a session runs every case for a deleted engine file" || no "session, x.sh deleted: ran '$got', exit $(cat "$T/rc"): $(cat "$T/out")"
  got=$(CONVEYOR_TEST_LOG=$T/log ran)
  [ "$got" = ALL ] && ok "the test step runs every case for a deleted engine file" || no "test step, x.sh deleted: ran '$got': $(cat "$T/out")"
}

# Bug: a map change ran the whole engine test (a card that added four names to the map ran all 241 cases). It now runs
# the map's own test (a committed stub here, that records MAPTEST) and the case files whose naming changed, in a
# session and the step: a case file newly listed by an area runs, as it never ran on that area's files.
maptest() {
  echo 'echo MAPTEST >> "$(dirname "$0")/../ran"' > "$R/.conveyor/test-changed.test.sh"
  git -C "$R" add -A && git -C "$R" commit -qm maptest
}
p_mapadd() {
  maptest
  jq '.areas.b.tests = ["b.test.sh", "a.test.sh"]' "$T/map" | lines > "$R/.conveyor/engine-areas.json"
  got=$(mran2)
  [ "$got" = "MAPTEST aone atwo" ] && [ "$(cat "$T/rc")" = 0 ] && ok "a session runs the map's test and the newly listed case file for a map change, not every case" \
    || no "session, a.test.sh added to b: ran '$got', exit $(cat "$T/rc"): $(cat "$T/out")"
  got=$(CONVEYOR_TEST_LOG=$T/log mran2)
  [ "$got" = "MAPTEST aone atwo" ] && ok "the test step runs the map's test and the newly listed case file for a map change" || no "test step, a.test.sh added to b: ran '$got': $(cat "$T/out")"
}
# Bug it catches: the map's own test was split in files (issues 959, 1739) and a map change ran only the one named
# test-changed.test.sh, so the checks of this checkout's map in the other files (p_checkout, p_union, the map copy's
# parts) never ran on a map change. A map change, made by the card or by main (a `main` line), runs the three files
# that read the map, not the rerun file.
p_mapareas() {
  local t
  for t in areas rerun map; do echo "echo MAP$t >> \"\$(dirname \"\$0\")/../ran\"" > "$R/.conveyor/test-changed-$t.test.sh"; done
  maptest
  jq '.areas.b.tests = ["b.test.sh", "a.test.sh"]' "$T/map" | lines > "$R/.conveyor/engine-areas.json"
  got=$(mran2)
  [ "$got" = "MAPTEST MAPareas MAPmap aone atwo" ] && [ "$(cat "$T/rc")" = 0 ] \
    && ok "a map change runs test-changed.test.sh, test-changed-map.test.sh and test-changed-areas.test.sh, not test-changed-rerun.test.sh" \
    || no "map change, four map test files: ran '$got', exit $(cat "$T/rc"): $(cat "$T/out")"
  # The run again: the card's change (each of the four files edited) selects all four, and all four passed; main's
  # map change runs again only the three that read the map.
  git -C "$R" checkout -q -- .conveyor/engine-areas.json
  for t in "" -areas -rerun -map; do echo ': two' >> "$R/.conveyor/test-changed$t.test.sh"; done
  printf 'change\tabc\n' > "$T/rerun"
  for t in "" -areas -rerun -map; do printf 'pass\t.conveyor/test-changed%s.test.sh\n' "$t" >> "$T/rerun"; done
  printf 'main\t.conveyor/engine-areas.json\n' >> "$T/rerun"
  got=$(CONVEYOR_TEST_LOG=$T/log CONVEYOR_TEST_RERUN=$T/rerun mran2)
  [ "$got" = "MAPTEST MAPareas MAPmap" ] && ok "after main changed the map, the three map test files run again, not the rerun file" \
    || no "main changed the map, four map test files: ran '$got': $(cat "$T/out")"
}
# Bug it catches: the map's tests were split (issue 1739) and .conveyor/test-links.json, which a card's Test step reads
# when main changed the map, kept the old two files, so the step skipped the third. The link lists exactly the
# MAPTESTS files of the real test-changed.sh.
p_maplinks() {
  want=$(sed -n 's/^MAPTESTS="\(.*\)"$/\1/p' "$ROOT/.conveyor/test-changed.sh" | tr ' ' '\n' | sort)
  got=$(jq -r '.["main:.conveyor/engine-areas.json"][]' "$ROOT/.conveyor/test-links.json" | grep '^\.conveyor/test-changed' | sort)
  [ -n "$want" ] && [ "$got" = "$want" ] && ok "a main change to the map links each of the map's test files" \
    || no "main:.conveyor/engine-areas.json links '$got', MAPTESTS is '$want'"
}
p_mapmove() {
  maptest
  # An engine file moved from one area to another runs both areas' case files: the cases it leaves and the ones it joins.
  jq '.areas.a.files = [] | .areas.b.files += ["conveyor/x.sh"]' "$T/map" | lines > "$R/.conveyor/engine-areas.json"
  got=$(mran2)
  [ "$got" = "MAPTEST aone atwo bone" ] && ok "a map change that moves an engine file runs both areas' case files" || no "x.sh moved from a to b: ran '$got': $(cat "$T/out")"
  # A file added to an "all" area runs every case.
  jq '.areas.core.files += ["conveyor/x.sh"] | .areas.a.files = []' "$T/map" | lines > "$R/.conveyor/engine-areas.json"
  got=$(mran2)
  [ "$got" = "ALL MAPTEST" ] && ok "a map change to an \"all\" area's files runs every case" || no "x.sh moved to core: ran '$got': $(cat "$T/out")"
}
p_mapcore() {
  maptest
  # A map change beside a change to what every case runs through still runs every case.
  jq '.areas.b.tests = ["b.test.sh", "a.test.sh"]' "$T/map" | lines > "$R/.conveyor/engine-areas.json"; echo two >> "$R/conveyor/core.sh"
  got=$(mran2)
  [ "$got" = "ALL MAPTEST" ] && ok "a map change with a core change runs every case" || no "map and core changed: ran '$got': $(cat "$T/out")"
  echo one > "$R/conveyor/core.sh"
  # A map that cannot be read at HEAD gives nothing to compare with: every case runs.
  echo '{not json' > "$R/.conveyor/engine-areas.json"; git -C "$R" commit -qam badmap
  jq '.areas.b.tests = ["b.test.sh", "a.test.sh"]' "$T/map" | lines > "$R/.conveyor/engine-areas.json"
  got=$(mran2)
  [ "$got" = "ALL MAPTEST" ] && ok "a map that is not JSON at HEAD runs every case" || no "map not JSON at HEAD: ran '$got': $(cat "$T/out")"
}

# An area with no case files would let its source change run no test at all.
p_emptyarea() {
  jq '.areas.a.tests = []' "$T/map" | lines > "$R/.conveyor/engine-areas.json"
  echo two >> "$R/conveyor/x.sh"
  ran > /dev/null
  [ "$(cat "$T/rc")" = 1 ] && grep -q '^a: an area of .* with no case files' "$T/out" \
    && ok "an area with no case files fails the map check" || no "area a with no test line: exit $(cat "$T/rc"): $(cat "$T/out")"
}

# A line of the map that is not one of its shapes is not passed over: an area's files written as a list (the map's
# old shape, one long line per area) would leave x.sh in no area's files unseen, and an area with both "all" and a case
# file says two things. Either makes the map unreadable, and the check fails.
p_badline() {
  for l in '{"area": "a", "files": ["conveyor/x.sh"]}' '{"area": "a", "tests": "all"}'; do
    { lines < "$T/map" | grep -v '"file":"conveyor/x.sh"'; echo "$l"; } > "$R/.conveyor/engine-areas.json"
    (cd "$R" && bash .conveyor/test-changed.sh --check) > "$T/out" 2>&1
    [ $? = 1 ] && grep -q 'engine-areas.json could not be read' "$T/out" && ok "a map line $l fails the map check" || no "map line $l: $(cat "$T/out")"
  done
}

# Bug (#436: the map was shared in 5 of a day's 11 landing clashes): each area's lists were one long line, so two cards
# that each added a file to one area always clashed. The map is one fact a line, merged keeping both sides (this
# checkout's .gitattributes): a card that adds a file to the claim area, after the same line as main did, merges onto
# main three-way as the landing merges it (git apply --3way, claim.sh settle()), with no conflict, and the map reads both.
p_union() {
  local u=$T/u f
  mkdir -p "$u/.conveyor" && cp "$HERE/test-changed.sh" "$HERE/funcs.awk" "$HERE/test-share.sh" "$HERE/engine-areas.json" "$u/.conveyor/" && cp "$ROOT/.gitattributes" "$u/" \
    && git -C "$u" init -q && git -C "$u" add -A && git -C "$u" commit -qm init || { no "the map's merge: no scratch repo"; return; }
  f=$u/.conveyor/engine-areas.json
  for n in one two; do
    awk -v l="{\"area\": \"claim\", \"file\": \"conveyor/lib/$n.sh\"}" '{ print } $0 == "{\"area\": \"claim\", \"file\": \"conveyor/lib/claim.sh\"}" { print l }' \
      "$HERE/engine-areas.json" > "$f"
    [ $n = two ] || { git -C "$u" diff > "$T/one.patch"; continue; }
    git -C "$u" commit -qam "main adds two.sh"
  done
  if (cd "$u" && git apply --3way --index "$T/one.patch") > "$T/out" 2>&1 \
    && (cd "$u" && bash .conveyor/test-changed.sh --map) | jq -e '.areas.claim.files as $f | all("conveyor/lib/claim.sh", "conveyor/lib/one.sh", "conveyor/lib/two.sh"; . as $x | $f | index($x))' >/dev/null; then
    ok "two changes that each add a file to one area of the map merge with no conflict, both files in it"
  else no "the map's merge of two added files: $(cat "$T/out") $(cat "$f")"; fi
}

# Issue 513 (D3). Bug: a changed case file ran whole, every case of it, when a card only edited or added one. A case
# file whose shared part (lines outside its t_<case> functions) is the same but for comments runs only the cases it
# changed (atwo's body, under a new comment) and added (btwo), not aone or bone.
p_casefile() {
  printf 't_aone() {\n  :\n}\n# A comment on atwo.\nt_atwo() {\n  true\n}\n' > "$R/conveyor/tests/a.test.sh"
  echo 't_btwo() { :; }' >> "$R/conveyor/tests/b.test.sh"
  got=$(mran2)
  [ "$got" = "atwo btwo" ] && ok "a session runs only the changed and added cases of a case file whose shared part is the same" \
    || no "session, atwo changed and btwo added: ran '$got': $(cat "$T/out")"
}
# A change to a case file's shared part runs the file whole: a.test.sh's new helper, beside its changed atwo, runs aone
# too. So does a case of no shape it can read: b.test.sh's btwo with a line at the left (were it read as btwo's, a
# change to a helper after a case read as not ended would run that case alone).
p_caseshared() {
  printf 't_btwo() {\n  :\n}\n' >> "$R/conveyor/tests/b.test.sh"; git -C "$R" commit -qam btwo
  printf 'helper() {\n  :\n}\nt_aone() {\n  :\n}\nt_atwo() {\n  true\n}\n' > "$R/conveyor/tests/a.test.sh"
  printf 't_bone() {\n  :\n}\nt_btwo() {\nx=1\n}\n' > "$R/conveyor/tests/b.test.sh"
  got=$(mran2)
  [ "$got" = "aone atwo bone btwo" ] && ok "a change to a case file's setup, or a case it cannot read, runs the file whole" \
    || no "session, a.test.sh setup and b.test.sh shape changed: ran '$got': $(cat "$T/out")"
}
# A case file's `# timeout:` line is its time limit, a shared setting of its cases, not a comment: a new one runs the
# file whole. Bug: it was read as a comment, so the change ran no case and no run checked the new limit.
p_casetimeout() {
  printf '# timeout: 300\nt_aone() {\n  :\n}\nt_atwo() {\n  :\n}\n' > "$R/conveyor/tests/a.test.sh"
  got=$(mran2)
  [ "$got" = "aone atwo" ] && ! grep -q 'comment-only change' "$T/out" \
    && ok "a new # timeout: line in a case file runs the file whole" \
    || no "session, '# timeout: 300' added to a.test.sh: ran '$got': $(cat "$T/out")"
}

# The shellcheck of changed lines (issue 525). Bug: a card's unquoted variable (#461's P1) passed tests that only parsed.
p_scnew() {
  echo 'rm -f $@' >> "$R/conveyor/x.sh"; ran > /dev/null
  [ "$(cat "$T/rc")" = 1 ] && grep -q '^conveyor/x.sh:2:.*SC2068' "$T/out" && ok "a new shellcheck warning on a changed line fails the run" || no "unquoted \$@ added: exit $(cat "$T/rc"): $(cat "$T/out")"
}
# Bug: the engine's old warnings would fail every card that touched their file.
p_scold() {
  printf 'rm -f $@\none\n' > "$R/conveyor/x.sh"; git -C "$R" commit -qam old; echo two >> "$R/conveyor/x.sh"; ran > /dev/null
  [ "$(cat "$T/rc")" = 0 ] && ! grep -q SC2068 "$T/out" && ok "an old warning on a line the change did not touch passes" || no "old warning: exit $(cat "$T/rc"): $(cat "$T/out")"
  # With no shellcheck on the PATH, the run says so once and goes on.
  mkdir "$T/bin"; for d in ${PATH//:/ }; do ln -s "$d"/* "$T/bin/" 2>/dev/null; done; rm -f "$T/bin/shellcheck"; PATH=$T/bin ran > /dev/null
  [ "$(cat "$T/rc")" = 0 ] && [ "$(grep -c 'shellcheck is not installed' "$T/out")" = 1 ] && ok "a missing shellcheck says so and passes" || no "no shellcheck: exit $(cat "$T/rc"): $(cat "$T/out")"
  # Bug: a shellcheck that could not check the files (lint-shell.sh exit 2 or more) passed, its error lines dropped
  # as no finding on a changed line. A shellcheck that exits 3 (bad options) stands in for it.
  printf '%s\n' '#!/usr/bin/env bash' 'echo "shellcheck: bad option" >&2; exit 3' > "$T/bin/shellcheck"; chmod +x "$T/bin/shellcheck"
  PATH=$T/bin ran > /dev/null
  [ "$(cat "$T/rc")" = 1 ] && grep -q 'shellcheck could not check the changed shell files (exit 3)' "$T/out" && grep -q 'bad option' "$T/out" \
    && ok "a shellcheck that cannot check the files fails the run" || no "shellcheck exit 3: exit $(cat "$T/rc"): $(cat "$T/out")"
}

# Bug: an engine case file had no time line, so the time of one a card added or slowed was never recorded.
# The runner writes each case file's time and CPU seconds to the file CONVEYOR_TEST_TIMES names; the log has them
# under its path.
p_enginetime() {
  echo 't_btwo() { :; }' >> "$R/conveyor/tests/b.test.sh"
  echo 'printf "b.test.sh\t7.5\t3.2\n" > "$CONVEYOR_TEST_TIMES"' > "$R/conveyor/conveyor.test.sh"
  mkdir "$T/elog"; CONVEYOR_TEST_LOG=$T/elog ran > /dev/null
  [ "$(cat "$T/rc")" = 0 ] && [ "$(grep '^TESTRUN sec' "$T/elog/test-changed.log")" = "TESTRUN sec	conveyor/tests/b.test.sh	7.5	3.2" ] \
    && ok "the test step's log times an engine case file by the runner's time and CPU seconds of it" || no "engine time line: exit $(cat "$T/rc"): $(cat "$T/elog/test-changed.log" 2>&1)"
}

# Bug: a file's recorded time was its clock time, which on a busy machine is the load's. The log gives each file's CPU
# seconds too, of its own process tree: a file that sleeps 0.6 s uses next to none, one that burns CPU uses it,
# however long either took.
p_cputime() {
  mkdir -p "$R/tool"; echo 'sleep 0.6' > "$R/tool/idle.test.sh"
  echo 'i=0; while [ $i -lt 100000 ]; do i=$((i + 1)); done' > "$R/tool/busy.test.sh"
  mkdir "$T/clog"; CONVEYOR_TEST_LOG=$T/clog ran > /dev/null
  got=$(awk -F'\t' '$1 == "TESTRUN sec" { printf "%s %s %s|", $2, $3, $4 }' "$T/clog/test-changed.log")
  cpuok "$T/clog/test-changed.log" \
    && ok "the test step's log gives each file's CPU seconds, next to none for one that sleeps" \
    || no "CPU seconds, file clock CPU: '$got' (idle CPU limit $(loadlimit 100) ms: 100 ms times the load factor $CASE_LOAD): $(cat "$T/out")"
}
# cpuok <log>: whether the test step's log gives the idle file its 0.6 s of clock and at most 100 ms of CPU, and the
# busy file CPU seconds of its own, at most its clock and 100 ms: each 100 ms times the load factor (loadlimit).
cpuok() {
  awk -F'\t' -v lim="$(loadlimit 100)" '$1 == "TESTRUN sec" && $2 == "tool/idle.test.sh" { i = $3 >= 0.6 && $4 * 1000 <= lim }
    $1 == "TESTRUN sec" && $2 == "tool/busy.test.sh" { b = $4 >= 0.05 && $4 * 1000 <= $3 * 1000 + lim } END { exit !(i && b) }' "$1"
}
# Both CPU limits scale with the run's load factor: at 3 (a busy machine) the idle file's 0.2 CPU s and the busy file's
# 0.2 CPU s over its clock pass, at 1 each fails by itself (a log with the other row in its limit), so a limit left
# fixed at any value fails one side. Bug: a fixed 0.1 s failed a file whose code was right on a busy machine, and
# blocked a card.
p_cpuload() {
  printf 'TESTRUN sec\t%s\t%s\t%s\n' tool/idle.test.sh 0.62 0.2 tool/busy.test.sh 0.5 0.7 > "$T/cpu.log"
  printf 'TESTRUN sec\t%s\t%s\t%s\n' tool/idle.test.sh 0.62 0.2 tool/busy.test.sh 0.5 0.4 > "$T/cpu-idle.log"
  printf 'TESTRUN sec\t%s\t%s\t%s\n' tool/idle.test.sh 0.62 0.01 tool/busy.test.sh 0.5 0.7 > "$T/cpu-busy.log"
  (export CONVEYOR_LOAD_FACTOR=3; . "$HERE/tests/loadlimit-helper.sh"; cpuok "$T/cpu.log") \
    && ok "an idle file's 0.2 CPU s and a busy file's 0.2 CPU s over its clock pass the CPU check at a load factor of 3" \
    || no "an idle file's 0.2 CPU s or a busy file's 0.2 CPU s over its clock failed the CPU check at a load factor of 3: $(cat "$T/cpu.log")"
  local f
  for f in idle busy; do
    (export CONVEYOR_LOAD_FACTOR=1; . "$HERE/tests/loadlimit-helper.sh"; ! cpuok "$T/cpu-$f.log") \
      && ok "the $f file's 0.2 CPU s over its limit fails the CPU check at a load factor of 1" \
      || no "the $f file's 0.2 CPU s over its limit passed the CPU check at a load factor of 1: $(cat "$T/cpu-$f.log")"
  done
}

for p in checkout treecheckmap area selected boardcount shellcount ended realstate filter named owned ownedpy partsh partpy handlers handlersname deleted mapadd \
  mapareas maplinks mapmove mapcore emptyarea casefile caseshared casetimeout scnew scold enginetime cputime cpuload badline union partcap partcapodd; do part "$p"; done
results

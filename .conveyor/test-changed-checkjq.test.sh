#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# A card's Test step runs at most test.cardFiles (.conveyor/project.json) of the test files the area map and
# .conveyor/test-links.json give its change: with no failure history, the first that many of a test-changed.sh listing
# (CONVEYOR_TEST_LIST, which runs no test), as conveyor/lib/testlist.sh selfirst() keeps its order and testrun.sh
# testcap() keeps its first ones. This test asks the listing itself, with this checkout's real area map and links, as
# selfirst() does: a whole card run would pay for the loop to prove the same order. Bugs it catches:
# - The testfails and testtimeout cases of conveyor/tests/testruns.test.sh read the fails records through recok and
#   loop snapshot, which pass them through the record check (conveyor/pylib/schema.py). In the large record area, the
#   case files that sort before testruns.test.sh filled the card's few, and a card that changed the check alone ran
#   neither case.
# - A fix that listed linked files first pushed the area's own case files out of the few for other files: a card that
#   changed conveyor/jq/upnext.jq alone ran metrics.test.sh (its link) in place of deps.test.sh, whose t_dependsforms
#   calls upnext() directly.
# - With the links by name, deps.test.sh still sorted eighth of the pick area's case files, past the cap of five.
set -u
HERE=$(cd "$(dirname "$0")" && pwd -P)
# The scratch test-changed.sh runs the engine's pylib.testsel (tsel): the scratch checkout's pylib/ is a stub.
export CONVEYOR_TESTSEL_CODE=${HERE%/*}/conveyor
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
AT=@
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t${AT}example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t${AT}example.com
# The loop's test step sets these: left set, the listing would name the card's own files as well.
unset CONVEYOR_TEST_LOG CONVEYOR_SHELL_TEST_CASE CONVEYOR_TEST_FILE CONVEYOR_TEST_FILELIST CONVEYOR_TEST_RERUN CONVEYOR_TEST_CASES BASH_ENV
n=$(jq -er '.test.cardFiles' "$HERE/project.json") || { echo "not ok - test.cardFiles could not be read from .conveyor/project.json"; exit 1; }

# A scratch repo: the real script, this checkout's real area map and links, and a stub of one empty case for each
# case file the map names and each test file a link names, so the listing orders the real names.
R=$T/r; mkdir -p "$R/.conveyor" "$R/conveyor/tests" "$R/conveyor/jq"
cp "$HERE/test-changed.sh" "$HERE/funcs.awk" "$HERE/test-share.sh" "$HERE/lint-shell.sh" "$HERE/test-links.json" "$HERE/engine-areas.json" "$R/.conveyor/"
: > "$R/.conveyor/test-lint.sh"; : > "$R/.conveyor/no-browser-tests.sh"; : > "$R/.conveyor/no-records-split.sh"
{ jq -r 'select(has("test")) | "conveyor/tests/" + .test' "$HERE/engine-areas.json"; jq -r '.[][]' "$HERE/test-links.json"; } | LC_ALL=C sort -u > "$T/stubs"
while IFS= read -r f; do
  [[ $f != */* ]] || mkdir -p "$R/${f%/*}"
  case $f in conveyor/tests/*.test.sh) n0=${f##*/}; printf 't_%s() {\n  :\n}\n' "${n0%.test.sh}" > "$R/$f" ;; *) : > "$R/$f" ;; esac
done < "$T/stubs"
mkdir -p "$R/conveyor/pylib" && echo one > "$R/conveyor/pylib/schema.py"; echo one > "$R/conveyor/jq/upnext.jq"; : > "$R/.conveyor/test-map-areas.test.sh"
mkdir -p "$R/conveyor/lib" && cp "$HERE/../conveyor/lib/code.awk" "$R/conveyor/lib/"
git -C "$R" init -q && git -C "$R" add -A && git -C "$R" commit -qm init || { echo "not ok - the scratch repo could not be made"; exit 1; }
areas=$(cd "$R" && bash .conveyor/test-changed.sh --map) || { echo "not ok - the area map could not be read"; exit 1; }

# listing <changed file>: change the file alone and list ($T/list). The loop gives the listing the files the engine
# chose (CONVEYOR_TEST_FILELIST, $T/files; testsel()): the case files of the file's areas and the files its links name.
listing() {
  echo two >> "$R/$1"
  jq -rn --arg f "$1" --argjson a "$areas" --slurpfile l "$HERE/test-links.json" \
    '($a.areas[] | select(.files | index($f)) | .tests | arrays[] | "conveyor/tests/" + .), ($l[0][$f] // [])[]' \
    | LC_ALL=C sort -u > "$T/files"
  (cd "$R" && CONVEYOR_TEST_LIST=$T/list CONVEYOR_TEST_FILELIST=$T/files bash .conveyor/test-changed.sh) > "$T/out" 2>&1 \
    || { echo "not ok - the listing of a change to $1 alone failed: $(cat "$T/out")"; return 1; }
  git -C "$R" commit -qam "$1" || { echo "not ok - the change to $1 could not be committed"; return 1; }
}
rc=0
# schema.py, the record check's rules: its area and links give more files than n, so a card runs the first n of the
# listing and, past the cap, each file the links give the change (testlist.sh linkskept()). The listing names every
# given file (a selector that drops any one fails here), and the card runs batch.test.sh and testruns.test.sh. Bug: the
# test asked for all of them in the first n, which the area's four case files and four links never fit. What the card
# runs is the engine's own list (listcmd(), lib/cardlist.sh, with its cap and linkskept()) of the change staged, with
# this checkout's pack and the host file and state folder in $T: a copy of the links here passed when the Test step
# stopped putting back the links past the cap (self-heals list hf7e96f728ac0).
if listing conveyor/pylib/schema.py; then
  dropped=$(LC_ALL=C sort -u "$T/list" | LC_ALL=C comm -23 "$T/files" -)
  cp "$HERE/project.json" "$R/.conveyor/project.json"
  echo three >> "$R/conveyor/pylib/schema.py"; git -C "$R" add conveyor/pylib/schema.py
  ran=$(export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/cards XDG_CONFIG_HOME=$T/cfg XDG_DATA_HOME=$T/data; cd "$R" \
    && . "$HERE/../conveyor/conveyor.sh" state-dir > /dev/null \
    && eval "$(grep '^\. "\$HERE/lib/' "$HERE/../conveyor/commands/run.sh" | sed "s#\$HERE#$HERE/../conveyor#")" \
    && listcmd "$R" && printf '%s\n' "$TEST_FILES") 2>&1 || ran="listcmd() failed: $ran"
  git -C "$R" reset -q && git -C "$R" checkout -q -- . && rm -rf "$R/.conveyor/project.json" "$R/conveyor/state" "$R.testlist"
  if [ -z "$dropped" ] && grep -qxF conveyor/tests/batch.test.sh <<< "$ran" && grep -qxF conveyor/tests/testruns.test.sh <<< "$ran"; then
    echo "ok - a change to conveyor/pylib/schema.py alone lists all $(wc -l < "$T/files") of its test files, and a card runs batch.test.sh and testruns.test.sh"
  else echo "not ok - a change to conveyor/pylib/schema.py alone, given '$(paste -sd' ' "$T/files")', lists '$(paste -sd' ' "$T/list")', drops '$(paste -sd' ' <<< "$dropped")', and a card runs '$(paste -sd' ' <<< "$ran")' (listcmd()'s list: the first $n and the links past the cap; batch.test.sh and testruns.test.sh must both run)"; rc=1; fi
else rc=1; fi
# upnext.jq: deps.test.sh, its test (TESTS_OF), comes first, then its area's case files and its link (metrics.test.sh)
# by name, so a linked file does not push a case file of the area out of the first n. Bug: by name alone, deps.test.sh
# sorted eighth of the pick area and the cap left it out.
if listing conveyor/jq/upnext.jq; then
  want=$({ echo conveyor/tests/deps.test.sh; grep -vxF conveyor/tests/deps.test.sh "$T/files"; } | head -n "$n")
  if grep -qxF conveyor/tests/deps.test.sh "$T/files" && [ "$(head -n "$n" "$T/list")" = "$want" ]; then
    echo "ok - a change to conveyor/jq/upnext.jq alone lists deps.test.sh first, then its test files by name, the linked one not first"
  else echo "not ok - a change to conveyor/jq/upnext.jq alone, given '$(paste -sd' ' "$T/files")', lists first '$(head -n "$n" "$T/list" | paste -sd' ')', not '$(paste -sd' ' <<< "$want")' (deps.test.sh first, then by name)"; rc=1; fi
else rc=1; fi
# test-links.json: its test is test-map-areas.test.sh (TESTS_OF), which checks that the links still run the cases moved
# out of a linked file (ocambient.test.sh). Bug: the selector named that test only for the area map and its reader, so a
# card that dropped such a link from test-links.json alone did not run the check that catches it.
jq 'del(.["conveyor/lib/bugproof.sh"][] | select(. == "conveyor/tests/ocambient.test.sh"))' "$R/.conveyor/test-links.json" > "$T/links" \
  && cp "$T/links" "$R/.conveyor/test-links.json" && : > "$T/files" \
  && rm -f "$T/also" \
  && (cd "$R" && CONVEYOR_TEST_LIST=$T/list CONVEYOR_TEST_ALSO=$T/also CONVEYOR_TEST_FILELIST=$T/files bash .conveyor/test-changed.sh) > "$T/out" 2>&1 \
  || { echo "not ok - the listing of a change to .conveyor/test-links.json alone failed: $(cat "$T/out")"; rc=1; }
if grep -qxF .conveyor/test-map-areas.test.sh "$T/list"; then
  echo "ok - a change to .conveyor/test-links.json alone lists .conveyor/test-map-areas.test.sh"
else echo "not ok - a change to .conveyor/test-links.json alone (the ocambient.test.sh link of conveyor/lib/bugproof.sh dropped) lists '$(paste -sd' ' "$T/list")', not .conveyor/test-map-areas.test.sh"; rc=1; fi
# The loop's Test step takes from the listing only the files it gave it, and those the listing names in
# CONVEYOR_TEST_ALSO (testlist.sh nocaseask(), cardlist.sh alsoin()): no map or link gives the loop test-map-areas.test.sh.
# Bug: the listing named it in its list alone, so a card that dropped the link still did not run it.
if grep -qxF .conveyor/test-map-areas.test.sh "$T/also" 2>/dev/null; then
  echo "ok - a change to .conveyor/test-links.json alone hands the loop .conveyor/test-map-areas.test.sh (CONVEYOR_TEST_ALSO)"
else echo "not ok - a change to .conveyor/test-links.json alone (the ocambient.test.sh link of conveyor/lib/bugproof.sh dropped) names '$(paste -sd' ' "$T/also" 2>/dev/null)' in CONVEYOR_TEST_ALSO, not .conveyor/test-map-areas.test.sh"; rc=1; fi
exit "$rc"

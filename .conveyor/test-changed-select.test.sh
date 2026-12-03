#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Each shell test file outside conveyor/tests/ that defines cases (the case scan, CASESCAN of conveyor/lib/testfiles.sh)
# runs only the cases CONVEYOR_SHELL_TEST_CASE names: test-changed.sh's one-file mode gives a file the cases a card
# changed in it so (issue 414). Bug it catches (issue 424): the foreman and research tests ran their own loop over all
# their cases, so a change to one case of foreman-standing.test.sh ran all seven while the step named one.
# And test-changed.sh and the engine's testsel() select the same test files for one corpus of changes (below).
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd -P)
# shellcheck source=.conveyor/tests/loadlimit-helper.sh
. "$ROOT/.conveyor/tests/loadlimit-helper.sh" # loadlimit: a time limit scaled by the run's load factor
cd "$ROOT" || exit 1
. conveyor/lib/testfiles.sh
fails=0
no() { echo "not ok - $1"; fails=1; }

scan=$(git ls-files -z -- '*.test.sh' ':!conveyor/tests/*.test.sh' ':!conveyor/conveyor.test.sh' \
  | xargs -0 awk -v q="'" "$CASESCAN")
files=$(cut -f1 <<<"$scan" | LC_ALL=C sort -u)
[ -n "$files" ] || no "the case scan found no shell test file with cases outside conveyor/tests/"
for f in $files; do
  # The line test-changed.sh looks for before it gives the file its changed cases (else the file runs whole).
  grep -q '^SEL=\${CONVEYOR_SHELL_TEST_CASE' "$f" || no "$f: no SEL=\${CONVEYOR_SHELL_TEST_CASE...} line, so test-changed.sh runs it whole"
  # A blank selection names no case: the file runs none and passes. A file that runs all its cases shows their calls.
  out=$(CONVEYOR_SHELL_TEST_CASE=' ' timeout "$(loadlimit 60)" bash -x "$f" 2>&1); rc=$?
  [ "$rc" = 0 ] && ! grep -qE '^\++ "?t_[a-z0-9]+' <<<"$out" \
    || no "$f: a selection of no case ran a case, or failed (exit $rc): $(grep -E '^\++ "?t_[a-z0-9]+' <<<"$out" | head -3)"
  # A case it does not have is refused, not taken as none or as all; each case the scan finds in it is taken, as the
  # check stops at the first unknown name. Bug it catches: status.test.sh set its case list twice, and the second
  # dropped slowlive and slowdown, so a change to either was refused.
  want=$(awk -F'\t' -v f="$f" '$1 == f { printf "%s,", $2 }' <<<"$scan")
  out=$(CONVEYOR_SHELL_TEST_CASE="${want}nosuch" timeout "$(loadlimit 60)" bash "$f" 2>&1); rc=$?
  [ "$rc" = 2 ] && grep -qF 'unknown case nosuch' <<<"$out" || no "$f: an unknown case was not refused (exit $rc): $(tail -3 <<<"$out")"
done
[ "$fails" = 0 ] && echo "ok - each shell test file with cases runs only the ones CONVEYOR_SHELL_TEST_CASE names"

# The two selectors of a change's tests agree on one corpus: test-changed.sh's listing (CONVEYOR_TEST_LIST, which runs no
# test) and the engine's testsel() narrow (conveyor/lib/testrun.sh, the card's list), on a scratch repo with this
# checkout's pack. Bug it catches: they map changed files to tests in two ways and nothing checked that they agree, so
# a change to the stem rule of one ran too few tests (a missed failure) or too many (a slow run). Each line of CORPUS is
# one change (its paths, `-<path>` removes one); a difference fails, naming the change. KNOWN holds the differences the
# owner keeps, each with both sides' exact lists, so a change to either side's rule there fails too.
fixed=$fails; fails=0
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
R=$T/r; mkdir -p "$R/.conveyor" "$R/conveyor/tests" "$R/conveyor/lib"
cp .conveyor/test-changed.sh .conveyor/funcs.awk .conveyor/test-share.sh .conveyor/lint-shell.sh .conveyor/project.json "$R/.conveyor/"
: > "$R/.conveyor/test-lint.sh"; : > "$R/.conveyor/no-browser-tests.sh"; : > "$R/.conveyor/no-records-split.sh"
cp conveyor/lib/code.awk "$R/conveyor/lib/"
printf '%s\n' '{"outside": "conveyor/lib/code.awk"}' '{"area": "a", "file": "conveyor/lib/x.sh"}' '{"area": "a", "test": "a.test.sh"}' \
  > "$R/.conveyor/engine-areas.json"
echo '{"lib/linked.sh": ["lib/far.test.sh"]}' > "$R/.conveyor/test-links.json"
for f in conveyor/conveyor.test.sh conveyor/lib/x.sh lib/one.sh lib/one.test.sh lib/one-two.sh lib/one-two.test.sh lib/one_two.sh \
  lib/helpers.sh lib/helpers.test.sh lib/q.jq lib/q.test.sh lib/linked.sh lib/far.test.sh .claude/hooks/guard.sh \
  .claude/hooks/__tests__/guard.test.sh .claude/hooks/lib/util.sh .claude/dashboard/panels/p.js docs/page.md; do
  mkdir -p "$R/${f%/*}" && echo ':' > "$R/$f"
done
printf 't_aone() {\n  :\n}\n' > "$R/conveyor/tests/a.test.sh"
mkdir -p "$R/.claude/scripts/__tests__"
echo '. "$(dirname "$0")/../lib/util.sh"' > "$R/.claude/hooks/__tests__/util.test.sh"
printf '%s\n' "import { panels } from '../../dashboard/app.js';" 'panels.p;' > "$R/.claude/scripts/__tests__/p.test.mjs"
git -C "$R" init -q && git -C "$R" add -A \
  && git -C "$R" -c user.name=t -c user.email=t@example.com commit -qm init || no "the scratch repo could not be made"
# The loop's test step sets these: left set, the listing would name the card's own files as well.
UNSET=(-u CONVEYOR_TEST_LOG -u CONVEYOR_TEST_FILELIST -u CONVEYOR_TEST_RERUN -u CONVEYOR_SHELL_TEST_CASE -u CONVEYOR_TEST_FILE)
CORPUS=(
  'lib/one-two.sh'                # a stem with a dash, beside lib/one.sh
  'lib/one.sh'                      # its shorter sibling (KNOWN)
  'lib/one_two.sh'                  # `_` in a stem (KNOWN)
  'lib/helpers.sh'                  # a shared helper with a test named after it (KNOWN)
  'lib/q.jq'                        # a .jq file
  '.claude/hooks/guard.sh'          # a hook and its __tests__ test
  '.claude/hooks/lib/util.sh'       # a hook library, the hook test that sources it (test-changed-hooklib)
  '.claude/dashboard/panels/p.js'   # a Board panel, the Board test that draws it (test-changed-board)
  'conveyor/lib/x.sh'               # an engine file, its area's case file (test-changed-areas)
  'conveyor/tests/a.test.sh'        # an engine case file
  'lib/linked.sh'                   # a file .conveyor/test-links.json links (test-changed-foreman)
  'lib/one.test.sh'                 # a test file
  'docs/page.md'                    # a doc-only change: no test
  'lib/one-two.sh lib/q.jq'         # two sources in one change
  '-lib/q.jq'                       # a removed source whose test is still there (KNOWN)
)
# <change>: <test-changed.sh's list> | <testsel()'s list>, each sorted.
declare -A KNOWN=(
  # test-changed.sh: the longest source name owns a <stem>-<rest> test (issue 463, owned()); testsel()'s named() takes
  # every test whose name holds the stem as a word.
  ['lib/one.sh']='lib/one.test.sh | lib/one-two.test.sh lib/one.test.sh'
  # test-changed.sh reads `_` in a stem as `-`; testsel() does not.
  ['lib/one_two.sh']='lib/one-two.test.sh | '
  # testsel() reads a source named as a helper as shared (SHAREDJQ): no test of its own.
  ['lib/helpers.sh']='lib/helpers.test.sh | '
  # test-changed.sh: a removed file outside the engine and the hook libraries selects no test by name; testsel() still
  # takes the test named after it.
  ['-lib/q.jq']=' | lib/q.test.sh'
)
for c in "${CORPUS[@]}"; do
  for f in $c; do
    case $f in -*) git -C "$R" rm -q -- "${f#-}" ;; *.js) echo 'export const two = 2;' >> "$R/$f" ;; *) echo ': two' >> "$R/$f" ;; esac
  done
  git -C "$R" add -A
  rm -f "$T/list"
  (cd "$R" && CONVEYOR_TEST_LIST=$T/list timeout "$(loadlimit 60)" env -u BASH_ENV "${UNSET[@]}" \
    CONVEYOR_TESTSEL_CODE="$ROOT/conveyor" XDG_CONFIG_HOME="$T/config" XDG_DATA_HOME="$T/data" bash .conveyor/test-changed.sh) > "$T/out" 2>&1 \
    || no "[$c]: the test-changed.sh listing failed: $(tail -3 "$T/out")"
  a=$(LC_ALL=C sort "$T/list" 2>/dev/null | paste -sd' ')
  # The engine's selector as a card's list calls it, in a subshell: its state folder and pack are the scratch repo's.
  e=$( (export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/cards XDG_CONFIG_HOME=$T/config XDG_DATA_HOME=$T/data
        unset CONVEYOR_TEST_LOG CONVEYOR_TEST_FILELIST CONVEYOR_TEST_RERUN CONVEYOR_SHELL_TEST_CASE CONVEYOR_TEST_FILE
        cd "$R" && . "$ROOT/conveyor/conveyor.sh" state-dir > /dev/null \
        && eval "$(grep '^\. "\$HERE/lib/' "$ROOT/conveyor/commands/run.sh" | sed "s#\$HERE#$ROOT/conveyor#")" \
        && names && testsel "$R" narrow) 2>&1)
  [[ $(head -1 <<<"$e") == '{'* ]] || no "[$c]: testsel() failed: $(head -3 <<<"$e")"
  b=$(tail -n +2 <<<"$e" | LC_ALL=C sort | paste -sd' ')
  if [ -n "${KNOWN[$c]+set}" ]; then
    [ "$a | $b" = "${KNOWN[$c]}" ] || no "[$c]: a known difference changed: want '${KNOWN[$c]}', got '$a | $b'"
  else
    [ "$a" = "$b" ] || no "[$c]: the selectors differ: test-changed.sh '$a', testsel() '$b'"
  fi
  git -C "$R" reset -q --hard
done
[ "$fails" = 0 ] && echo "ok - test-changed.sh and testsel() select the same test files for each change of the corpus"
fails=$((fixed | fails))
exit "$fails"

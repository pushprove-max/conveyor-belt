# SPDX-License-Identifier: Apache-2.0
# A card whose tests prove nothing (issue 2907). A test file the card adds or changes that runs no case, or only
# skipped ones, fails the run with its own reason and goes to a test-fix round (nocasewhy(), zeromark()), not to a run
# again. A change of code with no test file linked to it goes back to a fix session once to link a test, or add one
# that the card rules ask for (zerobounce()); a card that then lands with no test still says so on its landed line (zeroextra()). A selected file
# in which the runner found no test is a selection error, not a red test on main (notests()). Sourced by lib/testrun.sh.

# What the fix session is told, after the brief, when the change's code has no linked test (zerobounce()).
ZEROFIX='# No test file is linked to your change
Your change changes code, but no test file is linked to the files it touches, so the Test step ran no test. When a
present test file covers the change, link it to the files the change touches. Else, when the rule `Tests a change needs`
of the card rules asks for a check, add that check. A test the change has already must match `tests.patterns` in
.conveyor/project.json. Else change nothing, and say which run showed that the change works. Do not change the code to
suit a test. The card comes back here once only: with still no linked test, it lands, and its landed line says that it landed with no test.'
# The reason on the test line of that step, and on the fix session's line.
ZEROTEST='no test file is linked to the code the change touches, so the card goes back to a fix session once to link a test, or add one that the card rules ask for'

FILTERWHY='def filterwhy: "its filter (\(.[1:] | map(casename) | join(", "))) ran no case";'
# Why a card's run that passed gave no result (tests(), lib/testrun.sh), from nocases(): each test file the card adds
# or changes that ran no case, or only skipped ones, named in <worktree>.zerocase, one a line (voidrun() takes such
# a run as a result, and cardfailed() gives it to a test-fix round, with this reason on its test line: zeromark());
# else the first file whose filter ran no case. A .zerocase that cannot be written leaves the run one with no result.
# Fails when there is none.
nocasewhy() { # <worktree>
  local z o
  z=$(nocases "$1") || return 1
  o=$(grep -v $'\t' <<<"$z")
  if [ -n "$o" ]; then
    printf '%s\n' "$o" > "$1.zerocase" || echo "conveyor: $1.zerocase could not be written: the run is one with no result" >&2
    printf 'zero cases: %s ran no case, or skipped each one, though the run passed; a test file the change adds or changes must run at least one case\n' \
      "$(awk '{ s = s (NR > 1 ? ", " : "") $0 } END { print s }' <<<"$o")"
  else
    jq -Rr "$CASENAME$FILTERWHY"'split("\t") | "\(.[0]): \(filterwhy), and the run passed"' <<<"${z%%$'\n'*}"
  fi
}
# A failed test line's fields (on jq's input) with nocasewhy()'s reason when its run failed for a changed test file
# that ran no case (<worktree>.zerocase and the reason in <worktree>.noresult), else as they are.
zeromark() { # <worktree>
  if [ -s "$1.zerocase" ] && [ -s "$1.noresult" ]; then jq -c --rawfile w "$1.noresult" '. + {reason: ($w | rtrimstr("\n"))}'; else cat; fi
}
# Whether the staged change of <worktree> changes code: a file that is not a document (.md, .txt, .rst, as
# testpaths() of lib/issues.sh reads a document) and whose change is not of its comments or blank lines alone
# (codesame(), lib/testlines.sh). Returns 1 for documents or comments alone, 2 if the diff or tree cannot be read.
zerocode() { # <worktree>
  local fs=() t paths
  paths=$(git -C "$1" -c core.quotePath=false diff --cached --name-only --no-renames HEAD -- . ':(exclude,icase)*.md' ':(exclude,icase)*.txt' ':(exclude,icase)*.rst' 2>/dev/null) || return 2
  [ -n "$paths" ] || return 1
  mapfile -t fs <<<"$paths"
  t=$(git -C "$1" write-tree 2>/dev/null) || return 2
  [ "$(printf '%s\n' "${fs[@]}" | codesame "$1" HEAD "$t" | grep -c .)" -lt ${#fs[@]} ]
}
# cardtest() (lib/cardland.sh), after the card's own run passed: a run that ran nothing as no test file is linked to the
# change (tests(): TEST_NONE) goes back to one fix session (ZEROFIX) when the change changes code (zerocode()), never
# for documentation or comments alone, and never from pretest(). Once a card: <worktree>.zerotests says bounced once it
# went back, and none while its last such run after that linked no test, which its landed line says (zeroextra()); a
# run that links a test sets it to bounced again. A file that cannot be written sends the card back to no session, so
# a card cannot go back for ever. Returns 1 when the step ends here (go next, or the card blocked), else 0. Reads and
# sets card()'s locals (c, n, wt, issue, sprompt, br, sec, go).
# shellcheck disable=SC2154,SC2034 # card()'s locals (bash's dynamic scope), as lib/cardland.sh reads and sets them
zerobounce() { # [first test failure]
  local t reason=$ZEROTEST instructions=$ZEROFIX
  if [ -n "${1:-}" ]; then
    reason=$1 instructions=$1
  else
    zeroowed "$wt" && echo bounced > "$wt.zerotests" || return 0
  fi
  sec=$((SECONDS - sec)); stepwait end
  record "$c" "$n" test fail "$(jq -cn --slurpfile x <(testrec "$wt" "${rc:-0}" "$sec") --arg r "$reason" '$x[0] + {reason: $r}')"
  if [ -n "${1:-}" ]; then
    [ "${tfix:-0}" -lt "$TESTFIXES" ] || { block "$c" "$n" "$wt" "$reason"; return 1; }
    tfix=$((${tfix:-0} + 1))
  fi
  rm -f "$wt.ready"; locked giveway "$c" "$wt" fixing; began "$c" "$n" fix
  redbrief "$c" "$n" "$br"; t=$(WARMRESUME=1 session "$wt" "$sprompt"$'\n\n'"$instructions" fix builder "$instructions" "$sprompt") || { block "$c" "$n" "$wt" "fix: $t"; return 1; }
  checkedgate "$c" "$n" "$wt" "$issue" "$sprompt" fix "$(jq -c --arg r "$reason" '. + {reason: $r}' <<<"$t")" || return 1
  go=next; return 1
}

# Count test files too. A first test must run even when the card adds no product code.
firstcode() { # <worktree>
  local paths
  paths=$(git -C "$1" -c core.quotePath=false diff --cached --name-only --no-renames --diff-filter=AMT HEAD -- . \
    ':(exclude).conveyor/' ':(exclude,glob)**/.gitignore' ':(exclude,icase,glob)**/LICEN[CS]E' ':(exclude,icase,glob)**/COPYING') || return 2
  grep -Ev "^$|$TESTDOCRX" <<<"$paths" >/dev/null
}

# The product files whose staged change against <base> (default HEAD, in index <index> when given) adds, changes or
# removes a test inside them (inline.sh inlinekinds(), inlinesplit(): the pack's tests.inline), one a line, of the
# kinds that <test.fileCommand>, or with none a runner of lib/filerun.sh, runs so. A Python file is one only where
# doctestrun() says so, and an Elixir file never is: mix runs its doctests from a test file. On the first tests
# (FIRSTTESTS set), a src/ file of Rust is listed even when filerun.sh refuses it, so the run stops and says why, but
# not when it holds no test case (exit 3); on later cards, a file with no runner is skipped. Fails on a scan error.
inlinetests() { # <worktree> <test.fileCommand> [<base>] [<index>]
  local f k rc
  while IFS= read -r -d '' f && IFS= read -r -d '' k; do
    inlinesplit "$1" "$f" "$k" "${3:-}" "${4:-}" check > /dev/null; rc=$?
    case $rc in
      0|3) ;; # 3: a shared line changed its test-block text
      1) continue ;;
      *) return "$rc" ;;
    esac
    case $f in
      *.py) doctestrun "$1" "$f" "$2" || continue ;;
      *.ex|*.exs) continue ;;
      *) (cd "$1" && bash "$HERE/lib/filerun.sh" --which "$f") > /dev/null 2>&1; rc=$?
        [ $rc != 3 ] || continue
        [ $rc = 0 ] || [ -n "$2" ] || { [ -n "${FIRSTTESTS:-}" ] && [[ /$f == */src/*.rs ]]; } || continue ;;
    esac
    printf '%s\n' "$f"
  done < <(inlinekinds "$1" "${3:-}" "${4:-}")
  wait $!
}
# Whether the run of the product file <file> runs its doctests. pytest, which is also Conveyor's own runner, does so only
# with --doctest-modules, in <test.fileCommand> or in the settings file it reads: the nearest one with a pytest part. Without
# it, pytest fails as it finds no test. Any other <test.fileCommand> is the project's way to run a file.
doctestrun() { # <worktree> <file> <test.fileCommand>
  local d=$2 c
  if [ -n "$3" ]; then
    [[ $3 == *pytest* || $3 == *py.test* ]] || return 0
    [[ $3 != *--doctest-modules* ]] || return 0
  fi
  while :; do
    case $d in */*) d=${d%/*} ;; *) d=. ;; esac
    for c in 'pytest.ini:[pytest]' '.pytest.ini:[pytest]' 'pyproject.toml:[tool.pytest' 'tox.ini:[pytest]' 'setup.cfg:[tool:pytest]'; do
      grep -qsF -- "${c#*:}" "$1/$d/${c%%:*}" || continue
      grep -qE '^[^#;]*--doctest-modules' "$1/$d/${c%%:*}"; return
    done
    [ "$d" != . ] || return 1
  done
}
# A project's first tests: the files owntests() gives, reusing INLINETESTS from inlinetests(), and FIRSTTESTS=1 (which
# nocounts() reads; unset for each later card).
# The caller restores main's names before landing or fixing.
firsttests() { # <worktree>
  local PACK=$1/.conveyor/project.json tc fc INLINETESTS='' FIRSTTESTS=1 firstfiles=() norunner=''
  norun "$1" ""
  if ! packget test.command tc test.fileCommand fc 2>"$1.test" || ! names 2>>"$1.test"; then
    echo "Could not read the test settings in $PACK." >> "$1.test"
  elif [ -z "$tc" ]; then
    echo "The first change with code or tests must set test.command in .conveyor/project.json." > "$1.test"
  elif ! INLINETESTS=$(inlinetests "$1" "$fc" 2>"$1.test"); then
    echo "Could not read the changed product files for tests inside them (tests.inline in $PACK)." >> "$1.test"
  elif mapfile -t firstfiles < <(owntests "$1"); [ ${#firstfiles[@]} = 0 ]; then
    echo "No changed test file matches tests.patterns. Add a test and check tests.patterns in .conveyor/project.json." > "$1.test"
  elif [ -z "$fc" ] && ! norunner=$(ownrunner "$1" "${firstfiles[@]}"); then
    echo "Set test.fileCommand in .conveyor/project.json to run the first test. Reason: $norunner" > "$1.test"
  else
    tests "$1" || return $?
    [ -n "$TEST_NONE" ] || return 0
  fi
  return 1
}
# The cases each test file of a run ran, as a reporting runner that writes no case records counts them in the run's
# output (<worktree>.test, a file's part from its `== <file>` line to its `-- ` end line): node:test's `# pass <n>` and
# `# fail <n>` (TAP) or `ℹ pass <n>` and `ℹ fail <n>` (spec), the last of each; a skipped or todo case is in neither.
# Node's own line for a file that registers no case (`ok <n> - <file>`, `✔ <file> (<time>)`, the file as node was
# given it: the check of lib/filerun.sh reads it so too) is no case, and comes off its pass count. Python unittest's
# `Ran <n> test(s) in` line, less the `skipped=<k>` of its `OK` or `FAILED` line. Bugs: node's line counted as one
# case run, and a Python file whose every case was skipped counted nothing, so neither was named.
# cargo's `test result: ok. <n> passed; <n> failed;` lines too, their ignored cases in neither count; pytest's last
# line (`== 1 passed, 2 skipped in 0.1s ==`), less its skipped cases; and in a project's first tests alone
# (firsttests(): FIRSTTESTS set), go's `ok <package> <time> [no tests to run]` and `? <package> [no test files]`, which
# are no case run. Go says nothing of a skipped test, so a Go file with skipped tests alone is not named.
# Prints `<file><TAB><cases run>` for each file with such a line; any other line counts nothing (nocases()).
nocounts() { # <worktree>
  awk -v first="${FIRSTTESTS+1}" '/^== / { f = substr($0, 4); next } /^-- / { f = ""; next } f == "" { next }
    NF == 3 && ($1 == "#" || $1 == "ℹ") && ($2 == "pass" || $2 == "fail") && $3 ~ /^[0-9]+$/ { n[f, $2] = $3; k[f] = 1; next }
    /^Ran [0-9]+ tests? in / { r[f] = $2; k[f] = 1; next }
    /^test result: / && $5 == "passed;" && $7 == "failed;" { r[f] += $4 + $6; k[f] = 1; next }
    first && (/^ok[ \t].*\[no tests to run\]$/ || /^\?[ \t].*\[no test files\]$/) { r[f] += 0; k[f] = 1; next }
    /^(=+ )?[0-9]+ (passed|failed|errors?|skipped|deselected|xfailed|xpassed|warnings?)(, .*)? in [0-9.]+s/ {
      t = $0; k[f] = 1; while (match(t, /[0-9]+ (passed|failed|error|xfailed|xpassed)/)) { r[f] += substr(t, RSTART) + 0; t = substr(t, RSTART + RLENGTH) }; next }
    /^(OK|FAILED)( \(.*\))?$/ { s[f] = match($0, /skipped=[0-9]+/) ? substr($0, RSTART + 8, RLENGTH - 8) : 0; next }
    /^ok [0-9]+ - / || /^✔ / { t = $0; sub(/^ok [0-9]+ - /, "", t); sub(/^✔ /, "", t); sub(/ \([0-9.]+m?s\)$/, "", t)
      if (t == f || substr(t, length(t) - length(f)) == "/" f || substr(f, length(f) - length(t)) == "/" t) z[f]++ }
    END { for (f in k) { c = n[f, "pass"] + n[f, "fail"] - z[f] + r[f] - s[f]; print f "\t" (c < 0 ? 0 : c) } }' "$1.test" 2>/dev/null
}
# Whether the card of <worktree>, whose run just passed, still owes its one trip back for a test (zerobounce()): its run
# linked no test (TEST_NONE), it has not gone back yet and its change changes code (zerocode()). Else it notes the
# run in <worktree>.zerotests, as zerobounce() says, and fails. settle() (lib/claim.sh) asks it too: a card that owes
# the trip is not marked tested while it waits, so no batch lands it before its own Test step sends it back.
zeroowed() { # <worktree>
  local s
  s=$(cat "$1.zerotests" 2>/dev/null)
  if [ -z "${TEST_NONE:-}" ]; then [ -z "$s" ] || echo bounced > "$1.zerotests" || :; return 1; fi
  if [ -n "$s" ]; then echo none > "$1.zerotests" || echo "conveyor: $1.zerotests could not be written: its landed line will not say zeroTests" >&2; return 1; fi
  zerocode "$1"
}
# A landed line's extra (json) with zeroTests: true when the card of <worktree> lands with no linked test after it went
# back once for one (zerobounce(): none), else as given.
zeroextra() { # <worktree> <extra json>
  [ "$(cat "$1.zerotests" 2>/dev/null)" = none ] && jq -c '. + {zeroTests: true}' <<<"${2:-"{}"}" 2>/dev/null || printf '%s\n' "$2"
}
# The lines with which a runner says it found no test in the path it was given, each a whole line: jest's "No tests
# found, exiting with code 1", vitest's "No test files found, exiting with code 1" and pytest's "==== no tests ran in
# 0.01s ====".
NOTESTSRX='^(No tests found, exiting with code [0-9]+|No test files found, exiting with code [0-9]+|=+ no tests ran in [0-9.]+s =+)$'
# The files of <testfails() json> that failed naming no case, the end of their own output (failout(), lib/failat.sh)
# holding a NOTESTSRX line, as a json list (issue 3095: a helper module in a test folder, run as a test). Such a file
# is a selection error of card <card>'s run, never a red test on main (verdicts(), lib/mainred.sh); each is named on
# stderr. Prints [] when there is none or the json cannot be read.
notests() { # <card> <testfails() json, or null>
  local f
  f=$(jq -c --arg rx "$NOTESTSRX" '[.files[]? | select(.cases == [] and ((.output // "") | split("\n") | any(test($rx)))) | .file] | unique' <<<"${2:-null}" 2>/dev/null) || f='[]'
  jq -r '.[]' <<<"$f" | while IFS= read -r x; do echo "conveyor: card $1: the runner found no tests in $x: its failure is a selection error of the card's run, not main's" >&2; done
  printf '%s\n' "$f"
}

#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: which paths are a project's test files (testpaths(), the pack's tests.patterns), and how setup and
# doctor find the project's convention (#137); which product files a change's inline tests are in (the pack's
# tests.inline, #140).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# The engine's own functions, sourced as `run` sources them, and setup's and doctor's (lib/setup.sh), in main's
# checkout: what a card's checks and setup call, with no card run.
tpeng() { ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards; cd "$R" && . "$SRC/conveyor.sh" state-dir > /dev/null \
  && eval "$(grep '^\. "\$HERE/lib/' "$SRC/commands/run.sh")" && . "$SRC/lib/setup.sh" && names && eval "$1" ); }
# Main's commit of the files given, each holding `x`.
tpfiles() { # <file>...: named for this file alone, as the runner sources every case file into one shell
  local f; for f; do { [[ $f != */* ]] || mkdir -p "$R/${f%/*}"; } && echo x > "$R/$f"; done
  git -C "$R" add -- "$@" && git -C "$R" commit -qm files || fail "main's files"
}

# Bug it catches: the engine knew only __tests__, .test. and .spec., so a project with any other convention had every
# test file taken for product code, and its bug cards found no test file. With no setting, the default finds the
# common conventions of the main languages, and no source file. Bug (O195): no default matched a Swift test file
# (pkg/Tests/CoreTests/MathTests.swift: Tests/ is not tests/), so filerun.sh's Swift runner was never given one.
t_testpathsdefault() {
  setup '[]'
  local tests='test_x.py pkg/x_test.go spec/x_spec.rb src/FooTest.java a/__tests__/b.js x.test.ts y.spec.js py/a_test.py tests/x.sh test/y.sh src/test-a.mjs t/a.sh lib/a.t A/BarTests.cs pkg/Tests/CoreTests/MathTests.swift' out
  # #367: a page in a test folder (tests/speed/page.md) is no test file, so the bug-card check does not run it as one.
  out=$(tpeng "printf '%s\n' $tests src/x.py latest.go contest.py src/spec.rb Test.javax src/t.sh retest/a.sh pkg/Sources/Core/Math.swift tests/speed/page.md | testpaths
    printf '%s\n' tests/x.sh tests/speed/Page.MD | testpaths -v
    printf '%s\0' tests/x.sh tests/speed/page.md | testpaths -z | tr '\0' '\n'
    printf '%s\0' tests/x.sh tests/speed/page.txt | testpaths -vz | tr '\0' '\n'") || fail "testpaths failed: $out"
  # The -z forms are the bug-card check's (testrun.sh), NUL-delimited: a document is left out of one, kept by the other.
  [ "$(tr '\n' ' ' <<<"$out")" = "$tests tests/speed/Page.MD tests/x.sh tests/speed/page.txt " ] || fail "the default patterns did not find exactly the test files: $out"
}

# Bug it catches: a pack could not name its project's test files, and productpaths() (a change's product code) and a
# card's test files read a pattern fixed in the engine. The pack's tests.patterns replace the default: src/test-a.mjs
# is a test file and no product code, a.test.js is neither a test file now nor product code (not under productPaths).
t_testpathsset() {
  setup '[]'; tune '.tests.patterns = ["src/test-*.mjs"]'
  local out
  out=$(tpeng 'printf "%s\n" src/test-a.mjs a.test.js src/a.mjs | testpaths; printf "%s\n" src/test-a.mjs | productpaths && echo product-test
    printf "%s\n" src/a.mjs | productpaths && echo product-src; echo "$TESTGLOBS"') || fail "the engine failed: $out"
  [ "$out" = $'src/test-a.mjs\nproduct-src\nsrc/test-*.mjs' ] || fail "the pack's tests.patterns were not what decides test files and product code: $out"
}

# Bug it catches (#137): each of productpaths(), a card's test files at landing (claim.sh) and the bug-card check had a
# pattern of its own, so a fix to one left the others wrong. The issue asks that they read one helper. Which helper a
# line calls is no behaviour a run shows, so this reads the engine's source: TESTRX is read only in testpaths(), and
# no engine file outside it tests a path for .test. or .spec. to decide a change's test files. The one line
# of testrun.sh's SHAREDJQ (#384) that names (test|spec) is left out: of the files testpaths() already found, it keeps
# one named as a test (setup.test.sh) from being taken for a shared helper by its name, and decides no test file.
t_testpathsone() {
  local l b
  b=$(sed -n '/^testpaths() {/,/^}/p' "$SRC/lib/issues.sh" | grep 'TESTRX')
  grep -qF 'grep -E "$@" -e "$TESTRX"' <<<"$b" || fail "testpaths() no longer matches paths with TESTRX: $b"
  l=$(grep -n 'TESTRX' "$SRC/conveyor.sh" "$SRC"/lib/*.sh "$SRC"/commands/*.sh | grep -v '^[^:]*:[0-9]*:[[:space:]]*#' | grep -v 'TESTRX=\${x\[2\]}' | grep -vF -- "$b")
  [ -z "$l" ] || fail "TESTRX is read outside testpaths(): $l"
  grep -q 'testpaths -v | grep -Ec "\$PRODUCT"' "$SRC/lib/issues.sh" && grep -q 'diff --cached --name-only --no-renames 2>/dev/null | testpaths |' "$SRC/lib/claim.sh" \
    || fail "productpaths() or claim.sh does not read testpaths()"
  ! grep -n '(test|spec)' "$SRC/lib/issues.sh" "$SRC/lib/claim.sh" "$SRC/lib/testrun.sh" "$SRC"/lib/{bugproof,donewhen,mainred,speedproof,testlist}.sh | grep -v '^[^:]*:[0-9]*:[[:space:]]*#' \
    | grep -vF 'or (base | test("[._](test|spec)\\.[^.]+$"; "i") | not)' \
    || fail "an engine file that finds a change's test files still has a pattern of its own"
}

# Bug it catches: the Foreman's test files sourced a helper beside them (conveyor/foreman/casesreport.sh) that the
# test patterns took for product code, so the bug-card check put those test files alone on main's code without it and
# each failed there on the missing file, not on the bug. Each file they source is a test file of this repository's
# pack (it sets no tests.patterns, so the default's) or a file a product file sources too, which main's code has.
t_testpathshelper() {
  setup '[]'
  local root h d p out bad=''
  root=$(cd "$SRC/.." && pwd -P)
  jq -e '.tests.patterns == null' "$root/.conveyor/project.json" > /dev/null || fail "this repository's pack sets tests.patterns: the case reads the default's"
  for h in $(sed -n 's/^[[:space:]]*\. "\$SRC\/\([^"]*\)".*/\1/p' "$SRC"/foreman/*.test.sh | sort -u); do
    d=$(cd "$SRC/foreman/$(dirname "$h")" && pwd -P) || fail "the folder of $h, which a Foreman test file sources, is missing"
    p=${d#"$root"/}/${h##*/}
    [ -f "$root/$p" ] || fail "$p, which a Foreman test file sources, is missing"
    out=$(tpeng "printf '%s\n' '$p' | testpaths") || fail "testpaths failed on $p: $out"
    [ -n "$out" ] || git -C "$root" grep -qF "${h##*/}" -- conveyor ':!*.test.*' ':!conveyor/tests/' || bad+=" $p"
  done
  [ -z "$bad" ] || fail "a Foreman test file sources a helper the bug-card check leaves off main's code (no test file, and no product file sources it):$bad"
}

# Bug it catches: setup wrote no pattern for a project whose tests the default misses. Its guess, from the names of
# the tracked files, is each convention's glob: test-*.mjs from src/test-a.mjs and src/test-b.mjs (here against the old
# fixed patterns, which miss them), never a document's (docs/test-plan.md) or a file with no test word in its name
# (checks/one.js). With the default, which covers test-*.mjs, it offers nothing.
# The fixture's own stub test file (a.test.sh, filemode() in tests/lib.sh) is covered by *.test.* in each list.
t_testguess() {
  setup '[]'; tpfiles src/test-a.mjs src/test-b.mjs src/a.mjs docs/test-plan.md checks/one.js
  local out
  out=$(tpeng 'testguess "[\"__tests__/\", \"*.test.*\", \"*.spec.*\"]"; echo --; testoffer "npm test"') || fail "the guess failed: $out"
  [ "$out" = $'test-*.mjs\n--' ] || fail "setup's guess is not each convention's glob: $out"
}

# Bug it catches: doctor said nothing of patterns that find no test file, or miss the files the test command runs, so
# every bug card of the project was blocked with no word of why. Each is a missing: line naming the fix; patterns
# that match say how many tracked files.
t_testcheck() {
  setup '[]'; tpfiles checks/one.js a.test.sh
  local out
  out=$(tuned '.tests.patterns = ["nothing/"]' tpeng testcheck) && fail "doctor passed patterns that match no file: $out"
  [[ $out == "missing: test files the pack's tests.patterns match (they match no tracked file: nothing/); fix: set tests.patterns in .conveyor/project.json"* ]] || fail "the no-match line: $out"
  out=$(tuned '.test.command = "node --test checks/*.js"' tpeng testcheck) && fail "doctor passed patterns that miss the command's files: $out"
  [[ $out == "missing: tests.patterns that match the 1 file the test command runs, such as checks/one.js; fix: "* ]] || fail "the command's files line: $out"
  out=$(tuned '.test.command = "node --test checks/*.js" | .tests.patterns = ["checks/", "*.test.*"]' tpeng testcheck) && [ "$out" = 'ok: the pack'"'"'s tests.patterns match 2 tracked files' ] \
    || fail "patterns that match the project's tests were not ok: $out"
  # #1050. Bug it catches: doctor read only the test command's words, so patterns that miss the files Jest's testMatch
  # runs (npm test names no file) passed.
  echo '{"scripts": {"test": "jest"}, "jest": {"testMatch": ["**/checks/*.js"]}}' > "$R/package.json"
  out=$(tuned '.test.command = "npm test" | .tests.patterns = ["*.test.*"]' tpeng testcheck) && fail "doctor passed patterns that miss the files Jest's testMatch runs: $out"
  [[ $out == "missing: tests.patterns that match the 1 file the test command runs, such as checks/one.js; fix: "* ]] || fail "the runner config's files line: $out"
}

# #1050. Bug it catches: setup proposed tests.patterns only from the names of tracked files and the test command's own
# words, never from what the runner's config says it runs. Each source gives its globs, as tests.patterns writes them:
# the package.json script's word anchored at the root, Jest's testMatch with {a,b} made two globs and <rootDir>/ taken
# off (its default's extglob form, which tests.patterns cannot say, left out), Vitest's include but not its coverage
# block's (product files), pytest's python_files under each testpaths folder of pytest.ini and pyproject.toml (with
# pytest's own python_files when none is set), and *_test.go for a tracked Go test file. testoffer() keeps those that
# match a tracked file, each with its count, and no default glob; then the guess from names for the file they miss
# (the fixture's own a.test.sh: *.test.sh).
t_runnerglobs() {
  setup '[]'; tpfiles checks/a.js src/__tests__/b.ts src/x.check.js tests/unit/check_a.py pkg/a_test.go
  echo '{"scripts": {"test": "jest '\''checks/*.js'\''"}, "jest": {"testMatch": ["**/__tests__/**/*.{js,ts}", "<rootDir>/src/**/*.check.js", "**/?(*.)+(spec|test).[jt]s?(x)"]}}' > "$R/package.json"
  echo "export default defineConfig({ test: { coverage: { include: ['src/**'], thresholds: { lines: 1 } }, include: [\"e2e/*.ts\"] } })" > "$R/vitest.config.ts"
  printf '[pytest]\ntestpaths = tests\n    other\npython_files = check_*.py\n' > "$R/pytest.ini"
  printf '[tool.pytest.ini_options]\ntestpaths = [\n  "tests",\n]\n' > "$R/pyproject.toml"
  local out
  out=$(tpeng 'runnerglobs "npm test"; testoffer "npm test" | jq -c ".[] | [.p, .n]"') || fail "the runner's globs failed: $out"
  [ "$out" = "/checks/*.js	package.json scripts.test
**/__tests__/**/*.js	Jest testMatch in package.json
**/__tests__/**/*.ts	Jest testMatch in package.json
/src/**/*.check.js	Jest testMatch in package.json
/e2e/*.ts	Vitest include in vitest.config.ts
/tests/**/check_*.py	pytest's testpaths and python_files in pytest.ini
/other/**/check_*.py	pytest's testpaths and python_files in pytest.ini
/tests/**/test_*.py	pytest's testpaths and python_files in pyproject.toml
/tests/**/*_test.py	pytest's testpaths and python_files in pyproject.toml
*_test.go	Go test files
[\"/checks/*.js\",1]
[\"**/__tests__/**/*.ts\",1]
[\"/src/**/*.check.js\",1]
[\"/tests/**/check_*.py\",1]
[\"*_test.go\",1]
[\"*.test.sh\",1]" ] || fail "the runner's config did not give its globs: $out"
}

# #140. Bug it catches: the kinds of inline tests were fixed in the engine, so a project with another kind could not
# add it. The pack's tests.inline adds a kind (go) and replaces a default one (python, here for *.pyx files alone); the
# defaults it does not name (rust) are kept, and a test file (a_test.go) is never taken for a file with inline tests.
t_inlinekinds() {
  setup '[]'; tune '.tests.inline = {go: {files: ["*.go"], start: "^func Example", end: "braces"}, python: {files: ["*.pyx"], start: "\"\"\"", end: "\"\"\""}}'
  local f out; for f in a.go a_test.go b.py c.rs d.pyx; do echo x > "$R/$f"; done
  git -C "$R" add -- a.go a_test.go b.py c.rs d.pyx || fail "the change"
  out=$(tpeng 'inlinekinds "$R" | tr "\0" "\n" | paste - - | while IFS=$'"'\t'"' read -r p k; do echo "$p $(jq -r ".files | join(\",\")" <<<"$k")"; done') \
    || fail "inlinekinds failed: $out"
  [ "$out" = $'a.go *.go\nc.rs *.rs\nd.pyx *.pyx' ] || fail "the pack's tests.inline did not add to and replace the default kinds: $out"
}

# #147. Bug it catches: setup could not tell which runner a test command starts, so it could not offer test.list. Each
# common runner is found, in the command or in the package.json script `npm test` / `npm run <name>` runs: args for
# those that take test files, runner for go test and cargo test (#154: none ran their whole suite on every card),
# nothing for a command it does not know. Nor for one that already names the files its runner runs (a glob, a path, a
# folder of main; not an option's value), as paths added at its end would not narrow it.
t_listguess() {
  setup '[]'
  printf '{"scripts": {"test": "eslint . && vitest run", "unit": "mocha", "glob": "node --test checks/*.js"}}\n' > "$R/package.json"
  mkdir -p "$R/tests"
  local out
  out=$(tpeng 'for c in "node --max-old-space-size=4096 --test" "npx jest --ci" "python3 -m pytest -q" "bundle exec rspec" "npm test" "npm run unit" \
      "go test ./..." "cargo test" "make check" "node --test-only x.js" "node --test checks/*.js" "npm run glob" "pytest -q tests" "pytest -k cart" \
      "node --test --test-reporter dot"; do printf "%s|" "$(listguess "$c")"; done') || fail "the guess failed: $out"
  [ "$out" = 'args node --test|args jest|args pytest|args rspec|args vitest|args mocha|runner go test|runner cargo test||||||args pytest|args node --test|' ] \
    || fail "setup did not find each runner, and what test.list it takes: $out"
}

# #350. Bug it catches: the project's test runner, scripts/run-tests.mjs, matched tests.patterns, so it was a test
# file: a card that changed it ran it alone as a test, and given no list it ran the whole suite. A file that the test
# commands name, or the package scripts they run name (npm test, its pretest, the npm run script it runs; yarn run),
# is a runner (no folder such as tests, no file that only a pattern matches), as is the file a command of a shell
# script among them starts (tests/b.test.sh, which ci/full.sh runs; not tests/a.test.mjs, which it only names), and
# each of test.wholeCommands: the runners that the patterns match are no test files (testpaths(), with -v and -z
# too, and with -vz, bugproof.sh bugproof()'s call: #365, the flags together were not read, so the runners were dropped from the
# files that are not tests and the NULs lost, and a change with source code was taken as test-only), and the test map names them as not mapped, with the reason.
t_testpathsrunner() {
  setup '[]'; tpfiles tools/prep.mjs scripts/run-tests.mjs scripts/lint.mjs ci/full.sh tests/a.test.mjs tests/b.test.sh tests/c.test.mjs
  # fixed limit: a script the runner check reads and never runs
  printf '%s\n' '[ -f tests/a.test.mjs ] || exit 1 # tests/c.test.mjs' 'exec timeout 60 bash tests/b.test.sh "$@"' > "$R/ci/full.sh"
  printf '%s\n' '{"scripts": {"pretest": "node ./tools/prep.mjs", "test": "npm run unit -- --x", "unit": "FORCE=1 node scripts/run-tests.mjs --all && node --test tests",' \
    '"full": "bash \"ci/full.sh\""}}' > "$R/package.json" && git -C "$R" add package.json ci/full.sh && git -C "$R" commit -qm scripts || fail "main's package.json"
  tune '.tests.patterns = ["*.test.mjs", "*.test.sh", "scripts/*.mjs", "ci/"] | .test.command = "npm test" | .test.full = "yarn run full" | .test.fileCommand = "node"
    | .test.wholeCommands = ["tests/c.test.mjs"]'
  local out ps='scripts/run-tests.mjs scripts/lint.mjs tests/a.test.mjs ci/full.sh tools/prep.mjs tests/b.test.sh tests/c.test.mjs'
  out=$(tpeng 'runnerfiles | paste -sd " " -; printf "%s\n" '"$ps"' | testpaths | paste -sd " " -; printf "%s\n" '"$ps"' | testpaths -v | paste -sd " " -
    printf "%s\0" '"$ps"' | testpaths -z | tr "\0" "\n" | paste -sd " " -; printf "%s\0" '"$ps"' | testpaths -vz | tr "\0" "\n" | paste -sd " " -
    mapwrite "$R" /dev/null "" node 1 && jq -c .notMapped "$(mappath)"
    echo "{\"scripts\": {\"test\": \"node scripts/lint.mjs\"}}" > "$R/package.json"; names && printf "%s\n" '"$ps"' | testpaths | paste -sd " " -') || fail "the engine failed: $out"
  # The last line: package.json's test script now runs scripts/lint.mjs, and no full script names ci/full.sh; from the
  # next names(), lint.mjs is the runner, and full.sh and the b.test.sh it runs are test files.
  [ "$out" = 'ci/full.sh scripts/run-tests.mjs tests/b.test.sh tests/c.test.mjs tools/prep.mjs
scripts/lint.mjs tests/a.test.mjs
scripts/run-tests.mjs ci/full.sh tools/prep.mjs tests/b.test.sh tests/c.test.mjs
scripts/lint.mjs tests/a.test.mjs
scripts/run-tests.mjs ci/full.sh tools/prep.mjs tests/b.test.sh tests/c.test.mjs
[{"file":"ci/full.sh","why":"the test runner, not a test"},{"file":"scripts/run-tests.mjs","why":"the test runner, not a test"},{"file":"tests/b.test.sh","why":"the test runner, not a test"},{"file":"tests/c.test.mjs","why":"the test runner, not a test"}]
scripts/run-tests.mjs tests/a.test.mjs ci/full.sh tests/b.test.sh' ] \
    || fail "the test runners were not found, or were taken for test files: $out"
}

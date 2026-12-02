#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: setup wires Conveyor's test reporter into the pack's test.fileCommand, the command a card runs its
# test files with, so a card's test step shows case progress (progresswire(), lib/setup.sh), one case for each kind of
# command. The reporters themselves: reporters.test.sh. The sample project and its stubs: sample() in setup.test.sh.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/setup.sh"

# progsetup <test command> [setup words...]: setup run from nothing in the sample project with <test command> as its
# test command, yes to test.fileCommand where it is asked and no to the other test questions; its output in $out, its
# pack's test.fileCommand in $cmd.
progsetup() {
  out=$(cd "$S" && bash "$D/conveyor/conveyor.sh" setup --fast-lane no --research-lane no --owner Dana --product src/ --test "$1" --survey no \
    --test-patterns no --file-command yes --test-map no "${@:2}" 2>&1) \
    || fail "setup with the test command $1 exited non-zero: $out"
  cmd=$(jq -r '.test.fileCommand // ""' "$S/.conveyor/project.json")
}
# progagain: setup run again on the pack it wrote (no to test.fileCommand, which is asked until it is set); its output
# in $out, the pack's test.fileCommand in $cmd.
progagain() {
  out=$(cd "$S" && bash "$D/conveyor/conveyor.sh" setup --fast-lane no --research-lane no --file-command no 2>&1) || fail "setup run again exited non-zero: $out"
  cmd=$(jq -r '.test.fileCommand // ""' "$S/.conveyor/project.json")
}
# progfile <file command>: the pack's test.fileCommand set to <file command> by hand, then progagain.
progfile() {
  jq --arg c "$1" '.test.fileCommand = $c' "$S/.conveyor/project.json" > "$T/$CASE/pack.new" && mv "$T/$CASE/pack.new" "$S/.conveyor/project.json" \
    || fail "the pack's test.fileCommand was not set"
  progagain
}
# progsame <reporter>: the reporter setup copied is the engine's.
progsame() { cmp -s "$D/conveyor/tools/reporters/$1" "$S/.conveyor/reporters/$1" || fail "setup did not copy the engine's $1 to .conveyor/reporters/: $(ls -la "$S/.conveyor/reporters" 2>&1)"; }

# Bugs: a project whose package.json script runs node --test got no case progress; the reporter's path was relative,
# so a script that changes folder lost it; the spec reporter was taken out of the pack's test.report, so the full
# suite's run, which never gets the prefix, printed no output; a run given test.report's spec reporter in NODE_OPTIONS
# printed its output twice; a second setup run changed the pack or the copy, or wired it again. The command runs a
# real node, so a NODE_OPTIONS node rejects fails here as it fails a card.
t_progressnode() {
  local out cmd was b want rep='--test-reporter=spec --test-reporter-destination=stdout --test-reporter=junit --test-reporter-destination=<file>'
  sample; echo '{"scripts": {"test": "node --test test/*.test.mjs"}}' > "$S/package.json"
  progsetup 'npm test' --test-progress no; progfile 'npm test'
  want='NODE_OPTIONS="${NODE_OPTIONS:-}$([[ ${NODE_OPTIONS:-} == *--test-reporter=* ]] || echo " --test-reporter=spec --test-reporter-destination=stdout") --test-reporter=\"$PWD/.conveyor/reporters/node-test.mjs\" --test-reporter-destination=stdout" npm test'
  [ "$cmd" = "$want" ] || fail "setup on the test.fileCommand npm test (node --test) did not prefix the node reporter: $cmd; $out"
  grep -qxF 'conveyor: wrote .conveyor/reporters/node-test.mjs, Conveyor'"'"'s node reporter that gives cards their case progress (pack-commit commits it with the pack)' <<<"$out" \
    && grep -qxF "conveyor: changed the pack's test.fileCommand, so cards show case progress: it was npm test; it is now $want" <<<"$out" \
    || fail "setup on the test.fileCommand npm test did not say what it wrote and the old and new test.fileCommand: $out"
  progsame node-test.mjs
  [ "$(jq -r .test.command "$S/.conveyor/project.json")" = 'npm test' ] && [ "$(jq -r .test.report.env.NODE_OPTIONS "$S/.conveyor/project.json")" = "$rep" ] \
    || fail "setup changed the pack's test.command or test.report, which the full suite runs with: $(jq -c .test "$S/.conveyor/project.json")"
  # npm runs the script, and node, from a folder the script moved to, is given the reporter by its path in the
  # checkout: alone, with the spec reporter added; and as a card's run, with test.report's reporters (reportask()) in
  # NODE_OPTIONS already, with no second spec reporter.
  mkdir -p "$T/$CASE/bin" "$S/test" && printf '#!/bin/sh\ncd test && exec node --test\n' > "$T/$CASE/bin/npm" && chmod +x "$T/$CASE/bin/npm" \
    && echo 'import test from "node:test"; test("works", () => {});' > "$S/test/a.test.mjs" || fail "the stub and the test file"
  b=$(cd "$S" && PATH=$T/$CASE/bin:$PATH NODE_OPTIONS=--max-old-space-size=4096 CONVEYOR_TEST_LOG=$T/$CASE/log1 bash -c "$cmd" 2>&1) \
    && [ "$(grep -c '✔ works' <<<"$b")" = 1 ] && grep -qx 'TESTRUN cases=1' <<<"$b" && [ "$(find "$T/$CASE/log1/cases/ok" -type f | wc -l)" = 1 ] \
    || fail "the test.fileCommand $cmd, with NODE_OPTIONS=--max-old-space-size=4096, did not print the spec output once, the count and a mark: $b"
  b=$(cd "$S" && PATH=$T/$CASE/bin:$PATH NODE_OPTIONS="--max-old-space-size=4096 ${rep//<file>/$T/$CASE/report.xml}" CONVEYOR_TEST_LOG=$T/$CASE/log2 bash -c "$cmd" 2>&1) \
    && [ "$(grep -c '✔ works' <<<"$b")" = 1 ] && grep -qx 'TESTRUN cases=1' <<<"$b" && [ -s "$T/$CASE/report.xml" ] \
    || fail "the test.fileCommand $cmd, with test.report's NODE_OPTIONS ($rep), did not print the spec output once, the count and the report: $b"
  was=$(cat "$S/.conveyor/project.json" "$S/.conveyor/reporters/node-test.mjs")
  progagain
  [ "$(cat "$S/.conveyor/project.json" "$S/.conveyor/reporters/node-test.mjs")" = "$was" ] && ! grep -qE '^conveyor: (wrote \.conveyor/reporters|changed)' <<<"$out" \
    || fail "setup run again changed the pack or the reporter, or said it did: $out"
}

# Bug: a script that gives node its own --test-reporter got the reporters in NODE_OPTIONS too, and node stopped, as
# its reporters and destinations no longer paired.
t_progressnodeown() {
  local out cmd
  sample; mkdir -p "$S/scripts" && echo 'node --test --test-reporter=tap test/' > "$S/scripts/t.sh" || fail "the script"
  progsetup 'bash scripts/t.sh' --test-progress no; progfile 'bash scripts/t.sh'
  [ "$cmd" = 'bash scripts/t.sh' ] || fail "setup wired NODE_OPTIONS into a test.fileCommand whose script names its own --test-reporter: $cmd; $out"
  grep -qxF 'conveyor: scripts/t.sh gives node its own --test-reporter, so setup does not change the test command: add --test-reporter=./.conveyor/reporters/node-test.mjs --test-reporter-destination=stdout to the node --test command there, with a --test-reporter-destination after each of its own --test-reporter options, so cards show case progress' <<<"$out" \
    || fail "setup did not print the options and the script they go in: $out"
}

# Bugs: a command that runs vitest itself was not given the reporter; setup wired test.command, which a card never runs
# its tests with, and so left the test.fileCommand that --file-command yes writes in the same run without it; it took
# vitest's default reporter out of test.report, so the full suite's run printed no output.
t_progressvitest() {
  local out cmd
  sample; progsetup 'npx vitest run'
  [ "$cmd" = 'npx vitest run --reporter=default --reporter=./.conveyor/reporters/vitest.mjs' ] || fail "setup on npx vitest run did not add the reporter to test.fileCommand: $cmd; $out"
  grep -qxF "conveyor: changed the pack's test.fileCommand, so cards show case progress: it was npx vitest run; it is now $cmd" <<<"$out" || fail "setup did not say the old and new test.fileCommand: $out"
  progsame vitest.mjs
  [ "$(jq -r .test.command "$S/.conveyor/project.json")" = 'npx vitest run' ] && [ "$(jq -r .test.report.args "$S/.conveyor/project.json")" = '--reporter=default --reporter=json --outputFile.json=<file>' ] \
    || fail "setup changed the pack's test.command or test.report, which the full suite runs with: $(jq -c .test "$S/.conveyor/project.json")"
}

# Bugs: setup changed the project's package.json or script, or wired nothing and said nothing, for vitest run from a
# shell script that a package.json script runs, from a part of a command of several parts after an environment
# prefix (setup read only a command that starts with npm); it said so again once the script named the reporter.
t_progressscript() {
  local out cmd fc='rm -f "$(git rev-parse --absolute-git-dir)/repeat"; CHANGED_ONLY=1 npm run test:changed'
  sample; echo '{"scripts": {"test:changed": "bash scripts/test-changed.sh"}}' > "$S/package.json" && mkdir -p "$S/scripts" \
    && echo 'npx vitest run "$@"' > "$S/scripts/test-changed.sh" && cp "$S/package.json" "$S/scripts/test-changed.sh" "$T/$CASE/" || fail "the scripts"
  progsetup "$fc" --test-progress no; progfile "$fc"
  [ "$cmd" = "$fc" ] && cmp -s "$S/package.json" "$T/$CASE/package.json" && cmp -s "$S/scripts/test-changed.sh" "$T/$CASE/test-changed.sh" \
    || fail "setup changed the test.fileCommand, package.json or the script for a script that runs vitest: $cmd"
  grep -qxF 'conveyor: scripts/test-changed.sh runs vitest, which setup does not change: add --reporter=default --reporter=./.conveyor/reporters/vitest.mjs to its vitest command there, so cards show case progress' <<<"$out" \
    || fail "setup on the test.fileCommand $fc did not print the flag and the script it goes in: $out"
  progsame vitest.mjs
  echo 'npx vitest run --reporter=default --reporter=./.conveyor/reporters/vitest.mjs "$@"' > "$S/scripts/test-changed.sh"
  progagain
  ! grep -q 'reporters' <<<"$out" && [ "$cmd" = "$fc" ] || fail "setup asked again for a reporter the script names, or changed test.fileCommand: $cmd; $out"
}

# Bugs: setup read only the scripts that the command names, not the scripts those scripts run, so node:test run by a
# nested script, and Jest and Vitest run by a package.json script in another folder (by cd and by --prefix), were
# never found or wired; it read runner names in comments, so a comment that says there is no pytest config added the
# pytest prefix, and a comment that names Vitest and Jest made setup name the first script for their options; it
# missed node --test split over lines with `\`; it named a script whose message names Jest (`echo "infra jest
# runner"`) as the one that runs it; it named only the first of two scripts that run Vitest; and it gave a package in
# web/ or infra/ the reporter path ./.conveyor/reporters/, which is not there from that folder. Odd data: a path in a
# variable, a script that is not there, two scripts that run each other, and a case arm after one that changes folder
# (its --prefix web is from the checkout, not from web/).
t_progressnested() {
  local out cmd fc='bash scripts/test-one-file.sh' want
  sample; mkdir -p "$S/scripts" "$S/web" "$S/infra" || fail "the folders"
  printf '%s\n' '#!/usr/bin/env bash' '# There is no pytest config here; vitest and jest run in web/, node:test in test-files.sh.' 'case "$1" in' \
    '  web/*.vue) cd web && npm run test:unit:related -- "${1#web/}" ;; # not jest' \
    '  web/*) npm --prefix web run test:unit:raw -- "${1#web/}" ;;' \
    '  *.sh) [ -x scripts/missing.sh ] && bash scripts/missing.sh ;;' \
    '  *) bash "$(dirname "$0")/test-files.sh" "$1" ;;' 'esac' > "$S/scripts/test-one-file.sh" \
    && printf '%s\n' 'case "$1" in' '  *.again) exec bash $ROOT/scripts/test-one-file.sh "$1" ;;' \
      '  infra/*) echo "infra jest runner"; cd infra && npm test -- "${1#infra/}" ;;' \
      '  *) node \' '       --max-old-space-size=4096 \' '       --test "$1" ;;' 'esac' > "$S/scripts/test-files.sh" \
    && echo '{"scripts": {"test:unit:raw": "vitest run", "test:unit:related": "vitest related --run"}}' > "$S/web/package.json" \
    && echo '{"scripts": {"test": "jest --ci"}}' > "$S/infra/package.json" || fail "the scripts"
  progsetup "$fc" --test-progress no; progfile "$fc"
  want='NODE_OPTIONS="${NODE_OPTIONS:-}$([[ ${NODE_OPTIONS:-} == *--test-reporter=* ]] || echo " --test-reporter=spec --test-reporter-destination=stdout") --test-reporter=\"$PWD/.conveyor/reporters/node-test.mjs\" --test-reporter-destination=stdout" '$fc
  [ "$cmd" = "$want" ] && [ ! -e "$S/.conveyor/reporters/conveyor_pytest.py" ] \
    || fail "setup on the test.fileCommand $fc, whose script runs test-files.sh (node --test over three lines), did not prefix only the node reporter: $cmd; $out"
  grep -qxF 'conveyor: the infra/package.json script test runs jest, which setup does not change: add --reporters=default --reporters=../.conveyor/reporters/jest.cjs to its jest command there, so cards show case progress' <<<"$out" \
    && grep -qxF 'conveyor: the web/package.json script test:unit:related runs vitest, which setup does not change: add --reporter=default --reporter=../.conveyor/reporters/vitest.mjs to its vitest command there, so cards show case progress' <<<"$out" \
    && grep -qxF 'conveyor: the web/package.json script test:unit:raw runs vitest, which setup does not change: add --reporter=default --reporter=../.conveyor/reporters/vitest.mjs to its vitest command there, so cards show case progress' <<<"$out" \
    && [ "$(grep -c ' runs \(jest\|vitest\),' <<<"$out")" = 3 ] \
    || fail "setup on the test.fileCommand $fc did not name each package.json script that runs jest and vitest, once each, with the path from its folder: $out"
}

# Bugs: a runner run behind a wrapper script that runs its arguments (`with-suite-lock.sh node --test`) was not found,
# in a script or in a package.json script; and the split at ; & | ignored quotes, so a quoted awk program that sets
# `jest` and `vitest` was named as running them, and a message `echo "...; npm test"` as running the package.json
# script test; and a wrapper after `env -u NAME` or `env -i NAME=value` was not read, as env was taken as the
# command. Odd data: a wrapper by bash and by path, after env, from the folder of a package.json, a script that names a
# runner in its arguments but does not run them, and a quoted program over two lines.
t_progresswrapped() {
  local out cmd fc='bash scripts/test-files.sh' want
  sample; mkdir -p "$S/scripts" "$S/web" "$S/infra" || fail "the folders"
  printf '%s\n' '#!/usr/bin/env bash' 'exec flock "${TMPDIR:-/tmp}/suite.lock" "$@"' > "$S/scripts/with-suite-lock.sh" \
    && printf '%s\n' '#!/usr/bin/env bash' 'echo "mode $1"' > "$S/scripts/not-wrap.sh" \
    && printf '%s\n' 'case "$1" in' '  web/*) cd web && npm run test:unit -- "${1#web/}" ;;' \
      '  infra/*) env -i PATH="$PATH" bash scripts/with-suite-lock.sh npx jest "$1" ;;' '  *.mode) scripts/not-wrap.sh vitest ;;' \
      '  *) env -u SUITE_NAME_PATTERN scripts/with-suite-lock.sh node --test "$1" ;;' 'esac' 'bash scripts/red-proof.sh "$1"' > "$S/scripts/test-files.sh" \
    && printf '%s\n' 'echo "no tests ran; npm test runs them all" >&2' "awk 'BEGIN { jest = 1; vitest = 2 }" "  END { print jest | \"cat\" }' /dev/null" \
      > "$S/scripts/red-proof.sh" \
    && echo '{"scripts": {"test:unit": "../scripts/with-suite-lock.sh vitest run"}}' > "$S/web/package.json" \
    && echo '{"scripts": {"test": "jest --ci"}}' > "$S/package.json" || fail "the scripts"
  progsetup "$fc" --test-progress no; progfile "$fc"
  want='NODE_OPTIONS="${NODE_OPTIONS:-}$([[ ${NODE_OPTIONS:-} == *--test-reporter=* ]] || echo " --test-reporter=spec --test-reporter-destination=stdout") --test-reporter=\"$PWD/.conveyor/reporters/node-test.mjs\" --test-reporter-destination=stdout" '$fc
  [ "$cmd" = "$want" ] || fail "setup on the test.fileCommand $fc, whose script runs node --test behind with-suite-lock.sh, did not prefix the node reporter: $cmd; $out"
  grep -qxF 'conveyor: scripts/test-files.sh runs jest, which setup does not change: add --reporters=default --reporters=./.conveyor/reporters/jest.cjs to its jest command there, so cards show case progress' <<<"$out" \
    && grep -qxF 'conveyor: the web/package.json script test:unit runs vitest, which setup does not change: add --reporter=default --reporter=../.conveyor/reporters/vitest.mjs to its vitest command there, so cards show case progress' <<<"$out" \
    && [ "$(grep -c ' runs \(jest\|vitest\),' <<<"$out")" = 2 ] \
    || fail "setup on the test.fileCommand $fc did not name only the wrapped jest in scripts/test-files.sh and the wrapped vitest in web/package.json (not red-proof.sh's quoted awk program or message, not not-wrap.sh's argument): $out"
}

# Bugs: pytest got no case progress, or the plugin was not on the path pytest imports it from; --test-progress no
# wired it all the same.
t_progresspytest() {
  local out cmd b
  sample; progsetup 'pytest -q' --test-progress no
  [ "$cmd" = 'pytest -q' ] && [ ! -e "$S/.conveyor/reporters" ] || fail "setup --test-progress no wired a reporter: $cmd; $out"
  progagain
  [ "$cmd" = 'PYTEST_ADDOPTS="${PYTEST_ADDOPTS:-} -p conveyor_pytest" PYTHONPATH="$PWD/.conveyor/reporters${PYTHONPATH:+:$PYTHONPATH}" pytest -q' ] \
    || fail "setup on the test.fileCommand pytest -q did not prefix the pytest plugin: $cmd; $out"
  progsame conveyor_pytest.py
  # The command runs: pytest is given -p conveyor_pytest, and the plugin imports from the PYTHONPATH it is given.
  mkdir -p "$T/$CASE/bin" && printf '#!/bin/sh\necho "$PYTEST_ADDOPTS"; python3 -c "import conveyor_pytest; print(conveyor_pytest.__file__)"\n' > "$T/$CASE/bin/pytest" \
    && chmod +x "$T/$CASE/bin/pytest" || fail "the stub"
  b=$(cd "$S" && PATH=$T/$CASE/bin:$PATH bash -c "$cmd")
  [ "$b" = " -p conveyor_pytest"$'\n'"$S/.conveyor/reporters/conveyor_pytest.py" ] || fail "the test command $cmd gave pytest: $b"
}

# Bug: setup wrote a reporter, or changed the command, for a pack with no test.fileCommand or a runner it has no
# reporter for, and did not say cards show only file or step progress.
t_progressnone() {
  local out cmd
  sample; progsetup 'make check'
  [ -z "$cmd" ] && grep -qxF "conveyor: the pack sets no test.fileCommand, so a card runs each of its test files with Conveyor's own runner, which setup gives no test reporter: cards show file or step progress only" <<<"$out" \
    || fail "setup with no test.fileCommand did not say cards show file or step progress only: $cmd; $out"
  progfile 'make check'
  [ "$cmd" = 'make check' ] && [ ! -e "$S/.conveyor/reporters" ] || fail "setup changed a test.fileCommand with no runner it knows: $cmd"
  grep -qxF "conveyor: the pack's test.fileCommand runs no runner Conveyor has a reporter for (node:test, pytest, vitest, jest): cards show file or step progress only" <<<"$out" \
    || fail "setup did not say cards show file or step progress only: $out"
}
# Bug caught: cmdbare() cut an environment value at a quote inside its $(...), as in the NODE_OPTIONS prefix that
# setup writes, or at a space in single quotes, so the runner after it was not read; and it must still keep a value
# that does not close, an assignment with no command and an empty command as they are.
t_progressbare() {
  local c got want k
  local -a in=(
    'NODE_OPTIONS="${NODE_OPTIONS:-}$([[ ${NODE_OPTIONS:-} == *--test-reporter=* ]] || echo " --test-reporter=spec --test-reporter-destination=stdout") --test-reporter=\"$PWD/.conveyor/reporters/node-test.mjs\" --test-reporter-destination=stdout" npm test'
    "  A=1 B='x y' C=\$(echo \"a b\") D=\"\$(f \")\" (g))\" E=a\\ b node --test"
    'X="a\"b"   pytest -q'
    'X="open node --test'
    "X='open node --test"
    'X=$(open node --test'
    'X=1'
    ''
  )
  local -a out=('npm test' 'node --test' 'pytest -q' 'X="open node --test' "X='open node --test" 'X=$(open node --test' 'X=1' '')
  for k in "${!in[@]}"; do
    c=${in[k]}; want=${out[k]}
    got=$(. "$SRC/lib/setup.sh" || exit 9; cmdbare "$c") || fail "cmdbare on [$c] exited non-zero"
    [ "$got" = "$want" ] || fail "cmdbare on [$c] gave [$got], not [$want]"
  done
}

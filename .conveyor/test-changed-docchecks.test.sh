#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Issue 2716: the docs checks (.conveyor/checks/) run in the check step (test-changed.sh --checks) on every card. Bug it
# catches: a card that added a command to conveyor.sh and named it on no page passed its checks (the readme check ran
# only as a test file, picked for a change to the docs), so the gap landed and a later run found main red. The run
# must exit 1 with the readme check's FAIL line for the gap, and 0 once a page names the command: a check step that
# skips the check, or drops its exit status, fails one of the two.
# It runs test-changed.sh in a small repo: no direct call shows that the check step starts the readme check.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd -P)
# The scratch test-changed.sh runs the engine's pylib.testsel (tsel): the scratch checkout holds no pylib/.
export CONVEYOR_TESTSEL_CODE=$ROOT/conveyor
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
AT=@
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t${AT}example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t${AT}example.com

# A scratch repo: the real check step and readme check, the other checks empty, this checkout's pages (each .md file;
# a picture or other file the README links is an empty file, as the check reads only that it is there), and a
# conveyor.sh whose command table holds board (named on docs/board.md) and docgap, named on no page.
R=$T/r; mkdir -p "$R/.conveyor/checks" "$R/conveyor"
cp "$ROOT/.conveyor/test-changed.sh" "$ROOT/.conveyor/funcs.awk" "$ROOT/.conveyor/test-share.sh" "$ROOT/.conveyor/lint-shell.sh" "$R/.conveyor/"
cp "$ROOT/.conveyor/checks/readme.sh" "$R/.conveyor/checks/"
for f in test-lint no-browser-tests no-records-split; do : > "$R/.conveyor/$f.sh"; done
# The other three docs checks are stand-ins (the real ones need files this scratch repo does not hold): each
# prints that it ran, and fails with its FAIL line when FAILCHECK names it.
for f in readme-pages claude-md no-actions; do
  printf '%s\n' "[ \"\${FAILCHECK:-}\" != $f ] || { echo 'FAIL [$f]: stand-in' >&2; exit 1; }" "echo 'ran $f'" > "$R/.conveyor/checks/$f.sh"
done
while IFS= read -r f; do
  mkdir -p "$R/$(dirname "$f")"
  case $f in *.md) cp "$ROOT/$f" "$R/$f" ;; *) : > "$R/$f" ;; esac
done < <(git -C "$ROOT" ls-files -- README.md CONTRIBUTING.md CODE_OF_CONDUCT.md SECURITY.md LICENSE NOTICE docs commands \
  conveyor/README.md conveyor/rules/card-core.md .conveyor/card-rules.md .conveyor/project.json .github/ISSUE_TEMPLATE)
printf '%s\n' 'cmd board x' 'cmd docgap x' > "$R/conveyor/conveyor.sh"
printf '%s\n' '{"area": "core", "tests": "all"}' '{"area": "core", "why": "fixture"}' '{"area": "core", "file": "conveyor/conveyor.sh"}' \
  '{"outside": "conveyor/README.md"}' '{"outside": "conveyor/rules/"}' > "$R/.conveyor/engine-areas.json"
git -C "$R" init -q && git -C "$R" add -A && git -C "$R" commit -qm init || { echo "not ok - the scratch repo could not be made"; exit 1; }
# checks_of [<check FAILCHECK names>]: one --checks run of the scratch repo, its output in out and its exit in rc.
checks_of() {
  out=$(cd "$R" && unset CONVEYOR_TEST_LOG CONVEYOR_TEST_RERUN CONVEYOR_TEST_LIST && FAILCHECK=${1:-} bash .conveyor/test-changed.sh --checks 2>&1)
  rc=$?
}

checks_of
[ "$rc" = 1 ] || { echo "not ok - the check step exited $rc, not 1, for conveyor.sh docgap, which no page names: $out"; exit 1; }
grep -qF 'FAIL [readme]: no page names the command conveyor.sh docgap' <<<"$out" \
  || { echo "not ok - the check step for conveyor.sh docgap, named on no page, did not print the readme check's FAIL line: $out"; exit 1; }
echo 'Run `conveyor.sh docgap`.' >> "$R/docs/commands.md"
checks_of
[ "$rc" = 0 ] || { echo "not ok - the check step exited $rc with conveyor.sh docgap named on docs/commands.md: $out"; exit 1; }
# Bug it catches: a check step that leaves one of the other three docs checks out, or drops its exit status.
for f in readme-pages claude-md no-actions; do
  grep -qxF "ran $f" <<<"$out" || { echo "not ok - the check step of a tree with every page in place did not run .conveyor/checks/$f.sh: $out"; exit 1; }
done
for f in readme-pages claude-md no-actions; do
  checks_of "$f"
  [ "$rc" = 1 ] && grep -qF "FAIL [$f]: stand-in" <<<"$out" \
    || { echo "not ok - with FAILCHECK=$f, the check step exited $rc, not 1 with that check's FAIL line: $out"; exit 1; }
done
echo "ok - the check step fails on a conveyor.sh command no page names, passes once a page names it, and runs and honours each docs check"

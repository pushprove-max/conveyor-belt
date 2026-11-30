#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# This project's card rules as the engine hands them to a card: cardrules() must append the pack's card-rules.md, and
# fixprompt() its FIX text, or a card never sees a rule. Each check reads the text the engine made, not a source file.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd -P)
rc=0
# Each bullet of a Markdown file as one line (its wrapped lines joined), so a check never depends on where a line wraps.
bullets() { awk '/^- /{if (b != "") print b; b=$0; next} /^  /{if (b != "") {sub(/^ +/, ""); b=b " " $0}; next} {if (b != "") print b; b=""} END{if (b != "") print b}' "$1"; }
# rule <file> <rule's words> <words of its reason or number>...: one bullet of <file> holds them all.
rule() {
  local f=$1 b; shift
  b=$(bullets "$f" | grep -F -- "$1")
  [ "$(grep -c . <<<"$b")" = 1 ] || { echo "not ok - $f: no single rule \"$1\""; rc=1; return; }
  shift
  for w; do
    grep -qF -- "$w" <<<"$b" || { echo "not ok - $f: the rule has no \"$w\": $b"; rc=1; return; }
  done
  echo "ok - $f: $b" | cut -c1-120
}
# The engine is loaded once: cardrules() reads CARDCTL when it is called, so the rule Only the Test step runs tests
# is turned on for the last call only.
T=$(mktemp -d) && trap 'rm -rf "$T"' EXIT
( export CONVEYOR_MAIN=$ROOT CONVEYOR_CARDS=$T/cards; . "$ROOT/conveyor/conveyor.sh" state-dir > /dev/null \
  && eval "$(grep '^\. "\$HERE/lib/' "$ROOT/conveyor/commands/run.sh")" \
  && cardrules '{"title": "t", "body": ""}' > "$T/rules" && fixprompt CARD 'E1 a finding' > "$T/fix" \
  && CARDCTL='{"rules": {"teststeponly": true}}' cardrules '{"title": "t", "body": ""}' > "$T/rules.on" ) 2>&1 \
  || { echo 'not ok - the card rules or the fix prompt could not be made'; exit 1; }
# Issue #1009. Bug it catches: the rule dropped, or left without its files, its cost or the reviewer's finding, so a
# card again puts a fix in the suite's runner the issue did not name and the next release runs every test file.
rule "$T/rules" 'only when its issue names that file or setting' '`.conveyor/test-full.sh`' \
  '`conveyor/conveyor.test.sh`' "pack's \`test\` settings" 'next release run every test file' 'why no other place works' 'P2 finding'
# Issue #1577. Bug it catches: the timing rule dropped from the builder's rules or from the fix prompt, so a lock, retry,
# snapshot or merge change is again tested only by a helper or a sleep that passes while the real command stays racy.
rule "$T/rules" 'A build or fix that changes a lock, a retry, a snapshot or a merge decision' \
  'names what must stay true and the other reader or writer' 'forces that one to act at the weak point through the real caller' \
  'pause the idle merge after its last rule read, change the rule, resume, and assert no merge was asked' \
  'asserts the stored state or the outside action, never after a sleep'
# The fix prompt's rule is one sentence: each instruction of it must stay, in its order.
tr '\n' ' ' < "$T/fix" | tr -s ' ' | grep -qF 'name what must stay true and the other reader or writer, then make the test force that one to act at the weak point through the real caller, and assert the stored state or the outside action, never after a sleep' \
  || { echo 'not ok - the fix prompt fixprompt() returns has no timing rule with all its instructions'; rc=1; }
# Issue #1649. Bug it catches: the public-repository rule a card is given still tells it to keep private hosts and
# addresses out and to use 192.0.2.x in fixtures, which the privacy check no longer asks (#1648), or loses one of the
# items that stay (names, emails, home paths, example.com, $HOME-relative paths).
rule "$T/rules" 'This repository will be public.' "a person's name" 'GitHub noreply address' 'home path' \
  'private issue number from another repository' 'ruling id' 'example.com' '$HOME-relative paths'
b=$(bullets "$T/rules" | grep -F -- '- This repository will be public.')
for w in 'private host' 'host name or address' '192.0.2'; do
  ! grep -qiF -- "$w" <<<"$b" || { echo "not ok - the card rules' public-repository rule still holds \"$w\": $b"; rc=1; }
done
# The rule Only the Test step runs tests on (rules.teststeponly). Bug it catches: this project's own lines that tell a
# session to run its cases and test-changed.sh sit outside the paragraph cardrules() leaves out with the rule on, so a
# session is still told to run tests.
for w in 'conveyor/conveyor.test.sh <case>' '.conveyor/test-changed.sh` at most once' 'Your own test runs'; do
  ! grep -qF -- "$w" "$T/rules.on" || { echo "not ok - with the rule Only the Test step runs tests on, this project's card rules still hold \"$w\""; rc=1; }
done
grep -qF "read the last Test step's result" "$T/rules.on" \
  || { echo "not ok - with the rule Only the Test step runs tests on, this project's card rules do not say to read the last Test step's result"; rc=1; }
# Issue #1964. Bug it catches: the Board line covered only a finding, a reason and code, so a card drew the Done-when
# items as plain text of its own (#1963) and not with the Board's shared text part.
rule "$T/rules" 'A Board change shows every text the Board draws' 'a Done-when item' "a builder's or reviewer's line" \
  '`DASH_APP.text.fill` in `parts/app-text.js`' '`findingEl()`' '`panels/declined.js`' '`.why-block`' 'code spans'
exit $rc

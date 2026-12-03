#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Bug it catches: a card session's Write put an option number in another waiting card's <card>.decided, and that card
# closed its issue as won't fix on an answer no one gave. Each Edit, Write and MultiEdit of such a file is refused, by
# any case of its name; a call with no file_path is refused; other files pass.
set -u
HOOK=$(cd "$(dirname "$0")/.." && pwd)/decided-write-guard.sh
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
PASS=0 FAIL=0
# check <what> <expected exit> <payload>: the hook's exit on <payload>; a failure names the payload and what it printed.
check() {
  local out rc
  out=$(printf '%s' "$3" | bash "$HOOK" 2>&1); rc=$?
  if [ "$rc" = "$2" ]; then PASS=$((PASS + 1)); echo "ok   $1"
  else FAIL=$((FAIL + 1)); echo "FAIL $1: payload $3 gave exit $rc, expected $2; it printed: $out"; fi
}
call() { jq -cn --arg t "$1" --arg p "$2" '{tool_name: $t, tool_input: {file_path: $p, content: "1\n"}}'; }

check "a Write of another card's answer file is refused" 2 "$(call Write "$T/cards/c20260101T000000-belt-7.decided")"
check "an Edit of an answer file is refused" 2 "$(call Edit "$T/cards/c20260101T000000-belt-7.decided")"
check "a MultiEdit of an answer file is refused" 2 "$(call MultiEdit "$T/cards/c20260101T000000-belt-7.decided")"
check "an answer file named in another case is refused" 2 "$(call Write "$T/cards/c20260101T000000-belt-7.DECIDED")"
check "a call with no file_path is refused" 2 '{"tool_name":"Write","tool_input":{"content":"1"}}'
check "a call that is not JSON is refused" 2 'not json'
check "a Write of the card's own trailers file passes" 0 "$(call Write "$T/cards/c20260101T000000-belt-7.trailers")"
check "a Write of a file whose name only holds .decided passes" 0 "$(call Write "$T/w/notes.decided.md")"
echo; echo "$PASS passed, $FAIL failed"; [ "$FAIL" -eq 0 ]

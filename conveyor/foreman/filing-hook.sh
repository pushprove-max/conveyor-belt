#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# filing-hook.sh filing | filed -- the plugin's hook line for foreman.sh filing (PreToolUse, Bash) and filed
# (PostToolUse and PostToolUseFailure, Bash), run from the plugin copy itself (hooks/hooks.json). Nearly every Bash
# call files no issue, and for one the two have nothing to do, so this reads the hook's input whole and ends at once,
# printing nothing, when its command files no issue (files.jq, the test foreman.sh files makes): the shim's look for
# the project's engine, and the engine, never start. Any other input goes on to `shim.sh conveyor/foreman/foreman.sh
# <filing | filed>` whole, which tests it again with the engine's own files.jq. Both hooks of a call run this same
# copy, so a filing it lets through has its filed too. A filing hook for a command naming `testissue` goes on too: the
# engine reads it by its allowlist and checks that the fix issue it files has a Cause section (foreman.sh filing:
# pylib/foreman/filing_cause.py filing_read, issue_no_cause). Successful issue edits also reach filed to refresh releases.
set -u
case ${1:-} in filing | filed) ;; *) echo "usage: filing-hook.sh filing | filed" >&2; exit 2 ;; esac
in=$(cat)
# Skip files.jq and lane discovery for unrelated commands. Leave encoded text to files.jq (decoded),
# and include lane releases and HTML reads (lane_files.activity) in the possible matches.
cmd=$(jq -r '.tool_input.command // ""' <<<"$in") || exit 2
case $cmd in
  '') ;; # Read has a file_path and no command. Lanes still record it and check for stale mockups.
  *'\x'* | *'\u'* | *%[[:xdigit:]][[:xdigit:]]*) ;;
  *)
    plain=${cmd//\\$'\n'/}
    plain=${plain//[\$\'\"\\]/}
    case $plain in
      *gh* | *issue* | *graphql* | *curl* | *wget* | *release* | *.[hH][tT][mM]*) ;;
      *) exit 0 ;;
    esac
    ;;
esac
is_fast() {
  [ "${CONVEYOR_LANE:-}" = fast ] && return 0
  local lib="${BASH_SOURCE[0]%/*}/lanefast.sh" d
  # shellcheck source=lanefast.sh
  . "$lib" || { echo "conveyor: missing $lib" >&2; exit 2; }
  d=$(jq -r '(.cwd | strings) // empty' <<<"$in" 2>/dev/null)
  lanefastmain "${d:-$PWD}" >/dev/null
}
jq -e -f "${BASH_SOURCE[0]%/*}/files.jq" <<<"$in" >/dev/null 2>&1 \
  || { [ "$1" = filed ] && [[ $in == *PostToolUse* ]] && jq -e '.hook_event_name == "PostToolUse" and ((.tool_input.command // "") | gsub("\\\\\\n|[\"'\''\\\\]+"; "") | (test("\\bgh\\b") and test("\\bissue\\b") and test("\\bedit\\b")))' <<<"$in" >/dev/null 2>&1; } \
  || { [ "$1" = filing ] && [[ $cmd == *testissue* ]]; } \
  || { [ "$1" = filing ] && { [ "${CONVEYOR_LANE:-}" = research ] || is_fast; }; } || exit 0
exec "${BASH_SOURCE[0]%/*}/../../shim.sh" conveyor/foreman/foreman.sh "$1" <<<"$in"

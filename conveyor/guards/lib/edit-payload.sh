#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# ONE definition of "the text a content-screening hook should look at".
#
# WHY THIS FILE EXISTS. `.claude/settings.json` routes ~20 hooks on the matcher
# `Edit|Write|MultiEdit`. The three tools put their text in DIFFERENT places:
#
#   Write      tool_input.content
#   Edit       tool_input.new_string      (+ tool_input.old_string)
#   MultiEdit  tool_input.edits[].new_string  (+ .old_string) -- and NEITHER
#              tool_input.content NOR tool_input.new_string exists
#
# A hook that reads only the first two gets an empty string on a MultiEdit,
# hits its `[ -z "$CONTENT" ] && exit 0` line, and passes the batch without
# screening one character. That is not a theory: the edits[] fold was applied
# to four hooks on 2026-07-27 and never carried to their eleven siblings, so a
# MultiEdit walked past every one of them until 2026-08-31.
#
# Sibling drift on a security-relevant contract is fixed by having one
# definition, not by fixing eleven hooks eleven times. EVERY content-screening
# hook sources this file -- including the four that already worked -- so the
# next tool shape is added here once.
#
# Usage:
#   source "$(dirname "${BASH_SOURCE[0]}")/lib/edit-payload.sh"
#   INPUT=$(cat)
#   PAIRS=$(hook_edit_pairs "$INPUT")
#
# Both text readers print nothing and succeed when a call carries no edit
# text. The path reader checks paths even when the edit text is empty.

# One record per (path, about-to-be-written text) pair, for a hook whose
# exemption is a property of the FILE rather than of the payload. Pooling the
# text and testing one path let an exempt path -- `src/a.test.ts` in the first
# edit -- carry a violation in `src/api.ts` in the second.
#
# Both fields are base64 so a newline or a tab in either cannot split a record;
# jq's @base64 emits one unwrapped line, unlike base64(1)'s 76-column default.
# A per-edit file_path wins over the payload-level one; in this repo's payloads
# MultiEdit keeps the path on tool_input.file_path, so the fallback is what
# usually applies.
#
# Read it with:  while IFS=$'\t' read -r P64 C64; do ... done <<< "$PAIRS"
hook_edit_pairs() {
  printf '%s' "$1" | jq -r '
    .tool_input as $t
    | [
        { p: ($t.file_path // ""), c: ($t.content    // empty) },
        { p: ($t.file_path // ""), c: ($t.new_string // empty) },
        ($t.edits // [] | .[] | { p: (.file_path // $t.file_path // ""),
                                  c: (.new_string // empty) })
      ]
    | .[] | select(.c != "") | "\(.p | @base64)\t\(.c | @base64)"' 2>/dev/null || true
}

# One record per edit, carrying BOTH sides: path, text being written, text being
# replaced. A hook that must ask "did THIS edit add an occurrence" cannot answer
# it from the pooled region -- for a MultiEdit the pooled old text spans the
# whole batch, so one retained occurrence anywhere in it excused every edit in
# it. This is also the one call that answers everything: a hook can join the
# records to get the pooled text instead of paying a second and third jq.
#
# Records where BOTH sides are empty are dropped; a pure deletion (new empty,
# old set) is kept, because the removal is what some rules read.
#
# Read it with the tabs turned into colons -- NOT `IFS=$'\t' read`: a tab is IFS
# whitespace, so a deletion's empty new text collapses and the old text lands in
# N64. A colon is not whitespace and never occurs in base64. Never split with
# ${REC%%$'\t'*}: bash matches that in quadratic time, ~30 s on a 140 KB Write.
#   while IFS= read -r REC; do IFS=: read -r P64 N64 O64 <<< "${REC//$'\t'/:}"; ...
hook_edit_triples() {
  printf '%s' "$1" | jq -r '
    .tool_input as $t
    | [
        { p: ($t.file_path // ""), n: ($t.content    // ""), o: "" },
        { p: ($t.file_path // ""), n: ($t.new_string // ""), o: ($t.old_string // "") },
        ($t.edits // [] | .[] | { p: (.file_path // $t.file_path // ""),
                                  n: (.new_string // ""),
                                  o: (.old_string // "") })
      ]
    | .[] | select(.n != "" or .o != "")
    | "\(.p | @base64)\t\(.n | @base64)\t\(.o | @base64)"' 2>/dev/null || true
}

# Every path this call writes, one a line, base64 (a newline in a path cannot
# split it): tool_input.file_path, then each edit's own file_path. For a guard
# that must fail CLOSED, so unlike the readers above it is strict: it prints
# nothing and fails unless the payload is one JSON object whose tool_input is an
# object with a non-empty file_path string, and whose edits, when set, is an
# array of objects, each with no file_path or a non-empty string one. An edit
# with empty text still names its path (hook_edit_pairs drops it).
hook_edit_paths() {
  printf '%s' "$1" | jq -ser '
    select(length == 1) | .[0]
    | select(type == "object" and (.tool_input | type) == "object") | .tool_input as $t
    | select(($t.file_path | type) == "string" and $t.file_path != "" and (($t.edits // []) | type) == "array"
        and all(($t.edits // [])[]; type == "object"
          and ((has("file_path") | not) or ((.file_path | type) == "string" and .file_path != ""))))
    | ($t.file_path, ($t.edits // [] | .[] | .file_path // empty)) | @base64' 2>/dev/null
}

# LOAD SENTINEL, and the reason it is the LAST thing in this file. Every content
# guard sources this file. If the file is missing, unreadable, or truncated, the
# extractor is undefined, the guard's CONTENT comes back empty and it exits
# clean -- the exact silent-guard shape this whole unit exists to kill, now with
# twenty hooks depending on one file.
#
# So every call site runs `hook_payload_loaded` immediately after sourcing. A
# missing file leaves the name undefined and the call fails; a file truncated
# anywhere above leaves it undefined too, because it is defined LAST. The call
# site then BLOCKS the tool call rather than passing the write unscreened.
# Keep this at the bottom: moved up, it stops proving the file loaded whole.
hook_payload_loaded() { return 0; }

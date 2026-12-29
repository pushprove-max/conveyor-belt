#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Bug it catches: with CONVEYOR_PLAN_REQUIRED=1 a card session edited files before writing a full design plan
# (`## Cause`/`## Design`, `## Invariants`, `## Reuse`, `## Tests`), or wrote a missing, duplicated, placeholder-only,
# or under-20-character `## Reuse` section (or put headings in fences, quotes, or HTML comments), or bypassed the gate
# via a symlink out of briefs or post-open swap, a MultiEdit targeting another file, or a non-JSON payload; or the gate
# deadlocked writes to the plan or `.conveyor/decision.json`, or blocked sessions with CONVEYOR_PLAN_REQUIRED unset/0.
# Every failure message names the payload, the plan, and what the hook printed.
set -u
SRC=$(cd "$(dirname "$0")/../../.." && pwd)
HOOK=$SRC/conveyor/guards/plan-before-edit.sh
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export CONVEYOR_HOOK_FIRE_LOG=/dev/null HOME=$T/home TMPDIR=$T/tmp CONVEYOR_PROJECT_DIR=$T/proj CLAUDE_PROJECT_DIR=$T/proj CONVEYOR_BRIEFS=$T/briefs
mkdir -p "$HOME" "$TMPDIR" "$T/briefs" "$T/out" "$T/proj/.conveyor" "$T/proj/src"
git -C "$T/proj" init -q && echo a > "$T/proj/src/tracked.sh" && git -C "$T/proj" add src/tracked.sh
PASS=0 FAIL=0
# check <what> <expected exit> <payload> [<text the refusal must hold> ...]: runs the hook on <payload> with the
# current plan; on failure names the payload, the plan and what the hook printed.
check() {
  local out rc x miss=''
  out=$(printf '%s' "$3" | bash "$HOOK" 2>&1); rc=$?
  for x in "${@:4}"; do [[ $out == *"$x"* ]] || miss+=" '$x'"; done
  if [ "$rc" = "$2" ] && [ -z "$miss" ]; then PASS=$((PASS + 1)); echo "ok   $1"
  else FAIL=$((FAIL + 1)); echo "FAIL $1: payload $3 gave exit $rc, expected $2${miss:+ and the text$miss}; plan: $(cat "$T/briefs/plan" 2>&1); it printed: $out"; fi
}
call() { jq -cn --arg t "$1" --arg p "$2" '{tool_name: $t, tool_input: ({file_path: $p} + if $t == "Write" then {content: "x\n"}
  elif $t == "Edit" then {old_string: "a", new_string: "b"} else {edits: [{old_string: "a", new_string: "b"}]} end)}'; }
plan() { printf '%s\n' "$@" > "$T/briefs/plan"; }
FULL=(
  '## Cause' 'The reader drops the last line of the file.'
  '## Invariants' 'Every line of the file is read once.'
  '## Reuse' 'Reuse hook_edit_paths in conveyor/guards/lib/edit-payload.sh.'
  '## Tests' 'A file with no newline at its end keeps its last line.'
)

# Bug: inactive sessions were blocked, or an invalid CONVEYOR_PLAN_REQUIRED value silently waived planning.
unset CONVEYOR_PLAN_REQUIRED
check "unset: Write of tracked file passes with no plan" 0 "$(call Write "$T/proj/src/tracked.sh")"
export CONVEYOR_PLAN_REQUIRED=0
check "0: Write of tracked file passes with no plan" 0 "$(call Write "$T/proj/src/tracked.sh")"
export CONVEYOR_PLAN_REQUIRED=yes
check "invalid CONVEYOR_PLAN_REQUIRED is refused, naming it" 2 "$(call Write "$T/proj/src/tracked.sh")" "'yes'"
export CONVEYOR_PLAN_REQUIRED=1

# Bug: edits before any plan were allowed, or writes to the plan/decision file deadlocked, or .. / symlinks / trailing
# newlines / MultiEdit secondary paths bypassed the allowlist.
check "no plan: Write of tracked file is refused" 2 "$(call Write "$T/proj/src/tracked.sh")" "no plan yet" "## Reuse"
check "no plan: Edit of untracked file is refused" 2 "$(call Edit "$T/proj/src/new.sh")"
check "no plan: MultiEdit is refused" 2 "$(call MultiEdit "$T/proj/src/tracked.sh")"
check "no plan: scratch Write outside project passes" 0 "$(call Write "$T/out/notes.md")"
check "no plan: Write of the plan itself passes" 0 "$(call Write "$T/briefs/plan")"
check "no plan: Write of the plan via .. inside briefs passes" 0 "$(call Write "$T/briefs/../briefs/plan")"
mkdir -p "$T/elsewhere" && ln -s "$T/proj/src" "$T/briefs/out"
check "no plan: Write through an outside symlink into the project is refused" 2 "$(call Write "$T/briefs/out/plan")"
check "no plan: Write of decision.json passes" 0 "$(call Write "$T/proj/.conveyor/decision.json")"
check "no plan: Write of relative decision.json passes" 0 "$(call Write .conveyor/decision.json)"
check "no plan: decision.json path with trailing newline is refused" 2 "$(call Write "$T/proj/.conveyor/decision.json"$'\n')" "no plan yet"
check "no plan: outside path with trailing newline passes" 0 "$(call Write "$T/briefs/plan"$'\n')"
check "no plan: decision.json in another folder is refused" 2 "$(call Write "$T/proj/src/.conveyor/decision.json")"
check "no plan: MultiEdit of plan whose edits[] targets another file is refused" 2 "$(jq -cn --arg p "$T/briefs/plan" --arg o "$T/proj/src/tracked.sh" \
  '{tool_name: "MultiEdit", tool_input: {file_path: $p, edits: [{file_path: $o, old_string: "a", new_string: "b"}]}}')" "$T/proj/src/tracked.sh may not be written"

# Bug: missing ## Reuse let edits pass when only Cause, Invariants, and Tests were present.
plan '## Cause' 'The reader drops the last line of the file.' '## Invariants' 'Every line of the file is read once.' \
  '## Tests' 'A file with no newline at its end keeps its last line.'
check "missing ## Reuse is refused" 2 "$(call Edit "$T/proj/src/tracked.sh")" "no '## Reuse' heading"

# Bug: duplicated ## Reuse (plain or numbered/colon) was accepted instead of refused naming both lines.
plan "${FULL[@]}" '## Reuse' 'Another reuse section with enough characters to pass.'
check "duplicated ## Reuse is refused naming both lines" 2 "$(call Edit "$T/proj/src/tracked.sh")" "line 9: a second '## Reuse' heading (the first is on line 5)"
plan "${FULL[@]}" '## 3. Reuse:' 'Another reuse section with numbered colon heading.'
check "duplicated numbered/colon ## Reuse is refused naming both lines" 2 "$(call Edit "$T/proj/src/tracked.sh")" "line 9: a second '## Reuse' heading (the first is on line 5)"

# Bug: placeholder-only ## Reuse (TODO, bold/underscore TBD, n/a, ellipsis, bracket stand-ins) counted as real content.
plan "${FULL[@]:0:4}" '## Reuse' 'TODO: check existing helpers later in the session' '- **TBD**: list files' '_FIXME_ verify symbols' '- n/a' '...' '- <...>' '[none]' "${FULL[@]:6}"
check "placeholder-only ## Reuse is refused with 0 real chars" 2 "$(call Edit "$T/proj/src/tracked.sh")" "line 5: '## Reuse' holds 0 characters of real content, under 20"

# Bug: ## Reuse under 20 non-whitespace characters passed (spaces must not count toward the 20-char floor).
plan "${FULL[@]:0:4}" '## Reuse' 'a b c d e f g h i j k l m n o' "${FULL[@]:6}"
check "## Reuse under 20 non-space chars is refused" 2 "$(call Edit "$T/proj/src/tracked.sh")" "line 5: '## Reuse' holds 15 characters of real content, under 20"
plan "${FULL[@]:0:4}" '## 3. Reuse:' 'short reuse' "${FULL[@]:6}"
check "numbered ## Reuse under 20 chars is refused naming its line" 2 "$(call Edit "$T/proj/src/tracked.sh")" "line 5: '## Reuse' holds 10 characters of real content, under 20"

# Bug: ## Reuse inside a fence, a list item's fence, a blockquote, an HTML comment, or with extra words on the heading
# line was accepted as a valid heading.
plan "${FULL[@]:0:4}" '```' '## Reuse' 'Reuse hook_edit_paths in conveyor/guards/lib/edit-payload.sh.' '```' "${FULL[@]:6}"
check "## Reuse inside a code fence is no heading" 2 "$(call Edit "$T/proj/src/tracked.sh")" "no '## Reuse' heading"
plan "${FULL[@]:0:4}" '- ```' '  ## Reuse' '  Reuse hook_edit_paths in conveyor/guards/lib/edit-payload.sh.' '  ```' "${FULL[@]:6}"
check "## Reuse inside a list item code fence is no heading" 2 "$(call Edit "$T/proj/src/tracked.sh")" "no '## Reuse' heading"
plan "${FULL[@]:0:4}" '> ## Reuse' '> Reuse hook_edit_paths in conveyor/guards/lib/edit-payload.sh.' "${FULL[@]:6}"
check "## Reuse inside a blockquote is no heading" 2 "$(call Edit "$T/proj/src/tracked.sh")" "no '## Reuse' heading"
plan '<!--' "${FULL[@]}" '-->'
check "plan inside an HTML comment is refused naming its line" 2 "$(call Edit "$T/proj/src/tracked.sh")" "cannot be read: line 1:" "HTML"
plan "${FULL[@]:0:4}" '## Reuse existing helpers' 'Reuse hook_edit_paths in conveyor/guards/lib/edit-payload.sh.' "${FULL[@]:6}"
check "## Reuse with extra words on heading line is no match" 2 "$(call Edit "$T/proj/src/tracked.sh")" "no '## Reuse' heading"

# Bug: missing or short Cause/Invariants/Tests still failed to block alongside a full ## Reuse.
plan '## Cause' 'The reader drops the last line of the file.' '## Reuse' 'Reuse hook_edit_paths in conveyor/guards/lib/edit-payload.sh.' \
  '## Tests' 'A file with no newline at its end keeps its last line.'
check "missing ## Invariants is still refused when ## Reuse is present" 2 "$(call Edit "$T/proj/src/tracked.sh")" "no '## Invariants' heading"
plan '## Cause' 'TODO' '## Design' 'Read the file to its end, then split.' "${FULL[@]:2}"
check "stub Cause is refused even beside a full Design and Reuse" 2 "$(call Edit "$T/proj/src/tracked.sh")" "'## Cause' holds 0"

# Bug: a valid 4-section plan (including Design, numbered/colon forms, Write/Edit/MultiEdit) was wrongly refused.
plan "${FULL[@]}"
check "full 4-section plan: Write passes" 0 "$(call Write "$T/proj/src/tracked.sh")"
check "full 4-section plan: Edit passes" 0 "$(call Edit "$T/proj/src/new.sh")"
check "full 4-section plan: MultiEdit passes" 0 "$(call MultiEdit "$T/proj/src/tracked.sh")"
plan '## 1. Design:' 'Read the file to its end, then split cleanly.' '## 2. Invariants' 'Every line of the file is read once.' \
  '## 3. Reuse:' 'Reuse hook_edit_paths in conveyor/guards/lib/edit-payload.sh.' '## 4. Tests:' 'A file with no newline at its end keeps its last line.'
check "full 4-section plan with Design, numbers, and colons passes" 0 "$(call Edit "$T/proj/src/tracked.sh")"

# Bug: symlink to a valid plan outside briefs, or a symlink swapped after open, bypassed the folder check.
printf '%s\n' "${FULL[@]}" > "$T/elsewhere/plan" && rm "$T/briefs/plan" && ln -s "$T/elsewhere/plan" "$T/briefs/plan"
check "plan symlink outside briefs is refused" 2 "$(call Edit "$T/proj/src/tracked.sh")" "is a link"
check "Write through a plan symlink to an outside file passes" 0 "$(call Write "$T/briefs/plan")"
printf '%s\n' "[() { if { true <&3; } 2>/dev/null && builtin [ -L $(printf %q "$T/briefs/plan") ]; then" \
  "rm $(printf %q "$T/briefs/plan") && printf '## Cause\nTODO\n' > $(printf %q "$T/briefs/plan"); fi; builtin [ \"\$@\"; }" > "$T/swap.bash"
BASH_ENV=$T/swap.bash check "plan symlink swapped for a file after open is refused" 2 "$(call Edit "$T/proj/src/tracked.sh")" "changed after it was opened"
[ ! -L "$T/briefs/plan" ] || { FAIL=$((FAIL + 1)); echo "FAIL post-open swap case did not swap the symlink"; }

# Bug: malformed payloads or unset CONVEYOR_BRIEFS passed fail-open instead of fail-closed.
rm "$T/briefs/plan" && plan "${FULL[@]}"
check "non-JSON payload is refused" 2 'not json' "read no JSON object"
check "JSON array payload is refused" 2 '[{"tool_input":{"file_path":"/x"}}]' "read no JSON object"
check "payload with no file_path is refused" 2 '{"tool_name":"Write","tool_input":{"content":"1"}}' "read no JSON object"
check "two JSON objects in one payload are refused" 2 "$(call Edit "$T/proj/src/tracked.sh")$(call Edit "$T/proj/src/new.sh")" "read no JSON object"
check "MultiEdit with non-string edit file_path is refused" 2 "$(jq -cn --arg p "$T/proj/src/tracked.sh" '{tool_name: "MultiEdit", tool_input: {file_path: $p, edits: [{file_path: 7, old_string: "a", new_string: "b"}]}}')" "read no JSON object"
CONVEYOR_BRIEFS='' check "unset CONVEYOR_BRIEFS is refused" 2 "$(call Edit "$T/proj/src/tracked.sh")" "CONVEYOR_BRIEFS is not set"

echo; echo "$PASS passed, $FAIL failed"; [ "$FAIL" -eq 0 ]

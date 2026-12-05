#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Bug it catches: with CONVEYOR_PLAN_REQUIRED=1 a card session edited files before it wrote its design plan, or with a
# plan of empty or stub sections (a long TODO line, headings in an HTML comment or a list item's code fence), or got
# round the gate by a link out of the briefs folder (the plan is checked only after it is opened), an edit that names
# another file of its own, or a payload of another shape; or the gate deadlocked a session that had to write its plan
# or ask the owner (.conveyor/decision.json); or it refused a session that did not ask for a plan. Each case names the payload and the plan it gave the hook.
set -u
HOOK=$(cd "$(dirname "$0")/.." && pwd)/plan-before-edit.sh
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export HOME=$T/home CLAUDE_PROJECT_DIR=$T/proj CONVEYOR_BRIEFS=$T/briefs
mkdir -p "$HOME" "$T/briefs" "$T/out" "$T/proj/.conveyor" "$T/proj/src"
git -C "$T/proj" init -q && echo a > "$T/proj/src/tracked.sh" && git -C "$T/proj" add src/tracked.sh
PASS=0 FAIL=0
# check <what> <expected exit> <payload> [<text the refusal must hold> ...]: the hook's exit on <payload> with the plan
# as it is now, and each text in what it printed; a failure names the payload, the plan and what the hook printed.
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
FULL=('## Cause' 'The reader drops the last line of the file.' '## Invariants' 'Every line of the file is read once.'
  '## Tests' 'A file with no newline at its end keeps its last line.')

# Inactive: a session that asked for no plan is never refused, even with no plan file.
unset CONVEYOR_PLAN_REQUIRED
check "unset: a Write of a tracked file passes with no plan" 0 "$(call Write "$T/proj/src/tracked.sh")"
export CONVEYOR_PLAN_REQUIRED=0
check "0: a Write of a tracked file passes with no plan" 0 "$(call Write "$T/proj/src/tracked.sh")"
export CONVEYOR_PLAN_REQUIRED=yes
check "a value other than 0 or 1 is refused, naming it" 2 "$(call Write "$T/proj/src/tracked.sh")" "'yes'"
export CONVEYOR_PLAN_REQUIRED=1

# Before the plan: every file tool on every other path is refused; the plan and the decision file pass.
check "no plan: a Write of a tracked file is refused" 2 "$(call Write "$T/proj/src/tracked.sh")" "no plan yet"
check "no plan: an Edit of an untracked file is refused" 2 "$(call Edit "$T/proj/src/new.sh")"
check "no plan: a MultiEdit is refused" 2 "$(call MultiEdit "$T/proj/src/tracked.sh")"
check "no plan: a Write outside the project is refused" 2 "$(call Write "$T/out/notes.md")"
check "no plan: a Write of the plan itself passes" 0 "$(call Write "$T/briefs/plan")"
check "no plan: a Write of the plan by a path with .. passes" 0 "$(call Write "$T/briefs/../briefs/plan")"
mkdir -p "$T/elsewhere" && ln -s "$T/elsewhere" "$T/briefs/out"
check "no plan: a Write through a link out of the briefs folder is not the plan" 2 "$(call Write "$T/briefs/out/plan")"
check "no plan: a Write of the card's decision file passes" 0 "$(call Write "$T/proj/.conveyor/decision.json")"
check "no plan: the decision file named relative to the project passes" 0 "$(call Write .conveyor/decision.json)"
# $() strips a path's trailing newline: a guard that compared the stripped path let a Write of another file through.
check "no plan: the decision file's path with a trailing newline is refused" 2 "$(call Write "$T/proj/.conveyor/decision.json"$'\n')" "no plan yet"
check "no plan: the plan's path with a trailing newline is refused" 2 "$(call Write "$T/briefs/plan"$'\n')" "no plan yet"
check "no plan: a decision.json in another folder is refused" 2 "$(call Write "$T/proj/src/.conveyor/decision.json")"
check "no plan: another file of .conveyor/ is refused" 2 "$(call Write "$T/proj/.conveyor/pack.json")"
# A reader of only the call's own path would let an edit that names another file of its own through with the plan's path.
check "no plan: a MultiEdit of the plan whose edit names another file is refused" 2 "$(jq -cn --arg p "$T/briefs/plan" --arg o "$T/proj/src/tracked.sh" \
  '{tool_name: "MultiEdit", tool_input: {file_path: $p, edits: [{file_path: $o, old_string: "a", new_string: "b"}]}}')" "$T/proj/src/tracked.sh may not be written"

# Placeholders and stubs: each required section needs 20 characters of real content. A line that starts with TODO is
# a placeholder however long it is (the 34 characters of the Cause line here would pass as real content).
plan '## Cause' 'TODO: describe the implementation here' '## Invariants' '- TBD' '## Tests' '...' '[list the tests]'
check "placeholder sections are refused, naming each heading's line" 2 "$(call Edit "$T/proj/src/tracked.sh")" \
  "line 1: '## Cause' holds 0" "line 3: '## Invariants' holds 0" "line 5: '## Tests' holds 0"
# Emphasis marks round the placeholder word made each stub count as content: bold before it (38 characters), and an
# underscore after it, which the word-boundary check took for part of the word (`__TODO__`, `_TODO_`).
plan '## Cause' '**TODO**: describe the implementation here' '## Invariants' '__TODO__: describe the implementation here' \
  '## Tests' '_TODO_ list each test of the change here'
check "TODO in bold or underscore emphasis is refused in each section" 2 "$(call Edit "$T/proj/src/tracked.sh")" \
  "line 1: '## Cause' holds 0" "line 3: '## Invariants' holds 0" "line 5: '## Tests' holds 0"
# GitHub shows no heading inside an HTML comment, so a plan whose sections are all in one is no plan.
plan '<!--' "${FULL[@]}" '-->'
check "a plan in an HTML comment is refused, naming its line" 2 "$(call Edit "$T/proj/src/tracked.sh")" "cannot be read: line 1:" "HTML"
# A fence after a list marker opens a code block too: its heading is code, not a section.
plan "${FULL[@]:0:4}" '- ```' '  ## Tests' '  A file with no newline at its end keeps its last line.' '  ```'
check "a Tests heading inside a list item's code fence is no heading" 2 "$(call Edit "$T/proj/src/tracked.sh")" "no '## Tests' heading"
plan '## Cause' 'fix it' '## Invariants' 'Every line of the file is read once.' '## Tests' 'A file with no newline keeps it.'
check "a section under 20 characters is refused" 2 "$(call Edit "$T/proj/src/tracked.sh")" "'## Cause' holds 5 characters"
plan '## Cause' 'The reader drops the last line of the file.' '## Tests' 'A file with no newline at its end keeps its last line.'
check "a plan with no Invariants section is refused" 2 "$(call Edit "$T/proj/src/tracked.sh")" "no '## Invariants' heading"
plan "${FULL[@]:0:4}" '```' '## Tests' 'A file with no newline at its end keeps its last line.' '```'
check "a Tests heading inside a code fence is no heading" 2 "$(call Edit "$T/proj/src/tracked.sh")" "no '## Tests' heading"
plan "${FULL[@]:0:4}" '> ## Tests' '> A file with no newline at its end keeps its last line.'
check "a Tests heading inside a quote is no heading" 2 "$(call Edit "$T/proj/src/tracked.sh")" "no '## Tests' heading"
plan "${FULL[@]}" '## Tests' 'TODO'
check "a required heading twice is refused, naming both lines" 2 "$(call Edit "$T/proj/src/tracked.sh")" "line 7: a second '## Tests' heading (the first is on line 5)"
plan '## Cause' 'TODO' '## Design' 'Read the file to its end, then split.' "${FULL[@]:2}"
check "a stub Cause is refused even beside a full Design" 2 "$(call Edit "$T/proj/src/tracked.sh")" "'## Cause' holds 0"

# After the plan: the same calls pass.
plan "${FULL[@]}"
check "full plan: a Write of a tracked file passes" 0 "$(call Write "$T/proj/src/tracked.sh")"
check "full plan: an Edit of an untracked file passes" 0 "$(call Edit "$T/proj/src/new.sh")"
check "full plan: a MultiEdit passes" 0 "$(call MultiEdit "$T/proj/src/tracked.sh")"
plan '## Design' 'Read the file to its end, then split.' "${FULL[@]:2}"
check "a Design section stands for Cause" 0 "$(call Edit "$T/proj/src/tracked.sh")"
# The exact-heading regex refused `## Cause:` and `## 1. Design`, natural forms of the same headings, and cost a turn.
plan '## Cause:' 'The reader drops the last line of the file.' '## 2. Invariants' 'Every line of the file is read once.' \
  '## 3. Tests:' 'A file with no newline at its end keeps its last line.'
check "headings with a trailing colon or a leading number pass" 0 "$(call Edit "$T/proj/src/tracked.sh")"
plan '## 1. Design' 'fix it' "${FULL[@]:2}"
check "a numbered heading still needs 20 characters" 2 "$(call Edit "$T/proj/src/tracked.sh")" "line 1: '## Design' holds 5 characters"
plan "${FULL[@]}" '## 4. Tests:' 'A second list of the tests for the same change.'
check "a numbered heading with a colon is a second of the same name" 2 "$(call Edit "$T/proj/src/tracked.sh")" "line 7: a second '## Tests' heading (the first is on line 5)"

# Links out of the briefs folder and payloads of another shape: refused.
printf '%s\n' "${FULL[@]}" > "$T/elsewhere/plan" && rm "$T/briefs/plan" && ln -s "$T/elsewhere/plan" "$T/briefs/plan"
check "a plan that is a link out of the briefs folder is refused" 2 "$(call Edit "$T/proj/src/tracked.sh")" "is a link"
check "a Write of the plan path while it is a link out is refused" 2 "$(call Write "$T/briefs/plan")"
# A link swapped for a stub plan between the hook's open and its checks: the link-and-path checks then see a plain
# file, so only the check of the opened descriptor (p_fdis) stops the hook from reading the full plan out of the
# briefs folder. BASH_ENV puts a `[` in the hook's own shell that makes the swap at the first test once descriptor 3
# (the plan) is open: no sleep or race, the real hook reaches its weak point and goes on.
printf '%s\n' "[() { if { true <&3; } 2>/dev/null && builtin [ -L $(printf %q "$T/briefs/plan") ]; then" \
  "rm $(printf %q "$T/briefs/plan") && printf '## Cause\nTODO\n' > $(printf %q "$T/briefs/plan"); fi; builtin [ \"\$@\"; }" > "$T/swap.bash"
BASH_ENV=$T/swap.bash check "a plan link swapped for a file after the open is refused" 2 "$(call Edit "$T/proj/src/tracked.sh")" "changed after it was opened"
# With no swap the case above would pass on the static-link check alone and prove nothing.
[ ! -L "$T/briefs/plan" ] || { FAIL=$((FAIL + 1)); echo "FAIL the swap case did not swap the plan link, so its result proves nothing"; }
rm "$T/briefs/plan" && plan "${FULL[@]}"
check "a call that is not JSON is refused" 2 'not json' "read no JSON object"
check "a JSON array is refused" 2 '[{"tool_input":{"file_path":"/x"}}]' "read no JSON object"
check "a call with no file_path is refused" 2 '{"tool_name":"Write","tool_input":{"content":"1"}}' "read no JSON object"
check "a file_path that is not a string is refused" 2 '{"tool_name":"Write","tool_input":{"file_path":["/x"],"content":"1"}}'
check "two calls in one payload are refused" 2 "$(call Edit "$T/proj/src/tracked.sh")$(call Edit "$T/proj/src/new.sh")" "read no JSON object"
check "an edit whose own file_path is not a string is refused" 2 "$(jq -cn --arg p "$T/proj/src/tracked.sh" '{tool_name: "MultiEdit", tool_input: {file_path: $p, edits: [{file_path: 7, old_string: "a", new_string: "b"}]}}')" "read no JSON object"
check "an edits that is not an array is refused" 2 "$(jq -cn --arg p "$T/proj/src/tracked.sh" '{tool_name: "MultiEdit", tool_input: {file_path: $p, edits: {old_string: "a"}}}')"
CONVEYOR_BRIEFS='' check "no CONVEYOR_BRIEFS is refused" 2 "$(call Edit "$T/proj/src/tracked.sh")" "CONVEYOR_BRIEFS is not set"
echo; echo "$PASS passed, $FAIL failed"; [ "$FAIL" -eq 0 ]

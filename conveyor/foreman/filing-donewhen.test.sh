#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# The Foreman refuses an issue with no `## Done when` section that holds a `- <text>` bullet: its filing hook
# (foreman.sh filing, filing-donewhen.sh issue_no_donewhen, after issue_no_benefit) and its filing ask (foreman/lib.sh
# ask: `card`, `testissue` and each body of `parts <parent> --new` and of `planissues`, issueform after benefit_line).
# Bug caught: only gh_write asked for the section, after the Foreman's issue had passed every check of its own, so a
# Foreman's `gh issue create` or `ask <project> card` with a Cause, a Benefit line and no Done-when items got no word
# from the hook or the ask, and a card built from it had no item a test could show.
set -uo pipefail
SRC=$(cd "$(dirname "$0")" && pwd -P)
B=$(mktemp -d) || exit 1
trap 'rm -rf "$B"' EXIT
cd "$B" || exit 1
unset CONVEYOR_FOREMAN CONVEYOR_FOREMAN_DIR CONVEYOR_FOREMAN_ASK CONVEYOR_LANE CONVEYOR_MAIN CONVEYOR_MACHINE_ID CLAUDE_PROJECT_DIR
fail() { echo "FAIL [$CASE]: $*" >&2; exit 1; }
# case_ <name>: a project alpha (its main checkout M) and a host file naming it, with no ssh host.
case_() {
  T=$B/$1 M=$B/$1/alpha CASE=$1
  export XDG_CONFIG_HOME=$T/config HOME=$T/home CONVEYOR_FOREMAN_DIR=$T/fd CONVEYOR_MAIN=$M
  mkdir -p "$XDG_CONFIG_HOME/conveyor" "$HOME" "$T/fd" && git init -q "$M" \
    && jq -n --arg m "$M" '{records: [{repo: "alpha", main: $m}]}' > "$XDG_CONFIG_HOME/conveyor/host.json" || fail "the fixture was not made"
}
WHY='Not run: each issue you file needs one "## Done when" section'
# hook <command>: foreman.sh filing's output for the command as the Foreman's PreToolUse hook sees it in M. The record
# asks (control) go to the tests' seam, which answers that new issues start in the queue.
. "$SRC/tests/hookout-helper.sh"
# The session's transcript is empty: it opened no plan, so the plan gate (filing_plan.py) lets each filing through.
: > "$B/transcript.jsonl"
hook() {
  jq -cn --arg c "$1" --arg t "$B/transcript.jsonl" '{session_id: "s1", tool_use_id: "x", hook_event_name: "PreToolUse", transcript_path: $t, tool_input: {command: $c}}' \
    | hook_stdout "$M" env CONVEYOR_FOREMAN=1 CONVEYOR_FOREMAN_ASK="case \$CONVEYOR_CMD in control) echo '{\"start\":\"queue\"}' ;; 'plugin-issue --judge') echo 'project: it is about the project code' ;; esac" bash "$SRC/foreman.sh" filing
}
nodonewhen() { # <command>: the hook refuses it with the Done-when refusal
  out=$(hook "$1")
  jq -e --arg w "$WHY" '.hookSpecificOutput.permissionDecision == "deny" and (.hookSpecificOutput.permissionDecisionReason | startswith($w))' <<<"$out" >/dev/null \
    || fail "an issue with no Done-when section was not refused for it; command: $1; body: $(cat "$M/body.md" 2>&1); output: $out"
}
filed() { out=$(hook "$1"); [ -z "$out" ] || fail "an issue with a Done-when section was refused; command: $1; body: $(cat "$M/body.md" 2>&1); output: $out"; }
# bodyfile <text>: the body file body.md in M holds the text.
bodyfile() { printf '%s\n' "$1" > "$M/body.md" || fail "the body file was not written"; }

# The hook reads the body file gh files, and each odd shape of the section in it is refused: no section, a heading with
# no bullet, a bullet after the next heading, a bullet with no text, a section only in a fenced block, a `###` heading,
# a heading in prose or indented four columns, two headings (a fenced one before the real one too); a good body passes.
t_hook() {
case_ hook
local c='gh issue create --title x --body-file body.md' b
bodyfile $'## Cause\nThe cache is stale.\nBenefit: the form works.'
nodonewhen "$c"
bodyfile $'## Cause\nThe cache is stale.\nBenefit: the form works.\n## Done when\n- The form saves.'
filed "$c"
for b in $'Benefit: a row.\n## Done when\nThe row shows.' $'Benefit: a row.\n## Done when\n## Notes\n- The row shows.' \
  $'Benefit: a row.\n## Done when\n- ' $'Benefit: a row.\n```\n## Done when\n- The row shows.\n```' \
  $'Benefit: a row.\n### Done when\n- The row shows.' $'Benefit: a row.\nSee "## Done when\n- The row shows.' \
  $'Benefit: a row.\n    ## Done when\n- The row shows.' $'Benefit: a row.\n## Done when\n## Done when\n- The row shows.' \
  $'Benefit: a row.\n```\n## Done when\n```\n## Done when\n- The row shows.'; do
  bodyfile "$b"; nodonewhen "$c"
done
# Bug caught: the hook took a bullet that starts with a quote for no text, though a quote in a body file ends nothing.
bodyfile $'Benefit: a row.\n## Done when\n- "Save" shows the new row.'
filed "$c"
# The section at the start of the body passes, in any letter case.
bodyfile $'## done when\n- The row shows.\nBenefit: a row.'
filed "$c"
}

# The body word of `ask <project> testissue` is checked as a body file is.
t_testissue() {
case_ testissue
nodonewhen "foreman.sh ask alpha testissue conveyor/x.test.sh 'Speed up tests' 'Benefit: 12 CPU s less a run.
## Cause
The suite runs twice.'"
filed "foreman.sh ask alpha testissue conveyor/x.test.sh 'Speed up tests' '## Done when
- The run is 12 CPU s faster.
Benefit: 12 CPU s less a run.
## Cause
The suite runs twice.'"
}

# askd <ask arguments>: foreman/lib.sh ask alpha M <arguments> with the real ask (no seam), where M's engine is a stub
# that notes each run in $T/ran. Sets rc and err (its stderr).
askd() {
  rm -f "$T/ran"
  err=$( (unset CONVEYOR_FOREMAN_ASK; . "$SRC/lib.sh" && ASK_LIMIT=20 GHWAIT=0 ask alpha "$M" "$@" > /dev/null) 2>&1); rc=$?
}
t_ask() {
case_ ask
# stub: the main checkout's engine (engine_at runs a pack with no plugin key on its own conveyor/conveyor.sh) notes
# that it was asked to file, so a refused ask is seen to file nothing; it is not gh, the ask is what is under test.
mkdir -p "$M/.conveyor" "$M/conveyor" && echo '{}' > "$M/.conveyor/project.json" \
  && printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$1" >> %q\necho https://github.com/example/alpha/issues/5\n[ "$1" != planissues ]\n' "$T/ran" > "$M/conveyor/conveyor.sh" \
  || fail "the stub engine was not made"
local no=$'Make it so.\nBenefit: the owner asked for the row.\n## Cause\nNo row exists.' yes
yes=$no$'\n## Done when\n- The row shows.'
askd card "Add a Rules row" "$no"
[ "$rc" = 2 ] && [[ $err == *"$WHY"* ]] && [ ! -e "$T/ran" ] \
  || fail "ask alpha card 'Add a Rules row' with no Done-when section did not end 2 with the refusal and nothing filed (exit $rc): $err $(cat "$T/ran" 2>&1)"
askd card "Add a Rules row" "$yes"
[ "$rc" = 0 ] && [ "$(cat "$T/ran" 2>&1)" = card ] || fail "ask alpha card 'Add a Rules row' with a Done-when section was not filed (exit $rc): $err $(cat "$T/ran" 2>&1)"
askd card "Add a Rules row" "$no"$'\n```\n## Done when\n- The row shows.\n```'
[ "$rc" = 2 ] && [ ! -e "$T/ran" ] || fail "ask alpha card with its Done-when section only in a fenced block was filed (exit $rc): $err"
askd testissue conveyor/x.test.sh "Speed up tests" "$no"
[ "$rc" = 2 ] && [[ $err == *"$WHY"* ]] && [ ! -e "$T/ran" ] \
  || fail "ask alpha testissue conveyor/x.test.sh with no Done-when section did not end 2 with nothing filed (exit $rc): $err"
askd parts 7 --new "Part one" "$yes" "Part two" "$no" "Part three" "$yes"
[ "$rc" = 2 ] && [[ $err == *"part 2: $WHY"* ]] && [ ! -e "$T/ran" ] \
  || fail "ask alpha parts 7 --new, part two with no Done-when section, did not end 2 naming part 2 with nothing filed (exit $rc): $err"
# A plan's issues (planissues). Bug caught: the ask ran planissues as any other command, so a body with no Done-when
# section or no Benefit line went to the engine, and a filing that failed after its first issue gave no word that it
# must not be filed again (the stub engine ends 1 after the link of a planissues).
askd planissues plan.md "Issue one" "$yes" "Issue two" "$no"
[ "$rc" = 2 ] && [[ $err == *"issue 2: $WHY"* ]] && [ ! -e "$T/ran" ] \
  || fail "ask alpha planissues plan.md, issue two with no Done-when section, did not end 2 naming issue 2 with nothing filed (exit $rc): $err"
askd planissues plan.md "Issue one" "${yes/Benefit: the owner asked for the row./}"
[ "$rc" = 2 ] && [[ $err == *'the body has no line "Benefit: '* ]] && [ ! -e "$T/ran" ] \
  || fail "ask alpha planissues plan.md, a body with no Benefit line, did not end 2 with nothing filed (exit $rc): $err"
askd planissues plan.md "Issue one" "$yes"
[ "$rc" = 1 ] && [[ $err == *"the plan's filing ended 1 after it filed #5: do not file those again"* ]] \
  || fail "ask alpha planissues plan.md that ended 1 after it filed #5 did not say so (exit $rc): $err"
}

# Bug caught (review F3 of the Python port): no test ran filing-donewhen.sh itself, as the hook imports its module in
# process, so a broken command-line entry (the wrapper or main()) passed each case above. One CLI smoke case: the
# process start is what is under test; a body with no section ends 1 with the refusal, a good body 0 with no word.
t_cli() {
CASE=cli
local out rc
out=$(printf '## Cause\nThe cache is stale.\nBenefit: the form works.\n' | bash "$SRC/filing-donewhen.sh"); rc=$?
[ "$rc" = 1 ] && [[ $out == "$WHY"* ]] || fail "filing-donewhen.sh < a body with no Done-when section did not end 1 with the refusal (exit $rc): $out"
out=$(printf '## Cause\nThe cache is stale.\nBenefit: the form works.\n## Done when\n- The form saves.\n' | bash "$SRC/filing-donewhen.sh"); rc=$?
[ "$rc" = 0 ] && [ -z "$out" ] || fail "filing-donewhen.sh < a body with a Done-when bullet did not end 0 with no word (exit $rc): $out"
}

cases=(hook testissue ask cli)
SEL=${CONVEYOR_SHELL_TEST_CASE:-${cases[*]}}; SEL=${SEL//,/ }
for c in $SEL; do case " ${cases[*]} " in *" $c "*) ;; *) echo "unknown case $c" >&2; exit 2 ;; esac; done
read -ra cases <<<"$SEL"
for c in "${cases[@]}"; do (t_"$c" && : > "$B/$c.passed") > "$B/$c.out" 2>&1 & done
wait
. "$SRC/tests/casesreport-helper.sh"
casesreport "$B" '' "${cases[@]}" || exit 1
echo "ok [filing-donewhen]"

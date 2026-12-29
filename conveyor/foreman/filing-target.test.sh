#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# The filing hooks (foreman.sh filing and filed) touch only the record of the project whose issue the command files.
# Bug (#1970): filing marked every record of the host file (control filing on, control start held) for any filing, so
# a filing in one project changed another project's start mode; filed then told the Foreman to undo the other
# project's mark by hand, and a refusal could name a record with an empty reason, "conveyor-belt ()".
set -uo pipefail
SRC=$(cd "$(dirname "$0")" && pwd -P)
B=$(mktemp -d) || exit 1
trap 'rm -rf "$B"' EXIT
cd "$B" || exit 1
unset CONVEYOR_LANE CONVEYOR_FOREMAN_DIR CONVEYOR_MAIN CONVEYOR_MACHINE_ID CLAUDE_PROJECT_DIR
# askstub: each record's control state, kept in $ST/<repo>.json ({start, filing}), as `conveyor.sh control` keeps it;
# every command is noted in $ST/calls, and one listed in $ST/fail ends with the status in $ST/rc (default 1) and
# prints nothing, as a host that does not answer does (124: stopped at the ask limit).
askstub() {
  local f=$ST/$CONVEYOR_REPO.json v
  echo "$CONVEYOR_REPO $CONVEYOR_CMD" >> "$ST/calls"
  ! grep -qxF -- "$CONVEYOR_REPO $CONVEYOR_CMD" "$ST/fail" 2>/dev/null || exit "$(cat "$ST/rc" 2>/dev/null || echo 1)"
  case $CONVEYOR_CMD in
    control) cat "$f" ;;
    'control filing '*) jq -c --arg v "${CONVEYOR_CMD#control filing }" '.filing = $v' "$f" > "$f.t" && mv "$f.t" "$f" && cat "$f" ;;
    'control start '*) v=${CONVEYOR_CMD#control start }
      jq -c --arg v "${v%% *}" --arg f "${v#* }" '.start = $v | if $f == "filed" then .filing = "off" else . end' "$f" > "$f.t" && mv "$f.t" "$f" && cat "$f" ;;
    'control adopt '*) echo "{\"held\":[${CONVEYOR_CMD#control adopt }]}" ;;
    # The judge of a filing in a host project (plugin-issue --judge, pylib/foreman/plugin_issue.py): the project's own.
    'plugin-issue --judge') echo 'project: it is about the project code' ;;
  esac
}
export -f askstub
fail() { echo "FAIL [$CASE]: $*" >&2; exit 1; }
# case_ <name>: a group of two projects, alpha and beta, each a main checkout whose origin is example/<name>, both
# starting new issues in the queue with no filing mark. The Foreman runs both hooks from alpha's main.
case_() {
  T=$B/$1 ST=$B/$1/st; export ST XDG_CONFIG_HOME=$T/config HOME=$T/home CONVEYOR_FOREMAN_DIR=$T/fd CONVEYOR_FOREMAN_ASK=askstub
  export CONVEYOR_FOREMAN=1
  local p
  mkdir -p "$XDG_CONFIG_HOME/conveyor" "$HOME" "$T/fd" "$ST" || fail "the fixture was not made"
  for p in alpha beta; do
    git init -q "$T/$p" && git -C "$T/$p" remote add origin "https://github.com/example/$p" && echo '{"start":"queue","filing":"off"}' > "$ST/$p.json" \
      || fail "the fixture was not made"
  done
  jq -n --arg a "$T/alpha" --arg b "$T/beta" '{records: [{repo: "alpha", main: $a}, {repo: "beta", main: $b}], foreman: {groups: [["alpha", "beta"]]}}' \
    > "$XDG_CONFIG_HOME/conveyor/host.json" && printf 'Benefit: the pane fits.\n## Done when\n- The pane fits the window.\n' > "$T/alpha/body.md" \
    || fail "the fixture was not made"
}
# hook <filing|filed> <command> [<issue link>]: runs that hook in alpha's main for the command, as Claude Code gives it.
. "$SRC/tests/hookout-helper.sh"
hook() {
  jq -cn --arg c "$2" --arg l "${3:-}" --arg d "$T/alpha" '{session_id: "s1", tool_use_id: "x", cwd: $d, hook_event_name: "PostToolUse",
      tool_input: {command: $c}, tool_response: {stdout: "\($l)\n", stderr: ""}}' | hook_stdout "$T/alpha" bash "$SRC/foreman.sh" "$1"
}

# A research lane refuses direct gh filings. Check the hold before simulating a successful command.
hold_alpha() {
  local out
  out=$(hook filing "$1") && [ -z "$out" ] || fail "filing in alpha was refused (command: $1): $out"
  [ "$(jq -r '.start + " " + .filing' "$ST/alpha.json")" = 'held on' ] || fail "alpha was not held and marked before the command ran (command: $1): $(cat "$ST/calls")"
}

# D1: an issue filed in alpha, from alpha's checkout with no -R, leaves beta's control record (start, filing) as it was,
# and beta gets no command at all; alpha is held while the command runs and set back after.
t_other() {
CASE=other; case_ other
local c='gh issue create --title example --body-file body.md' out before
before=$(cat "$ST/beta.json")
hold_alpha "$c"
out=$(hook filed "$c" https://github.com/example/alpha/issues/7)
[ "$(cat "$ST/beta.json")" = "$before" ] || fail "a filing in alpha changed beta's control record (command: $c): $(cat "$ST/beta.json"), was $before"
! grep -q '^beta ' "$ST/calls" || fail "a filing in alpha sent beta a command (command: $c): $(grep '^beta ' "$ST/calls")"
[ "$(jq -r '.start + " " + .filing' "$ST/alpha.json")" = 'queue off' ] || fail "alpha was not set back after the filing (command: $c): $(cat "$ST/alpha.json") $out"
}

# D1: an issue filed in beta with -R from alpha's checkout holds beta only: alpha's record is left as it was.
t_repoflag() {
CASE=repoflag; case_ repoflag
local c='gh issue create -R example/beta --title example --body-file body.md' out
out=$(hook filing "$c"); [ -z "$out" ] || fail "filing in beta was refused (command: $c): $out"
grep -qx 'beta control start held' "$ST/calls" || fail "beta was not held before the command ran (command: $c): $(cat "$ST/calls")"
hook filed "$c" https://github.com/example/beta/issues/8 > /dev/null
! grep -q '^alpha ' "$ST/calls" || fail "a filing in beta sent alpha a command (command: $c): $(grep '^alpha ' "$ST/calls")"
# A repository no record is for: no record builds its issues, so none is touched, and the command runs.
c='gh issue create -R example/gamma --title example --body-file body.md'; : > "$ST/calls"
out=$(hook filing "$c"); [ -z "$out" ] || fail "a filing in a repository with no record was refused (command: $c): $out"
[ ! -s "$ST/calls" ] || fail "a filing in a repository with no record sent a record a command (command: $c): $(cat "$ST/calls")"
}

# D1: a command that changes folder first (`cd ../beta && gh issue create ...`) is no plain filing command: it is
# refused, and no record gets a command. Bug: a cd that was not read marked alpha's record for an issue filed in beta.
t_cdfirst() {
CASE=cdfirst; case_ cdfirst
unset CONVEYOR_FOREMAN  # An ordinary session resolves the target before body checks.
local c='cd ../beta && gh issue create --title example --body-file body.md' out
out=$(hook filing "$c")
jq -e '.hookSpecificOutput.permissionDecision == "deny" and (.hookSpecificOutput.permissionDecisionReason | contains("could not be read (a command list (&&)"))' <<<"$out" >/dev/null \
  || fail "a filing after a cd was not refused naming the command list (command: $c): $out"
[ ! -s "$ST/calls" ] || fail "a refused filing sent a record a command (command: $c): $(cat "$ST/calls")"
}

# D1: a gh api post to an issues list is no gh issue create: it is refused, and no record gets a command. Bug: a gh
# api filing that was not read marked every record.
t_api() {
CASE=api; case_ api
unset CONVEYOR_FOREMAN
local c='gh api repos/example/beta/issues -f title=example -f body=example' out
out=$(hook filing "$c")
jq -e '.hookSpecificOutput.permissionDecision == "deny" and (.hookSpecificOutput.permissionDecisionReason | contains("not gh issue create (gh api"))' <<<"$out" >/dev/null \
  || fail "a gh api filing was not refused (command: $c): $out"
[ ! -s "$ST/calls" ] || fail "a refused filing sent a record a command (command: $c): $(cat "$ST/calls")"
}

# D1: a title that looks like a repository option is a title: the issue is filed in alpha, so alpha is held and beta
# gets no command. Bug: the reader passed over --title without its value and read "-Rexample/beta" as -R.
t_title() {
CASE=title; case_ title
local c
# The last command's body file is example/beta, in alpha.
mkdir -m 755 "$T/alpha/example" && cp "$T/alpha/body.md" "$T/alpha/example/beta" || fail "the body file example/beta was not made"
for c in 'gh issue create --title "-Rexample/beta" --body-file body.md' 'gh issue create --title --repo=example/beta --body-file body.md' \
  'gh issue create -t --repo --body-file example/beta'; do
  : > "$ST/calls"
  out=$(hook filing "$c"); [ -z "$out" ] || fail "the filing was refused (command: $c): $out"
  grep -qx 'alpha control start held' "$ST/calls" && ! grep -q '^beta ' "$ST/calls" \
    || fail "a title that looks like a repository option moved the hold to beta (command: $c): $(cat "$ST/calls")"
  hook filed "$c" https://github.com/example/alpha/issues/7 > /dev/null
done
}

# D1: a quoted `<<EOF` is text, not a here-document: the filing, in beta, holds beta alone. Bug: the reader took it for
# a here-document and did not read the filing.
t_quoted() {
CASE=quoted; case_ quoted
local c="gh issue create -R example/beta --title 'Use <<EOF' --body-file body.md" out
out=$(hook filing "$c"); [ -z "$out" ] || fail "the filing was refused (command: $c): $out"
grep -qx 'beta control start held' "$ST/calls" && ! grep -q '^alpha ' "$ST/calls" \
  || fail "a filing after a quoted <<EOF did not hold beta alone (command: $c): $(cat "$ST/calls")"
}

# D1: a command whose project cannot be read (its repository comes from a variable) could file in alpha or beta: in
# this group of two it is refused, saying what was not read, and no record gets a command. Bug: it marked every record.
t_unread() {
CASE=unread; case_ unread
unset CONVEYOR_FOREMAN
local c='gh issue create -R "$repo" --title example --body-file body.md' out r
out=$(hook filing "$c"); r=$(jq -r '.hookSpecificOutput.permissionDecisionReason // empty' <<<"$out")
[[ $r == *'could not be read (an expansion ($), in: gh issue create -R "$repo"'* ]] \
  || fail "a command whose project cannot be read was not refused with what was not read (command: $c): $out"
[ ! -s "$ST/calls" ] || fail "a refused filing sent a record a command (command: $c): $(cat "$ST/calls")"
}

# A filing with -R in a repository whose record has another name, while the build host does not answer, is refused.
# Bug: record shop-build for example/shop, with no checkout here and ssh down, was found by neither its repository nor
# its name, so the filing went on as one in no project, and its writer lib/no-writer.sh was never checked.
t_unreadhost() {
CASE=unreadhost; case_ unreadhost
local c='gh issue create -R example/shop --title example --body-file body.md' out r
mkdir -p "$T/bin" && printf '#!/bin/sh\nexit 255\n' > "$T/bin/ssh" && chmod +x "$T/bin/ssh" \
  && jq --arg s "$T/build/shop" '.ssh = "build" | .records += [{repo: "shop-build", main: $s}] | .foreman.groups = [["alpha", "beta", "shop-build"]]' \
    "$XDG_CONFIG_HOME/conveyor/host.json" > "$T/h" && mv "$T/h" "$XDG_CONFIG_HOME/conveyor/host.json" \
  && printf '## Data\n- decisions: written by lib/no-writer.sh:store_put\n' >> "$T/alpha/body.md" \
  || fail "the fixture was not made"
out=$(PATH=$T/bin:$PATH hook filing "$c"); r=$(jq -r '.hookSpecificOutput.permissionDecisionReason // empty' <<<"$out")
[[ $r == *'could not be read ('*'shop-build'* ]] \
  || fail "a filing whose record the build host could not read was not refused, naming that record (command: $c): $out"
[ ! -s "$ST/calls" ] || fail "a refused filing sent a record a command (command: $c): $(cat "$ST/calls")"
}

# A command whose project cannot be read is refused when the host file has one record too: that record is not always
# the project it files in. Bug: with beta as the only record, an issue filed to alpha with an expanded subcommand
# marked and held beta (a one-record fallback after filing_targets).
t_onerecord() {
CASE=onerecord; case_ onerecord
unset CONVEYOR_FOREMAN
local c='sub=create; gh issue --repo example/alpha "$sub" --title example' out
jq --arg b "$T/beta" '.records = [{repo: "beta", main: $b}] | .foreman.groups = [["beta"]]' "$XDG_CONFIG_HOME/conveyor/host.json" > "$T/h" \
  && mv "$T/h" "$XDG_CONFIG_HOME/conveyor/host.json" || fail "the fixture was not made"
out=$(hook filing "$c")
jq -e '.hookSpecificOutput.permissionDecision == "deny" and (.hookSpecificOutput.permissionDecisionReason | contains("could not be read ("))' <<<"$out" >/dev/null \
  || fail "a command whose project cannot be read was not denied with beta the only record (command: $c): $out"
[ ! -s "$ST/calls" ] || fail "a filing to alpha sent beta, the only record, a command (command: $c): $(cat "$ST/calls")"
}

# D2: a record command that fails and prints nothing (a host that does not answer) gives a refusal that names the
# record, its main and the reason, never an empty "()": first the mark, stopped at the ask limit (exit 124, which the
# refusal said was exit 1), then the read of the control record.
t_refusal() {
CASE=refusal; case_ refusal
local c='gh issue create --title example --body-file body.md' out r
echo 'alpha control filing on' > "$ST/fail"; echo 124 > "$ST/rc"
out=$(hook filing "$c"); r=$(jq -r '.hookSpecificOutput.permissionDecisionReason // empty' <<<"$out")
[[ $r == *"in alpha (record main $T/alpha: conveyor.sh control filing on printed nothing (exit 124))"* && $r != *'()'* ]] \
  || fail "a mark stopped at the ask limit was not refused with the record and its exit status (command: $c, alpha's filing on ending 124 silently): $out"
rm -f "$ST/rc"
echo 'alpha control' > "$ST/fail"
out=$(hook filing "$c"); r=$(jq -r '.hookSpecificOutput.permissionDecisionReason // empty' <<<"$out")
[[ $r == *"in alpha (record main $T/alpha: conveyor.sh control printed nothing (exit 1))"* && $r != *'()'* ]] \
  || fail "a failed read of the control record was not refused with the record and the reason (command: $c, alpha's control failing silently): $out"
}

# filed never asks the Foreman to change another project's start mode: beta, held by another filing whose set-back
# failed, stays listed for the next filing's end, and alpha's filing says to change nothing there.
t_leftother() {
CASE=leftother; case_ leftother
local c='gh issue create --title example --body-file body.md' out
mkdir -p "$XDG_CONFIG_HOME/conveyor/filing" && echo beta > "$XDG_CONFIG_HOME/conveyor/filing/held" && echo '{"start":"held","filing":"on"}' > "$ST/beta.json" \
  && echo 'beta control start queue filed' > "$ST/fail" || fail "the fixture was not made"
hold_alpha "$c"
out=$(hook filed "$c" https://github.com/example/alpha/issues/9)
[[ $out != *'The filing left'* && $out != *'conveyor.sh control start queue'* && $out == *'beta, which another filing set held'*'change nothing there'* ]] \
  || fail "filed in alpha asked the Foreman to change beta's start mode, or did not say to leave it (command: $c, beta's set-back failing): $out"
grep -qx beta "$XDG_CONFIG_HOME/conveyor/filing/held" || fail "beta was dropped from the list the next filing's end sets back: $(cat "$XDG_CONFIG_HOME/conveyor/filing/held")"
}

# filed asks the Foreman to set back by hand only this filing's record when it alone is left held, and names no other
# filing's. Bug caught: filed read filing-target.sh left's two lines by cutting at a line break, and with the second
# line empty (no other filing's record) the command's output had none, so alpha was told as another filing's too.
t_leftown() {
CASE=leftown; case_ leftown
local c='gh issue create --title example --body-file body.md' out
echo 'alpha control start queue filed' > "$ST/fail" || fail "the fixture was not made"
hold_alpha "$c"
out=$(hook filed "$c" https://github.com/example/alpha/issues/9)
[[ $out == *'The filing left alpha as it set them'* && $out != *'which another filing set held'* ]] \
  || fail "filed in alpha, alpha's set-back failing, did not ask to set back alpha alone (command: $c): $out"
}

# The record filing-target.sh targets gives for each shape of command, and "not read" for each it refuses, are read
# in-process against filing_target.py alone: conveyor/pylib/tests/foreman/test_filing_target.py.

cases=(other repoflag cdfirst api title quoted unread unreadhost onerecord refusal leftother leftown)
# The cases CONVEYOR_SHELL_TEST_CASE names (comma-separated), as the runner selects them; all of them with none set.
SEL=${CONVEYOR_SHELL_TEST_CASE:-${cases[*]}}; SEL=${SEL//,/ }
for c in $SEL; do case " ${cases[*]} " in *" $c "*) ;; *) echo "unknown case $c" >&2; exit 2 ;; esac; done
read -ra cases <<<"$SEL"
for c in "${cases[@]}"; do (t_"$c" && : > "$B/$c.passed") > "$B/$c.out" 2>&1 & done
wait
. "$SRC/tests/casesreport-helper.sh"
casesreport "$B" '' "${cases[@]}" || exit 1
echo "ok [filing-target]"

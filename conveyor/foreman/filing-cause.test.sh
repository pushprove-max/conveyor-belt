#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 240
# The Foreman's filing hook (foreman.sh filing: pylib/foreman/filing_cause.py decision) reads a filing command by an allowlist:
# one plain `gh issue create ... --body-file <path>` (or `-F <path>`), or `foreman.sh ask <project> testissue ...`,
# whose body then passes the checks (a fix issue's `## Cause`, `## Design` with `## What to build`, a `Benefit:` line,
# a `## Done when` bullet). Any other shape (a pipe, a command list, a here-document, a substitution, a redirection, an
# inline `--body`) is refused before the command runs, and the refusal names what it refused and the `--body-file` form.
# Bug caught: the hook parsed each shell shape by its own branch (heredocs, `$(cat <file>)` bodies, `cd` before the
# command, pipes into `--body-file -`), and each new shape a review found was one more branch; a shape no branch knew
# was read wrong, and an issue with no `## Cause` section got through.
set -uo pipefail
SRC=$(cd "$(dirname "$0")" && pwd -P)
B=$(mktemp -d) || exit 1
trap 'rm -rf "$B"' EXIT
cd "$B" || exit 1
unset CONVEYOR_FOREMAN CONVEYOR_FOREMAN_DIR CONVEYOR_FOREMAN_ASK CONVEYOR_LANE CONVEYOR_MAIN CONVEYOR_MACHINE_ID CLAUDE_PROJECT_DIR
# case_ <name>: a project alpha, a host file naming it, a temp folder (TMPDIR) and a folder outside both; every record
# command is noted in calls. alpha is a copy of the empty checkout made once below (ALPHA, by tpl_init, with no global
# git config), not a git init of its own.
case_() {
  T=$B/$1 M=$B/$1/alpha CASE=$1
  export XDG_CONFIG_HOME=$T/config HOME=$T/home CONVEYOR_FOREMAN_DIR=$T/fd CONVEYOR_MAIN=$M TMPDIR=$T/tmp
  # The judge of a filing in a host project (plugin-issue --judge, pylib/foreman/plugin_issue.py) answers that the issue is
  # the project's own.
  export CONVEYOR_FOREMAN_ASK="echo \"\$CONVEYOR_REPO \$CONVEYOR_CMD\" >> $T/calls; case \$CONVEYOR_CMD in control) echo '{\"start\":\"queue\"}' ;; 'plugin-issue --judge') echo 'project: it is about the project code' ;; esac"
  mkdir -p "$XDG_CONFIG_HOME/conveyor" "$HOME" "$T/fd" "$T/tmp" "$T/out" && cp -a "$ALPHA" "$M" \
    && jq -n --arg m "$M" '{records: [{repo: "alpha", main: $m}]}' > "$XDG_CONFIG_HOME/conveyor/host.json" || fail "the fixture was not made"
}
fail() { echo "FAIL [$CASE]: $*" >&2; exit 1; }
. "$SRC/tests/tplgit-helper.sh"; . "$SRC/tests/hookout-helper.sh"
ALPHA=$B/.alpha; tpl_init "$ALPHA" || { echo "FAIL: the checkout alpha was not made" >&2; exit 1; }
# A fix issue's body that passes every check.
GOOD='## What happens now
The pane shows no board.
## Cause
The file is never trimmed.
Benefit: the pane shows the board in the live case.
## Done when
- A test shows the board in the pane.'
# body <name> <text>: the text in the temp folder's file <name>; prints its path.
body() { printf '%s\n' "$2" > "$TMPDIR/$1" && printf '%s' "$TMPDIR/$1"; }
# hook <command>: foreman.sh filing's output for the command as the Foreman's PreToolUse hook sees it.
# The session's transcript is empty: it opened no plan, so the plan gate (filing_plan.py) lets each filing through.
: > "$B/transcript.jsonl"
hook() { jq -cn --arg c "$1" --arg t "$B/transcript.jsonl" '{session_id: "s1", tool_use_id: "x", hook_event_name: "PreToolUse", transcript_path: $t, tool_input: {command: $c}}' | hook_stdout "$M" env CONVEYOR_FOREMAN=1 bash "$SRC/foreman.sh" filing; }
# filed <command>: the hook lets the command through, with no word.
filed() { out=$(hook "$1"); [ -z "$out" ] || fail "a good filing command was refused; command: $1; output: $out"; }
# denied <command> <text>...: the hook denies the command with a reason that holds each text.
denied() {
  local c=$1 t; shift; out=$(hook "$c")
  jq -e '.hookSpecificOutput.permissionDecision == "deny"' <<<"$out" >/dev/null || fail "the command was not denied; command: $c; output: $out"
  for t; do
    jq -e --arg t "$t" '.hookSpecificOutput.permissionDecisionReason | contains($t)' <<<"$out" >/dev/null \
      || fail "the refusal does not say '$t'; command: $c; output: $out"
  done
}
# The canonical form each shape refusal names.
FORM="gh issue create --title '<title>' --body-file <path>"

# D1: a canonical command with a good body file passes, in each form of its option and path, and is marked in its record.
t_canon() {
case_ canon
local f; f=$(body good.md "$GOOD")
filed "gh issue create --title 'Fix it' --body-file $f"
filed "gh issue create -t \"Fix it\" -F $f -R example/alpha"
filed "gh issue create --title=Fix --body-file='$f'"
filed $'gh issue create \\\n  --title \'Fix it\' \\\n  --body-file '"$f"
# A title with a shell word in single quotes is text; a multibyte title is kept whole.
filed "gh issue create --title 'Fix \$(x) and \`y\`; a | b' --label debug --body-file $f"
filed "gh issue create --title 'Café fails' --body-file $f"
# A relative path is read from the folder the command runs in, the repository here, and a quoted one with a space.
printf '%s\n' "$GOOD" > "$M/my body.md" || fail "the body was not written"
filed "gh issue create --title 'Fix it' --body-file 'my body.md'"
# A body file saved with CRLF line ends, the last line's too. Bug caught: the read of the file took its last LF and
# left that CR, and the fence reader refused a good body for it.
filed "gh issue create --title 'Fix it' --body-file $(body crlf.md "${GOOD//$'\n'/$'\r\n'}"$'\r')"
grep -q 'alpha control filing on' "$T/calls" || fail "a good filing was let through without its record marked; calls: $(cat "$T/calls" 2>&1)"
}

# D1: the body file is checked by the shared checks: each missing part is refused with its own text, and a fenced
# heading is no heading. Bug caught: a check read the command text, not the body file it names.
t_body() {
case_ body
local nc=${GOOD/$'## Cause\nThe file is never trimmed.\n'/} feat='Benefit: x.
## Done when
- y.'
denied "gh issue create --title t --body-file $(body nc.md "$nc")" 'needs a "## Cause" section'
# Bug caught: an empty or placeholder ## Cause heading passed because only heading presence was checked.
denied "gh issue create --title t --body-file $(body ec.md "${GOOD/'The file is never trimmed.'/$''}")" \
  'needs a "## Cause" section' 'at least 20 characters'
denied "gh issue create --title t --body-file $(body tc.md "${GOOD/'The file is never trimmed.'/TODO: fill in later}")" \
  'needs a "## Cause" section' 'at least 20 characters'
# A `bug` label makes a fix issue, in each form of the option; a label that only holds bug, or a title, does not.
denied "gh issue create --title t --label bug --body-file $(body f1.md "$feat")" 'needs a "## Cause" section'
denied "gh issue create --title t -l 'docs, Bug' --body-file $(body f1.md "$feat")" 'needs a "## Cause" section'
denied "gh issue create --title t --label=bug --body-file $(body f1.md "$feat")" 'needs a "## Cause" section'
denied "gh issue create --title t --body-file $(body fence.md "${GOOD/'## Cause'/$'```\n## Cause\n```'}")" 'needs a "## Cause" section'
denied "gh issue create --title t --body-file $(body nd.md "$feat"$'\n## What to build\nA button.')" 'needs a "## Design" section'
# Bug caught: an empty or placeholder ## Design heading passed because only heading presence was checked.
denied "gh issue create --title t --body-file $(body ed.md "$feat"$'\n## What to build\nA button.\n## Design\n')" \
  'needs a "## Design" section' 'at least 20 characters'
denied "gh issue create --title t --body-file $(body td.md "$feat"$'\n## What to build\nA button.\n## Design\nTBD')" \
  'needs a "## Design" section' 'at least 20 characters'
denied "gh issue create --title t --body-file $(body nb.md "${GOOD/Benefit:/Gain:}")" 'needs a line "Benefit:'
denied "gh issue create --title t --body-file $(body nw.md "${GOOD%%## Done when*}")" '"## Done when" section'
# A body the fence reader cannot read is refused whole, naming the line. Bug caught: an HTML comment (GitHub shows
# nothing of it) held the "## Cause" heading, and the hook read it as the section; a CR (GitHub reads it as a line end)
# was read as part of its line.
denied "gh issue create --title t --body-file $(body html.md "${GOOD/'## Cause'/$'<!--\n## Cause'}")" \
  'cannot read this body (line 3: a line that starts an HTML block or comment (<!--)' 'Change that line'
denied "gh issue create --title t --body-file $(body cr.md "${GOOD/'no board.'/$'no\rboard.'}")" \
  'cannot read this body (line 2: a carriage return'
[ ! -s "$T/calls" ] || fail "a refused filing marked a record: $(cat "$T/calls")"
filed "gh issue create --title 'see --label bug' --label debug --body-file $(body f1.md "$feat")"
filed "gh issue create --title 'add button' --body-file $(body gd.md "$feat"$'\n## What to build\nA button.\n## Design\nKeep the button state in panel.json.')"
}

# Bug caught (review E1): a Done-when bullet `- <no-break space>` is text to both filing gates and no item to DONEWHEN,
# and a `### Notes` line with `- y` after it gave DONEWHEN the item `y` (with a fenced `## Example` before them,
# DONEWHEN's read ends at that line and gives no item), so the hook and gh_write's issueform passed a section with no
# item of its own. Both bodies are refused by both gates; a
# real bullet before `### Notes` still passes both.
# issueform's output is kept in form, not out: denied and filed set out to the hook's output (bash's dynamic scope),
# so an out of this case read the hook's output and its two issueform checks passed whatever issueform printed.
t_nbsp() {
case_ nbsp
local n nb=$'\xc2\xa0' i=0 form; local base=${GOOD%%- A test*}
for n in "- $nb"$'\n### Notes\n- y' "- $nb"$'\n```\n## Example\n```\n### Notes\n- y' $'- x\n### Notes\n- y'; do
  i=$((i + 1)); form=$(. "$SRC/../lib/issueform.sh" && issueform "$base$n")
  if [ "$i" -lt 3 ]; then
    denied "gh issue create --title t --body-file $(body nb$i.md "$base$n")" '"## Done when" section'
    [ -n "$form" ] || fail "lib/issueform.sh passed the body: $base$n"
  else
    filed "gh issue create --title t --body-file $(body nb$i.md "$base$n")"
    [ -z "$form" ] || fail "lib/issueform.sh refused the body: $base$n; output: $form"
  fi
done
}

# D1: a body file the hook cannot read is refused, naming why: no such file, a link out of the temp folder and the
# repository, and a file over the size limit. Bug caught: a body the hook could not read let the issue through.
t_unread() {
case_ unread
printf '%s\n' "$GOOD" > "$T/out/body.md" && ln -s "$T/out/body.md" "$TMPDIR/link.md" || fail "the link was not made"
denied "gh issue create --title t --body-file $TMPDIR/none.md" 'the body file was not read' 'none.md: no such file' "$FORM"
denied "gh issue create --title t --body-file $TMPDIR/link.md" 'outside the temp folder'
denied "gh issue create --title t --body-file $T/out/body.md" 'outside the temp folder'
head -c 262145 /dev/zero | tr '\0' x > "$TMPDIR/big.md" || fail "the big file was not made"
denied "gh issue create --title t --body-file $TMPDIR/big.md" 'over the limit of 262144 bytes'
[ ! -s "$T/calls" ] || fail "a refused filing marked a record: $(cat "$T/calls")"
}

# The repository the hook reads a body file in (CONVEYOR_MAIN, whatever folder the command runs in), the body reader's
# races (a link or a size that changes between the open and the read) and every shape the allowlist refuses are read
# in-process, against filing_cause.py's readers alone: conveyor/pylib/tests/foreman/test_filing_cause.py.

# D1: `foreman.sh ask <project> testissue` is read too: its body word is checked as a fix issue's. Any other testissue
# form is refused. Bug caught: a testissue with no Cause section was let through as no gh command.
t_testissue() {
case_ testissue
local nc=${GOOD/$'## Cause\nThe file is never trimmed.\n'/}
filed "bash $SRC/foreman.sh ask alpha testissue conveyor/x.test.sh 'Slow' '$GOOD'"
denied "foreman.sh ask alpha testissue conveyor/x.test.sh 'Slow' '$nc'" 'needs a "## Cause" section'
denied "conveyor.sh testissue conveyor/x.test.sh 'Slow' '$GOOD'" 'neither gh issue create nor foreman.sh ask' "$FORM"
denied "foreman.sh ask alpha testissue conveyor/x.test.sh 'Slow' \"\$(cat body.md)\"" 'a command substitution ($(...))' "$FORM"
}

# D2: each compound shell shape is refused through the hook, before any record is marked (fail-closed), naming the
# construct and the canonical form. One of each kind runs the hook; test_filing_cause.py reads every shape in the reader alone.
# Each row is the command, \x1f, then the construct the refusal names: a `|` in either is no separator.
t_compound() {
case_ compound
local f c w; f=$(body good.md "$GOOD")
while IFS= read -r -d '' c; do
  w=${c##*$'\x1f'} c=${c%$'\x1f'*}
  denied "$c" "$w" "$FORM"
done < <(printf '%s\x1f%s\0' \
  "cat $f | gh issue create --title t --body-file -" 'a pipe (|)' \
  "cd $TMPDIR && gh issue create --title t --body-file good.md" 'a command list (&&)' \
  "gh issue create --title t --body-file - <<'EOF'"$'\n'"$GOOD"$'\nEOF' 'a here-document (<<)' \
  "gh issue create --title t --body \"\$(cat $f)\"" 'a command substitution ($(...))' \
  "gh issue create --title t --body-file $f 2>&1" 'a redirection (>)')
[ ! -s "$T/calls" ] || fail "a refused shape marked a record: $(cat "$T/calls")"
}

# The hook runs the checks in its own process: its refusal when a check stops on an error is
# conveyor/pylib/tests/foreman/test_filing_reads.py InProcess.

# The fence cases of unfenced() are one corpus with the benefit hold's, run in-process against its reader,
# pylib/fences.py: conveyor/pylib/tests/test_fences.py.

# Bug caught: the empty checkout this file and foreman-session.test.sh make once (tpl_init), before any case sets its
# scratch HOME, read the build user's git config: its init.defaultBranch named the branch, its init.templateDir filled
# .git. Planted as ~/.gitconfig and $XDG_CONFIG_HOME/git/config, and as the GIT_CONFIG_GLOBAL the test step sets.
t_tplhome() {
CASE=tplhome; local h=$B/tplhome how
mkdir -p "$h/xdg/git" "$h/tpl" && : > "$h/tpl/host-marker" && git config -f "$h/.gitconfig" init.defaultBranch host-home \
  && git config -f "$h/xdg/git/config" init.templateDir "$h/tpl" && git config -f "$h/global.gitconfig" init.defaultBranch host-global \
  && git config -f "$h/global.gitconfig" init.templateDir "$h/tpl" || fail "the planted git config was not made"
for how in home global; do
  if [ "$how" = home ]; then (unset GIT_CONFIG_GLOBAL; HOME=$h XDG_CONFIG_HOME=$h/xdg tpl_init "$h/$how")
  else GIT_CONFIG_GLOBAL=$h/global.gitconfig tpl_init "$h/$how"; fi || fail "tpl_init failed under the planted $how config"
  [ ! -e "$h/$how/.git/host-marker" ] && ! grep -q host- "$h/$how/.git/HEAD" \
    || fail "tpl_init read the planted $how config (init.defaultBranch host-$how, init.templateDir $h/tpl): HEAD $(cat "$h/$how/.git/HEAD"), marker $(ls "$h/$how/.git/host-marker" 2>&1)"
done
}

cases=(canon body nbsp unread testissue compound tplhome)
SEL=${CONVEYOR_SHELL_TEST_CASE:-${cases[*]}}; SEL=${SEL//,/ }
for c in $SEL; do case " ${cases[*]} " in *" $c "*) ;; *) echo "unknown case $c" >&2; exit 2 ;; esac; done
read -ra cases <<<"$SEL"
for c in "${cases[@]}"; do (t_"$c" && : > "$B/$c.passed") > "$B/$c.out" 2>&1 & done
wait
. "$SRC/tests/casesreport-helper.sh"
casesreport "$B" '' "${cases[@]}" || exit 1
echo "ok [filing-cause]"

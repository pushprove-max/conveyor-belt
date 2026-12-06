#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 240
# The Foreman's filing hook (foreman.sh filing, filing-cause.sh: pylib/foreman/filing_cause.py) reads a filing command by an allowlist:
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
# A `bug` label makes a fix issue, in each form of the option; a label that only holds bug, or a title, does not.
denied "gh issue create --title t --label bug --body-file $(body f1.md "$feat")" 'needs a "## Cause" section'
denied "gh issue create --title t -l 'docs, Bug' --body-file $(body f1.md "$feat")" 'needs a "## Cause" section'
denied "gh issue create --title t --label=bug --body-file $(body f1.md "$feat")" 'needs a "## Cause" section'
denied "gh issue create --title t --body-file $(body fence.md "${GOOD/'## Cause'/$'```\n## Cause\n```'}")" 'needs a "## Cause" section'
denied "gh issue create --title t --body-file $(body nd.md "$feat"$'\n## What to build\nA button.')" 'needs a "## Design" section'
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

# The checks run in a process of their own (filing-cause.sh): one that ends other than 0 (checked) or 3 (no filing) made
# no check, so the hook refuses the command, naming the exit. Bug caught: a crash of the checks prints no refusal, and
# was read as an issue that passed every check. A python3 on PATH that ends 7 for the checks' module stands in for it.
t_broken() {
case_ broken
local f py; f=$(body good.md "$GOOD"); py=$(command -v python3) || fail "no python3"
mkdir -p "$T/bin" && printf '#!/usr/bin/env bash\ncase " $* " in *" pylib.foreman.filing_cause "*) exit 7 ;; esac\nexec %q "$@"\n' "$py" > "$T/bin/python3" \
  && chmod +x "$T/bin/python3" || fail "the python3 stand-in was not made"
PATH=$T/bin:$PATH denied "gh issue create --title 'Fix it' --body-file $f" 'the filing checks did not run (filing-cause.sh ended 7)'
[ ! -s "$T/calls" ] || fail "a filing whose checks did not run marked a record: $(cat "$T/calls")"
}

# The fence cases of unfenced() are one corpus with the benefit hold's, run in-process against its reader,
# pylib/fences.py: conveyor/pylib/tests/test_fences.py.

# The engine's selector and the project's both run this file for a change to filing_cause.py alone, the module the
# wrapper filing-cause.sh runs, which no test is named for: only its link (.conveyor/test-links.json) selects this file.
# Bug caught (#1293's follow-up): a card that changed filing-cause.sh ran its linked tests, but the list was cut to
# five (CARDLINKED): the cap left it out. Bug caught: a change to the module alone ran no test of the hook. The case stages a change to filing_cause.py in a copy of the files of this checkout
# that the list reads (below) and asks the engine for the card's list as its Test step does (testsel narrow, then testcap with CARDLINKED; neither runs a
# test): the list comes from the links, the name lookup and the cap together, which the link text alone does not show.
# It then asks the project's selector (.conveyor/test-changed.sh) for its list of the same change.
t_linked() {
CASE=linked
local root W=$B/linked R=$B/linked/r f=conveyor/pylib/foreman/filing_cause.py p t
root=$(cd "$SRC/../.." && pwd -P)
grep -q 'pylib\.foreman\.filing_cause' "$root/conveyor/foreman/filing-cause.sh" || fail "filing-cause.sh no longer runs $f: name the file that does here"
# The copy holds only the files the engine and the project's selector read for this change, not the whole checkout: a
# test run traces what each test file reads (.conveyor/test-changed.sh inputsof), and a whole copy named every file of
# the checkout an input, so a change to any file ran this one. A file the engine comes to read is added here; the
# error the list then gives names it. The test files of the name lookup are only listed, never read: each is an empty
# file of its name, so the copy reads none of them.
for p in conveyor/conveyor.sh conveyor/commands/{run,state-dir}.sh conveyor/lib/{control-defaults.json,code.awk} .conveyor/funcs.awk \
  conveyor/lib/{agy,archive,areas,attempts,benefit,bugproof,card,cardland,cardlanes,cardlist,claim,claudelast,contract}.sh \
  conveyor/lib/{control,donewhen,dwwhy,failat,fileeach,flaky,followups,fufile,fullcache,fulltest,ghlimit,gitkeep,grow}.sh \
  conveyor/lib/{heals,healsharmbatch,healslist,healspos,install,issueform,issues,lane,limitcut,lint,loadfactor,machine}.sh \
  conveyor/lib/{mainred,modelpick,needsask,nofsmonitor,pack,packread,partwait,paths,pick,portable,privmode,prompts,push,pushrun,records}.sh \
  conveyor/lib/{redfix,relfix,repeats,review,run,serena,session,slices,slots,speedproof,standing,suiterecord,survey,testaction}.sh \
  conveyor/lib/{testcache,testfiles,testgit,testlines,testlist,testmap,testrules,testrun,testtmpfs,trust,views}.sh \
  conveyor/jq/{agyread,codexread,linkslive,metrics,opencoderead,ranlines,sessionread,tryfold}.jq \
  conveyor/schema/pack.schema.json conveyor/unit/unit.sh package.json \
  conveyor/lib/{aliveshut,alreadyfix,blockrun,decision,declinedadd,dwgone,dwopen,excerpts,filerun,fulllimit,fullside,fullstop,fullyield,gonewt,healsrejudge,judgerun,lean,mockup}.sh \
  conveyor/lib/{mutate,outsidehold,pickplan,qsplit,setgone,skiptests,testcardact,testmaphand,tuningdocs,turns,waits,waittext,willcheck}.sh \
  conveyor/lib/{bugcase,cardgit,cardtrail,lintreport,patternscan,pitfalls,zerotests}.sh \
  conveyor/pylib/__init__.py conveyor/pylib/testsel/{__init__,__main__,readers,rerun,select}.py \
  conveyor/foreman/filing-cause.sh "$f" conveyor/pylib/fences.py \
  .conveyor/{engine-areas.json,project.json,test-links.json} \
  .conveyor/{lint-shell,no-browser-tests,no-records-split,test-changed,test-full,test-lint}.sh; do
  mkdir -p "$R/${p%/*}" && cp -p "$root/$p" "$R/$p" || fail "$p was not copied from the checkout"
done
for t in "$root"/conveyor/foreman/filing-cause*.test.sh; do : > "$R/${t#"$root/"}" || fail "${t#"$root/"} was not made in the copy"; done
mkdir -p "$W/home"
git -C "$R" init -q && git -C "$R" add -A && git -C "$R" -c user.name=t -c user.email=t@example.com commit -qm base \
  || fail "the copy was not committed"
# A line of code: the project's selector runs no test for a change to comments alone.
printf 'pass\n' >> "$R/$f" && git -C "$R" add -A || fail "$f was not changed"
# The engine of the copy, on the copy as its main, with no host file, so its state folder is the copy's own.
( unset "${!CONVEYOR_TEST_@}" CAPMAX
  export HOME=$W/home XDG_CONFIG_HOME=$W/config CONVEYOR_MAIN=$R CONVEYOR_CARDS=$W/cards
  . "$R/conveyor/conveyor.sh" state-dir > /dev/null && eval "$(grep '^\. "\$HERE/lib/' "$R/conveyor/commands/run.sh")" || exit 1
  s=$(testsel "$R" narrow) || exit 1; mapfile -t a < <(tail -n +2 <<<"$s")
  CAPMAX=$CARDLINKED testcap "${a[@]}"; echo "$CAPLEFT"; printf '%s\n' "${CAPFILES[@]}" ) > "$W/list" 2> "$W/err" \
  || fail "the card's list of tests was not made for a change to $f: $(tail -5 "$W/err")"
grep -qxF conveyor/foreman/filing-cause.test.sh <(tail -n +2 "$W/list") \
  || fail "a card that changes only $f does not run conveyor/foreman/filing-cause.test.sh; its list: $(tr '\n' ' ' < "$W/list")"
# The copy has no test records, so the cap keeps the given order; a card's records put the files that failed last first
# (testcap), and any of them can push this file out. Only a list the cap leaves whole runs it whatever the records say.
[ "$(head -1 "$W/list")" = 0 ] \
  || fail "the cap leaves files out of the list of a card that changes only $f, so its records can drop conveyor/foreman/filing-cause.test.sh; left out: $(head -1 "$W/list"), list: $(tail -n +2 "$W/list" | tr '\n' ' ')"
# The project's own selector picks the tests the Test step runs. It finds a test by name only when the test's name
# starts with the source's stem (`cause.sh` does not find `filing-cause.test.sh`, though the engine's lookup above does),
# so a rename or a dropped link can leave this file out there alone. Its listing (CONVEYOR_TEST_LIST) runs no test.
( unset "${!CONVEYOR_TEST_@}" CONVEYOR_SHELL_TEST_CASE BASH_ENV; cd "$R" && CONVEYOR_TEST_LIST=$W/plist bash .conveyor/test-changed.sh ) > "$W/pout" 2>&1 \
  || fail "the project's selector made no list for a change to $f: $(tail -5 "$W/pout")"
grep -qxF conveyor/foreman/filing-cause.test.sh "$W/plist" \
  || fail "the project's selector (.conveyor/test-changed.sh) does not select conveyor/foreman/filing-cause.test.sh for a change to $f; its list: $(tr '\n' ' ' < "$W/plist")"
}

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

cases=(canon body unread testissue compound broken linked tplhome)
SEL=${CONVEYOR_SHELL_TEST_CASE:-${cases[*]}}; SEL=${SEL//,/ }
for c in $SEL; do case " ${cases[*]} " in *" $c "*) ;; *) echo "unknown case $c" >&2; exit 2 ;; esac; done
read -ra cases <<<"$SEL"
for c in "${cases[@]}"; do (t_"$c" && : > "$B/$c.passed") > "$B/$c.out" 2>&1 & done
wait
. "$SRC/tests/casesreport-helper.sh"
casesreport "$B" '' "${cases[@]}" || exit 1
echo "ok [filing-cause]"

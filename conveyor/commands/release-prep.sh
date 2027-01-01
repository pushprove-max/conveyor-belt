# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh release-prep <version>` and `conveyor.sh release <version>`: a release, made on the build machine
# (docs/releases.md, Making a release). Only the owner decides a release: the Foreman runs `release` only after the
# owner says yes in chat. One run of either at a time per project ($CARDS/release/lock). While either runs, and through
# the whole run release-run starts, no card lands on main and nothing is pushed (the release hold, relhold(), lib/push.sh),
# but for the wait on the deployment test.
# release-prep runs the pack's whole suite (test.full) on the remote's head of the default branch, in a worktree of
# that commit alone ($CARDS/release/wt), on the machine the control record's suiteMachine names (lib/suitehost.sh), and posts the result on that commit as the commit status
# conveyor/release-suite: success when the suite passed, failure when it did not. The whole-suite runs share one
# record of results a commit ($SUITES, lib/fulltest.sh: each file's ok or fail; release-prep's, release's, Run full
# test suite's and Push landed's). When a run passed every file on that head itself, no test runs and the pass is
# posted. When a run on an ancestor of that head is there (suitebase(): the nearest), it reruns only the files that failed in it, the
# files the commits since add or change, and the files the changed-tests command (test.command, as a card's test step
# runs it) selects for those changes; every other file keeps its ok from that run (suitereuse()). It runs the whole
# suite when there is no such run, or when the commits since change the pack's test settings (test.*) or a file their
# commands name (.conveyor/test-full.sh, the engine's test runner). `release` takes that status's newest
# state, success, as the suite's pass on the commit it releases. The release notes are no part of that head: they are kept in the state folder, <state>/release/<version>.md (relnotesfile(), lib/relskip.sh), and `release` writes them into its release commit.
# With no notes saved there, release-prep has a model write a draft of them in the release notes style (tools/notes-check.sh; relnotes()), from the issues landed and the commits since the newest vX.Y.Z tag
# (with no tag, an overview from the README and docs), to that file (each line checked against the issues and commits it names, reltrace(); a draft the style check refuses is rewritten once, relfix(); one the tests of
# docs/releases/<version>.md fail is rewritten up to 2 times, reltested()), prints its path and runs the suite: no card, no wait. Notes saved there are kept, and no draft is written. A head that holds docs/releases/<version>.md (committed
# by hand) with none saved gets no draft either, and the suite runs only when those notes keep to the style. It tags and releases nothing. With Land as pr and Merge PR release (lib/push.sh), it runs on
# the remote's head of the landing branch while that holds a commit the default branch lacks, and `release` checks that
# head (release-prep's pass is on it) and merges the landing pull request only when every check passed (a refused merge
# refuses the release), then makes the release commit on top of the merge and tags that commit.
# Exit 0: passed and posted; 1: the suite failed (failure posted), the draft could not be written (nothing run), the head's notes break the style, or a step could not be done; 2: refused at the ask.
# release, in the main checkout, refuses (exit 1), changing nothing and naming each reason, unless all of:
# - the version is higher than the newest vX.Y.Z tag of the remote, and its tag does not exist;
# - the checkout is on the default branch, at the remote's head of it, with no uncommitted change to a tracked file;
# - there are release notes (relnonotes(), lib/relskip.sh): those saved in <state>/release/<version>.md, else (none saved) docs/releases/<version>.md on that commit; not empty, and they pass the notes style check (tools/notes-check.sh);
# - the privacy check (privacy/check.sh, with the host file's terms file, as gh_write() runs it) finds nothing in the
#   tracked files, nor in the changes since the newest tag: each commit's message and the lines it adds outside
#   compressed media files, so a hit a later commit removed is still one (a sign-off or co-author trailer's email
#   that is the commit's own is not: relmessage), nor in notes saved in the state folder. In files with the git
#   attribute linguist-vendored in the released commit (.gitattributes sets it for .claude/dashboard/vendor/** and
#   conveyor/vendor/**), emails and private terms are passed over (tokens, keys and home paths are still refused). It
#   runs only when the repository is public on GitHub (privmode()): in a private one nothing is checked, notes included.
#   With --allow-commit <sha> (any number) --by <who>, the owner's choice: a hit in a named commit already on the
#   remote's default branch is passed over (printed before the release; the record's allowed is {by, commits}); a
#   named commit not on it is refused;
# - the whole suite passed on that commit: the newest conveyor/release-suite status is success (release-prep's
#   pass), else this command runs the suite, as release-prep does, once every other check has passed.
#   With --anyway --by <who> (the owner's choice to release over a red suite), in its place: release-prep's suite ran
#   on that commit and failed (the record's red, below). No suite runs, and no status is posted: the status stays
#   failure. It prints the failed files and cases, and the GitHub release's body is the notes with a "Known test
#   failures" section that says the release went out over a failed suite by <who> and lists them; the record's anyway
#   says the same ({by, sha, files, cases}); and the commit tracks both .claude-plugin/plugin.json and marketplace.json (a Claude Code plugin, with an entry for it there) or neither (a project that is not a plugin).
# With a workflow chosen (control deploy-checks), the deployment test then passes on that commit on GitHub (reldeploy(),
# lib/reldeploy.sh), with --anyway too; the record's deploy says how it goes.
# Then: a commit (made only when one of them changes) sets plugin.json's version and the marketplace entry's ref to v<version>, with no sha, and writes the notes saved in the state folder as docs/releases/<version>.md (not a plugin: only those notes and the coverage map), with the files the pack's release.versionCommand changed (lib/relversion.sh); the annotated tag
# v<version> is made on it, or on the commit released when nothing changed; a second commit, a plugin's only, sets the entry's sha to that
# tagged commit, since a commit cannot hold its own id. The branch and the tag are pushed together (--atomic: if the
# remote's branch moved, neither is, and the commits and the tag are undone here), then the GitHub release is made
# with the notes file as its body (gh release create). Exit 0: released; 1: refused, or a step could not be done.
# Each run of either keeps its record in $CARDS/release/run.json, which the snapshot reads (its suites and release):
# {kind: "release", step (release-prep or release), version, since, ended (null while it runs), state (running, then
# passed (release-prep), released (release), failed (the suite failed), not started (the suite's machine failed its start, setup or checkout: lib/suitehost.sh), waiting (a release-prep an older engine left waiting on its notes card: relother(), lib/fulltest.sh), refused (any other refusal) or stopped), sha
# (the commit the suite runs or ran on, null before it), mode (the suite's mode, serial or parallel, null before it:
# release-prep's --serial or --parallel, which the suite's command is told as CONVEYOR_SUITE_MODE; a release keeps the
# mode of the suite whose result it keeps, as relstart() does, and step 2 of the Board shows it), atOnce (the most test
# files the suite runs at once, kept with mode: 1 in serial mode; in parallel the control record's suiteAtOnce, at most
# the test slots of the machine it runs on, which the suite's command is told as CONVEYOR_SUITE_AT_ONCE), machine (where the suite runs or ran: {kind, name, target, dir, lease, step, secs, reason}, lib/suitehost.sh; null before it), done, failed and cases (the cases ended, those failed and their
# names, as at the suite's end; while it runs the snapshot counts them: suiteprog()), timedout (those of them stopped
# at their time limit, by name), alone (release-prep's red suite: each failed case run alone, as fulljudge() prints it:
# {case, line, runs: its one rerun, verdict: flaky or failed, why}; a suite passed with every failed case flaky has them here only),
# counts (only while those runs alone run: the suite's suiteprog(), which the snapshot shows beside them), rerun (the
# run alone under way, as fulljudge() names it, else null; the snapshot adds its progress), moved (main moved while
# the suite ran; while it runs the snapshot compares main's head with main), main (main's head as the suite started), reused
# (null for a whole suite; else {sha and time: the run it reused, ran: the files it reran, none when no test ran, kept:
# the passes it kept, machine: the reused line's, ssh or devbox when it ran on a box over ssh or a devbox, or kept passes of one}), reasons
# (each line the command printed to stderr, its "conveyor: <command>: " taken off, less test-cache and push-check progress lines: RELREASONS, lib/relrun.sh), pid (the process whose tree, and
# the processes that carry its mark, `release-run stop` ends), red (a failed release-prep's suite a release may go over: {sha, files, cases}, else null)
# and anyway (a release made over it: red with by, else null) and allowed (a release that passed over hits in named
# commits: {by, commits}, else null), minver (the mod's check on its oldest Claude Code, relminver(): {version, state,
# why}, else null), patternWarnings (release-prep's diff scan since the newest tag, relscan(), lib/relscan.sh; a release's record has none) and by (what started the run when the owner did not: "fixes landed", else null), full (true when a full `release-run <version>` started it, else no key), notes (a waiting run's notes card: {card, then, mode, machine}, an older engine's)}; a
# failed release-prep's record also gets fixes (its fix cards, each {issue, state}: open, landed or closed) and
# restarted (when release-prep started again on them), relfixes() (lib/fulltest.sh). A release after a passed release-prep of the same
# version keeps that run's suite (sha, done, failed, cases, alone, moved, reused, since); one after a failed release-prep of
# it keeps that suite too, its files and timedout, and makes red of it; one after a refused release of it keeps that
# one's (all but moved), and its red.
# `conveyor.sh release-run [prep] <version> [--parallel | --serial] [--machine local]` (the mode passed to the release-prep it starts, else the control record's suiteMode; --machine local: its suite runs here, whatever suiteMachine says) is the Board's Release (docs/board.md): the owner's yes, given there. It
# starts release-prep, then, when it passes and prep is not given, release, in the background, and returns (with prep,
# release-prep alone: the Board's Draft notes and Run suite, which release nothing; `release-run anyway <version> --by
# <who>`, the Board's Release anyway: release --anyway alone; `release-run skip <version> --by <who>`: relskip(),
# lib/relskip.sh, the run of that version stopped and release with no suite, here, not in the background); their output is in
# $CARDS/release/run.log. That release is told the commit the suite passed on: a main that moved since is refused and
# its record says moved, so it is never tested and released again without the owner's yes. Without prep, when the
# record is a passed release-prep of that version on main's head, main not moved since, it starts release alone, told
# that commit: the suite that passed is used, not run again. `conveyor.sh release-run
# stop` ends the run under way: the processes of that run alone (the tree of the record's pid, and each process that
# carries the run's mark, in whatever process group), never a whole process group, and the suite's run on a box over ssh or a devbox, whose lease it gives back (hoststop(), lib/suitehost.sh), and its record says stopped; it
# returns once the release lock is free (exit 1 when it is not). A run that ends in any other way (a KILL too) ends the
# processes left of it too, so none holds the release lock. Exit 2: refused (a run is already under way; none to stop).
# `conveyor.sh release-run atonce` prints relatonce(), which the Foreman's release question names; with --machine
# local, that of a run on this machine, as `release-run ... --machine local` runs it.
# `conveyor.sh release-run fixcards <version>` files the fix cards of the failed run's test files, bundled by area, and
# with deploy the one of its deployment test (relfixcards(), lib/relfixcards.sh). `conveyor.sh release-run deploy again [<version>]`
# runs the release that its deployment test stopped again (reldeployagain(), lib/reldeploy.sh).
# Sourced by conveyor.sh.
. "$HERE/lib/slots.sh" && . "$HERE/lib/prompts.sh" && . "$HERE/lib/control.sh" || exit 1
. "$HERE/lib/issues.sh" && . "$HERE/lib/pick.sh" && . "$HERE/lib/session.sh" || exit 1
. "$HERE/lib/testrun.sh" || exit 1
. "$HERE/lib/push.sh" || exit 1
. "$HERE/lib/lane.sh" || exit 1 # offlanded() for the idle merge's queue check
. "$HERE/lib/followups.sh" || exit 1
. "$HERE/lib/flaky.sh" && . "$HERE/lib/testfiles.sh" || exit 1 # testowners(): a flaky case's test file, for its issue's area label (casefile())
. "$HERE/lib/fulltest.sh" || exit 1
. "$HERE/lib/testaction.sh" || exit 1 # TACARDS and testpick() for the idle merge's queue check (idlequeue(), lib/push.sh)
. "$HERE/lib/suitehost.sh" && . "$HERE/lib/relcov.sh" && . "$HERE/lib/relsrc.sh" && . "$HERE/lib/reltests.sh" && . "$HERE/lib/relafter.sh" && . "$HERE/lib/relskip.sh" && . "$HERE/lib/reldeploy.sh" && . "$HERE/lib/relprivacy.sh" && . "$HERE/lib/relscan.sh" && . "$HERE/lib/relversion.sh" && . "$HERE/lib/relstyle.sh" && . "$HERE/lib/relfixcards.sh" || exit 1
. "$HERE/lib/run.sh" && . "$HERE/lib/machine.sh" && . "$HERE/lib/install.sh" || exit 1
names || exit 1
RELHELP="Only the owner decides a release: the Foreman runs conveyor.sh release only after the owner says yes in chat."
RELNOTES_TIMEOUT=600
# The prompt that has the model rewrite a draft the style check refuses (relfix()); the draft and the check's findings
# are added after it.
RELFIXEND='- A line that ends with its sources in square brackets (for example "[#12]" or "[ENG-42]") keeps them as they are: they are not
  part of the style, and they are taken off before anyone reads the notes.
Answer with the whole notes alone, in Markdown, and nothing else.'
RELFIX='These release notes break the release notes style: the style check refuses the lines it lists below the notes.
Rewrite those lines so they keep to the style, and keep every other line as it is.
'"$RELRULES"$'\n'"$RELFIXEND"
# The prompt that has the model check a draft's lines against their sources (reltrace()); each line, numbered, and the
# text of its sources are added after it.
RELTRACE='Each numbered line below is a line of release notes, given with the issues and commits it names as its sources.
Name each line that states a change its sources do not say was made: a feature, check, setting or fix that no source
describes is not supported, even when a source is about something near it.
Answer with the numbers of those lines alone, one a line, or with the word none when every line is supported, and
nothing else.'
# RELNOTES is made of parts: with the pack's release.notesStyle set (relstyle(), lib/relstyle.sh), relnotes() leaves out
# its layout lines (RELNOTESLAYOUT and RELNOTESHIDE) and gives the style file's text in their place.
RELANSWER='Answer with the notes alone, in Markdown, and nothing else.'
# The heading the style file's text is given under, after the rules of RELNOTES, RELFIRST and RELFIX.
RELSTYLEHEAD=$'\n\n# The layout of this project\'s release notes\n\n'
RELNOTESHEAD='Write release notes for users from the issues and commit subjects below. They cover changes since the last release.'
RELNOTESLAYOUT='- Begin with the line "# VERSION", then one sentence that says what this release is about.
- HEADINGS No "###" headings.
- Plain-English bullets about the effect for the user, one change per bullet.'
RELNOTESHIDE='- Leave out changes that only touch tests, refactors or tooling, or put them in one plain line if they change nothing
  a user sees.'
RELNOTESEND='- End each line that is not a heading with the sources it comes from, in square brackets: the numbers or keys of
  the issues below (for example "[#12, #15]" or "[ENG-42]") or, for a commit that names no issue, its short hash as
  listed below (for example "[1a2b3c4]"). Write only what an issue or commit below says was changed: a line with no
  source below is left out. These brackets are the only place for issue numbers or keys, and they are taken off before
  anyone reads the notes.
'"$RELANSWER"
RELNOTES=$RELNOTESHEAD$'\n'$RELNOTESLAYOUT$'\n'$RELRULES$'\n'$RELNOTESHIDE$'\n'$RELNOTESEND
# The first release (no vX.Y.Z tag yet) has no changes to list: its notes are an overview of the project (relfirst()).
# With release.notesStyle set, relfirst() leaves out RELFIRSTLAYOUT, as relnotes() does RELNOTES' layout lines.
RELFIRSTHEAD='Write the release notes of the first release of this project: an overview of what it does, from its README and
its docs, given below. There is no earlier release, so list no changes. They are for the people who use the project,
not for its developers.'
RELFIRSTLAYOUT='- Begin with the line "# VERSION", then one sentence that says what the project is.
- Then "## " sections, one for each area of the project. Use the "## " section names in the README if it has any.
  Otherwise use clear names for users. No "###" headings.
- Plain-English bullets, each about one thing a user can do or see.'
RELFIRSTSAY='Say nothing the README and the docs do not say.'
RELFIRST=$RELFIRSTHEAD$'\n'$RELFIRSTLAYOUT' '$RELFIRSTSAY$'\n'$RELRULES$'\n'$RELANSWER
# Byte length of $1 in REPLY (LC_ALL=C counts bytes, not UTF-8 characters).
relbytes() { local LC_ALL=C; REPLY=${#1}; }
# The notes draft (<file>), written by a model (askmodel) from the issues the commits since <last tag> up to <commit>
# name ("(#N)" at a subject's end or a "Closes #N" line on GitHub; also "(ENG-N)" and "Closes ENG-N" on a non-GitHub
# tracker: their titles and bodies, as relissues() reads them) and those commits'
# subjects, merges left out, each with its trailing ref taken off. An issue the tracker cannot read is left out, with a
# warning; its commit's subject is still given. Each issue is given with its key or number and each subject with its commit's
# short hash, which the model names after each line (RELNOTES); per-issue body excerpts shrink (4000 -> 1500 -> 600 ->
# 200 -> 0 characters) when needed to keep the prompt at or below RELNOTES_MAX (default 140000 bytes) while keeping
# every issue number, title and commit subject intact. An answer most of whose lines name no source is asked for once more with its sources (relsources(), lib/relsrc.sh), and
# the draft is then traced to them (reltrace()), checked by the style check (relfix()) and by the tests of
# docs/releases/<version>.md on <commit> (reltested()); each answer is kept in <version>.raw.md beside <file> (relraw()). With no last tag (the first release): from <commit>'s README and docs alone (relfirst()), no commit or issue, and no trace.
# Prints the trace's and the style check's words; fails, with why on stdout, when the model gives no notes (no line has a source, as in a refusal; the reason is the first nonblank line of the model's raw answer, its first 200 characters, read before reltrace() replaces that answer), the draft cannot be traced, or a test still fails on it (reltested()).
# With the pack's release.notesStyle (relstyle(), lib/relstyle.sh): the prompt gives the style file's text in place of
# its layout lines, and the style checks let a ### heading pass (relnotesck()).
relnotes() { # <version> <last tag, or empty> <commit> <file>
  local subj ns iss p nums hs t first s secs headings max=${RELNOTES_MAX:-140000} lim body try REPLY tt=github
  if [ -z "$2" ]; then p=$(relfirst "$1" "$3") || { echo "$p"; return 1; }; relask "$p" "$4" || return 1; t=$(relfix "$3" "$4"); p=$(reltested "$1" "$3" "$4") || { echo "$p"; return 1; }
    printf '%s%s' "$t" "$p"; relheadsrefuse "$3" "$4" "$1"; return; fi
  [[ $max =~ ^[1-9][0-9]*$ ]] || { echo "invalid RELNOTES_MAX: $max"; return 1; }
  if declare -F _tracker_type >/dev/null 2>&1; then tt=$(_tracker_type); fi
  if [ "$tt" = github ]; then
    subj=$(git log --no-merges --format='%h %s' "$2..$3" | sed -E 's/ \(#[0-9]+\)$//') && ns=$(git log --no-merges --format=%B "$2..$3") \
      && hs=$(git log --no-merges --format=%H "$2..$3") || { echo "the commits could not be read"; return 1; }
    nums=$(grep -oE '(\(#[0-9]+\)$|^Closes #[0-9]+)' <<<"$ns" | grep -oE '[0-9]+' | sort -un)
  else
    subj=$(git log --no-merges --format='%h %s' "$2..$3" | sed -E 's/ \((#[1-9][0-9]*|'"$TRACKER_KEY_RE"')\)$//') && ns=$(git log --no-merges --format=%B "$2..$3") \
      && hs=$(git log --no-merges --format=%H "$2..$3") || { echo "the commits could not be read"; return 1; }
    nums=$(grep -oE '(\((#[1-9][0-9]*|'"$TRACKER_KEY_RE"')\)$|^Closes (#[1-9][0-9]*|'"$TRACKER_KEY_RE"')$)' <<<"$ns" \
      | sed -E -e 's/^Closes //' -e 's/^\((.*)\)$/\1/' -e 's/^#//' | sort -u)
  fi
  iss=$(relissues "$nums") || { echo "the issues could not be read"; return 1; } # the issues and subjects reach jq on stdin or by file: Linux refuses one argument over 128 KiB
  s=$(relstyle "$3") || { echo "$s"; return 1; }
  secs=$(relsections "$3")
  if [ -n "$s" ]; then
    p=$RELNOTESHEAD$'\n'$RELRULES$'\n'$RELNOTESEND$RELSTYLEHEAD$s
  else
    headings='Group changes under clear, user-facing "## " headings.'
    [ -z "$secs" ] || headings='Use only "## " headings named exactly as the README sections below.'
    p=${RELNOTES//VERSION/$1}
    p=${p/HEADINGS/$headings}
  fi
  [ -z "$secs" ] || p+=$'\n\n# The README sections\n\n'$(sed 's/^/- /' <<<"$secs")
  for lim in 4000 1500 600 200 0; do
    body=$(jq -r --argjson n "$lim" --rawfile s <(printf '%s' "$subj") '"# The issues that landed\n\n" + (map("## \(if (.key // "") != "" then .key else "#\(.number)" end): \(.title // "")" + (if $n > 0 then "\n\n\((.body // "")[0:$n])\n" else "\n" end)) | join("\n"))
      + "\n# The commit subjects\n\n" + $s' <<<"$iss") || { echo "the issues could not be read"; return 1; }
    try=$p$'\n\n'$body
    relbytes "$try"
    [ "$REPLY" -le "$max" ] && break
  done
  if [ "$REPLY" -gt "$max" ]; then
    echo "The release notes prompt needs $REPLY bytes without issue bodies. RELNOTES_MAX is $max. Save the notes in $4, or commit docs/releases/$1.md and push it to the remote release head"
    return 1
  fi
  p=$try
  relask "$p" "$4.raw" || return 1; relraw "$4" "$4.raw" 'the draft'; relsources "$4" "$p"
  first=$(grep -m 1 -v '^[[:space:]]*$' "$4.raw" | cut -c 1-200) # read before reltrace() replaces the raw answer with its kept lines
  t=$(reltrace "$4.raw" "$4" "$iss" "$hs" "$2") || { rm -f "$4.raw"; echo "$t"; return 1; }; jq -e 'length > 0' "${4%.md}.sources.json" > /dev/null || { rm -f "$4.raw"; echo "the model gave no notes: $first"; return 1; }
  p=$(relfix "$3" "$4" "$4.raw" "$iss" "$hs" "$2") || { rm -f "$4.raw"; echo "$p"; return 1; }; t+=$p
  p=$(reltested "$1" "$3" "$4" "$4.raw" "$iss" "$hs" "$2") || { rm -f "$4.raw"; echo "$p"; return 1; }; printf '%s%s' "$t" "$p"; rm -f "$4.raw"; relheadsrefuse "$3" "$4" "$1"
}
# The issues of <refs> that the tracker reads, a JSON array of {number, title, body} (plus key on non-GitHub trackers)
# in the order of <refs>, each read under 60 s: on GitHub, one GraphQL question for each 100 of them (issuesread(),
# lib/partwait.sh), not one `gh issue view` each (#3202); on a non-GitHub tracker, `tracker_call get_issue` with
# `{"number": <int>}` or `{"number": "<key>"}`, never `gh` (keeping `issuesread()` GitHub-only for flaky and whole
# callers). Each issue the tracker cannot read is left out, with a warning.
relissues() { # <the issue numbers or keys, one a line>
  local got='{}' n tt=github arg j r refs k
  local -a ns=()
  if declare -F _tracker_type >/dev/null 2>&1; then tt=$(_tracker_type); fi
  if [ "$tt" = github ]; then
    got=$(issuesread 'number title body' 60 "$1") || return 1
    for n in $(jq -r --arg ns "$1" '. as $g | $ns | split("\n")[] | select(test("^[0-9]+$")) | select(($g[tonumber | tostring] | type) != "object")' <<<"$got"); do
      echo "conveyor: release-prep: issue #$n could not be read; the notes are written without it" >&2
    done
    jq -c --arg ns "$1" '. as $g | [$ns | split("\n")[] | select(test("^[0-9]+$")) | $g[tonumber | tostring] | objects]' <<<"$got"
    return
  fi
  declare -F tracker_call >/dev/null 2>&1 || { echo "conveyor: release-prep: tracker_call is not available for tracker '$tt'" >&2; return 1; }
  refs=$(jq -Rrn "[inputs | gsub(\"^\\\\s+|\\\\s+$\"; \"\") | select(. != \"\") | $TRACKER_REF_JQ] | .[]" <<<"$1")
  mapfile -t ns < <(jq -Rrn '[inputs | select(. != "")] | unique[]' <<<"$refs")
  for n in "${ns[@]}"; do
    if [[ $n =~ ^${TRACKER_KEY_RE}$ ]]; then
      arg=$(jq -cn --arg k "$n" '{number: $k}') || continue
    else
      arg=$(jq -cn --argjson k "$n" '{number: $k}') || continue
    fi
    j=$(TRACKER_TIMEOUT=60 tracker_call get_issue "$arg" < /dev/null 2>/dev/null \
      | jq -ce 'objects | select(length > 0) | with_entries(select(.key | IN("number", "key", "title", "body"))) | select(length > 0)' 2>/dev/null) \
      && r=$(jq -c --arg n "$n" --slurpfile j <(printf '%s' "$j") '.[$n] = $j[0]' <<<"$got") && got=$r
  done
  while IFS= read -r k; do
    [ -n "$k" ] || continue
    if [[ $k =~ ^[A-Z] ]]; then
      echo "conveyor: release-prep: issue $k could not be read; the notes are written without it" >&2
    else
      echo "conveyor: release-prep: issue #$k could not be read; the notes are written without it" >&2
    fi
  done < <(jq -r --arg ns "$refs" '. as $g | $ns | split("\n")[] | select(. != "") | select(($g[.] | type) != "object")' <<<"$got")
  jq -c --arg ns "$refs" '. as $g | [$ns | split("\n")[] | select(. != "") | $g[.] | objects]' <<<"$got"
}
# The draft <raw> traced to the release's issues (<issues>: those its commits name that the tracker read, a JSON array of
# {number, title, body} with optional key) and commits (<commit hashes>, one a line) since <last tag>, and written to
# <file>. Each line that is not blank or a heading must end with its sources in square brackets (RELNOTES): an issue of
# <issues> (#N, or its key such as ENG-42) or
# a commit's hash (7 to 40 of its first hex digits). A source in the range is not enough: the model is given each line
# with its sources' text (up to 4,000 characters per issue body or commit message) and names the lines they do not
# support (RELTRACE), as 1.8.0's draft named a doctor check beside an issue that made no such check. Checks split
# across relask() chunks of at most RELTRACE_MAX bytes (default 80000; an oversized single line runs in its own chunk).
# A line with no source in the range, or one its sources do not support, is left out: it may state a change no commit made, and so is a "##" heading left with no line under it. <file> is <raw> with
# those lines left out and the brackets taken off; <raw> is left with the lines kept and their brackets, line for line
# with <file>, for the style rewrite (relfix()). The sources of each line kept go to <file>'s side file,
# <version>.sources.json beside it, a JSON array of {"line", "issues", "commits"}, for the Foreman; it is never part
# of the notes. Prints nothing when every line is kept; else " The draft leaves out the lines no issue or commit since
# <last tag> supports: <line>; <line>." Fails, with why on stdout, when the model's check gives no answer it can read or a file cannot be written.
reltrace() { # <raw> <file> <issues> <commit hashes> <last tag>
  local raw=$1 f=$2 line tags t c j n i=0 msg ans txt iss com out='' keep='' src='[]' gone=()
  local max=${RELTRACE_MAX:-80000} hdr=$RELTRACE$'\n\n' hlen chunk='' clen=0 blk blen REPLY
  local -a n_bare n_tagged n_ok n_issues n_commits chunks=()
  [[ $max =~ ^[1-9][0-9]*$ ]] || { echo "invalid RELTRACE_MAX: $max"; return 1; }
  relbytes "$hdr"; hlen=$REPLY
  while IFS= read -r line || [ -n "$line" ]; do
    i=$((i + 1)); n_bare[i]=$line n_tagged[i]=$line n_ok[i]=text
    if [ -z "${line//[[:space:]]/}" ] || [[ $line == '#'* ]]; then continue; fi
    n_ok[i]=none tags='' iss='' com='' txt=''
    if [[ $line =~ ^(.*[^[:space:]])[[:space:]]*\[([^]]*)\][[:space:]]*$ ]]; then n_bare[i]=${BASH_REMATCH[1]} tags=${BASH_REMATCH[2]}; fi
    for t in ${tags//,/ }; do
      if [[ $t =~ ^#([0-9]+)$ ]] && n=$((10#${BASH_REMATCH[1]})) && j=$(jq -ce --argjson n "$n" '.[] | select(.number == $n)' <<<"$3" 2>/dev/null); then
        iss+=$n$'\n' txt+=$(jq -r '"### Issue \(if (.key // "") != "" then .key else "#\(.number)" end): \(.title // "")\n\n\((.body // "")[0:4000])"' <<<"$j")$'\n\n'
      elif [[ $t =~ ^${TRACKER_KEY_RE}$ ]] && j=$(jq -ce --arg k "$t" '.[] | select(.key == $k)' <<<"$3" 2>/dev/null); then
        n=$(jq -r '.number // empty' <<<"$j"); [ -z "$n" ] || iss+=$n$'\n'
        txt+=$(jq -r '"### Issue \(.key): \(.title // "")\n\n\((.body // "")[0:4000])"' <<<"$j")$'\n\n'
      elif [[ $t =~ ^[0-9a-f]{7,40}$ ]] && c=$(grep -m 1 "^$t" <<<"$4"); then
        msg=$(git log -1 --format=%B "$c")
        com+=$c$'\n' txt+="### Commit ${c:0:12}"$'\n\n'${msg:0:4000}$'\n\n'
      fi
    done
    [ -n "$iss$com" ] || continue
    n_ok[i]=traced n_issues[i]=$iss n_commits[i]=$com
    blk="## Line $i: ${n_bare[i]}"$'\n\n'$txt
    relbytes "$blk"; blen=$REPLY
    if [ -n "$chunk" ] && [ $((hlen + clen + blen)) -gt "$max" ]; then
      chunks+=("$chunk"); chunk=$blk clen=$blen
    else
      chunk+=$blk clen=$((clen + blen))
    fi
  done < "$raw"
  [ -z "$chunk" ] || chunks+=("$chunk")
  for chunk in "${chunks[@]}"; do
    ans=$(relask "$hdr$chunk" "$raw.check") || { rm -f "$raw.check"; echo "the draft could not be checked against its sources: $ans"; return 1; }
    ans=$(tr -d ' \t\r' < "$raw.check" | grep -v '^$'); rm -f "$raw.check"
    if [ "${ans,,}" != none ]; then
      ! grep -qvxE '[0-9]+' <<<"$ans" || { echo "the draft's check against its sources named no line numbers: $(head -n 1 <<<"$ans")"; return 1; }
      for n in $ans; do n=$((10#$n)); [ "${n_ok[n]:-}" != traced ] || n_ok[n]=unsupported; done
    fi
  done
  for ((n = i, c = 0; n >= 1; n--)); do case ${n_ok[n]} in traced) c=1 ;; text) [[ ${n_bare[n]} != '#'* ]] || { [ "$c" = 1 ] || [[ ${n_bare[n]} != '##'* ]] || n_ok[n]=empty; c=0; } ;; esac; done # c: a line under it is kept
  for ((n = 1; n <= i; n++)); do
    case ${n_ok[n]} in
      text|traced) out+=${n_bare[n]}$'\n' keep+=${n_tagged[n]}$'\n' ;;&
      traced) src=$(jq -c --arg l "${n_bare[n]}" --arg i "${n_issues[n]}" --arg c "${n_commits[n]}" '. + [{line: $l, issues: ($i | split("\n") | map(select(. != "") | tonumber) | unique),
        commits: ($c | split("\n") | map(select(. != "")) | unique)}]' <<<"$src") || { echo "the draft's sources could not be read"; return 1; } ;;
      none|unsupported) gone+=("${n_bare[n]}") ;;
    esac
  done
  printf '%s' "$out" > "$f.trace" && mv "$f.trace" "$f" && printf '%s' "$keep" > "$raw" && printf '%s\n' "$src" > "${f%.md}.sources.json" \
    || { echo "the traced draft could not be written"; return 1; }
  [ ${#gone[@]} = 0 ] || { t=$(printf '%s; ' "${gone[@]}"); printf ' The draft leaves out the lines no issue or commit since %s supports: %s.' "$5" "${t%; }"; }
}
# The model's answer (askmodel) to <prompt>, written to <file>. Fails, with why on stdout, when it gives no answer.
relask() { # <prompt> <file>
  local c d s rc
  c=$(ctl 2>/dev/null) || c=''
  d=$(mktemp -d) || { echo "no scratch folder"; return 1; }
  s=$(ASKSPEND=release-prep askmodel "$d" "$RELNOTES_TIMEOUT" medium "$c" "$1"); rc=$?
  [ -z "$s" ] || { rm -rf "$d"; echo "$s"; return 1; }
  [ "$rc" = 0 ] && [ -n "$(tr -d '[:space:]' < "$d/answer" 2>/dev/null)" ] && cp "$d/answer" "$2" \
    || { rm -rf "$d"; echo "the model gave no notes (exit $rc; 124 is the ${RELNOTES_TIMEOUT}s timeout)"; return 1; }
  rm -rf "$d"
}
# The notes draft <file> checked by the style check as it applies to <commit> (relnotesck(), lib/relstyle.sh). When the check refuses lines, the model
# rewrites them once (relrewrite(), lib/reltests.sh, with RELFIX, and the text of release.notesStyle's file when the
# pack sets it, given the draft and the check's findings; a traced
# draft as relrewrite() says, from <raw>), and the rewrite is checked again. Prints the trace's
# words on the rewrite, then nothing when the draft passes; else " The draft breaks the release notes style: <the
# findings>.", and the draft is kept with those findings in a note at its top. Fails, with why on stdout, when the
# traced rewrite keeps no line with a source (a refusal; the reason is its first line that is not a heading).
relfix() { # <commit> <file> [<raw> <issues> <commit hashes> <last tag>]
  local c=$1 f=$2 out rc why s; shift
  out=$(relnotesck "$c" "$f"); rc=$?
  [ "$rc" != 0 ] || return 0
  if [ "$rc" = 1 ]; then
    s=$(relstyle "$c") || s=''
    why=$(relrewrite "$RELFIX${s:+$RELSTYLEHEAD$s}" 'The lines the style check refuses' "$out" style "$@"); case $? in
      0) printf '%s' "$why" ;;
      2) echo "$why"; return 1 ;; # no sourced line: a refusal, passed by the style check as it stands
      *) echo "conveyor: release-prep: the draft could not be rewritten to the style: $why" >&2 ;;
    esac
    out=$(relnotesck "$c" "$f"); rc=$?
    [ "$rc" != 0 ] || return 0
  fi
  # The note takes its findings' lines and three more at the top: each finding's line number is moved down by as
  # many, so it names its line in the draft as saved.
  [ "$rc" != 1 ] || { local k l r; k=$(( $(wc -l <<<"$out") + 3 ))
    out=$(while IFS= read -r l; do r=${l#"$f:"}; printf '%s:%s:%s\n' "$f" $(( ${r%%:*} + k )) "${r#*:}"; done <<<"$out")
    { printf '<!-- The release notes style check refuses these lines: rewrite them, then delete this note.\n%s\n-->\n\n' "$out"; cat "$f"; } > "$f.fix" && mv "$f.fix" "$f"; }
  echo " The draft breaks the release notes style: $(head -n 10 <<<"$out" | paste -sd ';' -)."
}
# The prompt of the first release's notes: the overview style, then <commit>'s README.md (its first 12000 bytes) and
# each Markdown page directly in docs/ (its first 6000), each under a "# <path>" heading. With release.notesStyle
# (relstyle(), lib/relstyle.sh), the text of its file in place of the layout lines. Fails, with why on stdout, when
# relstyle() does.
relfirst() { # <version> <commit>
  local f p s
  s=$(relstyle "$2") || { echo "$s"; return 1; }
  if [ -n "$s" ]; then p=$RELFIRSTHEAD$'\n- '$RELFIRSTSAY$'\n'$RELRULES$'\n'$RELANSWER$RELSTYLEHEAD$s; else p=${RELFIRST//VERSION/$1}; fi
  p+=$'\n\n# README.md\n\n'$(git show "$2:README.md" 2>/dev/null | head -c 12000)
  while IFS= read -r f; do
    p+=$'\n\n# '"$f"$'\n\n'$(git show "$2:$f" | head -c 6000)
  done < <(git ls-tree --name-only "$2" docs/ 2>/dev/null | grep '\.md$')
  printf '%s\n' "$p"
}
# The release lock (its descriptor RELLK), held until the command ends, then the release hold (relhold(),
# lib/push.sh): no card lands on main while the command runs. 1: either could not be made; 2: another run holds the lock.
# While a release waits on its deployment test, release-prep runs beside it, with a lock and a record of its own
# (relbeside(), lib/reldeploy.sh). No other run starts until both have ended.
# Run by release-run (releasego()), it takes the lock that run holds, by the descriptor CONVEYOR_RELEASE_LOCK names
# when that is open on the lock file: the flock of that same open file holds, where a new open of it would be refused.
# prep.lock is for release-prep alone, and flock is asked of either: an open descriptor by itself holds no lock. With
# prep.lock comes the release hold, which releasego() took too: without it, relbeside() says whether a release waits.
# Both must be held before they are asked of the descriptors (relpreps(), relheld()): free, nobody took them for this
# run, which is then one like any other. The release's record does not say it: that release can end after releasego()
# looked, and its record must stay as it is, for `release-run deploy again`.
RELLK=''
rellock() { # <command name> <version>
  local d=${CONVEYOR_RELEASE_LOCK:-} h=${CONVEYOR_RELEASE_HOLD_FDS:-}
  unset CONVEYOR_RELEASE_LOCK; h=${h%% *}
  if [ "$1" = release-prep ] && p_fdis "$d" "$CARDS/release/prep.lock" && [ "${CONVEYOR_RELEASE_HOLD:-}" = "$RELHOLD" ] \
    && p_fdis "$h" "$RELHOLD" && relpreps && relheld && flock -n "$h" && flock -n "$d"; then RELLK=$d; relbesiderec; relhold "$1" "$2"; return; fi
  if p_fdis "$d" "$CARDS/release/lock"; then RELLK=$d
  else mkdir -p "$CARDS/release" && { exec {RELLK}>>"$CARDS/release/lock"; } 2>/dev/null || { echo "conveyor: $1: its lock could not be made; nothing run" >&2; return 1; }
  fi
  { flock -n "$RELLK" && ! relpreps; } || { [ "$1" = release-prep ] && relbeside && exec {RELLK}>&- && RELLK=$RELPREPLK && relbesiderec; } || { echo "conveyor: $1: release-prep or release is already running; this one is not started" >&2; return 2; }
  relhold "$1" "$2"
}
# The suite's mode: the flag the command is given (release-prep, release-run), else empty: relsuite() takes the record's suiteMode.
RELMODE=
# The run's record (above), begun once the lock is held. RELSTARTED says it was, so a run refused before it (or at the
# lock) leaves the record of the one under way as it is.
RELRUN=$CARDS/release/run.json
RELSTARTED=''
relrec() { relrunjq "$@"; } # <jq arguments, the filter first>: written under the record's own lock (lib/relrun.sh), as release-scan writes it too
relstart() { # <command name> <version>. A record it replaces with no end is a dead run's (the lock is held) no pick found (relgone(), lib/pick.sh): its stopped line of the whole-suite runs goes first (wholegone(), lib/fulltest.sh).
  local was=null; relother "$1" "$2" || return 1; wholegone release "$(cat "$RELRUN" 2>/dev/null)" "$(wholefound "$RELRUN")" || echo "conveyor: $1: the lost release run's line of $WHOLERUNS could not be written" >&2 # relother: another version's run waits on its notes card (lib/fulltest.sh)
  # release keeps the suite's commit, mode and cases from release-prep's pass of its version, or from a release of it
  # refused since (a retry takes the pass from the status and runs no suite). From release-prep's failed suite of its
  # version: that suite, and red, the failed run `release --anyway` may go over, kept through a refused release.
  [ "$1" != release ] || was=$(jq -ce --arg v "$2" 'select(.version == $v and .sha != null) | (.endState // .state) as $st | if .step == "release-prep" and $st == "passed" then {since, sha, mode, atOnce, machine, done, failed, suiteResult, suiteStarted, cases, moved, reused, alone: (.alone // [])}
    elif .step == "release-prep" and $st == "failed" then {since, sha, mode, atOnce, machine, done, failed, suiteResult, suiteStarted, cases, moved, reused, files, timedout, alone: (.alone // []), red: {sha, files: (.files.failed // []), cases}}
    elif .step == "release" and $st == "refused" then {since, sha, mode, atOnce, machine, done, failed, suiteResult, suiteStarted, cases, reused, red, alone: (.alone // [])} else empty end' "$RELRUN" 2>/dev/null) || was=null
  # by: what started the run when it was not the owner (CONVEYOR_RELEASE_BY: "fixes landed", relfixes(), lib/fulltest.sh).
  # full: true when a full `release-run <version>` started it (CONVEYOR_RELEASE_FULL=1, releasego()), else no key: the
  # restart after its fix cards land is then a full run too (relfixgo(), lib/fulltest.sh).
  # started: when the pid's process started (p_started), so a reader tells it from a process the host gives the pid to
  # once the run has ended (the snapshot's closing, release(), pylib/snapshot/release.py).
  relrunjq -n --arg s "$1" --arg v "$2" --arg t "$(clock)" --argjson p "${CONVEYOR_RELEASE_PID:-$$}" --slurpfile w <(printf '%s' "$was") --arg by "${CONVEYOR_RELEASE_BY:-}" \
    --arg ps "$(p_started "${CONVEYOR_RELEASE_PID:-$$}")" --arg full "${CONVEYOR_RELEASE_FULL:-}" \
    '$w[0] as $w | {kind:"release", step: $s, version: $v, since: $t, ended: null, state: "running", sha: null, mode: null, atOnce: null, machine: null, done: 0, failed: 0, cases: [], alone: [], rerun: null, moved: false, reused: null, reasons: [], pid: $p, started: (if $ps == "" then null else $ps end), red: null, anyway: null, skipped: null, allowed: null, minver: null, by: (if $by == "" then null else $by end)} + (if $full == "1" then {full: true} else {} end) + $w' \
    && RELSTARTED=1
  # Each process the run starts carries its mark (relprocs()). The run's end ends them all: the suite's runner
  # (timeout) is a process group of its own, which a signal to this process never reaches, and each holds the release
  # lock it inherited. A KILL runs no trap, so a watcher, without the lock, ends them once the run's pid has ended.
  export CONVEYOR_RELEASE_RUN="${CONVEYOR_RELEASE_PID:-$$}"
  ( [ -z "$RELLK" ] || exec {RELLK}>&-; [ -z "${RELERR:-}" ] || exec {RELFD}>&- # nor relrun()'s stderr, which it outlives
    while kill -0 "$CONVEYOR_RELEASE_RUN" 2>/dev/null; do sleep 1; done # sleep: the watcher's pause between two checks
    relreap "$$" "$CONVEYOR_RELEASE_RUN" "$BASHPID" ) < /dev/null > /dev/null 2>&1 &
  # The run's end reaps (relrun()), and so does a stop (TERM, INT, HUP: relsig()). No EXIT trap: a TERM to a child just
  # forked (watch()'s timer, ended with its step) can come before the child resets its traps, and a child that then
  # runs an EXIT trap prints bash's "wait_for: No record of process" to the run's stderr, which the record took as a
  # passed run's reason.
  trap 'relsig 143' TERM; trap 'relsig 130' INT; trap 'relsig 129' HUP
  unset CONVEYOR_RELEASE_PID CONVEYOR_RELEASE_BY CONVEYOR_RELEASE_FULL # the suite's own commands are no part of this run's record
}
# A stop's signal: the run's processes reaped, then the exit <code>. A child that took the signal before it reset its
# traps (relstart()) only exits: the reap is this shell's alone, as the child's would end the run's processes. The
# plugin relminver() unpacked for its validate is removed, and the files release.versionCommand changed are put back (relversionstop()).
RELPKG=''
relsig() { # <exit code>
  if [ "$BASHPID" = $$ ]; then relreap $$ "$CONVEYOR_RELEASE_RUN"; [ -z "$RELPKG" ] || rm -rf "$RELPKG"; relversionstop; fi
  exit "$1"
}
# The processes of a release run, one a line: <pid> and those under it, and each that carries the run's <mark>
# (CONVEYOR_RELEASE_RUN=<mark> in its environment, relstart()), which a process group or session of its own, or a
# parent that ended, takes out from under <pid>. Never <pid left out> (default this process), nor
# one that has ended (a zombie), nor the process that lists them and its ps (which carries the mark when it does).
# Called alone in a command substitution ($(relprocs ...)), whose subshell is the process that lists them, and its ps
# exec'd in its own substitution's subshell, so that the ps's parent is that process. Else the scan found a process of
# its own that carries the mark (a pipe's other side, or a ps one subshell further down), and a reap from a process of
# the run (the run's own end, its watcher) ran all its KILL rounds (relreap()). What it starts (ps, awk, sort) carries
# no mark, so another reap at the same time (the stop's, the run's own end's) does not find it as a process of the run.
# The mark is looked for in the environment ps prints after a process's arguments (a second ps, after the first, gives
# the arguments to cut off), so a process given it as an argument is none; one that ran another program between the two is read whole.
# ps joins its entries with spaces, so one is kept only when the mark is an entry of its own (p_envhas).
relprocs() { # <pid> <mark> [<pid left out>]
  local t e c me=$BASHPID x=${3:-$$}
  unset CONVEYOR_RELEASE_RUN # in this command substitution's subshell alone
  t=$(exec ps -A -o pid= -o ppid= -o stat= 2>/dev/null); e=$(exec ps axeww -o pid= -o ppid= -o command= 2>/dev/null)
  c=$(exec ps axww -o pid= -o command= 2>/dev/null)
  { awk -v r="$1" -v me="$me" -v x="$x" '{ k[$2] = k[$2] " " $1; a[$1] = ($3 !~ /Z/) } END { q[1] = r; n = 1
    for (i = 1; i <= n; i++) { if (q[i] == me) continue; if (a[q[i]] && q[i] != x) print q[i]; m = split(k[q[i]], c, " "); for (j = 1; j <= m; j++) q[++n] = c[j] } }' <<<"$t"
    awk -v k=" CONVEYOR_RELEASE_RUN=$2 " -v me="$me" -v x="$x" 'FNR == NR { p = $1; sub(/^[[:space:]]*[0-9]+[[:space:]]+/, ""); g[p] = $0; next }
      $1 != me && $1 != x && $2 != me { p = $1; l = $0; sub(/^[[:space:]]*[0-9]+[[:space:]]+[0-9]+[[:space:]]+/, "", l)
        if ((p in g) && substr(l, 1, length(g[p])) == g[p]) l = substr(l, length(g[p]) + 1)
        if (index(l " ", k)) print p }' <(printf '%s\n' "$c") - <<<"$e" \
      | while read -r p; do ! p_envhas "$p" "CONVEYOR_RELEASE_RUN=$2" || echo "$p"; done; } | sort -u
}
# A release run ended (relprocs()'s arguments): each of its processes told to end, then killed 10 s later if they
# have not, and killed again while one is left (one started meanwhile, or one still ending), for up to 2 s. Its sleeps
# carry no mark either (relprocs()).
relreap() { # <pid> <mark> [<pid left out>]
  local ps i
  ps=$(relprocs "$@") && [ -n "$ps" ] || return 0
  # shellcheck disable=SC2086 # one pid a word
  kill -TERM $ps 2>/dev/null
  # shellcheck disable=SC2086
  for ((i = 0; i < 100; i++)); do kill -0 $ps 2>/dev/null || break; env -u CONVEYOR_RELEASE_RUN sleep 0.1; done
  for ((i = 0; i < 20; i++)); do
    ps=$(relprocs "$@") && [ -n "$ps" ] || return 0
    # shellcheck disable=SC2086
    kill -KILL $ps 2>/dev/null; env -u CONVEYOR_RELEASE_RUN sleep 0.1
  done
}
# The record at the command's end: its state, and the reasons it printed to stderr (<file>; RELREASONS, lib/relrun.sh); an end relsuite() wrote before the coverage map keeps its time, which the Foreman's report and relfixes() (lib/fulltest.sh) go by. While the map's mark is set (coverage: "running"), the state stays the suite's and the end's state is kept as endState, which relcov() (lib/relcov.sh) as the map ends, the end after the map, `release-run stop` (releasestop(), lib/fulltest.sh) and the snapshot of a run killed meanwhile (suites(), lib/snapshot.sh) make the state when they take the mark off: a status post that failed after a passed suite makes the run refused only then.
relend() { # <exit> <stderr file>
  [ -n "$RELSTARTED" ] || return 0
  relrec --arg t "$(clock)" --argjson rc "$1" --rawfile e "$2" "$RELREASONS"' .ended = (.ended // $t)
    | .reasons = ($e | relreasons)
    | (if $rc == 0 then (if .step == "release" then "released" else "passed" end) elif .state | IN("failed", "not started", "waiting") then .state else "refused" end) as $s | if .coverage == "running" then .endState = $s else .state = $s | del(.endState) end'
}
# The command, its record kept; its stderr is printed once it ends, or sooner by relsaid().
relrun() { # <function> <version>
  local e rc
  e=$(mktemp) || { echo "conveyor: $1: no scratch file; nothing run" >&2; return 1; }; RELERR=$e RELSAID=0; exec {RELFD}>&2
  "$1" "$2" 2> "$e"; rc=$?
  relsaid; exec {RELFD}>&-; RELERR=''; relend "$rc" "$e"; rm -f "$e"
  [ -z "$RELSTARTED" ] || relreap $$ "$CONVEYOR_RELEASE_RUN" # the run's end ends every process of the run (relstart())
  return $rc
}
relsaid() { local s; [ -n "${RELERR:-}" ] && s=$(($(wc -c < "$RELERR"))) || return 0; tail -c +$((RELSAID + 1)) "$RELERR" | head -c $((s - RELSAID)) >&"$RELFD"; RELSAID=$s; } # the stderr relrun() holds and has not printed, printed now to its own stderr (relend()'s reasons still read it all); none held with no relrun()
# The newest vX.Y.Z tag, after the remote's branch and tags are fetched.
lasttag() { git tag -l 'v*' | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | sort -V | tail -n 1; }
# The mod on the oldest Claude Code its plugin says it supports (issue 772). When <commit> is a Claude Code plugin
# (.claude-plugin/plugin.json) and the commits since the newest vX.Y.Z tag (every file of <commit>, with no tag) change
# the mod (hooks/), its types (types/) or .claude-plugin/plugin.json, `claude plugin validate` runs on the plugin as it
# is packaged at <commit> (git archive) with the Claude Code version plugin.json's engines.claude-code names as its
# minimum (>=X.Y.Z). That version is installed by npm in $CARDS/release/claude-code-<X.Y.Z>, kept for the next
# release, apart from the machine's own claude, which it never replaces: its auto-updater is off. The record's minver
# says what was done: {version (null when skipped), state: passed, failed or skipped, why}. 0: passed or skipped;
# 1: validate failed (its output printed, as the release's reason) or could not run.
relminver() { # <command name> <commit>
  local n=$1 sha=$2 last ch pj min='' d c pkg out='' rc why=''
  last=$(lasttag)
  mrec() { relrec --arg v "$1" --arg s "$2" --arg w "$3" '.minver = {version: (if $v == "" then null else $v end), state: $s, why: $w}'; }
  if ! pj=$(git show "$sha:.claude-plugin/plugin.json" 2>/dev/null); then why="${sha:0:12} is not a Claude Code plugin (it has no .claude-plugin/plugin.json)"
  else
    if [ -n "$last" ]; then ch=$(git diff --name-only --no-renames "$last" "$sha" -- hooks types .claude-plugin/plugin.json)
    else ch=$(git ls-tree -r --name-only "$sha" -- hooks types .claude-plugin/plugin.json); fi || { echo "conveyor: $n: the files the commits since ${last:-the start} change could not be read, so the mod's check on its oldest Claude Code could not be made" >&2; return 1; }
    if [ -z "$ch" ]; then why="the commits since ${last:-the start} change no file of the mod (hooks/, types/, .claude-plugin/plugin.json)"
    elif ! min=$(jq -r '.engines["claude-code"] // ""' <<<"$pj" 2>/dev/null); then
      echo "conveyor: $n: .claude-plugin/plugin.json on ${sha:0:12} could not be read, so the mod's check on its oldest Claude Code could not be made" >&2; return 1
    elif [ -z "$min" ]; then why=".claude-plugin/plugin.json names no oldest Claude Code version (engines.claude-code)"
    elif ! [[ $min =~ ^\>=[[:space:]]*([0-9]+\.[0-9]+\.[0-9]+)$ ]]; then
      echo "conveyor: $n: .claude-plugin/plugin.json's engines.claude-code, $min, is not >=X.Y.Z, so the mod's check on its oldest Claude Code could not be made" >&2; mrec '' failed "engines.claude-code is not >=X.Y.Z"; return 1
    else min=${BASH_REMATCH[1]}; fi
  fi
  if [ -n "$why" ]; then echo "conveyor: $n: the mod is not validated on its oldest Claude Code: $why"; mrec '' skipped "$why"; return 0; fi
  d=$CARDS/release/claude-code-$min c=$CARDS/release/claude-code-$min/node_modules/.bin/claude
  # Its own copy, checked by the version it reports; one that is not that version is installed again.
  if ! { [ -x "$c" ] && [[ $(DISABLE_AUTOUPDATER=1 timeout 60 "$c" --version < /dev/null 2>/dev/null) == "$min "* ]]; }; then
    command -v npm > /dev/null || { echo "conveyor: $n: npm is not installed, so Claude Code $min could not be installed to validate the mod on it" >&2; mrec "$min" failed "npm is not installed"; return 1; }
    rm -rf "$d" && mkdir -p "$d" && out=$(timeout 600 npm install --prefix "$d" --no-save --no-audit --no-fund --loglevel=error "@anthropic-ai/claude-code@$min" < /dev/null 2>&1) && [ -x "$c" ] || {
      echo "conveyor: $n: Claude Code $min could not be installed in $d to validate the mod on it: $(tail -n 5 <<<"$out" | paste -sd ';' -)" >&2; mrec "$min" failed "Claude Code $min could not be installed"; return 1; }
  fi
  # RELPKG: the unpacked plugin, which a stop (relsig()) removes too, as its exit comes before the rm below.
  pkg=$(mktemp -d) && RELPKG=$pkg && git archive "$sha" | tar -x -C "$pkg" || { rm -rf "$pkg"; RELPKG=''; echo "conveyor: $n: the plugin at ${sha:0:12} could not be packaged to validate it on Claude Code $min" >&2; return 1; }
  out=$(DISABLE_AUTOUPDATER=1 timeout 300 "$c" plugin validate "$pkg" < /dev/null 2>&1); rc=$?
  rm -rf "$pkg"; RELPKG=''
  if [ $rc != 0 ] || grep -q '✘ Validation failed' <<<"$out"; then
    echo "conveyor: $n: the mod fails claude plugin validate on Claude Code $min, the oldest .claude-plugin/plugin.json supports (exit $rc), so the suite is not run and no status is posted:" >&2
    tail -n 40 <<<"$out" | sed "s/^/conveyor: $n: validate $min: /" >&2
    mrec "$min" failed "claude plugin validate failed on Claude Code $min"; return 1
  fi
  echo "conveyor: $n: the mod passes claude plugin validate on Claude Code $min, the oldest .claude-plugin/plugin.json supports"
  mrec "$min" passed "the commits since ${last:-the start} change ${ch%%$'\n'*}"
}
# The whole suite (test.full) on <commit>, in a worktree of it alone, its result posted on it as conveyor/release-suite,
# its files' results and times kept for the Tests page (suiterec(), lib/testlist.sh) and its results in the whole-suite
# record every whole-suite run shares (suitekeep(), lib/fulltest.sh). release-prep and release reuse that record (suitereuse()):
# with a pass of every file on <commit> itself (a full test run's, or Push landed's) it runs no test and posts the pass;
# with results on an ancestor it runs only some files (the suite's command is told the list by the file
# CONVEYOR_SUITE_FILES names), its record's reused naming that run and the files rerun; the others keep that run's ok.
# A red suite of release-prep: each failed case runs again alone one time on <commit> and is judged as the full test
# judges it (fulljudge(), lib/fulltest.sh), the record's alone keeping each with its rerun and verdict. One that
# passed its rerun is flaky (the flaky-test record, its source "release <version> <commit>") and blocks nothing:
# when every failed case is flaky, the suite passes, and its status and the record (cases [], failed 0) say so. Any
# other blocks the release.
# The most test files a parallel suite runs at once in this project on the machine it runs on: the control record's suiteAtOnce (floor: 4.0 as 4, which bash reads),
# at most that machine's test slots: a box over ssh's (SH_SLOTS, lib/suitehost.sh hostneeds()), else this machine's (slot_pool; relsuite's subshell holds none), as the suite.
relatonce() { # <command name>
  local at
  at=$(ctl | jq -e '.suiteAtOnce | floor') || { echo "conveyor: $1: the control record's suiteAtOnce cannot be read; nothing run" >&2; return 1; }
  { [ -n "$SH_SLOTS" ] || { slot_pool >/dev/null && SH_SLOTS=$SLOT_N; }; } && echo $((at < SH_SLOTS ? at : SH_SLOTS)) || { echo "conveyor: $1: the test slots cannot be read; nothing run" >&2; return 1; }
}
# Judge a non-zero release-prep suite run in relsuite(): cut a timeout (124) with fullcut() and no reruns; else run
# fulljudge() and promote to green only when every failed case is flaky and every file ran (no notRun, and
# files.done >= files.of when files.of is known). Reads/sets wt, sha, cmd, f, l, p, n, sr, rc, al and fl in relsuite().
reljudge() {
  local cut='' why=''
  if [ "$sr" = 124 ]; then
    cut=$(fullcut "$wt" "$cmd" "$f" "${TEST_TIMEOUT:-3600}") || cut='{}'
    al=$(jq -ce '.cases | arrays' <<<"$cut" 2>/dev/null) || al='[]'
    echo "conveyor: $n: $(jq -r '.reason // "stopped at its time limit"' <<<"$cut" 2>/dev/null); no case was rerun" >&2
    return
  fi
  # A file kept from the reused run passed: each case run alone is told so, as of a file that passed in this run.
  [ -z "$l" ] || f=$(jq -c --slurpfile l <(printf '%s' "$l") --rawfile run "$wt.files" '$l[0] as $l | .passed = ((.passed // []) + ([$l.files | to_entries[] | select(.value == "ok") | .key] - ($run | split("\n"))))' <<<"$f")
  # Each run alone below runs in this worktree, so it clears the suite's log folder and output: the record keeps the
  # suite's counts while they run (the Release panel's progress: lib/snapshot.sh suites()), and the suite's log
  # folder and output are put aside and back, so a failed release points to the suite's output, not a run alone's.
  relrec --slurpfile p <(printf '%s' "$p") '.counts = $p[0]'
  rm -rf "$wt.suitelog" "$wt.suitetest"; mv "$wt.testlog" "$wt.suitelog" 2>/dev/null; mv "$wt.test" "$wt.suitetest" 2>/dev/null
  al=$(fulljudge "$wt" "$sha" "$cmd" "$f" "release $(jq -r .version "$RELRUN")") && jq -e 'type == "array"' <<<"$al" > /dev/null || al='[]'
  rm -rf "$wt.testlog" "$wt.test"; mv "$wt.suitelog" "$wt.testlog" 2>/dev/null; mv "$wt.suitetest" "$wt.test" 2>/dev/null
  # Every failed case flaky passes the suite: only when the cases judged are at least those its runner named as failed,
  # so a failure the output names no case of is never passed over; and only when each file ran (no notRun of
  # testfails(), and files.done >= files.of when files.of is known).
  if jq -e --slurpfile p <(printf '%s' "$p") --slurpfile f <(printf '%s' "$f") \
    'length > 0 and length >= $p[0].failed and all(.verdict == "flaky") and ($f[0].notRun // []) == [] and ($p[0].files.of == null or ($p[0].files.done // 0) >= $p[0].files.of)' <<<"$al" > /dev/null; then
    rc=0; fl=$(jq -r 'map(.case) | join(", ")' <<<"$al")
    p=$(jq -c '.failed = 0 | .cases = [] | .timedout = [] | .files.failed = []' <<<"$p")
    echo "conveyor: $n: every failed case passed when run again on ${sha:0:12}, so the suite passes; judged flaky: $fl"
  else
    jq -r '.[] | "conveyor: '"$n"': \(.case): \(.verdict)\(if .line then " (\(.line))" else "" end): rerun \(.runs | join(", "))\(if .why then "; " + .why else "" end)"' <<<"$al" >&2
    if jq -e --slurpfile p <(printf '%s' "$p") 'length > 0 and length >= $p[0].failed and all(.verdict == "flaky")' <<<"$al" > /dev/null; then
      why=$(jq -rn --slurpfile p <(printf '%s' "$p") --slurpfile f <(printf '%s' "$f") \
        '[if ($f[0].notRun // []) != [] then "notRun: \($f[0].notRun | join(", "))" else empty end,
          if $p[0].files.of != null and ($p[0].files.done // 0) < $p[0].files.of then "files ended: \($p[0].files.done // 0) of \($p[0].files.of)" else empty end] | join("; ")')
      [ -z "$why" ] || echo "conveyor: $n: the suite was not promoted to green: $why" >&2
    fi
  fi
}
# 0: passed and posted; 1: failed (failure posted), or a step could not be done; 2: the pack names no test.full.
relsuite() { # <command name> <commit>
  local n=$1 sha=$2 cmd wt=$CARDS/release/wt rc sr sp state desc m0 m1 p l='' u=null f al='[]' fl='' at t0 wall='' st0=''
  packget test.full cmd || return 1
  [ -n "$cmd" ] || { echo "conveyor: $n: the pack names no full test suite (test.full); nothing run" >&2; return 2; }
  # The mod on its oldest Claude Code first: its failure stops the release, as a red test file does.
  relminver "$n" "$sha" || return 1
  # main as the suite starts: a card that lands while it runs moves it (the record's moved).
  m0=$(git rev-parse -q --verify "refs/heads/$BRANCH^{commit}" 2>/dev/null)
  # The machine the suite runs on started (lib/suitehost.sh), then the most files at once (the record's atOnce): 1 in serial mode; in parallel relatonce().
  relrec --arg s "$sha" '.sha = $s | del(.suiteResult, .suiteStarted)'; hoststart "$n" || return 1 # the record names the commit from the start, for the Board's line of the box's steps; a suiteResult kept by relstart() goes, as Pulse shows a box's counts once the record has one
  [ -n "$RELMODE" ] || RELMODE=$(ctl | jq -er '.suiteMode') || { echo "conveyor: $n: the control record's suiteMode cannot be read; nothing run" >&2; hostrelease "$n"; return 1; }
  at=1; [ "$RELMODE" != parallel ] || at=$(relatonce "$n") || { hostrelease "$n"; return 1; }
  relrec --arg s "$sha" --arg m "$m0" --arg md "$RELMODE" --argjson at "$at" '.sha = $s | .mode = $md | .atOnce = $at | .done = 0 | .failed = 0 | .cases = [] | .alone = [] | .moved = false | .reused = null | .main = (if $m == "" then null else $m end)'
  # The suite's command is told the run's mode (RELMODE), the whole run's and a rerun of some files alike, and the
  # suite record (SUITERUNS), whose times order its files in parallel mode, and the most files it runs at once.
  export CONVEYOR_SUITE_MODE=$RELMODE CONVEYOR_SUITE_RECORD=$SUITERUNS CONVEYOR_SUITE_AT_ONCE=$at
  hostsetup "$n" "$sha" && hostcheckout "$n" "$wt" "$sha" || return 1
  l=$(suitereuse "$wt" "$sha" release); rc=$?
  [ $rc != 2 ] || { git worktree remove --force "$wt" 2>/dev/null; hostrelease "$n"; echo "conveyor: $n: the worktree of ${sha:0:12} could not be put back on it after the changed-tests selection; nothing run" >&2; return 1; }
  if [ $rc = 3 ]; then
    # A pass of every file on this very commit (a full test run's, or Push landed's): nothing runs.
    rc=0; u=$(jq -c '{sha, time, ran: [], kept: (.files | length), machine}' <<<"$l")
    echo "conveyor: $n: reuses the green run of $(jq -r .time <<<"$l") on ${sha:0:12}; no test runs"
  else
    st0=$(clock); relrec --arg t "$st0" '.suiteStarted = $t'; if [ $rc = 0 ]; then # its tests start: the record's suiteStarted, for its line of $WHOLERUNS (wholerun(); a stop's, releasestop(): lib/fulltest.sh)
      echo "conveyor: $n: reruns the files that failed or changed since the suite run on $(jq -r '.sha[0:12]' <<<"$l") ($(wc -l < "$wt.files") listed) and reuses its other passes"
      CONVEYOR_SUITE_FILES=$wt.files hosttests "$wt" test.full; rc=$?
    # A whole run here (not a rerun of some files) makes a test map that is due again from its coverage (lib/testmap.sh
    # mapcovon(), maprefresh()); a run on another machine collects none. Its wall seconds are the Suite speed box's (suiterec()).
    else l=''; [ "$SH_KIND" != local ] || mapcovon "$wt" || :; t0=$EPOCHSECONDS; hosttests "$wt" test.full; rc=$?; wall=$(fullwall "$t0" "$rc"); mapcovoff; fi
    suiterec "$wt" release "$sha" "$wall"
    u=$(suitekeep "$wt" "$sha" "$rc" "$n" "$l") && [ -n "$u" ] || u=null
    # A run with some files only whose results could not be kept proves nothing of the others: it is no pass.
    [ -z "$l" ] || [ "$u" != null ] || [ $rc != 0 ] || { rc=1; echo "conveyor: $n: the rerun's results could not be read, so the passes of $(jq -r '.sha[0:12]' <<<"$l") are not reused" >&2; }
  fi
  relrec --slurpfile u <(printf '%s' "$u") '.reused = $u[0]'
  # The cases its runner named as ended; a red run whose runner named none has those its output names (testfails()), as
  # fulljudge() names them. p and al go to jq as files: many failed cases pass Linux's 128 KiB limit of one argument.
  p=$(suiteprog "$wt")
  # A run (not a whole pass reused, suitereuse() 3) that exited 0 without finishing every file it selected is incomplete: not a pass.
  [ -z "$st0" ] || [ $rc != 0 ] || ! jq -e '.files.of != null and (.files.done // 0) < .files.of' <<<"$p" > /dev/null 2>&1 \
    || { rc=1; echo "conveyor: $n: the suite exited 0 after only $(jq -r '.files.done // 0' <<<"$p") of $(jq -r '.files.of' <<<"$p") files; it is not a pass" >&2; }
  [ $rc = 0 ] || [ "$(jq .failed <<<"$p")" != 0 ] || p=$(testfails "$wt.test" "$rc" test.full | jq -c --slurpfile p <(printf '%s' "$p") --arg cmd "$cmd" \
    '$p[0] + {cases: [.files[]? | .file as $f | if (.cases // []) == [] then $f else .cases[] | if $f == $cmd or $f == "" then .name else "\($f): \(.name)" end end] | unique}
      | .failed = (.cases | length)' 2>/dev/null) || p=$(suiteprog "$wt")
  sr=$rc f='{"files":[]}'
  [ $rc = 0 ] || f=$(testfails "$wt.test" "$rc" test.full) || f='{"files":[]}'
  # `release` judges no case alone: it names each failed case with its line, and each failed file that names no case
  # with where it failed, read from the output's stacks (testfails()), so the failure can be read with no run again.
  [ $rc = 0 ] || [ "$n" = release-prep ] || jq -r --arg n "$n" --arg cmd "$cmd" '.files[]? | .file as $f
    | (if $f == $cmd or $f == "" then "" else "\($f): " end) as $p
    | if (.cases // []) == [] then "conveyor: \($n): failed: \($f)" + (if .at then " (at \(.at))" else "" end)
      else .cases[] | "conveyor: \($n): failed: \($p)\(.line)" end' <<<"$f" >&2
  [ $rc = 0 ] || [ "$n" != release-prep ] || [ -n "${SH_MISSING:-}" ] || reljudge
  m1=$(git rev-parse -q --verify "refs/heads/$BRANCH^{commit}" 2>/dev/null); sp=$rc # sp: the suite's result after the cases judged flaky; the coverage map goes by it, not by the status post (rc = 1 when that fails) or the raw result (sr); the record's suiteResult, as the run's end after the map (relrun()) makes the state refused when that fails
  relrec --slurpfile p <(printf '%s' "$p") --argjson mv "$([ "$m0" = "$m1" ] && echo false || echo true)" --arg st "$([ $rc = 0 ] && echo passed || echo failed)" --slurpfile al <(printf '%s' "$al") \
    '. + $p[0] | .moved = $mv | .state = $st | .suiteResult = $st | .alone = $al[0] | .rerun = null | del(.counts)'; [ -z "$st0" ] || wholerun release "$(jq -r '.version // ""' "$RELRUN" 2>/dev/null)" "$sha" "$(if [ $sp = 0 ]; then echo passed; elif [ $sr = 124 ]; then echo stopped; else echo failed; fi)" "$st0" "$p" "$al" "$RELMODE" "$at" || echo "conveyor: $n: its line of $WHOLERUNS could not be written" >&2 # its line of the whole-suite runs (lib/fulltest.sh), when its tests ran: a pass reused whole ran none
  [ "$m0" = "$m1" ] || echo "conveyor: $n: $BRANCH moved while the suite ran, from ${m0:0:12} to ${m1:0:12}: a card landed; the suite tested ${sha:0:12}"
  # The test map is of the suite run alone here: a red one, though its failed cases then passed alone, refreshes none.
  if [ "$SH_KIND" != local ]; then :; elif [ $sr = 0 ]; then maprefresh "$wt" || :; else mapstop "$wt" "the release's whole run failed"; fi
  # The status names the machine the tests ran on (SH_POST: a box by its kind, as a status is public; a devbox by its name); a pass reused whole, none.
  if [ $rc = 0 ] && [ "$u" != null ] && [ "$(jq '.ran | length' <<<"$u")" = 0 ]; then
    state=success desc=$(jq -r '"The whole suite (test.full) passed: reused the green run of \(.time) on \(.sha[0:12])"' <<<"$u")
  elif [ $rc = 0 ] && [ "$u" != null ]; then
    state=success desc=$(jq -r --arg m "$SH_POST" '"The whole suite (test.full) passed on \($m): reran \(.ran | length) files, reused \(.kept) passed files from \(.sha[0:12])"' <<<"$u")
  elif [ $rc = 0 ]; then state=success desc="The whole suite (test.full) passed on $SH_POST"
  else state=failure desc="The whole suite (test.full) failed on $SH_POST (exit $rc)"; fi
  # A status's description is at most 140 characters (GitHub): the record's alone names every case judged flaky.
  [ -z "$fl" ] || { desc+="; judged flaky: $fl"; desc=${desc:0:140}; }
  if ! gh_write api -X POST "repos/{owner}/{repo}/statuses/$sha" -f "state=$state" -f context=conveyor/release-suite -f "description=$desc" > /dev/null; then echo "conveyor: $n: the status of ${sha:0:12} could not be posted (the suite $([ $rc = 0 ] && echo passed || echo failed))" >&2; rc=1
  elif [ $rc = 0 ]; then echo "conveyor: $n: the whole suite passed on ${sha:0:12}; its status is posted"; else echo "conveyor: $n: the whole suite failed on ${sha:0:12} (exit $rc; its output is in $wt.test); a failing status is posted" >&2; fi
  # Its result posted and printed, a result that ends the run (release-prep's, or a failed one: release then refuses) is the run's end in the record, the map's mark (coverage: "running", which `release-run stop` and the Board go by: releasestop(), lib/fulltest.sh) written first so the run never reads as closed while the map is made; a run on any machine, then, when the suite passed, makes the coverage map on that machine (lib/relcov.sh); a failed suite makes none. The machine is then given back.
  relsaid; if [ "$n" = release-prep ] || [ $rc != 0 ]; then [ "$SH_KIND" = actions ] || ! relcovon || [ $sp != 0 ] || relrec '.coverage = "running"'; [ -z "${RELERR:-}" ] || relend $((rc != 0)) "$RELERR"; fi; if [ $sp = 0 ]; then relcov "$n" "$wt" "$sha"; elif relcovon; then echo "conveyor: $n: the whole suite failed, so no coverage map is made on ${sha:0:12}; a change runs by its area"; fi; hostfinish "$n"; git worktree remove --force "$wt" 2>/dev/null; [ $rc = 0 ]
}
releaseprep() { # <version>
  local v=$1 cmd sha last d out
  packget test.full cmd || return 1
  [ -n "$cmd" ] || { echo "conveyor: release-prep: the pack names no full test suite (test.full); nothing run" >&2; return 2; }
  relother release-prep "$v" && rellock release-prep "$v" || return $? # relother: before the lock and its hold (a push under way); relstart() checks again
  relstart release-prep "$v" || return 1
  # The commit `release` releases is the remote's head of the branch, and the tags are the remote's; with Merge PR release, the head of LANDING (relhead(), lib/push.sh), which relfixes() (lib/fulltest.sh) reads too.
  sha=$(relhead prep) && cireleaseprep "$sha" || return 1
  relversionwarn "$sha"
  if [ "$sha" = "$(git rev-parse -q --verify "refs/remotes/$REMOTE/$BRANCH^{commit}")" ]; then
    echo "conveyor: release-prep: the suite runs on $REMOTE/$BRANCH (${sha:0:12})"
  else
    echo "conveyor: release-prep: the suite runs on $REMOTE/$LANDING (${sha:0:12}), which release merges before it tags"
  fi
  last=$(lasttag); out=$(relscan "$sha" "$last") && relrec --slurpfile w <(printf '%s' "$out") "$RELREV"' .patternWarnings = ($w[0] + {rev: rev(.patternWarnings.rev?)})' && relscansaid "$out" # the diff scan since the tag (lib/relscan.sh): it never fails the run; on jq's input, not as an argument, whose size the system limits
  d=$( . "$HERE/lib/heals.sh" && healsdocsopen ) || d=''; echo "conveyor: release-prep: open entries of the docs list, by area: ${d:-none}" # only counted: the loop (with rules.docsweeps on) or `heals docs` files their docs sweep cards between releases (healssweep(), lib/heals.sh), so main holds still here
  out=$(relstyle "$sha") || { echo "conveyor: release-prep: $out, so no draft is written and the suite is not run" >&2; return 1; } # release.notesStyle (lib/relstyle.sh): refused before the draft and the suite
  d=$(relnotesfile "$v") # the notes release writes into its commit: kept when saved; none drafted for a head that holds them (committed by hand), which must keep to the style
  local from="from the issues and commits since $last"; [ -n "$last" ] || from='an overview from the README and docs, as no release is tagged yet'
  if [ -n "$(tr -d '[:space:]' 2>/dev/null < "$d")" ]; then echo "conveyor: release-prep: the release notes saved in $d are kept: no draft is written"
  elif [ -n "$(git show "$sha:docs/releases/$v.md" 2>/dev/null | tr -d '[:space:]')" ]; then
    out=$(git show "$sha:docs/releases/$v.md" | relnotesck "$sha" - "docs/releases/$v.md") \
      || { echo "conveyor: release-prep: docs/releases/$v.md on ${sha:0:12} breaks the release notes style, so the suite is not run and no status is posted: $(head -n 10 <<<"$out" | paste -sd ';' -)" >&2; return 1; }
    echo "conveyor: release-prep: ${sha:0:12} holds docs/releases/$v.md: no draft is written"
  else
    # The record's drafting, while the model writes the draft: the Board says "Drafting notes" from it, as only the checks
    # above tell an empty notes file on main from notes (openSaid(), .claude/dashboard/panels/release.js).
    relrec '.drafting = true'
    mkdir -p "${d%/*}" && rm -f "$d" "${d%.md}.sources.json" "${d%.md}.raw.md" && out=$(relnotes "$v" "$last" "$sha" "$d") \
      || { rm -f "$d" "${d%.md}.sources.json"; relrec 'del(.drafting)'; echo "conveyor: release-prep: the notes draft could not be written: $out; nothing run" >&2; return 1; }
    relrec 'del(.drafting)'
    [ -z "$last" ] || out+=" The issues and commits each line comes from are in ${d%.md}.sources.json."; echo "conveyor: release-prep: the notes draft, $from, is $d.$out The release of $v writes it into its release commit as docs/releases/$v.md."
  fi
  relsuite release-prep "$sha"
}
RELBY='' RELANY='' RELALLOW=() RELSKIP='' # release [--anyway] [--allow-commit <sha>]... --by <who>: the owner's choices, and who made them (RELSKIP: release-run skip, relskip(), lib/relskip.sh)
# Merge PR release: after release's merge of pull request <n> (prmerge()), main here must hold the merge commit GitHub
# or the paired forge says it made. When it does not, prmain() (lib/push.sh) is tried once more: a fetch made just after the merge can read
# origin's default branch from before it (prff() then moves nothing and fails nothing), and a fetch or move that
# failed leaves main behind too. Prints the merge commit, or why main here is not at it.
relatmerge() { # <n>
  local m h x='' who=GitHub
  if _push_use_forge; then
    who="the forge"
    m=$(jq -cn --argjson n "$1" '{number: $n}' | TRACKER_TIMEOUT=20 tracker_call forge.pr_view - 2>/dev/null \
      | jq -er '.mergeCommit.oid | strings' 2>/dev/null)
  else
    m=$(gh_run --timeout 20 pr view "$1" --json mergeCommit < /dev/null 2>/dev/null | jq -er '.mergeCommit.oid | strings' 2>/dev/null)
  fi \
    || { echo "pull request #$1 is merged, but $who did not give its merge commit, so it is not known that $BRANCH here is at it"; return 1; }
  ! git merge-base --is-ancestor "$m" HEAD 2>/dev/null || { echo "$m"; return 0; }
  x=$(prmain) || :
  ! git merge-base --is-ancestor "$m" HEAD 2>/dev/null || { echo "$m"; return 0; }
  h=$(git rev-parse -q --verify HEAD) || h=''
  echo "pull request #$1 is merged as ${m:0:12}, but $BRANCH here is behind it, at ${h:0:12}, after one more try to bring it there: ${x:-$REMOTE/$BRANCH as fetched is not at the merge yet}"; return 1
}
release() { # <version>
  local v=$1 sha last c rc out terms m='' name t state st notes=docs/releases/$1.md why=() red='' body='' known='' a f allow=() passed=() cov='' pmode nt='' skipat='' saved='' src
  local P=$RELPLUGIN M=$RELMARKET tested=${CONVEYOR_RELEASE_SHA-} at=refs/remotes/$REMOTE/$BRANCH pr='' ran='' pl pm=() retest=${CONVEYOR_RELEASE_RETEST-} # pm: the plugin's two files, none for a project that is not a plugin; retest: 1 in `release-run deploy again`
  [ -z "${CONVEYOR_RELEASE_SHA+x}" ] || [ -n "$tested" ] || tested=none; unset CONVEYOR_RELEASE_SHA CONVEYOR_RELEASE_RETEST # set by the Board with no commit: nothing passed
  relother release "$v" && rellock release "$v" || return 1 # relother: before the lock and its hold (a push under way); relstart() checks again
  relstart release "$v" || return 1
  git fetch -q "$REMOTE" "+refs/heads/$BRANCH:refs/remotes/$REMOTE/$BRANCH" 'refs/tags/v*:refs/tags/v*' < /dev/null \
    && sha=$(git rev-parse -q --verify 'HEAD^{commit}') \
    || { echo "conveyor: release: refused, nothing tagged or released: $REMOTE/$BRANCH or the checkout's HEAD could not be read" >&2; return 1; }
  # Merge PR release (prmergerule(), lib/push.sh): with the pull request of Land as pr open, what is released is the head
  # of LANDING it merges (release-prep ran the suite there), and every check below, the suite's too, reads that commit.
  # The pull request is merged only once none of them refuses (prmerge(), below): a refused release merges nothing. With
  # origin's default branch holding a commit LANDING lacks, the merge would hold files no check read: refused.
  if [ "$(landas 2>/dev/null)" = pr ]; then
    out=$(landingprs) && pr=$(jq -er '.[0].number // ""' <<<"$out" 2>/dev/null) \
      || { echo "conveyor: release: refused, nothing tagged or released: the open pull request from $LANDING could not be read: ${out:0:600}" >&2; return 1; }
    if [ -n "$pr" ] && [ "$(prmergerule 2>/dev/null)" != release ]; then
      relbranch "$at" "$pr" >/dev/null || return 1
      pr=''
    elif [ -n "$pr" ]; then
      git fetch -q "$REMOTE" "+refs/heads/$LANDING:refs/remotes/$REMOTE/$LANDING" < /dev/null && at=refs/remotes/$REMOTE/$LANDING \
        || { echo "conveyor: release: refused, nothing tagged or released: $REMOTE/$LANDING could not be read" >&2; return 1; }
      git merge-base --is-ancestor "refs/remotes/$REMOTE/$BRANCH" "$at" \
        || why+=("$REMOTE/$BRANCH holds a commit $LANDING lacks, so the merge of pull request #$pr would hold files no check read")
    fi
  fi
  # Fast-forward a clean local $BRANCH that is behind $REMOTE/$BRANCH (e.g. after a GitHub-UI merge when prsync() did
  # not run, failed transiently, or skipped while RELHOLD was held). Never move past CONVEYOR_RELEASE_SHA when set.
  if [ -z "$pr" ] && [ "$(git symbolic-ref -q HEAD)" = "refs/heads/$BRANCH" ] \
    && f=$(git rev-parse -q --verify "$at^{commit}" 2>/dev/null) && [ "$sha" != "$f" ] \
    && { [ -z "$tested" ] || [ "$tested" = "$f" ]; } \
    && git merge-base --is-ancestor "$sha" "$f" 2>/dev/null \
    && st=$(git status --porcelain --untracked-files=no) && [ -z "$st" ]; then
    if out=$(locked prff "$f"); then
      echo "conveyor: release: fast-forwarded $BRANCH from ${sha:0:12} to ${f:0:12} ($REMOTE/$BRANCH)"
      sha=$(git rev-parse -q --verify 'HEAD^{commit}') || sha=''
    else
      why+=("$BRANCH here could not be brought to $REMOTE/$BRANCH: $out")
    fi
  fi
  [ "$(git symbolic-ref -q HEAD)" = "refs/heads/$BRANCH" ] && [ "$sha" = "$(git rev-parse -q --verify "$at^{commit}")" ] \
    || why+=("the checkout is not on $BRANCH at the head of ${at#refs/remotes/}")
  if ! st=$(git status --porcelain --untracked-files=no); then why+=("the checkout's status could not be read"); elif [ -n "$st" ]; then why+=("the checkout has uncommitted changes"); fi
  # The Board's Release (releasego()): the commit its release-prep tested. A card landed since: refused, the record
  # moved, for the owner to press Run again on the new main.
  if [ -n "$tested" ] && [ "$tested" != "$sha" ]; then
    why+=("$BRANCH moved while the suite ran, from ${tested:0:12} to ${sha:0:12}: a card landed; press Run again on the new main")
    relrec '.moved = true'
  fi
  last=$(lasttag)
  if out=$(reltagged "$v"); then why+=("$out")
  elif [ -n "$last" ] && [ "$(printf '%s\n' "${last#v}" "$v" | sort -V | tail -n 1)" != "$v" ]; then why+=("the version $v is not higher than the newest release, $last")
  fi
  local style=ok; out=$(relstyle "$sha") || { why+=("$out"); style=''; } # release.notesStyle (lib/relstyle.sh): refused before the suite; the notes are then not checked by a style it cannot read
  src=$(relnotesfile "$v") # the notes: those saved in the state folder, which the release commit writes as $notes; with none saved, the $notes the commit holds, as it is
  if out=$(relnonotes "$v" "$sha" "${sha:0:12}"); then why+=("$out")
  elif { [ -n "$(tr -d '[:space:]' 2>/dev/null < "$src")" ] && nt=$(cat "$src") && saved=$src; } || { src=$notes && nt=$(git show "$sha:$notes"); }; then
    [ -z "$style" ] || out=$(printf '%s\n' "$nt" | relnotesck "$sha" - "$src") || why+=("the release notes break the release notes style: $(head -n 10 <<<"$out" | paste -sd ';' -)")
  else why+=("the release notes $src could not be read"); fi
  relloose() { [ -n "$saved" ] && { [ -e "$notes" ] || [ -L "$notes" ]; } && ! git cat-file -e "$sha:$notes" 2>/dev/null; }; ! relloose || why+=("$notes is in the checkout but not in ${sha:0:12}, and release would write the notes saved in $saved over it: move it out of the checkout") # saved notes are written over $notes: one in the checkout and not in the commit (written by hand) would be lost; read again after the suite
  # --allow-commit: a commit named by the owner whose hits the commit check passes over, only when it is already on
  # $REMOTE/$BRANCH, or the LANDING head released (pushed history, which only a rewrite could change). The tracked-files check passes over nothing.
  for a in "${RELALLOW[@]}"; do
    if ! f=$(git rev-parse -q --verify "$a^{commit}"); then why+=("--allow-commit $a: there is no such commit")
    elif ! git merge-base --is-ancestor "$f" "$at"; then why+=("--allow-commit $a: ${f:0:12} is not on ${at#refs/remotes/}, so its hits are not passed over")
    else allow+=("$f"); fi
  done
  terms=$(termsfile); pmode=$(privmode) # the privacy check runs only when the repository is public on GitHub (privmode()): nothing of a private one is public, so its notes, tracked files and commits are not checked
  if [ "$pmode" = public ] && [ -z "$terms" ] && termsnamed; then why+=("the host file's terms file cannot be read, so the privacy check cannot be made")
  # The notes, which the GitHub release publishes: notes saved in the state folder are no tracked file, so they are checked here; committed notes are with the tracked files.
  elif [ "$pmode" = public ] && [ -n "$nt" ] && [ -n "$saved" ] && ! out=$(printf '%s\n' "$nt" | "$HERE/privacy/check.sh" ${terms:+--terms "$terms"} - 2>&1); then
    why+=("the privacy check finds something in the release notes, $src, which the GitHub release publishes: $(head -n 5 <<<"$out" | paste -sd ';' -)")
  fi
  if [ "$pmode" = public ] && ! { [ -z "$terms" ] && termsnamed; }; then
    relprivacy "$sha" "$last" "$terms"
  fi
  if ! pl=$(git ls-tree --name-only "$sha" -- "$P" "$M"); then why+=("the files of ${sha:0:12} could not be listed, so it is not known whether it is a Claude Code plugin")
  elif relplugin "$pl"; then pm=("$P" "$M"); name=$(jq -r .name "$P" 2>/dev/null) && [ -n "$(jq --arg n "$name" '.plugins[] | select(.name == $n)' "$M" 2>/dev/null)" ] || why+=("$M has no entry for the plugin $P names")
  elif [ -n "$pl" ]; then why+=("${sha:0:12} tracks $pl but not $([ "$pl" = "$P" ] && echo "$M" || echo "$P"): a Claude Code plugin tracks both, and a project that is not one tracks neither"); fi # neither: no version or marketplace pin is written
  # Over a red suite: only release-prep's failed suite of this version on this very commit (the record's red).
  if [ -n "$RELANY" ]; then
    red=$(jq -ce '.red | objects' "$RELRUN" 2>/dev/null) || red=''
    if [ -z "$red" ]; then why+=("--anyway: release-prep's suite of $v did not run and fail on ${sha:0:12}, so there is no failed suite to release over: run release-prep $v")
    elif [ "$(jq -r .sha <<<"$red")" != "$sha" ]; then
      why+=("--anyway: release-prep's suite of $v failed on $(jq -r '.sha[0:12]' <<<"$red"), not on ${sha:0:12}: $BRANCH moved since; run release-prep $v again"); red=''
    else
      # The section the GitHub release's body gets: who, and the failed files and cases. It is published, so the
      # privacy check reads it here, before anything is tagged or pushed (gh_write would refuse it after the push).
      known=$(jq -r --arg v "$v" --arg by "$RELBY" '"\n## Known test failures\n\n\($v) was released over a failed suite by \($by): the whole suite failed on \(.sha[0:12]).\n"
        + (if .files == [] then "" else "\nFailed files:\n\n" + (.files | map("- \(.)\n") | join("")) end)
        + (if .cases == [] then "" else "\nFailed cases:\n\n" + (.cases | map("- \(.)\n") | join("")) end)' <<<"$red") \
        || why+=("--anyway: the Known test failures section could not be made from release-prep's record")
    fi
  fi
  [ -z "$RELSKIP" ] || skipat=$(clock) || why+=("release-run skip: the time of the release could not be read")
  if [ -n "$known" ] && [ "$pmode" = public ] && ! { [ -z "$terms" ] && termsnamed; }; then
    out=$(printf '%s\n' "$known" | "$HERE/privacy/check.sh" ${terms:+--terms "$terms"} - 2>&1) \
      || why+=("--anyway: the privacy check finds something in --by or the failed files and cases, which the release notes would publish: $(head -n 5 <<<"$out" | paste -sd ';' -)")
  fi
  if [ ${#why[@]} != 0 ]; then printf 'conveyor: release: refused, nothing tagged or released: %s\n' "${why[@]}" >&2; return 1; fi
  relprivacy_report "$last"
  [ ${#passed[@]} = 0 ] || echo "conveyor: release: the privacy check passes over its hits in ${passed[*]}, on $REMOTE/$BRANCH, by $RELBY"
  # The suite last: it takes the longest, and a refusal above needs none of it. release-run skip runs none, and posts no status.
  if [ -n "$RELSKIP" ]; then echo "conveyor: release: $v goes out without the test suite, remote CI checks or the deployment test on ${sha:0:12}, by $RELBY"
  elif [ -n "$red" ]; then
    # No suite runs and no status is posted: conveyor/release-suite stays the failure release-prep posted.
    echo "conveyor: release: $v goes out over the failed suite on ${sha:0:12}, by $RELBY; $(jq -r '"failed files: \(if .files == [] then "none named" else .files | join(", ") end); failed cases: \(if .cases == [] then "none named" else .cases | join(", ") end)"' <<<"$red")"
  else
    state=$(relsuitestate "$sha")
    if [ "$state" = success ]; then
      # The record names the commit the pass is of; its cases, suite result, mode, files at once, machine and flaky verdicts are known
      # only from a run of that commit kept above.
      relrec --arg s "$sha" 'if .sha == $s then . else .sha = $s | .done = 0 | .failed = 0 | .cases = [] | .reused = null | .mode = null | .atOnce = null | .machine = null | .alone = [] | del(.suiteResult, .suiteStarted) end'
      echo "conveyor: release: the whole suite passed on ${sha:0:12} (release-prep's status); it is not run again"
    else cireleasepresuite "$sha" || return 1; relsuite release "$sha" || { echo "conveyor: release: refused, nothing tagged or released: the whole suite did not pass on ${sha:0:12}" >&2; return 1; }; fi
  fi
  # The deployment test, whose wait lets cards land (lib/reldeploy.sh): before the last reads of what can change meanwhile.
  reldeploy "$sha" "${at#"refs/remotes/$REMOTE/"}" "$retest" || return 1
  [ "$pmode" = public ] || [ "$(privmode fresh)" != public ] || { echo "conveyor: release: refused, nothing tagged or released: after the suite, GitHub says the repository is public, or could not say, so the privacy check did not read its notes, tracked files and commits: run release $v again" >&2; return 1; } # Unchecked text goes out only when GitHub says the repo is private (privmode fresh).
  cireleasegate "$sha" "$pr" || return 1
  [ "$(git rev-parse -q --verify HEAD)" = "$sha" ] && st=$(git status --porcelain --untracked-files=no) && [ -z "$st" ] && ! relloose \
    || { echo "conveyor: release: refused, nothing tagged or released: the checkout moved or changed while the suite ran (with notes saved, a $notes not in the commit is a change: move it out), or its status could not be read" >&2; return 1; }
  # Merge PR release: every check passed on the head of LANDING, so the pull request is merged now, main here brought
  # to the merge (exit 3: an issue or main not brought in line after it), and the release is made on the merge GitHub
  # made, or on a commit after it that origin's main reached first (relatmerge(): refused when main here is still behind
  # it), which must hold the files checked. Only $pr, the
  # one read above, is merged (exit 2 when another is open now), so the merge checked is the one made.
  if [ -n "$pr" ]; then
    out=$(prmerge release "$pr" "" "$sha" 2>&1); rc=$?
    [ $rc = 0 ] || [ $rc = 3 ] || { echo "conveyor: release: refused, nothing tagged or released: the landing pull request was not merged: ${out:0:600}" >&2; return 1; }
    printf '%s\n' "$out"
    m=$(relatmerge "$pr") || { echo "conveyor: release: refused, nothing tagged or released: $m" >&2; return 1; }
    t=$(git rev-parse -q --verify 'HEAD^{commit}') && git merge-base --is-ancestor "$sha" "$t" && [ "$(git rev-parse "$t^{tree}")" = "$(git rev-parse "$sha^{tree}")" ] \
      && st=$(git status --porcelain --untracked-files=no) && [ -z "$st" ] \
      || { echo "conveyor: release: refused, nothing tagged or released: pull request #$pr is merged, but the checkout is not at a merge holding the files checked on ${sha:0:12}, or its status could not be read" >&2; return 1; }
    ran=$sha sha=$t # ran: the commit the suite passed on, for release.after (relafter())
  fi
  # A step that fails undoes what was made here: the tag, the commits, and the changes of the plugin's two files (a plugin only), of the notes (saved), of the files release.versionCommand changed (relversion()) and of the coverage map (relcovput()), nothing else.
  relundo() { git tag -d "v$v" > /dev/null 2>&1; git reset -q "$sha" && { [ ${#pm[@]} = 0 ] || git checkout -q "$sha" -- "${pm[@]}"; }; [ -z "$saved" ] || git checkout -q "$sha" -- "$notes" 2>/dev/null || rm -f "$notes"; relversionundo "$sha"; [ -z "$cov" ] || relcovundo "$sha"; }
  relset() { jq "${@:2}" "$1" > "$1.new" && mv "$1.new" "$1"; } # <file> <jq arguments>
  # The release commit: the plugin's version and pin, the notes saved in the state folder as $notes (over the commit's, if any; the text checked above, nt, not an edit saved since), the files release.versionCommand changed (RELVF), and the coverage map; made only when one of them changes.
  { [ ${#pm[@]} = 0 ] || { relset "$P" --arg v "$v" '.version = $v' && relset "$M" --arg n "$name" --arg r "v$v" '(.plugins[] | select(.name == $n) | .source) |= (.ref = $r | del(.sha))'; }; } \
    && { [ -z "$saved" ] || { mkdir -p "${notes%/*}" && printf '%s\n' "$nt" > "$notes" && git add -- "$notes"; }; } \
    && relversion "$v" "$terms" "${pm[*]}" && relvcheck && cov=$(relcovput "$sha" "$terms") && { [ -z "${pm[*]}$cov$saved${RELVF[*]}" ] || git diff --quiet HEAD -- "${pm[@]}" ${saved:+"$notes"} ${cov:+"$cov"} "${RELVF[@]}" || git commit -q -m "Release $v" -- "${pm[@]}" ${saved:+"$notes"} ${cov:+"$cov"} "${RELVF[@]}"; } && git tag -a "v$v" -m "Release $v" && t=$(git rev-parse HEAD) \
    && { [ ${#pm[@]} = 0 ] || { relset "$M" --arg n "$name" --arg s "$t" '(.plugins[] | select(.name == $n) | .source.sha) = $s' \
    && git commit -q -m "Release $v: the marketplace pins v$v at its commit" -- "$M"; }; } \
    || { relundo; echo "conveyor: release: the release commits or the tag could not be made; they are undone, nothing pushed" >&2; return 1; }
  git push -q --atomic "$REMOTE" "HEAD:refs/heads/$BRANCH" "refs/tags/v$v" < /dev/null \
    || { relundo
      # The base the release commits were made on ($sha): the merge, or a commit after it with the files checked.
      if [ -n "$m" ]; then c='that merge'; [ "$sha" = "$m" ] || c="${sha:0:12}, a commit after that merge"
        echo "conveyor: release: $BRANCH and v$v could not be pushed: this release's merge of pull request #$pr moved $REMOTE/$BRANCH to ${m:0:12}, and the release commits were made on $c (did $REMOTE/$BRANCH move again since?); the release commits and the tag are undone, nothing released, and the pull request stays merged" >&2
      else echo "conveyor: release: $BRANCH and v$v could not be pushed (did $REMOTE/$BRANCH move?); the release commits and the tag are undone, nothing released" >&2; fi; return 1; }
  # Pushed, the release is out: the record says it went over the failed suite, or passed over named commits, and who said so. Then the pack's release.after runs, once (lib/relafter.sh).
  [ ${#passed[@]} = 0 ] || relrec --arg by "$RELBY" --argjson c "$(printf '%s\n' "${passed[@]}" | jq -Rn '[inputs]')" '.allowed = {by: $by, commits: $c}'; relafter "$v" "$t" "${ran:-$sha}" "$(if [ -n "$RELSKIP" ]; then echo skipped; elif [ -z "$red" ]; then echo success; else echo failure; fi)"
  # Its GitHub release's body is the notes, then with --anyway the Known test failures section (known), in a scratch file outside the cards folder (gh_write writes that folder's path as <cards>).
  [ -z "$red" ] || relrec --arg by "$RELBY" '.anyway = (.red + {by: $by})'
  # No suite ran: the record drops an earlier suite relstart() kept, which the Foreman would show against this commit.
  [ -z "$RELSKIP" ] || relrec --arg by "$RELBY" --arg at "$skipat" --arg s "${ran:-$sha}" '. + {skipped: {by: $by, at: $at, ci: true}, sha: $s, mode: null, atOnce: null, machine: null, done: 0, failed: 0, cases: [], alone: [], rerun: null, moved: false, reused: null, red: null} | del(.suiteResult, .suiteStarted, .files, .timedout, .counts)'
  [ -z "$known" ] || { body=$(mktemp) && { cat "$notes" && printf '%s\n' "$known"; } > "$body"; } \
    || { rm -f "$body"; echo "conveyor: release: v$v is pushed, but its GitHub release's body could not be written: make it from the tag with $notes and a $(sed -n '2s/^## //p' <<<"$known") section as its body" >&2; return 1; }
  gh_write release create "v$v" --verify-tag --title "$v" --notes-file "${body:-$notes}" < /dev/null; rc=$?
  [ -z "$body" ] || rm -f "$body"
  [ $rc = 0 ] || { echo "conveyor: release: v$v is pushed, but its GitHub release could not be made: make it from the tag with $notes$([ -z "$known" ] || echo " and a $(sed -n '2s/^## //p' <<<"$known") section") as its body" >&2; return 1; }
  echo "conveyor: release: v$v is released at ${t:0:12}${red:+, over a failed suite by $RELBY}${RELSKIP:+, without the test suite, remote CI checks or the deployment test, by $RELBY}${RELAFTER:+; $RELAFTER}"
}
# The Board's Release: release-prep, then on its pass release, in the background (above). Without prep, when the
# record (the newest run) is a passed release-prep of <version> on main's head, main not moved since, and with
# --machine local of no box, run or reused: release alone, told that commit. With anyway (Release anyway): release --anyway --by <who> alone,
# and this shell waits for its end, CONVEYOR_RELSKIP_WAIT seconds at most (30 when not set; relskipgo() leaves it unset
# to wait until skip ends), through the FIFO end in a folder of its own under $CARDS/release (relwaitfifo(),
# relwaitend(), lib/relskip.sh), which the run writes its exit to and removes: ended, run.log is printed (on stderr when
# it failed) and this shell ends as the run did; still running, one line says so.
releasego() { # <version> [prep: release-prep alone | anyway <who> | again: `release-run deploy again`]
  local ok='' lk d='' re='' log=$CARDS/release/run.log RDOWN=() # log: prep.log beside a release that waits, whose own output goes on in run.log; re: 1 for again; RDOWN: its --allow-commit arguments (rd_again(), lib/reldeploy.sh)
  # The release lock, taken here, before run.log is opened, and kept by the run's process (CONVEYOR_RELEASE_LOCK, its
  # descriptor, for its release-prep and release, rellock()): a second release-run, while the first waits for its
  # hold (a push under way), is refused, and does not wait behind it nor write over its run.log.
  relother release-run "$1" || return 1; { exec {lk}>>"$CARDS/release/lock"; } 2>/dev/null || { echo "conveyor: release-run: its lock could not be made; nothing run" >&2; return 1; }
  { flock -n "$lk" && ! relpreps; } || { [ "${2:-}" = prep ] && relbeside && exec {lk}>&- && lk=$RELPREPLK log=$CARDS/release/prep.log; } || { exec {lk}>&-; echo "conveyor: release-run: release-prep or release is already running; this one is not started" >&2; return 2; }; relother release-run "$1" || { exec {lk}>&-; return 1; } # here, not only in run.log; and before the lock (above), as a lock taken for a moment refuses the release-run relfixes() starts a waiting run with
  if [ "${2:-}" = again ]; then # what it runs is read under the lock: rd_again(), lib/reldeploy.sh
    rd_again "$1" || { exec {lk}>&-; return 1; }; ok=$RDSHA re=1
    if [ -n "$RDBY" ]; then set -- "$1" anyway "$RDBY"; else set -- "$1"; fi
  else [ -n "${2:-}" ] || { ok=$(jq -er --arg v "$1" 'select(.step == "release-prep" and (.endState // .state) == "passed" and .version == $v and .moved == false and (env.CONVEYOR_RELEASE_MACHINE != "local" or ((.machine.kind // "local") == "local" and ((.reused.kept // 0) == 0 or (.reused.machine // "local") == "local")))) | .sha | strings' "$RELRUN" 2>/dev/null) \
    && [ "$ok" = "$(git rev-parse -q --verify "refs/heads/$BRANCH^{commit}" 2>/dev/null)" ] || ok=''; }; fi
  if [ "${2:-}" = anyway ]; then relwaitfifo anyway 30 || { exec {lk}>&-; return 1; }; d=$RELWAITDIR; fi
  # 1<>: the FIFO opened read-write, so a run that ends after this shell stopped waiting does not block on it.
  ( trap '' HUP; [ -z "$d" ] || { exec {RELWAITFD}<&-; trap 'echo $? 1<> "$d/end"; rm -rf "$d"' EXIT; }; exec {LOGFD}>&- && exec {LOGFD}>&2
    export CONVEYOR_RELEASE_PID=$BASHPID CONVEYOR_RELEASE_LOCK=$lk
    # A full run (no prep, no anyway) says so in its record (relstart()); no other run carries an outer value.
    if [ -z "${2:-}" ]; then export CONVEYOR_RELEASE_FULL=1; else unset CONVEYOR_RELEASE_FULL; fi
    # The release hold, from before release-prep to the end of release (also between the two: a card landed there moved
    # main under the release); they inherit it.
    relhold release-run "$1" || exit 1
    export CONVEYOR_RELEASE_HOLD=$RELHOLD CONVEYOR_RELEASE_HOLD_FDS=$RELHOLDFDS
    # release is told the commit release-prep's suite passed on, so a main that moved meanwhile is refused, never run
    # and released again without the owner's second press.
    if [ "${2:-}" = anyway ]; then CONVEYOR_RELEASE_RETEST=$re bash "$HERE/conveyor.sh" release "$1" --anyway --by "$3" "${RDOWN[@]}"
    elif [ -n "$ok" ]; then CONVEYOR_RELEASE_SHA=$ok CONVEYOR_RELEASE_RETEST=$re bash "$HERE/conveyor.sh" release "$1" "${RDOWN[@]}"
    else bash "$HERE/conveyor.sh" release-prep "$1" ${RELMODE:+"--$RELMODE"} && [ "${2:-}" != prep ] && CONVEYOR_RELEASE_SHA=$(jq -r '.sha // ""' "$RELRUN") CONVEYOR_RELEASE_RETEST=$re bash "$HERE/conveyor.sh" release "$1" "${RDOWN[@]}"; fi ) >"$log" 2>&1 < /dev/null 8>&- &
  exec {lk}>&- # the run's process holds the lock now
  if [ -n "$d" ] && relwaitend; then
    if [ "$RELWAITRC" = 0 ]; then cat "$CARDS/release/run.log"; else cat "$CARDS/release/run.log" >&2; fi
    return "$RELWAITRC"
  fi
  if [ "${2:-}" = prep ]; then echo "conveyor: release-run: release-prep $1 is running, and nothing is released; its output is in $log"
  elif [ "${2:-}" = anyway ]; then echo "conveyor: release-run: release $1 is running over release-prep's failed suite, by $3; its output is in $CARDS/release/run.log"
  elif [ -n "$ok" ]; then echo "conveyor: release-run: release $1 is running, with the suite that passed on ${ok:0:12}; its output is in $CARDS/release/run.log"
  else echo "conveyor: release-run: release-prep $1 is running, then release $1 once its suite passes; their output is in $CARDS/release/run.log"; fi
}
# `release-run stop [<version> | <since>]`: releasestop() (lib/fulltest.sh); with either, only that run is stopped (<since>: only the wait of the run that began then).
shift
if [ "$CMD_ARG" = release ]; then
  RELUSE='usage: conveyor.sh release <version: X.Y.Z> [--anyway] [--allow-commit <sha>]... [--by <who>: with --anyway or --allow-commit]'
  [ "${1:-}" != --help ] || { echo "$RELUSE"; echo "$RELHELP"; exit 0; }
  # --anyway: the owner's release over release-prep's failed suite; --allow-commit <sha> (any number): a pushed commit
  # whose privacy hits the owner passes over. Either needs --by <who>, a name of one line, and --by needs one of them.
  ver=${1:-}; shift
  while [ $# -gt 0 ]; do
    if [ "$1" = --anyway ]; then RELANY=1; shift
    elif [ $# -ge 2 ] && [ "$1" = --allow-commit ] && [[ $2 =~ ^[0-9a-f]{7,40}$ ]]; then RELALLOW+=("$2"); shift 2
    elif [ $# -ge 2 ] && [ "$1" = --by ] && [[ $2 == *[![:space:]]* && $2 != *$'\n'* ]]; then RELBY=$2; shift 2
    else break; fi
  done
  [ $# = 0 ] && { [ -n "$RELBY" ] && [ -n "$RELANY${RELALLOW[*]}" ] || [ -z "$RELBY$RELANY${RELALLOW[*]}" ]; } \
    && [[ $ver =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] || { printf '%s\n%s\n' "$RELUSE" "$RELHELP" >&2; exit 2; }
  testconfigured release || exit $?
  relrun release "$ver"
elif [ "$CMD_ARG" = release-run ]; then
  if [ "$*" = stop ] || { [ $# = 2 ] && [ "$1" = stop ] && [[ $2 =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$|^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]]; }; then releasestop "${2:-}"
  # skip's --allow-commit <sha> (any number, after --by): pushed commits whose privacy hits the owner passes over, as release's.
  elif [ $# -ge 4 ] && [ "$1" = skip ] && [[ $2 =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] && [ "$3" = --by ] && [[ $4 == *[![:space:]]* && $4 != *$'\n'* ]] \
      && { sa=("${@:5}"); while [ ${#sa[@]} -ge 2 ] && [ "${sa[0]}" = --allow-commit ] && [[ ${sa[1]} =~ ^[0-9a-f]{7,40}$ ]]; do RELALLOW+=("${sa[1]}"); sa=("${sa[@]:2}"); done; [ ${#sa[@]} = 0 ]; }; then
    RELSKIP=1 RELBY=$4; mkdir -p "$CARDS/release" || exit 1; if [ -n "${CONVEYOR_RELSKIP_RUN:-}" ]; then unset CONVEYOR_RELSKIP_RUN; relskip "$2"; else relskipgo "$@"; fi # the caller's call starts the run's own (relskipgo(), lib/relskip.sh)
  elif [ "$*" = atonce ] || [ "$*" = 'atonce --machine local' ]; then
    # With --machine local: the number of a run here, as `release-run ... --machine local` runs it, whatever the rule says.
    if [ $# = 3 ]; then export CONVEYOR_RELEASE_MACHINE=local; else unset CONVEYOR_RELEASE_MACHINE; fi
    hostrule release-run && hostslots release-run && relatonce release-run
  elif [ $# -ge 2 ] && [ "$1" = fixcards ] && [[ $2 =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] \
      && { [ $# = 2 ] || { [ "$3" = deploy ] && { [ $# = 3 ] || { [ $# = 4 ] && [[ $4 =~ ^release-[0-9.]+-[0-9]+-[0-9]{8}T[0-9]{6}Z$ ]]; }; }; }; }; then relfixcards "${@:2}"
  elif [ "$*" = 'deploy again' ] || { [ $# = 3 ] && [ "$1 $2" = 'deploy again' ] && [[ $3 =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]]; }; then
    testconfigured release-run || exit $?
    unset CONVEYOR_RELEASE_MACHINE; mkdir -p "$CARDS/release" && reldeployagain "${3:-}"
  else
    how=; by=
    # For the forms that run release-prep's suite (not anyway, which runs none), last: the machine of this run alone (--machine local: here, whatever the rule says, lib/suitehost.sh), then the suite's mode.
    if [ $# -ge 3 ] && [ "$1" != anyway ] && [ "${*: -2}" = "--machine local" ]; then export CONVEYOR_RELEASE_MACHINE=local; set -- "${@:1:$#-2}"; else unset CONVEYOR_RELEASE_MACHINE; fi
    if [ $# -ge 2 ] && [ "$1" != anyway ] && [[ ${!#} =~ ^--(parallel|serial)$ ]]; then RELMODE=${BASH_REMATCH[1]}; set -- "${@:1:$#-1}"; fi
    if [ $# = 2 ] && [ "$1" = prep ]; then how=prep; shift
    elif [ $# = 4 ] && [ "$1" = anyway ] && [ "$3" = --by ] && [[ $4 == *[![:space:]]* && $4 != *$'\n'* ]]; then how=anyway by=$4; set -- "$2"; fi
    [ $# = 1 ] && [[ $1 =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] || { echo "usage: conveyor.sh release-run [prep] <version: X.Y.Z> [--parallel | --serial] [--machine local] | release-run anyway <version: X.Y.Z> --by <who> | release-run skip <version: X.Y.Z> --by <who> [--allow-commit <sha>]... | release-run stop [<version: X.Y.Z> | <since>] | release-run atonce [--machine local] | release-run fixcards <version: X.Y.Z> [deploy [<release run>]] | release-run deploy again [<version: X.Y.Z>]" >&2; exit 2; }
    testconfigured release-run || exit $?
    mkdir -p "$CARDS/release" && releasego "$1" $how "$by"
  fi
else
  [ $# = 2 ] && [[ $2 =~ ^--(parallel|serial)$ ]] && RELMODE=${BASH_REMATCH[1]} && set -- "$1"
  [ $# = 1 ] && [[ $1 =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] || { echo "usage: conveyor.sh release-prep <version: X.Y.Z> [--parallel | --serial]" >&2; exit 2; }
  testconfigured release-prep || exit $?
  relrun releaseprep "$1"
fi

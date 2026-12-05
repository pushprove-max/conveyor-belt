#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the rule Merge PR of Land as pr (lib/push.sh prmerge, idlemerge; release in commands/release-prep.sh)
# with idle and release, and doctor's check that the repository allows the merge commits Land as pr needs
# (doctormerge(), lib/setup.sh). Their cases call la_prstub(), la_land(), la_eng(), la_rec() and la_prst(), from
# helpers/landas.sh, which this file sources.
# These cases were in landas.test.sh (#2197): the time limit above is for the whole file, which the test step runs one
# case after another when the machine's test slots are all taken, and scales by the load at the file's start only.
# The 23 cases of the two together took about 183 s so at a load of 15 on 16 cores, and a load that rose after the
# start stopped them at the limit while each case passed. Each file keeps about half: 37 to 43 CPU seconds.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/landas.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Bugs it catches: with Merge PR idle, the pull request merged while a card was on the belt, or before (or without)
# the push run passing on it: the test files linked to every card in it (here card 1's lib/m.test.js, which card 2's
# push alone would not run), each alone on its head; or it merged when the rule was set to button during that run
# (the rule and the belt were read only before it); or it never merged once the belt was empty and that run passed.
t_pridle() {
  local sha
  setup "[$(issue 1 2026-01-01),$(issue 2 2026-01-01)]"; la_prstub
  printf '%s\n' 'echo "$(git rev-parse HEAD) $1" >> "$STUB/ran"; [ ! -e "$STUB/during" ] || { bash "$STUB/during"; rm -f "$STUB/during"; }' \
    '[ ! -e "$STUB/red" ] && bash "$1"' > "$STUB/one"
  tune '.push.check = true | .push.landAs = "pr" | .test.fileCommand = "bash \"$STUB/one\""'
  # #2 is held until its card lands: an open issue that waits to be picked holds the merge (t_pridlerelease).
  loop control pr-merge idle > /dev/null && loop control hold 2 > /dev/null || fail "control pr-merge idle or control hold 2 was refused"
  mkdir -p "$R/lib" && echo good > "$R/lib/m.js" && echo 'grep -qx good lib/m.js' > "$R/lib/m.test.js" || fail "the fixture could not be made"
  la_land 1; la_eng push c1 1 || fail "the push failed"
  sha=$(git -C "$R" rev-parse main); rm -f "$STUB/ran"
  la_rec record c9 9 picked ok '{}' || fail "card 9's line could not be written"
  la_eng idlemerge
  [ "$(la_prst 7)" = OPEN ] && [ ! -e "$STUB/ran" ] || fail "the pull request merged, or its run began, with card 9 on the belt"
  la_rec record c9 9 closed ok '{}' || fail "card 9's line could not be written"
  touch "$STUB/red"; la_eng idlemerge
  [ "$(cat "$STUB/ran" 2>&1)" = "$sha lib/m.test.js" ] || fail "the push run did not run lib/m.test.js alone on the pull request's head: $(cat "$STUB/ran" 2>&1)"
  [ "$(la_prst 7)" = OPEN ] || fail "the pull request merged though its push run failed"
  rm -f "$STUB/red" "$STUB/ran"; la_land 2; la_eng push c2 2 || fail "the push of card 2 failed"
  # The owner sets the rule to button while the push run runs (it takes minutes): the run passes, and nothing merges.
  printf '%s\n' "CONVEYOR_MAIN='$R' CONVEYOR_CARDS='$T/$CASE/cards' bash '$SRC/conveyor.sh' control pr-merge button > /dev/null" > "$STUB/during"
  sha=$(git -C "$R" rev-parse main); la_eng idlemerge
  [ "$(cat "$STUB/ran" 2>&1)" = "$sha lib/m.test.js" ] || fail "the push run did not run card 1's test file on the new head: $(cat "$STUB/ran" 2>&1)"
  [ ! -e "$STUB/during" ] && [ "$(la_prst 7)" = OPEN ] || fail "the pull request merged though the rule was set to button while its push run ran"
  loop control pr-merge idle > /dev/null || fail "control pr-merge idle was refused"
  # Bug (#1076): it merged while a release run was under way, so main moved under the run's suite. A stand-in run
  # holds the release hold until the case lets it go.
  local hp
  ( exec {hp}>>"$ST/release.hold" && flock -x "$hp" && touch "$STUB/held" && wait_until '[ -e "$STUB/letgo" ]' ) & hp=$! # the stand-in run holds the hold until the case lets it go
  wait_until '[ -e "$STUB/held" ]' || fail "the stand-in run did not take the release hold"
  la_eng idlemerge; touch "$STUB/letgo"; wait "$hp"
  [ "$(la_prst 7)" = OPEN ] || fail "the pull request merged while a release run was under way"
  la_eng idlemerge
  [ "$(la_prst 7)" = MERGED ] && git -C "$T/$CASE/origin" merge-base --is-ancestor "$sha" main || fail "the pull request did not merge once the belt was empty and its run passed"
}
# Issue 1447 (R401). Bug it catches: docs/configuration.md said Merge PR idle runs the linked test files whenever Test
# before a push is on, but a pack with neither test.fileCommand nor a test.list form that gives one file runs none
# (pushtests() skips them) and idle merges. Here card 1's linked test file fails if run, and the pull request merges.
t_pridlenofile() {
  setup "[$(issue 1 2026-01-01)]"; la_prstub
  tune '.push.check = true | .push.landAs = "pr" | del(.test.fileCommand, .test.list)'
  loop control pr-merge idle > /dev/null || fail "control pr-merge idle was refused"
  mkdir -p "$R/lib" && echo bad > "$R/lib/m.js" && echo 'grep -qx good lib/m.js' > "$R/lib/m.test.js" || fail "the fixture could not be made"
  la_land 1; la_eng push c1 1 || fail "the push failed"
  la_eng idlemerge
  [ "$(la_prst 7)" = MERGED ] || fail "the pull request did not merge, with no test.fileCommand and no test.list, once the belt was empty"
  # setup's test.command (. "$STUB/file-cmd", which sources $STUB/test-cmd) notes each run in $STUB/tests and passes:
  # a merge after a run of it would also pass the check above, though the pages say no test runs here.
  [ ! -e "$STUB/tests" ] || fail "the push or the idle merge ran the test command, with no test.fileCommand and no test.list: $(wc -l < "$STUB/tests") run(s)"
}
# R106 of #1389. Bug it catches: with Merge PR idle, `control release` of a held issue while the push run ran (it takes
# minutes) left that issue waiting to be picked with no card yet, and the pull request merged, as only the rule and
# the card records were read again. #3 is held; the stubbed push run releases it: the run runs, and nothing merges.
t_pridlerelease() {
  setup "[$(issue 1 2026-01-01),$(issue 3 2026-01-01)]"; la_prstub
  printf '%s\n' 'echo "$1" >> "$STUB/ran"; [ ! -e "$STUB/during" ] || { bash "$STUB/during"; rm -f "$STUB/during"; }; bash "$1"' > "$STUB/one"
  tune '.push.check = true | .push.landAs = "pr" | .test.fileCommand = "bash \"$STUB/one\""'
  loop control pr-merge idle > /dev/null && loop control hold 3 > /dev/null || fail "control pr-merge idle or control hold 3 was refused"
  mkdir -p "$R/lib" && echo good > "$R/lib/m.js" && echo 'grep -qx good lib/m.js' > "$R/lib/m.test.js" || fail "the fixture could not be made"
  la_land 1; la_eng push c1 1 || fail "the push failed"
  rm -f "$STUB/ran"; printf '%s\n' "CONVEYOR_MAIN='$R' CONVEYOR_CARDS='$T/$CASE/cards' bash '$SRC/conveyor.sh' control release 3 > /dev/null" > "$STUB/during"
  la_eng idlemerge
  [ "$(cat "$STUB/ran" 2>&1)" = lib/m.test.js ] && [ ! -e "$STUB/during" ] || fail "the push run did not run, or #3 was not released during it: $(cat "$STUB/ran" 2>&1)"
  [ "$(la_prst 7)" = OPEN ] || fail "the pull request merged though #3 was released, and waits to be picked, while its push run ran"
}
# idlemerge(), with $STUB/gate-then run once as gh_write()'s privacy check reads the host's terms file (termsfile()):
# after the idle merge's last calls to GitHub (the open issues, the open pull request), and before gh starts.
la_idlegh() {
  la_eng eval 'eval "la_$(declare -f termsfile)"
    termsfile() { [ ! -e "$STUB/gate-then" ] || { bash "$STUB/gate-then" > /dev/null; rm -f "$STUB/gate-then"; }; la_termsfile; }
    idlemerge'
}
# Issue 1496. Bug it catches: Merge PR idle read the rule and the card records before its last calls to GitHub (the
# open issues, then the open pull request) and before gh_write()'s privacy check, and merged after them with no read
# again, so it merged though the owner set Merge PR to button, a card was picked, or a held issue was released,
# meanwhile. Each is done here as the merge's privacy check runs (la_idlegh()), the last step before gh; the idle look
# after, with none, merges (none was kept as refused). The release is the case only the queue's read again
# (idlequeue()) stops: the rule and the card records are as before it.
t_pridlelast() {
  setup "[$(issue 1 2026-01-01),$(issue 3 2026-01-01)]"; la_prstub
  tune '.push.check = true | .push.landAs = "pr" | del(.test.fileCommand, .test.list)'
  loop control pr-merge idle > /dev/null && loop control hold 3 > /dev/null || fail "control pr-merge idle or control hold 3 was refused"
  la_land 1; la_eng push c1 1 || fail "the push failed"
  printf '%s\n' "CONVEYOR_MAIN='$R' CONVEYOR_CARDS='$T/$CASE/cards' bash '$SRC/conveyor.sh' control pr-merge button > /dev/null" > "$STUB/gate-then"
  la_idlegh
  [ ! -e "$STUB/gate-then" ] || fail "the idle merge did not reach the merge's privacy check"
  [ "$(la_prst 7)" = OPEN ] || fail "the pull request merged though Merge PR was set to button during the merge's privacy check"
  loop control pr-merge idle > /dev/null || fail "control pr-merge idle was refused"
  { declare -p SRC R T CASE && declare -f la_rec && echo "la_rec record c9 9 picked ok '{}'"; } > "$STUB/gate-then"
  la_idlegh
  [ ! -e "$STUB/gate-then" ] && [ "$(la_rec stdb ask lines cards | jq -s 'any(.card == "c9")')" = true ] \
    || fail "the idle merge did not reach the merge's privacy check, or card 9 was not picked during it"
  [ "$(la_prst 7)" = OPEN ] || fail "the pull request merged though card 9 was picked during the merge's privacy check"
  la_rec record c9 9 closed ok '{}' || fail "card 9's line could not be written"
  printf '%s\n' "CONVEYOR_MAIN='$R' CONVEYOR_CARDS='$T/$CASE/cards' bash '$SRC/conveyor.sh' control release 3 > /dev/null" > "$STUB/gate-then"
  la_idlegh
  [ ! -e "$STUB/gate-then" ] || fail "the idle merge did not reach the merge's privacy check"
  [ "$(la_prst 7)" = OPEN ] || fail "the pull request merged though #3 was released, and waits to be picked, during the merge's privacy check"
  loop control hold 3 > /dev/null || fail "control hold 3 was refused"
  la_eng idlemerge
  [ "$(la_prst 7)" = MERGED ] || fail "the pull request did not merge once the rule was idle again and the belt was empty"
}
# Issue 1496. Bug it catches: the idle merge's read again just before gh (idlegate()) took no lock, or let it go
# before gh ended (as soon as the read was done, or once gh was forked), so `control pr-merge button`, or a pick, that
# ended after that read while gh still sent the merge was not seen: the pull request merged though the owner's change
# was said done first. The command runs inside gh's merge ($STUB/merge-first), once, under a 4 s timeout (times the load factor): a real process
# given time, as only a wait shows it waits for the card records lock while gh runs, and does not get in first. Its
# change is not made when the time limit ends it.
la_idlegate() { # <rule | pick>
  local rc cmd
  setup "[$(issue 1 2026-01-01),$(issue 3 2026-01-01)]"; la_prstub
  tune '.push.check = true | .push.landAs = "pr" | del(.test.fileCommand, .test.list)'
  loop control pr-merge idle > /dev/null && loop control hold 3 > /dev/null || fail "control pr-merge idle or control hold 3 was refused"
  la_land 1; la_eng push c1 1 || fail "the push failed"
  if [ "$1" = rule ]; then cmd="CONVEYOR_MAIN='$R' CONVEYOR_CARDS='$T/$CASE/cards' bash '$SRC/conveyor.sh' control pr-merge button"
    printf '%s\n' "$cmd" > "$STUB/gate-in"
  else cmd="la_rec record c9 9 picked ok '{}'"
    { declare -p SRC R T CASE && declare -f la_rec && echo "$cmd"; } > "$STUB/gate-in" || fail "the pick's script could not be written"
  fi
  echo 'timeout '"$(loadlimit 4)"' bash "$STUB/gate-in" > "$STUB/gate-out" 2>&1; echo $? > "$STUB/gate-rc"; rm -f "$STUB/merge-first"' > "$STUB/merge-first"
  la_eng idlemerge
  rc=$(cat "$STUB/gate-rc" 2>/dev/null) || fail "the idle merge did not ask gh for the merge"
  [ "$rc" != 0 ] || fail "it ended while gh sent the idle merge, and the pull request is $(la_prst 7): $cmd"
  [ "$rc" = 124 ] && [ "$(la_prst 7)" = MERGED ] \
    || fail "it did not wait for gh to end (exit $rc: $(head -c 300 "$STUB/gate-out")), or the merge was not made (pull request $(la_prst 7)): $cmd"
}
t_pridlegaterule() { la_idlegate rule; }
t_pridlegatepick() { la_idlegate pick; }
# Bug it catches (#463): the pages said Merge PR idle always runs the linked test files before it merges, but
# pushtests() runs none with the push check off (push.check), so a reader took an untested merge for a tested one.
# A text check: the claim is in the docs, with no behaviour of its own to run (t_pridle runs the merge itself). The
# sentence itself is matched (when Test before a push is on, the linked test files run or pass first): the old claim
# with "See Test before a push." added named the setting and passed. The condition may also name Push after a
# combined test run, as that rule also runs test files before the idle merge: the linked ones, or every tracked test
# file but the suite runners with pushbatchtests all (pushtests(), lib/pushrun.sh). docs/board.md names that rule by
# its Board name, Batch pushes after combined tests (parts/rules-suite.js); docs/configuration.md by its rule name.
t_pridledocs() {
  local p s
  for p in "docs/configuration.md:^- \`idle\`:" "docs/board.md:^Idle merges it"; do
    s=$(awk -v re="${p#*:}" '$0 ~ re {on = 1} on && (/^$/ || (/^- / && $0 !~ re)) {exit} on' "$SRC/../${p%%:*}")
    [ -n "$s" ] || fail "${p%%:*}: the Merge PR idle text is not found"
    s=$(tr -s '\n ' '  ' <<< "${s//\*\*/}")
    [[ $s =~ When\ Test\ before\ a\ push\ (or\ (Push\ after\ a\ combined\ test\ run|Batch\ pushes\ after\ combined\ tests)\ )?is\ on,\ [^.]*(first\ [^.]*test\ files|test\ files[^.]*\ first) ]] \
      || fail "${p%%:*}: the Merge PR idle text does not say the linked test files run first when Test before a push is on: $s"
  done
}
# Bugs it catches: with Merge PR release, release-prep ran the suite on origin's default branch, which lacks the cards
# waiting in the pull request, in place of conveyor/landing; `release` tagged the default branch without them (it did
# not merge the pull request first), or merged it only after the tag; a release a check refused (here a tag that
# exists) had merged the pull request already; or it ran the suite again on the merge commit,
# though it holds the files release-prep's pass was on. gh posts a commit status as GitHub does: the status of a
# commit is the last one posted on it.
t_prrelease() {
  local out t m l
  la_prrelsetup
  l=$(git -C "$T/$CASE/origin" rev-parse refs/heads/conveyor/landing)
  out=$(loop release-prep 1.1.0 2>&1) && [ "$(cat "$STUB/full-at" 2>/dev/null)" = "$l" ] || fail "release-prep did not run the suite on conveyor/landing ($l): $out"
  rm -f "$STUB/full-at"
  out=$(loop release 1.0.0 2>&1) && fail "a release of 1.0.0, whose tag exists, was not refused: $out"
  grep -qF 'the tag v1.0.0 already exists' <<<"$out" && [ "$(la_prst 7)" = OPEN ] || fail "a refused release merged the pull request: $out"
  out=$(loop release 1.1.0 2>&1) || fail "the release was refused: $out"
  [ "$(la_prst 7)" = MERGED ] || fail "release did not merge the pull request: $out"
  [ ! -e "$STUB/full-at" ] || fail "release ran the suite again on the merge, though release-prep passed on the same files: $out"
  m=$(git -C "$T/$CASE/origin" log --format=%H --grep='^Merge pull request #7' main) && t=$(git -C "$T/$CASE/origin" rev-parse 'v1.1.0^{commit}' 2>/dev/null) \
    && [ -n "$m" ] && git -C "$T/$CASE/origin" merge-base --is-ancestor "$m" "$t" && [ "$(git -C "$T/$CASE/origin" show "$t:f1.txt")" = 1 ] \
    || fail "the tag v1.1.0 is not on the merge of the pull request, with card 1's change: $out"
}
# Bug it catches (O223): after the merge of the landing pull request, a git status that failed (core.bare=true on the
# checkout, set by the merge stub) read as a clean checkout, and the release went on to tag. It is refused by the check
# after the merge, naming the status that could not be read, with nothing tagged or released.
t_prreleasebare() {
  local out
  la_prrelsetup
  echo 'git -C "$R" config core.bare true' > "$STUB/merge-then" || fail "the fixture could not be made"
  out=$(loop release 1.1.0 2>&1); [ $? = 1 ] || fail "the release with a status that could not be read after the merge was not refused: $out"
  [ "$(la_prst 7)" = MERGED ] && grep -qF 'refused, nothing tagged or released: pull request #7 is merged, but the checkout is not at a merge holding the files checked' <<<"$out" \
    && grep -qF 'or its status could not be read' <<<"$out" || fail "the refusal is not the check after the merge: $out"
  [ -z "$(git -C "$R" tag -l v1.1.0)" ] && [ -z "$(git -C "$T/$CASE/origin" tag -l v1.1.0)" ] && ! grep -q '^release' "$STUB/gh-calls" 2>/dev/null \
    || fail "the refused release tagged or released: $(git -C "$R" tag -l) $(cat "$STUB/gh-calls" 2>&1)"
}
# R177. Bug it catches: relhead() took conveyor/landing's head while it held a commit main lacks, though `release`
# merges the landing pull request only while one is open: with #7 closed unmerged, release-prep ran the suite on a
# commit `release` never releases (it releases origin's default branch).
t_prreleaseclosed() {
  local out m
  la_prrelsetup
  jq '.state = "CLOSED"' "$STUB/pr.7" > "$STUB/pr.new" && mv "$STUB/pr.new" "$STUB/pr.7" || fail "#7 could not be closed"
  m=$(git -C "$T/$CASE/origin" rev-parse main)
  out=$(loop release-prep 1.1.0 2>&1)
  [ "$(cat "$STUB/full-at" 2>&1)" = "$m" ] || fail "with #7 closed unmerged, release-prep did not run the suite on origin's main ($m): $(cat "$STUB/full-at" 2>&1): $out"
}
# The fixture of a Merge PR release: the pack sets pr and Merge PR release, main holds plugin.json (p, 1.0.0) tagged
# v1.0.0 and notes for 1.1.0, and card 1 is pushed into pull request #7. gh posts a commit status as GitHub does; the
# shared gh stub answers the rest (the repository's visibility, which the release's privacy check reads fresh).
la_prrelsetup() {
  setup '[]'; la_prstub
  mv "$STUB/gh.issues" "$STUB/gh.shared" || fail "the shared gh stub could not be kept"
  # stub: GitHub's releases, issue state and commit statuses, which the shared gh stub does not answer
  printf '%s\n' '#!/usr/bin/env bash' 'case $1 in release) echo "$*" >> "$STUB/gh-calls" ;; issue) echo "{\"state\":\"CLOSED\"}" ;;' \
    '  api) if [ "$2" = -X ]; then echo "$*" >> "$STUB/gh-calls"; else s=${2#*/commits/}; s=${s%%/*}' \
    '    grep -q "statuses/$s .*state=success" "$STUB/gh-calls" 2>/dev/null && echo "[{\"context\":\"conveyor/release-suite\",\"state\":\"success\"}]" || echo "[]"; fi ;;' \
    '  *) exec "$STUB/gh.shared" "$@" ;; esac' > "$STUB/gh.issues" && chmod +x "$STUB/gh.issues" || fail "the gh stub was not made"
  tune '.push.landAs = "pr" | .test.full = "git rev-parse HEAD > \"$STUB/full-at\""'
  mkdir -p "$R/.claude-plugin" "$R/docs/releases" && jq -n '{name: "p", version: "1.0.0"}' > "$R/.claude-plugin/plugin.json" \
    && jq -n '{name: "m", plugins: [{name: "p", source: {source: "url", url: "https://github.com/o/p.git", ref: "v1.0.0"}}]}' > "$R/.claude-plugin/marketplace.json" \
    && git -C "$R" add -A && git -C "$R" commit -qm 'the first release' && git -C "$R" tag -a v1.0.0 -m 'Release 1.0.0' \
    && printf '# 1.1.0\n\n## Fixes\n\n- A fix\n' > "$R/docs/releases/1.1.0.md" && git -C "$R" add -A && git -C "$R" commit -qm 'fix: A fix' \
    && git -C "$R" push -q origin main v1.0.0 || fail "the fixture could not be made"
  loop control pr-merge release > /dev/null || fail "control pr-merge release was refused"
  la_land 1; la_eng push c1 1 || fail "the push failed"
}

# doctor's check of merge commits (doctormerge(), lib/setup.sh), with gh's answer to its graphql read of
# mergeCommitAllowed in $STUB/allow (no file: the call fails) and each call recorded in $STUB/api-calls.
la_doc() {
  mv "$STUB/gh" "$STUB/gh.issues"
  # stub: GitHub's repository settings, which the shared gh stub does not answer
  printf '#!/usr/bin/env bash\n[ "$1" = api ] || exec "$STUB/gh.issues" "$@"\necho "$*" >> "$STUB/api-calls"\n[[ "$*" = "api graphql "*" --jq .data.repository.mergeCommitAllowed" ]] && [ -e "$STUB/allow" ] && cat "$STUB/allow"\n' > "$STUB/gh" \
    && chmod +x "$STUB/gh" || fail "the gh stub was not made"
}
# `conveyor.sh doctor` in the project's checkout, as setup runs it: the check must be reached through doctor(), once.
la_merge() { (cd "$R" && loop doctor); }
# doctormerge() alone, in the shell of doctor's files (commands/doctor.sh): its own exit, which the doctor run cannot
# show, as the test project fails doctor for other reasons (no host file, no pin). t_landmergeexit
# (doctormerge.test.sh) checks doctor's exit on a sample whose doctor otherwise passes.
la_dm() { la_rec eval 'eval "$(grep "^\. \"\$HERE/lib/" "$SRC/commands/doctor.sh")"; names || exit 1; doctormerge'; }
# The number of times the doctor run asked GitHub for mergeCommitAllowed.
la_asks() { cat "$STUB/api-calls" 2>/dev/null | grep -cE '^api graphql .* --jq \.data\.repository\.mergeCommitAllowed$'; }
# Issue 1857. Bug it catches: a repository that allows only squash or rebase merges, with Land as pr, passed doctor, and
# the first Merge of the pull request failed (GitHub: merge commits are not allowed), after its cards had landed.
t_landmergeoff() {
  local out rc
  setup '[]'; la_doc; tune '.push.landAs = "pr"'; echo false > "$STUB/allow"
  out=$(la_dm 2>&1); rc=$?
  [ $rc = 1 ] || fail "doctormerge with Land as pr and mergeCommitAllowed false returned $rc, not 1, so doctor would pass: $out"
  rm "$STUB/api-calls"; out=$(la_merge 2>&1); rc=$?
  [ $rc != 0 ] && [ "$(la_asks)" = 1 ] && grep -qxF "missing: merge commits allowed on the repository: Land as is pr, and Merge of its pull request fails, as Conveyor merges with a merge commit; fix: turn on Allow merge commits in the repository's Settings on GitHub" <<<"$out" \
    || fail "doctor with Land as pr and mergeCommitAllowed false did not name the fault once and fail (exit $rc, $(la_asks) asks): $out"
}
# Issue 1857. Bugs it catches: a fault with merge commits on; a fault when GitHub gives no answer; a call to GitHub, or
# any line on merge commits, with Land as main.
t_landmergeon() {
  local out rc
  setup '[]'; la_doc; tune '.push.landAs = "pr"'; echo true > "$STUB/allow"
  out=$(la_merge 2>&1)
  [ "$(la_asks)" = 1 ] && grep -qxF 'ok: the repository allows merge commits, which Land as pr needs to merge its pull request' <<<"$out" \
    && ! grep -q '^missing: merge commits' <<<"$out" \
    || fail "doctor with Land as pr and mergeCommitAllowed true ($(la_asks) asks): $out"
  out=$(la_dm 2>&1); rc=$?
  [ $rc = 0 ] || fail "doctormerge with Land as pr and mergeCommitAllowed true returned $rc, so doctor fails: $out"
  rm "$STUB/allow" "$STUB/api-calls"; out=$(la_merge 2>&1)
  grep -qxF 'not checked: whether the repository allows merge commits, which Land as pr needs: GitHub did not give the setting' <<<"$out" \
    && ! grep -q '^missing: merge commits' <<<"$out" || fail "doctor with Land as pr and gh api failing: $out"
  out=$(la_dm 2>&1); rc=$?
  [ $rc = 0 ] || fail "doctormerge with Land as pr and gh api failing returned $rc, so doctor fails on no answer: $out"
  tune '.push.landAs = "main"'; echo false > "$STUB/allow"; rm "$STUB/api-calls"
  out=$(la_merge 2>&1)
  [ "$(la_asks)" = 0 ] && ! grep -q 'merge commits' <<<"$out" \
    || fail "doctor with Land as main and mergeCommitAllowed false named merge commits or asked GitHub ($(la_asks) asks): $out"
}

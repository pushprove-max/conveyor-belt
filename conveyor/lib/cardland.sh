# SPDX-License-Identifier: Apache-2.0
# card()'s steps (lib/card.sh) from a review that lets the card land: the gates before it lands (cardready()), its
# checks, tests and landing (cardlanding(), with cardtest(), cardfailed() and cardland()), and the one rebuild or port
# of a change whose landing conflicts (landconflict()). Each reads and sets card()'s locals (bash's dynamic scope) and
# says in its go what card() does next.
# These steps declare no variable of their own: each one they read or set is card()'s, or a global, which card() and
# its steps in lib/card.sh set and read too.
# shellcheck disable=SC2154,SC2034
. "$HERE/lib/contract.sh" && . "$HERE/lib/cardtrail.sh" && . "$HERE/lib/hidden.sh" || exit 1
# The gates after a review that lets the card land: the owner's yes, the trailers, the rollout actions and the commit
# message, then its ready file. go: '' (on to land) or next (a trailer session changed the change: review it again).
cardready() {
  # This review would let the card land. A change customers or staff would see needs the owner's yes first, when
  # the card touches product code: its staged change, both sides of a rename, names a path PRODUCT counts.
  # A follow-up with no line of its own lands on its parent's yes when its reviewer says its visible change is part
  # of that approved change; one that goes beyond it stops, and the reason names what goes beyond.
  # A card held to the section the owner approved before the build lands on a review that says its change matches
  # that section, with no second ask; one that differs stops, and the ask names the difference only. A section
  # saying nothing visible changes is no yes: a visible change stops as it would with no section. With the rule
  # "visible changes need the owner's yes" off, none of this holds a card.
  # A card that stops here keeps the issue body this review read (.body; keptway(): its retry lands only on it).
  # A change of lint policy (lintpolicy(), lib/lint.sh) needs the owner's yes too, with the rule Lint check on,
  # whatever the rule on visible changes says, but for a policy file the card's issue names or the caller of `land-branch --lint-policy yes` approved (lintcalled()). The card that stops for it keeps the hash of its policy diff in its
  # .body (policy), and the yes covers that diff only (lintyes()): an approval line after that stop. A card that
  # stops for a visible change as well stops once, its reason naming the policy files (pf) too. The body is lintkept()'s. A stop for lint policy alone keeps the approval lines
  # that were yeses to a visible change then (visiblelines): those after it are yeses to the policy alone, so the visible-change gate counts only those still there word for word (vl, vy: vislines(), lib/lint.sh), with Lint check off too.
  yesfrom='' ph='' pf='' vy=''; pb=$(lintkept); { vl=$(vislines "$pb" "$issue") && vy=$(jq -r 'if . == null then "" else length end' <<<"$vl"); } \
    || { block "$c" "$n" "$wt" "lint: the body $pb, kept for the owner's yes, has a policyyes, visibleyes, visiblelines or visible field that the engine cannot read, so nothing landed"; return; }
  if lintrule; then
    local lb # the policy files the caller of `land-branch --lint-policy yes` approved (lintcalled()'s land)
    # The places of the diff are widened at least as far as in the hash the owner approved (lintpolicy()): all after
    # its hash, as a path in its widths can hold a space.
    ph=''; [ -z "$pb" ] || ph=$(jq -r '.policy // "" | index(" ") as $i | if $i then .[$i + 1:] else "" end' "$pb" 2>/dev/null) || ph=''
    { packget lint pl && pf=$(lintpolicy "$wt" "$(git -C "$wt" rev-parse HEAD)" "$pl" "$ph"); } || { block "$c" "$n" "$wt" "lint: the engine could not read the lint policy files that the change changes, so nothing landed"; return; }
    ph=${pf%%$'\n'*}; pf=$(tail -n +2 <<<"$pf")
    [ -z "$pf" ] || [ -z "$pb" ] || ! lintyes "$issue" "$pb" "$ph" || { echo "conveyor: card $c: its lint policy change is the one $OWNER approved"; pf=''; }
    # A policy file the card's issue names (lintcalled()) needs no yes, in every round: pf keeps only the others, so a
    # stop names only those. The kept hash (ph) is still the whole diff's, so a yes to that stop covers it as before.
    # So too a policy file the caller of `land-branch --lint-policy yes` approved (lintcalled()'s land).
    t=''; lb=''; [ -z "$pf" ] || { t=$(lintcalled "$issue" "$pf" "$c") && pf=$(jq -r '.other | join(", ")' <<<"$t") && lb=$(jq -r '.land | join(", ")' <<<"$t") && t=$(jq -r '.called | join(", ")' <<<"$t"); } \
      || { block "$c" "$n" "$wt" "lint: the engine could not read which lint policy files the card's issue calls for, so nothing landed"; return; }
    [ -z "$t" ] || echo "conveyor: card $c: lint policy: called for by the issue: $t"
    [ -z "$lb" ] || echo "conveyor: card $c: lint policy: approved at land-branch: $lb"
    # A new stop keeps the widths this diff needs on this main, never the old approval's: a width kept from it (one
    # number for every file, from before each file had its own) hashed the lines next to an edit, and a later main
    # edit of one of them asked for the yes again. So too when the yes covers the diff: ph is what a stop for a visible
    # change saves (visgate()) and what a fast merge widens from (settle(), lib/claim.sh).
    [ -z "$ph" ] || [ -z "$pb" ] || { ph=$(lintpolicy "$wt" "$(git -C "$wt" rev-parse HEAD)" "$pl") && ph=${ph%%$'\n'*} && [ -n "$ph" ]; } \
      || { block "$c" "$n" "$wt" "lint: the engine could not read the lint policy files that the change changes, so nothing landed"; return; }
  fi
  # The visible-change gate after the review (visgate()): a stop blocks the card, its reason in err.
  visgate || { block "$c" "$n" "$wt" "$err" post; return; }
  [ -z "$pf" ] || { lintstopbody "$issue" "$ph" "$vl" > "$wt.body"; block "$c" "$n" "$wt" "${LINTYES}it changes lint policy: $pf" post; return; }
  # The commit trailers the change owes, on the change that lands (trailergate(), lib/cardtrail.sh): missing or
  # dropped, the card blocks; a trailer session that changed the change or its trailers goes round to be reviewed again.
  trailergate; sx=$?; [ -z "$go" ] || return $sx; go=end
  # The trailers the commit carries are these, read here where they were reviewed and checked: nothing after changes them.
  cmsg=$(trailers "$wt") || { block "$c" "$n" "$wt" "the engine could not read the commit trailers of the card, so nothing landed"; return; }
  # Its rollout actions (rollouts()): those of its newest review that decides them, its last review's file (the kept
  # review, for a card that lands from a kept patch with no review line of its own) when it names any, else its own
  # newest review line with a rollout, else the retried cards' (pro). A review that names some replaces the earlier
  # ones (R234), and so does a GO of the whole change, or of the fix alone (told the actions in force, rereview()), that
  # names none (its line's rollout is []); a NO-GO that names none keeps them. Then its Rollout trailers, each once and in the order named (ROLLOUTONCE). All go on its landed line (rollout) and, in that order, at the end of the commit message as
  # Rollout lines in place of its Rollout trailers, so the push carries each one. They are no findings: nothing here
  # holds the card, but a check that cannot be made: in a public repository (privmode()), a terms file the host file names that cannot be read blocks it (privwords()). In a public repository, the Rollout lines have each word the privacy check flags
  # masked (privmask(), lib/issues.sh), as cardsubject() masks a body: they are reviewer text, and the push checks no
  # commit message. Bug: an address a review named in its ROLLOUT line was pushed in the commit message.
  rtr=$(rollouts <(printf '%s\n' "$cmsg") Rollout) && rrev=$(rollouts "$wt.review" ROLLOUT) \
    && ro=$(stdb ask card "$c" | jq -cs --argjson p "$pro" --argjson k "$rrev" --argjson t "$rtr" '[(($k | select(length > 0)) // ([.[] | select(.step == "review" and has("rollout")) | .rollout] | last) // $p)[], $t[]] | '"$ROLLOUTONCE") \
    && rmsg=$(jq -r '.[] | "Rollout: \(.action) | \(.fails) | \(.place)"' <<<"$ro") \
    || { block "$c" "$n" "$wt" "the engine could not read the rollout actions of the card, so nothing landed"; return; }
  { [ -z "$rmsg" ] || { t=$(privmode) && { [ "$t" != public ] || rmsg=$(privmask "$rmsg"); }; }; } \
    || { block "$c" "$n" "$wt" "the engine could not make the privacy check of the card's rollout actions, so nothing landed"; return; }
  cmsg=$(grep -Ev "^Rollout: $ROLLOUT" <<<"$cmsg" || :); cmsg=$cmsg${cmsg:+${rmsg:+$'\n'}}$rmsg
  # A main-red fix card names its cases and main's commit, as its entry holds them now (a case added during its
  # build or a review too). A Tests page card of issue 0 (testcardissue(), lib/testaction.sh) keeps its subject
  # (cardsubject()), with its body, which closes no issue.
  [ "$n" != 0 ] || [ -n "$br" ] || testcardissue "$c" > /dev/null || msg=$(redmsg "$c" "$issue")
  # The card's commit trailers go into the message after its Closes line, before its card line, the last one: a body
  # with a line of its own that starts "Conveyor card " does not take them.
  cmsg=$(jq -rn --arg m "$msg" --arg t "$cmsg" 'if $t == "" then $m else $m | sub("\nConveyor card (?<c>[^\n]*)\\z"; "\n\($t)\nConveyor card \(.c)") end')
  # Same-file cards (at settle()): it holds its files from its landing step through its tests and landing, unless
  # it waits here on a card that holds one of them or goes before it. Its patch still applying to main, it goes on
  # with no second review (unless an ordered card went past it and main moved: then it is reviewed again on main);
  # a change a session had to bring onto main since is reviewed again, giving way meanwhile (giveway()), unless
  # settle() left its change outside documentation (*.md) as it was, or the rebuild below (landconflict()) also kept
  # no doubt and no *.md difference from main or from the reviewed tree (docsdoubt()). A card that
  # gave way runs its checks and tests first, holding nothing, and claims only once they passed (ready): its change
  # applying to main then. Any card lands only on main as its worktree holds it: when main moved since its checks and
  # tests ran (while it was away, during its tests or before its landing), its change is fitted onto main as it is now,
  # holding its files, and its product checks run again there, until main stays where they ran; land() checks that
  # under the lock. Its tests run again only when the fitted change is not the one that passed (testedhere(): a
  # session changed it, or brought it onto main when it no longer applied, or its test files were merged keeping
  # both sides; a clean three-way merge onto main is the change that passed, settle(), and so is one a session changed
  # only in documentation files, settle() and the rebuild marking it tested again). A pass stands whatever test files
  # the cards landed since touch (owner, #1777): two changes that fail together show on main, as main red.
  # After a GO it is ready to land once its own checks and tests pass (tested()), and it lands alone. Tests that
  # passed on what its worktree still holds are not run again (testedhere()).
  # Its pass before the review (pretest()) ran its own test files alone: it marks nothing tested here. The Test step
  # keeps those passes (tests(): <worktree>.rerun) and runs the rest of its list once (#2169).
  # Its extra's waitSec is what it has waited so far.
  rm -f "$wt.ready"; jq -cn --argjson i "$n" --arg m "$cmsg" --argjson y "${yesfrom:-null}" --argjson w "$((waitsec + mainsec))" --argjson ro "$ro" \
    '{issue: $i, msg: $m, extra: ({waitSec: $w} + (if $y then {yesFrom: $y} else {} end) + if $ro != [] then {rollout: $ro} else {} end)}' > "$wt.ready"
  go=''
}
# Reads $wt.claim safely (claimread(), lib/claim.sh) for boolean field $2. Returns 0 when true, 1 when missing/false,
# and 2 after blocking the card when the claim is unsafe or corrupt.
claimflag() { # <step> <field>
  local cl
  cl=$(claimread "$wt.claim") || { block "$c" "$n" "$wt" "$1: the engine could not read the claim on the files of the card"; return 2; }
  [ -n "$cl" ] && jq -e --arg f "$2" '.[$f] == true' <<<"$cl" >/dev/null 2>&1
}
# The checks, tests and landing of a card ready to land, run again until it lands or goes back. go: next (the next
# pass of the review loop), landed or out (its landing did not land: landconflict()). Its own steps say
# again (this loop again) or '' (on).
cardlanding() {
  # Back from the landing rebuild with its change outside documentation the one that passed its tests (docpass): it
  # lands on that run (tested(), lib/claim.sh), with only its landing gate and its product checks run again; a rebuild
  # in doubt (docsdoubt()) does not: tested() writes no pass on it.
  [ -z "$docpass" ] || { [ "$docpass" != "$(cardpatch "$wt" ':(exclude)*.md')" ] || tested "$wt"; docpass=''; }
  away=''; claimflag land away; rc=$?; [ $rc != 2 ] || return; [ $rc != 0 ] || away=1
  trc=''
  if [ -z "$away" ]; then
    redbrief "$c" "$n" "$br"; settle "$c" "$n" "$wt" "$sprompt" land "$issue"; rc=$?
    [ $rc != 1 ] || return
    [ $rc = 0 ] || { rm -f "$wt.ready"; locked giveway "$c" "$wt"; go=next; return; }
  fi
  merged=''
  while :; do
    redt='' redout='' # each run is judged on its own: a pass by redelse() is that run's (cardfailed())
    if [ -n "$trc" ]; then
      # A product check failed on its change on main as it is now, in the pass that runs again there what failed in a
      # red run (cardtest(): tmain): that is the run's result. No run of its own tests is on this pass (own: testlist.sh carriedrec(), slowrec()).
      rc=$trc; trc=''; own=''; tskip=''; MUTLINE='[]' MUTWHY=''; rm -f "$wt.ready"
    else
      go=end; cardtest; sx=$?
      case $go in '') go=end ;; again) go=end; continue ;; end) return $sx ;; *) return ;; esac
    fi
    # Its run did not run (no test.fileCommand), or was stopped, as it would have run more than the tests of its
    # change (tests(): <worktree>.stop): no run on main and no fix session, as a session cannot change the pack.
    # The card is blocked with that reason, which names the setting that fixes it.
    [ ! -s "$wt.stop" ] || { block "$c" "$n" "$wt" "test: $(<"$wt.stop")"; return; }
    voidrun "$wt" "$rc" > /dev/null || voids=0 # a run with a result, a pass too, starts the count of runs with none again
    if [ $rc != 0 ]; then
      go=end; cardfailed; sx=$?
      case $go in '') go=end ;; again) go=end; continue ;; end) return $sx ;; *) return ;; esac
    fi
    # Its tests passed, by its own run, the repair lane or redelse() (cardfailed()): this is the one way on to land, so
    # the hidden test files of its issue run here, even under solo because the builder cannot run them.
    # One that could not run blocks; a failed one is a failed run of the step (hiddenfailed()). A split
    # part runs them only when it was the last part as its step started (hiddenbegin(), in cardtest()).
    HIDDENREC=''
    if [[ -z $tskip || $tskip == "$TESTSKIPSOLO"* ]]; then
      hiddentest "$c" "$n" "$wt" "$issue"; rc=$?
      [ $rc != 2 ] || { block "$c" "$n" "$wt" "test: $HIDDENWHY; nothing landed."; return; }
      if [ $rc != 0 ]; then locked turnfree "$c"; go=end; hiddenfailed; sx=$?; [ "$go" = end ] && return $sx; return; fi
    fi
    # Not run again when they passed on what its worktree still holds (that run has its own line): this line says it
    # reused that pass, and names each file that pass kept and the commit of the run that passed it (testcache.sh reusedrec()).
    # A card the repair lane passed (mainred.sh repairlane()): its line says so, with the clean run of its changed tests;
    # a main-red fix card whose failures are other entries' (redelse()) says why it goes on.
    # With the rule Skip the Test step on (cardtest()) no test ran: the line's result is skipped, and its reason says so.
    # The rule is as cardtest() read it before the run (tskip), not as it is now: one changed during a run that passed is no skip. The owner's skip-tests land (TESTSKIPOWNER) adds skipped: "owner" and the seconds its run took (skiprec(), lib/skiptests.sh).
    if [ -n "$tskip" ]; then record "$c" "$n" test skipped "$(skiprec "$tskip" "${sec:-0}" | hiddenmark)"
    elif [ -n "$repaired" ]; then record "$c" "$n" test pass "$(jq -cn --slurpfile x <(testrec "$wt" 0 "$sec") --arg r "$repaired" '$x[0] + {reason: $r}' | mutmark | hiddenmark)"
    elif [ -n "$ran" ]; then record "$c" "$n" test pass "$(passrec "$wt" "$sec" "$own" | mutmark | hiddenmark)"
    else record "$c" "$n" test pass "$(reusedrec "$wt" "$sec" | mutmark | hiddenmark)"; fi # mutmark: the mutation check's field (mutgate(), lib/mutate.sh)
    # The test rules read the line just recorded (lib/testrules.sh): with their switch off, they file nothing.
    [ -z "$ran" ] || testrulespass > /dev/null
    # A Make it run card (#189) holds only when its test step ran its file and the file passed. Not asked of a step
    # that ran no test (the rule Skip the Test step, as cardtest() read it: tskip).
    [ -z "$mk" ] || [ -n "$tskip" ] || t=$(ranproof "$wt" "$mk") || { BLOCKCLASS='proof check' block "$c" "$n" "$wt" "test: $t"; return; }
    # A card that gave way claims its files now; a card whose change is not on main as it is now (main moved while it
    # was away or during its tests) is fitted onto it, and its checks run again there, holding its files (its tests
    # too when the fitted change is not the one that passed: testedhere()).
    # A change that no longer applies there is put back as it was (caught) and meets the conflict at landing.
    if [ -n "$away" ] || [ "$(git -C "$wt" rev-parse HEAD 2>/dev/null)" != "$(git rev-parse "refs/heads/$BRANCH" 2>/dev/null)" ]; then
      [ -n "$away" ] && [ "$away" = "$(git rev-parse "refs/heads/$BRANCH" 2>/dev/null)" ] || caught=1
      old=$(git -C "$wt" rev-parse HEAD 2>/dev/null); away=''
      redbrief "$c" "$n" "$br"; settle "$c" "$n" "$wt" "$sprompt" land "$issue"; rc=$?
      [ $rc != 1 ] || return
      [ $rc = 0 ] || { rm -f "$wt.ready"; locked giveway "$c" "$wt"; go=next; return; }
      [ "$(git -C "$wt" rev-parse HEAD 2>/dev/null)" = "$old" ] || continue
    fi
    go=end; cardland; sx=$?
    case $go in again) go=end; continue ;; end) return $sx ;; *) return ;; esac
  done
}
# After a merge onto main (settle(), the rebuild, the port), before a review or any check or test (cardreview() in lib/card.sh, cardtest(), pretest()): every
# file it changed still parses (parses()). One that does not goes to one fix session, given each such file and its
# error; still failing after it, the card blocks. Nothing lands meanwhile. Its tests then run whole, a merge in
# doubt (<worktree>.whole, tests()): no pass of the change before the merge is kept (rerunsince()). parsecheck is
# cleared when no file fails; else it stands, with go next after the fix session, or go unchanged when the card blocked.
mergeparse() {
  local out t
  [ -n "${parsecheck:-}" ] || return 0
  out=$(parses "$wt"); t=$?
  [ $t != 0 ] || { parsecheck=''; return 0; }
  [ $t = 1 ] || { block "$c" "$n" "$wt" "the engine could not check that the files of the merge onto main parse, so nothing landed: $out"; return; }
  [ -z "$pfix" ] || { block "$c" "$n" "$wt" "a file the card's merge onto main changed still does not parse after its one fix session; nothing landed."$'\n'"$out"; return; }
  pfix=1; rm -f "$wt.ready" "$wt.rerun"; echo 'merge in doubt: a file of the merge onto main did not parse' > "$wt.whole"; locked giveway "$c" "$wt" fixing; began "$c" "$n" fix
  redbrief "$c" "$n" "$br"; t=$(session "$wt" "$sprompt"$'\n\n# A file no longer parses after the card\'s change was merged onto main: fix that and nothing else\nA merge can keep lines of both sides that do not go together. Each file that fails, the check run on it and its output:\n'"$out" fix) \
    || { block "$c" "$n" "$wt" "fix: $t"; return; }
  checkedgate "$c" "$n" "$wt" "$issue" "$sprompt" fix "$(jq -c --arg r "a file no longer parses after the merge onto main: $(sed -n 's/: `.*` failed:$//p' <<<"$out" | paste -sd ' ' -)" '. + {reason: $r}' <<<"$t")" || return
  go=next
}
# Just before each review session (cardreview(), lib/card.sh, beside pretest(), after the review gate's fixes), the checks with no model call, each with its own fix
# session: one found after the review voids that review and its judge. A pending parse check (mergeparse()): cardreview() runs it before the review gate, and sets
# it pending again when that gate's lint fix changed the change, so it runs here on what the fix left; the trailer gate (trailergate pre) and the persisted-contract check (contractgate()). cardready()
# and cardtest() still run them on the change that lands. go: '' (on to the review), next (a fix round with no review, so pass is not counted) or end.
prereview() {
  go=end; mergeparse; sx=$?; [ -z "${parsecheck:-}" ] || { [ "$go" != next ] || { pass=$((pass - 1)); docpass=''; }; return $sx; }
  go=end; trailergate pre; sx=$?; [ -z "$go" ] || { [ "$go" != next ] || { pass=$((pass - 1)); docpass=''; }; return $sx; }
  go=end; contractgate "$c" "$n" "$wt" "$issue" "$sprompt" "$br"; case $? in 0) go='' ;; 2) pass=$((pass - 1)); docpass=''; go=next ;; esac
}
# Before any check or test: the parse check after a merge onto main, the landing gate, the product checks and the
# project's checks; then its changed tests. go: '' (the run ended, its exit in rc), again (the
# failed product check is its run's result) or next.
cardtest() {
  MUTLINE='[]' MUTWHY=''; mergeparse; sx=$?; [ -z "$parsecheck" ] || return $sx
  # The landing gate (lintgate(), lib/lint.sh), before any check or test: a fix of lint findings goes round to a review, a last review (lfix), and back here, where a finding left on the change
  # that fix left blocks. Then the pre-push hook's persisted-contract check (contractgate(), lib/contract.sh): a refusal goes to one fix session and back to review the same way. Then the Test step begins, and main's push checks on the card's change (pushgate(), lib/contract.sh): a failure, or a run past its time limit, blocks it.
  # The Test step's start line comes before the push checks, so their live record (pushgatelive(), step test) is the running step's and the Board shows their slot wait and hook run. Bug: it came after them, and the snapshot dropped that record.
  lintgate "$c" "$n" "$wt" "$issue" "$sprompt" "$br" land; sx=$?; [ $sx != 2 ] || lintfixed=1 # lintfixed: the review after this fix gets no P0 or P1 fix round (afterreview(), lib/card.sh)
  [ $sx != 0 ] || { contractgate "$c" "$n" "$wt" "$issue" "$sprompt" "$br" && { began "$c" "$n" test; pushgate "$c" "$n" "$wt"; }; sx=$?; }; case $sx in 1) return ;; 2) kept=''; docpass=''; go=next; return ;; esac
  # The product checks, on every pass that would land: a failure blocks the card, never a finding to fix. Not on
  # the pass that runs again on main as it is now what failed in a red run (tmain): there a failing check is that
  # red run failing again, and goes to the one fix round; on the passes after the fix it blocks again.
  if ! out=$(checks "$wt"); then
    [ -n "$tmain" ] || { block "$c" "$n" "$wt" "a product check failed; nothing landed."$'\n'"$out"; return; }
    norun "$wt" "a product check failed on the change of $c on main as it is now:"$'\n'"$out"; sec=0; stepwait none; trc=1; go=again; return
  fi
  # The changed tests, before the follow-ups are filed: a card that fails them twice files nothing. The order of the
  # cards that wait on its files is fixed now (orderfix(), lib/claim.sh): each lands after the card its claim names.
  hiddenbegin "$c" "$n" "$issue" # whether a split part is the last part as its step starts (lib/hidden.sh)
  locked orderfix "$c" || echo "conveyor: card $c: the engine could not fix the order of the cards that wait on its files: they wait by the claim rules alone"
  # The project's checks first (donewhen.sh treecheck(): kept for the tree the last session's check ran on, so not run again
  # there). When they fail, the step ends before any test file runs, its line holding one failure that names
  # the check and its output. That is not its tests failing: no test-fix round (tfix) is used and the card
  # is not blocked for it; one fix session is told the output (after the card prompt and its shots line, mockupshots(), lib/mockup.sh, as cardfix() puts it), and dwwhy.sh checkedgate() runs the checks again on its change.
  # The line is marked checks: no test ran, so the card's first run of its tests is still its first (testlist.sh testedbefore()).
  # <worktree>.test, which the session's rules name as the last Test step's result (TESTSTEP, lib/buildprompt.sh), holds
  # this failure, not an earlier run's output and logs (norun(), lib/testrun.sh).
  out=$(treecheck "$wt"); t=$(testroute checks $?)
  [ "$t" != block ] || { block "$c" "$n" "$wt" "the engine could not run the project's checks: $out"; return; }
  if [ "$t" = checkfix ]; then
    packget test.checkCommand t || t=test.checkCommand
    norun "$wt" "$out"$'\n'"No test file ran."
    record "$c" "$n" test fail "$(jq -cn --arg k "$t" --arg o "$out" '{reason: "the project'"'"'s checks failed (test.checkCommand: \($k)); no test file ran",
      checks: true, failures: {of: 0, files: [{file: $k, cases: []}], timeout: null}, tail: ($o | .[-4000:])}')"
    rm -f "$wt.ready"; locked giveway "$c" "$wt" fixing; began "$c" "$n" fix
    redbrief "$c" "$n" "$br"; t=$(mockupshots "$wt"); t=${t:+$t$'\n\n'}$CHECKFIX$'\n'$out; t=$(WARMRESUME=1 session "$wt" "$sprompt"$'\n\n'"$t" fix builder "$t" "$sprompt") || { block "$c" "$n" "$wt" "fix: $t"; return; }
    checkedgate "$c" "$n" "$wt" "$issue" "$sprompt" fix "$(jq -c '. + {reason: "the project'"'"'s checks failed (test.checkCommand)"}' <<<"$t")" || return
    go=next; return
  fi
  # The rule Skip the Test step on (testskip(), lib/testrun.sh): no test of the card runs, and
  # the card does not wait for a red main, where it would run nothing. The step ends as a pass does,
  # and cardlanding() writes its test line, result skipped. So too, skipped by the owner, while the owner's skip-tests land holds for its change (ownland(), lib/skiptests.sh), after main moved too; and for `heals fix`'s landing (LANDHEALSFIX, landbranch(), lib/lane.sh: comment and doc text alone).
  tskip=''
  if { ownland "$wt" && tskip=$TESTSKIPOWNER; } || { [ -n "${LANDHEALSFIX:-}" ] && tskip=$TESTSKIPHEALS; } || { testskip "$c" && tskip=$TESTSKIPPED$(mutskipped); }; then [ -z "$away" ] || away=$(git rev-parse "refs/heads/$BRANCH" 2>/dev/null)
    sec=0; rc=0; ran=''; own=''; repaired=''; TEST_REFUSED=''; rm -f "$wt.stop"; go=''; return
  fi
  mainredhold; rc=$?; [ $rc = 9 ] || return $rc; [ -z "$away" ] || away=$(git rev-parse "refs/heads/$BRANCH" 2>/dev/null) # main red: the step waits (mainredhold())
  sec=$SECONDS; stepwait start; rc=0; ran=''; own=''; repaired=''; TEST_REFUSED=''; TEST_OWNSKIP=''; rm -f "$wt.stop" "$wt.skiptests"
  # The times its own run took go on its test line (testlist.sh slowtests()); only a test rule files an issue about a test
  # file (testrulespass(), after the test line is recorded).
  testedhere "$wt" || own=1
  [ -z "$own" ] || { ran=1; tests "$wt"; rc=$?; [ $rc != 0 ] || slowtests "$wt" || :; }
  [ $rc != 0 ] || [ -z "$own" ] || { zerobounce || return 0; tested "$wt"; } # a change of code with no linked test goes back once (lib/zerotests.sh)
  sec=$((SECONDS - sec)); stepwait end # its own run's wait for a slot too, which norun() clears from TEST_WAIT
  # The owner's skip-tests ended its run (lib/skiptests.sh): land skips the step for this change (ownlandkeep(); cardlanding() writes the line), fix is a failed run for cardfailed(). A run that passed: the rule Mutation checks at Test step checks the card's changed test files (mutstep(), lib/mutate.sh), and a file under its minimum fails the step.
  [ "$TEST_OWNSKIP" != land ] || { ownlandkeep "$wt"; tskip=$TESTSKIPOWNER; TEST_OWNSKIP=''; rc=0; ran=''; own=''; go=''; return; }; [ "$TEST_OWNSKIP" != fix ] || rc=1; [ $rc != 0 ] || { mutstep "$wt"; rc=$?; [ $rc != 2 ]; } || { block "$c" "$n" "$wt" "test: the engine could not run the card's mutation check (rule Mutation checks), so nothing landed: $MUTWHY"; return; }
  # A run that failed ends any landing turn the card holds, through its fix or its wait for main or the machine, where
  # the card that fixes main would wait on it too.
  [ $rc = 0 ] || locked turnfree "$c"
  go=''
}
# card()'s wait for the machine hold or the repair lane (mainred.sh holdwait()), its seconds added to card()'s mainsec, as
# mainwaited() (card.sh) adds a wait for main: the landed line's waitSec counts it, so the drift watch does not count it as work.
# The same seconds are noted as the card's wait machine (waitnote(), lib/records.sh; the worktree is $CARDS/<card>).
holdwaited() { # <worktree> [lane]
  local hw=$SECONDS; holdwait "$@"; mainsec=$((mainsec + SECONDS - hw))
  [ $((SECONDS - hw)) = 0 ] || waitnote "${1##*/}" machine "$((SECONDS - hw))" || :; }
# Main is red at its commit as the card's test step starts (mainred.sh redhere()): its tests would fail
# on main's own failure and run again on main, so none starts. As after a failed run whose failures are all main's
# (cardfailed()), the card waits, holding no files, until main changes (redholdwait(); its seconds go to mainsec and are
# noted as its wait main, as mainwaited() does), then is fitted onto main and tested again. Its ready file stays, with any pass it holds,
# and a pass of its tests after the wait is marked on that file (tested()). Its worktree is
# still on the red commit while it waits on a claim, and settle() runs no test of the card while it waits,
# so it is fitted onto main first. It gives its files way for the wait even when it did so
# GIVEWAY times (giveway() red): the main-red fix card may need them, and both would wait. One whose claim could not be
# given way does not wait. Returns 9 when the step goes on (main is not red, or the card does not wait); else sets go
# and returns as cardfailed() does.
mainredhold() {
  local mwon rc hw
  mapfile -t mwon < <(redhere "$c") && [ ${#mwon[@]} -gt 1 ] || return 9
  if ! locked giveway "$c" "$wt" red; then
    claimflag test held; rc=$?; [ $rc != 2 ] || return 1; [ $rc != 0 ] || return 9
  fi
  echo "conveyor: card $c: main is red at ${mwon[0]:0:12} (${mwon[*]:1}): its tests do not start; it waits for main to change"
  hw=$SECONDS; redholdwait "$wt" "$c"; mainsec=$((mainsec + SECONDS - hw))
  [ $((SECONDS - hw)) = 0 ] || waitnote "$c" main "$((SECONDS - hw))" || :
  away=''; caught=''
  redbrief "$c" "$n" "$br"; settle "$c" "$n" "$wt" "$sprompt" land "$issue"; rc=$?
  [ $rc != 1 ] || return 1
  [ $rc = 0 ] || { rm -f "$wt.ready"; locked giveway "$c" "$wt"; go=next; return 0; }
  go=again; return 0
}
# A main-red fix card (issue 0, no branch) whose failed run's verdicts (mainred.sh verdicts()) are all main's, each
# a case another entry of the main-red record holds, and none a case of its own entry: those cases are other entries',
# for their fix cards to fix (mainred() gives a case that fails on a commit no open entry holds it for an entry of its
# own). Were it to wait for main, two fix cards that each fail only the other's cases would wait for good, with
# nothing landing to change main. Its change makes main no worse, so it goes on as passed: prints why. A case of its
# entry that it found itself (by: verdicts() adds each case its run fails on main to the entry of that commit,
# mainred(), which can be its own) is not one it fixes when another entry holds it too: else its own failure of
# another entry's case would hold it. Only an entry whose fix card is open (redopen()) holds a case: one whose card
# landed or closed stays in the record, but no card is left to fix a case that fails there again. Fails with 1 for
# any other card, and when the record cannot be read (the card then waits for main, as before); but with 2 for a Tests
# page repair the Foreman filed for the failing file (redfix.sh redtacard()): the fix a Foreman files for main,
# which no entry names, would wait for its own repair, and nothing would end that wait. Fails with 2, the
# failure the fix card's own to fix, for a case of its own entry, for a case no open other entry holds (one it found
# itself on its own entry's commit is for it to fix), for a run that stopped before some files ran (testfails()
# notRun: rules.failfast, which a fix card's run does not keep: cardlist.sh listcmd()), whose cases no verdict names,
# and for a run in which a file ran out of time (testfails() timeout or ownLimit: the time-out is the card's, though
# its file, named as the case, fails on main and another entry holds that file's name; testfails() gives stopped only
# with a timeout). A run in which a file did not start for a problem of the host (testfails() host) never comes here:
# it has no result (voidrun(), lib/testrun.sh: hostonly()), and cardfailed() returns before its verdicts.
redelse() { # <card> <issue> <branch> <verdicts() json> <testfails() of its run>
  local o=() l
  if ! { [ "$2" = 0 ] && [ -z "$3" ] && jq -e --arg c "$1" 'any(.reds[]; .card == $c)' "$MAINRED" > /dev/null 2>&1; }; then
    jq -r '.verdicts[]? | select(.verdict == "main") | .case' <<<"${4:-null}" 2>/dev/null | redtacard "$1" && return 2; return 1
  fi
  jq -e '(.notRun // []) == [] and .timeout == null and (.ownLimit // []) == []' <<<"${5:-null}" > /dev/null 2>&1 || return 2
  while IFS= read -r l; do ! redopen "$l" || o+=("$l"); done < <(jq -r --arg c "$1" '[.reds[] | select(.card != $c) | .card // ""] | unique[]' "$MAINRED" 2>/dev/null)
  jq -re --arg c "$1" --slurpfile v <(printf '%s' "$4") --argjson o "$(jq -cn '$ARGS.positional' --args "${o[@]}")" '[.reds[] | select(.card == $c) | .cases[] | select(.by != $c) | .case] as $own
    | [.reds[] | select(.card != $c and ((.card // "") | IN($o[]))) | .cases[].case] as $held
    | [$v[0].verdicts[] | select(.verdict == "main") | .case] | select(length > 0 and all(.[]; IN($held[]) and (IN($own[]) | not)))
    | "every case it still fails fails on main too, and each is a case of another entry, none a case it fixes (\(join(", "))): it does not wait for main; their own fix cards fix them"' "$MAINRED" 2>/dev/null || return 2
}
# A passing test line's fields (cardlanding(), pretest()): the run's (testrec()), its first run's (firstrun()) and its files' times (slowrec()).
# own: given and empty, the run was not its own (a run carried from a red run: cardlanding()), and the line carries no file times.
passrec() { jq -cn --slurpfile x <(testrec "$1" 0 "$2") --slurpfile r <(firstrun "$1" pass) --slurpfile s <([ -z "${3-1}" ] && echo '{}' || slowrec "$1") '$x[0] + $r[0] + $s[0]'; } # <worktree> <seconds> [own]
# The card's changed tests, before its first review session (cardreview(), lib/card.sh: after the bug-card check and
# growcheck()), so a change whose tests fail goes to its test-fix round before a review is paid for. They run as cardtest()
# runs them (tests(), on a test slot), with no lint gate and no push check, but only the test
# files the change adds or changes (tests() pretest: cardlist.sh owntests()), with their changed cases: the files the map,
# the links, the readers and the changed-tests command add run at the Test step (#2169). A change with no such file
# runs nothing here: on to the review, with no test line and no test slot. A pass writes a test
# line marked before: "review", and the Test step keeps its passes (tests(): <worktree>.rerun) and runs the rest of its list; a fail writes such a line too and goes the way
# of a failed Test step (cardfailed()): the same verdicts, fix session and limit of fix rounds (tfix), and this runs again
# after the fix. It runs once a card (pretested): never for a card that starts from a kept review (cardreview()'s land,
# or a port's one review: fin), nor while main is red (redmain()), with no test.fileCommand in the pack or when the
# project's checks fail (treecheck(): the Test step gives them their own fix): such a card goes to its review with no test line. A card that carries an earlier card's review only for its findings
# (resumeplan()) runs it: a block in it is never taken up at the tests with that review (issues.sh testkept()). A run
# again after main moved (cardfailed(): again) runs the checks before a review (prereview()) on the fitted tree first; onto a main that is red now it runs no test: the card goes to its review, as
# does a card whose main went red while it waited for its test slot (pretestok(), asked once tests() holds the slot).
# A fit onto a main that moved in these tests (cardfailed(): tmain) is not the Test step's: tmain is cleared on the way
# to the review, so a failure in the Test step after a later move of main is fitted onto main again (testroute(): moved).
# go: '' (on to the review), next (a fix round: no review this pass, so pass
# is not counted, and pretfix keeps the rounds given, as the review after them is no last review: loopstop()) or end. A fix session for a merged file that no longer parses (mergeparse()) is such a
# round too.
pretest() {
  local fc red
  go=end; [ -z "${pretested:-}" ] || { go=''; return 0; }; pretested=1 # card() sets pretested; a test that calls cardreview() alone may not
  # With the rule Skip the Test step on (testskip(), lib/testrun.sh) no test runs here either: on to the review, with no test line.
  if testskip "$c" || [ -n "$fin" ] || [ -z "$(owntests "$wt")" ] || redmain || ! packget test.fileCommand fc || [ -z "$fc" ]; then tmain=''; go=''; return 0; fi # tmain: a fit of an earlier run of these tests (cardfailed(): settle() gave next) is not the Test step's either
  while :; do
    # A fit onto main that moved (cardfailed(): settle()) may merge files that no longer parse: they are checked
    # before the tests run there, as cardtest() checks them; the fix session after a fail is a fix round with no review.
    mergeparse; sx=$?; [ -z "${parsecheck:-}" ] || { [ "$go" != next ] || { pretested=''; pass=$((pass - 1)); }; return $sx; }
    # The project's checks (donewhen.sh treecheck()) that fail, or cannot run, are not the tests failing: the Test step
    # stops on them before any test runs and gives them to their own fix (cardtest()). A test.fileCommand may run them
    # too, so no test runs here: on to the review, with no test line.
    treecheck "$wt" > /dev/null || { tmain=''; go=''; return 0; }
    began "$c" "$n" test '{"before":"review"}' # its start line marked too: the Board draws the run before the reviews, not as the Test step (track.jq)
    sec=$SECONDS; stepwait start; own=1; ran=1; repaired=''; TEST_REFUSED=''; rm -f "$wt.stop"; red=''
    tests "$wt" '' pretest; rc=$?; [ $rc != 0 ] || slowtests "$wt" || :; sec=$((SECONDS - sec)); stepwait end
    [ -z "$red" ] || { tmain=''; go=''; return 0; } # main went red while it waited for its test slot (pretestok()): no test ran, on to the review
    [ ! -s "$wt.stop" ] || { block "$c" "$n" "$wt" "test: $(<"$wt.stop")"; return; }
    voidrun "$wt" "$rc" > /dev/null || voids=0
    if [ $rc != 0 ]; then
      tbefore=review; go=end; cardfailed; sx=$?; tbefore=''
      case $go in
        # Fitted onto main (main moved, or its wait for main or the machine ended): the checks before a review
        # (prereview(): the merge's parse check, the trailers, the persisted-contract check) run again on the fitted
        # tree, as the review reads it, a fix of theirs a round with no review; then on a red main, on to the review.
        # go=end again before the tests run again: a block in them (tests(): .stop) ends the card, never a review.
        again) prereview; sx=$?; [ -z "$go" ] || { [ "$go" != next ] || pretested=''; return $sx; }
          ! redmain || { tmain=''; go=''; return 0; }; go=end; continue ;;
        next) pretested=''; pretfix=${tfix:-}; pass=$((pass - 1)); return 0 ;;
        '') ;; # the repair lane passed it, or its failures are other entries' (redelse()): it goes on as a pass
        *) return $sx ;;
      esac
    fi
    record "$c" "$n" test pass "$(passrec "$wt" "$sec" | jq -c --arg why "$repaired" '. + {before: "review"} + (if $why == "" then {} else {reason: $why} end)')"
    : > "$wt.timesrec"; pretold=$(pretestseen "$wt") # its times are on this line: the Test step that keeps this pass carries none of them (tests()); pretold: its counts and uncovered lines, for the review right after it alone (cardreview(), lib/card.sh)
    testrulespass > /dev/null
    tmain=''; go=''; return 0
  done
}
# pretest()'s check once tests() holds the test slot: it fails, and sets pretest()'s red, when main is red
# now, as main can go red while the card waits for a slot, after pretest() asked before the wait.
pretestok() { ! redmain || { red=1; return 1; }; }
# Whether main is red at its commit now, whichever card asks: the main-red record (mainred.sh) holds an entry for main's
# commit, with a case, whose fix card is not landed or closed (redopen()). redhere() answers only for a card that waits
# on main: not a main-red fix card, and for a run limited by --only or a loop with a limit on its picks (no LOOPFIX) only
# while the fix card runs.
redmain() {
  local now out
  [ -s "$MAINRED" ] && now=$(git rev-parse -q --verify "refs/heads/$BRANCH^{commit}" 2>/dev/null) || return 1
  out=$(jq -r --arg s "$now" '[.reds[]? | select(.sha == $s)] | first // empty | (.card // ""), (.cases[].case)' "$MAINRED" 2>/dev/null) || return 1
  [ "$(wc -l <<<"$out")" -gt 1 ] && redopen "$(head -n 1 <<<"$out")" < /dev/null
}
# A test line's fields (on jq's input) marked before: "review" while pretest() runs (tbefore), else as they are.
beforemark() { jq -c --arg b "${tbefore:-}" 'if $b == "" then . else . + {before: $b} end'; }
# The step a fit onto main in a failed run (cardfailed(): settle()) waits to begin: test while pretest() runs (tbefore),
# as the card has had no review yet and its start lines must not show it landing; else land.
tstep() { if [ -n "${tbefore:-}" ]; then echo test; else echo land; fi; }
# For a void run caused by a file's filter running no case (nocasewhy(), lib/zerotests.sh: <worktree>.noresult with no
# <worktree>.zerocase), records what the run passed (rerunlist()) so its changed/main lines do not force passed files
# to run again, keeps off lines (flaky and cache-off), and replaces every ok, fail and pass line of each file nocases()
# names with cases with a bare fail line (`fail<TAB><file>`) so the next try runs that file whole even when only its
# fail line puts it on the list (failsleft(), lib/testlist.sh).
# Rewrites <worktree>.rerun before logging so a failed write does not claim the file runs whole.
dropfilter() { # <card> <worktree> <exit>
  local z zf zcs ch b t off='' f tmp
  [ "$3" -le 128 ] && [ -s "$2.noresult" ] && [ -s "$2.rerun" ] || return 0
  z=$(nocases "$2" | grep $'\t') || return 0
  ch=$(sed -n '1s/^change\t//p' "$2.rerun")
  b=$(sed -n 's/^base\t//p' "$2.rerun")
  t=$(sed -n 's/^tree\t//p' "$2.rerun")
  if [ -n "$ch" ] && [ -n "$b" ] && [ -n "$t" ] && f=$(testfails "$2.test" 0) && f=$(nopass "$2" "$f"); then
    off=$(grep $'^off\t' "$2.rerun" 2>/dev/null || :)
    if ! { rerunlist "$2" "$ch" "$f" "$b" "$t" && { [ -z "$off" ] || printf '%s\n' "$off" >> "$2.rerun"; }; }; then
      echo "conveyor: card $1: could not update $2.rerun to drop empty filters" >&2
      return 0
    fi
  fi
  tmp=$2.rerun.new
  if { awk -F'\t' 'FILENAME == ARGV[1] { if ($1 != "") f[$1] = 1; next }
      ($1 == "ok" || $1 == "fail" || $1 == "pass") && ($2 in f) { next } 1' \
      <(printf '%s\n' "$z") "$2.rerun"
    awk -F'\t' '$1 != "" && !s[$1]++ { print "fail\t" $1 }' <<<"$z"; } > "$tmp" && mv -f "$tmp" "$2.rerun"; then
    while IFS=$'\t' read -r zf zcs; do
      [ -n "$zf" ] && [ -n "$zcs" ] || continue
      echo "conveyor: card $1: its filter (${zcs//$'\t'/, }) ran no case, so $zf runs whole"
    done <<<"$z"
  else
    rm -f "$tmp"
    echo "conveyor: card $1: could not update $2.rerun to drop empty filters" >&2
  fi
}
# A test run that failed (rc). go: again (the test step again: no result, a wait for main or the machine, or main
# moved), next (a fix round, one of TESTFIXES, or a fit onto main that went back) or landed; '' when the repair lane passed it,
# or when it is a main-red fix card whose failures are other entries' (redelse()). A main-red fix card whose failures
# all fail on main, but are its own to fix (redelse() 2, read as $? by the elif after its call), does not wait for
# main: its own entry holds main red for them (mainred.sh redlisted()), and the loop starts no fix card for an entry
# whose card it took before, its own or one that landed or closed (run.sh redfix()), so with no other landing under
# way nothing would end that wait. Its failure goes to a fix round instead, as does that of a Tests page card about the
# file of such a case (redelse() 2): the Foreman's fix for main. A run with no result because a file did not
# start for a problem of the host (voidrun()'s hostonly() reason, as no room in the temp space) is not counted among
# the runs with no result in a row when the runner waited for room for each such file (hostwaited(): up to the host
# file's testTmpWaitSec), as a block would keep the card in Needs you after the room comes back. One where a temp file
# or folder could not be made at all (a temp space out of inodes) had no wait, so it is counted: else the step ran
# again at once, with no cap and no word to anyone.
cardfailed() {
  # The worktree lacks a dependency folder main has and the failed test output points to a missing dependency or that
  # folder (depsblame(), lib/push.sh): the failure is the project's setup, not the change, and no run on main or fix
  # session mends it. The card is blocked saying so, with no test failures.
  t=$(depsblame "$wt" "$wt.test"); [ -z "$t" ] || { block "$c" "$n" "$wt" "$(depsreason "$t")"; return; }
  # A run with no result (voidrun(): killed by a signal, as by the service stopping or restarting, also under a
  # loop that adopted the card) proves nothing: nothing of it runs on main, goes to the main-red record, a wait
  # for main or a fix session. Its test line says so, and the test step runs again; the third such run in a row
  # blocks the card (a run with a result, a pass too, starts the count again: above). A host problem's run after a wait for room is not counted (above cardfailed()).
  # Its own run's files kept as passed and not run, and those it ran some cases of (testlist.sh carriedrec()): the
  # step that ran them whole is an earlier one. A run the owner's skip-tests fix ended (ownfix: cardtest()) is no void run and runs nothing on main: its failures so far go to the fix round.
  cr='{}'; [ -z "$own" ] || cr=$(carriedrec "$wt"); local ownfix=''; [ "${TEST_OWNSKIP:-}" != fix ] || ownfix=1; TEST_OWNSKIP=''
  if [ -z "$ownfix${MUTWHY=}" ] && t=$(voidrun "$wt" "$rc"); then
    [[ $t == "exit $rc: a problem of the host, not of a test: "* ]] && hostwaited "$wt" || voids=$((voids + 1))
    record "$c" "$n" test fail "$(tail -n 60 "$wt.test" 2>/dev/null | tr -d '\000' | jq -cRs --slurpfile x <(testrec "$wt" "$rc" "$sec") --slurpfile o <(printf '%s' "$cr") --arg r "no result: $t" \
      '$x[0] as $x | $o[0] as $o | sub("\n+$"; "") as $t | $x + $o + {reason: $r} + (if $t == "" then {} else {tail: $t} end)' | beforemark)"
    dropfilter "$c" "$wt" "$rc"
    [ "$voids" -lt 3 ] || { keepbody "$wt" "$issue"; block "$c" "$n" "$wt" "the changed tests gave no result 3 times in a row ($t); nothing landed."; return; }
    echo "conveyor: card $c: its test run gave no result ($t): the test step runs again"
    go=again; return
  fi
  out=$(testfails "$wt.test" "$rc"); [ -z "$ownfix" ] || out=$(ownfails "$wt" "${out:-null}"); [ -z "$MUTWHY" ] || out=''; [ ! -s "$wt.zerocase" ] || out=$(nopass "$wt" "${out:-"{}"}") # a changed test file that ran no case (lib/zerotests.sh) is a failure, which is the card's: nothing runs on main # with its first try's failures (lib/skiptests.sh); a failed mutation check (mutstep(), lib/mutate.sh) has none, and nothing runs on main
  # What still did not pass runs on main first (mainred.sh verdicts()): each failure's verdict goes on the test line.
  [ -z "$ownfix$MUTWHY" ] && [ ! -s "$wt.zerocase" ] && t=$(verdicts "$c" "$wt" "${out:-null}") || t='{"verdicts":[]}'
  # Where the failed run goes (testroute()). The machine is at fault (mainred.sh verdicts(): machine, issue 221), with no
  # failure the card's: its test line is `held`, not `fail` (the card's test step is not counted as failed), and it
  # waits for the machine hold (below).
  route=$(testroute verdicts "$t")
  record "$c" "$n" test "$([ "$route" = machine ] && echo held || echo fail)" "$(failline "$wt" "$rc" "$sec" "${out:-null}" "$t" "$cr" | beforemark | mutmark | zeromark "$wt" | jq -c --argjson o "${ownfix:-0}" 'if $o == 1 then . + {skipped: "owner"} else . end')"
  testrulespass > /dev/null
  # A failure that is the card's, or one whose verdicts could not be read (the empty list above), taken as the card's:
  # whether main moved, and the fix round, are read after the test rules ran.
  [ -n "$route" ] || route=$(testroute "$wt" "${out:-null}" "$t"); { [ -z "$ownfix" ] && [ ! -s "$wt.zerocase" ]; } || [ "$route" != moved ] || route=$(tmain=1 testroute "$wt" "${out:-null}" "$t") # the owner's skip-tests fix, or a changed test file that ran no case (lib/zerotests.sh): a fix round, main moved or not
  # Main is red: every failure the run again left fails on main too. The card waits in its test step, holding no
  # files (no fix session, no block) until main changes; then it is fitted onto main and tested again, as a card
  # whose main moved during its tests is. It is not put back on its old commit (#582): caught is cleared, so a
  # change that no longer applies there is brought onto main by a session, even after the landing's rebuild.
  # The machine is at fault (mainred.sh verdicts(): machine, issue 221), with no failure the card's: no fix session, no
  # block and no wait for main. The card waits, holding no files, until the machine hold goes (mainred.sh holdwait()), then
  # is fitted onto main as it is then and tested again, as after a wait for main. Before it waits, it is judged
  # in the repair lane (mainred.sh repairlane(), issue 222): a card the lane passes goes on as a card whose tests passed;
  # one that finds the lane held by another card waits until it is free, and is then tested and judged again.
  held=''; if [ "$route" = machine ]; then
    lane=0; repairlane "$c" "$wt" || lane=$?
    if [ $lane = 0 ]; then
      echo "conveyor: card $c: a case it still fails is the machine's, and the card repairs it: $REPAIRED"
      repaired=$REPAIRED; rc=0; tmain=''
    else
      if [ $lane = 2 ]; then echo "conveyor: card $c: a case it still fails is the machine's: it waits for the repair lane, which another card holds"
      else echo "conveyor: card $c: a case it still fails is the machine's, not main's, and the repair lane did not pass it ($REPAIRED): it waits until the machine passes its controls again"; fi
      rm -f "$wt.ready"; locked giveway "$c" "$wt"; began "$c" "$n" test
      holdwaited "$wt" "$([ $lane != 2 ] || echo lane)"; held=1
    fi
  elif [ "$route" = main ] && repaired=$(redelse "$c" "$n" "$br" "$t" "${out:-null}"); then echo "conveyor: card $c: $repaired"; rc=0; tmain=''; redt=$t redout=${out:-null}
  elif [ $? = 2 ]; then route=$(testroute "$wt" "${out:-null}" "$t")
    # Where it goes is testroute()'s: a fix round, else a run on main as it is now (moved, below), else a block once its fix rounds are used or its failure repeats.
    echo "conveyor: card $c: every case it still fails fails on main too, but it is the fix card of main, or its run timed out or left a file not run: it does not wait for main, and $(case $route in fix) echo 'its failure goes to a fix round' ;; moved) echo 'main moved, so what failed runs again on main as it is now' ;; repeat) echo 'its failure repeats one from before a fix round, so it is blocked' ;; *) echo 'its fix rounds are used up, so it is blocked' ;; esac)"
  elif [ "$route" = main ]; then
    echo "conveyor: card $c: every case it still fails fails on main too: it waits for main to change"
    # A card at the give-way limit gives its files way too (giveway() red): the main-red fix card may need them.
    rm -f "$wt.ready"; locked giveway "$c" "$wt" red; began "$c" "$n" test
    mapfile -t mwon < <(jq -r '.mainRun.sha, (.verdicts[] | select(.verdict == "main") | .case)' <<<"$t")
    mainwaited "$wt" "${mwon[@]}"; held=1
  fi
  if [ -n "$held" ]; then
    away=''; caught=''
    redbrief "$c" "$n" "$br"; settle "$c" "$n" "$wt" "$sprompt" "$(tstep)" "$issue"; rc=$?
    [ $rc != 1 ] || return
    [ $rc = 0 ] || { rm -f "$wt.ready"; locked giveway "$c" "$wt"; go=next; return; }
    go=again; return
  fi
  # Main moved since the card's commit (#582: it may have fixed what failed there, which the card's run did not
  # hold): the change is first fitted onto main as it is now and what failed runs again there, before any fix
  # round. Once before each fix round, so a card whose own change fails does not follow a busy main for ever.
  # caught is cleared, as after a wait on a red main above: a change that no longer applies on main is brought there
  # by a session, not put back on its old commit (settle()), where what failed would only run again as it did.
  # Fitted there (settle() claims its files again), it gives way for that run, as for a fix round (fixing).
  if [ "$route" = moved ]; then
    echo "conveyor: card $c: main moved since its commit: its change goes onto main as it is now, and what failed runs again there"
    tmain=1; rm -f "$wt.ready"; away=''; caught=''
    redbrief "$c" "$n" "$br"; settle "$c" "$n" "$wt" "$sprompt" "$(tstep)" "$issue"; rc=$?
    [ $rc != 1 ] || return
    [ $rc = 0 ] || { rm -f "$wt.ready"; locked giveway "$c" "$wt"; go=next; return; }
    # Away now, it claims its files again (settle()) once that run passes, before it lands, main moved or not.
    locked giveway "$c" "$wt" fixing; claimflag test away; rc=$?; [ $rc != 2 ] || return; [ $rc != 0 ] || away=1; go=again; return
  fi
  if [ "$route" = block ] || [ "$route" = repeat ] || [ "$route" = fix ]; then # repeat: the run repeats one before an earlier fix round (testroute(), attempts.sh testsigseen()), and blocks with its own reason
    tmain=''
    [ "$route" = fix ] || { testattempt "$(attemptkey "$n" "$c")" "$c" "$wt" "$((${tfix:-0} + 1))" "$rc" "${out:-null}" || :; keepbody "$wt" "$issue"; block "$c" "$n" "$wt" "the changed tests failed again $(if [ "$route" = repeat ]; then testrepeatwhy "${tfix:-}"; else printf 'after their %s fix rounds' "$tfix"; fi) (exit $rc$(jq -r '.notRun // [] | if . == [] then empty else "; the run stopped at its first failure, so these files did not run: " + join(", ") end' <<<"${out:-null}" 2>/dev/null)); nothing landed."$'\n'"$(tail -n 60 "$wt.test" 2>/dev/null | tr -d '\000')"; return; }
    tfix=$((${tfix:-0} + 1)); lintfixed=''; locked giveway "$c" "$wt" fixing; began "$c" "$n" fix; tfixbefore "$wt" "${out:-}" || :; testsigkeep "$wt" "${out:-null}" || : # testsigkeep(): this run's signature, which a run after the fix round that repeats it blocks on (testroute()); tfixbefore(): the tree before the first of the test-fix rounds in a row, and what failed, for the review after them (lib/failat.sh): with no base it gets no section
    # On the testFix seat (seat(): the builder's unless the control record sets testFix), at the effort of that seat, as every fix session of the card. Its prompt and its warm delta have the shots line (sh: mockupshots(), lib/mockup.sh) after the card prompt, as cardfix() puts it. Its prompt holds the earlier entries of the attempts record; this failure's entry is written after it, as the prompt gives its output (testattempt(), lib/attempts.sh). The failure after the last fix round (block, above) has its entry too, before the block's. t: the run's verdicts (above), for the prompt's notes (failnotes(), lib/failat.sh); td: the prompt without the card prompt, which session1() tells a warm session it resumes that did not compact and holds the card prompt.
    # bugdecided(): the owner's answer kept since the block of the card whose work this one took up unlocks the proved test files it names (lib/bugproof.sh).
    local tp td sh; redbrief "$c" "$n" "$br"; bugdecided "$wt" "$n" "${from:-}" "$issue"; sh=$(mockupshots "$wt"); tp=$(testfixprompt "$sprompt${sh:+$'\n\n'$sh}" "$wt" "$rc" "$out" "$(attemptkey "$n" "$c")" "$t"); td=$(testfixprompt "$sh" "$wt" "$rc" "$out" "$(attemptkey "$n" "$c")" "$t"); td=${td#"${td%%[!$'\n']*}"}; testattempt "$(attemptkey "$n" "$c")" "$c" "$wt" "$tfix" "$rc" "${out:-null}" || :; t=$(session "$wt" "$tp" fix testFix "$td" "$sprompt") \
      || { block "$c" "$n" "$wt" "fix: $t"; return; }
    fixed=$((fixed + 1)); t=$(mutsession "$c" "$n" "$wt" "$tp" fix testFix "$t") || { block "$c" "$n" "$wt" "fix: $t"; return; } # mutsession(): the rule Mutation checks at build or both (lib/mutate.sh)
    checked "$c" "$n" "$wt" "$issue" "$sprompt" fix "$t" || return
    tfixseen "$wt" || :; go=next; return # the section of what failed and what the rounds changed since that tree (tfixseen()), for the review after them (cardreview()): with none, that review has no section
  fi
  go=''
}
# A card of the loop (LOOPCARD, cardrun(), lib/run.sh) whose landing did not land, before it works again (its lint,
# checks, tests or a session): its land step was off the cap, so the loop may have filled the cap with new cards
# meanwhile. It sleeps, <worktree>.capheld and <worktree>.idle standing, until a turn of the loop finds room for it
# under the cap and takes both marks away (capfree()). It wakes the loop (wakeloop(), lib/control.sh), so with room
# already there that turn comes at once. Its start line marked waitFor: cap says so, and stop (halt(), lib/run.sh)
# and `shut` (shutopen(), lib/stuck.sh) end a card that waits here: no landing of it is under way. Its landing turn
# (turnon(), lib/claim.sh) ends first: a card that waits for that turn at its land step counts against the cap, so
# the two would wait on each other for ever. A card that no loop runs (land-branch, `lane fast land`) has no turn to
# let it go: it goes on at once. Nor does a main-red fix card or a Tests page repair card for main (capred(): named in
# MAINRED, or redfix.sh redtacard(); redfix(), lib/run.sh; pick.sh redtests()) wait: the cards that fill the cap may
# wait for main (mainwait(), lib/mainred.sh), so for its fix, and the loop picks no other fix card while it is open
# and does not itself wait for main (redfix(), redtests()). As it waits, its live record says so and is brought up to
# date (as in releasewait(), lib/push.sh), so `health` and the loop's stuck check (turnended(), lib/run.sh) see a card
# that waits.
# The wait is the card's wait cap, from every caller: opened (waitopen(), lib/waits.sh) before the start line marked waitFor: cap is written, and ended (waitend()) in one write once the wait ends, or by endcard() (lib/stuck.sh) when `shut` kills the card in it. So a card that `shut` ends at any point of the wait has the wait on its blocked line, up to the kill (bug: shut could kill it in a gap where the wait was not kept).
# Whether card $1 (issue $2) is a main-red fix card (an entry of MAINRED names it) or a Tests page card filed to
# repair main (redfix.sh redtacard(), matching redhere(), lib/mainred.sh): neither caphold() nor capask() holds such
# a card for room under the cap, as cards that fill the cap may wait for main; other issue-0 cards (follow-ups, heals,
# slices, non-repair Tests page cards) wait for room under the cap as issue-backed cards do.
capred() { # <card> <issue>
  [ "$2" = 0 ] && [ -s "${MAINRED:-}" ] || return 1
  jq -e --arg c "$1" 'any(.reds[]?; .card == $c)' "$MAINRED" >/dev/null 2>&1 \
    || jq -r '.reds[]?.cases[]?.case | strings' "$MAINRED" 2>/dev/null | redtacard "$1"
}
caphold() { # <card> <issue> <worktree> <the step it waits to work in> [why it waits, after "card <card>"] [more fields of the start line, a JSON object]
  local at m=${6:-'{}'}
  [ -n "${LOOPCARD:-}" ] && ! capred "$1" "$2" || { rm -f "$3.capheld"; return 0; }
  : > "$3.capheld" || return 0
  locked turnfree "$1"; waitopen "$1" cap || :
  record "$1" "$2" start ok "$(jq -cn --arg s "$4" --arg b "$([ "$4" != test ] || echo "${tbefore:-}")" --argjson m "$m" '{of: $s, waitFor: "cap"} + (if $b == "" then {} else {before: $b} end) + $m')" # before: in pretest()'s fit onto main (tstep())
  echo "conveyor: card $1 ${5:-did not land}; it waits for room under the card cap before it works again"; wakeloop
  at=$(date -u +%FT%TZ)
  while [ -e "$3.capheld" ]; do
    jq -cn --arg s "$4" --arg at "$at" '{step: $s, at: $at, last: (now | todate), turns: 0, files: {run: 0, of: null}, tests: null,
      action: "waiting for room under the card cap"}' > "$3.live.tmp" 2>/dev/null && mv -f "$3.live.tmp" "$3.live"
    : > "$3.idle"; sleep "$LIVE"
  done
  rm -f "$3.live" "$3.idle"
  waitend "$1" cap || :
}
# A card that slept out a wait at its claim (settle(), lib/claim.sh), before it works again: while it slept, capfree()
# left it out of its count and may have let a held card go in its slot. Then its <worktree>.capheld holds "owed", and
# it waits for room as a held card does (caphold(), which notes the wait). Only the card itself takes that mark away, here.
capowed() { # <card> <issue> <worktree> <the step it waits to work in>
  [ -s "$3.capheld" ] || return 0
  caphold "$1" "$2" "$3" "$4" "waited on another card"
}
# A card in its landing turn (landturn(), lib/claim.sh) that was off the cap (its land step's <worktree>.nocap) before
# its checks run: the loop may have given its slot to another card meanwhile. It asks for room as caphold() does, but
# keeps the turn: it marks <worktree>.capheld and wakes the loop, and its checks start only once capfree() takes the
# mark away (landturn() waits within its limit, TURNCHECKSEC, then gives the turn back). A card that caphold() lets go
# at once (no loop runs it, or capred()) gets no mark.
capask() { # <issue> <worktree>
  [ -n "${LOOPCARD:-}" ] && ! capred "${2##*/}" "$1" || return 0
  : > "$2.capheld" && wakeloop
}
# In the loop's turn (turncount(), lib/run.sh): lets go of the held cards (caphold()) while the cards that work and
# count against the cap (including other active cards such as `land-branch` cards, given as <other count>) are fewer
# than the cap, and takes away their .idle as it does, so a card let go counts from then.
# Only a card that waits on another card at its claim (settle(), lib/claim.sh: <worktree>.idle, with its live record
# naming that card and what it waited) is not counted here, so a card
# that waits on a held card's files does not keep it held for ever. A card that waits at its land step for the landing
# turn (landwait(), lib/claim.sh) also names a card, but it counts: it goes on with no look at the cap. Before a held
# card is let go in a turn that left such cards out, each of them gets "owed" in its <worktree>.capheld, so it waits for
# room when its wait ends (capowed()); one whose .idle is gone once the mark is written works already, so its mark goes
# and it counts. A card marked "owed" in an earlier turn that has no .idle counts, and its mark stays: its wait may have
# ended before it read the mark. Every other waiting card counts: it works again with no look at the cap (one that
# waits for its seat's CLI, cliwake(), lib/run.sh; for main or the machine hold, lib/mainred.sh).
capfree() { # <the loop's own cards in progress, "<pid> <card>" one a line> <the cap> [cards outside the loop]
  local p c s n=${3:-0} held=() lent=()
  while read -r p c; do
    [ -n "$c" ] && kill -0 "$p" 2>/dev/null || continue
    if [ -s "$CARDS/$c.capheld" ]; then [ ! -e "$CARDS/$c.idle" ] || continue
    elif [ -e "$CARDS/$c.capheld" ]; then held+=("$c"); continue
    elif [ -e "$CARDS/$c.idle" ] && jq -e '(.waits.on | type) == "string" and (.waited | type) == "object"' "$CARDS/$c.live" >/dev/null 2>&1; then lent+=("$c"); continue; fi
    read -r s 2>/dev/null < "$CARDS/$c.nocap" && [ "$s" = land ] && continue
    n=$((n + 1))
  done <<<"$1"
  [ ${#held[@]} != 0 ] && [ "$n" -lt "$2" ] || return 0
  for c in "${lent[@]}"; do
    [ -e "$CARDS/$c.capheld" ] || echo owed > "$CARDS/$c.capheld"
    [ ! -e "$CARDS/$c.idle" ] || continue
    [ ! -s "$CARDS/$c.capheld" ] || rm -f "$CARDS/$c.capheld"; n=$((n + 1))
  done
  for c in "${held[@]}"; do [ "$n" -lt "$2" ] || break; rm -f "$CARDS/$c.capheld" "$CARDS/$c.idle"; n=$((n + 1)); done
}
# The land step, its tests passed: lands, then files the follow-ups of a last review (landfile()), run again while a release run,
# an ordered or ready card or main moving holds it. go: landed, again (cardlanding() again), next or out.
cardland() {
  local capdue='' cb lst # capdue: a landing of this call did not land: the card counts against the cap again and waits for room before it works (caphold()); cb: the BLOCKED line of a contract refusal; lst: SECONDS at its land step's start
  while :; do
    # While a release run is under way (relhold(), lib/push.sh) it waits here, at its land step, and lands once the
    # run has ended: on main as the release left it, where it is fitted again (STALE, below).
    releasewait "$c" "$n" "$wt"
    # While another card has the landing turn (turnon(), lib/claim.sh) it waits here too, and lands after that card,
    # fitted onto main as that card left it (STALE, below). land() reads the turn under the lock (TURNHELD).
    landwait "$c" "$n" "$wt"
    # An ordered or a ready card went past this one since its claim (it holds its files only from its landing step,
    # so that is where it is passed): it claims again, waits for that card, and is fitted onto main as that card
    # left it. Gone past by an ordered card, it is reviewed again when main moved meanwhile; gone past only by ready
    # cards (claim(): fit), only when the fit changed its change, and its tests run again only then (testedhere()).
    # land() reads the same mark under the lock, so a card passed after this reading does not land: it comes back here.
    claimflag land passed; rc=$?; [ $rc != 2 ] || return
    if [ $rc = 0 ]; then
      # It is fitted again or runs its checks below: after a landing that did not land, it waits for room first.
      [ -z "$capdue" ] || caphold "$c" "$n" "$wt" land; capdue=''
      old=$(git -C "$wt" rev-parse HEAD 2>/dev/null)
      redbrief "$c" "$n" "$br"; settle "$c" "$n" "$wt" "$sprompt" land "$issue"; rc=$?
      [ $rc != 1 ] || return
      [ $rc = 0 ] || { rm -f "$wt.ready"; locked giveway "$c" "$wt"; go=next; return; }
      [ "$(git -C "$wt" rev-parse HEAD 2>/dev/null)" = "$old" ] || { go=again; return; }
    fi
    # A last NO-GO's findings, and the findings the judge found outside the card's change (<worktree>.outside,
    # judged()) after a GO too, are filed as follow-ups (followups()) once the card has landed (landfile()): fileup.
    if [ -n "$last" ] || [ -s "$wt.outside" ]; then
      # The earlier loop's last NO-GO is filed here, after the checks above read this card's own review: alone after a
      # GO, its findings before this review's after a NO-GO.
      [ -z "$last" ] || [ -n "$merged" ] || [ -z "$earlier" ] || { { if [ "$res" = GO ]; then printf '%s\n' "$earlier"; else grep -Ev "$NOTFINDING" <<<"$earlier"; cat "$wt.review"; fi; } > "$wt.review.new" \
        && mv -f "$wt.review.new" "$wt.review"; } || { block "$c" "$n" "$wt" "the engine could not put back the last review of the earlier loop, so it could not file the findings of that review"; return; }
      [ -z "$last" ] || merged=1
      # After a GO, the depth cap is read here: a follow-up at the cap files none of them, as after a last NO-GO.
      [ -n "$last" ] || { isfu=1; [ "$(fudepth "$issue")" -lt "$MAX_DEPTH" ] 2>/dev/null && isfu=''; }
      # The landed line's leftover says it landed on a NO-GO; its filing, that the follow-ups are on a filed line after it (DEPS landed()); at the depth cap, when a P0 or P1 gets its own card (capfiles(); bug: there it had none, so a pick took an issue that depends on this one while they were filed).
      left=''; [ -z "$last" ] || left='{"leftover":true}'; dec=''; fileup=1
      # A review with nothing to file blocks here, before it lands, at the depth cap or below it: the filing comes after
      # the landing, so a refusal then would leave on main a NO-GO that files nothing.
      if [ -n "$isfu" ]; then fileup=''; dec=$(tofile "$wt.review"); [ -n "$dec" ]; else fileable "$wt.review"; fi \
        || { block "$c" "$n" "$wt" "$(nofiling "$wt.review")"; return; }
    fi
    # A case that joined during its last test run stages its links before it lands (redbrief()).
    began "$c" "$n" land; lst=$SECONDS; redbrief "$c" "$n" "$br"
    reading fresh >/dev/null 2>&1 # the after reading of the landed line, asked for outside the lock
    { [ -z "$fileup" ] && ! capfiles <<<"$dec"; } || left=$(jq -c '. + {filing: true}' <<<"${left:-"{}"}") || { block "$c" "$n" "$wt" "the engine could not write filing on the landed line"; return; }; extra=$(zeroextra "$wt" "$(landextra "$left" "$yesfrom" "$ro")"); [ -z "$cwaived" ] || extra=$(jq -c --arg w "$cwaived" '. + {contractWaived: $w}' <<<"$extra"); [ "$tskip" != "$TESTSKIPOWNER" ] || extra=$(jq -c --arg r "$OWNSKIPLANDED" '. + {reason: $r}' <<<"$extra") # the owner's skip-tests land: its landed line says so
    t5=("$c" "$n" "$wt" "$cmsg" "$extra")
    # Landed: its follow-ups are filed, or its findings at the depth cap go on the self-heals list (landfile()). A card that finds main moved lands in one landing turn when it can (landturn(), lib/claim.sh).
    # Its attempts record: landone() (lib/claim.sh) removed it, unless the landed line has filing, which leaves it to here.
    landturn "${me:-}" "${t5[@]}"; rc=$?; [ $rc != 2 ] || return; [ $rc != 0 ] || { landfile && { ! jq -e '.filing == true' <<<"$extra" > /dev/null 2>&1 || landgone "$n" "$c"; } || return; go=landed; return; }
    # Not landed (main moved, a release run or a landing turn, a conflict): it lands no more now, so the loop counts it against
    # the cap again (capmark(), lib/run.sh) while it waits, rebuilds or runs its lint and checks again, until its next step begins.
    # Cards the loop started while it landed stay; before it works again (its lint, checks, tests or a session) it
    # waits for room under the cap among them (caphold()), so a landing that failed never puts more cards to work than the cap. A refusal goes on its land refused line (landrefused(), lib/claim.sh).
    rm -f "$wt.nocap"; landrefused "$t" "$lst" "${t5[@]}"
    # A main-red fix card refused as no open card holds a case it fails on main any more (REDGONE, landone(), read
    # under the lock as a card may be shut at any time before it lands): its tests run again, and their failure, now
    # its own, goes to a fix round (cardfailed(): redelse() 2).
    if [ "$t" = "$REDGONE" ]; then
      echo "conveyor: card $c: $t: its tests run again"
      redt='' redout=''; rm -f "$wt.ready"; caphold "$c" "$n" "$wt" land; go=again; return
    fi
    # Refused by the persisted-contract check on the commit it would land on (landone(), lib/claim.sh: its reason starts
    # "contract: "): it goes back to its landing gate, where contractgate() gives the
    # refusal its fix session. Bug: it was blocked with no fix session. A refusal met here again (cland), which that
    # gate did not give, blocks it, so the two never send it round without end.
    if [[ $t == "contract: "* ]]; then
      cb=$(grep -m 1 'BLOCKED:' <<<"$t") || cb='the check could not run'
      ! grep -qxF -e "$cb" <<<"$cland" || { go=out; return; }
      cland+=$cb$'\n'
    else
      [ "$t" = "$PASSED" ] || [ "$t" = "$STALE" ] || [ "$t" = "$REFITNO" ] || [ "$t" = "$RELHELD" ] || [ "$t" = "$TURNHELD" ] || { go=out; return; }
    fi
    # Passed, or main moved, or a release run began, or another card took the landing turn, while it went to land: it
    # filed no follow-up yet (landfile() files them once it lands). A release run or a landing turn: it waits for
    # its end above. Main moved: it is fitted
    # onto main as it is now and its checks run again there, its tests only when the fitted change is not the one that passed. A check that failed in its landing turn (REFITNO, landturn()): its landing gate and checks run again and deal with it.
    left=''; dec=''; fileup=''
    # Main moved, a check failed in its landing turn, or the contract check refused it: it is fitted again and runs its checks, or goes to a fix session,
    # so it waits for room first. Else (a card went past it, a
    # release run or another card's landing turn) it waits for room once it is found passed (above), which it may be
    # only after its wait for the run or the turn.
    [ "$t" != "$STALE" ] && [ "$t" != "$REFITNO" ] && [[ $t != "contract: "* ]] || { caphold "$c" "$n" "$wt" land; go=again; return; }
    capdue=1
  done
}
# Once cardland()'s card has landed: the follow-ups of its last review (fileup) are filed (followups()) and its filed
# line written after its landed line; or its P2 and P3 findings at the depth cap go on the self-heals list, each P0 or
# P1 its own card, its GitHub issues on a filed line (capheals(), dec). Bug: filed before land(), a landing by another card meanwhile refused it as STALE,
# so it withdrew them and filed them again. A failed step leaves the landing (landfail()): the card ends blocked, its
# review kept, or, with a follow-up not withdrawn, landed with its filing open; 1. The held issues the owner's FILE
# answers filed (askedfiled(), lib/decision.sh: each an issue number, or the card id of a follow-up card that an
# earlier engine made) go on its filed line as asked; with neither filing, on a filed line of
# their own. A list that cannot be read is a failed step too (ASKEDUNREAD), which `retry <card>` runs again (refiling(),
# commands/retry.sh), the whole step when the landing left follow-ups to file (refileup()).
landfile() {
  local fa up=$fileup$dec
  fa=$(askedfiled "$c" "$n") || { landfail "$ASKEDUNREAD: $fa"; return 1; }
  if [ -n "$fileup" ]; then
    fileup=''; ups=$(followups "$c" "$issue" "$wt.review") \
      || { landfail "the card landed, but the engine could not file its follow-ups. The findings are in the kept review: $ups"; return 1; }
    # Its filed line says why the loop whose findings it files ended: after a GO on a port, the earlier loop's;
    # outside: the outside findings filed, {finding, issue}; commitonly: those no card can fix, none filed (commitonly(), lib/followups.sh).
    fe=$ended; [ "$res" != GO ] || [ -z "$earlyend" ] || fe=$earlyend
    record "$c" "$n" filed ok "$(jq -c --argjson u "$ups" --argjson a "$fa" --slurpfile o <(cat "$wt.outfiled" 2>/dev/null) --arg cm "$(cat "$wt.commitonly" 2>/dev/null)" '. + {followups: $u} + (if $o == [] then {} else {outside: $o} end) + (if $cm == "" then {} else {commitonly: ($cm | split("\n"))} end) + (if $a == [] then {} else {asked: $a} end)' <<<"${fe:-"{}"}")"
  fi
  [ -z "$dec" ] || capheals "$c" "$n" "$issue" "$fa" <<<"$dec" \
    || { landfail "the card landed, but the engine could not write its leftover findings to the self-heals list, or file a P0 or P1 of them as its own card. The findings are in the kept review"; return 1; }
  [ -n "$up" ] || [ "$fa" = '[]' ] || record "$c" "$n" filed ok "{\"asked\":$fa}"
}
# landfile()'s failed filing: each follow-up it filed is withdrawn (unfile(), lib/followups.sh; a pending line too, as
# when GitHub made an issue whose reply was lost), then the card is blocked with <reason>. One that is not withdrawn
# (GitHub refused the close) stays in <card>.fucards and the card is not blocked: its landed line's filing stays open,
# so each issue that depends on its issue waits (filingnow(), DEPS), and revivefiling() (lib/gonewt.sh) withdraws it
# and blocks the card once its process is gone. Bugs: the card was blocked whatever the withdrawal did, which ended the
# filing with a follow-up open; and capheals()'s failure withdrew nothing, so an issue whose reply was lost stayed open.
# Run by `retry` (REFILE set: refileup(), commands/retry.sh), the card is blocked already and its review is in its kept
# folder (wt), so no second blocked line is written: what it filed is withdrawn, those capheals() noted in
# <cards>/<card>.fucards too, and REFILE is set to <reason>, with a note when one was not withdrawn (that retry's next
# run withdraws it first).
landfail() { # <reason>
  if [ -n "${REFILE:-}" ]; then
    REFILE=$1; { unfile "$n" "$wt.review" && unfile "$n" "$CARDS/$c.review"; } || REFILE+=" [a follow-up it filed could not be withdrawn; the next retry withdraws it first]"
    return 0
  fi
  unfile "$n" "$wt.review" || { echo "conveyor: card $c landed, but its filing failed and a follow-up it filed could not be withdrawn; its filing stays open until the loop withdraws it" >&2; return 0; }
  BLOCKFILING=1 block "$c" "$n" "$wt" "$1"
}
# Keep the issue body the card's last review read, in <worktree>.body, for the card that block() stops (keptway(): a
# retry takes up its kept patch with no build and no review only on that body). None when the issue is not known.
# The yes to a lint policy diff of the body the card resumed (lintkept()) goes with it: its hash, the count that yes is counted from (policyyes, lintyes()) and its visible-change
# yeses in this body (visiblelines, vislines(): none read is none; with the visible mark of a stop for a visible change, which a policy hash keeps alone too). Without them the next card asked again for a yes it had, or took the lint yes in this body for a visible one.
keepbody() { # <worktree> <issue json>
  local pb l; [ -n "$2" ] || return 0; pb=$(lintkept); [ -n "$pb" ] && jq -e 'objects' "$pb" >/dev/null 2>&1 || pb=/dev/null; l=$(vislines "$pb" "$2") || l='[]'
  jq -c --slurpfile was "$pb" --argjson l "$l" "$SEE"'(first($was[] | objects) // {}) as $o | (($o.policy | type) == "string") as $p | {body} + (if $p then {policy: $o.policy, policyyes: ($o | .policyyes // approvals)} else {} end) + (if $l != null then {visiblelines: $l} else {} end) + (if $o.visible == true and ($l != null or $p) then {visible: true} else {} end)' <<<"$2" > "$1.body" 2>/dev/null || rm -f "$1.body"
}
# The kept body the lint gate reads the owner's yes from (cardready()), by card()'s from, fromk, n and c: the resumed card's (resumeplan()), or
# for a main-red fix card, built from nothing on a retry, its entry's last given-back card's (redwas()). Nothing when none.
lintkept() { local pb=''; [ -z "$from" ] || { pb=$fromk/$from.body; [ -e "$pb" ] || pb=$CARDS/$from.body; }
  [ -n "$pb" ] || [ "$n" != 0 ] || { pb=$(prior 0 "$(redwas "$c")") && pb=$(jq -r --arg cs "$CARDS" 'select(.card != "") | if .kept != "" then .kept else $cs end + "/\(.card).body"' <<<"$pb"); } || pb=''; printf '%s' "$pb"; }
# Whether the `Visible change approved:` lines of an issue ($2, its json) are those of the kept body ($1, a .body file),
# in order, word for word. keptway() only counts them, so a condition edited in a line that was there shows only here.
sameyes() { # <kept body file> <issue json>
  local f=$YESLINES was
  was=$(jq -c "$f" "$1" 2>/dev/null) && [ "$was" = "$(jq -c "$f" <<<"$2" 2>/dev/null)" ]
}
# The approval lines an issue saying nothing visible changes had when its last card stopped for the owner's yes,
# as the .approvals file of its newest blocked card that kept one says; nothing when none did.
yesbase() { # <issue>
  local f v=''
  while IFS= read -r f; do [ ! -s "$f" ] || v=$(head -n 1 "$f"); done \
    < <(jq -r --argjson n "$1" --arg st "$ST" 'select(.issue == $n and .step == "blocked" and (.kept // "") != "") | "\($st)/\(.kept)/\(.card).approvals"' < <(stdb ask issue retried "$1" 2>/dev/null) 2>/dev/null)
  printf '%s' "$v"
}
# Whether the rebuild of a card that clashed in documentation alone (landconflict()) is a merge in doubt: it changed a
# file that did not conflict (<why>: conflictfiles(), lib/claim.sh) to other text than the clean three-way merge of main
# and the reviewed change (<worktree>.patch, made on <old>) made of it, or such a file conflicted in that merge. The
# patch-id cannot tell: it has no line numbers, so a line moved under another heading keeps it. Then the merge is in
# doubt (indoubt(), lib/claim.sh): no pass stands and tests() runs whole. A git step that fails counts as doubt.
# Return success only if the review still stands: no doubt and no Markdown edits against main or the reviewed tree.
docsdoubt() { # <worktree> <old> <why>
  local d rt nt h mt fs=() f r=0 rc=0
  local -A cf=() mcf=()
  d=$(mktemp -d) || r=1
  # rt: the tree the reviewed change made on <old>; nt: the rebuild's, on main at h; mt: the three-way merge of main (h)
  # and the reviewed tree (rt) on <old>; d/files: the files either changed.
  [ $r = 1 ] || { rt=$(export GIT_INDEX_FILE=$d/index; git -C "$1" read-tree "$2" && git -C "$1" apply --cached "$1.patch" && git -C "$1" write-tree) \
    && h=$(git -C "$1" rev-parse HEAD) && nt=$(git -C "$1" write-tree) && git -C "$1" diff -z --name-only --no-renames "$2" "$rt" > "$d/files" \
    && git -C "$1" diff -z --name-only --no-renames "$h" "$nt" >> "$d/files"; } 2>/dev/null || r=1
  if [ $r = 0 ]; then
    git -C "$1" merge-tree --write-tree --name-only --no-messages -z --merge-base="$2" "$h" "$rt" > "$d/merge" 2>/dev/null || rc=$?
    if [ "$rc" = 0 ] || [ "$rc" = 1 ]; then
      { IFS= read -r -d '' mt && [[ $mt =~ ^[0-9a-f]{40,64}$ ]] && { [ "$rc" = 0 ] || while IFS= read -r -d '' f; do [ -n "$f" ] || break; mcf["$f"]=1; done; }; } < "$d/merge" || r=1
    else r=1; fi
  fi
  if [ $r = 0 ]; then
    while IFS= read -r f; do [ -z "$f" ] || cf["$f"]=1; done < <(conflictfiles "$3")
    # The files the reviewed change or the rebuild changed, but the ones that conflicted: each must merge cleanly
    # (not in mcf) and match the three-way merge tree (mt vs nt).
    while IFS= read -r -d '' f; do
      [ -z "${cf["$f"]:-}" ] || continue
      if [ -n "${mcf["$f"]:-}" ]; then r=1; break; fi
      fs+=(":(literal)$f")
    done < <(sort -zu "$d/files")
    [ $r != 0 ] || [ ${#fs[@]} = 0 ] || git -C "$1" diff --quiet "$mt" "$nt" -- "${fs[@]}" 2>/dev/null || r=1
  fi
  [ -z "$d" ] || rm -rf "$d"
  if [ $r != 0 ]; then
    indoubt "$1" 'merge in doubt: the rebuild that brought the change onto main edited it outside the conflicts'
    return 1
  fi
  [ ! -s "$1.whole" ] && git -C "$1" diff --quiet "$rt" "$nt" -- '*.md' && git -C "$1" diff --quiet "$h" "$nt" -- '*.md'
}
# A landing that did not land (its reason in t): the one rebuild of a GO card whose change no longer applies to main,
# or else the one port of a finished loop; else the card blocks. go: next (review the rebuilt or ported change).
landconflict() {
  # The one rebuild: a card that got a GO (no last NO-GO), whose reviewed change does not apply to main as it is now.
  # The follow-ups of the judge's outside findings are filed when it comes back to land.
  if [ -z "$rebased" ] && [ -z "${last:-}" ] && [ -z "$ported" ] && [[ $t == "rebase onto main conflicts: "* ]]; then
    left=''; dec=''; fileup=''
    # Its change outside documentation (*.md) as reviewed (docs), and as tested when its tests passed on it (docpass),
    # when the clash is in documentation alone (docsonly()).
    docs=$(cardpatch "$wt" ':(exclude)*.md'); docsonly "$wt.patch" "$docs" || docs=''; docpass=''; ! testedhere "$wt" || docpass=$docs
    rebased=1; caught=1; locked giveway "$c" "$wt"; why=$t; old=$(git -C "$wt" rev-parse HEAD 2>/dev/null); printf '%s\n' "$old" > "$wt.base"
    # It waits for room before the reset, so the session starts on main as it is once the wait ends.
    cf=$(conflictof "$wt" "$old" "$why") || cf='{}'; caphold "$c" "$n" "$wt" rebase '' "$cf" # cf: what conflicted, on its start lines (conflictof())
    err=$(git -C "$wt" reset -q --hard "refs/heads/$BRANCH" 2>&1) \
      || { block "$c" "$n" "$wt" "$why [the engine could not reset the worktree to main for the rebuild:${err:0:300}]"; return; }
    began "$c" "$n" rebase "$cf"
    redbrief "$c" "$n" "$br"; t=$(session "$wt" "$(rebaseprompt "$sprompt" "$wt" "$why" "$old")" rebase) || {
      # The reviewed change goes back into the worktree, in place of the half-made rebuild, so block keeps it.
      git -C "$wt" reset -q --hard "$old" 2>/dev/null && git -C "$wt" clean -fdq 2>/dev/null && git -C "$wt" apply --index "$wt.patch" 2>/dev/null \
        || t="${t%%$'\n'*} [the engine could not put the reviewed change back in the worktree. The kept patch is what the failed rebuild left]$([[ $t != *$'\n'* ]] || printf '\n%s' "${t#*$'\n'}")"
      block "$c" "$n" "$wt" "rebase: $t"; return; }
    checked "$c" "$n" "$wt" "$issue" "$sprompt" rebase "$(jq -c --arg r "$why" '. + {reason:$r}' <<<"$t")" || return
    # A documentation clash may keep the test pass even when its resolution needs review.
    parsecheck=1; kept=''
    cardgit "$wt" add -A || ! cardhung "$c" "$n" "$wt" rebase || return 0
    if [ -n "$docs" ] && [ "$(cardpatch "$wt" ':(exclude)*.md')" = "$docs" ]; then
      if docsdoubt "$wt" "$old" "$why"; then kept=1; fi
    else docpass=''; fi
    go=next; return
  fi
  # The port `retry` would start, with no owner action: a card whose review loop finished (its one rebuild done, or a
  # last review's follow-ups to file) and whose landing still conflicts. It filed no follow-up yet; one session
  # brings the reviewed change (the patch land() wrote) onto main, a rebase step; one review of that port alone
  # follows, told PORTREVIEW (prv) on a card that began as a merge too (bug: it was told MERGEREVIEW), its own loop as on a retried card, then the tests and the landing, after which the loop's last NO-GO is
  # filed, after a GO too. Once a card, and never on a card that is itself the port of an earlier card's conflict: a
  # conflict after the port blocks for the owner.
  if [ -z "$ported" ] && [[ $t == "rebase onto main conflicts: "* ]] && [[ $was != "rebase onto main conflicts: "* ]] && [ -s "$wt.patch" ]; then
    ported=1; caught=1; pass=0; rounds=0; rm -rf "$wt.rounds"; rebased=''; tfix=''; pretfix=''; locked giveway "$c" "$wt"; why=$t; fin=$res; kp=$wt.patch; prv=$PORTREVIEW; old=$(git -C "$wt" rev-parse HEAD 2>/dev/null); printf '%s\n' "$old" > "$wt.base"
    finend=$ended
    left=''; dec=''; fileup=''
    cf=$(conflictof "$wt" "$old" "$why") || cf='{}'; caphold "$c" "$n" "$wt" rebase '' "$cf" # before the reset, as for the rebuild above
    err=$(git -C "$wt" reset -q --hard "refs/heads/$BRANCH" 2>&1) \
      || { block "$c" "$n" "$wt" "$why [the engine could not reset the worktree to main for the port:${err:0:300}]"; return; }
    began "$c" "$n" rebase "$cf"
    redbrief "$c" "$n" "$br"; t=$(session "$wt" "$(rebaseprompt "$sprompt" "$wt" "$why" "$old" port)" rebase) || {
      git -C "$wt" reset -q --hard "$old" 2>/dev/null && git -C "$wt" clean -fdq 2>/dev/null && git -C "$wt" apply --index "$wt.patch" 2>/dev/null \
        || t="${t%%$'\n'*} [the engine could not put the reviewed change back in the worktree. The kept patch is what the failed port left]$([[ $t != *$'\n'* ]] || printf '\n%s' "${t#*$'\n'}")"
      block "$c" "$n" "$wt" "rebase: $t"; return; }
    # Its rebase line has port: a retry counts only the reviews after it (resumeplan(), lib/card.sh), as pass and rounds start again here.
    checked "$c" "$n" "$wt" "$issue" "$sprompt" rebase "$(jq -c --arg r "$why" '. + {reason:$r, port:true}' <<<"$t")" || return
    parsecheck=1; go=next; return
  fi
  # A landing that failed after main did get the commit (its landed line could not be written) still files its
  # follow-ups (landfile()), its attempts record then gone (landgone()), then blocks with its own reason.
  [[ $t != "landed as "* ]] || { landfile && landgone "$n" "$c"; } || return
  # A landing conflict keeps the issue body its review read (.body), so that the port of its kept patch is built from
  # nothing when the issue's section of what customers or staff will see changes later (resumeplan(), keptway()).
  # Bug: it kept none, and a port of the old change ran on a rewritten issue.
  [[ $t != "rebase onto main conflicts: "* ]] || keepbody "$wt" "$issue"
  block "$c" "$n" "$wt" "$t"; return
}
# A card whose last review still holds a privacy hit in its own change after its PRIVFIXES fix rounds for it
# (afterreview(), lib/card.sh: after priv; issue 1670): nothing of it lands, and nothing waits for the owner. The hit
# goes on the self-heals list (healsadd(), lib/followups.sh) as a possible false hit of the privacy check; then the card
# is blocked, its work kept (block(), lib/push.sh), with a reason that starts with PRIVSHUT, which needsask() (lib/needsask.sh),
# run beside the card, puts to no owner though it reads the block before the shut, and which health's blocked (health(),
# lib/views.sh) and the snapshot's (lineparts(), pylib/snapshot/health.py; needsYou.blocked) leave out; and shut at once by the engine (shut()
# engine, lib/issues.sh: ENGSHUT), so `retry` can take it again. A hit that cannot be written to the list leaves the card
# blocked for the owner, saying so.
privshut() { # <card> <issue number> <worktree> <issue json> <the hit> <the review's number>
  local area t="review $6 still holds a privacy hit in the card's own change after $PRIVFIXES fix rounds"
  area=$(jq -r --arg p "$AREA" '.labels // [] | map(.name | select(startswith($p))) | .[0] // empty' <<<"$4" 2>/dev/null) || area=''
  healsadd "$1" "$2" "$area" "a possible false hit of the privacy check: $t" "$5" review >/dev/null \
    || { block "$1" "$2" "$3" "$t, and the hit could not be written to the self-heals list: ${5:0:300}"; return; }
  block "$1" "$2" "$3" "$PRIVSHUT: review $6 still holds it, so the card is shut with its work kept, and the hit is on the self-heals list as a possible false hit of the privacy check: ${5:0:300}"
  locked shut "$1" "$(jq -cn --arg c "$1" '[$c]')" engine >/dev/null || echo "conveyor: card $1 is blocked with its work kept, but it could not be shut" >&2
}

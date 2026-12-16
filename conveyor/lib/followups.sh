# SPDX-License-Identifier: Apache-2.0
# The last review said NO-GO: its finding lines are filed as follow-up issues once the card has landed (landfile(),
# lib/cardland.sh); a line the review
# repeats word for word is filed once. So is each finding the judge found real but not caused by the card's change
# (an OUTSIDE answer, judged(): <worktree>.outside), after the review's, whatever the last verdict; its block of the
# body gives the judge's reason (its Why line), and each goes to <worktree>.outfiled as {finding, issue} (issue: the
# number, or the card id of a follow-up card) for the filed line. One follow-up holds every finding of a group, in its
# ## Findings section (fufile(), lib/fufile.sh): those held for the owner, those released (rl), and the rest; a group of
# more than FUMAX is filed as follow-ups of FUMAX, in the review's order. Prints the new issue numbers as a JSON array.
# A finding its judge last sorted as self-heals, cleanup, already guarded or docs drift (HARMRULE, lib/review.sh) is
# never filed: it goes to the self-heals list or the docs list (healsadd()), and a review whose findings all went there
# files nothing and prints []. Each follow-up's body names the finding's kind and the judge's reason ("Kind:"); a finding with no kind is harm.
# With the control record's rules.followupissues false (the Rules tab's Cards with no GitHub issue: Review follow-ups On)
# each follow-up is a card with no GitHub issue instead (tcadd(), lib/testaction.sh), its body the issue's, naming its
# parent, and a `Depends on:` line with the parent card's id, so it is picked only once the parent has landed. A held card is held as the issue is (`control release <card id>`). None is
# an issue, so the array is empty. Each finding's card id, or #<issue> (a pending line before its create: fupend()), and the finding go to <worktree>.fucards, one
# a line, so unfile() can take them back out of the record. When a filing fails it prints the reason instead, and withdraws (closes) the ones
# it had already filed: the card ends blocked, landed, its review kept, so its findings stay in one place. One not
# withdrawn (GitHub refused the close) leaves the card landed, its filing open, until revivefiling() withdraws it (landfail(), lib/cardland.sh).
# A withdrawn follow-up is closed as "not planned", never "completed": nothing fixed its finding. The finding
# goes to <worktree>.withdrawn, in the order filed (the review's finding lines, as followups() reads them), and from
# the kept folder into the brief of the issue's next card; the comment names that issue.
# Each follow-up's body holds its depth, "Follow-up depth: N": its parent's depth (fudepth()) plus 1. A card whose
# issue is at the cap, MAX_DEPTH (the rule Follow-up depth, 3 at first: fudepthcap(), lib/paths.sh), files none, so no chain goes deeper: when it lands, its last review's P2
# and P3 findings go on the self-heals list with FUCAP as the reason, and each P0 or P1 gets its own card (capheals(),
# healscap(); issue 1670); when one cannot be written or filed the card ends blocked, landed, its review kept, once each it filed is withdrawn (landfail()). Below the cap, a harm P2 or P3 of a card whose issue is at depth 1 or more
# files none, unless it names a pipeline file: it goes on the self-heals list with FULOW as the reason (healsadd()). A depth followups() cannot read counts as the cap: each finding goes the same way. One not written or filed fails the filing.
# Each finding parked by FUCAP, FULOW, P2BATCH, PIPEHEAL or PIPERES is written with effect harm, or cleanup for a P2 or P3 marked [cleanup] (cleanmark()): it is a finding no judge sorted as a list kind.
# A finding that names one of the pack's pipelineFiles (how the engine builds, reviews, fixes, tests, lands or
# pushes), or a file under one (onpipeline()), files no follow-up: it goes on the self-heals list with PIPEHEAL as the
# reason and effect harm, a real bug that waits for the owner, who sorts and batches it there (#2542). A release
# fix card (cardkind() "release", lib/cardlanes.sh) keeps a held follow-up instead. A follow-up
# card that names one is filed with one more line in its body, "Cost to every card:", which reads "not assessed": nothing here assesses it.
# With the pack's standing kind review-followup on (auto.standing, lib/standing.sh), such a finding that names only
# files of the card's own change (ownonly()) is filed and not held: it only finishes or corrects the change the owner approved.
# Its release is logged in the ruling log, source "standing", kind review-followup; one that cannot be logged is held.
# One that holds a word of auto.reserved is not let through: it goes on the self-heals list with PIPERES as the reason.
# A second review block after review-retry goes to the owner in Needs you. Auto files no follow-up for it.
# For a legacy review-land retry, rlpick() releases the finding (rlfind) unless the whole finding holds a word
# of auto.reserved or an item of the owner's profile: that one is filed held (the control record holds its issue, as
# `control hold` does, as it is filed after the card lands: landfile(), lib/cardland.sh), and the snapshot lists it in Needs you (pipeline) while it is held.
# The whole test on main (the pack's test.main; a pack that names none has none): a card's test step runs only the
# tests of what the card touched, so the whole test is run here instead, by `serve` beside its cards and never by a
# card: no card waits on it, and only while the rule rules.nightly is on (maintest(), below). A run is due when main is at another commit than the last run's and the last try began
# MAIN_TEST_EVERY seconds ago or more. With the pack's test.mainAt (HH:MM, the host's local time) it is due once a
# day instead: when main is at another commit than the last run's, it is that time of the day or later, and the last
# try began before that time of the same day. One runs at a time (a lock: a loop that restarts on new code leaves the
# run of the loop before it going). It runs as a card's test step does (tests(): one of the machine's test slots, the
# timeout, its output and logs), in a worktree of that commit alone, $CARDS/maintest/wt.
# $MAINTEST keeps {sha: the commit of the last run that ended, at: when the last try began, pass: the last commit that
# passed, fail: null, or {issue, cases, from: the last pass, to: the commit that failed, since, exit} of the failure
# that stands, filed: [{issue, cases}], the issue last filed for each set of failing cases, full: the count of `ok <case>`
# lines of the output of the last run that passed}. A run that exits 0 with under 90% of full such lines is a short
# run, not a pass (a run that skipped half the suite would else be the last pass later failures are measured from): it
# keeps pass and full, and fails as below with the one case "a short run: ...", its issue saying "ran N of about M
# cases" with the end of its output. The snapshot gives fail
# to the Board's Needs you (mainTest) until a run passes. The commit is kept only once its run has ended and, when it
# failed, its issue was filed or added to: a try whose worktree or test slots could not be made, or that was killed,
# tested nothing, and a failure GitHub did not take reached no one, so the same commit is tried again when the next run
# is due (an hour on; with test.mainAt, the next day).
# Each failed case of a red run (testfails(); "<file>: <case>", or the case alone when the run's logs name no file: a
# case of the same name in another file is another case, with its own issue) is run alone one time on the
# same commit (fullalone(), lib/fulltest.sh). A case that passes that one rerun is flaky: an entry of the flaky-test
# record (flaky()), its source "main test <commit>", and it files nothing. A red run whose failed cases were all
# flaky, with no file that failed naming no case and no timeout, counts as a pass. The cases that failed alone file
# one issue of the pack's second priority (its last, when it has one) that names them, their failure lines and the
# commits since the last pass. A failure
# of the same cases while the issue filed for them is open adds a comment to it, with the commits up to the new one,
# and files none, whatever failed in the runs between; one whose issue GitHub says nothing of writes nothing, and
# keeps the issue (and, as any failure not written, is tried again).
. "$HERE/lib/standing.sh" || exit 1
. "$HERE/lib/fufile.sh" || exit 1 # fufile(): one follow-up of followups()
. "$HERE/lib/alreadyfix.sh" || exit 1 # alreadyfix(): the one rebuild of an ALREADY-DONE line the reviewer refused (nochange())
. "$HERE/lib/outsidehold.sh" || exit 1 # outsidenums(), outsidesnap(), outsideholds(): the issues outsidefacts() gives, and their holds
. "$HERE/lib/issueform.sh" || exit 1 # unfenced(), the one fence reader: the parent issue's release fix line (followups())
MAIN_TEST_EVERY=3600
mainput() { printf '%s\n' "$1" > "$MAINTEST.new" && mv -f "$MAINTEST.new" "$MAINTEST" || { rm -f "$MAINTEST.new"; return 1; }; } # <the record>
maintest() { # [now: the owner's own call, run whatever rules.nightly says]
  local cmd daily due=null sha was at wt=$CARDS/maintest/wt lock rc out f cases='[]' lines='[]' u r x pass n state='' prio title body told=true ran full short='' tail a
  { [ "${1:-}" = now ] || nightlyon; } && packget test.main cmd test.mainAt daily && [ -n "$cmd" ] || return 0 # serve's call (no argument): none while rules.nightly is off (nightlyon(), lib/control.sh; off by default), before the pack, the lock or the worktree
  mkdir -p "${wt%/*}" && { exec {lock}>>"$MAINTEST.lock"; } 2>/dev/null && flock -n "$lock" || return 0
  sha=$(git rev-parse -q --verify "refs/heads/$BRANCH^{commit}") && at=$(clock) || return 0
  if [ -n "$daily" ]; then
    [[ $daily =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]] \
      || { echo "conveyor: the whole test on main did not run: the pack's test.mainAt, \"$daily\", is not a time of day as HH:MM" >&2; return 1; }
    x=$(jq -rn --arg at "$at" '$at | fromdate') && due=$(p_date "$(p_date "@$x" +%F) $daily" +%s) || return 1
  fi
  was=$(jq -ce 'objects' "$MAINTEST" 2>/dev/null) || was='{}'
  jq -e --arg s "$sha" --arg at "$at" --argjson e "$MAIN_TEST_EVERY" --argjson due "$due" \
    '.sha != $s and if $due == null then (.at | type) != "string" or ($at | fromdate) - (.at | fromdate) >= $e
      else ($at | fromdate) >= $due and ((.at | type) != "string" or (.at | fromdate) < $due) end' <<<"$was" >/dev/null || return 0
  was=$(jq -c --arg at "$at" '. + {at: $at}' <<<"$was") && mainput "$was" || return 1
  out=$({ git worktree remove --force "$wt" 2>/dev/null; rm -rf "$wt" "$wt".*; git worktree prune
    git worktree add -q --detach "$wt" "$sha" && deps "$wt"; } 2>&1 < /dev/null) \
    || { echo "conveyor: the whole test on main did not run: its worktree could not be made: $out" >&2; return 1; }
  out=$(slot_pool 2>&1) || { echo "conveyor: the whole test on main did not run: $out" >&2; return 1; }
  # A test map that is due is made again from this run's coverage (lib/testmap.sh mapcovon(), maprefresh()).
  mapcovon "$wt" || :; tests "$wt" test.main; rc=$?; mapcovoff
  ran=$(sed 's/\x1b\[[0-9;]*m//g' "$wt.test" 2>/dev/null | grep -c '^ok ') || ran=0
  full=$(jq -r '.full | numbers' <<<"$was")
  if [ $rc = 0 ] && [ -n "$full" ] && [ $((ran * 10)) -lt $((full * 9)) ]; then
    short="ran $ran of about $full cases"
    mapstop "$wt" "the whole test on main $short"
    tail=$(sed 's/\x1b\[[0-9;]*m//g' "$wt.test" 2>/dev/null | tail -n 20); cases='["a short run: under 90% of the cases of its last full run"]'
  elif [ $rc = 0 ]; then
    maprefresh "$wt" || :
    git worktree remove --force "$wt" 2>/dev/null; rm -rf "$wt".*
    mainput "$(jq -c --arg s "$sha" --argjson r "$ran" '. + {sha: $s, pass: $s, fail: null, full: $r}' <<<"$was")"; return
  else
    mapstop "$wt" "the whole test on main failed"
    f=$(testfails "$wt.test" "$rc" test.main) || f='{"files":[]}'
    # Each named case alone, one time: one that passes is flaky; the others are the failure.
    while IFS= read -r u; do
      if r=$(fullalone "$wt" "$f" "$u" test.main) && [ "$r" = passed ]; then
        flaky "main test ${sha:0:12}" "$(jq -c --arg n "failed in the whole test on main, passed its one rerun" '[{case: .name, note: $n}]' <<<"$u")" >/dev/null \
          || echo "conveyor: the whole test on main: $(jq -r .name <<<"$u") passed its one rerun; the flaky-test record could not be written" >&2
      else
        cases=$(jq -c --argjson u "$u" '. + [$u.name]' <<<"$cases")
        lines=$(jq -c --argjson u "$u" '. + ["\($u.name): \($u.line // "failed") (failed its one rerun)"]' <<<"$lines")
      fi
    done < <(jq -c --arg cmd "$cmd" '[.files[] | .file as $f | .cases[] | {file: $f, case: .name, line,
      name: (if $f == $cmd or $f == "" then .name else "\($f): \(.name)" end)}] | unique_by(.name)[]' <<<"$f")
    # Every failure named a case, and each passed its one rerun: a pass.
    if [ "$cases" = '[]' ] && jq -e '(.files | length) > 0 and all(.files[]; .cases != []) and .timeout == null' <<<"$f" >/dev/null; then
      git worktree remove --force "$wt" 2>/dev/null; rm -rf "$wt".*
      mainput "$(jq -c --arg s "$sha" '. + {sha: $s, pass: $s, fail: null}' <<<"$was")"; return
    fi
  fi
  git worktree remove --force "$wt" 2>/dev/null; rm -rf "$wt".*
  pass=$(jq -r '.pass // ""' <<<"$was"); git rev-parse -q --verify "$pass^{commit}" >/dev/null 2>&1 || pass=''
  n=$(jq -r --slurpfile c <(printf '%s' "$cases") '$c[0] as $c | [.filed | arrays | .[] | select(.cases == $c) | .issue][-1] // empty' <<<"$was")
  [ -z "$n" ] || state=$(timeout 20 gh issue view "$n" --json state 2>/dev/null | jq -r '.state // ""' 2>/dev/null) || state=''
  if [ -n "$short" ]; then
    body="The whole test on main (the pack's test.main) $short at ${sha:0:12}. It named no failing case, but it ran under 90% of the cases of its last full run, so it is not a pass.

The end of its output:
\`\`\`
$tail
\`\`\`
"
  else
    body="The whole test on main (the pack's test.main) failed$([ "$state" != OPEN ] || echo " again, with the same cases,") at ${sha:0:12} (exit $rc; 124 is the ${TEST_TIMEOUT}s timeout).

Failing cases:
$(jq -r 'if . == [] then "the run named none" else .[] | "- " + . end' <<<"$cases")
$([ "$lines" = '[]' ] || jq -r '"\nTheir failure lines, each case run alone one time:", (.[] | "- " + .)' <<<"$lines")
"
  fi
  body="$body

$(if [ -n "$pass" ]; then echo "Commits since the last pass (${pass:0:12}..${sha:0:12}):"; git log --format='- %h %s' "$pass..$sha" | head -n 50
  else echo "No pass of it is recorded here yet: main is at ${sha:0:12}."; fi)"
  # The body goes to gh in a file, cut to stay under GitHub's limit (65536 characters). Bug: given as an argument, the body of a
  # few hundred failing cases passed the system's limit on one argument, so gh could not start and nothing was filed.
  [ ${#body} -le 65000 ] || body="${body:0:64900}"$'\n\n'"(The rest is cut: GitHub takes no longer text.)"
  if [ "$state" = OPEN ]; then
    printf '%s' "$body" | gh_write issue comment "$n" --body-file - >/dev/null 2>&1 || { told=false; echo "conveyor: the whole test on main failed again; no comment could be added to #$n" >&2; }
  elif [ -z "$n" ] || [ "$state" = CLOSED ]; then
    prio=$(jq -r '.[[1, length - 1] | min]' <<<"$PRIOS"); a=$(filearea "" "$(casefile "$(jq -r '.[0] // ""' <<<"$cases")")") || a='' # its first case's file's area (lib/areas.sh)
    title=$(jq -r --arg s "${sha:0:12}" --arg short "$short" 'if $short != "" then "The whole test on main " + $short + " at " + $s else
      "The whole test fails on main" + (if . == [] then " at " + $s
      else ": " + (.[:3] | join(", ")) + (if length > 3 then " and \(length - 3) more" else "" end) end) end | .[0:200]' <<<"$cases")
    local item='The cause of the short or failing whole test run is fixed and covered by a focused test.'
    if [ -z "$short" ] && [ "$cases" != '[]' ]; then
      item="The failing cases named above pass in the card's Test step, and a focused test covers their cause."
    fi
    n=$(printf '%s\n\n## Done when\n- %s' "$body" "$item" | gh_write issue create --title "$title" --label "$TYPE" --label "$prio" ${a:+--label "$a"} --body-file - 2>&1 | grep -oE '/issues/[0-9]+' | tail -n 1); n=${n##*/}
    [ -n "$n" ] || { told=false; echo "conveyor: the whole test on main failed; its issue could not be filed" >&2; }
  else
    told=false; echo "conveyor: the whole test on main failed again; the state of #$n could not be read" >&2
  fi
  mainput "$(jq -c --slurpfile c <(printf '%s' "$cases") --argjson n "${n:-null}" --arg p "$pass" --arg s "$sha" --arg at "$at" --argjson rc "$rc" --argjson told "$told" \
    '$c[0] as $c | ([.fail | objects | select(.cases == $c) | .since][0]) as $since
     | . + (if $told then {sha: $s} else {} end) + {fail: {issue: $n, cases: $c, from: (if $p == "" then null else $p end), to: $s, since: ($since // $at), exit: $rc}}
     | if $n == null then . else .filed = [.filed | arrays | .[] | select(.cases != $c)] + [{issue: $n, cases: $c}] end' <<<"$was")"
}

# FUCAP, the reason of a finding put on the self-heals list at the cap (capheals()), is set with the cap it names (fudepthcap(), lib/paths.sh).
FUMAX=8 # the most findings one follow-up holds (fufile()): a group of more is filed as cards of FUMAX, in the review's order
FULOW="its issue is a follow-up, so a P2 or P3 harm finding of it goes on the self-heals list, not to a follow-up of its own" # the reason of such a finding (followups())
# The reasons of a finding on a pipeline file that nothing lets through (followups()), and of one a word of auto.reserved held back.
PIPEHEAL="it names a pipeline file, so it waits on the self-heals list as a real bug for the owner, not as a held follow-up card"
PIPERES="it holds a word of auto.reserved, so it waits on the self-heals list for the owner"
# The reason of a finding of a review with no P0 or P1 finding while the rule p2followups is batch (followups()).
P2BATCH="its review named no P0 or P1 finding and the rule p2followups is batch, so it waits on the self-heals list for a harm batch card, not a follow-up of its own"
leftovers() { { grep -Ev "$NOTFINDING" "$1" 2>/dev/null || [ $? = 1 ]; } | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//' | awk '!seen[$0]++'; } # <review file>: its finding lines, each once; none (a GO) is no failure, a file not read is
# <review file>: the findings followups() files, in its order: the review's finding lines (leftovers()), then the
# findings of <worktree>.outside that are not among them, each once; none the judge last sorted as a kind kept off the
# belt (healsleft()), which go to their list instead, and none followups() put on the self-heals list with FUCAP, FULOW, PIPEHEAL or PIPERES (<worktree>.fulow), so unfile() pairs each filed one with its own.
tofile() { { leftovers "$1"; outsideleft "$1"; } | awk 'NF && !seen[$0]++' | grep -vxF -f <(healsleft "$1"; cat "${1%.review}.fulow" 2>/dev/null); }
# <review file>: the findings the judge of a card that is no follow-up accepted and last sorted as a kind kept off the
# belt (LISTKINDS; <worktree>.effects, judged()), each once: its fix rounds fixed none of them when the review holds one still.
healsleft() { jq -r --argjson k "$LISTKINDS" 'select(.effect | IN($k[])) | .finding' "${1%.review}.effects" 2>/dev/null; }
# The findings on stdin, JSON lines with line (donewhen.sh findings(), repeats()), that are harm: all but those the judge
# of <worktree>'s review last sorted as a kind kept off the belt (<worktree>.effects, healsleft()). A finding with no kind
# is harm. Only a harm finding becomes a follow-up: the others go to their list (followups()). A repeated harm P0 or P1 ends
# the fix loop as a repeat whatever else the review holds (afterreview(), lib/card.sh); a repeat of any kind ends it so too
# when every P0 or P1 of the review is a repeat (loopstop(), given the repeats unfiltered), as a repeated cleanup P2 with no P0 or P1.
harmonly() { # <worktree>
  jq -c --slurpfile e <(jq -c 'objects' "$1.effects" 2>/dev/null || :) --argjson k "$LISTKINDS" '. as $f | select(any($e[]; .finding == $f.line and (.effect | IN($k[]))) | not)'
}
# <review file>: fileable(): followups() has a finding to file or list (a finding line of the review, or an outside one the judge did not sort off the belt), asked before the landing as the filing comes after; else nofiling(): why, with the reviewer's first UNPROVEN line, else its VERDICT line (as afterreview() quotes one), cut at 200 characters.
fileable() { [ -n "$(leftovers "$1")" ] || [ -n "$(outsideleft "$1" | tr -d '[:space:]')" ]; }
# <review file>: the findings of <worktree>.outside, one a line, but those the judge last sorted off the belt
# (healsleft()): the outside candidates of both tofile() and fileable(), so the landing check and the filing agree.
outsideleft() { jq -r '.finding' "${1%.review}.outside" 2>/dev/null | grep -vxF -f <(healsleft "$1"); }
nofiling() { local w; w=$(grep -m1 '^UNPROVEN:' "$1" || grep -m1 '^VERDICT:' "$1"); echo "the last review said NO-GO and named no finding to file${w:+: ${w:0:200}}"; }
# <finding>, the pack's pipelineFiles on stdin: prints 1 when the finding names one of them, or a file under one. Each
# path is read as git would: "." parts and doubled slashes dropped, ".." taking the part before it, so another
# spelling of a listed file is that file, and a longer name that starts with one (a.sh.bak) is not. A name may hold
# spaces: every run of words between the finding's other separators is a candidate. A "*" is a separator too, so a
# name in Markdown emphasis (**conveyor/lib/**) is that name. The sentence marks a candidate ends in (".", "?", "!") are dropped.
# A candidate with its leading and closing "_" dropped is a candidate too, so a name in emphasis of underscores
# (__conveyor/lib/__) is that name, and a name that starts or ends in "_" is still read whole.
onpipeline() {
  jq -r --arg f "$1" 'def norm: reduce (split("/")[] | select(. != "" and . != ".")) as $s ([]; if $s == ".." and length > 0 and .[-1] != ".." then .[:-1] else . + [$s] end) | join("/");
    map(norm) as $e | [$f | scan("[^\\]\\[:,;()\u0027\"`<>*]+") | [splits("\\s+") | select(. != "")] as $w
      | range(0; $w | length) as $i | range($i + 1; ($w | length) + 1) as $j | $w[$i:$j] | join(" ") | sub("[.?!]+$"; "") | (., (sub("^_+"; "") | sub("_+$"; ""))) | norm]
    | if any(. as $p | $e | any(. as $x | $x == "" or $p == $x or ($p | startswith($x + "/")))) then "1" else "" end'
}
# <finding> <worktree>: prints 1 when the finding names a file, and each file it names is one of the worktree's staged
# change (the card's change, as its review read it); a name with no folder counts as the changed file of that name. A
# file it names: a word with a "/" that ends in an extension or a "/", is a tracked path, or starts with a tracked
# top folder (a new file: conveyor/lib/newguard, or in a new folder: conveyor/lib/guards/newguard); or a word that is a tracked file's name or a changed file. A word is a run of
# letters, digits and _.@+/- (so a ":<line>" is not part of it), its leading "./" and closing "." dropped; a word that
# names no file as written is read again with its leading and closing "_" dropped (Markdown emphasis:
# __conveyor/lib/newguard__). Bug it stops: a follow-up that changes another pipeline file let through with no
# one asked.
ownonly() {
  jq -rn --arg f "$1" --rawfile ch <(git -C "$2" diff --cached --no-renames --name-only 2>/dev/null) --rawfile tr <(git -C "$2" ls-files 2>/dev/null) '
    def lines: split("\n") | map(select(. != ""));
    ($ch | lines) as $c | ($tr | lines) as $t | ($t | map(split("/")[-1])) as $tn | ($c | map(split("/")[-1])) as $cn
    | ([$t[] | select(contains("/")) | {key: split("/")[0], value: true}] | from_entries) as $d
    | def named: . != "" and ((contains("/") and (test("\\.[A-Za-z0-9]+$") or endswith("/") or IN($t[]) or $d[split("/")[0]])) or IN($tn[]) or IN($c[]));
    [$f | scan("[A-Za-z0-9_.@+/-]+") | sub("^(\\./)+"; "") | sub("\\.+$"; "")
       | [., (sub("^_+"; "") | sub("_+$"; "") | sub("^(\\./)+"; "") | sub("\\.+$"; ""))] | map(select(named)) | .[0] // empty]
    | if length > 0 and all(IN($c[]) or ((contains("/") | not) and IN($cn[]))) then "1" else "" end'
}
# <worktree>: prints the first finding of its review (<worktree>.review) that quotes a word the privacy check flags
# (privwords(), lib/issues.sh) that names a hit the check finds in the lines the card's staged change adds: the finding's
# word, with its leading and closing marks (quotes, brackets, a closing . or :) aside, as written or with its string
# escapes decoded (\/<home>\/x is /<home>/x; <home> here is the home folder), is at a place in a flagged added word
# (as written or decoded) where every text the check passes to its left (from the added word) and every text it passes
# to its right, with the finding's word between them, is flagged, and no letter, digit, _ or - (or a . or @ before one)
# goes on after it. So $C/<home>/hf (a folder under a variable) is no hit for /<home>/hf, nor is /<home>/hf2, and in
# PATH=/<home>/y/bin:/<home>/x/bin /<home>/x/bin is a hit though /<home>/y/bin is one too. Such a finding is a privacy hit in the card's own change: a follow-up
# would land the hit on main, so the card fixes it (card.sh). A terms file the host file names that cannot be read does not
# stop the check: the built-in patterns are still checked (bug: the gate was off for a home path). Prints nothing when
# the check could not be made.
privown() {
  local f w x t l terms added hits
  added=$(git -C "$1" diff --cached --no-renames -U0 2>/dev/null | grep -E '^\+' | grep -vE '^\+\+\+ ') || return 0
  hits=$(privwords "$added" 2>/dev/null || privwords "$added" builtin 2>/dev/null) && [ -n "$hits" ] || return 0
  # occ: each place {a, s, e} a flagged added word $a holds the finding's word $w; cuts: each text checked for it: its
  # left and right contexts, and the two with the place between them.
  local occ="def unesc: $UNESCAPE;"'def forms: [., unesc] | map(gsub("[\\n\\r]"; " ")) | unique;
    def occ: ($w | forms | map(select(. != ""))) as $f | [$h | split("\n")[] | select(. != "") | split("\t")[1:] | join("\t") | forms[]] | unique[] as $a
      | $f[] as $x | ($x | length) as $n | range(0; ($a | length) - $n + 1) as $s | select($a[$s:$s + $n] == $x)
      | select($a[$s + $n:] | test("^([A-Za-z0-9_-]|[.@][A-Za-z0-9])") | not) | {a: $a, s: $s, e: ($s + $n)};
    def cuts: occ | . as $o | range(0; $o.s + 1) as $k | range($o.e; ($o.a | length) + 1) as $m | $o.a[$k:$o.s], $o.a[$o.e:$m], $o.a[$k:$m];'
  terms=$(termsfile); t=$(mktemp) || return 0
  while IFS= read -r f; do
    while IFS=$'\t' read -r x w; do
      w=$(sed -E 's/^[^[:alnum:]/~\\]+//; s/[^[:alnum:]]+$//' <<<"$w")
      [ -n "$w" ] || continue
      # Bug: the finding's word as a substring of a flagged added word (PATH=$C/<home>/hf:/<home>/hf2 is flagged for
      # /<home>/hf2, and a finding quoting /<home>/hf matched it), and that word taken out while another hit stayed
      # (/<home>/x/bin in PATH=/<home>/x/bin:/<home>/y/bin, missed).
      jq -rn --arg w "$w" --rawfile h <(printf '%s' "$hits") "$occ"'[cuts] | unique[]' > "$t" || continue
      [ -s "$t" ] || continue
      # A terms file that cannot be read is retried with the built-in patterns, so its error is not printed.
      l=$("$HERE/privacy/check.sh" ${terms:+--terms "$terms"} "$t" 2>/dev/null); [ $? -le 1 ] || l=$("$HERE/privacy/check.sh" "$t"); [ $? -le 1 ] || break 2
      jq -en --arg w "$w" --rawfile h <(printf '%s' "$hits") --arg l "$l" --arg p "$t:" "$occ"'([cuts] | unique) as $c
        | ([$l | split("\n")[] | select(startswith($p)) | ltrimstr($p) | split(":")[0] | {key: $c[tonumber - 1], value: true}] | from_entries) as $hit
        | any(occ; . as $o | all(range(0; $o.s + 1) as $k | select($hit[$o.a[$k:$o.s]] | not)
          | range($o.e; ($o.a | length) + 1) as $m | select($hit[$o.a[$o.e:$m]] | not) | $o.a[$k:$m]; $hit[.] // false))' >/dev/null \
        && { printf '%s\n' "$f"; rm -f "$t"; return 0; }
    done < <(privwords "$f" 2>/dev/null || privwords "$f" builtin 2>/dev/null)
  done < <(leftovers "$1.review")
  rm -f "$t"; return 0
}
# <text>: a follow-up's title, the text cut at 200 characters; a word the cut falls in is dropped, unless it is the title's only word, and a
# code span the cut leaves open is closed with its own backticks, or dropped when nothing of it is left. Bugs: an example.com address cut at its
# last letter read as another address, so the privacy check did not file the follow-up; a lone backtick showed as text on the Board (fill()).
# The closing backticks fit inside the 200: a title they push past it is cut again, shorter by as much (the second argument, the cut). Bug:
# tcput() and the snapshot cut the title at 200 characters and dropped a closing backtick added at character 201.
futitle() { # <text> [<cut>]
  local n=${2:-200} t s o='' in='' re='^[^`]*(`+)(.*)$'; t=${1:0:n}; [ ${#1} -le "$n" ] || [[ ${1:n:1} == [[:space:]] ]] || [[ $t != *[[:space:]]* ]] || t=${t%[[:space:]]*}
  s=$t; while [ ${#1} -gt "$n" ] && [[ $s =~ $re ]]; do s=${BASH_REMATCH[2]}; if [ -z "$o" ]; then o=${BASH_REMATCH[1]} in=$s; elif [ "${BASH_REMATCH[1]}" = "$o" ]; then o=''; fi; done
  [ -z "$o" ] || { t=${t%"${t##*[![:space:]]}"}; if [[ $in == *[![:space:]]* ]]; then t+=$o; else t=${t%"$o"}; t=${t%"${t##*[![:space:]]}"}; fi; }
  [ ${#t} -le 200 ] || { futitle "$1" $((n - ${#t} + 200)); return; }; printf '%s' "$t"
}
# Withdraws the follow-ups followups() filed: each <follow-up issue> and each card, #<issue>, pending ?<title> or pending card ~<title> (fulost(), lib/fufile.sh) of <review>.fucards (one line a finding: one follow-up holds several), each once.
# An issue is closed; a card with no GitHub issue is taken out of the record while no card has picked it. Each finding goes to <review>.withdrawn, so the next brief carries it. Fails when one is not withdrawn (GitHub refused the close, a record not written): its line alone stays in <review>.fucards, so revivefiling() (lib/gonewt.sh) tries again. Bug: the file went whatever the close did, and the filing ended with the follow-up open.
unfile() { # <parent issue> <review file> <follow-up issue>...
  # shellcheck disable=SC2034 # open: the open issues fulost() (lib/fufile.sh) read, once a call
  local n=$1 r=$2 i j rc=0 left='' open=''; local -A shut=(); shift 2
  for i; do fushut "$i" || rc=1; done
  [ ! -s "${r%.review}.fucards" ] || while IFS=$'\t' read -r i j; do
    if [[ $i == [?~]* ]]; then fulost "${i:1}" "$j" "$([ "${i:0:1}" = '?' ] || echo card)" || { left+=$i$'\t'$j$'\n'; rc=1; }; continue; elif [[ $i == '#'* ]]; then fushut "${i#'#'}"; else [ -n "${shut[$i]:-}" ] || { tcdrop "$i" && shut[$i]=1 || shut[$i]=0; }; [ "${shut[$i]}" = 1 ]; fi && printf '%s %s\n' "$i" "$j" >> "${r%.review}.withdrawn" || { left+=$i$'\t'$j$'\n'; rc=1; }
  done < "${r%.review}.fucards"
  if [ -n "$left" ]; then printf '%s' "$left" > "${r%.review}.fucards.new" && mv -f "${r%.review}.fucards.new" "${r%.review}.fucards"; else rm -f "${r%.review}.fucards"; fi; return $rc
}
fushut() { # <issue>: unfile() closes it, once (its shut and n); fails when it is not closed
  [ -n "${shut[$1]:-}" ] || { gh_write issue close "$1" --reason "not planned" --comment "Conveyor: the card this follows up landed, but the engine could not file all of its follow-ups; withdrawn. The card's review of #$n is kept with its findings." >/dev/null 2>&1 && shut[$1]=1 || shut[$1]=0; }; [ "${shut[$1]}" = 1 ]
}
# rlpick <finding> <held>: what followups() does with the finding whose fix did not hold on a card the owner's
# standing order lands (rlfind: resumeplan(), lib/card.sh; landable(), commands/retry.sh), on any file. "rl" when the
# whole finding holds nothing of <held> (heldlist(), lib/standing.sh): its follow-up is filed released, and its issue
# released too, as a filing mark (`control filing on`) would hold it at its first sight (adopted(), lib/control.sh).
# "hold" when it holds something: held on a pipeline file, even when review-followup would free it; not released on
# another. Nothing for another finding. Bugs: a reserved word past the block reason's first 300 characters, and a
# profile item (free reads auto.reserved alone), were released; one on a file outside pipelineFiles was held by filing.
# The rule p2followups (control rules p2followups=queue|hold|batch) for a filing of <finding>...: hold or batch when it
# is so and each finding is P2 or P3 (one that names no level is P1), else nothing: a filing with a P0 or P1 finding, or
# a rule not read, files as queue does. followups() holds such follow-ups, or puts their findings on the self-heals list (P2BATCH) for a harm batch card (lib/healsharmbatch.sh).
p2rule() { local r f; r=$(ctl 2>/dev/null | jq -r '.rules.p2followups // empty' 2>/dev/null) && [[ $r =~ ^(hold|batch)$ ]] || return 0
  for f; do [[ $f =~ \[P([0-3])\] ]] && [[ ${BASH_REMATCH[1]} == [23] ]] || return 0; done; echo "$r"; }
# Whether <finding> is marked [cleanup] (REVIEWT: its fix changes no behaviour), among the marks before its text. A
# finding followups() parks on the self-heals list in place of a follow-up (FULOW, P2BATCH, PIPEHEAL, PIPERES; FUCAP:
# healscap(), lib/heals.sh) is harm, or cleanup when it is a P2 or P3 marked so: a batch of cleanup findings alone then
# has no type label and keeps its Cleanup: line (healsbatch(), lib/heals.sh). Bug: each was harm, so such a batch was
# built as a bug and blocked for having no failing test. Its jq form is cleanfinding (lib/healsharmbatch.sh).
cleanmark() { grep -qiE '^(\[[^]]*\][[:space:]]*)*\[cleanup\]' <<<"$1"; } # <finding>
# Whether <finding> is only about a landed commit's message or trailers: its claim (before `Proof:`, which may cite code)
# names a trailer or the commit message, and no word of it a file (a "/", ":<line>", ".<ext>") but <card>.trailers. No
# card can change a commit on main, so followups() and capheals() (lib/fufile.sh) file no card for it and log it on the
# filed line (commitonly). Bug (#2749): such a follow-up always blocked, also one whose proof cited code. A claim that
# names any other file is filed as before: one about the engine's trailer code is a bug to fix. The leading `<file>:<line>` every finding has (REVIEWT) is left out only when the rest names a landed commit by its id (7 to 40 hex digits): with none, it counts as a file the claim names, so one about the commit message code is filed.
commitonly() { # <finding>; bug: no finding in the review's form was commitonly
  local w c=${1%%Proof:*} rx='^((\[[^]]*\][[:space:]]*)*)[^[:space:]]+:[0-9]+([-–][0-9]+)?:?[[:space:]]+'; [[ ! $c =~ $rx ]] || ! grep -qE '(^|[^[:alnum:]])[0-9a-f]{7,40}([^[:alnum:]]|$)' <<<"${c#"${BASH_REMATCH[0]}"}" || c=${BASH_REMATCH[1]}${c#"${BASH_REMATCH[0]}"}; grep -qiE 'trailer|commit message' <<<"$c" || return 1
  w=$(tr -s "[:space:]()<>,;\"'\`" '\n' <<<"$c" | grep -vE '\.trailers(:[0-9]+)?[.:]?$'); ! grep -qE '/|:[0-9]|[A-Za-z0-9_-]\.[A-Za-z]' <<<"$w"
}
# <review file>: tofile()'s findings, one a line, but each commitonly() one, which goes to <worktree>.commitonly for the
# filed line (landfile(), lib/cardland.sh). Fails when that file cannot be written, so followups() fails and none is lost.
commitout() {
  local f; rm -f "${1%.review}.commitonly"
  while IFS= read -r f; do if commitonly "$f"; then printf '%s\n' "$f" >> "${1%.review}.commitonly" || return 1; else printf '%s\n' "$f"; fi; done < <(tofile "$1")
}
rlpick() {
  [ -n "${rlfind:-}" ] && [[ $1 == "$rlfind"* ]] || return 0
  if [ "$(jq --arg f "$1" "$HELDIN"'. as $l | $f | heldin($l)' <<<"$2" 2>/dev/null)" = false ]; then echo rl; else echo hold; fi
}
# cardkind() (lib/cardlanes.sh) of <issue json>, its body read as the one fence reader keeps it (unfenced(),
# lib/issueform.sh). A line the reader refuses (`line <n>: ...`: an HTML comment or block, a fence in a quote) is
# read as an empty line and the body read again, so the rest of the body keeps its fences: a refused line only ever
# shows more text, which at worst reads a release fix (a held follow-up, the safe side). Read by followups() for its
# release fix card. Bug: a `Release fix:` line in a fenced example of an ordinary issue, also one with an HTML comment
# the reader refuses, made its findings on a pipeline file held follow-ups.
unfencedkind() { # <issue json>
  local b r n i=0 max; b=$(jq -r '.body // "" | strings' <<<"$1") || return 1
  max=$(wc -l <<<"$b")
  while :; do
    if r=$(unfenced 0 "" "$b"); then break; elif [ $? != 2 ]; then return 1; fi
    n=${r#line }; n=${n%%:*}
    [[ $n =~ ^[1-9][0-9]*$ ]] && [ $((i += 1)) -le "$max" ] || { echo "the fence reader's refusal names no line: $r" >&2; return 1; }
    b=$(awk -v n="$n" 'NR == n { $0 = "" } 1' <<<"$b") || return 1
  done
  jq -r --arg fu "${FOLLOWUP:-}" --arg b "$r" "$CARDKIND"'.body = $b | cardkind($fu)' <<<"$1"
}
# The parent's name in the label "Review follow-up of <parent>" of a follow-up card with no GitHub issue, for card
# <card> whose issue (else the issue its card follows up, tcparent()) is <n>: #<n>, else the card's branch, else the
# card id. followups() and healsharmone() (lib/healsharmagain.sh: a finding at the follow-up depth cap) use it.
revparent() { # <card> <n>
  local pn=''; [[ $2 =~ ^[1-9][0-9]*$ ]] && pn="#$2" || pn=$(stdb ask card "$1" 2>/dev/null | jq -rn 'first(inputs | objects | select(.step == "picked") | .branch | strings) // empty' 2>/dev/null); printf '%s\n' "${pn:-$1}"
}
# The label of a review follow-up card with no GitHub issue, of the parent named <parent> (revparent()). fufile()
# (lib/fufile.sh) and healsharmone() (lib/healsharmagain.sh) file with it; partwait.sh, snapshot.sh and turns.sh read its prefix.
revlabel() { # <parent>
  printf 'Review follow-up of %s\n' "$1"
}
followups() { # <card> <issue json> <review file>
  local f mark where n pn p2 nums=() cids=() more=() found=() pipe cost own='' free rsv rl rel held='' res pm g masked depth kind area fa nocard='' fc=${3%.review}.fucards
  local why ofc=${3%.review}.outfiled cof=${3%.review}.commitonly ek pk healed=0 lw from lv k kept=() go=() tcrel=() fg=() ff=() ft=() fz=() fl=() fb=() fw=() fr=() fm=() fx=(); local -A gi=(); [ -z "${rlfind:-}" ] || heldlist held || held='' # what waits for the owner, read for the finding of a retry by review-land (rl, below); none read holds it
  depth=$(fudepth "$2") && [[ $depth =~ ^[0-9]+$ ]] || depth=$MAX_DEPTH # one that cannot be read counts as the cap
  packget pipelineFiles pipe || { echo "cannot read the pack's pipeline files"; return 1; }
  pm=$(privmode)
  ! standingon review-followup || { packget auto.reserved res || { echo "cannot read the pack's auto.reserved"; return 1; }; own=1; }
  area=$(jq -r --arg p "$AREA" '.labels | map(.name | select(startswith($p))) | .[0] // empty' <<<"$2") || { echo "cannot read the parent issue's labels"; return 1; }
  # A release fix card (cardkind() "release", lib/cardlanes.sh: a `Release fix: <version>` line in its body) keeps its findings on a pipeline file as held follow-ups, not on the self-heals list (PIPEHEAL, below).
  rel=$(unfencedkind "$2") || { echo "cannot read the parent issue's kind"; return 1; }
  n=$(jq -r .number <<<"$2") && from=$(fromtext "$n") && mapfile -t more < <(jq -r '.milestone.title // empty | "--milestone", .' <<<"$2") || { echo "cannot read the parent issue's milestone"; return 1; } # its area label is each follow-up's fa (filearea(), below); from names the parent's author (fromtext(), lib/paths.sh)
  # Issue 0's parent is the issue its card follows up, if any (--only takes its follow-ups). pn names it in a follow-up card: #<issue>, else the branch,
  # else the card id (bug: "Review follow-up of #"); a follow-up issue keeps "Follow-up to #<n>" (#0 with no parent), the only form jq/upnext.jq and snapshot.sh read.
  [ "$n" != 0 ] || n=$(tcparent "$1"); pn=$(revparent "$1" "$n")
  rm -f "${3%.review}.fulow"; f=$(commitout "$3") || { echo "a finding about the landed commit's message could not be written to $cof"; return 1; }; mapfile -t found < <(printf '%s' "$f")
  rm -f "$fc" "$ofc"; [ "$(ctl 2>/dev/null | jq -r '.rules.followupissues' 2>/dev/null)" != false ] || nocard=1; [ -n "$nocard" ] || pn="#$n"
  # A finding of the last review the judge sorted as a kind kept off the belt goes to its list (healsadd()), not to a
  # follow-up: the card's own issue, its area, its heal (last: read collapses an empty tab field) and the card that lands it. At the
  # last review it no longer blocks the card, whatever its level (afterreview(), lib/card.sh). One that cannot be written there fails the filing, so it is not lost.
  while IFS=$'\t' read -r ek why f heal; do
    healsadd "$1" "$(jq -r .number <<<"$2")" "$area" "$why" "$f" review "$ek" "$heal" >/dev/null \
      || { echo "a $ek finding could not be written to its list (finding: ${f:0:200})"; return 1; }
    healed=$((healed + 1))
  done < <(leftovers "$3" | jq -rR --slurpfile e <(jq -c --argjson k "$LISTKINDS" 'select(.effect | IN($k[]))' "${3%.review}.effects" 2>/dev/null) \
    '. as $f | first($e[] | select(.finding == $f)) | [.effect, .reason, .finding, (.heal | strings // "")] | map(gsub("[[:space:]]+"; " ")) | join("\t")')
  [ ${#found[@]} != 0 ] || { [ "$healed" = 0 ] && [ ! -s "$cof" ] || { echo '[]'; return 0; }; nofiling "$3"; return 1; }
  p2=$(p2rule "${found[@]}")
  for f in "${found[@]}"; do
    mark=''; [[ $f =~ \[P([0-3])\] ]] && mark=${BASH_REMATCH[1]}; cost=$(onpipeline "$f" <<<"$pipe") || { unfile "$n" "$3" "${nums[@]}"; echo "cannot tell whether a finding names a pipeline file (finding: ${f:0:200})"; return 1; }
    if [ "$depth" -ge "$MAX_DEPTH" ]; then # at the cap (an unread depth counts as it), as capheals() files it (healscap()): a P0 or P1 its own card, which unfile() withdraws (fc), a P2 or P3 on the self-heals list (FUCAP)
      lw=$(healscap "$1" "$(jq -r .number <<<"$2")" "$area" "$f"); k=$?; [ -z "$lw" ] || printf '%s\t%s\n' "$lw" "$f" >> "$fc"
      [ "$k" != 0 ] || { printf '%s\n' "$f" >> "${3%.review}.fulow"; continue; }; unfile "$n" "$3" "${nums[@]}"; echo "a finding at the follow-up depth cap could not be written to $SELFHEALS, or filed as its own card (finding: ${f:0:200})"; return 1
    fi
    pk=harm; [[ $mark != [23] ]] || ! cleanmark "$f" || pk=cleanup; lw=''; [ "$depth" = 0 ] || [[ $mark != [23] ]] || [ -n "$cost" ] || lw=$FULOW; [ -z "$lw" ] || { healsadd "$1" "$(jq -r .number <<<"$2")" "$area" "$lw" "$f" review "$pk" >/dev/null && printf '%s\n' "$f" >> "${3%.review}.fulow" && continue; unfile "$n" "$3" "${nums[@]}"; echo "a finding of a follow-up could not be written to $SELFHEALS (finding: ${f:0:200})"; return 1; } # below the cap, at depth 1 or more, a P2 or P3 goes on the self-heals list (FULOW), unless it names a pipeline file: that one goes there with PIPEHEAL (below)
    # A finding that holds a word or phrase of auto.reserved (in any case, as auto decide reads it) is never let
    # through: it waits for the owner. Bug: a follow-up on the card's own file about security went unheld.
    free='' rsv=''; if [ -n "$cost" ] && [ -n "$own" ]; then
      if [ "$(jq --arg f "$f" "$HELDIN"'. as $l | $f | heldin($l)' <<<"$res" 2>/dev/null)" = false ]; then free=$(ownonly "$f" "${3%.review}"); else rsv=1; fi
    fi
    rl=$(rlpick "$f" "$held") # the finding of a retry by review-land: it keeps its own path, released or held
    # A finding on a pipeline file that nothing lets through goes on the self-heals list as a real bug (effect harm, or cleanup for a [cleanup] P2 or P3: pk; bug: it was harm, so its batch was a bug with no Cleanup: line),
    # with PIPEHEAL as its reason (PIPERES when a word of auto.reserved stopped it), and files no card: the owner sorts and
    # batches it there. One not written fails the filing, so it is not lost. Bug (#2542): each was a held card in Needs you.
    # A release fix card's finding keeps its held follow-up (rel, above).
    if [ -n "$cost" ] && [ -z "$free" ] && [ -z "$rl" ] && [ "$rel" != release ]; then
      lw=$PIPEHEAL; [ -z "$rsv" ] || lw=$PIPERES
      healsadd "$1" "$(jq -r .number <<<"$2")" "$area" "$lw" "$f" review "$pk" >/dev/null && printf '%s\n' "$f" >> "${3%.review}.fulow" && continue
      unfile "$n" "$3" "${nums[@]}"; echo "a finding on a pipeline file could not be written to $SELFHEALS (finding: ${f:0:200})"; return 1
    fi
    # p2followups batch (p2rule()): one to be filed unheld, not rl's, goes on the self-heals list. One not written fails the filing.
    if [ "$p2" = batch ] && [ -z "$rl" ] && { [ -z "$cost" ] || [ -n "$free" ]; }; then
      healsadd "$1" "$(jq -r .number <<<"$2")" "$area" "$P2BATCH" "$f" review "$pk" >/dev/null && printf '%s\n' "$f" >> "${3%.review}.fulow" && continue
      unfile "$n" "$3" "${nums[@]}"; echo "a finding of a review with no P0 or P1 finding could not be written to $SELFHEALS (finding: ${f:0:200})"; return 1
    fi
    [ "$rl" != hold ] || free=''; [ "$rl" = rl ] || rl=''
    # The finding's level, P0 to P3 (P1 when it names none), is the pack's priority at that place, or its last one.
    # A P3 finding in a pack of fewer than four priorities gets none of them: the engine reads an issue with none as P3
    # (LEVEL), and the pack's last one would file it at a higher level. Bug: P3 follow-ups were filed as P2.
    # In a public repository (privmode()), the issue's text holds the finding with each word the privacy check flags
    # masked (privmask(), lib/issues.sh), and says so: gh_write would post none of it. Bug: a finding that quoted a
    # home path could not be filed, so its card was blocked.
    g=$f masked=''; fa=$(filearea "$area" "$f") || fa=$area # its parent's area label, else that of the file it names (lib/areas.sh)
    if [ "$pm" = public ]; then
      g=$(privmask "$f") || { unfile "$n" "$3" "${nums[@]}"; echo "follow-up not filed: the privacy check could not be made (finding: ${f:0:200})"; return 1; }
      ghnamed masked "$f"; [ "$g" = "$masked" ] && masked='' \
        || masked=$'\n\nConveyor masked the parts of the finding that the privacy check flags.'
    fi
    where=$(grep -oE '[^[:space:]]+:[0-9]+' <<<"$g" | head -n 1)
    lv=${mark:-1} # P1 when it names none; its card's level label is that of its group's highest (fufile())
    cost=${cost:+$'\nCost to every card: not assessed'}
    # A finding the reviewer marks [cleanup] (REVIEWT: its fix changes no behaviour, as a comment, dead code or a
    # redundant check) needs no type label: a card of such findings alone has none, so it skips the bug-card check
    # (card.sh): no test can fail on main for them. Its body says so (Cleanup:), and its review judges that the change
    # keeps behaviour. A finding with no such mark is a bug: its card has the type label (fufile()). Bug: such a follow-up was built as a bug and blocked for having no failing test.
    kind=$TYPE; [ "$pk" != cleanup ] || kind=''
    # An outside finding (<worktree>.outside) that the review does not hold as a finding: the judge's reason is its why.
    why=''; leftovers "$3" | grep -Fxq -- "$f" || why=$(jq -r --arg f "$f" 'select(.finding == $f) | .reason' "${3%.review}.outside" 2>/dev/null | head -n 1)
    # Its kind (judged(): the last ruling kept in <worktree>.effects or .outside) and the judge's reason; with none, harm.
    ek=$({ cat "${3%.review}.effects" "${3%.review}.outside" 2>/dev/null || :; } | jq -rn --arg f "$f" \
      '[inputs | objects | select(.finding == $f and (.effect | type) == "string")] | first // empty | "\(.effect): \(.reason)"' 2>/dev/null) || ek=''
    [ -n "$ek" ] || ek='harm (the judge gave it no kind, so it is filed as harm)'
    [ -z "$why" ] || [ "$pm" != public ] || why=$(privmask "$why") \
      || { unfile "$n" "$3" "${nums[@]}"; echo "follow-up not filed: the privacy check could not be made (finding: ${f:0:200})"; return 1; }
    [ "$pm" != public ] || ek=$(privmask "$ek") \
      || { unfile "$n" "$3" "${nums[@]}"; echo "follow-up not filed: the privacy check could not be made (finding: ${f:0:200})"; return 1; }
    # Its group (fufile() files one card for each, of FUMAX findings at most): held for the owner (the finding of a retry
    # by review-land on a pipeline file that rlpick() holds, a release fix card's on a pipeline file, or each but rl's under p2followups hold, with no standing yes), released (rl), or plain. Its block of the card's ## Findings section, with the judge's why.
    k=plain; [ -z "$cost" ] || [ -n "$free" ] || k=held; [ "$p2" != hold ] || [ -n "$rl" ] || { k=held free=''; }; [ -z "$rl" ] || k=rl
    fg+=("$k") ff+=("$f") ft+=("$g") fz+=("$fa") fl+=("$lv") fb+=("$kind") fw+=("$why") fr+=("$free") fm+=("$masked")
    fx+=("Finding: $g
Where: ${where:-the finding names no file:line}
Kind: $ek$cost${why:+$'\n'"Why: the judge of that card's review found it real, but not caused by that card's change: $why"}")
  done
  for g in "${!ff[@]}"; do [ -n "${gi[${fg[g]}]+x}" ] || go+=("${fg[g]}"); gi[${fg[g]}]+="$g "; done # the groups, in the order of their first finding
  for g in "${go[@]}"; do
    read -ra kept <<<"${gi[$g]}"
    for ((k = 0; k < ${#kept[@]}; k += FUMAX)); do fufile "$1" "$2" "$3" "$g" "$from" "${kept[@]:k:FUMAX}" || return 1; done
  done; furelease "$3" "${tcrel[@]}" || return 1
  fulist "${#nums[@]}" "${nums[@]}" "${cids[@]}"
}

# A finding whose Proof says it was seen in real logs or records (jq test(), case aside): harm whatever its judge
# says (HARMRULE, lib/review.sh).
# shellcheck disable=SC2034 # read by judged() (lib/review.sh) and healsjudge() (lib/heals.sh)
SEENRX='proof:.*\b(seen|observed)\b[^.]*\b(logs?|records?)\b'
# The judge's kinds that keep a finding off the belt (HARMRULE, lib/review.sh), as a JSON list: self-heals, cleanup and
# already guarded go to the self-heals list, docs drift to the docs list (healsfile()). Any other kind, or none, is harm.
LISTKINDS='["self-heals", "cleanup", "already guarded", "docs drift"]'
healsfile() { if [ "$1" = 'docs drift' ]; then printf '%s\n' "$DOCSDRIFT"; else printf '%s\n' "$SELFHEALS"; fi; } # <kind>: its list
healways() { jq -ce '[.properties.decisions.items.anyOf[].properties.heal.enum // empty | .[]] | unique | select(length > 0)' "$CODE/schema/judge.schema.json" 2>/dev/null; } # the ways of healing the judge may name for a self-heals finding (its heal), as a JSON list: heal's enum in schema/judge.schema.json; fails when it cannot be read
. "$HERE/lib/guardat.sh" || exit 1
# A finding sorted as self-heals, cleanup or already guarded goes to the self-heals list (SELFHEALS, lib/paths.sh), and
# one sorted as docs drift to the docs list (DOCSDRIFT), in place of a follow-up or a fix round, once: its id names the
# card and the finding (h for the self-heals list, d for the docs list), and the same one written again adds no line:
# an entry no batch card holds yet takes its kind and reason (a later ruling, as cleanup then already guarded, stands),
# and one a batch card holds stays as it is. On the self-heals list the same finding of a later card is that entry too,
# and one found again after it expired takes its line back from HEALSDROPPED; either way the entry is seen now, and
# the id printed is the entry's own. The finding and the reason are each one line; effect is its kind (self-heals when not given), or harm
# for a finding parked on the self-heals list by FUCAP, FULOW, P2BATCH, PIPEHEAL or PIPERES (capheals(), followups()), cleanup
# for a P2 or P3 of one of these marked [cleanup] (cleanmark()). Prints the
# entry's id. Its area is that of the file the finding names, else <area> (areapick(), lib/areas.sh). <heal> (healways()) is kept as heal on an entry of effect self-heals only:
# one not of healways(), or with another effect, is dropped and the entry written without it. A sighting with a kind sets the heal it gives, or takes it off, on an entry no batch card holds (HEALSSAME again).
# Callers: judged() (lib/review.sh, from: review, by healsput()), followups() (a finding left at a first card's last review) and healssort() (lib/heals.sh, from: sort).
healsadd() { # <card> <issue> <area | ""> <why> <finding> <review | sort> [<kind> [<heal>]]
  local l id e=${7:-self-heals} h=${8:-} f
  [[ $# -le 8 && $2 =~ ^[0-9]+$ && $1 == *[![:space:]]* && $4 == *[![:space:]]* && $5 == *[![:space:]]* && $6 =~ ^(review|sort)$ ]] \
    && jq -e --arg e "$e" 'index($e) != null or $e == "harm"' <<<"$LISTKINDS" >/dev/null || return 2
  [ -z "$h" ] || { [ "$e" = self-heals ] && healways | jq -e --arg h "$h" 'index($h) != null' >/dev/null; } || h=''; f=$(healsfile "$e")
  l=$(jq -cn --arg c "$1" --argjson n "$2" --arg a "$(areapick "$5" "$3")" --arg why "$4" --arg f "$5" --arg from "$6" --arg repo "$REPO" --arg e "$e" --arg h "$h" \
    "$HEALSONE"'
    {card: $c, issue: $n, repo: $repo, area: (if $a == "" then null else $a end), finding: ($f | one), why: ($why | one), effect: $e, from: $from} + (if $h == "" then {} else {heal: $h} end)') \
    && id=$([ "$f" = "$DOCSDRIFT" ] && echo d || echo h)$(jq -j '.card, "\n", .finding' <<<"$l" | git hash-object --stdin | cut -c1-12) && [ ${#id} = 13 ] || return 1
  ( flock 9 || exit 1
    t=$(clock) || exit 1
    rid=$(healsagain "$f" "$id" "$l" "$t" 1); case $? in
      0) ;;
      3) rid=$id; jq -c --arg id "$id" --arg t "$t" '{id: $id, time: $t} + .' <<<"$l" >> "$f" || exit 1 ;;
      *) exit 1 ;;
    esac
    printf '%s\n' "$rid" ) 9>>"$f.lock" || return 1
}
. "$HERE/lib/healslist.sh" || exit 1 # how a sighting finds its entry (HEALSSAME, healsagain(), healsseen()); after HEALSONE, which it reads as it is sourced
# The ids the batch card <card> of <issue> may be known by on the self-heals list (batched: its issue number, or for a
# card with no GitHub issue its Tests page id, healsbatch(), lib/heals.sh), as a JSON list. <card> may be empty. It reads TACARDS' file (lib/testaction.sh) by STATE: not every caller loads that.
healsids() { # <card> <issue>
  local tc=''
  [ -z "$1" ] || tc=$(jq -r --arg c "$1" 'first(.cards[]? | select(.card == $c or .id == $c or ((.was // []) | index($c)))) | .id // empty' "${STATE%/*}/testactions/cards.json" 2>/dev/null) || tc=''
  jq -cn --arg c "$1" --arg tc "$tc" --argjson n "$2" '[(if $n != 0 then $n else empty end), ($c, $tc | select(. != ""))]'
}
# The entries of the self-heals list and the docs list that the batch card or docs sweep card <card> of <issue> holds
# (healsids()), given back to their list: shut() calls it when it closes that card before it lands, so the next card
# of their area holds them. Each keeps the cards it was given back by (freed), which healstake() reads, and on the
# self-heals list counts its days to expire (healsexpire(), lib/heals.sh) from now (seen). Fails when a list cannot be written.
healsfree() { # <card> <issue>
  local ids f
  for f in "$SELFHEALS" "$DOCSDRIFT"; do
    grep -qF '"batched":' "$f" 2>/dev/null || continue
    ids=$(healsids "$1" "$2") || return 1
    ( flock 9 || exit 1
      t=''; [ "$f" != "$SELFHEALS" ] || t=$(clock) || exit 1
      jq -c --argjson ids "$ids" --arg t "$t" 'if type == "object" and .batched != null and (.batched | IN($ids[])) then .freed = ((.freed // []) + [.batched] | unique) | del(.batched) | if $t == "" then . else .seen = $t end else . end' \
        "$f" > "$f.new" && mv -f "$f.new" "$f" || { rm -f "$f.new"; exit 1; } ) 9>>"$f.lock" || return 1
  done
}
# `retry` of a batch card or docs sweep card that shut() gave its entries back for (healsfree()): the card builds its
# scope again, so it holds those entries again (batched). When another card holds one of them now, the retry is
# refused (exit 3, nothing changed): both cards would fix the same findings. A card holds the entries of one list
# only. An entry of the self-heals list that expired (healsexpire(), lib/heals.sh) since the card gave it back comes back from
# HEALSDROPPED first, so the card holds it and no review lists it again for a second batch card; its dropped mark becomes its
# expired one, but a move up to harm there stays, and the dropped mark waits in keptdrop (healskeep, lib/healslist.sh). retry() calls it before it gives the card back. Fails when a list cannot be read or written.
healstake() { # <card> <issue>
  local ids f d
  for f in "$SELFHEALS" "$DOCSDRIFT"; do
    d=$HEALSDROPPED; [ "$f" = "$SELFHEALS" ] || d=/dev/null
    grep -qF '"freed":' "$f" "$d" 2>/dev/null || continue
    ids=$(healsids "$1" "$2") || return 1
    ( flock 9 || exit 1
      other=$(jq -rs --argjson ids "$ids" '[.[] | objects | select(any(.freed[]?; IN($ids[])) and .batched != null and (.batched | IN($ids[]) | not)) | .batched | tostring] | unique | join(", ")' "$f") || exit 1
      [ -z "$other" ] || { echo "conveyor: the findings of this card are held by the batch card $other now; nothing changed" >&2; exit 3; }
      if grep -qF '"freed":' "$d" 2>/dev/null; then
        jq -c --argjson ids "$ids" "$HEALSBACK"'select(type == "object" and any(.freed[]?; IN($ids[]))) | healskeep({})' "$d" >> "$f" \
          && jq -c --argjson ids "$ids" 'select(type != "object" or (any(.freed[]?; IN($ids[])) | not))' "$d" > "$d.new" && mv -f "$d.new" "$d" || { rm -f "$d.new"; exit 1; }
      fi
      jq -c --argjson ids "$ids" 'if type == "object" and .batched == null and any(.freed[]?; IN($ids[])) then .batched = first(.freed[] | select(IN($ids[]))) else . end' \
        "$f" > "$f.new" && mv -f "$f.new" "$f" || { rm -f "$f.new"; exit 1; } ) 9>>"$f.lock" || return
  done
}
. "$HERE/lib/declinedadd.sh" || exit 1 # declined(): a finding that is not built, or a review's list of them, goes to the declined list
# "File as issue" on the Board's Declined panel: the owner wants a declined finding built after all. It is filed as an
# ordinary issue that names the finding (no follow-up label: it is picked as any new issue is), and its line keeps the
# issue's number (built), so a second ask files nothing and the reviewer is no longer told not to raise it
# (donotraise()). The list's lock is held from the reading of the line to its mark: two asks at once file one issue.
# While the finding's source issue is open (its card has not landed, so the code the finding is about is only in that
# card's change), the body ends with `Depends on: #<source>` (DEPS, prompts.sh): the new issue waits until the source
# lands. Bug: built on main at once, its card found nothing to change and was blocked. A source whose state cannot be
# read is waited on too (waiting on a closed issue costs nothing; building too early costs a blocked card); only a
# closed one gets no such line.
declinedbuild() { # <id>
  ( flock 9 || exit 1
    l=$(stdb ask lines declined 2>/dev/null | jq -c --arg id "$1" 'objects | select(.id == $id)' 2>/dev/null) \
      || { echo "conveyor: the declined list could not be read; nothing filed" >&2; exit 1; }
    l=$(head -n 1 <<<"$l")
    [ -n "$l" ] || { echo "conveyor: the declined list has no line $1; nothing filed" >&2; exit 2; }
    num=$(jq -r '.built // empty' <<<"$l"); [ -z "$num" ] || { echo "conveyor: this finding is already filed as #$num; nothing filed"; exit 0; }
    src=$(jq -r '.issue' <<<"$l")
    state=$(timeout 20 gh issue view "$src" --json state 2>/dev/null | jq -r '.state // ""' 2>/dev/null) || state=''; a=$(filearea "" "$(jq -r .finding <<<"$l")") || a=''
    # Its Done-when item (gh_write files no issue without one): a [cleanup] finding, as followups() reads the mark, has no fault to test.
    dw="The finding's proof input no longer shows the problem, and a test runs that input."
    ! cleanmark "$(jq -r .finding <<<"$l")" || dw='The finding no longer holds, and the code does what it did before.'
    out=$(gh_write issue create --title "$(jq -r '.finding[0:200]' <<<"$l")" ${a:+--label "$a"} --body "$(jq -r --arg dep "$([ "$state" = CLOSED ] || echo "Depends on: #$src")" --arg dw "$dw" \
      '"Conveyor declined this review finding. Then the owner asked on the Board to build it.\n\nFinding: \(.finding)\nFrom: Conveyor card \(.card), issue #\(.issue)\nWho declined it: \(.by)\nThe reason to decline it: \(.why)\n\n## Done when\n- \($dw)" + if $dep == "" then "" else "\n\n" + $dep end' <<<"$l")" 2>&1) \
      && num=$(grep -oE '/issues/[0-9]+' <<<"$out" | tail -n 1) && num=${num##*/} && [ -n "$num" ] || { echo "conveyor: the issue was not filed: ${out:0:400}" >&2; exit 1; }
    stdb ask lines declined | jq -c --arg id "$1" --argjson n "$num" 'if .id == $id then .built = $n else . end' > "$DECLINED.new" \
      && stdb rewrite declined < "$DECLINED.new" && rm -f "$DECLINED.new" \
      || { rm -f "$DECLINED.new"; echo "conveyor: the finding is filed as #$num, but its line in the declined list could not be marked" >&2; exit 1; }
    echo "conveyor: the finding is filed as #$num" ) 9>>"$DECLINED.lock"
}
# "Dismiss" and "Dismiss all shown" on the Board's Declined panel: each line named is marked dismissed, {time, by: who
# dismissed it, "the host" unless --by names them}, and leaves the panel (snapshot: declined). It stays in the list:
# the reviewer is still told not to raise it when its kind and scope match donotraise(), and the panel's "Show every
# line" shows it. A line dismissed
# already keeps its first dismissal. An id the list does not have changes nothing (exit 2).
declineddismiss() { # [--by <who>] <id>...
  local by="the host"
  [ "${1:-}" != --by ] || { by=${2:-}; shift 2 || set --; }
  [ $# -ge 1 ] && [[ $by == *[![:space:]]* && $by != *$'\n'* ]] \
    || { echo "usage: conveyor.sh declined dismiss [--by <who>] <id>..." >&2; return 2; }
  ( flock 9 || exit 1
    miss=$(stdb ask lines declined 2>/dev/null | jq -rn '[inputs | objects | .id] as $have | $ARGS.positional - $have | join(" ")' --args "$@" 2>/dev/null) \
      || { echo "conveyor: the declined list could not be read; nothing dismissed" >&2; exit 1; }
    [ -z "$miss" ] || { echo "conveyor: the declined list has no line $miss; nothing dismissed" >&2; exit 2; }
    stdb ask lines declined | jq -c --arg t "$(clock)" --arg by "$by" 'if type == "object" and (.id | IN($ARGS.positional[])) and .dismissed == null then .dismissed = {time: $t, by: $by} else . end' \
      --args "$@" > "$DECLINED.new" && stdb rewrite declined < "$DECLINED.new" && rm -f "$DECLINED.new" \
      || { rm -f "$DECLINED.new"; echo "conveyor: the declined list could not be written; nothing dismissed" >&2; exit 1; }
    echo "conveyor: dismissed $# line(s) of the declined list" ) 9>>"$DECLINED.lock"
}
# What a review of a change is told not to raise, after its instructions: the project's stated limits (the section of
# the checkout's README.md headed `## Accepted limits`, to the next heading of level one or two; its first 4000
# characters) and the last 20 declines in the card area or staged paths still unbuilt, each with its reason. Only a line
# whose kind (declined(), the kind the judge wrote, JUDGE in review.sh) is `claim wrong`, `cannot happen` or `fixed` is
# listed: a line of another kind or with no kind (every decline from before kinds were kept, and one by the code or
# the owner) is not, so a finding raised again is judged again. A concrete wrong output of the change that one of these
# lines would hide is still written, as a finding `[P<n>] LIMIT CONFLICT: <line> | <input> -> <output>` the judge rules
# on (judged(), review.sh), keyed on its own input and output, not the listed line (findings(), donewhen.sh).
# Nothing when the project has neither.
donotraise() { # <worktree> <card issue json>
  local lim dec
  lim=$(awk '/^##? / { on = ($0 ~ /^## +Accepted limits[[:space:]]*$/); next } on' "$MAIN/README.md" 2>/dev/null | sed '/[^[:space:]]/,$!d' | head -c 4000)
  dec=$(stdb ask lines declined 2>/dev/null | jq -rn --argjson m "$(areamap)" --arg c "${CARDS:-}" --arg p "$AREA" --argjson issue "$2" \
    --rawfile paths <(git -C "$1" diff --cached --no-renames --name-only -z) "$AREAJQ"'
    ($paths | split("\u0000")) as $files
    | [$issue.labels[]?.name | strings | select(startswith($p))] as $areas
    | inputs | objects | select(.built == null and (.kind | IN("claim wrong", "cannot happen", "fixed")))
    | (.finding | strings | fileof($m; $c)) as $file
    | select(($file | IN($files[])) or ((.area // ($file | areaof($m))) | IN($areas[])))
    | "- \(.why) (the finding: \(.finding[0:300]))"' 2>/dev/null | tail -n 20)
  [ -n "$lim$dec" ] || return 0
  printf '\n\n# Do not raise these\nA problem named here is no finding and is not written on any line of the review, except as the next sentence says.'
  printf '\nA problem named here is still reported when this change gives a concrete wrong output because of it, as a finding of its level written `[P0|P1|P2|P3] LIMIT CONFLICT: <the listed line> | <the input> -> <the wrong output>`.'
  [ -z "$lim" ] || printf "\nThe project's stated limits (its README's accepted limits):\n%s" "$lim"
  [ -z "$dec" ] || printf '\nFindings of earlier reviews that were declined, each as its reason, then the finding. Raise no finding one of these reasons declines, other than a `LIMIT CONFLICT:` finding:\n%s' "$dec"
}

# No follow-up issue (the pack's labels.followup) marked with one of its first two priorities is waiting: exit 0.
# Otherwise exit 1 and list them. Waiting is open on
# GitHub with no landed line here: a landed follow-up stays open on GitHub until its commit is pushed. An answer
# that cannot be had (gh, or a record that does not check) is exit 1 too.
pushable() {
  local issues waiting
  check && issues=$(openissues number,title,labels --label "$FOLLOWUP") || return 1
  waiting=$(jq -r --slurpfile cards <(recs) --arg fu "$FOLLOWUP" --argjson prio "$PRIOS" '($cards | map(select(.step == "landed") | .issue)) as $landed
    | sort_by(.number)[] | (.labels | map(.name)) as $l | ([$prio[:2][] | select(IN($l[]))] | first) as $p
    | select(($l | index($fu)) and $p and (.number | IN($landed[]) | not)) | "#\(.number) \($p) \(.title)"' <<<"$issues") || return 1
  [ -z "$waiting" ] || { echo "conveyor: not pushable; these follow-ups are waiting to be built:"; echo "$waiting"; return 1; }
}

# One clear answer or none: every verdict line says the same (a review may repeat its verdict), and the last line is
# that verdict; a GO beside an open finding is a NO-GO. Spaces and tabs at a verdict line's end are left out (a
# Markdown line break): those two alone, as [[:blank:]] takes in other blanks too in a UTF-8 locale (an em space).
# Prints "GO", "NO-GO" or "none".
verdict() { # <review file>
  [ "$(grep '^VERDICT:' "$1" | sed $'s/[ \t]*$//' | sort -u | wc -l)" -eq 1 ] || { echo none; return; }
  case $(tail -n 1 "$1" | sed $'s/[ \t]*$//') in
    'VERDICT: GO')
      if grep -Ev "$NOTFINDING" "$1" | grep -E '\[P[0-3]\]|^LIMIT CONFLICT:' >/dev/null; then echo NO-GO; else echo GO; fi ;;
    'VERDICT: NO-GO') echo NO-GO ;;
    *) echo none ;;
  esac
}

# The review's answer to "would a customer or staff member see or do anything differently": prints "no" or
# "yes: <the reviewer's sentence>", or nothing when the review does not hold exactly one such line, written as asked.
# Spaces and tabs at the line's end are left out (a Markdown line break); any other added text is not an answer.
# A review held to a section approved before the build answers "matches" or "differs: <how>" instead: with
# held, only those two are an answer; with any, all four are (a kept review, whichever it was).
visible() { # <review file> [held | any]
  local f='no|yes: .*[^[:space:]].*'
  [ "${2:-}" != held ] || f='matches|differs: .*[^[:space:]].*'
  [ "${2:-}" != any ] || f="$f|matches|differs: .*[^[:space:]].*"
  [ "$(grep -c '^USER-VISIBLE:' "$1")" = 1 ] || return 0
  grep -E "^USER-VISIBLE: ($f)[ "$'\t'"]*\$" "$1" | sed $'s/^USER-VISIBLE: //; s/[ \t]*$//'
}

# The last reply of a session's stream (a Claude result, a Codex agent_message, an agy result's response or the text an OpenCode step wrote: its
# text parts, in order, one a line, as OPENCODEANSWER joins them) that holds more than white space, on one line, cut
# to 1000 characters; nothing when it has none. With whole, the reply as it is.
lastreply() { # <session output> [whole]
  jq -Rrjn --arg w "${2:-}" 'reduce (inputs | fromjson? // empty | objects) as $e ({r: [], step: false};
      if $e.type == "step_start" then .step = false
      elif $e.type == "text" and ($e.part.text? | type) == "string" then (if .step then .r[-1] += "\n" + $e.part.text else .r += [$e.part.text] | .step = true end)
      elif $e.type == "result" then .r += [$e.result] | .step = false elif $e.event == "result" then .r += [$e.result.response?] | .step = false
      elif $e.type == "item.completed" and $e.item.type? == "agent_message" then .r += [$e.item.text] | .step = false else . end)
    | [.r[] | strings | select(test("\\S"))] | last // "" | if $w != "" then . else [splits("\\s+")] | map(select(. != "")) | join(" ") | .[0:1000] end' "$1" 2>/dev/null
}

# block(), with the given words added at the end of the reason's first line, before the output a reason may carry.
# The reason is posted on the issue whatever the review holds: it says where the session's logs are kept.
ncblock() { # <card> <issue> <worktree> <reason> <words>
  local l=${4%%$'\n'*}
  block "$1" "$2" "$3" "$l$5${4#"$l"}" post
}

# The session left no change. If its reply ends with an ALREADY-DONE line (its last line before a trailing `## Done
# when` section, as the rules place it) and the worktree is untouched, one review
# confirms that main already does what the issue asks, and on its GO the issue is closed with that line and the
# card's closing line is `closed`. A DONE-OUTSIDE line (the issue asks for no change to a tracked file, and the session
# did its work outside the repository: records in the state folder, issues filed) goes to one review the same way
# (OUTSIDE): it checks the issue's Done-when lines against the evidence the line names, and on its GO
# doneoutside() closes the issue with the session's report; a NO-GO's reason holds the reviewer's findings. A
# DONE-OUTSIDE line whose evidence the review cannot read (outsidebad(), lib/outsidehold.sh) blocks the card before any
# review.
# An answer to the card's decision (the owner's, auto decide's or a Foreman's) that ends the card with no change closes it, before any line is read (wontfix(), lib/decision.sh). Anything else blocks the card with the reason; there is no fix round, but the first NO-GO of an ALREADY-DONE line that has a finding sends the card back to its build once (alreadyfix(), lib/alreadyfix.sh); one with no finding blocks it.
# The untouched worktree is first moved to main as it stands, so the reviewer reads today's main, not the one the
# session started from; closed() then refuses a main that has moved on from the commit the reviewer read, unless
# every file the ALREADY-DONE line names is the same on the new main (issue 552: on a busy belt main moves during
# nearly every review, and a new review only meets the same move again).
# A main-red fix card that made no change goes to redfix.sh rednochange() first, its reviewed change kept being a rebuild's
# (<worktree>.patch: block() keeps it): it closes there, or is blocked saying why, whatever its reply says: only that
# run, not a review of an ALREADY-DONE line, shows main is no longer red. Every reason it blocks with names the card's kept folder, where block() moves the session's output and errors, so
# the owner finds why the session stopped (issue 495), and is posted on the issue. A review of an ALREADY-DONE line
# writes its own error output in place of the session's, and a reason after it says so.A reason of a main-red card, or of a card with no ALREADY-DONE
# line, also quotes the session's last reply (lastreply()); with none it says so (that the build ended so twice, when it was resumed once for it), and the end of the session's error
# output is the line's tail. A card reaches here only after its session ended well: session() fails on any other exit.
nochange() { # <card> <issue> <worktree> <brief>
  local c=$1 n=$2 wt=$3 said line t res err kept why r k ins claim ev='' who=${adfix:+$ADWHO} # ADWHO: alreadyfix.sh
  kept=$(nckept "$c"); why=$kept
  if r=$(lastreply "$wt.out") && [ -n "$r" ]; then why+="$NCREPLY$r"
  elif [ -e "$wt.out" ]; then
    # The card's last session line is a build resumed once after it ended with no reply and no change (resumedEmpty, session1(), lib/session.sh): <n> is its last try's turns.
    t=$(stdb ask card "$c" 2>/dev/null | jq -rn --arg c "$c" '[inputs | objects | select(.card == $c and (.step | IN("build", "fix", "rebase")))] | last // {} | select(.resumedEmpty == true) | (.stats.turns | numbers | tostring) // "an unknown number of"' 2>/dev/null)
    if [ -n "$t" ]; then why+=" The build session ended with exit 0 and no reply after $t turns, twice (resumed once)."; else why+=" The session ended well (exit 0) but left no reply."; fi
    why+=$'\n'"$(tail -n 20 "$wt.err" 2>/dev/null)"; fi
  ! rednochange "$c" "$n" "$wt" "$NOCHANGE" "$why" "$([ ! -e "$wt.patch" ] || echo keep)" || return 0
  ! wontfix "$c" "$n" "$wt" || return 0 # the answer to its decision chose to end the card with no change (lib/decision.sh): it closes, with no review
  r=$(lastreply "$wt.out" whole)
  said=$(endline "$r")
  case $said in "ALREADY-DONE: "*[![:space:]]*) k=fixed ;; "DONE-OUTSIDE: "*[![:space:]]*) k=outside ;; *) k='' ;; esac
  [ -n "$k" ] && [ -z "$(git -C "$wt" status --porcelain 2>&1)" ] || { ncblock "$c" "$n" "$wt" "$NOCHANGE" "$why"; return; }
  line=$said said=${said:0:1000} # outsidefacts() reads the whole line, as outsidebad() checks it (#3160: a cut line named fewer comments)
  if [ $k = fixed ]; then
    ins=$CONFIRM claim="said that main already fixes the issue"
    err=$(git -C "$wt" checkout -q --detach "refs/heads/$BRANCH" 2>&1) \
      || { ncblock "$c" "$n" "$wt" "the session said that main already fixes the issue, but the engine could not move the worktree to main for the review:${err:0:400}." "$kept $said"; return; }
  else ins=$OUTSIDE claim="said that it did the issue's work outside the repository" err=$(outsidebad "$r" | tr '\n' ' ') # #2971: evidence its review cannot read (a card's .trailers file) blocks with no review
    [ -z "$err" ] || { ncblock "$c" "$n" "$wt" "${who:-the session} made no change and $claim, but its line names no evidence that the review can read, so it was not reviewed: ${err% }" "$kept $said"; return; }; ev=$(outsidefacts "$line" "$n" "$(p_stat "$wt.before" | cut -d' ' -f2)"); fi
  began "$c" "$n" review
  kept=" Its session's output and the last error output (of its review, when the review started) are kept in kept/$c/."
  local active
  active=$(reviewactive "${issue:-"{}"}") || { ncblock "$c" "$n" "$wt" "review: the engine could not read the Done-when items" "$kept"; return; }
  if [ "$k" = fixed ] && [ -n "${adfix:-}" ]; then
    ev=$'\n\n# First review findings\n'"$adfix"$'\n\n# Rebuild reply\n'"$r"
  else
    ev+=$'\n\n# The session changed nothing and ended its reply with this line\n'"$said"
  fi
  t=$(reviewed "$wt" "$4$ev" "$ins" "$active") \
    || { ncblock "$c" "$n" "$wt" "review of the session's ${said%%:*} line: $t" "$kept"; return; }
  res=$(verdict "$wt.review")
  # The review line carries its bookSec (bookstamp(), lib/records.sh), as reviewlines() (lib/card.sh) writes it for a change's review.
  record "$c" "$n" review "$res" "$(bookstamp "$(grep -Ev "$UNRECORDED" "$wt.review" | jq -cRs --arg res "$res" --argjson t "$t" --argjson k "$(counts "$wt.review")" 'sub("\n+$"; "") as $r | $t + {reason:$r,counts:$k} + (if $res == "NO-GO" then {tail: $r} else {} end)')")"
  case $res in
    GO) ;;
    NO-GO) t="main does not do what the issue asks"
      # The reviewer's findings, on the reason's first line: what the evidence of work outside the repository lacks.
      [ $k = fixed ] || t="the evidence does not show the issue's work done: $(grep -Ev "$NOTFINDING" "$wt.review" | tr '\n' ' ' | head -c 600)"
      # A NO-GO with no finding gives the rebuild nothing to fix: blocked, as a change's review blocks it (lib/card.sh).
      # Bug: the rebuild started with an empty list of findings.
      [ $k != fixed ] || grep -Evq "$NOTFINDING" "$wt.review" || t+=", and names no finding to fix"
      [ $k != fixed ] || [ -n "${adfix:-}" ] || ! grep -Evq "$NOTFINDING" "$wt.review" || { alreadyfix "$wt"; return; }
      ncblock "$c" "$n" "$wt" "${who:-the session} made no change and $claim. The reviewer says that ${t% }." "$kept $said"; return ;;
    *) ncblock "$c" "$n" "$wt" "${who:-the session} made no change and $claim. The review of that claim ended without one clear verdict." "$kept $said"; return ;;
  esac
  reading fresh >/dev/null 2>&1; [ -z "${kwp:-}" ] || warmoff "$c" # the after reading of the closed line, outside the lock; its warm lines first, as append writes it, not record() (bug: clean() wrote them after it)
  if [ $k = fixed ]; then err=$(locked closed "$c" "$n" "$wt" "$said")
  else err=$(locked doneoutside "$c" "$n" "$said" "$r"); fi || { ncblock "$c" "$n" "$wt" "$err." "$kept $said"; return; }
  clean "$wt"
}

# The evidence a DONE-OUTSIDE line names, as its reviewer is given it: a Claude or OpenCode reviewer has no shell or
# web, and reads no folder outside the worktree. Each issue it names (#<n>, of the first 50 distinct numbers, the
# card's own then left out) as GitHub gives it, its body cut to 2000 characters; a range (#<a> to #<b>, through, - or
# .., of at most 50) is each issue in it. Each path under conveyor/state/ it names (a file, or a folder's files), read from the state folder,
# 4000 characters a file and 40000 in all: the files it names first, in the order it names them, so a big folder named
# before a file does not leave the file out, then the folders. In a folder, the files the session changed (at or after
# its start, the time of the <worktree>.before that session() writes as it begins) first, the smallest first, so the
# records it wrote come before older files and session logs; the files the limit leaves out are counted. What cannot
# be read says so. Each issue comment it names (outsidecomments(), the first 10, the count of the rest given) as GitHub
# gives it, read from this repository's remote: its author, time and body cut to 4000 characters, under the issue it is
# on, the card's own too (#3160); "GitHub did not give this comment." when it cannot be read; with no text, the issue
# GitHub gives it on when that is not the issue the line names it under (its `issue_url`), or, for a link, when that
# issue is not in the link's owner and repository (bug: a link to another repository's issue of the same number showed
# this repository's comment). Each issue ends with its hold, as the snapshot's held list gives it, read once at the review (outsidesnap(), outsideholds()); "hold not read" when no snapshot read, and the review goes on. Each line of an issue's text or a file is quoted (`> `; bug: one forged a `Conveyor:` hold line and an issue heading).
outsidefacts() { # <DONE-OUTSIDE line> <the card's issue> [<the session's start, epoch seconds>]
  local w i j f p s m o='' left=40000 more ns hs h q nm cs c k ev
  ev=$(outsideevidence "$1")
  ns=$(outsidenums "$ev")
  [ -z "$ns" ] || hs=$(outsidesnap | outsideholds "$ns" 2>/dev/null) || hs=''
  for i in $ns; do
    [ "$i" != "$2" ] || continue
    j=$(timeout 20 gh issue view "$i" --json number,title,state,body 2>/dev/null </dev/null \
      | jq -er 'objects | select(.number) | "\(.title) (\(.state))\n\(.body // "" | .[0:2000])" | [splits("\r\n|\r|\n") | "> " + .] | join("\n")' 2>/dev/null) || j="GitHub did not give this issue."
    h=$(awk -F'\t' -v i="$i" '$1 == i { print $2; exit }' <<<"${hs:-}"); o+=$'\n\n## Issue #'"$i"$'\n'"$j"$'\n'"Conveyor: ${h:-hold not read}"
  done
  while IFS= read -r w; do
    p=$ST/${w#conveyor/state/}; p=${p%/}
    [[ $w != *..* ]] && [ -e "$p" ] || { o+=$'\n\n## '"$w"$'\nThe state folder has no such file.'; continue; }
    more=0
    while read -r s m f; do
      [ "$left" -gt 0 ] || { more=$((more + 1)); continue; }
      j=$(head -c 4000 "$f" 2>/dev/null) && q=1 || { j="It cannot be read."; q=''; }; j=${j:0:$left}; left=$((left - ${#j})); [ -z "$q" ] || { j=${j//$'\r\n'/$'\n'}; j=${j//$'\r'/$'\n'}; j="> ${j//$'\n'/$'\n'> }"; }
      nm=${f#"$ST"/}; o+=$'\n\n## conveyor/state/'"${nm//[[:cntrl:]]/?}"$'\n'"$j" # a control character of the name shows as ? (bug: a CR forged a heading)
    done < <(find "$p" -type f 2>/dev/null | while IFS= read -r f; do s=$(p_stat "$f") && echo "$s $f"; done \
      | awk -v t="${3:-0}" '{ print ($2 >= t ? 0 : 1), $0 }' | LC_ALL=C sort -k1,1n -k2,2n -k4 | cut -d' ' -f2-)
    [ "$more" = 0 ] || o+=$'\n\n'"The limit of 40000 characters left out $more more files of $w."
  done < <(grep -oE "$OUTSIDESTATEPATH" <<<"$ev" | awk '!s[$0]++ && ++n <= 20' \
    | while IFS= read -r w; do p=$ST/${w#conveyor/state/}; s=1; [[ $w == *..* ]] || [ ! -f "${p%/}" ] || s=0; echo "$s $w"; done \
    | LC_ALL=C sort -s -k1,1n | cut -d' ' -f2-)
  cs=$(outsidecomments "$ev"); k=0
  while IFS=$'\t' read -r i c rp; do
    [ -n "$c" ] || continue; k=$((k + 1)); [ "$k" -le 10 ] || continue
    # The gh call ends its line at the ), the one REST read shape the privacy scan (t_ghwrite) accepts.
    j=$(</dev/null timeout 20 gh api "repos/{owner}/{repo}/issues/comments/$c" 2>/dev/null) \
      && j=$(jq -er --arg i "$i" --arg rp "$rp" 'objects | select(.id) | (.issue_url // "" | strings | capture("/repos/(?<r>[^/]+/[^/]+)/issues/(?<n>[0-9]+)$") // {r: "", n: ""}) as $u
        | ($u.n // "") as $on | ($u.r // "") as $or
        | if $on != $i then "GitHub gives this comment on \(if $on == "" then "no issue it names" else "issue #\($on)" end), not on issue #\($i): its text is not shown."
          elif $rp != "" and ($or | ascii_downcase) != ($rp | ascii_downcase) then "GitHub gives this comment on \(if $or == "" then "no repository it names" else "\($or)#\($on)" end), not on \($rp)#\($i), which the link names: its text is not shown."
          else "By \(.user.login // "an unknown author") at \(.created_at // "an unknown time"):\n\(.body // "" | .[0:4000])" | [splits("\r\n|\r|\n") | "> " + .] | join("\n") end' 2>/dev/null <<<"$j") \
      || j="GitHub did not give this comment."
    o+=$'\n\n## Comment '"$c on issue #$i"$'\n'"$j"
  done <<<"$cs"
  [ "$k" -le 10 ] || o+=$'\n\n'"The line named $((k - 10)) more comments, which the engine did not read: it reads at most 10."
  [ -z "$o" ] || printf '\n\n# The evidence the line names, read by the engine: the issues and comments from GitHub, the files from the state folder%s' "$o"
}

# A card whose session did the issue's work outside the repository, and whose reviewer confirmed it: the issue is
# closed with the session's report as its comment, then the closed line, its reason saying the work was done
# outside the repository, is written; a card of issue 0 closes no issue. Prints the reason when it fails.
doneoutside() { # <card> <issue> <DONE-OUTSIDE line> <the session's report>
  local err l
  l=$(line "$1" "$2" closed ok "$(jq -cn --arg r "Done outside the repository: $3" --argjson e "$(ending)" --argjson w "$(waited)" '{reason:$r} + $e + $w')") \
    || { echo "the engine cannot make the closed line, so it did not close the issue"; return 1; }
  [ "$2" = 0 ] || err=$(gh_write issue close "$2" --comment "Conveyor card $1 changed no tracked file: it did this issue's work outside the repository, and the reviewer confirmed it."$'\n\n'"${4:0:60000}" 2>&1 >/dev/null) \
    || { echo "the reviewer confirmed that the work was done outside the repository. The engine could not close the issue:${err:0:400}"; return 1; } # issue 0 (a follow-up with no issue): no close
  append "$l" || { echo "the engine closed the issue, but it could not write the closed line"; return 1; }
}

# Under the lock, as one step, so no Conveyor landing comes between the check and the close: the issue is closed
# only if main is still the commit the reviewer read, or main moved but no file the ALREADY-DONE line names (a word
# of it, its `:<line>` and quotes taken off, that is a file or folder in the commit read) changed since; a line that
# names none is refused as before. Then the closed line is written. Prints the reason when it fails.
# With <how>, what showed it in place of a reviewer (mainholds(): the card's own test files and Done-when check), the
# issue's comment and each reason say that, not that the reviewer confirmed it. That proof is a run of the whole tree
# at the worktree's commit, so any move of main refuses the close: a change to a file the line does not name (the
# product fix) can undo it.
closed() { # <card> <issue> <worktree> <ALREADY-DONE line> [<how>]
  local err l h m w p ps=() ws by=${5:-the reviewer confirmed it}
  h=$(git -C "$3" rev-parse HEAD) m=$(git rev-parse "refs/heads/$BRANCH")
  if [ "$m" != "$h" ] && [ -z "${5:-}" ]; then
    read -ra ws <<<"${4#ALREADY-DONE:}"
    for w in "${ws[@]}"; do
      [[ $w =~ ^[^[:alnum:]._/-]*([[:alnum:]._/-]+) ]] || continue
      p=${BASH_REMATCH[1]}; while [[ $p == *. ]]; do p=${p%.}; done
      [ -n "$p" ] && git cat-file -e "$h:$p" 2>/dev/null && ps+=("$p")
    done
  fi
  [ "$m" = "$h" ] || { [ ${#ps[@]} -gt 0 ] && git diff --quiet "$h" "$m" -- "${ps[@]}"; } \
    || { echo "${5:+main already does what the issue asks, and $5, but main changed after that check}${5:-the reviewer confirmed that main already fixes the issue, but main changed during that review}. The fix is possibly not on main now, so the engine did not close the issue"; return 1; }
  l=$(line "$1" "$2" closed ok "$(jq -cn --arg r "$4" --argjson e "$(ending)" --argjson w "$(waited)" '{reason:$r} + $e + $w')") || { echo "the engine cannot make the closed line, so it did not close the issue"; return 1; }
  # A card of issue 0 (a main-red fix card) has no issue to close.
  [ "$2" = 0 ] || err=$(gh_write issue close "$2" --comment "Conveyor card $1 changed nothing: main already does what this issue asks, and $by."$'\n\n'"$4" 2>&1 >/dev/null) \
    || { echo "main already does what the issue asks, and $by. The engine could not close the issue:${err:0:400}"; return 1; }
  append "$l" || { echo "the engine closed the issue, but it could not write the closed line"; return 1; }
}

# The diff on stdin (git diff -W -U0) with each hunk cut after its last changed line, then the line that follows the
# change in the card's copy of the page (<file>) put after it as context, when the page has one: the context from the
# section's start to the change and one line after it stay, and the rest of the section goes, its counts and starts in
# the hunk line made to match. A hunk with no line after it is at the end of the page, and a check without
# --unidiff-zero holds it there. Bugs: the whole section stayed, so main's change to a later paragraph of that section
# failed mainholds()'s reverse apply, though main held the card's change; and with no line after the change, a line the
# card deletes at the end of the hunk could stay on main and the check still passed.
pagetrim() { # <the card's copy of the page> <diff from the card to main> < diff
  awk 'function flush(  i, j, k, o, w) {
      if (!h) return
      k = 0; for (i = 1; i <= n; i++) if (b[i] ~ /^[-+]/) k = i
      j = k; while (j < n && b[j + 1] ~ /^\\/) j++
      o = 0; w = 0; for (i = 1; i <= j; i++) { if (b[i] ~ /^[ -]/) o++; if (b[i] ~ /^[ +]/) w++ }
      if (!oc) os++; if (!nc) ns++
      # A new blank line can supply the trailing context while main still has the deleted text.
      for (i = 1; i <= k; i++) if (b[i] ~ /^-.*[^[:space:]]/ && ((ns + w) SUBSEP substr(b[i], 2)) in kept) bad = 1
      if (ns + w <= fn) { b[++j] = " " F[ns + w]; o++; w++ }
      if (!o) os--; if (!w) ns--
      printf "@@ -%d,%d +%d,%d @@\n", os, o, ns, w
      for (i = 1; i <= j; i++) print b[i]
      h = 0; n = 0 }
    FILENAME == ARGV[1] { F[++fn] = $0; next }
    FILENAME == ARGV[2] {
      if (/^@@ /) { split(substr($2, 2), a, ","); at = a[1] + (a[2] == "0" ? 0 : -1) }
      else if (at && /^\+/) kept[at, substr($0, 2)] = 1
      next }
    /^@@ / { flush(); m = split(substr($2, 2), x, ","); os = x[1]; oc = m > 1 ? x[2] : 1
      m = split(substr($3, 2), x, ","); ns = x[1]; nc = m > 1 ? x[2] : 1; h = 1; next }
    h && /^[-+ \\]/ { b[++n] = $0; next }
    { flush(); print }
    END { flush(); if (bad) exit 1 }' "$1" "$2" -
}

# The cases of the card's own test file <file> that mainholds() runs on main, one a line, from <diff>, the patch's
# change of it from <commit> to <tree>: of a shell file, those the change adds or changes (testlist.sh owncases()).
# Python cases keep their class path and JavaScript cases their unescaped names. Read the card's tree because
# unrelated changes on main can shift case boundaries.
fitcases() { # <worktree> <commit> <tree> <file> <diff> <scratch>
  local f=case.${4##*.} p starts
  case $4 in
    *.sh) [ -z "$3" ] || owncases "$1" "$4" "$2" "$3" || :; return ;;
    *.py|*.js|*.mjs|*.cjs|*.jsx|*.ts|*.mts|*.cts|*.tsx) ;;
    *) return 0 ;;
  esac
  git -C "$1" show "$3:$4" > "$6/$f" || return 1
  starts=$(casestarts "$6" "$f") || return 1
  # A deletion alone touches the gap after the line named by the hunk.
  p=$(awk 'FILENAME == ARGV[1] { if (/^@@ /) { n = split(substr($3, 2), a, ","); lo[++k] = a[1]; hi[k] = a[1] + (n == 1 || !a[2] ? 0 : a[2] - 1) } next }
    FNR > 1 { for (i = 1; i <= k; i++) if (lo[i] <= $2 && hi[i] >= $1) { print $1; break } }' <(printf '%s\n' "$5") - <<<"$starts") || return 1
  [ -n "$p" ] || return 0
  case $4 in
    # A class holds the lines after it indented more than it; a blank or comment line ends none.
    *.py) awk 'FNR == NR { a[$0] = 1; next } /^[ \t]*(#|$)/ { next }
        { match($0, /^[ \t]*/); i = RLENGTH; while (n && i <= ind[n]) n-- }
        /^[ \t]*class [A-Za-z_]/ { k = $0; sub(/^[ \t]*class /, "", k); sub(/[^A-Za-z0-9_].*/, "", k); ind[++n] = i; cls[n] = k; next }
        (FNR in a) && /^[ \t]*(async[ \t]+)?def test[A-Za-z0-9_]*[ \t]*\(/ { k = $0; sub(/^[ \t]*(async[ \t]+)?def /, "", k); sub(/[ \t]*\(.*/, "", k)
          q = ""; for (j = 1; j <= n; j++) q = q cls[j] "::"; print q k }' <(printf '%s\n' "$p") "$6/$f" ;;
    *) paste <(tail -n +2 <<<"$starts" | cut -f1) <(casenames "$6" "$f") \
        | awk -F'\t' 'FILENAME == ARGV[1] { a[$0]; next } $1 in a { print $2 }' <(printf '%s\n' "$p") - \
        | sed -nE "s/^([\"'\`])(.*)\\1\$/\\2/p" ;;
  esac | LC_ALL=C sort -u
}
# The session that brought a card's change onto main (claim.sh settle()) left no change, and the card is no main-red fix
# card (redfix.sh rednochange() did not take it): main may already hold the change (another card landed it), or the
# session lost it. The card's own proof decides, on main's code as the session left the worktree (issue 3193): each test
# file of its own that its patch (<worktree>.patch, made against <commit>) adds or changes is on main, holds each line
# the patch adds to it, and passes there, each alone through test.fileCommand (testlist.sh bugrun()); main's copy of
# each page (.md, .rst) the patch adds or changes holds the card's change to it in its section; and the Done-when
# check (donewhen(), with any) of the reply kept for <issue json> (dwsaved()), when it has an item, meets every item,
# with no failure and no note. When both hold, the card closes as already done (closed()), its reason saying main
# already holds its change and what showed it. Else it is blocked saying the session lost the change, and why. Returns
# 1, doing nothing, for a card with no test file of its own whose Done-when check fails in no way: a Done-when check
# alone does not show main holds the change (a cited file can be on main without the card's text), and the caller
# blocks it as before.
# A fitcases() error blocks the card. On success, run the cases it names or the whole file if it names none.
# A file whose run ran none of them (nocases(), lib/testrun.sh, given the card's files as its own: each was skipped
# or not found) is no proof (issue 3239: a regression in a Python class the host skips, beside cases that pass).
mainholds() { # <card> <issue> <worktree> <issue json> <commit>
  local c=$1 n=$2 wt=$3 d='' fs=() rs=() f k r why='' sha t p='' err a miss tr z cs
  sha=$(git -C "$wt" rev-parse HEAD 2>/dev/null) || sha=''
  # The patch put on <commit> in an index of its own, so a test file the card deletes is not one to run. Its test files
  # are its own ones, as cardlist.sh owntests() picks them (testonly(), nothelpers()): a shared helper or stub runs no
  # case. Main's copy of each must hold every line the patch adds to it, so a case of the card that main's copy lacks
  # is not taken as run.
  if d=$(mktemp -d) && { GIT_INDEX_FILE=$d/index git -C "$wt" read-tree "$5" && GIT_INDEX_FILE=$d/index git -C "$wt" apply --cached "$wt.patch"; } 2>/dev/null; then
    mapfile -t fs < <(GIT_INDEX_FILE=$d/index git -C "$wt" -c core.quotePath=false diff --cached --name-only --no-renames --diff-filter=AM "$5" -- 2>/dev/null | testonly | nothelpers "$wt")
    tr=$(GIT_INDEX_FILE=$d/index git -C "$wt" write-tree 2>/dev/null) || tr=''
    for f in "${fs[@]}"; do
      if [ ! -f "$wt/$f" ]; then why+=" its test file $f is not on main;"
      elif ! a=$(GIT_INDEX_FILE=$d/index git -C "$wt" diff --cached --text --no-ext-diff --no-color -U0 "$5" -- ":(literal)$f" 2>/dev/null); then why+=" the lines the card adds to its test file $f could not be read;"
      elif miss=$(awk 'h && /^\+/ {print substr($0, 2)} /^@@/ {h = 1}' <<<"$a" | grep -vxF -f "$wt/$f"); [ -n "$miss" ]; then
        miss=${miss%%$'\n'*}; why+=" main's copy of its test file $f lacks a line the card adds to it: ${miss:0:200};"
      elif ! cs=$(fitcases "$wt" "$5" "$tr" "$f" "$a" "$d"); then why+=" the changed cases of $f could not be read;"
      elif [ -n "$cs" ]; then mapfile -t -O "${#rs[@]}" rs < <(awk -v f="$f" '{ print f "\t" $0 }' <<<"$cs")
      else rs+=("$f"); fi
    done
    # No test shows a page holds the card's text: main's copy of each page the patch adds or changes (.md or .rst)
    # must hold the card's change to it whole, under the same heading, with each line between as the card left it (-W
    # -U0: from the start of its section, by Markdown headings for .md, git's markdown diff driver, to the change's
    # end and the card's line after it, pagetrim() cutting the rest of the section), as a reverse apply of that diff
    # checks; a change to another section of the page, or after that line in its section, does not count. Bug: another
    # card that landed the fix with its own paragraph in place of the card's let a saved Done-when citation close the card.
    printf '%s\n' '*.md diff=markdown' '*.MD diff=markdown' > "$d/attr"
    while IFS= read -r f; do
      [ -n "$f" ] || continue
      GIT_INDEX_FILE=$d/index git -C "$wt" show ":$f" > "$d/page" 2>/dev/null \
        && git -C "$wt" diff --text --no-ext-diff --no-color -U0 "$tr" -- ":(literal)$f" > "$d/later" \
        && a=$(GIT_INDEX_FILE=$d/index git -C "$wt" -c core.attributesFile="$d/attr" diff --cached --text --no-ext-diff --no-color --no-renames -W -U0 "$5" -- ":(literal)$f" 2>/dev/null | pagetrim "$d/page" "$d/later") \
        && [ -n "$a" ] && git -C "$wt" apply -R --check <<<"$a" 2>/dev/null \
        || why+=" main's copy of its page $f does not hold the card's change to it, with the section around it as the card left it;"
    done < <(GIT_INDEX_FILE=$d/index git -C "$wt" -c core.quotePath=false diff --cached --name-only --no-renames --diff-filter=AM "$5" -- ':(icase)*.md' ':(icase)*.rst' 2>/dev/null)
  else why+=" the card's test files could not be read from its patch;"; fi
  [ -z "$d" ] || rm -rf -- "$d"
  t=$(printf '%s, ' "${fs[@]}"); t=${t%, }
  if [ ${#fs[@]} != 0 ] && [ -z "$why" ]; then
    if ! { scoped TEST_GIVEN "${#fs[@]}" bugrun "$wt" "${rs[@]}" && [ ! -s "$wt.stop" ] && [ ! -s "$wt.late" ]; }; then
      why+=" its test files $t do not all pass on main's code at ${sha:0:12};"
    elif z=$(nocases "$wt" "${fs[@]}"); then
      why+=" its test files $(cut -f1 <<<"$z" | awk '{ s = s (NR > 1 ? ", " : "") $0 } END { print s }') ran none of the card's own cases on main's code at ${sha:0:12} (each was skipped or not found), so their pass shows nothing;"
    else p="its test files $t pass"; fi
    rm -f "$wt.rerun" "$wt.late" # a run with no change keeps no list for the card's next Test step
  fi
  r=$(dwsaved "$wt" "$4") && r=${r#*$'\n'} || r=''
  if ! k=$(donewhen "$wt" "$4" "$r" any 2>/dev/null); then why+=" its Done-when check could not run;"
  elif [ -n "$k" ]; then
    if jq -e '.met == .items and .failed == [] and (.notes // []) == []' <<<"$k" >/dev/null 2>&1; then p+="${p:+ and }its Done-when check holds"
    else why+=" its Done-when check does not hold there: $(jq -r '[.failed[], (.notes // [])[]] | join("; ") | .[0:400]' <<<"$k" 2>/dev/null);"; fi
  fi
  [ ${#fs[@]} != 0 ] || [ -n "$why" ] || return 1
  [ -z "$why" ] || { block "$c" "$n" "$wt" "fix: the session that brought the card's change onto main lost the change:${why%;}"; return 0; }
  err=$(locked closed "$c" "$n" "$wt" "Main already holds the card's change: the session that brought it onto main left no change, and on main's code at ${sha:0:12} $p." "on main's code $p") \
    || { block "$c" "$n" "$wt" "fix: the session that brought the card's change onto main left no change, and $err"; return 0; }
  clean "$wt"
}

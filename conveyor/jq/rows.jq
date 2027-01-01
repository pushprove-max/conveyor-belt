# Every card as one row: the bash form of the view rows of pylib.views (pylib/rowsview.py makes the same bytes; rows(),
# lib/views.sh, runs that view; snaprows(), lib/snapshot.sh, keys its kept rows by this file's sum). Arguments: $max (reviews a card), $nodeps, $yes and $lintyes (how those reasons begin),
# $shut (the reason of the closed line of a card whose issue was closed while it was blocked), $ownshut (that of a card the owner shut) and $engshut (that of a card the engine shut).
# A card's row is made from its lines in record order (push lines left out), each folded into the card's state (fold),
# and the state then made a row (row). The state is what the row needs of the lines read so far, so a card's row after
# one more line needs its state and that line, not its older lines.
# states, when given (--slurpfile: the states snaprows() kept), holds the state of some cards, and the input holds the
# lines past the ones each state read. The answer is then [row, state] of each card the input names.
# Each line is a mark or not (fold's $mark: start, filed, pushed and issue lines are marks); the state counts some of
# its fields over all the card's lines and some over the lines that are no mark (start).
# A closing line ($end, endline): the last landed, closed or blocked line; a blocked line that a later landed, pushed or
# closed line of the card follows in the record does not count (a loop restart blocked a card that had landed, and its
# push still went out). Record order, not time: a push that started before the block is written after it. So it is
# the last of those lines (le) when that one is a blocked line, else the last landed or closed line (lc). A pushed line
# does not follow a blocked line of a failed filing (filingfail: the card landed, then its filing failed: landfile(), lib/cardland.sh):
# the push sent the change, not the follow-ups, so the card stays blocked with its reason and its kept review.
# filingfail: its filing, or, on a line written before blocked lines had filing, none and the reason each such block
# gives (revivefiling(), lib/gonewt.sh, too). rowsview.py filingfail: the same rule.
# ARCHPICK (lib/archive.sh) reads this def from here: its first line to the first line that ends with a semicolon.
def filingfail: .step == "blocked" and (.filing == true or (.filing == null and (.reason | type) == "string"
  and (.reason | startswith("the card landed, but ") and contains("The findings are in the kept review"))));
# Cards replaced by land-branch still have their blocked lines. Read by health and recordsnow.
def replaced: INDEX((.cards[]?, .reds[]?) | .card as $cur | select($cur | strings | length > 0)
  | (.was // [])[] | strings | select(. != $cur); .);
# notstage: a line that leaves the card at its stage (fold's .l below; rowsview.py NOTL): a closing line, a call beside
# the review, a refused landing, a fit, a loopend or the parent's whole-feature review (wrrec(), lib/whole.sh), written
# after its card ended, or release notes. health() in lib/views.sh reads this def and filingfail from here.
def notstage: .step | IN("landed", "closed", "blocked", "judge", "warm", "land", "fit", "loopend", "whole", "hiddenauthor", "relnotes");
# wholeend: the whole line of a whole-feature review that ended (kept, none or failed: WRLINE, lib/whole.sh). As a
# card's first line (whole-<parent>, a parent with no card of its own) it is that card's closing line: no line follows
# it. One after a card's other lines (the parent's own newest card) closes nothing. Bug (issue 3246): health and the
# belt held such a card open for good, stuck at "brief". health() in lib/views.sh reads this def from here too.
def wholeend: .step == "whole" and (.result | IN("kept", "none", "failed"));
# tobeshut: a block of a card about to be closed as shut, its reason starting with one of $starts, an empty one of which
# matches none (tobeshut(), pylib/snapshot/health.py): PRIVSHUT, a card blocked to be shut at once for a privacy hit
# (privshut(), lib/cardland.sh), or OWNSHUT or ENGSHUT, one a shut ended whose closed line is not written yet (shut(),
# lib/issues.sh). health() (lib/views.sh), needsask() (lib/needsask.sh) and recordsnow() (commands/snapshot.sh) read it from here.
def tobeshut($starts): .reason | type == "string" and any(startswith($starts[] | select(. != "")); .);
def issuepick: .step == "seats" and .card == "seats-\(.issue)";
# Why the fix loop ended on a review or filed line: its stop, with this card's own reviews (the record's pass, given as
# own) and rounds then (card.sh loopstop()), else null. One line: history reviews (revdetail(), lib/donewhen.sh) reads it.
def loopend: if (.stop | type) == "string" then {stop, own: .pass, rounds} else null end;
def endline: {step, result, sha, reason, retriedWhy, tail, kept, time, retriedAt, followups, rollout, diff, paths, batch, limit, waitsOn, filing, open};
def checkfailed: if (.step | IN("build", "fix", "rebase")) and ((.doneWhen.failed? // []) | length > 0) then true else null end;
def stepname: if type == "string" then {build:"build", lint:"lint", review:"review", fix:"fix", test:"tests", github:"github", fit:"fit", land:"landing"}[.] else null end;
# Keep a start through its own result, including calls beside the step. Also read by recordsnow.
def lateststart:
  map(select(.step == "start" or (.step | IN("decision","brief","rebase","picked","blocked")) or (.step | stepname)))
  | last as $l | (if $l.step == "start" then $l else .[-2] end) as $b
  | if $b.step == "start" and ($b.of | stepname) and ($l.step == "start" or $l.step == $b.of)
    then $b + {finished: ($l.step != "start")} else null end;
def row: . as $s | $s.first as $f | $s.r as $r | $s.l as $l
      | (if $s.le.step == "blocked" then $s.le else $s.lc end) as $end
      | (if $end == null then $s.log | lateststart else null end) as $b
      | (if $b then $b.of elif $l.step == "brief" then (if $f.branch then "review" elif $s.wl then "landing"
          elif $s.wr then "review" else "build" end) elif $l.step | IN("build", "fix", "rebase") then "review"
         # A pass before the first review (before: "review", pretest(), lib/cardland.sh) goes on to that review, not to the landing.
         elif $l.step == "test" then (if $l.result == "fail" then "fix" elif $l.before == "review" then "review" else "landing" end)
         # A build session's question to the owner (askowner(), lib/decision.sh): the card waits for the answer, in its build.
         # The answer writes a build start line (a mark, so not $l), so the card is in its build again from then on.
         elif $l.step == "decision" then (if ($s.log | last | .step) == "decision" then "decision" else "build" end)
         elif $l.step != "review" then "picked" elif $l.result == "GO" then "landing"
         elif $l.result != "NO-GO" then "review" elif $r < $max and ($s.rf | not) then "fix" else "landing" end) as $at
      # name: what a main-red fix card (issue 0, its picked line naming main's commit: mainred.sh redpick()) is shown as, in place
      # of an issue number, "Main is red (<commit>)"; a Tests page card of no issue (its picked line naming its test file:
      # testpick(), lib/testaction.sh), "Tests page: <file>"; a card of another kind with no issue (noIssue), that name; a land-branch card of a
      # branch that names no issue (issue 0, its picked line naming the branch: pickbranch(), lib/lane.sh), "Branch: <branch>"; null for any other card, which is shown by its issue.
      | {card: $f.card, issue: $f.issue, name: (($f.mainRed | strings | "Main is red (\(.[0:12]))") // ($f.testFile | strings | "Tests page: \(.)") // $f.noIssue
          // (if $f.issue == 0 then $f.branch | strings | "Branch: \(.)" else null end) // null), title: ($f.title // ""), step: ($end.step // $at),
         stage: ({picked: 0, build: 1, decision: 1, fix: 3, fit: 5, land: 5, landing: 5}[$at] // (if $r + (if $l.step == "review" then 0 else 1 end) > 1 then 4 else 2 end)),
         reviews: $r, startedAt: $f.time, stepAt: ($b.time // $s.gt),
         # seats: the judge's call of the rule Pick settings before the card (pickjudge(), lib/modelpick.sh), priced as a step of its own.
         # The sessions, reviews and judge calls (stepline), then the ones a blocked line says failed (spentline).
         steps: ($s.s1 + $s.s2),
         # A card the loop retried itself (retriedWhy, retry()) says why after its reason; x.retriedWhy holds that note
         # alone, so the snapshot's earlier attempt can keep it out of the reason it parses (lib/snapshot.sh reasonOf).
         result: ($end.result // ""), sha: ($end.sha // ""), reason: (($end.reason // "") + ($end.retriedWhy // "" | if . == "" then "" else "; " + . end)), tail: ($end.tail // ""), kept: ($end.kept // ""),
         x: {at: (if $b then $at | stepname elif $at == "picked" then "brief" elif $at == "landing" and $l.step != "test" then "tests" else $at end),
             review: (if $b.of == "review" then $r + (if $b.finished then 0 else 1 end) else null end),
             # The question and options of the decision the card waits on (askowner(), lib/decision.sh), else null.
             decision: (if $at == "decision" then $l.decision // null else null end),
             tokens: {claude: $s.tc, codex: $s.tx},
             endAt: ($end.time // null), retriedAt: ($end.retriedAt // null), retriedWhy: ($end.retriedWhy // null),
             releaseNotes: $s.releaseNotes,
             # The sibling card a split part is blocked on (partshut(), lib/partwait.sh; retry of the part retries it), else null.
             waitsOn: ([$end | select(.step == "blocked") | .waitsOn | strings] | first),
             # How many Done-when items its landed line names unmet (open, lib/dwopen.sh: they keep its issue open), else null.
             open: ([$end | select(.step == "landed") | .open | arrays | select(. != []) | length] | first),
             # When a card whose issue was closed while it was blocked, or that the owner shut (shut()), was blocked,
             # else null: from then to its end it waited on the owner, and none of that time is a landing's.
             blockedAt: (if $end.step == "closed" and ($end.reason | IN($shut, $ownshut, $engshut)) then $s.lb else null end), followups: ($end.followups // []), asked: ($end.asked // []), rollout: ($end.rollout // []), branch: ($f.branch // null), base: ($f.base // null),
             diff: ($end.diff // null), paths: ($end.paths // null), batch: ($end.batch // null), depth: $s.dep,
             # The blocked card whose kept patch this card resumes (named by its first worktree line), else null.
             from: ($s.wt | .reason // "" | select(test("built from nothing") | not)
               | capture("kept patch of card (?<c>c[A-Za-z0-9-]+)").c) // null,
             # The accounts it started on, as its worktree line names them (null: the default login; for a review, its
             # account); null before that line.
             accounts: ($s.wt | if . == null then null else {account: (.account // null), reviewAccount: (.reviewAccount // null)} end),
             limit: {before: ($s.wt | .limit // null), after: ($end.limit // null)},
             visible: ($s.vis // ""),
             # The last Done-when check of a session's reply ({items, met, failed}), else null.
             doneWhen: $s.dw,
             # How many times a build, fix, rebase or review of the card made no progress and was ended (watch()).
             stalls: $s.st,
             # Why its picked line took a slot beyond the project's cap (pick(): "main is red" or "control now"), else null.
             beyond: ($f.beyond // null),
             # The lane its picked line names (Card 1 is 1) and its kind (pick(): lib/cardlanes.sh), else null.
             lane: ($f.lane // null), cardKind: ($f.cardKind // null),
             # The origin its picked line names (origin, jq/metrics.jq), else null.
             origin: ($f.origin // null),
             # The queue entry its picked line names (pick(): the card of a split part, `retry` of it too, names the
             # entry of its slice), else null: it stays when the entry is gone from the queue (splitOutcome, lib/snapshot.sh).
             entry: ($f.entry // null),
             # Its split line (splitcheck(), lib/slices.sh): {result: kept or split, slices: how many the judge gave,
             # filed: the slices filed (the rule On), else null; cards: the slices made cards with no GitHub issue
             # (splitcards()), else null; held: true if the issue was already held}; null for a card the rule did not check.
             split: ($s.sp | if . == null then null else {result, slices: (.split.slices // [] | length), filed: (.split.filed // null), cards: (.split.cards // null)} + (if .split.held == true then {held: true} else {} end) end),
             # Its pick (modelpick(), lib/modelpick.sh): the one its last line with a pick holds; null for a card the
             # rule Pick settings did not pick.
             pick: $s.pk,
             log: $s.log}};
# The log entry of a line: $i its place in the card's lines, $pt the time of the line before it.
def logline($i; $pt): {step, of, result, time, counts, created, sec: (if .step | IN("pushed", "fit", "judge", "warm") then .sec else null end), judgedAt: (if .step == "judge" then .judgedAt else null end), pingedAt: (if .step == "warm" then .pingedAt else null end), model: (if .step == "warm" then .model else null end),pr: (if .step == "pushed" then .pr else null end), flaky: (if .step == "pushed" then .flaky else null end), failed: (if .step == "blocked" then .spent.step else null end), cli: (if .step == "blocked" then .spent.cli else .cli end), n: (if .step == "filed" then (.followups | length) + (.asked | length) else null end),
               # Keep the reason for an issue that did not return ok, a test, a failed or stopped review, a failed judge or relnotes call,
               # a blocked line (its sentence), a fix (what started it), a worktree (how it took up a kept patch) and lint (its commands' results).
               # Keep output for a block or failed test, findings (tail) for a NO-GO review and failing files (failures) for a failed test.
               reason: (if (.step == "issue" and .result != "ok") or .step == "test" or (.step == "review" and (.result | IN("fail", "stopped"))) or ((.step | IN("judge", "relnotes")) and .result == "failed")
                 or .step == "blocked" or .step == "fix" or .step == "worktree" or .step == "lint" then .reason else null end),
               # A lint line's gate (lintline(), lib/lint.sh): the track names the lint fix that starts next by it.
               gate: (if .step == "lint" then .lint.gate else null end),
               # A lint line's commands (lintline()): the Board shows a row for each.
               lintCommands: (if .step == "lint" then .lint.commands else null end),
               # A GO review has its tail too when it holds a finding the judge found outside the card's change (an OUTSIDE line, card.sh),
               # sorted to its list (SELFHEALS) or declined (DECLINED: a GO the judge made by declining every finding).
               tail: (if .step == "blocked" or (.step == "test" and .result != "pass") or (.step == "review" and .result == "NO-GO") then .tail
                 elif .step == "review" and (.tail // "" | test("(^|\n)(OUTSIDE|SELFHEALS|DECLINED): ")) then .tail else null end),
               # A filed line's outside findings, each {finding, issue}: the Board names the follow-up of each under its review.
               outside: (if .step == "filed" then .outside else null end),
               failures: (if .step == "test" and .result != "pass" then .failures else null end),
               # A test line's failures' verdicts (card, main, slow or flaky) and the seconds its run of them on main took (mainred.sh verdicts());
               # mainSec also on a start line of the test step after a wait for main, the seconds of the runs on main that wait took (card.sh mainwaited()).
               verdicts: (if .step == "test" then .verdicts else null end), mainSec: (if .step == "test" or .step == "start" then .mainRun.sec else null end),
               # The card whose landing turned main red, on a test line that found it (verdicts()); a blocked line's class (block()).
               brokeMain: (if .step == "test" then .brokeMain else null end), class: (if .step == "blocked" then .class else null end),
               # A test line whose failed cases ran again at once (tests()): two runs (track.jq runs); on a pass line,
               # it passed only when what had not passed ran again.
               rerun: (if .step == "test" and .rerun != null then true else null end),
               # A test line whose list left linked test files out (testcap(), testrun.sh), or ran only the changed cases of
               # the card's own test files (owncases(), testlist.sh): its note, which the track shows, and how many were left out.
               # Any list that ran files and has a note (listcmd(), cardlist.sh): bug, a cap whose files the links all brought
               # back (no left, no cases) lost its note here.
               list: (if .step == "test" and (.list.files? // 0) > 0 and .list.why? != null then {left: .list.left, why: .list.why} else null end),
               # A test line that reused the pass before it (card()): it keeps that pass's rerun on the track.
               reused: (if .step == "test" and .reused == true then true else null end),
               # again: a pass on re-run before the first review (pretest(), lib/cardland.sh), what had not passed on its first run
               # (firstrun(): rerun), [{file, cases: the case names}] (cases [] for a whole file: one that failed with no case named, or ran out of time and its
               # line names no cases of it (ranCases); one that ran out of time with cases on that line has those, as a runner logs each case it runs);
               # ranFiles and ranCases: a later pass that went first time, the files it ran and the cases of those it ran only in part
               # (testrec(): ran, ranCases), and ranWhole, the files of those it ran each case of (testrec(): ranWhole). That pass kept
               # the passes on re-run of what it did not run (tests(): <worktree>.rerun): the track keeps the badge.
               again: (if .step == "test" and .result == "pass" and .before == "review" and .rerun != null
                 then (.ranCases | objects // {}) as $rc
                 | .rerun | [((.failures.files // [])[] | {file, cases: [(.cases // [])[].name]}), ((.failures.ownLimit // [])[], (.failures.timeout.file // empty) | {file: ., cases: ($rc[.] | arrays // [])})]
                   | group_by(.file) | map({file: .[0].file, cases: (if any(.[]; .cases == []) then [] else map(.cases[]) | unique end)}) else null end),
               ranFiles: (if .step == "test" and .result == "pass" and .before == null and .rerun == null and .reused != true then .ran // [] else null end),
               ranCases: (if .step == "test" and .result == "pass" and .before == null and .rerun == null and .reused != true then .ranCases // {} else null end),
               ranWhole: (if .step == "test" and .result == "pass" and .before == null and .rerun == null and .reused != true then .ranWhole // [] else null end),
               # A test line, or the test step's start line, of the run before the first review (pretest(), lib/cardland.sh): the track draws
               # that run and its fix apart from the Test step's. So too the start line of the review gate's lint before the first review
               # (lintgate(), lib/lint.sh): the track keeps that card on the step it reached, not on Land.
               before: (if .step == "test" or (.step == "start" and (.of == "test" or .of == "lint")) then .before else null end),
               # A start line of a wait (caphold(), releasewait(), landturn()): what it waits for, so the running hours
               # (rates(), jq/metrics.jq) leave the wait out.
               waitFor: (if .step == "start" then .waitFor else null end),
               healsFix: (if .step == "start" then .healsFix else null end),
               # The waits a line holds, each {name, sec}, on every line that may hold them (HOLDSWAITS, lib/waits.sh):
               # the timeline's "between steps" row, or the row of the step they were in (track.jq records).
               waits,
               # A build, fix or rebase line whose Done-when check failed items: the fix that starts next is the reply
               # check's (donewhen.sh checked()), which the track draws on the step of the session it checks.
               checkFailed: checkfailed,
               stop: (if .step != "blocked" then null else .reason | if startswith($nodeps) then "deps" elif startswith("worktree:") then "worktree" elif startswith("brief:") then "brief" elif startswith($yes) or startswith($lintyes) then "yes" else null end end),
               # A review's judge: {ran: true, accepted, declined, outside (how many findings it accepted, declined and found
               # outside the card's change, filed as follow-ups; outside only when it found any), selfheals (how many it wrote to
               # the self-heals list or the docs list, only when any), kinds (each accepted or outside finding the judge gave a kind, {finding,
               # effect, reason, outside: true for an outside one}, only when any: the Board shows the kind on its row), go
               # (the review's GO came from the judge accepting no finding)}; {ran: false, why} for a review it did not
               # read: its call failed or its answer was not read (why says), the review ended with no verdict or held
               # no finding, or the judge is off.
               judge: (if .step != "review" then null
                 elif (.judge.accepted | type) == "array" then {ran: true, accepted: (.judge.accepted | length), declined: (.judge.declined | length), go: (.result == "GO" and (.judge.accepted | length) == 0)}
                   + (.judge.outside // [] | length | if . > 0 then {outside: .} else {} end)
                   + (.judge.selfheals // [] | length | if . > 0 then {selfheals: .} else {} end)
                   + ([(.judge.accepted[] | objects | {finding, effect, reason}), (.judge.outside // [] | .[]? | objects | {finding, effect, reason, outside: true})]
                     | map(select(.effect | IN("harm", "self-heals", "cleanup", "already guarded", "docs drift"))) | if . == [] then {} else {kinds: .} end)
                 elif .judge.failed then {ran: false, why: .judge.failed}
                 elif .result | IN("GO", "NO-GO") | not then {ran: false, why: "the review did not end with a verdict"}
                 elif .reason // "" | split("\n") | any(test("^(NEW CARD|UNPROVEN|DECLINED):|^[[:space:]]*$") | not) then {ran: false, why: "the judge is off"}
                 else {ran: false, why: "the review had no finding"} end),
               # A NO-GO review's findings that came back after a fix round told to fix them (card.sh), {id, rounds}.
               survived: (if .step == "review" then .survived else null end),
               # A Test step's run of the issue's hidden test files (hiddentest(), lib/hidden.sh), a blocked line's copy of it
               # marked seen (hiddenblocked()), and a landed line's landedDiffers (hiddenlanded()): the Board's Hidden tests pill.
               hidden: (if .step == "test" or .step == "blocked" then .hidden else null end),
               landedDiffers: (if .step == "landed" then .landedDiffers else null end),
               # The review line that ended the fix loop, the filed line, and a loopend line (the stop of the review line
               # before it: cardfix(), card.sh): why it ended (stop), with this card's own reviews
               # (the record's pass, given as own) and rounds then (card.sh loopstop()).
               loopEnd: (if .step == "review" or .step == "filed" or .step == "loopend" then loopend else null end),
               # A grown line (legacy records): the files of the change before, and after the split (On); its rule
               # (mode), the slices filed and the judge's why: the track names an On split with none filed "kept whole", with its why.
               # A split part's slice cards (cards): the snapshot's sliceCards of its umbrella waits for them too (SPLITGROWN, lib/splithelpers.sh).
               grown: (if .step == "grown" then {files: .grown.files, after: (.grown.after // null), mode: .grown.mode, filed: .grown.filed, why: .grown.why}
                 + (if (.grown.cards | type) == "array" then {cards: .grown.cards} else {} end) else null end),
               # A judge line takes no time between lines: the judge's seconds are part of its review line's (see fold()); its
               # own seconds are its sec (reviewlines(), lib/card.sh), which its record on the track shows. A warm line too.
               took: (if $i == 0 or (.step | IN("judge", "warm")) then null else (.time | fromdate) - ($pt | fromdate) end)} | with_entries(select(.value != null));
# A review record of a line written before BOTHTRIES kept what a failed first try counted: that try's usage was only in
# firstTry.spent when it ran on another model or the retry read none. It is taken from there as BOTHTRIES now keeps it
# (alsoUsed, or the usage), so the step's estimate holds it. A record BOTHTRIES now writes has it already: left as it is.
def firstused: (.firstTry.spent // {}) as $f
      | if ($f.usage | type) != "object" or .alsoUsed != null then .
        elif $f.model != null and $f.model != .model
          then .alsoUsed = [{model: $f.model, usage: $f.usage} + ($f.stats // {} | {byModel, models} | with_entries(select(.value != null)) | if . == {} then {} else {stats: .} end)]
        # The first try's usage with its own models (as TRYFOLD's took(), lib/session.sh): never priced at the retry's.
        elif (.usage | type) != "object" then .usage = $f.usage | ($f.stats // {} | {byModel, models} | with_entries(select(.value != null))) as $s
          | if .stats == null and $s == {} then . else .stats = ((.stats // {}) | del(.byModel, .models)) + $s end
        else . end;
# A fix step's resumedFix and resumeLost, true only, else null: a step line's (stepline) or a failed one's (spentline).
def resumed: {resumedFix: (if .step == "fix" and .resumedFix == true then true else null end),
              resumeLost: (if .step == "fix" and .resumeLost == true then true else null end)};
# A step of a line that is no mark and not the card's first such line: $pt is the time of the one before it (a line's
# own sec goes in ran, which Metrics reads first; a whole line with ran: false keeps false in ran so pricing treats it
# as no model run). A warm line moves no clock (see fold()) and may carry no sec, so its sec stays its own call's .sec,
# not the time since $pt.
def stepline($pt): firstused | {step, time, sec: (if .step == "warm" then .sec else (.time | fromdate) - ($pt | fromdate) end), tokens, usage} + (if .model then {model} else {} end)
      # judgeWrites: the cache writes of a review's judge session (the review line's judge), {model, write, write1h},
      # when it wrote any. A Claude judge keeps no transcript (--no-session-persistence), so its line is their one record.
      # alsoUsed: the usage an earlier try on another model counted (BOTHTRIES, APIFOLD), priced at its own model.
      # wait: a test line's seconds of waiting for test slots (testrec(), lib/testrun.sh), part of its sec but no
      # running time (rates(), jq/metrics.jq): its slotWait, the step's over all its runs (excluding any pause between
      # the runs and a mutation check), else (a line from before slotWait) its last run's wait; waitAt: when those
      # waits and any pause before a mutation check were, its slotWaitAt ([[<from>, <to>], ...]), none on a line
      # from before it, whose wait rates() takes as the step's first seconds; runEnd: when its runs ended, its runEnd,
      # none on a line from before it, whose seconds rates() places back from its time.
      # resumedFix, resumeLost: a fix line's, true only (session1(), lib/session.sh): resumeroll() (jq/metrics.jq) counts
      # the fixes that resumed the review's session and the ones whose resume was lost.
      + ({result, effort, counts, tests, stats, unread, alsoUsed, ran: (if .step == "whole" and .ran == false then false else .sec end), route, wait: (if .step == "test" then .slotWait // .wait else null end),
          waitAt: (if .step == "test" then .slotWaitAt else null end), runEnd: (if .step == "test" then .runEnd else null end),
          judgeWrites: (.judge | if type == "object" and (.usage | type) == "object" and ((.usage.write | numbers // 0) + (.usage.write1h | numbers // 0)) > 0
            then {model, write: (.usage.write | numbers // 0), write1h: (.usage.write1h | numbers // 0)} else null end),
          account: (if (.account | type) == "string" and .account != "" then .account else null end),
          attemptAccounts: (if (.attemptAccounts | type) == "array" and (.attemptAccounts | length) > 1 then .attemptAccounts else null end),
          attemptReasons: (if (.attemptAccounts | type) == "array" and (.attemptAccounts | length) > 1 and (.attemptReasons | type) == "array" and (.attemptReasons | length) > 0 then .attemptReasons else null end)} + resumed
        | with_entries(select(.value != null)));
# The session or review a blocked line says failed (spent): a step like the others, result fail; a failed fix keeps
# its resumedFix and resumeLost, as stepline's.
def spentline($pt): (.spent | firstused) as $sp
      | {step: $sp.step, time, sec: ((.time | fromdate) - ($pt | fromdate)), tokens: {claude: ($sp.tokens.claude // 0), codex: ($sp.tokens.codex // 0)},
         usage: $sp.usage} + (if $sp.model then {model: $sp.model} else {} end)
      + ({result: "fail", effort: $sp.effort, stats: $sp.stats, unread: $sp.unread, alsoUsed: $sp.alsoUsed, ran: $sp.sec, route: $sp.route,
          account: (if ($sp.account | type) == "string" and $sp.account != "" then $sp.account else null end),
          attemptAccounts: (if ($sp.attemptAccounts | type) == "array" and ($sp.attemptAccounts | length) > 1 then $sp.attemptAccounts else null end),
          attemptReasons: (if ($sp.attemptAccounts | type) == "array" and ($sp.attemptAccounts | length) > 1 and ($sp.attemptReasons | type) == "array" and ($sp.attemptReasons | length) > 0 then $sp.attemptReasons else null end)} + ($sp | resumed) | with_entries(select(.value != null)));
# The state of card $k before its first line. k: the card; an, at: how many lines it has, the last one's time; log: the
# log; le, lc, lb: the last closing line or push (endline), the last landed or closed line, the last blocked line's
# time. Of the lines that are no mark: n, gt: how many, the last one's time; first: the first one; l: the last one that
# is no closing line, call beside the review, refused landing or fit ({step, result}, before of a test line, decision of a decision line); r: the reviews; s1, s2: the steps (stepline, spentline); wl, wr: a worktree line
# took up a kept patch to land or to review it; rf: a rebase line or a failed test line; tc, tx: the tokens; dep: the
# last brief line's depth; wt: the first worktree line; vis: the last review line's visible; dw: the last Done-when
# check; st: the stalls; sp: the last split line; pk: the last pick.
def start($k): {k: $k, an: 0, at: null, log: [], le: null, lc: null, lb: null, n: 0, gt: null, first: null, l: null, r: 0, s1: [], s2: [],
      wl: false, wr: false, rf: false, tc: null, tx: null, dep: null, wt: null, vis: null, dw: null, st: null, sp: null, pk: null};
# The state after one more line of the card, $x.
def fold($x): .an as $i | .at as $pt | .gt as $gt | ($x.step | IN("start", "filed", "pushed", "issue")) as $mark
      # A judge line (reviewlines(), lib/card.sh) is written right before its review line: it moves no clock, so the review line
      # takes the time since the line before the pass (a judge's seconds count as review seconds, as the review's own do).
      # A warm line (warmstop(), lib/claudelast.sh), a ping that ran while the review ran, is written before them and moves none either.
      | .log += [$x | logline($i; $pt)] | .an += 1 | .at = (if $x.step | IN("judge", "warm") then $pt else $x.time end)
      | if ($x.step | IN("landed", "closed", "blocked", "pushed")) and ($x.step != "pushed" or (.le | filingfail | not)) then .le = ($x | endline) else . end
      | if ($x.step | IN("landed", "closed")) or ($i == 0 and ($x | wholeend)) then .lc = ($x | endline) else . end
      | if $x.step == "landed" and $x.notesMissing then
          .releaseNotes = {status: "failed", reason: $x.notesMissing}
        elif $x.step == "relnotes" then
          .releaseNotes = (if $x.result == "ok" then {status: "ok"} + $x.releaseNotes else {status: "failed", reason: $x.reason} end)
        else . end
      # A card files its follow-ups after it lands (cardland(), lib/cardland.sh): a filed line after its landed line
      # gives that landed line its follow-ups. A landed line that names its own (written before that order) keeps them.
      # So too its asked: what the owner's FILE answers filed (landfile(), lib/cardland.sh), each an issue number or a card id.
      | if $x.step == "filed" and .lc.step == "landed" and .lc.followups == null then .lc.followups = $x.followups else . end
      | if $x.step == "filed" and .lc.step == "landed" and .lc.asked == null then .lc.asked = $x.asked else . end
      | if $x.step == "blocked" then .lb = $x.time else . end
      | if $mark then . else
          # A whole review, ask call, or manual seat choice can be the first line. Time each press on its own.
          (($x | issuepick) as $manual
           | if .n == 0 then .first = ($x | {card, issue, mainRed, testFile, noIssue, title, time, branch, base, beyond, lane, cardKind, origin, entry}) else . end
           | if .n == 0 and ($x.step | IN("whole", "ask") | not) and ($manual | not) then .
           # A judge line is a step of its own: its tokens and usage are the judge's, which the review line's do not hold. It is
           # priced at its model as the engine's spent() prices it (SPENTSTEPS, lib/records.sh). One with no sec ran no call
           # and costs nothing (spent(), lib/records.sh), so it is no step. So is a split line with no sec: its judge was
           # not asked (splitcall(), lib/slices.sh); one with sec holds that call's tokens and usage, which the Board prices.
           # So is a grown line (legacy records), whose judge is asked by splitcall() too.
           # A warm line is priced as a judge line is; one with no usage reached no model, so it is no step either (spent()).
           # So is a fit line (fitrec(), lib/claim.sh): one with a usage holds the fast resolver's judge call, and one with
           # unread a call whose usage could not be read, a step with no price.
           elif ($x.step | IN("seats", "build", "review", "test", "fix", "rebase", "whole", "ask")) or (($x.step | IN("judge", "split", "grown")) and ($x | has("sec")))
             or (($x.step | IN("warm", "fit", "hiddenauthor", "relnotes")) and ($x.usage | type) == "object") or (($x.step | IN("fit", "hiddenauthor", "relnotes")) and ($x.unread | type) == "string")
             then .s1 += [(if .n == 0 or $manual then $x.time else $gt end) as $p | $x | stepline($p)]
               | if $x.step == "whole" and ($x.judge | type == "object" and has("sec")) then
                   .s1 += [$x.judge + {step: "judge", time: $x.time} | stepline($x.time)]
                   | .tc += $x.judge.tokens.claude | .tx += $x.judge.tokens.codex
                 else . end
           elif $x.step == "blocked" and ($x.spent | type) == "object" then .s2 += [$x | spentline($gt)] else . end)
          | .n += 1 | .gt = (if $x.step | IN("judge", "warm") then $gt else $x.time end)
          # A refused landing or a fit (land, fit: landrefused() and fitrec(), lib/claim.sh), or a loopend line (the stop of
          # the review before it: cardfix(), lib/card.sh), leaves the card at its stage.
          | if $x | notstage then . else .l =($x | {step, result} + (if .before then {before} else {} end) + (if .step == "decision" then {decision} else {} end)) end
          | .tc += $x.tokens.claude | .tx += $x.tokens.codex | .st += ($x.stalls // 0)
          # A failed run before the first review (before: "review", pretest(), lib/cardland.sh) is no failed Test step: the
          # review fixes after it are the review loop's, not the landing's.
          | .rf = (.rf or $x.step == "rebase" or ($x.step == "test" and $x.result == "fail" and $x.before != "review"))
          | if $x.step == "review" then .r += 1 | .vis = $x.visible
            elif $x.step == "brief" then .dep = ($x.depth // null)
            elif $x.step == "split" then .sp = ($x | {result, split})
            elif $x.step == "worktree" then .wt //= ($x | {reason, account, reviewAccount, limit})
              | .wl = (.wl or (($x.reason | strings | startswith("landing from the kept patch")) // false))
              | .wr = (.wr or (($x.reason | strings | startswith("reviewing the kept patch")) // false))
            else . end
          | if $x.doneWhen then .dw = $x.doneWhen else . end
          | if ($x.pick | type) == "object" then .pk = $x.pick else . end end;
($ARGS.named.states // null) as $kept
| map(select(.step != "push")) | group_by(.card)
| if $kept == null then map(reduce .[] as $x (start(.[0].card); fold($x)) | row)
  else ($kept | map({key: (.k | tojson), value: .}) | from_entries) as $ks
    | map(.[0].card as $k | reduce .[] as $x ($ks[$k | tojson] // start($k); fold($x)) | [row, .]) end

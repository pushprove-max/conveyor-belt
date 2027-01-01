# SPDX-License-Identifier: Apache-2.0
# The snapshot (the strip-down to Conveyor): one JSON object holding everything the Conveyor
# views show, so the dashboard and Pulse read one record and cannot disagree. Every object in it that names a
# main-red fix card (card), which has no issue (issue 0), also has name: "Main is red (<commit>)" (rows.jq). Each row
# of belt, queue.cards, landed and needsYou.blocked labelled "Split part of #<n>" (name, or kind on a queued card) whose
# card the split of #<n> names (the umbrella's sliceCards list) also has part: {n: its 1-based place in that list, of:
# the list's length}; a part given back by `retry` keeps its place. It holds:
# needsYou: waiting (the cards blocked for the owner's yes to a visible change or a lint policy change: card, issue, title, sentence: the
#   reviewer's, with the lint policy files it changes, or the policy files alone for a lint policy stop, since, files: {count, paths: the first 200 its blocked line names, or null}, shots: the project's own
#   screenshots it kept, {patch: the hash of the patch they were kept for, shots: [{file, caption, beforeFile: its
#   Before screenshot, when one was taken}], baseCommit: the commit of the Before screenshots, or beforeError: why
#   none were taken (beforeshots(), lib/push.sh)}, and patch: the
#   hash of its kept patch now; both null when it kept none) and blocked
#   (every other blocked card but one blocked to be shut at once for a privacy hit, PRIVSHUT, or one a shut ended whose
#   closed line is not written yet, OWNSHUT or ENGSHUT: card, issue, title,
#   reason: the sentence, onMain: true on a land-branch card whose
#   branch's change is already on main (it can be shut), tail: the end of the output that failed, with its
#   newlines, "" for none, since, waitsOn: the sibling card a split part is blocked on, whose retry its retry runs, else null; and, while a push of main has failed again on its next try, one item for it:
#   push true, under the card of the last landing not pushed, reason naming the cards not pushed, unpushed: their
#   {card, issue}, tail: the push error, since: the first failure), and before (the issues waiting for the owner's yes
#   before their build, as health names them: issue, title, section, since; null when gh cannot list the issues), and
#   pipeline (the open follow-ups filed held for a finding on a pipeline file, followups(), while the control record
#   holds them: issue, title, cost: their "Cost to every card:" line, parent, since; null when gh cannot list the issues),
#   and farDeps (each open issue's dependency in another repository that could not be read, so the issue waits:
#   issue, title, ref: "owner/repo#N", line: the Depends on: line naming it, reason: what gh said; null when gh cannot list the issues),
#   and asks (each open card whose build session asked the owner a decision and waits on the answer: card, issue,
#   name, title, question, options: 2 to 4 texts, in order from 1, since: when it asked),
#   and shutDeps (each waiting issue's dependency whose newest card the owner or the engine shut, so no card builds it
#   and the wait cannot end, one forced past its wait left out, and a parent left out while one of its open parts is
#   in the queue's order, on the belt, or released and waiting only on issues that build, file their follow-ups or are
#   queued (partsgo(), pylib/snapshot/snapneeds.py), as the loop closes it once they land: issue, title, dependency, card: the shut card, since: its end,
#   direct: whether the dependency is on the issue's own Depends on: line, reason: who shut it and the way out; null when gh cannot list the issues),
#   and engine (for a pack that follows the plugin's main, the newest commit of it this machine did not take, until a
#   later one is taken: commit, reason (its failed check, or the hooks it lacks), since; else null), and testRules
#   (when the last pass of the test rules, lib/testrules.sh, had the switch on and matched more files than one day's
#   cap, so it filed nothing: time, matched, cap; else null), and nightly (the nightly run's note a loop's start wrote,
#   nightlyask(), lib/control.sh, while the rule nightly is not on: title, reason, since, time; else null), and prices (the models a card, a lane or the Foreman ran with no
#   price, as serve's last look found them, noprice(): models; else null), and stopped (the engine, while a stop signal
#   has held it for over a minute, as health's engineStopped: title, reason (with the kill -CONT command that resumes
#   it and each stopped process under it), since, pid, pids; else null).
#   priceNotes, beside it, is each plugin problem note serve's look made for a model the built-in price table does
#   not price, as the Foreman's plugin-bugs.md holds it now, less one filed since ([] for none): a Board on another
#   machine than the belt adds it to the Foreman's folder there (.claude/scripts/dashboard.sh foremen()). priceFiled
#   is each model a filed note of that form there names, or whose note the Board there filed or dismissed, whatever
#   project of the group noted it ([] for none): that Board takes out its unfiled copy of the note. repeatNotes is
#   each repeated-block note (repeatnote(), lib/repeats.sh) there, less a filed line and a note whose signature a filed
#   line names ([] for none): that Board adds it once too, so it can show, file or dismiss it.
#   mainTest, beside it, is the failure of the whole test on main that stands (maintest(): issue, cases, from, to,
#   since, exit), null when its last run passed or none ran, when the pack names no test.main, or when its issue is
#   known closed. fullTest is the full test suite of the Board (fulltest()): command (the pack names test.full), why
#   (the reason both buttons are off, else null), running ({since, sha, how} while a run or push holds its lock, else
#   null), last (the last line of its record, else null) and runs (the 10 latest by their end (time) of the lines of
#   the cards folder's suite-runs.jsonl, each whole-suite run of either starter that ended, newest first, so a run found
#   dead and added late sorts by its end, not its place in the file: wholeruns(), pylib/snapshot/parts.py; wholerun(),
#   lib/fulltest.sh; [] with no file). suites is each whole-suite run, the release's and the
#   full test's, in one shape (suites()): {kind ("release" or "full test"), version (a release's), step, sha, since,
#   ended (null while under way), state, done, failed, cases (the failed cases' names), timedout (a release's: those
#   of them that timed out, suiteprog()), files ({done, of, failed}),
#   moved, reasons}, and a release's rerun (while its failed cases run again: {round, case, since, judged, total, done, failed,
#   files, at: when that pass last moved}; else null), and its coverage ("running" while its run makes the coverage
#   map, ended or not: relcov(), lib/relcov.sh) and its suiteResult (the suite's result, passed or failed, once it
#   ended: a run refused for its status post still says passed; none in a record from an older engine), and its endState
#   while that map runs (the state its end holds, which it takes once the map ends or is stopped): the release
#   record of commands/release-prep.sh, its cases counted as the suite runs; the full test's run under way, else its
#   last run. release is main as the Release panel shows it (releasemain()): {tag, count, commits, next, notes, written,
#   head, releases, drafts (reldrafts()), versionCommandMissing}, null when main cannot be read.
#   drift is the latest drift watch (driftof(), bench/drift.sh --json):
#   the ended cards of the latest engine commit a card ran on against those of the one before, null while there are not two. The
#   first two carry reviews
#   and track, as below: a blocked card is off the belt, and its track is where the step it stopped in is failed,
#   with the seconds that step ran.
# belt: every open card, then every card that has landed and is not yet pushed with its issue closed (landed true;
#   its step is push or issue, and it takes no builder slot; with the rule "Push when a card lands" off, a card whose
#   commit is not pushed is not among them: landed lists it, its track labelled "Landed, waiting for Push landed"): step (brief, build, review, fix, tests, landing: the one in progress, the one its live record names while that runs; proof while a bug card's new tests run on main's code without its fix, proofs(); waiting while it waits
#   on a same-file card, never the landing it waits to begin; not a wait read before that card began to wait on this one: waitof(), pylib/snapshot/snapbelt.py), offCap (true while the loop's count against the card cap leaves the card out: in its land step and not waiting, in its github step, or parked on its decision within parkfree()'s limit, lib/runwake.sh; false for the rest, a landing rebuilt after a conflict, a wait for a release run too: offcaps(), pylib/snapshot/livefiles.py), waitsOn (that card's {card, issue, state}, else null), gaveWay (the issue
#   of the card it gave way to while it is fitted, reviewed, fixed or tested again: giveway(); for a card
#   with no issue, issue 0, that card's name, else its title, from its live or retried records; else null),
#   gaveWayFixing (it gave that turn up for the fix of its failed tests), review (the number of
#   the review in progress, else null; it can pass `of`, the 3 of the review rule, after a landing conflict or a test
#   fix), stepAt (when the step began: its live record's at while it runs), model (the one running the step: a session's or a review's, else null), effort (the effort that model runs at, from the step's live record; null when it names none),
#   tokens (fresh, so far) and usd so far: the finished steps and the live record of the running one; usdKnown, the
#   dollars of those that are priced, and notPriced, how many are not (usd is null while one is not); estimate, true
#   when a step is priced as an estimate (the price table's estimate: its usage was read only in part, or not at all, and then it is the median of its model's steps of its kind). reading is
#   false, and usd null, while neither a finished session or review nor the live record holds a token: "no reading
#   yet", never $0; atEnd is true when, in that time, the running Claude session's answers all report usage 0 (a route
#   that streams none): "cost shown when the step ends". live is {turns, lastOutputAt, action, at} of the running step (at: when its live record began; for a
#   card waiting for main to change, mainred.sh mainwait(), when that wait began), or null. beyond: why it took a slot beyond the
#   project's cap ("main is red": a main-red fix, redfix() or pick.sh redtests(); "control now": an issue of the
#   control record's now list, run.sh turnpick()), null once it has landed or when it took none. lane: the
#   lane (card at once) its picked line names, 1 for Card 1 (lib/cardlanes.sh), null once it has landed or when it took none;
#   cardKind: its kind as that line names it (cardkind()), else null. followup: true for a review follow-up, a card
#   of kind followup or one whose open GitHub issue has the follow-up label (as the queue's followup), else false (and
#   when the issues could not be read). testSkipped: true when its last test line has
#   result skipped (testskip(), lib/testrun.sh, including teststep=solo, which still runs hidden tests),
#   else false; a Test run started after that line leaves it true until its own line. acts: the commands its
#   buttons send that take it now (actsnap(): land, fix, github, shut), [] on a card that has landed, closed or blocked.
#   live.github, while it waits for its check on GitHub: {workflow, commit, url, startedAt, jobs ({done, of}, null when
#   not read)}. githubFix, in the fix of a failed run only: {workflow, job, jobStep, fixRound, fixRounds, url}. entry,
#   on a card with no GitHub issue only: its id in the queue.
#   reviews and track are as below.
# reviews (of a belt card and of a landed one): its finished reviews in order: round, verdict (GO, NO-GO, or none),
#   counts (the findings by level; null for a review recorded before they were counted), sec, fixed (a fix round
#   followed it), and judge, what the judge (judged()) made of it: {ran: true, accepted, declined, outside (how many findings of
#   each; outside: found outside the card's change, filed as follow-ups, only when it found any; selfheals: written to
#   the self-heals list, only when it wrote any), go (its GO came from the judge accepting no finding)}, or {ran: false, why} for a review the judge did
#   not read (its call failed, the judge is off, or the review held no finding or no verdict). survived: the findings
#   of a NO-GO that came back after a fix round told to fix them, each {id, rounds: how many fix rounds}, else [].
#   loopEnd: on the review that ended the fix loop (its own, else that of the loopend line after it: cardfix(), card.sh), {stop: why (card.sh loopstop()), own: the card's own reviews (the record's pass), rounds}, else null.
# track (the same two, and a card in needsYou): steps, the six steps every card is drawn with, Build, Review,
#   Fix, Test, Land, Push, each {name, state, sec}: done, now, skipped (the card did not need it: Fix after a GO, Build
#   of a card landed from a kept patch), failed or todo, with its measured seconds. Build is the set-up (worktree,
#   dependencies, brief) and the build, never the time the issue sat queued; Review and Fix are every round (n: how
#   many, the one in progress counted; Review has of, the rule's count); Test is to come again after a run that failed
#   (while it runs, n: the run that goes now, its sec the earlier runs' seconds);
#   Land holds the rebuild after a conflict and the filing of follow-ups; Push is the push of main and the close of
#   the issue (followups: how many were filed). at is the place of the step in progress (null on a card that has
#   ended), label what it is doing ("review 2 of 3", "fix after review 1", "filing follow-ups", "rebuilding after a
#   conflict", and after the landing "pushing", "push failed; it is tried again", "waiting for GitHub to close the
#   issue"; "Landed, waiting for Push landed", at null, while push is off and its commit is not pushed; after a passed
#   review "checking that the change still fits main", "lint" or "waiting for the release", on Land with ready:
#   true, and lastReview {round, verdict}; "between steps", at null, for a card past its build with no step in work;
#   "rebuilding after a conflict" on Build with back: true, and back {reason}, while the card rebuilds or ports), since when that began (the live record's at while it runs), reason why Push failed (the push's error, or the issue left open), files a test
#   run's {run, of}, with now {file, at} the file that runs now and when it began (session.sh watch()), tests its cases {done, of, failed} (null when its command said no count: a line
#   `TESTRUN cases=N`; done and failed are the cases its runner named as ended, session.sh watch()), list the list of
#   tests it was given ({mode: "changed", files, by: "map" or "name", age: the made test map's commits behind} or
#   {mode: "whole", why}; null with no test.list: testrun.sh tests()), grown {before, after} the files of its change
#   before and after it was split for its size (legacy records; else null). No time is estimated from past cards. detail is every recorded step, the 17 of before (queued,
#   picked, worktree ready, dependencies linked, brief written, building, review 1, fix 1, review 2, fix 2, review 3,
#   tests, rebuild, landing, pushed, issue closed, follow-ups filed), each {name, state, sec} (follow-ups filed also
#   n, and outside: the findings the judge found outside the card's change, each {finding, issue}, when it filed any), and detailAt the place in it of the step in progress.
# A card of needsYou, belt and landed also has parent (the issue whose landed line filed it as a follow-up, else
#   null) and its times: start (when its work was first picked up: a card resumed from a kept patch counts the
#   cards whose work it resumes, and a restarted card its issue's earlier runs), pickedAt (its own pick-up), priorSec (the seconds of those earlier cards, pick-up to
#   end), earlier (those cards, the first first: card, start, end, sec, reason, track, so the step view shows them)
#   and totalSec (priorSec and its own pick-up to its end; null while it is open: the view adds the time since
#   pickedAt). The time an issue sat queued is in none of them. stalls: how many times a build, fix, rebase or review
#   of it made no progress for STUCK seconds and was ended (watch()); the card detail shows it. split: what the rule
#   Split large issues made of its issue ({result, slices, filed}, rows.jq), null when the rule did not check it. seats:
#   the seats the judge gave it under the rule Pick settings (its pick's asked: each seat's model, effort, why and
#   clamp, or failed, or guard: pickjudge(), lib/modelpick.sh), with the pick's mode and run (the seats the card runs
#   on that the rule set, each with who set it: seatsof, below), null when the rule did not pick it.
# repo: the project's name (REPO), as health names it too; health's room is the card the machine holds back (room()),
#   and its machine the machine's settings (mhost(): {cap, paused}, {unread: true} for a host file that
#   does not read, null when it sets none), the same for every project of the machine, and
#   its cores the cores kept for the user (lib/slots.sh slot_reserved) for the Rules tab too: {reserved: the core
#   numbers, slots: the test-slot pool's size on the cores left (null when not read), unavailable: why this machine
#   cannot keep cores (slot_reserve_why), else null}.
# queue: next (the first 10 issues pick would take, the release's held ones in the room left, in its order: issue, title, priority, followup, retried, and room:
#   why the machine holds it back, on the one it holds; one forced past its wait also has forced: true and waitsFor:
#   the open issues it waits on, in order too, so it keeps its dependency tag; release: the version of the release it
#   waits for, while the release limit (rellimit(), lib/pick.sh) keeps it off the belt, in order too); and, from the
#   control record, order (every issue pick would take, in its order, as next names them with room, and created: its
#   createdAt, areas: its area: labels, so the Rules tab can say what a Never build label would skip, cardKind: its kind,
#   so the Rules tab's lanes can show where it would start, cardkind(), lib/cardlanes.sh), holding (issue, title, priority, followup, retried, created, cardKind: the issues the record holds; the Board
#   places one released before the snapshot catches up by them, as pick sorts; waitsFor: the open issues it waits on, [] for
#   none; forced: true on one `control force` sent past them, so the Board offers it Start now) and skipped (issue, title, rule: those its rules exclude; rule is the area
#   label never built, "follow-ups", or the priority); and waiting (every open issue with no card that waits on
#   an open issue it depends on and that pick would take once those land: none held, skipped or waiting for the
#   owner's yes before its build, which open.held gives with their wait; in pick order: issue, title, priority, followup, retried,
#   created, waitsFor: the open issues it waits on, open follow-ups of its dependencies included, waitsOn: each
#   number of waitsFor with its state ({issue, state}; state is one of "building", "filing its follow-ups" (its card landed and still files them, open or closed), "waiting for a fresh issue list" (it
#   filed them after the read of the open issues began, so the list may lack them), "waiting for its follow-ups to land"
#   (it filed them, no read time is known, and one has not landed), "shut" (its newest card was shut: shutDeps), "blocked", "held", "waiting for a yes", "skipped by a rule", "waiting
#   for #N" (it waits on another issue too), "queued" or "open, no card"), so a wait says why it does not end, forced: `control
#   force` lets it be picked all the same, the dependency guard off; a forced one is in order too). All are null when gh cannot list the issues: the rest of the
#   record is still given. holding and skipped list only issues pick would take but for the record.
#   Each of order, holding and waiting, and each of open.held, also has since: when it came to Held or Queue, as
#   moved.json (MOVED) dates it, so the Board sorts those columns by the time in them, not by the issue's age.
#   Each issue of the queue, and each card of belt and needsYou.blocked, that is a GitHub sub-issue of a parent
#   (openissues()) also has umbrella: that parent's number. Each of them, and each card of needsYou.waiting, whose
#   issue is open also has by: who opened it ({login, role: you, collaborator or outside, pastContributor}: openedby,
#   lib/paths.sh), and a follow-up or split part of an issue not the owner's from: the login of that issue's author.
#   cards: every card with no GitHub issue that waits to be picked (TCQUEUE), in record order (pick takes a card pinned by `control order` first, testpick()): {card: its
#   id, title, kind: the name the Board shows it by, cardKind: its kind for the lanes (cardkind(), lib/cardlanes.sh), priority, created: when it was filed, held, waitsFor: issue numbers,
#   "owner/repo#N" and card ids (a slice whose split note names a card with a plan no split line records waits on its
#   parent, as testpick() holds it, SPLITUNREC in lib/splithelpers.sh; a review follow-up's include the split parts of its issue in flight or ready, splitwait(), lib/partwait.sh, and those its parent issue's `Depends on:` lines name, and
#   fromParent: {parent, waitsFor: those of them}; while those lines cannot be read or one is neither a list of #N nor a valid card id, the
#   parent itself, and fromParent: {parent, waitsFor: [], unread: true}, as the pick holds it), rule: the area label never built or "follow-ups" that skips it, or its `Depends on:` line that is neither one card id nor a list of #N (cardbaddeps, badrule: DEPS, lib/prompts.sh), as the pick holds it, else null; release: as
#   on an issue, while the release limit keeps the card off the belt; from: as on an issue, on a follow-up or split
#   part of an issue not the owner's; fileChanged, only on a held review follow-up whose first `Where:` file has a
#   commit on main since the card's time and that main still lists: {file, commit, date} (fufiles(), pylib/snapshot/parts.py, the 50 oldest
#   held follow-ups a build)}. null when their record is missing or cannot be
#   read. Given with or without the open issues.
#   red: the main-red fix cards the pick would start ahead of the queue (redqueued(), pylib/snapshot/release.py), each {title,
#   sha: main's commit}, oldest first, so the Rules tab's lanes can show where each would start; [] for none.
#   unserved: each kind of the queued issues (order), cards (cards, less the held and those a rule skips) and main-red
#   fixes (red, kind red) that no lane takes, while laneLend is off (unserved(), pylib/snapshot/snapbelt.py), as {kind, count,
#   cards: the issue numbers, card ids and main-red commits}; [] when every queued kind has a lane, or the control record does not read.
# open: every open issue and where it is (issues: each with its labels and lead, the first paragraph of its body,
#   for the Board's Start plan: snapopen.lead()), below at open; umbrellas: each open parent
#   (an issue with GitHub sub-issues) as one entry {issue, title, parts, done, all, notClosed, built, inFlight, closed} (done:
#   closed or built, notClosed: built and still open, built: their refs, snapopen.partbuilt()); null when gh cannot list the issues.
# control: the whole control record as it stands, start (where new issues start) among it (null when it does
#   not read); forecast: below, at forecast.
# modelSettings: the build and review models and efforts in force, where each comes from and the choices: the CLIs
#   installed on this host, their lists, any fault and last read time, a selected model no longer reported
#   (notReported), and why a seat cannot start (modelsettings()).
# researchReports: the research lane's reports, for the Board's Start plan: each .md file under reports/ of the lane's
#   worktree except the old and current indexes, newest first, every one, as {path, title, found: what it found,
#   from its index line, only with one} (parts.reports(), pylib/snapshot/parts.py); null with no
#   research lane or no reports/ folder.
# accounts: the names of the host file's accounts, the choices of the control record's account and reviewAccount.
# inFlight: each open card on the belt with the accounts it started on, whatever the control record names now:
#   {card, issue, step (its step on the record: rows.jq x.at), account, reviewAccount}, the accounts as its worktree
#   line names them (null: the default login; for a review, its account).
# limits: the weekly limit reading of each Claude account a card started on the control record runs on, the guard's
#   (guardaccts, pylib/snapshot/hostcli.py): [{account (null: the default login), uses (build, fix: repairs alone, review), pct, readAt, email (its
#   login on this machine), resetsAt?, fiveHourPct?, fiveHourResetsAt?}]; null when it could not be read.
# codexLimit: the build machine's latest Codex weekly reading, when available: {usedPct, readAt, windowStart,
#   resetsAt, goalPct, underPts, paceSec, timeLeftSec}.
# areaPrefix: the pack's labels.areaPrefix, what an area label and an area rule start with.
# packPick: the models the rule Pick settings may give each seat, shown and set in the Rules tab's Pick settings row
#   (`conveyor.sh pick models`): {lists: the pack's pick ({<seat>: {<model>: {min, max}}}; {} when it sets none),
#   efforts: the efforts each program takes (EFFORTS, lib/paths.sh), the words of each model's effort menus}.
# packSplit: the five limits of the rule Split large issues in force (split.doneWhen, split.files, split.areas and
#   split.chars, read by splitcheck(), and split.partFiles, the files the Judge is told to keep each slice to, both
#   lib/slices.sh), shown and set in the Rules tab (`conveyor.sh split-limits`):
#   {doneWhen, files, areas, chars, partFiles}, each {n, from: pack when the pack sets it, default when the schema's default
#   counts, default: the schema's default, which Use default sets}; null when the pack cannot be read.
# packReviews: the pack's review.maxReviews, review.minReviews and review.minorStop, each the schema's default when
#   left out, as {max, min, minorStop}: the review rules in force while the control record's rules.reviewsmax,
#   reviewsmin or minorstop is null (reviewrules(), lib/control.sh), shown in the Rules tab's Reviews rows; null when
#   the pack cannot be read.
# packLandAs: the pack's push.landAs (main or pr), the rule Land as while the control record's landAs is null; null
#   when the pack cannot be read.
# presets: the Rules presets of the machine, as `conveyor.sh preset list` gives them (presetlist(), lib/preset.sh):
#   {file, unread, presets, skipped, here}; null when they cannot be read.
# suiteDefaults: the suite-machine defaults from control-defaults.json (defaults.suiteMachine: {size, idleStop, dir});
#   null when they cannot be read.
# packPrMerge: the pack's push.prMerge (button, release or idle), the rule Merge PR while the control record's prMerge
#   is null; null when the pack cannot be read.
# standing: the pack's auto.standing, the standing kinds of routine yes that are on (lib/standing.sh), for the Rules
#   tab; null when the pack cannot be read.
# pushCheck: the pack's push.check (true or false), whether the run before a push runs when the control record's
#   pushCheck is null, for the Rules tab; null when the pack cannot be read.
# lintCommands: the pack's lint.commands, each {run, files}, listed read-only beside the rule Lint check on the Rules
#   tab; [] when the pack sets none, null when the pack cannot be read.
# waitWake: the pack's foreman.waitWake (default 10), the minutes a card waits for main to change, or on another card,
#   before the Foreman's watcher wakes it; read here, on the belt's host, as the Foreman's machine may hold no pack.
# awaitingDeploy: the open issues labelled awaiting-deploy (built, waiting for the owner's deploy), apart from next and
#   from held, which never count them: issue, title, since (when the label was last added; null when GitHub did not
#   say), by (who opened it, as on an issue of the queue), lowest number first. null when gh cannot list the issues.
# landed: the cards that landed today, or closed their issue as already fixed or as the umbrella of a split (step and
#   split say which), newest first: usd
#   (with usdKnown, notPriced and estimate, as a belt card's), reviews, the
#   follow-up issues filed, rounds (the reviews list above; reviews is their number), fixes (its fix rounds: every fix line,
#   a fix after a failed Done-when check or failed tests too), track, and pushed (false while health lists its commit as unpushed; null for a closed card,
#   which has no commit, and for a split part shut as done on main: its landed line has sha "", partdone(), lib/partwait.sh), batch (the cards it landed with in one batch, itself among them, in order; null when it landed alone),
#   rollout (the rollout actions its landed line carries, {action, fails, place} each, rollouts(); [] when none).
#   A card with no GitHub issue (issue 0) that its record keeps (testcard(), lib/testaction.sh) also has body, and
#   filed and filedUrl once File on GitHub filed an issue from it (cardissue()).
#   Its usd, reviews and fixes, and a belt card's usd and tokens, are of every run of its issue (a card `retry` or a
#   new pick restarted: the runs below, at metrics); rounds and track are of its own run.
#   landedCount: how many of them landed (a split umbrella landed nothing: landed, jq/metrics.jq), and landedUsd their usd added up (null when one has none), landedEstimate how
#   many of them have a step priced as an estimate; landed holds the
#   newest SNAPKEEP of them (below), and any older one still on the belt.
# landedBrief: every card of landed's day, with no limit, newest first: landed's rows with no track, metrics, earlier,
#   body, releaseNotes, rounds, doneWhen, seats or stalls (LANDED_DETAIL, pylib/snapshot/snaptail.py; `conveyor.sh history landed`
#   gives those), and with accepted and declined (the judges' counts over its rounds), verdict (the last review's), pushStep and pushWhy (the state
#   of its track's last step, and its track's reason when that failed) and rev (a checksum of its releaseNotes and
#   doneWhen, which can be recorded after it landed, so a reader that kept them reads them again).
# declined: the lines of the declined list (DECLINED) the Board's Declined panel shows: not dismissed, not built and at
#   most 7 days old; newest first, each as its line is: id, time, card, issue, finding, by, why, repo (and name, a
#   main-red fix card's, from its records: it has issue 0); one the judge
#   declined with round and findings too (the review of its card it was declined in, and that review's findings as
#   the judge numbered them, [{n, finding}]; both null when they are not found in the card's records).
# declinedRest: every other line of the list, newest first, as its line is, with built (the issue filed for it) or
#   dismissed ({time, by}) when it has them: the panel's "Show every line" shows them.
# reviewerRates: what the judge did with the findings of each reviewer model and effort, over the review lines of the
#   last 30 days (reviewerrates() of pylib/snapshot/declined.py); null when the records could not be read.
# selfheals: the self-heals list (SELFHEALS) as the Board's Self-heals tab shows it (healssnap()): entries,
#   every line no batch card holds yet (each one a batch card would file), newest first, each as its line is with
#   file, the file its finding names as healsgroups() groups it (fileof(), lib/areas.sh; null for none), line and
#   tests, the line it clusters by and the test files it pairs with (healspos(), lib/healspos.sh; null and []), and heal,
#   its way of healing (healof, lib/heals.sh; null for none); areas, [{area (null for none), count}] of those lines, the
#   most first; batched, {id: the issue number or card id of the batch card that holds it} of each line a batch card
#   holds, plus {id: filed} for each dropped fixed-by-batch entry so capping dropped keeps batch-fix state; docs,
#   the docs list (DOCSDRIFT) as {entries (each with its heal), areas, batched} alike; dropped, the entries that left
#   the list (HEALSDROPPED, healsexpire()), each as its line is with dropped: {time, why}, newest first, bounded to
#   all 30-day harm entries (dropped or expired marks), all entries from the latest `heals fix` run, and up to the
#   newest DROPPED_CAP remaining entries. Before capping, droppedTotal counts entries with a dropped object
#   and droppedByReason counts them by their dropped.why string.
#   Each harm mark of both (dropped or expired, why harm, with filed: the card
#   that move up to harm filed) has ended: true when that card has ended, else false (healsended()), and state: landed,
#   closed, in flight, queued, blocked or no record (healsended(), from the card lines and inFlight, belt, queue and needsYou); sorted, the last sort of the queued follow-ups (HEALSSORT): {time, ended, items (how many it
#   sorted), moved (how many went to a list), failed (the judge's failure, when it failed)}, null when none ran; check,
#   the record of the last `heals check` (HEALSCHECK, lib/healscheck.sh; one that says running whose runner has ended
#   says failed), null when none ran. An entry the check marked, on the list or dropped, has its check in its line;
#   fix, the record of the last `heals fix` (HEALSFIX, lib/healsfix.sh; one that says running whose runner has ended
#   says failed; pre-update no-op landings whose commit in main is not of that run are marked nothing: true) with
#   entries, the lines of its run's file healsfix-<run id>.jsonl, null when none ran. An entry a fix marked, on the list or dropped, has its fix in its line;
#   fixable, what a start of `heals fix` takes now: {ids (the entries healsfixentries() gives against main's head;
#   null when git cannot list main's files), estimate (the pack's heals.fix.estimate, HEALSFIXEST when not set, null
#   when it is no number)}; stepModels, the model each Self-heals step runs on when the control record's heals sets
#   none ({check.first, check.second, fix.fixer, fix.judge, fix.second}: a fix step's pack heals.fix.<step>, else
#   the defaults of control-defaults.json in the fact healsdefault; null when it is not given).
# branches: the cards land-branch made that landed or closed, on any day (landed and cost.cards drop a card after
#   today and after the 7 days; a lane left as it was still has to be told its change landed): card, issue,
#   title, step, time. Only the newest of those that share an issue and a title, so a branch landed again is one row;
#   the newest SNAPKEEP of those rows, newest first, and past them the newest row of each lane's change (lanekeys), so a
#   lane left as it was is told its change landed however many land after it.
# pushedCards: every card whose commit was pushed on a day of the 7 days to today, or into the open landing pull
#   request (its pr, or health.landingPr's carried) on any day, whenever it landed (metrics.cards
#   and landed go by the landing): card, issue, sha (its landed commit), time (the push), day (the push's day on this host, as day above), and pr (the landing pull request of Land as pr its pushed line names, absent for a push to main: Pulse draws the cards of the open one as waiting), and for a card of the open one (its pr, or health.landingPr's carried) inPr: true (snaptail.py cuts() uses it to keep the row past PUSHKEEP). The Foreman's watcher wakes on an awaited issue's push
#   from it (#4042), and names its commit from sha: landed holds only today's landings (metrics.cards' sha, each card's
#   landed commit, names it while the push is in no pushed line yet). It holds the newest PUSHKEEP of them, by the push, and past them each card of the open one (so Pulse draws every card its header counts): the watcher looks once a minute, and reads
#   HISTORY for an awaited issue that is in neither this list nor metrics.cards.
# The lists that grow with every card that lands are cut to their newest SNAPKEEP, so a snapshot read every second
# stays bounded for those lists (README.md describes the cuts): landed, metrics.cards, cost.cards,
# cost.unpriced (newest step first; steps of one time in their order) and declinedRest (pushedCards is cut to PUSHKEEP,
# except cards pushed into the open landing pull request, which stay past the cut until that PR merges or closes).
# HISTORY names the separate declinedRest file. `conveyor.sh history` prints the joined lists for the Board. historySum:
#   cksum of the joined history (null when the history could not be written), less every waitMaxSec and runSec in
#   metrics.cards (thisRun's too), which grow with the clock while a card is blocked or open, less metrics.origins,
#   which moves with the clock too, and less day, which the Board compares on its own; the Board reads the history again
#   only when it or the day changed.
# health: the health record, which names builderCap, models and efforts as in force (the control record's, else the seed's),
#   and timesPlan, what Record test times would do while its untimed is above 0 (timesplan(), lib/setup.sh: {kind: report |
#   wrap | card | any, ...}), else null. Its runState is the state the control record would give with mode run (null
#   when the record does not read: Machine, pylib/snapshot/healthrun.py), its nowMax NOWMAX (lib/control.sh), its dayEnds
#   this host's next local midnight, when the daily limits' day ends (dayends(), healthrun.py).
# testSlots: the machine's test-slot pool (lib/slots.sh), {used: the slots a test run holds now, of: the pool's size};
#   null when the pool cannot be read.
# testSkip: the rule Skip the Test step (rules.testskip of the control record, testskip(), lib/testrun.sh), true or
#   false; null when the control record cannot be read. Pulse leaves out the Test column of a project with it true.
# flaky: the cases of the flaky-test record (lib/flaky.sh) with entries in the last FLAKY_DAYS days to the health
#   record's time, or kept off (by an older entry FLAKY_KEEP keeps, or by an open flaky issue even after all entries
#   age out, as flakyoff() reads them all), most
#   entries first: case, count (the entries in those FLAKY_DAYS days), cards (how many of those a card's test step
#   added, with its card and no note, on or after the Test history start (testsFrom): the Health panel's Fix failures
#   shows only then, as only such a step is a failure the Tests page can fix; a push's, a nightly run's or a Board
#   user's has none, and flakycard()'s has the card's verdict), issue (the one last filed for it, else null),
#   files (the test files the case counts for, lib/testfiles.sh caseowners: a runner's case, its case file too), closed
#   (that issue is not among the listed open issues; false with none filed or the open issues not listed: Put back has
#   no issue to close when true), off (flakyoff() keeps it off card test steps: with an issue filed, while that issue is
#   open or the open issues are not listed; with none, or with it closed, when it is a case and one entry is not a
#   card's that passed on main, and with it closed that entry is newer than the closedAt its filed item keeps,
#   flakyclosed(), lib/flaky.sh, read again as Put back closes it, flakyreclosed(), and as a card test step that selects
#   its file reads it, flakyoff(), and by the GitHub step, flakyreopened(), which takes it off when it sees the issue open again and
#   reads again a closing older than an entry: a case kept off again after Put back).
# testActions: the test actions (lib/testaction.sh): seat (the Tests seat, {cli, model, effort}, else null), limit
#   (the seconds an action may run) and actions (the newest records, running and kept, and each file's newest older
#   judge with a verdict, newest first, each with text and textCut, the end of its text: testacts()), and models (the
#   model catalogue by CLI, as modelSettings gives it, empty for a CLI that has never answered;
#   null when it cannot be read), and debug (the limits of a debug run, lib/testdebug.sh: max, the debuggers of
#   one ask, TADEBUGMAX; limit, the seconds each may run, TADEBUGLIMIT; places, the test actions that run at once,
#   TAMAX; each null in a shell that has not sourced its file).
# tests: each test file's figures, the test settings of the pack and the totals of the card test steps
#   (lib/testfiles.sh testspart() says what it holds), settings.survey, the test-speed survey's setting, last
#   filing and next date (pylib/snapshot/suite.py surveystate()), and suitePlan, the newest suite plan that ended done, its
#   toggles, cards, the accelerators' status, its filed cards, the newest timed full-suite run at its start, when its
#   filed cards landed (lib/suiteplan.sh spsnap()), and suiteNow, the newest timed full-suite run, this machine's cores and accelerators now
#   (pylib/snapshot/suite.py spnow()), and patternScan, the pattern scan running now (else the first queued one), the
#   newest that ended done, the patterns store and its watermark, the commits since it and the counts of the landed
#   patterns (lib/patternscan.sh pssnap()), and nightlyOff, NIGHTLYOFF (lib/control.sh) while the pack names test.main
#   and the rule nightly is off, else left out, and releaseTier, with test.cardSpine set, {files, lastWhole, staleDays}
#   (releasetier(), pylib/snapshot/tests.py), else left out; null when the pack cannot be read.
# testMap: the Tests page's Test map part: the map's state, its coverage tool, the last whole-suite run's seconds and
#   the last build by hand (pylib/snapshot/testmap.py mapboard() says what it holds); null when the pack cannot be read.
# bench: the Benchmarks tab's live part: the SWE-bench runs' board.json (bench/swe.sh swe_board() says what it
#   holds: the run in progress, the versions, the expected figures; the tab reads the runs and results when shown,
#   `bench swe history` and `bench swe show`); null before any run.
# prices: the Rules tab's Model prices: builtIn (each row of the built-in price table: model, input, output, cacheRead,
#   cacheWrite, in $ per million tokens), aliases (the built-in aliases: {alias: the model it is priced as}), overrides (the prices, added models and aliases in force over it: the
#   pack's over the machine's list), was (the earlier prices), repo, machine, machineWas, packs and packsUnread (pricelists(), pylib/snapshot/parts.py),
#   names (each model's display name) and seen (each model ID the steps and the research lane's sessions of the last
#   30 days ran: model, sessions, routes, as: the model it is priced as, or null, and lane: true for one only the
#   research lane's sessions ran) and research (the pack's research lane model, or null); null when the
#   table cannot be run.
# checkRun: the check run the pack's checks.progress prints, as the ON THE BELT comment below says (checkrun() of
#   pylib/snapshot/release.py); no such field without one.
# cost: usd of the steps that ended today and in the 7 days to today, those of a blocked card that `retry` moved
#   to the retried file among them (the money was spent; such a card is in no other part of the record); over the
#   cards that landed in those 7 days, perLanded (their average usd, each the dollars of every run of its issue) and
#   landedAfter (how many landed after 1, 2, 3 and more reviews of their own run), firstGo (the share of them whose
#   first review of their own run was GO, as firstReview below; null when none had a review), firstGoCount (how many
#   of them, whole) and firstGoOf (how many had one). today, week and perLanded are the dollars of the steps that are priced: todayLeftOut,
#   weekLeftOut and perLandedLeftOut count the steps each leaves out for having no price, todayExact is today's
#   dollars of the steps priced exactly (the ones the daily limits count, dayspent()), todayEstimate,
#   weekEstimate and perLandedEstimate the steps of each priced as an estimate, unpricedSteps is
#   the 7 days' count and unpriced lists those steps ({card, issue, step, time, why}); all three figures are null
#   only when the price table cannot be run. cards, one row for every card with a step that ended in the 7
#   days, the one worked on last first: card, issue, title, state (on the belt, blocked, landed, closed or retried)
#   and its usd of today and of the 7 days, with todayEstimate and weekEstimate (its steps of each priced as an estimate). A card landed or blocked on an earlier day is in it, so is a retried one.
#   A card restarted is one row, of its newest run: runs (how many), its usd those of every run's steps. picks: the
#   cards the rule Pick settings picked, on any day, one row a group and builder choice ({group, model, effort,
#   cards, landed, usd, estimate, firstTry, reviews, open}; a card's earlier runs count with it; usd null when a step of them
#   has no price, estimate how many of them are priced as an estimate).
#   replay: the last judge replay study (the last line of REPLAYS, replay() in lib/replay.sh) with no
#   calls (all of its differ), else null.
# A day is this machine's local day (day names today). Dollars are list prices from the one price table
# (dashboard_limit.py, `cards`; the prices in force win over its rows), at the models that ran the step (its session's result, else the model its line
# names), never at the models in force now: a step whose line names no model is unpriced. A step that table cannot
# price has no usd and says why (unpriced); a card's usd and a card row's sums over it are null, never the sum of
# the priced part (the totals above count it out instead); every usd is null when the table cannot be run.
# Every part is read from one copy of the card records and the retried file, taken when the snapshot begins
# (snapcopy() of pylib/snapshot/records.py): health, the rows and the queue cannot differ by a line written, or a card
# retried, while it is built (a card that landed between two reads was in landed but not in health's unpushed, so it
# showed as pushed). pylib.snapshot builds the record (commands/snapshot.sh), on the facts snapfacts() gives it.
SNAPKEEP=20 PUSHKEEP=100
# The measurements of each card, as `metrics` on every card the snapshot shows, and their totals. A card's:
# queueSec (its issue opened to picked), slotSec (of that time, the seconds every slot was taken, from the samples;
# null when no sample covers it), waitWhy (of that time, the seconds under each cause the samples name for its issue:
# cap, overlap, Depends on, held, guard or machine hold; lib/records.sh sample()), buildSec, reviewSec, fixSec, testSec,
# rebuildSec (each step's seconds added up),
# landSec (every landing attempt, the one that met a conflict included), pushSec (landed to pushed), waitMaxSec (waiting on the owner: from the end of the issue's last blocked card to
# its retry, or to this card's pick when its retry time is not recorded, and for a card that is blocked now, its end to now), leadSec (issue opened to landed) and
# cycleSec (picked to landed), reviews, firstReview (its verdict), firstReviewOwn (GO also when the judge accepted none
# of a NO-GO's findings; firstReviewPass counts it), findings (by level, all reviews; null when a review
# has none counted), rebuilds, retries (the issue's blocked cards before it), blockClass (why it is blocked: the class
# its blocked line names, proof check, api error, stall or timeout, else visible change, no change, conflict, session failed, tests failed, timeout,
# prompt too long, lint, setup, product check, engine error or other), brokeMain (the card whose landing turned main red,
# as its test line names it; null for none), depth, followups (how
# many it filed), diff ({files, added, removed}), limit ({before, after, used}: weekly limit percent; used is null
# when the limit reset during the card), usd (null when
# a step is unpriced), tokens, unpriced (how many of its steps have no price), usdKnown (the dollars of those that are
# priced), estimate (true when one is priced as an estimate) and timeline: each finished step with
# its time, seconds, tokens, dollars, model (the one it was priced at, else the one its line names), effort,
# findings, tests, session stats, unpriced (why it has no price, null when it has one) and, on a step priced from
# the pack's prices, override (true), on one priced as an estimate, estimate (how it was made), and, on a review whose reviewer or judge wrote cache, writes and judgeWrites (each
# {model, write, write1h}: the cache write tokens of its session, which keeps no transcript). A reading that was not
# taken is null: a session whose usage could not be read has tokens null, not 0. runSec (pick-up to end, or to now),
# fixes and testRuns (its fix and test lines). runs: how many runs of its issue the card's figures add up (the cards
# of the issue since it last landed or closed, with the retried ones, to this one): with more than one, usd, tokens,
# unpriced, usdKnown, each step's seconds, runSec, reviews, fixes and testRuns are their sums (usd and tokens null when a run's
# is; estimate when a run's is), and thisRun holds the card's own; queueSec, leadSec, cycleSec and the rest stay its own.
# The snapshot's metrics: today, week (the 7 days to today) and prev (the 7 days before those) as totals() gives them;
# days, each of the 7 days oldest first ({day, landed, blocked, cycleSec: its median, firstReviewPass, perLandedUsd: null
# when a step of the day's landed cards is unpriced or priced as an estimate, so a part cost is never drawn as the
# whole, nor an estimate as exact});
# slots, today's samples by local hour ({hour, slots: the mean in use, cap}); cards, each card of the 7 days;
# blockedSpend, the cards that ended blocked in the 7 days, or were shut (a blocked card, or one the owner shut), by why
# (owner-shut, askfile, cli-crash, timeout, no-change, process-gone or other: blockcat() in jq/metrics.jq), each
# {blocked, retried} (still blocked or shut, or taken again by `retry`), each {cards, usd, leftOut}: the dollars of
# every own step of those cards (build, review, fix and the failed session their blocked line names, never an earlier
# run's) and the steps with no price; splitOutcome, the cards by the split verdict in force for them (their own split
# line, else the last one of their issue before they started), of the 7 days, {split, kept}, each {cards (those cards),
# children (their slice cards, or the cards of the issues they filed), parentUsd, childUsd, usd: both,
# leftOut} (HISTORY has both as metrics.blockedSpend and metrics.splitOutcome); resume and warm, the fixes and the
# keep-warm pings of the cards that ended in the 7 days (resumeroll() in jq/metrics.jq); and
# steps, each card with a step that ended in the last 25 h ({card, issue, name when it has one, steps: those steps'
# {step, time, writes, judgeWrites}}), not cut at SNAPKEEP as cards is: the Board's cache-write alert names the card step of each
# session that wrote cache in its 24 h by them, from more cards than the newest SNAPKEEP.
# rates: the figures by running hour, {h24, d7, heat}, as rates() in jq/metrics.jq says (d7.totals is week, d7.prev.totals
# prev); costly's dollars are usdKnown, cardUsdLimit the rule cardusd (null when off); byOrigin, of h24 and d7, each card
# origin's cards, landed, blocked and usd (HISTORY has both as metrics.origins). projection, at h24's rates, every
# hour ahead a running hour: queued (the issues of queue.order), queueEmptyHours and queueEmptyAt, dayUsd (cost.today),
# dayUsdAtMidnight, yesterdayUsd (the priced steps of yesterday) and limitPts24h (the sum of increases in each
# account's weekly limit readings within the 24 hours); a figure whose rate is null is null. Metrics also carries
# limitReadings24h ([epoch seconds, account, percent]) so the Board can merge readings across projects.
# Each card's runs (cardruns() of pylib/snapshot/metrics.py): given cards, every card of each issue among them, the
# card with its metrics and its runs' sums, then its waits of the first kind, then of the second. It reads, past the
# cards of the card's issue, only the time, the samples, their period and YES.
# The stretches the issue was blocked are what cardm counts. A card restarted (`retry`, or a stop and a new
# pick) is a new card of the same issue. Its runs are the cards of its issue since the issue last landed or closed, in
# the card records and the retried file, up to and with it ($runsOf, by card). A card of more than one run holds their
# sums: usd and x.tokens (what a belt card adds its live step to), runReviews and runFixes, runSteps (their steps: the
# cost rows and the per-landed averages count them), and in metrics every figure added up, with thisRun its own;
# metrics.runs counts them on every card. The waits: a blocked card from its end to when `retry` gave it back
# (retriedAt); a card retried before that was recorded, to the next pick of its issue; one still blocked (not retried,
# no later pick) to now; a retried one with neither is left out. Then a card whose issue was closed while it was
# blocked (x.blockedAt): from its block to its closed line.
# checkRun, only when the pack's checks names a progress command: the check run it prints (pack.schema.json says its
# shape) with counts ({passed, failed, running, queued, reused}), done (passed, failed and reused lanes), all, and
# leftSec: while it runs and once a quarter of its lanes are done, the mean seconds of the done lanes with a time,
# times the lanes not done, over the lanes running (at least 1); else null; and lines, the block Pulse prints above
# ON THE BELT: `CHECK RUN <name> <sha> · <done>/<all> lanes · <elapsed> · ~<left> left` (the result in place of the
# time left once it ended), `✓ <passed> ✗ <failed> ▶ <running> … <queued>`, then up to 3 failed lanes and up to 3
# running lanes with how long each has run. null when it printed nothing, or the run ended an hour or more ago. {error: "check run: progress unreadable: <the first line of why>"} when the command fails,
# takes over 5 s, or prints anything but one JSON object of that shape. The command runs from main's checkout at most
# once every 10 s (<state>/checkrun.json keeps its answer, checkrun.json.lock lets one snapshot at a time run it), so
# views asking often, or at once, do not run it each time (checkrun() of pylib/snapshot/release.py).
# The whole-suite runs, each in one shape (suites, above; suites() of pylib/snapshot/release.py): the release's (its record, commands/release-prep.sh) and
# the full test's (fulltest()). One under way is counted from its runner's marks (suiteprog(); a red full test's, while
# its failed cases run alone, from those kept as its run ended), and says main moved once
# main's head is not the one its suite started on (the record's main); a red release's, while its failed cases run alone,
# from the counts its record keeps (commands/release-prep.sh relsuite()); a release that took over another run's suite
# result (its record's suiteResult), from the counts its record kept with it. A release record left
# running with its lock free was ended from outside before it could say so: stopped, when the record was last written.
# A full test's run left so is shown as the line the next ask records for it: an error, with its reason.
# heals.sh (HEALOFJQ; its healspos.sh: healsmap(), HEALSPOSJQ) only when not loaded yet: a second load resets its marks.
declare -F healsbatch > /dev/null || . "$HERE/lib/heals.sh" || exit 1
# splithelpers.sh: the grown changes of a split's parts (SPLITGROWN, splitfence(), lib/slices.sh reads them).
. "$HERE/lib/splithelpers.sh" || exit 1
# The state now of each issue of another repository that a `Depends on:` line of a waiting card with no GitHub issue
# names, as {"owner/repo#N": {open}} (farstates()), as testpick() asks it. No open issue need name it, so the open
# issues' reads alone left it open for good. A review follow-up's body counts with its parent's lines, from <the parents'
# lines> (queuedparents()), as testpick() reads them. Fails when the record or the card records cannot be read.
queuedfar() { # [the parents' lines json]
  local have rec
  [ -s "${TACARDS:-}" ] || return 0
  have=$(stdb ask issue cards 0) \
    && rec=$(printf '%s\n%s\n' "$(jq -c '.cards | arrays' "$TACARDS" 2>/dev/null)" "$have" | jq -Rcn --argjson cp "${1:-null}" 'input | fromjson as $r
      | ([inputs | fromjson? | objects | .card | strings] | INDEX(.)) as $have
      | $r | map(select(.card == null or $have[.card] == null) | {body: ((.body // "") + "\n"
        + (if (.label | strings) // "" | startswith("Review follow-up of ") then (($cp // {})[.parent | tostring] | strings) // "" else "" end))})' 2>/dev/null) \
    && rec=$(farstates "$rec") && jq -c '[.[].far // {}] | add // {}' <<<"$rec"
}
# The `Depends on:` lines of the parent issue of each waiting review follow-up, as testpick() reads them (parentlines(),
# lib/partwait.sh): {"<parent>": its lines, or null when they cannot be read}. A parent in <the open issues> (a json
# list, as openissues() gives it; none when left out) is read from there. Other parents use parentlines' cache. Fails when
# the record or the card records cannot be read, and (3) when a question of GitHub got no answer (parentlines()).
queuedparents() { # [the open issues json]
  local have rec
  [ -s "${TACARDS:-}" ] || { echo '{}'; return 0; }
  rec=$(jq -ce '.cards | arrays' "$TACARDS" 2>/dev/null) && have=$(stdb ask issue cards 0) && parentlines "$rec" "${1:-[]}" "$have" 2>/dev/null
}
# <folder>: queuedparents' answer kept in the GitHub folder as cardparents, and queuedfar's as cardfar, beside the
# issues. A read that fails keeps the last good file (none when no read worked yet): a failed read is no change at
# GitHub, and a file removed and written again changed the answers' sum (snapghsum(), commands/snapshot.sh), so an idle
# belt was built again (#2975). cardfar is worked from cardparents, so a failed read of the parents keeps both. With no
# record of the cards nothing runs. The open issues kept there (issues, a json list) give their parents' bodies, so an
# open parent is not asked of GitHub again. Without the list, parentlines checks its cache for each parent.
queuedfarkeep() {
  local cp open
  [ -s "${TACARDS:-}" ] || return 0
  open=$(jq -ce 'arrays' "$1/issues" 2>/dev/null) || open='[]'
  cp=$(queuedparents "$open") && printf '%s\n' "$cp" > "$1/cardparents.new" && mv -f "$1/cardparents.new" "$1/cardparents" || { rm -f "$1/cardparents.new"; return 0; }
  queuedfar "$cp" > "$1/cardfar.new" && mv -f "$1/cardfar.new" "$1/cardfar" || rm -f "$1/cardfar.new"
}
# The reasons blockedSpend sorts a blocked card by (blockcat(), jq/metrics.jq), each from where the engine writes it:
# the stopped and stuck reasons of stuckwhy() (lib/stuck.sh) less the step before them and, of the stuck one, the
# seconds that the pack sets. One that cannot be made is left out, never matched as "". The two asks askowner()
# (lib/decision.sh) refuses and the stall that session1() (lib/session.sh), reviewed() (lib/reviewretry.sh) and the judge (lib/review.sh)
# end a step with are their texts there, as no variable holds them (failclass(), lib/push.sh, reads the stall so too).
# The one source of them: snapfacts() gives them to the Python snapshot as its bwhy fact (pylib/snapshot/facts.py).
blockwhy() {
  local bst bsk
  bst=$(stuckwhy '' stopped 2>/dev/null) || bst=''; bsk=$(stuckwhy '' stuck 2>/dev/null) || bsk=''
  bsk=${bsk#: }; bsk=${bsk%%[0-9]*}
  jq -cn --arg o "$OWNSHUT" --arg g "${GONE:-}" --arg st "${bst#: }" --arg sk "$bsk" --arg a "$ASKSOWNER" --arg n "$NEEDSOWNER" --arg f "$ASKFILE" \
    '{ownshut: $o, gone: ([$g, $st, $sk] | map(select(. != ""))), stall: "stalled twice at ",
      asks: ([$a, $n, $f, "asked more than ", "but only a Claude build session can ask"] | map(select(. != "")))}'
}
# The facts pylib.snapshot is asked with, into SNAPARGS: each <key>=<value> from its one source in the shell, as
# pylib/snapshot/facts.py names them (remote, branch and owner left out: it reads them from the pack, as names() does).
# The build's pause hook goes as the fact snaphook, as the daemon's build has not this environment (snaphook(),
# lib/views.sh), and PATH as the fact path, so the CLIs the build looks for and runs are those on this PATH.
snapfacts() {
  local k cb bw rv hd cache check=null policy=null launcher dv update
  if ! p_absent "$HOST"; then
    policy=$(selfupdate_policy snapshot) || policy=null
  fi
  cache=$(_su_cache_path)
  if ! p_absent "$cache"; then
    check=$(_su_cache_read "$cache") || check='{"error":"Could not read a valid update-check.json"}'
  fi
  launcher=$(_su_launcher_json) || return 1
  dv=$(_su_default_ver)
  update=$(jq -cn --argjson policy "$policy" --argjson check "$check" --argjson launcher "$launcher" --arg dv "$dv" --arg home "${HOME%/}" '
    {policy: $policy, channel: ($check.channel // $policy.channel), checkedAt: $check.checkedAt,
      latest: $check.latest, error: $check.error,
      defaultVersion: (if $dv != "" then $dv else null end),
      launcher: ($launcher | if $home != "" and (.path | type == "string") and (.path | startswith($home + "/"))
        then .path = "~" + .path[($home | length):] else . end)}') || return 1
  hd=$(jq -ce '.heals' <<<"$MODELDEFAULTS") || return 1
  cb=$(for k in "${!CLIBIN[@]}"; do printf '%s\0%s\0' "$k" "${CLIBIN[$k]}"; done \
    | jq -Rsc 'split("\u0000")[:-1] | [range(0; length; 2) as $i | {(.[$i]): .[$i + 1]}] | add // {}') && bw=$(blockwhy) || return 1
  rv=$(reviewrules 2>/dev/null) || rv=$MAX_REVIEWS # the reviewsmax in force, as a review reads it (reviewsnow(), lib/control.sh)
  # shellcheck disable=SC2034 # read by the caller of pylib.snapshot (snappy, commands/snapshot.sh; snapfresh, tests/helpers/snapboth.sh)
  SNAPARGS=("main=$MAIN" "cards=$CARDS" "repo=$REPO" "host=$HOST" "home=$HOME" "github=${GITHUB:-}" "now=${CONVEYOR_NOW:-}"
    "machineupdate=$update"
    "tz=${TZ:-}" "notes=${SNAPNOTES:-}" "counts=${SNAPCOUNTS:-}" "versions=$VERSIONS" "shut=$SHUT" "ownshut=$OWNSHUT"
    "engshut=$ENGSHUT" "nobenefit=$NOBENEFIT" "cap0=$CAP0" "lanesmax=$LANESMAX" "maxreviews=${rv%% *}"
    "efforts=$EFFORTS" "snapkeep=$SNAPKEEP" "pushkeep=$PUSHKEEP" "flakydays=$FLAKY_DAYS" "locklimit=$LOCKLIMIT"
    "tamax=$TAMAX" "tadebugmax=$TADEBUGMAX" "tadebuglimit=$TADEBUGLIMIT" "nodeps=$NODEPS" "lanekinds=$LANEKINDS"
    "nowmax=$NOWMAX" "cardidre=$CARDIDRE" "clinames=$CLINAMES" "clibin=$cb" "clittl=$CLI_TTL"
    "limitcmd=$LIMIT_CMD" "bwhy=$bw" "claudesettings=$CLAUDE_SETTINGS" "codexhome=${CODEX_HOME:-}" "agydata=${ANTIGRAVITY_APP_DATA_DIR:-}"
    "cache=${XDG_CACHE_HOME:-}" "testpool=${CONVEYOR_TEST_POOL:-}" "benchsource=${CONVEYOR_BENCH_SOURCE:-}"
    "presets0=$PRESETS0" "presets=$PRESETS" "presettop=$PRESETTOP" "presetrules=$PRESETRULES" "suitetag=$(suitetag)"
    "snaphook=${CONVEYOR_SNAP_HOOK:-}" "path=$PATH" "quiet=${SNAPQUIET:-}"
    "nightlyoff=$NIGHTLYOFF" "releasestale=$RELEASESTALE" "healsdefault=$hd" "privshut=$PRIVSHUT"
    "movedout=$MOVEDOUT" "healsfixre=$HEALSFIXRE" "healsfixest=$HEALSFIXEST" "pushbatchwait=$PUSHBATCHWAIT"
    "pushbatchfix=$PUSHBATCHFIX")
}
# Build the whole lists on first use or when the live writer saw a change since the last history build.
historyfresh() {
  local live=${HISTORY%/*}/snapshot.live.json changed=false
  if [ -s "$live" ] && [ "$live" -nt "$HISTORY.key" ]; then
    if [ -s "$HISTORY.key" ]; then
      changed=$(jq -r --slurpfile key "$HISTORY.key" '.historySum != $key[0].ledger and .historySum != $key[0].sum' "$live") || return 1
    else
      changed=true
    fi
  fi
  if [ ! -s "$HISTORY" ] || [ "$changed" = true ]; then
    bash "$HERE/conveyor.sh" snapshot --fresh >/dev/null || return 1
  fi
}
# landeddetail <card id>[,<card id>...]: {cards}, the whole landed rows of up to 20 cards of the day, for the Board's
# Landed Today (landedBrief has the day's rows without their large fields). A card with no row is not in cards.
landeddetail() {
  local c; local -a ids
  IFS=, read -ra ids <<<"$1"
  [ "${#ids[@]}" -ge 1 ] && [ "${#ids[@]}" -le 20 ] || { echo "usage: conveyor.sh history landed <card id>[,<card id>...] (1 to 20 cards)" >&2; return 2; }
  for c in "${ids[@]}"; do
    [[ $c =~ $CARDIDRE ]] || { echo "conveyor: '$c' is not a card id" >&2; return 2; }
  done
  historyfresh || return 1
  { flock -s 7 && jq -ce '{cards: [.landed[] | select(.card | IN($ARGS.positional[]))]}' "$HISTORY" --args "${ids[@]}"
  } 7>>"$HISTORY.lock" || { echo "conveyor: $HISTORY does not read" >&2; return 1; }
}
history() {
  local version
  historyfresh || return 1
  { flock -s 7 && version=$(jq -er '.declinedRest' "$HISTORY") && [[ $version =~ ^[0-9a-f]{64}$ ]] &&
    jq -ce --slurpfile rest "$HISTORY.declined-$version" 'objects | .declinedRest = ($rest | select(length == 1) | .[0] | arrays)' "$HISTORY"
  } 7>>"$HISTORY.lock" || { echo "conveyor: $HISTORY or its declined list does not read" >&2; return 1; }
}

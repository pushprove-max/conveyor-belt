#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# A part of dashboard.sh, sourced by it, never run: the data contract of data.js, the panel builder call
# (pylib.snapshot.panels, with standalone jq fallback PANELS_JQ and PANELS_HISTORY_JQ), the builds of data.js (render, publish, republish) and the Health panel's reads (work, tuning, perf).
#
# The data contract: {updatedAt, panels}. panels holds one part per panel of the page, under the panel's id, and a
# panel reads its own part and no other: {error, data}. error (a sentence) with data null means the part could not
# be read at all; a part read in part carries the reason beside the missing piece (cardsError, limitError, ...). A
# figure that was not read is null, never 0. The parts:
#   needs   autopilot from the steered record (null if absent), byRepo ({repo: {autopilot}}: each record's own), triage on each item that has it,
#           cards {waiting, blocked} (null when Conveyor did not answer; each card with its reviews, its track and
#           testSkip (as belt's),
#           where the step a blocked card stopped in is failed, with its seconds; and farDeps: each open issue's
#           dependency in another repository that could not be read, so the issue waits; and asks: each card whose build
#           session asked the owner a decision, as the snapshot's needsYou.asks, with repo; and opened: each held issue a
#           collaborator or someone outside the project opened: repo, url, issue, title, priority, by, from), tests (for each record whose whole
#           test on main fails now: the issue filed for it, the failing cases and the commits it failed between), prices
#           (for each record whose loop found models it runs or offers with no price: repo, models), decisions (null when no named ledger
#           read; decisionsError names each record whose ledger did not read, beside the decisions of those that did),
#           retrying (each landed card whose push of main failed and is tried again, not one whose issue GitHub kept open: repo, card, issue, title, url, and fix, the
#           issue of a card on the belt whose parent it is, else null), retried (the cards the live feed says
#           `retry` gave back, but those of held issues: repo, card, issue; none without a live feed), kinds (the kinds of Needs you, in order, as
#           dashboard_needs.json beside this script lists them: kind, from, title) and entries (for each kind, every record's
#           entries of it: repo, url, card, issue, title, reason, since).
#   belt    cards: every open card (but a landed card whose push failed, while Landed today shows it) with its step, the time the step began, model, its effort (null when not known), tokens and usd so far (reading
#           false and usd null before any token is read), its finished reviews, its track (the six steps Build, Review,
#           Fix, Test, Land, Push, with every recorded step as its detail), testSkip (its project's rule Skip the Test
#           step, which leaves the Test step out of the track drawn; null when not known) and its times: start (the first pick-up
#           of its work), pickedAt, priorSec and totalSec, as the snapshot gives them. No time is estimated.
#           A card that has landed stays here (landed true) until it is pushed and its issue is closed (with the rule
#           "Push when a card lands" off, the snapshot leaves an unpushed one out: Landed today shows it). cap: the card
#           cap (every project's own cap together; null when none is known), never the machine's cap: the cards counted
#           against it are the loop's own count, not the machine's. pushes (v2's Push column): a record each, repo, lastPushAt (health's: its last push | null), unpushed (board's, with sha), suite ("running", else the last run's state | null), landingPr {number, url} and checkRun {name, done, all, failed} | null. followups (v2's follow-up count): a record each, repo, cards (its queued review follow-ups with no GitHub issue: card, cardKind, held, rule, waitsFor, release) and queue (its queued and held follow-up issues: issue, followup true).
#   belt3d  the Belt 3D panel, cut from the parts above and nothing else: repos, belt (each belt card's repo, card,
#           issue, title, url, step, stepAt, landed, waitsOn, usd, turns (its live record's), its reviews (round,
#           verdict, counts) and its track's steps, at, since, tests and files, and its records' name and at, and
#           replyCheck on a fix the Done-when check on a reply started, and testSkip, as belt's), queue
#           ({next, held: the issues the
#           control record holds and those a rule or the owner's yes keeps from the pick while they wait (keptWaits),
#           each with waitsFor (what it waits on, [] for none), waiting: the snapshot's queue.waiting, which holds none
#           of them, each with waitsFor}, each issue's repo, issue, title, url; null when GitHub
#           did not list the issues), needs (every card of needs: kind waiting (its reason the visible change) or
#           blocked, with its reason, since, reviews, track, testSkip and its metrics' usd) and landed (today's: repo, card,
#           issue, title, url, step, split ({result} of the rule Split large issues, else null), time, usd, its reviews' rounds, its track, as belt's but no records, and testSkip), and deck (what the deck behind
#           the floor reads out: host, state (the machine's, as machine's), used (the belt cards holding a slot, every
#           project's) and cap (the slots in force, as machine's); the page's project filter leaves it whole, as the head).
#   The lists that grow with landed cards (landed's cards, declined's rest, metrics' cards, cost's perCard and
#   unpriced) hold the newest the snapshot keeps (conveyor/README.md, The snapshot); --history builds these four
#   parts again from every entry, for the page server's GET /history.
#   landed  cards: the cards that landed today, each with its review count, time, its start and tookSec (from the first
#           pick-up of its work to the landing, the snapshot's totalSec), usd, its reviews in order (rounds, each with judge:
#           what the judge made of it, as the snapshot gives it), its fixes (fix rounds), its track and testSkip (as belt's).
#           count: the day's landings over the records, every card of the day but a split's umbrella (their snapshots'
#           landedCount added up; cards holds only the
#           newest each snapshot keeps), null when a record has none; byRepo: each record's own, for the project filter.
#   release records: each record's repo, url (its repository's https address, else null), release (main's newest tag,
#           the commits since it, the next version, whether main holds its notes, main's head, whether it releases
#           with Conveyor), suites (its whole-suite runs) and suiteMachine (its control record's rule for where a release's suite
#           runs, null for none) and suiteMode (its rule for how that suite runs its files, serial or parallel, null for none), as the snapshot gives them.
#   declined lines: the review findings the Declined panel shows (not dismissed, not built, at most 7 days old), of every
#           record, newest first: each with repo, repoUrl (its repository's https address, else null), id, time, card, issue, url, finding, by (who declined it: code, judge
#           or owner), why, built (the issue "File as issue" filed for it, else null), dismissed ({time, by}, else null),
#           round and findings (the review the judge declined it in and that review's findings as the judge numbered
#           them, [{n, finding}], else null), review (the time of the review it was declined in, else null), as the snapshot's declined gives them; rest: every other line, so, as its declinedRest gives them;
#           heals: each record's self-heals list, {repo, repoUrl, readAt (when the record's snapshot began, as the Board part's: a
#           --publish keeps the snapshot under a new updatedAt, so a batch sheet whose filing got no answer judges the list by
#           this; null from a record without it), sorted (its last sort of the queued follow-ups, or null), areas
#           ([{area, count}]), days (its rules.healsdays, or null), entries (each with repo, repoUrl, id, time, card, issue, url,
#           area, finding, why, effect, heal (its healof mark, else null), from, seen, sightings, expired (the dropped mark it had before a sighting took it
#           back to the list), file (the file its finding names, as the batch groups it; null for none), check and fix (the marks of the last
#           `heals check` and `heals fix`, else null); docs entries without the last seven), batched ({id: the batch card
#           that holds it} of each line a batch card holds, plus fixed-by-batch dropped entries), docs (its docs list, {areas, batched, entries} alike), dropped (the
#           entries that left the list, each with dropped {time, why}, expired as above, left, the time it left, and check and fix as above),
#           check and fix (the records of the last `heals check` and `heals fix`, else null) fixable ({ids, estimate} of a start of `heals fix`, else null), stepModels (the default model of each step, else null), settings (the control record's heals, else null), seats (the project's modelSettings reviewer and builder, whose models a step takes, else null) and ssot (the SSOT drift audit payload {run, coverage, open, dismissed, filed}, else null)}.
#   health  host {name, reachable, error}, records (each record's steered (the host answer's), repoUrl (its repository's https
#           address, else null), snapshotAt (when the build of its kept snapshot began, by this machine's clock: the
#           record's readAt; null from a snapshot without it), snapshotEvery (the stream's seconds to its next read, else null), snapshotFailed ({since, error} while the builds since it fail, else null), snapshotBuildP95 (health's p95 of a snapshot build's seconds, else null), loop, state (running, paused, stopped, as
#           its control record says; a loop not meant to run is off, not a fault), newest line, stuck cards, pushes,
#           fullTest (the snapshot's, as the Board part has it: Health's Push landed and Push now read it), pushing
#           ({stale} while a push is in progress, else null: a live one greys Health's Push landed and Push now),
#           cycles: the dependency cycles, flaky: the snapshot's flaky cases {case, count, issue, files, url}, null from a snapshot
#           without them, untimed: how many of the last card test runs recorded no test times, null from a snapshot
#           without it, unchecked: how many landed cards skipped a lint command for a missing tool, null likewise, report: the pack's test.report (the test runner setup found and how its times are read), null
#           likewise, timesPlan: what Record test times would do ({kind: report | wrap | card | any, ...}), null while untimed is 0 or from a snapshot without it, routes: each Claude route, subscription and proxy, with its state, null likewise, quarantined:
#           the lines of the card records set aside as not whole records {line, field, time}, null likewise,
#           unknownRecords: the card records of a field or step the engine does not know {count, newest, line}, null likewise,
#           serviceOld: the machine's Conveyor on another commit that refuses the pack {commit, refused, project}, null
#           when it reads it, or likewise, engineStopped: the engine stopped by a signal {pid, since, pids: it and each
#           stopped process under it}, null when it runs or likewise), limit (this machine's usage-limit reading: its cost, Codex and API spend figures), limits (the
#           weekly limit reading of each account the cards run on, as each record's guard reads it: limitsOf), accounts (every Claude account read here
#           and on the host, each with its own usage and what it is used for: accountsOf), stream
#           ({live, heardAt, since, error, rebuilding?}: whether Conveyor's part is the live feed's, and when the host was
#           last heard from as of the last change; the page takes how long ago from alive.js), update (--update's last word: {checkedAt, head, error, ahead (main's commits origin/main lacks, else null), moved:
#           {from, to, at, restart, restartFailed?} | null, install? (the plugin's install an installed Board runs from:
#           board_install; head, error, ahead and moved are then null)}; null before its first run, or when its install
#           is not this Board's).
#   lanes   records: for each record of the host file, its repo, fast (branch, commits ahead of main, landing: the
#           card of that record that lands them) and research (branch, run); a lane the record does not name is null.
#   cost    todayUsd, weekUsd, perLandedUsd (the priced steps' dollars), todayLeftOut, weekLeftOut, perLandedLeftOut (the
#           steps each leaves out for having no price), todayEstimate, weekEstimate, perLandedEstimate (the priced steps of
#           each priced as an estimate), unpriced (those of the 7 days, each with why), landedAfter,
#           unpricedSteps, cards (today's, each with its usd, todayEstimate and weekEstimate; a restarted card's row with runs, its dollars every run's),
#           picks (the rule Pick settings' cards by group and builder choice, each row with its repo), replays (each
#           record's repoUrl, last judge replay study and judge settings, of an engine that runs the study), sessions
#           (every session on this machine: todayUsd, weekUsd, at list prices).
#   board   the Board, of the record on host.json's main (repo null when none is), with repos (every record's repo, in
#           host.json's order) and others ({repo: the same part, of that record} for every other record): repoUrl (its
#           repository's address, for the file links of a held card's title; null when not known), state (running, paused,
#           stopped, paused by guard, paused by daily limit, control record unreadable), reason (why it picks nothing; null when
#           health gives none), runState (the state health gives the control record with mode run; null when not
#           given), nowMax (the most Start now cards that run beyond the cap: health's nowMax; null when not given),
#           todayUsd (the snapshot's cost.today: the paused-by-daily-limit line's spend; null when
#           it has none), todayEstimate (how many of today's steps it prices as an estimate; null when not given), loop, commit (the Conveyor commit the running loop started on, else null), control (the control record), cap (in force), guard ({at, reading, readAt,
#           missing, said}), modelSettings (the build and review models: the snapshot's, null from one without them), areaPrefix, limit
#           ({pct, from: loop (the guard's reading) or dashboard (this machine's reading)} | null), and the columns:
#           held, queue (pick order), skipped and waits (the issues that wait on an open issue they depend on,
#           with waitsFor; each null, with issuesError, when GitHub did not list the issues), cards (the snapshot's
#           queue.cards, the waiting cards with no GitHub issue: the Held column shows the held ones; null when their
#           record was not read), laneBusy (the snapshot's queue.laneBusy, the kinds whose lanes all hold a card: the
#           Queue tags their rows; [] from a snapshot without it), awaitingDeploy (the open issues labelled awaiting-deploy: built, waiting for the
#           owner's PROD deploy, each with issue, title and since; the Queue column shows them in a group of their own; null when GitHub did not list the issues), building and review (each
#           card with stays: Stop now leaves it running, so it is not counted as requeued, and beyond: why it took a
#           slot beyond the cap, else null; a building card also files and tests, a running test run's progress as its
#           track has it), waiting
#           and blocked (Needs you; a blocked card with its track and reviews), landed (today: the newest the snapshot
#           keeps, each with its start and tookSec as landed's; today is {landed, usd}, every card of the day counted and its usd added up, null when one has none), each card with doneWhen (its last Done-when check, {items, met,
#           failed}, or null), split (what the rule Split large issues made of its issue, {result, slices, filed}, or
#           null), seats (the seats the rule Pick settings gave it, the pick's asked with its mode and run, the seats the card runs on that the rule set, or null) and stalls (how many times a step of it made no progress and was ended; 0 for none), and open (every open issue, as the snapshot's open: count,
#           split {queued, you, labelOrRule, landed, landedOpen, belt}, held, each with its reasons, and issues, every open issue with its
#           labels, dependsOn (the numbers its Depends on: lines name) and countIn (the count of split it is in); null when GitHub did not list them, and
#           umbrellas, each open parent with its parts, done of all, those in flight and the closed ones),
#           unpushed (the landed cards whose commits origin lacks, oldest first, each with sha and since; null from a snapshot
#           without them), fullTest (the snapshot's: command, why, running, last, runs; null from a snapshot without it),
#           releaseRun (the snapshot's suite of kind release: its run in progress, and its suite and red files for a snapshot or line from before fullTest.runs' red; null with none) and landingPr (health's: the open pull request of Land as pr, {number, url, cards, merge}, for Merge; null with none),
#           pushing and pushLast (health's: the push in progress and the last push that ended; null with none),
#           for Push landed and Run full test suite, and readAt (as the Rules part's: when the record's snapshot began).
#           checkRuns: each record's check run (its snapshot's checkRun, conveyor.sh checkrun(), with its repo), of
#           every record, steered or not, whose pack names checks.progress and has one to show (repo null too: no
#           record steered); no field when none
#           names it.
#   rules   the Rules tab, of the same record (repo null when none is; repos and others as the Board's): repoUrl (its
#           GitHub address, null when it is none), host (the build machine's name, null when the host file names none),
#           state, control, cap, guard,
#           modelSettings and limit (as the Board's), researchReports (the research lane's reports, for Start plan; null from a snapshot without them), areaPrefix (the pack's; null from a snapshot without
#           one), packPrMerge (the pack's push.prMerge, Merge PR while the record's prMerge is null; null from a snapshot
#           without it), packLandAs (the pack's push.landAs, Land as while the record's landAs is null; null from a snapshot
#           without it), packPick (the models Pick settings may give each seat, each with its effort range, and the
#           efforts each program takes; null from a snapshot without it), packSplit (the four limits of Split large
#           issues in force, each {n, from, default}; null from a snapshot without it), healsModels (the default model of each Self-heals step, selfheals.stepModels; null from a snapshot without it), presets (the machine's Rules presets and
#           this record's preset in force, as `conveyor.sh preset list` gives them; null from a snapshot without them), suiteDefaults (the suite-machine defaults from control-defaults.json, {size, idleStop, dir}; falls back to this Board's control-defaults.json on a snapshot without them), held, queue (each with its areas), skipped and waits (the snapshot's queue.waiting and, after it,
#           the held, skipped or yes-gated issues that wait too (keptWaits), each with waitsFor; each null,
#           with issuesError, when GitHub did not list the issues), cards (the snapshot's queue.cards, the waiting cards
#           with no GitHub issue; null when their record was not read), red (the snapshot's queue.red: the main-red fix
#           cards the pick would start; [] from a snapshot without it), lanesHeld (the lanes the cards on the belt hold,
#           1 for Card 1; a card that lands keeps its lane), building (how many cards on the belt count against the
#           card cap: counted, so not a card that is actively landing without waiting), onBelt
#           (their issues), beltSteps (every card on the belt, landed ones too: issue, step, landed; the waiting list
#           says where each issue a card waits on is), splitting (the issues on the belt whose card has filed the slices
#           of a split, as GitHub issues or as cards: their hold is the split's from then on), blocked (the blocked cards), forecast
#           (the snapshot's: cards, usd, perCard {usd, pct}, guard, reading, pausesAt; null from a snapshot without one;
#           no time), prices (the snapshot's: the built-in model prices, the pack's prices, added models and aliases,
#           each model's display name and the model IDs seen in 30 days, for Model prices and the Board's model names,
#           with missing: the models Needs you counts as having no price, needsYou.prices; null
#           from a snapshot without them), standing (the snapshot's: the pack's auto.standing, the standing kinds
#           of routine yes that are on; null from a snapshot without it), pushCheck (the snapshot's: the pack's
#           push.check, true or false; null from a snapshot without it), lintCommands (the snapshot's: the pack's
#           lint commands, each {run, files}; null from a snapshot without them), serena (the snapshot's: the serena
#           on the build machine, {installed, path, version}; null from a snapshot without it), open (as the Board's: every held issue
#           with its labels and reasons, and every open issue) and readAt (when the build of the record's snapshot
#           began: by this machine's clock from the live feed, else the host's snapshotAt less the host's clock lead (an
#           ssh read, dashboard.sh's conveyor()); older than updatedAt when
#           the snapshot is; null from a snapshot that does not say).
#   tests   the Tests page, of the same record (repo null when none is; repos and others as the Board's): repoUrl (its
#           repository's https address, else null), tests (the snapshot's: each test file's figures, each of its runs with its card's issue and url, each issue the Board
#           filed for it ($TAFILED) with its url, state (closed for an open one the snapshot's open issues lack), landed commit, fix and the proof's before and after CPU s, the pack's test
#           settings and the test steps' totals; null from a snapshot without it), and, for the page's actions, testActions (the snapshot's limit,
#           actions, each with its text, allowed, the pack's models by CLI, and debug, the limits of a debug run), control (the snapshot's control record: its tests is the Tests model), clis
#           (the CLIs installed on the host, as the judge's role offers them), flaky (the snapshot's flaky cases),
#           testMap (the snapshot's: the Test map part, conveyor/lib/testmap.sh mapboard()) and healsBatched (the self-heal ids
#           held or fixed by batch cards, from selfheals.batched, docs.batched and fixed-batch dropped entries); each null from a snapshot
#           without it.
#   bench   the Benchmarks tab: each record's (repo null when none is steered; repos and others as the Tests part's)
#           bench (the snapshot's: the run in progress, the SWE-bench runs' board.json, conveyor/bench/swe.sh
#           swe_board(), and the versions now, swe_versionsnow()), drift (the snapshot's: the latest drift watch, conveyor/bench/drift.sh)
#           and guard (its control record's weekly-limit guard: a change reads the runs again);
#           each null from a snapshot without it. The runs and their results are read when shown (--bench).
#   metrics records (each record's measured totals, today and week, guardWindows, reviewerRates (the snapshot's: what the judge did
#           with each reviewer model's findings in 30 days; null from a snapshot without it), and toReset: its cards and dollars to the limit's
#           reset at its 24-hour rates), limitProjection (limproj(): {ptsPerHour, projectedPct, hoursToReset}, over
#           every record), limitHistory (the limit's readings since its last reset; null with no limit) and cards (each card of the 7 days with
#           its metrics: step timeline, seconds, tokens, dollars, findings; null from a snapshot without them), steps
#           (each card's steps of the last 25 h, uncut: the snapshot's metrics.steps, with its repo and url), and
#           compare (the 7 days side by side, {projects: a row a project, naming its repo; machine: the machine's}:
#           landed, blocked, firstGo, leadSec (the median seconds from an issue's opening to its landing), usd,
#           perLandedUsd, runHours, cardsPerRunH and usdPerRunH; a figure not measured is null).
#   machine the machine's one Conveyor, over every project: host, state (paused: the host file's mode; running: a
#           project's loop runs; stopped: none does; not read: the host's host file does not read), cap (the slots
#           in force: every project's own cap together, no more than the machine cap), used (the cards holding a slot now, every project's together),
#           todayUsd and todayLeftOut (as cost's), todayExact (each project's cost.todayExact whose snapshot is of
#           today: the dollars of today's steps priced exactly, the ones the daily limits count; null when one has none), repos, projects (each project on its own: repo, state, reason, loop,
#           mode (its control record's), cap (its own, in force), guard (its control record's weekly-limit guard) and used (its cards counted against its own cap, as belt's: loop.json's count while it is behind), needs (its cards
#           blocked or waiting for the owner's yes or a decision, its issues waiting for that yes before their build, and its open decisions, each {repo, decision: its id, title: the question}), belt,
#           queue (pick order), held, waiting (its issues waiting on an open dependency, the snapshot's queue.waiting; null when the snapshot does not list them), order (the issues its record pins),
#           rules, models ({builder, reviewer}: model and effort in force; judge: {on: false}, or {on: true, model, effort} in force, null when its record does not read), landedToday, todayUsd,
#           todayLeftOut) and foremen (as foremen() gives them, with lastNoteAt and the notes of fmlive, and foremenError).
#   A card's usd in belt, belt3d and board has estimate beside it (true when one of its steps is priced as an
#   estimate), as does board's today; machine's todayUsd has todayEstimate and metrics' compare usd has usdEstimate
#   (how many of the priced steps are estimates). The page marks such a figure as an estimate.
#   belt, belt3d and cost's cards also carry byRepo ({repo: the fields that are one project's}: belt's cap and building,
#   belt3d's queue while the queue of all is unknown,
#   cost's figures), which the
#   page shows in their place when it is filtered to one project.
# The Foreman's watchers read panels.health.data.limit from the same file (each Foreman reads its own projects'
# decisions from their ledgers, not panels.needs).

# Shared jq helpers and the four historical panels (landed, metrics, cost, declined), used by both PANELS_HISTORY_JQ
# (--history) and PANELS_JQ (full builds) so their shapes and figures never diverge.
# healof: the one definition of a self-heals entry's way of healing (HEALOFJQ, conveyor/lib/heals.sh), read straight
# from its source so a kept pre-update snapshot without heal gets the same kind the next snapshot gives.
# panels_jq_init reads HEALOFJQ and joins PANELS_HISTORY_JQ and PANELS_JQ lazily for render, republish and history so
# non-panel subcommands skip the awk read and the program joins.
HEALOFJQ='' PANELS_HISTORY_JQ='' PANELS_JQ=''
_PANELS_HISTORY_DEFS_JQ='
  def total: if length == 0 then 0 elif any(. == null) then null else add * 10000 | round / 10000 end;
  # A project'"'"'s GOs of first reviews, whole: its cost.firstGoCount, or from an older snapshot its share (to 3 places) of firstGoOf rounded whole (0.14 of 559 is 78); null with none.
  def gocount: if (.firstGoOf | type) == "number" and .firstGoOf > 0 and (.firstGo | type) == "number" then (.firstGoCount | numbers) // (.firstGo * .firstGoOf | round) else null end;
  # The dollars per landed card of the records read: each project'"'"'s cost.perLanded weighed by its landed cards (landedAfter), to 4 places; null with none, or a project with landings and no figure. perlandedest: how many priced steps of that figure are estimates, of the projects its average holds alone (Cost and Metrics alike).
  def perlanded: [.[] | {n: (.snap.cost.landedAfter | add), usd: .snap.cost.perLanded} | select(.n > 0)] | if length == 0 or any(.usd == null) then null else (map(.usd * .n) | add) / (map(.n) | add) * 10000 | round / 10000 end;
  def perlandedest: [.[].snap.cost | select((.landedAfter | add) > 0) | .perLandedEstimate | numbers] | add // 0;
  def link($r): if $r.repoUrl != null and (.issue | type) == "number" and .issue > 0 then "\($r.repoUrl)/issues/\(.issue)" else null end;
  # repoUrl too: a card with no GitHub issue (a main-red fix, a Tests page card) has no url to take the repository
  # from, and its review'"'"'s file paths link to their lines in it (the page'"'"'s repoOf).
  def tag($r): . + {repo: $r.repo, repoUrl: ($r.repoUrl // null), url: link($r)};
  # A card whose track the page draws carries the rule Skip the Test step of its own project (the snapshot'"'"'s
  # testSkip): true, false, or null when the snapshot does not say (from an older engine).
  def skips($r): . + {testSkip: ($r.snap.testSkip | if type == "boolean" then . else null end)};
  # From the first pick-up of the work of the card to its landing: totalSec of the snapshot, else the time in its card id.
  def took: (.totalSec | numbers) // (try ((.card | capture("^c(?<d>[0-9]{8}T[0-9]{6})-").d | strptime("%Y%m%dT%H%M%S") | mktime) as $s
    | ((.time | fromdate) - $s) | select(. >= 0)) catch null) // null;
  # The weekly limit at its reset, at the pace of the last 24 hours (the limit is the machine one, so every record
  # counts): ptsPerHour is the limitPts24h of every record (snapshot metrics.projection) over the hours of the 24 to
  # $nowt in which a bucket of any record (metrics.rates.h24) is a running hour, each hour counted once; every hour
  # ahead counts as a running hour. hoursToReset is the hours from $nowt to the limit resetsAt, and projectedPct the
  # usedPct plus ptsPerHour times hoursToReset, 100 at most. Each is null when the usedPct is null or no hour ran.
  def limproj($R; $l; $nowt):
    ([$R // [] | .[] | .snap.metrics.rates.h24.buckets? | arrays | .[] | objects | select((.runningHours | numbers) > 0)
      | .start | strings | fromdate? | select(. > $nowt - 86400 and . <= $nowt)] | unique | length) as $rh
    | (($l | objects | .usedPct | numbers) // null) as $u
    | (($l | objects | .resetsAt | strings | fromdate?) // null) as $at
    | if $u == null or $rh == 0 then {ptsPerHour: null, projectedPct: null, hoursToReset: null}
      else ([$R[] | .snap.metrics.projection.limitPts24h? | numbers] | add // 0) / $rh as $p
        | (if $at == null then null else [($at - $nowt) / 3600, 0] | max end) as $h
        | {ptsPerHour: ($p * 10000 | round / 10000), projectedPct: (if $h == null then null else [$u + $p * $h, 100] | min | . * 10 | round / 10 end),
           hoursToReset: (if $h == null then null else $h * 1000 | round / 1000 end)} end;
  # sliced: the card has filed the slices of its split, as GitHub issues (split.filed) or as cards with no GitHub
  # issue (split.cards, with filed []), as halt() and Landed today read them.
  def sliced: any(.split | objects | (.filed, .cards); type == "array" and length > 0);
  def landed_cards($R): $R // [] | map(. as $r | .snap.landed[] | tag($r) | skips($r) | . + {tookSec: took, sliced: sliced}) | sort_by(.time) | reverse;
  def panel_landed($R; $cerr; $landed): if $R == null then {error: $cerr, data: null} else {error: null, data: {day: $R[0].snap.day, cards: $landed,
    count: ([$R[].snap.landedCount] | if all(.[]; type == "number") then add // 0 else null end), byRepo: ($R | map({key: .repo, value: {count: (.snap.landedCount | numbers // null)}}) | from_entries)}} end;
  # Declined: the declined list of every record (lines: the declined of its snapshot; rest: its declinedRest; none from an
  # older snapshot), newest first; review: the time of the review a line was declined in (its Reviewed lines fold).
  def panel_declined($R; $cerr): if $R == null then {error: $cerr, data: null} else {error: null, data: ({lines: "declined", rest: "declinedRest"} | map_values(. as $k
       | $R | map(. as $r | .snap[$k] | arrays | .[] | objects | tag($r)
       | {repo, repoUrl: ($r.repoUrl // null), id, time, card, issue, name: (.name // null), url, finding, by, why, built: (.built // null), dismissed: (.dismissed // null), round: (.round // null), findings: (.findings // null), review: (.review | strings // null)}) | sort_by(.time) | reverse))
       # heals: the self-heals list of each record that has one (the snapshot'"'"'s selfheals), its entries tagged; live and docs entries fill heal via healof (HEALOFJQ).
       # days: the rules.healsdays of the record, the days an entry stays unseen before it leaves the list (null when it has none).
       # dropped: the entries that left the list (its dropped record), each with its issue link (url) and left, the time it left.
       # droppedTotal: the count of dropped entries before capping (null on an older snapshot or a malformed value).
       + {heals: [$R[] | . as $r | .snap.selfheals | objects | {repo: $r.repo, repoUrl: ($r.repoUrl // null), readAt: ($r.readAt // null), sorted: (.sorted // null), areas: (.areas // []),
           days: ($r.snap.control.rules.healsdays // null), check: (.check // null), fix: (.fix // null), fixable: (.fixable // null), stepModels: (.stepModels // null), settings: ($r.snap.control.heals // null), seats: (($r.snap.modelSettings | objects | {reviewer, builder}) // null), ssot: (.ssot // null),
           entries: [.entries[]? | objects | tag($r) | {repo, repoUrl, id, time, card, issue, url, area: (.area // null), finding, why, effect: (.effect // null), heal: healof,
             from: (.from // null), seen: (.seen // null), sightings: (.sightings // null), expired: (.expired // null), file: (.file // null), check: (.check // null), fix: (.fix // null)}],
           batched: (.batched | objects // {}),
           docs: (.docs | objects | {areas: (.areas // []), batched: (.batched | objects // {}), entries:[.entries[]? | objects | tag($r) | {repo, repoUrl, id, time, card, issue, url, area: (.area // null), finding, why, effect: (.effect // null), heal: healof}]}) // {areas: [], batched: {}, entries: []},
           dropped: [.dropped[]? | objects | tag($r) | {repo, repoUrl, id, time, card, issue, url, area: (.area // null), finding, why, effect: (.effect // null), dropped: (.dropped // null), expired: (.expired // null), left: ((.dropped | objects | .time) // null), seen: (.seen // null), check: (.check // null), fix: (.fix // null)}],
           droppedTotal: (.droppedTotal | if type == "number" and . >= 0 and . == floor then . else null end)}]}} end;
  def panel_cost($R; $cerr; $lim): if $R == null and $lim.limit == null then {error: "Nothing could be read. Cards: \($cerr). Usage: \($lim.error).", data: null}
     else {error: null, data: {
       cards: (if $R == null then null else
         {day: $R[0].snap.day, todayUsd: ([$R[].snap.cost.today] | total), weekUsd: ([$R[].snap.cost.week] | total),
          landedAfter: ([$R[].snap.cost.landedAfter | to_entries[]] | group_by(.key) | map({key: .[0].key, value: (map(.value) | add)}) | from_entries),
          perLandedUsd: ($R | perlanded),
          # firstGoCount: every project'"'"'s GOs of first reviews (gocount) added, the count the page'"'"'s percent is of, as a share to 3 places is not exact (125 of 1004 is 0.125); firstGo: their share of all reviewed landings, to 3 places; null with none.
          firstGoCount: ([$R[].snap.cost | gocount | numbers] | if length == 0 then null else add end), firstGo: ([$R[].snap.cost | select(gocount != null)] | if length == 0 then null else (map(gocount) | add) / (map(.firstGoOf) | add) * 1000 | round / 1000 end),
          firstGoOf: ([$R[].snap.cost.firstGoOf | numbers] | add // 0),
          unpricedSteps: ([$R[].snap.cost.unpricedSteps] | add),
          # The figures above are the dollars of the priced steps: how many steps each leaves out, and which and why
          # (null from a snapshot from before it said so: there a figure with an unpriced step is null instead).
          todayLeftOut: ([$R[].snap.cost.todayLeftOut | numbers] | add // 0), weekLeftOut: ([$R[].snap.cost.weekLeftOut | numbers] | add // 0),
          perLandedLeftOut: ([$R[].snap.cost.perLandedLeftOut | numbers] | add // 0),
          # How many of the priced steps of each figure are priced as an estimate: the figure is then shown as one.
          todayEstimate: ([$R[].snap.cost.todayEstimate | numbers] | add // 0), weekEstimate: ([$R[].snap.cost.weekEstimate | numbers] | add // 0),
          perLandedEstimate: ($R | perlandedest),
          # The figures of each project on its own, shown in place of the sums when the page is filtered to one project.
          byRepo: ($R | map({key: .repo, value: (.snap.cost | {todayUsd: .today, weekUsd: .week, perLandedUsd: .perLanded, landedAfter, firstGo: (.firstGo | numbers // null), firstGoCount: gocount, firstGoOf: (.firstGoOf | numbers // 0), unpricedSteps,
            todayLeftOut: (.todayLeftOut | numbers // 0), weekLeftOut: (.weekLeftOut | numbers // 0), perLandedLeftOut: (.perLandedLeftOut | numbers // 0),
            todayEstimate: (.todayEstimate | numbers // 0), weekEstimate: (.weekEstimate | numbers // 0), perLandedEstimate: (.perLandedEstimate | numbers // 0)})}) | from_entries),
          unpriced: (if any($R[]; .snap.cost.unpriced | type != "array") then null
            else [$R[] as $r | $r.snap.cost.unpriced[] | tag($r) | {repo, card, issue, url, step, time, why} + (if .name then {name} else {} end)] end),
          # Every card with a step in the 7 days, the rows of each record in its own order (the one worked on last
          # first); null when the snapshot of a record is from before it carried the rows.
          perCard: (if any($R[]; .snap.cost.cards | type != "array") then null
            else [$R[] as $r | $r.snap.cost.cards[] | tag($r) | {repo, card, issue, title, url, state, runs, todayUsd: .today, weekUsd: .week,
              todayEstimate: (.todayEstimate | numbers // 0), weekEstimate: (.weekEstimate | numbers // 0)} + (if .name then {name} else {} end)] end),
          # The cards of the rule Pick settings by group and builder choice, the rows of each record with its repo; null when the
          # snapshot of a record is from before it carried them.
          picks: (if any($R[]; .snap.cost.picks | type != "array") then null else [$R[] as $r | $r.snap.cost.picks[] | {repo: $r.repo} + .] end),
          # Each record whose engine runs the judge replay study: its repoUrl, its last replay (null when none ran; each finding
          # where the two differ with its issue url, link) and its judge settings, whose models the replay can be asked on.
          replays: [$R[] as $r | select($r.snap.cost | has("replay")) | {repo: $r.repo, repoUrl: ($r.repoUrl // null), last: ($r.snap.cost.replay | if type == "object" and (.differ | type) == "array" then .differ |= map(if type == "object" then . + {url: link($r)} else . end) else . end), judge: ($r.snap.modelSettings.judge // null)}]} end),
       cardsError: $cerr,
       sessions: (if $lim.limit == null then null else {todayUsd: $lim.limit.today.spentUsd, todayComplete: ($lim.limit.today.complete // false), weekUsd: ($lim.limit.cost.week // null)} end),
       sessionsError: $lim.error}} end;
  # What Conveyor measured: the totals of each record for today, the 7 days and the 7 before them, each of the 7
  # days and the slots of today by hour, and every card of the 7 days with its own measurements; cards null when the
  # snapshot of a record is from before it carried them (and prev, days and slots null from one before those).
  # rates and projection: the sums by running hour of the snapshot (metrics.rates, metrics.projection), for the
  # sections of the panel; null from a snapshot from before them.
  # toReset: the cards and dollars of each record to the limit reset, at its h24 rates (null where one is null).
  def panel_metrics($R; $cerr; $lim; $at): if $R == null then {error: $cerr, data: null} else limproj($R; $lim.limit; $at | fromdate) as $lp | {error: null, data: {
       records: [$R[] | {repo, today: (.snap.metrics.today // null), week: (.snap.metrics.week // null), prev: (.snap.metrics.prev // null),
         days: (.snap.metrics.days // null), slots: (.snap.metrics.slots // null), reviewerRates: (.snap.reviewerRates | arrays // null),
         guardWindows: ((.snap.metrics.guardWindows | arrays) // []),
         rates: (.snap.metrics.rates | objects // null), projection: (.snap.metrics.projection | objects // null),
         toReset: ((.snap.metrics.rates.h24? // null) as $h | (($h | objects | .cardsPerHour | numbers) // null) as $c
           | (($h | objects | .usdPerHour | numbers) // null) as $d
           | {cards: (if $lp.hoursToReset == null or $c == null then null else $c * $lp.hoursToReset | . * 100 | round / 100 end),
              usd: (if $lp.hoursToReset == null or $d == null then null else $d * $lp.hoursToReset | . * 100 | round / 100 end)})}],
       # limitHistory: none from a limit part read before its reset passed (a --publish before the next cycle reuses it): its readings are the week before.
       limitProjection: $lp, limitHistory: (($lim.limit | objects | if (.resetsAt | strings | fromdate? // null) as $r | $r != null and $r <= ($at | fromdate) then [] else .history | arrays end) // null),
       cards: (if any($R[]; .snap.metrics.cards | type != "array") then null
         else [$R[] as $r | $r.snap.metrics.cards[] | tag($r) | {repo, card, issue, title, url, state, at, metrics} + (if .name then {name} else {} end)] end),
       # The steps of the last 25 h of every card, past the newest cards above (snapshot metrics.steps), for the cache-write alert.
       steps: [$R[] as $r | $r.snap.metrics.steps // [] | .[] | objects | tag($r) | {repo, card, issue, steps} + (if .name then {name} else {} end)],
       # The 7 days side by side: each project (projects, each naming its repo) and the machine. The time to land of the machine is the median over the landed cards of every project (an issue
       # already fixed, closed, is landed too, as in the median of each project; one closed while blocked has no time to land), never a mean of their medians; null when a record gave no cards.
       # usd is the dollars of the priced steps, usdLeftOut the steps it leaves out (weekLeftOut of cost). blocked and firstGo (the share of first reviews passed) are those of metrics.week, runHours, cardsPerRunH and usdPerRunH those of metrics.rates.d7,
       # perLandedUsd that of Cost (cost.perLanded; perlanded for the machine), and perLandedEstimate its steps priced as an estimate (of the landed cards alone, not the week of usdEstimate). The machine adds blocked and running hours, takes firstGo from every week'"'"'s firstReviewGo of firstReviewOf added (the cards of each project'"'"'s own share; one project'"'"'s own share where a snapshot kept from before the counts has none), and its rates from the sums, never a mean; each null where a project gave none.
       compare: (def d7: (.snap.metrics.rates | objects | .d7 | objects) // {}; def sum: if length == 0 or any(type != "number") then null else add end; def per($u; $n; $p): if ($u | type) == "number" and ($n | type) == "number" and $n > 0 then $u / $n * $p | round / $p else null end;
         {projects: [$R[] | .snap.metrics.week as $w | d7 as $h | {repo, landed: ($w.landed // null), blocked: ($w.blocked | numbers // null), firstGo: ($w.firstReviewPass | numbers // null), leadSec: ($w.leadSec.p50 // null), usd: .snap.cost.week,
           usdLeftOut: (.snap.cost.weekLeftOut | numbers // 0), usdEstimate: (.snap.cost.weekEstimate | numbers // 0), runHours: ($h.runningHours | numbers // null), cardsPerRunH: ($h.cardsPerHour | numbers // null), usdPerRunH: ($h.usdPerHour | numbers // null), perLandedUsd: (.snap.cost.perLanded | numbers // null), perLandedEstimate: (.snap.cost.perLandedEstimate | numbers // 0)}],
         machine: ({landed: ([$R[].snap.metrics.week.landed] | if any(. == null) then null else add end), blocked: ([$R[].snap.metrics.week.blocked] | sum), runHours: ([$R[] | d7.runningHours] | sum),
             firstGo: (per([$R[].snap.metrics.week.firstReviewGo] | sum; [$R[].snap.metrics.week.firstReviewOf] | sum; 1000)
               // ([$R[].snap.metrics.week.firstReviewPass | numbers] | if ($R | length) == 1 and length == 1 then .[0] else null end)),
             leadSec: (if any($R[]; .snap.metrics.cards | type != "array") then null else [$R[].snap.metrics.cards[] | select(.state | IN("landed", "closed")) | .metrics.leadSec | numbers] | sort
                 | if length == 0 then null else (.[(length - 1) / 2 | floor] + .[length / 2 | floor]) / 2 | round end end), usd: ([$R[].snap.cost.week] | total), usdLeftOut: ([$R[].snap.cost.weekLeftOut | numbers] | add // 0), usdEstimate: ([$R[].snap.cost.weekEstimate | numbers] | add // 0), perLandedUsd: ($R | perlanded), perLandedEstimate: ($R | perlandedest)} | . + {cardsPerRunH: per([$R[] | d7.landed] | sum; .runHours; 1000), usdPerRunH: per([$R[] | d7.usd] | sum; .runHours; 10000)})})}} end;
'
# The four historical panels alone, for --history: reads only $conv and $lim and skips the other 11 panels.
_PANELS_HISTORY_JQ='
  $conv.records as $R | $conv.error as $cerr
  | landed_cards($R) as $landed
  | {landed: panel_landed($R; $cerr; $landed),
     metrics: panel_metrics($R; $cerr; $lim; $at),
     cost: panel_cost($R; $cerr; $lim),
     declined: panel_declined($R; $cerr)}'

# The page's parts from the five reads. One jq program, so every panel's part is cut from the same answers.
_PANELS_JQ='
  def few($r): map(tag($r) | {repo, card, issue, title, url} + .);
  # A card the live feed says its host gave back (retried) has no Foreman note: the retry ended it before the next snapshot comes.
  def given($r): .card | IN($r.retried | arrays | .[] | objects | .card);
  # The state of the machine of the records (the record list): not read (its host file does not read), paused (the
  # host file says so), running (a loop of one of them runs), else stopped.
  def mstate: ([.[].snap.health.machine | objects][0] // null) as $m
    | if $m.unread == true then "not read" elif $m.paused == true then "paused" elif any(.[]; .snap.health.loop == true) then "running" else "stopped" end;
  # The slots in force of the records (the record list), the cap of the machine bar and of Belt 3D'"'"'s deck (issue 413:
  # each part gave its own; the Belt part counts against cardcap): every project'"'"'s own cap together, and no more than the machine cap
  # where the host file sets one; null when neither is known.
  # cardcap is the sum of the own caps of the projects alone: the card cap, which the Belt part counts against.
  def cardcap: [.[].snap.health.builderCap | numbers] | if length == 0 then null else add end;
  def slots: cardcap as $sum
    | ([.[].snap.health.machine | objects][0].cap | numbers) // null
    | if . == null then $sum elif $sum == null then . else [., $sum] | min end;
  # A card of a belt that counts against the card cap: every card but one that lands (offCap, from the loop'"'"'s own
  # mark) or has landed (landed), in any step, waiting or not.
  def counted: .landed != true and .offCap != true;
  # The cards of the records (the record list) that hold no machine slot as they only wait: the count each running loop
  # leaves out of the machine'"'"'s own (health.waitingCount), together; 0 when none says. The card cap leaves none out.
  def idle: [.[].snap.health.waitingCount | numbers] | add // 0;
  # The issues of a snapshot that wait on an open issue but that something else keeps from the pick as well (held,
  # skipped by a rule, waiting for the owner'"'"'s yes), so its queue.waiting leaves them out: each open.held entry with a
  # waits reason that queue.waiting does not list, as {issue, title, waitsFor}.
  def keptWaits($s): [$s.queue.waiting | arrays | .[].issue] as $w
    | [$s.open | objects | .held | arrays | .[] | select(.issue | IN($w[]) | not)
       | (first(.reasons[]? | select(.kind == "waits")) // null) as $x | select($x != null) | {issue, title, waitsFor: ($x.waitsFor // [])}];
  # Every Claude account the Board read (limit()'"'"'s accounts), this machine'"'"'s and then the host'"'"'s, each with its own
  # figures and what it is used for: on the host, the cards of each record whose control record names it (a record
  # naming none uses the default login), and its reviews when the reviewer is Claude and the record'"'"'s reviewAccount, else
  # its account, names it, and the cards in flight that started on it before the record named another (the
  # snapshot'"'"'s inFlight; a review account one names was a Claude reviewer'"'"'s as its card started, whatever the reviewer is
  # now), so an account a running card still uses is never shown as unused; here, the folder holding the marked Foreman session'"'"'s transcript (foreman; never the
  # metadata written last) is this machine'"'"'s Foreman, and on one machine a host account too. usedFor is null when the records were not read.
  def accountsOf($R): ($lim.accounts // null) as $a | if $a == null then null else
    def row($m): {machine: $m, name, email, usedPct, fiveHourPct, resetsAt, readAt, error};
    def or_none: if length == 0 then ["not used by the Conveyor"] else . end;
    # The host file'"'"'s account names, as the Rules tab offers them (each record'"'"'s snapshot accounts).
    ([($R // [])[] | (.snap.accounts // [])[]? | strings] | unique) as $names |
    {error: $a.host.error, list: ([($a.here // [])[] | row(null) + {usedFor: (if .foreman == true then ["this machine'"'"'s Foreman"] else [] end | or_none), cards: false, others: false}]
      + [($a.host.accounts // [])[] | . as $x | row($a.host.name) + ((if $R == null then null else
          [$R[] | (.snap.control // {}) as $c | .repo as $p | (.snap.inFlight // []) as $f
            | (.snap.modelSettings.reviewer.agent == "claude") as $cl
            # A role on an API route uses no account (billed per token): only the roles on the subscription login now
            # (the record'"'"'s routes, routesnow() in conveyor/lib/control.sh) use one.
            | (.snap.health.routes.subscription.roles // ["builder", "reviewer"]) as $on
            | ($on | index("builder") != null) as $bs | ($on | index("reviewer") != null) as $rs
            # A name is a host file account (the listedAs of a row), never a display name: an unlisted folder, the
            # default login too, may be shown under the name of a listed account, and no record naming that runs on it.
            | def mine($n): if $n == null then $x.default == true else any($x.listedAs[]?; . == $n) end;
              ($bs and mine($c.account)) as $b | ($rs and $cl and mine($c.reviewAccount // $c.account)) as $r
            | (if $b then "cards of \($p): build and fix" else empty end),
              (if $r then "cards of \($p): reviews" else empty end),
              (if $bs and ($b | not) and any($f[]; mine(.account)) then "cards in flight of \($p): build and fix" else empty end),
              (if $rs and ($r | not) and any($f[]; if .reviewAccount != null then mine(.reviewAccount) else $cl and mine(.account) end) then "cards in flight of \($p): reviews" else empty end)] end) as $u
        # cards: a card of a record runs on it (null: the records were not read); others: the Rules tab can move its
        # work to another account (the default login, for one that is not it, or a host file name it is not listed as).
        # On one machine (the host named by no name: accounts()) this machine'"'"'s accounts are the host'"'"'s, and its Foreman too.
        | (if $a.host.name == null and $x.foreman == true then ["this machine'"'"'s Foreman"] else [] end) as $fm
        | {usedFor: (if $u == null then null else $fm + $u | or_none end), cards: (if $u == null then null else $u != [] end),
           others: ($x.default != true or any($names[]; . as $n | any($x.listedAs[]?; . == $n) | not))})])} end;
  # The weekly limit of each account the cards of each record run on, as the record'"'"'s guard reads it on the build
  # machine (its snapshot'"'"'s limits, with the email of that machine'"'"'s login): {repo, account (null: the default
  # login), uses, pct, readAt, email}. Never this machine'"'"'s own login, which can be another account. null when
  # the records were not read.
  def limitsOf($R): if $R == null then null else [$R[] | .repo as $p | (.snap.limits // [])[] | objects | {repo: $p, account, uses, pct, readAt, email}] end;
  # A record'"'"'s reading for its Board and Rules: the guard'"'"'s, else the highest of its accounts'"'"' (a record with no
  # guard set), never this machine'"'"'s own login.
  def limitOf($s): ([($s.limits // [])[] | objects | .pct | numbers] | max) as $m
    | if $s.health.guard.reading != null then {pct: $s.health.guard.reading, from: "loop"} elif $m != null then {pct: $m, from: "loop"} else null end;
  # Every open issue of a record (open.issues, null from a snapshot without it) beside its held ones, each linked.
  def openOf($r): $r.snap.open | if type == "object" then {count, split, held: (.held | few($r)), issues: (.issues | if . == null then null else few($r) end),
    umbrellas: (.umbrellas | if type == "array" then few($r) else null end)} else null end;
  # The Board of one record: the loop as its control record steers it, its two columns (Held and Queue), and the
  # cards building, in review, that need the owner and that landed today, whose own lines the rows of Overview show.
  # stays: Stop now leaves the card running (halt() in conveyor/lib/run.sh): it has landed, is filing its follow-ups
  # or landing, or has filed them, or has filed the slices of a split (sliced, or track.grown). A card that waits at
  # its land step (the landing turn, room under the cap, a release, its seat'"'"'s CLI) has no done.step (begun(),
  # conveyor/pylib/snapshot/snapbelt.py): halt() stops it. One that has filed the slices of a split has done.step file,
  # whatever it waits for: halt() leaves it running.
  # A card in building or review carries followup (a review follow-up, with or without a GitHub issue: the belt of
  # the snapshot), and one in building whether it landed: the Board counts the follow-up cards on the belt from them
  # (parts/board-followups.js).
  def stays: .landed == true or (.done.step | IN("file", "land"))
    or any(.track.detail[]?; .name == "follow-ups filed" and .state == "done")
    or sliced or .track.grown != null;
  def boardOf($r): $r.snap as $s | ([$s.landed[].card]) as $today
    | {repo: $r.repo, repoUrl: ($r.repoUrl // null), state: $s.health.state, reason: ($s.health.reason // null), runState: ($s.health.runState | strings // null), nowMax: ($s.health.nowMax | numbers // null), todayUsd: ($s.cost.today | numbers // null), todayEstimate: ($s.cost.todayEstimate | numbers // null), loop: $s.health.loop, commit: ($s.health.commit // null), control: $s.control, cap: $s.health.builderCap,
       guard: $s.health.guard, modelSettings: ($s.modelSettings // null), areaPrefix: ($s.areaPrefix // null), limit: limitOf($s),
       held: ($s.queue.holding | if . == null then null else few($r) end),
       queue: ($s.queue.order | if . == null then null else few($r) end),
       skipped: ($s.queue.skipped | if . == null then null else few($r) end),
       waits: ($s.queue.order | if . == null then null else $s.queue.waiting // [] | few($r) end),
       issuesError: (if $s.queue.order == null then "GitHub did not list the open issues on \($conv.host)." else null end),
       # A card that landed on an earlier day and is still on the belt (its push or the close of its issue has not
       # gone through) is in Building with its Push step: Landed today holds only the cards of this day.
       building: [$s.belt[] | select((.landed != true and .step != "review") or (.landed == true and (.card as $c | $today | index($c) | not)))
         | {card, issue, name: (.name // null), title, step, followup: (.followup == true), landed: (.landed == true), waitsOn: (.waitsOn // null), gaveWay: (.gaveWay // null), gaveWayFixing: (.gaveWayFixing == true), stepAt, pickedAt: (.pickedAt // null), files: (.track.files // null), tests: (.track.tests // null), usd, estimate: (.estimate == true), reading, atEnd: (.atEnd == true),reason: (.track.reason // null), stays: stays, doneWhen: (.doneWhen // null), split: (.split // null), seats: (.seats // null), stalls: (.stalls // 0), beyond: (.beyond // null)}] | few($r),
       review: [$s.belt[] | select(.landed != true and .step == "review") | {card, issue, name: (.name // null), title, review, of, followup: (.followup == true), gaveWay: (.gaveWay // null), gaveWayFixing: (.gaveWayFixing == true), stepAt, pickedAt: (.pickedAt // null), usd, estimate: (.estimate == true), reading, atEnd: (.atEnd == true),stays: stays, doneWhen: (.doneWhen // null), split: (.split // null), seats: (.seats // null), stalls: (.stalls // 0), beyond: (.beyond // null)}] | few($r),
       waiting: [$s.needsYou.waiting[] | {card, issue, name: (.name // null), title, sentence, since, doneWhen: (.doneWhen // null), split: (.split // null), seats: (.seats // null), stalls: (.stalls // 0)}] | few($r),
       # Its track and reviews too: the card leads with why it failed (the tests that failed, the NO-GO reviews), as in Needs you, and the note of the Foreman on it (foreman: {note, ask, since}, conveyor.sh snapshot), none on a card given back (given).
       blocked: [$s.needsYou.blocked[] | {card, issue, name: (.name // null), title, reason, tail, since,
         foreman: (if given($r) then null else .foreman // null end), track: (.track // null), reviews: (.reviews // null), doneWhen: (.doneWhen // null), split: (.split // null), seats: (.seats // null), stalls: (.stalls // 0)}] | few($r),
       landed: [$s.landed[] | {card, issue, name: (.name // null), title, step, time, start: (.start // null), tookSec: took, usd, estimate: (.estimate == true), reviews, batch: (.batch // null), doneWhen: (.doneWhen // null), split: (.split // null), sliced: sliced, seats: (.seats // null), stalls: (.stalls // 0)}] | few($r),
       today: {landed: $s.landedCount, usd: $s.landedUsd, estimate: (($s.landedEstimate // 0) > 0)}, cards: ($s.queue.cards // null), laneBusy: ($s.queue.laneBusy | arrays // []),
       awaitingDeploy: ($s.awaitingDeploy | if . == null then null else few($r) end),
       unpushed: ($s.health.unpushed // null | if . == null then null else map({card, issue, name: (.name // null), sha: (.sha // null), since}) | few($r) end), fullTest: ($s.fullTest // null),
       releaseRun: ([($s.suites // [])[]? | objects | select(.kind == "release")][0] // null), landingPr: ($s.health.landingPr // null), pushing: ($s.health.pushing // null), pushLast: ($s.health.pushLast // null),
       open: openOf($r), readAt: ($r.readAt // null)};
  # The Rules of one record: its rules and what they produce: the queue, the held and the skipped, the cards on the
  # belt (building, how many; onBelt, their issues) and the cards blocked, and the snapshot'"'"'s forecast. The page
  # computes no queue of its own. host: the build machine the record is on (the setup copies an account or a suite
  # machine only from a record on the same one). packReviews and reviewStops only when the snapshot has them (none: an older engine).
  def rulesOf($r): $r.snap as $s
    | {repo: $r.repo, repoUrl: ($r.repoUrl // null), host: ($conv.host // null), state: $s.health.state, control: $s.control, cap: $s.health.builderCap, guard: $s.health.guard,
       modelSettings: ($s.modelSettings // null), researchReports: ($s.researchReports // null), accounts: ($s.accounts // null), areaPrefix: ($s.areaPrefix // null), packLandAs: ($s.packLandAs // null), packPrMerge: ($s.packPrMerge // null), packPick: ($s.packPick // null), packSplit: ($s.packSplit // null), healsModels: ($s.selfheals.stepModels // null), presets: ($s.presets // null), suiteDefaults: ((($sd0 | objects) // {}) + ((($s.suiteDefaults | objects) // {}) | with_entries(select(.value | type == "string" and . != ""))) | if . == {} then null else . end), limit: limitOf($s),
       held: ($s.queue.holding | if . == null then null else few($r) end),
       queue: ($s.queue.order | if . == null then null else few($r) end),
       skipped: ($s.queue.skipped | if . == null then null else few($r) end),
       waits: ($s.queue.order | if . == null then null else ($s.queue.waiting // []) + keptWaits($s) | few($r) end),
       cards: ($s.queue.cards // null), red: ($s.queue.red // []),
       lanesHeld: ([$s.belt[] | select(.landed != true) | .lane | numbers] | unique),
       issuesError: (if $s.queue.order == null then "GitHub did not list the open issues on \($conv.host)." else null end),
       building: [$s.belt[] | select(counted)] | length, onBelt: [$s.belt[] | select(.landed != true) | .issue],
       beltSteps: [$s.belt[] | {issue, step, landed: (.landed == true)}],
       splitting: [$s.belt[] | select(.landed != true and sliced) | .issue],
       blocked: [$s.needsYou.blocked[] | {card, issue, name: (.name // null), title, since}] | few($r), forecast: ($s.forecast // null),
       prices: ($s.prices | if type == "object" then . + {missing: [$s.needsYou.prices.models | arrays | .[] | strings]} else null end), standing: ($s.standing // null), pushCheck: ($s.pushCheck | if type == "boolean" then . else null end), lintCommands: ($s.lintCommands | if type == "array" then . else null end), serena: ($s.serena | if type == "object" then . else null end), open: openOf($r), readAt: ($r.readAt // null)} + ($s // {} | with_entries(select(.key | IN("packReviews", "reviewStops"))));
  $conv.records as $R | $conv.error as $cerr
  | ($R // [] | map(. as $r | .snap.belt[] | tag($r) | skips($r))) as $belt
  | landed_cards($R) as $landed
  # A record whose snapshot is behind its card records (recordsNewer, with recordsNow: conveyor.sh snapshot) has its
  # cards stopped for the owner from the records now, which stay current while a new snapshot takes minutes (#1101): its
  # waiting, the cards they hold stopped for the owner'"'"'s yes, and its blocked, those they hold blocked otherwise. A card
  # of the snapshot'"'"'s waiting or blocked that the records no longer hold so is left out (a failing push, push true, is no
  # card'"'"'s block and stays), and a card stopped since is added, its title the one the records give it (recordsNow), else the snapshot'"'"'s belt, a
  # blocked one with its waitsOn (the sibling a split part is blocked on, else null: panels/needs.js offers Retry fresh only
  # then; a row with no waitsOn, as an older engine'"'"'s recordsNow gives, or one that is no string, gets none, so no Retry fresh),
  # its part when recordsNow or the snapshot'"'"'s belt or queue cards give one (parts/needs-amend.js offers Change Done-when on an ordinary split part), and
  # fromRecords true: it has no track, reviews or changed files, so the page draws it anew once a snapshot gives them.
  # $behind: each such record, {repo, at (its snapshotAt), building (loop.json'"'"'s count now; 0 once no process of the
  # loop lives, as then none builds)}.
  | def nowOf($r): [$r.snap | select(.recordsNewer == true) | .recordsNow | objects | select([.blocked, .waiting] | all(type == "array"))
      | def cards: map(objects | select(.card | type == "string")); {blocked: (.blocked | cards), waiting: (.waiting | cards)}][0];
    def partOf($r): ((.part | objects) // (.card as $k | first(($r.snap.belt | arrays // [])[], ($r.snap.queue | objects | .cards | arrays // [])[] | select(.card == $k or ((.pins | arrays // []) | index($k) != null)) | .part | objects)) // null) as $p | if $p != null then {part: $p} else {} end;
    def stopped($r): ({card, issue, name, title: ((.title | strings) // (.card as $k | first($r.snap.belt[] | select(.card == $k) | .title)) // null), since, fromRecords: true} + partOf($r)) | tag($r);
    ($R // [] | map(. as $r | nowOf($r) as $now
      | (.snap.needsYou.waiting[] | select($now == null or (.card | IN($now.waiting[].card))) | tag($r) | skips($r)),
        ($now.waiting // [] | .[] | select(.card | IN($r.snap.needsYou.waiting[].card) | not) | stopped($r) + {sentence}))) as $waiting
  | ($R // [] | map(. as $r | nowOf($r) as $now
      | (.snap.needsYou.blocked[] | select($now == null or .push == true or (.card | IN($now.blocked[].card)))
         | if .push == true and $r.snap.health.landingPr.number then .landingPr = $r.snap.health.landingPr else . end | tag($r) | skips($r)),
        ($now.blocked // [] | .[] | select(.card | IN($r.snap.needsYou.blocked[].card) | not) | stopped($r) + {reason, tail: null}
          + (if has("waitsOn") and (.waitsOn | type | IN("string", "null")) then {waitsOn} else {} end)))) as $blocked
  | [$R // [] | .[] | select(nowOf(.) != null) | {repo, at: (.snap.snapshotAt // null), building: ((.snap.recordsNow.building | numbers) // 0)}] as $behind
  # The issues waiting for the yes of the owner before their build; null when a record could not say (GitHub did not
  # list its open issues, or its snapshot is from before it said).
  | (if $R == null or any($R[]; .snap.needsYou.before | type != "array") then null
     else $R | map(. as $r | .snap.needsYou.before[] | tag($r)) end) as $before
  # The follow-ups filed held because their finding names a pipeline file, until the owner releases them.
  | ($R // [] | map(. as $r | .snap.needsYou.pipeline | arrays | .[] | tag($r))) as $pipeline
  # The dependencies in another repository that could not be read: the issue that names one waits until it reads.
  | ($R // [] | map(. as $r | .snap.needsYou.farDeps | arrays | .[] | tag($r))) as $farDeps
  # The cards whose build session asked the owner a decision, each with its question and options (needsYou.asks).
  | ($R // [] | map(. as $r | .snap.needsYou.asks | arrays | .[] | tag($r))) as $asks
  # The issues a collaborator or someone outside the project opened that the record holds (by.role, openedby in
  # lib/paths.sh; not the hold of a split): each waits for the owner to read it and queue it (a release). holds: the
  # labels that also hold it, which keep it out of the queue after the release.
  | ($R // [] | map(. as $r | .snap.open | objects | .held | arrays | .[] | objects
      | select((.by.role? // null) | IN("collaborator", "outside")) | select(any(.reasons[]?; .kind? == "you" and .split? != true))
      | tag($r) | {repo, url, issue, title, priority, by, from, holds: [.reasons[]? | select(.kind? == "label") | .label | strings]})) as $opened
  # The whole test on main of each record, while its last run fails (the mainTest of the snapshot): the issue it filed.
  | ($R // [] | map(. as $r | .snap.mainTest | objects | tag($r) | {repo, issue, url, cases, from, to, since})) as $tests
  # The commit of the plugin main a record that follows it did not take (needsYou.engine): the commit and why.
  | ($R // [] | map(. as $r | .snap.needsYou.engine | objects | tag($r) | {repo, triage, commit, reason, since})) as $engines
  # The last run of the test rules of a record, when it matched more files than the cap of one day and so filed none (needsYou.testRules).
  | ($R // [] | map(. as $r | .snap.needsYou.testRules | objects | tag($r) | {repo, triage, time, matched, cap})) as $testRules
  # The models the loop of a record runs or offers with no price (needsYou.prices), which Model prices lists.
  | ($R // [] | map(. as $r | .snap.needsYou.prices | objects | select(.models | arrays | length > 0) | tag($r) | {repo, triage, models})) as $prices
  # Each kind of the queued cards of a record that no lane takes (queue.unserved, lib/snapshot.sh), with its count.
  | ($R // [] | map(. as $r | .snap.queue.unserved | arrays | .[] | objects | select((.kind | strings) and (.count | numbers) > 0) | tag($r) | {repo, kind, count})) as $unserved
  # The card that lands the Fast lane of a record (conveyor.sh land-branch), one of the cards of that record: a branch named as a card id of the record
  # (c<time>-<project>-<issue>) is a card of that issue, and any other branch, a number in its name or not, is a card of issue 0 titled with the first commit of the branch. The landed list
  # holds only the cards of today, so a card that landed on an earlier day is found in the branches of the snapshot (the
  # newest land-branch cards that landed, on any day, and the newest that landed the change of each lane): the lane says it landed, with no time of day, for as long as it is
  # left as it was. A snapshot from before it carried branches has the cost rows, which end after 7 days.
  | def landing($l; $repo): if $R == null then null elif ($l.present | not) or ($l.ahead // 0) == 0 then {state: "none"} else
        (($l.branch // "") | (capture("^c[0-9]{8}T[0-9]{6}-\($repo | gsub("[^A-Za-z0-9]"; "-"))-(?<n>[1-9][0-9]{0,8})$").n | tonumber) // 0) as $n
        | def mine: select(.issue == $n and ($n != 0 or .title == $l.first));
          def own: select(.repo == $repo);
          ([$belt[] | own | mine | select(.landed != true) | {state: "belt", card, step, review, of, since: .stepAt}]
           + [$waiting[] | own | mine | {state: "waiting", card, reason: .sentence, since}]
           + [$blocked[] | own | mine | {state: "blocked", card, reason, tail, since, repoUrl}]
           + [$landed[] | own | mine | {state: "landed", card, since: .time, reviews}]
           + [$R[] | own | .snap.branches | arrays | .[] | mine | {state: "landed", card, since: null, reviews: null}]
           + [$R[] | own | .snap.cost.cards | arrays | .[] | mine | select(.state | IN("landed", "closed")) | {state: "landed", card, since: null, reviews: null}])[0]
          // {state: "none"} end;
  # A landed card whose push failed and that the loop tries again (its Push step failed): Needs you says so under its
  # tick, with the fix card building for it (a card on the belt whose parent it is), and the belt leaves out one that
  # landed today, which Landed today shows: the card is in one panel, not two. A Push step failed because GitHub kept
  # the issue open after main was pushed (the track reason "GitHub did not close the issue") is no failing push: it is not
  # in retrying and stays on the belt.
  def pushFailed: .landed == true and ((.track.steps // [])[5].state? == "failed")
    and ((.track.reason // "") | startswith("GitHub did not close the issue") | not);
  [$belt[] | select(pushFailed) | . as $c | {repo, card, issue, name: (.name // null), title, url,
       fix: ([$belt[] | select(.repo == $c.repo and .landed != true and .parent == $c.issue and $c.issue > 0) | .issue][0] // null)}] as $retrying
  | {needs: (if $R == null and $dec.decisions == null then {error: "Nothing could be read. Cards: \($cerr). Decisions: \($dec.error).", data: null}
      else {error: null, data: {cards: (if $R == null then null else {waiting: $waiting, blocked: $blocked, before: $before, pipeline: $pipeline, farDeps: $farDeps, asks: $asks, opened: $opened} end), cardsError: $cerr, behind: [$behind[] | {repo, at}], tests: $tests, engines: $engines, testRules: $testRules, prices: $prices, unserved: $unserved,
        autopilot: ([$R[]? | select(.steered)][0].snap.autopilot),
        byRepo: ($R // [] | map({key: .repo, value: {autopilot: (.snap.autopilot // null)}}) | from_entries),
        # The kinds of Needs you, in their order (dashboard_needs.json, which the Foreman watcher reads too), and
        # the entries of each, read from the snapshot field the list names: a kind the page has no row of its own for
        # shows these.
        kinds: $kinds, entries: ($kinds | map(.from as $f | {key: .kind, value: ($R // [] | map(. as $r | .snap | (try getpath($f) catch null)
          | (if type == "array" then .[] else . end) | objects | tag($r)
          | {repo, triage, url, card, issue, name: (.name // null), title, reason, since}
            + (if has("label") then {label} else {} end) + (if has("dependency") then {dependency, direct} else {} end)))}) | from_entries),
        decisions: $dec.decisions, decisionsError: $dec.error, retrying: $retrying,
        # The cards the host of each record gave back (the retried line of its stream): a blocked card among them waits for its turn,
        # but one a Hold gave back (held true), which waits for its release.
        retried: ($R // [] | map(. as $r | .retried | arrays | .[] | objects | select(.card | type == "string") | {repo: $r.repo, card, issue, held: (.held == true)}))}} end),
   belt: (if $R == null then {error: $cerr, data: null} else {error: null, data: {cards: [$belt[] | select((pushFailed and (. as $c | any($landed[]; .repo == $c.repo and .card == $c.card))) | not)],
        cap: ($R | cardcap),
        # building: while a record is behind its card records, the cards building now: loop.json'"'"'s count for each
        # such record (0 once its loop has exited: never the old belt'"'"'s), and for any other its cards on the belt not
        # landed or landing (counted), as the page counts them; null when none is behind, and in byRepo for
        # a record that is not. behind: those records.
        building: (if $behind != [] then [$R[] | . as $r | first($behind[] | select(.repo == $r.repo) | .building | numbers)
            // ([$belt[] | select(.repo == $r.repo and counted)] | length)] | add else null end),
        behind: [$behind[] | {repo, at}], pushes: [$R[] | . as $r | .snap as $s | {repo, lastPushAt: ($r.lastPushAt // null), unpushed: ($s.health.unpushed // null | if . == null then null else map({card, issue, name: (.name // null), sha: (.sha // null), since}) | few($r) end), suite: ($s.fullTest // null | if . == null then null elif .running != null then "running" else (.last.state // null) end), landingPr: ($s.health.landingPr // null | if (.number | type) == "number" then {number, url: (.url // null)} else null end), checkRun: ($s.checkRun // null | if (.done | type) == "number" and (.all | type) == "number" then {name: (.name // null), done, all, failed: (.counts.failed // 0)} else null end)}], followups: [$R[] | .snap as $s | {repo, cards: [($s.queue.cards // []) | arrays | .[] | objects | select(.cardKind == "followup") | {card, cardKind, held: (.held == true), rule: (.rule // null), waitsFor: (.waitsFor // []), release: (.release // null)}], queue: [(($s.queue.order // []) + ($s.queue.holding // [])) | arrays | .[] | objects | select(.followup == true) | {issue, followup}]}],
        byRepo: ($R | map(.repo as $p | {key: .repo, value: {cap: (.snap.health.builderCap | if type == "number" then . else null end),
          building: (first($behind[] | select(.repo == $p) | .building | numbers) // null)}}) | from_entries)}} end),
   landed: panel_landed($R; $cerr; $landed),
   # Release: the main of each record as its Release panel shows it, and its whole-suite runs (release and suites of
   # the snapshot; null from a snapshot from before them), with the address of its repository for the issue links.
   release: (if $R == null then {error: $cerr, data: null} else {error: null, data: {records: ($R | map({repo, url: .repoUrl, release: (.snap.release // null), suites: (.snap.suites // null), suiteMachine: (.snap.control.suiteMachine // null), suiteMode: (.snap.control.suiteMode // null)}))}} end),
   declined: panel_declined($R; $cerr),
   # Belt 3D: the belt, Needs you, the queue (next, held, waiting) and the rows of Landed today, with step and split, so
   # the page leaves out a split umbrella with the one rule of the Board (DASH_APP.splitUmbrella, as panels/landed.js LANDING),
   # each card with what its lane, bay and details show.
   belt3d: (if $R == null then {error: $cerr, data: null} else
        def rounds: [arrays | .[] | objects | {round, verdict, counts: (.counts // null)}];
        def track3: if type == "object" then {steps, at, since, tests: (.tests // null), files: (.files // null)} else null end;
        def item($r): tag($r) | {repo, issue, title, url};
        # The queue of a snapshot: an issue held (holding) is in held with what it waits on, and so is a waiting one a
        # rule or the owner'"'"'s yes keeps from the pick (keptWaits); the snapshot'"'"'s queue.waiting lists neither.
        def queue3($r): . as $s | ([.queue.holding | arrays | .[].issue]) as $h | .queue | {next: [.next[] | item($r)],
          held: ([.holding | arrays | .[]] + [keptWaits($s)[] | select(.issue | IN($h[]) | not)] | map(item($r) + {waitsFor: (.waitsFor // [])})),
          waiting: [.waiting | arrays | .[] | item($r) + {waitsFor: (.waitsFor // [])}]};
        {error: null, data: {repos: [$R[].repo],
        # The queue of each record apart while the queue of all is unknown (a record was not listed), as the Queue part has it.
        byRepo: (if any($R[]; .snap.queue.next == null) then $R | map(. as $r | {key: .repo, value: {queue: (.snap | if .queue.next == null then null else queue3($r) end)}}) | from_entries else {} end),
        # The track of a belt card has its records too, each step it took and when (name and at alone), so its lane
        # shows when it went back a step; a fix the Done-when check on a reply started is marked (replyCheck), as it is
        # part of the step of the session it checks, not a step back from Fix (track.jq).
        belt: [$belt[] | {repo, card, issue, name: (.name // null), title, url, step, stepAt, landed: (.landed == true), waitsOn: (.waitsOn // null), usd, estimate: (.estimate == true),
          turns: (.live.turns? // null), reviews: (.reviews | rounds), testSkip,
          track: (.track | if type == "object" then track3 + {records: [.records | arrays | .[] | objects | {name, at: (.at // null)}
            + (if (.reason | type) == "string" and (.reason | startswith("the Done-when check failed")) then {replyCheck: true} else {} end)]} else null end)}],
        queue: (if any($R[]; .snap.queue.next == null) then null
          else $R | map(. as $r | .snap | queue3($r)) | {next: map(.next[]), held: map(.held[]), waiting: map(.waiting[])} end),
        needs: ([$waiting[] | . + {kind: "waiting", reason: "Visible change: \(.sentence // "no sentence")"}] + [$blocked[] | . + {kind: "blocked"}]
          | map({repo, card, issue, name: (.name // null), title, url, kind, reason, since, reviews: (.reviews | rounds), usd: (.metrics.usd // null), estimate: (.metrics.estimate == true), track: (.track | track3), testSkip})),
        landed: [$landed[] | {repo, card, issue, name: (.name // null), title, url, step, split: ((.split | objects | {result}) // null), time, usd, estimate: (.estimate == true), reviews: (.rounds | rounds), track: (.track | track3), testSkip}],
        # What the deck behind the floor reads out: the host, its machine state (as the machine part has it) and the
        # slots as the machine bar has them: the cards holding one of the machine'"'"'s (a landing card does; a card landed and
        # waiting for its push holds none, nor does a card that only waits: idle) and the slots in force.
        deck: {host: $conv.host, state: ($R | mstate), used: ([([$belt[] | select(.landed != true)] | length) - ($R | idle), 0] | max),
          cap: ($R | slots)}}} end),
   health: {error: null, data: {
        host: {name: $conv.host, local: ($conv.local == true), reachable: $conv.reachable, error: $cerr}, stream: ($conv.stream // null),
        records:(if $R == null then null else $R | map({repo, repoUrl: (.repoUrl // null), lastPushAt, steered, snapshotAt: (if (.snap.snapshotAt | type) == "string" then .readAt // null else null end), snapshotEvery: (.snap.snapshotEvery // null), snapshotFailed: (.snap.snapshotFailed // null), fullTest: (.snap.fullTest // null)} + (.snap.health | {loop, guard, state: (.state // null), newest, stuck, unpushed, pushing: (.pushing | if type == "object" then {stale: (.stale == true)} else null end), pushError, pushFailingSince, gh, ghReached, diskFreeKb, builderCap, models, cycles: (.cycles // null), untimed: (.untimed // null), unchecked: (.unchecked // null), split: (.split // null), report: (.report // null), timesPlan: (.timesPlan // null), routes: (.routes // null), quarantined: (.quarantined // null), unknownRecords: (.unknownRecords // null), serviceOld: (.serviceOld // null), engineStopped: (.engineStopped // null), snapshotBuildP95: (.snapshotBuildP95 // null)}) + {flaky: (. as $r | .snap.flaky | arrays | map(. + {url: link($r)})) // null}) end),
        # The limit'"'"'s readings since the reset are the Metrics part'"'"'s (limitHistory), not sent twice.
        limit: ($lim.limit | if type == "object" then del(.history) else . end), limitError: $lim.error, limits: limitsOf($R), accounts: accountsOf($R), update: $upd,
        # The plugin problems each Foreman noted, once under each of its projects (repo, as the project filter reads
        # it), so a grouped Foreman'"'"'s show whichever of its projects is picked; the page shows each file once.
        pluginBugs: [$fm.foremen | arrays | .[] | select((.pluginBugs | numbers) > 0) | . as $f | .projects[]
          | {repo: ., projects: $f.projects, count: $f.pluginBugs, file: $f.pluginBugsFile, url: $f.pluginBugsUrl, notes: ($f.pluginNotes // [])}]}},
   lanes: (if ($lanes.error // null) != null then {error: $lanes.error, data: null} else {error: null, data: {
        records: ($lanes.records | map(.repo as $repo | .fast |= (if . != null and .present then . + {landing: landing(.; $repo)} else . end))),
        cardsError: $cerr}} end),
   cost: panel_cost($R; $cerr; $lim),
   # The Board: the loop on the main of host.json, as the control record steers it (boardOf, above).
   # Its checkRuns: the check run of each record whose pack names checks.progress, as its snapshot gives it, with its
   # repo (a record that steers nothing runs checks too, so they come when no record is steered as well); no field
   # when no pack names one.
   # Each record has its Board and its Rules, so the page can steer every record on the host: the record on the main
   # of host.json is the part itself, as before (repo null when none is), every record is named in repos (host.json
   # order), and each other record is under others, by its repo, in the same shape.
   board: (if $R == null then {error: $cerr, data: null} else
      (if any($R[]; .snap | has("checkRun")) then {checkRuns: [$R[] | select(.snap.checkRun != null) | .snap.checkRun + {repo}]} else {} end) as $runs
      | {error: null, data: (([$R[] | select(.steered)][0] | if . == null then {repo: null} else boardOf(.) end) + $runs
          + {repos: [$R[].repo], others: ([$R[] | select(.steered | not) | {key: .repo, value: (boardOf(.) + $runs)}] | from_entries)})} end),
   # cores: the cores kept for the user and the test slots left, the machine'"'"'s, the same in every record'"'"'s health
   # (health'"'"'s cores, null from a snapshot from before it said).
   rules: (if $R == null then {error: $cerr, data: null} else
      {error: null, data: (([$R[] | select(.steered)][0] | if . == null then {repo: null} else rulesOf(.) end)
          + {repos: [$R[].repo],
             cores: ([$R[].snap.health.cores | objects][0] // null), others: ([$R[] | select(.steered | not) | {key: .repo, value: rulesOf(.)}] | from_entries)})} end),
   # The Tests page, of the same records (repo null when none is steered; repos and others as the Board'"'"'s): each
   # record'"'"'s tests (its snapshot'"'"'s, testspart() of conveyor/lib/testfiles.sh; null from a snapshot without it or
   # whose pack does not read). Each run of a
   # file is tagged with its card'"'"'s issue (the number that ends the card id) and that issue'"'"'s url, for its link (older runs: --older),
   # and so is each of its Optimize issues (optimize: the Board'"'"'s filings, their state and proof numbers) and each of
   # its failures (failures: its failed test steps, each with its issue) with its issue'"'"'s url.
   tests: (if $R == null then {error: $cerr, data: null} else def runsOf($r): if type == "array" then map(. + {issue: ([.card | strings | capture("-(?<n>[1-9][0-9]{0,8})$").n | tonumber][0] // null)} | tag($r)) else . end;
      # An Optimize issue no card took (open) that is not among the snapshot'"'"'s open issues was closed on GitHub (the
      # Board'"'"'s Close its issue as done, or by hand): it is closed. With no list of open issues it stays as it is.
      def shut($o): if $o != null and .state == "open" and (.issue | IN($o[]) | not) then .state = "closed" else . end;
      def testsOf: . as $r | (.snap.open.issues | if type == "array" then [.[].issue] else null end) as $oi
        | {repo, repoUrl: (.repoUrl // null), tests: (.snap.tests | if type != "object" then null
        elif (.files | type) == "array" then .files |= map(if type == "object" then (.runs |= runsOf($r))
          | if (.failures | type) == "array" then .failures |= map(if type == "object" then tag($r) else . end) else . end
          | if (.optimize | type) == "array" then .optimize |= map(if type == "object" then tag($r) | shut($oi) else . end) else . end else . end) else . end),
        testActions: ((.snap.testActions | objects | {limit, actions, allowed, debug}) // null), control: (.snap.control | objects // null), clis: ((.snap.modelSettings | objects | (.judge.clis // .reviewer.clis) | objects) // null),
        flaky: (.snap.flaky | arrays // null), testMap: (.snap.testMap | objects // null),
        healsBatched: (.snap.selfheals | if type != "object" then null else
          (((.batched | objects) // {}) + ((.docs | objects | .batched | objects) // {})
          + ([((.dropped | arrays) // [])[] | objects | select((.id | type) == "string" and ((.dropped | objects | .why == "fixed"
            and (((.batch | type) == "string" and .batch != "") or (.batch | type) == "number")
            and (((.filed | type) == "string" and .filed != "") or (.filed | type) == "number")) // false))
            | {key: .id, value: .dropped.filed}] | from_entries)) end)};
      {error: null, data: (([$R[] | select(.steered)][0] | if . == null then {repo: null} else testsOf end)
          + {repos: [$R[].repo], others: ([$R[] | select(.steered | not) | {key: .repo, value: testsOf}] | from_entries)})} end),
   # The Benchmarks tab, of the same records (repo null when none is steered; repos and others as the Tests page'"'"'s):
   # each record'"'"'s bench (its snapshot'"'"'s: the run in progress and the versions, conveyor/bench/swe.sh swe_board()) and
   # drift (its snapshot'"'"'s latest drift watch, conveyor/bench/drift.sh). The runs and their results are read when the
   # tab shows them (--bench).
   bench: (if $R == null then {error: $cerr, data: null} else
      def benchOf: {repo, bench: (.snap.bench | objects // null), drift: (.snap.drift | objects // null), guard: ((.snap.control | objects | .guard) // null)};
      {error: null, data: (([$R[] | select(.steered)][0] | if . == null then {repo: null} else benchOf end)
          + {repos: [$R[].repo], others: ([$R[] | select(.steered | not) | {key: .repo, value: benchOf}] | from_entries)})} end),
   metrics: panel_metrics($R; $cerr; $lim; $at),
   # The one Conveyor of the machine over every project, each project on its own, and each Foreman. The settings of
   # the machine are those of the host file on the host, as the health of every record names them (health.machine;
   # null from a host file that sets none, and from a snapshot from before it said). A card holds a slot from its
   # pick to its landing, a landing card too (a landed card waiting for its push holds none), but while it only waits (idle):
   # the machine'"'"'s count (room(), conveyor/lib/run.sh), not the card cap'"'"'s (counted). That count, with the machine cap, is
   # the machine'"'"'s figure; each project'"'"'s own row gives the cards counted against its own cap (counted), or, while
   # its snapshot is behind its card records, loop.json'"'"'s count ($behind), the same figure as the Belt panel'"'"'s.
   machine: (if $R == null then {error: $cerr, data: null} else
        def used: [([.snap.belt[] | select(.landed != true)] | length) - ([.] | idle), 0] | max;
        def inforce: if type == "object" then {model: (.model // null), effort: (.effort // null)} else null end;
        # dayUsd: the host file'"'"'s limit (whole dollars, 0 when off) the newest snapshot (health.time) read: another may be older than a change
        # of it. The head'"'"'s state is mstate, but "paused by all-projects daily limit" while it would run and a project whose snapshot read that
        # same limit, on, says it paused its picks today (machinedaywhy(), conveyor/lib/records.sh, counts today from local midnight): an old pause never
        # pairs with a limit changed since, nor one read before today'"'"'s midnight with today'"'"'s spend. Today requires the newest snapshot'"'"'s day,
        # and also before the snapshot'"'"'s health.dayEnds (the build host'"'"'s next local midnight, healthrun.py) when present, or this host'"'"'s local day when local.
        def dayusd: (.snap.health.machine | objects | .dayUsd | numbers) // 0;
        def today: .snap.day == ($R | max_by(.snap.health.time // "") | .snap.day)
          and (((.snap.health.dayEnds | strings | fromdate?) // null) as $e
               | if $e != null then ($at | fromdate) < $e
                 elif $conv.local == true then .snap.day == $localDay
                 else true end);
        # A Foreman with its notes on its projects'"'"' blocked cards, read as Needs you reads them (given), at each publish: a note holds the role (the snapshot gives one only while the session
        # that wrote it lives); lastNoteAt: its newest note'"'"'s time, kept after the note ends (foreman_notes, $fnt); a note that asks the owner nothing (Foreman has it) is waiting on it, its card named as Needs you names it (named(), panels/needs.js): a card of no issue (issue 0, a main-red fix) by its name, else its card id; any other by #<issue>.
        def fmlive: . as $f | [$R[] | select(.repo | IN($f.projects | arrays | .[])) | . as $r | .snap.needsYou.blocked | arrays | .[] | objects | select(given($r) | not)
          | select(.foreman | objects | .note | type == "string") | {repo: $r.repo, label: (if .issue == 0 then ((.name | strings | select(. != "")) // (.card | strings) // "#0") else "#\(.issue)" end), title, ask: (.foreman.ask == true)}] as $n | . + {held: (.held == true or ($n | length > 0)),
          lastNoteAt: ([$f.projects | arrays | .[] | strings | $fnt[.] | strings] | max), waiting: (((.waiting | arrays) // []) + [$n[] | select(.ask | not) | "Foreman has it: \(.repo): \(.label) \(.title)"])};
        ($R | if length == 0 then 0 else max_by(.snap.health.time // "") | dayusd end) as $dl |
      {error: null, data: {host: $conv.host, dayUsd: $dl,
        state: ($R | mstate | if . == "running" and $dl > 0 and any($R[]; dayusd == $dl and today and .snap.health.state == "paused by all-projects daily limit") then "paused by all-projects daily limit" else . end),
        pauseUntil: (([$R[].snap.health.machine | objects][0] // null) | if .paused == true and (.pauseUntil | type) == "string" and .pauseUntil != "" then .pauseUntil else null end),
        cap: ($R | slots), used: ([$R[] | used] | add), todayUsd: ([$R[].snap.cost.today] | total),
        todayExact: ([$R[] | select(today) | .snap.cost.todayExact] | total), todayLeftOut: ([$R[].snap.cost.todayLeftOut | numbers] | add // 0), todayEstimate: ([$R[].snap.cost.todayEstimate | numbers] | add // 0), repos: [$R[].repo],
        projects: [$R[] | . as $r | .snap as $s | {repo, state: ($s.health.state // null), reason: ($s.health.reason // null), loop: $s.health.loop,
          mode: ($s.control.mode // null), pauseUntil: ($s.control.pauseUntil // null), cap: ($s.health.builderCap // null), guard: ($s.control.guard // null),
          used: (first($behind[] | select(.repo == $r.repo) | .building | numbers) // ([$s.belt[] | select(counted)] | length)),
          needs: (([$s.needsYou.waiting[], $s.needsYou.blocked[], ($s.needsYou.before | arrays | .[]), ($s.needsYou.pipeline | arrays | .[]), ($s.needsYou.farDeps | arrays | .[]), ($s.needsYou.shutDeps | arrays | .[]), ($s.needsYou.asks | arrays | .[]) | {card, issue, name: (.name // null), title}] | few($r))
            + [$dec.decisions | arrays | .[] | select(.repo == $r.repo) | {repo, decision: .id, title: .question}]),
          belt: ([$s.belt[] | select(.landed != true) | {card, issue, name: (.name // null), title, step}] | few($r)),
          queue: ($s.queue.order | if . == null then null else map({issue, title}) | few($r) end),
          held: ($s.queue.holding | if . == null then null else map({issue, title}) | few($r) end),
          waiting: ($s.queue.waiting | if . == null then null else map({issue, title}) | few($r) end),
          order: ($s.control.order // null), rules: ($s.control.rules // null),
          models: ($s.modelSettings | if type == "object" then {builder: (.builder | inforce), reviewer: (.reviewer | inforce),
            judge: ($s.control.judgeOn | if . == true then {on: true} + (($s.modelSettings.judge | inforce) // {model: null, effort: null})
              elif . == false then {on: false} else null end)} else null end),
          landedToday: $s.landedCount, todayUsd: $s.cost.today, todayLeftOut: ($s.cost.todayLeftOut | numbers // 0),
          todayEstimate: ($s.cost.todayEstimate | numbers // 0)}],
        foremen: ($fm.foremen | if type == "array" then map(objects | fmlive) else . end), foremenError: $fm.error}} end)}'

# panels_use_py -- true when the engine's pylib panel assembler is present beside this checkout/install.
# In standalone Board mode without conveyor/pylib/snapshot/panels.py, panels() falls back to the local jq path.
panels_use_py() {
  [ -f "${HERE%/*/*}/conveyor/pylib/snapshot/panels.py" ]
}

# panels_jq_init [full|history] -- read HEALOFJQ and join PANELS_HISTORY_JQ and (unless history) PANELS_JQ on first use.
panels_jq_init() {
  local mode=${1:-full}
  if [ -z "$HEALOFJQ" ]; then
    HEALOFJQ=$(awk "/^HEALOFJQ='/ { on = 1 } on { print; if (/end;'\$/) exit }" "${HERE%/*/*}/conveyor/lib/heals.sh") || { HEALOFJQ=''; return 1; }
    HEALOFJQ=${HEALOFJQ#HEALOFJQ=\'}; HEALOFJQ=${HEALOFJQ%\'}
    [[ $HEALOFJQ == "def healof:"*"end;" ]] || { HEALOFJQ=''; echo "dashboard: HEALOFJQ not found in ${HERE%/*/*}/conveyor/lib/heals.sh" >&2; return 1; }
  fi
  if [ -z "$PANELS_HISTORY_JQ" ]; then
    PANELS_HISTORY_JQ="$HEALOFJQ$_PANELS_HISTORY_DEFS_JQ$_PANELS_HISTORY_JQ"
  fi
  [ "$mode" != history ] || return 0
  [ -z "$PANELS_JQ" ] || return 0
  PANELS_JQ="$HEALOFJQ$_PANELS_HISTORY_DEFS_JQ$_PANELS_JQ"
}

# stream_conv -- the live feed's Conveyor part: stream.json, when dashboard_stream.py wrote it or stream-alive.json in the last STREAM_FRESH seconds (it
# writes stream.json only on a change, the alive file after every line and every 10 s) and it holds a snapshot of every record. Nothing printed and 1 otherwise.
STREAM_FRESH=60  # the newer of those files older than this: the live feed is not running
stream_conv() {
  local f=$OUT/stream.json at
  at=$( (stat -c %Y "$OUT/stream-alive.json" "$f" 2>/dev/null || :) | sort -n | tail -n 1) && [ -n "$at" ] && [ $(( $(date +%s) - at )) -le $STREAM_FRESH ] || return 1
  jq -ce 'select(objects and (.records | type == "array") and (.stream | type == "object"))' "$f" 2>/dev/null
}

# mtime_ns_max <file>... -- prints the newest mtime as epoch nanoseconds among readable files (0 when none exists).
mtime_ns_max() {
  local m
  m=$(p_mtimens "$@" | sort -n | tail -n 1) || m=''
  printf '%s' "${m:-0}"
}

# Samples every source into a private folder, then builds and publishes data.js with one rename. A failure keeps the
# last good data.js and exits nonzero. The two slow reads (ssh, the usage read) run beside the rest. Conveyor's part
# is the live feed's, refreshed outside .publish.lock before panels() runs; only with no feed running is Conveyor read
# here, by the one ssh command, and marked as no live one (stream.live false, heardAt the time of the read).
render() {
  panels_use_py || panels_jq_init || return 1
  NOW=$(date +%s)
  mkdir -p "$CACHE" || return 1
  RUN=$(mktemp -d "$OUT/.run.$$.XXXXXX") || return 1
  cd "$PP_MAIN" || return 1
  local rc=0 a='' b k why c_ns c_ns2 conv_ns parts_ns conv_mode=stream live_ns=0 l_ns2
  c_ns=$(mtime_ns_max "$OUT/stream.json")
  live_ns=$(mtime_ns_max "$OUT/stream.json" "$OUT/stream-alive.json")
  if stream_conv > "$RUN/conveyor.json"; then
    conv_ns=$c_ns
  else
    conv_mode=cycle
    conv_ns=$(date +%s%N)
    live_ns=$conv_ns
    conveyor > "$RUN/conveyor.json" & a=$!
  fi
  limit > "$RUN/limit.json" & b=$!
  decisions > "$RUN/decisions.json" || rc=1
  lanes > "$RUN/lanes.json" || rc=1
  # The Foremen after Conveyor: they take the notes Conveyor's part gives.
  if [ -n "$a" ]; then wait "$a" || rc=1; fi
  foremen "$RUN/conveyor.json" > "$RUN/foremen.json" || rc=1
  wait "$b" || rc=1
  if [ -n "$a" ]; then
    why='the live feed is not running'; [ ! -e "$OUT/stream.json" ] || why='the live feed has stopped'
    jq -c --arg at "$(iso "$NOW")" --arg e "$why; Conveyor was read by the 60 s cycle" \
      '. + {stream: {live: false, heardAt: (if .records == null then null else $at end), since: null, error: $e}}' \
      "$RUN/conveyor.json" > "$RUN/conveyor.marked" 2>/dev/null && mv -f "$RUN/conveyor.marked" "$RUN/conveyor.json"
  fi
  for k in conveyor limit decisions lanes foremen; do
    jq -e 'objects' "$RUN/$k.json" >/dev/null 2>&1 || { echo "dashboard: reading $k failed" >&2; rc=1; }
  done
  [ $rc -eq 0 ] || return 1
  # The slow parts are kept for --publish, which builds data.js again with each change the feed brings.
  for k in limit decisions lanes foremen; do
    cp "$RUN/$k.json" "$CACHE/.part-$k.json.$$" && mv -f "$CACHE/.part-$k.json.$$" "$CACHE/part-$k.json" || return 1
  done
  parts_ns=$(mtime_ns_max "$CACHE"/part-{limit,decisions,lanes,foremen}.json)
  c_ns=$(mtime_ns_max "$OUT/stream.json")
  l_ns2=$(mtime_ns_max "$OUT/stream.json" "$OUT/stream-alive.json")
  if stream_conv > "$RUN/conveyor.stream"; then
    c_ns2=$(mtime_ns_max "$OUT/stream.json")
    if [ "$c_ns2" != "$c_ns" ]; then
      l_ns2=$(mtime_ns_max "$OUT/stream.json" "$OUT/stream-alive.json")
      if stream_conv > "$RUN/conveyor.stream"; then c_ns=$c_ns2; else rm -f "$RUN/conveyor.stream"; fi
    fi
    if [ -s "$RUN/conveyor.stream" ]; then
      mv -f "$RUN/conveyor.stream" "$RUN/conveyor.json"
      conv_ns=$c_ns; live_ns=$l_ns2; conv_mode=stream
    fi
  fi
  rm -f "$RUN/conveyor.stream"
  publish "$conv_ns" "$parts_ns" "$conv_mode" "$live_ns"
}

# panels [limit|history] -- {updatedAt, idleCycleSec, panels}: every panel's part, from the five parts in $RUN (conveyor, limit, decisions, lanes, foremen .json) and the kept note times (foreman_notes).
# With `limit`, a line before it: limit.json's ({limit: the health part's usedPct and resetsAt, null with no limit; projection: the metrics part's limitProjection, each figure null when the cards were
# not read}), from the same build call. With `history`, only the four historical panels (landed, metrics, cost, declined),
# from conveyor.json and limit.json alone without building the other 11 panels or reading foreman_notes. It fails when the build fails or gives nothing (jq -e on the fallback). When conveyor/pylib/snapshot/panels.py is present (panels_use_py), python3 -S -m pylib.snapshot.panels builds the payload and reads update.json (one object, else null); otherwise panels() falls back to PANELS_JQ / PANELS_HISTORY_JQ. Once the kept parts exist, a --publish runs jq 2 times with Python (3 on the jq fallback), up to 4 (5 on the fallback) if stream.json changes mid-read and foreman_notes_merge() must re-merge.
# A record whose install (none: "") is not the one this Board runs from (board_install) is null: the service publishes
# before its first --update, so a record kept from the last release, or from a checkout's Board, would name the wrong code.
panels() {
  local mode=${1-} at fnt inst local_day
  if panels_use_py; then
    TZ=UTC printf -v at '%(%Y-%m-%dT%H:%M:%SZ)T' "$NOW"
    if [ "$mode" = history ]; then
      PYTHONPATH="${HERE%/*/*}/conveyor" python3 -S -m pylib.snapshot.panels \
        --mode history --conv "$RUN/conveyor.json" --lim "$RUN/limit.json" --at "$at"
      return
    fi
    fnt=$(foreman_notes) || fnt='{}'
    inst=$(board_install)
    printf -v local_day '%(%Y-%m-%d)T' "$NOW"
    local lim_flag=()
    [ "$mode" != limit ] || lim_flag=(--limit)
    PYTHONPATH="${HERE%/*/*}/conveyor" python3 -S -m pylib.snapshot.panels \
      --mode full --conv "$RUN/conveyor.json" --lim "$RUN/limit.json" \
      --dec "$RUN/decisions.json" --lanes "$RUN/lanes.json" --fm "$RUN/foremen.json" \
      --kinds "$HERE/dashboard_needs.json" --ctl0 "${HERE%/*/*}/conveyor/lib/control-defaults.json" \
      --upd-file "$OUT/update.json" --fnt "$fnt" --inst "$inst" --at "$at" \
      --idle "${IDLE_CYCLE:-null}" --local-day "$local_day" "${lim_flag[@]}"
    return
  fi
  if [ "$mode" = history ]; then
    [ -n "${PANELS_HISTORY_JQ-}" ] || panels_jq_init history || return 1
    jq -cne --slurpfile conv "$RUN/conveyor.json" --slurpfile lim "$RUN/limit.json" --arg at "$(iso "$NOW")" \
      '$conv[0] as $conv | $lim[0] as $lim | {updatedAt: $at, panels: ('"$PANELS_HISTORY_JQ"')}'
    return
  fi
  [ -n "${PANELS_JQ-}" ] || panels_jq_init || return 1
  local upd two=''
  [ "$mode" != limit ] || two=' | {limit: ((.panels.health.data.limit | objects | {usedPct, resetsAt}) // null),
    projection: (.panels.metrics.data.limitProjection // {ptsPerHour: null, projectedPct: null, hoursToReset: null})}, .'
  upd=$(cat -- "$OUT/update.json" 2>/dev/null) || upd=''; fnt=$(foreman_notes) || fnt='{}'
  jq -cne --slurpfile conv "$RUN/conveyor.json" --slurpfile lim "$RUN/limit.json" --slurpfile dec "$RUN/decisions.json" --slurpfile lanes "$RUN/lanes.json" \
    --slurpfile fm "$RUN/foremen.json" --arg upd "$upd" --argjson fnt "$fnt" --slurpfile kinds "$HERE/dashboard_needs.json" --slurpfile ctl0 "${HERE%/*/*}/conveyor/lib/control-defaults.json" --arg inst "$(board_install)" \
    --arg at "$(iso "$NOW")" --argjson idle "${IDLE_CYCLE:-null}" --arg localDay "$(printf '%(%Y-%m-%d)T' "$NOW")" '$conv[0] as $conv | $lim[0] as $lim | $dec[0] as $dec | $lanes[0] as $lanes | $fm[0] as $fm | $kinds[0] as $kinds | (($ctl0[0].defaults.suiteMachine | objects) // null) as $sd0 | (((try ($upd | fromjson) catch null) | objects | select((.install // "") == $inst)) // null) as $upd | {updatedAt: $at, idleCycleSec: $idle, panels: ('"$PANELS_JQ"')}'"$two"
}
# board_install -- the install this Board runs from, as update.json's install names it: nothing when its code is the
# checkout it reads ($BOARD is $PP_MAIN/.claude, or not set); else the first 12 characters of the name of $BOARD's
# parent (the install's version folder) when that name is a commit, else "install".
board_install() {
  local n
  [ -n "${BOARD-}" ] && [ "$BOARD" != "${PP_MAIN-}/.claude" ] || return 0
  n=${BOARD%/*}; n=${n##*/}
  if [[ $n =~ ^[0-9a-f]{40}$ ]]; then echo "${n:0:12}"; else echo install; fi
}

# publish [<conv_ns> <parts_ns> [<mode> [<live_ns>]]] -- build data.js and limit.json into temp files outside
# .publish.lock, then take .publish.lock only for the staleness check (dropping strictly older builds when data.js
# exists; a quiet live stream with a fresher alive file supersedes a fallback cycle), foreman-notes merge, atomic
# renames, and stamp update. Each part was checked once before it is here, so it is not checked again.
publish() {
  local conv_ns=${1:-0} parts_ns=${2:-0} mode=${3:-stream} live_ns=${4:-${1:-0}} tmp_lim cur_c=0 cur_p=0 cur_m=stream stale=0
  PUB=$(mktemp "$OUT/.data.js.$$.XXXXXX") || return 1
  tmp_lim="$RUN/limit.out"
  { panels limit | { IFS= read -r l && printf '%s\n' "$l" > "$tmp_lim" && printf 'window.DASH = ' && cat; } || exit 1; } > "$PUB" \
    || { echo "dashboard: the page parts could not be built" >&2; return 1; }
  printf ';\n' >> "$PUB"
  chmod 644 "$PUB" "$tmp_lim" || return 1
  publish_lock || return 1
  if [ -e "$OUT/data.js" ] && [ -s "$CACHE/.publish.stamp" ] && { [ "$conv_ns" != 0 ] || [ "$parts_ns" != 0 ]; }; then
    read -r cur_c cur_p cur_m < "$CACHE/.publish.stamp" || { cur_c=0; cur_p=0; cur_m=stream; }
    [[ $cur_c =~ ^[0-9]+$ ]] || cur_c=0
    [[ $cur_p =~ ^[0-9]+$ ]] || cur_p=0
    [ "$cur_m" = cycle ] || cur_m=stream
    if [ "$mode" = stream ] && [ "$cur_m" = cycle ]; then
      if (( 10#$live_ns < 10#$cur_c )); then stale=1; fi
    elif (( 10#$conv_ns < 10#$cur_c || (10#$conv_ns == 10#$cur_c && 10#$parts_ns < 10#$cur_p) )); then
      stale=1
    fi
    if [ "$stale" = 1 ]; then
      rm -rf "$RUN" "$PUB"; RUN='' PUB=''
      publish_unlock
      return 0
    fi
  fi
  foreman_notes_merge || echo "dashboard: could not update foreman-notes.json" >&2
  mv -f "$PUB" "$OUT/data.js" || { publish_unlock; return 1; }
  mv -f "$tmp_lim" "$OUT/limit.json" || { publish_unlock; return 1; }
  if [ "$conv_ns" != 0 ] || [ "$parts_ns" != 0 ]; then
    printf '%s %s %s\n' "$conv_ns" "$parts_ns" "$mode" > "$CACHE/.publish.stamp.$$" \
      && mv -f "$CACHE/.publish.stamp.$$" "$CACHE/.publish.stamp" \
      || rm -f "$CACHE/.publish.stamp.$$"
  fi
  rm -rf "$RUN"; RUN='' PUB=''
  publish_unlock
}

# --publish: data.js again from the live feed's stream.json and the parts the last cycle kept. When neither stream.json
# nor stream-alive.json is fresh (stream_conv) it does nothing: the cycle publishes. A part no cycle has kept yet (the
# first start, its slow reads still out) goes on the page as "not read yet", so the feed's first card events never wait
# for those reads. stream_conv() and panels() run outside .publish.lock; publish() acquires the lock only to check
# the (conv_ns, parts_ns, mode) stamp and atomically swap data.js and limit.json.
republish() {
  panels_use_py || panels_jq_init || return 1
  NOW=$(date +%s)
  RUN=$(mktemp -d "$OUT/.run.$$.XXXXXX") || return 1
  local p_ns c_ns c_ns2 l_ns
  p_ns=$(mtime_ns_max "$CACHE"/part-{limit,decisions,lanes,foremen}.json)
  kept_parts || return 1
  c_ns=$(mtime_ns_max "$OUT/stream.json")
  l_ns=$(mtime_ns_max "$OUT/stream.json" "$OUT/stream-alive.json")
  stream_conv > "$RUN/conveyor.json" || return 0  # not fresh: the EXIT trap removes $RUN
  c_ns2=$(mtime_ns_max "$OUT/stream.json")
  if [ "$c_ns2" != "$c_ns" ]; then
    l_ns=$(mtime_ns_max "$OUT/stream.json" "$OUT/stream-alive.json")
    stream_conv > "$RUN/conveyor.json" || return 0
    c_ns=$c_ns2
  fi
  publish "$c_ns" "$p_ns" stream "$l_ns"
}

# kept_parts [part ...] -- the parts the last cycle kept (default: limit, decisions, lanes, foremen) into $RUN; one no cycle has kept yet
# is "not read yet".
kept_parts() {
  local k e
  [ $# -gt 0 ] || set -- limit decisions lanes foremen
  for k in "$@"; do
    e='not read yet: the collector has just started and its first cycle is still reading'
    # One open of the part: the cycle replaces a part by a whole new file, so this reads the old or the new one whole,
    # where cp fails on the swap. A part that cannot be read at all is "not read yet", as one no cycle has kept.
    if [ -s "$CACHE/part-$k.json" ]; then
      cat -- "$CACHE/part-$k.json" > "$RUN/$k.json" 2>/dev/null && continue
      e='not read yet: the last cycle kept this part, but it cannot be read now'
    fi
    jq -cn --arg k "$k" --arg e "$e" '{limit: {limit: null}, decisions: {decisions: null, unsent: []},
        lanes: {records: null}, foremen: {foremen: null}}[$k] + {error: $e}' > "$RUN/$k.json" || return 1
  done
}
# The Health panel's reads of dashboard.sh's --work, --tuning and --perf, each by its firstread (what the first two
# print is told there). --perf --range <range> [--local]: the Performance tab's readings of that range, one of
# PERF_RANGES in this checkout's lib/perf.sh (perf_range refuses any other, and names them, with exit 2), as
# `conveyor.sh perf --range <range> --json` of the host file's main (its state keeps the samples), or with --local of
# the Board's own machine, as that object with target, localAvailable and command as --tuning's and host (the host's
# name, or "this machine").
work() { firstread work 0 '{host: $h, groups: (.groups | sort_by(-.cpu) | map(.processes |= map(.command |= .[:200]))), other: (.other | map(.command |= .[:200]))}'; }
tuning() { local l=0; [ $# = 0 ] || { [ "$*" = --local ] && l=1; } || { echo "usage: dashboard.sh --tuning [--local]" >&2; return 2; }
  firstread tuning "$l" 'objects | select((.host | type) == "string" and (.items | type) == "array" and (.fine | type) == "array")
  | {target: $t, localAvailable: $a, host, os, summary, scannedMs, command: $c, items, fine}'; }
perf() { local l=0 p=${HERE%/*/*}/conveyor/lib/perf.sh
  { [ "${1-}" = --range ] && [ $# -ge 2 ] && { [ $# = 2 ] || { [ $# = 3 ] && [ "$3" = --local ] && l=1; }; }; } \
    || { echo "usage: dashboard.sh --perf --range <range> [--local]" >&2; return 2; }
  # shellcheck source=conveyor/lib/perf.sh
  . "$p" || { echo "dashboard: no perf reading: $p could not be read" >&2; return 1; }
  perf_range "$2" > /dev/null || return 2
  firstread perf "$l" 'objects | select(.range == "'"$2"'" and (.time | type) == "string" and (.ai | type) == "object"
    and (.pipeline | type) == "object" and (.trend | type) == "object")
  | {target: $t, localAvailable: $a, host: $h, command: $c} + .' "--range $2" main; }

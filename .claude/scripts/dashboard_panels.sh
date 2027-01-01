#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# A part of dashboard.sh, sourced by it, never run: the data contract of data.js, the panel builder call
# (pylib.snapshot.panels), the builds of data.js (render, publish, republish) and the Health panel's reads (work, tuning, perf).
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
#           (one item for the machine, {models}, when a loop found models it ran with no price), decisions (null when no named ledger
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
#           against it are the loop's own count, not the machine's. pushes (Live Floor list and Push column): a record each, repo, lastPushAt (health's: its last push | null), unpushed (with sha, title and cost), landed, pushing, pushError, control rules, fullTest, suite ("running", else the last run's state | null), landingPr {number, url} and checkRun {name, done, all, failed} | null. followups (v2's follow-up count): a record each, repo, cards (its queued review follow-ups with no GitHub issue: card, cardKind, held, rule, waitsFor, release) and queue (its queued and held follow-up issues: issue, followup true).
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
#   unpriced) hold the newest the snapshot keeps (conveyor/README.md, The snapshot); --history builds
#   declined, metrics and cost again from every entry, for the page server's GET /history.
#   landed  cards: the cards that landed today, each with its review count, time, its start and tookSec (from the first
#           pick-up of its work to the landing, the snapshot's totalSec), usd, its reviews in order (rounds, each with judge:
#           what the judge made of it, as the snapshot gives it), its fixes (fix rounds), its track and testSkip (as belt's).
#           brief: every card of the day, with no limit, as the snapshot's landedBrief gives it (its large fields left
#           out: GET /landed gives them); none of a record whose engine does not give landedBrief.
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
#           check and fix (the records of the last `heals check` and `heals fix`, else null) fixable ({ids, estimate} of a start of `heals fix`, else null), stepModels (the default model of each step, else null), settings (the control record's heals, else null), seats (the project's modelSettings reviewer and builder, whose models a step takes, else null),
#           ssot, fallbacks and guards (each audit is {run, coverage, open, dismissed, filed} or null.
#           A capped list also has its full count in openTotal, dismissedTotal or filedTotal)}.
#   health  host {name, reachable, error}, records (each record's steered (the host answer's), repoUrl (its repository's https
#           address, else null), snapshotAt (when the build of its kept snapshot began, by this machine's clock: the
#           record's readAt; null from a snapshot without it), snapshotEvery (the stream's seconds to its next read, else null), snapshotFailed ({since, error} while the builds since it fail, else null), snapshotBuildP95 (health's p95 of a snapshot build's seconds, else null), loop, state (running, paused, stopped, as
#           its control record says; a loop not meant to run is off, not a fault), newest line, stuck cards, pushes,
#           fullTest (the snapshot's, as the Board part has it: Health's Push landed and Push now read it), pushing
#           ({unknown} on a read error, {stale} while a push is in progress, else null),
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
#           is not this Board's), conveyorUpdate (conveyor-update.json for this install or health.machineUpdate, plus skipped from
#           update-dismissed.json, drift, host {name, version, commit}, and board {version, commit}), cliVersions
#           (cli-versions.json object when regular and valid, else null).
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
#           ({pct, from: loop, readAt, state} for the guard or the account with the highest use, else null), and the columns:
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
#           efforts each program takes; null from a snapshot without it), packSplit (the five limits of Split large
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
#           lint commands, each {run, files}; null from a snapshot without them), open (as the Board's: every held issue
#           with its labels and reasons, and every open issue) and readAt (when the build of the record's snapshot
#           began: by this machine's clock from the live feed, else the host's snapshotAt less the host's clock lead (an
#           ssh read, dashboard.sh's conveyor()); older than updatedAt when
#           the snapshot is; null from a snapshot that does not say).
#   tests   the Tests page, of the same record (repo null when none is; repos and others as the Board's): repoUrl (its
#           repository's https address, else null), tests (the snapshot's: each test file's figures, each of its runs with its card's issue and url, each issue the Board
#           filed for it ($TAFILED) with its url, state (closed for an open one the snapshot's open issues lack), landed commit, fix and the proof's before and after CPU s, the pack's test
#           settings and the test steps' totals; null from a snapshot without it), and, for the page's actions, testActions (the snapshot's limit,
#           actions, each with its text, models, the model catalogue by CLI, and debug, the limits of a debug run), control (the snapshot's control record: its tests is the Tests model), clis
#           (the CLIs installed on the host, as the judge's role offers them), flaky (the snapshot's flaky cases),
#           testMap (the snapshot's Test map part, conveyor/pylib/snapshot/testmap.py mapboard()), healsOpen (the ids of
#           selfheals.entries or the live summary's openIds) and healsBatched (the self-heal ids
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
#           todayUsd and todayLeftOut (as cost's), todayExact (each project's cost.daySpent.usd, falling back to cost.todayExact on older snapshots, whose snapshot is of
#           today: today's exact-priced spend across all of Conveyor's costs, the ones the daily limits count; null when one has none), repos, projects (each project on its own: repo, state, reason, loop,
#           mode (its control record's), cap (its own, in force), guard (its control record's weekly-limit guard) and used (its cards counted against its own cap, as belt's: loop.json's count while it is behind), needs (its cards
#           blocked or waiting for the owner's yes or a decision, its issues waiting for that yes before their build, and its open decisions, each {repo, decision: its id, title: the question}), belt,
#           queue (pick order), held, waiting (its issues waiting on an open dependency, the snapshot's queue.waiting; null when the snapshot does not list them), order (the issues its record pins),
#           rules, models ({builder, reviewer}: model and effort in force; judge: {on: false}, or {on: true, model, effort} in force, null when its record does not read), landedToday, todayUsd,
#           todayLeftOut), foremen (as foremen() gives them, with lastNoteAt and the notes of fmlive, and foremenError), and conveyorUpdate (same object as health's).
#   A card's usd in belt, belt3d and board has estimate beside it (true when one of its steps is priced as an
#   estimate), as does board's today; machine's todayUsd has todayEstimate and metrics' compare usd has usdEstimate
#   (how many of the priced steps are estimates). The page marks such a figure as an estimate.
#   belt, belt3d and cost's cards also carry byRepo ({repo: the fields that are one project's}: belt's cap and building,
#   belt3d's queue while the queue of all is unknown,
#   cost's figures), which the
#   page shows in their place when it is filtered to one project.
# The Foreman's watchers read panels.health.data.limit from the same file (each Foreman reads its own projects'
# decisions from their ledgers, not panels.needs).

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
# last good data.js and exits nonzero. The usage read needs the snapshot before it can ask Anthropic. Conveyor's part
# is the live feed's, refreshed outside .publish.lock before panels() runs; only with no feed running is Conveyor read
# here, by the one ssh command, and marked as no live one (stream.live false, heardAt the time of the read).
render() {
  NOW=$(date +%s)
  mkdir -p "$CACHE" || return 1
  RUN=$(mktemp -d "$OUT/.run.$$.XXXXXX") || return 1
  cd "$PP_MAIN" || return 1
  local rc=0 b k why c_ns c_ns2 conv_ns parts_ns conv_mode=stream live_ns=0 l_ns2
  c_ns=$(mtime_ns_max "$OUT/stream.json")
  live_ns=$(mtime_ns_max "$OUT/stream.json" "$OUT/stream-alive.json")
  if stream_conv > "$RUN/conveyor.json"; then
    conv_ns=$c_ns
  else
    conv_mode=cycle
    conv_ns=$(date +%s%N)
    live_ns=$conv_ns
    (conveyor) > "$RUN/conveyor.json" || return 1
  fi
  limit > "$RUN/limit.json" & b=$!
  decisions > "$RUN/decisions.json" || rc=1
  lanes > "$RUN/lanes.json" || rc=1
  # The Foremen after Conveyor: they take the notes Conveyor's part gives.
  foremen "$RUN/conveyor.json" > "$RUN/foremen.json" || rc=1
  wait "$b" || rc=1
  if [ "$conv_mode" = cycle ]; then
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
# With `limit`, a line before it: limit.json's ({limit: the health part's usedPct, resetsAt, readAt and reading, null with no limit; projection: the metrics part's limitProjection, each figure null when the cards were
# not read}), from the same build call. With `history`, only the three historical panels (metrics, cost, declined),
# from conveyor.json and limit.json alone without building the other 12 panels or reading foreman_notes.
# pylib.snapshot.panels reads update.json, conveyor-update.json, update-dismissed.json, cli-versions.json and plugin.json directly.
# Once the kept parts exist, a --publish runs jq 2 times, up to 4 if stream.json changes mid-read and foreman_notes_merge() must re-merge.
# A record whose install (none: "") is not the one this Board runs from (board_install) is null: the service publishes
# before its first --update, so a record kept from the last release, or from a checkout's Board, would name the wrong code.
panels() {
  local mode=${1-} at fnt inst local_day board_root=${HERE%/*/*}
  TZ=UTC printf -v at '%(%Y-%m-%dT%H:%M:%SZ)T' "$NOW"
  if [ "$mode" = history ]; then
    PYTHONPATH="$board_root/conveyor" python3 -S -m pylib.snapshot.panels \
      --mode history --conv "$RUN/conveyor.json" --lim "$RUN/limit.json" --at "$at"
    return
  fi
  fnt=$(foreman_notes) || fnt='{}'
  inst=$(board_install)
  printf -v local_day '%(%Y-%m-%d)T' "$NOW"
  local lim_flag=()
  [ "$mode" != limit ] || lim_flag=(--limit)
  PYTHONPATH="$board_root/conveyor" python3 -S -m pylib.snapshot.panels \
    --mode full --conv "$RUN/conveyor.json" --lim "$RUN/limit.json" \
    --dec "$RUN/decisions.json" --lanes "$RUN/lanes.json" --fm "$RUN/foremen.json" \
    --kinds "$HERE/dashboard_needs.json" --ctl0 "$board_root/conveyor/lib/control-defaults.json" \
    --upd-file "$OUT/update.json" --conveyor-upd-file "$OUT/conveyor-update.json" \
    --dismissed-file "$OUT/update-dismissed.json" --cli-versions-file "$OUT/cli-versions.json" \
    --board-root "$board_root" \
    --fnt "$fnt" --inst "$inst" --at "$at" \
    --idle "${IDLE_CYCLE:-null}" --local-day "$local_day" "${lim_flag[@]}"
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

# The same project selection and remote environment as --older. Only the host opens main.
dashboard_part() (
  set -o pipefail
  local host main engine target recs why remote cmd arg
  hostof || { echo "dashboard: no $2 part: $why" >&2; return 1; }
  case $2 in
    tests|heals) arg="--part $2" ;;
    export) arg='' ;;
    output) [[ $3 =~ ^([0-9a-f]{12}|[0-9a-f]{64})$ ]] || return 2; arg="--output $3" ;;
    *) return 2 ;;
  esac
  cmd=$(jq -er --arg r "$1" --arg e "$engine/conveyor/conveyor.sh" 'first(.[] | select(.repo == $r) | .main | @sh)
    | "CONVEYOR_MAIN=\(.) bash \($e | @sh) snapshot"' <<<"$recs") || { echo "dashboard: no project $1" >&2; return 1; }
  if [ "$2" = output ]; then onhost "$cmd $arg"; return; fi
  onhost "$cmd $arg" | PYTHONPATH="${HERE%/*/*}/conveyor" python3 -S -m pylib.snapshot.tabs project "$2" "$3"
)
tuning() { local l=0; [ $# = 0 ] || { [ "$*" = --local ] && l=1; } || { echo "usage: dashboard.sh --tuning [--local]" >&2; return 2; }
  firstread tuning "$l" 'objects | select((.host | type) == "string" and (.items | type) == "array" and (.fine | type) == "array")
  | {target: $t, localAvailable: $a, readAt: (now | todate), host, os, summary, scannedMs, command: $c, items, fine}'; }
perf() { local l=0 p=${HERE%/*/*}/conveyor/lib/perf.sh
  { [ "${1-}" = --range ] && [ $# -ge 2 ] && { [ $# = 2 ] || { [ $# = 3 ] && [ "$3" = --local ] && l=1; }; }; } \
    || { echo "usage: dashboard.sh --perf --range <range> [--local]" >&2; return 2; }
  # shellcheck source=conveyor/lib/perf.sh
  . "$p" || { echo "dashboard: no perf reading: $p could not be read" >&2; return 1; }
  perf_range "$2" > /dev/null || return 2
  firstread perf "$l" 'objects | select(.range == "'"$2"'" and (.time | type) == "string" and (.ai | type) == "object"
    and (.pipeline | type) == "object" and (.trend | type) == "object")
  | {target: $t, localAvailable: $a, host: $h, command: $c} + .' "--range $2" main; }

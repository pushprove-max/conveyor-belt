# Pulse

## The Dashboard side pane

Pulse shows Conveyor's board beside any CLI. On [the Board](board.md#pulse), choose the
**Open Pulse** side pane icon. On a narrow screen, choose **Menu → Open Pulse**.
Both open `/pulse` in a new tab.
To see one project, replace `sample` in `/pulse?project=sample` with its name.
The header shows cost and work rate. Five tabs sit below the card counts. Press **1** for **Board**,
**2** for the actions tab, **3** for **Belt**, **4** for **Needs** or **5** for **Landed**.
Press **m** to open or close **Machine** at the bottom. It shows the Foreman's waiter and watchers.

On **Board**, the status strip shows a paused project with a **Paused** tag after its Foreman's state.
When one Foreman handles more than one project, the tag names the project (`<project> paused`).
A paused project with no Foreman line gets its own line with the project name and **Paused**.
On a narrow pane the line wraps, and no tag is cut.

On **Board**, a **Whole suite** band appears below **Needs you** and above **GitHub Actions** when a local, SSH, or
Devbox whole-suite run is active, making its coverage map, or ended in the last 10 minutes. Suites running on GitHub
Actions appear in the **GitHub Actions** band instead, never twice. When none apply, **Whole suite** hides. Each row
shows the status tag, the project name when more than one project is shown, the suite kind and commit (with the machine
name for SSH or Devbox), elapsed time or step label (`starting the box`, `setting up`, `checking out`,
`bringing back results`), cases done and failures (with a progress bar when the total case count is known), coverage
map progress (`making the coverage map`), failed-case rerun progress (`failed cases again: pass N of M`, files done,
failed count, and last moved time), and `box given back` once a Devbox lease ends. Finished runs leave the band
10 minutes after they end unless the coverage map is still running.

On **Board**, a **GitHub Actions** band appears below **Needs you** and above **Build matrix** when any project has
an active run, a failed run, a run finished in the last 10 minutes, or a drop-in job file (`*-job.json`). When none
apply, the band hides. Each row shows the state tag, the project tag when more than one project is shown, the run
title, the short SHA, a live elapsed clock, a `https://` GitHub link when available, a progress bar with job or
machine counts (plus done, running, and queued chips for suites), and the active job/step or failure detail.
**Belt** and **Board** **Worker activity** show inline GitHub progress, workflow name, link, and fix details while a
card waits on GitHub or fixes a failed run (the card's stepper keeps the GitHub step at the **Test** slot).
**Push** shows inline **Remote checks** and **Repair** rows when remote checks are on and have reported beyond
`none`. Live `release` updates redraw **Board**, and finished runs leave the band automatically 10 minutes after
they end (on the clock tick or when you return to the tab).

On **Board**, an **Awaiting PROD deploy** band appears below **Push** when open issues carry the `awaiting-deploy`
label. It lists each issue number (with the project name when more than one project is shown), its title, and how long
it has waited (`waiting 2d` once it has waited a day or more, or minutes and hours before that). When no issue waits,
the band hides. When the open issues could not be read, the band stays visible and reports the read failure.

When you change the light or dark theme in another Board or Pulse tab or frame, `/pulse` updates its theme at once.
When a page on the same origin embeds `/pulse`, **Open full Board** and **Edit on Board** open in a new tab.
When you open `/pulse` on its own, those links open in the same tab.
If your session expires or your device is revoked, standalone `/pulse` checks `/me` when the live feed fails and opens
`/login` so you return to the same Pulse view after you sign in.

On `/terminal`, select **Pulse** to open Pulse in a right-hand dock beside your terminals.
You can also open `/terminal?pulse=1`. Switch between **All projects** and **This repo** inside the dock header,
or drag the divider to resize it. On a phone, Pulse opens as a full-height sheet over the terminal.

On the actions tab, press **p** to pause or resume the project, **a** for all projects or **s** to stop the project.
Press **l** to test and push, **n** to push now, **t** for the full test suite or **g** to merge the pull request.
To confirm, press the same key again within five seconds. Press **u** while **Undo** shows.
You cannot undo a restart of a stopped project.

On **Needs**, select a card. Press **a** to approve, **d** to decline, **r** to retry,
**f** to fix, **h** to hold or **c** to close the card. Choose a changed file, test, log or finding
to read the saved lines in the evidence drawer. Choose **Before** or **After** to enlarge a screenshot.
Press **Esc** to return to the card.

When you press a control in `/pulse`, the button shows a ring and its action word while the request runs.
On success, the button turns green briefly and the bottom notice shows the accepted result and any **Undo** button.
A pause or push that starts later reports **Started**, and the status view tracks what follows.
On a refusal, the button shows **Try again** with the reason beside it.
If the control disappears before the answer arrives, the bottom notice shows the result or the reason.

## In Claude Code

Run `/pulse` to see the board once. Run `/pulse pane on` to keep it open beside your session.
Run `/pulse pane off` to close the pane.

The plugin's `hooks/units.tsx` (registered by `hooks/index.tsx`, the hooks module `hooks/hooks.json` names under `modules`) shows Conveyor's board in
two places: the `/pulse` command and a side pane (`Conveyor`). With the pane on, a toast also shows when a card newly needs you or
lands. The pane sends the actions you press on its actions tab, and writes no file. It comes with the plugin: there
is nothing else to install.

It registers nothing outside a checkout with Conveyor's project settings (`.conveyor/project.json` in the main
checkout), so other projects on the profile are unaffected. In such a project it shows every project of the machine's
host file (its settings file), whether or not the session's project is the plugin's own.

## What it shows

This list is what `/pulse` prints. The pane shows the same board in a different layout: [The pane](#the-pane) tells
how. The projection line of METRICS is the one estimate of what is to come: every other figure was measured. A `~` before
dollars shows a price that is an estimate ([Estimates and gaps](#estimates-and-gaps)). A figure is never cut: figures are
right-aligned and the title is what gives way.

- A head: `/pulse`, dollars today and the Conveyor host (`● buildbox`; when the view is too narrow for
  both, the host gives way, and when it is narrower still, a gap shows as `+` after the dollars); then the weekly limit with its
  reset (`weekly limit 94% · resets 1d 18h`) and the counts on the belt and queued. When the Board's `limit.json`
  supplies `todayCost`, dollars today is the full Conveyor total (cards, Foreman, lanes, plans, self-heals, research
  reviews, compare readings and test actions); otherwise it is today's card steps from the snapshot. In a narrow view, the dollars
  today or their gap can take a line of their own between these two lines
  ([Estimates and gaps](#estimates-and-gaps)). With an open follow-up card or issue, the follow-ups figures come
  after the counts: `follow-ups 6 (2 on the belt · 2 queued · 1 held)`. The first figure is every open follow-up,
  the follow-up issues in the queue among them. `queued` is the follow-up cards with no GitHub issue that Conveyor
  can pick now, and `held` is those that you hold. A card that a rule skips, or that waits on an open issue or a
  release, is in neither. A card on the belt that the queue still lists counts once, on the belt. When the figures
  do not fit beside the weekly limit, they go on a line of their own under the head, and wrap between whole figures.
  With no follow-up, they do not show. In `/pulse` a
  dim line under the head gives how many findings the review's judge declined today (`judge declined 3 findings today`), from the
  snapshot's declined list (its `declined` and `declinedRest` lines by the judge, by this machine's day, each line
  once).
- **METRICS**, in `/pulse` only, under the head and above `NEEDS YOU`: two blocks, the last 24 hours and then the last
  7 days. Each rate is per running hour. A running hour is a clock hour in which a step ran, priced or not, or a card
  landed. A paused loop does not make an hour idle while a card in work spends. Every other hour is idle, and no rate
  counts it. Each block has these lines:
  - A head: `METRICS  24h · per running hour · 21 of 24 h running · vs previous 24 hours`. With more than one
    project, each project has its two blocks, in the host file's order, and its name follows `METRICS`.
  - `cards/h`, `cost/h` and `per card`: the figure, the change on the period before as a whole percent (`▲ 12%`),
    and a sparkline with one block character for each hour (24 hours) or day (7 days). An idle hour or day is a
    space. `▲` shows a rise and `▼` a fall. When either period has a step with no price or a price that is an
    estimate, `cost/h` and `per card` show no change. Where the sparkline does not fit beside its figure, it goes on
    a line of its own.
  - The counts: cards landed, dollars, median cycle time, the share that passed the first review, and the share
    that blocked.
  - The parts of the Board's Metrics panel, each on a line that starts with its name, with the same numbers as the
    Board:
    - `previous period`: the figures above for the 24 hours or the 7 days before, with its running hours.
    - `cost by step`: for build, review, judge and fix, the dollars, the share of the dollars and the dollars per
      landed card. In a period with no dollars, the share is `–`. Judge includes the judge's call for the rule Split
      large issues. Fix includes the `warm` requests that keep a card's session ready for its fix.
    - `time in each step (median / 90th percentile)`: for each step, the median and the 90th percentile of its time
      per landed card. With no card landed in the period, the line says `median none · 90th percentile none`.
    - `by model, per landed card`: for each model, its steps in brackets, its dollars, its tokens and its share of
      the dollars.
    - `by project`: for each project of the host file, cards and cost per running hour, and dollars per landed card.
      A project with no rates, or whose snapshot was not read, shows `–`.
  - In the 24-hour block only, `projection`: when the queue is empty, the day's spend at midnight, and the weekly
    limit at the reset (`projection  queue empty in about 6h 18m · day spend about $140.50 · weekly limit about 86% at
    the reset`). It uses the rates of the last 24 hours, and counts every hour to come as a running hour. When the
    Board's `limit.json` gives no projection, or its reset has passed, the line leaves out the weekly limit. In a
    narrow view, a figure that does not fit beside `projection` goes under it, on a line of its own.

  A window with no running hour shows `no running hours`. A dollar figure has `~` when a step is priced as an
  estimate, and `+` when a step has no price. A snapshot from an engine that gives no rates shows no METRICS lines.
- **The Foreman**, under the head: `Foreman listening`, or `Foreman not listening` with the reason (`not the Foreman
  session`, `waiter starting again`, `waiter down: <why>`, `no waiter running`, `waiter on an old install`, `watcher
  down: <name>`; `docs/foreman.md` says what each one means). In `/pulse` (in the pane, under Machine details) a dim
  line under it gives the session that has the role, the waiter's process and version, and the state of each watcher.
  A narrow view wraps that line onto more lines, so no watcher is lost.
  A project where no session has the
  Foreman role and no Foreman is set up shows no Foreman line. [Foreman](foreman.md) tells what each reason means.
- **The whole suite**, in `/pulse` and the pane, under the head: while a release suite or a full test run is in
  progress, a line for it with the kind (`release 1.2.0` or `full test`), the short commit and the time it has run, and
  under it the cases done and the failures until now, once there are counts to show (`release 1.2.0 · a1b2c3d · running
  12m`, then `140 cases done · 2 failures`). While a
  release runs its failed cases again, the first line shows the pass of all the passes in place of the time, and the
  line under it shows its test files done and failed and when it last moved, in place of the counts (`release 1.2.0 ·
  a1b2c3d · failed cases again: pass 2 of 6`, then `1 file done · 1 failed · moved 3m ago`). While a release makes
  the coverage map after its suite, the line shows the result of the suite and that step in place of `running`, and
  the line under it shows the cases done and the failures (`release 1.2.0 · a1b2c3d · passed · making the coverage
  map`, then `140 cases done · 0 failures`), also for a suite on another machine. When the run
  ends, the line shows the result (`passed 3m ago`) for 10 minutes, then it goes away.
  A release suite that runs on another machine (a Namespace Devbox or a Linux box over ssh, chosen in the control
  record) names it after the commit: `release 1.10.0 · 3342e0e · on Devbox XL · running 5m 20s`, then `1204 cases done ·
  0 failures` under it. Before the tests start, the line gives the step of the box instead of `running`: `starting the box`,
  `setting up` or `checking out`, and there is no line of counts under it. After the tests, the line gives
  `bringing back results`, with the cases done and the failures under it. When the run ends, it shows how long the run
  took, then how long ago it ended, and for a Devbox `box given back` once its lease is back (`passed 8m 50s · 2 min
  ago · box given back`), with the cases done and the failures under it (`1204 cases done · 0 failures`). A release
  that uses the passed suite of `release-prep` from the record on this machine shows the same counts. A release that
  uses only the `release-prep` status of the commit on GitHub runs no suite, and shows no machine part and no counts. On a narrow
  pane, the parts after the commit go onto more lines, so that no part is cut. A suite on this machine has no machine part.
- **The test map**, in `/pulse` under the head and in the pane under Machine details: one line. While setup or a whole run on main makes the
  map, the line shows the test files run so far, the time so far and a bar
  (`Test map: 12 of 40 test files · 3m ▰▰▰▱▱▱▱▱▱▱`). A narrow view cuts the text and keeps the bar. After the run, the
  line shows the state of the map:
  - made: the source and test files that it maps, and how many commits it is behind main
    (`Test map: 120 source, 40 test files · 3 commits behind main`). A map that your project keeps has no count of
    commits.
  - not made yet: `Test map: not made yet · run /conveyor-belt:setup to make it`.
  - off: `Test map: off`, when `test.map` is `off` in `.conveyor/project.json`.
  - failed: `Test map: failed: <why>`, when the last run that made the map failed, or stopped before it ended.
- **An old engine**, in `/pulse` and the pane, above the test map: when the project runs an older Conveyor commit on
  this machine than the newest one it can take, the line `doctor` prints (`Conveyor runs an old engine here: ...`), in
  red. A narrow view wraps it between words, so the command at its end stays whole. While a take of the newer commit
  runs and has not refused it, the line says so in its place (`Conveyor takes the plugin's main now: ...`).
  [Following releases or main](setup.md#following-releases-or-main-or-pinning-a-commit) tells what it means.

  A checkout with no `.conveyor/project.json` shows no test map line
  ([The test map](configuration.md#the-test-map)).
- **The judge**, in `/pulse` only: a card (needing you, on the belt or landed) whose latest review the judge ran on has
  a dim line `judge: 2 accepted, 1 declined`, with ` · GO from declines only` when the GO came from the judge declining
  every finding. A latest review the judge did not run on (off, failed, nothing to judge) has no such line.
- **Kept work**, in `/pulse`: a card (needing you, or on the belt) that took up the kept patch of an earlier card of
  its issue has a dim line that names that card, as its start line gives it:
  `resumed from the kept patch of card <card>: one session, then review`. A card of an issue with no kept patch has
  no such line.
- **NEEDS YOU**: one line, `NEEDS YOU  nothing`, when nothing does. Else cards waiting for your yes to a visible
  change (with the reviewer's sentence), then blocked cards (with the reason). A blocked card is off the belt, so the
  step it stopped in is said here: `failed at Build (step 1 of 6) after 12m`, then its six steps and one line for each
  finished review (`R1 NO-GO  1 P1, 2 P2`; a review recorded with no counts shows its verdict alone), and its
  measurements (below). A blocked card that waits for your answer to the Foreman's picker shows
  `waits for your answer: <the Foreman's note>` in place of the reason. When no Foreman looks at a blocked card, the
  reason starts with `Foreman not running:` or `no response from the Foreman:`, the states that Needs you shows on the
  Board.
- **FOREMAN HAS IT**: the blocked cards that the Foreman works on, under their own heading and not under `NEEDS YOU`.
  A card that blocks while a Foreman runs leaves `NEEDS YOU` at once, and gets this heading when the Foreman writes its
  note. Each card shows the Foreman's note in place of the block reason (`Foreman: traced run in progress, then hand land
  and retry`) and the age of the note on the right. The Foreman writes the note with `foreman.sh note` (see
  [The Foreman](foreman.md)). When you retry or hold the card, the note goes away: the card shows under `NEEDS YOU`
  with its block reason until the next snapshot, and then leaves it. A landed or shut card leaves both lists. When the Foreman session that wrote
  the note ends or loses the role, the note goes away within five minutes, and a card that is still blocked shows
  under `NEEDS YOU` again. With no such card, the heading does not show.
- **ON THE BELT**: a heading for each project with cards on the belt, as BUILD MATRIX has: `ON THE BELT` on the
  left, and on the right the project and its slots in use against the builder cap (`bookstore · 3/4 slots`, or
  `bookstore · 3 building` when the loop gives no cap), the same count as BUILD MATRIX. The count is never below the
  cards on the belt that the cap counts, even when the loop's last count is lower. When the snapshot is older than the
  card records, the count is the one the loop gives now. When the snapshot is older and a loop runs but has not given
  a count yet (after it restarts), the count is `?` (`bookstore · ?/4 slots`). When no loop runs there, the heading gives the
  snapshot's count, or else the cards on the belt that the cap counts. The cap does not count a card that lands or
  has landed: with a cap, `1 landing not counted` follows the slots. It also leaves out cards that wait for your answer
  to a decision, up to a limit ([A decision the build asks you](cards.md#a-decision-the-build-asks-you)). When follow-up cards are on the belt, their count
  comes last: `bookstore · 6/8 slots · 1 follow-up`. A follow-up card that landed and waits for its push is not in that
  count. When the pane is too narrow for all of it, the parts that do not fit go on dim lines under the heading, and
  none is left out. The session's own project comes first, and a blank line comes between two projects. Under each heading are
  that project's cards: four lines a card and a blank line between cards. After the last heading, each project with
  no card on the belt has one dim line with its name and its slots. With no card on the belt, the first project's
  heading shows, and under it `the belt is empty`.
  1. The issue and its short title in bold (a follow-up: what it fixes and the issue it came from, `Board: … ↳ #12`,
     never the raw `[P2] path:line …` title), then right-aligned when the card was picked up (local time, with the date
     when it is not today), its overall time so far (from its pick-up, never the time it sat queued; a card resumed
     from a kept patch counts the earlier card's time and shows its first start) and its cost (`no reading yet` before
     any token is read, never $0; `cost shown when the step ends` when the running session's route reports no token
     use until the step ends). A `~` before the dollars (`~$4.12`) marks an estimate (see "Estimates and gaps" below).
     When a step has no price, the cost is the dollars that are known and the gap: `$4.10 + 1 step not priced`. When
     the line has no room for that, the cost shows as `$4.10+`, and the dollars and the gap go on a line under it.
  2. The step line: the step that runs and where the card is in its steps, with its review round when it has one
     (`Review · step 2 of 6 · round 1`), then a bar of 10 cells for the steps done: `▰` for done, `▱` for to come.
     The Board and Pulse show Lint, Fit or Test while that check runs. The first review round appears when the review starts.
     A project with the rule "Skip the Test step" on counts 5 steps. In the terminal, the pane shows a spinner before
     this line while the step runs. In the Code tab of Claude Desktop, it shows one native bar and no spinner (see
     [The pane](#the-pane)).
  3. The six steps Build, Review, Fix, Test, Land, Push as one track: done `✓` with a filled join `━━`, the step in
     progress lit `▶`, to come dim, skipped `–` (Fix after a GO), failed `✗` in red. Where the width has room, a
     done step adds the time it took (`✓ Build 16m`) and a step that ran more than once its count (`Review 2 of 3`,
     `Fix 2`); the times give way first, then the counts, and what gave way is on a dim line under the track
     (`Test 16m · Land 16m`), so no measured time or count is lost. A lint fix before a review, after the build, is
     on Build: `▶ Build · lint fix` while it runs, then `✓ Build 16m · lint fixed`. A lint fix before the landing,
     or before a review after a fix, is a Fix step: `▶ Fix 2: lint findings`. A lint fix before a review after a
     rebuild is on Land: `▶ Land · lint fix`.
  4. The round (`round 1 of 3`), each finished round's verdict with its counts by level, and, right-aligned, the
     measured time in the step it is in (`fixing 2m`, `pushing 51s`, `push failed 3m`). For **Test: getting ready**,
     the line shows what the card is doing, such as `lint`, with no time. **Land: getting ready** keeps the time.
  A card carried by a running push stays on the belt with Push in progress until main is pushed and its issue closed.
  A card that lands after the running push started is `unpushed`, so its Push step stays `todo` (not in progress).
  With the
  rule "Push on landing" Off, a landed card that is not pushed is not on the belt: LANDED TODAY shows it. A card
  whose build session asked you a decision has no step lit, and its step reads `waiting for your decision` until
  you answer. A Push
  that failed adds a fifth line, `✗` and the reason (the push's error, or that GitHub kept the issue open), cut to
  the width. From the live feed, while a step runs, a dim line follows: what it is doing now, its turns and the
  seconds since its last output (`now Running tests · 3 turns · last output 6s ago`). The Test step runs no model,
  so in place of its turns it shows how far the tests are: `142 of 205 tests · 2 failed · last output 23s ago`; while
  the feed gives no test count, the test files run (`3 of 6 test files`); with neither, only its last output. The
  list that the run got comes first: `changed: 7 files`.
  Under the cards, a line for the push of each project. While the push runs: the commit, what runs and since when,
  its process and the time it has run (`push on a1b2c3d4e5f6: pre-push hook running since 4:37 AM · pid 4242 · 3m`;
  before the hook, `Getting the worktree ready`, `Choosing the test files`, `Checking which test files can be skipped`,
  `tests before the push running`, then `Checking failures` and `Finding the cause` if needed,
  then `getting the push ready (worktree, dependencies, test
  slot)`; after a failed `git push`, `git push ended, finishing the
  push`; after the remote has the commit, `pushed, waiting for GitHub`), then the newest line of the hook's output, or
  its `N/M passed` line. A part that does not fit the width goes on to the
  next line, and a long log path continues over lines. A push whose process is gone and that did
  not end shows as stale, with its log (`✗ push on a1b2c3d4e5f6 is stale: … · Log: <path>`). For an hour after a push
  ends, and while a failed push leaves landed commits not pushed, the line gives its result: `✓ Push now of
  a1b2c3d4e5f6 passed 2m ago`, or `✗` with the failed test and the log, or `Push now started no push` and why. When
  main is still ahead of the remote after it, the line says so (`main is still 1 commit ahead of the remote`). The
  log is in the state folder ([Push](cards.md#push)).
- **QUEUE**: `next 5 of 9`: the next five, numbered, the title cut to fit, the priority right-aligned (with
  `follow-up` and `retried`); the issues that wait on another; the count of cards with no GitHub issue. With a
  follow-up card to build next or held, `· follow-up cards: 2 to build next · 1 held` follows, then the next five
  follow-up cards to build, numbered in the order Conveyor picks them (a card you pinned first). Each row shows the
  words of the card's finding, with no level tag and no file, and its level right-aligned. With more than five,
  `+2 more follow-up cards` follows. Then the held-back line (`held back: 1 P0 · 1 P1`),
  which goes on to more lines when it does not fit, so no count is lost. A reason too wide for one line goes on to
  more lines at its spaces, so no part of it is lost. A word wider than the line breaks between whole characters.
  With the rule "Push on landing" Off, `landed, not pushed:` follows, with each open issue whose card landed and
  that waits for the push, from today or an earlier day.
- **BUILT, WAITING FOR YOUR PROD DEPLOY**: the open issues labeled `awaiting-deploy`, which the loop never picks,
  with how long each has carried the label. Shown only when there is one.
- **LANDED TODAY**: the count of every card landed today and the day's cost in the heading; under it, the most
  recent cards, and `+N more` for the rest. Per card the time it landed, `✓`, the issue and short
  title, the last verdict and its round (`NO-GO r3`), and its cost (`pushing` while the push runs, `Landed, waiting for Push landed` with that rule Off, `not pushed`,
  `issue open` when GitHub did not close it); beneath, when it was picked up, its overall time to the landing and the
  follow-ups it filed, with those a `FILE: ` answer filed last. A follow-up card with no GitHub issue shows as its card
  ID (`↳ 3 follow-ups: #13 #14 c20261208T171000-bookstore-0`). A list too wide for one line goes on lines of its own,
  so a card ID stays whole if it fits the pane. A cost with a gap that has no room on its line shows as
  `$4.10+`, with the dollars and the gap on a line under it. A text in place of the cost (such as
  `Landed, waiting for Push landed`) that has no room beside the issue is left out, so the issue stays on its row;
  whenever a push or wait status takes the cost's place, the card's cost still shows on a line under its row.
- **The measurements of a card**, in `/pulse` under each card that needs you, the same fields as the Board's per-card
  detail, less two that only the Board shows (what the card waited on in the queue, with the time under each cause,
  and the card whose landing broke main), in two lines: where its time went (`lead`, `cycle`, `queued`, `slot wait`, `build`, `review`, `fix`,
  `tests`, `landing`, `to push`, `waiting on you`), then what it made and cost (files and lines changed, findings by
  level, reviews, rebuilds, retries, follow-up depth, follow-ups filed, weekly limit points, tokens, dollars, and why
  it is blocked, for example `proof check` or `session failed`), then one line a finished step (its seconds, tokens, dollars, model, findings, tests and the
  session's own stats; a step with no price says why, `not priced: no model recorded`). A reading that was not taken
  reads `missing`, never 0; a snapshot from before the measurements shows none of these lines. Not in the pane. The header's `today` is the priced steps' dollars, with `+ N steps not priced` when some are left out, and `~` before them when one of them is an estimate.
- **FAST LANE**: the lane's open change (commits ahead of the default branch, uncommitted files) and its card: on the
  belt with its step, needing you, landed, or not landed. When the board is a live feed's that does not show this
  checkout's project as its own, the card is not shown.
- **RESEARCH LANE**: working or idle, with the time of its last activity.

A lane with no worktree on this machine is not shown: not in `/pulse` and not in the pane.

`/pulse` prints all of it in full. A card of the session's own project shows its issue alone; a card of any other
project carries its project's name (`widgetshop#12`). In a checkout that no record names, every card carries its
project's name.
A loop that is not picking says so after `/pulse` in the header (`shop paused`, `shop stopped`, `shop paused by guard`, `shop: no loop process`), from the snapshot's health, so
`conveyor.sh control pause` or `stop` shows there; a running loop adds nothing. A loop that paused itself, after a
sign-in failed, shows the reason after the state (`shop paused: build: Claude Code's own sign-in expired; ...`).
A loop with too little free disk in the card folder shows `shop paused: free disk 2.4 GB under the 3 GB floor`
([Configuration](configuration.md), `tunables.minFreeDiskGb`).

### Estimates and gaps

A card's cost is the sum of the costs of its steps. Each step is priced from the tokens it used, at the price of its
model. A running step uses the project's prices from the latest snapshot. If you remove a price, the next snapshot
uses the built-in price for that model, if it has one.

Sometimes the tokens of a step cannot be read in full, for example when a review times out before its turn
ends. Such a step gets an estimate, and `/pulse` puts `~` before the dollars (`~$4.12`):

- When the step counted some of its tokens, the estimate is those tokens at the price of the model that used them. The
  real cost can be higher.
- When the step counted no tokens, the estimate is the median cost of the steps of the same kind (build, review, fix)
  that ran on the same model in the last 30 days and have an exact price. A step with an estimate, or with no price,
  is not one of them.

Some of these steps cannot get an estimate: their model has no price, or no step of their kind with an exact price ran
on their model in those 30 days. A step that counted some tokens never gets the median: when its model has no price,
it gets no estimate. Such a step has no price. The card then shows the dollars of its priced steps and the gap:
`$4.10 + 1 step not priced`. Those dollars do not include the steps with no price. The header's `today` and the `LANDED TODAY`
heading show the day in the same way. When the header's `today` has no room beside `/pulse` and the state of a loop
that is not picking, it shows as `today $4.10+`, and the dollars and the gap go on a line under it. When `today $4.10+`
has no room there either, `today` and its dollars go on a line of their own under `/pulse`. In a pane too
narrow for that text, it shows as `$4.10 + 1 not priced`.

## The pane

The pane shows the board as tables, from top to bottom. A line that is wider than the pane is cut, unless
this page says that it wraps. Before the first fetch answers, the pane shows `pulse: reading the Conveyor snapshot`.
Some lines wrap at their spaces when they are wider than the pane. These are that message, a line about what could
not be read, a fetch error and the snapshot age note. These wrap too, so no number or count is cut:

- The pass line of a whole-suite run that runs failed cases again goes on a line of its own. On a very narrow pane,
  `failed cases again:` and the pass go on two lines.
- The counts line of a whole-suite run (`1204 cases done · 0 failures`) and the progress line of a pass that runs
  failed cases again break between their counts onto more lines.
- In PICK ORDER, a parent's title goes on lines under its row when its counts leave it no room. Counts that are too
  wide for the `Parts` column (a narrow pane) break at their spaces onto lines under it. A dependency's
  state under `Requires` breaks at its spaces. When a long project name leaves too little room beside the issue ID,
  the counts, the title and the states go on lines under the ID, indented by two spaces.
- In QUEUE, the `follow-up` and `retried` flags go on a line under the row when they leave the title no room. When
  more than one project has waiting issues, each issue they wait for shows its project name.

A word wider than the pane breaks between whole characters.

- **The head**: `/pulse` as a filled label, the Conveyor host in bold and, on the right, `DAY SPEND` and the dollars
  today. The label and the host are not cut for the dollars. When the pane is too narrow for all of it, the dollars
  show without `DAY SPEND`. When it is narrower still, a gap shows as `+` after the dollars (`$4.10+`), and the
  dollars and the gap go on a line under the head. When `$4.10+` does not fit next to the host, the dollars show only
  on the line under the head. With no gap, the dollars move there in the same way when they do not fit next to the
  host (`$4.50`).
  The head also shows the cards and the dollars per running hour of the last 24 hours, the same figures as the METRICS
  lines: `1.38 / h Cards / running h · $6.12 / h Cost / running h`, or `–` for 24 hours with no running hour. With one
  project, they show before `DAY SPEND` when the head has room for them. If not, they show under the head and wrap
  between the figures. A figure wider than the pane breaks between its words. With more than one project in the host
  file, the figures of each project start on a new line under the head, with the project name first, also when only
  one project has figures or a snapshot cannot be read. A project whose snapshot has no
  rates shows no figures.
- **The count band**, between two rules: `4 ON BELT · 0 READY · 5 WAITING · 0 NEEDS YOU`. `READY` counts the issues
  that the loop can pick now. An issue that waits for a release is not in this count. `WAITING` counts the issues that wait on another card.
  While cards wait in an open landing pull request, their sum across all projects shows between `WAITING` and `NEEDS YOU` as `TO MERGE` (for example, `35 TO MERGE`). It shows while the belt runs, while it is empty and while it is stopped or paused. With zero cards or no open landing pull request, it does not show.
  When the line is wider than the pane, the dots lose their spaces. When it is still too wide, four counts wrap to two
  lines: `ON BELT` and `READY` on the first, `WAITING` and `NEEDS YOU` on the second. With `TO MERGE`, the band wraps between whole counts on as many lines as it needs. No count is cut off.
  With an open follow-up, the follow-ups figures of the `/pulse` head show on a line of their own under the band
  (`follow-ups 6 (2 on the belt · 2 queued · 1 held)`), and wrap between whole figures.
- **The tabs**, under the count band: `Board`, the actions tab, `On the belt`, `Needs you` and `Landed`. The pane
  opens on Board in each session. Click a tab, or press `1` (Board), `2` (the actions tab), `3` (On the belt), `4`
  (Needs you) or `5` (Landed) while the pane has the focus. Each tab has its key after it in dim text. Three tabs show
  a count after their name: `On the belt · 15` (cards on the belt), `Needs you · 2` (cards that need you) and
  `Landed · 7` (cards landed today). When the tabs do not fit on one line, the pane shows the tab you are on and a
  `+4 more` button. When those two do not fit side by side, `+4 more` goes on the line under the tab. Press `+4 more`
  to see the other four tabs, one a line, under it. Press it again, or pick a tab, to hide them. In the terminal, the keys `1` to `5` work when those tabs are hidden too. When a tab's key does not fit next to it, the key goes
  on the line under it.
  Board shows the parts below, except ON THE BELT. On the belt shows GITHUB ACTIONS (when active) and ON THE BELT. Needs you shows each card of the
  `NEEDS YOU` lines of Board as a card you press ([The Needs you tab](#the-needs-you-tab)). Landed shows `LANDED TODAY` with each landed card that the snapshot holds, not only the five most
  recent. The snapshot holds only the most recent cards: when more landed today, a `+<n> more` line under the cards
  counts them. The actions tab shows the parts in [The actions tab](#the-actions-tab).
  In the terminal, the head, the count band and the tabs stay at the top of the pane. The part under the tabs
  scrolls: press PgUp or PgDn while the pane has the focus. Each tab but the actions tab keeps its scroll place when
  you go to another tab and back: Needs you opens at the top of the card that was at the top. The actions tab opens at
  its top. A dim line under that part says so: it starts `PgUp PgDn scroll`, and says that the tab keeps its
  place when you go to the actions tab and back. In the Code tab of Claude Desktop, the whole pane scrolls, with the
  head and the tabs, and that line does not show.
- **The status line**: the Foreman's state (`Foreman listening`, or `Foreman not listening` with the reason), a loop
  that is not picking (`shop paused`), and on the right `! 2 plugin problems` when the Foreman noted some. The count
  holds only the problems that are not filed yet. When the Foreman says that a problem was filed (`filed as #<n>`),
  the problem leaves the count. A line in the file that already has `filed as #<n>`, `filed as conveyor-belt #<n>`,
  or `filed as <owner>/conveyor-belt#<n>` (with words before its evidence) is not counted; an issue of another
  repository stays in the count.
  When Pulse shows more than one Foreman, each starts on a new line with its project names, then its state
  and the reason if it is not listening.
- **`[ Machine details ]`**: closed at first. Click it, or press `m` while the pane has the focus, to open or close it.
  It shows the session that has the Foreman role, the waiter and the watchers, the link to the plugin problems file,
  the test map line and the weekly limit. When the link is wider than the pane, the pane shows `its file: see /pulse`
  in its place. `/pulse` and the pane in Claude Desktop show the whole link.
- The old-engine line and the whole-suite line, when there is one (while it runs, a second line with its counts, or the progress of the pass that runs failed cases again, when it has some), and the cards that need you, one line each. Then `FOREMAN HAS IT`, one line for each card that the Foreman works on, with its note. `NEEDS YOU` in the count band does not count these cards. Then `GITHUB ACTIONS`, hidden when idle, with each open, failed, recently finished, or drop-in `*-job.json` run across your projects (its tag, project name when there is more than one, title, short commit, live clock, 10-cell bar, detail, and wrapped `https://` link).
- **ON THE BELT**, in the On the belt tab (under `GITHUB ACTIONS` when active): the same heading for each project as in `/pulse`, own project first and a
  blank line between two projects, with the dim line of each other project after the last heading. Under each
  heading, each card of that project shows its title line, as in `/pulse`, and under it the step line on one
  line (plus GitHub progress, failure detail, and link lines when the card waits on or fixes a GitHub check): a spinner, the name of the step that runs and where the card is in its steps
  (`Review · step 2 of 6 · round 1`), then a bar of 10 cells for the steps done (`▰▰▱▱▱▱▱▱▱▱`). A project with the
  rule "Skip the Test step" on counts 5 steps. The steps done are the steps the track marks done or skipped. A card
  that waits for your decision or for another card, or whose Push failed, shows the same text with no spinner.
  **Test: getting ready** has no spinner. **Land: getting ready** keeps its spinner. In a
  narrow pane the text is cut with `…` first, and the bar shows only when it fits whole beside the step's name.
  When the step has run 10 minutes or more, the line shows in the warning color, so a card that is slow or stuck
  stands out. In the Code tab of Claude Desktop, the step line is one native bar of the steps done, with the step's
  name, `step 2 of 6` and no spinner. With no card on the belt, the line under the head is `the belt is empty`.
- **BUILD MATRIX**: on the right, the project and its slots in use against the builder cap (`bookstore · 3/4
  slots`; the same count as the `ON THE BELT` head). When cards on the belt wait and do
  no work (for another card, for main to change, for the machine's hold or for their CLI to come back), the number of these cards comes after the slots: `bookstore · 4/4
  slots · 2 waiting`. With no waiting card, the header has no waiting count. In a narrow pane where the count does not
  fit, the header, the dim line of each other project and the legend show no waiting count and no `‖ waiting`. One row for each card on the belt: the issue (`#486`; a part of a parent issue `#636 of #647`). When the ID of a part
  with its parent is wider than 12 columns, the row shows the issue alone (`#1373`, not `#1373 of #1372`). A card with no issue shows its kind and its parent:
  `fu #1571` for a review follow-up of #1571, `sp #1453 (2/3)` for part 2 of the 3 parts of a split of #1453
  (`sp #1453` when the snapshot does not give the part's place in the split, or when the ID with its `(n/of)` is wider
  than 16 columns), `red <commit>` (the
  first 7 characters of the commit) for a fix of a red main, and `test <file>` for a card of the Tests page (the
  test file's name, without its folder and extension, cut to fit the column). Any other card with no issue shows `card <N>`, with the number its
  card id ends in, or `card` when it ends in no number or in `-0`. The same ID shows in WORKER ACTIVITY (a narrow wait row there can leave out
  the parent issue, below),
  LANDED TODAY, the lists of cards that need you and the toasts. After the ID: one column for each step (`B R F T L P`: Build,
  Review, Fix, Test, Land, Push; a project with the rule Skip the Test step on has no `T` column), its overall time (`Age`), its cost and, last, its short title (`Title`; a review follow-up shows its finding there, as the file's name and line and the finding's text, with no `[P1]` or `[E2]` tag; a fix card of a red main shows its name, `Main is red (<commit>)`). The title
  uses the remaining width of the row, and a title that is too long ends in `…`. A step shows a spinner while it runs
  (`◐`, which turns `◐ ◓ ◑ ◒` once a second with `motion` on, as the WORKER ACTIVITY mark does),
  `‖` while the card waits for another card, `✓` when it is done, `✗` when it failed and `·` when the card did not get to it (Fix after a GO, too). A dim
  legend is under the table. With the rule Land as set to `pr`, a card in the open landing pull request is off the
  belt and has no row, until the pull request is merged. This includes a card that the pull request took over from one
  closed unmerged. A card on the belt in Push has not been pushed yet, and keeps its
  row with the spinner. The header counts the cards in the pull request after the slots,
  `bookstore · 1/4 slots · 21 wait for PR #1962`, and does not count them as building. Each project with cards on the belt has its own matrix. Each other project of the
  machine has one dim line with its name, its slots and its waiting count. `Cost` is shown when the ID, the steps and
  `Cost` fit in the row, and `Age` only when the row has room for it after that. A row too narrow for `Cost` shows
  no `Cost`, and still shows `Age` when `Age` fits. When fewer than 6 columns are left after the other columns, the title is not shown. When a step of the card has no price, its
  cost shows as `$4.10+`, and the line under the row shows the dollars and the gap: `$4.10 + 1 step not priced`.
  When `Cost` is not shown, the cost of each card goes on the line under its row.
- **WORKER ACTIVITY** shows each card's mark, issue, step and current action, such as **Review 2 · Reading push.sh**.
  The time on the right shows how long the action has run. After five minutes without output, a warning shows how
  long the worker has been silent. Each step shows **Starting** until the worker reports an action.
  After tests fail, for example, the next fix starts with **Fix · Starting**.
  Before its tests run, a card in its Test step shows **running product checks**, **running project checks** or
  **running test selection**.
  In its Test step, a card with test counts shows a bar of its tests done of all: `▰▰▰▰▰▰▰▰▱▱ 72/89 · 3 failed`. A card
  with only test file counts shows a bar of its test files run of all: `▰▰▰▱▱▱▱▱▱▱ 3/9 files`. This bar needs a total of
  test files above 0. A card with neither, or with test files run and no known total, shows its command or its step.
- **PICK ORDER**: on the right, `next 5 of 7` when more than five issues are ready, else how many the loop can pick now
  (`2 ready`). An issue that waits for a release is not in this count. A `+` after the count (`next 5 of 7+`, `2+ ready`)
  means a project has more ready issues than the ones it lists, which are at most ten. While a release holds every
  issue past them, the count has no `+`.
  Under it, the next five issues in pick order, numbered: first the ones the loop can pick, then the ones that wait for
  a release,
  each with its issue (and project when the pane shows more than one), its title cut to fit and its priority
  right-aligned (`P0` and `P1` in the needs-you color), then `follow-up` or `retried` when it is one. An issue the
  machine holds back says why on a line under it (`waiting for a machine slot: …`). An issue that waits for a
  release ([Releases](releases.md)) says `waits for release <version>` on a line under it. Then, under `Parent` and
  `Parts`, one row for each open parent issue: its number, its parts done of all (`8 of 9 done`), the parts in flight
  and its title. A part is done when its issue is closed, or when its card landed and no card of it (a follow-up or a
  slice) is still open. When some done parts are still open on GitHub, the row says how many: `8 of 9 done, 5 not
  closed yet`. With the rule Land as `pr`, such a part closes when its pull request is merged. The Board shows the
  same count. Then two columns, `Waiting` and
  `Requires`: each issue that waits on other issues and is not forced, and the issues it waits for (`#489  #485  #486  #487  #488`), in
  the order that the loop picks them. When the issues it waits for do not fit on one line, they go on to more lines
  under `Requires`, so none is lost. An issue that its `Depends on` line holds ([Issues](commands.md)) is a row too,
  with `a Depends on line not in the form Depends on: #N` under `Requires`. Such a line is a `Depends on:` line that is
  not a list of issues and not one card ID (`Depends on: #12 13`), or a line that names a `#N` in a near form (`Depends on #12`). A list
  such as `Depends on: #7, #9` is correct and shows no such row. Correct the held line in the issue. In QUEUE, when every issue
  waits on another, the line says `no issue can be picked: waiting for` and the issues they wait on. A card with no
  GitHub issue can still be picked then. With nothing ready and
  nothing waiting it reads `the queue is empty`, and with a queue GitHub did not list, `not read: GitHub did not list the
  issues`. Then the count of cards with no GitHub issue, and the follow-up cards to build next, as under QUEUE in
  `/pulse`. The held-back line follows. Such issues count there as `bad Depends on` (`held back: 1 bad Depends on ·
  96 held`), together, and the text of the line does not show. When its counts do not fit on one line, they go on
  to more lines, so none is lost. A reason too wide for one line goes on to more lines at its spaces. A word wider
  than the line breaks between whole characters.
- **LANDED TODAY · 20**: the count of every card landed today; on the right, `5 most recent of 20`. One row for each of the five most recent cards: the time
  it landed, `✓`, the issue and its title, and on the right the last verdict and its round, then its cost (or
  `pushing`, `issue open` or `not pushed`): `2:41 PM ✓ #2863 Snapshot rebuild records why it was killed  GO r2  $4.20`.
  The verdict is green for `GO` and in the warning color for any other verdict (`NO-GO r1`). It is the same text
  as in `/pulse`. A card with no review shows no verdict. A title too long for the row is cut first. When the
  verdict and the cost do not both fit, the row shows the cost and leaves out the verdict. A card that still waits shows `waiting` there, and what it waits for (such as
  `Landed, waiting for Push landed`) on the line under its row. A card closed as already fixed shows `already fixed`
  before its cost, in the place of the verdict. The card of an issue that was split into parts shows `split, not built`
  there whenever it filed parts, even after those parts land. Such a card landed nothing, so the counts of landed cards
  leave it out. A card with a step that has no price shows `$4.10 + 1 step not priced` as its cost where the row
  has room for it; if not, it shows `$4.10+`, and `$4.10 + 1 step not priced` on the line under its row. When the
  pane has no room for the cost beside the issue, the cost (or what shows in its place) goes
  on the line under the row; when a push or wait status takes the cost's place, the card's cost still shows on a line
  under its row. For a card closed as already fixed, `already fixed  $0.40` goes on that line when it
  fits; if not, `already fixed` and the cost each take a line. A label too wide for that line (`split, not built` in a
  narrow pane) breaks at its spaces onto the next line, in the Board and Landed tabs alike, and is not cut.
- The Fast and Research lanes, and the lines about what could not be read. A line about what could not be read wraps
  at its spaces. A word wider than the line breaks between whole characters.

A section with nothing to show has one dim line: `nothing on the belt`, `nothing waiting`, `nothing landed today`.
The pane and `/pulse` write times of day in the form that the Board's **Time** setting gives, or the `time` setting
([Settings](#settings)).

### The Needs you tab

Each card that needs you is one card that you can press. The card shows the same lines as under `NEEDS YOU` on
Board. Press the card to open its buttons under it. Press it again to close them. The
buttons are the same as in [The actions tab](#the-actions-tab), and a button that asks for two presses asks for two
here too.

In the terminal, when a card has the focus (move it with Tab or a click), a letter presses the card's button:

| Key | Button |
| --- | --- |
| `a` | Approve |
| `d` | Decline |
| `r` | Retry |
| `f` | Fix |
| `h` | Hold |
| `c` | Close |

The letter opens the card, so a button that asks for two presses shows `Press a again: approve #2012`. Press the
letter again to do the action. The open card's buttons show their letters in dim text. Retry fresh has no letter.
When a button takes the card off the list (Hold or Close), its line stays under the cards, here and on the actions
tab, with its answer. After Hold, the line also has an `[ Undo ]` button. Close has no Undo.

When the board comes from the Board's live feed, an action on a card goes only to the computer and main checkout
where the feed read the card. When the host file reads that project on another computer or in another checkout,
nothing is sent, and the line names the two places. When the project's engine is too old to make this check, nothing
is sent, and the line says to use the Board. If the check for action support fails, the line gives the reason.
Try the action again to repeat the check.

A card that waits for your yes to a visible change shows two pictures, side by side when the pane is wide enough:
Before, the screen at the card's base commit, and After, the screen with the card's change. They are the first
Before and After pair that the card kept for its current change. Where a picture cannot show, its text shows in
its place: `Before: 4958fb6` (the base commit) or `After: the card's change`. `Before: none taken` shows when the
snapshot gives no base commit. When the card kept no pictures, as in a project that takes no screenshots, the two
texts show. That text shows when the picture is not there, while it is copied, when it is not a PNG file, when it is over 4096 pixels on a side, and when the
pictures on the tab are over 2 MiB together. When the snapshots come from a build machine, each picture is copied
first to `~/.cache/conveyor/units/<card>/`. Only your user can read the copy. If the mod cannot get or read a
picture, it shows the reason below the picture's text. It tries again a minute later.

### The actions tab

The actions tab has the actions of the Board's Overview, in three parts. A blank line comes before the title of each
part:

```
CONTROLS
bookstore  running [ Pause after current ] p [ Stop now: requeue 1 ] s
gadgetlab  running [ Pause after current ] [ Stop now: requeue 0 ]
every project [ Pause all projects ] a

PUSH AND TESTS · bookstore
2 landed, not pushed [ Push landed ] l [ Push now ] n [ Push anyway ] w
full test suite [ Run full test suite ] t passed 2h 0m ago
pull request #2011 · 2 [ Merge the pull request ] g

PUSH AND TESTS · gadgetlab
1 landed, not pushed [ Push landed ] [ Push now ]
full test suite [ Run full test suite ] passed 5h 0m ago

NEEDS YOU
#2012 waits for your yes: Fast lane [ Approve ] [ Decline ]
  a condition or a reason: on the Board
#2006 blocked failed at Test (step 4 of 6) after 12m
  [ Retry ] [ Hold ] [ Close ]
```

- **CONTROLS**: one line for each project of the host file, with its state. The buttons follow the project's
  control mode, as on the Board. A project set to run has `[ Pause after current ]` and `[ Stop now: requeue 3 ]`,
  also when its picks are held, for example by low disk space. The number is the cards in progress that go back to
  the queue. A card that Stop now leaves running is not in it. A paused project has `[ Resume ]` and Stop now. A
  stopped project has `[ Resume ]` only. After the projects, the line `every project` has `[ Pause all projects ]`, or
  `[ Resume all projects ]` when the machine is paused.
- **PUSH AND TESTS · bookstore**: one block for the session's own project, which always shows, then one for each other
  project that has something to act on, in the order of **CONTROLS**. That is landed cards not pushed, a push count
  that Conveyor cannot read, an open pull request, a release that can go without tests, or release notes not released.
  Each button acts on the project of its block. For another project, the second press names the project, for example
  `Click again: push now gadgetlab, with no full suite run`. The buttons of another project
  go only to the computer and main checkout where Pulse read that project. If the host file names another checkout
  between two presses, nothing is sent. When the project of the session runs an older engine that does not name the
  checkout, the line says `Not done` and tells you to use the Board. When a press leaves
  that project with nothing more to act on, its block goes, and the answer shows under **CONTROLS** with the project's
  name. When Pulse cannot read the snapshot of the session's project, or the live feed has that project only at another
  checkout, its block says `not read` and has no buttons. A
  row of another project also says `not read`, and has no buttons, when its snapshot does not give the landed cards
  not pushed or the test runs.
  A block starts with the count of landed cards not pushed, with `[ Push landed ]` and `[ Push now ]` when the count
  is above 0. `[ Push anyway ]` shows beside them while a push runs its tests and after a push failed, also for the full test run of Push landed. Its first press gives the number of landed commits and the failed tests, or says that the
  tests did not end. After a full test run ends, it names each failed test file once, and leaves out a file when all its
  failed tests passed when they ran again. The second press pushes those commits with no tests. When a card landed that the page does not show yet,
  nothing is pushed. Then `[ Run full test suite ]` with the state of
  the suite that started last, including a release suite. If a full test has no start time, Conveyor uses its end time.
  The age starts when the run ends. For a pass the release kept, the age starts when that suite began.
  A stop while Conveyor drafts release notes leaves the last suite result in view.
  Push landed and Run full test suite show only when the project has a full test suite and no
  full run is going on. Then `[ Merge the pull request ]`, only while the rule Land as `pr` has an open pull request.
  When remote checks are not green (or when an older remote engine omits the remote check status), the row adds the
  check status, the note "GitHub blocks this only if the check is required there.", and a run or commit checks link
  when available. `[ Merge the pull request ]` stays available.
  With no open pull request, a remote checks row shows when checks after a push are pending, failed, missing, or
  unavailable, with a link when available. For a GitHub Enterprise repository without `tracker.host` in its pack,
  direct SSH fetch reads `GH_HOST` from the build host to build that commit link.
  Then `release <version>` with `[ Release without tests ]`, while the project's last release run is not released,
  its version is higher than the newest tag and its release step does not run. It does not show while the ended run
  still holds the release lock as it cleans up.
  It sends `conveyor.sh release-run skip <version>`, as the Board's Release panel does.
  Then `Release notes <version>` with a Board address after it, while the state folder has a release notes draft of
  a version higher than the newest tag. The line names the highest such version. The address is
  `https://localhost:<port>/?notesOf=<project>&notes=<version>#release-notes`, which this machine's browser opens.
  Open it to read and edit the notes on the Board's Release panel ([The Board](board.md#release)): the page goes
  to the notes under step 1. After the release, the line is gone.
- **GITHUB ACTIONS**: shows active GitHub Actions runs across your projects below **NEEDS YOU** (and above
  **ON THE BELT** in `/pulse` and **BUILD MATRIX** on the side pane Board tab) when any project has an open run, a
  failed run, a run finished in the last 10 minutes, or a drop-in job file (`*-job.json`). When none apply, the band
  hides. Idle green remote checks stay off this band. Each row uses native styled runs, a 10-cell bar for job,
  machine, or check counts, and wrapped `https://` links so narrow panes and the Claude Desktop Code tab stay readable.
  Clocks and the 10-minute expiry update on the 1-second tick even when the belt is empty.
  In `/pulse`, the side pane (**Board** and **On the belt** tabs), and **Worker activity**, a card that waits on
  GitHub or fixes a failed check shows inline job progress, workflow name, fix details, and a wrapped link.
  **Push** lines show inline **Remote checks** and **Repair** rows whenever remote checks are on beyond `none`, also
  when no push ran within the last hour.
- **NEEDS YOU**: each card that needs you, with the buttons the Board gives it. A blocked card has
  `[ Retry ]`, `[ Retry fresh ]` (a split part that waits on no other part), `[ Fix ]` (when the card has a GitHub
  issue and Conveyor has a fix for its reason), `[ Hold ]` (when the card has a GitHub issue) and `[ Close ]`.
  On the **Push** row, `[ Retry ]` and `[ Close ]` act on the blocked fix card. If the fix needs your
  approval, use `[ Approve ]` or `[ Decline ]` on its approval row.
  When the push failed a check, the line says to land a fix for that check on main first. Conveyor then pushes again
  if Push on landing is on. If it is off, use `[ Push now ]`. When the fix card for that check has landed, the line
  says the fix is on main and tells you to use `[ Push now ]`.
  A visible change has `[ Approve ]` and `[ Decline ]`. To add a condition or a reason, use the Board. A held
  pipeline change has `[ Queue ]` and `[ Close ]`. On the live feed's board, these go only to the computer and main
  checkout where the feed read the change, as a card's actions do.

A blocked card under NEEDS YOU is one short line, then its buttons together on the next line, indented. The line
names the step the card failed at and how long that step ran, when the snapshot gives them. Else it has the first
sentence of the block reason, with no markdown marks. The line is cut at the pane's width. The whole reason is on the
Board:

```
#2006 blocked failed at Test (step 4 of 6) after 12m
  [ Retry ] [ Hold ] [ Close ]
```

After one press, a button of this line shows its full prompt when the buttons still fit on one line. When they do not
fit, the button shows only `Click again`, and what the second press does goes under the buttons. When `Click again`
does not fit either, it is cut short (`Click…`, down to one character and `…`). When the row still does not fit on
one line (for example, when a blocked split part also has `[ Retry fresh ]`), the buttons wrap. In a pane under 30
columns wide, each button has a line of its own, as on the other lines.

Any other line starts with its text, then its buttons. A button of the line with a key has the key after it in dim
text, for example `[ Pause after current ] p`. The `[ Undo ]` of a done line does not show its key, `u`. One space
comes between the parts:

```
bookstore  running [ Pause after current ] p [ Stop now: requeue 1 ] s
```

A project's line under CONTROLS keeps its buttons on the line with its name. When they do not fit, the button labels
are cut to the width of the pane, the last label first, and each key stays:

```
gadgetlab  running [ Pause after current ] [ Stop now:… ]
```

When a button on that line waits for its second press, the buttons are not cut to stay beside the project name.
The armed button shows its full prompt when it fits the pane. When the pane is too narrow for the full prompt, it
reads `Press s again` (`Click again` for another project), and a line under the row says what the second press does.
The buttons stay beside the project name when they all fit on that line, and move to the next line as on the other
lines when they do not. When the labels do not fit even when cut to one letter, or the pane is under 30 columns wide,
the buttons go on the next line as on the other lines.

On the other lines, when the buttons do not fit after the text, they go together on the next line, indented. When
they do not all fit there, the next buttons go on one more line. Dim text after the buttons, for example the last result of the full
suite, goes on the next line, indented, when it does not fit; the buttons stay. In a pane under 30 columns wide, each
button has a line of its own. When a button and its key do not fit there after the indent, the line has no indent, and
when they still do not fit, the key goes on the line under the button. A button label wider than the pane is cut.

Each press sends the same command as the Board's button. The pane does not show the buttons that a card has in On
the belt on the Board: Skip tests, land, Skip tests, fix, Stop, keep work and Start over ([The Board](board.md)). The
file `.claude/dashboard/actions.json` sets which actions take two presses, the Undo of each action and its key:

- Stop now, Push landed, Push now, Push anyway, Run full test suite, Merge, Release without tests, Retry, Retry fresh, Fix,
  Close, Approve and Decline take two presses. After the first press the button reads `Press s again: stop now and requeue 3 cards`. A button
  with no key reads `Click again: ...`. When the pane is too narrow for this, the button reads `Press s again` (or
  `Click again`), and a line under the whole row, after all of its buttons and text, says what the second press does.
  After 5 seconds with no second press, the button forgets the first press.
  When the number of cards Stop now requeues changes after the first press, the next press sends nothing and asks
  again with the new number.
- Pause, Resume, Pause all projects, Resume all projects, Hold and Queue take one press. The line that says it was
  done has `[ Undo ]`. The key `u` presses the newest Undo, when it is of the session's own project.
- While the action is sent, the line shows `Sending…`. Then it shows what was done, or `Not done:` and the answer of
  the build machine. When the action takes the card off the list (Hold, Queue or Close), its line stays with its
  answer and its `[ Undo ]`.

The keys work only on the actions tab, while the pane has the focus, and only for the session's own project: `p`
Pause or Resume, `s` Stop now, `a` Pause all projects, `l` Push landed, `n` Push now, `w` Push anyway, `t` Run full test suite, `g`
Merge and `u` Undo. Another project's buttons and the buttons of a card take a click. When
`.claude/dashboard/actions.json` cannot be read, the tab shows a line that names the line of the file that is wrong,
and no buttons. When the Board's list of fixes in `.claude/dashboard/parts/needs-actions.js` cannot be read, the tab shows
a line that names the line, and no `[ Fix ]`.

### Your own keys

In the terminal you can give three actions your own keys. Each action has no key until you set one in `/config`,
under the plugin:

- `unitsOpen`: `conveyor-belt:units.open` opens the pane, the same as `/pulse pane on`.
- `unitsPushNow`: `conveyor-belt:units.pushNow` presses `[ Push now ]` of the session's own project.
- `unitsPauseAfterCurrent`: `conveyor-belt:units.pauseAfterCurrent` presses `[ Pause after current ]` of the
  session's own project.

Each setting is a chord of two keys that ends in a letter, for example `ctrl+x u`, `ctrl+x p` and `ctrl+x n`. Claude
Code gives the plugin only a chord that nothing binds, so do not put the chord in `~/.claude/keybindings.json`. A
line for it there, `command:` or `null` too, keeps the key from the plugin. The first key of the chord must start a chord that
Claude Code binds at the chat prompt, in the `Global` or `Chat` context. `ctrl+x` does. A line set to `null` does not start a chord. In the `Global`
or `Chat` context, it also removes the action of an earlier line or a default for the same chord. A line in another
context does not start a chord at the chat prompt. When a setting is not such a chord, two settings have the same chord, Claude Code
binds the chord, or no bound chord starts with its first key, that action has no key, and a toast says why. The
plugin reads `keybindings.json` when it loads, so a later change there gets no toast.

To start your chords with a key other than `ctrl+x`, bind a chord that starts with that key in
`~/.claude/keybindings.json`, in the `Chat` or `Global` context. In this example, `ctrl+k ctrl+t` shows the to-do
list, so `ctrl+k` starts a chord. Then `ctrl+k u`, `ctrl+k n` and `ctrl+k p` can be the three settings. The file has
no line for these three chords:

```json
{
  "bindings": [
    { "context": "Chat", "bindings": { "ctrl+k ctrl+t": "app:toggleTodos" } }
  ]
}
```

The keys work at the prompt. The pane does not have to be open or have the focus, and a session that starts with the
pane off reads the board when you press a key. With the pane off, a key that runs an action, not the open key, reads
your project's snapshot built new for it, also when the Board's live stream is up. Each key does the same
as a press of its button:

- `conveyor-belt:units.open` opens the pane at the first press.
- `conveyor-belt:units.pauseAfterCurrent` pauses at the first press, as its button does.
- `conveyor-belt:units.pushNow` takes two presses, as its button does. After the first press, a toast says
  `Push now: press the same keys again within 5 s to push now, with no full suite run`. A press of the key or of the
  pane's button in those 5 seconds sends it. The 5 seconds count to the time you press the key, also when the board
  read after it takes longer. One first press sends Push now one time only: another press after it was sent is a
  new first press.

A toast then shows what was done or `Not done:` and the answer, and the line on the actions tab shows it too. When the
actions tab has no such button for the session's own project now (for example nothing landed and not pushed, or the
project is paused), the key sends nothing and a toast says why. In Claude Desktop the keys do nothing: use the
right-click menu ([In Claude Desktop](#in-claude-desktop)).

## In Claude Desktop

In Claude Desktop's Chat tab, ask Claude for Conveyor's board. The `/pulse` card shows:

- Five figures: On belt, Ready, Waiting, Needs you and Day spend.
- Three tabs: **Needs you** with its count, **On the belt** with the count of cards on the belt, and **Landed** with
  the count of cards landed today. The card opens on Needs you. Click a tab, or move between them with the arrow
  keys, to show its list. On the belt lists each card with its step. Landed lists today's cards of all projects,
  newest first, each with `landed` or `closed` and its time.
- The first five cards of the tab, then `and N more` when there are more. As on the Board, a card that waits for
  your decision is one of them, with its question and `waits for your decision`. It shows first, with the cards
  that wait for your yes, and Needs you counts it.
- To the right of the text of a card that waits for your yes to a visible change, its Before and After pictures
  side by side (under the text when the card is narrow), the same pair as in [The Needs you tab](#the-needs-you-tab). When a picture cannot show, its text shows in its place:
  `Before: 4958fb6`, `Before: none taken` or `After: the card's change`. The text shows when the picture is not
  there, is not a PNG file or is over 400 KB. When the snapshots come from a build machine, each picture is copied
  first to `~/.cache/conveyor/units/<card>/`. A picture that did not come is asked for again a minute later.
- Two buttons. Open the board shows the whole board in a large view, with the belt, the queue and the waiting issues.
  Read again reads the board again. The card also reads it again every 30 seconds while you can see it.
- In the large view, each card on the belt has a thin bar of its steps done, with the text `Review · step 2 of 6`, and
  ` · round 1` when the card has a review round. The steps are counted as in the pane's ON THE BELT
  ([The pane](#the-pane)). When the step has run 10 minutes or more at the time of the read, the bar and its text show
  in the warning color. A card whose step is not known has no bar.
- In its head, **⤢ Expand** and **Colors**. ⤢ Expand moves the card to full screen, and from full screen back to
  where it was. Colors changes between the light and the dark theme. The card keeps your choice for the next time
  it opens. Until you choose, it uses the theme of your system.
- Out of the chat (in full screen), a **Metrics** section with the **24 hours** and **7 days** tabs (7 days shows
  first): **Cost by step**, **Time in each step, per landed card** (median and 90th percentile), **Per landed card, by
  model** (each model with its steps in brackets) and **By project**, with the same numbers as the Board's Metrics
  panel. With no card landed in the period, the time in each step shows `Median: none · 90th percentile: none`. A
  project whose snapshot was not read stays in By project, with `—` for its figures.
- A foot line with the time of the read. When a read fails, the card keeps the last board, and the foot line gives
  the time of the last good read and why the read failed. When no read has worked yet, the card shows no board, and
  the foot line says `no read has worked yet:` with why the read failed.

The card only reads: it has no buttons that act on a card. To approve, retry or close a card, use the Board or the
pane. Claude also gets the board as text, the head lines that `/pulse` shows.

To install it, run `conveyor.sh setup desktop` in your project's checkout. It writes the file
`conveyor-units.mcpb` in the `desktop` folder of the state folder. On macOS, it opens the file, and Claude Desktop
asks you to install it. On other systems, it prints the path of the file: open that file in Claude Desktop on the
same computer. The file needs Python 3.11 or newer, and the command stops when it cannot find it. The file has one
setting, the project checkout. Setup sets it to your project's main checkout. The file keeps the
`XDG_DATA_HOME` and `XDG_CONFIG_HOME` of the shell where you run the command, so Claude Desktop finds the engine and
the host file when you start it from the Dock. It also keeps the shell's `PATH`. On macOS, the command first adds the
Homebrew folders of the GNU tools to that `PATH` when they are not on it. Run the command again after you update the plugin or change one of
these variables.

The Code tab of Claude Desktop runs the plugin itself, with `/pulse` and the pane, the same as Claude Code. It does
not need this file. In the Code tab, the whole pane scrolls, and the head and the tabs do not stay at the top
([The pane](#the-pane)). The tabs are one row of buttons side by side, and the tab in use is the filled one. When they
do not fit the pane's width, the row shows the tab in use and `+4 more`, one under the other when the two do not fit
side by side: click `+4 more` to show the other tabs under it. The
Needs you tab shows each card as one button. A card that waits for your yes to a visible change also shows its Before
and After pictures, as in Claude Code
([The Needs you tab](#the-needs-you-tab)).

In place of [Your own keys](#your-own-keys), the Code tab adds a Conveyor group to the right-click menu, for the
session's own project. Each row of the group starts with `Conveyor ·`:

- `Conveyor · Push now`, `Conveyor · Pause after current` and `Conveyor · Stop now: requeue N`: the same as their
  buttons on the actions tab.
- `Conveyor · Open the Board`: opens the Board.

**Push now** and **Stop now** ask for a second click, as their buttons do. The first click only asks. Open the menu
again within 5 seconds: the row then reads `Click again:` and what it does. Click it to send the action. The second
click counts from when you click, also when the board takes longer than 5 seconds to read.

A row shows only when the actions tab has its button now. For example, **Push now** is not there when nothing landed
and was not pushed, and the rows of an action that is still out are not there until it answers. The menu works with
the pane off too. Then each menu reads the board when it opens and shows only **Open the Board** until that read
ends, and each click reads the board again before it sends. A toast shows what each click did.

A session keeps the plugin version it started with. After a plugin update, run `/reload-plugins`,
then `/clear`, to get the `/pulse` and the pane of the new version. When the session runs `v1.22.0` or later and a
newer version is installed, the session start tells you to do this. A session running an older plugin copy gives no
hint, because that copy does not run this check.

## Settings

`time`, in `/config` under the plugin: `12-hour` (`3:04 PM`, the default) or `24-hour` (`15:04`). When the Board runs on
this machine and you set its **Time** in Preferences, the pane uses the Board's setting in place of `time`, within a
minute. The pane uses the **Time** that a browser last sent. A browser sends its **Time** each time you set it, and
on opening the Board only one time: the first time, and only when its **Time** is not the default and the Board has
no **Time** from a browser yet.

The pane has its option in `/config`, under the plugin: `pane`, `auto`, `on` or `off`. `auto` is on in main, where the
Foreman runs, off in every other worktree (a card's, a lane's). The [pane commands](#in-claude-code) apply only to the current session.
For any other view, Claude Code shows how to use `/pulse` and the pane commands.

`unitsOpen`, `unitsPushNow` and `unitsPauseAfterCurrent`, in `/config` under the plugin, are the keys of three actions,
empty by default ([Your own keys](#your-own-keys)).

The toasts go with the pane: with the pane on, a toast shows when a card newly needs you (`#3861 needs your yes`,
`#3850 is blocked`) or lands (`#3860 landed`, `#3858 closed as already fixed`, `#3880 was split`). With the pane off, no toast shows.

With `pane` on, the pane opens when a session starts. Claude Code places a pane that opens by itself only in a wide
terminal. In a narrower one the pane waits, not drawn, and the session shows one line with the reason Claude Code gives
and says that `/pulse pane on` tries again. `/pulse pane on` places the pane at any width. `motion` (`off` by default, or `on`) turns the mark
of each card in the pane's WORKER ACTIVITY, and the cell of each running step in BUILD MATRIX, `◐ ◓ ◑ ◒` once a
second; off, the mark stands still.

## What it reads

One fetch a minute while the pane is on, and one each time `/pulse` is typed (a session with the pane off fetches
nothing until then); a `/pulse` typed while a fetch is still waiting to start starts none of its own.

How fast the views follow the belt: with the live feed (below) running, a change is in the views within about
2 seconds. With no live feed, the mod makes a short check every 5 seconds: for each record, one checksum of its
`cards.jsonl`, `control.json` and queue, of the step that each of its live cards (and each bug card's proof run)
is on now, and of file size and change time for `suite-actions-probe.json`, `github-checks/*-job.json`,
`github-checks/*-setup.json` and `release/{run,prep}.json`, all in one command (over `ssh` when the records are on
a build machine, through a connection that stays open between checks).
When a record's checksum changes, a fetch starts at once, and that record's snapshot is built new for it
(`conveyor.sh snapshot --fresh`), so a card started, a step, a landing or a block shows within about 5 seconds, plus
the time that build takes. If that fetch fails or brings no snapshot for the record, the mod tries again when
a checksum changes or at the next minute poll. When a project is pinned to an older engine
whose fetch script has no `stamp` mode or no `capabilities` subcommand (including v1.60.0), the mod skips this check for it.

The Foreman row follows the Foreman's folder at once: each second the mod looks at the write times of its role mark
(`session`), `waiter.pid`, `watchers.pid` and `watchers.down`, and when one of them changes it reads the Foreman line
alone and redraws the row. So a `/clear`, or a watcher that the waiter stops, shows within about a second, not at the
next fetch. A second with no change reads nothing.

The fetch is `hooks/units-fetch.sh`, run in the main checkout from the project's installed engine copy. When that
install is missing, `/pulse` falls back to the plugin's own copy. On this machine, if the project's commit is not
installed, that copy's `conveyor.sh` refuses to run on the project's state and tells you to run `/conveyor-belt:setup`.
`/pulse` then gets no snapshot for that record, and actions sent from the pane fail with that message. The fetch reads
the machine's host file, `~/.config/conveyor/host.json` (under `$XDG_CONFIG_HOME` when that is set, else the checkout's
`conveyor/host.json`), as the Board reads it:

- `conveyor.sh snapshot` of every record the host file names, from the clone its `main` names, in one command, each snapshot cut on that machine to the parts `/pulse` and the pane draw. The
  command runs on this machine when the session's checkout is a record of the host file, or that clone; else over ssh
  to the host file's `ssh` target. Each record's snapshot is the last one Conveyor made, or a new one after a check
  found that record changed; when it is more than a minute
  old, a line under the board says its age and the time it was made.
- The lanes of the session's checkout: the folders its record names in `lanes.fast.worktree` and
  `lanes.research.worktree` (`conveyor.sh lane ... create` writes them; `~/` is the home folder). Of the Fast lane,
  with git: its branch, its commits ahead of the project's default branch, its tracked files changed. Its card is found as
  `conveyor.sh land-branch` names it: a branch named as a card id (`c<time>-<project>-<issue>`) lands as that issue,
  and any other branch lands as issue 0 under its first commit's subject. When the repository is public on GitHub,
  each part of that subject that the privacy check flags is replaced by a mark. A checkout the host file has no record of shows
  `not read: the host file has no record of this checkout`. A local host file that omits `records` (such as `{}`) gives
  its `main` (or this checkout when it omits `main` too) one record named `project` with no lanes. When that record's
  `main` is this checkout, it counts as the checkout's record and hides the Fast lane row instead of showing that note.
  On the live feed's board, a host file that is not understood
  shows `not read: the host file is not understood` on the lane line. With no live feed, there is no snapshot and no
  lane line, and the view shows `units: the Conveyor snapshot cannot be read (the host file is not understood)` instead.
- The session's record, which is also its own project: the record whose `main` is the session's checkout (including the
  default `project` record when a local host file omits `records`). When the
  snapshots come over ssh, no `main` is a path on this machine, so it is the record whose `repo` is the name of the
  checkout's folder. Its lanes are read in all cases. On the live feed's board, that record is the own project only
  when the feed is of the machine that the Board's actions go to, and its record of that name has the same `main`. That
  machine is the host file's `ssh` target when the snapshots come over ssh, and this machine in all other cases. On any
  other feed, no project gets the keys, because the actions do not go to that feed's machine.
  When the project's engine is too old to say which machine its record is on, no project gets the keys on the live
  feed's board, and a line under the board says how the project gets a newer engine. A project that follows releases
  or main gets one when its loop takes one, or, on a machine with no loop, when a hook or `conveyor.sh take` takes one
  (see `docs/setup.md`). A project that pins a commit moves `plugin.commit` in
  `.conveyor/project.json` to a newer engine.

The same script sends one of the Board's actions: `hooks/units-fetch.sh act [--from <ssh target> <main>] <repo>
<action> [<arg>...]`, run in the main checkout. With `--from`, the action is sent only when the host file reads that
project on that computer and in that main checkout. The actions are the ids of `.claude/dashboard/actions.json`, and the actions that their Undo sends.
The Board's own checks and its own command for that action are used, with the Board's Python, so the script refuses
what the Board refuses. The command runs on the same machine as the snapshots. Exit 0 means done, and the host's
answer is on stdout. Any other exit means not done, and the reason is on stderr.

The live feed. Where the Board runs, it keeps `stream.json` in its own folder from one long-lived `conveyor.sh watch`
per record, the same stream the Board shows, and beside it `units-feed.json`: the same, with each snapshot cut to the
parts `/pulse` and the pane draw, so the Tests page's history does not grow it. The mod reads `units-feed.json`. It names that folder at the session's start the way
`.claude/scripts/dashboard.sh` does, from the Board job installed on this machine (the Mac's
`~/Library/LaunchAgents/com.conveyor.dashboard.plist`, else `${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/dashboard.service`), with the job's
own settings, not the session's: the Board's folder outside the project checkout (`conveyor.sh state-dir --dashboard`, or `dashboard/` in the state folder on an older engine). When it cannot be named (no Board
job here, or no state folder), each poll asks again, the board is read from the host, and a line under it says
`units: the live feed's folder was not found (no Board job here, or its state folder cannot be named); reading the host`.
The Board refreshes the file's date even when its contents stay the same. Pulse shows a new action
at once. Changes to figures alone wait for the next feed update, every 10 s.
While that file is fresh (updated in the last 30 s) and the stream is live, the mod reads the board from it. Once a second the mod looks at it, and
a change to a card or control reaches the views within about 2 seconds. A heartbeat alone leaves the board in
place. When Pulse shows the age of a project's cards, it counts from the last read or heartbeat that confirmed
those cards. The minute's fetch then
asks no host for the snapshots, nor for the test map when the feed has it (below); it still reads the lanes. A stream that is down keeps its last board, with a note under it:
`units: the live stream is down (<why>); the board is as <host> was at <time>`. While the stream is down, the mod
checks the host every 5 seconds for changes. It reads snapshots from the host when a checksum changes and at
each minute poll. If the host does not answer, the mod keeps the board from the feed and shows the read error.
If only one project fails, the mod keeps that project's snapshot from the feed and says how old it is.
The other projects show the rows the host sent.

When a project's snapshot takes too long to make again, the stream stays live, and while the snapshot is
more than a minute behind a note says `units: the <repo> snapshot is rebuilding (<n>m behind; counts are live)`, also
when the feed of another project is down. In the pane, these notes show right above BUILD MATRIX, one for each
project whose snapshot is behind. While the snapshot says that project's loop builds a card (its
building count, the live one while the snapshot is behind, is more than its waiting count), the note shows as a spinner with the note's
text: Claude Desktop's Code tab shows its running mark. While no card builds, the note is still text in the warning
color, with no spinner. A loop that has just started has no counts yet, and its note is also still, even when a card
from before the restart still builds. The note goes away when the next snapshot comes. After a snapshot is stopped
at its time limit, the Board's Health panel says `the snapshot could not be made since <time>: timed out after <n> s`
until a new snapshot is made. With no
fresh file the fetch reads the snapshot as above.

Then three reads on this machine:

- The weekly limits. `/pulse` shows `weekly: Claude 68%, Codex 34%, Antigravity 5%` for the CLIs that have a reading
  or a seat that uses them, in Claude, Codex, Antigravity order. On a narrow terminal the header wraps the quota names
  across lines so every CLI stays visible. `/pulse` marks a percentage `(old)` after 15 minutes, when the reset time passes, or when the Board
  keeps the last reading after a failed read. The Board's limit file `limit.json` is in the same folder as the feed
  (the Health panel's `usedPct`, `resetsAt`, `readAt` and `reading`, the sibling `codex` and `antigravity` readings,
  and the `projectedPct` of its projection for the METRICS projection line, which the Board writes there each time it
  writes `data.js`), read again only when the file's write time changes. `/pulse` never reads `data.js`, whatever its
  size. With no folder named, or a `limit.json` that holds no limit, `weekly limit not read`. A folder with `data.js`
  and no `limit.json` comes from a Board on an older engine: the limit shows as not read, and a line under the board
  says `units: the Board's folder has data.js but no limit.json (the Board runs an older engine); the usage limit is not read`.
- The test map of the session's checkout, from `conveyor.sh testmap` of the plugin's own copy of Conveyor: the run
  that makes the map writes how far it is in `.conveyor/test-map.run.json`, beside the map. When Conveyor for this
  checkout runs on a build machine, the map is that machine's: `conveyor.sh testmap` runs there over `ssh`. With no
  live feed, it runs in the same `ssh` command as the snapshots. With a feed, it runs in an `ssh` command of its own.
  The live feed can also give the map, but only when the Board reads the same machine that `/pulse` reads the map
  from. When `/pulse` reads the map over `ssh`, the Board must use the same `ssh` target. When `/pulse` reads the map
  on this machine, the Board must read this machine too, with no `ssh` target. The `host` names are not compared. The
  map is in the snapshot of the feed's record whose main is this checkout's main. With a build machine, that main is
  the one that your host file gives this checkout's folder name, and the feed's record is found by that main alone. A
  record for a different main does not count. When that snapshot has a map, the map comes from the feed, and no
  command asks for it. When the snapshot has no map, when the feed comes from a different machine, has no record for
  this checkout, its stream is down, or that record's snapshot is rebuilding, the map is read as with no feed.
  The map is also read as with no feed when the Board reads a build machine and does not say that it dated the
  snapshot by its own clock. An older Board does not say this.
  When `/pulse` read the map that way and the stream comes back with a snapshot made before that read, `/pulse` keeps
  the map it read until the feed has a newer snapshot.
  An engine that `plugin.commit` pins to an older version does not say which machine its map is on. Then `/pulse`
  asks the plugin's own engine for the map, which reads it as with no feed. When that engine says the map is on the
  machine that the Board reads, `/pulse` shows no warning. When it gives no answer, or cannot reach the machine the map is
  on, `/pulse` does not take the feed's map,
  also when the Board reads this machine, and a line under the board says `units: the
  test map is not shown: this project's engine is too old to say which machine the map is on; a project that follows
  releases or main gets a newer engine when its loop, a hook or conveyor.sh take takes one; with plugin.commit in
  .conveyor/project.json, move it to a commit of v1.12.0 or later`. While that line shows, `/pulse` shows no test map.
- The Research lane's last activity: the newest write to a Claude session log of its folder
  (`~/.claude/projects/<that path with dashes>/*.jsonl`, under `$CLAUDE_CONFIG_DIR` in place of `~/.claude` when that
  is set; a name over 200 characters is cut to its first 200, a dash and a hash, as Claude Code names the folder); it
  is working while that is under five minutes old.

## When something cannot be read

When neither the host nor the feed gives a snapshot, every view shows one note:
`units: the Conveyor snapshot cannot be read (<why>)`, where the reason is one of `<host> is unreachable`,
`<host> did not answer in time`, `<host> gave no snapshot`,
`this machine has no host file at <paths looked at>`, `the host file is not understood`,
`the fetch did not run` or `the fetch did not finish`, or
`the fetch printed over the 4.2 MB cap and was cut short` (the engine keeps a command's first 4 MiB of output).
In the pane, a note that is wider than the pane goes on to more lines at its spaces. A word wider than the pane, such
as a long host file path, breaks between whole characters. The Foreman line still shows under the note on both
Board and Actions.
When Pulse knows the session's project from the host file, the pane keeps two tabs, Board and the actions tab. The
actions tab then shows the note, and **CONTROLS**, the **PUSH AND TESTS** block of the session's project and
**NEEDS YOU** say `not read`, with no buttons for a new action.

Smaller gaps are named where they are: `weekly limit not read`, `today partial` and `cost partial` (a project's
snapshot could not be read, or its prices could not be worked out, so no dollars are known), `QUEUE` `not read: GitHub did not list the issues`, and under the board `units: the <record> snapshot cannot be read` when one record of several fails. A Board feed
(`units-feed.json`) over the 4 MiB cap (shown as 4.2 MB; the engine refuses a larger read), or a limit file
(`limit.json`) over 16384 bytes, is not read, nor tried again each second, and a line under the board names its size
and the cap; with no board, that line comes first in the note every view draws.

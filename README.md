# Conveyor

Conveyor turns your issues into reviewed, tested commits on your default branch.

<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/brand-dark.svg"><img src="docs/brand.svg" alt="Conveyor" width="420"></picture><br>
<img src="https://img.shields.io/badge/Claude%20Code-plugin-8b8cf8" alt="Claude Code: plugin"> <img src="https://img.shields.io/badge/harness-Claude%20Code%20%7C%20Codex%20%7C%20OpenCode%20%7C%20Antigravity-4ade80" alt="harness: Claude Code | Codex | OpenCode | Antigravity"> <img src="https://img.shields.io/badge/platform-macOS%20%7C%20Linux-8b8cf8" alt="platform: macOS | Linux"> <a href="LICENSE"><img src="https://img.shields.io/badge/License-Apache--2.0-4ade80" alt="License: Apache-2.0"></a> <a href="https://github.com/pushprove-max/conveyor-belt/stargazers"><img src="https://img.shields.io/github/stars/pushprove-max/conveyor-belt" alt="GitHub stars"></a></p>

[Install](#install) · [Core features](#core-features) · [All features](#all-features) · [Quick start](#quick-start) · [Commands](#commands) · [Requirements](#requirements) · [Documentation](#documentation)

## What Conveyor is

Conveyor is a standalone command-line tool and local Board that turn issues from GitHub (or GitHub Enterprise Server), GitLab, Azure DevOps, Linear, Jira, or Local Markdown into reviewed, tested commits on your default branch. Each open issue enters the belt as one card and moves through Pick, Build, Review, Test, Land and Push. An optional Claude Code plugin adds the `/pulse` side pane, slash commands and session hooks.

Conveyor is built to run several projects at once on one machine. The Board and the /pulse pane show the cards of every project together, and each project keeps its own rules, queue and Foreman. You can pause one project, or all of them at once.

<p align="center"><img src="docs/how-it-works.svg" alt="Issues drop onto a belt and travel through Pick, Build, Review, Test, Land and Push. A review finding loops through Fix. A block parks the card with its work kept until Retry sends it back to Pick." width="100%"></p>

Conveyor builds each card in a fresh git worktree, checks its lint and done-when items, and sends the change to a second model for review. A judge rules on the findings. The findings it accepts loop through Fix, findings that do no harm go to the self-heals list or the docs list, and harm findings still open at the end become follow-up cards. Conveyor then runs the tests that cover the change.

When a card passes, Conveyor lands one commit on your default branch. By default, landed commits wait until you press Push landed or Push now on the Board. You can also turn on automatic push, or send landed cards to one pull request. A card that needs a person stops in Needs you with its work kept until you retry, hold or close it, and the other cards go on ([How a card goes](docs/cards.md)).

## Install

Run the standalone installer from a copy of this repository (optional `--repo <url>` and `--ref <tag|branch|sha>`):

```
sh install.sh
```

The installer downloads into a private temporary directory, installs missing core tools, installs the engine under `~/.local/share/conveyor/versions/<commit>`, and installs the `conveyor` launcher to `~/.local/bin/conveyor`. If `~/.local/bin` is not on your `PATH`, it prints the line to add.

Or install with Homebrew. The formula installs only the `conveyor` launcher under Homebrew's prefix and bootstraps your first engine into per-user storage on first run:

```
brew tap pushprove-max/conveyor-belt https://github.com/pushprove-max/conveyor-belt
brew install --HEAD pushprove-max/conveyor-belt/conveyor
```

### Optional Claude Code plugin

If you use Claude Code, you can also install the plugin for the `/pulse` side pane, slash commands and session hooks:

```
/plugin marketplace add pushprove-max/conveyor-belt
/plugin install conveyor-belt@conveyor-belt
```

Setup turns on auto-update for this marketplace when Claude Code and the marketplace are present, so you get each new release. It writes `extraKnownMarketplaces.conveyor-belt.autoUpdate: true` in your Claude Code settings file (`~/.claude/settings.json`). The `/plugin` toggle cannot turn it off: to turn it off, change that key to `false` ([Install](docs/setup.md#install)).

Next: [set up, start and start the Foreman](#quick-start).

## Core features

<table>
<tr>
<td width="50%" valign="middle">

**On the belt.** On the Board's Live Floor, watch every running card move across Build, Review, Fix, Test, Land and Push with its current model, live activity, elapsed time and cost. Open any card to inspect its Done-when checklist and step output.

[Docs](docs/board.md#tabs-and-panels)

</td>
<td width="50%">

<img src="docs/features/belt.png" alt="On the Belt on Live Floor, in its List view: three cards including two split parts, each with its step chip, start time, overall time, project, model, cost so far and tokens, its steps from Build to Push with the time of each, and Inspect." width="100%">

</td>
</tr>
<tr>
<td width="50%" valign="middle">

**Plan.** Manage saved plans, paste or drop screenshots, or load a GitHub issue to refine. Compare options in sandboxed HTML, CSS and SVG previews. Use **Revise** to request changes. You can ask another model to review the draft before you file 1 to 40 held issues.

[Docs](docs/board.md#control-tower-v2)

</td>
<td width="50%">

<img src="docs/features/plan-decisions.png" alt="The Plan workspace on Decisions: visual option cards rendered in sandboxed previews, a comparison table and the bottom selection dock." width="100%">

</td>
</tr>
<tr>
<td width="50%" valign="middle">

**Lanes.** On the Rules tab, assign each lane the kinds of card it starts in priority order, or leave a lane open for any kind. Choose whether an idle lane stays free or lends itself to any card, and preview which lane starts each queued card.

[Docs](docs/board.md#rules)

</td>
<td width="50%">

<img src="docs/features/lanes.png" alt="The Lanes view of Rules (Belt & lanes): the Cards at once setting, the Start from shapes, the card kinds to drag onto a lane, three open lanes with the queued issue each would start now, the choice for a lane with nothing of its kinds queued, and the queue through the lanes." width="100%">

</td>
</tr>
<tr>
<td width="50%" valign="middle">

**Reviews and step timelines.** Open a card to see every step on one timeline with its status, duration bar, review verdicts and fix rounds. Click any finding to read its proof, quoted code, reviewed lines and the judge's reason.

[Docs](docs/board.md#card-steps)

</td>
<td width="50%">

<img src="docs/features/review.png" alt="The Card Inspector of a card in its Test step, on Steps & Timeline: Build, review 2 of 3 and fix 1 done, and the time of each step as a bar: review 1, fix 1 and review 2, each Done, then the tests running." width="100%">

</td>
</tr>
<tr>
<td width="50%" valign="middle">

**Done when, checked twice, and a model for each card.** Each Done-when item shows the builder's evidence and the reviewer's verdict on it. With Pick settings on, the Judge picks each card's builder, reviewer and judge model and effort, and says why.

[Docs](docs/board.md#settings-for-one-card) · [Pick settings](docs/configuration.md#pick-settings)

</td>
<td width="50%">

<img src="docs/features/donewhen.png" alt="The Card Inspector of a card in its Test step, on its Done when tab: three Done-when items, each with the builder's Met and its evidence, and the reviewer's Evidence holds or its own note." width="100%">

</td>
</tr>
<tr>
<td width="50%" valign="middle">

**The Foreman.** An interactive Foreman watches the belt in Claude Code, Codex, OpenCode or Antigravity. It wakes on blocked cards, approvals and push errors, sends desktop notifications when a wake waits, and acts under your rules. You can also run a terminal Foreman with `conveyor.sh foreman --cli <name>`.

An idle Antigravity server restart can disconnect the chat. Watchers save wakes until the interactive lease expires. Saved wakes stay on disk. Send a prompt in the same chat to collect them while it holds the role. For unattended work, leave `conveyor.sh foreman --cli antigravity` running in a dedicated terminal. Type `Take over` if asked. The terminal takes over the queue and watches without the chat’s time limit. If it exits and no other session takes over, run the command again to resume its conversation.

[Docs](docs/foreman.md#status-and-wakes)

</td>
<td width="50%">

<img src="docs/features/foreman.png" alt="A Claude Code Foreman session receiving a wake for a blocked card and retrying it." width="100%">

</td>
</tr>
<tr>
<td width="50%" valign="middle">

**Every test file, timed and marked.** The Tests tab tracks each test file's CPU time against its median, recent runs and status, with files that need a look first. Filter by status, and inspect Test edits by cards to catch changes that weakened a test.

[Docs](docs/board.md#tests-page)

</td>
<td width="50%">

<img src="docs/features/tests.png" alt="Tests, File Explorer: five summary tiles, a search box, filter chips for All, Slower than usual and Flaky, and a table of 8 test files with CPU time, median, change against the median, last runs, clock to CPU, runs and each file's status chip." width="100%">

</td>
</tr>
<tr>
<td width="50%" valign="middle">

**Judge, optimize and fix a test file.** Open any test file on the Tests tab to judge its health, explain a slowdown, debug a case across models or run a mutation check. Press Optimize or a fix button to file a card that speeds up or repairs the file.

[Docs](docs/board.md#tests-page)

</td>
<td width="50%">

<img src="docs/features/tests-file.png" alt="An opened test file on Tests: its state line, the Judge, Optimize, Run and More buttons, the Overview, Timeline, Judge and Mutation tabs, tiles for CPU now, last runs, last Optimize, clock time, bugs caught and mutants, and its latest runs." width="100%">

</td>
</tr>
<tr>
<td width="50%" valign="middle">

**Needs you.** The Needs You Command Deck sorts open work across five tabs: All, Blocked, Questions, Ops & Deps and Held Intake. Run Safe Recommended batches in one click, or triage cards with Recommended, `Custom…` or `Always do this`. Handle blocks, pushes, dependencies and held intake, or open the Autopilot Log & Rulings drawer for Undo, Standing-Yes Rules, Hard Guardrails and Recent Rulings Memory.

[Docs](docs/board.md#needs-you)

</td>
<td width="50%">

<img src="docs/features/needs-you.png" alt="The Needs You Command Deck with five tabs, the Safe Recommended batch bar and triage cards offering Recommended, Custom and Always do this buttons." width="100%">

</td>
</tr>
<tr>
<td width="50%" valign="middle">

**Cost limits for each card, issue and project.** Set dollar limits on the Rules tab for a card, an issue, a project day and a day of all projects. Pause automatically at weekly and 5-hour Claude usage caps. At a limit, Conveyor pauses new cards or stops the card in Needs you with its work kept.

[Docs](docs/configuration.md#dollar-limits)

</td>
<td width="50%">

<img src="docs/features/cost-limits.png" alt="Spend & limits on Rules: Pause at the weekly Claude limit at 90% with 31% used, Pause at the 5-hour Claude limit at 85%, and the Card, Issue and Project daily dollar limits at $10, $25 and $50." width="100%">

</td>
</tr>
</table>

<details><summary>More features (15)</summary>

<table>
<tr>
<td width="50%" valign="middle">

**Saved plans and issue refinement.** Open 1. Brief & Plans on the Plan tab to start a new idea or load an existing GitHub issue to refine. Paste or drop reference screenshots into the composer, choose the planner CLI and model, and manage Active, Archived and Trash plans.

[Docs](docs/board.md#control-tower-v2)

</td>
<td width="50%">

<img src="docs/features/plan-list.png" alt="1. Brief & Plans on the Plan tab with New idea and Load GitHub issue, planner and model controls, a screenshot drop area and saved plans filtered by Active, Archived or Trash." width="100%">

</td>
</tr>
<tr>
<td width="50%" valign="middle">

**Plan draft and review.** Open **3. Draft & Review** to read the draft and see its screenshots. Enter changes in **Revise** or click **Review with another model** to see findings in the review drawer. Open **4. Preflight & File** to check the draft before you file 1 to 40 held issues.

[Docs](docs/board.md#control-tower-v2)

</td>
<td width="50%">

<img src="docs/features/plan-doc.png" alt="3. Draft & Review on the Plan tab with the saved draft, the Revise field, the review drawer and controls for filing held issues." width="100%">

</td>
</tr>
<tr>
<td width="50%" valign="middle">

**Autopilot Log & Rulings.** Open the slide-over Autopilot drawer from Needs You to see what Conveyor handled today. Undo a hold or release in one click, toggle Standing-Yes Rules, review locked Hard Guardrails and inspect the Recent Rulings Memory.

[Docs](docs/board.md#control-tower-v2)

</td>
<td width="50%">

<img src="docs/features/needs-autopilot.png" alt="The slide-over Autopilot Log & Rulings drawer showing Handled Today Without Asking with Undo buttons, Standing-Yes Rules, Hard Guardrails and Recent Rulings Memory." width="100%">

</td>
</tr>
<tr>
<td width="50%" valign="middle">

**Self-heals and docs sweeps.** The Self-heals tab collects self-healing findings, cleanup items and docs drift by area so Conveyor does not build them one by one. Choose **Review batch** on an area to group entries into cards. In **Entries**, you can move an entry up to harm or drop it. Under **Checks & Auto-Fix**, **Run check now** finds entries that main already fixed. **Run comment fix** corrects wrong comments and doc text.

[Docs](docs/board.md#self-heals-tab)

</td>
<td width="50%">

<img src="docs/features/selfheals.png" alt="The Self-heals page with audit, check and comment controls, six summary tiles and three area cards showing ages, kinds and counts." width="100%">

</td>
</tr>
<tr>
<td width="50%" valign="middle">

**Declined findings.** Declined Findings, on Live Floor, lists every declined review finding with who declined it and why, and stops reviewers from repeating invalid claims. Press Build this finding to override a decline, or press Dismiss to clear it.

[Docs](docs/cards.md#declined-findings-and-follow-ups)

</td>
<td width="50%">

<img src="docs/features/declined.png" alt="Declined Findings on Live Floor: five review findings declined by the judge or the code, each with its card, severity and file, why it was declined, and the Build this finding and Dismiss buttons." width="100%">

</td>
</tr>
<tr>
<td width="50%" valign="middle">

**Limits and test rules.** In Belt & lanes, Testing & checks and Spend & limits on the Rules tab, cap running cards and release test files, set the weekly Claude limit pause and pick where release suites run. The nightly whole-suite run is off until you turn it on. The test switches stop on the first failure, keep tests in the Test step or skip the Test step.

[Docs](docs/board.md#rules)

</td>
<td width="50%">

<img src="docs/features/rules-limits.png" alt="Testing & checks on Rules: the card checks (Lint check, Run the Test step, Run tests in the Test step only, Stop a card's tests at the first failure), Mutation checks, and the release test suite's mode, test files at once, the machine it runs on and the Nightly whole-suite test switch." width="100%">

</td>
</tr>
<tr>
<td width="50%" valign="middle">

**Models.** In Models & AI on the Rules tab, pick the CLI, model and effort for Builder, Reviewer and Judge across Claude Code, Codex, OpenCode and Antigravity. You can also set the most and the least reviews for a card, set Judge rules and assign separate Claude accounts.

[Docs](docs/board.md#rules)

</td>
<td width="50%">

<img src="docs/features/rules-models.png" alt="Models & AI on Rules: the most and least reviews for a card, Minor findings end the reviews, why the last 50 cards stopped reviewing, the Builder, Reviewer and Judge models, Auto-pick models by card group with the models each may use, and the Claude accounts." width="100%">

</td>
</tr>
<tr>
<td width="50%" valign="middle">

**Which issues to build.** Filter which open issues enter the belt on the Rules tab by priority, follow-up depth, Never build labels and who opened the issue. You can also control dependency waits, large-issue splitting and when new flaky-test issues start held in Queue & intake.

[Docs](docs/board.md#rules)

</td>
<td width="50%">

<img src="docs/features/rules-picking.png" alt="Queue & intake on Rules: Build issues by priority, Never build labels, Wait for the issues it depends on, Follow-up depth, where your, collaborators' and outside issues start, Flaky-test issues start held, and Split large issues with its four limits." width="100%">

</td>
</tr>
<tr>
<td width="50%" valign="middle">

**Landing and push.** Choose in Landing & push on the Rules tab whether finished cards push automatically, wait for a combined test run or collect in one pull request. You can also require pre-push tests and your approval for visible changes.

[Docs](docs/board.md#rules)

</td>
<td width="50%">

<img src="docs/features/rules-landing.png" alt="Landing & push on Rules: Approve visible changes, Auto-push landed cards, Send landed cards to, Merge pull request, Test before a push and Batch pushes after combined tests." width="100%">

</td>
</tr>
<tr>
<td width="50%" valign="middle">

**Done without asking.** Turn on standing approvals on the Rules tab so the Foreman handles routine retries, follow-ups and release checks without asking. In Automation & Foreman, you can also start chosen card kinds without GitHub issues.

[Docs](docs/board.md#rules)

</td>
<td width="50%">

<img src="docs/features/rules-standing.png" alt="Automation & Foreman on Rules: the five Foreman acts without asking switches, the five Skip GitHub issues switches, Self-heals expiry, and Auto-file docs sweeps and harm batches." width="100%">

</td>
</tr>
<tr>
<td width="50%" valign="middle">

**Pulse (`/pulse`).** Open Pulse from the desktop top-bar Open Pulse icon, at `/pulse` or `/pulse.html`, or with `/pulse` in Claude Code. Watch live steps in the Build Matrix with `(n of m)` split parts, and press `Merge PR` beside Push for an open landing PR. Use `/pulse pane on` and `/pulse pane off` for the Claude Code side pane.

[Docs](docs/units.md#the-dashboard-side-pane)

</td>
<td width="50%">

<img src="docs/features/pulse.png" alt="Pulse showing the header cost and rate, card counts, the Build Matrix with step bars and split parts, and Push beside Merge PR." width="100%">

</td>
</tr>
<tr>
<td width="50%" valign="middle">

**Metrics.** Metrics & Projections, a view of the Board's Telemetry, tracks throughput, spend, cycle time and review pass rates per running hour across 24 hours and 7 days. Compare trend charts against the previous period, inspect cost and time by step or model, and check weekly-limit projections.

[Docs](docs/board.md#tabs-and-panels)

</td>
<td width="50%">

<img src="docs/features/metrics.png" alt="Metrics & Projections on Telemetry, 7 days: six rate tiles per running hour compared with the previous 7 days, the previous period table, the daily charts of cards landed and cost per running hour, cost by step, time in each step, cost per landed card by model and by project, and reviews to land." width="100%">

</td>
</tr>
<tr>
<td width="50%" valign="middle">

**Queue forecast.** Queue Forecast, a view of the Board's Queue, counts ready, waiting, held and skipped work and lists what builds next in pick order. Check the queue's dollar forecast and weekly-limit warning, or open a waiting card to see the issues it waits on.

[Docs](docs/board.md#queued-cards-with-no-github-issue)

</td>
<td width="50%">

<img src="docs/features/forecast.png" alt="Queue Forecast on Queue: counts of issues ready to build, waiting on another card, held and skipped by a rule, Builds next in this order with a ready chip on each, and the dollar forecast for the queue." width="100%">

</td>
</tr>
<tr>
<td width="50%" valign="middle">

**Landed today.** Landed Today, on Live Floor, lists cards that landed or closed as done today, leaving out shut cards and split parts closed as moved out, with their elapsed time, review rounds, push status and cost, plus daily finding totals. Cards without a GitHub issue keep their text here and offer File on GitHub to link a closed issue to the commit.

[Docs](docs/board.md#tabs-and-panels)

</td>
<td width="50%">

<img src="docs/features/landed.png" alt="Landed Today on Live Floor: five cards landed and pushed today, each with its start, overall time, landing time, reviews and cost, under the day's total and finding counts." width="100%">

</td>
</tr>
<tr>
<td width="50%" valign="middle">

**3D View of the belt.** The 3D View tab shows cards traveling across Build to Push on a live factory floor, with blocked cards and pending approvals in red below. Click any card to inspect its steps, review rounds, reason and cost.

[Docs](docs/board.md#tabs-and-panels)

</td>
<td width="50%">

<img src="docs/belt-3d.gif" alt="The Board's 3D View showing cards moving through Build, Review, Fix, Test, Land and Push, one card looping back to Fix after a review finding, a blocked card waiting in red, and card details on click." width="100%">

</td>
</tr>
</table>

</details>

## All features

### Review, the judge and declined findings

[Review and the judge](docs/cards.md#review-and-the-judge) · [Declined findings and follow-ups](docs/cards.md#declined-findings-and-follow-ups)

- **Second-model review.** A second model reviews each card from P0 to P3 with diff-checked proof lines.
- **Visual review inspection.** Read-only reviewers receive copied mockups, terminal frames, screenshots and plans inside their review folder, and cards capture SPA screenshots with `review.screenshots.command` or `shots`.
- **Anti-over-defense rules.** Card and review rules steer builders and reviewers away from defense spirals, silent error masking, redundant internal checks, unshipped compatibility shims and speculative findings.
- **Review rounds.** Set the most and the least reviews for a card, and whether minor findings end the reviews.
- **Judge model.** An optional judge screens findings before fixes run, declines invalid claims, and protects chosen kinds. Non-harm findings never block a card.
- **Follow-ups and outside bugs.** Unrelated bugs and open harm findings become follow-up cards on landing.
- **Warm fix sessions.** Claude and Codex fix sessions resume the cached session to cut repeat cost. The rule Fix session can start them fresh, and `perf` compares the two.
- **Declined findings.** Dismiss or build declined findings on the Board. Conveyor stops reviewers from repeating invalid claims.
- **Judge replay.** Replay past reviews through another judge model to compare cost and decisions.
- **Accepted limits.** List trade-offs under `## Accepted limits` in your README so reviewers skip them. A reviewer still reports a listed trade-off when a card's change gives a concrete wrong output because of it.

### Tests

[Which tests a card runs](docs/configuration.md#which-tests-a-card-runs) · [Tests](docs/cards.md#tests) · [Tests page](docs/board.md#tests-page)

- **Two-tier Card Spine.** List a small, fast set of core test files in `test.cardSpine` and in `pipelineFiles`. Each card runs them and its own test files. Put each other bug test in the Release-Tier file of its behavior, which every release runs. The nightly whole-suite test (`rules.nightly`) stays off unless you turn it on ([The recommended two-tier setup](docs/configuration.md#the-recommended-two-tier-setup)).
- **Test map.** Setup detects test files and inline tests and maps them to source files. Cards run only matching tests and reuse passing pre-review runs.
- **Bug cards.** The builder finds or writes a failing test. The reviewer checks whether the test would fail without the fix.
- **Flaky test tracking.** Conveyor files flaky-test issues and skips known flakes on cards while full suites still run them.
- **Main regressions and machine faults.** Main failures open a fix card for regressions, or pause picks and wake the Foreman for machine faults.
- **Reruns and test fixes.** Failed tests rerun once before fixing, and a card retried after a test failure resumes at Test when its kept work still applies to main.
- **Timing and edit audit.** Track CPU and clock time against each file's median and flag edits that weaken tests.
- **Test analysis and fixes.** On the Tests page, judge health, explain slowdowns, debug across models, run mutation checks, or file fix cards.
- **Auto-filing test rules.** When you turn them on, file rate-limited issues for slow, waiting, flaky, or failing tests while skipping slow-on-purpose files. Setup leaves them off.
- **Shared test slots.** Projects share one CPU-pinned slot pool with push priority, temp limits, and load-scaled timeouts.
- **Test controls.** Fail fast on cards, run tests only in the Test step, skip Test, or test changed files before pushing.
- **Live test progress.** Optional reporters for `node:test`, pytest, Vitest, and Jest stream live test counts.

### Building, linting and landing

[How a card goes](docs/cards.md)

- **Isolated worktrees.** Each card builds in its own git worktree with dependency setup, keeping personal MCP connectors and auto-memory off.
- **One landing at a time.** Cards build and review side by side, and each card lands alone with its own commit. A card whose change still applies to a newer main lands on the tests it already passed.
- **Large issue splitting.** The judge splits oversized issues into smaller cards.
- **Done-when checks.** Conveyor verifies every `## Done when` item before review, handles already-done outcomes, and lets you accept specific unmet items with `decide --accept-unmet`.
- **Plans and mockups.** Cards attach and verify stored plan and mockup files for builders and reviewers, preserving mockup parity criteria across split parts.
- **Lint gates.** Lint runs ratchet past existing warnings and check file length. With the rule Lint check on, a change of lint policy needs your yes, unless the card's issue names the file.
- **Push modes.** Hold commits for manual push, push on landing, batch pushes after combined tests, or use a rolling pull request.
- **Issue-free cards.** Run internal card kinds without GitHub issues and file them on GitHub later.
- **Code search.** Sessions use `ast-grep` for syntax search.
- **Parent issues.** Group sub-issues under a parent issue that Conveyor skips and closes once all parts finish.
- **Benefit checks.** An issue whose `Benefit:` or `Guards:` line says `Not measured` or `No live case` waits for the
  owner's `Benefit approved:` comment or the `benefit-approved` label.
- **Repeat-block detection.** Conveyor files a held issue when cards block repeatedly for the same reason.
- **Rollout notes.** Builder and reviewer rollout notes carry into commits and appear under landed cards.

### The self-heals list and the docs list

[Harm or self-heals](docs/cards.md#harm-or-self-heals) · [Self-heals tab](docs/board.md#self-heals-tab)

- **Self-heals list.** Non-harm findings and lower-priority follow-ups park here instead of spawning cards, and unseen entries expire.
- **Docs sweeps.** Docs drift collects on the docs list, with optional automatic sweeps and harm batches.
- **Batch triage.** On the Self-heals tab, inspect proof, bundle entries into a batch card, promote hits to harm, or drop them. Check which entries main already fixed, or let a small model fix wrong comments and doc text.
- **Backlog sorting.** The judge sorts your existing follow-up and audit issues onto the self-heals list or into the queue.
- **Security audit.** Run `conveyor.sh testaction security-audit` to scan source, workflows and Dockerfiles with redacted secrets, direct zero-model findings for exposed credentials and CI privilege risks, and local-card filing on public repositories ([Commands](docs/commands.md)).

### Models, cost control and scheduling

[Models](docs/configuration.md#models) · [Rules](docs/board.md#rules)

- **Multi-CLI models.** Run Builder, Reviewer, Judge, and Tests on Claude Code, Codex, OpenCode, or Antigravity (`agy`) with overrides and Pick for me.
- **Concurrency and lanes.** Cap running cards, assign card kinds to typed lanes, control idle lending, and preview the queue.
- **Settings by card group.** Let the judge choose a builder, reviewer and judge for each card from the models you allow.
- **Queue and dependencies.** Search, sort, and filter by priority, area, label, or status in Queue › Held & Queued. Inspect and edit `Depends on: #N` and models in the Issue Inspector. Use always-on row checkboxes and the sticky bulk bar to start, hold, release, link dependencies, or close checked issues.
- **Accounts and fallback.** Mix subscriptions, local proxies, or API keys with automatic fallback, and assign separate build and review Claude accounts.
- **Cost control.** Track spend with custom prices, pause near your weekly Claude limit, and set per-card, per-issue, daily and all-projects daily caps.
- **Rules presets.** Apply built-in or custom rule presets across projects with one-click Undo.

### The Board, /pulse, Foreman, lanes, releases and benchmarks

[The Board](docs/board.md) · [/pulse](docs/units.md) · [Foreman](docs/foreman.md) · [Lanes](docs/lanes.md) · [Releases](docs/releases.md) · [Benchmarks](docs/benchmarks.md)

- **Foreman.** Interactive hooks and plugins run one Foreman per project across Claude Code, Codex, OpenCode and Antigravity. You can use desktop alerts, `/conveyor-belt:away`, `/conveyor-belt:auto` and standing approvals.
- **The Board.** A local HTTPS app streams live updates for local or SSH projects across Terminal (first when enabled), Live Floor, Queue, 3D View, Plan, Rules, Tests, Self-heals, Telemetry and Benchmarks. Telemetry shows the machine's health, performance and tuning advice. The Board has a Needs you dock, a ⌘K command palette, authenticator logins, shortcuts, phone layouts, and live processes.
- **Plan workspace.** Manage saved plans, paste or drop screenshots, or load a GitHub issue to refine. Compare options in sandboxed previews. Use **Revise** to request changes, ask another model for a review and file 1 to 40 held issues.
- **Needs You Command Deck and Autopilot.** Triage blocked cards, questions, pushes, dependencies and held intake across five tabs. Run Safe Recommended batches, use `Custom…` or `Always do this`, and open the slide-over Autopilot Log & Rulings drawer.
- **Metrics and queue forecast.** Track throughput, spend, cycle time, and quality with charts and limit projections. Preview queued, waiting, held, and skipped work with cost forecasts and `Depends on: #N` editing.
- **Pulse.** Open Pulse from the desktop top-bar [Open Pulse](docs/board.md#pulse) icon, at `/pulse` or `/pulse.html`, or with `/pulse` in Claude Code. Claude Desktop also has a [Conveyor card](docs/units.md#in-claude-desktop). Watch Build Matrix `(n of m)` split parts and press `Merge PR` beside Push.
- **Releases.** Draft commit-checked release notes and run full suites locally, over SSH, or on a Namespace Devbox. Releases reuse passes, rerun after fixes, run hooks, and log overrides.
- **Fast and Research lanes.** Use the Fast lane for hand edits with preview reviews and landing, and the sandboxed Research lane for read-only reports and held issues. Board and Pulse Lanes detect the newest active session across Claude Code, Codex, OpenCode and Antigravity.
- **SWE-bench benchmarks.** Run Docker SWE-bench Verified evaluations from the CLI or Benchmarks tab with custom arms, patch quality, and Drift watch.

### Safety, privacy and approvals

[Privacy](docs/configuration.md#privacy) · [Who opened an issue](docs/configuration.md#who-opened-an-issue)

- **Card guards.** Guard hooks block unsafe git commands, direct shell writes to code, uncapped Node heaps, unauthorized MCP tools, and service restarts.
- **Privacy checks.** When the repository is public on GitHub, Conveyor scans GitHub writes, commits, and releases for secrets, emails, home paths, and custom terms, blocking leaks and masking local records.
- **Owner approvals.** A change to the owner-approved pipeline files pauses for your approval, and so does a change of lint policy that the card's issue does not name, while Lint check is on. With **Approve visible changes** on (off by default), visible changes pause with optional screenshots until you approve them. A follow-up inherits its parent's approval when the review says the parent's approval covers the change.
- **Author trust rules.** Set Queue or Held defaults for you and collaborators, while outside issues start held and re-hold on edits.
- **Needs-you webhooks.** Send a short HTTPS alert without code or machine names when a card stops in Needs you.

## Quick start

### Set up

In your project's main checkout, run setup:

```
conveyor setup
```

On an interactive terminal, `conveyor setup` asks each setup question without making model calls. It asks who approves changes users will see, where product code lives and which command runs the tests. When your project has test files and no Card Spine yet, it asks whether each card runs a short list of core tests, the Card Spine, and a release runs every test. On yes, it proposes a first list for you to confirm or edit ([The Card Spine](docs/configuration.md#the-card-spine)). It checks and installs missing core requirements, offers to build the test map with your language's coverage tool so each card runs only the tests that cover its change, saves `.conveyor/project.json` and this machine's settings, offers to commit `.conveyor/project.json` on your default branch, and runs Conveyor's doctor check ([Setup](docs/setup.md#setup), [The test map](docs/configuration.md#the-test-map)).

Sign in to GitHub and any AI CLI you want to use:

```
conveyor login <claude|codex|opencode|agy|gh>
```

To use only the Board with no AI CLI signed in, run Board-only setup. It keeps the project paused until you configure models and resume it:

```
conveyor setup --board-only
```

With the optional Claude Code plugin installed, you can run `/conveyor-belt:setup` inside Claude Code for the same steps.

Then open the Board's **Rules** tab and confirm your project rules from the defaults, a preset or another project ([Set up a new repository](docs/board.md#set-up-a-new-repository)). Projects without a `tracker` block in `.conveyor/project.json` default to GitHub. To use GitLab, Azure DevOps, Linear, Jira, or Local Markdown, choose a provider in **Rules → Issue tracker**, store credentials outside the repository in `tracker-auth.json` (mode `0600`), and click **Test connection**. Switching trackers holds open issues on the new tracker until you release them. See [Choosing an issue tracker](docs/setup.md#choosing-an-issue-tracker) for the capability matrix across all six providers, [Configuration](docs/configuration.md) for `tracker` settings, and [Commands](docs/commands.md) for `tracker detect`, `capabilities`, `test`, and `auth`.

If a tool is missing or too old, setup's doctor check shows what failed and its fix ([Troubleshooting](docs/setup.md#troubleshooting)).

### The test map

Answer yes when setup offers to make the test map. The map records which test files cover which source files, so each card runs only the tests that cover its change. Without the map, cards look up tests only by file name. Setup runs your whole suite once with your language's coverage tool and saves `.conveyor/test-map.json`. After that, each card runs its matched test files alone, which keeps every card's Test step fast. Whole-suite runs on main and release checks refresh the map when it falls behind. You can also build it later from the Board's **Tests** page ([The test map](docs/configuration.md#the-test-map)).

### Start

Open the Board from your project's checkout (this starts the Board if it is not running yet):

```
conveyor board --open
```

Start Conveyor as this machine's service from your project's checkout ([Run](docs/setup.md#run)):

```
conveyor install-service
```

With the optional Claude Code plugin installed, `/conveyor-belt:setup` ends by asking whether to start the service and the Board inside Claude Code.

Open issues start held at setup so Conveyor builds nothing until you release an issue on the Board or from the CLI.

### Start the Foreman

Conveyor does not start the Foreman for you. First set up the Foreman once in your project's main checkout to configure Claude Code, Codex, OpenCode and Antigravity:

```
/conveyor-belt:setup --foreman
```

Then open a session in the main checkout (for example, in Claude Code) and make it the Foreman:

```
/conveyor-belt:foreman
```

That session keeps the Foreman role across continues, resumes and `/clear` until you end it or another session takes over ([Foreman](docs/foreman.md#start-it)).

### Release your first issue

Setup holds every open issue and starts new issues held by default, so Conveyor builds nothing until you release one.

1. Open the Board's **Queue** and its **Held & Queued** view. Find an issue in **Held Back**.
2. Select it and press **Release hold** in the **Issue Inspector**, or drag it to **Up Next, Build Order**, to release it ([Held issues and dependencies](docs/board.md#held-issues-and-dependencies)).
3. On **Live Floor**, watch the card in **On the Belt** as it moves through Build, Review, Fix and Test until it lands one commit on your default branch. With **Auto-push landed cards** off (the default), the landed card leaves the belt and shows in **Landed Today** and **Push & Checks** ([How a card goes](docs/cards.md)).
4. In **Push & Checks**, press **Push landed** and press again to confirm. Conveyor runs the full test suite and pushes the commit. The push closes the GitHub issue ([Push landed and Run full test suite](docs/board.md#push-landed-and-run-full-test-suite)).

## Commands

From a terminal, use `conveyor help` (or `conveyor help <command>`) to list commands and view usage, and `conveyor status` (or `conveyor status --json`) to check the loop, active belt cards, queue counts, unpushed commits, Needs you items, and cached usage guards without a Foreman session or model calls. Run `eval "$(conveyor completion bash)"` or `eval "$(conveyor completion zsh)"` to load tab completion for commands, `control` actions, `preset` and `lane` subcommands, `login` CLIs, and active or blocked issue numbers and card IDs. Use `conveyor setup` (or `conveyor setup --board-only`), `conveyor login <claude|codex|opencode|agy|gh>`, `conveyor board --open` and `conveyor doctor` to configure and check a project. See [Commands](docs/commands.md) for every `conveyor.sh` shell command.

With the optional Claude Code plugin installed, you can run these slash commands inside Claude Code:

```
/conveyor-belt:setup
```

Sets up the project, offers a fast lane, a research lane, a test map and a first Card Spine, and runs Conveyor's doctor check.

```
/conveyor-belt:setup --foreman
```

Runs project setup and configures the Foreman hooks and plugins for Claude Code, Codex, OpenCode and Antigravity in the main checkout.

```
/conveyor-belt:setup --survey
```

Asks whether to run a test-speed survey that measures every test file alone. Without `--survey`, setup files no survey.

```
/conveyor-belt:foreman
```

Makes the current session in the main checkout the project's Foreman.

```
/conveyor-belt:foreman off
```

Ends the Foreman role for the current session.

```
/conveyor-belt:away
```

Tells the Foreman you are away so it works by your own away rules file named in `foreman.away` (Conveyor ships none).

```
/conveyor-belt:auto on | narrow | off
```

Turns the Foreman's automatic decision mode on, narrows it to formalities you answered before, or turns it off ([Away and auto](docs/foreman.md#away-and-auto)).

```
/conveyor-belt:review [base] [focus]
```

Runs one Codex adversarial pass and then Codex review rounds with fixes and commits until no P0 to P2 finding remains, or previews rounds in the fast lane without landing.

```
/conveyor-belt:plan <what you want to do>
```

Picks the skill or ordered skills from `mattpocock-skills` for your task and tells you what to type without starting the work, offering to install the plugin if it is missing.

## Requirements

Conveyor runs on macOS, Linux, and Windows under WSL2. Core requirements are bash 5.1 or newer, jq 1.8 or newer, git, `flock`, Python 3 (with `python3-venv` on Debian or Ubuntu), the GitHub CLI (`gh`), and `openssl` (with `-addext`). Setup installs and checks `gh` for every project today, even when you use another tracker. Tracker authentication itself depends on your provider: `gh` (signed in) for GitHub or GHES, `GITLAB_TOKEN` or `glab` for GitLab, `AZDO_PAT` or `az` for Azure DevOps cloud (or a host-scoped credential for on-prem servers), `LINEAR_API_KEY` for Linear cloud (or a host-scoped credential), `JIRA_API_TOKEN` + `JIRA_EMAIL` for Jira Cloud or `JIRA_PAT` for Jira Server/Data Center (or a host-scoped credential), and none for Local Markdown. See [Choosing an issue tracker](docs/setup.md#choosing-an-issue-tracker) for the capability comparison across close-on-push, approvals, sub-issues, PR/MR support, and authentication. On macOS, setup uses Homebrew and installs coreutils, findutils, gnu-sed and grep. `tmux` 3.2 or newer is required only when standalone terminals on `/terminal` are enabled (skipped when terminal mode is `off`). `node` is required only when Codex or Antigravity guards are enabled. The AI CLIs (`claude`, `codex`, `opencode`, `agy`) are optional globally, and setup does not install them: Board-only mode needs no AI CLI signed in, guarded Claude sessions need Claude Code 2.1.329 or newer, and only the optional `/pulse` plugin pane needs Claude Code 2.1.337 or newer. The Codex CLI runs the default reviewer. `conveyor setup` (or `/conveyor-belt:setup` in the optional Claude Code plugin) installs missing or outdated core requirements and installs `ast-grep` for syntax-aware code search ([Requirements](docs/setup.md#requirements)).

On WSL2, keep your project checkout, worktrees, state, installed versions, and `TMPDIR` on the Linux ext4 filesystem rather than a Windows-mounted filesystem (`9p` or `drvfs`). When opening the Board, Conveyor tries `wslview`, `cmd.exe`, and `xdg-open` in order (skipping `cmd.exe` when interop is disabled) and prints the URL if none succeeds. When `systemd --user` is absent, service setup stops no service and writes no unit file, and prints foreground commands instead (`conveyor machine`, the Board command, and `conveyor-term` when enabled). See [WSL2](docs/setup.md#wsl2) for `doctor` checks and the acceptance checklist.

### Built-in language support

Conveyor works with any repository whose tests run from the shell. It also includes built-in runners and coverage test maps for these languages:

- Single-file test runners (when `.conveyor/project.json` sets no `test.fileCommand`): JavaScript and TypeScript (`node --test`, Vitest, Jest, `bun test`), Python (`pytest`), Go (`go test`), Rust (`cargo test`), Ruby (`rspec`), Java, Kotlin and Groovy (Gradle or Maven, through `gradlew` or `mvnw`), C# (`dotnet test`), Swift (`swift test`), PHP (PHPUnit), Elixir (`mix test`), Dart and Flutter (`flutter test` or `dart test`), and C and C++ (CTest in a CMake `build/` folder) ([Which tests a card runs](docs/configuration.md#which-tests-a-card-runs)).
- Coverage-based test maps: Node (V8 coverage), Python (coverage.py), Go (`go test -coverprofile`), Rust (`cargo llvm-cov`) and Ruby (SimpleCov). Other languages can use a custom `test.map` file (JSON or lines of areas), `.conveyor/test-links.json`, or file-name matching ([The test map](docs/configuration.md#the-test-map)).

## Documentation

- [Setup](docs/setup.md)
- [How a card goes](docs/cards.md)
- [Commands](docs/commands.md)
- [Configuration](docs/configuration.md)
- [The Board](docs/board.md)
- [Foreman](docs/foreman.md)
- [Lanes](docs/lanes.md)
- [/pulse](docs/units.md)
- [Releases](docs/releases.md)
- [Benchmarks](docs/benchmarks.md)
- [Credits](docs/credits.md)
- [Contributing](CONTRIBUTING.md)
- [Code of conduct](CODE_OF_CONDUCT.md)
- [Security policy](SECURITY.md)

## License

Apache-2.0. See [LICENSE](LICENSE) and [NOTICE](NOTICE).

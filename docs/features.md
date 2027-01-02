# All features

Everything Conveyor does. The short version is on the [front page](../README.md).

## The belt and the Board

### On the belt

On the Board's Live Floor, watch every running card move across Build, Review, Fix, Test, Land and Push with its current model, live activity, elapsed time and cost. Open any card to inspect its Done-when checklist and step output.

[Docs](board.md#tabs-and-panels)

<img src="features/belt.png" alt="On the Belt on Live Floor, in its List view: three cards including two split parts, each with its step chip, start time, overall time, project, model, cost so far and tokens, its steps from Build to Push with the time of each, and Inspect." width="100%">


### Terminal and Chat

Open Claude Code, Codex, OpenCode or Antigravity sessions on the Board, and switch each between a terminal view and a chat view.

- Terminal tabs group by project, as **Two rows**, **Groups** or **Menu**. Tablets start in **Phone view**.
- Answer agent questions in Chat, see a live **Steps** list, and see background commands.
- `@` finds files and `/` finds skills. Quick Commands, **History**, **Clear context** and **Continue in CLI**.
- Dictate text in Plan, Chat, Needs you and note editors.
- **System > AI CLIs** sets **Compact at** for Claude, Codex and Antigravity.

[Docs](board.md#standalone-terminals)

<img src="features/terminal-chat.png" alt="The Board's Terminal tab: the session list, project tabs, an agent session open in Chat and the Pulse dock" width="100%">

<img src="features/clis-compact.png" alt="AI CLIs on System with the Compact at limits for Claude, Codex and Antigravity" width="100%">


### Virtual Browser

- Watch and use a live browser beside a session, also on a remote build machine, with phone layout, downloads and uploads.
- **Snap & Annotate** marks up a screenshot.
- Local HTML mockups open in the Browser dock by itself at first save and reload as you save them. `cb-browser watch` starts one by hand and `cb-browser unwatch` stops it.

[Docs](board.md#virtual-browser-snapshot-and-annotate)

<img src="features/virtual-browser.png" alt="Virtual Browser beside Chat" width="100%">


### Projects and issue trackers

**Add project** on the Board adds an existing repository or creates a new one. Issues come from GitHub, GitHub Enterprise Server, GitLab, Azure DevOps, Linear, Jira (Cloud, Server and Data Center) or Local Markdown.

[Add a project](board.md#add-a-project) · [Choosing an issue tracker](setup.md#choosing-an-issue-tracker)

<img src="features/add-project.png" alt="Add project on the Board" width="100%">


### Plan

Manage saved plans, paste or drop screenshots, or load a GitHub issue to refine. Compare options in sandboxed HTML, CSS and SVG previews. Use **Revise** to request changes. You can ask another model to review the draft before you file 1 to 40 held issues. You can also start a plan from a Markdown specification, select an element in a saved mockup, and leave review notes on the Board.

[Docs](board.md#control-tower-v2)

<img src="features/plan-decisions.png" alt="The Plan workspace on Decisions: visual option cards rendered in sandboxed previews, a comparison table and the bottom selection dock." width="100%">


### Lanes

On the Rules tab, assign each lane the kinds of card it starts in priority order, or leave a lane open for any kind. Choose whether an idle lane stays free or lends itself to any card, and preview which lane starts each queued card.

[Docs](board.md#rules)

<img src="features/lanes.png" alt="The Lanes view of Rules (Belt & lanes): the Cards at once setting, the Start from shapes, the card kinds to drag onto a lane, three open lanes with the queued issue each would start now, the choice for a lane with nothing of its kinds queued, and the queue through the lanes." width="100%">


### Reviews and step timelines

Open a card to see every step on one timeline with its status, duration bar, review verdicts and fix rounds. Click any finding to read its proof, quoted code, reviewed lines and the judge's reason.

[Docs](board.md#card-steps)

<img src="features/review.png" alt="The Card Inspector of a card in its Test step, on Steps & Timeline: Build, review 2 of 3 and fix 1 done, and the time of each step as a bar: review 1, fix 1 and review 2, each Done, then the tests running." width="100%">


### Done when, checked twice, and a model for each card

Each Done-when item shows the builder's evidence and the reviewer's verdict on it. With Pick settings on, the Judge picks each card's builder, reviewer and judge model and effort, and says why.

[Docs](board.md#settings-for-one-card) · [Pick settings](configuration.md#pick-settings)

<img src="features/donewhen.png" alt="The Card Inspector of a card in its Test step, on its Done when tab: three Done-when items, each with the builder's Met and its evidence, and the reviewer's Evidence holds or its own note." width="100%">


### The Foreman

An interactive Foreman watches the belt in Claude Code, Codex, OpenCode or Antigravity. It wakes on blocked cards, approvals and push errors, sends desktop notifications when a wake waits, and acts under your rules. You can also run a terminal Foreman with `conveyor.sh foreman --cli <name>`.

An idle Antigravity server restart can disconnect the chat. Watchers save wakes until the interactive lease expires. Saved wakes stay on disk. Send a prompt in the same chat to collect them while it holds the role. For unattended work, leave `conveyor.sh foreman --cli antigravity` running in a dedicated terminal. Type `Take over` if asked. The terminal takes over the queue and watches without the chat’s time limit. If it exits and no other session takes over, run the command again to resume its conversation.

[Docs](foreman.md#status-and-wakes)

<img src="features/foreman.png" alt="A Claude Code Foreman session in Chat reporting a blocked card, with a recommendation and three choices." width="100%">


### Every test file, timed and marked

The Tests tab tracks each test file's CPU time against its median, recent runs and status, with files that need a look first. Filter by status, and inspect Test edits by cards to catch changes that weakened a test.

[Docs](board.md#tests-page)

<img src="features/tests.png" alt="Tests, File Explorer: five summary tiles, a search box, filter chips for All, Slower than usual and Flaky, and a table of 8 test files with CPU time, median, change against the median, last runs, clock to CPU, runs and each file's status chip." width="100%">


### Judge, optimize and fix a test file

Open any test file on the Tests tab to judge its health, explain a slowdown, debug a case across models or run a mutation check. Press **Optimize** to get a read-only plan, then **Build** to file its card. A fix button files a card that repairs the file. **Trim Tests** helps you find, review and remove test cases you do not need.

[Docs](board.md#tests-page)

<img src="features/tests-file.png" alt="An opened test file on Tests: its state line, the Judge, Optimize, Run and More buttons, the Overview, Timeline, Judge and Mutation tabs, tiles for CPU now, last runs, last Optimize, clock time, bugs caught and mutants, and its latest runs." width="100%">


### Needs you

The Needs you dock sorts open work across five tabs: All, Blocked, Questions, Ops & Deps and Held Intake. Run Safe Recommended batches in one click, or triage cards with Recommended, `Custom…` or `Always do this`. Handle blocks, pushes, dependencies and held intake, or open the Autopilot Log & Rulings drawer for Undo, Standing-Yes Rules, Always Ask Me Keywords and Recent Rulings Memory.

[Docs](board.md#needs-you)

<img src="features/needs-you.png" alt="The Needs you dock with five tabs, the Safe Recommended batch bar and triage cards offering Recommended, Custom and Always do this buttons." width="100%">


### Cost limits for each card, issue and project

Set dollar limits on the Rules tab for a card, an issue, a project day and a day of all projects. Pause automatically at weekly and 5-hour Claude usage caps. At a limit, Conveyor pauses new cards or stops the card in Needs you with its work kept.

[Docs](configuration.md#dollar-limits)

<img src="features/cost-limits.png" alt="Spend & limits on Rules: Pause at the weekly Claude limit at 90% with 31% used, Pause at the 5-hour Claude limit at 85%, and the Card, Issue and Project daily dollar limits at $10, $25 and $50." width="100%">


### Saved plans and issue refinement

Open 1. Brief & Plans on the Plan tab to start a new idea or load an existing GitHub issue to refine. Paste or drop reference screenshots into the composer, choose the planner CLI and model, and manage Active, Archived and Trash plans.

[Docs](board.md#control-tower-v2)

<img src="features/plan-list.png" alt="1. Brief & Plans on the Plan tab with New idea and Load GitHub issue, planner and model controls, a screenshot drop area and saved plans filtered by Active, Archived or Trash." width="100%">


### Plan draft and review

Open **3. Draft & Review** to read the draft and see its screenshots. Enter changes in **Revise** or click **Review with another model** to see findings in the review drawer. Open **4. Preflight & File** to check the draft before you file 1 to 40 held issues.

[Docs](board.md#control-tower-v2)

<img src="features/plan-doc.png" alt="3. Draft & Review on the Plan tab with the saved draft, the Revise field, the review drawer and controls for filing held issues." width="100%">


### Autopilot Log & Rulings

Open the slide-over Autopilot drawer from Needs You to see what Conveyor handled today. Undo a hold or release in one click, toggle Standing-Yes Rules, edit the Always Ask Me keywords and inspect the Recent Rulings Memory.

[Docs](board.md#control-tower-v2)

<img src="features/needs-autopilot.png" alt="The slide-over Autopilot Log & Rulings drawer showing Handled Today Without Asking with Undo buttons, Standing-Yes Rules, Always Ask Me Keywords and Recent Rulings Memory." width="100%">


### Self-heals and docs sweeps

The Self-heals tab collects self-healing findings, cleanup items and docs drift by area so Conveyor does not build them one by one. Choose **Review batch** on an area to group entries into cards. In **Entries**, you can move an entry up to harm or drop it. Under **Checks & Auto-Fix**, **Run check now** finds entries that main already fixed. **Run comment fix** corrects wrong comments and doc text.

[Docs](board.md#self-heals-tab)

<img src="features/selfheals.png" alt="The Self-heals page with six summary tiles and three area cards showing ages, kinds and counts." width="100%">


### Code Audits

**Code Audits**, on the Self-heals tab, looks for unused code, mismatched data, security findings, silent fallbacks, guard conflicts, resource leaks, concurrency and performance problems, and bugs that come back in your git history.

[Docs](board.md#self-heals-tab)

<img src="features/code-audits.png" alt="Code Audits" width="100%">


### Declined findings

Declined Findings, on Live Floor, lists every declined review finding with who declined it and why, and stops reviewers from repeating invalid claims. Press Build this finding to override a decline, or press Dismiss to clear it.

[Docs](cards.md#declined-findings-and-follow-ups)

<img src="features/declined.png" alt="Declined Findings on Live Floor: five review findings declined by the judge or the code, each with its card, severity and file, why it was declined, and the Build this finding and Dismiss buttons." width="100%">


### Limits and test rules

In Belt & lanes, Testing & checks and Spend & limits on the Rules tab, cap running cards and release test files, set the weekly Claude limit pause and pick where release suites run. The nightly whole-suite run is off until you turn it on. The test switches stop on the first failure, keep tests in the Test step or skip the Test step.

[Docs](board.md#rules)

<img src="features/rules-limits.png" alt="Testing & checks on Rules: the card checks (Lint check, Run the Test step, Run tests in the Test step only, Stop a card's tests at the first failure), and the release test suite's mode, test files at once, the machine it runs on and the Nightly whole-suite test switch." width="100%">


### Models

In Models & AI on the Rules tab, pick the CLI, model and effort for Builder, Reviewer and Judge across Claude Code, Codex, OpenCode and Antigravity. You can also set the most and the least reviews for a card, set Judge rules and assign separate Claude accounts.

[Docs](board.md#rules)

<img src="features/rules-models.png" alt="Models & AI on Rules: the most and least reviews for a card, Minor findings end the reviews, why the last 50 cards stopped reviewing, the Builder, Reviewer and Judge models, Auto-pick models by card group with the models each may use, and the Claude accounts." width="100%">


### Which issues to build

Filter which open issues enter the belt on the Rules tab by priority, follow-up depth, Never build labels and who opened the issue. You can also control dependency waits, large-issue splitting and when new flaky-test issues start held in Queue & intake.

[Docs](board.md#rules)

<img src="features/rules-picking.png" alt="Queue & intake on Rules: Build issues by priority, Never build labels, Wait for the issues it depends on, Follow-up depth, where your, collaborators' and outside issues start, Flaky-test issues start held, and Split large issues with its four limits." width="100%">


### Landing and push

Choose in Landing & push on the Rules tab whether finished cards push automatically, wait for a combined test run or collect in one pull request. You can also require pre-push tests and your approval for visible changes.

[Docs](board.md#rules)

<img src="features/rules-landing.png" alt="Landing & push on Rules: Approve visible changes, Auto-push landed cards, Send landed cards to, Merge pull request, Test before a push and Batch pushes after combined tests." width="100%">


### Done without asking

Turn on standing approvals on the Rules tab so the Foreman handles routine retries, follow-ups and release checks without asking. In Automation & Foreman, you can also start chosen card kinds without GitHub issues.

[Docs](board.md#rules)

<img src="features/rules-standing.png" alt="Automation & Foreman on Rules: the five Foreman acts without asking switches, the five Skip GitHub issues switches, Self-heals expiry, and Auto-file docs sweeps and harm batches." width="100%">


### Pulse (`/pulse`)

Open Pulse from the desktop top-bar Open Pulse icon, at `/pulse` or `/pulse.html`, or with `/pulse` in Claude Code. Watch live steps in the Build Matrix with `(n of m)` split parts, and press `Merge PR` beside Push for an open landing PR. Use `/pulse pane on` and `/pulse pane off` for the Claude Code side pane.

[Docs](units.md#the-dashboard-side-pane)

<img src="features/pulse.png" alt="Pulse showing the header cost and rate, card counts, the Build Matrix with step bars and split parts, and Push beside Merge PR." width="100%">


### Metrics

Metrics & Projections, a view of the Board's System tab, tracks throughput, spend, cycle time and review pass rates per running hour across 24 hours and 7 days. Compare trend charts against the previous period, inspect cost and time by step or model, and check weekly-limit projections.

[Docs](board.md#tabs-and-panels)

<img src="features/metrics.png" alt="Metrics & Projections on System, 7 days: six rate tiles per running hour compared with the previous 7 days, the previous period table, the daily charts of cards landed and cost per running hour, cost by step, time in each step, cost per landed card by model and by project, and reviews to land." width="100%">


### Queue forecast

Queue Forecast, a view of the Board's Queue, counts ready, waiting, held and skipped work and lists what builds next in pick order. Check the queue's dollar forecast and weekly-limit warning, or open a waiting card to see the issues it waits on.

[Docs](board.md#queued-cards-with-no-github-issue)

<img src="features/forecast.png" alt="Queue Forecast on Queue: counts of issues ready to build, waiting on another card, held and skipped by a rule, Builds next in this order with a ready chip on each, and the dollar forecast for the queue." width="100%">


### Landed today

Landed Today, on Live Floor, lists cards that landed or closed as done today, leaving out shut cards and split parts closed as moved out, with their elapsed time, review rounds, push status and cost, plus daily finding totals. Cards without a GitHub issue keep their text here and offer **Save a record on GitHub** to file a closed issue for the commit.

[Docs](board.md#tabs-and-panels)

<img src="features/landed.png" alt="Landed Today on Live Floor: five cards landed and pushed today, each with its start, overall time, landing time, reviews and cost, under the day's total and finding counts." width="100%">


### 3D View of the belt

The 3D View tab shows cards traveling across Build to Push on a live factory floor, with blocked cards and pending approvals in red below. Click any card to inspect its steps, review rounds, reason and cost.

[Docs](board.md#tabs-and-panels)

<img src="belt-3d.gif" alt="The Board's 3D View showing cards moving through Build, Review, Fix, Test, Land and Push, one card looping back to Fix after a review finding, a blocked card waiting in red, and card details on click." width="100%">


## Every feature by area

### Review, the judge and declined findings

[Review and the judge](cards.md#review-and-the-judge) · [Declined findings and follow-ups](cards.md#declined-findings-and-follow-ups)

- **Second-model review.** A second model reviews each card from P0 to P3 with diff-checked proof lines.
- **Visual review inspection.** Read-only reviewers receive copied mockups, terminal frames, screenshots and plans inside their review folder, and cards capture SPA screenshots with `review.screenshots.command` or `shots`.
- **Anti-over-defense rules.** Card and review rules steer builders and reviewers away from defense spirals, silent error masking, redundant internal checks, unshipped compatibility shims and speculative findings.
- **Review rounds.** Set the most and the least reviews for a card, and whether minor findings end the reviews.
- **Judge model.** An optional judge screens findings before fixes run, declines invalid claims, and protects chosen kinds. Non-harm findings never block a card.
- **Follow-ups and outside bugs.** Unrelated bugs and open harm findings become follow-up cards on landing.
- **Warm fix sessions.** Claude and Codex fix sessions resume the cached session to cut repeat cost. The rule Fix session can start them fresh, and `perf` compares the two.
- **Declined findings.** Dismiss or build declined findings on the Board. Conveyor stops reviewers from repeating invalid claims.
- **Judge replay.** Replay past reviews through another judge model to compare cost and decisions.
- **Review block retry.** With the standing yes `review-retry` or auto mode on, Conveyor retries a card that its review blocked, one time for each issue ([Standing yes](foreman.md#standing-yes)).
- **Accepted limits.** List trade-offs under `## Accepted limits` in your README so reviewers skip them. A reviewer still reports a listed trade-off when a card's change gives a concrete wrong output because of it.

### Tests

[Which tests a card runs](configuration.md#which-tests-a-card-runs) · [Tests](cards.md#tests) · [Tests page](board.md#tests-page)

- **Two-tier Card Spine.** List a small, fast set of core test files in `test.cardSpine` and in `pipelineFiles`. Each card runs them, its own test files and the files the test map matches. Put each other bug test in the Release-Tier file of its behavior, which every release runs. The nightly whole-suite test (`rules.nightly`) stays off unless you turn it on ([The recommended two-tier setup](configuration.md#the-recommended-two-tier-setup)).
- **Test map.** Setup detects test files and inline tests and maps them to source files. Cards add the matching tests and reuse passing pre-review runs.
- **Bug cards.** The builder finds or writes a failing test. In core and risk, the reviewer checks whether the test would fail without the fix.
- **Flaky test tracking.** Conveyor files flaky-test issues and skips known flakes on cards while full suites still run them.
- **Main regressions and machine faults.** Main failures open a fix card for regressions, or pause picks and wake the Foreman for machine faults.
- **Reruns and test fixes.** Failed test cases rerun once before fixing, unless the card changed their file, and a card retried after a test failure resumes at Test when its kept work still applies to main.
- **Timing and edit audit.** Track CPU and clock time against each file's median and flag edits that weaken tests.
- **Test analysis and fixes.** On the Tests page, judge health, explain slowdowns, debug across models, run mutation checks, or file fix cards.
- **Auto-filing test rules.** When you turn them on, file rate-limited issues for slow, waiting, flaky, or failing tests while skipping slow-on-purpose files. Setup leaves them off.
- **Shared test slots.** Projects share one CPU-pinned slot pool with push priority, temp limits, and load-scaled timeouts.
- **Test controls.** Fail fast on cards, run tests only in the Test step, skip Test, or test changed files before pushing.
- **Live test progress.** Optional reporters for `node:test`, pytest, Vitest, and Jest stream live test counts.

### Building, linting and landing

[How a card goes](cards.md)

- **Isolated worktrees.** Each card builds in its own git worktree with dependency setup, keeping personal MCP connectors and auto-memory off.
- **One landing at a time.** Cards build and review side by side, and each card lands alone with its own commit. A card whose change still applies to a newer main lands on the tests it already passed.
- **Large issue splitting.** The judge splits oversized issues into smaller cards.
- **Start now.** Press **Start now** to begin a ready card sooner.
- **Done-when checks.** Conveyor verifies every `## Done when` item before review, handles already-done outcomes, and lets you accept specific unmet items with `decide --accept-unmet`.
- **Plans and mockups.** Cards attach and verify stored plan and mockup files for builders and reviewers, preserving mockup parity criteria across split parts.
- **GitHub checks.** GitHub checks can run on each card ([Remote CI checks](configuration.md#remote-ci-checks)).
- **Lint gates.** Lint runs ratchet past existing warnings and check file length. With the rule Lint check on, a change of lint policy needs your yes, unless the card's issue names the file.
- **Push modes.** Hold commits for manual push, push on landing, batch pushes after combined tests, or use a rolling pull request.
- **Issue-free cards.** Run internal card kinds without GitHub issues and file them on GitHub later.
- **Code search.** Sessions use `ast-grep` for syntax search.
- **Parent issues.** Group sub-issues under a parent issue that Conveyor skips and closes after all parts finish. A parent with two parts or more first gets one review of the whole feature.
- **Benefit checks.** An issue whose `Benefit:` or `Guards:` line says `Not measured` or `No live case` waits for the
  owner's release on the Board or `conveyor.sh control release --benefit`, a `Benefit approved:` comment or the
  `benefit-approved` label.
- **Repeat-block detection.** When cards block repeatedly for the same reason, Conveyor adds a plugin problem note for the Foreman, and the Board files it only on your yes.
- **Rollout notes.** Builder and reviewer rollout notes carry into commits and appear under landed cards.

### The self-heals list and the docs list

[Harm or self-heals](cards.md#harm-or-self-heals) · [Self-heals tab](board.md#self-heals-tab)

- **Self-heals list.** Non-harm findings and lower-priority follow-ups park here instead of spawning cards, and unseen entries expire.
- **Docs sweeps.** Docs drift collects on the docs list, with optional automatic sweeps and harm batches.
- **Batch triage.** On the Self-heals tab, inspect proof, bundle entries into a batch card, promote hits to harm, or drop them. Check which entries main already fixed, or let a small model fix wrong comments and doc text.
- **Backlog sorting.** The judge sorts your existing follow-up and audit issues onto the self-heals list or into the queue.
- **Security audit.** Run `conveyor.sh testaction security-audit` to scan source, workflows and Dockerfiles with redacted secrets, direct zero-model findings for exposed credentials and CI privilege risks, and local-card filing on public repositories ([Commands](commands.md)).

### Models, cost control and scheduling

[Models](configuration.md#models) · [Rules](board.md#rules)

- **Multi-CLI models.** Run Builder, Reviewer, Judge, and Tests on Claude Code, Codex, OpenCode, or Antigravity (`agy`) with overrides and Pick for me.
- **Concurrency and lanes.** Cap running cards, assign card kinds to typed lanes, control idle lending, and preview the queue.
- **Settings by card group.** Let the judge choose a builder, reviewer and judge for each card from the models you allow.
- **Queue and dependencies.** Search, sort, and filter by priority, area, label, or status in Queue › Held & Queued. Inspect and edit `Depends on: #N` and models in the Issue Inspector. Use always-on row checkboxes and the sticky bulk bar to start, hold, release, link dependencies, or close checked issues.
- **Accounts and fallback.** Mix subscriptions, local proxies, or API keys with automatic fallback. Conveyor tracks usage limits for each account and switches between Claude accounts and Codex subscriptions. Assign separate build and review Claude accounts.
- **Cost control.** Track spend with custom prices, pause near your weekly Claude limit, and set per-card, per-issue, daily and all-projects daily caps.
- **Rules presets.** Apply built-in or custom rule presets across projects with one-click Undo.

### The Board, /pulse, Foreman, lanes, releases and benchmarks

[The Board](board.md) · [/pulse](units.md) · [Foreman](foreman.md) · [Lanes](lanes.md) · [Releases](releases.md) · [Benchmarks](benchmarks.md)

- **Foreman.** Interactive hooks and plugins run one Foreman per project across Claude Code, Codex, OpenCode and Antigravity. You can use desktop alerts, `/conveyor-belt:away`, `/conveyor-belt:auto` and standing approvals.
- **The Board.** A local HTTPS app streams live updates for local or SSH projects across Terminal (first when enabled), Live Floor, Queue, 3D View, Plan, Rules, Tests, Self-heals, System and Benchmarks. System shows the machine's health, performance and tuning advice. The Board has a Needs you dock, a ⌘K command palette, authenticator logins, shortcuts, phone layouts, and live processes.
- **Remote use and connectors.** Connect Telegram, Slack, Discord or iMessage. Reach the Board over Tailscale Serve and pair a device with a QR code.
- **Plan workspace.** Manage saved plans, paste or drop screenshots, or load a GitHub issue to refine. Compare options in sandboxed previews. Use **Revise** to request changes, ask another model for a review and file 1 to 40 held issues.
- **Needs you dock and Autopilot.** Triage blocked cards, questions, pushes, dependencies and held intake across five tabs. Run Safe Recommended batches, use `Custom…` or `Always do this`, and open the slide-over Autopilot Log & Rulings drawer.
- **Metrics and queue forecast.** Track throughput, spend, cycle time, and quality with charts and limit projections. Preview queued, waiting, held, and skipped work with cost forecasts and `Depends on: #N` editing.
- **Pulse.** Open Pulse from the desktop top-bar [Open Pulse](board.md#pulse) icon, at `/pulse` or `/pulse.html`, or with `/pulse` in Claude Code. Claude Desktop also has a [Conveyor card](units.md#in-claude-desktop). Watch Build Matrix `(n of m)` split parts and press `Merge PR` beside Push.
- **Releases.** Draft commit-checked release notes and run full suites locally, over SSH, on a Namespace Devbox or on GitHub Actions. A release can require a deployment test. Releases reuse passes, rerun after fixes, run hooks, and log overrides.
- **Fast and Research lanes.** Use the Fast lane for hand edits with preview reviews and landing, and the sandboxed Research lane for read-only reports and held issues. Board and Pulse Lanes detect the newest active session across Claude Code, Codex, OpenCode and Antigravity.
- **SWE-bench benchmarks.** Run Docker SWE-bench Verified evaluations from the CLI or Benchmarks tab with custom arms, patch quality, and Drift watch.

### Safety, privacy and approvals

[Privacy](configuration.md#privacy) · [Who opened an issue](configuration.md#who-opened-an-issue)

- **Card guards.** Guard hooks block unsafe git commands, direct shell writes to code, uncapped Node heaps, unauthorized MCP tools, and service restarts.
- **Privacy checks.** When the repository is public on GitHub, Conveyor scans GitHub writes, commits, and releases for secrets, emails, home paths, and custom terms, blocking leaks and masking local records. Before a push or release, they list every finding.
- **Owner approvals.** A change to the owner-approved pipeline files pauses for your approval, and so does a change of lint policy that the card's issue does not name, while Lint check is on. With **Approve visible changes** on (off by default), visible changes pause with optional screenshots until you approve them. A follow-up inherits its parent's approval when the review says the parent's approval covers the change.
- **Author trust rules.** Set Queue or Held defaults for you and collaborators, while outside issues start held and re-hold on edits.
- **Needs-you webhooks.** Send a short HTTPS alert without code or machine names when a card stops in Needs you.

## Release your first issue

Setup holds every open issue and starts new issues held by default, so Conveyor builds nothing until you release one.

1. Open the Board's **Queue** and its **Held & Queued** view. Find an issue in **Held Back**.
2. Select it and press **Release hold** in the **Issue Inspector**, or drag it to **Up Next, Build Order**, to release it ([Held issues and dependencies](board.md#held-issues-and-dependencies)).
3. On **Live Floor**, watch the card in **On the Belt** as it moves through Build, Review, Fix and Test until it lands one commit on your default branch. With **Auto-push landed cards** off (the default), the landed card leaves the belt and shows in **Landed Today** and **Push & Checks** ([How a card goes](cards.md)).
4. In **Push & Checks**, press **Push landed** and press again to confirm. Conveyor runs the full test suite and pushes the commit. The push closes the GitHub issue ([Push landed and Run full test suite](board.md#push-landed-and-run-full-test-suite)).

## Built-in language support

Conveyor works with any repository whose tests run from the shell. It also includes built-in runners and coverage test maps for these languages:

- Single-file test runners (when `.conveyor/project.json` sets no `test.fileCommand`): JavaScript and TypeScript (`node --test`, Vitest, Jest, Mocha, Playwright, `bun test`), Python (`pytest`), Go (`go test`), Rust (`cargo test`), Ruby (`rspec`), Java, Kotlin and Groovy (Gradle or Maven, through `gradlew` or `mvnw`), C# (`dotnet test`), Swift (`swift test`), PHP (PHPUnit), Elixir (`mix test`), Dart and Flutter (`flutter test` or `dart test`), and C and C++ (CTest in a CMake `build/` folder) ([Which tests a card runs](configuration.md#which-tests-a-card-runs)).
- Coverage-based test maps: Node (V8 coverage), Python (coverage.py), Go (`go test -coverprofile`), Rust (`cargo llvm-cov`) and Ruby (SimpleCov). Other languages can use a custom `test.map` file (JSON or lines of areas), `.conveyor/test-links.json`, or file-name matching ([The test map](configuration.md#the-test-map)).

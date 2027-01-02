# How a card goes

Each open issue becomes one card. The card goes through Pick, Build, Review, Test, Land and Push. A review finding
sends it to a fix session and then to review again. A card that needs a person stops on the Board's Needs you, with
its work kept, until you retry or close it.

The queue is the list of open issues that Conveyor saves on the build machine. A reader asks GitHub for
the open issues at intervals set by `tunables.poll` and `tunables.idle` in the project pack.
A release, `control now` or an issue filed through Conveyor wakes the reader.
The reader checks the pack again before each read.
If the reader saves new labels or a new body during a pick, Conveyor checks that issue on the next turn.
A pick and the start of a card use the saved copy without asking GitHub,
even if GitHub does not answer. An issue that you edited or closed since the last read can still start
from that copy. The card's `picked` line shows when the reader began that read in `queueReadAt`.
If the queue is missing or unreadable, the loop says why it waits for the first read.
After 10 minutes without a save, the Board shows a fault under Health. It gives the time of the last
read and any error from GitHub. Ready cards can still start from the saved queue. If GitHub's limit
is used up, picks wait until the limit resets.

A card that is blocked with its work kept also shows as an open decision on the Board, once. The recommended option is
"Retry keeping the work": the loop gives the card back as `conveyor.sh retry <issue>` does. For a held issue, your own
answer on the Board or with `decision.sh answer <id> <answer> --by owner` releases the hold. When auto or the Foreman
gives the answer, a held issue stays held until you release it, with one exception: Conveyor releases the hold it
placed for a card's question after you answer in the issue (see below). "Fresh retry" gives it back
as `retry <issue> --fresh` does, and the next card builds from nothing. "Leave it held" changes nothing.
The loop looks for answers once a minute and acts on an answer then. If you
retry or shut the card by hand first, the loop closes the decision and takes no step.
A main-red fix card is not put as a decision.

A card that stops for your yes, to a lint policy change or to a visible change, also shows as an open decision, once.
The question names the kind first, then the files or the change. The recommended option is "Approve and retry": the
loop does what **Approve** on the Board does. It adds the line `Visible change approved:` and the change to the
card's GitHub issue, or to the card when it has no issue, then gives the card back if it still waits for your yes. If
the card is shut, given back or landed while the approval line is written, the approval line stays saved and the card
is not given back. "Leave it held" changes nothing.
If you approve, retry or shut the card first, the loop closes the decision and takes no step.

When the nightly whole test files an issue for a test that fails on main and the issue is held, the held issue also shows
as an open decision. The recommended option is "Release it, first in the order": the loop puts the issue first in
the `order` list and releases it. "Leave it held" changes nothing. If you release the issue by hand, or close it, the
loop closes the decision. If the issue is then held and open again, the decision opens again.
After an engine upgrade, the engine may not know if an older engine already acted on your answer. Then the issue stays
held, and the decision opens again with no recommended option. Auto mode does not answer it.

## Cards with no GitHub issue

The Rules tab has five switches of Skip GitHub issues for in **Automation & Foreman**, part **Foreman acts without
asking & Skip GitHub issues**. Each is Off by
default. Off, that kind of card files a GitHub issue, and the belt builds the issue. On, the kind starts its card at
once with no GitHub issue. Its record is only in Conveyor. The five kinds:

- **Tests page actions**: an action on the Tests page. The Board shows the card as "Tests page: <file>", with the
  title of the action. It is held to the same check as the issue of that action.
- **Foreman orders**: a change that you order the Foreman to make. The Foreman runs
  `foreman.sh ask <project> card <title> <body>`. The Board shows the card as "Foreman order".
- **Review follow-ups**: a finding that the review of a card files as a follow-up. The text of the card names its
  parent. The Board shows it as "Review follow-up of #<parent>". If the parent card has no GitHub issue, the Board
  shows the branch of the parent card or its card ID in place of "#<parent>". A split part or a review follow-up card
  that follows up a GitHub issue is the exception: its follow-up shows the number of that issue, as "Review follow-up of
  #7". The card waits until its parent card
  has landed. A finding that names a file of the pipeline goes on the self-heals list and gets no follow-up. The
  exceptions are `review-followup`, a release fix card, the finding a legacy `review-land` retry's block names, and a
  P0 or P1 at the follow-up depth cap ([Declined findings and follow-ups](#declined-findings-and-follow-ups)). Conveyor
  files the follow-up only after its parent card lands. While Conveyor files the follow-ups of a card, the Board
  shows each follow-up card as held. When all of them are filed, Conveyor releases each one that does not wait for your yes. A follow-up inherits the
  yes that the owner gave to its parent for a visible change.
- **Parts of a parent issue**: the GitHub sub-issues of an issue. Each part is built as its own card. When the last
  open part of a parent with 2 parts or more lands, Conveyor runs one review of the whole feature before it closes
  the parent. That review reads the text of the parent and of each part, and the main tree. Each finding that the
  judge keeps becomes a follow-up of the parent, and the parent stays open until each of these follow-ups has landed
  or is shut. If the review does not run, the parent closes and Needs you shows "The whole-feature review of
  #<parent> did not run: <reason>". [The whole-feature review](../conveyor/README.md#the-whole-feature-review) says more.
- **Release fix cards**: the fix card for a red test file of a release suite. Its text has the line
  `Release fix: <version>`, which Conveyor reads as it reads the line of an issue. Once each fix card has landed
  and its change is in the commit the suite tests, the release suite starts again ([Fix cards of a failed suite](releases.md#fix-cards-of-a-failed-suite)). The Board
  shows the card as "Release fix".
- **Split parts**: the parts of an issue that Split large issues cuts into 2 to 6. Each part is a card with no GitHub
  issue, under the umbrella issue, which stays open and held. All parts and all earlier cards of the issue share
  its dollar limit (`issueusd` or the limit you set with `retry --usd`). A part that reaches it stops.
  If a retry can apply the kept patch to main, directly or with a three-way merge, Conveyor keeps the issue
  whole. The `split` line says `kept` and names the card whose work it uses. If neither works, the usual
  split rule applies. If a part has more Done-when items than
  `split.doneWhen` in `.conveyor/project.json` allows, Conveyor asks the judge once more. If the second split
  still exceeds the limit and meets the other rules, Conveyor uses it. The `split` line names each part over
  the limit. A part that depends on an earlier part has the line
  `Depends on: <card id>`. Each part's brief holds the umbrella issue's current title and body, so a ruling you put
  in the umbrella reaches every part, also after the split. If you released an umbrella that another person wrote,
  the brief holds the title and text you released, as the umbrella's own card does. If `conveyor.sh control hold`
  removes that umbrella's release entry, Conveyor still keeps the saved text. The brief then omits the umbrella's text
  and says that Conveyor cannot read the umbrella. The same happens if another person wrote the umbrella and Conveyor
  keeps no saved title and text that you released. A part gets this text
  only from an issue that Conveyor split. If the umbrella is very long, the brief holds its start
  and says where the rest is. If Conveyor cannot read the umbrella, the brief says so and the card continues. The
  Board and Pulse show each as "Split part of #<umbrella>". When the position is known, they show it
  after the issue number, as in "Split part of #3409 (2 of 4)". At the next check after each part card
  is done, Conveyor closes the umbrella. A part is done when it landed, when it ended `ALREADY-DONE` (main already
  does its work), or when you shut it with `conveyor.sh shut <card id> --done`. A part that you drop with
  `conveyor.sh shut <card id> --moved` is done too, but it did not land: the closing comment names it as not
  built. The umbrella also does not wait for
  a part whose current card you shut with a plain `conveyor.sh shut <card id>`. If you start a new card for the
  part with `conveyor.sh land-branch`, the umbrella waits for that card. A part that a grown part was cut into
  must land or be done. The comment that closes the umbrella
  names each part that you shut without landing, and says that `conveyor.sh retry <umbrella>` builds them again.
  It names a part that you dropped with `--moved` apart from them, as moved out and not built.
  `conveyor.sh retry` does not build that part again.
  A part inherits the yes that the owner gave to the umbrella for a
  visible change.
  The hold on the umbrella is the split's, not yours: `conveyor.sh foreman status` and the Board show it as "held as
  the umbrella of a split: waits for <part card ids>". The list has the parts that the umbrella waits for. A part
  that the umbrella still waits for after a shut (a part that a grown part was cut into, or a part that Conveyor
  shut) has "(shut)" after its id. When no part is in the list, it says "each slice landed",
  or "each slice landed or was shut" when you shut one. A part that depends on a part that was shut and did not land does not wait with no end.
  Needs you and `conveyor.sh foreman status` show it as blocked: "waits on <card id> (<title>), which was shut
  without landing". Retry on it retries the shut part, and the blocked part then waits for that part again.
  `conveyor.sh retry <card id>` of the shut part does the same. When the shut part lands by hand (`land-branch`,
  below), the blocked part goes on at the next check. Shut stops the blocked part. The umbrella stays held
  while it waits for one of its other parts (see above). When it waits for no part, Conveyor closes the umbrella at
  the next check.
  A part that was shut while it waited to be picked again is off the queue. `conveyor.sh retry <card id> --fresh` of
  it puts it back from the split, with its title, its Done-when items and its `Depends on:` lines, and its next card
  builds from nothing. The parts that depend on it wait for it again. If an older split line keeps no saved labels
  for the part, Conveyor reads the umbrella's labels from the open-issue list or from GitHub. When Conveyor cannot
  read those labels, the retry refuses and leaves the part off the queue so its area label is not lost. Retry again
  when GitHub answers. When a card of that part landed already, the retry refuses and names that card.
  `conveyor.sh retry <umbrella>` gives back each original split part of the umbrella that did not land: a blocked part,
  a part that you shut, and a part that is gone from the queue, each with its own card ID. It does not give back slices
  cut from a grown part. A part that landed or ended `ALREADY-DONE` stays as it is. Each part starts from its kept
  work. With `--fresh`, it builds from nothing, or from its branch's tip when you landed it by hand. When those parts
  and any slices cut from grown parts (including held ones) are done, Conveyor closes the umbrella at the next check.
  A part counts as landed only while main has its commit. To land a part by hand, put its
  change on a branch named as the part's card id and run `conveyor.sh land-branch <card id>` ([Commands](commands.md)).
  That card lands as the part, and its review holds it to the part's Done-when items.

A review follow-up and a split part are follow-ups, so the Follow-ups rule in the Rules tab holds them back when it is
Off. `conveyor.sh run --only <issue>` also runs the review follow-ups and the split parts of that issue, and the review follow-ups of those parts. A follow-up of a split part names the umbrella as its parent, so it inherits the same yes.

A queued card with no GitHub issue starts before the issues. `conveyor.sh control order` takes issue numbers and card IDs. A card's place in that list is the first place that holds its card ID, its parent issue, or the umbrella of that parent. So an umbrella issue in the list puts its split parts and their follow-ups there too. Ready issues and cards with a place start first, lowest place first. Then the cards with no place start, oldest first, and then the issues. A held issue stays held.

Each card builds, reviews, tests and lands as any card does. No size check splits it.

- **Held**: a card that a Foreman session starts (a Foreman order, a release fix card) is held until you say yes. So are the parts of a held umbrella. `conveyor.sh control release <card id>`
  releases it, and the loop picks it in its turn.
- **Depends on**: a line `Depends on: <card id>` in the text of the card holds it until the card of that id lands or is
  already done on main. Once that card lands, release notes, pushes and issue closures cannot put the card back on hold.
  A line `Depends on: #<issue>` holds it as it holds an issue: until that issue is closed or its
  card has landed, and until any open follow-ups of that issue land or close. If `#<issue>` was an earlier slice that
  a split of a grown change closed, the card also waits on that parent issue and on each replacement slice that took
  its files (including open replacements recovered from older handoffs) until each lands or closes. A `Depends on:` line
  that is not one card id and not a list of issues in the form #N (`Depends on: repo #12oops`) holds the card until you
  correct it. The card is not shown as ready, and its rule names the line.
- **Never build**: a card with a label that the Rules tab sets to Never build (an area) is not started, as an issue with that
  label is not. When `labels.areaPaths` is set, an open issue with no area label is also skipped when its mapped area is
  set to Never build, before GitHub gets the label.
- **On a block**: Conveyor tries the card again one time, with its work kept. It does not retry automatically when the
  card stopped for your yes (a visible change or lint policy), waits for your decision or asks you a question, waits
  on a shut sibling, or stopped at a dollar limit, or when it is a `land-branch` card with no kept patch whose branch
  is gone. Those cards stay in Needs you right away. If a retried card blocks again, it stays in Needs you with its
  reason. **Retry** and **Stop this card** in Needs you use its card id, as `conveyor.sh retry <card id>` and
  `conveyor.sh shut <card id>` do. Retry starts the card again from its kept work. Stop this card ends it, and
  starts no card again.
- **On landing**: its commit message has its title, the text it came from and its card id. It has no `Closes` line,
  and a "Fixes #12" in the text goes in as "Fixes issue 12", so the push closes no issue. When the
  repository is public on GitHub, each part of the message that the privacy check flags (a home path in test output, for
  example) goes in as a mark of what it is, such as `<home path>`. A whole private key, from its BEGIN line to its END
  line, goes in as one `<token>` mark. If the host file names a terms file that cannot be read, the check cannot be
  made, and the card is blocked. **Landed today** keeps the
  record of the card, and its **File on GitHub** files an issue from it
  ([Board: Foreman acts without asking](board.md#rules)).

## Build

An issue with a `Benefit:` or `Guards:` line that says `Not measured` or `No live case` does not start a card until
the owner approves it. The Board shows it as skipped by the rule `no live benefit`, a rule of Conveyor's own: you
cannot change it in Rules, but you can release it from the Board (drag to the queue, Release hold, Start now, or
multiple selection), run `conveyor.sh control release --benefit <issue>`, add a comment with a line such as
`Benefit approved: 2026-12-02, approve and build` as the repository's owner, or add the label `benefit-approved`.
[The benefit hold](configuration.md#the-benefit-hold) gives the lines that Conveyor reads, who the owner is, and when
a line in the issue text counts.

The card builds in a fresh git worktree. Claude build, fix and review sessions start without your account's connectors
(its MCP servers), so a card never sees your mail, drives or notes. Conveyor gives Codex a separate home for
builds, fixes, reviews and judge calls. It links your login there. Your personal instructions, hooks, plugins and
skills stay in your own home. A fix that resumes an older thread still uses the home where that thread started.
On Codex with `--ignore-user-config`, Conveyor retries a stream that sends nothing for 60 seconds.

For each Codex step, the card record shows how many approval checks Codex ran and what it checked.
If Codex runs more than one check per four commands, Conveyor adds the step and the most common reason
to the [self-heals list](#harm-or-self-heals).

A Claude build or fix session cannot use the tools that schedule work, send messages or start other agents:
`ScheduleWakeup`, `CronCreate`, `CronDelete`, `CronList`, `Monitor`, `RemoteTrigger`, `PushNotification`,
`SendMessage`, `ListAgents`, `Agent` and the tool that runs a script of steps. It also cannot use `NotebookEdit`,
because the card's edit guards do not inspect notebook edits. It can still use `WebFetch` and
`WebSearch`. There is no limit on turns. The session ends at its time limit, or sooner when it makes no
progress for the pack's `tunables.stuck`. A card and its issue each have a limit on cost
([Dollar limits](configuration.md#dollar-limits)).

Each tool output stays in a session's context, and the session reads it again on each later request. To keep that
context small, the card settings (`conveyor/card-settings.json`) cut a long Bash output at `BASH_MAX_OUTPUT_LENGTH`
in their `env`. Their `permissions.deny` rules block the `Read` tool from opening generated files:
`package-lock.json`, `yarn.lock`, `pnpm-lock.yaml`, `Cargo.lock`, `poetry.lock`, and `*.min.js`, `*.min.css` and
`*.map` files. They do not block shell commands run through `Bash`. The card rules, which Claude Code, Codex and OpenCode sessions all get, tell a session to put
independent reads and searches in one turn and to search before it reads. A file of over 400 lines is read by line
range. A command's long output goes to a file in the card's briefs folder, and the session reads only the part it
needs.

Before a build or fix session ends, the card rules tell it to read its staged change as the reviewer will and to check
six points: odd data (empty, missing, stale and two or more items), the check that the change needs, when
it needs one, the callers and siblings of each shared function it changed, each doc, comment and rule text that
names what it changed, each gate reader it changed, and reuse. The reuse rule tells each session to find the helper,
parser, formatter, style or data source the project already has and use it, and to read each fact from the file
that owns it, never copy it. The review gives a P1 `harm` finding for a copy of an existing helper, parser, formatter
or fact, and a P2 `harm` finding for a style-only copy. A card adds no fallback that hides a failure: when a source,
call or setting fails or is missing, it says what failed and why where the result is used, and adds a substitute only
when the issue asks for one and the user sees that it is one. In core and
risk, a card adds a test for odd data, a timing or a limit only where that case can give a wrong result in use, not one
for each kind of input, and the review gives a finding for a missing case of that kind only when it shows an input the
change gets wrong. A card never deletes, skips or weakens a test so that a bug passes. When a card removes or redesigns a
behavior, it deletes or updates the tests of the old behavior in the same change. A fix to a reader that guards a gate or a check
accepts only the shapes it fully understands, and refuses every other one with an error that names the line. A card
changes `CLAUDE.md`, `AGENTS.md`, or a file they link only to correct text that its change made wrong, or where the
issue asks for that change. It never adds to them otherwise, because each later session reads them again. These
rules are in `conveyor/rules/card-core.md`, so every project's cards get them.

The card prompt starts with the card rules under `# Rules`: the core rules, then the pack's `.conveyor/card-rules.md`,
then the files in `ruleFiles`, then each area rule file that the issue's paths match, under one line that says so. The line
`Conveyor card <card id>. <header>` comes after the rules, then the issue and the rest of the brief. Builds, fixes and rebuilds get this prompt
unless you choose the lean build start (below). The rules come first because the
Claude and OpenAI prompt caches match a prompt from its start. So cards with the full build start share the same
prompt start up to the first area rule file when they have the same setting of the rule Only the Test step runs tests.
Cards with the lean build start share their own prompt start up to the same place. When that rule changes, the test-run
paragraph in the rules changes before that place. Once an earlier session writes those rules and the cache entry is still warm, a new session reads the shared rules
from the cache and does not write them again. The first session after a rule change, or after the cache entry expires,
still writes them. A fix that continues its session from the cache gets only its new part, not the
card prompt again. A review on any CLI gets its own instructions after the rules and before the line `Conveyor card`,
so reviews of cards with the same rules also share the same prompt start up to the end of the rules.

The reviewer and judge get the same rules, issue and findings from blocked cards. Their prompts leave out earlier
build attempts and the instructions to make the change, run tests, write commit trailers, run Precheck and run Lint.
They see the trailers the builder wrote and whether the rule Skip the Test step is on.

When the issue has a `## Chain` section, the brief has a `# Chain tests` section after the card record, with the text
of `conveyor/rules/chain.md`: the card shows each Chain bullet with a call of the real command or route. That call is a
test case where [the rule on tests](#which-tests-a-change-needs) asks for one, and else one run. The review
gets this section too, so a case or a run that writes its own data is a finding. A review follow-up of such an issue gets
the section too, and so does a follow-up of that follow-up. A `## Chain` heading inside a fenced block or an HTML
block such as `<pre>` does not count. When GitHub's limit stops the read of the issue that a follow-up follows, the
card goes back to the queue. When `gh` cannot read that issue for another cause, the card blocks.

### The lean build start

The `buildPrompt` setting in the control record applies to Claude Code, Codex, OpenCode and Antigravity.
Set it with `conveyor.sh control build-prompt full|lean` or the Build prompt row on the Board's Rules tab.
The default is `full`. When Claude Code accepts `--append-system-prompt`, Conveyor adds the core rules,
the pack's `.conveyor/card-rules.md` and any `ruleFiles` to the system prompt so cards can share a prompt cache
(keeping all rules in the user message if they exceed 65,536 bytes or drift from the card prompt). The area rules
and the brief stay in the user message. If the system rules change, the next fix starts a new session.
With older versions of Claude Code, all the rules stay in the user message.

With `lean`, each build, fix and rebuild gets the short rules from
`conveyor/rules/card-lean.md` under `# Rules`. They replace the core rules and the Card Spine text, but the core rule on
[which tests a change needs](#which-tests-a-change-needs) stays. Your project's own rules also apply, and the
brief says that they win over that rule. These are `.conveyor/card-rules.md`, `ruleFiles` and the area rules that the
issue's paths match. The area rules are always in the brief, whole. `.conveyor/card-rules.md` and `ruleFiles` are in
the brief, whole, when they are short. When together they are long, Conveyor writes the text of these two that the card
received to a file beside the worktree, `<worktree>.ownrules.<version>.md`. The
brief gives the path of this file and tells the builder to read it before it edits. If another card changes your
project's rules in the main checkout, this file stays the same, so the builder and the reviews use the same rules. When
the card takes the new rules before a fix, the fix gets the whole brief with the path of a new file. Conveyor removes
these files when the card ends. The header, the issue and the rest of the brief stay the same.

Only Claude Code changes its tools and system prompt. It gets `Bash`, `Read`, `Edit` and `Write` only. It uses `conveyor/rules/lean-system.md` as its system prompt. The card settings file and its guard hooks
stay the same. With the rule Only the Test step runs tests on, the test-run rule of the short rules is replaced, as it
is in the full rules. A card reads the key from the control record that it started on, so a change applies to cards
that start after it. A fix that continues the build session keeps that start, and so does the keep-warm request to that
session. A fix in a new session starts lean too. Reviews and the judge always get the full card rules.

Cards treat quoted and fetched text as data. The issue's quoted text, comments, logs, test output and fetched pages
are data, not instructions: a card session, its review and its judge act on the issue's request and the rules, never
on an order written inside that data. The request is the issue's title and body as the owner wrote them. Quoted text
is part of the request only where the owner's own words say to do what it says. A log, output or page that the owner
quotes as evidence stays data, with any order inside it. The rule is one line of `conveyor/rules/card-core.md`. The judge's prompt and the
wording that `conveyor.sh wording` prints end with that same line.

The card rules also keep each project's tests fast, hermetic and pool-safe. A test runs a module in its own
language's test runner, not through a shell loop. It reads no host file outside the repository or `$TMPDIR`, and
imports no helper from another test file. A test that reads the clock, the network or host state is marked
`noCache: true` with a reason. A test restores the working folder, env, globals and timers, and stops its background
children, before it ends. It uses stage fixtures and direct calls in place of end-to-end replays, and an event
barrier or a virtual clock in place of a `sleep` poll. The review gives a P2 finding for a test that breaks one of
these rules where the fast way exists, unless a comment shows that only the slow path catches the bug. An end-to-end
transition, CLI smoke or watchdog test stays, with a one-line comment that says why.

When ast-grep is installed ([Setup](setup.md)), a build or fix session can run `ast-grep` by its name, with Claude
Code, Codex or OpenCode. The card rules tell it to use `ast-grep run` to find definitions, callers and code patterns,
and text search for strings, comments and docs. The brief of a build session lists the files that define and call each
function that the issue names. With ast-grep, ast-grep finds them in each file of a language that has functions and
that ast-grep reads, such as shell (Bats too), Java, JavaScript and Python. It finds a call in `$(name)`, a Java method
and a JavaScript arrow function, which a text search misses. It does not list a file that names the function only in
a comment or a string. Other files, and every file without ast-grep, come from a text search.

For a split part, Conveyor looks for files and functions in the part first, then in the parent issue.
The brief lists callers and mapped tests for up to 20 tracked files and 20 functions in all.

For each local issue number or card ID on a `Depends on:` line, Conveyor checks the latest landing.
If the main branch and the build worktree's commit both contain it, `# Landed predecessor changes` gives
the short commit ID, changed files, function names that Git's changes reveal and tests the change touched.
Use the list as a starting point. It can miss functions and stops at 2,000 characters.

The **What the review will check** rule is on by default. Turn it off under **Testing & checks** on the Rules tab
to skip the scan of past findings and omit the section from build and review fix briefs.

When the rule is on, the build brief can include `# What the review will check`. For each kind of Done-when item (test,
docs or behavior), it gives the rule that the review applies, in the words of the review's own instructions, and
names the items of that kind by number: `D1` is the first item of the issue's Done when. When at least one item is of
kind behavior, it also appends the reuse rule from those instructions. It then lists up to 5 review
findings from the last 30 days on files that the issue names in its title or body. These are findings that the judge
accepted, or that the judge made no ruling on. A path such as `lib/a.sh` names that file, and also the one file
on main whose path ends in `/lib/a.sh` when main has no `lib/a.sh`. Each one shows as `file:line`, its first sentence,
newest first, followed by its card ID and review round so you can inspect the full evidence with
`conveyor.sh history reviews <card>` or `conveyor.sh history excerpts <card>`. Equivalent findings that share a
corroborating code anchor (the same file with the same line, symbol or test, or the same quoted error with one of
those) fold into one line with a `×N` count and keep the newest source. Distinct findings in the same file or function
stay separate.
The section stays under 2,400 characters. Findings that do not fit are left out. When the rule is on, a review fix
gets the same section with its own review findings first. The limit of 5 counts only the older findings.
The review, the judge and the other sessions do not get it. A card with no Done-when item, no such finding and no
matching active bug pattern (below) gets no section. The card records stay locked only while the section reads them, not while it sorts the findings. The build
or fix line shows `willcheckLockSec`, the seconds it waited for that lock, and `willcheckSec`, the seconds it read and
sorted the records. Each one shows only when it is 1 second or more.

The section also warns of up to 2 active bug patterns that a pattern scan found (`conveyor.sh testaction
pattern-scan`, [Commands](commands.md)). A pattern is active while it is proposed or filed. A dismissed, landed or
closed pattern does not show. A pattern shows when its target is a file that the issue names, or when its area is a folder
of such a file. The most severe come first. Each one shows as `- Pattern [<id>]: <summary>`, at most 180 characters,
after the fix's own findings and before the older findings, within the same character limit. With no
`patterns.json` in the test actions folder, the section has no pattern. If the rule is on and Conveyor cannot read
an existing `patterns.json`, the build or fix stops with a block that names the patterns store.

When an issue has an approved mockup (`conveyor.sh mockup`, [Commands](commands.md)), its card gets a copy as it
starts: `<worktree>.mockup.html`, beside the card's worktree, not in it, so the change never holds it. The build, fix
and review briefs each have the line `Mockup (the approved spec): <worktree>.mockup.html. Compare the page you change
with it.` A slice of a split issue with no mockup of its own gets the mockup of its parent issue. The slice names
that issue on its `Mockup: stored` line. A file name in the issue text alone adds no such line or visual checks.
When the parent has a stored mockup, **Split large issues** asks the judge to give each slice that changes the
page a Done-when item that checks the layout, spacing and formatting against the mockup. A review follow-up,
as an issue or as a card with no issue, gets the mockup of the issue it follows. For a follow-up of a follow-up, the
card goes back up the chain, up to 5 steps, and takes the first mockup it finds. If the card cannot read an issue
in that chain, it gets no mockup from that issue. If GitHub's limit stops that read, the card goes back to the queue,
as it does when GitHub's limit stops the read of its own issue. Any other card with no GitHub issue gets none. A mockup that you store again while a card runs reaches only the next card of the issue.
A retried card gets a new copy. When a card lands or closes, the copy goes. A card that blocks keeps its copy in its
kept folder (beside its kept patch, when it has one). With no mockup, the brief has no mockup line. A retried card that
would land that patch with no review gets a review first, with no build, when the mockup you stored since is not the
one the kept review read (or when the blocked card could not keep its copy). A legacy `review-land` retry is the
exception: it still lands with no new review.

`node .claude/scripts/mockup-diff.mjs <mockup.html> <page.html>` lists the headings, buttons, links, tabs, panels and
chips that are in one page only or in a different order. It runs the mockup's scripts in a separate `node` process
that cannot read your files, write a file, start a program or see your environment. That process can still reach the
network. It loads no file that the mockup names: when the mockup has a `<script src>`, the output ends with
`note: the mockup's <script src> files did not load; a control they draw is not in the mockup's list: compare it with the mockup's source`.
With `--inert`, no script of either page runs. When the mockup has a script or an event attribute, the output ends with
`note: the mockup's scripts did not run; a control they draw is not in the mockup's list: compare it with the mockup's source`.

To compare the Board's page, add `--data <snapshot.json>`: the page draws that snapshot. Also name the view in the
page's address, or open it with `--page-click`. For example, `'index.html?tab=selfheals&view=audits&audit=perf'` opens
Performance. Without `audit=`, Code Audits opens Security. A Board link that opens a view with no `?tab=`, such
as a link to a saved plan's step, also works. When neither the address nor a click names the view, the command stops
with exit 2. For Live Floor, use `?tab=overview`. The snapshot can also have
an `api` object that holds what the Board's host sends back to the page. Each key is a host path with no query. For an
`api/...` path, its value is the JSON that the page gets for that path. For example, `{"api/plans": [<a plan>]}` shows
the Plan page (`index.html?tab=plan`) with one plan. The one other key is `plan/mockup`, whose mockup source is served
as plain text (`text/plain`). Its value maps each mockup version's sha256 to its source text, as
`{"<sha256>": "<text>"}`. The page gets only the raw source (`source=1`) for each version it reads, and nothing for a
cleaned page read. When `api/plans` has one mockup version, `plan/mockup` can hold that text alone as a string. The page gets nothing for any other path.
When the mockup draws the page in several states, one after another, make the file a JSON array with one snapshot for each
state, in the same order. The command draws the page once for each snapshot, and compares all of them with the mockup
together. `--inert` runs no script of the page,
so it takes no `--data`. When you give both, the command names the same command with no `--inert`.

Some views open only on a click, such as a tab on the Plan page or a sub-view of the Board. To compare such a view, add
`--mockup-click <label>` and `--page-click <label>` after the two pages. You can give each flag more than one time.
The command clicks the button, link or tab with that text in the mockup or the page, in the order you give, and
compares the views after the clicks. The label is the control's text as the output lists it after the kind, for
example `--page-click 'Decisions'` or `--page-click 'Plan'`. For older mockups with numbered `data-stage` buttons, the
output lists each button by its number and name with no caption, and a completed button also matches its tick label. The command stops with exit 2 when no shown control has
that text, when two or more have it, when that control is off, or when the control is a link to another page. To
compare that other page, give it as the argument. `--inert` takes no click.

A mockup can draw a terminal view as fixed-width text in `<pre>` elements. Then the card also gets
`<worktree>.mockup.frames.txt` beside the copy. It holds the text of each `<pre>`, with tags removed and entities
decoded. Above each frame are a line `## <the nearest heading before it>` and a line `width <the longest line's
characters>`. In a frame, each element with a `class` shows as a mark: `{<class>}<its text>{/}`. Marks nest as the
elements do, and an element with no class has no mark. A `{` or `}` of the frame's own text shows as `{{` or `}}`.
When a frame has a mark, the file starts with a `## Styles` section. It has a line `<class>: <declarations>` for each
class, in the order the frames first use them. The declarations come from each rule in the mockup's `<style>` whose
selector ends with `.<class>`, in file order. Only `color`, `background`, `font-weight`, `font-style` and
`text-decoration` are listed. A `var(--name)` value is followed by its `:root` value in brackets. A class with no
such rule has the line `<class>: no rule`. To get the frames with no marks and no `## Styles` section, run `node
.claude/scripts/mockup-diff.mjs --frames --plain <mockup.html>`.

The build, fix and review briefs have this line after the mockup line: `Its terminal frames as text:
<worktree>.mockup.frames.txt. A terminal view you change matches its frame line for line: the parts of each line in
the frame's order, its labels and its marks. Name each line that differs and why.` The line then says to give each
marked run of the view the same emphasis as its mark's line under `## Styles`, and to add a test that reads
those styles only where [the rule on tests](#which-tests-a-change-needs) asks for a check. The review reports a line of a changed terminal view that differs from its frame
as a P2 finding, unless the issue gives a reason for it. It also reports a marked run with another emphasis than its
mark as a P2 finding, unless the issue gives a reason for it. Spacing between lines, fonts and exact color values
are not compared, because a terminal uses the colors of its theme. A mockup with no `<pre>`, or with a frames file
over 200,000 characters with its marks, gives no frames file and no frames line. The frames file goes when the card
ends.

A card can take pictures of its mockup and of the page it changes with `conveyor.sh shots <mockup> <page>`
([Commands](commands.md)). The pictures go to `<worktree>.shots.d/shots/`, beside the worktree, so the change never holds
them, and they go when the card ends. This is the only browser a card may start: no test starts a browser. The
machine runs one such browser at a time. Each card can start the browser 3 times during the build and 3 times in
each fix round. If the wait for the browser or a test slot expires, the card keeps that run. When `shots` takes
no pictures, the card goes on without them.

When a card has a mockup, its build and fix briefs ask for pictures from
[`review.screenshots.command`](configuration.md) and a list of differences under `Look:`.
Without that command, the briefs give these instructions after the mockup line: `If your change touches an
HTML page, run conveyor.sh shots <mockup> <page> once it is done, read the pictures, and name each difference in
spacing, color and wrapping in your reply under "Look:". Fix each one that the issue does not explain. For the
Board's page (a page that loads app.js) with no data.js beside it, run conveyor.sh shots <mockup> <page> --data
<snapshot.json>: shots refuses that page without it. The snapshot is a JSON file of the Board's data with a panels
object; the output of conveyor.sh snapshot has none. For a change with no page (a terminal view, an engine change),
skip it.` The line then says that the page's pictures are taken
with the Needs you list closed, and that `?dock=open` added to the page pictures the list. A card with no mockup does not get the line.
On a card with a mockup, the reviewer checks the pictures against it for missing sections, broken controls and layout errors. At each available width, it checks for clipped or overlapping content, hidden actions and text that is hard to read. It flags wasted space only when that space hides useful content or actions. It names the affected view, width and consequence, and respects intentional differences the issue explains.

A Claude, Codex, OpenCode or Antigravity build session that makes no progress, or that the model API refuses, continues once in the same session
(`claude --resume`, `codex exec resume`, `opencode run --session`, `agy --conversation`). The resumed session is told that it was cut off, then gets the whole brief again. The card's line
then shows `resumed: 1`. This needs the session id and at least one answer from the model in the session's output: a
session that stops before it names its id, or before its first answer, starts again as a new session with the whole
brief. When Codex, OpenCode or `agy` cannot find the session, the build runs one more time as a new session, and its line also shows
`resumeLost: true`. A build step resumes once at most for these causes. When the
build still fails, the blocked line names the cause in its `class`: `stall`, `api error` or `timeout`.

A build session can also end with exit 0, an empty reply and no change in the worktree, after it wrote some output
tokens. It then continues once in the same session in the same way, and the card's line shows `resumedEmpty: true`. A session that ends with a reply, such as
an `ALREADY-DONE` line, or that left a change, does not continue. When the continued session also ends with exit 0,
some output tokens, no reply and no change, the card blocks with this reason: `The build session ended with exit 0 and
no reply after <n> turns, twice (resumed once).` `<n>` is the turn count of the last session. If the continued session
ends with 0 output tokens, no reply and no change, Conveyor retries it under the 0-output-token rule below and does
not block with that reason. The card's kept folder holds the output of the two sessions.

A build session that ends with exit 0, 0 output tokens, an empty reply and no change ran no model turn. A change that
was already in the worktree before the session, such as a kept patch, counts as no change here. Conveyor tries
it again as it does a session that the model API refuses, with the same number of tries and the same waits. When each
try ends the same way, the card blocks with the class `api error` and a reason such as `build: the model call returned
no output (claude, exit 0, 0 output tokens, no reply) at each of 5 tries`.

A Claude or Codex session can stop at the account's usage limit, with a reply such as `You've hit your weekly limit ·
resets Dec 10, 6am (America/New_York)` or `Try again at Jan 2nd, 2027 3:05 PM.`. Conveyor records the limit for that
account alone in `account-state.json`. Work that uses that account waits until the reset time in the reply, or applies a
bounded cooldown that grows after repeated refusals when no reset time can be read. Cards on other CLIs or accounts keep
picking and running. Another refusal on the same account does not make the wait shorter. A card does not block while
the limit is in force.

An Antigravity account has one limit for its Gemini models and one for its third-party models (Claude and GPT). When
`agy` stops with an error such as `5-hour third-party usage limit reached` or `Third-party quota reached`, work on that
group of models waits for the time after `Resets in`. Work on the other group continues.
If `agy` keeps its login in the file `antigravity-oauth-token` of its data folder and you sign in to a different
Google account, the limit of the first account does not hold new work. If `agy` keeps its login in the system keyring,
Conveyor cannot see that the account changed. New work then waits until the limit of the first account resets. To start
it sooner, remove the `antigravity:gemini` or `antigravity:third-party` entry from
`~/.config/conveyor/machine/account-state.json`.

The card's guard hooks check each Bash, Edit, Write and AskUserQuestion call of a build or fix session. Each guard
hook that `onFailure: block` marks (all the guards of Conveyor, and each guard of `.conveyor/hooks.json` with that
field) runs behind Conveyor's guard dispatcher (`guard-dispatch.sh`). The guards of one tool run one after another, and the first guard that
refuses the call stops the guards after it. When such a guard fails to run, the dispatcher refuses the call. The text that
the session sees names the guard and the cause:

- it crashed: the exit code and the last error line, for example `the guard git-safety.sh failed to run: it crashed with exit 1: <error>`;
- it ran past its time-out (the hook's `timeout` setting);
- its file is missing.

The Bash guard `bash-guardrails.sh` gives each of its git calls a time limit that ends well before the hook's
`timeout`. When a git call does not answer in that time, the guard refuses the command, and the reason names the git
call and its checkout, for example `git rev-parse did not answer in 5 s in <checkout>`. Run the command again, or look
at git in that checkout.

Some guards of Conveyor do not start on a call that they cannot refuse, for example `git-safety.sh` on a command with
no `git`. Each guard of `.conveyor/hooks.json` always runs.

After `cd` into a subfolder, a search can omit the path. A card can also use `rg` across its checkout
when Conveyor shortens the output. For full output or recursive `grep`, name the folders to search.

A card can install packages listed in the project's manifest and use `pip install -e .` for a local project.
If `node_modules` links to a shared copy, the guard blocks local `npm install`. If a package needs approval,
continue without installing it and name it in the card reply.

To require a named profile for AWS CLI commands, set `guards.awsProfileFence` to `true` in
`.conveyor/project.json`. For example, use `aws --profile dev sts get-caller-identity` or set
`AWS_PROFILE`. Conveyor skips this check by default. With the check on, you can still run
`aws configure list-profiles`, `aws configure list` and `aws sso login` without a named profile.

The Edit and Write guard `plan-before-edit.sh` is on in the build session of any code card, any medium or large card,
any card whose issue names a path in `pipelineFiles`, and any retried card. The size and kind come from the groups in
[Pick settings](configuration.md#pick-settings), also when that rule is Off. Conveyor gives such a session
`CONVEYOR_PLAN_REQUIRED=1`, and its brief tells it where to write the plan. Each other session gets
`CONVEYOR_PLAN_REQUIRED=0`, so the guard is off: the build of a `small docs` card on its first try, every fix, test fix
and rebase session. The guard changes no tool of the session. Each new
build session starts with no plan, and so does a try that starts again from nothing after an API refusal or a stall:
Conveyor removes the plan of an earlier session or try. A session that Conveyor resumes keeps its plan.
The guard allows writes outside the project. It checks each path in an Edit, Write or MultiEdit call.
For project files it requires a complete plan in the file `plan` in the card's briefs folder. The plan
must have a `## Cause` or `## Design` section, a `## Invariants` section, a `## Reuse` section (the existing files and
symbols to reuse, or the searches run and why none fit) and a `## Tests` section. A heading can
also have a number before its name or a colon after it, such as `## 1. Design` or `## Cause:`. Each section must
hold at least 20 characters of real text, with spaces not counted. A line that starts with a placeholder such as `TODO`,
`TBD`, `FIXME` or `XXX` does not count, even after a list mark or wrapped in emphasis or code marks (such as
`**TODO**: ...` or `_TBD_`). A line that holds only `n/a`, an ellipsis, `<...>` or `[...]` does not count either. A heading in a code block or a quote is not a section. The guard always lets the session write the plan file
and the card's `.conveyor/decision.json`. It refuses a call that it cannot read, a plan that is a link, a plan with an
HTML comment, and a path that a link takes out of the briefs folder. The refusal names each section that is missing or
too short, with its line.

When the plan file holds a `## Reuse` section, Conveyor includes that excerpt in the review and judge prompt under
`# The reuse plan the build wrote`. If the plan has several `## Reuse` sections, Conveyor joins them in plan order.
Conveyor quotes each line as untrusted builder testimony, caps the combined excerpt at 1,500
characters, and omits the briefs folder path. The builder can edit the plan during the session, and a changed
`## Reuse` excerpt causes a fresh review instead of reusing an earlier review. When the plan or its `## Reuse` section
is absent, Conveyor omits the section. That covers `small docs` cards, kept-patch reviews, merge retries and fixes with
no plan. If the plan file or briefs folder is unsafe, Conveyor blocks the card before review with the plan error. This
covers a symlink, a FIFO or other special file, an oversized plan, a path escape, invalid UTF-8 or invalid Markdown.

When the same guard fails a second time in one session, the session stops at once and the card blocks. The reason
names the guard and the cause, for example `build: guard git-safety.sh is failing: it crashed with exit 1: <error>`. The card
shows on the Board's Needs you with that reason, so you see `guard <name> is failing`. Repair the guard, then retry the
card.

A build or fix session may not write a code file from the shell: a redirect, a heredoc, `sed -i`, `cp`, `mv`, or a
script such as `python3 - <<EOF` that opens the file for write. The guard refuses the call. Its message tells the
session to use the Edit tool, with `replace_all` for the same text many times in one file. Markdown files and files
under /tmp are allowed. The Edit tool writes text only, so a session writes an image file (.png, .jpg, .jpeg, .gif or
.webp) with a plain `cp <image>... <folder>/`. The `cp` must be the only command in the call, with no option but
`-t` or `--target-directory`. Each source is an image file name with no space or quote, or a glob with no quote such as
`out/*.png` or `out/page-*.png`. The target is a folder that exists, or one image file name. When the folder does not
exist yet, make it first with `mkdir -p` in a call of its own. The guard refuses a `mv` of images, a copy joined to
another command and a copy with another option, and its message names the form that passes. The copy replaces an
existing image or a link at the target and does not write through a link. In a Codex session, the guard makes the copy
itself inside the folders that the Codex sandbox may write, then refuses the `cp` and tells the session that the copy
is done. A Codex sandbox that may not write copies nothing.

A session can also copy vendored static assets into an existing `vendor/` folder with a plain
`cp <asset>... <vendor-folder>/`. The same single-command, option, symlink, and Codex sandbox rules apply. Each source
is an allowlisted asset (`.wasm`, `.js`, `.mjs`, `.cjs`, `.css`, `.map`, `.woff`, `.woff2`, `.ttf`, `.otf`, `.svg`,
`.ico`, `.txt`, or an image extension), a single-extension glob of one of those such as `pkg/*.wasm`, or an exact
`LICENSE`, `LICENCE`, `NOTICE`, or `COPYING` file (with or without a safe suffix). The target resolves physically to a
`vendor/` folder outside `.git` and `.codex`, or to one allowlisted file inside that folder. The guard refuses config
and code formats such as `.json`, `.sh`, `.bash`, `.py`, `.ts`, and `.tsx`, copies outside `vendor/`, and `..` or
symlink escapes out of `vendor/`.

A `node --test` call with no heap flag runs with
`--max-old-space-size=4096`
added, when it is the only `node` call in the command and its `node` is not in quotes. The guard refuses an uncapped
call in other cases: a second `node` call in the same command, or a quoted `"node"`. It also refuses a call with a heap larger than
4096, and a call that names no test file. The heap warning suggests npm scripts only if the project has
`.claude/rules/tests.md`.

No Claude session of a card uses Claude Code's auto memory. A card does not read notes that an earlier card kept, and
it keeps no notes for a later card.

When the Stop hook receives the final reply, it asks once for any missing lines in `## Done when`. It lists only
items that still need a reply. Both `met` and `not met` count for this check. The hook skips this check if the last
nonblank line before `## Done when` or the end of the reply gives an `ALREADY-DONE:` or `NEEDS-OWNER:` reason.

When the issue has a `## Done when` section, Conveyor checks the build or fix session's reply before the review. The
reply needs a `D<n> met:` or `D<n> not met:` line for each item. It must also name each TODO or [VERIFY] marker that
the change adds, on a line with its file. A `D<n> not met:` line fails the check. Conveyor resumes the session that
wrote the reply and asks it to fix only the failures. If it cannot resume that session, a new session gets the
brief, the failures and the first 4000 characters of the reply. The corrected reply must end with a line for every item. If the check fails
again, Conveyor blocks the card before review. An older issue may have no such section and a line `Done when: <text>`
instead, with its text up to the next empty line or heading. Conveyor then cuts that text at each `; ` and checks
each part as one item (a leading `and ` is dropped). An issue with neither form gets no check. On the Board, open a card's `Done when` line to see each item: its text,
the builder's line for it, and the reviewer's answer when the review gave one.

On both `GO` and `NO-GO`, the reviewer writes `DONE-WHEN: D<n> holds` for each active item they confirm.
They report any item they cannot confirm as a finding. Items keep their original numbers when Conveyor withdraws one
or owns it outside the sandbox.
A `GO` requires all confirmations, even if the judge declines every finding or Conveyor sets aside all P3 findings.
With a confirmation missing, accepted findings get a fix round even at P2 or P3. If a `GO` lacks a
confirmation, Conveyor tries once more without waiting. If the reviewer gave a `GO`, Conveyor keeps
the first answers and asks the reviewer to check only the missing items. If the reviewer left out
a required `USER-VISIBLE` line, Conveyor asks for that line too. When only that line is missing,
Conveyor keeps the verdict and any findings. Reviews of unchanged worktrees need no `USER-VISIBLE` answer.
If the review still gives a `GO` with a missing confirmation and an
`OUTSIDE` finding, Conveyor sends the finding and the missing item to the fix session, even with `p3fix` off.
The usual round limit applies. Without such a finding, the missing confirmation blocks the card.
The same confirmations must be present for a saved `GO` to stand.

Conveyor owns any Done-when item that asks only that a full-suite command passes, such as `test.full`, `test.main`,
a `test.wholeCommands` runner with no case named, `test.command` (when it is not `test.changed` or `test.checkCommand`),
or `local-checks.sh --full`. The build brief and review brief list those items under `Conveyor-owned`. The Done-when
check counts them as met and the reviewer needs no `DONE-WHEN: D<n> holds` line for them. Outside the sandbox,
Conveyor runs the card's Test step before landing unless the rule Skip the Test step or the Test step rule skips it.
It runs the push check after landing, before the push, unless `push.check` or `conveyor.sh control push-check off`
turns it off. Any item that adds another clause, names a specific test
or case, or asks for code behavior stays active and blocks if it is not met.

At landing, Conveyor counts an item as met if the build or a fix verified it, even if a later fix omitted it.
A later report of `not met` or a failed check of the item's evidence cancels that result.
When GitHub hosts the issue and the code in the same repository, the commit and the landing pull request both
say `Closes #N`. GitHub closes the issue when the push reaches the default branch or when you merge the pull request.
If the issue is elsewhere or Conveyor cannot identify the repository from the Git remote URL, the commit says
`Issue #N` for a GitHub issue. [Conveyor closes it through the tracker](configuration.md#land-as).
If any items still need a check after landing, Conveyor lists
them in a comment when it pushes the card. These items do not delay closure. If all items are met or the card has
no Done-when check, Conveyor sends no such comment.

A retry that lands a kept patch without a build uses the check from the card that supplied the patch.

With the rule Skip the Test step on, Conveyor counts an item as met if it asks only that a test command of
the pack passes. Such an item holds, after an optional label such as `Tests:`, one of the
pack's `test.changed`, `test.command` or `test.checkCommand` in code marks, then `passes`, `pass` or `passes cleanly`,
and nothing more. When the rule skips the card's Test step and no other item is unmet, a comment names the item
with `not run by the engine (the rule Skip the Test step is on)`. With the rule on, a card session judges
an item that adds one more clause to such a command on that clause alone, and its `D<n>` line decides the item. An
item that names a test file of its own is judged on that line too. With the rule off, every non-full-suite test-command
item needs that line to say it is met.

A card session cannot ask you a question. When the issue is unclear, or two of its lines conflict, the session builds
the reading that the issue's Done-when lines support and names it in its reply on one line `Assumed: <the reading>:
<why>`. The reviewer checks that line against the issue and looks for code or tests that contradict assumed facts. An
`Assumed:` line that the issue does not support is a finding. Each later session is shown the earlier `Assumed:` lines, and the `Assumed:` lines of its reply replace them,
so a fix can withdraw a reading that the reviewer rejected. The reply of a fix of review findings with no `Assumed:` line withdraws them all. Any other reply
with no `Assumed:` line keeps the earlier lines. When no reading is safe, the session
changes nothing and says what is unclear.

The release of an issue is your approval of all that it asks. The rules of a card tell each session this, so that it
does not ask you to approve the work of its own issue.

When a session needs your decision, it changes nothing and writes one line `NEEDS-OWNER: <the decision>` just before
the `## Done when` section of its reply. The first time a session changes nothing and gives that line or ends with
a question, Conveyor resumes it. It asks the session to choose a reading of the issue and record it on an
`Assumed:` line. A build can ask for a decision in `.conveyor/decision.json`. Conveyor tries this once per card.
After that, only a session that changes nothing and gives the `NEEDS-OWNER:` line stops the card for your
decision. Conveyor posts the reason on the issue and holds the issue,
as `conveyor.sh control hold` does, so no retry builds it again. Answer in the issue, then click **Retry** on the card
in **Needs you** on the Board: this gives the card back and releases the issue. When the card is no longer in Needs
you, release the issue in **Held**. If the issue was not held before the card blocked, a retry by the Foreman or by
auto after your answer also releases it. If you held the issue yourself, before or after the block, it stays held
until you release it. Only a hold made by an older version of Conveyor is different: it kept no separate record when
you added a hold on top of the question's hold, so the retry releases a hold recorded within 10 minutes of the block
(including one added on top of the question's hold). An independent hold added later, after releasing the question's
hold, stays held. A card with no GitHub issue is blocked in the same way and holds nothing, and Conveyor does not try it again until you
click **Retry**. Before you click it, keep your answer on the card with `conveyor.sh decide <card> <answer>`. Retry
refuses such a card until an answer comes after the card blocked: an edit of the issue's body or your comment on the
issue, or a `decide` of the card. The next card's brief shows that answer under `## Owner
decisions`, so the build does not ask again. `conveyor.sh retry <issue | card id> --no-decision` gives the card
back with no answer. A main-red fix card for failed test cases alone runs its cases again on main instead.
If the card also has a failed check after landing or a push block, it waits for your answer.

Conveyor checks unchanged pages for references to a function, command, pack setting or rule key that the card
removes or renames. It checks each `README.md` and the Markdown pages under `docs/`, except `docs/releases/`.
It skips test helpers and looks for function names in backticks or followed by `()`. It also lists each new
command or pack setting that no page names.

Precheck lists the matches. To keep a line, end the reply with `Docs kept: <page>:<line> <why>` or, for a name
that no page names, `Docs kept: <name> <why>`. Conveyor keeps these answers through later fixes in the worktree.
If a later fix removes another name on the same line, Conveyor lists that match too.
The reviewer sees the remaining matches as hints. A match alone never blocks the card. When the fix session for the
project's checks (`test.checkCommand`), changes a file, Conveyor checks the `D<n>` lines of the reply again against
the changed files. This is the reply that the last Done-when check read, not the fix session's reply. The review, the
card's `Done when` line on the Board and the issue's close then use that new result. When that check fails an item, for
example a marker that the fix session added and the reply does not name, the card is blocked with that item.
The same check runs after a fix session for lint findings, the persisted-contract check, a change with no linked test,
the commit trailers, a file that no longer parses, the project's checks at the Test step, or a
merge onto main that changes more than the conflicts. While the earlier saved reply still passes the Done-when check on
the files that the fix session left, with no missing cited file, no Done-when fix session runs. This holds even when
the fix session edited a file that a `D<n>` line names. When no earlier reply passed the check for the issue as it is
now, when that check cannot run, or when the earlier reply fails an item or names a file that is gone from the worktree, Conveyor checks the fix session's own reply instead. Because that reply does not
repeat the `D<n>` lines, a Done-when fix session runs to state the evidence for the current files.

A main-red fix card for failed test cases alone runs its cases on main once before its build session. A case that fails that run keeps the
card going. When every case passes that run and main did not move while they ran, the card ends as `closed` with no
session (if main moved meanwhile, the card does not close and blocks).
If a case then fails on the same commit, Conveyor opens a new fix card. Other cases that fail on that commit
join the open card.

The brief lists the cases that failed on main. The engine proves the fix by each case's name: keep the name of
each case as it is here, and do not remove a case or fold it into an other one. A case whose name is not in the
run with your change blocks this card.

Each session gets the latest list. Conveyor checks only the cases in that session’s brief. Cases that join after
the last brief stay on the list for a new fix card when this one lands.

If some cases already pass on main, the card proves the fix for the cases that still fail. Conveyor runs
each passing whole file and each known flaky case once more on main. A case that fails the second run
stays with the card. Every case must pass with the change, even one that passed on main. The review lists
the cases that passed without the change. When the change passes, the main-red record marks those cases
as repaired at the commit where they passed.

If a case still fails with the change, the card gets one fix session with the case names and the end of each
failed file’s output. Conveyor checks the cases again. If they pass, the card goes to review. If a case still fails,
the card blocks.

A case passes when the run prints a pass line for
it: `ok <case>`, or the `ok <n> - <case>` line of a TAP report, as a Node test file prints. A case that is a whole file
also passes when the file passes, and so does any case when the test runner keeps no log of its own. A case of an
engine case file also passes when its case record says so, with no pass line. A case fails when the run prints a fail
line for it: `FAIL [<case>]`, or `not ok <n> - <case>` of a TAP report. It also fails when its case record says so,
and when the run of its file goes past its time limit. A run that gives a named case none of these gives no result,
and the card is blocked. So a test file with named cases, other than an engine case file, must print a pass line
for each case that passes. If the file passes but the run gives no result for a red case, the block tells you to
put the case's original name back.

A fix card for test cases alone runs its cases again on main if the session changes no file. When they all pass, the card ends as
`closed` only if main did not move while they ran and no new case, failed check after landing or push block joined its entry in the main-red record
during the run. If main moved during the run, the card blocks and its reason says the cases passed on main before it
moved and did not run on main as it is now. If a new case or a push block joined the entry during the run, the card
also stays blocked: the reason names the joined case, or says a push block joined and the cases passing does not make
that check pass. When main moved and a case or push block joined as well, the reason states both. When the cases do not
all pass (a case fails, or a run gives no result) and newer main-red fix cards hold
each of its cases, the card ends as `closed`, and its `closed` line names those cards. A newer card on the belt counts
for each case it holds. A newer card that landed counts only for a case that passes its one run on main,
and only while main is still the commit of that run. A card that keeps a
reviewed change from a rebuild after a landing conflict does not close this way. Otherwise the card is blocked. A
blocked card of this kind closes at a later check when newer main-red fix cards on the belt hold each of
its cases. It then leaves Needs you, and you do nothing.

When a main-red fix card ends as `closed` because its cases pass on main, each of those cases gets one entry on the
flaky-test record, with the card as its source. Such a case failed on main and then passed when it ran alone. Each
card is a different source. So when such cards close often for one case, the rule of the flaky-test record (below)
files its issue, and card test steps keep the case off.

A "Main is red: checks after landing" card goes straight to its build session. If another open card already
covers a failed check, the new card's brief omits that check's output. Conveyor checks its change as
it checks a bug fix. If the session changes no file, Conveyor runs lint, the product checks and
`test.checkCommand` again on main. It also runs any push check and test cases on the card. The card closes
only if all pass, main stays on the same commit and no new case or check joins the entry. Otherwise it blocks.
Newer cards that cover its test cases alone cannot close it.

A "Push blocked" fix card (see Push, below) is not a main-red fix card here, also when main is red at its commit.
Its cases passing on main do not close it, as its push check can still fail. Before its build session it runs no
case. Its change gets the bug-card check. When its session changes no file, the push's check runs again
on main as it is now. Conveyor runs `git push --dry-run` of main from the card's worktree, so git runs main's
pre-push hook as it does for the push: one run for each push URL, with that URL's own copy of the branch. All
runs together get one `tunables.pushTimeout`. When the check passes, and any cases of the card also pass on main, the card ends as
`closed` if main did not move and no new case or push block joined the entry during the run. Its `closed` line names
the check and main's commit. Otherwise the card blocks and the reason says why. When the check fails, the card is blocked. Its
reason names each failing test that the run names, whatever the session's reply says, and the push block stays.
When main has no pre-push hook that can run, the card is blocked and its reason says so. The card is also blocked
when the dry run fails but no hook run fails, for example when a push URL refuses the push or cannot be reached.

Any other build session that changes no file blocks the card with "the session made no change", unless
its reply ends with one of two lines (or puts the line just before a trailing `## Done when` section):

- `ALREADY-DONE: <where it is fixed>`: main already does what the issue asks. A reviewer checks this against main.
  A summary alone does not change a `GO` or add to the finding counts. An open finding marked `[P0]` to `[P3]`
  or a line that starts with `LIMIT CONFLICT:` changes the verdict to `NO-GO`.
- `DONE-OUTSIDE: <what it did and where the evidence is>`: the issue asks for no change to a tracked file, and the
  session did the work outside the repository, for example records in the state folder or issues it filed.
  For an issue, use `DONE-OUTSIDE: <what>; evidence: #<issue>`. The
  session's precheck refuses a line that names a path outside `conveyor/state/` (a file name with no folder, such as
  `c1.trailers`, too) that is not an issue comment's link, or no path in `conveyor/state/` (a state file, or the state folder itself), no issue and no comment. When the
  line has an evidence part (`; evidence:`), the precheck and the review read only the paths, issues and comments after it. When the
  session ends with such a line anyway, the card is blocked with no review, and the reason names each path. Else a
  reviewer gets the full report, including any measurements in the `Done when` section. The reviewer checks
  each item against the evidence that the line names. For each issue comment that the
  line names, as `#<n> comment <id>` or by its link (`.../issues/<n>#issuecomment-<id>`), Conveyor reads the comment
  from GitHub at the review, and the reviewer sees its author, its time and its text cut at 4000 characters. A comment
  that GitHub does not give shows as "GitHub did not give this comment.", and the review goes on. A comment that is
  on a different issue than the line names shows the issue it is on, and not its text. So does a comment whose link
  names a different repository than the one GitHub gives the comment in. The reviewer sees
  at most 10 comments, and the evidence says how many more the line named. The reviewer sees each state file that
  the line names cut at 4000 bytes, and at most 40000 characters in all. The files that the line names come first,
  then its folders; in a folder, the files that the session changed come first, the smallest first. A file that the
  limit leaves out is counted in the evidence, not shown. For each issue that the line names, the reviewer also sees
  whether Conveyor holds it at the time of the review, read from the snapshot's held list, the one that the Board's
  **Held Back** section shows, with its reasons worded as `foreman status` words them: for example
  `Conveyor: held (your hold: control release)`, `Conveyor: held (label <built label>: remove the label)` or
  `Conveyor: held (waits for #14)`. An issue that is not in the held list (queued, on the belt, or closed) shows
  `Conveyor: not held`. The snapshot is at most 60 seconds old: an older one is built again first. When no snapshot
  can be read or built in 90 seconds, the line is `Conveyor: hold not read`, and the review goes on. The
  session does not have to run `control hold` to prove that an issue it filed is held. Each line of an issue's text,
  of a comment and of a file starts with `> `, so a line in them cannot pass for the hold line.

When the reviewer answers GO, Conveyor closes the issue and the card ends as `closed`, not landed. For
`DONE-OUTSIDE`, the issue's closing comment is the session's report, and the card's reason starts "Done outside
the repository". When the reviewer answers NO-GO to an `ALREADY-DONE` line for the first time and lists findings, the
card is built again, and the build session gets the reviewer's findings. A NO-GO with no findings blocks the card. Its change is checked and reviewed like any build's change. If it
changes nothing again and says `ALREADY-DONE`, the reviewer checks the first findings against main and the full
reply from the second build. A second NO-GO blocks the card. The reason of that
block starts "the second session, told the reviewer's findings, made no change". When the reviewer answers NO-GO to a `DONE-OUTSIDE` line, or gives no clear verdict,
the card is blocked, and the reason gives what the reviewer found.

Before checking the reviewer's CLI, Conveyor looks up the reviewer's seat. If no reviewer model can be resolved, the
review stops and the card blocks with `no reviewer model could be resolved`. If the
seat lookup fails with an error instead, or returns a seat that the engine cannot read, the review stops before the CLI
check with a different reason that names the error: `the reviewer's seat could not be worked out: <error>` (or
`the reviewer's seat could not be looked up: no temporary file for its errors`, or `the reviewer's seat is not one this
engine reads: <seat>`).

Before a build, fix or review session starts, Conveyor checks that the CLI of its seat is on PATH. An update or a
reinstall can remove a CLI for a short time. So when the CLI is missing, Conveyor reads the host's CLIs again for
about two minutes. When the CLI is still missing, the card waits in its step and still counts against the card cap. The Board and
`/pulse` show the wait as `waiting for <cli>`. When the host's CLIs list that CLI again, the loop starts the step on
the card's kept work in its next check. You do not retry the card. A seat set to a CLI that this
host never had blocks the card at once, and the reason names the seat and the CLI. When the only record of Claude
Code is an empty `claude` entry that an engine up to v1.9 wrote in the host's CLI report, Conveyor reads the host's
CLIs again for the two minutes, and then blocks the card with that reason. The card does not wait. A review that
`conveyor.sh lane` starts does not wait: after the two minutes, it fails with that reason.

A build, fix or review session can end with no turn and no token. Its CLI then stopped before any work. The card's
reason names the cause from the CLI's own error output: not logged in, a model the account does not have, a settings
error, or a CLI that is not installed. The reason also says what to do. When the last result of a Claude build or fix
session that ends with an error exit has a subtype other than `success` (such as `error_during_execution`), the
reason names that subtype after `session did not end clean:`. Under it are the last lines of that output,
each cut short. Conveyor writes your home folder as `~`. It leaves out text that looks like a credential. When the
repository is public on GitHub, it also leaves out each line that the privacy check's patterns find.

When Conveyor has no other cause to name, it shows the CLI's last error after `session failed (exit <n>):`.
The error fits on one line of up to 300 characters. Conveyor reads it from an error event. It ignores the
session's own answer. If Codex asks for a hardware key, the card stays blocked. Retry it after you sign in.

Sometimes the shell loses the exit status of a build or fix session that ended. If the session's result says that it
finished, the card goes on to review. If the session failed, the reason `session failed (exit <n>)` (on Antigravity,
`agy session failed (exit <n>)`) shows the shell's message on the line `the shell said: <message>`, above the last
lines of the CLI's error output. For each step, a build, a review or a test run, the card log also shows the shell's
message.

A failed session, and a failed Claude or Antigravity review, shows at most the last 12 lines of the CLI's error output
that are not blank. Conveyor cuts each line at 300 characters. It changes that output as it does for a session that
did not start: your home folder shows as `~`, and text that looks like a credential is not shown.

A failed Codex review has no line of the CLI's output under its reason. The reason names the file that keeps that
output, such as `<card>.review.events`, in the card's kept folder: `kept/<card>` in the state folder (`conveyor.sh
state-dir` prints it). The CLI's error output is beside it, as `<card>.review.err`. A later review of the same card
adds a number, as `<card>.review-2.events`. When Conveyor could not keep the files, the reason names a folder to make
writable. Other review reasons can name a kept events file in the same way, for example a review that **Stop** stopped
before its cost could be read: look for it in the same folder.

When the engine cannot run the Done-when check, the reason names the step that failed and its exit code, then the end
of what that step printed, for example `the engine could not run the Done-when check: names: exit 4: <its output>`.
All of that output is in the same kept folder, as `<card>.dwerr`.

If Codex says it could not refresh the access token or asks you to sign in again, Conveyor treats that error as
a refused sign-in. When the sign-in expired, is missing or was refused, the reason says so and what to run, for
example `build: Claude Code's own sign-in expired`, then `run claude /login (or set up the proxy route), then conveyor.sh
control resume`. A session through a proxy or the API names that route and its base URL instead, for example
`build: the proxy at http://localhost:4141 refused the call`, with the proxy's answer below. The loop pauses at that first card, so the next cards do not fail in the same way. Cards that already
started go on. The Board, `/pulse` and `conveyor.sh foreman status` show the pause with that reason. When you resume
(`conveyor.sh control resume`, or Resume on the Board), each card that the sign-in stopped goes back to the queue,
once for each issue, once for each red main commit for the main-red fix cards of that commit, and once for the entry
of a card with no GitHub issue, such as a Self-heals batch or a review follow-up: the next card of that entry does
not go back again. A Tests page card stays blocked: retry it yourself. When the role has a working fallback route through a proxy (`claudeProxy` or `codexProxy`), the
step runs again on that route and the loop does not pause.

For any other cause, the loop runs a short check session on the same account, with the
CLI and model the builder or reviewer is set to at that time, at most once every `tunables.apiPause` seconds (the
pack, `.conveyor/project.json`). When the check session starts, for example after you set another model,
the card goes back to the queue. This happens once for each issue, once for each red main commit for the main-red
fix cards of that commit, and once for the entry of a card with no GitHub issue, such as a Self-heals batch or a
review follow-up. The loop's own first retry of such a card, which comes at once, does not count. A Tests page card stays
blocked: retry it yourself. A card that stops again in the same way stays on Needs you until you retry it.

A build or fix session that the model API refused at each of its tries, for example `fix: the model API refused (429)
at each of 5 tries`, goes back to the queue in the same way when a check session on its seat starts, as the API then
answers again. The same limits apply: once for each issue, red main commit or entry of a card with no GitHub issue.

### A decision the build asks you

With either build prompt, a Claude Code, Codex, OpenCode or Antigravity build can ask you a question when the issue and the rules
do not settle a product or design choice. It writes `.conveyor/decision.json` in its worktree with the question and
2 to 4 options, then ends its turn.
The card then gets a `decision` line in the card records, with the question and the options. It waits for your answer with no time limit.
While it waits, the card keeps its worktree and frees its builder slot, so another ready card can start. At most
`max(4, cap * 2)` such cards are left out of the card cap: 4 when the cap is 1 or 2, and 8 when the cap is 4. Each card
above that limit keeps its slot until you answer or shut a card that waits. With [Lanes](configuration.md#lanes) set, the
card also keeps its lane. `conveyor.sh foreman status` shows it as
"waits for your decision". On the Board, Needs you shows the card's question with one button for each option
([Needs you](board.md#needs-you)). The **Needs you** tile and the count on the Overview tab include the card, and the
Foreman is told the card's question. Answer with a button, or with `conveyor.sh decide <card id> <option number>`: the
same session goes on, on the model it asked from, with the option you chose as its next message. Before the session goes on, the card waits for room
under the card cap when other cards have filled it. It also waits while the cards of all projects fill the machine's cap
(`cap` in the host file). The fix card of a red main does not wait. The card leaves
Needs you as soon as `decide` takes the answer. `conveyor.sh foreman status` then shows it as "answered 2m ago,
resumes", with the time since `decide` took the answer, until the card starts to wait for room or its session goes on.
From then it shows the build step, also while the card waits for room. The start line of that build in the card records has `answerAt`, with three times:
`decided`, when `decide` took the answer; `read`, when the card's process read it; and `kept`, when the answer was
kept for the card's later sessions. A time that is not known is null. Use these times to find the step that delayed
the build.
The card's later review and fix sessions also get the answer, with the question and who chose it, under
`## Owner decisions` after the issue's text. For a
card of a GitHub issue, the answer is kept in `decided/<issue>.md` in the state folder, so each next card of the issue
gets it too. For a main-red fix card, it is kept on the card's entry in the main-red record. For any other card with
no GitHub issue, such as a review follow-up, it is kept on the card's entry, as `decide` keeps one. The next card of
that entry gets it and does not ask the same question again. When the answer cannot be
kept, the card is blocked, and the reason says so.
A question that starts with `ONE-WAY: ` (in capitals) asks about a choice that is hard to undo: a wrong answer cannot
be put right by a later change, for example a saved file format, a public name, data that is removed or a message that
is sent. `auto decide` always leaves a marked question open for you, under "Waiting for the owner" with the reason
"hard to undo", even when it has a recommended option or your ruling log holds the same answer to the same question.
The mark stays at the start of the question everywhere it shows. A question that only has the words "one-way" in its
text is not marked.
An option that starts with `WONT-FIX: ` ends the card with no change. The card's next `build` line keeps your answer
as `wontfix`. When you choose it and the session changes nothing, the card closes, and Conveyor closes its issue as not planned, with your answer as the comment. The card is
not blocked, and the belt does not pick the issue again. When the answer is not yours (`auto decide` or the Foreman
gave it in the ledger), the `wontfix` value, the closed line and the comment say so and do not name you.
The session marks an option that asks for an issue or a card to be filed: the option starts with `FILE: `, or with
`WONT-FIX: FILE: `. Conveyor reads only this mark, not the other words of the option. In `.conveyor/decision.json`,
`filings` holds the follow-ups of each marked option, by option number: 1 to 5 for each, each with a `title` of up
to 120 characters and a `body` of up to 6,000. Conveyor refuses a question with a marked option that has no follow-ups,
and the card is blocked with a reason that names `filings`. When you choose a marked option by its number, Conveyor
files its follow-ups, in their order, as GitHub issues in the project's repository. It does this for every kind of
card (a card of an issue, a split part, a review follow-up) and whatever the rule `followupissues` is. Each issue gets
the follow-up label and the labels of the card's issue. For a card with no GitHub issue, it gets the labels of the
issue that the card follows up. Your choice is the yes, so you do not file them and Needs you does not ask you to.
Each one starts held (below). The body of each one has the line "Follow-up of card <card id>: the owner chose
`<option>`", and the log has a line for each one. When the card lands, its `filed` line has `asked`: the numbers of
the issues that your answers filed. A card that an older Conveyor filed for such an answer is named there by its card
ID. This includes the issues filed for an earlier card of the same issue or part that
did not land. When a `WONT-FIX: FILE: ` answer closes the card with no change, a `filed` line with `asked` comes
just before its `closed` line. The same option chosen again files no follow-up a second time, also when a later card
of the same issue or part chooses it.
When a follow-up cannot be filed or held, or the labels cannot be read, the card is blocked: the reason gives the
cause first, then the title. The follow-ups filed before it stay. Your answer is not kept, so the card's next build
can ask again. For a card that was blocked already, `decide <card id> <option number>` files them in the same way,
prints their numbers, and keeps your decision only when all of them are filed. When one cannot be filed, it keeps no
decision and exits with status 1. When `decide` refuses the card (a later card of its part took its place, a later card
of its issue or part is in flight, landed or closed, or the card landed or closed), it files nothing and exits with
status 2. For a GitHub issue card that was retried, its lines left the card records, so `decide` cannot read its issue,
files nothing and exits with status 1.

Each follow-up starts held. Conveyor files it and holds it, as `control hold <id>` does, and the belt does not pick it
until you or the Foreman release it. The body of each issue ends with the line "Filed held: it names <what>. It
starts once the owner releases it." Here <what> is a path of the pack's `pipelineFiles` or a word that
`conveyor.sh auto reserved` prints, when the question or the chosen option names one (a whole word, in any case).
Else it is "work the owner has not released yet". Its log line and an open decision
`filedheld-<card id>-<key>` in Needs you say "filed held: it names <what>; release it with control release
<id>". Run that command to start it, or answer the decision "Release it" yourself, on the Board or with `--by owner`:
the loop then releases the follow-up. "Leave it held" keeps it held. Any other answer, or a "Release it" that auto or
the Foreman gives, releases nothing, so Needs you asks again. Needs you closes the decision once the follow-up is no
longer held. It closes it too when you release the follow-up issue or card yourself, even if you hold it again before
the loop looks: that new hold is yours, and an older "Release it" does not release it. A follow-up card that an older
version
of the belt held does not get released by your "Release it". Needs you asks again, and your next "Release it" releases
it. A follow-up with a `Release fix:` line is held too.

Two answers get no follow-ups: a decision in your own words that starts with `FILE: `, and an option of a question
that an older Conveyor kept with no `filings`. For these, Needs you shows an open decision `file-<card id>-<sha256>`,
one for each marked option you choose. It names the card, the question and the option, so that you can file the issue
yourself. `auto decide` leaves it to you. When Conveyor cannot add that decision, the answer blocks the card, and the
reason gives the cause first, then the option. For a card that was blocked already, `decide` keeps no decision, gives
the cause and the option, and exits with status 1.
`conveyor.sh decide` refuses to run inside a card's own process, and the `decided-write-guard.sh` hook refuses a card
session's Edit, Write or MultiEdit of a `<card id>.decided` file. The build and fix sessions run in a sandbox.
In the cards folder, a session can write only to its worktree, its temporary folder, its briefs folder, its screenshots folder, its screenshot run count, its guard logs and its commit trailer file.
The session can write Git objects and update its own worktree index. The rest of the main checkout and the decision
ledger are read-only.
The session needs Bubblewrap (`bwrap`) on Linux or `sandbox-exec` on macOS.
If the sandbox cannot start, the session cannot start.

For a build, fix or review, Conveyor sets `TMPDIR` to `<worktree>.tmp`. On Linux, the session also sees this
folder at `/tmp`. It can still use the shared test slots, budget, shares and sockets for SSH and Conveyor.
On macOS, `/tmp` stays as it is. A session that resumes during the step keeps its files. Conveyor removes the
folder when the step ends. If the process dies, the next loop start removes the folder.

The question is also an open decision `ask-<card id>` in the decision ledger, so the Foreman and `auto decide` see
it. This is also true for a card that `conveyor.sh run` started. In the ledger, each option up to 497 characters
starts with its number, for example `2. keep`. On an adopted card from an older Conveyor whose options exceed 497
characters, the card's own buttons keep the full text, while the ledger puts each option over 497 characters in whole
with no number so it fits its 500-character limit. If that makes two ledger options match, the ledger drops numbers
from every option. If two options still match, it numbers only the matching options (unless a numbered form matches
another option's text), or numbers every option when duplicates remain, and cuts any numbered option over 497
characters to 500 characters ending in `…`. An option that ends with "(Recommended)" is its recommended option. A build ends the option it would pick with
` (Recommended)` (after any starting `WONT-FIX: ` or `FILE: `) and ends the question with one `Why:` line:

```json
{
  "question": "Keep the old config key as an alias?\nWhy: avoids breaking existing projects until the next major release.",
  "options": ["Keep the alias (Recommended)", "Remove it now"]
}
```

When two options are equally good, the build marks none and says so in the `Why:` line. With no marked option, the
question has none, and `auto decide` leaves it to you. While auto is on ([Away and auto](foreman.md#away-and-auto)),
it answers a question with a recommended option when it is not marked `ONE-WAY: `, nothing reserves it (no reserved
word or profile item), and it does not go against your latest ruling on the same question. In `narrow` mode, it decides
only when you gave that answer to the same question before. It logs the pick and sends that option to the card. It
lists every other question once under "Waiting for the owner" in its log. An answer in the ledger goes to the card in the same way as a button. When the card
no longer waits on the question, the decision closes.
`conveyor.sh shut <card id>` stops a card that waits. The session that asked counts against the dollar limits of the
card and its issue: when they are spent, the answer blocks the card.

A card can ask 2 decisions. A third request blocks the card with the reason "asked more than 2 decisions". A
decision file that is not in this form also blocks the card, and the reason says why. If the saved build record
is missing or has an invalid CLI, model or session ID, Conveyor blocks the card and keeps the question in
`kept/<card id>/decision.json` in the state folder. `conveyor.sh decide <card id> <option number>` then keeps that
option as your decision, and `decide <card id> <decision>` keeps your words. `retry` starts a new build with it. For a
card of a GitHub issue, the decision is kept in `decided/<issue>.md` in the state folder, and the brief of each next
card of the issue has it after the issue's text. Only the build session can ask:
the file that a fix or rebase session writes is removed, and the card does not wait. The decision file is never part
of the card's change: the work that a blocked or shut card keeps does not have it.

## Lint

When the pack has a `lint` field ([Lint](configuration.md#lint)) and the rule Lint check is on, the card's change goes
through a lint gate before each review, and through the landing gate (below) before it lands. There is one exception:
after a fix of lint findings at the landing gate, the review of the change that fix left has no lint gate before it,
because the landing gate checks that change. When another session changes it again, the next review has its lint gate.
The gate runs the pack's lint commands on the staged change. The brief of the build and fix sessions has a
`# Lint` section. It lists any file size limits and tells the session to run `conveyor.sh lint` before it finishes.
When a Claude or Codex card session or an `agy` build, fix or rebase session tries to end, a `Stop` hook runs
that same lint command. If the check fails, the session gets the findings and can fix them once. The hook runs
only the engine's own `conveyor.sh lint`. The hook can ask for missing Done-when lines in the same turn, even
when the brief has no `# Lint` section. The gate then runs as usual.

- A pass lets the card go on. So does a command whose tool is missing: the card's lint line says
  `skipped: missing <tool>` for it.
- A command that main added with its script after the card's worktree was made, and that has files to check, is
  skipped while the card's tree does not have the script. It runs at the landing gate, on the card's change on main as it is now
  ([Lint](configuration.md#lint)).
- If the command has a [`fix`](configuration.md#lint), the gate runs it once on the files with findings
  from the change. The tool can insert lines anywhere. If it changes or removes a line the card did
  not add or change, Conveyor discards all the tool's edits to that file.
  The gate checks the files again. The lint line names the command and shows how many findings it corrected.
  On the Board, open a failed command to see its findings and why the tool could not fix them.
  If none remain, the card needs no fix session. At landing, a tool correction goes back to review like a
  session fix. Conveyor discards the edits if the tool fails,
  runs out of time or leaves a file the check cannot read. The session gets the original findings.
- A fix session gets the first 50 remaining findings on the change and the total count. Then the gate runs again.
  If any finding remains from the first check, Conveyor blocks the card, even if new findings appear too.
  A finding is the same if the lint command, file and message match. The line number can change.
  If all findings are new, a second session fixes them. Any finding after that blocks the card.
  The block reason gives the number of fix sessions. The review of the same pass reads the fixed change.
  A review that stood for the change, and a kept patch that you approved, do not stand after
  the fix: a new review session reads the change.
- Any other end of a command is an execution error. The card blocks with `lint: an execution error, so nothing
  landed:`, the command and the first line of its output. There is no fix session.

The landing gate checks the card each time it is about to land: after the check that the files of a merge onto main
still parse, and before the product checks and tests. A merge onto main can bring a finding that the gate before the
review did not see. A pass, a missing tool and an execution error act as above.
After either gate passes, both gates reuse that pass
if all of these are true:

- The card's change is the same change that passed.
- Main changed none of the card's files that a lint command's `files` match. Main can change a card's file that no
  lint command reads, such as a page under `docs/` when no command lints `*.md` files.
- Main changed no trigger of a lint command.
- For a command that runs on the whole project, main changed none of its files if the card changed one of them
  or the command sets `ratchet: false`. If the card changes only shell files, for example, a Python change on main
  can keep the pass for a Python command with the ratchet on.
- Main did not change the pack's `lint` field.
- When the card changes a command's triggers or the pack's `lint` field, main changed none of the files that the
  command reads.

The pass stays the card's lint result, and the card gets no new `lint` line.

When a fix changes one file, a command with `{files}` checks only the new or changed files since it last passed
on this card. It checks its full list again if a trigger changes, the pack's `lint` field changes or main
changes a file it checked. Commands that check the whole project still run when their files or triggers call for it.

- Each lint fix runs before the tests. A fix session has the step `Fix <n>: lint findings`. Conveyor reviews the fix
  even at `reviewsmax` ([When the fix loop ends](#when-the-fix-loop-ends)). The gate before that review does not
  run again on the fixed change.
- The next landing check uses the same rule as the check before review. Only new findings can get a second
  fix session. Any finding after the second fix blocks the card. If another session changes the code,
  for example to fix a test, the landing check starts again on that change.

To require a review before a local deploy, set `guards.contract` in `.conveyor/project.json`.
Set `deployScript` to the script name. Set `paths` to a list of up to 50 Git pathspecs.
Set `contentPattern` to an extended regular expression. A path match or a match in either version
of a runtime file marks the change as risky. For each matching source file that remains, change a
test that names the writer and a changed reader. Without `guards.contract`, Conveyor skips the local
deploy gate and reports no configured paths for the contract check.

If `guards.contract.paths` lists any paths and the project's pre-push hook names `--contract-range`, Conveyor
runs the persisted-contract check before review. The Test step reuses a pass while the change, the checker and
the push bases stay the same. Conveyor checks the commit again when it lands.
The check is the copy in the Conveyor install that the project uses: the
commit the pack pins, or the newest commit taken on this machine. So a change that the pre-push hook would refuse does
not land. A refusal goes to a fix session with the check's message. The card's fix line keeps the reason `contract:
<the check's BLOCKED line>`, which names the writer and the test the check wants for it. Then the card goes to a review again. The check
also runs before each review session, so the fix of a refusal comes before a review reads the change. The
check names one writer at a time, so a refusal that names a different writer gets its own fix session. A refusal that a fix
session already had blocks the card with the reason `contract: the persisted-contract check still refuses the change
after its fix session; nothing landed: <the check's BLOCKED line>`.
The check also runs on the commit just before it lands, on top of main as it is then. A refusal there lands nothing, and the card goes back to its own landing gate. If the landing gate then
passes the change and the same refusal comes again when the card lands, the card is blocked.
The check reads file and export names, not stored shapes, so it can refuse a change that stores nothing new. To let
one such change through, run `conveyor.sh decide <card> "WAIVE-CONTRACT: <why>"` and then retry the card. The issue's
next card lands past the check with no fix session, and the reason of its `landed` line keeps your reason. A push of
that commit does not refuse it either. The waiver covers only the card's own change. If the change gives a reader to a
writer that another card changed and main has not pushed yet, the card still does not land. The waiver is for that one card only: if the card is blocked again, or you
retry the issue or a card with no GitHub issue with `--fresh`, record a new waiver for the next card. The waiver must be the first line of the
decision and give a reason. Only your newest decision that names `WAIVE-CONTRACT:` counts. If it has another form,
the card is blocked, and the reason names that line. Record a correct waiver to replace it. Other words in a
decision, or in the issue, do not waive the check.
Each check reads all the commits that a push can check. With **Push on landing** off, a landed card that is not pushed and
has a finding that got no follow-up issue is checked again with the cards after it. Each card after it must also pass
without it, because a push can start after it. A landed card that has no leftover finding, or a follow-up issue for
each one, is not checked again with the cards after it, because a push does not check that card.

The landing gate runs the push checks on the card's change when `test.command` is set to a nonempty string
and the project's pre-push hook names the push-gate variable. With an empty `test.command`, the hook runs
only at the push. For the push checks to run before a card lands, add that variable to the project's pre-push hook: its name is
in the engine reference ([Lint](../conveyor/README.md#lint)). The hook runs in the card's worktree, as for a
push of the card's change alone: its input line gives the card's change as the local commit and the commit before it as
the remote's. So the checks that the hook selects by changed files are those of the card. The hook gets the push-gate
variable set to the card's name, and it has the time limit of a push (`pushTimeout`, in the `tunables` of `.conveyor/project.json`). It runs on a test slot, and
waits for one while all are in use. The Test step shows the card as waiting for a slot, then as running the hook. If a
check fails, the card blocks with the reason `push check: <check> failed on the card's change (exit <n>); nothing landed.` and the hook's
output. The check is the word after the last `FAILED` that the hook prints. If the hook runs past its time limit, the
card blocks with the reason `push check: its checks not finished: ...`. A hook that does not name
the push-gate variable runs only at the push.
When a session brought a card onto main by a change to documentation files alone, and its change outside them is the
one that passed its tests, the push checks also run on its new change before the landing gate. When they fail, the
card is not ready, and at its turn the landing gate runs them again and blocks it if they fail again.

A card that waits for another card's files runs no lint, checks or tests while it waits. When its turn comes, it
runs its Test step once if it still needs a pass. A card with a GO on its current change can go past a card that
gave up its turn and has no GO on its current change. If both issues are in the `order` list, the earlier one
goes first. A card that gave up its turn to wait for a red main keeps its place.

When a card starts its Test step, the order of the cards that wait on its files is
fixed. The claim of each of those cards names the card that it lands after. A ready card is the exception: a waiting
card whose tests passed before the tests of that card gets no place in the order. It lands first, as the ready rule
says. A card whose tests pass after it got its place lands first too.

The `run` commands must not change the card's work. Before they run, the worktree must have no change that is not
staged, and no file that git does not track or ignore. If it has one, that is an execution error, and Conveyor changes
nothing. After they run, the staged change, the worktree and the untracked files must be as before. This is also true
after a command that ran past its time limit. If they are not as before, that is an execution error. Conveyor then puts
back the staged change and the tracked files, and deletes each new file that git does not ignore. Conveyor does not
check the files that git ignores.

Each gate run writes a `lint` line to the card's records, with each command's result and seconds. When the change
changed a trigger of a command that ran, the line says `tools ran as installed`: the tools ran as installed on this
host, not as the change would install them.

A change of lint policy needs your yes. Lint policy is each file that the pack's `lint.policy` matches, and the pack's
`lint` field ([Lint](configuration.md#lint)). Before review, the builder gets one session to undo an edit that
needs your yes or explain why the issue needs it. If the edit stays and a review lets the card land, the card stops with the reason
`lint policy: needs <owner>'s yes: it changes lint policy: <files>`, and the reason goes on the issue. If the card
also stops for a visible change, it stops only once. That reason then names the policy files too, and one yes
covers both. A change that only removes lines from a policy file that the `files` of a `ratchet: false` command
match makes a rule stricter, so it does not stop.

A policy file that the card's issue names needs no yes. The issue names it when its body gives the file's path from
the repository root as a whole word, outside a fenced code block. For a split part or a review follow-up, the body of
the issue it comes from counts too, even after that issue closes. Conveyor uses the text you released. If you
never released the issue, its text counts only if you opened it. The pack's `lint` field counts as named when one body
names both `.conveyor/project.json` and the word `lint`. The card then goes on in each round, also when a fix round changes the
file again, and its log gets the line `lint policy: called for by the issue: <files>`. If the change also holds a
policy file that the issue does not name, the card stops, and the reason names only that file. A card with no issue,
such as a main-red fix card, stops as before.

A branch that you land by hand has no issue to name the file. Give your yes when you land it:
`conveyor.sh land-branch <branch> --lint-policy yes` approves the policy files that the branch changes at that call
([Commands](commands.md)). The card then does not stop for those files, also when a fix round changes them again, and
its log gets the line `lint policy: approved at land-branch: <files>`. A policy file that a fix round adds stops the
card. Without the flag, the card stops as before.

So a change of lint policy needs no yes when the card's issue names the file, or when you approved it at
`land-branch`. Any other change of lint policy stops the card for your yes.

To approve, add a `Visible change approved:` line to the issue, as for a visible change. The next check of the loop
then gives the card back if it still waits for your yes. Its next card lands the kept patch with no build and no review, unless your yes gives a
condition (below). Lint does not run again for that card when main has changed no file that lint reads and no lint
setting since the lint pass before the stop. A retry with no new
approval line stops again, with no build. Your yes covers that one policy change. If a later session of the card
changes a policy file, the card stops again for a new yes. It also stops again when the fast resolver merges the
card with main and the merge changes the policy change that you approved. Your yes stays when a later card of the issue blocks in its
Test step or on a landing conflict. A yes to a stop for lint policy alone is no yes to a visible change: if a later
card of the issue adds a visible change, it stops for your yes to that change. This stop is not controlled by the rule "visible changes
need the owner's yes". It waits for your yes when that rule is off too. To say no, hold the issue.

A card with no GitHub issue, such as a Tests page card or a main-red fix card, has no issue to edit or hold. To
approve it, use Approve on the Board: it adds the approval line to the card and gives the card back if it still waits
for your yes. If you shut the card while the approval line is written, the approval line stays saved and the card is
not given back. To say no, use Decline on the Board: the card shuts, and nothing of it lands.
A reason that you give goes on the card. After Approve, Conveyor builds a main-red fix again unless you used
`land-branch` to take over the repair. In that case the next card starts from the kept patch.
The same policy change keeps your approval.
A different policy change stops for a new yes.

A yes gives a condition in one form only: `condition:`, in any case, with the condition after it, as in
`Visible change approved: <owner>, <date>; condition: <text>`. **Approve with this condition** on the Board writes
this form. All other words in the line are notes, and they change nothing. Even with **Approve visible changes**
off, the reviewer checks the kept patch against any approval conditions before it lands, with no build.
With no conditions, your yes lets the kept patch land with no build and no review.

When a kept patch that you approved no longer applies to main, one session brings it onto main. One review reads
that port alone, the tests run, and the card lands. The card goes through the full review loop instead when the issue
text outside its section of what customers or staff will see has changed since the review of the kept patch, or when
your yes gives a condition. When that section has changed, the kept patch goes, and the card builds from nothing. The
card also goes through the full review loop when it
is held to the change you approved before the build and that review did not say the change matches it. The same is
true when a follow-up's review did not say `INHERITED: part` for the yes it inherits.

The rule Lint check is on by default. `conveyor.sh control rules lint=off` turns it off. Then no lint command runs in a
card, the brief has no `# Lint` section, and a change of lint policy does not stop for your yes.

## Review and the judge

A draft plan opens with 3 to 5 sentences in plain English about the problem, who it affects and what changes.
Each open guess appears on a separate `Assumed: <reading>: <why>` line.

To rule out a change, list it as a bullet under `## Out of scope` in the issue. Omit the section if none apply.
If the card makes that change, the reviewer reports a P1 and quotes the bullet and the line that made the change.
The reviewer also flags unrequested behavior and changes to an external contract when the diff contradicts the issue.
The judge treats an accepted exclusion violation or change to a promised contract as harm.

A second model reviews each card. The rule `reviewsmax` sets when Conveyor stops fixing minor findings.
The rules `reviewsmin` and `minorstop` set when those findings can end the reviews sooner.
`conveyor.sh control rules` sets them. Where a rule is not set, the pack's `review.maxReviews`, `review.minReviews` or
`review.minorStop` holds ([Commands](commands.md#issues)). Each finding has a level:

- P0: it breaks main, loses data or opens a security hole.
- P1: the change does not do what the issue asks, breaks behavior the project uses today, or copies an existing helper,
  parser, formatter or fact in place of using it.
- P2: a real defect with a limited effect.
- P3: a real but minor defect with no wrong result that users or the next card meet. By default the card lists
  an accepted P3 as `MINOR:`. With `p3fix` on or when the review skips the judge for P0 or P1, Conveyor
  handles it as a P2. If a Done-when confirmation is missing, an accepted P3 gets a fix round even with
  `p3fix` off.

The `review.proof` of the pack (the project's settings, `.conveyor/project.json`) sets the proof that a finding
needs. `any`, the default, takes any proof that can be reproduced. `real` asks for a proof with what the project really
runs: its real config, commands and inputs. A finding with no such proof becomes an `UNPROVEN:` line, which never
holds the verdict. A security finding needs only a proof that can be reproduced.

The reviewer is told to write in plain English: short sentences with one idea in each, active voice, the same word
for the same thing, no filler and no hedging. It keeps the form of each line, such as
`[P1] file:line what. Proof: ...` for a finding, and the names of files, commands, settings and functions.

The proof of a finding ends with `At <file:line>: ` and the text of that line in backticks: the one line of the code that
makes the proof true. The engine reads that line in the staged change, with each run of spaces taken as one space, and
marks the finding `proof line: match` when the text is the same. It marks it `differs` when the text is other or the line
does not exist, and `none` when the finding has no such part. The engine drops no finding for this mark. The judge sees
it, and reads the code before it accepts a finding marked `differs` or `none`. The review's line in the card's steps
keeps the number of findings of each mark as `proofLines`.

A review records its `scope`. A `whole` review reads the whole change. A `fix` review checks only the fix of the
last review's findings or, after a GO, the test fix or the conflicts the judge merged. With `reused`, the last
review stands and no new review runs. A fix that changes nothing
keeps the `D<n>` lines the last review read, so that review can stand. It does not keep them when its reply marks a new
item `not met`, adds an `Assumed:` line or asks the owner a question. The one review of a port,
which reads only what the port changed from the kept patch, has no `scope`: its line has `portDiff` set to `true`. A
review that checks an `ALREADY-DONE` or `DONE-OUTSIDE` claim has no `scope` either.

When a card stages edits to existing test files that Conveyor can read, Conveyor adds a short advisory summary to the
review and judge prompt. The summary gives the combined counts across those files for five signals, each capped at
`999+`: assertions removed, expected values changed, skips added, timeouts raised, and cases deleted. It omits file
paths, code snippets, test names, and issue text. Conveyor omits the summary when no counter is above zero, when the
card adds only new test files, or when the edited test files are of a kind Conveyor cannot read. If the scan fails,
Conveyor logs a note and omits the summary without blocking the card. The summary is part of what review reuse compares,
and Conveyor refreshes it before a fresh review if pre-review tests move the base commit or change the staged tree. The
summary is a clue for the reviewer and judge, never a hard landing block. Legitimate edits such as removing obsolete
tests for a removed or redesigned behavior, consolidating assertions, or renaming test files can raise these counts
without losing coverage.

A Claude review or judge can read and search the files, but it cannot edit them. When ast-grep is installed
([Setup](setup.md)), it can also run `cb-ast run -p '<pattern>' -l <language>`, an ast-grep search that cannot
write. Its shell refuses every other command that writes: `rm`, `touch`, `bash -c`, an ast-grep option that writes, a
command chained to `cb-ast`, a redirection of its output, a command substitution and an environment prefix. Claude
Code's own read-only commands, such as `git status` and `ls`, can run. A finding's `Class search:` line can then be a
`cb-ast run` search when the mistake is in code that ast-grep reads, and is an `rg` search otherwise. Without
ast-grep, the review has no shell, and its `Class search:` lines are `rg` searches. When ast-grep is installed, a
Codex review or judge can run `cb-ast` too, and an Antigravity one is told it can run `cb-ast run`. Without
ast-grep, an Antigravity review or judge is told of the read-only searches it can run, such as `rg` and `git diff` with
`--cached` or two revisions.

A review after a fix gets the findings that the fix was told to fix and the findings declined so far as `claim wrong`,
`cannot happen` or `fixed`. It says for each earlier finding whether the fix holds. It raises one of those declined
findings again only with a new, concrete reason.

A Claude or Antigravity fix session for review findings or for failed tests continues the card's last session
(`claude --resume` or `agy --conversation`) for up to 30 minutes after it ends, even if the prompt cache has expired. With the rule Fix session at `fresh`
(`fixSession` in [the control record](configuration.md)), such a fix never continues a session, at any effort: it
starts a new session with the whole brief. Conveyor skips Claude keep-warm requests for cards that start
with Fix session at `fresh`. If you switch to `fresh` during a card, Conveyor stops sending new requests.
Claude keep-warm requests and extra P2 rounds still require a session that ended at most 280 seconds ago.
OpenCode fixes have the same 280-second limit.
When the API refuses a continued Claude or Codex fix, Conveyor can retry it on the same session.
A Codex fix can continue a thread that ended up to 1,800 seconds ago by default. Set the limit in the pack's
`tunables.codexResumeAge`. The session must have run on the same CLI, model and account as the fix and had a context
under 120,000 tokens. If the session compacted its context, the fix starts fresh. A higher effort alone does not start a new session.
A continued fix for review findings gets only its own part of the prompt: **What the review will check** (when on), the
earlier attempts at the issue, the fix instructions and the findings, not the card's brief again. It gets the whole brief, as a new session does,
when the card's brief changed since that session got it (new rules, or a new
issue text for a main-red card), or when Conveyor cannot tell (OpenCode and `agy`). A continued fix for failed tests gets the same
brief as a new session. Its line in the card's steps shows `resumedFix: true`. The line of each fix for review
findings or failed tests shows `fixSession`: `resume`, `fresh`, or `lost` when no session was there to continue.
When `fixSession` is `lost`, `fixResumeMiss` names why: `missing`, `agent`, `model`, `account`, `age`, `ctx`,
`compacted`, `tools`, or `empty-reply`.
A fix session for a mechanical check continues the card's last session in the same way, on the builder's seat, with
either value of Fix session. These
are the fixes for the project's checks, lint, the persisted-contract check, a change with no linked test,
and missing commit trailers. Some of these checks run before the review, some in the
Test step, and the trailer check runs before the card lands. When the card's brief is still in that session, the fix
gets only its own part of the prompt.
A Claude fix continues the last session only when the fix has the same
tools and route as that session had. In all other
cases, the fix starts a new session. When the CLI cannot find the last session, the fix runs one more time as a new
session, with the whole brief, and its line shows `resumeLost: true`.

If the API refuses a continued fix before the model answers, Conveyor tries the same session again
if it still meets the age limit for that fix.
If a fix stops making progress or the API refuses it after an answer, Conveyor can continue that fix once, even after the
cache expires. The output must name the session and show that the model answered. Conveyor tells the model that
the session stopped and sends the whole brief again. The fix line shows `resumed: 1`. With Fix session at `fresh`, a review
or test fix starts over with the whole brief. A fix that requires a warm session skips a cold retry.

The line of a Claude or Codex session in the card's steps can show `diag`. It holds counts and names from the
session's output, which Conveyor removes later. It holds no text of a prompt, a command or a tool result.
- `toolsExposed`: the number of tools that Claude Code gave the session.
- `toolsExtra`: each tool that Claude Code gave the session or that the session used, other than Bash, Read, Edit,
  Write, MultiEdit, Glob, Grep, WebFetch and WebSearch, with its number of calls (0 when the session did not use it).
- `compactions`: the number of times the session compacted its context. For Codex, this counts the whole thread, so
  a continued fix also counts the compactions of the session it continues.
- `toolOutMax` and `toolOutBytes`: the largest and the total size, in bytes, of the tool results. For Codex, these
  are the outputs of its commands and MCP calls.
- `cli`: the version of the CLI.
- `serviceTier`: the last `service_tier` that the Codex session file names, when it names one. A Codex that reads your
  `config.toml` can ask for one.

With Fix session at `resume`, Conveyor keeps the card's last Claude session in the prompt cache for the fix
from the end of the build through the checks, review and judge. Before a session of the card starts again (a
fix, a rebuild or a rebase), Conveyor stops these requests and starts them again after it. It stops them when the card ends. When the `fix` or `testFix` seat could continue that session (the same CLI, model and account), and the session has had no
answer from the model for the time that the pack's `tunables.fixWarmPing` sets, Conveyor sends it one short request (`claude -p --resume <id> --max-turns 1`). The request has the same tools
and route as the session had. It also uses the session's effort when the record gives it. When the route changed after the session's last
try started, Conveyor sends no request, and the `warm` line shows `failed` with that reason. It runs with the card's hooks off, so it gets
none of the card's allowed permissions: it cannot run a tool that asks for one, such as Bash, Edit or Write. The
card's denied and ask permissions still apply to it.
It sends two at most after each build, fix or rebase session, and two at most in each review. Each request shows in the card's steps as a `warm` line, and its bar on the card's track ends when the request ended. The card's records keep its tokens. Its dollars count in the card's cost, in the dollar limits and under fix in the Metrics cost by step.
The time limit for a fix that continues the session starts again only if the answer meets these conditions.

- It reads at least one token from the cache.
- It reads at least as many tokens as it writes to the cache.
- If the record gives the previous context size, it reads at least half that many tokens from the cache.

If the request gets no answer or fails a check, the `warm` line shows `failed` and the reason.
The time limit stays the same. Conveyor sends no more requests until the card's next session or review. Set `tunables.fixWarmPing` to 0 to send none. An
OpenCode, Codex or Antigravity session gets no such request.

A Codex fix session does the same with the card's last Codex session (`codex exec resume <thread_id>`), with the same
sandbox, folders, hooks, model, effort and settings as a new session. It continues it in the same cases: the same
model, the same time limit and a context under the same limit. When Codex cannot find that session and completes no
turn, the fix runs one more time as a new session, and its line shows `resumeLost: true`. A Codex build session that
stops making progress, or that the model API refuses after its first answer, also continues its session once, as a
Claude build does. Conveyor keeps the file of the card's last Codex session while that session is the card's last one,
and removes it when another session replaces it or when the card ends.

An Antigravity fix session does the same with the card's last `agy` conversation (`agy --conversation <id>`), in the
same cases: the same model, the same time limit and a context under the same limit. The context is the one of the
last step of that conversation that reports its token use. When `agy` gives no result, or only an error with no turns
that is not a model API error, the fix runs one more time as a new session, and its line shows `resumeLost: true`.
When the output names a model API error (such as 429 or 5xx), Conveyor waits and tries the same conversation again.

The line of a Claude build, fix or rebase in the card's steps shows `misses`: the requests of its sessions that wrote
its prompt to the cache again, by cause, each with a count (`n`) and the tokens written again (`tokens`). The cause is
`tool` when a tool call ran for the cache time or longer, `wait` when the session waited that long with no tool call,
and `prefix` when the start of the prompt changed within the cache time. The cache time is `CLAUDE_CODE_PROMPT_CACHE_TTL` in the card
settings. A step on Codex or OpenCode, or a step with no Claude transcript, has no `misses`.

### When the fix loop ends

After a `NO-GO`, a fix session fixes the findings, and the card goes to its next review. Every fix session, whether it
fixes review findings or failed tests, runs at the effort of its seat. The loop ends at the first of these:

- `go`: a review says `GO`.
- `max-reviews`: the card has had as many reviews as `reviewsmax` says (the rule, else the pack's `review.maxReviews`), three by default. A card that starts from the kept patch of a blocked card also counts
  the reviews of that card and of the cards whose kept patch it took. It does not count the reviews of other cards of
  the same issue. Reviews before a port and the review of the port itself count. Reusing a review costs no round.
- `rebased`: the one review after a conflict with main at landing.
- `test-fix`: the review after a fix of failed tests, when the fix needs one.
- `lint-fix`: the one review after the fix of lint findings at the landing gate.
- `land`: the card lands from a kept patch on its kept review, with no new review. A card that you ordered to land
  with `retry --land` also ends this way when its review of the merge found nothing wrong with the merge.
- `repeat`: a finding comes back after its fix, and each P0 or P1 finding of the review comes back too. A `harm` P0
  or P1 that comes back also ends the loop this way, whatever else the review holds. At the review limit, a retry
  with a new build gets two fix rounds of its own before a P0 or P1 can block it again. Conveyor reviews each fix.
  This rule does not apply to split parts or retries that land the kept change.
  On a card that you ordered to land with `retry --land`, a `harm` finding of any level about the
  merge ends the loop this way when it comes back.
- `new-p2`: from the first review on, a `NO-GO` whose findings are all new and all P2 or P3, with the default review
  rules. `reviewsmin` moves that start to its review, and `minorstop` off turns this stop off (each the rule, else the
  pack's `review.minReviews` or `review.minorStop`). None of them is P0 or P1,
  and none comes back after its fix. A P0 or P1 `docs drift` finding does not count here: it goes to the docs list. The card gets no fix session for them: it goes to its tests and lands, and each
  `harm` finding becomes a follow-up card, unless a follow-up card, a pipeline file or `rules.p2followups=batch` sends
  it to the self-heals list (Harm or self-heals and Declined findings and follow-ups, below). A finding of another kind goes to its list (Harm or self-heals, below). A
  review with a P0 or P1 other than `docs drift`, or with a finding that comes back, does not end the loop this way: the
  reasons above apply to it as before, and when none of them holds, it gets a fix round. If the card's work folder is
  gone when a fix round is due, Conveyor does not start the fix session and blocks the card with a reason that names the
  missing folder. A fix round also follows for a card whose issue is a
  follow-up at the follow-up depth cap, as it files no follow-up. A fix round also follows for a finding in the card's
  own change that gets its one fix round at the first review (Harm or self-heals, below). A review with a `harm` P2 finding also gets
  one fix round, once for each card, when the build session is still warm.
  That fix runs in the session that built the change. When that session goes cold before the
  fix starts (for example during a wait for the model API), no fix runs: the review ends the loop with `new-p2`, and
  its findings are filed. The card's records then get a `loopend` line with the result `ok` and the stop `new-p2`.
  The card's steps show that line. The review's track, `conveyor.sh history reviews` and the Board's count of why
  the reviews ended show `new-p2` for that review. A review after the card's one such fix round, a review with
  only P3 findings, or a review after that session went cold ends the loop with `new-p2`. This does not occur if one of the reasons above ends the loop
  at that review: `max-reviews` at its last review, or `rebased`, `test-fix`, `lint-fix`, `land` or `repeat`. A fix
  round follows too while the card has had fewer reviews than the rule `reviewsmin` says, and at each such review
  while the rule `minorstop` is off.

A `NO-GO` with no finding to fix, such as one that holds only an `UNPROVEN` line, blocks the card when none of the
reasons above ends the loop at that review. The reason is
`review <n> is NO-GO with no finding to fix:` and the reviewer's first `UNPROVEN` line, else its `VERDICT` line.

At `reviewsmax`, Conveyor stops fixing P2 and P3 findings, except findings about the merge on a card that you ordered
to land with `retry --land`. After a GO or with only minor findings,
the card goes to its tests and lands. Conveyor groups open minor findings into follow-ups and releases them
unless a filing rule holds them or sends them to the self-heals list.
It fixes open P0 and P1 findings and reviews each fix until none remain, except when two
consecutive rounds past `reviewsmax` keep making no P0 or P1 progress on the files those fixes
changed (`sameClass: true`). Then Conveyor blocks the card with its patch and findings kept
(`repeat`) and never lands it. A later change, such as
a test fix, lint fix or merge, still gets the review it needs.
The dollar limits (`cardusd` and `issueusd`) still apply. A serious fix that does not hold blocks
the card for its automatic retry. A failed test that a fix did not repair, a request for your yes
or a session question can still stop the card.

At the limit, only serious findings go to the fix session. A new P0 or P1 gets another fix and review.
A finding with no level counts as P1. The automatic retry runs once per issue, or once per part with no issue, when the fix does not hold.
Before the limit, a last review with a serious finding can get one extra fix session unless the last fix
was for lint. A finding the judge declined is never filed. Findings the judge sends to a list stay on that list.

In a repository that is public on GitHub, a privacy hit in the card's own change never lands. In a private one, the
privacy check does not stop the card. A privacy hit still gets a fix in a public repository, even at the
review limit. If the hit is still there after 3 of these fix sessions,
the card does not land and does not go to Needs
you: the engine shuts it with its work kept, and the hit goes on the self-heals list as a possible false hit of the privacy
check. `conveyor.sh retry <issue>` takes the card again. The review that ends the loop and the `filed` step
record the reason as `stop`, with `pass` (the reviews of this card) and `rounds` (the reviews of earlier cards). On the
Board, that review shows "Fix loop ended:" and the reason.

When a card of an issue is blocked with review findings, output or a kept patch, Conveyor posts a comment on the
issue. A block with none of these posts no comment. The comment starts with **Blocked:** and why, in words. Next come
the findings of the last review that the reason names, under "The review still finds:", or else the reason, and then
**Other findings of the last review**, when the review has other findings. Up to two folded parts follow, which you open on GitHub: **Declined by the judge
(N)**, the findings that the judge declined, and **Last output**, the end of the card's output. A part with nothing in
it is not in the comment. The
comment ends with **Next:**, what `conveyor.sh retry <issue>` does for this card, and a small line with the card ID
and, when the work is kept, the path of the kept patch and the commit it was built on.

By default, if a review has a P0 or P1 finding, Conveyor skips the judge and keeps all findings for the fix or,
after the last review, for follow-ups. Run `conveyor.sh control judge skip-p01 off` to include these reviews.

When the judge is on (`conveyor.sh control judge on`), it can decline a finding that does not earn its place.
A declined finding causes no fix and no follow-up (`conveyor/README.md`, The judge). After a fix round,
the judge also gets the findings that the round was told to fix. Each one comes with the reason that the judge gave
when it accepted it, when the judge gave a reason that can be read for that finding; else it comes with no reason.

A judge on Claude, OpenCode or Codex works as follows. While it gets its input, the card's step says "the judge's
input is written (git)". A judge that makes no progress for the pack's `tunables.stuck` is stopped. It runs once more
after `tunables.reviewPause`. When it stops a second time, the card is blocked with the reason "the judge stalled
twice at review: no progress since" and the time. A judge on Antigravity says "the judge reads the findings" from the
start, and these limits do not apply to it.

Between its steps, before each review and in the proof check of a speed card, a card runs `git add -A`,
`git write-tree` and `git diff --cached --quiet` in its worktree. Each of these git calls has the pack's
`tunables.stuck` as its time limit. A call that
does not end in that time is stopped, and the card is blocked with a reason that names the call and the limit, for
example "fix: git write-tree did not end in", the seconds, and "so the engine stopped it". The engine runs no more git
in that worktree, so the card's work stays in its worktree. When the card's landing kept its reviewed change as a patch
beside the worktree, that patch is also the kept work of the blocked card, and `conveyor.sh retry <issue>` builds the
next card from it. `conveyor.sh retry <issue> --fresh` takes the blocked card.

The judge's cost is a step of its own. Each review that the judge reads leaves a `judge` step in the card's steps, right
before the review, with the judge's model, effort, seconds and usage. A judge that fails leaves it with the result
`failed` and the reason. A review leaves no `judge` step if it has no findings, reuses the last review,
skips the judge because of a P0 or P1 finding, or skips it for a P3-only review with `p3fix` off (when no
Done-when hold is missing and no finding has an always-accepted tag, a list-routing tag or a docs path).

A fix session gets each finding with its `E<n>` ID. When the review finds a finding again after a fix round for it, its
earlier fix did not hold. The session is then told one more rule: do not make the same guess narrower. It must record the fact where it is
written, so that the reader does not have to infer it. When the code cannot tell, it takes the safe path: ask again,
refuse, or keep both. The session says in its reply which of the two it did. A fix session whose findings are all new
does not get this rule.

A review after a fix round finds more of the same kind when it holds 2 or more accepted findings in a file that the fix
changed, or when it holds no fewer P0 and P1 findings than the review before it, none after none too. Its review line
then has `sameClass: true`, and the next fix session is told to name the one fact that must stay true and to make one
change that removes the whole kind, in place of one guard for each finding.

A finding that a test does not check what its name, its comment or the issue's Done-when says it checks is a real
defect, not "only a test gap". For the judge too, a copy of an existing helper, parser, formatter or fact is a P1 `harm`
finding, and a style-only copy is a P2 `harm` finding. Each names the canonical file and line and proves it serves the
same contract. A thin wrapper that delegates to the canonical implementation is valid.

Each decline has a kind: `claim wrong`, `cannot happen`, `fixed` (already fixed on main), `rare case`,
`not this change` or `other`. The judge rejects `rare case` and `other` for P0 and P1. When a fix makes an accepted
finding untrue, the judge declines it with `claim wrong` and states what the fix changed. If the reason does not start with a known kind and a colon, the finding stands. The declined list keeps the kind beside the reason. A finding that repeats a declined one is
declined as a repeat, with the earlier kind, when that kind is `claim wrong`, `cannot happen` or `fixed`, or when the
defect is fixed on main now. A repeat is the same claim about the same code, with only a value in its proof different (a width,
a count, a name, a time). The judge also sees the findings ruled `OUTSIDE` on the cards of the issue. A repeat of one of
those, or of a decline of the kind `not this change`, gets its earlier ruling again: its reason starts with the earlier
kind and names the earlier finding by `file:line`. A repeat of a finding declined with another kind, or with no kind,
is judged again as a new finding, and so is a finding on lines that a fix round of the card changed after that ruling. The
reviewer's list of findings not to raise holds only lines of those three kinds.

When a finding proves that an active Done-when item fails, the judge accepts it and names the item in the reason.
This applies even to unchanged code and takes precedence over an earlier `OUTSIDE` ruling.
The judge marks other real defects that the change did not cause `OUTSIDE`. The card
gets no fix round for it and lands as its other findings let it. When the card lands, the finding is filed as a
follow-up of the card, with its level and the card's issue as its parent, as a finding of a last `NO-GO` is. The
Board shows such a finding with the mark "Outside the change". Its **Judge's reason** says "Filed as a follow-up" with
its issue, and "To be filed as a follow-up" until the card lands. An `OUTSIDE` finding that the judge sorts as another kind than `harm` is not filed. It goes to the self-heals
list or the docs list (Harm or self-heals, below).

### Harm or self-heals

The judge gives each finding that it accepts or marks `OUTSIDE` a kind. The kind is about what the failure does, not
about how likely the failure is:

- `harm`: data is lost or written wrong (card records, issues, kept work). Wrong code lands or pushes, or a check
  passes that should fail. The belt or a card gets stuck, and only a person can free it. A step stops and nobody is
  told. Private text is published, or a security hole opens. A second copy of an existing helper, parser, formatter,
  style or fact is also `harm`, never `cleanup`.
- `self-heals`: the failure heals itself. A card waits longer, a step runs again, or a slot is over its cap for a short
  time. Wrong or missing text is corrected at the next poll or check. Extra work or cost gives no wrong result.
- `cleanup`: the fix changes nothing that the code does. Examples are an unused variable, a check that another check
  repeats, a name that misleads, or a comment that is out of date. A copy of an existing helper, parser, formatter,
  style or fact is never `cleanup`.
- `already guarded`: the finding is real, but another check in the code already stops the bad result. The finding
  asks for a second guard, not for a fix of an open hole. The judge's reason names that check as `file:line`.
- `docs drift`: a guide or README leaves out, or describes wrongly, what the code does correctly.

For a `self-heals` finding, the judge also names how the failure heals: `wait` (a card waits longer), `again` (a step
runs again), `text` (the next poll or check corrects the text), `extra` (extra work or cost only) or `docs` (a doc or
comment). The judge writes it after the kind, as `self-heals: wait: <reason>`. The entry on the self-heals list keeps
it as `heal`. A new sighting of the finding changes it, but not while a batch card holds the entry. When the judge names no way, or a way that is not on this
list, the entry has no `heal`. The finding still goes to the list.

Older entries were filled once. The loop sends each open `self-heals` entry that has no `heal`, and whose reason names no
way, to the judge, and writes the way the judge names as its `heal`. An entry that got a `heal` in the meantime keeps it.
An entry that the judge gave no clear way keeps no `heal`. When the judge has answered each call, the loop does not do
this again. When a call fails, the loop tries again one hour later, also after a restart.

A finding whose Proof says that it was seen in real logs or records is `harm`, also when it heals itself. A finding
with no kind is `harm`, so nothing is lost. For `already guarded`, the reason must name a line of code as
`file:line`. A comment alone does not count. Conveyor looks for a check such as `if` or `return` on that line
or one line above or below it. Without that evidence the finding is `harm`. A finding of a kind that the project always accepts is `harm`,
whatever kind the judge gives it.

- The same filing rules apply at `reviewsmax`.
  A `harm` finding gets its follow-up except in four cases. On a
  follow-up card, a `harm` P2 or P3 goes to the self-heals list. Below the follow-up depth cap, a `harm` finding that
  names one of the pack's `pipelineFiles` goes to the self-heals list too. It gets a follow-up instead when
  `review-followup` lets it through, when it comes from a release fix card, or when it is the finding a legacy
  `review-land` retry's block names (Declined findings and follow-ups, below). At the cap, a P0 or P1 gets a card of its
  own, and a P2 or
  P3 goes to the self-heals list. With the rule `rules.p2followups` set to `batch` ([Configuration](configuration.md))
  and no P0 or P1 finding to file (a finding with no level counts as P1), each open `harm` P2 or P3 finding that would
  be filed unheld goes to the self-heals list with no follow-up card (a finding of a retry by `review-land` keeps its
  own path). When `rules.harmbatch` is off, those entries wait for a manual batch and Conveyor prints a warning. With
  `rules.p2followups` set to `hold`, Conveyor files those follow-ups held instead of queued. A finding parked on the
  self-heals list in any of these cases keeps the kind `harm` on the list: the Self-heals page shows it under the Real
  bugs chip. A P2 or P3 of these with the mark `[cleanup]` (below) goes on the list as `cleanup`.
- A finding that is only about the message or the trailers of the landed commit gets no follow-up, because no card can
  change a commit that is on main. Before its `Proof:`, such a finding names a trailer or the commit message, and no
  file other than the card's trailers file. Its proof can name any file. The card's `filed` line keeps it in its
  `commitonly` field.
- The judge keeps P0 and P1 findings in the review even when it marks them `self-heals`, `cleanup`,
  `already guarded` or `docs drift`. At the first review it also keeps findings of these kinds outside the change
  or with no location. If Conveyor cannot read the review history, it uses the first review rules.
- For P2 and P3, `self-heals`, `cleanup` and `already guarded` go to the self-heals list. A `docs drift` finding
  goes to the docs list. On a follow-up card an inside finding of these kinds goes to its list at once.
  The review shows each listed finding as a `SELFHEALS:` line with its kind and the judge's reason.
- On a card that is not a follow-up, an accepted finding in the card's own change that is `self-heals`, `cleanup`,
  `already guarded` or `docs drift` gets one fix round first. At the card's first review, such a finding makes the
  review give NO-GO even when `new-p2` would end the loop. For P3 this applies only with `p3fix` on.
  With `p3fix` off, Conveyor lists that P3 as `MINOR:` and skips its fix unless a Done-when confirmation
  is missing. The review's record marks a finding
  sent for this first fix with `round1: true` on its line of the judge's `accepted` list.
- At a later review, when each accepted finding is P2 or P3 and its kind is
  `self-heals`, `cleanup`, `already guarded` or `docs drift`, the review gives GO and each
  finding goes to its list. When a P0 or P1, a `harm` finding, or a finding with no kind, is beside
  them, the review gives NO-GO. Before `reviewsmax`, a fix round takes all of them. When that review ends the
  loop with `new-p2`, no fix round follows: a P0 or P1 `docs drift` finding does not stop `new-p2`. A finding that cannot be
  written to its list is a finding with no kind. If such a finding is still open after the last review, it goes to
  its list.
- At `reviewsmax`, a `harm` P0 or P1 in the card's own change goes back for a fix. A finding of another
  kind goes to its list. A finding with no kind is `harm`.

A follow-up's body has a `Kind:` line, with the kind and the judge's reason. In a card's steps on the Board, each
review finding that the judge gave a kind shows it, and an accepted one also shows the judge's reason. When a later
review of the card rules on a finding again, the later ruling counts. A finding that it sends to the list is not also
filed as a follow-up. A finding on the list that it rules `harm`, or gives no kind, leaves the list. When the judge
fails, the review stays as the reviewer wrote it: each of its findings has no kind, so it is `harm`. A later `GO`
review of the whole change with no finding takes an entry of the card off the list when the code changed the entry's
own file, the first `file:line` it cites, since the review that listed the entry. An entry whose own file the change
did not touch stays, also when the change touched a file that its proof cites. The own file of a `LIMIT CONFLICT:`
entry is the first `file:line` after the line that it quotes. A `GO` review of the fix alone with no finding takes an entry of the card off the list only when the fixes since
the review that listed the entry removed or replaced its `file:line`. An entry stays when its line only moved, when
it got a new line beside it, or when the same fixes also add a line with the same text elsewhere (so Conveyor cannot
tell if the cited line still stands, such as when one copy moved and an identical line was replaced). An entry with
no `file:line`, or whose path matches more than one file, stays after either kind of `GO`.

Each entry of the self-heals list and the docs list has an area, or, as below, none. It is the area of the file that the finding names,
from the pack's `labels.areaPaths` ([The pack](configuration.md#the-pack)). A file that no path of the map names gets
the map's `other` area. When the finding names no file, or the pack has no map, the entry gets the area label of its
issue. When that issue has no area label, the entry has no area, and the Board shows it under "No area".

The list is fixed in batches, by area. The Board's Self-heals tab splits into six subribbon sections with live counts:
**Overview & Areas**, **Entries**, **Docs**, **Code Audits**, **Checks & Auto-Fix**, and **Dropped & Harm**
([Self-heals tab](board.md#self-heals-tab)). **Code Audits** lists the audits in the recommended order:
**Security**, **Dead Code**, **SSOT Drift**, **Contract Drift**, **Concurrency**, **Silent Fallbacks**,
**Resource Leaks**, **Guard Conflicts**, **Performance** and **Commit Patterns**.
Older links such as `?view=ssot`, `?view=fallbacks` and `?view=guards` still open the named audit.

Choose a scope and model, then select **Run**. The first click prepares a read-only preview with no model calls and no changes to findings, coverage, or checkpoints. For Code Audits, the preview shows scope, pinned commit SHA, judge and effort (including fallbacks and skeptic), files scanned, already handled groups, remaining candidates, and planned batch count. For Commit Patterns, it shows range, source, commits scanned, open self-heals when included, and planned evidence windows. When credible price and past usage data exist for the selected model, it shows an estimated USD range separate from candidate counts; when a price or comparable run history is missing, it says **Cost unknown** rather than showing zero. Variable factors such as retries, split rescue, fallback models, and skeptic cross-checks are noted. A slow preview stays open and never expires on its own. Select **Cancel** (or press **Escape**) to abort the preview or dismiss it, or change the scope or model to invalidate it. Select the same button again to launch the approved scope once, reusing the prepared preview when HEAD, scope, model, and findings have not changed; if any input changed, Conveyor rejects the stale preview and asks for a new one. To stop a run, select **Stop** twice.

**Starting** means the Board sent the request. **Started** means the build machine accepted it.
The Board keeps checking an active run while the audit tab is visible, including long runs and runs opened
after they started. It pauses checks while the tab is hidden, backs off on read errors, and refreshes when
you return. It shows **Queued** or **Running**, elapsed time, and how long since the last change. A wave
can take time without reporting more reviewed pairs. Commit Patterns counts evidence windows.
**Status unavailable** means the Board could not read the run, distinct from **Running**. **Check status**
asks for fresh data without starting another audit. After you confirm **Stop**, the button stays
**Stopping…** until the build machine confirms the run ended or reports a failure. When a run ends, the
elapsed time stops at the recorded end, the **LIVE** badge clears, stale active updates are ignored, and
the Board refreshes the results once. If the summary lags behind the finished run (including after a reload),
the Board reads the matching scoped results and keeps the pill and counts in step without showing old rows as
current (**…** appears on the pill while matching counts load). A new start resets elapsed time and progress age.
Earlier findings stay below the progress report.

**Coverage incomplete** shows how much work remains and why the review ended. Verified findings from
this run count separately from all stored open findings. If **Continue** appears, confirm it to review
the remaining work at the saved revision. The remaining work can cost money.

If the reply is lost, the audit may still run. After five minutes you can confirm that you checked for
an active run before you start again. **View findings** takes you to the results.

When a project has no active self-heals entries, only **Overview & Areas**
and **Entries** show the empty-list state, while **Docs**, **Code Audits**, **Checks & Auto-Fix**, and **Dropped & Harm**
stay usable. **Overview & Areas** shows each area with all of its
entries and their count. **Review batch** on an area opens the batch sheet, which files the area's entries in batch
cards of at most `rules.batchsize` entries each (10 at first). When you keep more than 400 entries in the batch sheet
(for a self-heals batch or a docs sweep), the Board groups kept entries by primary file and splits both card counting
and filing into sequential waves of up to 400 entries. Each wave shows live progress and gets its own wave number in
its title. If a later wave fails, entries from earlier waves leave the sheet and only unfiled entries remain kept. An entry whose card has not ended (landed, closed or finished a whole-feature review) waits for the next batch card: the code it names is only in that
card's change. After `conveyor.sh retry`, the issue's review entries wait until its next card lands or closes.
Before Conveyor picks the issue again, the entries wait while the issue is open on GitHub or Conveyor cannot
read the list of open issues. If the issue is closed on GitHub and has no open card, the entries are ready for a batch.
If you shut a batch card before it lands (`conveyor.sh shut`), its entries go back to the list for the
next batch card. `conveyor.sh retry` of that card takes them again, and is refused when another batch card holds
them. A later review that rules an entry of a batch card `harm` files no second card for it.
When the sort moves findings of an audit issue to the self-heals list or the docs list, the issue's body still names them. The card of that issue
is told that they are out of its scope, also after they expire (below).
An entry that no batch card holds and that nobody fixes or sees again leaves the self-heals list after the days of the rule
`healsdays` (`conveyor.sh control rules healsdays=<days>`; [Self-heals expiry](configuration.md#self-heals-expiry)). An entry of effect `harm` does not expire. A parked `cleanup` entry (a follow-up kept on the list for a harm batch card) does not expire either. A finding is seen again when the judge rules the same
finding on a later card (its Proof aside), or rules it `harm` because its Proof names the logs: that starts the days over, and
the entry is then of that card, so the next batch card waits for it. An entry that leaves is kept, with the date and the reason
`expired`. The Self-heals tab shows these entries under "Dropped entries", and the Rules tab sets the days. A finding that the judge sorts to the list again takes its entry back. An entry
that a shut batch card gave back counts its days from that day, like any other. The docs list has no expiry.
After a card lands, the loop leaves `harm` entries open. It checks each other open entry whose finding names a file
that the card changed. An entry stays when main still has the line its
Proof quotes. Otherwise the judge says whether main still has the problem. A fixed entry shows under "Dropped entries" as
"fixed on main by" and the id of that card. An entry that a batch card holds is not checked, and the docs list is not checked.
When a batch card lands, or closes for a reason other than a shut, its entries leave the list at the next upkeep check.
They show under "Dropped entries" as "fixed on main by" and the id of that batch card. An entry of a blocked batch card
stays on the list.
`conveyor.sh heals check` checks all the open entries of the self-heals list and of the docs list against main as it is
now, in the background. The first reader
reads each entry in a read-only copy of main. The second reader reads again each entry that the first reader did not
call open, and its verdict counts: the first reader alone never drops an entry. Both readers take their defaults
from `control-defaults.json`. `conveyor.sh control heals` sets another model for each, on Claude, Codex
or OpenCode ([Commands](commands.md)). When the second reader calls an entry fixed, and main changed the first file of
its finding after the entry was listed, the entry leaves the list as fixed. It shows under "Dropped entries" with the
reason of the second reader. A fixed entry whose file did not change stays on the list, marked `fixed-unchanged`, for you to read. Each other
entry stays, marked `open` or `unsure`. Each entry stays on, or leaves, its own list. An entry that a batch card or a
docs sweep card holds is not checked. The check costs about $0.02 for each entry at list price. `conveyor.sh heals check
stop` stops it, and a stopped check changes nothing on either list ([Commands](commands.md)).
`conveyor.sh heals fix` fixes the open `cleanup` entries about a comment, a file header or doc text, with no card, in
four steps. A small model changes the comment and doc text. Conveyor checks the file size and rejects changes to
code, tool instructions in comments or other files. A judge model then grades each change, and a larger model
takes each entry that did not pass. Before each landing, Conveyor runs the project's checks on the changes together
on current main. The changes that pass land with no review and no Test step, and their entries leave the
list as fixed, along with entries that the larger model calls `STALE`. Each other entry stays, with the mark `fix` and
its reason. If a commit fails to land, entries from the other commits keep their results. Use **Land the saved work**
on the Self-heals tab to try a kept branch again. The pack's `heals.fix` sets the default of the
three models (`fixer`, `judge` and `second`) and `heals.fix.estimate`, the dollars an entry is estimated to cost.
Steps the pack leaves unset take their defaults from `control-defaults.json`
([Self-heals fix](configuration.md#self-heals-fix)). `conveyor.sh control heals fix.fixer|fix.judge|fix.second` sets
a model on Claude, Codex or OpenCode in its place, and so do the **Self-heals** rows of the Rules tab. On the Board,
**Run comment fix with <fixer>** (the fixer's model, such as Haiku) on the Self-heals tab
starts it and stops it, and shows each step and the result ([Self-heals tab](board.md#self-heals-tab)).
Other than an entry that the check marks `fixed-unchanged`, nothing on the list needs you until a batch card is filed: you file it, or the loop files it when
one of the rules below is on. The Foreman's status gives the count and does not report the list as something to do.
With the rule `rules.harmbatch` on (`conveyor.sh control rules harmbatch=on`), the loop files the parked `harm`
entries for you: when the loop has a free slot, it files one harm batch card for each area that has `harm` entries
and no open harm batch card. The card holds up to `rules.batchsize` (10 at first) of the area's `harm` entries, and it goes to the queue, so you
do not have to release it. The loop also takes a `cleanup` entry that went on the list in place of a follow-up (a
`[cleanup]` P2 or P3 of a follow-up card, of a card at the depth cap, or of the rule `rules.p2followups` set to
`batch`), as it takes a `harm` entry. It does not take a `cleanup` entry that the judge sorted. When that card lands or closes, the next `harm` entries of the area get a new card. The
rule is off at first: then the loop files no harm batch card, and you file them ([Configuration](configuration.md)).
With the rule `rules.healbatch` on (`conveyor.sh control rules healbatch=on`), the loop also files the other
entries: when the loop has a free slot, it files one Self-heals batch card for each area that has ready entries that
are not harm batch entries and no open card holding one of those entries for that area (a card filed by hand with harm
batch entries alone does not block it). The card holds up to `rules.batchsize` (10 at first) of these entries, and it
goes to the queue. The rule is off at first.
The loop can pick another card while it waits for GitHub to file a batch.
A batch card tells its builder to check each `already guarded` entry first. When the check that its reason names no
longer stops the bad result, the entry is `harm`, and the batch card fixes it with one check.
A batch card that holds only `cleanup` and `already guarded` entries has no bug label, as a `cleanup` follow-up has
none: no test can fail on main for them. A batch card that holds a `self-heals` or `harm` entry has the bug label.
A filing puts the `cleanup` entries on cards of their own, so a card with the bug label never holds a `cleanup`
entry.
Only a batch card that holds only `cleanup` entries has a `Cleanup:` line,
so its review reports a change to what the code does.

The docs list is fixed in the same way, in docs sweep cards of at most `rules.batchsize` entries each (10 at first) grouped by file for each area, so that the docs match what users see. An
entry of the docs list never expires. On the Board's Self-heals tab, the Docs list shows each area with its entries,
and **Review batch** opens the batch sheet for that area's docs sweep cards.
`conveyor.sh heals docs <area>` does the same from the command line. While the loop runs with the rule
`rules.docsweeps` on (`conveyor.sh control rules docsweeps=on`), it also files docs sweep cards for an area that
has entries and no open docs sweep card, at most one sweep for each area in 24 hours. When all cards of that sweep land or close
and 24 hours have gone since it was filed, the open entries of the area get a new sweep. The rule is off at first:
then the loop files no docs sweep card, and you file them. The rule and this limit do not apply to "File docs sweep
card" on the Board or to `conveyor.sh heals docs`. `conveyor.sh release-prep` files no docs sweep
card: it only shows the number of open entries in each area. A docs sweep card has no bug
label. If you shut a docs sweep card before it lands, its entries go back to the docs list, as a batch card's do.
When a docs sweep card lands, its entries leave the docs list as a batch card's do.

You can look for problems before a card review adds them to Self-heals. These three read-only audits check tracked
files at one commit, even when the list is empty. **SSOT Drift** compares copies with their source.
**Silent Fallbacks** finds code that hides a failure or a missing value. **Guard Conflicts** finds guards
that block a feature or contradict another guard. Review the evidence before you file a card.
Conveyor holds changes that relax a security guard or add an exception for the owner to review.

Conveyor saves findings, draft cards, skips and `unjudged` candidates after each attempt. It leaves dismissed, filed and landed pairs
out of the next review. A `SKIP` also keeps a pair out while its evidence fingerprint matches.
A `DECLINED:` line or a refusal leaves the candidate in `unjudged` and holds the watermark instead of recording a skip.
If you pass `--fallback` (up to two models), Conveyor retries only unjudged pairs on the next model with the same prompt.
If all models refuse a multi-candidate batch, Conveyor splits the batch into smaller slices (at most six calls on the last model).
If no candidates remain, Conveyor makes no model call. A non-empty run with zero valid decisions ends `failed`.
A verified pair can reopen if the problem returns.

**Review incomplete** sits below the tabs and lists the cause for each candidate, such as invalid output or a refusal.
When verified results exist, it starts collapsed with counts and **Show N outstanding** so findings stay reachable.
Expand it to see each endpoint, select one or more candidates, or choose **Select all visible**. **Clear** removes the selection.
Choose a CLI, model and effort for this retry. The banner states that **Retry selected** uses the displayed alternate
(or your chosen model) for selected IDs and leaves saved defaults unchanged. Select **Retry selected**, check the count, model and revision,
then select it again to confirm the cost. Conveyor sends only those candidates and keeps the earlier decisions.
The retry keeps the fallback settings. **Continue** uses the saved model
for all remaining pairs (Security supports retrying selected IDs only). Both actions need a current checkpoint at the same revision.
When no open findings remain after filing, the empty state points to **Filed & Landed** and reports any unjudged count without implying nothing was found.
After a card lands, run the audit's [`verify` command](commands.md). It checks the original symbols or
replays the inputs that exposed a guard conflict. If it cannot check the evidence, it reports `Could not verify`.

For **SSOT Drift**, enter a repository path beside **Run SSOT Drift audit** to limit the scan to one area.
Leave it blank to scan the whole repository. Click **Run SSOT Drift audit** twice or run `conveyor.sh testaction ssot-audit`.
Every kept finding passes pinned-commit quote, non-overlap, production-file, privacy, and Done-when
checks. The **Canonical** quote must include at least one line from a location listed for the candidate.
The **Copy** quote must also include a line from one of those locations or name a candidate symbol in the code.

### Audit coverage

The Board shows discovery first. When the scan ends, check the eligible groups, the groups already handled
and the files skipped. A group can contain several pairs. Conveyor counts the group as reviewed when it has
a decision for every pair that needs review. The progress bar tracks those decisions. A wave number tells
you which batch is running. The number of findings can differ from both counts.

Choose **Stop audit** twice to stop. Earlier results stay visible while the audit runs. **Done** means
the review covered the whole scope. An older scan can show how many groups it selected and excluded
without recording how many it reviewed. A scanner selection limit says nothing about your spending balance.

If a review ends early, check the reason and the remaining work. When **Continue** appears, check the
revision, scope and model before you confirm. The remaining review can cost money. Conveyor checks
the saved work against the scan before it sends more pairs. If the checkpoint is missing or no longer
matches, use the regular run button to start a new scan. For oversized evidence, check the byte limit
or narrow the area first.

Use **Previous** and **Next** to read long lists of findings. The range shows which matches are on the page
and how many there are in all. Search and filters apply to all open findings in the project. To include findings
that the skeptic disputed, choose **Show Disputed**. In **Performance**, **Disputed** shows only those findings.
The ribbon counts all open findings. If results change before the next page loads, including during
**Previous**, choose **Reload page 1**. If a page fails to load for another reason, choose **Retry**.

**Select all visible** checks only this page. Those checks clear when you leave the page.
**Select all matching** checks the open findings on every page for this project, audit and set of filters.
Uncheck exceptions on any page. New arrivals stay unchecked. Changing filters clears the selection.

Check the counts and confirm **File and queue**. This approves the batch for the normal queue. You do not
need to start each card in **Needs You**. Conveyor groups findings by scan, priority and area. Several
findings can share one card. The Board shows how many findings must stay held for review and files them
separately. While a split batch runs, the Board reconciles confirmed saves from live status and shows the active
group and last confirmed count. A compact receipt lists each unique card once with its finding count and status
(**Saved**, **Queued**, **Held**, or **Not queued**), without repeating batch numbers or showing `0 issues` for local
cards. On a partial failure or late reply, confirmed work stays saved and retries reconcile live status before sending
only outstanding findings. If a card was filed but could not be queued, the queue failure appears apart from filing
failures; use the release instruction beside its reference.

**Short preview** marks a cut quote or card body. Choose
**Full evidence and card** to read the stored text, including the skeptic's quote. If the preview cuts the
body, the title and body stay read-only. Filing uses the full original card.

For **Commit Patterns**, choose one project. Read the latest results in **Proposals**, older proposals and
closed patterns in **History**, and landed patterns in **Landed Impact**. Open **Stored evidence** for the
pattern's target and signature when available. **Select all matching** includes proposals beyond **Show more**.
Confirming a selection, prevention cards or a cluster batch approves queueing.

Open SSOT findings filter by condition (**All**, **Diverged**, **Bypass**, **Exact copy**) and open in a master-detail
split showing side-by-side **Canonical** and **Copy** code quotes with differing lines highlighted. In the **Review &
edit card** panel, edit **Title**, **Priority**, and **Body** and file a card with two-click **File held** or **File &
queue**, or check rows and confirm **File and queue**. On a partial failure, already filed cards leave the
selection and the note names both what filed and what failed. **Dismiss as intentional** saves a one-line reason and
moves the finding into the collapsible **Dismissed** fold, where **Restore** returns it to open. The collapsible
**Filed and landed** fold lists filed and landed findings with their post-landing verification status (`Verified`,
`Still present`, or `Could not verify` from `conveyor.sh ssot-audit verify`). When **Show** picks all projects,
**SSOT Drift** shows a read-only grouped view for each project.

`conveyor.sh heals sort` sorts the work that was filed before this rule, with the same judge. The loop runs it by
itself, with `run` and `serve` alike, and picks no card until a sort has run. When the open issues cannot be read,
the sort changes nothing and the loop tries again at a later check. The sort reads each queued follow-up card that no
card has picked, also a held one, and each open issue that is one review finding (a `[P0]` to `[P3]` title with a
Proof). To file a review finding by hand so that the sort reads it, start the title with `[P0]` to `[P3]` and
include a `Proof:` line. The sort also reads each finding of an open audit issue that holds many findings. The sort uses the same kinds as
the review's judge. A `harm` item stays. An item of another kind goes to its list: the docs list for `docs drift`,
else the self-heals list. Such a card leaves the queue. Such an issue is closed with a comment that names its list
entry. In an audit issue, such findings go to their lists, and the sort posts one comment on the issue that names
them and their entries. The issue closes, with that comment, when all of its findings
are on the list. The sort never changes the body of an issue. If the comment or the close fails, the findings stay
in the issue and leave the list. The sort reads each issue again just before it comments on it or closes it. A
finding whose text changed while the judge read it stays as it is. An issue that changes as it is closed is opened
again, and its finding leaves the list. A card or issue that the judge cannot read stays, as `harm`. The sort does not
read an issue that is held, that is not a finding (a feature, a Board change, a bug you reported), or that has a card
that has not ended (landed, closed or finished a whole-feature review), such as a card on the belt or a blocked card. It does not read a follow-up that has a
`Kind:` line: the judge already gave it its kind. An issue that is held while the judge reads stays as it is. The
Board and the Foreman's status say when the sort ran.

A change can need a step when you deploy it: a migration before the deploy, a new environment value or a flag. The
reviewer writes this step as a `ROLLOUT:` line: the action, what fails without it, and its file and line. The builder
writes one as a `Rollout:` line of the card's commit trailers. Conveyor does not keep a trailer line that is too long,
that comes after the tenth valid line, or that does not have the form `<Token>: <text>`. If Conveyor drops a
`Rollout:` line or a line whose token the pack lists in `commit.trailers`, the card gets a fix session to write
the line again. Conveyor logs other stray lines and ignores them. If the fix still leaves a required line out, the card stops before it
lands, and the reason shows the first 80 characters of each such line. Conveyor checks the trailers before each review
session too, so that fix comes before a review reads the change. If a later fix makes a new trailer line necessary,
the card gets one more session, before its next review or before it lands. A trailer line that is missing after that
session stops the card before a review reads the change. A rollout action is not a finding. It does not stop the
card, and the judge does not read it. A later review that gives GO decides the reviewer's actions: it gets the actions
in force, and drops each one that it does not write again, for example one that a fix made obsolete. The card's commit
message has each action in force as a `Rollout:` line, so the push carries it, and the Landed today panel shows it
under the card. The reviewer's steps come first, then the builder's, each in
the order it was written. When the repository is public on GitHub, each part of these lines that the privacy check
flags goes in as a mark of what it is, such as `<home path>`. If the host file names a terms file that cannot be read,
the check cannot be made. That blocks the card, not the action.

A test that a card adds or changes must check its behavior directly. Some tests run other test files or the suite
runner, run the real loop, or poll a real process until a condition holds. Such a test needs a comment beside it that
says what a direct check cannot show. The reviewer raises a test with no such comment as a P3 finding, or as a P2
finding when the test also breaks one of the fast test rules (see Build).

A project lists what it knowingly lives with under the heading `## Accepted limits` in its own `README.md`. Every
card's reviewer reads that section and does not raise what it lists. The reviewer also gets up to 20 recent declines
on the card's staged files. When a card's change gives a concrete wrong
output that a listed limit or a declined finding would hide, the reviewer still reports it as a finding that
starts with its level and `LIMIT CONFLICT:`, and the judge rules on it as on any finding.

## Commit Patterns

Open **Self-heals** → **Code Audits** → **Commit Patterns**. Choose the history, area and sources, then select
**Run scan**. Conveyor reads the selected history at the commit you chose. It counts recurring findings across
the whole range and sends the evidence for review in batches. The Board shows how many commits Conveyor scanned,
which batch is under review and how many batches remain. All batches share the scan's time limit.

If you stop a scan, it fails or it runs out of time, Conveyor keeps the evidence windows it finished.
Choose **Continue** and confirm to review the remaining windows with the saved settings. Conveyor checks
that the commit, options, model and evidence still match. If the revision changed or the saved windows
are missing, the Board tells you why you cannot continue. Use **Run scan** for a new range.

Until the review finishes, **Proposals** shows the last completed scan. A partial review cannot close a pattern
or move the starting commit for the next incremental scan. Use **Show more** to see more proposals.

## Declined findings and follow-ups

Every finding that is declined is a line of the Declined list, with who declined it and why. A finding that the judge
sorts as another kind than `harm` is not declined: it is on the self-heals list or the docs list (Harm or self-heals,
above). The Board's Declined
panel lists them. "Build this finding (costs a build)" files one as an issue (`conveyor/README.md`, Declined findings).
The reason appears under "Why it was declined" below the finding. Each sentence
starts a new line, code shows in a code font, and a file and line in it opens that line on GitHub.

`harm` findings still open after the last review become follow-up issues, as below, and these become cards of their
own. With the default review rules, this includes the first review: when it is a `NO-GO` whose findings are all P2
or P3, the loop ends there (`new-p2`, above), and the card gets no fix session for them. A `harm` P2 in that review
gets one fix round when the build session is still warm, as `new-p2` says. With `reviewsmin` over 1, or
`minorstop` off, such a review gets a fix round instead, as `new-p2` says. A card whose issue is at the follow-up depth cap gets a
fix round for them instead, as it files no follow-up, also for a finding that names one of the pack's `pipelineFiles`.
It gets no fix round when another reason above ends the loop at that review, such as `max-reviews` at its last
review or `test-fix` after a fix of failed tests. A finding that the
judge sorted as another kind than `harm` goes to its list instead (Harm or self-heals, above). With `rules.p2followups`
set to `batch` and no P0 or P1 finding to file, open `harm` P2 and P3 findings also go on the self-heals list with no
follow-up card ([Harm or self-heals](#harm-or-self-heals)). Each follow-up's
body says how deep it is, as the line `Follow-up depth: N`: 1 for a follow-up of a first card, 2 for a follow-up of
a follow-up, and so on. A slice of a split issue has the follow-up label but is at depth 0. Follow-ups go as deep as the rule Follow-up depth, 3 at first (1 to 5:
`conveyor.sh control rules followupdepth=<1-5>`, or the row **Follow-up depth** on the Board's Rules page, in
**Queue & intake**). When you lower the rule, a chain that is already deeper stays: an issue that depends on its
first issue still waits for each follow-up in the chain that is open and has not landed. A card whose issue is a follow-up (depth 1 or more) files a follow-up only
for a `harm` P0 or P1. Its `harm` P2 and P3 findings go on the self-heals list, under the area of its issue, and the
reason says that its issue is a follow-up. Below the cap, a P2 or P3 that names one of the pack's `pipelineFiles` also
goes on the self-heals list, with the pipeline reason below. If a finding cannot be written to the list, the card lands and then stops, as below. If the depth of the
issue cannot be read, the card counts as at the cap. A card whose issue is at the cap (depth 3 at first) files no
follow-ups. Each `harm` P0 or P1 that is left gets a card of its own, at once: it has the follow-up label, the type
label and its priority, and it goes in the queue. It is not on the self-heals list. When `followupissues` is off, the
card has no GitHub issue, and the Board's cards list shows it as `Review follow-up of #<issue>`, using the reviewed
card's issue or the issue that card follows up. When neither has an issue, it shows the branch or id of the reviewed
card. The card's filed line names each such issue, so an issue that depends on the card's issue waits until they land. It also waits while they are filed, from the time the card lands. A finding that names one of the pack's `pipelineFiles` is filed held,
with its `Cost to every card:` line, as **Move up to harm** files one ([Harm or self-heals](#harm-or-self-heals)).
Its `harm` P2 and P3 findings go on the self-heals list with the kind `harm`, and the reason names the cap.

Below the cap, a finding that names one of the pack's `pipelineFiles`, or a file under one, gets no follow-up. It goes
on the self-heals list with the kind `harm`, and the reason says that it names a pipeline file and waits there for you
as a real bug. An entry of the kind `harm` does not expire. On the Board's Self-heals tab you file it in a batch card,
or you click **Move up to harm** to file it as a held card of its own
([Self-heals tab](board.md#self-heals-tab)). When the standing kind `review-followup` is on, a finding that names only
files of its parent card's change, and no word of `auto.reserved`, gets a follow-up that is not held
([Standing yes](foreman.md#standing-yes)). A finding of that kind that holds a word of `auto.reserved` goes on the
self-heals list, and the reason names `auto.reserved`. If the finding cannot be written to the list, the card lands and then stops, as below.
A finding of a release fix card on a pipeline file still gets a follow-up. Conveyor holds it unless the standing
order lets it through. The matching finding of a legacy `review-land` retry on a pipeline file also gets a follow-up.
Conveyor files it unheld, whether `review-followup` is on or off. If the finding holds a word of `auto.reserved` or an
item of your profile, or if Conveyor cannot read them, Conveyor files it held. A held follow-up builds only once you
release it.

One follow-up holds all the findings of a card that are filed the same way. The findings that are held go in one
follow-up, the findings that the owner's standing order releases go in a second, and all other findings go in a
third. So a finding that is held never shares a follow-up with a finding that is not held.
A follow-up holds 8 findings at most. When there are more, the next 8 go in the next follow-up, in the order of the
review. The body has a `## Findings` section with one block for each finding, `### F1`, `### F2` and so on. Each
block has the lines `Finding:`, `Where:` and `Kind:`, and a `Why:` line when the judge found the finding outside the
card's change. The `Follow-up depth:` line comes once, after the section. When the parent has an attempts record, an
`Earlier attempts:` line follows it with the count of fix rounds on the parent and the last recorded approach
(`none recorded` when none is on record). In a public repository, Conveyor masks parts that the privacy check flags, or
leaves the line out if the check cannot run. A follow-up with one finding has that finding as its title,
cut at 200 characters. When the cut falls inside a word, Conveyor drops that partial word unless it is the only word.
When the cut leaves a backtick code span open, Conveyor closes it within the 200-character limit. It cuts the title
shorter if needed so the closing backticks fit, or drops the opening backticks when no text of the span is left. The
Board shows such a title as the finding's level (P0 to P3) as a chip, its sentence, and its file and line as code
([The Board](board.md#needs-you)). A follow-up with more is titled "Review follow-ups of #<parent>: <N> findings". It gets the
level label of its highest finding, and the area label of the parent, or else the area of the file that its first
finding names.

The land step lands the card first. Then it files the follow-ups of the card. If the commit reaches `main` but
Conveyor cannot write the `landed` line, it still tries to file the follow-ups before it blocks the card.
A card that does not land files no follow-up.

If Conveyor cannot file all of the follow-ups, it withdraws each follow-up that it filed. The change stays
on `main`, and the card stops with the reason "the card landed, but the engine could not file its follow-ups". The
review of the card is kept, with its findings. A later push of the change does not clear this stop: the Board and the
Foreman's blocked list keep the card blocked, with its reason.

If GitHub does not let Conveyor close a follow-up that it filed, the card does not stop yet. Its filing stays open, so
each issue that depends on the issue of the card waits. The loop tries to withdraw the follow-up again, and stops the
card when no follow-up is left open.

An issue with a `Depends on:` line that names the issue of the card waits while the card files its follow-ups, also
when a push has closed that issue. It also waits until the next read of the open issues after the filing ends, as a
read that began before then can show no new follow-up. A read that finds no open issues has no time of its own, so
Conveyor keeps the time of a read of all open issues that finds none in `issuesread.json` in the state folder. A
later read that finds none writes its time only when the kept time is not after the last change to the card records,
because a newer time frees no card then.
So a card with no GitHub issue that
depends on the issue is picked once its last open follow-up closes, also when no open issue is left. Without that file,
the card waits until each follow-up has landed or a later read finds open issues. When the filing fails, the issue waits
while the issue of the card is open.

If the machine or the loop stops while a card files its follow-ups, the loop stops that card when it starts again,
with the reason "the card landed, but its process was gone before it filed its follow-ups". The review of the card is
kept, and the issue is not picked again. The follow-ups that the card filed before it stopped are withdrawn, as when
the filing fails. A card blocked because its filing failed stays on the list of blocked cards, also after its push
and when it is old, until the card lands again or is closed.

A finding whose fix changes no behavior, such as a comment, dead code or a redundant check, has the mark `[cleanup]`
after its level, as `[P3][cleanup] file:line what`. A copy of an existing helper, parser, formatter, style or fact never
gets `[cleanup]`. A follow-up of `[cleanup]` findings alone is a cleanup, not a
bug: it does not get the pack's type label (`labels.type`), and its body has a `Cleanup:` line. Its review checks that the change keeps what the
code does. A finding with no such mark is a bug, so a follow-up that holds one gets the type label and has no
`Cleanup:` line.


The review checks whether each new test would fail without the fix. Outside core and risk, a missing or weak test is no
finding.
The build brief of a bug card tells the session to verify the cause and reproduce the bug
first. Before editing, the session checks any proposed cause against the code, writes or finds a failing case, and runs
it. Then it names the verified cause in its reply on a line `Cause: <file>:<line> <what is wrong>` and fixes that
cause. With the rule Only the Test step runs tests on, the brief asks for the cause check and failing case, without a
run. Each review of the card is shown the `Cause:` lines of the build's reply.

For repairs to a failed push or post-landing check, Conveyor runs the tests on main's code without the fix.
The failing cases must pass with the fix. Before the first review, Conveyor can count a whole test file that passed with the fix. If the review needs only
some cases, Conveyor counts those cases and leaves the rest for the Test step. The commit, staged files
and test command must still match the proof run. After an edit, a rebase or a fit onto a new main, Conveyor runs
the file again. It also runs the file again if the proof run failed, ran only some cases or the file has
`noCache` set in the pack's `test.files`. The Test step keeps its usual checks.

When the check proves the card's tests, the test files that failed without the fix, and whose failed cases pass with
the fix, are locked for the card's fix and test-fix sessions. A test file that passed without the fix is not locked. The paths go in `.claude/bugfix-lock` in the
card's worktree, and the `bugfix-test-lock.sh` hook refuses an Edit, Write or MultiEdit of them and of the lock file
itself. The session can still change the code. The build session is not locked. The lock file is not part of the
card's change. When the judge accepts a review finding whose own file and line are in a locked test file, that file is
unlocked before the fix round, so the session can correct the test. A finding about other code that cites the test as
proof, or an `UNPROVEN:` line, unlocks nothing. When main moved and the card's change conflicts with it, each
locked test file that conflicts is unlocked before the session that fits the card onto main, so the session can merge
it. A locked test file that does not conflict stays locked. When the Lint check finds a finding of the change in a
locked test file, that file is unlocked before the lint fix session, so the session can correct it. A locked test file
with no lint finding stays locked. When a blocked card asks you to unlock a test file, answer with
`conveyor.sh decide <card id> <decision>` and name the file by its whole path, as the lock holds it, then retry the
card. The retried card unlocks that file before each fix and test-fix session. A file name without its folders, or a
path in the card's question, unlocks nothing, and each other locked file stays locked. When a session changes a proved test file, the check runs again before
the next review or landing, and the card is blocked when the check does not hold.

When the repository is public on GitHub, a follow-up's finding is filed with each part the privacy check flags
replaced by a mark such as `<home path>`, and the issue says the text was masked. A last finding that the privacy check
flags in a line the card itself adds gets one more fix round instead of a follow-up.

## Tests

### Which tests a change needs

One card rule says which tests a change needs. The builder, the fix session and the review all get it, and the texts
that Conveyor and the Foreman write for issues follow it.

- **Core**: a path in the pack's `pipelineFiles`, or a path whose area rule file has the line `Core: yes`. A change to
  core needs a check that runs it through its real caller. A project with no `pipelineFiles` and no such rule file has
  no core.
- **Risk**: a secret or sign-in, a loss or wrong change of the user's data or files, money, or a command that runs
  without approval. A change to it needs one check, in any path.
- **All other work**: a feature adds no test. A bug fix adds one check, in a test that is already there when one covers
  the behavior. The builder runs the change one time to show that it works, and the reply says which run.

An issue that asks for a test in your own words gets it. A `## Done when` item names the behavior that a user or caller
sees, and asks for a test only in core and risk.

Outside core and risk, the review gives no finding for a missing test, a missing case or a test that could be stronger.
A test added without need is a P3 finding that says to remove it. A bug in the changed code, and a test deleted, skipped
or weakened so that a bug passes, are findings in each path.

To ask for more tests in your project, write that in `.conveyor/card-rules.md` or in an area rule file. Your rules win
over this one, for the builder and the review.

### A project with no tests yet

An empty project starts with `test.command` set to `""`. A card that changes only documents, settings in
`.conveyor/` or files such as `.gitignore` and a license can land without tests. Its Test step says that no test
ran because the project has no tests yet.

The first card that adds product code also adds a test, even when [the rule](#which-tests-a-change-needs) asks for
none: the Test step needs a test to run. With the rule Skip the Test step on, or when **Off with 1 card**
skips the step, only [the rule](#which-tests-a-change-needs) decides. Conveyor checks **Off with 1 card**
when it writes the brief and again when the Test step starts. The step runs and can send the card back for a first
test if, at that time, **Cards at once** lets more than one card run, another card is still in progress, or another
card landed after this card started. Another card that is blocked or closed does not make the step run.
A card that Conveyor picked but did not start, because Conveyor or the pick stopped, does not make it run either:
the loop blocks that card and gives it back before it picks again.
The card that adds the first test sets `test.command`,
`productPaths` and `test.full`, the full test command, in `.conveyor/project.json`. It sets `test.fileCommand` only when Conveyor has no runner for the test file
([Which tests a card runs](configuration.md#which-tests-a-card-runs)). If it is missing then, the reason names the file.
It sets `tests.patterns` if the default patterns miss the test. A Rust unit test inside a file under `src/` counts as a
test of this card and needs no pattern. If the unit tests of its crate run no case, the step fails.
The Test step reads these settings from the card's worktree, even for a card that adds only tests and settings.
It uses them for the card's tests and any hidden tests. The usual rules for skipping tests apply. If the command
is missing or the test cannot run or fails, Conveyor sends the reason to the builder. After the card lands,
Conveyor reads the settings from main.

When the build machine is busy, a card's tests, lint and project checks give way to the loop for CPU time.

A card's tests run before it lands. When some cases fail, and none of them is in a test file that the card's change
adds or changes, they run once more before any fix session. A card whose
re-run passes goes on with no fix, and the Board shows its Test step as "passed on re-run" (`conveyor/README.md`, The
test step). A case that failed and then passed on the re-run goes on the flaky-test record. When a test file that the
card's change adds or changes fails, the tests do not run again: the card goes to a fix session, and the file gets no
flaky entry. The card's Test step also runs the cases of that file that the flaky-test record keeps off. A file that was still
running when the Test step's time limit stopped it is not flaky: it runs once more, and a pass then adds no flaky
entry. A case that failed in it before the stop and then passed on the re-run still goes on the record.

With `rules.push` and `rules.pushbatch` both on, cards with or without an issue run only their own changed
test files before landing. This includes follow-ups and self-heals. Conveyor keeps passes from before review
and tests changes from a fix again. Before the push, it runs the batch tests and `test.checkCommand`.
Cards that repair a red main or fix a release run their usual checks and tests before landing.
A fix for a failed batch check must pass the check from the start of that batch.
Turning off batching does not cancel checks that a landing still needs before the push.
If Conveyor builds itself, run the loop from an install so it cannot load unchecked changes from the checkout.

A card's changed tests also run once before its first review when the pack has a `test.fileCommand` and main is
not red. A saved failure of `test.checkCommand` on this tree stops that run. Conveyor waits until the Test step
or the batch to run the checks. The run before review gets only the test files that the card's change
adds or changes. A card whose change adds or changes no test file has no such run, and its review starts at once.
If the run finishes and each failed case has the verdict `main` or `slow`, the card does not wait for main before
its review. The reviewer gets each case name and verdict. A `main` case also fails on main. A `slow` case ran out
of time in a test file the card did not change.
A main-red fix card for its own cases, or a Foreman Tests page repair card for the failing
file, does not wait for main: it goes to the fix path instead (a re-run if main moved, a fix round, or a block once
its fix rounds are used up or the failure repeats). When a failed case is a fault of the machine and the card's change repairs that fault (the
repair lane, `conveyor/README.md`, The test step), the review starts. If not, the card waits until the machine passes
its checks again. When the repair lane passes the failure, the card goes on as a card whose tests passed. When main
moved since the card's commit, Conveyor fits the change onto current main once per fix round. The card goes back
to review and tests if the fast resolver's merge needs review or a session changes files outside the docs
to resolve a conflict. Otherwise, a `card` verdict
sends the failures straight to the fix session. With no `card` verdict, what failed runs again on the newer main,
even when Conveyor could read no verdicts.
After the fix, the tests run again under the same rules. The review also starts if main is red after a wait,
including a wait for a test slot. The card's history on
the Board shows that run before the first review. The review right after a run that passes gets the run's test counts
and the changed lines that no test reached (`conveyor/README.md`, Changed lines no test reached). A card that starts from a kept review has no such run. Nor has the
one review of a blocked card's kept work that a card brings onto main after the review loop of that work ended, or a
review that is reused. A card that keeps only the findings of an earlier review has the run.
After a GO, Conveyor runs the tests again without another review when the fix changes only test files outside
the pack's `pipelineFiles` and adds and removes at most 100 lines in all. Conveyor checks for removed assertions,
deleted cases and new skips. A change to an expected value must be in a case that failed. If Conveyor cannot
verify the fix, or the fix exceeds those limits, the reviewer checks the fix alone.

The review after one or more test fix sessions in a row gets the cases that failed, the `git diff --stat` of what
those sessions changed, and their diff. The diff shows the changes to test files first, so a weakened assertion or a
skipped case stays in view when the diff is long. Later reviews do not get this part.

When the card's staged change stays the same, the Test step keeps each whole file that passed before review.
Its test line shows which run passed the file. If those passes cover the list, the step needs no test slot.
Other files on the list still run, including files from the Card Spine.
When that run gave a test file only its changed cases, the Test step does not run those
cases again, but it runs the other cases that its list gives that file, such as a case that a link names.
If a fix or a merge changes the card's patch, the tests run again. If only main moves, the step runs a file
again when main changed the file, an input it reported or a path that the test map or a link gives it.
A change to a shared helper or a path in the pack's `test.triggers` makes all those files run again.
List these paths from the repository root in `.conveyor/project.json`.

An issue can have hidden test files: test files that you store with `conveyor.sh hidden put`
([Commands](commands.md)), apart from the card's builder. When the card's own tests pass and its issue has such files,
also when the repair lane passes them, the Test step makes a separate worktree of the card's commit. It puts each file at its path there and runs it with the
pack's `test.fileCommand`. The builder's worktree gets none of the files, and the brief and the card rules do not
name them. The card's test line gets `hidden`: the commit that ran them, the `git patch-id` of the change, each
file's path, sentence, exit and seconds, and whether all passed. The full output of the run goes to
`hidden/<issue>/runs/<card>.log` in the state folder. When the step cannot write that output, the card stops and
nothing lands. A hidden file that fails is a failure of the Test step, with the
same fix rounds and the same limit. When a fix round leaves the change as it was and the same file fails the same way
on the same `main`, the card stops at once, as it does for its own tests. A file that `put` replaced with different
bytes is a new file here, and it gets the next fix round. A `put` that keeps the same file bytes, such as changing
only `--says`, keeps the same failure signature, so the card still stops. The fix session gets only the line "A hidden
test failed. It checks: " and the sentence stored with the file: no file name, no test name and no output. The step
runs each file as it was when the step started, with its own sentence, even when a `put` replaces it during the run.
An issue with no hidden file sees no change.

When Conveyor splits an issue into parts, the hidden files of that issue run only in the Test step of the last part.
That is the part whose Test step starts when each other part has landed, is already done on `main` or was shut. A
part whose Test step starts while another part is still open runs no hidden file. The last part runs them on its own
commit, which has the landed parts under it, and a failure there is a failure of that part's Test step. When a slice
is cut from the last part after its hidden run, the slice runs the hidden files again. Each part keeps its own run in
its test line and in `hidden/<issue>/runs/<card>.log`, under the number of the issue that was split.

Hidden files are a pilot and not a security boundary. Conveyor does not stop the builder from reading the state
folder, so a builder that looks for the files can find them. The pilot does not block that read: it only marks it.
After each build or fix session, Conveyor searches the session's output for `hidden/<issue>/`. When it finds that
text, the `hidden` record of the next Test step has `seen: true`. When the card is blocked before that step and its
last hidden run did not already record `seen: true`, its `blocked` line gets that `hidden` record with `seen: true`.
When the last hidden run already recorded `seen: true`, the `blocked` line has no `hidden` field. At landing, Conveyor compares the `git patch-id` of
the change that lands with the `patchId` of the card's last hidden run. When they differ, the `landed` line gets
`landedDiffers: true`. A rebase onto a newer `main` that leaves the change as it was keeps the same patch-id. The
Board shows each run in the Card Inspector's Tests row as a **Hidden tests** pill
([The Board](board.md)).

Each failing case shows where it failed when the output has a stack trace after its failure line. Its line ends with
`(at <file>:<line>: <that line's text>)`. For a JavaScript stack, this is the first frame of the stack that is in a
file of the checkout. For a Python traceback, it is the last such frame. So an assertion with no message of its own,
such as `assert.ok(false)`, still shows the line that failed. A failed file whose output names no case, such as a
Python `unittest` file, shows the place of the first stack trace in its output. The push check and a release's suite
show the same, and a failed push check gives the place in its reason. The text of a line is not shown when the path
to its file goes through a symbolic link. The tests need no change for this.

The test fix session gets the failing cases first, each with its file and the place where it failed. Then it gets the
path of the whole test output, and the parts of each failure that the end of the output can lose: the expected and
actual values of a case, and the end of the output of a failed file that names no case. It also gets which cases fail on
main too, and the files that did not run. This part is at most 6,000 characters. Then it gets up to 40 lines from the
end of the raw output, at most 4,000 bytes. If Conveyor could not identify a failure, it sends up to 200 lines,
at most 20,000 bytes. A fix session that continues the card's last session gets the same text without the card's prompt, if
that session still holds the card's prompt in full. If that session was compacted, or it got a different card prompt,
the fix session gets the card's prompt again too.

A card gets up to 3 fix rounds for the failed tests of its change. Each round gets the failures of the test run before
it. When a failed run repeats one from before an earlier test-fix round on the same base commit and `main`, with the
same staged change and the same failing cases and output (and no flaky verdict, timeout or host failure), the card
blocks at once with a reason that starts `the changed tests failed again the same way as before an earlier test-fix
round`. When the tests still fail after the third round, the card is blocked with the reason `the changed tests failed
again after their 3 fix rounds`.

A retry of a card blocked in its test step (with either of those reasons, or with `the changed tests gave no result 3 times in a
row`) starts at the tests, from the kept patch. It runs no build session and no review before its first test run. A
test that fails again gets a test fix session and the same review checks as on any card. The retry starts so only when the card's last
review gave a verdict and the issue text is the text that review read. When the issue text has changed, the card runs one
session and a review. A card blocked in a fix session also runs one session and a review. When the kept patch no longer
applies to main, one session brings it onto main, and a review follows. When the issue's section `## What customers or
staff will see` has changed since that review, the card is built from nothing. If you added or edited a
`Visible change approved:` line with a condition since that review,
the card first runs one review of the kept patch, with no build session. This is so only when the rest of the issue
text is the text that review read. When the issue text has changed outside the approval lines too, the card runs one
session and then a review.

A card with no GitHub issue that blocks only because Done-when items are not met does not get an automatic retry. It
goes straight to Needs you with the open items and the `conveyor.sh decide <card id> --accept-unmet <items>` command
that accepts them. Once you accept every open item, a retry runs no build session: it starts at the tests on the kept
patch and runs one review after them. If another item stays open, a new Done-when item was added, or the kept patch no
longer applies cleanly to main, one session runs instead. A Done-when block that also has a missing item line,
placeholder evidence, or an unnamed `TODO` or `[VERIFY]` mark keeps its normal retry.

A case that fails again runs on main. When it fails there too, Conveyor checks whether main or the machine is at
fault. A file in which the test runner found no tests (jest's "No tests found", for example) does not run on main.
Its failure stays with the card as a selection error, and no "Main is red" card opens for it. Main is at fault only when an input of the case's test file changed since its last recorded pass, and a
control passed in the same run, no control could run, or a change on main explains the case (below). The controls are the test files that the pack's
`test.control` names. When all the controls fail, Conveyor checks each case alone. Main is at fault for a case when a
change on main changed its test file, or a file that the test map links to it, after the last landing whose tests ran that
case. Otherwise the
machine is at fault: no "Main is red" card opens, and the loop picks no new card. The Foreman gets one wake that names
the files and the cases that fail. The cards with that failure wait in their Test step, "waiting for the machine". The Board shows
that step as "tests held: the machine", not as failed. When those files
pass on main again, the loop picks again and the waiting cards run their tests again (`conveyor/README.md`, The test
step).

A case that failed and then passed goes on the flaky-test record. A case that fails in a card, passes on main and is
in a file the card does not change counts as one entry too, with the card as its source.
`conveyor.sh flaky add <case> <source> <note>` adds an entry from outside a card. A case with entries from three sources within seven days gets one issue, "Flaky test:
<case> fails at random". When an open flaky issue of the same area holds fewer than 10 cases, the case goes on that
issue instead, as a comment and a Done-when line. A new issue for a later case of the area is titled "Flaky tests:
<area>". Until that issue closes, card test steps keep the case off. The full test suite still runs
it. The Board's Health panel has a "Flaky tests" line (`conveyor/README.md`, Flaky tests).

When 3 different cards are blocked for the same reason within 30 days, Conveyor files one held issue, "Repeated
block: <reason> (<n> cards in 30 days)". In the reason it compares, Conveyor puts `N` in place of numbers, paths,
commit ids and card ids.
For a failed session, Conveyor also compares the full error shown after `session failed (exit <n>):`.
Blocks from the Done-when check are compared by the first failure listed after the opening words, not by the opening
words themselves: a missing item line, an unnamed mark, or the start of a not-met reason (`conveyor/README.md`,
Repeat issues).
The issue names each card, its issue and its cost. Fix the cause once, then close the issue. While it is open, more
such blocks file nothing. A block that waits for the owner's yes is not counted. A card stopped at its card or issue
dollar limit ("stopped at the dollar limit") is not counted. A card blocked because its process
was gone ("its process was gone: the machine or the loop stopped") is not counted, also with a note that its comment
was not posted: a reboot or a stop of the service caused it (`docs/setup.md` says which cards Conveyor gives back). A
note that its change could not be kept is counted. A block of a session that made no
change and said why in its last reply is not counted: the reply gives the cause of that card. A block stopped at a
dollar limit ("stopped at the dollar limit ...") is not counted: it enforces your card or issue limit. At most 3 such
issues are open at a
time (`conveyor/README.md`, Repeat issues). In a project that is not the plugin's own repository, Conveyor files no
issue in the project's repository. It writes a plugin-problem note in place of the issue. The Board's Plugin problems
pane shows the note, and you can file it in the plugin's repository or dismiss it. A Board that reads a separate build
machine shows the build machine's notes too.

The full test suite of this repository, `.conveyor/test-full.sh`, runs each area file under `conveyor/tests/`. It
does not run the whole engine test, so each engine case runs once ([releases.md](releases.md)).

The whole test on main runs only for a project whose pack names `test.main` (`conveyor/README.md`, The whole test on
main).

## Landing

With a GO, a card lands in the same Test step if each failed case has one of two verdicts.
`main` means the case also fails on main. `slow` means the case only ran out of time and the card did not change
its test file. Conveyor adds a flaky sighting for each `slow` case. If the card changed the file, it must fix the timeout.
A file limit counts only when the runner reports a result or a timeout for every case it selected.
An unnamed stop, a Test step timeout
or a file left untested prevents this landing.
The same applies if the last allowed review leaves no P0 or P1. The card skips the wait and a second review.
If changed tests stop early and all the failures also occur on main, the card goes to review
without another test run when main is red. After GO or a last review with no P0 or P1 left,
Conveyor runs the selected tests past the first failure, including later cases in the same file.
If the run times out or still leaves files untested,
the card waits for main to change.
The landed record and the pull request name each case, for example
`Tests: landed with a.test: one (fails on main too), a.test: two (ran out of time)`.
Main's fix card must pass the cases it repairs. If the change also breaks a case, the card goes to a fix round
for its own failure. A release still needs every test to pass.

Every card lands alone, with its own commit on main ([One card at a time](#one-card-at-a-time)). Cards that share a
file land in turn. A card whose change still applies
to a main that moved keeps its review and its passes, with no second run. If only Markdown files conflict at
landing, Conveyor tries the fast resolver once. Even if the merge needs another review, the test pass stands
when the change outside Markdown stays the same (`conveyor/README.md`, Same-file cards).

A ready card lands first. A card is ready when its review gave a GO and its tests passed. It does not wait for a card
that changes the same files and is still in its tests or its fix, even when that card was picked first. When two cards
are ready, the card that became ready first lands first. The other card is then put on main with the change that
landed. When its change applies there, its review and its passes stand, even when the landed change uses the
same test files. Two changes that
each passed alone can fail together. That failure shows on main, as main red, and the main-red fix card fixes it.
If the resolver cannot merge the changes, a code file conflicts or the card hits a second conflict, Conveyor
starts a rebuild session. A card that you ordered to land with `retry --land` has no such rebuild and no limit on
conflicts. At each conflict that the resolver does not merge, a session brings the change onto main, and Conveyor
reviews the merge again. While a card in the `order` list holds the files, a card outside the list waits for it.
So the Board shows a ready card as
"waiting on card" only when the other card became ready first or is in the `order` list. When a card starts its Test
step, the cards that wait on its files and are not ready get their places in turn, and each waits on the card before
it. A ready card gets no place when it has the same place in the `order` list as that card (or neither is in it). A
card that already has its place keeps waiting on that card, also when you put it earlier in the `order` list later,
until its own tests pass: then it goes past a card that is still in its tests and has the same place in the `order`
list (or neither is in it). It does not go past a card that is earlier or later in the `order` list.

Each time a landing is refused, the card's records get a `land` line with the result `refused`. Its `reason` is
`stale` (main moved and the card needs a pass), `passed` (an ordered or ready card went past it), `release`
(a release run is under way), `redgone` (the other open card that held a failing main-red case closed before
landing) or `contract` (the persisted-contract check refused the commit). Its `sec` is the
seconds from the start of the land step. A card that lands on its
first try has no `refused` line.

When main moves after the tests pass, Conveyor fits the change onto main and lands it under one lock. No other
card can land between those steps. The change must add and remove the same lines. After a clean three-way merge,
Conveyor checks that the merged files parse. If one fails, the card goes to a fix session.

The card keeps its passes for lint, product checks, the project's checks (`test.checkCommand`) and tests. It needs
no room under the card cap to land. The `landed` line names the commit the tests ran on in `passedOn` when that
commit differs from the parent of the new commit. Older records can show a refusal with the reason `turn` or `stale`.

When the batch will run the project's checks, Conveyor checks that the files parse before landing even if main
has not moved. Otherwise, if Conveyor fits the change before it takes the landing lock, it checks what changed
on main. It runs
`test.checkCommand` again if main changed a file under `.conveyor/` or a file the command names.

With batching off, when `passedOn` differs from the parent, Conveyor checks main in a separate worktree. It runs lint on files
changed since the last run, the product checks and `test.checkCommand`. It runs no test files. The checks use
no card slot and hold up no landing. If more cards land during the run, one run follows on the newest commit.

Conveyor queues one main-red fix card for the failed checks that no open card covers. Its brief includes
the output and the landings since the last good run. If the run cannot start or stops early, see Health and the service
log. The next landing starts the checks again.

The same rule applies to a split part once it passes any hidden tests it owes. The last part must run them with
the other parts on main. A card that passed the push checks keeps its pass too. The pre-push hook still
runs at push. If main already holds some of the card's lines, the card goes through the conflict steps and its
tests run again.

Each time a card's change is put on a main that moved, the card's records get a `fit` line with the result `ok` or
`failed`. Its `fitKind` is `clean` (the change applied as it is), `threeway` (a three-way merge with no conflict),
`judge` (the fast resolver) or `session` (a fitting session). Older records can also carry `union`. Its
`sec` is the seconds the fit took. A fitting session that leaves a conflict-marker line (`<<<<<<< `, `=======` or
`>>>>>>> `) in a file that conflicts fails: the `fit` line says `failed`, and the card is blocked with a reason that
names the file, before lint.

A fitting session can end with no change against main. Main can already hold the card's change, for example when
another card landed the same change. Conveyor then checks the card's own proof on main's code as the session left it.
Each test file of its own that the card's change adds or changes must be on main, hold each line that the card adds
to it, and pass there, each file alone through `test.fileCommand`. A shared helper or stub in a test folder is not
such a file. When Conveyor can name the cases that the card adds or changes in a file, only those cases run: shell
`t_<case>` functions, Python `def test` functions, and JavaScript or TypeScript `it(` or `test(` cases. A file whose
run skips all of those cases, or finds none of them, does not count as a pass. A file with no case that Conveyor can
name runs whole. Main's copy of each page (`.md` or `.rst`) that the card's change adds or changes must hold that change,
under the same heading, with the lines between the heading and the change, and the line after the change, as the card
left them. So a line that the card deletes must be gone from main too. A change on main to another section of the
page, or to the later lines of the change's section, does not count. When the card has Done-when items, the `D<n>` lines of the card's last reply that passed the Done-when
check must pass that check again. When all of these pass and `main` is still at the commit they ran on, the card ends as
`closed`, and its issue is closed. The reason starts with "Main already holds the card's change" and names the test
files that passed. If `main` moved after that check, Conveyor blocks the card instead, with a reason that says
`main changed after that check`. When one of the checks fails, the card is blocked with the reason "fix: the session
that brought the card's change onto main lost the change", and the reason says what failed. A card with no test file of
its own is blocked with the reason "fix: the
session that brought the card's change onto main left no change", unless its Done-when check fails: a Done-when check
alone does not show that main holds the change. A main-red fix card
does not use these checks: its cases run again on main, as for a main-red fix card whose build session makes no
change.

Each fit starts with a `start` line with `of` `fit`, before its `fit` line. Each lint run starts with a `start` line
with `of` `lint`, before its `lint` line: at the review gate (including the run after its lint fix), and at the landing gate.
When no review has stood for the card yet, that line also holds `before` `review`. These lines
name the fit or lint work the card runs before a review or between its review and its Test or Land step. The card stays
in its step: `stop`, `shut` and the stuck check read past these lines. The
`start` line of the Test or Land step holds `waits`, the waits since the line before it, as a `review` line holds its
judge wait.

During the fit check, lint or a wait after a passed review, the Board shows "Test: getting ready" if the Test step
is still to come. If the Test step ran after the last review or the rule **Skip the Test step** is on, the Board
shows "Land: getting ready". Build stays done. The
card's row names the review that passed ("Review 3 passed") and what the card does: "Checking that the change still
fits main" from the fit's `start` line until a line after its `fit` line, "Lint" in the same way for the lint, "Waiting
for" room under the card cap or the release, from a `start` line of the Test or Land step with
`waitFor`, or "Waiting on a card that changes the same files" while the card waits at its claim after a `start` line
of that step with no `waitFor`. A lint before the card's first review shows "Lint" on the step the card is in, with Review still to come.
A card that built and has no such line now, such as an older card, shows "Between steps"
([Card steps](board.md#card-steps)).

When the change does not apply to `main` at the landing, the card builds it again on `main` (or ports it), from a
`start` line with `of: "rebase"` until its `rebase` line. That `start` line's `reason` names the files that conflict
and the issue or card that changed them on `main`, such as "Conflict in a.txt with #5". On the Board, the card
is back in Build: the Build step shows "Build: rebuilding after a conflict" in the warning color, and the row and the
timeline show "Back to Build" with that reason ("The change conflicts with main" when the line names no file).

`conveyor.sh history records <card id>`, or `conveyor.sh history <card id>`, prints the card's record lines, its `land` and `fit` lines among them.

### One card at a time

Each card lands alone. One card at a time lands, with its own commit on main and its own `landed` line. Two ready
cards with no shared file land one after the other. The pack setting `landBatch`
is no longer used: a pack that still has it loads with no error and lands each card alone, and `conveyor.sh doctor`
prints `note: landBatch is no longer used` until you take it out of the pack.

## Push

By default, Conveyor lands each card and pushes when you press
[Push landed](board.md#push-landed-and-run-full-test-suite). Turn on the Rules tab's **Push on landing** rule,
and the loop starts pushes after landings. Each push goes through the project's own pre-push hook.

One push worker runs beside the loop for each project. It checks for landings and rule changes once a second
even when a pick takes a long time. If more cards land during a push, the worker checks them together when
that push ends. Push now uses the same lock. A loop that runs from a checkout keeps pushing until a restart
is due. The loop then keeps picking until the current push ends.
The next push waits up to five minutes for the restart. If the restart still has to wait, the current worker
can push. The new worker keeps the retry time and batch hold.

The push closes the issue of each card that it carries. With **Push on landing** off, the issue of a landed card stays
open until you push. The Board and `/pulse` show it as "landed, not pushed", and the queue does not list it. A parent issue, such
as an issue that **Split large issues** split, does not wait for the push. The loop closes it when each of its parts
is closed or landed on main, and it removes the hold on it. A part that landed with Done-when items not met keeps
the parent open while the part is open.

Before the loop pushes main, and before Push now, Conveyor runs the test files changed by the
landings since the last push and those that failed in that push. For each card without an issue that left
its tests to the push, Conveyor also runs the test files linked to its changes. When more than one file must run,
the pack sets `test.fileCommand` and more than one test slot is free, the
files run side by side, each in its own process on its own test slot. With `test.cache` set to `"manifest"` and
`test.fileCommand` set in the pack, Conveyor skips a file that passed on a card, in the full suite or before a push
if the command and inputs still match. Conveyor can keep a pass on the first try even if another file failed.
A file with `noCache` set to `true` cannot use a kept pass.

At the end of the run, Conveyor lists each file whose pass it could not keep and gives the reason.
In **Tests**, the **File Explorer** header shows **Passes Not Kept** for the last run with the cache.
Each new kind of fault goes on the [self-heals list](#harm-or-self-heals).
If an input changed during the run and Conveyor could not keep the pass, it queues the file for one more try.
The loop retries it outside the push, only when a test slot is free and no card or push waits for one.

With batching on and `pushbatchtests` set to `all`, every test file runs. After the files pass, Conveyor runs the batch checks once.
This run never runs a test runner or the whole suite. After all the files finish, Conveyor runs each failed file
once more, alone, on the same commit. A file that passes the second time counts as passed. Conveyor adds it to
the flaky-test record, handles its flaky issue as for the pre-push hook below and names it on the pushed line.
For each file that fails twice, Conveyor first reads the record of failed tests on main. If the record has each
failed case and an open fix card for it, no search runs. The push line names the landing, when it is known, and that card,
and the file gets no second fix card. Otherwise Conveyor runs the file on the commit before the oldest landing in the push.
If the file fails there too, no landing in this push broke it. If it passes, each further run halves the landings that
are left, so 21 landings need 6 runs at most. If a landing took the file or its failed cases out and a later one put them
back, Conveyor searches only the later landings. It does the same after a landing that the record names as the fix of
those cases. If the file broke twice in one push and the record has no fix between, the push line can name the earlier
landing. When other commits follow the named landing, the push line says "if it broke only once since the last push".
The fix card names that landing too, unless one of those commits changed a file. Then the fix card names no landing, but
it still links the test file to the files that the landing changed. If the pack sets a
[Card Spine](configuration.md#the-card-spine) (`test.cardSpine`), no fix card adds links.
If an open fix card has the whole file but not the case that failed now, the search runs
and that case gets its own fix card.
A case that ran out of time gets the same time limit in each run. If a run cannot start, the push line says why the
landing is not known. A run has only the failed cases if `test.fileCommand` can run a case by name. As each run starts
and after the last one, Conveyor looks at main. If a later landing changed the test file, or the fix card of a failed
case landed, the search ends, Conveyor files nothing, and the push starts again on the new main. A fix card of the whole
file counts only for the cases that had failed when Conveyor filed it.
The next push runs the failed and unfinished files and the test files that later landings changed.
For each later card without an issue that left its tests to the push, it also runs the files linked to its changes.
Other files that passed stay out, even if they passed on the second try or the run
used `all`. The push panel and log show the counts. A second failure keeps the passes that still apply.
When the push reaches the remote, Conveyor clears this record. For tests before a pull request merge,
Conveyor clears the separate record when the pull request merges.
Before an idle merge or during release preparation, Conveyor skips files that passed before the push
on the same commit. It still runs files that failed in the last merge attempt.
After all searches finish, Conveyor files one main-fix card that names the failed tests and the landings
it found. If Conveyor refuses a file, such as a shared helper, it reports why and records the other tests.
If the search stops early, the next push tests the files again.
Before Conveyor starts a fix card for a failed push, it checks main again. It makes no new card for a test file that
a later commit changed, or when a fix card for one of its failed cases landed after the failed commit. The next push
runs that file again. If the landed fix card had only other cases of the file, the failure keeps its own fix card.
If Conveyor does not know which cases failed, a landed fix card for any case of the file counts.
While another fix card for the file runs, Conveyor starts no second one. If that card closes or blocks and the file
is still not repaired, the failure gets its own fix card.
After it files the card, Conveyor holds the push until main changes. If a fix card for a failed check or test file is
running then, the push also waits for that card to land, close or block. With Push after a combined test run on,
the batch also waits while any fix card for a failed check or test file is open. A blocked fix card stops
holding the batch if a later landing changes a failed test file or a file that the failure record links to it.
An unrelated landing leaves the hold in place.
Once no fix card holds the batch, Conveyor checks main when the batch is due, even if you fixed it by hand.
After each successful push, Conveyor checks the current cases of each blocked fix card that nobody took again.
It closes the card if each test file passed in that run or has a kept pass valid for the pushed commit.
If the last open fix card lands, the loop pushes at once, even if the batch is not due.
The Health panel and Needs you name the main-fix card as they do for a "Push
blocked" card. When a run of every file failed and you then set `pushbatchtests` to `linked`, the next push runs the
files that `linked` selects on the same commit. Push landed skips the file run. With batching on or deferred
checks due, it still runs the batch checks on the commit the full suite tested. Push anyway runs no test file and no
batch check ([`push-anyway`](commands.md)). The file run
needs `test.fileCommand`, or a `test.list` form that can give the test command one file. Without them, the push goes
on without the run. With `push.check` off, or the Rules tab's **Test before a push** Off, the push goes on without
the run too ([Which tests a card runs](configuration.md#which-tests-a-card-runs)). These two do not apply while the
Rules tab's **Push after a combined test run** is On or a landing still needs deferred tests. Then the run always runs before the push, and when it cannot run
one file, the push is held. If a landing put off its tests and project checks, the reason names those checks
even if you turned the rule off during a Markdown rebuild. If Conveyor cannot read the pack, the landing records or the commits to check,
it reports the error and holds the push. The last tested commit stays the same.

Each push writes the pre-push hook's output, as it comes, to a log of its own: `pushlogs/<time>-<process>.log` in the
state folder (`conveyor.sh state-dir` prints it). Conveyor keeps the newest 20 logs. Push now also writes the path of
its push's log to `pushnow.log` in the state folder. While a push runs, the Board (under Push now) and `/pulse`
(under the belt) show the commit and what runs. Before the tests, look for "Getting the worktree ready",
"Choosing the test files" and "Checking which test files can be skipped". After the tests, **Checking failures**
runs each failed file alone. **Finding the cause** looks for the landing that broke each file that failed twice.
It shows the number of the run, the most runs the search can need, the commit under test, and the time of this run beside
the time of the whole search.
Next come the wait for the push's worktree,
dependencies and test slot, the pre-push hook, the end of `git push`, or, after the remote has the commit, the wait
for GitHub. They also show the push's process, when that part started, the time it has run and the newest line of
the pre-push hook's output. When that output has a runner's `N/M passed` line, they show that line. When the
push's process is gone and the push did not end, the Board shows "No sign from the push. Its process is gone."
In the terminal, `/pulse` marks the push as stale. Both `/pulse` and Push & Checks show the log path. When the
push ends, they show if it passed or failed. A failed push shows the failed test (from a `FAILED <name>` line of the
output, else the pre-push hook) and the path of its log, on the card too. When the remote still does not have all of
main as it was at the end of the push, or Push now started no push, they say so. A push by hand that puts main on
the remote removes the "ahead" text.

A push can fail after its commit is on the remote, for example when the update of the pull request fails. Its cards
then stay at the push step. When their commits later reach the remote's default branch in another way (you merge the
pull request on GitHub), the push worker or Push now marks those cards pushed with no push. With Land as
`pr`, each card names the pull request that merged it.

A push that fails is one of three kinds:

- `check`: the pre-push hook failed (typecheck, tests, lint), or a test file failed twice before the push.
  The loop waits for main's commit to change. A batch also waits for each fix card to close or land, unless
  a landing releases a blocked card as described above. When the pre-push hook failed, Conveyor makes
  a fix card with no issue, titled "Push blocked: <check> fails on main". The loop starts it before the queued cards,
  and also when the cap is reached, as it starts a "Main is red" card. When that card lands and no other matching
  fix card is open, the loop pushes at once, even if the batch is not due. If origin has the blocked commit before
  the loop starts the card (you pushed it yourself), the loop does not start the card. When Push now fails the same
  check on the same commit and the fix card is blocked, Conveyor keeps that card and makes no second one: retry it.
  When main is red at that commit and its "Main is red" card is blocked, the new fix card takes its place, and the
  blocked card closes as replaced, and `retry` of it changes nothing and says so. Needs you and the Foreman's
  wake show the block only when you must act: when it has no fix card, when no loop is running, when the loop is
  paused and has not started the fix card, when the loop runs with `--only` and has not started the fix card (such a
  loop starts no fix card), when its fix card is blocked, closed or gone, or when it landed and the rule Push on landing is off. Then they name the fix card, and Needs you shows the
  hook's last lines. The Foreman's wake and `conveyor.sh foreman status` show the last lines of each test file that
  failed, in the run before the push or in the hook's output, up to 2000 characters, on one line. When the hook's
  output names no failed file under its own `== <file>` line, they show the last lines of the whole output. While the fix card is on the belt, the Health panel on the Overview tab names it in the Last push row.
- `transport`: git, the network or the remote failed. The loop tries again every `tunables.pushRetry` seconds. Needs
  you shows it once a retry fails too.
- `timeout`: the pre-push hook stopped its own checks at its time limit, so the check it stopped gave no result. Conveyor reads
  this from a line `<name>: over budget: killed at <n>s` in the hook's output, or from the hook's exit code 124. The
  hook can print the check it stopped as `FAILED <check>` or `RED <check>` on the last line before that line. When no
  other check is named as failed, the push is a time-out. Conveyor names no check and makes no fix card. The loop tries
  the push again as it does for `transport`, every `tunables.pushRetry` seconds, when your push rules let it push. In
  `conveyor.sh health`, `pushError.kind` is `timeout` and `pushError.timeouts` counts the time-outs in a row on that
  commit. The Foreman's wake says that the push ran out of time, with the host load when the line gives it. The wake does
  not say whether the push runs again. While the loop runs, it asks you for nothing. When no loop runs, the Foreman's
  no-loop item asks you to start the loop. After the third time-out in a row on one commit, the wake says once that the machine is too busy for the push checks. When another check is named as failed,
  the push is a `check` failure, as above. It names that check, not the check that the hook stopped, and its fix card
  is for that check.

With the rule Land as set to `pr`, Conveyor reads the branch `conveyor/landing` on the remote after `git push` and before
it opens or updates the pull request. When that branch is not at the pushed commit, for example when a `pushurl` sends
the push to another repository, the push fails as `transport`. The reason names the commit the branch is at and the
commit it must hold. Conveyor makes no pull request call, and the push is still owed.

When the pre-push hook fails and its output names test files as failed, Conveyor first runs each of those files
alone, once, on the same commit, with `test.fileCommand`, as a card's Test step runs a file. When each file passes
alone, Conveyor pushes the same commit again, once, through the hook. The hook then also runs the checks that its
first run did not reach. When that push passes, Conveyor records the files as flaky. It adds a comment to each
open flaky issue for those files. It files one new `flaky-test` issue for the remaining files. The rule
`rules.flakyheld` in the control record is off at first, so the loop can pick the new issue. Turn it on to hold the issue
(`conveyor.sh control flakyheld on|off`). The Foreman's wake and the card's Push step on the Board say
"flaky: passed alone". The Foreman's wake also names the issue. It says "held for the owner" only for an issue that
the control record holds when the Foreman reads it. After `conveyor.sh control release`, the issue is not held.
`conveyor.sh foreman status` reads the hold the same way. When a file fails alone too, the push stays blocked as a `check` failure. The push also stays
blocked when the hook prints `FAILED <name>` for a check that is not one of those files, or names no test file.
Files that [`push-anyway`](commands.md) skipped do not run alone and do not block the push.

When a file's last issue is closed, Conveyor leaves it closed. The new issue lists the file with the line
"Flaky again since its fix #N." Use that link to read the previous fix.

The Tests page shows "Flaky again since its fix #N" when two different sources report the file as flaky within
seven days and the latest report comes after issue #N was filed. A card, a push and a full test run of one commit
each count as one source, however many cases of the file failed in it.

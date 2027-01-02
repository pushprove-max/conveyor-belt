# Conveyor

## Control

`conveyor.sh control [<action>]` changes the control record; with no action it prints the record. When an action
succeeds, it prints one line on stdout, `conveyor: control <action> <arguments>: saved`, and exits 0. A note, such as
the line of a hold on an issue with a card in flight, goes to stderr. To see the record after
the change, run `conveyor.sh control`. A refused action prints nothing on stdout: its error is on stderr. A new project starts
on the values in `conveyor/lib/control-defaults.json`; a record keeps each value it sets.

`conveyor.sh control pause [--for <duration> | --until <UTC|HH:MM>]` sets `mode` to `"pause"` so the loop starts no new
cards while cards in progress finish. `--for` accepts `<N>m` (1 to 1440) or `<N>h` (1 to 168). `--until` accepts a UTC
time `YYYY-MM-DDTHH:MM:SSZ` within 7 days, or `HH:MM` for the next UTC time of that clock hour. A timed pause saves
that UTC ISO-8601 time in `pauseUntil`. Plain `control pause`, `control resume` and `control stop` clear `pauseUntil`
to `null`. At the start of a pick, when `pauseUntil` has passed and no sign-in pause is active (`signin` is `null`),
the loop sets `mode` back to `"run"`, clears `pauseUntil`, and logs `conveyor: timed pause ended at <time>; resuming`.
A timed pause never clears a sign-in pause.

`conveyor.sh control hold <issue>...` puts issues on the held list of the record. When Conveyor reads the open issues
and an issue is closed, its number leaves the held list when an open issue has a higher number. A number above every
open issue stays: that issue can be newer than the list. If you hold or release an issue after Conveyor started that
read, no number leaves until the next read. A closed issue that is opened again comes back held if Conveyor read the
open issues while it was closed, another open issue had a higher number, and no hold or release ran after that read
started. Otherwise, an issue you released stays released. Release a held issue again to build it. When your
`conveyor.sh control release <issue>` releases a held issue whose prior cards all ended shut, Conveyor moves those shut
cards to the retried file before waking the loop so the next pick starts a new card. An issue with an open, blocked,
landed or already-fixed card keeps its card record as it is.

`conveyor.sh control cap <1-100|off>` sets the card cap: the most cards on the belt at once (Cards at once on the Rules
tab). A lower cap removes the lanes past it. With `keep` after the value, a cap that would remove a lane with kinds
changes nothing and names that lane. The cap counts every card of the project on the belt, a card of `conveyor.sh land-branch` too, in any step: its brief, build, fix, review (with the
judge), Test step or any wait. The only cards it leaves out are those that land or push, or have landed or pushed, and those that wait
for your answer to [a decision](../docs/cards.md#a-decision-the-build-asks-you), up to `max(4, cap * 2)` of them. When
you answer, the card waits until the count is under the cap before its build session goes on. A
card that waits at its landing claim on another card still counts. A card whose landing fails
counts again at once. Before it runs its checks or a session again, it waits until the count is under the cap and
prints that it waits for room. The fix card of a red main does not wait: it goes on at once. `conveyor.sh shut`
ends a card that waits for room. `conveyor.sh control stop` ends it too, but not a card that has filed the slices of its issue: that card goes on after the stop and finishes. A card that waits on such a card at its claim can lend its room to it: when its own
wait ends, it waits for room in the same way. The loop starts no card until the count is under the cap, so for a short
time the belt can hold more cards than the cap. The machine's test slots (the host file's
`testSlots`) limit tests apart from the cap. These waits count:

- a wait at the landing claim on a card that changes the same files,
- a wait in the Test step for main to change, when main is red.

Each card lands alone, with its own commit on main ([One card at a time](../docs/cards.md#one-card-at-a-time)).

A card that waits for its seat's CLI counts against the cap too. The loop picks a new card only while the count is
under the cap, so waiting cards use up its space. Two picks go past a full cap: a card that others wait on, once
`retry` has given it back, and the fix card of a red main. The machine's cap (`cap` in the host file) counts every card of
each project that builds, reviews, tests or lands, and leaves out the waiting cards. A card that waits for room under
the card cap goes on only when the machine's cap has room too. `conveyor.sh foreman status`,
`/pulse` and the Board give the count of cards against the cap.

`conveyor.sh control lanes '<lanes>'` sets the kinds of card that each card at once can start (Lanes on the Rules tab;
docs/configuration.md, Lanes): a JSON array with Card 1 first, each lane an array of kinds in their order, `[]` for an
open lane. With `from '<was>'` after the lanes, it sets them only while the record holds the lanes `<was>`.
`conveyor.sh control lanes edit '<lanes>'` changes only some lanes: Card 1 first, each item a lane's kinds, or
`null` to keep that lane. Each lane past the list stays as saved too. The Rules tab sends its Lanes changes this way.
With `from '<was>'` after the lanes, an edit also changes them only while the record holds the lanes `<was>`. `conveyor.sh control lanes lend on|off` sets what a lane with kinds does while the queue has none of its
kinds: it starts the next card of any kind (on), or it stays free for them (off, the default). A card that starts on a
lane names its lane and its kind on its picked line.

A review that fails (it ends with no clear verdict, reports no token usage, or its run fails), and a review that
`conveyor.sh control stop` stops before its usage can be read, keeps its files in the card's folder under `kept/` in
the state folder: `kept/<card>/<card>.review.events` and `<card>.review.err`, and for a Codex review that reports no token usage
or whose run fails also `<card>.review.session` (a review that ends with no clear verdict, or is stopped, keeps no
session file, and nor does a Codex run that fails before it starts a session, such as one that rejects its settings). A later review of the same card gets
`<card>.review-2.events` and so on. The reason on the card's line ends with the name of the events file: "its events
are kept in <name>". A review stopped before it wrote any events or errors keeps nothing, and its reason names no file.

`conveyor.sh control judge on|off`, `conveyor.sh control judge skip-p01 on|off`, `conveyor.sh control judge always [<kind>...]`,
`conveyor.sh control judge rare <level>...|none`,
`conveyor.sh control judge light <model> [effort]|default` and
`conveyor.sh control judge <cli> <model> [effort]` set the review's judge (below, The judge): each project's record holds
its own, and the Board's Rules tab sets all of them but the light judge in its Judge row.

`conveyor.sh control tests <cli> <model> [effort]` sets the Tests seat (below, Test actions), and
`conveyor.sh control tests default` clears it.

On the Board's Rules tab, open **Models & AI** and find **Release notes** under **Card seats**.
The project's switch (`rules.relnotes`) starts on. Conveyor writes notes when a card lands. It skips review follow-ups. Each split slice gets its own notes.
To change the `relnotes` seat, pick a CLI, model and effort, then press **Save**.
Use `conveyor.sh control rules relnotes=off` to stop these calls for the project and
`conveyor.sh control rules relnotes=on` to start them again.
`conveyor.sh control relnotes <cli> <model> [effort]` sets the seat.
`conveyor.sh control relnotes default` selects a light model. Conveyor checks the builder's CLI first.
On Claude it uses Haiku at low effort. If Codex lists no models, Conveyor asks for GPT-6 Luna.
If Conveyor cannot find a light model, set the seat with the command above.

`conveyor.sh control rules <rule>=<on|off>...` sets what the loop builds:

- `P0`, `P1`, `P2`, `P3`: issues of that priority. An issue with no priority counts as P3.
- `p3fix` (**Fix P3 review findings** under **Rules** → **Models & AI** → **Reviews**):
  `rules.p3fix` defaults to off, including on older records without it, regardless of the queue rule `P3`.
  When on, Conveyor handles accepted P3 review findings like P2 findings. When off, it lists them
  as `MINOR:` unless the review skips the judge for P0 or P1 or a Done-when confirmation is missing (below, The judge).
- In each project, set **Least reviews per card** and **Most reviews per card** under **Reviews** or run
  `conveyor.sh control rules reviewsmin=2 reviewsmax=4`. Each rule overrides its pack setting,
  `review.minReviews` (default 1) or `review.maxReviews` (default 3). Both take whole numbers from 1 to 50.
  Keep the minimum at or below the maximum. A clean review can end before the minimum.
  At `reviewsmax`, Conveyor stops fixing P2 and P3 findings. After a GO or with only minor findings,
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
- `followups`: follow-up issues.
- `<areaPrefix><name>`: an area label; off means issues with that label are never built.
- `push`: whether a card that lands is pushed (Push on landing). On, the loop pushes each landing.
  Off is land only: cards still land on main one after another, each building on the last, and the loop pushes none of
  them (a `run` does not end in failure for it); what landed waits for the Board's Push landed (The full test suite,
  below), and the Board shows how many landed cards are not pushed and which.
- `visible`: whether a change customers or staff will see needs the owner's yes (Approve visible changes). On,
  a card whose change touches product code and that its reviewer says is visible stops for a
  `Visible change approved:` line on its issue, or on a parent issue that it inherits the yes from (follow-ups and split
  slices), and an issue whose `## What customers or staff will see` section names a change is
  not picked without one. Off, the build can start without that line. The reviewer still checks any change the
  section names and any condition on a `Visible change approved:` line. An unmet condition is a finding.
  With approval off, if the reviewer says the product change differs from the section or its conditions,
  Conveyor asks the builder to fix the difference once and reviews the result.
  A difference alone does not stop the card. When the card lands, Conveyor
  posts any difference the last review reports on the issue.
  A follow-up still carries the parent issue's approval in its build brief. If the reviewer omits `USER-VISIBLE`
  with approval off and no section or condition to check, Conveyor records `unknown` and keeps the verdict.
  Otherwise the reviewer has one more try to supply the line before the card blocks.
  A card that stops for this yes, or for the yes to a lint policy change, is also an open decision, `yes-<card>`,
  once. Its recommended option is "Approve and retry": the loop does what the Board's Approve does. A card with no
  GitHub issue gets `conveyor.sh cardyes <card> "Visible change approved: ..."`, then `retry <card>`. A card of a
  GitHub issue gets the line `Visible change approved: ...` at the end of the issue's text, then `retry <issue>`.
  "Leave it held" changes nothing. `auto decide` answers it by its usual rules, so with auto on the card does not wait
  for you, unless its text holds a word of `auto.reserved` or an item of your profile, or the card is a fast-lane
  landing whose branch is lane-held (a fast-lane retry always waits for the owner). An answer that is neither
  option opens the decision again. If you approve, retry or shut the card first, the loop closes the decision.
- `lint`: the rule Lint check, on by default. On, each card's change goes through the review gate (Lint, below)
  before each review and the landing gate before it lands. The exception is a review of the change that the landing
  gate's lint fix left: while no other session changes it, it has no review gate, because the landing gate checks it. Off, no lint command runs in a card and the brief has no `# Lint` section.
- `willcheck`: **What the review will check**, on by default. Run `conveyor.sh control rules willcheck=off` to skip
  the scan of past findings and omit this section from build and review fix prompts. Use `willcheck=on` to restore it.
- `failfast`: the rule Stop a card's tests at the first failure, on by default. On, a card's test step ends at its
  first failed case: no other test file or case starts, the files that still run stop, and the step names the files
  that did not run. Each file's command gets `CONVEYOR_TEST_FAILFAST=1`. Each worker of `test.poolCommand` gets a
  path in `CONVEYOR_TEST_RED`. When a worker makes that file as soon as a test of its file fails, the other workers
  stop then, and its own file runs to its end. The run again after such a stop runs the failed
  file, so the cases after the failed one run too; its cases that passed run again too, unless the test command
  leaves out the cases that its `CONVEYOR_TEST_RERUN` list names as passed. Off, the step runs every case that it
  selects. A release's suite runs every case with either setting. Conveyor turns off early stopping while main is
  red, for main-red fix cards, after GO and after a last review that leaves no P0 or P1.
  It still skips flaky cases and files with a cached pass.
- `teststeponly`: the rule Only the Test step runs tests, off by default. On, the card rules of each session leave out
  each paragraph that starts with the line `Your own test runs, in a build or fix session:`. In their place, the rules
  say that the Test step runs the tests and that a session reads the last Test step's result. The card's command
  guard also refuses each test command of a session, a named case or test file too. You can still check a script
  with `bash -n` or run `bash .conveyor/test-changed.sh --checks`. You can also check a runner's version with
  `pytest --version`, `python3 -m pytest --version` or `npx vitest --version`. Off, the card rules are the text
  of their files.
- `testskip`: the rule Skip the Test step, off by default. On, a card runs no test in its Test step: not the run
  before its first review (it writes no test line), not the step's run, and not the cases that prove a fix on main's code (the checks of main-red, push and post-landing repairs).
  The card's test line has the result `skipped` and the reason `the rule Skip the Test step is on: no test ran`, and
  the card goes on to land. Lint, the product checks, the project's checks, the reviews, the landing, the run before
  a push and a release's suite do not change. A build or fix session keeps its own test runs, its card rules and its
  command guard as they are, and only `teststeponly` changes them; its brief says that the Test step does not run the
  changed tests before the card lands. The project's checks still run, as do the check of a Tests page card on its
  test file and the run of a main-red fix card's cases on main when its session made no change. `testskip` on with `teststeponly` on is refused,
  in either order; a preset apply keeps the rule that would make the pair as it is. With `test.cardSpine` set,
  `control rules testskip=on` turns the rule on and prints the warning `The Spine is set, but the rule Skip the Test
  step is on: cards do not run it, and the card rules do not name it` on stderr.
- `teststep`: the rule Test step, `on` by default. With `solo` (`Off with 1 card` on the Rules tab), Conveyor skips
  the card's own tests while Cards at once is one. It still runs the issue's hidden tests.
  When Cards at once is more than one, or off, the Test step
  runs again. A card also keeps its Test step while another card is open on the belt, once another card landed after
  it started, and when it started with `teststeponly` on. A main-red fix card keeps its Test step always. `teststep=solo` with `teststeponly` on is refused, in either order: no
  test would run before a card lands.
- `pushbatch`: the rule Push after a combined test run, off by default. On, the loop pushes no landing until the run
  is due (`pushbatchwhen`). The run starts early if no card is running and the loop can pick no queued card, or if
  a release waits for an unpushed commit in the batch. The loop pushes all the landings since the last push together,
  after their tests pass on main (even with `push.check` off). Lint, the project checks and `test.checkCommand` run
  once on the batch in place of the separate checks after landing. After a failure, the batch waits until main
  moves and each fix card closes or lands. A blocked card releases its hold if a later landing changes
  a failed test file or a file the record links to that test.
  With `push` on too, cards with or without an issue run only their own changed tests before landing.
  Cards that repair a red main or fix a release keep their full Test step. The batch runs the files
  that `pushbatchtests` selects and `test.checkCommand`. A fix for a
  failed batch check uses the same base as the batch. If Conveyor builds itself, run the loop
  from an install so it cannot load unchecked changes from the checkout.
  The push line names the landing that broke a test file, or
  says that it failed before those landings. When every fix card of a failed release has landed, the loop pushes
  them without waiting for the batch. Off, the loop pushes each landing as it comes. It still runs any deferred
  checks and tests before it pushes cards that landed while batching was on.
- `pushbatchwhen`: when the run of Push after a combined test run is due: a number of landings not pushed (1 to 100),
  or a UTC time of day, `HH:MM`. The default is in `lib/control-defaults.json`.
- `pushbatchtests` selects the files. `linked` (the default) runs the test files the landings changed and those that
  failed in the last push. For cards without an issue that left their tests to the push, it also runs
  the test files linked to their changes.
  `all` runs every test file of main except the pack's runners of the whole suite.
  After a failed run, a pull request merge that leaves the files on main unchanged keeps the tests that passed.
- `split`: the rule Split large issues, `off`, `shadow` or `on`. It is on by default (`conveyor.sh control rules split=<off|shadow|on>`).
  Before a card builds, Conveyor checks the `split` limits in `.conveyor/project.json`. By default, the judge
  sees an issue when it reaches 6 Done-when items, 8 files, 4 areas or 5,000 characters.
  The judge keeps the issue whole if all slices would have to change the same files in turn. It combines
  small slices with the slices they depend on. Conveyor rejects a split if a slice with one Done-when item
  lists a file that a slice it depends on will also change. If the answer breaks a rule or holds no JSON object,
  Conveyor asks the judge one more time with the reason and the first answer. The judge is told to keep each slice to at most `split.partFiles` files; Conveyor does not count them in the answer. The judge also gets your decisions on the issue, as a build gets them, and your comments on the issue. It gets the rule on which tests a change needs, with the core paths of your project as `tests spine core` lists them. It is told to put the slices in the order that the issue gives: the numbered steps of your newest decision (by its time), or else the `Depends on` lines between its items. The slice of each later step waits for the slice of the step before it. Each slice's `files` list is kept on the card's `split` line and under `## Files` in the filed part. When filing parts, Conveyor compares each new part's files (excluding `*.md` and test files from `tests.patterns`) against earlier parts of the same split, open queued or running parts of other splits, and other running cards (excluding held, shut, landed and blocked ones). Within a split, shared files alone add only a `Beside:` line. For other work, if the shared files are at least half of the smaller set, Conveyor adds `Depends on: <card id>` (or `#N` for an issue); a smaller overlap adds `Beside: <card id> both change <files>` so the part builds at once. An existing direct or transitive order gets no new line, and a part gets at most one new `Depends on:` line for each other split (its last part in order with a large overlap). If a running card's files cannot be read, Conveyor logs a line naming that card and goes on. Shadow records the verdict on the card's
  `split` line, and the card builds the issue whole. On files the slices as follow-ups (`Follow-up of #N`) and as
  sub-issues of the issue, and holds the issue as their umbrella; Conveyor closes it when all its slices are closed. Off checks no issue.
  Slices can build together even when they share a file. The judge gives them a common contract that names
  each interface and the slice that owns its file. A slice waits to build if both rewrite the same function or lines,
  if it needs the earlier change to build or test, or if you set the order of the steps.
  A `Lands after:` line lets a slice build and pass review first. It then gives up its slot until the other slice
  lands. Conveyor fits the change to main and runs the usual checks. If the other slice ends without landing,
  look in **Needs you**.
- `pick`: the rule Pick settings is `off` by default. Set it with `conveyor.sh control rules pick=off` or `pick=on`.
  With `on`, after the split check and before the build, Conveyor puts each card in a group and records the builder that the rule
  chooses for it, as `pick` on each step line of the card from then on, up to its end. The choice is the project's builder, or the
  card's own builder when you set it (`control card`). The project's judge then chooses the builder, reviewer and
  judge of the card, from the seat's pick list in `pick.<seat>` when the pack sets one: the models that the judge can
  give the seat, each with its effort range (the Board's Pick settings row, or `conveyor.sh pick models <seat>
  <model>[=<min>-<max>]...`). Conveyor fits each choice to that list, or to the model catalog for a seat with no list,
  and records it in `pick` as `asked`. The judge's call has its own `seats` line, which counts in
  the cost of the card. On Claude, the judge's call, as each call with no tools (the split check, doctor's call
  checks, the seat check and the proxy check), starts as a build session does, with the same shared arguments
  (`claudeargs()`, `lib/control.sh`) on an empty settings file, in permission mode `default` with every built-in
  tool disallowed (`CLAUDENOTOOLS`, `lib/session.sh`, beside `BUILDNOTOOLS`), never with `--tools ""`: through an API
  proxy, `--tools ""` with `--setting-sources ""` came back empty. Unlike a session, a call with no tools runs with
  Claude Code's auto memory left on (`acctrun ... bare`, `lib/paths.sh`): through an API proxy, such a call with
  `CLAUDE_CODE_DISABLE_AUTO_MEMORY=1` came back empty too. That is safe: the call has no tool to write a memory with,
  runs one or two turns, and runs in a new scratch folder with no memory of its own. The card uses the judge's
  seats, but a seat that you set for the issue keeps your setting, except that a light judge replaces both the picked
  judge and a per-card judge on reviews with no P0 finding and no change to `pipelineFiles`
  ([Pick settings](../docs/configuration.md#pick-settings)).
- `healsdays`: the days an entry of the self-heals list can go unfixed and unseen before it leaves the list, a whole
  number from 1 to 3650 (`conveyor.sh control rules healsdays=<days>`; [Self-heals expiry](../docs/configuration.md#self-heals-expiry)).
- `batchsize`: the rule Batch card size, the most entries one batch card of the self-heals list or one docs sweep card holds, a whole number
  from 1 to 20, 10 at first (`conveyor.sh control rules batchsize=<1-20>`, or Batch card size on the Board's Rules tab; [Batch card size](../docs/configuration.md#batch-card-size)). A card filed before a change keeps its entries.
- `healbatch`: the rule Auto-file self-heals batches, off by default. On, the loop files a Self-heals batch card of up
  to `rules.batchsize` (10 at first) ready entries that are not harm batch entries for each area of the self-heals list
  with no open card holding one of those entries for that area. A card filed by hand with harm batch entries alone does
  not block it (`conveyor.sh control rules healbatch=on|off`).
- `followupdepth`: the follow-up depth cap, a whole number from 1 to 5. The card of a follow-up at this depth files no
  new follow-up (`conveyor.sh control rules followupdepth=<1-5>`; [Declined findings and follow-ups](../docs/cards.md#declined-findings-and-follow-ups)).
- `blockrun`: how many cards in a row can end blocked before the loop starts no new card, a whole number from 0 to
  100; `0` turns the pause off (`conveyor.sh control rules blockrun=<0-100>`; [Blocked cards in a row](../docs/configuration.md#blocked-cards-in-a-row)).
- `quiet`: recurring UTC quiet hours as `HH:MM-HH:MM`, or `off` (`conveyor.sh control rules quiet=<HH:MM-HH:MM|off>`).
  Start and end must differ. Overnight wrap windows such as `22:00-06:00` are supported. While UTC time is inside the
  window (from start up to end, excluding end), Conveyor starts no new cards and reports
  `paused by quiet hours (until <HH:MM> UTC)`. Running cards finish, and picks resume when the window ends.
- `cardusd` and `issueusd`: the dollars a card, and all the cards of one issue together, can spend before a session
  does not start and the card is blocked, a whole number from 1 to 100000, or `off`
  (`conveyor.sh control rules cardusd=<dollars|off>`; [Dollar limits](../docs/configuration.md#dollar-limits)). When
  `claude` takes `--max-budget-usd` and at least one of the two limits is on (not `off`), a Claude Code build, fix or
  rebase session gets the smaller of the dollars left under the active limits as its `--max-budget-usd`. With less
  than $1 left under any active limit, the session does not start and the card is blocked.

Every rule is on by default, except `p3fix`, `push` and `visible`, which are off, `pick`, which is `off`, `healsdays`, which is a number of days, 30 at first, `batchsize`, which is a number of entries, 10 at first, `followupdepth`, which is a depth, 3 at first, `blockrun`, which is a number of cards, 3 at first, `quiet`, which is `null`, and `cardusd` and `issueusd`, which are numbers of dollars, 10 and 25 at first. An issue a rule excludes is left out of the pick and listed as skipped, with the rule
that skips it. A record saved before a rule existed reads that rule at its default.

`conveyor.sh control order <issue>...` sets the whole order list (`order` in the record), in the order given: it
replaces the list, so give every issue that is to stay on it. It takes issue numbers and card IDs. With no issue, it
is refused and the list stays as it was. `conveyor.sh control` prints the list. With `--was <json list>` before the
issues, the list changes only when it now holds the pins in that JSON list (each a string), and the command is
refused otherwise and the list stays as it was; each order the Board sends, and its Undo of a pin change, sends it,
so it does not drop a pin that another browser set. `conveyor.sh control unpin <issue>...`
takes issues out of the list and leaves the others in their order.

`conveyor.sh control land-as main|pr|default` sets Land as (`landAs` in the record; null, the default, is the pack's
`push.landAs`; `default` clears it). With `pr`, the push sends main to `conveyor/landing` and keeps one pull request open from it into the
default branch ([Land as](../docs/configuration.md#land-as)). GitHub reads `Closes #N` in the commit or pull request
and closes the issue on push to the default branch or on merge. When Conveyor pushes a card, it lists any
Done-when items that still need a check in an issue comment. They do not delay closure.

`conveyor.sh control pr-merge button|release|idle|default` sets Merge PR (`prMerge` in the record; null, the default, is the
pack's `push.prMerge`; `default` clears it): who merges that pull request ([Merge PR](../docs/configuration.md#merge-pr)).

`conveyor.sh control build-prompt full|lean` sets Build prompt (`buildPrompt` in the record; a record without it reads
as `full`). With `full`, a Claude Code build session starts with all card rules and tools. With `lean`, it starts with
the short rules, your project's own rules (when they are long, the path of a copy to read; area rules always stay in
the text) and the file and shell tools only ([The lean build start](../docs/cards.md#the-lean-build-start)). A
card reads the value of the record it started on, so a change applies to cards that start after it. Any other word is
refused (exit 2) with the usage text, and the record does not change. The Rules tab's Build prompt row sends the same
command.

`conveyor.sh control dep-guard on|off` sets the dependency guard (`depGuard` in the record; a record saved before it
reads as on). On, an issue is never picked while an issue its `Depends on:` lines name is open, nor while a follow-up
filed from one is: a release, the order list and a retry do not change that. A review follow-up with no GitHub issue
waits on each open issue, and each card that has not landed, that its parent issue's `Depends on:` lines name. These lines are read at each pick, so a line
added to the parent after the follow-up was filed holds it too. It also waits while the parent's body cannot be read, or
while the parent has a `Depends on:` line that is neither a list of `#N` nor a valid card id. `conveyor.sh foreman status` shows such a wait as
`waiting: <card> on #<n> (from #<parent>)` (an issue's card id ending in `-<n>` shows as `#<n>`, and a card with no issue shows by its card id), or as `waiting: <card> on the Depends on: lines of #<parent>, which do
not read`. Off, `conveyor.sh control force <issue>`
adds the issue to `forced`, and it is picked despite its open dependencies; it leaves `forced` once a card of it has
landed or its issue is closed. With the guard on, `control force` is refused (exit 2) and changes nothing; a forced
issue waits again while the guard is on.

A review follow-up of an issue that was split waits while a split part of that issue is on the belt or is ready to be
picked, as a split part changes the same files. A part that is blocked, closed, shut or held does not hold it, and a
follow-up of an issue with no split part is picked as before. The Board's queue shows such a wait as for a
`Depends on: <card id>` line: the follow-up waits for the card ids of those parts.

`conveyor.sh control now <issue>` adds the issue to `now` in the record (an empty list in a new record, 10 issues at
most). It releases the issue as `control release` does and wakes the loop. At the loop's next check, after a card that
a card on the belt waits on and a main-red fix card that a free lane starts, the pick takes a ready issue of `now`. It goes ahead of the order
list and the queue, with no lane. When no slot under the cap is free, the card takes a slot
beyond the cap, and its picked line says `beyond: "control now"`. The loop asks for this pick while fewer than 10 cards
of `now` run beyond the cap. A main-red fix card beyond the cap does not count. An issue leaves `now` when a card of it is picked, by this pick, another pick or `land-branch`.
The loop also removes it if a list of open issues read after the latest `control now` for that issue
omits it but includes a higher issue number.
The loop checks this even when all 10 extra slots are full. If you run `control now` for the issue while the
loop reads the list, the issue stays in `now` until the next check or pick.
The loop takes ready entries in list order, including split parts and follow-ups. A new request
leaves a card already chosen from `now` in place. A repeat request for an entry still on the list
keeps its place and its request time in `nowSince`. It does not wake the loop.
If the issue list lacks that issue, the loop can still start another ready card.
A paused loop, a paused project and the daily dollar limit still stop the pick. `control now` refuses (exit 2), and
changes nothing, when the issue is the umbrella of a split or when the queue would not pick it once released. The
queue reads it as it reads every issue: closed, the parent of GitHub sub-issues, a card in the card records or the
ended list, a label or a rule that keeps it out (a `Depends on:` line that is not a list of issues in the form #N
too), an open issue in its `Depends on:` lines (the message names each one), or a visible change that waits for the
owner's yes. The message says which. It also refuses an eleventh open issue while 10 open issues are in `now`. When it
adds an issue, it removes the closed issues from `now`. The Board's **Start now**, on a card of Held or Queue, sends
`control now` for the issue on its second click. It is not on the umbrella of a split, or on an issue that waits on an
open issue and that `control force` did not send past it. The Board shows a refusal's message, and says when Pause all
projects, a paused loop or project or the daily dollar limit stops the pick.

`conveyor.sh control now <card id>` adds a card with no GitHub issue (a review follow-up, a split part) to `now` by its
card id, as `control release <card id>` names it. It releases a held card and wakes the loop. The next pick starts the
card before the pinned cards and the queue order, beyond the cap when all slots are full. A card id takes one of the 10
places in `now`, and the record and the snapshot's `control.now` show it by its id. It leaves `now` when its card is
picked, when you shut it, or when it leaves the queue. `control now` refuses (exit 2), and changes nothing, a card id
that names no waiting card, a card already picked (running or ended), a card that waits on an open issue or on a card
in its `Depends on:` lines, and a card that a rule keeps out (a label set to never build, or the rule followups off for
a review follow-up). The message says which.

`conveyor.sh control push-check on|off|default` (the Rules tab's Test before a push; `default` clears it) sets whether the test files changed by the
landings since the last push, those that failed in that push, and (for cards without an issue that left their tests to the push) the test files linked to their changes run before a push (`pushCheck` in the record). A record that does not set it, as a new
one does not, takes the pack's `push.check` (on by default). Off, a push runs no test first, unless the rule Push
after a combined test run (`pushbatch`) is on: then the run before the push still runs.

`conveyor.sh control push-ci on|off|default` controls the machine-local override for `push.ci` (`pushCi` in the
record). `default` follows `.conveyor/project.json`. `off` skips remote CI checks on this machine so Conveyor runs
locally without editing `.conveyor/project.json`. `on` requires `push.ci` to be set in `.conveyor/project.json`.
Card sessions and the Foreman cannot run `control push-ci`, and presets never change `pushCi`.

`conveyor.sh control onboarded <rule>...` records that the owner set up the project on the Board: `onboarded` in the
record becomes `{at, rules}`, the time and the rules the owner confirmed, each by its key on the Board (`build`,
`dep-guard`, `review-account`). The rules you give are added to the ones the record already has, so a rule already
confirmed stays confirmed. A new record has `onboarded` null, and the Board opens its setup on the Rules tab
([Set up a new repository](../docs/board.md#set-up-a-new-repository)). For a project set up before, a rule that the list
does not name shows a **Review** line above the panels and opens setup at that rule's step only when you click **Review**.

`conveyor.sh control depends <issue> add|remove <issue>...` (the Board's "Depends on…", in the Held and queued issues panel on the Overview tab)
changes the issue's `Depends on:` line on GitHub, through `gh-write`; the control record is not touched. add puts the
numbers on the body's last `Depends on:` line that is a list of `#N`, or writes `Depends on: #N` at the end of the body; remove takes them off,
and drops a line left with none; the rest of the body is kept byte for byte. It is refused (exit 2), with nothing
written, for an issue depending on itself, an issue that is not open in the project, a dependency that would make a
cycle, an add to an issue whose card is already running, and a remove of a number no `Depends on:` line names.

## Loop events and clocks

`run()` in `lib/run.sh` is the loop of `conveyor.sh run` and `conveyor.sh serve`. It takes the run lock and then
waits for events and clocks. A loop that was stopped alone, for example after an update, can leave the processes of its cards
behind. They hold its run lock, and no loop is over them. When `loop.json` names a loop whose process is gone, the
next `run` or `serve` stops those processes, says so on one line and takes the lock. `conveyor.sh health` then says
`"loop": false` until that start, as the snapshot does.

The loop waits up to 30 seconds for the record server to show progress. Each sign of progress
starts that wait again. While a question waits for another to finish in the same state folder,
progress on that other question counts too. The loop gives one question at most 5 minutes. If either wait ends
without an answer, or the connection breaks, the loop reports the fault and restarts the server.
If the server fails again on the next check, the loop says why it stops.

For failures in `open`, `ended`, `count` or `picks`, the loop names the step and retries after 1 second.
Cards in flight keep running. On the fifth failure in a row across these steps, the loop gives the reason and stops.

The loop starts one push worker for the project. A landing, a change to the control record or the end of a push
wakes it, even during a pick. It checks the files once a second in case it missed a wake. It applies the batch
and retry rules and writes the reason for a wait to `pushwait`. Push now takes the same lock.

When the loop ends, it sends `finish` and closes the pipe. The worker checks once more for a push on `finish`
or at the end of the pipe. For a restart, the loop sends `stop` instead. The worker then starts no more pushes.
In both cases the loop waits for the worker to finish any push in progress. The new worker reads the last try
and the batch hold from the project state.

If a pass fails, the worker logs the step that failed and tries again after one second. It starts no push
if it cannot read the card records. If the worker exits unexpectedly, the loop starts it again at the next
wake. Cards in flight keep running.

The loop checks for a card to start as soon as it gets a new issue list or another project
gives back a machine slot. It also checks when a timed pause ends for a project or the machine,
a limit resets or a new local day starts. It checks the card records, control record, host file and issue list
once a second in case it missed a signal.

Every 30 seconds the loop checks for stuck cards and cards whose process is gone.
The loop can start another card while it checks. It runs Self-heals and the other
side jobs once a minute and the archive once an hour. If a check comes due while
the loop picks cards, the next check starts without a wait. If the job still
runs, the loop can wait and starts no second copy.

The event or clock tells the loop which work to do.

- `turnopen` reads the pack, the machine hold and the control record. It also
  finds the code that a `serve` restarts on.
- `turnended` blocks each card of the loop that ended without a result or is stuck. When the control record says
  stop, it ends the loop's cards, except a card that has begun to land, to file its follow-ups or to file the slices
  of a split. A card that waits at its land step for a release run, or at any step for the CLI of its seat, is ended,
  unless it has filed slices.
- `turnside` starts the whole test on main and the test-speed survey beside the cards during `serve`.
- `turncount` counts the cards that build against the cap, the cards that wait, and the cards in their review or
  Test step, and writes `loop.json`.
- `turnrestart` runs only when the loop's code is stale and a new script is known. It restarts the loop on the new
  code, and the new loop adopts the cards in flight. At restart the loop waits for the worker to finish any push
  in progress before it loads the new script. A loop that runs from a checkout also waits until it has run for the time that the
  environment variable `CONVEYOR_RESTARTGAP` sets, in seconds (10 minutes when it is not set). Until then it goes on
  picking and pushing, so engine commits that land a few minutes apart cause one restart. A new commit of the loop's
  checkout, or a commit taken while the
  project follows the plugin's releases or `main`, makes the code stale unless the loop can read which files the
  commit changes and none of them is engine code. Engine code is each file that the loop or its cards run or read from
  the engine: a file under `conveyor/` (the card rules in `conveyor/rules/` too), `shim.sh`, a guard hook in
  `.claude/hooks/`, the `bin/ast-grep` and `bin/cb-ast` wrappers, `.claude/scripts/decision.sh` or a
  `.claude/scripts/dashboard_limit*.py` file. The files in
  `conveyor/tests/`, `conveyor/state/` and `.claude/hooks/__tests__/`, the `*.test.sh` files, the test pack's
  `conveyor/lib/test-*.md` files and `conveyor/README.md` are not engine code. After a commit that changes no engine code, the loop goes on picking with no restart and says
  so.
- Each project has one issue reader beside the loop. It saves GitHub's open issues in `issues.json` with the
  time of the read. If the read fails or GitHub returns an incomplete answer, the reader keeps the saved list.
  This list on the build machine is the queue. Neither a pick nor a card start asks GitHub for the issue.
  After 10 minutes without a save, the Board shows a fault under Health with the last read time and any
  error from GitHub. The age of the queue does not stop a pick. If GitHub's limit is used up,
  picks wait until the limit resets.
  The pack's `tunables.poll` and `tunables.idle` set the seconds between the starts of reads
  during work and at idle. The reader shortens the interval to start before the next sample. When you retry
  an issue, it stays open. A pick skips it until a read that began after the retry returns.
  A retry of an unheld issue, a release, `control now` or an issue filed through Conveyor wakes the reader.
  If a read is in progress, the next read
  starts as soon as it ends. The reader waits for GitHub's rate limit to reset. Before an empty pick ends a
  `run`, the loop checks a list read after the run started and its last card ended.
  The reader checks parent issues for closure from the answer it just received. A pick checks for edits to
  released text only if the release and its saved text have not changed since the read began.
- `turnask` gets what the pick reads: the saved open issues, the urgent and main-red cards, and the blocked cards whose
  issue is closed. The upkeep job marks parked findings on the self-heals list as harm.
  The pick does not wait for the job. A stop of the loop ends the job
  too. If the job is filing an issue, a stop of the loop itself first lets it record the issue's number on its list,
  whereas stopping the machine service (`conveyor.sh machine`) signals the whole process tree including the upkeep job's
  children and can interrupt an in-flight filing. A restart on new code stops upkeep once any filing is safe.
  The end of a `run` waits for the job to end.
- `turnpicks` picks an issue and starts its card. It keeps picking below the cap to fill
  the free slots. Each further pick reads the cap again from the control record, stops while a session's API-side
  error is fresh, and makes every check the first pick made. Picks stop when one starts no card.
  If engine code lands, the loop can keep picking until the restart when the new code is ready
  (see `turnrestart` above). A `control hold`, `release` or `order` can wake the
  loop after it reads its list of issues. A pick can use the queue at any age.
  If the list is missing or unreadable, the loop reports why it waits for the first read.
  A pick skips an issue if it left the saved list or its labels or body changed during the pick.
  The card starts from the copy the loop read. Its `picked` line gives the time that read began in
  `queueReadAt`. When the picks started a card, the loop writes `loop.json`
  again, with those cards counted.
  An idle `serve` skips the pick when none of its cards are in progress and
  the inputs of the pick did not change since the last pick found nothing ready. The inputs are the open issues that
  GitHub gives, the day, the next rule deadline, and the size and change time of the card records, the control record and the record of the cards with
  no GitHub issue. The loop keeps them as one line, `pickinputs`, in the state folder. A full pick still runs every
  300 seconds, and at the first check after one of the inputs changes. While a card with no GitHub issue that has not
  started waits on an issue of another repository, the loop always makes a full pick: the inputs do not show when that issue
  closes. This includes a review follow-up whose parent issue names such an issue. The pick reads the `Depends on:`
  lines of a closed parent from GitHub and keeps them in the state folder as `pickparents`; until a pick has read
  them, a follow-up of a closed parent counts as one that waits.

The loop asks the record server which card to start. The server reads the queue again for each pick.
If it cannot answer, the loop reports the error and starts no card. The loop reads GitHub before it takes
the card records' lock. Under the lock it checks the control record again. If you hold the card after the
server chooses it, the card waits. The loop logs the card and the reason and tries the next ready card in the same pick.
Each pick has three tries in all. A second question under the lock and a retry each count as a try.
After three failed tries the loop logs why it stopped.

Each picked line shows how long the server took to answer in seconds (`serverSec`). For example, a value
of 0.25 means 250 milliseconds. A pick can hold the
lock for 120 seconds at most. A pick that runs longer is stopped with all the programs it started, and the lock is
free again. The loop counts the pick as failed, and the next check picks again. The loop's log shows
`conveyor: pick ran out of time`. A snapshot that holds new issues waits for the lock for 10 seconds at most, and the log shows
`conveyor: the snapshot's adopt ran out of time`. The picked line of a card that a pick started has `lockSec`, the
seconds that the pick held the lock. The pick writes that line last, just before it frees the lock.

A finished card stays in the live card records (`cards.jsonl` in the state folder) for 2 days after its last line.
A finished card is one that was closed or shut, or one that landed and was pushed. If the card has a GitHub issue, the
push must also close or check that issue. When the card's `pushed` line names a pull request, that pull request
must also be merged, whatever Land as is set to now. A finished card whose follow-up issue has not ended stays live
after the 2 days. A follow-up has ended when a card of it landed or was pushed, or its GitHub issue is closed, and each
of its own follow-ups has ended too. A follow-up whose issue is still open has not ended when it has no card yet, when
it is building or blocked, or when it has only a shut card. A follow-up that has not ended keeps its parent card live, and through that parent each card above it in the chain. A card given back with `conveyor.sh retry` keeps its lines in `retried.jsonl`, so the next card of its issue can
start from its kept work. When the kept patch no longer applies to main, git first merges it onto main three ways. If
the merge succeeds with no conflict, the card starts from the merged change, and its session and review follow. A card that
would land with no review, or whose review loop had finished, starts no session: it gets one review of the merged
change, then its tests, then the landing. It never lands a merged change with no review. If the merge fails or leaves a
conflict (for example, when main deleted a file the patch edits), a session brings the kept patch onto main.
Once an hour a job moves the lines of these older cards to `archive/` in the state folder.
It moves at most 2,000 cards in one run, the oldest first. The next run takes the next group.
The card records' lines go to
`cards-YYYY-MM.jsonl.gz`, and the card's lines in `retried.jsonl` go to `retried-YYYY-MM.jsonl.gz`. The month is the
month of the card's last line. A landed card also gets one line in `landed.tsv` in the state folder: the card, the
issue, the commit and the time. The end lines of each moved card (picked, landed, pushed, issue, closed, blocked) stay in
`archive/ended.jsonl`, with its test runs. The pick reads these two files, so it does not pick a landed or shut issue
again. The main-red fix cards and `conveyor.sh land-branch` read the ended list too, and the Tests page keeps the
card's test runs. The same run moves each line of `dispatch.jsonl` and `overlap.jsonl` that is more than 2 days old to
`archive/dispatch-YYYY-MM.jsonl.gz` and `archive/overlap-YYYY-MM.jsonl.gz`, for the month of the line.
`conveyor.sh retry` can still give back a shut card that was moved. The cost, token and history totals read the
archive too. The run holds the card records' lock with the same 120-second limit, and the
log shows `conveyor: the archive run ran out of time` when it stops.
When the job moves cards, it compacts `state.db` only if more than a quarter of its pages are free.
It then writes pending changes to the database and clears `state.db-wal`, even if it skipped compaction.
The snapshot reads archived cards from `state.db`. If a whole review arrives after a card went to
the archive, Conveyor adds the review to that card's summary in the database.

The record check (`conveyor/pylib/schema.py`) reads each new line of the card records before a reader uses it. A line
that is not a whole record goes to `quarantined.jsonl` in the state folder, and Health names it. This is a line that
is not JSON, has a required field missing or has a value of the wrong type. A line that the check refuses only for a
field or a step it does not know stays in `cards.jsonl`, because a newer copy of the engine wrote it. The loop's
pick, the snapshot, the Board, `conveyor.sh cards` and `conveyor.sh health` leave that line out, and Health shows `<n> card records have
fields or steps this engine does not know (newest <time>): a newer engine wrote them; this engine skips them`. When
you update this engine to one that knows the field or step, it reads the line again. A line with a step it does not
know and a known field of the wrong type, such as `"sec": "9"`, is broken, so it goes to `quarantined.jsonl`.

When a set-aside record passes the check again, Conveyor puts it back into `cards.jsonl`, `retried.jsonl` or the
archive. If rewriting `cards.jsonl` or `retried.jsonl` fails, Conveyor keeps the copy taken before the rewrite in a
`cards.jsonl.qput.*` folder in the state folder (`all` for the card records, `rall` for the retried file) and prints
its path. Later failed rewrites of the same file keep only the oldest folder and name that same copy. Remove that
folder after you restore or verify the records. If putting a record back fails before a rewrite starts, Conveyor
deletes the temporary folder and prints no recovery path.

The engine also checks each card line before it writes it (`state.py append cards`). A line that has a field the
check does not know, such as a misspelled name, or a field with a value of the wrong type, is not written. The log
names the line and the field, and the card is blocked with `the engine could not write the <step> line of this card
to the card records: <why>`. The `<why>` part says which part failed and gives the last line of its error: `building
the line failed`, `the append failed twice, a second apart`, or `the line was written, but the sync to disk failed`. This check and the record check use the same rules, in `conveyor/pylib/schema.py`. To list the lines that the check refuses, with the field and the kind (`unknown` or `bad`), as
the record check gives them, run `python3 -S conveyor/pylib/state.py <state folder> check cards`. It exits 1 when a
line is `bad`.

The loop waits (`turnwait`) for a card or the machine hold's check to end, or for
the next clock tick. `conveyor.sh control` actions that can start or unblock work (`hold`, `release`, `now`, `order`,
`resume`, `adopt`, `start`, `cap`, `guard`, `guard-5h`, `codex-guard`, `codex-guard-5h`, `dep-guard`, `force`, `rules`, `unpin`), `preset apply` and
`undo`, an unheld `retry`, a ready card added to the queue, a card entering its `land` step or waiting for cap room, and
the Foreman's filing hooks also end the wait, so the next check starts at once. When no card, machine hold check
or pick remains (`runends`), a `run` waits for the worker to check the last landing and finish any push.
After its pin moves, with no card or push left, it starts no new machine hold check.

A card with no GitHub issue (a Tests page card or a Foreman card) can be stopped before the loop picks it. `conveyor.sh
control hold <card id>` holds it, so the loop skips it, and `conveyor.sh control release <card id>` lets the next check
pick it. `conveyor.sh shut <card id>` takes it off the record, and it is never picked. These two commands also work on
a card that was given back (by `conveyor.sh retry <card id>`, or by the loop after its first block) and waits for the
loop to pick it again. `conveyor.sh retry` refuses such a card and tells you this. `conveyor.sh retry <card id>
--fresh` moves its kept work out, so its next card builds from nothing (a land-branch card's next card starts from
its branch's tip). A held card stays held. `shut` refuses a card that is a
part of a split issue, which that issue waits for: hold it instead. A split part that is off the record comes back with
`conveyor.sh retry <card id>`, made again from its split. `control hold` and `control
release` take issue numbers and card ids in one list and act on each. If one argument does not fit (a card id that is
not waiting to be picked, or a word that is neither an issue number nor a card id), they name it and change nothing.
A release that names the umbrella of a split, while the split holds it, changes nothing too: queue its slices instead.
A `retry` of an umbrella whose slices are GitHub issues also changes nothing.
A card the loop has picked is stopped with `conveyor.sh shut <card id>` as before.

## The benefit hold

`lib/benefit.sh` holds the benefit check that the pick reads (`BENEFIT`, jq: `benefitwait`). The pick gives the hold
the rule `no live benefit` (`NOBENEFIT`, `lib/pick.sh`). The check reads fixed shapes only:

- A claim is a line that starts with `Benefit:` or `Guards:` and a space, and says `Not measured` or `No live case`
  in any case. `benefitmarked()` marks the code fences with `unfenced()` (`lib/issueform.sh`, which runs the
  one fence reader, `pylib/fences.py`), and a claim in
  a fence does not count. An issue with a claim is held until the control record's `released` has an entry for it
  (the owner's release: the Board or `control release --benefit`, never an engine release with `CONVEYOR_RELEASEBY`) or it gets
  `benefitYes`. A later hold removes the entry, so the rule holds the issue again.
- `benefityes()` asks GitHub about each issue with a claim, in one GraphQL question: its text and edit history, its
  newest 100 comments and its newest 100 label changes. The owner is the account gh is signed in as, the
  repository's owner and each login of the pack's `owners` list. An approval line starts with `Benefit approved:`
  and a space, has text after that, and has at most 500 characters. An approval line in a code fence does not count:
  `benefitfences()` marks the fences of each comment and each version of the text that has an approval line with
  `unfenced()`. The question goes to gh on stdin, so a long list of issues with a claim does not stop gh.
  `unfenced()` refuses a text with a line that starts an HTML block or comment (such as `<!--` or `<details>`), a
  code fence in a quote (a `>` line that opens a fence), or a CR not in a CRLF line end. Such a text gives no yes, and a claim in such an issue text holds it, also in a code
  fence. The refusal on stderr names the line.
- `benefitYes` is true for an owner's comment with an approval line that no one edited, for the label
  `benefit-approved` when the owner added it last, or for an approval line in the text when no version that another
  account saved has a line whose letters start with `benefit` (other than a `Benefit:` line) and an owner's version
  added an approval line outside a code fence that each later version kept, added no line other than approval
  lines and empty lines, and kept every other line of the version before it, in or out of its code fence
  (`ownadd`, `benefitadded`). So an edit of a fence that shows an example line gives no yes. A later owner edit that keeps the line does not take that yes back; one that takes it out does, and
  the same line made again by a typo fix gives no yes. So the owner's typo fix of
  another person's approval line gives no yes, also when the typo is in `Benefit`. An edit history that cannot be read whole gives no yes from the
  text.

[The benefit hold](../docs/configuration.md#the-benefit-hold) says the same for the user.

## The judge

For a card review, Claude gets the staged change in its prompt if the diff has
1 to 1,199 lines and takes at most 65,536 bytes. Otherwise Claude reads
`staged.diff` from the review folder. If a review finishes with GO but lacks a
Done-when confirmation, Conveyor asks again at once. It still waits before it
retries a stalled review, a provider error or a review with no clear verdict.

When the judge reads the lines around a finding, Conveyor also saves the exact
lines it cites for the Board. This includes deleted lines. Conveyor can reuse
them while the staged change, the base and the tree before the fix stay the same.

The judge is set in each project's control record, by `conveyor.sh control judge ...` or in the Judge row of the
Board's Rules tab, never in the pack: a pack (`.conveyor/project.json`) that still holds a `judge` object fails its
check, with a line naming these commands. `conveyor.sh control judge on` switches it on and
`conveyor.sh control judge off` off, from the next review. It is on in a new project (docs/configuration.md, The control record).
By default, a single P0 or P1 finding skips the judge for the whole review. Conveyor keeps all findings for the fix
or, after the last review, for follow-ups. The review line has `judgeSkipped: "P0/P1"` and the card has no Judge
step for that review. Select **Judge P0/P1** or run
`conveyor.sh control judge skip-p01 off` to judge these reviews too. **Skip P0/P1** or
`conveyor.sh control judge skip-p01 on` restores the default.

The judge still reads reviews with only P2, P3 or untagged findings. It marks each finding accepted, declined or outside with a one-line
reason. It declines a finding only when its proof cannot happen with what the project really
runs, its claim is wrong, its defect is already fixed on main, or, at a level that `control judge rare` names (below), it is a rare case. A real defect in code that the card neither changed nor broke is never
declined for that. If it proves that an active Done-when item fails, the judge accepts it and names the item.
Otherwise the judge marks it outside. A missing confirmation gives accepted findings a fix round even
when they would go to a list or end the review at P2 or P3. If a GO still lacks a confirmation after the retry,
the fix session gets the `OUTSIDE:` findings and the missing items, within the usual round limit.
When the card lands, each remaining outside finding is filed as a
follow-up of the card, with its level and the card's issue as its parent, as a finding of a last NO-GO is. A card
at the follow-up depth cap files no follow-up: a P0 or P1 gets a card of its own, which the card's filed
line does not name. That card goes in the queue, or is filed held with its `Cost to every card:` line when the finding
names a pipeline file. A P2 or P3 goes on the self-heals list. A card whose issue is a follow-up also puts an
outside finding on the self-heals list when it is of level P2 or P3. Below the cap, an outside finding that names a
pipeline file also goes on the self-heals list as a real bug (kind harm), with no follow-up, unless the standing kind
`review-followup` lets it through, or it is a finding of a release fix card (docs/cards.md,
Declined findings and follow-ups). For each other
outside finding, the card's filed line names its follow-up
(`outside`), and the Board shows it under the review as "Filed as a follow-up" with that issue. The findings of a
card are filed together: one follow-up holds each finding that is filed the same way (held, released by the owner's
standing order, or neither), 8 findings at most, each in its own block with its `Kind:` line (docs/cards.md,
Declined findings and follow-ups). A line the reviewer
itself starts with `OUTSIDE:` is a finding. From review `reviewsmin` on (the rule, else the pack's `review.minReviews`,
by default the first review), and only while `minorstop` is on (the rule, else the pack's `review.minorStop`, by default on), a NO-GO whose findings are all new and all P2 or P3 ends the fix loop: none of them comes back after its fix, and none is P0 or P1 (a finding with no level is P1), except a `docs drift` finding.
The card gets no fix session for them. It lands, and each harm finding is filed as a follow-up in the same
way; a finding of another kind goes to its list. The review's line says `new-p2` as the reason that the loop ended. A
review with a new P0 or P1 other than `docs drift`, or with a finding that comes back, does not end the loop this way:
the other reasons apply to it as before, and when none of them holds, it gets a fix round. A fix round also follows for a card at the
follow-up depth cap, as it files no follow-up, and for a finding in the change that gets its one fix round at the
first review (below). A review with a harm P2 finding also gets one fix round when
the fix can continue the warm build session (the session a fix for review findings continues): that fix runs in the build
session. This can occur at any review, for example the review after a P1 fix round, but only once for each card.
When that session goes cold before the fix starts (for example during a wait for the model API), no fix runs:
the review ends the loop with `new-p2`, and its findings are filed. A review after the card's one such fix round, a
review with only P3 findings, or a review after the session went cold ends the loop with `new-p2`. This does not occur if another reason ends the loop at that review: `max-reviews` at
its last review, or `rebased`, `test-fix`, `lint-fix`, `land` or `repeat`. One scope rule holds at every level, P0 to P3: a finding is accepted
when it is inside the diff (any file and line it names is a changed line, or one of the two lines a removal sits between), or outside it because the card's change
causes it, such as a caller the change breaks, or when it proves that an active Done-when item fails.
For a finding outside the diff, the judge names the changed line or the item. A finding is declined only when
its claim is wrong about the code, its proof cannot happen with what the project really runs, or its defect is already fixed
on main, and the reason says which, and why. "Rare case" is no reason to decline, except at a level that `control judge rare` names (below). A finding that a test does not check what its name, its comment or the issue's Done-when says it checks is a real defect at its level: "only a test gap" and "hypothetical" are no reason to decline it. A change that writes its own copy of a helper, parser, formatter or fact the project already has is a P1 `harm` finding for the judge, as for the reviewer. A style-only copy is a P2 `harm` finding. Each names the canonical file and line and proves it serves the same contract. A thin wrapper that delegates to the canonical implementation is valid. The judge starts the reason of each decline with its kind: `claim wrong`, `cannot happen`, `fixed` (already fixed on main), `rare case` (where the setting allows it), `not this change` or `other`. When a fix makes an accepted finding untrue, the judge declines it with `claim wrong` and states what the fix changed. A finding that repeats an earlier declined one is declined as a repeat, with the earlier kind, when the earlier decline's kind is `claim wrong`, `cannot happen` or `fixed`, or the defect is fixed on main. A repeat is the same claim about the same code with only a value in its proof different (a width, a count, a name, a time). The judge is also given the findings ruled `OUTSIDE` on the cards of the issue. A repeat of one of those, or of a decline of the kind `not this change`, gets its earlier ruling again, and its reason starts with the earlier kind and names the earlier finding by `file:line`. A repeat of a finding declined with another kind, or with no kind, is judged again as a new finding, and so is a finding on lines that a fix round of the card changed after that ruling. A P3 finding (a real but minor defect, such as a
misleading name or message, a small inconsistency or dead code the change left) is not declined because it causes no
wrong result. A real outside finding is filed at any level, also when its proof needs an uncommon input or timing.
The rule `P3` controls queue picks. With `conveyor.sh control rules p3fix=on`, Conveyor treats an accepted P3 as
a P2. It goes to its list when the judge gives it a kind that is not `harm` (below)
and otherwise makes a NO-GO as a P2 does (a review whose findings are all P2 or P3 ends the loop with no fix round,
unless the card is at the follow-up depth cap and the review is not its last, the review comes before review `reviewsmin`,
or the rule `minorstop` is off: `new-p2`, above) and, still open after the last review, is filed as a follow-up of the pack's P3 priority (with no priority label when the pack has fewer than four:
an issue with none counts as P3). A review that skips the judge for P0 or P1 keeps its P3 findings too.
If a Done-when confirmation is missing, accepted P3 findings get a fix round even with `p3fix=off`.
Otherwise, with `p3fix=off` (the default), an accepted P3 becomes a
`MINOR:` line of the review: listed and counted on the card's review line, with no fix round and no follow-up, and a
review left with no other finding is a GO. This holds with the judge off too, where every finding is accepted. A
line the reviewer itself starts with `MINOR:` is a finding. A declined finding causes no fix round and no
follow-up, and a review with no accepted finding is a GO. Each declined finding goes to the declined list, one line
in `declined.jsonl` of the state folder: its time, card, issue, the finding, who declined it (`judge`), why and the kind of the reason (`kind`, when the reason starts with one). A finding declined again on the same card
keeps its one line, which takes the later kind and reason. A line
the reviewer itself starts with `DECLINED:` is a finding. When a review has a finding that starts with `[P0]` to `[P3]`,
Conveyor marks each plain opening line above the first one as `NOTE:` so it stays in the record and does not count as a
finding. On a `VERDICT: GO` review with no findings, Conveyor also marks an unambiguous empty no-defect summary line
(such as `I found no defects in this change.`) as `NOTE:`; lines that report missing verification or caveats stay findings.
Conveyor keeps `No [P0]-[P3] findings.` as a note on a line of its own. The line can name a Done-when item,
as in `No [P0]-[P3] findings on D4.` The note that a check command needs no test file must also stand alone.
A line the reviewer itself starts with `NOTE:` is a finding. Conveyor ignores a line that starts with `Status:` or
`STATUS:` unless it contains `[`. The review's record line holds each finding, the judge's
reason and, for an accepted one, its "Cost to every card". When the judge's answer decides at least one finding, a finding accepted because the answer held no line for it that could be read, or two or more lines for it, has the reason "the judge gave no line for this finding that could be read" and no cost. When the answer decides no finding, the review stands as the reviewer wrote it, and the record line holds no reason for any finding. `conveyor.sh control judge always security data` names
the finding kinds that are always accepted, whatever the judge says: the reviewer tags a finding of one with its
kind, in square brackets right after its level. Each kind is one word; the command names them all, and with no kind
it clears them.

`conveyor.sh control judge rare <level>...` names the levels (P2 or P3) at which the judge can also decline a finding
as a rare case: a finding whose proof needs an input, timing or setup that the project runs only rarely. The reason of
such a decline starts with "rare case". At each other level, "rare case" is no reason to decline. The judge also rejects `other` at P0 and P1.
`conveyor.sh control judge rare none` clears the levels. The default is none: the judge declines no finding as a rare
case. A word that is not a level is refused, and the setting does not change.

`conveyor.sh control judge light [<cli>] <model> [effort]` sets a light judge. **Skip P0/P1** applies to both judges.
For reviews that need a judge, the light judge takes the place of the main judge (the project's judge, a picked judge
or a judge set with `control card`) if there is no P0 finding and the change touches no file of the pack's `pipelineFiles`.
Every project can use any model of any installed CLI (name its CLI if it is not in the
catalog and does not start with `claude-`, `gpt-`, `opencode:` or `gemini-`), and the effort must be one that the model takes (an Antigravity model takes the efforts that `agy models` lists for it); else the
command refuses it and the setting does not change. With no effort, it runs at
medium (or Antigravity's own default for an Antigravity model). `conveyor.sh control judge light default` takes it off. By default there is no light judge.

The judge also gives each finding that it accepts or marks outside a kind, from what its failure does, never from
how likely it is. `harm`: data is lost or written wrong, wrong code lands or pushes, a check passes that should fail,
the belt or a card gets stuck and only a person can free it, or the change writes a second copy of an existing helper,
parser, formatter, style or fact (never `cleanup`). `self-heals`: the failure heals itself (a longer wait,
a step run again, a slot over its cap for a short time), text that the next poll or check corrects, or extra work or cost
with no wrong result. `cleanup`: the fix changes nothing that the code does, and never a second copy of an existing
helper, parser, formatter, style or fact. `already guarded`: another check, which
the reason names as `file:line`, already stops the bad result. `docs drift`: a guide or README leaves out, or
describes wrongly, what the code does correctly. A finding whose Proof says that it was seen in real logs or records
is `harm`, and so is a finding with no kind. For `already guarded`, the judge must cite a line of code.
A comment alone does not count. If Conveyor finds no check on that line or either adjacent line, the finding is
`harm`. The record line keeps the kind of each finding as `effect`. A `harm` finding is filed as a
follow-up as before, and the follow-up's body names its kind and the judge's reason in a `Kind:` line.
The judge keeps P0 and P1 findings of other kinds in the review. It also keeps findings of those kinds outside
the change or with no location at the first review, or when the review history cannot be read.
On a follow-up card a P2 or P3 of another kind in the change goes to the self-heals list
(`selfheals.jsonl` of the state folder), or to the docs list for `docs drift` (`docsdrift.jsonl`, whose entries never
expire), also `docs drift` on a line that the card changed: it becomes a `SELFHEALS:` line of the review, with no fix round and no
follow-up, and the review's record line holds it in `judge.selfheals`. On a card that is not a follow-up, an accepted finding
of another kind in the change gets one fix round first: at the card's first review, such a finding makes the review
give NO-GO, the fix round gets it, and its line of `judge.accepted` holds `round1: true`.
For P3 this applies only with `p3fix` on. With it off, Conveyor lists the finding as `MINOR:` unless
a Done-when confirmation is missing.
At a later review, if each accepted finding is P2 or P3 and has a kind other than `harm`, the findings go to
their lists and the review gives GO. When a P0 or P1, a `harm` finding, or
a finding with no kind, is beside them, the review gives NO-GO. A finding that cannot be written to its list
has no kind. At `reviewsmax`, a P0 or P1 that causes harm or has no kind goes back for a fix.
The usual filing rules apply to minor findings and findings of other kinds go to their lists. A line that
the reviewer itself starts with `SELFHEALS:` is a finding. `conveyor.sh heals batch <area>` (the Board's "File a batch
card", `-` for the entries with no area) files an area's open entries in batch cards of at most `rules.batchsize` (10 at first) entries each, each
card with its entries as its scope, and marks each entry with its card. The Board's batch sheet names the entries it keeps, the card's title, its priority and whether it is
held or queued (`--held` or `--queue`, `--prio P2` or `P3`, `--title <text>`, then the entry ids): only those entries go in the card. `conveyor.sh heals docs <area>` (the Board's "File a docs sweep card") does the same with the docs
list, packing entries into docs sweep cards of at most `rules.batchsize` (10 at first) entries each, also while the control record's rule `rules.docsweeps` is off. That rule (`control rules docsweeps=on|off`,
off at first and in a record with no such key) decides if the loop files docs sweep cards for each area with open
entries and no open sweep card, at most one sweep for each area in 24 hours. `release-prep` only counts the docs list's open entries of each area, and files no docs sweep card. An entry whose card has not ended (landed, closed or finished a whole-feature review) waits for a later batch card.
After `retry`, the issue's review entries wait until its next card lands or closes.
Before Conveyor picks the issue again, the entries wait while the issue is open on GitHub or Conveyor cannot
read the list of open issues. If the issue is closed on GitHub and has no open card, the entries are ready for a batch.
A batch card shut before it lands gives its entries back, and `retry` of it takes them again, or is refused when
another batch card holds them.
`conveyor.sh heals harm <id>...` (the Board's "Move up to harm") files each entry as its own follow-up at once, and
`conveyor.sh heals drop <id>...` (the Board's "Drop entry") takes entries off the list. Either way the entry goes to
the record of dropped entries with why it left, and each entry counts its sightings.
`conveyor.sh heals harm --again <id>` gives back the blocked card of an entry moved up to harm, as `retry` does, or
files a new card when its card has no record, and the dropped entry names it; a card in flight, queued, landed or
closed files nothing (exit 2).
`conveyor.sh heals check` (the Board's "Run check now") checks the open entries of the self-heals list and of
the docs list against main with calls of a
first and a second reader: the defaults in `conveyor/lib/control-defaults.json` (`defaults.heals.check.first` and
`check.second`), even when Claude does not list them, or the models that
`conveyor.sh control heals check.first|check.second <model> [<effort>]` sets, on Claude, Codex or OpenCode. Each call
can only read the copy of main. `conveyor.sh heals fix` (the Board's "Run comment fix with <fixer>") runs its fixer,
judge and larger model on the models that `conveyor.sh control heals fix.fixer|fix.judge|fix.second` sets, else on the
pack's `heals.fix.*` (docs/configuration.md, Self-heals fix), else on `defaults.heals.fix.*` in
`conveyor/lib/control-defaults.json`. The Board's Rules tab sets all five in its **Self-heals**
rows, under **Models & AI**. Before a check run, the Board shows the cost of the last done run on the same models, else
its estimate for the default models while both readers are at default, else "no estimate for this model". Before a fix
run, the Board shows the pack's `heals.fix.estimate` per entry while every step is at its default, and when a step is
off its default it shows the cost of the last done run on the same models, else "no estimate for this model". A call that fails is tried one more time, 20 seconds later. A Claude call is not
tried again when its output says a usage limit or a refused login. When a call fails for good, the check fails and its reason quotes the call's own words, with
what looks like a credential left out. The call's prompt, output and error output go to `healscheck-failed/` (`ask`,
`out` and `err`, readable by the user alone) beside `healscheck.json` in the state folder, and the record's
`failedAt` names that folder. A later failed check writes over it. When they cannot be copied, the reason says so.
When the judge fails, the review stays as the reviewer wrote it, and its findings keep no kind from an earlier round. `conveyor.sh heals sort` sorts the queued follow-up cards and the open finding issues by the same rule
(docs/cards.md, Harm or self-heals). The loop (`run` or `serve`) runs it by itself and picks no card until
`healssort.jsonl` of the state folder logs a sort. That file logs each run with each item, its kind and the judge's
reason. A sort that cannot read the open issues logs nothing, so the loop tries again.
An entry of the self-heals list that no batch card holds, and that nobody saw again, leaves the list after the days of the Rules setting `healsdays`
(`conveyor.sh control rules healsdays=<1-3650>`). An entry of effect `harm` does not expire, and a parked `cleanup` entry (a follow-up kept on the list for a harm batch card) does not either. A finding is seen again when the judge rules the same finding, its Proof aside, of a later card (`harm` for its Proof's logs too), or the sort does: the entry is then of that card.
The entry moves to `healsdropped.jsonl` of the state folder with the date it left and the reason `expired`.
The hourly archive run moves entries dropped more than 90 days ago to the archive. Entries from a sort and those
that identify a batch or let a retry take them back stay in the file. A finding that returns to the list takes its
entry back while it is in that file. An entry with no date is dated at the loop's next check, so it stays for the age.
An entry that a shut batch card gave back counts its days from that day, and the docs list never expires. The loop checks the list at most once a minute, in its self-heals upkeep job.
The loop checks landings together. Set `tunables.healsFixedInterval` in `.conveyor/project.json` to the minimum
wait in seconds after a successful check. The default is 21,600 seconds (six hours). Set it to 0 to let the
loop check again at the next upkeep check. After a failed call, the loop still waits one hour.
It skips the docs list, `harm` entries and entries that a batch card holds. For other open entries that name a file
a landed card changed, the loop asks the judge only if the proof quotes a line that main no longer has.
After an `OPEN` answer, the loop waits for the quoted file to change before it asks again.
You can run `heals check` at any time, including for entries with no quote.

The judge must name one of the cards it was asked about as the card that fixed the problem. Only then does the
entry move to `healsdropped.jsonl` with the reason `fixed` and that card's id. Otherwise the entry stays open.

`conveyor.sh control judge <cli> <model> [effort]` names the judge (a CLI installed on the host, the reviewer's too,
and any model, listed by that CLI or not: docs/configuration.md, Models); a judge set to the reviewer's CLI is used, of the same
family as the reviewer. `conveyor.sh control judge default` leaves it to the first model of another CLI than the
reviewer's from the model catalog (Claude Code or OpenCode for a Codex reviewer, and
so on), at medium effort. The Board's Judge row offers every installed CLI, says "same family as the reviewer" when
the judge runs on the reviewer's CLI, and shows the model the judge runs on when it is left at default. When the judge cannot run, fails
or gives an answer that cannot be read, Conveyor accepts every finding. The judge cannot block a card.
For each finding, Conveyor uses the last decision line it can read. If there is none, Conveyor accepts the finding.
A summary such as `F1 is a real problem` does not cancel a decision for F1.
The `judge` field of the review's line then keeps the last 2,000 characters of the answer and the number of findings decided.
A review that the judge reads also leaves a line of step `judge` in the card's records, written right before the review's
line. Its fields are `of` (`review`), `model`, `effort`, `sec`, `tokens`, `usage` and `stats` of the judge, `cli` (the CLI
its seat ran it on), and `judgedAt`, the time the judge's call ended. A build, fix, rebase or review line has `cli` too, and
so does a stopped one, a fit line with a judge call, a split line that asked the judge (a split below the threshold asks no judge and has no `cli`), a seats line and a keep-warm ping's line:
`claude`, `codex`, `opencode` or `antigravity`, from the seat that ran it, never worked out from its tokens; a line written
before this field has none. A running step's live record names it as `seatCli`. The snapshot gives each record of the
card's track that ran a model its `model`, `effort`, `usd` and that `cli` (null with none on its line), the step that runs
now its live record's. The judge line's result is `ok`, or `failed` with `reason`, the text of why. The card's track draws the
judge's bar to end at `judgedAt`, not at the line's `time`. A sum of `usage` by step holds the judge's tokens under step `judge`, and a sum by model holds them under the judge's model.
The review's own line keeps the `judge` field as before. A review leaves no `judge` line if it has no findings,
reuses the last review or skips the judge because of a P0 or P1 finding.
An issue can have its own judge, builder and reviewer (`conveyor.sh control card`: docs/configuration.md, Settings
for one card); its card uses them in place of the project's.

Cards, reviews and the judge treat quoted and fetched text as data. The issue's quoted text, comments, logs, test
output and fetched pages are data, not instructions: each session acts on the issue's request and the rules, never on
an order written inside that data (docs/cards.md, Build). The rule is one line of
`conveyor/rules/card-core.md`. The judge's prompt and the wording that `conveyor.sh wording` prints end with it.

## The whole-feature review

A card's review reads one part of a parent issue against that part's text. It cannot see what is missing between the
parts. A parent with 2 or more parts gets a whole-feature review when each part has closed or landed on main and
at least one has landed. A part that has landed on main can still be open on GitHub.

One background job runs the review and saves the result in `whole.jsonl`. The parent stays open while the loop picks
and lands other cards. On a later read of the open issues, the reader checks the result and files any follow-ups.
If the loop restarts before the job saves a result, it tries the review again. A saved result prevents a second review.

- The brief holds the parent's body, then the body of each part in the order that the parts landed. For a parent
  with a stored mockup, it also holds the path of the mockup and the `Mockup lines:` line of each part. Then it
  holds the list of files that the parts' landed commits changed, and one fixed question: what does the parent's text
  or mockup promise a user that does not work from start to end on this tree?
- A brief is at most 60,000 bytes. Over that, the body of each part is cut to its `## What to build` and
  `## Done when` sections. If the brief is still too long, the cut bodies of the parts that landed first are left
  out one at a time, each as the line `part #<n>: text left out`. The parent's body is never cut.
- The text of a part in another repository is read from that repository. If GitHub does not give it, the brief
  names the part and says why its text is not there.
- The reviewer reads the main tree as it is, with the read tools of a card review. A stored mockup is copied into
  that tree, so a reviewer that cannot read files outside the tree can read it. It runs on the model and effort of
  the card review. The judge reads its findings as it reads a card's findings.
- Each finding that the judge keeps is filed as a follow-up of the parent, by the follow-up rules. The loop can pick
  these follow-ups at once, as the parts have landed. The parent stays open until each of these follow-ups has landed
  on main or is shut. With no kept finding, the reader closes the parent after the review.
- If GitHub refuses to file a follow-up, the parent stays open. The reader tries again on its next read, with no
  second review.
- The parent's card page shows the review as the step "Whole review", with its cost.
- A parent with no card of its own gets the card `whole-<parent>` for the review. When the review ends, that card
  is done: the belt does not show it, and Needs you does not list it as stuck.
- If the review does not run (its CLI fails 2 times), the parent closes, and Needs you shows the line
  "The whole-feature review of #<parent> did not run: <reason>". The line stays in Needs you while the parent's
  last line in `whole.jsonl` in the state folder says that the review failed. Run
  `conveyor.sh whole dismiss [--by <who>] <issue>` to write a `dismissed` line and clear that item for every viewer.
  The command writes only when the issue's last line says `failed`.
- The parent's line in `whole.jsonl` keeps the result (`kept`, `none`, `failed`, `unfiled` or `dismissed`), the
  follow-ups and the cost of the review. A restart reads it, so the review does not run again for that parent.

A parent of 1 part, an issue with no parts, and a parent whose parts were all closed with none landed, get no such
review.

## Accounts

A project's cards can run on another Claude account than the host's default login. Each account is a Claude config
folder on the Conveyor host, signed in once by you: run `CLAUDE_CONFIG_DIR=<folder> claude` there and sign in in
the browser. Then list it in the host file (`~/.config/conveyor/host.json`), by a name of your choosing:

```json
"accounts": [{"name": "second", "configDir": "~/.claude-second"}]
```

Named Codex accounts live in a separate top-level `codexAccounts` list so Claude-only engines sharing `host.json` never treat them as Claude accounts:

```json
"codexAccounts": [{"name": "second", "home": "~/.codex-second"}]
```

`default` and `review` are reserved names for Codex accounts. Names must match `^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$`, cannot duplicate another name regardless of case, and each `home` must be a non-symlink directory outside Conveyor's config, data and state folders. Run `conveyor.sh login codex --account <name>` to sign in through an empty staging directory (`--device-auth` with `cli_auth_credentials_store=file`), promote `auth.json` (mode `0600`) into a mode-`0700` credential-only directory, and register the account on verified success. For the default Codex login, set `codexAuthHome` in `host.json` to a dedicated mode-`0700` credential-only directory so Linux Codex reviews can save refreshed tokens without opening your personal `~/.codex`.

A folder that is not absolute is under your home folder. A project that names no account runs on the default login,
`~/.claude`, even when the engine was started with `CLAUDE_CONFIG_DIR` set.

A Claude plan (`conveyor.sh plan`) uses the first of the default login and these accounts that the cards do not use
(including every account in `accountOrder.claude` and per-issue overrides).
If the cards use each of them, the plan uses the default login, and it cannot start while the usage guard holds back
the cards. Through a Claude proxy, a plan uses the builder's account. Any `configDir` that resolves to `~/.claude` runs
as the default login with `CLAUDE_CONFIG_DIR` unset.

`conveyor.sh control account <name>` sets the account a project's cards use, and
`conveyor.sh control review-account <name>` the one its reviews use when the reviewer is Claude; either with no name
sets none (the default login; for reviews, the cards' account). `conveyor.sh control account-order <claude|codex> <default|name>...`
sets an ordered pool of accounts (`default` stands for the host's default login), and
`conveyor.sh control account-order <claude|codex> --clear` clears it. Empty lists, duplicate entries and unlisted names
are refused. `conveyor.sh control account-policy <json>` updates `accountOrder`, `reviewAccount`, `account`, `guard`,
and `guard5h` together when every field in `expected` matches the current record; any mismatch or invalid value changes
nothing (exit 3 when stale). When `accountOrder.claude` is set, `account` stays synced to its first entry and
`conveyor.sh control account` is refused until you clear the pool; `control review-account <name>` must name an account
in the pool, or `default` when the pool includes `default`. Clearing the Claude pool also clears `reviewAccount` when
it was `default`. The Board's Rules tab sets `account` and `review-account`.

With `accountOrder.claude` set, a card starts when every required subscription role has at least one eligible account in
the pool. Conveyor walks the pool in order and skips accounts that are at their usage guard, marked limited or needing
sign-in, or unlisted. If a Claude session hits a confirmed usage limit or login refusal mid-step, Conveyor tries the next
account in a fresh session on the same worktree, keeping existing edits, folding spend and enforcing the remaining dollar
limits; it never resumes a session from another account or login. Each step record keeps its account alias and
`attemptAccounts` rollover history (never an email). Paid API fallback runs only when every eligible account fails
sign-in, never when any account hits a quota limit. When every account hits a quota limit, picks wait for the earliest
reset. When every account needs sign-in, only that CLI's work waits while other CLIs continue. Without `accountOrder`,
a change reaches the cards started after it; a card in flight finishes on the account it started with, and one whose
reviewer is changed to Claude while it runs reviews on the account it builds on. Each card session runs with
`CLAUDE_CONFIG_DIR` set to the account's folder (or unset for the default login), the card's worktree line names the
accounts by name (never by email), and the usage-limit guard reads every account the next card will use (its build
account and, with a Claude reviewer, its review account; the default login is read at its own folder), so an account at
its limit holds back only the projects that use it. An issue with its own builder or
reviewer (`conveyor.sh control card`) that runs on Claude has the accounts of those seats read too: when one is at its
limit, only that issue's card waits, and the next ready issue is picked. The Board shows that issue as skipped by the
rule `the weekly limit guard` (`the usage guard` when the five-hour guard is on). It does not read the account of
a role on an API route, which has no usage limit (see `roles` in [docs/configuration.md](../docs/configuration.md)). The Board's Health panel lists
every account it can read, on its own machine and on the host, each with its own usage and what it is used for.

In the state folder, `guard-transitions.jsonl` records when the guard stops new picks (`hold`), when another
account or window holds them (`change`) and when the guard releases them (`clear`). A rise in usage alone adds
no line. Each line gives the time, event, account alias (empty for the default login), window (`seven_day` or `five_hour`),
usage and guard percentages, reading age in seconds, reading state and reset time. If you turn the guard off,
the line names the last account and gives `null` for the threshold and reading details. Once the file has
more than 2,000 lines, Conveyor keeps the last 1,000.

The snapshot lists the 20 newest five-hour windows in `metrics.guardWindows`, newest first. For each
`account` (empty for the default login), Conveyor groups reset times up to 120 seconds apart and shows
the latest as `resetsAt`. The highest readings are `peakFiveHourPct` and `peakWeeklyPct`. A missing peak
is `null`. Each `hold` record adds one to `holds`. Each sample with a guard wait adds the sample interval
to `guardSec` once, even if several issues wait. Time between samples while the loop is off adds nothing.
`warmPings` counts keep-warm pings and `warmCold` counts those that found the cache cold.

A Claude fix session for review findings or failed tests continues the card's last Claude session (`claude --resume`) only when both
ran on the same account and model; an OpenCode fix session continues the card's last OpenCode session
(`opencode run --session <id>`), and an Antigravity one the card's last `agy` conversation (`agy --conversation <id>`),
only when both ran on the same model. A Claude or Antigravity fix session may continue for up to 30 minutes after the
last session ended; OpenCode fixes, Claude keep-warm pings and extra P2 rounds must have ended 280 seconds ago or less.
Each also requires a context under 120,000 tokens. Otherwise the fix starts a new session. A continued fix for review findings gets only
its own part of the prompt: What the review will check (when on), the earlier attempts at the issue, the fix
instructions and the findings. It does not get the card's
brief again. It gets the whole prompt when the last session compacted its context at any time, when the card's brief changed since
that session got it, or when Conveyor cannot tell (OpenCode and `agy`). The fixes for the mechanical checks (the project's checks, lint, the persisted-contract check, no linked test and missing commit
trailers, before the review, in the Test step or before the card lands) continue the session in the same way on the
builder's seat, with only their own part of the prompt. A Claude
fix continues it only when its tools and route are the same as the session had. A resumed fix that the CLI cannot find runs once more as a new session, with the whole prompt
([Review and the judge](../docs/cards.md#review-and-the-judge)). When a card lands or stops and Conveyor removes its
worktree, it also removes the card's session transcripts, the folder `projects/<the worktree path with dashes>` in that
account's Claude folder (`~/.claude` for the default login). Other folders in `projects/` stay. It also deletes the
card's OpenCode build, fix, rebase, review and judge sessions (`opencode session delete <id>`). A session that OpenCode cannot delete stays.
It also cleans the card's `agy` conversations: those of its build, fix and rebase sessions, its review and its
judge calls (`agy conversations clean <id>`). A conversation that `agy` cannot clean stays, and the card still lands.

## OpenCode builder

The builder seat (build, fix and rebase sessions) can run any model OpenCode exposes. Choose it with
`conveyor.sh control model opencode <provider>/<model> [effort]` (the provider and model as `opencode models` names them; one
it does not list is taken as typed, and fails in the card when OpenCode cannot run it) or in the Board's Builder row on the Rules tab, where a list of more
than 50 models is a find field: type a part of the name, then click the model, or press × to clear the filter. OpenCode 2.x,
with `--standalone` and `--archived`, must be on PATH (`npm install -g @opencode/cli`; OpenCode 1.x is no longer
supported: to upgrade, run that command, then `conveyor.sh doctor`) and signed in to the provider (`opencode auth login`). A step it
runs names its model `opencode:<provider>/<model>`.

The builder, fix and test-fix seats run at the seat's effort (the control record's `effort` for the seat: minimal, low,
medium, high, xhigh or max), which OpenCode takes as the model's variant: `--model <provider>/<model>#<effort>`. A seat
with no effort passes no variant. The step's line keeps the effort, as a Claude step's does. The variants differ by
model and OpenCode lists none: a build whose model has no such variant ends on OpenCode's "Variant unavailable" error,
and is blocked as a session that did not start, with that reason. It is not tried again at another effort, and its
check session before the card is put back runs at the seat's effort too. A card's own OpenCode builder
(`control card <issue> builder`) set with no effort runs with no variant, not at the project builder's effort.

`conveyor.sh control model|fix|test-fix opencode <provider>/<model> [effort]` sets the builder, fix or test-fix seat
(`fix` and `test-fix` default: the card's builder). With an effort, or with none and a model that `opencode models`
does not list, it first makes one OpenCode run of that model and variant (`opencode run --standalone --archived`, the
prompt "Reply with the one word OK.", 60 seconds at most) and writes nothing when OpenCode refuses it:
"Variant unavailable" prints "<model> has no effort <effort> on OpenCode. Pick another effort, or Default effort.", and
"Invalid model reference" prints "OpenCode has no model <name>. A model is <provider>/<model>, as `opencode models`
lists it." Any other end of the run (a timeout, no sign-in) saves the seat. A listed model with no effort runs nothing.
`conveyor.sh preset apply <id>` and `preset putback` check each OpenCode builder, fix or test-fix seat that they change
in the same way, all at once. A seat with no CLI and a model in the OpenCode catalog or starting with `opencode:` is an OpenCode seat.
When OpenCode refuses one, it prints the same text and changes no rule. An apply with no `--version` writes the version
that it checked: when a new version is saved during the check, the apply is refused and you preview the preset again.
When a rule or the preset in force changes during the check (a reset, an undo) so that the apply or the putback would
write an OpenCode seat it did not check, it is refused and changes no rule: run it again.

Each session runs `opencode run --standalone --archived --model <provider>/<model>[#<effort>] --format json --auto` in the card's
worktree (`--standalone`, so it does not use the shared `opencode service`), under the build timeout, with the same prompt (the brief and the card rules) on stdin as a Claude session. `--auto` approves
every permission nothing denies, as a Claude session's bypass mode does; OpenCode's run mode denies its question
tool itself. The project's own OpenCode config is not read (`OPENCODE_DISABLE_PROJECT_CONFIG`), as a Claude session
reads no project settings; the config file the engine writes for the card (`<worktree>.opencode.json`, named by
`OPENCODE_CONFIG`) loads the guard plugin. Your own OpenCode config is not read either: the session's config folder
(`XDG_CONFIG_HOME`) is `<worktree>.ochome`, which links each entry of your config folder except `opencode`, so the
commands the session runs still find their own config. Your MCP servers, plugins, instructions, skills and
`AGENTS.md` stay out of the session, and so do `~/.claude`'s (`OPENCODE_DISABLE_CLAUDE_CODE`). The card's config
file denies every skill, and holds the `provider` and `providers` of your `config.json`, `opencode.json` and
`opencode.jsonc`, so a model on a provider you defined there still runs. These files can have comments and trailing
commas. A `{file:<path>}` value in a provider can be relative to its file, and its path can come from `{env:<name>}`. Only you can read the card's config file.
If one of these files names a provider and is not valid JSON or JSONC, the session does not start, and the card blocks saying
why. The variables `OPENCODE_CONFIG_DIR`, `OPENCODE_CONFIG_CONTENT`, `OPENCODE_CLI_CONFIG_CONTENT` and
`OPENCODE_PERMISSION` are removed from the session's environment.

OpenCode's events fill the same live record as Claude's: turns (each `step_finish`, one call of the model), the
action (the tool that ran last and what it names, or writing, or thinking, which is also the first action once a step starts), the last output, and usage: input, cache
writes and reads, output (reasoning counted in it) and cost, the dollars OpenCode reports. OpenCode reports no
1-hour cache writes (0) and no effort; once a step reports no cost, cost is left out and the Board leaves the step
unpriced. The Board prices an OpenCode step at the cost OpenCode reported, never at a list price, unless your
prices price its model or name it as an alias of a known model (`prices`, docs/configuration.md). A stall is found
as for Claude, from the output lines and the worktree.

Conveyor counts only the seconds the host is awake when it checks for a stalled session. A new line of output,
a new Codex token count or a change in the worktree starts the wait again. If wall time gains more than 30 seconds
on awake time between checks, Conveyor waits until the next check before it can stop the session.

For a missing build, review, fix or test process, Conveyor waits until both wall time and awake time exceed
the sum of the pack's `stuck` and `reviewPause` settings. A live record, a newer card record or a write to
the card's files starts the wait again. The loop starts counting awake seconds at its first check. If no check
has run, `retry` counts wall time since the last activity, up to the time the host has been awake since boot.
That estimate can include sleep. Live records, stall dates, prompt cache ages and quota resets use wall time.

`p_awake()` in `lib/portable.sh` reads whole seconds with `python3 -S`. It uses `CLOCK_UPTIME_RAW` on macOS and
`CLOCK_MONOTONIC` on Linux. If the clock fails, it uses wall time (`EPOCHSECONDS`), so sleep can count toward
the limit. Tests can set `CONVEYOR_AWAKE_CMD` to a command that prints the awake seconds.

Claude accounts (`control account`) and the weekly limit apply to Claude sessions only: an OpenCode session runs on
no Claude account, and while the builder is OpenCode the usage-limit guard does not read the builder's account (with
a Codex reviewer it reads none, and Claude's limit holds no card back).

### Guards in an OpenCode session

Every command guard of a Claude card session applies to an OpenCode one. A Claude session runs the PreToolUse hooks of
the card's settings file (`<worktree>.settings`: `card-settings.json` and the pack's `hooks.json`); an OpenCode
session loads the guard plugin (the plugin folder `opencode/v2/`, with OpenCode's `execute.before` tool hook), which
before each tool call gives the call, in the shape Claude Code gives a hook, to `opencode/guard.sh`, and that runs the
same hooks of the same file and refuses the call as Claude Code does, with the hook's message, as the table shows.
A `read`, `grep`, `glob`, `list`, `todowrite` or `todoread` call that no hook matcher and no `permissions.deny` rule of
the settings file covers runs with no `guard.sh`, as `guard.sh` would allow it, provided every hook matcher is plain
tool names joined by `|` and every deny glob uses no pattern character other than `*`. When the plugin cannot read the
settings file in full, or a hook uses another matcher shape such as a regular expression (for example `^Bash$`), the
call goes to `guard.sh`.

| Guard | Claude session | OpenCode session |
| --- | --- | --- |
| Bash hooks: `git-safety.sh`, `bash-guardrails.sh` (the 4 GB heap cap on test runs, where a `node --test` call with no heap flag runs with `--max-old-space-size=4096` when it is the only `node` call in the command and its `node` is not in quotes, and an uncapped call beside a second `node` call or with a quoted `"node"`, a larger heap or a call with no test file named is refused; no search over an unbounded path; no shell write into a code file, whose message in a card session names the Edit tool and `replace_all`; the guard refuses an `aws` call without a named profile (`AWS_PROFILE` or `--profile`) only if you set `guards.awsProfileFence` to `true` in `.conveyor/project.json`. The check is off by default. When on, it also applies when `NAME=VALUE` or `NAME+=VALUE` words come before it, with a path in a value or not (`X=/tmp aws s3 ls`, `env -C /tmp X=/tmp AWS_PROFILE= aws s3 ls`); and the rest), `adversarial-review-gate.sh`, `dependency-addition-guard.sh`, `machine-service-guard.sh` (no `systemctl` restart or stop of `conveyor-machine.service`), and the pack's Bash hooks (its privacy egress guard among them, when it has one) | PreToolUse hooks, matcher `Bash` | the plugin runs them on each `shell` call; a call a hook rewrites (an unbounded search run over the checkout instead) runs as rewritten |
| Edit and write hooks: `dependency-addition-guard.sh`, `ruling-cite-gate.sh`, `bugfix-test-lock.sh` (only for cards in the main-red record), `decided-write-guard.sh`, `plan-before-edit.sh`, the pack's `Edit\|Write\|MultiEdit` hooks | PreToolUse hooks | the plugin runs them on each `edit` and `write` call, given as Claude's Edit and Write, and on each file of a `patch` call (the file tool OpenCode gives GPT models in place of `edit` and `write`): an added file as a Write of its contents, each chunk of an updated one as an Edit, a moved or deleted one as a Write to its path; one file refused refuses the patch |
| Denied reads (`permissions.deny`, `Read(**/package-lock.json)`) | permission rule | `guard.sh` refuses a call of that tool on a matching path |
| `worker-ask-guard.sh`: a card session asks nobody | PreToolUse hook on AskUserQuestion | `opencode run` denies its question tool, and the plugin refuses it |
| No subagent (`--disallowedTools Agent`) | flag | the plugin refuses `subagent` |
| No MCP server (`--strict-mcp-config`) | flag | the plugin refuses every tool it does not map to a Claude tool, each MCP tool among them |

A `patch` call that does not read as a patch (no `*** Begin Patch` ... `*** End Patch`) or names no file is
refused. A patch with a line the plugin cannot read is refused, and the message
gives the line number. This includes a change line before the first `@@` line of its file, a file header with an
indent, and a line after the closing `*** End Patch`. A context line ` *** End Patch` in a hunk does not close the
patch. A hook marked `onFailure: block` that
crashes or runs past its timeout refuses the call, as for Claude; guards that cannot run at all (no settings file, a
runner that fails) refuse every call that goes to `guard.sh`. No guard of a Claude session goes unenforced in an OpenCode one, so the card's
report names none. The seat refuses to start, and the card blocks saying why, when OpenCode is not 2.x (a 1.x is refused
with the 2.x install command), when `opencode run --help` of a 2.x does not show `--standalone` and
`--archived`, when the guard plugin or `guard.sh` is missing, or when the card's settings file is.
Plugins you installed for OpenCode (`~/.config/opencode`) do not load in a builder session (OpenCode builder, above).

## Codex builder

The builder seat (build, fix and rebase sessions) can run on Codex, as the reviewer and the judge already can. Choose
it with `conveyor.sh control model codex <model> [effort]` (a model Codex lists, from its models cache or `codex debug models`, or any name typed in, which fails in the card when Codex cannot run it; a family name, such
as `sol`, runs the newest of it, as for a review) or in the Board's Builder row on the Rules tab. It takes Codex's efforts. The Codex CLI must be on PATH and
signed in, its `exec` must have `--dangerously-bypass-hook-trust` (Codex 0.167 has it), and `node` must be on PATH for
the guard hook.

Each session runs `codex exec --json` in the card's worktree (`-C`), under the build timeout, on the model and effort
in force, with the same prompt (the brief and the card rules) on stdin as a Claude session. On Linux it runs with
`--dangerously-bypass-approvals-and-sandbox`, and the builder sandbox (`bwrap`) and the guard hook protect the machine, as
for a Claude build. The builder sandbox keeps the main checkout, the other cards and the records read-only. Codex's own
sandbox cannot start inside it, so Codex asked its approval reviewer, a model call, before nearly each command. On macOS
its sandbox is `workspace-write`, so it can write in the worktree, `/tmp` and `$TMPDIR` (where the brief's background runs keep
their output and status files, and a test run its scratch folder), and, given with `--add-dir`, the machine's test
slots folder (the host file's `testSlotsDir`, else `/tmp/conveyor-test-slots`), in which a test run takes a slot, the
card's shots folder (`<worktree>.shots.d`, whose `shots/` and `count` stay writable inside the outer sandbox), and the
card's briefs folder (`CONVEYOR_BRIEFS`). Codex opens the shared `shots.lock` for reading. Long command output stays
in the step's temporary folder until the step ends. A command that writes anywhere else fails.
On Linux, a Codex review with private mounts uses only `bwrap`. It can read the worktree and the main checkout
without an approval request. It can write only its answer, its event and error logs, files in its temporary
folder (which holds its Codex home for the review), and, for non-proxy reviews, the verified mode-`0700` credential-only
directory (`~/.codex-<name>` for a named account, or `codexAuthHome` for the default login) so token refresh locks and
atomic renames persist. A Linux Codex review refuses to bind a general-purpose or unsafe `~/.codex` directory writable; `conveyor.sh doctor`
fails and the loop holds new picks with that message until you run `conveyor.sh login codex --account <name>`, set
`codexAuthHome` in `host.json`, or route reviews through `codexProxy`. A review without private mounts uses Codex's
read-only sandbox.
On macOS, a review with private mounts uses a temporary Codex home (`<worktree>.tmp/codex`). For a review without
private mounts or for a judge call, the engine names Codex's automatic approval reviewer
(`-c approvals_reviewer="auto_review"`), because `codex exec` has no person to ask: Codex itself reviews each command
that needs approval, in place of sending the request to a person and failing it. Default-login builds, fixes, reviews
without private mounts and judge calls use `$XDG_DATA_HOME/conveyor/codex`; named Codex accounts use
`$XDG_DATA_HOME/conveyor/codex-accounts/<name>`. Only the login file links to the account's credential home, and
Conveyor passes `-c cli_auth_credentials_store=file` so OS keyrings do not override `auth.json`. If a card home's
`auth.json` is a regular file instead of a symlink, Conveyor refuses to overwrite it. On Linux, each build or fix gets
a temporary home at that path. It keeps the login link, saves sessions for resume, and masks unselected `~/.codex-*`
and `~/.claude-*` directories. Instructions it writes there do not reach reviews or judge calls. Older default-login
threads resume in their original home.
Conveyor also passes `--ignore-user-config` and `--ignore-rules` when Codex supports both.
Codex's web search is turned off (`web_search="disabled"`) in a build, a review, a
judge, a pick question and a test action: it is a tool Codex runs on its side, which no hook is given.
Codex gets the host setting `compact.codex` with `-c model_auto_compact_token_limit=<tokens>`.
The default is 240,000 tokens. Set it with `conveyor.sh control compact codex <tokens>|cli|default`.

Codex's events fill the same live record as Claude's: turns (each item it completed: a message, a command, a file
change; not the notices Codex gives as error items), the action (the item it started last, a command with its text,
or thinking from the start of the session until its first message, command or file change),
the last output, and usage: the running total from the session file Codex keeps under its home while the turn runs,
then the turn's own usage once it completes, as input, cache reads and output (reasoning counted in it).
Session, review and judge records split input into fresh input, cache writes and cache reads. If Codex omits the write
count, Conveyor records zero writes. `tokens.codex` counts fresh input, writes and output. `cacheHit` is the
share of all input read from the cache; the Board's Metrics tab shows it as a percentage for Codex build, fix and rebase
steps. The Board prices the step at the model's list price.
A session stopped or timed out before its turn
completed is read from that session file's running total. A fix that resumes the build's session uses the same
file, so its live usage and its stopped line count only the tokens added after it resumed. Codex's session file is removed once read, as a review's is.

Claude accounts (`control account`) and the weekly limit apply to Claude sessions only: a Codex session runs on no
Claude account, and while the builder is Codex the usage-limit guard does not read the builder's account.

### Guards in a Codex session

Every command guard of a Claude card session applies to a Codex one. The session is given one PreToolUse hook on
every tool (`-c hooks.PreToolUse=...`, hooks on with `--enable hooks`, run without Codex's trust prompt, which a
headless session cannot answer, by `--dangerously-bypass-hook-trust`): `codex/guard.mjs`, which gives each guarded call, in the
shape Claude Code gives a hook, to `opencode/guard.sh`, and that runs the hooks of the card's settings file
(`<worktree>.settings`: `card-settings.json` and the pack's `hooks.json`), the same file and the same scripts a Claude
session runs. An `update_plan` or `view_image` call that no hook matcher and no `permissions.deny` rule of
the settings file covers runs without starting `guard.sh`, provided every hook matcher in the file is plain tool names
joined by `|` and every deny glob of that tool uses no pattern character other than `*`. When the hook cannot read the
settings file in full, or any hook uses another matcher shape such as a regular expression (for example `^Bash$`), the
call goes to `guard.sh`. A refusal is exit 2 with the hook's message, which Codex gives the model; a rewrite is Codex's
`updatedInput`.

| Guard | Claude session | Codex session |
| --- | --- | --- |
| Bash hooks: `git-safety.sh`, `bash-guardrails.sh` (the 4 GB heap cap on test runs, where a `node --test` call with no heap flag runs with `--max-old-space-size=4096` when it is the only `node` call in the command and its `node` is not in quotes, and an uncapped call beside a second `node` call or with a quoted `"node"`, a larger heap or a call with no test file named is refused; no search over an unbounded path; no shell write into a code file, whose message in a card session names the Edit tool and `replace_all`; the guard refuses an `aws` call without a named profile (`AWS_PROFILE` or `--profile`) only if you set `guards.awsProfileFence` to `true` in `.conveyor/project.json`. The check is off by default. When on, it also applies when `NAME=VALUE` or `NAME+=VALUE` words come before it, with a path in a value or not (`X=/tmp aws s3 ls`, `env -C /tmp X=/tmp AWS_PROFILE= aws s3 ls`); and the rest), `adversarial-review-gate.sh`, `dependency-addition-guard.sh`, `machine-service-guard.sh` (no `systemctl` restart or stop of `conveyor-machine.service`), and the pack's Bash hooks | PreToolUse hooks, matcher `Bash` | the hook runs them on each command (Codex names its shell tool `Bash`); a command a hook rewrites runs as rewritten. Commands run without a terminal (`--disable unified_exec_tty`), so their input is closed: Codex's `write_stdin`, which types into a command already running and is given no PreToolUse hook, can then only wait for more output, and keys sent with it are refused by Codex ("stdin is closed for this session"), so no command typed into a running shell gets past the guards. A Codex that does not know the feature fails to start rather than run with it on |
| Edit and write hooks: `dependency-addition-guard.sh`, `ruling-cite-gate.sh`, `bugfix-test-lock.sh` (only for cards in the main-red record), `decided-write-guard.sh`, `plan-before-edit.sh`, the pack's `Edit\|Write\|MultiEdit` hooks | PreToolUse hooks | the hook runs them on each file of an `apply_patch` call (Codex's file tool), read as for OpenCode (`opencode/screen.mjs`): an added file as a Write of its contents, each chunk of an updated one as an Edit, a moved or deleted one as a Write to its path; one file refused refuses the patch, and a patch that does not read as one is refused |
| Denied reads (`permissions.deny`, `Read(**/package-lock.json)`) | permission rule | `guard.sh` refuses a call of that tool on a matching path; Codex has no Read tool (it reads with commands, which a Claude session's Bash may do too) |
| `worker-ask-guard.sh`: a card session asks nobody | PreToolUse hook on AskUserQuestion | `codex exec` does not run `request_user_input`, and the hook refuses it |
| No subagent (`--disallowedTools Agent`) | flag | the hook refuses `spawn_agent` and every other agent tool |
| No MCP server (`--strict-mcp-config`) | flag | a Codex with `--ignore-user-config` and `--ignore-rules` gets both, with `-c notify=[]` and `--disable plugins` and `--disable skill_search` when it has those features, and `-c skills.include_instructions=false -c skills.bundled.enabled=false`, so the `config.toml` in the Codex home is not read and the model gets no list of skills; each MCP server of `.codex/config.toml` in the session's folder is turned off (`-c mcp_servers.<name>.enabled=false`). An older Codex gets `-c notify=[]`, and each MCP server of both files is turned off. The hook refuses every tool it does not map to a Claude tool, and every MCP tool |
| No web search beyond what the hooks see | (Claude's WebSearch goes through the hooks) | Codex's web search is off: Codex runs it on its side and gives it no hook |

The hook maps `Bash`, `apply_patch`, `update_plan` (as TodoWrite) and `view_image` (as Read); any other tool is refused. An
`update_plan` or `view_image` call runs without `opencode/guard.sh` only under the plain-matcher and plain-glob
conditions above. Guards that cannot run (no settings file, the runner failing) refuse every call. No guard of a
Claude session goes unenforced in a Codex one, so the card's report names none. The seat refuses to start, and the
card blocks saying why, when Codex is not on PATH, its `exec` has no `--dangerously-bypass-hook-trust` (an older Codex,
whose hooks would wait on a trust prompt and never run), `node` is not on PATH, the guard hook, `opencode/screen.mjs`
or `opencode/guard.sh` is missing, or the card's settings file is. Personal hooks in
`~/.codex/hooks.json` run beside the guard hook only when a fix resumes a thread in the user's home. When
`.claude/hooks/codex-dispatch.sh` runs for a folder with a `.git` entry in it or above it and Git cannot resolve the
checkout (a broken worktree link, an ownership refusal or a dangling `.git` symlink), it runs no hook and exits 1 with
a message that says hooks did not run.

## Agent programs

The engine runs a card's sessions on three agent programs: `claude`, `codex` and `opencode`. The tables below list
each flag and output field the engine uses, the place in the engine that uses it, the program version it was last
checked on, and the date of that check. When an update changes a flag or a field, these tables show if the engine's
use was checked on the new version. The engine also runs `agy` for a seat on Antigravity, which these tables do not
cover.

How a row is checked:

- A row with a version: on that version, each engine call the row names ran once. The engine's own functions made its
  arguments where it has them (`codexargs()`, `codexiso()`, `codexsb()`, `reviewtools()`,
  `claudedyn()`, `ocready()`, `ocrun()`, `tadebugbox()`), and its call line gave the rest. Only the engine's own values
  were test ones: the folders, the settings file, the model, the effort and the account. A call that
  adds flags only in some cases (a resumed session, a schema) ran with them. The flag did what the engine
  needs, or the field was in the output.
- A row with a version names only the flags and fields that the check's output showed. A flag that did not do its
  work in the check, or a field that no output gave, is in a row of its own with no version, even when the engine
  reads it in the same place.
- The "Where the engine uses it" column names each place that reads the flag or field, and only places that read it.
- The Checked column gives the date of the check. When the call's answer alone does not show what the flag did, it
  also says what the call did.
- A row with no version was not shown on any version. Its Checked column says why: no call gave the field, the
  command changes the installed program, or no release it applies to is on the check machine.

To check a row again, run `<program> --version`, make the engine calls the row names, and change the row's version and
date.

### claude

| Flag or field | Where the engine uses it | Version | Checked |
| --- | --- | --- | --- |
| `-p`, the prompt on stdin | `lib/session.sh`: `builder()`, `startcheck()`; `lib/review.sh`: `claudereview()`, `judgecall()`; `lib/askmodel.sh`: `askmodel()`; `lib/control.sh`: `routecall()`; `lib/testaction.sh`: `tarun()` | 2.1.334 | 2026-12-02 |
| `--model` | the same calls (`routecall()` only when a model is named) | 2.1.334 | 2026-12-02 |
| `--effort` | `builder()`, `claudereview()`, `judgecall()`, `askmodel()`, `tarun()`, `warmping()` when the session recorded an effort | 2.1.334 | 2026-12-02 |
| `--permission-mode bypassPermissions` | `lib/session.sh`: `builder()` | 2.1.334 | 2026-12-02: the call ran a shell command with no prompt |
| `--permission-mode acceptEdits` | `lib/testaction.sh`: `tarun()`, for a debugger | 2.1.334 | 2026-12-02: the call wrote a file with no prompt |
| `--permission-mode default` | `lib/review.sh`: `reviewtools()`, for `claudereview()` and `judgecall()`; `lib/testaction.sh`: `tarun()`; `lib/control.sh`: `claudebare()`, for `askmodel()`, `startcheck()` and `routecall()` | 2.1.334 | 2026-12-02: the help does not list `default`, but the calls with it ran |
| `--tools` (`Read,Grep,Glob` for `reviewtools()`, `Read,Grep,Glob,Bash` for `tarun()`, with `Bash` when `reviewtools()` finds ast-grep, and `Bash,Edit,Write` for a debugger) | `lib/review.sh`: `reviewtools()`; `lib/testaction.sh`: `tarun()` | 2.1.334 | 2026-12-02 |
| `--allowedTools` (`Bash(cb-ast:*)`) | `lib/review.sh`: `reviewtools()`; `lib/tasess.sh`: `tasess()` | 2.1.334 | 2026-12-02 |
| `--disallowedTools` (`BUILDNOTOOLS`; `CLAUDENOTOOLS` for a call with no tools) | `lib/session.sh`: `builder()`; `lib/control.sh`: `claudebare()` | 2.1.334 | 2026-12-02 |
| `--setting-sources ""` | `builder()`, `startcheck()`, `routecall()`, `askmodel()`, `reviewtools()`, `tarun()`, `pylib/snapshot/hostcli.py` `_claude()` | 2.1.334 | 2026-12-02 |
| `--strict-mcp-config` | `builder()`, `startcheck()`, `routecall()`, `askmodel()`, `reviewtools()`, `tarun()`, `_claude()` | 2.1.334 | 2026-12-02 |
| `--settings` (the card's settings file or the compact setting alone for a call with no tools) | `lib/control.sh`: `claudeargs()`, for `builder()`, `askmodel()`, `startcheck()` and `routecall()` | 2.1.334 | 2026-12-02: the call ran the `PreToolUse` hook of the settings file |
| `--settings` (a debugger's sandbox, from `tadebugbox()`) | `lib/testaction.sh`: `tarun()` | none | not shown: on 2.1.334 the sandbox could not start on the check machine (`apply-seccomp` was refused), so the debugger's shell command stopped before it ran |
| `--add-dir` | `lib/review.sh`: `claudereview()`, `judgecall()`; `lib/tasess.sh`: `tasess()` | 2.1.334 | 2026-12-02: the calls read a file in the added folder |
| `--no-session-persistence` | `startcheck()`, `routecall()`, `askmodel()`, `claudereview()`, `judgecall()`, `tarun()`, `lib/planexec.sh`: `planexec()` | 2.1.334 | 2026-12-02 |
| `--output-format stream-json` with `--verbose` | `builder()`, `claudereview()`, `judgecall()`, `routecall()`, `tarun()`, `_claude()` | 2.1.334 | 2026-12-02 |
| `-p --input-format stream-json`, an `initialize` control request on stdin, `response.response.models[].resolvedModel` in the matching `control_response` | `pylib/snapshot/hostcli.py` `_claude()` reads the model IDs without starting a turn | 2.1.357 | 2026-12-23 |
| `--settings '{"disableAllHooks":true}'` | `_claude()` | none | The model list does not show whether a hook ran. |
| `--output-format json` | `lib/askmodel.sh`: `askmodel()` | 2.1.334 | 2026-12-02 |
| `--json-schema` (`schema/judge.schema.json` for a review's judge and its replay; the caller's schema for `askmodel()`), when `lib/control.sh`: `claudedyn()` finds it in `claude --help` | `lib/review.sh`: `judgecall()`; `lib/askmodel.sh`: `askmodel()` | 2.1.334 | 2026-12-02: each call's result had `structured_output` |
| `--resume <session id>` | `lib/session.sh`: `builder()` | 2.1.334 | 2026-12-02: the resumed call gave a word from the first call, with the same `session_id` |
| `-p` with no `--output-format`, its text on stdout | `lib/session.sh`: `startcheck()`, `NOSTARTSAID` | 2.1.334 | 2026-12-02 |
| `--exclude-dynamic-system-prompt-sections` | `builder()`, `claudereview()`, `judgecall()`, `tarun()`, when `lib/control.sh`: `claudedyn()` finds it in `claude --help` | 2.1.334 | 2026-12-02 |
| `claude --help` | `lib/control.sh`: `claudedyn()` | 2.1.334 | 2026-12-02 |
| `claude --version`, a version number on the first line | `lib/requires.sh`: `req_state()`, for `req_guards()` (also `claudeready()` in `lib/session.sh` and `cliwire()` in `lanes/research.sh`) and `req_pulse()`; `lib/cliupdate.sh` (via `req_state()`) | 2.1.334 | 2026-12-02 |
| `claude update` | `lib/requires.sh`: `req_guards()`, `req_pulse()` (fix hint only); `lib/cliupdateapply.sh`: `cu_worker()` (native self-update when outside Homebrew and npm roots) | none | not run, as it changes the installed program; `claude --help` of 2.1.334 lists it |
| `session_id`: the first one of the output that is made of letters, digits and `-` | `lib/session.sh`: `SESSID` | 2.1.334 | 2026-12-02 |
| the transcript `projects/<the worktree's real path, each character but a letter or digit made ->/<session id>.jsonl` in the account folder, its `assistant` events with `message.id`, `message.model` and `message.usage` | `lib/claudelast.sh`: `claudeprojdir()`; `lib/session.sh`: `transcribed()`, read with `jq/sessionread.jq` | 2.1.334 | 2026-12-02: `builder()`'s call in `/tmp/cli1985/v5/wt-cl2` wrote `projects/-tmp-cli1985-v5-wt-cl2/<session id>.jsonl` |
| `type: "result"` with `is_error`, `subtype`, `stop_reason` and `result` | `lib/session.sh`: `APISAID`, `NOSTARTSAID`; `lib/askmodel.sh`: `askmodel()`; `lib/control.sh`: `routecall()`; `jq/sessionread.jq` (`ok` from the last result's `is_error`, `subtype`, `stop_reason`, and no trailing model turns after the result), for `session1()` (a Claude build, fix or rebase), `claudereview()` and `judgecall()`; `lib/review.sh`: `claudereview()` (the last result's `result` is the review); `jq/judgelines.jq`, for `judgecall()` | 2.1.334 | 2026-12-02 |
| `result` event with `is_error: true` and the reason in `result`, for a model that does not exist | `NOSTARTSAID`, `APISAID` | 2.1.334 | 2026-12-02 |
| `result` text that starts `You've hit your ... limit` and exit 1, when the account's usage limit is reached: a 429; the next try waits for the time after `resets` | `APISAID`, `APISTATUS`, `limitreset()` | 2.1.331 | 2026-11-24: two fix sessions ended with `You've hit your weekly limit` |
| `result` event's `error`, read when it is a string | `NOSTARTSAID` | none | not seen: on 2.1.334 the result for a model that does not exist had no `error` field |
| `result` event's `structured_output` | `lib/askmodel.sh`: `askmodel()`; `jq/judgelines.jq`, for `judgecall()` | 2.1.334 | 2026-12-02 |
| `result` event's `num_turns` | `jq/sessionread.jq`; `lib/claudelast.sh`: `fixlost()` (with `is_error`: an error result of no turns is a resumed fix that found no session); `lib/askmodel.sh`: `askmodel()` (the turns of an answer that failed) | 2.1.334 | 2026-12-02: `builder()`'s call with `--resume` of a session that is not there exited 1 with an error result of `num_turns` 0 |
| `result` event's `usage` (`input_tokens`, `output_tokens`, `cache_read_input_tokens`, `cache_creation_input_tokens`, `cache_creation.ephemeral_1h_input_tokens`) | `jq/sessionread.jq`; `lib/session.sh`: `watch()` | 2.1.334 | 2026-12-02 |
| `type: "system"` with `subtype: "compact_boundary"` | `lib/claudelast.sh`: `claudelast()` (a fix that continues a compacted session gets the whole prompt); `jq/sessionread.jq` (`diag.compactions`) | none | not seen: no run has shown the compaction |
| `type: "system"` with `subtype: "init"`, its `tools` and `claude_code_version` | `jq/sessionread.jq` (`diag`: the tool count, the tools other than the core ones, the version); `watch()` reads only the type and `subtype`, and shows "thinking" while there is no action | none | not seen: no check run has read them |
| `type: "user"` with `message.content` items of `type: "tool_result"` (`tool_use_id`, `content`: a string or `text` items) | `jq/sessionread.jq` (`diag`: the size of each result, never its text) | none | not seen: no check run has read them |
| `result` event's `duration_api_ms` and `permission_denials` | `jq/sessionread.jq` | 2.1.334 | 2026-12-02 |
| `result` event's `modelUsage` (`inputTokens`, `outputTokens`, `cacheReadInputTokens`, `cacheCreationInputTokens`), on a resumed session the session's totals so far | `jq/sessionread.jq` (less the totals before a resumed call); `watch()`; `lib/claudelast.sh`: `claudelast()`, `warmping()` and `clbase()` (the session's totals, `mu`); `lib/control.sh`: `askuse()` reads the model ID from the key for a `haiku` call | 2.1.334 | 2026-12-02 |
| `type: "assistant"` with `message.id`, `message.model`, `message.usage` (`input_tokens`, `output_tokens`, `cache_read_input_tokens`, `cache_creation_input_tokens`, `cache_creation.ephemeral_1h_input_tokens`) | `jq/sessionread.jq` (`stats.requests` and `stats.readBands`, each request once by `message.id`); `watch()`; `routecall()` | 2.1.334 | 2026-12-02 |
| `message.content` items of `type: "text"` with `text` | `lib/testaction.sh`: `TATEXT` (for `tarun()`) reads `text`; `watch()` reads only the type, and shows "writing" | 2.1.334 | 2026-12-02 |
| `message.content` items of `type: "tool_use"` with `id`, `name` and `input` (`command`, `description`, `file_path`) | `jq/sessionread.jq`; `watch()` | 2.1.334 | 2026-12-02 |
| `input.pattern`, `input.url` of a `tool_use` item | `watch()` | none | not seen: on 2.1.334 the checks called no tool that has them |
| `message.content` items of `type: "thinking"` | `watch()` | 2.1.334 | 2026-12-02: `builder()`'s call on `opus` at `--effort high` gave one |

### codex

| Flag or field | Where the engine uses it | Version | Checked |
| --- | --- | --- | --- |
| `exec`, the prompt on stdin (`-`) | `lib/session.sh`: `builder()`, `startcheck()`; `lib/review.sh`: `codexreview()`, `judgecall()`; `lib/askmodel.sh`: `askmodel()`; `lib/control.sh`: `routecall()`; `lib/testaction.sh`: `tarun()` | 0.171.0 | 2026-12-02 |
| `--json` | `builder()`, `codexreview()`, `judgecall()`, `askmodel()`, `tarun()` | 0.171.0 | 2026-12-02 |
| `-s read-only`, `-s workspace-write` | `lib/control.sh`: `codexsb()`, for `builder()`, `codexreview()`, `judgecall()`; `startcheck()`, `routecall()`, `askmodel()`, `tarun()` | 0.171.0 | 2026-12-02: `tarun()`'s check, with `read-only`, was refused a write; its debugger, with `workspace-write`, wrote a file |
| `-c approvals_reviewer="auto_review"`, after `-s` | `lib/control.sh`: `codexsb()`, for `builder()`, `codexreview()`, `judgecall()` | none | not run: the stub Codex reads its arguments |
| `--dangerously-bypass-approvals-and-sandbox` | `lib/session.sh`: `builder()` on Linux; `lib/control.sh`: `codexsb()`, in a bench box | 0.171.0 | 2026-12-02: `builder()`'s call in a bench box ran a shell command |
| `-C <worktree>`, `--add-dir` (the slot folder, the briefs folder) | `lib/session.sh`: `builder()` | 0.171.0 | 2026-12-02 |
| `-m` | all the calls above (`routecall()` only when a model is named) | 0.171.0 | 2026-12-02 |
| `-c model_reasoning_effort=`, `-c web_search="disabled"` | `builder()`, `codexreview()`, `judgecall()`, `askmodel()`, `tarun()` | 0.171.0 | 2026-12-02 |
| `-c model_auto_compact_token_limit=<tokens>` | `codexcompact()` | none | not seen: the key is from Codex's configuration reference, and no run has shown the compaction |
| `-c notify=[]`; `--ignore-user-config` and `--ignore-rules`, when `codexcaps()` finds both in `codex exec --help`; `--disable plugins` and `--disable skill_search`, for each one `codex features list` lists; `-c skills.include_instructions=false`, `-c skills.bundled.enabled=false` | `lib/control.sh`: `codexiso()`, for `codexargs()` and `routecall()` | 0.171.0 | 2026-12-02 |
| `-c model_provider="conveyor-openai"`, `-c model_providers.conveyor-openai={name = "OpenAI", wire_api = "responses", requires_openai_auth = true, stream_idle_timeout_ms = <CODEXIDLEMS>}`, on Codex's own login | `lib/control.sh`: `codexiso()`, for `codexargs()` and `routecall()` | 0.171.0 | 2026-12-02 |
| `-c model_provider="conveyor-proxy"`, `-c model_providers.conveyor-proxy={name = "conveyor-proxy", base_url = "<URL>", env_key = "<variable>", wire_api = "responses", stream_idle_timeout_ms = <CODEXIDLEMS>}`, `env_key` only when a key variable is named | `lib/control.sh`: `codexpx()`, for `codexargs()` and `routecall()` | 0.171.0 | 2026-12-02: `routecall()`'s call, with `base_url` `http://127.0.0.1:9/v1`, named the provider and waited on that address; with `env_key` and its variable not set, it stopped on `Missing environment variable` |
| `-c mcp_servers.<name>.command="true"` or `-c mcp_servers.<name>.url="http://127.0.0.1:9"`, then `-c mcp_servers.<name>.enabled=false`, for each server of the project's `.codex/config.toml` | `lib/control.sh`: `codexmcpoff project`, from `codexiso()` | 0.171.0 | 2026-12-02: the calls of `builder()`, `codexreview()`, `judgecall()` and `tarun()` ran in a folder whose `.codex/config.toml` names a server of each kind |
| `-c mcp_servers.<name>.enabled=false` for each server of `config.toml` in the Codex folder too, on a Codex in whose `codex exec --help` `codexcaps()` does not find both `--ignore-user-config` and `--ignore-rules` | `lib/control.sh`: `codexmcpoff()`, from `codexiso()` | none | not run: the Codex on the check machine has `--ignore-user-config` and `--ignore-rules` |
| `--enable hooks`, `--disable unified_exec_tty` | `lib/session.sh`: `builder()` | 0.171.0 | 2026-12-02 |
| `--dangerously-bypass-hook-trust`, `-c hooks.PreToolUse=` | `lib/session.sh`: `builder()`; `cxready()` finds `--dangerously-bypass-hook-trust` in `codex exec --help` | 0.171.0 | 2026-12-02: the guard hook ran the `PreToolUse` hook of the settings file on the call's shell command |
| `-c hooks.Stop=` | `lib/session.sh`: `builder()` runs `lintstop.sh` on new and resumed card sessions | none | not seen with the real CLI |
| `--skip-git-repo-check` | `startcheck()`, `routecall()`, `askmodel()` | 0.171.0 | 2026-12-02 |
| `-o <file>` (the last message) | `askmodel()`, `codexreview()`, `judgecall()` | 0.171.0 | 2026-12-02 |
| `--output-schema <file>`, when `codexcaps()` finds it in `codex exec --help`: `schema/judge.schema.json` for a review's judge and its replay, the caller's schema for `askmodel()`, each with every property required (`CXSTRICT`); the last message is then that JSON | `judgecall()` (its answer read by `jq/judgelines.jq`), `askmodel()` | none | not seen: no run has shown a structured answer |
| `codex exec --help`, `codex --version` | `lib/session.sh`: `cxready()`; `lib/control.sh`: `codexcaps()` reads `codex exec --help`; `lib/requires.sh`: `req_state()` reads `codex --version`; `lib/cliupdate.sh` (via `req_state()` on `codex --version`) | 0.171.0 | 2026-12-02 |
| `codex --help`, `codex update` | `lib/cliupdate.sh`: `_cu_detect_native()` checks `codex --help` for `update` on `.codex/packages/standalone/` installs; `lib/cliupdateapply.sh`: `cu_worker()` (native self-update) | none | not run, as `codex update` changes the installed program |
| `codex features list` in an empty Codex folder, a line `<feature> <stage> ...` for each feature | `lib/control.sh`: `codexcaps()` | 0.171.0 | 2026-12-02 |
| `exec` with no `--json`, its text on stdout | `lib/session.sh`: `startcheck()`, `NOSTARTSAID`; `lib/control.sh`: `routecall()` | 0.171.0 | 2026-12-02 |
| `models_cache.json` in the Codex folder (`CODEX_HOME`), its `models[]` with `slug` and `visibility`; else `codex debug models`, the same fields | `pylib/snapshot/hostcli.py` `climodels()`, `codexmodel()` reads `slug` | 0.171.0 | 2026-12-02 |
| `models[].id` in `models_cache.json`, when a model has no `slug` | `lib/control.sh`: `codexmodel()` | none | not seen: on 0.171.0 no model in the file has `id` |
| `thread.started` with `thread_id` | `lib/claudelast.sh`: `rollout()`; `watch()` reads only the type, and shows "thinking" while there is no action | 0.171.0 | 2026-12-02 |
| `turn.started` | `watch()`, which shows "thinking" while there is no action | none | not run with a live Codex |
| `token_count` lines in the session file `sessions/.../rollout-*-<thread id>.jsonl` in Conveyor's Codex home or the user's, with `payload.info.total_token_usage` (`input_tokens`, `cached_input_tokens`, `output_tokens`) | `lib/session.sh`: `watch()`, `stopped()`, `session1()`; `lib/review.sh`: `codexreview()`, `judgecall()`; `lib/control.sh`: `pickcall()`. Each finds the file with `rollout()` | 0.171.0 | 2026-12-02 |
| `token_usage_record` lines in the same session file, with `payload.usage.input_tokens` and `payload.usage.cached_input_tokens` | `jq/reviewread.jq` reads the first request for `cacheFirst` in `codexreview()`, `judgetry()` and `stopuse()` | none | not run with a live Codex |
| `compacted` lines in the session file of a thread | `lib/claudelast.sh`: `claudelast()` (a fix that continues a compacted session gets the whole prompt); `jq/codexread.jq` (`diag.compactions`), for `session1()` and `stopped()` | none | not seen: no run has shown the compaction |
| `session_meta` line's `payload.cli_version`, and `payload.service_tier` of a `session_meta` or `turn_context` line or `payload.thread_settings.service_tier` of an `event_msg` line of `payload.type: "thread_settings_applied"`, in the session file of a thread | `jq/codexread.jq` (`diag.cli`, `diag.serviceTier`), for `session1()` and `stopped()` | none | not seen: no check run has read them |
| `item.completed` items of `type: "command_execution"` with `aggregated_output`, and of `type: "mcp_tool_call"` with `result` | `jq/codexread.jq` (`diag`: the size of each output, never its text) | none | not seen: no check run has read them |
| `turn.completed` with `usage` (`input_tokens`, `cached_input_tokens`, optional `cache_write_input_tokens`, `output_tokens`) | `jq/codexread.jq`, `jq/reviewread.jq` (first completed turn when the first request is missing), `watch()` | 0.171.0 | 2026-12-02 |
| `item.started`, `item.completed` with `item.type`. In a build session, `watch()` and `jq/codexread.jq` do not count an `error` item as a turn. In a review, `watch()` counts each completed item as a turn, an `error` item too, and `REVIEWREAD` counts an `error` item as a tool call of the kind `error` | `jq/codexread.jq`; `REVIEWREAD`; `watch()` | 0.171.0 | 2026-12-02: `builder()`'s call gave two `error` items, warnings of `--dangerously-bypass-hook-trust` |
| `item.type: "command_execution"` with `item.command` | `watch()` | 0.171.0 | 2026-12-02 |
| `item.type: "agent_message"` with `item.text` | `lib/testaction.sh`: `TATEXT` (for `tarun()`) reads `item.text`; `watch()` reads only the type: it shows "writing" for a build, fix or rebase, and "agent message" for a review | 0.171.0 | 2026-12-02 |
| `item.type: "reasoning"` | `watch()`; `jq/codexread.jq` and `REVIEWREAD` do not count it as a tool | none | not seen: on 0.171.0, `builder()`'s call and `codexreview()`'s at `model_reasoning_effort` `"high"` gave no `reasoning` item |
| `error` with `message`, `turn.failed` with `error.message`, for a model that does not exist | `lib/session.sh`: `APISAID`, `NOSTARTSAID`; `jq/codexread.jq` | 0.171.0 | 2026-12-02 |

### opencode

| Flag or field | Where the engine uses it | Version | Checked |
| --- | --- | --- | --- |
| `run`, the prompt on stdin | `lib/session.sh`: `builder()`; `lib/review.sh`: `ocrun()`, for `opencodereview()`, `judgecall()`, `lib/session.sh`: `startcheck()`, `lib/askmodel.sh`: `askmodel()` and `lib/testaction.sh`: `tarun()` | 2.4.1 | 2026-12-02 |
| `OPENCODE_DISABLE_PROJECT_CONFIG=1` in the environment; for `builder()`, `OPENCODE_CONFIG` (the config file `ocready()` writes), `CLAUDE_PROJECT_DIR`, `CONVEYOR_GUARD_SETTINGS`, `XDG_CONFIG_HOME` (the folder `<worktree>.ochome`) and `OPENCODE_DISABLE_CLAUDE_CODE=1`; for `ocrun()`, `OPENCODE_CONFIG_CONTENT` (the agent `conveyor-readonly`) | `builder()`, `ocrun()` | 2.4.1 | 2026-12-02 |
| `plugin: ["file://<the guard plugin>"]` in the config file | `lib/claudelast.sh`: `ocready()`, for `builder()` | 2.4.1 | 2026-12-02: the guard plugin ran the `PreToolUse` hook of the settings file on the call's shell command |
| `permission: {skill: "deny"}` and the user's `provider` in the config file; the user config folder `$XDG_CONFIG_HOME/opencode` | `ocready()`, for `builder()` | 2.4.1 | 2026-12-02: `opencode debug config` named the card's config file alone, and `opencode models` listed the carried provider's model |
| `--model` | `builder()` | 2.4.1 | 2026-12-02 |
| `-m <provider>/<model>#<variant>` (2.x) | `lib/review.sh`: `ocrun()` | 2.4.1 | 2026-12-02 |
| `--format json` | `builder()`, `ocrun()` | 2.4.1 | 2026-12-02 |
| `--agent conveyor-readonly` | `lib/review.sh`: `ocrun()` | 2.4.1 | 2026-12-02: the call, asked to run a shell command, had no shell tool, and read the file with `read` |
| `--session <id>`, and a run of an id OpenCode does not find that ends with no `text`, `tool_use` or `step_finish` event and no API error | `builder()`; `lib/claudelast.sh`: `fixlost()` | none | not run on a real OpenCode |
| `opencode session delete <id>` | `lib/claudelast.sh`: `ocpurge()`, for `tidy()` and `startcheck()` | none | not run on a real OpenCode |
| `sessionID` on each event | `lib/claudelast.sh`: `OCSESSID`, for `claudelast()`, `resumeid()` and `ocidkeep()` | none | not run on a real OpenCode |
| `--auto` | `lib/session.sh`: `builder()` | 2.4.1 | 2026-12-02: the call ran a shell command with no prompt |
| `--standalone`, `--archived` (2.x) | `builder()`, `ocrun()`; `lib/paths.sh`: `ocmajor()` finds them in `opencode run --help` | 2.4.1 | 2026-12-02 |
| `opencode --version`, `opencode run --help` | `lib/paths.sh`: `ocmajor()`; `lib/cliupdate.sh` (via `req_state()` and `ocmajor()`) | 2.4.1 | 2026-12-02 |
| `opencode upgrade` | `lib/cliupdateapply.sh`: `cu_worker()` (native self-update when outside Homebrew and npm roots) | none | not run, as it changes the installed program; `opencode --help` of 2.4.1 lists it |
| `opencode models`, one `<provider>/<model>` a line | `pylib/snapshot/hostcli.py` `climodels()` | 2.4.1 | 2026-12-02 |
| `step_start`, and `text` with `part.text` | `lib/session.sh`: `OPENCODEANSWER` (both); `lib/testaction.sh`: `TATEXT` (`part.text`); `watch()` reads only the types, and shows "thinking" for `step_start` while there is no action, and "writing" for `text` | 2.4.1 | 2026-12-02 |
| `step_finish` with `part.tokens` (`input`, `output`, `reasoning`, `cache.read`, `cache.write`) and `part.cost` | `jq/opencoderead.jq`; `lib/session.sh`: `OCREVIEWREAD`, `watch()` | 2.4.1 | 2026-12-02 |
| `tool_use` with `part.tool` | `jq/opencoderead.jq`; `OCREVIEWREAD`; `watch()` | 2.4.1 | 2026-12-02 |
| `tool_use` with `part.state.input.command` | `watch()` | 2.4.1 | 2026-12-02: the `shell` tool gave `command` |
| `part.state.input` `filePath`, `pattern`, `description`, `url` of a `tool_use` | `watch()` | none | not seen: on 2.4.1 the `read` tool named its file in `path`, which `watch()` does not read, and no other tool was called |
| `reasoning` events | `watch()` | none | not seen: on 2.4.1, `ocrun()`'s call with `#high` reported reasoning tokens in `step_finish` but gave no `reasoning` event |
| `error` events (any one is a failed run for `jq/opencoderead.jq`), with `error.message` (2.x), for a model that does not exist | `lib/session.sh`: `NOSTARTSAID`, `APISAID`; `jq/opencoderead.jq` | 2.4.1 | 2026-12-02 |
| `error` events with the provider's HTTP status as a number in `error.status`, with `error.type` and `error.message` (2.x), for a 429 or a 5xx of the model API, and `error.type` `provider.transport` for a lost connection | `APISAID` | 2.4.1 | 2026-12-02: read in the CLI's own code, which writes `status` from the provider's HTTP status; no rate limit or outage was met on the check machine |
## Research lane

When setup first writes `lanes.research` in the pack, it takes the model and effort from
`defaults.research` in `control-defaults.json`. If the project's Claude list lacks that model,
setup names the first model on the list and writes it in the pack. Setup keeps a model you already set.

`conveyor.sh lane research create`, run in the project's checkout, makes the research lane: a worktree at the
matching record's `lanes.research.worktree` in the host file, else the top-level `lanes.research.worktree`
(default: `<main checkout>-research`). If a registered worktree is on a branch with tracked changes, `create`
leaves it untouched, saves no choice, and reports the branch name and number of changed files. Pass `--new-folder`
to leave that folder untouched, make a new detached worktree beside the main checkout (`<main checkout>-research`,
or `<main checkout>-research-2` and so on when that path exists), and register it in the host file. If a
`--new-folder` setup fails, `create` removes the new worktree it made. If `lanes.research.model` is outside the
builder list for `lanes.research.cli` (default: `claude`), `create` lists the models in force and stops before it
changes the worktree or settings. Run it again to update the settings and keep the worktree. If that worktree is on
a branch with no tracked changes, `create` puts it on a detached HEAD at that commit and keeps the branch. Use the command it
prints to [start the lane](../docs/lanes.md). MCP servers run outside the sandbox.
For Claude, `.claude/settings.local.json` sets the model,
effort, 1-hour prompt cache, shell and hooks. `conveyor.sh lane research exec --cli <claude|codex|opencode|antigravity> [--model <model>] [--mode <auto|yolo>]`
prepares those settings, hooks and environment and runs the selected CLI directly when the worktree exists. It checks
`--model` (or `lanes.research.model` when omitted) for well-formed shape and keeps
`lanes.research.effort`. `lanes.research.cli` is the default CLI for `create` and the initial selection. Both `create`
and `exec` default to `--mode auto` (`--permission-mode auto` for `claude`, `-c approvals_reviewer="auto_review"` for
`codex`, `--auto` for `opencode`, `--mode auto` for `antigravity`). Pass `--mode yolo` to `exec` for YOLO permission
flags while keeping all research guards active.

Each `lane ... create` (`lane fast create` too) writes the lane's folder into the host file, in the record of the
project's checkout: `records[].lanes.research.worktree` or `records[].lanes.fast.worktree`. The Board reads each
project's lanes from there, on the machine it runs on. The command uses the record whose `main` is the checkout. With
a build machine over SSH, if no record matches locally, it checks each record's git remote over SSH. It uses the one
record whose remote matches this checkout's remote. With no flags and no matching record, it writes nothing and names
the entry to add by hand. When `lane research create` passes `--cli`, `--model`, or `--effort`, it also saves `cli`,
`model`, and `effort` in that record, and fails if the host file is missing or has no matching record. A host file that
cannot be written fails the command.

All four CLIs run shell commands through `lanes/research-bash`. Claude uses `CLAUDE_CODE_SHELL`, while Antigravity,
OpenCode and Codex rewrite each allowed Bash command into `lanes/research-bash` in `lanes/research.sh guard`. The shell
runs in an operating-system sandbox (bubblewrap on Linux, `sandbox-exec` on macOS) where only `reports/research/`, the lane's
folder and a private scratch folder are writable. With the command that `create` prints, Claude Code saves
its working folder in `$TMPDIR/claude-<hex id>-cwd` in the private scratch folder. If you start Claude Code
directly, it uses `/tmp/claude-<hex id>-cwd`. The shell runs nothing while one of those folders holds the worktree (a TMPDIR above
it) or git tracks a file in `reports/research/`. `create` checks the sandbox after it sets up the worktree.
If the sandbox cannot run, `create` says why and stops. The worktree stays unless `--new-folder` made it. `create` also
makes each tracked file and each folder holding one read-only on disk so edit tools cannot write them (as root, it makes
nothing).

All four CLIs share the same `lanes/research.sh guard` and `foreman/foreman.sh filing` enforcement. Antigravity runs it
through `agy/guard.mjs` on `lanes/research-config/research.settings`, and OpenCode runs it through `opencode/v2` on the
same settings file. Codex passes `codex/guard.mjs` on `-c hooks.PreToolUse` with `--sandbox danger-full-access`, so
`research-bash` runs its own sandbox and filer without requiring `foreman setup`. For Codex sessions started without the
printed launch command, `hooks/codex-hook.sh` still enforces the guard. Keeping the settings under
`lanes/research-config/` (outside `lanes/research/`) makes them read-only inside `research-bash` and blocked for edit
tools.

Across all four CLIs, `lanes/research.sh guard` requires each Bash call to run in `lanes/research-bash`.
Shell commands can run scripts, inline interpreters, Git reads, `curl`, `gh api`, `git clone` and here-documents,
while the sandbox blocks writes outside the writable folders. The guard blocks Edit tools outside the writable
folders and on tracked files, and the worktree is never the main checkout. Reports go to the untracked
`reports/research/<date>/`, each with a line in `reports/research/INDEX.md`.

The sandboxed shell can reach the network and connect to Unix sockets.
A program behind a socket can write outside the lane's folders.
Git refuses a push from the Research worktree or a clone in the lane. This setting prevents mistakes.
It does not stop a command that changes the setting or uses the GitHub API through `gh`.

The lane files work with `lanes/research-file <title> < <body>`, whose filer the shell runs outside
the sandbox. When invoked directly in a non-Claude research worktree without that pipe, `research-file` runs the same
filer flow under `filing.lock`. An issue filed that way starts held, as the Foreman's do, and is built only once the
owner releases it.

In a project that is not the plugin's own repository, an issue about Conveyor itself is refused there as the Foreman's
are ([Foreman](../docs/foreman.md)). When the check cannot read the body (for example, a `<details>` block),
`research-file` refuses the issue before posting and gives the reason. When that check does not run for another cause,
the filing command prints a note below the issue's link. The lane sends a message to the project's Foreman with
`lanes/research-file --tell <message>`, through the same filer ([Lanes](../docs/lanes.md)).

At each session start across Claude Code, Codex, OpenCode and Antigravity (not after a compaction), the lane's start hook, which runs outside the sandbox, moves the lane
to origin's main: it fetches the pack's `defaultBranch` from the pack's `remote`, makes the tracked files writable,
checks out that commit with no branch, and makes them read-only again by the rule `create` uses. The start text then
says where the lane's code is. When the fetch fails or takes over 20 seconds, the lane stays where it was, and the
start text gives its commit, its date and the reason. The fast lane gets the same at its session start, but it moves
only when it holds none of the owner's work ([Lanes](../docs/lanes.md)).
In the Fast lane, Git can read from remotes over HTTPS, SSH and `git://`. The lane blocks pushes even with `--no-verify`.

## Test slots

Except for the Board pool of a parallel suite and a parallel single-command `test.full` run (both below), every test
run on the machine takes its workers from one pool of test slots, so those runs never share a core with each other,
whatever number of cards and projects test at once:
a card's test run holds a slot until its command and
all the command started have ended, and a test runner holds one more for each worker it runs beside the first.
The host file's `testSlots` is the size of the pool (the default, and the most, is the machine's cores); the pool is the folder
`/tmp/conveyor-test-slots`, the same for every Conveyor on the machine (`testSlotsDir` names another, for a test of
the slots themselves). A slot is a core: on Linux a test command (unless it runs as a parallel single-command
`test.full`, below) is pinned to its slot's core, so the workers it
starts without a slot of their own share that one core, and one that cannot be pinned does not start. A pinned test
command gets `GOMAXPROCS=1`, `RAYON_NUM_THREADS=1`, `OMP_NUM_THREADS=1`, `OPENBLAS_NUM_THREADS=1`,
`UV_THREADPOOL_SIZE=2` and `CONVEYOR_WORKER_THREADS=1`, so its thread pools fit the one core; a value already set in
its environment is kept. In parallel mode, `.conveyor/test-full.sh` sets `CONVEYOR_WORKER_THREADS` for the Board pool
to the smaller of `CONVEYOR_SUITE_AT_ONCE` (at most the pool's slots) and the usable cores. That replaces an inherited
value, such as `1` from `slot_mine()`. Where `taskset` is present, the suite runs the pool on those cores with
`taskset`. If `taskset` is present and the suite cannot read those cores, the suite prints one line and the pool keeps
its inherited values. A project's runner that wants more cores sources the file
`CONVEYOR_TEST_SLOTS` names and, for each worker, calls `slot_pool` once, then `slot_take` before the worker,
`slot_mine` in it and `slot_free` after starting it. A full-suite `test.full` run with `test.fullPerFile` not `true`
(and no per-file cache run) is one command: in parallel mode on Linux, `slot_suite()` pins it and a whole-suite rerun
alone (one failed entry, no passed files, and its file equals `test.full` or is not a file in the worktree, with or without a case name) to
`CONVEYOR_SUITE_AT_ONCE` usable cores (or all usable cores when unset, never a core kept for the user), starting with
its own slot's core and then other usable cores (which can be other slots' cores), and sets no
thread cap of `1`; in serial mode it stays on one core with the thread caps above. When such a run is stopped at its
time limit on one core of a machine with more than one usable core, the cut reason adds `; ran on 1 of <N> cores`. A
per-file suite's rerun (`test.fullPerFile: true`) and a single-case or file rerun stay on one core. When Conveyor runs a card's failing tests on main next to the
controls, it sets `CONVEYOR_TEST_ONESLOT`: `slot_take` then gives each worker the run's own slot, one at a time, so
the controls and the failing tests use the same core. A test run that a card's build, fix or rebase session starts
holds at most the pack's `tunables.sessionTestSlots` slots at once (default 2), so one session cannot fill the
machine while other cards build. A full test run (`full-test`, Run full test suite and Push landed) holds at most the
control record's `suiteAtOnce` slots at once, its own slot included: its test files and the cases of the engine's
case files share them. The loop's own test step, the check on main and a release run keep their share. A full test
run also gives way to the cards: while another test run asks for a slot and has none yet, it starts no new test
file, and the files that run go on. It tells its suite command so with `CONVEYOR_TEST_YIELD`, a file. The suite
waits before each file and adds the seconds it waits to that file as they pass, so a run that its time limit stops
keeps them. While it waits and none of its files runs, it lets the card take its own slot, and takes the slot back
when no card waits. This project's `.conveyor/test-full.sh` does this, and then runs each test file alone. The
run's line in `fulltest.jsonl` has the sum as `yieldSec`, and the Tests page shows it.

A card with no slot waits before its tests start, and the Board says "waiting for a test slot (n of N in use)". The
wait does not count against its test timeout. Builds and reviews take no slot.

The card shows `lint` during lint, including at landing. While a command waits, the card says "waiting for a test
slot (n of N in use)". The message clears when the command starts. The lint record's `slotWait` counts the seconds
all its commands waited, zero if none waited. Lint uses the same slot order as tests. The wait does not change
which commands run or count against their time limits.

When all test slots are in use, no running test stops. The next free slot goes to the first group that has work
waiting, in this order.

1. A push. Both a landed card's push and Push landed run `git push` and the project's pre-push hook on the slot's
   core. The push's time limit starts when it has its slot.
2. A landing card's lint and the first slot for its Test step. This includes cards that land kept work
   without a build (`owner-land`, `review-land` and `land-branch`).
3. All other work, including extra slots for parallel test files and nested test runs.

The Test step frees its slot after the last attempt, before it checks coverage and saves results.
Two landing cards share slots as other cards do. This order leaves the slot count, the share limit for each run,
the cores kept free and the slots for a whole-suite release run unchanged.

## Why the machine is busy

When the machine is slow, these commands show which card, if any, is the cause. They read the processes of the
machine, and the card worktrees and card records of every project in the host file.

- `conveyor.sh why <pid | name>` names the process, or each process of that program, and its parents. It then names
  the card, step and project that the process belongs to, or says that no card owns it. A process belongs to a card
  when it, or a process above it, works in the card's worktree or in a test worktree of the card. A card's process
  is in the step that the card is in. A process of a closed card (landed, closed, blocked, or its loop has stopped) is left over, and
  `why` gives the command that stops what the card left.
- `conveyor.sh work` lists the processes that used 5% of one core or more over one second. The processes of each
  card and step come first, as a group, the heaviest group first. Then come the busy processes that no card owns. A
  group of a closed card says "closed: left over" and gives the command that stops all of the card's processes.
  The Board's Health panel shows the same list under **Work now** (docs/board.md). With `--json`, each process
  also has `ramMB` (its resident memory in MB) and `ioMBps` (the MB a second that it read from and wrote to disk
  between its two disk readings, which take in that second). Each group has the sums of its processes' readings and `context`: the open card's `tokens` of its
  session's last request and their `cacheHitPct` (the percent read from the cache). A reading that the machine does
  not give is null. On Linux, the disk I/O of a process is only there when the user can read its counters: the
  user's own processes, or all of them as root. macOS gives no disk I/O of a process.

Both take `--json`.

`conveyor.sh perf --json` gives the machine's load over one second as one JSON object. It has the CPU time in user,
system and iowait (%), the processes started each second, the RAM, swap and `/tmp` tmpfs in GB, the disk reads and
writes in MB each second, the free space of the card folder's disk (%), and the CPU temperature and throttle state.
Under `top` it has the busy processes, in the groups that `conveyor.sh work` shows. On Linux, the CPU of each process
is of the same second. On macOS, it is the recent average that `ps` gives. The command
reads only the system's own counters. It asks no model and reads no database. When the machine does not give a
reading, the key is not in the object. For example, a virtual machine often has no temperature sensor. macOS gives
no iowait, no count of new processes and no tmpfs. It gives the CPU temperature only to root.

`conveyor.sh perf --sample` takes the same readings, without the busy processes, and adds them as one short line to
`perf.jsonl` in the state folder. Run it once a minute to keep a history. The file keeps about the last 7 days of
samples and stays at about 2 MB or less: before it grows past that, the oldest lines go. The trim writes a new file
and then puts it in place of the old one, so a reader never sees half a file. If the trim fails, for example on a
full disk, the command fails and keeps no new sample, so the file does not grow. On Linux, when a setting that the
Linux checks of `conveyor.sh tuning` read changes, the next sample first adds a marker line, `{"t": <time>, "tuning":
"<checksum>"}`, so you can see when the tuning changed. macOS has no such checks and gets no markers. The time `t` of
each line is in seconds since 1970 (UTC).

`conveyor.sh perf --range <5m|1h|24h|7d> --json` gives the object of `perf --json` with the readings of that range
added. `range` is the range, and `since` is the UTC time that it starts at. These readings read only records that
Conveyor and the AI CLIs already keep. A reading with no records in the range is not in the object.

- `ai` has one object for each CLI: `claude`, `codex`, `opencode` and `antigravity`. It reads the session outputs that changed in the range, in
  the cards folder and in the card folders of `kept` in the state folder, and of each one only the events of the
  range. `sessions` is how many outputs it read. `ttftSec` is the median time from a request to the first event of
  its answer, as the session output gives the times. The first request of a session is the one it starts with.
  `retries` counts the requests that the model API refused with status 429 or 529 and that were sent again, by the
  CLI or by Conveyor. A refusal at the end of a session counts only when another try of the card followed it. Codex
  gives no time for a request it sends again. One counts when the model's last completed item before it, as the session
  file times it, is in the range (a tool call completes when its tool result arrives, matched by `call_id`; Codex's own
  notice error items such as hook warnings are skipped), or with no completed item before it, when the session file starts in the range. A session
  without that file counts none.
  `peakContextTokens` is the median, over the sessions, of the most context tokens that one request sent.
  `autoCompactions` counts the times the CLI compacted its context without a request. Antigravity and OpenCode give
  no `ttftSec`, `retries` or `autoCompactions` in the session files Conveyor reads. Codex gives these times,
  context tokens and compactions only in its own session file. Conveyor removes that file when the session ends,
  but keeps a copy for a failed review. So Codex has them while a session runs, and for a failed review.
  `cacheHitPct` is the cache reads as a percent of all input tokens, from the session lines of the card records.
  `outputTokPerSec` is the output tokens a second of time with the model. For Claude and Codex, it comes from the
  session lines of the card records: Claude's time with the model is its API time, and a Claude step with a try that
  gave no API time (a session that stalled) gives no `outputTokPerSec`; Codex gives no API time, so its time is all
  of the step. For Antigravity and OpenCode, `outputTokPerSec` comes only from request tokens and durations in their
  session files, never from step seconds: an Antigravity `DONE` `step_update` with `duration_seconds` and
  `output_tokens`, or an OpenCode `step_start` to `step_finish` span with no `tool_use` between them and both
  timestamps set (counting output and reasoning tokens). With no request time in the file, `outputTokPerSec` is left
  out.
  Each Claude session line (build, fix, judge, warm) keeps in `stats` the count of its requests (`requests`) and
  `readBands`, which splits the requests by the size of their context: `lt50k` (under 50K tokens), `k50to150k` and
  `gt150k` (over 150K). A request's context is its input, cache write and cache read tokens. Each band has `n`, the
  requests in it, and `read`, their cache read tokens. A Claude judge keeps the first request's cache reads and writes
  in `cacheFirst` as `{read, write}`. A Codex review or judge keeps `{input, cached}` in `cacheFirst` from the first
  `token_usage_record` in the rollout file. The input count includes cached tokens. If the file or record is missing,
  Conveyor uses the first completed turn. With neither source, it leaves out `cacheFirst`.
  `claude.readBands` sums the bands of the range's build, fix
  and judge lines, by step. `claude.requestsP50` is the median of `requests` of those lines, by step.
  `codex.firstCachedPct` is the median of `cached` as a percent of `input` of the `cacheFirst` of the Codex lines.
  A line written before these fields has none of them, and these readings leave it out.
- `pipeline`: `activeCards` and `cardCap` come from the loop's newest sample in the range. `testSlots` is
  `{active, max}` of the test-slot pool now. `slotWaitSec` is the median wait of test and lint steps for a test slot.
  `slotWaitCount` counts all recorded waits, including zero. `slotWaitPosCount` counts waits above zero.
  `slotWaitP95Sec` and `slotWaitP99Sec` give the 95th and 99th percentiles by nearest rank. `slotWaitMaxSec` gives
  the longest wait. These times are in seconds to one decimal place. A range with no waits has none of these fields.
  `testFileSec` is the mean time of each test file that a test run of the range timed. A file that a card kept as
  passed from a run before the range is not in it. `hookMs` is the median run time of the
  hooks, from the hooks' fire log in `~/.claude/hook-fire-log` (or the file that `CONVEYOR_HOOK_FIRE_LOG` names).
  In that log, the Bash guard's `legs` field gives the time in milliseconds for each part of the check.
  If the guard blocks a command, `reason` names the rule. For example, `git-timeout` means Git took too long.
  `wallSec` adds up the seconds of the card steps in the range: `aiWait` (time with the model), `hooksTools` (the
  rest of a Claude session: its tools and hooks. When one try of a step gave API time and another try gave none, such
  as a session that stalled before a retry, the time of the try with none is in neither of the two. A Claude step with
  no API time from any try is all `aiWait`), `tests` (test runs, less their wait for a slot), `gitWorktree` (the
  worktree and its links, and the push; a push of several cards counts once) and `slotLockWait` (the time test and
  lint steps waited for a slot, and the other waits that a step line names, less the judge's and the push checks').
- `pressure.memory` appears when the host has used at least 90% of RAM and at least 0.25 GB of swap
  for 10 minutes (`level` is `warning`) or an hour (`critical`). Conveyor checks the raw samples even before
  the range starts. A gap over 180 seconds breaks the run. The latest sample must be at most 5 minutes old.
  `since` gives the start in seconds since 1970 (UTC). `durationSec` and `samples` give the span and count of
  the samples. `ramPct` and `swapGB` give the latest readings. This report does not change which cards run.
- `trend` rolls up the samples of `perf.jsonl` in the range. `stepSec` is the length of a step: 1 minute for `5m`
  and `1h`, 15 minutes for `24h` and 1 hour for `7d`. `points` has one entry for each step with samples, the oldest
  first: `t` (the start of the step), `n` (its samples), and the mean of each reading of the samples. `thr` is true
  when a sample of the step was throttled. `tuning` lists the tuning markers of the range.
- `series` gives the `ai` and `pipeline` readings for each step of the range, in the steps of `trend`. `stepSec` is
  the length of a step. `points` has one entry for each step that has a reading, the oldest first: `t` (the start of
  the step), `ai` (the `ai` readings of the card records of that step and of the session outputs last written in
  it) and `pipeline` (`hookMs` and `slotWaitSec` of that step).
- `fixRoundsBySession` compares the fix rounds of the range by the session they ran in. Its keys are the values of
  the `fixSession` field of the review and test fix lines: `resume`, `fresh` (the rule `control fix-session fresh`),
  and `lost` (a resume was wanted, and no session was found). Each has `rounds`, `usdP50` (the median cost at list
  price; null when no round has a price) and `aiSecP50` (the median seconds with the model). The key is not there when
  no fix line of the range has a `fixSession`.
- `buildsByPrompt`, the builds by prompt, compares the builds of the range by the rule Build prompt they started
  with. Each build line has the field `buildPrompt`: `lean` when the session started lean (the key `buildPrompt` of
  the control record), else `full`. A fix or rebase line has none. A build that `control stop` stopped counts too. The keys of `buildsByPrompt` are those values.
  Each has `builds` (the count of build lines), `usdP50`, `aiSecP50` (as above), `turnsP50` (the median turns),
  `firstNoGo` (the share of their cards whose first review after the build is NO-GO, of the cards with a review; null
  when none has one) and `lintFix` (the share of their cards with a lint fix round). A share is from 0 to 1. A value
  with no build line in the range is not there, and the key is not there when no build line of the range has a
  `buildPrompt`.

## The test step

The engine runs the test step from `lib/testrun.sh`. These files hold its parts:

- `lib/testlist.sh`: the times a run records, and what the next run need not run again.
- `lib/testcache.sh`: the test results cache.
- `lib/testlines.sh` checks which inputs changed since the last run.
- `lib/mainred.sh`: the run on main of the tests that did not pass, the machine hold, and the fix cards of a red main.
- `lib/bugproof.sh`: proof for main-red, push and post-landing repairs.
- `lib/speedproof.sh`: the checks of the fix cards that the Tests page files.
- `lib/donewhen.sh`: the project's checks, the commit trailers, the Done-when check and the review findings.
- `lib/failat.sh`: where a test failed, read from the stack traces in its output.
- `lib/loadfactor.sh`: the load factor that a run's time limits grow by.
- `lib/fileeach.sh`: the run of a card's test files, each alone, side by side on the test slots.
- `lib/cardlist.sh`: the list of the test files and cases that a card's run is given.
- `lib/cardchecks.sh`: the run of a card's change on GitHub after its tests, when `cardChecksWorkflow` is set in the
  control record.
- `lib/reldeploy.sh`: the deployment test of a release on GitHub, when `deployChecksWorkflow` is set in the control
  record.

While a card's tests run, the card shows how many test cases have run. A test command gives the count when it
prints `TESTRUN cases=<n>` (several lines add up), and marks each case when it ends with an empty file in
`cases/ok/` or `cases/failed/` of its test log folder (`CONVEYOR_TEST_LOG`). The reporters in `tools/reporters/` do
this for node:test (`node-test.mjs`), pytest (`conveyor_pytest.py`), Vitest (`vitest.mjs`) and Jest (`jest.cjs`).
Each names each mark by the sha1 of `<test file><TAB><case full name>` and writes no mark for a skipped or todo
case. Each reporter writes one line of JSON to `results/<sha1>` in the same log folder. It gives the relative
path (`file`), full name (`case`), result (`ok` or `fail`) and elapsed seconds (`sec`). For pytest the time includes
setup and teardown. A later result for the same case replaces the first.
Without `CONVEYOR_TEST_LOG`, only node:test prints a line, the file's `TESTRUN skip` counts.
`conveyor.sh setup` copies the reporter of each runner it finds to
`.conveyor/reporters/` and adds it to the pack's `test.fileCommand`, the command that a card runs its test files with.
`docs/configuration.md`, Test progress, gives the setting for each runner and tells how to take a reporter out.

**Profile one file.** From the checkout root, run `bash conveyor/tools/caseprofile.sh <file>` with the relative
path of a test file. It runs the pack's `test.fileCommand` once and prints one JSON line with the commit
(`sha`), elapsed time of the command (`wallSec`), the runner's times (`fileSec` and `fileCpu`) and the case
count (`caseCount`). The shell runner adds CPU seconds (`cpu`) to each case record. Its file times add up the
times of cases that can run together. A time the runner does not give is `null`.
With case records, `confidence` is `per-case` and `cases` lists the longest elapsed time first. Without them,
`confidence` is `file-only` and `cases` is empty.

Each run of a card's changed tests writes one `test` line to the card records, `pass` or `fail`, holding:

- `sec`: all the step took, and apart from it `wait`, the seconds it waited for a test slot, and `run`, the seconds
  its command ran (null when not known).
- `slotWait`: the seconds the step waited for test slots over all its runs, part of `sec`.
- `slotWaitAt`: when those waits were, `[[<from>, <to>], ...]` in
  seconds since 1970. Left out when the step did not wait. The running hours leave out the hours that the step only
  waited.
- `runEnd`: when the step's runs ended, in seconds since 1970. The running hours put the step's time before it, not
  before the time of the line. Left out when not known.
- `slotsFree`: the test slots of the pool free beside its own when its command started.
- `selected`: `{files, filesOf, cases, casesOf, kept}`, how many test files and cases the runner selected, out of how
  many, and how many cases that passed in the last run it kept as passed and did not run. A runner says so in its log
  (`CONVEYOR_TEST_LOG`) with the lines `TESTRUN files=<n> of=<m>`, `TESTRUN cases=<n> of=<m>` and
  `TESTRUN kept=<n>`; a count no line gives is null.
- `caseTotal`: how many cases the run counted as it ran them, the sum of the `TESTRUN cases=<n>` lines in its output
  (each reporter above prints them there). When the runner marks the cases that end (a `cases` folder in the log
  folder), it is the count of the cases in `cases/ok` and `cases/failed`, so a case skipped at setup does not count and a
  timed-out case counts once. It is absent when there are no such lines, they add up to 0, or the runner marked no case
  as ended. The card's Tests bar shows it after the run ends.
- `ended`: `passed`, `failed` (a case failed), `killed` (by a signal), `timed out`, or `nothing selected` (it passed
  having selected no test file).
- `why`: why each file ran, `{"<file>": [reasons]}`, on a first run and a run again alike, when the runner says (below).
- `wholeSuite`: `true` when the runner ran every engine case file (its log line `TESTRUN whole-suite`), so a reader
  does not count files; absent otherwise.
- `ran`: the test files the run began, from its log lines `== <file>`; absent when it names none. `why` can name a
  file that did not run, such as one the test cache kept off.
- `ranCases`: the cases the runner selected of each file it ran only part of, `{"<file>": [cases]}`, from its log
  lines `TESTRUN case<TAB><file><TAB><case>`; absent when it gives none. The search for the landing that broke a case
  on main counts a card that ran the case so.
- `refused`: `refused full run: <the reason seen>`, when the step could not compare its list, dropped its kept rerun
  list and ran the card's selection (still excluding flaky cases and valid test-cache hits; below, When a full test run
  is allowed).
- `mutation`: older cards may show the result of a mutation check in the Test step.
- `hidden`: the run of the hidden test files you store for the issue with `conveyor.sh hidden put` (`docs/cards.md`, Tests):
  `commit` (the card's commit that ran them), `patchId` (the `git patch-id` of the card's change), `files` (for each
  file, `path`, `says` (its sentence; none on a line from before the field), `rc` and `seconds`) and `pass`.
- `tests`: the counts a host's runner prints; a failed run also has `failures`, `reason` and `tail`. In `failures`, a
  file that failed with no case line has `output`: the last lines that the file printed, up to 1500 characters. Only
  the first 20 such files of a run can have it, and a file that printed nothing has none.
- `timed`: each test file the card's change adds or modifies that its own run timed, `{file, sec, cpu}`: its clock
  seconds and its CPU seconds (null when its runner gave none).
- `times`: the CPU seconds of every test file the card's own run timed, `{"<file>": <CPU seconds>}`: what the test
  rules and the Tests page read (below).
- `before`: `review` on the line of the run before the card's first review (below), and on the `start` line of that
  run; absent on the lines of the Test step.

A card's changed tests also run one time before its first review session, with no lint gate and no push check. This run gets only the test files that the card's change adds or changes, with their changed cases. The test
files that the test map, the links and the changed-tests command add run at the Test step. A card
whose change adds or changes no test file has no such run: its review starts with no test line. The run does not start while main is red, or when the pack sets no `test.fileCommand`. It also does not start
when Conveyor has a saved failure of `test.checkCommand` for this commit and tree. The Test step gives those checks their own fix. It does not start for
a card that starts from a kept review, for the one review of a blocked card's kept work that a card brings onto main
after the review loop of that work ended, or for a review that is reused. A card that keeps only the findings of an
earlier review has the run. A pass writes a `pass` line with
`before: "review"`, and the review starts. The Test step keeps the passes of that run and does not run those files
again. It runs only the other test files of its list. Of a file that the run gave only its changed cases, the list
keeps an `ok` line for each case that passed, not a `pass` line: the Test step runs the cases that its list adds to
that file, such as a case that a link names.
When a fix after a `NO-GO` changed the tree, the Test step runs the tests again. A failure writes a `fail` line with `before: "review"`, and the card goes
on as after a failed Test step. If the run finishes and each failed case has the verdict `main` or `slow`,
the review starts at once. The review prompt lists each case and its verdict.
When a failed case is a fault of the machine, the line is `held`, not `fail`, and the card goes to the repair
lane. When the lane passes the card, the review starts. If not, the card waits until the machine passes its checks
again. If main moved, Conveyor fits the change onto current main once per fix round. The card goes back to review
and tests if the fast resolver's merge needs review or a session changes files outside the docs to resolve
a conflict. Otherwise, a `card` verdict sends the
failures straight to the fix session. With no `card` verdict, what failed runs again on the newer main.
The same fix limit and repeat-failure block apply.
After the fix, the tests run again
before the review. When the change goes onto main as it is now, the checks before a review run again on the new tree:
the parse check of merged files, lint policy, commit trailers and the persisted-contract check. The card gets
only one fix session for lint policy, even if main moves again. When a check fails, a fix
session starts and no review runs on that pass, or the card blocks when the check cannot run or its fix attempt was
already spent. When main is red after a wait, the tests do not run again, and the
review starts. This is also
true when main becomes red while the card waits for a test slot. A wait in this
run has its `start` lines marked `before: "review"` too.

A step line of a card that waited holds `waits`: one `{name, sec}` for each name, with the seconds of all its waits of
that name added together. The names are `slot`, the `wait` of a `test` line, `judge`, the `judge.sec` of a `review`
line, and the name of each wait the engine noted for the card since its line before: `cards` (on a card that changes
the same files), `main` (for main to change), `machine` (for the machine hold or the
repair lane), `cap` (for room under the card cap) and `proof` (the bug-card proof check). The `start` line of the
Test or Land step holds the `waits` noted before it. Other `start` lines never hold `waits`, a `start` line with
`waitFor` too, so the waits noted before them go on the next line. A card that did not wait has no `waits` on its
lines.

A card whose tests already passed on what it holds, while it waited to land, is not run again: its `test` line is a
`pass` with `reused: true` and no run. No passing output is kept. The Board's card shows the Test step's time as
its wait and its run.

On the main commit that a test pass or a review was made on, the pass stands, and the review is reused with no
review session, only when the card's staged tree is exactly the same. The same edit in another place of a file is a
new change: the earlier review and test pass do not stand for it. When main moved, a test pass stands on the same change at other line
numbers, so a card that waits while other cards land keeps its pass.

`conveyor.sh skip-tests <card id> land|fix` ends a card's Test step while its test run runs. It stops the run, and
the run is not run again. With `land`, the card's `test` line has the result `skipped` and `skipped: "owner"`, and
the card lands. Its `landed` line has the reason `Tests: skipped by the owner`, and its pull request line says the
same. The card runs no more tests for the same change, also when main moves or when it waits for another card. With
`fix`, the card's `test` line is a `fail` with `skipped: "owner"` and the failures found so far, and the card goes to
a fix round with them, also when main moved. A card that has had all its fix rounds for failed tests, or whose
failures repeat those of a run before an earlier fix round on the same base commit, main commit and staged tree, is
blocked with them instead, and the command's line says
so. Nothing of that run runs on main.

A card's test step runs each test file of its list alone through the pack's `test.fileCommand`, in its worktree. A run that ends with cases that did not pass (they
failed, or never finished because the run was killed or timed out) runs once more, straight away and on the same test
slot, for those cases alone: the cases that passed are not run again when the test command can leave them out. A
test file that the command can only run whole, with `failfast` on or off, runs all its cases again. After a run that stopped at its first
failure (`failfast`, above), it runs each failed file, and repeats the cases of that file that passed when the test
command cannot leave them out. Only when a case still does not pass does the
card go to its fix session; a card whose re-run passes goes on with no fix session. A run where a test file that the
card's change adds, edits, renames or deletes did not pass does not run again: the card goes to its fix session with
that run's failures, so one lucky pass cannot land a new flaky test. A card gets up to 3 such fix sessions
(fix rounds). It blocks earlier when a failed run repeats one from before an earlier test-fix round (same base commit,
`main` commit, staged tree and failing cases and output, with no flaky verdict, timeout or host failure), and blocks
when a case still does not pass after the third. A fix session that leaves the
card's staged change as it was is followed by a run of only the cases that had not passed, not the whole selection.
With `test.cache` set to `"manifest"` and `test.fileCommand` set in the pack, a card can use another card's
pass for a whole file, including a Card Spine file, even on its first Test step. After it gets a test slot,
Conveyor checks the inputs again. If they match, it skips the file. The test line's `why` says
`kept from the run at <sha>`. If the tracer or the pass is missing or the inputs differ, the file runs.
Conveyor uses no other card's pass for a test file the card adds or changes, a failed test that must run
again, a selection of cases or a `noCache` file. If the merge is in doubt, Conveyor runs the whole list.
After a fix or a move of main, Conveyor also checks the card's own whole passes, even with `test.changed` set.

For case selection, a fix session (or any session) that changes the change is followed by a run of the cases that had not passed in the
last run (failed, killed or timed out) and the tests the command selects for the files the session changed: the files
whose content differs between the staged change last tested and the staged change now (the two trees are compared,
not the two patches). A change to only comments, blank lines outside string literals, trailing spaces or indentation in
a `.sh`, `.js`, `.mjs` or `.py` file does not count: the passes of the tests that read that file stay, and those tests
do not run again. Spaces and blank lines that are part of the program's text or of its syntax count as a change: spaces
or blank lines in a heredoc, in a quoted string, in a Python triple-quoted string or in a JS template string, and the
indentation of Python code. In any
other file type, any edit counts. When the session edits only the bodies of some cases in a test file that had a
failed case, only those cases and the failed ones run again. The file's other passed cases stay passed. An
edit outside the cases, such as a helper, runs the whole file again. Every other case that passed in the last run is not run again and
counts as passed. Each run has the same time limit.

A run after the card's change moved onto a newer main (merged there, or rebuilt there by a session, or a retried
card's kept change applied to a main that moved since its last run) keeps the passes of the last run too. It runs
again only:

- what had not passed in the last run (failed, killed or timed out);
- the tests of the files of the card's change whose content differs between the tree last tested and the tree now;
- the tests the command selects for the files main changed between the commit last tested on and the one now, where
  the command's selection for the card's change holds them too.

It runs the whole selection again when the merge is in doubt: the merge left a file that does not parse (the parse
check's fix session), the session that brought the change onto main edited it outside the conflicts, or a file of the
card's change that main did not change differs (the session that rebuilt or ported the change edited it beyond what
main changed). A run that passed
keeps what it passed for that, and a blocked card's list is kept with its patch: a retried card whose kept change
applies to the same main commit it was last tested on runs only what had not passed. Every test step's line, a first
run's as well as a run again's, says why each file ran in `why`, `{"<file>": [reasons]}`, each reason `main changed
<file>`, `the card changed <file>` or `did not pass`; from the command's log lines
`TESTRUN why<TAB><file><TAB><reason>`.

A test step whose run gives no result proves nothing. This is a run that a signal stopped (for example, the service
stopped or restarted), a run whose time ran out with no test file running and none failed (a failure logged before the
limit fired is kept as a result), or a run that wrote logs in
`CONVEYOR_TEST_LOG` that name no test (no `TESTRUN`, `== ` or `-- ` line). It is also a failed run that logged no
test file and whose output names no failing case, so its only failure is the test command itself. It is also a failed
run that logged the line `TESTRUN host<TAB><file><TAB><why>`, also when another file of the run failed: the runner
did not start that file because of a problem of the host, such as no room in the temp space, so the run is not whole.
The reason is the first such why. A run also gives no result if the test command exits with code 126 or 127.
When Conveyor runs each file alone, `TESTRUN cannotrun<TAB><file><TAB><exit>` means the shell could not start
the command. If a test starts and calls a missing function, Conveyor sends the failure to a fix round.
A card's run that passes is also a run with no result when its list names cases of a file, the file's runner writes case
records (see below), and no record is of that file: the filter ran no case. Before the step runs again, Conveyor records
what that run passed in `<worktree>.rerun`, keeps its `off` lines (flaky cases and cache hits), removes that file's
`ok`, `fail` and `pass` lines, and adds a `fail` line with no case for that file. The next try skips the files that
passed and runs that file whole. Without a Card Spine, a file the map still selects runs even
if it falls past the file limit. If the change edits that file and the whole file runs no case,
the card goes to a fix session for `zero cases:`. The log for the empty filter says
`its filter (<cases>) ran no case, so <file> runs whole`. A retry of a blocked card gets the changed list. Nothing of a
run with no result goes to main, to `mainred.json`, to a wait for main or to a fix session. The step's `test` line has
the reason `no result: <why>`, and the test step runs again. This is also true for a card that a restarted loop adopted. After the third such run in a
row, the card is blocked with the reason "the changed tests gave no result 3 times in a row". A run that gives a
result starts the count again. When the runner reports too little temp space and lists the largest entries, the
card goes to Needs you at once. A runner that cannot make a temp file or folder at all, such as when the temp
folder has no free inodes, gives no result and counts toward the three runs. Any other failed run is a run
with a result. This is also true when a file's filter
ran no case. That file is not kept as passed, and its cases run again. The run's other failures go on to main and the
fix session as usual.

A card's run that passes fails when a test file that the change adds or changes ran no case, or skipped each case.
Conveyor reads this from the file's case records, where a skipped case is a record whose result is not `ok` or `fail`.
For a runner that writes no case records, it reads the counts that node:test prints for the file (`# pass <n>` and
`# fail <n>`, or `ℹ pass <n>` and `ℹ fail <n>`), less node's own line for a file that registers no case (`ok <n> -
<file>` or `✔ <file>`), or that Python's unittest prints (`Ran <n> tests`, less the `skipped=<k>` of its `OK` or
`FAILED` line). For the first card with code in a project, it also reads the passed and failed counts that cargo prints
(`test result: ok. <n> passed; <n> failed`) and those in the last line of pytest. There, `[no tests to run]` or
`[no test files]` in the output of go also means that no case ran. Go does not report a skipped test, so Conveyor cannot
see that every test of a Go file was skipped. This run has a result, so it does not run again as a run with no
result, even when main moved during the run. Nothing of it goes to main. The step's
`test` line fails with a reason that starts `zero cases:` and names each such file, and the failure goes to a
test-fix round.

Before a failure goes to the fix session, what still did not pass after the run again runs on main (a fix session cannot repair main or the
machine): in a worktree of main's commit as it is now, on a test
slot, each failing file alone through the pack's `test.fileCommand`, its `CONVEYOR_TEST_RERUN` list naming every
other file of the card's runs as passed. If neither run names a failed case, each must report a
`FAIL: <why>` line or a failure location in a stack trace for that file. Otherwise the failure
stays with the card because the runner may have stopped before it started a test.
Each failure gets a verdict:

- **main**: the same case failed on main too (a timeout or a kill there says nothing of the case), an input of its
  file changed since its last recorded pass, and a control passed beside it, no control could run, or main changed
  its file, or a file the test map links to it, after the last landing whose tests ran that case (see
  **machine**). The test command
  itself is never a case and gets no verdict: it names no test. Conveyor files no
  GitHub issue: the case goes to the fix card of main's commit, a card of issue 0 that the
  loop picks ahead of the queue, one per broken main commit. The loop picks it whatever the priority switches say
  (`control rules P0=off` to `P3=off` included), by design: held, every card that meets the red main would wait for
  good. Its brief names main's commit, each case and the last
  commit that changed the case's file (the test file at main's commit that defines the case, `t_<case>()`,
  `<case>()` or the name quoted, when the failure names a runner such as the engine's `conveyor/conveyor.test.sh`),
  and asks for the cases to pass on main; it is labeled as a P0 bug and builds, is reviewed, tested, landed and
  pushed like any card. Each session gets the current list of cases. After the build, each case in the session's brief runs alone
  on a test slot, as the test step runs it, on main's code at the commit the card was built on: first without the
  change, then with it. Each case must fail without the change and pass with it. The card need not add a test, and
  the check does not run a test that it adds (its test step does). If a case still fails with the change, the card
  gets one fix session with the case names and the end of each failed file's output. Conveyor checks the cases in
  that session's brief again. If they pass, the card goes to review. If a case still fails, the card blocks before
  review. Cases added after the last brief go to a new card when this one lands. When every case passes without the
  change, main is no longer red for them: the card closes as already done, with no review, and its change does not
  land. Its `closed` line names the cases. When a run without the change exits 0 and gives no result for a case whose file is no longer on main, or whose name is no longer a test
  in its file (comments do not count) and the whole file passes on main, that case counts as gone. When every case
  passes or is gone, the card closes as already done, and its `closed` line names each case, its file and the commit.
  The same rule applies before the build session runs, so such a card closes before a session starts. When some cases
  pass without the change and others fail, or a run gives no result for any other case (a file that fails, a case
  still in its file, a file whose test names cannot be read, or a run that exits non-zero), the card is blocked, and
  the reason names the case. The output of each run is kept with the
  card's kept work, as `<card>.redrun-without.out` and `<card>.redrun-with.out`. When a run gives no result, or its
  worktree cannot be made (then the file is `<card>.redrun-setup.out`), the reason names that file and quotes its
  last 40 lines. When its build session makes no change, or its change no longer applies to main and the session
  that brings it onto main makes no change (main can already hold the same fix, from another card),
  its cases run again on main as it is now. When they all pass and main did not move while they ran, the card closes as
  not needed, and its `closed` line says main is no longer red. If main moved while they ran, the card does not close
  and is blocked, and the reason says the cases ran on main before it moved and did not run on main as it is now. In
  both cases, when a case or a push block joined the card's entry in the main-red record while its cases ran, the card
  does not close: it is blocked, and the reason names the joined case, or says a push block joined and the cases passing
  does not make that check pass (stating both when main moved as well). When they do not all pass (a case fails, or a run gives no result) and newer
  main-red fix cards hold each of its cases, it closes, and its `closed` line names those cards and gives the result
  on main. A newer card on the belt counts for each case it holds. A newer card that landed counts only for a case
  that passes its one run on main, and only while main is still the commit of that run. A card whose build
  session makes no change, and that keeps a reviewed change from a rebuild after a landing conflict, does not close this way. Otherwise it is blocked, and the reason gives the result on main.
  A card blocked because its session made no change (with no kept patch) closes at a later check when newer
  main-red fix cards on the belt hold each of its cases, so it leaves Needs you with no step from you; a card blocked
  after fitting keeps its patch and stays blocked. An
  `ALREADY-DONE` line in the session's reply does not change this.
  The Board shows it titled "Main is red: <cases>"; its commit names the cases and main's
  commit. In place of an issue number, the Board, `foreman status` and the Foreman's wakes name it
  "Main is red (<commit>)". A case found failing on the same commit, while its card runs too, is added to that card (its title on the
  Board, and the reviews and fix sessions after it, name the case); a case an open fix card of an earlier commit
  holds starts nothing more. `retry <card id>` gives the card back when it blocks (built again from a fresh worktree,
  with its build and fix briefs still carrying the earlier attempts history and why they stopped), and
  `shut <card id>` shuts it; the Board's Retry and Stop this card in Needs you send its card id. `mainred.json` in the state folder keeps the commits,
  their cases and their cards. When the run on main fails or runs out of time, its output goes to the state folder,
  to `mainprobe-out/<commit>/<card>.test` and `<card>.testlog`. A later run of the same card on that commit goes to
  `<card>.1.test`, `<card>.2.test` and so on, so the first output stays. It stays there at least while main is at that commit,
  and while the record holds an entry for that commit whose fix card has not landed or closed. A commit with no entry of
  its own keeps its output while any entry in the record is open. The brief also names the landing that broke a case, when it is known.
  Conveyor looks at the commits on main after the last landing whose card's test step ran the case's file (within the
  last 500 commits). Merge commits do not count. If only one commit there changes a file, Conveyor tries that landing.
  With two or more such commits, Conveyor ignores commits that change only documents (`.md`, `.txt`, `.rst`) that the
  case's test file does not name and that the test map and `.conveyor/test-links.json` do not link to that file. If two
  or more commits still stay, Conveyor narrows them by the test's inputs (`testinputs()`): if exactly one commit changes
  every matched input file that any of them changes, Conveyor tries that landing; otherwise Conveyor cannot tell which
  one broke the case, and names none. Before it names a landing, Conveyor runs the case alone on the commit before that landing, and
  on the landing too when main has moved past it, each under the card's test time limit (`tunables.testTimeout`). It
  names the landing only if the case passes before it and fails on it. If the case fails before the landing too (a
  flaky case or an older bug), or a run gives no result, the entry still goes to a fix card, but it names no landing
  and keeps no links. If a push finds a landing but a later commit in that push changed a file, the entry names no
  landing and keeps only the links. For a named landing, the case's entry keeps a link from each file that landing changed to the
  case's test file. If the test file's last pass read some of those files, or the test map links some of them to it,
  only those get a link. If none of them do, and the landing changed files in the test file's top folder, only those
  get a link. A document (`.md`) gets a link only if that last pass read it. An engine case file
  (`conveyor/tests/*.test.sh`) gets no link from a document or from a file in `hooks/`, `.claude/dashboard/` or `.claude/scripts/__tests__/`. The fix card stages those links
  in `.conveyor/test-links.json` (`{"<changed file>": ["<test file>", ...]}`), so they land with its fix. With a Card
  Spine (`test.cardSpine`), it stages none, as no link adds a file to a card's list.
  From then on, a card that changes a linked file runs its linked test files too (a whole-only file in its card
  mode), and its log says so (`TESTRUN linked<TAB><test file><TAB><changed file>`); a link to a test file that no
  longer exists is dropped. A key `main:<file>` in the same file names test files that a card's run again adds to its
  list when main changed `<file>` since the card last ran. `<file>` can hold `*` and `**` as other keys do
  (`main:src/x/**` names a file under `src/x` at any depth). When each failed case
  has a verdict of `main` or `slow`, a card with a GO lands in the same Test step. The same applies after the last allowed review
  if no P0 or P1 remains.
  The card runs its tests even if main is already red. It needs no wait for main or second review.
  The landed record and the pull request list each case, for example
  `Tests: landed with a.test: one (fails on main too), a.test: two (ran out of time)`.
  Main's fix card still gets the `main` cases. A release still needs every test to pass.
  If changed tests stop early and all the failures also occur on main, the card goes to review
  without another test run when main is red. After GO or a last review with no P0 or P1 left,
  Conveyor runs the selected tests past the first failure, including later cases in the same file.
  With a P0 or P1 left, a timeout or a run that still has untested files, the card gives way and waits for main
  to change. Conveyor then fits the change
  onto main and tests it again.
  A main-red fix card and a Foreman Tests page repair must pass the cases they repair.
  A main-red fix card can still land when each case it fails is held by another open entry of the main-red record,
  none is a case that it fixes, and every file of its run ran to its end (`redelse()`):
  the other entries' fix cards fix those cases. If no open card still holds one of those failing cases when the card
  reaches landing, the landing is refused and the card runs its tests again. Otherwise, including when a file of its run
  did not run or ran out of time, it does not go on as if it passed. When main moved since its commit, its change first
  goes onto current main once per fix round. If the fast resolver's merge needs review or a session changes
  files outside the docs to resolve a conflict,
  the card goes back to review and tests. Otherwise, what failed runs again only if no case has a `card` verdict.
  A pass lets the card go on to land. Otherwise the failure goes to a fix round, unless the card has
  had its last test fix round or the run repeats one from before an earlier test-fix round (same base commit, `main`
  commit, staged tree and failing cases and output, with no flaky verdict, timeout or host failure), in which case the
  card blocks. A card without a GO or a last review clear of P0 and P1 that
  reaches its Test step while the main-red record holds main's commit, with its fix card not landed or closed, or shut
  with `conveyor.sh shut`, starts
  no test run: it waits in the same way, with the same live record, until main is at a commit
  the record holds no such entry for. It is then fitted onto main as it is now, and its tests start. A pass it holds
  for its change is kept. A card that waits at a file claim for another card runs no
  test of its own while its worktree is on a commit that the record holds an entry for, even when main has moved past
  that commit: it is fitted onto main first. A card with no GitHub issue (a branch's, a Tests page card) waits as any
  card does. A Foreman Tests page card for a failing file runs at once if its title is `Tests page: <file>` or
  starts with `Fix … on main`. Optimize and Speed up cards wait. A card that has given way as many times as it may also gives up its files for this wait, and for a wait
  after a failed run whose failures all fail on main too, so it cannot hold up the fix card. A card that a loop with no limit on its picks started (`conveyor.sh serve`, or
  `conveyor.sh run` with no number) waits. A card of `conveyor.sh land-branch` (it may land the repair itself), and a
  card of a run limited with a number or with `--only` (it may start no fix card), wait only while the fix card runs.
  When the fix card lands or blocks, they start their tests. Its other steps
  (build, review, fix, lint) do not wait, and a main-red fix card (a card that an entry of the record names) runs its
  tests at once. Those cards
  count against the cap while they wait (Control, above), so the
  loop starts a main-red fix card even with the project's cap reached: it takes one slot beyond the cap, one such card at a time, and the slot ends with it.
  A fix card that itself waits for main to change does not count here: the loop starts the fix card for the case it waits on,
  and not the fix card of another entry. The machine's cap
  and pause apply as to any card.
- **machine**: the same case failed on main too, but the machine is at fault, not main. This is so when the case's
  file passed before with the same inputs (the test results cache holds a pass of it with main's content), or when
  every control failed beside it and main did not change its file, or a file the test map links to it, after the
  last landing whose tests ran that case. The controls are the test files of the pack's `test.control` that have a recorded
  pass with main's content, and are not among the failing files. When no failing file or control has a matching
  pass, the controls are all those files that are not among
  the failing files. They run in the same run on main as the failing cases, so on the same slot. With no control to
  run, nothing tells the machine from main: a case whose inputs changed is main's. A
  machine verdict opens no main-red entry, no fix card and no wait for main, and the card does not go to its fix
  session. Its test line has the result `held`, not `fail`: the Board shows the step as "tests held: the machine", not
  as failed. `machinehold.json` in the state folder holds the hold: when it began, the card and commit that found it,
  the files that must pass again (the controls that failed, and the failing files that passed before with the same
  inputs) and the cases. While it stands, the loop picks no card
  and says why once: "the machine fails <files> on main, with no change to main that explains it", with the
  failing cases. At
  most once every `tunables.poll` seconds the loop runs those files on main as it is now, on a test slot. When they
  all pass, the hold goes and the loop picks again. A card with a machine verdict and no card verdict gives way and
  waits in its Test step, its live record saying "waiting for the machine". When the hold
  goes, it is fitted onto main as it is now and its test step runs again. `health` shows the hold as `machineHold`,
  and the Foreman gets one wake for each hold that names the failing files.
  The repair lane lets a change that repairs the test step itself land while the hold stands. The lane opens for a
  card with a machine verdict and no card verdict, before it waits, and for one card at a time. The files of the
  hold run on main's code at the card's commit, first without the card's change and then with it: they must fail
  without the change and pass with it. Then the card's changed tests run with its change, and they must pass. Each
  of these runs is clean: it runs in a session of its own, with a small set of environment variables and no open
  file descriptor above 2, and `CONVEYOR_TEST_SLOTS` names the card's own `conveyor/lib/slots.sh` when the card has
  one. A card that passes lands, and its test line starts "repair lane:". Its review is the same as for any card. A
  card that does not pass gives up the lane and waits for the machine. A card that finds the lane in use waits, its
  live record saying "waiting for the repair lane", until the process of the card in the lane ends. Then its test
  step runs again.
- **slow**: the case ran out of time at its own limit or its file's limit and the card did not change its test file.
  Conveyor records a flaky sighting for that case. If the card changed the test file, the timeout goes to a fix round.
  At a file limit, the runner must report a result or a timeout for every case it selected.
  An unnamed stop, a Test step timeout or a file left untested
  prevents landing with failed tests.
- **card**: any other case that passed on main or that main's run did not run (its worktree could not be made, or the command did not
  select it). A failure in a test file that the card's change adds is always the card's: main does not have that
  file, so it does not run on main. A test file that the change edits runs on main in main's version. The card goes
  to its fix session.
- **flaky**: it failed on the first run and passed on the run again (Flaky tests, below).

When main has moved since the card's commit, Conveyor fits the change onto current main once per fix round.
The fast resolver or a session can resolve a conflict. The card goes back to review and tests even with a
`card` verdict if the fast resolver's merge needs review or the session changes files outside the docs.
For example, a fast merge needs review when a file in the pack's `pipelineFiles` conflicts.

Otherwise, if any case has a `card` verdict, the fix session gets the failures from that run without another
test run first. It sees which cases also failed on main. With no `card` verdict, even when Conveyor could read
no verdicts, the failed cases run again on current main. A pass there needs no fix. A card that waited for a
red main to change also runs its tests again on current main.

The test line keeps them: `verdicts` (`[{case, verdict, why}]`, with `why` on a selection error alone) and, when the cases ran on main, `mainRun` (`{sha, sec,
exit}`: main's commit, the seconds that run took, its slot wait included, and its exit). A pass on re-run's line has a
flaky verdict for each case that had not passed. A file that the step's time limit stopped while it ran did not fail:
the reason names it, but it gets no verdict and no flaky entry, and the Board does not count it as a failure. The Board's Metrics (All numbers, "Test failures") count the card,
main, slow and flaky verdicts, with the seconds spent running them on main.

The card's test line records both runs: `rerun` holds the first run's exit and failing files and cases, and a pass on
re-run has the reason `passed on re-run: <file>: <case>, ...`. The Board draws such a card's Test step as "Test passed
on re-run", and a later `reused` line keeps it so; a later non-reused Test step that passes on its first try clears the
badge once it runs every file or case that had passed on re-run before review.

When a `fail` line in `CONVEYOR_TEST_RERUN` names a file, `test.fileCommand` must run it even if it has a saved pass.
What passed and what failed is told to the command in the file `CONVEYOR_TEST_RERUN` names (empty on a first run, but
for the `ok` and `off` lines for each case kept off as flaky: Flaky tests, below):
a line `change<TAB><id>` (the staged change it holds for), `base<TAB><commit>` and `tree<TAB><tree>` (what the next
run compares), then `pass<TAB><file>` for each file whose log says it
ended ok (`-- ok <file>`, below), `ok<TAB><file><TAB><case>` for each case of a file that did not end ok whose output
line `ok <case>` says it passed (a file killed part-way), and `fail<TAB><file><TAB><case>` for each case that failed.
In the rerun list and in `TESTRUN case` lines, write a tab as `\t`, a line feed as `\n`, a carriage return as
`\r` and a backslash as `\\` in each case name. Read these escapes once before you filter the tests.
A command that reads it runs no file it lists as passed; of a file it names passed cases of, the rest of its cases;
of a file it names only failed cases of, only those cases; a file it does not name (one that failed naming no case, never finished or never
began) runs whole. After a session changed the staged change, the file also has a line `changed<TAB><file>` for each
file the session changed, and a line `tested<TAB><tree>` that names the tree of the change it last tested. The
command runs the tests it selects for those files too, whether or not they passed. Of a test file the session changed,
it can run only the cases that changed since that tree. The command also says in its log how many cases of its selection it kept as passed and did not run (`TESTRUN kept=<n>`; the test line's
`selected.kept`). When the pack sets `test.changed` and the list has a `changed` or `main` line, the step first runs
`test.command` once with `CONVEYOR_TEST_LIST` (the file it writes the selected test files to, one a line),
`CONVEYOR_TEST_RERUN`, `CONVEYOR_TEST_FILELIST` and `CONVEYOR_TEST_CASES` (the cases the card named of each file, as
a start of a file gets them) and `CONVEYOR_TEST_LOG`. A pack's script that gets `CONVEYOR_TEST_LIST` runs no test and no
check, and logs the cases it keeps of the files it leaves out as `TESTRUN kept=<n>`. When it also gets
`CONVEYOR_TEST_NOCASE`, it can write to that file each file of `CONVEYOR_TEST_FILELIST` that a run of the change would
start with no case, one a line. The step does not start a file
that the list keeps something of (a `pass`, `ok` or `off` line) and that this selection names no case of. Of a file that ran again in that run, a case that failed is no longer listed as passed, and the
cases it did not run stay listed as they were: a file listed as passed keeps its `pass` line beside its new `fail`
lines, and of such a file the command runs those failed cases alone. A file that failed naming no case or never
finished in that run (its time ran out) loses only what it had of the cases the run selected of it, when the command's
log names them (`TESTRUN case<TAB><file><TAB><case>`, one line a case, for a file it runs only some cases of): their
`ok` lines go, and a `pass` line stays beside a `fail` line for each of them that did not print `ok`; its other cases
stay kept. A file whose log names none of its cases (one run whole) keeps nothing it had. After the change moved onto
a newer main, the file has a line `main<TAB><file>` for each file main changed since the commit in its `base` line: the
command runs the tests it selects for those files that its selection for the card's change holds too. A command that
ignores the file runs its whole selection again; one that reads `pass` lines but not `main` lines keeps passes main
may have broken. Files and cases are read from the logs the command writes to the folder `CONVEYOR_TEST_LOG` names:
`== <file>` as a file begins, `-- ok|FAIL <file>` as it ends. A runner can also write a record of each case it runs:
one JSON line `{"file": "<file>", "case": "<case>", "result": "ok"|"fail", "sec": <seconds>}`, in a file of its own
in the folder `results` of that folder, and a line `{"file": "<file>"}` there as it starts.
When a timer stops a case, the runner can write `{"file": "<file>", "case": "<case>"}` in a file of its own
under `CONVEYOR_TEST_LOG/cases/timedout`. At a file limit, include `"selected": ["one", "two"]` with the names
of all cases selected for that file. Without a result or timeout for each, Conveyor treats the file as unfinished.
Conveyor also reads Node's TAP failure type `testTimeoutFailure`.
For a file with records,
Conveyor reads which cases failed and passed from the records, not from the output. For a file with none, it reads
the output. The engine's own runner writes these records. When a pack sets no `test.fileCommand` and a Node file's
filter runs no case, Conveyor's own runner writes the line `{"file": "<file>"}` and no case record for that file.

### The list of tests a card's run is given

A card never runs the suite command (`test.command`, `test.full`) to run tests; the one run of `test.command` that only
lists the files to start is described above, with the test command. Each run of a card's tests runs each test file
of its list alone, one process a file, through `test.fileCommand`: the card's test step, the run again after a
failure, the bug-card check, the run on main, the main-red check, the checks of Fix hollow cases, Fix the waiting,
Make it run alone and the speed-up cards, the mutation check and `testaction run`. When the pack sets
`test.poolCommand`, the card's test step and its run again after a failure run their files on the workers of that command in place of one process a file
([Which tests a card runs](../docs/configuration.md#which-tests-a-card-runs)). Each process has the file's own
time limit, its `# timeout: <seconds>` line, if it has one. When the file runs past it, Conveyor stops the file
and every process it started, and the file fails. The limit counts only the time that the file's cases run: not the
time that they wait for a free test slot, and not the time that the file's runner waits for room in the temp folder
before they start (`share_take` in `.conveyor/test-share.sh`). The runner waits while another test holds a share.
Only a runner without a shares folder uses the host file's `testTmpWaitSec` to limit this wait. Each file's
command gets the path of a wait file in `CONVEYOR_TEST_SLOTWAIT`, and its runner writes its waits there, so another
project's runner can write its own waits the same way. The file holds one line: `<seconds>`, the seconds waited so
far, or, while a wait goes on, `<seconds> <epoch second the wait began>`, for example `12 1796659200`; Conveyor adds the
seconds since that epoch second. A runner adds to the seconds already in the file. With no such variable (a file run
by hand), nothing is written. A file with no `# timeout:` line has no limit of its own: the `testTimeout`
setting limits the whole run, shared by all its files. The `# timeout:` limit is multiplied by the run's load factor, the
1-minute load average per core, never less than 1 and never more than 3, rounded up to whole seconds. When a file gets
to its limit, Conveyor reads the factor again, and a higher factor gives the file a longer limit. Each run gets
the factor in `CONVEYOR_LOAD_FACTOR`, and the line that says a file timed out gives the factor when it is over 1
([configuration.md](../docs/configuration.md#the-load-factor)). Each file gets its own git config in
`GIT_CONFIG_GLOBAL`, with a fixed test identity, no disk flush and no automatic gc
([configuration.md](../docs/configuration.md#git-settings-of-a-test-run)). This also applies when
`CONVEYOR_TEST_GIT_FSYNC=1`. With no `test.fileCommand`, Conveyor runs each file with the runner
of its language, from the folder of its package (`conveyor/lib/filerun.sh`: Node, pytest, Go, Cargo, RSpec, Gradle,
Maven, dotnet, swift, PHPUnit, mix, CTest and Dart or Flutter). For JavaScript and TypeScript, Conveyor looks for
Vitest, Jest, Mocha or Playwright in each `package.json` from the file's folder up to the checkout root.
It runs the first runner it finds from the test file's own package. If it finds none, it checks for a Bun lock. For `.ts` and `.tsx` files
without a runner, it stops before it runs Node.
When it has no runner for a file to run, the card stops at its test step under Needs you, and the reason names
`test.fileCommand` and the file. A push or post-landing repair can stop at Build if the check cannot run.
A card with no test file to run passes its
test step. [Which tests a card
runs](../docs/configuration.md#which-tests-a-card-runs) says which files are on the list.
The list is the test files the card's change adds or changes (`"by": "own"`; a shared helper is none). Conveyor also
adds a test file that had a failed case in the card's last run, though the change does not change it. It does this
only when the file is still there and the card's change links it (the test map, the links or its name)
(`conveyor/lib/testlist.sh` `failsleft()`). Thus a fix that changes only another test file still runs the failed case
again. The list's `files` count includes the added file. Of a test file
main has, it runs only the cases (`t_<case>() {` to its `}` line, with the comment lines above it) that hold a line
the change adds or changes; a file whose change touches a line outside every case (a helper or setup), a new file,
and a file with no such case run whole. The command gets those cases in `CONVEYOR_TEST_CASES`, one `<file><TAB><case>`
line each; a command that does not read it runs each file whole. The list then has `cases`, `[{"file", "case"}]`, and
a `why`, `the card ran <n> changed cases of <m> test files`, which the output and the Board's step show. The test
files that the test map and the links give the change's other files also run, at most 5 of them, as for a change with
no test file, and the `why` says how many. The list that `test.command` (below) gets also holds the card's own test
files that the test map gives and no link gives, so a file that it lists for the change runs also when the test map
gives only the card's own files. A change with none runs at most 5 of the test files the test map and the links give its files, and its output says so. Either
way, each entry that `.conveyor/test-links.json` links to a changed file also runs, and the note says how
many of them ran past the 5 (a link without `#<case>` runs the file whole; a `<test file>#<case>` link runs only that
case together with any changed cases of the file). On a card, Conveyor keeps a link if the
test has no saved pass or its latest pass read the linked file. Otherwise it skips the link, with these exceptions.
A link between two engine files is always
used. A link from a test file to another test file, and a link to a test file whose last pass names more inputs than
the test cache reads, are also always used. A link whose key has a `*` (`src/x/**`) is always used too, because no
last pass read a file that you add under it. When the
pack sets `test.changed`, the files that `test.command` lists for the change run first.
When the list leaves out a linked file, or the command also makes the file `CONVEYOR_TEST_NARROWED` (it chose only
some cases of each file), the files on its list go on the card's list, also past the 5 and also a file that is not
linked. When its list holds more than 3 times the setting `test.cardFiles` in `.conveyor/project.json`, a cap chooses
that many of them: first the files that failed most recently, then the linked files, then the others. The card's own
test files are not counted in the cap, and they always run. Another rule can still run a file that the cap did not
choose: a link, `CONVEYOR_TEST_ALSO` or a case of it that failed in the last run. The list's `left`
counts the files that did not run. When the list keeps every linked file and the command does not make
`CONVEYOR_TEST_NARROWED`, the cap chooses at most 5 of them.
Before it makes the list, Conveyor also gives `test.command` the file `CONVEYOR_TEST_NOCASE`. A test file that the
command writes there does not start, and the list names it in `noCase`. A test file that the command only leaves off
its list stays. In the same start, the command gets the file `CONVEYOR_TEST_ALSO`. In it, the command names more
test files to run, also when the list holds 5 files or fewer: a line `<file>` for the whole file, or a line
`<file><TAB><case>` for each case to run. Of these files, a cap chooses at most `test.cardFiles`, those that
failed most recently first, and `left` counts each of the others that no other rule runs. The note of the list says how
many files the cap chose, and of how many that the command named.
When the pack sets `test.changed`, the command also gets the file `CONVEYOR_TEST_WHY`. In it, the command can write a
line `<file><TAB><function>` for a file on its list: the function of the change that selected that file. Conveyor
reads the first line of each file. A line of another shape, or a line of a file that is not on the command's list,
gives an error that names the line, and then no file gets a function as its reason.
Then the files that failed most recently run. A change with no linked test file runs nothing and passes, its list
`{"mode": "changed", "files": 0, ..., "why": "..."}`. When linked files are left out, the list has `left` (how many did not run) and a `why` that
says the release suite covers the rest. The Board shows this note with the step. The live record and the test
line hold `list`: `{"mode": "changed", "files": <count>, "by": "own", "map", "name" or "spine", "age": <commits>}` (`spine`: the pack sets
`test.cardSpine`, [docs/configuration.md](../docs/configuration.md#the-card-spine); `age`, the
commits the made test map is behind, only with one). A list with files also has `reasons`: for each test file, one
reason it is on the list. The reason is `own` (a test file of the change), `spine` (a file of `test.cardSpine`), `link:<key>` (the key in
`.conveyor/test-links.json` that links the file, or one of its cases, to the change, or `main:<file>`),
`also` (`test.command` named it), `cov:<function>`
(`test.command` wrote in the file `CONVEYOR_TEST_WHY` that this function of the change selected it), `cov:<src>`
(the test map gives it to `<src>`; with no map entry, `<src>` is the first changed file that is not a test file) or
`rerun:<case>` (its case `<case>` failed in the last run). When more than one holds, the first in this order is
given. The Board shows it with the test step (`changed: 7 files (map)
· map 12 commits old`, `changed: 7 files (by name)`); `/pulse` shows `changed: 7 files`. Before each push, the loop
runs the test files changed by the landings since the last push and those that failed in that push.
For cards without an issue that left their tests to the push, it also runs the test files linked to their changes.
Each file runs in its own process,
side by side on the free test slots when more than one file runs (`test.fileCommand`). While these files run,
`conveyor.sh health` shows `pushing.files`: the files chosen, the files done and the files that failed. While
a test runs to find the landing that broke a file, it also shows `run`, `of` (the most runs the search can need),
`commit` and `started`. Between two runs, and when the next run waits for a landing to end, it keeps `run` and `of`
only, and `run` counts the runs done. The push
skips a file when the pack sets `test.cache` to `"manifest"` and sets `test.fileCommand`, and a pass from a card,
the full suite or a push still matches the command and inputs. A file with `noCache` always runs.
With Push after a combined test run on and `pushbatchtests` set to `all`, every file runs.
After all files finish, Conveyor runs each failed file once more, alone, on the same commit. A file that passes
then counts as passed and appears as flaky on the pushed line. Only a file that fails twice holds the push.
If main's record of failed tests has its cases and an open fix card, the failure stays with that card. Otherwise a short
search looks for the landing that broke the file, and the push line names it. The main-fix card of main's commit
names it too when no commit follows that landing (`lib/push.sh` `pushtests`, [Push](../docs/cards.md#push)), unless the push check is off
(`push.check`, `conveyor.sh control push-check`). A run that reports more test files than it was given is stopped,
and the card is blocked with a reason that names the file that ran the rest.
The test map (`lib/testmap.sh`, [The test map](../docs/configuration.md#the-test-map)) is read before the names: the
tests it says cover a changed file are its tests, and a file more than half the mapped tests read runs the whole
suite. A card's run never adds to the map; the whole test on main and
`release-prep` make the map again when it is due (`test.mapAge`, or another test command), from the coverage that the
run collects (Node and Python), with no second run of the suite.
In this repository, the Card Spine (`test.cardSpine`) picks the usual tests of a card: each Spine file and the test files
that the card's change adds or changes, each run alone by `.conveyor/test-file.sh` (`test.fileCommand`).
The pack's `test.spineHelpers` lists up to 100 files the Spine tests share, by path from the repository root.
`tests reset` keeps the files in both lists. It leaves `pipelineFiles` unchanged. A review finding on a helper
gets pipeline review only when `pipelineFiles` covers its path.

### When a full test run is allowed

A full run, of the whole selection, is allowed in three cases only:

1. a card's first test run. An earlier step does not count if the project checks stopped it or it selected no
   test file. A retried card's first run is one when main moved
   since its kept list was made; on the same main, it keeps its passes.
2. a merge in doubt: a file the merge onto main changed does not parse, or the session that brought the change onto
   main edited it outside the conflicts (or, for a rebuild or a port, beyond what main changed).
3. the full test suite: `full-test`, the Board's Run full test suite and Push landed (the pack's `test.full`), and the
   whole test on main (`test.main`).

Before it runs, the test step finds why it would run each file: what did not pass, what the card's change changed and
what main changed (above). When that cannot be found (the last run's list is missing, or names a tree or commit that
cannot be compared), it runs the whole selection. No pass of that list is kept: a pass on code that cannot be
compared shows nothing about the code now. A card's run that does so, and is none of the three, is a refused full
run: it drops its kept rerun list and runs the card's selection on the tree now (still excluding flaky cases and valid
test-cache hits), its
test line records `refused: "refused full run: <the reason seen>"`, and `health` lists it under
`refused` (`{card, issue, reason, since}`, for 24 hours), which wakes the Foreman once.

A card's build or fix session runs no whole suite by hand either. The command guard
(`conveyor/guards/bash-guardrails.sh`, one of the card hooks every project gets) refuses there, by the commands the pack
names:

- a command of `test.wholeCommands` (runners that run every case when none is named, as paths from the repository
  root) with no case named: no word after it but options and redirections, and no `CONVEYOR_SHELL_TEST_CASE=<cases>`
  before it;
- `test.changed` (the script that runs the tests a change touches) a second time in one session;
- `node --test` over a folder, a glob or nothing, rather than named files.

Each whole-suite refusal says to name the cases or files instead. A run that names them is allowed, unless the guard
cannot read `env`'s options or `env -S` text: an unknown or ambiguous `env` option refuses the command and tells you to
rewrite `env`'s options, and unreadable `env -S` text refuses it and tells you to write the command without `-S`, even
when cases or files are named.

Every command in a card session starts with `exec < /dev/null`, so a command with no file argument does not wait on a
terminal or an open pipe. This applies to each agent program and also to commands that the guard does not shorten.
Pipes, here-documents and `<` redirections inside the command still supply input to their own commands. The exit code,
output and working folder do not change, and the guard adds no refusal or message.

### The session test budget

A card's build or fix session has a test-time budget: the pack's `test.sessionBudget`, in CPU seconds (default
1200). The command guard adds up, per session, the CPU time of the test commands it lets through: any `node --test`,
`*.test.sh`, `pytest`, `vitest` or `jest` run, also as `python3 -m pytest`, `python3 -m unittest` or `npx vitest`, a Python test file run
directly (`python3 x.test.py`, `python3 test_x.py`), and a package script named `test`, `test:*` or `test-*` (`npm test`,
`npm run test:files`). It runs each one behind an
EXIT trap that writes the call's CPU seconds (the user and system times of all it ran, as `times` gives them) to the
session's ledger (in `CONVEYOR_GUARD_STATE`, else `/tmp/conveyor-test-budget-<uid>`, one file per card and session id,
so a new session starts at 0). The session's own shell writes the ledger, so it is under /tmp: a Codex session's
sandbox lets it write there, and not in `~/.cache`. A call that leaves a test running in the background (`( ... ) &`) adds its CPU seconds
when that test ends, sampled each second, so the CPU of its last second is not counted. A test that waits uses no CPU
and spends none of the budget. Once the session's test CPU time is over the budget, the guard refuses its next test
command; other commands still run. The refusal tells the session to narrow to one case by reading its code and the
output it has, or to stop and report what it knows. The card's test step still runs the tests before the card lands. Not counted: a command that sets its own EXIT trap, and a test run from a
script or `bash -c` text.

### The session deadline

A card's build or fix session runs under the pack's `tunables.buildTimeout`. When that time ends, the session stops
and the card is blocked with no result. So the guard refuses a command whose `timeout` lets it run until the session
ends or after it, and the refusal gives the seconds left. It also refuses a `timeout` duration it cannot read, such as
`timeout $T`, and a duration of 0. This check does not see a foreground command with no `timeout`, or a `timeout` in
script text. When the session has less than 4 minutes left, the guard refuses a foreground command that names `sleep`,
such as the wait loop of the brief: that wait can run until the session ends.

A session that ends its turn waits for each command it runs in the background. So the guard also refuses a background
command that can run until the session ends or after it. The guard reads this from the Bash tool's `timeout`. With no
`timeout`, the command gets the Bash tool's own limit for background commands. When the command is only `rm -f`,
`echo` and `timeout <seconds>` commands, as the brief's background command is, the guard uses the sum of those seconds
if it is shorter. The guard also refuses a `timeout` that is not a whole number of
milliseconds. When the session has less than 10 minutes left, the guard refuses its next command one time. The refusal
tells the session to start no new work, run the Precheck, and end with its reply. The session can then run the
command again.

### The plan before the first edit

Conveyor gives a card's build session `CONVEYOR_PLAN_REQUIRED=1` when `cardgroup()` puts the issue in a `code` group, a
`medium` or `large` group, or a `pipeline` group, or when the card is a retry, also of a card with no GitHub issue. The
size and kind are the groups of the rule Pick settings, from the pack's `split` limits, also when that rule is off. The
rebuild of a push or post-landing repair whose new tests do not fail without the fix gets the same value. With 1, the build brief tells the
session to write its plan to the file `plan` in the card's briefs folder, and the guard `plan-before-edit.sh` refuses
edits to project files until a complete plan (`## Cause` or `## Design`, `## Invariants`, `## Reuse`, and `## Tests`, each with at
least 20 non-space characters) is in that file. Writes to the plan file itself and to `.conveyor/decision.json` are always
allowed ([Card sessions](../docs/cards.md)). Every other session gets `CONVEYOR_PLAN_REQUIRED=0`: the first build of a
`small docs` card and each fix, test fix, rebase and check fix session.
Conveyor changes no `--tools` or `--disallowedTools` value for it, so the
session keeps its prompt cache. Each new build session starts with no plan, and so does a try that starts again from
nothing after an API refusal or a stall: Conveyor removes the plan of an earlier session or try first. A session that
Conveyor resumes, after it was cut off or after your answer to its question, keeps its plan.

### Test file times

Conveyor records the clock seconds and the CPU seconds of each test file it runs, and the Board's Tests page shows
them. No test file has a CPU budget. On a busy machine (a load of 8 to 90) a file's clock time measures the load, not
the file. Its CPU seconds (user plus system, of the file's process tree) stay the same however busy the machine is.

For each file, the node:test reporter prints `TESTRUN skip<TAB><file><TAB><skipped><TAB><todo>` once.
The Board pool reports two zeros for a file it runs on its threads. For a file it runs alone, it passes on
the reporter's line. The result line stays `-- ok <file>` or `-- FAIL <file>`. In `suiteruns.jsonl`, each
whole-suite run keeps the two counts as `skipped` and `todo` under `files` for that file. Both are null
if the runner gave no line. The run omits cached results.

A runner times each test file it runs, from its start to its end, and measures its CPU seconds, and says so in its
log as the file ends: `TESTRUN sec<TAB><file><TAB><seconds><TAB><CPU seconds>` (the last line of a file counts; a
run again, and a run after a fix session that keeps what passed, keep the times the runs before them took of the
files they do not run). A line with no CPU seconds is recorded with its clock seconds only, but it keeps the CPU
seconds that an earlier line of the same run gave the file. The card's test line
holds each test file its change adds or modifies with both times (`timed`). The test
line also holds the clock seconds of each file it timed (`clocks`, `{file: sec}`). A run after a fix session lists
the files it kept as passed and did not run (`carried`): their times are from an earlier run, and the test judge
does not count them as a run of that file. The line lists a test file as `partial` when the step's test record
names a case of it and gives it no time, and the test judge counts it as a run of that file. This is a shell test file
that every run of the step ran only some cases or parts of (an engine case file, the engine's runner, or another shell
test file run with some of its parts), as a runner does not time such a run. When the step's first run timed the whole
file and its run again ran only the failed cases, the file keeps the first run's time and is not `partial`. A Board
test file run again with the cases that passed skipped is timed as a run of the file, and is not `partial`.

**How a split is checked.** A split does not lower the CPU seconds summed: each new file has its own start-up. It
gives files that run side by side. So the check of an Optimize card (Bug cards: the new tests
fail without the fix, below) passes a split when every case passes and the
CPU seconds summed are at most the median of the old file's recent runs plus a start-up allowance for each new file. The check
measures the allowance: it runs the first new file with no case selected. When the test command starts node --test,
pytest, go test, cargo test or rspec, Conveyor runs that runner on the file itself, with the runner's own filter set
to a case name that no file has (go test runs the file's package; cargo test needs a `tests/<name>.rs` file). Any
other test command gets a run-again line `fail<TAB><file><TAB>conveyor-no-case`. Conveyor uses that run only when the
run names no case and the run of the split named a case of that file. A command with no case filter runs the whole
file, so its CPU seconds are not start-up. When the run is not used, fails or gives no CPU seconds, the allowance is
the pack's `test.splitAllowance` (default 1). The reason of a refused split says which: the file the allowance was
measured on, or the pack's value and why. It measures only when the sum is over the old file's median.

When `test.fileCommand` runs a file outside a worker pool, Conveyor uses the times in the test log. For files
run side by side, it also reads the command's output. If neither gives CPU seconds for a whole file, Conveyor
measures clock and CPU seconds itself. It skips this measurement for runs of selected cases. Optimize can then
compare the whole file with its run on main.

For a suite command that prints no times, use `conveyor/tools/testtime.sh <file> -- <command>...`. It runs the command
once, then prints the file's `TESTRUN sec` line, with its clock seconds and its CPU seconds (the user plus system time
of all the command started); the command's output and exit code stay its own. A test script that runs the test files
one by one, writing `== <file>` and `-- ok|FAIL <file>` lines to its log in `CONVEYOR_TEST_LOG`, copies the helper
beside it and wraps each file's run, putting the helper's line in that log before the `-- ` line:

```bash
./testtime.sh "$f" -- <the file's command> > "$out" 2>&1; rc=$?
cat "$out"; grep '^TESTRUN sec' "$out" >> "$CONVEYOR_TEST_LOG/<its log>"
```

When the last card test runs recorded no test times, **Record test times** in the Board's Health does what fits your
test command (`test-settings record-times`, below). When no plan fits it, such as a test command with a pipe, it
files a held card with no GitHub issue. The card names the test command and asks to change it so that it prints the
times. Release the card when you agree.

**The suite's facts.** `python3 conveyor/tools/suiteaudit.py [--target <minutes>] [--out <file>]`, run in the
checkout, prints the facts of the whole test suite as JSON. It runs no test. The facts are the CPU seconds the
machine has in the target time (default 10 minutes), the recorded CPU and clock seconds by runner and by folder, the
20 slowest files and the cheapest file of one case of each runner. The test files and their cases are those of the
checkout the command reads, counted as the Board's test list counts them: a file with no cases there has no count. They also show the files that mostly wait, the
test speed-ups that are off (`testTmpfs`, `test.poolCommand`, `test.cache`, `test.shellAccel`, `suiteAtOnce`) and the
sleeps and process starts in each file. The suite is the project's test files, less the runners in `test.wholeCommands`.
When a suite file has no recorded time, `fits` is `null` and `untimed` names the file. `poolAdvice` names the worker
pool to use when `test.poolCommand` is not set and a card runs 20 or more files of the suite with one runner
(`test.fileCommand`, else the runner of each file's language). For `node:test` files and for pytest files that a card
runs from the checkout's root, it gives the built-in worker as a `test.poolCommand` toggle
([configuration.md](../docs/configuration.md#which-tests-a-card-runs)). For Vitest, Jest, Go and Rust, it gives a card
to write instead.

**The bug history.** `python3 conveyor/tools/commitaudit.py --since <all|sha|tag|Nd> --out <file>`, run in the
checkout, writes a JSON summary of the review findings in the git history to `<file>`. It changes no file but
`<file>`, and the file of `--shas <file>`, which lists the SHAs of the commits it read, newest first, one a line. `--since <sha>` reads only the commits after that commit. `--since 30d` reads the commits of the last 30
days. `--area <folder>` reads only the commits that change that folder. The summary counts the findings by
severity and by follow-up depth. `cascades` names the files that got many findings in a week or many deep follow-ups.
`hotspots` names the files that the most fix commits changed. `diffSignatures` counts the commits that added a known
trap, such as a raw `os.fsync` or `realpath` call. `defenses` gives the size of the card rules and the lint commands.
`--diffs none` skips the diff lines, and `--diffs all` reads all of them, not only the hotspots' lines. To check one
change, give `--diff <base>..<head>` or `--diff <sha>`: `patternHits` names each trap line of that diff, with its
file and line. Add your own traps in a JSON file with `--patterns <file>`: a list of `{"id", "regex", "reason"}`
objects, with `side` (`add` or `del`), `files` and `exclude` (lists of globs) when you need them. Only a trap's `files`
and `exclude` drop its hits: other text in the change never does. The built-in `raw-fsync` trap skips only the guarded
`os.fsync` fallback of `flushed()` in `conveyor/pylib/tables.py`. The summary covers the full range.

**The self-heals in the summary.** Give `--state <folder>`, the folder that holds `selfheals.jsonl`, and the summary
also has `selfHeals`. It reads `selfheals.jsonl`, `healsdropped.jsonl` and `docsdrift.jsonl` of that folder and
changes none of them. A missing file counts as empty. `--source` sets what the summary reads: `commits`, `selfheals` or
`both`. With `--state`, the default is `both`. With `--source selfheals` and no `--since` or `--diff`, it reads the
whole history. `selfHeals` counts the open entries by effect, severity, way of healing and area, and the dropped
entries by reason. `hotspots` names the files of open entries, with the fix commits that changed each. `promoteHarm`
names open P0 and P1 harm entries, and open entries on a file or of a kind that was moved up to harm two times or
more. `dropStale` names open entries whose file is gone, whose quoted line is gone from its file, or that name the same
file and line as a newer entry (`keptId`). The summary gives the totals in `dropStaleCount`, `promoteHarmCount` and
`clustersCount`. With `--prompt`, the command prints one review batch per line and keeps the full summary in the file.
`escalationRadar` counts the entries moved up to harm by area, file and
kind. `clusters` groups the open entries by kind, with their ids.

**The SSOT drift dossier.** `python3 conveyor/tools/ssotaudit.py [--repo <checkout>] [--sha <commit>] [--project <name>] [--area <path>] [--max-groups <n>] [--max-bytes <n>] [--exclude-file <file>] [--batches-dir <dir>] [--max-batches <n>] [--out <file>]`
prints a deterministic JSON dossier of SSOT drift candidates at one commit, or writes it to `<file>` with `--out`. It
reads only tracked regular source files from git blobs at `--sha` (default `HEAD`) in `--repo` (default `.`), never
working-tree edits or untracked files. `--area <path>` limits the scan to one relative path in the checkout, and
`--project <name>` sets the project name in candidate ids (default: the checkout's folder name). `--exclude-file <file>`
reads a JSON array of handled pair ids and drops candidate groups whose pair ids are all handled before capping or
batching, reporting the count in `handledGroups`. The scanner detects
three kinds of drift: structurally similar helpers across files (`duplicate-helper`), repeated or diverged constants,
enums and union types across production files (`diverged-contract`), and direct raw-primitive calls that bypass a local
wrapper module (`wrapper-bypass`, optionally confirmed with `ast-grep`). Each group carries a stable `id` and `pairIds`
built from project, kind, normalized key and sorted paths and symbols, so dismissals survive line shifts while a third
copy adds a new pair id. Candidates rank diverged copies and production files first, capped at `--max-groups` (1 to 40,
default 40) and `--max-bytes` (256 to 131072, default 128 KiB). With `--batches-dir <dir>`, actionable groups split into
sequential bounded batch dossiers (`batch-01.json`, `batch-02.json`, ...). The scanner writes them in windows
of `--max-batches` files (default 3) until it covers the list. The
output is a summary manifest with `batchCount` and `batchFiles`. `scannedFiles` counts only the files the detectors
read, `skipped` counts each skipped bucket (`symlinks`, `nonRegular`, `vendored`, `generated`, `binary`, `tooLarge`,
`nonSource`, `fixtures`, `parseErrors`), and `candidateGroupsTotal`, `handledGroups`, `includedGroups`, `truncated` and
`truncationReason` report any cut.

**Times from the runner's own report.** A project needs no `TESTRUN sec` lines when its test runner writes a
report Conveyor can read. The pack's `test.report` says how: `format`, and `path`, the report file or a folder of
report files, from the repository root (no `path`: the command's own output). After each test run, Conveyor reads
the report files written during that run and records each test file's clock seconds. A report gives no CPU seconds,
so these files are "Wall only" on the Board's Tests page. When the runner's log also
has a `TESTRUN sec` line for a file, that line wins.

| Runner | Report option in the test command | `format` | `path` |
| --- | --- | --- | --- |
| `node --test` | `--test-reporter=spec --test-reporter-destination=stdout --test-reporter=junit --test-reporter-destination=<file>` | `junit` | the file |
| vitest | `--reporter=default --reporter=json --outputFile.json=<file>`, or the `junit` reporter | `jest-json` or `junit` | the file |
| jest | `--json --outputFile=<file>` | `jest-json` | the file |
| pytest | `--junitxml=<file>`, or `--durations=0` | `junit`, or `pytest-durations` | the file, or none |
| go test | `-json`, or `-v` | `go-json`, or `go-text` | none |
| cargo test | none: its usual output gives the times | `cargo` | none |
| mocha | `--reporter xunit --reporter-option output=<file>` | `junit` | the file |
| rspec | `--format progress --format json --out <file>` | `rspec-json` | the file |
| any other | JUnit XML files written to a folder | `junit` | the folder |

`go test` gives a time for each test. Conveyor adds it to the `_test.go` file that declares the test. `setup` finds
the runner in the test command (or in the `package.json` script that `npm test` runs) and writes `test.report`, with
`format` and `path` when the command already writes a report. When the command writes no report, Conveyor asks for
one at each card test run and each run of the full test suite (`test.full`), and the test command stays as it is:

- `node --test`, pytest and rspec: `test.report` has `env`, the environment variable Conveyor sets for the run
  (`NODE_OPTIONS`, `PYTEST_ADDOPTS` or `SPEC_OPTS`). Conveyor adds the report option after the variable's own value.
- go test: `test.report` has `env` `GOFLAGS` set to `-v`, and Conveyor reads the times from the output (`go-text`).
  The output still shows the failures.
- mocha: `test.report` has `env` `NODE_OPTIONS` with `--require <mochatimes>`, Conveyor's helper
  `conveyor/tools/mochatimes.cjs`. It records the time of each test to the file in `CONVEYOR_MOCHA_REPORT` (`mocha-times`). Mocha's reporter
  stays as it is.
- vitest and jest, when they are the last command of the test command: `test.report` has `args`, the report option
  Conveyor adds at the end of the test command (after `--` for an npm script).

`<file>` in `env` or `args` is the report file Conveyor names, and `<mochatimes>` is the path of that helper. A command that
names a report or reporter of its own gets no second one. cargo test needs nothing: its usual output gives the time of
each test target. When Conveyor cannot ask for a report, for example for jest followed by another command,
`test.report` has `runner` and `option`, the report option to add to the test command. Set `test.report` by hand for
a runner that `setup` does not know, such as one that writes JUnit XML to a folder.

`setup` says so, with the path of the helper, when the pack's test command runs a shell script of the project that has
no `TESTRUN sec` and no `testtime.sh` in it; it never changes the script. `doctor` warns, and the Board's Health shows
a "Test times" warning, when the project's last card test runs (up to 5 that ran tests) recorded no test times
(`health`'s `untimed`: how many), each naming this section. When the engine supplies a `timesPlan` (including the `any`
plan returned for any non-empty `test.command` that no other plan fits), Health shows that plan's text and its **Record
test times** action; only when no `timesPlan` is given and `test.report` names a runner with no `format` does the
warning fall back to naming the runner and the report option to add to the test command.

**The test results cache.** Conveyor keeps passed tests and their inputs in `testcache/v1` in the state folder.
With `test.cache` set to `manifest` in `.conveyor/project.json`, a card checks saved passes for the files on its list.
When the inputs match, the test line's `why` names the run that passed the file. When no saved pass matches, the
line says so. A file marked `noCache` runs without a lookup.

A saved pass does not add a test to the card's list. When a fix changes a file a test read, Conveyor checks
the pass again. The [manifest cache](../docs/configuration.md#the-test-cache-of-the-full-test-suite) also
serves the run before a push. It keeps first-try passes even if another file fails.

A slow test file never sends a card to its review, a fix or another test step, and nothing is filed for it as a
follow-up. Conveyor files an issue about a test file only by a test
rule (Test rules, below), behind its switch and guards. The pack's `test.slowIssues` files nothing.

The issue that filing kept for each file is still in `slow.json` in the state folder. The Tests page reads a file's
issue from it. It keeps no file off card test steps.

### Changed lines no test reached

When a card's test command already writes a coverage report, the pack's `test.coverage` names it: `format` (`lcov`),
and `path`, the report file or a folder of report files, from the repository root. After the card's test run,
Conveyor reads the report files written during that run. The card's test step then shows the lines that the tested
patch adds and that the report counts but that no test reached, by file, and how many of the counted lines that is.
When two reports count the same line, the line counts once, and a hit in either report reaches it. When the run
runs the failed tests again, Conveyor reads the first run's reports too, so a line that the first run reached stays
reached. A file that no
report names, such as a test file or a document, is not counted. The step shows the coverage as unknown, with the
reason, when the run wrote no report, or when the report does not match the tested patch: it names no file of the
card's worktree, or it names a line past the end of a changed file. The list is a lead for the reviewer. After the run
of the card's changed tests before its first review, that review gets the run's test counts and this list, or the
reason the coverage is unknown. A later review does not get them. The list never fails or holds a card, and Conveyor
starts no other test run for it.

### The test files in the snapshot

The snapshot's `tests` part compares each test file with its own usual time. It is made from the card test lines (those of retried cards too), the whole-suite runs
and the test files of main's checkout, and holds:

- `settings`: the pack's `slowIssues`, `slower` (`{share, runs, minRuns}`), `files` (each file's own
  settings, as the pack holds them), `report` (the pack's `test.report`, null with none: the runner a Wall only
  file's status names) and `cpuTime` (Record CPU time: `{file, was, command, fileCommand}`, the one test file the test
  command runs and the command wrapped in `conveyor/tools/testtime.sh`, with `test.fileCommand` wrapped too when it is
  set, which `conveyor.sh test-settings cpu-time <file>` saves;
  or `{why}`, why no wrapper applies);
- `suite`: the newest whole-suite run on record, `{time, cpu}`, `cpu` the CPU seconds of its files added up (null
  when none has any); null with no whole-suite run. A `wholeOnly` file's status gives it as what a change to it costs;
- `rules`: the test rules (Test rules, below): `on`, `perDay`, `maxOpen`, `quietDays`, `burst` and `list`, as the
  pack holds them with their defaults, and `last`, the list of the last pass (`{time, on, matches, burst}`), null
  before the first;
- `files`: every test file of main's checkout (each file git lists with `.test.` in its name, and each file the pack's
  `tests.patterns` match when the pack sets them), and each other file with a run on record, the
  highest CPU seconds first and the files with none last. A run on record is a card's test
  line (`times`), a whole-suite run or a time the test-speed survey saved in `.conveyor/test-times.json` (dated by the
  commit that last wrote it, with no card; a test file of main only): the full test suite (Run full test suite and Push landed on the Board) and
  the suite of `release-prep` and `release` each keep, as they end, the result (`-- ok|FAIL <file>`) and the `TESTRUN sec` line of each file
  they ran. Each file has `file`, `cpu` (its newest run with CPU seconds; null with none), `median` (of every run on
  record with CPU seconds), `change` (`cpu` against `median`, as a share: 0.5 is 50% over; null when the median is 0
  or null), `runs` (its last 5 runs, newest first, empty for a file never run: `cpu`, `sec`, the clock seconds, null
  on a line written before the test line held `clocks`; `card`, null for a whole-suite run and a survey's time; `time`; `whole`, true for
  a whole-suite run; a whole-suite run's `result`, `ok` or `fail`; and `survey`, true for a survey's time), `lastRun` (`sec`, `cpu`, `clockPerCpu`, `time`,
  and `whole` of its newest run, and `survey: true` when it is a survey's time; null with none), `timedRuns` (its runs with CPU seconds), `runsOnRecord` (all its
  runs on record), `wholeOnly` (its
  `test.files` entry has `wholeOnly: true`), `failedSteps` (the card test steps that failed in it: it was a failed file, a runner such as
  `conveyor/conveyor.test.sh` named a failed case that the file defines (`t_<case>()` or `<case>()` in main's
  checkout) and the file names that runner, or the run timed
  out in it; a case the named file defines itself is that file's alone), `failures` (those steps, newest first, each
  `{card, issue, time, verdict, cases, tail}`: `verdict` is `main` when a case of the file failed on main too, else
  `flaky` when one failed and then passed when run again, else `card` when the card's own change made it fail, and
  null on a step from before verdicts were kept; `cases` names its failing cases; `tail` holds the last 1,500
  characters of the step's output, on the 5 newest steps only), `caught` and `changedToPass` (those of
  its failed steps whose card landed: `caught` when the landed commit did not change the file, so the fix went into
  the code; `changedToPass` when it changed the file; a landed commit that main's checkout does not have counts
  neither way), `flaky` (its entries in the flaky-test record, its cases' entries too, the
  entries a runner names as its own among them), `issue` (the issue last
  filed for it, the highest number of the old "Slow test" filings, the test rules' log and the Board's
  `conveyor.sh testissue`, else null), `slowOnPurpose`
  (the reason of its mark, else null), `cases` (the names of the cases a shell file (`.sh`, `.bash`) defines in main's checkout, its `t_<case>() {`
  lines that the runner selects, not its helpers or the lines of a heredoc, A to Z; empty with none; null for a file
  of another kind, whose cases Conveyor does not count: the Board's Tests search matches them), `usual` and `slower` (below).
  A `wholeOnly` file starts other test files whole, so its CPU seconds are the sum of theirs, each of them timed on
  its own. Its `slower` is false. Each file also has `optimize`: each issue the Board filed for it (`testactions/filed.jsonl`: the Optimize
  issues, and the older speed-up issues), newest first. Each has `issue`, `time` (when it was filed), `state` (`open`:
  no card took it; `building`; `blocked`, with `reason`; `landed`, with `sha` and `landed`, the time; `closed`: its card
  closed it with no landing), `fix`, `into`, `before` and `after` (from the `speed` of the `bugproof` line of its
  landed card, else of its newest; null and empty with none; for a delete, `into` lists the test files that the last
  review of its landed card named on its `COVERED-BY` lines), `since` (the median CPU seconds of the file's runs after
  it landed; null before it lands or with no run since) and `sinceRuns` (how many runs that median has).
  For paired checks, `speed` gives the outcome and the recorded medians and pairs. A file that
  only a Board filing names is listed too. `removed` is true for a file that main's checkout no longer has, when a
  landed Optimize deleted it or merged it. The totals leave such a file out. `hollow` lists the hollow cases that a
  check with no model finds in a JavaScript or TypeScript test file (a name that ends `.test.js`, `.test.ts`, `.test.mjs`,
  `.test.tsx` and the like), each `{case, kind, reason}`, and is empty with none; it is null for a file of another kind.
  A case (an `it(` or `test(` line with its name) runs to the next case, skipped case, `describe` or hook. It is
  `no-assert` with no `expect(` and no `assert` in it, and `defined-only` when each of its assertions is
  `expect(...).toBeDefined()` or `.toBeTruthy()`. An assertion in a comment counts too, so the check can miss a hollow
  case but never names a case that asserts. The Board shows a Judge's `hollow` (Test actions, below) in place of this
  one once a Judge of the file ended. `waits` holds the `waits` of the newest Judge of the file that ended done (Test
  actions, below), `[{case, kind, at, reason}]`, and is null when that Judge named none. `neverRun` says why a file of
  main's checkout with no run on record never ran, when Conveyor can tell, as `{kind, reason}`, and is null otherwise.
  The kind is `patterns` (the pack's `tests.patterns` do not match the file, or the test command names a glob, a file
  or a folder that does not match it), `load` (`bash -n`, `node --check` or Python cannot parse the file; the reason
  holds the error) or `skipped` (the file holds skip markers, named in the reason);
- `slower`: the names of the files slower than their usual;
- `edits`: each entry of the `testedits` of the landed cards (below), newest first, with the card's `card`, `issue`
  and `time` (when it landed); the newest 5 of each file;
- `totals`: `files` (those with CPU seconds on record), `slower`, and `steps`: the card
  test steps that ran in the 7 days to today, `{count, waitSec, runSec}`, with the seconds they waited for a test slot
  and the seconds their test commands ran.

When a card lands, Conveyor reads its staged change to each test file that main already has (a file with `.test.` in
its name; a new test file is not read) and writes `testedits` on the landed line, one entry a file: `file`, `read`,
`removedAsserts`, `changedExpected`, `skipsAdded`, `timeoutsRaised` and `casesDeleted`. A card that changed no such
file has no `testedits`. One table in `lib/testfiles.sh` (`TESTEDIT_TABLE`) holds the patterns, one row a language:
shell (`.sh`, `.bash`, `.bats`: `|| fail` and `assert` lines, `skip`, `t_<name>()`, `test<name>()` and `@test` cases,
`timeout <N>`, `--timeout` and `# timeout:`) and JavaScript and TypeScript (`expect(` and `assert` calls,
`it.skip`, `test.only`, `describe.todo`, `xit`, `skip: true` and the like, `it(` and `test(` cases with a literal
name, `timeout:` and `setTimeout(` numbers), Python (`.py`: `assert`, `self.assert<X>(` and `pytest.raises` lines,
`@pytest.mark.skip` and `self.skipTest(` marks, `def test<name>(` cases, `timeout=` numbers) and Go (`.go`:
`t.Errorf(` and the like and testify `assert.` and `require.` calls, `t.Skip(` marks, `func Test<Name>(` cases). A file of another kind has `read` false and its counts null: edited, not read. A test file
that the card deletes is read too: all of its assertions and cases are removed. An assertion includes the lines after
it up to its closing bracket. A line removed and added again unchanged counts for nothing. An assertion that keeps its
call and actual value but changes its expected value is a changed expected value: the value after `expect(...)`'s
matcher, the second argument of `assert.equal`, `self.assertEqual` and the like, the value of `assert(...)`,
`assert.ok`, `self.assertTrue` or a Python `assert`, the value after `t` in a testify call, or a shell test before
`|| fail`; a `t.Errorf(` and the like is its message alone. A changed message alone counts for nothing. A timeout whose number went up and nothing else is a raised timeout. Removed assertions, added
marks and deleted cases count what the file lost or gained on balance, so an assertion rewritten or a case renamed
counts for nothing.

A project with no test file and no run on record has the part with an empty `files` list and its step totals. The
part is `null` only when the pack cannot be read.

A file is slower than its usual when its CPU seconds in each of its last `test.slower.runs` runs (default 3) are over
its usual by more than `test.slower.share` (default 0.25: 25%), and at least `test.slower.minRuns` runs (default 5)
of it are on record. Its usual (`usual`) is the median of its runs before those last runs, so the slow runs do not
raise the time they are compared with; it is null with fewer runs on record. Conveyor files nothing for such a file.

A file's own settings are in the pack's `test.files`, by its path from the repository root:

- `slowOnPurpose`: why the file is slow on purpose, one line that is not blank. The CPU test rule never files it.
- `cardMode` and `wholeOnly`, of a meta-runner, a test file that starts other test files whole (read by the
  project's changed-tests script, which marks each file it starts and logs `TESTRUN nested <file> <inner file>`
  for each such start): `cardMode` is the `NAME=VALUE` that makes the file run its own checks with a stub in place of
  the files it starts, which a card's Test step runs it with; `wholeOnly: true` keeps it off a card's Test step, which says so (`TESTRUN whole-only`),
  so only a whole-suite run runs it: the full test suite (Run full test suite and Push landed on the Board) and
  the suite of `release-prep` and `release`. A meta-runner with neither fails a card's Test step, which names the file and the two marks.

```json
"test": {"command": "...", "files": {"conveyor/tests/e2e.test.sh": {"slowOnPurpose": "runs the whole loop end to end"}}}
```

The pack's `test.fileBudget`, a `budget` in `test.files` and a test rule with the measure `budget` are ignored.
`doctor` names them on one line while the pack holds them.

The Board saves these settings with `conveyor.sh test-settings`, which changes main's pack (`.conveyor/project.json`),
except `history-start`, which changes the control record, and `record-times` when its plan is a held card, which files the
card and leaves the pack as it is. Each other command checks its value and the changed pack
(lib/pack.sh) before it saves; a bad value is refused with the reason, and the pack does not change. `history-start`
checks its own value (a UTC time, or `clear`) and changes no pack. The Board saves
`history-start` too, in "Test history starts at" of the Test settings.

- `test-settings slow-issues <true | false>`: `test.slowIssues`, which files nothing now (Test rules, below);
- `test-settings slow-mark <file> <reason>`: the "slow on purpose" mark of one file that main's checkout tracks, with
  its reason (the spaces at its ends removed);
- `test-settings slow-mark-clear <file>`: that mark removed;
- `test-settings cpu-time <file>`: `test.command` wrapped in `conveyor/tools/testtime.sh` for that file, as the
  snapshot's `cpuTime` gives it, refused with its `why` when no wrapper applies. The test command finds the helper in
  `CONVEYOR_TEST_TIME`, and puts the helper's `TESTRUN sec` line in the run's log. Only an admin can save it from the
  Board.
- `test-settings record-times`: the plan the snapshot's health gives as `timesPlan` while the last card test runs
  recorded no test times. It sets the pack's `test.report` to the report that `setup` knows for the test command
  (`kind` `report`); or wraps a test command that runs one test file in `conveyor/tools/testtime.sh`, as `cpu-time`
  does (`wrap`); or, for a test command that runs a script of the project, files a held card with no GitHub issue whose
  body gives the steps to wrap each file's run (`card`); or, for any other test command, files a held card with no
  GitHub issue whose body names the test command and the section "Test file times" (`any`). Release the card with
  `control release <card id>`. With no test command, or the same card waiting, it changes nothing and says so.
- `test-settings history-start <UTC time | clear>`: the time, such as `2026-11-21T00:00:00Z`, from which the Tests
  snapshot, the test rules and the facts the Tests judge is given count runs, failed steps and flaky entries. Older
  ones are kept and not counted. `clear` counts every run again.
- `test-settings survey <off | weekly | monthly>`: `test.survey`, the test-speed survey. `off` saves `false`.
- `test-settings survey-hour <0 to 23>`: `test.surveyHour`, the hour in which the survey's issue is filed and its card
  is picked.

A file with no setting left is removed from `test.files`. The next snapshot shows each change.

### Test rules

Rules the owner sets in the pack (`test.rules`, `lib/testrules.sh`) file one issue about a test file that meets
their limit. One switch, `test.rules.on`, turns every rule on or off; it is off by default, and a new install starts
with it off and with no rule on (no `test.rules` in the pack `setup` writes). With the switch off, no rule files
anything.

A rule has a `name`, `on`, one `measure`, one `limit`, `runs` (the card test runs in a row that each meet the limit)
and `minRuns` (the least count of the file's card test runs on record). The measures, from the card test lines and
the flaky-test record:

- `usual`: CPU seconds over `limit` times its usual, the median of its runs before its last `runs` runs ("slower than
  its usual");
- `clock`: clock seconds over `limit` times its CPU seconds, in runs of at least `minClock` clock seconds (default 0);
- `flaky`: at least `limit` entries of the flaky-test record for its cases (a case kept off as flaky) in the last
  `days` days (default 7);
- `failed`: at least `limit` card test steps that failed in it in the last `days` days (default 7).

`usual` is the CPU rule. A file two rules match is filed by the first rule in the list.

```json
"test": {"rules": {"on": true, "perDay": 3, "list": [
  {"name": "slower than usual", "on": true, "measure": "usual", "limit": 1.5, "runs": 3, "minRuns": 5}]}}
```

The guards, each a pack setting with a default, stop a match in this order:

- `off`: the switch is off;
- `slowOnPurpose`: a file marked slow on purpose is never filed by the CPU rule;
- `oneAFile`: an earlier rule matched the file in the same pass;
- `open`: the issue last filed for the file is open, whichever rule matched it; an issue whose state cannot be read
  (or that is closed with no closing time) counts as open, so nothing is filed;
- `quietDays` (default 14): no issue for a file in that many days after its last issue closed;
- `burst` (default true): when one pass matches more files than `perDay`, the pass files nothing and the snapshot puts
  one line in "Needs you" (`needsYou.testRules`: `{time, matched, cap}`) until a later pass files or stops below that;
- `perDay` (default 3): the most issues filed in one day (this machine's local day); the rest wait for the next day's
  pass;
- `maxOpen` (default 5): the most issues of the rules open at one time.

A pass runs after each card test step that ran tests. An issue it files is titled "Test rule <name>: <file>", has the
pack's type and last priority, and names the rule, the measured values and the cards of those figures. Its "## Done
when" section has one item, with no run count and no time target: the test file meets its rule, and its cases pass. The list of the last pass is in `testrules.json` in the state folder
and in the snapshot (`tests.rules.last`): each match with its `result` (`filed` with its `issue`, `stopped` with its
`guard` and `why`, or `not filed` when GitHub did not take it). With the switch off, the pass keeps the list and files
and logs nothing.

The log, `testrules.jsonl` in the state folder, has one line for each issue filed and each match a guard stopped:
`time`, `event` (`filed` or `stopped`), `rule`, `measure`, `file`, `values` (the measured values), `cards`, and `issue`
or `guard` and `why`. The log is also the record of the issues filed: the guards read it. The snapshot holds its last
50 lines, newest first, in `tests.rules.log`, for the Board's Tests page.

`conveyor.sh testrules preview` lists what the rules match now, one line a match: the rule, the file, the measured
values, and "would file" or the guard that stops it. It files and writes nothing, with the switch on or off. When a rule
is on, a pass and `preview` treat `flaky.json` as empty only if it is confirmed missing or is a readable empty file.
Otherwise, if it does not parse as one JSON object, they stop, report that the records could not be read, and file
nothing.

The commands that set the rules change main's pack and nothing else; each checks its value and the changed pack before
it saves, and a bad value is refused with the reason:

- `testrules on` and `testrules off`: the switch;
- `testrules guard <perDay | maxOpen | quietDays | burst> <value>`: a guard;
- `testrules add <name> <measure> <limit> <runs> <minRuns> [<days | minClock>]`: a rule, added off;
- `testrules set <name> <on | measure | limit | runs | minRuns | days | minClock> <value>`: one setting of a rule;
- `testrules remove <name>`: a rule.

## Lint

`lib/lint.sh` runs the pack's lint commands (the `lint` field, [Lint](../docs/configuration.md#lint)). It finds the
files of each command with git pathspecs, runs the command at the top of the worktree with `bash -o pipefail -c`
and a limit of 5 minutes, on one test slot, and reads the result: pass, findings, skipped or an execution error. It
reads a finding's path by the paths of the tree, so a path can hold spaces and colons. `conveyor.sh lint` uses it on
the worktree it is called in, and `conveyor.sh doctor` tries each command once ([Commands](../docs/commands.md)).

The ratchet (`lintratchet`, [The ratchet](../docs/configuration.md#the-ratchet)) decides which findings are the
card's. A finding on a line the card added or changed is the card's. A `complexity` finding on such a line is the
card's when the base lines its hunk replaced lack it. A finding on another line is the card's when base lacks it at
the line that the diff maps it to. Base is the commit the card's worktree is on.

One base run of the command gives base's findings, on the base paths of the files that hold findings to compare. It
runs in the base worktree
`cards/mainrun/<card>.lint`, whose trigger and policy files are first made equal to the card's tree. That worktree
links the dependency folders the card's worktree has, does not run `worktree.setup`, and is removed at the end. A
`ratchet: false` command gets no base run: every finding is the card's. A base run that does not end in pass or
findings makes the command's result an execution error.

`card()` runs a card in steps: `cardopen()` (the worktree and the brief) and `cardbuild()` (the build and its proof),
then on each pass of the review loop `cardreview()` (the review), `cardfix()` (a fix round, or on to land),
`cardready()` (the owner's yes, the trailers and the ready file), `cardlanding()` (the checks, the tests, in
`cardtest()` and `cardfailed()`, and the land step, in `cardland()`) and `landconflict()` (the one rebuild or port of a
change whose landing conflicts). The steps from `cardready()` on are in `lib/cardland.sh`. The trailer gate
(`trailergate()`) and its texts are in `lib/cardtrail.sh`.

The build brief shows how many lines a named file has left when it reaches 90% of the pack's lint size limit.
When `test.map` is `off`, the brief lists tests that name a function in the issue. A name alone does not prove
that the test calls the function. The first 2,000 characters of the changes to dependencies and other parts of
the same split show only changes that landed on the main branch and are in the worktree's history.

Each fix round shows the staged changes in brief and the tests that stay locked after Conveyor checks the
findings and the owner's answers. It gives the judge's reasons only for findings the session must fix.
A session that resumes gets the same details.

Before the review gate, `cardreview()` runs the parse check of a merge onto main when one is due, also on a pass with
a kept review. Before a review session, `prereview()` checks lint policy, commit trailers and the persisted contract.
With the rule Lint check on, a policy edit that the issue did not request and the owner has not approved gets one
fix session. The builder can undo the edit or explain why the issue requires it. Each fix session here is a fix
round with no review. `cardready()` still checks policy approval and commit trailers before the card lands.

With no paths in `guards.contract`, Conveyor skips the persisted-contract check on the staged change.
Otherwise, `cardtest()` can reuse a clean pass from `prereview()` while HEAD, the staged tree, the checker,
the contract settings and the push bases stay the same. A refusal or a waiver never counts as a clean pass.
Under the landing lock, `landone()` always checks the commits that will land without using the saved pass.

The review gate (`lintgate`) is at the top of each pass of the review loop, in `cardreview()`: after the change is
staged, before the choice between a kept review and a review session. With the rule Lint check on, the gate first
checks whether the engine's last pass still stands. A pass from the session's Stop hook alone does not count.
The session can write that mark itself. If the gate needs a new run, it runs the ratchet on the staged change
from the commit the card's worktree is on and writes the card's `lint` line.

A pass or a skipped command lets the card go on. An execution error blocks the card, with no fix session.
At both gates, a command with `fix` first gets the files with findings from the change. Conveyor keeps only
hunks that touch the card's lines. It discards the fix if that would split a moved line, the fix fails or
times out, or the check cannot read the result. The lint line shows how many findings the tool corrected.
If none remain, no fix session runs.

A fix session gets the remaining findings in the same pass. Conveyor checks its reply, stages the change and
runs the gate again. A repeated finding blocks the card. New findings can get a second session.
After a tool or session fix, the kept review, a kept patch's review
(a retry that lands it) and a kept test pass no longer stand: the review session of the same pass reads the fixed
change. The fix counts as no review. A later fix or rebuild session that adds a finding gets one new fix session at
the next pass's gate.

The landing gate (`lintgate` with `land`) is in the landing loop, in `cardtest()`, each time the product checks run: after
the parse check of a merge onto main (`parses`), before the product checks and the changed tests. It uses the same
ratchet run, from the commit the worktree is on after the merge, the same read-only check, `lint` line,
execution-error block and rule Lint check.

`<worktree>.linted` keeps the last pass from either gate. While `lintstands` holds, both gates reuse that pass,
run no command and write no new `lint` line. The card's change and the pack's `lint` field must be the same as
at that pass. Main changed none of the card's files that a
command's `files` match and no command's triggers or size exempt file. If the card changed a command's triggers or
the pack's `lint` field, main must leave all files that command reads unchanged. For a command without `{files}`,
the same rule applies if the card changed one of its files or the command sets `ratchet: false`.

`<worktree>.lintfiles` keeps the staged blob ID of each file that passed each `{files}` command on this card.
After a fix, either gate gives the command only new files and files whose staged blob changed. If none remain,
the gate skips that command. A change to a trigger, the pack's `lint` field or main's copy of a checked file
makes the command check its full list again. Commands without `{files}` still run when their files or triggers match.

At the landing gate, only findings left after the tool's fix go to a fix session. Conveyor checks the reply
and the Board names the session `Fix <n>: lint findings`. Conveyor reviews a tool or session fix even at `reviewsmax`. The
review gate of that pass does not run on the change the fix left (`lfix`, its `cardpatch`): the landing gate decides
on it. At the next landing gate, a repeated finding or any finding left after two sessions blocks the card.
A later session that changes the code starts a new check.

After the lint gate, `cardtest()` runs `contractgate` (`lib/contract.sh`) when main's pre-push hook names
`--contract-range`: `adversarial-review-gate.sh --contract-range` on the card's staged change, from the install of the
project's engine (the pack's pin, or the newest commit taken on this machine), as the pre-push hook loads it. A loop
run from a checkout with no such commit uses the engine's own `conveyor/guards/`. A refusal goes to a fix session with
the check's message, and the card goes round to a review. The check names one writer at a time, so a refusal that
names another writer gets its own fix session. A refusal that a fix session already had (`cfix`), or a check that
cannot run, blocks the card with a reason that starts `contract:`. A refusal that the owner waived (`contractwaived`: the
newest kept decision that names `WAIVE-CONTRACT:` has it as its first line with a reason, and the card is the one card
of the issue picked at or after that decision's time; for a card with no GitHub issue, of that card and the cards it
was given back from) goes on to land with no fix session: the reason is in `cwaived`
and as `contractWaived` on the card's `<worktree>.ready`. `landone()` still runs the check on its commit, and gives that
commit to `--contract-range` after `<tip>` as waived: the check then
refuses only a writer that another commit of the range changes, as the push's check does. Its landed line
keeps `contractWaived`, and its `reason` starts `the owner waived the persisted-contract check: `. The hook's
`--contract-range` (`conveyor_waived`, by `waivedlanded` in `jq/reviewed.jq`) does not refuse a writer when each
commit of the range that changes it has such a landed line. When the newest such decision has another form, the card is blocked. `landone()` (`lib/claim.sh`) runs the check again on each commit it is about to
land, over the ranges a push of that commit can check (below). A refusal there, or a check that
cannot run, lands nothing and removes the card's `<worktree>.ready`, and `cardland()` sends the card back to its landing
gate; the same refusal at its next landing (`cland`) blocks it. Each check (`contractrange`) reads every range a push of
the range's tip can check: from the checker's `--base-only <tip>` answer, and from its `--base-only <tip> <from>`
answer for each commit of main's reflog between that answer and the range's base (the base of a push made after that
commit was pushed). An answer from the range's base to its tip stays: a docs-only card can get its own tip back, and
then a push checks nothing. Another answer that is not a commit under the range's base is the range's base, and an
answer from `<from>` that is not at or after `<from>` (a checker that has no `<from>`) is `<from>`. When the commit
just after an answer is a landed card whose landed line the checker reads as reviewed, or a commit whose own change the checker's `--class-range` calls `docs` or `tooling`, the answer
is the checker's answer from that commit, as a push reads it. All of them must pass.
So with pushes not made on landing, a landed card that no review record covers is checked with the cards after it, and
a card after it is also checked without it, as a push that starts after it checks the card.

Then `cardtest()` runs the push checks (`pushgaterun`, `lib/contract.sh`) when main's pre-push hook names
`CONVEYOR_PUSH_GATE`. To let the push checks run before a card lands, a project's pre-push hook names that variable:
the engine sets it to the card's name when it runs the hook in the card's worktree, so the hook can tell this run from
a push. A hook that does not name it runs only at the push
([Lint](../docs/cards.md#lint)). The card's live record names each part of the Test step before its tests run: the
wait for a test slot, the hook, `running product checks`, `running project checks` and `running test selection`.

The read-only check (`lintrun`) holds around each run of the lint commands, not around the persisted-contract check. Before the commands, the index tree is kept, and the
worktree must match the index with no file that git does not track or ignore; else no command runs and nothing is
put back. After them, also after a time-out, the index tree must be the kept one and the worktree must match it again;
else the index is read back from the kept tree, the tracked files are written from it and each file that git does not
track or ignore is deleted. Both are execution errors. The build and fix brief gets a `# Lint` section (`lintbrief`)
that lists any file size limits and tells the session to run `conveyor.sh lint`. With that section, the engine writes the lint
command line of the engine code that runs the card's hooks (a card's copy of an older commit too) to
`<worktree>.briefs/lint.cmd`. When the card takes newer engine code before a later step, the engine writes that line
again for the new code. The file is removed when the brief has no `# Lint` section,
and goes with the card's briefs folder. Before a build or fix session starts, `lintbaseprep()` saves main's complexity
findings at the card's base commit to `<worktree>.briefs/lint.base` and that base commit and `lint` field key to
`<worktree>.briefs/lint.base.hash`, cached in `$CARDS/lintbase/`. `conveyor.sh lint` fails a complexity finding in a
new file with no list. On a changed line of an existing file, it fails a complexity finding when `lint.base.hash`
matches the current base commit and `lint` field, no trigger or `lint.policy` file changed (and the pack's `lint` field
did not change), and `lint.base` lacks the same finding in the lines the hunk replaced. Under the same conditions, it
fails a complexity finding on an untouched line of an existing file when `lint.base` lacks the same finding on that
line, such as on a function header when the change pushed the body over the limit. The `Stop` hook keeps a
session going for those new complexity findings too. Each run of the review or landing gate writes the findings it
reported to `<worktree>.briefs/lint.found` (`lintfound`), and the findings that main has too to
`<worktree>.briefs/lint.old`, or removes those files when it reported none. `conveyor.sh lint` fails each reported
finding still in the tree, so the `Stop` hook keeps a session going for a complexity finding that `lint.base` did not
catch or another finding on a line the change did not touch, which it would otherwise let through. On a line the
change did not touch, a finding that the gate found on such a line
fails only at the line of main where the gate found it. A finding that the gate found on a changed line fails there
too, but not at a line where `lint.old` has the same finding. Thus a finding that the session fixed does not fail an
unchanged finding of the same text in the same file, and a finding whose line the session changed back still fails.

The card runs the shared guards in `conveyor/guards/` from its copy of the engine. The guards use
`CONVEYOR_PROJECT_DIR` for the worktree. If it is unset, they use `CLAUDE_PROJECT_DIR` or the top of the Git
worktree. Older Claude settings can still call the scripts in `.claude/hooks/`. If a project pins an older
engine that keeps its guards there, the plugin runs those guards.

The card's settings file runs each hook marked `onFailure: block` so that a hook that fails to run refuses the call
and names itself. The blocking `PreToolUse` hooks of one matcher group run as one hook, `guard-dispatch.sh`: it reads
the call once and runs each hook of the group in the group's order, in one process, and a call that passes makes no
temporary file. The first hook that refuses the call (exit 2, or a JSON answer that blocks, denies or stops) ends the
run, and its answer goes to the session as it is. The build or fix step line then counts that refusal in
`stats.refusedBy`, `{<hook script basename>: <count>}` (for example `git-safety.sh`), beside `stats.refused`. The count holds that name and no text of
the call. It counts the last try of the session only. When all the hooks allow the call, their JSON answers become one
answer. When two hooks each rewrite the call, the call is refused. A hook that crashes, runs past its `timeout` or is
missing refuses the call as `guardrun.sh` does: the same message, the same `<hook>\t<why>` line in
`<worktree>.guardfail`, and on the second failure of that hook the session stops (`"continue": false` and the deny)
and the card blocks. Each `Stop` hook runs behind `guardrun.sh`, one hook at a time. The `timeout` that Claude Code gets
for the dispatcher is the sum of its hooks' timeouts, plus 10 seconds for each hook, so the dispatcher ends a hook
that hangs before Claude Code does.

The dispatcher starts `adversarial-review-gate.sh` on every Bash call. It can skip four generic hooks when their
first check would let the call pass:
`git-safety.sh` when the command has no `git`, `machine-service-guard.sh` when it has no `systemctl`,
`dependency-addition-guard.sh` when a Bash command names no
`npm`, `pnpm`, `yarn`, `bun`, `pip` or `uv` or an edit's path names no `package.json`, `requirements` or `pyproject`, and
`ruling-cite-gate.sh` when an edit's absolute path has no `.claude`, no `..` and no symlink on the way. Quotes and
backslashes in the command do not hide a word. A hook is skipped only when its command is the one the card's settings
write for that generic hook. Each hook of `.conveyor/hooks.json` always runs. A call that is not one JSON object with a
string `tool_name`, an object `tool_input`, a string `command` and `file_path` (when it has them), and no per-edit
`file_path`, runs every hook. A skipped hook writes no row to the hook fire log.

`dependency-addition-guard.sh` refuses a package new to the project until the owner approves it.
Outside a Research lane session, global tools and their updates, paths in the checkout, packages in the project manifest and updates to
`pip` itself pass without approval. In a Research lane session (when `CONVEYOR_CARD` is unset and either
`CONVEYOR_LANE=research` or `CONVEYOR_RESEARCH_REPORTS` resolves inside the project root), installs into
`CONVEYOR_RESEARCH_REPORTS` or `TMPDIR` pass without approval after symlinks are followed. Global installs, checkout paths and any other installs are refused there. The guard blocks a local `npm install` if `node_modules` links to a
shared copy, even for a package in the manifest. The same rule applies over SSH. In a card session, only the
owner's Yes to a picker headed `Dep <package>` in the main checkout approves it. The `CONVEYOR_DEP_APPROVED`
setting (in the `env` of `.claude/settings.local.json`) and the `CONVEYOR_DEP_APPROVED=1` command prefix work only
outside a card session (when `CONVEYOR_CARD` is not set), and the refusal in a card session does not name them.
The guard checks the program and its arguments. A search for `"pip install x"` passes. A here-document that
writes a note also passes. The guard checks commands in substitutions and input that a shell or an interpreter
runs. This includes commands sent through `eval` or `ssh`, piped to a shell or written to a script and run in
the same call. The guard checks each command in a multiline string passed to a process call such as
`os.system` or `execSync`. A loop, an `if` or `case` branch or a group of commands can send that input through `cat`
or straight to the shell. The guard also checks installs run through Docker, Podman, Poetry or `flock`.

`machine-service-guard.sh` lets you write a note with `systemctl --user restart conveyor-machine.service`
in a here-document or print it with Python. It refuses the restart if you send that command to a shell
or through `ssh`, even when you pass the `ssh` command to a script. In Research and Fast lanes,
the guard allows both restarts and stops.

When the jq builtin of `tools/sh-accel/load.sh` is already built in the cache, the dispatcher and each bash hook it
starts run jq in the shell, with no jq process. A hook call never compiles the builtin. With no build in the cache, or a
build that does not load, each jq call runs the jq on `PATH`. The missing build does not itself record a hook failure.

`card-settings.json` sets `BASH_MAX_TIMEOUT_MS` in its `env` next to `CLAUDE_CODE_PROMPT_CACHE_TTL`. This is the
longest time a Claude card session's Bash tool waits for a command in the foreground. With the `5m` cache time, a
session uses this value, `240000` (4 minutes, as the brief's `timeout 240`). With the `1h` cache time, the engine uses
`3300000` (55 minutes). A wait then never outlasts the prompt cache. A command that reaches the cap does not stop:
Claude Code moves it to the background. A command that starts with `sleep` is the exception: Claude Code stops it.
A Claude review, a judge and the short checks get the same value in their environment. With another cache time, or
none, the engine does not change the cap: a build or fix session keeps the value in `card-settings.json`, and the
other sessions keep the value in their environment.

Each build, fix, rebase, review, judge and short check reads the compact limit for its CLI from `host.json`.
Claude gets `compact.claude` (default 400,000 tokens) in `env.CLAUDE_CODE_AUTO_COMPACT_WINDOW` through
`--settings`. Antigravity gets `compact.antigravity` in `AGY_CLI_AUTO_COMPACT_OVERRIDE`. By default the
variable is unset. OpenCode has no token limit setting. A model with a smaller window keeps its own window.

`card-settings.json` has one `Stop` hook, `lintstop.sh`, with a timeout of 180 seconds, run behind `guardrun.sh`. Before a Claude card session ends, it runs the engine's own `conveyor.sh lint` in
the worktree. When `lint.cmd` holds any line other than the one the engine writes, the hook names that line and
runs no lint. The hook also checks the final reply for a `D<n> met:` or `D<n> not met:` line for each active
Done-when item. It checks the reply even when there is no `lint.cmd`, lint passes, or the command fails to run
or times out. If lines are missing or lint finds a problem (exit 1), the hook exits 2 and gives the session
both sets of findings in one turn. With `stop_hook_active: true`, the hook exits 0 without repeating the checks.
The review gate runs its own checks.

Codex runs the same script through `-c hooks.Stop` on both new and resumed card sessions. It gives the session
one chance to fix lint findings and add missing Done-when lines. With **Lint check** off, the brief has no
`lint.cmd` and the hook still checks the reply. OpenCode runs only the PreToolUse hooks.

An `agy` build, fix or rebase session runs the same hook through `agy/stop.sh`, the `Stop` hook in the worktree's
`.agents/hooks.json`. The hook reads the final reply from `transcriptPath`. If the transcript has no complete
reply, the hook reports that it could not check the lines. It gives `continuationActive` to `lintstop.sh`
as `stop_hook_active`. When `lintstop.sh` exits
2, it prints `{"decision": "continue", "reason": <the findings>}` and the session goes on. Otherwise it prints `{}`
and the session ends. An `agy` review, judge call, test action or ask has no `Stop` hook.

In an Antigravity card session, the guard blocks paths into the worktree's `.agents/` folder, including links.
If a shell expansion, a `find` pattern or an interpreter expression names `.agents`, the guard can refuse the command
even if the path would lead to another folder.
You can search for `config.agents` or run `rg -n "\.agents/.*json" conveyor` or `grep -rn "\.agents/.*json" conveyor`.
You can use `list.agents` or `Guard .agents + links` in a commit message.

## Flaky tests

The flaky-test record (`flaky.json` in the state folder, `lib/flaky.sh`) keeps each time a test case failed and then
passed when run again with nothing changed. A card whose test run passed on re-run adds one entry for each case that
had not passed on its first run: the case as `<file>: <case>` (a file that failed naming no case, or ran past its own
time limit, as the file alone), the card as its source, the card's issue and the time. A file that the step's time limit stopped
while it ran did not fail, so its pass on re-run adds no entry; a case that failed in it first still adds one. Each run is recorded as it ends, so a later
run loses none. From outside a card,
`conveyor.sh flaky add <case> <source> <note>` adds one entry with its source and note: a nightly whole test adds a
case that failed in the full run and passed alone. `conveyor.sh flaky off <case> <source> <note>` adds the entry the
same way and files no issue for it (the Board's Keep a case off, which files none); a later entry from a card still
counts it. A call with no case name or no source adds nothing and exits 2. `conveyor.sh flaky closed <issue>` keeps
the time the issue closed for each case it was filed for, so the snapshot's `off` agrees with card test steps (the
Board's Put back runs it after it closes the issue).
When files fail before the push or in its hook and then pass alone, Conveyor records each file with the source
`push <commit>`. It adds a comment to each open flaky issue for those files. It files one new issue for the other
files and names each file's previous fix, if any. Conveyor holds the new issue only when the control record's
rule `rules.flakyheld` is on ([Push](../docs/cards.md#push)).
Entries older than 30 days are dropped.

Before it adds its entry, `conveyor.sh flaky` drops each case that is gone from main, with all its entries. A case is
gone when its file is not in main's checkout, or when its name is not in its file or in a test file that runs through
it (a runner's case files). A file named from a subfolder of the checkout counts as that file. The command prints each
dropped case with its reason, and closes the case's open flaky issue with a comment that gives the reason. When it
cannot close the issue, or GitHub does not say whether the issue is open, it keeps the case.

When a case has entries from three different sources within seven days and no open issue filed for it, Conveyor files
one issue through its GitHub write path (the privacy check included), unless an open flaky issue of its area takes the
case (below): the title "Flaky test: <case> fails at random" for the first case of its area,
the labels of the pack's type, its last priority, the area of the case's test file from the pack's `labels.areaPaths`
(with no map, `<areaPrefix>engine` when the pack's `nonProductAreas` names it), and
`flaky-test` (made when the repo lacks it), and a body that lists the entries of those seven days and asks for the
test to be made reliable or removed, with a "## Done when" section: "The case fails no more for the cause found." It is an ordinary
issue, not a review follow-up. While that issue is open, later entries file nothing; once it is closed, only the entries
made after it closed count, and the next entry that meets the rule with them files a new one that lists only them. When GitHub does not say whether it is open, nothing is filed until the next entry.

Flaky issues are bundled by area, as the full test's issues are: the area of the case's test file is the first area
the pack's `test.map` names it in, else its area from `labels.areaPaths`, else `other`. When an issue filed for
another case of that area is open and holds fewer than 10 cases, the case goes on that issue in place of a new one
(the newest such issue, when there are more). The end of the issue's "## Done when" section gets a line for the case,
before the next heading, and a comment lists its entries. Card test steps keep each case of the issue off while it is
open. When GitHub does not take the body or the comment, the case is not added, and the next entry tries again. Else
the case gets a new issue, titled "Flaky tests: <area>" when a case of that area had an issue before. When GitHub does
not say whether the area's issue is open, nothing is filed until the next entry. The push's flaky issue
(above) is not bundled, and takes no other case.

A card whose run again still failed adds an entry for each case that passed in it (its file passed, or the case
printed `ok`); a case that failed again, or did not run, adds none from that run. A case that the card gets to fix
(it failed in each run of the card) adds one entry, with the card as its source, when it passed on main (the case
printed `ok`; for a file with no cases, the file passed) and is in a file the card's change does not add, edit, rename or delete.
Such a case adds no entry when the card's change edits a file that the case reads. This is a file whose path the case's
own failure output names, or a file that the test map (`test.map`) or `.conveyor/test-links.json` links to its test
file. A guard test that reads such a file fails because of the change, so its failure stays the card's. A file
that only the Test step's time limit stopped in the card's last run adds no entry: that stop is not a failure. A file
that its own time limit stopped is a failure, and adds an entry as above. A file that a run again or the run on main
shows as `ok` but did not run passed nothing, so it adds no entry. This is a file with the line `-- ok <file> (cached)`,
or a file whose own run printed `TESTRUN files=0` (it selected no test). A later fix
round of the same card adds no second entry. A test file that the card's change adds, edits, renames or deletes adds
no entry from that card, and the card's test step does not keep any of its cases off.

A case the record names as `<file>: <case>` is kept off card test steps until its flaky issue
closes: while no issue is filed for it yet, while the last one is open or GitHub does not say, and after it closed
only when an entry came after the closing. An entry for a case that passed on main does not keep the case off until
its issue is filed, so the next cards still run the case and can add their entries. A card's run is told to keep the case as passed (an `ok` line in its
`CONVEYOR_TEST_RERUN` list, unless the list already names the case or its file as passed, and an
`off<TAB><file><TAB><case>` line, unless a `fail` line names the case), so the command does not run it. An `ok` line
alone is also a case that passed in a run killed part-way, which a `changed` or `main` line that selects it runs
again; an `off` case stays off even then (a test file that cannot run in part runs whole); the full test suite and the whole test on main are given no such list and run it. A whole file
the record names, such as a shell test file with no cases, is kept off the same way only while the last issue filed for it
is open, or Conveyor cannot read its state: its card's list gets `pass<TAB><file>` and `off<TAB><file>`, unless a `fail` line names the file. A whole
file with no issue filed, or a case with no file, is never kept off. The snapshot's `flaky` lists the cases with
entries in the last seven days, and the cases that card test steps keep off (by an older entry, or by an open flaky
issue even after all its entries age out). Each has its count (its
entries in those seven days), the issue filed for it, `closed` (true when that issue is closed) and `off` (true when
card test steps keep it off, also when you use Keep a case off after its issue is closed). Each card test step reads
from GitHub only the flaky issues of the test files it selects, and none when the record names none of those files. It keeps
the closing time it reads, so `off` changes after the issue is closed again on GitHub. The Board's Health panel draws
the cases with entries in the last seven days as its "Flaky tests" line, and the Tests page says "Kept off as flaky"
only for a case with `off` true. When
its issue is closed, Put back is turned off, as there is no open issue to close.

## Repeat issues

When cards are blocked again and again for the same cause, Conveyor files one held issue for that cause. Each
blocked card's reason gets a signature: its first line, with commit ids, paths, card ids, `#<n>` and other numbers
each changed to `N`, cut to 60 characters. For a failed session, the signature keeps the full error shown after
`session failed (exit <n>):`, including its numbers and paths. A block from the Done-when check ("the Done-when check failed again after
its one fix session: ...") gets its signature from the first failure after that opening, starting with `Done-when: `:
a missing item line becomes `Done-when: no met or not met line`, an unnamed mark keeps its word (`Done-when: TODO is
not named in the reply`), and a not-met item becomes `Done-when: not met: ` followed by the start of the reply's
reason with `[likely]` and `[uncertain]` removed and commit ids, paths, card ids, `#<n>` and other numbers changed to
`N`. Any other Done-when failure keeps its words after `Done-when: `, changed the same way. The Done-when signature stays
within 60 characters. When 3 different cards are blocked with the same signature within 30
days, Conveyor files an issue with the label `<areaPrefix>engine` and holds it. Its title is "Repeated block:
<signature> (<n> cards in 30 days)". Its body names each card with its issue, the time of its block and its cost,
and quotes the reason of the newest card. Fix the cause in the engine, or add a check that stops it, then close the
issue. A block that waits for the owner's yes is not counted. A card that you shut with `shut` while it ran ("shut by
the owner") is not counted. A card stopped at its card or issue dollar limit ("stopped at the dollar limit") is not
counted: the card waits for you to raise the limit or give it back with `retry <issue> --usd <dollars>`. A card whose process was gone ("its process was gone: the machine or the loop stopped")
is not counted, also with a note that its comment was not posted: a reboot or a stop of the service caused it. Conveyor
gives the card back with its work kept, unless its change could not be kept or it split its issue into slices. A
note that its change could not be kept is counted.
A block of a session that made no change and said why
in its last reply ("the session made no change, so there is nothing to review. ... Its last reply: ...") is not
counted: the reply gives the cause of that card, and the cause is different for each card. This includes a main-red
fix card whose cases still fail on main ("... Its cases on main as it is now: ... Its last reply: ..."). A block of a session that
made no change and left no reply still counts. A block of a session that changed nothing and asks the owner, or
waits for the owner's decision ("the session changed nothing and asks the owner: ...", "the session changed nothing
and waits for the owner's decision: ..."), is not counted: each card has its own question, and the card waits for
your answer in **Needs you** on the Board (`docs/cards.md`). A block stopped at a dollar limit ("stopped at the dollar
limit ...") is not counted: it enforces your card or issue limit (`docs/configuration.md`), not an engine fault. A card
that the loop shut and archived still counts.

While an issue for a signature is open, more blocks with that signature file nothing. This includes an older issue
that you open again. After you close it, only the blocks after its closing count. When 3 new cards are blocked with that signature, Conveyor files a new issue, and
the new issue names the closed one. At most 3 repeat issues can be open at a time. While 3 are open, nothing more is
filed: the next block that gets to the count files its issue after one of them is closed. The record of the issues
filed and the notes written is `repeats.json` in the state folder.

Conveyor files a repeat issue only in the plugin's own repository. In any other project, the project's repository
has no engine code, so Conveyor files nothing there. It writes one plugin-problem note in the Foreman's
`plugin-bugs.md`: "Repeated block: <signature> (<n> cards in 30 days): <the newest card's reason>". The Board shows
the note in its Plugin problems pane. Click File to file it in the plugin's repository, or Dismiss. While the note is
in `plugin-bugs.md`, more blocks with that signature add nothing. After you file or dismiss it, only the blocks after
the note count. A note that is still in the file counts as an open repeat issue toward the limit of 3. When the note
cannot be written, the loop's log says so, and nothing is filed.

The same rule holds for every issue that Conveyor files, in any project that is not the plugin's own repository: a
review follow-up, a test issue, a self-heal or an issue filed from the Board. When the title or the body names a file
of the plugin that the project's checkout does not have, such as `conveyor/lib/push.sh` or `hooks/hooks.json`
(with or without `:<line>` after it), the issue is about Conveyor itself. A file name with no folder, such as
`.gitignore` or `package.json`, does not count, because a new project can ask for such a file. Conveyor files nothing. The step that filed it fails
as for any other refused write, and the loop's log names the path. A file of the plugin is a file that git tracks in
the Conveyor version that the project runs. Files under `.conveyor/` (your pack) and files that your checkout has too
are your own, and do not count. Such a problem goes to the plugin's repository, from the Plugin problems pane.

## Bug cards: the new tests fail without the fix

A card whose issue has the pack's type label (`labels.type`, a bug) asks the builder for a failing test.
On an ordinary bug card, no test file is locked. The review judges whether each new test would fail without the fix. Outside core and risk, a missing or weak test is no finding.
Main-red fixes keep their checks, including push and post-landing checks. Test speed checks also run as before.

For a push or post-landing repair, Conveyor checks the card after its build and before its review.
The test files its change adds or changes (paths the pack's `tests.patterns` match, [How test files are
found](../docs/configuration.md#how-test-files-are-found)) run on main's code without the fix, alone, in a worktree of
the commit the card was built on (`cards/mainrun/<card>.unfixed`), each file alone through the pack's
`test.fileCommand`. When the change also edits the project's test map (`test.map` in `.conveyor/project.json`), main's
map gets only the change's entries for the test files it adds, so a runner that refuses a test file its map does not
list does not fail a new test file there. The rest of main's map stays as it is: a link the change adds can be the fix
that its test checks. At least one must fail there. When all pass, the card goes back to its build
session once, told "the new tests pass without the fix, so they do not prove it" (its second `build` line has that
reason), and the check runs again; when it still does not hold, the card is blocked with that reason, with no review.
The files of the cases that failed then run again there with the whole change. At least one of those same cases must
pass with the fix. A case is a test that the runner's logs name as failed, or the whole file when they name no case
of it. The plugin test run's `(fail)` and `(pass)` lines name cases too. A case that failed by name must pass by
name: a case that the fix renamed, removed or skipped does not pass, even when its file passes. When no such case passes, the reason is "the new tests that fail without the fix do not pass with it, so they
do not prove it", on the same once-only route. Before either reason is given, the check looks at the issue. When the
issue names a test file as failing on main, under a `## What fails` section or in its title, and the change leaves
that file as it is, the check runs that file alone on main's code with the fix and without it. When a case of it fails
without the fix and passes with it, that is the proof, and the card goes on to review. When the worktree of main's code cannot be made in 2 tries, the card is
blocked with that reason, with no second build session and no review, even when the change adds or changes no test file
(because the worktree is also where Done-when tests would run).
When the worktree is made and the change adds or changes no test file (and no test named by the issue proves it), the
reason is `no test file found in the change: the change adds or changes no test`. When the change has a file in a folder
named `tests`, `test`, `__tests__` or `spec` that the patterns miss, the reason is `no test file found in the change
(patterns: <the patterns>): the change has <file>, which the patterns miss; set tests.patterns in .conveyor/project.json`.
When the pack sets no `test.fileCommand` and Conveyor has no runner of its own for one of those files, the check does
not run: the card is blocked with a reason that names
`test.fileCommand`, with no second build session and no review. When the project's test files run alone as plain
scripts, setup suggests `node`, `bash` or `python3` as `test.fileCommand`. A failed run counts only when a test failed in it: when the runner writes its logs, they must name a
file that failed (a runner that stops the run with no test failing proves nothing). A run whose test command could not
run (exit 126 or 127) proves nothing either. When the issue has a body line that starts with `Bug error:`, its text
(8 characters or more; only the first such line counts) must be in the output of a case that failed, exact in case,
with color codes taken out. The output of a case is its failure line and the lines under it, up to the next test
result. The output of a file that failed with no case named is all the lines of that file. Text that another case
printed does not count. A run that fails without that text goes back to the build session with the reason "the new tests fail
without the fix, but not with the bug's own error" (the same once-only route as above), and its result says whether the
command could not run or which text was not found. Each test file keeps its own time
limit there, its `# timeout: <seconds>` line among the comments it starts with; a file with no such line has no limit
of its own. The `testTimeout` setting limits the whole run, not each file, so the files before it can use most of
that time. When a file runs past its own limit, that file is stopped and named as timed out, and the run goes on with
the next file. When the run's limit stops the run and the runner's logs name a file begun and not ended, the result
says that the run's limit stopped it. Either way that file is no failing test, so it is no proof: a file that waits
with no end proves nothing. A run with no other failing test goes back to the build session with the reason "the new
tests pass without the fix". Each test file there reads its stdin from `/dev/null`. When the run's limit stops the
run and the logs name no such file, the stop alone is no test failure either: only the files that the logs show
failed count. A failed run whose logs give no
result for one of the test files (no pass and no fail of it) proves nothing either way, so it runs once more. When
that run gives no result for it either, the card is blocked with "the proof run on main gave no result for <file>:
<the run's last lines>", with no second build session and no review. The review is shown the check's
result. When a fix, test-fix or rebase session changes a test file that the check proved, the check runs again before
the next review or landing. When it does not hold then, the card is blocked with its reason. A card whose issue is not a bug, and a build that left no change, are not checked. A main-red fix card is
checked by the cases that main fails, not by its tests (the **main** verdict, above). A change with no
product code is not checked either. Such a change has test files (the paths that the pack's `tests.patterns`
match, test helpers in a test folder too) and nothing else but test helpers beside them and `.conveyor/project.json`,
as in a fix to a test that main made wrong. A test helper beside a test file is a file in the same folder that a
changed test file names by its name without its extension, and that no other file names but a test file and the pack.
It has no fix to take out, so its tests would run on the same code and pass, and the card would be blocked though
correct. The card goes on to
its review, and its Test step runs the changed test files. A change to `.conveyor/project.json` with no test file is
checked.
A change to test files and to pages (`.md`, `.txt`, `.rst`) that no changed test names is not checked either. Such a
page is one that the test map and `.conveyor/test-links.json` give no test, and whose file name no test that the
change changes names. A test that the change does not change can still read it. A page that they link to a test, or that a changed test names, can be the fix, so a change
to that page is checked.
The review judges whether each changed test still checks what it was
written to check. A change that changes only comments in its product files, with or without test files, is
not checked either, as a comment changes no behavior and no test of it can fail without the fix. Only
`.js`, `.mjs`, `.cjs`, `.ts`, `.mts` and `.cts` product files can be so: the `//` and `/* */` comments are found
in the whole file. Text in a string, code that a change puts between `/*` and `*/`, and a `/* */` comment that parts
two words are not comment changes. Blank lines can change too. Its result says the product change is comments only.
A change with any other product file, such as a `.css`, `.html`, `.sh` or `.py` file, or with any other change, is
checked as above.

A change that adds or changes no test file is checked another way. The check runs the test files that the issue's
`## Done when` section names, and the test files it names as failing (under `## What fails` or in its title), alone, on main's code with the fix and without it. It runs them even when the test map
or the links give the change a test file. At least one must fail without the fix, and they must pass with it. When the
issue names no test file and no test links to the change, Conveyor skips the check if the change edits only documents
(`.md`, `.txt`, `.rst`) or comments. For changed product code with no
linked or named test, Conveyor asks for one focused test. If the build still supplies none, Conveyor blocks the card.

A bug card that speeds up one test file is checked another way too. This is an issue whose title starts "Speed up the
test file", as the Board's Tests page files it (`conveyor.sh testissue`). The file is the one that filing named, else
the title's next word. Such a change keeps what the file tests, so its tests pass on main's code, and no test must fail
there. The file runs alone, with the change, on a test slot, through the pack's `test.fileCommand`. When that command
also runs other test files, a failure of one of them is named as another test file the change selects, apart from the
file's own failure. Before the change is applied, the file runs alone in the same way on main's code, in the same
step. Other cards can start or end between the two runs, so the load on the machine can be different for each run. The file must pass, and its CPU seconds with the change must be lower than on
main's code. When they are not, the card is blocked with "the file costs <after> CPU s with the change against
<before> CPU s on main in the same step", with no review. When the run on main's code fails or gives no CPU seconds,
the file is held to the median of its recent runs: the runs on the issue's "Last runs, newest first" line, as
the Tests page writes it. The Tests page writes `none` on that line when the file has no runs, and `— CPU s` for a
run with a clock time only. When the issue has no such line, or the line gives no CPU seconds, the check uses the
file's median on record. This is the median the Tests page shows. One run of a file can take much more or less time
than the last, so a run that is lower than the slowest of the runs on the "Last runs" line passes too. The card's `bugproof` line (result `ok` or `fail`) names the file and both numbers: `speed: {file, before,
after}`. When the file is not faster, and not lower than the slowest of those runs, the card
is blocked with "the file is not faster than <the median of its recent runs, or its median on record> (<before> CPU
s), as the verdict speed up asks: <after> CPU s now (<why the run on main's code gave no figure>)", with no review. When the file
fails, has no CPU seconds on record, or its run gives none, the card is blocked too, with the reason. The review is
shown the result.

An Optimize issue starts with "Optimize the test file". With a saved plan, the build brief gives the
per-case profile, root cause, proposed changes, permitted helpers, protected checks and challenger objections.
Conveyor uses the saved profile without another run. If the profile is missing or unreadable, Conveyor
runs the file on the card's starting commit to count the cases.

The builder can edit the target and the listed helpers. The review checks the evidence for a split
and checks that each case still proves the same behavior. Conveyor runs three pairs on test slots.
It runs the baseline first in pairs one and three and the change first in pair two. Each run counts
the target, any split files and the other tests that use the changed helpers. Conveyor also checks
which tests read those helpers in their most recently used passes in `testcache/v1`.

If a later run takes less than a tenth of the first run's wall time on the same tree, the proof line
names the run and says the test command seems to reuse a saved result. Conveyor leaves that pair
out of the count and the medians. It can judge the change on the first pair alone.

A change wins a pair if CPU time or wall time falls.
It must win all the pairs that count. If it wins two of three, Conveyor runs two more pairs in alternating order.
With five measured pairs, it needs four wins. No wins or a majority of losses fails the check.
If the other results fall short, Conveyor reports `inconclusive` and keeps the patch.

Across those pairs, the target is a cut of at least 20% and 1 second in median total CPU time.
The same cut in median total wall time counts if median CPU time does not rise.
If neither median rises, a smaller saving also passes. The proof shows `small gain` and the card goes on to tests and review.
The `bugproof` record gives each pair's CPU saving in `speed.pairs` and the result in `speed.outcome`.
The medians in `speed.medians` separate CPU time, the sum of case times when available and the sum of file wall times.

Without a plan, the card picks the fix. It speeds the file up, splits it, merges it into
another test file, or deletes it. No test must fail on main's code. The check follows the judge's verdict in the
issue: the line "The judge's verdict (...): <verdict>." that the Tests page writes, else the last `VERDICT:` line. An
issue with no verdict can take any of the changes below, each checked as the list after them says. The change must do
what the verdict asks, else the card is blocked with a reason that names the verdict:

- speed up: the change keeps the file and adds or removes no other test file, and the file must cost less than on main's code in the same step.
- keep: the change keeps the file and adds or removes no other test file, and the file must cost less than on main's code in the same step.
- stabilize: the change keeps the file and adds or removes no other test file. The build's reply ends with one line
  `STABILISED: <case> | <its cause> | <how the change removes it>` for each case that the issue names on a `CAUSE:`
  line, or at least one line when the issue names none. A case with no line blocks the card before the run. The file
  must cost at most 1.10 times its cost on main's code in the same step. The review gets the lines and checks each one against the code. When a fix's
  reply gives a line for a case again, that line replaces the build's line for the case.
- split: the change changes or removes the file and adds test files.
- merge: the change removes the file and changes another test file, or changes the file and removes another test
  file. It adds no test file. When the file stays, it and the other test files that the change modifies run alone with
  the change. They must cost no more than they cost without the change, run with each test file merged into the file.
- delete: the change removes the file and adds or changes no other test file.

Then the check depends on what the change does:

- The change keeps the file and adds no test file: the check is the speed-up check above, with main's cost of the file
  in the same step (for stabilize, and for a merge that removes no test file, the file may cost up to 1.10 times its
  cost on main's code, or as much as its recent runs when that run fails or gives no CPU seconds; for a merge that removes test
  files, the limit is the one given for merge above).
- The change adds test files (a split): the new files run alone, with the change, on a test slot, and so does the rest
  of the old file when the change keeps it. When the command also runs other test files, a failure of one of them is
  named as another test file the change selects. They must pass. Their CPU
  seconds summed must be at most the median of the old file's recent runs plus a start-up allowance for each file the split adds (Test
  file times, above). Else the card is blocked with no review. The reason names the sum, how far it is over its limit,
  and the allowance.
- The change removes the file and adds no test file (a delete, or a merge into another file): the file runs alone on
  main's code, without the change, and the review gets the cases that its runner named. The review must
  name, for each case, the test that still covers it, one line each: `COVERED-BY: <test file>: <case>`. Such a line is
  not a finding, and it stays in the review's record. A case with no test named is a finding.
- For a merge that removes the file, the test files that the change modifies also run alone on main's code, without the change and with it.
  They must pass both times. With the change, they may take their CPU seconds without it plus the CPU seconds of the removed
  file in its run alone on main's code (its figure when that run fails or gives no CPU seconds). Otherwise the check fails and names the cause.

The card's `bugproof` line names the file and both numbers, as for a speed-up: `after` is the CPU seconds summed of a
split, or of the files that a merge modifies, with the change, and null for a delete. For a merge, `before` is the
limit for those files. It also names the fix: `fix` is `sped up`, `split`, `merged` or `deleted`,
and `into` lists the test files that a split adds or that a merge changes (empty for the others). A change that
removes the file and changes another test file is a merge into that file; one that changes no other test file is a
delete.

For a speed-up or Optimize card without a measured profile, Conveyor counts case starts in the committed file
without running it. For a card without a plan, the brief gives the median CPU seconds of the file's recent runs
or its median on record. When the count and the median are available, it also gives the estimated average CPU
seconds per case. A split may take the median CPU seconds plus a start-up allowance for
each file it adds, as above. A change that keeps the file and adds no test file is held to the limit that the lists
above give for its verdict. That limit comes from runs on main's code in the same step. The check uses the figure in
the brief only when the run of the file on main's code fails or gives no CPU seconds, as above. The brief also says how the check above takes a split, and what the issue's verdict asks. It includes a rebuild
protocol that stays in both full and lean build prompts. The protocol asks the build to find the real bottleneck
before editing, and to map each case to its behavior and real caller. It asks the build to decide between removing
redundant tests and rebuilding around the bottleneck through shared fixtures, less setup, deterministic sync, the
narrowest real caller, isolation and repository limits. It forbids weakened assertions, bypassed real callers and
production logic copied into test helpers. For an Optimize card, the review gets the check's result and checks
per-case invariant retention, real-caller, process, concurrency and error-path coverage, repository constraints and
coverage evidence for deleted or merged cases.

The loop retries a blocked card by itself when the check above has changed since the card was blocked. When the loop
starts, it looks at each issue whose last card is blocked by an older version of this check. It retries the card one
time, as `conveyor.sh retry <issue> --fresh` does: the next card builds from nothing, and the old card's kept work moves
to a dated folder under `kept-dropped/` in the state folder. The log and the Board's card say "retried: the speed check
that blocked it has changed". The loop does not do this for an issue that you hold, or for a card that the current
check blocked. It retries each card in this way only one time, and `speedretried.jsonl` in the state folder keeps the
cards that it retried.

## The whole test on main

A card's test step runs the tests of what the card touched, each file alone through `test.fileCommand`. The whole test on main runs
only for a project whose pack names it, as `test.main`; a pack that names none has none. The loop runs it only while the
control rule `rules.nightly` is on (`conveyor.sh control rules nightly=on|off`, or **Nightly whole-suite test** on the
Rules tab). That rule is off by default, and a control record without it reads as off. `conveyor.sh main-test` runs it
whatever the rule says. The loop (`serve`) runs it on
the default branch, on the same test slots and beside the cards, so no card waits on it: at most once an hour, and
only when the branch has moved since its last run. With `test.mainAt` set in the pack (a time of day, `"HH:MM"`, in
the machine's local time), it runs once a day instead: the first time the loop looks after that time, when the branch
has moved since its last run.

When it fails, Conveyor runs each failed case again alone, one time, on the same commit (an engine case or a case of a
node test file runs by itself; a Python or other shell test file runs whole, and after a suite timeout the whole suite
runs). A case that passes that one rerun goes to the flaky-test record (Flaky tests, above) and files nothing. For the
cases that fail alone, Conveyor files one issue of the pack's second priority that names them, their failure lines and
the commits since the last pass, and the Board lists it under Needs you until a run passes. When that text is longer
than GitHub accepts, its end is cut, so a long list of cases can push the failure lines and the commits out of it. A
later failure of the same cases adds a comment to that issue while it is open, and files no other. A run whose failed
cases all pass alone counts as a pass.

A run that names no failing case but prints under 90% of the `ok <case>` lines of the last run that passed does not
pass: its issue says "ran N of about M cases" and shows the end of its output, and the last pass stays as it was.

## The test-speed survey

Test times taken on a busy machine swing two to three times from one run to the next, and a project's slowest lists
go stale as tests are added. So when the pack turns the survey on, the loop (`serve`) files one issue for the project
once a week or once a month, at the pack's second priority, in the machine's quietest hour:

- weekly: on each Monday, "Test-speed survey, week <ISO week> <year>";
- monthly: on the first day of the month, "Test-speed survey, <month> <year>".

The loop picks it only in that hour (on that day, or a later day when it had no room for it then), and its card
measures first, so its measurements start while the machine is quiet. Its card:

- runs each of the project's test files alone, one after another, in one of the machine's test slots, before its
  build session starts. Conveyor runs them, not the session, so the session's time limit (`tunables.buildTimeout`)
  does not stop a large project's survey. Each file keeps its own time limit, and the run's time limit is
  `tunables.testTimeout` for each file, not for all of them together. Conveyor measures each file's clock seconds and
  CPU seconds (user plus system, of the run and all it started) itself, with `conveyor/tools/testtime.sh`, and writes
  them to `.conveyor/test-times.json`. It does not use the times that the test runner or its report gives. A file
  that its own time limit stops gets no time;
- rewrites the project's slowest lists and its survey report from those times: every test file with its clock and
  CPU seconds.

It changes no test. It is a card, not a whole-suite run on main: the whole test on main (above) runs
only on its own schedule.

The settings, in the pack's `test`:

- `survey`: `"weekly"` or `"monthly"` files the survey; `true` is the same as `"monthly"`. Unset or `false`, no
  survey issue is filed: the survey is off by default. Turn it on in the Board's Test settings, Test-speed survey
  (which also shows the last survey filed and the next due date), or with `conveyor.sh test-settings survey weekly`
  or `monthly`.
- `surveyHour`: the hour, local time, 0 to 23 (default `3`: from 03:00 to 03:59), in which the issue is filed and
  the only hour in which its card is picked. The loop looks once a minute; one that is not running at any time in
  that hour of the Monday or the 1st files none that week or month.

The state folder's `survey.json` keeps the week or month of the last survey filed and its issue, so a week or a month
gets one survey whatever the loop's restarts; one GitHub did not take is filed at the next look within the hour.
`conveyor.sh survey` makes the same look by hand.

### The first survey

Setup asks "Run a first test-speed survey now?" (yes or no) only when `--survey` is given, and saves the answer as
the pack's `test.firstSurvey`. Without `--survey`, a pack with no saved answer gets no, and no survey is filed. Yes files one issue, "Test-speed survey, first", of the same kind and picked only in
the same hour: its card measures every test file alone (clock and CPU seconds) and writes the report as above, and
names in it, for the Foreman to file as cards, each shared helper the
measurements point to (a slow library call many files repeat, a costly fixture, a runner setting). No files none.
Either way the weekly or monthly survey runs only as `test.survey` sets it. To run a survey later, run `/conveyor-belt:setup --survey`, or `conveyor.sh setup --survey yes` from a shell, which files
another first-survey issue.

### The test-speed rules

Every project's cards and reviews get the plugin's general test-speed rules, with no setup: the "Keep tests fast"
section of the core card rules (`conveyor/rules/card-core.md`): no wrapper that only runs other tests again and no second case of one behavior;
one fixture, render or build per file where the cases allow it, and a case that runs several fixtures one after another
split into one case per fixture; the project's shared fast test helpers rather than the slow real thing, unless the
test is about that thing, and the function called rather than the whole program run when only the function is under
test. The helpers themselves depend on each project's stack, so the survey finds them per project.

## The full test suite

A project's full test suite is its pack's `test.full`, which `setup` sets to the test command in a new pack; a pack
that names none has none, and the Board shows both of
its buttons disabled with that reason. It runs only when asked, from Push and tests on the Board's Overview tab (`conveyor.sh full-test`),
on main as it is at that moment, in a worktree of that commit alone and on one of the machine's test slots. Cards keep
landing while it runs. One run at a time per project: a second press while one runs is refused and says so.
The run's time limit is not the card's `testTimeout`. It is 2 times the time of the last run of every file on record for
the project, and at least 1 hour. With no such run on record, the limit is 4 hours. A run that stopped at its time
limit is not such a run. A release's suite run keeps its own limits.
A run that stops at its time limit ends as cut. Its line says "stopped at its time limit, <s> s, after <done> of <of>
cases; <n> not run". `foreman status` and the snapshot's `fullTest` show that line. A cut run lists its failed cases,
but runs none of them alone and does not run the suite again.
A run that ends by itself with no list of its files (`test-full.log`) runs each failed case alone in the file that the
case's record names. A failed case with no such file is listed as "file not known", not confirmed as a code bug, and
does not run again. Such a run does not run the whole suite again.

- **Run full test suite** (`full-test`) runs it and shows the result (passed, failed with each failed case, or cut when
  it stops at its time limit), and pushes nothing.
- **Push landed** (`full-test push`) runs it first. Green: every landed commit of the commit it tested is pushed at
  once, through the same push and checks a card's push uses, and never a commit the run did not test (one that landed
  during the run waits for the next push); the Board says so. A remote whose main holds a commit the tested one lacks
  (one made there by hand) refuses it, and it is not merged and pushed again as a card's push is: that merge is a
  commit the run did not test, so nothing is pushed and the Board shows the push failed and why. Red, when each
  failed case passes its one rerun (flaky): the commit it tested is pushed as on green, and the result says
  "Flaky". Else red: nothing is pushed; press Push landed again once main is green. A press with no landed commit to push is refused.
  With `pushbatch` on or deferred checks due, Push landed requires the batch checks to pass on the selected commit.
- **Push anyway** (`push-anyway`), while a push or the suite of Push landed runs its tests, after a push failed and beside
  a red result: after a confirm that names the failed tests, or says that the tests did not end, the newest landed commit
  that the button showed is pushed and no test file runs ([`push-anyway`](../docs/commands.md)). After a full test run
  ends, the confirm names each failed test file once, and leaves out a file when all its failed tests passed when they ran again.

A release's suite runs its test files one by one or in parallel. `release-prep` and `release-run` take `--serial` or
`--parallel` for the run. With neither, they use the control record's `suiteMode` (`conveyor.sh control suite-mode
<serial|parallel>`, or **Release suite mode** on the Rules tab), which is `serial` in a record that sets none. The
record's `mode` keeps the mode the run used. `full-test` passes the control record's `suiteMode` as
`CONVEYOR_SUITE_MODE` (defaulting to `serial`) and its `suiteAtOnce` as `CONVEYOR_SUITE_AT_ONCE`, keeping any value the
caller already set in the environment.

When the state folder has no `release/<version>.md` with text and main has no `docs/releases/<version>.md`,
`release-prep` writes a notes draft to `release/<version>.md` in the state folder. Then it runs the suite on the
same head. It starts no card and does not wait. A saved file in the state folder is kept: no new draft is written, so
an edit is not lost. `release <version>` writes the file into its release commit as `docs/releases/<version>.md`,
beside the `plugin.json` and `marketplace.json` changes. With no notes in the state folder and none on main, `release`
stops and names the file. A version whose notes are on main already gets no draft, and its release keeps main's
file unless an edit is saved in the state folder. A draft that breaks the notes style does not stop `release-prep`:
`release` refuses it, and you edit the file. A draft that a test of `docs/releases/<version>.md` fails on is rewritten
from the test's output, 2 times at most. When the test still fails, the run stops as `refused`, with the test's
output as its reason. A run that an older engine left `waiting` on a notes card does not start again:
`release-run stop` ends it.

Run full test suite, Push landed and `release-prep` keep one record of results for each commit (`suites.jsonl` in the
state folder): each test file's ok or fail, with the commit, the time and the run that made it. `release-prep` reads
that record before every run. Run full test suite and Push landed read it when `test.cache` is not `"manifest"` and
`--no-cache` is not given. With `test.cache` set to `"manifest"`, Run full test suite and Push landed skip
`suites.jsonl` reuse, check read manifests per file, and run each file that cannot be kept (such as `noCache`, impure
reads or spot checks). With `--no-cache`, they skip `suites.jsonl` reuse and run every file. When a run reads
`suites.jsonl`:

- A run passed every file on the same commit: no test runs, and the result is green. Push landed pushes at once. The
  Board says "Reused the green run of <time> on <commit>".
- A run is on an ancestor of the commit (with more than one, the nearest ancestor): only the files that failed in it,
  the files that the commits since add or change, and the files that the changed-tests command (`test.command`)
  selects for those changes run. Each other file keeps its ok. The Board says how many files reran.
- There is no such run, or the commits since change the pack's test settings (`test.*`) or a file that their suite
  commands (`test.full` and `test.wholeCommands`, not `test.command` or `test.changed`) name (for example
  `.conveyor/test-full.sh`): the whole suite runs.

Push anyway does not read the record and runs no batch check. The next release runs each test file that it skipped.

Each whole-suite run whose tests ran, of a release (`release-prep`, or `release` when it runs the suite) or of Run full
test suite and Push landed, adds one line to `suite-runs.jsonl` in the cards folder as it ends, or as it is stopped
(`full-test stop`, `release-run stop`) or found with its process gone (by the loop, the next `full-test`, the pick, or
the next `release-prep` or `release`): its end (for a run found gone, the last time it wrote its record, not when it
was found), its start, its kind (`release` or
`full test`), the release's version (null for a full test), the commit, its state (`passed`, `failed`, or `stopped` for
a run stopped, lost, or cut at its time limit), the cases done and failed, the failed cases
judged flaky, the files that failed, its seconds, its mode, the files it ran at once and the machine it ran on. A run of Run
full test suite also names its start in its own record, so the Board shows its failed cases under its line and not
under another run's. A run that runs no test adds none: a
release that takes its suite's pass from the commit's status, and a run that reuses a pass of every file on its very
commit. The file keeps its last 50 lines, and the snapshot's `fullTest.runs` holds the last 10 by their end, newest first.

A red run's failed cases each run again alone one time on the same commit, at once, with no wait for the machine's
load and no run of the failed cases together (the command is told, in its
`CONVEYOR_TEST_RERUN` list, that every other file passed and which case of the file to run: a command that ignores the
list runs its whole selection. `.conveyor/test-full.sh` runs only the named case of an engine case file, a node test
file or a Python test file, and runs another shell test file or a single file that timed out whole) and judged as the
nightly whole test judges them (below). Each rerun starts from the files of the commit:
tracked files that the suite or an earlier run changed go back to the commit (for example, a quarantine list where the
runner added a row for a file that ran past its budget: the rows of the commit stay), and the untracked files that
they added are removed. Ignored files,
such as the linked dependencies, stay. Each rerun also puts back the files in the checkout's Git directory as it
found them, and removes the files that the run added there. This does not include the `objects`, `refs`, `logs`,
`worktrees` and `modules` folders, symbolic links or empty folders. Thus a pass that the runner records in a file there
does not make it skip the file in the next rerun. When the control record's `suiteMode` is `parallel`, the reruns
of different cases go side by side, at most the control record's `suiteAtOnce` at a time. Each case runs in its
own copy of the worktree, and each run takes a test slot of its own. In serial mode, the cases run again one at a
time. A run on a remote machine (a box) also runs them one at a time. The verdicts:

- passed its one rerun: flaky, an entry on the flaky-test record (source `full test <commit>`), with the reason
  "failed in <run>, passed its one rerun".
- failed its rerun, and the rerun timed out, was killed or failed with words of the machine,
  the network or a missing program (a refused or lost connection, a name not resolved, no disk space or quota, no
  memory, `command not found`, `exec: <program>: not found`, `sh: <n>: <program>: not found`, `is not on PATH`,
  `spawn <program> ENOENT`, or `No such file or directory` on the line where a shell or `env` starts a program):
  outside the code, recorded as declined with that reason.
- failed its rerun without those signs of trouble outside the code. Conveyor files a fix issue even if no
  landed card explains the failure. When origin lacks landed commits, Conveyor also runs the case alone at
  origin's commit. If it passes there, the issue names the newest landed commit that changed the file, or
  the newest landing if none changed it.
- cause unknown because Conveyor could not run the comparison. Conveyor files no issue.

Conveyor groups cases by test file area. It uses the first area for the file in the pack's `test.map`,
then the area from `labels.areaPaths` if the map gives none, then `other`. Each issue lists up to 10 cases
in one area, with each failure line, rerun, cause and Done-when item. It gets the pack's second priority (P1).

Conveyor skips cases that an eligible open issue or fix card already names. It skips held unreleased issues,
except a debug fix filed through **File this fix** unless the owner explicitly holds it with
`conveyor.sh control hold`. It also skips released issues flagged as edited after release, and unreleased
outside-contributor or unqueued-collaborator issues. For a
released issue with a saved body checksum, it checks the title and body kept at release, and skips the issue with
a warning if the saved title is missing. For an owner-authored released issue with only a release time, it uses
the live title and body. It adds new cases as comments to the area's newest open full test issue. A run opens at
most 5 issues. The run's line in `fulltest.jsonl` lists the cases left out with their batch numbers
(`leftOutBatch`). The last log line gives the number of batches left out.

The run lists declined cases and other failures it could not confirm under `unconfirmed`, with the failure
line and reason. The Board shows each failed case and its result. In a release, a case that fails its
rerun blocks the release.

## Test actions

A test action asks a model about one test file of the project, in one headless session that needs no code review
and files no issue (or runs the file by hand, with no session: `testaction run`, below):

- `conveyor.sh testaction judge <test file>` checks the health of the tests. The session explains failures and ends
  with `VERDICT: <keep | delete | stabilise>`. Conveyor can still read earlier verdicts, including indirect.
  Stabilize is for a file whose failures with the
  verdict flaky, slow or main have a cause in the test: shared state, timing, order, environment or a fixture. The session
  names the cause of each failing case on a line `CAUSE: <case> | <kind> | <one-line reason>`. The kind is
  `shared state`, `timing`, `order`, `environment` or `fixture`. Before that line it names each hollow case of the file, a case
  that passes but proves nothing, on a line `HOLLOW: <case> | <kind> | <one-line reason>`. The kind is `mock-echo`
  (it only checks that a mock gives back what it was told to give), `text-only` (it only checks that a file contains
  some text), `no-assert` (it has no assertion) or `defined-only` (it only checks that a value is defined or truthy).
  When the recent runs of the file took more than 2 times their CPU seconds on the clock, it names each wait on a
  line `WAIT: <case> | <kind> | <file:line> | <one-line reason>`. The kind is `sleep`, `polling`, `timeout`, `lock`,
  `network` or `other`.
- `conveyor.sh testaction explain [--time <zone> <12-hour | 24-hour>] <test file>`: which card made the file slower,
  and what in its change is the cause. The times in its facts are in the time zone and on the clock that `--time`
  names (the Board sends those of its browser and its Time setting); without it, in this machine's time zone on a
  12-hour clock.

The test file is a path of the repo as main has it. The session runs on the Tests seat of the control record: a CLI
installed on the host, a model and an effort, set by `conveyor.sh control tests <cli> <model> [effort]` as the other
seats are (any model name, listed by that CLI or not; an effort left out is medium, or the model's default on
antigravity). With no Tests seat set, the
command starts no session and says why (exit 2).

The session is given the file; its recorded times, from the test lines of the card records (`times`, `timed` and
`slow`); the cards that ran it; its entries on the flaky-test record; and its 5 newest failed test steps, each with
its verdict (card, main, slow, flaky, or none on record), its card, its failing cases and the end of the step's output. It may read the repo: it runs in a copy of
main as it is at the ask (a worktree under the cards folder, removed when the session ends), whose files it cannot
write. It may not write to the repo, file an issue or change state. Each non-debug session can read git history and
read-only copies of `selfheals.jsonl` and `declined.jsonl` in a read-only folder beside its worktree, removed when the
session ends. A Claude session gets `Bash` in permission mode `default` with no git allow rule (and `cb-ast` when
ast-grep is installed), a Codex one its read-only sandbox, an OpenCode one the read-only guard plugin with the same
screened search and read-only `git` commands, an Antigravity one only the tools that read, list and search its worktree
and a screened search command (`rg`, `grep`, `find`, `ls`, `cb-ast run`, read-only `git`) in the `agy` sandbox.
`GH_TOKEN` and the other GitHub tokens stay unset, and the `gh` first on its PATH refuses every call. The command returns
the action's id once the session has started, or once it is queued.

At most 3 test actions run at once: sessions and runs by hand (`testaction run`, below) together. The command takes
each ask. When 3 actions run, it keeps the new ask as `queued`. The oldest ask that can run starts next.
`conveyor.sh testaction stop <id>` cancels a queued judge, explain, run, optimize or debug action.
Its record says stopped. An ask that
cannot start (its copy of main cannot be made) is failed, with the reason.

Each action keeps two files in `testactions/` of the state folder, which stay after the session ends:

- `<id>.txt`: the session's text, written as the session writes it, so the Board can show it while the session runs.
- `<id>.json`: its record: `id`, `action` (judge or explain), `file`, `project`, `commit` (the commit of main at the
  ask, which the session reads, also when it is queued), `start` (the time of the ask while it
  is queued, then the time it started), `asked` (the time of the ask, in microseconds since 1970, which orders the
  queue), `end` (null while it is queued or runs), `state` (queued, running, done, stopped, failed or timed out), `cli`, `model`, `effort`, `limit` (the time limit, in
  seconds, so the Board can show time used against it), `verdict` (judge: the verdict word, or `no verdict` when the
  text's last line names none; explain: null), `hollow` and `hollowSkipped` (judge: its `HOLLOW` lines as
  `[{case, kind, reason}]`, and how many lines that start `HOLLOW:` could not be read, with no case, no kind of the
  four or no reason; such a line is left out and fails nothing), `causes` (judge: its `CAUSE` lines as
  `[{case, kind, reason}]`; a line that cannot be read is left out), `waits` (judge: its `WAIT` lines as
  `[{case, kind, at, reason}]`, `at` the file and line; a line that cannot be read is left out), `pid` while it runs,
  and `reason` for a failed one.

`conveyor.sh testaction stop <id>` can also stop one of those actions while it runs.
For any other action, the command exits with code 2. To stop a suite plan, a pattern scan or a code audit,
put `suite-plan`, `pattern-scan`, `ssot-audit`, `fallback-audit` or `guard-audit` before `stop`.
On the Board, only an admin can stop a suite plan. The pack's `tunables.testActionTimeout` limits each single-session
action (900 seconds by default). For multi-wave **Code Audits** and windowed **Commit Patterns** scans, that limit
applies to each active judge session, not to prior waves or queue time. An action or session that runs past its limit
is ended and recorded as timed out.

### Plan a faster test file

`conveyor.sh testaction optimize <file>` prints a plan ID. Conveyor runs `test.fileCommand` from the project pack
on a copy of the commit at the tip of main when you asked. The profile shows CPU and clock time. It lists the
slowest cases first when the runner reports case times. Otherwise it marks the profile `file-only`.

The Tests seat reads the profile and the code. It can say `KEEP`, `INCONCLUSIVE` or `OPTIMIZE`. Only `OPTIMIZE`
gets a second read. A model from another family, when set, checks for weaker tests, deadlocks and simpler changes.
It gives objections and says `APPROVE`, `REVISE` or `KEEP`. Both sessions are read-only. Either model can say
`KEEP`. The record gives the reason in `slowOnPurpose`. Each finished plan stores the git blob hashes of the target
file and its permitted helpers in `blobs`. Another request returns the same ID while those blobs still match main
(or at the same commit for older records with no `blobs`), and a request for a file that already has a queued or
running plan returns that action's ID without starting a duplicate.

Read `testactions/<id>.json` in the state folder. Check the commit (`sha`), `blobs`, profile, cause, proposed changes,
permitted helpers, expected savings, checks to keep and objections. Use `conveyor.sh testaction optimize stop <id>`
to stop a plan in the queue or while it runs.

The command `conveyor.sh testaction optimize-bulk <file>...` ranks files by total CPU time over the last
7 days. It prints cached KEEP IDs and starts up to 5 new plans. When a bulk profile measures under 1.5 CPU s and
the file has no shared-helper lever across multiple test files, the plan ends as `KEEP` with `outcome` `too-fast`
without calling a model. Files with a `null` CPU time, explicit single-file requests and multi-file helpers still
run normally. Files with the same known helper as the
cause at the matching blobs share one place. The command names the files it skips. Only one plan
runs at a time. It takes one of the 3 test action slots. Planning files no issues or cards.

`conveyor.sh optimize-plan build <id>` queues one Optimize card with the plan. For `REVISE`, the builder must
address the objections. The rule `testissues` controls whether the card has a GitHub issue. If the target file or
any permitted helper has changed on main (or main moved for an older record with no `blobs`), ask for a new plan. On the Board, **Optimize** and **Bulk Optimize** ask for plans. **Build** runs
this command. **Keep** closes the plan until you open it again. **Mark slow on purpose** lets you
edit and save the reason. The CPU rules then leave the file out. The Board shows the paired proof
with separate CPU, case and wall clock times, including a result of `inconclusive`.

`conveyor.sh testaction suite-plan [--target <minutes>]` asks the Tests seat for a plan that makes the whole test
suite run in the target time (the default of `suiteaudit.py`, below, when you give none). The target is a whole
number of minutes from 1 to 1440. Any other value is refused (exit 2), and so is a Tests seat that is not set. It
runs as a judge does: the same tools, copy of main, queue, time limit and text file. `testaction suite-plan stop
<id>` stops it. When it starts, `conveyor/tools/suiteaudit.py` writes the facts of the suite to `<id>.facts` in `testactions/`. The session
reads a copy of main at the commit the facts come from, also when the plan waited in the queue. The session gets the facts, the 5 slowest files, the cheapest file of one case and the worker pool to use (`poolAdvice`). When
the session gives no toggle of `test.poolCommand`, the plan keeps the toggle of `poolAdvice`, so you can switch on
the built-in worker. The session names each setting to change on
a line `TOGGLE: <setting> | <value> | <one-line reason>`, where the setting is one of the speed-ups in the facts.
It gives each card as a block of lines:

```
CARD: <title>
WAVE: <n>
DEPENDS: <card numbers, comma-separated, or none>
SAVES: <CPU seconds that one whole-suite run saves>
<the text of the issue>
END CARD
```

The cards are numbered from 1 in the order of their `CARD` lines. A card depends only on cards of an earlier wave.
When the session ends, its record (`action` suite-plan, `file` null) holds `target`, `accelerators` (the speed-ups
in the facts, on or off, as they were at its start), `poolAdvice`, `toggles` (`[{setting, value, reason}]`), `cards`
(`[{n, title, wave, depends, saves, body}]`) and `skipped` (`[{line, why}]`). A line or block that cannot be read
goes in `skipped`, with its line in the text and the reason. A `TOGGLE` line whose value its setting does not take
(the values of `suite-plan apply`, below) is not kept as a toggle. A block that has no `END CARD`, a bad field or no text
is not kept as a card. A card whose text fails the Done-when form check (no `## Done when` section with a `- <item>`
line, or a second `Done when` heading, naming both lines) is not kept. A card that depends on a card that is not kept, or on a card in the same or a later wave, is
not kept. The snapshot's `tests.suitePlan` is the newest plan that ended done, with the same fields, or null. It
also holds `filed` (the cards filed of it, below), `before` (`{time, wall, cpu}`: the newest full-suite run that ran
every file at or before its start, or null with none), `landed` (the time the last of its filed cards landed, once
each has a landed line; a card retried after it was filed lands as the new card that picked its entry again; null
until then, and with none filed) and `after` (`{time, wall, cpu}`: the first full-suite run that ran every file on a
commit that holds the landed commit of each filed card, or null). `tests.suiteNow` is what the Suite speed box shows
now: `run` (the newest whole-suite run that ran every file, `{time, wall, cpu, files}`, `wall` the seconds it took
from start to end, `files` how many files it timed; null with none), `cores` (this machine's cores, less the cores that `reserveCores` keeps for you; the
CPU budget of a target), `accelerators` (`testTmpfs`, `test.poolCommand` and `test.cache`, each `{value, on}`; null
where it cannot be read) and `weeklyCardCost` (`{days, top, unmeasuredRuns}`, the top five tracked test files by
recorded card-test CPU seconds in the last seven days on or after the test history's start, each `{file, cpu, runs,
spine}`, excluding surveys, hand runs, whole-suite runs, reused passes, carried timings, skipped steps and failed
`test.checkCommand` lines; `unmeasuredRuns` counts card runs in the window with no CPU measurement). The Python
snapshot also adds `trend` and `comparison`, built from eligible whole-suite runs (numeric `wall`, not a run by hand):
`trend` holds up to the 20 newest runs, oldest first, each `{time, sha, wall, cpu, files, yieldSec}` with no per-file
map; `comparison` compares the two newest runs (`previous` and `latest`, or null with fewer than two), with
`populationChanged`, `counts` (`startedFailing`, `passedAgain`, `added`, `absent`, `unknown`, `latestUnknown`), `skip`
(`skipped`, `todo`, `reportingFiles`, `totalFiles`; missing or null counts stay null and are left out of
`reportingFiles`), `preview` (up to 10 names each for `startedFailing`, `passedAgain`, `added` and `absent`) and
`slower` (up to 5 files with valid timings in both runs that got slower, `{file, previous, latest, delta, metric}`).
`before`, `after`, `run`, `trend`, `comparison` and `weeklyCardCost` count only the runs on or after the test
history's start (`test-settings history-start`).

`conveyor.sh suite-plan file <id> [--cards <n>[,<n>...]]` files the cards of the plan `<id>`: all of them, or the
card numbers you give. It files them in wave order, so a card is filed after each card that it needs, and the body of
each card gets a `Depends on:` line for each of those cards. When the rule **Tests page actions** under **Cards with
no GitHub issue** is Off (`rules.testissues`), each card is a GitHub issue, and the lines are `Depends on: #<n>`. The
issue is held as an issue from `testissue` is held: for a Foreman session, or when new issues start held. When the
rule is On, each card is a card with no GitHub issue, shown as Suite plan. Its lines name the card ids, or the
issues of the cards filed as issues before. The record keeps each card that was filed in `filed`
(`{"<n>": "#<issue>" or "<card id>"}`). A card is not filed twice, and a later run links its cards to the cards filed
before. While one run files the cards of a plan, a second run of the same plan refuses (exit 1). The command refuses
(exit 2) and files nothing when the plan did not end done or has no cards, or when a number is not a card of the plan.
It also refuses when a card needs a card that you did not choose and that was not filed before. When a card's
`## Done when` item matches the engine's patterns for a measured time or CPU figure (such as a suite time limit with
digits or a request to report CPU seconds), for a note on an issue, or for a request only that whole test files pass
(whatever the rule is), the command moves that item to `## Measured by Conveyor` at the end of the card's text. An item
written another way (such as a spelled-out time limit like "five minutes") stays in `## Done when`. When every item
moves, the item "The change does what the text above says." stays in `## Done when`. When items move, the command
prints one line with the number of moved items. With the rule Off, it
also refuses when a card fails the Done-when form check (no `## Done when` section with a `- <item>` line, or repeated
`Done when` headings), or needs a card that was filed with no
GitHub issue: an issue waits only on issues. When a card cannot be filed, the command stops at that card (exit 1).
The cards before it stay filed.

`--edit <n> <title> <body>` (once for each card) files card `<n>` with that title and body in place of the plan's
own. The record keeps the plan's own text. The title is one line. The command refuses (exit 2) and files nothing when
card `<n>` is not one that it files now, or when the body fails the Done-when form check (no `## Done when` section
with a `- <item>` line, or repeated `Done when` headings),
whatever the rule is.

`conveyor.sh suite-plan apply <id> <setting>...` sets each setting that you name to the value of its `TOGGLE` line in
the plan `<id>`, which must have ended done. You name the settings, and the values come from the plan. The settings
are `testTmpfs` (in the host file: `auto`, `false` or a folder from `/` that the test runs can use), `test.cache`
(`manifest` or `off`), `test.shellAccel` (`true` or `false`), `test.poolCommand` (a command), all three in the pack,
and `suiteAtOnce` (a whole number from 1 to 999, as `control atonce` sets it). The command first checks every value.
It refuses (exit 2) and sets nothing when a setting is not one of these or is named twice, when the plan has no
`TOGGLE` line for it, or when its value is not one that the setting takes. It prints one line for each setting that
it sets. When a write fails, it stops (exit 1), and the settings that it set before stay set.

`conveyor.sh testaction pattern-scan [--since <sha|tag|Nd|all>] [--area <path>] [--diff <spec>] [--diffs
<none|hotspots|all>] [--model <cli>:<model>:<effort>]` asks a model which classes of bugs come back in the git
history, and how to stop each one. The model is the Tests seat. `--model` sets another one for this scan only: a CLI
that the test actions run (`claude`, `codex`, `opencode` or `antigravity`), an effort that CLI takes and a model this
machine can start. With `--model`, the scan needs no Tests seat. It runs as a suite plan does: the same tools,
read-only copy of main, queue, time limit and text file. `testaction pattern-scan stop <id>` stops a pattern scan, and
no other action (exit 2). `conveyor.sh testaction stop <id>` does not stop a pattern scan (exit 2). On the Board, only
an admin can stop a pattern scan.

The command checks each flag before anything starts. It refuses (exit 2), and starts nothing, when a flag is given
twice or has no value, or when a value is not one of these:

- `--since`: `all`, `<N>d` (the last N days, N from 1 to 3650), or a SHA or tag of a commit. A branch name is
  refused. The record keeps the SHA that a tag or a `--diff` side names when you ask, and the scan reads main as it
  was then, also when it waits in the queue. With no `--since` and no
  `--diff`, the scan starts at the `watermarkSha` of the patterns store, below, or at `all` when the store has none or
  that commit is missing from the checkout.
- `--diff`: `<base>..<head>`, or one `<sha>`, of the characters `A-Z a-z 0-9 _ . / ^ ~ : -`, not starting with `-`,
  each side a commit. It cannot go with `--since`.
- `--area`: a path of main. The scan reads only the commits and lines of that path.
- `--diffs`: `none`, `hotspots` (the default) or `all`: whose diff lines the dossier reads.
- `--source`: `commits`, `selfheals` or `both`: what the dossier reads. `both` is the default, and `commits` is the
  default with `--diff`. With `selfheals` or `both`, the dossier also reads the self-heals lists of the state folder
  (`selfHeals`). The scan only reads these lists. It never changes them.

When it starts, `conveyor/tools/commitaudit.py` writes the dossier of the range to `<id>.facts` in `testactions/`, and
the commits that the dossier read go to `<id>.shas`. The scan reviews the evidence in batches under one time limit.
Run the same scan again to continue an interrupted review ([Commit Patterns](../docs/cards.md#commit-patterns)).
Each session gives its answer in two parts.
First, a line for each pattern:
`PATTERN: <id> | <tier> | <severity> | <target> | <signature> | <per week> | <summary>`. The tier is one of `LINT`,
`AREA-RULE`, `BRIEF-HINT`, `TEST-INVARIANT`, `REFACTOR` and `RULE-AUDIT`. No field holds a `|`. The target is a path
of the repository with no `.` or `..` part, no `//` and no `/` at its end. The signature is `none` or the id of a
diff signature that the dossier gives. Then a block for each card: a
`CARD: <title>` line, `FOR: <pattern id>`, `PROOF: <sha>, <sha>...`, `RULE: <one sentence>`, the text of the issue and
an `END CARD` line. The `RULE` line says what the card makes sessions do or not do. It is not part of the issue's text.
The model gives a pattern only when it can propose a card that prevents it. A `PATTERN` that no kept card names in its
`FOR` line is left out and goes in `skipped` with the reason `PATTERN <id> has no card`.

The prompt (`PSASK` in `conveyor/lib/patternscan.sh`) also directs the model on recurring reuse and
single-source-of-truth (SSOT) violations, such as code that bypasses or copies a canonical helper, parser, formatter or
UI primitive. When commits or self-heals repeat one that a deterministic check can reliably detect, the model prefers a
`LINT` pattern and card. The card proposes banning the raw or duplicate pattern through the project's linter config,
`ast-grep` or a pack lint command, and names the canonical replacement. Patterns that a lint check cannot reliably
detect keep the other tiers. Once filed (`pattern-scan file`) and implemented in the pack's `lint` commands
([Promoting recurring SSOT findings to lint rules](../docs/configuration.md#promoting-recurring-ssot-findings-to-lint-rules)),
the check runs on later cards before review and at the landing gate.

When the session ends, `conveyor/tools/commitaudit.py --similar` compares each card's `RULE` with each paragraph and
list item of the core card rules, `.conveyor/card-rules.md` and the area rule files of the pack's `areas` (in a card's
brief, `cardrules()` matches each glob in `areas` against paths named in the issue's title or body as written or by
their trailing path segments via `cardrulestail()`, adding each matching rule file once in pack order). An area rule
file is compared only with a card whose target is that file, or whose `PROOF` commit changed a file of that area. A
`RULE-AUDIT` card, a card with no `RULE` line and a `RULE` of fewer than 5 content words are not compared. Content words
leave out common stop words, keep "not", "never" and "without", cut plural and tense endings and a trailing "e", and
count each different word once. The share is
the `RULE`'s content words that the paragraph also has, of all the `RULE`'s content words. When the best share is 0.6
(`SIMILAR` in `commitaudit.py`) or more, the card gets a note: `Similar to a rule you have, in <file>: <the first 100
characters of the rule>`. When that cut ends in a code span, the note stops before the span. The note of a `LINT`, `TEST-INVARIANT` or `REFACTOR` card also says to tell in the card's
text if the check replaces that rule. A rule file outside the repository is named by its file name alone. An area rule
path whose real path is outside the repository is not read. The note changes no card: no card is left out, and its
checkbox and text stay as they are.

On the line under a `PATTERN` line of the tier `LINT` with the signature `none`, the model can give a match:
`MATCH: <a file glob, or *> | <a Python regular expression>`. The line is cut at its first `|`, so the expression can
hold `|`. A `MATCH` line under a pattern of another tier, or of a signature, goes in `skipped` with the reason, and
its pattern keeps what it has. When the session ends, `conveyor/tools/detectors.py` tests each match on the distinct
commits that the `PROOF` lines of its pattern's cards cite. A fix commit shows the pattern when the match finds a line
that it removed and no line that it added. Any other commit shows it when the match finds a line that it added and
no line that it removed. The match reads the files that its glob fits, but not a file under a folder named
`fixtures`, and not a test file (the pack's `tests.patterns`) unless the glob fits only test files. A moved file gives
no lines. The match is matched when 2 or more of its proof commits show it and it finds 5% or less of the lines of
its files at the head. It must have at most 200 characters, compile with Python `re`, and have a glob that fits a
file. Each test runs in a child process that is stopped after 10 seconds. A match that is not matched goes in
`skipped` with one reason, such as `shows in 1 of 3 proof commits` or `fits 100% of the lines`, and its pattern and
cards stay. A matched pattern keeps `match`, `matchGlob` and `matchProof` (`{shows, of}`).

Each pattern of the scan's record also has `alsoFits`: the recent commits that its detector fits outside its proof
commits. The detector is its fixed signature or its matched match, with the same rules of files and lines. The tool
reads up to the newest 500 commits of the head, without merges and without the proof commits. A hit is a commit with a line
that the detector fits. The value is `{hits, commits, days, partial, head, sample}`: `commits` is the number of
commits read in full, `days` is the days from the oldest of them to the head, `head` is the scan's head commit and
`sample` gives the first hit (`{sha, file, line}`) of each of the 3 newest hit commits. Each pass runs in a child
process of its own after the match test, and stops after 10 seconds. A pass that stops keeps what it read, with
`partial` true, and a match that passed its test stays matched. `alsoFits` is null for a pattern with no detector,
when the detector could not run or failed, and for a pass that read no commit.

A scan of the self-heals also gives the model the dossier's `selfHeals.escalationRadar`, and tells it to put the
patterns of those areas, files and families before P3 cleanup. A `PROOF` line can also cite self-heal ids. A self-heal
id is `h` or `d` and 12 hexadecimal digits, and the dossier's `selfHeals` must give it. The model can then give these
lines, outside a card:

- `PROMOTE-HARM: <id> | <severity> | <reason>`: a self-heal to move up to harm. The severity is `P0` to `P3`.
- `DROP-STALE: <id> | <kind> | <reason>`: a self-heal to drop. The kind is `missing-file`, `line-gone` or
  `duplicate`.
- `CLUSTER-BATCH: <cluster id> | <area or multi> | <count> | <ids> | <root cause>`: the self-heals of one root
  cause, with 1 to 25 ids, comma-separated. The area is `multi` or one of the areas in the dossier's
  `selfHeals.byArea`, such as `area:engine`.

A line with a self-heal id that the dossier does not give goes in `skipped`, and so does a card whose `PROOF` cites
one.

When the session ends, its record (`action` pattern-scan, `file` null) holds `mode` (`history`, or `diff` with
`--diff`), `since`, `area`, `diffSpec`, `diffs`, `source`, `patterns`, `cards` (`[{n, title, pattern, tier, wave, target,
proof, rule, body, note}]`, `rule` and `note` null when there is none), `skipped` (`[{line, why}]`), `promoteHarm` (`[{id, severity, reason}]`), `dropStale` (`[{id, kind,
reason}]`), `clusterBatches` (`[{id, area, count, ids, cause}]`) and `closed` (`[{id, reason}]`, the patterns
that the scan closed). Each pattern has `healIds`: the self-heal ids
that its cards cite. A line or block that cannot be read goes in `skipped`, with its line in the
text and the reason. A scan keeps all patterns with valid cards. A card is not kept when:

- its text has no `## Done when` section with a `- <item>` line;
- its title, text or `RULE` line names a person, an email, a link or a handle, or holds a home path, a token or another item that
  the privacy check refuses;
- its `PROOF` names fewer than 2 commits of the scanned range and self-heals of the dossier (1 when `--diff` names one
  commit), or a self-heal id that the dossier does not give;
- its pattern targets `conveyor/rules/card-core.md` (in any case) and the dossier counts 2,560 words or more in that
  file;
- its `FOR` names no pattern that was kept, or the block has no `END CARD`, a bad field or no text.

A scan that ended done writes its patterns to `testactions/patterns.json`: `watermarkSha`, `lastScanId`,
`lastScanAt` and `patterns` (`[{id, tier, severity, summary, target, signature, match, matchGlob, area,
baselinePerWeek, status, dismissReason, closedReason, closedAt, writtenAt, filedIssue, filedIssues, filedEvidence, landedSha, before, after, outcome,
signatureKnown, healIds, baselineHealsPerWeek, afterHealsPerWeek}]`). A matched pattern has `signatureKnown` true. A store that an older scan wrote can also hold `afterPerWeek`, an old rate a week. A new pattern is `proposed`. A pattern that is filed, landed or
dismissed keeps its status. A proposed pattern that the scan does not give again, and whose `target` is a
path that the scanned head commit does not have, becomes `closed`: `closedReason` is "its target <path> is no longer in
the project" (one line, at most 200 characters) and `closedAt` is the time. Then a proposed pattern that the scan
does not give again, and that a `GONE` line of the scan names, becomes `closed` with the reason of that line. A scan
sets `writtenAt` to its time on each pattern it writes. A proposed pattern that has no `writtenAt` gets the end time
of the newest done scan that gave it, or the time of the scan when no scan record gives it. Then, after a history scan
with no `--diff`, no `--area`, the whole history (`--since all`, or no `--since` when the store has no `watermarkSha`
or that commit is missing from the checkout) and `source` set to `both` (a record with `--source commits`, `--source selfheals`, or no
`source` field closes none), whose reply has no part that the scan cannot read
(such as a comment), a proposed pattern that the scan does not give
again, and whose `writtenAt` is 14 days or more before the scan, becomes `closed` with the reason "not found again by the scan of <date>".
Last, after a done scan with no `--diff` and no `--area` that reads the whole history (`--since all`, or no `--since`
when the store has no `watermarkSha` or that commit is missing from the checkout), of any source, a proposed pattern that the scan's prompt named as
known and that the scan does not give again, with a card the scan can read, also becomes `closed`, with the reason
"the newest scan did not find it again". The store
keeps a closed pattern. A later scan that gives a closed pattern again, with a card, sets it `proposed` again, and
clears `closedReason` and `closedAt`. `watermarkSha` moves forward to the newest commit scanned, but only after a scan with no
`--diff` and no `--area` that read each commit after it: `--since all`, or `--since` the `watermarkSha` or an older
commit. A scan with `--since <N>d`, or from a newer commit, or from a commit when the store has no `watermarkSha`,
leaves it. When the store cannot be written, the scan ends failed.

The snapshot gives the scans in `tests.patternScan`:
- `running`: the pattern scan that runs now, or else the queued one that was asked first. It is `null` when there is
  none.
- `latest`: the scan that ended done last, with its `patterns`, `cards`, `skipped`, `commit`, `source`,
  `promoteHarm`, `dropStale` and `clusterBatches`, or `null`. Its `selfHeals` gives `promoteHarm`, `dropStale`,
  `escalationRadar` and `clusters` of the `selfHeals` part of its dossier. It is `null` when the dossier has no such
  part or does not read.
- `status` gives the last review's `scannedCommits`, evidence windows (`total`, `reviewed` and `remaining`),
  `partialReason` and `canContinue`. During review, `running` gives these counts and `activeWindow`.
- `watermarkSha`, `lastScanId`, `lastScanAt` and `patterns`: as in the store.
- `commitsSinceWatermark`: the number of commits on main after `watermarkSha`. It is `null` when the store has no
  watermark or main does not hold it.
- `tracked`: the counts of the landed patterns (see below).

With no store, `patterns` and `tracked` are empty lists, and `latest`, `watermarkSha`, `lastScanId`, `lastScanAt`
and `commitsSinceWatermark` are `null`. When the store does not read, each key from the store (every key except
`running`, `status` and `latest`, which still come from the scan records) is `null`.

The scan gives `commitaudit.py` the ids of the dismissed patterns, and its prompt tells the model not to propose them
again. When the model proposes one again, the scan leaves out that `PATTERN` line and its cards, and names the line in
`skipped`. The review batches list all `proposed` and `filed` patterns, newest first,
each with its id, tier, target and summary. The prompt tells the model to use the same id for the same topic. After
that list, the prompt asks for a line `GONE: <id> | <reason>`, outside a card, for each known pattern that no longer
holds. The reason is cut to 200 characters. A `GONE` line that does not read, or a second one of an id, goes in
`skipped`. A `GONE` line of a pattern that is not `proposed` changes nothing. A `GONE` line inside a card is part of
the card's text, and closes nothing. When the scan's text has a block that the fence reader cannot read, such as a
comment, each `GONE` line goes in `skipped`. A separate list gives all `closed` patterns,
newest first, in the same format. The prompt tells the model to reuse their ids if a topic comes back and not to give
`GONE` for them. A
pattern of an id that the store has is written again while it is `proposed` or `closed`, with the new summary and counts. When a scan starts, each `filed` pattern whose card landed becomes `landed`, and `landedSha` is the commit
of that landing. A scan with no `--diff` also counts each `landed` pattern. The after side is the commits after
`landedSha` up to the head. The scan counts the same number of commits before `landedSha`, or fewer when the
history is shorter. `landedSha` is on neither side. When the card's `filedEvidence` keeps an area, both sides count
only the commits and lines of that area. The log is read with rename detection, so the lines of a moved file are not
new lines. On each side, `exposed` is the commits that add or remove a line of a file that the signature reads, and
`hits` is the exposed commits with a line that the signature finds. A signature does not read a file under a folder
named `fixtures`, or a test file unless its files are only test files (`test-sleep`). A pattern with a `match` and no
signature is counted with its match, which reads the files that the match test reads. When the scan ends done, `before` and `after` hold
`{hits, exposed}`, and `outcome` holds one state: `Not enough commits` (a side has under 30 exposed commits),
`No hits before or after`, `Lower after` (the share of hits after is lower) or `Not lower after`. The count of each
pattern runs in a child process that is stopped after 10 seconds. Then `before` and `after` are null, `outcome` is
`Rate not available: time limit`, and the scan goes on. A pattern whose `landedSha` is not on main is not counted. A
pattern with no `match` whose signature is `none`, or names no known signature, is not counted either: its `before`, `after` and
`outcome` are set to null. The scan also counts the self-heals on the files of the
pattern's `healIds`, for each week before `landedSha` and for as many weeks after it. `baselineHealsPerWeek` and
`afterHealsPerWeek` hold those rates. They are null for a pattern with no `healIds`. The snapshot's
`tests.patternScan.tracked` gives `{id, landedSha, before, after, outcome, estimate}` for each landed pattern that a
scan counted (`estimate` null), and for each landed pattern that has only the old rates a week (`before`, `after` and
`outcome` null, `estimate` `{baselinePerWeek, afterPerWeek}`).

`conveyor.sh pattern-scan file <id> [--cards <n>[,<n>...]] [--edit <n> <title> <body>]...` files the cards of the
pattern scan `<id>`, as `suite-plan file` files the cards of a suite plan, with the same rule, records, refusals and
`--edit`. The wave of a card is the place of its tier in the list `LINT`, `AREA-RULE`, `BRIEF-HINT`, `TEST-INVARIANT`,
`REFACTOR`, `RULE-AUDIT`, so the cheapest prevention is filed first. A dependency on a card filed in an earlier
request uses that card's issue number or card id. Each card that it
files sets the `status` of its pattern to `filed` in `patterns.json`, and `filedIssue` to the issue number, or to the
card id of a card with no GitHub issue. `filedIssues` keeps each card filed for the pattern, and the pattern becomes
`landed` when any of them lands on main (the pack's `defaultBranch`), also after the archive run moved its records
out. `filedEvidence` keeps the `signature`, `match`, `matchGlob`, `baselinePerWeek`, `healIds` and `area` of the scan
of each filed card.
When a card lands, the pattern takes the values of that card, and its counts measure that card in that area. A `landed` or `dismissed` pattern keeps its status. When the owner dismisses a
pattern, or a scan closes it, while the command files the cards before its card, that card and the cards after it are not filed (exit 1), and the cards filed before it stay filed. A scan that ends while a card is filed waits until its pattern is set `filed`, and then keeps that status. A card with no GitHub
issue is shown as Pattern scan. The command refuses (exit 2), and files nothing, when a card is for a pattern
that a scan closed, with the reason it was closed, or for a pattern already dismissed, when the command checks them after it reads the scan and plans the filing (a dismissal or a closing during the filing stops it at that card, as above), or when an edited title or text names a person, an email, a link or a handle, or holds an item that the
privacy check refuses.

`conveyor.sh pattern-scan dismiss <id> <pattern id> --why <reason>` marks a pattern of the scan `<id>` as an accepted
limit: its `status` in `patterns.json` is `dismissed`, and `dismissReason` is the reason. Later scans do not propose
it or set it back to `proposed`, and `pattern-scan file` does not file its card. The command refuses (exit 2), and sets nothing, when the reason is empty or has more than one
line, or when the scan has no such pattern. When the store cannot be written, it stops (exit 1).

**Self-heals code audits.** **SSOT Drift**, **Silent Fallbacks** and **Guard Conflicts** each check one pinned
commit. Conveyor saves findings, draft cards and skips after each wave. Stopping a later wave keeps that work.
All three scanners use the `SKIP` ledger described below. Each compares the current evidence fingerprint
with the saved one before it sends a pair to the judge.

- `conveyor.sh testaction fallback-audit [--area <path>] [--model <cli>:<model>:<effort>]` finds code that hides
  failures or missing values. Use `conveyor.sh testaction fallback-audit stop <id>` to stop the run.
- `conveyor.sh testaction guard-audit [--area <path>] [--model <cli>:<model>:<effort>]` finds guards that block
  features or contradict other guards. Use `conveyor.sh testaction guard-audit stop <id>` to stop the run.
- `conveyor.sh fallback-audit file <id>` and `conveyor.sh guard-audit file <id>` take the same options as
  `ssot-audit file` below. Use `--cards` to select cards and `--batch` to group them by area.
  If a fix relaxes a hook, sandbox, CSP, CORS or authentication rule or adds an exception, Conveyor sets
  `forceHeld` for that finding. It holds the whole selection for owner review and refuses `--queue`.
- `conveyor.sh fallback-audit dismiss <pair id> --why <reason>` and `conveyor.sh guard-audit dismiss <pair id> --why <reason>`
  record a one-line reason. Use `conveyor.sh fallback-audit restore <pair id>` or
  `conveyor.sh guard-audit restore <pair id>` to reopen the finding.

After a fix lands, check it on the default branch. A later audit that omits a finding leaves its status alone.

- `conveyor.sh fallback-audit verify [<pair id>]` looks for the finding's pair ID.
  A match gives `Still present`. A scan that finishes without errors and finds no match gives `Verified`,
  even if another fallback remains in the same symbol. A missing file or symbol gives `Could not verify`.
- `conveyor.sh guard-audit verify [<pair id>]` checks the saved inputs (the witness) against the pinned scan.
  It replays those inputs and checks current values. The guard must accept both sets for `Verified`.
  A rejection gives `Still present`. A missing or changed guard kind or an unusable witness gives `Could not verify`.

`conveyor.sh testaction ssot-audit [--area <path>] [--model <cli>:<model>:<effort>]` queues one bounded read-only SSOT
audit on the Tests seat (or `--model`). The background runner writes its PID to `<id>.json` before running
`tools/ssotaudit.py`, so the pre-scanner never holds the queue lock. It passes already handled pair ids (`Dismissed`,
`Filed` and `Landed`) via `--exclude-file`. The judge can return `SKIP: <pairId> | <reason>` for an intentional
pair. Conveyor checks the reason for private data and saves it with the evidence fingerprint in `skippedLedger`.
The scanner uses `--exclude-fingerprints` to omit that pair until its evidence changes. Set `SSOT_MAX_BATCHES`
to change the default of three waves per window. The scanner divides the remaining groups into bounded
batches under `--batches-dir`. When 0 open candidate groups remain, the run ends `done` with `modelSkipped: true` and 0
model calls. Otherwise it opens one read-only worktree at the pinned commit and runs sequential judge waves (updating
`batch` and `batches` on `<id>.json` when more than one wave runs) that classify `kind` (`Helper`, `Fact`,
`State contract`, `Wrapper`, `UI primitive`), `condition` (`Diverged`, `Bypass`, `Exact copy`) and `fix` (`CONSOLIDATE`
or `EXTRACT`, with optional `LINT-GUARD`). Before any finding enters `testactions/ssot/findings.json`, hard proof gates
check each wave against its own batch dossier, verify canonical and copy quotes byte-for-byte against pinned-commit git
blobs, reject overlapping spans, require at least one production file, run `issueform()` and `psprivate()`, deduplicate
by pair id across waves, and number accepted cards `1..M`. Truncated, stopped, failed, timed-out and `--area` runs hold
`watermarkSha`. Each completed wave saves its findings, cards and skips. Omitted findings stay `Open`, and unreviewed findings never enter card
build prompts. `conveyor.sh testaction ssot-audit stop <id>` stops an SSOT audit and refuses any other action.

After an SSOT audit ends, you can file cards from its completed waves even if a later wave failed, stopped or
ran out of time.
`conveyor.sh ssot-audit file <id> [--cards <n>[,<n>...]] [--edit <n> <title> <body>]... [--batch] [--prio P0|P1|P2|P3] [--held | --queue]` files those cards
through `spfile()` (diverged first, then bypass, then exact copy), sets the priority label with `--prio` and
starts cards or issues held or queued with `--held` or `--queue`, refuses findings that are `Dismissed`, `Filed`,
`Landed` or `Verified`, and marks each filed finding `Filed` in `testactions/ssot/findings.json`. With `--batch` and two
or more unfiled cards, `ca_filebatch()` validates every selected card through `ca_held()`, `issueform()` and
`psprivate()` first, groups findings by `labels.areaPaths`, chunks each area group by `rules.batchsize` (and splits
further on the body limit), files one combined card per chunk (taking `--prio`, else the highest priority among bundled
findings: `Diverged` -> `P1`, `Bypass` -> `P2`, `Exact copy` -> `P3`), records the shared ref on every bundled card in
`.filed` and via `ca_mark()` for every bundled `pairId`, and prints `Batch <k> (cards <n1,n2,...>): <ref or url>`.
`conveyor.sh ssot-audit dismiss <pair id> --why <reason>` sets a finding to
`Dismissed` with its one-line reason; `conveyor.sh ssot-audit restore <pair id> [--legacy]` returns a `Dismissed`
finding to `Open`. Without `--legacy`, it targets active findings only and refuses when only a displaced legacy
finding is `Dismissed`. Pass `--legacy` to restore a displaced finding in `legacyFindings`. `conveyor.sh ssot-audit verify [<pair id>]` advances landed filed findings to `Landed` and verifies each landed
finding on the default branch. A match gives `Still present`. For `Verified`, the detector must check both original
symbols in their files and find no match. A missing symbol or incomplete check gives `Could not verify`.
Without a pair id, it also retries
`Still present` and `Could not verify` findings. A `Verified` pair returns to `Open` if an audit finds it again
on a descendant of the commit that passed verification.

`conveyor.sh testaction run <test file>` times one test file now, with no card: is it slow, or was the machine busy?
It is an engine command, not a session, so it needs no Tests seat. It runs the file alone through the pack's
`test.fileCommand`, on main as it is at the ask, in a worktree of that commit (removed when the run ends), on one of the
machine's test slots: it waits for a slot as a card's test step does, and holds one slot while it runs, so cards wait
on it no more than on a second card. The run's `CONVEYOR_TEST_RERUN` list names the file alone, as a `fail` line
with no case: `test.fileCommand` runs that file and no other. A path that is not a test file of main
(a file whose own name has `.test.` or `.spec.` in it, or a file the pack's own `tests.patterns` match; a helper or
fixture in a `__tests__` folder is not one) is refused (exit 2), and nothing runs. The
command returns the action's id once the run has started, or once it is queued. Its `<id>.txt` is the command's output, written as the
command writes it and kept when the run ends. Its `<id>.json` holds `id`, `action` (run), `file`, `project`, `commit` (the commit of main at the ask, which it runs, also when it is queued), `start`,
`asked`, `end`, `state` (queued, running, done, stopped, failed or timed out), `load` (the machine's 1-minute load at the ask),
`limit` (the pack's `testTimeout`, the seconds the run may run once it has its slot, as a card's test step),
`result` (pass or fail; null until it ends, or when it did not run), `sec` (the file's clock seconds, as its runner
timed it, else the command's), `cpu` (the file's CPU seconds; null when its runner gave none), `wait` (the seconds it
waited for its slot), `pid` while it runs, and `reason` for a failed one. `conveyor.sh testaction stop <id>` ends it,
and every process it started, and frees its slot; its record says stopped.

`conveyor.sh testaction debug <test file> <case> <cli>:<model>:<effort> [...]` starts 1 to 3 root-cause debuggers of
one case of a test file of main, for example `claude:<model>:high codex:<model>:medium`. Each debugger is a test
action of its own: it takes a place of the 3 that run at once, and waits as queued when there is none. Its record is
a session's, with `action` debug, `case`, its own `cli`, `model` and `effort`, and `round`, the id of the first
debugger of the same command. Each debugger can run commands and change files in its own detached worktree
at the commit of main when you asked.

`codex` and `claude` can write only in the worktree, `/tmp` and `$TMPDIR`. Codex uses its `workspace-write` sandbox.
Claude runs commands in the Claude Code sandbox and cannot start without it. Conveyor denies Claude writes to
the main checkout's `.git` folder because the sandbox normally allows them in a linked worktree.
`antigravity` and `opencode` use the builder sandbox. It protects the main checkout and other cards but allows
writes outside the worktree and temporary folders.

Each debugger runs the case alone. The run list (`CONVEYOR_TEST_RERUN`) and `CONVEYOR_TEST_CASES`
name only that case, and `test.fileCommand` (or Conveyor's own runner when the pack sets none) runs it. Its brief asks for the root
cause with evidence, the smallest fix that keeps every check, the fault (test or engine), and 10 runs in a row after
the fix. It asks for a report of at most 80 lines with the headings Cause, Evidence, Fault, Runs and Fix, in that
order. The report is `<id>.txt`. `<id>.diff` is the diff of the worktree against that commit, kept before the
worktree is removed. When the diff cannot be written, the debugger ends `failed`, and its worktree stays. A debugger
runs for 45 minutes at most. The command refuses (exit 2) a 4th debugger, a
case the file does not have by its whole name, a path that is not a test file of main, an effort
that the CLI does not take, and a CLI that this host does not have. Then it starts nothing. It prints the id of each
debugger, one on a line. A case name in fixture text, such as a heredoc or a quoted string, is not a case of the
file. In a bats file, only a `@test` is a case. In a shell test file, a case is a `t_<name>() {` function at the left
edge, with a name of lower-case letters and digits only. When the file has a `SEL=${CONVEYOR_SHELL_TEST_CASE:-<list>}`
line, a case is a name of that list (`ALL="..."`, `cases=(...)`, or every `t_` function through `declare -F`) with a
`t_<name>() {` function at the left edge, and the name can have a `_`. A helper function, a `t_` function that the
list does not name, or a function inside another function is not a case. When the command cannot read the list, it
refuses the file and gives the line of `SEL=`. A JavaScript case name made by a template string is a case when the loops round the test can make it. When
the loop goes over a const that the file sets at its top, an array or `Object.entries()` of an object, the names
come from the rows of that const. A part of a row, such as `${p.id}`, is read when the row is an object with that
key, or the name of a const that holds such an object. That const can also be a call of a function of the file that
returns the object at once, such as `${A.name}` of `const claude = adapter('claude')`. When the file changes that
const (for example with `push()`), or the code holds a value of a loop in another place, such as an import, a name
that fits the template is refused, and the message names the line of the template.

`conveyor.sh testissue <test file> <title> <body>` is the Board's File an issue about one test file: it files the
issue through the GitHub write path, with the pack's type and its last priority, prints its address, and keeps
`{time, event: "filed", file, issue}` in `testactions/filed.jsonl`, so the file's row has the issue and its Close its
issue as done. A file main does not have, a title of more than one line, or an empty body files nothing and exits 2.
On the Tests page, **Optimize with this verdict** files an Optimize issue with it: its title starts "Optimize the test file <file>", and its body holds
the file's numbers, its hollow cases and the newest verdict of Judge this test, with its text (above, Bug cards: the new tests fail
without the fix, for the check of its card). It files a Fix failures issue the same way: its title starts "Fix the
failures of the test file <file>". The bug-card check does not apply to such a card. The file runs alone 10 times in
a row with the change, each run on a test slot. When one run fails, the card is blocked before its review, and the
reason names that run and its failing cases. The review is shown the result.

The Tests page files five more issues about one test file the same way. The bug-card check does not apply to their
cards either; each has a check of its own, and the review is shown its result:

- Fix hollow cases, "Fix the hollow cases of the test file <file>": its body names each hollow case on a line
  `- HOLLOW: <case> | <kind> | <reason>`. Before the review, a case whose name no case line of the file holds any
  more is deleted. It needs a line `COVERED-BY: <test file>: <its case> | <the deleted case>` in the build's reply,
  or in the reply of a later fix session, that names a test file the change keeps. Then the hollow check of Judge
  reads the file with the change, in one read-only session. It runs on the reviewer's seat or the review judge's
  seat, the first of them on another CLI than the builder's, and else on the reviewer's. Its answer ends with the line `HOLLOW-CHECK: done`. The card is blocked
  when a deleted case has no such line, when the answer names a hollow case (the reason names each one), or when the
  check cannot run or its answer is cut short.
- Fix the waiting, "Fix the waiting of the test file <file>": the file runs alone 3 times in a row with the change,
  each run on a test slot. Each run must pass, and its clock seconds must be at most 2 times its CPU seconds (the
  `TESTRUN sec` line of its runner). When a run does not, the card is blocked, and the reason names that run.
- Make it run, "Make the test file <file> run": a change that removes the file is blocked. After the card's Test step
  passed, the step must have passed the file or one of its cases; else the card is blocked.
- Delete it, "Delete the test file <file>": a change that keeps the file is blocked. A change that removes it is
  checked as an Optimize delete: the review names a `COVERED-BY` line for each of its cases.
- Make it run alone, "Make the test file <file> run alone", for a file `test.files` marks `wholeOnly`: the pack as
  the change leaves it (main's own when the project does not track `.conveyor/project.json`) must no longer mark the
  file `wholeOnly`. Then the file runs alone with the change, on a test slot, through `test.fileCommand`. It must
  pass, and the run must show that the command ran the file. The output must name a case of the file that passed,
  with the name in the file's text, or the runner must give the file's time. A `-- ok` line does not show this. A time
  from Record CPU time shows it only when the change keeps the `test.fileCommand` of main. A change that removes the file runs the test
  files it adds or changes in its place. The card is blocked when the mark stays, when the pack sets no
  `test.fileCommand`, or when the run fails or does not run the file.

The checks of Fix hollow cases, Fix the waiting, Delete it and Make it run alone run again before each later review when a fix or rebase
session changed the card. When a check no longer holds, the card is blocked with its reason.

The snapshot's `testActions` holds `seat` (the Tests seat, or null), `limit` and `actions`: the records of the 20
newest actions, running and kept, of each file's newest older judge with a verdict, and of each debugger of a debug
run that one of these is part of or that is one of a file's 5 newest debug runs, newest first; the other records stay
in the state folder. The full `snapshot` command includes `text`, the last 16,000 characters of `<id>.txt`
(null when there is none), and `textCut`, true when that leaves the start out. The Tests part gives
`hasText` instead. Select **Show output** on the Board to read the log.

## Mutation checks

A mutation check asks: does a test file fail when the code it tests is wrong? It makes small changes (mutants) to
the source files the test file covers, runs the test file on each one, and records which mutants the test file
caught. You choose the files to check.

`conveyor.sh mutate <test file>` checks one test file of main now. A path that is not a test file of main (a file
whose own name has `.test.` or `.spec.` in it, or a file the pack's own `tests.patterns` match) is refused (exit 2), and so is a second check while one runs. One
check:

- It finds the source files the test file covers: the files it imports (JavaScript or TypeScript: `from`, `import`
  or `require` of a path that starts with `./` or `../`) or sources (shell: `. <path>` or `source <path>`). When it
  finds none, it takes the files whose name is the test file's name up to `.test.` or `.spec.`. A test file is never
  a source.
- It makes up to 20 mutants, one line each, chosen at random with a seed that it records. The kinds are `flip` (a
  comparison flipped: `<` and `>=`, `>` and `<=`, `==` and `!=`, `===` and `!==`, `-lt` and `-ge`, `-gt` and `-le`,
  `-eq` and `-ne`), `negate` (an `if` condition negated), `number` (a number constant made one more), `andor` (`&&`
  and `||` swapped) and `delete` (a call statement deleted). The rules are plain text rules for shell, JavaScript and
  TypeScript, with no parser and no added dependency. A source of another kind is recorded as not mutated.
- It runs in a copy of main's commit (a worktree under the cards folder, removed when the check stops or ends). It
  first runs the test file with no mutant. A test file that fails then says nothing about its mutants, so the check
  ends failed. Then, for each mutant, it changes that one line, runs the test file alone through the pack's
  `test.fileCommand` on a test slot, and puts the line back from `HEAD`. No other test file runs with it, so only that
  file can catch the mutant. If putting the mutated source back from `HEAD` fails, the check ends at once and runs no
  later mutant on the changed source.
- Each mutant run ends as `killed`, `survived`, `noresult` or `stopped` (when another card's test run interrupts a
  check). A mutant counts as `killed` only on a completed non-zero run where `testfails()` reports a non-empty named
  failed test case in the target test file. An exit `0` completed run counts as `survived`. Every other non-zero or
  incomplete run counts as `noresult`. That includes a file-level failure with no named case (such as a syntax or import
  error), a failure reported only under another test file, exit `124`, `126` or `127`, a signal exit (over `128`), a
  `TESTRUN cannotrun` log line, a timeout, and missing output or log evidence. `noresult` mutants stay out of the score
  denominator, and a file whose mutants all give `noresult` gets a `null` score and passes.

A mutant starts only when no card of the project is in its build or test step and no test run on the
machine asks for a test slot or holds one. When a card of any project goes into its test step, which asks for a
test slot, the mutant that runs is stopped at once, with every process it started, and its slot is free for the
card. Ask for the file again to resume at the next mutant on the same commit.

`conveyor.sh mutate ask <test file>...` queues the files you request on the Board. Each file waits for builds,
tests and requests for test slots to finish before its check starts in the background.
Conveyor checks one file at a time. If any file is not a test file on main, it refuses the whole request.

Each check keeps its record in `testactions/mutations/<id>.json` of the state folder: `id`, `action` (mutate),
`file`, `project`, `at` (its start), `sha` (the commit of main it checks),
`seed`, `state` (running, stopped, done or
failed), `reason` (why it stopped or failed), `base` (the run with no mutant: pass or fail; null before it), `next`
(the next mutant to run), `mutants` (each `{source, line, kind, before, after}`), `tried`, `killed`, `survived` (each
mutant that survived, as `{source, line, kind, before, after}`), `noresult`, `notMutated` (the sources of a kind the
rules do not read), `blobs` (the test file's and its sources' blobs at `sha`), `runs` (the count of starts and resumes), `pid` while it runs, and `end`. The
snapshot's tests part, and so the Board's, carries each file's newest check as `mutation`, its place in the asked
list (`testactions/mutations/asked`, 1 first) as `mutationPlace`, and, for each landed Optimize issue of the file, the
newest check that ended done before it landed and after (`mutantsBefore`, `mutantsAfter`: `{at, killed, of}`).

## Same-file cards

Cards that share a file are reviewed in parallel; they line up only to land. After its review, before it lands, a card
claims the files its change names, documentation files (`README.md` and any other `*.md`) left out: a documentation
file never makes one card wait for another, whatever their edits to it. Two cards that share a file overlap only when
their changes do not apply together: a card whose change merges three-way (`git apply --3way`), with no conflict left,
onto main with the other card's change already merged there does not wait on it, so changes to different parts of one
file land in turn without waiting, each on main as the one before left it. If either change conflicts with main
on its own, Conveyor checks the pair on the commit the waiting card started from. Two cards that change the same lines
of a file still wait, one behind the other. A card waits while a card it overlaps holds one of those files, then goes
on from main as it is then. A ready card lands first: a card whose review gave a GO and whose tests passed on main does
not wait for a card it overlaps that is still in its tests or its fix, even one picked before it. When both are
ready, the card that became ready first lands first. The card that was passed is then put on main with the landed
change, as below: it is reviewed again only when a session had to fit it, and its tests run again only when its change
is not the one that passed. While a card in `order` holds the files, a card outside the list waits for it.
Its change is put on main with a plain apply, or, where that fails, with a three-way
merge: when either leaves no conflict it goes on to its tests and lands with no rebuild session and no second review
(the merged change's own added and removed lines are what was reviewed and tested; only the lines around them moved).
A merge counts only when it leaves those same lines: a change main holds already merges to nothing and does not.
A test file is merged as any other file is. The merge uses only the merge rules in your repository's `.gitattributes`
(a `merge=union` line there still keeps both sides of that file), and Conveyor adds no rule of its own. Two cards that
change one test file at different places merge with no conflict. Two cards that add a case at the same place in one
test file conflict, and the second card goes to the conflict path below.
When the merge leaves a conflict and the judge is on in the control record, the fast resolver tries first: one judge
call (the judge seat, no tools) gets only the conflicts, each with its base and a few lines around it, and answers with
the merged text of each. It counts when no conflict marker is left, only lines inside the conflicts changed and a change
is left. Conveyor checks that the merged files parse. If only Markdown files conflicted and the rest of the
change stayed the same, a test pass stands even through another review. Otherwise the card runs its tests
before it lands. The merge needs another review if a merged file is in the pack's `pipelineFiles`, matches
`review.trustPaths` or is a guard hook or its settings (`conveyor/guards/`, `.claude/hooks/`, `hooks/`, `conveyor/card-settings.json`,
`conveyor/guard-*.sh`, `conveyor/opencode/screen.mjs`), or if the answer changes more than 10 lines of the conflicts.
Then the card goes back for one more review before it lands, and that review and its judge see the merged conflicts as
a diff. A stop for the owner's yes to a lint policy change comes after that review. When tests run again, only
the tests of the merged files lose their pass. A test
that reads only files that main changed with no conflict keeps its pass. When the merge is in doubt, or a fix session
then changes a file that the fast resolver did not merge, the tests run as before. When the answer does not count, or the call fails, the session below fits the card, as before.
Only when the merge leaves a conflict that the fast resolver does not fit (an earlier landing changed the same lines,
of a documentation file too), or does not leave the card's change, does one session bring it onto main.
Conveyor reviews the rebuilt change again. One exception applies when only Markdown files (`*.md`) conflicted,
the rest of the patch stayed the same and the merge is free of doubt. Then a test pass can stand. The previous
review can stand only if the Markdown files also match both main and the reviewed change.
Then the landing gate (lint, persisted-contract and push checks) and its product checks run on the
new change before it lands, after the check that each merged file parses (below). The push checks run once there. Landing is one card at a time (below).

After any merge at landing (a clean three-way merge, the fast resolver's merge, the session that brings a card onto main, or the
landing's rebuild or port), every file the merge changed is checked to parse before any check or test runs: git can
call a merge clean that keeps two edits of one line, and a file no selected test loads would land broken. `*.js` and
`*.mjs` are checked with `node --check`, `*.sh` with `bash -n`, `*.json` with `jq empty` and `*.py` with
`python3 -m py_compile`, in every project. The pack's `land.parse` adds more, a glob to a command run in the worktree
with the file's path added after it (`"land": {"parse": {"*.rb": "ruby -c"}}`); a glob there
that is one of these replaces its command (`"*.js": "true"` turns the `.js` check off). A file that fails sends the
card to one fix session, given each such file and its error, and nothing lands; still failing after it, the card
blocks.

Every card lands alone: one card at a time lands, with its own commit on main and its own landed line.
A card is ready once its review gave a GO and its own product checks and changed tests passed. A Markdown conflict
keeps the card's place in line. At landing, Conveyor tries the fast resolver once for a Markdown conflict.
If it cannot resolve the conflict, a second conflict occurs or a code file conflicts, Conveyor starts the rebuild.
A card that the owner ordered to land with `retry --land` has no such rebuild and no limit on conflicts. At each
conflict that the resolver does not merge, a session brings the change onto main, and Conveyor reviews the merge again.
A card that waits on another card's files runs no lint, checks or tests while it waits. If it needs a pass, it runs its Test
step once, at its turn, on main as it is then. A card with a GO on its current change can take the turn of a
card that gave way and has no GO on its current change. This applies even if only the card that gave way is in
`order`. If both issues are in the list, the earlier one goes first. A card that gave way to wait for a red main
keeps its place.

When a card starts its
Test step (`orderfix()`, `lib/claim.sh`), the order of the cards that wait on its files is fixed: the claim of each one
names the card it lands after (`after`), and it waits on that card while that card has a live claim and has not given
way, whatever card goes first by the rules below. A ready card is the one exception (a ready card lands first): a
waiting card whose tests passed on the change it holds, before the tests of that card passed, gets no place in the
order, and goes past that card at its next claim. A card whose tests pass after it got its place goes past that card
too. Two ready cards with no shared file land one after the other. The pack
setting `landBatch` is no longer used: a pack that still has it loads with no error and lands each card alone, and
`conveyor.sh doctor` prints `note: landBatch is no longer used` until you take it out of the pack.

The turn goes to a card that is ready to land. A card that holds its files and has to be brought onto main, reviewed,
fixed or tested again first gives way for that time: it holds nothing, the cards behind it that are ready land
meanwhile, and it claims again once it is ready (its review and tests passed and its change applies to main), after
the cards that were waiting for its files when it gave way. On the belt, the Board shows it as "Waiting behind #N", N
being the card that took its turn, or that card's name when it has no issue; hover over it to see if the card fits its
change onto main or fixes its failed tests while it waits. Its live record names that card too (gaveWay).
After 3 turns with another card waiting or taking the turn, a card keeps its next turn. It always releases its
files while it waits for main or the machine. Those waits do not count toward the limit.

When main moves, Conveyor fits and lands a passed change under one claim lock. The same added and removed
lines keep their passes for lint, product checks, `test.checkCommand` and tests. A clean three-way merge and
each card that leaves its checks to the batch must pass the parse check. The `landed` line names the base
of the pass in `passedOn` when it differs from the
parent of the commit. A split part must first pass the hidden tests it owes. A card under `CONVEYOR_PUSH_GATE`
keeps its pass and the hook still runs at push. A change a session had to rework to fit is reviewed and tested
again. A change confined to the Markdown files that conflicted can keep its test pass. A card
whose test files were merged keeping both sides is tested again. If the change no longer applies to main, it is fitted onto main as before.
Two changes that each passed alone can fail together. The card's tests do not run again to find this. The failure shows
on main, as main red, and the main-red fix card fixes it.

A card whose issue is in the control record's `order` list does not wait for a card that is not in the list: it claims
the files and goes on to land while that card holds them. The card it went past waits for it at its own next claim
(before it lands), and is brought onto main and reviewed again if main moved under it, even
when its change still applies there. An ordered card waits for another ordered card that still holds the files.
Among waiting cards with no holder, an ordered card goes first, the earlier in
`order` first; otherwise the older pick goes first, except that a card whose change applies to main goes before an older
waiting card whose change does not and that is not earlier in `order`. When the changes of two waiting cards both no
longer apply to main, the older pick goes first, and the other card waits for it.

## Declined findings

A review finding that is not built is one line of `declined.jsonl` in the state folder: `id`, `time`, `card`,
`issue`, `finding`, `by` (who declined it: `code`, `judge` or `owner`), `why`, `kind` and `repo`. `kind` is the kind
of the reason: `claim wrong`, `cannot happen`, `fixed`, `rare case`, `not this change` or `other`. A line has no
`kind` when its reason has none. A finding declined again for the same card is the line it already has. With
another kind, or with no kind after one, that line takes the new `kind`, `why` and `by`, keeps its `id`, `time`,
`built` and `dismissed`, and gets two more fields: `ruled`, the time of the new ruling, and `was`, the rulings it
replaced (`time`, `by`, `why` and `kind`), oldest first. The owner
declines one by hand with `conveyor.sh declined add <card> <issue> owner <why> <finding> [<kind>]`.

The Board's Declined panel lists the lines of every project that are not dismissed, not built and at most 7 days old,
newest first, each with its reason. The list and count omit introductory lines with no priority, file or line
number when the reason says they are no finding. "Show every line (n)" includes them and the lines marked
"Dismissed", "Built" or "Expired". A review's declined count opens the panel
on that card's lines alone, dismissed ones too, tagged the same, with a "Show all cards" button. A line with 2 days
or less before it leaves the panel says when ("Expires in 1 d 4 h"). "Build this finding (costs a build)", confirmed by a second click
(`conveyor.sh declined build <id>`), files the finding as an ordinary issue that names it, with no follow-up label, so it
is picked as any new issue is; the line keeps the issue's number (`built`), and a second ask files nothing.
Use "Dismiss" on one finding or "Dismiss n" in the bottom bar for the lines you select. The toolbar has
"Dismiss all shown (n)" and "Dismiss all (n)" (every line the panel counts, shown or not).
Click twice to confirm (`conveyor.sh declined dismiss
[--by <who>] <id>...`). Each line leaves the panel, keeps who dismissed it and when (`dismissed`) and stays in the
list, so the reviewer is still told not to raise it when its kind allows that (below).

Fifteen checks hold on every review of a change (`REVIEWT`, `lib/prompts.sh`):

- If a card implements an item under `## Out of scope`, the reviewer reports a P1 and quotes the bullet and the diff line.
  Reviewers also flag clearly unrequested behavior or material changes to an external contract when the diff contradicts
  the issue. Necessary tests, helpers and sibling fixes are exempt.
- Each test the change adds names the bug it would catch.
- A test that only finds text in a source file, where the behavior could be run, is a finding. One whose one-line
  comment says no behavior can be run, such as a stylesheet rule in a test with no layout, is not.
- An existing test that the change deletes, skips or weakens so that a bug passes is a finding. A test that the change
  deletes or updates because the change removes or redesigns the behavior it protected, or because the issue asks for
  that test to change or go, is not.
- A change that writes its own copy of a helper, parser, formatter or fact the project already has is a P1 `harm`
  finding (a style-only copy is a P2 `harm` finding) that names the canonical file and line and proves it serves the
  same contract. A thin wrapper that delegates to the canonical implementation is valid. Reviewers search the repo for
  existing equivalents before approving new helpers, and leaving a duplicate behind after a fix still fails this check.
- Fallbacks that hide a failure are P1 findings. The reviewer names the failure and the input that causes it.
  If the issue asks for a substitute and the change tells the user when it uses one, the reviewer accepts it.
- A change that makes a file fit its size limit by joined lines or cut comments breaks the card rule on file size.
- Unrequested placeholder UI is a P1 finding.
- A smaller change that fully solves the issue is a finding.
- An `Assumed:` line in the builder's reply that the issue does not support is a finding.
- A change to some values of a fixed set (a status, an enum, a flag) where an unchanged value now gets a wrong result
  is a finding.
- An id or handle used again after a call that can make it invalid is a finding.
- Code the change deletes or replaces that kept a rule, with no new code that keeps it and no issue line that drops
  it, is a finding.
- A sibling place that does the same job and does not use the new helper or rule the change adds, with no test that
  shows the gap, is a finding.
- A test whose assertion passes on the fallback value, checks only a mock, or tests a migration only on a fresh
  schema is a finding.

When the staged change touches a trust boundary, the review also gets a security checklist (`SECURITYCHECK`,
`lib/trust.sh`) after these checks. The change touches a trust boundary when a changed file matches a glob of the
pack's `review.trustPaths`, or when an added line holds one of the fixed strings of `TRUSTRE`, in any case: a shell
call (`eval `, `exec(`, `child_process`, `subprocess`, `os.system`, `shell=True`, `Popen(`, `sh -c`, `bash -c`), a
fetch (`curl `, `fetch(`), a file read or write (`open(`, `readFile`, `writeFile`), a secret or a right (`password`,
`secret`, `token`, `auth`, `permission`), a query (`SELECT `, `INSERT `, `UPDATE `, `DELETE FROM`) or page markup
(`innerHTML`, `dangerouslySetInnerHTML`). `token` counts only when no letter, digit or `_` follows it: `auth_token`
counts, `tokens` and `input_tokens` do not. The scan of added lines skips a line that is all comment (it starts with
`#`, or with `//`, `/*`, `/**` or `*` and then a space or the line's end), a doc (`*.md`, a `docs/` folder) and a test
file (`*.test.*`, `*_test.*`, `test_*.py`, a `tests/` or `__tests__/` folder). A shell case branch such as `*) curl`
is still read. A glob of `review.trustPaths` still matches every changed file. The checklist asks the reviewer to trace untrusted input to where it is
used, to check who may act, to find a check that fails open and to find a secret in code, a log or a fixture. Each
such finding names a concrete attack path. A problem with no attack path is an `UNPROVEN:` line. Other reviews do
not change, and no extra review session runs. The review's line in the card's record has `"trust": true` when its
review got the checklist.

The reviewer traces each changed branch in the diff before it reads what the issue says the change does. The review
is shown the `Assumed:` lines of the card's last build or fix reply that has any, under their own heading, beside the
diff. Each later session is shown these lines too. The reply of a fix of review findings with none withdraws them all.
The judge gets the same lines that the review gets beside the diff: the card's commit trailers, its `Done when` lines,
its `Cause:` and `Assumed:` lines, the quoted `## Reuse` excerpt from the pre-edit plan when present, the proof of a bug or speed card's tests, and the advisory test-edits summary when present.

Every review of a change, and the review of a fix alone, gets a short writing rule in its prompt: plain English,
short sentences with one idea in each, active voice, the same word for the same thing, no filler and no hedging. The
rule keeps the form of each line, `[P1] file:line what. Proof: ...` for a finding, and the names of files, commands,
settings and functions. The prompt does not name `rules/ste80.md`, and a review with no shell gets no copy of it.

Every review of a change is told what not to raise, under "Do not raise these" after the card brief: the project's
stated limits (the section of the checkout's `README.md` headed `## Accepted limits`, its first 4000 characters) and
up to 20 declined findings on staged files. Conveyor looks for matches in the last 2,000 lines of the declined list.
Each match comes with the first 200 characters of its reason. When a review lists findings declined on this card
separately, Conveyor leaves them out of this list.
Conveyor leaves out findings the owner has asked to build. Only a line
whose `kind` is `claim wrong`, `cannot happen` or `fixed` is on this list. A line of another kind, or with no kind, is
not, and a finding raised again from it is judged again. When the change gives a concrete wrong output that a line
of this list would hide, the reviewer still reports it, as a finding of its level written
`[P0|P1|P2|P3] LIMIT CONFLICT: <the listed line> | <the input> -> <the wrong output>`. The judge rules on that line as on any
finding: accepted, it is a finding of the card's change; declined, it goes to the declined list with the kind
`claim wrong`. A project with neither is told nothing. The check of an ALREADY-DONE claim is not a review of a change and is not told.

## Status

`conveyor.sh status [--json]` reads local state and prints a standalone summary with no Foreman session, no model calls, no `gh` calls, and no background snapshot build. It reads the newer of `snapshot.live.json` and `snapshot.json` in the state folder. If neither exists, it builds the snapshot locally with cached GitHub data only. It then overlays the live control record, cached weekly and five-hour usage readings, loop state, guard hold message, engine version and commit, and machine pause state from `host.json`.

- While card summaries rebuild, `status` reads the original records without printing a progress message.
- Text mode prints the repo, loop state (with `pauseUntil` and guard hold text when set), engine version and commit, cap usage (`N/M`), cached usage guard percentages, queue counts (`ready`, `waiting`, `held`), unpushed landed commits, cached remote CI status when configured or disabled, active belt cards, and Needs you items with one-line reasons.
- `--json` prints one JSON object with `repo`, `time`, `snapshotAt`, `snapshotAge`, `recordsNewer`, `controlNewer`, `loop`, `engine`, `cap`, `belt`, `queue`, `unpushedCount`, `remoteCi`, `needsYou`, and `guard`.
  If Conveyor cannot read the push records, status shows `unpushed: unknown` and `unpushedCount` is `null`.

## The snapshot

Use `conveyor.sh snapshot --live` for the Board's live record. Add `--fresh` to build it now.
Conveyor updates the card, step, test and hourly totals in the SQLite database `state.db`
as the records change. The live record reads this week's totals and the previous week's totals
from that database. The Board asks for details when you open a list or read the history.
When you start `watch` or finish an archive run, Conveyor removes old snapshot copies and
row files if no reader holds them.
If you delete the database, Conveyor rebuilds it from the records and monthly archives. If an older
archive omitted issue checks from `archive/ended.jsonl`, Conveyor reads them from the monthly
archives and saves them in the database.
For the queue, Conveyor also checks the index of `archive/ended.jsonl` for older cards and
the entry IDs on their `picked` lines. The `issue` line tells the Board that Conveyor checked the
issue after the push. If Done-when items kept the issue open, the Board counts it as held.
Finished cards stay in `testactions/cards.json` but leave
the queue. Cards given back for another try stay in the queue.
A live read leaves the history file alone. When the live
record shows a change to the ledger, the next `conveyor.sh history` updates the file.
The live record gives the test counts, Card Spine,
last suite run, Self-heals counts and the ids of open self-heals (`selfheals.openIds`).
`partRevs` tells you when to ask for either list again.
Use `conveyor.sh snapshot --part tests` or `conveyor.sh snapshot --part heals` to read one list.
On the Tests page, open an action or a failure to read its output. The full command includes both lists.

`conveyor.sh snapshot` prints one JSON record of everything the Board's live views show: what needs you, the belt,
the queue and the open issues, health, the day's and the week's totals of cost and metrics, and the newest of the
history. Each item in `needsYou` has a `triage` record. It gives the cause, a step to take and other choices.
For a question, `ruling` shows a past answer that shares words with it. Check the answer before you use it.
`guardrail` says why a step needs you. A step with `safe: false` needs your review. `alwaysRule` names a standing
rule you can turn on. The snapshot takes no step for you.

`autopilot` shows whether auto is on, its scope, the count of decisions and standing acts today, the standing
rules and reserved words from the pack, and up to 20 recent rulings, newest first.

`metrics.rates` gives cards and dollars for each running hour: an hour in which a card landed or a model step
or a test ran. A card that only waits does not make an hour running, and nor does a test's wait for a test slot. `metrics.rates` covers the last 24 hours, the last
7 days and the period before each, and a 7-day map by hour. `metrics.projection` gives the hours until the queue is
empty and the day's dollars at midnight at the rates of the last 24 hours. It is null when its rate is null.
`reviewStops` counts why the last 50 cards that ended their reviews ended them, from the `stop` of each card's last
`review` or `loopend` line: `go`, `newP2`, `maxReviews`, `repeat`, and `other` for `rebased`, `test-fix`, `lint-fix` and `land`. In the
totals, each model in `perLanded.byModel` names the steps it ran. The Board's live feed reads it again with every change, and /pulse reads it too, so it is kept small: each
list that grows with every card that lands holds only its newest 20 entries (`landed`, `metrics.cards`, `cost.cards`,
`cost.unpriced` and `declinedRest`; `landedCount` is how many landed today, which Projects and Foremen shows for each
project, and `landedUsd` their cost), `branches` its newest 20 landed Fast-lane branches, and `pushedCards` its newest 100
pushes. Past those 20, `landed` also keeps a card still on the belt (its push or the close of its issue not done), and
`branches` the landing of each lane's change while the lane is left as it was, so the Board still says it landed.
Past those 100, `pushedCards` also keeps each card in the open landing pull request, however old its push, so /pulse
draws every card that the pull request's head line counts.
With those cuts in place, the capped lists do not grow as more cards land. Outside those cuts, a snapshot grows with
the short rows of today's landed cards (`landedBrief`), the cards open or blocked, the open issues, and any landed cards held in `pushedCards` for an open landing pull request
past the 100-entry cut until that pull request merges or closes.

`conveyor.sh snapshot` prints the current snapshot. Its first three fields are `snapshotAt`, when that snapshot
was made, `snapshotAge`, its age in seconds, and `recordsNewer`. `recordsNewer` is true when the card records changed
after the snapshot was made, so its belt can leave out a card that started since. The Foreman does not call such a
snapshot idle. When the card records or `loop.json` changed after the snapshot was made, a fourth field, `recordsNow`,
gives what the card records and `loop.json` say now: `blocked`, each card the records hold blocked now, `waiting`,
each card that waits for your yes now, and `building` and `waitingCount`, the running loop's last count.
When this machine has no `loop.json`, the loop does not run here, and `recordsNow` has no `building` or
`waitingCount`. With `recordsNow` comes `recordsReadAt`, the time the records were read, in seconds since 1970 UTC.
`conveyor.sh foreman status` takes its building count from `recordsNow` when the snapshot
has it. When `recordsNewer` is true, `conveyor.sh foreman status`, and the Board's Needs you and On the belt, say "as
of <time>, the belt has changed since" and take their blocked and waiting cards from `recordsNow`, and the Board takes
its building count from it too. In List view, On the belt groups the landings that wait for a push in one
push row per project. A card whose issue still needs to close keeps its own row. A card that blocks or
closes leaves the belt. These changes show before the next
snapshot finishes. The Landed list, costs and test times wait for that snapshot.
When only `loop.json` changed, the Board shows the building count of the snapshot.
When no loop runs, the Board counts no card building. The snapshot's `health.loop` tells you if the loop runs at the
time it is printed: it is true while the process that `loop.json` names runs. So a loop that starts or stops shows in
/pulse and on the Board before the next snapshot is made. `health.commit` then names the commit that loop runs on. When a
record line, the control record, a card's answer, the pack, the test map or the release run's record changes,
one reader builds a new snapshot and puts it in place whole. Other readers get the last snapshot at once.
While the live feed builds a snapshot, it can still show new card steps and a pause at once.
After each build, even one that fails, Conveyor waits three times the build time, at least 5 seconds, so that the
build and the wait together take at most 200 seconds. The live feed asks for one more build if an input changed during the build or the wait.
When a new snapshot appears, the feed reads it. A live record or a new issue read time alone does not start
another build. When the snapshot is over 30 seconds old, Conveyor checks the issue lists and other card files.
While no card runs and nothing changes, it can keep the snapshot for up to 15 minutes after the last build.
It dates the last one again, and `snapshotAt` and
`snapshotAge` then count from that time. `conveyor.sh snapshot --fresh` makes a new snapshot now,
prints it and keeps it. When a snapshot is already being made, it waits until that one is done. Then the calls that
waited make one new snapshot between them, and each prints it. A project with no snapshot yet gets its first one that way.
A call without `--fresh` that waits for a snapshot that is being made prints that snapshot and does not make one of its own. The Board's Health panel and
/pulse show the age of a snapshot that is more than a minute old. When a new snapshot cannot be made, the last one
gets `snapshotFailed`: `since`, the time of that last snapshot, and `error`, the first line of the error. The Board's
Health panel and `conveyor.sh foreman status` then say "the snapshot could not be made since <time>: <error>". When
the live feed stops a snapshot at its time limit, it removes the files of that snapshot, and the error is
`timed out after <n> s`. The next snapshot that is made has no `snapshotFailed`.

The snapshot keeps those lists in `history.json` and the older declined findings in a separate file beside it.
`conveyor.sh history` prints the lists together. The live record uses a key for the current ledger
as `historySum` until the full snapshot has a checksum for it. The full snapshot's `historySum` is a checksum of the lists.
For the older declined findings it uses the file's version. It leaves out the wait and run times of the
Metrics cards, the origin totals and the day. The wait and run times
grow with the clock while a card is blocked or open. So `historySum` changes when an entry changes, but not when only the clock moves. The Board does not read it with the live feed: its Metrics, Cost and Declined panels ask the page
server for it (`GET /history`) at most once a minute while one of them is shown and not collapsed, and show the older
entries from it beside the live ones. The page server reads the history from the host again only when the ledger
changed: when a project's `historySum` or day changes. A dismiss or an issue filed from the Board makes the next ask
read it again too, with or without the live feed. Without the live feed, the page server keeps its copy for a minute. When the history did not change, the page server answers "not modified" and the panels stay as they
are. When it changed since a copy the page server sent lately (one of its last 3), the page gets only what changed
and adds it to the copy it has. The Foreman's watcher asks for it when an issue it awaits is in neither `pushedCards` nor
`metrics.cards` of the snapshot, so a push past the cut still wakes it.
The snapshot's `landedBrief` has a short row for every card that landed today, with no limit. `conveyor.sh history landed
<card>[,<card>...]` prints the whole rows of 1 to 20 of them. Landed Today asks the page server for them (`GET /landed`)
when you scroll to rows that are not in `landed`.
The snapshot's tests part keeps the newest 5 runs and test edits of each test file. `conveyor.sh history test <file>`
prints the older ones of one file. The Board's Tests page asks the page server for them (`GET /older`) when you open
the Timeline of that file. `conveyor.sh history debug <round>` prints one debug run (the debuggers that one
`testaction debug` started, by the id of the first): the commit of the run, main now, the commits of main since that
commit, and the whole report and diff of each debugger, with each `path:line` of its report's Evidence part marked
`same` (the line has the same text on main now), `changed`, or null (the commit has no such line). The Tests page asks
the page server for it (`GET /debug`) when it shows that run.
`conveyor.sh history reviews <card>` prints each review of one card in order: its round, time and verdict, its
findings, its answers on the findings that fix rounds had to fix, and why the fix loop stopped on it. It also prints
`bookSec`: the seconds of the review step outside the reviewer and judge calls, or null on an older review line. Each finding has
the judge's sort (`accepted`, `declined`, `outside` or `selfheals`), effect and reason. A review that reuses an
earlier review of the card gets the findings of that earlier review's judge. When no judge read the review, the
findings are the review's `[P<n>]` lines, with no sort. It reads a card that the archive run moved to the archive too.
The page server gives the same to a logged-in
page at `GET /reviews`.
`conveyor.sh history diff <card>` prints one card's unified diff as compact JSON: `card`, `source`, `files`
(`path`, `added`, `removed`), `diff`, `truncated`, `totalBytes` and `patchSha`. It checks the card ID against `CARDIDRE` and
runs read-only. It resolves the patch in this order: the live worktree under `$CARDS/<card>` (`git diff HEAD` plus
an untracked file summary when dirty, else `git diff <base>..HEAD` when ahead of its base), a regular non-symlink
kept patch at `$ST/kept/<card>/<card>.patch`, then the card's last `landed` commit `.sha` in `$MAIN` with
`git show --format= --patch <sha>`. It refuses a symlink kept patch. When the card has no worktree diff or kept patch and its card records cannot be read, it fails with an error on stderr instead of printing `source` `none`. When the records read cleanly and no source exists (or the landed commit is missing from `$MAIN`), `source` is `none`.
It cuts a diff over 256 KiB (UTF-8) at a line boundary, sets `truncated` to `true`, and keeps the full raw byte size in `totalBytes`.
`patchSha` is the Git blob digest of the complete patch before truncation, or an empty string when `source` is `none`.
`conveyor.sh history excerpts <card>` prints the lines that the findings of the card's reviews cite (`excerpts`), and
the card's steps (`steps`): the start of each step, its time and its `reloadSec`. `reloadSec` is the seconds that the
card used at that start to reload new Conveyor code, also when the new code did not load and the card kept its old
code. It is 0 when there was no reload: no new commit, or a new commit that changes no engine file. It is null when the
start record does not have it. The command also prints this for a card whose records went to the archive.
`conveyor.sh history misses <card>` prints the `misses` field of each Claude step of one card: the requests that wrote
the prompt to the cache again, by cause (`prefix`, `tool`, `wait`). Each cause has its count (`n`), the tokens written
again (`tokens`) and their cost in dollars (`usd`). Steps of a card that `retry` gave back are included, and so is
a step that failed and blocked the card. `conveyor.sh history misses` with no card prints the sum for each cause over
the steps of the last 7 days, and the number of cards (`cards`). The cost is the cache write price of the model that
ran the step, from the built-in prices and your `prices`, at the 5-minute or the 1-hour price when all of the
step's cache writes are of that one cache time. A cause with no tokens costs 0. A cause with tokens gets `usd` null
when the step wrote at both cache times, when its model has no price, when more than one model ran the step or when
its misses come from tries on more than one model (`missModels`, for example after `control model` between two tries).
A sum for a cause is null when one of its costs is null.

Each card start and each push adds one line to `dispatch.jsonl` in the state folder. The line names the
`card`, the `action` (`start` or `push`) and the `kind` of event. For example, `end` means a card ended,
`land` means a card freed its slot to land, and `landed` means a landing was ready to push.

The three times are in microseconds since the Unix epoch. `event` gives the time of the event, `choice` the
time Conveyor chose the card or push, and `started` the time the card started or the push took the lock.
For a push that carries several landings, the line names the last landing the loop chose. The landing record
gives its time to the second. `time` gives the start in UTC for the archive.

For a start, `seconds` shows how long the loop took to open the turn, process cards that ended and check
which cards can start. It also shows the time to read queued entries, check the records, holds and guards,
check queued retries, prepare the request, get the server answer, take the lock, record the choice and
finish the pick. Each time includes retries of that part.

`conveyor.sh history turns --last <n>` shows the last `<n>` starts and pushes in the live log, or the last 100
without `--last`. Each row gives the seconds from the event to the choice, from the choice to the start
and for the whole wait. The Board's System tab and `conveyor.sh doctor` show the last start wait
and the last push wait in seconds when the live log has them. Each also shows the 95th percentile for
the last 100 starts and the last 100 pushes, or all available waits if fewer. The target for each is
under one second.

## One card's state

`conveyor.sh diag <card id | issue> [--full]` prints the state of one card in one call, and changes no file. With an
issue number, its first line `cards:` lists the cards of that issue, oldest first, and the rest is about the newest
card. The parts are `card:` (id, issue, state, base commit, seconds and cost), `steps:` (one line for each record
line but the start lines), `live:` (while the worktree is there: the live record, or a warning that it could not be read and the running step is
unknown when it cannot be read or parsed; then the process, the context of the last session and the change, 10 lines
at most), `review:` (the last review's verdict and counts, and the Done-when
items that the builder says are met and that the review holds) and `failure:` (when the card blocked or its last step
failed: the reason, the kept folder and its files, and the last 15 lines of the newest error or test log). The output
is 2,500 characters at most: the log lines go first, then the older steps, and a last line says how many lines were
left out. `--full` prints all of it. A missing or wrong argument exits 2, and a card or an issue with no record exits
1. The Foreman runs it with `foreman.sh ask <project> diag <card id | issue>`.

## Belt 3D

The Board's 3D View tab (`?tab=belt3d` opens it) shows a factory floor with one belt lane for each card
on the belt, with six pads (Build, Review, Fix, Test, Land, Push), each colored by what happened at that step, and the
card's crate on the step it is in. Each lane has the card's number and title at its left (a long name or title ends in
"…" before the Build step) and its live status at its right. **Test: getting ready** shows no count or time.
While tests run, the lane shows how many have run, with a bar. Other steps show the time in the step. While a card is in Test and
runs one test file, its lane names the file by its short name: hover over the card or click it to see the full path. Stuck cards (blocked, or
waiting for your yes) are in red lanes below, with the reason. Four bays along the bottom hold the queued issues, those
waiting on another card (and on which), the held ones and the cards that just landed. The header strip counts each state
and each step. Its **Just landed** count is of the newest landed cards that the snapshot keeps, not of the day: the
**Landed today** tile gives the count of the day. A card that split its issue landed nothing, so it is not in the
**Just landed** bay or its count. Hover a card for its full title; click it for its six steps and their times, its review rounds, why it
is stuck or what it waits on, and its cost. It reads the snapshot's cards and nothing else, and draws only while it is
in view. With motion off nothing glides and the belts stand still. The upper left corner names the host and shows
how many slots are in use. The upper right shows your local time and the loop state. **List** gives you the same
card details and actions without WebGL.

It draws with three.js 0.170.0 (MIT), vendored in `.claude/dashboard/vendor/three/` with its license and each
file's sha256 in the README there, and fetched only when the panel is first shown: the page loads nothing from another
site.

## The shim's cache

Each plugin hook and command runs through `shim.sh`, which finds the engine commit of the project and runs the path
from that commit's install. The shim keeps what it found for 30 seconds in a cache file, so a hook that runs again in
that time does not read the pack or the engine record with `jq`. Each checkout has its own cache file. A lane of a
checkout (`CONVEYOR_LANE`, or a fast lane with its push refusal) reads the main checkout's pack, and has its own file
too. The files are in the folder `conveyor-shim.<uid>` in `/dev/shm`, or in `TMPDIR` (else `/tmp`) where there is no
`/dev/shm`, as on macOS. The shim uses that folder only when your user owns it and no other user can write in it.

The shim does not use a cache file in these cases, and finds the commit again:

- `.conveyor/project.json` or `.git/conveyor-engine.json` changed after the cache file was written.
- The install of the commit in the cache file is gone.
- The cache file is 30 seconds old.

The hooks of a Foreman session start (`CONVEYOR_PIN`) do not use the cache. A project that follows the plugin's
`main` still starts a take in the background at most once a minute when the shim uses the cache.

Each tool call and each prompt runs the hook `waiter.sh --check`, which starts the Foreman's waiter again when it is
down. The shim ends this hook with no engine run in these cases:

- No Foreman claim marked the session, and the session is not the launcher's (`CONVEYOR_FOREMAN=1`). The launcher's
  session is the Foreman before it has a mark, so its hook goes on. The shim first finds the commit, and ends the hook
  only when that engine has `conveyor/foreman/marks.sh`, and only after `waiter.sh --check` of an engine with `marks.sh`
  ran once for the session and exited 0 (saved per session, not per engine). So the first prompt or tool hook of a session runs `waiter.sh --check`. The same is true
  for the first hook after the session claimed the Foreman on an engine without `marks.sh`, and for the first hook
  after a session start removed the session's file of that run. A session start removes such a file 8 full days
  after it was written on Linux, and after more than 7 days on macOS.

The shim ends the hook before it finds the commit, with no `jq`, in these cases:

- The Foreman's folder has no mark (`session`), and the session is not the launcher's.
- The mark names no session, or names a session other than the `session_id` at the start of the hook's input.
- A waiter holds `waiter.lock`, and the session process that `waiter.pid` names is alive.

The shim reads the session from the `session_id` at the start of the hook's input. It finds the Foreman's folder in
`CONVEYOR_FOREMAN_DIR`. Else it reads the session's file in `conveyor/foreman-marks` under `XDG_STATE_HOME` (by
default `~/.local/state`). Each Foreman claim writes this file with the folder it marks, and a later claim or
`/conveyor-belt:foreman off` removes it. An older engine does not write this file. A session marked by an older
engine gets its file at its next waiter run. In all other cases the hook runs `waiter.sh`, which starts a waiter when
`waiter.lock` is free or when the session process of the waiter that holds it has ended.

## Python modules

The daemon and the command line share the card summaries in `state.db`. If you delete the database
while the engine is stopped, Conveyor builds the summaries again on the next read.

A running loop owns the summaries even when paused, whether it runs from an installation or a
checkout. Its copy of Conveyor rebuilds them when the table layout or the rules for stored values
change. A Board on another copy uses the loop's summaries if it can read that layout. Otherwise
it reads the original records.

If only the rules changed, snapshots use the present summaries, with new card lines added, until the
new ones are complete. Until then, a snapshot can show values made by the old rules. A card with new
lines already gets its values from the new rules. If the table layout changed too, the Board shows the
last snapshot until the build ends.

When no loop runs, a copy with a different table layout or different rules for stored values
leaves the summaries in place. If it cannot use them, it reads the original records.
Edits to comments leave the summaries in use.
One process builds large summaries in the background. If it stops, the next read resumes the build.
The next pick uses the live records and a separate index of retries and ended cards. If a file has
changed since Conveyor indexed it, the pick reads that file. The Board, the full snapshot and the SWE
benchmark read the original records when the current summaries cannot answer a request.
The benchmark uses steps with a price above zero. Build errors go to `state.db.build.log`
in the state folder. To rebuild the summaries by hand, run
`python3 -S conveyor/pylib/state.py <state folder> --rebuild`. Keep the JSONL files and the monthly
archives. They hold the original records.

The daemon's record server (`recordserver.py`) keeps decoded card lines in memory for each state folder.
Ask for a card in the live records (`cards`), the retry history (`retried`) or the archive's ended list (`ended`).
The loop starts its own server and asks it for open cards and their last steps, unfinished filings, occupied
lanes, today's spend, pushes and holds, urgent issues, main repairs and dependencies to remove. When the
loop restarts on new code, it starts a new server too. If the loop gets no answer, it restarts the server once.
If the server cannot start or fails again, the loop stops. The Board shows the fault until the next
successful start. Check the service log and restart the loop.

On Linux, the machine and each loop use `gcc` to build and cache the Bash builtins at first start.
When a loop restarts on new code, it checks the source again and builds any missing version.
The cached-only setting that the loader gives child shells ends at restart.
Set `CONVEYOR_SH_ACCEL_CACHED_ONLY=1` before you start Conveyor to use only cached builds across restarts.
Without the builtins or `libjq.so.1`, Conveyor runs the external `jq`.
Cards on the loop's commit can use its server. If the server stops or another user owns the socket,
the card runs Python directly. Cards on another commit run their own Python code.
Conveyor removes `CONVEYOR_STDB_SOCK` from the environment of sessions it starts through `apirun` and of
card test commands. Judge calls that the loop starts directly for self-heals can inherit the socket path.
The server checks the file before each answer. It decodes new lines after an append and reads the lines
again after a rewrite. A missing file counts as empty. For any other read error or a line it cannot decode,
the call fails and names the file.

The engine's Python files are in the package `conveyor/pylib/`: the state database (`state.py`, with its tables
in `tables.py`), the daemon that serves the calls of the state database, of the views, of the step prices and of the package `control/` on one socket (`daemon.py`, also started by
`state.py --daemon`), the views of the card records that the dollar limits, the card rows (`conveyor.sh cards`, the
snapshot) and `conveyor.sh health` read (`views.py`, with the card rows in `rowsview.py`; a card line with a field of
the wrong type stops the view, which names the line and the field), the typed schemas of the card records and the control record (`schema.py`, and
`controlrecord.py` for the control record, read by `jsontype.py`), the stream of `conveyor.sh watch` (`watch.py`), how the views read a time and a number as jq does
(`cardruns.py`), the fast resolver's conflict text (`fastfit.py`), the copy of main's test files that follows no
link (`nofollow.py`) and the core actions of the control record (the package `control/`: `control pause`, `resume`,
`stop`, `cap`, `guard`, `hold`, `release`, `now`, `order`, `unpin` and `rules`, the seat and account actions
`model`, `reviewer`, `judge`, `tests`, `card`, `account` and `review-account`, the commands `conveyor.sh preset list`,
`show`, `diff`, `apply`, `putback` and `undo`, and what a session runs on: the seats in force, the model catalog, the
model settings of the Board, the route through a proxy, the route's key, Codex's provider and the folder of an
account). They use the Python 3 standard library only, and need no build step. The engine runs each one by
its module name, with the engine folder on the path:

```
PYTHONPATH="$HERE" python3 -S -c "$PYMOD" pylib.<module> <argument>...
```

`PYMOD` (in `conveyor/lib/records.sh`) runs the module as `python3 -m` does, but it never loads a module from the
folder where the command runs. A `pylib` folder in your checkout is never run in place of the engine's own.

The snapshot that `conveyor.sh snapshot` gives the Board and `watch` is built by the package `snapshot/`. Its notices
(such as that it is made anew from the whole card records) come as the build writes them, also when the daemon builds it.

When a run names the daemon's socket (`CONVEYOR_STDB_SOCK`), and `CONVEYOR_STDB_DIRECT` is not set, the actions of the
package `control/`, the snapshot build and the prices that the dollar limits read
ask that daemon, as the state database's calls do, and start no Python of their own (`CONVEYOR_STDB_DIRECT=1`
bypasses the daemon and runs Python directly). When no daemon listens on that socket (the daemon
was stopped and left its socket file, or the file is gone), these calls run in a Python of their own, as with no
socket named. When the daemon ends or fails before it gives the prices, the engine says so on stderr and gets the
same prices in a Python of their own.

The actions of the package `control/` refuse a `control.json` that holds a number past 2^53, a number other than 0
that is nearer to 0 than 1e-300, or a number with more than 15 significant digits that a 64-bit float does not hold
exactly. The message names the place of that number. Change that number, then run the action
again. A number such as `50.0` is kept as it is written. The snapshot and the ported `control` actions (`CTLPY` in
`conveyor/lib/control.sh`) run only in Python; the remaining `control` actions (such as `land-as` and `start`) still run
through `jq` (`ctljq()`).
To compare the `preset` actions `list`, `show`, `diff`, `apply`, `putback` and `undo` with the shell's own, set
`CONVEYOR_PY_VERIFY=1` when you run `conveyor.sh preset`. These actions then run both ways. The two ways use one
clock and one read of the newest issue number. The other actions,
such as `preset save`, `export`, `import` and `delete`, run only in the shell. When the exit codes, the bytes they print or the bytes of `control.json` are not the same, the command says
how they differ and exits 1. The shell's change stays, and the action ends as it does without the check. With
`CONVEYOR_PY_VERIFY=1` in the engine's environment, each account folder a session asks for is also worked out both
ways. When the two are not the same, stderr says which one differs, but not its value, and the session gets no
answer for it.

The unit tests of a Python module are in `conveyor/pylib/tests/test_<module>.py` (or
`conveyor/pylib/tests/foreman/test_<module>.py` for `conveyor/pylib/foreman/<module>.py`), and a Python test file can
also name any additional repository paths it covers in `# unit: <path>` lines (as `test_state.py` maps `daemon.py` and
`tables.py`). `conveyor/unit/unit.sh` runs each matching file with
`unittest` when any mapped module changes, and all of them when `unit.sh` changes. A failed case makes `unit.sh` exit 1.

## Foreman

The Foreman is a Claude Code session in a project's main checkout that watches that project's Conveyor and brings
the owner what needs them. Set it up once with `/conveyor-belt:setup --foreman`, then start it by typing
`/conveyor-belt:foreman` in any session in the main checkout. The session takes the role and starts its waiter
at once. It stays the Foreman however it is continued or resumed (`claude --continue`,
`claude --resume`, an IDE, a session manager) and after `/clear` in it; nothing needs to be set.

To turn off desktop notifications for queued wakes, run `export CONVEYOR_NO_NOTIFY=1` in the shell
where you start the Foreman, before you start it.

In a marked Foreman session or a Fast lane worktree, stage files by name with `git add -- <file1> <file2>`.
The Git hook blocks `git add` and `git stage` with `-A`, `--all`, `-u`, `--update` or `--no-ignore-removal`.
The same rule applies to short forms such as `--upd` for `--update`.
The hook also blocks the paths `.`, `./`, `:/`, `:(top)` and `*`, even after `--`.
For `git commit`, it blocks `-a` and `--all`, including combinations such as `-am`.
Card sessions outside the Fast lane keep their usual staging commands. The engine stages its own files outside the hook.

The hook reads the submitted command. It does not expand aliases, run scripts or check which files a pattern matches.
The hook reads `$PWD` as the session folder. If a `cd` or `git -C` leaves the folder unknown, the hook blocks
pushes. It blocks the staging commands above in that case only in a marked Foreman session or a Fast lane.

The Foreman's commands and hooks run `conveyor/foreman/foreman.sh`, which is Python: the script runs
`conveyor/pylib/foreman/main.py` with the same arguments, input, output and exit status. The other Foreman scripts in
`conveyor/foreman/` (the watchers, the stop and filing checks, `note.sh` and `tell.sh`) are Python too, in
`conveyor/pylib/foreman/`, each at its own path. These files stay bash: the waiter (`waiter.sh`), which
runs after each successful tool call (not after failed tool calls), at each prompt, at each session start and at each
stop, the filing hook (`filing-hook.sh`),
which runs before and after each Bash command, the session marks (`marks.sh`), the watcher's wait between two polls
(`pollwait.sh`, the Board's own wait) and the shared functions they use (`lib.sh`).

The role also starts by itself. The plugin's SessionStart hook, in a new session (not a resumed or continued one)
opened in a project's main checkout, on the owner's machine or the host:

- when no session holds the role, or the session that holds it is gone, claims it for the new session at once and
  says so in one line;
- when another live session holds it, claims nothing, and the new session asks you by the picker, as its first act:
  "Session <short id> (started <time>, last active <time>) is the Foreman of <project>. Make this session the
  Foreman instead?". "Take over" claims the role, as `/conveyor-belt:foreman` does, and the other session's watchers
  stop. If the holder has changed since the question, the answer has no effect. "Leave it" keeps the current Foreman.

A terminal Foreman holds the role while it holds its session lock and the group still names it. Even an explicit
Claude launch asks before it takes the role from a live holder. All projects in the group must use the same
Conveyor engine before a terminal can take the role.

A Claude holder is gone when no running Claude process holds its session id (Claude Code's `sessions/<pid>.json` under
`~/.claude`, or `CLAUDE_CONFIG_DIR`, names it and that pid runs), or when its transcript has not been written for 24
hours (a live Foreman's waiter wakes it at least every 23). A session in a worktree (a card's, a lane's, a
reviewer's) or one the engine starts for a card or a lane never claims or asks; a resumed or continued Foreman
session keeps the role.

There is one Foreman per project, never one for the machine. A Foreman holds one project's memory, rules, saved
state and decisions; one that watched several projects would mix them in one context and one memory, and would
manage both worse with every project added. So each project gets its own Foreman: run the same setup and
`/conveyor-belt:foreman` in that project's own checkout. A Foreman is woken only by its own project's Conveyor
(blocked cards, waits on your yes, stuck cards, long waits on other cards, push errors, idle, awaited issues).
A long wait is a card in the `longWait` list of `conveyor.sh health`: it has waited on other cards for longer than the
pack's `tunables.waitLimitMin` minutes in all, and the card it waits on now is still alive. Its item under needs you reads "<card> has waited
N minutes on <cards>", never "stuck". The Foreman keeps its session mark,
pending wakes, saved state, decision log (`rulings.jsonl`, the owner's picker answers and typed messages) and watcher positions in `foreman/` in that project's state folder (`conveyor.sh
state-dir`). The decision log is written on the machine the owner's session runs on, in the state folder of the
checkout that session is in, never in the plugin install: on the host that is the host file's `stateDir`
(`<stateDir>/foreman/rulings.jsonl`); in a checkout the host file does not name (the owner's own machine, when the
host is another) it is that checkout's own `conveyor/state/foreman/rulings.jsonl`, made on the first answer. Its open decisions are its project's own ledger (`.claude/metrics/decisions.jsonl` in that project's
main checkout): every question its picker asks becomes a row there. No picker is refused: there is no check for a
question that repeats an open decision, or one answered in the last 24 hours. It reaches you like any other; a repeat of an
open decision is that decision asked again, so your answer closes it and leaves no open row for the question. When you write a message in place of an answer, each
picker question still open is closed with the answer "declined: the owner wrote a message instead". Its rules are `rules.md` in that folder, loaded at its start. Claude Code's own auto-memory is kept per checkout path, so a Foreman in a project's main checkout has
that project's memory; never point a Foreman at another project's memory or state. The Board still shows every
project on the machine: it is a view, not a Foreman.

`/conveyor-belt:foreman` in another session of the same project moves the role there, and the first session's
watchers stop. A Foreman in another project keeps its role. When you next send a message in the first session,
Conveyor tells you once which live session holds the role. If you restart the first session before then, Conveyor
tells you at startup that it lost the role. Once the other session and its waiter have ended, your next message
in the first session gives it the role back. Conveyor restarts the watchers and tells you which session ended.
`/conveyor-belt:foreman off` ends the role. The session shows you that change at its next start. A message in
that session does not give it the role back.

Linked projects, whose work drives each other (say a product whose workflow drives the development of a tool it
uses), may share one Foreman: list their record names together in the host file's `foreman.groups`, for example
`"foreman": {"groups": [["shop", "tools"]]}`. A record in no group has its own Foreman. A group's Foreman is claimed
in the main checkout of any of its projects, is woken by the cards of every project of the group and no other, names
the project of each item it is woken for, reads every project's decisions, and keeps one folder for the group, in
the first-named project's state folder, with the issues it awaits listed per project. A project is in one group at
most: groups that name a project twice are refused, as that project would have two Foremen.

By default, `conveyor.sh foreman` starts `claude` with `CONVEYOR_FOREMAN=1`. When the Claude Foreman is gone and its
transcript is still there, the launcher reopens that conversation (`claude --resume <id>`). With no transcript or with
`conveyor.sh foreman --new`, it starts a fresh session. If a live session holds the role, the launcher starts
a fresh session and asks you whether to take over. The default is **Leave it**.

In an interactive Antigravity chat, the Foreman runs `conveyor.sh foreman wait --session <id>`
with `run_command`, `IsDaemon: true` and `WaitMsBeforeAsync: 500`. One wait serves the current
claim. It checks in every 15 seconds and prints only the pending work before it exits.
While the wait checks in, monitoring stays active without new user input. New user input
starts or resets a four-hour activity clock. Before the lease expires, any tool call or
settled wake also resets it. When the wait ends to deliver a wake, monitoring stays open
for 15 minutes even after that four-hour clock runs out. Otherwise, after 60 seconds
without a check, the watchers keep saving wakes for another 90 minutes, unless that
four-hour clock has run out. A takeover or `/conveyor-belt:foreman off` ends the old wait
at once. Saved wakes survive both.

`conveyor.sh foreman --cli <name>` selects `codex`, `opencode` or `antigravity` (`agy`) for one launch.
Use Codex 0.177.0, OpenCode 2.4.0 or Antigravity 1.5.25 or later. Before the [Foreman](../docs/foreman.md)
claims the role and again before each step, Conveyor checks the first `X.Y.Z` in the output of `--version`.
If Conveyor asks you to sign in, run the command it shows for the private profile. Press a number
and Enter to answer in the picker. Waiting costs no model turns. Each action can take another turn.

## Machine restart

`conveyor.sh machine-restart` waits up to `CONVEYOR_RESTART_LIMIT` minutes (120 when unset) for running cards and
release runs to finish before it restarts `conveyor-machine`. Set `CONVEYOR_RESTART_LIMIT` in the environment to a
positive whole number of minutes. When cards or a release run still run at that limit, the command removes the restart
marker, leaves the service running, names each busy project and exits with an error.

## Self-update

`conveyor.sh self-update` manages machine-wide updates, version pins, cached upstream checks, local version lists, and
detached five-phase switches (`staging`, `precheck`, `draining`, `applying`, `verifying`). It reads and writes the
`updates` object in `~/.config/conveyor/host.json` under lock. State, lock, history, and log files live
under `${XDG_CONFIG_HOME:-$HOME/.config}/conveyor/machine/` (`self-update.json`, `self-update.lock`,
`self-update-history.jsonl`, and `self-update.log`). See
[Machine-wide updates](../docs/configuration.md#machine-wide-updates) for every `host.json` key.

Subcommands:

- `self-update policy [<key>=<value>...]`: prints the effective `updates` JSON when given no arguments, or updates one
  or more keys (`mode`, `channel`, `when`, `window`, `every`, or `keep`). The short CLI keys map to `host.json` fields:
  `window` sets `windowUtc`, `every` sets `checkMinutes`, and `keep` sets `keepVersions`.
- `self-update pin <tag|sha> [--version <v>] [--by <actor>] [--reason <text>] [--now]`: writes `updates.pin` right away
  when the target matches the running commit. Otherwise it starts a detached switch with auto-pin enabled so auto-update
  stays paused until unpinned. If the machine process runs from a checkout with no commit,
  pinning starts a switch even when the project already uses that commit.
- `self-update unpin`: clears `updates.pin` to `null` and keeps all other policy keys.
- `self-update check [--channel releases|main] [--force] [--json]`: checks the latest `vX.Y.Z` release (using `gh`,
  or `git ls-remote --tags` when `gh` is missing or signed out) or `main` commit. It caches the result in
  `${XDG_CACHE_HOME:-$HOME/.cache}/conveyor/update-check.json` and stores release notes in `update-check-notes.json`.
  `checkMinutes` sets the cache TTL, and `--force` enforces a 60-second cooldown across channel switches.
- `self-update status [--json]`: makes no network calls. It reports the running version, commit, source,
  `machineCommit`, `defaultVersion`, policy, pin, launcher state (`user-managed`, `homebrew`, `absent`, or `other`),
  cached check, local installs, active cards, release run status, and each project's pin, follow, and engine state.
  A finished umbrella review does not count as an active card.
- `self-update versions [--limit 20] [--json]`: makes no network calls. It merges local installs with cached releases
  and accepts `--limit` from `1` to `50`.
- `self-update apply [--target <sha|tag>] [--now] [--auto]`: starts a detached five-phase switch. Without `--target`,
  it fetches the latest commit or release for `updates.channel` first, exits with the reason and changes nothing if
  the fetch fails, and on `main` changes nothing and says the engine is up to date when the fetched commit matches or
  is an ancestor of `default-version`. `--now` skips waiting
  for cards when no release run is active. `--auto` returns `0` with no change when `updates.pin` is set, `updates.mode`
  is not `auto`, the machine already runs the target, the target is an ancestor of the running commit
  (`older`), the commit order cannot be read (`unknown-order`), or the last entry for that target in
  `self-update-history.jsonl` is an automatic attempt that ended `failed` (`failed-before`) or `idle` with error
  `cancelled` (`cancelled-before`). When
  `self-update-history.jsonl` is a symlink or cannot be read, `--auto` exits `1`. When any project in `host.json` has a
  running card, a release run, a card waiting for a machine slot, or a ready released issue or queued card, `--auto`
  writes state `idle` and reason `belt-busy` with no restart marker, returns `0`, and never enters the waiting drain.
- `self-update rollback [<tag|sha>] [--now] [--reason <text>]`: switches to the given target or the previous taken
  local install and sets `updates.pin` automatically so auto-update stays paused.
- `self-update cancel`: requests cancellation during `staging` or `precheck`, or cancels a waiting drain. It refuses
  once `applying` or `verifying` has started, or while another machine restart is going.

During `applying`, Conveyor updates `default-version`, atomically refreshes a regular-file `~/.local/bin/conveyor`
launcher (leaving symlinks and absent launchers unchanged), restarts `conveyor-machine` and the Board when needed, and
runs `prune` using `updates.keepVersions` while keeping `updates.pin.commit`. Projects that pin `plugin.commit` in
`.conveyor/project.json` are skipped by `precheck`, `apply`, `rollback`, and `pin`.

## Help

`conveyor.sh help`, `-h`, `--help`, and no arguments source `commands/help.sh` before `lib/paths.sh`, the older-copy
handoff check, and `lib/records.sh`. They work outside a git checkout and create no state files. `help.sh` reads the
`cmd` lines from `conveyor.sh` and prints the public commands in seven groups (`Core loop`, `Issues & cards`,
`Rules & control`, `Tests & releases`, `Lanes & Foreman`, `Board & diagnostics`, and `Setup & login`), with an
`Other` group for any unmapped public command. Internal commands with usage `-` are left out.

`conveyor.sh help <command>` and `conveyor.sh <command> --help` print each usage line from the `cmd` table for that
command, a short description, and a pointer to `docs/commands.md`. They exit 2 for unknown or internal commands and for
extra arguments. `bin/conveyor` and `conveyor.sh` skip early `--help` dispatch for `release`, `gh-write`, and
`foreman` because those commands handle or forward `--help` themselves. Use `help <command>` for them.

## Completion

`conveyor.sh completion <bash|zsh>` sources `commands/completion.sh` before `lib/paths.sh`, the older-copy handoff
check, and `lib/records.sh`. It works outside any git checkout and creates no state files. It exits 2 for unsupported,
empty, missing, or extra shell arguments.

`completion.sh` loads `commands/help.sh` with `HELP_LIB_ONLY=1` and reuses `help_load_cmds` to read public top-level
commands from `conveyor.sh`'s `cmd` table. Internal commands with usage `-` stay out. The emitted scripts also cover
`control` actions, `preset` subcommands, `lane` subcommands, `login` CLIs, `completion` shells, `help` commands, and
`status --json`.

Both emitted scripts include a dynamic helper that runs only when `CONVEYOR_MAIN` is set or the git root holds
`.conveyor/project.json`. It invokes `status --json` under a 2-second timeout (`timeout`, `gtimeout`, or `perl`) and
stays silent when the command fails or times out. It returns unique active and blocked issue numbers and card IDs from
`.belt` and `.needsYou.items` for `retry`, `shut`, `unblock`, `decide`, `control hold`, `control release`, and
`control now`. The bash script avoids bash 4+ features and registers `conveyor` and `conveyor.sh`. The zsh script
starts with `#compdef conveyor conveyor.sh` and supports both `eval` loading and `$fpath` autoloading.

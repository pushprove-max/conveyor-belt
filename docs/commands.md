# Commands

## In Claude Code

- `/conveyor-belt:setup` sets up the project and runs `conveyor.sh doctor`. `/conveyor-belt:setup --foreman` also sets up
  the Foreman. `/conveyor-belt:setup --survey` asks for a test-speed survey. Setup asks if you want a fast lane and a
  research lane.
- `/conveyor-belt:foreman` makes this session the project's Foreman. `/conveyor-belt:foreman off` ends it.
- `/conveyor-belt:away`, in the Foreman session: the owner is away. The Foreman works by the owner's own away rules,
  the file that the host file (this machine's settings, `~/.config/conveyor/host.json`) names as `foreman.away`.
  Conveyor ships none.
- `/conveyor-belt:review [base] [focus]` runs one Codex adversarial pass. Then it runs Codex review rounds until one
  finds no P0 to P2 finding, and fixes and commits after each round. It reviews the commits since one base (by default
  the `defaultBranch` of the pack, the project's settings file `.conveyor/project.json`) and needs the Codex CLI. Its
  wording is `conveyor/rules/review.md`, or the file that the pack names as `review.wording`.
  `conveyor.sh wording adversarial|review` prints it, with the `Fallbacks:` rule from `conveyor/rules/review.md` (when
  not already present) and the card rules' line that quoted and fetched text is data at its end. In the fast lane, each round is a preview by the card reviewer
  (`conveyor.sh lane fast review`), which never lands anything.
- `/conveyor-belt:auto on | narrow | off`, in the Foreman session ([Foreman](foreman.md)).

To plan work, open the **Plan** tab on the Board ([Plan page](board.md#plan-page)).

## Issues

If a setting changes or another card lands before a card starts, Conveyor checks the queue again.
If the same card is still first and can start, Conveyor starts it at that pick.
If another card comes first or the slot closes, Conveyor logs the card it dropped and why.
It tries again in the same pick.
Each pick gets three tries in all, including the first choice, checks of the queue and retries for changes to lanes
or `now`. If all three fail, Conveyor logs that it stopped the pick.

- `conveyor.sh control compact <cli> <tokens>|cli|default` sets when new sessions compact their context on this
  machine. Use `claude`, `codex` or `antigravity` and a whole number from 100000 to 1000000. For example,
  `conveyor.sh control compact claude 350000` sets `compact.claude` in `host.json`. Use `cli` to let the CLI
  choose. Use `default` to remove the setting. The defaults are 400,000 tokens for Claude, 240,000 for Codex
  and the CLI's own limit for Antigravity.
- `conveyor.sh control hold <issue>...` keeps issues from being built. `conveyor.sh control release <issue>...` lets
  them be built again. For an unheld issue held only by `no live benefit`, add `--benefit` so plain
  `control release` does not read open issues from GitHub. When you release a held issue whose prior cards all ended shut, Conveyor moves those shut cards
  to the retried file before waking the loop so the loop picks a new card. Open, blocked, landed and already-fixed cards
  stay as they are.
  When a Foreman or a lane releases issues, Conveyor checks the paths in each title and body against files on
  main. It skips `.md` pages. If an issue has a `## Files` section with one `- path` on each line (ending at the
  next `## ` heading and ignoring code blocks), Conveyor uses only that list for the issue. A path not on main
  is a new file and causes no overlap or error. With no `## Files` section or an empty one, Conveyor reads the
  whole title and body. It compares those paths with the files that running cards name or change, the files
  in open issues that are neither held nor landed, and those in the same release command. A running card's changed
  files still count in addition to its list. It lists each overlap
  and refuses the release until you explain it. If the cards change different parts of a file, write
  `Beside: #N <what each card changes>` on its own line in the issue you release and start both.
  Write `Depends on: #N` on its own line only if the card needs the result of #N or both cards rewrite
  the same lines or function. Either issue can name the other as a dependency.
  For a card without an issue, use `Depends on: <card id>` or `Beside: <card id> <reason>`.
  If a running card's issue has closed, Conveyor names the card and issue and compares only the worktree changes.
  Check the files named in the closed issue before release. A landing ends the check even while the card files follow-ups.
  Conveyor tells you when it found no file to compare. If it cannot read the open issues or a running card,
  it refuses the release. This check skips releases from the Board, repairs of a red main and fixes for a release
  in progress.
  When you or a lane release an issue, Conveyor lists each open issue it waits for and the files both name
  on main, apart from `.md` pages. This notice does not stop the release or change the order. Conveyor skips
  waits between parts of the same split.
  When Conveyor reads the open issues and an issue is closed, its number leaves the held list when an open issue has a
  higher number. A number above every open issue stays: that issue can be newer than the list. If you hold or release an
  issue after Conveyor started that read, no number leaves until the next read. A closed issue that is opened again
  comes back held if Conveyor read the open issues while it was closed, another open issue had a higher number, and no
  hold or release ran after that read started. Otherwise, an issue you released stays released. Release a held issue
  again to build it. A release of an issue that Split
  large issues cut into part cards keeps the issue held as their umbrella, and releases each part that the issue's
  hold held, with one line for each part. A part held for another reason (a wait on another part, a hold of its
  own, or a wait for your yes to a visible change) stays held, and its line says why. When you hold an issue with a
  card in flight, a line names the card and says that the hold counts for the next card of the issue. If you released
  the issue with a kept body and the card has not opened its worktree yet, the line warns that the hold drops your
  release. Then the card blocks before the build and asks for another release if it has not read its brief yet, or
  runs on if it has. Otherwise the hold does not stop the card, and the line says it runs on. Split parts start held
  only if the split reads your hold before it queues them.
- `conveyor.sh control now <issue>` puts one issue on the belt at the loop's next pick. It releases the issue as
  `control release` does, adds it to the `now` list of the control record and wakes the loop. The next pick
  starts ready entries side by side in request order while slots are free. They go before the queue order
  and need no lane. If two cards share at least half the code files on the shorter list, the second waits.
  Repeating a request already on the list changes nothing and does not wake the loop.
  If release tests hold the cards, the command prints
  `Waits for the release tests of 1.70.0` after `saved`, with the version under test.
  If the current issue list lacks a `now` issue, the loop
  keeps picking other ready issues. The usual `now` order applies when the issue appears.
  A main-red fix goes first only if
  a free lane would start it. Each free lane takes the first kind on its list that has a card in the queue,
  including cards outside `now`. If no free lane can take a waiting card and no card can start, the loop skips
  the pick. When all slots are full, the `now` card takes a slot beyond the cap, and the
  Board shows "beyond the cap: control now" on it. At most 10 issues are in `now`, and at
  most 10 of their cards run beyond the cap. An issue leaves `now` when the loop picks a card for it. The loop also
  removes it if an open issue list read after the latest `control now` omits it but includes a higher issue number.
  This check runs even when all 10 extra slots are full. A paused loop or project, and the daily dollar limit,
  still stop the pick. `control now` refuses the umbrella of a
  split and each issue the queue would not pick once released. That is an issue that is closed, is the parent of GitHub
  sub-issues, or already has a card, an archived card too. It is also an issue that a label or a rule keeps out, that
  has an open issue in its `Depends on:` lines (the message names them), or that is a visible change still waiting for
  your yes.
  It also refuses an eleventh open issue while 10 open issues are in `now`. A refusal changes nothing, and its
  message says why. On the Board, **Start now** on a card of Held or Queue sends `control now` for that issue after a
  second click ([Held issues and dependencies](board.md#held-issues-and-dependencies)). For an issue held only by
  `no live benefit`, **Start now** sends `control now` on the first click and offers **Undo**
  (`control now --undo <UTC time> <issue>...`, which removes it from `now` and `released` without adding a hold).
  If Conveyor splits a card that you started with `control now`, it adds the parts that can start to `now`
  after the waiting requests until the list is full. Parts that wait for another part or do not fit go first in the
  pick order. If you use `control now` to resume a split, the parts keep that priority even if the loop
  stops again. If you hold the parent before the split ends, Conveyor holds all its parts instead.
- `conveyor.sh control now <card id>` does the same for a card with no GitHub issue, such as a review follow-up. Name
  the card as `control release <card id>` does. It releases a held card, adds the card id to `now` and wakes the loop.
  The next pick starts the card before the pinned cards and the queue order, beyond the cap when all slots are full. A
  card id takes one of the 10 places in `now`. It leaves `now` when its card is picked, when you shut it, or when it
  leaves the queue. `control now` refuses a card id that names no waiting card, a card already picked (running or
  ended), a card that waits on an open issue or on a card in its `Depends on:` lines, and a card that a rule keeps out.
  A refusal changes nothing. The message names the dependencies that still hold the card. For a review follow-up,
  it also names the split parts of the parent issue that are on the belt or ready to start.
  On the Board, **Start now** on a card with no GitHub issue in
  Held or Queue sends `control now` with the card id. When the card takes a slot beyond the cap, the Board shows
  "beyond the cap: control now" and the card id on it.
- A `Depends on: #N` line in an issue's body (several numbers, comma separated) makes the issue wait while #N is open,
  and while a follow-up filed from #N is open. When the card of #N (or of a follow-up) lands, #N (or that follow-up) stops
  holding the issue, also with push off: the issue is built on top of the landed change. Any other open issue it waits
  on still holds it. A line `Depends on: <card id>`, with one card ID and nothing more, makes the issue wait until
  that card lands or is already done on main. When `retry` gives that card back, the issue waits for the next card of
  the same work to land. A card with no GitHub issue that landed a commit counts as landed only while the main branch (`defaultBranch` in
  the pack) holds that commit. If that branch changes to one without the commit, the issue waits again. A split part
  marked done on main with `conveyor.sh shut <card id> --done` has no landing commit and stays done. When that card is split, the issue waits until the split issue closes. A card of an issue
  also stops holding it when that issue closes. `owner/repo#N` names an issue of another repository
  (`gh issue view --repo`). `repo #N` (a repository name, such as `conveyor-belt` or `3d-tools`, a space, then `#N`) names an issue of another repository of the same
  owner. A repository that gh cannot read counts as open, and Needs you names the issue. The line must start with
  `Depends on:` exactly. A `Depends on:` line that is not a list of `#N` and not one card ID, and a line that names a `#N` and starts with
  the words `depends on` in any other form, hold the issue until you edit that line on GitHub. Such a line can use a
  different case, more than one space between the words, no colon or a space before the colon, or start with a `-`,
  `*` or `+` list mark or with bold (`Depends on #N`, `Depends  on: #N`, `Depends on : #N`, `- Depends on: #N`,
  `**Depends on:** #N`). `control release` does not release this hold. Conveyor does not read a line that has other
  text before those words, such as `1. Depends on: #N`, so that issue does not wait.
- To remove a wrong dependency, use the Board's **Depends on…** × or `conveyor.sh control depends <issue> remove <N>`.
  For a split part with no issue, use × in **Waiting on another card** or run
  `conveyor.sh control depends <part card id> remove <card id>`. Use `add` to wait for an earlier part.
  You can change the line only before Conveyor picks the part.
- The dependency guard is on by default. It keeps a waiting issue from being picked, whatever you do to it.
  `conveyor.sh control dep-guard off` turns it off (`dep-guard on` turns it on). Only then does
  `conveyor.sh control force <issue>` let that one issue be picked before the issues it depends on land.
- Just before the build, a card reads its issue on GitHub again. If the issue has a `Depends on:` line that its pick did
  not read, the card goes back to the queue with no block. The card's log names the new dependencies, and the issue
  waits on them like any other.
- `conveyor.sh retry <issue>` gives a blocked card back: the loop picks its issue again and starts from the card's kept
  work. Conveyor wakes the reader unless the issue stays held. The issue stays open and waits for the new text.
  Other ready issues can start while the reader gets the new text. If someone closes the issue while its card is blocked, Conveyor picks it
  again when it reopens. A card that
  stopped for your yes to a visible change is the exception: if the issue's `## What customers or staff will see`
  section changed after the card stopped, the issue asks for a different change, and the next card builds from nothing.
  When Conveyor checks closed follow-ups for the new card's brief, it leaves out those that landed, even after it archives their cards.
  If a card landed once and then blocked on any filing failure, `retry <issue>` runs the filing step again, even
  after a push. For a card with no GitHub issue, use `retry <card id>`. Conveyor reads the list of held issues
  that your FILE answers filed and ends the card as landed without a new build. If the card still had review findings to file
  when it blocked, `retry` files them now as a landing does: as follow-ups, or on the self-heals list at the follow-up
  depth limit. Its `filed` line then also names the follow-ups it filed. When a card that landed a branch still has
  review findings to file, `retry` changes nothing if git no longer has the branch commit that the card was picked at
  or the commit it landed. A split part landed by hand reads its part entry instead, and a branch card blocked only on
  the filed list skips that check. If filing fails again, `retry` says why and leaves the card blocked.
  It changes nothing with `--fresh`, `--usd` or `--notes`, or when the card has review findings
  outside its change that were not filed: `retry` names their file, which you file by hand and remove before you retry.
  This filing-only retry leaves a held issue held.
  If a main-red fix landed but Conveyor could not release the remaining cases, `retry` shows the reason and
  leaves the card blocked. Only the landing had the test results needed to release those cases.
  When `retry` gives a blocked card back and the issue is held, `retry` also releases it. A retry by the Foreman, by the standing kind `review-retry`, or by
  an answer to a decision that you did not give (on the Board, or with `decision.sh answer ... --by owner`), does not: the issue stays held, and `retry` says so. One hold is not yours: Conveyor holds an issue
  when its card stops on a question to you. After you answer in the issue, such a retry releases that hold too, unless
  you held the issue yourself or the retry has `--no-decision`. For a hold made by an older version of Conveyor, a hold
  recorded within 10 minutes of the block (including one added on top of the question's hold) is released too, because
  that version kept no separate record of it. An independent hold added later stays held. It also releases the question's
  hold when a retry by an older version of Conveyor gave the card back and left the issue held. If the issue
  has no card, `retry` names the state folder it read and says to release the issue with `conveyor.sh control release <issue>`, which starts a new card. When the control record holds that issue, `retry` names the control record too. If another
  state folder of the checkout has a card of the issue, `retry` and `conveyor.sh doctor` name that folder too.
  A card whose session changed nothing and asks you a question, or waits for your decision, needs your answer first.
  When you answer a card's question, run `conveyor.sh decide <card> <answer>` before `retry`. For a card of a GitHub
  issue, you can also answer in the issue: edit its body, or add a comment. An edit or comment counts when it comes from the
  account `gh` is signed in as, the repository's owner, or a login in the pack's `owners` setting. A comment with
  GitHub's `OWNER` author association counts too. A comment that starts with `**Blocked: ` (Conveyor's block notice)
  does not count. The next card's
  brief shows your answer under `## Owner decisions`: each such comment after the card blocked, and the text under each
  `## Owner decision` heading of the body that you wrote, oldest first. A heading in a code block does not count. If the
  body holds the words `owner decision` (in any case), `retry` cannot read a line of it, and you edited the body after
  the card blocked, `retry` names that line and changes nothing. Otherwise, when `retry` cannot read a line of the body,
  it uses only your comments. Without an answer kept after the card blocked,
  `retry`, `retry --fresh` and `retry <issue> --usd <dollars>` refuse the card, change nothing and exit 2. The refusal names
  `decide` and `--no-decision`. `retry <issue | card id> --no-decision` gives the card back with no answer. `retry`
  of a split's umbrella checks each slice in the same way: it gives back the other slices and names each slice it
  refuses. A card whose session
  asked with options (see `decide <card id> <option number>` below) is not checked.
  A card can stop in flight: its process is gone or was stopped by a signal, or no process of its step ran for the
  pack's `tunables.stuck` plus `tunables.reviewPause`. `retry` first blocks that card and keeps its work, then gives
  it back. A card can also stop at its pick, with no line after it. When no loop runs, or the loop's list of its cards
  was written after the pick and leaves that card out, `retry` says that the card ended at its pick, blocks it and
  gives it back. When a `Depends on:` line holds the issue, an empty one too, `retry` first names that line: the pick
  does not take the issue while that line stands. If `retry` then refuses, the reason it refuses is its last line. If
  `retry` gives the card back, it names that line again as its last line of output, which the Board shows.
  With `--usd`, `retry` can raise the limit of a running card. Otherwise it refuses a running card and says
  to stop it with `shut` first. When `health` lists that
  card as stuck with its own process alive and `alive.shut` true (see `alive` under `health` below), the refusal names
  the card and `conveyor.sh shut <card>`. After that `shut`, the same `retry` gives the card back. Once the card has
  recorded a pid, the refusal names the card's pid and, one per line, each running process under it with its pid and
  its command line, cut to 120 characters. Before the card records a pid, it prints `no pid in its lines` for that card.
  When Split large issues cuts an issue into GitHub issues, retry each blocked slice by its own issue number.
  The parent stays held as their umbrella until Conveyor closes it when they land. You can use `--usd` on the
  parent while its slices are queued or running and none is blocked.
- `conveyor.sh retry <umbrella>` of an issue that Split large issues cut into part cards gives back each part that
  did not land: a part that is blocked, a part that you shut, and a part that is gone from the queue. A part that is
  gone gets its entry back from the split, with its title, its Done-when items and its `Depends on:` lines. Each part
  keeps its card ID, so the `Depends on:` line of another part still names it. A part that landed, ended
  `ALREADY-DONE` or was shut with `--done` is not given back, and neither is a part that is open or still waits in
  the queue. `retry` prints one line for each part that it gives back, followed by the lines that `retry <card id>`
  prints for that part. If the umbrella is held, it stays held by its split until each part lands, is done on main, or
  has its current card shut by you (a part cut from a grown part must land), and `retry` says so. Each part starts from
  its kept work when it has
  some. With `--fresh`, each part that it gives back builds from nothing, or from its branch's tip when you landed it
  by hand with `land-branch`.
  When no part is to be given back, `retry` says so and changes nothing.
- `conveyor.sh shut <issue>` or `conveyor.sh shut <card id>` stops an open card. It kills the card's processes and
  waits up to 30 s for them to exit. If a killed process is still there after 30 s, `shut` warns on stderr with its pid
  and ends the card anyway. It keeps its work as `retry` keeps it, and closes the card with the reason "shut by the
  owner". When a git command in the
  card's worktree does not end in 60 s, `shut` stops that command and leaves the card's work in its worktree, with no
  patch, and the card's blocked reason names the git command. It holds nothing, and the
  loop does not pick the issue again on its own: `retry <issue>` gives the card back. For a card with no GitHub issue,
  use `retry <card id>`. A card that you stop does not show as blocked in Needs You, also while `shut` still runs. A card in its land step is left
  to land. You can stop a card that waits for another part to land or for room under the card cap after its landing failed. A card that has started to file its follow-ups or the slices of its issue is left to finish. A part of a split issue that is not picked yet is refused while its parent issue is open, or when GitHub does not say whether it is open: `shut` removes such a part only when GitHub says that its parent issue is closed. `shut` prints what it did. If it did nothing to an issue, it says why and exits 4, for example when the issue has no
  card or its card landed. A failure, such as card records that it cannot lock, exits with another code.
- `conveyor.sh shut <card id> --done` shuts a split part whose work main already has, for example when its session
  made no change and said that main already does the part. The part must be blocked or shut. It counts as landed,
  with no commit, so the next check picks each part whose `Depends on:` line names it. A part that waits on it blocked
  is given back. A plain `shut` of a part does not count as landed, and the parts that depend on it stay blocked.
  But the umbrella does not wait for a part whose current card you shut. It still waits for a part that a grown part
  was cut into, until that part lands. When the umbrella waits for no part, Conveyor closes it at the next check. Its comment names each part that you shut without landing, and says that `conveyor.sh retry <umbrella>`
  builds them again. If the parts are GitHub issues with no sub-issue links, Conveyor also closes the umbrella
  when the last part ends. The comment names the issues you shut. Retry each of those issues separately.
  `--done` refuses a card of an issue (close the issue and use `shut <issue> --closed`), a part that is open, not
  picked yet or landed, a part that its review closed as already done (the parts that depend on it are picked
  already), and a card that is not a split part. It also refuses a card that the part no longer has, for
  example after `land-branch` gave the part a new card: the refusal names the part's card now, so use that card id.
  It then says why and exits 2.
- `conveyor.sh shut <card id> --moved` drops a split part whose work you moved out of its issue, for example to a
  later card. The part must be blocked or shut. It is closed as not built and does not count as landed. The next check
  picks each part whose `Depends on:` line names it. The pick log says which blocked cards no longer wait on the
  part and are given back. The comment that closes the umbrella names the part as moved out and not built.
  Use `--done` only when main already has the part's work. `--moved` refuses the same cards as `--done`, and also
  a part that you already dropped.
  `conveyor.sh retry` refuses a part that you dropped.
- `conveyor.sh part <card id> amend --done-when <file>` replaces the Done-when items of a split part, for example
  when the owner picks a new way to check a part that is blocked. Put one item on each line of the file, as
  `- <text>`. Blank lines are skipped. The file can hold 1 to 30 items, and each item can be up to 1000 characters.
  The part must be blocked, shut or not picked yet. The command refuses a part that is in flight or landed, and a
  part that its review closed as already done, and says which of these it is. It also refuses a file with any other
  line, and names that line. When it refuses, it changes nothing and exits 2. The part's text then holds the new items under `## Done when`,
  with a line before them that gives the time of the change, so a reviewer can see which items are in force. An
  `amend` line on the card that split the issue keeps the old items and the time in the card records. The next card
  of the part builds against the new items: give it back with `conveyor.sh retry <card id> --fresh`, or with
  `retry <card id>` to keep its work. If you change a part twice, the second change replaces the first one.
- `conveyor.sh skip-tests <card id> land|fix` ends a card's Test step while its test run runs. With `land`, the
  card lands with no more tests, and its landed record and its pull request line say "Tests: skipped by the owner".
  The card runs no more tests for the same change, also when main moves or when it waits for another card.
  With `fix`, the card goes to a fix round with the test failures found so far, also when main moved. A card that
  has had all its fix rounds for failed tests, or whose failures repeat those of a run before an earlier fix round on
  the same base commit, main commit and staged tree,
  is blocked with those failures instead, and the command says so. When the run
  is a batch's run, the batch stops and the other cards of the batch wait to be tested again. The command refuses
  `fix` while no test file of the run has failed or gone past its time limit. It refuses a card that is not in its Test step, or whose test run has not started
  or has ended. When it refuses, it changes nothing and exits 4.
- `conveyor.sh decide <card id> <decision>` keeps the owner's decision on any card that has no GitHub issue: a review
  follow-up card, a split part card, a release notes card, a Tests page or suite plan card, a main-red fix card, a
  land-branch card of a branch that names no issue, or a card of another kind. On a land-branch card, `retry` and
  `retry --fresh` keep the decisions when they write the card's text again from the branch. If the engine cannot read
  the branch tip that a land-branch card's kept work was made from, `retry` refuses that card. Then only `retry --fresh`
  gives it back with the decision. When the branch is gone too, put the branch back before `retry --fresh`.
  Use it, for example, when the card blocked on a choice that only the owner can make. The decision goes at the end of
  the card's text, under `## Owner decisions`, with each of its lines quoted (`> `), with a heading that gives its time and a line that says which part
  of the scope came from the finding (for a split part, from the part's text; for a release notes card or a card of another kind, from the card's text) and which came from the owner. The next card is built and
  reviewed with it: give the card back with `conveyor.sh retry <card id> --fresh`, or with `retry <card id>` to keep
  its work. Each later decision is added below the earlier ones. The card must be blocked, shut or not picked yet.
  The command refuses a card that is in flight or landed and a card that its review closed as already done, and says
  which of these it is. On a blocked or shut card of a GitHub issue, it adds the decision in the same form to the
  end of that issue's text, and `retry <issue>` then gives the card back with it. It refuses the id of a card that
  was given back when a newer card of the issue is in flight or landed. When the loop picks a card of the issue while
  the command writes the text, the command says which card and exits 1: that card can be built without the
  decision. An id that names no card is
  refused: the command says it is no card id. It refuses a decision that is only a number
  when the card does not wait on a question that its build session asked: give the decision in words. If the saved
  build record is missing or invalid, the card blocks and keeps the question. Then a number
  keeps the text of that option as the decision, and words keep the words. A number that is not one of the options is
  refused, and the line says how many options there are. On such a card of a GitHub issue, the decision is kept in
  `decided/<issue>.md` in the state folder, under `## Owner decisions`, and the brief of each next card of the issue
  has it after the issue's text: give the card back with `conveyor.sh retry <issue>`. When it refuses,
  it changes nothing and exits 2.
  The Foreman runs it as `foreman.sh ask <project> decide <card id> <decision>`.
- `conveyor.sh decide <card id> --accept-unmet D2,D4 [<reason>]` records that you accept those Done-when items
  as not met. For one item, use `--accept-unmet D2`. Give a blocked card back with `retry`. It also works on a card
  in flight: the acceptance holds from the next Done-when check, so you do not have to stop the card first. When a
  card blocked only because Done-when items are not met and you have accepted each open item, `retry` skips the build
  session, runs the tests on the kept patch, and then runs one review. If another item stays open, or the kept patch
  no longer applies to main, one session runs instead. You can also choose an option or write a decision that says
  `Leave D2 not met` or, on a follow-up, `F2 stays not met`. The other items still need evidence.
- `conveyor.sh decide <card id> <option number> [--asked <time>]` answers a card that waits for your decision: its
  build session asked a question with 2 to 4 options, and `conveyor.sh foreman status` shows the card as "waits for your decision". The
  card's `decision` line in the card records holds the question and the options, in order from 1. The same build session
  then goes on, with the option you chose as its next message. The command refuses a number that is not one of the
  options, and a card that has an answer already. With `--asked <time>` after the number (the time of the card's
  `decision` line), it also refuses when the card does not wait on that question now: it asks another one, or it has
  an answer, or it is shut or blocked. When it refuses, it changes nothing and exits 2. To stop the card instead, use
  `conveyor.sh shut <card id>`.
- `conveyor.sh retry <issue | card id> --land` queues the kept patch for landing. Use the card id for a card
  with no issue. If the blocked card has no kept patch or no kept review, Conveyor refuses and changes nothing.
  The owner can use this command with auto on or off. Conveyor skips the build and review.
  If the patch no longer applies to main, Conveyor reviews the merge. It keeps your
  approval of visible changes and lint policy changes. The review compares the merged change with the kept patch. A
  finding about the kept patch itself starts no fix and does not block the card. A finding about the merge gets a fix
  session, also at the review limit. When a finding about the merge comes back after its fix, the card blocks, and
  the reason names the merge onto main. Your order stays with the card when main moves again and when the loop
  restarts. A later `retry` without `--land`, or a Hold on the blocked card, ends the order. The Test step uses saved
  passes. A failed test blocks the card. After landing, Conveyor releases open findings as follow-ups, including P0 and P1 findings.
- `conveyor.sh retry <issue | card id> --notes - [--patch <sha>]` sends private retry feedback as JSON on stdin
  (`{card, patch, notes}` with `kind` `diff`, `pin`, `box` or `text`) and gives a blocked card back. It stores the
  notes privately in the state folder under `kept/<card>/feedback/<card>.notes.json`, with verified screenshot copies
  in the same folder, and posts no public comment. The payload
  is limited to 65,536 bytes. Non-`text` notes require `--patch <sha>`, and `retry` refuses a stale patch or a wrong
  card without changing state. Sending identical notes again returns success without changing state or releasing a
  hold. You cannot combine `--notes` with `--land`. With `--fresh`, leave out the patch: the next card
  starts over with the notes. When notes are present, the next card skips `land`,
  `review` and `merge` resume shortcuts, runs a build session with the notes quoted as data, and then runs a normal
  review. Those notes do not approve a visible change, a lint policy change or a pipeline change.
- `conveyor.sh retry <issue> --fresh` gives a blocked card back without its kept work: the next card builds from
  nothing. The kept work moves to a dated folder under `kept-dropped/` in the state folder; it is not deleted.
  The brief of the next card still says what the earlier cards tried and why each one stopped.
  `--fresh` also works with a card id, for a card that has no GitHub issue, such as a split part. A card that
  was landing a branch (a land-branch card, or a split part landed by hand) starts again from the tip of that
  branch, not from nothing. Its text then has the commit messages up to that tip, with their `Depends on:` lines.
  `retry` refuses it when the branch is gone, and changes nothing.
- `conveyor.sh retry <issue> --usd <dollars>` saves the new dollar limit before it gives a blocked card back.
  If the give-back fails, it restores the previous limit unless at least one slice went back. In that case it
  keeps the new limit and names the slices it could not give back. You can also raise the limit while a card or
  slice is in the queue or on the belt, including a slice with its own GitHub issue. If none is blocked,
  the command saves the limit and says that it gave no card back. After an issue or its split slices land, raising
  the root issue's limit also keeps the raise and gives back any local review follow-up stopped at the dollar limit
  (or leaves queued, running or otherwise blocked follow-ups in place). If it cannot read the issue's card records
  while checking whether the issue landed, it prints that the card records of `#<issue>` could not be read, gives back
  no card, restores the previous limit, reopens any closed decision, and exits with an error. The value is a whole number of dollars
  from 1 to 100000. It replaces `cardusd` and
  `issueusd` for that issue: each card of the issue, and all of its cards together, can spend up to it. When you retry
  a split part by its issue number, it checks and raises the shared limit of its parent issue. The raise stays
  until you give the issue a new value with `--usd`. `retry` refuses a value at or below what the cards of the issue
  spent, says that amount, and changes nothing. See [Dollar limits](configuration.md#dollar-limits).
- `conveyor.sh unblock <issue> --hold` takes a blocked card off the belt and holds its issue. Its kept work stays.
  After `conveyor.sh control release <issue>`, the loop picks the issue again and starts from that kept work. This is
  the Board's **Hold**.
- A parent issue keeps a large piece of work as one issue. Its parts are its GitHub sub-issues, and each part is an
  issue with its own number and its own card. The loop never picks an open issue that has sub-issues. At each check,
  the loop closes an open parent when each of its parts is closed or landed on main with every Done-when item met, with a comment that names them
  and says which landed. This is the same with the rule **Push on landing** on or off. If the rule **Split large
  issues** also split the parent into slices before it got its parts, the parent stays open and held until each of
  those slices has ended too.
  `conveyor.sh parts <parent> <issue>...` attaches the issues as sub-issues of the parent. You can also attach them on
  GitHub. `conveyor.sh parts <parent> --new <title> <body> <title> <body>...` files each part as a held GitHub issue,
  in the order given, also when the rule **Skip GitHub issues for** is on for Foreman orders. Each part after the
  first gets a line `Depends on: #<the part before it>`, and all of them are attached to the parent. Each body needs a
  `## Cause` section, as a Foreman order's does, and a body with a `## What to build` section needs a `## Design`
  section. Each body also needs one `## Done when` section with a `- <item>` bullet. The command checks every body
  before it files a part, so a body that fails a check files no part. The Foreman's `foreman.sh ask <project> parts
  <parent> --new ...` refuses a body with no `## Done when` section before it runs the command: it names the part, ends
  with exit 2, and files no part. The Board and `/pulse` get the parent of each issue in the queue, on the belt and in Needs you, and one
  entry for each parent with its parts done (closed, or landed and not pushed) of all and its parts on the belt.
- `conveyor.sh control guard-5h <1-100|off>` sets the five-hour Claude usage guard. For example,
  `conveyor.sh control guard-5h 80` pauses new picks at 80% even if the weekly guard is off.
  Use `conveyor.sh control guard-5h off` to turn it off. Set the weekly guard with `conveyor.sh control guard <1-100|off>`.
  Set the Codex usage guards with `conveyor.sh control codex-guard <1-100|off>` and
  `conveyor.sh control codex-guard-5h <1-100|off>`. Both are off by default.
- `conveyor.sh control account-order <claude|codex> <default|name>...` sets the ordered account pool for a CLI
  (`default` stands for the host's default login), and `account-order <claude|codex> --clear` clears it. Empty lists,
  duplicate names, and unlisted accounts are refused. `conveyor.sh control account-policy <json>` updates `accountOrder`,
  `account`, `reviewAccount`, `guard`, `guard5h`, `codexGuard`, and `codexGuard5h` together as one compare-and-swap
  operation (`{"expected": {...}, "set": {...}}`). It changes nothing and exits 3 when any field in `expected` no
  longer matches the stored record.
- `conveyor.sh control pause [--for <duration> | --until <UTC|HH:MM>]` pauses new picks until you resume or until the
  set time passes (`conveyor/README.md`, Control). `conveyor.sh control` with no action prints the control record. Its
  other actions (cap, order, rules, models,
  the judge, accounts, the dependency guard, the push check) are in `conveyor/README.md`, Control. When an action
  succeeds, it prints one line on stdout, `conveyor: control <action> <arguments>: saved`, and exits 0: for example,
  `conveyor.sh control hold 12` prints `conveyor: control hold 12: saved`. A hold or release of card IDs alone prints a
  line for each card instead. A list of issues and card IDs together prints the one line. A note, such as the line
  of a hold on an issue with a card in flight, goes to stderr. Run `conveyor.sh control` after it to see the record.
  A refused action prints nothing on stdout: its error is on stderr.
  `control order <issue>...` sets the whole order list, in the order given: it replaces the list, so give every
  issue that is to stay on it. With no issue, it is refused. `control order --was <json list> <issue>...` changes
  the list only when it holds the pins in the JSON list (each a string) now; else it is refused and the list stays as
  it was. Each order the Board sends, and its Undo, sends it. `control unpin [--was <json list>] <issue>...` takes issues out of the list (with `--was`, only when the list matches now).
  `control order` takes issue numbers and card IDs. Ready issues and ready cards in the list start first, in the
  order given. A card also takes the place of its parent issue, or of the umbrella of that parent: an umbrella issue in
  the list puts its split parts and their follow-ups there. Then the other cards with no GitHub issue start, then the
  other issues. `control unpin` takes an issue number or a card ID. Any other word is refused, and the order
  stays as it was. An order wakes the running loop, as a hold or a release does. The loop
  starts none of the cards it chose in the old order. A pick that reads the new order chooses again.
  The loop can start a card in the new order at once. With
  no wake, the loop fills every free slot.
  `control rules` takes three review rules. Each one you set wins over the pack's value: the pack's
  `review.maxReviews`, `review.minReviews` or `review.minorStop`. When neither sets it, the default holds.
  - `reviewsmax=<1-50>` sets when Conveyor stops fixing P2 and P3 findings. The default is 3.
  - `reviewsmin=<1-50>`: the least reviews a card with findings gets. Until then, a review whose findings are all
    new and all P2 or P3 does not end the reviews: the card gets a fix round and another review. A clean review
    (`GO`) always ends them. The default is 1. A value over the `reviewsmax` in force is refused with
    `control rules: reviewsmin <n> is more than reviewsmax <m>`, and a `reviewsmax` under the `reviewsmin` in force
    is refused the same way. The pack check refuses a `review.minReviews` over `review.maxReviews`. When this command
    does not set `reviewsmax` and a pack change puts `review.maxReviews` under `reviewsmin`, the reviews use that
    `review.maxReviews` as the least too. The other rules stay as you set them.
  - `minorstop=on|off`: whether a review whose findings are all new and all P2 or P3 ends the reviews once the card
    has had `reviewsmin` reviews. On, the default, the card lands and files each `harm` finding as a follow-up
    (non-harm findings go to their list). When no other stop applies (such as `reviewsmax`), a review with a `harm` P2
    still gets one fix round per card while the build session is warm. Off, the card gets a fix round and another
    review, until `reviewsmax`.

  The Board sets the three rules in the **Reviews** part of the Rules tab's **Models & AI** group, and a preset can
  hold them ([The Rules panel](board.md#the-rules-panel)). The last row of that part, **Why the last 50 cards stopped
  reviewing**, shows why the reviews ended for each of this project's last 50 cards that ended them, one count for
  each reason: a clean review (`go`), minor findings (`new-p2`), the `reviewsmax` limit (`max-reviews`), a repeat
  finding (`repeat`), and a conflict or test fix (`rebased`, `test-fix`, `lint-fix` or `land`).
  `control rules quiet=<HH:MM-HH:MM|off>` sets or clears recurring UTC quiet hours (`rules.quiet`). Start and end must
  differ, and overnight wrap windows such as `22:00-06:00` are supported. During the window, new picks wait and the
  loop reports `paused by quiet hours (until <HH:MM> UTC)`, while running cards finish. Picks resume when UTC time
  leaves the window.

  At `reviewsmax`, Conveyor applies the usual filing rules to open P2 and P3 findings. It keeps fixing
  P0 and P1 findings and reviewing the fixes. It also reviews later changes that need a review,
  such as a merge or test fix. With the defaults, the first review whose findings are all new and
  all P2 or P3 ends the reviews. When no other stop applies (such as `reviewsmax`), a review with a `harm` P2 still
  gets one fix round per card while the build session is warm
  ([When the fix loop ends](cards.md#when-the-fix-loop-ends)).

## Every command `conveyor.sh` takes

`conveyor.sh` is the `conveyor/conveyor.sh` of the release setup installed ([Install](setup.md#install)). Run it in
the project's checkout. If you run it outside a git checkout or inside an install folder, it stops with exit 1 and says
it cannot find the project's main checkout. `version`, `login`, `account`, `help`, and `completion` run before checkout lookup, handoff checks,
and state folder creation, so they work outside any git checkout and create no state files.

- `help` (also `-h`, `--help`, or no arguments) prints a grouped summary of commands from `conveyor.sh`'s command table and exits 0.
- `help <command>` (also `<command> --help`) prints the exact usage lines for that command, a short description, and a pointer to `docs/commands.md`. It exits 2 for an unknown command. `release`, `gh-write`, and `foreman` keep their own `--help` handling, so use `help <command>` for them.
- `completion <bash|zsh>` prints a bash or zsh completion script to standard output and exits 0. Run `eval "$(conveyor completion bash)"` or `eval "$(conveyor completion zsh)"` to enable it in your shell, or save the zsh output as `_conveyor` in a directory on `$fpath`. The script completes public top-level commands, `control` actions, `preset` subcommands, `lane` subcommands, and `login` CLIs. Inside a Conveyor checkout, it also completes active and blocked issue numbers and card IDs for `retry`, `shut`, `unblock`, `decide`, `control hold`, `control release`, and `control now` using `conveyor status --json` with a short timeout. It exits 2 for any other shell name.
- `version` prints this copy's version and commit.
- `login <claude|codex|opencode|agy|gh> [--account <name>]` starts each CLI's interactive sign-in with inherited stdio: `claude auth login`, `codex login`, `opencode --standalone auth login`, `agy`, or `gh auth login`. With `claude --account <name>`, it reads the account's `configDir` from the host file (`~/.config/conveyor/host.json`, or under `$XDG_CONFIG_HOME`) and sets `CLAUDE_CONFIG_DIR`. With `codex --account <name>`, it rejects reserved names (`default`, `review`), signs in with `-c cli_auth_credentials_store=file login --device-auth` in an empty staging directory, promotes the verified `auth.json` (mode `0600`) into a mode-`0700` credential-only directory (default `~/.codex-<name>`), and registers the account in `codexAccounts` in `host.json` under `host.json.lock`.
- `login start <claude|codex|opencode|antigravity> [--intent add|reauth] [--account <name>] [--json]` starts a detached sign-in worker under `login.lock` (one active job per host). `login status [--job <id>] [--json]` returns the current job state and recovers a dead worker safely. `login code --job <id> [--json]` reads a single-line pasted code from stdin and sends it once through a mode-`0600` FIFO. `login cancel [--job <id>] [--json]` stops an active job unless it is already committing credentials. `login pty --job <id> [--cols <n>] [--rows <n>]` runs `opencode --standalone auth login` in an ephemeral private PTY and removes OSC52 clipboard sequences from output.
- `account list [--json]` lists the host's accounts and their active runtime marks without printing email addresses. `account remove <claude|codex|opencode|antigravity> <name> [--json]` refuses `default` and refuses removal while any registered project or active or resumable card references the account, naming the affected projects. It fails if a project cannot be inspected, updates `host.json` under `host.json.lock`, and keeps the credential directory on disk.

A command started from an older engine copy that has this check runs on the copy the project runs: the pack's
commit, the checkout's `conveyor/conveyor.sh` when the pack has no `plugin` setting, or the commit and checkout of the
running loop. A plugin copy with no commit of its own counts as older than any commit. If the pack's commit or the
loop's commit is not installed, the command changes nothing. An older installed copy names both commits. A plugin copy
with no commit of its own names only the project's commit and tells you to run `/conveyor-belt:setup`. If the pack has
no `plugin` setting, the checkout has no `conveyor/conveyor.sh` and no loop runs, the
command runs on the copy it was started from. `install`, `take`, `install-service`, `setup`, `doctor`, `board`, `run`, `serve`, `machine`,
`machine-restart` and `state-dir` choose or start their engine themselves, so they always run on the copy they were
started from. `self-update` manages machine-wide update policy, cached upstream checks, local status and the version catalog, so it also runs on the copy it was started from. An older copy without this check runs its own code on the project's state, so start each command from
the copy the project runs.

The loop:

- `run [--only <issue>[,<issue>...]] [max-cards]` runs the loop in the foreground until nothing is left to pick. It
  starts at most `max-cards` cards. With `--only`, it builds those issues and the follow-ups filed from them, and
  the open parts of a parent among them, and `max-cards` is how many build at once.
- `serve` runs the same loop with no end, for one project.
- Every 30 seconds the loop checks for stuck cards and cards whose process is gone.
  It runs Self-heals and other side jobs once a minute and the archive once an hour.
  The loop can start cards while these jobs run.
- Each project reads GitHub's open issues in the background. The pack's `tunables.poll` sets the seconds between
  the starts of reads, and `tunables.idle` sets them at idle. The reader can start sooner for the next sample.
  A release, `control now` or an issue filed through Conveyor wakes the reader. GitHub's rate limit can delay
  the read. Before an empty pick ends a `run`, Conveyor checks a list read after the run started and its last
  card ended. Conveyor can start cards from the saved queue at any age. If the queue is missing or
  unreadable, Conveyor reports that it waits for the first read.
  Conveyor checks a fresh answer from GitHub before it closes a parent issue. A read that began before you
  released an issue cannot put it back on hold for an edit.
- When an event or clock wakes it, the loop starts a card in each free slot, up to the number of cards at once (`conveyor.sh control
  cap`). It stops at the first pick that starts no card, and tries again at the next check. A hold, a release, an
  order, the end of a card or a new card that is not held wakes it. The loop then starts the cards it had already
  chosen, in free slots, and stops. After an order, it starts none of them, but it can still start a card in the new order. Cards that `control now` added start first. When `control now` names an
  issue missing from the saved list, the loop can still pick other ready issues. Conveyor can pick that issue once the reader
  saves a list that includes it.
- `machine` runs the machine's one Conveyor, a loop for every record of the host file.
  `machine pause [--for <duration> | --until <UTC|HH:MM>]` and `machine resume` pause and resume every project.
  With `--for`, give `<N>m` (1 to 1440) or `<N>h` (1 to 168). With `--until`, give a UTC time `YYYY-MM-DDTHH:MM:SSZ`
  within 7 days, or `HH:MM` for the next UTC time of that clock hour. A timed pause writes `pauseUntil` in the host
  file. Plain `machine pause` and `machine resume` clear `pauseUntil`. Once that time passes, the machine's Conveyor
  clears `mode` and `pauseUntil`, resumes, and logs `conveyor: timed pause ended at <time>; resuming`.
  `machine daylimit <1-100000 | off>` sets the all-projects daily
  dollar limit, `dayUsd` in the host file ([The host file](setup.md#the-host-file)). `off` sets it to 0. `machine-restart` restarts the machine's service once no project
  has a card or release run in progress ([Run](setup.md#run)).
- `why <pid | name>` names a process, its parents, and the card, step and project it belongs to, or says that no card
  owns it. `work` lists the busy processes by card and step, the heaviest first, then the busy work that no card
  owns. A closed card's processes show as left over, with the command that stops them. Both take `--json`
  (`conveyor/README.md`, Why the machine is busy).
- `perf --json` prints the machine's load now and the processes that use it most, as one JSON object. `perf --sample`
  records the same readings in `perf.jsonl` in the state folder, with a tuning marker line first on Linux when a checked
  setting changes. `perf --range <5m|1h|24h|7d> --json` adds the readings of that range, including `fixRoundsBySession`
  and `buildsByPrompt` (`conveyor/README.md`, Why the machine is busy).
- `tuning --json` reads the settings of this machine that slow down tools, hooks and tests, and prints them as JSON.
  It only reads: it changes no setting and makes no model call. Each item says what it found, what the change gives,
  its risk, its badges (`needs sudo`, `reboot`, `security`, `battery`) and the steps that make the change. A trade-off,
  such as `/tmp` in RAM, CPU mitigations off or App Nap off, is never checked by default. On Linux it reads the Linux
  settings too, and on macOS the macOS settings.
  It also checks the size of the instruction files in the main checkout, as advice that is never checked by default: a
  `CLAUDE.md` of 200 lines or more, project `AGENTS.md` files that together are near `project_doc_max_bytes` in the
  Codex `config.toml` (the global `~/.codex/AGENTS.md` is not counted), and an Antigravity rule file over 24000 bytes
  after its `@[label](path)` includes are put in. For a trusted project, the Codex check also reads
  `project_doc_max_bytes` from each `.codex/config.toml` of the project, and the one nearest the checkout wins. A plain
  `@path` link is not counted. The Antigravity check reads `AGENTS.md`, `GEMINI.md`, `.agents/AGENTS.md`,
  `.agents/GEMINI.md`, `.agents/rules/*.md` and `.agent/rules/*.md` from the repository top down to the checkout, and
  the global rule files under `~/.gemini`. It counts a file in a `rules` folder only when its frontmatter has a
  `trigger` that Antigravity knows, as Antigravity drops any other. It looks for an include only beside the file that
  includes it, and it does not count the frontmatter of an included file. It names an include that it cannot read,
  and it says that it does not add the rule files together. With the checks that found nothing to change, it shows the card rules and the brief of the last card in
  bytes, each one apart. It also shows the files that make the card rules: the core rules, the pack's
  `card-rules.md` and the area rule files.
- `bench drift [<engine commit>]` compares the cards that ran on an engine commit with the cards that ran on the
  commit before it: tokens, minutes, reviews to land, fix rounds, blocks and waits (the [drift watch](benchmarks.md#drift-watch)).
- `bench swe <n>` runs the first n tasks of SWE-bench Verified through Conveyor, n from 1 to 500, and the official
  harness grades them. `--arm <arm>` builds them with another arm, such as Codex alone or Claude with a plugin; give it
  more than once to compare arms on the same tasks. `--engine <version>` builds them with an earlier release or a
  commit, `--solo` with Claude alone. `bench swe arms` lists the arms and the state of their preflight, and
  `bench swe arms check <arm>` runs a preflight. `bench swe stop` ends a run, `bench swe results` shows every arm's and
  version's results side by side, and `bench swe diff <A> <B>` says why two arms or versions differ
  ([Benchmarks](benchmarks.md)). `bench swe history` prints every run with each arm's figures and the state of every
  arm, and `bench swe show <run>` prints one run's tasks by arm, both as JSON, for the Board's Benchmarks tab.
- `install-service` installs `machine` as the machine's service.
- `board` installs the [Board](board.md#install-the-board) as a user service, for the project of the checkout it runs in.

Cards:

- `parts <parent> <issue>...` attaches the issues as GitHub sub-issues of the parent. `parts <parent> --new <title> <body>...` files the parts in order, each held and each waiting on the one before it, and attaches them ([Issues](#issues)).
- `planissues <plan-file> [--mockup <file | ->] [--umbrella] [--filed <n>[,<n>...] | --check] <title> <body> [<title> <body>]...` files the issues of an approved plan, held, in the order given, with no type label unless a body's `Labels:` line names it; that line can also name the area label ([Foreman](foreman.md#filing-a-plan)). It files nothing when an item of the plan is in no body and not in the plan's `## Not filed` section, when a body has no `Benefit:` or `Guards:` line, or, in a public repository, when the privacy check flags a title or a body. With `--mockup`, it also files nothing when a mockup line that draws a control is in no body's `Mockup lines:` range and not on the plan's `Mockup not built:` line ([Foreman](foreman.md#filing-a-plan)). With `--mockup -`, it reads the mockup from stdin. The Foreman runs it as `foreman.sh ask <project> planissues <plan-file> --mockup <file> ...`, which sends the mockup from the Foreman's machine. With `--check`, it makes each check, files nothing and writes nothing to GitHub. With `--filed`, the numbers are the issues filed before for the first titles and bodies: it makes each check of all of them except the Data and Chain checks, files only the issues after them, and reads each `Depends on: @<k>` line as those numbers. A body with a `Mockup lines:` line outside a fenced code block needs `--mockup`. If another plan's HTML file stops `foreman.sh ask`, open this plan in the same session, ask the owner in the picker "Does the plan `plan.md` have no mockup?" with the actual file name and retry after a Yes.
  With `--umbrella`, give 2 to 40 issues. Conveyor attaches issues 2 through the last as sub-issues of the first.
  When the project's issue tracker has no sub-issues, as Local Markdown, it refuses `--umbrella` and files nothing.
  If you resume with `--filed`, the first number you give is the umbrella. Conveyor closes it when all its children land.
  If Conveyor refuses the plan before filing any issues, correct the plan or command. There are no children to attach.
  Without `--umbrella`, `planissues` leaves the issues separate.
- `retry <issue>` gives a blocked card back; with `--fresh`, its next card builds from nothing. `shut <issue>` stops an open card and shuts it, or shuts a blocked card, with the reason "shut by the owner": the loop does not pick the issue again until you run `retry <issue>`, or release the issue with `control release <issue>` when it is held. The Board's Close closes the issue, then runs `shut <issue> --closed`: the loop picks the issue again after it is opened again, unless the control record still holds it. Close leaves a held issue held, so when you open it again, also release it with `control release <issue>`. `unblock <issue> --hold` holds a
  blocked card's issue and keeps its work. A main-red fix
  card has no issue. It shows as "Main is red (<commit>)". A card from the Tests page with the Rules tab's Tests page
  actions On (Skip GitHub issues for) has no issue too. It shows as "Tests page: <file>". For these cards, use
  `retry <card id>` and `shut <card id>`. When you shut a main-red fix card, main stays red: the cards that wait for
  main go on waiting until main changes. `retry 0` lists the blocked ones by card id. `control release <card id>`
  releases such a card that started held.
- `land-branch <branch> [--lint-policy yes]` lands a branch's tip as one card, reviewed and tested as any card. A branch named as a card
  id (`c<time>-<project>-<issue>`) lands as that issue. Conveyor reads the issue from the tracker again
  before review. If the read fails, the card stops. A branch named as the card id of a split part
  (`c<time>-<project>-0`) lands as that part: when its card lands, the part counts as landed, and the umbrella closes
  when each part is landed. This is how to land a part by hand after its card blocked or was shut. The review holds the
  branch to the part's own Done-when items. While the part's own card is open, or after the part has landed,
  `land-branch` refuses the branch. A branch named after the current blocked fix card for a red main takes over
  that repair. If a case on its list still fails on main and on the branch, the new card gets a fix round or
  blocks if it has none left. The wait notice names the new card. If it blocks, `retry <card id>` gives the repair
  back with its patch and any approval you gave it. The next card works from the list of failures on main.
  Other branches land as issue 0, also when the name has a
  number in it. Such a card shows as "Branch: <branch>". A blocked card of issue 0 is closed with `shut <card id>`. Its
  kept patch stays, and its branch is not changed. `retry <card id>` gives it back: the loop picks it again, and its
  next card starts from its kept patch. Its text has the commit messages up to the tip that `land-branch` landed, so a
  later commit's `Depends on:` line does not hold it. When `land-branch` landed the card before it kept that tip, or git
  no longer has that tip, `retry <card id>` and Approve refuse the card and name `retry <card id> --fresh`, which lands
  the branch's tip now. When the branch is gone too, they still refuse the card: put the branch back before `--fresh`,
  or shut the card. With no kept patch, the card starts from the branch's tip. A card that lands
  the fast lane's change is given back on the owner's command only, as `land-branch` lands it. When the branch's
  change is already on main, Needs you says so. With `--lint-policy yes`, you approve the lint policy files that the
  branch changes at that call, so the card does not stop for your yes to them ([Lint](cards.md#lint)). Give it only
  for a change that you asked for.
- `control [<action>]` changes the control record. `control depends` edits a `Depends on:` line on GitHub or on a queued split part.
  `control card <issue> ...` sets an issue's own builder, reviewer and judge, and `control card <issue> pick` asks the
  judge to choose them ([Configuration](configuration.md#settings-for-one-card)).
  `control heals check.first|check.second [<cli>] <model> [<effort>]` sets the model of the first or second reader of
  `heals check`. Every installed CLI and model can be used; if you leave out `<cli>`, Conveyor resolves it from the
  catalog or by prefix (`claude-`, `gpt-`, `opencode:`, `gemini-`). A model that has no resolvable CLI, an
  uninstalled CLI, or an effort that its CLI does not take is refused with the reason, and nothing changes.
  When `opencode` is on PATH, an OpenCode model set with an effort, or with no effort when the host's OpenCode list
  does not include it, runs one OpenCode check first, as an OpenCode builder seat does. An effort or model that
  OpenCode refuses is not saved. A listed model with no effort, or a host without `opencode` on PATH, runs no check. With no effort, Claude and Codex run at medium, OpenCode runs with no variant
  and Antigravity uses the model's own effort. `control heals check.first
  default` takes the setting off, and the reader runs on its default model again.
  `control heals fix.fixer|fix.judge|fix.second [<cli>] <model> [<effort>]` sets the model of a step of `heals fix` in the
  same way. `control heals
  fix.fixer default` takes the setting off, and the step runs on the pack's `heals.fix.fixer` again, or on its default
  model when the pack sets none. On the Board, the five **Self-heals** rows of the Rules tab (**Models & AI**) send
  `control heals` for each step when you click **Save**, and **Undo** restores the previous step setting
  ([Board](board.md)).
  `control model|reviewer|judge|tests|fix|test-fix <cli> <model> [effort]` sets a seat on claude, codex, opencode or antigravity.
  When `opencode` is on PATH, an OpenCode builder, fix or test-fix seat set with an effort, or with no effort when the
  host's OpenCode list does not include the model, runs one OpenCode check first. An effort or model that OpenCode
  refuses is not saved. A listed model with no effort runs no check
  ([OpenCode builder](../conveyor/README.md#opencode-builder)).
  With no effort, `agy` uses its default for the model. An antigravity build runs `agy -p` in the card's worktree.
  A review and its judge run there too. A `testaction judge` or `testaction explain` runs in a copy of main. A
  `control card <issue> pick` call or a split check runs in a scratch folder. A build ends at the pack's
  `tunables.buildTimeout` setting. A review, a judge call and a test action on antigravity can only read and search
  files.

Tests:

- `full-test` runs the full test suite on main: the pack's `test.full`, or each test file through `test.fileCommand`
  when the test cache is on and `test.fullPerFile` is not `true`. `full-test push` runs it and pushes what landed when
  it is green. When that push stops before it starts, the run shows why this push stopped, not an older push failure.
  To push over a red run, use `push-anyway`. `full-test push` leaves out the test files that `push-anyway` skipped and no
  landing changed since. It gives `test.full` their list, as the test cache does. When `test.full` runs them all the
  same, their failures are listed and do not hold the push. `full-test --no-cache` and
  `full-test --no-cache push` run each other test file, also the files that the test cache or an earlier green run keeps
  ([The test cache of the full test suite](configuration.md#the-test-cache-of-the-full-test-suite)). A run goes on
  when the command that started it ends. `full-test stop` stops the run, its test command too, and records it as
  stopped by the owner. The run's log then names the processes it ended (`told to end: ending <pids>`, or
  `told to end: no child found`) and says when they have ended.
- `push-now` pushes what landed as Conveyor pushes each card when the rule is On, with no `test.full` run: the test
  files changed by the landings and those that failed in the last push run first when `push.check` or Push after a combined test run is on (plus linked test files for cards without an issue that left their tests to the push), then the project's
  pre-push hook. When Push after a combined test run is on (`pushbatch`) and `pushbatchtests` is `all`, every test file of
  the commit runs instead,
  except the runners of the whole suite. It refuses when nothing waits for a push or a full test run is under way. When
  nothing waits for a push but landed cards whose commits are on the remote's default branch have no pushed line (a
  push failed after the commit reached the remote, then the pull request was merged), it marks those cards pushed, with
  no push, and says how many lines it wrote. In that case, if GitHub does not list the merged pull requests, `push-now`
  refuses and says so. When a commit waits to push, `push-now` starts the push in the background and returns success at
  once. If GitHub does not list the merged pull requests then, no push starts, and the background job writes that
  refusal to `pushnow.log` and the last-push record. If Conveyor cannot write an issue reference in the pull
  request, the failed push record names the card and gives the error. Use `push-now` for
  a small change. Use `full-test push` when the whole suite must pass first.
- `push-anyway [--at <commit>] [--by <who>] [--why <text>]` pushes what landed now and runs no test file. Use it when a push runs its tests,
  looks for the landing that broke a test, or failed. It ends a push that runs first, as `push-stop` does. The loop and
  its cards go on. It also ends a push whose pre-push hook still runs, and a full test run that Push landed started. When
  `git push` sends the commits already, it waits for that push. It does not run the project's pre-push hook.
  - `--at` names the newest landed commit that you agreed to push. When more cards landed after it, nothing is pushed,
    and the command gives their number. The Board and Pulse send the commit that they show.
  - Two checks run first, and no option skips them. The privacy scan reads the files that the push changes and each commit
    that it sends, so it also finds a private name that a later commit removed. It finds a private name from your terms file in a file
    marked `linguist-vendored` too, which a release passes over. When the commit holds Conveyor itself, its
    engine must start and answer one command. A push that removes `conveyor/conveyor.sh` fails this check. When a check
    fails, nothing is pushed, and the reason names the file or the command.
  - It works only with one address for fetch and push. When `git remote get-url --push --all` gives more than one address,
    one that git does not fetch from, or a relative path, it stops no push and sends nothing, and it gives the reason. Use
    `push-now` then. When the address changes after the privacy scan, it sends nothing, and the push line gives the reason.
  - When it cannot fetch the remote's default branch, it stops no push and sends nothing, and it gives the reason.
  - It refuses with exit 2 when nothing waits for a push, while a release runs its test suite, and while a different
    `push-anyway` runs. It says which.
  - The test files that failed, also in the last full test run, and those that did not run stay on record for that commit,
    with who pushed. The record covers the tests that Conveyor itself runs before a push and the full test run of Push
    landed, and a test that only a pre-push hook runs is not in it. Their fix card goes on. The next push does not run them or wait for them. When a landing changes one
    of them, the next push runs it again, also with **Test before a push** Off or `push.check` false. The next release runs
    them all, also when an older full test run or the test cache has a pass of them. After a full test run on a commit with
    that push passes a file, pushes can run it again. A later landing that changes the file still makes the next push run
    it, until the test suite of a release passes it. The record keeps the file and who skipped it.
  - The next pushes give the pre-push hook the list of these files, which the hook must not run. It is the list that
    `test.fullPerFile` gives a full test run, and its text in `conveyor/schema/pack.schema.json` names the variable to
    read. When the hook's own text does not name that variable, or when the hook fails in these files alone, the push goes
    on without the hook, and so without its other checks. Such a push needs the two checks of `push-anyway` and its one
    address. When one of them fails, nothing is pushed, and the push line gives the reason. This ends when a landing changes each of these files or a full
    test run passes them. Until then, Conveyor runs the push's own test files first, also with **Test before a push** Off,
    and the push log says that no hook ran.
  - The landed cards and the landing pull request say "Tests skipped by the owner" or "Tests skipped by the Foreman".
    `--by` names who pushed, and `--why` gives the reason. The Foreman must give `--why`, and is
    refused with exit 2 unless the last push failed on a test file in Conveyor's own push tests. A pre-push hook that
    failed or timed out does not count, whatever it printed, and nor does a `push-anyway` that failed or a push with no result in the card records. The command looks again after
    the push that runs has ended ([when the Foreman can use it](foreman.md#standing-yes)).
- `push-stop [--job <id>] [--why <text>]` stops the push that runs: the loop's, a `push-now` or the push
  of a full test run. It ends the push and each process that the push started. The loop and its cards go on. It frees the test slots, removes the
  worktrees of the push, and records the push as stopped, with who stopped it and the reason you give. It blames no
  landed card and makes no fix card. Before it signals a process, it checks the process number and start time.
  - It refuses with exit 2, gives the reason and stops nothing when no push runs, when the recorded process is gone, when
    `git push` to GitHub has started (the pre-push hook runs inside `git push`), or while the push writes its result or
    a fix card.
  - A stop by the Foreman needs `--job <id>` and `--why`. It stops only the push with that id (`pushing.job` in
    `conveyor.sh health`). Each push has its own id. When a different push runs, the command refuses with exit 2. A
    command with `--job` counts as the Foreman's.
  - While the standing kind [`push-stop`](foreman.md#standing-yes) is off, the command refuses each stop by the Foreman
    with exit 2. It also refuses one whose reason holds a word of `auto.reserved` or an item of your profile, and names
    it. You can still run `push-stop` yourself.
  - Each stop by the Foreman writes its reason to the ruling log as `push-stop`, before it ends the push. When that
    write fails, the command stops nothing and ends with exit 1.
  - When main has moved since the stopped push, the loop starts the next push at once. When main has not moved, the next
    push waits for the time in the pack's `tunables.pushRetry`, counted from the stop. The rules that hold a push still
    apply. The next push runs the same tests as it would without the stop.
- `pr merge` merges the open pull request of Land as `pr` now, with a merge commit, whatever the rule Merge PR says
  ([Merge PR](configuration.md#merge-pr)). Manual `pr merge` is never blocked by `push.ci`. It fails with GitHub's reason when GitHub refuses the merge. When no pull
  request is open and the last one is merged, it says `pull request #<n> is already merged (<time>, by <who>)` and
  does not fail. `<who>` is the Merge button, the loop, the release, or GitHub when it was merged on GitHub.
  `pr merge <n>` merges only pull request `<n>`. When a different pull request is open, it merges nothing and fails.
  The Board's Merge and the pane's Merge send the number of the pull request that they show.
  When GitHub's limit for the account refuses the merge, the reason starts with `GitHub's limit for this account is used
  up; it resets at HH:MM`. `pr merge <n> --time <zone>` gives that time in the time zone `<zone>`, such as
  `America/New_York`. The Board's Merge sends the time zone you chose in Account & Security. With no `--time`, the time is in the zone of
  the machine that runs Conveyor.
- `lint` runs the pack's lint commands ([Lint](configuration.md#lint)) on the worktree it is called in. It reads the
  worktree as `git add -A` would stage it, so it sees an edit that is not staged and a file that is not tracked. It
  does not stage them and does not change the worktree or its index. It does add the content of the changed files to
  the repository's objects, as `git add` does. The change is from the commit the worktree is on. It prints each command's
  result: `pass`, `findings: <n>`, `skipped: missing <tool>`, `execution error: <why>` or `no files`. A command that
  has files to check, but whose trigger file main added after the commit of the worktree and the worktree does not
  have, is `skipped: missing <file>` with the rest of the reason that [Lint](configuration.md#lint) gives. Then it
  lists the findings that fail the check and make it exit 1:
  - Findings on lines that the change added or changed, except a `complexity` finding on a changed line of a file that
    the base commit has (the next item covers those). A `complexity` finding in a new file always fails.
  - A `complexity` finding on a changed line of a file that the base commit has, when the command has no
    `ratchet: false`, the engine saved the base commit's complexity list for the current base commit and `lint` field,
    no trigger or `lint.policy` file changed (and the pack's `lint` field did not change), and the base list does not
    have the same finding in the lines the hunk replaced.
  - Under the same conditions, a `complexity` finding on a line that the change did not touch, when the base list does
    not have the same finding on that line. An example is a function header when the change pushed the body over the
    limit.
  - Every finding of a command with `ratchet: false`.
  - In a card's worktree, any finding on any line that the card's lint gate reported on the change and that is still
    there.

  A `complexity` finding on a changed line of a file that the base commit has stays under "The gate decides these" and
  does not change the exit code when the gate did not report it and the base list has the same finding, is missing,
  cannot be read, or is for another base commit or `lint` field, or a trigger or `lint.policy` file changed (or the
  pack's `lint` field changed). Other
  findings on lines the change did not touch are only counted, as is a `complexity` finding on such a line in these
  cases. It exits 2 when a command ends in an execution error and
  no finding made it exit 1.
- `precheck [<issue> <reply file>]` runs the pack's `test.checkCommand` in the current worktree. It checks
  the commit trailers that the pack's `commit.trailers` requires of the
  files the change adds, and, with an issue number and a file that holds the reply so far, the form of the reply's
  `## Done when` section. When that reply ends with a `DONE-OUTSIDE` line, it lists each path the line names that is not
  under `conveyor/state/` (a file name with no folder too) and is not an issue comment's link. When the line has an
  evidence part (`; evidence:`), the precheck reads only the paths, issues and comments after it. It reports when the line
  names no path in `conveyor/state/` (a state file, or the state folder itself), no issue as `#<number>` and no issue comment: the review of the line can read only those. It also lists the lines of the pages that the change does not change (the `.md` files under
  `docs/` and each `README.md`, except pages under `docs/releases/`) that name a function, command, pack setting or rule key that the change removes or renames, as
  `<page>:<line>: names <name>, which this change removed`. When another pack setting has the same key as the removed
  one (the `on` of each test rule), the name is the full name of the removed setting, such as `test.rules.on`. For a field of a list
  item, such as the `on` of each rule (`test.rules.list.on`), it also lists the lines that name the field as code
  (`on` in backticks, or `"on"`) in a section that names its parent setting (`test.rules`). It lists a command or pack setting that the change adds
  and that no page names as `<name>: no page names it`. A reply line `Docs kept: <page>:<line> <why>` (or
  `Docs kept: <name> <why>`) keeps that hit off the list. Later fixes in the same worktree keep the answers from
  earlier sessions. Precheck prints each failure and exits 1. With none it prints `precheck: passed`. It exits 2
  when a check cannot run. A session runs it before it ends, so a failure is mended in that session.
- `size --list` prints the files that have more lines than the limit of a size entry in the pack's lint commands
  ([The size entry](configuration.md#the-size-entry)). It prints one path a line, from the top of the worktree it is
  called in. It reads that worktree as `conveyor.sh lint` does, so it sees an edit that is not staged and a file that
  is not tracked. It does not read the exempt file, so it also prints the files that the exempt file names. To make
  the exempt file, send its output to that file. It changes nothing.
- `main-test` runs the whole test on main when one is due (the pack's `test.main`). It runs also while the rule
  `rules.nightly` is off. That rule only stops the loop's own nightly runs (`conveyor.sh control rules nightly=on|off`).
- `survey` files the weekly or monthly test-speed survey's issue when one is due (the pack's `test.survey`). The
  survey is off by default. Turn it on in the Board's Test settings, Test-speed survey, or with
  `test-settings survey weekly` or `test-settings survey monthly`.
- `flaky add <case> <source> <note>` adds a flaky-test entry. `flaky off` adds one and files no issue.
- `tests record <results file> [--sha <commit>] [--note <text>]` records the results of test files that you ran
  yourself, so that the Tests page counts them as run. Each line of the results file is
  `<test file><TAB><ok | fail>[<TAB><clock seconds>[<TAB><CPU seconds>]]`. The commit is the head of main when you
  do not give `--sha`. The command adds one run to `suiteruns.jsonl` in the state folder. It writes nothing and
  names the line when a line has a different form, when a result is not `ok` or `fail`, or when git does not list
  the file at the commit. The Tests page shows such a run as "run by hand".
- `tests run <test file>...` runs each test file that you name, one at a time, with the pack's `test.fileCommand` on
  a test slot, on the head of main. Then it records the results as `tests record` does: `ok` when the file passed,
  else `fail`, with the times its runner gave. It runs no file that the pack marks `wholeOnly`, and says so. It runs
  nothing when you name more than 400 files, a path that is not a test file of main, or a file two times. When a file
  cannot run at all, for example when the test temp space has no room for it, it stops there and records only the
  files before it. When you stop the command (Ctrl-C, or a TERM signal), it stops the file that runs and records only
  the files before it. It exits 1 when a file failed, did not run or was stopped.
- `tests spine` shows the Card Spine (the pack's `test.cardSpine`). It prints each file of the Spine with its median
  run time from `suiteruns.jsonl` in the state folder, or "no run on record" when the file has no time there. Then it
  prints the total time and one line of state: "Cards run the Spine", "The Spine is set, but the rule Skip the Test
  step is on: cards do not run it, and the card rules do not name it", or "No Spine is set: a card chooses its
  test files". When the Spine is set and `pipelineFiles` is empty, it adds "The Spine is set, but pipelineFiles names
  no core path: the card rules do not name the Spine". When the total is over 120 seconds and the rule Skip the Test step
  is off, it adds "The Spine takes <n> s: each card's Test step runs it". It changes no project or pack file (if the
  state files or cards folder do not exist yet, it initializes them empty). `conveyor doctor` shows the same two lines, that the card
  rules do not name the Spine, as warnings.
- `tests spine core` shows the core paths of the Card Spine. It prints each path in `pipelineFiles` with the word
  `pipelineFiles` beside it. Then it prints each glob in `areas` whose rule file has the line `Core: yes` in its
  first 10 lines, with that rule file beside it. When no path is core, it prints "No core path: pipelineFiles is
  empty, and no area rule file has the line Core: yes". It changes no project or pack file (if the state files or cards
  folder do not exist yet, it initializes them empty).
- `tests spine add <test file>...` adds each file to the Card Spine and to `pipelineFiles`. It refuses a path that git
  does not track, a file that is not in the newest commit of the default branch, or a file that is not a test file by
  your test patterns. It names the path and changes nothing.
  `tests spine remove <test file>...` takes the files out of the Spine, and `tests spine clear` takes out all of them.
  Each file also leaves `pipelineFiles` when `add` put it there (`test.spinePipelineFiles`). An entry that was in
  `pipelineFiles` before `add`, and each folder, stays. `tests spine add <test file>... remove <test file>...` adds
  and removes in one change: when it refuses a file of either list, it changes nothing. Each path is from the
  repository root. Each change is one
  write of `.conveyor/project.json`, and then the command asks the question of `setup pack-commit`. Add `--commit yes` to commit the pack at once, or `--commit no` to commit nothing.
- `tests reset report` helps you move a large test suite to the Card Spine and the Release Tier. It prints one line
  for each test file that git tracks: its median run time, its runs and failures, the number of cards that changed it
  in the last 90 days, the date of its last change in git, and a class. It reads the newest 400 lines of
  `suiteruns.jsonl` in the state folder, and it changes nothing. The classes:
  - `spine candidate`: a failure in the last 90 days, a median under 20 seconds, and a path that `pipelineFiles`
    holds or that 3 or more cards changed.
  - `release tier`: any other file with a failure.
  - `never failed`: 10 runs or more and no failure.
  - `no run on record`: no run.
  - `too few runs`: 1 to 9 runs and no failure.
- `tests reset plan` writes `.conveyor/tests-reset.plan.json` with four lists. `spine` holds the spine candidates,
  fastest first, 12 at most. `keep` holds the other candidates, the `release tier` files, the files of `test.control`,
  and each file that a kept test file loads (a shell `.` or `source` line, an import or require, or a Python import).
  `remove` holds the `never failed` files. `undecided` holds the files with no run or too few runs, which stay. A file
  that a kept file loads, or that `pipelineFiles`, `test.spineHelpers` or `test.cardSpine` names, never goes in `remove`. You can change
  the lists in the file. With fewer than 3 runs of the whole suite on record, the command writes nothing and says
  "not enough runs on record to judge the test files".
- `tests reset report --board` writes the same report, with the test files that load each file, the plan file and
  the plan file as committed on main with its git blob id and the results of the replay file, to `testsreset.json` in the state folder, for the Board's Suite reset view ([Tests page](board.md#suite-reset)).
  The Board requests a new report when you open the view or return to it from another page.
- `tests reset save <plan json>` writes the plan file from a JSON object with the four lists `spine`, `keep`, `remove`
  and `undecided`, and no other key. The Board's **Save plan** uses it. It refuses, and writes nothing, a `spine` or
  `remove` path that is not a test file that git tracks, a `keep` or `undecided` path that git does not track, a path
  in two lists, and a `remove` path that a kept test file loads.
- `tests reset replay [--last <n>]` checks the plan against past bugs. It takes the newest commits of main whose
  subject starts with `fix` and that change a test file and another file: 30, or `--last <n>`, from 1 to 50. For each
  commit, in a copy of main's head, it reverses the change outside the test files, then runs each test file of the
  commit alone with `test.fileCommand`, 2 at once and 300 seconds at most each. A test file counts only when it
  passes alone on the unchanged head. Each commit gets one class:
  - `caught by the kept set`: a test file fails, and the plan keeps one of the failing files.
  - `missed`: each failing test file is in `remove`.
  - `not shown`: no test file that counts fails.
  - `not replayable`: the change does not reverse cleanly.

  The command writes `.conveyor/tests-reset.replay.json` and prints each missed bug with its test files. It runs only
  the test files of each commit, not the whole suite, so it does not see a catch by another kept file. It does not
  change the plan: to keep the test file of a missed bug, move that file to `keep` in the plan file, then run
  the replay again, as `apply` refuses a plan that changed after the replay. The command needs the plan file and
  `test.fileCommand`.
- `tests reset apply [--large] [--no-replay] [--plan <blob id>]` makes a branch that applies the plan. It uses the plan
  file committed on main: commit the plan to approve it. With `--plan`, it applies the plan only when the committed
  plan file has that git blob id. The Board's apply gives the id of the plan that it shows. It puts the tag `archive/pre-test-reset` on main's head. Then it makes the
  branch `tests-reset` from main's head. On that branch, the `remove` files are gone, and the pack's
  `test.cardSpine` holds the `spine` files. The command leaves `pipelineFiles` unchanged. When the pack already sets
  `test.cardSpine`, the command keeps that Spine and adds no file to it. The command prints each line of the branch
  that still names a removed file, so that you can correct it on the branch. It lands nothing and does not change
  main or the control rules. Land the branch with `land-branch tests-reset`. Its last line names the rules that the
  two tiers expect: Skip the Test step off and `rules.nightly` off.

  The command changes nothing, and says why, when:
  - main has no committed plan file, or the tag or the branch exists.
  - `--plan` names a plan that is not the committed plan file: "the plan committed on main is not the plan
    reviewed".
  - `remove` holds more than 80% of the test files. Give `--large` to go on.
  - `remove` holds a file that `test.cardSpine`, `test.spineHelpers`, `pipelineFiles` or `test.control` names.
  - there is no replay file, the plan changed after the replay, or main added, deleted or changed a file other than
    the plan file after the replay: "run tests reset replay first, or give --no-replay". With the replay file, the command first prints the number of past bugs that the plan misses.
- `tests trim scan <test file>...` asks the Tests seat which cases of these test files nobody needs, one call for each
  file. Each case gets **keep**, **direct** (write it again as a short check) or **remove**, with a reason. A file that
  did not change since its last scan keeps its result and makes no call. `tests trim stop` ends the scan that runs.
- `tests trim save <choices json>` keeps your choices for later. `tests trim cards <choices json>` makes one card for
  each group in the choices. The choices are
  `{"groups": [{"name": "<words>", "files": [{"file": "<test file>", "id": "<scan id>", "sec": <seconds or null>, "picks": {"<case>": "keep | direct | remove"}}]}]}`.
  `picks` names only the cases where your choice is not the scan's. The command refuses a result whose test file changed
  after the scan, and a case that the result does not hold.
- `tests trim back <card entry id> <test file> <case>` makes a card that restores a case that a trim card removed.
  The Board's **Trim Tests** view has the same steps ([Trim tests](board.md#trim-tests)).
- `testaction <judge | explain> <test file>` asks the Tests seat (the model set for test actions) about one test
  file in a read-only session. `testaction run <test file>` runs that test file alone, now, on a test slot.
  `testaction debug <test file> <case> <cli>:<model>:<effort> [...]` starts 1 to 3 debuggers that look for the root
  cause of one case, each in a copy of main that it can change.
  When the loop restarts, it picks up queued actions. If a machine fault interrupts a run, the action
  shows the reason. The judge leaves that run out of the test results.
  `testaction judge` checks test health, failures and hollow cases. It gets the 20 newest timings.
  `testaction explain` gets up to 20 timings around the rise in CPU time. Both show how many runs they left out.
  `testaction optimize <file>` profiles one file at the tip of main and prints the plan ID. The Tests seat reads
  the profile. Only an `OPTIMIZE` verdict gets a second read. Neither session changes the files or queues a card.
  If `worktree.setup` fails before profiling starts, the plan records the command and its error.
  `testaction optimize stop <id>` stops a running or queued plan.
  `testaction optimize-bulk <file>...` plans up to 5 files by recent total CPU time, one at a time. It skips calling
  a model when the measured file CPU time is under 1.5 CPU s and the file has no shared-helper lever across multiple
  test files, recording `KEEP` with `outcome` `too-fast`. Explicit `testaction optimize <file>` requests, `null`
  CPU times and multi-file helpers still run normally.
  `testaction suite-plan [--target <minutes>]` asks the Tests seat, in a read-only session, for a plan that makes
  the whole test suite run in the target time: settings to change and cards in waves.
  `testaction suite-plan stop <id>` stops a suite plan. `testaction stop <id>` does not stop one.
  `testaction pattern-scan [--since <sha|tag|Nd|all>] [--area <path>] [--diff <spec>] [--diffs <none|hotspots|all>]
  [--source <commits|selfheals|both>] [--model <cli>:<model>:<effort>]` asks the Tests seat, or the model of
  `--model`, in a read-only session, for the bug classes that come back in the git history and for cards that stop
  them. Each card can have a `RULE: <one sentence>` line: what the card makes sessions do or not do. The scan
  compares it with each paragraph and list item of the core card rules, the project's card rules, and an area rule
  file when the card's target is that file or a proof commit changed a file of that area. It counts content words. It
  leaves out common words such as "the" and "a", keeps "not", "never" and "without", cuts plural and tense endings (and
  a trailing "e") so forms such as "write" and "writing" count as one word, and counts each different word once.
  A card whose sentence has 60% or more of its content words in one rule gets a note:
  `Similar to a rule you have, in <file>: <the first 100 characters of that rule>`. When that cut ends in a code span, the note stops before the span. For a `LINT`, `TEST-INVARIANT` or
  `REFACTOR` card, the note asks you to say in the card's text if the check replaces that rule. The note changes no
  card. A card with no `RULE` line, a `RULE` of fewer than 5 content words and a `RULE-AUDIT` card get no note. The core
  card rules are read even when they lie outside the repository, and the note then uses only their file name. Any other
  rule file that a link puts outside the repository is not read.
  For a `LINT` pattern with no signature, the model can give a `MATCH: <glob> | <regular expression>` line.
  The scan tests the match on the commits that the pattern's cards cite. A fix shows the pattern when the match finds
  a line that the fix removed and no line that it added. Another commit shows it when the match finds a line that the
  commit added and no line that it removed. The match must show in 2 or more of these commits, and find 5% or less of
  the lines of its files now. Lines under a
  `fixtures` folder, lines of a moved file, and test files (unless the glob fits only test files) do not count. A
  matched pattern is counted with its match before and after its card lands: the commits after the landing commit,
  and the same number of commits before it (or fewer when the history is shorter). The landing commit is on neither
  side. On each side, the count gives the commits that add or remove a line in a file of the match (exposed) and, of
  these, the commits that add a line that the match finds
  (hits). A removed line is not a hit. A match that is not matched is named in
  the scan's skipped lines with the reason. `--source` sets what the scan reads: the commits, the self-heals lists, or both (the default; `commits` with
  `--diff`). A scan of the self-heals can also propose self-heals to move up to harm, to drop, or to fix as a batch.
  It never changes the self-heals lists. The Board's Commit patterns drawer shows these proposals. Its buttons run
  `heals harm`, `heals drop` and `heals batch` on the entries that you pick, and **Audit patterns** on the
  Self-heals tab starts a scan with `--source selfheals` ([Tests page](board.md#tests-page)).
  `testaction pattern-scan stop <id>` stops a pattern scan, and no other action. `testaction stop <id>` does not stop
  one. A scan that you stop while it reads the model's text keeps no patterns.
- `testaction ssot-audit [--area <path>] [--model <cli>:<model>:<effort>] [--fallback <cli>:<model>:<effort>]... [--skeptic <cli>:<model>:<effort>|off]` runs **SSOT Drift** outside the queue lock.
  Code audits run one judge session at a time. Each active judge session (wave, fallback, split rescue or Skeptic wave)
  uses the pack's `tunables.testActionTimeout` limit, so completed waves and queue time do not count against later waves.
  Windowed **Commit Patterns** scans do the same per review window. A timeout ends that active session and keeps
  completed work in the checkpoint without an automatic retry; code audits record incomplete pairs in `unjudged`
  (complete invalid replies as `invalid_output`, and unanswered or cut-off pairs as `timed_out`),
  while a **Commit Patterns** scan keeps no `unjudged` list and returns no patterns until all windows finish.
  On the Board, review details separate reviewed, invalid, interrupted and never submitted pairs; coverage stays
  incomplete until every pair has a decision. Continue reuses only compatible checkpoints on the same commit and
  inputs. When the commit changes, the Board hides incompatible retry controls and explains why a new audit is needed
  while existing Dismissed, Filed and Landed findings stay excluded.
  The scanner excludes dismissed, filed and landed pairs. Set `SSOT_MAX_BATCHES` to change the number of waves
  the scanner writes at a time. Start the same audit again to continue unfinished work.
  Pass `--fallback` up to two times to retry unjudged candidates or switch waves after a rate, quota, login or CLI error.
  Pass `--skeptic <cli>:<model>:<effort>` (or `--skeptic off`) to run one read-only cross-check pass on the verified
  findings in the same worktree. A `DISPROVE` counts only when its cited lines exist at the pinned commit and its
  `COUNTER QUOTE` matches byte-for-byte. Disputed findings stay open for owner review. A Skeptic refusal, timeout or
  CLI error leaves every finding open and tags it `Not cross-checked`. When the Auditor returns zero findings, the
  Skeptic makes zero calls.
  For local OpenCode models with no reasoning variants, pass `default` as the effort; Conveyor omits `#default`.
  A `Verified` pair returns to `Open` if an audit finds it again on a descendant
  of the commit that passed verification.
  Each candidate carries a `pairs` map with both exact endpoints (path, symbol and line range) for every `pairId`.
  The judge returns one verdict (`FINDING` and `CARD`, or `SKIP`) per requested `pairId`, and `CANONICAL` and `COPY`
  must match that pair's two mapped endpoints in either order.
  Accepted findings pass pinned-commit quote, non-overlap, production-file, `## Done
  when` and privacy checks, merge with sequential card numbers across waves, and stay under
  `testactions/ssot/findings.json`. Token literals in verified quotes are stored masked.
  Missing, conflicting or mismatched decisions stay in `unjudged` with the reason, list both endpoints for retry, and
  hold the watermark. Stored findings whose cited pair does not match their `pairId` (or repeats a held cited pair)
  keep their history, show `Needs re-review`, and cannot be filed. Displaced legacy findings still advance when their
  card lands, verify with `ssot-audit verify`, and restore with `ssot-audit restore <pairId> --legacy` or the Board's
  Restore button. Checkpoints from before pair binding cannot be resumed; start a new audit.
  Truncated, stopped, failed, partial or refused runs hold the watermark and record `unjudged` candidates.
  A run with missing decisions ends `failed`. Unreviewed findings never go into card build prompts.
  `testaction ssot-audit stop <id>` stops an SSOT audit, and no other action. `testaction stop <id>` does not stop one.
  The scan's prompt names the newest 100 proposed and filed patterns as known. A scan with no `--area` and no `--diff`
  that reads the whole history (`--since all`, or no `--since` when the store has no `watermarkSha` or that commit is missing from the checkout) and ends done closes each proposed pattern of that list that it does not give again with a card it can read, with
  the reason "the newest scan did not find it again". A scan that fails or that you stop closes none. A later scan that gives the pattern again proposes it again.
  At most 3 run at once; the others wait as queued. `testaction stop <id>` stops one, or takes a queued one off, except
  a suite plan, a pattern scan or a code audit. For those, put `suite-plan`, `pattern-scan`, `ssot-audit`,
  `fallback-audit`, `guard-audit`, `deadcode-audit`, `contract-audit`, `security-audit`, `leak-audit`, `concurrency-audit` or `perf-audit` before `stop`.
- `testaction guard-audit [--area <path>] [--model <cli>:<model>:<effort>] [--fallback <cli>:<model>:<effort>]... [--skeptic <cli>:<model>:<effort>|off]` runs **Guard Conflicts** at a pinned commit.
  The judge checks the project rules and quotes both sides of each conflict.
  Use `testaction guard-audit stop <id>` to stop it.
- `guard-audit file <id> [--cards <n>[,<n>...]] [--edit <n> <title> <body>]... [--batch] [--prio P0|P1|P2|P3] [--held | --queue]`
  files the selected cards. If a fix relaxes a hook, sandbox, CSP, CORS or authentication rule or adds an
  exception to one, Conveyor holds the selection for owner review and refuses `--queue`.
- `guard-audit dismiss <pair id> --why <reason>` dismisses a finding. `guard-audit restore <pair id>` opens it again.
- `guard-audit verify [<pair id>]` checks the saved inputs (the witness) against the pinned commit.
  The guard on the default branch must accept both saved and current inputs for `Verified`.
  A rejection gives `Still present`. A missing guard or a missing or mismatched witness gives `Could not verify`.
- `testaction fallback-audit [--area <path>] [--model <cli>:<model>:<effort>] [--fallback <cli>:<model>:<effort>]... [--skeptic <cli>:<model>:<effort>|off]` runs **Silent Fallbacks** at a pinned commit.
  It finds code that hides a failure or uses a default in silence. Each wave sends up to 40 groups and 128 KiB
  to the judge. It quotes the site and, when needed, the caller. An unchanged skip costs no further judge call.
  Silent Fallbacks, Dead Code, Security, Contract Drift, Performance, Concurrency and Resource Leaks rank all eligible groups
  before they split them into batches. They set no limit per file or per detector.
  Start an unfinished audit again at the same commit and in the same area to continue with compatible decisions.
  Use `testaction fallback-audit stop <id>` to stop the audit.
- `fallback-audit file <id> [--cards <n>[,<n>...]] [--edit <n> <title> <body>]... [--batch] [--prio P0|P1|P2|P3] [--held | --queue]`
  files the proposed cards. With `--batch`, Conveyor groups findings by area and puts **Hides failure** (P1)
  before **Masks missing** (P2) and **Silent degrade** (P3).
- `fallback-audit dismiss <pair id> --why <reason>` dismisses a finding. `fallback-audit restore <pair id>` opens it again.
- `fallback-audit verify [<pair id>]` checks landed fixes on the default branch. A missing file or symbol gives
  `Could not verify`. A match for the finding's pair ID gives `Still present`. If the scan finishes without
  errors and finds no match, it gives `Verified` even if the same function has another fallback.
- `testaction deadcode-audit [--area <path>] [--model <cli>:<model>:<effort>] [--fallback <cli>:<model>:<effort>]... [--skeptic <cli>:<model>:<effort>|off]` runs **Dead Code** at a pinned commit.
  It scans the full repository so cross-area callers stay visible, and uses `--area` to filter candidates only.
  It finds test-only symbols, unreferenced production symbols and orphan modules.
  Use `testaction deadcode-audit stop <id>` to stop the audit.
- `deadcode-audit file <id> [--cards <n>[,<n>...]] [--edit <n> <title> <body>]... [--batch] [--prio P0|P1|P2|P3] [--held | --queue]`
  files the proposed cards. With `--batch`, Conveyor groups findings by area and puts **Test-only** (P2)
  before **Unreferenced** (P3).
- `deadcode-audit dismiss <pair id> --why <reason>` dismisses a finding. `deadcode-audit restore <pair id>` opens it again.
- `deadcode-audit verify [<pair id>]` checks landed deletions on the default branch. A deleted symbol or module
  with no test still naming it, or a symbol with a new live reference, gives `Verified`. A deleted symbol or module
  that a test still names, or one that moved, gives `Could not verify`. One that is still unreferenced gives `Still present`.
- `testaction contract-audit [--area <path>] [--model <cli>:<model>:<effort>] [--fallback <cli>:<model>:<effort>]...` runs **Contract Drift** at a pinned commit.
  It scans the full repository so cross-area producer and consumer pairs stay matched, and uses `--area` to filter candidates only.
  It finds route, JSON payload, CLI flag and environment-name mismatches. Each proposed fix card requires a focused cross-boundary test in its `## Done when` section.
  Use `testaction contract-audit stop <id>` to stop the audit.
- `contract-audit file <id> [--cards <n>[,<n>...]] [--edit <n> <title> <body>]... [--batch] [--prio P0|P1|P2|P3] [--held | --queue]`
  files the proposed cards. With `--batch`, Conveyor groups findings by area and puts **Breaks call** (P1) and
  **Missing requirement** (P1) before **Incompatible response** (P2).
- `contract-audit dismiss <pair id> --why <reason>` dismisses a finding. `contract-audit restore <pair id>` opens it again.
- `contract-audit verify [<pair id>]` checks landed fixes on the default branch by replaying the stored witness.
  When both sides resolve and align, it gives `Verified`. When the mismatch remains, it gives `Still present`.
  When either side is missing, unreadable or ambiguous, it gives `Could not verify`.
- `testaction security-audit [--area <path>] [--model <cli>:<model>:<effort>] [--fallback <cli>:<model>:<effort>]...` runs **Security** at a pinned commit.
  It scans source, SQL, templates, GitHub Actions YAML and Dockerfiles with no external security scanners.
  Hardcoded secrets and privileged CI or container flags save directly with zero model calls and pre-redacted quotes.
  Secrets are redacted before dossiers or the read-only judge worktree reach a model.
  The judge reviews only non-secret candidates with a defensive prompt, uses `DECLINED:` for declines and accepts only allowlisted `SKIP:` codes (`guarded`, `trusted-input`, `unreachable`, `not-production`, `intended`).
  Use `testaction security-audit stop <id>` to stop the audit.
- `security-audit file <id> [--cards <n>[,<n>...]] [--edit <n> <title> <body>]... [--batch] [--prio P0|P1|P2|P3] [--held | --queue]`
  files the proposed cards. On a public repository, Conveyor files local cards with no GitHub issue for both `--held` and `--queue` to avoid disclosing unfixed issues early. Private repositories keep normal GitHub issue filing.
  With `--batch`, Conveyor groups findings by area and puts **Anyone** (P1) and **Exposed secret** (P1) before **Signed-in user** (P2) and **Local or CI input** (P3).
- `security-audit dismiss <pair id> --why <reason>` dismisses a finding. `security-audit restore <pair id>` opens it again.
- `security-audit verify [<pair id>]` checks landed fixes on the default branch by rescanning the original scan commit and the current head.
  A deleted, moved or unreadable file gives `Could not verify`. An unresolved match gives `Still present`.
  A removed hardcoded secret gives `Verified` with a credential-rotation note.
- `testaction leak-audit [--area <path>] [--model <cli>:<model>:<effort>] [--fallback <cli>:<model>:<effort>]... [--skeptic <cli>:<model>:<effort>|off]` runs **Resource Leaks** at a pinned commit.
  It scans Python, JS/TS, Shell, Go and Rust across the full repository so cross-file eviction and residency stay visible, and uses `--area` to filter reported candidates only.
  It checks listeners, timers, observers, handles, locks, subprocesses and unbounded collections in long-lived code, and checks orphaned temp files (`mktemp`, `mkstemp`, `delete=False`) in one-shot CLIs too.
  Use `testaction leak-audit stop <id>` to stop the audit.
- `leak-audit file <id> [--cards <n>[,<n>...]] [--edit <n> <title> <body>]... [--batch] [--prio P0|P1|P2|P3] [--held | --queue]`
  files the proposed cards. With `--batch`, Conveyor groups findings by area and puts **Never released** (P1) before **Error path leaks** (P2) and **Grows forever** (P2).
- `leak-audit dismiss <pair id> --why <reason>` dismisses a finding. `leak-audit restore <pair id>` opens it again.
- `leak-audit verify [<pair id>]` checks landed fixes on the default branch by replaying the stored witness without quotas or residency cutoffs.
  A missing file or syntax error gives `Could not verify`. A matching leak gives `Still present`. When the leak is gone, it gives `Verified`.
- `testaction concurrency-audit [--area <path>] [--model <cli>:<model>:<effort>] [--fallback <cli>:<model>:<effort>]... [--skeptic <cli>:<model>:<effort>|off]` runs **Concurrency** at a pinned commit.
  It scans Python, JS/TS, Shell, Go and Rust across the full repository so contending readers, writers, locks and callers stay visible, and uses `--area` to filter reported candidates only.
  It checks unbounded network or remote-CLI calls (up to two caller hops for outer timeouts), torn overwrites and unlocked read-modify-write on shared files, blocking work in async loops or shared locks (one same-file helper hop), and stale async UI or worker writes when the labelled corpus precision is at least 50%.
  For Shell scripts, it parses redirections, commands and variable bindings so comparisons inside quoted programs, arithmetic, tests and comments do not count as file writes, ignores `/dev/null`, append-only redirections and file descriptor writes, skips proven `mktemp` temporaries, resolves single concrete aliases and call-site arguments (including `mv` destinations and moves into directories), and keeps ambiguous targets for review.
  Each finding uses a legal `(detector, fix)` pair, and every fix except `ADD-TIMEOUT` requires a `CONTENDER` quote.
  Use `testaction concurrency-audit stop <id>` to stop the audit.
- `concurrency-audit file <id> [--cards <n>[,<n>...]] [--edit <n> <title> <body>]... [--batch] [--prio P0|P1|P2|P3] [--held | --queue]`
  files the proposed cards. With `--batch`, Conveyor groups findings by area and puts **Corrupts state** (P1) and **Hangs forever** (P1) before **Stale response** (P2) and **Stalls work** (P3).
- `concurrency-audit dismiss <pair id> --why <reason>` dismisses a finding. `concurrency-audit restore <pair id>` opens it again.
- `concurrency-audit verify [<pair id>]` checks landed fixes on the default branch by rescanning the original scan commit and head without candidate caps.
  A missing file, missing symbol, parse error or new ID under the same detector, path and owner gives `Could not verify`. A matching finding gives `Still present`. When the finding is gone, it gives `Verified`.
- `testaction perf-audit [--area <path>] [--model <cli>:<model>:<effort>] [--fallback <cli>:<model>:<effort>]... [--skeptic <cli>:<model>:<effort>|off] [--profile <name>]` runs **Performance** at a pinned commit.
  It reads only tracked production files in Python, JS/TS, Shell, Go, Rust and SQL. It never runs or times the code. `--area` filters the reported candidates only.
  It finds linear lookups and full copies in loops, database queries and process starts for each item, repeated full reads, limits applied after a full load, and startup work that only one branch uses.
  A candidate needs a costly operation, an input that makes it grow, and no protection such as an index, a batch or a limit.
  Each finding names its resource, cost before and after, and the behavior that the fix must keep. It quotes every line of the site, starting at its first line, and, when the dossier lists one on other lines, the context.
  The judge can skip a candidate only with one of these codes: `BOUNDED`, `BATCHED`, `INDEXED`, `PREFILTERED`, `INCREMENTAL`, `REQUIRED_ORDER`, `REQUIRED_FRESHNESS`, `REQUIRED_ISOLATION`, `COLD_PATH`, `SMALL_INPUT`, `NO_SAFE_FIX`, `WRONG_OWNER`, `INSUFFICIENT_PROOF`, `DUPLICATE`.
  The `## Done when` section of each proposed card needs two bullets with fixed text. The audit gives both to the judge for each candidate.
  `Operation count:` names the operation and the site, as in `at most 1 for 100 items with the fix, and more than 1 without the fix`. The type of the finding sets the operation, such as database calls for a query loop.
  The judge sets only the limit and the input size. The size must be 10 or more, and the limit at most half of it. Startup work needs a limit of 0.
  `Same result:` reads `a test compares all results and side effects of <function>, with their types, order and errors, before and after the fix`. In place of `<function>`, put the name of the function of the finding in backticks.
  Conveyor rejects a card with other text in either bullet, and the refusal gives the text to use.
  Findings stay under `testactions/perf/findings.json` in the state folder. Use `testaction perf-audit stop <id>` to stop the audit.
  `--profile <name>` ranks the findings with a profile that you measured. Without it, the audit reads no profile and no test times.
  The scan always reads the pinned code alone. When the scan has ended, the audit leaves out the candidates that you dismissed or filed, so that the model does not judge them again.
  Put the file in the `perf/profiles` folder of the state folder (`conveyor.sh state-dir` prints that folder), and give its name there, such as `run.json`. It can be an export of `perf-export`, a V8 `.cpuprofile` file or a `.folded` file of collapsed stacks.
  A finding becomes **Measured hot** (P1) when all of these are true:
  - The profile names the commit that the audit pinned. Only a `.json` profile names its commit.
  - The profile is at most 7 days old, both when the audit starts to run and when you file the card.
  - The cost belongs to the function of the finding, or to the lines of its site. A cost on a line of another function does not count.
  - The cost is at least 5% of the profile's total, and at least 100 ms of CPU or wall time, 16 MiB allocated or read, 100 queries or 100 samples. Written bytes have no limit here, so they never make a finding hot.

  Hot findings come first in the audit. The finding keeps its own condition, such as **Repeated work**, and its card gives the measured cost and share, for example `480 ms CPU in this function · 24% of profile`. This is the cost of the function, not the time that a fix saves.
  A profile that names another commit, or no commit, cannot make a finding hot. If the file of the finding is the same in the other commit, the card shows the cost as context only. If the file changed, or the profile is more than 7 days old, the card says `Profile is out of date`.
  If the profile is missing, is not valid, is over 64 MiB, is outside the folder (also through a symbolic link), or has a path or function name that the privacy check refuses, the audit runs without it and prints a warning. The warning does not repeat the name.
  A profile never changes a pair ID or the result of `perf-audit verify`.
- `perf-audit file <id> [--cards <n>[,<n>...]] [--edit <n> <title> <body>]... [--batch] [--prio P0|P1|P2|P3 [--auto <n>[,<n>...]]] [--held | --queue]`
  files the proposed cards. Each card gets the priority of its finding: **Measured hot** (P1), **Repeated work** (P2), **Startup work** (P2) or **Large input** (P3). With `--batch`, Conveyor groups findings by area, and each batch gets the highest priority of its findings. `--prio` replaces these priorities.
  `--auto` names the cards of `--cards` that `--prio` does not change: each keeps the priority of its finding when you file it. A batch that holds such a card and a card with your priority gets the higher of the two.
  The text you give with `--edit` must pass the same checks for its finding. If it does not, Conveyor files nothing.
- `perf-audit dismiss <pair id> --why <reason>` dismisses a finding. `perf-audit restore <pair id>` opens it again.
  A pair ID belongs to the code it was found in. When the code of the site or its loop changes, the next audit can propose it again under a new ID. A change to a comment keeps the ID.
  If a function has two or more loops that look the same, a dismissal holds only until the code of the file changes. After a change the audit cannot tell which loop was dismissed, so it can propose all of them again.
- `perf-audit verify [<pair id>]` checks landed fixes on the default branch. It scans the original commit and the current head again, and runs no project code.
  A site that the scan still finds gives `Still present`. A missing file or symbol, or a parse error, gives `Could not verify`. So does a new site of the same type in another file or symbol, because the code can have moved there.
  In JavaScript, TypeScript, Go and Rust, the check for parse errors finds only brackets that do not pair and operators with no value after them, such as `const a = ;`. In a Rust macro, it checks only the brackets.
  It gives `Verified` only when the site is gone and the text of the new code proves that the repeated work is gone too. For example, one query before the loop is a proof.
  If the check cannot follow a call, the result is `Could not verify`, even when the fix is right. Examples are a lambda, a wrapper from a library, or another name for the call, such as `query = cur.execute`.
  The result is also `Could not verify` when the parameters of the function changed, or when another function can now do the same work.
  In Python, another finding of the same type can stay in the function if the fix does not touch its input. In the other languages the check reads the whole function as text, so any code it does not know there gives `Could not verify`.
- `perf-export <prof> <out>` converts a Python `cProfile` file (pstats data) to a performance profile in JSON, and writes it to `<out>`. An existing `<out>` file is replaced.
  Use it only on a file that you made and trust. Python loads this format with `marshal`, and a harmful file can crash Python or do worse.
  Run your program from the top folder of the checkout, for example `python3 -m cProfile -o run.prof app.py`. Then run `perf-export` in the same checkout, at the same commit.
  Use a timer that counts in seconds: the default timer of `cProfile`, which measures wall time, or a CPU timer such as `time.process_time`. A pstats file does not name its timer, so the export does not say which kind of time it has.
  The export has the version, commit, capture time, source, metric (`time_us`, microseconds of wall or CPU time), total and entries. The capture time is when the pstats file was last written.
  Each entry gives a path, its own time in `self` and the number of calls. It gives the line when there is one, and the symbol when the file at that commit has exactly one that matches.
  A file over 512 KiB is not read, so its functions have no symbol. Top-level code has the symbol `<module>` and no line, because `cProfile` does not say which of its lines used the time.
  Only files that Git tracks at the `HEAD` commit get an entry. Code that ran from a path with `..` or through a symbolic link gets none, because the link can change after the run. The time of all other code stays in `total`, so you can see the share of each entry.
  The command writes nothing and exits 1 if a profiled file differs from `HEAD`, if the file is over 64 MiB or 200,000 functions, or if a time is negative or not finite.
  It also writes nothing if a path or symbol in the export fails the privacy check, for example because it contains an email address or a handle such as `@name`. The project's own name is allowed.
- `testissue <test file> <title> <body>` files the Board's issue about one test file.
- `optimize-plan build <id>` queues one Optimize card from a plan whose target and permitted helper blobs still
  match main (or whose commit matches main for older records with no `blobs`). Read
  `testactions/<id>.json` in the state folder first. If either model says `KEEP`, the record gives the reason.
  While those blobs still match main, another request for the file returns the same plan ID for `KEEP` or an unbuilt
  `OPTIMIZE` plan (except that an explicit `testaction optimize <file>` does not reuse a bulk `too-fast` skip).
  A request for a file with a queued or running Optimize action skips queueing a duplicate and returns that ID.
  If the target or a permitted helper changed on main, run `testaction optimize <file>` again.
- `suite-plan file <id> [--cards <n>[,<n>...]] [--edit <n> <title> <body>]...` files the cards of a suite plan that
  ended done, all of them or the numbers you give, in wave order. Each card gets a `Depends on:` line for each card
  that it needs. `--edit` files card `<n>` with the title and body you give in place of the plan's own
  (`conveyor/README.md`, Test actions).
- `pattern-scan file <id> [--cards <n>[,<n>...]] [--edit <n> <title> <body>]...` files the cards of a pattern scan
  that ended done, all of them or the numbers you give, cheapest tier first. It sets the pattern of each card it
  files to `filed` in `patterns.json`, and files no card of a dismissed pattern, or of a pattern that a scan closed, and prints the reason it was closed
  (`conveyor/README.md`, Test actions).
- `pattern-scan dismiss <id> <pattern id> --why <reason>` marks a pattern of a pattern scan as an accepted limit.
  Later scans do not propose it again (`conveyor/README.md`, Test actions).
- `ssot-audit file <id> [--cards <n>[,<n>...]] [--edit <n> <title> <body>]... [--batch] [--prio P0|P1|P2|P3] [--held | --queue]` files the cards of an SSOT audit
  and sets each filed finding to `Filed` in `testactions/ssot/findings.json`. If a code audit stops, fails or runs
  out of time, you can still file cards from the waves it finished. On the Board, an admin can
  file all 40 cards of a wave in one request, including edits to each title and body. With `--batch` and two or more
  unfiled cards, it validates every selected card first, groups them by area (`labels.areaPaths`), splits each area
  group by the `rules.batchsize` rule (and further if a combined body would pass the body limit), files one combined
  card per chunk, records the shared ref on every bundled card and finding, and prints `Batch <k> (cards <n1,n2,...>): <ref or url>`.
  `--prio` picks the priority label (without `--prio`, a batch card takes the highest priority of its bundled findings:
  `Diverged` as `P1`, `Bypass` as `P2`, `Exact copy` as `P3`), and `--held` or `--queue` sets whether the new card or
  issue starts held or queued. Without `--batch`, it files each card as its own card or issue. It files no card for a dismissed,
  filed, landed or verified finding (`conveyor/README.md`, Test actions).
- `ssot-audit dismiss <pair id> --why <reason>` sets an SSOT finding to `Dismissed` by its stable pair id with a
  one-line reason. Dismissals survive line shifts.
- `ssot-audit restore <pair id> [--legacy]` returns a `Dismissed` SSOT finding to `Open`. Without `--legacy`, it
  targets active findings only and refuses when only a displaced legacy finding is `Dismissed`. Pass `--legacy` to
  restore a displaced finding in `legacyFindings`.
- `ssot-audit verify [<pair id>]` checks landed SSOT findings on the default branch and marks each one `Verified`,
  `Still present` or `Could not verify`. For `Verified`, the detector must check both original symbols in their files
  and find no match. If a symbol moves, the area disappears or a scan limit prevents the check, the finding shows
  `Could not verify` and the reason. Without a pair id, the command checks `Landed` findings and retries those marked
  `Still present` or `Could not verify`. Omitted findings are never closed automatically.

  All three audits save findings, cards and skips after each wave, even if a later wave fails.
  For `SKIP: <pairId> | <reason>`, Conveyor records the reason and evidence fingerprint in `skippedLedger`.
  The scanner excludes the pair while the fingerprint matches. When no candidates remain, Conveyor skips the model call.
- `suite-plan apply <id> <setting>...` sets each setting you name to the value of its `TOGGLE` line in a suite plan
  that ended done. The settings are `testTmpfs`, `test.cache`, `test.shellAccel`, `test.poolCommand` and
  `suiteAtOnce` (`conveyor/README.md`, Test actions).
- `card [--release <version>] <title> <body>` is the Foreman's order (`foreman.sh ask <project> card ...`). With the
  rule **Foreman orders** On (**Release fix cards**, with `--release`), it starts a held card with no GitHub issue.
  Otherwise it files an issue and holds it. Each card or issue gets the last priority label and the area label of the
  file its body or title names. For a Foreman order, a `Labels:` line outside a fenced code block controls only the
  type label (`labels.type`) and the area label. It adds the type label only when the line names it, and replaces the
  area label when the line names one. With no `Labels:` line, the type label goes on only when the body has a
  `## What happens now` section. A `--release` card always gets the type label.
- `mockup <issue> <file>` stores an HTML file as the approved mockup of one issue, as `mockups/<issue>.html` in the
  state folder (`conveyor.sh state-dir`). The file stays on the build machine and does not go to GitHub. A second
  store for the same issue replaces the file. A file over 5 MB, or one that does not start with `<` after its blank
  space, is refused with a reason, and nothing is stored. `-` in place of the file reads it from standard input. The
  Foreman runs it as `foreman.sh ask <project> mockup <issue> <file>`, which sends the file from the Foreman's machine.
  A card of the issue gets a copy beside its worktree ([How a card goes](cards.md#build)).
- `hidden put <issue> <path> <file> --says "<sentence>"` stores a hidden test file for one issue: a test file that you
  write apart from the card's builder. `<path>` is where the file goes in the repository for a run. `--says` is one
  sentence about the behavior that the file checks. The file goes to `hidden/<issue>/files/<path>` in the state
  folder (`conveyor.sh state-dir`), and `hidden/<issue>/hidden.json` gets its path, its sentence and its sha256. `put`
  first runs the file one time on the head of `main`, in a worktree of its own, with the pack's `test.fileCommand`.
  It stores the file only when the file fails there, because a file that passes on `main` checks nothing that the
  issue changes. Each of these is refused with a reason, exit 1, and nothing is stored: a file that passes on
  `main`, a run on `main` that gives no result, a failure that an empty file at the same path also gives with the
  same output (the test runner refused the file and ran no test), a path that exists on `main`, a path through a link
  in the worktree (for example `node_modules`), a path with a character outside ASCII, a path that the pack's
  `tests.patterns` do not fit, a sixth file for one issue, a file over 1 MB, and a `--says` text over 200 characters
  or of more than one line. A path also cannot clash with a path on `main` or with a stored path: two paths clash
  when they differ only in upper and lower case, or when one is a file and the other is in a folder with its name.
  A second `put` of a stored path replaces that file. A card of the issue runs the stored files in its Test step
  ([How a card goes](cards.md#tests)), and the Board shows the result as a **Hidden tests** pill in the Card
  Inspector's Tests row. When Conveyor splits an issue into parts, only the last part runs them once each other part has
  ended. The files are a pilot and not a security
  boundary: a builder can read the state folder, and the pilot only marks that read.
- `hidden list <issue>` prints each stored file of the issue as `<path>: <says>`.
- `hidden drop <issue>` deletes the issue's hidden test files.
- `shots <mockup.html> <page.html>... [--data <snapshot.json>]` takes pictures of a mockup and of one or more pages
  in a browser, to show spacing, color and wrapping. Run it in a card's worktree. It writes PNG files to
  `<worktree>.shots.d/shots/`, beside the worktree: the mockup and each page (`page-<width>.png`, then
  `page-<n>-<width>.png` for extra pages), each 1280, 660 and 390 CSS pixels wide and the full page up to 6,000 pixels
  high. Then it prints their paths. The mockup also gets pictures of each view that a click on one of its tabs,
  `data-stage` buttons or single-selected `aria-pressed` picker buttons opens, as `mockup-<n>-<width>.png` for the nth
  view. When a view control is disabled until another
  button unlocks it, `shots` first clicks the first enabled button that unlocks it. For each of these views, a line
  on stderr names the clicks that opened it. Without `jsdom`, `shots` can still picture a static mockup.
  For a mockup with scripts, it names the missing `jsdom` and exits 1.
  The page can have an address part (`index.html?tab=rules`). On the Board, when that part has no
  `dock`, `shots` adds `dock=closed`, so the Board's pictures show the page and not the **Needs you** dock over it.
  Give `dock=open` (`index.html?dock=open`) to picture the dock. Other pages keep their address.
  For Board pictures, `shots` turns on reduced motion so panels appear at full contrast as soon as they open. For a page that runs
  scripts, `--data` gives the page a snapshot as its `data.js`, as `node .claude/scripts/mockup-diff.mjs` does. The snapshot is the Board's data,
  with a `panels` object. For Tests, include `panels.tests.data.tests` with its `files` list.
  Suite Reset also needs the report in `panels.tests.data.tests.reset`.
  Trim Tests reads its results and cards from `panels.tests.data.tests.trim`. For Self-heals, include the
  list of projects and their rows in `panels.declined.data.heals`.
  You can also give either command the installed Board's `data.js` with `--data`. Both commands
  read the Tests and Self-heals rows it refers to from the projects on that host.
  If the Board asks for rows with `/part?repo=sample&tab=tests`, put the full JSON reply in the
  snapshot's `api` object under `api/part/tests/sample`. Use `api/part/heals/sample` for Self-heals.
  Replace `sample` with the project name. Both tools use `api/part/<tab>/<repo>` for each such read.
  A Tests reply has `panels.tests.data.repo`, `testsSource` and `tests` in the same data object.
  Set `testsSource` to the snapshot's `testsRev`. A Self-heals reply has `panels.declined.data.heals`.
  Both commands refuse a file that has no `panels` object, such as the output of
  `conveyor.sh snapshot`, because the page shows nothing from it. `mockup-diff.mjs` refuses the Board's page (a page
  that loads `app.js`) with no `--data`, because that page then draws the `data.js` file beside it, or no data, and not a snapshot you chose. It also refuses that page when neither the
  address nor `--page-click` names the view. `shots` refuses that
  page with no `--data` only when no `data.js` file is in the same folder. With a `data.js` file there, as with the
  Board in the state folder, the page reads its data from that file. `shots` never opens the mockup from disk. The mockup's scripts and clicks run only in the
  same locked-down process that `mockup-diff.mjs` uses, and that process connects to no host. `shots` serves each view they draw alone
  from 127.0.0.1, with no script in it and scripts off, and the mockup loads nothing else. A picture, style or script file that the
  mockup names does not show. When the browser cannot turn scripts off, the run ends 1 and the mockup is not
  shown. The page runs its own scripts only when it is a file of the worktree, a copy of a file that the main
  checkout's last commit holds, a copy of a Board file of the plugin that the Board's service runs (of any version), or
  a copy of a Board file beside the running engine (even with no Board service installed).
  The installed Board's page is such a copy in any folder. The browser shows any other page as
  it shows the mockup, with no scripts. A page shown with no
  scripts still gets its `--data` file checked, and a file with no `panels` object stops the run, but `shots` serves
  only the page's HTML and no `data.js`. The browser is the Chromium that
  Playwright installed on the host. The machine runs one browser at a time, and the browser holds one test slot while
  it runs. The card goes on if the run fails. These exit codes tell why:
  - 1: The Board did not draw the view within 20 seconds, its code failed or the rows were missing.
    `shots` prints the view, the text on the page and the addresses that failed. It keeps the other pictures.
    Missing rows, a wait for rows that times out and a browser that fails to start cost no try.
    A script that fails counts as a try.
  - 3: another card held the browser for 300 seconds (`shots: another card holds the browser; no pictures taken`).
  - 4: the browser ran past 120 seconds, and the command stopped it and all its processes.
  - 5: the card already ran `shots` 3 times in this round. Each fix round starts a new count.
  - 6: the host has no Playwright Chromium (`shots: no browser on this host`). `conveyor.sh doctor` shows this as a
    note. To add the browser, run `npx playwright install chromium`.

  Before each screenshot, `shots` checks the view's layout width against the requested viewport width. If the content
  is wider than the viewport by more than 1 CSS pixel, `shots` prints
  `shots: warning: horizontal overflow view=<name> width=<width> excess=<px>` on stderr. The warning does not fail
  the run or change the stdout PNG paths or exit code.

  The pictures and the run count go when the card ends.
- `term` lists, reads, messages, and waits on managed `conveyor-term` sessions. Every call uses the `conveyor-term`
  socket checks (mode `0700`, owner match, non-symlink, `-N`, and no inherited `TMUX`) and matches exact session IDs
  (`=<id>`). It rejects unknown or duplicate flags with exit 2.
  - `term list [--json]` prints the managed sessions on `conveyor-term`. With `--json`, it prints a JSON array whose
    entries hold `id`, `repo`, `kind`, `cli`, `label`, `state`, `detail`, `note`, `paneCount`, `dead`, and
    `attachedCount`. State and multi-pane waiting aggregation match the Board's live terminal status. With no
    sessions, a running server exits 0 and prints `[]` with `--json` or nothing without it. A missing or unsafe socket
    exits non-zero.
  - `term read <id> [--lines <N>] [--pane <pane-id>]` prints recent plain-text output from the active pane (or the
    named pane `%<digits>` of that session) with wrapped lines joined (`capture-pane -p -J`). `--lines` defaults to
    200 and accepts 1 to 10,000. It does not attach a client.
  - `term send <id> --text <string> [--enter] [--interrupt] [--pane <pane-id>]` sends literal text
    (`send-keys -l --`), optional `C-c` (`--interrupt`), and optional `Enter` (`--enter`) to a live pane. It escapes
    a trailing `;` so tmux sends it as literal text. When the target pane is dead, it prints an error and exits 1.
    At least one of non-empty `--text`, `--enter`, or `--interrupt` is required.
  - `term wait <id> --for <idle|waiting|done|exit> [--timeout <seconds>]` polls the session state every 1 second
    until it matches. `--timeout` defaults to 300 seconds and accepts 1 to 86,400. It exits 0 when the state matches
    (or when the session is dead or absent for `--for exit`), 124 on timeout, and 1 if the session exits or disappears
    before matching `idle`, `waiting`, or `done`. A session is `done` for one minute after its turn ends, then `idle`.
    `--for done` also matches after that minute, until the next turn starts.
- `cardissue <card id>` is the Board's File on GitHub on a landed card with no GitHub issue. It files an issue with
  the card's title and text, closes it with a comment that names the commit, and prints its address.
- `cardyes <card id> <line>` is the Board's Approve or Decline on a card with no GitHub issue that waits for your yes
  to a visible change or to a lint policy change. It adds the line, `Visible change approved: ...` or `Visible change declined: ...`, to the
  card's text. The card's next build reads the approval from there. The Board then retries the card (Approve) if it still
  waits for your yes, or shuts it (Decline). If you shut the card while the line is written, the approval line stays
  saved and the card is not given back. For a `land-branch` card whose kept patch `retry <card id>` refuses (see `retry` above), Approve
  refuses too. Decline still works: the kept patch moves to a dated folder under `kept-dropped`, and the card's text
  takes the commit messages of the branch's tip now. When the branch is gone, the card's text takes no commit messages.
- `testmap` prints the state of the test map. `testmap build` makes the map now, on a test slot, and `testmap stop`
  stops that build. `testmap update` brings the map to the head of main. It maps again only the test files that
  changed, or that cover a file that changed, since the commit of the map. For Python, the whole suite runs once. For
  Go, all the test files of each package that holds one of these files, or a deleted or renamed-from test file, run. When no test file must run again, it
  writes the map at once and takes no test slot. It builds the whole map in place of an update, and tells you why,
  when there is no map, when the map was made with another test command, when the commit of the map is not in the
  history, or when the language of your project changed ([The test map](configuration.md#the-test-map)).
- `mutate <test file>` runs a mutation check of one test file now: it changes a line of the code the file tests, up
  to 20 times, and records which changes the file caught. The Board's Mutation check uses
  `mutate ask <test file>...` to run the files you choose in the background, one at a time.
- `test-settings` saves a test setting in the pack: a "slow on purpose" mark,
  whether slow files file issues, the test-speed survey (`survey off|weekly|monthly`, off by default) and its hour (`survey-hour <0-23>`), the time the test history starts at (saved in the control record), and the test command that records a Wall only file's CPU time (`conveyor/README.md`, The test files in the snapshot).
- `preset list | show <id> | diff <id> | apply <id> [--version <n>] [--skip <rule>]... | undo [--at <time>] | putback [<rule>...] |
  save <name> | export [<id>] | import <file> [--save] | delete <id>` works with the Rules presets that every project on the machine shares. An
  apply writes the preset's rules to this project in one write, and `preset undo` puts back the rules that the last
  apply changed unless a check refuses the restored values
  ([Configuration](configuration.md#rules-presets)).
- `split-limits` prints the five limits of the rule **Split large issues**, one a line, each with `pack` or
  `default`. `split-limits files=5` sets one limit in the pack (`doneWhen`, `files`, `areas`, `chars` or
  `partFiles`), and `split-limits files=default` takes it out, so the default counts again. `partFiles` limits the
  files of each slice. It does not decide when an issue is split. A value under 1 is refused, and the pack
  does not change ([Split large issues](configuration.md#split-large-issues)).
- `prices` changes the model prices of the machine, which every project uses, in the host file
  ([Configuration](configuration.md#model-prices-for-the-machine)). You can run it from any project.
  A change counts for the steps that run after it:
  - `prices set <model> <input> <output> <cache read> [<cache write>]` saves your price of one model, and
    `prices clear <model>` removes it.
  - `prices add <model> <claude|openai|opencode|antigravity|other> <name> <input> <output> <cache read> [<cache write>]` adds a
    model that the Board does not know, and `prices remove <model>` removes it.
  - `prices name <model> [<name>]` sets or removes the model's display name.
  - `prices alias <model> add|remove <id>` adds or removes another model ID for the model.
  - `prices machine <model>` takes the model's entry out of this project's pack, so the machine's price counts here.
    `prices pack <model> <entry>` puts an entry (a JSON object) in the pack when the pack has none for the model.
  - `prices missing` prints the models that had no price at the loop's last check, one a line. These are the models
    of this project that Needs you counts. A price that you add shows in this list only after the loop's next check, but Rules, Model
    prices can show the price before then. It prints nothing when no model was missing a price at that check.
- `testrules` sets the test rules that file issues about test files (`conveyor/README.md`, Test rules).

Declined findings:

- `declined add <card> <issue> <code | judge | owner> <why> <finding> [<kind>]` adds a line. `<kind>` is one of
  `claim wrong`, `cannot happen`, `fixed`, `rare case`, `not this change` or `other`. The reviewer is told not to
  raise the finding only when the kind is `claim wrong`, `cannot happen` or `fixed`. Added again for the same card and
  finding with another kind, the line takes the new kind and reason.
- `declined build <id>` files one as an issue.
- `declined dismiss [--by <who>] <id>...` hides lines from the Board's panel. The reviewer is still told not to raise
  them when their kind allows that and they match a file staged for the card. Conveyor checks the last 2,000 lines
  and shows the reviewer up to 20 matches. The hourly archive run moves dismissed and built findings to the archive
  when the finding is more than 30 days old.

The self-heals list and the docs list ([Harm or self-heals](cards.md#harm-or-self-heals)):

Conveyor archives dropped findings after 90 days. It keeps entries from the first sort and entries that
identify a batch or let a card take its findings back on a retry.

- `heals batch <area | ->` files cards with the area's open entries of the self-heals list as their scope. `-` takes
  the entries with no area. A card holds at most `rules.batchsize` entries (10 at first). The `cleanup` entries go in cards of their own.
  The entries of one file and of one kind go in one card when they fit,
  and the entries that leave the list first go in the first card. A file with more entries than that is cut into cards
  of that size. With more than one card, each title ends in "(<i> of <n>, <k> findings)", or your `--title` text ends in
  "(<i> of <n>)". The command prints a line for each card, then a line with the number of cards and entries. An
  entry whose card has not ended (landed, closed or finished a whole-feature review) waits. With no entry ready in the area, it
  files nothing and exits 2. After the area, these options are optional: `--held` files each card held until you
  release it. `--queue` puts each in the queue, also when new issues start held. `--prio P2` (or `P3`) gives each that
  priority in place of the pack's last one. `--title <text>`
  gives each its title. Entry ids after them put only those entries in the cards, also entries of other areas; each card
  keeps the area's label. When an id is not an open entry of the list, it files nothing and exits 2. `--count`, in
  place of `--held` or `--queue`, files nothing: it prints the number of cards that the same command files now, or 0
  when no entry is ready. It does not wait for a filing of the list that is still running.
- `heals docs <area | ->` files docs sweep cards of at most `rules.batchsize` entries each (10 at first) with the area's open entries of the docs list, grouped by file in the same way,
  also when the rule `rules.docsweeps` is off. `release-prep` files none. With `rules.docsweeps` on
  (`control rules docsweeps=on`), the loop files them too, at most one sweep for each area in 24 hours.
- The rule Auto-file self-heals batches (`control rules healbatch=on|off`, off at first) decides if the loop files a
  `heals batch` card for each area of the self-heals list with ready entries that are not harm batch entries and no
  open card holding one of those entries for that area (a card filed by hand with harm batch entries alone does not
  block it). The card holds up to `rules.batchsize` entries (10 at first) and goes to the queue.
- The rule Batch card size (`control rules batchsize=<1-20>`, 10 at first) sets `rules.batchsize`: the most entries one
  batch card or docs sweep card holds, for `heals batch`, `heals docs`, their `--count`, and the rules Auto-file docs sweeps, Auto-file harm batches and
  Auto-file self-heals batches. Any other value is refused with the usage text, and the record keeps its value. A card
  filed before a change keeps its entries ([Batch card size](configuration.md#batch-card-size)).
- `heals harm <id>...` moves entries of the self-heals list up to harm: each gets its own follow-up card at once and
  leaves the list. Use it when a finding shows up in real logs or records. A card whose finding names a pipeline
  file is held until you release it. The card gets the area of its parent. When the parent has no area label, the
  card gets the area of the file that the finding names, else the map's `other` area, else the entry's own area
  ([The pack](configuration.md#the-pack)).
  When GitHub does not give the labels of the entry's issue, the command stops and that entry stays on the list.
- `heals harm --again <id>` queues the card of one entry that you moved up to harm, when that card did not land.
  The id is the dropped entry's. When its card is blocked, the command gives it back, as `retry <card>` does. When
  its card has no record any more, the command files a new card from the entry's finding, as `heals harm` does,
  and the dropped entry then names the new card. When the card is in flight, queued, landed or closed, the command
  files nothing, says why and exits 2, so a second run right after the first files no second card. A blocked card, or
  an issue with no card record, counts as closed when its issue is closed on GitHub. A card that is in flight or landed
  keeps that state without reading GitHub.
- `heals drop <id>...` drops the entries that are still open on the self-heals list. It reports how many it dropped
  and how many it skipped because they left the list or a batch card holds them. If none are open, it changes
  nothing and exits 2. A dropped entry comes back when a review finds it again.
- `heals sort` sorts the queued follow-up cards and the open finding issues: `harm` stays, `docs drift` goes to the
  docs list, and `self-heals`, `cleanup` and `already guarded` go to the self-heals list.
- `heals areas` gives an area to what has none, from the pack's `labels.areaPaths`
  ([The pack](configuration.md#the-pack)). Each entry of the self-heals list and the docs list with no area gets the
  area of the file that its finding names. An entry that names no file keeps no area. An entry with an area keeps it.
  Then it makes each label of the map that GitHub does not have. When it cannot make one, it stops and gives no issue
  a label. Each open issue with no area label gets the area of the file that its body names, else the map's area for
  all other files. Because the loop already gives each open issue with no area its area when it reads the open issues
  (at most 20 on each read), you need `heals areas` only for the entries of the two lists, or to make all labels of
  the map and label all open issues in one pass. With no map in the pack, it changes nothing and exits 2.
- `heals check` checks each open entry of the self-heals list and of the docs list against main as it is now, and
  drops the entries that main fixed. One run reads the two lists, and writes each verdict to the entry's own list. It runs in the background and returns at once. The first reader reads the entries in a read-only copy
  of main, 10 entries to a call and 4 calls at once. It calls each entry open, fixed or unsure. The second reader then
  reads each entry that the first reader did not call open, and the verdict of the second reader counts for it. The
  first reader alone never drops an entry. Both readers use the defaults in `control-defaults.json`
  on Claude at medium effort. `control heals` sets another model for each.
  A fixed entry leaves the list as fixed when main changed the first file that its
  finding names after the entry was listed, or when main no longer has that file. A fixed entry whose file did not
  change stays on the list, marked `fixed-unchanged`, for you to read. Each other entry stays, marked `open` or
  `unsure`, with the reason of the model. A verdict with no reason counts as no verdict: when the second reader gives none, the
  entry stays, marked `unsure`. An entry that a batch card or a docs sweep card holds is not checked. A fixed entry of
  the docs list leaves it as an entry that a docs sweep card fixed does. When a review shows the finding of an entry again while the check runs, the check does not mark or drop that
  entry. The check costs about $0.02 for each entry at list price. `healscheck.json` in the state folder gives
  main's commit, the state, the progress of each step, the counts of the two lists (`counts`, with the part of the
  docs list in `counts.docs`), the dollars of each model, failed calls included,
  and, once done, how many entries each model called open (`open` under `models`). One check runs at
  a time: a second `heals check` exits 2 and gives the start time of the check that runs.
- `heals check stop` stops the check that runs. A stopped check drops nothing and marks nothing, and its record says
  `stopped`. When no check runs, it exits 2. `heals check stop <run id>` stops the check only when its `id` in
  `healscheck.json` is `<run id>`. When another check runs, it exits 2 and stops nothing. The Board's Stop check
  sends the id of the check that it shows.
- `heals fixed <id>...` is for the entries that the check marked `fixed-unchanged`, when you agree that main fixed them.
  Each one leaves its list as fixed, and the dropped entries keep it with the check of the model.
- `heals check keep <id>...` clears the `fixed-unchanged` mark of entries that you keep open. Each one stays on its list,
  and its check says `kept`.

  Both commands take ids of the self-heals list and of the docs list, and change each entry on its own list.

  For both commands, when an id is not an open entry with the `fixed-unchanged` mark, nothing changes and the command
  exits 2. When a review or the logs show the finding of an entry again after the check, the entry loses its
  `fixed-unchanged` mark.
- `heals fix` fixes the open comment and doc cleanups of the self-heals list, outside a card. It runs in the background
  and returns at once, with the count of entries and the cost estimate: the count times `heals.fix.estimate`. When a
  step runs on a model other than its default, or at an effort other than medium or no effort, it says "no estimate
  for these models" in place of the cost. Its
  entries are the open entries of effect `cleanup` whose finding names a file on main and has one of the words
  `comment`, `header says`, `doc says`, `docs say` or `describes`. It has four steps:
  1. The fixer model changes the comment and doc text of each file, at most 10 entries to a session, in a worktree of
     main. It calls each entry `FIXED`, `STALE` or `NOTCOMMENT`.
  2. Conveyor checks that no other file changed, that only comments or docs changed and that the file passes
     the size entries of the pack's `lint.commands`. A fix that puts a file over its size limit, or makes a file
     longer that was over it already, is left out, and the file's entries stay open with the size finding as the
     reason. This is because the lint of the landing would find the file too long, and no fix session may change a
     proved fix, so one long file would stop all the files of the run. A file on the size entry's exempt list is not
     checked. The proof also rejects edits to lines with tool instructions. These include `@ts-`, `eslint-`,
     `prettier-ignore`, `biome-ignore`, `v8 ignore`, `c8 ignore`, `istanbul ignore`, `shellcheck`, `noqa`,
     `type: ignore`, `lint-`, `gitleaks:allow` and `SPDX-`. You can change a comment on the next line.
  3. The judge model reads each fixed entry and the change of its file, with no words of the fixer. A file passes only
     when the fixer called each of its entries fixed and the judge graded each one `correct`.
  4. The second model takes each entry that did not pass, one entry to a session. It can start as soon as the
     file fails, while the fixer or judge still works on other files. Its change must pass step 2 again.

  Each of steps 3 and 4 lands the files that fit main in one commit. If main changed a file, Conveyor merges
  the two edits and checks the result against main again. It never chooses a side in a conflict. The second model
  takes the files that did not fit once more on the current text. Changes that pass the same checks land in a last
  commit. A file that main removed or moved stays out. Only comment and doc text can land. Each commit goes through
  `land-branch` with lint and without review or Test. Before that command, Conveyor takes a test slot and runs
  `test.checkCommand` once on the files together on current main. If main moves before the fixes land,
  Conveyor takes the landing turn and reads main again. It repeats the proof only for files that changed
  and runs the project check once on the new tree. Other cards wait to land until the fix lands or fails.
  Conveyor gives up the turn before it looks for a file that failed the check.

  If the check fails, Conveyor checks that same
  commit of main alone. If main fails too, Conveyor keeps the branch and reports the failure on main.
  If main passes, Conveyor checks each half until it finds the files that fail. Their entries stay open with
  the reason. If all files fail, Conveyor keeps the branch. The remaining files must pass
  together to land. If both halves pass but fail together, Conveyor keeps the branch for inspection.
  Grouping files for the project checks leaves the models, prompts, judge rules and size limits unchanged.
  A card's own checks stay the same. A lint finding stops that commit. Fixed and stale entries
  leave the list even if another commit fails. Each other entry keeps its reason.
  The models are the ones that `control heals fix.fixer`,
  `fix.judge` and `fix.second` set, else the pack's `heals.fix.fixer`, `heals.fix.judge` and `heals.fix.second`
  ([Self-heals fix](configuration.md#self-heals-fix)), else the defaults in `control-defaults.json`.
  Each session runs on the CLI of its model, with the same effort rules as `heals check`.
  The fixer and the second model can change files only in their worktree, and the judge only reads. A
  session that fails or gives no answer is started one more time. A Claude session is not started again when its
  output says a usage limit or a refused login. When the pack's model has no resolvable CLI, the command exits 2 and
  names it. One run at a time, and none while a `heals check`
  runs: a second start exits 2. A run of more than 600 entries exits 2. Up to 12 sessions run at once, within
  the account limits. A session ends after 25 minutes.
  `healsfix.json` in the state folder gives main's commit, the state, the progress of each step, the
  dollars so far, each landing and, once results are written, `counts` (`judgeLanded`, `secondLanded`, `staleDropped`
  and `open`). `judgeLanded` and `secondLanded` count entries whose step landed a commit (entries where main already
  held the change are not counted). `open` counts every entry that stays open. `healsfix-<run id>.jsonl` gives a line
  for each entry with the result of each step, its model and dollars, and the comment lines before and after.
  When the run ends, each step that ran has `started`, `ended`, `sessionSec` and `checkSec` in `healsfix.json`.
  The seconds add up across files. Sessions that ran together can add up to more than the time the run took.
- `heals fix land <run id>` starts the same landing for the saved branches of an ended run. Use the 12 digits
  (hex) from its run file or click **Land the saved work** twice on the Board. The dollar limit, model settings
  and judge still apply. Each new pass has its own branch, so a failed landing keeps its work.
  Conveyor keeps branches from up to three runs.
- `heals fix stop` stops the fix that runs. It lands what passed so far and leaves the other entries open.
  During a split, Conveyor lets the current check finish and keeps the branch if more checks remain. When no fix
  runs, it exits 2. `heals fix stop <run id>` stops the fix only when its `id` in `healsfix.json` is `<run id>`.

  On the Board, **Run comment fix with <fixer>** on the Self-heals tab runs `heals fix`, and **Stop the fix run** runs
  `heals fix stop <run id>` ([Self-heals tab](board.md#self-heals-tab)).

Findings that repeat:

- `pitfalls` prints the kinds of mistake that the review finds again and again, with a rule line for each that you can
  add to the project's card rules. It reads the findings the judge accepted in the last 30 days, also on cards that
  you gave back with `retry`. A finding that a later review of the same card gives again counts once. This includes a
  repeat that a later review names by its id, such as `[E1]`, and an unmarked repeat at a line that a fix moved. Such a
  repeat still counts when its first report is older than 30 days or was declined. It groups them by
  the area of the file each one names and by the judge's kind (`harm`, `self-heals`,
  `cleanup`, `already guarded` or `docs drift`). A `LIMIT CONFLICT:` finding is in the area of its own wrong output,
  not of the listed line that it quotes. The area is the one that `.conveyor/engine-areas.json` in the main checkout
  gives the file, when that file names it, else the one from the pack's `labels.areaPaths`. The command stops with the
  line number of a line in `.conveyor/engine-areas.json` that it cannot read. A group shows when it has 3 findings or
  more from 3 cards or more.
  At most 3 groups show, the largest first. Each group shows its count, 3 example findings with their cards and a
  proposed rule line from the judge's model. The judge runs on the account and the route that a review's judge uses. A
  finding that names no file is in the area "no area". Each call to the judge counts toward the day's spend.
  The Foreman runs it once a week and asks you about each proposed line. When you say yes, it files an issue, and a
  card adds the line to the card rules. A proposed line must not name the project, a login from the pack's `owners`,
  a commit author's full name, a URL, an e-mail address or an `@` login. When the judge gives no usable line for a
  group, the group shows why, and the command exits 1. With no
  group, it prints one line that says so.

Plans:

- `plan start --cli <cli> --model <model> --effort <effort> [--issue <n>] [--usd <dollars>] <message file | ->` starts a new plan
  with one model and prints its id. You choose the CLI (`claude`, `codex`, `opencode` or `antigravity`), the model
  and the effort. No seat of the belt is used. For Claude or Codex, choose a model on the Models page. An
  OpenCode model is `opencode:<provider>/<model>`. The effort must be one that the model takes. For `antigravity`,
  `agy models` must give its list. The CLI must be installed on this host. If one of these is wrong, nothing starts
  and the command exits 2. `plan step`, `plan mockup` and `plan resume` check the plan's CLI, model and effort again
  in the same way before each turn. `--usd` sets the cap of
  the plan in dollars. Without it, the plan has a cap of 20 dollars. A relative message file is read from the folder
  that you run the command in.
- `plan seed [--title <title>] [--name <filename.md>] [--source-path <path>] [--source-session <id>] [--cli <cli> --model <model> --effort <effort>] [--usd <dollars>] [--mockup <file.html>] [--shot <name> <file>]... <spec.md | ->`
  makes a plan from a Markdown spec and prints its id. No planner runs, so the plan has cost nothing. Its `state` is
  `seeded`, its `planRev` is 1 and its `run` is 0. The spec must be UTF-8 text of up to 300,000 bytes with no NUL
  byte. Pass `-` to read it from standard input. `--title` sets the plan's `name`, on one line of up to 80
  characters. `--name`, `--source-path` and `--source-session` are kept with the spec, as for `plan spec`. `--mockup`
  keeps an HTML page of up to 5,242,880 bytes as the mockup `v1`. Give `--shot` once for each screenshot, up to eight.
  `--usd` sets the cap, which is 20 dollars without it. If an input is not valid, the command exits 2 and makes no plan.
  For a spec that is too large, it prints the size in bytes.
  Start the first turn with `plan step`, or with `plan draft` if the spec leaves nothing to decide. The planner
  uses the CLI, model and effort that you gave to `plan seed`. If you gave none, add `--cli`, `--model` and `--effort`
  to that first command.
  For `POST /api/plans/seed`, send `repo` and a `spec` with `name` and `markdown`, and optionally its `sourcePath` and
  `sourceSessionId`. You can include `title`, `usd`, a `seat` with `cli`, `model` and `effort`, a `mockup` with `name`
  and `html`, and up to eight `shots` with `name` and base64 `data`. The reply gives `plan`, `repo`, `rev` and the plan's
  `url`. To start the first turn in the same request, add a `seat` and set `launch` to `step` or `draft`, with an optional
  `message`. The reply then gives `run` in place of `rev`. If that turn does not start, the plan stays and the error gives
  its id.
  For `POST /api/terms/<id>/plan-seed`, use the id of a terminal session, local or on the build host. You must be an
  admin with terminals unlocked, and the session must be yours. Send `path`, a `.md` file on the session's machine, with
  `preview` set to `true` to see the title, size, `sha256`, the `.html` mockups beside the file and the plans that match it.
  `inSync` is `true` for a plan that already has the same text. The preview uses the session's project unless you send
  `repo`. Send `fromSession` set to `true` in place of `path` to preview the newest `.md` file in the session's folder.
  Conveyor refuses a path that goes through a symlink. It allows one only for your home folder or a folder directly in
  `/`, such as `/tmp` on macOS. It refuses every path with `..` directly after a symlink. An `.html` mockup has `oversize` set to `true` if it is over the mockup
  size limit of the Conveyor host.
  Without `preview`, send `repo` and either `path` or your own `markdown`. This makes a plan, with an optional `title` and
  `includeMockupPath`. To update a plan, send `targetPlanId` and `targetRev` in place of these two fields.
- `plan step <id> [--cli <cli> --model <model> --effort <effort>] [--rev <planRev>] <message file | ->` sends your next message and
  starts the next turn. With `--cli`, `--model` and `--effort`, the turn runs on that CLI, model and effort, which
  are checked as for `plan start`, and the plan keeps them for its next turns. If the check fails, nothing starts and
  the plan keeps its CLI, model and effort. The planner gives each
  choice that you must make as a decision block in its answer: a fenced block that starts with three backticks and
  the word `decision` and holds one JSON object. A block inside another fenced block, or in a quote, is an example, and is not read.
  When the turn ends with an answer, the plan keeps each block that has the form of a decision as the decision
  `<id>`. A decision has 2 to 8 options, in order from A through H. Each option can include a static HTML or SVG
  preview in `visualHtml` and two lists of texts, `worksWellWhen` and `watchOutFor`. The Board shows the preview
  in a separate frame. It keeps the HTML, CSS and SVG as written. Scripts cannot run in the frame.
  When you ask for more options,
  the planner gets instructions to add E through H to the first four. An option's `pros` or `cons` can be a list of texts: the plan keeps it as one text, with "; " between the
  items. A list with an item that is not text is not kept. A `comparison` row can be an object of a text `label` and a
  list of texts `cells`, with one cell for each option: the plan keeps it as one list, the label and then the cells.
  A block with a row of more or fewer cells than it has options is not kept. A block of an id that the plan has replaces that decision, also when the decision has another name, and
  your pick stays when the new block still has that option. A turn keeps 12 blocks at most, a plan keeps 20 decisions
  at most, and a block over 65,536 bytes is not kept. For a block that is not kept, the talk gets a line with the
  role `note` that names the block and the reason. The turn still ends done. The blocks of a `plan mockup` turn are
  not read. Each Codex turn starts a new thread. In the talk sent to the planner, a line with the decision ID
  replaces each saved decision block. The planner gets the current decisions after the talk.
- `plan mockup <id> [--rev <planRev>] <message file | ->` starts a turn as `plan step` does. The planner must read a project file.
  A read after `cd` on the same command line counts if the file is in the project. A search from outside
  the project does not count. When the turn ends with an answer, the
  plan keeps the HTML page of the answer as the next mockup version, `v<n>`: the text from the first
  `<!doctype html` or `<html` (any case) to the last `</html>`, with `n` one more than the highest version of the
  plan. The plan keeps 10 versions: when it keeps an 11th, the lowest goes. A mockup that has another name, such as
  `mockup`, stays as it is. The talk gets the text outside the page, then `[mockup v<n> saved]`. Its line in
  `messages.jsonl` also has `mockup` set to `v<n>`, and each other line of the planner has `mockup` set to null, so
  the Board can tell a mockup turn from an answer that only ends with that text. A line with no `mockup` was saved
  before the plan wrote it. The Board takes such a line for a mockup turn when it ends with that text and its version
  is higher than the version of each mockup turn before it. An answer with no
  HTML page ends the turn failed with the reason "the answer has no HTML document", and the plan keeps nothing of
  it. A `plan resume` of that turn keeps its page as the next version too. Each chat or mockup turn gets, after the
  decisions, the findings of each review that you accepted into the plan (`plan decide <id> <finding> accept`) after
  the planner's last answer, with their review round,
  under "The review findings the owner accepted into the plan", then one mockup: the newest version, under "The
  newest mockup of the plan". When your last message starts with `Update mockup <name> ` and the plan has that
  mockup, the turn gets that one in its place, under "The
  mockup of the plan that the owner's last message names". Each is the whole page when it is 300,000 bytes or less,
  else a line that says it is too large to give. Each mockup turn also includes the UX design guide
  (`conveyor/rules/ux-design.md`); plain chat turns leave it out.
- `plan read-draft <id>` reads the saved revision, plan Markdown, issues and mockup name. In **Issues**, open
  **Issue body (as filed)** to read each issue. When the saved draft source differs from the filed body beyond
  whitespace and the `Plan:` footer, **Draft source Markdown (differs from filed body)** shows the source. The filing
  preview shows the footer and the issue numbers that replace `@1`, `@2` and so on. For a batch that names a file other than `plan`, only the issue source
  is available. Once filing starts, you can read the frozen batch.
  Choose **Edit draft** while the draft is current and idle. If you change a field, **Close**, **Cancel**
  and Escape ask before discarding your edits.
  **Save draft** checks the plan and issues together. You can save a partial fix and return to the editor.
  If a save fails, **Copy my edits** copies the plan and issues as JSON. **Load latest** asks before
  replacing your edits with the saved draft.
  A change saves one new revision without a model run. Review it and run **Preflight** again before filing.
- `plan edit <id> --rev <planRev> -` reads a JSON object with `markdown` and `issues` from standard input.
  Keep the same 1 to 40 issues in order, each with only `title` and `body`. The mockup stays the same.
  Each field takes up to 131071 bytes of nonblank UTF-8 text without NUL. The JSON limit is 16 MiB.
- `plan edit <id> --rev <planRev> <line> <choice>` fixes one entry in `draftPoints` without a model run.
  Use the plan line number from the entry. For `planItem`, give the issue’s position in the batch, counting
  from 1, or use `leave` to put the item under `## Not filed`. For a `notFiled` bullet that matches no item,
  use `remove` to delete it or `note` to keep its text as a note above the plan. Both choices include the
  bullet’s indented continuation lines. Check the new revision and line numbers before the next choice.
- `plan draft <id> [--cli <cli> --model <model> --effort <effort>] [--rev <planRev>] [<message file | ->]`
  asks the planner to write the plan and its issues from your choices and the newest mockup.
  Like **Re-draft plan** on the Board, this command includes all accepted findings from any review round
  that no saved draft includes yet.
  A chat, a mockup or a failed draft leaves those findings for the next draft.
  If the plan has a spec and no saved decision, you can draft from the spec alone.
  If you reopen a finding and accept it again, the next draft gets it again.
  If the plan and its batch are both saved, the planner gets both. To revise them, put your changes in a
  message file or use `-` to read them from standard input. When a draft turn includes a saved mockup, it adds a
  handoff instruction to carry the approved layout, responsive behavior, interaction states and recovery paths into
  the relevant issues without redesigning the mockup. To change seats, give all three seat options.
  For `POST /api/plans/<id>/draft`, send `repo` and `rev`. You can include a `message` with your changes
  and a `seat` with `cli`, `model` and `effort`. Either field can be left out.
  The planner returns one fenced block for `plan` and one for `issues` (three or more backticks or tildes,
  with optional horizontal space and the word in any case). The `issues` block holds a JSON array of issues with
  `title`, `body` and an optional `planItems` array. The numbers in that array count plan items from 1 in
  reading order, skipping fenced blocks and bullets under `## Not filed`. Conveyor adds each missing item
  under `## From the plan` in that issue. The saved issues contain only `title` and `body`.
  If the planner gives invalid item numbers, Conveyor keeps the valid assignments and flags the affected
  issues. Line choices, planner repairs and `plan artifact` leave those warnings open. Check those issues against the plan
  and save the full draft with `plan edit <id> --rev <planRev> -` before you run preflight.
  Escape every quote mark, backslash and line break inside a string. If a closed `issues`
  block fails to parse only because of unescaped quote marks, line breaks or tabs inside strings, Conveyor escapes
  them (up to 500 quote marks), checks that no text changed and that each issue has the right fields,
  writes the repair count (for example `10 quote marks repaired`) to the talk and events, and shows it on the Plan
  page. If a closing line is missing, Conveyor names the block. If repair fails, Conveyor gives the line,
  nearby text and the issue number when the error is inside an issue.
  For a small change that fits in one issue, the planner prefers one standalone issue.
  It uses a parent and parts for distinct phases. The command changes nothing and exits 2 while a decision has no choice or cannot be read, or the plan has no
  decision and no spec: "each decision needs a choice first". The message names each decision that cannot be read. When the turn ends with a readable draft, the plan keeps the plan block
  as the decision `plan`, and the batch `{"plan": "plan", "mockup": "v<n>", "issues": [...]}` as the decision
  `batch`, with the newest mockup version when the turn started. If there is no numbered version, each draft
  combines the previews (`visualHtml`) of your chosen options into one mockup named `decisions`. The batch names
  that mockup, or uses `null` if none of your choices has a preview. Before it saves the batch, `plan draft`
  checks that `plan file` can read it (1 to 40 issues). It also checks that each item of the plan is in a body,
  each control of the mockup is in a `Mockup lines:` range and on a `## Controls` bullet, and each body has the
  required sections and lines. When Conveyor can read both blocks, it saves the draft and the turn ends with
  `done`. The plan record lists the filing problems in `draftPoints`. Each entry gives the kind of problem,
  the issue number and line number where they apply, and the text of the check. Each save checks the draft
  again, including when `plan artifact` replaces the batch, its plan or its mockup. If a check cannot run,
  the list names the failed check. `plan preflight` and `plan file` run the checks again and file nothing
  if any check fails.
  `plan draft` can save the batch even if a decision or mockup changed during the turn.
  `plan preflight` and the first `plan file` check for these changes and check the review.
  The split settings apply when Conveyor starts a card.
  The message of the turn gives, after the form of the answer, the rules of form that these checks apply, with an
  example of each. These rules come with the plugin. When the message of a draft does not end with the rules as they
  are now, for example a draft that started before an update, `plan resume` sends the message again with them. When they are missing, `plan draft` and a `plan resume` of a
  draft start no turn, exit 2 and say so.
  If a block is missing, repeated or open, or the JSON still fails after repair, the turn ends with `failed`.
  Conveyor keeps the answer and its `formatError` in `messages.jsonl`. It leaves the previous draft in place.
  An `unreadable` entry in `draftPoints` blocks filing until you save a readable draft.
  A stop, the cost limit or a CLI failure that ends the run keeps its reason and saves no new draft. A draft keeps
  no decision block and no mockup of its answer. A `plan resume` of a draft that failed is a draft too. When the
  batch has valid JSON but the wrong fields or issue count, the turn fails. The next `plan resume` gives the planner that reason
  before the draft's message: "Your last draft failed this check: <reason>. Write the plan and its issues again so
  that this check passes." The chat shows this message as the owner's message of the new turn.
- `plan recover <id> [--rev <planRev>]` saves a draft that an older filing check rejected.
  The failed draft must be the last turn. Conveyor reads the answer from `runs/<n>.out` or, if that file
  is missing, from `events.jsonl`. It starts no paid turn. Conveyor replaces a saved plan or batch
  only if it can tell that you saved it before the failed turn ended. If either file was saved in
  the same second or later, recovery leaves both files in place.
  If you stopped the run, it reached its cost limit or the CLI failed before it finished, use `plan resume`.
  After recovery, check `draftPoints` in `plan list`. Use `plan edit` to fix a point, then run `plan preflight`.
- `plan repair <id> [--rev <planRev> [-]]` starts a paid turn for the open points that name issues.
  Conveyor leaves out invalid item numbers. If those are the only points, the turn does not start.
  The planner gets the remaining points and the issues they name. It returns only the changed issues.
  Conveyor checks the draft again. With `-`, the Board sends `draftPoints` and `issues` as one JSON object on stdin.
  Each issue has its original number (`at`), title and body. Conveyor checks that they match the saved draft before the run.
  If you change a decision or fix all the points the planner can repair after a repair stops, `plan resume` asks for a new draft.
  This also applies when only invalid item numbers remain.
- `plan resend <id> [--rev <planRev>]` asks the planner to correct the format of the unreadable answer.
  This paid turn sends only the answer and the format problem. The draft keeps its original decisions and
  mockup. If you changed either, run `plan draft <id>` to use the changes.
  On a failed turn with an unreadable answer, `plan resume` does the same as `plan resend`.
  If the planner sends back the wrong fields or issue count, `plan resume` includes that error too.
  Once you save an edit to the previous draft, `plan resend` refuses. For either failed turn,
  `plan resume` then asks for a new draft.
- `plan resume <id> [--cli <cli> --model <model> --effort <effort>] [--rev <planRev>]` runs the last turn again when it ended with no answer: it was stopped, it
  failed or it timed out. With `--cli`, `--model` and `--effort`, the turn runs on that CLI, model and effort, which
  are checked as for `plan start`, and the plan keeps them for its next turns. If the check fails, nothing starts and
  the plan keeps its CLI, model and effort. If the process that ran a turn was killed and the turn's CLI still runs, `plan resume` and
  `plan step` start nothing and exit 2: stop the turn first with `plan stop <id>`. If that CLI ended too, they record
  the turn as failed, with its cost, before the next turn starts.
- `plan stop <id> [--rev <planRev>] [<run> | --round <n>]` stops the turn that runs, with each process that it
  started. The messages, the events and the output of the earlier turns stay. If the turn ended before the stop got
  to it, the command says how it ended. With `<run>`, the command stops only that run: if another run of the plan
  runs, it stops nothing and exits 2. With no `<run>`, when the last review round of the plan runs, the command also
  stops that round, before the turn: each seat stops, the round's worktree goes, and `round.json` says `stopped`. A
  seat that ended before the stop keeps its own reason. The costs of the seats that ran, the Judge too, go into
  `plans/spend.jsonl` once. With `--round <n>`, the command stops only review round `<n>` and no turn: if another
  round of the plan runs, it stops nothing and exits 2.
- `plan pick <id> <decision> <option | none> [--rev <planRev>]` keeps the option you pick, for example `B`, as the
  `chosen` of the decision that the plan keeps as `<decision>`. `none` takes the choice away. A changed choice adds 1
  to the plan's `planRev` and makes the last review stale. The command changes nothing and exits 2 for a decision the
  plan does not have, an option the decision does not have, or while a turn runs: pick again when it ends.
- `plan budget <id> <dollars> [--rev <planRev>]` sets the plan's cost limit (`planusd`) in dollars and adds 1 to the
  plan's `planRev`. `<dollars>` must be a positive number up to `999999.999999`, with up to 6 decimal places. The
  command changes nothing and exits 2 for an invalid amount, a stale `--rev`, a live run or review, or an unfinished
  filing.
- `plan spec <id> [--rev <planRev>] [--name <filename.md>] [--source-path <path>] [--source-session <id>] <spec.md | ->`
  attaches or replaces `artifacts/spec/spec.md` on an idle plan. Conveyor accepts non-blank UTF-8 Markdown without
  NUL bytes up to 300,000 bytes. Pass `-` to read the spec from standard input. It refuses symlinks, non-regular
  files, stale revisions, active runs, active reviews, and plans where filing has started. When the content changes,
  Conveyor saves the new bytes, updates the spec metadata in `plan.json`, adds 1 to `planRev`, makes `batchFresh`
  `false`, and marks the latest review round stale. When the bytes match the stored spec, Conveyor prints
  `Spec unchanged` and keeps the spec text and `planRev`. If you gave a new source with `--source-path` or
  `--source-session`, it saves the new name and source, adds 1 to `planRev` and prints `Spec source updated`. The draft
  and the review stay fresh. If an earlier replacement stopped part way, the command first
  corrects the spec metadata in `plan.json`. If the new text was already in place, it also marks the latest review round
  stale.
  Each chat, mockup or draft turn gives the planner the whole spec, under "Author-provided spec". The planner treats
  the choices in the spec as settled and asks you only about the open ones. If the spec file is missing, is a symlink
  or was changed by hand, the turn does not start. Run `plan spec` again, then `plan resume`. If the plan was seeded
  with no `--cli`, `--model` and `--effort` and no turn has started yet, also give these three options to
  `plan resume`.
  For `POST /api/plans/<id>/spec`, send `repo`, `rev` and a `spec` as for `POST /api/plans/seed`. The reply gives the
  new `rev` and whether the spec or its source `changed`. For `POST /api/plans/<id>/spec-sync`, send `repo` and `rev`. Conveyor reads
  `sourcePath` again in the terminal session `sourceSessionId`, so that session must be live and yours, with terminals
  unlocked. If it cannot reach the session, it answers `409`: upload the new file with `POST /api/plans/<id>/spec`.
- `plan read-spec <id>` prints the stored spec as JSON with `name`, `sha256`, `bytes`, `updatedAt`, `sourcePath`,
  `sourceSessionId`, and `markdown`. `GET /api/plans/<id>/spec?repo=<repo>` gives the same JSON.
  The command computes `sha256` and `bytes` from `artifacts/spec/spec.md` and uses `null`
  when `sourcePath` or `sourceSessionId` is not set. It exits 2 if the spec is missing, a symlink, not a regular file,
  or over 300,000 bytes, or if `spec.md` was changed by hand. If `plan spec` fails while it saves, `plan read-spec`
  usually still prints the spec from before, but `planRev` can be 1 higher and `batchFresh` `false`. Run `plan spec`
  again to finish the update, or save a new draft to keep the spec from before. If you had already put the new text into
  `spec.md` by hand, the spec from before is gone. `plan read-spec` then exits 1 until Conveyor can mark the latest
  review round stale. After that, it prints the new spec with its new metadata.
  If `plan spec` stopped part way and the spec or a folder above it in the plan is now a symlink, each command that locks
  the plan names the symlink, fails and keeps `plan.json` as it was. `plan list` still works: it names the symlink on
  standard error and shows the metadata of the last spec that was saved in full. Put the real file or folder back, then
  run the command again.
  At any time, if a spec or a folder above it in the plan is a symlink, or a spec is over 300,000 bytes, `plan list` says
  why on standard error, shows `saved.review` as `false` and shows a batch that Conveyor drafted as not fresh. A review of
  a plan with such a batch does not start. The title in `plan list` does not come from such a spec. Put the real file or
  folder back.
  If the `artifacts` folder of a plan is a symlink, `plan list` also shows the plan with no decisions, no mockups and no
  batch. The other plans do not change.
- With `--rev`, `plan step`, `plan mockup`, `plan draft`, `plan spec`, `plan recover`, `plan resend`, `plan repair`, `plan resume`, `plan stop`, `plan pick`, `plan budget`, `plan review` and `plan preflight` change nothing and exit 2 if the plan's `planRev` (in
  `plan list`) is not that number, for example when a run started after you read it.
- `plan shots add <id> <name> <file>` copies a PNG, JPEG or WebP into the plan's `attachments/` folder
  and prints its id. A plan holds up to eight screenshots of up to 5,242,880 bytes each. The next planner
  prompt includes their paths. Run `plan shots list <id>` for each screenshot's id, name and path.
  Use `plan shots remove <id> <shotId>` to delete a screenshot.
  To include screenshots in the first message, add `--shot <name> <file>` to `plan start` for each one.
- `plan rename <id> --rev <planRev> - [--description <text>]` reads the name from standard input.
  Omit `--description` to keep the description or pass `--description ""` to clear it.
  Send the name on one line without a final newline
  or control characters. After Conveyor trims spaces at both ends, the name must have 1 to 80 characters.
  If the plan is busy or the revision has changed, the command changes nothing and exits 2.
  A new name keeps the id, brief and review. Run **Preflight** again before you file.
- `plan copy <id> --rev <planRev> -` takes a name the same way as `plan rename` and prints the new id.
  Wait for a planner reply and for any run, review or filing to finish. The copy keeps the conversation,
  decisions, mockups, specs, screenshots, description, linked GitHub issue, planner and cap. It starts at revision 1
  with no spend, draft, review or issues filed from the plan.
- `plan move <id> --to <project> --rev <planRev>` moves an idle, unfiled plan to another local project in
  `conveyor/host.json`. If a screenshot is missing, the plan stays in the source project.
  It keeps the plan id, revision, messages, screenshots, artifacts and spend lines, checks the copy,
  and removes the plan and its spend lines from the source record. It changes nothing and exits 2 if the
  target is unknown, invalid or the same project, if the revision changed, if the plan is in Trash, if a run,
  review or filing is active, if the plan has a filed issue, if a path uses a link, or if the target already
  has that plan id.
- `plan archive <id> --rev <planRev>` sets `archivedAt` to the UTC time. Archived plans stay in the list.
  Use `plan unarchive <id> --rev <planRev>` to clear the date.
- `plan delete <id> --rev <planRev>` moves a plan to Trash. Use `plan restore <id> --rev <planRev>` to
  bring it back. Wait for runs and reviews to end and finish any filing first.
  Conveyor keeps the files, costs and issue numbers. It sets `deletedAt` to the UTC time on delete and to `null` on restore.
- `plan purge <id> --rev <planRev>` permanently removes the plan folder and its screenshots from Trash.
- With `plan start --issue <n>`, Conveyor reads the issue from the project's issue tracker. On GitHub, that is the
  repository that `gh` uses. On another tracker, give the issue's key, such as `ABC-12`, or the number in
  it. A key with another project's prefix is refused. Add `--from <place>` to refuse an issue that the project no longer
  keeps in that place. The place is `github`, or the issue's link on another tracker. A Local Markdown issue has no link, so its place is `local:<folder>`. The Board sends it with each issue you pick. Conveyor saves the body as the plan description. The planner gets the issue number, title and plan description on each turn.
- `plan update-issue <id> --rev <planRev>` replaces the linked issue body with the choices you made and the
  plan Markdown. Run `plan draft <id>` first. Check the issue for changes in the tracker before you replace its body.
  The revision checks the local plan only. If the project now keeps its issues in another tracker or place than the
  linked issue, the command names both and changes nothing.
- `plan list` prints active plans as a JSON array, newest first, with `issueNum` (and `issueKey` and `issueUrl` on another tracker than GitHub), `description`, `shots`, `archivedAt`
  and what each one spent. Use `plan list --all` to include Trash and read the revision for a restore or purge.
  A plan started from a Local Markdown issue has `adminOnly: true`. Board members cannot see it. `plan list --member`
  leaves out these plans, and their reviews do not count in `seatUsd`.
  `unappliedCount` counts accepted findings still waiting for a draft. Each entry in `unappliedFindings` gives
  the review `round`, the `findingId` and the decision count (`decidedVersion`).
  `incorporatedFindings` lists the versions the last successful draft used.
  While a run or review is in progress, `live` gives its number (`run`), `kind` (`start`, `chat`, `mockup` or
  `review`) and start time (`startedAt`). `alive` is false if the runner has gone. `lastOutputAt` gives the last
  output from the planner, including partial mockup text. `usd` gives the cost so far. Each is `null` until Conveyor can read it.
  During a mockup run, `live.streams` is true for Claude Code and Antigravity and false for OpenCode and `codex exec`.
  `live.activity.reads` counts successful reads of project files. `live.activity.files` lists the last five paths
  relative to the checkout root. `live.activity.phase` reports the current phase (`starting`, `reading`, `thinking` or
  `writing`). `live.activity.recent` lists up to 15 recent activity lines. Once a live preview appears, `live.preview` gives its sequence number (`seq`),
  SHA-256 hash (`sha256`), size (`bytes`) and time (`at`). A tool call clears the preview and sets `bytes` to 0.
  A plan's `runUsd` is
  the mean cost of one run of the plan, from the runs that have a price, or `null` when no run has one. Its `title` is
  the leading `# ` heading of the saved plan draft, the first `# ` heading of the spec, or the first line of the first
  message, in that order. The heading of the spec is not used if the plan has a `name`. Conveyor trims longer titles
  on a word boundary with `…`, to 80 characters at most. If you rename the plan,
  `plan list` also returns `name`. The Board shows `name` in place of `title`. Its `ground` is the grounding
  state of the plan's runs: `running` from the start of a run until it has its read-only worktree and the plan has 1
  decision or more, then `complete`. It is `failed` when the worktree could not be made, or when a run ended and the
  plan had no decision. It is `pending` before the first run starts, and on a plan that ran before you updated
  Conveyor until its next run starts. A change of `ground` does not change the plan's `planRev`. Its `spec`
  gives the `name`, `sha256`, `bytes`, `updatedAt`, `sourcePath` and `sourceSessionId` of the plan's spec, or `null` when
  it has none. To get the text, run `plan read-spec`. Its `saved` tells
  if the plan has 1 decision or more and each has a choice (`plan pick`; a decision saved as `plan` does not count), or has a spec and no decision. It also tells if the plan has a mockup, a review that is done and not stale, and its issues filed. Its `mockups`
  gives the `name` and `sha256` of each mockup, the last changed at the end. Its `decisions` has the text of each
  decision of the plan, by name, read as JSON, or `null` when the text is not JSON. Its `decisionNames` gives the name
  that each one was saved as, and its `decisionShas` the `sha256` of each one's text, in the same order. The decisions
  `batch` and `plan` are not in them. Its `batchFresh`
  is `true` when the plan has a decision `batch` that `plan draft` made from the decisions, mockups and
  specs as they are now. For a batch that you kept with `plan artifact` on a plan that no draft has kept a batch for, it
  is `true` until a spec changes. After a spec change, a batch of either kind stays out of date even if you put the
  earlier spec back. Run `plan draft <id>`, or keep a changed batch if no draft has kept one. `batchFresh` is `false` when the plan has no
  `batch`, or when a pick, a decision, a mockup or a spec changed after the draft turn started, while it ran too. Its `sharedAccount` is `true`
  when the plan's last run started on a Claude account that can hold back the cards because every Claude account on the
  host can, else `false`. A run through
  a Claude proxy uses the builder's account and gives `false`.
  Its `round` is the plan's last review round as `plan review` keeps it, or `null` when the plan has none.
  While that round runs or if it stops or fails, `previousP0` counts open P0s in the last completed round. The
  round's `manifest` gives the `artifact` and `sha256` of each decision, mockup and spec that the round reviewed. Its
  `seatsMax` is the most reviewers that `plan review` takes. Its `seatUsd` gives the mean cost of one review seat on
  this host for each CLI, model and effort, with `n`, the count of seats in the mean. A seat that reached no model is
  not counted. Its `batch` gives the `at`, `title` and `body` of each issue of the batch, in order, as `plan file`
  files them, with `ui`, the visible change as the pick reads it (`seen`, `section`, `approved`) and `benefit`
  (`hold`, `missing` or `ok`): the batch that a filing froze, or else the decision `batch` when a filing can read it.
  It is `"refused"` for a decision `batch` that a filing does not take (with `batchMissingMockup` when a valid unfrozen
  batch names a mockup the plan no longer has), and `null` when there is neither. Its `filing`
  gives the `state` and `reason` of the filing journal, `running` (whether its filing command still runs), `queue`
  (`true` or `false`), `queued` (the UTC time of the release, or `null`), and the
  state of each issue: `null` before a filing. For a filing in another tracker than GitHub, `filing` also gives its
  `tracker` type, and each issue its `key`.
- `plan artifact <id> decision|mockup|spec <name> <file | ->` keeps a decision, a mockup or a spec of the plan, in
  `artifacts/` of its folder. It refuses symlinks and non-regular files. A changed text adds 1 to the plan's `planRev` and makes the last review stale. The same
  decision or mockup text again changes nothing. A spec follows the rules of `plan spec`, also for the same text again: the
  plan must be idle, with no filing started. The name `spec.md` replaces the spec that `plan read-spec` prints, and its
  metadata.
- `plan review <id> [--rev <planRev>] --seat <cli>,<model>,<effort>,<lens>... [--judge <cli>,<model>,<effort>]` reviews the plan with 1 to
  6 reviewers, and then with a Judge if you give one. The Judge is not one of the 6. Reviewers on CLIs other than Codex
  run at the same time. Then each Codex reviewer runs on its own. Each seat is
  checked as `plan start` checks its model, and runs read-only. The lens is a word in small letters that tells the
  reviewer what to look for most, for example `csp` or `scope`. A reviewer does not see the work of the others. The
  Judge sees the findings, but not which seat gave each one. Each reviewer and the Judge get the newest mockup
  and the one the batch names if it differs. Before the seats start, the review keeps a copy of the
  talk and the artifacts that no one can change, in `reviews/<n>/packet/`, with the commit, the `planRev` and the
  checksum of the artifacts. The round is in `reviews/<n>/round.json`: each seat with its status, and each finding
  with three fields apart. `quoteMatch` says if its quotes are true for the commit and the copy of the artifacts,
  `verdict` is the Judge's and `disposition` is yours. The consensus of a finding counts each reviewer seat, the
  failed ones too. Findings that the Judge names as the same flaw, also through other findings, count as one flaw.
  If no reviewer answers in the required form, the round is `failed`. Each failed seat has a reason in `round.json`.
  The Board's review drawer shows each failure reason and the number of open P0 findings from the last
  completed round that still block filing. If at least one reviewer answers in the
  required form, the round is `done` and keeps the findings even if the Judge fails.
  If the review command fails after its worktree is made, `round.json` says `failed`, and the worktree goes. A review does not start while a turn runs, or when the plan has spent its cap. It also does not
  start, and exits 2, when `batchFresh` in `plan list` is `false`: "the plan has no draft of its issues for the
  decisions as they are: run plan draft <id>". Its seats are not
  stopped at the cap. Their costs go into `plans/spend.jsonl`. The costs of the reviewers go there before the Judge
  starts, so a stop while the Judge runs keeps them. A Claude seat keeps no session of its CLI. A Codex seat keeps a
  session file while it runs so Conveyor can price it, and Conveyor removes that file once priced, before the next seat
  starts, so no other seat can read its work there.
- `plan decide <id> <findings> accept|defer|decline|open [<reason file | ->] [--round <n> [--decided <counts>]]`
  records what you do with one finding of the last review, for example `F1`, or up to 200 findings separated by commas
  with no spaces, for example `F1,F2`. All findings in the call are saved together under the plan's lock; if any finding
  is missing, duplicated or stale, nothing changes and the error names it. `decline` needs a reason with some text, and
  the decline goes into `reviews/exceptions.jsonl`. `open` takes back what you recorded, and removes the decline from
  `reviews/exceptions.jsonl`. On the Board, click **Reopen** on a decided finding to do the same.
  `accept` marks the review stale with `staleBy: "accept"`: change the plan, then review it
  again. The round still takes decisions on its findings until a decision, mockup or draft changes, which sets
  `staleBy: "change"` and locks decisions. Changing the last accepted finding to `open`, `defer` or `decline` clears
  `stale`, and changing the finding named in the stale reason updates it to a remaining accepted finding. With
  `--round <n>`, the command changes nothing when `n` is not the last review round, because each round numbers its
  findings from `F1` again. Each finding of a review has `decided`, the count of times `plan decide` recorded it. With
  `--decided <counts>`, pass one count per finding in the same order, separated by commas; the command changes nothing
  when any finding's count does not match, for example when someone else recorded it after you read the review.
  For `POST /api/plans/<id>/decide`, pass either `finding` (with optional `decided`) or `findings` (1 to 200 unique
  `{finding, decided}` objects), along with `repo`, `how`, `round` and `reason` for `decline`.
- `plan gate <id>` exits 0 if you skip review. It exits 2 if the last completed round has an open P0 finding.
  Use `plan decide` to accept, defer or decline each P0. If the round is stale or a later review stopped or
  failed, run `plan review` again. A completed review replaces the previous result. When the gate passes,
  it names the last completed round and lists the findings you declined in that round.
- `plan preflight <id> [--rev <planRev>]` makes each check of `plan file` and files nothing. It writes nothing to the issue tracker. It exits with
  the first refusal: the gate (`plan gate`), a batch that is not of the form below, an issue whose title or body is
  over 131071 bytes (the largest argument of a command on Linux), or a check of `planissues --check`
  (an item of the plan in no body, a `Mockup lines:` range outside a fenced code block that is not `M<a>-<b>` or `M<a>`,
  a `Mockup lines:` line outside a fenced code block in a batch with no mockup, a control of the mockup in no range or on
  no `## Controls` bullet of its issue, an issue with `Mockup lines:` and no `## Controls` section or with a control that
  needs an action and no `## Done when` bullet operates, an issue with no `## Cause`, no `## Design` after
  `## What to build`, no `## Done when`, no `Benefit:` or `Guards:` line, or text the privacy check flags in a public
  repository), or a repository that `gh` files in and cannot read. For another issue tracker, the last refusal is a place for
  new issues that gives no answer, such as a Linear project that was deleted.
  If you change a decision, mockup or spec after `plan draft <id>`, both `plan preflight` and the first `plan file`
  refuse the draft. Run `plan draft <id>` again. If a filing stopped after Conveyor saved its journal,
  `plan file` resumes with the frozen batch even if a decision or mockup changed.
- `plan file <id> [--rev <planRev>] [--queue]` files the plan's batch. The batch is the plan's decision `batch` (`plan draft <id>`, or `plan
  artifact <id> decision batch <file>`), so the review reads it too. With `--rev`, the command files nothing when the
  plan is at another revision: for example, when another session drafted the batch again after you checked it. The
  Board's **File** gives the revision you confirmed. It is one JSON object: `{"plan": "<decision>", "mockup": "<mockup>",
  "issues": [{"title": "...", "body": "..."}, ...]}`. `plan` names the decision that holds the plan's Markdown.
  `mockup` names the approved mockup, and can be left out. `issues` has 1 to 40 issues. A single issue stands alone
  and can have a `Mockup lines:` line. With several issues, `@1` is the umbrella and `@2` to the last are its children,
  in order. Conveyor does not build the umbrella, so it cannot have a `Mockup lines:` line outside a fenced code block. The command
  first makes each check of `plan preflight` on a frozen copy of the batch. Then it files the issues held
  (`planissues`), makes sure that each is held and has no built label (the `labels.built` setting), attaches each
  child to `@1` (`parts`), and stores the mockup for each issue with a `Mockup lines:` line (`mockup`). The command
  ignores examples in fenced code blocks. With `--queue`, after all issues are ready, attached and have their mockups,
  the command releases the batch's single issue, or all children (including those with `Depends on:`), in one write as
  `control release` does. For a batch of two or more issues, it first holds the parent on purpose before it releases
  any child. The parent stays held. The Board does not mark it as new, and the Foreman gets no wake for it. An
  issue with no live benefit stays held and is named in the receipt.
  The plan's `filing/journal.json` records each issue's link, its digest (sha256), `queue` (true or false), `queued`
  (the UTC time of the release, or null) and each step done. A journal with neither field reads as `queue` false and
  `queued` null. A filing is `done` only when each issue is ready and, with `queue` true, `queued` is set. When a
  step fails after each issue is filed, run `plan file <id>` again to go on: it keeps the journal's `queue` value, and
  if only the release failed, the issues stay held and the next run releases them without filing again. Passing
  `--queue` for a filing that started without `--queue` is refused. When a filing goes on with at least one issue already filed and `planissues` refuses the issues left before it
  asks GitHub for one, the filing stops with no issue ambiguous and exits 2: run `plan file <id>` again when the cause
  is fixed. When no issue is filed yet, a refusal removes the filing folder and exits 2, so you can fix the batch and
  run `plan file <id>` again.
  The command files in the project's issue tracker. When the tracker has no sub-issues, the children are not attached
  to `@1`, and the receipt says so. To go on with a filing after the project moved to another tracker, or to
  another Linear workspace, Linear project or Azure DevOps area path, set it back first: the command refuses the filing until then.
  If you change the tracker while a filing runs, the next issue is not sent to it. The filing stops with no issue
  ambiguous and exits 2. Set the tracker back, then run `plan file <id>` again.
  When a create fails or stops part way, the command stops and exits 1. It prints each issue as reconciled
  (filed, with its link), ambiguous (asked of the tracker with no answer back: look for it there) or not filed. After
  that, `plan file <id>` prints the journal and files nothing again, so no issue is filed twice. Look for the
  ambiguous issue in the tracker. Then run `plan file <id> --found <its link>` if it is there, or
  `plan file <id> --not-filed` if it is not. To answer only for the journal you read, put
  `--rev <planRev> --journal-sha <sha> --at <k>` before either answer. Use `filing.digest` from `plan list`
  and the position of the single ambiguous issue. If either changed, the command refuses your answer.
  On another tracker than GitHub, give `--found` the issue's key, such as `ABC-12`, or its link. When the tracker
  keeps no title history, `--found` compares only the issue's title and body as they are now. A space at the
  end of a line of code counts as a different body.
  On GitHub, the link must be an issue link of the repository of the filing: the
  one `gh` filed in when the filing started (`GH_REPO`, else the repository of `gh repo set-default`). `--found`
  reads the issue from the tracker, and refuses it and changes nothing when its title or body is not that of the
  ambiguous issue as `plan file` files it, or when the issue was opened with another title and renamed since. It
  also refuses the issue when the filing of another plan in the same repository has an issue under that number. It
  also refuses the issue when that filing began before the issue was opened and has an issue with the same title and
  body and no link back: while that filing runs, or when GitHub has too few other issues of that title and body,
  opened with that title, for its ambiguous issue and for each such issue of other filings that began before one of those issues was opened. Settle the
  ambiguous issue of that plan first, then look for yours again. The command records it (with `--found`, it holds the issue too) and files the issues after the last one filed. When the
  journal names no repository and no filed issue link, `--found` refuses each link and changes nothing. The same
  issue from another filing of the plan, in another repository, can look the same on GitHub, so the link you gave
  can be the wrong one. Look for the ambiguous issue by hand in each repository the plan can have been filed in. If
  you find it, file the rest of the plan's issues in its repository with `planissues --filed <its number>`, as the
  refusal shows. For a plan with a mockup, the command also gives `--mockup` with the plan's mockup file. Only if it is in no repository, remove the journal and run `plan file <id>` again.

  Each turn runs in a copy of the main branch that the model cannot change. The model can read the files. It gets
  the whole talk each turn, then the plan's decisions as they are when the turn starts (`plan artifact <id> decision`),
  but not the decisions `batch` and `plan` of a filing. One turn runs at a time in a plan. The plans are in the folder `plans/` of the state
  folder: `plan.json` (the plan's record), `messages.jsonl` (the talk), `events.jsonl` (the text as the model writes
  it, one event a line) and `runs/` (the output of each turn). `plans/spend.jsonl` holds what each turn spent. The
  planner's line in `messages.jsonl` and the end event of a turn have `usd`, the cost of that turn. Lines and events
  that a turn wrote before this field was added have no `usd`. When
  the plan has spent its cap, or the cost of a turn is not known, `step` and `resume` exit 2 and start nothing. A
  turn stops when its cost gets to the part of the cap that is left. A Codex turn reads its cost from the session
  file Codex keeps as it runs. A CLI that gives its cost only at the end of a turn stops there. Only the user that
  runs Conveyor can open the folder `plans/`. A plan writes no card record and no control record, so its errors,
  costs and rate limits do not stop a card. A Claude plan uses the default login, or an account in the host file's
  `accounts`, whose usage limit does not hold back the cards. These are the cards on the project's seats and the
  cards on their own seats (`control card`). If each account can hold back the cards, the plan uses the default login,
  and its start event in `events.jsonl` has `sharedAccount: true`. While the usage guard holds back the cards on that
  login, `start`, `step` and `resume` exit 2. Through a Claude proxy, a plan uses the builder's account.

Lanes and the Foreman:

- `lane fast create | review | land | reset [--drop <sha>] | tell <message>` and `lane research create`
  ([Lanes](lanes.md)). In a fast lane, `gh issue edit <n>` edits an issue in the project repository and refuses another
  repository's issue. The fast lane also allows these plain `gh` subcommands with no environment prefix or wrapper:
  `issue create`, `issue comment`, `issue view`, `issue list`, `issue status`, `pr create`, `pr comment`, `pr edit`,
  `pr view`, `pr list`, `pr status`, `pr diff`, `pr checks`, and `repo view`. It refuses any other `gh` command (for
  example `gh issue close`, `gh run view`, or `gh api`), `gh-write` (including `conveyor.sh gh-write`), a `gh` call with
  an environment prefix (such as `GH_PAGER=cat`), and any other non-data command that names `gh`. Plain read,
  metadata, check, and syntax-check commands (`cat`, `head`, `tail`, `nl`, `wc`, `ls`, `stat`, `file`, `cmp`, `diff`,
  `chmod`, `shellcheck`, `sed -n <range>p`, and `sh`, `bash`, or `dash` with `-n` and no environment prefix) may name
  files whose paths include `gh`. In a fast lane,
  `conveyor.sh control release <n>...` releases held issues in the project record and refuses another project's record.
  For research, set `cli`, `model` and `effort` under `lanes.research` in
  `.conveyor/project.json`. Choose `claude` (default), `codex`, `opencode` or `antigravity`. Use the command
  that `create` prints to keep the session from calling your MCP servers. OpenCode reads the model and effort
  from `research.opencode.json`. The printed command gives each session a private scratch folder.
  Claude Code saves the working folder there after each Bash call. If you start Claude Code directly,
  it uses `/tmp/claude-<hex id>-cwd`. Bash and the Edit tools can write in the session's scratch folder.
  If an existing research lane worktree
  is on a branch with no tracked changes, `create` puts it on a detached HEAD at that commit and keeps the
  branch. In a research lane, `research-file --view <issue>` reads one issue by number from the project
  repository and prints its title, state, labels, body and comments as JSON.
  In either lane, run `research-file <title> [--mockup <file> | --no-mockup "<reason>"] [--attach <file>] < <body>`.
  Use the same options for body edits. Existing local files named by a path under `~` or `$HOME`, untracked files
  under `reports/`, or an absolute path outside a checkout of the project, need `--attach <file>` or `--mockup <file>`.
  Other paths and text pass without a check. The pack setting `review.pageFiles` names paths that need a design or a reason.
  For several views use `--view-click`, `--omit-view` and `--last`. Run `research-file --mockup-update <issue> <file>`
  to replace the design. See [Lane files](lanes.md#lane-files).
  `research-file --plan <spec.md> [--title <title>] [--mockup <file.html>] [--shot <file>]...` makes a plan from a Markdown
  spec on the project's Conveyor host. `research-file --plan <spec.md> --update <planId> [--rev <rev>]` replaces the spec
  of a plan. Both print the plan's id and its Board address, and run no model.
  `research-file --edit <issue> [--title <title>] < <body>` edits an issue in the project
  repository, refusing bodies over 65,536 characters or another repository's issue. In a research lane,
  `research-file --release <issue>...` releases up to 20 held issues in the project record, refusing missing or
  foreign issues.
- `foreman [--new] [<claude argument>...]` starts Claude Code by default. Run it at the root of the main checkout,
  outside a card or lane. The project must have a pack and a record in the host file.
  Use `foreman --cli <name> [--model <name>] [--new]` to choose `claude`, `codex`, `opencode` or `antigravity` (the `agy` command)
  and an optional model for this launch only. The builder and reviewer keep their settings. Only Claude accepts extra arguments.
  It resumes the last session if it can, unless you give `--new`.
  For the other three commands, Conveyor makes a private folder under `clients/<name>` in the group's Foreman
  folder. Conveyor checks the [minimum version](foreman.md) before the CLI takes the role.
  You can use your usual CLI sign-in or an API key from your shell. The private folder keeps
  your hooks, MCP servers and plugins out of the session. Run `foreman login --cli <name>`
  to sign in to the private profile for `codex`, `opencode` or `antigravity`, then start the Foreman again.
  The [terminal Foreman](foreman.md) can read tracked project files without an exact path in your
  message. It needs a valid ruling to add, change or delete a rule or profile line.
  Codex and Antigravity can take a tracked PNG, JPG, JPEG or WebP image up to 10 MiB.
  An eligible retry under [Standing yes](foreman.md#standing-yes) runs without a question.
  For a retry outside that rule, select **Approve** or **Decline**.
- `foreman status [<project>]` prints the state of the Foreman's projects as short text ([Foreman](foreman.md)).
- `foreman.sh note <card> <text>` is how the Foreman says what it does about a blocked card. `--ask <question> --options
  <file>` asks you a question with two to four answers, and Conveyor runs the step of the answer. `--answer <answer>`
  sends the answer that you gave in the Foreman's picker. See
  [A blocked card that the Foreman takes](foreman.md#a-blocked-card-that-the-foreman-takes).
- `foreman note-drop <line>` removes each line equal to `<line>` from the Foreman's `plugin-bugs.md` and prints how
  many it removed. `<line>` is one note line that starts with `- `. When it removes none, it prints 0, and this is not
  an error.
- `auto on | narrow | off | status | band | rules` is the Foreman's auto mode ([Foreman](foreman.md)): `on` and
  `narrow` start it, `off` ends it, `status` prints one line about it, `band` prints its state for the plugin's band,
  and `rules` prints what the Foreman is told while it is on. `conveyor.sh auto decide` is its decide step. `auto
  standing` prints the standing kinds of yes that are on, `auto standing <kind> on|off` turns one on or off, `auto
  standing <kind> how` prints the rest of the rule of `release-check` or `review-retry`, and `auto act <kind> <what>`
  logs a step taken under a kind that is on ([Foreman](foreman.md#standing-yes)). The watcher
  and the engine log each `review-retry` themselves, so the command refuses one that you log by hand.

Setup and the engine:

- `setup [--owner <name>] [--product <path>]... [--test <command>] [--tracker-file <file>] [--survey yes|no] [--test-patterns yes|no] [--file-command yes|no]
  [--test-map yes|no] --fast-lane yes|no --research-lane yes|no [--pin] [--foreman]` and `doctor` ([Setup](setup.md)). `--tracker-file <file>` reads the pack's `tracker` JSON object from `<file>` (no secrets, only `authRef`). When `origin` is a folder on this machine, setup sets `forge` to `"none"` (and defaults to the Local tracker when `--tracker-file` is omitted). Switching `tracker.type` on an existing pack refuses while cards run and holds open issues on the new tracker. Setup skips label creation and prints one line when the tracker reports `create_label: false` (such as Azure DevOps). Yes to a lane makes that lane
  ([Lanes](lanes.md)). If the project has no pack and no tests, use `--no-tests` in place of `--product` and `--test`.
  `--lint <command>` with `--lint-files <pathspec>`, or `--lint no`, answers the lint question. `--rule-files yes|no`
  answers if each card reads the project's `CLAUDE.md` and `AGENTS.md`. `--no-tests` also takes `yes` or `no`.
  `--spine yes|no|later` answers the Card Spine question, and `--spine-files <test file>`, once
  for each file, gives the list on yes ([Setup's Spine question](configuration.md#setups-spine-question)). `--link yes|no` answers if each card's worktree links the dependency folders that setup found,
  and `--worktree-setup <command>` installs them in each card's worktree instead.
  `--lean-settings yes|no` turns off Claude Code's prompt suggestions and away summaries and caps skill descriptions at
  400 characters on this machine, or takes these settings away
  ([Setup](setup.md#setup)). Given alone, it changes only these settings. `--auto-allow yes|no` adds one Conveyor allow
  sentence to `autoMode.allow` in Claude Code's user settings on this machine, or removes it
  ([Setup](setup.md#setup)). Given alone, it changes only this setting.
  `doctor` also tries each of the pack's lint commands once in the main checkout: a command with `{files}` on one
  tracked file that its `files` match, a command without it as it is. It prints one line for each command: `ok`,
  `findings: <n>`, `missing: <tool>`, `error: <first line>`, or `empty` when no tracked file matches (the command is
  not called) ([Lint](configuration.md#lint)). Pass `doctor --no-project-commands` to skip the pack's runnable lint
  commands: `doctor` prints `lint command <n> (<run>): not run (--no-project-commands)` for each one and does not
  count skipped commands as faults.
  `doctor` also checks that Conveyor finds the project's tools ([Setup](setup.md#setup)). With a separate build
  machine, it makes this check there over ssh.
  When `test.cardSpine` lists a file, `doctor` shows a `missing` line for each file of the list that git does not
  track, as a card's Test step stops at that file when the step runs. It shows a `warning`
  line when the rule Skip the Test step is on, as no card then runs the Spine. When the Spine's total time is over 120 seconds and that rule is off, it shows
  the note "The Spine takes <n> s: each card's Test step runs it" ([The Card Spine](configuration.md#the-card-spine)).
- `setup pack-commit` shows the pack's change that is not committed. `setup pack-commit yes` commits only the pack on
  the default branch, and `setup pack-commit no` commits nothing ([Setup](setup.md)). When the rule "Push when a card
  lands" is on, `yes` also pushes the commit, through the project's pre-push hook. The push runs in the background,
  so the command does not wait for the hook. The command names the push's log, in `pushlogs/` in the state folder.
  If the push fails, the commit stays, and main's next push takes it.
  With `setup pack-commit yes --wait`, Conveyor waits for the push and checks that the remote default branch points
  to the commit. Run it again to push the same commit if the push failed.
- `install <commit>` installs that commit read-only.
- `take [wait] [--force] | stale`: a project that follows `main` or releases takes the newest commit when it passes its check. When `updates.pin` is set or `updates.mode` is `notify` or `off` in the host file, `take` only records `.head` and does not switch commits or restart services unless you pass `--force`; `take wait` still installs a project's first commit (the pinned commit when `updates.pin` is set) and repairs a missing install without switching an existing commit.
- `self-update policy [<key>=<value>...] | pin <tag|sha> [--version <v>] [--by <actor>] [--reason <text>] [--now] | unpin | check [--channel releases|main] [--force] [--json] | status [--json] | versions [--limit 20] [--json] | apply [--target <sha|tag>] [--now] [--auto] | rollback [<tag|sha>] [--now] [--reason <text>] | cancel`: manages machine-wide Conveyor updates in the host file (`$XDG_CONFIG_HOME/conveyor/host.json`), update cache (`$XDG_CACHE_HOME/conveyor/update-check.json`, or under `$HOME/.cache`), and detached switch state (`$XDG_CONFIG_HOME/conveyor/machine/self-update.json` and `self-update-history.jsonl`). `policy` reads or sets `mode` (`auto`, `notify`, or `off`), `channel` (`releases` or `main`), `when` (`idle` or `window`), `window` (`HH:MM-HH:MM` UTC), `every` (15 to 1440 minutes), and `keep` (2 to 10 installs). `pin` writes `updates.pin` immediately when `<tag|sha>` resolves to the running commit; otherwise it runs the detached switch and writes `updates.pin`. `unpin` clears `updates.pin` to `null`. `check` looks up the latest release (falling back to `git ls-remote --tags` when `gh` is unavailable or unauthenticated) or `main` commit once per `every` interval, enforces a 60-second cooldown with `--force` (refusing the other channel while the cooldown is active), and caches release notes capped at 16384 bytes. `status` makes no network calls and reports the running version, machine loop commit, default version, policy, pin, launcher state (`user-managed`, `homebrew`, `absent`, or `other`), local installs, active cards, release runs, and each project's pin or refused state. `versions` makes no network calls and merges local installs (`local: true`, `running`, `previous`) with cached published releases, up to `--limit` (1 to 50, default 20). `apply` runs a detached five-phase switch (stage, pre-check, drain, apply and restart, verify) locked by `self-update.lock`; without `--target`, it fetches the latest commit or release for `updates.channel` first, exits with the reason and changes nothing if the fetch fails, and on `main` leaves everything unchanged and says the engine is up to date when the fetched commit matches or is an ancestor of `default-version`; `--auto` skips when policy or `updates.pin` holds updates, and `--now` drains immediately unless a release run is active. An installed Board runs `self-update check --json` on each update cycle and writes `conveyor-update.json` in its output folder. It starts `self-update apply --auto` when all of these hold: `updates.mode` is `auto` (the default), `updates.pin` is `null`, no update worker holds `self-update.lock`, the target is not skipped in `update-dismissed.json` or refused by a project, the last entry for that target in `self-update-history.jsonl` is not an automatic attempt that ended `failed` (`failed-before`) or `idle` with error `cancelled` (`cancelled-before`, or `history-invalid` when the file is unreadable or a symlink), and `updates.when` allows it (`idle`, or the UTC time is inside `updates.windowUtc`). Outside `updates.windowUtc`, `conveyor-update.json` stays populated. After a failed automatic check, the Board waits one hour before it checks again. Every switch refreshes `default-version` and a regular-file `$HOME/.local/bin/conveyor`, leaving symlinked launchers untouched. `rollback` switches to the previous local version (or the given `<tag|sha>`) and writes `updates.pin` so auto-update stays paused. `cancel` delegates to `machine-restart --cancel` to stop a waiting drain and exits `1` once the restart has begun.
- `tracker detect [--json] [--remote <name>]`: parses the configured Git remote (or `--remote <name>`, defaulting to `origin`) into suggested `tracker` and `forge` coordinates for GitHub, GHES, GitLab (including nested subgroups), Azure Repos, and bare SSH remotes. Strips userinfo from `http` and `https` URLs before printing `remoteUrl`.
- `tracker capabilities [--type <github|gitlab|azure-devops|linear|jira|local>] [--json]`: prints the default capability flags for `--type`, or for the project pack's `tracker.type` (default `github`). Without `--type`, it refuses an invalid `tracker.host` or `tracker.repo` for `github` and `gitlab`, an invalid `tracker.authRef` or `tracker.useWorkItems` for `gitlab`, an invalid `tracker.host`, `tracker.stateMap`, `tracker.markdownFields`, or empty `tracker.authRef` for `azure-devops`, an invalid `tracker.host`, `tracker.team`, `tracker.project`, `tracker.stateMap`, `tracker.syncPriority`, `tracker.forge`, or empty `tracker.authRef` for `linear`, and an invalid `tracker.host`, `tracker.project`, `tracker.queueFilter`, `tracker.stateMap`, `tracker.forge`, or empty `tracker.authRef` for `jira`. GitLab reports `edit_history` as `no` and `close_on_push` as `yes`. Azure DevOps reports `close_on_push`, `create_label`, and `edit_history` as `no`. Linear reports `edit_history`, `close_on_push`, and `forge` as `no`. Jira reports `create_label`, `edit_history`, `close_on_push`, and `forge` as `no`. Local Markdown reports `subissues`, `rate_limit`, `close_on_push`, `forge`, `issue_url`, and `auth_required` as `no`. See [Choosing an issue tracker](setup.md#choosing-an-issue-tracker).
- `tracker test [--config <file>] [--token-stdin] [--json]`: checks a tracker configuration and its `authRef` entry (or default CLI on `PATH`) without printing raw tokens or environment variable values. By default it reads the project pack's `tracker` block; `--config <file>` reads an unsaved JSON tracker block from `<file>` without following symlinks, and `--token-stdin` reads a token from stdin (refusing `--token` on the command line and refusing `local`), strips `authRef` for the test, binds the token to the config's `host` (or `GH_HOST` for `github` when `host` is unset) in the process environment, and checks live access without saving credentials to disk. For a `github` tracker with no `authRef`, it runs `gh auth token`, `gh repo view`, and `gh label list` on the configured host (using the pack's `remote` when `tracker.repo` is unset), checks `auth`, `repo`, `labels`, and `visibility`, and reports `visibility` (`public` or `private`). With an `authRef` on `github`, it validates the entry (`env` and `token` bind the resolved token to the configured host as `GH_TOKEN` or `GH_ENTERPRISE_TOKEN` for another host than `github.com`, and refuse a mismatched entry host or empty token; `cli` uses the `gh` login), runs `gh api user` to check the sign-in, and then runs `gh repo view` and `gh label list`. A missing or refused profile fails naming the profile, with no fallback to the `gh` login. For a `gitlab` tracker with an `authRef`, it validates that entry first and calls the GitLab API only when the entry is valid. Without an `authRef`, it resolves a token from `GITLAB_TOKEN` or `glab config get token --host <host>`. Against the configured host (using the pack's `remote` when `tracker.repo` is unset), it calls `GET /api/v4/user`, `GET /api/v4/projects/:id` (with the URL-encoded project path), and `GET /api/v4/projects/:id/labels?per_page=1`. It checks `auth`, `repo`, `visibility`, and `labels`, and reports `repo` and `visibility` (`public`, or `private` for `internal` and `private` projects). For an `azure-devops` tracker, it authenticates with `tracker.authRef` (scoped to the entry's `--host`, or `https://dev.azure.com` when omitted), with `--token-stdin` (bound to the config's `host`), or on `https://dev.azure.com` only with ambient `AZDO_PAT` (Basic auth) or `az account get-access-token` (Entra bearer token). For persistent use on an on-prem Azure DevOps Server URL or any other non-default host, save a matching `authRef` with `tracker auth set <ref> --type azure-devops --method <cli|env|token> --host <base_url>`. It then runs a WIQL query (`access`), verifies the configured `stateMap` states (`states` and `labels`), and reads project `visibility` (`public` or `private`). For a `linear` tracker, it authenticates with `tracker.authRef` (scoped to the entry's `--host`, or `https://api.linear.app` when omitted), with `--token-stdin` (bound to the config's `host`), or on `https://api.linear.app` only with ambient `LINEAR_API_KEY`. It checks `auth` (against `viewer`), `team` lookup (with `tracker.team`), optional `project` lookup (when `tracker.project` is set), `states` resolution (`done` and `canceled` via `tracker.stateMap` or the team's first `completed` and `canceled` states), `labels` access, reports `visibility` (`private`), and checks `forge` pairing (`auto` or `same` reads the pack's Git remote and fails if its provider is not GitHub, GitLab, or Azure Repos; `none` skips remote lookup). For a `local` tracker, it requires no credentials and runs `config`, `auth`, and `storage` checks against the storage folder (`local-issues` in the state folder by default for `storage: "state"`, or `.conveyor/issues` in the main checkout for `storage: "repo"`). It refuses symlinked, non-directory, unreadable, or unwritable paths without creating missing folders.
- `tracker auth set <ref> --type <github|gitlab|azure-devops|linear|jira|local> --method <cli|env|token> [--host <host>] [--org <org>] [--user <email>] [--env-var <NAME>] [--token-stdin] [--new] | list [--json] | remove <ref>`: manages machine-local tracker credentials in `$XDG_CONFIG_HOME/conveyor/tracker-auth.json` (fallback `$HOME/.config/conveyor/tracker-auth.json`) at mode `0600`. Use `--new` to refuse a name that already has a saved login. Without `--new`, `auth set` replaces that login. Writes take an exclusive lock on `tracker-auth.lock`, refuse symlinked, hard-linked, non-regular, or wrong-owner files and directories, and replace the file atomically. Ref names are 1 to 64 characters matching `[A-Za-z0-9][A-Za-z0-9._-]*`. For `azure-devops`, `--host` binds the credential to that normalized base URL, and omitting `--host` binds it to `https://dev.azure.com`. For `linear`, `--host` binds the credential to that normalized base URL, and omitting `--host` binds it to `https://api.linear.app`. For `jira`, `--host` binds the credential to that normalized base URL, and `--user <email>` selects Basic auth for Jira Cloud (omit `--user` for Server/Data Center Bearer PAT). `--method env` requires `--env-var <NAME>`. `--method token` requires `--token-stdin` (refusing `--token` on the command line, and refusing `--token-stdin` for `cli` or `env`). `auth list` shows only masked last-4 tokens (`****` for 4 characters or fewer) and never prints raw tokens.
- `project` commands back the Board's **Add project** wizard ([Add a project](board.md#add-a-project)). Set up the first project on a machine with `conveyor setup` ([Setup](setup.md#setup)). After that, a Board admin can open **Add project** from the **Show** menu or **System › Projects & Foremen** to add an existing project or create a new one through six steps (**Start**, **Repository**, **Issue tracker**, **Project**, **Review**, and **Set up**). Nothing changes until **Review** starts the background job. In the job, `check` reads and validates without writing, `clone` clones a remote address, `mkdir` creates the folder, `copy` copies starter or validated template files without `.git`, `first-commit` initializes `main` and commits, `repository` creates or connects `origin`, `push` pushes `main` and sets `origin/HEAD`, `credential` saves `authRef` in `tracker-auth.json` (mode `0600`), `setup` writes `.conveyor/project.json` and registers the project in `host.json` while holding existing open issues, `preset` applies a preset set in the CLI `--answers` file (not available in the Board wizard), `commit` commits the pack unless the CLI `--answers` file sets `commitPack` to `false` (not available in the Board wizard), and `doctor` checks faults, build readiness, and held open issues without changing configuration. A machine-only project (`--home local`) needs no account, uses the `local` tracker (`forge: "none"`), stores a bare repository at `$XDG_DATA_HOME/conveyor/repos/<name>.git`, lands straight on `main`, and lacks off-machine backup, pull requests, and remote issue trackers.
- `project inspect <folder | address> --json`: inspects a local Git folder or an `https` or `ssh` repository URL in a private temporary copy, sets the copy's `origin` to the real remote, and prints the setup questions, the detected tracker, the default branch, the proposed project name, whether the folder has uncommitted changes, `commit` (the full commit SHA it read), and `commands` (each runnable command field from `.conveyor/project.json` at that commit as `{field, command}`, or `[]` when there is no pack). It reads the pack without running any command, removes the temporary copy when it finishes or fails, leaves a given folder unchanged, removes credentials from printed remote addresses, and refuses addresses with a password, a leading dash, or a scheme other than `https` or `ssh`.
- `project inspect --job <job id> --json`: prints the `kind`, `name` and `targetDir` of a project job, its setup answers in `answers` (each option with the list of its values) and its setup questions in `questions`. The Board uses it for **Change the answers**. When the job has its checkout, the command reads the questions there and does not need the Git host. In `questions`, a route question with `ifKey` (`claude` or `codex`) counts only when you name an API key for that CLI.
- `project options --json` lists `empty` in `starters`. The `questions` array has the same form as in `project inspect`. It lists the setup questions for an empty project, except those that `--no-tests` answers. The command also tells you whether `gh` is installed and signed in, and which account is active. You can run it outside a Git checkout. It does not start a sign-in.
- `project add <folder | address> --answers <file> [--token-stdin]`: starts a background job that adds an existing project and prints its job id. The job runs outside the caller (in its own `systemd-run --user --scope` on Linux when a user service manager answers, or in its own session via `p_execsid` elsewhere) and stores its private job file, state file, and log under `$XDG_CONFIG_HOME/conveyor/machine/project-jobs` (or under `$HOME/.config`). The steps run in order: `check`, `clone` (for a repository address), `credential`, `setup`, `preset` (when chosen), `commit`, and `doctor`. `check` refuses a taken record name, a non-empty target folder, uncommitted changes, a missing Git name or email, an unreachable tracker (when known before cloning: any folder, or a repository address whose answers include `tracker`), or a running machine loop or Board on an older Conveyor commit before anything changes. Before writing project files, `setup` runs the same machine commit check again, and for a repository address whose answers omit `tracker` it checks the repository's tracker after `clone`. `--token-stdin` passes the token to `tracker auth set` on standard input; the token is never written to the job file, state file, log, or process arguments. An `https` repository address must not contain a username or password. Only one job runs at a time on a machine; a second start fails and names the running job. Conveyor clones into a temporary folder. If `git clone` fails, Conveyor removes that folder and leaves the target untouched. If a later step fails, Conveyor keeps the project folder and its files. The `--answers` file is a JSON object with these keys (unknown keys and any `token` key are refused):
  - `name` (string, optional): host file record name, matching `[A-Za-z0-9._-]+` and not `.` or `..`. Defaults to the target folder's name.
  - `targetDir` (string): absolute path with no `..` or control characters. Required for a repository address; defaults to the folder's real path for a folder.
  - `setupArgs` (array of strings, optional): flags passed to `conveyor.sh setup`. Must not include `--tracker-file`, `--questions`, `--json`, or `--token`.
  - `tracker` (object, optional): tracker block written to `.conveyor/project.json` (same keys as the pack's `tracker`).
  - `authRef` (object, optional): credential entry for `tracker auth set`, with `ref`, `type`, `method` (`cli`, `env`, or `token`), and optional `host`, `org`, or `envVar` (required for `env`). Choose an unused name for a new login. If the name is taken, the job stops before setup. Pass `--token-stdin` for a new token. Omit it to use a saved token.
  - `preset` (string, optional): preset name matching `[a-z0-9][a-z0-9-]{0,63}` passed to `preset apply`.
  - `commitPack` (boolean, optional, default `true`): set to `false` to skip `setup pack-commit yes --wait`.
    For a folder, check out the default branch before you start. The job checks the branch before setup.
    If the push fails, `commit` shows the reason. Fix the cause and run `project retry <job id>`.
    The job pushes the pack even when the push rule is off. With no remote, or when an existing project has other commits that the remote does not have, it does not push, and the step's last line says why.
  - `reviewed` (object, optional) holds `{commit: <full SHA>, commands: true|false}` from `project inspect`. When you give a commit, the job checks `HEAD` and `.conveyor/project.json` against it before `setup`. If either differs, the job stops with `The project changed after you read it: inspect it again`.
    If you omit `reviewed` or set `commands` to `false`, the job skips Git hooks when it stages, commits and pushes the pack. For an existing project, it also does not run a command such as `core.sshCommand` from the project's own Git config: it pushes with your own Git settings. If an existing project has a `pre-push` hook, the job does not push and `commit` fails. Push the branch yourself, then run `project retry <job id>`.
    If the pack already named commands before setup, the job also skips the lint probe and test map and runs `doctor --no-project-commands`.
    If the project had no commands, setup uses your lint and test map answers even on retry. Doctor checks your lint commands. The job stops if the pack or `HEAD` changes between steps or before a retry.
- `project create --name <name> --folder <path> --starter empty|<template address> --home github|<repository address>|local --answers <file> [--about <text>] [--public] [--token-stdin]`: starts a background job using the same lock, state file, and retry mechanics as `project add` to create a project. The steps run in order: `check`, `mkdir`, `copy`, `first-commit`, `repository`, `push`, `credential` (when you supply `authRef`), `setup`, `preset` (when chosen), `commit`, `doctor`, and `skeleton` (with `--starter empty`). For `--starter`, pass `empty` or a template repository address that follows the address rules of `project inspect` (an `https` or `ssh` URL or SCP-style SSH address, with no password, no leading dash, and no other scheme). With `--starter empty`, the first commit contains only `README.md`, with the project name as its heading. Conveyor passes `--no-tests` to setup. The first card that adds code sets up the tests. The `skeleton` step files one held issue, `Set up the project skeleton`, in the project's tracker. Release it first and let it land before other issues. Its card makes the folder layout, one small feature with a test, the lint and test commands, and `.conveyor/card-rules.md`. The step sets the builder of this issue to Conveyor's default builder, and the project's own builder does not change. If the CLI of that builder is not installed, the issue gets no builder of its own. The issue and the job's output then say why. `--about <text>` says what you will build and with which language or tools. The text goes into the issue as you wrote it, with `> ` before each line, and it can have at most 10,000 characters. A line such as `Depends on: #1` in it does not make the issue wait. Without it, the issue starts with a line that asks you to add this before you release it. `--about` works only with `--starter empty`. Filing uses the same checks as each other issue: for example, private data is refused in a public repository, and so is a file of Conveyor that your project does not have. If the step fails, the job shows the reason, and `project retry` uses the issue again if the job already filed it, also when you closed or renamed it. It never uses an issue that was in the tracker before the job filed its own. On GitHub and GitLab, it also never uses an issue that another account filed. For a template address, `check` verifies with `git ls-remote` that the repository is reachable and not empty; `copy` shallow-clones it into a private temporary folder, validates its entries before writing into the target folder, copies its tracked files and symlinks without `.git`, and removes the temporary folder before continuing, so the new project starts with one commit and none of the template's history. The target folder can be a symlink. `copy` refuses submodules and other unsupported entries before it writes any file, and refuses to follow a symlink left in the target folder on retry. For `--home github`, `project create` uses the `gh` CLI without prompting for sign-in; when `gh` is not signed in, `check` fails and names `conveyor login gh`. It creates a private repository unless `--public` is given (and refuses `--public` with other homes). Before it calls `gh repo create`, the job marks the repository as `creating` in its state file; after the create succeeds, it reads the repository's ID and saves it with the state `created`. On a `project retry`, if the ID was saved, the repository must have the same ID and the chosen visibility, and be empty or hold only the job's own first commit. The job checks the ID and visibility again before it pushes the first commit or the pack. If the create did not finish before the ID was saved and a repository with that name exists, even an empty one, the job stops without deleting it and asks you to delete it or choose another name. For `--home local`, it creates a bare Git repository at `$XDG_DATA_HOME/conveyor/repos/<name>.git` (or under `$HOME/.local/share`) as `origin`, pushes `main`, and runs `setup` with `tracker.forge` set to `none` and `tracker.type` defaulting to `local` (`storage: "state"`). If a template already contains `.conveyor/project.json` with a `tracker` block that differs from the project's tracker (or with any `tracker` block when `--answers` omits `tracker` for a repository address or GitHub), `setup` stops instead of keeping the template's tracker and tells you to remove `tracker` from `.conveyor/project.json` and run `project retry`. When `--home local` is used and `setupArgs` omits `--pin`, `project create` adds `--pin` when the running Conveyor is its own Git clone so `setup` pins that commit instead of calling `gh` to look up releases; from a copy that is not its own Git clone, it follows releases. Cards land straight on `main` without calling `gh`. For an `https` or `ssh` repository address (without passwords or `https` userinfo), `check` verifies with `git ls-remote` that the repository is empty and refuses one that already has commits; then `repository` connects it as `origin`, `push` pushes `main`, and `setup` runs. `--token-stdin` works as in `project add` when `authRef.method` is `token` and the home is GitHub or a repository address. A failed job keeps the project folder and any repository in place. The `--answers` file accepts `setupArgs`, `tracker` (`type: "local"` only for `--home local`), `authRef` (except with `--home local`), `preset`, `commitPack`, and `reviewed`; unknown keys and any `token` key are refused. The empty starter needs no `reviewed` approval; template repository addresses use the same command approval and commit verification as `project add`.
- `project status <job id> --json`: prints the job state and each step's state (`waiting`, `running`, `done`, or `failed`), last line, and failure reason. After the `skeleton` step files its issue, `skeletonIssue` has its number, its reference (`ref`) and its link (`url`, which is `null` for a local tracker). `held` is `true` when the job has held the issue, and `noBuilder` says why the issue has no builder of its own.
- `project retry <job id> [--answers <file>] [--token-stdin]`: resumes a failed job from the first step that is not `done`, without cloning again after `clone` succeeded. With `--answers <file>`, the job goes on with new answers. The file has `setupArgs`, the full list of setup answers, and can have `name`, the project's name. The command refuses new answers when the `setup` step is `done`, a new name for a new project when its `check` step is `done`, a new name that is already in `host.json`, a `null` value, and a new answer that `setup` already wrote in the pack or in `host.json`. If a clone stopped in a folder you supplied, retry removes only its own temporary clone and stops if the folder holds other files. Pass `--token-stdin` to give the token for a `credential` step that is not `done`. When that step is `done`, the retry keeps the saved login, ignores the token and says so. To replace the saved token, run `tracker auth set` before the retry. For a `--home github` job whose `push` step is not `done`, retry also runs `repository` again when `repositoryState` is not `created` or `repositoryId` is missing, including older jobs created before those fields existed.
- `wording adversarial|review` prints the review wording.
- `clis` reads each CLI's models again and prints them. The CLIs are claude, codex, opencode and antigravity (the
  `agy` command), each one that is installed.
- `clis --smoke [<cli>...]` checks the CLIs you name, or all four if you name none. For example,
  `conveyor.sh clis --smoke codex antigravity` checks Codex and agy. It checks the version, flags and read-only
  guards in a temporary folder, with 15 seconds per check. It sends no prompt and uses no paid tokens.
  Each check prints `PASS` or `FAIL`. A missing CLI prints `SKIP`. If any check fails, the command exits nonzero.
- `clis --smoke --paid [<cli>...]` also sends one prompt to each installed CLI you select. This can cost money.
  Each CLI has 60 seconds in its own temporary folder to return `{"ok":true}`. OpenCode gets the JSON schema
  in the prompt. The other CLIs get it through a command flag. For example, `conveyor.sh clis --smoke --paid codex`
  runs the free checks and the paid check for Codex alone.
- `clis status [--json]` reports the installed version, cached latest version, resolved service binary path, install
  method, compatibility state, active card and process usage, worker state, and recent update history for claude, codex,
  opencode, and antigravity (`agy`). It makes no network calls. It resolves binaries from the machine service `PATH`
  first, then the Board service `PATH`, then the caller `PATH`. A CLI with no known upstream source reports
  `latest-unknown`.
- `clis check [--force] [--json]` runs the same report after it refreshes the upstream version cache when the 6-hour
  cache expires. Pass `--force` to refresh before expiry (limited to once every 60 seconds). Unmanaged `agy` stays
  `latest-unknown` with no copyable command.
- `clis update <cli> [--force] [--json]` starts a detached update for one CLI without pausing unrelated projects. It
  updates native installs (`claude`, `opencode`, standalone `codex` under `.codex/packages/standalone/` when
  `codex --help` lists `update`, and writable `agy` installs that advertise an update subcommand), prefix-pinned
  global npm, pnpm, or bun packages, and writable Homebrew installs. For a `claude` link to `versions/<v>`, it checks
  that the `versions` folder and the link folder are writable. For standalone `codex`, it checks that the `standalone`
  folder is writable. Installs that are not writable, use a system package manager, or have no known installer stay
  `manual` and exit 2. A manual command omits `sudo` for an install inside the user's home folder. It exits 3 when active cards or local
  CLI processes use that CLI, or when process inspection fails, unless you pass `--force`. It exits 4 if another CLI
  update holds the host lock. After the update, it checks that the same resolved path reports the new version, runs
  `clis --smoke <cli>`, refreshes the CLI model list, and keeps up to 50 sanitized history entries (newest first).
  If the CLI cannot give its models after the update, `clis status --json` shows the fault in `worker.error`.
  The model count (`worker.modelsCount`) is `null`. The menu keeps the last list the CLI gave and its read time.

Reading the belt:

- `check` checks the pack and the card records.
- `cards` and `health` print the cards and the health record. In `health`, `gh` says whether the sign-in check for
  the project's issue tracker passed. If it failed, `ghWhy` gives the reason. `ghRead` gives the time of the check.
  `ghReached` says whether the tracker responded, or is `null` if Conveyor did not check. The local tracker needs
  no sign-in, so `gh` is true and `ghReached` reports whether Conveyor can use the issue folder.
  The `stuck` list of the health record names an open card
  with no new step and no output for longer than the pack's `tunables.stuck`, or `tunables.sessionStuck` for a build,
  fix or rebase session. CPU use by a program under the card's process stops the card from going on the list
  for this reason: the card's live record keeps the time of that use as `treeCpuAt`. A process stopped by a signal does
  not count. A card can still go on the list for other reasons, for example a stopped process or a test case that runs
  too long. A listed session says what runs in `process`. `gone` means that the card's process ended. `idle` means that
  a session runs, but uses no CPU. `busy` means that no session runs, but a program under the card used CPU at `cpuAt`.
  Only a card on the list for a stopped process can show `busy`, for example while it waits to try a session again
  after the model API refused it. `none` means that no session runs and that nothing
  under the card used CPU in that time. When the card's own process is still alive, each of its entries on the list has
  `alive`, with that process's `pid` and `shut`. When `shut` is true, run `conveyor.sh shut <card>` to end the card and
  keep its work, then `conveyor.sh retry <issue>` gives it back (`retry <card id>` for a card with no issue). The
  Foreman's watcher line and `foreman status` for the card name these two commands. When `shut` is false, the card is
  in its land step or files its follow-ups, and `shut` leaves it open to finish that step. The watcher line says so.
  The `longWait` list of the health record names an open card that has waited on other cards for longer than the
  pack's `tunables.waitLimitMin` minutes in all, while the card it waits on now is still alive. Such a card is not on
  the `stuck` list. `waitedMin` gives the minutes and `waitedOn` gives each card it waited on, including cards that
  have landed since. A card that waits on a card that is gone, or that makes no progress, stays on the `stuck` list.
  The `spinningForks` list of the health record names each fork of the running loop that has no child process and has
  used more than 5 minutes of processor time: `pid`, `ageSec` (the seconds since it started) and `cpuSec` (its
  processor time in seconds). Such a fork spun on a core, and may spin still. `conveyor.sh doctor` shows a `warning:` line for each one,
  with its pid, its age, its processor time and the `kill` command that stops it.
- `status [--json]` prints one view of the project from local state without a Foreman session, model calls, GitHub calls, or a background snapshot build. It shows the loop state (`running`, `paused`, `paused by guard`, `paused by daily limit`, `stopped`, and `pauseUntil` when set), machine pause state, engine version and commit, cap usage (`N/M`), cached weekly and five-hour usage guard percentages, queue counts (`ready`, `waiting`, `held`, noting when open issues are unknown), unpushed landed commits, cached remote CI status when configured or disabled, active belt cards (issue or card ID, step, elapsed time, model, and title), and the Needs you count with one-line reasons. Add `--json` to print a stable JSON object for scripts, including `remoteCi`.
  If a snapshot build failed or the card records are newer, `status` shows the age of the saved snapshot.
  The text lists only active cards on the belt. The JSON keeps landed cards on the belt and gives the build error in
  `snapshotFailed.error` if the build failed.
  If Conveyor cannot read `host.json`, the status report says so. If an update setting is invalid, `status` and
  `snapshot` write the reason to standard error.
- `snapshot` prints the Board's snapshot. `watch` prints a snapshot, then a line for each change.
  The snapshot's `health.githubJobs` field reads local GitHub Actions state with zero GitHub API calls:
  `*-job.json` records under `github-checks` in the state folder with matching `*-setup.json` data (local agent
  drafting is left out, and unreadable files show `state: "unreadable"` without hiding healthy entries),
  `suite-actions-probe.json` when present, and recent or unresolved `github` card check outcomes from card records.
  When a `release-prep` run runs beside an active release deployment test, `suites` includes it after the primary
  release entry. `watch` refreshes on changes to `*-job.json`, `*-setup.json`, `suite-actions-probe.json`, and
  `release/prep.json`, ignoring logs and lock files.
  When a card lands a commit, Conveyor asks the model to compare it with the issue and write release notes.
  It skips review follow-ups. Each part of a split issue gets its own notes. Use `conveyor.sh control rules relnotes=off` to stop these calls.
  If the notes fail the style check, Conveyor asks for one rewrite. The commit stays on main if the notes fail.
  A landed card's `releaseNotes` field is `null` if the card has no notes. When `status` is `ok`, `built` lists
  what the card built and `decisions` lists other changes. When `status` is `failed`, `reason` tells you why.
  The card timeline also shows why the release notes failed.
  When the snapshot is old, one call builds a new one. Other calls get the last snapshot while the build runs.
  The build writes messages to `snapshot.json.log` in the state folder, or to `snapshot.live.json.log` for
  `--live`. Each log keeps the last 500 lines.
- `snapshot --times` prints where the snapshot builds spend their time. Each build that ends, also one that fails,
  adds one JSON line to `snapshot.json.times` in the state folder, beside `snapshot.json`. The file keeps the last 500
  lines. A line has `at` (when the build ended), `pid`, `fresh`, `ok`, `why` (the reason of a failed build) and `s`:
  the seconds of each stage that ran. The stages are `lockWait`, `github`, `facts`, `records`, `python`,
  `rows`, `archive`, `tests`, `pricing`, `history`, `parts`, `write`, `publish` and `total`. The command prints one row
  for each stage that at least one line has, in that order, with `total` last: the number of lines that have it, and
  its p50, p95 and max. Only older lines have `gap`, the wait between builds. The command does not start a build.
  When the file is not there or is empty, it prints
  `no snapshot build has ended since the times were kept`.
  When a line is not in this form, it prints the line number and stops with an error.
- `diag <card id | issue> [--full]` prints the state of one card in one call. It changes no file. With an issue
  number, the first line, `cards:`, lists the cards of that issue, oldest first, and the rest is about the newest
  card. The parts are:
  - `card:`: the card id, the issue, the state (`active`, `landed`, `blocked`, `retried` or `shut`), the base
    commit, the seconds of all its steps and its cost in dollars when its steps have a price.
  - `steps:`: one line for each record line of the card, but the start lines. A line has the time, the step, the
    model, the seconds, the result and the start of the reason.
  - `live:`, only while the card's worktree is there: the step, time and action of its live record (or a line saying
    the record could not be read and the running step is unknown when the live file cannot be read or parsed), its
    process and whether it runs, the context of its last session, and its change as `git diff --stat` shows it, 10
    lines at most.
  - `review:`, when the card has a review: the verdict and the P0 to P3 counts of the last review. Then how many
    Done-when items the builder says are met, how many the review holds, and the items it does not hold.
  - `failure:`, when the card blocked or its last step failed: the reason, the kept folder (`kept/<card>`) and its
    files, and the last 15 lines of the newest error or test log.

  The output is 2,500 characters at most. When the card has more, the log lines go first, then the older steps. A
  last line says how many lines were left out. `diag <card id | issue> --full` prints all of it. A missing or wrong
  argument exits 2 and prints the usage. A card or an issue with no record exits 1. The Foreman runs it with
  `foreman.sh ask <project> diag <card id | issue>` ([Foreman](foreman.md)).
- `history` prints, whole, the lists the snapshot cuts to their newest: landed and pushed cards, metrics, cost and
  declined. It also prints the cards of the 24 hours and the 7 days by origin, as `metrics.origins`, the spend of the
  blocked cards by why they blocked, as `metrics.blockedSpend`, and the spend of the kept and split issues, as
  `metrics.splitOutcome` (see the Metrics panel in [The Board](board.md)). `history landed <card id>[,<card id>...]` prints the
  whole rows of 1 to 20 cards that landed today, as `cards`: their release notes, reviews and steps among them. A card with no
  row is not in `cards`. `history debug <round>` prints one debug run of the Tests page: the report and diff of each debugger,
  and each Evidence line of a report compared at the commit of the run and on main now. `history excerpts <card id>`
  prints the lines that the review findings of that card cite, and the start of each of its steps with `reloadSec`:
  the seconds that the card used to reload new Conveyor code there, also when it kept its old code. It is 0 when there
  was no reload, and null on a start record that does not have it. It also prints this for a card whose records went
  to the archive. `history records <card id>`, or `history <card id>`, prints each record line of that card, oldest first, one JSON object a
  line, also when the lines went to the archive: its `land` and `fit` lines among them ([Cards](cards.md)). A line
  that `retry` copied prints once. A blocked line keeps `retriedAt`, the time of the retry.
  `history misses <card id>`
  prints the `misses` field of each step of that card ([Cards](cards.md)), a step that failed and blocked the card
  too: each cause (`prefix`, `tool`, `wait`) with its count, its tokens and its cost in dollars (`usd`). With no card
  id, it prints the sum for each cause over the steps of the last 7 days, and the number of cards. The cost uses the
  price of the model that ran the step, at the 5-minute or the 1-hour cache write price when all of the step's cache
  writes are of that one cache time. A cause with no tokens costs 0. A cause with tokens costs `null` when the step
  wrote at both cache times, when its model has no price, when more than one model ran the step or when its misses
  come from tries on more than one model (`control model` between two tries), and the sum for
  that cause is `null` too. `history turns --last <n>` shows the waits for the last `<n>` card starts and pushes
  in the state folder's `dispatch.jsonl` (100 without `--last`). Each row names the action, card and event.
  It gives the seconds from the event to the choice, from the choice to the start or push, and in total.
- `github <folder>` writes a snapshot's GitHub reads into a folder.
- `state-dir [--dashboard|--codecache]` prints the state folder, or with `--dashboard` or `--codecache` the project's
  Board folder or code cache folder outside the checkout (`${XDG_DATA_HOME:-$HOME/.local/share}/conveyor/projects/<repo>-<hash>/`).
- `product <commit>` exits 0 when that commit changed product code.
- `pushable` exits 0 when no follow-up of the first two priorities waits. Else it lists them.
- `pick --dry --issues <file> --state <dir>` prints the issue a pick would take from those inputs, and writes nothing.
  It also reads the project's release run, as the loop does: while a release holds the queue
  ([Which cards start while a release waits](releases.md#which-cards-start-while-a-release-waits)), it prints only an
  issue that the release lets start. It reads the count of cards blocked in a row, `blockrun.json`, from `<dir>`: while
  that count holds new cards ([Blocked cards in a row](configuration.md#blocked-cards-in-a-row)), it prints nothing.
  To show the pick of another belt, copy that file with the rest of its state folder.
- `pick replay judge [<cli>] <model> [<effort>] [--last <n>] [--estimate]` gives the findings that the project's judge
  ruled on to another judge, and compares the rulings ([Judge replay](configuration.md#judge-replay)). `--estimate`
  prints the estimated cost and calls no model.
- `pick models <builder|reviewer|judge> <model>[=<min>-<max>]...` sets the pick list of a seat for the rule Pick
  settings, in `pick.<seat>` of the pack: the models that the judge can give the seat, each with its effort range.
  Leave `<min>` or `<max>` empty for no limit on that side. `pick models <seat> clear` removes the list
  ([Pick settings](configuration.md#the-judges-choice-of-seats)).

GitHub and releases:

- `gh-write <gh arguments>` runs a `gh` write through the privacy check. Before that check, it refuses an
  `issue create` whose body has no `## Done when` section with a `- <item>` bullet, or has two such sections, and
  posts nothing ([Privacy](configuration.md#privacy)). It also refuses an `issue create` that `plugin-issue` refuses.
- `plugin-issue <owner/name | ->` reads the text of an issue on its standard input, before Conveyor files it in
  `<owner/name>` (`-`: the repository of this project's checkout). In a project that is not the plugin's own
  repository, it ends with exit 1 and prints the path when the text names a file of the plugin, by a path with a
  folder in it, that the checkout does not have. `plugin-issue --judge` asks the model of the Judge seat whether the issue on its standard input is about
  Conveyor itself, and prints its one-line answer ([Foreman](foreman.md)).
- `release-prep <version> [--parallel | --serial]` prepares a release ([Releases](releases.md)). `--parallel` runs
  the suite's test files several at once. With neither flag the run uses `control suite-mode`, which is `serial` unless
  set. `release-run [prep] <version>` takes the same choice at the end.
- `release <version>` makes the release: the tag, the GitHub release, and for a plugin the pinned marketplace entry
  ([Releases](releases.md)). When the notes draft (`release/<version>.md` in the state folder), a plugin file,
  `release.versionCommand` or a coverage map changes files in the checkout, it makes a release commit (writing the draft
  as `docs/releases/<version>.md`). Otherwise it tags the commit that the suite checked with no release commit. Only the
  owner decides a release: the Foreman runs it only after the owner says yes in
  chat. `release <version> --anyway --by <who>` releases over the failed suite of `release-prep` on the same commit
  ([A release over a failed suite](releases.md#a-release-over-a-failed-suite)).
  `release <version> --allow-commit <sha> [--allow-commit <sha>...] --by <who>` lets the privacy check pass over the
  named commits that are already on `main` on GitHub
  ([Pushed commits the privacy check finds](releases.md#pushed-commits-the-privacy-check-finds)).
- `release-run <version>` is the Board's **Release**: `release` alone when the suite of that version passed on the
  head of `main` and `main` did not move after it, else `release-prep`, then `release` when the suite passes.
  `release-run prep <version>` is its **Draft notes** and **Run suite**: `release-prep` alone, which releases nothing.
  `release-run anyway <version> --by <who>` is its **Release anyway**: `release --anyway` alone.
  `release-run skip <version> --by <who> [--allow-commit <sha>]...` stops the run of that version and runs `release` with no suite, no remote CI checks and no deployment test
  ([A release without the test suite](releases.md#a-release-without-the-test-suite)).
  `release-run stop` stops that run ([Releases](releases.md#a-release-from-the-board)). `release-run stop <version>`
  stops the run only when the run is of that version. It also stops a `release-prep` of that version that runs while a
  release waits for its [deployment test](releases.md#the-deployment-test). Both cancel the run's deployment test on GitHub, and exit with 3
  when the release is stopped but GitHub did not cancel that test.
  `release-run stop <since>` is the **Stop** of a run that an older version of Conveyor left waiting for its notes card. It ends only the wait of the run
  that started at `<since>`. If that run has started again, it stops nothing.
  `release-run atonce` prints the most test files a parallel suite runs at once on the machine it runs on.
  `release-run atonce --machine local` prints that number for a run on this machine.
  Add `--machine local` at the end to run that one suite on this machine, whatever `control suite-machine` chose.
  `release-run fixcards <version>` files the fix cards of the failed test files of that version's failed run,
  bundled by area. It counts and skips files that passed their rerun. If more than 100 files need new cards,
  it files none and says the run broke off. It skips a file that an open fix card of that version names, unless that
  card waits for your release ([Fix cards of a failed suite](releases.md#fix-cards-of-a-failed-suite)).
  `release-run fixcards <version> deploy [<release run>]` files one fix card for the deployment test that stopped the
  release. With `<release run>`, it files none when the release ran again after that test.
  `release-run deploy again [<version>]` runs a release that its deployment test stopped again, with one new GitHub run.
  Without `<version>`, it takes the last release run. It exits with 2 and starts nothing while a release run is under way
  ([After a failed deployment test](releases.md#after-a-failed-deployment-test)).
- `release-scan dismiss <pattern id> <file> <line> --why <reason> [--sha <commit>] [--base <tag>]` marks one
  warning of the last diff scan of `release-prep` as a false hit. It keeps `{id, file, text, why, time}` in `release/scan-dismissed.json`
  in the cards folder, where `text` is that line at the commit the scan read (at the tag, for a pattern whose `side`
  is `del`: a line the range took out). Later scans leave the warning out of `count` and
  `items` and give how many they left out as `dismissed`. The dismissal holds when the line moves and ends when the
  line's text changes. The file keeps the newest 500 dismissals. A file that cannot be read dismisses nothing, and
  the scan says so. The scan also lists every warning it left out as `dismissedItems`.
  `release-scan keep <pattern id> <file> <line> [--sha <commit>] [--base <tag>]` takes a dismissal back, so the next
  scan gives the warning again. Each exits 2 and writes nothing when the last scan holds no such warning, whether one
  it gave or one it left out at that line ([Releases](releases.md)). `keep` also exits 2 when no dismissal is stored
  for that line. Each also exits 2 and writes nothing when
  `--sha` names a commit other than the last scan's, or `--base` a tag other than the one it scanned from, as the
  Board's controls send the scan they show. `dismiss` also exits 2 when
  the warning is already dismissed: run `keep` first to give another reason. Each also moves the warning in the last
  scan's record in `release/run.json`. `dismiss` moves it to `dismissedItems` with its reason, and `keep` moves it back
  to the active warnings (`items` for the first 20, and `more` for the rest). A
  dismissal covers each line of that file with the same pattern id and text, so these lines move with it. A scan
  record that an older Conveyor saved keeps only the count of the warnings past its first 20 `items`. On such a
  record, each exits 2 and writes nothing: run the diff scan again, then try again.
- `release-scan file <pattern id>:<file>:<line>...` files one fix card for those warnings of the last diff scan. The
  card's text names each warning's id, file:line, kind and summary. It has the type label, the last priority and the
  area label of the file that most of the warnings name. The card is queued. It is held when a warning names a file
  in `pipelineFiles`. With `rules.releaseissues` off it is a card with no GitHub issue. The command keeps
  `{id, file, text, line, at, blob, card, time}` for each warning in `release/scan-filed.json` in the cards folder. The key
  is a dismissal's, with the line read at the tag for a pattern whose `side` is `del`, the line number in commit
  `at`, and the file's git blob `blob`. A scan where the file has the same `blob` (or commit `at`) holds only the
  warning at that line. Once the file changes, or for an entry with neither `blob` nor `at`, it holds each warning of
  that id, file and text, as it cannot tell which line was filed. While that card has not landed or closed, and was not shut
  or closed before its first pick, the scan gives the warning with `filed: <card>`, and the command does not file it
  in a second card. Past 500 entries, the command drops those of cards that have ended. It exits 2 and files nothing when the last scan holds no such warning,
  or when each warning is in such a card already. `release-prep` and `release` do not wait for the card.
- `control suite-mode serial` or `control suite-mode parallel` sets how the release suite runs its test files when a
  run names no mode. The default is `serial`. A `--serial` or `--parallel` flag on one run wins for that run.
  `full-test` runs its suite in this mode too, unless the caller sets the suite mode in the environment
  (`conveyor/README.md`, The full test suite).
- `control fix-session resume` or `control fix-session fresh` sets where a review fix or a test fix runs: in the
  card's build session (`resume`, the default) or in a new session with the same prompt (`fresh`)
  ([The control record](configuration.md#the-control-record)).
- `control build-prompt full` gives each builder all card rules by default. `control build-prompt lean` gives each
  builder the short rules and your project's own rules, or the path of a copy of them when they are long. Area rules always stay in the text. Only Claude Code also gets a short system prompt and just the file and shell tools.
  A card keeps the value it started with. Any other word is refused with the usage text
  ([The lean build start](cards.md#the-lean-build-start)).
- `control suite-machine local` runs the release suite on this machine, the default.
  `control suite-machine ssh <user@host> [--dir <folder>]` runs it on a Linux box over ssh.
  `control suite-machine devbox [--size <size>]` runs it on a Namespace Devbox that each run leases and gives back.
  `control suite-machine actions [--machines <n>]` selects GitHub Actions with `n` matrix machines (1 to 256; default
  from `defaults.suiteActions.machines` in `control-defaults.json`)
  ([Where the suite runs](releases.md#where-the-suite-runs)).
- `suite-machine workflow show` prints `.github/workflows/conveyor-suite.yml` rendered from Conveyor's template with
  the pack's `worktree.setup` and `test.full`, and with its `tunables.testTimeout` as the time limit of each test job.
  It uses `workflow_dispatch` only, `permissions: contents: read`, no secrets, and actions pinned to full commit SHAs.
- `suite-machine workflow add` puts that file on branch `conveyor/suite-workflow` and opens a pull request through
  Conveyor's GitHub write gate, printing its number and link. It never commits to the default branch, and a second call
  while that pull request is open prints the same pull request.
- `suite-machine check [--json] [--no-create]` prints, for the machine the release suite runs on, each need as `ok` or `missing`:
  ssh reach, bash 5.1 or later, jq, git, each tool that `.conveyor/test-machine.sh` names, and its CPU count and test
  slots. For a devbox it prints the Namespace login and the box; with `--box`, also the box's facts as for an ssh box.
  With `--no-create`, the check asks for no devbox, so it creates none. For GitHub Actions it reports whether Actions
  is enabled, whether the login can start runs and add a workflow file, the workflow file state on the default branch
  (`missing`, `in_pr`, `on_default`, `outdated`, or `error`), and the probe job state (`not_run`, `running`, `passed`,
  or `failed` with its link). It starts the probe once per new version of the workflow file on the default branch. When
  `test.passEnv` names values, or when the repository is private, it adds informational lines that stop nothing
  ([Releases](releases.md)).

### GitHub checks workflows

- `github-checks list [--json]` lists workflow files on the default branch (with name and whether Conveyor can start
  each one) and the checks that GitHub reported on the last commits of the default branch and landing branch. With
  `--json`, it also says whether the repository is private.
- `github-checks start setup <card new --os <list> | <card|deploy> use <file> | deploy write --draft <hash>>` runs
  `setup` in the background and sets the workflow in the control record after its own test run passes. A run that someone
  else starts does not count. `--draft` takes the hash that `state --json` prints with the draft: if the draft was
  written again since, `start` adds nothing and says so. `github-checks start write` drafts the deployment test in the
  background. The Board's **GitHub checks** rows use both. When a run failed, a new `start` continues from the step that
  failed. A test run that ends later than `testTimeout` after `start` asked for it does not count, also when it succeeds. If it still runs at that time, it is cancelled. A new `start` makes a new run once the last one has ended on GitHub. If that run goes on, or GitHub does not show it yet, `start` makes no second run and the reason says so. Only a `start` that repeats the failed setup can use its test run. Each other `start` makes a new run. A card session and the Foreman cannot run `start`.
- `github-checks state --json` prints the last background run for cards and for deployment, with its step, its state and
  the reason of a failure, and the drafted deployment test with its hash.
- `github-checks paths --json` prints the folders of the repository and the files at its top.
- `github-checks secrets deploy <write|use <file>> --json` prints the names of the secrets that the workflow needs and
  GitHub does not have. It never reads a value.
- `github-checks show card new [--os linux,windows,macos]` prints a new card checks workflow rendered with the pack's
  `worktree.setup` and `test.full`. It uses `workflow_dispatch` only, `permissions: contents: read`, no secrets, no AI,
  and actions pinned to full commit SHAs. Linux is the default.
- `github-checks show <card|deploy> use <file>` reads `<file>` from the default branch and prints the diff needed to
  add `workflow_dispatch` with optional input `conveyor_run`, and `run-name` with that input when the file has no
  `run-name`. Other lines, comments, and key order stay unchanged. If the file already has all of it, Conveyor prints
  the whole file and reports that no change is needed.
- `github-checks show deploy write` starts one read-only session on the project's builder seat in a temporary worktree
  to draft a staging or preview deployment test workflow, a short summary, and the secret names it needs. The session
  writes no files and starts nothing on GitHub; its cost is recorded in `testactions-spend.jsonl`. Conveyor refuses the
  draft unless it parses as YAML, has `workflow_dispatch`, declares only the `permissions` it uses, names each secret
  only as `secrets.<NAME>`, and pins every action to a full commit SHA. If the project has no staging or preview
  target, the session says so and writes no file.
- `github-checks setup <card new [--os linux,windows,macos] | <card|deploy> use <file> | deploy write>` opens or reuses
  a pull request for the workflow file (through Conveyor's privacy check), merges only that pull request at the same
  head commit, waits for the file on the default branch, brings the project's checkout to that branch, and starts one
  test run. If the checkout cannot take the merged file, `setup` stops and says why. A later call continues from the step
  where an earlier call stopped. For `deploy`, Conveyor reads repository secret names only (never values) and stops
  before starting if any required secret is missing, printing the missing names and GitHub's new-secret page URL.
- `github-checks skip <card> [--by <who>]` lands a card that waits on its GitHub check without it. Conveyor cancels the
  run, deletes the card's branch on GitHub and writes who did it in the card's records. A card session and the Foreman
  cannot run it. It refuses a card that does not wait on GitHub, or whose check has just ended. When the card is skipped
  already, the command changes nothing and names who skipped it first.
- Non-GitHub remotes are refused with a reason and make no changes.

Admin-only control actions for GitHub checks:

- `control card-checks workflow <path|clear>` sets or clears the card checks workflow path under `.github/workflows/`.
- `control card-checks paths <path>...` or `control card-checks paths clear` limits card checks to matching paths
  (empty means every card). Each path is a Git glob. Put `\` before a `*`, `?`, `[` or `\` that is part of a name, as in
  `release\[1].md` for the file `release[1].md`.
- `control card-checks wait <1-20>` sets how many cards wait on checks at once (default 3).
- `control card-checks repair <on|off>` turns automatic check repair on or off (default on).
- `control deploy-checks workflow <path|clear>` sets or clears the deployment test workflow path under
  `.github/workflows/`. When it is set, a release goes out only after that workflow passes on its commit
  ([The deployment test](releases.md#the-deployment-test)).
- `control push-checks <name>...` or `control push-checks clear` sets or clears the checks to wait for after a push.
  When set, this list replaces `push.ci` from `.conveyor/project.json`.

Card sessions and the Foreman cannot run `control card-checks`, `control deploy-checks`, or `control push-checks`.

### Scheduled automations

- `automation list [--json]` lists saved automations, their schedule, action, enabled state, and last run status.
- `automation add --id <id> --name <name> --cadence <daily|weekly> [--day <mon..sun|1-7>] --time <HH:MM> [--timezone <IANA>] --cli <claude|codex|opencode|antigravity> [--model <model>] [--effort <effort>] --gate <cmd> [--gate-timeout <sec>] [--budget <usd>] [--action <plan|held-issue>] (--prompt <text> | --prompt-file <file|->) [--disabled]`
  saves an automation under the project's state folder (`automations/<id>/definition.json`). `timezone` defaults to
  `UTC`, `gate-timeout` defaults to 60 seconds, and `action` defaults to `plan`.
- `automation run <id>` runs one automation now. It checks host pause, project pause, daily dollar limits, and the
  automation's `budgetUsd` before running the gate or calling a model.
- `automation pause <id>` and `automation resume <id>` turn scheduled runs off or back on for one automation.
- `automation delete <id>` removes an automation definition and its run history when no run is active.
- `automation history [<id>] [--json]` prints past runs newest first, with status, trigger, spend, duration,
  investigated commit, and any filed issue number.

Gate commands run in a detached worktree of `HEAD` with the configured timeout. Exit `0` sends size-capped stdout
to a read-only `lane ask` call and saves the report. Exit `1` records `skipped` at `$0.00` with zero model calls.
Any other exit code or timeout records `gate-failed` at `$0.00` with zero model calls. Non-empty findings with
`action: "plan"` save the report path for Open in Plan. Non-empty findings with `action: "held-issue"` keep at most
one open held issue per automation and leave it held until the owner releases it. The `serve` loop starts due
automations with per-automation locks and period keys so missed windows run once.

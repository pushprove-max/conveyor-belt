# Releases

Each release has a version `X.Y.Z` and a tag `vX.Y.Z`.

- A release that only fixes things raises the last number (1.0.0 to 1.0.1).
- A release that adds a feature raises the middle number (1.0.1 to 1.1.0).
- A release with a change that breaks an existing project's settings (`.conveyor/project.json`) or setup raises the
  first number (1.1.0 to 2.0.0).

[Setup](setup.md#following-releases-or-main-or-pinning-a-commit) says how a project follows releases.

## Making a release

Only the repository owner decides a release. The Foreman runs `conveyor.sh release` only after the owner says yes
in chat. The release suite runs on the machine set by `control suite-machine` (this machine by default).

1. Read the Claude pricing page, the OpenAI pricing page and the Gemini API pricing page again. Update the Board's built-in model prices (`PRICES`
   and `LONG_PRICES` in `.claude/scripts/dashboard_limit.py`) to match them, with the date you read them in the
   comment above the table. Commit the change on `main`.
2. On the build machine, run `conveyor.sh release-prep <version>`. For a public repository on GitHub, Conveyor first
   runs the [privacy check](#pushed-commits-the-privacy-check-finds). It then scans the changes since the last tag for
   known bug patterns, with no model, and prints how many warnings it found. Each warning is in `patternWarnings` in
   `release/run.json` in the cards folder, with the first 20 in `items` and the rest in `more`. The Board's Release panel lists `items` above
   **Release** ([The Board](board.md#release)). Two of the patterns read only shell code. `raw-realpath` warns
   of the shell command `realpath` in a shell script, outside Conveyor's own portable helpers. It leaves out
   Python's `os.path.realpath`, a word such as `p_realpath`, `realpath` in quoted text (not in a `$(...)` inside
   it), and the lines of a here-document. `test-sleep` warns of `sleep <number>` in a shell test file. It leaves out
   `sleep 0`, a sleep in quoted text, also quoted text that starts on an earlier line (unless `bash -c`, `sh -c` or
   `eval` runs that text on the line), a sleep in a here-document, and a line with a `# sleep: <why>` comment
   whose reason is not empty. A warning does not stop the release. A warning that you marked as a
   false hit with `conveyor.sh release-scan dismiss` is left out while its line stays the same
   ([Commands](commands.md)). `conveyor.sh release-scan file` files one fix card for the warnings you name. While
   that card has not landed or closed, the scan marks each of its warnings with `filed: <card>`, and the warning
   goes in no second card. The release does not wait for that card. On the Board, the Tests tab's Diff Scan says
   that the warnings do not stop a release: file a fix card for the real ones and dismiss the false ones. Each trap
   and pattern warning has a check box (a cascade has no line to file or dismiss), and **File a fix card** files one
   card for the checked warnings on its second click. Each has **Dismiss** too, which asks
   for the reason, and **Keep** on each dismissed one, which brings it back
   ([The Board](board.md#diff-scan)). When the scan
   fails or does not end in 15 seconds, `patternWarnings` keeps the reason and the command continues. A project with
   no release tag gets no scan. Then it shows the number of open entries of the docs list in each area. It files no
   docs sweep card. Between releases, you file those with `conveyor.sh heals docs <area>`, or the loop files them while
   the rule `rules.docsweeps` is on ([Harm or self-heals](cards.md#harm-or-self-heals)). A model then writes a draft of
   the release notes in
   the [release notes style](#release-notes). It reads the issues that landed since the last tag, their
   titles and text, and the commit subjects. Conveyor shortens the issue text to fit the prompt.
   If the prompt still exceeds the byte limit without that text, Conveyor stops before it asks the model.
   Save the notes in `release/<version>.md` in the state folder, or commit `docs/releases/<version>.md` and push it
   to the remote release head (the branch `release-prep` prints) before you run `release-prep` again.
   When the project has no release tag yet, the draft lists no changes:
   it is an overview of what the project does, in sections by area, from the README and the pages in `docs/`, and
   it reads no commit or issue. Each line of a draft after the first release must name the issues or commits it
   comes from. When more than half of the non-heading lines in the first answer name no source, Conveyor asks the model
   once more for the same notes with their sources. Then the model reads each line beside the text of those issues and
   commits.
   Conveyor leaves out a line that names no issue or commit since the last tag, a line that its issues and commits do
   not support, and any `##` or deeper heading left with no kept line under it.
   The command lists the lines it left out. The issues and commits of each line it keeps go in
   `<version>.sources.json` beside the draft, and each model answer (the draft, any source retry and each rewrite) goes
   in `<version>.raw.md` beside it. Neither file goes in the notes. Conveyor checks the draft against the style. When
   the check refuses some lines, the model rewrites those lines one time, and Conveyor checks the rewrite against
   its issues and commits in the same way. When the rewrite keeps no line that its issues and commits support, the
   command prints the first line of the model's answer, leaves no draft and starts no card. Otherwise the command
   prints the path of the draft. If the draft still breaks a rule
   of the style, the command says so, and a note at the top of the draft lists the lines the check refuses, with
   their line numbers in the draft as saved. Delete that note when you fix the lines. A draft in the style then goes
   to the tests that a change of `docs/releases/<version>.md` runs, with the draft at that path. When a test fails,
   the model rewrites the lines from the test's output, Conveyor checks the rewrite against its issues and commits and
   against the release notes style, and the tests run again. The model rewrites the draft 2 times at most. When a
   rewrite breaks the style or a test still fails, the command stops with those findings as its reason, keeps no draft
   and runs no suite.
   The draft is in `release/<version>.md` in the state folder (`conveyor/state/` of the main checkout, unless the
   host file names another). No card adds it to `main`, and the command does not wait for the notes: it goes on to
   step 4 at once. When the state folder already has notes for the version, the command keeps them and writes no
   draft. When the head of `main` on GitHub already has `docs/releases/<version>.md`, the command writes no draft
   either, and it runs no suite when those notes break the style.
3. Open the draft on the Board: the Release panel shows it under step 1 ([The Board](board.md#release)). In
   `/pulse`, the actions tab shows the line `Release notes <version>` while the state folder has a draft of a version
   that is not released yet. The line ends with a Board address that names the project and the version and ends in
   `#release-notes`. Open it: the Board opens the Release panel at those notes. Click **Edit**, change what you need,
   then click **Save and check**. You can also change the same file in an editor. When a note at its top lists the lines that
   break the style, fix them and delete the note. You commit nothing: `conveyor.sh release` writes the file into its release commit as `docs/releases/<version>.md`. After the
   release, the line is not in `/pulse`.
4. Then the same command runs the whole test suite (`test.full` in the pack, the
   project's settings, `.conveyor/project.json`) on the head of `main` on GitHub, and posts the result on that commit
   as the commit status `conveyor/release-suite`. You can run `conveyor.sh release-prep <version>` again: it keeps the
   notes you saved. Push nothing to `main` after this step and before the next.

   Before the suite, when the project is a Claude Code plugin and the commits since the last tag change `hooks/`,
   `types/` or `.claude-plugin/plugin.json`, this step checks the plugin on the oldest Claude Code version that
   `plugin.json` supports (`engines.claude-code`, such as `>=2.1.322`). It installs that version with npm in the
   cards folder, apart from your own `claude`, which it does not change. Then it runs `claude plugin validate` with
   it on the plugin files of the commit. When the check fails, the step stops with the validate output, and it does
   not run the suite or post a status. When the commits do not change these files, the step does not do the check,
   and its output and the run's record say why.

   In this repository the suite is `.conveyor/test-full.sh`. It runs each area file under `conveyor/tests/`, and
   not the whole engine test, so each engine case runs once.

   The suite runs on this machine, or on a Linux box over ssh
   ([Where the suite runs](#where-the-suite-runs)).

   You choose for each run how the suite runs its test files: `conveyor.sh release-prep <version> --serial` runs them
   one at a time, and `--parallel` runs several at once on the machine's test slots. In both, the engine's case files
   under `conveyor/tests/` run together as one file, and their cases run at the same time. With neither, the run uses the
   project's rule: `conveyor.sh control suite-mode <serial|parallel>`, or **Release suite mode** on the Board's Rules
   tab. A project that has not set the rule runs serial.
   `conveyor.sh release-run [prep] <version>` takes the same choice at the end, for the `release-prep` it starts.
   Conveyor tells the suite command the choice, and the run's record keeps it as `mode` (`parallel` or `serial`). A run that runs only some files again uses the same choice. In parallel, a file holds one
   test slot while it runs, but an engine area file or the install check holds none, because each of its cases takes a slot. The suite never
   runs more files at once than the pool has slots (`testSlots` in the host file), or more than the **Test files at
   once** setting. The default is 2. Set it on the Board's Rules tab (Capacity), or with `conveyor.sh control atonce <n>`,
   a whole number from 1 to 999. A number above the pool's slots runs at the slots, and the Rules tab says so. On a
   box over ssh, the limit is the box's test slots, which can be fewer than its CPUs
   ([Where the suite runs](#where-the-suite-runs)); the Rules tab shows this machine's slots, not the box's.
   Each GitHub Actions machine runs at most two files at once. If you set **Test files at once** to 1, each machine
   runs one file at a time. The next parallel run reads the setting. The run's record keeps the number it used as
   `atOnce`, beside `mode`, and
   `conveyor.sh release-run atonce` prints it. The output shows each file's
   lines together, with its `-- ok` or `-- FAIL` line, when the file ends. When a parallel run stops at its time
   limit, the suite waits for each running file to exit. It prints the output of those files before it removes the temp
   folders. In parallel, the suite starts the longest
   files first. Conveyor reads `suiteruns.jsonl` in the state folder. It counts only whole runs from the Board or
   a release that did not pause for cards. For each file, it takes the median of the last five times the file
   passed. With three or four times, it uses their median. With one or two, it uses the newest time.
   Files with no time start first. Files with the same time or no time keep the suite's order.
   A run that runs only some files again orders them the
   same way. In serial, the files run in the suite's order. In both modes, the Board's test files run first, one after another through one Board pool, before the other
   files. A run that runs only some files again runs each Board file alone.

   Each file run alone writes its temp files in a folder of its own. The Board's test files use one folder together,
   and one share of its space (below). The suite removes the folder when the file ends,
   also when the run stops at its time limit. A card's test step runs its test files in the same way. All the files
   share the space of that folder's file system with each other and with Conveyor. In the suite, that is `TMPDIR`,
   else `/tmp`, and `/tmp` when `TMPDIR` is in your home folder. In a card's test step, when `TMPDIR` is not set or
   is in your home folder, it is the folder that the host file's `testTmpfs` selects
   ([Setup](setup.md#the-host-file)). That space
   is the free space of the file system, or what is left of your user's quota on it when that is less. Each file
   gets a share of that space: the host file's `testTmpMB`, in MB ([Setup](setup.md#the-host-file)), or 2048 when
   the host file does not set it. A file that fills its temp folder to its share stops and fails, and its output
   gives the share and the space. No single file that a test file writes, in any folder, can be larger than the
   share. The other files run on. The suite checks the temp folder every half second below half the share and
   every tenth of a second from there up. Files written elsewhere in the checkout also count toward the share.
   The check at the end of each test file skips `.git`, `node_modules` and `conveyor/state` at the checkout root.
   The test file fails when the files counted in the checkout and its temp
   folder hold its share, or when one of them is as large as the share. A test file that ran while another test
   file wrote them also fails, because the suite cannot tell which file wrote them. Before a file starts, the space
   must hold the reservations for running files and the new file, plus one full share for Conveyor.
   Conveyor reserves twice the largest temp folder size it saw in the last 10 runs of the whole file, at least 128 MB and
   at most `testTmpMB`. It reserves a full share for a file with no measurements.
   The engine test batch reserves and can use `testTmpMB` times its number of workers. If space is short, it
   uses fewer workers, down to one. Each case releases its folder when it ends, even if it fails.
   If the batch fills its share, the run fails. The output lists the five largest entries in the temp folder.
   Each case folder counts as one entry, with its name and total size. Unfinished files show as `-- notrun`.
   The space check includes the
   files of the other suites and card test steps that run on the machine at the same time, when they use the same
   folder of test slots. When files run at the same time, the file waits until a file that runs
   ends. When no file runs and the space is still too small, the file fails and does not run, and its output gives
   the space that is free and the space that it needs. A card's test step runs all the plugin's test files in one
   `claude plugin test` run, which gets one share for each of these files.

   The suite also checks the files that the plugin ships. It makes the list of these files and copies them into an
   empty folder. It fails when the copy does not have a file of the list, or has a file that is not on the list, and
   the output names the file. Then, from the copy, with a new home folder
   and no access to the checkout, it runs `conveyor.sh state-dir`, loads the Board server without starting it, and
   runs the shell write hook in a project with a rule and in a project with no rule. It does not run test files from
   the copy.

   An earlier suite run is a release's, or one of the Board's **Run full test suite** or **Push landed**. When one of
   them passed every file on the head of `main`, this step runs no test and posts the pass. When one was on a commit
   that is an ancestor of the head of `main`, this step runs again only some test files, and keeps the passes of the
   other files from that run:
   - the files that failed in that run,
   - the files that the commits since that run add or change,
   - the files that the changed-tests command (`test.command` in the pack, as a card's Test step runs it) picks for
     those changes.

   It runs the whole suite when there is no earlier run, when the commit of that run is not an ancestor of the head,
   or when the commits since change the `test` settings of the pack or a file that its suite commands name (such as
   `.conveyor/test-full.sh` or the engine's test runner). When the files pass, the status is a pass, and its text
   says how many files ran and how many passes it kept, and from which commit. The Release panel says the same
   in its step 2.

   This step does not use the test cache (`test.cache`, `noCache` in `test.files`, and the host file's
   `testCacheSpotCheck`): it runs each file that it selects. **Run full test suite** and **Push landed** use the
   cache. A file that the cache kept in one of those runs counts as a pass of that run, so when that run passed every
   file on the head of `main`, this step runs no test
   ([The test cache of the full test suite](configuration.md#the-test-cache-of-the-full-test-suite)).

   When the suite fails, this step runs each failed case again one time on the same commit, as **Run full test
   suite** does. A suite that stops at its time limit does not run any case again: it ends as cut, posts a failing
   status, and stops the release. The reruns start at once, also on a busy machine. In parallel mode, the reruns of different cases go
   side by side, each on its own test slot. In serial mode, they go one after another. Each rerun starts from the files of the commit: Conveyor undoes the
   changes that the suite or an earlier run made to tracked files, such as a quarantine row that your test runner
   added to a tracked list (the rows of the commit stay), and removes the untracked files that they added. Ignored files, such as linked dependencies, stay. Only an engine case or a case of a node test file runs by itself: a Python or other shell test file
   runs whole. A case that passes its rerun is flaky. It
   goes on the flaky-test record with the source "release <version> <commit>", and it does not stop the release. When
   the flaky-test record has this case from enough runs, Conveyor files an issue to make it stable, as it does after a
   full test run. When each failed case is flaky and every selected file ran and ended, the suite passes. The status then names the flaky cases, and the
   Release panel lists them in its step 2. A run that ends fewer files than it selected fails, even when it exits 0 or
   every failed case passes its rerun. A case that fails its rerun too stops the release, and the output gives the
   result of its rerun.

   When the suite has passed and the pack sets `coverageMap`, this step then runs its `command` on the machine that ran
   the suite, in a worktree of the same commit. A failed suite makes no map: the output says so, and the run ends at once. The command starts after the step posts the status and shows the
   result of the suite. When the suite's result ends the run (release-prep), the run's record
   already shows that result while the command runs. On a box over ssh or a devbox, the command runs before Conveyor
   gives the box back, and the map comes back to this machine. `conveyor.sh release-run stop` while the command runs
   stops the command, there too, and the suite's result stays. The command writes the coverage map, the file that `file` names. Conveyor keeps the
   map for step 6. When the command fails, the output shows the end of its output, and Conveyor keeps the map that it
   wrote.

   When the last release tag holds a map, the command gets the commit of that tag. Conveyor lists the paths
   each test read in its most recently used pass in `testcache/v1`. If the list has entries, the command gets
   the path to the list. Conveyor sends the list to a remote box before the command runs.
   If Conveyor cannot read or send the list, the release log says why and the command runs without it.
   With the commit and the list, the command can trace again only the
   tests that a change since that map can affect, and keep the other rows of that map. The command gets neither
   value, and makes the whole map, when no release tag holds a map, and on each 5th release, counted by the release
   tags. A command that reads neither value makes the whole map each time.
5. Ask the owner for a yes in chat. After the yes, run `conveyor.sh release <version>` in the main checkout, on `main`.
   It stops, and changes nothing, when one of these is true:
   - the version is not higher than the newest tag, or its tag exists,
   - the checkout is not at the head of `main` on GitHub, or it has changes that are not committed,
   - there are no notes: the state folder has no `release/<version>.md` with text (step 2), and the commit has no
     `docs/releases/<version>.md`. The output names the file in the state folder,
   - the state folder has notes, and the checkout has a `docs/releases/<version>.md` that the commit does not hold
     (for example, one you wrote by hand). The release would write over it, so move it out of the checkout. This
     check runs again after the suite,
   - the notes break a rule of the style that the style check reads,
   - the privacy check finds something in the notes in the state folder, in the tracked files or in a commit since the last tag (for a commit that is
     already on GitHub, see [Pushed commits the privacy check finds](#pushed-commits-the-privacy-check-finds)). For a
     file whose git attribute `linguist-vendored` is set in the commit being released (`.gitattributes` sets it for
     `.claude/dashboard/vendor/**` and `conveyor/vendor/**`), the check passes over email addresses and private terms,
     still refuses tokens, keys and home paths, and prints the count and files passed over. The
     repository's visibility on GitHub decides whether this check runs, and the pack's `privacy.mode` is not read. The
     check runs only when the repository is public. When it is private before the suite, the check reads none of these.
     In that case, the command stops if the repository becomes public while the suite runs, or if GitHub cannot say
     after the suite whether the repository is public. Run `release` again to run the check,
   - the whole test suite does not pass on the commit. When the newest `conveyor/release-suite` status on the commit
     is a pass (step 4), the suite does not run again. Otherwise the command runs it as step 4 does, with the passes
     of an earlier run on an ancestor kept for the files that do not run again. Before the suite, it runs the check of the
     mod on the oldest Claude Code version (step 4). When that check fails, the command stops with the validate
     output and does not run the suite. To release over a failed suite,
     see [A release over a failed suite](#a-release-over-a-failed-suite).
   - a deployment test is set and it does not pass on the commit
     ([The deployment test](#the-deployment-test)).
   - the commit has only one of `.claude-plugin/plugin.json` and `.claude-plugin/marketplace.json`. A Claude Code
     plugin has both, and a project that is not a plugin has neither.

   The output gives the reason.
6. When all checks pass, the command sets the version in `plugin.json` and the tag in the marketplace entry. It does
   this only for a plugin. The same commit writes the notes from the state folder as `docs/releases/<version>.md`,
   over the file on `main` if there is one. It writes the text that the checks read before the suite. An edit that
   you save in the state folder while the suite runs is not in the release. When the state folder has no notes and `main` has the file, the file
   stays as it is. When
   step 4 kept a coverage map for this commit, the same commit adds the map. The release adds no map when the privacy
   check finds something in it (in a public repository only), or when your checkout has a map at that path that is not committed. It also adds none
   when step 4 kept no map, for example when you stopped the run while the map's command ran. The output then tells
   you why.

   When the pack sets `release.versionCommand` ([Configuration](configuration.md)), the command runs it before the
   commit, after it writes the plugin's files. It runs from the top of the checkout with `bash -c`, and each
   `{version}` in it becomes the version, such as `1.4.0`. The files that it changes or adds go into the same commit.
   In a public repository, the privacy check reads them too, and for a symbolic link it reads the link's target. The
   command may not change a file that was in your checkout before it ran and that Git does not track or ignore. The
   release stops with no commit, no tag and no push when the command exits with a code other than 0, runs over 120
   seconds (a command that does not stop then is stopped by force 10 seconds later), or changes such a file, or when
   the privacy check finds something in its files. The output names the command. For an exit or the time limit, it gives the end of the command's output. For a changed file, it names the
   file. For the privacy check, it gives what the check found. When the command changes a file, the project's checks
   (the pack's `test.checkCommand`) then run on the checkout as the command left it. When they fail, the release
   stops with no commit, no tag and no push, and the output names the checks and gives the end of their output.
   When the pack has no `test.checkCommand`, the release goes on and prints `conveyor: the pack has no
   test.checkCommand: the files release.versionCommand changed are released unchecked`. When the release stops, the
   checkout has none of the command's changes, and each file it changed is as it was before. A `release-run stop` while the
   command or the checks run also leaves none. If your project does not track both plugin files and you leave
   `release.versionCommand` unset in `.conveyor/project.json`, the Board's Release panel, `conveyor.sh doctor` and `conveyor.sh release-prep`
   warn that the release will leave your version files unchanged. The warning does not stop either command.
   You can also read it in `release/run.log` in the cards folder. When
   the pack does not set it, a project that is not a plugin gets the line `conveyor: the pack has no
   release.versionCommand: the release changes no version file`. Then the command makes the annotated tag. When there is no change to commit, the tag is on the commit
   that the suite checked. For a plugin, it then pins the marketplace entry to the commit of that tag. It pushes
   `main` and the tag, and makes the GitHub release with the notes as its text (`gh release create`).
   When the pack sets `release.after` ([Configuration](configuration.md)), the command runs it once, in the main
   checkout, after the push and before the GitHub release. It runs only when the suite passed. A release that stops
   does not run it, and a release over a failed suite does not run it either. The command gets the version in
   `CONVEYOR_RELEASE_VERSION`, the tagged commit in `CONVEYOR_RELEASE_COMMIT`, the `conveyor/release-suite` state in
   `CONVEYOR_RELEASE_SUITE` (`success`), and the commit that the suite passed on in `CONVEYOR_RELEASE_TESTED`. It can
   commit and push a record on top of `main`, for example a record that your deploy reads. The last line of its
   output goes at the end of the release's last line and into the Foreman's report of the release. When the command
   fails, both say so, and the release stays made.

With Land as `pr` and [Merge PR](configuration.md#merge-pr) set to `idle` or `button`, step 4 tests the head of
`main` on GitHub. The log gives the branch and commit ID. Before the suite, `release-prep` checks whether an open
pull request from `conveyor/landing` holds commits that `main` lacks. If it cannot read the pull request or
either branch, it names what it could not read and stops before the suite.

- With `idle`, Conveyor checks any configured remote CI checks first, runs the changed test files if the push check
  calls for them, then tries to merge the pull request. It holds the merge while a ready card with no GitHub issue
  waits to start, or when the queue or those cards cannot be read. If remote CI checks are not green, `release-prep`
  stops before running the push check and prints the failing or pending check and URL. It reads `main` from GitHub
  again and starts the suite only when `main` holds those commits.
- With `button`, Conveyor leaves the merge to you.

In non-idle modes, when `push.ci` is active, `release-prep` refuses before the suite if a named check is red. If a
check is pending, a standalone `release-prep` prints a notice with the URL and runs the suite so checks can finish
meanwhile. A full `release-run <version>` refuses pending checks before the suite with the URL. A normal `release`
without a passed `conveyor/release-suite` status also refuses live pending or red checks before running the suite.

Before tagging or merging in step 5, `release` checks the exact release commit when `push.ci` is active and refuses
immediately on `red`, `pending`, `missing`, or `unavailable` (releasing the release hold with no sleep). When checks
on a merge commit on `main` are genuinely `missing`, `release` accepts green checks from its verified landing pull
request parent if both commits have the same Git tree. It never uses that parent to override `red`, `pending`, or
`unavailable`. If `main` moved and checks are missing, add `push` on the default branch to your CI workflow.

Remote CI checks verify the product candidate before release commits. `release` still runs the local full suite
unless you skip it. When the default branch enforces required checks, the direct push that `release` makes needs a
branch-protection bypass.

If the merge is refused or left to you, `release-prep` stops before the suite. It gives the pull request number,
the number of commits missing from the default branch and the branch name. Run `conveyor.sh pr merge`, then run
`conveyor.sh release-prep <version>` again.

With `idle` or `button`, `release` checks again before it tags. If the default branch on GitHub still lacks
commits from the open pull request, `release` gives the same message and stops without merging or tagging.
When you merge the landing pull request on GitHub, Conveyor fast-forwards your local `main` to `main` on GitHub
when no release run holds the release lock. When local `main` is still clean and behind the tested head of `main`
on GitHub, `release` fast-forwards it before checking the checkout.

With Land as `pr` and the rule Merge PR set to `release`, the cards wait in
the pull request from `conveyor/landing`. While that pull request is open, step 4 runs the suite on the head of
`conveyor/landing`. When no pull request from it is open, step 4 runs the suite on `main` on GitHub. In step 5,
while that pull request is open, the checkout must be on your local `main` branch, at the head of `conveyor/landing`,
and the checks read that commit. A checkout of the `conveyor/landing` branch itself is refused. When no pull request from it is open, step 5 uses `main` on GitHub, as step 4 did: the checkout must be at the
head of `main` on GitHub, as without the rule, and the release merges nothing. When a check stops the release, the
pull request stays open. When all checks pass and the pull request is open, step 5 merges the pull request and moves
your local `main` to the merged `main` on GitHub. Step 6 then works on top of that `main`. When step 6 has changes to
commit, the release commit follows it and the tag is on that commit. When there is no change to commit, the tag is on
that `main` itself. That `main` is the merge, or a later commit on `main` on GitHub that has the same files as
the merge. When your local `main` does not reach the merge commit that GitHub shows for the
pull request, the release tries one more time to move it there. When `main` is still behind the merge, the release
stops before any commit or tag, and names the merge. The pull request stays merged: move your local `main` to the merge
and run the release again. When the push fails after the merge, the message names the merge, and the later commit when the release was made on one. With no open pull request, step 6 works on the head of `main`. When `main` on GitHub has a commit that
`conveyor/landing` does not have, the release stops before the merge. The release merges only the pull request that
the checks read. When a different pull request is open by then, the release stops and merges nothing. When GitHub refuses the merge, the release
stops with GitHub's reason, and the pull request stays open.

## Where the suite runs

The release suite runs on this machine unless you choose a Linux box over ssh or a Namespace Devbox. Card test steps
always run on this machine. Only the release suite moves.

- `conveyor.sh control suite-machine local` runs the suite on this machine. This is the default.
- `conveyor.sh control suite-machine ssh <user@host> [--dir <folder>]` runs it on that box. The folder is
  `~/conveyor-suite` unless you give one. It can be `~`, a folder under `~/`, or a full path.
- `conveyor.sh control suite-machine devbox [--size <size>]` runs it on a Namespace Devbox that Conveyor leases for
  each run. The size is `4x8` unless you give one. Conveyor leases the devbox under the tag
  `conveyor-suite-<project>`, with the `devbox` command, which must be installed on this machine and logged in to
  Namespace. The devbox stops by itself after 15 minutes without use.
- `conveyor.sh control suite-machine devbox --box <name>` runs it on a devbox you already have, such as one you made
  by hand. Use this when your account is at its devbox limit, because Conveyor can find a box only by its tag and a
  box with no tag counts against the limit. Conveyor starts that box and runs on it. It does not lease a box and does
  not give the box back. The box stops by itself when it is idle, by its own setting. `devbox list` shows the names.
  The commit status says "Namespace Devbox" and does not name the box.

The box needs bash 5.1 or later, jq and git. Conveyor connects with ssh and does not ask for a password, so set up an ssh
key for the box first. The box needs no access to the repository and gets no GitHub token. Conveyor sends it the
commit under test as a git bundle, and runs the pack's `worktree.setup` there after the checkout. The bundle also
holds the commit of `main` on the remote, as the release command last fetched it, and the checkout on the box keeps it
as `origin/main` (the pack's `remote` and `defaultBranch`). Thus a suite that compares with `main` can run there. When
the commit under test is the head of `conveyor/landing`, `origin/main` is `main` on the remote, not that head, also
when your local `main` is at that head. When the commit
has `.conveyor/test-machine.sh`, Conveyor runs that script on the box first, and runs it again only after the script
changes. Use it to install what the tests need. A `# needs: <tool> [<version>]` line in it names each tool the suite needs, for the check below. The tool is the
command the suite runs; the check does not read the version.

A devbox needs the same bash, jq and git, and gets the commit and `.conveyor/test-machine.sh` as a box over ssh does.
The devbox keeps the time that script last ran. Each run copies that time into the devbox rule, also when the script did not run again, and the Board shows it on the Box line. Saving the rule again with the same size keeps the time; a new size has none until a run.
Conveyor starts the run on it with `devbox exec -d`, or in a `devbox ssh` session when the run gets values of
`test.passEnv` (below). It copies the output back as it does from a box, and gives the lease
back with `devbox release` when the run ends. It also gives the lease back when a step fails and when you run
`release-run stop`.

The suite on a box or a devbox does not get this machine's environment. When it needs a value that this machine has,
such as a secret, name it in the pack's `test.passEnv` ([configuration](configuration.md)). For each run, Conveyor
reads each named value here and sends it on the input of the command that starts the suite, never on a command line.
Conveyor writes it to no file on the box. A file that the suite writes itself can hold it. On a box over ssh, that
command runs in an ssh session. On a devbox, it runs in a `devbox ssh` session, so the devbox CLI on this machine must
be able to open one to the box. The value is set only in the suite's process there. Conveyor keeps no copy of it in the run's folder on the box. The suite's log folder is a private folder outside the run's
folder. Conveyor copies it into the run's folder every few seconds, and removes it when the suite ends or is stopped.
Each line of a value shows as `***` in the suite's output and in the copies of its log folder, on the box and here. A name
that is not set here stays unset there. A suite that runs on this machine has its whole environment.

`conveyor.sh suite-machine check` prints one line for each need of the chosen machine, `ok` or `missing`: ssh reach,
bash 5.1 or later, jq, git, each tool that `.conveyor/test-machine.sh` names, and the CPU count and test slots.
For a devbox it prints the Namespace login and the box the run will use. With `--box`, the line says whether
the account has that box. With no box named, Conveyor leases a box under the tag and gives it back at once, to learn
whether the account can give one. The line says whether the run reuses the box with the tag, or a new box was created
for it. When the account is at its devbox limit and no box is found, the line is `missing` and says to pick an existing
box with `--box <name>`, or remove one. With `--no-create`, the check does not ask for a box, so it creates none; the
Board runs a member's check that way. With `--box`, the check also reads the box's bash, tools, CPU count and test
slots, with or without `--no-create`, and says `missing` when it cannot read the test slots. A box leased for a run has these read only during the run.
`--json` prints the same as JSON. The command exits 1 when a need is missing.

A run on the box takes no test slot on this machine. In parallel mode it runs at most the box's test slots at once.
The box counts its test slots as this machine does: `testSlots` in the box's own
[host file](configuration.md#the-host-file), and never more than its cores. A run on the box has the same time limit
as a run here (`testTimeout`), timed by the box's clock. A run that ends after the limit fails as timed out, also
when its tests pass. When a run is still going after the limit, Conveyor stops it on the box.
The suite's output comes back to this machine at least every 10 seconds, so the Board shows its progress as it does
for a run here. The run's record keeps the machine as `machine`: its kind, its name, the step under way,
the seconds of each step, the devbox lease, and the reason when a step failed. `machine.secs.checkout` gives the
total checkout time, including the worktree here. After checkout over ssh or on a devbox, `machine.checkoutPhases`
gives the seconds to make and send the bundle (`transfer`), fetch and check out the commit on the box (`git`),
and run `worktree.setup` there (`install`, zero without a setup command). Each time includes the call to the box.
The commit status names the machine.
For a box it says "a Linux box over ssh" and not the host name, because the status is public. For a devbox it says
"Namespace Devbox <size>". When the suite uses an earlier pass of the same commit and runs no test, the status names
no machine.

When the box cannot be reached, or its setup or checkout fails, the run ends as `not started` with the reason. When
the devbox cannot be leased, the reason is "Not logged in to Namespace" for a missing login. No
test runs, no status is posted, and the suite never moves to another machine by itself. `release-run stop` also
stops the suite on the box or the devbox. When the stop cannot get the release lock, or a release run that
started next got it first, the stop does not stop that suite, and it fails with a message that says so. `release-run atonce` does not print a number for a devbox, because Conveyor
reads its test slots when a run leases it. To run one suite on this machine without a change to the rule, add `--machine local`:
`conveyor.sh release-run [prep] <version> [--parallel | --serial] --machine local`. That run does not use a pass
from a box, so the suite runs on this machine.

With `conveyor.sh control suite-machine actions [--machines <n>]`, Conveyor runs the release suite on GitHub Actions.
From the Board (**Rules**, **Testing & checks**, **Release test suite**), an admin can pick **GitHub Actions** and use
**Set up GitHub Actions** to confirm once: it runs `suite-machine workflow add`, merges the pull request that it
opened (checking the branch, file, and head commit), and runs the full check to start the test job. Choosing **GitHub
Actions** alone changes nothing on GitHub. If a step fails or the page closes, the row resumes from that step with
**Try again** or **Continue setup**.

Conveyor remembers a passed setup job (the probe) until the workflow file changes. If GitHub still does not list
the probe after 10 minutes, the next check starts a new one. With `--no-create`, `suite-machine check` reports
when the missing probe started and leaves it in place.

At the start of the run, Conveyor runs the GitHub Actions readiness check and verifies that the commit is on GitHub; if
either fails, the run ends as `not started` with the reason and never moves to another machine. Conveyor dispatches a
workflow run only when tests must run, so a reused whole pass starts nothing on GitHub and a rerun sends only the
failed and changed files. Files are split across at most as many machines as there are files, longest first from the
last times in the suite record (files with no time use the median). Conveyor finds the run by its id in `run-name`,
keeps the GitHub run id and link in `machine.run` and `machine.url`, polls the jobs every 20 s, and records how many
machines are done, running, and failed.

At the end of each machine's suite step, the GitHub log shows **Failed or unrun test files**.
It lists each `-- FAIL <file>` and `-- notrun <file>` line from `wt.test`, or `none` if there are no matches.
The machine packs its results into `conveyor-suite-out.tgz` for upload, even when tests fail.
Conveyor also reads older ZIP artifacts with loose files. Each archive can hold up to 1 GiB of uncompressed files.

As each machine finishes, its artifact is brought back into `<worktree>.testlog`
and its outputs become one `<worktree>.test`. The run passes only when every machine gives a result with exit 0; a
machine with no result (cancelled, lost, or no artifact) makes the run red with that reason and names its files. Each
failed file runs again alone in one more dispatch, and flaky results and fix cards follow the usual rules. Conveyor
posts the commit status itself. `release-run stop`, reaching `testTimeout`, and 6 failed GitHub reads in a row cancel
the run on GitHub. A coverage map is not made on GitHub Actions; when the pack names one, the output says so.

Each machine's job has a time limit: the pack's `tunables.testTimeout`, in minutes, rounded up. After a change of that
setting or an update of Conveyor, run `suite-machine workflow add` again (or **Update it** on the Board) to put the new
file on GitHub. When the suite of this repository runs, the log of the **Run suite shard** step shows at regular times
how many test files completed and which files run now. When no file ends for too long, the step stops the suite. The
`env` of that step in the workflow file sets both times. A running file whose `# timeout:` line gives it a longer limit
can continue until that limit. When the step stops the suite, it fails, and the log and the machine's output give the
reason, the files that completed, the files that still ran, and each process with its state, the kernel function it waits in and its open pipes. The
results so far are uploaded as usual. The suite of another project gets the time limit of the job, but not these lines.

The pre-push tests can reuse this same workflow and machine limit with **Push tests run on** set to **GitHub Actions**
(`conveyor.sh control push-tests-on actions`; **This machine**, `local`, is the default). Conveyor selects the same test
files as on the build machine, starts only as many GitHub machines as the selected files need (up to the release
suite's **GitHub machines at once**), checks the commits with the privacy check, sends them to the temporary branch
`conveyor/push-test`, and deletes that branch after the run. Conveyor runs each selected test file with
`test.fileCommand` on GitHub Actions (not `test.full`), so unselected files do not run. If `test.fileCommand` is not
set, the push waits without pushing or starting GitHub Actions. A failed file runs again alone once on GitHub; if it fails
again, the push is held as a failed push test is held today. If GitHub does not start the run or its result cannot be
read, the push waits with GitHub's reason and tries again at `pushRetry`; it never moves to the build machine by itself.
Use **Test on this machine this time** (`conveyor.sh push-now --local`) to run one push locally without changing the
setting. **Cancel push** (`conveyor.sh push-stop`) and **Push anyway** also cancel the GitHub run and remove
`conveyor/push-test`.

## The deployment test

When `deployChecksWorkflow` names a workflow ([Commands](commands.md): `control deploy-checks workflow`), `release`
runs that workflow on GitHub after the suite passes and before it merges or tags anything. When no workflow is set,
the release starts nothing on GitHub here.

- Conveyor starts the workflow once on the commit to release. The workflow gets the id of the release run as
  `conveyor_run`.
- GitHub starts a workflow on a branch. If the branch moved on GitHub during the suite, Conveyor starts nothing and stops
  the release. Run the release again to test the new commit.
- Conveyor follows only the run that it started. Runs that a person starts on the same commit do not count.
- The release waits until the GitHub run ends. The limit is `testTimeout`, the time limit of a test run. At the limit,
  Conveyor cancels the GitHub run and stops the release.
- The release goes on only when the run passes. A failure, a cancelled run or the time limit stops it, with nothing
  tagged. The output names the job and step, when GitHub gives them, and has the link to the run.
- A passed run that skipped a job or step does not count, because the skipped part can be the deployment. An example is
  a deploy step with `if: runner.os == 'Windows'` in a job on Linux. A skipped job or step is accepted only when its
  `if:` asks for `failure()` or `cancelled()`, as a step that reports a failure does. Put a deployment that runs only
  sometimes in a workflow of its own.
- Conveyor keeps the pass for the commit. The next release of the same commit uses it and starts no new run. A new
  commit needs a new run.
- `release --anyway` goes over a failed suite only. The deployment test must still pass.
- `release-prep <version>` and `release-run prep <version>` can start while a release waits for its deployment test. The
  release keeps its wait. If the test ends first, the release goes on when `release-prep` ends. Until then, no card lands.
  A second `release` or `release-run <version>` is refused until both have ended.
- The record of that `release-prep` is `release/prep.json` in the cards folder, and `release-run prep` writes its output to
  `release/prep.log`. The Board does not show this run. `release-run stop <version>` stops it by its version. When both
  runs have the same version, the first stop ends the release and the second ends `release-prep`.
- After the wait, the release reads the `conveyor/release-suite` status of its commit again. When that `release-prep`
  posted a failure there, or the status cannot be read, the release stops with nothing tagged. `release --anyway` does
  not read the status again.
- If the suite of that `release-prep` fails, no fix cards come from it, and `release --anyway` does not go over it. Run
  `release-prep` again after the release has ended.

The Board's Release panel shows the workflow, the link to the GitHub run, the jobs done while it runs, and the result in
the step **Deployment test**, before **Release**. The record of the release (`release/run.json` in the cards folder) has the same facts in `deploy`.

### After a failed deployment test

A release that its deployment test stopped waits for you. Conveyor does not run the test again by itself, also not when a
fix card lands.

- `conveyor.sh release-run deploy again <version>`, or **Run it again** on the Board, runs that release again with one new
  GitHub run. When the test passes, the release goes out. Without `<version>`, the command takes the last release run.
- If `main` is still at the tested commit, the test suite does not run again. A release over a failed suite
  (`release --anyway`) stays one, under the same name. If `main` has moved, for example because a fix landed, the suite
  runs first on the new commit, then the deployment test. The commits that you named with `--allow-commit` stay allowed
  in both cases.
- The command starts nothing when a release run is under way, when the last release run was not stopped by its deployment
  test, or when `deployChecksWorkflow` names no workflow. If you clear the workflow while the suite of the retry runs, the
  release stops and tags nothing.
- `conveyor.sh release-run fixcards <version> deploy`, or **File a fix card** on the Board, files one release fix card.
  The card has the link of the GitHub run, the workflow, the job, the step and the reason. While that card is open, the
  command files no second card for the same test. After the card lands, run the test again yourself.
- To file the card only for one test, add its release run (`deploy.conveyorRun` in the record) to that command. The Board
  always does this. If the release ran again after that test, the command files no card and says so.

`release-run stop` cancels the GitHub run too. If GitHub does not cancel it, the command says so and exits with 3. The
release run is stopped all the same. The next release cancels that GitHub run, or goes on with it when the commit is
the same.

## Cards during a release

From the start of `release-prep` to the end of `release`, no card lands on `main`, and Conveyor holds the pushes of
cards. In that time, only the release itself changes `main` on GitHub. Step 6 pushes the release commits and the
tag. Only a plugin gets the commits with its version and the marketplace pin; `release.versionCommand` sets the
version in the files of any project. With Merge PR `release`, step 5 also merges the pull request.
When `conveyor.sh release-run` runs the two commands, this is also true between them. Thus `main` does not move
while the suite runs, and the release does not stop because `main` moved. Cards continue to build, get reviews and run
their tests. A card that gets to its land step waits there, and the Board shows it as "waiting for the release". A
branch that you land with `conveyor.sh land-branch` waits in the same way. With Merge PR `idle`, only
`release-prep` can merge the pull request during the run. On the Board, **Push now** and **Push anyway** push nothing and say that a release run is under way.
When **Push landed** finds the commit green, Conveyor does not push it, and the result gives the same reason. A run that starts while a card lands or a push runs waits until that card or push is done.

The wait for [the deployment test](#the-deployment-test) is the exception: cards land and pushes run while GitHub
runs it. If a card lands in that time, `main` has a commit that the test did not check. The release then stops with
nothing tagged, and says to run it again on the new `main`.

When the run ends, the waiting cards land in their usual order. This is true when the release goes out, and also when
the run fails, when a check stops it, and when you stop it (`conveyor.sh release-run stop`, or **Stop** on the Board).

## Fix cards of a failed suite

When the suite of step 4 fails, run `conveyor.sh release-run fixcards <version>`. It skips files that passed
their rerun and tells you how many it skipped. If one case still fails, the card names that case.
If more than 100 files need new cards, the command files none and says the run broke off. Check
`release/run.log` in the cards folder.

Each card holds at most 10 failed test files of one area. The card's title is
"Release fix: <n> failed test files in <area> (<version>)". Its body names each file with its failure line, has one
Done-when line for each file, and has the line `Release fix: <version>`. The command files no card for a file that
an open fix card of that version names. So you can run it again. A fix card that waits
for your release does not count, such as an issue from someone outside the project that you have not released. An
issue that `release-run fixcards` filed still counts while it waits for your approval. If you run
`conveyor.sh control hold` on a fix card, it stops counting at once, even before its first release.
A failed check that is not a test file, such as a
privacy hit, gets a fix card of its own: put the line `Release fix: <version>` in its body. The Foreman does all
this for you when the `release-check` kind of standing yes is on.
With the Rules tab's **Release fix cards** On, a fix card has no GitHub issue (`conveyor.sh card --release <version> <title> <body>`). Conveyor reads its `Release fix: <version>` line, and the record of the run lists it by its card id.

`conveyor.sh serve` reads these cards once a minute. It reads every
open fix issue or card with the version's line, whenever it was filed, and any fix filed, landed or closed after the
failed suite started. The record of the run (`release/run.json` in the cards folder) lists
them under `fixes`, each with its state: `open`, `landed`, or `closed` (closed with no landed card).
A fix that Conveyor split is `landed` when its issue still has the `Release fix: <version>` line (and was not
deleted), it was not picked again after the split, and each part landed with a commit (at least one after the failed
suite started) with no part retried, cut again, split again, shut, or landed without a commit. If any of those fails,
or if you stopped the wait before the fix was recorded as `landed` and all its part commits were pushed, it stays
`closed`. When each fix
card has landed, its commit is in the commit that step 4 tests, and no card is on the belt, Conveyor starts a new run
itself, one time. The kind of new run comes from the kind of failed run:

- The failed run was `conveyor.sh release-run <version>`: Conveyor runs `conveyor.sh release-run <version>`. The suite
  runs, and when it passes, the release goes out. Each refusal of `release` still applies.
- The failed run was `conveyor.sh release-run prep <version>`: Conveyor runs `conveyor.sh release-run prep <version>`.
  The suite runs, and nothing is released. The watcher's line says `suite of release <version> passed`, then
  `nothing released`.

The record of the run says `full: true` for a full `release-run`. A record with no `full` gets `release-run prep`. With
Land as `pr` and the rule Merge PR set to `button`, step 4 tests `main` on GitHub, so this waits until you merge the
pull request. With Merge PR set to `idle`, unrelated queued work held by the release limit does not stop Conveyor from
merging the pull request. Once no open fix card or open unheld review follow-up waits to start, Conveyor merges it so
the landed fix cards reach `main` on GitHub. With Push after a combined test run on, Conveyor pushes the landed fix
cards without waiting for the batch once every fix card has landed. Their commits then reach the branch that
`release-prep` tests. While a `conveyor.sh
machine-restart` waits, this waits too, and starts after the restart. The record of the new run says `by: "fixes landed"`. The run uses the passes of the earlier suite, as step 4 does. A
fix card that was closed with no landed card stops this, and the Foreman's wake names its issue or card id. Then run the same kind of run again yourself: the watcher's
line names it, `release-run <version>` or `release-run prep <version>`.

A landed fix card's commit can be missing from the commit that step 4 tests for a short time: the push to GitHub has
not ended, or a pull request is not merged. Then the run waits and Conveyor looks again in a minute.
When a split fix slice lands on both the default branch and another branch, Conveyor uses only the default branch
landing. The other landing does not hold the release, even if its commit stays off the default branch. It also does
not restart the release.
The record of the run keeps the reason under `held`: the commit that step 4 would test (`head`,
or `null` when GitHub could not be read), the fix commits it does not have (`missing`), and `looks`, the number of looks
in a row that stopped for this reason. When the last look did not stop for this reason, or no look was made yet, `held`
is `null`. At each such look, the loop's log shows one line:

```
conveyor: release-prep <version> does not start again yet: the commit the suite would run on (<head>) does not hold #<n> (<commit>); looked at again in 60 s
```

The Foreman gets a wake for this only when the second look in a row still stops the run, or when `held` is `null` and no
loop is running. When a second or later look stops the run, the wake says that release-prep
`did not start again after <looks> looks`, and it names the commit that step 4 would test and each fix commit that is
missing. When `held` is `null` and no loop is running, the wake says that release-prep `did not start again`, with no
look count or commit IDs. It says that no loop is running to look at the fix commits and asks you to start the loop:
`conveyor.sh serve` makes these looks, and `conveyor.sh run` does not.

### Which cards start while a release waits

While `release-prep` or `release` runs, also while it makes the coverage map, the loop starts no new card, except the
fix card for a red `main`. This is also true between `release-prep` and `release` when `release-run` runs the two.
While a failed run has a fix card or fix issue that is open, the loop starts only the cards below. A fix issue that
the control record holds, such as one that someone outside the project opened, does not turn this limit on. For an
issue from someone else that you released, Conveyor reads the text you released. The issue is a fix only when that
text has the `Release fix: <version>` line, whatever changed after. But if someone takes the line out of an open
issue before a card starts, Conveyor holds the issue again, and it is not a fix. A closed issue is not held again, so
it stays a fix. If Conveyor kept no copy of that text, the issue is
not a fix. This occurs, for example, when you released the issue after it closed. If someone deletes such an issue on
GitHub after Conveyor found it as a fix, it stays a closed fix. If no card started it, it does not keep this limit
on, and the run waits for you to run step 4 again. If a card started it, it keeps this limit on as any other fix does. If Conveyor had not found it yet, it is not a fix, and
the loop log says so. When each fix card of the failed run has landed or closed, open unheld review follow-ups of those
fix cards can still start during the release hold. Held, closed, landed or blocked follow-ups do not keep this limit
picking follow-ups. Once no open unheld fix card or review follow-up remains, the loop starts only the fix card for a
red `main`. This is also true when you close your own fix issue before a card starts it. A closed fix issue that someone
outside the project opened, and that no card started, does not keep this limit on. This continues until the run starts
again, or until you stop its wait with `conveyor.sh release-run stop`. With Land as `pr` and Merge PR set to `idle`, or
with Push after a combined test run on, neither rule holds landed fix cards from reaching the branch that `release-prep`
tests.

While the limit is on, the loop starts only these cards:

- the fix cards and fix issues of that release, and the GitHub sub-issues of a fix issue,
- their review follow-ups, and the follow-ups of those follow-ups,
- the fix card for a red `main`.

The pause (`conveyor.sh control pause`) does not stop the fix cards of a failed run or of a refused `release` step.
While the belt is paused and the run waits on its fix cards, the loop starts each released fix issue and fix card
with the line `Release fix: <version>` of the run's version, such as one from `conveyor.sh card --release <version>`.
The cards at once setting, the usage guard and the machine's slots still apply, as on a running belt. Their review
follow-ups, a land-branch card and every other card wait for `conveyor.sh control resume`. A pause that the loop set
itself after a failed sign-in holds the fix cards too. With the belt running, a refused `release` step sets no limit
on the queue, and the loop starts no suite or release by itself after its fix cards land. `conveyor.sh pick --dry`
names the fix issue that the paused loop would start.

If Conveyor cannot read which fixes may start, the Board shows all queued issues and cards as waiting for the release.
Other issues and cards stay in the queue. Each issue or card that waits shows `waits for release <version>` on its line
in the Queue on the Board and in /pulse. `conveyor.sh foreman status` lists both on the `waits for release <version>:`
line. A fix that you file holds the queue at the next pick, also before the
run's `fixes` list shows it. When you remove the line `Release fix: <version>` from an open issue or card, the next
pick does not start it as a fix. A card that is already on the belt continues. When the release goes out,
when the next run starts and ends, or when you stop the run with `conveyor.sh release-run stop`, the loop
picks from the full queue again. The Board has no **Stop** for a run that waits on its fix cards. A stop of such a
run leaves the cards open, and the run does not start again by itself. The run's `fixes` list still shows each listed
fix when it lands. When no listed fix can still land (each one landed, or its issue is closed or deleted and no card
of it is on the belt), the loop stops reading that list. The failed suite stays in the record, so you
can still release over it ([A release over a failed suite](#a-release-over-a-failed-suite)). When the record of the
run cannot be read, the loop picks from the full queue. The loop log tells when the limit starts and stops, and why.

## A release over a failed suite

Use this only when the owner says so, and only when the failures are not in the code that you release. An example is
a test that fails only when the machine is busy and passes when it runs alone. Fix the test in a later release.

Run `conveyor.sh release <version> --anyway --by <who>`, with the name of the person who decided. It releases the head
of `main` only when step 4 ran the suite on that same commit and the suite failed. It stops, and changes nothing, when
the suite did not run on the head of `main`, or when `main` moved after the suite ran. Then run step 4 again. All the
other checks of step 5 apply.

Before it releases, the command prints the failed files and cases. It does not run the suite again, and it posts no
status: the `conveyor/release-suite` status of the commit stays failure. The GitHub release has the notes, then a
section "Known test failures". This section says "released over a failed suite by <who>" and lists the failed files
and cases. The record of the release (`release/run.json` in the cards folder) keeps the same names. In a public repository, the
privacy check reads `<who>` and these names before anything is tagged. If it finds something, the command stops and releases
nothing.

When the suite fails on the head of `main`, the Board shows **Release anyway** in the version box and in step 3 of
the Release panel. The first click shows the failed files and cases. The second click runs
`conveyor.sh release-run anyway <version>`, with you, the Board user, as `<who>`.

`release-run anyway` waits for the release for a short time, less than the time limit of a Foreman `ask`. When the
release ends in that time, the command shows its output: the release line, or the refusal and its reason. When the
release is still running, the command shows a line that says so and names its output file (`release/run.log` in the
cards folder). Read the result in `foreman status` or on the Board.

## A release without the test suite

Use this only when the owner says so. Run `conveyor.sh release-run skip <version> --by <who>`, with the name of the
person who decided. Add `--allow-commit <sha>` for each pushed commit whose privacy hits the owner keeps, as
[Pushed commits the privacy check finds](#pushed-commits-the-privacy-check-finds) says. It stops, and changes nothing, when there are no notes (the state folder has no
`release/<version>.md` with text, and `main` on GitHub has no `docs/releases/<version>.md`), or when the tag
`v<version>` exists. Then it stops the release run of that version, as `release-run stop <version>`
does, and runs `release` with no suite, no remote CI checks and no deployment test. All the other checks of step 5 apply, and so do the
release hold and the pause. `release-run anyway` overrides only a failed local suite, never failed remote CI checks. It writes the notes into the release commit as step 6 does, tags `v<version>` and makes the GitHub release. With Land as `pr` and the rule Merge PR set to `release`, it
also merges the landing pull request, as step 5 does. The Board's Release panel then shows the suite as not run.

The command waits for the release to finish and shows its output: the release line, or the refusal and its reason.
When started from the Board or `/pulse`, it waits for a short time and, if the release is still running, shows a line
that says so and names the folder of the release's output (`release/skip.<id>` in the cards folder). The release
continues even if the shell that ran the command ends first, for example an ssh session. Read the result in
`foreman status` or on the Board. To stop the release, use `release-run stop <version>`.

It posts no `conveyor/release-suite` status, and the pack's `release.after` command does not run. The GitHub release
has the notes only. The record of the release (`release/run.json` in the cards folder) keeps `skipped`, with `<who>`,
the time, and `ci: true`. `foreman status` and the Board's Release panel show the release as "released without the test
suite".

On the Board, the Release panel shows **Release without tests**. It acts on the version of the last release run while
that run is not released. Otherwise it acts on the version in the box. It does not show when that version is not
higher than the newest tag, or when it is the version of the last release run and that run is released. It is off while its request is sent, while the release step of that version runs, and while the last run still gives back its box. The first click reads
"Release <version> without tests: click again". A second click within 5 seconds runs `conveyor.sh release-run skip
<version>`, with you, the Board user, as `<who>`, so the release body names you in its section "Released without the
test suite". The head of the panel then says "released without the test suite". The `/pulse` pane's actions tab
offers the same button, with the same two presses, for the version of the last release run, when the Board's
button for that version is on.

## Pushed commits the privacy check finds

If the repository is public on GitHub, `release-prep` checks the tracked files before it drafts notes or starts
the suite. If it finds a hit, it lists each file and line and stops. It also stops if it cannot read the terms
file that the host file names. `release` runs the check again before it tags the commit.

Both commands check each commit since the last tag. If only pushed commits have hits, `release-prep` lists them
and continues. The owner must approve each one at release with `--allow-commit`.

The privacy check reads each commit message since the last tag.
It also reads the lines each commit adds, except in GIF, MP4, PNG, JPEG, WebM and WebP files.
In commit messages, release notes, issue text and ordinary files, an email address, a home path or a key
can stop the release by its form alone. The check also looks for private terms.

Conveyor uses `tests.patterns` in `.conveyor/project.json` to find test files. Helpers and fixtures count
only when their paths match those patterns. Suite runners and `.md`, `.txt` and `.rst` files always get
the ordinary file check, even when their paths match. The same rules apply to tracked files and added lines
when you release, push a card or use
**Push anyway**. In a test file, these hits stop the check.

- A private term from the terms file.
- A home path for the account that runs the check or an account in the terms file.
- An email address in the terms file or a Git author or committer address from the repository's history.
  Conveyor skips noreply addresses from Git.
- A private key block, a GitHub token with a valid checksum or another key with the full format and a
  value that looks random. Words and sequences of digits can serve as samples.

Conveyor reads the account and Git history each time. If it cannot read either, the check stops.
Someone else's home path or address can pass in a test file. Add it to the terms file to stop it.

For a path with the git attribute `linguist-vendored` in the commit being released (`.gitattributes` sets it for
`.claude/dashboard/vendor/**` and `conveyor/vendor/**`), the check passes over email addresses and private terms in the
added lines, and still refuses tokens, keys and home paths. Test files keep the rules above.
GitHub's bot sign-off address `support@github.com` (as in the
`Signed-off-by` line of a Dependabot commit) is not a hit, so that line alone does not need naming. Any other hit in
that commit still stops the release. A commit that is already
on `main` on GitHub stays in its history. Only a history rewrite and a force push can remove it. When the owner
decides to keep that history, run:

`conveyor.sh release <version> --allow-commit <sha> [--allow-commit <sha>...] --by <who>`

Name each commit that the refusal lists, and the person who decided as `<who>`. The privacy check then passes over
the named commits. It passes over a named commit only when that commit is on `main` on GitHub. If a named commit is
not there, the command stops and releases nothing. A finding in a commit that you do not name still stops the
release, and the check of the tracked files does not change. Before it releases, the command prints the commits it
passed over. The record of the release (`release/run.json` in the cards folder) keeps these commits and `<who>`. You
can use `--allow-commit` together with `--anyway`, with one `--by`.

## A release from the Board

The Release panel on the Board's Overview tab does steps 4 to 6 ([The Board](board.md#release)). Type the version and
click a button two times. The card has two buttons. The first writes the notes draft and runs the suite, or runs the suite: **Draft notes**, **Run suite**, **Run
suite again** or **Run again on the new main**. The second is **Release** with the version. It is disabled, and says
what it waits for, until the version has notes and the suite passed on the head of `main`. The notes are the draft
in the state folder, or a `docs/releases/<version>.md` that is on `main` already. The first button runs
`conveyor.sh release-run prep <version>`: `release-prep` alone, which releases nothing. For **Release**, the second click is the owner's yes. Conveyor
runs `conveyor.sh release-run <version>`: `release` alone when the suite of that version passed on the head of `main`
and `main` did not move after it, else `release-prep`, then `release` when the suite passes. The output of the two
is in `release/run.log` in the cards folder. When a step stops, the panel shows each reason, and nothing more runs. `/pulse` shows the run while it is in
progress ([/pulse](units.md)). `conveyor.sh release-run stop <version>` stops only a run of that version. If a run of
another version started after the panel showed it, nothing stops.

An older version of Conveyor added the notes draft to `main` with a card, and its run waited for that card. Nothing
starts such a run again now. While it waits, Conveyor refuses a run of another version, and the panel shows **Stop**
for it whatever version you type, with that run's version. **Stop** runs `conveyor.sh release-run stop <since>`, with
the time that run started, and ends the wait. The card is not closed: `conveyor.sh shut` closes it.

## Release notes

The release notes are for the people who use Conveyor. Each release has its notes in `docs/releases/<version>.md`,
and the GitHub release shows them. Until the release, the notes are a draft in `release/<version>.md` in the state
folder. The release commit writes that draft as `docs/releases/<version>.md`.

- The first line is the heading `# <version>`. The next line says in one sentence what the release is about.
- `##` sections have the name of what a user does or sees, for example Cards, The Board, In Claude Code or Setup.
  If the root `README.md` has `##` sections, use their names. Otherwise, choose clear names for the changes.
  There are no `###` headings.
- Each bullet tells one change in plain English: what the user sees or can do now.
- The notes name no file, script or function, no path, no issue or pull request number, no commit hash and no
  internal part of the engine, and have no "Closes" line. They can name what a person types or sees: a slash command,
  a setup question, a setting or a button.
- The notes name no command file, and `conveyor.sh` is one. Name a command by what the user types in Claude Code or
  clicks on the Board, for example "Conveyor's doctor check".
- Changes that only touch tests, refactors or tools are not in the notes, or are in one plain line when a user sees
  no change.

`conveyor.sh release` and `conveyor.sh release-prep` check the notes for a `###` heading, an issue number, a commit
hash, a path or file name, and "Closes". When they find one, they stop and give the line and the rule.

### Your own layout

To give the notes your own layout, for example `###` area headings and bullets that start with a bold name, write
the layout in a text file in your repository and set `release.notesStyle` in `.conveyor/project.json` to its path
([Configuration](configuration.md)). The file has at most 4,000 characters, and Conveyor reads it from the commit
that it releases. Then:

- The notes draft follows the file in place of the first three rules above and the rule on changes that a user does
  not see. Each heading of the draft is a README section name or a heading that your file names, for example
  `### Behind the scenes`. Where your file gives a word in capitals, or a word in `<>` or `{}`, in place of the
  version, for example `# Release VERSION`, the heading `# Release 1.1.0` also passes. A version or a word in small
  letters in that place is fixed text, and the heading must match it. Its lines still name no file, path, issue or commit.
- The check lets a `###` heading pass. It still stops on an issue number, a commit hash, a path or file name, and
  "Closes", also in notes that you write yourself.
- When the commit does not have the file, or the file has more than 4,000 characters, `release-prep` and `release`
  stop before the draft and the suite, and give the setting and the file. `conveyor.sh doctor` gives the same
  problem.

With no `release.notesStyle`, or an empty one, the notes have the layout above.

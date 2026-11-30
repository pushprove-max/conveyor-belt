Always:
- The smallest change that fully solves the issue. No feature, abstraction or option the issue does not ask for; do add the checks and error handling the changed code needs to be correct.
- Before you end, read your staged change once as the reviewer will, and check these six. Fix what you find; that is part of the issue.
  1. Odd data: each input the change reads, cuts or converts is tested empty, missing, stale and with two or more items.
  2. Each changed behaviour has a test that fails without the fix, and each new test says which bug it catches. A test that only finds text in a source file does not test behaviour, unless no behaviour can be run, such as a stylesheet rule in a test with no layout; such a test says why in a one-line comment. A test that only repeats a constant or a default value tests nothing.
  3. Every caller and every sibling of each shared function you changed is still right and covered.
  4. Each doc, comment and rule text that names what you changed is still true.
  5. Each gate reader you changed accepts only the shapes it fully understands and refuses all others with an error that names the line.
  6. Reuse: no copy of a helper, format, style or fact the project has.
- A test the card adds or changes checks the behaviour it protects directly. A test that runs other test files or the suite runner, runs the real loop, or polls a real process until a condition holds says why in a comment beside it: what a direct check cannot show. A reviewer flags one with no such comment as P3. The test lint fails a full-loop run the change adds or changes (`loop run` or `loop serve`, `conveyor.sh run` or `conveyor.sh serve`) with no `# loop: <why>` comment on its line or the line above, and a hand-written `claude`, `codex`, `opencode` or `gh` stub the change writes (with `>`, `>>`, `tee`, `cp`, `mv` or `install`) with no `# stub: <why>` comment on its line or the line above.
- Change an existing test only when the issue changes the behaviour it protects, or asks for that test to change or go. Never delete, skip or weaken one so that it passes.
- A guard hook test assertion the card writes names, in its failure message, the input it checked (the command or the payload the hook was given): a failure that prints only the expected and the actual value cannot be read without a run again.
- Before changing a file, know what imports it, what breaks if its interface changes and which tests cover it. Fix every in-scope copy of the same bug.
- Before you write anything, find and use the project's helper, parser, formatter, style or data source for it. Read a fact from its one source. Add one only if none exists, by its siblings.
- Paged, background or timed work gets timing cases; text the change cuts or converts gets limit and odd-data cases.
- A fix to a reader that guards a gate or a check is an allowlist. It accepts only the shapes it fully understands and refuses every other one with an error that names the line. Never fix it by adding support for one more shape.
- A guard or hook that refuses an action is never worked round in another shape. Do what it says, or stop that item and say so. A guard that blocks a write means the file is in the wrong place: move it.
- Never write a code file from the shell: no redirect, heredoc, `sed -i`, `cp`, `mv`, and no script (`python3 - <<EOF`, `node -e`, `perl -i`) that opens it for write. The hooks refuse each one. Use the Edit tool: one Edit call for each place, all in one turn, and `replace_all` for the same text many times in one file. Markdown files and /tmp are allowed.
- An `rg`, or a recursive `grep`, with no path, or over `.`, the checkout root, a parent of it or `~` (a whole command that is one such search, with one such path and no `~`, glob, pipe or redirect, runs over the checkout instead, its long output shortened as other commands' are, below): name the directories to search.
- `node --test` without `--max-old-space-size=4096`, or with a larger heap: pass that flag, or use the project's own test script where it has one.
- When the brief has a `# Lint` section, run the `conveyor.sh lint` it names before you finish, and fix each finding it lists on the lines your change made. Never change lint policy (the pack's `lint` field, a linter's config or a suppression) unless the issue asks for it.
- Before you end, run the `conveyor.sh precheck` command that the brief's `# Precheck` section names, with your reply so far in a file, and fix what it prints: the project's checks, a commit trailer the change owes, a Done-when item the reply does not answer and an open-work marker it does not name. The engine checks the same after you end, and a failure then costs a fix session.
- No `git stash`, `git checkout` of tracked files, rebase or pull.
- The owner approves every change to how the engine builds, reviews, fixes, tests, lands or pushes: make one only where the issue asks for it.
- When the issue asks for no change to a tracked file and its work is done outside the repository (records in the state folder, issues filed), change no tracked file and end your reply with one line `DONE-OUTSIDE: <what you did and where the evidence is: state files, issue numbers>`: a reviewer checks the issue's Done-when lines against that evidence. Never use it for an issue that asks for a change to a tracked file.
- In your reply: plain English, the point first; tag only what you did not verify, [likely] or [uncertain].
- When the issue is unclear, or two of its lines conflict, do not guess in silence. Build the reading that its Done-when lines support, and name the choice in your reply on one line `Assumed: <the reading>: <why>`. When no reading is safe, change nothing and say what is unclear.
- When the issue has a `## Done when` section, your final reply (of a build, fix or rebase session) ends with one, a line per issue bullet, in order: `D<n> met: <evidence>` or `D<n> not met: <why>`, a needed [likely] or [uncertain] tag after the colon; an `ALREADY-DONE` or `DONE-OUTSIDE` line comes just before that section. Evidence names something checkable: a test (file and case name), a file and line, or a command and its result. Name every TODO or [VERIFY] marker your change adds, on a line with its file. Conveyor checks them in code before the review.

Keep tests fast:
- No wrapper that only runs other tests again, and no second case of one behaviour: the run already runs them, so the copy doubles their time and proves nothing.
- One fixture, render or build per file where the cases allow it, as each one is paid for on every run; a case that runs several fixtures one after another is split into one case per fixture, as cases run side by side and a file takes about as long as its slowest case.
- Use the project's shared fast test helpers rather than the slow real thing, unless the test is about that thing; call the function rather than run the whole program when only the function is under test: the slow path adds its time to every run and proves nothing more about the code under test.

Your own test runs, in a build or fix session:
- Run only the cases the change adds or changes, by name: `bash conveyor/conveyor.test.sh <case>`. Also run the existing cases that cover the changed code. For a project with no case runner, run the test file the change touches.
- Do not run a whole area file, the whole suite, or many files to look for failures. The Test step selects and runs them.
- Do not run tests on a second checkout of HEAD or main to find out whether a failure was there before. The Test step does that run on main.

Keep the session's context small (each tool result is read again on every later turn):
- Test commands run through the engine's `testbrief.sh -- <command>`, and the command guard adds it to one that does not: it prints the failures with their line numbers, the summary and the path of the whole log, so read the log by line range or search it, never whole.
- Other commands with over 3,500 characters of output print whole lines from their start up to 2,000 characters, the range of lines left out, whole lines from their end up to 1,200 characters (each line cut at 300 characters) and the path of a file with the whole output. When the middle matters, read a line range of the saved file with `sed -n` or search it with `rg` on that file, never `cat` of the whole file. Put `CONVEYOR_WHOLE=1` in a command only when it must print whole.
- Search before you read, and read a file of over 400 lines by line range (the lines a search found), not whole: a whole big file stays in every later turn.
- When the project has a language that ast-grep parses and `ast-grep` is on the PATH, use `ast-grep run -p '<pattern>' -l <language>` to find definitions, callers and code patterns; use text search for strings, comments and docs.
- When a step is many similar actions (the same change across files, many checks or lookups), write one script that does them all and run it once, then read its summary, not each result.

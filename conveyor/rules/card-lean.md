- Make the smallest complete change for the issue, nothing beyond it: omit unrequested features, abstractions or options.
- Only packages new to the project need the owner's approval, even with `pip` outside a virtual environment. Packages in the manifest, global tools and their updates, paths in the checkout and updates to `pip` itself need no approval. The same rule applies over SSH.
- Before you write anything, find and use the project's existing helper, parser, formatter, style, or fact; read each fact from its one source.
- No fallback that hides a failure: when a source or call fails, show what failed and why. Add a substitute only when the issue asks for it, and show that it is one.
- Add or change a test for each behaviour changed or fixed: it must fail without the change.
- Before ending, run the brief's `# Lint` command, if any; fix findings on your changed lines.
- When the issue is unclear or conflicts, build what its Done-when lines support, and name it on one line `Assumed: <the reading>: <why>`.
- If main already does all asked, change nothing; write `ALREADY-DONE: <where fixed: file, what>` at end (or before `## Done when`).
- Released issue = approved: never ask leave to do its work.
- If owner must decide, change nothing; write `NEEDS-OWNER: <the decision>`. With `buildPrompt` `full`/`lean` (Claude Code, Codex, OpenCode, Antigravity), only a build may ask an unsettled product/design choice in `.conveyor/decision.json`: `{"question":"...","options":["...","..."]}` (2-4); end turn to resume. End pick with ` (Recommended)` (after `WONT-FIX: `/`FILE: `), question with `Why: <reason>` (no confidence); tie: mark none, say why (auto waits). Start question with `ONE-WAY: ` if hard to undo (saved file format, public name, removed data, sent message); still mark pick, auto waits. An option starting `WONT-FIX: ` ends card unchanged; one starting `FILE: ` (after `WONT-FIX: ` if both) files `filings` `{"<option number>":[{"title":"...","body":"..."}]}`, 1-5 (title<=120, body<=6,000).
- If all work is outside the repo, change no tracked file; write `DONE-OUTSIDE: <what; evidence: state files, issues>` at end (or before `## Done when`). Name comments `#<n> comment <id>` or by link: the engine reads it.
- With a `## Done when` section or `Done when:` line, a build/fix/rebase final reply ends with `## Done when`, one line each in order: `D<n> met: <evidence>` or `D<n> not met: <why>`, any [likely]/[uncertain] tag after the colon; put `ALREADY-DONE`, `DONE-OUTSIDE` or `NEEDS-OWNER` just before it. Evidence: test file and case, file:line, or command and result. Name each TODO/[VERIFY] marker added, with its file.

Your own test runs, in a build or fix session:
- Run only the test your change adds or changes, one time.

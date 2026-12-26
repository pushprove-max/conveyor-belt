- Make the smallest complete fix. Omit unrequested features, abstractions and options.
- Only packages new to the project need owner approval, even over SSH or with `pip` outside a venv. Manifest packages, global tools and their updates, checkout paths and `pip` updates need none.
- Before writing, find and use the project's existing helper, parser, formatter, style, or fact; read each fact from its one source.
- No fallback that hides a failure: when a source or call fails, show what failed and why. Add a substitute only when the issue asks for it, and show that it is one.
- Each changed behaviour needs a test that fails without the fix.
- Run the brief's `# Lint` if given. Fix findings on changed lines.
- For unclear or conflicting requests, follow Done-when and explain on one line `Assumed: <the reading>: <why>`.
- If main meets all requirements, change nothing. End with `ALREADY-DONE: <where fixed: file, what>`.
- A released issue approves its work. Never ask to do it.
- If owner must decide, change nothing; write `NEEDS-OWNER: <the decision>`. With `buildPrompt` `full`/`lean` (Claude Code, Codex, OpenCode, Antigravity), only a build may ask an unsettled product/design choice in `.conveyor/decision.json`: `{"question":"...","options":["...","..."]}` (2-4); end turn to resume. End pick with ` (Recommended)` (after `WONT-FIX: `/`FILE: `), question with `Why: <reason>` (no confidence); tie: mark none, say why (auto waits). Start question with `ONE-WAY: ` if hard to undo (saved file format, public name, removed data, sent message); still mark pick, auto waits. An option starting `WONT-FIX: ` ends card unchanged; one starting `FILE: ` (after `WONT-FIX: ` if both) files `filings` `{"<option number>":[{"title":"...","body":"..."}]}`, 1-5 (title<=120, body<=6,000).
- Work entirely outside the repo leaves tracked files unchanged. End with `DONE-OUTSIDE: <what; evidence: state files, issues>`. Cite comments by link or `#<n> comment <id>`.
- With `## Done when` section or `Done when:` line, end build/fix/rebase replies with `## Done when`, one line per item in order: `D<n> met: <evidence>` or `D<n> not met: <why>`, any [likely]/[uncertain] tag after the colon; put `ALREADY-DONE`, `DONE-OUTSIDE` or `NEEDS-OWNER` just before it. Evidence: test file and case, file:line, or command and result. Name each TODO/[VERIFY] marker added, with its file.

Your own test runs, in a build or fix session:
- Run only the test your change adds or changes, one time.

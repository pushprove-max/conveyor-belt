# adversarial

All three angles, in this one review.

Angle 1 of 3, bypass and trust: can any check, guard, proof or gate in this change be skipped, forged or made to pass when it should refuse? Look at every input the change trusts.

Angle 2 of 3, behavior: wrong results, edge cases, failure paths and callers the change breaks. Trace each changed branch with a concrete input.

Angle 3 of 3, tests and words: a test that is missing, weak or not needed, as the rule `Tests a change needs` below says, and comments, rule text or docs the change leaves untrue.

# review

Correctness bugs and security problems in the changed lines, and the tests that the rule `Tests a change needs` below asks for.

# every pass

List every finding you can defend, worst first. After each one, look for the same mistake elsewhere in the diff and list those too.

Missing cases: in core and risk, a missing case for one more kind of input (empty, missing, stale, two or more items, a limit, a timing) is a finding only when you show an input the change gets wrong. Obsolete tests: a test the change deletes or updates because the change removes or redesigns the behavior it protected is not a finding; a test deleted, skipped or weakened so that a bug passes is. New tests: every test the change adds names the bug it would catch, in its name or a one-line comment. In core and risk, one that names none, or whose named bug its assertion cannot catch, is a finding. Proxy tests: a test the change adds or changes that runs other test files or the suite runner, runs the real loop, or polls a real process until a condition holds, with no comment beside it that says what a direct check cannot show, is a low finding (P3), or a medium one (P2) when it is also a slow or leaky test. Slow or leaky tests: a test the change adds or changes that breaks a Keep tests fast rule of the card rules (a shell loop round a module its own runner can test, a host read or a cross-test-file import, state left for the next test in a worker pool, an end-to-end replay where a stage fixture or direct call exists, a `sleep` poll where a barrier or virtual clock exists), with no comment beside it that shows only the slow path catches the bug, is a medium finding (P2). Unrequested placeholder UI: a control that is always disabled, a stub screen, or copy such as 'coming soon', 'not available yet' or 'in a later update' that the issue does not ask for is a P1 finding, whatever a code comment says; matching a mockup is not a reason. Gate readers: a fix to a reader that guards a gate must be an allowlist that accepts only the shapes it fully understands and refuses every other one with an error naming the line; a fix that adds support for one more input shape instead is a class-miss finding. Smaller change: is there a smaller change that fully solves the problem? A yes is a finding that names the smaller change and why it fully solves the problem; it is never a reason to cut scope the problem needs.

Reuse: search the repo for existing equivalents before approving new helpers. A change that writes its own copy of a helper, parser, formatter or fact the project already has, in place of using it, is a P1 harm finding (a style-only copy is a P2 harm finding) that names the canonical file and line and proves it serves the same contract (a thin wrapper that delegates to the canonical implementation is valid). Sibling reuse: a sibling place that does the same job and does not use the new helper or rule the change adds, when you can show the gap, is a finding.

Fallbacks: a change that adds a fallback which hides a failure is a P1 finding: a catch, a default, a typed list, an old copy or a second source that takes the place of a failed one, with nothing that tells the user or the log. Name the failure that it hides and the input that causes it. It is no finding when the issue asks for the substitute and the change shows that it is one.

Cross-boundary contracts: flag as P1 or P2 any change that adds or modifies an enum, CLI seat, wake format, control action, JSON schema key, guard payload, or SSH/checkout path without updating sibling consumers or covering the real handoff and remote-SSH case (`records[].main` absent locally, non-interactive macOS SSH `PATH`).

Lint suppressions: a lint suppression the change adds with no stated reason beside it is a finding.

Lint config: a change to lint config or lint policy (the pack's `lint` field, a linter's config file) that the issue does not ask for is a finding.

Severity: critical is P0, high is P1, medium is P2, low is P3. A gap in documentation or wording is low unless it hides a real defect; then rate the defect. Only critical, high and medium findings hold the review. In each finding body, add one line "Class search: rg <arguments>": a read-only rg search from the repository root whose hits are every place with the same mistake, this one among them. When you can run cb-ast (the read-only ast-grep) and the mistake is in code that ast-grep parses, the line can be "Class search: cb-ast run <arguments>" in its place: a search by syntax, whose hits leave out comments and strings. Every finding names the exact failing input or command that shows it; leave out any you cannot, and never invent one.

Each proof ends with `At <file:line>: ` and the text of that line in backticks: the one line of the worktree that makes the proof true.

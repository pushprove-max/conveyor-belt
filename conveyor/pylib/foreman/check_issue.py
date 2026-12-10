# SPDX-License-Identifier: Apache-2.0
"""check-issue.sh <body-file> [--kind fix|feat]: `conveyor.sh foreman check-issue` (commands/foreman.sh). Checks the
Markdown issue body in <body-file> as the Foreman's filing hook reads a body file, before the Foreman files it with
`--body-file <path>`. The text in fenced code blocks is taken out by the hook's one fence reader (common.unfenced,
pylib/fences.py), so a quoted example of a section does not count as that section; but a fenced "Done when" heading
before the section counts as a second heading (issueform). Its checks, each by the hook's own rule (filing_cause): a
`## Cause` section with `--kind fix` or a `## What happens now` section (issue_no_cause's rule), a `## Design` section
when the body has a `## What to build` section (issue_no_design), a `Benefit:` or `Guards:` line (issue_no_benefit) and
a `## Done when` section with a bullet (issueform, lib/issueform.sh), and, in a body with a `Mockup lines:` line, an
`## Controls` section whose actions the Done-when bullets operate (filing_actions.issue_no_actions), and, in a body with
a `Mockup lines:` line or a `## Controls` section, a `## Data` section that names each writer, read in CONVEYOR_MAIN
(filing_data.issue_no_data; with a build host, its test rule alone, as the filing hook reads it: filing_data.here). Each failed check prints the hook's refusal text,
which names the section, on stderr; exit 1 when one fails, and when the fence reader refuses the body (its text names
the line). The file is read by the hook's body_read: a path, or a link, that ends outside $TMPDIR (/tmp when it is not
set) and the repository (CONVEYOR_MAIN) is refused, as is a file in a folder below them that is another user's or
writable by another user, a file that is not a readable regular file or that is over BODY_MAX bytes: exit 2, and 2 for
a wrong argument too. Exit 0 when the body passes."""
import os
import sys

from .. import fences
from . import common, filing_actions, filing_cause, filing_data, filing_donewhen

USAGE = "usage: conveyor.sh foreman check-issue <body-file> [--kind fix|feat]"


def check(body, kind):
    """The refusal texts (each the hook's own, less its "Not run: ") of the body, as body_read read it, for the kind
    (fix, feat or ""), in order; one, the fence reader's, when it does not read the body, as the hook refuses it
    whole: its sections cannot be read."""
    try:
        text = common.unfenced(body)
    except fences.Unparsed as e:
        return [(common.UNFENCED_WHY % e).removeprefix("Not run: ")]
    out = []
    # A fix issue, by issue_no_cause's rule too: one with a `## What happens now` section, whatever --kind says.
    if filing_cause.issue_no_cause(text, kind == "fix"):
        out.append(filing_cause.NO_CAUSE)
    if filing_cause.issue_no_design(text):
        out.append(filing_cause.NO_DESIGN)
    if filing_cause.issue_no_benefit(text):
        out.append(filing_cause.NO_BENEFIT)
    ok, said, _ = filing_donewhen.issueform(body)
    if not ok:
        out.append(said)
    why = filing_actions.issue_no_actions(text)
    if why:
        out.append(why)
    why = filing_data.issue_no_data(text, filing_data.here(os.environ.get("CONVEYOR_MAIN", "")))
    if why:
        out.append(why)
    return [w.removeprefix("Not run: ") for w in out]


def die(why):
    print(f"foreman check-issue: {why}", file=sys.stderr)
    return 2


def main(argv):
    if not (len(argv) == 1 or (len(argv) == 3 and argv[1] == "--kind")):
        return die(USAGE)
    kind = argv[2] if len(argv) == 3 else ""
    if len(argv) == 3 and kind not in ("fix", "feat"):
        return die(f'the kind is fix or feat, not "{kind}"; {USAGE}')
    p = argv[0]
    if not p:
        return die(f"the body file is not named; {USAGE}")
    main_ = os.environ.get("CONVEYOR_MAIN", "")
    if not main_:
        return die("CONVEYOR_MAIN, the repository, is not set; run it as conveyor.sh foreman check-issue")
    try:
        body = filing_cause.body_read(p, main_)
    except filing_cause.Unread as e:
        return die(str(e))
    bad = check(body, kind)
    for why in bad:
        print(f"foreman check-issue: {p}: {why}", file=sys.stderr)
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

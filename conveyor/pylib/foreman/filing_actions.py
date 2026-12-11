# SPDX-License-Identifier: Apache-2.0
"""issue_no_actions: the mockup issue's Controls check, in the filing checks' verdict chain before the Data check
(filing_data), as in filing_cause.verdict for the filing hook, check_issue.check for `foreman check-issue` and
common_filing._bodies for an ask's bodies: `parts` and `planissues` too.

It applies to a body that, with its fenced code out, has a line that starts `Mockup lines:`. Such a body must have one
section `## Controls` with at least one bullet, each of the form `- "<label>": <text>` (<label> the control's visible
text; <text> what it sends or changes and what the user then sees, or `no action`); a bullet in any other form is
refused, not skipped (a `*`, `+` or numbered marker, or an indent, too). For each bullet whose text is not
`no action`, a bullet of the `## Done when` section must hold the exact `"<label>"`, case and all, and one of the words
clicks, presses, types, selects or submits outside the label.
It reads the sections by the filing checks' one reader, common.sections(), and the Done-when items as the card gets
them (filing_donewhen._dwbullets: the bullets at the least indent), and keeps no data. planissues --mockup reads a body's
Controls bullets by _controls() too (mockup_labels).
Run on its own with a body on stdin, it prints that body's refusal and exits 1, or exits 0 when it passes: heldcheck()
(commands/parts.sh) runs it so, as a plan filed by `conveyor.sh planissues` directly (plan preflight, plan file) is not
checked by _bodies."""
import re
import sys

from .. import fences
from . import common, filing_donewhen

NO_ACTIONS = ('Not run: this issue builds mockup lines, and has no "## Controls" section that says what each control '
              'does. Add "## Controls" with one bullet for each control: - "<label>": <what it sends or changes, and what '
              'the user then sees>, or - "<label>": no action. Then file it again.')
NO_OPERATE = ('Not run: the "## Controls" section names "<label>", and no "## Done when" bullet operates it. Add a bullet '
              'with "<label>" and one of clicks, presses, types, selects, submits, and the result the test checks. Then '
              'file it again.')
ITEM = re.compile(r"[ \t]*(?:[-*+]|[0-9]+[.)])(?:[ \t]|$)")  # a list item line of any marker or indent (filing_data too)
_ACTION = re.compile(r'-[ \t]+"([^"]+)":[ \t]+(.*[^ \t])[ \t]*')  # a Controls bullet: - "<label>": <text>
_OPERATE = re.compile(r"\b(?:clicks|presses|types|selects|submits)\b")


def mockup_lined(text):
    """Whether text (a body with its fenced code out) has a line that starts `Mockup lines:` (filing_data too)."""
    return any(ln.startswith("Mockup lines:") for ln in text.split("\n"))


def _controls(text):
    """The `- "<label>": <text>` matches of text's one `## Controls` section, in order; None when it has no such
    section, two, one with no bullet, or a bullet in another form."""
    acts = [ls for n, ls in common.sections(text) if n == "Controls"]
    if len(acts) != 1:
        return None
    items = [ln for ln in acts[0] if ITEM.match(ln)]
    got = [m for m in map(_ACTION.fullmatch, items) if m]
    return got if got and len(got) == len(items) else None


def issue_no_actions(text):
    """The refusal text of text (a body with its fenced code out, common.unfenced), NO_ACTIONS or NO_OPERATE with its
    label; None when it passes, or builds no mockup lines."""
    if not mockup_lined(text):
        return None
    got = _controls(text)
    if got is None:
        return NO_ACTIONS
    # The Done-when items the card gets, as DONEWHEN reads them: a nested bullet is not one.
    dw = filing_donewhen._dwbullets(text)
    for m in got:
        q = f'"{m.group(1)}"'
        if m.group(2) != "no action" and not any(q in b and _OPERATE.search(b.replace(q, " ")) for b in dw):
            return NO_OPERATE.replace("<label>", m.group(1))
    return None


def main(argv):
    if argv:
        print("usage: filing_actions < <body>", file=sys.stderr)
        return 2
    try:
        text = common.unfenced(sys.stdin.buffer.read().decode("utf-8", "surrogateescape"))
    except fences.Unparsed as e:
        print(f"the fence reader cannot read the body ({e})", file=sys.stderr)
        return 2
    why = issue_no_actions(text)
    if why:
        print(why)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

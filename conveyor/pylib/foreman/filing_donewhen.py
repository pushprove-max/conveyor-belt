# SPDX-License-Identifier: Apache-2.0
"""filing-donewhen.sh < <body>: the filing hook's Done-when check (issue_no_donewhen), in filing_cause.verdict
before the mockup Controls check (filing_actions).
Run alone, it checks the issue body on stdin: exit 0 when it passes, 1 with the refusal text on stdout when it does
not.

issue_no_donewhen refuses the issue's body as gh is given it (the body file, or testissue's body word) when issueform()
does not pass it. issueform() is the Python twin of gh_write's issueform (lib/issueform.sh), with the same refusal
texts. It reads the body with its fenced code out (common.unfenced) by the one section reader of the filing
checks, common.sections(): the body passes when a section it names `Done when` (any case), its heading at the start
of the line, has a line `- <text>` before its first `#` line of any level (a `###` too), as gh_write reads it. So
that the Done-when check of a card's reply (DONEWHEN, lib/donewhen.sh) reads the items the hook passed, it also reads
the body as DONEWHEN does (DWSECT in lib/issueform.sh, with jq's whitespace: _dwheads, _dwbullets), and refuses a body
with a second `# Done when` or `## Done when` line, or whose bullets DONEWHEN reads differently with the fences in. It
passes exactly the bodies gh_write's issueform passes (pylib/tests/foreman/test_filing_cause.py IssueformTwin)."""
import itertools
import re
import sys

from .. import fences
from . import common

# The texts of lib/issueform.sh, whose twins they are (pylib/tests/foreman/test_filing_cause.py checks they agree).
ISSUEFORM_WHY = ('Not run: each issue you file needs one "## Done when" section: the line "## Done when" at the start of '
                 'a line, then one bullet "- <a result a test can show>" for each item, with no heading or bullet in a '
                 'fenced code block among them. Add the section and file it again.')
ISSUEFORM_TWICE = ('Not run: this issue has more than one "Done when" heading, at lines <lines> of its body (a heading in '
                   'a fenced code block counts too when it is before the section or before one of its bullets). Keep one '
                   '"## Done when" section with all its bullets, take out each other "Done when" heading and file it '
                   'again.')
# jq's \s, which DWSECT reads by: Unicode White_Space (a no-break space too), not Python's \s, which also takes \x1c-\x1f.
_WS = "\t\n\v\f\r \x85\xa0  -     　"
_DWHEAD = re.compile(rf"#{{1,2}}[{_WS}]+Done when[{_WS}]*", re.IGNORECASE)  # DWSECT's dwhead, on a whole line
_DWEND = re.compile(rf"#{{1,2}}[{_WS}]")  # the line that ends DWSECT's sect
_DWBULLET = re.compile(rf"([{_WS}]*)[-*+][{_WS}]+([^{_WS}].*?)[{_WS}]*")  # dwbullets' capture, on a whole line
_BULLET = re.compile(r"[ \t]*-[ \t]+[^ \t]")  # a `- <text>` line, as gh_write's issueform reads one
_END = re.compile(r"[ \t]*#+(?:[ \t]|$)")  # the line that ends gh_write's issueform's section


def _dwheads(t):
    """DWSECT dwheads: the line numbers (from 1) of each Done-when heading line of t, fenced too."""
    return [i + 1 for i, ln in enumerate(t.split("\n")) if _DWHEAD.fullmatch(ln)]


def _dwbullets(t):
    """DWSECT dwbullets: the texts of the bullets at the least indent of t's first Done-when section, up to the next
    `#` or `##` line, fenced too; [] with none."""
    ls = t.split("\n")
    i = next((i for i, ln in enumerate(ls) if _DWHEAD.fullmatch(ln)), None)
    if i is None:
        return []
    sect = ls[i + 1:]
    sect = sect[:next((j for j, ln in enumerate(sect) if _DWEND.match(ln)), len(sect))]
    got = [m for m in map(_DWBULLET.fullmatch, sect) if m]
    least = min((len(m.group(1)) for m in got), default=0)
    return [m.group(2) for m in got if len(m.group(1)) == least]


def issueform(body):
    """(ok, the refusal text, ISSUEFORM_WHY) of body, as lib/issueform.sh issueform() prints and returns: the refusal
    is "" when it passes, ISSUEFORM_TWICE with the lines of each Done-when heading, the fence reader's UNFENCED_WHY,
    which names the line, or ISSUEFORM_WHY."""
    b = body.replace("\r\n", "\n").removesuffix("\r")
    try:
        u = common.unfenced(b)
    except fences.Unparsed as e:
        return False, common.UNFENCED_WHY % e, ISSUEFORM_WHY
    # The section, by the filing checks' one reader, as gh_write's issueform reads it: its heading at the start of the
    # line, and its lines up to the first `#` line of any level or indent (a `### Notes` too).
    has = any(n is not None and n.lower() == "done when" and h.startswith("##")
              and any(map(_BULLET.match, itertools.takewhile(lambda ln: not _END.match(ln), lines)))
              for n, h, lines in common.sections(u, heads=True))
    heads = _dwheads(b)
    twice = ISSUEFORM_TWICE.replace("<lines>", ", ".join(map(str, heads)))
    if len(heads) > 1 and len(_dwheads(u)) > 1:
        return False, twice, ISSUEFORM_WHY
    items = _dwbullets(u)
    if _dwbullets(b) != items:
        return False, twice if len(heads) > 1 else ISSUEFORM_WHY, ISSUEFORM_WHY
    if has:
        return True, "", ISSUEFORM_WHY
    return False, ISSUEFORM_WHY, ISSUEFORM_WHY


def issue_no_donewhen(body):
    """issueform's refusal text when body does not pass it (ISSUEFORM_TWICE names the lines of each Done-when heading,
    UNFENCED_WHY the line of a fence it cannot read, else ISSUEFORM_WHY); None when it does."""
    ok, why, _ = issueform(body)
    return None if ok else why


def main(argv):
    if argv:
        print("usage: filing-donewhen.sh < <body>", file=sys.stderr)
        return 2
    why = issue_no_donewhen(sys.stdin.buffer.read().decode("utf-8", "surrogateescape"))
    if why:
        print(why)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

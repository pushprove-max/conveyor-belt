# SPDX-License-Identifier: Apache-2.0
"""filing-exceptions.sh < <body>: issue_no_exceptions, the filing hook's check (filing_cause.verdict, after
issue_no_design) that a Done-when line which asks a doc or the brief for a flat rule comes with its exceptions. Run
alone, it checks the issue body on stdin: exit 0 when it passes, 1 with the refusal text on stdout when it does not
(or when the fence reader refuses it: common.UNFENCED_WHY, which names the line).

issue_no_exceptions refuses a body that, with its fenced code left out, has a line in its `## Done when` section with
a doc word (`docs/`, `README`, `.md`, `brief`, `guide`, `help text`, `say`, which `says` holds, read in any case, also
inside a longer word) and a flat word as a whole word in any case (`no`, `never`, `only`, `every`, `all`, `nothing`,
`none`, `always`), when its `## Design` section has no line `Exceptions: <text>` or `- Exceptions: <text>` (blanks
before it allowed: spaces, tabs, vertical tabs or form feeds; a `<text>` of Unicode whitespace alone, an em space too,
does not count). The sections are read by common.sections(), the section names in any case; a section runs up to
the next `#` or `##` heading at the start of a line, so a `###` subheading is in it, and so is an indented heading
(an example, as issueform and DONEWHEN read it: it neither starts nor ends a section). A line with a flat word and no
doc word ("no card starts") is a test of behaviour, and does not count; nor does an issue with no `## Done when`
section. NO_EXCEPTIONS then quotes the first such line, cut to 200 characters."""
import re
import sys

from .. import fences
from . import common

NO_EXCEPTIONS = ('Not run: a "## Done when" line asks the docs or the brief to state a flat rule (a rule with no, never, '
                 'only, every, all, nothing, none or always), and the "## Design" section has no "Exceptions:" line. Each '
                 'review then finds another case the rule does not cover. Add a line "Exceptions:" to the "## Design" '
                 'section that names each case the rule does not cover, or "Exceptions: none, checked in '
                 '<file:function>", and file the issue again. The line: "%s"')
DOC = re.compile(r"docs/|readme|\.md|brief|guide|help text|say")
FLAT = re.compile(r"(?:^|\W)(?:no|never|only|every|all|nothing|none|always)(?:\W|$)")
# Before `Exceptions:` a blank is a space, a tab, \v or \f alone. After it, the text must hold a character that is not
# Python's \s, Unicode whitespace: bash's [[:space:]] took an em space as a blank in a UTF-8 locale, so `Exceptions:`
# and an em space alone names no exception. \s also takes a no-break space and \x1c-\x1f, which glibc's [[:space:]]
# does not: after the colon that refuses more, never less.
EXCEPTIONS = re.compile(r"[ \t\v\f]*(?:-[ \t\v\f]+)?Exceptions:\s*\S")


def issue_no_exceptions(text):
    """The refusal text (NO_EXCEPTIONS) of text, a body with its fenced code taken out; None when it passes."""
    hit, ex = None, False
    secs = []
    for name, head, lines in common.sections(text, heads=True):
        # A heading starts its line, as issueform and DONEWHEN read it (filing_donewhen): an indented one is a line of
        # the section it is in, so it neither starts a Done-when section nor ends one.
        if secs and head is not None and not head.startswith("#"):
            secs[-1][1].extend([head, *lines])
        else:
            secs.append(((name or "").lower(), list(lines)))
    for sec, lines in secs:
        if sec == "done when" and hit is None:
            hit = next((ln.lstrip(" \t\v\f") for ln in lines if DOC.search(ln.lower()) and FLAT.search(ln.lower())), None)
        elif sec == "design":
            ex = ex or any(EXCEPTIONS.match(ln) for ln in lines)
    return NO_EXCEPTIONS % hit[:200] if hit is not None and not ex else None


def main(argv):
    if argv:
        print("usage: filing-exceptions.sh < <body>", file=sys.stderr)
        return 2
    body = sys.stdin.buffer.read().decode("utf-8", "surrogateescape")
    try:
        why = issue_no_exceptions(common.unfenced(body))
    except fences.Unparsed as e:
        why = common.UNFENCED_WHY % e
    if why:
        print(why)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

# SPDX-License-Identifier: Apache-2.0
"""The benefit hold of the pick (BENEFIT, lib/benefit.sh): benefitwait() of an issue is true when a line of its text,
outside a code fence, starts `Benefit:` or `Guards:` and a space and says `Not measured` or `No live case`, and the
issue has no benefitYes. Each function has the name of the jq function it stands for; each pattern is that jq's."""
import re
import sys

from ..fences import HELD, Unparsed, unfenced
from .jqv import test


def held(e):
    """Report the refusal e (Unparsed) on stderr in the line benefitunfenced() prints (HELD, pylib/fences.py)."""
    print(HELD % e, file=sys.stderr)


def marked(t):
    """benefitmarked() of lib/benefit.sh for one text: t, each line end made a \\n and its NULs taken out, as
    pylib/fences.py (the one reader of code fences, which lib/benefit.sh runs through unfenced()) marks it, \\u0001
    before each line in a block and \\u0002 before its opening fence. The text and the answer lose their last line
    breaks, as the shell's command substitutions take them. Raises Unparsed for a text the reader refuses."""
    t = "\n".join(re.split(r"\r?\n", t)).replace("\0", "").rstrip("\n")
    return unfenced(t + "\n", mark=True).rstrip("\n")


def benefitclaim(s):
    return test(s, "^(Benefit|Guards):[[:space:]]") and test(s, "not measured|no live case", "i")


def benefitclaims(t):
    return any(benefitclaim(y) for y in re.split(r"\r?\n", t))


def benefitwait(x):
    """benefitwait of the issue x: a claim in a text the fence reader refuses (HTML, a CR) counts wherever it is
    (benefitmarked() gives it no benefitmarked), and the refusal goes to stderr (held)."""
    b = x.get("body") or ""
    if not benefitclaims(b) or x.get("benefitYes") is True:
        return False
    try:
        return benefitclaims(marked(b))
    except Unparsed as e:
        held(e)
        return True

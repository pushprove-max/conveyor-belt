# SPDX-License-Identifier: Apache-2.0
"""The benefit hold of the pick (BENEFIT, lib/benefit.sh): benefitwait() of an issue is true when a line of its text,
outside a code fence, starts `Benefit:` or `Guards:` and a space and says `Not measured` or `No live case`, and the
issue has no benefitYes. Each function has the name of the jq function it stands for; each pattern is that jq's."""
import os
import re
import subprocess

from .facts import CODE
from .jqv import test

FILING = os.path.join(CODE, "foreman", "filing-cause.sh")


def marked(t):
    """benefitmarked() of lib/benefit.sh for one text: t, each line end made a \\n and its NULs taken out, as
    unfenced() (foreman/filing-cause.sh, the one reader of code fences) marks it, \\u0001 before each line in a block
    and \\u0002 before its opening fence. The text and the answer lose their last line breaks, as the shell's command
    substitutions take them. The text goes on stdin, never in the arguments, which any local account can read (ps):
    an issue body can be private."""
    t = "\n".join(re.split(r"\r?\n", t)).replace("\0", "")
    return subprocess.run(["bash", "-c", '. "$1" && unfenced 0 "" "$(cat)" 1', "_", FILING], input=t,
                          capture_output=True, text=True, check=True).stdout.rstrip("\n")


def benefithtml(t):
    """t holds HTML (a < before a letter, !, / or ?): GitHub reads no fence inside an HTML block or comment, and
    unfenced() does not know them, so the fences of t are not read (lib/benefit.sh)."""
    return test(t, "<[A-Za-z!/?]")


def benefitclaim(s):
    return test(s, "^(Benefit|Guards):[[:space:]]") and test(s, "not measured|no live case", "i")


def benefitclaims(t):
    return any(benefitclaim(y) for y in re.split(r"\r?\n", t))


def benefitwait(x):
    """benefitwait of the issue x: a claim in a text with HTML in it counts wherever it is (benefitmarked() gives it no
    benefitmarked)."""
    b = x.get("body") or ""
    return benefitclaims(b) and (benefithtml(b) or benefitclaims(marked(b))) and x.get("benefitYes") is not True

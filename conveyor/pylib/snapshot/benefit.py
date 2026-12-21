# SPDX-License-Identifier: Apache-2.0
"""benefitYes of the open issues (benefityes(), lib/benefit.sh, which openissues() runs when it asks GitHub itself):
whether the owner gave a yes to a held issue's benefit, by a comment, the label benefit-approved or a line the owner
added whole to a text no other account wrote such a line in. lib/benefit.sh says which shapes are read; each function here has the name of
the jq function it stands for."""
import functools
import re

from ..fences import Unparsed
from .benefitwait import benefitclaims, held, marked
from .jqv import sort_by, test

LABEL = "benefit-approved"


def lines(t):
    return re.split(r"\r?\n", t)


def benefitapproval(s):
    return len(s) <= 500 and test(s, "^Benefit approved:[[:space:]]+[^[:space:]]")


def benefitapproves(t):
    return any(benefitapproval(y) for y in lines(t))


@functools.cache
def marks(t):
    """$fe[t] of benefityes() (benefitfences(), lib/benefit.sh): the lines of t as marked() marks them (the one fence
    reader, pylib/fences.py), each marked \\x01 when the reader refuses t (Unparsed, which held() reports with its
    line): its fences are not read, so it gives no yes; or None when t has no approval line."""
    if not benefitapproves(t):
        return None
    try:
        return marked(t).split("\n")
    except Unparsed as e:
        held(e)
    return ["\x01" + y for y in "\n".join(lines(t)).replace("\0", "").rstrip("\n").split("\n")]


def fenced(t):
    """The approval lines of t outside a code fence; an owner's example of the line in a code fence is no yes."""
    return [y for y in marks(t) or [] if benefitapproval(y)]


def benefitadded(p, o):
    """The lines o puts in p when o only puts lines in, each an approval line or an empty line (in a code fence, \\x01,
    or not); else None."""
    i, new = 0, []
    for y in o:
        if i < len(p) and p[i] == y:
            i += 1
        elif y in ("", "\x01") or benefitapproval(y):
            new.append(y)
        else:
            return None
    return new if i == len(p) else None


def ascii_downcase(s):
    return "".join(c.lower() if "A" <= c <= "Z" else c for c in s)


def benefitlike(s):
    return not test(s, "^Benefit:[[:space:]]") and re.sub("[^a-z]", "", ascii_downcase(s)).startswith("benefit")


def ownadd(vs, who):
    for k, v in enumerate(vs):
        if v["by"] not in who:
            continue
        if k == 0:
            new = marks(v["text"]) or []
        elif marks(vs[k - 1]["text"]) is not None:
            new = benefitadded(marks(vs[k - 1]["text"]), marks(v["text"]) or [])
        else:
            new = benefitadded(lines(vs[k - 1]["text"]), lines(v["text"]))
        if any(benefitapproval(y) and all(y in fenced(w["text"]) for w in vs[k:]) for y in new or []):
            return True
    return False


def login(x):
    return x.get("login") if isinstance(x, dict) else None


def nodes(x):
    return (x.get("nodes") or []) if isinstance(x, dict) else []


def bycomment(i, who):
    return any(c.get("lastEditedAt") is None and login(c.get("author")) in who and fenced(c.get("body") or "") != []
               for c in nodes(i.get("comments")))


def bylabel(i, who):
    es = [e for e in nodes(i.get("timelineItems")) if (e.get("label") or {}).get("name") == LABEL]
    return bool(es) and es[-1].get("__typename") == "LabeledEvent" and login(es[-1].get("actor")) in who


def versions(i):
    ed = i.get("userContentEdits") or {}
    if ed.get("totalCount") == 0:
        return [{"by": login(i.get("author")), "text": i.get("body")}]
    return [{"by": login(e.get("editor")), "text": e.get("diff") if e.get("deletedAt") is None else None}
            for e in sort_by(ed.get("nodes") or [], lambda e: e.get("editedAt"))]


def bytext(i, who):
    ed = i.get("userContentEdits") or {}
    vs = versions(i)
    return (ed.get("totalCount") == len(ed.get("nodes") or []) and all(isinstance(v["text"], str) for v in vs)
            and vs[-1]["text"] == i.get("body") and vs[0]["by"] == login(i.get("author"))
            and all(v["by"] in who or not any(benefitlike(y) for y in lines(v["text"])) for v in vs) and ownadd(vs, who))


def yes(i, who, *, edit_history=True):
    """bycomment($who) or bylabel($who) or (edit_history and bytext($who)) of one issue of GitHub's answer."""
    return bycomment(i, who) or bylabel(i, who) or (edit_history and bytext(i, who))


def wanted(issues):
    """The numbers of the open issues with a claim in their listed text (benefitclaims, BENEFIT)."""
    return [i["number"] for i in issues if benefitclaims(i.get("body") or "")]


def query(ns):
    qs = "".join(f" i{n}: issue(number: {n}) {{ number body author {{ login }} userContentEdits(first: 100) {{ totalCount "
                 f"nodes {{ editedAt deletedAt diff editor {{ login }} }} }} comments(last: 100) {{ nodes {{ author {{ login }} body "
                 f"lastEditedAt }} }} timelineItems(itemTypes: [LABELED_EVENT, UNLABELED_EVENT], last: 100) {{ nodes {{ __typename"
                 f" ... on LabeledEvent {{ actor {{ login }} label {{ name }} }} ... on UnlabeledEvent {{ actor {{ login }} label {{ name }} }} }} }} }}"
                 for n in ns)
    return ("query($owner: String!, $repo: String!) { viewer { login }\n    repository(owner: $owner, name: $repo) "
            f"{{ owner {{ login }}{qs} }} }}")


def benefityes(issues, r, owners=None, *, edit_history=True):
    """The issues with benefitYes on each that GitHub's answer r (to query()) names; owners: the pack's owners list."""
    d = r.get("data") or {}
    who = [x for x in ((d.get("viewer") or {}).get("login"), ((d.get("repository") or {}).get("owner") or {}).get("login"),
                       *(owners if isinstance(owners, list) else [])) if isinstance(x, str)]
    got = [x for x in (d.get("repository") or {}).values() if isinstance(x, dict) and x.get("number") is not None]
    out = []
    for i in issues:
        g = next((x for x in got if x.get("number") == i.get("number")), None)
        out.append(i if g is None else {**i, "benefitYes": yes(g, who, edit_history=edit_history)})
    return out

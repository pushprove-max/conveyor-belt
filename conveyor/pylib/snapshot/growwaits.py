# SPDX-License-Identifier: Apache-2.0
"""The slices a grown change's filing closed, each with the slices filed in its place, as testpick() (lib/testaction.sh)
reads them into its follow-up chains ($rp, beside $fc): a card with no GitHub issue whose `Depends on:` names such a
closed slice waits on its parent and on those slices, so the snapshot's queue.cards shows the same wait (tcqueue(),
cards.py). Its jq defs: $gl (the grown lines' filed slices), $nh (a start line's handed items with to, and growto()),
sliceby and slicefiles (GROWSLICE, lib/splithelpers.sh), bodylines (BODYLINES, there: ownlines(), snapshot/upnext/) and openedby
(OPENEDBY, lib/paths.sh: openedby(), snapshot/upnext/)."""
import re

from ..rowsview import each, g, isnum
from .jqv import group_by, jin, sort_by, tostring, unique
from .upnext import openedby, ownlines

FILESHEAD = "## The files of that change this slice builds again"


def items(v):
    """`v // empty | arrays | .[] | objects`."""
    return [x for x in v if isinstance(x, dict)] if isinstance(v, list) else []


def files(x):
    """`.files // [] | arrays`: None when it is set and not a list (the jq gives nothing then)."""
    v = x.get("files")
    return [] if v is None or v is False else v if isinstance(v, list) else None


def sliceby(b, p):
    """sliceby($p): the card the first slice note of #p in lines b names, else None."""
    pat = re.compile(r"^\s*Follow-up of #" + re.escape(tostring(p)) + r": slice [0-9]+ of [0-9]+\. Conveyor card ([^ ]+) ")
    return next((m.group(1) for y in b if (m := pat.search(y))), None)


def slicefiles(b):
    """slicefiles: the files listed under FILESHEAD in lines b, else None."""
    if FILESHEAD not in b:
        return None
    ys = [y for y in b[b.index(FILESHEAD) + 1:] if y != ""]
    e = next((j for j, y in enumerate(ys) if not y.startswith("- ")), len(ys))
    return [re.sub(r"^\s+", "", y[2:]).removeprefix("`").removesuffix("`") for y in ys[:e]]


def grownlines(al):
    """$gl: of each grown line with a filed slice, {p: its issue, c: its card, s: [{p, n: the slice filed, f: its files}]}."""
    out = []
    for x in al:
        if x.get("step") != "grown":
            continue
        fl, s = g(x, "grown", "filed"), []
        sl = g(x, "grown", "slices")
        for k, v in enumerate(sl if isinstance(sl, list) else []):
            f = files(v) if isinstance(v, dict) else []
            n = fl[k] if isinstance(fl, list) and k < len(fl) else None
            if f is not None and isnum(n):
                s.append({"p": x.get("issue"), "n": n, "f": f})
        if s:
            out.append({"p": x.get("issue"), "c": x.get("card"), "s": s})
    return out


def growto(al, iss, ow):
    """growto($al; $iss; $ow) (GROWTO, lib/splithelpers.sh): for each handed item with no to, the open slices you opened that were
    filed in its place."""
    out = []
    for x in al:
        if x.get("step") != "start":
            continue
        p = x.get("issue")
        for h in items(x.get("handed")):
            hf = files(h)
            if "to" in h or hf is None or not isnum(h.get("n")):
                continue
            hf, k = [y for y in hf if isinstance(y, str)], h["n"]
            by = [y.get("card") for y in al if y.get("step") == "start" and y.get("issue") == p and isinstance(y.get("card"), str)
                  and any(r.get("n") == k and any(jin(z, hf) for z in (files(r) or [])) for r in items(y.get("replaces")))]
            for i in [i for i in each(iss) if isinstance(i, dict)]:
                if openedby(i, ow)["role"] != "you":
                    continue
                b = ownlines(i.get("body"))
                sf = slicefiles(b) or []
                if sliceby(b, p) in by and (sf == [] or any(jin(z, hf) for z in sf)) and isnum(i.get("number")):
                    out.append({"p": p, "w": k, "n": i["number"], "f": hf})
    return out


def handedto(al, iss, ow):
    """$nh: each handed item's to of a start line ({p, w: the item's n, n: a slice of to, f: its files}), then growto()."""
    out = []
    for x in al:
        if x.get("step") != "start":
            continue
        for h in items(x.get("handed")):
            hf = files(h)
            to = h.get("to")
            if hf is None or not isinstance(to, list):
                continue
            out += [{"p": x.get("issue"), "w": h.get("n"), "n": n, "f": hf} for n in to if isnum(n)]
    return out + growto(al, iss, ow)


def replaced(al, iss, ow):
    """$rp: for each slice (n) of an issue (p) a start line names as replaced, {issue: n, followups: [p and the slices
    filed in its place that take one of its files]}, from the last line that saw it open on; al the card lines, the
    live ones then the retried, iss the open issues (None when not read: no growto() slice), ow the pack's owners."""
    gl, nh, rs = grownlines(al), handedto(al, iss or [], ow), []
    for x in al:
        t = x.get("time")
        for r in items(x.get("replaces")):
            o = files(r)
            if o is not None:
                rs.append({"p": x.get("issue"), "n": r.get("n"), "c": x.get("card"), "t": "" if t is None or t is False else t,
                           "open": r.get("open"), "o": o})
    out = []
    for grp in group_by(sort_by(rs, lambda r: r["t"]), lambda r: [r["p"], r["n"]]):
        i = max((j for j, r in enumerate(grp) if r["open"] is True), default=0)
        by, o = grp[i], unique([z for r in grp[i:] for z in r["o"]])
        cs = [r["c"] for r in grp[i:]]
        gs = [s for y in gl if y["p"] == by["p"] and jin(y["c"], cs) for s in y["s"]]
        hs = [y for y in nh if y["p"] == by["p"] and y["w"] == by["n"]]
        out.append({"issue": by["n"], "followups": [by["p"]] + [y["n"] for y in gs + hs if any(jin(z, o) for z in y["f"])]})
    return out

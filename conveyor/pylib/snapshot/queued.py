# SPDX-License-Identifier: Apache-2.0
"""What the cards with no GitHub issue that wait to be picked depend on, as the snapshot (assemble.py) reads it
when there is no GitHub folder: queuedparents() (the `Depends on:` lines of the parent issue of each waiting review
follow-up: parentlines() and parentbodies(), lib/partwait.sh) and queuedfar() (the state of each issue of another
repository their lines name: farstates(), lib/issues.sh). tcqueue (cards.py) reads the two as cp and cf. A value of a
type the shell's jq cannot read stops that read, as it stops the shell's, and the read gives None."""
import os

from ..rowsview import JqError, alt, g, truth
from . import issues, records
from .cards import cardbaddeps, deplines, followup, tadone
from .facts import readjson
from .jqv import loads, tostring

# issuesask() (lib/partwait.sh): one GraphQL question of this repository's issues.
ASK = "query($owner: String!, $repo: String!) {{ repository(owner: $owner, name: $repo) {{{} }} }}"


def cardkey(x):
    """.card // "" as an object key; JqError when it is no string."""
    c = alt(g(x, "card"), "")
    if not isinstance(c, str):
        raise JqError("an object cannot be indexed with a card that is no string")
    return c


def parents(rec, lines, shuts):
    """The parent of each review follow-up of rec not held whose card has not landed, by number, each once."""
    landed = {x["card"] for x in records.loads(lines) if tadone(x, shuts) and isinstance(x.get("card"), str)}
    ps = []
    for x in rec:
        if truth(g(x, "held")) or cardkey(x) in landed or not followup(x):
            continue
        p = g(x, "parent")
        if isinstance(p, (int, float)) and not isinstance(p, bool) and p >= 1 and all(p != q for q in ps):
            ps.append(p)
    return sorted(ps)


def parentbodies(f, r, q):
    """r, the bodies so far ({"<n>": body}), with those GitHub gives for the question q; r when its answer cannot be
    read. A gh that fails still gives what it printed (an issue it cannot give is null beside the others)."""
    try:
        a = issues.gh(f, ["api", "graphql", "-F", "owner={owner}", "-F", "repo={repo}", "-f", "query=" + ASK.format(q)], timeout=30,
                      failed_out=True)
    except issues.GhFailed:
        a = ""
    try:
        rp = alt(g(loads(a) if a.strip() else None, "data", "repository"), {})
        if not isinstance(rp, dict):
            raise JqError("the repository is no object")
        got = {}
        for k, v in rp.items():
            b = g(v, "body")
            if isinstance(b, str):
                got[k.removeprefix("i")] = b
    except (ValueError, JqError):
        return r
    return {**r, **got}


def parentlines(f, rec, lines, shuts):
    """parentlines() with no open issues given: {"<parent>": its `Depends on:` lines joined, or None when its body
    cannot be read or has a line that is no list of #N nor one card id}, asked of GitHub 100 parents a question. The shell's lines
    on stderr that say why go nowhere (queuedparents() drops them)."""
    ps, r, qs = parents(rec, lines, shuts), {}, []
    for p in ps:
        qs.append(f" i{tostring(p)}: issue(number: {tostring(p)}) {{ body }}")
        if len(qs) == 100:
            r, qs = parentbodies(f, r, "".join(qs)), []
    if qs:
        r = parentbodies(f, r, "".join(qs))
    out = {}
    for p in ps:
        b = r.get(tostring(p))
        out[tostring(p)] = "\n".join(deplines(b)) if isinstance(b, str) and not cardbaddeps(b) else None
    return out


def queuedfar(f, rec, lines, cp):
    """queuedfar(): {"owner/repo#N": {open[, error]}} of each issue of another repository the `Depends on:` lines of a
    waiting card name, with a review follow-up's parent's lines (cp) as its own."""
    have = {x["card"] for x in records.loads(lines) if isinstance(x.get("card"), str)}
    bodies = []
    for x in rec:
        c = g(x, "card")
        if c is not None and (not isinstance(c, str) or c in have):
            if not isinstance(c, str):
                raise JqError("an object cannot be indexed with a card that is no string")
            continue
        b = alt(g(x, "body"), "")
        if not isinstance(b, str):
            raise JqError("a body that is no string cannot be added to a string")
        pl = alt(cp, {}).get(tostring(g(x, "parent"))) if followup(x) else None
        bodies.append({"body": b + "\n" + (pl if isinstance(pl, str) else "")})
    out = {}
    for x in issues.farstates(f, bodies):
        out.update(alt(x.get("far"), {}))
    return out


def far(f):
    """(cf, cp): queuedfar()'s and queuedparents()'s answers, read now as the snapshot reads them with no GitHub folder;
    None for each that cannot be read, and both None with no record of the cards (TACARDS) or an empty one."""
    p = os.path.join(f.st, "testactions", "cards.json")
    try:
        if os.path.getsize(p) == 0:
            return None, None
        (lines,) = records.ask(f.st, [("issue", ["cards", "0"])])
    except (OSError, ValueError, LookupError):
        return None, None
    v = readjson(p)
    rec = v.get("cards") if isinstance(v, dict) else None
    if not isinstance(rec, list):
        return None, None
    try:
        cp = parentlines(f, rec, lines, [f.shut, f.ownshut, f.engshut])
    except JqError:
        cp = None
    try:
        return queuedfar(f, rec, lines, cp), cp
    except JqError:
        return None, cp

# SPDX-License-Identifier: Apache-2.0
"""benefitYes of the open issues (benefityes(), lib/benefit.sh, which openissues() runs when it asks GitHub itself):
whether a line starting `Benefit approved:` was put in an issue's text by the account gh is signed in as or by the
repository's owner. lib/benefit.sh says how each version of the text is read (step), how a line is compared (norm),
which word is a typo fix of another (one, two, joined, fits, near) and how the groups of the owner's lines are kept
(align, drop, yeses); each function here has the name of the jq function it stands for."""
import re

from .jqv import jcmp, key

APPROVED = "Benefit approved:"


def lines(t):
    return re.split(r"\r?\n", t)


def approvals(t):
    return [y for y in lines(t) if y.startswith(APPROVED)]


def norm(s):
    return re.sub("[^a-z0-9]", "", s.lower() if s.isascii() else "".join(c.lower() if "A" <= c <= "Z" else c for c in s))


def tally(xs):
    out = {}
    for x in sorted(xs, key=key):
        out[x] = out.get(x, 0) + 1
    return out


def pos(n):
    return max(0, n)


def words(s):
    return re.findall("[a-z0-9]+", "".join(c.lower() if "A" <= c <= "Z" else c for c in s))


def forms(t, k):
    """The words of each line of t whose norm is k, unique, in jq's order."""
    out = []
    for w in sorted((words(y) for y in lines(t) if norm(y) == k), key=key):
        if not out or jcmp(out[-1], w):
            out.append(w)
    return out


def _at(a, i):
    return a[i] if 0 <= i < len(a) else None


def one(s, t):
    """One letter or digit added, taken out or changed, or two next to each other swapped (or none)."""
    if len(s) < len(t):
        s, t = t, s
    p = next((i for i in range(len(t)) if s[i] != t[i]), len(t))
    if len(s) == len(t):
        return s[p + 1:] == t[p + 1:] or (_at(s, p) == _at(t, p + 1) and _at(s, p + 1) == _at(t, p) and s[p + 2:] == t[p + 2:])
    return len(s) == len(t) + 1 and s[p + 1:] == t[p:]


def digits(s):
    return sum(1 for c in s if "0" <= c <= "9")


def squeeze(s):
    return [c for i, c in enumerate(s) if i == 0 or c != s[i - 1]]


def sub(w, p):
    """p is w with letters (no digit) taken out, each kept word keeping more than it loses or losing doubled letters."""
    if len(w) < len(p) or digits(w) != digits(p):
        return False
    if not (len(p) > len(w) - len(p) or squeeze(w) == squeeze(p)):
        return False
    first = w.find(p[:1]) if p[:1] and p[:1] in w else 0
    if not all(_at(w, i) == _at(w, i + 1) or (i > 0 and w[i] == w[i - 1]) for i in range(first)):
        return False
    k = 0
    for c in w:
        if k < len(p) and p[k] == c:
            k += 1
    return k == len(p)


def two(s, t):
    if len(s) < len(t):
        s, t = t, s
    return len(s) == len(t) + 2 and sub(s, t)


def two3(p, q, t):
    if len(p + q) != len(t) + 2:
        return two(p + q, t)
    return any(sub(p, t[:k]) and sub(q, t[k:]) for k in range(max(1, len(p) - 2), min(len(p), len(t) - 1) + 1))


def joined(p, q, t):
    return ((len(p + q) <= len(t) or all(not (x == t or (len(x) > len(t) and (one(x, t) or two(x, t)))) for x in (p, q)))
            and (one(p + q, t) or two3(p, q, t)) and not (p == t or q == t))


def fits(a, b):
    m = []
    for i in range(len(a) + 1):
        row = []
        for j in range(len(b) + 1):
            row.append((i == 0 and j == 0)
                       or (i > 0 and j > 0 and m[i - 1][j - 1] and (one(a[i - 1], b[j - 1]) or two(a[i - 1], b[j - 1])))
                       or (i > 1 and j > 0 and m[i - 2][j - 1] and joined(a[i - 2], a[i - 1], b[j - 1]))
                       or (i > 0 and j > 1 and m[i - 1][j - 2] and joined(b[j - 2], b[j - 1], a[i - 1])))
        m.append(row)
    return m[-1][-1]


def near(x, y):
    return any(fits(p, q) for p in x for q in y)


def matched(adj):
    """The most pairs of a left item and a right one it names, each item in one pair at most."""
    m = {}

    def aug(i, seen):
        for r in adj[i]:
            if r in seen:
                continue
            seen.add(r)
            if r not in m or aug(m[r], seen):
                m[r] = i
                return True
        return False

    return sum(1 for i in range(len(adj)) if aug(i, set()))


def yeses(g):
    ks = [s for s, c in g["k"].items() for _ in range(c)]
    return len(ks) - matched([g["e"].get(s) or [] for s in ks])


def mine(gs, n):
    return sum(pos(g["k"].get(n, 0) - len(g["e"].get(n) or [])) for g in gs)


def align(p, q):
    """Each line of p by the place of the line of q it is kept as (None for one taken out): their common start and
    end, and the longest common run of lines between; then the places of q from and before which a kept line is in
    that run (a line kept at a place before the first or from the second is in the common start or end)."""
    lp, lq = len(p), len(q)
    mn = min(lp, lq)
    b = next((i for i in range(mn) if p[i] != q[i]), mn)
    s = next((i for i in range(mn - b) if p[lp - 1 - i] != q[lq - 1 - i]), mn - b)
    x, y = p[b:lp - s], q[b:lq - s]
    n, w = len(x), len(y)
    t = [[0] * (w + 1)]
    for i in range(n - 1, -1, -1):
        nx, row = t[-1], [0]
        for j in range(w - 1, -1, -1):
            row.append(nx[j + 1] + 1 if x[i] == y[j] else max(nx[j], row[-1]))
        t.append(row[::-1])
    i = j = 0
    m = {}
    while not (i >= n or j >= w):
        if x[i] == y[j]:
            m[i] = j
            i, j = i + 1, j + 1
        elif t[n - i - 1][j] >= t[n - i][j + 1]:
            i += 1
        else:
            j += 1
    return [k if k < b else k - lp + lq if k >= lp - s else (m[k - b] + b if (k - b) in m else None) for k in range(lp)], b, lq - s


def lcsn(x, y):
    """The length of the longest common run of lines of x and y."""
    r = [0] * (len(y) + 1)
    for c in x:
        n = [0]
        for j in range(len(y)):
            n.append(r[j] + 1 if c == y[j] else max(r[j + 1], n[-1]))
        r = n
    return r[-1]


def sure(pv, nv, m, lo, hi):
    """The places of nv of approval lines kept for sure: in the common start or end (before lo or from hi) and kept by
    each longest pairing of the lines, so no same line beside it or copy taken out can take its place."""
    n = sum(1 for j in m if j is not None)
    return {m[i] for i in range(len(pv)) if m[i] is not None and (m[i] < lo or m[i] >= hi) and pv[i].startswith(APPROVED)
            and lcsn(pv[:i] + pv[i + 1:], nv) < n}


def _copy(g):
    return {"k": dict(g["k"]), "e": {k: list(v) for k, v in g["e"].items()}, "c": g["c"],
            "p": {k: list(v) for k, v in g.get("p", {}).items()}}


def _score(gs, k, i):
    h = _copy(gs[i])
    h["k"][k] = h["k"][k] - 1
    return [yeses(h) - gs[i]["c"], i]


def _less(gs, k, d):
    """Take d of key k's open places out, each from the group whose count of yeses drops least."""
    for _ in range(d):
        cand = [i for i in range(len(gs)) if None in gs[i]["p"].get(k, [])]
        i = min(cand, key=lambda i: key(_score(gs, k, i)))
        gs[i]["p"][k].remove(None)
        gs[i]["k"][k] -= 1
        gs[i]["c"] = yeses(gs[i])


def _fill(gs, k, f):
    """Key k's open places, in order, get f's lines in order."""
    u = 0
    for g in gs:
        v = g["p"].get(k, [])
        for z in range(len(v)):
            if v[z] is None:
                v[z] = _at(f, u)
                u += 1


def _dropkey(gs, k, xs, un, ok):
    """A copy kept for sure (a place in ok, from sure()) cannot be the copy taken out."""
    al = [i for g in gs for i in g["p"].get(k, [])]
    r = xs.get(k, 0) - len(un.get(k) or [])
    if r > sum(1 for i in al if i is None):
        f = sorted((un.get(k) or []) + [i for i in al if i is not None and i not in ok])
        for g in gs:
            if k in g["p"]:
                g["p"][k] = [None if i is not None and i not in ok else i for i in g["p"][k]]
    else:
        f = un.get(k) or []
    _less(gs, k, min(sum(1 for g in gs for i in g["p"].get(k, []) if i is None), r))
    _fill(gs, k, f)


def drop(gs, m, xs, un, ok):
    gs = [_copy(g) for g in gs]
    for g in gs:
        g["p"] = {k: [_at(m, i) if isinstance(i, int) else None for i in v] for k, v in g["p"].items()}
    for k in sorted({k for g in gs for k in g["p"]}):
        _dropkey(gs, k, xs, un, ok)
    out = []
    for g in gs:
        g["p"] = {k: [i for i in v if isinstance(i, int)] for k, v in g["p"].items()}
        g["k"] = {k: len(v) for k, v in g["p"].items()}
        g["c"] = yeses(g)
        if g["c"] > 0:
            g["p"] = {k: v for k, v in g["p"].items() if v}
            g["k"] = {k: v for k, v in g["k"].items() if v > 0}
            out.append(g)
    return out


def step(st, x, who):
    t = x["text"]
    a, l = tally(norm(y) for y in approvals(t)), tally(norm(y) for y in lines(t))
    if x["by"] not in who:
        return {"a": a, "l": l, "t": t, "g": []}
    pa, pl, pg, pt = st["a"], st["l"], st["g"], st["t"]
    gone = [n for n, v in pl.items() for _ in range(pos(min(v - l.get(n, 0), v - mine(pg, n))))]
    added = [n for n, v in a.items() for _ in range(pos(min(v - pa.get(n, 0), l.get(n, 0) - pl.get(n, 0))))]
    gw = [forms(pt, k) for k in gone]
    ng = {"k": tally(added), "e": {s: [i for i in range(len(gw)) if near(gw[i], forms(t, s))] for s in sorted(set(added))}, "p": {}}
    ng["c"] = yeses(ng)
    pv, nv = lines(pt), lines(t)
    m, lo, hi = align(pv, nv)
    xs = tally(norm(pv[i]) for i in range(len(pv)) if m[i] is None and pv[i].startswith(APPROVED))
    hit = {j for j in m if j is not None}
    un = {}
    for i in range(len(nv)):
        if i not in hit and nv[i].startswith(APPROVED):
            un.setdefault(norm(nv[i]), []).append(i)
    un = dict(sorted(un.items()))
    kg = drop(pg, m, xs, un, sure(pv, nv, m, lo, hi) if xs else set())
    used = {i for g in kg for v in g["p"].values() for i in v}
    ng["p"] = {s: [i for i in un.get(s, []) if i not in used][:c] for s, c in ng["k"].items()}
    return {"a": a, "l": l, "t": t, "g": kg + ([ng] if ng["c"] > 0 else [])}


def yes(i, who):
    """yes($who) of one issue of GitHub's answer."""
    ed = i.get("userContentEdits") or {}
    author = (i.get("author") or {}).get("login")
    if ed.get("totalCount") == 0:
        vs = [{"by": author, "text": i.get("body")}]
    else:
        vs = [{"by": (e.get("editor") or {}).get("login"), "text": e.get("diff") if e.get("deletedAt") is None else None}
              for e in sorted(ed.get("nodes") or [], key=lambda e: key(e.get("editedAt")))]
    if not (ed.get("totalCount") == len(ed.get("nodes") or []) and all(isinstance(v["text"], str) for v in vs)
            and vs[-1]["text"] == i.get("body") and vs[0]["by"] == author):
        return False
    st = {"a": {}, "l": {}, "t": "", "g": []}
    for v in vs:
        st = step(st, v, who)
    return st["g"] != []


def wanted(issues):
    """The numbers of the open issues whose text has a `Benefit approved:` line."""
    return [i["number"] for i in issues if approvals(i.get("body") or "")]


def query(ns):
    qs = "".join(f" i{n}: issue(number: {n}) {{ number body author {{ login }} userContentEdits(first: 100) {{ totalCount "
                 f"nodes {{ editedAt deletedAt diff editor {{ login }} }} }} }}" for n in ns)
    return ("query($owner: String!, $repo: String!) { viewer { login }\n    repository(owner: $owner, name: $repo) "
            f"{{ owner {{ login }}{qs} }} }}")


def benefityes(issues, r):
    """The issues with benefitYes on each that GitHub's answer r (to query()) names."""
    d = r.get("data") or {}
    who = [x for x in ((d.get("viewer") or {}).get("login"), ((d.get("repository") or {}).get("owner") or {}).get("login"))
           if isinstance(x, str)]
    got = [x for x in (d.get("repository") or {}).values() if isinstance(x, dict) and x.get("number") is not None]
    out = []
    for i in issues:
        g = next((x for x in got if x.get("number") == i.get("number")), None)
        out.append(i if g is None else {**i, "benefitYes": yes(g, who)})
    return out

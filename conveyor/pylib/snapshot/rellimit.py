# SPDX-License-Identifier: Apache-2.0
"""The release limit as a dry pick reads it (rellimit() with DRYPICK, lib/pick.sh; relfixtexts(), RELFIXJQ,
lib/relfix.sh): None while it is off, else the issues and the cards the pick may take ({issues, cards}). A dry pick
writes nothing: no fix list is read anew, no record of a dead run is ended, and no line goes to RELLIMITF."""
import fcntl
import hashlib
import os
import re
import subprocess
import sys

from . import procs, records
from .cards import carddeps, cardkind
from .facts import PackError, readjson, readtext
from .jqv import isnum, loads, sort_by, unique
from .upnext import openedby

NONE = {"issues": [], "cards": []}


def runs(pid):
    """A live run of the engine: pid runs, and its command names conveyor.sh."""
    if not (isinstance(pid, str) and re.fullmatch("[1-9][0-9]*", pid)):
        return False
    try:
        os.kill(int(pid), 0)
    except OSError:
        return False
    try:
        with open(f"/proc/{pid}/cmdline", "rb") as fh:
            return b"conveyor.sh" in fh.read()
    except OSError:
        r = procs._ps(["-o", "args=", "-p", pid])
        return bool(r and "conveyor.sh" in r)


def held(f):
    """relheld(): a release run holds the release hold."""
    p = os.path.join(f.st, "release.hold")
    try:
        with open(p, "a") as h:
            fcntl.flock(h, fcntl.LOCK_SH | fcntl.LOCK_NB)
    except BlockingIOError:
        return True
    except OSError:
        return False
    return False


def pauselift(ctl, r):
    """Whether an owner pause (mode pause, no sign-in hold) is lifted for r's fix cards, as pauselift()
    (lib/relfix.sh) checks the control record and the release run."""
    return (isinstance(ctl, dict) and ctl.get("mode") == "pause" and ctl.get("signin") is None
            and isinstance(r, dict)
            and (r.get("state") == "failed" or (r.get("step") == "release" and r.get("state") == "refused"))
            and isinstance(r.get("ended"), str) and r.get("restarted") is None and r.get("waitStopped") is None)


def kind(r, lifted=False):
    if r.get("ended") is None or r.get("coverage") == "running":
        return "run"
    if r.get("state") in ("failed", "waiting") and r.get("restarted") is None and r.get("waitStopped") is None:
        return "red"
    if lifted and r.get("step") == "release" and r.get("state") == "refused":
        return "refused"
    return "off"


def fixtexts(f, issues, ctl):
    """relfixtexts(): the issues with a release yes, each body as it was approved; one changed since, or opened by
    another, left out."""
    rel = ctl.get("released") if isinstance(ctl, dict) and isinstance(ctl.get("released"), dict) else {}
    out = {}
    for x in issues:
        r = rel.get(str(x.get("number")))
        if r is None:
            continue
        s = r.get("sum") if isinstance(r, dict) else None
        n = str(x.get("number"))
        if s:
            if hashlib.sha256((x.get("body") or "").encode("utf-8")).hexdigest() == s:
                continue
            t = readtext(os.path.join(f.st, "released-bodies", f"{n}.md"))
            out[n] = t if t is not None and hashlib.sha256(t.encode("utf-8")).hexdigest() == s else None
            continue
        who = {"authorAssociation": x.get("authorAssociation"), "author": x.get("author")} if isinstance(x.get("authorAssociation"), str) else ask(f, n)
        if who is None:
            raise OSError(f"who opened #{n} cannot be read (gh api graphql), so its release cannot be checked")
        if openedby(who, f.get("owners") or [])["role"] != "you":
            out[n] = None
    res = []
    for x in issues:
        k = str(x.get("number"))
        if k not in out:
            res.append(x)
        elif out[k] is not None:
            res.append({**x, "body": out[k]})
    return res


def ask(f, n):
    q = f"query {{ repository(owner: \"{f.o.get('owner', '')}\", name: \"{f.repo}\") {{ issue(number: {n}) {{ authorAssociation author {{ login }} }} }} }}"
    try:
        r = subprocess.run(["gh", "api", "graphql", "-f", f"query={q}"], capture_output=True, text=True, timeout=60, cwd=f.main,
                           stdin=subprocess.DEVNULL, check=False)
        v = loads(r.stdout) if r.returncode == 0 else None
    except (OSError, subprocess.TimeoutExpired, ValueError):
        return None
    i = (((v or {}).get("data") or {}).get("repository") or {}).get("issue") if isinstance(v, dict) else None
    return {"authorAssociation": i.get("authorAssociation"), "author": i.get("author")} if isinstance(i, dict) else None


def relfixre(v):
    return r"(^|\n)[ \t]*Release fix:[ \t]*" + str(v).replace(".", r"\.") + r"[ \t]*\r?(\n|$)"


def fixlist(ys, v, s, n, lines, ta, prev):
    """relfixlist($v; $s; $n; $c; $t; $p): the release's fix issues and Tests page cards, each with its state."""
    cutoff = s or ""
    ld = [c.get("issue") for c in lines if c.get("step") == "landed"]
    ld_after = [c.get("issue") for c in lines if c.get("step") == "landed" and (c.get("time") or "") > cutoff]
    cl_after = [c.get("issue") for c in lines if c.get("step") == "closed" and (c.get("time") or "") > cutoff]
    prev_issues = {x.get("issue") for x in prev if isinstance(x, dict) and isnum(x.get("issue"))}
    prev_cards = {x.get("card") for x in prev if isinstance(x, dict) and x.get("issue") is None and isinstance(x.get("card"), str)}
    rx = re.compile(relfixre(v))
    filed = [t.get("filed") for t in ta if isnum(t.get("filed"))]
    a = []
    for x in ys:
        num = x.get("number")
        if not (rx.search(x.get("body") or "") and num not in filed):
            continue
        st = "landed" if num in ld else "open" if x.get("state") == "OPEN" else "closed"
        if st == "open" or (x.get("createdAt") or "") > cutoff \
                or (st == "landed" and num in ld_after) \
                or (st == "closed" and (num in cl_after or num in prev_issues)):
            a.append({"issue": num, "state": st})
    a = sort_by(a, lambda o: o["issue"])
    b = []
    for t in ta:
        if not (t.get("id") == n if n != "" else rx.search(t.get("body") or "")):
            continue
        ids = [y for y in [t.get("id"), t.get("card"), *(t.get("was") or [])] if y is not None]
        now = t.get("card") or t.get("id")
        st = "landed" if any(c.get("step") == "landed" and c.get("card") in ids for c in lines) else \
            "closed" if any(c.get("step") == "closed" and c.get("card") == now for c in lines) else "open"
        if n != "" or st == "open" or (t.get("time") or "") > cutoff \
                or (st == "landed" and any(c.get("step") == "landed" and c.get("card") in ids and (c.get("time") or "") > cutoff for c in lines)) \
                or (st == "closed" and (any(c.get("step") == "closed" and c.get("card") == now and (c.get("time") or "") > cutoff for c in lines) or t.get("id") in prev_cards)):
            b.append({"issue": None, "card": t.get("id"), "ids": ids, "state": st})
    return a + sort_by(b, lambda o: o["card"])


def grow(s, lines, issues, ta, fu):
    fc = [c for c in lines if c.get("followups")]
    while True:
        i = unique(s["issues"] + [y for c in fc if c.get("issue") in s["issues"] or c.get("card") in s["cards"] for y in c["followups"] if isnum(y)]
                   + [p.get("number") for x in issues if x.get("number") in s["issues"] for p in x.get("parts") or [] if isnum(p.get("number"))]
                   + [x.get("number") for x in issues if isnum(x.get("umbrella")) and x["umbrella"] in s["issues"]])
        c = list(s["cards"])
        for t in ta:
            ids = [y for y in [t.get("id"), t.get("card"), *(t.get("was") or [])] if isinstance(y, str)]
            deps = carddeps(t.get("body"))
            if any(y in s["cards"] for y in ids) or t.get("parent") in i \
                    or (fu in (t.get("labels") or []) and any(m in s["cards"] for m in deps)):
                c += ids
        n = {"issues": i, "cards": unique(c)}
        if n == s:
            return n
        s = n


def _openfu(g, issues, lines, ta, hd):
    """Whether grown set g has an open, unheld, non-ended review follow-up issue or TACARDS card."""
    endedc = {c.get("card") for c in lines
              if c.get("step") in ("landed", "closed", "blocked") and isinstance(c.get("card"), str)}
    curc, seen = {}, {}
    for c in lines:
        n, cid = c.get("issue"), c.get("card")
        if isnum(n) and isinstance(cid, str) and cid != "" and c.get("step") not in ("push", "pushed", "issue", "bugproof"):
            s = seen.setdefault(n, set())
            if cid not in s:
                s.add(cid)
                curc[n] = cid
    if any(isnum(x.get("number")) and x["number"] in g["issues"] and x["number"] not in hd
           and (curc.get(x["number"]) is None or curc[x["number"]] not in endedc) for x in issues):
        return True
    for t in ta:
        if t.get("held"):
            continue
        ids = [y for y in [t.get("id"), t.get("card"), *(t.get("was") or [])] if isinstance(y, str)]
        cur = next((y for y in (t.get("card"), t.get("id")) if isinstance(y, str) and y != ""), None)
        if any(y in g["cards"] for y in ids) and cur is not None and cur not in endedc:
            return True
    return False


def fixes(f, r, issues, lines, ta, ctl):
    """The red release's set: the fixes to take, "wait", or None."""
    hd = records.adoptnow(f, ctl, issues, sys.stderr).get("held") or []
    ys = fixtexts(f, issues, ctl)
    opn = [x.get("number") for x in issues]
    tids = [y for t in ta for y in [t.get("id"), t.get("card"), *(t.get("was") or [])] if isinstance(y, str)]
    own = r.get("fixesOwn") or []
    if not (isinstance(own, list) and all(isnum(x) for x in own)):
        raise ValueError("its fixesOwn is not a list of issue numbers")
    old = [x for x in (r.get("fixes") if isinstance(r.get("fixes"), list) else [])
           if (x.get("issue") not in opn if isnum(x.get("issue")) else not any(y in tids for y in [x.get("card"), *(x.get("ids") or [])] if isinstance(y, str)))]
    n = (r.get("notes") or {}).get("card") or ""
    prev = r.get("fixes") if isinstance(r.get("fixes"), list) else []
    now = fixlist([] if n != "" else [{**x, "state": "OPEN"} for x in ys], r.get("version"), r.get("since") or r.get("ended"), n, lines, ta, prev)
    al = old + now

    def seed():
        return grow({"issues": unique([x["issue"] for x in al if isnum(x.get("issue"))]),
                     "cards": unique([y for x in al for y in [x.get("card"), *(x.get("ids") or [])] if isinstance(y, str)])},
                    lines, issues, ta, f.text("labels.followup"))
    if any(x["state"] == "open" and x["issue"] not in hd for x in now):
        return seed()
    if any(x.get("issue") is None or (x["issue"] not in hd and (x["issue"] in own or any(c.get("issue") == x["issue"] for c in lines)))
           for x in al):
        g = seed()
        return g if _openfu(g, issues, lines, ta, hd) else "wait"
    return None


def pausefixes(f, r, issues, lines, ta, ctl):
    """pausefixes() (lib/relfix.sh): open, unheld, kind-release fix issues and cards of r's version."""
    fu = f.text("labels.followup")
    hd = records.adoptnow(f, ctl, issues, sys.stderr).get("held") or []
    ys = fixtexts(f, issues, ctl)
    iss = [{**x, "state": "OPEN"} for x in ys
           if not x.get("held") and cardkind(x, fu) == "release" and x.get("number") not in hd]
    tc = [t for t in ta if not t.get("held") and cardkind(t, fu) == "release"]
    fl = [x for x in fixlist(iss, r.get("version"), r.get("since") or r.get("ended"), "", lines, tc, [])
          if x.get("state") == "open"]
    return {"issues": unique([x["issue"] for x in fl if isnum(x.get("issue"))]),
            "cards": unique([y for x in fl for y in (x.get("ids") or []) if isinstance(y, str)])}


def rellimit(f, issues, ctl, cards, ended):
    """rellimit(): the release limit's set, None while it is off. cards: the card lines (text), ended: the ended list's."""
    r = readjson(os.path.join(f.cards, "release", "run.json"))
    if not isinstance(r, dict):
        return None
    c = ctl if isinstance(ctl, dict) else {}
    k = kind(r, pauselift(c, r))
    if k == "run" and not runs(str(r.get("pid") or "")):
        k = "off"
    if k in ("off", "refused") and os.path.exists(os.path.join(f.st, "release.hold")) and held(f):
        k = "held"
    if k in ("red", "refused"):
        lines = [o for o in (records.loads((ended or "").split("\n") + cards)) if isinstance(o, dict)]
        tv = readjson(os.path.join(f.st, "testactions", "cards.json"))
        ta = [t for t in (tv.get("cards") if isinstance(tv, dict) and isinstance(tv.get("cards"), list) else []) if isinstance(t, dict)]
        try:
            if k == "refused":
                s = pausefixes(f, r, issues, lines, ta, c)
                return s if s["issues"] or s["cards"] else None
            s = fixes(f, r, issues, lines, ta, c)
        except (OSError, ValueError, PackError):
            return None
        k = "wait" if s == "wait" else "fix" if s else k
        return s if k == "fix" else NONE if k == "wait" else None
    return NONE if k in ("run", "held") else None

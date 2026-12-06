# SPDX-License-Identifier: Apache-2.0
"""What needs the owner, as the snapshot's last jq gives it (needsYou, lib/snapshot.sh snapshot()), and the groups of
the rule Pick settings that had trial cards ($pg). The comments there say what each item means."""
import re

from .cards import needs
from .heals import LINE
from .jqv import (
    JqError,
    alt,
    capture,
    each,
    fromdate,
    g,
    group_by,
    isnum,
    jcmp,
    ltrimstr,
    r4,
    sort_by,
    sub,
    test,
    tonumber,
    tostring,
    truth,
)
from .livefiles import steplog
from .metrics import landed
from .snapdefs import dollars, seatsof, usd
from .snapopen import onbelt, queued, shutcard
from .track import reviews


def pickcard(s, c):
    rs = alt(s.runsOf.get(c.get("card")), [c])
    ps = [g(r, "x", "pick") for r in rs if isinstance(g(r, "x", "pick"), dict)]
    if not any(p.get("by") == "auto" for p in ps):
        return None
    tp = [p for p in ps if p.get("trial") is True or p.get("promoted") is True]
    chc = tp[-1].get("choice") if tp else None
    cm = [g(chc, "model"), g(chc, "effort")]

    def other(r):
        p = g(r, "x", "pick")
        return isinstance(p, dict) and (p.get("trial") is True or p.get("promoted") is True) and [g(p, "choice", "model"), g(p, "choice", "effort")] != cm

    st = [{**x, "usd": None} if x.get("estimate") is not None else x for r in rs if not other(r) for x in each(r.get("steps"))]
    return {"group": ps[-1].get("group"), "trial": any(p.get("trial") is True for p in ps), "promoted": ps[-1].get("promoted") is True,
            "by": ps[-1].get("by"), "challenger": chc, "landed": landed(c), "ended": c.get("result") != "" and not truth(g(c, "x", "retried")),
            "end": g(c, "x", "endAt"), "usd": usd(st)}


def side(xs):
    us = [x["usd"] for x in xs]
    u = None if any(v is None for v in us) else r4(sum(us) if us else 0)
    n = sum(1 for x in xs if x["landed"])
    return {"cards": len(xs), "landed": n, "ended": sum(1 for x in xs if x["ended"]), "usd": u,
            "perLanded": r4(u / n) if n > 0 and u is not None else None}


def same(a, b):
    return [g(a, "model"), g(a, "effort")] == [g(b, "model"), g(b, "effort")]


def pickgroup(s, grp):
    gn = grp[0]["group"]
    d = g(alt(g(alt(s.ctl, {}), "picks"), {}), alt(gn, ""))
    ch = alt(g(d, "challenger"), next((x["challenger"] for x in grp if isinstance(x["challenger"], dict)), None))
    grp = [x for x in grp if not x["trial"] or g(d, "challenger") is None or same(x["challenger"], ch)]
    since = sort_by([x for x in grp if x["trial"] and x["ended"] and (d is None or jcmp(x["end"], d.get("at")) > 0)], lambda x: x["end"])
    rest = [x for x in grp if not x["trial"]]
    pc = d["promoted"] if g(d, "promoted") is not None else ch if g(d, "decision") == "promote" else None
    r = {"group": gn, "model": g(ch, "model"), "effort": g(ch, "effort"), "decision": alt(g(d, "decision"), None), "decidedAt": alt(g(d, "at"), None),
         "trial": side([x for x in grp if x["trial"]]), "default": side([x for x in rest if not x["promoted"] and x["by"] == "auto"]),
         "promoted": side([x for x in rest if x["promoted"] and pc is not None and same(x["challenger"], pc)]),
         "due": None if alt(g(d, "decision"), "") in ("promote", "drop") or len(since) < 10 else since[9]["end"]}
    pl, dl = r["promoted"]["perLanded"], r["default"]["perLanded"]
    r["over"] = pc is not None and pl is not None and dl is not None and pl > dl
    if r["over"]:
        gs = tostring(r["group"])
        r["back"] = (f"Promoted cards of {gs} on {tostring(g(pc, 'model'))} at {tostring(g(pc, 'effort'))} effort cost {dollars(pl)} for each landed card, "
                     f"more than the {dollars(dl)} of its default cards. Conveyor set Pick settings to Shadow. Before you set it to On again, ")
        if g(d, "promoted") is not None:
            r["back"] += (f"choose promote or drop for the group. promote builds on {tostring(g(ch, 'model'))} at {tostring(g(ch, 'effort'))} effort in its "
                          f"place: conveyor.sh control pick {gs} promote. drop, two times, ends the trials and builds on the defaults: conveyor.sh control "
                          f"pick {gs} drop, then conveyor.sh control pick {gs} drop.")
        else:
            r["back"] += f"choose keep or drop for the group: conveyor.sh control pick {gs} keep or drop."
    return r


def pickgroups(s):
    """$pg: the groups of the rule Pick settings that had a trial or a promoted card."""
    xs = [p for p in (pickcard(s, c) for c in s.all0 if not truth(s.laterk.get(tostring(c.get("card"))))) if p is not None]
    return [pickgroup(s, grp) for grp in group_by(xs, lambda x: x["group"]) if any(x["trial"] or x["promoted"] for x in grp)]


def isyes(s, c):
    r = alt(c.get("reason"), "")
    return r.startswith((s.i["yes"], s.i["lintyes"]))


def rel(p):
    """p when it is a path inside the checkout (no leading /, no empty, . or .. part), else None."""
    return p if isinstance(p, str) and p != "" and not p.startswith("/") and not {"", ".", ".."} & set(p.split("/")) else None


def firstfail(f):
    """The first line of the failed file f that its test log names in f itself: a case's place (` (at <file>:<line>`,
    atsource(), lib/failat.sh), else the file's own (at: `<file>:<line>`); None when it names none there."""
    k = re.escape(f["file"])
    ls = [y.get("line") for y in f.get("cases") or [] if isinstance(y, dict)]
    ms = [re.search(rf" \(at {k}:([0-9]+)(?=[:)])", x) for x in ls if isinstance(x, str)]
    if isinstance(f.get("at"), str):
        ms.append(re.match(rf"{k}:([0-9]+)(?=:|$)", f["at"]))
    return next((int(m.group(1)) for m in ms if m and int(m.group(1)) > 0), None)


def paths(s, c, changed=None):
    """paths: where a card that needs the owner shows why, at most 8 {label, path, line}, in this order: test (each
    failed test file of its last Test step, line its first failing line in that file when its test log names one, at
    most 3; none for a failed run of the project's checks, failures.of 0: no test file ran and its one file is the check
    command, lib/cardland.sh cardtest()), log (the log of the step it stopped at, where it is now, from the checkout or
    the cards folder, steplog(), livefiles.py; none when neither holds it), changed (changed: the files of the patch of
    a card that waits for a yes to a visible change, at most 3) and finding (each finding of its last review's kept
    lines, its tail, that cites a file and line, at most 3: a line is one unless the engine's NOTFINDING, lib/prompts.sh,
    the snapshot's fact notfinding, takes it). Every other path is in the checkout; a path outside it is left out.
    Read from the card's record lines, with one look in the two folders for its log."""
    log = [y for y in each(g(c, "x", "log"), True) if isinstance(y, dict)]
    t = next((y for y in reversed(log) if y.get("step") == "test"), None)
    fl = g(t, "failures") if isinstance(g(t, "failures"), dict) else {}
    fs = [f for f in fl.get("files") or [] if isinstance(f, dict) and rel(f.get("file"))] if fl.get("of") != 0 else []
    out = [{"label": "test", "path": f["file"], "line": firstfail(f)} for f in fs[:3]]
    at = next((y.get("of") if y.get("step") == "start" else y.get("step") for y in reversed(log) if y.get("step") != "blocked"), None)
    d = [*(s.i.get("logdirs") or []), None, None, None]
    n = steplog(d[0], d[1], d[2], c.get("card"), at)
    if n is not None:
        out.append({"label": "log", "path": n, "line": None})
    out += [{"label": "changed", "path": p, "line": None} for p in [p for p in changed or [] if rel(p)][:3]]
    rv = next((y for y in reversed(log) if y.get("step") == "review"), None)
    rs, nf = g(rv, "tail"), s.i.get("notfinding")
    fd = []
    for ln in rs.split("\n") if isinstance(rs, str) and isinstance(nf, str) else []:
        m = None if test(ln, nf) else LINE.search(ln)
        if m is None or len(fd) == 3:
            continue
        p, k = rel(m.group(1).removeprefix("./")), int(m.group(2))
        if p is not None and k > 0:
            fd.append({"label": "finding", "path": p, "line": k})
    return (out + fd)[:8]


def common(s, c):
    x = alt(c.get("x"), {})
    return {"parent": s.parent(c), "reviews": reviews(c), "track": s.track(c, s.perr), "metrics": c.get("metrics"), "doneWhen": x.get("doneWhen"),
            "split": x.get("split")}


def sentence(s, c):
    i, r = s.i, alt(c.get("reason"), "")
    if r.startswith(i["lintyes"]):
        return ltrimstr(r, i["lintyes"])
    v = g(c, "x", "visible")
    if not isinstance(v, str):
        raise JqError("startswith() requires string inputs")
    if v.startswith("yes: "):
        m = capture(r, "(?<p>; it also changes lint policy: [^;]*)$")
        out = v[5:] + alt(None if m is None else m.get("p"), "")
        if truth(out):
            return out
    return ltrimstr(c.get("reason"), i["yes"])


def waiting(s, c):
    i, x = s.i, alt(c.get("x"), {})
    p = alt(g(i["allp"], c.get("card")) if isinstance(c.get("card"), str) else None, x.get("paths"))
    r = {"card": c.get("card"), "issue": c.get("issue"), "title": c.get("title"), "sentence": sentence(s, c), "since": x.get("endAt"), **common(s, c),
         "seats": seatsof(c), "stalls": x.get("stalls")}
    r = {k: r[k] for k in ("card", "issue", "title", "sentence", "since", "parent", "reviews", "track", "metrics", "doneWhen", "split", "seats", "stalls")}
    r["files"] = {"count": alt(g(x.get("diff"), "files"), None if p is None else len(p)), "paths": p}
    r["paths"] = paths(s, c, p if alt(c.get("reason"), "").startswith(i["yes"]) else None)
    r.update(alt(i["shots"].get(c.get("card")) if isinstance(c.get("card"), str) else None, {"patch": None, "shots": None}))
    m = capture(alt(c.get("reason"), ""), r"\(it goes beyond the yes of #(?<from>[0-9]+): (?<what>.*)\)")
    if m is not None:
        r["beyond"] = {"from": tonumber(m["from"]), "what": m["what"]}
    return {**r, **s.byof(c), **s.times(c)}


def blocked(s, c):
    x = alt(c.get("x"), {})
    r = {"card": c.get("card"), "issue": c.get("issue"), "title": c.get("title"), "reason": c.get("reason"), "tail": c.get("tail"), "since": x.get("endAt"),
         **common(s, c), "seats": seatsof(c), "stalls": x.get("stalls"), "waitsOn": x.get("waitsOn"), "paths": paths(s, c)}
    if c.get("card") in s.i["onm"]:
        r["onMain"] = True
    return {**r, **s.umbrella(c), **s.byof(c), **s.times(c), **s.partof(c, c.get("name"))}


def pushwhy(h, chk, fx, ctl):
    pe = h.get("pushError") or {}
    if not chk:
        return "the push of main keeps failing"
    who = pe.get("card") if pe.get("issue") == 0 else f"#{tostring(pe.get('issue'))}"
    t = f"push blocked: {tostring(pe.get('check'))} failed after {tostring(who)}"
    st = g(fx, "state")
    # A landed fix is on main: the push no longer waits for one (only for Push now or a loop to push it).
    if st != "landed":
        t += ". A retry will fail too, so the push waits until a fix lands on main"
    if fx is None:
        return t
    t += ". Its fix card is not picked yet" if fx.get("card") is None else f". Its fix card {fx['card']} landed" if st == "landed" \
        else f". Its fix card {tostring(fx['card'])} is {tostring(st)}"
    r = g(alt(ctl, {}), "rules")
    if st == "landed" and isinstance(r, dict) and r.get("push") is False:
        t += ", and the rule Push when a card lands is off: push main with Push now"
    elif h.get("loop") is not True:
        t += ", and no loop is running to pick it or push main: start the loop"
    elif st == "queued" and h.get("state") != "running":
        t += f", and the loop is {tostring(h.get('state'))}, so it picks no card: resume the loop"
    return t


def pushitem(s):
    h = s.h
    pe = h.get("pushError")
    chk = g(pe, "kind") == "check"
    fx = g(pe, "fix") if isinstance(g(pe, "fix"), dict) else None
    if not (jcmp(h.get("pushFails"), 2) >= 0 or chk) or (chk and fx is not None and fx.get("needsYou") is not True):
        return []
    u = each(h.get("unpushed"))
    last = g(u[-1], "card") if u else None
    out = []
    for c in s.c:
        if c.get("card") != last:
            continue
        names = ", ".join(tostring(y.get("card")) if y.get("issue") == 0 else f"#{tostring(y.get('issue'))}" for y in u)
        tl = ([f"Log: {pe['log']}"] if isinstance(g(pe, "log"), str) else []) + ([pe["reason"]] if isinstance(g(pe, "reason"), str) else [])
        out.append({"card": c.get("card"), "issue": c.get("issue"), "title": c.get("title"), "reason": pushwhy(h, chk, fx, s.ctl) + f". Not pushed: {names}",
                    "tail": ". ".join(tl) if tl else None, "since": h.get("pushFailingSince"), "push": True,
                    "check": g(pe, "check") if chk else None, "fix": fx if chk else None,
                    "unpushed": [{"card": y.get("card"), "issue": y.get("issue")} for y in u], **common(s, c), "paths": paths(s, c), **s.times(c)})
    return out


def stopped(h):
    es = h.get("engineStopped")
    if not isinstance(es, dict) or not isinstance(es.get("since"), str):
        return None
    try:
        t = fromdate(es["since"])
    except ValueError:
        return None
    if not fromdate(h.get("time")) - t > 60:
        return None
    p = " ".join(tostring(x) for x in each(es.get("pids")))
    return {"title": "The engine is stopped",
            "reason": f"A stop signal holds the engine (state T), so it starts no card. Run kill -CONT {p} to resume it and each stopped process under it.",
            "since": es.get("since"), "pid": es.get("pid"), "pids": es.get("pids")}


def picks(s, pg):
    out = [{"group": x["group"], "title": f"Pick settings: decide on {tostring(x['model'])} at {tostring(x['effort'])} effort for {tostring(x['group'])} cards",
            "reason": f"Trial cards on {tostring(x['model'])}: {x['trial']['cards']}, {x['trial']['landed']} landed, {dollars(x['trial']['perLanded'])} for each "
                      f"landed card. Default cards: {x['default']['cards']}, {x['default']['landed']} landed, {dollars(x['default']['perLanded'])} for each "
                      f"landed card. Conveyor does not promote by itself. Choose promote, keep or drop: conveyor.sh control pick {tostring(x['group'])} "
                      "promote, keep or drop.", "since": x["due"], "time": x["due"], "trial": x["trial"], "default": x["default"]}
           for x in pg if x["due"] is not None]
    pb = g(alt(s.ctl, {}), "pickBack")
    if isinstance(pb, dict):
        out.append({"group": None, "title": "Pick settings went back to Shadow", "reason": pb.get("reason"), "since": pb.get("at"), "time": pb.get("at")})
    return out


def pipeline(s):
    op = s.i["iss"]
    if op is None:
        return None
    mine, out = alt(g(alt(s.ctl, {}), "held"), []), []
    for x in op:
        b = alt(x.get("body"), "")
        if x.get("number") not in mine or not test(b, r"^Follow-up to #[0-9]+ \(Conveyor card "):
            continue
        m = capture(b, "(^|\n)Cost to every card: (?<c>[^\n]*)")
        if m is None:
            continue
        out.append({"issue": x.get("number"), "title": alt(x.get("title"), "")[:200], "cost": m["c"],
                    "parent": tonumber(capture(b, "^Follow-up to #(?<n>[0-9]+)")["n"]), "since": x.get("createdAt")})
    return sort_by(out, lambda r: r["issue"])


def fardeps(s):
    op = s.i["iss"]
    if op is None:
        return None
    out = []
    for x in op:
        for r in needs(x.get("body"))[1]:
            if g(g(x.get("far"), r), "error") is None:
                continue
            ls = [y for y in re.split(r"\r?\n", alt(x.get("body"), "")) if r in needs(y)[1]]
            out.append({"issue": x.get("number"), "title": alt(x.get("title"), "")[:200], "ref": r, "reason": x["far"][r]["error"],
                        "line": sub(ls[0] if ls else "", r"^\s+", "")[:300]})
    return sort_by(out, lambda r: r["issue"])


def partsgo(s):
    """The open issues whose open parts (GitHub sub-issues in this repository) include one the pick would take now (in
    the queue's order: released, or never held) or one on the belt: the loop closes such a parent once each of its parts
    lands, so a shut card of its own does not stop it. A part that only waits (it may wait on a held sibling) or is held
    (a released entry kept with it included) does not count."""
    go = {tostring(n) for n in [*onbelt(s), *queued(s)]}
    return {x.get("number") for x in alt(s.i["iss"], []) if any(truth(p.get("open")) and isnum(p.get("number")) and tostring(p["number"]) in go
                                                                 for p in alt(x.get("parts"), []))}


def shutdeps(s):
    ws = alt(g(s.i["q"], "waiting"), None)
    if ws is None:
        return None
    out, shuts, pg = [], s.i["shuts"], partsgo(s)
    for w in ws:
        if truth(w.get("forced")):
            continue
        ow = next((needs(x.get("body"))[0] for x in alt(s.i["iss"], []) if x.get("number") == w.get("issue")), [])
        for n in each(w.get("waitsFor")):
            k = shutcard(s, n) if isnum(n) and n not in pg else None
            if k is None:
                continue
            ki = tostring(k.get("issue"))
            mine = k.get("issue") in ow
            who = "the owner" if k.get("reason") == shuts[1] else "the engine"
            out.append({"issue": w.get("issue"), "title": alt(w.get("title"), "")[:200], "dependency": k.get("issue"), "card": k.get("card"),
                        "since": g(k, "x", "endAt"),
                        "reason": f"#{tostring(w.get('issue'))} waits for #{ki}" + ("" if mine else ", an open follow-up of a dependency on its Depends on: line")
                                  + f", but {who} shut its card {tostring(k.get('card'))}, so no card builds #{ki}. Run conveyor.sh retry {ki} to build it, or "
                                  + (f"remove #{ki} from the Depends on: line of #{tostring(w.get('issue'))}" if mine else f"close #{ki}") + "."})
    return sort_by(out, lambda r: [r["issue"], r["dependency"]])


def needsyou(s, pg):
    """needsYou: the asks, the cards waiting for a yes, the blocked ones (the failing push among them) and the rest."""
    i, h = s.i, s.h
    return {"asks": [{"card": c.get("card"), "issue": c.get("issue"), "name": alt(c.get("name"), None), "title": c.get("title"),
                      "question": c["x"]["decision"].get("question"), "options": c["x"]["decision"].get("options"), "since": c.get("stepAt"),
                      "paths": paths(s, c)}
                     for c in s.c if c.get("result") == "" and c.get("step") == "decision" and isinstance(g(c, "x", "decision"), dict)],
            "waiting": [waiting(s, c) for c in s.c if c.get("step") == "blocked" and isyes(s, c)],
            "blocked": [blocked(s, c) for c in s.c if c.get("step") == "blocked" and not isyes(s, c)] + pushitem(s),
            "before": h.get("before"), "engine": i["eng"], "testRules": i["tr"], "prices": i["np"], "stopped": stopped(h), "pick": picks(s, pg),
            "pipeline": pipeline(s), "farDeps": fardeps(s), "shutDeps": shutdeps(s), "nightly": nightly(s)}


def nightly(s):
    """The nightly run's note a loop's start wrote (nightlyask(), lib/control.sh), while the rule is not on: title,
    reason, since and time (since again: the Foreman watcher keys it on time); else None. The owner's
    `control rules nightly=...` takes it out of the record."""
    c = alt(s.ctl, {})
    n = g(c, "nightlyNote")
    if not isinstance(n, dict) or g(c, "rules", "nightly") is True:
        return None
    return {"title": "The nightly run is off", "reason": n.get("reason"), "since": n.get("at"), "time": n.get("at")}

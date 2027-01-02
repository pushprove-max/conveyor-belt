# SPDX-License-Identifier: Apache-2.0
"""The parts of health (lib/views.sh, health()) made of the card lines, and the machine parts of the snapshot, each as
its jq there makes it. rec and old are the card records and the retried lines as health reads them (healthlines()).

  lineparts(rec, old, ahead, now, ctl, yes, lintyes, starts, tc)
                          blocked, waiting, unpushed, pushFailingSince, pushFails, pushFlaky, refused, untimed, split
                          and unchecked; ahead: the commits main has that the remote lacks; now: epoch seconds; starts:
                          the facts privshut, ownshut and engshut (tobeshut())
  pusherror(rec, old, ahead, red, ctx)
                          pushError, its fix card's holder too (red: the main-red record's push entries)
  pushslow(p, limit, now), pushfixing(file, own, past, red, rec, old, ctx), pushlate(rec, un, limit, now)
                          pushSlow, an entry of its failed files, and pushLate: a push, or landed work, past the
                          pack's tunables.pushSlowMin and tunables.pushWaitMin
  landingpr(rec, lp), landingmerged(rec, lm)
                          landingPr and landingMerged, of the landing pull request records (LANDPR)
  names(rec, old), withnames(v, names)
                          the name of each card with no issue, and v with name on each object whose card has one
                          (health's walk)
  stopped(text, engine, trees)
                          the stopped processes (stopsince()'s lines), each with the stopped processes under it
  cores(kept, n, why)     health's cores from the slot pool (lib/slots.sh)"""
import json
import re
import subprocess

from .. import pack
from ..control.core import clock
from ..control.jq import canon
from ..rowsview import (
    NOTL,
    JqError,
    alt,
    each,
    filingfail,
    fromdate,
    g,
    jcmp,
    reviewblock,
    truth,
    wholeend,
)
from .jqv import isnum
from .snapbelt import STEPOF

ISSUE = re.compile(r"-([0-9]+)$")
DAY = 86400


def jqmax(xs):
    """[xs] | max // "": the greatest of the times xs (null the least), "" for none."""
    s = [x for x in xs if isinstance(x, str)]
    return max(s) if s else ""


def bycard(rec):
    """group_by(.card): the lines of each card, the cards in jq's order."""
    out = {}
    for x in rec:
        out.setdefault(x.get("card"), []).append(x)
    return [out[k] for k in sorted(out, key=lambda k: (k is not None, k or ""))]


def ending(ls):
    """A card's closing line as rows.jq names it: a blocked line that a later landed, closed or pushed line follows does
    not count, nor a pushed line. A pushed line does not follow a blocked line of a failed filing (rowsview.filingfail):
    its filing failed after it landed (landfile(), lib/cardland.sh). With none, its first line when that is the whole
    line of an ended whole-feature review (rowsview.wholeend: whole-<parent>, issue 3246)."""
    e = [x for x in ls if x.get("step") in ("landed", "closed", "blocked", "pushed")]
    ok = [x for i, x in enumerate(e) if x.get("step") != "pushed"
          and (x.get("step") != "blocked" or all(y.get("step") == "blocked" or (filingfail(x) and y.get("step") == "pushed")
                                                 for y in e[i + 1:]))]
    return ok[-1] if ok else ls[0] if ls and wholeend(ls[0]) else None


def stage(ls):
    """A card's last stage line, as the rows readers read it: its last line but a closing line, a call beside the
    review, a refused landing, a fit or a loopend (rowsview.NOTL), which leave the card at its stage; its last line
    when it has no other."""
    return ([x for x in ls if x.get("step") not in NOTL] or ls)[-1]


def cards(rec):
    """$c of health: each card that has a line other than a push, {card, issue, last, stage, end}."""
    out = []
    for ls in bycard(rec):
        ls = [x for x in ls if x.get("step") != "push"]
        if ls:
            out.append({"card": ls[0].get("card"), "issue": ls[0].get("issue"), "last": ls[-1], "stage": stage(ls), "end": ending(ls)})
    return out


def partretried(cards_, ls, tc=None):
    """Of the cards cards_ (issue 0), each whose earlier cards can be found, with whether a review block of its part was
    given back before: jq/reviewretried.jq's own rules, run by jq, as `retry` reads them before it gives a part back.
    tc: the record of the cards with no GitHub issue (testactions/cards.json). JqError when jq cannot say."""
    if not cards_:
        return {}
    keep = ("card", "issue", "step", "time", "reason", "retriedAt", "retriedBy", "mainRed", "entry", "branch")
    ls = [{k: x[k] for k in keep if k in x} for x in ls if x.get("issue") == 0 and x.get("step") in ("picked", "blocked", "landed", "pushed")]
    prog = (f"def reviewblock: {json.dumps(reviewblock())};\n" + pack._jq_text("reviewretried.jq") +
            ". as $i | .lines | retrykeys([]; $i.tc) as $ks | partlines([]; $ks) as $all | [$i.cards[] | select($ks[.] != null)"
            " | {key: ., value: (reviewretried($ks[.]; $all) != null)}] | from_entries")
    r = subprocess.run(["jq", "-c", prog], input=json.dumps({"cards": cards_, "lines": ls, "tc": tc}).encode(), capture_output=True, check=False)
    if r.returncode:
        raise JqError(f"jq/reviewretried.jq: {r.stderr.decode('utf-8', 'replace').strip()}")
    return json.loads(r.stdout)


def reviewretried(n, ls):
    """reviewretried($n; $l) (jq/reviewretried.jq): the blocked line review-retry last gave back of issue n."""
    land = jqmax(x.get("time") for x in ls if x.get("issue") == n and x.get("step") in ("landed", "pushed"))
    r = [x for x in ls if x.get("issue") == n and x.get("step") == "blocked" and isinstance(x.get("retriedAt"), str)
         and x["retriedAt"] > land and x.get("retriedBy") == "review-retry"]
    return max(reversed(r), key=lambda x: x["retriedAt"]) if r else None


def blocks(cs, rec, old, tc=None):
    """$b: each card whose closing line is a block, {card, issue, reason, since[, reviewRetried]}. tc: partretried()."""
    parts = partretried([c["card"] for c in cs if c["issue"] == 0 and g(c["end"], "step") == "blocked"], rec + old, tc)
    ls = [x for x in rec + old if x.get("step") in ("blocked", "landed", "pushed")]
    out = []
    for c in cs:
        if g(c["end"], "step") != "blocked":
            continue
        n = c["issue"]
        if not isinstance(n, (int, float)) or isinstance(n, bool):
            continue
        o = {"card": c["card"], "issue": n, "reason": c["end"].get("reason"), "since": c["end"].get("time")}
        if n > 0 and reviewretried(n, ls) is not None:
            o["reviewRetried"] = True
        elif n == 0 and c["card"] in parts:
            o["reviewRetried"] = parts[c["card"]]
        out.append(o)
    return out


def names(rec, old):
    """$names: the name of each card with no issue of its own, from its picked line."""
    out = {}
    for x in rec + old:
        if x.get("step") != "picked":
            continue
        if isinstance(x.get("mainRed"), str):
            out[x.get("card")] = f"Main is red ({x['mainRed'][:12]})"
        elif isinstance(x.get("testFile"), str):
            out[x.get("card")] = f"Tests page: {x['testFile']}"
        elif isinstance(x.get("noIssue"), str):
            out[x.get("card")] = x["noIssue"]
        elif x.get("issue") == 0 and isinstance(x.get("branch"), str):
            out[x.get("card")] = f"Branch: {x['branch']}"
    return out


def pushtitles(out, rec, old, kept=()):
    """A kept refresh reads landing lines even for cards whose pick it did not reread."""
    titles = {x["card"]: x["title"] for x in kept if x.get("title")}
    titles.update((x["card"], x["title"]) for x in rec + old if x.get("step") == "picked" and x.get("title"))
    for group in (out["unpushed"], g(out, "pushing", "cards"), g(out, "pushError", "cards")):
        for row in group or []:
            if row["card"] in titles:
                row["title"] = titles[row["card"]]


def withnames(v, nm):
    """walk(if type == "object" and (.card | type) == "string" and $names[.card] then .name = $names[.card] end)."""
    if isinstance(v, list):
        return [withnames(x, nm) for x in v]
    if not isinstance(v, dict):
        return v
    o = {k: withnames(x, nm) for k, x in v.items()}
    if isinstance(o.get("card"), str) and truth(nm.get(o["card"])):
        o["name"] = nm[o["card"]]
    return o


def untimed(rec):
    """untimed (UNTIMED, lib/views.sh): of the last 5 card test runs that ran tests, how many, when none recorded times."""
    runs = [x for x in rec if x.get("step") == "test" and x.get("result") in ("pass", "fail") and x.get("reused") is not True
            and not isinstance(x.get("refused"), str) and x.get("ended") != "nothing selected"
            and jcmp(alt(g(x.get("selected"), "files"), 1), 0) > 0][-5:]
    return len(runs) if runs and all(not isinstance(x.get("times"), dict) for x in runs) else 0


def ownverdict(r, accepted):
    """ownverdict (jq/metrics.jq): a NO-GO whose findings the judge accepted none of is GO."""
    if r == "NO-GO" and isinstance(accepted, (int, float)) and not isinstance(accepted, bool):
        return "GO" if accepted == 0 else "NO-GO"
    return r


def splitm(every):
    """split (SPLITM, lib/views.sh): the cards the rule Split large issues checked; None when it checked none."""
    cs = []
    for ls in bycard(every):
        sp = [x for x in ls if x.get("step") == "split"]
        if not sp or sp[-1].get("result") not in ("kept", "split"):
            continue
        rv = [x for x in ls if x.get("step") == "review" and x.get("result") in ("GO", "NO-GO")]
        cs.append({"r": sp[-1].get("result"), "built": any(x.get("step") == "worktree" for x in ls),
                   "first": ownverdict(rv[0].get("result"), rv[0].get("accepted")) if rv else None,
                   "fixes": sum(x.get("step") == "fix" for x in ls)})
    if not cs:
        return None

    def m(xs):
        r = [x for x in xs if x["first"] is not None]
        return {"cards": len(xs), "reviewed": len(r), "go": sum(x["first"] == "GO" for x in xs), "fixes": sum(x["fixes"] for x in r)}
    return {"kept": m([x for x in cs if x["r"] == "kept"]), "wouldSplit": m([x for x in cs if x["r"] == "split" and x["built"]]),
            "split": sum(x["r"] == "split" and not x["built"] for x in cs)}


def recent(rec, step, now, f):
    """The lines of step that f takes, of the 24 hours to now."""
    return [x for x in rec if x.get("step") == step and f(x) and now - fromdate(x.get("time")) < DAY]


def flaky(rec, now, ctl):
    """pushFlaky: the last pushed line of the 24 hours whose run before the push found flaky tests, else None."""
    p = recent(rec, "pushed", now, lambda x: isinstance(x.get("flaky"), dict))
    if not p:
        return None
    x, held = p[-1], g(ctl, "held") if isinstance(ctl, dict) else None
    iss = x["flaky"].get("issues")
    return {"time": x.get("time"), "card": x.get("card"), "issue": x.get("issue"), "files": x["flaky"].get("files"), "issues": iss,
            "held": [i for i in (iss if isinstance(iss, list) else []) if isinstance(held, list) and canon(i) in map(canon, held)]}


def unpushed(rec, ahead):
    """$un: each landed card whose commit main has and the remote lacks."""
    return [{"card": x.get("card"), "issue": x.get("issue"), "sha": x.get("sha"), "since": x.get("time")}
            for x in rec if x.get("step") == "landed" and x.get("sha") in ahead]


def fails(rec, un, results=("fail",)):
    """$fail: the failed pushes since the first landing not pushed (results: the push results that count)."""
    if not un:
        return []
    return [x for x in rec if x.get("step") == "push" and x.get("result") in results and (x.get("time") or "") >= un[0]["since"]]


def pushslow(p, limit, now):
    """pushSlow: the push in progress p (healthin.pushing()) once it has run for limit minutes, else None: minutes, turn
    (how many times limit it has run), running (the test files that run, none when the push record names none) and failed
    (its failed test files; while they run again alone, those that have not passed yet)."""
    if p is None or p.get("stale"):
        return None
    sec = now - fromdate(p["started"])
    if sec < limit * 60:
        return None
    fs = p.get("files") or {}
    chosen, done, failed = (fs.get(k) or [] for k in ("chosen", "done", "failed"))
    if p.get("stage") == "retry":
        failed = [x for x in chosen if x in failed or x not in done]
    return {"minutes": int(sec // 60), "turn": int(sec // (limit * 60)),
            "running": [fs["now"]] if fs.get("now") else fs.get("running") or [], "failed": failed}


def redof(file, red):
    """The main-red entries (records.redpush()) of the test file, by its whole name: two long paths can have one check,
    which is cut. An entry with no file is of a push or post check whose check is the whole name."""
    return [e for e in red if e.get("file", e["check"]) == file]


def pushfixing(file, own, past, red, rec, old, ctx):
    """An entry of pushSlow's failed: what works on the failed test file since the commit the push tests. commits: of past
    (main's commits after that one) those that change the file or one linked to it (own) or that a fix card of it landed,
    None when git did not read; cards: its fix cards still open, blocked or queued (the main-red one, fixof(), whose
    card and issue are None while it is not picked, and a Tests page card)."""
    cs = cards(rec)
    fix = fixof(file[:100], redof(file, red), cs, old, ctx)
    page = {x["card"] for x in rec if x.get("step") == "picked" and x.get("testFile") == file} - {g(fix, "card")}
    fixes = ([fix] if fix else []) + [holder(c, cs, old, ctx.get("starts", ())) for c in sorted(page)]
    ids = [x["card"] for x in fixes]
    landed = {x.get("sha") for x in rec if x.get("step") == "landed" and x.get("card") in ids}
    return {"file": file, "commits": None if own is None or past is None else [s for s in past if s in own or s in landed],
            "cards": [{k: x.get(k) for k in ("card", "issue", "state")} for x in fixes
                      if x["state"] not in ("landed", "pushed", "closed", "gone")]}


def pushwhy(x):
    """Why the push of the line x did not go through, on one line."""
    names = x.get("failedChecks") or ([x["check"]] if x.get("check") else [])
    if x.get("timedOut") is True:
        return "the pre-push hook ran past its time limit"
    if x.get("kind") == "check" and names:
        return ", ".join(names[:5]) + (f" and {len(names) - 5} more" if len(names) > 5 else "") + " failed"
    why = " ".join((x.get("reason") or "").split())[:240] or "its record gives no reason"
    return f"stopped: {why}" if x.get("result") == "stopped" else why


def pushtries(rec, un):
    """The pushes that failed or were stopped since the first landing not pushed."""
    return fails(rec, un, ("fail", "stopped"))


def pushlate(rec, un, limit, now):
    """pushLate: the oldest landing not pushed, once it has waited limit minutes and two pushes or more failed or were
    stopped since it landed, else None: its card, issue, sha and since, minutes, turn (1 when both first held, one more
    each limit minutes after) and tries, those pushes."""
    tries = pushtries(rec, un)
    if len(tries) < 2:
        return None
    since = fromdate(un[0]["since"])
    due = max(since + limit * 60, fromdate(tries[1]["time"]))
    if now < due:
        return None
    return {**un[0], "minutes": int((now - since) // 60), "turn": int((now - due) // (limit * 60)) + 1,
            "tries": [{"time": x["time"], "sha": x.get("sha"), "why": pushwhy(x)} for x in tries]}


def foryes(x, yes, lintyes):
    """Whether the block x waits for the owner's yes: its reason starts with one of the two yes reasons."""
    r = x["reason"]
    if not isinstance(r, str):
        raise JqError(f"the blocked line of {x['card']}: its reason is no text, so startswith() stops")
    return r.startswith((yes, lintyes))


def unchecked(rec):
    """unchecked: the landed cards whose last lint line says it was skipped."""
    n = 0
    for ls in bycard(rec):
        lint = [y for y in ls if y.get("step") == "lint"]
        n += any(y.get("step") == "landed" for y in ls) and bool(lint) and lint[-1].get("skipped") is True
    return n


def tobeshut(x, starts):
    """Whether the block x is of a card about to be closed as shut: its reason starts with one of starts, the fact
    privshut (PRIVSHUT: privshut(), lib/cardland.sh, whose card the engine shuts at once), ownshut or engshut (a shut
    that has not written its closed line yet: shut(), lib/issues.sh); an empty one matches none. Listed blocked in the
    gap before that line, it named the card for the owner, and the Foreman could wake for it, though nothing waits for
    the owner there (needsask() leaves it out too)."""
    return isinstance(x.get("reason"), str) and any(p != "" and x["reason"].startswith(p) for p in starts)


def pushfailures(rec, un):
    f = fails(rec, un)
    return {"pushFailingSince": f[0].get("time") if f else None, "pushFails": len(f)}


def lineparts(rec, old, ahead, now, ctl, yes, lintyes, starts=(), tc=None):
    """The parts of health made of the card lines, by their health names, in health's order. starts: the facts
    privshut, ownshut and engshut; a block whose reason starts with one is in neither blocked nor waiting (tobeshut()).
    tc: partretried()."""
    b, un = [x for x in blocks(cards(rec), rec, old, tc) if not tobeshut(x, starts)], unpushed(rec, ahead)
    return {"blocked": [x for x in b if not foryes(x, yes, lintyes)], "waiting": [x for x in b if foryes(x, yes, lintyes)],
            "unpushed": un, **pushfailures(rec, un),
            "pushFlaky": flaky(rec, now, ctl),
            "refused": [{"card": x.get("card"), "issue": x.get("issue"), "reason": x["refused"], "since": x.get("time")}
                        for x in recent(rec, "test", now, lambda x: isinstance(x.get("refused"), str))],
            "untimed": untimed(rec), "split": splitm(rec + old), "unchecked": unchecked(rec)}


def holder(h, cs, old, starts=()):
    """holder($h): the card h, its issue and where it is: its closing line's step, else its stage (stage()). A block whose
    reason starts with one of starts (tobeshut()) is closed: the shut that ended the card has only its closed line to write."""
    r = next((c for c in cs if c["card"] == h), None)
    o = next((x for x in old if x.get("card") == h), None)
    m = ISSUE.search(h) if isinstance(h, str) else None
    issue = next((v for v in (g(r, "issue"), g(o, "issue"), int(m.group(1)) if m else None) if truth(v)), None)
    if r is not None:
        st = r["end"]["step"] if truth(r["end"]) else (r["stage"].get("of") if r["stage"].get("step") == "start" else r["stage"].get("step"))
        if st == "blocked" and tobeshut(r["end"], starts):
            st = "closed"
    else:
        st = "queued" if truth(o) else "gone"
    return {"card": h, "issue": issue, "state": st}


def _fix_needs_you(s, ctx):
    only = bool(ctx.get("only"))
    return (ctx["loop"] is not True or s in ("blocked", "closed", "gone")
            or (s == "queued" and (ctx["state"] != "running" or only))
            or (s == "landed" and g(g(ctx["ctl"], "rules"), "push") is False))


def _recheck_fix(h, ctx):
    """Recheck a fix card that holder() called gone, after main-red was read."""
    recheck = ctx.get("recheck")
    if not callable(recheck):
        return h, None
    fresh_rec, fresh_old, live = recheck(h["card"])
    fresh_cs = cards(fresh_rec)
    fh = holder(h["card"], fresh_cs, fresh_old, ctx.get("starts", ()))
    if fh["state"] != "gone":
        return fh, next((c for c in fresh_cs if c["card"] == h["card"]), None)
    if live:
        return {**fh, "state": "starting"}, None
    return fh, None


def _fix_with_card(k, red, cs, old, ctx):
    x = ([e for e in each(red, optional=True) if g(e, "check") == k] or [None])[-1]
    if x is None:
        return None, None
    h = {"card": None, "state": "queued"} if x.get("card") is None else holder(x["card"], cs, old, ctx.get("starts", ()))
    card = next((c for c in cs if c["card"] == h["card"]), None) if h["card"] else None
    if h["card"] and h["state"] == "gone":
        h, card = _recheck_fix(h, ctx)
    s = h["state"]
    # A queued one under a loop limited by --only (only: true) is never picked by it either.
    only = bool(ctx.get("only"))
    return {**h, "needsYou": _fix_needs_you(s, ctx), **({"only": True} if ctx["loop"] is True and only and s == "queued" else {})}, card


def fixof(k, red, cs, old, ctx):
    """pushError.fix: the main-red fix card of the failed check k, with needsYou."""
    return _fix_with_card(k, red, cs, old, ctx)[0]


def pusherror(rec, old, ahead, red, ctx):
    """pushError: the last failed push since the first landing not pushed, else None. ctx: {loop, state, ctl, only (the loop is limited by --only; missing: not), recheck (optional callback for a card missing from rec), starts (tobeshut()'s; missing: none)}."""
    f = fails(rec, unpushed(rec, ahead))
    if not f:
        return None
    x = f[-1]
    tmo = x.get("timedOut") is True
    o = {"time": x.get("time"), "sha": x.get("sha"), "reason": x.get("reason"), "kind": "timeout" if tmo else alt(x.get("kind"), None),
         "check": alt(x.get("check"), None), "card": x.get("card"), "issue": x.get("issue")}
    if truth(x.get("started")):
        o["started"] = x["started"]
    if truth(x.get("log")):
        o["log"] = x["log"]
    if truth(x.get("excerpt")):
        o["excerpt"] = x["excerpt"]
    if x.get("actions") is True:
        o["actions"] = True
        if isnum(x.get("sec")):
            o["sec"] = x["sec"]
        if isinstance(x.get("actionsChosen"), int) and not isinstance(x.get("actionsChosen"), bool):
            o["actionsChosen"] = x["actionsChosen"]
        if truth(x.get("actionsUrl")):
            o["actionsUrl"] = x["actionsUrl"]
        if x.get("actionsWait") is True:
            o["actionsWait"] = True
        if truth(x.get("githubReason")):
            o["githubReason"] = x["githubReason"]
        if truth(x.get("retryAt")):
            o["retryAt"] = x["retryAt"]
    if tmo:
        # timeouts: the failed pushes of this commit in a row at the end that timed out (timedOut, lib/push.sh pushone()).
        run = [y.get("timedOut") is True and y.get("sha") == x.get("sha") for y in reversed(f)]
        o["timeouts"] = run.index(False) if False in run else len(run)
    if x.get("kind") == "check":
        if x.get("failedChecks") is not None:
            o["failedChecks"] = x["failedChecks"]
        # A retry can pick a new card before main-red names it. Match the failed commit.
        pick = next((p for p in reversed(rec) if p.get("step") == "picked" and x.get("sha")
                     and p.get("mainRed") == x["sha"] and (p.get("time") or "") >= (x.get("time") or "")), None)
        if pick:
            red = [{"check": x.get("check"), "card": pick["card"]}]
        cs = cards(rec)
        fix, card = _fix_with_card(x.get("check"), red, cs, old, ctx)
        o["fix"] = fix
        if fix and fix["card"] and card:
            line = card["end"] or card["stage"]
            fix["since"] = line.get("time")
            step = STEPOF.get(fix["state"])
            if step and step != fix["state"]:
                fix["step"] = step
            if fix["state"] == "blocked":
                fix["reason"] = line.get("reason")
    return o


def pushedpr(rec):
    return [x for x in rec if x.get("step") == "pushed" and isinstance(x.get("pr"), (int, float)) and not isinstance(x.get("pr"), bool)]


def landingpr(rec, lp):
    """landingPr: the open landing pull request lp, with cards: how many cards it carries; None for none."""
    if lp is None:
        return None
    ks = {canon(v) for v in [x.get("card") for x in pushedpr(rec) if x["pr"] == lp.get("number")] + list(each(lp.get("carried")))}
    return {**lp, "cards": len(ks)}


def landingmerged(rec, lm):
    """landingMerged: the last merged landing pull request lm, with issues: those its pushes and carried cards close,
    and cards: the card IDs of those pushes (a card with no issue, a Tests page fix card, is named by these alone)."""
    if lm is None:
        return None
    carried = list(each(lm.get("carried"), optional=True))
    ps = [x for x in pushedpr(rec) if x["pr"] <= lm["number"] or x.get("card") in carried]
    mi = {x["issue"] for x in ps if isinstance(x.get("issue"), (int, float)) and not isinstance(x.get("issue"), bool)}
    mc = {x["card"] for x in ps if isinstance(x.get("card"), str)}
    return {**{k: v for k, v in lm.items() if k != "carried"}, "issues": sorted(mi), "cards": sorted(mc)}


def stopped(text, engine, trees):
    """The stopped processes: {engine: {pid, since, pids} or None, cards: {<card>: {pid, of, since[, own][, pids]}}}, of
    stopsince()'s "<pid> TAB <card> TAB <epoch>" lines (card "" for the engine), engine the engine's pid and trees the
    stopped processes under each ({"<pid>": [pids]}, p_stoppedtree)."""
    ps = [{"pid": int(a), "card": c, "since": clock(str(int(t)))} for a, c, t in (s.split("\t") for s in text.split("\n") if s != "")]
    if not ps:
        return {"engine": None, "cards": {}}

    def tree(p):
        return {**p, "pids": [p["pid"]] + [x for x in trees.get(str(p["pid"]), []) if x != p["pid"]]}
    eng = next(({"pid": p["pid"], "since": p["since"]} for p in ps if p["card"] == ""), None)
    out = {}
    for c in sorted({p["card"] for p in ps if p["card"] != ""}):
        mine = [p for p in ps if p["card"] == c]
        gp = [p for p in mine if str(p["pid"]) == engine]
        op = [{"pid": p["pid"], "since": p["since"]} for p in mine if str(p["pid"]) != engine]
        if gp:
            out[c] = {"pid": gp[0]["pid"], "of": "engine", "since": gp[0]["since"], **({"own": tree(op[0])} if op else {})}
        else:
            out[c] = tree({"pid": op[0]["pid"], "of": "card", "since": op[0]["since"]})
    return {"engine": tree(eng) if eng else None, "cards": out}


def cores(kept, n, why):
    """health's cores: the cores kept for the user, the pool's size on the cores left (None unread), why none can be kept."""
    return {"reserved": [int(x) for x in kept if x != ""], "slots": n, "unavailable": why or None}

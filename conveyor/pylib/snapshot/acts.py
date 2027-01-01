# SPDX-License-Identifier: Apache-2.0
"""The commands each open card takes now (actsnap(), lib/snapshot.sh): {<card>: ["land", "fix", "github", "shut"]}, the
Board's buttons on a belt card. github is `github-checks skip` (githubwait()). land and fix are skip-tests's
(skipmodes(), skiprun() and ownfailed(), lib/skiptests.sh); shut is shut's (stuckcard() with any, lib/stuck.sh, then
shutends()). An open card is one of the records with no landed, closed or blocked line. Each reads the card's lines of the
snapshot's copy of the records, where the shell asks the state database for them again (stdb ask card): the copy
is of the same records, taken under their lock just before.

ownfailed() reads whether the Test step's run has a failure to fix so far, as testfails() (lib/testrun.sh) reads the
run's output (<worktree>.test) and logs (<worktree>.testlog) with ownfails() and NOTPASSED, read only as far as the
answer needs: a file that failed, a file its own time limit stopped, a case line of the output that no file of the
run took (testfails() gives it the file ""), or the first try's record (<worktree>.first)."""
import json
import os
import re
from types import SimpleNamespace

from ..views import Num, integer, nonumber
from . import procs
from .facts import readjson, readtext
from .jqv import JqError, each, g, isnum, tostring

ENDED = ("landed", "closed", "blocked")
DEAD_RUN = "its session ended with no record of how: the engine running it was ended"
ANSI = re.compile(r"\x1b\[[0-9;]*m")
DEC = json.JSONDecoder(parse_float=Num, parse_int=integer, parse_constant=nonumber)


class Bad(ValueError):
    """A value one of the shell's jq programs stops on: the check that reads it fails."""


def actrecords(d):
    """Read the visible JSON files once in name order. Audits keep good files, judge waits keep
    the prefix before bad JSON, and suite plans ignore missing files. Pattern scans exclude
    the store and dangling links. The action list requires every file to read."""
    try:
        names = sorted(n for n in os.listdir(d) if n.endswith(".json") and not n.startswith("."))
    except OSError:
        names = []
    valid, scans = [], []
    prefix = store = None
    unreadable = scan_error = False
    for name in names:
        path = os.path.join(d, name)
        is_store = name == "patterns.json"
        vs = []
        try:
            with open(path, encoding="utf-8", errors="replace") as fh:
                values(fh.read(), out=vs)
        except OSError:
            unreadable = True
            if not os.path.exists(path):
                continue
        except Bad:
            if prefix is None:
                prefix = valid + [v for v in vs if isinstance(v, dict)]
        else:
            objects = [v for v in vs if isinstance(v, dict)]
            valid.extend(objects)
            if is_store:
                store = vs
            else:
                scans.extend(objects)
            continue
        if is_store:
            store = []
        else:
            scan_error = True
    plans = valid if prefix is None else []
    return SimpleNamespace(valid=valid, prefix=valid if prefix is None else prefix, plans=plans,
                           actions=[] if unreadable else plans, scans=[] if scan_error else scans, store=store)


def deadpids(a):
    """The pids of the records of a that say running whose runner is gone (kill0())."""
    return [x["pid"] for x in a if x.get("state") == "running" and isnum(x.get("pid")) and not procs.kill0(x["pid"])]


def markdead(a):
    """Normalize running test-action records whose runner is gone (deadpids()) to failed with DEAD_RUN."""
    dead = deadpids(a)
    return [{**x, "state": "failed", "reason": DEAD_RUN}
            if x.get("state") == "running" and x.get("pid") in dead and isnum(x.get("pid")) else x for x in a]


def values(text, whole=True, *, out=None):
    """Each JSON value of text in turn, as jq reads a file; Bad when one does not read. Not whole: the values before
    the first that does not read, as `jq -c . <file>` prints them before it stops. With out, its caller can use
    that prefix even when a whole read raises Bad."""
    if out is None:
        out = []
    i = 0
    while True:
        while i < len(text) and text[i] in " \t\n\r":
            i += 1
        if i >= len(text):
            return out
        try:
            v, i = DEC.raw_decode(text, i)
        except ValueError:
            if not whole:
                return out
            raise Bad(text[i:i + 40]) from None
        out.append(v)


def lines(text):
    """The lines of text as jq -R reads them: a last newline ends the last line, it begins none."""
    ls = text.split("\n")
    if ls[-1] == "":
        ls.pop()
    return ls


def clean(text):
    """sed 's/\\x1b\\[[0-9;]*m//g' | tr -d '\\000\\r' of a test output or log."""
    return ANSI.sub("", text).replace("\0", "").replace("\r", "")


def testbegun(ls):
    """skiprun()'s records part: the card's last start or end line is its Test step's start."""
    m = [x for x in ls if x.get("step") == "start" or x.get("step") in ENDED]
    z = m[-1] if m else {}
    return z.get("step") == "start" and z.get("of") == "test" and (z.get("before") if z.get("before") not in (None, False) else "") == ""


def githubwait(ls):
    """`github-checks skip` takes the card (cc_skip_cmd(), lib/cardchecks.sh): its last line is the start of its wait on
    GitHub."""
    z = ls[-1] if ls else {}
    return z.get("step") == "start" and z.get("of") == "github"


def skiprun(c, ls, cards):
    """skiprun(): the card's Test step's run runs now (its last start or end line is the Test step's start, and the
    test entry of its live record names a pid that kill -0 reaches)."""
    if not testbegun(ls):
        return False
    try:
        vs = values(readtext(os.path.join(cards, c + ".live")) or "")
        pids = [tostring(v["pid"]) for v in vs if g(v, "step") == "test" and isnum(v.get("pid"))]
    except (Bad, JqError):
        return False
    if len(pids) != 1 or not re.fullmatch("-?[0-9]+", pids[0]):
        return False
    try:
        os.kill(int(pids[0]), 0)
    except (OSError, OverflowError):
        return False
    return True


def named(r, fs):
    """testfails()'s named($fs) of the text r: the longest file of fs that r is, or begins with before a space."""
    best = None
    for f in fs:
        if (r == f or r.startswith(f + " ")) and (best is None or len(f) >= len(best)):
            best = f
    return best


RX = {k: re.compile(p) for k, p in (
    ("sc", r"^TESTRUN sec\t[^\t]+\t[0-9]+(\.[0-9]+)?(\t[0-9]+(\.[0-9]+)?)?$"), ("b", r"^== (?P<f>.*\S.*)"),
    ("x", r"^-- notrun (?P<f>.*\S.*)"), ("lf", r"^-- timeout (?P<f>.*\S.*)"), ("hf", r"^TESTRUN host\t(?P<f>[^\t]*\S[^\t]*)\t"),
    ("w", r"^TESTRUN (?P<k>wait|start)\t(?P<f>.*\S.*)"), ("e", r"^-- (?P<r>ok|FAIL) (?P<f>.*\S.*)"), ("n", r"^TESTRUN files=[0-9]+"))}


def logread(text):
    """testfails()'s read of the logs (each begun with a line \\x01): files, order (each log's files, in order),
    failed, limit, notrun and host, as its reduce leaves them."""
    s = {"files": set(), "order": [], "open": [], "failed": [], "notrun": set(), "host": set(), "limit": set()}
    for l in lines(text):
        logline(s, l, {k: r.search(l) for k, r in RX.items()})
    s["failed"] = [x for x in s["failed"] if x not in s["host"]]
    return s


def logline(s, l, m):
    """One line l of the logs read into s (m: the line's matches of RX), in the order testfails()'s reduce tries them."""
    if l == "\x01":
        s["order"].append([])
        s["open"].append([])
    elif m["sc"]:
        return
    elif m["b"]:
        b = m["b"]["f"]
        s["files"].add(b)
        if b not in s["order"][-1]:
            s["order"][-1].append(b)
        s["open"][-1].append(b)
    elif m["e"]:
        ended(s, m["e"]["f"], m["e"]["r"])
    elif not m["w"]:
        for k, t in (("x", "notrun"), ("lf", "limit"), ("hf", "host")):
            if m[k]:
                s[t].add(m[k]["f"])
                return


def ended(s, r, how):
    """A log's `-- ok <file>` or `-- FAIL <file>` line: the file it ends, named as testfails() names it."""
    f = named(r, s["open"][-1])
    if f is None:
        r = r.lstrip(" ")
        f = named(r, s["open"][-1]) or named(r, s["order"][-1]) or r.split(" ", 1)[0]
    s["files"].add(f)
    s["open"][-1] = [x for x in s["open"][-1] if x != f]
    if how == "FAIL" and f not in s["failed"]:
        s["failed"].append(f)


SP = r"[ \t\n\v\f\r]"


def kept(ls):
    """The lines of the output testfails() reads (its awk): result lines, == lines, stack frames, a YAML block's
    expected and actual values."""
    st = {"prev": "", "py": False, "deep": "", "blk": ""}
    return [l for l in ls if keep(l, st)]


def keep(l, st):
    """Whether the awk keeps the line l; st its state (the line before, in a Python traceback, in a YAML block)."""
    k = ("== " in l or re.match(SP + r"*(not ok |ok |✔|✖)", l) is not None or l.startswith("FAIL [")
         or re.fullmatch(r" *\.\.\.", l) is not None or (re.fullmatch(" *---", l) is not None and re.match(" *(not )?ok ", st["prev"]) is not None)
         or re.search(r"/[^():]*:[0-9]+:[0-9]+\)?(" + SP + r"*\{)?" + SP + "*$", l) is not None
         or re.match(SP + r'*File "/', l) is not None)
    if st["py"] and re.match(r"[^ \t\n\v\f\r]", l) and not l.startswith("Traceback "):
        k, st["py"] = True, False
    if re.match(SP + r'*File "/', l):
        st["py"] = True
    k = yamlkeep(l, st) or k or l.startswith("FAIL: ")
    st["prev"] = l
    return k


def yamlkeep(l, st):
    """The awk's part of a TAP YAML block: its expected and actual values, and the lines a block value spans."""
    k, blk = False, st["blk"]
    if st["deep"] != "":
        k = True
        if not l.startswith(st["deep"]):
            st["deep"] = ""
    if blk != "" and l in (blk + "expected:", blk + "actual:"):
        k, st["deep"] = True, blk + "  "
    if blk != "" and l.startswith(blk) and re.match("(expected|actual): ", l[len(blk):]):
        k = True
    if re.fullmatch(r" *\.\.\.", l):
        st["blk"] = ""
    if re.fullmatch(" *---", l) and re.match(" *not ok ", st["prev"]):
        st["blk"] = l[:-3]
    return k


def tapyaml(ls):
    """tapjq's tapyaml: a line in a TAP result's YAML block that reads as a result line gets "# " before it."""
    e, p, o = None, "", []
    for l in ls:
        if e is not None:
            if l == e:
                e = None
                o.append(l)
            else:
                o.append("# " + l if re.match(r"\s*((not )?ok |[✔✖] )", l) else l)
        else:
            if re.fullmatch(" *---", l) and re.match(" *(not )?ok ", p) and len(l) == len(p) - len(p.lstrip(" ")) + 5:
                e = l[:-3] + "..."
            o.append(l)
        p = l
    return o


def failcase(l):
    """testfails()'s failcase: the name of the case a failure line names, None for none."""
    m = re.match(r"FAIL \[(?P<c>[^\]]+)\]: ", l)
    if m:
        return m["c"]
    m = re.match(r"\s*not ok [0-9]+ (- )?(?P<c>.*\S)", l)
    if m:
        return re.sub(r"\\([\\#])", r"\1", m["c"])
    m = re.match(r"\s*✖ (?P<c>.+) \([0-9.]+ms\)$", l)
    return m["c"] if m else None


def took(ts, order):
    """testfails()'s $took: of each == line of a file two logs ran, the log it moves on."""
    st = [([-1] * len(order), [])]
    for t, (_, f) in enumerate(ts):
        nx = []
        for at, p in st:
            opts = [(at[:r] + [fs.index(f)] + at[r + 1:], p + [[t, r]]) for r, fs in enumerate(order) if f in fs and fs.index(f) > at[r]]
            nx += opts or [(at, p)]
        best = {}
        for at, p in sorted(nx, key=lambda x: x[0]):
            k = tuple(at)
            if k not in best or (-len(p), p) < (-len(best[k][1]), best[k][1]):
                best[k] = (at, p)
        st = list(best.values())
    p = min(st, key=lambda x: (-len(x[1]), x[1]))[1]
    return {t: r for t, r in p}


def caseless(ls, log):
    """Whether a case line of the output (no to-do or skipped one) falls where testfails() gives it the file "": before
    any == line of a file of the run (a run with no logs: any), as the run had no failed file it could be of."""
    order = log["order"]
    hs, pre, whole = heads(ls, order)
    cur, at = "", [-1] * len(order)
    for k, l in enumerate(ls):
        c = failcase(l)
        if (c and not re.match(r"\s*not ok .*# *(TODO|SKIP)", l, re.IGNORECASE) and not c.endswith("/")
                and ((cur == "") if not whole else all(x == 0 for x in pre[k]))):
            return True
        for r, i in hs[k]:
            if i > at[r]:
                cur, at[r] = order[r][i], i
    return False


def heads(ls, order):
    """testfails()'s $hs (of each line, the files it has a == line of, each as [log, place in the log]), $pre (how
    many of each log's first files have theirs, in order, before the line) and $whole (every file has its line)."""
    allf = [f for fs in order for f in fs]
    ts = [(k, f) for k, l in enumerate(ls) for piece in l.split("== ")[1:] for f in [named(piece, allf)] if f is not None]
    tk = took(ts, order) if any(sum(f in fs for fs in order) > 1 for _, f in ts) else {}
    hs = [[] for _ in ls]
    for t, (k, f) in enumerate(ts):
        rs = [r for r, fs in enumerate(order) if f in fs]
        for r in ([rs[0]] if len(rs) == 1 else [tk[t]] if t in tk else rs):
            hs[k].append((r, order[r].index(f)))
    p, pre = [0] * len(order), []
    for h in hs:
        pre.append(list(p))
        for r, i in h:
            if i == p[r]:
                p[r] += 1
    return hs, pre, p == [len(fs) for fs in order]


def runfails(f, wt):
    """testfails() of the run of the worktree wt, as far as NOTPASSED reads it: whether it names a file (or the file
    "") that did not pass, and whether a file's own time limit stopped one (ownLimit)."""
    try:
        logs = sorted(os.path.join(wt + ".testlog", n) for n in os.listdir(wt + ".testlog")
                      if os.path.isfile(os.path.join(wt + ".testlog", n)))
    except OSError:
        logs = []
    cmd = f.text("test.command") if os.path.isdir(wt + ".testlog") else ""
    log = logread(clean("".join("\n\x01\n" + (readtext(p) or "") for p in logs)))
    limit = log["limit"] - log["notrun"] - log["host"]
    if log["failed"] or (not log["files"] and cmd != ""):
        return True, bool(limit)
    ls = tapyaml(kept(lines(clean(readtext(wt + ".test") or ""))))
    return caseless(ls, log), bool(limit)


def firstfails(wt):
    """ownfails()'s part of the first try's record (<worktree>.first's failures): (whether it names a file that did
    not pass, whether its ownLimit names one); Bad where the shell's jq stops."""
    r = readjson(wt + ".first")
    p = r.get("failures") if isinstance(r, dict) and isinstance(r.get("failures"), dict) else {}
    fs = p.get("files") if p.get("files") not in (None, False) else []
    ol = p.get("ownLimit") if p.get("ownLimit") not in (None, False) else []
    if not isinstance(fs, (list, dict)) or not isinstance(ol, list):
        raise Bad("first")
    for x in each(fs):
        cs = x.get("cases") if isinstance(x, dict) else None
        if not isinstance(x, dict) or not (cs == [] or (isinstance(cs, (list, dict)) and all(y is None or isinstance(y, dict) for y in each(cs)))):
            raise Bad("first")
    return any(x.get("cases") == [] or len(x.get("cases")) > 0 for x in each(fs)), bool(ol)


def ownfailed(f, wt):
    """ownfailed(): the run of wt has a failure to fix so far, in this run or in its first try."""
    try:
        pf, pl = firstfails(wt)
    except Bad:
        return False
    rf, rl = runfails(f, wt)
    return rf or rl or pf or pl


def stuckstep(c, ls):
    """stuckcard <card> any: the step of the open card whose worktree line names its process, as `read -r _ s _` reads
    it from the line stuckcard() prints; None when it prints none. It reads past the start line of a fit or a lint run,
    which begins no step of the engine's (STEPLINE, lib/records.sh)."""
    ls = [x for x in ls if x.get("card") == c and x.get("step") != "push"
          and not (x.get("step") == "start" and x.get("of") in ("fit", "lint"))]
    w = [x for x in ls if (x.get("step") == "worktree" or (x.get("step") == "start" and x.get("of") == "split"))
         and isnum(x.get("pid")) and isinstance(x.get("started"), str)]
    if not w or any(x.get("step") in (*ENDED, "pushed") for x in ls):
        return None
    w, z = w[-1], ls[-1]
    zs = z.get("step")
    s = (z.get("of") if zs == "start" else "review" if zs in ("build", "fix", "rebase") else "build" if zs == "brief"
         else ("test" if z.get("result") == "GO" else "fix") if zs == "review" else ("fix" if z.get("result") == "fail" else "land")
         if zs in ("test", "github") else zs)
    try:
        fields = [tsv(v) for v in (w["pid"], w["started"], s, z.get("time"))]
    except Bad:
        return None
    # IFS=$'\t' read -r p t s at: tabs are whitespace to read, so an empty field is passed over.
    got = [x for x in "\t".join(fields).split("\t") if x]
    p, t, s = (got + ["", "", ""])[:3]
    how = "gone" if not procs.alive(p, t) else "stopped" if procs.stopped(p) else "running"
    return f"{p} {s} {how}".split()[1]


def tsv(v):
    """One field of jq's @tsv."""
    if v is None:
        return ""
    if isinstance(v, bool):
        return "true" if v else "false"
    if isinstance(v, str):
        return v.replace("\\", "\\\\").replace("\t", "\\t").replace("\n", "\\n").replace("\r", "\\r")
    if isnum(v):
        return tostring(v)
    raise Bad("@tsv")


def interp(v):
    """jq's "\\(v)"."""
    return v if isinstance(v, str) else tostring(v) if v is not None else "null"


def shutends(c, s, ls):
    """shutends <card> <step>: shut ends the card in that step (not a land step that waits for no room under the cap,
    nor one that has begun filing)."""
    ls = [x for x in ls if x.get("card") == c]
    if not ls:
        return False
    st = [x for x in ls if x.get("step") == "start"]
    q = g(st[-1], "of") if st else None
    z = ls[-1]
    w = (z.get("waitFor") if z.get("waitFor") not in (None, False) else "none") if z.get("step") == "start" else "none"
    text = f"{interp(ls[0].get('issue'))} {interp(q if q not in (None, False) else 'none')} {interp(w)}".split("\n")[0]
    n, q, w = (text.split(None, 2) + ["", "", ""])[:3]
    if not re.fullmatch("[0-9]+", n):
        return False
    return not ((s == "land" and w.rstrip() != "cap") or q == "file")


def acts(f, cs):
    """actsnap() of the card lines cs (objects): each open card's commands, in the order of its id."""
    by = {}
    for x in cs:
        by.setdefault(x.get("card"), []).append(x)
    out = {}
    for c in sorted(k for k in by if isinstance(k, str)):
        ls = by[c]
        if any(x.get("step") in ENDED for x in ls):
            continue
        a = []
        if skiprun(c, ls, f.cards):
            a.append("land")
            if ownfailed(f, os.path.join(f.cards, c)):
                a.append("fix")
        if githubwait(ls):
            a.append("github")
        s = stuckstep(c, ls)
        if s is not None and shutends(c, s, ls):
            a.append("shut")
        out[c] = a
    return out


def keptacts(cs):
    """snapacts() (commands/snapshot.sh) of the card lines cs (objects): of each card, {shut, test, github, begun}, by the
    build's own rules. shut: stuckstep() gives a step and shutends() lets shut end it there. test: testbegun().
    github: githubwait().
    begun: begun() (snapbelt.py) of its lines; a wait for its seat's CLI, which only its live record names, shows
    from the next build."""
    from .snapbelt import begun
    by = {}
    for x in cs:
        if isinstance(x.get("card"), str):
            by.setdefault(x["card"], []).append(x)
    out = {}
    for c, ls in by.items():
        s = stuckstep(c, ls)
        out[c] = {"shut": s is not None and shutends(c, s, ls), "test": testbegun(ls), "github": githubwait(ls), "begun": begun({}, ls)}
    return out


def endedrows(changed, st, kept, now, args):
    """Run the build's belt rules on just the changed cards, without asking the tracker or building history."""
    from .. import rowsview
    from . import (
        control,
        health,
        healthin,
        healthrun,
        parts,
        records,
        rowsio,
        snapbelt,
        snapopen,
    )
    from .assemble import closewait, ftcards
    from .facts import Facts, parse
    from .issues import snapissues
    from .release import relbodies
    from .snapdefs import Snap

    f = Facts(st, parse(args))
    ctl = control(f.path("CONTROL"), os.path.join(f.code, "lib", "control-defaults.json"), records.ctlfacts(f))
    running = healthin.pushing(f, f.clock())
    last = healthin.pushlast(f)
    for key, value in (("PUSHING", running), ("PUSHLAST", last)):
        try:
            stamp = os.stat(f.path(key)).st_mtime
        except FileNotFoundError:
            continue
        if value is None:
            raise ValueError(f"{f.path(key)}: invalid push record")
        if key == "PUSHING":
            from .jqv import todate
            running["updated"] = todate(stamp)
    ahead, nt, last, has_base = healthrun.pushes(f, ctl, last)
    pending = health.unpushed(changed, set(ahead))
    ctx = {key: g(kept, "health", key) for key in ("loop", "state", "only")}
    with records.redheld(f) as raw_red:
        red = records.redpush(raw_red)
        old = healthrun.healthlines(records.ask(st, [("lines", ["retried"])])[0]) if red else []
        fixctx = {**ctx, "ctl": ctl, "recheck": healthrun.fixrecheck(f), "starts": healthrun.shutstarts(f)}
        error = health.pusherror(changed, old, set(ahead), red, fixctx)
    ahead_count = len(ahead) if has_base else None
    push = healthrun.pushcards(f, changed, running, nt)
    if push is not None:
        del push["base"]
        push["ahead"] = ahead_count
    previous = g(kept, "health", "unpushed") or []
    names = {x["card"]: x["name"] for x in previous if x.get("name")}
    names.update(health.names(changed, old))
    lp, lm = healthrun.landprs(f)
    current = health.withnames({"ahead": ahead_count, "unpushed": pending, "pushing": push, "pushLast": last,
                                "landingPr": health.landingpr(changed, lp), "landingMerged": health.landingmerged(changed, lm),
                                "pushError": healthrun.pushcards(f, changed, error, nt),
                                **healthrun.latepush(f, ctl, running, pending, red, changed, old, fixctx, f.clock()),
                                **health.pushfailures(changed, pending)}, names)
    health.pushtitles(current, changed, old, previous)
    ft_cards = ftcards(f)
    ft_last = g(kept, "fullTest", "last")
    cases = ft_last.get("cases") if isinstance(ft_last, dict) else None
    ft_cases = None
    if isinstance(cases, list) and ft_cards is not None:
        ft_lines = changed
        if any(
            isinstance(c, dict)
            and not (isinstance(c.get("issue"), int) and not isinstance(c.get("issue"), bool) and c.get("issue") > 0)
            and isinstance(c.get("card"), str) and c["card"].strip()
            for c in cases
        ):
            from ..views import records as read_records
            try:
                with open(os.path.join(f.st, "archive", "ended.jsonl"), "rb") as ef:
                    ft_lines = read_records(ef.read()) + changed
            except FileNotFoundError:
                pass
        ft_cases = parts.mark_cases(cases, cards=ft_cards, card_lines=ft_lines)
    from .snapneeds import pushitem
    _, yes, lintyes = f.names()
    result = {"pushNow": current, "pushRows": pushitem({**current, **ctx}, ctl, (yes, lintyes))}
    if len(health.pushtries(changed, pending)) > 1:
        # pushLate then turns on the clock, the release lock and the push worker's hold: snapupdate() keeps no such result.
        result["pushTimed"] = True
    if ft_cases is not None and ft_cases != cases:
        result["ftCases"] = ft_cases
        result["ftRun"] = {k: ft_last.get(k) for k in ("time", "started", "sha", "id")}
    if not now.get("ended"):
        return result
    wait = closewait(f)
    if wait is None:
        raise ValueError(f"{f.pack}: closeWait does not read")
    consts = rowsio.consts(f, yes, lintyes)
    changed = [x for x in changed if x["card"] in now["ended"]]
    rows = [r for r in rowsview.rows(changed, consts) if r["result"] != ""]
    hs = {"time": f.clockstr(), **current}
    op = g(kept, "open", "issues")
    iss = None if op is None else [{"number": x["issue"]} for x in op if x["issue"] not in now["endClosed"]]
    s = Snap({"hs": hs, "control": ctl, "all": [rows, []], "max": consts["max"], "iss": iss, "wait": wait,
              "tt": {"tac": {}, "tid": {}}, "ow": f.get("owners") or [], "fu": f.text("labels.followup"),
              "builtl": f.text("labels.built"), "prio": f.get("labels.priorities"), "nobenefit": f.o["nobenefit"],
              "shuts": consts["shut"], "soff": [], "rb": relbodies(f, ctl)})
    belt = {r["card"]: {"step": snapbelt.stepof(r, True, None), "stepAt": r["stepAt"], "landed": True,
                        "track": s.track(r, s.perr)} for r in s.c if snapopen.pending(r)}
    off = {r["issue"] for r in rows if r["card"] not in belt}
    off.intersection_update(x["number"] for x in iss or [])
    held = []
    if off:
        # The kept summary lacks bodies and sub-issues. snapacts supplies the local feed, so this cannot ask the tracker.
        feed = snapissues(f)
        if feed is None:
            raise ValueError(f"{f.github}: cannot read the open issues for the kept snapshot")
        held = [dict(snapopen.heldrow(s, x, {}, g(ctl, "held") or []), since=hs["time"]) for x in feed if x["number"] in off]
    current["unpushed"] = health.withnames(current["unpushed"], {r["card"]: r["name"] for r in rows})
    return {"endBelt": belt, "endHeld": held, "endCounts": {str(h["issue"]): snapopen.heldcount(h) for h in held},
            **result}


if __name__ == "__main__":  # snapacts() (commands/snapshot.sh) runs it by PYMOD: the card lines on stdin, one a line
    import sys

    from ..views import enc, records
    got = records(sys.stdin.buffer.read())
    with open(sys.argv[2], encoding="utf-8") as stream, open(3, encoding="utf-8") as now:
        changes = json.load(now) or {}
        ids = set(changes.get("lines", []))
        out = {"acts": keptacts([x for x in got if x["card"] in ids])}
        out.update(endedrows(got, sys.argv[1], json.load(stream), changes, sys.argv[3:]))
    print(enc(out))

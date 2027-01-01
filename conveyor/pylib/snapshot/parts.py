# SPDX-License-Identifier: Apache-2.0
"""The snapshot's smaller parts (assemble.py), each as the shell and jq of lib/snapshot.sh made it: the prices
(dashboard_limit.py card_costs), the files and screenshots of each card waiting for the owner's yes, the cards whose
branch is on main (branchon()) and the landed commits main lacks (offmain(), lib/lane.sh), the three days, the whole
test's failure, the engine's refused commit, the flaky cases, the test rules' burst, the models with no price and their
notes (foremandir()), the full test suite, the Rules presets (presetlist()) and the split settings; and the kept parts
of the Tests page (snappart(), snapkeys())."""
import contextlib
import datetime
import fcntl
import json
import os
import re
import subprocess
import time

from .. import hostprices
from ..control import presets as presetmod
from ..foreman.context import filed_note
from ..rowsview import filingfail
from ..summaries import PRICE_LOCK
from ..views import Num, enc
from . import healthin, testfiles
from .cards import followup as isfollowup
from .facts import (
    PackError,
    jsonlines,
    readjson,
    readtext,
    research_reports,
    research_worktree,
    writeatomic,
)
from .jqv import alt, fromdate_or, jcmp, loads, localmidnight, sort_by, todate, unique
from .linesum import sha
from .release import suiteprog
from .rellimit import fixlist
from .testhist import fromstart, jsonl

PARTS = "snapparts"


def git(f, *args, data=None, timeout=60):
    try:
        r = subprocess.run(["git", *args], capture_output=True, input=data, timeout=timeout, cwd=f.main, check=False,
                           stdin=None if data is not None else subprocess.DEVNULL)
    except (OSError, subprocess.TimeoutExpired):
        return None
    return r.stdout.decode("utf-8", "surrogateescape") if r.returncode == 0 else None


def pk(f, k, d=None):
    try:
        v = f.get(k)
    except PackError:
        return d
    return d if v is None or v == "" else v


def researchwt(f):
    """researchwt(): the research lane's worktree of this project, "" with none."""
    return research_worktree(f.host, f.main, f.home)


REPORT_HEAD = 4096  # the bytes of a report read for its title
REPORT_FOUND = 600  # the most characters of what a report found
INDEX_MAX = 1 << 20  # the bytes read from each report index


def reportindex(root, folder):
    """{report path from the worktree: what it found} of INDEX.md, whose lines the research lane writes as
    "<date> <path> <what it found, in one line>" (lanes/research.sh), the path from the worktree or the index folder; a
    line of another shape says nothing. {} with no index."""
    out = {}
    with contextlib.suppress(OSError), open(os.path.join(root, "INDEX.md"), encoding="utf-8", errors="replace") as fh:
        for ln in fh.read(INDEX_MAX).splitlines():
            w = ln.strip().lstrip("-* ").split(None, 2)
            if len(w) == 3 and re.fullmatch(r"\d{4}-\d\d-\d\d", w[0]) and w[1].endswith(".md"):
                out[w[1] if w[1].startswith(folder + "/") else f"{folder}/{w[1]}"] = w[2].strip()[:REPORT_FOUND]
    return out


def reports(f):
    """researchReports: the research lane's reports, each .md file under reports/ of its worktree (researchwt()) but
    its old and current indexes; newest first (by time, then path), every one, as Start plan offers no other way to pick one: {path, from the
    worktree; title, its first "# " line, "" with none; found, its line of the index (reportindex()), only when the
    index has one}. The planner runs in a worktree of main, which has no report, so found is what a brief can carry of
    it. A link is left out, as a lane writes only files. None with no research lane or no reports/ folder."""
    rw = researchwt(f)
    folder = research_reports()
    old = os.path.dirname(folder)
    root = os.path.join(rw, old) if rw else ""
    if not root or not os.path.isdir(root) or os.path.islink(root):
        return None
    current = os.path.join(rw, folder)
    found, index = [], {}
    for d, _, names in os.walk(root):
        if d in (root, current) and "INDEX.md" in names:
            names.remove("INDEX.md")
            if not os.path.islink(os.path.join(d, "INDEX.md")):
                index.update(reportindex(d, os.path.relpath(d, rw)))
        for n in names:
            p = os.path.join(d, n)
            if n.endswith(".md") and not os.path.islink(p):
                with contextlib.suppress(OSError):
                    found.append((os.path.getmtime(p), os.path.relpath(p, rw)))
    out = []
    for _, rel in sorted(found, key=lambda x: (-x[0], x[1])):
        title = ""
        with contextlib.suppress(OSError), open(os.path.join(rw, rel), encoding="utf-8", errors="replace") as fh:
            title = next((ln[2:].strip()[:200] for ln in fh.read(REPORT_HEAD).splitlines() if ln.startswith("# ")), "")
        out.append({"path": rel, "title": title, **({"found": index[rel]} if index.get(rel) else {})})
    return out


def research_prices(f):
    rw = researchwt(f)
    if rw:
        return {"worktree": rw, "projects": os.path.join(f.home, ".claude", "projects")}


def lane_path(f):
    # Research sessions have no card steps in state.db.
    return os.path.join(f.st, "lane-transcripts.json")


def priced(f, rows, *, lane_counts=None):
    """The cards priced, the prices part and whether the price table ran."""
    since = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(int(f.clock() - 30 * 86400)))
    try:
        pp = healthin.prices(f)
        part = {"prices": pp, "since": since}
        if lane_counts is None and (research := research_prices(f)):
            part["research"] = research
        cards = [{**r, "steps": [dict(s) for s in r.get("steps") or []],
                  **({"live": dict(r["live"])} if isinstance(r.get("live"), dict) else {})} for r in rows]
        with PRICE_LOCK:
            out = healthin.dashboard(f).card_costs({**json.loads(enc(part)), "cards": cards},
                                                   lane_path=lane_path(f) if lane_counts is None else None,
                                                   lane_counts=lane_counts)
        # Keep the price table's JSON spelling (1.0 versus 1) in HISTORY and its checksum.
        for card in cards:
            for item in (card, *card["steps"], card.get("live")):
                if isinstance(item, dict) and type(item.get("usd")) is float:
                    item["usd"] = Num(str(item["usd"]))
    except (OSError, ValueError, TypeError, KeyError, AttributeError):
        return [_unpriced(r) for r in rows], None, False
    rm = pk(f, "lanes.research.model", "")
    table = out.get("table") or {}
    pr = {"builtIn": [{"model": k, "input": v[0], "output": v[1], "cacheRead": v[2],
                       "cacheWrite": v[3] if len(v) > 3 and v[3] is not None else v[0] * 1.25} for k, v in table.items()],
          "aliases": out.get("aliases"), "overrides": hostprices.parted(pp)[0], "names": out.get("names"), "seen": out.get("seen"),
          "research": rm or None, **pricelists(f, pp)}
    return cards, pr, True


def pricelists(f, pp):
    """What Model prices and the 7-day limit (limit_prices(), .claude/scripts/dashboard_limit.sh) need beside the prices
    in force (pp): repo, the project they are in force in; was, pp's history (hostprices.HISTORY); machine, the
    machine's list, with its own history machineWas, when pp is not that list; packs, {project: its pack's prices}, of
    every project of the host file whose pack has some; packsUnread, why another project's pack did not read."""
    (_, was), own, alone = hostprices.parted(pp), healthin.packprices(f), hostprices.inforce(f.host, {}, None)
    mine, minewas = hostprices.parted(alone)
    try:
        others, bad = hostprices.packs(f.host, f.main)
        unread = [f"{r}: {why}" for r, why in bad]
    except (OSError, ValueError, TypeError) as exc:
        others, unread = {}, [str(exc)]
    packs = {**others, **({f.repo: own} if own else {})}
    return {"repo": f.repo, **({"was": was} if was else {}), **({"machine": mine} if alone != pp else {}),
            **({"machineWas": minewas} if alone != pp and minewas else {}), **({"packs": packs} if packs else {}),
            **({"packsUnread": unread} if unread else {})}


def _unpriced(r):
    r = {**r, "usd": None, "steps": [{**s, "usd": None} for s in r.get("steps") or []]}
    if r.get("live"):
        r["live"] = {**r["live"], "usd": None}
    return r


def landable(f, rows):
    """Only the blocked card's own patch and review can authorize a landing retry."""
    out = []
    for r in rows:
        c, k = r.get("card"), r.get("kept")
        if r.get("step") != "blocked" or filingfail(r) or not isinstance(c, str) or not isinstance(k, str):
            continue
        if not c or "/" in c or not k.startswith("kept/") or ".." in k.split("/"):
            continue
        folder = os.path.join(f.st, k)
        patch = os.path.join(folder, c + ".patch")
        try:
            size = os.path.getsize(patch)
        except FileNotFoundError:
            continue
        if not size or not os.path.isfile(patch):
            continue
        for root in (f.cards, folder):
            review = readtext(os.path.join(root, c + ".review"))
            if review:
                if review.rstrip(" \t\n").split("\n")[-1] in ("VERDICT: GO", "VERDICT: NO-GO"):
                    out.append(c)
                break
    return out


def yespaths(f, yes):
    """paths: each card waiting for the owner's yes, with every file its kept patch changed (300 characters each)."""
    out = {}
    for c, k in yes:
        p = os.path.join(k, f"{c}.patch")
        if not os.access(p, os.R_OK):
            continue
        t = git(f, "apply", "--numstat", "-z", p)
        if t is None:
            continue
        fs = ["\t".join(x.split("\t")[2:])[:300] for x in t.split("\0") if x != ""]
        if fs:
            out[c] = fs
    return out


def yesshots(f, yes):
    """shots: each such card's kept screenshots and the hash of its kept patch now, with the base commit of their
    Before screenshots (baseCommit) or why none were taken (beforeError), when its pack asks for them."""
    out = {}
    for c, k in yes:
        s = readjson(os.path.join(k, "shots", "shots.json"))
        if not isinstance(s, dict):
            continue
        h = (git(f, "hash-object", "--", os.path.join(k, f"{c}.patch")) or "").strip()
        kept = {"patch": s.get("patch"), "shots": s.get("shots")}
        kept.update({x: s[x] for x in ("baseCommit", "beforeError") if isinstance(s.get(x), str)})
        out[c] = {"patch": h or None, "shots": kept}
    return out


def branch(f):
    return f.o.get("branch") or pk(f, "defaultBranch", "")


FUMAX = 50  # the held follow-ups whose file one build reads on main
WHERE = re.compile(r"^Where:[ \t]*(\S+)", re.MULTILINE)


def fufiles(f, es):
    """queue.cards' fileChanged: {card id: {file, commit, date}} for each held review follow-up of the cards record (es)
    whose file, the path of its body's first `Where:` line (less a `:<line>` end), has a commit on main since the
    card's time: one `git log -1` a card, the FUMAX oldest. No entry for a card with no `Where:` line, a time that
    does not read, no such commit, or a path git does not list on main (one more read, `git cat-file -e`, only after a
    commit: a file main deleted has a commit but no file to check)."""
    br = branch(f)
    held = [x for x in es or [] if isinstance(x, dict) and x.get("held") is True and isfollowup(x)
            and isinstance(x.get("id"), str) and isinstance(x.get("time"), str) and fromdate_or(x["time"]) is not None]
    out = {}
    for x in sort_by(held, lambda x: fromdate_or(x["time"]))[:FUMAX] if br else []:
        m = WHERE.search(x["body"]) if isinstance(x.get("body"), str) else None
        path = re.sub(r":[0-9][0-9,-]*$", "", m.group(1)) if m else ""
        if not path:
            continue
        since = todate(fromdate_or(x["time"]))
        lg = (git(f, "--literal-pathspecs", "log", "-1", "--format=%H %ct", f"--since={since}", f"refs/heads/{br}", "--", path)
              or "").split()
        if len(lg) == 2 and lg[1].isdigit() and git(f, "cat-file", "-e", f"refs/heads/{br}:{path}") is not None:
            out[x["id"]] = {"file": path, "commit": lg[0], "date": todate(int(lg[1]))}
    return out


def onmain(f, rows, ended):
    """(onmain, the landed commits of the cards of issue 0 main lacks): the blocked land-branch cards whose branch's
    change main holds, and soff (offmain()) of the landed lines of rows and of the ended list's records (ended), as
    testpick() gives offlanded() both (lib/testaction.sh)."""
    mc = (git(f, "rev-parse", "-q", "--verify", f"refs/heads/{branch(f)}^{{commit}}") or "").strip()
    mt = (git(f, "rev-parse", "-q", "--verify", f"{mc}^{{tree}}") or "").strip() if mc else ""
    if not mt:
        return [], []
    on, landed0 = [], []
    for r in rows:
        if r.get("issue") != 0:
            continue
        x = r.get("x") or {}
        if r.get("step") == "landed" and isinstance(r.get("sha"), str):
            landed0.append(r["sha"])
        elif r.get("step") == "blocked" and isinstance(x.get("branch"), str) and _on(f, r, mc, mt):
            on.append(r["card"])
    landed0 += [r["sha"] for r in ended if isinstance(r, dict) and r.get("issue") == 0 and r.get("step") == "landed"
                and isinstance(r.get("sha"), str)]
    return on, offmain(f, mc, landed0) if landed0 else []


def _on(f, r, mc, mt):
    x, c = r.get("x") or {}, r.get("card")
    tip = (git(f, "rev-parse", "-q", "--verify", f"refs/heads/{x['branch']}^{{commit}}") or "").strip()
    if not tip:
        return False
    if git(f, "merge-base", "--is-ancestor", tip, mc) is not None:
        base = x.get("base") if isinstance(x.get("base"), str) else ""
        k = r.get("kept") if isinstance(r.get("kept"), str) else ""
        if not base and k:
            base = (readtext(os.path.join(f.st, k, f"{c}.base")) or "").rstrip("\n")
        return tip == mc or (bool(base) and branchon(f, tip, base))
    t = git(f, "merge-tree", "--write-tree", mc, tip)
    return t is not None and t.split("\n", 1)[0] == mt


def branchon(f, tip, base):
    """branchon(): main still holds the change the branch at tip made on base."""
    if not re.fullmatch(r"[0-9a-f]{40}([0-9a-f]{24})?", base):
        return False
    t = git(f, "merge-tree", "--write-tree", f"{base}^{{commit}}", tip)
    land = t.split("\n", 1)[0] if t else ""
    if not land:
        return False
    d = ["diff", "-U0", "-M", "--no-ext-diff", "--no-textconv", "--no-color", "--src-prefix=a/", "--dst-prefix=b/"]
    br, mn = git(f, *d, f"{base}^{{commit}}", land), git(f, *d, land, f"refs/heads/{branch(f)}")
    if br is None or mn is None:
        return False
    from .onmain import held
    return held(br, mn)


def offlanded(f, shas):
    """The server's off list: of shas, those main does not hold (offmain()); [] when main cannot be read."""
    mc = (git(f, "rev-parse", "-q", "--verify", f"refs/heads/{branch(f)}^{{commit}}") or "").strip()
    return offmain(f, mc, shas) if mc and shas else []


def offmain(f, mc, shas):
    ids = list(dict.fromkeys(s for s in shas if re.fullmatch(r"[0-9a-f]{40}|[0-9a-f]{64}", s)))
    if not ids:
        return []
    t = git(f, "cat-file", "--batch-check=%(objectname) %(objecttype)", data="".join(i + "\n" for i in ids).encode())
    if t is None:
        return []
    miss = [y.split()[0] for y in t.split("\n") if y and y.split()[-1] != "commit"]
    rest = [i for i in ids if i not in miss]
    off = git(f, "rev-list", "--stdin", f"^{mc}", data="".join(i + "\n" for i in rest).encode()) if rest else ""
    if off is None:
        return []
    return [s for s in miss + off.split() if re.fullmatch("[0-9a-f]+", s)]


def days(t):
    """(day, since, prev, t0d, t0w, t0p): the local day of t, 6 and 13 days before, and their midnights."""
    d = datetime.date.fromtimestamp(t)
    w, p = d - datetime.timedelta(days=6), d - datetime.timedelta(days=13)
    return d.isoformat(), w.isoformat(), p.isoformat(), localmidnight(d), localmidnight(w), localmidnight(p)


def maintest(f, issues):
    if not pk(f, "test.main"):
        return None
    v = readjson(f.path("MAINTEST"))
    fl = v.get("fail") if isinstance(v, dict) else None
    if not isinstance(fl, dict):
        return None
    if fl.get("issue") is None or issues is None or any(x.get("number") == fl["issue"] for x in issues):
        return fl
    return None


def engrefused(f):
    follow = pk(f, "plugin.follow")
    v = readjson(f.engine) if follow else None
    r = v.get("refused") if isinstance(v, dict) else None
    if getattr(f, "ignored", None):
        commit = v.get("commit") if isinstance(v, dict) else pk(f, "plugin.commit")
        reason = "Conveyor ignores unknown pack fields " + ", ".join(f.ignored) + "."
        if commit and commit != f.o.get("own"):
            reason += f" The project uses Conveyor commit {commit}."
        if not isinstance(r, dict):
            return {"commit": commit, "reason": reason, "since": None, "packNotice": True}
        r = {**r, "reason": f"{r.get('reason')} {reason}"}
    return {"commit": r.get("commit"), "reason": r.get("reason"), "since": r.get("since")} if isinstance(r, dict) else None


def wholefailed(f):
    """wh: each parent whose whole-feature review did not run (its last line in whole.jsonl, WHOLE of lib/paths.sh, has
    result failed: wrlocked(), lib/whole.sh), as Needs you lists it: {issue, title, since, time}; [] for none. A line
    that is not an object with a number issue is not read."""
    last = {}
    for x in jsonlines(os.path.join(f.st, "whole.jsonl")):
        if isinstance(x, dict) and isinstance(x.get("issue"), int) and not isinstance(x.get("issue"), bool):
            last[x["issue"]] = x
    return [{"issue": n, "title": f"The whole-feature review of #{n} did not run: {alt(x.get('reason'), 'no reason was kept')}",
             "since": x.get("time"), "time": x.get("time")} for n, x in last.items() if x.get("result") == "failed"]


def dropped(f):
    """hd: each issue whose hold was ever dropped (a line {at, issue, by} in holds-dropped.jsonl, HOLDLOG of
    lib/paths.sh: holdlog(), lib/control.sh), as needsask.sh reads it for released since; [] for none. A line that is
    not an object with a number issue is not read."""
    return unique([x["issue"] for x in jsonlines(os.path.join(f.st, "holds-dropped.jsonl"))
                   if isinstance(x, dict) and isinstance(x.get("issue"), int) and not isinstance(x.get("issue"), bool)])


def flaky(f, ht, issues, defs, refs, ctl, removed=()):
    """fl: each flaky case of the FLAKY_DAYS to the health time or kept off, its card count, issue and the files it counts for.
    cards counts only the entries a card's test step added that the Tests page can fix (fixable(), panels/tests.js):
    not flakycard()'s (a note: the case's verdict is card), none before the Test history start (ctl's testsFrom,
    as the Tests page counts its failures from it, fromstart()), and none for a file the Tests page marks removed."""
    st = alt(ctl.get("testsFrom") if isinstance(ctl, dict) else None, "")
    rem = set(removed)
    v = readjson(os.path.join(f.st, "flaky.json"))
    if not isinstance(v, dict):
        return []
    fd = [x for x in (v.get("filed") if isinstance(v.get("filed"), list) else []) if isinstance(x, dict)]
    es = [x for x in (v.get("entries") if isinstance(v.get("entries"), list) else []) if isinstance(x, dict) and isinstance(x.get("case"), str)]
    out = []
    # A filed case with no entry left counts too: flakyoff() (lib/flaky.sh) keeps it off while its issue is open, and
    # Put back (putBack(), parts/tests-runs.js) must name each case its issue holds.
    for c in sorted({x["case"] for x in es} | {x["case"] for x in fd if isinstance(x.get("case"), str)}):
        grp = [x for x in es if x["case"] == c]
        last = ([x for x in fd if x.get("case") == c] or [{}])[-1]
        n, at = last.get("issue"), last.get("closedAt") if isinstance(last.get("closedAt"), str) else None
        one = re.search(r"^.+?: .+$", c) is not None
        q = [x for x in grp if x.get("card") is None or x.get("note") is None]
        closed = isinstance(issues, list) and n is not None and not any(x.get("number") == n for x in issues)
        w = [x for x in grp if (fromdate_or(x.get("time")) or 0) > ht - f.flakydays * 86400]
        off = (one and q != []) if n is None else (one and at is not None and any(jcmp(x.get("time"), at) > 0 for x in q)) if closed else True
        fs = testfiles.caseowners(defs, refs, c)
        cards_ = 0 if any(x in rem for x in fs) else sum(isinstance(x.get("card"), str) and x.get("note") is None and fromstart(st, x) for x in w)
        o = {"case": c, "count": len(w), "cards": cards_, "issue": n, "files": fs, "closed": closed, "off": off}
        if o["count"] > 0 or o["off"]:
            out.append(o)
    return sort_by(out, lambda o: [-o["count"], o["case"]])


def testrulesburst(f):
    v = readjson(os.path.join(f.st, "testrules.json"))
    if not isinstance(v, dict) or v.get("on") is not True or not isinstance(v.get("burst"), dict):
        return None
    return {"time": v.get("time"), "matched": v["burst"].get("matched"), "cap": v["burst"].get("cap")}


NOPRICE = re.compile(r" · No built-in price for (?P<m>[^ :]+): ")
REPEATNOTE = re.compile(r" · Repeated block: (?P<s>.+?) \([0-9]+ cards in [0-9]+ days\): ")  # repeatnote(), lib/repeats.sh


def noprice(f):
    """(np, pnm): the models serve's last look found with no price, less those the prices in force price now (a price
    saved from another project, while this one's loop does not run), and the models of its notes."""
    v = readjson(os.path.join(f.st, "noprice.json"))
    if not isinstance(v, dict):
        return None, []
    m = [x for x in v.get("missing") if isinstance(x, str)] if isinstance(v.get("missing"), list) else []
    if m:
        dash, inforce = healthin.dashboard(f), healthin.prices(f)
        with PRICE_LOCK:
            m = dash.unpriced({"prices": inforce, "models": m})
    ns = [x for x in v.get("notes") if isinstance(x, str) and x.startswith("- ")] if isinstance(v.get("notes"), list) else []
    return ({"models": m} if m else None), [mm["m"] for mm in (NOPRICE.search(x) for x in ns) if mm]


def foremandir(f):
    h = readjson(f.host)
    m = None
    if isinstance(h, dict) and isinstance(h.get("records"), list) and isinstance((h.get("foreman") or {}).get("groups"), list):
        rs, gs = [r for r in h["records"] if isinstance(r, dict)], h["foreman"]["groups"]
        flat = [x for g in gs if isinstance(g, list) for x in g]
        if all(isinstance(g, list) and all(isinstance(x, str) for x in g) for g in gs) and len(flat) == len(set(flat)):
            g = next((g for g in gs if f.repo in g), None)
            for n in g or []:
                m = next((r.get("main") for r in rs if r.get("repo") == n and isinstance(r.get("main"), str)), None)
                if m:
                    break
    if m and os.path.isdir(m) and not os.path.samefile(m, f.main):
        env = {k: v for k, v in os.environ.items() if k != "CONVEYOR_CARDS"}
        try:
            r = subprocess.run(["bash", os.path.join(f.code, "conveyor.sh"), "state-dir"], capture_output=True, text=True,
                               env={**env, "CONVEYOR_MAIN": m}, stdin=subprocess.DEVNULL, timeout=60, check=False)
        except (OSError, subprocess.TimeoutExpired):
            return None
        s = r.stdout.strip()
        return os.path.join(s, "foreman") if r.returncode == 0 and s else None
    return os.path.join(f.st, "foreman")


def notes(d, pnm):
    """(pn, the notes file): the plugin problem notes for the models with no price, the models filed, and the open
    repeated-block notes (repeats) whose signature no filed line names."""
    pn = {"notes": [], "filed": [], "repeats": []}
    if not d:
        return pn, ""
    bugs, noted = readtext(os.path.join(d, "plugin-bugs.md")), readtext(os.path.join(d, "noprice-noted"))
    if not bugs and not noted:
        return pn, os.path.join(d, "plugin-bugs.md")
    ls = [x for x in (bugs or "").split("\n") if x.startswith("- ")]
    filed = filed_note()

    def mod(x):
        m = NOPRICE.search(x)
        return m["m"] if m else None
    fl = [mod(x) for x in ls if filed.search(x) and mod(x)]
    op = [mod(x) for x in ls if not filed.search(x) and mod(x)]
    ns = [x for x in ls if not filed.search(x) and mod(x) is not None and mod(x) in pnm and mod(x) not in fl]
    kk = [x for x in (noted or "").rstrip("\n").split("\n") if re.fullmatch(r"(claude|gpt)-[A-Za-z0-9._\[\]-]+", x) and x not in op]

    def sig(x):
        m = REPEATNOTE.search(x)
        return m["s"] if m else None
    rf = [sig(x) for x in ls if filed.search(x) and sig(x)]
    rs = [x for x in ls if not filed.search(x) and sig(x) is not None and sig(x) not in rf]
    return {"notes": ns, "filed": sorted(set(fl + kk)), "repeats": rs}, os.path.join(d, "plugin-bugs.md")


def commits_behind(f, sha):
    """Commits on the project branch after sha, or None when unavailable."""
    if not isinstance(sha, str) or not re.fullmatch(r"[0-9a-f]{7,64}", sha):
        return None
    br = branch(f)
    if not isinstance(br, str) or not br:
        return None
    n = (git(f, "rev-list", "--count", f"{sha}..refs/heads/{br}") or "").strip()
    return int(n) if n.isdigit() else None


def mark_cases(cases, cards=None, card_lines=None, open_nums=None):
    """Mark closed full-test cases: issue cases absent from open_nums, and issue-free cases whose Tests page fix card
    is missing or no longer open according to fixlist()."""
    if not isinstance(cases, list):
        return cases
    cards_by_id = {x["id"]: x for x in cards if isinstance(x, dict) and isinstance(x.get("id"), str)} \
        if isinstance(cards, list) and isinstance(card_lines, list) else None
    if open_nums is None and cards_by_id is None:
        return cases

    def mark(c):
        if not isinstance(c, dict):
            return c
        issue = c.get("issue")
        if isinstance(issue, int) and not isinstance(issue, bool) and issue > 0:
            if open_nums is not None and issue not in open_nums:
                return {**c, "closed": True}
            return c
        cid = c.get("card")
        if cards_by_id is not None and isinstance(cid, str) and cid.strip():
            entry = cards_by_id.get(cid.strip())
            if entry is None:
                return {**c, "closed": True}
            found = fixlist([], "", "", entry["id"], card_lines, [entry], [])
            if not (found and found[0].get("state") == "open"):
                return {**c, "closed": True}
            ids = [x for x in (found[0].get("ids") or []) if isinstance(x, str) and x]
            if any(x != cid.strip() for x in ids) and ids != c.get("ids"):
                return {**c, "ids": ids}
        return c

    return [mark(c) for c in cases]


def fulltest(f, issues=None, read_at=None, card_lines=None, cards=None):
    ft = pk(f, "test.full", "")
    p = f.path("FULLTEST")
    fr = None
    try:
        with open(p + ".lock", "a") as lk:
            try:
                fcntl.flock(lk, fcntl.LOCK_SH | fcntl.LOCK_NB)
            except BlockingIOError:
                v = readjson(p + ".running")
                fr = v if isinstance(v, dict) else None
    except OSError:
        pass
    # fulltest.sh keeps counts only as the first pass ends: until then they are in the live logs. Before suiteStarted,
    # those logs can be of an earlier run that was cut.
    if fr is not None and fr.get("counts") is None and fr.get("suiteStarted"):
        fr = {**fr, "counts": suiteprog(os.path.join(f.cards, "fulltest", "wt"))}
    t = (readtext(p) or "").rstrip("\n").split("\n")[-1]
    try:
        last = loads(t) if t else None
    except ValueError:
        last = None
    last = last if isinstance(last, dict) else None
    open_nums = {x.get("number") for x in issues if isinstance(x, dict)} if isinstance(issues, list) else None
    run_at = fromdate_or(last.get("time")) if isinstance(last, dict) else None
    list_at = fromdate_or(read_at) if read_at is not None else None
    fresh = list_at is not None and run_at is not None and list_at > run_at
    if last is not None and isinstance(last.get("cases"), list):
        updated = mark_cases(last["cases"], cards=cards, card_lines=card_lines,
                             open_nums=open_nums if fresh else None)
        if updated is not last["cases"]:
            last = {**last, "cases": updated}
    runs = wholeruns(f.cards)
    seen = {}

    def with_behind(run):
        if not isinstance(run, dict):
            return run
        s = run.get("sha")
        if s not in seen:
            seen[s] = commits_behind(f, s)
        n = seen[s]
        return {**run, "behind": n} if n is not None else run

    if runs:
        runs[0] = with_behind(runs[0])
    if last is not None:
        last = with_behind(last)
    return {"command": ft != "", "why": None if ft else "the pack names no full test suite (test.full)", "running": fr,
            "last": last, "runs": runs}


def wholeruns(cards, n=10):
    """The last n whole-suite runs of either starter (CARDS/suite-runs.jsonl, wholerun(), lib/fulltest.sh), newest
    first by their end (time): a run found dead is added when found, after runs that ended later than it. Of lines of
    one time, the last in the file comes first; a line that is not an object is left out, and a project with no file gets []."""
    rs = jsonl(readtext(os.path.join(cards, "suite-runs.jsonl")))
    return sorted(rs, key=lambda r: r.get("time") if isinstance(r.get("time"), str) else "")[-n:][::-1]


def presetlist(f):
    """presetlist(): the Rules presets and this project's in force; None when they cannot be read."""
    from .. import control as ctlpkg
    if not f.o.get("presets0"):
        return None
    # missing is empty: the list (listing(), control/presets.py) reads no CLI that is not installed.
    words = [f"{k}={f.o.get(k, '')}" for k in ("presets0", "presets", "presettop", "presetrules", "suitetag")] + [
        f"nowmax={f.nowmax}", f"lanesmax={f.lanesmax}", f"lanekinds={enc(f.lanekinds)}", f"cardidre={f.cardidre}",
        f"efforts={enc(f.efforts)}", f"clinames={f.clinames}", "missing=", f"clock={f.now}",
        f"holdlog={os.path.join(f.st, 'holds-dropped.jsonl')}", f"cap0={f.cap0}", f"host={f.host}"]
    # A refusal with code 3 asks for the top of the presets: read once more with the newest one.
    for again in (False, True):
        try:
            o = ctlpkg.options(words, ctlpkg.PRESETNEEDED)
            o.update(control=f.path("CONTROL"), defaults=ctlpkg.core.defaults(os.path.join(f.code, "lib", "control-defaults.json")))
            return loads(presetmod.run(o, "list", [], None))
        except ctlpkg.Refused as e:
            if e.code != 3 or again:
                return None
        except (ctlpkg.Fails, ValueError, OSError):
            return None
        top = newest(f)
        if top is None:
            return None
        words.append(f"top={top}")
    return None


def newest(f):
    """presetnewestgh(): the newest issue's number (0 with none), None when it cannot be read."""
    from .issues import GhFailed, gh

    try:
        v = loads(gh(f, ["issue", "list", "--state", "all", "--limit", "1", "--json", "number"], timeout=60))
    except (GhFailed, ValueError):
        return None
    n = (v[0].get("number") if v and isinstance(v[0], dict) else None) if isinstance(v, list) else None
    return int(n or 0) if isinstance(n, (int, float)) or n is None and isinstance(v, list) else None


def splitset(f):
    """psp: each split setting, its value, whether the pack or the default set it, and the default."""
    keys = ("doneWhen", "files", "areas", "chars", "partFiles")
    try:
        v, s = f.packread()
        vs = [f.get(f"split.{k}") for k in keys]
    except PackError:
        return None
    p = v.get("split") if isinstance(v.get("split"), dict) else {}
    d = ((s.get("properties") or {}).get("split") or {}).get("properties") or {}
    return {k: {"n": vs[i], "from": "pack" if k in p else "default", "default": (d.get(k) or {}).get("default")}
            for i, k in enumerate(keys)}


def reviewset(f):
    """prv: the pack's review.maxReviews, review.minReviews and review.minorStop, each the schema's default when left
    out, as {max, min, minorStop}: the review rules in force where the control record's rules.reviewsmax, reviewsmin or
    minorstop is not set (reviewrules(), lib/control.sh). None when the pack fails its check."""
    try:
        mx, mn, ms = [f.get(f"review.{k}") for k in ("maxReviews", "minReviews", "minorStop")]
    except PackError:
        return None
    return {"max": mx, "min": mn, "minorStop": ms}


def suitedefaults(f):
    """The suite-machine defaults from control-defaults.json (defaults.suiteMachine); None when unread or invalid."""
    raw = readjson(os.path.join(f.code, "lib", "control-defaults.json"))
    d = raw.get("defaults", {}).get("suiteMachine") if isinstance(raw, dict) and isinstance(raw.get("defaults"), dict) else None
    if not isinstance(d, dict) or not all(isinstance(d.get(k), str) and d.get(k) for k in ("size", "idleStop", "dir")):
        return None
    return {k: d[k] for k in ("size", "idleStop", "dir")}


def keptpart(f, name, key, make):
    """snappart(): the part kept under key in STATE's snapparts folder, else make() written there; None when make
    gives none."""
    p = os.path.join(f.st, PARTS, name)
    t = readtext(p)
    if key and t is not None:
        h, _, rest = t.partition("\n")
        if h == str(len(key)) and rest.startswith(key) and rest[len(key):]:
            with contextlib.suppress(ValueError):
                return loads(rest[len(key):])
    v = make()
    if key and v is not None:
        with contextlib.suppress(OSError):
            os.makedirs(os.path.dirname(p), exist_ok=True)
            writeatomic(p, f"{len(key)}\n{key}{enc(v)}\n")
    return v


def keyed(f, name, key, make, *, previous=None):
    """Keep the Tests parts and pick lists in snapparts. Bind the key to the exact JSON so a damaged part or a
    concurrent writer's part never passes under another key."""
    d = os.path.join(f.st, PARTS)
    pj, pk_ = os.path.join(d, f"{name}.json"), os.path.join(d, f"{name}.key")
    stamp = readtext(pk_) if key else None
    if stamp and (previous is not None or stamp.startswith(key + "\n")):
        old, _, checksum = stamp.rpartition("\n")
        t = readtext(pj)
        if t is not None and checksum == sha(t.encode("utf-8", "surrogateescape")):
            with contextlib.suppress(ValueError):
                value = loads(t)
                if old == key:
                    return value
                if previous is not None:
                    previous.update(value)
    v = make()
    if key and v is not None:
        # UnicodeError: a key or part with a name that is no UTF-8 is not kept (made again next time).
        with contextlib.suppress(OSError, UnicodeError):
            os.makedirs(d, exist_ok=True)
            t = enc(v) + "\n"
            if writeatomic(pj, t):
                writeatomic(pk_, key + "\n" + sha(t.encode()))
    return v

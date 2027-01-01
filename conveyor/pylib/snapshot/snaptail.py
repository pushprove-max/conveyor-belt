# SPDX-License-Identifier: Apache-2.0
"""What the snapshot build adds to its record (snapmain.out()) before it prints it (tail(), called by assemble.py
build()): moved.json and the since of each issue in Held and Queue (movedsaw()), declined and
declinedRest, reviewerRates, selfheals, prices, standing, pushCheck, lintCommands, cost.replay,
testActions, tests and testMap (tests.py; tests.settings.survey, tests.suitePlan and tests.suiteNow: suite.py), bench
(bench.py), and cost.unpriced's order, then HISTORY with historySum, metrics.steps, landedUsd and landedEstimate, and
the cuts of landed, branches (lanekeys()) and pushedCards. The comments there say what each part means."""
import fnmatch
import glob
import hashlib
import os
import re
import sys
import zlib

from .. import locks
from . import healthin, procs
from .declined import declined, reviewerrates
from .facts import PackError, lastline, readjson, readtext, writeatomic
from .heals import healssnap
from .healthin import _run
from .jqv import (
    JqError,
    add,
    each,
    enc,
    fromdate_or,
    g,
    group_by,
    isnum,
    jcmp,
    jin,
    loads,
    sort_by,
    tonumber,
    tostring,
    truth,
    unique_by,
)
from .parts import branch, pk
from .release import cksum
from .rowsio import judgedline
from .snapcost import reviewstops
from .suite import withweekly
from .tests import testactions

KINDS_OTHER = ("you", "rule")
# The large fields of a landed row, which landedBrief leaves out (`conveyor.sh history landed` gives them).
LANDED_DETAIL = ("track", "metrics", "earlier", "body", "releaseNotes", "rounds", "doneWhen", "seats", "stalls")


def cols(r):
    """$d/out's cols, each with other, nodep and alone (what keeps the issue in Held); None when it has none."""
    c = r.get("cols")
    if c is None:
        return None
    held = each(g(r, "open", "held"))

    def which(f):
        return [tostring(g(x, "issue")) for x in held if f([g(y, "kind") for y in each(g(x, "reasons"))], g(x, "reasons"))]
    o = which(lambda ks, _: any(k not in KINDS_OTHER for k in ks))
    nd = which(lambda ks, _: any(k not in (*KINDS_OTHER, "waits") for k in ks))
    y = which(lambda ks, rs: rs != [] and all(k == "you" for k in ks))
    return {k: {**v, "other": k in o, "nodep": k in nd, "alone": k in y} for k, v in c.items()}


def ruled(e, c):
    """RULED's ruled($c) of the entry or sight e."""
    by = g(e, "by")
    if by is None:
        return False
    never = None
    for lb in each(g(by, "labels")):
        if never is None:
            never = each(g(c, "rules", "never"))
        if jin(lb, never):
            return True
    if truth(g(by, "fu")):
        return not truth(g(c, "rules", "followups"))
    rs, p = g(c, "rules"), g(by, "p")
    if rs is not None and not isinstance(p, str):
        raise JqError("cannot index object with " + enc(p))
    return (None if rs is None else rs.get(p)) is False


def movedsaw(f, o, t):
    """movedsaw <cols> <saw>, under moved.json's lock (the caller's): moved.json written with this sight, which it
    gives; None when it cannot be worked out or written (moved.json then as it was).

    The sight is the columns the snapshot saw ({"<issue>": {col, other, alone, by}}) when it listed the issues (t). An
    issue in the column it was in keeps its time; one released from Held (left) and seen in Queue came there when it
    was released; one in another column, seen for the first time, or released and seen back in Held, is dated t (when
    it came there before the first snapshot is not known; when it was opened is not it). What was known at t or later
    (a later snapshot's, a hold's or a release's) is kept as it is, so a snapshot that ends after a newer one never
    writes its older sight over it; an issue no longer open is dropped. What it gives is its own sight, not what was
    kept: a hold or release that came while it ran dates the column it moved the issue to, not the one this snapshot
    shows. An issue the snapshot saw in Held with your hold as the only reason (alone), which the control record no
    longer holds, is not dated: its entry stays as it is, so a hold taken back after the copy (a refused `unblock`) is
    not written as a move to Held. One that a rule or something else keeps in Held is dated, whatever happened to your
    hold. A release of an entry with no `by` (rules: the rules it saw) did not move an issue the snapshot saw in Held
    with something besides your hold and the rules (other: a label, a dependency) or that those rules exclude: the
    entry loses that left (one with no column goes), and the issue counts as held, so a label, or a rule turned off
    before the release, keeps its Held time. A rule turned off after the release brings it back to Held: that entry
    keeps its left. So does a first dependency it waits on, added after the release (dep, moveddep(), lib/control.sh):
    for that entry its dependencies do not count (nodep in place of other), but a label or anything else besides them
    still does. An issue that keeps its time in Held keeps its owned too (the owner's last hold, movedhold()), in
    moved.json, not in the sight. An entry with no column (a release before the first sight) is not kept. moved.json that cannot be read,
    or does not hold an object, is read as {}; a control record that cannot be read leaves gone empty: the snapshot
    keeps the holds it saw."""
    p = f.path("MOVED")
    try:
        m = loads(readtext(p) or "") if os.path.isfile(p) else None
    except ValueError:
        m = None
    m = m if isinstance(m, dict) else {}
    try:
        stay = [k for k, v in m.items() if g(v, "left") is not None and g(v, "rules") is not None and g(o.get(k), "col") == "held"
                and (truth(g(o[k], "nodep") if truth(g(v, "dep")) else g(o[k], "other")) or ruled(o[k], {"rules": v["rules"]}))]
        m = dict(m)
        for k in stay:
            if g(m[k], "col") is None:
                del m[k]
            else:
                m[k] = {a: b for a, b in m[k].items() if a not in ("left", "rules", "dep")}
        gone = gonenow(f, o, stay)
        sight, owned = {}, {}
        for k, s in o.items():
            e = m.get(k)
            same = jcmp(g(e, "col"), g(s, "col")) == 0 and g(e, "left") is None
            at = (g(e, "at") if same
                  else g(e, "left") if g(e, "col") == "held" and g(e, "left") is not None and g(s, "col") == "queue" else t)
            sight[k] = {"col": g(s, "col"), "other": g(s, "other"), "by": g(s, "by"), "seen": t, "at": at}
            own = g(e, "owned")
            if same and g(s, "col") == "held" and isinstance(own, str):
                owned[k] = {**sight[k], "owned": own}
        new = {**sight, **owned, **{k: v for k, v in m.items() if jcmp(g(v, "seen"), t) >= 0}}
        for k in gone:
            new[k] = m.get(k)
        new = {k: v for k, v in new.items() if g(v, "col") is not None}
    except JqError:
        return None
    return sight if writeatomic(p, enc(new) + "\n") else None


def gonenow(f, o, stay):
    """movedsaw()'s $gone: each issue the sight saw held by the owner's hold alone that the control record no longer
    holds (none when the record does not read)."""
    try:
        h = loads(readtext(f.path("CONTROL")) or "")
        hs, got = each(g(h, "held") if truth(g(h, "held")) else []), []
        for k, s in o.items():
            if truth(g(s, "alone")):
                n = tonumber(k)
                if n is None:
                    raise JqError(f"cannot parse {k!r} as a number")
                if not jin(n, hs) and k not in stay:
                    got.append(k)
        return got
    except (JqError, ValueError, TypeError):
        return []


def moved(f, o, saw):
    """movedlocked movedsaw: the sight, under moved.json's lock (moved.json.lock); None when it fails."""
    try:
        with locks.held(f.path("MOVED") + ".lock"):
            return movedsaw(f, o, saw)
    except OSError:
        return None


def packparts(f):
    """(standing, pushCheck, lintCommands) of the pack: auto.standing, push.check (true or false) and lint.commands'
    run and files; each None when it does not read."""
    try:
        sk = f.get("auto.standing")
    except PackError:
        sk = None
    pc = f.text("push.check")
    try:
        lv = f.get("lint")
        cs = g(lv, "commands")
        lc = [{"run": g(x, "run"), "files": g(x, "files")} for x in each(cs if truth(cs) else [])]
    except (PackError, JqError):
        lc = None
    return (None if sk == "" else sk), ({"true": True, "false": False}.get(pc)), lc


def _exclude_hits_workflows(raw_spec):
    """True when a git exclude pathspec can exclude any path inside .github/workflows (fail closed on unknown syntax)."""
    spec = raw_spec.strip()
    if not spec:
        return False
    is_exclude = False
    is_glob = False
    is_literal = False
    rest = spec
    if spec.startswith(":("):
        if ")" not in spec:
            return True
        magic, rest = spec[2:].split(")", 1)
        toks = [t.strip().lower() for t in magic.split(",") if t.strip()]
        is_exclude = "exclude" in toks
        if not is_exclude:
            return False
        if any(t not in ("exclude", "top", "glob", "literal", "icase") for t in toks):
            return True
        is_glob = "glob" in toks
        is_literal = "literal" in toks
    elif spec.startswith(":"):
        i = 1
        while i < len(spec) and spec[i] in "/!^":
            i += 1
        magic_short = spec[1:i]
        is_exclude = "!" in magic_short or "^" in magic_short
        if not is_exclude:
            return False
        rest = spec[i + 1:] if i < len(spec) and spec[i] == ":" else spec[i:]
    else:
        return False
    p = rest.removeprefix("./").rstrip("/").lower()
    if not p:
        return True
    if is_literal:
        return p in (".github", ".github/workflows") or p.startswith(".github/workflows/")
    if "\\" in p or ".." in p.split("/"):
        return True
    if is_glob and "**" not in p:
        segs = p.split("/")
        s0 = segs[0].replace("[^", "[!")
        if not fnmatch.fnmatchcase(".github", s0):
            return False
        if len(segs) == 1:
            return True
        s1 = segs[1].replace("[^", "[!")
        return fnmatch.fnmatchcase("workflows", s1)
    lit = re.split(r"[*?[]", p, maxsplit=1)[0]
    return ".github/workflows/".startswith(lit) or lit.startswith(".github/workflows/")


def _workflow_protected(f):
    """True only when lint.policy covers the .github/workflows folder with no exclusion touching it."""
    try:
        pol = f.get("lint.policy")
    except PackError:
        return False
    if not isinstance(pol, list):
        return False
    covered = False
    for raw in pol:
        if not isinstance(raw, str):
            continue
        spec = raw.strip()
        if not spec:
            continue
        if _exclude_hits_workflows(spec):
            return False
        if spec.startswith(":("):
            if ")" not in spec:
                continue
            magic, rest = spec[2:].split(")", 1)
            toks = [t.strip().lower() for t in magic.split(",") if t.strip()]
            if "exclude" in toks:
                continue
            if not toks or any(t not in ("top", "glob") for t in toks):
                continue
            is_glob = "glob" in toks
            spec = rest
        elif spec.startswith(":"):
            continue
        else:
            is_glob = False
        spec = spec.removeprefix("./").rstrip("/")
        if spec in (".github", ".github/workflows", ".github/**", ".github/workflows/**") or (
            not is_glob and spec in (".github/*", ".github/workflows/*")
        ):
            covered = True
    return covered


def ciparts(f):
    """(packPushCi, ciWorkflowProtected) of the pack: push.ci string list (or None) and lint.policy workflow cover."""
    try:
        pc = f.get("push.ci")
    except PackError:
        pc = None
    pack_ci = list(pc) if isinstance(pc, list) and all(isinstance(x, str) for x in pc) else None
    return pack_ci, _workflow_protected(f)


def suitein(t, sp):
    """tests with its settings.survey, patternScan, suitePlan and suiteNow (sp's, with weeklyCardCost from t's cached
    _weeklyCardCost), as the shell puts them in: none in a tests of null, and none with no sp (_weeklyCardCost is
    always stripped from tests)."""
    if t is None:
        return None
    wcc = t.get("_weeklyCardCost")
    rest = {k: v for k, v in t.items() if k != "_weeklyCardCost"} if "_weeklyCardCost" in t else t
    if sp is None:
        return rest
    s = rest.get("settings")
    if s is not None and not isinstance(s, dict):
        raise JqError("cannot put the survey in the tests' settings")
    return {**rest, "settings": {**(s or {}), "survey": sp["survey"]}, "patternScan": sp["patternScan"],
            "suitePlan": sp["suitePlan"], "suiteNow": withweekly(sp["suiteNow"], wcc)}


def nightlyin(f, r):
    """tests.nightlyOff, the nightly run's notice (the fact nightlyoff: nightlyoff(), lib/control.sh), put in a tests
    that is an object while the pack names test.main and the control record's rule nightly is not on. Here, not in the
    kept tests part, whose key does not read the control record: a rule turned on would leave the chip."""
    t, w = r.get("tests"), f.o.get("nightlyoff")
    if not isinstance(t, dict) or not w or g(r.get("control") or {}, "rules", "nightly") is True or not pk(f, "test.main"):
        return
    r["tests"] = {**t, "nightlyOff": w}


def testsin(f, r, tp, sp):
    """testActions, tests and testMap (tp's, none with no tp), then bench (sp's, none with no sp), put in r. The loop
    start's note (needsYou.nightly, snapneeds.nightly()) goes once the pack names no test.main: it says test.main is set."""
    ny = r.get("needsYou")
    if isinstance(ny, dict) and ny.get("nightly") is not None and not pk(f, "test.main"):
        r["needsYou"] = {**ny, "nightly": None}
    if tp is not None:
        r["testActions"] = testactions(f, r, tp[2])
        r["tests"], r["testMap"] = suitein(tp[0], sp), tp[1]
        nightlyin(f, r)
    if sp is not None and "bench" in sp:
        r["bench"] = sp["bench"]


def full(f, r, dec, rr, sh, pr, mv, tp=None, sp=None):
    """$d/full: the record with the parts made after it (see the module's doc); tp is tests.parts()'s (tests, testMap,
    the test actions' records), with none the three fields are left out; sp is {survey, suitePlan, suiteNow,
    patternScan, bench} (suite.parts(), bench.parts()), with none bench and the four keys of tests are
    left out."""
    r = {k: v for k, v in r.items() if k != "cols"}
    r.update(declined=dec["shown"], declinedRest=dec["rest"], reviewerRates=rr, selfheals=sh, prices=pr)
    r["standing"], r["pushCheck"], r["lintCommands"] = packparts(f)
    rp = lastline(f.path("REPLAYS"))
    c = r.get("cost")
    if c is not None and not isinstance(c, dict):
        raise JqError("cannot index the cost with \"replay\"")
    r["cost"] = {**(c or {}), "replay": {k: v for k, v in rp.items() if k != "calls"} if isinstance(rp, dict) else None}
    testsin(f, r, tp, sp)
    if mv is not None:
        def since(x):
            if not isinstance(x, dict):
                raise JqError("a column's entry is no object")
            return {**x, "since": g(mv.get(tostring(x.get("issue"))), "at")}
        q = r.get("queue")
        if q is not None and not isinstance(q, dict):
            raise JqError("the queue is no object")
        r["queue"] = {**(q or {}), **{k: None if g(q, k) is None else [since(x) for x in each(g(q, k))] for k in ("order", "holding", "waiting")}}
        o = r.get("open")
        if not isinstance(o, dict):
            raise JqError("cannot iterate over the open cards' held")
        r["open"] = {**o, "held": [since(x) for x in each(o.get("held"))]}
    un = g(r, "cost", "unpriced")
    if not isinstance(un, list):
        raise JqError("cost.unpriced is no list")
    r["cost"]["unpriced"] = [x for grp in group_by(un, lambda x: g(x, "time"))[::-1] for x in grp]
    r["packPushCi"], r["ciWorkflowProtected"] = ciparts(f)
    r["remoteCi"] = healthin.normalize_remote_ci(g(r, "health", "remoteCi"))
    return r


def _nowait(v):
    """del(.. | objects | .waitMaxSec, .runSec) of v."""
    if isinstance(v, dict):
        return {k: _nowait(x) for k, x in v.items() if k not in ("waitMaxSec", "runSec")}
    if isinstance(v, list):
        return [_nowait(x) for x in v]
    return v


def _history_cards(cards):
    """Encode the cards for history and omit changing durations from the checksum."""
    if cards is None:
        return "null", "null"
    printed, stable = [], []
    for c in each(cards, True):
        raw = enc(c)
        printed.append(raw)
        if isinstance(c, dict) and "metrics" in c:
            stable.append(enc({**c, "metrics": _nowait(c["metrics"])}))
        elif c is not None and not isinstance(c, dict):
            raise JqError("a card of metrics.cards is no object")
        else:
            stable.append(raw)
    return "[" + ",".join(printed) + "]", "[" + ",".join(stable) + "]"


def history(f, r, err, version=None, ledger=None):
    """Publish the short history and its declined component together. Keep the Board's clock-free cksum."""
    p = f.path("HISTORY")
    try:
        live, fixed = _history_cards(g(r, "metrics", "cards"))
        origins = {k: g(r, "metrics", "rates", k, "byOrigin") for k in ("h24", "d7")}
        start = '"landed":' + enc(r.get("landed")) + ',"metrics":{"cards":'
        middle = (',"blockedSpend":' + enc(g(r, "metrics", "blockedSpend")) +
                  ',"splitOutcome":' + enc(g(r, "metrics", "splitOutcome")) +
                  '},"cost":' + enc({k: g(r, "cost", k) for k in ("cards", "unpriced")}) + ',"declinedRest":')
        end = ',"pushedCards":' + enc(r.get("pushedCards")) + '}\n'
        rest = r.get("declinedRest")
        data = None
        if version is None:
            data = enc(rest)
            version = hashlib.sha256(data.encode()).hexdigest()
        path = p + ".declined-" + version
        suffix = middle + enc(version) + end
        text = '{"day":' + enc(r.get("day")) + ',' + start + live + ',"origins":' + enc(origins) + suffix
        checksum = cksum(("{" + start + fixed + suffix).encode()).replace(" ", "-")
        with locks.held(p + ".lock"):
            if not os.path.exists(path):
                if data is None:
                    data = enc(rest)
                if not writeatomic(path, data, mode=0o600):
                    raise OSError(path)
            if not writeatomic(p, text, mode=0o600):
                raise OSError(p)
            if ledger is not None and not writeatomic(p + ".key", enc({"ledger": ledger, "sum": checksum}), mode=0o600):
                raise OSError(p + ".key")
            for old in glob.glob(glob.escape(p) + ".declined-" + "[0-9a-f]" * 64):
                if old != path:
                    os.unlink(old)
        return checksum
    except (OSError, JqError) as exc:
        print(f"conveyor: cannot write {p}: {exc}", file=err)
        return None


def lanepath(f):
    """lanepath() and `cd $LANE && pwd -P`: the lane's folder as the file system names it; "" when there is none."""
    d = ""
    if os.path.exists(f.host):
        try:
            h = loads(readtext(f.host) or "")
        except ValueError:
            return ""
        if h is not None and not isinstance(h, dict):
            return ""
        d = g(h, "lanesDir") if isinstance(g(h, "lanesDir"), str) else ""
    if d.startswith("~/"):
        d = f.home + "/" + d[2:]
    m = f.main.rstrip("/")
    if not d:
        d = (m.rsplit("/", 1)[0] or "/") if "/" in m else "."
    lane = f"{d}/{m.rsplit('/', 1)[-1]}-fast-lane"
    return os.path.realpath(lane) if os.path.isdir(lane) else ""


def git(path, *args):
    r = _run(["git", "-C", path, *args], 60)
    return r.stdout if r is not None and r.returncode == 0 else None


def _worktree_config(path):
    """Absolute path to a linked worktree's config.worktree without calling git, or None if missing."""
    link = readtext(os.path.join(path, ".git"))
    if not link or not link.startswith("gitdir: "):
        return None
    cfg = os.path.abspath(os.path.join(path, link[8:].rstrip("\n"), "config.worktree"))
    return cfg if os.path.isfile(cfg) else None


def _has_protocol_allow_text(config):
    protocol = False
    for line in config.splitlines():
        line = line.lstrip().lower()
        if line.startswith("["):
            protocol = line.startswith("[protocol]")
        if protocol and re.match(r"allow\s*=", line):
            return True
    return False


def lanekeys(f):
    """lanekeys(): of each lane of main holding a change, {issue, title}: the issue of its branch named as a card of
    this project, else 0, and the subject of its oldest commit main's branch has not."""
    lane, out = lanepath(f), []
    br = branch(f)
    tag = re.sub("[^A-Za-z0-9]", "-", f.repo)
    for l in (git(f.main, "worktree", "list", "--porcelain") or "").split("\n"):
        if not l.startswith("worktree "):
            continue
        p = l[9:]
        q = os.path.realpath(p) if os.path.isdir(p) else None
        if q is None or q == f.main:
            continue
        if q != lane:
            cfg = _worktree_config(p)
            config = readtext(cfg) if cfg else None
            if (not config or not _has_protocol_allow_text(config)
                    or (git(p, "config", "--file", cfg, "--get", "protocol.allow") or "").rstrip("\n") != "never"):
                continue
        t = (git(p, "log", "--reverse", "--format=%s", f"refs/heads/{br}..HEAD") or "").split("\n")[0]
        if not t:
            continue
        b = (git(p, "symbolic-ref", "-q", "--short", "HEAD") or "").rstrip("\n")
        n = re.search(rf"^c[0-9]{{8}}T[0-9]{{6}}-{tag}-(?P<n>[1-9][0-9]{{0,8}})$", b)
        out.append({"issue": int(n["n"]) if n else 0, "title": t})
    return out


def newest(xs):
    """sort_by(.time) | reverse."""
    return sort_by(xs, lambda x: g(x, "time"))[::-1]


def brief(x):
    """A landed row with no LANDED_DETAIL, and what a closed row of Landed Today draws from those fields."""
    rounds = each(x.get("rounds") or [])
    judges = [r["judge"] for r in rounds if g(r, "judge", "ran") is True]
    steps = g(x, "track", "steps") or []
    state = g(steps[5], "state") if len(steps) > 5 else None
    noted = zlib.crc32(enc([x.get("releaseNotes"), x.get("doneWhen")]).encode())
    return {**{k: v for k, v in x.items() if k not in LANDED_DETAIL},
            **{k: add([j[k] for j in judges if isnum(j.get(k))]) or 0 for k in ("accepted", "declined")},
            "verdict": g(rounds[-1], "verdict") if rounds else None,
            "pushStep": state, "pushWhy": g(x, "track", "reason") if state == "failed" else None, "rev": f"{noted:08x}"}


def cuts(f, r, hs, lk):
    """The record printed: metrics.steps, historySum, landedUsd and landedEstimate, landedBrief, and the newest of each
    list."""
    k, pk, day = f.snapkeep, f.pushkeep, f.clock() - 90000
    steps = []
    mc = g(r, "metrics", "cards")
    for c in each(mc if truth(mc) else []):
        tl = g(c, "metrics", "timeline")
        st = [{"step": g(t, "step"), "time": g(t, "time"), **{a: g(t, a) for a in ("writes", "judgeWrites") if g(t, a) is not None}}
              for t in each(tl if truth(tl) else []) if fromdate_or(g(t, "time"), 0) >= day]
        if st:
            steps.append({"card": g(c, "card"), "issue": g(c, "issue"), "steps": st, **({"name": c["name"]} if "name" in c and truth(c["name"]) else {})})
    m = r.get("metrics")
    r["metrics"] = {**(m or {}), "steps": steps}
    r["historySum"] = hs
    ld = each(r.get("landed"))
    usd = add(x.get("usd") for x in ld)
    r["landedUsd"] = (0 if usd is None else usd) if all(isinstance(g(x, "usd"), (int, float)) and not isinstance(x["usd"], bool) for x in ld) else None
    r["landedEstimate"] = sum(1 for x in ld if g(x, "estimate") is True)
    r["landedBrief"] = [brief(x) for x in ld]
    on = [g(x, "card") for x in each(r.get("belt")) if g(x, "landed") is True]
    r["landed"] = [x for i, x in enumerate(ld) if i < k or jin(g(x, "card"), on)]
    for a, b in (("metrics", "cards"), ("cost", "cards"), ("cost", "unpriced"), ("declinedRest", None)):
        if b is None:
            r[a] = None if r.get(a) is None else r[a][:k]
        else:
            r[a][b] = None if r[a].get(b) is None else r[a][b][:k]
    bs = newest(each(r.get("branches")))
    extra = []
    for l in lk:
        x = next((x for x in bs[k:] if jcmp(g(x, "issue"), l["issue"]) == 0 and (l["issue"] != 0 or jcmp(g(x, "title"), l["title"]) == 0)), None)
        if x is not None:
            extra.append(x)
    r["branches"] = newest(unique_by(bs[:k] + extra, lambda x: g(x, "card")))
    ps = newest(each(r.get("pushedCards")))
    r["pushedCards"] = ps[:pk] + [x for x in ps[pk:] if g(x, "inPr") is True]
    return r


def tail(f, r, k, saw, pr, archjudged, err=sys.stderr, tp=None, sp=None):
    """The record printed, from $d/out (r), the copy (k), the time the snapshot began (saw), the prices part (pr), the
    archive's review and picked lines (archjudged), the Tests page's parts (tp, tests.parts()) and the suite's
    and the benchmarks' (sp: suite.parts() and bench.parts()); JqError where the shell's jq stops (exit 1)."""
    o = cols(r)
    mv = None if o is None else moved(f, o, saw)
    jrec, jold = judgedline(k.cards), judgedline(k.retried)
    parsed = []
    dec = declined(f, k.declined, jrec, jold, archjudged, parsed=parsed)
    judged = [*archjudged, *jold, *jrec]
    rr = reviewerrates(f, k.declined, judged, parsed=parsed)
    sh = r["selfheals"] if "partRevs" in r else healssnap(f, k.cards, k.ended, r, k.actions)
    r = full(f, r, dec, rr, sh, pr, mv, tp, sp)
    r["reviewStops"] = reviewstops(judged)
    if f.o.get("panel") == "live":
        path = f.path("HISTORY") + ".key"
        hs = k.ledger
        if os.path.exists(path):
            cached = readjson(path)
            if not isinstance(cached, dict) or not all(isinstance(cached.get(key), str) for key in ("ledger", "sum")):
                raise JqError(f"cannot read ledger and sum from {path}")
            if cached["ledger"] == k.ledger:
                hs = cached["sum"]
    else:
        with procs.stage("history"):
            hs = history(f, r, err, dec.get("version"), k.ledger)
    return cuts(f, r, hs, lanekeys(f))

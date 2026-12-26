# SPDX-License-Identifier: Apache-2.0
"""The open issues the snapshot reads (assemble.py), as openissues() and labelled() (lib/issues.sh)
read them: the copy `watch` keeps in the GitHub folder (GITHUB), else GitHub itself through gh, which runs only where
the shell runs it. gh(), the one place this port starts gh, runs it in main's checkout."""
import json
import os
import subprocess
import time

from .. import locks
from ..control import core
from ..tracker import get_tracker
from ..tracker.base import TrackerError
from . import benefit
from .cards import needs
from .facts import PackError, readjson, readtext
from .jqv import loads, todate, unique, unique_by

FIELDS = "number,title,body,labels,milestone,createdAt,authorAssociation,stateReason"
OPENQ = """query($owner: String!, $repo: String!, $endCursor: String) {
      repository(owner: $owner, name: $repo) { nameWithOwner issues(states: OPEN, first: 100, after: $endCursor) { nodes { number authorAssociation author { login } editor { login }
        parent { number repository { nameWithOwner } } subIssues(first: 100) { nodes { number state repository { nameWithOwner } } } }
        pageInfo { hasNextPage endCursor } } } }"""
LABELQ = """query($owner: String!, $repo: String!, $label: String!) {
    repository(owner: $owner, name: $repo) { issues(labels: [$label], states: OPEN, first: 100) { nodes { number
      timelineItems(itemTypes: [LABELED_EVENT], last: 100) { nodes { ... on LabeledEvent { createdAt label { name } } } } } } } }"""


class GhFailed(Exception):
    """gh failed, or its answer did not read."""


def _gh_auth(f):
    """Return (host, auth_ref) when f configures a GitHub authRef, else (None, None)."""
    try:
        tt = f.get("tracker.type")
        if tt and tt != "github":
            return None, None
        ref = f.get("tracker.authRef")
        if not isinstance(ref, str) or not ref:
            return None, None
        host = f.get("tracker.host")
    except PackError:
        return None, None
    return (host if isinstance(host, str) and host else None), ref


def gh(f, args, timeout=None, failed_out=False, stdin=None):
    """gh's stdout (text), run in main's checkout; GhFailed when it fails. stderr is given with the failure. With
    failed_out, the stdout of a gh that ran and failed is given too, as `a=$(gh ...)` keeps it: gh api graphql exits 1
    on an answer with errors (an issue it cannot give) and still prints the rest. stdin: the text gh reads (a field
    given as `-F <name>=@-`), else none."""
    host, auth_ref = _gh_auth(f)
    if auth_ref is not None:
        from ..forge import github as forge_github
        from ..forge.base import ForgeError

        try:
            r = forge_github.exec_gh(
                args,
                host=forge_github.resolve_host(host),
                auth_ref=auth_ref,
                repo_root=f.main,
                timeout=timeout,
                stdin=stdin,
            )
        except (ForgeError, ValueError, TypeError) as e:
            raise GhFailed(str(e)) from None
        if r.returncode != 0 and not failed_out:
            detail = (r.stderr or r.stdout or f"exit {r.returncode}").strip()
            if f"authRef {auth_ref!r}" not in detail:
                detail = f"{detail} (authRef {auth_ref!r})"
            raise GhFailed(detail)
        return r.stdout
    try:
        r = subprocess.run(["gh", *args], cwd=f.main, capture_output=True, text=True, timeout=timeout, check=False,
                           **({"stdin": subprocess.DEVNULL} if stdin is None else {"input": stdin}))
    except (OSError, subprocess.TimeoutExpired) as e:
        raise GhFailed(str(e)) from None
    if r.returncode != 0 and not failed_out:
        raise GhFailed(r.stderr)
    return r.stdout


def docs(text):
    """Each JSON document of text, in order (gh --paginate prints one a page)."""
    out, d, i = [], json.JSONDecoder(), 0
    while True:
        while i < len(text) and text[i].isspace():
            i += 1
        if i >= len(text):
            return out
        v, i = d.raw_decode(text, i)
        out.append(v)


def snapissues(f):
    """The snapshot's issues: the loop's own list (ISSUES) when it is newer than the feed's copy, else openissues();
    None when they cannot be read."""
    gi, own = os.path.join(f.github, "issues") if f.github else "", f.path("ISSUES")
    try:
        newer = bool(f.github) and os.path.getsize(gi) > 0 and os.path.getsize(own) > 0 and os.path.getmtime(own) > os.path.getmtime(gi)
    except OSError:
        newer = False
    if newer:
        # Like issueslist(), keep pending retries open so adoption cannot remove their holds.
        with locks.held(own + ".lock", shared=True):
            queue = readjson(own)
            pending = docs(core.readfile(own + ".retry").decode())
            if queue is None:
                return None
            return queue + unique_by([p["issue"] for p in pending if p["issue"] is not None], lambda i: i["number"])
    try:
        return openissues(f, FIELDS)
    except GhFailed:
        return None


def kept(f):
    """The open issues `watch` keeps in the GitHub folder; GhFailed when there are none or they do not read."""
    t = readtext(os.path.join(f.github, "issues"))
    if not t or not t.strip():
        raise GhFailed("no issues kept")
    try:
        return loads(t)
    except ValueError:
        raise GhFailed("the issues kept do not read") from None


def listed(f, fl):
    """gh issue list of every open issue with the fields fl, its limit grown until the list is shorter."""
    lim = 1000
    while True:
        try:
            out = loads(gh(f, ["issue", "list", "--state", "open", "--limit", str(lim), "--json", ",".join(fl)]))
        except ValueError:
            raise GhFailed("gh issue list gave no JSON") from None
        if len(out) < lim:
            return out
        lim *= 10


def node(n, me):
    """What OPENQ gives of one issue: who opened and edited it, its umbrella in this repository and its parts."""
    par = n.get("parent")
    return {"authorAssociation": n.get("authorAssociation"),
            "author": None if n.get("author") is None else {"login": n["author"].get("login")},
            "editor": (n.get("editor") or {}).get("login"),
            "umbrella": par["number"] if par is not None and (par.get("repository") or {}).get("nameWithOwner") == me else None,
            "parts": [{"ref": f"#{s['number']}" if s["repository"]["nameWithOwner"] == me else f"{s['repository']['nameWithOwner']}#{s['number']}",
                       "number": s["number"] if s["repository"]["nameWithOwner"] == me else None, "open": s.get("state") == "OPEN"}
                      for s in ((n.get("subIssues") or {}).get("nodes") or [])]}


def authors(f, out):
    """The issues out, each with who opened it (OPENQ through gh api graphql); GhFailed when that does not read."""
    try:
        got = {}
        for pg in docs(gh(f, ["api", "graphql", "--paginate", "-F", "owner={owner}", "-F", "repo={repo}", "-f", f"query={OPENQ}"])):
            rep = pg["data"]["repository"]
            for n in rep["issues"]["nodes"]:
                got[str(n["number"])] = node(n, rep["nameWithOwner"])
    except (GhFailed, ValueError, KeyError, TypeError):
        raise GhFailed("who opened the open issues could not be read (gh api graphql)") from None
    res = []
    for i in out:
        x = got.get(str(i.get("number"))) or {}
        i = {**i, "authorAssociation": x.get("authorAssociation"), "author": x.get("author")}
        i.update({k: x[k] for k in ("editor", "umbrella") if x.get(k) is not None})
        if x.get("parts"):
            i["parts"] = x["parts"]
        res.append(i)
    return res


def readstart(f):
    """As openissues() in lib/issues.sh: when the read of the open issues begins, its readAt (todate()), past the second of
    the last hold or release (core.heldat() of CONTROL). listsseen() (records.py) takes a stamp of the list's own second
    as after the read, so a release stamped in that second before the read kept a closed issue in startSeen: such a
    read waits for the next second. A stamp that does not read, or a fixed clock (CONVEYOR_NOW), is not waited on.
    Returns (readAt, the stamp read after it): openissues() reads the list again when the stamp has changed after it."""
    while True:
        t = f.clock()
        h = stamped(f)
        if h is None or h != int(t // 1) or f.now != "":
            return todate(t), h
        time.sleep(h + 1 - t)


def stamped(f):
    """The last hold or release's time (core.heldat() of CONTROL); None when there is none or it does not read."""
    try:
        return core.heldat(f.path("CONTROL"))
    except ValueError:
        return None


def trackertype(f):
    """The pack's configured tracker.type, defaulting to 'github'."""
    try:
        t = f.get("tracker.type")
    except PackError:
        return "github"
    return t if isinstance(t, str) and t else "github"


def _tracker_openissues(f):
    """List open issues from the configured non-GitHub tracker driver; returns (issues, driver)."""
    try:
        drv = get_tracker(repo_root=f.main)
        out = drv.list_issues(state="open")
    except (TrackerError, OSError, ValueError, TypeError) as e:
        raise GhFailed(f"tracker open issues failed: {e}") from None
    if not isinstance(out, list):
        raise GhFailed("tracker open issues did not return a JSON array")
    return out, drv


def _tracker_benefityes(f, drv, issues):
    """Verify benefit approvals for non-GitHub trackers without GraphQL when edit_history is false."""
    ns = benefit.wanted(issues)
    if not ns:
        return issues
    try:
        caps = drv.capabilities()
    except (TrackerError, OSError, ValueError, TypeError) as e:
        raise GhFailed(f"tracker capabilities failed: {e}") from None
    if not isinstance(caps, dict) or caps.get("edit_history") is not False:
        return issues
    try:
        auth = drv.auth_status()
        viewer = auth.get("login") if isinstance(auth, dict) and isinstance(auth.get("login"), str) else None
    except (TrackerError, OSError, ValueError, TypeError):
        viewer = None
    entries = {}
    for n in ns:
        try:
            iv = drv.get_issue(n)
            ev = drv.label_events(n)
        except (TrackerError, OSError, ValueError, TypeError) as e:
            raise GhFailed(f"the benefit approvals of issue #{n} could not be read from the tracker: {e}") from None
        comments = [
            {
                "author": c.get("author"),
                "body": c.get("body") if isinstance(c.get("body"), str) else "",
                "lastEditedAt": c.get("lastEditedAt") if c.get("lastEditedAt") is not None else c.get("editedAt"),
            }
            for c in ((iv.get("comments") if isinstance(iv, dict) else None) or [])
            if isinstance(c, dict)
        ]
        timeline = []
        for e in (ev if isinstance(ev, list) else []):
            if not isinstance(e, dict):
                continue
            tn = e.get("__typename")
            if not isinstance(tn, str) or not tn:
                name = e.get("event").lower() if isinstance(e.get("event"), str) else ""
                tn = "LabeledEvent" if name == "labeled" else ("UnlabeledEvent" if name == "unlabeled" else "")
            lbl = e.get("label")
            label = lbl if isinstance(lbl, dict) else ({"name": lbl} if isinstance(lbl, str) else {"name": ""})
            timeline.append({"__typename": tn, "actor": e.get("actor"), "label": label})
        entries[f"i{n}"] = {
            "number": n,
            "body": "",
            "comments": {"nodes": comments},
            "timelineItems": {"nodes": timeline},
        }
    r = {"data": {"viewer": {"login": viewer}, "repository": {"owner": {"login": None}, **entries}}}
    return benefit.benefityes(issues, r, f.get("owners") or [], edit_history=False)


def openissues(f, fields):
    """openissues <fields>: every open issue with those fields (see lib/issues.sh); GhFailed when it cannot be read.
    A hold or release stamped after readstart() and before GitHub's answer may be older than what the list shows, yet
    ties with or follows its readAt, so listsseen() would take the list as older than it: the list is then read again,
    with a new readAt. A fixed clock (CONVEYOR_NOW) reads it once."""
    if f.github:
        return kept(f)
    if trackertype(f) != "github":
        t, _ = readstart(f)
        out, drv = _tracker_openissues(f)
        out = _tracker_benefityes(f, drv, out)
        out = farstates(f, out)
        return [{**i, "readAt": t} for i in out]
    fl = [x for x in fields.split(",") if x != "authorAssociation"]
    while True:
        t, h = readstart(f)
        out = listed(f, fl)
        if stamped(f) == h or f.now != "":
            break
    if len(fl) != len(fields.split(",")):
        out = benefityes(f, authors(f, out))
    out = farstates(f, out)
    return [{**i, "readAt": t} for i in out]


def benefityes(f, issues):
    ns = benefit.wanted(issues)
    if not ns:
        return issues
    try:
        # The question goes on stdin: about 300 issues with a claim pass Linux's limit for one argument (128 KiB).
        r = json.loads(gh(f, ["api", "graphql", "-F", "owner={owner}", "-F", "repo={repo}", "-F", "query=@-"], stdin=benefit.query(ns)))
    except (GhFailed, ValueError) as e:
        r = None
        if isinstance(e, GhFailed):
            try:
                r = json.loads(str(e)) if str(e).lstrip().startswith("{") else None
            except ValueError:
                r = None
        if not isinstance(((r or {}).get("data") or {}).get("viewer", {}).get("login") if isinstance(r, dict) else None, str):
            raise GhFailed("the benefit approvals of the open issues could not be read (gh api graphql)") from None
    return benefit.benefityes(issues, r, f.get("owners") or [])


def ownerof(f):
    """This repository's owner, or "!" and why it could not be read."""
    try:
        owner = gh(f, ["repo", "view", "--json", "owner", "--jq", ".owner.login"], timeout=30).strip()
        if not owner:
            raise GhFailed("")
    except GhFailed as e:
        return "!this repository's owner could not be read (gh repo view): " + str(e).replace("\n", " ")
    return owner


def farstate(f, r, p):
    """{open[, error]} of issue ref r in repository p (p "!<why>": its repository is not known)."""
    st, err = None, ""
    if not p.startswith("!"):
        try:
            st = json.loads(gh(f, ["issue", "view", r[r.rindex("#") + 1:], "--repo", p, "--json", "state"], timeout=30)).get("state")
            st = st if isinstance(st, str) else None
        except (GhFailed, ValueError, AttributeError) as e:
            err = str(e).replace("\n", " ") if isinstance(e, GhFailed) else ""
    else:
        err = p[1:]
    if st is not None:
        return {"open": st not in ("CLOSED", "MERGED")}
    e = err[:300]
    return {"open": True, "error": "gh gave no answer" if not e.strip() else e.rstrip()}


def farstates(f, issues):
    """The issues, each whose `Depends on:` lines name an issue of another repository with far: {ref: {open[, error]}}."""
    refs = unique([r for i in issues for r in needs(i.get("body"))[1]])
    if not refs:
        return issues
    s, owner = {}, None
    for r in refs:
        p = r[:r.rindex("#")]
        if p.endswith(" "):
            owner = owner if owner is not None else ownerof(f)
            p = owner if owner.startswith("!") else f"{owner}/{p.rstrip(' ')}"
        s[r] = farstate(f, r, p)
    out = []
    for i in issues:
        fr = {r: s.get(r) for r in needs(i.get("body"))[1]}
        out.append({**i, "far": fr} if fr else i)
    return out


def labelled(f, built):
    """When each open issue of the built label last got it: {"<number>": <time>}; {} when GitHub does not answer."""
    if f.github:
        v = readjson(os.path.join(f.github, "labelled"))
        return v if v is not None else {}
    try:
        r = json.loads(gh(f, ["api", "graphql", "-F", "owner={owner}", "-F", "repo={repo}", "-f", f"label={built}", "-f", f"query={LABELQ}"]))
        out = {}
        for n in r["data"]["repository"]["issues"]["nodes"]:
            ts = [x.get("createdAt") for x in n["timelineItems"]["nodes"] if (x.get("label") or {}).get("name") == built]
            v = max(ts, key=lambda x: (x is not None, x or "")) if ts else None
            if v:
                out[str(n["number"])] = v
        return out
    except (GhFailed, ValueError, KeyError, TypeError):
        return {}

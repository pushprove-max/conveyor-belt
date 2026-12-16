# SPDX-License-Identifier: Apache-2.0
"""What the tests of the whole assembled snapshot share (test_snapshot_assemble.py, test_snapshot_steppills.py): one
project's state folder, cards folder, main's checkout with its pack and GitHub folder, the facts its snapshot is asked
with, its card lines, the run of assemble.run() in this process, and the put-back of what the daemon's setup sets; no
cases of its own. A test file imports it as pylib.tests.asmfix."""
import calendar
import contextlib
import importlib
import io
import json
import os
import subprocess
import sys
from unittest import mock

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
assemble = importlib.import_module("pylib.snapshot.assemble")
daemon = importlib.import_module("pylib.daemon")
tables = importlib.import_module("pylib.tables")
state = importlib.import_module("pylib.state")
snapfix = importlib.import_module("pylib.tests.snapfix")

NOW = calendar.timegm((2026, 11, 10, 12, 0, 0))
LANDED, OPEN, UNPUSHED = "c20261110T010000-ex-4", "c20261110T020000-ex-5", "c20261110T040000-ex-6"
PACK = {"owner": {"name": "Dana"}, "remote": "origin", "defaultBranch": "main", "productPaths": ["src/"], "linkFromMain": [],
        "labels": {"built": "built", "followup": "follow-up", "type": "bug", "priorities": ["P0", "P1", "P2"], "areaPrefix": "area:",
                   "nonProductAreas": []},
        "test": {"command": "true"}, "push": {"env": {}}, "models": {}}
# Issue 4 landed today (its card's lines), 5 has a card building, 11 has none: the pick list holds 11 alone.
ISSUES = [{"number": n, "title": t, "labels": [], "body": "", "createdAt": "2026-11-09T00:00:00Z", "author": {"login": "dana"},
           "authorAssociation": "OWNER"} for n, t in ((4, "four"), (5, "five"), (11, "eleven"))]


def line(card, issue, step, t, **kw):
    return json.dumps({"card": card, "issue": issue, "step": step, "time": f"2026-11-10T{t}Z", "result": "ok", "sha": "",
                       "reason": "", "repo": "ex", "tokens": {"claude": 0, "codex": 0}, **kw}, separators=(",", ":"))


CARDS = [line(LANDED, 4, "picked", "01:00:00", title="four"), line(LANDED, 4, "landed", "03:00:00", sha="a" * 40, product=True),
         line(OPEN, 5, "picked", "02:00:00", title="five"),
         # A worktree line whose process is gone: shut ends the open card, so its commands are ["shut"] (acts.py).
         line(OPEN, 5, "worktree", "02:01:00", pid=2 ** 22 + 7, started="Mon Jan  1 00:00:00 2001")]


def write(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as f:
        f.write(text)


def fixture(d):
    """The folders of one project and the facts its snapshot is asked with (facts.py's keys)."""
    main, st, cards, gh = (os.path.join(d, n) for n in ("main", "state", "cards", "github"))
    write(os.path.join(main, ".conveyor", "project.json"), json.dumps(PACK))
    git = ["git", "-C", main, "-c", "user.name=t", "-c", "user.email=t@example.com"]
    for a in (["init", "-q", "-b", "main"], ["add", "-A"], ["commit", "-qm", "pack"]):
        subprocess.run(git + a, check=True, capture_output=True)
    write(os.path.join(st, "cards.jsonl"), "".join(x + "\n" for x in CARDS))
    write(os.path.join(st, "control.json"), "{}\n")
    write(os.path.join(gh, "issues"), json.dumps(ISSUES))
    write(os.path.join(gh, "gh"), "true\n")
    write(os.path.join(gh, "ghreach"), "true\n")
    os.makedirs(cards)
    return st, [f"main={main}", f"cards={cards}", "repo=example/ex", f"host={d}/host.json", f"home={d}", f"github={gh}",
                f"now={NOW}", "tz=UTC", f"testpool=2:{d}/slots", f"cache={d}/cache", "shut=shut by hand", "ownshut=shut by the owner",
                "engshut=shut by the engine", "nobenefit=no live benefit", "cap0=6", "lanesmax=100", "maxreviews=3",
                f"efforts={snapfix.quoted('lib/paths.sh', 'EFFORTS')}", "snapkeep=20", "pushkeep=100", "flakydays=14", "locklimit=5", "tamax=3",
                "tadebugmax=3", "tadebuglimit=2700", "nodeps=worktree: no dependencies", 'lanekinds=["issue","followup"]',
                "nowmax=3", "cardidre=^c[0-9]{8}T[0-9]{6}-[A-Za-z0-9._-]+-[0-9]+$", 'models0={"claude":["claude-opus-5-5"]}',
                "clinames=", "clibin={}", "clittl=600", "limitcmd=false", f"bwhy={json.dumps(snapfix.BWHY)}"]


def putback(case):
    """The daemon's setup (statesetup()) sets CONVEYOR_STDB_MEM, the tables' locks and state.DAEMON for the process:
    each is put back after the case, with the environment and stdout and stderr."""
    for p in (mock.patch.dict(os.environ), mock.patch.object(tables, "MEMLOCK", tables.MEMLOCK),
              mock.patch.object(tables, "NEWLOCK", tables.NEWLOCK), mock.patch.object(state, "DAEMON", state.DAEMON),
              mock.patch.object(daemon, "REQ", None),
              mock.patch.dict(daemon.MODULES), mock.patch.object(sys, "stdout", sys.stdout), mock.patch.object(sys, "stderr", sys.stderr)):
        p.start()
        case.addCleanup(p.stop)


def run_in(st, args):
    """assemble.run()'s (exit, stdout, stderr) in this process."""
    out, err = io.StringIO(), io.StringIO()
    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
        rc = assemble.run(st, args)
    return rc, out.getvalue(), err.getvalue()

# SPDX-License-Identifier: Apache-2.0
"""What the snapshot's port tests share (test_snapshot_ports.py, test_snapshot_reads.py, test_snapshot_more.py,
test_snapshot_tail.py, test_snapshot_acts.py, test_snapshot_tests.py, test_snapshot_suite.py, test_snapshot_queued.py,
test_snapshot_presets.py, test_snapshot_blockspend.py, partsfx.py): the run of a jq program or a shell function of the
engine on a fixture, the text of one, the Python snapshot's args for a fixture, a fixture's pack (PACK), file and git
command, a zone that is not UTC (awayzone()), a golden record's placeholders put as their values (fill()), card rows, and the
inputs of snapmain.out() (inputs()); no cases of its own. A test file
imports it as pylib.tests.snapfix."""
import calendar
import contextlib
import json
import os
import re
import subprocess
import time

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
NOW = calendar.timegm((2026, 11, 10, 12, 0, 0))
# A fixture's .conveyor/project.json (test_snapshot_suite.py, test_snapshot_presets.py).
PACK = {"owner": {"name": "Dana"}, "remote": "origin", "defaultBranch": "main", "productPaths": ["src/"], "linkFromMain": [],
        "labels": {"built": "built", "followup": "follow-up", "type": "bug", "priorities": ["P0", "P1", "P2"], "areaPrefix": "area:",
                   "nonProductAreas": []},
        "test": {"command": "bash run-tests.sh"}, "push": {"env": {}}, "models": {}}


def jq(program, data, *args):
    """jq -c of program on data (given as JSON), with args before the program; its output, or why jq stopped."""
    r = subprocess.run(["jq", "-c", *args, program], input=json.dumps(data).encode(), capture_output=True, check=False)
    if r.returncode != 0:
        raise AssertionError(f"jq stopped ({r.returncode}): {r.stderr.decode()[:600]}")
    return r.stdout.decode().strip()


def source(name):
    """The text of the engine's file name (a path under conveyor/)."""
    with open(os.path.join(CONVEYOR, name), encoding="utf-8") as f:
        return f.read()


def quoted(name, var):
    """The text of a single-quoted shell assignment var='...' in the file name (a jq program has no single quote)."""
    m = re.search(rf"^{var}='([^']*)'", source(name), re.MULTILINE)
    if m is None:
        raise AssertionError(f"{var} is not a single-quoted assignment in {name}")
    return m[1]


def shfn(name, file):
    """The text of the shell function name in the file name: its first line alone when the body is on that line."""
    src = source(file)
    m = re.search(rf"^{name}\(\) \{{(.*)$", src, re.MULTILINE)
    if m is None:
        raise AssertionError(f"{name} is not a function of {file}")
    if m[1].strip() and not m[1].strip().startswith("#"):
        return m[0]
    m = re.search(rf"^{name}\(\) \{{.*?^\}}$", src, re.MULTILINE | re.DOTALL)
    if m is None:
        raise AssertionError(f"{name} of {file} has no end")
    return m[0]


def efforts():
    """The compact JSON text of conveyor/lib/efforts.json (shared with paths.sh and dashboard_server_patterns.py)."""
    return json.dumps(json.loads(source("lib/efforts.json")), separators=(",", ":"))


def snapargs(main, d, sh):
    """The <key>=<value> args the Python snapshot is asked with for a fixture of main's checkout in d (cards in
    d/cards, the host file in d/cfg), at NOW in UTC; sh holds the limits the shell's names() loaded (fd, tam, tdx,
    tdl)."""
    return [f"main={main}", f"cards={d}/cards", "repo=example/ex", f"host={d}/cfg/conveyor/host.json", f"home={d}", f"now={NOW}", "tz=UTC",
            f"testpool=2:{d}/slots", f"cache={d}/cache", "shut=shut by hand", "ownshut=shut by the owner", "engshut=shut by the engine",
            "nobenefit=no live benefit", "cap0=6", "lanesmax=100", "maxreviews=3", f"efforts={efforts()}", "snapkeep=20",
            "pushkeep=100", f"flakydays={sh['fd']}", "locklimit=5", f"tamax={sh['tam']}", f"tadebugmax={sh['tdx']}",
            f"tadebuglimit={sh['tdl']}", "nodeps=worktree: no dependencies", 'lanekinds=["issue","followup"]', "nowmax=3",
            "cardidre=^c[0-9]{8}T[0-9]{6}-[A-Za-z0-9._-]+-[0-9]+$", "clinames=", "clibin={}",
            "clittl=600", "limitcmd=false", f"bwhy={json.dumps(sh.get('bwhy', BWHY))}"]


# The bwhy key of a fixture (blockwhy(), lib/snapshot.sh) when the shell does not give its own (sh's bwhy).
BWHY = {"ownshut": "shut by the owner", "gone": ["its process was gone"], "stall": "stalled twice at ", "asks": ["asks the owner: "]}


def write(path, text):
    """The file path with text, its folders made."""
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as f:
        f.write(text)


def gitdo(repo, *a):
    """git -C repo a, as a fixed committer, not the host's git identity: its stdout, stripped; an exit not 0 fails the test."""
    return subprocess.run(["git", "-C", repo, "-c", "user.name=t", "-c", "user.email=t@example.com", *a], check=True,
                          capture_output=True, text=True).stdout.strip()


@contextlib.contextmanager
def awayzone():
    """The process's TZ, and its clock with it (time.tzset()), at XST+5, a zone that is not UTC, while the block runs,
    as on a host outside UTC; both put back after it. Yields that zone's time.tzname, which a snapshot run in the block
    must leave as it found it."""
    old = os.environ.get("TZ")
    os.environ["TZ"] = "XST+5"
    time.tzset()
    try:
        yield time.tzname
    finally:
        if old is None:
            os.environ.pop("TZ", None)
        else:
            os.environ["TZ"] = old
        time.tzset()


def fill(v, subs):
    """v with each string that is a key of subs (a golden record's placeholder: "{d}", "{x1500}", ...) put as its value."""
    if isinstance(v, dict):
        return {k: fill(x, subs) for k, x in v.items()}
    if isinstance(v, list):
        return [fill(x, subs) for x in v]
    return subs.get(v, v) if isinstance(v, str) else v


def bash(script, *args, **env):
    """(exit, stdout, stderr) of bash -c script with args, at the fixtures' clock (CONVEYOR_NOW) and env added."""
    r = subprocess.run(["bash", "-c", script, *args], env={**os.environ, "CONVEYOR_NOW": str(NOW), **env}, capture_output=True,
                       text=True, check=False)
    return r.returncode, r.stdout, r.stderr


def ln(step, t, **kw):
    """A line of a card's log at 2026-11-10T<t>Z."""
    return {"step": step, "time": f"2026-11-10T{t}Z", **kw}


def card(n, issue, step, start, end, **kw):
    """A card row as the snapshot reads it (rows.jq, priced): picked at start, ended at end (None: open)."""
    x = {"endAt": end, "log": [ln("picked", start[11:19]), *kw.pop("log", [])], **kw.pop("x", {})}
    return {"card": n, "issue": issue, "step": step, "result": "" if end is None else step, "startedAt": start, "stepAt": start,
            "title": n, "usd": kw.pop("usd", 1.5), "steps": [], "runSteps": [], "x": x, **kw}


# Two runs of one issue (blocked, then landed after it), a card still open, one retried and one closed while it was
# blocked; the samples name a wait for issue 3 before its pick.
RUNS = [
    card("r1", 3, "blocked", "2026-11-10T01:00:00Z", "2026-11-10T02:00:00Z", reason="build: the tests failed", log=[ln("build", "01:30:00", took=1800),
                                                                                   ln("blocked", "02:00:00", took=5, stop="build")]),
    card("r2", 3, "landed", "2026-11-10T03:00:00Z", "2026-11-10T04:00:00Z", log=[ln("build", "03:30:00", took=1800),
                                                                                  ln("review", "03:40:00", took=600, result="pass"),
                                                                                  ln("landed", "04:00:00", took=5)]),
    card("r3", 4, "start", "2026-11-10T05:00:00Z", None, log=[ln("build", "05:30:00", took=100)]),
    card("r4", 5, "blocked", "2026-11-10T06:00:00Z", "2026-11-10T06:30:00Z", reason="needs yes: the owner's", x={"retried": True, "retriedAt": "2026-11-10T07:00:00Z"}),
    card("r5", 6, "closed", "2026-11-10T08:00:00Z", "2026-11-10T09:00:00Z", x={"blockedAt": "2026-11-10T08:30:00Z"}),
]
SAMPLES = [{"time": "2026-11-10T00:30:00Z", "slots": 2, "cap": 2, "wait": {"3": "the cap is full", "x": 1}},
           {"time": "2026-11-10T05:30:00Z", "slots": 1, "cap": 2}]


def inputs(cards, waits):
    """The last jq's inputs (Snap's i) of the snapshot of the cards: nothing else known, no GitHub issue but three."""
    return {"hs": {"time": "2026-11-10T12:00:00Z", "unpushed": [], "nowMax": 3}, "control": {}, "all": [cards, waits], "max": 2, "lim": [], "readings": [],
            "pickRecords": {}, "allowed": None, "reds": [], "repairs": [],
            "history": [], "old": [], "ended": [], "live": {}, "others": [],
            "iss": [{"number": n, "title": t, "labels": [], "body": b} for n, t, b in
                    ((4, "four", "## Why\n\nThe snapshot is slow\non 500-issue repos.\n\nMore."), (5, "five", ""), (11, "eleven", None))],
            "tt": {"tac": {}, "tid": {}, "queued": None}, "pn": {"notes": [], "filed": []}, "day": "2026-11-10", "since": "2026-11-04",
            "prev": "2026-10-28", "cap0": 2, "lmax": 1, "shuts": ["shut by the owner", "closed by you", "shut by the engine"], "bwhy": BWHY, "fu": "follow-up",
            "builtl": "built", "yes": "needs yes:", "lintyes": "lint yes:", "prio": ["P0", "P1", "P2"], "next": [], "ua": [], "cf": [], "cp": [], "fn": {},
            "q": {"order": [], "holding": [], "skipped": [], "waiting": []}, "rb": [], "rq": [], "rw": None, "mt": None, "ft": None, "su": [],
            "rl": None, "dr": None, "fl": [], "eng": None, "tr": None, "np": None, "built": None, "smp": SAMPLES, "pu": [], "every": 60,
            "t0d": 1794268800, "t0w": 1793750400, "t0p": 1793145600, "priced": True, "m": {}, "ow": [], "wait": 600, "nobenefit": "benefit",
            "area": "area:", "settings": None, "accts": [], "ga": None, "pla": "", "ppm": "", "pef": "{}", "efforts": [], "psp": None, "prv": None, "pst": None, "sd": None,
            "rr": None,
            "ww": 10, "ts": None, "cr": {}, "soff": [], "acts": {}, "allp": {}, "shots": {}, "onm": []}

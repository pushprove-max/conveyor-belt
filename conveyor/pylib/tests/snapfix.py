# SPDX-License-Identifier: Apache-2.0
"""What the snapshot's port tests share (test_snapshot_ports.py, test_snapshot_reads.py, test_snapshot_more.py,
test_snapshot_tail.py, test_snapshot_acts.py, test_snapshot_tests.py): the run of a jq program or a shell function of the engine on a
fixture, the text of one, and card rows; no cases of its own. A test file
imports it as pylib.tests.snapfix."""
import calendar
import json
import os
import re
import subprocess

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
NOW = calendar.timegm((2026, 11, 10, 12, 0, 0))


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

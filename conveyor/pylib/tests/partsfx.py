# SPDX-License-Identifier: Apache-2.0
"""What the tests of a parent's parts count share (test_snapshot_partsdone.py, and hooks/units-needs-paths.test.mjs,
which runs this file as a script): card rows, the snapshot's open.umbrellas entry of a parent (parent()), and the
parent of 9 parts of the PICK ORDER bug (nine()); no cases of its own. A test file imports it as pylib.tests.partsfx;
run as a script, it prints nine() as JSON."""
import importlib
import json
import os
import sys
import types

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
snapopen = importlib.import_module("pylib.snapshot.snapopen")


def row(n, step="landed", card=None, **x):
    """A card row of issue n as rows.jq makes it, ended at step; x its x fields (open: rows.jq's count)."""
    return {"card": card or f"c{n}", "issue": n, "step": step, "result": "ok", "x": x}


def parent(rows, closed, fus=(), parents=None, more=()):
    """open.umbrellas[0] of parent issue 74 whose parts are the issues the rows name (open) and closed (closed on
    GitHub), with the review follow-up cards fus (testactions entries), the follow-up issues each card filed (parents)
    and more open issues that are no part."""
    nums = sorted({r["issue"] for r in rows if r["issue"] > 0} - set(more))
    ps = [{"number": n, "open": n not in closed, "ref": f"#{n}"} for n in sorted([*nums, *closed])]
    iss = [{"number": 74, "title": "the plan", "labels": [], "body": "", "parts": ps}]
    iss += [{"number": n, "title": f"t{n}", "labels": [], "body": ""} for n in [*nums, *more]]
    i = {"iss": iss, "ua": [], "q": {"order": []}, "fu": "follow-up", "builtl": "built", "nobenefit": "no live benefit", "ow": [],
         "prio": ["P0", "P1", "P2"], "shuts": ["shut", "owner shut", "engine shut"], "soff": [], "rb": {}, "tt": {"queued": list(fus)}}
    s = types.SimpleNamespace(i=i, c=rows, ctl={"held": []}, splits={}, tid={}, parents=parents or {}, byis=lambda x: {})
    return snapopen.openpart(s)["umbrellas"][0]


def nine():
    """The parent of 9 parts: 78, 79 and 80 closed, 75, 76, 77, 81 and 82 landed (pushed, Land as pr) and open, 83 in
    work, so on the belt with no held row."""
    rows = [row(n) for n in (75, 76, 77, 81, 82)] + [{"card": "c83", "issue": 83, "step": "build", "result": "", "x": {}}]
    return parent(rows, closed=[78, 79, 80])


if __name__ == "__main__":
    print(json.dumps(nine()))

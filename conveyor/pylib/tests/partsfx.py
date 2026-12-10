# SPDX-License-Identifier: Apache-2.0
"""What the tests of a parent's parts count share (test_snapshot_partsdone.py, its card rows test_snapshot_landedopen.py
too, and hooks/units-needs-paths.test.mjs,
which runs this file as a script): card rows, the snapshot's open.umbrellas entry of a parent (parent()), and the
parent of 9 parts of the PICK ORDER bug (nine()); no cases of its own. A test file imports it as pylib.tests.partsfx;
run as a script, it prints nine() as JSON."""
import importlib
import json
import os
import sys

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
snapmain = importlib.import_module("pylib.snapshot.snapmain")
snapfix = importlib.import_module("pylib.tests.snapfix")


def row(n, step="landed", card=None, **x):
    """A card row of issue n as rows.jq makes it, ended at step (landed: ok, else open); x its x fields (open: rows.jq's
    count; followups: the issues it filed)."""
    end = "2026-11-10T09:00:00Z" if step == "landed" else None
    return {**snapfix.card(card or f"c{n}", n, step, "2026-11-10T08:00:00Z", end, x=x), "result": "ok" if end else ""}


def parent(rows, closed, more=(), fus=()):
    """open.umbrellas[0] of parent issue 74, as the snapshot's record (snapmain.out()) gives it, whose parts are the
    issues the rows name (open) and closed (closed on GitHub), more open issues that are no part, and the review
    follow-up cards fus (testactions entries)."""
    nums = sorted({r["issue"] for r in rows if r["issue"] > 0} - set(more))
    ps = [{"number": n, "open": n not in closed, "ref": f"#{n}"} for n in sorted([*nums, *closed])]
    i = snapfix.inputs(rows, [])
    if fus:  # with a queue, the snapshot reads the cross-repo and parent bodies as objects, as the real reader gives them
        i["tt"]["queued"], i["cf"], i["cp"] = list(fus), {}, {}
    i["iss"] = [{"number": 74, "title": "the plan", "labels": [], "body": "", "parts": ps}]
    i["iss"] += [{"number": n, "title": f"t{n}", "labels": [], "body": ""} for n in [*nums, *more]]
    return snapmain.out(i)["open"]["umbrellas"][0]


def nine():
    """The parent of 9 parts: 78, 79 and 80 closed, 75, 76, 77, 81 and 82 landed (pushed, Land as pr) and open, 83 in
    work, so on the belt with no held row."""
    return parent([row(n) for n in (75, 76, 77, 81, 82)] + [row(83, "build")], closed=[78, 79, 80])


if __name__ == "__main__":
    print(json.dumps(nine()))

# SPDX-License-Identifier: Apache-2.0
"""More of the snapshot's port (pylib/snapshot/) on fixtures: the benefit hold of the pick (BENEFIT, lib/pick.sh),
the files a failed test case counts for (OWNERS, lib/testfiles.sh) and the dollars of a list of steps (lib/snapshot.sh),
each against that jq run on the same fixtures; the cards folder's live records, claims and main-red titles; the loop's
state; and the machine's processes and disk. Run by conveyor/unit/unit.sh when a module named below changes, or from
the repository's root: python3 -S -m unittest conveyor/pylib/tests/test_snapshot_more.py."""
# unit: conveyor/pylib/snapshot/benefitwait.py
# unit: conveyor/pylib/snapshot/testfiles.py
# unit: conveyor/pylib/snapshot/snapdefs.py
# unit: conveyor/pylib/snapshot/livefiles.py
# unit: conveyor/pylib/snapshot/healthin.py
# unit: conveyor/pylib/snapshot/procs.py
# unit: conveyor/pylib/snapshot/snapmain.py
# unit: conveyor/pylib/snapshot/snapbelt.py
# unit: conveyor/pylib/snapshot/snapcost.py
# unit: conveyor/pylib/snapshot/snapneeds.py
# unit: conveyor/pylib/snapshot/snapopen.py
# unit: conveyor/pylib/snapshot/timerates.py
# unit: conveyor/pylib/snapshot/healthrun.py
# unit: conveyor/pylib/snapshot/release.py
# unit: conveyor/pylib/snapshot/stuck.py
# unit: conveyor/pylib/snapshot/records.py
import importlib
import json
import os
import re
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
benefitwait = importlib.import_module("pylib.snapshot.benefitwait")
testfiles = importlib.import_module("pylib.snapshot.testfiles")
snapdefs = importlib.import_module("pylib.snapshot.snapdefs")
livefiles = importlib.import_module("pylib.snapshot.livefiles")
healthin = importlib.import_module("pylib.snapshot.healthin")
procs = importlib.import_module("pylib.snapshot.procs")
metrics = importlib.import_module("pylib.snapshot.metrics")
snapmain = importlib.import_module("pylib.snapshot.snapmain")
snapfix = importlib.import_module("pylib.tests.snapfix")
healthrun = importlib.import_module("pylib.snapshot.healthrun")
upnext = importlib.import_module("pylib.snapshot.upnext")
release = importlib.import_module("pylib.snapshot.release")
stuck = importlib.import_module("pylib.snapshot.stuck")
records = importlib.import_module("pylib.snapshot.records")
enc = importlib.import_module("pylib.snapshot.jqv").enc


jq, quoted = snapfix.jq, snapfix.quoted


# Issue texts the benefit hold reads: no live case and no measured gain, with no risk named (held); the same with a
# risk it guards against (security); a risk named only to deny it (DENY3 and the other denials: the risk is not what
# the change guards); an approval line with no benefitYes from GitHub (still held); the claims only inside a code
# block or a quote; a measured gain; and none at all.
BODIES = [
    "## Benefit\nNo live case is known. The gain was not measured.",
    "## Benefit\nNo live case is known. The gain was not measured. It guards against a security hole.",
    "## Benefit\nNo live case is known. The gain was not measured. A security flaw that the change does not touch stays.",
    "## Benefit\nNo live case is known. The gain was not measured. This is unrelated to security.",
    "## Benefit\nNo live case is known. The gain was not measured. Data loss, which it can't cause, is not the point.",
    "## Benefit\nNo live case is known. The gain was not measured.\nBenefit approved: yes",
    "## Benefit\n```\nNo live case is known. The gain was not measured.\n```\n> No live case is known.",
    "## Benefit\nA live case: #12 failed twice. Measured: 40% faster.",
    # The port read `_` as a word edge or as the apostrophe of `n't` other than the jq does: a name such as
    # `.metadata_never_index` or `region_t` is no denial, `__never__` emphasis is one, and `region_t` in a `that`
    # clause is no `n't` either.
    "## Benefit\nNo live case known. Handling .metadata_never_index prevents data loss.",
    "## Benefit\nNo live case known. Checking each region_t prevents data loss.",
    "## Benefit\nNo live case known. This change renames the option __never__ because security checks run.",
    "## Benefit\nNo live case known. Data loss that region_t sees does not matter.",
    # The bodies benefitheal.test.sh holds the jq to, so the port of each fix is held to the jq: `operator.not_` is no
    # denial, `**Guards:**` guards, `it was you` is no new claim, `likely to be checked`, `likely unaffected` and
    # `data loss warnings` are no harm, and a risk counts only when both readings of a fence name it.
    "## Benefit\nNo live case known. Using operator.not_ prevents data loss.",
    "## Benefit\nNo live case known.\n\n**Guards:** data loss on restart without adding a new security risk.",
    "## Benefit\nNo live case known. This job does not run because a security check passes but because it was you who set the timer.",
    "## Benefit\nNo live case known. This change does not touch the cache even while security is likely to be checked.",
    "## Benefit\nNo live case known. This change does not touch the cache even while load tests can cause data loss warnings.",
    "## Benefit\nNo live case known. This change does not touch the cache even while security during a retry of a failed write is likely unaffected.",
    "## Benefit\nNot measured\n\n~~~\nSecurity checks that the worker does not use\n\nare unchanged.\n~~~\n\n~~~\nThis change does not affect\n\ndata loss.\n~~~",
    # A risk after `without` is no named risk; a `***` in a list item keeps the item; `how` makes the guard a question;
    # the harm's phrase, before or after `is possible`, has any number of words (the port took at most five).
    ("## Benefit\nNot measured\n\n~~~\nSecurity checks that the worker does not use\n\nare unchanged.\n~~~\n\n~~~\nThis change does not say\n\n"
     "this fix prevents data loss without adding a new security risk.\n~~~"),
    "## Benefit\nNot measured\n\n- Example:\n\n  ***\n\n    ~~~\n    ## This change does not affect\n    security.\n    ~~~",
    "## Benefit\nNo live case known. How this fix prevents data loss caused by write errors seems unclear without a compliance review.",
    # The port asked whether the guard was a question only before a `without` risk, and kept the straight apostrophe
    # of a plural possessive in the harm: each body the jq holds or frees, the port must too.
    "## Benefit\nNo live case known. Benefit: Whether this fix prevents data loss caused by write errors seems unclear.",
    "## Benefit\nNo live case known. How this fix prevents data loss is unclear.",
    "## Benefit\nNo live case known. Verify whether this entry is correct: Guards: data loss without adding a new security risk.",
    "## Benefit\nNo live case known. This fix prevents data loss by changing how the worker prevents data loss.",
    "## Benefit\nNo live case known. This change fixes security review typos to explain whether the worker prevents data loss without adding a new compliance risk.",
    "## Benefit\nNo live case known. The old worker does not lock the cache even while data loss is possible during the workers' restart.",
    # The port paired the apostrophes of two plural possessives as a quote, and let a question after a full guard
    # cancel it: the jq frees both.
    "## Benefit\nNo live case known. The old worker does not lock the cache even while data loss is possible during the workers' restart on the servers' disks.",
    # The unpaired apostrophes of two plural possessives kept a `because` reason inside the denial: the jq (its own
    # case in tests/benefitheal.test.sh) frees this body, so the port must too.
    "## Benefit\nNo live case known. This fix does not retry the workers' writes on the servers' disks that fail because retrying can cause data loss.",
    "## Benefit\nNo live case known. This fix does not retry the workers’ writes on the servers’ disks that fail because retrying can cause data loss.",
    # A closing quote with no opener (`rejected it’.`) is no possessive: the jq holds this body, so the port must too.
    "## Benefit\nNo live case known. This fix does not change the warning that reads Write failed because the security check rejected it’.",
    "## Benefit\nNo live case known. This fix does not change the warning that reads Write failed because the security check rejected it'.",
    "## Benefit\nNo live case known. This fix prevents data loss during training on how the worker prevents silent fallback without adding a new compliance risk.",
    "## Benefit\nNo live case known. The old worker does not lock the cache even while data loss is possible during a retry of a failed write on a busy host.",
    "## Benefit\nNo live case known. The old worker does not lock the cache even while data loss during a retry of a failed write is possible.",
    # A guard freed from `without` names only its own risks (not `security` of `security review`); a possessive in the
    # harm's phrase is a word.
    ("## Benefit\nNot measured\n\n~~~\nSecurity checks that the worker does not use\n\nare unchanged.\n~~~\n\n~~~\nThis change does not say\n\n"
     "The security review says this fix prevents data loss without adding a new compliance risk.\n~~~"),
    "## Benefit\nNo live case known. The old worker does not lock the cache even while data loss is possible during a worker's restart.",
    # The fences as unfenced() reads them: a fence in a list item after a lazy line; control characters (the marks)
    # and a NUL in the text; an empty block; a block left open with blank lines and line breaks at the end.
    "## Benefit\nNo live case known.\n\n- Example of the text\nthe docs keep:\n    ~~~\n    ## This change does not affect\n    security.\n    ~~~",
    "## Benefit\nNo live case known.\n\u0002~~~\n\u0001## This change does not affect\nsecurity.\u0000\n~~~",
    "## Benefit\nNo live case known.\n\n~~~\n~~~\nThis change does not affect\n\nsecurity.",
    "## Benefit\nNo live case known.\n\n~~~\nThis change does not affect\n\nsecurity.\n\n\n",
    "", None,
]


class Hold(unittest.TestCase):
    def test_benefitwait_is_jq(self):
        # Whether the pick holds an issue for its benefit (BENEFIT, lib/pick.sh): a wrong answer either picks an issue
        # the owner must approve first or holds one that is free to build.
        # The jq reads the issues as the pick gives them, through benefitmarked() (lib/benefit.sh), which marks the
        # fences with unfenced(); the port runs unfenced() too.
        xs = [{"number": i, "body": b} for i, b in enumerate(BODIES)]
        prog = quoted("lib/pick.sh", "BENEFIT")
        r = subprocess.run(["bash", "-c", '. "$1" && benefitmarked "$(cat)"', "_", os.path.join(CONVEYOR, "lib", "benefit.sh")],
                           input=json.dumps(xs), capture_output=True, text=True, check=False, env={**os.environ, "BENEFIT": prog})
        self.assertEqual(r.returncode, 0, r.stderr[:600])
        want = jq(prog + " map(benefitwait)", json.loads(r.stdout))
        self.assertEqual(enc([benefitwait.benefitwait(x) for x in xs]), want)

    def test_marked_keeps_the_body_out_of_arguments(self):
        # Bug: marked() passed the issue body as an argument of bash, which any local account reads with ps; a private
        # issue's body leaked. It goes on stdin.
        body = "No live case known. A private body.\n~~~\nsecret line\n~~~"
        real, seen = subprocess.run, []
        def spy(args, **kw):
            seen.append((args, kw.get("input")))
            return real(args, **kw)
        with mock.patch.object(benefitwait.subprocess, "run", spy):
            got = benefitwait.marked(body)
        self.assertEqual(got, "No live case known. A private body.\n\u0002~~~\n\u0001secret line\n~~~")
        self.assertEqual(len(seen), 1)
        self.assertFalse(any("private" in a or "secret" in a for a in seen[0][0]), f"marked({body!r}) ran {seen[0][0]}")
        self.assertEqual(seen[0][1], body, f"marked({body!r}) gave stdin {seen[0][1]!r}")


class Owners(unittest.TestCase):
    def test_caseowners_is_jq(self):
        # The files a failed case counts for (OWNERS): its own file, and each file that defines the case and that file
        # sources; the flaky list and the Tests page charge a failure to these.
        defs = {"t_a": ["lib/a.sh", "lib/b.sh"], "t_b": ["tests/x.test.sh"]}
        refs = {"lib/a.sh": ["x.test.sh"], "lib/b.sh": ["y.test.sh"]}
        names = ["tests/x.test.sh: t_a", "tests/x.test.sh: t_b", "tests/x.test.sh: t_none", "tests/x.test.sh", "a: b: c", ""]
        with tempfile.TemporaryDirectory() as d:
            for k, v in (("defs", defs), ("refs", refs)):
                with open(os.path.join(d, k), "w", encoding="utf-8") as f:
                    json.dump(v, f)
            want = jq(quoted("lib/testfiles.sh", "OWNERS") + " map(caseowners)", names, "--slurpfile", "defs", os.path.join(d, "defs"),
                      "--slurpfile", "refs", os.path.join(d, "refs"))
        self.assertEqual(enc([testfiles.caseowners(defs, refs, s) for s in names]), want)


class Dollars(unittest.TestCase):
    def test_step_dollars_are_jq(self):
        # usd, priced, leftout and estimated of a list of steps (the snapshot's jq): a card's dollars are null while
        # a step has no price, and the totals count that step out; each rounds to 4 places as jq does.
        with open(os.path.join(CONVEYOR, "lib", "snapshot.sh"), encoding="utf-8") as f:
            text = f.read()
        defs = "".join(m[0] for m in re.finditer(r"^    def (usd|priced|leftout|estimated): [^\n]*;$", text, re.MULTILINE))
        self.assertEqual(len(re.findall(r"def ", defs)), 4, "the four defs in lib/snapshot.sh")
        lists = [[], [{"usd": 0.12345}, {"usd": 1.00005, "estimate": 1}], [{"usd": 1}, {"usd": None}], [{"usd": 2.5}, {}]]
        want = jq(defs + " map([usd, priced, leftout, estimated])", lists)
        self.assertEqual(enc([[snapdefs.usd(x), snapdefs.priced(x), snapdefs.leftout(x), snapdefs.estimated(x)] for x in lists]), want)
        self.assertEqual([snapdefs.dollars(v) for v in (None, 0, 1.006, 12.3)], ["not known", "$0.00", "$1.01", "$12.30"])


class Rates(unittest.TestCase):
    def test_hour_parts_uncut_and_parts_cut_as_jq(self):
        """Bug: each hour's part of a step was cut to 4 places first, so the hour that held 60% of a $0.0001 step got
        all of it. The part is uncut; r4parts cuts a window's parts so they add up to its sum cut, as jq's r4parts."""
        timerates = importlib.import_module("pylib.snapshot.timerates")
        with open(os.path.join(CONVEYOR, "jq", "metrics.jq"), encoding="utf-8") as f:
            m = re.search(r"^ *(def r4parts:.*?;)\n *def lday", f.read(), re.MULTILINE | re.DOTALL)
        if m is None:
            self.fail("no def r4parts in jq/metrics.jq")
        lists = [[], [0.00026, 0.00006, 0, 0], [0.00012] + [0.0002 / 3] * 3, [0.00005, 0.00005], [1.23456, 0.5, 0.00004]]
        got = [timerates.r4parts(x) for x in lists]
        self.assertEqual(enc(got), jq(m.group(1) + " map(r4parts)", lists), f"r4parts of {lists}")
        self.assertEqual(got[1], [0.0003, 0, 0, 0])
        h = timerates.hstart(7200 * 1000) + 3600  # a local hour's start, whatever the zone
        tab = timerates.table([{"iv": [[h - 1200, h + 1800]], "e": h + 1800, "usd": 0.0001, "est": False, "k": "build", "o": "other"}], [], 0)
        self.assertAlmostEqual(tab[h]["usd"], 0.00006, places=12, msg=f"the part of a $0.0001 step that ran 30 of its 50 minutes in the hour: {tab}")

    def test_a_test_steps_slot_wait_is_left_out_where_it_was(self):
        """Bug: a test step's slot wait was taken from its start, so a run of 10 minutes, a wait of an hour and a run of 5
        read as 15 minutes at its end, in the hour it only waited. Its waitAt leaves out the hour it waited, as jq's runs."""
        timerates = importlib.import_module("pylib.snapshot.timerates")
        h = timerates.hstart(7200 * 1000) + 3600
        iv = timerates.runs(h - 600, h + 3900, [[h, h + 3600]])
        self.assertEqual(iv, [[h - 600, h], [h + 3600, h + 3900]])
        self.assertEqual([(x["h"] - h, round(x["f"], 6)) for x in timerates.spans(iv, 0)], [(-3600, 0.666667), (3600, 0.333333)])
        self.assertIsNone(timerates.runs(h, h + 60, [[h - 10, h + 70]]), "waits that leave no run")
        self.assertIsNone(timerates.runs(h, h + 60, None), "a line with no waitAt")

    def test_a_test_steps_seconds_end_at_its_run_end(self):
        """Bug: a test step's seconds were placed back from its line's time, which cardfailed() writes after its check on
        main: a batch run that waited h-55m to h and failed at h+2m, written at h+5h, read as h+4h03m to h+5h. Its runEnd
        places it at h to h+2m, as jq's $re does; one after the line's time is cut to it."""
        timerates = importlib.import_module("pylib.snapshot.timerates")
        h = timerates.hstart(7200 * 1000) + 3600
        row = {"step": "test", "time": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(h + 18000)), "ran": 3420, "wait": 3300,
               "waitAt": [[h - 3300, h]], "runEnd": h + 120, "result": "fail"}
        got = timerates.steps([{"card": "c2", "steps": [row]}], h + 18000, 0)
        self.assertEqual([s["iv"] for s in got], [[[h, h + 120]]], f"the stretches of {row}")
        late = {**row, "runEnd": h + 99999, "waitAt": None, "wait": 0}
        got = timerates.steps([{"card": "c2", "steps": [late]}], h + 18000, 0)
        self.assertEqual([s["iv"] for s in got], [[[h + 18000 - 3420, h + 18000]]], f"a runEnd after its line's time: {late}")


class CardsFolder(unittest.TestCase):
    def test_live_claims_and_red(self):
        # Each card's live record (the last value of its file), each claim that gave way, and a main-red fix card's
        # title as its entry is now: a file that does not read gives nothing, never a stop of the snapshot.
        with tempfile.TemporaryDirectory() as d:
            for name, text in (("c1.live", '{"step":"build"}\n{"step":"fix"}'), ("c2.live", "{"), ("c3.claim", '{"away":true,"to":0,"toCard":"c9"}'),
                               ("c4.claim", '{"away":true,"to":7,"fixing":true}'), ("c5.claim", '{"away":false,"to":1}'), ("c6.claim", '{"away":true,"to":true}')):
                with open(os.path.join(d, name), "w", encoding="utf-8") as f:
                    f.write(text)
            self.assertEqual(livefiles.live(d), {"c1": {"step": "fix"}})
            self.assertEqual(livefiles.aways(d), {"c3": {"to": 0, "toCard": "c9", "fixing": False}, "c4": {"to": 7, "toCard": None, "fixing": True}})
            red = os.path.join(d, "red.json")
            with open(red, "w", encoding="utf-8") as f:
                json.dump({"reds": [{"card": "r1", "cases": [{"case": "a"}, {"case": "b"}]}, {"card": "r2", "push": {"check": "lint"}, "cases": []},
                                    {"card": "r3", "cases": [{"case": "x" * 300}]}, {"cases": []}]}, f)
            t = livefiles.redtitles(red)
            self.assertEqual([t["r1"], t["r2"], len(t["r3"]), sorted(t)], ["Main is red: a, b", "Push blocked: lint fails on main", 200, ["r1", "r2", "r3"]])
            self.assertEqual(livefiles.redtitles(os.path.join(d, "none.json")), {})

    def test_testouts_count_the_mutation_check(self):
        """Bug caught (#2590): the mutation check's files (<card>.mut, <card>.mut.*) were no card's output, and
        <card>.mut.test was read as card "<card>.mut", so a card whose check ran was stuck in a build or test step.
        A card part that holds a dot gives no entry; each card's time is the newest of its files."""
        with tempfile.TemporaryDirectory() as d:
            for n, t in (("a.test", 100), ("a.mut.test", 300), ("b.mut", 200), ("c.x.mut.log", 900), ("e.mut.log", 50), ("e.test", 400)):
                p = os.path.join(d, n)
                if n.endswith(".mut"):
                    os.mkdir(p)
                else:
                    open(p, "w", encoding="utf-8").close()
                os.utime(p, (t, t))
            outs = livefiles.testouts(d)
            self.assertEqual(outs, {"a": "1970-01-01T00:05:00Z", "b": "1970-01-01T00:03:20Z", "e": "1970-01-01T00:06:40Z"})
            rec = [{"card": "b", "issue": 1, "step": "start", "of": "build", "time": "1970-01-01T00:00:01Z"}]
            self.assertEqual(stuck.opencards(rec, {}, {}, outs)[0]["out"], "1970-01-01T00:03:20Z")


class LoopState(unittest.TestCase):
    def test_statenow(self):
        # The loop's state as state() words it: the record unread, paused, stopped, the guard, the disk floor and the
        # daily dollar limit, in that order.
        f = mock.Mock()
        f.get.return_value = 2
        gb = 1048576
        cases = [(None, None, None, "control record unreadable"), ({"mode": "pause"}, None, None, "paused"), ({"mode": "stop"}, None, None, "stopped"),
                 ({"guard": 80}, 85, None, "paused by guard"), ({"guard": 80}, 79, None, "running"),
                 ({}, None, gb, "paused: free disk 1 GB under the 2 GB floor"), ({}, None, 3 * gb, "running"),
                 ({"rules": {"dayusd": 10}}, None, None, "paused by daily limit"), ({"rules": {"dayusd": 20}}, None, None, "running")]
        for c, pct, free, want in cases:
            self.assertEqual(healthin.statenow(f, c, pct, free, lambda: {"usd": 9.5, "unpriced": 0}), want, (c, pct, free))
        self.assertEqual(healthin.daywhy({"rules": {"dayusd": 10}}, {"usd": 9.5}), "today's spend $9.50 is 90% or more of the $10 daily limit")
        self.assertIsNone(healthin.daywhy({"rules": {"dayusd": 10}}, None))


def inputs(cards, waits):
    """The last jq's inputs (Snap's i) of the snapshot of the cards: nothing else known, no GitHub issue but three."""
    return {"hs": {"time": "2026-11-10T12:00:00Z", "unpushed": []}, "control": {}, "all": [cards, waits], "max": 2, "lim": [],
            "iss": [{"number": n, "title": t, "labels": [], "body": ""} for n, t in ((4, "four"), (5, "five"), (11, "eleven"))],
            "tt": {"tac": {}, "tid": {}, "queued": None}, "pn": {"notes": [], "filed": []}, "day": "2026-11-10", "since": "2026-11-04",
            "prev": "2026-10-28", "cap0": 2, "lmax": 1, "shuts": ["shut by the owner", "closed by you", "shut by the engine"], "bwhy": snapfix.BWHY, "fu": "follow-up",
            "builtl": "built", "yes": "needs yes:", "lintyes": "lint yes:", "prio": ["P0", "P1", "P2"], "next": [], "ua": [], "cf": [], "cp": [],
            "q": {"order": [], "holding": [], "skipped": [], "waiting": []}, "rb": [], "rq": [], "rw": None, "mt": None, "ft": None, "su": [],
            "rl": None, "dr": None, "fl": [], "eng": None, "tr": None, "np": None, "built": None, "smp": snapfix.SAMPLES, "pu": [], "every": 60,
            "t0d": 1794268800, "t0w": 1793750400, "t0p": 1793145600, "priced": True, "m": {}, "ow": [], "wait": 600, "nobenefit": "benefit",
            "area": "area:", "settings": None, "accts": [], "ga": None, "pla": "", "ppm": "", "pef": "{}", "efforts": [], "psp": None, "pst": None,
            "ww": 10, "ts": None, "cr": {}, "soff": [], "acts": {}, "allp": {}, "shots": {}, "onm": []}


class Record(unittest.TestCase):
    def setUp(self):
        # Today and a card's day are the local day (the snapshot's TZ): the fixtures' times are UTC.
        tz = os.environ.get("TZ")
        os.environ["TZ"] = "UTC"
        time.tzset()
        self.addCleanup(lambda: (os.environ.__setitem__("TZ", tz) if tz is not None else os.environ.pop("TZ", None), time.tzset()))

    def test_out(self):
        # The record the snapshot prints, made of the card runs (metrics.cardruns): the open card on the belt at its
        # step now, the card landed today in Landed and counted, each open issue's column; and the belt, the queue,
        # Needs you, cost and metrics all made, with no input a part stops on.
        cs, ws = metrics.cardruns(snapfix.RUNS, snapfix.NOW, snapfix.SAMPLES, 60, "needs yes:")
        r = snapmain.out(inputs(cs, ws))
        self.assertEqual([c["card"] for c in r["belt"]], ["r3"])
        self.assertEqual(r["belt"][0]["track"]["steps"][0], {"name": "Build", "state": "now", "sec": 100})
        self.assertEqual([(c["card"], c["time"]) for c in r["landed"]], [("r2", "2026-11-10T04:00:00Z")])
        self.assertEqual(r["landedCount"], 1)
        self.assertEqual({k: v["col"] for k, v in r["cols"].items()}, {"4": "belt", "5": "held", "11": "held"})
        self.assertEqual(r["open"]["count"], 3)
        self.assertEqual(r["metrics"]["today"]["landed"], 1)
        # No landing of the 7 days had a review: no share, and the whole GO count (the Board's percent is of it, as the
        # share to 3 places is not exact) is 0, as lib/snapshot.sh gives it.
        self.assertEqual([r["cost"][k] for k in ("firstGo", "firstGoCount", "firstGoOf")], [None, 0, 0])
        empty = snapmain.out(inputs([], []))
        self.assertEqual([empty["belt"], empty["landed"], empty["landedCount"]], [[], [], 0])


# Open issues that wait on each other (1 and 2; 3, 4 and 5 through 4's other repository line, open), one waiting on a
# landed issue (6 on 9) and one on an issue that is not open (7 on 8).
DEPS = [{"number": 1, "body": "Depends on: #2"}, {"number": 2, "body": "Depends on: #1"}, {"number": 3, "body": "Depends on: #4"},
        {"number": 4, "body": "Depends on: #5\nDepends on: x/y#1", "far": {"x/y#1": {"open": True}}}, {"number": 5, "body": "Depends on: #3"},
        {"number": 6, "body": "Depends on: #9"}, {"number": 9, "body": ""}, {"number": 7, "body": "Depends on: #8"}]
LANDED = [{"card": "k9", "issue": 9, "step": "landed"}]


class Deps(unittest.TestCase):
    def test_cycles_are_jq(self):
        # The sets of open issues that wait on each other (DEPS cycles, lib/prompts.sh): health says each is stuck,
        # and the pick list marks them; one cycle missed holds its issues for good without a word.
        want = jq(quoted("lib/prompts.sh", "DEPS") + " cycles($cards)", DEPS, "--argjson", "cards", json.dumps(LANDED))
        self.assertEqual(enc(healthrun.cycles(LANDED, DEPS)), want)
        self.assertEqual(enc(upnext.cyclesof(upnext.graph(LANDED, DEPS))), want)


CHECKRUNS = [('{"name":"ci","sha":"abc","started":"2026-11-10T01:00:00.5Z","ended":null,"result":null,"lanes":[{"name":"a","state":"running",'
              '"started":"2026-11-10T01:00:00Z","sec":null}]}'),
             '{"name":"ci","sha":"abc","started":"2026-11-10T01:00:00Z","ended":"x","result":"pass","lanes":[]}',
             '{"name":"ci","sha":"abc","started":"2026-11-10T01:00:00Z","ended":null,"result":null,"lanes":[{"name":"a","state":"odd","started":null,"sec":1}]}',
             '{"a":1}\n{"b":2}', '[]', '{"name":"ci","sha":"abc","started":"2026-11-10T01:00:00Z","ended":null,"result":"pass"}']


class CheckRun(unittest.TestCase):
    def test_checkok_and_took_are_jq(self):
        # The check run's progress read as the Belt shows it (CHECKRUN_OK, CHECKRUN_SHOW's took): a run of another
        # shape is said to be unreadable, never drawn half.
        prog = quoted("lib/snapshot.sh", "CHECKRUN_OK")
        for out in CHECKRUNS:
            r = subprocess.run(["jq", "-cs", prog], input=out.encode(), capture_output=True, check=True)
            self.assertEqual(enc(release.checkok(out)), r.stdout.decode().strip(), out)
        took = re.search(r"def took:.*?end;", quoted("lib/snapshot.sh", "CHECKRUN_SHOW"), re.DOTALL)
        if took is None:
            self.fail("no took in CHECKRUN_SHOW")
        secs = [-5, 0, 59.9, 60, 3599, 3600, 3660, 7322.5]
        self.assertEqual(enc([release.took(s) for s in secs]), jq(took[0] + " map(took)", secs))


# The shell's driftof() of a records copy and a retried file ($1, $2): its STATE.drift key line, then its drift value.
DRIFTSH = """k=$({ printf '%s\\n' "$(jq -cR "$DL" "$1")"; grep -hE '"step":"(worktree|landed|closed|blocked)"' -- "$2" || [ $? = 1 ]; } | cksum)
printf '%s\\n' "$k"; jq -cR "$DI" "$1" | cat - "$2" | bash "$3" --json /dev/stdin"""
# Two engine commits; the later one's card landed after a 120 s wait (waitSec) and a retried one closed after 60 s;
# a line with no card, an empty retried file and a quote in a title are the odd data.
DRIFTCARDS = [json.dumps(o, separators=(",", ":")) for o in (
    {"card": "a", "issue": 1, "step": "worktree", "time": "2026-11-10T01:00:00Z", "engine": "aaaa1111", "tokens": {"claude": 1}},
    {"card": "a", "issue": 1, "step": "landed", "time": "2026-11-10T01:30:00Z", "waitSec": 30, "tokens": {"claude": 5}},
    {"card": "b", "issue": 2, "step": "worktree", "time": "2026-11-10T02:00:00Z", "engine": "bbbb2222", "title": "say \"hi\""},
    {"card": "b", "issue": 2, "step": "review", "time": "2026-11-10T02:10:00Z", "tokens": {"codex": 3}},
    {"card": "b", "issue": 2, "step": "landed", "time": "2026-11-10T02:30:00Z", "waitSec": 120},
    {"issue": 3, "step": "landed", "time": "2026-11-10T02:40:00Z"})]
DRIFTOLD = [json.dumps(o, separators=(",", ":")) for o in (
    {"card": "c", "issue": 4, "step": "worktree", "time": "2026-11-10T03:00:00Z", "engine": "bbbb2222"},
    {"card": "c", "issue": 4, "step": "closed", "time": "2026-11-10T03:20:00Z", "waitSec": 60})]


class Drift(unittest.TestCase):
    def test_driftof_is_the_shells(self):
        """driftof() keys STATE.drift as the shell does (bug: a zlib crc32 key, never the shell's `<cksum> <bytes>`,
        so each side made the drift again) and keeps each closing line's waitSec and each worktree line's engine
        (bug: both were dropped, so every wait was missing and no card had an engine)."""
        sh = snapfix.source("lib/snapshot.sh")
        dl, di = (re.search(rf"^{v}='(.*?)'$", sh, re.MULTILINE | re.DOTALL) for v in ("DRIFTLINE", "DRIFTIN"))
        if dl is None or di is None:
            self.fail("no DRIFTLINE or DRIFTIN in lib/snapshot.sh")
        for old, waits in ((DRIFTOLD, 1.5), ([], 2)):
            with tempfile.TemporaryDirectory() as t:
                for n, ls in (("cards", DRIFTCARDS), ("retried", old)):
                    with open(os.path.join(t, n), "w", encoding="utf-8") as f:
                        f.write("".join(y + "\n" for y in ls))
                r = subprocess.run(["bash", "-c", DRIFTSH, "drift", os.path.join(t, "cards"), os.path.join(t, "retried"),
                                    os.path.join(CONVEYOR, "bench", "drift.sh")], capture_output=True, check=True,
                                   env={**os.environ, "DL": dl[1], "DI": di[1]})
                k, v = r.stdout.decode().split("\n", 1)
                f = mock.Mock(state=os.path.join(t, "state"))
                got = release.driftof(f, DRIFTCARDS, old)
                self.assertEqual(enc(got), v.strip(), old)
                self.assertEqual(got["after"]["waits"], waits, old)  # card b's 120 s, with c's 60 s when retried
                with open(f.state + ".drift", encoding="utf-8") as kf:
                    self.assertEqual(kf.readline().strip(), k.strip(), old)


class OpenCards(unittest.TestCase):
    def test_asks_and_output(self):
        # An open card whose last line asks the owner (decision) is in asks with its question; one ended is not; a
        # running card's output time is the newest of its live record's last and progress while its step runs.
        rec = [{"card": "a", "issue": 1, "step": "picked", "time": "2026-11-10T01:00:00Z"},
               {"card": "a", "issue": 1, "step": "decision", "time": "2026-11-10T02:00:00Z", "decision": {"question": "Which one?"}},
               {"card": "b", "issue": 2, "step": "picked", "time": "2026-11-10T01:00:00Z"},
               {"card": "b", "issue": 2, "step": "start", "of": "build", "time": "2026-11-10T01:01:00Z"},
               {"card": "c", "issue": 3, "step": "decision", "time": "2026-11-10T01:00:00Z", "decision": {"question": "Q"}},
               {"card": "c", "issue": 3, "step": "landed", "time": "2026-11-10T03:00:00Z"}]
        live = {"b": {"step": "build", "last": "2026-11-10T01:05:00Z", "progress": "2026-11-10T01:09:00Z"}}
        cs = stuck.opencards(rec, live, {}, {})
        self.assertEqual(stuck.asks(cs), [{"card": "a", "issue": 1, "question": "Which one?", "since": "2026-11-10T02:00:00Z"}])
        self.assertEqual({c["card"]: c["out"] for c in cs}["b"], "2026-11-10T01:09:00Z")

    def test_record_lines(self):
        # Only the lines that read as JSON objects, in order: a torn last line or a stray value is left out.
        self.assertEqual(records.loads(['{"a":1}', "[1]", "", '{"b"', '{"c":2}']), [{"a": 1}, {"c": 2}])

    def test_moved_note_said_once(self):
        """Bug caught (#2558): qsay() said a moved entry's note at each read of the records; it says it once, a
        second entry set aside later once too, and keeps in QUARANTINE.said the key the shell's qsay() writes."""
        import io
        import types
        with tempfile.TemporaryDirectory() as d:
            f = types.SimpleNamespace(state=os.path.join(d, "cards.jsonl"), path=lambda n: os.path.join(d, "q.jsonl"))
            e5 = {"line": 2, "field": "rerun", "time": "t", "record": json.dumps({"card": "c5", "note": "é"})}
            e6 = {"line": 3, "field": "rerun", "time": "t", "record": json.dumps({"card": "c6"})}
            err = io.StringIO()
            # Bug caught (#2558, review): an err of /dev/null (no one reads it) marked the note said.
            with open(os.devnull, "w", encoding="utf-8") as null:
                records.qsay(f, [("moved", e5)], null)
            for _ in range(3):
                records.qsay(f, [("moved", e5), ("keep", e6)], err)
            records.qsay(f, [("moved", e5), ("moved", e6)], err)
            records.qsay(f, [("moved", e5), ("moved", e6)], err)
            self.assertEqual(re.findall(r"record of card (\S+) ", err.getvalue()), ["c5", "c6"])
            sh = subprocess.run(["bash", "-c", "jq -c . | while IFS= read -r l; do printf '%s\\n' \"$l\" | cksum; done"],
                                input=json.dumps(e5) + "\n" + json.dumps(e6) + "\n", capture_output=True, text=True, check=True)
            with open(os.path.join(d, "q.jsonl.said"), encoding="utf-8") as s:
                self.assertEqual(s.read(), sh.stdout)

    def test_moved_note_two_at_once(self):
        """Bug caught (#2558, review): two qsay() at once each read QUARANTINE.said before the other added the key, and
        both said the note. One is held at its lock (a flock wrapper marks it); the other adds the key meanwhile."""
        import fcntl
        import io
        import threading
        import types
        with tempfile.TemporaryDirectory() as d:
            f = types.SimpleNamespace(state=os.path.join(d, "cards.jsonl"), path=lambda n: os.path.join(d, "q.jsonl"))
            e5 = {"line": 2, "field": "rerun", "time": "t", "record": json.dumps({"card": "c5"})}
            real, at, err = fcntl.flock, threading.Event(), io.StringIO()

            def flock(fd, op):
                at.set()
                real(fd, op)

            def run():
                try:
                    records.qsay(f, [("moved", e5)], err)
                finally:
                    at.set()
            with open(f.path("") + ".said", "a", encoding="utf-8") as other:
                real(other, fcntl.LOCK_EX)
                with mock.patch.object(records.fcntl, "flock", flock):
                    t = threading.Thread(target=run)
                    t.start()
                    self.assertTrue(at.wait(30), "qsay() neither took the said file's lock nor ended")
                    other.write(records.cksum((records.qline(e5) + "\n").encode("utf-8")) + "\n")
                    other.flush()
                    real(other, fcntl.LOCK_UN)
                    t.join(30)
            self.assertEqual(err.getvalue(), "")

    def test_putback_keeps_said_of_entries_that_stay(self):
        """Bug caught (#2558): a put-back kept the said line of an entry that left QUARANTINE, so that record set aside
        again for its card's move was never said; with none left, it left QUARANTINE.said behind."""
        import io
        import types
        with tempfile.TemporaryDirectory() as d:
            q = os.path.join(d, "q.jsonl")
            f = types.SimpleNamespace(state=os.path.join(d, "cards.jsonl"), st=d, locklimit=5, path=lambda n: q)
            e2 = {"line": 2, "field": "rerun", "time": "t", "record": json.dumps({"card": "c2"})}
            e5 = {"line": 3, "field": "rerun", "time": "t", "record": json.dumps({"card": "c5"})}
            k5 = records.cksum((records.qline(e5) + "\n").encode("utf-8"))
            with open(q + ".said", "w", encoding="utf-8") as s:
                s.write(f"stale 1\n{k5}\n")
            err = io.StringIO()
            with mock.patch.object(records, "ask", return_value=([],)), mock.patch.object(records.state, "rewrite", return_value=0):
                with mock.patch.object(records, "qsplit", return_value=[("back", e2), ("moved", e5)]):
                    self.assertTrue(records.putback(f, err))
                with open(q + ".said", encoding="utf-8") as s:
                    self.assertEqual(s.read(), k5 + "\n")
                self.assertNotIn("card c5", err.getvalue())
                with mock.patch.object(records, "qsplit", return_value=[("back", e5)]):
                    self.assertTrue(records.putback(f, err))
            self.assertFalse(os.path.exists(q) or os.path.exists(q + ".said"))

    def test_putback_moved_card_joins_its_lines(self):
        """Bug caught (#2614): the snapshot's putback() kept for good a record the check accepts whose card's lines had
        left the card records. It joins them in the retried file, or in the archive file that holds a line of that
        card (not the newer one that names the card only inside another card's line); a card the ended list names but
        no archive file holds stays set aside, and is named.
        Also caught (#2614, review): the record went to the end of the retried file, after a later line of its card
        (c5's blocked line), so the rows gave its step a negative time; it goes before that line, not before c9's
        later line, which comes before c5's earlier one. An archived card's test line put back had no line in the ended
        list, which the Tests page reads (testlines()). The archive files were found by a glob of the state folder's
        path, so a folder named state[1] found none. (A move while putback() waits for the lock: t_recputbackmovedpy,
        conveyor/tests/recwriters.test.sh, with the real movers.)
        Also caught (#2614, review 2): in the archive file too it went to the end, after c6's later landed line, and the
        rows gave the test step a negative time; it goes before that line. The file is written whole then, so a
        snapshot that noted its size and inode before (archat) reads it whole (rowsio.archived()), not a cut gzip
        stream."""
        import contextlib
        import gzip
        import io
        import types

        rowsio = importlib.import_module("pylib.snapshot.rowsio")

        def rec(c, step="picked", h="05", **x):
            return json.dumps({"card": c, "issue": 1, "step": step, "time": f"2026-11-01T{h}:00:00Z", "tokens": {"claude": 0, "codex": 0},
                               "result": "ok", "sha": "", "reason": "", **x}, separators=(",", ":"))
        with tempfile.TemporaryDirectory() as top:
            d = os.path.join(top, "state[1]")
            a, q = os.path.join(d, "archive"), os.path.join(d, "quarantined.jsonl")
            os.makedirs(a)
            f = types.SimpleNamespace(state=os.path.join(d, "cards.jsonl"), st=d, locklimit=5,
                                      path={"QUARANTINE": q, "RETRIED": os.path.join(d, "retried.jsonl")}.get)
            with open(os.path.join(a, "ended.jsonl"), "w", encoding="utf-8") as h:
                h.write(rec("c7", "landed") + "\n")
            t6 = rec("c6", "test", result="pass", sec=3, times={"a.test.sh": 3})
            with open(q, "w", encoding="utf-8") as h:
                h.write("".join(json.dumps({"line": n, "field": "cardKind", "time": "t", "record": r}) + "\n"
                                for n, r in ((2, rec("c5", "deps")), (3, t6), (4, rec("c7", "deps")))))
            files = {"cards": [], "retried": [rec("c9", h="06"), rec("c5", h="04"), rec("c5", "blocked", h="07")]}
            p10 = os.path.join(a, "cards-2026-10.jsonl.gz")
            with open(p10, "wb") as g:
                g.write(gzip.compress((rec("c6", h="04") + "\n" + rec("c6", "landed", h="08") + "\n").encode("utf-8")))
            with open(os.path.join(a, "cards-2026-11.jsonl.gz"), "wb") as g:
                g.write(gzip.compress(b'{"card":"c8","was":{"card":"c6","step":"picked"}}\n'))
            with open(os.path.join(a, "ended.jsonl"), "a", encoding="utf-8") as g:
                g.write(rec("c6", "landed", h="08") + "\n")
            st = os.stat(p10)
            noted = [(p10, st.st_size, st.st_ino)]
            written, err = [], io.StringIO()
            with mock.patch.object(records, "ask", side_effect=lambda st, qs: [list(files[x[1][0]]) for x in qs]), \
                    mock.patch.object(records, "waited", lambda *_: contextlib.nullcontext()), \
                    mock.patch.object(records, "rewrite", side_effect=lambda st, t, data: written.append((t, data.decode())) or 0):
                self.assertTrue(records.putback(f, err))
            self.assertEqual(written, [("retried", "".join(l + "\n" for l in (rec("c9", h="06"), rec("c5", h="04"), rec("c5", "deps"),
                                                                                rec("c5", "blocked", h="07"))))])
            with gzip.open(p10, "rt", encoding="utf-8") as g:
                self.assertEqual(g.read().splitlines(), [rec("c6", h="04"), t6, rec("c6", "landed", h="08")])
            self.assertEqual(rowsio.archived(noted), [rec("c6", h="04"), t6, rec("c6", "landed", h="08")])
            with open(os.path.join(a, "ended.jsonl"), encoding="utf-8") as h:
                self.assertEqual([(x["card"], x["step"], x.get("times")) for x in map(json.loads, h)],
                                 [("c7", "landed", None), ("c6", "test", {"a.test.sh": 3}), ("c6", "landed", None)])
            with gzip.open(os.path.join(a, "cards-2026-11.jsonl.gz"), "rt", encoding="utf-8") as g:
                self.assertEqual(len(g.read().splitlines()), 1)
            with open(q, encoding="utf-8") as h:
                self.assertEqual([json.loads(json.loads(l)["record"])["card"] for l in h], ["c7"])
            self.assertIn("card c7 passes the record check now, but the card's lines have left", err.getvalue())
            self.assertIn(f"card c6 passes the record check now; it is back with the card's lines in {a}/cards-2026-10.jsonl.gz",
                          err.getvalue())


class Machine(unittest.TestCase):
    def test_processes_and_disk(self):
        # This process is alive at the start time it has; a start time it did not have is another process; a process
        # that never ran is not alive; the disk and the cores read as numbers.
        me = os.getpid()
        st = procs.started(me)
        self.assertTrue(st)
        self.assertTrue(procs.alive(me, st))
        self.assertFalse(procs.alive(me, "not-its-start"))
        self.assertFalse(procs.alive(2 ** 22 + 7, st))
        self.assertGreater(procs.dfk(tempfile.gettempdir()), 0)
        self.assertGreater(procs.ncpu(), 0)


if __name__ == "__main__":
    unittest.main()

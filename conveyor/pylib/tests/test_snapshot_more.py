# SPDX-License-Identifier: Apache-2.0
"""More of the snapshot's port (pylib/snapshot/) on fixtures: the benefit hold of the pick (BENEFIT, lib/benefit.sh),
the files a failed test case counts for (OWNERS, lib/testfiles.sh), each against that jq run on the same fixtures; the
dollars of a list of steps, the check run's progress and the drift watch, against fixed values; the cards folder's live records, claims and main-red titles; the loop's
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
# unit: conveyor/pylib/snapshot/upnext.py
# unit: conveyor/pylib/snapshot/cards.py
# unit: conveyor/pylib/snapshot/release.py
# unit: conveyor/pylib/snapshot/stuck.py
# unit: conveyor/pylib/snapshot/records.py
import calendar
import contextlib
import importlib
import io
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
snapopen = importlib.import_module("pylib.snapshot.snapopen")
livefiles = importlib.import_module("pylib.snapshot.livefiles")
healthin = importlib.import_module("pylib.snapshot.healthin")
procs = importlib.import_module("pylib.snapshot.procs")
metrics = importlib.import_module("pylib.snapshot.metrics")
snapmain = importlib.import_module("pylib.snapshot.snapmain")
snapfix = importlib.import_module("pylib.tests.snapfix")
healthrun = importlib.import_module("pylib.snapshot.healthrun")
upnext = importlib.import_module("pylib.snapshot.upnext")
cards = importlib.import_module("pylib.snapshot.cards")
release = importlib.import_module("pylib.snapshot.release")
stuck = importlib.import_module("pylib.snapshot.stuck")
records = importlib.import_module("pylib.snapshot.records")
enc = importlib.import_module("pylib.snapshot.jqv").enc


jq, quoted = snapfix.jq, snapfix.quoted


# Issue texts the benefit hold reads: a `Benefit:` or `Guards:` claim (held); one with a named risk (still held);
# prose with no claim line, a claim line with no unmeasured token, one with no space after the label or indented, and
# an approval line (none held: only benefitYes releases a claim); the claims only inside a code fence (not held).
BODIES = [
    "Speed up the cache.\nBenefit: Not measured.",
    "Keep the log.\nGuards: compliance. NO LIVE CASE known.",
    "Write first.\nBenefit: No live case known.\nGuards: data loss.",
    "Speed up the cache.\nNo live case is known. The gain was not measured.",
    "Speed up the cache.\nBenefit: Saves 2 s a run.",
    "Speed up the cache.\nBenefit:Not measured.\n  Benefit: Not measured.",
    "Speed up the cache.\nBenefit: Not measured.\nBenefit approved: yes",
    "Fix the docs.\n```\nBenefit: Not measured.\n```\n> Benefit: Not measured.",
    "Fix the docs.\r\n```\r\nBenefit: Saves 2 s.\r\n```\r\nBenefit: Not measured.\r\n",
    "Fix the docs.\n\n- Example:\n\n  ***\n\n    ~~~\n    Benefit: Not measured.\n    ~~~",
    # The fences as unfenced() reads them: a fence in a list item after a lazy line; control characters (the marks)
    # and a NUL in the text; an empty block; a block left open with blank lines and line breaks at the end.
    "Fix the docs.\n\n- Example of the text\nthe docs keep:\n    ~~~\n    Benefit: Not measured.\n    ~~~",
    "Fix the docs.\n\u0002~~~\n\u0001Benefit: Not measured.\nGuards: No live case.\u0000\n~~~",
    "Fix the docs.\nBenefit: No live\u0000 case known.\nGuards: not measured\u0000",
    "Fix the docs.\n\n~~~\n~~~\nBenefit: Not measured.",
    "Fix the docs.\n\n~~~\nBenefit: Not measured.\n\n\n",
    "", None,
    # #17: `Benefit: Not measured`, `Security` in a first fence and a guard sentence in a second whose time phrase
    # (`during security reviews`) names a risk the fix does not guard; the old risk reader counted that `security` as
    # guarded and freed the claim with no approval.
    ("Speed up the cache.\n\nBenefit: Not measured\n\n~~~\nSecurity checks that the worker does not use\n\nare unchanged."
     "\n~~~\n\n~~~\nThis change does not say\n\nThis fix prevents data loss during security reviews without adding a new"
     " compliance risk.\n~~~"),
    # #18: an unmatched closing quote after `s` before another word (`writes’ today`); the old denial reader removed
    # that quote, counted `security` as a benefit and freed the claim with no approval.
    ("Speed up the cache.\n\nBenefit: No live case known. This fix does not change the warning that reads Write failed"
     " because the security check rejected the writes’ today."),
    # #19: a fence line hidden in an HTML comment before the claim; unfenced() read it as an opener, so the claim read
    # as fenced and the issue was not held, though GitHub shows the claim as plain text. The reader refuses it at line 3,
    # so it is held. #20: a `<` before a digit is no
    # HTML, so its fenced claim is still none.
    "Fix the docs.\n\n<!--\n~~~\n-->\nBenefit: Not measured.",
    "Fix the docs in <5 s.\n~~~\nBenefit: Not measured.\n~~~",
    # #21: a claim only a fence holds, in a text the fence reader refuses (pylib/fences.py: a CR, which GitHub reads as
    # a line end and the reader does not): held, as its fences are not read.
    "Fix the docs.\rSee below.\n~~~\nBenefit: Not measured.\n~~~",
]


class Hold(unittest.TestCase):
    def test_benefitwait_is_jq(self):
        # Whether the pick holds an issue for its benefit (BENEFIT, lib/benefit.sh): a wrong answer either picks an
        # issue the owner must approve first or holds one that is free to build.
        # The jq reads the issues as the pick gives them, through benefitmarked() (lib/benefit.sh), which marks the
        # fences with unfenced(); the port runs the same reader (pylib/fences.py) in-process. The last two claims have benefitYes, true and false.
        xs = [{"number": i, "body": b} for i, b in enumerate(BODIES)]
        xs += [{"number": 98, "body": BODIES[0], "benefitYes": True}, {"number": 99, "body": BODIES[0], "benefitYes": False}]
        prog = quoted("lib/benefit.sh", "BENEFIT")
        r = subprocess.run(["bash", "-c", '. "$1" && benefitmarked "$(cat)"', "_", os.path.join(CONVEYOR, "lib", "benefit.sh")],
                           input=json.dumps(xs), capture_output=True, text=True, check=False)
        self.assertEqual(r.returncode, 0, r.stderr[:600])
        # Bug it catches (#21): a text the fence reader refuses failed the pick's whole read, or was let go with no
        # line named.
        self.assertIn("line 1: a carriage return", r.stderr)
        # Bug it catches (#19): the hold skipped the reader for a text with HTML in it, so it was held with no line
        # named; the port (held()) must name each refused line as the shell does, in the same words.
        self.assertIn("line 3: a line that starts an HTML block or comment (<!--)", r.stderr)
        want = jq(prog + " map(benefitwait)", json.loads(r.stdout))
        err = io.StringIO()
        with contextlib.redirect_stderr(err):
            got = [benefitwait.benefitwait(x) for x in xs]
        self.assertEqual(err.getvalue().splitlines(), r.stderr.splitlines())
        self.assertEqual(enc(got), want)
        # Bug it catches: a claim read from the wrong lines (prose, a fenced claim) or one a benefitYes did not release;
        # #8, a text saved with \r\n, freed when its closing fence with \r after it did not close the block; #11 and #12,
        # marks or NULs in the text that hid a claim; #17, a risk word in the guard's time phrase or a fence that freed
        # the claim, in the snapshot (this port) or the picker (the jq above, BENEFIT of lib/benefit.sh); #18, an
        # unmatched closing quote after `s` that hid a word and freed the claim; #21, a text the reader refuses.
        self.assertEqual([x["number"] for x, g in zip(xs, got) if g], [0, 1, 2, 6, 8, 11, 12, 13, 17, 18, 19, 21, 99], enc(got))

    def test_marked_reads_in_process(self):
        # Bug: marked() ran bash and a second copy of the fence reader's way in (filing-cause.sh), and before that passed
        # the issue body as an argument of bash, which any local account reads with ps. It calls pylib/fences.py in
        # this process now: no process starts, so the body is in no process's arguments.
        body = "No live case known. A private body.\n~~~\nsecret line\n~~~"
        no = AssertionError("marked() started a process")
        with mock.patch.object(subprocess, "run", side_effect=no), mock.patch.object(subprocess, "Popen", side_effect=no):
            got = benefitwait.marked(body)
        self.assertEqual(got, "No live case known. A private body.\n\u0002~~~\n\u0001secret line\n~~~")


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

    def test_testtracked_includes_python_unit_modules(self):
        # Bug caught (#3559): without explicit tests.patterns, Python and shell testtracked() only matched `.test.`
        # paths or disagreed, leaving tracked Python unit modules untracked or disagreeing with doctor's Release-Tier
        # count, while fixture/helper folders and runners must stay excluded.
        factsmod, testsmod = importlib.import_module("pylib.snapshot.facts"), importlib.import_module("pylib.snapshot.tests")
        with tempfile.TemporaryDirectory() as d:
            main, st = os.path.join(d, "main"), os.path.join(d, "st")
            os.makedirs(st)
            pack = json.loads(json.dumps(snapfix.PACK))
            pack["test"]["wholeCommands"], pack["test"]["cardSpine"] = ["tests/test_runner.py"], ["t/a.test.sh"]
            snapfix.write(os.path.join(main, ".conveyor", "project.json"), json.dumps(pack))
            for rel, body in (
                ("t/a.test.sh", "t_a() { :; }\n"), ("conveyor/pylib/tests/snapfix.py", "X = 1\n"),
                ("conveyor/pylib/tests/test_.py", "X = 1\n"), ("tests/test_runner.py", "pass\n"),
                ("tests/fixtures/test_sample.py", "pass\n"), ("helpers/test_util.py", "pass\n"), ("Mocks/test_api.py", "pass\n"),
                ("conveyor/pylib/tests/test_codexstream.py", "import unittest\nclass C(unittest.TestCase):\n    def test_a(self): pass\n"),
                ("conveyor/pylib/tests/test_snapshot_helpers.py", "import unittest\nclass H(unittest.TestCase):\n    def test_h(self): pass\n"),
                ("conveyor/pylib/tests/foreman/test_archive.py", "import unittest\nclass F(unittest.TestCase):\n    def test_b(self): pass\n"),
                ("conveyor/pylib/foreman/tests/test_fm.py", "import unittest\nclass M(unittest.TestCase):\n    def test_c(self): pass\n"),
            ):
                snapfix.write(os.path.join(main, rel), body)
            snapfix.gitdo(main, "init", "-q")
            snapfix.gitdo(main, "add", "-A")
            snapfix.gitdo(main, "commit", "-qm", "init")
            snapfix.write(os.path.join(st, "suiteruns.jsonl"), json.dumps({
                "time": "2026-11-09T00:00:00Z", "wall": 10, "how": "full",
                "files": {"conveyor/pylib/tests/test_codexstream.py": {"result": "ok", "sec": 0.2, "cpu": 0.1}},
            }) + "\n")
            sh = {"fd": 14, "tam": 3, "tdx": 2, "tdl": 60}
            f = factsmod.Facts(st, factsmod.parse(snapfix.snapargs(main, d, sh)))
            want = ["conveyor/pylib/foreman/tests/test_fm.py", "conveyor/pylib/tests/foreman/test_archive.py",
                    "conveyor/pylib/tests/test_codexstream.py", "conveyor/pylib/tests/test_snapshot_helpers.py", "t/a.test.sh"]
            self.assertEqual(testfiles.testtracked(f), want)
            part = testsmod.testspart(f, [], {}, "2026-11-03", {}, {})
            rows = {r["file"]: r for r in part["files"]}
            for p in want:
                self.assertTrue(rows[p]["tracked"], f"{p} should be tracked")
            for p in ("conveyor/pylib/tests/snapfix.py", "tests/test_runner.py", "tests/fixtures/test_sample.py",
                      "helpers/test_util.py", "Mocks/test_api.py"):
                self.assertNotIn(p, rows)
            env = {**os.environ, "CONVEYOR_MAIN": main, "CONVEYOR_CARDS": os.path.join(d, "cards"), "XDG_CONFIG_HOME": os.path.join(d, "cfg")}
            shcmd = '. "$1/conveyor.sh" state-dir >/dev/null && for l in records prompts issues suiterecord testfiles spine; do . "$1/lib/$l.sh"; done && testtracked && echo --- && releasedoctor \'["t/a.test.sh"]\''
            out = subprocess.run(["bash", "-c", shcmd, "_", CONVEYOR], env=env, capture_output=True, text=True, check=True).stdout
            tracked_sh, doc_sh = out.split("---\n", 1)
            self.assertEqual(tracked_sh.splitlines(), want)
            self.assertIn(f"Release Tier: {part['releaseTier']['files']} files,", doc_sh)
            # Explicit tests.patterns still controls matching in both Python and shell when configured.
            snapfix.write(os.path.join(main, ".conveyor", "project.json"), json.dumps({**pack, "tests": {"patterns": ["*.test.sh"]}}))
            f2 = factsmod.Facts(st, factsmod.parse(snapfix.snapargs(main, d, sh)))
            self.assertEqual(testfiles.testtracked(f2), ["t/a.test.sh"])
            out2 = subprocess.run(["bash", "-c", shcmd, "_", CONVEYOR], env=env, capture_output=True, text=True, check=True).stdout
            self.assertEqual(out2.split("---\n", 1)[0].splitlines(), ["t/a.test.sh"])


class Dollars(unittest.TestCase):
    def test_step_dollars(self):
        """Bug caught: a card's dollars given while a step has no price, or the totals counting that step in, or a
        rounding other than to 4 places: usd, priced, leftout and estimated of a list of steps must be the values the
        bash snapshot's jq (its defs of those names, lib/snapshot.sh) gave."""
        lists = [[], [{"usd": 0.12345}, {"usd": 1.00005, "estimate": 1}], [{"usd": 1}, {"usd": None}], [{"usd": 2.5}, {}]]
        self.assertEqual([[snapdefs.usd(x), snapdefs.priced(x), snapdefs.leftout(x), snapdefs.estimated(x)] for x in lists],
                         [[0, 0, 0, 0], [1.1235, 1.1235, 0, 1], [None, 1, 1, 0], [None, 2.5, 1, 0]])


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
        # Self-heals entry h23ea4b7899e8: origin spend splits across hours with usd, never charged whole to the end hour.
        self.assertAlmostEqual(tab[h]["org"]["other"], 0.00006, places=12, msg=f"the origin share in the end hour: {tab}")
        self.assertAlmostEqual(tab[h - 3600]["org"]["other"], 0.00004, places=12, msg=f"the origin share in the prior hour: {tab}")

    def test_grown_and_fit_steps_are_judge_dollars_as_jq(self):
        """Bug (#2942): a grown or fit step (a row's judge call: growcheck(), fitrec()) had no kind, so it was no step
        that ran (ran()) and its dollars were in no kind of the hour. Each is a judge step, in jq's rates() as here: a
        grown step of $1 and a fit step of $2 are $3 of judge in the last 24 hours, and an unpriced grown step is left out."""
        timerates = importlib.import_module("pylib.snapshot.timerates")
        now = calendar.timegm((2026, 11, 14, 12, 0, 0))
        st = [{"step": "grown", "sec": 60, "usd": 1, "time": "2026-11-14T11:30:00Z"}, {"step": "fit", "sec": 60, "usd": 2, "time": "2026-11-14T11:40:00Z"},
              {"step": "grown", "sec": 60, "time": "2026-11-14T11:41:00Z"}]
        prog = snapfix.source("jq/metrics.jq") + "\n.now as $n | rates([{card: \"c1\", issue: 1, result: \"ok\", x: {log: []}, steps: .steps}]; {}; []; []; 60; [];" \
            " $n; $n - 604800; $n - 1209600; {}; {}; null) | .h24 | [.byStep.judge.usd, .usd, .leftOut]"
        self.assertEqual(json.loads(jq(prog, {"now": now, "steps": st})), [3, 3, 1], "jq's rates() of a grown and a fit step")
        h = timerates.hstart(7200 * 1000) + 3600
        steps = [{"iv": [[h, h + 60]], "e": h + 60, "usd": 1, "est": False, "k": k, "o": "other"} for k in ("grown", "fit")]
        self.assertTrue(all(timerates.ran({"step": k}) for k in ("grown", "fit")))
        self.assertEqual(timerates.table(steps, [], 0)[h]["by"], {"judge": 2})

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
    def test_pushed_postcheck_still_needs_a_fix(self):
        with mock.patch.object(release, "readjson", return_value={"reds": [{"sha": "a", "cases": [], "post": {"checks": ["lint"]}}]}):
            rows = release.redqueued(mock.Mock(), [], "", ["origin/main"])
        self.assertEqual(rows, [{"sha": "a", "title": "Main is red: checks after landing"}])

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
            t, entries = livefiles.redtitles(red)
            self.assertEqual([e["card"] for e in entries], ["r1", "r2", "r3"])
            self.assertEqual([t["r1"], t["r2"], len(t["r3"]), sorted(t)], ["Main is red: a, b", "Push blocked: lint fails on main", 200, ["r1", "r2", "r3"]])
            self.assertEqual(livefiles.redtitles(os.path.join(d, "none.json")), ({}, []))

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
        f = mock.Mock(host=os.path.join(tempfile.gettempdir(), "conveyor-no-host", "host.json"))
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

    def test_statenow_reads_the_all_projects_daily_limit(self):
        # Bug it catches: statenow() left out state()'s last check (lib/control.sh), so under `conveyor.sh machine
        # daylimit 1` with $0.90 spent today and the project's own limit off, the snapshot said "running" while the
        # loop was paused by the all-projects daily limit. Two records' fresh day files ($0.50 + $0.40) are summed; the
        # other record's state folder is what `conveyor.sh state-dir` prints for its main.
        with tempfile.TemporaryDirectory() as d:
            own, other = os.path.join(d, "own"), os.path.join(d, "other")
            for p in (own, other):
                os.mkdir(p)
            n = time.time()
            f = mock.Mock(host=os.path.join(d, "host.json"), main=d + "/main-a", st=own, repo="a", code=CONVEYOR, binpath=os.defpath)
            f.get.return_value = 2
            f.clock.return_value = n

            def write(p, v, at=n):
                with open(os.path.join(p, "cards.jsonl.day"), "w", encoding="utf-8") as w:
                    w.write(json.dumps(v) + "\n")
                os.utime(os.path.join(p, "cards.jsonl.day"), (at, at))
            with open(f.host, "w", encoding="utf-8") as w:
                json.dump({"dayUsd": 1, "records": [{"repo": "a", "main": d + "/main-a"}, {"repo": "b", "main": d + "/main-b"}]}, w)
            write(own, {"usd": 0.5})
            write(other, {"usd": 0.4})
            sd = subprocess.CompletedProcess([], 0, stdout=other + "\n", stderr="")
            with mock.patch.object(healthin, "_run", return_value=sd) as run:
                self.assertEqual(healthin.statenow(f, {}, None, None, lambda: None), "paused by all-projects daily limit")
                self.assertEqual((run.call_args.args[0][2:], run.call_args.kwargs["env"]["CONVEYOR_MAIN"]), (["state-dir"], d + "/main-b"))
                self.assertEqual(healthin.machinedaywhy(f, lambda: None),
                                 "today's spend of every project, $0.90, is 90% or more of the $1 all-projects daily limit")
                # A manual pause stands over it, as in state().
                self.assertEqual(healthin.statenow(f, {"mode": "pause"}, None, None, lambda: None), "paused")
                # A day file over 15 minutes old is read fresh: the own project's spend then comes from spent().
                write(own, {"usd": 0.5}, n - 901)
                self.assertEqual(healthin.statenow(f, {}, None, None, lambda: {"usd": 0.1, "unpriced": 0}), "running")
                self.assertEqual(healthin.statenow(f, {}, None, None, lambda: {"usd": 0.6, "unpriced": 0}), "paused by all-projects daily limit")

    def test_loopruns_reads_a_gone_loop(self):
        # Issue 2710. Bug it catches: the snapshot's health read the run lock alone, so a lock held by the cards'
        # processes of a loop that was killed alone read as a running loop while loop.json named a gone process. The
        # lock is held here as such a process holds it; loop.json in the loop's shape names this process (live), this
        # process with another start time (its pid used again), and an ended child (gone); another shape says nothing.
        import fcntl
        with tempfile.TemporaryDirectory() as d:
            f = mock.Mock(state=os.path.join(d, "cards.jsonl"))
            says = os.path.join(d, "loop.json")
            f.path.side_effect = lambda k: says if k == "SAYS" else None
            self.assertFalse(healthin.loopruns(f), "a lock no process holds")
            fd = os.open(f.state + ".run", os.O_WRONLY | os.O_APPEND | os.O_CREAT, 0o644)
            self.addCleanup(os.close, fd)
            fcntl.flock(fd, fcntl.LOCK_EX)
            p = subprocess.Popen(["true"])
            p.wait()
            me, start = os.getpid(), procs.started(os.getpid())
            for text, want in [(None, True), (json.dumps({"pid": me, "started": start, "state": "running"}, separators=(",", ":")), True),
                               (json.dumps({"pid": me, "started": "Thu Jan  1 00:00:00 1970"}, separators=(",", ":")), False),
                               (json.dumps({"pid": p.pid, "started": start, "state": "running"}, separators=(",", ":")), False),
                               (json.dumps({"state": "running", "pid": p.pid, "started": start}, separators=(",", ":")), True)]:
                if text is None:
                    with contextlib.suppress(FileNotFoundError):
                        os.remove(says)
                else:
                    with open(says, "w", encoding="utf-8") as w:
                        w.write(text + "\n")
                self.assertEqual(healthin.loopruns(f), want, f"run lock held, loop.json {text}")

    def test_loopruns_reads_a_loop_paused_by_the_daily_limit(self):
        # Issue 3044. Bug it catches: a `serve` loop paused by the daily limit read as no loop, so the Foreman's wake
        # told the owner to start one. Such a loop keeps its run lock (fd 8, run(), lib/run.sh) and its loop.json
        # (turnsay()) names it, live, in the state "paused by daily limit": it runs. A `run` that ended on the pause
        # left the lock free: no loop, though its loop.json says the same.
        import fcntl
        with tempfile.TemporaryDirectory() as d:
            f = mock.Mock(state=os.path.join(d, "cards.jsonl"))
            says = os.path.join(d, "loop.json")
            f.path.side_effect = lambda k: says if k == "SAYS" else None
            with open(says, "w", encoding="utf-8") as w:
                w.write(json.dumps({"pid": os.getpid(), "started": procs.started(os.getpid()), "state": "paused by daily limit",
                                    "reason": "today's spend $9.50 is 90% or more of the $10 daily limit"}, separators=(",", ":")) + "\n")
            self.assertFalse(healthin.loopruns(f), "an ended run: no process holds the run lock")
            fd = os.open(f.state + ".run", os.O_WRONLY | os.O_APPEND | os.O_CREAT, 0o644)
            self.addCleanup(os.close, fd)
            fcntl.flock(fd, fcntl.LOCK_EX)
            self.assertTrue(healthin.loopruns(f), "a paused serve loop holding the run lock")


inputs = snapfix.inputs


class PushTail(unittest.TestCase):
    def test_pushing_gives_the_logs_last_lines(self):
        # Bug it catches: the push in progress gave only its log's newest line (or last "N/M passed"), so the Board
        # showed one line of a pre-push hook that wrote many. The log has colour codes, a carriage return, blank lines,
        # a line over 300 characters and 25 more lines: tail is its last 20 lines that are not blank, each cut at 300;
        # a log that is empty, or a record that names none, gives an empty tail.
        with tempfile.TemporaryDirectory() as d:
            rec, log = os.path.join(d, "pushing"), os.path.join(d, "push.log")
            f = mock.Mock()
            f.path.side_effect = lambda k: rec if k == "PUSHING" else None
            lines = [f"line {i}" for i in range(25)]
            with open(log, "w", encoding="utf-8") as w:
                w.write("\x1b[32mstart\x1b[0m\r" + "x" * 400 + "\n\n   \n" + "\n".join(lines) + "\n\n")
            for name, body, want in [("a log of many lines", log, lines[-20:]), ("an empty log", None, []), ("no log", "", [])]:
                if body is None:
                    log2 = os.path.join(d, "empty.log")
                    open(log2, "w", encoding="utf-8").close()
                    body = log2
                with open(rec, "w", encoding="utf-8") as w:
                    w.write(json.dumps({"pid": os.getpid(), "since": "2026-01-01T00:00:00Z", "sha": "a" * 40, "log": body or None}) + "\n")
                self.assertEqual(healthin.pushing(f, 1767225660)["tail"], want, name)
            with open(log, "w", encoding="utf-8") as w:
                w.write("\x1b[32mstart\x1b[0m\r" + "x" * 400 + "\n\n1/3 passed\n")
            with open(rec, "w", encoding="utf-8") as w:
                w.write(json.dumps({"pid": os.getpid(), "since": "2026-01-01T00:00:00Z", "log": log}) + "\n")
            self.assertEqual(healthin.pushing(f, 1767225660)["tail"], ["start", "x" * 300, "1/3 passed"], "a short log, colour codes off, a long line cut")


class Record(unittest.TestCase):
    def setUp(self):
        # Today and a card's day are the local day (the snapshot's TZ): the fixtures' times are UTC.
        tz = os.environ.get("TZ")
        os.environ["TZ"] = "UTC"
        time.tzset()
        self.addCleanup(lambda: (os.environ.__setitem__("TZ", tz) if tz is not None else os.environ.pop("TZ", None), time.tzset()))

    def test_out(self):
        # The record the snapshot prints, made of the card runs (metrics.cardruns): the open card on the belt with its
        # build done (its log ends at a build line with no later start: between steps, betweenof() of track.py), the
        # card landed today in Landed and counted, each open issue's column; and the belt, the queue, Needs you, cost
        # and metrics all made, with no input a part stops on.
        cs, ws = metrics.cardruns(snapfix.RUNS, snapfix.NOW, snapfix.SAMPLES, 60, "needs yes:")
        r = snapmain.out(inputs(cs, ws))
        self.assertEqual([c["card"] for c in r["belt"]], ["r3"])
        self.assertEqual(r["belt"][0]["track"]["steps"][0], {"name": "Build", "state": "done", "sec": 100})
        self.assertEqual([(c["card"], c["time"]) for c in r["landed"]], [("r2", "2026-11-10T04:00:00Z")])
        self.assertEqual(r["landedCount"], 1)
        self.assertEqual({k: v["col"] for k, v in r["cols"].items()}, {"4": "belt", "5": "held", "11": "held"})
        # Bug it catches: an open issue with no countIn, or one that is not the count split counts it in: the Board's
        # count filters (parts/board-push.js countMap) show the issues behind a count by it.
        self.assertEqual({x["issue"]: x["countIn"] for x in r["open"]["issues"]}, {4: "belt", 5: "labelOrRule", 11: "labelOrRule"})
        self.assertEqual(r["open"]["split"], {"queued": 0, "you": 0, "labelOrRule": 2, "landed": 0, "landedOpen": 0, "belt": 1})
        # Bug it catches: Start plan's GitHub issue brief kept only the number and title, as the snapshot carried no
        # text of the body, and the planner cannot read the issue: lead is its first paragraph after the heading.
        self.assertEqual({x["issue"]: x["lead"] for x in r["open"]["issues"]}, {4: "The snapshot is slow on 500-issue repos.", 5: "", 11: ""})
        # The count of each kind of held row: a hold of yours alone is held by you; yours and a label's, or a wait, held
        # by a label or skipped by a rule; a landing not pushed, landed; a pushed landing open for unmet items alone,
        # landedOpen (a tally with no landedOpen counted it under labelOrRule).
        rows = [[{"kind": "you"}], [{"kind": "you"}, {"kind": "you"}], [{"kind": "you"}, {"kind": "label", "label": "backlog"}],
                [{"kind": "waits", "waitsFor": [20]}], [{"kind": "card", "step": "landed", "notPushed": True}], []]
        self.assertEqual([snapopen.heldcount({"reasons": w, "landedOpen": None}) for w in rows], ["you", "you", "labelOrRule", "labelOrRule", "landed", "labelOrRule"])
        self.assertEqual(snapopen.heldcount({"reasons": [{"kind": "card", "step": "landed", "open": 2}], "landedOpen": 2}), "landedOpen")
        self.assertEqual(r["open"]["count"], 3)
        self.assertEqual(r["metrics"]["today"]["landed"], 1)
        # No landing of the 7 days had a review: no share, and the whole GO count (the Board's percent is of it, as the
        # share to 3 places is not exact) is 0, as lib/snapshot.sh gives it.
        self.assertEqual([r["cost"][k] for k in ("firstGo", "firstGoCount", "firstGoOf")], [None, 0, 0])
        empty = snapmain.out(inputs([], []))
        self.assertEqual([empty["belt"], empty["landed"], empty["landedCount"]], [[], [], 0])

    def test_landed_row_keeps_what_the_file_answers_filed(self):
        """Bug caught: Landed today's row left out its row's asked (what the owner's FILE answers filed, a follow-up
        card's id here), so the Board and /units named no follow-up of a card whose filed line held only asked. A row
        with none gives no asked, so a landed row without it stays as it was."""
        up = "c20261211T013310-conveyor-belt-0"
        runs = [dict(c, x={**c["x"], "asked": [up]}) if c["card"] == "r2" else c for c in snapfix.RUNS]
        cs, ws = metrics.cardruns(runs, snapfix.NOW, snapfix.SAMPLES, 60, "needs yes:")
        self.assertEqual([c.get("asked") for c in snapmain.out(inputs(cs, ws))["landed"]], [[up]])
        cs, ws = metrics.cardruns(snapfix.RUNS, snapfix.NOW, snapfix.SAMPLES, 60, "needs yes:")
        self.assertEqual(["asked" in c for c in snapmain.out(inputs(cs, ws))["landed"]], [False])

    def test_first_go_counted(self):
        """Bug caught: cost.firstGoCount left at 0 (or firstGoOf not counting the reviewed landings), so Cost shows 0%
        GO on the first review for every Python snapshot with reviewed landings. Two landed today: g1 GO at its first
        review, g2 NO-GO then GO; lib/snapshot.sh gives 1 GO of 2, a share of 0.5."""
        rv = [{"step": "review", "result": r, "time": f"2026-11-10T0{n}:00:00Z"} for n, r in enumerate(("GO", "NO-GO", "GO"), 1)]
        runs = [snapfix.card("g1", 7, "landed", "2026-11-10T00:30:00Z", "2026-11-10T02:00:00Z", steps=rv[:1]),
                snapfix.card("g2", 8, "landed", "2026-11-10T01:30:00Z", "2026-11-10T04:00:00Z", steps=rv[1:])]
        cs, ws = metrics.cardruns(runs, snapfix.NOW, [], 60, "needs yes:")
        r = snapmain.out(inputs(cs, ws))
        self.assertEqual([r["cost"][k] for k in ("firstGo", "firstGoCount", "firstGoOf")], [0.5, 1, 2])

    def test_shut_dep_held_and_pr_card_row(self):
        """#81 waits for #80, whose card the owner shut; p7 is pushed into the open landing pull request #12. Bugs
        caught: with #80 held (control hold 80), shutDeps said only `retry 80`, after which #80 stays held and #81
        still waits; and p7's pushedCards entry built a landed row and sent six fields no reader of pushedCards reads
        (self-heals entry h7fa01c6a37e0) instead of a boolean open-PR marker."""
        runs = [snapfix.card("s80", 80, "closed", "2026-11-10T01:00:00Z", "2026-11-10T02:00:00Z", reason="closed by you"),
                snapfix.card("p7", 7, "landed", "2026-11-10T03:00:00Z", "2026-11-10T04:00:00Z", sha="abc",
                             log=[snapfix.ln("landed", "04:00:00"), snapfix.ln("pushed", "04:10:00", pr=12)])]
        cs, ws = metrics.cardruns(runs, snapfix.NOW, [], 60, "needs yes:")
        i = inputs(cs, ws)
        i["iss"].append({"number": 81, "title": "eighty-one", "labels": [], "body": "Depends on: #80"})
        i["q"]["waiting"] = [{"issue": 81, "title": "eighty-one", "waitsFor": [80]}]
        i["hs"]["landingPr"] = {"number": 12, "carried": []}
        why = "#81 waits for #80, but the owner shut its card s80, so no card builds #80. Run {} to build it, or remove #80 from the Depends on: line of #81."
        for ctl, run in (({}, "conveyor.sh retry 80"), ({"held": [80]}, "conveyor.sh control release 80, then conveyor.sh retry 80,")):
            r = snapmain.out({**i, "control": ctl})
            self.assertEqual([x["reason"] for x in r["needsYou"]["shutDeps"]], [why.format(run)], ctl)
        self.assertEqual([(x.get("card"), x.get("pr"), x.get("inPr"), "landed" in x) for x in r["pushedCards"]],
                         [("p7", 12, True, False)])

    def test_shut_dep_direct_and_followup(self):
        """The Board can remove #80 from #81's Depends on line, but #82 waits for it through #79."""
        runs = [snapfix.card("s80", 80, "closed", "2026-11-10T01:00:00Z", "2026-11-10T02:00:00Z", reason="closed by you")]
        cs, ws = metrics.cardruns(runs, snapfix.NOW, [], 60, "needs yes:")
        i = inputs(cs, ws)
        i["iss"].extend([{"number": 81, "labels": [], "body": "Depends on: #80"},
                         {"number": 82, "labels": [], "body": "Depends on: #79"}])
        i["q"]["waiting"] = [{"issue": n, "waitsFor": [80]} for n in (81, 82)]
        rows = snapmain.out(i)["needsYou"]["shutDeps"]
        self.assertEqual([(x["issue"], x["dependency"], x["direct"]) for x in rows], [(81, 80, True), (82, 80, False)])

    def test_shut_dep_parent_with_released_part_waiting(self):
        """#81 waits for parent #80, whose card the owner shut; #82, the only open part of #80, is released and waits
        for #84. Bug caught: while #84 builds, #82 will be picked once #84 lands and the loop closes #80 after it, but
        shutDeps still said #80 cannot land, as #82 was neither in the queue's order nor on the belt. A part that waits
        for a held issue does not move: the line stays."""
        runs = [snapfix.card("s80", 80, "closed", "2026-11-10T01:00:00Z", "2026-11-10T02:00:00Z", reason="closed by you"),
                snapfix.card("b84", 84, "build", "2026-11-10T05:00:00Z", None)]
        cs, ws = metrics.cardruns(runs, snapfix.NOW, [], 60, "needs yes:")
        i = inputs(cs, ws)
        i["iss"] += [{"number": 80, "title": "eighty", "labels": [], "body": "", "parts": [{"number": 82, "open": True}]},
                     {"number": 81, "title": "eighty-one", "labels": [], "body": "Depends on: #80"}]

        def deps(w, ctl):
            i["q"]["waiting"] = [{"issue": 81, "title": "eighty-one", "waitsFor": [80]}, {"issue": 82, "title": "eighty-two", "waitsFor": [w]}]
            return [(x["issue"], x["dependency"]) for x in snapmain.out({**i, "control": ctl})["needsYou"]["shutDeps"]]
        self.assertEqual(deps(84, {}), [], "a released part that waits for an issue that builds")
        self.assertEqual(deps(83, {"held": [83]}), [(81, 80)], "a part that waits for a held issue")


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

    def test_filing_holds_dependents(self):
        """Bugs caught: a card lands, then files its follow-ups (landfile(), lib/cardland.sh). #8 went while #7 filed
        and a push had closed #7; #10 went on a list whose read began before #9's follow-up was filed (in its filed
        line's second), which lacks that follow-up; a cycle through #17, open and filing, was not seen. #12 waits on
        nothing: #11's filed line is older than the list. #14 waits on #13, open, whose filing failed (a blocked line).
        DEPS (lib/prompts.sh) and its Python mirrors give the same."""
        def card(n, *steps):
            return [{"card": f"k{n}", "issue": n, "step": s, "time": t, **x} for s, t, x in
                    [("picked", "2026-11-01T00:00:00Z", {}), ("landed", "2026-11-01T00:00:01Z", {"filing": True}), *steps]]
        filed = (lambda t, f: ("filed", t, {"followups": [f]}))
        cs = (card(7) + card(9, filed("2026-11-01T00:00:05Z", 100)) + card(11, filed("2026-11-01T00:00:04Z", 101))
              + card(13, ("blocked", "2026-11-01T00:00:02Z", {"filing": True})) + card(17))
        iss = [{"number": n, "body": b, "readAt": "2026-11-01T00:00:05Z"} for n, b in
               ((8, "Depends on: #7"), (10, "Depends on: #9"), (12, "Depends on: #11"), (13, ""), (14, "Depends on: #13"),
                (17, "Depends on: #18"), (18, "Depends on: #17"))]
        want = '{"8":[7],"10":[9],"12":[],"13":[],"14":[13],"17":[18],"18":[17]}'
        args = ("--argjson", "cards", json.dumps(cs))
        self.assertEqual(jq(quoted("lib/prompts.sh", "DEPS") + " graph($cards)", iss, *args), want)
        self.assertEqual(enc(upnext.graph(cs, iss)), want)
        self.assertEqual(jq(quoted("lib/prompts.sh", "DEPS") + " cycles($cards)", iss, *args), "[[17,18]]")
        self.assertEqual(enc(healthrun.cycles(cs, iss)), "[[17,18]]")
        # The queue's cards with no GitHub issue (tcqueue()) read the same rule.
        d = {"fc": [x for x in cs if x.get("followups")], "open": [x["number"] for x in iss], "done": cards.landed(cs),
             "now": cards.filingnow(cs, cards.readat(iss)), "far": {}}
        self.assertEqual([cards.depwaits(f"Depends on: #{n}", d) for n in (7, 9, 11, 13)], [[7], [9], [], [13]])
        # Bug caught: an empty list of open issues has no readAt, so a filed line's hold ended on it, though that list
        # can be older than the follow-ups it names. With no readAt #9 and #11 hold while #100 and #101 have not
        # landed; #11 no more once #101 has. #13's failed filing holds nothing here, as with a readAt.
        k101 = [{"card": "k101", "issue": 101, "step": s, "time": "2026-11-01T00:00:06Z"} for s in ("picked", "landed")]
        for c, held in ((cs, [7, 9, 11, 17]), (cs + k101, [7, 9, 17])):
            self.assertEqual(jq(quoted("lib/prompts.sh", "DEPS") + " filingnow($cards; readat)", [], "--argjson", "cards", json.dumps(c)), enc(held))
            self.assertEqual(cards.filingnow(c, cards.readat([])), held)


CHECKRUNS = [('{"name":"ci","sha":"abc","started":"2026-11-10T01:00:00.5Z","ended":null,"result":null,"lanes":[{"name":"a","state":"running",'
              '"started":"2026-11-10T01:00:00Z","sec":null}]}'),
             '{"name":"ci","sha":"abc","started":"2026-11-10T01:00:00Z","ended":"x","result":"pass","lanes":[]}',
             '{"name":"ci","sha":"abc","started":"2026-11-10T01:00:00Z","ended":null,"result":null,"lanes":[{"name":"a","state":"odd","started":null,"sec":1}]}',
             '{"a":1}\n{"b":2}', '[]', '{"name":"ci","sha":"abc","started":"2026-11-10T01:00:00Z","ended":null,"result":"pass"}']


class CheckRun(unittest.TestCase):
    def test_checkok_and_took(self):
        """Bug caught: a check run's progress of another shape (a lane state not known, no lanes, two runs, an
        ended that is no time) was drawn half on the Belt; it must be said to be unreadable. And took() must give
        the times as the Belt shows them (rounded down, hours with two-digit minutes). The values are the ones the
        bash checkRun (CHECKRUN_OK, CHECKRUN_SHOW's took, lib/snapshot.sh) gave."""
        bad = '{"error":"it printed JSON that does not match the check-run shape"}'
        self.assertEqual([enc(release.checkok(out)) for out in CHECKRUNS], ['{"run":' + CHECKRUNS[0] + '}'] + [bad] * 5)
        secs = [-5, 0, 59.9, 60, 3599, 3600, 3660, 7322.5]
        self.assertEqual([release.took(s) for s in secs], ["0s", "0s", "59s", "1m", "59m", "1h 00m", "1h 01m", "2h 02m"])

    def test_an_ended_run_with_its_pid_is_read_closing_from_its_process_never_from_the_lock(self):
        """Bug caught (review E3): to read closing, release() took the release lock for a moment, so a release-run whose
        `flock -n` (releasego(), commands/release-prep.sh) came then was refused, also when the run's process ended
        between the snapshot's check of it and its probe. A record with its pid reads closing while that process runs
        and not once it is gone, and the snapshot calls no flock at all.
        Bug caught too (the reused pid): the record keeps its pid after the run ends, and closing read only that some
        process had it. Once the host gave the pid to another process, the record read closing with the lock free, and
        the Release panel held Run suite and Release while that process lived. The record's started (relstart(), the
        pid's start) must match too."""
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        rd = os.path.join(tmp.name, "release")
        os.makedirs(rd)
        f = type("F", (), {"main": tmp.name, "cards": tmp.name})()
        gone = subprocess.Popen(["true"])
        gone.wait()

        def read(pid, started):
            with open(os.path.join(rd, "run.json"), "w") as out:
                json.dump({"kind": "release", "step": "release-prep", "version": "1.2.0", "state": "refused", "sha": "a" * 40,
                           "ended": "2026-12-01T10:00:00Z", "pid": pid, "started": started}, out)
            with mock.patch.object(release.fcntl, "flock", side_effect=AssertionError("the snapshot took the release lock")):
                return release.release(f)

        me = release.procs.started(os.getpid())
        got = read(os.getpid(), me)
        self.assertIs(got.get("closing"), True, "an ended run whose process still runs reads as closed")
        self.assertNotIn("started", got, "the record's started is served to the Board")
        self.assertNotIn("closing", read(gone.pid, me), "a run whose process is gone still reads as closing")
        # The finding's input: the finished run's pid now belongs to another live process, one that started later.
        self.assertNotIn("closing", read(os.getpid(), "Thu Jan  1 00:00:00 1970"), "a run whose pid the host gave to another process reads as closing")

    def test_a_retried_release_anyway_keeps_its_failed_files(self):
        """Bug caught: a retry after a refused `release --anyway` reuses release-prep's failed suite, whose failed file
        names relstart() (commands/release-prep.sh) keeps only in red.files, as it copies no files of a refused
        release. The running record took files.failed from files alone, so the Release panel listed no failed file."""
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        rd = os.path.join(tmp.name, "release")
        os.makedirs(os.path.join(rd, "wt.testlog"))
        with open(os.path.join(rd, "wt.testlog", "suite.log"), "w") as log:
            log.write("TESTRUN cases=2\nTESTRUN files=2\n-- ok a.test.sh\n-- FAIL b.test.sh\n")
        f = type("F", (), {"main": tmp.name, "cards": tmp.name, "o": {"branch": "main"}, "get": lambda _, k: None})()
        with open(os.path.join(rd, "run.json"), "w") as out:
            json.dump({"kind": "release", "version": "1.2.0", "state": "running", "sha": "a" * 40, "suiteResult": "failed",
                       "done": 2, "failed": 1, "cases": ["b.test.sh:t_two"],
                       "red": {"sha": "a" * 40, "files": ["b.test.sh"], "cases": ["b.test.sh:t_two"]}}, out)
        # The run is live: its lock is held, so release() reads the record as running (a free lock ends it as stopped).
        with open(os.path.join(rd, "lock"), "a") as held:
            release.fcntl.flock(held, release.fcntl.LOCK_EX)
            got = release.release(f)
        self.assertEqual(got.get("files"), {"done": 2, "of": 2, "failed": ["b.test.sh"]}, "a retried release --anyway lost its failed files")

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
    def test_driftof(self):
        """driftof() keys STATE.drift by `<cksum> <bytes>` of the lines it reads (bug: a zlib crc32 key, never that
        form, so the key never matched and the drift was made again at each build) and keeps each closing line's
        waitSec and each worktree line's engine (bug: both were dropped, so every wait was missing and no card had an
        engine). The keys and values are the ones the bash driftof() (DRIFTLINE, DRIFTIN, lib/snapshot.sh) gave."""
        before = ('"before":{"engine":"aaaa1111","cards":1,"landed":1,"blocked":0,"tokens":6,"minutes":30,"reviews":0,"fixes":0,"waits":0.5,"waited":1,'
                  '"spread":{"tokens":null,"minutes":null,"reviews":null,"fixes":null,"waits":null}}')
        want = {
            # card b's 120 s wait, with c's 60 s when retried
            "retried": ("3632169699 747", '{' + before + ',"after":{"engine":"bbbb2222","cards":2,"landed":1,"blocked":0,"tokens":2,"minutes":25,'
                        '"reviews":1,"fixes":0,"waits":1.5,"waited":2,"spread":{"tokens":2.1,"minutes":7.1,"reviews":null,"fixes":0,"waits":0.7}},'
                        '"small":["before","after"]}'),
            "none": ("965270094 574", '{' + before + ',"after":{"engine":"bbbb2222","cards":1,"landed":1,"blocked":0,"tokens":3,"minutes":30,'
                     '"reviews":1,"fixes":0,"waits":2,"waited":1,"spread":{"tokens":null,"minutes":null,"reviews":null,"fixes":null,"waits":null}},'
                     '"small":["before","after"]}')}
        for name, old in (("retried", DRIFTOLD), ("none", [])):
            with tempfile.TemporaryDirectory() as t:
                f = mock.Mock(state=os.path.join(t, "state"))
                got = release.driftof(f, DRIFTCARDS, old)
                with open(f.state + ".drift", encoding="utf-8") as kf:
                    self.assertEqual((kf.readline().strip(), enc(got)), want[name], name)

    def test_driftof_reuses_the_shells_kept_drift(self):
        """Bug caught: driftof() made the drift again though STATE.drift kept one under the key the bash driftof() wrote
        for the same lines ("965270094 574": DRIFTCARDS, no retried line), so each side made it again at each build.
        The kept value is served as it is, and drift() is not run."""
        kept = {"before": {"engine": "aaaa1111", "waited": 7}, "after": {"engine": "bbbb2222", "waited": 7}, "small": []}
        with tempfile.TemporaryDirectory() as t:
            f = mock.Mock(state=os.path.join(t, "state"))
            with open(f.state + ".drift", "w", encoding="utf-8") as kf:
                kf.write(f"965270094 574\n{enc(kept)}\n")
            with mock.patch.object(release, "drift", side_effect=AssertionError("the drift was made again")):
                self.assertEqual(release.driftof(f, DRIFTCARDS, []), kept)

    def test_driftof_remakes_a_drift_kept_with_no_wait_count(self):
        """Bug caught: after an upgrade, STATE.drift kept under the same key a drift with no waited count, and driftof()
        served it, so the Board showed Minutes waited as not judged until a card line changed."""
        with tempfile.TemporaryDirectory() as t:
            f = mock.Mock(state=os.path.join(t, "state"))
            old = {"before": {"engine": "aaaa1111", "cards": 1}, "after": {"engine": "bbbb2222", "cards": 1}, "small": []}
            with open(f.state + ".drift", "w", encoding="utf-8") as kf:
                kf.write(f"{release.driftkey(DRIFTCARDS, [])}\n{enc(old)}\n")
            got = release.driftof(f, DRIFTCARDS, [])
        self.assertEqual((got["before"]["waited"], got["after"]["waited"]), (1, 1), got)

    def test_driftin_gives_drift_sh_answer(self):
        """Bug caught (#1564 review): the drift watch gave bench/drift.sh the whole copy of the card records each time a
        card started or ended. It gives what drift.sh reads of each line (driftin()) instead, and the answer must be
        bench/drift.sh's own from the whole lines: four cards on two engine commits, with tokens, reviews, fixes,
        waits, a blocked card, a card still running and fields drift.sh does not read."""
        t0 = calendar.timegm((2026, 3, 1, 0, 0, 0))
        lines = []
        for i in range(1, 6):
            steps = [("picked", {}), ("worktree", {"engine": "aaaa1111" if i < 3 else "bbbb2222", "pid": 9}), ("review", {"reason": "P1 x"}),
                     ("fix", {}), ("review", {})]
            steps += [] if i == 5 else [("blocked", {"waitSec": 120})] if i == 4 else [("landed", {"waitSec": i * 60, "sha": "abc"})]
            for n, (s, x) in enumerate(steps):
                lines.append({"card": f"c{i}", "issue": i, "step": s, "time": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(t0 + i * 3600 + n * 300)),
                              "tokens": {"claude": i * 10 + n, "codex": n}, "result": "ok", **x})
        with tempfile.TemporaryDirectory() as t:
            p = os.path.join(t, "cards.jsonl")
            with open(p, "w", encoding="utf-8") as fh:
                fh.write("".join(json.dumps(o) + "\n" for o in lines))
            whole = json.loads(subprocess.run(["bash", os.path.join(CONVEYOR, "bench", "drift.sh"), "--json", p], capture_output=True, check=True).stdout)
        self.assertEqual((whole["before"]["cards"], whole["after"]["cards"], whole["after"]["blocked"], whole["before"]["fixes"]), (2, 2, 1, 1),
                         f"the fixture does not give two groups with tokens, fixes and waits: {whole}")
        self.assertGreater(whole["before"]["waits"], 0, whole)
        self.assertEqual(enc(release.drift([release.driftin(o) for o in lines])), enc(whole))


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
            f = types.SimpleNamespace(state=os.path.join(d, "cards.jsonl"), path=lambda n: os.path.join(d, "q.jsonl"), o={})
            e5 = {"line": 2, "field": "rerun", "time": "t", "record": json.dumps({"card": "c5", "note": "é"})}
            e6 = {"line": 3, "field": "rerun", "time": "t", "record": json.dumps({"card": "c6"})}
            err = io.StringIO()
            # Bug caught (recmovedsnapquiet): snapkeep's build writes to a pipe, never /dev/null, so its caller's
            # /dev/null comes as the fact quiet=1; with it the note is given but not marked said.
            f.o = {"quiet": "1"}
            records.qsay(f, [("moved", e5)], io.StringIO())
            f.o = {}
            self.assertFalse(os.path.exists(os.path.join(d, "q.jsonl.said")), "qsay() with the fact quiet=1 marked the note said")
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
            f = types.SimpleNamespace(state=os.path.join(d, "cards.jsonl"), path=lambda n: os.path.join(d, "q.jsonl"), o={})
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
            f = types.SimpleNamespace(state=os.path.join(d, "cards.jsonl"), st=d, locklimit=5, path=lambda n: q, o={})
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
            f = types.SimpleNamespace(state=os.path.join(d, "cards.jsonl"), st=d, locklimit=5, o={},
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
            self.assertEqual(rowsio.archived(noted, files["cards"]), [rec("c6", h="04"), t6, rec("c6", "landed", h="08")])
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

    def test_rewritten_archive_drops_lines_the_copy_holds(self):
        """Bug caught (self-heals list): after the copy, an archive run moved card c2's lines into a month file and a
        check then wrote that file whole (a new inode); the snapshot read it whole, so c2's landing came from the
        archive and from the copy's live records, and the Board counted it twice. A file of the inode the copy noted
        is still read to its noted size."""
        import gzip

        rowsio = importlib.import_module("pylib.snapshot.rowsio")
        c1 = '{"card":"c1","issue":1,"step":"landed"}'
        c2 = '{"card":"c2","issue":2,"step":"landed"}'
        with tempfile.TemporaryDirectory() as d:
            p = os.path.join(d, "cards-2026-11.jsonl.gz")
            with open(p, "wb") as g:
                g.write(gzip.compress((c1 + "\n").encode()))
            st = os.stat(p)
            noted = [(p, st.st_size, st.st_ino)]
            with open(p, "ab") as g:
                g.write(gzip.compress((c2 + "\n").encode()))
            self.assertEqual(rowsio.archived(noted, [c2]), [c1], "an appended member was read past the noted size")
            with open(p + ".qput", "wb") as g:
                g.write(gzip.compress((c1 + "\n" + c2 + "\n").encode()))
            os.replace(p + ".qput", p)
            self.assertNotEqual(os.stat(p).st_ino, st.st_ino)
            self.assertEqual(rowsio.archived(noted, [c2]), [c1], "a line of the copy's live records was read again from the archive")
            self.assertEqual(rowsio.archived(noted, []), [c1, c2])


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

# SPDX-License-Identifier: Apache-2.0
"""pylib.control (pylib/control/), the control record's core actions in Python: its read, check and write of
control.json, its actions, its daemon call, and lib/control.sh's control() that runs it, against what control()'s jq
gave for the same actions.
Run by conveyor/unit/unit.sh when a module named below changes (PYTHONPATH=conveyor python3 -S -m unittest), or from
the repository's root: python3 -S -m unittest conveyor/pylib/tests/test_control_core.py."""
# unit: conveyor/pylib/control/__init__.py
# unit: conveyor/pylib/control/__main__.py
# unit: conveyor/pylib/control/core.py
# unit: conveyor/pylib/control/checks.py
# unit: conveyor/pylib/control/rules.py
# unit: conveyor/lib/control.sh
import hashlib
import importlib
import io
import json
import os
import subprocess
import sys
import tempfile
import types
import unittest
from unittest import mock

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
control = importlib.import_module("pylib.control")
core = importlib.import_module("pylib.control.core")
checks = importlib.import_module("pylib.control.checks")
daemon = importlib.import_module("pylib.daemon")

DEFAULTS = os.path.join(CONVEYOR, "lib", "control-defaults.json")
SUM = "a" * 64
# The engine's facts as lib/control.sh gives them (ctlpy()); the parity case reads lib/control.sh's own.
FACTS = ["cap0=6", "nowmax=3", "lanesmax=100", 'lanekinds=["issue","followup","test","red","release","hand","heal"]',
         "cardidre=^c[0-9]{8}T[0-9]{6}-[A-Za-z0-9._-]+-[0-9]+$"]
# A record of each kind of key the core actions change, an unknown key with text jq escapes (DEL, a control
# character) and text it does not (an accent), and a lane past a lower cap.
RECORD = {"held": [3, 5, 8], "order": [5, "c20260101T000000-p-9"], "released": {"8": "2026-01-01T00:00:00Z", "5": "x"},
          "lanes": [["issue"], [], ["test", "red"]], "now": [6], "nowAsked": 2, "nowAt": {"6": 2},
          "rules": {"never": ["area:old"], "P2": False}, "pickBack": {"at": "2026-01-01T00:00:00Z", "reason": "r"},
          "noMockup": [3, 5],
          "signin": "a failed sign-in", "newer": {"text": "caf\u00e9 \u007f \u0001", "n": [1, -2]}}


class Base(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()
        self.addCleanup(subprocess.run, ["rm", "-rf", self.dir], check=False)
        self.path = os.path.join(self.dir, "control.json")
        self.log = os.path.join(self.dir, "holds-dropped.jsonl")

    def put(self, rec):
        with open(self.path, "w", encoding="utf-8") as f:
            f.write(rec if isinstance(rec, str) else json.dumps(rec))

    def file(self):
        with open(self.path, "rb") as f:
            return f.read()

    def act(self, *args, keys=(), clock="1767225600"):
        """pylib.control's main() on args, in-process: (exit, stdout, stderr)."""
        out, err = io.StringIO(), io.StringIO()
        argv = ["pylib.control", self.dir, "apply", self.path, DEFAULTS, *FACTS, f"holdlog={self.log}", "by=control x",
                f"clock={clock}", *keys, "--", *args]
        with mock.patch.object(sys, "stdout", out), mock.patch.object(sys, "stderr", err):
            rc = control.main(argv)
        return rc, out.getvalue(), err.getvalue()

    def bashenv(self):
        """The environment of a bash that runs ENGINE: the caller's, with no setting that changes control()'s answer."""
        env = dict(os.environ, PATH=os.environ.get("PATH", ""), HOME=self.dir)
        for k in ("CONVEYOR_RELEASEBY", "CONVEYOR_UNLABELED", "CTLSYNC", "CTLHELD", "CONVEYOR_SETUP_KEYS", "CONVEYOR_STDB_SOCK", "CONVEYOR_PY_VERIFY"):
            env.pop(k, None)
        return env

    def rec(self, *args, keys=(), clock="1767225600"):
        rc, out, err = self.act(*args, keys=keys, clock=clock)
        self.assertEqual(rc, 0, f"control {' '.join(args)} {keys}: {err}")
        return json.loads(out)


class Read(Base):
    def test_no_file_and_an_empty_one_read_as_the_defaults_and_stay_unwritten(self):
        """Bug caught: a record with no file, or an empty one, read as something other than the defaults, or a read
        that changed nothing wrote the file (ctlput() writes only a change)."""
        with open(DEFAULTS, encoding="utf-8") as f:
            want = json.load(f)
        del want["defaults"]  # Model defaults must never become control settings.
        rc, out, _ = self.act("pause")
        self.assertEqual((rc, json.loads(out)["mode"], os.path.exists(self.path)), (0, "pause", True))
        os.remove(self.path)
        self.put("")
        self.assertEqual(self.rec("resume"), want)
        self.assertEqual(self.file(), b"", "an action that changed nothing wrote the empty file")

    def test_the_record_is_the_defaults_merged_under_the_file_printed_as_jq_prints_it(self):
        """Bug caught: the record read is not jq's `$d * .` (a seat the file names in part loses the default's
        effort, a new key goes first), or is printed otherwise than jq -c prints it (DEL not escaped, an accent
        escaped), so the bytes written differ from lib/control.sh's. The text here is what jq -c prints."""
        self.put({"model": {"cli": "claude", "model": "m"}, "newer": RECORD["newer"]})
        rc, out, _ = self.act("pause")
        self.assertEqual(rc, 0)
        self.assertIn('"model":{"model":"m","effort":"medium","cli":"claude"},', out)
        self.assertTrue(out.endswith(',"newer":{"text":"caf\u00e9 \\u007f \\u0001","n":[1,-2]}}\n'), out)
        self.assertEqual(self.file(), out.encode("utf-8"))

    def test_refuses_each_shape_it_does_not_read_and_names_where(self):
        """Bug caught: a record the reader does not keep byte for byte (a number past 2^53, one of more than 15
        significant digits a double does not hold, one so small a double reads it as 0, a lone surrogate), a field
        not of its type (load_control()) or a record that ctlcheck() refuses was read and written over; each is
        refused with exit 1, the place named, and the file left as it was."""
        cases = {'{"guard": 50.0000000000000001}': ".guard is 50.0000000000000001", '{"newer": {"n": [1, 1e-400]}}': ".newer.n[1] is 1e-400",
                 '{"held": [1e16]}': ".held[0] is 1e16", '{"held": [9007199254740993]}': ".held[0] is 9007199254740993",
                 '{"signin": "\\ud800"}': ".signin holds a lone surrogate", '[1]': "not a JSON object",
                 '{"mode": "sideways"}': "field mode", '{"rules": null}': "field rules", '{"held": [true]}': "field held",
                 '{"rules": {"healsdays": 0}}': "its rules (healsdays) is not", '{"held": [1]} x': "not one JSON value",
                 '{"cap": 6.5}': "its cap is not", '{"testsFrom": "2026-01-01T24:00:00Z"}': "its testsFrom is not"}
        for text, why in cases.items():
            with self.subTest(text=text):
                self.put(text)
                rc, out, err = self.act("hold", "4")
                self.assertEqual((rc, out), (1, ""), f"{text}: {err}")
                self.assertIn(f"{self.path} is not a whole control record", err)
                self.assertIn(why, err)
                self.assertEqual(self.file(), text.encode())

    def test_review_rules_are_read_only_in_their_ranges(self):
        """Bug caught: a stored reviewsmax or reviewsmin outside 1 to 50, or not whole, or a minorstop that is not true,
        false or null, was read, so the review loop (loopstop(), lib/card.sh) compared the reviews with it; or null
        (not set: the pack's value) or an edge of the range was refused."""
        for text, why in (('{"rules": {"reviewsmax": 51}}', "reviewsmax or reviewsmin"), ('{"rules": {"reviewsmin": 0}}', "reviewsmax or reviewsmin"),
                          ('{"rules": {"reviewsmax": 2.5}}', "reviewsmax or reviewsmin"), ('{"rules": {"reviewsmin": "3"}}', "field rules"),
                          ('{"rules": {"minorstop": "on"}}', "field rules"),
                          # Bug: a string rules.healbatch passed the open Rules shape, though the rule is a boolean.
                          ('{"rules": {"healbatch": "on"}}', "field rules"),
                          # Bug: a rules.batchsize out of 1 to 20 passed the Python check, which ctlcheck() refuses.
                          ('{"rules": {"batchsize": 21}}', "batchsize"), ('{"rules": {"batchsize": 0}}', "batchsize"),
                          ('{"rules": {"batchsize": "x"}}', "field rules")):
            with self.subTest(text=text):
                self.put(text)
                rc, out, err = self.act("pause")
                self.assertEqual((rc, out), (1, ""), f"{text}: {err}")
                self.assertIn(why, err)
                self.assertEqual(self.file(), text.encode())
        self.put({"rules": {"reviewsmax": 50, "reviewsmin": 1, "minorstop": False}})
        self.assertEqual([self.rec("pause")["rules"][k] for k in ("reviewsmax", "reviewsmin", "minorstop")], [50, 1, False])
        self.put({"rules": {"reviewsmax": None}})
        self.assertEqual(self.rec("pause")["rules"]["reviewsmax"], None)

    def test_takes_the_shapes_ctlcheck_takes_at_their_edges(self):
        """Bug caught: the reader refused a record lib/control.sh reads, at an edge of a range or a time jq's
        fromdate takes (a 61st second, February 31st)."""
        self.put({"guard": 100, "cap": 1, "testsFrom": "2026-02-31T23:59:61Z", "lanes": [], "nowAt": None,
                  "suiteMachine": {"kind": "ssh", "target": "u@h", "dir": "~"}, "rules": {"pushbatchwhen": "23:59"}})
        self.assertEqual(self.rec("guard", "off")["guard"], None)
        # Bug caught: actions suiteMachine missing or out-of-range machines (1..256) accepted or valid edge rejected.
        for n in (1, 256):
            self.put({"suiteMachine": {"kind": "actions", "machines": n}})
            self.assertEqual(self.rec("pause")["suiteMachine"], {"kind": "actions", "machines": n})
        for bad in ({"kind": "actions", "machines": 0}, {"kind": "actions", "machines": 257},
                    {"kind": "actions", "machines": 1.5}, {"kind": "actions", "machines": 12, "extra": 1}):
            with self.subTest(machine=bad):
                self.put({"suiteMachine": bad})
                rc, _, err = self.act("pause")
                self.assertEqual(rc, 1, err)
                self.assertIn("suiteMachine", err)

    def test_build_prompt_is_read_as_ctlcheck_reads_it(self):
        """Bug caught: the reader refused a record that `control build-prompt` saved (buildPrompt lean or full), or one
        with buildPrompt null, which ctlcheck() takes,
        so the next control action failed; or took a buildPrompt ctlcheck() refuses (half) and wrote over it."""
        for v in ("lean", "full", None):
            with self.subTest(value=v):
                self.put({"buildPrompt": v})
                self.assertEqual(self.rec("pause")["buildPrompt"], v)
        self.put('{"buildPrompt": "half"}')
        rc, out, err = self.act("pause")
        self.assertEqual((rc, out), (1, ""), err)
        self.assertIn("field buildPrompt", err)
        self.assertEqual(self.file(), b'{"buildPrompt": "half"}')

    def test_keeps_a_number_with_a_fraction_as_jq_writes_it_back(self):
        """Bug caught: the reader refused a record that `control preset` writes (a guard of 50.0, which jq keeps as
        written), so a pause did not pause; or wrote such a number back otherwise than jq does (50, 5e1 for 5E+1).
        The text here is what jq -c prints."""
        self.put('{"guard": 50.0, "newer": {"n": [-0, 5e1, 100e-2, 0.1, 12.5]}}')
        rc, out, err = self.act("pause")
        self.assertEqual(rc, 0, err)
        self.assertIn('"guard":50.0,', out)
        self.assertTrue(out.endswith('"newer":{"n":[-0,5E+1,1.00,0.1,12.5]}}\n'), out)

    def test_a_rule_or_key_left_out_is_refused(self):
        """Bug caught: a record with no rules.teststep, or no held, passed the check (Rules and ControlRecord may
        leave a field out; ctlcheck() reads it as null and refuses it) when the defaults do not have it either."""
        with open(DEFAULTS, encoding="utf-8") as f:
            d = json.load(f)
        for drop, why in ((("rules", "teststep"), "it has no rules.teststep"), (("held",), "it has no held")):
            c = json.loads(json.dumps(d))
            (c["rules"] if len(drop) == 2 else c).pop(drop[-1])
            with self.subTest(drop=drop):
                # No facts: a key left out is refused before any test that reads them.
                self.assertEqual(checks.unwhole(c, {}), why)


class Actions(Base):
    def setUp(self):
        super().setUp()
        self.put(RECORD)

    def test_hold_release_and_now(self):
        """Bug caught: a hold, the owner's release (dated, with the sum of a body that is not the owner's), the
        engine's (not dated), a release of an unheld issue under unlabeled, or now (its closed issues dropped, its
        count and the issue's place) differs from control()'s change."""
        r = self.rec("hold", "8", "4", "5")
        self.assertEqual((r["held"], r["released"]), ([3, 4, 5, 8], {}))
        r = self.rec("release", "5", "3", keys=[f'sums={{"5":"{SUM}"}}'])
        self.assertEqual((r["held"], r["released"]), ([4, 8], {"5": {"at": "2026-01-01T00:00:00Z", "sum": SUM}, "3": "2026-01-01T00:00:00Z"}))
        self.assertEqual(r["startSeen"], [3, 5])
        r = self.rec("release", "4", keys=["releaseby=retry"])
        self.assertEqual((r["held"], list(r["released"])), ([8], ["5", "3"]))
        self.assertEqual(self.rec("release", "9", keys=["sums={}", "unlabeled=1"])["released"]["9"], "2026-01-01T00:00:00Z")
        self.assertEqual(sorted(self.rec("release", "10", "11", keys=["sums={}", "benefit=[10]"])["released"]), ["10", "3", "5", "9"])
        r = self.rec("now", "7", keys=["sums={}", "open=[7,9]"])
        self.assertEqual([r[k] for k in ("now", "nowAsked", "nowAt")], [[7], 3, {"7": 3}])
        for args, keys in ((("now", "7", "8"), ["sums={}", "open=[]"]), (("now", "7"), ["sums={}"]), (("release", "7"), [])):
            with self.subTest(args=args, keys=keys):
                self.assertEqual(self.act(*args, keys=keys)[0], 2)

    def test_write_before_issue_refresh_keeps_legacy_parents_eligible_for_migration(self):
        self.put({"held": [8], "startSeen": [8], "handHeld": [8]})
        self.rec("guard", "40")
        with open(os.path.join(self.dir, "issues.json"), "w", encoding="utf-8") as f:
            json.dump([{"number": 8, "parts": [{"number": 9}]}], f)
        with mock.patch.dict(os.environ, CONVEYOR_RULING_LOG=os.path.join(self.dir, "rulings.jsonl")):
            self.assertEqual(self.rec("guard", "41", keys=["repo=sample"])["planHeld"], [8])

    def test_migration_keeps_legacy_and_current_board_holds_out_of_plan_holds(self):
        parents = [8, 10, 12]
        self.put({"held": parents, "startSeen": parents, "handHeld": parents})
        with open(os.path.join(self.dir, "issues.json"), "w", encoding="utf-8") as f:
            json.dump([{"number": n, "parts": [{"number": n + 1}]} for n in parents], f)
        folder = os.path.join(self.dir, "foreman")
        for path, row in ((".claude/rulings/conveyor.jsonl", {"question": "Board control: hold 8"}),
                          ("foreman/rulings.jsonl", {"question": "Board control: hold 12", "repo": "sample"})):
            os.makedirs(os.path.join(self.dir, os.path.dirname(path)))
            with open(os.path.join(self.dir, path), "w", encoding="utf-8") as f:
                json.dump({"source": "dashboard", **row}, f)
        with mock.patch.dict(os.environ, HOME=self.dir, XDG_CONFIG_HOME=self.dir, CONVEYOR_MAIN=self.dir,
                             CONVEYOR_FOREMAN_DIR=folder, CONVEYOR_RULING_LOG=""):
            result = self.rec("guard", "41", keys=["repo=sample"])
        self.assertEqual(result["handHeld"], [8, 12])
        self.assertEqual(result["planHeld"], [10])

    def test_release_covered_uses_present_ovlsums(self):
        """Bug caught (E1): releasing a covered issue copied the stale covered[k].sum into ovlBuild instead of the
        issue's present text sum (ovlsums=), or fell back to it when ovlsums= was missing or the issue was closed."""
        stale, fresh = "1" * 64, "2" * 64
        self.put({"held": [5, 6], "covered": {"5": {"sha": "abc", "reason": "r", "sum": stale},
                                              "6": {"sha": "def", "reason": "r", "sum": stale}}})
        rc, _, err = self.act("release", "5", keys=["sums={}"])
        self.assertEqual(rc, 2, err)
        self.assertIn("ovlsums=", err)
        r = self.rec("release", "5", keys=["sums={}", f'ovlsums={{"5":"{fresh}"}}'])
        self.assertEqual((r["held"], r["covered"].get("5"), r["ovlBuild"]["5"]), ([6], None, fresh))
        # Closed covered issue (absent from ovlsums): pops covered without copying stale sum into ovlBuild.
        r = self.rec("release", "6", keys=["sums={}", "ovlsums={}"])
        self.assertEqual((r["held"], r["covered"].get("6"), "6" in r.get("ovlBuild", {})), ([], None, False))

    def test_holdby_plan_marks_seen_without_claiming_an_owner_hold(self):
        """Bug caught: a plan parent appeared new or owner-held, or a second hold rewrote the file."""
        r = self.rec("hold", "8", "9", keys=["holdby=plan"])
        self.assertEqual((r["held"], r["startSeen"], r["planHeld"], r["released"]), ([3, 5, 8, 9], [8, 9], [8, 9], {"5": "x"}))
        self.assertNotIn("handHeld", r)
        before = self.file()
        self.rec("hold", "8", "9", keys=["holdby=plan"])
        self.assertEqual(self.file(), before)
        self.assertEqual(self.rec("release", "8", keys=["sums={}"])["planHeld"], [9])

    def test_dropped_holds_are_logged_with_who_dropped_them(self):
        """Bug caught: a hold the write drops (one of the file's own held list) has no line in the hold log, or one
        that does not name who dropped it and when."""
        self.rec("release", "3", "5", keys=["releaseby=retry"])
        with open(self.log, encoding="utf-8") as f:
            self.assertEqual(f.read(), '{"at":"2026-01-01T00:00:00Z","issue":3,"by":"control x"}\n'
                             '{"at":"2026-01-01T00:00:00Z","issue":5,"by":"control x"}\n')

    def test_a_hold_or_release_is_stamped_and_cap_only_dates_a_record_with_no_stamp(self):
        """Bug caught: a write that changes held, startSeen or released left no time beside the record (stamp()), so
        the Board's snapshot took a list read before it as fresh and dropped the hold; or `control cap` dated it, so a
        closed issue never left startSeen. A stamp that cannot be written leaves the record unchanged.
        Bug caught too: the first `control cap` on a record from before stamps (none beside it) left none and made the
        file newer than a list read before the cap, so the snapshot kept a closed issue in startSeen. It is stamped at
        the file's time before the cap (whole seconds), older than that list (readAt 23:55), and a later cap keeps it."""
        at = self.path + ".heldat"
        os.utime(self.path, (1767225000.7, 1767225000.7))
        self.rec("cap", "2")
        with open(at, encoding="utf-8") as f:
            self.assertEqual(f.read(), "2025-12-31T23:50:00Z\n", "cap on a record with no stamp")
        self.assertLess(core.heldat(self.path), 1767225300, "the stamp is not older than a list read before the cap")
        self.rec("cap", "3")
        with open(at, encoding="utf-8") as f:
            self.assertEqual(f.read(), "2025-12-31T23:50:00Z\n", "cap moved the stamp")
        self.rec("hold", "9")
        with open(at, encoding="utf-8") as f:
            self.assertEqual(f.read(), "2026-01-01T00:00:00Z\n")
        os.unlink(at)
        self.rec("release", "9", keys=["sums={}"])
        self.assertTrue(os.path.exists(at), "release did not stamp the record")
        os.mkdir(at + ".new")
        was = self.file()
        rc, _, err = self.act("hold", "4")
        self.assertEqual((rc, self.file()), (1, was), err)
        self.assertIn(f"cannot write {at}", err)

    def cap_with_pause_at(self, name):
        """`control cap 2` with the engine's `control pause` (PAUSE) started when core.<name> returns in it, the record
        at mode run: what the pause said of the control record's lock (got: it ran whole before the cap went on). The
        pause and the cap have ended, each with exit 0."""
        self.put({"mode": "run"})
        real, r, w, ps, said = getattr(core, name), *os.pipe(), [], []

        def then_pause(*a):
            got = real(*a)
            if not ps:
                ps.append(subprocess.Popen(["bash", "-c", PAUSE, "pause", CONVEYOR, self.dir, str(w)], env=self.bashenv(),
                                           pass_fds=(w,), stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True))
                os.close(w)
                said.append(os.read(r, 16).decode().strip())  # the barrier: once the pause has tried the lock
                if said[0] == "got":
                    ps[0].wait(timeout=60)
            return got
        try:
            with mock.patch.object(core, name, then_pause):
                self.rec("cap", "2")
        finally:
            if not ps:
                os.close(w)
            os.close(r)
        self.assertTrue(ps, f"core.{name} was not called in `control cap 2`")
        out, err = ps[0].communicate(timeout=60)
        self.assertEqual(ps[0].returncode, 0, f"control pause: {out} {err}")
        return said[0] if said else ""

    def test_a_write_keeps_a_pause_saved_after_its_read(self):
        """Bug caught: `control pause` takes no card records' lock, so a writer under that lock (a `control cap`) that
        read the record before the pause was saved wrote its mode back, and the pause was undone (keepmode())."""
        self.assertEqual(self.cap_with_pause_at("read"), "got", "the pause was held up before the cap took the lock")
        self.assertEqual([json.loads(self.file())[k] for k in ("mode", "cap")], ["pause", 2])

    def test_a_pause_waits_for_a_write_that_holds_the_control_records_lock(self):
        """Bug caught: a write of the record (write()) that does not hold the control record's lock from its read of
        the mode on disk (keepmode()) to its write let a `control pause` save in between, and wrote the mode it read
        over the pause."""
        self.assertEqual(self.cap_with_pause_at("keepmode"), "wait", "the pause took the lock while the cap held it")
        self.assertEqual([json.loads(self.file())[k] for k in ("mode", "cap")], ["pause", 2])

    def test_order_unpin_cap_guard_and_mode(self):
        """Bug caught: an order (each pin once, card ids kept as text), its --was check, an unpin, a cap (the lanes
        past it dropped; keep refused when one has kinds), a guard or a mode change differs from control()'s."""
        self.assertEqual(self.rec("order", "9", "c20260101T000000-p-9", "9")["order"], [9, "c20260101T000000-p-9"])
        self.assertEqual(self.rec("order", "--was", '["9","c20260101T000000-p-9"]', "4")["order"], [4])
        for args in (("order", "--was", '["9"]', "4"), ("order", "--was", "[9]", "4"), ("unpin", "--was", '["9"]', "4"), ("order", "x"), ("order",), ("unpin", "c1\n")):
            with self.subTest(args=args):
                self.assertEqual(self.act(*args)[0], 2)
        self.assertEqual(self.rec("unpin", "--was", '["4"]', "4", "8")["order"], [])
        rc, _, err = self.act("cap", "2", "keep")
        self.assertEqual(rc, 2)
        self.assertIn("it would cut the kinds of Card 3", err)
        self.assertEqual([self.rec("cap", "2")[k] for k in ("cap", "lanes")], [2, [["issue"], []]])
        self.assertEqual([self.rec("cap", "off")[k] for k in ("cap", "lanes")], [None, [["issue"], []]])
        self.assertEqual(self.rec("guard", "40")["guard"], 40)
        self.assertEqual([self.rec("resume")[k] for k in ("mode", "signin")], ["run", None])
        for args in (("cap", "0"), ("cap", "08"), ("guard", "101"), ("pause", "now"), ("hold",), ("hold", "0")):
            with self.subTest(args=args):
                self.assertEqual(self.act(*args)[0], 2)

    def test_timed_pause_and_clear(self):
        """Bug caught: pause --for/--until accepted invalid durations, units, dates or out-of-range times, computed
        the wrong UTC pauseUntil, or plain pause/resume/stop failed to clear pauseUntil to None."""
        # Base clock from Base.act is 1767225600 (2026-01-01T00:00:00Z).
        self.assertEqual(self.rec("pause", "--for", "1m")["pauseUntil"], "2026-01-01T00:01:00Z")
        self.assertEqual(self.rec("pause", "--for", "1440m")["pauseUntil"], "2026-01-02T00:00:00Z")
        self.assertEqual(self.rec("pause", "--for", "1h")["pauseUntil"], "2026-01-01T01:00:00Z")
        self.assertEqual(self.rec("pause", "--for", "168h")["pauseUntil"], "2026-01-08T00:00:00Z")
        self.assertEqual(self.rec("pause", "--until", "2026-01-03T12:34:56Z")["pauseUntil"], "2026-01-03T12:34:56Z")
        self.assertEqual(self.rec("pause", "--until", "2026-01-08T00:00:00Z")["pauseUntil"], "2026-01-08T00:00:00Z")
        # HH:MM later today stays on the same UTC date; equal/earlier wraps to the next UTC date.
        self.assertEqual(self.rec("pause", "--until", "05:30")["pauseUntil"], "2026-01-01T05:30:00Z")
        self.assertEqual(self.rec("pause", "--until", "00:00")["pauseUntil"], "2026-01-02T00:00:00Z")
        self.assertEqual(self.rec("pause", "--until", "00:00", clock="1767225630")["pauseUntil"], "2026-01-02T00:00:00Z")
        before = self.file()
        for args in (
            ("pause", "--for"), ("pause", "--for", "0m"), ("pause", "--for", "05m"),
            ("pause", "--for", "1441m"), ("pause", "--for", "169h"), ("pause", "--for", "30s"),
            ("pause", "--for", "2d"), ("pause", "--for", "-1h"), ("pause", "--until", "2026-01-01T00:00:00Z"),
            ("pause", "--until", "2025-12-31T23:59:59Z"), ("pause", "--until", "2026-01-08T00:00:01Z"),
            ("pause", "--until", "2026-02-30T00:00:00Z"), ("pause", "--until", "24:00"),
            ("pause", "--until", "12:60"), ("pause", "--bad", "1h"), ("pause", "--for", "1h", "extra"),
            ("resume", "--for", "1h"), ("stop", "--for", "1h"),
        ):
            with self.subTest(args=args):
                self.assertEqual(self.act(*args)[0], 2)
                self.assertEqual(self.file(), before)
        self.assertEqual([self.rec("pause")[k] for k in ("mode", "pauseUntil")], ["pause", None])
        self.rec("pause", "--for", "30m")
        self.put(json.dumps({**json.loads(self.file()), "signin": "auth failed"}))
        self.assertEqual([self.rec("resume")[k] for k in ("mode", "pauseUntil", "signin")], ["run", None, None])
        self.rec("pause", "--for", "30m")
        self.assertEqual([self.rec("stop")[k] for k in ("mode", "pauseUntil")], ["stop", None])

    def test_keepmode_preserves_pause_until(self):
        """Bug caught: keepmode() dropped a concurrent pauseUntil change (or overwrote a writer that changed mode
        or pauseUntil itself) under CONTROL.lock."""
        cases = (
            ("run->timed pause", {"mode": "run", "pauseUntil": None}, {"mode": "pause", "pauseUntil": "2026-01-01T01:00:00Z"},
             {"mode": "run", "pauseUntil": None}, ("pause", "2026-01-01T01:00:00Z")),
            ("paused->extended pauseUntil", {"mode": "pause", "pauseUntil": None}, {"mode": "pause", "pauseUntil": "2026-01-01T02:00:00Z"},
             {"mode": "pause", "pauseUntil": None}, ("pause", "2026-01-01T02:00:00Z")),
            ("timed pause->plain pause clear", {"mode": "pause", "pauseUntil": "2026-01-01T01:00:00Z"}, {"mode": "pause", "pauseUntil": None},
             {"mode": "pause", "pauseUntil": "2026-01-01T01:00:00Z"}, ("pause", None)),
            ("writer changing mode wins", {"mode": "run", "pauseUntil": None}, {"mode": "pause", "pauseUntil": "2026-01-01T01:00:00Z"},
             {"mode": "stop", "pauseUntil": None}, ("stop", None)),
            ("writer changing pauseUntil wins", {"mode": "pause", "pauseUntil": "2026-01-01T01:00:00Z"}, {"mode": "pause", "pauseUntil": "2026-01-01T02:00:00Z"},
             {"mode": "pause", "pauseUntil": None}, ("pause", None)),
            ("non-string disk pauseUntil ignored", {"mode": "pause", "pauseUntil": "2026-01-01T01:00:00Z"}, {"mode": "pause", "pauseUntil": 123},
             {"mode": "pause", "pauseUntil": "2026-01-01T01:00:00Z"}, ("pause", "2026-01-01T01:00:00Z")),
        )
        for name, was, disk, rec, want in cases:
            with self.subTest(name=name):
                self.put(disk)
                got = dict(rec)
                core.keepmode(self.path, was, got)
                self.assertEqual((got.get("mode"), got.get("pauseUntil")), want)

    def test_retired_pick(self):
        """Shadow must not be set again or restored by preset Undo after the next write."""
        rc, _, err = self.act("rules", "pick=shadow", keys=["prefix=area:"])
        self.assertEqual(rc, 2)
        self.assertIn("pick=off or pick=on", err)
        old = {"rules": {"pick": "shadow", "split": "shadow"}}
        self.put({**old, "preset": {"id": "mine", "version": 1, "at": "t", "set": old, "was": old}})
        rc, _, err = self.act("pause")
        self.assertEqual(rc, 0, err)
        self.assertEqual(err.count("Pick settings was Shadow"), 1)
        saved = json.loads(self.file())
        for source in (saved, saved["preset"]["set"], saved["preset"]["was"]):
            self.assertEqual((source["rules"]["pick"], source["rules"]["split"]), ("off", "shadow"))
        self.assertNotIn("Pick settings was Shadow", self.act("resume")[2])

    def test_rules(self):
        """Bug caught: a rule set otherwise than control() sets it (an area rule in never, a number, a dollar limit
        off as 0, retired keys kept), a rule it does not take (including retired serena=build) changed the record, or
        a pair of test rules that cannot hold together was saved."""
        r = self.rec("rules", "area:old=on", "area:new=off", "healsdays=7", "batchsize=5", "cardusd=off", "pushbatchwhen=02:30",
                     "P2=on", "pick=on", keys=["prefix=area:"])
        self.assertEqual([r["rules"][k] for k in ("never", "healsdays", "batchsize", "cardusd", "pushbatchwhen", "P2", "pick")],
                         [["area:new"], 7, 5, 0, "02:30", True, "on"])
        self.assertNotIn("pickBack", r)
        self.assertNotIn("noMockup", r)
        self.assertNotIn("serena", r["rules"])
        for args in (("P4=off",), ("healsdays=3651",), ("batchsize=21",), ("serena=build",), ("serena=off",), ("serena=all",), ("area:x y=on",)):
            with self.subTest(args=args):
                self.assertEqual(self.act("rules", *args, keys=["prefix=area:"])[0], 2)
        self.assertEqual(self.act("rules", "P1=on")[0], 2, "rules with no prefix= key")
        self.rec("rules", "teststeponly=on", keys=["prefix=area:"])
        rc, _, err = self.act("rules", "testskip=on", keys=["prefix=area:"])
        self.assertEqual(rc, 2)
        self.assertIn("control rules: testskip=on with teststeponly=on is refused", err)

    def test_strips_legacy_serena(self):
        """Bug caught: an existing control.json with legacy rules.serena in the record or preset set/was maps failed
        validation or kept serena on read."""
        raw = {"rules": {"serena": ["build"]}, "preset": {
            "id": "p", "version": 1, "at": "2026-01-01T00:00:00Z",
            "set": {"rules": {"serena": ["build"], "P1": True}},
            "was": {"rules": {"serena": []}, "preset": {"set": {"rules": {"serena": ["review"]}}}},
        }}
        self.put(raw)
        c, _ = core.read(self.path, core.defaults(DEFAULTS), control.options(FACTS, needed=()))
        self.assertNotIn("serena", c["rules"])
        self.assertNotIn("serena", c["preset"]["set"]["rules"])
        self.assertNotIn("serena", c["preset"]["was"]["rules"])
        self.assertNotIn("serena", c["preset"]["was"]["preset"]["set"]["rules"])
        self.assertTrue(c["preset"]["set"]["rules"]["P1"])

    def test_nightly_rule_clears_the_nightly_note(self):
        """Bug caught: the owner's `control rules nightly=off` left the loop start's nightly note (nightlyask(),
        lib/control.sh) in the record, so Needs you kept asking after the owner chose; nightlyAsked stays, so no
        later start writes the note again."""
        self.put({"nightlyAsked": True, "nightlyNote": {"at": "2026-01-01T00:00:00Z", "reason": "r"}})
        r = self.rec("rules", "nightly=off", keys=["prefix=area:"])
        self.assertEqual([r["rules"]["nightly"], r.get("nightlyAsked"), "nightlyNote" in r], [False, True, False])

    def test_review_rules(self):
        """Bug caught: reviewsmax and reviewsmin not kept as numbers, or minorstop not as true or false; a reviewsmin
        over the reviewsmax in force (the record's, else the pack's reviews= key) saved; or, with the pack's values
        unread (no reviews= key), one of the two saved unchecked."""
        k = ["prefix=area:", "reviews=3 1"]
        r = self.rec("rules", "reviewsmax=5", "reviewsmin=4", "minorstop=off", keys=k)
        self.assertEqual([r["rules"][x] for x in ("reviewsmax", "reviewsmin", "minorstop")], [5, 4, False])
        before = self.file()
        for args, keys, want in ((("reviewsmax=3",), k, (2, "reviewsmin 4 is more than reviewsmax 3")),
                                 (("reviewsmax=50", "reviewsmin=51"), k, (2, "is not a rule and a value it takes")),
                                 (("reviewsmin=2",), ["prefix=area:"], (1, "the review rules could not be read"))):
            with self.subTest(args=args, keys=keys):
                rc, _, err = self.act("rules", *args, keys=keys)
                self.assertEqual(rc, want[0], err)
                self.assertIn(want[1], err)
                self.assertEqual(self.file(), before)
        self.put({})
        rc, _, err = self.act("rules", "reviewsmin=3", keys=["prefix=area:", "reviews=2 1"])
        self.assertEqual(rc, 2, err)
        self.assertIn("control rules: reviewsmin 3 is more than reviewsmax 2", err)
        self.assertEqual(self.rec("rules", "minorstop=on", keys=["prefix=area:"])["rules"]["minorstop"], True)

    def test_retired_rule_cannot_be_set_or_copied_to_the_next_record(self):
        self.put({"rules": {"hiddenauthor": True, "overlap": False, "P2": False}})
        rc, _, err = self.act("rules", "hiddenauthor=on", keys=["prefix=area:"])
        self.assertEqual(rc, 2, err)
        self.assertIn("is not a rule", err)
        self.assertEqual(self.act("rules", "overlap=on", keys=["prefix=area:"])[0], 2)
        saved = self.rec("pause")["rules"]
        self.assertNotIn("hiddenauthor", saved)
        self.assertNotIn("overlap", saved)
        rules = json.loads(self.file())["rules"]
        self.assertNotIn("hiddenauthor", rules)
        self.assertNotIn("overlap", rules)
        self.assertIs(rules["P2"], False)


class RuleBoundaries(Base):
    def setUp(self):
        super().setUp()
        self.defaults = core.defaults(DEFAULTS)
        self.facts = control.options([*FACTS, f"holdlog={self.log}", "by=x"])

    def read_current(self):
        """Read the current record with defaults merged and verify every default top-level and rule key is present."""
        rec, _ = core.read(self.path, core.defaults(DEFAULTS), self.facts)
        self.assertTrue(set(self.defaults).issubset(rec))
        self.assertTrue(set(self.defaults["rules"]).issubset(rec["rules"]))
        return rec

    def assert_rule_refused(self, args, bad_arg=None, keys=("prefix=area:",), expect=None):
        """Assert `control rules *args` exits 2 with its refusal line, leaves control.json unchanged (or absent),
        and keeps the record readable with existing defaults."""
        existed = os.path.exists(self.path)
        before = self.file() if existed else None
        rc, out, err = self.act("rules", *args, keys=list(keys))
        self.assertEqual((rc, out), (2, ""), f"rules {args}: {err}")
        want = expect or f"conveyor: control rules: {bad_arg} is not a rule and a value it takes; nothing changed"
        self.assertIn(want, err)
        if existed:
            self.assertEqual(self.file(), before, f"refused rules {args} changed the record")
            return self.read_current()
        self.assertFalse(os.path.exists(self.path), f"refused rules {args} wrote a record")
        rec = self.read_current()
        self.assertEqual(rec, self.defaults)
        return rec

    def assert_rule_bad_values(self, key, bad_values):
        for v in bad_values:
            arg = f"{key}={v}"
            with self.subTest(arg=arg):
                self.assert_rule_refused((arg,), arg)

    def assert_stored_refused(self, obj, why):
        """Assert a stored record with an invalid field or rule value is refused on read (exit 1), names why, and
        stays byte-for-byte unchanged on disk."""
        raw = json.dumps(obj)
        self.put(raw)
        rc, out, err = self.act("rules", "P1=on", keys=["prefix=area:"])
        self.assertEqual((rc, out), (1, ""), f"{raw}: {err}")
        self.assertIn(f"{self.path} is not a whole control record", err)
        self.assertIn(why, err)
        self.assertEqual(self.file(), raw.encode("utf-8"))

    def assert_stored_bad_values(self, key, bad_cases):
        for val, why in bad_cases:
            with self.subTest(key=key, stored=val):
                self.assert_stored_refused({"rules": {key: val}}, why)

    def test_quiet_boundaries(self):
        """Bug caught: rules.quiet lost its default null, refused same-day or overnight wrap windows, accepted
        equal-endpoint, malformed, or out-of-range values (via `control rules` or a stored file), failed to clear to
        null on off, or changed the record on refusal."""
        bad = ("06:00-06:00", "24:00-06:00", "22:60-06:00", "6:00-9:00", "22:00", "22:00-06:00-07:00", "")
        self.assertIsNone(self.read_current()["rules"]["quiet"])
        self.assert_rule_bad_values("quiet", bad)
        for v in ("13:00-21:00", "22:00-06:00", "13:00-13:30"):
            with self.subTest(value=v):
                self.assertEqual(self.rec("rules", f"quiet={v}", keys=["prefix=area:"])["rules"]["quiet"], v)
        self.assert_rule_bad_values("quiet", bad)
        self.assertIsNone(self.rec("rules", "quiet=off", keys=["prefix=area:"])["rules"]["quiet"])
        for v in (None, "13:00-21:00", "22:00-06:00"):
            with self.subTest(stored_ok=v):
                self.put({"rules": {"quiet": v}})
                self.assertEqual(self.read_current()["rules"]["quiet"], v)
        self.assert_stored_bad_values("quiet", (("06:00-06:00", "its rules (quiet) is not"),
                                                ("25:00-06:00", "its rules (quiet) is not"),
                                                ("22:00-06:99", "its rules (quiet) is not"),
                                                (123, "field rules"), (True, "field rules")))

    def test_blockrun_boundaries(self):
        """Bug caught: blockrun lost its default 3, refused its edges 0 or 100, accepted out-of-range, negative,
        leading-zero, fractional or non-numeric inputs (via `control rules` or a stored file), stored text instead of
        an integer, or changed the record on refusal."""
        bad = ("101", "-1", "03", "off", "1.5", "")
        self.assertEqual(self.read_current()["rules"]["blockrun"], 3)
        self.assert_rule_bad_values("blockrun", bad)
        for v, want in (("0", 0), ("1", 1), ("99", 99), ("100", 100)):
            with self.subTest(value=v):
                got = self.rec("rules", f"blockrun={v}", keys=["prefix=area:"])["rules"]["blockrun"]
                self.assertEqual((type(got), got), (int, want))
        self.assert_rule_bad_values("blockrun", bad)
        self.assertEqual(self.read_current()["rules"]["blockrun"], 100)
        for v in (0, 100):
            with self.subTest(stored_ok=v):
                self.put({"rules": {"blockrun": v}})
                self.assertEqual(self.read_current()["rules"]["blockrun"], v)
        self.assert_stored_bad_values("blockrun", ((-1, "its rules (blockrun) is not"), (101, "its rules (blockrun) is not"),
                                                   (1.5, "its rules (blockrun) is not"), ("3", "field rules"),
                                                   (None, "field rules"), (True, "field rules")))

    def test_legacy_mutation_rules_load_but_cannot_be_set(self):
        legacy = {"mutidle": True, "mutwhen": "both", "mutmin": 80}
        self.assertTrue(legacy.keys().isdisjoint(self.read_current()["rules"]))
        self.put({"rules": legacy})
        rules = self.read_current()["rules"]
        self.assertEqual({k: rules[k] for k in legacy}, legacy)
        for arg in ("mutidle=off", "mutwhen=test", "mutmin=70"):
            self.assert_rule_refused((arg,), arg, keys=("prefix=area:",))

    def test_usd_limit_boundaries(self):
        """Bug caught: cardusd or issueusd lost its default (10, 25), failed to store off as 0, refused 1 or 100000,
        accepted 0, negative, leading-zero, fractional, >100000 or empty values (via `control rules` or a stored
        file), or changed the record on refusal."""
        bad = ("-1", "0", "05", "1.5", "100001", "", "on")
        r = self.read_current()
        self.assertEqual((r["rules"]["cardusd"], r["rules"]["issueusd"]), (10, 25))
        for k in ("cardusd", "issueusd"):
            self.assert_rule_bad_values(k, bad)
        r = self.rec("rules", "cardusd=5", "issueusd=off", keys=["prefix=area:"])
        self.assertEqual((r["rules"]["cardusd"], r["rules"]["issueusd"]), (5, 0))
        r = self.rec("rules", "cardusd=100000", "issueusd=1", keys=["prefix=area:"])
        self.assertEqual((r["rules"]["cardusd"], r["rules"]["issueusd"]), (100000, 1))
        r = self.rec("rules", "cardusd=off", "issueusd=100000", keys=["prefix=area:"])
        self.assertEqual((r["rules"]["cardusd"], r["rules"]["issueusd"]), (0, 100000))
        r = self.rec("rules", "cardusd=1", "issueusd=25", keys=["prefix=area:"])
        self.assertEqual((type(r["rules"]["cardusd"]), r["rules"]["cardusd"], r["rules"]["issueusd"]), (int, 1, 25))
        for k in ("cardusd", "issueusd"):
            self.assert_rule_bad_values(k, bad)
        r = self.read_current()
        self.assertEqual((r["rules"]["cardusd"], r["rules"]["issueusd"]), (1, 25))
        for pair in ((0, 100000), (100000, 0)):
            self.put({"rules": {"cardusd": pair[0], "issueusd": pair[1]}})
            r = self.read_current()
            self.assertEqual((r["rules"]["cardusd"], r["rules"]["issueusd"]), pair)
        stored_bad = ((-1, "its rules (cardusd, issueusd or dayusd) is not"),
                      (100001, "its rules (cardusd, issueusd or dayusd) is not"),
                      (1.5, "its rules (cardusd, issueusd or dayusd) is not"),
                      ("5", "field rules"), (None, "field rules"), (True, "field rules"))
        for k in ("cardusd", "issueusd"):
            self.assert_stored_bad_values(k, stored_bad)

    def test_pushbatch_rule_boundaries(self):
        """Bug caught: pushbatchwhen lost its default 2, refused 1, 100, 00:00 or 23:59, stored a count as text, or
        accepted 0, >100, leading zeros, 24:00, 23:60 or single-digit hours; pushbatchtests lost its default linked
        or accepted words other than linked/all; or a refusal changed the record."""
        bad_when = ("0", "101", "-1", "05", "24:00", "23:60", "2:30", "off", "")
        bad_tests = ("whole", "on", "All", "")
        r = self.read_current()
        self.assertEqual((r["rules"]["pushbatchwhen"], r["rules"]["pushbatchtests"]), (2, "linked"))
        self.assert_rule_bad_values("pushbatchwhen", bad_when)
        self.assert_rule_bad_values("pushbatchtests", bad_tests)
        r = self.rec("rules", "pushbatchwhen=00:00", "pushbatchtests=all", keys=["prefix=area:"])
        self.assertEqual((r["rules"]["pushbatchwhen"], r["rules"]["pushbatchtests"]), ("00:00", "all"))
        r = self.rec("rules", "pushbatchwhen=02:30", "pushbatchtests=linked", keys=["prefix=area:"])
        self.assertEqual((r["rules"]["pushbatchwhen"], r["rules"]["pushbatchtests"]), ("02:30", "linked"))
        self.assertEqual(self.rec("rules", "pushbatchwhen=23:59", keys=["prefix=area:"])["rules"]["pushbatchwhen"], "23:59")
        for v, want in (("1", 1), ("5", 5), ("100", 100)):
            got = self.rec("rules", f"pushbatchwhen={v}", keys=["prefix=area:"])["rules"]["pushbatchwhen"]
            self.assertEqual((type(got), got), (int, want))
        self.assert_rule_bad_values("pushbatchwhen", bad_when)
        self.assert_rule_bad_values("pushbatchtests", bad_tests)
        r = self.read_current()
        self.assertEqual((r["rules"]["pushbatchwhen"], r["rules"]["pushbatchtests"]), (100, "linked"))
        for v in (1, 100, "00:00", "23:59"):
            self.put({"rules": {"pushbatchwhen": v}})
            self.assertEqual(self.read_current()["rules"]["pushbatchwhen"], v)
        for v in ("linked", "all"):
            self.put({"rules": {"pushbatchtests": v}})
            self.assertEqual(self.read_current()["rules"]["pushbatchtests"], v)
        self.assert_stored_bad_values("pushbatchwhen", ((0, "its rules (pushbatchwhen) is not"),
                                                        (101, "its rules (pushbatchwhen) is not"),
                                                        (1.5, "its rules (pushbatchwhen) is not"),
                                                        ("24:00", "its rules (pushbatchwhen) is not"),
                                                        ("23:60", "its rules (pushbatchwhen) is not"),
                                                        ("2:30", "its rules (pushbatchwhen) is not"),
                                                        (None, "field rules"), (True, "field rules")))
        self.assert_stored_bad_values("pushbatchtests", (("whole", "field rules"), (True, "field rules"), (None, "field rules")))

    def test_issue_creation_flag_boundaries(self):
        """Bug caught: foremanissues, followupissues, releaseissues or splitissues lost its default true, polluted
        rules.never, accepted values other than on/off or non-boolean stored values, or changed the record on refusal."""
        flags = ("foremanissues", "followupissues", "releaseissues", "splitissues")
        bad = ("maybe", "true", "1", "")
        r = self.read_current()
        self.assertEqual([r["rules"][k] for k in flags], [True, True, True, True])
        for k in flags:
            self.assert_rule_bad_values(k, bad)
        r = self.rec("rules", *(f"{k}=off" for k in flags), keys=["prefix=area:"])
        self.assertEqual(([r["rules"][k] for k in flags], r["rules"]["never"]), ([False, False, False, False], []))
        r = self.rec("rules", "foremanissues=on", "splitissues=on", keys=["prefix=area:"])
        self.assertEqual(([r["rules"][k] for k in flags], r["rules"]["never"]), ([True, False, False, True], []))
        r = self.rec("rules", "followupissues=on", "releaseissues=on", keys=["prefix=area:"])
        self.assertEqual(([r["rules"][k] for k in flags], r["rules"]["never"]), ([True, True, True, True], []))
        for k in flags:
            self.assert_rule_bad_values(k, bad)
        self.put({"rules": {k: False for k in flags}})
        self.assertEqual([self.read_current()["rules"][k] for k in flags], [False, False, False, False])
        for k in flags:
            self.assert_stored_bad_values(k, (("on", "field rules"), (1, "field rules"), (None, "field rules")))

    def test_sweep_and_batch_flag_boundaries(self):
        """Bug caught: docsweeps, harmbatch or healbatch read as true on a record saved before the rule existed,
        dropped the key instead of storing false when turned off, polluted rules.never, accepted values other than
        on/off or non-boolean stored values, or changed the record on refusal."""
        flags = ("docsweeps", "harmbatch", "healbatch")
        bad = ("maybe", "true", "shadow", "")
        self.assertEqual([self.read_current()["rules"][k] for k in flags], [False] * len(flags))
        for k in flags:
            self.assert_rule_bad_values(k, bad)
        self.put({"rules": {"P1": False}})
        r = self.read_current()
        self.assertEqual([r["rules"][k] for k in (*flags, "P1")], [False] * (len(flags) + 1))
        for k in flags:
            r = self.rec("rules", f"{k}=on", keys=["prefix=area:"])
            self.assertEqual((r["rules"][k], r["rules"]["never"]), (True, []))
            r = self.rec("rules", f"{k}=off", keys=["prefix=area:"])
            self.assertEqual((r["rules"][k], r["rules"]["never"]), (False, []))
            self.assertIs(json.loads(self.file())["rules"][k], False)
        for k in flags:
            self.assert_rule_bad_values(k, bad)
        self.put({"rules": {k: True for k in flags}})
        self.assertEqual([self.read_current()["rules"][k] for k in flags], [True] * len(flags))
        for k in flags:
            self.assert_stored_bad_values(k, (("on", "field rules"), (1, "field rules"), (None, "field rules")))

    def test_retired_rules_load_but_cannot_be_set(self):
        """Old controls must still load without re-enabling retired gates."""
        self.put({"rules": {"split": "on", "grown": "on", "docsfix": True, "bugproof": True}})
        self.assertEqual(self.read_current()["rules"]["split"], "on")
        for key in ("grown", "docsfix", "bugproof"):
            self.assert_rule_bad_values(key, ("on",))
        self.assert_stored_bad_values("grown", (("maybe", "field rules"), (True, "field rules")))

    def test_lint_visible_push_and_split_boundaries(self):
        """Bug caught: willcheck, lint, visible, push or split lost its default, overrode a saved
        non-default value, polluted rules.never, accepted invalid values (such as visible=shadow or split=maybe) or
        invalid stored values, or changed the record on refusal."""
        bad = (("willcheck", ("maybe", "true", "")), ("lint", ("maybe", "shadow", "")), ("visible", ("maybe", "shadow", "")),
               ("push", ("maybe", "yes", "")), ("split", ("maybe", "all", "On", "")))
        r = self.read_current()
        self.assertEqual([r["rules"][k] for k in ("lint", "visible", "push", "split")], [True, False, False, "on"])
        for k, vals in bad:
            self.assert_rule_bad_values(k, vals)
        toggles = (("willcheck=off", "willcheck", False), ("willcheck=on", "willcheck", True),
                   ("lint=off", "lint", False), ("lint=on", "lint", True), ("visible=on", "visible", True),
                   ("visible=off", "visible", False), ("push=on", "push", True), ("push=off", "push", False),
                   ("split=off", "split", "off"), ("split=shadow", "split", "shadow"), ("split=on", "split", "on"))
        for arg, k, want in toggles:
            r = self.rec("rules", arg, keys=["prefix=area:"])
            self.assertEqual((r["rules"][k], r["rules"]["never"]), (want, []))
        for k, vals in bad:
            self.assert_rule_bad_values(k, vals)
        self.put({"rules": {"lint": False, "visible": True, "push": True, "split": "shadow"}})
        r = self.read_current()
        self.assertEqual([r["rules"][k] for k in ("lint", "visible", "push", "split")], [False, True, True, "shadow"])
        self.assertIs(r["rules"]["willcheck"], True)
        for k in ("willcheck", "lint", "visible", "push"):
            self.assert_stored_bad_values(k, (("yes", "field rules"), ("on", "field rules"), (1, "field rules"), (None, "field rules")))
        self.assert_stored_bad_values("split", (("maybe", "field rules"), (True, "field rules"), (None, "field rules")))

    def test_atomic_multi_rule_refusal(self):
        """Bug caught: a multi-rule call whose first rule is valid and a later rule is invalid (such as
        `issueusd=5 cardusd=-1`), or whose rules violate a cross-rule invariant (test rules or review limits),
        partially wrote the valid rule instead of refusing atomically with the record unchanged."""
        r = self.assert_rule_refused(("issueusd=5", "cardusd=-1"), "cardusd=-1")
        self.assertEqual((r["rules"]["cardusd"], r["rules"]["issueusd"]), (10, 25))
        self.rec("rules", "cardusd=7", keys=["prefix=area:"])
        cases = (
            (("issueusd=5", "cardusd=-1"), ("prefix=area:",), "cardusd=-1", None),
            (("blockrun=10", "mutwhen=both"), ("prefix=area:",), "mutwhen=both", None),
            (("push=on", "visible=shadow"), ("prefix=area:",), "visible=shadow", None),
            (("cardusd=5", "teststeponly=on", "testskip=on"), ("prefix=area:",), None,
             "control rules: testskip=on with teststeponly=on is refused"),
            (("push=on", "teststeponly=on", "teststep=solo"), ("prefix=area:",), None,
             "control rules: teststep=solo with teststeponly=on is refused"),
            (("push=on", "reviewsmax=2", "reviewsmin=3"), ("prefix=area:", "reviews=3 1"), None,
             "control rules: reviewsmin 3 is more than reviewsmax 2"),
        )
        for args, keys, bad_arg, expect in cases:
            with self.subTest(args=args):
                r = self.assert_rule_refused(args, bad_arg, keys=keys, expect=expect)
                self.assertEqual([r["rules"][k] for k in ("cardusd", "issueusd", "blockrun", "push",
                                                          "teststeponly", "testskip", "teststep")],
                                 [7, 25, 3, False, False, False, "on"])

    def test_unknown_nested_rule_keys_preserved_with_defaults_and_top_level_unknowns(self):
        """Bug caught: a newer engine's unknown nested rule keys or top-level unknown keys were refused on read,
        dropped when a control action saved the record, failed to merge with existing defaults, or allowed invalid
        known fields or rules beside them to pass validation."""
        self.put({"later": {"cli": "codex"}, "rules": {"later": "on", "futureLimit": 42}})
        before = self.file()
        r = self.rec("resume")
        self.assertEqual(self.file(), before)
        self.assertEqual((r["later"], r["rules"]["later"], r["rules"]["futureLimit"]), ({"cli": "codex"}, "on", 42))
        self.assertEqual([r["cap"], r["rules"]["cardusd"], r["rules"]["issueusd"], r["rules"]["blockrun"],
                          r["rules"]["docsweeps"], r["rules"]["split"], r["rules"]["push"]],
                         [6, 10, 25, 3, False, "on", False])
        r = self.rec("hold", "7")
        disk = json.loads(self.file())
        self.assertEqual((r["held"], disk["later"], disk["rules"]["later"], disk["rules"]["futureLimit"]),
                         ([7], {"cli": "codex"}, "on", 42))
        r = self.rec("rules", "push=on", "split=shadow", keys=["prefix=area:"])
        disk = json.loads(self.file())
        self.assertEqual((r["rules"]["push"], r["rules"]["split"], disk["later"], disk["rules"]["later"],
                          disk["rules"]["futureLimit"]),
                         (True, "shadow", {"cli": "codex"}, "on", 42))
        r = self.assert_rule_refused(("push=maybe",), "push=maybe")
        self.assertEqual((r["later"], r["rules"]["later"], r["rules"]["futureLimit"], r["rules"]["push"]),
                         ({"cli": "codex"}, "on", 42, True))
        r = self.assert_rule_refused(("issueusd=5", "cardusd=-1"), "cardusd=-1")
        self.assertEqual((r["later"], r["rules"]["later"], r["rules"]["futureLimit"], r["rules"]["issueusd"]),
                         ({"cli": "codex"}, "on", 42, 25))
        bad_records = (
            ({"mode": "fast", "later": {"cli": "codex"}, "rules": {"later": "on"}}, "field mode"),
            ({"later": {"cli": "codex"}, "rules": {"push": "yes", "later": "on"}}, "field rules"),
            ({"later": {"cli": "codex"}, "rules": {"healbatch": "on", "later": "on"}}, "field rules"),
            ({"later": {"cli": "codex"}, "rules": {"cardusd": -1, "later": "on"}}, "its rules (cardusd, issueusd or dayusd) is not"),
            ({"later": {"cli": "codex"}, "rules": {"blockrun": 101, "later": "on"}}, "its rules (blockrun) is not"),
        )
        for obj, why in bad_records:
            with self.subTest(obj=obj):
                self.assert_stored_refused(obj, why)


class Calls(Base):
    def test_the_cli_and_the_daemon_run_it(self):
        """Bug caught: python3 -S -m pylib.control does not run the package, or the daemon does not serve the module
        control, or takes from it a path that is not its own (relative). One process start: the CLI's own."""
        env = dict(os.environ, PYTHONPATH=CONVEYOR)
        argv = [self.dir, "apply", self.path, DEFAULTS, *FACTS, f"holdlog={self.log}", "by=x", "--", "guard", "7"]
        p = subprocess.run([sys.executable, "-S", "-m", "pylib.control", *argv], env=env, capture_output=True, text=True, check=False)
        self.assertEqual((p.returncode, json.loads(p.stdout)["guard"]), (0, 7), p.stderr)
        req = types.SimpleNamespace(data=None, out=io.StringIO(), err=io.StringIO())
        with mock.patch.object(daemon, "REQ", req), mock.patch.object(sys, "stdout", req.out), mock.patch.object(sys, "stderr", req.err):
            rc = daemon.MODULES["control"].run(self.dir, argv[1:-1] + ["8"])
            self.assertEqual((rc, json.loads(req.out.getvalue())["guard"]), (0, 8), req.err.getvalue())
            with self.assertRaises(SystemExit) as e:
                daemon.MODULES["control"].run(self.dir, ["apply", "control.json", *argv[3:]])
        self.assertEqual(e.exception.code, 2)
        self.assertIn("not an absolute path outside /dev and /proc: control.json", req.err.getvalue())

    def test_bad_calls_are_refused_with_2(self):
        """Bug caught: a call with no action, an action it does not make, a key it does not take, a key twice or a
        needed key left out ran, or wrote the record."""
        base = ["pylib.control", self.dir, "apply", self.path, DEFAULTS]
        tail = [f"holdlog={self.log}", "by=x"]
        for argv in (base + FACTS + tail + ["--"], base + FACTS + tail + ["--", "lanes", "[]"], base + FACTS + tail + ["x=1", "--", "pause"],
                     base + FACTS + tail + ["by=y", "--", "pause"], base + FACTS + ["--", "pause"], base + FACTS[1:] + tail + ["--", "pause"],
                     base + FACTS + tail + ["open=[1.5]", "--", "pause"],
                     # open's card ids are only those of cards with no GitHub issue: an issue's card id is refused.
                     base + FACTS + tail + ['open=["c20261101T000001-cb-5"]', "--", "pause"]):
            with self.subTest(argv=argv[5:]), mock.patch.object(sys, "stderr", io.StringIO()):
                self.assertEqual(control.main(argv), 2)
        self.assertFalse(os.path.exists(self.path))


# The engine's own control(), sourced with the engine's facts (lib/control.sh, lib/paths.sh's CAP0 and records.sh's
# PYMOD read from their files), its GitHub reads and side effects stubbed. ENGINE's args: <conveyor> <state folder>.
ENGINE = r'''
R=$1 S=$2
HERE=$R CODE=$R STATE=$S/cards.jsonl CONTROL=$S/control.json HOLDLOG=$S/holds-dropped.jsonl
eval "$(sed -n "/^PYMOD='/,/^import runpy/p" "$R/lib/records.sh")"
eval "$(grep '^CAP0=' "$R/lib/paths.sh")"
. "$R/lib/control.sh" || exit 99
names() { :; }; openissues() { echo '[]'; }; endedrecs() { :; }; turncards() { :; }; packget() { printf -v "$2" %s 'area:'; }
movedlocked() { :; }; blockclear() { :; }; signinback() { :; }; splitunnote() { :; }; askother() { :; }; askunnote() { :; }; wakeloop() { echo "$a" >> "$S/woke"; }
nowrefuse() { echo '[6,7]'; }; relsums() { echo '{"5":"'"$(printf 'a%.0s' {1..64})"'"}'; }; stdb() { [ "$1" = sync ]; }
'''
# Each line of the actions file is run, and prints the line, its exit, then its stdout, control.json and the log of
# dropped holds, each as a JSON text.
HARNESS = ENGINE + r'''
CODE=$S
while IFS= read -r l; do
  # A line's leading NAME=value words are its environment; the rest, shell-quoted, control()'s arguments.
  ( export CONVEYOR_NOW=1767225600; eval "set -- $l"; while [[ ${1:-} =~ ^[A-Z_]+= ]]; do export "$1"; shift; done
    control "$@" ) > "$S/out" 2> "$S/err"; rc=$?
  h=null; [ ! -e "$S/holds-dropped.jsonl" ] || h=$(jq -Rsc . < "$S/holds-dropped.jsonl")
  printf '%s\t%s\t%s\t%s\t%s\n' "$l" "$rc" "$(jq -Rsc . < "$S/out")" "$(jq -Rsc . < "$S/control.json")" "$h"
done < "$S/actions"
'''
# `control pause` as commands/control.sh runs it (ctllocked control pause), which says on the fd <arg 3> whether it
# took the control record's lock at once (got) or must wait for it (wait), before it waits: the test's event barrier.
PAUSE = ENGINE + r'''
B=$3
flock() { if command flock -n "$@"; then echo got >&"$B"; else echo wait >&"$B"; command flock "$@"; fi; }
export CONVEYOR_NOW=1767225600
ctllocked control pause
'''


def sha(rc, out, ctl, holds):
    """Hash the exit, stdout, filtered control record and log of dropped holds as compact JSON."""
    return hashlib.sha256(json.dumps([rc, out, ctl, holds], separators=(",", ":")).encode("utf-8")).hexdigest()[:16]


class Parity(Base):
    def run_actions(self, actions):
        """Run control() in Bash. An extra default must leave every action's hash unchanged."""
        with open(DEFAULTS, encoding="utf-8") as f:
            config = core.load(f.read())
        defaults = config["rules"]
        defaults["parityExtra"] = True
        os.mkdir(os.path.join(self.dir, "lib"))
        os.symlink(os.path.join(CONVEYOR, "pylib"), os.path.join(self.dir, "pylib"))
        with open(os.path.join(self.dir, "lib", "control-defaults.json"), "w", encoding="utf-8") as f:
            f.write(core.dump(config))
        with open(os.path.join(self.dir, "actions"), "w", encoding="utf-8") as f:
            f.write("\n".join(x for x, _ in actions) + "\n")
        p = subprocess.run(["bash", "-c", HARNESS, "harness", CONVEYOR, self.dir], env=self.bashenv(), capture_output=True, text=True, check=False)
        self.assertEqual(p.returncode, 0, p.stderr)
        written = set()
        got = []
        since = None
        for x in p.stdout.splitlines():
            line, rc, out, ctl, holds = x.split("\t")
            raw = json.loads(ctl)
            record = core.load(raw)
            self.assertEqual(raw, core.dump(record) + "\n", line)
            rules = record["rules"]
            self.assertEqual(defaults.keys() - rules.keys(), set(), line)
            if rc == "0" and line.startswith("rules "):
                for arg in line.split()[1:]:
                    written.add("never" if arg.startswith("area:") else arg.partition("=")[0])
            for key in defaults.keys() - written:
                if core.dump(rules[key]) == core.dump(defaults[key]):
                    del rules[key]
            # The old jq record had no request clock. Check it separately on every write.
            if line == "now 7":
                since = {"7": "2026-01-01T00:00:00Z"}
            self.assertEqual(record.pop("nowSince", None), since, line)
            self.assertEqual(record.pop("pushTestsOn", None), "local", line)
            got.append((line, rc, sha(rc, json.loads(out), core.dump(record), json.loads(holds))))
        return got

    def test_each_core_action_is_byte_for_byte_the_jq(self):
        """Bug caught: pylib.control's hold, release, now, order, unpin, cap, guard, mode or rules change, or its
        refusal, differs from the pinned sequence. Each action starts with the record the last one left."""
        self.put(RECORD)
        actions = [("hold 8 4 5", "2a2761a07046d63c"), ("release 5 3", "9fffeb20e15ab891"),
                   ("CONVEYOR_RELEASEBY=retry release 4", "d5bcf384529e7588"), ("CONVEYOR_UNLABELED=1 release 9", "e1d1e481fd9e2e43"),
                   ("now 7", "9293d34b79f9baa3"), ("order 9 c20260101T000000-p-9 9", "1fb9a015ad210e66"),
                   ("order --was '[\"9\",\"c20260101T000000-p-9\"]' 4", "0a1c2963bb2720d5"), ("unpin 4 8", "8455d577df2b3261"),
                   ("cap 2 keep", "3100a2c06643c3d3"), ("cap 2", "394bb43ba7404d43"), ("cap off", "573a33003dbd6d57"),
                   ("guard 40", "5293dd3f2661c9d3"), ("guard off", "74a4ed950243a1fa"), ("pause", "ff602f9acb7b2aaa"),
                   ("stop", "891b0e72b29b3d39"), ("resume", "0ae894b99919a0cb"),
                   ("rules area:old=on area:new=off healsdays=7 cardusd=off pushbatchwhen=02:30", "31da52b25ea59f8a"),
                   ("rules pick=on teststeponly=on", "ebd8138a537f784b"), ("rules teststeponly=on testskip=on", "8d5ca5d160616aa0"),
                   ("rules teststep=solo", "8d5ca5d160616aa0"), ("rules teststeponly=off", "1bd63b35eba8392c"),
                   ("CTLSYNC=1 hold 6", "66c473c4c8451cbc"), ("order --was '[\"1\"]' 4", "ab05a6114cabbc12"), ("cap 0", "ab05a6114cabbc12"),
                   ("hold 0", "ab05a6114cabbc12"), ("rules P4=on", "ab05a6114cabbc12"), ("order x", "ab05a6114cabbc12")]
        # The refusals (exit 2).
        refused = {"cap 2 keep", "rules teststeponly=on testskip=on", "rules teststep=solo", "order --was '[\"1\"]' 4",
                   "cap 0", "hold 0", "rules P4=on", "order x"}
        got = self.run_actions(actions)
        self.assertEqual([x[0] for x in got], [x for x, _ in actions], "the harness did not run each action")
        for (line, rc, h), (_, want) in zip(got, actions):
            with self.subTest(action=line):
                self.assertEqual((rc, h), ("2" if line in refused else "0", want))

    def test_numbers_jq_keeps_as_written_are_byte_for_byte_the_jq(self):
        """Bug caught: pylib.control refused, or wrote back otherwise than jq, a record of numbers with a fraction
        (a guard of 50.0 that `control preset` saves), an exponent or -0, or held, ordered, released or counted
        such a number otherwise than lib/control.sh's control() did with its own jq (5.0 and 5 are one issue;
        nowAsked 2.0 + 1 is 3)."""
        self.put('{"guard": 50.0, "cap": 6.0, "held": [5.0, 3], "order": [5.0], "nowAsked": 2.0, "startSeen": [-0],'
                 ' "newer": {"n": [5e1, 100e-2, 0.1]}}')
        actions = [("pause", "36a6d92b5c16e973"), ("hold 5 4", "5d357364e4de62a6"), ("order --was '[\"5.0\"]' 5 9", "31a703e54c2b8cfc"),
                   ("release 5", "46b5c45c9ec31975"), ("now 7", "8cc5d57fbaf9c751")]
        self.assertEqual(self.run_actions(actions), [(x, "0", h) for x, h in actions])
        self.assertIn(b'"cap":6.0,"guard":50.0,"guard5h":null,"codexGuard":null,"codexGuard5h":null,"held":[3,4],"order":[5,9],"now":[7]', self.file())


if __name__ == "__main__":
    unittest.main()

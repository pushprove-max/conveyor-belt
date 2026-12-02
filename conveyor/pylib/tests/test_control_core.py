# SPDX-License-Identifier: Apache-2.0
"""pylib.control (pylib/control/), the control record's core actions in Python: its read, check and write of
control.json, its actions, its daemon call, and its parity with lib/control.sh's control() under CONVEYOR_PY_VERIFY.
Run by conveyor/unit/unit.sh when a module named below changes (PYTHONPATH=conveyor python3 -S -m unittest), or from
the repository's root: python3 -S -m unittest conveyor/pylib/tests/test_control_core.py."""
# unit: conveyor/pylib/control/__init__.py
# unit: conveyor/pylib/control/__main__.py
# unit: conveyor/pylib/control/core.py
# unit: conveyor/pylib/control/checks.py
# unit: conveyor/pylib/control/rules.py
# unit: conveyor/lib/control.sh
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
         "cardidre=^c[0-9]{8}T[0-9]{6}-[A-Za-z0-9._-]+-[0-9]+$", "serena=build|fix|testfix|review|judge"]
# A record of each kind of key the core actions change, an unknown key with text jq escapes (DEL, a control
# character) and text it does not (an accent), and a lane past a lower cap.
RECORD = {"held": [3, 5, 8], "order": [5, "c20260101T000000-p-9"], "released": {"8": "2026-01-01T00:00:00Z", "5": "x"},
          "lanes": [["issue"], [], ["test", "red"]], "now": [6], "nowAsked": 2, "nowAt": {"6": 2},
          "rules": {"never": ["area:old"], "P2": False}, "pickBack": {"at": "2026-01-01T00:00:00Z", "reason": "r"},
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

    def act(self, *args, keys=()):
        """pylib.control's main() on args, in-process: (exit, stdout, stderr)."""
        out, err = io.StringIO(), io.StringIO()
        argv = ["pylib.control", self.dir, "apply", self.path, DEFAULTS, *FACTS, f"holdlog={self.log}", "by=control x",
                "clock=1767225600", *keys, "--", *args]
        with mock.patch.object(sys, "stdout", out), mock.patch.object(sys, "stderr", err):
            rc = control.main(argv)
        return rc, out.getvalue(), err.getvalue()

    def rec(self, *args, keys=()):
        rc, out, err = self.act(*args, keys=keys)
        self.assertEqual(rc, 0, f"control {' '.join(args)} {keys}: {err}")
        return json.loads(out)


class Read(Base):
    def test_no_file_and_an_empty_one_read_as_the_defaults_and_stay_unwritten(self):
        """Bug caught: a record with no file, or an empty one, read as something other than the defaults, or a read
        that changed nothing wrote the file (ctlput() writes only a change)."""
        with open(DEFAULTS, encoding="utf-8") as f:
            want = json.load(f)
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

    def test_takes_the_shapes_ctlcheck_takes_at_their_edges(self):
        """Bug caught: the reader refused a record lib/control.sh reads, at an edge of a range or a time jq's
        fromdate takes (a 61st second, February 31st)."""
        self.put({"guard": 100, "cap": 1, "testsFrom": "2026-02-31T23:59:61Z", "lanes": [], "nowAt": None,
                  "suiteMachine": {"kind": "ssh", "target": "u@h", "dir": "~"}, "rules": {"pushbatchwhen": "23:59"}})
        self.assertEqual(self.rec("guard", "off")["guard"], None)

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
        r = self.rec("now", "7", keys=["sums={}", "open=[7,9]"])
        self.assertEqual([r[k] for k in ("now", "nowAsked", "nowAt")], [[7], 3, {"7": 3}])
        for args, keys in ((("now", "7", "8"), ["sums={}", "open=[]"]), (("now", "7"), ["sums={}"]), (("release", "7"), [])):
            with self.subTest(args=args, keys=keys):
                self.assertEqual(self.act(*args, keys=keys)[0], 2)

    def test_dropped_holds_are_logged_with_who_dropped_them(self):
        """Bug caught: a hold the write drops (one of the file's own held list) has no line in the hold log, or one
        that does not name who dropped it and when."""
        self.rec("release", "3", "5", keys=["releaseby=retry"])
        with open(self.log, encoding="utf-8") as f:
            self.assertEqual(f.read(), '{"at":"2026-01-01T00:00:00Z","issue":3,"by":"control x"}\n'
                             '{"at":"2026-01-01T00:00:00Z","issue":5,"by":"control x"}\n')

    def test_order_unpin_cap_guard_and_mode(self):
        """Bug caught: an order (each pin once, card ids kept as text), its --was check, an unpin, a cap (the lanes
        past it dropped; keep refused when one has kinds), a guard or a mode change differs from control()'s."""
        self.assertEqual(self.rec("order", "9", "c20260101T000000-p-9", "9")["order"], [9, "c20260101T000000-p-9"])
        self.assertEqual(self.rec("order", "--was", '["9","c20260101T000000-p-9"]', "4")["order"], [4])
        for args in (("order", "--was", '["9"]', "4"), ("order", "--was", "[9]", "4"), ("order", "x"), ("order",), ("unpin", "c1\n")):
            with self.subTest(args=args):
                self.assertEqual(self.act(*args)[0], 2)
        self.assertEqual(self.rec("unpin", "4", "8")["order"], [])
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

    def test_rules(self):
        """Bug caught: a rule set otherwise than control() sets it (an area rule in never, a number, a dollar limit
        off as 0, the Serena roles sorted, pick= clearing pickBack), a rule it does not take changed the record, or
        a pair of test rules that cannot hold together was saved."""
        r = self.rec("rules", "area:old=on", "area:new=off", "healsdays=7", "cardusd=off", "pushbatchwhen=02:30",
                     "serena=review,build,review", "P2=on", "pick=shadow", keys=["prefix=area:"])
        self.assertEqual([r["rules"][k] for k in ("never", "healsdays", "cardusd", "pushbatchwhen", "serena", "P2", "pick")],
                         [["area:new"], 7, 0, "02:30", ["build", "review"], True, "shadow"])
        self.assertIsNone(r["pickBack"])
        for args in (("P4=off",), ("healsdays=3651",), ("serena=all",), ("area:x y=on",)):
            with self.subTest(args=args):
                self.assertEqual(self.act("rules", *args, keys=["prefix=area:"])[0], 2)
        self.assertEqual(self.act("rules", "P1=on")[0], 2, "rules with no prefix= key")
        self.rec("rules", "teststeponly=on", keys=["prefix=area:"])
        rc, _, err = self.act("rules", "testskip=on", keys=["prefix=area:"])
        self.assertEqual(rc, 2)
        self.assertIn("control rules: testskip=on with teststeponly=on is refused", err)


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
# PYMOD read from their files), its GitHub reads and side effects stubbed: each line of the actions file is run under
# CONVEYOR_PY_VERIFY=1, which makes the action both ways and refuses any difference in exit, stdout or control.json.
HARNESS = r'''
R=$1 S=$2
HERE=$R CODE=$R STATE=$S/cards.jsonl CONTROL=$S/control.json HOLDLOG=$S/holds-dropped.jsonl
eval "$(sed -n "/^PYMOD='/,/^import runpy/p" "$R/lib/records.sh")"
eval "$(grep '^CAP0=' "$R/lib/paths.sh")"
. "$R/lib/control.sh" || exit 99
names() { :; }; openissues() { echo '[]'; }; endedrecs() { :; }; turncards() { :; }; packget() { printf -v "$2" %s 'area:'; }
movedlocked() { :; }; blockclear() { :; }; signinback() { :; }; splitunnote() { :; }; wakeloop() { echo "$a" >> "$S/woke"; }
nowrefuse() { echo '[6,7]'; }; relsums() { echo '{"5":"'"$(printf 'a%.0s' {1..64})"'"}'; }; stdb() { [ "$1" = sync ]; }
# pylib.control's python3, which a case can make read its own clock in another second than jq's (S/pyclock: the
# seconds an empty clock= takes) or print one more last newline (S/pynl): the differences verify must find or prevent.
python3() { local x=() y
  for y; do [[ $y != clock= || ! -e $S/pyclock ]] || y=clock=$(< "$S/pyclock"); x+=("$y"); done
  command python3 "${x[@]}"; y=$?; [ ! -e "$S/pynl" ] || echo; return "$y"; }
while IFS= read -r l; do
  # A line's leading NAME=value words are its environment (CONVEYOR_NOW= for none); the rest, shell-quoted,
  # control()'s arguments.
  ( export CONVEYOR_PY_VERIFY=1 CONVEYOR_NOW=1767225600; eval "set -- $l"; while [[ ${1:-} =~ ^[A-Z_]+= ]]; do export "$1"; shift; done
    control "$@" ) > /dev/null 2> "$S/err"; rc=$?
  printf '%s\t%s\t%s\n' "$l" "$rc" "$(grep -m1 CONVEYOR_PY_VERIFY "$S/err")"
done < "$S/actions"
'''


class Parity(Base):
    def verify(self, actions):
        """control() of each line of actions under CONVEYOR_PY_VERIFY=1: [(line, exit, verify's complaint)]. One bash
        for all the lines: the parity is with lib/control.sh's own control(), which only a bash runs."""
        with open(os.path.join(self.dir, "actions"), "w", encoding="utf-8") as f:
            f.write("\n".join(actions) + "\n")
        env = dict(os.environ, PATH=os.environ.get("PATH", ""), HOME=self.dir)
        for k in ("CONVEYOR_RELEASEBY", "CONVEYOR_UNLABELED", "CTLSYNC", "CONVEYOR_SETUP_KEYS", "CONVEYOR_STDB_SOCK"):
            env.pop(k, None)
        p = subprocess.run(["bash", "-c", HARNESS, "harness", CONVEYOR, self.dir], env=env, capture_output=True, text=True, check=False)
        self.assertEqual(p.returncode, 0, p.stderr)
        return [tuple(x.split("\t")) for x in p.stdout.splitlines()]

    def test_each_core_action_is_byte_for_byte_lib_control_sh(self):
        """Bug caught: pylib.control's hold, release, now, order, unpin, cap, guard, mode or rules change, or its
        refusal, differs from lib/control.sh's control() in its exit, the record it prints or control.json's bytes."""
        self.put(RECORD)
        # The refusals (exit 2), each on the record the actions before it left.
        refused = {"cap 2 keep", "rules teststeponly=on testskip=on", "rules teststep=solo", "order --was '[\"1\"]' 4",
                   "cap 0", "hold 0", "rules P4=on", "order x"}
        actions = ["hold 8 4 5", "release 5 3", "CONVEYOR_RELEASEBY=retry release 4", "CONVEYOR_UNLABELED=1 release 9",
                   "now 7", "order 9 c20260101T000000-p-9 9", "order --was '[\"9\",\"c20260101T000000-p-9\"]' 4",
                   "unpin 4 8", "cap 2 keep", "cap 2", "cap off", "guard 40", "guard off", "pause", "stop", "resume",
                   "rules area:old=on area:new=off healsdays=7 cardusd=off pushbatchwhen=02:30 serena=review,build",
                   "rules pick=shadow teststeponly=on", "rules teststeponly=on testskip=on", "rules teststep=solo",
                   "rules teststeponly=off", "CTLSYNC=1 hold 6", "order --was '[\"1\"]' 4", "cap 0", "hold 0",
                   "rules P4=on", "order x"]
        got = self.verify(actions)
        self.assertEqual([x[0] for x in got], actions, "the harness did not run each action")
        for line, rc, complaint in got:
            with self.subTest(action=line):
                self.assertEqual((rc, complaint), ("2" if line in refused else "0", ""))

    def test_numbers_jq_keeps_as_written_are_byte_for_byte_lib_control_sh(self):
        """Bug caught: pylib.control refused, or wrote back otherwise than jq, a record of numbers with a fraction
        (a guard of 50.0 that `control preset` saves), an exponent or -0, or held, ordered, released or counted
        such a number otherwise than lib/control.sh's control() (5.0 and 5 are one issue; nowAsked 2.0 + 1 is 3)."""
        self.put('{"guard": 50.0, "cap": 6.0, "held": [5.0, 3], "order": [5.0], "nowAsked": 2.0, "startSeen": [-0],'
                 ' "newer": {"n": [5e1, 100e-2, 0.1]}}')
        actions = ["pause", "hold 5 4", "order --was '[\"5.0\"]' 5 9", "release 5", "now 7"]
        self.assertEqual(self.verify(actions), [(x, "0", "") for x in actions])

    def test_verify_dates_both_on_one_clock(self):
        """Bug caught: with no CONVEYOR_NOW, verify let pylib.control and jq each read their own clock, so a release
        made across a second boundary was reported as a difference (exit 1) after jq's write. Here Python's clock
        reads another second (S/pyclock) whenever it is given none."""
        self.put({"held": [5]})
        with open(os.path.join(self.dir, "pyclock"), "w", encoding="utf-8") as f:
            f.write("0")
        self.assertEqual(self.verify(["CONVEYOR_NOW= release 5"]), [("CONVEYOR_NOW= release 5", "0", "")])

    def test_verify_says_when_the_two_differ_and_ends_the_action(self):
        """Bug caught: CONVEYOR_PY_VERIFY let a difference pass, or, once jq's release was written, skipped the
        loop's wake. A guard of 50.0000000000000001, which control.sh reads and pylib.control refuses, differs in
        exit: verify says so and exits 1, and the release still wakes the loop."""
        self.put('{"guard": 50.0000000000000001, "held": [5]}')
        (_, rc, complaint), = self.verify(["release 5"])
        self.assertEqual(rc, "1")
        self.assertIn("pylib.control's control release is not lib/control.sh's: exit 1, not 0", complaint)
        self.assertNotIn(b'"held":[5]', self.file(), "jq's release was not written")
        with open(os.path.join(self.dir, "woke"), encoding="utf-8") as f:
            self.assertEqual(f.read(), "release\n", "the release that verify found different did not wake the loop")

    def test_verify_compares_a_last_newline(self):
        """Bug caught: verify compared what the two print with their last newlines cut (a command substitution),
        so an extra newline from pylib.control (S/pynl) passed."""
        self.put({"held": [5]})
        open(os.path.join(self.dir, "pynl"), "w", encoding="utf-8").close()
        (_, rc, complaint), = self.verify(["guard 40"])
        self.assertEqual(rc, "1")
        self.assertIn("pylib.control's control guard is not lib/control.sh's: it printed", complaint)


if __name__ == "__main__":
    unittest.main()

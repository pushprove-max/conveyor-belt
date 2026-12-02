# SPDX-License-Identifier: Apache-2.0
"""pylib.control's preset actions (pylib/control/presets.py): list, show, diff, apply, putback and undo, as
lib/preset.sh makes them. Their parity with lib/preset.sh under CONVEYOR_PY_VERIFY is in test_control_seats.py (one
bash for all the helpers). Run by conveyor/unit/unit.sh when a module named below changes, or from the repository's
root: python3 -S -m unittest conveyor/pylib/tests/test_control_presets.py."""
# unit: conveyor/pylib/control/__init__.py
# unit: conveyor/pylib/control/presets.py
# unit: conveyor/pylib/control/jq.py
import importlib
import io
import json
import os
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
control = importlib.import_module("pylib.control")

DEFAULTS = os.path.join(CONVEYOR, "lib", "control-defaults.json")
PRESETS0 = os.path.join(CONVEYOR, "lib", "presets.json")
# PRESETTOP and PRESETRULES as lib/preset.sh gives them (a part of each is enough for these cases).
TOP = ["cap", "guard", "model", "reviewer", "judge", "tests", "start", "judgeAlways"]
RULES = ["P1", "push", "teststep", "teststeponly", "testskip"]
EFFORTS = {"claude": ["low", "high"], "codex": ["low"], "opencode": ["low"], "antigravity": ["high"]}


class Preset(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()
        self.addCleanup(subprocess.run, ["rm", "-rf", self.dir], check=False)
        self.path = os.path.join(self.dir, "control.json")
        self.mine = os.path.join(self.dir, "presets.json")

    def put(self, v, path):
        with open(path, "w", encoding="utf-8") as f:
            f.write(v if isinstance(v, str) else json.dumps(v))

    def run_(self, *args, top=None):
        """pylib.control's preset <args>, in-process: (exit, stdout, stderr)."""
        keys = ["nowmax=3", "lanesmax=100", 'lanekinds=["issue"]', "cardidre=^c[0-9]+$", f"holdlog={self.dir}/holds",
                "clock=1767225600", f"presets0={PRESETS0}", f"presets={self.mine}", f"presettop={json.dumps(TOP)}",
                f"presetrules={json.dumps(RULES)}", f"efforts={json.dumps(EFFORTS)}", "clinames=claude codex opencode antigravity",
                "missing=opencode", *([f"top={top}"] if top is not None else [])]
        out, err = io.StringIO(), io.StringIO()
        with mock.patch.object(sys, "stdout", out), mock.patch.object(sys, "stderr", err):
            rc = control.main(["pylib.control", self.dir, "preset", self.path, DEFAULTS, *keys, "--", *args])
        return rc, out.getvalue(), err.getvalue()

    def record(self):
        with open(self.path, encoding="utf-8") as f:
            return json.load(f)

    def test_the_list_checks_your_presets_and_says_what_it_skips(self):
        """Bug caught: presetlist()'s port listed a preset of yours that is not whole, kept a rule this version has
        not or a value the record's checks refuse, dropped what a preset never holds silently, or did not list the
        built-ins first; with no file of yours, it did not say so."""
        rc, out, _ = self.run_("list")
        self.assertEqual((rc, json.loads(out)["presets"][0]["builtin"]), (0, True))
        self.assertIn("there is no such file yet", json.loads(out)["unread"])
        self.put({"conveyorPreset": 1, "presets": [{"id": "Bad"}, {"id": "mine", "name": "Mine", "version": 1, "versions": [{}],
                  "set": {"cap": 500, "guard": 50, "held": [1], "zzz": 1, "judgeAlways": ["a", "a"],
                          "model": {"cli": "codex", "model": "gpt-x", "effort": "high"}, "rules": {"push": False}}}]}, self.mine)
        ls = json.loads(self.run_("list")[1])
        mine = ls["presets"][-1]
        self.assertEqual((mine["id"], mine["set"], "versions" in mine), ("mine", {"guard": 50, "rules": {"push": False}}, False))
        self.assertEqual([(x["id"], x["key"]) for x in ls["skipped"]],
                         [("Bad", None), ("mine", "cap"), ("mine", "held"), ("mine", "zzz"), ("mine", "judgeAlways"), ("mine", "model")])
        self.assertEqual(self.run_("show", "nope")[0], 1)

    def test_apply_writes_the_set_but_what_it_keeps_and_undo_puts_it_back(self):
        """Bug caught: preset apply's port wrote a seat whose CLI is not installed, teststep solo with teststeponly
        on, a rule named after --skip, or no record of what it changed; undo did not put each rule and the preset
        in force before back."""
        self.put({"conveyorPreset": 1, "presets": [{"id": "mine", "name": "Mine", "version": 2, "set": {
            "cap": 3, "guard": 40, "judge": {"cli": "opencode", "model": "p/m"}, "rules": {"teststep": "solo", "P1": False}}}]}, self.mine)
        self.put({"rules": {"teststeponly": True}}, self.path)
        with open(DEFAULTS, encoding="utf-8") as f:
            d = json.load(f)
        rc, out, err = self.run_("apply", "mine", "--skip", "guard")
        self.assertEqual(rc, 0, err)
        c = self.record()
        self.assertEqual((c["cap"], c["guard"], c["judge"], c["rules"]["teststep"], c["rules"]["P1"]),
                         (3, d["guard"], d["judge"], d["rules"]["teststep"], False))
        self.assertEqual((c["preset"]["id"], c["preset"]["at"], c["preset"]["set"]), ("mine", "2026-01-01T00:00:00Z", {"cap": 3, "rules": {"P1": False}}))
        self.assertEqual(json.loads(out), c)
        rc, _, err = self.run_("undo", "--at", "2026-01-01T00:00:00Z")
        self.assertEqual(rc, 0, err)
        c = self.record()
        self.assertEqual((c["cap"], c["rules"]["P1"], c["rules"]["teststeponly"], c["preset"]), (d["cap"], d["rules"]["P1"], True, None))
        self.assertEqual(self.run_("apply", "mine", "--version", "1")[0], 2)

    def test_a_span_of_new_issues_needs_the_newest_issue_first(self):
        """Bug caught: an apply that opens a New issues span wrote it with no newest issue's number (exit 3 asks the
        shell for it, presetnewest()), or did not open the span at that number once given."""
        self.put({"conveyorPreset": 1, "presets": [{"id": "held", "name": "Held", "version": 1, "set": {"start": "held"}}]}, self.mine)
        self.assertEqual(self.run_("apply", "held")[:2], (3, ""))
        self.assertFalse(os.path.exists(self.path))
        self.assertEqual(self.run_("apply", "held", top=77)[0], 0)
        self.assertEqual((self.record()["start"], self.record()["startHeld"]), ("held", [{"from": 77, "to": None}]))

    def test_putback_writes_only_the_rules_named_of_the_set_in_force(self):
        """Bug caught: preset putback's port put back a rule not named, or one with no preset in force."""
        self.assertEqual(self.run_("putback")[0], 1)
        self.put({"cap": 9, "rules": {"push": True}, "preset": {"id": "x", "version": 1, "at": "t", "set": {"cap": 3, "rules": {"push": False}}, "was": None}},
                 self.path)
        self.assertEqual(self.run_("putback", "push")[0], 0)
        self.assertEqual((self.record()["cap"], self.record()["rules"]["push"]), (9, False))


if __name__ == "__main__":
    unittest.main()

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
TOP = ["cap", "lanes", "guard", "model", "reviewer", "judge", "tests", "fix", "start", "startCollaborator", "judgeAlways", "suiteMachine"]
TAG = "conveyor-suite-here"  # this project's devbox tag (suitetag=)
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

    def run_(self, *args, top=None, collab=None, boxes=None, member=False, rules=RULES):
        """pylib.control's preset <args>, in-process: (exit, stdout, stderr)."""
        keys = ["cap0=6", "nowmax=3", "lanesmax=100", 'lanekinds=["issue"]', "cardidre=^c[0-9]+$", f"holdlog={self.dir}/holds",
                "clock=1767225600", f"presets0={PRESETS0}", f"presets={self.mine}", f"presettop={json.dumps(TOP)}",
                f"presetrules={json.dumps(rules)}", f"efforts={json.dumps(EFFORTS)}", "clinames=claude codex opencode antigravity",
                "missing=opencode", f"host={self.dir}/host.json", f"suitetag={TAG}", *([f"top={top}"] if top is not None else []),
                *([f"collab={json.dumps(collab)}"] if collab is not None else []), *([f"boxes={json.dumps(boxes)}"] if boxes is not None else []),
                *(["member=1"] if member else [])]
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
        built-ins first; with no file of yours yet, it said the file cannot be read (the Board showed the host path as
        an error), where no file is only no preset of yours."""
        rc, out, _ = self.run_("list")
        self.assertEqual((rc, json.loads(out)["presets"][0]["builtin"]), (0, True))
        self.assertIsNone(json.loads(out)["unread"])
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

    def test_factory_default_puts_back_the_batch_size(self):
        """Bug caught (self-heals list): the built-in Factory default had no batchsize, so after `control rules
        batchsize=5` its apply left 5 in force, where the preset sets Batch card size to the value control-defaults.json gives it."""
        with open(DEFAULTS, encoding="utf-8") as f:
            d = json.load(f)
        self.put({"rules": {"batchsize": 5}}, self.path)
        # top=: Factory default holds new issues (start held), which opens a span at the newest issue. The skips: its
        # lanes name kinds that this case's lanekinds= leaves out, and its review rules need the pack's (no reviews= here).
        rc, _, err = self.run_("apply", "factory-default", "--skip", "lanes", "--skip", "reviewsmin", "--skip", "reviewsmax",
                               rules=[*RULES, "batchsize"], top=7)
        self.assertEqual(rc, 0, err)
        self.assertEqual(self.record()["rules"]["batchsize"], d["rules"]["batchsize"])

    def test_a_span_of_new_issues_needs_the_newest_issue_first(self):
        """Bug caught: an apply that opens a New issues span wrote it with no newest issue's number (exit 3 asks the
        shell for it, presetnewest()), or did not open the span at that number once given."""
        self.put({"conveyorPreset": 1, "presets": [{"id": "held", "name": "Held", "version": 1, "set": {"start": "held"}}]}, self.mine)
        self.assertEqual(self.run_("apply", "held")[:2], (3, ""))
        self.assertFalse(os.path.exists(self.path))
        self.assertEqual(self.run_("apply", "held", top=77)[0], 0)
        self.assertEqual((self.record()["start"], self.record()["startHeld"]), ("held", [{"from": 77, "to": None}]))

    def test_collaborators_to_held_adds_their_open_issues_to_startseen(self):
        """Bug caught: an apply of startCollaborator held left a collaborator's issue open and queued before it with no
        startSeen entry, so the next snapshot held it (`control start collaborator held` adds it); or it asked for no
        collab= (exit 4) and wrote; or it added one opened after the filing hooks' mark."""
        self.put({"conveyorPreset": 1, "presets": [{"id": "c", "name": "C", "version": 1, "set": {"startCollaborator": "held"}}]}, self.mine)
        self.put({"startCollaborator": "queue", "startSeen": [2], "filing": 8}, self.path)
        self.assertEqual(self.run_("apply", "c")[:2], (4, ""))
        self.assertEqual(self.record().get("startCollaborator"), "queue")
        self.assertEqual(self.run_("apply", "c", collab=[8, 9])[0], 0)
        self.assertEqual((self.record()["startCollaborator"], self.record()["startSeen"]), ("held", [2, 8]))

    def test_lanes_past_the_cap_after_the_apply_are_refused(self):
        """Bug caught: apply checked the preset's cap though --skip cap left the project's lower one, or a null cap
        as no cap at all (CAP0, cap0=, is the cap then), and wrote more lanes than the cap; or it wrote a cap under the
        project's lanes when the preset's lanes are the project's own (its diff writes only the cap then)."""
        self.put({"conveyorPreset": 1, "presets": [{"id": "w", "name": "W", "version": 1, "set": {"cap": 3, "lanes": [[], [], []]}},
                                                    {"id": "s", "name": "S", "version": 1, "set": {"lanes": [[]] * 7}},
                                                    {"id": "n", "name": "N", "version": 1, "set": {"cap": 2, "lanes": [[], [], []]}}]}, self.mine)
        self.put({"cap": 2}, self.path)
        rc, _, err = self.run_("apply", "w", "--skip", "cap")
        self.assertEqual((rc, self.record()), (2, {"cap": 2}))
        self.assertIn("the record would have 3 lanes, more than its cap of 2", err)
        self.put({"cap": None}, self.path)
        rc, _, err = self.run_("apply", "s")
        self.assertEqual((rc, self.record()), (2, {"cap": None}))
        self.assertIn("the record would have 7 lanes, more than its cap of 6", err)
        self.put({"cap": 3, "lanes": [[], [], []]}, self.path)
        rc, _, err = self.run_("apply", "n")
        self.assertEqual((rc, self.record()), (2, {"cap": 3, "lanes": [[], [], []]}))
        self.assertIn("the record would have 3 lanes, more than its cap of 2", err)

    def test_a_suite_machine_is_applied_as_this_projects_and_only_by_an_admin(self):
        """Bug caught: apply set another project's devbox tag or a setupAt that is not this box's, a named box the
        account does not have (or wrote one with no boxes=, exit 5 asks the shell for them, presetboxes()); or a Board
        member's apply or Undo (member=) changed where the release suite runs."""
        box = {"kind": "devbox", "size": "4x8", "tag": "conveyor-suite-other", "idleStop": "15m"}
        self.put({"conveyorPreset": 1, "presets": [
            {"id": "b", "name": "B", "version": 1, "set": {"suiteMachine": {**box, "box": "hand-made", "setupAt": "2020-01-01T00:00:00Z"}}},
            {"id": "t", "name": "T", "version": 1, "set": {"suiteMachine": box}}]}, self.mine)
        mine = {**box, "tag": TAG, "setupAt": "2026-11-30T10:00:00Z"}
        self.put({"suiteMachine": mine}, self.path)
        # The tagged box of the same size is this project's own: its setupAt stays, so nothing changes.
        self.assertEqual(json.loads(self.run_("diff", "t")[1])["changes"], [])
        self.assertEqual(self.run_("apply", "b")[:2], (5, ""))
        self.assertEqual(json.loads(self.run_("diff", "b", boxes=["other"])[1])["changes"][0]["kept"], "kept: the account has no devbox of that name")
        self.assertEqual(json.loads(self.run_("diff", "b", member=True)[1])["changes"][0]["kept"], "kept: only an admin changes where the release suite runs")
        self.assertEqual(self.run_("apply", "b", boxes=["hand-made"])[0], 0)
        self.assertEqual(self.record()["suiteMachine"], {**box, "tag": TAG, "box": "hand-made"})
        rc, _, err = self.run_("undo", member=True)
        self.assertEqual((rc, self.record()["suiteMachine"]["box"]), (2, "hand-made"), err)

    def test_a_fix_seat_that_names_a_model_alone_is_held(self):
        """Bug caught: a preset dropped a fix seat that names a model of the pack's models.allowed and no CLI (as
        `control` writes it), so the engine's fix model was lost on save and apply."""
        self.put({"conveyorPreset": 1, "presets": [{"id": "f", "name": "F", "version": 1, "set": {"fix": {"model": "m2", "effort": "high"}}}]}, self.mine)
        self.assertEqual(self.run_("apply", "f")[0], 0)
        self.assertEqual(self.record()["fix"], {"model": "m2", "effort": "high"})

    def test_an_opencode_builder_seat_keeps_its_effort(self):
        """Bug caught: a preset whose OpenCode builder names an effort OpenCode takes was skipped ("an OpenCode builder
        takes no effort"), though the Board's preset editor offers those efforts (issue 3066)."""
        seat = {"cli": "opencode", "model": "p/m", "effort": "low"}
        self.put({"conveyorPreset": 1, "presets": [{"id": "o", "name": "O", "version": 1, "set": {"model": seat}}]}, self.mine)
        ls = json.loads(self.run_("list")[1])
        self.assertEqual((ls["presets"][-1]["set"], ls["skipped"]), ({"model": seat}, []))

    def test_putback_writes_only_the_rules_named_of_the_set_in_force(self):
        """Bug caught: preset putback's port put back a rule not named, or one with no preset in force."""
        self.assertEqual(self.run_("putback")[0], 1)
        self.put({"cap": 9, "rules": {"push": True}, "preset": {"id": "x", "version": 1, "at": "t", "set": {"cap": 3, "rules": {"push": False}}, "was": None}},
                 self.path)
        self.assertEqual(self.run_("putback", "push")[0], 0)
        self.assertEqual((self.record()["cap"], self.record()["rules"]["push"]), (9, False))


if __name__ == "__main__":
    unittest.main()

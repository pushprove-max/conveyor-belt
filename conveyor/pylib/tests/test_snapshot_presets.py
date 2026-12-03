# SPDX-License-Identifier: Apache-2.0
"""The snapshot's presets made in Python (presetlist(), pylib/snapshot/parts.py, given the preset settings as the keys
of pylib/snapshot/facts.py), against the shell snapshot's (snapshot(), lib/snapshot.sh) on the same state folder:
field by field the same JSON text. Run by conveyor/unit/unit.sh when a module named below changes, or from the
repository's root: python3 -S -m unittest conveyor/pylib/tests/test_snapshot_presets.py."""
# unit: conveyor/pylib/snapshot/facts.py
# unit: conveyor/pylib/snapshot/assemble.py
# unit: conveyor/pylib/daemon.py
# unit: conveyor/pylib/snapshot/parts.py
import contextlib
import importlib
import io
import json
import os
import sys
import tempfile
import time
import unittest
from unittest import mock

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
daemon = importlib.import_module("pylib.daemon")
facts = importlib.import_module("pylib.snapshot.facts")
jqv = importlib.import_module("pylib.snapshot.jqv")
snapfix = importlib.import_module("pylib.tests.snapfix")
enc, write, gitdo = jqv.enc, snapfix.write, snapfix.gitdo

PACK = {"owner": {"name": "Dana"}, "remote": "origin", "defaultBranch": "main", "productPaths": ["src/"], "linkFromMain": [],
        "labels": {"built": "built", "followup": "follow-up", "type": "bug", "priorities": ["P0", "P1", "P2"], "areaPrefix": "area:",
                   "nonProductAreas": []},
        "test": {"command": "bash run-tests.sh"}, "push": {"env": {}}, "models": {}}
# Your presets beside the host file: two whole ones (one with a key this version does not know, which the list names
# as skipped) and one that is not whole (no set), which the list leaves out.
MINE = {"conveyorPreset": 1, "presets": [
    {"id": "mine", "name": "Mine", "version": 2, "set": {"cap": 3, "rules": {"P1": False, "nosuchrule": True}}},
    {"id": "night", "name": "Night", "version": 1, "set": {"cap": 1}},
    {"id": "broken", "name": "Broken", "version": 1}]}
# The record: the built-in solo in force, with its cap changed since, so here.changed names cap.
CONTROL = {"cap": 4, "pushCheck": True, "rules": {"teststep": "solo", "teststeponly": False, "pushbatch": False},
           "preset": {"id": "solo", "version": 1, "at": "2026-11-09T10:00:00Z", "set": {"cap": 1, "pushCheck": True,
                      "rules": {"teststep": "solo", "teststeponly": False, "pushbatch": False}}, "was": None}}
# stub: gh that gives nothing, first on PATH, so the shell snapshot asks no real GitHub: no network in a test.
GH = "#!/bin/sh\nexit 1\n"

# The shell snapshot of the fixture (snapshot(), lib/snapshot.sh): its presets field; then the preset settings its
# hand-off gives the Python snapshot, each from its one source (lib/preset.sh, suitetag() of lib/control.sh, CLINAMES),
# and the limits names() loaded (snapargs()).
SHELL = r"""
export CONVEYOR_MAIN=$1 CONVEYOR_CARDS=$2 XDG_CONFIG_HOME=$3
. "$4/conveyor.sh" state-dir > /dev/null && for l in $SNAPLIBS; do . "$4/lib/$l.sh" || exit 9; done && names || exit 9
r=$(snapshot) || exit 8
jq -c '.presets' <<<"$r"
jq -cn --arg p0 "$PRESETS0" --arg p "$PRESETS" --arg t "$PRESETTOP" --arg r "$PRESETRULES" --arg s "$(suitetag)" --arg c "$CLINAMES" \
  '["presets0=\($p0)", "presets=\($p)", "presettop=\($t)", "presetrules=\($r)", "suitetag=\($s)", "clinames=\($c)"]'
jq -cn --argjson tdx "${TADEBUGMAX:-null}" --argjson tdl "${TADEBUGLIMIT:-null}" --argjson tam "${TAMAX:-null}" --argjson fd "$FLAKY_DAYS" \
  '{tdx: $tdx, tdl: $tdl, tam: $tam, fd: $fd}'
"""


class Same(unittest.TestCase):
    def test_presets_as_the_shell(self):
        """Bug caught: the Python snapshot refused the preset settings (presets0, presets, presettop, presetrules,
        suitetag: not keys of facts.py), so the shell's hand-off could not give them and presetlist() read none; and
        presetlist() left out cap0, host and suitetag, which the preset reader needs (presetcall(), lib/preset.sh), so
        it was refused: presets was null where the shell snapshot lists the built-ins, yours, the skipped key and the
        preset in force. Also: the presets0 and presets paths left out of the daemon's check of each path it is given
        (assemble.PATHS, each through mine()), and the process's clock left at UTC on a host outside UTC (a patch of TZ
        around the run that put the variable back but not the clock)."""
        with tempfile.TemporaryDirectory() as d:
            main = os.path.join(d, "main")
            st = os.path.join(main, "conveyor", "state")
            write(os.path.join(main, ".conveyor", "project.json"), json.dumps(PACK))
            write(os.path.join(main, ".gitignore"), "conveyor/\n")
            gitdo(d, "init", "-q", "-b", "main", main)
            write(os.path.join(main, "f.txt"), "one\n")
            gitdo(main, "add", "-A")
            gitdo(main, "commit", "-qm", "one")
            os.makedirs(os.path.join(d, "cards"))
            write(os.path.join(st, "control.json"), json.dumps(CONTROL))
            write(os.path.join(d, "cfg", "conveyor", "presets.json"), json.dumps(MINE))
            write(os.path.join(d, "bin", "gh"), GH)
            os.chmod(os.path.join(d, "bin", "gh"), 0o755)
            env = {"PATH": f"{d}/bin:{os.environ.get('PATH', '')}", "TZ": "UTC", "CONVEYOR_TEST_POOL": f"2:{d}/slots",
                   "SNAPLIBS": snapfix.quoted("commands/snapshot.sh", "SNAPLIBS")}
            rc, out, err = snapfix.bash(SHELL, "-", main, os.path.join(d, "cards"), os.path.join(d, "cfg"), CONVEYOR, **env)
            self.assertEqual(rc, 0, err[-2000:])
            got, keys, consts = out.splitlines()
            want = jqv.loads(got)
            keys = json.loads(keys)
            # The shell snapshot reaches what the fixture is built for: without it the comparison below proves little.
            self.assertIsInstance(want, dict, f"the shell snapshot has no presets: {got}")
            self.assertEqual([p["id"] for p in want["presets"] if not p.get("builtin")], ["mine", "night"])
            self.assertTrue(want["skipped"], want)
            self.assertEqual((want["here"]["id"], want["here"]["changed"]), ("solo", ["cap"]))
            pout, perr = io.StringIO(), io.StringIO()
            # The run is the daemon's own (snapshotrun()), its mine() a spy that calls the real one: a snapshotrun()
            # that stops giving mine() to assemble.run() then checks no path, and the spy sees none. The snapshot's
            # tz key (snapargs()) sets UTC itself, so the process stays in a zone that is not UTC (awayzone()) to show
            # the zone put back.
            with snapfix.awayzone() as zn, mock.patch.object(daemon, "mine", wraps=daemon.mine) as spy:
                with contextlib.redirect_stdout(pout), contextlib.redirect_stderr(perr):
                    rc = daemon.snapshotrun(st, [*(a for a in snapfix.snapargs(main, d, json.loads(consts)) if not a.startswith("clinames=")), *keys])
                left = time.tzname
            self.assertEqual(rc, 0, perr.getvalue()[-2000:])
            self.assertEqual(left, zn, "the Python snapshot left the process's clock at another zone than the one it found")
            kv, checked = dict(a.split("=", 1) for a in keys), [c.args[0] for c in spy.call_args_list]
            for k in ("presets0", "presets"):
                self.assertIn(kv[k], checked, f"the {k} path {kv[k]} was not given to the daemon's check of each path (daemon.snapshotrun(), assemble.PATHS)")
            py = jqv.loads(pout.getvalue())["presets"]
            self.assertIsInstance(py, dict, "the Python snapshot has no presets")
            self.assertEqual(sorted(py), sorted(want))
            for k in want:
                self.assertEqual(enc(py[k]), enc(want[k]), f"presets.{k}: the Python snapshot's is the first, the shell's the second")

    def test_presets0_without_the_rest_refused(self):
        """Bug caught: a hand-off that gives presets0 but leaves out another preset key (here suitetag) was taken, and
        presetlist() then gave null with no word of why, where the snapshot must refuse the call and name the key."""
        args = [*snapfix.snapargs("/nonexistent/main", "/nonexistent", {"fd": 7, "tam": 1, "tdx": 1, "tdl": 1}),
                "presets0=/nonexistent/p0.json", "presets=/nonexistent/p.json", "presettop=[]", "presetrules=[]"]
        with self.assertRaisesRegex(facts.Refused, "needed too: suitetag$"):
            facts.parse(args)
        self.assertEqual(facts.parse([*args, "suitetag=conveyor-suite-ex"])["suitetag"], "conveyor-suite-ex")


if __name__ == "__main__":
    unittest.main()

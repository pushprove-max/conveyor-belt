# SPDX-License-Identifier: Apache-2.0
"""The snapshot's presets made in Python (presetlist(), pylib/snapshot/parts.py, given the preset settings as the keys
of pylib/snapshot/facts.py), against the value the bash snapshot gave (snapshot(), lib/snapshot.sh) on the same state
folder: field by field the same JSON text. Run by conveyor/unit/unit.sh when a module named below changes, or from the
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
enc, write, gitdo, PACK = jqv.enc, snapfix.write, snapfix.gitdo, snapfix.PACK

# Your presets beside the host file: two whole ones (one with a key this version does not know, which the list names
# as skipped) and one that is not whole (no set), which the list leaves out.
MINE = {"conveyorPreset": 1, "presets": [
    {"id": "mine", "name": "Mine", "version": 2, "set": {"cap": 3, "rules": {"P1": False, "nosuchrule": True}}},
    {"id": "night", "name": "Night", "version": 1, "set": {"cap": 1}},
    {"id": "broken", "name": "Broken", "version": 1}]}
# The record: the built-in Factory default (its version 1) in force, with its cap changed since, so here.changed names cap.
CONTROL = {"cap": 4, "pushCheck": True, "rules": {"teststep": "solo", "teststeponly": False, "pushbatch": False},
           "preset": {"id": "factory-default", "version": 1, "at": "2026-11-09T10:00:00Z", "set": {"cap": 1, "pushCheck": True,
                      "rules": {"teststep": "solo", "teststeponly": False, "pushbatch": False}}, "was": None}}
# stub: gh (first on PATH, so the snapshot asks no real GitHub: no network in a test) and a CLI the host has installed
# (codex, on the PATH after it); each gives nothing and adds its name and args to the fixture's calls file.
STUB = '#!/bin/sh\necho "$(basename "$0") $*" >> "$(dirname "$0")/../calls"\nexit 1\n'

# The preset settings the engine's hand-off (snapfacts(), lib/snapshot.sh) gives the Python snapshot, each from its one
# source (lib/preset.sh, suitetag() of lib/control.sh, CLINAMES), and the limits names() loaded (snapargs()).
SHELL = r"""
export CONVEYOR_MAIN=$1 CONVEYOR_CARDS=$2 XDG_CONFIG_HOME=$3
. "$4/conveyor.sh" state-dir > /dev/null && for l in $SNAPLIBS; do . "$4/lib/$l.sh" || exit 9; done && names || exit 9
jq -cn --arg p0 "$PRESETS0" --arg p "$PRESETS" --arg t "$PRESETTOP" --arg r "$PRESETRULES" --arg s "$(suitetag)" --arg c "$CLINAMES" \
  '["presets0=\($p0)", "presets=\($p)", "presettop=\($t)", "presetrules=\($r)", "suitetag=\($s)", "clinames=\($c)"]'
jq -cn --argjson tdx "${TADEBUGMAX:-null}" --argjson tdl "${TADEBUGLIMIT:-null}" --argjson tam "${TAMAX:-null}" --argjson fd "$FLAKY_DAYS" \
  '{tdx: $tdx, tdl: $tdl, tam: $tam, fd: $fd}'
"""


def want(d):
    """The presets field the bash snapshot gave of the fixture: each built-in of lib/presets.json as it is with builtin
    true, Factory default with a new project's batch size from lib/control-defaults.json (it is not in presets.json, so
    a snapshot without it would leave a custom batch size in force on apply), then yours whole (the key this version
    does not know taken out), the two skipped and the preset in force."""
    with open(os.path.join(CONVEYOR, "lib", "control-defaults.json"), encoding="utf-8") as f:
        size = json.load(f)["rules"]["batchsize"]
    sized = lambda p: {**p, "set": {**p["set"], "rules": {**p["set"]["rules"], "batchsize": size}}} if p["id"] == "factory-default" else p
    with open(os.path.join(CONVEYOR, "lib", "presets.json"), encoding="utf-8") as f:
        built = [{**sized(p), "builtin": True} for p in jqv.loads(f.read())["presets"]]
    yours = [{"id": "mine", "name": "Mine", "version": 2, "set": {"cap": 3, "rules": {"P1": False}}, "builtin": False, "what": "", "from": None},
             {"id": "night", "name": "Night", "version": 1, "set": {"cap": 1}, "builtin": False, "what": "", "from": None}]
    return {"file": os.path.join(d, "cfg", "conveyor", "presets.json"), "unread": None, "presets": built + yours,
            "skipped": [{"id": "mine", "key": "nosuchrule", "why": "this version of Conveyor has no such rule"},
                        {"id": "broken", "key": None, "why": "not a whole preset: it needs an id, a name, a version and a set"}],
            "here": {"id": "factory-default", "version": 1, "at": "2026-11-09T10:00:00Z", "name": "Factory default", "now": 2,
                     "changed": ["cap"], "note": None}}


class Same(unittest.TestCase):
    def test_presets(self):
        """Bug caught: the Python snapshot refused the preset settings (presets0, presets, presettop, presetrules,
        suitetag: not keys of facts.py), so the engine's hand-off could not give them and presetlist() read none; and
        presetlist() left out cap0, host and suitetag, which the preset reader needs (presetcall(), lib/preset.sh), so
        it was refused: presets was null where the bash snapshot listed the built-ins, yours, the skipped key and the
        preset in force (want() is its value). Also: the presets0 and presets paths left out of the daemon's check of each path it is given
        (assemble.PATHS, each through mine()), and the process's clock left at UTC on a host outside UTC (a patch of TZ
        around the run that put the variable back but not the clock). And the test's own: the Python half ran on the
        host's PATH and HOME, so it asked the host's gh (GitHub, over the network) and the host's codex for models; it
        must reach the fixture's gh stub and no CLI of the host's PATH (here a codex stub after the fixture's bin)."""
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
            for p in (os.path.join(d, "bin", "gh"), os.path.join(d, "host", "codex")):
                write(p, STUB)
                os.chmod(p, 0o755)
            env = {"PATH": f"{d}/bin:{os.environ.get('PATH', '')}", "HOME": d, "TZ": "UTC", "CONVEYOR_TEST_POOL": f"2:{d}/slots",
                   "SNAPLIBS": snapfix.quoted("commands/snapshot.sh", "SNAPLIBS")}
            rc, out, err = snapfix.bash(SHELL, "-", main, os.path.join(d, "cards"), os.path.join(d, "cfg"), CONVEYOR, **env)
            self.assertEqual(rc, 0, err[-2000:])
            keys, consts = out.splitlines()
            keys = json.loads(keys)
            w = want(d)
            pout, perr = io.StringIO(), io.StringIO()
            # The run is the daemon's own (snapshotrun()), its mine() a spy that calls the real one: a snapshotrun()
            # that stops giving mine() to assemble.run() then checks no path, and the spy sees none. The snapshot's
            # tz key (snapargs()) sets UTC itself, so the process stays in a zone that is not UTC (awayzone()) to show
            # the zone put back. Its process env holds HOME and a PATH of the fixture's bin (a gh it runs is the stub),
            # then the codex stub as a CLI installed on the host, then the host's PATH; the caller's path (path=) is
            # the fixture's bin alone, so no CLI is found.
            penv = {"PATH": f"{d}/bin:{d}/host:{os.environ.get('PATH', '')}", "HOME": d}
            with snapfix.awayzone() as zn, mock.patch.object(daemon, "mine", wraps=daemon.mine) as spy, mock.patch.dict(os.environ, penv):
                with contextlib.redirect_stdout(pout), contextlib.redirect_stderr(perr):
                    rc = daemon.snapshotrun(st, [*(a for a in snapfix.snapargs(main, d, json.loads(consts)) if not a.startswith("clinames=")),
                                                 *keys, f"path={d}/bin"])
                left = time.tzname
            self.assertEqual(rc, 0, perr.getvalue()[-2000:])
            calls = []
            if os.path.exists(os.path.join(d, "calls")):
                with open(os.path.join(d, "calls"), encoding="utf-8") as f:
                    calls = f.read().splitlines()
            self.assertEqual([c for c in calls if not c.startswith("gh ")], [], "a CLI of the host's PATH ran")
            self.assertTrue(calls, "no gh call reached the fixture's stub: the snapshot ran the host's gh")
            self.assertEqual(left, zn, "the Python snapshot left the process's clock at another zone than the one it found")
            kv, checked = dict(a.split("=", 1) for a in keys), [c.args[0] for c in spy.call_args_list]
            for k in ("presets0", "presets"):
                self.assertIn(kv[k], checked, f"the {k} path {kv[k]} was not given to the daemon's check of each path (daemon.snapshotrun(), assemble.PATHS)")
            py = jqv.loads(pout.getvalue())["presets"]
            self.assertIsInstance(py, dict, "the Python snapshot has no presets")
            self.assertEqual(sorted(py), sorted(w))
            for k in w:
                self.assertEqual(enc(py[k]), enc(w[k]), f"presets.{k}: the Python snapshot's is the first, the bash snapshot's the second")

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

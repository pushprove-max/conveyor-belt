# SPDX-License-Identifier: Apache-2.0
"""The commands each open card takes in the snapshot (pylib/snapshot/acts.py): a run's failure to fix against the
shell's own ownfailed() (lib/skiptests.sh, which skip-tests runs) on the same cards folder, the state database's
answers given by a stub that reads the fixture's lines; each card's commands against the values the bash snapshot's
actsnap() gave on the same folder. Run by conveyor/unit/unit.sh when a module named below
changes, or from the repository's root: python3 -S -m unittest conveyor/pylib/tests/test_snapshot_acts.py."""
# unit: conveyor/pylib/snapshot/acts.py
import importlib
import json
import os
import subprocess
import sys
import tempfile
import unittest

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
acts = importlib.import_module("pylib.snapshot.acts")
procs = importlib.import_module("pylib.snapshot.procs")
snapfix = importlib.import_module("pylib.tests.snapfix")

FNS = [("testlogs", "lib/session.sh"), ("testfilelog", "lib/testrun.sh"), ("testfails", "lib/testrun.sh"),
       ("failout", "lib/failat.sh"), ("tapjq", "lib/failat.sh"),
       ("partjq", "lib/failat.sh"), ("ownfails", "lib/skiptests.sh"), ("ownfailed", "lib/skiptests.sh"), ("skiprun", "lib/skiptests.sh")]
# The state database (stdb ask card <card>) and the records (recs) as the fixture's lines; the pack's test.command.
STUBS = f""". {CONVEYOR}/lib/portable.sh || exit 1
""" + """stdb() { [ "$1 $2" = "ask card" ] && jq -c --arg c "$3" 'select(.card == $c)' "$LINES"; }
recs() { cat "$LINES"; }
packget() { [ "$1" = test.command ] && printf -v "$2" '%s' "$CMD"; }
"""


def shell():
    """The shell's functions the commands are read with, and their stubs."""
    return "\n".join([STUBS, *(f"{v}='{snapfix.quoted(f, v)}'" for v, f in (("RECJQ", "lib/testrun.sh"), ("NOTPASSED", "lib/testrun.sh"),
                                                                              ("CUTJQ", "lib/failat.sh"), ("NAMEDJQ", "lib/failat.sh"),
                                                                              ("NODEMSGJQ", "lib/failat.sh"), ("TAPUNJQ", "lib/failat.sh"))),
                      *(snapfix.shfn(n, f) for n, f in FNS)])


def write(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as f:
        f.write(text)


class F:
    def __init__(self, cards, cmd=""):
        self.cards, self.cmd = cards, cmd

    def text(self, k, d=""):
        return self.cmd if k == "test.command" else d


# Each run's files (<worktree>.testlog/<log>, <worktree>.test, <worktree>.first) and the pack's test.command.
RUNS = {
    "failed": ({"a": "== t/a.sh\n-- FAIL t/a.sh\n"}, "", None, ""),
    "failed on no room": ({"a": "TESTRUN host\tt/a.sh\tno room\n== t/a.sh\n-- FAIL t/a.sh\n"}, "", None, ""),
    "one file": ({"a": "TESTRUN files=0\n"}, "", None, "npm test"),
    "no logs, a case": ({}, "x\nnot ok 1 - case x\n", None, ""),
    "a case to do": ({}, "not ok 1 - case x # TODO later\n", None, ""),
    "a case in a YAML block": ({}, "ok 1 - y\n  ---\n  not ok 9 - fake\n  ...\n", None, ""),
    "a case of a passed file": ({"a": "== t/a.sh\n-- ok t/a.sh\n"}, "== t/a.sh\nnot ok 1 - x\n", None, ""),
    "a case before the files": ({"a": "== t/a.sh\n-- ok t/a.sh\n"}, "not ok 1 - x\n== t/a.sh\n", None, ""),
    "a case after a later file": ({"a": "== t/a.sh\n== t/b.sh\n-- ok t/a.sh\n-- ok t/b.sh\n"}, "== t/b.sh\nnot ok 1 - x\n", None, ""),
    "two logs of a file": ({"a": "== t/a.sh\n== t/b.sh\n-- ok t/a.sh\n-- ok t/b.sh\n", "b": "== t/a.sh\n-- ok t/a.sh\n"},
                           "== t/a.sh\n== t/b.sh\nFAIL [x]: y\n== t/a.sh\n✖ z (3ms)\n", None, ""),
    "a folder's name": ({}, "not ok 1 - dir/\n", None, ""),
    "a node case": ({}, "✖ z (3ms)\n", None, ""),
    "its own limit": ({"a": "== t/a.sh\n-- timeout t/a.sh\n"}, "", None, ""),
    "first try failed": ({}, "", {"failures": {"files": [{"file": "t/b.sh", "cases": []}]}}, ""),
    "first try with no cases": ({"a": "== t/a.sh\n-- FAIL t/a.sh\n"}, "", {"failures": {"files": [{"file": "t/b.sh"}]}}, ""),
    "first try's limit": ({}, "", {"failures": {"files": [], "ownLimit": ["t/c.sh"]}}, ""),
    "nothing": ({}, "ok 1 - y\n", {"failures": []}, ""),
}


class Own(unittest.TestCase):
    def test_failure_to_fix_as_skip_tests(self):
        """Bug caught: the Board's Skip tests fix button shows (or not) otherwise than skip-tests takes it: a run has a
        failure to fix when a log names a failed file (not one refused for want of room), a run of one file named by
        its command, a failure line of the output before any file of the run began (not a to-do one, nor one in a TAP
        YAML block, nor one a file of the run took), a file its own limit stopped, or a first try that failed; a first
        try whose file names no cases stops the shell's jq, so none."""
        with tempfile.TemporaryDirectory() as d:
            got, wts = {}, []
            for i, (name, (logs, out, first, cmd)) in enumerate(RUNS.items()):
                wt = os.path.join(d, f"w{i}")
                for n, t in logs.items():
                    write(os.path.join(wt + ".testlog", n), t)
                write(wt + ".test", out)
                if first is not None:
                    write(wt + ".first", json.dumps(first))
                got[name] = acts.ownfailed(F(d, cmd), wt)
                wts.append((name, wt, cmd))
            # CMD last: a tab is white space to read, so an empty first field would be passed over.
            script = shell() + '\nwhile IFS=$\'\\t\' read -r w CMD; do if ownfailed "$w"; then echo yes; else echo no; fi; done'
            r = subprocess.run(["bash", "-c", script], input="".join(f"{w}\t{c}\n" for _, w, c in wts), cwd=CONVEYOR, capture_output=True,
                               text=True, check=False)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(got, {n: y == "yes" for (n, _, _), y in zip(wts, r.stdout.split())})
        self.assertEqual([n for n, v in got.items() if v], ["failed", "one file", "no logs, a case", "a case before the files",
                                                            "a node case", "its own limit", "first try failed", "first try's limit"])


def line(card, issue, step, t, **kw):
    return {"card": card, "issue": issue, "step": step, "time": f"2026-11-10T0{t}:00:00Z", "result": "", **kw}


class Acts(unittest.TestCase):
    def test_commands(self):
        """Bug caught: the Python snapshot gives every open card no command (acts {}), or others than the bash
        snapshot's actsnap() gave (the values below are its own): land
        (and fix, with a failure to fix) while the card's Test step runs, shut while shut would end it (not a land
        step unless waiting for room or another part, nor one that files; the step read as stuckcard prints it, a
        start with no step reading as its process's state); none for a card with no process line, and no entry for
        one that ended."""
        me, started = os.getpid(), procs.started(os.getpid())
        gone = {"pid": 2 ** 22 + 7, "started": "Mon Jan  1 00:00:00 2001"}
        alive = {"pid": me, "started": started}
        ls = [line("cA-1", 1, "picked", 1), line("cA-1", 1, "worktree", 2, **alive), line("cA-1", 1, "start", 3, of="test"),
              line("cB-2", 2, "worktree", 1, **gone), line("cB-2", 2, "start", 2, of="land", waitFor="cap"),
              line("cP-0", 0, "worktree", 1, **alive), line("cP-0", 0, "start", 2, of="land", waitFor="part"),
              line("cC-3", 3, "worktree", 1, **gone), line("cC-3", 3, "start", 2, of="land", waitFor="slot"),
              line("cD-4", 4, "worktree", 1, **gone), line("cD-4", 4, "start", 2, of="file"), line("cD-4", 4, "fix", 3),
              line("cE-5", 5, "worktree", 1, **gone), line("cE-5", 5, "landed", 2),
              line("cF-6", 6, "picked", 1),
              line("cG-7", 7, "worktree", 1, **alive), line("cG-7", 7, "start", 2, of="test", before="review"),
              line("cH-8", 8, "worktree", 1, **gone), line("cH-8", 8, "start", 2),
              line("cI-9", "x", "worktree", 1, **gone), line("cJ-10", 10, "worktree", 1, **gone), line("cJ-10", 10, "review", 2, result="GO"),
              line("cK-11", 11, "worktree", 1, **alive), line("cK-11", 11, "start", 2, of="test")]
        with tempfile.TemporaryDirectory() as d:
            cards = os.path.join(d, "cards")
            for c in ("cA-1", "cG-7", "cK-11"):
                write(os.path.join(cards, c + ".live"), json.dumps({"step": "build"}) + "\n" + json.dumps({"step": "test", "pid": me}) + "\n")
            write(os.path.join(cards, "cA-1.testlog", "a"), "== t/a.sh\n-- FAIL t/a.sh\n")
            got = acts.acts(F(cards), ls)
        self.assertEqual(got, {"cA-1": ["land", "fix", "shut"], "cB-2": ["shut"], "cC-3": [], "cD-4": [], "cF-6": [], "cG-7": ["shut"],
                               "cH-8": ["shut"], "cI-9": [], "cJ-10": ["shut"], "cK-11": ["land", "shut"], "cP-0": ["shut"]})

    def test_landing_fit_keeps_land(self):
        """Bug caught: the Board offers shut (Stop, keep work) to a card in its landing turn's fit or lint, which the
        engine refuses: its stuckcard() reads past a start line of a fit or a lint run (STEPLINE, lib/records.sh) and
        finds the land step, so shutends() leaves the card to land."""
        gone = {"pid": 2 ** 22 + 7, "started": "Mon Jan  1 00:00:00 2001"}
        for of in ("fit", "lint"):
            ls = [line("cL-12", 12, "worktree", 1, **gone), line("cL-12", 12, "start", 2, of="land"), line("cL-12", 12, "start", 3, of=of)]
            with tempfile.TemporaryDirectory() as d:
                self.assertEqual(acts.stuckstep("cL-12", ls), "land", of)
                self.assertEqual(acts.acts(F(d), ls), {"cL-12": []}, of)

    def test_live_record_that_does_not_read(self):
        """Bug caught: a live record that does not read, names two test runs or a pid no process has, still shows
        land."""
        ls = [line("c1", 1, "start", 1, of="test")]
        with tempfile.TemporaryDirectory() as d:
            for text in ("{", '{"step":"test","pid":1}\n{"step":"test","pid":2}\n', '{"step":"test","pid":4194311}', "3\n"):
                write(os.path.join(d, "c1.live"), text)
                self.assertFalse(acts.skiprun("c1", ls, d), text)

    def test_values_stream(self):
        """Bug caught: values() reads one value a line, not a stream as jq reads it, so two values on one line or an
        array over two lines (a ledger line, the alert rules' output, which watch_alerts.py and watch_limit.py read) do
        not read; or a value that does not read is passed over."""
        self.assertEqual(acts.values('{"a":1} [2]\n[3,\n 4]\n'), [{"a": 1}, [2], [3, 4]])
        self.assertEqual(acts.values(""), [])
        self.assertEqual(acts.values(" \n\t"), [])
        with self.assertRaises(acts.Bad):
            acts.values('{"a":1} x\n[2]')
        self.assertEqual(acts.values('{"a":1} [2,\n x', whole=False), [{"a": 1}], "not whole: the values before the first that does not read")


if __name__ == "__main__":
    unittest.main()

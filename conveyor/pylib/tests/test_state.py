# SPDX-License-Identifier: Apache-2.0
"""state.py append's refusal of a misspelled or mistyped card line, state.py check, and the readers of pylib/schema.py.
Run by conveyor/unit/unit.sh when pylib/state.py changes (PYTHONPATH=conveyor python3 -S -m unittest), or from the
repository's root: python3 -S -m unittest conveyor/pylib/tests/test_state.py."""
import contextlib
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
schema = importlib.import_module("pylib.schema")
state = importlib.import_module("pylib.state")

T = "2026-03-01T00:00:00Z"


def line(step, result="ok", **kw):
    return {"card": "c1", "issue": 1, "step": step, "time": T, "tokens": {"claude": 0, "codex": 0}, "result": result,
            "sha": "", "reason": "", **kw}


# One whole line of each record kind check.jq checks, each with the fields that kind carries.
GOOD = [
    line("picked", repo="r", lane=2, cardKind="issue", entry="e", noIssue="Split part", testFile="t.test.sh", tip="a" * 40,
         beyond="control now", pick={
             "by": "auto", "choice": {"model": "m", "effort": None}, "group": "g", "mode": "on", "trial": False, "judged": True,
             "seats": {"reviewer": {"model": "m", "effort": "high"}},
             "asked": {"model": "j", "guard": None,
                       "builder": {"model": "m", "effort": "e", "why": None, "asked": {"model": "m", "effort": "e"}, "clamp": "c"},
                       "reviewer": {"why": "w", "asked": 1, "clamp": "none allowed"},
                       "judge": {"model": "m", "effort": None, "why": "w", "asked": {"model": None, "effort": None}}}}),
    line("landed", sha="abc", product=True, rollout=[{"action": "a", "fails": "f", "place": "p"}], waitSec=3,
         diff={"files": 1, "added": 2, "removed": 0},
         testedits=[{"file": "a", "read": True, "removedAsserts": 0, "changedExpected": 1, "skipsAdded": 0, "timeoutsRaised": 0,
                     "casesDeleted": 0},
                    {"file": "b", "read": False, "removedAsserts": None, "changedExpected": None, "skipsAdded": None,
                     "timeoutsRaised": None, "casesDeleted": None}]),
    line("landed", done="main"),
    line("split", "split", split={"hash": "h", "mode": "on", "size": {"areas": 1, "chars": 2, "doneWhen": 3, "files": 4},
                                  "verdict": "split", "why": "w", "filed": [5], "cards": ["c"], "held": True, "labels": {"c": ["l"]},
                                  "slices": [{"title": "t", "covers": [1], "dependsOn": [], "doneWhen": ["d"]}],
                                  "forced": True, "resumed": "c0", "answer": "a"}),
    line("lint", "findings", lint={"asInstalled": True, "gate": "review", "commands": [
        {"findings": 1, "n": 1, "result": "findings", "run": "ruff", "sec": 0.5, "why": None,
         "reported": [{"file": "a.py", "line": 3, "text": "E1"}]}]}),
    line("grown", "kept", grown={"files": 9, "limit": 8, "mode": "shadow", "verdict": "keep", "why": "w", "core": ["a"], "after": 2,
                                 "withdrawn": [], "filed": [], "cards": [], "answer": "",
                                 "slices": [{"title": "t", "dependsOn": [], "doneWhen": [], "files": ["a"]}]}),
    line("amend", amend={"card": None, "entry": "e", "old": ["a"], "new": ["b"]}),
    line("decision", decision={"question": "q", "options": ["a", "b"]}),
    line("start", of="file", plan={"cards": True, "split": {"verdict": "split", "slices": []}}, replaces=[{"n": 1, "files": ["a"]}],
         slices=[{"files": ["a"]}], handed=[{"n": 1, "files": ["a"], "to": [2]}]),
    line("start", of="land", waitFor="turn"),
    line("start", of="test", before="review"),
    line("test", "fail", reused=False, brokeMain="c0", skipped="owner", checks=True, ended="failed", before="review",
         refused="refused full run: x", wait=1, slotWait=None, run=2, slotsFree=0, carried=[], partial=[], ran=["a"],
         failures={"of": 3, "timeout": {"file": "a", "sec": 9}, "stopped": ["b"], "notRun": [], "ownLimit": ["c"],
                   "files": [{"file": "a", "cases": [{"name": "n", "line": "4", "expected": "1", "actual": "2"}]}]},
         rerun={"exit": 1, "failures": {"of": None, "files": [], "timeout": None}, "tail": "t"},
         list={"mode": "changed", "files": 2, "by": "map", "age": 3},
         coverage={"checked": 1, "count": 2, "uncovered": [{"file": "a", "lines": "1-2"}]},
         selected={"files": 1, "filesOf": 2, "cases": None, "casesOf": None, "kept": 1},
         slow=[{"file": "a", "sec": 1, "budget": 2, "changed": True, "cpu": None, "from": "x"}], timed=[{"file": "a", "sec": 1, "cpu": None}],
         times={"a": 1}, clocks={"a": 2}, why={"a": ["changed"]}, wholeSuite=True, ranCases={"a": ["c"]}, ranWhole=["a"], caseTotal=3,
         verdicts=[{"case": "c", "verdict": "flaky"}], mainRun={"sha": "s", "sec": 1, "exit": 0}),
    line("review", "nogo", stop="max-reviews", rounds=0, trust=True, proofLines={"match": 1, "differs": 0, "none": 2}, rollout=[],
         reused="2026-02-01T00:00:00Z", survived=[{"id": "f1", "rounds": 2}], sameClass=True, doneLines=["D1 met: x"],
         answers=[{"id": "f1", "answer": "a", "first": {}}], excerpts=[{"at": "a:1", "from": 1, "lines": ["x"], "side": "new"}],
         doneWhen={"items": 2, "met": 1, "failed": ["D2"], "notes": ["n"]}, doneWhenItems=[{"n": 1, "text": "t", "said": None}],
         doneWhenHolds=[1], judge={"sec": 2}, counts={"P0": 0, "P1": 1, "P2": 0, "P3": 0}, route="subscription",
         misses={"prefix": {"n": 1, "tokens": 2}, "tool": {"n": 0, "tokens": 0}, "wait": {"n": 0, "tokens": 0}},
         cacheFirst={"read": 1, "write": 2}, alsoUsed=[{"model": "m", "usage": {}, "stats": {}}], spent={"step": "review", "usd": 1},
         waits=[{"name": "slot", "sec": 3}], **{"pass": 2}),
    line("bugproof", speed={"file": "a", "before": 1, "after": None, "fix": "split", "into": ["b"]}),
    line("bugproof", "wide", wide={"command": "c", "given": 1, "ran": 9}),
    line("bugproof", "skipped"),
    line("filed", outside=[{"finding": "f", "issue": 12}, {"finding": "g", "issue": "c2"}], stop="go", rounds=1, followups=[3],
         **{"pass": 1}),
    line("pushed", flaky={"files": ["a"], "issues": []}, pr=4, kind="check", check="c", log="l"),
    line("blocked", "fail", waitsOn="c0", retriedAt=T, retriedWhy="w", speedcheck=2, **{"class": "build"}),
    line("judge", of="review"),
    line("rebase", port=True),
]
ODD = {"x": [1]}


def fixtures():
    """The fixture lines: GOOD, each of its fields left out or of a wrong type, each field of the schema on a picked
    line as null, false and of a wrong type, and lines of no record at all."""
    out = list(GOOD)
    for g in GOOD:
        for k, v in g.items():
            out += [{x: w for x, w in g.items() if x != k}, {**g, k: ODD}]
            items = v if isinstance(v, dict) else v[0] if isinstance(v, list) and v and isinstance(v[0], dict) else {}
            for kk in items:
                inner = [{x: w for x, w in items.items() if x != kk}, {**items, kk: ODD}]
                out += [{**g, k: i if isinstance(v, dict) else [i] + v[1:]} for i in inner]
    for k in schema.FIELDS:
        out += [{**GOOD[0], k: x} for x in (None, False, ODD)]
    texts = [json.dumps(o) for o in out]
    return texts + ["", "not json", "[]", "1", '{"a":1}{"b":2}', json.dumps(line("future")), json.dumps(line("future", issue="1")),
                    json.dumps(line("picked", newField=1)), json.dumps(line("picked", time=" 2026-3-1T0:0:0Z")),
                    json.dumps(line("picked", time="2026-02-30T00:00:00Z")), json.dumps(line("picked", time="2026-03-01T00:00:00.5Z")),
                    json.dumps(line("picked", lane=1.5)), json.dumps(line("picked", tip="a" * 40 + "\n")), json.dumps({"": 1, **GOOD[0]})]


class Folder(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.folder = self._tmp.name

    def call(self, *args, data=b""):
        """state.py <folder> <args> in this process, its stdin data: (exit, stdout, stderr). The database connections
        the call opened are closed after it, as its process's end closes them."""
        out, err, dbs, real = io.StringIO(), io.StringIO(), [], state.connect
        with mock.patch.object(state, "stdin", return_value=data), contextlib.redirect_stdout(out), contextlib.redirect_stderr(err), \
                mock.patch.object(state, "connect", side_effect=lambda f: dbs.append(real(f)) or dbs[-1]), \
                mock.patch.dict(os.environ, {"CONVEYOR_STDB_MEM": ""}):
            try:
                rc = state.main(["state.py", self.folder, *args])
            except SystemExit as e:
                rc = e.code
            finally:
                for db in dbs:
                    db.close()
        return rc, out.getvalue(), err.getvalue()

    def file(self, t):
        with open(os.path.join(self.folder, state.TABLES[t]), "rb") as f:
            return f.read()


class Append(Folder):
    def test_refuses_a_misspelled_or_mistyped_field_and_writes_nothing(self):
        """Bug: a card line with a misspelled field (isue) or a field of the wrong type (issue "7") was written, and
        check.jq set it aside unread later. The append refuses it, names its line and field, and the file and the
        table keep only what they had, the good line beside it in the same append too."""
        rc, _, err = self.call("append", "cards", data=(json.dumps(GOOD[0]) + "\n").encode())
        self.assertEqual(rc, 0, err)
        before = self.file("cards")
        for bad, field in ((dict(GOOD[0], isue=1), "isue"), (dict(GOOD[0], issue="7"), "issue"), (dict(GOOD[0], step="biuld"), "step"),
                           (dict(GOOD[2], lint={"commands": []}), "lint")):
            data = (json.dumps(GOOD[1]) + "\n" + json.dumps(bad) + "\n").encode()
            rc, _, err = self.call("append", "cards", data=data)
            self.assertEqual(rc, 2, f"append cards of {data!r}: {err}")
            self.assertIn(f"line 2 of the card lines to append: field {field}:", err, f"append cards of {data!r}")
            self.assertEqual(self.file("cards"), before, f"append cards of {data!r} changed cards.jsonl")
        rc, out, err = self.call("ask", "lines", "cards")
        self.assertEqual(out.splitlines(), [json.dumps(GOOD[0])], f"the table after the refused appends: {err}")
        rc, _, err = self.call("append", "cards", data=b"not json\n")
        self.assertEqual((rc, "line 1 of the card lines to append: not JSON" in err), (2, True), err)

    def test_takes_a_partial_card_line_and_any_line_of_another_table(self):
        """A card line with only some of its fields is the check's to report, not the append's; and the retried
        lines are not refused, as retry moves lines an older engine wrote (one with a field this schema dropped)."""
        partial = b'{"card":"c3","issue":3,"step":"picked"}\n'
        old = b'{"card":"c4","issue":4,"step":"picked","branchPatch":"x"}\n'
        self.assertEqual(self.call("append", "cards", data=partial)[0], 0)
        self.assertEqual(self.call("append", "retried", data=old)[0], 0)
        self.assertEqual(self.call("append", "cards", data=b"")[0], 0)
        self.assertEqual((self.file("cards"), self.file("retried")), (partial, old))


class Check(Folder):
    def test_agrees_with_check_jq_on_every_fixture_line(self):
        """Bug: state.py had no check of a table's lines, and a schema in Python can drift from jq/check.jq. state.py
        check prints the very lines check.jq prints (line, field, kind) for every fixture line, and exits 1 on a bad
        one. jq runs check.jq itself: only it can show that the two agree."""
        texts = fixtures()
        with open(os.path.join(self.folder, "cards.jsonl"), "w", encoding="utf-8") as f:
            f.write("".join(t + "\n" for t in texts))
        jq = subprocess.run(["jq", "-Rrn", "-f", os.path.join(CONVEYOR, "jq", "check.jq")], input="".join(t + "\n" for t in texts),
                            capture_output=True, text=True, check=True).stdout.splitlines()
        rc, out, err = self.call("check", "cards")
        self.assertEqual(out.splitlines(), jq, f"state.py check of {len(texts)} fixture lines: {err}")
        refused = {int(x.split("\t")[0]) for x in jq}
        self.assertFalse(refused & set(range(1, len(GOOD) + 1)), f"check.jq refused a GOOD fixture line: {jq[:3]}")
        self.assertEqual({x.split("\t")[2] for x in jq}, {"unknown", "bad"})
        self.assertEqual(rc, 1)

    def test_tolerates_a_newer_engines_line_and_refuses_another_table(self):
        """A line only a newer engine writes (a field or a step this schema does not know, #2015) is reported unknown,
        not bad: the check exits 0. A table of no card lines has no schema to check by."""
        with open(os.path.join(self.folder, "cards.jsonl"), "w", encoding="utf-8") as f:
            f.write(json.dumps(line("picked", newField=1)) + "\n" + json.dumps(line("future")) + "\n" + json.dumps(GOOD[0]) + "\n")
        self.assertEqual(self.call("check", "cards"), (0, "1\tnewField\tunknown\n2\tstep\tunknown\n", ""))
        rc, _, err = self.call("check", "samples")
        self.assertEqual(rc, 2)
        self.assertIn("check reads the card lines (cards, retried) alone: samples", err)


class Load(unittest.TestCase):
    def test_keeps_unknown_fields_and_steps_and_refuses_a_wrong_type(self):
        """#2015: a newer engine's field and step are kept as they are; a known field of the wrong type, even on a step
        this schema does not know, raises SchemaError naming that field."""
        r = schema.load(line("future", newField={"a": 1}, **{"class": "x"}))
        self.assertEqual((r.step, r.class_, r.extra), ("future", "x", {"newField": {"a": 1}}))
        self.assertIs(schema.load(GOOD[0]).sec, schema.ABSENT)
        for bad, field in ((line("future", sec="9"), "sec"), (line("picked", issue="1"), "issue"), (line("landed", lint=[]), "lint"), ([], "(not an object)")):
            with self.assertRaises(schema.SchemaError, msg=f"load({bad!r})") as e:
                schema.load(bad)
            self.assertEqual(e.exception.field, field, f"load({bad!r})")

    def test_reads_the_control_record(self):
        """The seed's control record reads whole; a key a newer engine added is kept; a known key of the wrong type
        raises SchemaError naming it."""
        with open(os.path.join(CONVEYOR, "lib", "control-defaults.json"), encoding="utf-8") as f:
            seed = json.load(f)
        c = schema.load_control({**seed, "laterKey": 1})
        self.assertEqual((c.mode, c.held, c.extra), (seed["mode"], seed["held"], {"laterKey": 1}))
        for k, v in (("mode", "running"), ("cap", "6"), ("held", ["7"]), ("model", {"effort": "high"})):
            with self.assertRaises(schema.SchemaError, msg=f"load_control of {k}: {v!r}") as e:
                schema.load_control({**seed, k: v})
            self.assertEqual(e.exception.field, k)

    def test_reads_the_control_records_objects_by_their_fields(self):
        """Bug: rules, cards, startHeld, released, onboarded, picks, pickBack, suiteMachine and preset were read as any
        object, so a setting of the wrong type inside one (rules.push "yes", which ctlcheck() refuses) read as good. Each
        of their shapes ctlcheck() accepts still reads, and a rule a newer engine added is kept."""
        with open(os.path.join(CONVEYOR, "lib", "control-defaults.json"), encoding="utf-8") as f:
            seed = json.load(f)
        choice = {"model": "m", "effort": "high"}
        good = {**seed, "rules": {**seed["rules"], "laterRule": 1}, "cards": {"7": {"builder": {"model": "m"}, "judge": choice}},
                "startHeld": [{"from": 1, "to": 2}, {"from": 3, "to": None}], "released": {"7": "t", "8": {"at": "t", "sum": "0" * 64}},
                "onboarded": {"at": "t", "rules": ["push"]}, "pickBack": {"at": "t", "reason": "r"},
                "picks": {"reviewer": {"at": "t", "choice": choice, "decision": "promote"},
                          "small docs": {"at": "t", "decision": "keep", "challenger": choice, "promoted": None}},
                "preset": {"at": "t", "id": "p", "set": {}, "version": 1, "was": None}}
        for machine in ({"kind": "local"}, {"kind": "devbox", "idleStop": "1h", "size": "s", "tag": "t", "box": "b"},
                        {"kind": "ssh", "dir": "~/x", "target": "h"}):
            self.assertEqual(schema.load_control({**good, "suiteMachine": machine}).suiteMachine, machine)
        for k, v in (("rules", {**seed["rules"], "push": "yes"}), ("rules", {"serena": ["lint"]}), ("cards", {"7": {"builder": {"model": 1}}}),
                     ("cards", {"7": {"tester": choice}}), ("startHeld", [{"from": "1", "to": None}]), ("released", {"7": 5}),
                     ("released", {"7": {"at": "t"}}), ("onboarded", {"at": 1, "rules": []}), ("pickBack", {"at": "t"}),
                     ("picks", {"reviewer": {"at": "t", "choice": {"model": "m"}, "decision": "promote"}}),
                     ("picks", {"small docs": {"at": "t", "decision": "maybe"}}), ("suiteMachine", {"kind": "cloud"}),
                     ("suiteMachine", {"kind": "ssh", "dir": "~/x"}), ("preset", {"at": "t", "id": "p", "set": {}, "version": "1"})):
            with self.assertRaises(schema.SchemaError, msg=f"load_control of {k}: {v!r}") as e:
                schema.load_control({**good, k: v})
            self.assertEqual(e.exception.field, k, f"load_control of {k}: {v!r}")

    def test_reads_a_union_in_a_types_text_with_no_uniontype(self):
        """Bug: jsontype.py imported types.UnionType and read the `X | Y` of its types with Python's own `|`, both of
        Python 3.10, so on the older Python 3 the engine runs on (lib/records.sh) state.py append cards failed at the
        import. A copy of jsontype.py loaded with no types.UnionType reads `X | Y` in a field's text as Union[X, Y]."""
        import types
        import typing
        from importlib.util import module_from_spec, spec_from_file_location
        kept = vars(types).get("UnionType")
        name = "jsontype_no_uniontype"
        self.addCleanup(sys.modules.pop, name, None)
        try:
            if kept is not None:
                del types.UnionType
            loader = spec_from_file_location(name, os.path.join(CONVEYOR, "pylib", "jsontype.py"))
            assert loader and loader.loader
            jt = module_from_spec(loader)
            sys.modules[name] = jt
            loader.loader.exec_module(jt)
        finally:
            if kept is not None:
                types.UnionType = kept
        shape = type("Probe", (jt.Shape,), {"__module__": name, "__annotations__": {"n": "float | None", "m": "dict[str, str | list[float]]"}})
        (_, n, *_), (_, m, *_) = jt.spec(shape)
        self.assertIs(typing.get_origin(n), typing.Union)
        self.assertEqual([jt.conform(n, v) for v in (1, None, "1")], [True, True, False])
        self.assertEqual([jt.conform(m, v) for v in ({"a": "b", "c": [1]}, {"a": 1})], [True, False])
        self.assertTrue(jt.shaped(shape, {"n": None, "m": {}}))


if __name__ == "__main__":
    unittest.main()

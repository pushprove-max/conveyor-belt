# SPDX-License-Identifier: Apache-2.0
"""schema.load(), schema.load_control(), and jsontype Python 3.9 compatibility checks.
Moved intact from conveyor/pylib/tests/test_state.py to stay under the file size limit."""
# unit: conveyor/lib/control-defaults.json
# unit: conveyor/pylib/controlrecord.py
# unit: conveyor/pylib/jsontype.py
# unit: conveyor/pylib/schema.py
import importlib
import json
import os
import sys
import unittest

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
schema = importlib.import_module("pylib.schema")

T = "2026-03-01T00:00:00Z"


def line(step, result="ok", **kw):
    return {"card": "c1", "issue": 1, "step": step, "time": T, "tokens": {"claude": 0, "codex": 0}, "result": result,
            "sha": "", "reason": "", **kw}


PICKED = line(
    "picked", repo="r", lane=2, cardKind="issue", lockSec=0.012, serverSec=0.14,
    dependsOn=[6, "o/r#2", "c20261101T000000-r-7"], entry="e", noIssue="Split part", testFile="t.test.sh",
    tip="a" * 40, parent=7, rootIssue=5, queueReadAt="2026-01-01T00:00:00Z", overlap="partial coverage",
    overlapAhead="used", beyond="control now", now=True,
    pick={"by": "auto", "choice": {"model": "m", "effort": None}, "group": "g", "mode": "on", "judged": True,
          "seats": {"reviewer": {"model": "m", "effort": "high"}},
          "asked": {"model": "j", "guard": None,
                    "builder": {"model": "m", "effort": "e", "why": None, "asked": {"model": "m", "effort": "e"}, "clamp": "c"},
                    "reviewer": {"why": "w", "asked": 1, "clamp": "none allowed"},
                    "judge": {"model": "m", "effort": None, "why": "w", "asked": {"model": None, "effort": None}}}},
)


class Load(unittest.TestCase):
    def test_keeps_unknown_fields_and_steps_and_refuses_a_wrong_type(self):
        """#2015: a newer engine's field and step are kept as they are; a known field of the wrong type, even on a step
        this schema does not know, raises SchemaError naming that field."""
        r = schema.load(line("future", newField={"a": 1}, **{"class": "x"}))
        self.assertEqual((r.step, r.class_, r.extra), ("future", "x", {"newField": {"a": 1}}))
        self.assertIs(schema.load(PICKED).sec, schema.ABSENT)
        for bad, field in ((line("future", sec="9"), "sec"), (line("picked", issue="1"), "issue"), (line("landed", lint=[]), "lint"), ([], "(not an object)")):
            with self.assertRaises(schema.SchemaError, msg=f"load({bad!r})") as e:
                schema.load(bad)
            self.assertEqual(e.exception.field, field, f"load({bad!r})")

    def test_reads_the_control_record(self):
        """The seed's control record reads whole; a key a newer engine added is kept; a known key of the wrong type
        raises SchemaError naming it."""
        with open(os.path.join(CONVEYOR, "lib", "control-defaults.json"), encoding="utf-8") as f:
            seed = json.load(f)
        del seed["defaults"]  # Only the control seed goes into the record.
        # Catch new defaults that fall into extra unchecked, as guard5h once did.
        c = schema.load_control(seed)
        self.assertEqual(c.extra, {})
        for k, value in seed.items():
            with self.subTest(key=k):
                self.assertEqual(getattr(c, k), value)
                with self.assertRaises(schema.SchemaError) as error:
                    # No control field accepts a list containing null.
                    schema.load_control({**seed, k: [None]})
                self.assertEqual(error.exception.field, k)

        c = schema.load_control({**seed, "laterKey": 1})
        self.assertEqual((c.mode, c.held, c.extra), (seed["mode"], seed["held"], {"laterKey": 1}))
        # Bug: guard5h went into extra, so even a text threshold passed the schema check.
        for k, v in (("mode", "running"), ("cap", "6"), ("guard5h", "80"), ("held", ["7"]), ("model", {"effort": "high"}), ("judgeLight", {"effort": "low"})):
            with self.assertRaises(schema.SchemaError, msg=f"load_control of {k}: {v!r}") as e:
                schema.load_control({**seed, k: v})
            self.assertEqual(e.exception.field, k)

    def test_reads_the_control_records_objects_by_their_fields(self):
        """Bug: rules, cards, startHeld, released, onboarded, suiteMachine and preset were read as any
        object, so a setting of the wrong type inside one (rules.push "yes", which ctlcheck() refuses) read as good. Each
        of their shapes ctlcheck() accepts still reads, and a rule a newer engine added is kept."""
        with open(os.path.join(CONVEYOR, "lib", "control-defaults.json"), encoding="utf-8") as f:
            seed = json.load(f)
        choice = {"model": "m", "effort": "high"}
        good = {**seed, "rules": {**seed["rules"], "laterRule": 1}, "cards": {"7": {"builder": {"model": "m"}, "judge": choice}},
                "startHeld": [{"from": 1, "to": 2}, {"from": 3, "to": None}], "released": {"7": "t", "8": {"at": "t", "sum": "0" * 64}},
                "onboarded": {"at": "t", "rules": ["push"]},
                "preset": {"at": "t", "id": "p", "set": {}, "version": 1, "was": None}}
        for machine in ({"kind": "local"}, {"kind": "devbox", "idleStop": "1h", "size": "s", "tag": "t", "box": "b"},
                        {"kind": "ssh", "dir": "~/x", "target": "h"}, {"kind": "actions", "machines": 12}):
            self.assertEqual(schema.load_control({**good, "suiteMachine": machine}).suiteMachine, machine)
        # Bug: load_control() took the rules but dropped the rule a newer engine added.
        self.assertEqual(schema.load_control(good).rules, good["rules"], "load_control dropped rules.laterRule")
        for k, v in (("rules", {**seed["rules"], "push": "yes"}), ("rules", {"split": "maybe"}), ("cards", {"7": {"builder": {"model": 1}}}),
                     ("cards", {"7": {"tester": choice}}), ("startHeld", [{"from": "1", "to": None}]), ("released", {"7": 5}),
                     ("released", {"7": {"at": "t"}}), ("onboarded", {"at": 1, "rules": []}),
                     ("suiteMachine", {"kind": "cloud"}),
                     ("suiteMachine", {"kind": "actions"}),
                     ("suiteMachine", {"kind": "actions", "machines": "12"}),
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
        # Bug: schema.py or controlrecord.py (what state.py append cards imports) lost its postponed annotations, so
        # on Python 3.9 their `X | Y` fields fail at the import; on a newer Python only text annotations show that.
        from dataclasses import fields, is_dataclass
        record = importlib.import_module("pylib.controlrecord")
        for mod in (schema, record):
            shapes = [c for c in vars(mod).values() if is_dataclass(c) and c.__module__ == mod.__name__]
            self.assertTrue(shapes, f"{mod.__name__} has no Shape")
            for c in shapes:
                for f in fields(c):
                    self.assertIsInstance(f.type, str, f"{mod.__name__}.{c.__name__}.{f.name}: its type is no text")
                self.assertEqual(len(jt.spec(c)), len([f for f in fields(c) if not f.metadata.get("extra")]), c.__name__)


if __name__ == "__main__":
    unittest.main()

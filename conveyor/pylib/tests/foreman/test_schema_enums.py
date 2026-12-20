# SPDX-License-Identifier: Apache-2.0
# unit: conveyor/schema/pack.schema.json
# unit: conveyor/pylib/foreman/main.py
"""Schema enum exhaustiveness tests for pack.schema.json and main._pinned().

Run by conveyor/unit/unit.sh: PYTHONPATH=conveyor python3 -S -m unittest pylib.tests.foreman.test_schema_enums.
"""
import json
import os
import tempfile
import unittest
from pathlib import Path

from pylib.foreman import common, main

SCHEMA_PATH = os.path.join(common.CODE, "schema", "pack.schema.json")


def _load_schema():
    with open(SCHEMA_PATH, encoding="utf-8") as f:
        return json.load(f)


def _iter_enums(node, path="$"):
    if isinstance(node, dict):
        if "enum" in node:
            yield path, node["enum"]
        for key, value in node.items():
            if key != "enum":
                yield from _iter_enums(value, f"{path}.{key}")
    elif isinstance(node, list):
        for idx, item in enumerate(node):
            yield from _iter_enums(item, f"{path}[{idx}]")


class SchemaEnums(unittest.TestCase):
    def setUp(self):
        self.schema = _load_schema()
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = os.path.join(self.tmp.name, "alpha")
        os.makedirs(os.path.join(self.root, ".conveyor"), exist_ok=True)
        self.pack = os.path.join(self.root, ".conveyor", "project.json")

    def _write_pack(self, data):
        Path(self.pack).write_text(json.dumps(data), encoding="utf-8")

    def test_all_schema_enums_nonempty_and_unique(self):
        # Bug caught: malformed or duplicate enum entry added to pack.schema.json silently breaking exhaustiveness checks.
        enums = list(_iter_enums(self.schema))
        self.assertGreater(len(enums), 0)
        for path, values in enums:
            with self.subTest(path=path):
                self.assertIsInstance(values, list)
                self.assertGreater(len(values), 0)
                encoded = [json.dumps(v, sort_keys=True) for v in values]
                self.assertEqual(len(encoded), len(set(encoded)), f"duplicate enum value at {path}: {values}")

    def test_pinned_accepts_every_plugin_follow_enum_value_and_rejects_unknown(self):
        # Bug caught (#3795): _pinned() rejecting a valid plugin.follow enum value declared in pack.schema.json
        # or accepting a value outside the schema enum.
        follow_values = self.schema["properties"]["plugin"]["properties"]["follow"]["enum"]
        self.assertGreater(len(follow_values), 0)
        for value in follow_values:
            self.assertIsInstance(value, str)
            self.assertTrue(value)
            for plugin in (
                {"follow": value},
                {"commit": None, "follow": value},
                {"commit": False, "follow": value},
            ):
                with self.subTest(follow=value, plugin=plugin):
                    self._write_pack({"plugin": plugin})
                    self.assertIsNone(main._pin_plugin_error(self.pack, plugin))
                    self.assertTrue(main._pinned(self.root))

        unknown = "__unknown_follow__"
        self.assertNotIn(unknown, follow_values)
        self._write_pack({"plugin": {"follow": unknown}})
        err = main._pin_plugin_error(self.pack, {"follow": unknown})
        self.assertIsNotNone(err)
        self.assertIn("plugin.follow", err)
        self.assertFalse(main._pinned(self.root))


if __name__ == "__main__":
    unittest.main()

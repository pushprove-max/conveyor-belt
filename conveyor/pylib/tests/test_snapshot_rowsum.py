# SPDX-License-Identifier: Apache-2.0
"""Snapshot row and pricing reuse across builds."""
# unit: conveyor/pylib/snapshot/rowsio.py
# unit: conveyor/pylib/snapshot/assemble.py
# unit: conveyor/pylib/snapshot/__main__.py
# unit: conveyor/pylib/cardruns.py
# unit: conveyor/pylib/views.py
# unit: conveyor/pylib/snapshot/release.py
# unit: conveyor/pylib/rowsview.py
import contextlib
import gc
import importlib
import io
import json
import os
import runpy
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
release = importlib.import_module("pylib.snapshot.release")
rowsview = importlib.import_module("pylib.rowsview")

class Checksum(unittest.TestCase):
    def test_driftkey_uses_cksum_only_above_64_kib_and_survives_missing_command(self):
        # The empty cards list and the retried line each add one newline to the key input.
        line = '{"step":"closed","reason":"%s"}'
        reason = "x" * (65536 - len(line % "") - 2)
        with mock.patch.object(subprocess, "run", wraps=subprocess.run) as run:
            self.assertEqual(release.driftkey([], [line % reason]), "3056567350 65536")
            run.assert_not_called()
            large = line % (reason + "x")
            with contextlib.redirect_stderr(io.StringIO()) as err:
                self.assertEqual(release.driftkey([], [large]), "3079955613 65537")
            self.assertEqual(err.getvalue(), "")
            run.assert_called_once()
            self.assertEqual(run.call_args.args[0], ["cksum"])
            run.side_effect = FileNotFoundError("cksum missing")
            with contextlib.redirect_stderr(io.StringIO()) as err:
                self.assertEqual(release.driftkey([], [large]), "3079955613 65537")
            self.assertIn("cksum missing", err.getvalue())


class SnapshotReuse(unittest.TestCase):
    def test_cli_alone_disables_gc(self):
        """Putting the switch inside assemble would disable collection for later daemon requests."""
        assemble = importlib.import_module("pylib.snapshot.assemble")
        with mock.patch.object(gc, "disable") as disable, mock.patch.object(assemble, "main", return_value=0):
            with self.assertRaises(SystemExit):
                runpy.run_module("pylib.snapshot", run_name="__main__")
            disable.assert_called_once_with()

    def test_build_does_not_reparse_copies_refold_retries_or_reprice_each_guard(self):
        asm = importlib.import_module("pylib.tests.asmfix")
        asm.putback(self)
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        st, args = asm.fixture(folder.name)
        cid = "c20261110T000000-ex-7"
        retry = [asm.line(cid, 7, step, f"00:0{i}:00") for i, step in enumerate(("picked", "review", "blocked"))]
        pushed = asm.line(asm.LANDED, 4, "pushed", "03:01:00")
        asm.write(os.path.join(st, "cards.jsonl"), "\n".join([*asm.CARDS, pushed]) + "\n")
        ended = asm.line("c20261110T000000-ex-8", 8, "landed", "00:10:00")
        asm.write(os.path.join(st, "retried.jsonl"), "\n".join(retry) + "\n")
        asm.write(os.path.join(st, "archive", "ended.jsonl"), ended + "\n")
        seats = {n: {"builder": {"model": "claude-unlisted"}} for n in ("4", "5")}
        asm.write(os.path.join(st, "control.json"), json.dumps({"guard": 90, "rules": {"dayusd": 100}, "cards": seats}))
        a = asm.assemble
        reads = dict.fromkeys([*asm.CARDS, pushed, *retry, ended], 0)
        decode = json.loads

        def count(text, *args, **kw):
            if text in reads:
                reads[text] += 1
            return decode(text, *args, **kw)

        with mock.patch.object(a.procs, "dfk", return_value=10 * 1048576), \
                mock.patch.object(a.hostcli, "guardread", return_value=None) as guard, \
                mock.patch.object(a.healthin, "dayspent", wraps=a.healthin.dayspent) as spent, \
                mock.patch.object(gc, "disable") as disable, mock.patch.object(json, "loads", count):
            rc, first, err = asm.run_in(st, args)
            self.assertEqual(rc, 0, err)
            self.assertEqual(reads, dict.fromkeys(reads, 1))
            self.assertGreaterEqual(guard.call_count, 3)
            spent.assert_called_once()
            with mock.patch.object(rowsview, "rows", wraps=rowsview.rows) as fold:
                rc, again, err = asm.run_in(st, args)
            self.assertEqual(rc, 0, err)
            self.assertEqual(reads, dict.fromkeys(reads, 2))
            self.assertEqual(spent.call_count, 2)
            disable.assert_not_called()
            self.assertFalse(any(row["card"] == cid for call in fold.call_args_list for row in call.args[0]))
        self.assertEqual(decode(first)["metrics"]["cards"], decode(again)["metrics"]["cards"])
        # Even a warm export used to rewrite copies for health, tests and retries.
        for folder, _, files in os.walk(st):
            self.assertFalse([n for n in files if n.endswith((".copy", ".rows")) or
                              n.startswith(("cards.jsonl.copy.", "cards.jsonl.cardruns"))], folder)


if __name__ == "__main__":
    unittest.main()

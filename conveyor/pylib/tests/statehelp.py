# SPDX-License-Identifier: Apache-2.0
"""What the unit tests of pylib/state.py share: a card line, the split and grown lines, and a state folder whose call()
runs state.py in this process. No cases of its own. A test file imports it as pylib.tests.statehelp."""
import contextlib
import io
import os
import tempfile
import unittest
from unittest import mock

from .. import state

T = "2026-03-01T00:00:00Z"


def line(step, result="ok", **kw):
    return {"card": "c1", "issue": 1, "step": step, "time": T, "tokens": {"claude": 0, "codex": 0}, "result": result,
            "sha": "", "reason": "", **kw}


SPLIT = line("split", "split", split={
    "hash": "h", "mode": "on", "size": {"areas": 1, "chars": 2, "doneWhen": 3, "files": 4},
    "verdict": "split", "why": "w", "filed": [5], "cards": ["c"], "held": True, "labels": {"c": ["l"]},
    "slices": [{"title": "t", "covers": [1], "dependsOn": [], "doneWhen": ["d"], "files": ["a"]}],
    "forced": True, "resumed": "c0", "answer": "a", "first": {"why": "w0", "answer": "a0"}})
GROWN = line("grown", "kept", grown={
    "files": 9, "limit": 8, "mode": "shadow", "verdict": "keep", "why": "w", "core": ["a"], "after": 2,
    "withdrawn": [], "filed": [], "cards": [], "answer": "",
    "slices": [{"title": "t", "dependsOn": [], "doneWhen": [], "files": ["a"]}]})


class Folder(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.folder = self._tmp.name

    def call(self, *args, data=b""):
        """state.py <folder> <args> in this process, its stdin data: (exit, stdout, stderr). The database connections
        the call opened are closed after it, as its process's end closes them."""
        out, err, dbs, real = io.StringIO(), io.StringIO(), [], state.tables.connect
        with mock.patch.object(state, "stdin", return_value=data), contextlib.redirect_stdout(out), contextlib.redirect_stderr(err), \
                mock.patch.object(state.tables, "connect", side_effect=lambda f: dbs.append(real(f)) or dbs[-1]):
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

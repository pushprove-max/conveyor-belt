# SPDX-License-Identifier: Apache-2.0
"""The Foreman's archive of the DONE items of state.md (conveyor/foreman/archive.py), run in this process with the
drive sync made to fail. Run by conveyor/unit/unit.sh when archive.py or pylib/tables.py changes:
PYTHONPATH=conveyor python3 -S -m unittest, or alone: python3 conveyor/pylib/tests/foreman/test_archive.py."""
# unit: conveyor/foreman/archive.py
# unit: conveyor/pylib/tables.py
import errno
import importlib
import os
import runpy
import shutil
import sys
import tempfile
import unittest
from unittest import mock

CODE = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.realpath(__file__)))))
# Run alone (`python3 <file>`, .conveyor/test-file.sh) the file has no PYTHONPATH: put conveyor/ on the path itself.
if CODE not in sys.path:
    sys.path.insert(0, CODE)
tables = importlib.import_module("pylib.tables")


class SyncFails(unittest.TestCase):
    def test_the_exit_line_names_the_system_error(self):
        # Bug caught: the exit line said only that the archive "could not be synced to disk"; the system error went to
        # a line of its own, and the Foreman's stop and start show only the last line, so ENOTSUP was never shown.
        t = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, t, True)
        st = os.path.join(t, "state.md")
        body = b"- DONE filed #7\n  its note\n- open item\n"
        with open(st, "wb") as f:
            f.write(body)
        refused = OSError(errno.ENOTSUP, os.strerror(errno.ENOTSUP))
        # archive.py appends conveyor/ to sys.path: a copy, so the next test in this process gets the path it had.
        with mock.patch.object(sys, "argv", ["archive.py", st]), mock.patch.object(sys, "path", list(sys.path)), \
                mock.patch.object(tables, "flushed", side_effect=refused), self.assertRaises(SystemExit) as ex:
            runpy.run_path(os.path.join(CODE, "foreman", "archive.py"), run_name="__main__")
        last = str(ex.exception.code).rsplit("\n", 1)[-1]
        self.assertIn(os.strerror(errno.ENOTSUP), last, f"the exit line does not name the system error: {last}")
        with open(st, "rb") as f:
            self.assertEqual(f.read(), body, "state.md lost its DONE items though the archive was not on disk")


if __name__ == "__main__":
    unittest.main()

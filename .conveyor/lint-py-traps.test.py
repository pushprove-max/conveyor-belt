# SPDX-License-Identifier: Apache-2.0
"""The pick decision must use inputs supplied by the record server."""
import io
import os
import runpy
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path

lint = runpy.run_path(str(Path(__file__).with_name("lint-py-traps.py")))["main"]
folder = Path("conveyor/pylib/snapshot/upnext")


class DecisionLint(unittest.TestCase):
    def test_pick_package_passes_with_open_issue_data(self):
        files = list(map(str, folder.rglob("*.py")))
        self.assertTrue(files)
        self.assertEqual(lint(files), 0)

    def test_nested_test_file_cannot_start_processes_use_network_or_open_records(self):
        with tempfile.TemporaryDirectory() as tmp:
            cwd = os.getcwd()
            try:
                os.chdir(tmp)
                source = folder / "nested/test_pick.py"
                source.parent.mkdir(parents=True)
                source.write_text("""import os as host
import re, subprocess as sp
host.system(cmd)
from os import popen as pipe
from http.client import HTTPConnection
import socket as net
open(record)
record.open()
record.read_text()
host.open(record, flags)
import sqlite3 as db
from ...facts import readtext, readjson as load
from ....tables import opened
from ... import facts
from .... import tables
readtext(record)
load(record)
opened(folder, ["cards"])
tables.opened(folder, ["cards"])
facts.lastline(record)
facts.jsonlines(record)
facts.writeatomic(record, data)
db.connect("state.db")
from ...records import ask, landedtsv
landedtsv(f)
ask(folder, [("lines", ["cards"])])
from .... import state as store
import pylib.snapshot.records as records
from ... import lines as rows
from pylib.snapshot import healthlines
from pylib import snapshot as snap
from ... import control
""", encoding="utf-8")
                with redirect_stdout(io.StringIO()) as output:
                    self.assertEqual(lint([str(source)]), 1)
                self.assertEqual([line.split(": ", 1)[0] for line in output.getvalue().splitlines()],
                                 [f"{source}:{i}" for i in [*range(2, 12), 13, *range(15, 25), *range(27, 33)]])
            finally:
                os.chdir(cwd)


if __name__ == "__main__":
    unittest.main()

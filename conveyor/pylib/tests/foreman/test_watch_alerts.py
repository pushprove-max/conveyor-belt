# SPDX-License-Identifier: Apache-2.0
"""pylib/foreman/watch_alerts.py: the values it reads (snapshot/acts.py values(), a number as Num with its text) are
written back as jq writes them, by the project's views.enc() and acts.interp(). Bug it catches: a copy of the JSON
formatter (json.dumps) that turns a number out of a double's range, 1e400, into Infinity, which is not JSON, so the
Board's limit given to the alert rules does not read and a question's line names Infinity. Run by conveyor/unit/unit.sh
when pylib/foreman/watch_alerts.py changes: PYTHONPATH=conveyor python3 -S -m unittest."""
import json
import os
import shutil
import subprocess
import tempfile
import unittest
from unittest import mock

from pylib.foreman import common, watch_alerts


class Numbers(unittest.TestCase):
    def setUp(self):
        self.t = os.path.realpath(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.t, True)
        hostf = common.HOSTF
        self.addCleanup(setattr, common, "HOSTF", hostf)
        common.HOSTF = self.t + "/host.json"

    def write(self, name, text):
        with open(self.t + "/" + name, "w", encoding="utf-8") as f:
            f.write(text)
        return self.t + "/" + name

    def test_board_limit_keeps_number_text(self):
        # Bug caught: the limit 1e400 of the Board's data file written as Infinity, a text the alert rules' jq refuses.
        data = self.write("data.js", 'window.DASH = {"panels": {"health": {"data": {"limit": {"pct": 1e400, "n": 1.50}}},'
                                     ' "metrics": {"data": {"steps": [1e400]}}}};\n')
        self.write("host.json", json.dumps({"foreman": {"board": data}}))
        lims, steps = watch_alerts.board_data()
        self.assertEqual(lims, ['{"pct":1E+400,"n":1.50}'], "the limit is not written as jq -c writes it")
        # steps: one steps array a data file, each written into the rules' input by enc().
        self.assertEqual([watch_alerts.enc(s) for s in steps], ["[1E+400]"])
        # Bug caught: rules() writing the steps into jq's input by a copy of the formatter (json.dumps), as Infinity.
        sent = []

        def run(cmd, **kw):
            sent.append(kw["input"].decode())
            return subprocess.CompletedProcess(cmd, 1, b"", b"")
        with mock.patch.object(watch_alerts.subprocess, "run", run):
            self.assertIsNone(watch_alerts.rules(lims[0], [], steps))
        self.assertEqual(sent, [('{"limit": {"pct":1E+400,"n":1.50}, "needsMax": {"decisions": []}}\n'
                                 '{"metrics":{"steps":[1E+400]}}\n')], "the input the alert rules' jq reads")

    def test_ledger_question_number_keeps_text(self):
        # Bug caught: a question that is the number 1e400 named "alpha: Infinity" in its alert line, not as jq's "\(.)".
        p = self.write("decisions.jsonl", '{"id": 1e400, "askedAt": 1, "question": 1e400}\n')
        self.assertEqual(watch_alerts.ledger_open("alpha", p),
                         [{"id": "alpha-1E+400", "askedAt": 1, "question": "alpha: 1E+400"}])


if __name__ == "__main__":
    unittest.main()

# SPDX-License-Identifier: Apache-2.0
"""pylib/foreman/watch_alerts.py: the values it reads (snapshot/acts.py values(), a number as Num with its text) are
written back as jq writes them, by the project's views.enc() and acts.interp(). Bug it catches: a copy of the JSON
formatter (json.dumps) that turns a number out of a double's range, 1e400, into Infinity, which is not JSON, so the
Board's limit given to the alert rules does not read and a question's line names Infinity. Run by conveyor/unit/unit.sh
when pylib/foreman/watch_alerts.py changes: PYTHONPATH=conveyor python3 -S -m unittest."""
import contextlib
import io
import json
import os
import subprocess
import unittest
from unittest import mock

from pylib.foreman import common, watch_alerts
from pylib.tests import snapfix
from pylib.tests.foreman.common_fixture import Base


class Numbers(Base):
    def setUp(self):
        super().setUp()
        self.setUp_rows()

    def test_board_limit_keeps_number_text(self):
        # Bug caught: the limit 1e400 of the Board's data file written as Infinity, a text the alert rules' jq refuses.
        data = self.t + "/data.js"
        snapfix.write(data, 'window.DASH = {"panels": {"health": {"data": {"limit": {"pct": 1e400, "n": 1.50}}},'
                            ' "metrics": {"data": {"steps": [1e400]}}}};\n')
        snapfix.write(common.HOSTF, json.dumps({"foreman": {"board": data}}))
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
        p = self.t + "/decisions.jsonl"
        snapfix.write(p, '{"id": 1e400, "askedAt": 1, "question": 1e400}\n')
        self.assertEqual(watch_alerts.ledger_open("alpha", p),
                         [{"id": "alpha-1E+400", "askedAt": 1, "question": "alpha: 1E+400"}])

    Q = "How is a bundle made?"

    def setUp_rows(self):
        # The ledger rows of the 2026-12-10 case: a blank picker answer, then the same question asked again.
        self.BLANK = {"id": "bundle-2026-12-10", "askedAt": "2026-12-10T08:05:50Z", "question": self.Q, "answeredAt": None,
                      "answer": None}
        self.AGAIN = {"id": "bundle-again-2026-12-10", "askedAt": "2026-12-10T08:06:10Z", "question": self.Q,
                      "answeredAt": None, "answer": None}
        self.BLANK_OPEN = {"id": "alpha-bundle-2026-12-10", "askedAt": self.BLANK["askedAt"], "question": "alpha: " + self.Q}

    def _open(self, rows):
        p = self.t + "/decisions.jsonl"
        snapfix.write(p, "".join(json.dumps(r) + "\n" for r in rows))
        return watch_alerts.ledger_open("alpha", p)

    def test_blank_answer_asked_again_and_answered_is_not_open(self):
        # Bug caught: a picker answer that came back blank leaves its decision open; the owner answers the same question
        # asked again under another id, and the alert still names the first as waiting on the owner over 1 h.
        rows = [self.BLANK, self.AGAIN, dict(self.AGAIN, answeredAt="2026-12-10T08:06:13Z", answer="By area")]
        self.assertEqual(self._open(rows), [], "a question the owner answered later still waits")

    def test_blank_answer_asked_again_with_options_in_another_order_is_not_open(self):
        # Bug caught: the asked-again check compares the options in their order, so a --reask with the same choices in
        # another order, answered, leaves the blank question open and the alert fires for a question the owner answered.
        blank = dict(self.BLANK, options=["dev", "staging"])
        again = dict(self.AGAIN, options=["staging", "dev"])
        rows = [blank, again, dict(again, answeredAt="2026-12-10T08:06:13Z", answer="dev")]
        self.assertEqual(self._open(rows), [], "the same choices in another order count as another question")

    def test_reasked_question_stays_open_when_the_older_id_is_answered(self):
        # Bug caught: an answer to the older id, given after decision.sh add --reask asked the question again under a
        # new id, closes the new id (its answer time is after the new ask), so the re-asked question gives no alert.
        late = dict(self.BLANK, answeredAt="2026-12-10T08:07:00Z", answer="By area")
        again_open = {"id": "alpha-bundle-again-2026-12-10", "askedAt": self.AGAIN["askedAt"], "question": "alpha: " + self.Q}
        self.assertEqual(self._open([self.BLANK, self.AGAIN, late]), [again_open])

    def test_blank_answer_stays_open_when_the_later_answer_is_reopened(self):
        # Bug caught: an answer row after the blank one closes it although decision.sh reopen later took that answer
        # back (the other id's last row is open again), so the question that waits gives no alert.
        reopened = dict(self.AGAIN, askedAt="2026-12-10T09:00:00Z")
        rows = [self.BLANK, self.AGAIN, dict(self.AGAIN, answeredAt="2026-12-10T08:06:13Z", answer="By area"), reopened]
        again_open = {"id": "alpha-bundle-again-2026-12-10", "askedAt": reopened["askedAt"], "question": "alpha: " + self.Q}
        self.assertEqual(self._open(rows), [self.BLANK_OPEN, again_open])

    def test_blank_answer_stays_open_when_a_correction_keeps_an_older_answer(self):
        # Bug caught: decision.sh answer --correct appends, after the blank row, an answered row that keeps the answeredAt
        # of an answer given before the blank question was asked; that old answer closes the blank one, and the alert
        # for a question that still waits does not fire.
        old = dict(self.AGAIN, askedAt="2026-12-09T07:59:00Z", answeredAt="2026-12-09T08:00:00Z", answer="By file")
        rows = [old, self.BLANK, dict(old, answer="By area", history=[{"answer": "By file", "at": "2026-12-10T08:07:00Z"}])]
        self.assertEqual(self._open(rows), [self.BLANK_OPEN])

    def _foreman_env(self, ledger_rows):
        """A minimal Foreman state folder and host record pointing at alpha, with ledger_rows in alpha's ledger."""
        main = common.CONVEYOR_MAIN
        fd = common.FD
        cfg = self.t + "/cfg"
        snapfix.write(main + "/.conveyor/project.json", "{}\n")
        snapfix.write(main + "/.claude/metrics/decisions.jsonl", "".join(json.dumps(r) + "\n" for r in ledger_rows))
        snapfix.write(cfg + "/conveyor/host.json", json.dumps({"records": [{"repo": "alpha", "main": main}]}))
        os.makedirs(fd + "/pending", exist_ok=True)
        env = {"XDG_CONFIG_HOME": cfg, "CONVEYOR_FOREMAN_DIR": fd, "CONVEYOR_MAIN": main}
        return fd, env

    def test_fresh_and_poll_write_atomically(self):
        # Bug caught: switching watch_alerts.fresh() and watch_alerts.poll() to writeatomic() breaks wake rewriting or
        # alerts-seen.txt persistence, or leaves temporary files behind.
        fd, env = self._foreman_env([dict(self.BLANK, answeredAt="2026-12-10T08:06:13Z", answer="By area")])
        wake = fd + "/pending/20261210T090000Z-1-a.wake"
        snapfix.write(wake, f"{watch_alerts.QLINE}alpha: {self.Q}\nAlert: keep me\n")
        with mock.patch.dict(os.environ, env):
            out = io.StringIO()
            with contextlib.redirect_stdout(out):
                self.assertEqual(watch_alerts.main(["--fresh"]), 0)
            self.assertEqual(out.getvalue().strip(), "0")
            with open(wake, encoding="utf-8") as fh:
                self.assertEqual(fh.read(), "Alert: keep me\n")
            self.assertEqual(os.listdir(fd + "/pending"), ["20261210T090000Z-1-a.wake"])
            # Now an open question past 1 h triggers poll() via --once and writes alerts-seen.txt atomically.
            snapfix.write(self.t + "/alpha/.claude/metrics/decisions.jsonl",
                          json.dumps({"id": "q1", "askedAt": "2020-01-01T00:00:00Z", "question": "Ready?",
                                      "answeredAt": None, "answer": None}) + "\n")
            self.assertEqual(watch_alerts.main(["--once"]), 0)
            with open(fd + "/alerts-seen.txt", encoding="utf-8") as fh:
                self.assertEqual(fh.read(), "question-alpha-q1\n")
            self.assertEqual([n for n in os.listdir(fd) if n.startswith("alerts-seen.txt.")], [])


if __name__ == "__main__":
    unittest.main()

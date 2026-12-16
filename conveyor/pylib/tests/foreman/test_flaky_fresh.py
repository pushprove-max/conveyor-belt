# SPDX-License-Identifier: Apache-2.0
"""pylib/foreman/flaky_fresh.py: rewriting a pending wake's flaky push line as the control record holds its issues
now, via writeatomic(). Run by conveyor/unit/unit.sh when pylib/foreman/flaky_fresh.py changes:
PYTHONPATH=conveyor python3 -S -m unittest conveyor/pylib/tests/foreman/test_flaky_fresh.py."""
import json
import os
import unittest
from unittest import mock

from pylib.foreman import common, flaky_fresh
from pylib.tests import snapfix
from pylib.tests.foreman.common_fixture import Base


class FlakyFresh(Base):
    def test_main_rewrites_released_issue_atomically(self):
        # Bug caught: switching flaky_fresh.main() to writeatomic() drops or misformats a rewritten wake when a held
        # issue is released, or leaves a temporary file in pending/.
        main = common.CONVEYOR_MAIN
        fd = common.FD
        cfg = self.t + "/cfg"
        snapfix.write(main + "/.conveyor/project.json", "{}\n")
        snapfix.write(cfg + "/conveyor/host.json", json.dumps({"records": [{"repo": "alpha", "main": main}]}))
        wake = fd + "/pending/20261210T090000Z-1-a.wake"
        snapfix.write(wake,
                      "Conveyor: alpha: push flaky: #1 #2\n"
                      "alpha: push went on: the pre-push hook failed naming a.test.sh, flaky: passed alone; held for the owner: #1, #2\n")
        env = {"XDG_CONFIG_HOME": cfg, "CONVEYOR_FOREMAN_DIR": fd, "CONVEYOR_MAIN": main,
               "CONVEYOR_FOREMAN_ASK": '[ "$CONVEYOR_CMD" = control ] || exit 3; echo \'{"held":[2]}\''}
        with mock.patch.dict(os.environ, env):
            self.assertEqual(flaky_fresh.main(), 0)
        with open(wake, encoding="utf-8") as fh:
            self.assertEqual(fh.read(),
                             "Conveyor: alpha: push flaky: #1 #2\n"
                             "alpha: push went on: the pre-push hook failed naming a.test.sh, flaky: passed alone; flaky issue: #1; held for the owner: #2\n")
        self.assertEqual(os.listdir(fd + "/pending"), ["20261210T090000Z-1-a.wake"])


if __name__ == "__main__":
    unittest.main()

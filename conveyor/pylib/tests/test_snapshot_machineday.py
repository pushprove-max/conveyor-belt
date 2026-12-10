# SPDX-License-Identifier: Apache-2.0
"""The health part's loop state under the all-projects daily limit (Machine, pylib/snapshot/healthrun.py, with
statenow() and machinedaywhy(), pylib/snapshot/healthin.py). Run by conveyor/unit/unit.sh when a module named below
changes, or from the repository's root: python3 -S -m unittest conveyor/pylib/tests/test_snapshot_machineday.py."""
# unit: conveyor/pylib/snapshot/healthrun.py
# unit: conveyor/pylib/snapshot/healthin.py
import importlib
import os
import sys
import unittest
from unittest import mock

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
healthin = importlib.import_module("pylib.snapshot.healthin")
healthrun = importlib.import_module("pylib.snapshot.healthrun")

WHY = "today's spend of every project, $0.90, is 90% or more of the $1 all-projects daily limit"


class MachineDay(unittest.TestCase):
    def test_the_all_projects_limit_is_read_once(self):
        # Bug it catches: Machine read the all-projects limit three times (statenow() for the state, machinedaywhy()
        # again for its reason, statenow() again for runst). Each read runs `conveyor.sh state-dir` for every other
        # project of the host file. One read now gives the state, the reason and runst.
        day = mock.Mock(return_value=WHY)
        quiet = {k: mock.Mock(return_value=None) for k in ("blocknow", "pushing", "pushlast", "mhost", "guardhold")}
        f = mock.Mock(cards="/nonexistent")
        f.get.return_value = 3
        with mock.patch.multiple(healthin, machinedaywhy=day, loopruns=mock.Mock(return_value=False),
                                 ghok=mock.Mock(return_value=(False, None, None)), **quiet), \
                mock.patch.multiple(healthrun.procs, snaphook=mock.Mock(), dfk=mock.Mock(return_value=None)):
            m = healthrun.Machine(f, {}, None, lambda: None, 0)
        self.assertEqual((m.state, m.why, m.runst), ("paused by all-projects daily limit", WHY, "paused by all-projects daily limit"))
        self.assertEqual(day.call_count, 1, day.call_args_list)


if __name__ == "__main__":
    unittest.main()

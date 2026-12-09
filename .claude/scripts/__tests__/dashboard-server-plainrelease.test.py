# SPDX-License-Identifier: Apache-2.0
"""POST /control's release --plain (Order first's release, parts/rules-produce.js), through dashboard_server.py's
handler in this process (dashboard_handlers.py): the answer is the host's whole output, the engine's line that names the
issues it released and then the record, not the last line alone. The conveyor.sh stub prints a record for each
control call."""
import unittest

import dashboard_handlers as dh
from dashboard_handlers import HM, act, calls, fresh_control


class PlainRelease(unittest.TestCase):
    def setUp(self):
        dh.fresh()
        dh.control_setup()
        self.ct = dh.login(trust=True, label='control-test')[1]

    def test_answer_keeps_the_engine_line(self):
        # Bug it catches: the answer was cut to its last line, the record, so the Board could not read which issues the
        # host released, and Undo of Order first held again an issue another tab had queued meanwhile.
        fresh_control()
        out = dh.ctl(act('release', '--plain', '5', '6'), self.ct)
        self.assertEqual((out.status, out.text, calls()),
                         (200, '{"mode":"run"}\n{"mode":"run"}', f'CONVEYOR_MAIN={HM} control release --plain 5 6\nCONVEYOR_MAIN={HM} control'),
                         f'plain_release_answer_whole: POST /control release --plain 5 6 answered {out!r}, calls {calls()!r}')


if __name__ == '__main__':
    unittest.main()

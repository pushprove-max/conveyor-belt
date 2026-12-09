# SPDX-License-Identifier: Apache-2.0
"""POST /control's refusal of a shape it does not take, through dashboard_server.py's handler in this process
(dashboard_handlers.py): only a survey setting's refusal names what was sent; no other refusal gives the sent text back."""
import unittest

import dashboard_handlers as dh
from dashboard_handlers import act, calls, fresh_control


class Refusal(unittest.TestCase):
    def setUp(self):
        dh.fresh()
        dh.control_setup()
        self.ct = dh.login(trust=True, label='control-test')[1]

    def test_other_refusal_gives_no_sent_text_back(self):
        # Bug it catches: every refusal gave the sent action and arguments back, so a refused preset import holding a
        # dependency cycle line came back as that line, and the Board's refusal() said it as the host's own cycle.
        fresh_control()
        said = '#12 depending on #15 would make a dependency cycle (#12, #15)'
        out = dh.ctl(act('preset', 'save', '--what', said), self.ct)
        self.assertEqual((out.status, calls()), (400, ''), f'refusal_no_echo: POST /control preset save --what <cycle line> answered {out!r}, calls {calls()!r}')
        self.assertNotIn('dependency cycle', out.text, f'refusal_no_echo: POST /control preset save --what <cycle line> answered {out!r}')

    def test_survey_refusal_gives_no_long_value_back(self):
        # Bug it catches: a survey setting's refusal gave back a value of any text, the same cycle line among them.
        fresh_control()
        out = dh.ctl(act('test-settings', 'survey', '#12 depending on #15 would make a dependency cycle (#12, #15)'), self.ct)
        self.assertEqual(out.status, 400, f'survey_no_echo: POST /control test-settings survey <cycle line> answered {out!r}')
        self.assertIn('["survey", "that value"]', out.text, f'survey_no_echo: POST /control test-settings survey <cycle line> answered {out!r}')


if __name__ == '__main__':
    unittest.main()

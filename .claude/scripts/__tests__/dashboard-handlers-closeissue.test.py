# SPDX-License-Identifier: Apache-2.0
"""POST /control close-issue, the Queue page's Close issue, through dashboard_server.py's handler in this process
(dashboard_handlers.py): for one issue, the engine's shut when a card of it waits or runs, then the issue closed on
GitHub with the comment "Closed from the Board by the owner.". The host's conveyor.sh and gh are stubs that record
their calls, so each case checks what the host would run and what the page is told."""
import os
import unittest

import dashboard_handlers as dh
from dashboard_handlers import HM, F, act, calls, fresh_control

CLOSE = 'issue close 13 --comment Closed from the Board by the owner.'
# The close as gh got it, one argument an item: the comment must reach gh as one argument, which gh-calls cannot show.
CLOSE_ARGV = ['issue', 'close', '13', '--comment', 'Closed from the Board by the owner.']


class CloseIssue(unittest.TestCase):
    def setUp(self):
        dh.fresh()
        dh.control_setup()
        fresh_control()
        self.jar = dh.login(trust=True, label='close-issue-test')[1]

    def f(self, name):
        return dh.read(os.path.join(F, name)).rstrip('\n')

    def close(self, *args):
        self.out = dh.ctl(act('close-issue', *args), self.jar)
        return self.out.status

    def gh_argv(self):
        return dh.read(os.path.join(F, 'gh-argv')).split('\0')[:-1]

    # Bug it catches: a card that waits or runs is left on the belt when its issue is closed (it could build and land
    # after the close), or the close comes first, so a running card lands on a closed issue, or the close has no
    # comment, or its comment reaches gh split in words (gh takes only the first as the comment).
    def test_waiting_card_is_shut_then_issue_closed_with_comment(self):
        self.assertEqual(self.close('13'), 200, f'POST /control close-issue 13 answered {self.out!r}')
        self.assertEqual(calls(), f'CONVEYOR_MAIN={HM} shut 13', 'close-issue 13: the engine was not asked to shut the card')
        self.assertEqual(self.f('shut-saw'), '', 'close-issue 13: the issue was closed before its card was shut')
        self.assertEqual((self.f('gh-writes'), self.f('gh-calls')), (CLOSE, CLOSE), 'close-issue 13: no close with its comment through gh-write')
        self.assertEqual(self.gh_argv(), CLOSE_ARGV, 'close-issue 13: gh did not get the comment as one argument')
        self.assertIn('issue #13 closed on GitHub, after its card was shut', self.out.text, 'close-issue 13: the reply does not say the issue was closed after its card was shut')

    # Bug it catches: an issue with no card (shut exits 4, nothing to shut) is taken as a failure, so it is never closed,
    # or the reply is shut's "nothing changed" though the issue was closed.
    def test_issue_with_no_card_is_closed_alone(self):
        dh.write(os.path.join(F, 'shut-none'), '\n')
        self.assertEqual(self.close('13'), 200, f'POST /control close-issue 13 with no card answered {self.out!r}')
        self.assertEqual((self.f('gh-writes'), self.f('gh-calls')), (CLOSE, CLOSE), 'close-issue 13 with no card: the issue was not closed')
        self.assertEqual(self.gh_argv(), CLOSE_ARGV, 'close-issue 13 with no card: gh did not get the comment as one argument')
        self.assertIn('issue #13 closed on GitHub', self.out.text, 'close-issue 13 with no card: the reply does not say the issue was closed')
        self.assertNotIn('nothing changed', self.out.text, 'close-issue 13 with no card: the reply says nothing changed after the close')
        self.assertNotIn('card was shut', self.out.text, 'close-issue 13 with no card: the reply says a card was shut')

    # Bug it catches: an open issue whose card landed, or whose card the owner shut already, is refused (shut exits 4 for
    # each, with no card open), so the owner cannot close it from the Board. The words are shut.sh's.
    def test_issue_whose_card_landed_or_was_shut_is_closed(self):
        for why in ('has a card that landed, or that closed it as already fixed',
                    'has a card that was shut already: `conveyor.sh retry 13` takes it again'):
            with self.subTest(why=why):
                fresh_control()
                dh.write(os.path.join(F, 'shut-why'), why + '\n')
                self.assertEqual(self.close('13'), 200, f'POST /control close-issue 13, shut saying {why!r}, answered {self.out!r}')
                self.assertEqual(self.gh_argv(), CLOSE_ARGV, f'close-issue 13, shut saying {why!r}: the issue was not closed with its comment')

    # Bug it catches: shut leaves a card in its land step or filing issues running and exits 4, as it does with no card;
    # taken as no card, the issue is closed while the card still lands on it or files its follow-ups.
    def test_card_shut_leaves_running_refuses_the_close(self):
        dh.write(os.path.join(F, 'shut-why'), 'has no open card that shut can stop and no blocked card\n')
        self.assertEqual(self.close('13'), 409, f'POST /control close-issue 13 with a landing card answered {self.out!r}')
        self.assertEqual((self.f('gh-writes'), self.f('gh-calls')), ('', ''), 'close-issue 13 with a landing card: the issue was closed')
        self.assertIn('no open card that shut can stop', self.out.text, 'close-issue 13 with a landing card: the reply does not say why')

    # Bug it catches: GitHub refuses the close and the route answers 200, so the page says the issue was closed, or
    # answers with no reason, so the owner cannot tell why it stayed open.
    def test_github_refusal_is_answered_with_its_reason(self):
        dh.write(os.path.join(F, 'gh-fails'), '\n')
        self.assertEqual(self.close('13'), 409, f'POST /control close-issue 13 with GitHub failing answered {self.out!r}')
        self.assertIn('Resource not accessible by integration (closeIssue)', self.out.text,
                      'close-issue 13 with GitHub failing: the reply does not give the reason GitHub gave')

    # Bug it catches: the route's check lets through a body of another shape (a card id, two issues, no issue), which
    # the host would run; each is refused with nothing run.
    def test_other_shapes_are_refused(self):
        for args in ((), ('13', '14'), ('c20261115T120000-sample-12',), ('0',), ('13; true',)):
            with self.subTest(args=args):
                fresh_control()
                self.assertEqual(self.close(*args), 400, f'POST /control close-issue {args} answered {self.out!r}')
                self.assertEqual((calls(), self.f('gh-calls')), ('', ''), f'close-issue {args}: the host ran something')


if __name__ == '__main__':
    unittest.main()

# SPDX-License-Identifier: Apache-2.0
"""POST /control and POST /machine steer the loop from the Board, through dashboard_server.py's handler in this
process (dashboard_handlers.py). The host is the one conveyor/host.json names, at its ssh target; the ssh stub runs
the command here, where the host's conveyor.sh and gh record their arguments. So each case checks the command the
host would run, quoting included, and that a refused request runs nothing."""
import datetime
import json
import os
import re
import threading
import time
import types
import unittest
import zoneinfo
from unittest import mock

import dashboard_handlers as dh
from dashboard_handlers import HM, OM, F, U, act, calls, ds, fresh_control

# Each action of `conveyor.sh control` the Board sends reaches that command, on host.json's main, over ssh.
# #1621: Push after a combined test run (pushbatchwhen, pushbatchtests) was refused as no rule. #1823: the rule Serena
# (serena=<roles>|off) was refused. Bug: antigravity as the builder, reviewer, judge or Tests seat was refused.
# #1789: the setup's save of every rule it asks, over 40, was refused. A card id in the pinned order was refused, so the
# Board could not move or unpin it; the Undo of a pin change sends the pins it was worked out from (order --was).
# Bug: Start now on a card with no GitHub issue (now <card id>, as `conveyor.sh control now` takes it) was refused.
ACTIONS = (
    'rules P1=off followups=on area:infra=on', 'rules P3=off', 'rules P3=on', 'rules team/billing=off', 'rules visible=off',
    'rules visible=on', 'rules lint=off', 'rules lint=on', 'rules split=shadow', 'rules split=on', 'rules pick=shadow',
    'rules pushbatchwhen=3', 'rules pushbatchwhen=02:30', 'rules pushbatchtests=all', 'model claude claude-opus-5-5 high',
    'model claude claude-opus-5-5', 'model default', 'reviewer codex gpt-6.1-sol low', 'reviewer default', 'start held', 'start queue',
    'reviewer opencode openrouter/vendor/model-1:free high', 'judge opencode openrouter/vendor/model-1', 'model claude opus[1m]',
    'model codex gpt-6.1-sol', 'model antigravity gem-1 high', 'reviewer antigravity gem-1', 'judge antigravity gem-1 high',
    'tests antigravity gem-1 low', 'judge on', 'judge off', 'judge claude claude-opus-5-5 high', 'judge default',
    'judge always security data', 'judge always', 'judge rare P2 P3', 'judge rare none', 'rules serena=build,fix,testfix',
    'rules serena=review', 'rules serena=off', 'account second', 'account default', 'account', 'review-account first',
    'review-account', 'dep-guard off', 'dep-guard on', 'push-check off', 'push-check on', 'push-check default', 'force 12', 'now 12',
    'now c20261115T120000-sample-0', 'now c20261115T120000-sample-12',
    'land-as pr', 'land-as main', 'land-as default', 'pr-merge idle', 'pr-merge release', 'pr-merge button', 'pr-merge default',
    'onboarded build review-account dep-guard', 'onboarded ' + ' '.join(f'r{i}' for i in range(1, 61)),
    'pause', 'resume', 'stop', 'cap 3', 'cap 9', 'cap 100', 'cap off', 'guard 90', 'guard off', 'atonce 3', 'atonce 999',
    # Bug: the Queue page's Select bar could not hold or release a follow-up card with no GitHub issue (its card id).
    'hold c20261101T000001-x-0', 'release c20261101T000001-x-0',
    'hold 12 13', 'release 12', 'order 13 12', 'order', 'unpin 13', 'order 13 c20261101T000001-x-0', 'unpin c20261101T000001-x-0',
    'order --was ["13","c20261101T000001-x-0"] 12 13', 'order --was [] 13', 'suite-mode serial', 'suite-mode parallel',
    # The release suite machine's rule: each form the Rules row sends reaches it as sent (bug: refused as a Bad Request).
    'suite-machine local', 'suite-machine devbox', 'suite-machine devbox --size 8x16', 'suite-machine devbox --box hand-made',
    'suite-machine devbox --size 4x8 --box hand-made --setup-at 2026-11-20T15:04:00Z',
    'suite-machine devbox --size 4x8 --setup-at 2026-11-20T15:04:00Z', 'suite-machine ssh me@box.example.com',
    'suite-machine ssh box.example.com --dir ~/suite', 'suite-machine ssh box --dir /srv/suite',
    # The Board's "Depends on…": depends <issue> add|remove with 1 to 20 issues, as sent (its refusals are the host's).
    'depends 12 add 7', 'depends 12 remove 7', 'depends 12 add ' + ' '.join(map(str, range(1, 21))))


def nums(a, b):
    return map(str, range(a, b + 1))


# An unknown action, a bad value, or a body of another shape: 400, and nothing reaches the host.
BAD = (
    act('frob'), act('pause;rm'), act('pause', 'now'), act('cap', '101'), act('cap', '0'), act('cap', '08'), act('cap'), act('guard', '0'),
    act('guard', '101'), act('hold'), act('hold', 'x'), act('hold', '12; rm -rf /'), act('hold', '012'), act('release', '-1'),
    act('order', '12', '$(id)'), act('rules', 'serena=deploy'), act('rules', 'serena=build,'), act('rules', 'serena=build;id'),
    act('start'), act('start', 'maybe'), act('start', 'held', 'queue'), act('start', 'held;id'), act('rules'), act('rules', 'P4=off'),
    act('rules', 'P1=maybe'), act('rules', 'area:a b=off'), act('rules', 'split=maybe'), act('rules', 'pick=maybe'),
    act('rules', 'split=on;id'), act('model'), act('model', '--help'), act('model', 'claude', 'm', 'bogus'), act('model', 'default', 'high'),
    act('model', 'claude', 'm', 'high', 'x'), act('reviewer', 'codex', 'm;id'), act('model', 'claude-opus-5-5'),
    act('model', 'claude-opus-5-5', 'high'), act('model', 'nosuch', 'm'), act('model', 'claude', '--help'), act('model', 'claude', ''),
    act('reviewer', 'opencode', 'openrouter/m;id'), act('reviewer', 'opencode', '/m'), act('judge', 'opencode', 'p/m $(id)'),
    act('judge', 'opencode', 'p/m x'), act('judge'), act('judge', 'on', 'off'), act('judge', 'always', 'a b'), act('judge', 'always', 'x;id'),
    act('judge', 'always', '-x'), act('judge', 'always', *nums(1, 21)), act('judge', 'rare'), act('judge', 'rare', 'P4'),
    act('judge', 'rare', 'p3'), act('judge', 'rare', 'none', 'P3'), act('judge', 'rare', 'P3;id'), act('judge', 'claude', 'm', 'bogus'),
    act('account', 'a', 'b'), act('account', 'a;id'), act('account', '-x'), act('review-account', ''), act('dep-guard'),
    act('dep-guard', 'maybe'), act('dep-guard', 'on', 'off'), act('push-check'), act('push-check', 'maybe'), act('push-check', 'on', 'off'),
    act('force'), act('force', 'x'), act('force', '12', '13'), act('force', '12;id'), act('now'), act('now', 'x'), act('now', '012'), act('now', '12', '13'), act('now', '12;id'),
    act('now', 'c20261115T120000-sample-0;id'), act('now', 'c20261115T120000-'), act('now', 'c20261115T120000-sample-0', 'c20261115T120000-sample-1'),
    act('now', '12', 'c20261115T120000-sample-0'), act('force', 'c20261115T120000-sample-0'), act('land-as'), act('land-as', 'branch'),
    act('land-as', 'main', 'pr'), act('pr-merge'), act('pr-merge', 'never'), act('pr-merge', 'idle', 'button'), act('onboarded'),
    act('onboarded', 'Build'), act('onboarded', 'build;id'), act('onboarded', '-x'), act('onboarded', *(f'r{i}' for i in range(1, 102))),
    act('approve'), act('approve', '12', 'a', 'b'), act('retry', 'x'), act('retry', '12', '13'), act('retry', 'x', '--fresh'),
    act('retry', '12', '--hold'), act('retry', 'c20261115T120000-sample-12', '--fresh'), act('unblock'), act('unblock', 'x'),
    act('unblock', '12', '--hold'), act('decide'), act('decide', 'c20261115T120000-sample-12'), act('decide', '12', '1'),
    act('decide', 'c20261115T120000-sample-12', '0'), act('decide', 'c20261115T120000-sample-12', '5'), act('decide', 'c20261115T120000-sample-12', '1;id'),
    act('decide', 'c20261115T120000-sample-12', '1', '2'), act('decide', 'c20261115T120000-sample-12', '1'), act('decide', 'c20261115T120000-sample-12', '1', '--asked', '2026-11-15T12:01:00'),
    act('decide', 'c20261115T120000-sample-12', '1', '--asked', '2026-11-15T12:01:00Z', 'x'), act('decide', 'c20261115T120000-sample-12', '1', '--at', '2026-11-15T12:01:00Z'),
    act('close'), act('close', 'x'), act('close', '012'), act('close', '12;id'), act('close', '12', '13'),
    act('decline', ''), act('approve', 'x', 'why'), act('build'), act('build', '12'), act('build', 'd0123456789ab;id'),
    act('build', 'd0123456789ab', 'd0123456789ab'), act('approve', '12', ''), act('approve', '12', ' padded'),
    act('decline', '12', 'two\nlines'), act('decline', '12', 'x' * 301), act('unlabel', '12'), act('unlabel', 'x', 'backlog'),
    act('unlabel', '12', '.x'), act('unlabel', '12', 'a b'), act('unlabel', '12', 'backlog;id'), act('unlabel', '12', 'a', 'b', 'c', 'd', 'e', 'f'),
    act('depends'), act('depends', '12'), act('depends', '12', 'add'), act('depends', '12', 'drop', '7'), act('depends', '12', 'ADD', '7'),
    act('depends', 'x', 'add', '7'), act('depends', '012', 'add', '7'), act('depends', '12', 'add', '07'), act('depends', '12', 'remove', '7;id'),
    act('depends', '12', 'add', '7', '-x'), act('depends', 'add', '12', '7'), act('depends', '12', 'add', *nums(1, 21)), act('suite-machine'),
    act('suite-machine', 'frob'), act('suite-machine', 'local', 'now'), act('suite-machine', 'devbox', '4x8'),
    act('suite-machine', 'devbox', '--size'), act('suite-machine', 'devbox', '--size', '4x8;id'), act('suite-machine', 'devbox', '--box'),
    act('suite-machine', 'devbox', '--box', 'a;id'), act('suite-machine', 'devbox', '--box', '-x'),
    act('suite-machine', 'devbox', '--box', 'a', '--box', 'b'), act('suite-machine', 'devbox', '--box', 'a', '--setup-at', '2026-11-20T15:04:00Z'),
    act('suite-machine', 'devbox', '--size', '4x8', 'x'), act('suite-machine', 'devbox', '--size', '4x8', '--setup-at'),
    act('suite-machine', 'devbox', '--size', '4x8', '--setup-at', 'yesterday'),
    act('suite-machine', 'devbox', '--size', '4x8', '--setup-at', '2026-11-20T15:04:00Z;id'),
    act('suite-machine', 'devbox', '--size', '4x8', '--since', '2026-11-20T15:04:00Z'), act('suite-machine', 'ssh'),
    act('suite-machine', 'ssh', '-oProxyCommand=id'), act('suite-machine', 'ssh', 'a b'), act('suite-machine', 'ssh', 'box', '--dir'),
    act('suite-machine', 'ssh', 'box', 'dir', '/x'), act('suite-machine', 'ssh', 'box', '--dir', 'rel/x'),
    act('suite-machine', 'ssh', 'box', '--dir', '~other'), act('suite-machine', 'ssh', 'box', '--dir', '/x;id'),
    act('suite-machine', 'ssh', 'box', '--dir', '/a\nb'), act('suite-machine-check', 'now'), act('suite-mode'), act('suite-mode', 'frob'),
    act('suite-mode', 'Parallel'), act('suite-mode', 'serial', 'parallel'), act('order', '--was'), act('order', '--was', '["13"]'),
    act('order', '--was', 'not json', '13'), act('order', '--was', '[13]', '13'), act('order', '--was', '["x"]', '13'),
    act('order', '--was', '{"order":[]}', '13'), act('order', '--was', '["13"]', 'x'), act('order', '13', '--was', '["13"]'),
    act('order', '--was', json.dumps([str(i) for i in range(1, 502)], separators=(',', ':')), '13'),
    '{"action":"hold","args":[12]}', '{"action":"pause"}', '{"action":"pause","args":[],"extra":1}', '{"action":["pause"],"args":[]}',
    '[]', 'not json')
C0 = 'c20261128T000000-main-0'


def pin_day(test, day):
    """The handler's clock held at 22:00 Eastern of day (year, month, day) for the test: each request reads the date
    again, so a run across midnight would write another day than the line the test built before it. At 22:00 Eastern
    it is the next day in UTC, so a handler that dates the line in UTC, not Eastern, writes the wrong day: at noon the
    two dates were the same and that change passed."""
    class Evening(datetime.datetime):
        @classmethod
        def now(cls, tz=None):
            return datetime.datetime(*day, 22, tzinfo=zoneinfo.ZoneInfo('America/New_York')).astimezone(tz)
    clock = {k: getattr(datetime, k) for k in dir(datetime) if not k.startswith('__')}
    clock['datetime'] = Evening
    patch = mock.patch.object(ds, 'datetime', types.SimpleNamespace(**clock))
    patch.start()
    test.addCleanup(patch.stop)


class Control(unittest.TestCase):
    def setUp(self):
        dh.fresh()
        dh.control_setup()
        self.ct = dh.login(trust=True, label='control-test')[1]

    def ctl(self, body, jar=None, origin=U, ctype=dh.J):
        self.out = dh.ctl(body, self.ct if jar is None else jar, origin, ctype)
        return self.out.status

    def mctl(self, body, jar=None, origin=U):
        self.out = dh.ctl(body, self.ct if jar is None else jar, origin, path='/machine')
        return self.out.status

    def f(self, name):
        return dh.read(os.path.join(F, name)).rstrip('\n')

    def put(self, name, text=''):
        dh.write(os.path.join(F, name), text + '\n')

    def runs(self, want, body, case, status=200, **k):
        """body answers status, and the host ran want (its calls, one a line); a fresh host for each."""
        fresh_control()
        got = self.ctl(body, **k)
        self.assertEqual((got, calls()), (status, want), f'{case}: POST /control {body} answered {self.out!r}')

    def refused(self, bodies, case, status=400, text=None):
        for b in bodies:
            with self.subTest(body=b):
                fresh_control()
                self.assertEqual(self.ctl(b), status, f'{case}: POST /control {b} answered {self.out!r}')
                if text:
                    self.assertIn(text, self.out.text, case)
                self.assertEqual((calls(), self.f('ssh-calls'), self.f('gh-writes')), ('', '', ''), f'{case}: {b} ran something')

    def test_control_action_reaches_its_command(self):
        for a in ACTIONS:
            with self.subTest(action=a):
                # An action prints one line, so the page's record comes from `control` after it (bug: the Board read
                # the action's one line as the record); depends prints its own answer and is not followed.
                then = '' if a.startswith('depends ') else f'\nCONVEYOR_MAIN={HM} control'
                self.runs(f'CONVEYOR_MAIN={HM} control {a}{then}', act(*a.split()), 'control_action_reaches_its_command')
                self.assertTrue(self.f('ssh-calls').startswith('-o BatchMode=yes -o ConnectTimeout=5 user@buildhost bash -c '),
                                f"control_action_reaches_its_command: {a} over {self.f('ssh-calls')}")
        self.assertIn('dashboard: control model default by max from 127.0.0.1', dh.LOG.getvalue(), 'control_is_logged')

    def test_suite_machine_check(self):
        # Check the box answers the check's JSON line, with 200, though the check exits 1 for a missing tool; a check
        # with no output answers its error. Bug: a missing tool's check answered as a failed action.
        self.runs(f'CONVEYOR_MAIN={HM} suite-machine check --json', act('suite-machine-check'), 'suite_machine_check_answers_its_lines')
        j = self.out.json()
        self.assertEqual((j['ok'], j['needs'][0]['need'], j['slots']), (False, 'jq', 3), 'suite_machine_check_answers_its_lines')
        fresh_control()
        self.put('conveyor-refuse', 'the control record cannot be read')
        self.assertEqual(self.ctl(act('suite-machine-check')), 409, 'suite_machine_check_without_lines_answers_its_error')
        self.assertIn('cannot be read', self.out.text)

    def test_machine(self):
        # POST /machine pauses or resumes the whole machine: `conveyor.sh machine pause|resume` on the host's main. It
        # names no project, and a project's action is never taken without its project.
        for a in ('pause', 'resume'):
            fresh_control()
            self.assertEqual((self.mctl({'action': a}), calls()), (200, f'CONVEYOR_MAIN={HM} machine {a}'), 'machine_action_reaches_its_command')
            self.assertTrue(self.f('ssh-calls').startswith('-o BatchMode=yes -o ConnectTimeout=5 user@buildhost bash -c '))
            self.assertIn("the machine's Conveyor: " + a, self.out.text)
        self.assertIn('dashboard: control machine resume by max from 127.0.0.1', dh.LOG.getvalue(), 'machine_control_is_logged')
        g = dh.last_row(dh.RULINGS)
        self.assertEqual((g['question'], g['user']), ('Board control: machine resume', 'max'), 'machine_control_names_its_user')
        # Anything but the one action alone is refused: a project, arguments, another action, a value; a load limit
        # (issue 346: removed), a valid one included.
        for b in ('{"action":"pause","repo":"sample"}', '{"action":"pause","args":[]}', '{"action":"stop"}', '{"action":"cap"}', '{}',
                  '["pause"]', '{"action":"load","value":"20"}', '{"action":"load","value":"off"}', '{"action":"pause","value":"20"}'):
            fresh_control()
            self.assertEqual((self.mctl(b), calls(), self.f('ssh-calls')), (400, '', ''), f'machine_takes_pause_or_resume_alone: {b}')
        # The All projects panel's Save: {action: daylimit, usd} runs `conveyor.sh machine daylimit <usd>`. Bug it
        # catches: the limit sent to the host as another action, or with no value, so the host file never changes.
        for u in (800, 'off'):
            fresh_control()
            self.assertEqual((self.mctl({'action': 'daylimit', 'usd': u}), calls()), (200, f'CONVEYOR_MAIN={HM} machine daylimit {u}'),
                             f'machine_daylimit_reaches_its_command: usd {u!r}')
        self.assertIn('dashboard: control machine daylimit off by max from 127.0.0.1', dh.LOG.getvalue(), 'machine_daylimit_is_logged')
        # Bug it catches: a value the command refuses (or a shape it cannot read) sent to the host anyway: 0 and over
        # 100000, a text of digits, a fraction, a bool, no usd, and a usd on another action.
        for b in ('{"action":"daylimit","usd":0}', '{"action":"daylimit","usd":100001}', '{"action":"daylimit","usd":"800"}',
                  '{"action":"daylimit","usd":1.5}', '{"action":"daylimit","usd":true}', '{"action":"daylimit"}',
                  '{"action":"pause","usd":800}', '{"action":"daylimit","usd":800,"repo":"sample"}'):
            fresh_control()
            self.assertEqual((self.mctl(b), calls(), self.f('ssh-calls')), (400, '', ''), f'machine_daylimit_takes_whole_dollars_or_off: {b}')
        # A project's action with no project is refused, never taken as the machine's or as main's.
        self.refused(('{"action":"pause","args":[]}', '{"action":"hold","args":["12"]}', '{"action":"cap","args":["3"]}',
                      '{"action":"machine","args":["pause"],"repo":"sample"}'), 'project_action_needs_its_project')
        fresh_control()
        self.assertEqual((self.mctl({'action': 'pause'}, dh.Jar()), self.mctl({'action': 'pause'}, origin='https://evil.example'), calls()),
                         (401, 403, ''), 'machine_control_needs_the_login_and_the_page')

    def test_control_start_outwaits_its_lookup(self):
        # Control start may wait on conveyor.sh's own `timeout N gh issue list`, so POST /control must wait longer than
        # N for start, or a slow GitHub turns a change that was made into a 504.
        src = dh.read(os.path.join(dh.ROOT, 'conveyor', 'lib', 'control.sh'))
        block = re.search(r'^    start\) .*?;;$', src, re.DOTALL | re.MULTILINE).group(0)
        lookup = int(re.search(r'timeout (\d+) gh issue list', block).group(1))
        # The wait POST /control gives the host's run, as the handler passes it: a Start sent with a shorter one fails
        # here though the table still names a longer one.
        waits, real = [], ds.run_script

        def timed(args, timeout, env=None):
            waits.append(timeout)
            return real(args, timeout, env)
        fresh_control()
        with mock.patch.object(ds, 'run_script', timed):
            self.assertEqual(self.ctl(act('start', 'held')), 200, f'control_start_outwaits_its_lookup: {self.out!r}')
        self.assertEqual(calls(), f'CONVEYOR_MAIN={HM} control start held\nCONVEYOR_MAIN={HM} control',
                         'control_start_outwaits_its_lookup: the start, then the read of the record, did not reach the host')
        # The wait less the card records lock's allowance (LOCK_WAIT, spent before the start runs) must still outlast the
        # lookup: the whole wait outlasted it with no start entry at all (30 s + 70 s).
        self.assertTrue(waits and min(waits) - ds.LOCK_WAIT > lookup,
                        f'control_start_outwaits_its_lookup: POST /control start waited {waits} s, {ds.LOCK_WAIT} s of it for the lock, the lookup {lookup} s')

    def test_answer_says_when(self):
        # The answer says when it was in (this machine's clock, whole seconds rounded up), so the Board can tell a
        # snapshot read before the change from one read after it; a Merge GitHub took too (#1932).
        for body in (act('cap', '4'), act('merge-pr', '7')):
            fresh_control()
            t0 = int(time.time())
            self.assertEqual(self.ctl(body), 200)
            at = self.out.headers.get('X-Answered-At') or ''
            self.assertTrue(at.isdigit() and t0 <= int(at) <= time.time() + 1, f'control_answer_says_when: {body} answered X-Answered-At {at!r}')

    def test_retry_unblock_depends(self):
        self.runs(f'CONVEYOR_MAIN={HM} retry 13', act('retry', '13'), 'retry_reaches_conveyor_retry')
        self.assertIn('can be picked again', self.out.text)
        # A blocked card's Hold and its Fix that drops the kept work.
        self.runs(f'CONVEYOR_MAIN={HM} unblock 13 --hold', act('unblock', '13'), 'unblock_reaches_conveyor_unblock_hold')
        self.runs(f'CONVEYOR_MAIN={HM} retry 13 --fresh', act('retry', '13', '--fresh'), 'retry_fresh_reaches_conveyor_retry')
        # A blocked main-red fix card has no issue (issue 0): Retry and Close take its card id, and Close closes no issue.
        self.runs(f'CONVEYOR_MAIN={HM} retry c20261115T120000-sample-0', act('retry', 'c20261115T120000-sample-0'), 'retry_takes_a_main_red_card_id')
        self.runs(f'CONVEYOR_MAIN={HM} shut c20261115T120000-sample-0', act('close', 'c20261115T120000-sample-0'), 'close_shuts_a_main_red_card_by_its_id')
        self.assertEqual(self.f('gh-calls'), '', 'close_shuts_a_main_red_card_by_its_id: gh ran')
        self.runs('', act('retry', 'c20261115T120000-sample-12'), 'retry_refuses_a_card_id_of_an_issue', 400)
        fresh_control()
        self.assertEqual((self.ctl(act('retry', '13'), dh.Jar()), self.ctl(act('close', '13'), dh.Jar()), calls(), self.f('gh-calls')),
                         (401, 401, '', ''), 'retry_and_close_need_the_login')

    # Bug it catches: the option buttons of a card's decision on Needs you had no command, so the owner could answer only
    # with conveyor.sh decide on the host. An option is the card id, its number and --asked the time of the question the
    # button shows, as `conveyor.sh decide` takes them: with that time it refuses a question the card no longer asks.
    def test_decide(self):
        self.runs(f'CONVEYOR_MAIN={HM} decide c20261115T120000-sample-12 2 --asked 2026-11-15T12:01:00Z',
                  act('decide', 'c20261115T120000-sample-12', '2', '--asked', '2026-11-15T12:01:00Z'), 'decide_reaches_conveyor_decide')

    def test_close(self):
        # Close on a blocked card of Needs you: its issue is closed through the host's gh-write (the privacy gate), with
        # the comment, then its card shut at once with --closed (#1635), so it leaves Needs you though the loop is stopped.
        self.runs(f'CONVEYOR_MAIN={HM} shut 13 --closed', act('close', '13'), 'close_reaches_gh_write_issue_close')
        self.assertEqual((self.f('gh-writes'), self.f('gh-calls'), self.f('gh-pwd')),
                         ("issue close 13 --comment Closed from the Board's Needs you list.",) * 2 + (HM,), 'close_reaches_gh_write_issue_close')
        self.assertIn('issue #13 was closed', self.out.text)
        # A pipeline change held there has no card, so shut exits 4 (#1030): no failure. A shut that failed (exit 3), or
        # could not lock its records (exit 1, R115), is shown.
        fresh_control()
        self.put('shut-none')
        self.assertEqual((self.ctl(act('close', '41')), calls()), (200, f'CONVEYOR_MAIN={HM} shut 41 --closed'), 'close_of_an_issue_with_no_card_is_no_failure')
        for flag, case in (('shut-fails', 'close_shows_a_shut_that_failed'), ('shut-unlocked', 'close_shows_a_shut_that_could_not_lock')):
            fresh_control()
            self.put(flag)
            self.assertNotEqual(self.ctl(act('close', '13')), 200, f'{case}: {self.out!r}')

    # Bug it catches: a card on the belt had no button to end its Test step, stop it or start it over, so the owner ran
    # skip-tests, shut and retry --fresh on the host. Each button sends the card id alone and reaches its commands in
    # order; Start over retries no card that its shut did not stop, and a body of another shape runs nothing. Start over
    # retries a GitHub issue's card by its issue, as retry takes it (retry <card id> refuses that card: it did not
    # restart), and a card with no GitHub issue (issue 0) by its card id.
    def test_card_buttons_on_the_belt(self):
        c, c0 = 'c20261115T120000-sample-12', 'c20261115T120000-sample-0'
        for action, card, want in (('skip-tests-land', c, f'skip-tests {c} land'), ('skip-tests-fix', c, f'skip-tests {c} fix'), ('stop-card', c, f'shut {c}'),
                                   ('start-over', c, f'shut {c}\nCONVEYOR_MAIN={HM} retry 12 --fresh'),
                                   ('start-over', c0, f'shut {c0}\nCONVEYOR_MAIN={HM} retry {c0} --fresh')):
            self.runs(f'CONVEYOR_MAIN={HM} {want}', act(action, card), f'{action}_{card}_reaches_its_commands')
        fresh_control()
        self.put('shut-fails')
        self.assertEqual((self.ctl(act('start-over', c)) != 200, calls()), (True, f'CONVEYOR_MAIN={HM} shut {c}'), f'start_over_retries_no_card_its_shut_left: {self.out!r}')
        self.refused([act(a, *v) for a in ('skip-tests-land', 'skip-tests-fix', 'stop-card', 'start-over')
                      for v in ((), ('12',), (c, c), (c, '--fresh'), ('c1-12;id',), ('-x',), ('c20261115T120000-sample-x',))], 'card_buttons_refuse_another_shape')

    def test_declined_and_full_test_and_push(self):
        self.runs(f'CONVEYOR_MAIN={HM} declined build d0123456789ab', act('build', 'd0123456789ab'), 'build_reaches_conveyor_declined_build')
        self.runs(f'CONVEYOR_MAIN={HM} declined dismiss --by Board user max d0123456789ab d00000000000c',
                  act('dismiss', 'd0123456789ab', 'd00000000000c'), 'dismiss_reaches_conveyor_declined_dismiss')
        self.runs('', act('dismiss', 'd0123456789ab', 'x; id'), 'dismiss_checks_every_id', 400)
        # Run full test suite, Push landed and Push anyway: the push over a red suite names the red run and the user.
        self.runs(f'CONVEYOR_MAIN={HM} full-test', act('full-test'), 'full_test_run_reaches_conveyor')
        self.runs(f'CONVEYOR_MAIN={HM} full-test push', act('full-test', 'push'), 'full_test_push_reaches_conveyor')
        self.runs(f'CONVEYOR_MAIN={HM} full-test anyway 0123456789ab --by Board user max', act('full-test', 'anyway', '0123456789ab'),
                  'full_test_anyway_names_the_run_and_the_user')
        self.refused([act('full-test', *a.split()) for a in ('now', 'anyway', 'anyway 0123456789AB', 'anyway 0123456789a', 'anyway 0123456789ab --by')],
                     'full_test_takes_no_other_argument')
        self.runs(f'CONVEYOR_MAIN={HM} push-now', act('push-now'), 'push_now_reaches_conveyor')
        self.runs('', act('push-now', 'push'), 'push_now_takes_no_argument', 400)

    def test_merge_pr(self):
        # Merge (#248) reaches `conveyor.sh pr merge <n>` with the number the confirm showed (#2011), and the browser's
        # zone (#2024); a zone that is not a zone name never reaches a command.
        self.runs(f'CONVEYOR_MAIN={HM} pr merge 7', act('merge-pr', '7'), 'merge_pr_reaches_conveyor')
        self.runs(f'CONVEYOR_MAIN={HM} pr merge 7 --time America/New_York', act('merge-pr', '7', '--time', 'America/New_York'), 'merge_pr_sends_zone')
        self.refused([act('merge-pr', *x.split()) for x in ('', '7 8', '0', 'x', '7 --time', '7 --zone UTC', '7 --time UTC 8')]
                     + [act('merge-pr', '7', '--time', 'a;b')], 'merge_pr_takes_one_number')
        # A Merge GitHub refused is no 200, so the Board keeps the pull request and its Merge to try again (#1932).
        fresh_control()
        self.put('conveyor-refuse', 'Pull request is not mergeable')
        self.assertEqual(self.ctl(act('merge-pr', '7')), 409, f'merge_pr_refused_is_no_200: {self.out!r}')
        self.assertIn('not mergeable', self.out.text)

    def test_release_run(self):
        # Release (the version typed), Run suite (prep), the suite's mode (#791), --machine local, and Stop of a run or a
        # wait (#1461) reach `conveyor.sh release-run`; a release over a red suite is logged under the user.
        for a in ('1.2.0', 'stop 1.2.0', 'stop 2026-11-14T08:00:00Z', 'prep 1.2.0', 'prep 1.2.0 --parallel', 'prep 1.2.0 --serial',
                  '1.2.0 --parallel', 'prep 1.2.0 --machine local', 'prep 1.2.0 --serial --machine local', '1.2.0 --parallel --machine local'):
            with self.subTest(args=a):
                self.runs(f'CONVEYOR_MAIN={HM} release-run {a}', act('release-run', *a.split()), 'release_run_reaches_conveyor')
        self.runs(f'CONVEYOR_MAIN={HM} release-run anyway 1.2.0 --by Board user max', act('release-run', 'anyway', '1.2.0'), 'release_run_anyway_names_the_user')
        # Release without tests is logged under the Board user who confirmed it. Bug: the press reaches no command, or
        # the release with no suite run is logged as no one's.
        self.runs(f'CONVEYOR_MAIN={HM} release-run skip 1.2.0 --by Board user max', act('release-run', 'skip', '1.2.0'), 'release_run_skip_names_the_user')
        # Bug: a Stop with no version reached the engine, which stopped whatever run was under way.
        bad = ('', 'stop', 'stop 1.2', 'stop 1.2.0 1.3.0', '1.2', '01.2.0', 'v1.2.0', '1.2.0 stop', '1.2.0;id', 'prep', 'prep stop',
               'prep 1.2', '1.2.0 prep', 'anyway', 'anyway 1.2', 'anyway 1.2.0 --by', '--parallel', 'prep --parallel', 'stop --serial',
               'anyway 1.2.0 --parallel', '1.2.0 --fast', '1.2.0 --serial --parallel', '--machine local', 'stop --machine local',
               'stop 2026-11-14', 'stop 2026-11-14T08:00:00Z;id', 'anyway 1.2.0 --machine local', 'prep 1.2.0 --machine ssh',
               'prep 1.2.0 --machine local --serial', 'prep 1.2.0 --machine',
               'skip', 'skip 1.2', 'skip 1.2.0 --by', 'skip 1.2.0 --parallel', 'skip 1.2.0 --machine local', '1.2.0 skip')
        self.refused([act('release-run', *a.split()) for a in bad], 'release_run_takes_a_version_or_stop')

    def test_test_settings_and_standing(self):
        # The Tests page's limits and a file's mark reach `conveyor.sh test-settings`, each argument one word.
        fresh_control()
        for b in (act('test-settings', 'slow-issues', 'true'), act('test-settings', 'slow-mark', 'conveyor/tests/e2e.test.sh', 'runs the whole loop'),
                  act('test-settings', 'history-start', '2026-11-21T00:00:00Z'), act('test-settings', 'history-start', 'clear'),
                  act('test-settings', 'survey', 'off'), act('test-settings', 'survey', 'weekly'), act('test-settings', 'survey', 'monthly'),
                  act('test-settings', 'survey-hour', '0'), act('test-settings', 'survey-hour', '23')):
            self.assertEqual(self.ctl(b), 200, f'test_settings_reach_conveyor: {b}')
        self.assertEqual(calls(), '\n'.join(f'CONVEYOR_MAIN={HM} test-settings {a}' for a in (
            'slow-issues true', 'slow-mark conveyor/tests/e2e.test.sh runs the whole loop', 'history-start 2026-11-21T00:00:00Z',
            'history-start clear', 'survey off', 'survey weekly', 'survey monthly', 'survey-hour 0', 'survey-hour 23')), 'test_settings_reach_conveyor')
        # Bug: the survey's settings had no shape here, so the Board could not save them; a bad hour or period is refused.
        self.refused([act('test-settings', *a.split()) for a in (
            'history-start yesterday', 'history-start 2026-11-21', 'history-start', 'file-budget a.test.sh 30', 'budget 8',
            'file-budget-clear a.test.sh', 'slow-mark a.test.sh', 'slow-mark-clear -x.test.sh', 'slow-issues yes', 'slow-mark-clear /etc/x',
            'survey', 'survey daily', 'survey true', 'survey Weekly', 'survey weekly monthly', 'survey-hour', 'survey-hour 24',
            'survey-hour -1', 'survey-hour 05', 'survey-hour 3.5', 'survey-hour x', 'survey-hour 1 2')]
            + [act('test-settings', 'slow-mark', 'a.test.sh', 'two\nlines')]
            # An empty value, which .split() above cannot give: a check that took "" sent the command no setting.
            + [act('test-settings', k, '') for k in ('survey', 'survey-hour')], 'test_settings_take_only_their_shapes')
        # The Rules tab's standing kinds reach `conveyor.sh auto standing <kind> on|off` (#715: review-retry too).
        self.runs(f'CONVEYOR_MAIN={HM} auto standing review-followup on', act('standing', 'review-followup', 'on'), 'standing_reaches_conveyor')
        self.runs(f'CONVEYOR_MAIN={HM} auto standing review-retry off', act('standing', 'review-retry', 'off'), 'standing_reaches_conveyor')
        self.refused([act('standing', *a.split()) for a in ('review-followup', 'review-followup maybe', 'any-fix on', 'asked-fix on off', '-x on')],
                     'standing_takes_a_kind_and_on_or_off')

    def test_test_actions(self):
        # The Tests page's actions (#521): each argument one quoted word; Keep a case off runs `flaky off` in the
        # record's checkout, where gh finds the repository.
        fresh_control()
        for b in (act('testaction', 'judge', 'conveyor/tests/merge.test.sh'), act('testaction', 'stop', '0123456789ab'),
                  act('tests', 'codex', 'gpt-6.1-sol', 'high'), act('testrules', 'set', 'over budget', 'limit', '1.5'),
                  act('flaky-off', 'conveyor/tests/merge.test.sh: two cards', 'fails one run in ten')):
            self.assertEqual(self.ctl(b), 200, f'test_actions_reach_conveyor: {b} answered {self.out!r}')
        self.assertEqual(calls(), '\n'.join(f'CONVEYOR_MAIN={HM} {c}' for c in (
            'testaction judge conveyor/tests/merge.test.sh', 'testaction stop 0123456789ab', 'control tests codex gpt-6.1-sol high', 'control',
            'testrules set over budget limit 1.5', 'flaky off conveyor/tests/merge.test.sh: two cards Board user max fails one run in ten')))
        self.assertEqual(self.f('flaky-pwd'), HM, 'test_actions_reach_conveyor: flaky off ran outside the checkout')
        bad = ('testaction judge', 'testaction stop 12', 'testaction judge -x.test.sh', 'testaction delete a.test.sh',
               'testaction explain --time ../zone 12-hour a.test.sh', 'testaction explain --time :/etc/zone 12-hour a.test.sh',
               'testaction explain --time UTC 13-hour a.test.sh', 'testaction judge --time UTC 12-hour a.test.sh', 'testrules guard perDay off',
               'testrules set r limit', 'testrules add r budget 1 3 3', 'testrules set r measure budget', 'tests codex', 'test-close x done',
               'flaky-off a.test.sh why')
        self.refused([act(*a.split()) for a in bad] + [act('test-issue', 'two\nlines', 'body'), act('test-issue', 'a.test.sh', 'two\nlines', 'body'),
                                                        act('test-issue', '-x.test.sh', 'title', 'body')], 'test_actions_take_only_their_shapes')
        # Debug a case: one testaction debug of the file, its case by its whole name and each debugger; a debugger on a
        # CLI that cannot write (opencode), a 4th one, or none, is refused.
        self.refused([act('testaction', *a.split()) for a in (
            'debug t/a.test.sh one', 'debug t/a.test.sh one opencode:m:high', 'debug t/a.test.sh one claude:m:huge', 'debug t/a.test.sh -x claude:m:low',
            'debug t/a.test.sh one claude:m:low claude:m:low claude:m:low claude:m:low')], 'test_debug_takes_its_shape')
        args = ['testaction', 'debug', 't/a.test.sh', 'Queue: one', 'claude:claude-sonnet-5-5:high', 'codex:gpt-6.1-sol:xhigh']
        self.runs(f"CONVEYOR_MAIN={HM} {' '.join(args)}", act(*args), 'test_debug_takes_its_shape')
        self.assertEqual(self.f('conveyor-args'), '\n'.join(args), 'test_debug_takes_its_shape: the arguments one a line')

    def test_test_issue_and_close_reach_conveyor(self):
        # File an issue reaches testissue with its file; the close goes through gh-write, then flaky closed, which sees
        # the close made. The Board runs with the Foreman's mark here, as one the Foreman's claim started does: the
        # host's command runs without it.
        with mock.patch.dict(os.environ, CONVEYOR_FOREMAN='1', CLAUDE_CODE_SESSION_ID='foreman-1'):
            fresh_control()
            self.assertEqual(self.ctl(act('test-issue', 'conveyor/tests/merge.test.sh', 'Speed up conveyor/tests/merge.test.sh',
                                          'Measured: 12 CPU s.\n\nVerdict: split')), 200)
            self.assertEqual(self.ctl(act('test-close', '480', 'Done: before 12 CPU s, after 6 CPU s.')), 200)
        self.assertEqual(calls(), f'CONVEYOR_MAIN={HM} testissue conveyor/tests/merge.test.sh Speed up conveyor/tests/merge.test.sh Measured: 12 CPU s.\n\n'
                         f'Verdict: split\nCONVEYOR_MAIN={HM} flaky closed 480', 'test_issue_and_close_reach_conveyor')
        close = 'issue close 480 --comment Done: before 12 CPU s, after 6 CPU s.'
        self.assertEqual((self.f('gh-writes'), self.f('testissue-mark'), self.f('flaky-saw')), (close, ':', close), 'test_issue_and_close_reach_conveyor')

    def test_lists_of_files(self):
        # A list of files in one POST is one action or issue a file, each answered on its own, in the list's order
        # (#72); an explain carries the browser's zone and Time setting with each file (#770). Calls compare sorted.
        def results(body, want_calls, want, case):
            fresh_control()
            self.assertEqual(self.ctl(body), 200, f'{case}: {self.out!r}')
            self.assertEqual(self.out.json()['results'], want, case)
            if want_calls is not None:
                self.assertEqual(sorted(calls().split('\n')), [f'CONVEYOR_MAIN={HM} {c}' for c in want_calls], case)
        results(act('testaction', 'judge', 't/a.test.sh', 't/b.test.sh', 't/c.test.sh'), [f'testaction judge t/{x}.test.sh' for x in 'abc'],
                [{'file': f't/{x}.test.sh', 'id': f'id-{x}.test.sh'} for x in 'abc'], 'testaction_list_one_a_file')
        results(act('testaction', 'explain', '--time', 'America/New_York', '24-hour', 't/a.test.sh', 't/b.test.sh'),
                [f'testaction explain --time America/New_York 24-hour t/{x}.test.sh' for x in 'ab'],
                [{'file': f't/{x}.test.sh', 'id': f'id-{x}.test.sh'} for x in 'ab'], 'testaction_explain_time_each_file')
        results(act('test-issue', 't/a.test.sh', 'Optimize the test file t/a.test.sh', 'Median 12 CPU s. VERDICT: split',
                    't/b.test.sh', 'Optimize the test file t/b.test.sh', 'Median 9 CPU s. VERDICT: delete'),
                ['testissue t/a.test.sh Optimize the test file t/a.test.sh Median 12 CPU s. VERDICT: split',
                 'testissue t/b.test.sh Optimize the test file t/b.test.sh Median 9 CPU s. VERDICT: delete'],
                [{'file': f't/{x}.test.sh', 'id': 'https://github.com/o/r/issues/' + x} for x in 'ab'], 'test_issue_list_one_a_file')
        # One file refused leaves the others taken, and says why for that file alone.
        results(act('testaction', 'run', 't/a.test.sh', 't/gone.test.sh'), None,
                [{'file': 't/a.test.sh', 'id': 'id-a.test.sh'}, {'file': 't/gone.test.sh', 'refused': 'conveyor: the file is not a file of main'}],
                'test_list_refuses_one_file_alone')
        self.refused((act('testaction', 'judge', 't/a.test.sh', '-x.test.sh'), act('test-issue', 't/a.test.sh', 'title', 'body', 't/b.test.sh', 'title'),
                      act('testaction', 'judge', *(f't/{i}.test.sh' for i in range(1, 22)))), 'test_list_takes_only_its_shapes')

    def test_list_runs_its_files_at_once(self):
        # The files of a list run at the same time (#1859): each host call of the 6 waits at a barrier until all 6 have
        # started, so a list run one file after another never passes it. Bug: a list of 18 took 70 s one after another.
        barrier, real = threading.Barrier(6, timeout=30), ds.run_script

        def at_once(args, timeout, env=None):
            barrier.wait()
            return real(args, timeout, env)
        fresh_control()
        with mock.patch.object(ds, 'run_script', at_once):
            self.assertEqual(self.ctl(act('testaction', 'run', *(f't/slow{i}.test.sh' for i in range(1, 7)))), 200, repr(self.out))
        self.assertEqual([r.get('id') for r in self.out.json()['results']], [f'id-slow{i}.test.sh' for i in range(1, 7)],
                         f'test_list_runs_its_files_at_once: {self.out!r}')

    def test_mutate_one_ask(self):
        # Mutation check (#79): the files selected are one ask, `mutate ask` with them all.
        self.runs(f'CONVEYOR_MAIN={HM} mutate ask t/a.test.sh t/b.test.sh t/c.test.sh', act('mutate', 't/a.test.sh', 't/b.test.sh', 't/c.test.sh'),
                  'mutate_one_ask')
        self.refused((act('mutate'), act('mutate', 't/a.test.sh', '-x.test.sh'), act('mutate', *(f't/{i}.test.sh' for i in range(1, 22)))),
                     'mutate_takes_only_its_shapes')

    def yes(self, file, value, body, want, case):
        fresh_control()
        self.put(file, value)
        self.assertEqual((self.ctl(body), calls().split('\n')), (200, [f'CONVEYOR_MAIN={HM} {c}' for c in want]), f'{case}: {self.out!r}')

    def test_approve_and_decline(self):
        pin_day(self, (2026, 11, 14))
        line = 'Visible change %s: Quinn, 2026-11-14 (Board user max)'
        # Yes: the approval line, naming the Board user, is added to the issue's body, then the card is retried.
        self.yes('waiting', '12', act('approve', '12'), ['health', 'retry 12'], 'approve_writes_the_line_and_retries')
        self.assertEqual((self.f('gh-body'), self.f('gh-writes')), ('Old body\n\n' + line % 'approved', 'issue edit 12 --body-file -'))
        self.assertIn('issue edit 12 --body-file -', self.f('gh-calls').split('\n'))
        # No: the card is retried, then the issue is held (issue 1430: the hold came first, and retry released it).
        self.yes('waiting', '12', act('decline', '12'), ['health', 'retry 12', 'control hold 12'], 'decline_retries_then_holds')
        self.assertEqual(self.f('gh-calls'), '')
        self.yes('waiting', '12', act('approve', '12', "only for admins; don't show 'beta'"), ['health', 'retry 12'], 'approve_with_a_condition')
        self.assertEqual(self.f('gh-body'), 'Old body\n\n' + line % 'approved' + "; condition: only for admins; don't show 'beta'")
        self.yes('waiting', '12', act('decline', '12', 'not for staff yet $(id)'), ['health', 'retry 12', 'control hold 12'], 'decline_with_why')
        self.assertEqual((self.f('gh-calls'), self.f('gh-writes')), ('issue comment 12 --body ' + line % 'declined' + ': not for staff yet $(id)',) * 2)
        # An issue waiting for the yes before its build has no card: approve writes the line and retries nothing;
        # decline posts why and holds the issue.
        self.yes('before', '14', act('approve', '14', 'staff only'), ['health'], 'approve_before_build_writes_the_line_and_retries_nothing')
        self.assertEqual(self.f('gh-body'), 'Old body\n\n' + line % 'approved' + '; condition: staff only')
        self.assertIn('issue #14 is approved before its build; it is picked in its turn', self.out.text)
        self.yes('before', '14', act('decline', '14', 'not this'), ['health', 'control hold 14'], 'decline_before_build_holds_and_retries_nothing')
        self.assertEqual(self.f('gh-calls'), 'issue comment 14 --body ' + line % 'declined' + ': not this')
        self.assertIn('issue #14 is held; it is not built until it is released', self.out.text)
        # A waiting card with no issue is named by its card id (#1853): the line goes on the card (cardyes), then retry
        # or shut by its id, and no GitHub issue is edited.
        self.yes('waiting-card', C0, act('approve', C0, 'staff only'),
                 ['health', f"cardyes {C0} {line % 'approved'}; condition: staff only", 'retry ' + C0], 'approve_of_a_card_with_no_issue')
        self.yes('waiting-card', C0, act('decline', C0, 'not for guests'),
                 ['health', f"cardyes {C0} {line % 'declined'}: not for guests", 'shut ' + C0], 'decline_of_a_card_with_no_issue')
        self.assertEqual(self.f('gh-calls'), '')
        # A card or issue that is not waiting changes nothing: no line, no hold, no retry.
        for b, why in ((act('approve', C0), f'card {C0} is not waiting for your yes'), (act('approve', '12'), 'not waiting for your yes'),
                       (act('decline', '12'), 'not waiting for your yes')):
            fresh_control()
            self.put('waiting', '99')
            self.assertEqual((self.ctl(b), calls(), self.f('gh-calls')), (409, f'CONVEYOR_MAIN={HM} health', ''), f'not_waiting_refused: {b}')
            self.assertIn(why, self.out.text)

    def test_control_acts_on_the_named_record(self):
        # Needs you and the Rules tab steer every record on the host: the host acts on the named record's checkout (its
        # conveyor record, and gh in its folder). Bug: only the number was sent, so another repository's #12 approved
        # main's #12; every action but approve and decline ran on main's record.
        dh.pack(OM, 'Sam')
        dh.host_file([{'repo': 'sample', 'main': HM}, {'repo': 'widgetshop', 'main': OM}])
        for body, want, case in (({'action': 'approve', 'args': ['12'], 'repo': 'widgetshop'}, ['health', 'retry 12'], 'approve_acts_on_the_cards_repo'),
                                 ({'action': 'decline', 'args': ['12', 'no'], 'repo': 'widgetshop'}, ['health', 'retry 12', 'control hold 12'],
                                  'decline_acts_on_the_cards_repo')):
            fresh_control()
            self.put('waiting', '12')
            self.assertEqual((self.ctl(body), calls().split('\n')), (200, [f'CONVEYOR_MAIN={OM} {c}' for c in want]), case)
            self.assertEqual(set(self.f('gh-pwd').split('\n')), {OM}, case)
            if body['action'] == 'approve':  # the line names the owner of that record's pack
                self.assertTrue(self.f('gh-body').split('\n')[-1].startswith('Visible change approved: Sam, '), f"{case}: {self.f('gh-body')}")
        self.yes('waiting', '12', {'action': 'approve', 'args': ['12'], 'repo': 'sample'}, ['health', 'retry 12'], 'approve_acts_on_mains_repo_when_named')
        # Each action, then the read of the record it changed (the action prints one line), on the named record's checkout.
        self.runs(f'CONVEYOR_MAIN={OM} control hold 12 13\nCONVEYOR_MAIN={OM} control', {'action': 'hold', 'args': ['12', '13'], 'repo': 'widgetshop'},
                  'control_acts_on_the_named_record')
        # A pause or a resume of one project is that project's alone: its command, on the named record's checkout.
        for a in ('pause', 'resume'):
            self.runs(f'CONVEYOR_MAIN={OM} control {a}\nCONVEYOR_MAIN={OM} control', {'action': a, 'args': [], 'repo': 'widgetshop'},
                      f'{a}_of_one_project_leaves_the_other')
            self.assertEqual(len(self.f('ssh-calls').split('\n')), 1, f"{a}_of_one_project_leaves_the_other: {self.f('ssh-calls')}")
        self.runs(f'CONVEYOR_MAIN={OM} retry 12', {'action': 'retry', 'args': ['12'], 'repo': 'widgetshop'}, 'retry_acts_on_the_named_record')
        self.runs(f'CONVEYOR_MAIN={OM} control release 12\nCONVEYOR_MAIN={OM} control', {'action': 'unlabel', 'args': ['12', 'backlog'], 'repo': 'widgetshop'},
                  'unlabel_acts_in_the_named_records_repo')
        self.assertEqual(set(self.f('gh-pwd').split('\n')), {OM}, 'unlabel_acts_in_the_named_records_repo')
        # A record the host file does not list is refused, and nothing runs; so is a request with no repo, or a bad one.
        self.refused(({'action': 'approve', 'args': ['12'], 'repo': 'elsewhere'}, {'action': 'hold', 'args': ['12'], 'repo': 'elsewhere'}),
                     'control_of_an_unknown_record_refused', 409, 'no record elsewhere; nothing changed')
        self.refused(('{"action":"approve","args":["12"],"repo":"a b"}', '{"action":"decline","args":["12"],"repo":7}',
                      '{"action":"approve","args":["12"],"repo":""}', '{"action":"pause","args":[]}', '{"action":"hold","args":["12"]}',
                      '{"action":"pause","args":[],"repo":null}', '{"action":"approve","args":["12"]}', '{"action":"decline","args":["12","no"]}'),
                     'control_bad_repo_refused')

    def test_unlabel(self):
        # "Remove the label and queue it": the label comes off on GitHub, then the issue is released, with
        # CONVEYOR_UNLABELED (bug #1627: control release dated no owner's release of an issue only the label held).
        # Then `control` reads the record back: the release prints one line, not the record the page shows.
        self.runs(f'CONVEYOR_MAIN={HM} control release 12\nCONVEYOR_MAIN={HM} control', act('unlabel', '12', 'ux-change'),
                  'unlabel_removes_the_label_and_releases')
        self.assertEqual((self.f('unlabeled-calls'), self.f('gh-calls'), self.f('gh-writes')),
                         ('control release 12',) + ('issue edit 12 --remove-label ux-change',) * 2, 'unlabel_removes_the_label_and_releases')
        self.assertIn('"mode":"run"', self.out.text)
        fresh_control()
        self.assertEqual(self.ctl(act('unlabel', '13', 'backlog', 'dormant')), 200)
        self.assertEqual(self.f('gh-calls'), 'issue edit 13 --remove-label backlog --remove-label dormant', 'unlabel_removes_every_label_named')

    def test_host_answers_and_door(self):
        # The host's own refusal is the reply; a host that does not answer is said.
        fresh_control()
        self.put('conveyor-refuse', 'codex on this host does not list the model nosuch; nothing changed')
        self.assertEqual(self.ctl(act('model', 'codex', 'nosuch')), 409, 'host_refusal_is_the_reply')
        self.assertIn('codex on this host does not list the model nosuch', self.out.text)
        fresh_control()
        self.put('ssh-down')
        self.assertEqual(self.ctl(act('pause')), 502, 'host_down_is_said')
        self.assertIn('buildhost did not answer', self.out.text)
        # Logged out, cross-site, or not the page's JSON: refused, and nothing reaches the host.
        fresh_control()
        self.assertEqual(self.ctl(act('stop'), dh.Jar()), 401, 'control_logged_out_refused')
        self.assertIn('log in to steer the loop', self.out.text)
        self.assertEqual(self.ctl(act('stop'), origin='https://evil.example'), 403, 'control_from_another_origin_refused')
        self.assertEqual(self.ctl(act('stop'), ctype='text/plain'), 403, 'control_as_a_form_refused')
        self.assertEqual(self.ctl(act('stop'), origin=None), 403, 'control_with_a_wrong_origin_refused')
        self.assertEqual((calls(), self.f('ssh-calls')), ('', ''), 'control door refusals ran something')

    def test_preset_diff_writes_no_ruling(self):
        # Bug it catches: the Presets preview posts `preset diff <id>` when a preset is picked; it changes nothing, yet
        # each pick wrote a "Board control: preset diff" ruling before any Apply. An apply still writes its row.
        rows = lambda: len(dh.lines(dh.RULINGS)) if os.path.exists(dh.RULINGS) else 0
        before = rows()
        self.runs(f'CONVEYOR_MAIN={HM} preset diff solo', act('preset', 'diff', 'solo'), 'preset_diff_reaches_its_command')
        self.assertEqual(rows(), before, f'preset_diff_writes_no_ruling: POST /control {act("preset", "diff", "solo")} added a ruling row')
        self.runs(f'CONVEYOR_MAIN={HM} preset apply solo', act('preset', 'apply', 'solo'), 'preset_apply_reaches_its_command')
        self.assertEqual(dh.last_row(dh.RULINGS)['question'], 'Board control: preset apply solo', 'preset_apply_still_writes_its_ruling')

    def test_control_bad_value_refused(self):
        self.refused(BAD, 'control_bad_value_refused')
        # Bug: an invalid Test files at once value was refused with a bare Bad Request, so the Rules tab could not say why.
        self.refused([act('atonce', *a.split()) for a in ('0', '-1', '1.5', '1000', '', '2 3')], 'control_atonce_refused_with_reason',
                     text='must be a whole number from 1 to 999')
        self.refused((act('hold', ' '.join(nums(1, 51))),), 'control_too_many_issues_refused')
        # A card id goes alone and only of a card with no GitHub issue: a card of an issue, two card ids, one with an
        # issue number, or one after release --plain is refused before it reaches the host.
        self.refused([act(a, *x.split()) for a, x in (('hold', 'c20261101T000001-x-12'), ('hold', 'c20261101T000001-x-0 c20261101T000002-x-0'),
                                                       ('release', '12 c20261101T000001-x-0'), ('release', '--plain c20261101T000001-x-0'))],
                     'control_card_id_hold_refused')


if __name__ == '__main__':
    unittest.main()

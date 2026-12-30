# SPDX-License-Identifier: Apache-2.0
"""Real producer-to-consumer contract tests across Board Python, dashboard JS, and engine bash/Python.

Covers:
1. snapmain.out() (snapneeds.py onMain split parts) + cardland.sh multiline/long first-test-failure reason
   -> conveyor/lib/triage.sh:triage() -> parts/ct-shell-rules.js:safeControls() -> dashboard_server_control.py:control_ok().
2. parts/heals-ssot.js (CTRL_BODY, validateCardEdit(), buildFileArgs()) -> dashboard_server_base.py:suite_file_rest_ok().

Uses dashboard_handlers.py (dh.ds) so control_ok() and suite_file_rest_ok() run in the full dashboard_server.py
namespace."""
import importlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

import dashboard_handlers as dh

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPTS = os.path.dirname(HERE)
ROOT = os.path.dirname(os.path.dirname(SCRIPTS))
CONVEYOR = os.path.join(ROOT, 'conveyor')
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)

snapmain = importlib.import_module('pylib.snapshot.snapmain')
snapfix = importlib.import_module('pylib.tests.snapfix')

START, END = '2026-12-19T08:00:00Z', '2026-12-19T09:00:00Z'
SPLIT_NAME = 'Split part of #50'


def _cardland_first_test_failure():
    """Return a multiline/long test-failure reason matching cardland.sh:519 (CR/LF, tab, ANSI escapes, >2500 chars)."""
    head = (
        'the changed tests failed again after their 2 fix rounds '
        '(exit 1; the run stopped at its first failure, so these files did not run: a.test.sh, b.test.sh); nothing landed.'
    )
    tail_lines = [
        '\t\x1b[31mFAIL\x1b[0m [case_one]: expected 200, got 500\r',
        '\tassertion detail ' + ('x' * 90),
    ]
    while len('\n'.join([head, *tail_lines])) < 2700:
        tail_lines.append(f'line {len(tail_lines)}: ' + ('y' * 120) + '\r')
    return head + '\n' + '\n'.join(tail_lines)


class TriageToControlContract(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix='dashboard-contracts-triage.')
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.repo = os.path.join(self.tmp, 'repo')
        self.st = os.path.join(self.tmp, 'st')
        os.makedirs(os.path.join(self.repo, '.conveyor'))
        os.makedirs(self.st)
        with open(os.path.join(self.repo, '.conveyor', 'project.json'), 'w', encoding='utf-8') as fh:
            json.dump({**snapfix.PACK, 'auto': {'standing': [], 'reserved': []}}, fh)
        self.retried = os.path.join(self.st, 'retried.jsonl')
        with open(self.retried, 'w', encoding='utf-8'):
            pass
        self.snap_path = os.path.join(self.tmp, 'snap.json')

    def test_push_question_reaches_the_project_foreman_without_running_a_remote_command(self):
        import dashboard_server_handler as handler
        import dashboard_server_term_foreman as foreman
        card = 'c20261219T090000-sample-0'
        body = dh.act('ask-push', card)
        self.assertTrue(dh.ds.control_ok(body))
        self.assertFalse(dh.ds.control_ok(dh.act('ask-push', '1')))
        request = handler.Handler.__new__(handler.Handler)
        request.reply = lambda code, *rest: self.assertEqual(code, 200, rest)
        host = ({}, 'remote', '/missing', {'sample': '/missing'})
        with patch.object(handler, 'conveyor_host', return_value=host), patch.object(handler._control, 'log_ruling'), \
                patch.object(foreman, '_term_resolve_foreman_checkout', return_value={'foremanDir': self.st}) as resolve:
            request._dispatch_control(body, False, 'owner', None)
        resolve.assert_called_once_with('sample')
        pending = os.path.join(self.st, 'pending')
        wake, = os.listdir(pending)
        with open(os.path.join(pending, wake), encoding='utf-8') as stream:
            self.assertIn('sample: inspect the Push row for blocked fix ' + card, stream.read())
        # The request used to disappear on another device, even before the first work note.
        from pylib.snapshot import wakes
        os.unlink(os.path.join(pending, wake))
        shared, = wakes.status(self.st)['pushRequests']
        self.assertEqual((shared['repo'], shared['card']), ('sample', card))
        self.assertTrue(shared['since'])

    def _run_triage(self, snap):
        with open(self.snap_path, 'w', encoding='utf-8') as fh:
            json.dump(snap, fh)
        env = dict(os.environ)
        env.update(
            HERE=CONVEYOR,
            MAIN=self.repo,
            ST=self.st,
            RETRIED=self.retried,
            CONVEYOR_NOW='1700000000',
            CONVEYOR_RULING_LOG=os.path.join(self.st, 'rulings.jsonl'),
            CONVEYOR_FOREMAN_DIR=os.path.join(self.tmp, 'fd'),
            TZ='UTC',
        )
        # Read USDSTOPAT from its canonical definition in conveyor/lib/records.sh with sed instead of copying it.
        script = (
            'USDSTOPAT=$(sed -n "s/^USDSTOPAT=\'\\(.*\\)\'$/\\1/p" "$HERE/lib/records.sh"); '
            '[ -n "$USDSTOPAT" ] || exit 2; '
            '. "$HERE/lib/triage.sh" || exit 1; '
            'triage "." "$1"'
        )
        proc = subprocess.run(['bash', '-c', script, '_', self.snap_path], env=env, text=True, capture_output=True, check=False)
        self.assertEqual(proc.returncode, 0, f'triage.sh failed ({proc.returncode}): {proc.stderr}')
        return json.loads(proc.stdout)

    def _safe_controls(self, needs_you, repo_name='sample'):
        js_path = os.path.join(ROOT, '.claude', 'dashboard', 'parts', 'ct-shell-rules.js')
        driver = r'''
const fs = require('node:fs');
const vm = require('node:vm');
const [jsPath, repo, raw] = process.argv.slice(1);
const ctx = { window: { DASH_BENCH_PAGES: [] }, URL };
vm.runInNewContext(fs.readFileSync(jsPath, 'utf8'), ctx);
const needs = JSON.parse(raw);
const items = {};
for (const [k, v] of Object.entries(needs)) {
  if (Array.isArray(v)) items[k] = v.map((row) => ({ ...row, repo }));
}
const out = [...ctx.window.CT_SHELL.safeControls(items, () => false).values()];
process.stdout.write(JSON.stringify(out));
'''
        proc = subprocess.run(['node', '-e', driver, js_path, repo_name, json.dumps(needs_you)], text=True, capture_output=True, check=False)
        self.assertEqual(proc.returncode, 0, f'ct-shell-rules.js safeControls failed: {proc.stderr}')
        return json.loads(proc.stdout)

    # Bug it catches: triage.sh output from real multiline/long cardland.sh first-test-failure reasons (CR/LF, tab,
    # ANSI escapes, >2500 chars) or real snapneeds.py onMain split parts (part + grown flags) drifted from what
    # ct-shell-rules.js:safeControls() emits or dashboard_server_control.py:control_ok() accepts.
    def test_triage_safe_choices_accepted_by_control_ok(self):
        long_reason = _cardland_first_test_failure()
        self.assertGreater(len(long_reason), dh.ds.TEST_ISSUE_BODY)
        self.assertIn('\t', long_reason)
        self.assertIn('\r', long_reason)
        s1 = 'c20261219T075900-sample-50'
        p1 = 'c20261219T080001-sample-0'
        p4 = 'c20261219T080004-sample-0'
        c10 = 'c20261219T080010-sample-10'
        c0 = 'c20261219T080000-sample-0'
        c99 = 'c20261219T080099-sample-99'
        rows = [
            snapfix.card(s1, 50, 'landed', START, END, x={'split': {'cards': ['e1']}}),
            snapfix.card(p1, 0, 'blocked', START, END, name=SPLIT_NAME, reason='review failed',
                         metrics={'blockClass': 'other'}, log=[{'step': 'grown', 'grown': {'cards': ['e4']}}]),
            snapfix.card(p4, 0, 'blocked', START, END, name=SPLIT_NAME, reason='review failed', metrics={'blockClass': 'other'}),
            snapfix.card(c10, 10, 'blocked', START, END, reason=long_reason, metrics={'blockClass': 'tests'}),
            snapfix.card(c0, 0, 'blocked', START, END, name='Main is red (abc123)', reason=long_reason, metrics={'blockClass': 'tests'}),
            snapfix.card(c99, 99, 'landed', START, END),
        ]
        inputs = snapfix.inputs(rows, [])
        inputs['onm'] = [p1, p4]
        inputs['tt']['tid'] = {'e1': {'card': p1, 'all': ['e1', p1]}, 'e4': {'card': p4, 'all': ['e4', p4]}}
        inputs['hs']['pushFails'] = 2
        inputs['hs']['pushFailingSince'] = END
        # The failed push names the landings it held; only those are blocked by it.
        inputs['hs']['pushError'] = {'time': END, 'kind': 'transport', 'reason': 'the push failed', 'cards': [{'card': c99, 'issue': 99}]}
        inputs['hs']['unpushed'] = [{'card': c99, 'issue': 99}]

        snap = snapmain.out(inputs)
        blocked_by_card = {row['card']: row for row in snap['needsYou']['blocked']}
        self.assertEqual(blocked_by_card[p1].get('onMain'), True)
        self.assertEqual(blocked_by_card[p1].get('part'), {'n': 1, 'of': 2})
        self.assertEqual(blocked_by_card[p4].get('onMain'), True)
        self.assertEqual(blocked_by_card[p4].get('part'), {'n': 2, 'of': 2, 'grown': True})

        triaged = self._run_triage(snap)
        safe_rows = [row for row in triaged['needsYou']['blocked'] if row['triage']['safe'] is True]
        self.assertEqual({row['card'] for row in safe_rows}, {p1, p4, c10, c0, 'push'},
                         f'expected all 5 blocked cards to have safe: true choices: {safe_rows}')

        payloads = self._safe_controls(triaged['needsYou'])
        self.assertEqual(len(payloads), 5, f'expected safeControls to emit 5 payloads, got: {payloads}')
        by_action_card = {(p['action'], p['args'][0] if p['args'] else ''): p for p in payloads}
        self.assertEqual(by_action_card[('shut', p1)]['args'], [p1, '--done'])
        self.assertEqual(by_action_card[('shut', p4)]['args'], [p4, '--done'])
        self.assertIn(('comment-retry', '10'), by_action_card)
        self.assertEqual(by_action_card[('retry', c0)]['args'], [c0])
        self.assertEqual(by_action_card[('push-now', '')]['args'], [])

        for payload in payloads:
            with self.subTest(action=payload['action'], head=payload['args'][:1]):
                self.assertTrue(dh.ds.control_ok(payload),
                                f'control_ok rejected safe triage payload: {payload!r}')

        # Sanity: the raw un-sanitized cardland.sh reason would be rejected by control_ok().
        raw_payload = {'repo': 'sample', 'action': 'comment-retry', 'args': ['10', long_reason]}
        self.assertFalse(dh.ds.control_ok(raw_payload),
                         'control_ok unexpectedly accepted raw >2500-char CR/tab/ANSI reason')


class HealsSsotToSuiteFileContract(unittest.TestCase):
    def _run_heals_ssot(self, cases):
        js_path = os.path.join(ROOT, '.claude', 'dashboard', 'parts')
        driver = r'''
const fs = require('node:fs');
const vm = require('node:vm');
const [jsPath, titleMax, bodyMax, rawCases] = process.argv.slice(1);
const parts = {};
const win = {
  DASH_APP: {
    part: (name, fn) => { parts[name] = fn; },
    use: (name, shared) => parts[name](shared),
    filingLimits: { title: Number(titleMax), body: Number(bodyMax), said: 300 },
  },
};
const cx = vm.createContext({ window: win, Uint16Array });
for (const file of ['heals-quotes.js', 'heals-codeaudit.js', 'heals-ssot.js']) {
  vm.runInContext(fs.readFileSync(require('node:path').join(jsPath, file), 'utf8'), cx);
}
const ssot = parts['heals-ssot']();
const runId = '0123456789ab';
const out = JSON.parse(rawCases).map((c) => {
  const checked = ssot.validateCardEdit(c.title, c.body);
  const built = ssot.buildFileArgs(runId, [{
    cardN: 1, origTitle: 'Original', origBody: 'Original body', title: c.title, body: c.body,
  }], { prio: 'P1', mode: 'held' });
  return { name: c.name, valid: checked.ok, error: checked.error || null, builtOk: built.ok, args: built.args || null };
});
process.stdout.write(JSON.stringify(out));
'''
        proc = subprocess.run(
            ['node', '-e', driver, js_path, str(dh.ds.TEST_ISSUE_TITLE), str(dh.ds.TEST_ISSUE_BODY), json.dumps(cases)],
            text=True, capture_output=True, check=False,
        )
        self.assertEqual(proc.returncode, 0, f'heals-ssot.js driver failed: {proc.stderr}')
        return json.loads(proc.stdout)

    # Bug it catches: tab-indented card bodies accepted by heals-ssot.js CTRL_BODY were rejected by
    # dashboard_server_base.py:suite_file_rest_ok(..., ssot=True), or control characters/oversize bodies accepted by
    # one side drifted from the other.
    def test_tab_indented_and_boundary_bodies_match_suite_file_rest_ok(self):
        limit = dh.ds.TEST_ISSUE_BODY
        max_tab_body = '## Cause\n\t' + ('a' * (limit - len('## Cause\n\t\n\n## Done when\n- ok'))) + '\n\n## Done when\n- ok'
        self.assertEqual(len(max_tab_body), limit)
        cases = [
            {'name': 'tab-indented', 'title': 'Consolidate helper', 'body': '## Cause\n\tdef f():\n\t\treturn 1\n\n## Done when\n- \tShared.'},
            {'name': 'max-len-with-tab', 'title': 'At body limit', 'body': max_tab_body},
            {'name': 'over-limit-with-tab', 'title': 'Over body limit', 'body': max_tab_body + 'z'},
            {'name': 'vtab-control', 'title': 'Bad vtab', 'body': '## Cause\n\x0bbad\n\n## Done when\n- ok'},
            {'name': 'nul-control', 'title': 'Bad nul', 'body': '## Cause\n\x00bad\n\n## Done when\n- ok'},
        ]
        results = {r['name']: r for r in self._run_heals_ssot(cases)}

        for name in ('tab-indented', 'max-len-with-tab'):
            r = results[name]
            with self.subTest(case=name):
                self.assertTrue(r['valid'] and r['builtOk'], f'{name} unexpectedly rejected by heals-ssot.js: {r}')
                self.assertTrue(dh.ds.suite_file_rest_ok(r['args'][1:], ssot=True),
                                f'suite_file_rest_ok rejected {name} args accepted by heals-ssot.js: {r["args"]!r}')

        for name in ('over-limit-with-tab', 'vtab-control', 'nul-control'):
            r = results[name]
            with self.subTest(case=name):
                self.assertFalse(r['valid'] or r['builtOk'], f'{name} unexpectedly accepted by heals-ssot.js: {r}')
                raw_args = ['--cards', '1', '--prio', 'P1', '--held', '--edit', '1', 'Title',
                            next(c['body'] for c in cases if c['name'] == name)]
                self.assertFalse(dh.ds.suite_file_rest_ok(raw_args, ssot=True),
                                 f'suite_file_rest_ok unexpectedly accepted {name} rejected by heals-ssot.js')


class ReleaseNotesControlContract(unittest.TestCase):
    def test_release_notes_seat_reaches_project_control_and_can_be_undone(self):
        seat = ['claude', 'sample', 'low']
        body = {'action': 'relnotes', 'args': seat, 'repo': 'sample'}
        self.assertTrue(dh.ds.control_ok(body))
        self.assertTrue(dh.ds.control_ok(dict(body, args=['default'], undoes=[['relnotes', seat]])))
        self.assertFalse(dh.ds.control_ok(dict(body, args=['claude', 'sample', 'bogus'])))
        script = dh.ds.control_script('relnotes', seat, '/srv/main', '2026-12-20', record='/srv/rec')
        self.assertIn('control relnotes claude sample low &&', script)
        self.assertTrue(script.endswith(' control'))


class SplitControlContract(unittest.TestCase):
    def test_control_ok_accepts_split_shadow_on_save_and_undo(self):
        body = {'action': 'rules', 'args': ['split=shadow'], 'repo': 'sample'}
        self.assertTrue(dh.ds.control_ok(body))
        self.assertTrue(dh.ds.control_ok({**body, 'undoes': [['rules', ['split=off']]]}))


class TimedPauseAndQuietControlContract(unittest.TestCase):
    # Bug it catches: control_ok/machine_ok rejected valid timed-pause args or quiet=... rules, or accepted
    # out-of-range durations, bad UTC dates, equal quiet-hours bounds, quiet=on, or extra args.
    def test_control_ok_pause_and_quiet(self):
        for args in ([], ['--for', '1m'], ['--for', '1440m'], ['--for', '1h'], ['--for', '168h'],
                     ['--until', '2026-12-21T05:00:00Z'], ['--until', '00:00'], ['--until', '23:59']):
            with self.subTest(ok_pause=args):
                self.assertTrue(dh.ds.control_ok({'action': 'pause', 'args': args, 'repo': 'sample'}))
        for args in (['--for'], ['--for', '0m'], ['--for', '1441m'], ['--for', '0h'], ['--for', '169h'],
                     ['--for', '2d'], ['--until', '2026-13-01T00:00:00Z'], ['--until', '24:00'],
                     ['--until', '22:00', 'extra'], ['--bad', '1h']):
            with self.subTest(bad_pause=args):
                self.assertFalse(dh.ds.control_ok({'action': 'pause', 'args': args, 'repo': 'sample'}))
        for args in (['quiet=off'], ['quiet=13:00-21:00'], ['quiet=22:00-06:00'], ['quiet=22:00-06:00', 'P3=off']):
            with self.subTest(ok_quiet=args):
                self.assertTrue(dh.ds.control_ok({'action': 'rules', 'args': args, 'repo': 'sample'}))
        for args in (['quiet=on'], ['quiet=22:00-22:00'], ['quiet=25:00-06:00'], ['quiet='], ['quiet=22:00']):
            with self.subTest(bad_quiet=args):
                self.assertFalse(dh.ds.control_ok({'action': 'rules', 'args': args, 'repo': 'sample'}))
        self.assertFalse(dh.ds.RULE.fullmatch('quiet=on'))

    # Bug it catches: machine_ok rejected timed-pause args or accepted non-pause actions with args, and
    # machine_script dropped or failed to quote timed-pause arguments.
    def test_machine_ok_and_script_timed_pause(self):
        for body in ({'action': 'pause'}, {'action': 'resume'}, {'action': 'pause', 'args': []},
                     {'action': 'pause', 'args': ['--for', '2h']},
                     {'action': 'pause', 'args': ['--until', '2026-12-21T05:00:00Z']}):
            with self.subTest(ok_machine=body):
                self.assertTrue(dh.ds.machine_ok(body))
        for body in ({'action': 'resume', 'args': ['--for', '1h']}, {'action': 'pause', 'args': ['--for', '200h']},
                     {'action': 'pause', 'args': '--for 1h'}, {'action': 'pause', 'args': ['--for', '1h'], 'repo': 'x'}):
            with self.subTest(bad_machine=body):
                self.assertFalse(dh.ds.machine_ok(body))
        self.assertIn("machine pause --for 2h", dh.ds.machine_script('pause', '/srv/main', 'host', args=['--for', '2h']))
        self.assertNotIn('--for', dh.ds.machine_script('resume', '/srv/main', 'host', args=['--for', '2h']))


class DependsMaxContract(unittest.TestCase):
    # Bug it catches (F2): browser DASH_APP.DEPENDS_MAX in app.js drifted from server DEPENDS_MAX in dashboard_server_base.py.
    def test_browser_depends_max_matches_server(self):
        app_js = os.path.join(ROOT, '.claude', 'dashboard', 'app.js')
        driver = (
            "const fs = require('node:fs');"
            "const vm = require('node:vm');"
            "const win = { document: {} };"
            "win.window = win;"
            "vm.runInNewContext(fs.readFileSync(process.argv[1], 'utf8'), win);"
            "process.stdout.write(JSON.stringify(win.DASH_APP.DEPENDS_MAX ?? null));"
        )
        proc = subprocess.run(['node', '-e', driver, app_js], text=True, capture_output=True, check=False)
        self.assertEqual(proc.returncode, 0, f'app.js load failed: {proc.stderr}')
        browser_max = json.loads(proc.stdout)
        self.assertEqual(browser_max, dh.ds.DEPENDS_MAX)


def _read_kinds_max(source):
    code = re.sub(r'/\*.*?\*/', '', source, flags=re.DOTALL)
    code = re.sub(r'//[^\n]*', '', code)
    matches = re.findall(r'\b(?:const|let|var)\s+KINDS_MAX\s*=\s*([^\s;,]+)', code)
    if len(matches) != 1:
        raise AssertionError(f'expected exactly 1 KINDS_MAX definition in panels/rules.js, found {len(matches)}: {matches!r}')
    raw = matches[0]
    if not raw.isdigit():
        raise AssertionError(f'expected integer KINDS_MAX in panels/rules.js, got {raw!r}')
    return int(raw)


class KindsMaxContract(unittest.TestCase):
    # Bug it catches (F5): browser KINDS_MAX in panels/rules.js drifted from server KINDS_MAX in
    # dashboard_server_base.py, was removed or duplicated, or kept a stale comment naming dashboard_server.py.
    def test_browser_kinds_max_matches_server(self):
        rules_js = os.path.join(ROOT, '.claude', 'dashboard', 'panels', 'rules.js')
        with open(rules_js, encoding='utf-8') as fh:
            source = fh.read()
        self.assertEqual(_read_kinds_max(source), dh.ds.KINDS_MAX)
        self.assertEqual(dh.ds.KINDS_MAX, 20)
        line = next(ln for ln in source.splitlines() if re.search(r'\bconst\s+KINDS_MAX\b', ln))
        self.assertIn('dashboard_server_base.py', line)
        with self.assertRaises(AssertionError):
            _read_kinds_max('const OTHER = 1;')
        with self.assertRaises(AssertionError):
            _read_kinds_max('const KINDS_MAX = 20;\nconst KINDS_MAX = 20;')


if __name__ == '__main__':
    unittest.main()

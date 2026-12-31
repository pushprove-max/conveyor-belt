# SPDX-License-Identifier: Apache-2.0
"""Handler tests for /api/automations* (dashboard_server_automations.py), exercising real conveyor.sh and
lib/automations.sh against isolated temporary git repos via dashboard_handlers.py."""
import json
import os
import subprocess
import unittest
from pathlib import Path
from unittest.mock import patch

import dashboard_handlers as h
import dashboard_server_automations as auto_api


def _init_git_repo(repo_dir):
    """Initialize a minimal git repo with one commit and the project's valid test pack."""
    h.pack(repo_dir, 'owner')
    with open(os.path.join(repo_dir, 'README.md'), 'w', encoding='utf-8') as f:
        f.write('# Sample\n')
    env = {
        **os.environ,
        'GIT_AUTHOR_NAME': 'Test',
        'GIT_AUTHOR_EMAIL': 'test@example.com',
        'GIT_COMMITTER_NAME': 'Test',
        'GIT_COMMITTER_EMAIL': 'test@example.com',
    }
    subprocess.run(['git', 'init', '-q', '-b', 'main', repo_dir], check=True, env=env)
    subprocess.run(['git', '-C', repo_dir, 'add', '.'], check=True, env=env)
    subprocess.run(['git', '-C', repo_dir, 'commit', '-q', '-m', 'init'], check=True, env=env)


def _state_dir_for(repo_dir):
    run = subprocess.run(
        ['bash', os.path.join(h.ROOT, 'conveyor', 'conveyor.sh'), 'state-dir'],
        env={**os.environ, 'CONVEYOR_MAIN': repo_dir},
        capture_output=True,
        text=True,
        check=True,
    )
    return run.stdout.strip()


def _base_def(**overrides):
    obj = {
        'repo': 'sample',
        'id': 'drift-audit',
        'name': 'Drift audit',
        'cadence': 'daily',
        'time': '09:00',
        'timezone': 'UTC',
        'cli': 'claude',
        'model': 'm',
        'effort': 'high',
        'gateCmd': 'exit 1',
        'gateTimeoutSec': 30,
        'budgetUsd': 1.5,
        'action': 'plan',
        'prompt': 'Check for drift across modules.',
    }
    obj.update(overrides)
    return obj


def _write_findings_run(state_dir, auto_id, run_id='r20261230T120000Z-1-1'):
    runs_dir = Path(state_dir, 'automations', auto_id, 'runs')
    runs_dir.mkdir(parents=True, exist_ok=True)
    md = runs_dir / f'{run_id}.md'
    md.write_text(
        '# Drift audit\n\n'
        '## Findings\n\n'
        'Intro line.\n\n'
        '## Checkout timeout\n\n'
        '- Found drift.\n\n'
        '```markdown\n'
        '## Gate evidence\n'
        'quoted example inside findings\n'
        '```\n\n'
        '## Gate evidence\n\n'
        '```text\n'
        'raw gate output\n'
        '```\n',
        encoding='utf-8',
    )
    rec = {
        'id': run_id,
        'automationId': auto_id,
        'name': 'Drift audit',
        'trigger': 'manual',
        'periodKey': None,
        'status': 'findings',
        'gateExit': 0,
        'gateTimedOut': False,
        'gateTruncated': False,
        'gateBytes': 12,
        'gateStderr': None,
        'modelCalls': 1,
        'usd': 0.04,
        'spendKnown': True,
        'durationSec': 3,
        'sha': 'a' * 40,
        'action': 'plan',
        'reportPath': str(md),
        'planReady': True,
        'planBriefPath': str(md),
        'issue': None,
        'issueAction': None,
        'error': None,
        'startedAt': '2026-12-30T12:00:00Z',
        'finishedAt': '2026-12-30T12:00:03Z',
    }
    (runs_dir / f'{run_id}.json').write_text(json.dumps(rec), encoding='utf-8')


class AutomationsApiTest(unittest.TestCase):
    def setUp(self):
        h.fresh()
        self.repo1 = os.path.join(h.M, 'repos', 'sample')
        self.repo2 = os.path.join(h.M, 'repos', 'widgetshop')
        _init_git_repo(self.repo1)
        _init_git_repo(self.repo2)
        h.write(os.path.join(h.M, 'conveyor', 'host.json'), json.dumps({
            'host': 'local',
            'main': h.ROOT,
            'records': [
                {'repo': 'sample', 'main': self.repo1, 'ledger': h.L},
                {'repo': 'widgetshop', 'main': self.repo2, 'ledger': h.L2},
            ],
        }))
        # Create a non-admin member account.
        h.ds.cli_action('add', 'bob', 'member', password=h.PW)
        _, self.admin_jar = h.login(user='max')
        _, self.member_jar = h.login(user='bob')

    def _delete(self, path, jar=None, origin=h.U, ctype=h.J, host=h.H):
        headers = list(h.page(origin, ctype, host))
        if jar:
            headers.append(('Cookie', jar.header()))
        return h.call('DELETE', path, b'', headers)

    def _json_of(self, reply):
        return json.loads(reply.body)

    def test_auth_own_page_and_repo_access_guards(self):
        # Bug it catches: automation routes skipping authentication, member-role admin gates,
        # own_page() CSRF checks, or repo validation / isolation.
        # Unauthenticated read routes -> 401.
        for path in ('/api/automations?repo=sample', '/api/automations/drift-audit/runs?repo=sample'):
            with self.subTest(unauth_get=path):
                r = h.get(path, jar=None)
                self.assertEqual(r.status, 401, r)

        # Read route query/repo checks.
        for path, code in [
            ('/api/automations', 400),
            ('/api/automations?repo=sample&extra=1', 400),
            ('/api/automations?repo=missing', 404),
            ('/api/automations/bad..id/runs?repo=sample', 400),
            ('/api/automations/unknown/runs?repo=sample', 404),
        ]:
            with self.subTest(bad_get=path):
                r = h.get(path, jar=self.member_jar)
                self.assertEqual(r.status, code, r)

        # Member can read configured repos.
        r = h.get('/api/automations?repo=sample', jar=self.member_jar)
        self.assertEqual(r.status, 200, r)
        data = self._json_of(r)
        self.assertEqual(data['repo'], 'sample')
        self.assertEqual(data['automations'], [])
        self.assertTrue(data['presets'])

        # Unauthenticated and member mutations -> 401 / 403.
        mutations = [
            ('POST', '/api/automations', _base_def()),
            ('POST', '/api/automations/drift-audit/run', {'repo': 'sample'}),
            ('POST', '/api/automations/drift-audit/toggle', {'repo': 'sample', 'enabled': False}),
            ('DELETE', '/api/automations/drift-audit?repo=sample', None),
        ]
        for method, path, body in mutations:
            with self.subTest(unauth_mut=(method, path)):
                r = h.post(path, body, jar=None) if method == 'POST' else self._delete(path, jar=None)
                self.assertEqual(r.status, 401, r)
            with self.subTest(member_mut=(method, path)):
                r = h.post(path, body, jar=self.member_jar) if method == 'POST' else self._delete(path, jar=self.member_jar)
                self.assertEqual(r.status, 403, r)
            for label, kwargs in [
                ('wrong-origin', {'origin': 'https://evil.example'}),
                ('no-origin', {'origin': None}),
                ('wrong-host', {'host': 'evil.example:8443'}),
                ('wrong-ctype', {'ctype': 'text/plain'}),
            ]:
                with self.subTest(own_page=(method, path, label)):
                    r = (h.post(path, body, jar=self.admin_jar, **kwargs)
                         if method == 'POST'
                         else self._delete(path, jar=self.admin_jar, **kwargs))
                    self.assertEqual(r.status, 403, r)

        # Rejected requests must not write any ruling rows or automations.
        self.assertFalse(h.lines(h.RULINGS))
        self.assertEqual(self._json_of(h.get('/api/automations?repo=sample', jar=self.admin_jar))['automations'], [])

    def test_crud_preset_and_direct_gate_and_repo_isolation(self):
        # Bug it catches: create/edit failing to persist presets or directly edited gateCmd,
        # leaking weekly day on daily edit, dropping createdAt/enabled, or mixing repos.
        # Unknown preset -> 400 (no silent fallback).
        r = h.post('/api/automations', _base_def(gateCmd=None, gatePreset='no-such-preset'), jar=self.admin_jar)
        self.assertEqual(r.status, 400, r)
        self.assertIn('no-such-preset', r.body.decode('utf-8'))

        # Create weekly automation using a preset gate in repo1.
        preset = auto_api.GATE_PRESETS[0]
        r = h.post('/api/automations', _base_def(
            id='weekly-preset',
            name='Weekly preset',
            cadence='weekly',
            day='monday',
            gateCmd=None,
            gatePreset=preset['id'],
            enabled=False,
        ), jar=self.admin_jar)
        self.assertEqual(r.status, 201, r)
        created = self._json_of(r)
        self.assertEqual(created['mode'], 'created')
        auto = created['automation']
        self.assertEqual(auto['day'], 'mon')
        self.assertEqual(auto['gateCmd'], preset['gateCmd'])
        self.assertEqual(auto['gatePreset'], preset['id'])
        self.assertFalse(auto['enabled'])
        created_at = auto['createdAt']
        self.assertTrue(created_at)

        # Repo scoping: widgetshop does not see sample's automation.
        r2 = h.get('/api/automations?repo=widgetshop', jar=self.admin_jar)
        self.assertEqual(r2.status, 200, r2)
        self.assertEqual(self._json_of(r2)['automations'], [])

        # Edit directly changing gateCmd and switching weekly -> daily while omitting enabled.
        r = h.post('/api/automations', _base_def(
            id='weekly-preset',
            name='Daily custom gate',
            cadence='daily',
            gateCmd='echo "drift-found"; exit 0',
        ), jar=self.admin_jar)
        self.assertEqual(r.status, 200, r)
        updated = self._json_of(r)
        self.assertEqual(updated['mode'], 'updated')
        uauto = updated['automation']
        self.assertEqual(uauto['name'], 'Daily custom gate')
        self.assertEqual(uauto['cadence'], 'daily')
        self.assertIsNone(uauto['day'])
        self.assertEqual(uauto['gateCmd'], 'echo "drift-found"; exit 0')
        self.assertIsNone(uauto['gatePreset'])
        self.assertEqual(uauto['createdAt'], created_at)
        self.assertFalse(uauto['enabled'])  # preserved when omitted on edit

        # Toggle on and off.
        r = h.post('/api/automations/weekly-preset/toggle', {'repo': 'sample', 'enabled': True}, jar=self.admin_jar)
        self.assertEqual(r.status, 200, r)
        self.assertTrue(self._json_of(r)['automation']['enabled'])

        r = h.post('/api/automations/weekly-preset/toggle', {'repo': 'sample', 'enabled': False}, jar=self.admin_jar)
        self.assertEqual(r.status, 200, r)
        self.assertFalse(self._json_of(r)['automation']['enabled'])

        # Reject non-boolean enabled.
        r = h.post('/api/automations/weekly-preset/toggle', {'repo': 'sample', 'enabled': 'yes'}, jar=self.admin_jar)
        self.assertEqual(r.status, 400, r)

        # Delete removes automation; subsequent reads/deletes return 404.
        r = self._delete('/api/automations/weekly-preset?repo=sample', jar=self.admin_jar)
        self.assertEqual(r.status, 200, r)
        self.assertEqual(self._json_of(r), {'repo': 'sample', 'deleted': 'weekly-preset'})
        self.assertEqual(h.get('/api/automations/weekly-preset/runs?repo=sample', jar=self.admin_jar).status, 404)
        self.assertEqual(self._delete('/api/automations/weekly-preset?repo=sample', jar=self.admin_jar).status, 404)

    def test_manual_run_and_history_badges(self):
        # Bug it catches: manual run mishandling gate exit 1/2 or run history dropping status badge metadata
        # for findings, skipped, and gate-failed.
        r = h.post('/api/automations', _base_def(id='gate-check', gateCmd='exit 1'), jar=self.admin_jar)
        self.assertEqual(r.status, 201, r)

        # Gate exit 1 -> skipped, $0 spend.
        r = h.post('/api/automations/gate-check/run', {'repo': 'sample'}, jar=self.admin_jar)
        self.assertEqual(r.status, 200, r)
        skip_res = self._json_of(r)
        self.assertEqual(skip_res['status'], 'skipped')
        self.assertEqual(skip_res['badge'], {'label': 'Skipped', 'tone': 'muted'})
        self.assertEqual(skip_res['run']['usd'], 0)
        self.assertEqual(skip_res['run']['modelCalls'], 0)

        # Edit gate to exit 2 -> gate-failed, $0 spend.
        r = h.post('/api/automations', _base_def(id='gate-check', gateCmd='exit 2'), jar=self.admin_jar)
        self.assertEqual(r.status, 200, r)
        r = h.post('/api/automations/gate-check/run', {'repo': 'sample'}, jar=self.admin_jar)
        self.assertEqual(r.status, 200, r)
        fail_res = self._json_of(r)
        self.assertEqual(fail_res['status'], 'gate-failed')
        self.assertEqual(fail_res['badge'], {'label': 'Gate failed', 'tone': 'error'})
        self.assertEqual(fail_res['run']['usd'], 0)
        self.assertEqual(fail_res['run']['modelCalls'], 0)

        # Add a findings run record (matching engine schema) and verify GET /runs exposes all three badge statuses.
        _write_findings_run(_state_dir_for(self.repo1), 'gate-check')
        r = h.get('/api/automations/gate-check/runs?repo=sample', jar=self.member_jar)
        self.assertEqual(r.status, 200, r)
        hist = self._json_of(r)
        self.assertEqual(hist['repo'], 'sample')
        self.assertEqual(hist['automationId'], 'gate-check')
        by_status = {entry['status']: entry['badge'] for entry in hist['runs']}
        self.assertEqual(by_status['findings'], {'label': 'Findings', 'tone': 'warn'})
        self.assertEqual(by_status['skipped'], {'label': 'Skipped', 'tone': 'muted'})
        self.assertEqual(by_status['gate-failed'], {'label': 'Gate failed', 'tone': 'error'})
        findings_entry = next(entry for entry in hist['runs'] if entry['status'] == 'findings')
        # Bug it catches: extract_findings() truncating at the first ## heading or fenced ## Gate evidence inside findings.
        self.assertIn('Intro line.', findings_entry['findingsMarkdown'])
        self.assertIn('## Checkout timeout', findings_entry['findingsMarkdown'])
        self.assertIn('- Found drift.', findings_entry['findingsMarkdown'])
        self.assertIn('quoted example inside findings', findings_entry['findingsMarkdown'])
        self.assertNotIn('raw gate output', findings_entry['findingsMarkdown'])
        self.assertEqual(findings_entry['findingsSummary'], 'Intro line.')
        self.assertIn('# Drift audit', findings_entry['reportMarkdown'])

        # Missing report file and symlink outside runs/ must report findingsError explicitly.
        runs_dir = Path(_state_dir_for(self.repo1), 'automations', 'gate-check', 'runs')
        outside_md = Path(h.M, 'secret-outside.md')
        outside_md.write_text('do not leak\n', encoding='utf-8')
        symlink_md = runs_dir / 'r-sym.md'
        symlink_md.symlink_to(outside_md)
        sym_rec = {
            'id': 'r-sym',
            'automationId': 'gate-check',
            'status': 'findings',
            'reportPath': str(symlink_md),
            'planReady': True,
            'startedAt': '2026-12-30T11:00:00Z',
        }
        missing_rec = {
            'id': 'r-miss',
            'automationId': 'gate-check',
            'status': 'findings',
            'reportPath': str(runs_dir / 'does-not-exist.md'),
            'planReady': True,
            'startedAt': '2026-12-30T10:00:00Z',
        }
        (runs_dir / 'r-sym.json').write_text(json.dumps(sym_rec), encoding='utf-8')
        (runs_dir / 'r-miss.json').write_text(json.dumps(missing_rec), encoding='utf-8')
        r_err = h.get('/api/automations/gate-check/runs?repo=sample', jar=self.member_jar)
        self.assertEqual(r_err.status, 200, r_err)
        by_id = {entry['id']: entry for entry in self._json_of(r_err)['runs']}
        self.assertIn('symlink', by_id['r-sym']['findingsError'].lower())
        self.assertNotIn('do not leak', json.dumps(by_id['r-sym']))
        self.assertIn('missing', by_id['r-miss']['findingsError'].lower())

        # List view also enriches state.badge, lastUsd, lastSpendKnown, and gateExit from the real last run record.
        r = h.get('/api/automations?repo=sample', jar=self.member_jar)
        self.assertEqual(r.status, 200, r)
        item = self._json_of(r)['automations'][0]
        self.assertEqual(item['state']['lastStatus'], 'gate-failed')
        self.assertEqual(item['state']['badge'], {'label': 'Gate failed', 'tone': 'error'})
        self.assertEqual(item['state']['lastUsd'], 0)
        self.assertIs(item['state']['lastSpendKnown'], True)
        self.assertEqual(item['state']['gateExit'], 2)

    def test_remote_ssh_host_script_does_not_probe_record_locally(self):
        # Bug it catches: automation routes failing on two-machine SSH setups where records[].main only exists remotely
        # or omitting portable_path() for macOS Homebrew tools.
        remote_main = '/nonexistent-remote-host/repo/alpha'
        seen = []

        def fake_exec(host, target, script, stdin_text, timeout):
            seen.append((host, target, script, stdin_text, timeout))
            return None, subprocess.CompletedProcess(['ssh'], 0, '[]\n', '')

        with patch.object(h.ds._control, 'conveyor_host', return_value=('buildbox', 'ops@buildbox', '/opt/conv', {'alpha': remote_main})), \
                patch.object(auto_api._tracker, 'exec_host_script', side_effect=fake_exec):
            r = h.get('/api/automations?repo=alpha', jar=self.admin_jar)
        self.assertEqual(r.status, 200, r)
        self.assertEqual(len(seen), 1)
        host, target, script, _, _ = seen[0]
        self.assertEqual((host, target), ('buildbox', 'ops@buildbox'))
        self.assertIn('p_path', script)
        self.assertIn(f"CONVEYOR_MAIN={remote_main}", script)

    def test_manual_run_failed_status_returns_502_with_run_record(self):
        # Bug it catches: losing persisted failed run record when manual `conveyor.sh automation run` exits 1.
        failed_rec = {
            'id': 'r1',
            'automationId': 'drift-audit',
            'status': 'failed',
            'error': 'lane ask exited 1',
            'usd': 0.02,
        }
        proc = subprocess.CompletedProcess(['bash'], 1, json.dumps(failed_rec) + '\n', '')
        with patch.object(auto_api._tracker, 'exec_host_script', return_value=(None, proc)):
            r = h.post('/api/automations/drift-audit/run', {'repo': 'sample'}, jar=self.admin_jar)
        self.assertEqual(r.status, 502, r)
        data = self._json_of(r)
        self.assertEqual(data['status'], 'failed')
        self.assertEqual(data['badge'], {'label': 'Failed', 'tone': 'error'})
        self.assertEqual(data['run']['error'], 'lane ask exited 1')


if __name__ == '__main__':
    unittest.main()

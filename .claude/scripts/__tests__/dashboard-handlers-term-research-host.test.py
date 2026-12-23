# SPDX-License-Identifier: Apache-2.0
"""Host-file lanes.research precedence, fallback, and invalid-pack tests (#4011 slice 1)."""
import json
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

import dashboard_handlers as dh
from dashboard_handlers import ds

CONVEYOR_DIR = os.path.join(ds.PLUGIN_ROOT, 'conveyor')
if CONVEYOR_DIR not in sys.path:
    sys.path.insert(0, CONVEYOR_DIR)

from pylib.snapshot import facts as snap_facts


def _init_repo(path, pack=None, remote_url=None):
    os.makedirs(path, exist_ok=True)
    subprocess.run(['git', '-C', path, 'init', '-q', '-b', 'main'], check=True)
    subprocess.run(['git', '-C', path, 'config', 'user.email', 'test@example.com'], check=True)
    subprocess.run(['git', '-C', path, 'config', 'user.name', 'Test'], check=True)
    dh.write(os.path.join(path, 'README.md'), 'init\n')
    if pack is not None:
        dh.write(os.path.join(path, '.conveyor', 'project.json'), json.dumps(pack))
    else:
        dh.write(os.path.join(path, '.conveyor', 'project.json'), json.dumps({}))
    if remote_url:
        subprocess.run(['git', '-C', path, 'remote', 'add', 'origin', remote_url], check=True)
    subprocess.run(['git', '-C', path, 'add', '.'], check=True)
    subprocess.run(['git', '-C', path, 'commit', '-qm', 'init'], check=True)
    return path


def _add_detached_wt(repo, wt):
    subprocess.run(['git', '-C', repo, 'worktree', 'add', '-q', '--detach', wt], check=True)
    return wt


class ResearchHostConfigTests(unittest.TestCase):
    def setUp(self):
        dh.fresh()

    def _write_host(self, records, **extra):
        doc = {'host': socket.gethostname().split('.')[0], **extra, 'records': records}
        dh.write(os.path.join(dh.M, 'conveyor', 'host.json'), json.dumps(doc))

    def test_shared_reader_precedence_fallback_and_validation(self):
        # Bug (#4011 slice 1): read_research_lane must prefer host-file fields, fall back to pack, prevent
        # cross-CLI model/effort leakage, and still reject invalid pack or host lanes.research definitions.
        host = {'records': [{'repo': 'api', 'main': '/srv/api', 'lanes': {'research': {
            'worktree': '/srv/api-research', 'cli': 'codex', 'model': 'gpt-6.2-sol', 'effort': 'high',
        }}}]}
        pack = {'lanes': {'research': {'cli': 'claude', 'model': 'claude-opus-5-5', 'effort': 'low'}}}

        # Host values win over pack values.
        self.assertEqual(
            snap_facts.read_research_lane(host, pack, main='/srv/api', repo='api'),
            ({'cli': 'codex', 'model': 'gpt-6.2-sol', 'effort': 'high', 'worktree': '/srv/api-research'}, None),
        )
        # Host-only with empty pack succeeds.
        self.assertEqual(
            snap_facts.read_research_lane(host, {}, main='/srv/api', repo='api'),
            ({'cli': 'codex', 'model': 'gpt-6.2-sol', 'effort': 'high', 'worktree': '/srv/api-research'}, None),
        )
        # Worktree-only host record falls back to pack, or returns missing when pack is empty.
        wt_only = {'records': [{'repo': 'api', 'main': '/srv/api', 'lanes': {'research': {'worktree': '/w'}}}]}
        self.assertEqual(
            snap_facts.read_research_lane(wt_only, pack, main='/srv/api', repo='api'),
            ({'cli': 'claude', 'model': 'claude-opus-5-5', 'effort': 'low', 'worktree': '/w'}, None),
        )
        self.assertEqual(snap_facts.read_research_lane(wt_only, {}, main='/srv/api', repo='api'), (None, 'missing'))

        # Host overriding cli alone does not carry pack model/effort across CLIs.
        cli_only = {'records': [{'repo': 'api', 'main': '/srv/api', 'lanes': {'research': {'cli': 'codex'}}}]}
        self.assertEqual(snap_facts.read_research_lane(cli_only, pack, main='/srv/api', repo='api'), ({'cli': 'codex'}, None))

        # Host overriding model or effort alone on same CLI keeps the pack's remaining fields.
        eff_only = {'records': [{'repo': 'api', 'main': '/srv/api', 'lanes': {'research': {'effort': 'medium'}}}]}
        self.assertEqual(
            snap_facts.read_research_lane(eff_only, pack, main='/srv/api', repo='api'),
            ({'cli': 'claude', 'model': 'claude-opus-5-5', 'effort': 'medium'}, None),
        )

        # Invalid pack lanes.research reports invalid-pack even when host.json is valid.
        for bad_pack in (
            {'lanes': 'bad'},
            {'lanes': {'research': 'bad'}},
            {'lanes': {'research': {'cli': 'bash', 'model': 'm', 'effort': 'low'}}},
            {'lanes': {'research': {'cli': 'claude', 'model': '', 'effort': 'low'}}},
            {'lanes': {'research': {'cli': 'claude', 'model': 'm', 'effort': 123}}},
        ):
            self.assertEqual(
                snap_facts.read_research_lane(host, bad_pack, main='/srv/api', repo='api'),
                (None, 'invalid-pack'),
                f'expected invalid-pack for bad pack {bad_pack!r}',
            )

        # Invalid host lanes.research reports invalid-host.
        for bad_lanes in (
            'bad',
            {'research': 'bad'},
            {'research': {'cli': 'bash'}},
            {'research': {'cli': 'codex', 'model': ''}},
            {'research': {'worktree': 123}},
        ):
            bad_host = {'records': [{'repo': 'api', 'main': '/srv/api', 'lanes': bad_lanes}]}
            self.assertEqual(
                snap_facts.read_research_lane(bad_host, {}, main='/srv/api', repo='api'),
                (None, 'invalid-host'),
                f'expected invalid-host for bad host lanes {bad_lanes!r}',
            )

    def test_remote_host_record_lookup_never_probes_remote_main(self):
        # Bug (#4011 slice 1): matching host.json records by main alone failed on remote SSH setups and could stat
        # remote records[].main paths on the local filesystem.
        remote_host = {
            'host': 'buildbox',
            'ssh': 'buildbox',
            'main': '/remote/app',
            'records': [{
                'repo': 'app',
                'main': '/remote/app',
                'lanes': {'research': {'cli': 'opencode', 'model': 'opencode:p/m', 'effort': 'low'}},
            }],
        }
        with mock.patch.object(os.path, 'exists', side_effect=AssertionError('must not probe remote path')), \
                mock.patch.object(os.path, 'samefile', side_effect=AssertionError('must not samefile remote path')):
            self.assertEqual(
                snap_facts.read_research_lane(remote_host, {}, main='/local/app', repo='app'),
                ({'cli': 'opencode', 'model': 'opencode:p/m', 'effort': 'low'}, None),
            )
            self.assertEqual(
                snap_facts.read_research_lane(remote_host, {}, main='/local/app'),
                (None, 'missing'),
            )
            with mock.patch.object(snap_facts, 'readjson', return_value=remote_host):
                self.assertEqual(snap_facts.research_worktree('/unused', '/local/app', '/home/u'), '')

    def test_term_lane_uses_host_research_config_and_reports_invalid_pack(self):
        # Bug (#4011 slice 1): _term_read_research() read only .conveyor/project.json, ignoring host-file
        # cli/model/effort and failing to launch a host-only Research lane.
        api = _init_repo(os.path.join(dh.M, 'api'))
        wt = _add_detached_wt(api, f'{api}-research')
        api_real = os.path.realpath(api)
        wt_real = os.path.realpath(wt)

        # Host-only config with empty pack exposes researchClis/researchModels (folding Antigravity slug).
        self._write_host([{'repo': 'api', 'main': api, 'lanes': {'research': {
            'worktree': wt, 'cli': 'antigravity', 'model': 'gemini-4-neon-high',
        }}}])
        self.assertEqual(ds.term_research_clis(), {'api': 'antigravity'})
        self.assertEqual(ds.term_research_models(), {'api': 'gemini-4-neon'})

        # Host choice overrides pack choice.
        pack_path = os.path.join(api, '.conveyor', 'project.json')
        dh.write(pack_path, json.dumps({'lanes': {'research': {'cli': 'claude', 'model': 'cl-1', 'effort': 'low'}}}))
        self._write_host([{'repo': 'api', 'main': api, 'lanes': {'research': {
            'worktree': wt, 'cli': 'codex', 'model': 'cx-host', 'effort': 'high',
        }}}])
        self.assertEqual(ds.term_research_clis(), {'api': 'codex'})
        self.assertEqual(ds.term_research_models(), {'api': 'cx-host'})

        # Invalid pack still reports invalid-pack and omits from researchClis even when host.json is valid.
        dh.write(pack_path, json.dumps({'lanes': {'research': {'cli': 'bash', 'model': 'm', 'effort': 'low'}}}))
        self.assertEqual(ds.term_research_clis(), {})
        self.assertEqual(ds._term_read_research(api_real, repo='api'), (None, 'invalid-pack'))

        # Bug caught (#4011 slice 1 E5): valid pack with invalid host lanes.research must blame host.json, not pack.
        dh.write(pack_path, json.dumps({'lanes': {'research': {'cli': 'claude', 'model': 'cl-pack', 'effort': 'low'}}}))
        self._write_host([{'repo': 'api', 'main': api, 'lanes': {'research': {'worktree': wt, 'cli': 'bash'}}}])
        with self.assertRaises(ds.Refused) as ctx:
            ds.term_create_lane_research('api', 'claude', 'tester')
        self.assertIn('conveyor/host.json', str(ctx.exception))
        self.assertNotIn('.conveyor/project.json', str(ctx.exception))

        # Pack-only with worktree-only host record works as today.
        dh.write(pack_path, json.dumps({'lanes': {'research': {'cli': 'claude', 'model': 'cl-pack', 'effort': 'low'}}}))
        self._write_host([{'repo': 'api', 'main': api, 'lanes': {'research': {'worktree': wt}}}])
        self.assertEqual(ds.term_research_clis(), {'api': 'claude'})
        self.assertEqual(ds.term_research_models(), {'api': 'cl-pack'})

        # Verify remote-SSH term_research_clis/models read host-file config with zero SSH calls.
        remote_dir = tempfile.mkdtemp(prefix='rh-remote.')
        self.addCleanup(shutil.rmtree, remote_dir, True)
        rapp = _init_repo(os.path.join(remote_dir, 'app'), remote_url='git@github.com:org/app.git')
        rwt = _add_detached_wt(rapp, f'{rapp}-research')
        dh.write(os.path.join(dh.M, 'conveyor', 'host.json'), json.dumps({
            'host': 'buildbox', 'ssh': 'buildbox', 'main': '/remote/app',
            'records': [{'repo': 'app', 'main': '/remote/app', 'lanes': {'research': {
                'worktree': rwt, 'cli': 'codex', 'model': 'cx-remote', 'effort': 'high',
            }}}],
        }))
        with mock.patch.object(ds, 'run_script', side_effect=AssertionError('must not invoke ssh')):
            self.assertEqual(ds.term_research_clis(), {'app': 'codex'})
            self.assertEqual(ds.term_research_models(), {'app': 'cx-remote'})
        self.assertTrue(os.path.isdir(wt_real))

    def _enroll_and_unlock(self):
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        _, jar = dh.login()
        self.assertEqual(dh.call('POST', '/api/terms/unlock', {}, dh.page(), jar, jar).status, 200)
        return jar

    def _parse_ndjson(self, body):
        return [json.loads(line) for line in body.decode('utf-8').splitlines() if line.strip()]

    def test_research_setup_catalog_states(self):
        # Bug (#4011 slice 2): GET /api/terms must expose researchSetup states for setup (default & registered),
        # no-checkout (without probing remote main), invalid-pack, and invalid-host, omitting configured repos.
        api = _init_repo(os.path.join(dh.M, 'api'))
        reg = _init_repo(os.path.join(dh.M, 'reg'))
        reg_wt = os.path.join(dh.M, 'custom-reg-wt')
        bad_pack = _init_repo(os.path.join(dh.M, 'badp'), pack={'lanes': {'research': {'cli': 'nope'}}})
        bad_host = _init_repo(os.path.join(dh.M, 'badh'))
        done = _init_repo(os.path.join(dh.M, 'done'), pack={'lanes': {'research': {'cli': 'claude', 'model': 'cl-1', 'effort': 'low'}}})
        self._write_host([
            {'repo': 'api', 'main': api},
            {'repo': 'reg', 'main': reg, 'lanes': {'research': {'worktree': reg_wt}}},
            {'repo': 'badp', 'main': bad_pack},
            {'repo': 'badh', 'main': bad_host, 'lanes': {'research': {'cli': 'nope'}}},
            {'repo': 'done', 'main': done},
        ])
        jar = self._enroll_and_unlock()
        cap = dh.get('/api/terms', jar).json()
        setup = cap['researchSetup']
        self.assertNotIn('done', setup)
        self.assertEqual(setup['api']['status'], 'setup')
        self.assertEqual(setup['api']['folder'], f'{os.path.realpath(api)}-research')
        self.assertFalse(setup['api']['registered'])
        self.assertEqual(setup['api']['defaultCli'], 'claude')
        self.assertEqual(setup['api']['defaultModel'], 'claude-fable-5-2')
        self.assertEqual(setup['api']['defaultEffort'], 'medium')
        self.assertEqual(setup['reg']['status'], 'setup')
        self.assertEqual(setup['reg']['folder'], reg_wt)
        self.assertTrue(setup['reg']['registered'])
        self.assertEqual(setup['badp']['status'], 'invalid-pack')
        self.assertIn('.conveyor/project.json', setup['badp']['error'])
        self.assertEqual(setup['badh']['status'], 'invalid-host')
        self.assertIn('conveyor/host.json', setup['badh']['error'])

        # Remote-only record reports no-checkout without probing remote main or calling ssh.
        dh.write(os.path.join(dh.M, 'conveyor', 'host.json'), json.dumps({
            'host': 'buildbox', 'ssh': 'buildbox', 'main': '/remote/app',
            'records': [{'repo': 'app', 'main': '/remote/app'}],
        }))
        with mock.patch.object(ds, 'run_script', side_effect=AssertionError('must not invoke ssh')):
            rsetup = ds.term_research_setup()
        self.assertEqual(rsetup['app']['status'], 'no-checkout')
        self.assertIn('no main checkout', rsetup['app']['error'])

    def _setup_fixture(self):
        api = _init_repo(os.path.join(dh.M, 'api'))
        badp = _init_repo(os.path.join(dh.M, 'badp'), pack={'lanes': {'research': {'cli': 'nope'}}})
        done = _init_repo(os.path.join(dh.M, 'done'), pack={'lanes': {'research': {'cli': 'claude', 'model': 'cl-1', 'effort': 'low'}}})
        self._write_host([
            {'repo': 'api', 'main': api},
            {'repo': 'badp', 'main': badp},
            {'repo': 'done', 'main': done},
        ])
        dh.write(os.path.join(api, 'conveyor', 'state', 'clis.json'), json.dumps({'clis': {
            'claude': ['claude-fable-5-2', 'claude-opus-5-5'],
            'codex': ['cx-1'],
        }}))
        return api, os.path.join(dh.M, 'conveyor', 'host.json'), self._enroll_and_unlock()

    def test_research_setup_auth_and_validation(self):
        # Bug (#4011 slice 2): POST /api/terms/research/setup must refuse unauthorized, wrong-origin, non-admin,
        # invalid body/model/effort, invalid-pack, and already-configured requests without saving anything.
        _, host_path, jar = self._setup_fixture()
        valid_body = {'repo': 'api', 'cli': 'claude', 'model': 'claude-fable-5-2', 'effort': 'medium'}
        self.assertEqual(dh.post('/api/terms/research/setup', valid_body, {}).status, 401)
        self.assertEqual(dh.call('POST', '/api/terms/research/setup', valid_body, [('Origin', 'https://evil.example')], jar, jar).status, 403)
        self.assertIsNone(dh.cli_add('viewer', dh.PW + '!', admin=False))
        _, vjar = dh.login(user='viewer', password=dh.PW + '!')
        self.assertEqual(dh.post('/api/terms/research/setup', valid_body, vjar).status, 403)
        for bad in (
            {'repo': 'api', 'cli': 'claude'},
            {'repo': 'api', 'cli': 'claude', 'model': 'claude-fable-5-2', 'extra': 1},
            {'repo': 'api', 'cli': 'claude', 'model': 'not-listed', 'effort': 'medium'},
            {'repo': 'api', 'cli': 'codex', 'model': 'claude-fable-5-2', 'effort': 'medium'},
            {'repo': 'api', 'cli': 'claude', 'model': 'claude-fable-5-2', 'effort': 'bogus'},
        ):
            r = dh.post('/api/terms/research/setup', bad, jar)
            self.assertEqual(r.status, 400, f'expected 400 for {bad!r}, got {r.status} {r.body!r}')
        self.assertEqual(dh.post('/api/terms/research/setup', {**valid_body, 'repo': 'badp'}, jar).status, 409)
        self.assertEqual(dh.post('/api/terms/research/setup', {**valid_body, 'repo': 'done'}, jar).status, 409)
        with open(host_path, encoding='utf-8') as f:
            self.assertNotIn('lanes', json.load(f)['records'][0])

    def test_research_setup_stream_persist_retry_and_rollback(self):
        # Bug (#4011 slice 2): POST /api/terms/research/setup must stream progress lines under TERM_LOCAL_SESSIONS_LOCK,
        # keep host.json clean on failed first setup, reject silent skips, and persist without changing project checkout.
        api, host_path, jar = self._setup_fixture()
        valid_body = {'repo': 'api', 'cli': 'claude', 'model': 'claude-fable-5-2', 'effort': 'medium'}
        before_status = subprocess.run(['git', '-C', api, 'status', '--porcelain'], capture_output=True, text=True, check=True).stdout
        fake_conv = os.path.join(dh.M, 'fake-conveyor.sh')
        mode_file = os.path.join(dh.M, 'fake-mode')
        dh.write(fake_conv, (
            '#!/usr/bin/env bash\n'
            f'mode=$(cat "{mode_file}")\n'
            'if [ "$mode" = "fail" ]; then\n'
            '  echo "conveyor: preparing worktree"\n'
            '  echo "conveyor: sandbox unavailable on this host" >&2\n'
            '  exit 1\n'
            'fi\n'
            'if [ "$mode" = "skip" ]; then\n'
            '  echo "conveyor: research lane (claude) skipped: Claude Code is not installed"\n'
            '  exit 0\n'
            'fi\n'
            'echo "conveyor: made the research lane worktree"\n'
            f'python3 -c \'import json,sys; p="{host_path}"; d=json.load(open(p)); '
            'r=[x for x in d["records"] if x["repo"]=="api"][0]; '
            'r["lanes"]={"research":{"worktree":sys.argv[1]+"-research","cli":sys.argv[2],"model":sys.argv[3],"effort":sys.argv[4]}}; '
            'json.dump(d,open(p,"w"))\' "$CONVEYOR_MAIN" "$5" "$7" "$9"\n'
            'echo "conveyor: start the research lane"\n'
        ), mode=0o755)
        real_popen = subprocess.Popen
        lock_states = []

        def spy_popen(args, *rest, **kwargs):
            if isinstance(args, (list, tuple)) and fake_conv in args:
                lock_states.append(ds.TERM_LOCAL_SESSIONS_LOCK.locked())
            return real_popen(args, *rest, **kwargs)

        with mock.patch.object(ds._term_foreman, '_term_foreman_script', return_value=fake_conv), \
                mock.patch.object(subprocess, 'Popen', side_effect=spy_popen):
            dh.write(mode_file, 'fail')
            evs_fail = self._parse_ndjson(dh.post('/api/terms/research/setup', valid_body, jar).body)
            self.assertEqual(evs_fail[-1]['type'], 'error')
            self.assertIn('sandbox unavailable on this host', evs_fail[-1]['error'])
            with open(host_path, encoding='utf-8') as f:
                self.assertNotIn('lanes', json.load(f)['records'][0])
            self.assertNotIn('api', dh.get('/api/terms', jar).json()['researchClis'])

            dh.write(mode_file, 'skip')
            evs_skip = self._parse_ndjson(dh.post('/api/terms/research/setup', valid_body, jar).body)
            self.assertEqual(evs_skip[-1]['type'], 'error')
            self.assertIn('Claude Code is not installed', evs_skip[-1]['error'])
            with open(host_path, encoding='utf-8') as f:
                self.assertNotIn('lanes', json.load(f)['records'][0])

            dh.write(mode_file, 'ok')
            r_ok = dh.post('/api/terms/research/setup', valid_body, jar)
            self.assertEqual(r_ok.status, 200)
            evs_ok = self._parse_ndjson(r_ok.body)
            self.assertEqual([e['line'] for e in evs_ok if e['type'] == 'progress'], [
                'conveyor: made the research lane worktree',
                'conveyor: start the research lane',
            ])
            self.assertEqual(evs_ok[-1], {'type': 'done', **valid_body})
            self.assertTrue(all(lock_states) and len(lock_states) == 3)

        after_status = subprocess.run(['git', '-C', api, 'status', '--porcelain'], capture_output=True, text=True, check=True).stdout
        self.assertEqual(after_status, before_status)
        after = dh.get('/api/terms', jar).json()
        self.assertEqual(after['researchClis']['api'], 'claude')
        self.assertEqual(after['researchModels']['api'], 'claude-fable-5-2')
        self.assertNotIn('api', after['researchSetup'])


if __name__ == '__main__':
    unittest.main()

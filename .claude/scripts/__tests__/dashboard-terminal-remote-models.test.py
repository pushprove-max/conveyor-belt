# SPDX-License-Identifier: Apache-2.0
"""New terminal for a project of a remote build host: the Board's model list."""
import json
import os
import time
import unittest

import dashboard_handlers as dh
from remote_projects_helpers import MODELS, RemoteProjectsCase
from term_lane_helpers import init_main_repo


class RemoteModels(RemoteProjectsCase):
    def test_model_list_is_the_boards_and_is_read_again_after_ten_minutes(self):
        # Bug: a project with no checkout had no models and no reason, and an old checkout had an old list.
        self.assertEqual(dh.get('/api/terms', self.jar).json()['models']['shop']['claude'], [])
        self.assertEqual(self._count('clis'), 0, 'GET /api/terms ran the CLIs')
        got = self._open()
        self.assertEqual(got['models']['shop']['claude'], ['claude-fable-5-2'])
        self.assertEqual(got['models']['shop']['antigravity'], ['gemini-4-neon'])
        self.assertEqual(got['modelFaults'], {'opencode': 'opencode did not give its models: timed out'})
        self._open()
        self.assertEqual(self._count('clis'), 1)
        self._report(time.time() - 601, self.clis_doc)
        self._open()
        self.assertEqual(self._count('clis'), 2)

    def test_start_checks_the_model_in_the_boards_list(self):
        # Bug: the start read the project's own clis.json, which a new checkout does not have.
        self._report(time.time() - 3600, {'clis': MODELS})
        self.assertEqual(self._start(model='claude-old').status, 400)
        self.assertEqual(self._start(model='claude-fable-5-2', effort='nope').status, 400)
        self.assertEqual(self._start(model='claude-fable-5-2').status, 201)
        self.assertEqual(self._count('clis'), 0, 'a start needs a list, not a new one')

    def test_failed_read_gives_the_reason_and_cli_default_starts(self):
        # Bug: a list that could not be read showed only "CLI default", with no reason.
        self.clis_answer = (1, 'conveyor: the control record cannot be read\n')
        faults = self._open()['modelFaults']
        self.assertEqual(sorted(faults), ['antigravity', 'claude', 'codex', 'opencode'])
        self.assertIn('the control record cannot be read', faults['claude'])
        self.assertEqual(self._start().status, 201)
        self.clis_answer = (0, '')
        self.clis_doc = {'clis': {'claude': ['claude-fable-5-2']}}
        faults = self._open()['modelFaults']
        self.assertNotIn('claude', faults)
        self.assertIn('not installed on this machine', faults['codex'])

    def test_board_on_the_build_host_works_as_before(self):
        # Bug: the copy or the Board's list was used on one machine, where each checkout has its own report.
        shop = init_main_repo(os.path.join(self.parent, 'local-shop'))
        dh.write(os.path.join(shop, 'conveyor', 'state', 'clis.json'), json.dumps({'clis': {'claude': ['claude-opus-5-5']}}))
        self._report(time.time(), {'clis': MODELS})
        self.hosts = {'local': True, 'main': self.board, 'records': [
            {'repo': 'shop', 'main': shop}, {'repo': 'gone', 'main': os.path.join(self.parent, 'gone')}]}
        self._write_hosts()
        got = self._open()
        self.assertEqual(got, {k: v for k, v in dh.get('/api/terms', self.jar).json().items() if k in got})
        self.assertEqual(got['models'], {'shop': {'claude': ['claude-opus-5-5'], 'codex': [], 'opencode': [], 'antigravity': []}})
        self.assertEqual(set(got), {'models', 'efforts', 'researchSetup'})
        self.assertEqual(self._start(model='claude-opus-5-5').status, 201)
        self.assertEqual(self.sessions[0]['cwd'], os.path.realpath(shop))
        self.assertEqual(self._start(repo='gone').status, 409)
        self.assertEqual((self._count('clis'), self._count('clone'), self._count('ssh')), (0, 0, 0))

    def test_models_route_needs_terminal_access_and_an_empty_body(self):
        # Bug: a user with no terminal access could make the Board run every CLI.
        self.assertEqual(dh.post('/api/terms/models', {'x': 1}, self.jar).status, 400)
        self.assertEqual(dh.post('/api/terms/models', {}, {}).status, 401)
        self.assertIsNone(dh.cli_add('viewer', dh.PW + '!', admin=False))
        _, viewer = dh.login(user='viewer', password=dh.PW + '!')
        self.assertEqual(dh.post('/api/terms/models', {}, viewer).status, 403)
        self.assertEqual(self._count('clis'), 0)


if __name__ == '__main__':
    unittest.main()

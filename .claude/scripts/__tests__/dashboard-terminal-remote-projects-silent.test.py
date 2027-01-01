# SPDX-License-Identifier: Apache-2.0
"""New terminal for a project of a remote build host that does not answer: a start uses only the project's own copy."""
import json
import os
import subprocess
import unittest

import dashboard_handlers as dh
from remote_projects_helpers import URL, RemoteProjectsCase


class RemoteProjectsSilent(RemoteProjectsCase):
    def test_foreman_starts_in_the_copy_while_the_build_host_is_silent(self):
        # Bug: with no network the start was refused before the launcher ran, also with the checkout here (#4783).
        self.assertEqual(self._start().status, 201)
        self.remote_answer = (255, '', 'ssh: connect to host buildbox port 22: No route to host')
        r = self._start(cli='codex')
        self.assertEqual(r.status, 201, r.body)
        self.assertEqual(self.sessions[1]['cwd'], os.path.realpath(self.dest))
        self.assertIn('No route to host', r.json()['hostFault'])
        self.assertIn('git.example.com/acme/shop', r.json()['hostFault'])
        # A fork in the place of the copy is not the project: it has another address than the saved one.
        subprocess.run(['git', '-C', self.dest, 'remote', 'set-url', 'origin', URL.replace('acme', 'other')], check=True)
        self.assertEqual((self._start(cli='codex').status, len(self.sessions)), (409, 2))

    def test_wizard_copy_with_no_saved_address_starts_when_the_user_confirms_it(self):
        # Bug: an older Board saved the address of a copy only when the lookup by name missed it. With no network, a start
        # in such a copy was refused before the Board looked for the copy, and nothing could start a Foreman there.
        self._older_wizard_copy()
        self.remote_answer = (255, '', 'ssh: connect to host buildbox port 22: No route to host')
        text = self._refused(409)
        self.assertIn('No route to host', text)
        self.assertIn(f'{os.path.realpath(self.dest)} has the address git.example.com/acme/shop', text)
        r = self._start(cli='codex', confirmedCheckout=self._asked())
        self.assertEqual(r.status, 201, r.body)
        self.assertEqual(self.sessions[0]['cwd'], os.path.realpath(self.dest))
        self.assertIn('git.example.com/acme/shop', r.json()['hostFault'])
        self.assertEqual(self._count('clone'), 1)

    def test_wizard_copy_whose_pack_names_upstream_starts_when_the_user_confirms_it(self):
        # Bug: with no network and no saved address, a copy whose pack names another remote than origin was refused, and
        # the user had no way to confirm it.
        source = os.path.join(os.path.dirname(self.parent), 'source')
        dh.write(os.path.join(source, '.conveyor', 'project.json'), '{"remote": "upstream"}')
        subprocess.run(['git', '-C', source, 'commit', '-qam', 'remote'], check=True)
        subprocess.run(['git', '-C', source, 'push', '-q', self.origin, 'main'], check=True)
        self._older_wizard_copy()
        remotes = subprocess.run(['git', '-C', self.dest, 'remote'], capture_output=True, text=True, check=True).stdout
        self.assertEqual(remotes, 'upstream\n')
        subprocess.run(['git', '-C', self.dest, 'gc', '-q'], check=True)
        self._self_heals_address('https://git.example.com/acme/shop')
        self.remote_answer = (255, '', 'ssh: connect to host buildbox port 22: No route to host')
        r = self._start(cli='codex', confirmedCheckout=self._asked())
        self.assertEqual(r.status, 201, r.body)
        self.assertEqual(self.sessions[0]['cwd'], os.path.realpath(self.dest))

    def test_fork_that_the_self_heals_cache_names_does_not_start_unasked(self):
        # Bug: the build host's origin can be a fork beside the remote that the pack there names. The Self-heals cache has
        # the address of origin, so with no network a clone of the fork here started and was saved as the project.
        subprocess.run(['git', 'clone', '-q', URL.replace('acme', 'other'), self.dest], check=True)
        self._self_heals_address('https://git.example.com/other/shop')
        self.remote_answer = (255, '', 'ssh: connect to host buildbox port 22: No route to host')
        self.assertIn('has the address git.example.com/other/shop', self._refused(409))
        self.assertFalse(os.path.exists(self._saved_addresses()))

    def test_checkout_changed_after_the_question_is_asked_about_again(self):
        # Bug: a fork that took the copy's place after the question started on the answer for the copy, or a confirmed
        # address was saved as one that the build host gave.
        subprocess.run(['git', 'clone', '-q', URL, self.dest], check=True)
        self.remote_answer = (255, '', 'ssh: connect to host buildbox port 22: No route to host')
        asked = self._asked()
        subprocess.run(['git', '-C', self.dest, 'remote', 'set-url', 'origin', URL.replace('acme', 'other')], check=True)
        r = self._start(cli='codex', confirmedCheckout=asked)
        self.assertEqual((r.status, self.sessions), (409, []), r.body)
        self.assertIn('has the address git.example.com/other/shop', r.body.decode())
        self.assertEqual(self._start(cli='codex', confirmedCheckout=r.headers['X-Confirm-Checkout']).status, 201)
        self.assertFalse(os.path.exists(self._saved_addresses()))

    def test_confirmed_start_uses_no_other_checkout_when_the_build_host_answers_again(self):
        # Bug: the build host answered between the question and the confirmation with another repository, and the start
        # that the user confirmed for this checkout copied that repository and ran there.
        here = self.dest + '-mine'  # not the copy's place, which is free for a copy
        subprocess.run(['git', 'clone', '-q', URL, here], check=True)
        self.remote_answer = (255, '', 'ssh: connect to host buildbox port 22: No route to host')
        asked = self._asked()
        self.remote_answer = (0, URL.replace('acme', 'other') + '\n', '')
        r = self._start(cli='codex', confirmedCheckout=asked)
        self.assertEqual((r.status, self.sessions, self._count('clone')), (409, [], 0), r.body)
        self.assertIn('address is now git.example.com/other/shop', r.body.decode())
        self.assertIsNone(r.headers.get('X-Confirm-Checkout'))  # so the next start is a usual one
        self.remote_answer = (0, URL + '\n', '')
        self.assertEqual(self._start(cli='codex', confirmedCheckout=asked).status, 201)
        self.assertEqual(self.sessions[0]['cwd'], os.path.realpath(here))

    def test_confirmed_start_uses_no_second_checkout_of_the_same_address(self):
        # Bug: only the address was confirmed, so a start ran in another clone of it, or made one, when the folder that
        # the user confirmed was gone.
        subprocess.run(['git', 'clone', '-q', URL, self.dest], check=True)
        self.remote_answer = (255, '', 'ssh: connect to host buildbox port 22: No route to host')
        asked = self._asked()
        os.rename(self.dest, self.dest + '-moved')
        for answer in (self.remote_answer, (0, URL + '\n', '')):
            self.remote_answer = answer
            r = self._start(cli='codex', confirmedCheckout=asked)
            self.assertEqual((r.status, self.sessions, self._count('clone')), (409, [], 0), r.body)

    def _older_wizard_copy(self):
        """The Add a project wizard makes the copy, and its address is not saved, as an older Board left it."""
        with self._finished_job() as (poll, step):
            poll()
            self._copy_ends()
            self.assertEqual(step(), (True, [('board-copy', 'done', None)]))
        os.remove(self._saved_addresses())

    def _self_heals_address(self, url):
        """The Board's Self-heals cache of shop, with the address that the build host's origin had."""
        path = os.path.join(dh.OUT, 'cache', 'heals-shop.json')
        os.makedirs(os.path.dirname(path), exist_ok=True)
        dh.write(path, json.dumps({'rev': 'r1', 'row': {'repo': 'shop', 'repoUrl': url, 'entries': []}}))
        self.addCleanup(os.remove, path)

    def _asked(self):
        """What New terminal sends back when the user confirms the checkout that a refused start names."""
        return self._start(cli='codex').headers['X-Confirm-Checkout']

    @staticmethod
    def _saved_addresses():
        return os.path.join(os.environ['XDG_DATA_HOME'], 'conveyor', 'remote-identities.json')


if __name__ == '__main__':
    unittest.main()

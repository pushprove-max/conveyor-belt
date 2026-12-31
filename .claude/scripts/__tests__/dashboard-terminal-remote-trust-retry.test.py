# SPDX-License-Identifier: Apache-2.0
"""A start in a project copy whose trust Claude Code's settings did not take: the Board tries again for its own copy, and
never for a folder that replaced it."""
import errno
import glob
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock

import dashboard_handlers as dh
from dashboard_handlers import ds
from remote_projects_helpers import URL, RemoteProjectsCase


class TrustRetry(RemoteProjectsCase):
    def _failed_trust(self):
        """The copy is made and its trust is not saved, as the settings do not read. Then the settings are repaired.
        Returns the settings file."""
        path = self._claude_home({})
        dh.write(path, '{')
        self.assertIn(path, self._start().json()['trustFault'])
        dh.write(path, '{"projects": {}}')
        return path

    def _assert_not_trusted(self, path):
        """A start opens, says nothing of a folder that is not the Board's copy, and saves no trust for it."""
        r = self._start()
        self.assertEqual(r.status, 201, r.body)
        self.assertNotIn('trustFault', r.json())
        self.assertEqual(self._json(path), {'projects': {}})

    def _assert_trusted(self, path):
        self.assertTrue(self._json(path)['projects'][os.path.realpath(self.dest)]['hasTrustDialogAccepted'])

    def test_retry_does_not_trust_a_checkout_that_replaced_the_copy(self):
        # Bug it catches: the failure was kept by path, so the retry trusted a clone that the user put there.
        path = self._failed_trust()
        os.rename(self.dest, self.dest + '-aside')
        subprocess.run(['git', 'clone', '-q', self.origin, self.dest], check=True)
        subprocess.run(['git', '-C', self.dest, 'remote', 'set-url', 'origin', URL], check=True)
        self._assert_not_trusted(path)

    def test_retry_does_not_trust_a_backup_that_replaced_the_copy(self):
        # Bug it catches: the files in .git that allow a retry came back with a backup, so the retry trusted a checkout
        # that the Board did not make.
        path = self._failed_trust()
        aside = self.dest + '-aside'
        os.rename(self.dest, aside)
        shutil.copytree(aside, self.dest, symlinks=True)
        self._assert_not_trusted(path)
        # Bug it catches: a check that also refuses the Board's own copy after a move away and back.
        shutil.rmtree(self.dest)
        os.rename(aside, self.dest)
        self.assertEqual(self._start().status, 201)
        self._assert_trusted(path)

    def _restore_snapshot(self, statvfs_id=None, whole_parent=False):
        """Put a Btrfs snapshot of the copy at the copy's path. A test cannot make a subvolume: this copies the folder,
        and gives its marker the numbers that a snapshot has, the same inode and change time and another filesystem ID.
        statvfs_id is the part of that ID that statvfs() gives. With whole_parent, the snapshot is of the folder that
        holds the copy and the Board's checkout, so that folder has the new filesystem ID too."""
        copy_file = os.path.join(os.path.realpath(self.dest), '.git', 'conveyor-copy')
        restored = {copy_file, *((self.parent, os.path.realpath(self.parent)) if whole_parent else ())}
        real_stat, real_statvfs = os.stat, os.statvfs
        kept = real_stat(copy_file)
        volume = real_statvfs(copy_file).f_fsid + 1 if statvfs_id is None else statvfs_id
        os.rename(self.dest, self.dest + '-aside')
        shutil.copytree(self.dest + '-aside', self.dest, symlinks=True)
        self.filesystem_ids.update(dict.fromkeys(restored, 'cbde79246adc2107'))
        self.enterContext(mock.patch.object(
            os, 'stat', lambda p, *a, **kw: kept if p == copy_file else real_stat(p, *a, **kw)))
        self.enterContext(mock.patch.object(
            os, 'statvfs', lambda p: mock.Mock(f_fsid=volume) if p in restored else real_statvfs(p)))

    def test_retry_does_not_trust_a_snapshot_that_replaced_the_copy(self):
        # Bug it catches: a Btrfs snapshot keeps the inode and the change time, so the retry trusted a restored checkout.
        path = self._failed_trust()
        self._restore_snapshot()
        self._assert_not_trusted(path)

    @unittest.skipUnless(sys.platform == 'linux', 'Btrfs and glibc are of Linux')
    def test_retry_does_not_trust_a_snapshot_when_statvfs_gives_half_of_the_id(self):
        # Bug it catches: statvfs() of 32-bit glibc gives only the first word of the filesystem ID. Two subvolumes differ
        # in the second, so the mark of a restored snapshot was equal to the copy's.
        first_word = 0xcbde7924
        real_statvfs = os.statvfs
        self.enterContext(mock.patch.object(
            os, 'statvfs',
            lambda p: mock.Mock(f_fsid=first_word) if str(p).endswith('conveyor-copy') else real_statvfs(p)))
        path = self._failed_trust()
        self._restore_snapshot(statvfs_id=first_word)
        self._assert_not_trusted(path)

    def test_snapshot_restored_while_the_retry_waits_is_not_trusted(self):
        # Bug it catches: the retry checked the copy before its wait for Claude Code's lock, and then trusted the folder
        # that a person had restored during the wait. The reason that it saved let the next start trust that folder.
        path = self._failed_trust()
        os.mkdir(path + '.lock')

        def restored(_seconds):
            self._restore_snapshot()
            os.rmdir(path + '.lock')

        clock = mock.Mock(monotonic=time.monotonic, sleep=mock.Mock(side_effect=restored))
        with mock.patch.object(ds._project_checkout, 'time', clock):
            self.assertEqual(self._start().status, 201)
        clock.sleep.assert_called_once()
        self.assertEqual(self._json(path), {'projects': {}})
        self._assert_not_trusted(path)

    def test_snapshot_restored_while_the_settings_are_written_is_not_trusted(self):
        # Bug it catches: the last check of the copy came before the write and sync of the new settings, so a snapshot
        # restored during the sync got the trust.
        path = self._failed_trust()
        from pylib import tables
        real_flushed, temporary = tables.flushed, []

        def flushed(fd):
            real_flushed(fd)
            if not temporary:
                temporary.extend(glob.glob(os.path.join(os.path.dirname(path), '.claude.json.tmp-*')))
                if temporary:  # else another file of the Board is synced
                    self._restore_snapshot()

        with mock.patch.object(tables, 'flushed', flushed):
            self.assertEqual(self._start().status, 201)
        self.assertEqual(len(temporary), 1, 'the snapshot was not restored during the write of the settings')
        self.assertFalse(os.path.lexists(temporary[0]))
        self.assertEqual(self._json(path), {'projects': {}})
        self._assert_not_trusted(path)

    def _publish_after_restore(self, path, undo_fault=None, **more):
        """Restore a snapshot after the last check of the copy, just before the new settings take path's place. With
        undo_fault, the next write of path fails with it. more goes to the start. Returns the answer of the start."""
        real_replace, writes = os.replace, []

        def replace(src, dst):
            if dst == os.path.realpath(path):
                writes.append(dst)
                if len(writes) == 1:
                    self._restore_snapshot()
                elif undo_fault:
                    raise undo_fault
            real_replace(src, dst)

        with mock.patch.object(os, 'replace', replace):
            r = self._start(**more)
        self.assertEqual(len(writes), 2, 'the settings were not written and then put back')
        return r

    def test_snapshot_restored_as_the_settings_are_published_is_not_trusted(self):
        # Bug it catches: a snapshot restored between the last check of the copy and os.replace() kept the trust.
        path = self._failed_trust()
        self.assertEqual(self._publish_after_restore(path).status, 201)
        no_answer = {'projects': {os.path.realpath(self.dest): {}}}
        self.assertEqual(self._json(path), no_answer)
        self.assertEqual(self._start().status, 201)
        self.assertEqual(self._json(path), no_answer)

    def test_start_stops_when_the_trust_of_a_snapshot_cannot_be_taken_back(self):
        # Bug it catches: a failed write of the settings left the snapshot trusted, and Claude Code started in it.
        path = self._failed_trust()
        self.sessions.clear()
        r = self._publish_after_restore(path, OSError(errno.ENOSPC, 'No space left on device'))
        self.assertEqual((r.status, self.sessions), (502, []), r.body)
        self.assertIn(f'No space left on device. Remove hasTrustDialogAccepted of that folder from {path}', r.body.decode())

    def _trust_left(self):
        """A snapshot took the copy's place, and the Board could not take its trust back. Returns the settings file."""
        path = self._failed_trust()
        self.assertEqual(self._publish_after_restore(path, OSError(errno.ENOSPC, 'No space left on device')).status, 502)
        self._assert_trusted(path)
        self.sessions.clear()
        return path

    def _full_disk(self, path):
        """No new content can take path's place."""
        real_replace = os.replace

        def replace(src, dst):
            if dst == os.path.realpath(path):
                raise OSError(errno.ENOSPC, 'No space left on device')
            real_replace(src, dst)

        return mock.patch.object(os, 'replace', replace)

    def test_next_start_does_not_use_the_trust_that_was_not_taken_back(self):
        # Bug it catches: the snapshot's mark is not the copy's, so the next start skipped the trust code and Claude Code
        # started with the trust that was left. After a restart, the Board did not know of it.
        path = self._trust_left()
        with self._full_disk(path):
            r = self._start()
        self.assertEqual((r.status, self.sessions), (502, []), r.body)
        self.assertIn(f'No space left on device. Remove hasTrustDialogAccepted of that folder from {path}', r.body.decode())
        self._start_after_restart()
        self.assertEqual(len(self.sessions), 1)
        self.assertEqual(self._json(path), {'projects': {os.path.realpath(self.dest): {}}})

    def test_resumed_session_does_not_use_the_trust_that_was_not_taken_back(self):
        # Bug it catches: a resume of a saved session does not go through a start, and used the trust that was left.
        path = self._trust_left()
        ref = ds._term_history.record_session(
            {'id': 'ct-old', 'kind': 'shell-local', 'repo': 'shop', 'cli': 'claude', 'agentSessionId': 'cl-old',
             'label': 'Old'}, owner='max', worktree=self.dest, status='ended')
        with mock.patch.object(ds._term_history, '_resolve_cli_binary', return_value='/usr/bin/claude'):
            with self._full_disk(path):
                r = dh.post(f'/api/terms/history/{ref}/resume', {}, self.jar)
            self.assertEqual((r.status, self.sessions), (502, []), r.body)
            r = dh.post(f'/api/terms/history/{ref}/resume', {}, self.jar)
        self.assertEqual((r.status, len(self.sessions)), (201, 1), r.body)
        self.assertEqual(self._json(path), {'projects': {os.path.realpath(self.dest): {}}})

    def _assert_kept_while_away(self, path, away):
        """With away (path or a folder that holds it) set aside, a start stops. With it back, a start removes the trust."""
        os.rename(away, away + '-aside')
        r = self._start()
        self.assertEqual((r.status, self.sessions), (502, []), r.body)
        self.assertIn('That file is not there now', r.body.decode())
        os.rename(away + '-aside', away)
        self.assertEqual(self._start().status, 201)
        self.assertEqual(self._json(path), {'projects': {os.path.realpath(self.dest): {}}})

    def test_trust_is_taken_back_from_settings_that_were_set_aside(self):
        # Bug it catches: a start with the settings file away took it for one with no trust, and forgot the trust. The file
        # came back, and the next start used it.
        path = self._trust_left()
        self._assert_kept_while_away(path, path)

    def test_trust_is_taken_back_when_the_account_folder_was_away(self):
        # Bug it catches: a start with the account's folder away took the account for a removed one, and forgot the trust.
        path = self._trust_left()
        self._assert_kept_while_away(path, os.path.dirname(path))

    def test_trust_that_the_user_gave_after_the_failure_is_kept(self):
        # Bug it catches: the user removed the Board's trust, as the message says, and then trusted the folder in Claude
        # Code. The next start deleted that answer.
        path = self._trust_left()
        trusted = self._json(path)
        dh.write(path, json.dumps({'projects': {}}))
        dh.write(path, json.dumps(trusted))
        r = self._start()
        self.assertEqual((r.status, self.sessions), (502, []), r.body)
        self.assertEqual(self._json(path), trusted)
        # The step that the message names for the user's own answer.
        os.remove(re.search(r'If it is, remove (\S+\.json)\.', r.body.decode())[1])
        self.assertEqual(self._start().status, 201)
        self.assertEqual(self._json(path), trusted)

    def test_failed_undo_does_not_stop_a_codex_foreman(self):
        # Bug it catches: a trust that only Claude Code uses stopped each CLI, in the start whose undo fails and in the
        # next one.
        path = self._failed_trust()
        self.sessions.clear()
        fault = OSError(errno.ENOSPC, 'No space left on device')
        self.assertEqual(self._publish_after_restore(path, fault, cli='codex').status, 201)
        with self._full_disk(path):
            self.assertEqual(self._start(cli='codex').status, 201)
            self.assertEqual(len(self.sessions), 2)
            self.assertEqual(self._start().status, 502)

    def test_failed_undo_does_not_stop_a_codex_fast_lane(self):
        # Bug it catches: the lane start did not say which CLI it is for, so Claude Code's trust stopped Codex.
        path = self._trust_left()
        with self._full_disk(path):
            r = self._start(kind='lane-fast', cli='codex')
            self.assertEqual((r.status, len(self.sessions)), (201, 1), r.body)
            self.assertEqual(self._start(kind='lane-fast').status, 502)

    def test_trust_is_not_set_when_the_board_cannot_note_it(self):
        # Bug it catches: the trust was set with no note of it, so a later start could not know that it must go.
        path = self._failed_trust()
        real_mkstemp = tempfile.mkstemp

        def mkstemp(*a, **kw):
            if 'open-trust' in (kw.get('prefix') or ''):
                raise OSError(errno.ENOSPC, 'No space left on device')
            return real_mkstemp(*a, **kw)

        with mock.patch.object(tempfile, 'mkstemp', mkstemp):
            self.assertIn('No space left on device', self._start().json()['trustFault'])
        self.assertEqual(self._json(path), {'projects': {}})

    def _start_after_restart(self):
        """A start that uses a new load of the module. The module that this process loaded before must not run."""
        old_module = AssertionError('the start used the module that was loaded before the restart')
        with (mock.patch.object(sys.modules['dashboard_server_term_foreman'], '_project_checkout',
                                self._restarted_checkout()),
              mock.patch.object(ds._project_checkout, '_trust_record', side_effect=old_module)):
            r = self._start()
        self.assertEqual(r.status, 201, r.body)
        return r.json()

    def test_restarted_board_trusts_its_copy_when_the_settings_are_repaired(self):
        # Bug it catches: the proof that the Board made the copy was in its memory, so after a restart the user had to
        # answer Claude Code.
        path = self._failed_trust()
        self.assertNotIn('trustFault', self._start_after_restart())
        self._assert_trusted(path)

    def _older_record(self):
        """Give the copy's record the form of the Board before the filesystem ID was in the mark."""
        record = os.path.join(os.path.realpath(self.dest), '.git', 'conveyor-trust.json')
        doc = self._json(record)
        dh.write(record, json.dumps({**doc, 'mark': doc['mark'][:2]}))

    def test_upgraded_board_still_shows_why_the_trust_is_not_saved(self):
        # Bug it catches: with the settings not yet repaired, the upgrade dropped the warning.
        path = self._failed_trust()
        self._older_record()
        dh.write(path, '{')
        self.assertIn(path, self._start_after_restart()['trustFault'])

    def test_upgraded_board_does_not_trust_a_snapshot_with_an_older_record(self):
        # Bug it catches: the older mark is the same in a Btrfs snapshot. With a snapshot of the whole folder that holds
        # the copy and the Board's checkout, both had the new filesystem ID, and the restored project got the trust.
        path = self._failed_trust()
        self._older_record()
        self._restore_snapshot(whole_parent=True)
        fault = self._start_after_restart().get('trustFault', '')
        self.assertEqual(self._json(path), {'projects': {}})
        # Bug it catches: the Board stopped its retries with no word of why, or of how to end the message.
        self.assertIn(f'delete {os.path.join(os.path.realpath(self.dest), ".git", "conveyor-trust.json")}', fault)

    def test_retry_does_not_trust_a_copy_whose_trust_file_does_not_read(self):
        # Bug it catches: a file that does not say who made the checkout was taken for a yes.
        path = self._claude_home({'projects': {}})
        subprocess.run(['git', 'clone', '-q', self.origin, self.dest], check=True)
        subprocess.run(['git', '-C', self.dest, 'remote', 'set-url', 'origin', URL], check=True)
        dh.write(os.path.join(self.dest, '.git', 'conveyor-trust.json'), '{')
        self.assertIn('Could not read whether Claude Code trusts this folder', self._start().json()['trustFault'])
        self.assertEqual(self._json(path), {'projects': {}})


if __name__ == '__main__':
    unittest.main()

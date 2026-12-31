# SPDX-License-Identifier: Apache-2.0
"""A start in a project copy whose trust Claude Code's settings did not take: the Board tries again for its own copy, and
never for a folder that replaced it."""
import errno
import glob
import json
import os
import shutil
import subprocess
import sys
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

    def _restore_snapshot(self, statvfs_id=None):
        """Put a Btrfs snapshot of the copy at the copy's path. A test cannot make a subvolume: this copies the folder,
        and gives its marker the numbers that a snapshot has, the same inode and change time and another filesystem ID.
        statvfs_id is the part of that ID that statvfs() gives."""
        copy_file = os.path.join(os.path.realpath(self.dest), '.git', 'conveyor-copy')
        real_stat, real_statvfs = os.stat, os.statvfs
        kept = real_stat(copy_file)
        volume = real_statvfs(copy_file).f_fsid + 1 if statvfs_id is None else statvfs_id
        os.rename(self.dest, self.dest + '-aside')
        shutil.copytree(self.dest + '-aside', self.dest, symlinks=True)
        self.filesystem_ids[copy_file] = 'cbde79246adc2107'
        self.enterContext(mock.patch.object(
            os, 'stat', lambda p, *a, **kw: kept if p == copy_file else real_stat(p, *a, **kw)))
        self.enterContext(mock.patch.object(
            os, 'statvfs', lambda p: mock.Mock(f_fsid=volume) if p == copy_file else real_statvfs(p)))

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
                self._restore_snapshot()

        with mock.patch.object(tables, 'flushed', flushed):
            self.assertEqual(self._start().status, 201)
        self.assertEqual(len(temporary), 1, 'the snapshot was not restored during the write of the settings')
        self.assertFalse(os.path.lexists(temporary[0]))
        self.assertEqual(self._json(path), {'projects': {}})
        self._assert_not_trusted(path)

    def _publish_after_restore(self, path, undo_fault=None):
        """Restore a snapshot after the last check of the copy, just before the new settings take path's place. With
        undo_fault, the next write of path fails with it. Returns the answer of the start."""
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
            r = self._start()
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

    def test_upgraded_board_trusts_the_copy_of_an_older_board(self):
        # Bug it catches: the mark of an older Board has no filesystem ID, so after an upgrade the copy was taken for a
        # folder that replaced it: no retry, and no word why Claude Code asks. On Btrfs and ZFS the copy was taken for a
        # snapshot. statvfs() gives half of the ID here, so that `stat` is asked: its stub refuses a read of the type.
        real_statvfs = os.statvfs
        self.enterContext(mock.patch.object(
            os, 'statvfs', lambda p: mock.Mock(wraps=real_statvfs(p), f_fsid=0xcbde7924)))
        path = self._failed_trust()
        self._older_record()
        self.assertNotIn('trustFault', self._start_after_restart())
        self._assert_trusted(path)

    def test_upgraded_board_still_shows_why_the_trust_is_not_saved(self):
        # Bug it catches: with the settings not yet repaired, the upgrade dropped the warning.
        path = self._failed_trust()
        self._older_record()
        dh.write(path, '{')
        self.assertIn(path, self._start_after_restart()['trustFault'])

    def test_upgraded_board_does_not_trust_a_snapshot_with_an_older_record(self):
        # Bug it catches: the older mark is the same in a Btrfs snapshot, so its restored folder got the trust.
        path = self._failed_trust()
        self._older_record()
        self._restore_snapshot()
        self.assertNotIn('trustFault', self._start_after_restart())
        self.assertEqual(self._json(path), {'projects': {}})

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

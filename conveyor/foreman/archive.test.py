# SPDX-License-Identifier: Apache-2.0
"""archive.py's sync of the archive file and its folder: F_FULLFSYNC where fcntl has it (macOS), never os.fsync after
it, and os.fsync where it is not there (Linux). Bug: archive.py synced with os.fsync alone, which on macOS leaves the
archive in the drive's cache, so a power cut after state.md lost its DONE items could lose them from both files."""
import errno
import fcntl
import os
import runpy
import sys
import tempfile
import unittest
from unittest import mock

ARCHIVE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "archive.py")
STATE = b"# State\n- DONE first item\n  its detail\n- open item\n"
FULL = 51  # F_FULLFSYNC's value on macOS; any value works, as fcntl.fcntl is replaced for it.


class ArchiveSync(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.folder = self.dir.name
        self.state = os.path.join(self.folder, "state.md")
        with open(self.state, "wb") as f:
            f.write(STATE)
        self.real_fcntl = fcntl.fcntl
        self.calls = []

    def tearDown(self):
        self.dir.cleanup()

    def what(self, fd):
        """The name of what fd is open on: 'folder', 'archive' or another file's name."""
        st = os.fstat(fd)
        if (st.st_dev, st.st_ino) == (os.stat(self.folder).st_dev, os.stat(self.folder).st_ino):
            return "folder"
        for name in os.listdir(self.folder):
            s = os.stat(os.path.join(self.folder, name))
            if (s.st_dev, s.st_ino) == (st.st_dev, st.st_ino):
                return "archive" if name.startswith("state-archive-") else name
        return "?"

    def fake_fcntl(self, refuse):
        """fcntl.fcntl with F_FULLFSYNC recorded, refused with ENOTSUP on refuse ('archive' or 'folder', or None)."""
        def call(fd, cmd, *rest):
            if cmd == FULL:
                self.calls.append(("full", self.what(fd)))
                if self.what(fd) == refuse:
                    raise OSError(errno.ENOTSUP, os.strerror(errno.ENOTSUP))
                return 0
            return self.real_fcntl(fd, cmd, *rest)
        return call

    def fake_fsync(self, fd):
        self.calls.append(("fsync", self.what(fd)))

    def run_archive(self):
        """archive.py run in this process on state.md; its exit code (0 when it ends without sys.exit)."""
        with mock.patch.object(sys, "argv", ["archive.py", self.state]):
            try:
                runpy.run_path(ARCHIVE, run_name="__main__")
            except SystemExit as e:
                return 0 if e.code is None else (e.code if isinstance(e.code, int) else 1)
        return 0

    def with_full(self, refuse):
        with mock.patch.object(fcntl, "F_FULLFSYNC", FULL, create=True), \
                mock.patch.object(fcntl, "fcntl", self.fake_fcntl(refuse)), \
                mock.patch.object(os, "fsync", self.fake_fsync):
            return self.run_archive()

    def test_full_fsync_syncs_archive_and_folder_without_fsync(self):
        # Bug: os.fsync alone left the archive in a macOS drive's cache, and its folder was never synced.
        self.assertEqual(self.with_full(refuse=None), 0)
        self.assertEqual(self.calls, [("full", "archive"), ("full", "folder")])
        with open(self.state, "rb") as f:
            self.assertEqual(f.read(), b"# State\n- open item\n")

    def refused(self, where):
        code = self.with_full(refuse=where)
        self.assertNotEqual(code, 0)
        self.assertNotIn("fsync", [c[0] for c in self.calls])
        with open(self.state, "rb") as f:
            self.assertEqual(f.read(), STATE)
        self.assertEqual([n for n in os.listdir(self.folder) if n.startswith(".state.md.")], [])

    def test_refused_full_fsync_of_archive_fails_with_state_untouched(self):
        # Bug: a refused F_FULLFSYNC that fell back to os.fsync (or was ignored) let state.md lose its DONE items
        # with the archive still only in the drive's cache.
        self.refused("archive")

    def test_refused_full_fsync_of_folder_fails_with_state_untouched(self):
        # Bug: a swap of state.md before the folder's sync left it without its DONE items when that sync was refused,
        # with the archive's name still only in the drive's cache.
        self.refused("folder")

    def test_no_full_fsync_uses_fsync_on_archive_and_folder(self):
        # Bug: with F_FULLFSYNC absent (Linux) the archive must still reach the disk through os.fsync.
        had = hasattr(fcntl, "F_FULLFSYNC")
        saved = getattr(fcntl, "F_FULLFSYNC", None)
        if had:
            delattr(fcntl, "F_FULLFSYNC")
        try:
            with mock.patch.object(os, "fsync", self.fake_fsync):
                self.assertEqual(self.run_archive(), 0)
        finally:
            if had:
                fcntl.F_FULLFSYNC = saved
        self.assertEqual(self.calls, [("fsync", "archive"), ("fsync", "folder")])


if __name__ == "__main__":
    unittest.main()

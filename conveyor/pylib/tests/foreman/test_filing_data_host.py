# SPDX-License-Identifier: Apache-2.0
"""pylib/foreman/filing_data.py's Data check of a checkout on the build host (the host file's ssh target), through the
hook's _data and `conveyor.sh foreman check-issue` (check_issue.main): the host's read keeps the local read's rule, and
check-issue reads the record the hook files in. An `ssh` stub on PATH runs the real host-side read in a folder of this
machine. Run by conveyor/unit/unit.sh when a file it names changes: PYTHONPATH=conveyor python3 -S -m unittest."""
# unit: conveyor/pylib/foreman/filing_data.py
# unit: conveyor/pylib/foreman/check_issue.py
import importlib
import io
import json
import os
import subprocess
import tempfile
import unittest
from contextlib import redirect_stderr
from types import SimpleNamespace
from unittest import mock

from pylib import nofollow
from pylib.foreman import check_issue, common, filing, filing_data

BODY = ('## Cause\nThe panel shows no plan.\nBenefit: the owner decides.\nMockup lines: M1-2\n## Controls\n'
        '- "Plan": no action\n## Data\n- the plan (M1-M2): written by <k>; read again: page load only\n## Done when\n'
        '- The panel shows the plan.\n')


class Host(unittest.TestCase):
    def setUp(self):
        """self.h: the build host's main checkout, a git checkout of example/alpha whose lib/store.sh, tracked, holds
        store_put; self.path: PATH with an `ssh` that runs its last argument (the command) here, with no ssh server."""
        d = tempfile.TemporaryDirectory()
        self.addCleanup(d.cleanup)
        self.h, b = d.name + "/h", d.name + "/bin"
        os.makedirs(self.h + "/lib")
        os.mkdir(b)
        with open(self.h + "/lib/store.sh", "w") as f:
            f.write("store_put() { :; }\n")
        subprocess.run(["git", "init", "-q", self.h], check=True)
        subprocess.run(["git", "-C", self.h, "add", "lib/store.sh"], check=True)
        subprocess.run(["git", "-C", self.h, "remote", "add", "origin", "https://example.com/example/alpha.git"], check=True)
        # stub: the build host's ssh, so the real host-side read runs on this machine.
        with open(b + "/ssh", "w") as f:
            f.write('#!/usr/bin/env bash\nexec bash -c "${@: -1}"\n')
        os.chmod(b + "/ssh", 0o755)
        self.path = b + ":" + os.environ["PATH"]

    def test_a_file_in_place_of_a_tracked_folder_is_no_writer_on_the_build_host(self):
        # Bug caught: the build host's read took a path as tracked when git tracked a file below it (lib/store/w.sh), so
        # an untracked regular file put in place of that folder passed there as the writer lib/store; here it does not.
        os.mkdir(self.h + "/lib/store")
        with open(self.h + "/lib/store/w.sh", "w") as f:
            f.write("store_put() { :; }\n")
        subprocess.run(["git", "-C", self.h, "add", "lib/store/w.sh"], check=True)
        os.remove(self.h + "/lib/store/w.sh")
        os.rmdir(self.h + "/lib/store")
        with open(self.h + "/lib/store", "w") as f:
            f.write("store_put() { :; }\n")
        f = SimpleNamespace(card=False, ti=False, refuse="", text=common.unfenced(BODY.replace("<k>", "lib/store:store_put")))
        with mock.patch.object(common, "foreman", return_value=True), \
                mock.patch.object(filing, "filing_read", return_value=f), \
                mock.patch.object(common, "host_ssh", return_value="build"), \
                mock.patch.dict(os.environ, {"PATH": self.path}):
            why = filing._data([("example/alpha", self.h)])
        self.assertIn("names `lib/store`, which is not a file of the main checkout", why)

    def test_the_build_host_reads_with_its_own_no_follow_flags(self):
        # Bug caught: the host's read was sent this machine's nofollow.NO as a number, so a macOS Foreman's flags, which
        # hold no Linux O_NOFOLLOW, let a Linux host follow a tracked link lib/link.sh to a file outside the checkout
        # and pass it as the writer. Here NO is set to flags with no O_NOFOLLOW; the host must still refuse the link.
        # filing_data is loaded again under that patch (self-heals list he60c1e8c64fc): a value it took from
        # nofollow.NO when first imported was taken before the patch, so the test passed with this machine's flags
        # sent to the host. The module is loaded once more after the test, with the real flags.
        self.addCleanup(importlib.reload, filing_data)
        with open(self.h + "/../outside.sh", "w") as f:
            f.write("store_put() { :; }\n")
        os.symlink("../../outside.sh", self.h + "/lib/link.sh")
        subprocess.run(["git", "-C", self.h, "add", "lib/link.sh"], check=True)
        f = SimpleNamespace(card=False, ti=False, refuse="", text=common.unfenced(BODY.replace("<k>", "lib/link.sh:store_put")))
        with mock.patch.object(common, "foreman", return_value=True), \
                mock.patch.object(filing, "filing_read", return_value=f), \
                mock.patch.object(common, "host_ssh", return_value="build"), \
                mock.patch.object(nofollow, "NO", os.O_RDONLY | os.O_NONBLOCK), \
                mock.patch.dict(os.environ, {"PATH": self.path}):
            importlib.reload(filing_data)
            why = filing._data([("example/alpha", self.h)])
        self.assertIn("names `lib/link.sh`, which is not a file of the main checkout", why)

    def test_check_issue_finds_a_record_named_apart_from_its_repository_as_the_hook_does(self):
        # Bug caught: check-issue took the record of this checkout's path or folder name (common.mine), so with a record
        # named alpha-build for example/alpha it sent this checkout's path to the build host and refused the writer the
        # hook, which finds the record by its GitHub repository (common.record_of), lets file.
        with tempfile.TemporaryDirectory() as m, mock.patch.object(common, "HOSTF", ""), \
                mock.patch.object(common, "CONVEYOR_MAIN", ""), \
                mock.patch.dict(os.environ, {"CONVEYOR_MAIN": m, "XDG_CONFIG_HOME": m, "PATH": self.path}):
            subprocess.run(["git", "init", "-q", m], check=True)
            subprocess.run(["git", "-C", m, "remote", "add", "origin", "https://example.com/example/alpha.git"], check=True)
            os.mkdir(m + "/conveyor")
            with open(m + "/conveyor/host.json", "w") as f:
                f.write(json.dumps({"ssh": "build", "records": [{"repo": "alpha-build", "main": self.h}]}))
            with open(m + "/good.md", "w") as f:
                f.write(BODY.replace("<k>", "lib/store.sh:store_put"))
            with redirect_stderr(io.StringIO()) as err:
                self.assertEqual(check_issue.main([m + "/good.md"]), 0, err.getvalue())


    def test_check_issue_reads_the_explicit_repos_writer_instead_of_the_local_one(self):
        with tempfile.TemporaryDirectory() as m, mock.patch.dict(os.environ, {
                "CONVEYOR_MAIN": m, "XDG_CONFIG_HOME": m, "PATH": self.path}):
            os.mkdir(m + "/conveyor")
            records = [{"repo": "alpha", "main": self.h}, {"repo": "beta", "main": m}]
            with open(m + "/conveyor/host.json", "w") as f:
                json.dump({"ssh": "build", "records": records}, f)
            subprocess.run(["git", "init", "-q", m], check=True)
            subprocess.run(["git", "-C", m, "remote", "add", "origin", "https://example.com/example/beta.git"], check=True)
            with open(m + "/body.md", "w") as f:
                f.write(BODY.replace("<k>", "lib/store.sh:store_put"))
            with redirect_stderr(io.StringIO()) as err:
                self.assertEqual(check_issue.main([m + "/body.md", "-R", "example/alpha", "--kind", "feat"]), 0, err.getvalue())
                self.assertEqual(check_issue.main([m + "/body.md", "--repo", "example/beta"]), 1, err.getvalue())
                self.assertIn("store_put", err.getvalue())
                # A broken host file must not make the target look like an unregistered repository.
                with open(m + "/conveyor/host.json", "w") as f:
                    f.write("{")
                self.assertEqual(check_issue.main([m + "/body.md", "-R", "example/alpha"]), 1, err.getvalue())
                self.assertIn("host.json", err.getvalue())


if __name__ == "__main__":
    unittest.main()

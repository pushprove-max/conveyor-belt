# SPDX-License-Identifier: Apache-2.0
"""Shared fixtures for pylib/foreman/filing_data.py tests (test_filing_data.py and test_filing_data_host.py)."""
import os
import subprocess
import tempfile

TWO = ('## Cause\nThe panel shows no plan.\nBenefit: the owner decides.\nMockup lines: M1-2\n## Controls\n'
       '- "Plan": no action\n## Data\n- the plan (M1-M2): written by <k>; read again: page load only\n## Done when\n'
       '- The panel shows the plan.\n')

RUN = 'exec bash -c "${@: -1}"'


def checkout(tc, remote=None):
    """A git checkout in a new folder whose lib/store.sh, tracked, holds store_put: the build host's main checkout.
    Placed under a subfolder h/ so a symlink escape test can write ../outside.sh inside the cleaned TemporaryDirectory."""
    d = tempfile.TemporaryDirectory()
    tc.addCleanup(d.cleanup)
    h = d.name + "/h"
    os.makedirs(h + "/lib")
    with open(h + "/lib/store.sh", "w") as f:
        f.write("store_put() { :; }\n")
    subprocess.run(["git", "init", "-q", h], check=True)
    subprocess.run(["git", "-C", h, "add", "lib/store.sh"], check=True)
    if remote is not None:
        subprocess.run(["git", "-C", h, "remote", "add", "origin", remote], check=True)
    return h


def ssh(tc, line=RUN):
    """A folder for PATH with an `ssh` whose body is line. With `exec bash -c "${@: -1}"` (its last argument is the
    command) it runs the real host-side read on a folder of this machine, with no ssh server."""
    d = tempfile.TemporaryDirectory()
    tc.addCleanup(d.cleanup)
    # stub: the build host's ssh, so the real host-side read runs on this machine.
    with open(d.name + "/ssh", "w") as f:
        f.write("#!/usr/bin/env bash\n" + line + "\n")
    os.chmod(d.name + "/ssh", 0o755)
    return d.name

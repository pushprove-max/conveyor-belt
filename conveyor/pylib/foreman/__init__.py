# SPDX-License-Identifier: Apache-2.0
"""The Foreman's scripts in Python (issue 2681): each conveyor/foreman/<name>.sh that is ported stays at its path as a
wrapper that execs the module pylib.foreman.<name with - as _> by lib/records.sh's PYMOD (the caller's folder off the
path), with the same arguments, stdin, exit codes and output.
common.py, and common_wake.py for the wake's and the watcher's, hold the Foreman's shared functions; conveyor/foreman/
lib.sh keeps only those a bash file still calls. Their unit tests are pylib/tests/foreman/."""

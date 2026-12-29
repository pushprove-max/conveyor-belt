# SPDX-License-Identifier: Apache-2.0
"""tests.reset, the Board's Suite reset view of the Tests page (#3006): the report that `conveyor.sh tests reset report
--board` writes to <state>/testsreset.json (resetboard(), commands/tests-reset.sh), as it is. The view's open asks the
host for a new one (POST control tests-reset report, .claude/scripts/dashboard_server_testsreset.py)."""
import os

from .facts import readjson

NAME = "testsreset.json"  # RESETBOARD of commands/tests-reset.sh, in the state folder


def reset(f):
    """Read the last report. Only the view asks the host to refresh it."""
    v = readjson(os.path.join(f.st, NAME))
    return v if isinstance(v, dict) else None

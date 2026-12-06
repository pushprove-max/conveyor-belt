# SPDX-License-Identifier: Apache-2.0
"""tests.reset, the Board's Suite reset view of the Tests page (#3006): the report that `conveyor.sh tests reset report
--board` writes to <state>/testsreset.json (resetboard(), commands/tests-reset.sh), as it is. The view's open asks the
host for a new one (POST control tests-reset report, .claude/scripts/dashboard_server_testsreset.py). A build that finds
the file over AGE seconds old, or not readable, runs that command again (LIMIT seconds at most) and reads the file
again. With no file the view was never opened: the build runs nothing, and the part has no reset."""
import os
import subprocess

from .facts import readjson
from .jqv import fromdate_or

NAME = "testsreset.json"  # RESETBOARD of commands/tests-reset.sh, in the state folder
AGE = 3600                # the report is built at most once an hour by the snapshot
LIMIT = 60                # the seconds one build of the report runs at most


def build(f):
    """`conveyor.sh tests reset report --board` on the snapshot's main and cards folder (the engine finds main's state
    folder, the snapshot's, from them), LIMIT s at most; its output is not read (the file is)."""
    env = {k: v for k, v in os.environ.items() if k != "CONVEYOR_STDB_MEM"}
    env.update(CONVEYOR_MAIN=f.main, CONVEYOR_CARDS=f.cards, PATH=f.binpath)
    if f.now != "":
        env["CONVEYOR_NOW"] = f.now
    try:
        subprocess.run(["bash", os.path.join(f.code, "conveyor.sh"), "tests", "reset", "report", "--board"], cwd=f.main, env=env,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, stdin=subprocess.DEVNULL, timeout=LIMIT, check=False)
    except (OSError, subprocess.TimeoutExpired):
        pass


def reset(f):
    """The report of <state>/testsreset.json (an object), built again first when it is over AGE s old (its `at`) or
    does not read; None with no file, or when it still does not read."""
    p = os.path.join(f.st, NAME)
    if not os.path.exists(p):
        return None
    v = readjson(p)
    at = fromdate_or(v.get("at"), None) if isinstance(v, dict) else None
    if at is None or f.clock() - at > AGE:
        build(f)
        v = readjson(p)
    return v if isinstance(v, dict) else None

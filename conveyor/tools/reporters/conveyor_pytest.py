# SPDX-License-Identifier: Apache-2.0
"""A pytest plugin that gives a card's test step its case progress (conveyor/README.md, The test step).

When collection ends it makes $CONVEYOR_TEST_LOG/cases and prints `TESTRUN cases=<n>` once per test file, and as each case ends it writes one empty file
in $CONVEYOR_TEST_LOG/cases/ok/ or cases/failed/, named by the sha1 of "<test file>\t<case full name>". A skipped
case (or an expected failure) writes no mark; a case marked skip is not counted. With CONVEYOR_TEST_LOG unset it
prints and writes nothing. Loaded by `-p conveyor_pytest`, with .conveyor/reporters on PYTHONPATH.
"""

import hashlib
import os
import sys
from collections import Counter

_ended = {}  # nodeid -> "ok" or "failed", from the reports of its setup, call and teardown


def _log():
    return os.environ.get("CONVEYOR_TEST_LOG", "")


def _split(nodeid):
    file, _, name = nodeid.partition("::")
    return file, name


def pytest_collection_finish(session):
    if not _log():
        return
    # cases/ says this run marks its ended cases, so a run whose counted cases all skip at setup shows no total.
    try:
        os.makedirs(os.path.join(_log(), "cases"), exist_ok=True)
    except OSError:
        pass
    counts = Counter(_split(i.nodeid)[0] for i in session.items if i.get_closest_marker("skip") is None)
    tr = session.config.pluginmanager.get_plugin("terminalreporter")
    for n in counts.values():
        line = f"TESTRUN cases={n}"
        if tr is not None:
            tr.write_line(line)
        else:
            sys.stdout.write(line + "\n")


def pytest_runtest_logreport(report):
    if not _log():
        return
    if report.failed:
        _ended[report.nodeid] = "failed"
    elif report.skipped:
        _ended.setdefault(report.nodeid, "skipped")
    elif report.when == "call":
        _ended.setdefault(report.nodeid, "ok")


def pytest_runtest_logfinish(nodeid, location):
    d = _log()
    state = _ended.pop(nodeid, None)
    if not d or state not in ("ok", "failed"):
        return
    file, name = _split(nodeid)
    folder = os.path.join(d, "cases", state)
    try:
        os.makedirs(folder, exist_ok=True)
        open(os.path.join(folder, hashlib.sha1(f"{file}\t{name}".encode()).hexdigest()), "w").close()
    except OSError:
        pass

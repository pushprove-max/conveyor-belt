# SPDX-License-Identifier: Apache-2.0
"""A pytest plugin that gives a card's test step its case progress (conveyor/README.md, The test step).

When collection ends it makes $CONVEYOR_TEST_LOG/cases and prints `TESTRUN cases=<n>` once per test file, and as each case ends it writes one empty file
in $CONVEYOR_TEST_LOG/cases/ok/ or cases/failed/, named by the sha1 of "<test file>\t<case full name>". A skipped
case (or an expected failure) writes no mark; a case marked skip is not counted. With CONVEYOR_TEST_LOG unset it
prints and writes nothing. Loaded by `-p conveyor_pytest`, with .conveyor/reporters on PYTHONPATH.
"""

import hashlib
import json
import os
import sys
from collections import Counter
from pathlib import Path

_ended = {}  # nodeid -> "ok" or "failed", from the reports of its setup, call and teardown
_seconds = Counter()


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
    _seconds[report.nodeid] += report.duration
    if report.failed:
        _ended[report.nodeid] = "failed"
    elif report.skipped:
        _ended.setdefault(report.nodeid, "skipped")
    elif report.when == "call":
        _ended.setdefault(report.nodeid, "ok")


def pytest_runtest_logfinish(nodeid, location):
    d = _log()
    state = _ended.pop(nodeid, None)
    sec = _seconds.pop(nodeid, 0)
    if not d or state not in ("ok", "failed"):
        return
    file, name = _split(nodeid)
    key = hashlib.sha1(f"{file}\t{name}".encode()).hexdigest()
    cases = Path(d) / "cases"
    results = Path(d) / "results"
    try:
        (cases / state).mkdir(parents=True, exist_ok=True)
        (cases / state / key).touch()
        other = "failed" if state == "ok" else "ok"
        (cases / other / key).unlink(missing_ok=True)
        results.mkdir(exist_ok=True)
        record = {"file": file, "case": name, "result": "ok" if state == "ok" else "fail", "sec": sec}
        (results / key).write_text(json.dumps(record, allow_nan=False) + "\n", encoding="utf-8")
    except OSError as error:
        print(f"conveyor: could not record {nodeid}: {error}", file=sys.stderr)

# SPDX-License-Identifier: Apache-2.0
"""The engine's Python modules, standard library alone, with no build step. The engine runs each one by name from
its own folder: PYTHONPATH="$HERE" python3 -S -c "$PYMOD" pylib.<module>, as -m runs it but never from the folder
the call runs in (PYMOD, conveyor/lib/records.sh). Their unit tests are pylib/tests/test_<module>.py,
which conveyor/unit/unit.sh runs when the module changes."""
import sys


def progress():
    """Only the daemon's request-local stderr (Live) can send a progress frame."""
    report = getattr(sys.stderr, "progress", None)
    if report:
        report()

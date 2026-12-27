# SPDX-License-Identifier: Apache-2.0
"""Retire snapshot files when no old build is reading them."""
import contextlib
import os
import re

from .. import locks, nofollow

OBSOLETE = re.compile(
    r"testcache\.tsv|(?:cards|retried)\.jsonl\.(?:rows(?:\.[0-9]+)?|(?:tests|testRevs|health)\.copy(?:\.[0-9]+)?)"
    r"|cards\.jsonl\.(?:archive(?:\.(?:cards|retried)-[0-9]{4}-[0-9]{2}\.jsonl\.gz)?|archrows|archpushes|archjudged"
    r"|cardruns(?:\.db(?:-wal|-shm|-journal|\.lanes)?|\.at)?|copy(?:\.(?:at|counts|checked))?(?:\.new)?)"
    r"|snapshot(?:\.live)?\.json\.(?:records|runs)\.new")
LINK = re.compile(r"cards\.jsonl\.copy\.r([0-9]+)(?:\.kept)?")
SCRATCH = re.compile(r"snapshot(?:\.live)?\.json\.(?:records|runs)\.([0-9]+)")


def gone(pid):
    try:
        os.getpgid(int(pid))
    except ProcessLookupError:
        return True
    except (OSError, OverflowError):
        return False
    return False


def cleanup(state):
    """The old writer holds snapshot.json.lock and takes checked.lock while it creates reader links."""
    with contextlib.ExitStack() as stack:
        try:
            for name in ("snapshot.json.lock", "cards.jsonl.checked.lock"):
                stack.enter_context(locks.held(os.path.join(state, name), wait=False))
        except BlockingIOError:
            return
        files = []
        with os.scandir(state) as entries:
            for entry in entries:
                if not entry.is_file(follow_symlinks=False):
                    continue
                link = LINK.fullmatch(entry.name)
                if link and not gone(link[1]):
                    return
                pid = SCRATCH.fullmatch(entry.name)
                if link or OBSOLETE.fullmatch(entry.name) or (pid and gone(pid[1])):
                    files.append(entry.path)
        for path in files:
            with contextlib.suppress(FileNotFoundError):
                os.unlink(path)
        with contextlib.suppress(FileNotFoundError), nofollow.directory(os.path.abspath(state), "archive") as folder:
            for name in ("ended.jsonl.tests.copy", "ended.jsonl.testRevs.copy", "ended.jsonl.health.copy"):
                with contextlib.suppress(FileNotFoundError):
                    os.unlink(name, dir_fd=folder)

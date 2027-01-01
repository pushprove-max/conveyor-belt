# SPDX-License-Identifier: Apache-2.0
"""tests.trim, the Board's Trim Tests view of the Tests page: what lib/trimtests.sh keeps, as the view reads it.
{files: {<test file>: its newest scan, {id, state, reason, end, fresh, whole, cases}}: fresh when the scan is done and main
still has the content it read, and only then with its cases, each with sec, its time in the file's newest Optimize
profile, null when not known. scanned: the files of the newest press, [] with none. progress: {done, total} of
the presses that still have a scan queued or running, null with none. draft: the choices saved for later, null with
none. cards: the lines of trimcards.jsonl (the state of each card is in tests.files[].optimize of its first file).
areas: {<test file>: the name of its area}, {} with no area map. areasError: why the areas could not be read, else null}."""
import os

from .acts import markdead
from .facts import PackError, readjson, readtext
from .heals import areamap
from .jqv import isnum
from .linesum import sha
from .parts import git, keyed
from .release import _areas_for, branch
from .testhist import jsonl

# TRIMDRAFT, TRIMPRESS and TRIMCARDS of lib/trimtests.sh, in the state folder
DRAFT, PRESS, CARDS = "teststrim.json", "teststrim-press.json", "trimcards.jsonl"


def blobs(f):
    """{path: the git blob id} of main's files, {} when git does not say."""
    out = {}
    for row in (git(f, "ls-tree", "-r", "-z", f"refs/heads/{branch(f)}") or "").split("\0"):
        head, tab, path = row.partition("\t")
        if tab:
            out[path] = head.split(" ")[2]
    return out


def casetimes(acts):
    """{file: {case: seconds}} of each file's newest Optimize profile."""
    out = {}
    for x in sorted((x for x in acts if x.get("action") == "optimize" and isinstance(x.get("profile"), dict)),
                    key=lambda x: str(x.get("start"))):
        cs = x["profile"].get("cases")
        out[x.get("file")] = {c["case"]: c["sec"] for c in cs if isinstance(c, dict) and isinstance(c.get("case"), str)
                              and isnum(c.get("sec"))} if isinstance(cs, list) else {}
    return out


def scans(f, acts):
    """(files, progress) from the trim actions, each file by its newest scan."""
    recs = sorted((x for x in markdead(acts) if x.get("action") == "trim" and isinstance(x.get("file"), str)),
                  key=lambda x: x["asked"] if isnum(x.get("asked")) else 0)
    if not recs:
        return {}, None
    live = {x.get("batch") for x in recs if x.get("state") in ("queued", "running")}
    press = [x for x in recs if x.get("batch") in live]
    now, times, files = blobs(f), casetimes(acts), {}
    for x in recs:
        fresh = x.get("state") == "done" and x.get("blob") is not None and now.get(x["file"]) == x["blob"]
        sec = times.get(x["file"], {})
        files[x["file"]] = {
            "id": x.get("id"), "state": x.get("state"), "reason": x.get("reason"), "end": x.get("end"), "fresh": fresh,
            "whole": x.get("whole") is True,
            "cases": [{**c, "sec": sec.get(c["case"], sec.get("t_" + c["case"]))} for c in x["cases"]] if fresh else []}
    return files, {"done": sum(x.get("state") not in ("queued", "running") for x in press), "total": len(press)} if press else None


def areas(f, paths):
    """(areas, areasError): the area name of each test file, by the pack's area map."""
    m = areamap(f)
    if not isinstance(m, dict) or not paths:
        return {}, None
    got = keyed(f, "testAreas", sha(repr((m, paths)).encode("utf-8", "surrogateescape")), lambda: _areas_for(f, paths, m) or None)
    if got is None:
        return {}, "the project's area map could not be read, so the files are in groups by folder"
    try:
        prefix = f.text("labels.areaPrefix")
    except PackError:
        prefix = ""
    # The label without its prefix, in full: release.py _display_area() gives its first part, which joins engine/tests and engine.
    return {p: a.removeprefix(prefix) or a for p, a in got.items() if a}, None


def trim(f, acts, paths):
    """The part, from the test actions' records and main's test files; None when each field is empty."""
    files, progress = scans(f, acts)
    draft = readjson(os.path.join(f.st, DRAFT))
    found, why = areas(f, paths)
    press = readjson(os.path.join(f.st, PRESS))
    out = {"files": files, "scanned": press["files"] if isinstance(press, dict) else [], "progress": progress,
           "draft": draft if isinstance(draft, dict) else None,
           "cards": jsonl(readtext(os.path.join(f.st, CARDS))), "areas": found, "areasError": why}
    return out if any(out.values()) else None

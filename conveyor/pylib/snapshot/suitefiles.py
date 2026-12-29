# SPDX-License-Identifier: Apache-2.0
"""Resolve whole-suite output against the commit that ran, on append and on read."""
import json
import os
import re
import sys

from . import testfiles
from .facts import Facts, readtext
from .parts import keyed
from .testhist import jsonl
from .testkeys import stats


def resolve(files, paths, names):
    out, seconds = {}, {}
    for raw, fields in files.items():
        if not isinstance(fields, dict):
            continue
        name = raw.strip()
        duration = re.search(r"\s+([0-9]+(?:\.[0-9]+)?)s.*$", name)
        if duration:
            name = name[:duration.start()]
        if "/" not in name:
            name = names.get(name)
        if name not in paths:
            continue
        # A report, a skip count and a padded result can have three different keys.
        row = out.setdefault(name, fields.copy())
        row.update((k, v) for k, v in fields.items() if v is not None)
        if duration:
            seconds[name] = float(duration[1])
    for name, sec in seconds.items():
        if out[name].get("sec") is None:
            out[name]["sec"] = sec
    return out


def commitfiles(f, sha, settings):
    """Keep immutable paths across processes. Recompute bare names if test discovery changes."""
    previous = {}

    def build():
        paths = previous.get("paths")
        if paths is None:
            tree = testfiles.git(f, "ls-tree", "-rz", "--name-only", sha)
            if tree is None:
                print(f"conveyor: git ls-tree could not read commit {sha!r}, omitting its suite files", file=sys.stderr)
                return None
            paths = tree.split("\0")[:-1]
        names = {}
        for path in testfiles.testtracked(f, paths):
            base = path.rsplit("/", 1)[-1]
            names[base] = None if base in names else path
        return {"paths": paths, "names": names}

    # Only full object IDs are immutable. A short prefix can later become ambiguous.
    if len(sha) not in (40, 64):
        return build()
    return keyed(f, "suite-" + sha, sha + settings, build, previous=previous)


def suitehistory(f):
    return suitefiles(f, jsonl(readtext(os.path.join(f.st, "suiteruns.jsonl"))))


def suitefiles(f, runs):
    # Process all runs of one commit together so only one tree stays in memory.
    commits = {}
    for run in runs:
        if run.get("how") == "hand" or "sha" not in run or not isinstance(run.get("files"), dict):
            continue
        sha = run["sha"]
        if not isinstance(sha, str) or not re.fullmatch(r"[0-9a-f]{4,64}", sha):
            print(f"conveyor: invalid suite commit {sha!r}, omitting its suite files", file=sys.stderr)
            run["files"] = {}
            continue
        commits.setdefault(sha, []).append(run)
    settings = stats([f.pack, os.path.join(f.main, "package.json"), __file__, testfiles.__file__])
    for sha, group in commits.items():
        index = commitfiles(f, sha, settings)
        paths = set(index["paths"]) if index else set()
        for run in group:
            run["files"] = resolve(run["files"], paths, index["names"]) if index else {}
    return runs


if __name__ == "__main__":
    project = Facts.for_project(sys.argv[2], sys.argv[1], "")
    for record in suitefiles(project, jsonl(sys.stdin.read())):
        print(json.dumps(record))

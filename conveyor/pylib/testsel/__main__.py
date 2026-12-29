# SPDX-License-Identifier: Apache-2.0
"""python3 -S -m pylib.testsel rerun < request.json, run in conveyor/.

lib/testlist.sh rerunsince() supplies the previous .rerun path (rerun), change, head, tree,
the fields of rerun.py's Facts, the manifest export path (passes), cachewhole() (whole)
and the project's test paths (tests). Print the new .rerun list or report why on stderr.
Exit 1 or 2 for a failed rerun decision, 3 for a malformed request or file.
"""
import json
import os
import sys

from . import readers as rd
from . import rerun as rr
from .readers import Refused


def _text(path: str | None) -> str:
    if not path or not os.path.isfile(path):
        return ""
    with open(path, encoding="utf-8") as f:
        return f.read()


def _passes(req: dict):
    last = rd.passes(_text(req.get("passes")), req.get("passes") or "manifest export")
    return last, int(req.get("whole", 50)), set(_strs(req.get("tests"), "tests"))


def _strs(v, name: str) -> list[str]:
    if not isinstance(v, list) or not all(isinstance(x, str) for x in v):
        raise Refused(f"the request: {name} is no list of strings")
    return v


def rerun(req: dict) -> tuple[int, str, str]:
    old = rr.read(_text(req.get("rerun")), req.get("rerun") or ".rerun")
    names = rr.Facts.__dataclass_fields__
    facts = rr.Facts(**{k: v for k, v in req.items() if k in names})
    if facts.status is not None:
        facts.status = [(s, p) for s, p in facts.status]
    last, whole, tests = _passes(req)

    def readers_of(ch):
        return set(rd.readers(ch, last, whole, tests))

    rc, new, why, _ = rr.since(old, req.get("change", ""), req.get("head", ""), req.get("tree", ""), facts, readers_of)
    return rc, rr.write(new) if new else "", why


def main(argv: list[str]) -> int:
    if argv != ["rerun"]:
        print("usage: python3 -S -m pylib.testsel rerun < request.json", file=sys.stderr)
        return 3
    try:
        req = json.load(sys.stdin)
        if not isinstance(req, dict):
            raise Refused("the request line 1: no JSON object")
        rc, text, why = rerun(req)
    except (ValueError, KeyError, TypeError) as e:
        print(f"testsel: {e}", file=sys.stderr)
        return 3
    if rc:
        print(why, file=sys.stderr)
    sys.stdout.write(text)
    return rc


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

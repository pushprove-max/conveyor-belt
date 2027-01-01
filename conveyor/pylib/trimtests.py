# SPDX-License-Identifier: Apache-2.0
"""The rules of Trim Tests (lib/trimtests.sh, `conveyor.sh tests trim`) that need no shell: the cases of a test file by
the Board's case reader (snapshot/testscan.py cases()), the check of the model's answer, the owner's draft, the text of
the trim cards and the check of a card's change. Run as `python3 -m pylib.trimtests <command>`; each command prints its
result, or its reason on stderr with exit 1.

A file's result: {whole, cases: [{case, verdict: keep | direct | remove, reason, risk, protects, other, after, raised}]}.
whole: the reader knows no case of the file, so its one entry is for the complete file, with its path as the case.
raised: why the scan keeps a case that the model said to remove."""
import json
import math
import os
import re
import subprocess
import sys
import tempfile
from types import SimpleNamespace

from .snapshot import testscan

VERDICTS = ("keep", "direct", "remove")
RISKS = ("secret", "files", "money", "approval", "core")
WHYS = ("same", "wording", "kind")
REASON_MAX = 300
GROUP_MAX = 40_000  # the characters of the other files' case names that one prompt takes
TAG = "TRIM: "
WHOLE = "the complete file"


class Refused(Exception):
    """A value this command does not take; its text is the reason the owner reads."""


def casesof(main, path):
    """The case names of a test file, [] for one whose cases the reader does not know."""
    return testscan.cases(SimpleNamespace(main=main), [path]).get(path) or []


def readable(main, path):
    at = os.path.join(main, path)
    if os.path.islink(at) or not os.path.isfile(at):
        raise Refused(f"{path} is not a file of main")
    try:
        with open(at, encoding="utf-8") as fh:
            text = fh.read()
    except (OSError, UnicodeDecodeError) as e:
        raise Refused(f"{path} could not be read: {e}") from e
    if "\0" in text or not text.strip():
        raise Refused(f"{path} {'is empty' if not text.strip() else 'is not a text file'}")


def names(main, path, others):
    """What the prompt and the answer's check need: {file, whole, cases, group: [{file, cases}], left}. others: the other
    test files of its group; those whose path is most like this one's come first, and left counts those with no room."""
    readable(main, path)
    own = casesof(main, path)
    group, used = [], 0
    near = sorted(others, key=lambda p: (-len(os.path.commonprefix([p, path])), p))
    for i, p in enumerate(near):
        cs = casesof(main, p)
        used += len(p) + sum(len(c) + 2 for c in cs)
        if used > GROUP_MAX:
            return {"file": path, "whole": not own, "cases": own or [path], "group": group, "left": len(near) - i}
        group.append({"file": p, "cases": cs})
    return {"file": path, "whole": not own, "cases": own or [path], "group": group, "left": 0}


def asked(n):
    """The part of the prompt that names the file, its cases and the other cases of its group."""
    out = [f"Test file: {n['file']}", ""]
    if n["whole"]:
        out.append(f"Conveyor knows no case of this file. Give one line for the complete file, with \"{n['file']}\" as its case.")
    else:
        out += [f"Its {len(n['cases'])} cases, one JSON string a line:", *(json.dumps(c, ensure_ascii=False) for c in n["cases"])]
    out += ["", "The cases of the other test files of its group:"]
    out += [f"{x['file']}: {json.dumps(x['cases'], ensure_ascii=False)}" for x in n["group"]] or ["none"]
    if n["left"]:
        out.append(f"Left out of this list: {n['left']} more files of the group.")
    return "\n".join(out)


def line(s):
    return isinstance(s, str) and s.strip() != "" and len(s.splitlines()) == 1


def number(x):
    return type(x) in (int, float) and math.isfinite(x) and x >= 0


def entry(v, n, known):
    """One checked line of the answer."""
    if not isinstance(v, dict) or not isinstance(v.get("case"), str):
        raise Refused("a TRIM line of the answer names no case")
    c = v["case"]
    if c not in n["cases"]:
        raise Refused(f"the answer names a case that the file does not have: {c[:200]}")
    verdict, risk, why, other = v.get("verdict"), v.get("risk"), v.get("why"), v.get("other")
    if verdict not in VERDICTS:
        raise Refused(f"the answer gives {c} no verdict of {', '.join(VERDICTS)}")
    if not line(v.get("reason")) or len(v["reason"]) > REASON_MAX:
        raise Refused(f"the answer gives {c} no reason in one line of at most {REASON_MAX} characters")
    if risk is not None and (risk not in RISKS or not line(v.get("protects"))):
        raise Refused(f"the answer does not say which risk {c} protects")
    if verdict == "remove":
        if why not in WHYS:
            raise Refused(f"the answer does not say why to remove {c}: {', '.join(WHYS)}")
        if why != "wording" and (other == c or other not in known):
            raise Refused(f"the answer names no other known case that makes {c} unnecessary")
    after = v.get("after")
    if after is not None and not number(after):
        raise Refused(f"the answer gives {c} a time that is not a number")
    return {"case": c, "verdict": verdict, "reason": v["reason"].strip(), "risk": risk,
            "protects": v["protects"].strip() if risk else None, "other": other if verdict == "remove" and why != "wording" else None,
            "after": after if verdict == "direct" else None, "raised": None}


def result(text, n):
    """The file's result from the model's text: one verdict for each case, or Refused."""
    known = {*n["cases"], *(c for x in n["group"] for c in x["cases"])}
    got = {}
    for raw in text.splitlines():
        t = re.sub(r"[\s*`_]+$", "", re.sub(r"^[\s*`_>#-]+", "", raw))
        if not t.startswith(TAG):
            continue
        try:
            v = json.loads(t[len(TAG):])
        except ValueError as e:
            raise Refused(f"a TRIM line of the answer is not JSON: {t[:200]}") from e
        x = entry(v, n, known)
        if x["case"] in got:
            raise Refused(f"the answer names {x['case']} twice")
        got[x["case"]] = x
    missing = [c for c in n["cases"] if c not in got]
    if missing:
        raise Refused(f"the answer gives no verdict for {len(missing)} of {len(n['cases'])} cases: {', '.join(missing[:5])}")
    out = [got[c] for c in n["cases"]]
    removed = {x["case"] for x in out if x["verdict"] == "remove" and not x["risk"]}
    for x in out:
        if x["verdict"] != "remove":
            continue
        if x["risk"]:
            x.update(verdict="keep", raised="The model said Remove. The case protects a risk, so the scan keeps it.")
        elif x["other"] in removed:
            x.update(verdict="keep", raised=f"The model said Remove for this case and for {x['other']}, so the scan keeps this one.")
            removed.discard(x["case"])
    return {"whole": n["whole"], "cases": out}


def draft(text):
    """The owner's draft: {groups: [{name, files: [{file, id, sec, picks: {case: verdict}}]}]}, each file once."""
    try:
        v = json.loads(text)
    except ValueError as e:
        raise Refused("the draft is not JSON") from e
    groups = v.get("groups") if isinstance(v, dict) and set(v) == {"groups"} else None
    if not isinstance(groups, list) or not groups:
        raise Refused("the draft names no group of files")
    seen = set()
    for g in groups:
        if not isinstance(g, dict) or set(g) != {"name", "files"} or not line(g["name"]) or len(g["name"]) > 150 \
                or not isinstance(g["files"], list) or not g["files"]:
            raise Refused("a group of the draft needs a name and files")
        for f in g["files"]:
            if not isinstance(f, dict) or set(f) != {"file", "id", "sec", "picks"} or not line(f["file"]) \
                    or not isinstance(f["id"], str) or not re.fullmatch(r"[0-9a-f]{12}", f["id"]) \
                    or not (f["sec"] is None or number(f["sec"])) or not isinstance(f["picks"], dict) \
                    or not all(p in VERDICTS for p in f["picks"].values()):
                raise Refused("a file of the draft needs its path, its scan, its time and its choices")
            if f["file"] in seen:
                raise Refused(f"the draft names {f['file']} twice")
            seen.add(f["file"])
    return {"groups": groups}


def chosen(f, rec, blob):
    """The cases of one draft file with the owner's choices over the scan's verdicts."""
    if not rec or rec.get("state") != "done" or rec.get("file") != f["file"]:
        raise Refused(f"there is no scan result {f['id']} of {f['file']}")
    if rec.get("blob") != blob:
        raise Refused(f"{f['file']} changed after its scan: scan it again")
    own = {c["case"] for c in rec["cases"]}
    for c in f["picks"]:
        if c not in own:
            raise Refused(f"the draft names a case that {f['file']} does not have: {c[:200]}")
    return [{**c, "verdict": f["picks"].get(c["case"], c["verdict"])} for c in rec["cases"]]


RULES = """## Rules
- Remove only the cases marked `remove`. Rewrite only the cases marked `direct`. Add no case, rename no case, and change no product code.
- A case marked `direct` keeps its name and what it proves. It calls the function, or runs the one command, that shows the risk. It runs no step that the proof does not need.
- Before you remove a case whose line names another case, read that other case. It must be there and make the same check. When it does not, or when a case marked `remove` protects a secret, the user's files or data, money, a command without approval, or the core of building, reviewing, landing and pushing, stop and ask the owner.
- Remove a helper or a fixture of these test files that only the removed cases used.
- Change no other file, with one exception: where a list has a line that holds only a removed file, or only `<file>: <case>` of a removed case, take that line out. When another file needs more than that, stop and ask the owner.
- Conveyor compares the cases of each changed test file with the `TRIM` line, and refuses a change to any other file.

## Done when
- Each case marked `remove` is gone, and each case marked `direct` or `keep` is still in its file.
- Each case marked `direct` still proves what it proved, with only the steps that the proof needs.
- The test files that the change keeps pass."""


def fenced(rows):
    """Rows as a code block, so that no text of a case or a model is Markdown, HTML or a mention."""
    top = max([2, *(len(m) for r in rows for m in re.findall(r"`+", r))]) + 1
    return "\n".join(["`" * top + "text", *rows, "`" * top])


def cards(d, results, blobs):
    """The trim cards of draft d, one for each group: {name, title, body, files: [{file, id, sec, removed, direct, keep}]}."""
    out = []
    for g in d["groups"]:
        rows, files, held = [], [], []
        for f in g["files"]:
            cs = chosen(f, results.get(f["id"]), blobs.get(f["file"]))
            whole = results[f["id"]]["whole"] is True
            by = {k: [c for c in cs if c["verdict"] == k] for k in VERDICTS}
            rows.append(f["file"])
            rows += [f"  {k}  {WHOLE if whole else c['case']}: {c['reason']}" + (f" The other case: {c['other']}." if c["other"] else "")
                     + (f" Protects: {c['protects']}." if c["protects"] else "")
                     for k in ("remove", "direct", "keep") for c in by[k]]
            held.append({"file": f["file"], "whole": whole, **{k: [c["case"] for c in by[k]] for k in ("remove", "direct", "keep")}})
            files.append({"file": f["file"], "id": f["id"], "sec": f["sec"], "whole": whole,
                          "removed": [{"case": c["case"], "reason": c["reason"]} for c in by["remove"]],
                          "direct": len(by["direct"]), "keep": len(by["keep"])})
        if not any(x["removed"] or x["direct"] for x in files):
            raise Refused(f"each case of {g['name']} is Keep, so there is nothing to trim")
        body = ("Trim the test cases that nobody needs from the test files below. The owner chose each verdict in the Board's Trim Tests view.\n\n"
                "## The cases\n" + fenced([*rows, TAG + json.dumps({"files": held}, ensure_ascii=False)]) + "\n\n" + RULES)
        out.append({"name": g["name"], "title": f"Trim the test cases of {g['name']}", "body": body, "files": files})
    return out


def back(path, case, whole, card, sha):
    """The card that puts one removed case back: {title, body}."""
    what = WHOLE if whole else "the test case"
    held = {"back": [{"file": path, "whole": whole, "cases": [case]}]}
    return {"title": f"Put back the test case of {path}" if not whole else f"Put back the test case of {path}: {WHOLE}",
            "body": f"Put back {what} that a Trim Tests card removed. The owner asked for it in the Board's Trim Tests view.\n\n"
                    "## The case\n" + fenced([path, f"  back  {WHOLE if whole else case}", TAG + json.dumps(held, ensure_ascii=False)])
                    + f"\n\n{card} removed it in commit {sha}. Take its text, and each helper and fixture that it needs, from the commit before "
                      "that one. Change no other case and no product code. Where that commit took the line of this file or case out of a list, "
                      "put the line back, and change no other file. Conveyor compares the change with the `TRIM` line.\n\n"
                      "## Done when\n- The case is in its file again and makes the same check as before its removal.\n- The test file passes."}


def listed(rows, *kinds):
    """Whether rows are files of a TRIM line: each file once, with its cases in the lists kinds, each case once."""
    for x in rows if isinstance(rows, list) else [None]:
        if not isinstance(x, dict) or set(x) != {"file", "whole", *kinds} or not line(x["file"]) or not isinstance(x["whole"], bool) \
                or not all(isinstance(x[k], list) for k in kinds):
            return False
        cs = [c for k in kinds for c in x[k]]
        if not cs or not all(isinstance(c, str) and c for c in cs) or len(set(cs)) != len(cs) or (x["whole"] and cs != [x["file"]]):
            return False
    return len({x["file"] for x in rows}) == len(rows)


def listof(body):
    """The one TRIM line of a card's body, as cards() or back() writes it."""
    ls = [x.strip() for x in body.splitlines() if x.strip().startswith(TAG)]
    if len(ls) != 1:
        raise Refused(f"the issue has {len(ls)} TRIM lines, not one")
    try:
        v = json.loads(ls[0][len(TAG):])
    except ValueError:
        v = None
    if isinstance(v, dict) and (
            (set(v) == {"files"} and listed(v["files"], *VERDICTS) and any(x["remove"] or x["direct"] for x in v["files"]))
            or (set(v) == {"back"} and listed(v["back"], "cases") and [len(x["cases"]) for x in v["back"]] == [1])):
        return v
    raise Refused(f"the TRIM line of the issue is not a list that Conveyor makes: {ls[0][:200]}")


def wrong(x, old, new, there):
    """Why the change to listed file x is not what its list asks, or None. old and new: its cases before and after."""
    f = x["file"]
    if "cases" in x:
        want = old if x["whole"] else old | set(x["cases"])
        lost, more = want - new, new - want
        if not there or lost:
            return f"{f} does not have the case to put back, or lost another case: {', '.join(sorted(lost)[:5]) or WHOLE}"
        return None if x["whole"] or not more else f"the change adds cases to {f} that the list does not name: {', '.join(sorted(more)[:5])}"
    if x["whole"]:
        if x["remove"]:
            return f"the change keeps {f}, which the list removes" if there else None
        return None if there else f"the change removes {f}, which the list keeps"
    lost, more, go = old - new, new - old, set(x["remove"])
    for what, got in ((f"removes cases of {f} that the list keeps", lost - go), (f"keeps cases of {f} that the list removes", go & new),
                      (f"adds cases to {f}", more)):
        if got:
            return f"the change {what}: {', '.join(sorted(got)[:5])}"
    return None


def copies(wt, path, top):
    """The file in HEAD and in the index of worktree wt, each written under top: (its cases, whether it is there) twice."""
    out = []
    for rev in ("HEAD", ""):
        r = subprocess.run(["git", "-C", wt, "show", f"{rev}:{path}"], capture_output=True, check=False)
        main = os.path.join(top, rev or "index")
        at = os.path.join(main, path)
        if r.returncode == 0:
            os.makedirs(os.path.dirname(at), exist_ok=True)
            with open(at, "wb") as fh:
                fh.write(r.stdout)
        out.append((set(casesof(main, path)) if r.returncode == 0 else set(), r.returncode == 0))
    return out


def linesof(wt, path, names, sign):
    """Whether the change to path only takes out (sign -) or puts back (sign +) lines that hold one of names alone."""
    r = subprocess.run(["git", "-C", wt, "--literal-pathspecs", "diff", "--cached", "--no-ext-diff", "--no-textconv", "--no-color",
                        "--no-renames", "-U0", "HEAD", "--", path], capture_output=True, check=False)
    if r.returncode:
        raise Refused(f"the change to {path} could not be read: {r.stderr.decode('utf-8', 'replace').strip()[:200]}")
    head, hunk, rest = r.stdout.decode("utf-8", "replace").partition("\n@@ ")
    if not hunk or re.search(r"^(old mode|new file|deleted file) ", head, re.MULTILINE):
        return False
    return all(x[0] == sign and x[1:].strip(" \t\r\"'`,-*") in names for x in rest.split("\n")[1:] if x and not x.startswith("@@ "))


def check(wt, body, tests, others):
    """Compares the change with the card's list: each listed file, the other changed test files, and the changed files
    that are no test file. Gives the text for the review."""
    v = listof(body)
    rows, sign = (v["files"], "-") if "files" in v else (v["back"], "+")
    mine, names = {x["file"] for x in rows}, set()
    with tempfile.TemporaryDirectory() as top:
        for x in rows:
            (old, had), (new, there) = copies(wt, x["file"], top)
            if why := wrong(x, old, new, there):
                raise Refused(why)
            names |= {f"{x['file']}: {c}" for c in x.get("remove", x.get("cases"))}
            if had != there:
                names.add(x["file"])
        for p in tests:
            if p in mine:
                continue
            (old, had), (new, there) = copies(wt, p, top)
            # With no known case, before or after, it can be a helper, which the review judges.
            if had != there or ((old or new) and not linesof(wt, p, names, sign)):
                raise Refused(f"the change edits {p}, which the list does not name")
    for p in others:
        if p not in mine and not linesof(wt, p, names, sign):
            raise Refused(f"the change edits {p}, which is not a test file of the list")
    if "back" in v:
        return "The case is in its file again, and each other case that the test files had is still there."
    n = {k: sum(len(x[k]) for x in rows) for k in ("remove", "direct", "keep")}
    return f"The cases match the list: {n['remove']} removed, {n['direct']} to rewrite and {n['keep']} to keep are in their files, and none is new."


def main(argv):
    cmd, a = argv[0], argv[1:]
    if cmd == "names":  # <worktree> <file> <names file>, the other files of its group as a JSON array on stdin: prints the prompt's part
        n = names(a[0], a[1], json.load(sys.stdin))
        with open(a[2], "w", encoding="utf-8") as fh:
            json.dump(n, fh, ensure_ascii=False)
        print(asked(n))
    elif cmd == "result":  # <text file> <names file>
        with open(a[0], encoding="utf-8", errors="replace") as t, open(a[1], encoding="utf-8") as n:
            print(json.dumps(result(t.read(), json.load(n)), ensure_ascii=False))
    elif cmd == "draft":  # the draft on stdin
        print(json.dumps(draft(sys.stdin.read()), ensure_ascii=False))
    elif cmd == "cards":  # <records file> <blobs json>, the draft on stdin: one card a line
        with open(a[0], encoding="utf-8") as fh:
            results = {x.get("id"): x for x in json.load(fh)}
        for c in cards(draft(sys.stdin.read()), results, json.loads(a[1])):
            print(json.dumps(c, ensure_ascii=False))
    elif cmd == "back":  # <file> <case> <whole> <card's name> <its commit>
        print(json.dumps(back(a[0], a[1], a[2] == "true", a[3], a[4]), ensure_ascii=False))
    elif cmd == "check":  # <worktree> <number of test files> <changed test file>... <other changed file>..., the card's body on stdin
        n = int(a[1]) + 2
        print(check(a[0], sys.stdin.read(), a[2:n], a[n:]))
    else:
        raise Refused(f"no command {cmd}")


if __name__ == "__main__":
    try:
        main(sys.argv[1:])
    except Refused as e:
        print(e, file=sys.stderr)
        sys.exit(1)

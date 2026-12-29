# SPDX-License-Identifier: Apache-2.0
"""Compare the work in an automated release before control changes any hold."""
import json
import re
import sys
from pathlib import Path
from types import SimpleNamespace

from .claim.args import ID
from .claim.settle import git
from .foreman.plugin_issue import PATH
from .recordserver import read
from .snapshot.cards import DEPID, carddeps, needs
from .snapshot.records import landedissues
from .snapshot.upnext import END


def open_issues(stream):
    try:
        rows = json.load(stream)
    except ValueError as error:
        raise ValueError(f"cannot read open issue list: {error}") from error
    if not isinstance(rows, list):
        raise TypeError("cannot read open issue list: expected an array")
    issues = {}
    for i, row in enumerate(rows, 1):
        if (not isinstance(row, dict) or type(row.get("number")) is not int or row["number"] <= 0
                or row["number"] in issues or not isinstance(row.get("title"), str)
                or not isinstance(row.get("body"), str)):
            raise ValueError(f"cannot read open issue list at entry {i}: expected a unique issue number, title and body")
        issues[row["number"]] = row
    return issues


def release_fix(issue, run):
    fix = re.search(r"^Release fix: (\S+)$", issue["body"], re.MULTILINE)
    if not fix or not run.exists():
        return False
    release = json.loads(run.read_text())
    return (release.get("kind") == "release" and release.get("version") == fix[1]
            and release.get("state") == "failed" and not release.get("restarted")
            and any(x.get("issue") == issue["number"] for x in release.get("fixes", [])))


def output(folder, *args):
    result = git(folder, *args)
    if result.returncode:
        raise ValueError(f"cannot read files in {folder}: {result.stderr.decode(errors='replace').strip()}")
    return result.stdout.decode()


def beside(issue):
    answers = set()
    for i, line in enumerate(issue["body"].splitlines(), 1):
        if re.match(r"\s*Beside\s*:", line, re.IGNORECASE):
            match = re.fullmatch(rf"Beside: (?:#([1-9][0-9]*)|({DEPID}))[ \t]+\S.*", line)
            if not match:
                raise ValueError(f"#{issue['number']} line {i}: write Beside: #N <reason> or Beside: <card id> <reason>")
            answers.add(int(match[1]) if match[1] else match[2])
    return answers


def check(main, state, cards, issues, held, batch, compare):
    head = output(main, "rev-parse", "HEAD").strip()
    tracked = {p for p in output(main, "ls-tree", "-rz", "--name-only", head).split("\0") if p and not p.endswith(".md")}
    files = {}
    for n, issue in issues.items():
        text = issue["title"] + "\n" + issue["body"]
        named = PATH.findall(text) + re.findall(r"`([^`\n]+)`", text)
        files[n] = tracked.intersection(p.removeprefix("./").rstrip(".") for p in named)
    answers = {n: beside(issues[n]) for n in compare}
    for n in compare:
        if not files[n]:
            print(f"conveyor: #{n} was not compared. It names no file on main apart from .md pages.", file=sys.stderr)
    if not any(files[n] for n in compare):
        return

    active, rows = read(state, {}, "cards")
    archive = read(state, {}, "ended")[1]
    done = set(landedissues(SimpleNamespace(st=state), archive + rows))
    work = []
    running = set()
    for card, lines in active.items():
        steps = {r["step"] for r in lines}
        if steps & END or "pushed" in steps:
            continue
        n = lines[0]["issue"]
        if not ID.fullmatch(card) or card in (".", ".."):
            raise ValueError(f"cannot read running card {card}")
        running.add(n)
        changed = set()
        tree = cards / card
        if "worktree" in steps or tree.exists():
            changed.update(output(tree, "diff", "--merge-base", "--name-only", "--no-renames", "-z", head).split("\0"))
            changed.update(output(tree, "ls-files", "--others", "--exclude-standard", "-z").split("\0"))
        if n in files:
            changed.update(files[n])
        elif n:
            print(f"conveyor: running card {card}: #{n} is absent from the open issue list. "
                  "Only worktree changes were compared. Check the files named in the issue.", file=sys.stderr)
        work.append((n, card, "running", changed))
    for n in issues:
        if n not in running and (n in batch or (n not in held and n not in done)):
            work.append((n, None, "same release" if n in batch else "open", files[n]))

    deps = {n: needs(x["body"])[0] for n, x in issues.items()}
    conflicts = []
    for n in compare:
        after = carddeps(issues[n]["body"])
        for other, card, status, names in work:
            shared = files[n] & names
            if (not shared or n == other or (other or card) in answers[n] or (other and other in deps[n])
                    or n in deps.get(other, ()) or card in after):
                continue
            label = f"#{other} ({card})" if card and other else card or f"#{other}"
            conflicts.append(f"#{n} and {label} ({status}) both change {', '.join(sorted(shared))}")
    if conflicts:
        raise ValueError("\n" + "\n".join(conflicts) +
                         "\nAdd Depends on: #N or Beside: #N <reason> on its own line in the issue body."
                         "\nFor a card without an issue, use Depends on: <card id> or Beside: <card id> <reason>.")


if __name__ == "__main__":
    from .snapshot.records import adopted
    from .snapshot.upnext import repair_title

    state, cards, main, followup, owners, *numbers = sys.argv[1:]
    try:
        issues = open_issues(sys.stdin)
        batch = set(map(int, numbers))
        compare = []
        for n in sorted(batch):
            if n not in issues:
                raise ValueError(f"cannot read open issue #{n}")
            if not release_fix(issues[n], Path(cards, "release/run.json")) and not repair_title(issues[n]["title"]):
                compare.append(n)
        if compare:
            with open(3) as control:
                held = adopted(json.load(control), list(issues.values()), followup, json.loads(owners), None, None)["held"]
            check(main, state, Path(cards), issues, held, batch, compare)
    except (ValueError, OSError, TypeError, KeyError) as error:
        sys.exit(f"conveyor: release refused: {error}")

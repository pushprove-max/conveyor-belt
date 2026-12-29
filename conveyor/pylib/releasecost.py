# SPDX-License-Identifier: Apache-2.0
"""Check the owner's answer before an automated release."""
import json
import re
import sys
from pathlib import Path


def read_rulings(rows):
    for number, line in enumerate(rows, 1):
        try:
            row = json.loads(line)
        except ValueError as exc:
            raise ValueError(f"{rows.name} line {number}: {exc}") from exc
        if not isinstance(row, dict):
            raise TypeError(f"{rows.name} line {number}: expected a ruling")
        yield row


def rulings(logs):
    for log in logs:
        try:
            rows = log.open()
        except FileNotFoundError:
            continue
        with rows:
            yield from read_rulings(rows)


def release_fix(issue, run):
    fix = re.search(r"^Release fix: (\S+)$", issue["body"], re.MULTILINE)
    if not fix or not run.exists():
        return False
    release = json.loads(run.read_text())
    return (release.get("kind") == "release" and release.get("version") == fix[1]
            and release.get("state") == "failed" and not release.get("restarted")
            and any(x.get("issue") == issue["number"] for x in release.get("fixes", [])))


# A setting: an option with two dashes, or a real key of an AI CLI (not each word before an equals sign: `x = 1`).
KEY = (r"(?:model|effort|sandbox|approval|approvals|web_search|skills|mcp_servers|tools|hooks|notify|service_tier"
       r"|CLAUDE|CODEX|ANTHROPIC|OPENAI|GEMINI|OPENCODE|ANTIGRAVITY)(?:[_.][\w.-]+)?(?=\s*=)")
SETTING = rf"(?:^|[\s`])((?:--[\w.-]+)|{KEY}|approval_policy|approvals_reviewer)\b"


def chosen(row, issue):
    """Accept a numbered picker option, with the issue's exact title or no title."""
    q, a = row.get("question"), row.get("answer")
    if row.get("source") != "ask" or row.get("pick") not in ("option", "recommended"):
        return False
    if not isinstance(q, str) or not isinstance(a, str):
        return False
    if not re.fullmatch(r"Which (?:of these(?: issues)?|issues) (?:may|should|can) (?:I|we) "
                        r"(?:build|release|approve)(?: as described)?\?", q, re.IGNORECASE):
        return False
    number = f"#{issue['number']}"
    labels = a.split(", ")
    if not all(re.fullmatch(r"#[1-9][0-9]*(?: [^,\n]+)?", label) for label in labels):
        return False
    matches = [label.removesuffix(" (Recommended)") for label in labels if label.partition(" ")[0] == number]
    return matches == [number] or matches == [f"{number} {issue['title']}"]


def ordered(row):
    """Require a complete order, including the owner's reminder about an earlier order."""
    a = row.get("answer")
    if row.get("source") != "prompt" or not isinstance(a, str):
        return False
    order = r"(?:build|release) (?:all of them|them all|all (?:the )?(?:cards|issues|waves))"
    return re.fullmatch(
        rf"(?:(?:please |i want you to )?{order}|i told you to {order}(?:\. why are you asking me again(?: about each one)?)?)[.!]?",
        " ".join(a.lower().split())) is not None


def send_rulings(rows):
    """Send picker answers and release approvals without forwarding private messages."""
    for number, row in enumerate(read_rulings(rows), 1):
        if row.get("void") is True:
            continue
        if row.get("void") is not None and row["void"] is not False:
            raise ValueError(f"{rows.name} line {number}: invalid void flag")
        source = row.get("source")
        if source == "ask":
            sent = {key: row.get(key) for key in ("id", "utc", "source", "question", "answer", "pick")}
        elif source in ("prompt", "standing"):
            if row.get("answer") in (None, ""):
                continue
            if not isinstance(row["answer"], str):
                raise ValueError(f"{rows.name} line {number}: expected a text answer")
            sent = {"id": row.get("id"), "source": source, "answer": "build all of them" if ordered(row) else True}
        else:
            continue
        print(json.dumps(sent))


def check(issue, paths, logs, fix):
    body = issue["body"]
    text = issue["title"] + "\n" + body
    sensitive = re.search(r"\b(?:models?|cli settings?|claude|codex|opencode|antigravity|opus|sonnet|haiku|gpt|gemini)\b", text, re.IGNORECASE)
    if not (sensitive or any(p in text for p in paths) or re.search(SETTING, text)):
        return
    fields = {}
    for number, line in enumerate(body.splitlines(), 1):
        match = re.match(r"^\s*(Owner|Cost|Simpler)\s*:", line)
        if match:
            key = match[1]
            if key in fields or not line.startswith(key + ": ") or not line[len(key)+2:].strip():
                raise ValueError(f"line {number}: duplicate or invalid {key}: line")
            fields[key] = line
    if "Cost" not in fields:
        raise ValueError("missing Cost: line. Ask the picker: Approve this change and its cost per card?")
    cost = fields["Cost"]
    free = bool(re.fullmatch(r"Cost: none[\s,:. —-]+\w.*", cost, re.IGNORECASE))
    if cost.lower().startswith("cost: none") and not free:
        raise ValueError("Cost: none needs a reason")
    if not free and not all(re.search(pattern, cost, re.IGNORECASE) for pattern in
                            (r"\bcalls?\b", r"\btokens?\b", r"\b(?:time|seconds?|minutes?|ms|hours?)\b|\d+s\b")):
        raise ValueError(f"{cost} needs calls, tokens and time or none with a reason")
    if "Simpler" not in fields:
        raise ValueError("missing Simpler: line")
    if fix:
        return
    change = re.sub(r"(?m)^(?:Owner|Cost|Simpler): .*", "", text)
    settings = set(re.findall(SETTING, change))
    names = {s.removeprefix("-c ") for s in re.findall(r"`([^`\n]+)`", change) if not any(s.startswith(p) for p in paths)}
    plain = re.sub(r"`[^`\n]+`", "", change)
    names.update(m[0].strip() for m in re.finditer(SETTING + r"(?:[ \t]*=[ \t]*[^\s`]+)?", plain))
    if free and not settings and re.search(r"(?im)^the owner's words\b.+", body):
        return
    ask = f"Ask the picker: Approve {issue['title']} " + " ".join(f"`{n}`" for n in sorted(names)) + "?\n" + cost
    if "Owner" not in fields:
        raise ValueError("missing Owner: ruling. " + ask)
    owner = fields["Owner"][7:]
    for row in rulings(logs):
        if row.get("id") != owner or row.get("void"):
            continue
        if free and not settings and row.get("source") in ("standing", "prompt") and row.get("answer"):
            return
        if chosen(row, issue) or ordered(row):
            return
        q = row.get("question")
        if (row.get("source") != "ask" or not isinstance(q, str)
                or not re.fullmatch(r"(yes|approve|allow|go ahead)[.!]?(?: \(Recommended\))?", row.get("answer") or "", re.IGNORECASE)):
            break
        if not names or not names.issubset(re.findall(r"`(?:-c )?([^`\n]+)`", q)):
            raise ValueError("ruling names a different setting or method. " + ask)
        if not free and cost not in q.splitlines():
            raise ValueError("ruling lacks the exact Cost: line. " + ask)
        return
    raise ValueError("no owner approval for this change. " + ask)


if __name__ == "__main__":
    if sys.argv[1] == "--send":
        try:
            with Path(sys.argv[2]).open() as rows:
                send_rulings(rows)
        except (ValueError, OSError, TypeError) as error:
            sys.exit(f"conveyor: cannot send rulings: {error}")
        sys.exit(0)

    from . import releaseoverlap
    from .snapshot.records import adopted
    from .snapshot.upnext import repair_title

    pack, local, state, cards, main, followup, owners, *numbers = sys.argv[1:]
    try:
        paths = json.loads(Path(pack).read_text()).get("pipelineFiles", [])
        issues = releaseoverlap.open_issues(sys.stdin)
        batch = set(map(int, numbers))
        compare = []
        for n in sorted(batch):
            if n not in issues:
                raise ValueError(f"cannot read open issue #{n}")
            issue = issues[n]
            fix = release_fix(issue, Path(cards, "release/run.json"))
            check(issue, paths, (Path(local), Path(state, "auto/rulings.jsonl")), fix)
            if not fix and not repair_title(issue["title"]):
                compare.append(n)
        if compare:
            with open(3) as control:
                held = adopted(json.load(control), list(issues.values()), followup, json.loads(owners), None, None)["held"]
            releaseoverlap.check(main, state, Path(cards), issues, held, batch, compare)
    except (ValueError, OSError, TypeError, KeyError) as error:
        sys.exit(f"conveyor: release refused: {error}")

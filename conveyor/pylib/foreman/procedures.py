# SPDX-License-Identifier: Apache-2.0
"""Terminal choices for the existing Foreman procedures."""
import json
import re
import sys
from datetime import date

from . import common, common_claim, context, files, note, picker, step

PICKERS = ("pack-commit", "release-run", "land-branch")
WRITES = (*PICKERS, "resume", "push-now", "push-stop", "push-anyway")


def valid(verb, args):
    if verb in ("push-stop", "push-anyway"):
        *job, why = args or [None]
        return (len(job) == (verb == "push-stop") and all(isinstance(j, str) and re.fullmatch(r"[1-9][0-9]*\.[0-9]+", j) for j in job)
                and isinstance(why, str) and bool(why.strip()) and why.isprintable())
    if verb == "release-run":
        return (len(args) in (1, 2) and args[:-1] in ([], ["prep"]) and isinstance(args[-1], str)
                and bool(re.fullmatch(r"(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){2}", args[-1])))
    if verb == "land-branch":
        return (len(args) == 1 and isinstance(args[0], str) and ".." not in args[0]
                and bool(re.fullmatch(r"[a-zA-Z0-9_][a-zA-Z0-9_./-]*", args[0])))
    return not args


def valid_preview(p):
    verb = p["act"]["verb"]
    value = p.get("preview")
    if verb == "pack-commit":
        return isinstance(value, str) and value.startswith("ask: ") and not files.PRIVATE.search(value)
    if verb == "release-run":
        return isinstance(value, str) and bool(re.fullmatch("(serial|parallel) ([1-9][0-9]*|)", value))
    return value == "" if verb == "land-branch" else "preview" not in p


def preview(p, check):
    from .actions import _ask

    repo, verb = p["act"]["project"], p["act"]["verb"]

    def read(*args):
        check([common_claim.launcher_path(), "ask", repo, *args])
        return _ask(repo, p, list(args), None)

    if verb == "pack-commit":
        rc, text = read("setup", verb)
        if rc or not text.startswith("ask: "):
            return rc, text
        p["preview"] = text
    elif verb == "release-run":
        rc, count = read(verb, "atonce")
        count = count.strip() if not rc else ""
        rc, control = read("control")
        try:
            parallel = not rc and json.loads(control)["suiteMode"] == "parallel"
        except (ValueError, TypeError, KeyError):
            parallel = False
        p["preview"] = ("parallel " if parallel else "serial ") + (count if re.fullmatch("[1-9][0-9]*", count) else "")
    else:
        p["preview"] = ""
    if not valid_preview(p):
        raise step.Pause("Check the procedure output on the host.")


def answers(p):
    verb = p["act"]["verb"]
    if verb == "release-run":
        mode, count = p["preview"].split(" ")
        parallel = "In parallel" + (f" ({count} at once)" if count else "")
        return {label + (f" {picker.MARK}" if flag == mode else ""): ["--" + flag]
                for label, flag in (("One by one", "serial"), (parallel, "parallel"))}
    if verb == "pack-commit":
        return {"Yes": ["yes"], "No": ["no"]}
    if verb == "land-branch":
        return {"Land": [], "I ordered this branch and its lint policy changes": ["--lint-policy", "yes"]}
    return {"Approve": []}


def question(p):
    act = p["act"]
    verb = act["verb"]
    where = f'{act["project"]} on {p["host"] or "this machine"} in {p["main"]}'
    if verb == "pack-commit":
        text = json.dumps(p["preview"][5:].rstrip(), ensure_ascii=False)
        descriptions = ["Commit these changes", "Leave the pack here"]
    elif verb == "release-run":
        text = f'{verb} {" ".join(act["args"])}. Run the test files one by one or in parallel?'
        descriptions = ["Slower, the least load", "Faster, more load on the machine"]
    else:
        text = f'Land {act["args"][0]}?'
        descriptions = ["Keep the lint policy check", "Give consent for those files too"]
    return {"header": "Conveyor", "multiple": False, "question": f"{where}. {text}",
            "options": [{"label": label, "description": desc} for label, desc in zip(answers(p), descriptions)]}


def push_lines(history):
    if history.active[0]["kind"] != "wake":
        return {}
    return dict(re.findall(r"(?m)^([\w.-]+): ((?:push blocked:|push ran out of time|push went on:|the push went through:).*)",
                           history.active[0]["data"]["text"]))


def actionable(line):
    return line.startswith("push blocked:") and "a repeat of that block" not in line and "nothing is asked" not in line


def matches_fix(line, card):
    if not actionable(line):
        return False
    if card is None:
        return "its fix card is not picked yet" in line and ": resume the loop" in line
    return isinstance(card, str) and note.CARD_RE.fullmatch(card) and f"its fix card {card} " in line


def separate_filing(history, act, text, push):
    repo, args = act["project"], act["args"]
    if act["verb"] == "file":
        args = [args[0]["title"], args[0]["body"]]
    body = "\n".join(map(str, args))
    for line in text.splitlines():
        if line.startswith(f"{repo}: ") and re.search(r" has waited | is still waiting| is blocked since ", line):
            for ref in re.findall(rf"{note.CARD_RE.pattern}|#\d+", line):
                pattern = rf"(?<!\w){re.escape(ref)}\b"
                if not re.search(pattern, push) and re.search(pattern, body):
                    return True
    for i, row in enumerate(history.active):
        if row["kind"] == "pick" and "call" in row["data"] and row["data"]["answer"] == "Yes":
            question = history.active[i - 1]["data"]["ask"]["question"]
            if (question.startswith(f"Add this rule to {repo}/.conveyor/card-rules.md? ")
                    and "Pitfalls: " + question in text
                    and any(question.endswith(" " + s) for s in body.splitlines() if s.startswith("- "))):
                return True
    return False


def check_push(history, act):
    from . import actions

    repo, verb = act["project"], act["verb"]
    if verb not in actions.WRITES or not (line := push_lines(history).get(repo)):
        return
    text = history.active[0]["data"]["text"]
    if not line.startswith("push blocked:"):
        if verb == "push-now" and not re.search(rf"(?m)^{re.escape(repo)}: no loop is running\b", text):
            raise step.Pause("This push needs no new action.")
        return
    if verb in (*actions.FILINGS, "file") and not separate_filing(history, act, text, line):
        raise step.Pause("Use the existing push fix card.")
    if verb not in ("push-now", "resume", "retry"):
        return
    if (verb == "retry" and isinstance(target := act["args"][0], str) and f"its fix card {target} " not in line
            and re.search(rf"(?m)^{re.escape(repo)}: .*?\b{re.escape(target)}\b.*? is blocked since ", text)):
        return
    if not actionable(line):
        raise step.Pause("This push needs no new action.")
    fix = history.push_fixes.get(repo)
    if (repo not in history.push_fixes or (fix is None and verb != "resume")
            or (verb == "retry" and act["args"] != [fix])):
        raise step.Pause("Check the push and its named fix before acting.")


def inspect_push(history):
    from . import actions

    for repo, line in push_lines(history).items():
        if not actionable(line):
            continue
        act = {"project": repo, "verb": "health", "args": [], "rulingId": None}
        try:
            status, _, body = actions.dispatch(history, act).partition("\n")
            error = json.loads(body, object_pairs_hook=step._unique)["pushError"]
            card = error["fix"]["card"]
            if status != "Exit 0" or error["kind"] != "check" or not matches_fix(line, card):
                continue
            if card is None:
                if error["fix"]["state"] != "queued":
                    continue
            elif not actions.dispatch(history, dict(act, verb="diag", args=[card])).startswith("Exit 0\n"):
                continue
        except (ValueError, KeyError, TypeError, step.Pause) as exc:
            print(f"Check the push fix for {repo}: {exc}", file=sys.stderr)
            continue
        history._put("push", {"project": repo, "card": card})


def outcome(history):
    lines = push_lines(history)
    if not lines:
        return None
    if re.search(r"(?m)^[\w.-]+: push went on: failed tests:", history.active[0]["data"]["text"]):
        return "Push went through: the failed tests passed alone."
    for line in lines.values():
        if match := re.match(r"the push went through: the push block of (.+?) failed after ", line):
            return f"Push went through: {match[1]} passes."
    for repo, card in history.push_fixes.items():
        if card and (match := re.match(r"push blocked: (.+? failed after [^;]+);", lines[repo])):
            return f"Push blocked: {match[1]}; cleared by {card}."


def questions(repo, output):
    for group in re.split(r"\n(?=\S)", output):
        if not group:
            continue
        heading, *examples = group.splitlines()
        if (re.fullmatch(r".+: [0-9]+ findings from [0-9]+ cards", heading) and examples
                and examples[-1].startswith("  proposed rule: - ")):
            yield f"Add this rule to {repo}/.conveyor/card-rules.md? " + " ".join(
                [heading, *examples[:-1], examples[-1].removeprefix("  proposed rule: ")])


def recent(previous, today):
    try:
        return len(previous) == 1 and 0 <= (today - date.fromisoformat(previous[0][2:12])).days < 7
    except ValueError:
        return False


def weekly(sid):
    from . import actions

    if not common.holds(sid):
        return
    today = date.today()
    for repo, main in common.mine(require_record=True) or []:
        state = common._read(context.state_file(), whole=True)
        suffix = " pitfalls: run conveyor.sh pitfalls again (foreman.sh procedures, Findings that repeat)"
        # The checkout owns the unqualified item. Other projects share its state file.
        tagged = f"{suffix} [{repo}]"
        if common._real(main) != common._real(common.CONVEYOR_MAIN):
            suffix = tagged
        previous = [s for s in state.splitlines() if s.startswith("- ") and s.endswith((suffix, tagged))]
        if recent(previous, today):
            continue
        host = common.host_ssh(strict=True)
        actions.guard(main, host, [common_claim.launcher_path(), "ask", repo, "pitfalls"])
        rc, output = common.ask(repo, main, "pitfalls", limit=None, host=host)
        if rc:
            print(f"Check the pitfalls result for {repo}.", file=sys.stderr)
            if "  no proposed rule:" not in output:
                continue
        for question in questions(repo, output):
            if not common.pending_put("Pitfalls: " + question + "\n"):
                raise step.Pause("Could not save the proposed rule.")
        lines = [s for s in state.splitlines() if s not in previous]
        lines.append(f"- {today}{suffix}")
        result = files.edit({"path": "state.md", "old": state, "new": "\n".join(lines) + "\n"})
        if result != "Foreman file updated.":
            raise step.Pause(result)

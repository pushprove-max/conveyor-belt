# SPDX-License-Identifier: Apache-2.0
"""Fixed terminal actions, under the Foreman claim lock."""
import hashlib
import io
import json
import re
import shlex
import subprocess
import tempfile
from contextlib import ExitStack, redirect_stderr, redirect_stdout
from pathlib import Path

from . import (
    common,
    common_claim,
    common_filing,
    common_wake,
    files,
    filing_cause,
    filing_plan,
    note,
    picker,
    plan_options,
    step,
    terminal_filing,
)
from . import procedures as proc

FILINGS = ("card", "parts", "planissues", "mockup")
WRITES = ("retry", "decide", "shut", "hold", "release", "file", *FILINGS, *proc.WRITES)
# What allows the verb without asking: a standing kind, or, for push-anyway, its own procedure (A push past its tests).
STANDING = {"retry": "review-retry", "push-stop": "push-stop", "push-anyway": "push-anyway"}
REF = re.compile(rf"(?<![\w./-])(?:https://github\.com/[\w.-]+/[\w.-]+/issues/[1-9][0-9]*|{note.CARD_RE.pattern})(?![\w/-])")


def issue(n):
    return type(n) is int and 0 < n < 2**53


def filing_args(verb, args):
    if not args:
        return False
    if verb == "file":
        return len(args) == 1 and terminal_filing.valid(args[0])
    if verb == "parts" and len(args) >= 2 and all(map(issue, args)):
        return True
    if verb in ("mockup", "parts") and not issue(args[0]):
        return False
    words = args[1:] if verb in ("mockup", "parts") else args
    if not all(isinstance(s, str) and s.strip() and "\0" not in s for s in words):
        return False
    if verb == "mockup":
        return len(args) == 2 and bool(filing_plan.HTML.search(args[1]))
    if verb == "plan-drop":
        return len(args) == 1 and bool(filing_plan.MARKDOWN.search(args[0]))
    if verb == "card":
        return len(args) == 2 and not args[0].startswith("--")
    if verb == "parts":
        return len(args) >= 6 and args[1] == "--new" and len(args) % 2 == 0
    return plan_args(args)


def plan_args(args):
    start = plan_options.first_title(args)
    count = len(args) - start
    if not filing_plan.MARKDOWN.search(args[0]) or not 2 <= count <= 80 or count % 2 or args[start].startswith("--"):
        return False
    if args[1] == "--mockup" and not filing_plan.HTML.search(args[2]):
        return False
    if start >= 3 and args[start - 2] == "--filed":
        prefix = args[start - 1].split(",")
        return (len(set(prefix)) == len(prefix) < count // 2
                and all(re.fullmatch("[1-9][0-9]*", n) for n in prefix))
    return True


def valid(act):
    if not isinstance(act, dict) or act.keys() != {"project", "verb", "args", "rulingId"}:
        return False
    repo, verb, args, rid = (act[k] for k in ("project", "verb", "args", "rulingId"))
    if not (isinstance(repo, str) and common.REPO_RE.fullmatch(repo) and isinstance(args, list)):
        return False
    if rid is not None and not (verb in (*WRITES, "plan-drop") and isinstance(rid, str) and re.fullmatch(r"[\w.-]+", rid)):
        return False
    if verb in (*FILINGS, "plan-drop", "file"):
        return filing_args(verb, args) and not (verb == "planissues" and rid and filing_plan.check_only(args))
    if verb in proc.WRITES:
        return proc.valid(verb, args)
    if verb in ("status", "pitfalls", "health"):
        return not args
    if verb == "procedures":
        return not args or len(args) == 1 and isinstance(args[0], str) and bool(re.fullmatch(r"[\w][\w '-]*", args[0]))
    if verb == "check-issue":
        return (len(args) in (1, 2) and isinstance(args[0], str)
                and all(re.fullmatch(r"[A-Za-z0-9_][A-Za-z0-9_.-]*", p) for p in args[0].split("/"))
                and (len(args) == 1 or args[1] in ("fix", "feat")))
    return _target_args(repo, verb, args)


def _target_args(repo, verb, args):
    if not args:
        return False
    target = args[0]
    card = isinstance(target, str) and note.CARD_RE.fullmatch(target) and note.matches(target, repo)
    if verb == "decide":
        return bool(card and len(args) == 2 and isinstance(args[1], str) and args[1].isprintable()
                    and re.fullmatch(r"[\w][\w .,?!:'()-]*", args[1]))
    return verb in (*WRITES, "diag") and len(args) == 1 and (bool(card) or issue(target))


def valid_files(data):
    verb = data["act"]["verb"]
    if verb == "file" and data["act"]["args"][0]["kind"] == "issue":
        return isinstance(data.get("target"), str) and bool(filing_cause.REPO.fullmatch(data["target"])) and "files" not in data
    if "target" in data:
        return False
    if verb not in ("mockup", "planissues"):
        return "files" not in data
    pattern = "[a-f0-9]{12}" if verb == "planissues" else ""
    if verb == "mockup" or data["act"]["args"][1] == "--mockup":
        pattern += "[a-f0-9]{64}"
    return isinstance(data.get("files"), str) and bool(re.fullmatch(pattern, data["files"]))


def receipt(act, digest=None, target=None, *, standing=False):
    data = {"act": act, "sha256": hashlib.sha256(json.dumps(act["args"], separators=(",", ":")).encode()).hexdigest()}
    if digest:
        data["files"] = digest
    if target:
        data["target"] = target
    if standing:
        data["standing"] = STANDING[act["verb"]]
    return data


def question(proposal):
    act = proposal["act"]
    if "preview" in proposal:
        return proc.question(proposal)
    return {"header": "Conveyor", "multiple": False,
            "question": f'Run {act["verb"]} {json.dumps(act["args"])} for {act["project"]} '
                        f'on {proposal["host"] or "this machine"} in {proposal["main"]}'
                        + (f' ({proposal["target"]})' if "target" in proposal else "")
                        + (f' (files {proposal["files"]})' if "files" in proposal else "") + "?",
            "options": [{"label": "Approve", "description": "Run this action once"},
                        {"label": "Decline", "description": "Leave the project as it is"}]}


def valid_proposal(data):
    p = data["proposal"]
    return (isinstance(p, dict) and p.keys() - {"files", "target", "preview"} == {"act", "host", "main"}
            and valid(p["act"]) and valid_files(p) and proc.valid_preview(p)
            and p["act"]["verb"] in WRITES and p["act"]["rulingId"] is None
            and isinstance(p["host"], str) and (not p["host"] or common.SSH_RE.fullmatch(p["host"]))
            and isinstance(p["main"], str) and common.MAIN_RE.fullmatch(p["main"]) and data.get("ask") == question(p))


def approved(history, proposal, rid):
    rows = history.active
    try:
        with open(common.FD + "/rulings.jsonl", encoding="utf-8") as log:
            records = (json.loads(line, object_pairs_hook=step._unique) for line in log)
            row, = [r for r in records if isinstance(r, dict) and r.get("id") == rid]
    except (ValueError, OSError):
        return False
    if row.get("void") or row.get("session") != history.mark:
        return False
    act = proposal["act"]
    if row.get("source") == "prompt":
        if act["verb"] != "hold":
            return False
        order = f'hold {act["project"]} {act["args"][0]}'
        return (rows[0]["kind"] == "owner" and rows[0]["data"].get("text") == order
                and row.get("answer") == order and row.get("pick") == "prompt" and rid == history.prompt_id)
    if act["verb"] == "planissues" and filing_plan.resuming(history, act, rid):
        return (row.get("pick") == "option" and row.get("source") == "ask" and row.get("answer") == "Approve"
                and row.get("question") == question(dict(proposal, act=filing_plan.original(act)))["question"])
    if len(rows) < 3 or rows[-1]["kind"] != "pick" or rows[-2]["data"].get("proposal") != proposal:
        return False
    pick = rows[-1]["data"]
    kind = "recommended" if pick["answer"].endswith(picker.MARK) else "option"
    return (pick.get("rulingId") == rid and pick["answer"] in proc.answers(proposal)
            and row.get("pick") == kind and row.get("source") == "ask" and row.get("question") == question(proposal)["question"]
            and row.get("answer") == pick["answer"])


def arguments(verb, args):
    if verb == "status":
        return ["foreman", "status"]
    if verb == "pack-commit":
        return ["setup", "pack-commit"]
    if verb == "resume":
        return ["control", "resume"]
    if verb == "push-stop":
        return [verb, "--job", args[0], "--why", args[1]]
    if verb == "push-anyway":
        return [verb, "--why", args[0]]
    if verb == "check-issue":
        return ["foreman", verb, args[0], *(["--kind", args[1]] if len(args) == 2 else [])]
    if verb in ("hold", "release"):
        return ["control", verb, str(args[0])]
    return [verb, *map(str, args)]


def guard(main, host, argv):
    tool = {"command": shlex.join(argv)}
    try:
        with open(common.CODE + "/../hooks/hooks.json", encoding="utf-8") as f:
            groups = json.load(f, object_pairs_hook=step._unique)["hooks"]["PreToolUse"]
        hooks = next(g["hooks"] for g in groups if g.get("matcher") == "Bash")
        for i, name in enumerate(("git-safety", "bash-guardrails", "machine-service-guard",
                                  "adversarial-review-gate", "dependency-addition-guard")):
            hook = hooks[i]
            script = f"conveyor/guards/{name}.sh"
            if not hook["command"].endswith("/shim.sh " + script) or hook["onFailure"] != "block":
                raise ValueError
            output = picker._call(script, main=main, host=host, timeout=hook["timeout"], hook_event_name="PreToolUse",
                                  tool_name="Bash", tool_input=tool)
            if output.strip():
                result = json.loads(output, object_pairs_hook=step._unique)
                info = result["hookSpecificOutput"]
                if (result.keys() != {"hookSpecificOutput"} or info["hookEventName"] != "PreToolUse"
                        or info.keys() - {"hookEventName", "permissionDecision", "permissionDecisionReason",
                                          "additionalContext", "updatedInput"}
                        or info.get("permissionDecision", "allow") != "allow" or info.get("updatedInput", tool) != tool):
                    raise ValueError
    except (StopIteration, OSError, ValueError, TypeError, KeyError, AttributeError, IndexError,
            subprocess.TimeoutExpired) as exc:
        raise step.Pause("A shell guard failed or changed the action. Check the guards.") from exc


def valid_result(data):
    return (data.keys() == {"call", "exit", "refs", "error"} and type(data["call"]) is int
            and type(data["exit"]) is int and data["error"] == ("command failed" if data["exit"] else None)
            and isinstance(data["refs"], list) and all(isinstance(r, str) and REF.fullmatch(r) for r in data["refs"]))


def page(history, key):
    body = history.sent[key]
    if not body:
        return "This action already returned."
    limit = 32768
    more = "\n[more pages]" if len(body) > limit else ""
    text = body[:limit - len(more)].decode("utf-8", "ignore")
    history.sent[key] = body[len(text.encode()):]
    return text + more


def procedures(args):
    from .main import procedure_section

    try:
        raw = Path(common.FHERE, "procedures.md").read_bytes()
        return 0, (procedure_section(raw, args[0]) if args else raw).decode("utf-8", "replace")
    except (OSError, ValueError) as exc:
        return 2, str(exc)


def _ask(repo, proposal, argv, body, card="", *, on_plan=None, plan_body=None, plan_sha=""):
    if argv[0] in ("release-run", "land-branch"):
        return common.ask(repo, proposal["main"], *argv, limit=None, merge=True, host=proposal["host"])
    env = {"ASK_IN": "", "CONVEYOR_REVIEWRETRY": card}
    out = io.StringIO()
    with ExitStack() as stack:
        if common.files_issue(tuple(argv)):
            stack.enter_context(redirect_stdout(out))
            stack.enter_context(redirect_stderr(out))
        if body is not None:
            f = stack.enter_context(tempfile.NamedTemporaryFile())
            f.write(body)
            f.flush()
            env["ASK_IN"] = f.name
        rc, output = common_filing.ask(repo, proposal["main"], *argv, limit=45, capture=True, merge=True,
                                       envs=env, host=proposal["host"],
                                       copy_plan=argv[0] == "planissues", on_plan=on_plan,
                                       plan_bytes=plan_body, plan_sha=plan_sha)
        return rc, out.getvalue() + output


def _standing_retry(repo, proposal, target):
    main, host = proposal["main"], proposal["host"]
    rc, text = common.ask(repo, main, "health", host=host)
    if rc:
        return None
    try:
        blocked = json.loads(text, object_pairs_hook=step._unique)["blocked"]
    except (KeyError, TypeError, ValueError, RecursionError, step.Pause):
        return None
    if not isinstance(blocked, list) or not all(isinstance(b, dict) for b in blocked):
        return None
    # The engine retries the whole issue, even when the proposal names a card. A card with no issue (0) is retried alone.
    number = str(target).rsplit("-", 1)[-1]
    matches = [b for b in blocked if str(b.get("issue")) == number and (number != "0" or b.get("card") == target)]
    if len(matches) != 1:
        return None
    card = matches[0].get("card")
    if not isinstance(card, str) or not note.CARD_RE.fullmatch(card) or not note.matches(card, repo):
        return None
    if target not in (card, matches[0]["issue"]) or not card.endswith("-" + number):
        return None
    rows = common_wake.retryable(json.dumps(matches), ".", repo, main, None,
                                 common.FD + "/conveyor-reported.txt", host=host)
    return next(common_wake.retryacts(rows), None)


def _standing_push(history, proposal, check, key):
    """Runs push-stop, under the standing kind push-stop, or push-anyway. The engine checks that the Foreman may and logs
    the reason in the same call. When it refuses, no question is asked: only the owner can then do it."""
    act = proposal["act"]
    argv = arguments(act["verb"], act["args"])
    check([common_claim.launcher_path(), "ask", act["project"], *argv])
    call = history._put("request", receipt(act, standing=True))
    rc, output = _ask(act["project"], proposal, argv, None)
    result = _result(history, call, key, rc, output)
    print(output.rstrip(), flush=True)
    return result


def _propose(history, proposal, check, key):
    act = proposal["act"]
    repo = act["project"]
    if act["verb"] in ("push-stop", "push-anyway"):
        return _standing_push(history, proposal, check, key)
    if act["verb"] in proc.PICKERS and (result := proc.preview(proposal, check)) is not None:
        return _result(history, history._put("request", receipt(act)), key, *result)
    retry = _standing_retry(repo, proposal, act["args"][0]) if act["verb"] == "retry" else None
    if not retry:
        return picker.open_question(history, question(proposal), proposal)
    card, takes, ref, _, did = retry
    argv = ["retry", takes]
    log = ["auto", "act", "review-retry", did]
    for command in (argv, log):
        check([common_claim.launcher_path(), "ask", repo, *command])
    call = history._put("request", receipt(act, standing=True))
    rc, output = _ask(repo, proposal, argv, None, card)
    if not rc:
        rc, line = _ask(repo, proposal, log, None, card)
        if rc:
            line = f"{ref} was retried but the act was not logged. " + line
        if not files.PRIVATE.search(line):
            print(line.rstrip(), flush=True)
        output += "\n" + line
    return _result(history, call, key, rc, output)


def _authorize(history, proposal, rid, argv):
    verb = proposal["act"]["verb"]
    if verb in proc.PICKERS and len(history.active) >= 3:
        proposal["preview"] = history.active[-2]["data"].get("proposal", {}).get("preview")
    if not approved(history, proposal, rid):
        raise step.Pause("Select Approve for this exact action first.")
    if verb in proc.PICKERS:
        argv.extend(proc.answers(proposal)[history.active[-1]["data"]["answer"]])


def dispatch(history, act):
    from .history import private_output
    from .main import member

    key = json.dumps(act, sort_keys=True)
    if not valid(act) or private_output(act):
        raise step.Pause("Check the action, project and arguments.")
    if key in history.sent:
        return page(history, key)
    repo, verb, args, rid = (act[k] for k in ("project", "verb", "args", "rulingId"))
    main = member(repo, require_record=True)
    if not main:
        raise step.Pause("Choose one project in this Foreman group.")
    proposal: dict = {"act": dict(act, rulingId=None), "main": main, "host": common.host_ssh(strict=True)}
    proc.check_push(history, act)
    argv, body, plan_body = _prepare(history, proposal, verb, args, rid)

    def check(command):
        guard(main, proposal["host"], command)
        if member(repo, require_record=True) != main or common.host_ssh(strict=True) != proposal["host"]:
            raise step.Pause("The project changed. Check its record.")

    if verb in WRITES and not (verb == "planissues" and filing_plan.check_only(args)):
        if rid is None:
            return _propose(history, proposal, check, key)
        _authorize(history, proposal, rid, argv)

    data = receipt(act, proposal.get("files"), proposal.get("target"))
    if "target" in proposal:
        return terminal_filing.issue(history, data, proposal, check,
                                     lambda call, rc, text: _result(history, call, key, rc, text))
    launcher = common_claim.launcher_path()
    check([launcher, *argv] if verb in ("procedures", "plan-drop") else [launcher, "ask", repo, *argv])
    if verb == "pack-commit":
        _recheck_pack(proposal, check)
    return _execute(history, act, proposal, argv, body, key, history._put("request", data), plan_body=plan_body)


def _recheck_pack(proposal, check):
    shown = proposal["preview"]
    if proc.preview(proposal, check) is not None or proposal["preview"] != shown:
        raise step.Pause("The pack changed. Check the new diff and choose again.")


def _prepare(history, proposal, verb, args, rid):
    if verb == "file":
        return terminal_filing.prepare(proposal, args[0]), None, None
    argv = arguments(verb, args)
    plan_out = []
    body = filing_plan.terminal(history, proposal, argv, rid, plan_out=plan_out) if verb in (*FILINGS, "plan-drop") else None
    return argv, body, (plan_out[0] if plan_out else None)


def _execute(history, act, proposal, argv, body, key, call, *, plan_body=None):
    repo, verb, args, rid = (act[k] for k in ("project", "verb", "args", "rulingId"))
    filed = []
    plan_sha = proposal.get("files", "")[:12] if verb == "planissues" and isinstance(proposal.get("files"), str) else ""
    if verb == "procedures":
        rc, output = procedures(args)
    elif verb == "plan-drop":
        rc, output = 0, f"Dropped {args[0]}"
    else:
        rc, output = _ask(repo, proposal, argv, body, on_plan=filed.append,
                          plan_body=plan_body, plan_sha=plan_sha)
    if verb == "planissues":
        refs = [line for line in output.splitlines() if REF.fullmatch(line) and common_filing.LINK.fullmatch(line)]
        if not rc and rid and not filing_plan.filed(filed[-1] if filed else argv[1], proposal["files"], output):
            rc, output = 1, output + "\nCheck the filed plan path and checksum on the host."
        return _result(history, call, key, rc, output, refs)
    return _result(history, call, key, rc, output)


def _result(history, call, key, rc, output, refs=None):
    if refs is None:
        refs = list(dict.fromkeys(REF.findall(output)))
    history._put("result", {"call": call["seq"], "exit": rc, "refs": refs, "error": "command failed" if rc else None})
    if files.PRIVATE.search(output):
        raise step.Pause("The action returned private data. Check it on the host.")
    history.sent[key] = f"Exit {rc}\n{output}".encode("utf-8", "replace")
    return page(history, key)

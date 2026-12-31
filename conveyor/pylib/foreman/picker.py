# SPDX-License-Identifier: Apache-2.0
"""Terminal input is the only source of owner messages and picker answers."""
import json
import os
import secrets
import subprocess
import sys
import termios
import tty

from . import common, common_claim, note, run, step

DECIDE = ".claude/scripts/decision.sh"
MARK = "(Recommended)"


class Message(Exception):
    """A new instruction displaced the question."""


def valid(ask):
    if not isinstance(ask, dict) or ask.keys() != {"header", "question", "options", "multiple"}:
        return False
    options = ask["options"]
    if not (isinstance(options, list) and 2 <= len(options) <= 4 and isinstance(ask["multiple"], bool)):
        return False
    labels = set()
    recommended = 0
    for opt in options:
        if not isinstance(opt, dict) or opt.keys() != {"label", "description"}:
            return False
        if not all(isinstance(s, str) and s.isprintable() for s in opt.values()):
            return False
        label = opt["label"].strip()
        name = label.removesuffix(MARK).strip()
        if not name or name in labels or MARK in name or len(name) > 500:
            return False
        recommended += label.endswith(MARK)
        labels.add(name)
    return recommended <= 1 and all(isinstance(s, str) and s.strip() and s.isprintable()
                                    for s in (ask["header"], ask["question"]))


def _call(script, *args, main=None, host="", timeout=None, **event):
    root = main or run.MAIN
    env = dict(os.environ, CONVEYOR_MAIN=root, CLAUDE_PROJECT_DIR=root, CONVEYOR_PROJECT_DIR=root, CONVEYOR_FOREMAN_DIR=common.FD,
               CONVEYOR_RULING_LOG=common.FD + "/rulings.jsonl")
    payload = dict(event, cwd=root, session_id=common.marked())
    # Local hooks receive the remote checkout in the event but cannot chdir into it.
    result = subprocess.run(["bash", common.CODE + "/../" + script, *args], env=env,
                            cwd=None if host else main, timeout=timeout,
                            input=json.dumps(payload), text=True, capture_output=True, check=False)
    if result.returncode:
        raise step.Pause(result.stderr.strip() or f"{script} failed")
    return result.stdout


def owner(text):
    row = _call(".claude/hooks/ruling-log.sh", "--terminal", hook_event_name="UserPromptSubmit", prompt=text)
    return json.loads(row)["id"] if row else None


def pending(history):
    history._load()
    if not history.active or history.active[-1]["kind"] != "ask":
        return None
    data = history.active[-1]["data"]
    if data["root"] != common._real(run.MAIN):
        raise step.Pause("Answer the pending question in its original project.")
    if "card" in data:
        # The card's record says whether the question is still open, once the owner answers here (_card_answer).
        if note.posted(data["ask"]["question"]) == [(data["card"], data["askedAt"])]:
            return history
        history._put("accepted", {"interrupted": True})
        print("The card's question changed. Check the card.", flush=True)
        return None
    for row in json.loads(_call(DECIDE, "list")):
        if (row["id"] == data["decisionId"] and row["question"] == data["ask"]["question"]
                and row["askedAt"] == data["askedAt"] and row["answeredAt"] is None):
            return history
    history._put("accepted", {"interrupted": True})
    print("The Board question changed. Check its answer.", flush=True)
    return None


def open_question(history, ask, proposal=None):
    from .history import private_output

    if not valid(ask) or private_output(ask) or private_output(proposal):
        raise step.Pause("Check the question and its options.")
    event = {"hook_event_name": "PreToolUse", "tool_name": "AskUserQuestion", "tool_input": {"questions": [ask]}}
    _call("conveyor/guards/worker-ask-guard.sh", **event)
    # The Foreman's question on a blocked card has its one decision in the card's own ledger, which can be another
    # project's or on the build host: the picker opens no second one, and sends the answer there (_card_answer).
    if proposal is None and (cards := note.posted(ask["question"])):
        card, at = cards[-1]
        if why := note.shared(ask["question"], card):
            raise step.Pause(f"No question opened: {why}, and post it again.")
        return history._put("ask", {"ask": ask, "decisionId": f"blocked-{card}", "askedAt": at,
                                    "root": common._real(run.MAIN), "card": card})
    if os.path.exists(common.FD + "/rulings.jsonl"):
        previous = _call(DECIDE, "rulings", ask["question"])
        if previous:
            print(previous, end="", flush=True)
    row = json.loads(_call(".claude/hooks/ask-records-decision.sh", "--terminal", **event))
    if row["question"] != ask["question"] or row["answeredAt"] is not None:
        raise step.Pause("Check the Board question.")
    data = {"ask": ask, "decisionId": row["id"], "askedAt": row["askedAt"], "root": common._real(run.MAIN)}
    if proposal is not None:
        data["proposal"] = proposal
    return history._put("ask", data)


def _key():
    c = sys.stdin.read(1)
    if not c or c == "\x04":
        raise EOFError
    return c


def _text(c):
    text = ""
    while c not in "\r\n":
        if c == "\x1b":
            return None
        if c in "\b\x7f" and text:
            text = text[:-1]
            print("\b \b", end="", flush=True)
        elif c.isprintable():
            text += c
            print(c, end="", flush=True)
        c = _key()
    return text.strip()


def _toggle(chosen, label, multiple):
    if not multiple:
        return [label]
    if label in chosen:
        return [item for item in chosen if item != label]
    return [*chosen, label]


def _select(labels, multiple):
    chosen = []
    while True:
        c = _key()
        if c == "\x1b":
            return None
        if c in "\r\n":
            if chosen:
                return chosen, ""
        elif c in "1234"[:len(labels)]:
            chosen = _toggle(chosen, labels[int(c) - 1], multiple)
            print(", ".join(chosen), flush=True)
        else:
            if c == "\t":
                print("Answer: ", end="", flush=True)
            text = _text(c)
            if text is None:
                return None
            if text:
                if c != "\t":
                    raise Message(text)
                return chosen if multiple else [], text


def _input(ask, decision_id=None):
    print(ask["header"], ask["question"], sep="\n")
    labels = []
    choices = []
    for i, option in enumerate(ask["options"], 1):
        labels.append(option["label"])
        choices.append({"id": str(i), "label": option["label"], "description": option["description"]})
        print(f'{i}. {option["label"]}  {option["description"]}')
    print("Number to select, Enter to confirm, Tab for text, Esc to cancel.", flush=True)
    prompt_id = f"pick:{decision_id}" if decision_id else f"pick:{secrets.token_hex(6)}"
    prompt = {
        "id": prompt_id,
        "kind": "pick",
        "cli": "foreman",
        "title": ask["header"],
        "command": "",
        "body": ask["question"],
        "choices": choices,
        "multiSelect": bool(ask["multiple"]),
        "allowOther": True,
    }
    saved = termios.tcgetattr(sys.stdin) if sys.stdin.isatty() else None
    common.report_term_state("waiting", "question", prompt=prompt)
    try:
        if saved:
            tty.setcbreak(sys.stdin, termios.TCSANOW)
        return _select(labels, ask["multiple"])
    finally:
        if saved:
            termios.tcsetattr(sys.stdin, termios.TCSANOW, saved)
        common.report_term_state("working", clear_prompt=prompt_id)
        print(flush=True)


def _finish(history, call, choice, decline):
    from .history import SECRET

    if not history.current():
        raise step.Pause("This terminal no longer holds the role.")
    data = call["data"]
    ask = data["ask"]
    q = ask["question"]
    args = ("--asked-at", data["askedAt"], "--question", q)
    if choice is None:
        # A card's question stays open on the Board: only an answer ends it.
        if "card" not in data:
            _call(DECIDE, "answer", data["decisionId"], decline, *args)
        history._put("accepted", {"interrupted": True})
        return None
    labels, text = choice
    answer = ", ".join(labels) or text
    if SECRET.search(text):
        raise step.Pause("Remove credentials from the answer.")
    response = {"answers": {q: answer}, "selected": labels or None,
                "annotations": {q: {"notes": text} if labels and text else None}}
    event = {"hook_event_name": "PostToolUse", "tool_name": "AskUserQuestion",
             "tool_input": {"questions": [ask]}, "tool_response": response}
    if "card" in data:
        row = json.loads(_call(".claude/hooks/ruling-log.sh", "--terminal", **event))
    else:
        row = json.loads(_call(DECIDE, "answer", data["decisionId"], answer, *args, "--picker", **event))
    pick = {"call": call["seq"], "answer": row["answer"], "annotations": row["annotations"],
            "rulingId": row["id"], "decisionId": data["decisionId"]}
    history._put("pick", pick)
    print("Ruling", row["id"], flush=True)
    return json.dumps({"pick": pick, **(_card_answer(data["card"], answer) if "card" in data else {})})


def _card_answer(card, answer):
    """The owner's answer goes to the card's own decision at once, not at the model's next step: the first answer counts.
    Under claim.lock. Gives the model what became of it: taken, or why not, with who answered first and when."""
    refused = []
    if note.write(common_claim.terminal_sid, card, "--answer", answer, None, refused):
        return {"notTaken": refused[0]}
    return {"taken": "The engine takes the step of this answer. Do nothing else on this question."}


def answer(history, call):
    try:
        choice = _input(call["data"]["ask"], decision_id=call["data"].get("decisionId"))
    except Message:
        if common.locked(_finish, history, call, None, "declined: the owner wrote a message instead") == 1:
            raise step.Pause("Could not confirm the holder.") from None
        raise
    return common.locked(_finish, history, call, choice, "declined: canceled")

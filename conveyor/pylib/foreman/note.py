# SPDX-License-Identifier: Apache-2.0
"""note.sh -- `foreman.sh note`: what the Foreman says of a blocked card (issue 1685). Each blocked card is the
Foreman's first (lib/foremanfirst.sh).
  <card> <what you do about it>: a note, one line, and since when (now). /pulse and the Board show the card as the
Foreman's, with the note and its age, apart from the cards that wait for the owner.
  <card> --ask <question> --options <file>: the question to the owner with its answers, OPTIONS below. It is refused
when another card's open question has the same text: a picker's answer finds its card by that text. It becomes the
card's open decision, on the Board and in the ledger, and the engine runs the step of the answer.
  <card> --ask <question>: the card waits for the owner's answer to a picker; it stays with the cards that need the
owner, and says so.
  <card> --answer <answer>: the owner's answer from the Foreman's own picker. It is taken only with its row in the
ruling log, written since the question was put to the owner, whose id goes with it, so the Foreman never answers for the
owner. When the Board answered first, it says who and when, and changes nothing. The picker itself sends it too
(picker.py, .claude/hooks/ruling-log.sh); the same answer again changes nothing.
What is written is kept where the card's record is, by ask (common.ask: over ssh when the host file names a target), as
`conveyor.sh foreman note` (commands/foreman-note.sh), which says what shows it and what ends it: the snapshot of that
record carries it. The record is the one of the Foreman's (common.mine) whose tag the card ID names
(c<time>-<tag>-<issue>, the tag the repo with each character but a letter or digit made "-": CTAG, lib/paths.sh) and
that has the card. Only the terminal holding the role or the marked interactive session writes one.
The text is made one line (tell.oneline), at most MAX characters.
The check of the role and the write are one step under claim.lock (common.locked), which a claim and an off take too: a
note is never kept for a session that lost the role while it was written. The Conveyor watcher renews the notes
(common_wake.renewnotes) while that session holds the role."""
import json
import os
import re
import sys
import tempfile
import time

from ..retrynotes import NOTE_TEXT_MAX
from ..snapshot.facts import writeatomic
from . import common, common_claim
from .tell import oneline

MAX = 300
MARK = "(Recommended)"
ASKED = "/cards-asked.json"  # _asked()
NORULING = "the ruling log has no picker answer of the owner's with that text since you put the card's question to them"
LATE = "the question may be stored already"  # the start of _put()'s reason when the time limit passed
LABEL_MAX = 500  # decision.sh's limit of an option
CARD_RE = re.compile(r"c[0-9]{8}T[0-9]{6}-[A-Za-z0-9-]+-[0-9]+")
# The steps an answer can take (foremanstep(), lib/foremanfirst.sh), each true when it needs an instruction.
STEPS = {"retry": True, "fresh": True, "land": False, "stop": False, "foreman": False}
ADDS = ("limit", "requirement")
USAGE = ("usage: foreman.sh note <card> <what you do about it> | foreman.sh note <card> --ask <question> "
         "[--options <file>] | foreman.sh note <card> --answer <the owner's answer>")


def session_of(pid):
    """The sessionId of Claude Code's sessions/<pid>.json; "" when it has none, or the file does not read."""
    cc = os.environ.get("CLAUDE_CONFIG_DIR") or os.environ.get("HOME", "") + "/.claude"
    try:
        with open(f"{cc}/sessions/{pid}.json", encoding="utf-8") as f:
            s = json.load(f)
    except (OSError, ValueError):
        return ""
    s = s.get("sessionId") if isinstance(s, dict) else None
    return s if isinstance(s, str) else ""


def _line(value, name):
    """A text of the question's file, as one line."""
    if not isinstance(value, str) or not (text := oneline(value)):
        raise ValueError(f"{name} needs a text")
    if len(text) > LABEL_MAX or not text.isprintable():
        raise ValueError(f"{name} takes at most {LABEL_MAX} printable characters")
    return text


def instruction(step, text, answer):
    """The one rule of an answer's instruction, None for none: ValueError says what breaks it, with <answer> as the
    answer's name. Read when the question is put (options()) and again before its step runs (foremanstep(),
    lib/foremanfirst.sh), as an older engine can have kept one that breaks it."""
    if STEPS[step] and (not isinstance(text, str) or not text.strip()):
        raise ValueError(f"{answer} has the step {step} and no instruction: say what removes the block")
    if not STEPS[step] and text is not None:
        raise ValueError(f"{answer} has an instruction, which the step {step} does not take")
    if text is not None and (len(text) > NOTE_TEXT_MAX or "\0" in text):
        raise ValueError(f"the instruction of {answer} takes at most {NOTE_TEXT_MAX} characters, none of them NUL")


def options(value):
    """OPTIONS: {does, wrong, answers}. does: what the card does; wrong: what is wrong; answers: two to four of {label,
    does (one line), step (STEPS), instruction (of a retry step alone), adds (ADDS: what the instruction is, for the
    Board's receipt), recommended}. Gives what the engine keeps; ValueError names the rule the value breaks."""
    if not isinstance(value, dict) or value.keys() != {"does", "wrong", "answers"}:
        raise ValueError("the file takes one JSON object with does, wrong and answers")
    out = {"does": _line(value["does"], "does"), "wrong": _line(value["wrong"], "wrong"), "answers": []}
    rows = value["answers"]
    if not isinstance(rows, list) or not 2 <= len(rows) <= 4:
        raise ValueError(f"answers takes two to four answers, not {len(rows) if isinstance(rows, list) else 'another value'}")
    for n, row in enumerate(rows, 1):
        # A terminal CLI's schema gives each key, null where it has none.
        row = {k: v for k, v in row.items() if v is not None} if isinstance(row, dict) else {}
        if not {"label", "does", "step"} <= row.keys() <= {"label", "does", "step", "instruction", "adds", "recommended"}:
            raise ValueError(f"answer {n} takes label, does, step, and instruction, adds or recommended where it has one")
        step, text, adds = row["step"], row.get("instruction"), row.get("adds")
        if not isinstance(step, str) or step not in STEPS:
            raise ValueError(f"answer {n} has an unknown step: a step is one of {', '.join(STEPS)}")
        instruction(step, text, f"answer {n}")
        if adds is not None and (text is None or adds not in ADDS):
            raise ValueError(f"adds of answer {n} is {' or '.join(ADDS)}, and goes with an instruction")
        first = row.get("recommended", False)
        if first is not True and first is not False:
            raise ValueError(f"recommended of answer {n} is true or false")
        out["answers"].append({"label": _line(row["label"], f"the label of answer {n}"), "does": _line(row["does"], f"does of answer {n}"),
                               "step": step, "recommended": first, **({} if text is None else {"instruction": text}),
                               **({} if adds is None else {"adds": adds})})
    count = sum(a["recommended"] for a in out["answers"])
    if count != 1:
        raise ValueError(f"one answer is the recommended one, not {count or 'none'}")
    if len({a["label"] for a in out["answers"]}) != len(rows):
        raise ValueError("two answers have the same label")
    # The picker puts the mark on a label, and the engine takes it off the owner's answer.
    if any(a["label"].endswith(MARK) for a in out["answers"]):
        raise ValueError(f"a label does not end with {MARK}: set recommended to true instead")
    return out


def _asked():
    """The questions with answers that this Foreman put to the owner, by card, oldest first: {question, at, after}, after
    the ruling log's newest row before the question ("" with none). In the Foreman's folder, as the ruling log is."""
    text = common._read(common.FD + ASKED)
    return json.loads(text) if text else {}


def _rulings():
    rows = []
    for line in common._read(common.FD + "/rulings.jsonl").split("\n"):
        try:
            row = json.loads(line)
        except ValueError:
            continue
        if isinstance(row, dict) and isinstance(row.get("id"), str):
            rows.append(row)
    return rows


def _keep(asked):
    return "" if writeatomic(common.FD + ASKED, json.dumps(asked) + "\n") else f"{common.FD + ASKED} cannot be written"


def posted(question):
    """(card, at) of each question put to the owner with that text. A picker's answer has the text alone, so with more
    than one card it is no card's. Twin of card_asked(), guards/lib/rulings.sh."""
    return [(card, ask["at"]) for card, ask in _asked().items() if ask["question"] == oneline(question)]


def shared(question, card, ended=()):
    """Why an answer to the question cannot go to the card: another card's question has the same text, and is none of the
    ended ones. Else ""."""
    others = [c for c, _ in posted(question) if c != card and c not in ended]
    return f"{', '.join(others)} has a question with the same text, so an answer to it names no card: write {card} in the question" if others else ""


def _records(card):
    return [(r, m) for r, m in (common.mine(quiet=True) or []) if matches(card, r)]


def _ended(sid, question, card):
    """(the other cards whose question with that text has ended, why that cannot be read or ""). ASKED does not learn of a
    shut, a retry or an answer on the Board: the engine of each record that can have the card says it (--asks)."""
    ended = []
    for other in [c for c, _ in posted(question) if c != card]:
        said = []
        for repo, main in _records(other):
            rc, out = common.ask(repo, main, "foreman", "note", sid, other, "--asks", limit=20, merge=True)
            said.append(out.strip().split("\n")[-1])
            if rc != 0 or said[-1] not in ("open", "ended"):
                return [], (f"{other} had a question with the same text, and {repo} did not say whether it is still open "
                            f"({said[-1] or 'no answer'}): write {card} in the question")
        if said and "open" not in said:
            ended.append(other)
    return ended, ""


def ruled(sid, card, answer):
    """The owner's first picker answer to the card's question since it was put to them, as the ledger keeps it, "<answer>
    (<ruling id>)", and that question; None when there is none, or it is another answer. An answer from before the question
    never counts: the same words can now stand for another step. Nor does one of another session: a picker left open there
    can show a text that was another card's. A picked label goes without the picker's mark. Words the
    owner typed go as they are, with "typed" beside the id, so the engine never takes them for a label, and a label that
    may be typed says so there (foremansaid(), lib/foremanfirst.sh). Twin of ruling-log.sh's."""
    if not (ask := _asked().get(card)):
        return None
    rows = _rulings()
    if ask["after"]:
        at = next((n for n, row in enumerate(rows) if row["id"] == ask["after"]), len(rows))
        rows = rows[at + 1:]
    for row in rows:
        if (row.get("source") == "ask" and row.get("void") is not True and row.get("session") in (None, sid) and isinstance(row.get("question"), str)
                and oneline(row["question"]) == ask["question"] and isinstance(row.get("answer"), str) and row["answer"]):
            text = oneline(row["answer"])
            label = text.removesuffix(MARK).rstrip()
            if oneline(answer) not in (text, label):
                return None
            if row.get("pick") == "typed":
                return f"{text} (typed, {row['id']})", ask["question"]
            return f"{label} ({'may be typed, ' if row.get('mayBeTyped') else ''}{row['id']})", ask["question"]
    return None


def put(sid, card, kind, text, recs, opts=None, refused=None):
    """Under claim.lock: the role checked again, then the note kept on the record's host. 0 when it is kept; else 1, and
    why, on stderr and in the list refused when it is given."""
    if why := _put(sid, card, kind, text, recs, opts):
        print(f"foreman.sh note: {why}", file=sys.stderr)
        if refused is not None:
            refused.append(why)
        return 1
    return 0


def _put(sid, card, kind, text, recs, opts):
    """Two projects can have one tag (so-lo-1 and so_lo.1): each is asked in turn until one has the card (exit 4: it has
    none). A question is kept in ASKED first, so an answer from before it never counts, also when the send fails."""
    if not common.holds(sid):
        return f"this session no longer holds the {common.NAME} role"
    if not recs:
        return f"{card} is a card of none of the {common.NAME}'s projects"
    question = None
    if kind == "--answer":
        # Two questions posted by an older version can have one text.
        if (ask := _asked().get(card)) and (why := shared(ask["question"], card)):
            return f"{why}, post it again and ask the owner again"
        if (found := ruled(sid, card, text)) is None:
            return NORULING
        text, question = found
    if opts is not None:
        ended, why = _ended(sid, text, card)
        if why := why or shared(text, card, ended):
            return why
        asked, rows = _asked(), _rulings()
        for gone in (card, *ended):
            asked.pop(gone, None)
        asked[card] = {"question": text, "at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()), "after": rows[-1]["id"] if rows else ""}
        if why := _keep(asked):
            return why
    rc, out = 4, ""
    # The question's JSON goes on stdin: over ssh too, no word of it is read by a shell.
    with tempfile.NamedTemporaryFile("w", encoding="utf-8") as f:
        more, kw = () if question is None else ("--question", question), {}
        if opts is not None:
            json.dump(opts, f)
            f.flush()
            more, kw = ("--options", "-"), {"infile": f.name}
        for repo, main in recs:
            rc, out = common.ask(repo, main, "foreman", "note", sid, card, kind, text, *more, limit=20, merge=True, **kw)
            out = out.rstrip("\n")
            if rc != 4:
                break
    if kind == "--ask" and rc in (124, 137):
        return f"{LATE}: {repo} did not answer within the time limit. Before you ask again, see whether `conveyor.sh foreman status` shows it"
    if rc != 0:
        return f"nothing is kept: {out or 'the host of the record did not answer'}"
    return ""


def matches(card, repo):
    return re.sub(r"[^A-Za-z0-9]", "-", repo) == card[17:].rsplit("-", 1)[0]


def dispatch(value):
    """The terminal already holds claim.lock in step._dispatch. options: OPTIONS, or null for a note with no answers.
    answer: true when text is the owner's picker answer (--answer)."""
    if (not isinstance(value, dict) or not {"card", "ask", "text"} <= value.keys() <= {"card", "ask", "text", "options", "answer"}
            or not isinstance(value["card"], str) or not CARD_RE.fullmatch(value["card"])
            or not isinstance(value["ask"], bool) or not isinstance(value["text"], str)
            or not isinstance(value.get("answer", False), bool)
            or not (text := oneline(value["text"])) or not text.isprintable()):
        return "Give a blocked card ID, a boolean ask and a short line of text."
    opts, refused = value.get("options"), []
    if value.get("answer"):
        if write(common_claim.terminal_sid, value["card"], "--answer", text, None, refused):
            return f"No answer kept: {refused[0]}."
        return "The owner's answer is kept. The engine takes its step."
    if opts is not None and len(text) > MAX:
        return f"No question kept: a question takes at most {MAX} characters."
    text = text[:MAX]
    if opts is not None:
        try:
            if not value["ask"]:
                raise ValueError("options go with ask true")
            opts = options(opts)
        except ValueError as e:
            return f"No question kept: {e}."
        if write(common_claim.terminal_sid, value["card"], "--ask", text, opts, refused):
            return f"{'Not confirmed' if refused[0].startswith(LATE) else 'No question kept'}: {refused[0]}."
    elif write(common_claim.terminal_sid, value["card"], "--ask" if value["ask"] else "--does", text, None, refused):
        if refused[0].startswith(LATE):
            return f"Not confirmed: {refused[0]}."
        return "No note kept. Check the blocked card and who holds the role."
    return "The card waits for the owner's answer." if value["ask"] else "The Board shows the Foreman's action."


def main(argv):
    card = argv[0] if argv else ""
    kind, rest, opts = "--does", argv[1:], None
    if rest[:1] in (["--ask"], ["--answer"]):
        kind, rest = rest[0], rest[1:]
    if kind == "--ask" and "--options" in rest:
        at = rest.index("--options")
        if len(rest) != at + 2:
            print(USAGE, file=sys.stderr)
            return 2
        try:
            with open(rest[at + 1], encoding="utf-8") as f:
                opts = options(json.load(f))
        except (OSError, ValueError) as e:
            print(f"foreman.sh note: {rest[at + 1]}: {e}; nothing changed", file=sys.stderr)
            return 2
        rest = rest[:at]
    text = oneline(" ".join(rest))
    if opts is not None and len(text) > MAX:
        print(f"foreman.sh note: a question takes at most {MAX} characters; nothing changed", file=sys.stderr)
        return 2
    text = text if kind == "--answer" else text[:MAX]
    if not CARD_RE.fullmatch(card) or not text or (kind != "--answer" and text.startswith("--")):
        print(USAGE, file=sys.stderr)
        return 2
    common.init()
    ancestors = set()
    pid = common.cc_pid(ancestors)
    if pid is None:
        fields = common._read(common.FD + "/waiter.pid").partition("\n")[0].split()
        sid = fields[3] if len(fields) == 4 and fields[2] in ancestors else ""
    else:
        sid = session_of(pid)
    if common.terminal(sid) or not common.holds(sid):
        print(f"foreman.sh note: run it in the {common.NAME}'s own session: only that session writes a note", file=sys.stderr)
        return 1
    return common.locked(write, sid, card, kind, text, opts)


def write(sid, card, kind, text, opts=None, refused=None):
    """put() on the card's record, and what it did printed. Under claim.lock."""
    if put(sid, card, kind, text, _records(card), opts, refused) != 0:
        return 1
    if kind == "--answer":
        print(f"note: the owner's answer on {card} is kept. The engine takes its step")
    elif opts is not None:
        print(f"note: the question on {card} is on the Board. The first answer counts, there or in this session, and the engine takes its step")
    elif kind == "--ask":
        print(f"note: {card} waits for the owner's answer. /pulse and the Board say so while it stays blocked")
    else:
        print(f"note: {card} shows as the {common.NAME}'s on /pulse and the Board while it stays blocked")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

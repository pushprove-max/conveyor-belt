# SPDX-License-Identifier: Apache-2.0
"""stop.sh state | reply -- the Foreman's Stop hooks (the Foreman session only; every other session passes).
state: each stop first archives the '- DONE' items of the saved state ($FD/state.md), with their indented lines
  (archive.py; a failure blocks the stop once with its error). While the open lines (all but those items:
  common.open_lines) are over the cap (CAP in run.py, which the start reads too), the stop is blocked once with their size and a request to cut
  them to TRIM bytes; the second stop (stop_hook_active) passes, so it never loops. A warning at startup alone was
  ignored. So are open lines that wait on something that is over (overlines.py), with each line and why. First, each
  stop sends the owner's profile items to the build hosts when they changed since last sent (`conveyor.sh auto send`);
  when that fails (a host not reached), the stop is blocked once with its error, so the owner is told.
reply: the turn's last reply (every text block after its last tool call or user entry, such as a refused stop's
  feedback) is refused once per turn (the turn is its opening entry: the newest user entry that is not a tool result,
  nor meta unless it holds the wake; a refused turn is marked in reply-mark, so its next stop passes) when it
  - answers a wake (the turn's opening entry holds the first line of last-wake.txt, waiter.sh) with more than what
    needs the owner: a still-running line, a progress count, a "nothing needs you", a reply that never says you, your
    or owner, or a sentence reporting a card (landed, merged, done ...) without them; a reply to a wake says only what
    needs the owner (and a "Done without asking (<kind>): ...; logged as <id>" line, the standing-yes receipt, and one
    push-block line), otherwise one word (Idle); a turn in which the owner typed a message (a queued_command entry of
    human origin after the opening) or answered a picker (an AskUserQuestion tool result, no error, that holds
    "answered") answers the owner, so its reply is not judged as a wake reply.
  A plugin-problem line (plugin_notes.py) reports a suspected defect in Conveyor itself, which the owner fixes: it needs
  the owner, so the wake check reads the reply without it. In the plugin's own repository
  (common.plugin_home) the Foreman files it there itself, so a line that does not hold "filed as #<n>" (any words may
  follow the number) is refused too, at every stop of the turn (not only once, as the checks above are). So is a turn
  that leaves a card of this Foreman's projects not yet reported (unreported.py), and a reply to a wake that confirms a
  push with no "Push went through" line, or with one that says more than the wake shows (push_proofs()), or
  with a sentence beside it that says the cleared check passes (pass_claim()).
Each refused stop is noted in $FD/refused-stops (common.refused_put), which waiter.sh reads."""
import os
import re
import subprocess
import sys

from ..snapshot.acts import Bad, values
from ..snapshot.jqv import JqError, each, enc, g, jin, opt, truth
from . import common
from .overlines import overlines
from .plugin_notes import PLUG, Notes, note_lines
from .run import CAP, field_of
from .unreported import unreported

TRIM = 5500  # over the cap, the open lines are cut well under it, so the next turns have room before it refuses again
FORM = ("'Plugin problem (for the conveyor-belt repo): <the command or step>, <what it did>, <what you expected>[, "
        "cause not checked: <what you think the cause is>], card <card>, evidence <path>'")


class Hook:
    """The hook's input (its JSON values, as jq reads them) and the stop's refusal."""

    def __init__(self, raw):
        self.vals = values(raw, whole=False)

    def field(self, key, strings=False, default=None):
        """jq -r '.<key> // <default> [| strings]' of the input: each value's line, joined."""
        return field_of(self.vals, key, default, strings)

    def block(self, reason, check="duty"):
        """Refuses the stop, noted by its stop_key, so the waiter relays again a wake it relayed at it. check_reply() also
        takes the terminal's history, whose block() counts its corrections by check; this one has no use for it."""
        common.refused_put(common.stop_key(self.field("transcript_path", strings=True)))
        print(enc({"decision": "block", "reason": reason}))
        sys.exit(0)


def _join(*parts):
    return ". ".join(p for p in parts if p)


# --- state -------------------------------------------------------------------------------------------------------

def _run(argv, merge):
    """(exit, output less its last newlines) of argv, with no stdin: its stderr (merge: its stdout and stderr)."""
    try:
        r = subprocess.run(argv, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE if merge else subprocess.DEVNULL,
                           stderr=subprocess.STDOUT if merge else subprocess.PIPE, check=False)
    except OSError as e:
        return 127, str(e)
    return r.returncode, (r.stdout if merge else r.stderr).decode("utf-8", "surrogateescape").rstrip("\n")


def _archive():
    """Moves the finished items of state.md out (archive.py): "" when done or when there is no state.md, else why not,
    by archive.py's last line."""
    st = common.FD + "/state.md"
    if not os.path.exists(st):
        return ""
    rc, out = _run(["python3", "-I", os.path.join(common.FHERE, "archive.py"), st], True)
    return "" if rc == 0 else "The DONE items of state.md were not archived: " + out.rsplit("\n", 1)[-1]


def state(hook):
    reason = state_reason(hook.field("stop_hook_active", default=False) == "true")
    if reason:
        hook.block(reason)
    return 0


def state_reason(active=None, *, state_corrected=False):
    """Only Claude supplies stop_hook_active. The terminal reports a failed send directly."""
    # An item the turn added to the owner's profile goes to the build hosts now (commands/auto.sh send), not at the
    # next `auto decide`: the engine there decides while this session is closed. A host it did not reach decides by the
    # items it last got, so the stop is refused once with why, for the owner; each later stop sends them again. Only
    # exit 1 is that failure (a host not reached, the profile not read): another code (no conveyor.sh beside it) is not.
    rc, sent = _run(["bash", common.ENGINE, "auto", "send"], False)
    # Every stop, the second one too, moves the finished items out, so the open lines counted below are what is left.
    arch = _archive()
    if active:
        return ""
    if rc == 1 and active is None:
        print(f"Could not send owner-way.md to a build host. Will retry at the next stop. {sent}", file=sys.stderr)
    if rc == 1 and not state_corrected:
        return ("The owner's profile items (owner-way.md) did not reach a build host, so that host still holds the "
                "items it last got: an item the owner added does not hold there, and one they took out still holds "
                "(for the engine's decisions and the watcher's review-retry, with auto on or off), until a later stop "
                f"sends them: {sent.replace(chr(10), ' ')} Tell the owner.")
    cap, data = CAP, common.open_lines(common.FD + "/state.md") or b""
    msg = arch
    if len(data) > cap:
        msg = _join(msg, f"state.md has {len(data)} bytes of open lines, over its {cap}-byte cap: cut them to {TRIM} "
                         "bytes: begin the line of a finished item with '- DONE', as '- DONE 2026-11-21 08:20 ET: ...' "
                         "(they are archived at the next stop) and shorten the rest")
    over = overlines(data.decode("utf-8", "surrogateescape").rstrip("\n"))
    if over:
        msg = _join(msg, f"These open lines of state.md wait on something that is over: {over}. Do what each still "
                         "owes now, then begin its line with '- DONE', or write in it what is still owed")
    return msg


# --- reply: the turn -----------------------------------------------------------------------------------------------

def _jjoin(xs):
    """jq's join("\\n"): null as "", a number or boolean as JSON; JqError for an array or object."""
    out = []
    for x in xs:
        if isinstance(x, (list, dict)):
            raise JqError("cannot join an array or object")
        out.append("" if x is None else x if isinstance(x, str) else enc(x))
    return "\n".join(out)


def _text(c):
    """A content's text: itself when it is a string, else its text blocks joined."""
    return c if isinstance(c, str) else _jjoin(g(x, "text") for x in each(c, True) if g(x, "type") == "text")


def _opens(e, w):
    """Whether entry e can open a turn: a user entry that is no tool result, nor meta unless it holds the wake w."""
    if g(e, "type") != "user" or truth(g(e, "isMeta")) and not (w and w in _text(g(e, "message", "content"))):
        return False
    c = g(e, "message", "content")
    return not isinstance(c, list) or all(g(x, "type") != "tool_result" for x in c)


def _content(e, kind):
    """The content blocks of an entry of the kind: those of a user entry's array, or each of an assistant's."""
    if g(e, "type") != kind:
        return []
    c = g(e, "message", "content")
    if kind == "user":
        return [x for x in c if isinstance(x, dict)] if isinstance(c, list) else []
    return [x for x in each(c, True) if isinstance(x, dict)]


def _answered(x, picked):
    """Whether a tool result is the owner's answer to a picker of the turn: no error, and it holds "answered"."""
    if g(x, "type") != "tool_result" or g(x, "is_error") is True or not jin(g(x, "tool_use_id"), picked):
        return False
    c = g(x, "content")
    return "answered" in (c if isinstance(c, str) else _jjoin(
        g(y, "text") for y in each(c, True) if isinstance(y, dict) and g(y, "type") == "text"))


def _owner(rest, picked):
    """Whether the owner spoke in the turn: a queued command of human origin, or an answer to a picker of it."""
    for e in rest:
        a = opt(e, "attachment")
        if g(e, "type") == "attachment" and opt(a, "type") == "queued_command" and opt(opt(a, "origin"), "kind") == "human":
            return True
    return any(_answered(x, picked) for e in rest for x in _content(e, "user"))


def _asks(rest, ok):
    """Each question of each AskUserQuestion of the turn the owner was asked (its result is no error), as JSON (its
    text and options), one apiece, so a card and a project are matched within one question."""
    out = []
    for x in (x for e in rest for x in _content(e, "assistant")):
        if g(x, "type") == "tool_use" and g(x, "name") == "AskUserQuestion" and jin(g(x, "id"), ok):
            i = g(x, "input")
            if isinstance(i, dict) and isinstance(i.get("questions"), list):
                out += [enc(y) for y in i["questions"]]
            elif isinstance(i, dict) or i is None:  # .questions? of any other value is nothing, so it gives no text
                out.append(enc(i))
    return out


def _reply(rest):
    """The text after the last tool call or user entry (a refused stop adds its feedback as a user entry), so a
    refused reply is never checked or noted again at the next stop."""
    cut, c = object(), []
    for e in rest:
        t = g(e, "type")
        if t == "user":
            c.append(cut)
        elif t == "assistant":
            c += [cut if g(x, "type") == "tool_use" else x for x in each(g(e, "message", "content"), True)]
    k = max((i for i, x in enumerate(c) if x is cut), default=-1)
    return _jjoin(g(x, "text") for x in c[k + 1:] if g(x, "type") == "text")


def read_turn(path, w):
    """The turn the stop ends, from the whole transcript (a long turn's opening entry may be thousands of entries
    back): {uuid, opening, meta, owner, asks, reply}; None when there is none or the transcript does not read."""
    try:
        vals = values(common._read(path))
        opens = [_opens(e, w) for e in vals]
        i = max((k for k, x in enumerate(opens) if x), default=None)
        if i is None:
            return None
        rest = vals[i + 1:]
        # ok: the tool calls of the turn whose result is no error: a picker a hook denied (auto on in full,
        # hooks/auto.tsx) never reached the owner.
        ok = [g(x, "tool_use_id") for e in rest for x in _content(e, "user")
              if g(x, "type") == "tool_result" and g(x, "is_error") is not True]
        picked = [g(x, "id") for e in rest for x in _content(e, "assistant")
                  if g(x, "type") == "tool_use" and g(x, "name") == "AskUserQuestion"]
        u = g(vals[i], "uuid")
        u = u if isinstance(u, str) else enc(u) if truth(u) else ""
        return {"uuid": u.rstrip("\n"), "opening": _text(g(vals[i], "message", "content")),
                "meta": g(vals[i], "isMeta") is True, "owner": _owner(rest, picked), "asks": _asks(rest, ok),
                "reply": _reply(rest).rstrip("\n")}
    except (Bad, JqError):
        return None


# --- reply: the wake check -----------------------------------------------------------------------------------------

# A "Done without asking" line (the standing-yes rule's one line to the owner) is how the owner hears of an act taken
# for them, so a wake reply may carry it. It must have the whole form, kind and id. So is one push-block line (issue
# 1683): "Push blocked: <check> failed after <card>; cleared by <fix card>", or "Push went through: <what>". Each is one
# sentence (a dot only inside a name), and a second such line is read as narration. With it taken out, even one word
# left beside it (Working.) is judged as the reply, not passed as Idle.
DONE = re.compile(r"^[\s*_>-]*done without asking \([^)]+\):.*; logged as \S+[\s*_]*$", re.IGNORECASE)
PUSHL = re.compile(r"^[\s*_>-]*(?:push blocked: (?:[^;.!?]|\.\S)+; cleared by (?:[^;.!?]|\.\S)+"
                   r"|push went through(?:: (?:[^;.!?]|\.\S)+)?)[.\s*_]*$", re.IGNORECASE)
# The one line of the procedure "A slow push" (foreman/procedures.md): "Slow push: <cause>; <what was done>; <the fix>".
SLOWL = re.compile(r"^[\s*_>-]*slow push: (?:(?:[^;.!?]|\.\S)+; ){2}(?:[^;.!?]|\.\S)+[.\s*_]*$", re.IGNORECASE)
# The wakes that procedure is for, by their kinds on the wake's first line (LATE, watch_conveyor.py).
SLOW_WAKE = re.compile(r"Conveyor:[^\n]*?(?:: |; )(?:slow push|landed work waits)(?= ?[:;|\n]|$)")
PUSHCLEAR = re.compile(r"(?m)^[^\n]+: the push went through: the push block of (.+?) failed after ")
PUSHFLAKY = re.compile(r"(?m)^[^\n]+: push went on: failed tests:")
PUSHOK_WAKE = re.compile(r"Conveyor:[^\n]*?(?:: |; )push went through(?=[;|\n]|$)")
PASSW = r"(?<![\w-])(?:pass(?:es|ed|ing)?|green|succeed(?:s|ed)?)(?![\w-])"
# Words that say a check did not pass, or must pass yet ("does not pass", "fix it so that it passes"): no claim.
NOPASS = re.compile(r"(?:\b(?:not|never|cannot|whether|if|unless|until|before|once|so that|to|must|should|make)|n['’]t)\s+"
                    r"(?:[\w`-]+\s+){0,3}?" + PASSW, re.IGNORECASE)
WAKEHIT = re.compile(r"still (?:running|working|in progress)|not done yet|\b[0-9]+ ?(?:of|/) ?[0-9]+\b[^.]*"
                     r"\b(?:done|passed|landed|tests?)\b|nothing (?:needs|for) you|no action (?:needed|required)",
                     re.IGNORECASE)
YOU = re.compile(r"(?<!\w)(?:you|your|owner(?:'?s)?)(?!\w)", re.IGNORECASE)
REPORTW = re.compile(r"(?<!\w)(?:landed|merged|pushed|passed|succeeded|finished|completed|released|deployed|done"
                     r"|running|in progress)(?!\w)", re.IGNORECASE)


def rest_of(reply, opening):
    """The reply without its plugin-problem lines, its "Done without asking" lines, one push-block line and, when the
    turn's opening is a slow-push wake, one slow-push line, and the words it may hold beside them and still be Idle (1,
    or 0 with either push line)."""
    lines = [x for x in reply.split("\n") if not re.search(PLUG, x, re.IGNORECASE) and not DONE.search(x)]
    words = 1
    for form in (PUSHL, SLOWL) if SLOW_WAKE.search(opening) else (PUSHL,):
        if sum(1 for x in lines if form.search(x)) == 1:
            lines, words = [x for x in lines if not form.search(x)], 0
    return "\n".join(lines).rstrip("\n"), words


def push_proofs(wake):
    """The "Push went through" lines that a wake shows to be true, the flaky one first; [] when it confirms no push. The
    one reader of this for the reply that the terminal writes (procedures.outcome()) and for the Stop check. No line says
    that the check passes: Push anyway clears a block without a check."""
    lines = ["Push went through: the failed tests passed alone."] if PUSHFLAKY.search(wake) else []
    lines += [f"Push went through: the push block of {check} is cleared." for check in PUSHCLEAR.findall(wake)]
    return lines or (["Push went through."] if PUSHOK_WAKE.search(wake) else [])


def push_confirmed(reply, proofs):
    """Whether the reply has a "Push went through" line, and each such line is one of proofs or has no more words."""
    def plain(line):
        return line.replace("`", "").strip(" \t\r*_>-.").lower()

    said = [x for x in map(plain, reply.split("\n")) if x.startswith("push went through")]
    return bool(said) and {*said} <= {"push went through", *map(plain, proofs)}


def pass_claim(rest, wake):
    """The first sentence beside the push line that says a check passes whose push block the wake only clears: it names
    that check, or "the check" with no card's number; "" for none. A flaky wake shows that failed tests "passed alone"."""
    names = [re.compile(rf"(?<![\w-]){re.escape(c)}(?![\w-])", re.IGNORECASE) for c in PUSHCLEAR.findall(wake)]
    if PUSHFLAKY.search(wake):
        rest = re.sub("passed alone", "", rest, flags=re.IGNORECASE)
    for said in re.split(r"[.!?]+(?=\s|$)|\n", rest) if names else []:
        named = any(n.search(said) for n in names) or re.search(r"(?i)\bchecks?\b", said) and not re.search(r"#[0-9]", said)
        if named and re.search(PASSW, NOPASS.sub("", said), re.IGNORECASE):
            return said.strip()
    return ""


def wake_hit(rest):
    """What a reply to a wake says that does not need the owner: a progress line, a reply that never says you, your or
    owner ("a report"), or a sentence that gives a card's progress without them; "" for none."""
    hit = [m.group(0) for x in rest.split("\n") for m in WAKEHIT.finditer(x)][:3]
    if not hit and not any(YOU.search(x) for x in rest.split("\n")):
        return "a report"
    if not hit:
        hit = [s.lstrip(" ") for s in re.findall(r"[^.!?]+", rest.replace("\n", " ") + " ")
               if not YOU.search(s) and REPORTW.search(s)][:3]
    return "|".join(hit)


def refuse(hook, uuid, reason):
    """Refuses the stop once per turn: the turn is marked in reply-mark, so its next stop passes."""
    if uuid is None:
        return hook.block(reason, "reply")
    try:
        os.makedirs(common.FD, exist_ok=True)
        with open(common.FD + "/reply-mark", "w", encoding="utf-8", errors="surrogateescape") as f:
            f.write(uuid + "\n")
    except OSError:
        sys.exit(0)
    hook.block(reason)


def reply(hook):
    t = hook.field("transcript_path")
    if not t or not os.path.isfile(t):
        return 0
    w = common._read(common.FD + "/last-wake.txt").split("\n", 1)[0]
    turn = read_turn(t, w)
    if turn is None or not turn["uuid"] or not turn["reply"]:
        return 0
    return check_reply(hook, turn, w)


def check_reply(hook, turn, w):
    notes = Notes()
    try:
        unfiled = note_lines(turn["reply"], notes, turn.get("note_id", turn["uuid"]))
    finally:
        notes.unlock()
    rest, pushw = rest_of(turn["reply"], turn["opening"])
    # In the plugin's own repository a plugin problem is the Foreman's to file there: a line naming no issue is
    # refused at every stop, not once per turn (reply-mark is not read or set here), so a reply never ends with it
    # unfiled; filing it, or leaving the line out (its note stays listed at start-up), lets the stop pass. In any other
    # project the owner files it, and the line passes as it is.
    if unfiled and notes.plugin_home():
        hook.block("This project is the plugin's own repository, so a plugin problem is a defect you file here yourself, "
                   "as any issue you file (it starts held until the owner says yes). File it now, then name the issue at "
                   f"the end of the line: {FORM[:-1]}, filed as #<n>'. Not filed: {unfiled[0]}")
    left = unreported(turn, w)
    if left:
        hook.block(left)
    is_wake = bool(w and w in turn["opening"] and not turn["owner"])
    proofs = push_proofs(turn["opening"]) if is_wake else []
    # At every stop too: a reply after any refusal of the turn can still say that a check passes which did not run.
    if proofs and not push_confirmed(turn["reply"], proofs):
        hook.block("This wake confirms that the push went through, so do not leave it unconfirmed or reply Idle. Include "
                   "one line: " + " or ".join(f'"{x}"' for x in proofs) + " Do not say that the check passes: Push anyway "
                   "clears the block and does not run the check.", "reply")
    if proofs and (claim := pass_claim(rest, turn["opening"])):
        hook.block(f"Leave out \"{claim}\": this wake shows only that the push block is cleared. Do not say that the check "
                   "passes: Push anyway clears the block and does not run the check.", "reply")
    if turn["uuid"] is not None and common._read(common.FD + "/reply-mark") == turn["uuid"]:
        notes.clear_turn()
        return 0
    hit = wake_hit(rest) if is_wake and len(rest.split()) > pushw else ""
    if hit:
        form = f"{FORM[:-1]}, filed as #<n>' (this is the plugin's own repository: file it here first)" \
            if notes.plugin_home() else FORM
        refuse(hook, turn["uuid"], f"A reply to a wake says only what needs the owner to act or decide ({hit} is not "
               "that). Rewrite it without that, or reply with the one word Idle if nothing needs them and no act is left "
               "to tell them of (that line, \"Done without asking (<kind>): <what>; logged as <id>.\", is kept, and so is "
               "one line \"Push blocked: <check> failed after <card>; cleared by <fix card>.\" or \"Push went through: "
               "<what>.\", and on a slow-push wake one line \"Slow push: <cause>; <stopped or left to run>; <the fix, card or issue>.\"). "
               "A suspected defect in Conveyor itself needs the owner: keep it, as its own line in the form "
               f"{form}.")
    notes.clear_turn()
    return 0


def main(argv):
    raw = sys.stdin.buffer.read().decode("utf-8", "surrogateescape")
    common.init()
    hook = Hook(raw)
    if not common.foreman(hook.field("session_id", strings=True)):
        return 0
    arg = argv[0] if argv else ""
    if arg == "state":
        return state(hook)
    if arg != "reply":
        print("usage: stop.sh state | reply", file=sys.stderr)
        return 2
    return reply(hook)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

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
    "answered") answers the owner, so its reply is not judged as a wake reply;
  - leaves the Foreman's own work undone ("haven't filed it", "I still need to file", "I'll fix", "want me to ...");
    an "I'll <verb>" in a sentence that ties it to a later event or a standing rule (when, once, after, until, every,
    if ...) is not that.
  A plugin-problem line (plugin_notes.py) reports a suspected defect in Conveyor itself, which the owner fixes: it needs
  the owner, so the wake and unfinished-work checks read the reply without it. In the plugin's own repository
  (common.plugin_home) the Foreman files it there itself, so a line that does not hold "filed as #<n>" (any words may
  follow the number) is refused too, at every stop of the turn (not only once, as the checks above are). So is a turn
  that leaves a card of this Foreman's projects not yet reported (unreported.py).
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

    def block(self, reason):
        """Refuses the stop, noted by its stop_key, so the waiter relays again a wake it relayed at it."""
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


# --- reply: the wake and unfinished-work checks --------------------------------------------------------------------

# A "Done without asking" line (the standing-yes rule's one line to the owner) is how the owner hears of an act taken
# for them, so a wake reply may carry it. It must have the whole form, kind and id. So is one push-block line (issue
# 1683): "Push blocked: <check> failed after <card>; cleared by <fix card>", or "Push went through: <what>". Each is one
# sentence (a dot only inside a name), and a second such line is read as narration. With it taken out, even one word
# left beside it (Working.) is judged as the reply, not passed as Idle.
DONE = re.compile(r"^[\s*_>-]*done without asking \([^)]+\):.*; logged as \S+[\s*_]*$", re.IGNORECASE)
PUSHL = re.compile(r"^[\s*_>-]*(?:push blocked: (?:[^;.!?]|\.\S)+; cleared by (?:[^;.!?]|\.\S)+"
                   r"|push went through(?:: (?:[^;.!?]|\.\S)+)?)[.\s*_]*$", re.IGNORECASE)
PUSHOK = re.compile(r"^[\s*_>-]*push went through(?:: (?:[^;.!?]|\.\S)+)?[.\s*_]*$", re.IGNORECASE)
PUSHOK_WAKE = re.compile(
    r"(?m)(?:Conveyor:[^\n]*?(?:: |; )push went through(?=[;|\n]|$)"
    r"|^[^\n]+: (?:the push went through:|push went on: the pre-push hook failed))"
)
WAKEHIT = re.compile(r"still (?:running|working|in progress)|not done yet|\b[0-9]+ ?(?:of|/) ?[0-9]+\b[^.]*"
                     r"\b(?:done|passed|landed|tests?)\b|nothing (?:needs|for) you|no action (?:needed|required)",
                     re.IGNORECASE)
YOU = re.compile(r"(?<!\w)(?:you|your|owner(?:'?s)?)(?!\w)", re.IGNORECASE)
REPORTW = re.compile(r"(?<!\w)(?:landed|merged|pushed|passed|succeeded|finished|completed|released|deployed|done"
                     r"|running|in progress)(?!\w)", re.IGNORECASE)


def rest_of(reply):
    """The reply without its plugin-problem lines, its "Done without asking" lines and one push-block line, and the
    words it may hold beside them and still be Idle (1, or 0 with a push-block line)."""
    rest = "\n".join(x for x in reply.split("\n") if not re.search(PLUG, x, re.IGNORECASE) and not DONE.search(x))
    lines = rest.rstrip("\n").split("\n")
    if sum(1 for x in lines if PUSHL.search(x)) == 1:
        return "\n".join(x for x in lines if not PUSHL.search(x)).rstrip("\n"), 0
    return rest.rstrip("\n"), 1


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


# The sentences of the reply, one a line (a closing quote stays with its sentence), each with its quoted text taken
# out (straight, curly and single quotes, and backticks): a reply about a phrase names it without leaving work undone.
# The quotes come out before the split, so a sentence end inside a quote ("Stop. Want me to file it?") does not leave
# half of it outside; a quote whose text ends a sentence ("No action.") leaves that end mark, so the split still ends
# its sentence there. Quoted text whose reading is unsure is never taken out (and gives no reason, see bare). A
# straight quote opens only when no quote of its kind is left before it on the line (each pair comes out from the
# left), and only at a line's start or after a space, "(" or "["; it closes at the next quote of its kind, only at a
# line's end or before a space, or before a run of ")", "]", ",", ".", ";", ":", "!", "?", "*" or "_" that a space or
# the line's end follows (**"x"**.); a list of quotes joined by "," with no space (["a","b"]) comes out whole, as
# one quote; a quote before a word (path='.github') opens and never closes. So a quote that
# cannot open (status"Done., an inch mark 5") stops each later removal on its line, and no quote's closing mark ever
# opens a pair. An apostrophe is a quote between a letter or digit and a word end "s", "t", "d", "m", "ll", "re" or
# "ve" ('I haven't filed it', it's, we'll); it is no quote at all. Any other quote in a word is a quote that cannot
# open, which leaves a single quote unsure (a possessive, the maintainers' notes, or a stray quote can look like its
# closing mark), so a single quote's text is one clause: it never holds a sentence end (".", "!", "?") or a clause end
# (";", ":", ",") before a space. But a single quote whose closing mark comes right after a sentence end can hold
# clause ends ('Yes, but want me to file it?'), as no possessive ends in one; so can one whose mark comes right after
# a letter or digit other than "s", "x" or "z" ('Yes, but want me to file it'), the letters a possessive's mark follows,
# one after "s", "x" or "z" when what follows cannot be a possessed noun phrase (punctuation, line end, or a closed-class
# word: 'Yes, but want me to file the changes' in this reply., ['x','Yes, the changes']), and any item of a list joined
# by "," (',' or ']', neither of which ends a possessive: ['Yes, changes','x'], ['x','Yes, file it (later)']). Each straight-quote removal runs again until none is left, as a match takes the
# space after it that the next quote opens after ('not yet' 'I haven't filed it'). A closing backtick, "*" or "_" ends
# a sentence too, so "I logged **`No action.`** I haven't filed it." is two.
LQ, RQ, LS, RS, AP = "\u201c", "\u201d", "\u2018", "\u2019", "\x01"
_SQ = f"(?:[^{LS}{RS}]|[^\\W_]{RS}[^\\W_])"
_CQ = r"([\]),.;:!?*_]*(?:\s|$))"
_QUOTES = (
    (re.compile(r"([^\W_])'([sStTdDmM]|[lL][lL]|[rRvV][eE])([\W_]|$)"), lambda m: m.group(1) + AP + m.group(2) + m.group(3)),
    (re.compile(r"`[^`]*([.!?])`"), r"\1"), (re.compile(r"`[^`]*`"), ""),
    (re.compile(f"{LQ}[^{LQ}{RQ}]*([.!?]){RQ}"), r"\1"), (re.compile(f"{LQ}[^{LQ}{RQ}]*{RQ}"), ""),
    (re.compile(f"{LS}{_SQ}*([.!?]){RS}"), r"\1"), (re.compile(f"{LS}{_SQ}*{RS}"), ""))
# The deferred work named as plain words ("#7" or a comma ends it). ADD's words (conjunctions, the prepositions that
# add a thing, subject pronouns) join a second thing or start a second clause, so a work with one is not one thing.
# DESCRIBE's words (the other prepositions) and REL's (a relative "that", "which", ...) start words that describe the
# head before them ("the notice for QA", "the report that mentions the notice"); both are closed sets. These sets are
# also reused by _NONPOSS below to tell a closing single quote after s/x/z from a plural possessive ("owners' notes").
OBJ = r"(?: [a-z][\w'-]*)+"
ARTICLE = {"the", "a", "an"}
DET = {"this", "that", "these", "those"}  # a determiner where a noun starts, else ("that" after a noun) REL
REL = {"that", "which", "who", "whom", "whose", "where"}
# Two words that add a thing only together: "the latest addition" or "an aside" adds nothing.
JOINED = {("in", "addition"), ("apart", "from"), ("aside", "from")}
ADD = {"and", "or", "nor", "plus", "but", "yet", "so", "then", "also", "too", "as", "than", "either", "neither", "both",
       "versus", "vs", "along", "alongside", "beside", "besides", "including", "with", "together", "i", "we", "you",
       "he", "she", "they", *(" ".join(p) for p in JOINED)}  # the two-word ones are JOINED by _words
DESCRIBE = {"via", "per", "about", "above", "across", "after", "against", "amid", "among", "around", "at", "before",
            "behind", "below", "beneath", "between", "beyond", "by", "despite", "during", "except", "excluding", "for",
            "from", "in", "inside", "into", "like", "near", "of", "off", "on", "onto", "out", "outside", "over", "past",
            "since", "through", "throughout", "till", "to", "toward", "towards", "under", "underneath", "unlike",
            "until", "up", "upon", "within", "without"}
# A particle right after the verb ("sent out the notice") belongs to the verb, not to the work.
PARTICLE = {"out", "off", "up", "over", "back", "on", "in", "away", "down", "through"}
AUX = {"is", "are", "was", "were", "be", "been", "has", "have", "had", "still"}  # "The follow-up is not filed yet"
# _SC: a single quote's text of one clause; _ST: one that can hold clause ends, and a sentence end only at its end
# (added after it); _DL and _SL: the quotes before the last of a list joined by "," (["a","b"]). Such a single quote can
# hold clause ends with or without a sentence end after them (['Yes, but want me to file it','x']), as the "','" that
# closes it ends no possessive. _SE: the last quote's text with no sentence end: one clause, or one that can hold clause
# ends when its closing mark comes right after a letter or digit other than "s", "x" or "z" ('Yes, but want me to file
# it'), or right after any letter or digit (including "s", "x" or "z") when what follows cannot be a possessed noun
# phrase (_NONPOSS: punctuation, line end, or whitespace before a non-letter or closed-class word). A possessive before
# a noun ("owners' notes?", "owners' in-progress notes?") still stays in. _LE: the last quote of a list joined by ",",
# whose "']" closes it after any character (['x','Yes, but want me to file it (later)']).
_NONPOSS_W = sorted(
    {w for w in (ARTICLE | DET | REL | AUX | ADD | (DESCRIBE - {"past", "inside", "outside"})) if " " not in w}
    | {"do", "does", "did", "will", "would", "can", "could", "may", "might", "shall", "should", "must",
       "if", "when", "whenever", "while", "because", "not", "never", "always", "only", "just", "here", "there", "now", "it"},
    key=lambda w: (-len(w), w))
_NONPOSS = r"(?:[\]),.;:!?*_]|$|\s+(?:[^A-Za-z]|(?i:" + "|".join(_NONPOSS_W) + r")(?![A-Za-z0-9_-])))"
_SC = r"(?:[^'.!?;:,]|[.!?;:,][^'\s])*[;:,]?"
_ST = r"(?:[^'.!?]|[.!?][^'\s])*"
_DL, _SL = r'(?:[^"]*",")*', "(?:" + _ST + "[.!?]?',')*"
_SE = "(?:" + _ST + r"(?:(?<=[^\W_sSxXzZ])|(?<=[^\W_])(?='" + _NONPOSS + "))|" + _SC + ")"
_LE = "(?:" + _ST + "[.!?]?',')+" + _ST + r"'(?=\])"
_STRAIGHT = (
    (re.compile(r'^((?:[^"]*[\s(\[])?[*_]*)"' + _DL + r'[^"]*([.!?])"' + _CQ),
     re.compile(r'^((?:[^"]*[\s(\[])?[*_]*)"' + _DL + r'[^"]*"' + _CQ)),
    (re.compile(r"^((?:[^']*[\s(\[])?[*_]*)'" + _SL + _ST + "([.!?])'" + _CQ),
     re.compile(r"^((?:[^']*[\s(\[])?[*_]*)'(?:" + _SL + _SE + "'|" + _LE + ")" + _CQ)))
_SPLIT = re.compile("([.!?][\"" + RQ + RS + r"')`*_]*)\s+")


def _unquote(line):
    for p, r in _QUOTES:
        line = p.sub(r, line)
    for ends, plain in _STRAIGHT:
        while True:
            line, k = ends.subn(lambda m: m.group(1) + m.group(2) + m.group(3), line, count=1)
            if not k:
                line, k = plain.subn(lambda m: m.group(1) + m.group(2), line, count=1)
            if not k:
                break
    return line.replace(AP, "'")


def sentences(rest):
    return "\n".join(_SPLIT.sub("\\1\n", _unquote(x)) for x in rest.split("\n")).rstrip("\n").split("\n")


# bare: the clauses that give no reason. A reason counts only in its own clause (";", "but", "however", "although" and
# "whereas" start a new one), so "I haven't filed it, but #7 waits for your yes" keeps its deferral, or in the clause
# right after it when that clause opens with the reason ("I haven't sent it; it needs your yes", "..., but only because
# it needs your approval"). A wait on the owner is a reason only when its subject is the deferred work ("it", "this",
# "that": "it needs your yes", "it's your call"; "which" right after the deferred work: "I haven't filed the follow-up,
# which needs your approval"; or "since <verb>ing <work>": "sent the release notice since sending the notice needs
# your approval", "The follow-up is not filed yet since filing the follow-up needs your approval"). Such a reason
# excuses a deferral only when it names the one thing the deferral is about, its head (the words before the first word
# that joins or describes: "notice" in "the notice for QA", "report" in "the report that mentions the notice"), and the
# deferral adds no second thing (no word of ADD: "notices alongside the report", "the follow-up or #7"), unless the
# "since" names the whole work again; a "since" also names the deferral's own action (not "fixed the notice since
# sending the notice ...", nor "sent the report in since sending out the report ...", nor "sent the report since
# sending the report back ..."). So it never excuses other work
# ("and #7, which waits for your yes", "sent the report that mentions the notice since sending the notice ...", "the
# report mentioning notices since sending notices ...", "the release testing report since sending the release ...",
# "since filing the release notice ...") or another deferral in the same clause. A "since" is otherwise a reason only
# in the form "since (only) you or the owner <can, must, ...>", never a time ("since your last message").
# A reason or a later event counts only before the sentence's first straight quote left in (its reading was unsure,
# so it did not come out), also in a later clause: a quoted "because" or "hold; it needs your approval" never excuses
# a deferral, but a "When" before an inch mark (5") is still a condition. A sentence on what was or was not checked is a
# disclosure the reply owes, not work left: "checked" is no undone word.
CLAUSE = re.compile(r"\s*;\s*|,?\s+(?:[Bb]ut|[Hh]owever|[Aa]lthough|[Ww]hereas)(?:[\s,]+|$)")
QLEFT = re.compile(r"\"|(?:^|[\W_])'|'(?:[\W_]|$)")  # a straight quote left in (not an apostrophe between letters)
OWNERWAIT = r"(?:needs|waits (?:on|for)) (?:your|the owner'?s)\b"
REASON = re.compile(r"\bbecause\b|\bsince (only )?(you|the owner) (alone )?(can|must|need to|needs to|have to|has to"
                    r"|should|decide|decides|approve|approves)\b|\b(it|this|that)( still| only)? " + OWNERWAIT +
                    r"|\b(it'?s|it is|this is|that is) (your|the owner'?s) (call|decision)\b", re.IGNORECASE)
VERB = {"filed": "file", "filing": "file", "sent": "send", "sending": "send", "fixed": "fix", "fixing": "fix",
        "checking": "check", "retrying": "retry", "opening": "open", "running": "run", "holding": "hold",
        "releasing": "release", **{v: v for v in ("file", "send", "fix", "check", "retry", "open", "run", "hold",
                                                    "release")}}
LEAD = re.compile(r"only\s+", re.IGNORECASE)  # "only" before a reason that opens a clause ("but only because")
# An offer ("want me to", "shall I") is refused in any sentence; a deferral only in a clause with no reason.
OFFER = re.compile(r"want me to|shall i|should i |if you'?d like|i can (?:also )?(?:file|fix|send|check|do|open|run)"
                   r"|let me know if", re.IGNORECASE)
DEFER = re.compile(r"(?:haven'?t|have not|did not|didn'?t|not yet) (?:filed|file it|sent|fixed)|not filed yet"
                   r"|\b(?:i|we) (?:still|yet) (?:need|have|got) to|\bi (?:need|have) to (?:file|fix|send|check|retry"
                   r"|open|run|hold|release)|\b(?:next|later),? i(?:'ll| will)", re.IGNORECASE)
# An "I'll <verb>" is undone work only in a sentence that ties it to no later event or standing rule ("When the queue
# empties, I'll release" leaves nothing undone now). Each line and each sentence in it is judged alone. The later event
# is read in the whole sentence, the reason in its own clause (bare). A later event after a straight quote left in
# does not count, as that "when" may be quoted text.
LATER = re.compile(r"\b(?:when|whenever|once|after|until|as soon as|each|every|at the next|if)\b", re.IGNORECASE)
ILL = re.compile(r"\bi(?:'ll| will) (?:file|fix|send|check|retry|open|run|hold|release)", re.IGNORECASE)
LEADS = re.compile(DEFER.pattern + "|" + ILL.pattern, re.IGNORECASE)  # where a deferral starts
LEADWORK = r"(?P<lead>" + LEADS.pattern + r")(?P<work>(?:" + OBJ + ")?)"  # no work: the clause's subject (_task)
WHICH = re.compile(LEADWORK + r",\s*(?:which(?: still| only)? " + OWNERWAIT
                   + r"|which is (?:your|the owner'?s) (?:call|decision)\b)", re.IGNORECASE)
# A deferral right before "since <verb>ing <work> needs your".
SINCEWORK = re.compile(LEADWORK + r" since (?:only )?(?P<ger>filing|sending|fixing|checking|retrying|opening|running"
                       r"|holding|releasing)(?P<obj>" + OBJ + ") " + OWNERWAIT, re.IGNORECASE)


def _unquoted(x):
    """The text before the first straight quote left in: a word after it may be quoted text."""
    q = QLEFT.search(x)
    return x[:q.start()] if q else x


def _words(s):
    """s's words, lowercased, less articles and a determiner where a noun starts ("that notice", "for this bug"); a
    "that" after a noun starts a relative clause ("the report that mentions the notice") and stays. A JOINED pair is one
    word ("in addition")."""
    out = []
    for x in s.lower().split():
        if out and (out[-1], x) in JOINED:
            out[-1] += " " + x
        elif x not in ARTICLE and not (x in DET and (not out or out[-1] in ADD | DESCRIBE)):
            out.append(x)
    return out


def _object(w):
    """The words w as (the PARTICLE that opens or ends them with other words, or None; the other words): "out the
    notice" and "the notice out" are ("out", ["notice"]). The particle is part of the action, on either side of the
    object: sending in a report or sending the report in is not sending it out."""
    if len(w) > 1 and w[0] in PARTICLE:
        return w[0], w[1:]
    return (w[-1], w[:-1]) if len(w) > 1 and w[-1] in PARTICLE else (None, w)


def _objects(w):
    """Each way _object() may split the words w: its own, and, when it takes a PARTICLE from their end, w whole too, as
    that word can end the noun ("the write up"). Bug: "sent out the write up since sending the write
    up" read "up" as the reason's particle alone, so the reason did not excuse its own deferral."""
    p = _object(w)
    return [p, (None, w)] if p[0] is not None and w[0] not in PARTICLE else [p]


def _clause_at(work, i):
    """Whether work[i] may start words that describe the head before it: a REL word, or an -ing word between other
    words. "testing" in "the release testing report" and "mentioning" in "the report mentioning notices" have the same
    form, and the head is "report" in one and "report" before the -ing word in the other, so the -ing word always ends
    the head, and _names takes only the whole work or the words from the -ing word ("the billing notice" keeps its head
    whole)."""
    return work[i] in REL or (0 < i < len(work) - 1 and work[i].endswith("ing"))


def _task(m, r):
    """m's deferral in the clause r as ((its action, its particle or None), the words of its work). The action is the
    lead's verb, or, for a lead with none ("I still need to", "next, I'll"), the work's first word: "I still need to send
    out the notice" or "I still need to send the notice out" is (("send", "out"), ["notice"]). A lead with no work
    after it ("The follow-up is not filed yet since ...") takes the clause's words before it, from its last comma, less
    the helping verbs at their end, as the work."""
    verb, w = _lead(m, r)
    part, w = _object(w)
    return (verb, part), w


def _lead(m, r):
    """_task()'s action and the words after it, its particle not yet split off (_object())."""
    lead, w = m.group("lead").lower().split(), _words(m.group("work"))
    if not w:
        w = _words(r[:m.start("lead")].rsplit(",", 1)[-1])
        while w and w[-1] in AUX:
            w.pop()
    verb = next((VERB[x] for x in reversed(lead) if x in VERB), None)
    if verb is None and w:
        verb, w = VERB.get(w[0], w[0]), w[1:]
    return verb, w


def _names(obj, work):
    """Whether a reason's obj names the work's one thing: obj is the whole work, or the work has no ADD word and obj is
    a run of its words that starts in its head (the words before the first ADD or DESCRIBE word or _clause_at) and ends
    where the head or the work ends ("the notice" names "the quarterly release notice" and "the notice for QA", never
    "the report that mentions the notice" or "the report mentioning the notice"). A head that ends at an -ing word may
    be the words before it or not, so only the words from the -ing word to the end name the work: "the testing report"
    names "the release testing report", but "the release" and "the report" do not."""
    if not obj or obj == work:
        return bool(obj)
    if ADD.intersection(work):
        return False
    h = next((i for i, x in enumerate(work) if x in ADD | DESCRIBE or _clause_at(work, i)), len(work))
    if h < len(work) and work[h] not in REL | DESCRIBE:
        return obj == work[h:]
    return any(work[k:k + len(obj)] == obj and k + len(obj) in (h, len(work)) for k in range(h))


def _excused(y, r):
    """The clause y less each deferral that r (y up to the first straight quote left in) gives a reason for: all of y
    on a REASON; else each deferral that a reason names is blanked. That is "<deferral> <work>, which needs your ..."
    with a work of one thing (no ADD word) and no relative clause or participle (_clause_at: "which" could name the noun
    inside it), and "<deferral> <work> since <verb>ing <obj> needs your ..." with the deferral's own verb, the same
    particle or none in the reason ("sent out the notice since sending the notice", never "sent the report since sending
    the report back"), and an obj that _names the work. Each deferral is tried where it starts, so another deferral in the same clause ("I haven't filed X, and I haven't sent Y, which needs your
    approval") is still found."""
    if REASON.search(r):
        return ""
    spans = []
    for lead in LEADS.finditer(r):
        m = WHICH.match(r, lead.start())
        w = _task(m, r)[1] if m else []
        if m and w and not ADD.intersection(w) and not any(_clause_at(w, i) for i in range(len(w))):
            spans.append(m.span())
        m = SINCEWORK.match(r, lead.start())
        if m:
            verb, w = _lead(m, r)
            if VERB[m.group("ger").lower()] == verb and any(
                    opart in (None, part) and _names(obj, work)
                    for part, work in _objects(w) for opart, obj in _objects(_words(m.group("obj")))):
                spans.append(m.span())
    for s, e in spans:  # blanked in place, so spans that overlap keep their offsets
        y = y[:s] + " " * (e - s) + y[e:]
    return y


def bare(lines):
    out = []
    for x in lines:
        # Each clause's reason is read only up to the sentence's first straight quote left in, found before the split:
        # a ";" inside a quote ('hold; it needs your approval') opens no clause of the reply's own.
        cut, ms = len(_unquoted(x)), list(CLAUSE.finditer(x))
        c = [(x[s:e], x[s:max(s, min(e, cut))]) for s, e in zip([0] + [m.end() for m in ms], [m.start() for m in ms] + [len(x)])]
        for i, (y, r) in enumerate(c):
            nxt = LEAD.sub("", c[i + 1][1], count=1) if i + 1 < len(c) else ""
            if not REASON.match(nxt):
                out.append(_excused(y, r))
    return out


def undone_hit(rest):
    """The unfinished work the reply leaves (an offer in any sentence, a deferral in a clause with no reason, an
    "I'll <verb>" tied to no later event), the first three joined by "|"; "" for none."""
    sent = sentences(rest)
    hit = [m.group(0) for x in sent for m in OFFER.finditer(x)] + [m.group(0) for x in bare(sent) for m in DEFER.finditer(x)]
    hit += [m.group(0) for x in bare([x for x in sent if not LATER.search(_unquoted(x))]) for m in ILL.finditer(x)]
    return "|".join(hit[:3])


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
    rest, pushw = rest_of(turn["reply"])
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
    if turn["uuid"] is not None and common._read(common.FD + "/reply-mark") == turn["uuid"]:
        notes.clear_turn()
        return 0
    is_wake = bool(w and w in turn["opening"] and not turn["owner"])
    if is_wake and PUSHOK_WAKE.search(turn["opening"]) and not any(PUSHOK.search(x) for x in turn["reply"].split("\n")):
        refuse(hook, turn["uuid"], "This wake confirms that the push went through, so do not leave it unconfirmed or "
               "reply Idle. Include one line \"Push went through: <check> passes.\" (or \"Push went through: the "
               "pre-push hook was skipped, as its failing tests passed alone.\" for a skipped hook).")
    hit = wake_hit(rest) if is_wake and len(rest.split()) > pushw else ""
    if hit:
        form = f"{FORM[:-1]}, filed as #<n>' (this is the plugin's own repository: file it here first)" \
            if notes.plugin_home() else FORM
        refuse(hook, turn["uuid"], f"A reply to a wake says only what needs the owner to act or decide ({hit} is not "
               "that). Rewrite it without that, or reply with the one word Idle if nothing needs them and no act is left "
               "to tell them of (that line, \"Done without asking (<kind>): <what>; logged as <id>.\", is kept, and so is "
               "one line \"Push blocked: <check> failed after <card>; cleared by <fix card>.\" or \"Push went through: "
               f"<what>.\"). A suspected defect in Conveyor itself needs the owner: keep it, as its own line in the form "
               f"{form}.")
    hit = undone_hit(rest)
    if hit:
        refuse(hook, turn["uuid"], f"Unfinished work in your reply ({hit}). If it is yours to do (file, check, retry, "
               "fix), do it now and say it is done. Keep the line only when it truly needs the owner, and say why in the "
               "same sentence.")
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

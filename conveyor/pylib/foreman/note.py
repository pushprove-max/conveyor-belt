# SPDX-License-Identifier: Apache-2.0
"""note.sh <card> [--ask] <what you do about it> -- `foreman.sh note`: the Foreman's note on a blocked card it takes
(issue 1685): what it does about the card, one line, and since when (now). /pulse and the Board show the card as the
Foreman's, with the note and its age, apart from the cards that wait for the owner. --ask: the card waits for the
owner's answer to a picker; it stays with the cards that need the owner, and says so.
The note is kept where the card's record is, by ask (common.ask: over ssh when the host file names a target), as
`conveyor.sh foreman note` (commands/foreman-note.sh), which says what shows it and what ends it: the snapshot of that
record carries it. The record is the one of the Foreman's (common.mine) whose tag the card ID names
(c<time>-<tag>-<issue>, the tag the repo with each character but a letter or digit made "-": CTAG, lib/paths.sh) and
that has the card. Only the terminal holding the role or the marked interactive session writes one.
The text is made one line (tell.oneline), at most MAX characters.
NOTED, in the Foreman's folder: line 1 the session that wrote notes, then each repo it wrote one in, which the
Conveyor watcher renews (watch-conveyor.sh renewnotes) while that session holds the role. The check of the role and
the write are one step under claim.lock (common.locked), which a claim and an off take too: a note is never kept
for a session that lost the role while it was written."""
import json
import os
import re
import sys

from . import common, common_claim
from .tell import oneline

MAX = 300
CARD_RE = re.compile(r"c[0-9]{8}T[0-9]{6}-[A-Za-z0-9-]+-[0-9]+")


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


def put(sid, card, kind, text, recs):
    """Under claim.lock: the role checked again, the note kept on the record's host, then its repo in NOTED. Two
    projects can have one tag (so-lo-1 and so_lo.1): each is asked in turn until one has the card (exit 4: it has
    none). 0 when the note is kept."""
    if not common.holds(sid):
        print(f"foreman.sh note: this session no longer holds the {common.NAME} role", file=sys.stderr)
        return 1
    rc, out, repo = 4, "", ""
    for repo, main in recs:
        rc, out = common.ask(repo, main, "foreman", "note", sid, card, kind, text, limit=20, merge=True)
        out = out.rstrip("\n")
        if rc != 4:
            break
    if rc != 0:
        print(f"foreman.sh note: no note is kept: {out or 'the host of the record did not answer'}", file=sys.stderr)
        return 1
    noted = common.FD + "/noted"
    try:
        with open(noted, "rb") as f:
            old = f.read()
    except OSError:
        old = b""
    r = repo.encode()
    if old.split(b"\n", 1)[0].decode("utf-8", "surrogateescape") != sid:
        new = sid.encode() + b"\n" + r + b"\n"
    else:
        new = old + (b"" if r in old.split(b"\n") else r + b"\n")
    tmp = f"{noted}.{os.getpid()}"
    try:
        with open(tmp, "wb") as f:
            f.write(new)
        os.replace(tmp, noted)
    except OSError:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        print(f"foreman.sh note: {noted} cannot be written", file=sys.stderr)
        return 1
    return 0


def matches(card, repo):
    return re.sub(r"[^A-Za-z0-9]", "-", repo) == card[17:].rsplit("-", 1)[0]


def dispatch(value):
    """The terminal already holds claim.lock in step._dispatch."""
    if (not isinstance(value, dict) or value.keys() != {"card", "ask", "text"}
            or not isinstance(value["card"], str) or not CARD_RE.fullmatch(value["card"])
            or not isinstance(value["ask"], bool) or not isinstance(value["text"], str)
            or not (text := oneline(value["text"])[:MAX]) or not text.isprintable()):
        return "Give a blocked card ID, a boolean ask and a short line of text."
    kind = "--ask" if value["ask"] else "--does"
    if write(common_claim.terminal_sid, value["card"], kind, text):
        return "No note kept. Check the blocked card and who holds the role."
    return "The card waits for the owner's answer." if value["ask"] else "The Board shows the Foreman's action."


def main(argv):
    card = argv[0] if argv else ""
    kind, rest = "--does", argv[1:]
    if rest[:1] == ["--ask"]:
        kind, rest = "--ask", rest[1:]
    text = oneline(" ".join(rest))[:MAX]
    if not CARD_RE.fullmatch(card) or not text:
        print("usage: foreman.sh note <card> [--ask] <what you do about it>", file=sys.stderr)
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
    return common.locked(write, sid, card, kind, text)


def write(sid, card, kind, text):
    recs = [(r, m) for r, m in (common.mine(quiet=True) or []) if matches(card, r)]
    if not recs:
        print(f"foreman.sh note: {card} is a card of none of the {common.NAME}'s projects", file=sys.stderr)
        return 1
    if put(sid, card, kind, text, recs) != 0:
        return 1
    if kind == "--ask":
        print(f"note: {card} waits for the owner's answer. /pulse and the Board say so while it stays blocked")
    else:
        print(f"note: {card} shows as the {common.NAME}'s on /pulse and the Board while it stays blocked")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

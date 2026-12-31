# SPDX-License-Identifier: Apache-2.0
"""A run of foreman.sh (main.py): its hook input and session (IN, SID), the main checkout it runs for (MAIN), the
start's options, the sizes of what it prints, and the text helpers its parts share. The stop (stop.py) reads CAP here,
so the cap of the saved state has one place."""
import os
import sys

from ..snapshot.acts import values
from ..snapshot.jqv import enc, opt, truth

# The saved state's open lines (state.md) are kept under CAP bytes; the live summary prints at most LIVE_CAP; the
# start's text stays under CTX_LIMIT, and the rules hook's and the state hook's outputs under RULES_LIMIT and
# STATE_LIMIT (Claude Code keeps a hook's output under 10,000 characters whole).
CAP = 8000
LIVE_CAP = 1500
CTX_LIMIT = 9000
RULES_LIMIT = 9000
STATE_LIMIT = 9000
# What the words hook adds around the claim (start.words), in bytes: its two lines, the title, the \ JSON puts before
# each newline. claim_cmd leaves it room (claim_add), and the claim's lines, measured (bug: a guess cut the saved state).
WORDS_ADD = 300

IN: str = ""  # the hook's input, for start, rules, state, words, filing and filed
VALS: list = []  # its JSON values, as jq reads them
SID: str = ""  # the session it names
MAIN: str = ""  # the main checkout this runs for
RULES_APART: bool = False  # start --rules-apart: rules.md goes by the rules hook, not in the start
STATE_APART: bool = False  # start --state-apart: state.md goes by the state hook
WORDS: bool = False  # words: a prompt that is not the owner's words for the role


def read_input(raw):
    """Takes the hook's input: IN, its values and SID."""
    global IN, VALS, SID
    IN = raw.rstrip("\n")
    VALS = values(raw, whole=False)
    SID = field("session_id")


def field(key, default=None, strings=True):
    """jq -r '.<key> // <default> [| strings]' of the hook's input: each value's line, joined."""
    return field_of(VALS, key, default, strings)


def field_of(vals, key, default=None, strings=False):
    """jq -r '.<key> // <default> [| strings]' of JSON values vals: each value's line, joined."""
    out = []
    for v in vals:
        if v is not None and not isinstance(v, dict):
            continue  # jq stops on that value, and goes on to the next
        x = opt(v, key)
        x = x if truth(x) else default
        if x is not None and (isinstance(x, str) or not strings):
            out.append(x if isinstance(x, str) else enc(x))
    return "\n".join(out)


def out(text):
    """Prints text as it is, at once (a command run after it prints after it)."""
    sys.stdout.write(text)
    sys.stdout.flush()


def say(obj):
    """Prints the hook's output, one JSON line, as jq -c writes it."""
    out(enc(obj) + "\n")


def sub(text):
    """$(...) of a command that printed text: its last newlines dropped."""
    return text.rstrip("\n")


def nb(text):
    """The text's size in bytes, as wc -c counts it."""
    return len(text.encode("utf-8", "surrogateescape"))


def size(path):
    """The file's size in bytes; 0 when it is missing ([ -s <path> ] is size(path) > 0)."""
    try:
        return os.stat(path).st_size
    except OSError:
        return 0


def cat(path):
    """The file's text, whole; "" when it does not read."""
    try:
        with open(path, "rb") as f:
            return f.read().decode("utf-8", "surrogateescape")
    except OSError:
        return ""


def records_of(data):
    """The lines of bytes as awk reads its records: a last newline ends the last line and begins none."""
    rows = data.split(b"\n")
    if rows[-1] == b"":
        rows.pop()
    return rows


def head(path, cap):
    """The whole lines of the file, each with its newline, while their bytes (each newline counted) stay within cap:
    `LC_ALL=C awk -v cap=<cap> '{ used += length($0) + 1; if (used > cap) exit; print }'`."""
    try:
        with open(path, "rb") as f:
            data = f.read()
    except OSError:
        return ""
    got, used = [], 0
    for r in records_of(data):
        used += len(r) + 1
        if used > cap:
            break
        got.append(r + b"\n")
    return b"".join(got).decode("utf-8", "surrogateescape")


def cc(env=None):
    """Claude Code's folder in env, else in this environment: CLAUDE_CONFIG_DIR, else ~/.claude."""
    env = os.environ if env is None else env
    return env.get("CLAUDE_CONFIG_DIR") or env.get("HOME", "") + "/.claude"

# SPDX-License-Identifier: Apache-2.0
"""watch-alerts.sh [--once | --fresh] -- the Foreman's alerts watcher, run by waiter.sh. Once a minute it reads the
Board's data file (data.js, `window.DASH = {...};`), which the host file names as foreman.board, runs the Board's alert
rules over its usage limit and Metrics steps and the open decisions of the Foreman's own projects, and on any active
alert not seen yet puts one wake in pending, one line per alert, and exits. An alert's id is <key>-<since epoch>: the
key, without that stamp, is in alerts-seen.txt from its wake until it is no longer active, so one condition wakes once
while it lasts, and again when it clears and comes back.
With no data file named, or none readable yet, it still alerts on those decisions.
For tests: --once (one poll: exit 0 with a wake put, 1 with nothing new)."""
import functools
import glob
import os
import re
import subprocess
import sys
import time

from ..rowsview import JqError, g, jcmp
from ..snapshot.acts import interp, values
from ..views import enc
from . import common

ALERTS_JQ = os.path.join(os.path.dirname(common.CODE), ".claude/scripts/dashboard_alerts.jq")
QLINE = "Alert: Question waiting on the owner over 1 h: "
POLL_S = 60


def rules(limit, decisions, steps=()):
    """The Board's alert rules (dashboard_alerts.jq) over the limit (a JSON text: an object, or null), the decisions and
    the Board's Metrics steps (every card's steps of the last 25 h, each a part of its own, which the cache-write alert
    names the card step of each session that wrote cache by): each active alert, {key, line}, its line cut at 1000
    characters (a cache-write alert naming its five card steps runs past 600). None when the rules do not run."""
    parts = "".join([f'{{"limit": {limit}, "needsMax": {{"decisions": {enc(decisions)}}}}}\n']
                    + [enc({"metrics": {"steps": s}}) + "\n" for s in steps])
    try:
        r = subprocess.run(["jq", "-cn", "--slurpfile", "parts", "/dev/stdin", "--argjson", "srcs", "[]", "--argjson",
                            "preva", "[{}]", "--argjson", "now", str(int(time.time())), "-f", ALERTS_JQ],
                           input=parts.encode(), stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, check=False)
    except OSError:
        return None
    if r.returncode != 0:
        return None
    out = []
    try:
        for v in values(r.stdout.decode("utf-8", "replace")):
            a = v.get("alerts") if isinstance(v, dict) else None
            a = [] if a is None or a is False else a
            if not isinstance(a, (list, dict)):
                return None
            for x in a if isinstance(a, list) else a.values():
                if not isinstance(x, dict) or not isinstance(x.get("id"), str):
                    continue
                t = x.get("text")
                t = t if t is not None and t is not False else x["id"]
                out.append({"key": re.sub(r"-[0-9]{9,}$", "", x["id"], count=1),
                            "line": re.sub(r"\s+", " ", interp(t))[:1000]})
    except ValueError:
        return None
    return out


def _choices(opts):
    """The options of a decision as a set of choices, as jq's unique: in jq's order, each once. Two asks of one question
    with the same choices in another order are the same question; a value that is not an array is kept as it is."""
    if not isinstance(opts, list):
        return opts
    out = []
    for o in sorted(opts, key=functools.cmp_to_key(jcmp)):
        if not out or jcmp(out[-1], o) != 0:
            out.append(o)
    return out


def ledger_open(repo, path):
    """The open decisions of the ledger at path, {id, askedAt, question} each named for repo, the last line of each id,
    in jq's order of the ids; None when it does not read. A decision is not open when it was asked again: another id,
    asked after it with the same question and the same choices (the options in any order), has an answer on its last
    line. A picker answer that came back blank leaves its decision open, and the owner answers the question asked again
    under another id. An id asked before this one (an older answer, its --correct, or an answer to it given after a
    --reask) or with other choices, or one reopened since, closes nothing."""
    try:
        with open(path, encoding="utf-8") as f:
            items = values(f.read())
        ids = [g(x, "id") for x in items]
        asks = [g(x, "askedAt") for x in items]
        dones = [g(x, "answeredAt") for x in items]
        same = [[g(x, "question"), _choices(g(x, "options"))] for x in items]
    except (OSError, ValueError, JqError):
        return None
    order = sorted(range(len(items)), key=functools.cmp_to_key(lambda a, b: jcmp(ids[a], ids[b])))
    last = [i for n, i in enumerate(order) if n + 1 == len(order) or jcmp(ids[i], ids[order[n + 1]]) != 0]
    out = []
    for i in last:
        x = items[i]
        if dones[i] is None and not any(
                dones[j] is not None and isinstance(asks[j], str) and isinstance(asks[i], str) and asks[j] > asks[i]
                and jcmp(same[j], same[i]) == 0 for j in last if j != i):
            out.append({"id": f"{repo}-{interp(ids[i])}", "askedAt": g(x, "askedAt"), "question": f"{repo}: {interp(g(x, 'question'))}"})
    return out


def decisions():
    """The owner's open decisions of the Foreman's own projects: {id, askedAt, question} each, {read: <repo>} for a
    project whose ledger was read, and {unread: <repo>} for one whose ledger does not read. They are each project's,
    so they are read from the ledger of each of the Foreman's own records (common.mine; .claude/metrics/decisions.jsonl
    in its checkout, common.ledger), each named for its project, never from the Board's Needs panel, which shows the
    one ledger of the Board's checkout whichever Foreman reads it."""
    out = []
    for repo, main in common.mine(quiet=True) or []:
        m = common.ledger(repo, main)
        d = ledger_open(repo, m + "/.claude/metrics/decisions.jsonl") if m else None
        out += [{"unread": repo}] if d is None else d + [{"read": repo}]
    return out


def asked(decs):
    return [d for d in decs if "id" in d]


def wakes():
    return sorted(glob.glob(glob.escape(common.PENDING) + "/*.wake"))


def _read(f):
    with open(f, encoding="utf-8", errors="replace") as h:
        return h.read()


def _text(f):
    """The wake's text; "" when it does not read (a wake taken by the waiter since the folder was read)."""
    try:
        return _read(f)
    except OSError:
        return ""


def fresh():
    """--fresh, run by lib.sh pending_fresh before a stop relays the pending wakes. Each question line of a wake whose
    decision is no longer open in its project's ledger is taken out: the owner answered it while the wake waited for
    the turn to end (a picker left open over an hour). A wake with no line left is removed. A line of a project whose
    ledger was not read (it does not read, or the records do not) is kept. Prints the number of wakes removed whole."""
    if not any(QLINE in t for t in map(_text, wakes())):
        print(0)
        return 0
    decs = decisions()
    live = rules("null", asked(decs))
    if live is None:
        print(0)
        return 1
    live = {f"Alert: {x['line']}" for x in live}
    read = [d["read"] for d in decs if isinstance(d.get("read"), str)]
    n = 0
    for f in wakes():
        old = _text(f)
        if QLINE not in old:
            continue
        ls = old.removesuffix("\n").split("\n")
        t = "\n".join(s for s in ls if not s.startswith(QLINE) or s in live
                      or all(not s[len(QLINE):].startswith(f"{r}: ") for r in read)).rstrip("\n")
        try:
            if not t:
                if os.path.lexists(f):
                    os.unlink(f)
                n += 1
            elif t != old.rstrip("\n"):
                with open(f + ".tmp", "w", encoding="utf-8") as h:
                    h.write(t + "\n")
                os.replace(f + ".tmp", f)
        except OSError:
            continue
    print(n)
    return 0


def board_data():
    """(limit, steps) of the Board's data file the host file names (foreman.board): data.js is {updatedAt, panels},
    with no alerts of its own, so the Board's rules run here over the 7-day limit of its Health panel (the account's,
    the same for every Foreman) and its Metrics steps. The object alone is read: what is before its first { (window.DASH
    =) and after its last } (;) is not JSON. limit: the JSON texts of the limit objects ([] when it does not read),
    steps the steps arrays."""
    try:
        p = g(common._hostjson(), "foreman", "board")
    except (OSError, ValueError, JqError):
        return [], []
    if not isinstance(p, str):
        return [], []
    p = os.environ.get("HOME", "") + "/" + p[2:] if p.startswith("~/") else p
    try:
        with open(p, encoding="utf-8", errors="replace") as f:
            d = f.read()
    except OSError:
        return [], []
    i = d.find("{")
    d = d[i:] if i >= 0 else ""
    d = d[:d.rfind("}") + 1]
    try:
        vs = values(d)
    except ValueError:
        return [], []
    out = []
    for path, kind in ((("panels", "health", "data", "limit"), dict), (("panels", "metrics", "data", "steps"), list)):
        try:
            out.append([x for x in (g(v, *path) for v in vs) if isinstance(x, kind)])
        except JqError:
            out.append([])
    return [enc(x) for x in out[0]], out[1]


def poll(seen):
    """One poll: True when a wake was put in pending."""
    try:
        st = _read(seen)
    except OSError:
        return False
    s = st.split("\n")
    lims, steps = board_data()
    # With no Board named, none that reads, or a limit its rules cannot read, the limit is unknown: its alerts seen
    # stay seen (every key but a question's), so a Board that reads again does not wake one still active.
    board = rules("\n".join(lims), [], steps) if lims else None
    if board is None:
        board = [{"key": k} for k in st.removesuffix("\n").split("\n") if st and not k.startswith("question-")]
    # The owner's open decisions. A ledger that does not read is passed over here (the live summary names it), and its
    # project's questions seen stay seen (question-<repo>-*), so a ledger that reads again does not wake one already
    # reported. They run apart from the limit, so no Board holds them up.
    decs = decisions()
    kept = [{"key": k} for d in decs if isinstance(d.get("unread"), str) for k in s if k.startswith(f"question-{d['unread']}-")]
    al = rules("null", asked(decs))
    if al is None:
        return False
    al = board + kept + al
    new = [x for x in al if x["key"] not in s]
    if new and not common.pending_put("".join(f"Alert: {interp(x.get('line'))}\n" for x in new)):
        return False
    # Only the alerts active now stay seen: one that clears and comes back wakes again.
    try:
        with open(seen + ".tmp", "w", encoding="utf-8") as f:
            f.write("".join(k + "\n" for k in sorted({x["key"] for x in al})))
        os.replace(seen + ".tmp", seen)
    except OSError:
        return False
    return bool(new)


def main(argv):
    common.init()
    seen = common.FD + "/alerts-seen.txt"
    try:
        os.makedirs(common.FD, exist_ok=True)
        open(seen, "a").close()
    except OSError:
        return 1
    if argv[:1] == ["--fresh"]:
        return fresh()
    while True:
        if poll(seen):
            return 0
        if argv[:1] == ["--once"]:
            return 1
        time.sleep(POLL_S)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

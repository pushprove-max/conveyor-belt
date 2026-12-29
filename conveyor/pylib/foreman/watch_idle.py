# SPDX-License-Identifier: Apache-2.0
"""watch-idle.sh [--once] -- keeps the Foreman session's 1-hour prompt cache warm while it is idle, run by waiter.sh.
Past an hour with no turn the next turn writes the whole cache again; a turn every 50 minutes reads it instead.
The last activity is the newest line timestamp in the Foreman's own transcript (the file time when no line in its
last 500 carries one: Claude Code adds lines with no timestamp, such as cost-state or mode, long after a turn, and
those are not activity), <marked session id>.jsonl in its project folder (Claude Code's, under CLAUDE_CONFIG_DIR,
else ~/.claude: the checkout's path, every other character a dash, cut past 200 characters to those and a dash and a
hash, as foreman.sh launch reads it); another session's transcript in that folder is not the Foreman's activity.
Once a minute, when that is 50 minutes old, it checks cached subscription usage before putting a wake in pending.
At most 10 pings in a row, then
none until real activity: keepalive.txt holds "<count> <epoch of the last ping>", and the count goes back to 0
once the last activity is more than 5 minutes after the last ping (the ping's own turn ends within seconds), or a
user line at or after the last ping is not the ping's (the owner used the Foreman within those 5 minutes).
Before the next ping it reads the usage of the last assistant line at or after the last ping in the transcript: the
ping's own turn. A turn that wrote the cache and read none of it (the cache was gone, a 5-minute cache, another
model) stops the pings until real activity, as the 10th ping does, with a line in keepalive.log. A turn whose usage
cannot be read changes nothing.
For tests: CONVEYOR_FOREMAN_NOW (the clock), --once."""
import glob
import json
import os
import re
import sys
import time
from types import SimpleNamespace

from ..cardruns import epoch, isnum
from ..control import routes
from ..rowsview import truth
from ..snapshot import healthin
from ..snapshot.facts import jsonlines
from . import common

IDLE_S, REAL_S, MAX_PINGS, TAIL, POLL_S = 3000, 300, 10, 500, 60
KEEPALIVE_MAX_PCT = 90
# The ping's text, and PING_RE, which finds it as a whole line of a user line's text (each number any digits; a wake
# can hold other wakes' lines too, relayed_ping()): a line that quotes it, or part of it, in other words of its own, or
# that pastes it whole under words of its own or with the relayed wakes' lines in another order, is the owner's.
PING = "Keepalive: idle {idle} min, refreshing the 1-hour cache (ping {count} of {max}). Nothing to do: reply Idle.\n"
PING_RE = re.compile("^" + re.sub(r"\\\{\w+\\\}", r"[0-9]+", re.escape(PING.rstrip("\n"))) + "$", re.MULTILINE)


def tail(path, n=TAIL):
    """The last n lines of the file (`tail -n`: a last line with no newline is one), each decoded as jq -R reads it;
    [] when the file does not read."""
    try:
        with open(path, "rb") as f:
            f.seek(0, os.SEEK_END)
            end = pos = f.tell()
            buf = b""
            while pos > 0 and buf.count(b"\n") <= n:
                step = min(65536, pos)
                pos -= step
                f.seek(pos)
                buf = f.read(step) + buf
    except OSError:
        return []
    if end == 0:
        return []
    lines = buf.split(b"\n")
    if lines[-1] == b"":
        lines.pop()
    return [x.decode("utf-8", "replace") for x in lines[-n:]]


def objects(path):
    """The JSON objects among the last TAIL lines of the transcript, in order (`fromjson? | objects`)."""
    out = []
    for line in tail(path):
        try:
            v = json.loads(line)
        except ValueError:
            continue
        if isinstance(v, dict):
            out.append(v)
    return out


def stamp(v, none=None):
    """A line's timestamp in epoch seconds, its fraction of a second dropped; none when it has none that reads."""
    t = v.get("timestamp")
    if not isinstance(t, str):
        return none
    e = epoch(re.sub(r"\.[0-9]+", "", t, count=1))
    return none if e is None else e


def _jqnum(v):
    """A number as jq prints it in a string: an integer value with no fraction."""
    return str(int(v)) if isinstance(v, float) and v.is_integer() and abs(v) < 1e17 else str(v)


def turn_usage(path, at):
    """(written, read, input) of the cache usage of the last assistant line at or after epoch at in the transcript,
    each as jq prints it; None when there is none or its usage cannot be read."""
    us = [v["message"].get("usage") for v in objects(path)
          if v.get("type") == "assistant" and isinstance(v.get("message"), dict) and stamp(v, -1) >= at]
    u = us[-1] if us else None
    if not isinstance(u, dict) or not isnum(u.get("cache_creation_input_tokens")) or not isnum(u.get("cache_read_input_tokens")):
        return None
    i = u.get("input_tokens")
    return (_jqnum(u["cache_creation_input_tokens"]), _jqnum(u["cache_read_input_tokens"]),
            _jqnum(i) if i is not None and i is not False else "0")


def owner_since(path, at):
    """True when a user line at or after epoch at in the last TAIL lines of the transcript starts a turn the ping did
    not (the owner's): not meta, not a tool result, and not the ping as the waiter relayed it (relayed_ping()). A line
    jq stops on (a message that is no object) before such a line makes it False, as the bash watcher's jq ended there.
    Bug: an owner turn soon after a ping, with a reply that wrote the cache and read none (a model switch), was read as
    the ping's reply and stopped the pings."""
    for v in objects(path):
        if v.get("type") != "user" or truth(v.get("isMeta")) or stamp(v, -1) < at:
            continue
        m = v.get("message")
        if m is not None and not isinstance(m, dict):
            return False
        c = m.get("content") if m else None
        if isinstance(c, list):
            c = None if any(isinstance(x, dict) and x.get("type") == "tool_result" for x in c) \
                else "\n".join(x["text"] for x in c if isinstance(x, dict) and isinstance(x.get("text"), str))
        if isinstance(c, str) and not relayed_ping(c):
            return True
    return False


def relayed_ping(c):
    """Whether a user line's text c is a ping the waiter relayed: a line of it is a whole ping (PING_RE), and its lines
    are all pings, or are the lines of the wakes relayed last (last-wake.txt, the text the waiter wrote to the hook's
    stderr) in the same order, blank lines left out. Bugs: an owner line that pasted the whole ping on its own line
    under words of its own was read as the ping; so was one that pasted the lines of the relayed wakes in another
    order, as any line of them was taken in any order."""
    lines = [x for x in c.split("\n") if x.strip()]
    if not any(PING_RE.fullmatch(x) for x in lines):
        return False
    wake = [x for x in common._read(common.FD + "/last-wake.txt").split("\n") if x.strip()]
    return lines == wake or all(PING_RE.fullmatch(x) for x in lines)


def last_turn(path):
    """The epoch of the newest line timestamp in the last TAIL lines of the transcript; None when none has one."""
    ts = [t for t in (stamp(v) for v in objects(path)) if t is not None]
    return max(ts) if ts else None


def config_dir():
    return os.environ.get("CLAUDE_CONFIG_DIR") or os.path.join(common._home(), ".claude")


def transcripts(sid):
    """The paths of the marked session's transcript: <projects>/<the checkout's folder name>/<sid>.jsonl, the name a
    glob when the checkout's path is over 200 characters (Claude Code adds a dash and a hash), each match in order."""
    projects = config_dir() + "/projects"
    enc = re.sub(r"[^A-Za-z0-9]", "-", os.environ.get("CLAUDE_PROJECT_DIR") or pwd())
    if len(enc) <= 200:
        return [f"{projects}/{enc}/{sid}.jsonl"]
    return sorted(glob.glob(f"{glob.escape(projects)}/{enc[:200]}-*/{glob.escape(sid + '.jsonl')}"))


def pwd():
    """bash's $PWD: the PWD it was given when that names the folder it runs in, else that folder's own path."""
    p = os.environ.get("PWD", "")
    try:
        if p.startswith("/") and os.path.samefile(p, "."):
            return p
    except OSError:
        pass
    return os.getcwd()


def latest(sid):
    """(last, file): the newest last activity of the session's transcripts (last_turn, else the file time) and its
    transcript; (0, "") when none reads."""
    last, file = 0, ""
    for f in transcripts(sid):
        t = last_turn(f)
        if t is None or t < 0:
            try:
                t = int(os.stat(f).st_mtime)
            except OSError:
                continue
        if t > last:
            last, file = t, f
    return last, file


def pings(state):
    """(count, at) of keepalive.txt, "<count> <epoch of the last ping>"; (0, 0) when it does not read as that."""
    try:
        with open(state, encoding="utf-8", errors="replace") as f:
            w = f.readline().split(None, 1)
    except OSError:
        return 0, 0
    ok = len(w) == 2 and all(x.isascii() and x.isdigit() for x in (w[0], w[1].strip()))
    return (int(w[0]), int(w[1].strip())) if ok else (0, 0)


def cold(file, count, at):
    """True, with a line in keepalive.log, when the ping's own turn (the last assistant line since it) wrote the cache
    and read none of it: the pings stop until real activity, as at the 10th."""
    u = turn_usage(file, at)
    if u is None or not (u[0].isascii() and u[0].isdigit() and u[1] == "0" and int(u[0]) > 0):
        return False
    try:
        with open(common.FD + "/keepalive.log", "a", encoding="utf-8") as f:
            f.write(f"{time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime())} stopped the pings until real activity: the "
                    f"last turn since ping {count} wrote {int(u[0])} tokens to the cache and read none (input {u[2]})\n")
    except OSError:
        pass
    return True


def dashboard():
    return healthin.dashboard(SimpleNamespace(code=common.CODE))


def cached_usage(host):
    folder = os.path.realpath(config_dir())
    root = os.environ.get("XDG_CACHE_HOME") or common._home() + "/.cache"
    _, kept = dashboard().account_cache(root + "/conveyor/accounts", folder)
    body = kept.get("body")
    if any(isnum(common._field(common._field(body, key), "utilization")) for key in ("seven_day", "five_hour")):
        return body, kept.get("bodyAt", kept.get("at"))

    aliases = []
    accounts = common._field(host, "accounts")
    for account in accounts if isinstance(accounts, list) else []:
        name = common._field(account, "name")
        if isinstance(name, str) and name:
            path = routes.folder(common.HOSTF, name, common._home())
            if path and "\0" not in path and os.path.realpath(path) == folder:
                aliases.append(name)
    if os.path.realpath(os.path.join(common._home(), ".claude")) == folder:
        aliases.append(None)  # The guard omits account for the default login.
    if aliases:
        for row in reversed(jsonlines(os.path.join(os.path.dirname(common.FD), "limit.jsonl"))):
            if isinstance(row, dict) and row.get("account") in aliases and isnum(row.get("pct")):
                return {
                    "seven_day": {"utilization": row["pct"], "resets_at": row.get("resetsAt")},
                    "five_hour": {"utilization": row.get("fiveHourPct"), "resets_at": row.get("fiveHourResetsAt")},
                }, epoch(row.get("time"))
    return {}, None


def recent_usage(at, now):
    return isnum(at) and 0 <= now - at <= 1800


def window_current(key, reset, at, now):
    if reset is None:
        return key == "seven_day" and recent_usage(at, now)
    try:
        end = dashboard().epoch(reset) if isinstance(reset, str) else None
    except (OverflowError, OSError):
        return False
    return end is not None and end > now


def quota_pause(now, last):
    if os.environ.get("ANTHROPIC_BASE_URL") or os.environ.get("ANTHROPIC_API_KEY"):
        return False
    try:
        host = common._hostjson()
    except (OSError, ValueError):
        host = {}
    ceiling = common._field(common._field(host, "foreman"), "keepaliveMaxPct")
    if type(ceiling) is not int or not 0 <= ceiling <= 100:
        ceiling = KEEPALIVE_MAX_PCT
    if not ceiling:
        return False
    body, at = cached_usage(host)
    for key in ("seven_day", "five_hour"):
        window = body.get(key)
        pct = common._field(window, "utilization")
        if not (isnum(pct) and pct >= ceiling and window_current(key, window.get("resets_at"), at, now)):
            continue
        log = common.FD + "/keepalive.log"
        marker = f" paused pings since activity {last}: "
        if not any(marker in line for line in tail(log, 1)):
            try:
                with open(log, "a", encoding="utf-8") as f:
                    when = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(now))
                    f.write(f"{when}{marker}{key} {_jqnum(pct)}%, ceiling {ceiling}%\n")
            except OSError:
                pass
        return True
    return False


def poll():
    """One poll: True when a ping was put in pending."""
    state = common.FD + "/keepalive.txt"
    try:
        now = int(os.environ.get("CONVEYOR_FOREMAN_NOW") or time.time())
    except ValueError:
        return False
    sid = common.marked()
    last, file = latest(sid) if sid else (0, "")
    if last <= 0 or now - last < IDLE_S:
        return False
    count, at = pings(state)
    if count > 0 and (last - at > REAL_S or owner_since(file, at)):
        count = 0
    if count >= MAX_PINGS:
        return False
    if count > 0 and cold(file, count, at):
        _write(state, f"{MAX_PINGS} {at}\n")
        return False
    if quota_pause(now, last):
        return False
    count += 1
    if not common.pending_put(PING.format(idle=(now - last) // 60, count=count, max=MAX_PINGS)):
        return False
    return _write(state, f"{count} {now}\n")


def _write(path, text):
    try:
        with open(path, "w", encoding="utf-8") as f:
            f.write(text)
    except OSError:
        return False
    return True


def main(argv):
    common.init()
    while True:
        if poll():
            return 0
        if argv[:1] == ["--once"]:
            return 1
        time.sleep(POLL_S)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

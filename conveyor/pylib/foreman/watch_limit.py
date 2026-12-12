# SPDX-License-Identifier: Apache-2.0
"""watch-limit.sh [--once] [<threshold %>=90] -- the Foreman's usage-limit watcher, run by waiter.sh. Every 5 minutes
it reads Claude's own 7-day usage (dashboard_limit.py fetch, the Board's source; never a model call) and, once the
usage is at or over the threshold, puts one wake in pending and exits: once per limit window. The seen keys
(limit-<threshold>-<resets at>, or limit-<threshold>-unknown-<UTC date> for a reading with no reset time, so such
a reading wakes at most once a day) are in limit-seen.txt, so a restart never repeats a wake.
For tests: CONVEYOR_FOREMAN_LIMIT_CMD (run in place of the read; prints its JSON), CONVEYOR_FOREMAN_NOW (the clock),
--once (one poll)."""
import os
import re
import subprocess
import sys
import time

from ..cardruns import epoch, isnum
from ..rowsview import JqError, g, truth
from ..snapshot.acts import values
from . import common

POLL_S = 300


def read_limit():
    """The reading's text: CONVEYOR_FOREMAN_LIMIT_CMD's output, else dashboard_limit.py fetch of the account in use (no
    folder), its 429 deadline kept and honoured in the machine's one folder the Board and the engine's guard use too:
    a poll every 5 minutes that ignored it kept the account refused for days. Its stderr is dropped."""
    cmd = os.environ.get("CONVEYOR_FOREMAN_LIMIT_CMD")
    if cmd:
        r = subprocess.run(["bash", "-c", cmd], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, check=False)
        return r.stdout.decode("utf-8", "replace")
    cache = os.environ.get("XDG_CACHE_HOME") or os.environ.get("HOME", "") + "/.cache"
    _, out = common._limited(["python3", os.path.join(os.path.dirname(common.CODE), ".claude/scripts/dashboard_limit.py"),
                              "fetch", "", cache + "/conveyor/accounts"], 30)
    return out


def reading(text):
    """(used, reset, hour) of the reading's first 7-day utilization that is a number: reset its resets_at (or
    "unknown"), hour the reset time rounded to the hour, in hours since the epoch (or "unknown"). The reset time comes
    back with a jitter of a second or so (05:59:59.7, then 06:00:00.4), so the key holds it rounded to the hour: one
    wake a window, not one a poll. None when there is none, or when a value does not read as the bash watcher's jq
    read it (any value of the text, as jq stops on it)."""
    out = []
    try:
        for v in values(text):
            sd = g(v, "seven_day")
            if not isnum(g(sd, "utilization")):
                continue
            r = sd.get("resets_at")
            if not truth(r):
                out.append((sd["utilization"], "unknown", "unknown"))
                continue
            if not isinstance(r, str):
                return None
            t = re.sub(r"\+00:00$", "Z", re.sub(r"\.[0-9]+", "", r, count=1), count=1)
            e = epoch(t)
            if e is None:
                return None
            out.append((sd["utilization"], r, str((e + 1800) // 3600)))
    except (ValueError, JqError):
        return None
    return out[0] if out else None


def poll(t, seen):
    """One poll at the threshold t (its digits, as given): True when a wake was put in pending."""
    r = reading(read_limit())
    if waiter := os.environ.get("CONVEYOR_FOREMAN_WAITER"):
        state = "unavailable" if r is None else "available"
        with open(common.FD + "/waiter.log", "a", encoding="utf-8") as log:
            log.write(f"{time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime())} {waiter} Claude limit {state}\n")
    if r is None:
        return False
    used, reset, hour = r
    if not used >= int(t):
        return False
    key = f"limit-{t}-{hour}"
    if reset == "unknown":
        try:
            now = int(os.environ.get("CONVEYOR_FOREMAN_NOW") or time.time())
        except ValueError:
            return False
        key += "-" + time.strftime("%Y-%m-%d", time.gmtime(now))
    try:
        with open(seen, encoding="utf-8", errors="surrogateescape") as f:
            if key in f.read().split("\n"):
                return False
    except OSError:
        pass  # as `! grep -qxF` of a file that does not read: not seen
    if not common.pending_put(f"Claude 7-day usage limit at {used:.0f}% (threshold {t}%; resets {reset})\n"):
        return False
    try:
        with open(seen, "a", encoding="utf-8") as f:
            f.write(key + "\n")
    except OSError:
        return False
    return True


def main(argv):
    common.init()
    once = argv[:1] == ["--once"]
    argv = argv[1:] if once else argv
    t = argv[0] if argv and argv[0] else "90"
    if not re.fullmatch(r"[0-9]+", t):
        print("usage: watch-limit.sh [--once] [<threshold %>]", file=sys.stderr)
        return 2
    seen = common.FD + "/limit-seen.txt"
    try:
        os.makedirs(common.FD, exist_ok=True)
        open(seen, "a").close()
    except OSError:
        return 1
    while True:
        if poll(t, seen):
            return 0
        if once:
            return 1
        time.sleep(POLL_S)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

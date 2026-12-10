# SPDX-License-Identifier: Apache-2.0
"""What loop.json says now, for the lag and loop lines of `conveyor.sh watch` (watch.py) as their loopNow:
{loop, building, waitingCount}. loop: whether the loop's process runs (watch.py's Stream.loop, as its last look found
it); building and waitingCount: loop.json's building and waiting counts while it runs, as recordsnow
(commands/snapshot.sh) reads them, else null. A snapshot build past its limit leaves the reader the kept snapshot,
whose counts are as old as it is: the reader (.claude/scripts/dashboard_stream.py) lays loopNow over them until the
next snapshot, so a card that ends or starts while the next build runs shows at once."""
import json
import os

# UNREAD: no read of loop.json was given: loop_now reads it.
UNREAD = object()


def read_loop(state):
    """loop.json of the state folder <state>, parsed: {} when there is none, None when it cannot be read."""
    try:
        with open(os.path.join(state, 'loop.json')) as f:
            return json.load(f)
    except FileNotFoundError:
        return {}
    except (OSError, ValueError):
        return None


def loop_now(state, runs, said=UNREAD):
    """loopNow for the state folder <state> and whether the loop runs (<runs>); None when either cannot be read.
    said: loop.json as the caller just read it (read_loop), so one look reads it once; UNREAD reads it here."""
    if runs is None:
        return None
    if not runs:
        said = {}
    elif said is UNREAD:
        said = read_loop(state)
    if said is None:
        return None
    said = said if isinstance(said, dict) else {}

    def count(k):
        n = said.get(k)
        return n if isinstance(n, int) and not isinstance(n, bool) and n >= 0 else None
    return {'loop': runs, 'building': count('building'), 'waitingCount': count('waiting')}


class LoopLines:
    """The loopNow of the last loop or lag line the stream sent, so a loop line goes only on a change. loop.json is
    read at each look while the loop runs (never by its mtime: two writes of one size in one tick of the file clock
    would look the same). The caller holds the stream's emit lock: a lag line and a loop line never cross."""

    def __init__(self, state):
        self.state, self.sent = state, None

    def lag(self, runs):
        """A lag line's fields: {loopNow} as it is now, {} when it cannot be read."""
        self.sent = loop_now(self.state, runs)
        return {} if self.sent is None else {'loopNow': self.sent}

    def changed(self, runs, said=UNREAD):
        """loopNow when it changed since the last loop or lag line, else None (also when it cannot be read); said as
        loop_now takes it."""
        now = loop_now(self.state, runs, said)
        if now is None or now == self.sent:
            return None
        self.sent = now
        return now

#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""dashboard_stream.py <dashboard folder> <main checkout> -- the dashboard's live Conveyor feed.

dashboard.sh --loop runs it beside the page server. For every record conveyor/host.json names it keeps one
`conveyor.sh watch` running (conveyor/pylib/watch.py says what each line holds): over ssh to the build machine (at host.json's
`ssh` target), or here on one machine (config()). It writes <dashboard folder>/stream.json, the same
object dashboard.sh's conveyor() gives ({host, local, reachable, error, records}), with ssh (the ssh target its
snapshots come from, null on one machine: /units takes the feed's test map only from its own machine), each record with main (its main
checkout, as the host file names it: /units finds its own record's test map by it), readAt (when its
snapshot began, by this machine's clock: the snapshotAt the host wrote in it, less the most the host's clock can be ahead
(clock_ahead(), the least of the clock lines each ssh stream starts with), else this machine's clock less the line's took; data.js is dated when it is built, which can be after a change the snapshot
did not read yet), clocked (true when a clock line had moved that readAt: /units believes an ssh feed's readAt only
then, as an older Board's, or one read before any clock line, is the host's date), snap.snapshotEvery (the last snapshot or same line's every: when its next refresh comes), while it
is rebuilding snap.health.loop and snap.recordsNow's building and waitingCount as its host's last lag or loop line's
loopNow says (what loop.json says now: the kept snapshot's own are as old as it is) and retried (the blocked cards its host's last retried line names: {card, issue, at, held}), plus `stream`: {live (every record's stream is up and its host's last snapshot worked, or timed out with a kept one: rebuilding), heardAt (the oldest of
the times each record's host was last heard from), since (when the stream went down; null while live), error (why it
is down), rebuilding ([{repo, lag, keptAt}]: each live record whose host's last snapshot line was a rebuild that timed out (a lag line; a same line never is), with
lag the seconds its kept snapshot is behind, counted to when this file was written, and keptAt when that snapshot was
made, by this clock, which names the kept snapshot whose lag the Board's Health counts on between two writes)}. It writes stream.json only
after a line that changed something (a content line) or a stream that went down, and defers replacing it on a
figures-only live line until the next publication or urgent change: a beat, clock line or deferred figures-only line
leaves it as it is. After every line, and every TICK seconds, it replaces <dashboard folder>/stream-alive.json (ALIVE: {heardAt,
host}, under ALIVE_MAX bytes), units-feed.json (below) and idle.json (IDLE: {idle, since}, idle_doc: idle after
IDLE_AFTER s of a live stream with no content line, cleared by the next one; dashboard.sh's cycle runs every 600 s
while it is set); dashboard.sh's heartbeat copies the alive file into alive.js, and the page counts the stream's age
from that. After a line that changed something it
has `dashboard.sh --publish` build data.js again from that and the slower parts the last cycle read, so a card's step
reaches the page without waiting for the cycle, and the slow reads (the usage limit, GitHub, cost history) never
hold it up. A build starts at most every GAP seconds: the changes in that time go into the next one, none is lost. A
live line that changes only a running card's figures (figures_only) is built SLOW seconds after the last build (this
feed's or the cycle's) at the soonest, as such a line comes every second while a step runs; any other change in that wait builds after GAP. A
line that changes nothing (a beat) builds nothing, however long the belt stays quiet. A record's live line is laid
over its last snapshot's belt.

A stream that ends, or says nothing for DEAD seconds (the host beats every 10 s), is closed and opened again after
1 s, then 2, 4 ... up to 30 s between tries; each new stream begins with a whole snapshot. While a record's stream is
down its last snapshot stays, marked stale (live false, with heardAt), and records is null only until every record
has sent one. stream-alive.json is written at least every TICK seconds while this runs, so its age says whether it
does (dashboard_panels.sh stream_conv). /units reads units-feed.json: stream.json as it would be now, each snapshot
cut to what /units draws, written as often as the alive file, as /units takes its age for the feed's.
Test seams: CONVEYOR_STREAM_DEAD, CONVEYOR_STREAM_TICK and CONVEYOR_STREAM_BACKOFF (the first wait, s).
"""
import calendar
import datetime
import glob
import importlib.util
import json
import os
import select
import shlex
import shutil
import signal
import subprocess
import sys
import threading
import time

HERE = os.path.dirname(os.path.abspath(__file__))


def _load_hostcache():
    spec = importlib.util.spec_from_file_location('dashboard_hostcache', os.path.join(HERE, 'dashboard_hostcache.py'))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


HOSTCACHE = _load_hostcache()
DEAD = float(os.environ.get('CONVEYOR_STREAM_DEAD') or 30)
TICK = float(os.environ.get('CONVEYOR_STREAM_TICK') or 10)
BACKOFF = float(os.environ.get('CONVEYOR_STREAM_BACKOFF') or 1)
BACKOFF_MAX = 30.0
GAP = 2.0    # s from the start of one build of data.js to the start of the next, at least
SLOW = 15.0  # the same, when the only changes since the last build are a running card's figures (figures_only)
ALIVE = 'stream-alive.json'  # the feed's heartbeat, beside stream.json: {heardAt, host}
ALIVE_MAX = 200  # bytes the alive file stays under: a host name that would make it longer is cut
IDLE = 'idle.json'  # the idle flag, beside the alive file: {idle, since} (idle_doc); dashboard.sh's cycle slows by it
IDLE_AFTER = 300.0  # s with no content line, on a live stream, after which the feed says idle
BUF_MAX = 64 << 20  # max bytes buffered for one stream line before it is dropped until the next newline
PUBLISH_TIMEOUT = 120  # s before a hung `dashboard.sh --publish` process group is terminated
PUBLISH_TERM_GRACE = 5  # s to wait after SIGTERM before escalating to SIGKILL
OPEN = set()  # open ssh subprocesses: each in its own group, ended with this process
OPEN_PUBLISH = {}  # open --publish subprocess -> dashboard dir: killed and temp-cleaned with this process


def _clean_publish_tmp(out, pid):
    base = glob.escape(out)
    for pattern in (f'.run.{pid}.*', f'.data.js.{pid}.*'):
        for path in glob.glob(os.path.join(base, pattern)):
            try:
                if os.path.isdir(path) and not os.path.islink(path):
                    shutil.rmtree(path)
                else:
                    os.remove(path)
            except OSError:
                pass


def end(*_):
    for p in list(OPEN):
        try:
            os.killpg(p.pid, signal.SIGKILL)
        except OSError:
            pass
    for p, out in list(OPEN_PUBLISH.items()):
        try:
            os.killpg(p.pid, signal.SIGKILL)
        except OSError:
            pass
        _clean_publish_tmp(out, p.pid)
    os._exit(0)


def iso(t):
    return None if t is None else datetime.datetime.fromtimestamp(t, datetime.timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')


AT = '%Y-%m-%dT%H:%M:%SZ'  # the form of a snapshot's snapshotAt, which at_of() reads


def at_of(at):
    """A snapshotAt date (AT) as seconds after 1970, else None (not a date of that form)."""
    try:
        return calendar.timegm(datetime.datetime.strptime(at, AT).timetuple())
    except (TypeError, ValueError):
        return None


def began(at, now, took, ahead=None):
    """When the snapshot began, by this machine's clock: `at`, its own snapshotAt as at_of() reads it (the host's date of
    its build, so a line that came late through ssh is not dated after what it began before) less `ahead`, the most the
    host's clock can be ahead of this one (clock_ahead(); None on one machine or with no clock line: not moved), else
    `now` less `took`: the line's age, or when it came for a line that names none. A snapshotAt that is not a date (at
    None), or is after `now` once
    moved, is not believed. So, however far the host's clock is off, a snapshot begun before a control's answer
    (X-Answered-At, this clock) is dated before it, and any snapshot is dated early by no more than the time the
    feed's answer of its best clock reading took to reach the host, and 2 s (not the time ssh took to start): 1 s as
    the host's clock line is whole seconds (clock_ahead()), and 1 s as snapshotAt is. The time the answer took is at
    most CLOCK_TRIP s unless none of the CLOCK_TRIES readings came back within it (Feed.answer())."""
    if at is None:
        return now - took
    if ahead is not None:
        at -= ahead
    return at if at <= now else now - took


# The first lines of each ssh stream, before `conveyor.sh watch`: a hello line once ssh has started, then, after each
# of the feed's answers (Feed.answer(): one line on the stream's stdin), the host's clock, for clock_ahead(), until the
# feed ends stdin. The clock is read after an answer, so the time ssh takes to start does not widen clock_ahead().
CLOCK = 'printf \'{"type":"hello"}\\n\'; while read -r _; do printf \'{"type":"clock","at":%s}\\n\' "$(date +%s)"; done; '
# The time the answer took to reach the host widens clock_ahead() too, and no more than the reading's round trip (from
# the answer to its clock line here). The feed asks for the clock again while that round trip is over CLOCK_TRIP s, up
# to CLOCK_TRIES answers a stream, and keeps the least clock_ahead() of them.
CLOCK_TRIP = 0.5
CLOCK_TRIES = 5


def clock_ahead(ev, asked):
    """The most the host's clock can be ahead of this one (below 0: behind), from one clock line of the stream (CLOCK):
    the host's `date +%s`, whole seconds, so up to 1 s before its clock, read after the feed's answer at `asked` (this
    clock). None with no `asked`, or for an `at` that is not a whole number of seconds after 1970 (a bool is not one)."""
    at = ev.get('at')
    if asked is None or not isinstance(at, int) or isinstance(at, bool) or not 0 < at < 10 ** 11:
        return None
    return at + 1 - asked


def lag_of(ev):
    """A snapshot line's lag (watch.py: the seconds its host's kept snapshot is behind, sent when a rebuild timed out):
    a number of 0 or more (not Infinity or NaN), else None."""
    lag = ev.get('lag')
    return lag if isinstance(lag, (int, float)) and not isinstance(lag, bool) and 0 <= lag < 1e12 else None


def failed_of(ev):
    """A lag line's snapshotFailed (watch.py: the timeout its host recorded when it killed the rebuild): {since, error}
    as snapfailed writes it, with since a snapshotAt date or null and error a line of text under 300 characters. None
    for a line with none; False for any other shape, which is refused."""
    sf = ev.get('snapshotFailed')
    if sf is None and 'snapshotFailed' not in ev:
        return None
    if not isinstance(sf, dict) or set(sf) != {'since', 'error'} or not isinstance(sf['error'], str) \
            or not 0 < len(sf['error']) < 300 or '\n' in sf['error'] or (sf['since'] is not None and at_of(sf['since']) is None):
        return False
    return {'since': sf['since'], 'error': sf['error']}


def loop_now_of(ev):
    """A lag or loop line's loopNow (watch.py: what loop.json says now): {loop, building, waitingCount}, with loop true
    or false and each count a whole number from 0 to under a million or null. None for a line with none; False for any
    other shape, which is refused."""
    ln = ev.get('loopNow')
    if ln is None and 'loopNow' not in ev:
        return None
    if not isinstance(ln, dict) or set(ln) != {'loop', 'building', 'waitingCount'} or not isinstance(ln['loop'], bool) \
            or not all(n is None or (isinstance(n, int) and not isinstance(n, bool) and 0 <= n < 1000000) for n in (ln['building'], ln['waitingCount'])):
        return False
    return {'loop': ln['loop'], 'building': ln['building'], 'waitingCount': ln['waitingCount']}


def with_loop_now(snap, ln):
    """snap with loopNow ln laid over its counts: health's loop, building and waitingCount as ln says, and recordsNow's
    building and waitingCount (the counts a snapshot that is behind its records carries, commands/snapshot.sh) as ln's,
    its other parts kept. A count ln does not know (null: loop.json of a loop that has just started) is null in health
    too, so /units does not fall back to the kept snapshot's, which are as old as it is."""
    health = snap.get('health') if isinstance(snap.get('health'), dict) else {}
    rn = snap.get('recordsNow') if isinstance(snap.get('recordsNow'), dict) else {}
    counts = {'building': ln['building'], 'waitingCount': ln['waitingCount']}
    return dict(snap, health=dict(health, loop=ln['loop'], **counts), recordsNow=dict(rn, **counts))


def took_of(ev):
    """A snapshot or same line's took (watch.py): a number of seconds from 0 to under a day, else 0."""
    took = ev.get('took')
    return took if isinstance(took, (int, float)) and not isinstance(took, bool) and 0 <= took < 86400 else 0


def every_of(ev):
    """A snapshot or same line's every (watch.py: the seconds after this read's build began that the next refresh
    comes): a number of seconds over 0 and under a day, else None (a host whose watch does not send it, or an odd
    value): Health then shows the snapshot as old after a minute, as before."""
    every = ev.get('every')
    return every if isinstance(every, (int, float)) and not isinstance(every, bool) and 0 < every < 86400 else None


_CONFIG_CACHE = HOSTCACHE.StatCache(limit=64)


def _copy_config(pair):
    cfg = pair[0]
    return (cfg[0], cfg[1], list(cfg[2]), cfg[3], cfg[4]), pair[1]


def config(main):
    """(host, the steered record's main, [(repo, main)], ssh target or None, the checkout whose conveyor.sh runs), or
    (host or None, reason naming the field that is wrong) when it cannot be read: as hostfile.sh, the one reader of
    the host file, gives it for the checkout main. On one machine there is no target, and the Board's own copy of
    Conveyor runs here. Successful reads are cached by host file stat signatures."""
    def load():
        try:
            run = subprocess.run(['bash', os.path.join(HERE, 'hostfile.sh'), main], capture_output=True, text=True, timeout=30, check=False)
            got = json.loads(run.stdout)
        except (OSError, subprocess.SubprocessError, ValueError) as e:
            return False, (None, f'conveyor/host.json could not be read: {e}')
        if not isinstance(got, dict):
            return False, (None, 'conveyor/host.json could not be read')
        if run.returncode != 0 or got.get('error') is not None:
            return False, (got.get('host'), got.get('error') or 'conveyor/host.json could not be read')
        if not isinstance(got.get('records'), list):
            return False, (got.get('host'), 'conveyor/host.json could not be read')
        try:
            recs = tuple((r['repo'], r['main']) for r in got['records'])
            return True, ((got['host'], got['main'], recs, got['target'], got['engine']), None)
        except (KeyError, TypeError) as e:
            return False, (got.get('host'), f'conveyor/host.json could not be read: {e}')

    return _CONFIG_CACHE.get_or_load(lambda: HOSTCACHE.host_cache_key(main, HERE), lambda k: k[:3], load, _copy_config)


FIGURES = ('tokens', 'usd', 'usdKnown', 'notPriced', 'reading')   # a live card's figures: its counts, and whether its usage is read yet
LIVE_FIGURES = ('turns', 'lastOutputAt')  # the same, in its `live`: its reply count and the time of its last output


def figures_only(old, new):
    """True when the live cards new differ from old, the overlay they replace, only in their figures (FIGURES and
    LIVE_FIGURES): the same cards, each with the same step, action, files and atEnd. With no overlay before, the
    snapshot's belt is replaced: not figures only."""
    def rest(c):
        if not isinstance(c, dict):
            return c
        c = {k: v for k, v in c.items() if k not in FIGURES}
        if isinstance(c.get('live'), dict):
            c['live'] = {k: v for k, v in c['live'].items() if k not in LIVE_FIGURES}
        return c
    return isinstance(old, dict) and old.keys() == new.keys() and all(rest(old[k]) == rest(new[k]) for k in new)


# The parts of a record's snapshot that /units draws (hooks/sources.ts parseRecord). The rest (tests, testActions ...)
# is the Board's alone and grows with the Tests page's history. `declined` and `declinedRest` are cut to the judge's
# lines, by id, who and time; `open` to the two lists /units reads; `control` to its order, the pins that put the
# follow-up cards to build next in pick order, and its mode, which gives the pane's Actions tab Pause, Resume and Stop
# now. Of `fullTest` it keeps command and running for Push landed and Run full test suite. Only when runs is an array
# does it send runs as [] to signal that the engine writes suiteStarted (hooks/sources.ts suiteStarts).
# It cuts `release` to its tag, for
# Release without tests, and drafts, the release notes drafts that give it Release notes <version>; `recordsNow` to its building and waitingCount, the
# loop's counts now that /units gives while the snapshot is behind (the snapshot carries recordsNow then); `testMap` to the test map's
# state (conveyor/lib/testmap.sh mapstate()), which /units shows from the feed while its stream is live and has a
# record of the checkout (by its main), and asks the fetch for otherwise. `metrics` is cut to units_metrics, what the
# METRICS lines draw.
UNITS_PARTS = ('health', 'needsYou', 'belt', 'landed', 'landedCount', 'queue', 'cost', 'awaitingDeploy', 'suites', 'snapshotAt', 'testMap', 'testSkip', 'pushedCards', 'release')
TEST_MAP_PARTS = ('state', 'done', 'of', 'started', 'why', 'sources', 'tests', 'age')
# Each part units_snap cuts to the keys named here (testMap less its notMapped list, which grows with the project's tests).
UNITS_SUBPARTS = {
    'testMap': TEST_MAP_PARTS,
    'open': ('umbrellas', 'held'),
    'control': ('order', 'mode'),
    'fullTest': ('command', 'running'),
    'release': ('tag', 'drafts'),
}


def rate_window(w):
    """One window of metrics.rates (h24, d7, or its prev) less what the METRICS lines draw none of: costly. The same cut
    as win in hooks/units-fetch.sh."""
    if not isinstance(w, dict):
        return w
    out = {k: v for k, v in w.items() if k != 'costly'}
    if isinstance(out.get('prev'), dict):
        out['prev'] = rate_window(out['prev'])
    return out


def units_metrics(m):
    """metrics cut to rates.h24, rates.d7 (rate_window: rates less heat) and projection, the parts the METRICS lines draw."""
    out = {k: m[k] for k in ('rates', 'projection') if k in m}
    if isinstance(out.get('rates'), dict):
        out['rates'] = {k: rate_window(out['rates'][k]) for k in ('h24', 'd7') if k in out['rates']}
    else:
        out.pop('rates', None)
    return out


def units_snap(snap):
    if not isinstance(snap, dict):
        return snap
    out = {k: snap[k] for k in UNITS_PARTS if k in snap}
    for part, keys in UNITS_SUBPARTS.items():
        if isinstance(snap.get(part), dict):
            out[part] = {k: snap[part][k] for k in keys if k in snap[part]}
    if isinstance(out.get('fullTest'), dict) and isinstance(snap['fullTest'].get('runs'), list):
        out['fullTest']['runs'] = []
    if isinstance(snap.get('recordsNow'), dict):
        out['recordsNow'] = {k: snap['recordsNow'].get(k) for k in ('building', 'waitingCount')}
    if isinstance(snap.get('metrics'), dict):
        out['metrics'] = units_metrics(snap['metrics'])
    # pushedCards: /units counts the cards that wait in the open landing pull request by card and pr alone
    # (prCardsOf(), hooks/sources.ts): the rows of health.landingPr with no merged time, by its number or a card it
    # carried. Only those rows are kept, each cut to card and pr: a row also holds its whole landed line (about 35 KB),
    # and the list keeps every card of an open pull request and the pushes of others, which /units never draws, so a
    # project that merges at a release put megabytes of it in the feed and /units refused the feed as over its size cap.
    if isinstance(snap.get('pushedCards'), list):
        h = snap.get('health')
        lp = h.get('landingPr') if isinstance(h, dict) else None
        lp = lp if isinstance(lp, dict) and lp.get('merged') is None else {}
        n = lp.get('number')
        n = n if isinstance(n, int) and not isinstance(n, bool) else None
        carried = lp.get('carried') if isinstance(lp.get('carried'), list) else []
        out['pushedCards'] = [{'card': x.get('card'), 'pr': x.get('pr')} for x in snap['pushedCards']
                              if isinstance(x, dict) and ((n is not None and x.get('pr') == n) or x.get('card') in carried)]
    for k in ('declined', 'declinedRest'):
        if isinstance(snap.get(k), list):
            out[k] = [{f: x.get(f) for f in ('id', 'by', 'time')} for x in snap[k] if isinstance(x, dict) and x.get('by') == 'judge']
    return out


def units_doc(d):
    """d with each record's snapshot cut to the parts /units draws."""
    if not isinstance(d.get('records'), list):
        return d
    return dict(d, records=[dict(r, snap=units_snap(r.get('snap'))) if isinstance(r, dict) else r for r in d['records']])


def alive_doc(d):
    """The alive file of the feed document d: {heardAt: d's stream.heardAt, host: d's host}, each a string or null. A
    host name that would make the file ALIVE_MAX bytes or more is cut by half until it does not."""
    s = d.get('stream') if isinstance(d.get('stream'), dict) else {}
    heard = s.get('heardAt') if isinstance(s.get('heardAt'), str) else None
    host = d.get('host') if isinstance(d.get('host'), str) else None
    while host and len(json.dumps({'heardAt': heard, 'host': host}, separators=(',', ':')).encode()) >= ALIVE_MAX:
        host = host[:len(host) // 2]
    return {'heardAt': heard, 'host': host}


def idle_doc(d, content, now):
    """The idle flag of the feed document d: {idle, since}. idle is true once the stream is live (d's stream.live) and
    its last content line came at content, IDLE_AFTER s or more before now; since is when that began (content +
    IDLE_AFTER), or, while not idle, when the last content line came. A stream that is not live is never idle: no card
    change could end it."""
    s = d.get('stream') if isinstance(d.get('stream'), dict) else {}
    idle = s.get('live') is True and now - content >= IDLE_AFTER
    return {'idle': idle, 'since': iso(content + IDLE_AFTER if idle else content)}


def put(out, d, whole=True, idle=None):
    """<out>/stream.json replaced by d, whole: a reader never sees half of it; with whole false (a line that changed
    nothing, a tick, or a deferred figures-only live line) it is left as it is. Then <out>/units-feed.json: the same, each snapshot cut to what /units draws
    (units_doc), so it stays under the cap /units reads under as the history grows. Then <out>/stream-alive.json
    (alive_doc), the same way, and last <out>/idle.json (idle: idle_doc's), when given. True when all were written."""
    tmp = os.path.join(out, '.stream.json.%d' % threading.get_ident())
    docs = ([('stream.json', d)] if whole else []) + [('units-feed.json', units_doc(d)), (ALIVE, alive_doc(d))] + ([(IDLE, idle)] if idle else [])
    try:
        for name, doc in docs:
            with open(tmp, 'w') as f:
                json.dump(doc, f, separators=(',', ':'))
            os.chmod(tmp, 0o644)
            os.replace(tmp, os.path.join(out, name))
    except OSError as e:
        sys.stderr.write(f'dashboard_stream: could not write the feed: {e}\n')
        try:
            os.remove(tmp)  # not left: each process names its own, so leftovers add up
        except OSError:
            pass
        return False
    return True


def drain_lines(chunk, buf, drop, limit):
    """Splits chunk into complete lines using mutable partial-line buffer buf (capped at limit bytes).
    Returns (lines, drop): complete lines up to limit bytes and whether an oversized line is still being discarded."""
    lines, pos, view = [], 0, memoryview(chunk)
    while pos < len(chunk):
        nl = chunk.find(b'\n', pos)
        if drop:
            if nl < 0:
                return lines, True
            drop, pos = False, nl + 1
            continue
        if nl < 0:
            if len(buf) + len(chunk) - pos > limit:
                buf.clear()
                sys.stderr.write(f'dashboard_stream: dropped line over {limit} bytes\n')
                return lines, True
            buf.extend(view[pos:])
            return lines, False
        if len(buf) + (nl - pos) > limit:
            buf.clear()
            sys.stderr.write(f'dashboard_stream: dropped line over {limit} bytes\n')
        elif buf:
            buf.extend(view[pos:nl])
            lines.append(bytes(buf))
            buf.clear()
        else:
            lines.append(chunk[pos:nl])
        pos = nl + 1
    return lines, drop


class Feed:
    def __init__(self, out, dash, main, host, hmain, recs, target, engine=None):
        self.out, self.dash, self.main, self.host, self.hmain, self.target = out, dash, main, host, hmain, target
        self.engine = engine or hmain
        self.cfg = (host, hmain, recs, target, engine)
        self.lock = threading.Lock()
        self.recs = [{'repo': repo, 'main': m, 'snap': None, 'overlay': None, 'retried': [], 'repoUrl': None, 'lastPushAt': None, 'up': False,
                      'heardAt': None, 'downAt': time.time(), 'error': 'the stream has not opened yet', 'unreachable': False,
                      'snapAt': None, 'readAt': None, 'clocked': False, 'failed': None, 'failedAt': None, 'keptAt': None,
                      # what the host's loop.json said since the last snapshot line (take_lag, take_loop)
                      'loopNow': None,
                      # when the feed last answered this stream (CLOCK), how many answers and clock lines it had, the
                      # round trip of its last clock line, and the least clock_ahead() of those lines
                      'asked': None, 'asks': 0, 'clocks': 0, 'trip': None, 'ahead': None}
                     for repo, m in recs]
        self.wlock = threading.Lock()
        self.dirty = threading.Event()  # data.js is to be built again
        self.urgent = threading.Event()  # and a change since the last build is more than figures: after GAP, not SLOW
        self.built = time.monotonic() - GAP  # when the last build of data.js started (none yet: the first is not held)
        self.shown = None               # what of the stream the last publish showed: (live, error)
        self.gone = False               # the host file changed: stream.json is no longer this feed's
        self.owed = False               # the last write of stream.json failed (put()): write() tries it again
        self.stream_pending = False     # a figures-only live change waits to be flushed to stream.json before publish
        self.content = time.time()      # when the last content line came (the feed's start before the first): idle_doc

    # ---- one record's stream ----
    def follow(self, rec):
        wait = BACKOFF
        while True:
            cmd = 'CONVEYOR_MAIN=%s exec bash %s watch' % (shlex.quote(rec['main']), shlex.quote(self.engine + '/conveyor/conveyor.sh'))
            # Over ssh to the build machine, or here on one machine (no target).
            # Over ssh the host's clock comes first (CLOCK), read after each answer of the feed on the stream's stdin
            # (answer()); a new stream reads it again. On one machine stdin is empty.
            argv = ['bash', '-c', cmd] if self.target is None else [
                'ssh', '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=5', '-o', 'ServerAliveInterval=15', '-o', 'ServerAliveCountMax=4',
                '-o', 'ControlMaster=no', '-o', 'ControlPath=none', self.target, CLOCK + cmd]
            with self.lock:
                rec.update(asked=None, asks=0, clocks=0, trip=None, ahead=None)
            try:
                # A group of its own: closing a stream ends everything it started, so nothing holds its pipes open.
                p = subprocess.Popen(argv, stdin=subprocess.DEVNULL if self.target is None else subprocess.PIPE,
                                     stdout=subprocess.PIPE, stderr=subprocess.PIPE, bufsize=0, start_new_session=True)
            except OSError as e:
                self.down(rec, '%s could not start: %s' % (argv[0], e), False)
                time.sleep(wait)
                wait = min(BACKOFF_MAX, wait * 2)
                continue
            OPEN.add(p)
            tail = []
            reader = threading.Thread(target=lambda: tail.extend(p.stderr.read().splitlines()[-5:]), daemon=True)
            reader.start()
            got, quiet = self.read(rec, p)
            try:
                os.killpg(p.pid, signal.SIGKILL)
            except OSError:
                pass
            rc = p.wait()
            OPEN.discard(p)
            reader.join(2)
            p.stdout.close()
            if p.stdin is not None and not p.stdin.closed:
                p.stdin.close()
            err = [x.decode('utf-8', 'replace').strip() for x in tail if x.strip()]
            why = 'no line in %g s' % DEAD if quiet else err[-1][:200] if err else 'the stream ended (exit %s)' % rc
            self.down(rec, '%s: %s' % (self.host, why), rc == 255 and self.target is not None)
            if got:
                wait = BACKOFF  # it worked: the next try is soon
            time.sleep(wait)
            wait = BACKOFF if got else min(BACKOFF_MAX, wait * 2)

    def read(self, rec, p):
        """Reads lines until the stream ends or goes quiet for DEAD seconds: (a snapshot came, it went quiet)."""
        got, buf, drop, fd = False, bytearray(), False, p.stdout.fileno()
        last = time.monotonic()
        while True:
            ready, _, _ = select.select([fd], [], [], max(0.0, last + DEAD - time.monotonic()))
            if not ready:
                return got, True
            chunk = os.read(fd, 1 << 16)
            if not chunk:
                return got, False
            last = time.monotonic()
            lines, drop = drain_lines(chunk, buf, drop, BUF_MAX)
            for line in lines:
                try:
                    ev = json.loads(line)
                except ValueError:
                    continue
                if not isinstance(ev, dict):
                    continue
                if self.take(rec, ev):
                    got = True
                if ev.get('type') in ('hello', 'clock'):
                    self.answer(rec, p.stdin)

    def answer(self, rec, stdin):
        """Answers the stream's hello line and each clock line after it (CLOCK) on its stdin. Each answer is one line,
        after which the host reads its clock once (`asked`: when the last was sent); the feed answers again while the
        last clock line was not a whole-second date or came more than CLOCK_TRIP s after its answer, up to CLOCK_TRIES
        answers, and then ends stdin, so the host goes on to `conveyor.sh watch`. With no stdin (one machine), stdin
        ended, or an answer still waiting for its clock line, nothing is sent. A write that failed ends stdin and leaves
        `asked` None, so no clock line after it is taken."""
        if stdin is None or stdin.closed:
            return
        with self.lock:
            if rec['clocks'] < rec['asks']:
                return
            again = rec['asks'] == 0 or (rec['asks'] < CLOCK_TRIES and (rec['trip'] is None or rec['trip'] > CLOCK_TRIP))
            if again:
                rec['asked'], rec['asks'] = time.time(), rec['asks'] + 1
        try:
            if again:
                stdin.write(b'\n')
                return
        except OSError:
            with self.lock:
                rec['asked'] = None
        try:
            stdin.close()
        except OSError:
            pass

    def take_lag(self, rec, ev, now):
        # The host's snapshot timed out while it rebuilds (watch.py): the stream is up and the board is its last
        # snapshot, behind by the kept one's lag, counted on from now (keptAt), with the timeout the host recorded as
        # its snapshotFailed (failed_of), which the next snapshot line replaces. A snapshotFailed of another shape is
        # refused, the line named. The kept snapshot's counts are as old as it is: the line's loopNow (loop_now_of),
        # what loop.json says now, is kept as the record's loopNow, which merged() lays over them; one of another
        # shape is refused, the line named. With no snapshot yet there is no board to be behind: the record waits as
        # after a failed one. The caller holds self.lock.
        sf, ln = failed_of(ev), loop_now_of(ev)
        if sf is False or ln is False:
            if rec['failed'] is None:
                rec['failedAt'] = now
            rec.update(up=True, downAt=None, error=None, unreachable=False,
                       failed=f'{self.host}: a lag line it cannot take: {json.dumps(ev, sort_keys=True)[:200]}')
            return
        lag = lag_of(ev)
        if rec['snap'] is None:
            if rec['failed'] is None:
                rec['failedAt'] = now
            rec.update(up=True, downAt=None, error=None, unreachable=False, failed=f'{self.host}: the first snapshot is still being built')
        else:
            if sf is not None:
                rec['snap'] = dict(rec['snap'], snapshotFailed=sf)
            if ln is not None:
                rec['loopNow'] = ln
            rec.update(up=True, downAt=None, error=None, unreachable=False, failed=None, failedAt=None, keptAt=now - lag)

    def take_loop(self, rec, ev, now):
        # What the host's loop.json says now (watch.py), newer than the last snapshot line: kept as the record's
        # loopNow, which merged() lays over the board while it is a kept snapshot (keptAt: after a lag line), so a
        # card that ends or starts before the next snapshot shows at once. A line of another shape is refused, the
        # line named. Returns whether the board changed. The caller holds self.lock.
        ln = loop_now_of(ev)
        if not ln:
            if rec['failed'] is None:
                rec['failedAt'] = now
            rec.update(failed=f'{self.host}: a loop line it cannot take: {json.dumps(ev, sort_keys=True)[:200]}')
            return True
        rec['loopNow'] = ln
        return rec['snap'] is not None and rec['keptAt'] is not None

    @staticmethod
    def take_snap(rec, ev, now):
        # When the snapshot began: what it read is that old, however late the line came (began()). The caller holds
        # self.lock. The snapshot keeps the line's every as snapshotEvery (none without one): Health shows it as old only
        # once its next refresh is late.
        every = every_of(ev)
        rec.update(snap=ev['snap'] if every is None else dict(ev['snap'], snapshotEvery=every), overlay=None, repoUrl=ev.get('repoUrl'), lastPushAt=ev.get('lastPushAt'),
                   up=True, downAt=None, error=None, unreachable=False, snapAt=now, readAt=began(at_of(ev['snap'].get('snapshotAt')), now, took_of(ev), rec['ahead']), clocked=rec['ahead'] is not None, failed=None, failedAt=None,
                   keptAt=None, loopNow=None)

    def take_same(self, rec, ev, now):
        # The host read a snapshot that is the same as the last one it sent (watch.py): the board keeps that one and its
        # live fields, dated by this read, and no longer as rebuilding (keptAt), with its own counts again: this read
        # is newer than the loopNow of the lines before it. A line with no snapshotAt date, or
        # with no snapshot to date, is refused as a failed snapshot, the line named. Returns True: the board changed
        # either way (take_loop's form). The caller holds self.lock.
        # Its snapshotAt (watch.py: the date of a read whose content is the last snapshot line's), read once (at_of()).
        at = at_of(ev.get('snapshotAt'))
        if at is None or rec['snap'] is None:
            if rec['failed'] is None:
                rec['failedAt'] = now
            rec.update(up=True, downAt=None, error=None, unreachable=False,
                       failed=f'{self.host}: a same line it cannot take: {json.dumps(ev, sort_keys=True)[:200]}')
            return True
        snap = dict(rec['snap'], snapshotAt=ev['snapshotAt'], snapshotEvery=every_of(ev))
        rec.update(snap=snap, up=True, downAt=None, error=None, unreachable=False, snapAt=now, readAt=began(at, now, took_of(ev), rec['ahead']), clocked=rec['ahead'] is not None,
                   failed=None, failedAt=None, keptAt=None, loopNow=None)
        return True

    @staticmethod
    def take_clock(rec, ev, now):
        # One clock line for each answer only: the host's `date +%s`, read after `asked`. Each is a bound on how far
        # the host's clock is ahead, so the least of them stands. The caller holds self.lock.
        if rec['clocks'] >= rec['asks']:
            return
        rec['clocks'] += 1
        ahead = clock_ahead(ev, rec['asked'])
        rec['trip'] = None if ahead is None else now - rec['asked']
        if ahead is not None:
            rec['ahead'] = ahead if rec['ahead'] is None else min(rec['ahead'], ahead)

    def take_error(self, rec, ev, now):
        # The host's snapshot failed: the board is its last good one, so it is not live (its beats say only
        # that the stream is open) until a snapshot works again.
        if rec['failed'] is None:
            rec['failedAt'] = now
        rec['failed'] = f"{self.host}: {str(ev.get('error') or 'the snapshot failed')[:200]}"

    def take(self, rec, ev):
        kind, now, changed, slow = ev.get('type'), time.time(), False, False
        with self.lock:
            rec['heardAt'] = now
            if kind == 'snapshot' and isinstance(ev.get('snap'), dict):
                self.take_snap(rec, ev, now)
                changed = True
            elif kind == 'clock':
                self.take_clock(rec, ev, now)
            elif kind == 'snapshot' and lag_of(ev) is not None:
                self.take_lag(rec, ev, now)
                changed = True
            elif kind in ('same', 'loop'):
                changed = (self.take_same if kind == 'same' else self.take_loop)(rec, ev, now)
            elif kind == 'live' and isinstance(ev.get('cards'), dict) and rec['snap'] is not None:
                slow = figures_only(rec['overlay'], ev['cards'])
                rec['overlay'] = ev['cards']
                changed = True
            elif kind == 'retried' and isinstance(ev.get('cards'), list):
                # The cards given back, read at once by the host: a snapshot can take long after a retry, and until
                # it comes Needs you shows such a blocked card as retried, one held (held) as blocked, each with no
                # Foreman's note (docs/board.md).
                rec['retried'] = [c for c in ev['cards'] if isinstance(c, dict) and isinstance(c.get('card'), str)]
                changed = True
            elif kind == 'error':
                self.take_error(rec, ev, now)
                changed = True
            self.content = now if changed else self.content  # a content line ends idle (idle_doc); a beat or clock line does not
        # For an urgent change, stream.json is replaced before the publisher is told, so a publish that starts at once
        # reads this change; a line that changed nothing (a beat, a clock line) or a figures-only live line replaces
        # only the small files now (put), and figures-only changes are flushed to stream.json before the next publish
        # or urgent write.
        self.write(changed and not slow, pending=changed and slow)
        if changed:
            if not slow:
                self.urgent.set()
            self.dirty.set()
        return kind == 'snapshot'

    def down(self, rec, why, unreachable):
        # A refusal that repeats the last one (still down, the same error) changes nothing: as take()'s line that
        # changed nothing, it replaces only the small files and builds no data.js.
        with self.lock:
            changed = rec['up'] or rec['error'] != why or rec['unreachable'] != unreachable
            if rec['up']:
                rec['downAt'] = time.time()
            rec.update(up=False, error=why, unreachable=unreachable)
        self.write(changed)
        if changed:
            self.urgent.set()
            self.dirty.set()

    # ---- stream.json ----
    @staticmethod
    def merged(rec):
        snap = rec['snap']
        # While the board is a kept snapshot (keptAt), its counts are what loop.json said since (loopNow); a same
        # line ends that, and its snapshot's own counts stand again.
        if rec.get('keptAt') is not None and rec.get('loopNow') is not None:
            snap = with_loop_now(snap, rec['loopNow'])
        overlay = rec['overlay']
        if overlay is None:
            return snap
        belt = snap.get('belt')
        if not isinstance(belt, list) or not belt:
            return snap
        out_belt, changed = [], False
        for b in belt:
            if not isinstance(b, dict) or b.get('landed'):
                out_belt.append(b)
                continue
            changed = True
            o = overlay.get(b.get('card'))
            if not isinstance(o, dict):
                out_belt.append(dict(b, live=None))  # its step ended after the snapshot; the next snapshot has the step's line
                continue
            nb = dict(b, tokens=o.get('tokens'), usd=o.get('usd'), usdKnown=o.get('usdKnown'), notPriced=o.get('notPriced'),
                      reading=o.get('reading'), atEnd=o.get('atEnd') is True, live=o.get('live'))
            if isinstance(b.get('track'), dict):
                files = o.get('files') if isinstance(o.get('files'), dict) else b['track'].get('files')
                if isinstance(files, dict):
                    files = {k: list(v) if isinstance(v, list) else dict(v) if isinstance(v, dict) else v for k, v in files.items()}
                    nb['track'] = dict(b['track'], files=files)
                else:
                    nb['track'] = dict(b['track'])
            out_belt.append(nb)
        return dict(snap, belt=out_belt) if changed else snap

    def doc(self):
        with self.lock:
            recs = list(self.recs)
            # A record whose stream is open but whose last snapshot failed is stale like one whose stream is down: its
            # age is that of its last good snapshot, and its error is the failure.
            stale = lambda r: not r['up'] or r['failed'] is not None  # noqa: E731
            live = not any(stale(r) for r in recs)
            heard = [r['snapAt'] if r['up'] and r['failed'] is not None else r['heardAt'] for r in recs]
            down = [dict(r, error=r['failed'], downAt=r['failedAt']) if r['up'] else r for r in recs if stale(r)]
            records = None if any(r['snap'] is None for r in recs) else [
                {'repo': r['repo'], 'main': r['main'], 'snap': self.merged(r), 'steered': r['main'] == self.hmain, 'repoUrl': r['repoUrl'], 'lastPushAt': r['lastPushAt'],
                 'readAt': iso(r['readAt']), 'clocked': r['clocked'], 'live': not stale(r), 'retried': r['retried']}
                for r in recs]
            error = None
            if records is None:
                error = down[0]['error'] if down else 'waiting for the first snapshot of every record'
            return {'host': self.host, 'local': self.target is None, 'ssh': self.target, 'reachable': not any(r['unreachable'] for r in recs), 'error': error, 'records': records,
                    'stream': {'live': live, 'heardAt': None if None in heard else iso(min(heard)),
                               'since': None if live else iso(min(r['downAt'] or time.time() for r in down)),
                               'error': None if live else '; '.join(sorted({r['error'] for r in down if r['error']})) or None,
                               'rebuilding': [{'repo': r['repo'], 'lag': max(0, int(time.time() - r['keptAt'])), 'keptAt': iso(r['keptAt'])}
                                              for r in recs if r['keptAt'] is not None and not stale(r)]}}

    def write(self, whole=True, pending=False):
        # One write at a time: a document built earlier never replaces one built later; none once the host file changed.
        # whole: stream.json too (put). pending: a figures-only live change whose stream.json write waits for the next
        # whole write or publish (flush_stream), while the small files (units-feed, alive, idle) are still written now.
        # A stream.json that could not be written (owed) is written by each write after, a line that changed nothing or
        # a tick too, until one works; then data.js is built from it.
        with self.wlock:
            if self.gone:
                return
            owed = self.owed
            whole = whole or owed
            if pending:
                self.stream_pending = True
            ok = self._write(whole=whole)
            if whole:
                self.owed = not ok
                if ok:
                    self.stream_pending = False
        if owed and ok:
            self.urgent.set()
            self.dirty.set()

    def flush_stream(self):
        # Flush a pending figures-only or previously failed stream.json write before launching --publish.
        with self.wlock:
            if self.gone:
                return False
            if not (self.stream_pending or self.owed):
                return True
            ok = self._write(whole=True)
            self.owed = not ok
            if ok:
                self.stream_pending = False
            return ok

    def _dash_env(self):
        return {**os.environ, 'CONVEYOR_MAIN': self.main, 'CONVEYOR_DASHBOARD_DIR': self.out}

    def _stop_publish(self, p):
        try:
            os.killpg(p.pid, signal.SIGTERM)
        except OSError:
            pass
        try:
            p.communicate(timeout=PUBLISH_TERM_GRACE)
        except subprocess.TimeoutExpired:
            try:
                os.killpg(p.pid, signal.SIGKILL)
            except OSError:
                pass
            try:
                p.wait(timeout=PUBLISH_TERM_GRACE)
            except subprocess.TimeoutExpired:
                pass
        _clean_publish_tmp(self.out, p.pid)

    def _run_publish(self):
        p = None
        try:
            p = subprocess.Popen(['bash', self.dash, '--publish'], stdin=subprocess.DEVNULL,
                                 stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
                                 env=self._dash_env(), start_new_session=True)
            OPEN_PUBLISH[p] = self.out
            _, stderr = p.communicate(timeout=PUBLISH_TIMEOUT)
            if p.returncode != 0:
                sys.stderr.write(f'dashboard_stream: publish failed: {(stderr or "").strip()[-300:]}\n')
        except subprocess.TimeoutExpired as e:
            sys.stderr.write(f'dashboard_stream: publish failed: {e}\n')
            self._stop_publish(p)
        except OSError as e:
            sys.stderr.write(f'dashboard_stream: publish failed: {e}\n')
        finally:
            if p is not None:
                OPEN_PUBLISH.pop(p, None)
                for s in (p.stdout, p.stderr):
                    if s is not None and not s.closed:
                        s.close()

    def changed(self, host):
        """The host file changed: /control reads it per request, so the page stops showing this feed's cards
        before the feed ends. stream.json becomes the new host's, with no card, data.js is built from it at once, and
        the feed ends; dashboard.sh --loop starts it again on the new file."""
        why = 'conveyor/host.json changed; the stream restarts on it'
        sys.stderr.write('dashboard_stream: %s\n' % why)
        t = iso(time.time())
        with self.wlock:
            self.gone = True
            self.stream_pending = False
            self._write({'host': host, 'reachable': None, 'error': why, 'records': [],
                         'stream': {'live': False, 'heardAt': None, 'since': t, 'error': why}})
        self._run_publish()
        end()

    def _write(self, d=None, whole=True):
        d = d or self.doc()
        with self.lock:
            content = self.content
        return put(self.out, d, whole, idle_doc(d, content, time.time()))

    # ---- data.js, built again after a change: one build at a time, at most every GAP s (SLOW s while only figures
    # changed), and the changes during the wait or a build give one more ----
    def publisher(self):
        while True:
            self.publish_next()

    def publish_next(self):
        self.dirty.wait()
        # Figures only: held until SLOW s after the last build, this feed's or the cycle's, or until a change that is
        # more comes in that time.
        while not self.urgent.is_set():
            left = self.last_build() + SLOW - time.monotonic()
            if left <= 0:
                break
            self.urgent.wait(left)
        time.sleep(max(0.0, self.built + GAP - time.monotonic()))
        # Cleared before flushing stream_pending: a change arriving during or after the flush sets dirty again so no
        # figures-only update is lost between clearing dirty and running --publish.
        self.urgent.clear()
        self.dirty.clear()
        if not self.flush_stream():
            return
        self.built = time.monotonic()
        self._run_publish()

    def last_build(self):
        """When data.js was last built, on the monotonic clock: by this feed (built) or by the Board's own cycle, which
        this feed does not start (the time data.js was written). A data.js dated in the future is not counted."""
        try:
            age = time.time() - os.stat(os.path.join(self.out, 'data.js')).st_mtime
        except OSError:
            return self.built
        return self.built if age < 0 else max(self.built, time.monotonic() - age)

    def ticker(self):
        while True:
            time.sleep(TICK)
            now = config(self.main)
            if now != (self.cfg, None):
                self.changed(now[0][0] if now[1] is None else now[0])
            # The alive file's age says this feed runs (stream_conv); stream.json and data.js stay as they are.
            self.write(whole=False)

    def run(self):
        os.makedirs(self.out, exist_ok=True)
        self.write()
        for target in [self.publisher, self.ticker] + [lambda r=r: self.follow(r) for r in self.recs]:
            threading.Thread(target=target, daemon=True).start()
        while True:
            time.sleep(3600)


def main(argv):
    if len(argv) != 3:
        sys.exit('usage: dashboard_stream.py <dashboard folder> <main checkout>')
    out, main = argv[1], argv[2]
    # The temp files of an earlier feed (it ended mid-write): nothing else removes them, and this one names its own.
    for name in glob.glob(os.path.join(glob.escape(out), '.stream.json.*')):
        try:
            os.remove(name)
        except OSError:
            pass
    for sig in (signal.SIGTERM, signal.SIGHUP, signal.SIGINT):
        signal.signal(sig, end)
    cfg, why = config(main)
    if cfg is None or why:
        # Nothing to follow: logged, and stream.json says why, with no record, so neither the page nor /units takes it
        # for a feed (each reads Conveyor itself, and the cycle's read says why on the page), and no earlier feed's
        # "the stream restarts on it" is left standing. Waiting here keeps the loop from restarting it.
        sys.stderr.write('dashboard_stream: no stream: %s\n' % why)
        t = iso(time.time())
        os.makedirs(out, exist_ok=True)
        put(out, {'host': cfg, 'reachable': None, 'error': why, 'records': None,
                  'stream': {'live': False, 'heardAt': None, 'since': t, 'error': f'the live stream cannot start: {why}'}})
        while config(main) == (cfg, why):
            time.sleep(TICK)
        end()  # the host file changed: dashboard.sh --loop starts the stream again on it
    Feed(out, os.path.join(HERE, 'dashboard.sh'), main, *cfg).run()


if __name__ == '__main__':
    main(sys.argv)

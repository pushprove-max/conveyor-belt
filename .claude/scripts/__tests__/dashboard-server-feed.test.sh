#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# The page server's work for each open page (issue 566), by function: GET /events, GET /work, GET /older, GET /donewhen and the login check
# called on a stand-in request, with no server or socket. Every open page did again work one could do for all: each /events
# connection serialised every panel of data.js (about 1.1 MB) on each update.
set -euo pipefail
SOURCE=$(git rev-parse --show-toplevel)
# The server imports the Board's own packages: its virtualenv, as dashboard-server.test.sh runs it.
PY=${XDG_DATA_HOME:-$HOME/.local/share}/conveyor/board-venv/bin/python3
"$PY" -c 'import pyotp, segno, cryptography' || { echo "FAIL: the Board's virtualenv $PY lacks its packages: run conveyor.sh setup" >&2; exit 1; }
T=$(cd "$(mktemp -d "${TMPDIR:-/tmp}"/dashboard-server-feed-test.XXXXXX)" && pwd -P)
trap 'rm -rf "$T"' EXIT
CONVEYOR_DASHBOARD_AUTH=$T/auth/dashboard-auth.json CONVEYOR_RULING_LOG=$T/rulings.jsonl \
  "$PY" - "$SOURCE/.claude/scripts" "$T" <<'EOF'
import io, json, os, subprocess, sys, threading, time
sys.path.insert(0, sys.argv[1])
import dashboard_server as ds
T = sys.argv[2]
fail = []
def check(ok, why):
    if not ok:
        fail.append(why)

class Page:
    """A stand-in request: logged in, its replies kept; `gone` makes its next write fail, as a closed page's does."""
    def __init__(self, directory=T):
        self.directory, self.out, self.code, self.gone, self.close_connection = directory, io.BytesIO(), None, False, False
        self.wfile, self.headers = self, {}  # no Accept-Encoding: a JSON reply comes plain
        self.path = '/events'  # as the Board asks with every project shown: the snapshot of the steered project
    def authed(self, store=None):
        return True
    def send_response(self, code):
        self.code = code
    def send_header(self, *a):
        pass
    def end_headers(self):
        pass
    def reply(self, code, text, headers=None):
        self.code, self.text = code, text
    def write(self, b):
        if self.gone:
            raise OSError('the page went away')
        self.out.write(b)
    def flush(self):
        pass
    def events(self):
        return [e.split('\n', 1)[0] for e in self.out.getvalue().decode().split('\n\n') if e.startswith('event: ')]

def until(cond, why):
    end = time.monotonic() + 5
    while not cond():
        if time.monotonic() > end:
            fail.append(why)
            return
        time.sleep(0.01)

# D1. Bug: each /events connection serialised every panel again on each update, so two open pages paid twice. Two
# connections, two versions of data.js with two panels: one serialisation of each panel a version, four in all.
def data_js(n, a):
    with open(os.path.join(T, 'data.js'), 'w') as f:
        f.write('window.DASH = %s;\n' % json.dumps({'updatedAt': 't%d' % n, 'panels': {'a': {'n': a}, 'b': {'n': 'same' * n}}}))
data_js(1, 1)
serialised, encoded, real_dumps = [], [], json.dumps
def dumps(obj, *a, **k):
    if k.get('sort_keys'):
        serialised.append(obj)
    elif k.get('separators') == (',', ':'):  # an event's data, as a page is sent it
        encoded.append(obj)
    return real_dumps(obj, *a, **k)
ds.json.dumps = dumps
ds.PING = 0.1  # a closed page is found at its next ping
feed = ds.FEED[0] = ds.Feed(T)
feed.look()  # the feed's thread has read it: each page's own look finds it unchanged
pages = [Page(), Page()]
threads = [threading.Thread(target=ds.Handler.events, args=(p,), daemon=True) for p in pages]
for t in threads:
    t.start()
until(lambda: all(p.events() == ['event: snapshot'] for p in pages), 'events: each page opens with its snapshot')
data_js(2, 2)
feed.look()
until(lambda: all(len(p.events()) == 3 for p in pages), 'events: each page gets both changed panels')
for p in pages:
    p.gone = True
for t in threads:
    t.join(5)
ds.json.dumps = real_dumps
check(not any(t.is_alive() for t in threads), 'events: a closed page ends its connection')
check(all(p.events() == ['event: snapshot', 'event: panel', 'event: panel'] for p in pages),
      'events: each page gets its snapshot, then a panel event for each changed panel: %r' % [p.events() for p in pages])
check(len(serialised) == 4, 'events_serialise_each_panel_once_a_version: two pages, two versions, two panels must be '
      '4 serialisations, not one set a page: %d' % len(serialised))
# #549. Bug: each follower encoded its own copy of the snapshot (all of data.js) and of each panel event. Two pages: one
# snapshot of version 1 and two panel events of version 2 are 3 encodings for both, not 6.
check(len(encoded) == 3, 'events_encode_each_event_once_a_version: two pages, a snapshot and two panel events must be '
      '3 encodings, not one set a page: %d' % len(encoded))

# #1462 (R12). Bug: look() took no lock until it kept what it read, so the feed's thread and a new page's look at one
# new data.js both parsed it, and each counted a version and built its Events: followers were woken twice for one
# change. The parse is gated by a barrier for two: two looks that both reach it pass it together; a look that waits
# for the other reaches it alone, and passes once the barrier gives up.
gate, real_loads, built, RealEvents = threading.Barrier(2, timeout=0.5), ds.json.loads, [], ds.Events
def gated_loads(*a, **k):
    try:
        gate.wait()
    except threading.BrokenBarrierError:
        pass
    return real_loads(*a, **k)
class CountedEvents(RealEvents):
    def __init__(self, data, *rest):
        built.append(data)
        super().__init__(data, *rest)
data_js(3, 3)
before = feed.version
ds.json.loads, ds.Events = gated_loads, CountedEvents
lookers = [threading.Thread(target=feed.look) for _ in range(2)]
for t in lookers:
    t.start()
for t in lookers:
    t.join(5)
ds.json.loads, ds.Events = real_loads, RealEvents
check(feed.version == before + 1 and len(built) == 1 and feed.data['updatedAt'] == 't3',
      'look_loads_a_new_data_js_once: two threads looked at one new data.js at once: the version must go up by 1 '
      'and Events be built once, not %d and %d times' % (feed.version - before, len(built)))

# #1974 D1. The page is to know a panel changed from one number, not from a stringified copy of its data: each panel
# id has a rev, 1 at its first load, raised only when that panel's data differs from the last load. Bug: the feed had
# no rev, so a panel event and the snapshot gave the page nothing but the data to compare.
R = os.path.join(T, 'revs')
os.makedirs(R)
def write_js(directory, updated, panels):
    # A new file each time (new inode), so the look reads it even in the same clock tick.
    with open(os.path.join(directory, 'data.tmp'), 'w') as f:
        f.write('window.DASH = %s;\n' % json.dumps({'updatedAt': updated, 'panels': panels}))
    os.replace(os.path.join(directory, 'data.tmp'), os.path.join(directory, 'data.js'))
def revs_js(n, panels):
    write_js(R, 'r%d' % n, panels)
    rfeed.look()
    return rfeed.version, rfeed.events
def sent(events, kind, key=None):
    return json.loads(events.event(kind, key).decode().split('data: ', 1)[1])
rfeed = ds.Feed(R)
rfeed.look()
check(rfeed.version == 0, 'revs: no data.js is no version: %d' % rfeed.version)
revs_js(1, {})
check(sent(rfeed.events, 'snapshot')['revs'] == {}, 'revs: a data.js with no panels has no rev: %r' % sent(rfeed.events, 'snapshot'))
v1, e1 = revs_js(2, {'a': {'n': 1}, 'b': [1, 2], 'c': 'x'})
snap = sent(e1, 'snapshot')
check(snap['revs'] == {'a': 1, 'b': 1, 'c': 1} and snap['panels'] == {'a': {'n': 1}, 'b': [1, 2], 'c': 'x'},
      'revs: each panel starts at rev 1, and the panels the page draws are as data.js has them: %r' % snap)
check(sent(e1, 'panel', 'a') == {'id': 'a', 'part': {'n': 1}, 'rev': 1, 'updatedAt': 'r2'},
      'revs: a panel event carries its panel rev: %r' % sent(e1, 'panel', 'a'))
v2, e2 = revs_js(3, {'a': {'n': 1}, 'b': [1, 2], 'c': 'x'})
check(v2 == v1 + 1 and sent(e2, 'snapshot')['revs'] == {'a': 1, 'b': 1, 'c': 1},
      'revs_kept_for_same_data: a new load with the same panels keeps each rev: %r' % sent(e2, 'snapshot')['revs'])
_, e3 = revs_js(4, {'a': {'n': 2}, 'b': [1, 2], 'c': 'x'})
check(sent(e3, 'snapshot')['revs'] == {'a': 2, 'b': 1, 'c': 1} and sent(e3, 'panel', 'a')['rev'] == 2,
      'revs_raised_for_changed_panel: a change to panel a raises its rev alone: %r' % sent(e3, 'snapshot')['revs'])
# A panel that leaves and comes back with other data gets a rev the page has not seen, not 1 again.
revs_js(5, {'a': {'n': 2}, 'c': 'x'})
_, e6 = revs_js(6, {'a': {'n': 2}, 'b': [3], 'c': 'x'})
check(sent(e6, 'snapshot')['revs'] == {'a': 2, 'b': 2, 'c': 1},
      'revs: a panel back after a load without it gets a new rev: %r' % sent(e6, 'snapshot')['revs'])
# Half a file is not a load: the revs stay as they were.
with open(os.path.join(R, 'data.js'), 'w') as f:
    f.write('window.DASH = {"updatedAt": "r7", "panels": {"a"')
rfeed.look()
check(rfeed.events is e6 and sent(rfeed.events, 'snapshot')['revs'] == {'a': 2, 'b': 2, 'c': 1},
      'revs: a half-written data.js changes no rev')

# #549. Bug: every logged-in request parsed the login store again, though it had not changed. Ten requests with a
# session parse it once; a store changed as change_store changes it (a new file) is parsed again, and its change is seen.
parsed, real_load = [], json.load
def load(f, *a, **k):
    if getattr(f, 'name', None) == ds.AUTH:
        parsed.append(f.name)
    return real_load(f, *a, **k)
ds.json.load = load
ds.change_store(lambda s: s.update(epoch=1, users={'ann': {'role': 'member', 'epoch': 1}}, noLoginHere=False))
ds.SESSIONS[ds.sha('tok')] = {'exp': time.time() + 60, 'epoch': 1, 'device': None, 'user': 'ann'}
asker = Page()
asker.headers = {'Cookie': 'pp_session=tok'}
asker.this_device = lambda store: ds.Handler.this_device(asker, store)  # off in this store: no socket is looked at
parsed.clear()
names = [ds.Handler.authed(asker) for _ in range(10)]
check(names == ['ann'] * 10 and len(parsed) == 1,
      'login_store_parsed_once_while_unchanged: ten logged-in requests, one parse: %r, %d parses' % (names, len(parsed)))
ds.change_store(lambda s: ds.bump(s, s['users']['ann']))  # a new epoch ends ann's session
parsed.clear()
check(ds.Handler.authed(asker) is None and len(parsed) == 1,
      'login_store_read_again_once_changed: the changed store is parsed and ends the session: %d parses' % len(parsed))
# #549 E1. Bug: a read that failed was kept as {} (no noLoginHere: this device logged in as admin) under a key a mode
# change leaves as it was, so the store, once readable again, was never read. Root reads a mode-000 file: not run as root.
if os.geteuid() != 0:
    ds.STORE[:] = [None, None]
    os.chmod(ds.AUTH, 0o000)
    unreadable = ds.read_store()
    os.chmod(ds.AUTH, 0o600)
    check(unreadable == {} and ds.read_store().get('noLoginHere') is False,
          'login_store_failed_read_not_kept: once readable again the store is read: %r' % ds.read_store())
ds.json.load = real_load

# GET /history (D2 of #566 kept a minute's copy here) is tested on the real dashboard.sh --history and a stub host in
# dashboard.test.sh's historyserver part (#551): it reads the host only when the ledger changed, and an ask its kept
# copy answers starts no process.
started = []

# D3 (#197). Bugs: GET /work served no reading, or a kept one, of what keeps the host busy; a failed reading reached
# the page as an empty machine. Each ask runs dashboard.sh --work and gives its JSON; a failure is a 502 with its reason.
started.clear()
ds.run_script = lambda *a, **k: (started.append(a[0]), subprocess.CompletedProcess(a[0], 0, '{"host":"devbox","groups":[],"other":[]}\n', ''))[1]
for _ in range(2):
    work = Page()
    ds.Handler.work(work)
check(len(started) == 2 and started[-1][-1] == '--work' and work.code == 200 and json.loads(work.out.getvalue())['host'] == 'devbox',
      'work: each ask runs dashboard.sh --work and gives its answer: %r %s' % (started, work.code))
ds.run_script = lambda *a, **k: subprocess.CompletedProcess(a[0], 1, '', 'dashboard: devbox gave no work reading: refused\n')
bad = Page()
ds.Handler.work(bad)
check(bad.code == 502 and 'gave no work reading' in bad.text and bad.out.getvalue() == b'',
      'work: a failed reading is a 502 with its reason: %s %r' % (bad.code, getattr(bad, 'text', None)))

# D4 (#251). Bugs: data.js carried every older run of every test file, so the Tests page's Timeline must read one
# file's from the server; GET /older ran dashboard.sh --older for another repo or file than the page asked for, or for
# one of a shape the Board never names; a failed read reached the page as a file with no older run.
started.clear()
ds.run_script = lambda *a, **k: (started.append(a[0]), subprocess.CompletedProcess(a[0], 0, '{"file":"t/a.test.sh","olderRuns":[],"olderEdits":[]}\n', ''))[1]
older = Page()
older.path = '/older?repo=sample&file=t%2Fa.test.sh'
ds.Handler.older(older)
check(started == [started[0]] and started[0][-3:] == ['--older', 'sample', 't/a.test.sh'] and older.code == 200
      and json.loads(older.out.getvalue())['olderRuns'] == [],
      'older: an ask runs dashboard.sh --older for its repo and file and gives its answer: %r %s' % (started, older.code))
started.clear()
for q in ('repo=sample&file=-x.test.sh', 'repo=a%20b&file=a.test.sh', 'repo=sample'):
    bad = Page()
    bad.path = '/older?' + q
    ds.Handler.older(bad)
    check(bad.code == 400, 'older: %s is refused: %s' % (q, bad.code))
check(started == [], 'older: a refused ask starts no process: %r' % started)
ds.run_script = lambda *a, **k: subprocess.CompletedProcess(a[0], 1, '', 'dashboard: devbox gave no older runs: refused\n')
bad = Page()
bad.path = '/older?repo=sample&file=a.test.sh'
ds.Handler.older(bad)
check(bad.code == 502 and 'gave no older runs' in bad.text and bad.out.getvalue() == b'',
      'older: a failed read is a 502 with its reason: %s %r' % (bad.code, getattr(bad, 'text', None)))

# #305. Bugs: data.js would carry every card's Done-when detail, so the Board reads one card's from the server; GET
# /donewhen ran dashboard.sh --donewhen for another repo or card than the page asked for, or for one of a shape no card
# has; a failed read reached the page as a check with no item.
started.clear()
ds.run_script = lambda *a, **k: (started.append(a[0]), subprocess.CompletedProcess(a[0], 0, '{"card":"c20260101T000000-sample-7","items":[]}\n', ''))[1]
dw = Page()
dw.path = '/donewhen?repo=sample&card=c20260101T000000-sample-7'
ds.Handler.donewhen(dw)
check(started == [started[0]] and started[0][-3:] == ['--donewhen', 'sample', 'c20260101T000000-sample-7'] and dw.code == 200
      and json.loads(dw.out.getvalue())['items'] == [],
      'donewhen: an ask runs dashboard.sh --donewhen for its repo and card and gives its answer: %r %s' % (started, dw.code))
started.clear()
for q in ('repo=sample&card=-x', 'repo=a%20b&card=c20260101T000000-sample-7', 'repo=sample'):
    bad = Page()
    bad.path = '/donewhen?' + q
    ds.Handler.donewhen(bad)
    check(bad.code == 400, 'donewhen: %s is refused: %s' % (q, bad.code))
check(started == [], 'donewhen: a refused ask starts no process: %r' % started)
ds.run_script = lambda *a, **k: subprocess.CompletedProcess(a[0], 1, '', 'dashboard: devbox gave no Done-when detail: refused\n')
bad = Page()
bad.path = '/donewhen?repo=sample&card=c20260101T000000-sample-7'
ds.Handler.donewhen(bad)
check(bad.code == 502 and 'gave no Done-when detail' in bad.text and bad.out.getvalue() == b'',
      'donewhen: a failed read is a 502 with its reason: %s %r' % (bad.code, getattr(bad, 'text', None)))

# D5 (#308). Bugs: GET /shot ran dashboard.sh --shot for a card or file of a shape the snapshot never names (a path out
# of the card's kept folder); the image did not reach the page as the bytes the host gave; a failed read reached the
# page as an empty image.
PNG = '%s.png' % ('c' * 40)
started.clear()
ds.run_script = lambda *a, **k: (started.append(a[0]), subprocess.CompletedProcess(a[0], 0, 'iVBORw==\n', ''))[1]
shot = Page()
shot.path = '/shot?repo=sample&card=c20260101T000000-sample-12&file=' + PNG
ds.Handler.shot(shot)
check(started == [started[0]] and started[0][-4:] == ['--shot', 'sample', 'c20260101T000000-sample-12', PNG] and shot.code == 200
      and shot.out.getvalue() == b'\x89PNG', 'shot: an ask runs dashboard.sh --shot for its card and file and gives the image: %r %s' % (started, shot.code))
started.clear()
for q in ('repo=sample&card=..&file=' + PNG, 'repo=sample&card=c20260101T000000-sample-12&file=../x.png', 'repo=sample&card=c20260101T000000-sample-12&file=%s.svg' % ('c' * 40), 'repo=sample&card=c20260101T000000-sample-12'):
    bad = Page()
    bad.path = '/shot?' + q
    ds.Handler.shot(bad)
    check(bad.code == 400, 'shot: %s is refused: %s' % (q, bad.code))
check(started == [], 'shot: a refused ask starts no process: %r' % started)
ds.run_script = lambda *a, **k: subprocess.CompletedProcess(a[0], 1, '', 'dashboard: devbox gave no screenshot\n')
bad = Page()
bad.path = '/shot?repo=sample&card=c20260101T000000-sample-12&file=' + PNG
ds.Handler.shot(bad)
check(bad.code == 502 and 'gave no screenshot' in bad.text and bad.out.getvalue() == b'',
      'shot: a failed read is a 502 with its reason: %s %r' % (bad.code, getattr(bad, 'text', None)))

# #307. Bugs: data.js would carry every review's cited lines, so the Board reads one card's from the server; GET
# /excerpts ran dashboard.sh --excerpts for another repo or card than the page asked for, or for one of a shape no card
# has.
started.clear()
ds.run_script = lambda *a, **k: (started.append(a[0]), subprocess.CompletedProcess(a[0], 0, '{"card":"c20260101T000000-sample-7","excerpts":[]}\n', ''))[1]
ex = Page()
ex.path = '/excerpts?repo=sample&card=c20260101T000000-sample-7'
ds.Handler.excerpts(ex)
check(started == [started[0]] and started[0][-3:] == ['--excerpts', 'sample', 'c20260101T000000-sample-7'] and ex.code == 200
      and json.loads(ex.out.getvalue())['excerpts'] == [],
      'excerpts: an ask runs dashboard.sh --excerpts for its repo and card and gives its answer: %r %s' % (started, ex.code))
started.clear()
bad = Page()
bad.path = '/excerpts?repo=sample&card=../x'
ds.Handler.excerpts(bad)
check(bad.code == 400 and started == [], 'excerpts: a card of another shape is refused and starts no process: %s %r' % (bad.code, started))

# #2032. Bugs: GET /reviews ran dashboard.sh --reviews for another repo or card than the page asked for, answered a
# page that is not logged in, or a failed read reached the page as a card with no review. Each read goes through the
# server's GET dispatch (do_GET), as the Board's request does, so a path it does not send to reviews() fails here.
class Asked(Page):
    reviews = ds.Handler.reviews
def get_reviews(page):
    try:
        ds.Handler.do_GET(page)
    except Exception as e:  # a path do_GET does not send to reviews() falls to the file server, which a stand-in lacks
        fail.append('GET %s did not reach reviews(): %r' % (page.path, e))
started.clear()
ds.run_script = lambda *a, **k: (started.append(a[0]), subprocess.CompletedProcess(a[0], 0, '{"card":"c20260101T000000-sample-7","reviews":[]}\n', ''))[1]
rv = Asked()
rv.path = '/reviews?repo=sample&card=c20260101T000000-sample-7'
get_reviews(rv)
check(started == [started[0]] and started[0][-3:] == ['--reviews', 'sample', 'c20260101T000000-sample-7'] and rv.code == 200
      and json.loads(rv.out.getvalue())['reviews'] == [],
      'reviews: /reviews?repo=sample&card=c20260101T000000-sample-7 runs dashboard.sh --reviews for its repo and card and gives its answer: %r %s' % (started, rv.code))
started.clear()
out = Asked()
out.authed = lambda store=None: False
out.path = '/reviews?repo=sample&card=c20260101T000000-sample-7'
get_reviews(out)
check(out.code == 401 and started == [], 'reviews: /reviews?repo=sample&card=c20260101T000000-sample-7 from a page not logged in is not a 401 or starts a process: %s %r' % (out.code, started))
ds.run_script = lambda *a, **k: subprocess.CompletedProcess(a[0], 1, '', 'dashboard: devbox gave no reviews: refused\n')
bad = Asked()
bad.path = '/reviews?repo=sample&card=c20260101T000000-sample-7'
get_reviews(bad)
check(bad.code == 502 and 'gave no reviews' in bad.text and bad.out.getvalue() == b'',
      'reviews: /reviews?repo=sample&card=c20260101T000000-sample-7, a failed read, is a 502 with its reason: %s %r' % (bad.code, getattr(bad, 'text', None)))

# Bugs: data.js would carry every debug run's whole reports and diffs, and the host's main now, so the Tests page reads
# one run's from the server; GET /debug ran dashboard.sh --debug for another repo or round than the page asked for, or
# for a round of a shape no debug run has.
started.clear()
ds.run_script = lambda *a, **k: (started.append(a[0]), subprocess.CompletedProcess(a[0], 0, '{"round":"0123456789ab","moved":0,"debuggers":[]}\n', ''))[1]
dg = Page()
dg.path = '/debug?repo=sample&round=0123456789ab'
ds.Handler.debug(dg)
check(started == [started[0]] and started[0][-3:] == ['--debug', 'sample', '0123456789ab'] and dg.code == 200
      and json.loads(dg.out.getvalue())['debuggers'] == [],
      'debug: /debug?repo=sample&round=0123456789ab runs dashboard.sh --debug for its repo and round and gives its answer: %r %s' % (started, dg.code))
started.clear()
for q in ('repo=sample&round=../x', 'repo=sample&card=0123456789ab', 'repo=sample&round=0123456789AB'):
    bad = Page()
    bad.path = '/debug?' + q
    ds.Handler.debug(bad)
    check(bad.code == 400, 'debug: /debug?%s is refused: %s' % (q, bad.code))
check(started == [], 'debug: a refused ask starts no process: %r' % started)

# #1977 D1. Bug: Feed.run() sent a panel event at each look that found data.js changed, so a panel that changed five
# times in a second was sent five times. Now: 5 changes to one panel within 1 s give at most 2 panel events, the second
# 1 s after the first, and the last holds the newest data.
# The feed's real loop runs on a thread: the hold is the time between its looks and its sends, which no direct call of
# one look shows.
C = os.path.join(T, 'coalesce')
os.makedirs(C)
written = {}  # a.n -> the time.monotonic() its data.js was written
def coalesce_js(n):
    write_js(C, 'c%d' % n, {'a': {'n': n}, 'b': 'same'})
    written[n] = time.monotonic()
class TimedPage(Page):
    def write(self, b):
        Page.write(self, b)
        self.writes.append((time.monotonic(), b.decode()))
def panel_events(p):
    return [(at, json.loads(w.split('data: ', 1)[1])) for at, w in p.writes if w.startswith('event: panel\n')]
coalesce_js(0)
cfeed = ds.FEED[0] = ds.Feed(C)
threading.Thread(target=cfeed.run, daemon=True).start()
cpage = TimedPage(C)
cpage.writes = []
cthreads = [threading.Thread(target=ds.Handler.events, args=(cpage,), daemon=True)]
for t in cthreads:
    t.start()
until(lambda: cpage.events() == ['event: snapshot'], 'coalesce: the page opens with its snapshot')
start, first_send = time.monotonic(), cfeed.sent['a']  # panel a's last send: the feed's first load
for n in range(1, 6):
    coalesce_js(n)
    time.sleep(0.22)  # each change is seen by its own look (every 0.2 s), as the bug needs, all within 1 s
check(time.monotonic() - start < 1.2, 'coalesce: the 5 changes took over 1 s; the test machine is too slow to show it')
until(lambda: any(e['part'] == {'n': 5} for _, e in panel_events(cpage)), 'coalesce: the newest data, a.n = 5, is sent')
cpage.gone = True
cthreads[0].join(5)
sends = panel_events(cpage)
check(len(sends) <= 2 and sends and sends[-1][1]['id'] == 'a' and sends[-1][1]['part'] == {'n': 5},
      'coalesce: 5 changes to panel a within 1 s must give at most 2 panel events, the last with a.n = 5: %r'
      % [e for _, e in sends])
# Each send comes 1 s after the last one, not sooner, and not later than 1 s after it (or than its data was written,
# when that is later), with 0.35 s for the feed's look and this machine: a longer gap than 1 s fails here.
last = first_send
for at, e in sends:
    due = max(last + 1.0, written[e['part']['n']])
    check(last + 0.95 <= at <= due + 0.35,
          'coalesce: a.n = %d was sent %.2f s after its last send, not 1 s (data written %.2f s after it)'
          % (e['part']['n'], at - last, written[e['part']['n']] - last))
    last = at

# The hold by panel, with no clock wait: each panel's gap is its own, a panel removed and back is sent at once, and a
# release sends only the panels whose gap has ended, each with its newest data. Bug it catches: a hold that keeps one
# panel's stale text after its gap, or holds a panel that came back.
H = os.path.join(T, 'hold')
os.makedirs(H)
hfeed = ds.Feed(H)
hfeed.gap = 1.0
def hold_js(n, panels):
    write_js(H, 'h%d' % n, panels)
    hfeed.look()
    return {k: json.loads(t) for k, t in hfeed.texts.items()}
def ago(*ids):
    for k in ids:
        hfeed.sent[k] -= 1.0
check(hold_js(1, {'a': 1, 'b': 1, 'c': 1}) == {'a': 1, 'b': 1, 'c': 1}, 'hold: a first load sends every panel')
check(hold_js(2, {'a': 2, 'b': 2}) == {'a': 1, 'b': 1}, 'hold: a and b changed within 1 s are held, c left: %r' % hfeed.texts)
check(hold_js(3, {'a': 3, 'b': 2, 'c': 2}) == {'a': 1, 'b': 1, 'c': 2},
      'hold: c, back after a load without it, is sent at once; a and b stay held: %r' % hfeed.texts)
v = hfeed.version
due = hfeed.release()
check(hfeed.version == v and due is not None and 0 < due <= 1.0, 'hold: no gap has ended, so a release sends nothing: %r' % due)
ago('a')
due = hfeed.release()
check(hfeed.version == v + 1 and json.loads(hfeed.texts['a']) == 3 and json.loads(hfeed.texts['b']) == 1 and due is not None,
      'hold: a release after a\'s gap sends a with its newest data and keeps b held: %r %r' % (hfeed.texts, due))
ago('b')
check(hfeed.release() is None and hfeed.texts == hfeed.read and hfeed.version == v + 2,
      'hold: a release after b\'s gap sends b, and nothing is held: %r' % hfeed.texts)

# A page that opens while a panel is held. Must stay true: a page gets each panel's data once; the other writer is
# the feed's release, which ends the hold after the page's snapshot. Bug it catches: the page took the texts last sent
# as what it had, though its snapshot held the newer data, so the release sent that panel again with the same rev.
# A page open from before the hold still gets the panel at the release.
def data_of(p, kind):
    return [json.loads(e.split('data: ', 1)[1]) for e in p.out.getvalue().decode().split('\n\n') if e.startswith('event: %s\n' % kind)]
ds.FEED[0] = hfeed
early, late = Page(H), Page(H)
hthreads = [threading.Thread(target=ds.Handler.events, args=(early,), daemon=True)]
for t in hthreads:
    t.start()
until(lambda: early.events() == ['event: snapshot'], 'hold_page: the early page opens with its snapshot')
check(hold_js(4, {'a': 4, 'b': 2, 'c': 2})['a'] == 3, 'hold_page: a, sent just now, is held: %r' % hfeed.texts)
until(lambda: early.events() == ['event: snapshot', 'event: updated'], 'hold_page: the early page is not sent the held a')
hthreads.append(threading.Thread(target=ds.Handler.events, args=(late,), daemon=True))
for t in hthreads[1:]:
    t.start()
until(lambda: late.events() == ['event: snapshot'], 'hold_page: the late page opens with its snapshot')
check(data_of(late, 'snapshot')[0]['panels']['a'] == 4, 'hold_page: the late snapshot has the newest a: %r' % data_of(late, 'snapshot'))
ago('a')
due = hfeed.release()  # the hold ends after the late page's snapshot
until(lambda: len(early.events()) == 3 and len(late.events()) == 2, 'hold_page: both pages see the release')
check(late.events() == ['event: snapshot', 'event: updated'],
      'hold_page: a page whose snapshot had a = 4 must not be sent a again at the release: %r' % late.events())
check(early.events()[2] == 'event: panel' and data_of(early, 'panel') == [{'id': 'a', 'part': 4, 'rev': 4, 'updatedAt': 'h4'}],
      'hold_page: the page from before the hold is sent a = 4 at the release: %r' % data_of(early, 'panel'))
early.gone = late.gone = True
for t in hthreads:
    t.join(5)

for f in fail:
    print('FAIL: ' + f, file=sys.stderr)
sys.exit(1 if fail else 0)
EOF
echo "PASS: dashboard-server-feed"

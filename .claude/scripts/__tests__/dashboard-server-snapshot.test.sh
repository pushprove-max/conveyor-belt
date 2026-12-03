#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Board speed 6b: the snapshot event holds only the shown project's parts, and GET /part gives the rest: another
# project's parts of a tab, and the Self-heals list. Each called on a stand-in request, with no server or socket, as
# dashboard-server-feed.test.sh calls GET /events.
set -euo pipefail
SOURCE=$(git rev-parse --show-toplevel)
# The server imports the Board's own packages: its virtualenv, as dashboard-server.test.sh runs it.
PY=${XDG_DATA_HOME:-$HOME/.local/share}/conveyor/board-venv/bin/python3
"$PY" -c 'import pyotp, segno, cryptography' || { echo "FAIL: the Board's virtualenv $PY lacks its packages: run conveyor.sh setup" >&2; exit 1; }
T=$(cd "$(mktemp -d "${TMPDIR:-/tmp}"/dashboard-server-snapshot-test.XXXXXX)" && pwd -P)
trap 'rm -rf "$T"' EXIT
CONVEYOR_DASHBOARD_AUTH=$T/auth/dashboard-auth.json CONVEYOR_RULING_LOG=$T/rulings.jsonl \
  "$PY" - "$SOURCE/.claude/scripts" "$T" <<'EOF'
import io, json, os, sys
sys.path.insert(0, sys.argv[1])
import dashboard_server as ds
T = sys.argv[2]
fail = []
def check(ok, why):
    if not ok:
        fail.append(why)

class Page:
    """A stand-in GET request to `path`: logged in unless `authed` is False; its reply kept (code, text or JSON body)."""
    def __init__(self, path, authed=True):
        self.path, self.logged, self.out, self.code, self.text = path, authed, io.BytesIO(), None, None
        self.wfile, self.headers = self.out, {}  # no Accept-Encoding: the JSON reply comes plain
    def authed(self, store=None):
        return self.logged
    def send_response(self, code):
        self.code = code
    def send_header(self, *a):
        pass
    def end_headers(self):
        pass
    def reply(self, code, text, headers=None):
        self.code, self.text = code, text
    def json_reply(self, code, data, headers=None):
        return ds.Handler.json_reply(self, code, data, headers)
    def body(self):
        return json.loads(self.out.getvalue() or b'null')
    part, events = ds.Handler.part, ds.Handler.events

def get(path, authed=True):
    """The request through the server's GET dispatch (do_GET), as the Board's requests reach it."""
    page = Page(path, authed)
    try:
        ds.Handler.do_GET(page)
    except Exception as e:  # a path do_GET does not send to part() falls to the file server, which a stand-in lacks
        fail.append('GET %s did not reach its handler: %r' % (path, e))
    return page

class Closed(io.BytesIO):
    """A page that goes away after its first event: GET /events returns once it has sent the snapshot."""
    def flush(self):
        raise BrokenPipeError

def snapshot(path):
    """The snapshot event GET `path` (/events?...) sends, read through do_GET."""
    page = Page(path)
    page.out = page.wfile = Closed()
    ds.Handler.do_GET(page)
    ev = page.out.getvalue().decode()
    check(ev.startswith('event: snapshot\n'), 'GET %s: its first event is the snapshot: %r' % (path, ev[:200]))
    return json.loads(ev.split('data: ', 1)[1])

# data.js with two projects: sample, the one shown (the part itself), and widgetshop under others in each part of a
# project; the declined part with its Self-heals list.
REPOS = ['sample', 'widgetshop']
HEALS = [{'repo': 'sample', 'entries': [{'id': 'h000000000001', 'finding': '[P2] a.js:1 heals'}]}]
# The Rules part's cores are the machine's, at the part's top alone (dashboard_panels.sh): each project's part has them.
CORES = {'reserved': [0, 1], 'slots': 6}
def project(k):
    host = {'repos': REPOS, 'cores': CORES} if k == 'rules' else {'repos': REPOS}
    return {'error': None, 'data': dict(host, repo='sample', what=k + ' of sample', others={'widgetshop': {'repo': 'widgetshop', 'what': k + ' of widgetshop'}})}
def widget(k):
    """widgetshop's part k as the snapshot and GET /part give it."""
    return dict({'cores': CORES} if k == 'rules' else {}, repo='widgetshop', what=k + ' of widgetshop', repos=REPOS, others={})
panels = {k: project(k) for k in ('board', 'rules', 'tests', 'bench')}
panels['declined'] = {'error': None, 'data': {'lines': [{'id': 'd1'}], 'rest': [], 'heals': HEALS}}
panels['health'] = {'error': None, 'data': {'host': {'name': 'buildhost'}}}
def data_js(n):
    with open(os.path.join(T, 'data.js'), 'w') as f:
        f.write('window.DASH = %s;\n' % json.dumps({'updatedAt': 't%d' % n, 'panels': panels}))
data_js(1)

# Before the feed runs there is nothing to give.
check(get('/part?repo=widgetshop&tab=overview').code == 503, 'part: 503 with no live feed')
feed = ds.FEED[0] = ds.Feed(T)
feed.look()

# Bug: the snapshot event sent every project's parts and the Self-heals list to each page on each connect.
snap = snapshot('/events')
for k in ('board', 'rules', 'tests', 'bench'):
    d = snap['panels'][k]['data']
    check(d['others'] == {} and d['what'] == k + ' of sample' and d['repos'] == REPOS,
          'snapshot: %s holds sample alone, with the project list: %r' % (k, d))
check('heals' not in snap['panels']['declined']['data'] and snap['panels']['declined']['data']['lines'] == [{'id': 'd1'}],
      'snapshot: declined has its lines and no Self-heals list: %r' % snap['panels']['declined']['data'])
check(snap['panels']['health'] == panels['health'] and set(snap['revs']) == set(panels), 'snapshot: every other part and every rev as data.js has them: %r' % snap)
check(feed.data['panels']['board']['data']['others'] != {}, 'snapshot: the feed keeps data.js whole for GET /part')
# Bug: a server started again counts revs from 1, so a page took its revs for the parts it held: each snapshot names
# the Feed's run its revs count in, the same for every snapshot of one Feed, another for a new one.
run = snap['revsRun']
check(isinstance(run, str) and run and snapshot('/events?repo=widgetshop')['revsRun'] == run,
      'snapshot: revsRun names the Feed\'s run, the same in each snapshot of it: %r' % run)
again = ds.FEED[0] = ds.Feed(T)
again.look()
check(snapshot('/events')['revsRun'] not in (run, None), 'snapshot: a Feed started again names another run')
feed = ds.FEED[0] = ds.Feed(T)
feed.look()
# Bug: a page that shows widgetshop got the snapshot of the project the Board steers (sample) on each connect.
snap = snapshot('/events?repo=widgetshop')
for k in ('board', 'rules', 'tests', 'bench'):
    check(snap['panels'][k]['data'] == widget(k),
          'snapshot /events?repo=widgetshop: %s holds widgetshop alone, with the host\'s fields (the Rules\' cores): %r' % (k, snap['panels'][k]['data']))
check('heals' not in snap['panels']['declined']['data'], 'snapshot /events?repo=widgetshop: no Self-heals list')
for path in ('/events?repo=nope', '/events?repo=../x'):
    snap = snapshot(path)
    check(snap['panels']['board']['data']['what'] == 'board of sample' and snap['panels']['board']['data']['others'] == {},
          'snapshot %s: a project the parts do not hold, or of another shape, gets the steered one\'s: %r' % (path, snap['panels']['board']['data']))

# Bug: with no GET /part, a page could not get what the snapshot left out. Each in the snapshot's shape of a part.
p = get('/part?repo=widgetshop&tab=overview')
check(p.code == 200 and p.body() == {'panels': {k: {'error': None, 'data': widget(k)} for k in ('board', 'rules')}},
      'part?repo=widgetshop&tab=overview: widgetshop\'s Board and Rules parts: %r %r' % (p.code, p.body()))
p = get('/part?repo=sample&tab=heals')
check(p.code == 200 and p.body() == {'panels': {'declined': {'error': None, 'data': {'heals': HEALS}}}},
      'part?repo=sample&tab=heals: the Self-heals list: %r %r' % (p.code, p.body()))
p = get('/part?repo=widgetshop&tab=bench')
check(p.code == 200 and list(p.body()['panels']) == ['bench'] and p.body()['panels']['bench']['data']['what'] == 'bench of widgetshop',
      'part?repo=widgetshop&tab=bench: the Benchmarks part alone: %r' % p.body())
p = get('/part?repo=sample&tab=tests')
check(p.code == 200 and p.body()['panels']['tests']['data'] == dict(panels['tests']['data'], others={}),
      'part?repo=sample&tab=tests: the shown project\'s part, as the snapshot has it: %r' % p.body())

# The login, and each address of another shape: refused, never answered with data.
for path, code, why in [
        ('/part?repo=widgetshop&tab=overview', 401, 'logged out'),
        ('/part?repo=nope&tab=overview', 404, 'a project data.js does not name'),
        ('/part?repo=widgetshop&tab=selfheals', 400, 'a tab of another name'),
        ('/part?repo=widgetshop', 400, 'no tab'),
        ('/part?tab=overview', 400, 'no repo'),
        ('/part?repo=../x&tab=overview', 400, 'a repo of another shape')]:
    p = get(path, authed=code != 401)
    check(p.code == code and p.out.getvalue() == b'', 'part %s (%s): %d with no data, got %r %r' % (path, why, code, p.code, p.out.getvalue()[:200]))

# A part that could not be read is given as it is; one that does not hold the project is no answer.
panels['rules'] = {'error': 'the host did not answer', 'data': None}
panels['tests']['data']['others'] = {}
data_js(2)
p = get('/part?repo=widgetshop&tab=rules')
check(p.code == 200 and p.body() == {'panels': {'rules': {'error': 'the host did not answer', 'data': None}}}, 'part: a rules part not read is given with its error: %r' % p.body())
p = get('/part?repo=widgetshop&tab=tests')
check(p.code == 404, 'part: a tests part that does not hold widgetshop is a 404: %r %r' % (p.code, p.text))

for f in fail:
    print('FAIL: ' + f, file=sys.stderr)
sys.exit(1 if fail else 0)
EOF
echo "PASS: dashboard-server-snapshot"

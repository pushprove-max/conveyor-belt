#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# How the page server (dashboard_server.py) sends the Board's files: the page's first load is about 20 files and a
# 1 MB data.js, over TLS. Bug each case catches: data.js, a script, the stylesheet, a page or a JSON reply sent
# uncompressed to a browser that takes gzip (or compressed to one that does not, which cannot read it); a 304 for
# GET /history that reads its whole kept copy; a kept copy that is not made again when
# the file changes; a connection closed after each reply, so each file of a first load costs a TLS handshake; and,
# with connections kept, a reply with no end (the /events stream) or a POST body left unread on a kept connection.
# The server runs in this process, over plain HTTP: what is checked is the handler, not TLS. Its requests come from
# this device, which "No login on this device" (on with no value stored) lets in with no login.
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
export XDG_DATA_HOME=${XDG_DATA_HOME:-$HOME/.local/share}
PY=$XDG_DATA_HOME/conveyor/board-venv/bin/python3
"$PY" -c 'import pyotp, segno, cryptography' || { echo "FAIL: the Board's virtualenv $PY lacks its packages: run conveyor.sh setup" >&2; exit 1; }
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/out" "$T/auth"
CONVEYOR_DASHBOARD_AUTH=$T/auth/dashboard-auth.json CONVEYOR_RULING_LOG=$T/rulings.jsonl XDG_CONFIG_HOME=$T/config \
  HOME=$T CONVEYOR_MAIN=$T "$PY" -I - "$HERE/.." "$T/out" <<'EOF'
import builtins, contextlib, functools, gzip, http.client, json, os, sys, threading
sys.path.insert(0, sys.argv[1])
import dashboard_server as ds

OUT = sys.argv[2]
FILES = {'data.js': b'window.DASH = {"panels": {}, "pad": "%s"};\n' % (b'x' * 4000), 'app.js': b'(function () { "use strict"; }());\n' * 200,
         'ct-shell.css': b'.card { color: var(--ink); }\n' * 200}
for name, body in FILES.items():
    with open(os.path.join(OUT, name), 'wb') as f:
        f.write(body)
srv = ds.Server(('127.0.0.1', 0), functools.partial(ds.Handler, directory=OUT))
PORT = srv.server_address[1]
threading.Thread(target=srv.serve_forever, kwargs={'poll_interval': 0.02}, daemon=True).start()
HOST = 'localhost:%d' % PORT
passed = [0]


def check(case, ok, why=''):
    if not ok:
        sys.exit('FAIL: %s: %s' % (case, why))
    passed[0] += 1


def get(c, path, headers=None):
    """(status, lower-cased headers, body) of GET path on the connection c."""
    c.request('GET', path, headers={'Host': HOST, **(headers or {})})
    r = c.getresponse()
    return r.status, {k.lower(): v for k, v in r.getheaders()}, r.read()


c = http.client.HTTPConnection('127.0.0.1', PORT, timeout=10)
# D2: data.js and app.js come gzip-compressed to a browser that takes gzip, and plain to one that does not.
for name, body in FILES.items():
    s, h, got = get(c, '/%s?1' % name, {'Accept-Encoding': 'gzip, deflate, br'})
    check('%s_gzip' % name, s == 200 and h.get('content-encoding') == 'gzip' and gzip.decompress(got) == body
          and len(got) < len(body) and h.get('content-length') == str(len(got)), (s, h))
    check('%s_varies' % name, h.get('vary') == 'Accept-Encoding', h)
    # The page's code is revalidated on each load (no-cache): an unchanged file is a 304, not its bytes again.
    s, _, got = get(c, '/%s' % name, {'Accept-Encoding': 'gzip', 'If-Modified-Since': h.get('last-modified', '')})
    check('%s_gzip_not_modified' % name, s == 304 and got == b'', s)
    s, h, got = get(c, '/%s?1' % name)
    check('%s_plain' % name, s == 200 and 'content-encoding' not in h and got == body, (s, h, got[:40]))
    s, h, got = get(c, '/%s?1' % name, {'Accept-Encoding': 'gzip;q=0, identity'})
    check('%s_gzip_refused' % name, s == 200 and 'content-encoding' not in h and got == body, (s, h))
# The kept copy is made again when the file changes: never the old file's compressed bytes.
new = b'window.DASH = {"panels": {"belt": {}}, "pad": "%s"};\n' % (b'y' * 6000)
with open(os.path.join(OUT, 'data.js'), 'wb') as f:
    f.write(new)
s, h, got = get(c, '/data.js?2', {'Accept-Encoding': 'gzip'})
check('changed_file_compressed_again', gzip.decompress(got) == new, got[:40])
# Issue 550: the page polls data.js at one address and revalidates it by ETag. data.js rewritten twice within one
# second has one Last-Modified for both texts: a 304 by date (or by a tag made from it) keeps the first text in the
# page. The tag is made from the file's stat, so the second text is a 200; the unchanged file is a 304.
first, second = {}, int(os.stat(os.path.join(OUT, 'data.js')).st_mtime) * 10**9
for n, text in enumerate((b'window.DASH = {"panels": {"a": {}}};\n', b'window.DASH = {"panels": {"bb": {}}};\n')):
    with open(os.path.join(OUT, 'data.js'), 'wb') as f:
        f.write(text)
    os.utime(os.path.join(OUT, 'data.js'), ns=(second + n + 1, second + n + 1))
    for enc in ('gzip', 'identity'):
        if n == 0:
            s, h, _ = get(c, '/data.js', {'Accept-Encoding': enc})
            check('etag_sent_%s' % enc, s == 200 and h.get('etag'), h)
            first[enc] = h
            continue
        s, h, got = get(c, '/data.js', {'Accept-Encoding': enc, 'If-None-Match': first[enc]['etag'],
                                        'If-Modified-Since': first[enc]['last-modified']})
        check('same_second_rewrite_%s' % enc, s == 200 and (gzip.decompress(got) if enc == 'gzip' else got) == text
              and h.get('last-modified') == first[enc]['last-modified'] and h.get('etag') != first[enc]['etag'], (s, h, got[:40]))
        s, h2, got = get(c, '/data.js', {'Accept-Encoding': enc, 'If-None-Match': h['etag']})
        check('unchanged_etag_304_%s' % enc, s == 304 and got == b'' and h2.get('etag') == h['etag'], (s, h2))
# The Board at / (its index.html) and the sign-in page at /login (login.html) are served by other routes than the
# file path: without a tag there, a browser revalidates them by date only and a same-second rewrite stays unseen.
for route, name in (('/', 'index.html'), ('/login', 'login.html')):
    body = b'<!doctype html><title>%s</title>\n' % name.encode()
    with open(os.path.join(OUT, name), 'wb') as f:
        f.write(body)
    s, h, got = get(c, route)
    check('etag_%s' % name, s == 200 and got == body and h.get('etag'), (s, h, got[:40]))
    for match in (h.get('etag'), '*'):
        s, h2, got = get(c, route, {'If-None-Match': match})
        check('etag_304_%s_%s' % (name, match), s == 304 and got == b'' and h2.get('etag') == h['etag'], (s, h2))
    # Issue 2625: the Board's HTML went plain to a browser that takes gzip.
    s, h, got = get(c, route, {'Accept-Encoding': 'gzip'})
    check('html_gzip_%s' % name, s == 200 and h.get('content-encoding') == 'gzip' and gzip.decompress(got) == body
          and h.get('content-length') == str(len(got)), (s, h))
# Issue 2625: GET /history (the kept copy, here a young one with no live feed) was about 39 MB of plain JSON each
# load. Bugs: the JSON sent plain to a browser that takes gzip, or compressed to one that does not; a JSON reply with
# no Content-Length or with Connection: close, so the next request needs a new TLS connection.
os.makedirs(os.path.join(OUT, 'cache'))
HIST = os.path.join(OUT, 'cache', 'history.json')
hist = json.dumps({'updatedAt': 1, 'panels': {'landed': {'data': {'cards': [{'card': 'c%d' % i, 'title': 'a landed card'}
                                                                         for i in range(400)]}}}}).encode()
with open(HIST, 'wb') as f:
    f.write(hist)
sock = c.sock
s, h, got = get(c, '/history', {'Accept-Encoding': 'gzip'})
check('history_gzip', s == 200 and h.get('content-encoding') == 'gzip' and gzip.decompress(got) == hist
      and len(got) * 4 < len(hist) and h.get('content-length') == str(len(got)), (s, h, len(got), len(hist)))
check('history_kept_alive', 'connection' not in h and c.sock is sock and get(c, '/app.js')[0] == 200 and c.sock is sock, h)
s, h2, got = get(c, '/history')
check('history_plain', s == 200 and 'content-encoding' not in h2 and got == hist and h2.get('content-length') == str(len(hist))
      and h2.get('etag') != h.get('etag') and c.sock is sock, (s, h2))
# Issue 2625: a 304 for /history took ~520 ms, as the whole copy was read (and hashed) to make its ETag. The server's
# open() of the copy is watched (ds.open, the name its parts look up first): a read of it, or a compress, fails this.
class Watched:
    def __init__(self, f):
        self.f = f
    def __enter__(self):
        return self
    def __exit__(self, *a):
        self.f.close()
    def fileno(self):
        return self.f.fileno()
    def read(self, *a):
        reads.append(1)
        return self.f.read(*a)
compress, zips, reads = gzip.compress, [], []
gzip.compress = lambda *a, **k: zips.append(1) or compress(*a, **k)
ds.open = lambda p, *a, **k: Watched(builtins.open(p, *a, **k)) if p == HIST else builtins.open(p, *a, **k)
try:
    s, h3, got = get(c, '/history', {'Accept-Encoding': 'gzip', 'If-None-Match': h['etag']})
    read304, zip304 = len(reads), len(zips)
    s4, _, got4 = get(c, '/history', {'Accept-Encoding': 'gzip', 'If-None-Match': '"stale"'})
finally:
    gzip.compress = compress
    del ds.open
check('history_304_no_read', s == 304 and got == b'' and h3.get('etag') == h['etag'] and not zip304 and not read304,
      (s, h3, zip304, read304))
# The watch sees a read: a stale tag gets the whole copy, read through it.
check('history_stale_tag_read', s4 == 200 and gzip.decompress(got4) == hist and reads, (s4, len(reads)))
# Issue 2625: a JSON reply with no kept copy (GET /me, as json_reply sends it) went plain to a browser that takes gzip.
s, h5, got = get(c, '/me', {'Accept-Encoding': 'gzip'})
check('json_reply_gzip', s == 200 and h5.get('content-encoding') == 'gzip' and 'user' in json.loads(gzip.decompress(got))
      and h5.get('content-length') == str(len(got)), (s, h5))
# Issue 2625: a .json file of the served folder (open.json) and the one-time /setup page went plain too.
with open(os.path.join(OUT, 'open.json'), 'wb') as f:
    f.write(hist)
s, h6, got = get(c, '/open.json', {'Accept-Encoding': 'gzip'})
check('static_json_gzip', s == 200 and h6.get('content-encoding') == 'gzip' and gzip.decompress(got) == hist, (s, h6))
s, h7, got = get(c, '/setup', {'Accept-Encoding': 'gzip'})
check('setup_gzip', s == 200 and h7.get('content-encoding') == 'gzip' and gzip.decompress(got) == ds.SETUP_PAGE
      and h7.get('content-length') == str(len(got)), (s, h7))
s, h7, got = get(c, '/setup')
check('setup_plain', s == 200 and 'content-encoding' not in h7 and got == ds.SETUP_PAGE, (s, h7))
# D3: two requests on one connection are both answered: the server speaks HTTP/1.1 and keeps it open.
sock = c.sock
s1 = get(c, '/app.js')[0]
s2 = get(c, '/data.js?3')[0]
check('one_connection_two_requests', s1 == 200 and s2 == 200 and c.sock is sock and sock is not None, (s1, s2, c.sock, sock))
# The /events stream has no Content-Length: it says Connection: close, so the browser does not wait on it for a reply.
ds.FEED[0] = ds.Feed(OUT)
c.request('GET', '/events', headers={'Host': HOST})
r = c.getresponse()
check('events_stream_closes', r.status == 200 and r.getheader('Connection') == 'close' and r.fp.readline() == b'event: snapshot\n',
      (r.status, r.getheaders()))
c.close()
# A POST refused before its body is read (here: not logged in, from another device) ends its connection, so the
# body left unread is never read as the next request on it.
other = '192.0.2.1:%d' % PORT
c.request('POST', '/control', body=b'{"action": "pause", "args": [], "repo": "sample"}',
          headers={'Host': other, 'Origin': 'https://' + other, 'Content-Type': 'application/json'})
r = c.getresponse()
r.read()
check('refused_post_closes', r.status == 401 and r.getheader('Connection') == 'close', (r.status, r.getheaders()))
check('next_request_after_post', get(c, '/app.js', {'Host': other})[0] == 302, 'the unread body was read as a request')
c.close()
# Issue 2796: the old Board's account page still opened for a signed-in request (this device is signed in) after the
# swap, in any spelling of its path, while an installed folder still holds the file. Each request on its own
# connection: a 404 closes it.
PAGES = {'account.html': b'<!doctype html><title>old account page</title>', 'index.html': b'<!doctype html><title>Control Tower</title>'}
for name, body in PAGES.items():
    with open(os.path.join(OUT, name), 'wb') as f:
        f.write(body)


def once(method, path, host=HOST):
    """(status, lower-cased headers, body) of one request on a new connection, closed after it."""
    with contextlib.closing(http.client.HTTPConnection('127.0.0.1', PORT, timeout=10)) as one:
        one.request(method, path, headers={'Host': host})
        r = one.getresponse()
        return r.status, {k.lower(): v for k, v in r.getheaders()}, r.read()


for method in ('GET', 'HEAD'):
    for path in ('/account.html', '/account.html?tab=overview', '//account.html', '/./account.html', '/%61ccount.html',
                 '/x/../account.html', '/account.html#top'):
        s, _, got = once(method, path)
        check('account_page_gone %s %s' % (method, path), s == 404 and b'old account page' not in got, (method, path, s, got[:200]))
# The Board's own page still serves, at / and at its name, and with no login the account page asks for one first.
for path in ('/', '/index.html'):
    s, _, got = once('GET', path)
    check('board_page_served %s' % path, s == 200 and got == PAGES['index.html'], (path, s, got[:200]))
s, h, _ = once('GET', '/account.html', other)
check('account_page_no_login_asks_login', s == 302 and h.get('location') == '/login', ('GET /account.html', other, s, h))
srv.shutdown()
print('PASS: dashboard-server-http (%d checks)' % passed[0])
EOF

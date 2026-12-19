# SPDX-License-Identifier: Apache-2.0
# A part of dashboard_server.py, run in its namespace (run_part()), not a module of its own: the first half of the
# page server's request handler, which Handler (dashboard_server_handler.py) takes from Pages.
import posixpath
import stat


def _norm_path(raw):
    """Normalize a URL path (percent-decode, collapse leading/extra slashes and dot segments, lowercase) for policy checks."""
    return posixpath.normpath('/' + globals()['urllib'].parse.unquote(raw).lstrip('/')).lower()


def notes_lock(path):
    """The lock file serve appends its price notes to the plugin-bugs.md path under (noprice.lock beside it, noprice(),
    lib/control.sh), opened: the caller takes the lock on it, and closing it frees the lock."""
    # os is the base part's, run in this namespace: globals() names it where a linter reads this file alone.
    return open(globals()['os'].path.join(globals()['os'].path.dirname(path), 'noprice.lock'), 'a')


def price_model(line):
    """The model a note of the Foreman's for a model with no built-in price names (NOTE_PRICE), else None."""
    # NOTE_PRICE is the control part's, run in this namespace: globals() names it where a linter reads this file alone.
    m = globals()['NOTE_PRICE'].search(line)
    return m.group('model') if m else None


def is_filed(line):
    """Whether the note line names the issue it was filed as (NOTE_FILED, the control part's)."""
    return bool(globals()['NOTE_FILED'].search(line))


# GET /perf, /tuning and /bench keep their last good reply (kept_read()), as each read is one slow command on the host: [fresh,
# stale] in seconds. A copy under fresh seconds old is the reply; one under stale seconds old is the reply too, and a
# read in the background makes the next copy. Live (5m) is read again every 2.5 s, so its next ask gets that copy;
# another range is read once when picked, so it is given no stale copy (the page would keep it).
PERF_LIVE_KEEP = (2, 30)
PERF_KEEP = (30, 0)
TUNING_KEEP = (30, 0)  # GET /tuning: a scan of the machine's settings, which change only when someone changes them
BENCH_KEEP = (300, 0)  # the copy is of one state of the live feed's bench part (bench_tag()): no stale copy is given
READS = {}  # a read's key, and its last good reply: (its monotonic time, its tag, (200, body), the time it goes)
READ_HOLDS = {}  # a read's key, and [the lock its one run at a time holds, the asks and runs that use it now]; and a
# plugin note's ('note', its file, its line), held by its File or Dismiss (plugin_note())
READ_GEN = [0]  # drop_reads() counts it up: a run that started before a drop keeps nothing
READ_KEY_GEN = {}  # drop_reads(key) counts key up: invalidates only in-flight runs of that key
READS_LOCK = globals()['threading'].Lock()


def read_gen(key):
    """The generation of key under READS_LOCK: changes on any drop_reads() or drop_reads(key)."""
    return (READ_GEN[0], READ_KEY_GEN.get(key, 0))


def drop_reads(key=None):
    """Drops each kept reply (kept_read()), or only key's when key is given: a POST /control or /machine action
    drops all; Check again drops only its own tuning target so unrelated reads stay cached."""
    with READS_LOCK:
        if key is None:
            READS.clear()
            READ_KEY_GEN.clear()
            READ_GEN[0] += 1
        else:
            READS.pop(key, None)
            READ_KEY_GEN[key] = READ_KEY_GEN.get(key, 0) + 1


def keep_read(key, tag, gen, got, keep, keeps=None):
    """got, a read's (code, body), kept for key and tag when it is a 200, keeps(body) is true (with keeps given) and no
    drop_reads() came since gen, until keep's fresh or stale seconds, the later, are gone. Each copy whose time is gone
    goes then too: a key asked once is not kept for good."""
    now = globals()['time'].monotonic()
    with READS_LOCK:
        for k in [k for k, v in READS.items() if v[3] <= now]:
            del READS[k]
        if got[0] == 200 and read_gen(key) == gen and (keeps is None or keeps(got[1])):
            READS[key] = (now, tag, got, now + max(keep))
    return got


def take_hold(key):
    """The hold of key's one run at a time ([its lock, its users]), with one more user: free_hold() gives it back."""
    with READS_LOCK:
        hold = READ_HOLDS.setdefault(key, [globals()['threading'].Lock(), 0])
        hold[1] += 1
    return hold


def free_hold(key, hold):
    """One user of take_hold()'s hold of key less; the hold goes with its last user, so a key asked once (a range or a
    run the host refuses) keeps no lock."""
    with READS_LOCK:
        hold[1] -= 1
        if hold[1] == 0 and READ_HOLDS.get(key) is hold:
            del READ_HOLDS[key]


def kept_read(key, tag, keep, fetch, keeps=None):
    """The reply (code, body) of the read key: its copy kept for the same tag, when it is under keep's fresh seconds
    old; or under its stale seconds old, while one read of fetch() in the background keeps the next copy; else
    fetch()'s own, with one run of a key at a time (a second ask waits, and gets the copy the first kept). With keeps,
    a reply whose body it says no to is not kept (keep_read())."""
    clock, threading = globals()['time'].monotonic, globals()['threading']
    fresh, stale = keep
    with READS_LOCK:
        kept, gen = READS.get(key), read_gen(key)
    age = clock() - kept[0] if kept and kept[1] == tag else None
    if age is not None and age < fresh:
        return kept[2]
    hold = take_hold(key)
    try:
        if age is not None and age < stale:
            if hold[0].acquire(blocking=False):
                take_hold(key)  # the background run's own use: it gives it back when it ends

                def again():
                    try:
                        keep_read(key, tag, gen, fetch(), keep, keeps)
                    finally:
                        hold[0].release()
                        free_hold(key, hold)
                threading.Thread(target=again, daemon=True).start()
            return kept[2]
        with hold[0]:
            with READS_LOCK:
                kept, gen = READS.get(key), read_gen(key)
            if kept and kept[1] == tag and clock() - kept[0] < fresh:
                return kept[2]
            return keep_read(key, tag, gen, fetch(), keep, keeps)
    finally:
        free_hold(key, hold)


def bench_tag():
    """The state of the live feed's bench part (data.js's: the run in progress, its guard and the runs file's key,
    runsKey), which GET /bench's kept copy is of: its text as the feed reads it now (Feed.look(), Feed.wait()'s read);
    None when the feed has read none, and then no copy is kept or given."""
    feed = globals()['FEED'][0]
    if feed is None:
        return None
    feed.look()
    read = feed.wait(None, 0)[4]
    return read.get('bench') if isinstance(read, dict) else None


def bench_keeps(body):
    """Whether GET /bench's reply body may be kept (kept_read()): not when it carries arms. Their states come from the
    arms' check records, which the feed's bench part (bench_tag()) does not follow: a check, from the Board or from
    `conveyor.sh bench swe arms check` on the build machine, changes them with no run moved. A reply with no arms
    (one run's tasks) is kept."""
    try:
        got = globals()['json'].loads(body)
    except ValueError:
        return False
    return isinstance(got, dict) and 'arms' not in got


def notes_script(engine, main, version, save):
    """The host's command for GET (save False) or POST /release-notes of version (X.Y.Z, checked before) for the record
    whose checkout is main, run by the Conveyor of the checkout engine (conveyor_host()). The notes are the one file
    `release` reads: relnotesfile() (conveyor/lib/relskip.sh) in the state folder `conveyor.sh state-dir` names.
    Read: the first line says where the text after it is from: draft (that file, when it holds text), main (no draft:
    docs/releases/<version>.md at the head of main's checkout, which release keeps unless a save replaced it) or none.
    Save: the text on stdin replaces the file whole (a file beside it, moved into place, so the release never reads a
    half-written save); then the release notes style check (conveyor/tools/notes-check.sh) prints its findings, if
    any. Exit 1: nothing saved; 3: saved, and the check did not run."""
    q = globals()['shlex'].quote
    f = '"$f"'
    # relnotesfile() reads the state folder from $STATE, a file in it (lib/paths.sh), set in its subshell only.
    run = (f'd=$(CONVEYOR_MAIN={q(main)} bash {q(engine + "/conveyor/conveyor.sh")} state-dir) && [ -n "$d" ] '
           f'&& f=$(STATE="$d/-" && . {q(engine + "/conveyor/lib/relskip.sh")} && relnotesfile {q(version)}) && [ -n "$f" ] '
           '|| { echo "the state folder could not be named" >&2; exit 1; }; ')
    if save:
        return run + (f'mkdir -p "${{f%/*}}" && t=$(mktemp "${{f%/*}}/.notes.XXXXXX") && chmod 644 "$t" && cat > "$t" && mv -f "$t" {f} '
                      f'|| {{ rm -f "${{t:-}}"; echo {q(f"release/{version}.md could not be saved")} >&2; exit 1; }}; '
                      f'bash {q(engine + "/conveyor/tools/notes-check.sh")} {f} {q(f"release/{version}.md")}; [ $? -le 1 ] || exit 3')
    doc = q(f'HEAD:docs/releases/{version}.md')
    return run + (f'if grep -q "[^[:space:]]" {f} 2>/dev/null; then echo draft; cat {f}; '
                  f'elif git -C {q(main)} cat-file -e {doc} 2>/dev/null; then echo main; git -C {q(main)} show {doc}; else echo none; fi')


TERM_LOCAL_SUFFIXES = ('.local', '.ts.net', '.lan', '.home.arpa', '.internal')


def _enrolled_term_origin():
    """Active enrolled HTTPS origin from dashboard-term.json, or None when absent, off, unpinned, or invalid."""
    g = globals()
    pol = g['read_term_policy']()
    if not isinstance(pol, dict) or pol.get('mode') not in ('local', 'admin-mfa') or not pol.get('origin'):
        return None
    state = g['term_policy_state'](policy=pol)
    return state['origin'] if state['enabled'] else None


def own_origin_ok(origin, host, server_port):
    """Whether Origin, Host and server_port match this server's own page (an IP literal, localhost, *.local, *.ts.net,
    *.lan, *.home.arpa or *.internal on server_port, or the active enrolled terminal origin, stopping DNS rebinding):
    shared by JSON writes (own_page()) and WebSocket upgrades."""
    if not isinstance(origin, str) or not isinstance(host, str) or not host or origin != 'https://' + host:
        return False
    g = globals()
    if host.startswith('[') and host.endswith(']'):
        name, port = host, '443'
    else:
        name, sep, port = host.rpartition(':')
        if not sep:
            name, port = host, '443'
    if port != str(server_port):
        pinned = _enrolled_term_origin()
        return bool(pinned and origin == pinned)
    bracketed = name.startswith('[') and name.endswith(']')
    bare = name[1:-1] if bracketed else name
    try:
        ip = g['ipaddress'].ip_address(bare)
        return (ip.version == 6) if bracketed else (ip.version == 4)
    except ValueError:
        if bracketed:
            return False
        if bare == 'localhost' or (bool(bare) and len(bare) <= 253 and g['TERM_HOSTNAME'].fullmatch(bare) is not None
                                   and bare.endswith(TERM_LOCAL_SUFFIXES)):
            return True
        pinned = _enrolled_term_origin()
        return bool(pinned and origin == pinned)


TERMINAL_PATHS = frozenset({'/terminal', '/terminal/', '/terminal.html'})
LOGIN_PATHS = frozenset({'/login', '/login.html'})
PULSE_PATHS = frozenset({'/pulse', '/pulse/', '/pulse.html'})


def _login_for_terminal(query):
    """Whether ?next= in /login's query targets a terminal page on this server."""
    parse = globals()['urllib'].parse
    nxt = parse.parse_qs(query).get('next', [''])[0]
    if not nxt or not nxt.startswith('/') or nxt.startswith('//') or '\\' in nxt:
        return False
    if any(ord(c) < 32 or ord(c) == 127 for c in nxt):
        return False
    target = parse.urlsplit(nxt)
    return not target.scheme and not target.netloc and target.path in TERMINAL_PATHS


class Pages:
    """Handler's methods that serve the page's files and the login, and take POST /time, POST /open-at-start, the
    plugin notes, GET and POST /release-notes and POST /restart; Handler holds the rest and its class settings. Handler puts Pages before SimpleHTTPRequestHandler, so
    super() here is SimpleHTTPRequestHandler's, as it was in Handler."""

    def log_message(self, *args):  # request lines would flood dashboard.log
        pass

    def send_response(self, code, message=None):
        self._cache_control = False
        self._csp_sent = False
        super().send_response(code, message)

    def send_header(self, keyword, value):
        low = keyword.lower()
        if low == 'cache-control':
            self._cache_control = True
        elif low == 'content-security-policy':
            self._csp_sent = True
        super().send_header(keyword, value)

    def end_headers(self):
        if not getattr(self, '_cache_control', False):
            self.send_header('Cache-Control', 'no-cache')
        self._cache_control = False
        self.send_header('Vary', 'Accept-Encoding')
        # A POST or PUT can be answered before its body is read (a refused write, /restart's body that is never read): the
        # rest of the body must not be read as the next request, so the connection ends with the reply.
        if self.command in ('POST', 'PUT') and not self.close_connection:
            self.send_header('Connection', 'close')
        tag, self.tag = getattr(self, 'tag', None), None
        if tag:
            self.send_header('ETag', tag)
        csp, self._csp = getattr(self, '_csp', None), None
        csp_sent, self._csp_sent = getattr(self, '_csp_sent', False), False
        if not csp_sent:
            self.send_header('Content-Security-Policy', csp or "frame-ancestors 'none'")
        super().end_headers()

    def resolve_dir(self, path):
        """A directory request: 301 to add a trailing slash, its index file as (path, st), or (None, directory listing)."""
        g = globals()  # os and urllib: the server's, run in this namespace
        os_, parse = g['os'], g['urllib'].parse
        parts = parse.urlsplit(self.path)
        if not parts.path.endswith(('/', '%2f', '%2F')):
            safe_path = '/' + parts.path.lstrip('/')
            if not safe_path.endswith('/'):
                safe_path += '/'
            self.send_response(301)
            self.send_header('Location', parse.urlunsplit(('', '', safe_path, parts[3], parts[4])))
            self.send_header('Content-Length', '0')
            self.end_headers()
            return None, None
        # The folder's index page, as SimpleHTTPRequestHandler picks it (`/` is the Board's index.html): its tag.
        for index in getattr(self, 'index_pages', ('index.html', 'index.htm')):
            cand = os_.path.join(path, index)
            try:
                cand_st = os_.stat(cand)
            except OSError:
                continue
            if stat.S_ISREG(cand_st.st_mode):
                return cand, cand_st
        return None, self.list_directory(path)

    def not_modified(self, st):
        """Sends 304 and returns True when If-None-Match or If-Modified-Since matches the file's tag or mtime."""
        g = globals()  # etag_matches, email and datetime: the server's, run in this namespace
        if g['etag_matches'](self.headers.get('If-None-Match'), self.tag):
            self.send_response(304)
            self.end_headers()
            return True
        since = self.headers.get('If-Modified-Since')
        if not since or 'If-None-Match' in self.headers:
            return False
        try:
            at = g['email'].utils.parsedate_to_datetime(since)
            if int(st.st_mtime) <= (at if at.tzinfo else at.replace(tzinfo=g['datetime'].timezone.utc)).timestamp():
                self.send_response(304)
                self.end_headers()
                return True
        except (TypeError, ValueError, IndexError, OverflowError):
            pass  # a date that does not parse: the whole file, as SimpleHTTPRequestHandler does
        return False

    def send_static(self, path, st, zipped):
        """Sends 200 and returns the body stream for a regular file, gzipped or plain, or 404 on open/read failure."""
        g = globals()  # io, os, etag and gzipped: the server's, run in this namespace
        if zipped:
            try:
                body = g['gzipped'](path, (st.st_mtime_ns, st.st_size, st.st_ino))  # the base part's
            except OSError:
                self.tag = None
                self.send_error(404, 'File not found')
                return None
            self.send_response(200)
            self.send_header('Content-Type', self.guess_type(path))
            self.send_header('Content-Encoding', 'gzip')
            self.send_header('Content-Length', str(len(body)))
            self.send_header('X-Content-Type-Options', 'nosniff')
            self.send_header('Last-Modified', self.date_time_string(st.st_mtime))
            self.end_headers()
            return g['io'].BytesIO(body)
        try:
            f = g['io'].BufferedReader(g['io'].FileIO(path, 'rb'))
        except OSError:
            self.tag = None
            self.send_error(404, 'File not found')
            return None
        try:
            fs = g['os'].fstat(f.fileno())
            self.tag = g['etag'](fs, False)
            self.send_response(200)
            self.send_header('Content-Type', self.guess_type(path))
            self.send_header('Content-Length', str(fs.st_size))
            self.send_header('X-Content-Type-Options', 'nosniff')
            self.send_header('Last-Modified', self.date_time_string(fs.st_mtime))
            self.end_headers()
            return f
        except BaseException:
            f.close()
            raise

    def file_head(self, path=None, st=None):
        """A file of the served folder, as SimpleHTTPRequestHandler serves it, with its ETag; a request whose
        If-None-Match names it is a 304. A script, the stylesheet or a page goes gzip-compressed to a browser that
        accepts it (gzipped: its compressed copy, made when the file changed)."""
        g = globals()  # os and the base part's helpers, run in this namespace
        if path is None:
            path = self.translate_path(self.path)
        if st is None:
            try:
                st = g['os'].stat(path)
            except OSError:
                self.send_error(404, 'File not found')
                return None
        if stat.S_ISDIR(st.st_mode):
            path, st = self.resolve_dir(path)
            if path is None:
                return st
        if path.endswith('/') or not stat.S_ISREG(st.st_mode):
            self.send_error(404, 'File not found')
            return None
        zipped = path.lower().endswith(g['GZIP_TYPES']) and g['accepts_gzip'](self.headers.get('Accept-Encoding'))
        self.tag = g['etag'](st, zipped)
        return None if self.not_modified(st) else self.send_static(path, st, zipped)

    def public(self):
        g = globals()
        return (self.command, _norm_path(g['urllib'].parse.urlsplit(self.path).path)) in g['PUBLIC']

    def authed(self, store=None):
        """The logged-in user's name, or None. A live session (unexpired, of a user still in the store, made under that
        user's current epoch, and its device, if any, still trusted) or a trusted device cookie that has not outlived
        DEVICE_TTL; with neither, LOCAL for a request from this device (this_device). The store is looked at per request
        (read_store parses it again once its file changed), so a revoke, a new password, a role change, a removed user
        or the setting turned off takes effect on the next
        one; store, as change_store holds it, checks again under its lock. Only a call that reads the store itself
        records a trusted device's use (device_used takes that lock, so a store passed in may be held under it).
        self.login_device is then the id of the trusted device it let in by, or None (GET /me and /users mark it)."""
        touch = store is None
        store = read_store() if store is None else store
        users, now = users_of(store), time.time()
        self.login_device = None

        def used(name, device):
            self.login_device = device
            if touch and now - (stamp_time(devices_of(users[name])[device].get('used')) or 0) >= DEVICE_USED_EVERY:
                device_used(name, device, now)
            return name
        jar = own_cookies(self.headers.get('Cookie', ''))
        if 'pp_session' in jar:
            s = SESSIONS.get(sha(jar['pp_session']))
            if globals()['session_ok'](s, users, now):  # the auth part's
                return s['user'] if s['device'] is None else used(s['user'], s['device'])
        if 'pp_device' in jar:
            h = sha(jar['pp_device'])
            for name, u in users.items():
                for i, d in devices_of(u).items():
                    if isinstance(d, dict) and d.get('sha') == h and device_ok(d, now):
                        return used(name, i)
        return LOCAL if self.this_device(store) else None

    def this_device(self, store):
        """Whether the request is from the machine the Board runs on, with "No login on this device" on: the
        connection's own peer, from the socket (never a header such as X-Forwarded-For), is a loopback address, and the
        Host is localhost or a loopback address on this server's port, so a name another site points at this machine
        (DNS rebinding) never gets its page in through the owner's browser."""
        if not no_login_here(store):
            return False
        return globals()['term_is_loopback'](
            self.client_address[0],
            self.headers.get('Host', ''),
            self.server.server_address[1],
        )

    def send_head(self):
        parse = globals()['urllib'].parse  # the server's import: this part runs in its namespace
        asked = parse.urlsplit(self.path)
        path = _norm_path(asked.path)
        if path in TERMINAL_PATHS or path in PULSE_PATHS:
            self._csp = "frame-ancestors 'self'"
        else:
            self._csp = "frame-ancestors 'none'"
        if self.public() and path == '/setup':
            return self.own_text('/setup', 'text/html; charset=utf-8', globals()['SETUP_PAGE'])  # the base part's
        if path in LOGIN_PATHS and self.authed() not in (None, globals()['LOCAL']):
            # A live session (or a trusted device not re-authenticating for /terminal) needs no login.
            g = globals()
            jar = g['own_cookies'](self.headers.get('Cookie', ''))
            live = g['_term_live_caller_session'](jar, g['read_store'](), g['time'].time())[0] is not None
            if live or not _login_for_terminal(asked.query):
                self.send_response(302)
                self.send_header('Location', '/')
                self.send_header('Content-Length', '0')
                self.end_headers()
                return None
        if self.public():
            self.path = '/login.html'
            return self.file_head()
        if path in LOGIN_FILES:
            return self.file_head()
        if not self.authed():
            # The address asked for goes with the login (next=: its path and query; the browser keeps its anchor), so
            # signing in opens it, not the Board's start (login.js backTo()).
            where = asked.path + (f'?{asked.query}' if asked.query else '')
            self.send_response(302)
            self.send_header('Location', '/login' if where == '/' else '/login?' + parse.urlencode({'next': where}))
            self.send_header('Content-Length', '0')
            self.end_headers()
            return None
        return self.send_authed_head(asked, path)

    def send_authed_head(self, asked, path):
        if path in ('/pulse', '/pulse/'):
            self.path = asked._replace(path='/pulse.html').geturl()
        elif path in ('/terminal', '/terminal/'):
            self.path = asked._replace(path='/terminal.html').geturl()
        if path in globals()['BUNDLE_ROUTES']:
            return globals()['serve_bundle'](self, path)
        if path in ('/', '/index.html'):
            handled, stream = globals()['serve_bundled_index'](self)
            if handled:
                return stream
        if path == '/open.json':
            target = self.translate_path(self.path)
            try:
                st = globals()['os'].stat(target)
            except OSError:
                st = None
            if st is None or not stat.S_ISREG(st.st_mode):
                # No Open at start set yet (set_open_at_start writes the file): the default, On, as board_open reads a
                # missing file, so the page's read of it on each load is not a 404.
                return self.own_text('/open.json', 'application/json', globals()['json'].dumps({'openAtStart': True}).encode())
            return self.file_head(target, st)
        return self.send_error(404) if globals()['retired_page'](self) else self.file_head()  # the auth part's

    def own_text(self, name, ctype, body):
        """send_head()'s 200 of the server's own text body, of no file of the served folder (reply_head(), its
        compressed copy kept under name). The body goes back to send_head()'s caller, which sends it to a GET and not
        to a HEAD."""
        return globals()['io'].BytesIO(self.reply_head(200, ctype, body, kept=(name, 0)))  # one text: no file's version

    def reply_head(self, code, ctype, body, headers=None, kept=None):
        """A reply's status and headers for the bytes body, with its Content-Length, so the connection is kept for the
        next request; gzip-compressed for a client that accepts it. kept, a (path, version) pair or a compress(body)
        callable, keeps the compressed copy for the next reply of that version (gzipped). It returns the body to send:
        its caller writes it or not (own_text(), send_json())."""
        g = globals()  # accepts_gzip and gzipped: the base part's, as this part runs in the server's namespace
        if g['accepts_gzip'](self.headers.get('Accept-Encoding')):
            body = kept(body) if callable(kept) else g['gzipped'](*(kept or (None, None)), body)
            headers = {**(headers or {}), 'Content-Encoding': 'gzip'}
        self.send_response(code)
        self.send_header('Content-Type', ctype)
        self.send_header('Content-Length', str(len(body)))
        for k, v in (headers or {}).items():
            self.send_header(k, v)
        self.end_headers()
        return body

    def own_origin(self):
        """Whether Origin and Host match this server's own page (on this server's port, or the active enrolled
        terminal origin): shared by own_page() and WebSocket upgrades."""
        return own_origin_ok(self.headers.get('Origin'), self.headers.get('Host', ''), self.server.server_address[1])

    def own_page(self):
        """Whether a write comes from this server's own page. A JSON content type makes a browser ask first (a
        preflight this server never answers), so another site's page cannot send it from the owner's browser; the Origin
        must be this page's; and the Host must be an allowed name on this server's port, or the active enrolled terminal
        origin (stopping DNS rebinding, which gives another site's page a matching Origin)."""
        return self.headers.get('Content-Type') == 'application/json' and self.own_origin()

    def reply(self, code, text, headers=None):
        body = text.encode()
        self.send_response(code)
        self.send_header('Content-Type', 'text/plain; charset=utf-8')
        self.send_header('Content-Length', str(len(body)))
        for k, v in (headers or {}).items():
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(body)

    def login(self):
        """POST /login {user, password, trust, label}, then, for a user with MFA on, POST /login {code} with the
        pp_mfa cookie the first step set (202). The lockout check, each compare and the failure record happen under
        one lock; no password, code or token reaches a log or a reply body."""
        if not self.own_page():
            return self.send_error(403)
        length = self.headers.get('Content-Length', '')
        if not length.isdigit() or int(length) > MAX_LOGIN_BODY:
            return self.send_error(413)
        try:
            body = json.loads(self.rfile.read(int(length)))
        except ValueError:
            return self.send_error(400)
        if isinstance(body, dict) and set(body) == {'code'}:
            return self.login_code(body['code'])
        label = body.get('label', '') if isinstance(body, dict) else None
        # The device name is optional: the login page sends '' when it is left blank (login_with_no_device_name).
        if not (isinstance(body, dict) and isinstance(body.get('user'), str) and isinstance(body.get('password'), str)
                and isinstance(body.get('trust'), bool) and isinstance(label, str) and len(label) <= 40
                and (label == '' or label.isprintable())):
            return self.send_error(400)
        with LOGIN:
            now = time.time()
            store = read_store()
            if not any(u.get('hash') for u in users_of(store).values()):
                return self.reply(503, NO_PASSWORD)
            if now < LOCKED[0]:
                return self.reply(429, 'too many failed logins: try again in 15 minutes')
            if not password_ok(store, body['user'], body['password']):
                return self.failed('wrong user or password', now)
            name = body['user']
            epoch = store['users'][name].get('epoch')
            if store['users'][name].get('mfa'):
                # The failures are not cleared: a password alone must not reset the count against the code.
                token = secrets.token_urlsafe(32)
                for k in [k for k, v in MFA_PENDING.items() if v['exp'] <= now]:
                    del MFA_PENDING[k]
                MFA_PENDING[sha(token)] = {'user': name, 'epoch': epoch, 'trust': body['trust'], 'label': label, 'exp': now + MFA_TTL}
                return self.reply(202, 'enter the code from your authenticator app', {'Set-Cookie': cookie('pp_mfa', token, MFA_TTL)})
            FAILS.clear()
            cookies = start_session(name, epoch, body['trust'], label, now, False,
                                    own_cookies(self.headers.get('Cookie', '')).get('pp_device'))
        if cookies is None:
            return self.reply(401, 'your login changed: log in again')
        self.logged_in(cookies)

    def failed(self, text, now):
        """A failed password or code: counted toward the lockout (under LOGIN); the reply is 401 text."""
        globals()['record_login_failure'](now)  # the auth part's
        return self.reply(401, text)

    def login_code(self, code):
        """The code step: the login the pp_mfa cookie names, if it has not expired, ends in a session when code is the
        user's TOTP code or one of their recovery codes (mfa_passes)."""
        if not globals()['mfa_code_ok'](code):  # the auth part's
            return self.send_error(400)
        jar = own_cookies(self.headers.get('Cookie', ''))
        key = sha(jar['pp_mfa']) if 'pp_mfa' in jar else None
        with LOGIN:
            now = time.time()
            if now < LOCKED[0]:
                return self.reply(429, 'too many failed logins: try again in 15 minutes')
            p = MFA_PENDING.get(key)
            if p is None or now >= p['exp']:
                MFA_PENDING.pop(key, None)
                return self.reply(401, 'the code step has expired: log in again')

            def check(s):
                u = users_of(s).get(p['user'])
                if u is None or u.get('epoch') != p['epoch']:
                    return None
                return mfa_passes(u, code, now)
            ok = change_store(check)
            if ok is None:
                del MFA_PENDING[key]
                return self.reply(401, 'the password changed: log in again')
            if not ok:
                return self.failed('wrong code', now)
            del MFA_PENDING[key]
            FAILS.clear()
            cookies = start_session(p['user'], p['epoch'], p['trust'], p['label'], now, True, jar.get('pp_device'))
        if cookies is None:
            return self.reply(401, 'the password changed: log in again')
        self.logged_in(cookies + [cookie('pp_mfa', '', 0)])

    def logged_in(self, cookies):
        self.send_response(200)
        self.send_header('Content-Type', 'text/plain; charset=utf-8')
        self.send_header('Content-Length', '2')
        for c in cookies:
            self.send_header('Set-Cookie', c)
        self.end_headers()
        self.wfile.write(b'ok')

    def set_time(self):
        """POST /time {time}: the Board's Time setting (12-hour or 24-hour), as a browser last sent it: on each change, and
        on opening the Board (app.js sendKeptTime, TIME_SENT_KEY): a change whose send failed is sent again as a change,
        {time}, whatever its value; else a Time that is not the default is sent once per browser as
        {time, first: true}. That first send is kept only when no time.json is here yet, else refused with
        409, so a Time set since, maybe in another browser, stands. The file is linked into place, which fails when
        one is there, so no Time sent between the check and the write is overwritten.
        Same checks and order as /answer. It is written whole to time.json in the served folder, where the /units
        pane on this machine reads it (hooks/units.tsx readTime). It and open.json (set_open_at_start) are the only
        files this server writes there."""
        if not self.own_page():
            return self.send_error(403)
        user = self.authed()
        if not user:
            return self.reply(401, 'log in to set the time')
        body = self.json_body(MAX_TIME_BODY)
        if body is None:
            return None
        if set(body) - {'first'} != {'time'} or body['time'] not in ('12-hour', '24-hour') or body.get('first', True) is not True:
            return self.send_error(400)
        first = 'first' in body
        tmp = os.path.join(self.directory, '.time.json.%d' % threading.get_ident())
        try:
            with open(tmp, 'w') as f:
                json.dump({'time': body['time']}, f)
            os.chmod(tmp, 0o644)
            # os is the base part's, run in this namespace: globals() names it where a linter reads this file alone.
            fs = globals()['os']
            kept = fs.path.join(self.directory, 'time.json')
            if first:
                try:
                    fs.link(tmp, kept)
                except FileExistsError:
                    fs.remove(tmp)
                    return self.reply(409, 'a Time is kept already')
                fs.remove(tmp)
            else:
                fs.replace(tmp, kept)
        except OSError as e:
            try:
                os.remove(tmp)  # each thread names its own: one left behind would never be replaced
            except OSError:
                pass
            return self.reply(500, 'the Time could not be kept: %s' % e.strerror)
        print('dashboard: Time set to %s by %s from %s' % (body['time'], user, self.client_address[0]), file=sys.stderr, flush=True)
        self.reply(200, 'kept')

    def set_open_at_start(self):
        """POST /open-at-start {openAtStart: true|false}: the Board's Open at start choice in Customize. It is written
        whole to open.json in the served folder, beside time.json, where board_open (conveyor/guards/lib/board-open.sh)
        reads it before it opens the Board at a session's start, and the page reads it back when it loads. Same checks
        and order as /time; any other body is refused (400)."""
        # The base part's names, run in this namespace: globals() names them where a linter reads this file alone.
        os, json, sys, threading, limit = (globals()[n] for n in ('os', 'json', 'sys', 'threading', 'MAX_OPEN_BODY'))
        if not self.own_page():
            return self.send_error(403)
        user = self.authed()
        if not user:
            return self.reply(401, 'log in to set Open at start')
        body = self.json_body(limit)
        if body is None:
            return None
        # isinstance, not a test of the value: 0 and 1 equal False and True, and board_open reads only a JSON false.
        if set(body) != {'openAtStart'} or not isinstance(body['openAtStart'], bool):
            return self.send_error(400)
        on = body['openAtStart']
        tmp = os.path.join(self.directory, f'.open.json.{threading.get_ident()}')
        try:
            with open(tmp, 'w') as f:
                json.dump({'openAtStart': on}, f)
            os.chmod(tmp, 0o644)
            os.replace(tmp, os.path.join(self.directory, 'open.json'))
        except OSError as e:
            try:
                os.remove(tmp)  # each thread names its own: one left behind would never be replaced
            except OSError:
                pass
            return self.reply(500, f'Open at start could not be kept: {e.strerror}')
        print(f"dashboard: Open at start set to {'on' if on else 'off'} by {user} from {self.client_address[0]}", file=sys.stderr, flush=True)
        self.reply(200, 'kept')

    def plugin_note(self, act):
        """POST /plugin-dismiss, /plugin-preview or /plugin-file, each {file, line}, /plugin-file with {title, body} too:
        one note of the Plugin problems pane. file must be a plugin-bugs.md the Board read (the Health part of data.js names it), so no other
        file can be read or written; line is the note, whole. Same checks and order as /answer: the login again once the body is in (401).
        dismiss removes the first line of file that is line, and with a filed price note's line the note of that model
        it was filed from too; every other line stays; nothing is filed and gh is not run. preview answers the
        issue the note proposes as JSON {title, body, repo} (note_issue(), plugin_repo()) and writes nothing. file files the issue the owner
        confirmed, with its edited title and body: conveyor/privacy/check.sh first, where a hit files nothing and the reply names each hit
        (422); then the issue is created on the repository .claude-plugin/plugin.json names, through conveyor.sh gh-write (the engine's
        privacy gate, gh_write(), lib/issues.sh) run on this machine's checkout (board_main()); only once gh answers the new issue's link is
        the note removed, as dismiss removes it, and the reply is that link (or note_remove()'s 502). A failed gh call leaves the note and
        the reply is gh's error (502). A note that names the issue it was filed as (NOTE_FILED) is neither previewed nor filed (409), nor is
        a price note whose model a filed line of the file names; a filed line can be dismissed, and takes that model's price note with it."""
        if not self.own_page():
            return self.send_error(403)
        user = self.authed()
        if not user:
            return self.reply(401, 'log in to %s a note' % act)
        body = self.json_body(MAX_FILE_BODY if act == 'file' else MAX_DISMISS_BODY)
        if body is None:
            return None
        if set(body) != ({'file', 'line', 'title', 'body'} if act == 'file' else {'file', 'line'}) \
                or not all(isinstance(body[k], str) for k in body) \
                or not body['line'].startswith('- ') or '\n' in body['line'] or '\r' in body['line']:
            return self.send_error(400)
        if act == 'file' and (not body['title'].strip() or '\n' in body['title'] or '\r' in body['title']):
            return self.send_error(400)
        if self.authed() != user:  # a logout, revoke or removal while the body was on its way
            return self.reply(401, f'log in to {act} a note')
        try:
            with open(os.path.join(self.directory, 'data.js'), encoding='utf-8') as f:
                text = f.read()
            bugs = json.loads(text[text.index('{'):text.rindex('}') + 1])['panels']['health']['data']['pluginBugs']
            files = {b['file'] for b in bugs if isinstance(b, dict) and isinstance(b.get('file'), str)}
            repos = [b['repo'] for b in bugs if isinstance(b, dict) and b.get('file') == body['file'] and isinstance(b.get('repo'), str)]  # its records (a Foreman's group)
        except (OSError, ValueError, KeyError, TypeError):
            files, repos = set(), []
        path = body['file']
        if path not in files:
            return self.reply(409, 'the Board did not read plugin problems from that file; nothing was changed')
        if act == 'preview':
            return self.note_act(act, body, path, user, repos)
        # One File or Dismiss of the note at a time, from the check that it is there, through gh's filing, to its
        # removal: the server answers each request on a thread of its own, so a second tab's File of the note waits,
        # then finds it gone (409), so it is filed once. The hold is the note's alone (a slow filing holds up no other
        # note), and goes with its last user (take_hold(), free_hold()). It is this process's own (serve takes no part
        # in it): a gh call can take GH_LIMIT, and noprice.lock, which serve's appends wait on, is held only for the removal.
        key = ('note', path, body['line'])
        hold = take_hold(key)
        try:
            with hold[0]:
                return self.note_act(act, body, path, user, repos)
        finally:
            free_hold(key, hold)

    def note_act(self, act, body, path, user, repos):
        """plugin_note()'s work on the note line body['line'] of path, checked already; a File or Dismiss runs it under the note's hold."""
        try:
            with open(path, encoding='utf-8') as f:
                lines = [x.rstrip('\n') for x in f]
        except (OSError, ValueError) as e:  # ValueError: a file that is not UTF-8
            return self.reply(500, 'the note could not be read: %s' % (getattr(e, 'strerror', None) or e))
        if body['line'] not in lines:
            return self.reply(409, 'that note is no longer in the file; nothing was changed')
        if act != 'dismiss' and NOTE_FILED.search(body['line']):
            return self.reply(409, 'that note names the issue it was filed as; nothing was filed')
        # Outside the plugin's own repository stop.sh adds a filed line as a row and keeps the price note: a page that
        # still shows the note (a preview open from before) must not file the model's note a second time.
        model = price_model(body['line'])
        if act != 'dismiss' and model and any(is_filed(x) and price_model(x) == model for x in lines):
            return self.reply(409, 'a line of the file names the issue this note was filed as; nothing was filed')
        if act == 'preview':
            try:
                repo = plugin_repo()
            except ValueError as e:
                return self.reply(500, 'the note cannot be filed: %s' % e)
            title, text = note_issue(body['line'])
            return self.json_reply(200, {'title': title, 'body': text, 'repo': repo})
        url = None
        if act == 'file':
            url = self.note_file(body, user)
            if not url:
                return None  # note_file() replied why nothing was filed
        return self.note_remove(body, path, url, user, repos)

    def note_file(self, body, user):
        """note_act()'s filing of the issue body names: the new issue's link, or None once it has replied why nothing
        was filed."""
        # The base and control parts' names, run in this namespace: globals() names them where a linter reads this file alone.
        os, re, subprocess, sys, plugin_repo, privacy_hits, board_main, PLUGIN_ROOT, GH_LIMIT = (globals()[n] for n in (
            'os', 're', 'subprocess', 'sys', 'plugin_repo', 'privacy_hits', 'board_main', 'PLUGIN_ROOT', 'GH_LIMIT'))
        try:
            repo, hits = plugin_repo(), privacy_hits(body['title'], body['body'])
        except ValueError as e:
            return self.reply(500, f'nothing was filed: {e}')
        if hits:
            return self.reply(422, 'nothing was filed: the privacy check found ' + '; '.join(hits))
        try:
            main = board_main()
        except ValueError as e:
            return self.reply(500, f'nothing was filed: {e}')
        try:
            r = subprocess.run(['bash', os.path.join(PLUGIN_ROOT, 'conveyor', 'conveyor.sh'), 'gh-write', 'issue', 'create',
                                '--repo', repo, '--title', body['title'], '--body-file', '-'],
                               cwd=main, env=dict(os.environ, CONVEYOR_MAIN=main), input=body['body'],
                               capture_output=True, text=True, timeout=GH_LIMIT)
        except (OSError, subprocess.SubprocessError) as e:
            return self.reply(502, f"nothing was filed: the issue could not be created: {getattr(e, 'strerror', None) or e}")
        url = next((x for x in reversed(r.stdout.split())
                    if re.fullmatch(rf'https://github\.com/{re.escape(repo)}/issues/[0-9]+', x, re.I)), None)
        if r.returncode or not url:
            said = (r.stderr.strip() or r.stdout.strip() or f'exit {r.returncode}').splitlines()[-1]
            return self.reply(502, f'nothing was filed: the issue could not be created: {said}')
        print(f'dashboard: plugin problem filed as {url} by {user} from {self.client_address[0]}', file=sys.stderr, flush=True)
        return url

    def note_remove(self, body, path, url, user, repos):
        """note_act()'s removal of line body['line'] from path, dismissed or filed as url, then note_drop_far()'s (its failure: 502 "<what> here, but <why>")."""
        # Read again: gh may have taken a while, and the Foreman may have noted another problem since. The read, the
        # edit and the replace hold the lock serve's price notes are appended under (noprice(), lib/control.sh:
        # noprice.lock beside the file), so a note appended meanwhile is not lost under the Board's older copy.
        tmp = '%s.dismiss.%d' % (path, threading.get_ident())
        lock = None
        try:
            lock = notes_lock(path)
            # fcntl is the base part's, run in this namespace: globals() names it where a linter reads this file alone.
            globals()['fcntl'].flock(lock, globals()['fcntl'].LOCK_EX)
            with open(path, encoding='utf-8') as f:
                lines = f.read().splitlines(keepends=True)
            at = next((i for i, x in enumerate(lines) if x.rstrip('\n') == body['line']), None)
            if at is None:  # filed, then dismissed from another page meanwhile: the issue is still the reply
                return self.reply(200, url) if url else self.reply(409, 'that note is no longer in the file; nothing was changed')
            # A filed line of a price note is dismissed with the note it was filed from, which stop.sh keeps beside it
            # outside the plugin's own repository: left, the note would show again with File on GitHub. The model
            # stays on noprice-noted, so serve does not note it again.
            model = price_model(body['line']) if is_filed(body['line']) else None
            lines = [x for i, x in enumerate(lines) if i != at and not (
                model and price_model(x) == model and not is_filed(x))]
            with open(tmp, 'w', encoding='utf-8') as f:
                f.writelines(lines)
            os.chmod(tmp, os.stat(path).st_mode & 0o7777)
            os.replace(tmp, path)
        except (OSError, ValueError) as e:  # ValueError: a file that is not UTF-8
            try:
                os.remove(tmp)
            except OSError:
                pass
            return self.reply(500, '%sthe note could not be removed: %s' % (
                'filed as %s, but ' % url if url else '', getattr(e, 'strerror', None) or e))
        finally:
            if lock:
                lock.close()  # and with it the lock
        far = self.note_drop_far(body['line'], repos)
        if not url:
            print(f'dashboard: plugin problem dismissed by {user} from {self.client_address[0]} in {path}', file=globals()['sys'].stderr, flush=True)
        return self.reply(*((502, f'filed as {url} and removed here, but {far}' if url else f'dismissed here, but {far}') if far else (200, url or 'dismissed')))

    def note_drop_far(self, line, repos):
        """`conveyor.sh foreman note-drop` of line on the build machine (whose copy repeatnotesigs() counts) as each record of repos (a Board
        file's projects can be Foremen of their own there, and its copy does not say whose the line is) in the host file, over control
        actions' ssh path (host_argv()). No ssh target (one machine) runs nothing. None, or why it failed."""
        g = globals()  # the base and control parts' names, run in this namespace
        try:
            host, target, engine, records = g['conveyor_host']()
        except ValueError:  # a host file that does not read names no target (each control action shows its error)
            return None
        why = [f"conveyor/host.json has no record {r}, so {host} still has the note" for r in repos or ['of this note'] if r not in records]
        for record in dict.fromkeys(records[r] for r in repos if r in records) if target else ():  # one run a checkout
            try:  # an empty stdin, so ssh reads nothing of this server's own
                run = g['run_script'](g['host_argv'](target, g['control_script']('foreman', ['note-drop', line], engine, None, record)), g['control_timeout']('foreman'), stdin='')
            except (g['subprocess'].SubprocessError, OSError) as e:  # a timeout: it may have run, and the next would wait as long
                return '; '.join(why + [f'{host} may still have the note: {getattr(e, "strerror", None) or e}'])
            why += [f'{host} still has the note: ' + ('it did not answer' if run.returncode == 255 else (run.stderr.strip().splitlines() or [f'exit {run.returncode}'])[-1])] if run.returncode else []
        return target and '; '.join(dict.fromkeys(why)) or None  # each reason once

    def notes_on_host(self, repo, version, text=None):
        """notes_script() for the host file's record repo, run on the Conveyor host: a save when text is given (on the
        script's stdin), else a read. (None, its run), or (the HTTP code and text of the answer, None)."""
        try:
            host, target, engine, records = globals()['conveyor_host']()  # the control part's, run in this namespace
        except ValueError as e:
            return (503, str(e)), None
        if repo not in records:
            return (409, f'conveyor/host.json has no record {repo}; nothing read or saved'), None
        script = notes_script(engine, records[repo], version, text is not None)
        try:  # a read gets an empty stdin, so ssh reads nothing of this server's own
            run = globals()['run_script'](globals()['host_argv'](target, script), globals()['NOTES_LIMIT'], stdin='' if text is None else text)
        except globals()['subprocess'].TimeoutExpired:
            return (504, f'{host} did not finish in time; the notes may or may not have been saved'), None
        except OSError as e:
            return (500, f'could not start the command on {host}: {e}'), None
        if run.returncode == 255 and target is not None:
            return (502, f'{host} did not answer'), None
        if run.returncode not in (0, 3):  # 3: saved, and the style check did not run (notes_script())
            return (409, (run.stderr.strip().splitlines() or [f'{host} refused it (exit {run.returncode})'])[-1]), None
        return None, run

    def release_notes(self):
        """GET /release-notes?repo=<repo>&version=<X.Y.Z>: a version's release notes for the Release panel's
        #release-notes part, read afresh on the Conveyor host (notes_script()): {source, text}, source draft (the file
        in the state folder), main (docs/releases/<version>.md on main, with no draft) or none (text empty). 400 for a
        repo or version of another shape."""
        if not self.authed():
            return self.reply(401, 'log in to see the release notes')
        q = globals()['urllib'].parse.parse_qs(globals()['urllib'].parse.urlsplit(self.path).query)
        repo, version = (q.get('repo') or [''])[0], (q.get('version') or [''])[0]
        if not globals()['REPO'].fullmatch(repo) or not globals()['VERSION'].fullmatch(version):
            return self.reply(400, 'no repo or version of the shape the Board names')
        err, run = self.notes_on_host(repo, version)
        if err:
            return self.reply(*err)
        source, _, text = run.stdout.partition('\n')
        if source not in ('draft', 'main', 'none'):
            return self.reply(502, 'the host gave no release notes')
        return self.json_reply(200, {'source': source, 'text': text if source != 'none' else ''})

    def save_release_notes(self):
        """POST /release-notes {repo, version, text}: the Release panel's Save of a version's release notes. Same
        checks and order as /answer. The text (line ends made \\n, with one at its end) replaces release/<version>.md in
        the state folder on the Conveyor host whole: the one file `release` writes into its release commit
        (notes_script()). Text with no letter or digit is refused (400): it would leave the version with no notes. The
        release notes style check runs on each save and never refuses it: {findings: [its lines], checked: false when
        it did not run}."""
        if not self.own_page():
            return self.send_error(403)
        user = self.authed()
        if not user:
            return self.reply(401, 'log in to save the release notes')
        body = self.json_body(globals()['MAX_NOTES_BODY'])
        if body is None:
            return None
        if set(body) != {'repo', 'version', 'text'} or not all(isinstance(body[k], str) for k in body) \
                or not globals()['REPO'].fullmatch(body['repo']) or not globals()['VERSION'].fullmatch(body['version']) or '\0' in body['text']:
            return self.send_error(400)
        text = body['text'].replace('\r\n', '\n').replace('\r', '\n')
        if not any(c.isalnum() for c in text):
            return self.reply(400, 'the release notes are empty; nothing saved')
        if self.authed() != user:  # a logout, revoke or removal while the body was on its way
            return self.reply(401, 'log in to save the release notes')
        err, run = self.notes_on_host(body['repo'], body['version'], text if text.endswith('\n') else text + '\n')
        if err:
            return self.reply(*err)
        print(f"dashboard: release notes {body['version']} of {body['repo']} saved by {user} from {self.client_address[0]}", file=globals()['sys'].stderr, flush=True)
        return self.json_reply(200, {'findings': [x for x in run.stdout.splitlines() if x.strip()], 'checked': run.returncode == 0})

    def restart_collector(self):
        """POST /restart: restarts the collector job through dashboard.sh --restart, which kills this server
        too. Same checks and order as /answer; no body is read and the command is fixed. The reply goes out before
        the command, so each failure of it is logged here, where the page cannot show it."""
        if not self.own_page():
            return self.send_error(403)
        user = self.authed()
        if not user:
            return self.reply(401, 'log in to restart')
        stamp = os.path.join(os.path.dirname(AUTH), 'dashboard-restart-at')
        try:
            if time.time() - os.stat(stamp).st_mtime < RESTART_COOLDOWN:
                return self.reply(429, 'restarted under a minute ago')
        except OSError:
            pass  # no stamp yet
        try:
            open(stamp, 'w').close()
        except OSError:
            return self.reply(500, 'could not write the restart cooldown; not restarting')
        now = datetime.datetime.now(datetime.timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')
        print('dashboard: restart requested by %s from %s at %s' % (user, self.client_address[0], now), file=sys.stderr, flush=True)
        self.reply(202, 'restarting')
        self.wfile.flush()
        try:
            run = run_script(['bash', os.path.join(HERE, 'dashboard.sh'), '--restart'], 30)
            if run.returncode != 0:
                why = (run.stderr.strip().splitlines() or ['no message'])[0]
                print('dashboard: restart FAILED (exit %d): %s' % (run.returncode, why), file=sys.stderr, flush=True)
        except subprocess.TimeoutExpired:
            print('dashboard: restart FAILED: dashboard.sh --restart did not finish in 30 s', file=sys.stderr, flush=True)
        except OSError as e:
            print('dashboard: restart FAILED: could not start dashboard.sh: %s' % e, file=sys.stderr, flush=True)

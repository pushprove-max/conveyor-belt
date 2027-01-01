# SPDX-License-Identifier: Apache-2.0
"""The shared harness of the dashboard-handlers*.test.py files: dashboard_server.py's request handler run in this
process, one request at a time, over in-memory streams. No port is bound and nothing waits on a clock: a request is
the bytes a browser sends, the reply is the bytes the handler writes, read back as an HTTP response.

The server reads its folders from the environment when it loads, so this module sets them first, to a temporary
folder of its own: HOME, XDG_CONFIG_HOME (the host file), the login store (CONVEYOR_DASHBOARD_AUTH), the ruling log,
CONVEYOR_MAIN and PATH, whose first folder holds the stubs a case writes. fresh() gives each case an empty state: the
store with max (admin) alone, no session, no lockout, the served folder as dashboard.sh copies it.

dashboard_server.py needs the Board's own virtualenv (pyotp, segno, cryptography; `conveyor.sh setup` fills it), as
dashboard-server.test.sh runs the server on it: a python3 without them runs the file again on that virtualenv."""
import atexit
import contextlib
import http.client
import importlib.util
import io
import json
import os
import shutil
import sys
import tempfile
import time
import types
from unittest.mock import patch

try:
    import cryptography  # noqa: F401
    import pyotp
    import segno  # noqa: F401
except ImportError:
    _venv = os.path.join(os.environ.get('XDG_DATA_HOME') or os.path.expanduser('~/.local/share'), 'conveyor', 'board-venv', 'bin', 'python3')
    if os.environ.get('CONVEYOR_HANDLERS_VENV') or not os.access(_venv, os.X_OK):
        sys.exit(f"FAIL: the Board's virtualenv {_venv} lacks pyotp, segno or cryptography: run conveyor.sh setup")
    os.environ['CONVEYOR_HANDLERS_VENV'] = _venv
    os.execv(_venv, [_venv] + sys.argv)

__all__ = ['pyotp']  # the MFA cases' authenticator app, imported here, after the virtualenv check
HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPTS = os.path.dirname(HERE)
ROOT = os.path.dirname(os.path.dirname(SCRIPTS))
VIEW = os.path.join(ROOT, '.claude', 'dashboard')
PW = 'correct horse battery'
J = 'application/json'
ASKED = '2026-10-18T12:00:00Z'
PORT = 8443  # the port the handler's server says it listens on; nothing is bound to it
H = f'127.0.0.1:{PORT}'
U = 'https://' + H

TOP = os.path.realpath(tempfile.mkdtemp(prefix='dashboard-handlers.'))
# Keep browser daemon Unix socket paths short (< 104 bytes for macOS/Linux sun_path limits).
BR_DIR = os.path.realpath(tempfile.mkdtemp(prefix='cb.', dir='/tmp'))
T, M, A = os.path.join(TOP, 't'), os.path.join(TOP, 'm'), os.path.join(TOP, 'a')
OUT, F, BIN = os.path.join(T, 'out'), os.path.join(M, 'fake'), os.path.join(M, 'bin')
AUTH, AU = os.path.join(A, 'dashboard-auth.json'), os.path.join(A, 'dashboard-audit.jsonl')
RULINGS = os.path.join(M, 'rulings.jsonl')
L = os.path.join(M, 'ledgers', 'sample', 'decisions.jsonl')
L2 = os.path.join(M, 'ledgers', 'widgetshop', 'decisions.jsonl')
_ENV = dict(os.environ)
os.environ.update(HOME=os.path.join(M, 'home'), XDG_CONFIG_HOME=os.path.join(M, 'config'), CONVEYOR_DASHBOARD_AUTH=AUTH,
                  CONVEYOR_MAIN=M, CONVEYOR_RULING_LOG=RULINGS, CONVEYOR_WORKSPACES=os.path.join(M, 'ws'),
                  CONVEYOR_SCRATCH=os.path.join(M, 'scratch'), CONVEYOR_TERM_SOCKET_DIR=os.path.join(M, 'term-sock'),
                  CB_BROWSER_STATE_DIR=BR_DIR,
                  CB_BROWSER_PROFILES_DIR=os.path.join(M, 'browser-profiles'),
                  PATH=BIN + os.pathsep + os.environ.get('PATH', ''))
for _k in ('CONVEYOR_DASHBOARD_DIR', 'CONVEYOR_LEDGER', 'CONVEYOR_HOST_OS', 'CONVEYOR_FOREMAN', 'CLAUDE_CODE_SESSION_ID',
           'CLAUDE_CONFIG_DIR', 'CONVEYOR_TERM_SOCKET', 'CONVEYOR_TERM_CONFIG', 'CONVEYOR_TERM_TMUX_BIN'):
    os.environ.pop(_k, None)


def _end():
    sock = ds._term_browser.browser_control_socket()
    if os.path.exists(sock):
        with contextlib.suppress(OSError):
            import socket as _sock
            c = _sock.socket(_sock.AF_UNIX, _sock.SOCK_STREAM)
            c.settimeout(1.0)
            c.connect(sock)
            c.sendall(b'POST /shutdown HTTP/1.1\r\nHost: localhost\r\nX-Conveyor-Browser: 1\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}')
            c.close()
    os.environ.clear()
    os.environ.update(_ENV)
    for d, _, files in os.walk(TOP):
        for p in [d] + [os.path.join(d, f) for f in files]:
            with contextlib.suppress(OSError):
                os.chmod(p, 0o700)
    shutil.rmtree(TOP, ignore_errors=True)
    shutil.rmtree(BR_DIR, ignore_errors=True)


atexit.register(_end)

_spec = importlib.util.spec_from_file_location('dashboard_server', os.path.join(SCRIPTS, 'dashboard_server.py'))
ds = importlib.util.module_from_spec(_spec)
sys.modules[_spec.name] = ds
_spec.loader.exec_module(ds)
# Today's scrypt costs about 0.1 s a hash; each case hashes and checks passwords many times. A hash keeps the
# parameters it was made with, so a lower cost here is the same code path at a lower price.
ds.SCRYPT = {'n': 2 ** 4, 'r': 8, 'p': 1}
# Unrelated handler tests should not start the local browser daemon or run remote SSH;
# browser tests patch these directly.
ds._term_browser.reserve_local_browser = lambda *a, **kw: None
ds._term_browser.release_local_browser = lambda *a, **kw: False
ds._term_browser.reserve_remote_browser = lambda *a, **kw: None
ds._term_browser.release_remote_browser = lambda *a, **kw: False
SERVER = types.SimpleNamespace(server_address=('127.0.0.1', PORT))
LOG = io.StringIO()  # the server's log (its stderr) since fresh()


class _Sys:
    """The server's sys, with its stderr (its log) in LOG: the same for every thread, as a parallel case needs, where
    contextlib.redirect_stderr's swap of the process's own stderr is not."""
    stderr = LOG

    def __getattr__(self, name):
        return getattr(sys, name)


ds.sys = _Sys()


class Jar(dict):
    """A browser's cookies for this server, as curl's -b/-c keep them: name -> value."""

    def header(self):
        return '; '.join(f'{k}={v}' for k, v in self.items())

    def take(self, msg):
        for c in msg.get_all('Set-Cookie') or []:
            name, _, rest = c.partition('=')
            value, *attrs = rest.split(';')
            if any(a.strip().lower() == 'max-age=0' for a in attrs):
                self.pop(name, None)
            else:
                self[name] = value

    def only(self, *names):
        return Jar({k: v for k, v in self.items() if k in names})


class Reply:
    def __init__(self, status, headers, body):
        self.status, self.headers, self.body = status, headers, body
        self.text = body.decode('utf-8', 'replace')

    def json(self):
        return json.loads(self.body)

    def __repr__(self):
        return f'{self.status} {self.text[:400]!r}'


class _Sock:
    def __init__(self, data):
        self.data = data

    def makefile(self, *a, **k):
        return io.BytesIO(self.data)


def call(method, path, body=b'', headers=(), jar=None, save=None, client='127.0.0.1'):
    """One request through the handler. headers: (name, value) pairs, sent as given (a Cookie header among them is
    sent as it is); jar: the cookies sent; save: the jar the reply's cookies go into. Returns a Reply."""
    if isinstance(body, (dict, list)):  # as the page's JSON.stringify sends it: compact, UTF-8 (the body limits count it)
        body = json.dumps(body, separators=(',', ':'), ensure_ascii=False)
    if isinstance(body, str):
        body = body.encode()
    head = list(headers)
    if not any(k == 'Host' for k, _ in head):
        head.insert(0, ('Host', H))
    if jar:
        head.append(('Cookie', jar.header()))
    if body or method == 'POST':
        head.append(('Content-Length', str(len(body))))
    raw = (f'{method} {path} HTTP/1.1\r\n' + ''.join(f'{k}: {v}\r\n' for k, v in head) + '\r\n').encode() + body
    h = ds.Handler.__new__(ds.Handler)
    h.server, h.client_address, h.directory, h.request = SERVER, (client, 50000), OUT, None
    h.rfile, h.wfile, h.close_connection = io.BytesIO(raw), io.BytesIO(), True
    h.handle_one_request()
    r = http.client.HTTPResponse(_Sock(h.wfile.getvalue()), method=method)
    r.begin()
    # HTTPResponse treats 101 as bodyless. The upgraded stream starts after its headers.
    reply = Reply(r.status, r.msg, r.fp.read() if r.status == 101 else r.read())
    if save is not None:
        save.take(r.msg)
    return reply


def get(path, jar=None, method='GET', headers=()):
    return call(method, path, headers=headers, jar=jar)


def feed_headers(origin=U, host=H):
    return [('Host', host), ('Origin', origin), ('Connection', 'Upgrade'), ('Upgrade', 'websocket'),
            ('Sec-WebSocket-Version', '13'), ('Sec-WebSocket-Key', 'dGhlIHNhbXBsZSBub25jZQ==')]


def feed_socket(jar, path='/ws/feed', origin=U, host=H):
    # The in-memory request has no peer. The socketpair case exercises control frames.
    with patch.object(ds._feed, 'socket_open', return_value=True):
        return get(path, jar, headers=feed_headers(origin, host))


def feed_messages(reply):
    stream = io.BytesIO(reply.body)
    while opcode := stream.read(1):
        if opcode != b'\x81':
            raise AssertionError(f'expected an unmasked text frame, got {opcode!r}')
        size = stream.read(1)[0]
        if size in (126, 127):
            size = int.from_bytes(stream.read(2 if size == 126 else 8), 'big')
        yield stream.read(size).decode()


def page(origin=U, ctype=J, host=H):
    """The headers of a write the Board's own page sends: its Content-Type, Origin (None: no Origin) and Host."""
    return [('Host', host), ('Content-Type', ctype)] + ([('Origin', origin)] if origin else [])


def post(path, body, jar=None, origin=U, ctype=J, save=None, host=H):
    return call('POST', path, body, page(origin, ctype, host), jar, save)


def as_of(jar):
    """The user a page logged in by jar names in a POST /me or /users (as: GET /me's user and created); with no login
    read (an ended one), the empty user, which the login check refuses first."""
    r = get('/me', jar)
    d = r.json() if r.status == 200 else {}
    return {'user': d.get('user', ''), 'created': d.get('created')}


def login(jar=None, trust=False, label='x', password=PW, user='max', send=None):
    """POST /login as the login page sends it; the cookies go into jar (a new Jar when None). Returns (reply, jar)."""
    jar = Jar() if jar is None else jar
    r = post('/login', {'user': user, 'password': password, 'trust': trust, 'label': label}, jar=send, save=jar)
    return r, jar


def among_foreign(jar):
    """A Cookie header with the jar's Board cookies between other apps' cookies that Python's cookie parser rejects
    (JSON with quotes, a space): a browser sends a host's cookies to every port on it."""
    board = ''.join(f'{k}={v}; ' for k, v in jar.items())
    return [('Cookie', f'x={{"a":1}}; sess=a b; {board}y={{"b":2}}; t=c d')]


def code_with(jar, code, headers=()):
    """The code step of the login in jar; headers in place of the jar's Cookie header when given."""
    return call('POST', '/login', {'code': code}, page() + list(headers), None if headers else jar, jar)


def enable_mfa(user, password=PW):
    """Turn on TOTP MFA for user via the real /me mfa-setup and mfa-on routes; return (secret, jar, recovery)."""
    r, jar = login(password=password, user=user)
    assert r.status == 200, f'login failed for {user}: {r!r}'
    as_user = as_of(jar)
    setup = post('/me', {'action': 'mfa-setup', 'as': as_user}, jar)
    assert setup.status == 200, f'mfa-setup failed: {setup!r}'
    secret = setup.json()['secret']
    step = int(time.time()) // 30
    code = pyotp.TOTP(secret).generate_otp(step)
    on = post('/me', {'action': 'mfa-on', 'code': code, 'as': as_user}, jar)
    assert on.status == 200, f'mfa-on failed: {on!r}'
    return secret, jar, on.json()['recovery']


def next_totp(user, secret, now=None):
    """Return a fresh (unused) TOTP code and matching timestamp for user's current totpStep."""
    last = store()['users'][user].get('totpStep', -1)
    base = int(time.time()) if now is None else int(now)
    step = max(base // 30, last + 1)
    t = step * 30 + 1
    return pyotp.TOTP(secret).generate_otp(step), float(t)


def quiet(fn, *a, **k):
    """A command-line action of the server, its printing kept from the test's output; its exit text, or None."""
    with contextlib.redirect_stdout(io.StringIO()):
        try:
            fn(*a, **k)
        except SystemExit as e:
            return str(e.code)
    return None


def cli_add(name, password, admin=False):
    with mock_ask(password):
        return quiet(ds.cli_add_user, name, admin)


@contextlib.contextmanager
def mock_ask(password):
    real = ds.ask
    ds.ask = lambda prompt: password
    try:
        yield
    finally:
        ds.ask = real


def devices(user=None):
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        ds.cli_devices(user)
    return [line.split('\t') for line in out.getvalue().splitlines()]


def device_id(label):
    return next((d[0] for d in devices() if d[1] == label), None)


def store():
    return ds.load_store()


def edit_store(fn):
    """A change of the store's file as an editor makes it (the server sees it on its next read)."""
    ds.change_store(fn)


def restart():
    """The server started again: its memory (sessions, the lockout, pending MFA logins) is gone; the files stay."""
    ds.SESSIONS.clear()
    ds.FAILS.clear()
    ds.LOCKED[0] = 0.0
    ds.MFA_PENDING.clear()
    ds.STORE[:] = [None, None]
    ds.TERM_GRANTS.clear()
    ds.TERM_GRANTS_CACHE[0] = None
    ds.TERM_TICKETS.clear()
    ds.TERM_MFA_FAILS.clear()
    ds.TERM_POLICY_CACHE[:] = [None, None]
    ds._PASSWORD_VALID_CACHE.clear()
    ds._TERM_HOST_SOCK_CACHE.clear()
    ds._TERM_HOST_PROBE_BACKOFF.clear()


def write(path, text, mode=None):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, 'w') as f:
        f.write(text)
    if mode is not None:
        os.chmod(path, mode)


def read(path, default=''):
    try:
        with open(path) as f:
            return f.read()
    except OSError:
        return default


def lines(path):
    return read(path).splitlines()


def snap():
    """Everything a write could reach: the served folder, the ledger, the ruling log, the unsent folder."""
    out = []
    for d, _, files in sorted(os.walk(T)):
        out += [(os.path.join(d, f), read(os.path.join(d, f))) for f in sorted(files)]
    unsent = os.path.join(M, 'dashboard-unsent')
    return out, read(L), read(RULINGS), sorted(os.listdir(unsent)) if os.path.isdir(unsent) else []


def dec(i, asked, question):
    return json.dumps({'id': i, 'askedAt': asked, 'question': question, 'proposedDefault': 'wait a day', 'source': 'main',
                       'answeredAt': None, 'answer': None}) + '\n'


def ans(i, answer, asked=ASKED, repo='sample'):
    return {'id': i, 'answer': answer, 'askedAt': asked, 'repo': repo}


def ledgers():
    """Two projects' ledgers, each with a decision d-ship open, and a project with none; no ruling yet."""
    write(os.path.join(M, 'conveyor', 'host.json'), json.dumps({'records': [
        {'repo': 'sample', 'ledger': L}, {'repo': 'widgetshop', 'ledger': L2}, {'repo': 'noledger'}]}))
    write(L, dec('d-ship', ASKED, 'Ship it?') + dec('d-other', ASKED, 'Other?'))
    write(L2, dec('d-ship', ASKED, 'Ship the shop?'))
    write(RULINGS, '')


def last_row(path):
    return json.loads(lines(path)[-1])


# The Conveyor host POST /control reaches: conveyor/host.json names it, at its ssh target; the ssh stub records the
# command it is given and runs it here, where the host's conveyor.sh and gh are stubs that record their arguments. So
# each case checks the command the host would run, quoting included. HM is outside M, as fresh() keeps it.
HM = os.path.join(TOP, 'host-main')
OM = os.path.join(TOP, 'other-main')
CONVEYOR_STUB = r'''#!/usr/bin/env bash
# The Board's GitHub writes go through the host's gh-write (plan section 8, P5): recorded, then handed to gh.
[ "$1" != gh-write ] || { shift; printf '%s\n' "$*" >> "F/gh-writes"; exec gh "$@"; }
printf '%s %s\n' "CONVEYOR_MAIN=$CONVEYOR_MAIN" "$*" >> "F/conveyor-calls"
# The last call's arguments one a line: conveyor-calls joins them with spaces, so an argument split in two reads the same there.
printf '%s\n' "$@" > "F/conveyor-args"
# The same, each ended by a NUL: an argument that holds a newline reads as one argument here, never as two.
printf '%s\0' "$@" > "F/conveyor-argv"
# A call with the Board's mark of a release after the label came off (unlabel), which control release reads.
[ -z "${CONVEYOR_UNLABELED:-}" ] || printf '%s\n' "$*" >> "F/unlabeled-calls"
# A call with the Board's mark of a member (not an admin), which preset reads.
[ -z "${CONVEYOR_PRESET_MEMBER:-}" ] || printf '%s\n' "$*" >> "F/member-calls"
# A call with the mark of the owner's answer to a card waiting for their yes (Approve, Decline), which retry reads.
[ -z "${CONVEYOR_RETRYYES:-}" ] || printf '%s %s\n' "$CONVEYOR_RETRYYES" "$*" >> "F/yes-calls"
[ ! -e "F/conveyor-refuse" ] || { echo "conveyor: $(cat "F/conveyor-refuse")" >&2; exit 2; }
# A call with a Rules Undo's change it undoes (CONVEYOR_UNDOES), and, with F/undoes-moved, undokept()'s refusal.
[ -z "${CONVEYOR_UNDOES+x}" ] || { printf '%s %s\n' "$CONVEYOR_UNDOES" "$*" >> "F/undoes-calls"
  [ -z "$2" ] || [ ! -e "F/undoes-moved" ] || { echo "conveyor: another save changed this setting since the change this undoes ($(cat "F/undoes-moved")); nothing changed" >&2; exit 3; }; }
case $1 in
  # The waiting card is c1 of the issue in F/waiting, or the card of no issue in F/waiting-card.
  health) printf '{"waiting":[{"card":"%s","issue":%s}],"before":[{"issue":%s}]}\n' "$(cat "F/waiting-card" 2>/dev/null || echo c1)" "$(cat "F/waiting" 2>/dev/null || echo 0)" "$(cat "F/before" 2>/dev/null || echo 0)" ;;
  control) echo '{"mode":"run"}' ;;
  github-checks) echo '{"card":null}' ;;
  # foreman note board: the question, what the Foreman's picker gets, and what was done, as commands/foreman-note.sh.
  foreman) printf '%s\n' 'the question' 'the text for the picker' 'conveyor: your answer is recorded' ;;
  state-dir) echo "F/state" ;;  # the host's state folder, where the Release panel's notes are saved
  retry) [ "$3" != --notes ] || [ "$4" != - ] || cat > "F/conveyor-stdin"; echo "conveyor: issue #$2 can be picked again" ;;
  # pr merge <n>: merged, as prmerge() says it; with F/pr-after, merged but a follow-up failed (its exit 3);
  # with F/pr-stall-before or F/pr-stall, stalls before or after printing the merged line (killed by timeout).
  pr) [ ! -e "F/pr-stall-before" ] || sleep 5  # watchdog: real timeout kill before merge finishes
    echo "conveyor: pull request #$3 is merged into origin/main"
    [ ! -e "F/pr-stall" ] || sleep 5  # watchdog: real timeout kill of a stalled post-merge fetch
    [ ! -e "F/pr-after" ] || { echo "conveyor: $(cat "F/pr-after")" >&2; exit 3; } ;;
  # shut: the GitHub writes made before it ran, so a case can check whether the close came before or after it.
  shut) cat "F/gh-writes" > "F/shut-saw" 2>/dev/null || :
    [ ! -e "F/shut-none" ] || { echo "conveyor: issue #$2 has no card; nothing changed" >&2; exit 4; }
    # shut.sh's other reasons for shutting nothing (a card that landed, one shut already, one it leaves running), each with its exit 4.
    [ ! -e "F/shut-why" ] || { echo "conveyor: issue #$2 $(cat "F/shut-why"); nothing changed" >&2; exit 4; }
    [ ! -e "F/shut-fails" ] || { echo "conveyor: the card records do not check" >&2; exit 3; }
    # shut's check could not lock the records (flock on an unwritable $STATE.checked.lock): exit 1, as shut.sh fails.
    [ ! -e "F/shut-unlocked" ] || exit 1
    echo "conveyor: issue #$2 was closed while card c1 was blocked; the card is closed" ;;
  machine) echo "conveyor: the machine's Conveyor: $2" ;;
  # flaky: the GitHub writes made before it ran, so a case can check that flaky closed comes after the close.
  # And the folder it ran in, where its gh reads find the repository.
  flaky) cat "F/gh-writes" > "F/flaky-saw" 2>/dev/null || :; pwd > "F/flaky-pwd" ;;
  # suite-machine check --json: the lines of the check; exit 1 with them when a need is missing, as the engine does.
  suite-machine) printf '{"kind":"ssh","name":"box.example.com","ok":false,"needs":[{"need":"jq","ok":false,"detail":"not installed"}],"cpus":4,"slots":3}\n'; exit 1 ;;
  # A test action's id (of its file, the last argument), or an issue's address (of its file, the first: the files of a
  # list run at the same time, so no count of the calls names them); a file named gone is not main's.
  testaction|testissue) [[ "$*" != *gone* ]] || { echo "conveyor: the file is not a file of main" >&2; exit 2; }
    [ "$1" != testissue ] || echo "${CONVEYOR_FOREMAN-unset}:${CLAUDE_CODE_SESSION_ID-unset}" >> "F/testissue-mark"
    if [ "$1" = testaction ]; then l=${*: -1}; echo "id-${l##*/}"; else l=${2##*/}; echo "https://github.com/o/r/issues/${l%%.*}"; fi ;;
  # tests reset save <plan json> writes the plan file in main's checkout, as commands/tests-reset.sh resetsave() does;
  # tests reset apply prints the lines of a made branch, as its resetapply() does, the rule line last.
  tests) [ "$2" = reset ] || exit 0
    case $3 in
      save) printf '%s\n' "$4" > "$CONVEYOR_MAIN/.conveyor/tests-reset.plan.json" ;;
      apply) printf '%s\n' 'conveyor: tests reset apply: tagged main'"'"'s head 0123456789ab as archive/pre-test-reset' \
        'conveyor: tests reset apply: made the branch tests-reset: 2 test file(s) removed, 1 file(s) in test.cardSpine' \
        'Lines of the branch that still name a removed file (1): correct each on the branch' 'README.md:3: see t/old.test.mjs' \
        'conveyor: tests reset apply: nothing landed and main is unchanged: land the branch with conveyor.sh land-branch tests-reset' \
        'The two tiers expect the rule Skip the Test step off; this command changed no rule.' ;;
    esac ;;
esac
'''
GH_STUB = '''#!/usr/bin/env bash
printf "%s\\n" "$*" >> "F/gh-calls"
# The last call's arguments, each ended by a NUL: gh-calls joins them with spaces, so a comment split in words reads the same there.
printf '%s\\0' "$@" > "F/gh-argv"
pwd >> "F/gh-pwd"
# GitHub refusing the call, with the reason gh prints, as when the token cannot write the issue.
[ ! -e "F/gh-fails" ] || { echo "GraphQL: Resource not accessible by integration (closeIssue)" >&2; exit 1; }
case "$1 $2" in "issue view") echo "Old body" ;; "issue edit") cat > "F/gh-body" ;; esac
'''
SSH_STUB = '''#!/usr/bin/env bash
[ ! -e "F/ssh-down" ] || { echo 'ssh: connect to host: No route to host' >&2; exit 255; }
printf '%s\\n' "$*" >> "F/ssh-calls"
sh -c "${@: -1}"
'''
FRESH_CONTROL = ('testissue-mark', 'conveyor-calls', 'unlabeled-calls', 'member-calls', 'yes-calls', 'gh-calls', 'gh-writes', 'gh-pwd', 'gh-body', 'ssh-calls',
                 'conveyor-refuse', 'waiting', 'waiting-card', 'before', 'ssh-down', 'shut-none', 'shut-fails', 'shut-unlocked', 'gh-fails', 'shut-saw', 'shut-why', 'gh-argv',
                 'flaky-saw', 'flaky-pwd', 'conveyor-argv', 'undoes-calls', 'undoes-moved', 'pr-after', 'pr-stall', 'pr-stall-before')


def host_file(records):
    write(os.path.join(M, 'conveyor', 'host.json'), json.dumps({'host': 'buildhost', 'ssh': 'user@buildhost', 'main': HM, 'records': records}))


def pack(main, owner):
    """The record's pack, whose owner the approval and decline lines name, read by the real pack reader on the host."""
    with open(os.path.join(ROOT, 'conveyor', 'lib', 'test-pack.json')) as f:
        p = json.load(f)
    p['owner']['name'] = owner
    write(os.path.join(main, '.conveyor', 'project.json'), json.dumps(p))


def control_setup():
    """The control host HM with its stubs (written by this test, as the real conveyor.sh, gh and ssh would act on a
    real host and GitHub), and the host file naming it, after fresh()."""
    if not os.path.isdir(os.path.join(HM, 'conveyor', 'lib')):
        for d in ('lib', 'schema', 'jq', 'pylib'):
            shutil.copytree(os.path.join(ROOT, 'conveyor', d), os.path.join(HM, 'conveyor', d),
                            ignore=shutil.ignore_patterns('tests', '__pycache__'))
        pack(HM, 'Quinn')
    # stub: the host's conveyor.sh, gh and ssh record their arguments instead of acting on a real host or GitHub.
    write(os.path.join(HM, 'conveyor', 'conveyor.sh'), CONVEYOR_STUB.replace('"F/', f'"{F}/'), 0o755)
    write(os.path.join(BIN, 'gh'), GH_STUB.replace('"F/', f'"{F}/'), 0o755)  # stub: gh, as above
    write(os.path.join(BIN, 'ssh'), SSH_STUB.replace('"F/', f'"{F}/'), 0o755)
    os.makedirs(os.path.dirname(L), exist_ok=True)
    host_file([{'repo': 'sample', 'main': HM, 'ledger': L}])


def fresh_control():
    for f in FRESH_CONTROL:
        with contextlib.suppress(FileNotFoundError):
            os.remove(os.path.join(F, f))


def calls():
    return read(os.path.join(F, 'conveyor-calls')).rstrip('\n')


def act(action, *args):
    """A POST /control body for the host file's one record, sample."""
    return {'action': action, 'args': list(args), 'repo': 'sample'}


def ctl(body, jar, origin=U, ctype=J, path='/control'):
    """POST /control (or /machine) as the page sends it, once the server's host main (what GET /me names) is HM: any
    other is a real loop, and the case stops before a POST reaches it."""
    hm = ds.conveyor_host()[2]
    assert hm == HM, f"control_reaches_only_the_tests_host: the server's host main is {hm}, not {HM}; nothing sent"
    return post(path, body, jar, origin, ctype)


def fresh():
    """An empty state for one case: the folders, the store with max (admin, password PW) alone, the server's memory
    cleared, and the served folder with the page and the login files."""
    for d in (T, M, A):
        shutil.rmtree(d, ignore_errors=True)
    for d in (OUT, F, BIN, A, os.path.join(M, 'home'), os.path.join(M, 'config'), os.path.join(M, '.claude', 'metrics'),
              os.path.join(M, 'ws', 'Chief-of-Staff')):
        os.makedirs(d)
    write(AUTH, '{"noLoginHere": false}')
    restart()
    LOG.seek(0)
    LOG.truncate()
    assert cli_add('max', PW) is None, 'fresh: max could not be added'
    write(os.path.join(OUT, 'index.html'), 'page\n')
    write(os.path.join(T, 'outside'), 'secret\n')
    # The login page's files; ct-shell.css is there too, so its 302 with no login is the guard's, not a missing file's.
    for f in ('login.html', 'login.js', 'focus.js', 'refusals.js', 'login.css', 'ct-shell.css', 'icon.svg'):
        shutil.copy(os.path.join(VIEW, f), OUT)
    os.makedirs(os.path.join(OUT, 'parts'), exist_ok=True)
    shutil.copy(os.path.join(VIEW, 'parts', 'ct-push.js'), os.path.join(OUT, 'parts', 'ct-push.js'))


def foreman_tmux_wrap_script(log, real_tmux):
    """Build a tmux wrapper script that logs invocations and keeps Foreman panes alive until killed."""
    return (
        '#!/usr/bin/env bash\n'
        f'printf "TMUX=%s\\t" "${{TMUX-<unset>}}" >> "{log}"\n'
        f'printf "%s\\n" "$*" >> "{log}"\n'
        '# Keep spawned Foreman panes alive until /api/terms/kill: the real PLUGIN_ROOT conveyor.sh\n'
        '# exits immediately in a temp repo, inside a card/lane, or without the CLI on PATH.\n'
        'args=()\n'
        'state=0\n'
        'for a in "$@"; do\n'
        '  if (( state == 0 )) && [[ "$a" == "new-session" ]]; then\n'
        '    state=1\n'
        '  elif (( state == 1 )) && [[ "$a" == "-c" ]]; then\n'
        '    state=2\n'
        '  elif (( state == 2 )); then\n'
        '    state=3\n'
        '  elif (( state == 3 )); then\n'
        '    state=4\n'
        '    if [[ "$a" != ";" && "$a" == *" foreman --cli "* ]]; then\n'
        '      args+=("read -r _ || true")\n'
        '      continue\n'
        '    fi\n'
        '  fi\n'
        '  args+=("$a")\n'
        'done\n'
        f'exec "{real_tmux}" "${{args[@]}}"\n'
    )

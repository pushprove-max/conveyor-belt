#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""dashboard_server.py <port> <directory> -- the Conveyor dashboard's page server.

It serves the folder dashboard.sh --loop writes (the page and its data.js), every file `no-cache`, so a browser
revalidates the page's code instead of guessing it is fresh: each file has an ETag from its stat, and a request that
names it in If-None-Match is a 304, so the page polls data.js and alive.js at the same address. Scripts, the
stylesheet, the pages (/setup too), the JSON files and the JSON replies go gzip-compressed to a browser that accepts it, and a connection is kept
(HTTP/1.1) for the next file. Everything is served over HTTPS
behind a login (the owner's ruling): the only public routes are PUBLIC below.
The page keeps its layout in the browser. A logged-in caller can do these things and nothing else: send the Board's
Time setting through `POST /time` (time.json in the served folder, for the Pulse pane) and its Open at start choice
through `POST /open-at-start` (open.json beside it, for board_open); these are the only files written there; answer one open decision through `POST /answer`, restart the collector through
`POST /restart`, and steer the Conveyor loop from the Board through `POST /control`: one action of
`conveyor.sh control`, or the yes, the no or the retry of a card, run on the host conveyor/host.json names (here on one
machine: conveyor_host()), on the
record of it the request names (`POST /machine` pauses or resumes the whole machine instead,
and names no record); dismiss one plugin problem a Foreman noted through `POST /plugin-dismiss` (its line is
removed from that Foreman's plugin-bugs.md; nothing is filed); and manage
users (below). Every write is taken from the page's own address only (own_page), and each names the user who made it
(the ruling row, the approval or decline line, the server's log line). An answer is recorded in the
decisions ledger and the ruling log and sent to no pane. A dashboard-unsent/<id>.json an earlier version left beside
the old ruling log is cleared when the page posts that answer again.

The page opens `/ws/feed` as a WebSocket after login. Older pages use server-sent events at `/events`.
Both start with `snapshot` (the whole of data.js, when there is one), then each time the feed has a
new version sends one `panel` event per panel whose part changed and is not held ({id, part, rev, updatedAt}) and
`updated` ({updatedAt}) when none did; a Pong or SSE comment every PING seconds keeps it open, and a login that has ended
closes it. data.js is looked at every 0.2 s by one thread while at least one client is following (and refreshed on demand
for GET /part, GET /bench and each new feed client when none are). A panel is sent at most once every SEND_GAP
seconds: one that changes again sooner is held, and sent once, with only its newest part, SEND_GAP seconds after its
last send (a page whose snapshot already has that part is not sent it again). At most MAX_FOLLOWERS are open at once (503 past that); the page falls
back to reading data.js every 15 s while it has none.
`GET /history`, behind the login too, gives the older entries data.js no longer carries (dashboard.sh --history):
the page asks for it at most once a minute while its Metrics, Cost or Declined panel is shown and not
collapsed. It is built again only when the ledger changed (or a POST /control was taken), one build at a time, and its
ETag is that of the copy built for the ledger key: an If-None-Match that names it is a 304.
`GET /work`, behind the login too, gives what keeps the Conveyor host busy now (dashboard.sh --work): the Health
panel asks for it when the owner opens Work now or reads it again.
`GET /tuning[?target=host|local]`, behind the login too, gives the Machine tuning of the Conveyor host, or of the
Board's own machine with target=local (dashboard.sh --tuning [--local]); only when the page asks, never in a cycle.
`GET /perf[?range=<range>][&target=host|local]`, behind the login too, gives the Performance readings of that range
(5m when none; one of PERF_RANGES in conveyor/lib/perf.sh, else 400) of the Conveyor host, or of the Board's own
machine with target=local (dashboard.sh --perf --range <range> [--local]); only when the page asks, never in a cycle.
`GET /older?repo=<repo>&file=<test file>`, behind the login too, gives the older runs and test edits of one test file
that data.js no longer carries (dashboard.sh --older): the Tests page asks for it when that file's Timeline is opened.
`GET /donewhen?repo=<repo>&card=<card id>`, behind the login too, gives a card's last Done-when check item by item,
which data.js does not carry (dashboard.sh --donewhen): the Board asks for it when that card's Done-when line is opened.
`GET /shot?repo=<repo>&card=<card>&file=<file>`, behind the login too, gives one screenshot that a card waiting for the
owner's yes kept (dashboard.sh --shot): Needs you shows it beside the card's Approve.
`GET /excerpts?repo=<repo>&card=<card id>`, behind the login too, gives the lines a card's review findings cite, as each
review kept them from the tree it read (dashboard.sh --excerpts): the Board asks for it when a finding's place is opened.
`GET /reviews?repo=<repo>&card=<card id>`, behind the login too, gives a card's reviews with each one's findings, as the
judge sorted them, and its answers on earlier findings (dashboard.sh --reviews).
`GET /diff?repo=<repo>&card=<card id>`, behind the login too, gives a card's unified diff, which data.js does not carry
(dashboard.sh --diff).
`GET /landed?repo=<repo>&cards=<card id>[,<card id>...]`, behind the login too, gives the details of up to 20 cards that
landed today (dashboard.sh --landed): Landed Today asks for it when rows with no details are in view.
`GET /debug?repo=<repo>&round=<round>`, behind the login too, gives one debug run of the Tests page: each debugger's
whole report and diff, and each Evidence line compared at the run's commit and on main now (dashboard.sh --debug).
`GET /bench?repo=<repo>[&run=<run id>]`, behind the login too, gives the Benchmarks tab's history of the SWE-bench
runs, or one run's tasks by arm, which data.js does not carry (dashboard.sh --bench): the tab asks for it when shown.
`GET /api/github-checks/<state|list|paths|secrets|show>?repo=<repo>`, behind the login too, gives the Rules tab's GitHub
checks rows what they show (`conveyor.sh github-checks`): state is any user's, the others an admin's
(dashboard_server_ghchecks.py).
`/api/plans`, behind the login too, are the planner's routes (`conveyor.sh plan` of one record, on the host): a GET of
the plans or of a run's log from a cursor is any user's; a POST that starts, steps, resumes, stops, preflights or files a plan is an
admin's, from the page's own address only, and a launch answers 202 at once (dashboard_server_plans.py).
`GET /plan/mockup?repo=<repo>&id=<plan id>&name=<name>&sha256=<sha256>`, behind the login too, gives a plan's mockup
for an iframe, only while the file's sha256 is the one asked for,
written out again with only the tags, attributes and CSS an allowlist names (no script, event handler or outside URL),
under a CSP of its own with `script-src 'none'` and `sandbox` (dashboard_server_plans.py); with `&source=1`, its text as
stored, as text/plain under the same CSP.

The login: users in dashboard-auth.json (env CONVEYOR_DASHBOARD_AUTH), each with a name, a
role (admin or member), an scrypt hash, when it was created and last logged in, its MFA state and its trusted
devices; and the self-signed certificate in dashboard-tls/ beside it. A member uses the Board and manages only their
own password, MFA and devices (`/me`); an admin also manages every user (`/users`, 403 for a member). A new user, or
one whose password an admin resets, gets a one-time setup link (24 h) to set their own password, so no password is
shown or sent. Each user-management action is a line in dashboard-audit.jsonl beside the store (who, what, whom,
when; never a secret). The first user is admin; the last user, and the last admin, cannot be removed, nor the last
admin made a member.
"No login on this device" (the store's noLoginHere; no value reads as on, an admin sets it at /users): a request from
the machine the Board runs on (a loopback peer, from the socket, and a Host of localhost or a loopback address on this
port) needs no login and acts as an admin named "this device" (LOCAL), which has no account of its own at /me.
The login page is login.html of the served folder. Its assets (LOGIN_FILES) are served without a login, as the page is.
MFA is each user's choice, never required: TOTP per RFC 6238
(SHA-1, 6 digits, 30 s steps), which Google Authenticator and every other authenticator app read; the codes are
pyotp's and the enrolment QR segno's, from the Board's own virtualenv (requirements.txt). A user turns it on from
their account (`/me` mfa-setup, the QR at `GET /me/qr`, then mfa-on with one valid code), and gets 10 one-time
recovery codes, shown once; only their sha256 is kept. Their secret is kept encrypted (Fernet) with the key file
dashboard-mfa.key beside the store, mode 0600, and is never logged, nor shown once MFA is on: a re-enroll (mfa-setup with MFA on) gives a new secret, and the one in
use, with its recovery codes, works until mfa-on verifies the new one. A login with MFA on is
the password, then the code (POST /login {code}, within MFA_TTL): the code of this step or the one either side,
never one already taken (each step is used once), or a recovery code, once. A wrong code counts toward the lockout as
a wrong password does. A trusted device skips both steps until it expires. Each device keeps when it was last used
(`used`, written at most once every DEVICE_USED_EVERY seconds), which the account page lists.
Command line, run by the owner with the Board's virtualenv's python3 (dashboard.sh's BOARD_PY), for the first user and
for recovery:
  dashboard_server.py make-cert [--force]             the certificate, once (825 days); again if it lacks curve name or serverAuth
  dashboard_server.py add-user <user> [--admin]       a user and their password (asked twice)
  dashboard_server.py set-role <user> admin|member    a user's role; ends their sessions
  dashboard_server.py set-password <user>             the password (asked twice); ends their sessions, keeps devices
  dashboard_server.py remove-user <user>              a user, their sessions and devices
  dashboard_server.py mfa-off <user>                  turn off a user's MFA
  dashboard_server.py devices [<user>]                trusted devices: id, label, created, user
  dashboard_server.py revoke <id>|all                 end a device (`all`: every device and every session)
  dashboard_server.py terminals off|local|admin-mfa --owner <admin> [--origin <https-url>]
                                                      enroll or disable browser terminals (0600 policy beside the store)
Sessions live in memory (a restart logs them out); a trusted device lasts a year and survives a restart.
"""
import functools
import http.server
import os
import selectors
import signal
import ssl
import sys
import threading
import time
import types

HERE = os.path.dirname(os.path.abspath(__file__))
if HERE not in sys.path:
    sys.path.insert(0, HERE)

# Explicit sibling imports load each part as its own module object (in alphabetical import order); _PARTS below
# preserves the export precedence order when copying symbols onto this facade module.
import dashboard_connectors as _connectors
import dashboard_connectors_store as _connectors_store
import dashboard_connectors_ws as _connectors_ws
import dashboard_server_auth as _auth
import dashboard_server_base as _base
import dashboard_server_bundle as _bundle
import dashboard_server_clis as _clis
import dashboard_server_close as _close
import dashboard_server_control as _control
import dashboard_server_feed as _feed
import dashboard_server_feedback as _feedback
import dashboard_server_ghchecks as _ghchecks
import dashboard_server_handler as _handler
import dashboard_server_history as _history
import dashboard_server_notes as _notes
import dashboard_server_pages as _pages
import dashboard_server_patterns as _patterns
import dashboard_server_plans as _plans
import dashboard_server_plans_mockup as _plans_mockup
import dashboard_server_project_checkout as _project_checkout
import dashboard_server_projects as _projects
import dashboard_server_projects_address as _projects_address
import dashboard_server_projects_pending as _projects_pending
import dashboard_server_push as _push
import dashboard_server_queue as _queue
import dashboard_server_remote as _remote
import dashboard_server_remote_install as _remote_install
import dashboard_server_remote_pair as _remote_pair
import dashboard_server_remote_peer as _remote_peer
import dashboard_server_spine as _spine
import dashboard_server_ssh as _ssh
import dashboard_server_suite as _suite
import dashboard_server_term as _term
import dashboard_server_term_browser_ws as _term_browser_ws
import dashboard_server_term_chat as _term_chat
import dashboard_server_term_chat_io as _term_chat_io
import dashboard_server_term_chat_media as _term_chat_media
import dashboard_server_term_chat_norm as _term_chat_norm
import dashboard_server_term_create as _term_create
import dashboard_server_term_file as _term_file
import dashboard_server_term_foreman as _term_foreman
import dashboard_server_term_frame as _term_frame
import dashboard_server_term_grants as _term_grants
import dashboard_server_term_host as _term_host
import dashboard_server_term_image as _term_image
import dashboard_server_term_lane as _term_lane
import dashboard_server_term_plan as _term_plan
import dashboard_server_term_policy as _term_policy
import dashboard_server_term_prune as _term_prune
import dashboard_server_term_state as _term_state
import dashboard_server_term_upload as _term_upload
import dashboard_server_term_ws as _term_ws
import dashboard_server_term_ws_attach as _term_ws_attach
import dashboard_server_term_ws_proto as _term_ws_proto
import dashboard_server_testsreset as _testsreset
import dashboard_server_teststrim as _teststrim
import dashboard_server_tracker as _tracker
import dashboard_server_tracker_local as _tracker_local
import dashboard_server_update as _update
import dashboard_server_webpush as _webpush

# _handler imports dashboard_server_answer after _control/_feed initialize; importing it alphabetically above
# hits a circular import on _control.PLUGIN_ROOT.
_PARTS = (
    _base, _feed, _control, _suite, _ghchecks, _queue, _push, _close, _notes, _patterns, _spine, _testsreset, _teststrim, _auth, _history, _bundle, _ssh,
    _remote, _remote_install, _remote_pair, _remote_peer, _pages, _plans_mockup, _plans, _projects_pending, _projects_address, _projects, _update, _tracker, _tracker_local, _term_grants, _term_policy, _term, _term_chat_media, _term_chat_norm, _term_chat, _term_chat_io, _term_foreman, _project_checkout, _term_lane, _term_create, _term_host, _term_image, _term_upload,
    _term_file, _term_plan, _term_frame, _term_prune, _term_state, _term_ws_attach, _term_ws_proto, _term_ws, _term_browser_ws, _clis, _webpush, _connectors_ws, _connectors_store, _connectors, _feedback, _handler._answer, _handler._users, _handler,
)

# Re-export every part's symbols onto this facade module and record every module holding the same object
# (including `from ... import` bindings and shared stdlib modules) so attribute patches reach all parts.
_OWNERS = {}
_LIVE = {'TERM_WS_SHUTTING_DOWN': _term_ws_attach}
_ns = globals()
for _mod in _PARTS:
    for _name, _val in vars(_mod).items():
        if _name.startswith('__'):
            continue
        if _name in _LIVE:
            _OWNERS[_name] = [_LIVE[_name]]
            continue
        if _name in _ns and _name in _OWNERS:
            if _val is _ns[_name] and _mod not in _OWNERS[_name]:
                _OWNERS[_name].append(_mod)
            continue
        _ns[_name] = _val
        _OWNERS[_name] = [_mod]


class _ServerModule(types.ModuleType):
    """Forward attribute patches on dashboard_server (e.g. ds.SCRYPT, ds.sys, mock.patch.object(ds, 'run_script'))
    to the owning sibling module(s) so all parts observe the patch immediately, and expose rebound scalars live."""

    def __getattr__(self, name):
        owner = _LIVE.get(name)
        if owner is not None:
            return getattr(owner, name)
        raise AttributeError(f'module {self.__name__!r} has no attribute {name!r}')

    def __setattr__(self, name, value):
        for owner in _OWNERS.get(name, ()):
            setattr(owner, name, value)
        if name not in _LIVE:
            super().__setattr__(name, value)

    def __delattr__(self, name):
        for owner in _OWNERS.get(name, ()):
            if hasattr(owner, name):
                delattr(owner, name)
        if name not in _LIVE:
            super().__delattr__(name)


_self = sys.modules.get(__name__)
if _self is not None:
    _self.__class__ = _ServerModule


class Server(http.server.ThreadingHTTPServer):
    request_queue_size = 128  # the default 5 drops a burst of TLS connections (a page loads several files at once)

    def handle_error(self, request, client_address):
        # A client that cannot finish the TLS handshake (plain HTTP, a scanner) or goes quiet is noise, not a fault.
        if not isinstance(sys.exc_info()[1], (ssl.SSLError, ConnectionError, TimeoutError)):
            super().handle_error(request, client_address)


def _register_stop_signal():
    """Register a SIGTERM handler backed by a nonblocking self-pipe and return (r_fd, w_fd, prev)."""
    r_fd, w_fd = os.pipe()
    os.set_blocking(r_fd, False)
    os.set_blocking(w_fd, False)

    def _on_term(_signum, _frame):
        try:
            os.write(w_fd, b'1')
        except OSError:
            pass

    prev = signal.signal(signal.SIGTERM, _on_term)
    return r_fd, w_fd, prev


def _shutdown_server(srv, srv_thread, *, drain_sec=None, exit_sec=None):
    """Gracefully close active WS bridges with 1012 and stop srv within the shutdown budget."""
    now = time.monotonic()
    drain_dl = now + (_term_ws_attach.TERM_WS_SHUTDOWN_DRAIN if drain_sec is None else drain_sec)
    exit_dl = now + (_term_ws_attach.TERM_WS_SHUTDOWN_EXIT if exit_sec is None else exit_sec)
    slots = _term_ws_attach.term_ws_begin_shutdown(drain_dl)
    poller = _projects_pending.POLLER[0]
    if poller is not None:
        poller.stop()
    _webpush.PUSH_SERVICE.stop()
    _connectors.CONNECTOR_HUB.stop()
    _remote_install.stop_active_proc()
    stop_thread = threading.Thread(target=srv.shutdown, daemon=True)
    stop_thread.start()
    _term_ws_attach.term_ws_wait_drained(slots, exit_dl)
    rem = exit_dl - time.monotonic()
    if rem > 0:
        stop_thread.join(timeout=rem)
        rem = exit_dl - time.monotonic()
    if rem > 0:
        srv_thread.join(timeout=rem)
    srv.server_close()


def serve(port, directory):
    if not (os.path.exists(_base.CERT) and os.path.exists(_base.KEY)):
        sys.exit('no certificate: run dashboard_server.py make-cert')
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.minimum_version = ssl.TLSVersion.TLSv1_2
    ctx.load_cert_chain(_base.CERT, _base.KEY)
    srv = Server(('0.0.0.0', port), functools.partial(_handler.Handler, directory=directory))
    _feed.FEED[0] = _feed.Feed(directory)
    threading.Thread(target=_feed.FEED[0].run, daemon=True).start()
    _webpush.PUSH_SERVICE.start()
    _connectors.CONNECTOR_HUB.start(directory)
    _projects_pending.POLLER[0] = _projects_pending.PendingProjects(directory)
    threading.Thread(target=_projects_pending.POLLER[0].run, name='projects-pending', daemon=True).start()
    # The handshake runs in each request's own thread: done at accept(), one silent client would stop the whole server.
    srv.socket = ctx.wrap_socket(srv.socket, server_side=True, do_handshake_on_connect=False)
    r_fd, w_fd, prev = _register_stop_signal()
    srv_thread = threading.Thread(target=srv.serve_forever, kwargs={'poll_interval': 0.1}, daemon=True)
    srv_thread.start()
    try:
        with selectors.DefaultSelector() as sel:
            sel.register(r_fd, selectors.EVENT_READ)
            while not sel.select(timeout=None):
                pass
        _shutdown_server(srv, srv_thread)
    finally:
        poller = _projects_pending.POLLER[0]
        if poller is not None:
            poller.stop()
        _webpush.PUSH_SERVICE.stop()
        _connectors.CONNECTOR_HUB.stop()
        _remote_install.stop_active_proc()
        signal.signal(signal.SIGTERM, prev)
        os.close(r_fd)
        os.close(w_fd)


if __name__ == '__main__':
    cmd, args = (sys.argv[1:2] or [''])[0], sys.argv[2:]
    if cmd == 'make-cert':
        _auth.cli_make_cert('--force' in args)
    elif cmd == 'add-user' and len([a for a in args if a != '--admin']) == 1 and len(args) <= 2:
        _auth.cli_add_user(next(a for a in args if a != '--admin'), '--admin' in args)
    elif cmd == 'set-role' and len(args) == 2:
        _auth.cli_action('role', args[0], args[1])
        print('%s is now %s' % (args[0], args[1]))
    elif cmd == 'set-password' and len(args) == 1:
        _auth.cli_set_password(args[0])
    elif cmd == 'remove-user' and len(args) == 1:
        _auth.cli_action('remove', args[0])
        print('%s removed' % args[0])
    elif cmd == 'mfa-off' and len(args) == 1:
        _auth.cli_action('mfa-off', args[0])
        print('MFA off for %s' % args[0])
    elif cmd == 'can-open':
        _auth.cli_can_open()
    elif cmd == 'devices' and len(args) <= 1:
        _auth.cli_devices(*args)
    elif cmd == 'revoke' and len(args) == 1:
        _auth.cli_revoke(args[0])
    elif cmd == 'terminals':
        _term_policy.cli_terminals(args)
    elif cmd.isdigit() and len(args) == 1:
        serve(int(cmd), args[0])
    else:
        sys.exit('usage: dashboard_server.py <port> <directory> | make-cert [--force] | add-user <user> [--admin] | set-role <user> admin|member'
                 ' | set-password <user> | remove-user <user> | mfa-off <user> | can-open | devices [<user>] | revoke <id>|all'
                 ' | terminals off|local|admin-mfa --owner <admin> [--origin <https-url>]')

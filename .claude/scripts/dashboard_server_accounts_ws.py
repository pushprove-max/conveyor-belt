# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: ephemeral non-tmux WebSocket PTY bridge for OpenCode sign-in (/ws/accounts/login).
# Requires an existing live terminal grant (reusing _term_grants._term_require_grant_locked), single-use opaque
# tickets bound to (grant, session, user, jobId, flowToken hash, origin, peer IP), zero scrollback retention,
# disabled auto-links and OSC52 (streaming across chunk boundaries), and process-group cleanup on close/cancel/timeout.
import hmac
import json
import os
import secrets
import selectors
import signal
import ssl
import subprocess
import threading
import time
import urllib.parse

import dashboard_server_accounts_validate as _val
import dashboard_server_auth as _auth
import dashboard_server_base as _base
import dashboard_server_control as _control
import dashboard_server_ssh as _ssh
import dashboard_server_term_grants as _term_grants
import dashboard_server_term_policy as _term_policy
import dashboard_server_term_ws as _term_ws
import dashboard_server_term_ws_proto as _term_ws_proto
import dashboard_server_update as _update

ACCT_TICKET_TTL = 15
ACCT_WS_TIMEOUT = 900.0
ACCT_WS_RECHECK_INTERVAL = 5.0
ACCT_WS_CLOSE_TIMEOUT = 1.0
ACCT_WS_MAX_WS_OUT = 512 * 1024
ACCT_WS_GRACE = 3.0
ACCT_WS_HANDSHAKE_TIMEOUT = 10.0
ACCT_WS_CHUNK_SIZE = 16384
ACCT_WS_MIN_COLS, ACCT_WS_MAX_COLS = 20, 500
ACCT_WS_MIN_ROWS, ACCT_WS_MAX_ROWS = 5, 200
ACCT_WS_META = json.dumps({'type': 'meta', 'autoLinks': False, 'osc52': False, 'scrollback': 0}, separators=(',', ':'))

_TICKET_LOCK = threading.Lock()
_ACCT_TICKETS = {}


def reset_tickets():
    """Clear all in-memory OpenCode WS tickets (used by tests for isolation)."""
    with _TICKET_LOCK:
        _ACCT_TICKETS.clear()


def _prune_tickets_locked(now):
    stale = [k for k, v in _ACCT_TICKETS.items() if now >= v['exp'] and v['hold'] is None]
    for k in stale:
        del _ACCT_TICKETS[k]


def _require_grant(cookies, *, peer_ip, host, server_port, origin, store=None):
    """Validate live terminal grant and return (state, grant_key, grant_dict) or raise Refused."""
    jar = _term_grants._term_cookie_jar(cookies)
    with _base.LOGIN:
        t = time.time()
        st = _auth.read_store() if store is None else store
        pol = _term_policy.read_term_policy()
        state, grant_key, grant = _term_grants._term_require_grant_locked(
            jar, peer_ip=peer_ip, host=host, server_port=server_port, origin=origin, t=t, st=st, pol=pol
        )
        return state, grant_key, dict(grant)


def issue_opencode_ticket(cookies, *, job_id, session_key, user, token_hash, peer_ip, host, server_port, origin,
                          store=None, now=None):
    """Issue a single-use short-lived ticket bound to live terminal grant + session + user + job + flowToken hash."""
    norm_ip = _term_policy._term_norm_ip(peer_ip)
    if norm_ip is None:
        raise _auth.Refused('invalid client address', 403)
    _state, grant_key, _grant = _require_grant(
        cookies, peer_ip=peer_ip, host=host, server_port=server_port, origin=origin, store=store
    )
    t = time.time() if now is None else now
    ticket = secrets.token_urlsafe(32)
    ticket_key = _auth.sha(ticket)
    with _TICKET_LOCK:
        _prune_tickets_locked(t)
        _ACCT_TICKETS[ticket_key] = {
            'grantKey': grant_key,
            'sessionKey': session_key,
            'user': user,
            'jobId': job_id,
            'tokenHash': token_hash,
            'origin': origin,
            'normIp': norm_ip,
            'exp': t + ACCT_TICKET_TTL,
            'hold': None,
        }
    return ticket, ACCT_TICKET_TTL


def _ticket_matches(rec, *, grant_key, session_key, user, job_id, origin, norm_ip, now):
    return (
        now < rec['exp']
        and hmac.compare_digest(rec['grantKey'], grant_key)
        and hmac.compare_digest(rec['sessionKey'], session_key)
        and rec['user'] == user
        and rec['jobId'] == job_id
        and rec['origin'] == origin
        and rec['normIp'] == norm_ip
    )


def reserve_ticket(ticket, *, grant_key, session_key, user, job_id, origin, peer_ip, now=None):
    norm_ip = _term_policy._term_norm_ip(peer_ip)
    if norm_ip is None or not isinstance(ticket, str) or not ticket:
        return None
    t = time.time() if now is None else now
    key = _auth.sha(ticket)
    with _TICKET_LOCK:
        _prune_tickets_locked(t)
        rec = _ACCT_TICKETS.get(key)
        if rec is None or rec['hold'] is not None:
            return None
        if not _ticket_matches(rec, grant_key=grant_key, session_key=session_key, user=user,
                               job_id=job_id, origin=origin, norm_ip=norm_ip, now=t):
            return None
        hold = secrets.token_hex(8)
        rec['hold'] = hold
        return dict(rec), hold


def release_ticket(ticket, hold):
    if not ticket or not hold:
        return
    key = _auth.sha(ticket)
    with _TICKET_LOCK:
        rec = _ACCT_TICKETS.get(key)
        if rec is not None and rec['hold'] == hold:
            rec['hold'] = None


def consume_ticket(ticket, hold, *, grant_key, session_key, user, job_id, origin, peer_ip, now=None):
    norm_ip = _term_policy._term_norm_ip(peer_ip)
    if norm_ip is None or not ticket or not hold:
        return None
    t = time.time() if now is None else now
    key = _auth.sha(ticket)
    with _TICKET_LOCK:
        rec = _ACCT_TICKETS.get(key)
        if rec is None or rec['hold'] != hold:
            return None
        if not _ticket_matches(rec, grant_key=grant_key, session_key=session_key, user=user,
                               job_id=job_id, origin=origin, norm_ip=norm_ip, now=t):
            rec['hold'] = None
            return None
        del _ACCT_TICKETS[key]
        return dict(rec)


def parse_ws_query(query):
    """Strict allowlist parser for GET /ws/accounts/login?job=<id>[&cols=<20..500>&rows=<5..200>]."""
    if not query:
        return None
    try:
        q = urllib.parse.parse_qs(query, keep_blank_values=True, strict_parsing=True)
    except ValueError:
        return None
    if not (set(q) == {'job'} or set(q) == {'job', 'cols', 'rows'}):
        return None
    jobs = q['job']
    if len(jobs) != 1 or not _val.JOB_ID_RE.fullmatch(jobs[0]):
        return None
    cols, rows = 100, 30
    if 'cols' in q:
        rc, rr = q['cols'], q['rows']
        if len(rc) != 1 or len(rr) != 1:
            return None
        if not (rc[0].isascii() and rc[0].isdigit() and rr[0].isascii() and rr[0].isdigit()):
            return None
        cols, rows = int(rc[0]), int(rr[0])
        if not (ACCT_WS_MIN_COLS <= cols <= ACCT_WS_MAX_COLS and ACCT_WS_MIN_ROWS <= rows <= ACCT_WS_MAX_ROWS):
            return None
    return jobs[0], cols, rows


def _kill_proc_group(proc, grace=ACCT_WS_GRACE):
    if proc is None:
        return
    try:
        if proc.stdin and not proc.stdin.closed:
            proc.stdin.close()
    except OSError:
        pass
    if proc.poll() is not None:
        return
    try:
        pgid = os.getpgid(proc.pid)
    except ProcessLookupError:
        return
    except OSError:
        pgid = proc.pid
    try:
        os.killpg(pgid, signal.SIGTERM)
    except (ProcessLookupError, PermissionError, OSError):
        pass
    deadline = time.monotonic() + max(0.0, grace)
    while time.monotonic() < deadline:
        if proc.poll() is not None:
            return
        time.sleep(0.05)
    if proc.poll() is None:
        try:
            os.killpg(pgid, signal.SIGKILL)
        except (ProcessLookupError, PermissionError, OSError):
            pass
        try:
            proc.wait(timeout=1.0)
        except (subprocess.TimeoutExpired, OSError):
            pass


def _close_proc_pipes(proc):
    if proc is None:
        return
    for stream in (proc.stdin, proc.stdout, proc.stderr):
        if stream is not None:
            try:
                stream.close()
            except OSError:
                pass


def _handle_client_text(text, queue_ev, ws_events):
    try:
        msg = json.loads(text)
    except ValueError:
        return 'close'
    if not isinstance(msg, dict):
        return 'close'
    mtype = msg.get('type')
    if mtype == 'ping':
        queue_ev(ws_events.TextMessage(data='{"type":"pong"}'))
        return 'ok'
    if mtype == 'close':
        return 'close'
    if mtype == 'resize':
        cols, rows = msg.get('cols'), msg.get('rows')
        if type(cols) is int and type(rows) is int and ACCT_WS_MIN_COLS <= cols <= ACCT_WS_MAX_COLS and ACCT_WS_MIN_ROWS <= rows <= ACCT_WS_MAX_ROWS:
            return 'ok'
        return 'close'
    return 'close'


def _pump_pty(sock, proc, ws, ws_events, ws_utils, initial_bytes, *, timeout_sec=ACCT_WS_TIMEOUT,
              recheck=None, recheck_interval=None):
    """Stream non-tmux PTY output to WS with zero scrollback retention, chunk-safe OSC52 stripping,
    nonblocking queued writes, and periodic live grant/session rechecks."""
    stripper = _val.Osc52Stripper()
    interval = ACCT_WS_RECHECK_INTERVAL if recheck_interval is None else max(0.01, float(recheck_interval))
    deadline = time.monotonic() + max(0.1, float(timeout_sec))
    next_recheck = time.monotonic() + interval
    sel = selectors.DefaultSelector()
    stdout_fd = proc.stdout.fileno()
    stderr_fd = proc.stderr.fileno()
    os.set_blocking(stdout_fd, False)
    os.set_blocking(stderr_fd, False)
    ws_out = bytearray()
    ws_inflight = b''
    sock_read_want_write = False
    sock_write_want_read = False
    sock_eof = False
    stdout_open = True
    closing = False
    close_deadline = None
    sock_mask = 0
    pty_mask = 0
    reason = 'closed'

    def set_sock_mask():
        nonlocal sock_mask
        want_read = not sock_write_want_read
        want_write = bool(ws_inflight or ws_out) or sock_read_want_write
        if sock_write_want_read:
            want_read = True
            want_write = False
        mask = (selectors.EVENT_READ if want_read else 0) | (selectors.EVENT_WRITE if want_write else 0)
        if sock_eof or mask == 0:
            if sock_mask:
                sel.unregister(sock)
                sock_mask = 0
        elif sock_mask == 0:
            sel.register(sock, mask, 'ws')
            sock_mask = mask
        elif sock_mask != mask:
            sel.modify(sock, mask, 'ws')
            sock_mask = mask

    def set_pty_mask():
        nonlocal pty_mask
        want_out = stdout_open and not closing and (len(ws_out) + len(ws_inflight) < ACCT_WS_MAX_WS_OUT)
        if want_out and not pty_mask:
            sel.register(stdout_fd, selectors.EVENT_READ, 'out')
            pty_mask = selectors.EVENT_READ
        elif not want_out and pty_mask:
            sel.unregister(stdout_fd)
            pty_mask = 0

    def queue_ev(ev):
        nonlocal closing, reason
        try:
            data = ws.send(ev)
        except ws_utils.LocalProtocolError:
            return False
        if data:
            ws_out.extend(data)
        return True

    def begin_close(code, text, why, *, send_close=True):
        nonlocal closing, reason, close_deadline
        if closing:
            return
        closing = True
        reason = why
        close_deadline = time.monotonic() + ACCT_WS_CLOSE_TIMEOUT
        set_pty_mask()
        if send_close:
            queue_ev(ws_events.CloseConnection(code=code, reason=text))

    def flush_ws():
        nonlocal ws_inflight, sock_write_want_read, sock_eof, reason
        while ws_inflight or ws_out:
            if not ws_inflight:
                n = min(len(ws_out), ACCT_WS_CHUNK_SIZE)
                ws_inflight = bytes(ws_out[:n])
                del ws_out[:n]
            try:
                sent = sock.send(ws_inflight)
            except ssl.SSLWantReadError:
                sock_write_want_read = True
                return
            except (ssl.SSLWantWriteError, BlockingIOError):
                sock_write_want_read = False
                return
            except (ssl.SSLError, OSError):
                sock_write_want_read = False
                sock_eof = True
                if not closing:
                    reason = 'send-failed'
                return
            sock_write_want_read = False
            if sent <= 0:
                sock_eof = True
                if not closing:
                    reason = 'send-failed'
                return
            ws_inflight = ws_inflight[sent:]

    def check_live():
        if recheck is None:
            return True
        try:
            ok = bool(recheck())
        except (OSError, ValueError, _auth.Refused):
            ok = False
        if not ok:
            begin_close(1008, 'terminal grant invalid', 'grant-revoked')
            return False
        return True

    def process_ws_bytes(chunk):
        nonlocal reason
        ws.receive_data(chunk)
        for ev in ws.events():
            if isinstance(ev, ws_events.CloseConnection):
                if not closing:
                    begin_close(1000, '', 'ws-close', send_close=False)
                    queue_ev(ev.response())
                return False
            if isinstance(ev, ws_events.Ping):
                if not closing:
                    queue_ev(ev.response())
            elif isinstance(ev, ws_events.BytesMessage) and ev.data and not closing:
                if not check_live():
                    return False
                if proc.stdin and not proc.stdin.closed:
                    try:
                        proc.stdin.write(ev.data)
                        proc.stdin.flush()
                    except OSError:
                        begin_close(1000, 'session closed', 'pty-closed')
                        return False
            if isinstance(ev, ws_events.TextMessage) and not closing:
                if not check_live():
                    return False
                if _handle_client_text(ev.data, queue_ev, ws_events) == 'close':
                    begin_close(1000, '', 'client-close')
                    return False
        return True

    def read_ws():
        nonlocal sock_read_want_write, sock_eof, reason
        for _ in range(16):
            if sock_eof:
                return
            try:
                data = sock.recv(ACCT_WS_CHUNK_SIZE)
            except ssl.SSLWantWriteError:
                sock_read_want_write = True
                return
            except (BlockingIOError, ssl.SSLWantReadError):
                sock_read_want_write = False
                return
            except (OSError, ssl.SSLError):
                sock_read_want_write = False
                sock_eof = True
                if not closing:
                    reason = 'ws-error'
                return
            sock_read_want_write = False
            if not data:
                sock_eof = True
                if not closing:
                    reason = 'ws-eof'
                return
            try:
                if not process_ws_bytes(data):
                    return
            except ws_utils.ProtocolError:
                begin_close(1002, 'protocol error', 'protocol-error', send_close=False)
                return
            if closing or _term_ws_proto._term_ssl_pending(sock) == 0:
                return

    sel.register(stderr_fd, selectors.EVENT_READ, 'err')
    try:
        queue_ev(ws_events.TextMessage(data=ACCT_WS_META))
        flush_ws()
        if initial_bytes and not sock_eof:
            try:
                process_ws_bytes(initial_bytes)
            except ws_utils.ProtocolError:
                begin_close(1002, 'protocol error', 'protocol-error', send_close=False)
        while True:
            now = time.monotonic()
            if not closing and now >= deadline:
                begin_close(1000, 'timeout', 'timeout')
            if not closing and now >= next_recheck and check_live():
                next_recheck = now + interval
            if closing:
                flush_ws()
                if sock_eof or (not ws_inflight and not ws_out) or (close_deadline is not None and now >= close_deadline):
                    return reason
            elif sock_eof:
                return reason
            set_pty_mask()
            set_sock_mask()
            if not closing and not stdout_open and not ws_inflight and not ws_out:
                return reason
            target = close_deadline if closing and close_deadline is not None else min(deadline, next_recheck)
            wait = max(0.01, min(0.25, target - time.monotonic()))
            events = sel.select(timeout=wait)
            for key, mask in events:
                if key.data == 'ws':
                    if (mask & selectors.EVENT_READ) and sock_write_want_read:
                        flush_ws()
                    if (mask & selectors.EVENT_WRITE) and sock_read_want_write:
                        read_ws()
                    if (mask & selectors.EVENT_READ) and not sock_write_want_read:
                        read_ws()
                    if (mask & selectors.EVENT_WRITE) and (ws_inflight or ws_out):
                        flush_ws()
                elif key.data == 'out':
                    try:
                        chunk = os.read(stdout_fd, ACCT_WS_CHUNK_SIZE)
                    except BlockingIOError:
                        continue
                    except OSError:
                        chunk = b''
                    if not chunk:
                        tail = stripper.flush()
                        if tail:
                            queue_ev(ws_events.BytesMessage(data=tail))
                            flush_ws()
                        stdout_open = False
                        set_pty_mask()
                        if not closing:
                            begin_close(1000, 'session closed', 'pty-eof')
                    else:
                        clean = stripper.feed(chunk)
                        if clean:
                            queue_ev(ws_events.BytesMessage(data=clean))
                            flush_ws()
                elif key.data == 'err':
                    try:
                        err_chunk = os.read(stderr_fd, ACCT_WS_CHUNK_SIZE)
                    except BlockingIOError:
                        continue
                    except OSError:
                        err_chunk = b''
                    if not err_chunk:
                        sel.unregister(stderr_fd)
                    # Discard stderr without logging or forwarding so raw CLI output cannot leak secrets.
    finally:
        sel.close()


def _best_effort_cancel(handler, host, target, engine, run_main, job_id):
    script = _update._conv_cmd(run_main, engine, ['login', 'cancel', '--job', job_id, '--json'], remote=target is not None)
    argv = _ssh.host_argv(target, script)
    try:
        _control.run_script(argv, 10)
    except (subprocess.TimeoutExpired, OSError):
        pass


def _no_store_reply(handler, code, err_code):
    body = json.dumps({'ok': False, 'error': err_code, 'message': _val.error_message(err_code)}, separators=(',', ':')).encode()
    handler.wfile.write(handler.reply_head(code, 'application/json', body, {'Cache-Control': 'no-store'}))


def serve_opencode_ws(handler, path, user, store, session_key, flow_checker, wsproto_mod):
    """Handle GET /ws/accounts/login?job=<id>[&cols=<n>&rows=<n>] with terminal-grant gating and cleanup."""
    if path != '/ws/accounts/login':
        return _no_store_reply(handler, 404, 'no_active_job')
    parsed = parse_ws_query(urllib.parse.urlsplit(handler.path).query)
    if parsed is None:
        return _no_store_reply(handler, 400, 'invalid_input')
    job_id, cols, rows = parsed
    if not _term_ws_proto._term_ws_upgrade_ok(handler.headers):
        return _no_store_reply(handler, 400, 'invalid_input')
    ctx = {
        'peer_ip': handler.client_address[0],
        'host': handler.headers.get('Host', ''),
        'server_port': handler.server.server_address[1],
        'origin': handler.headers.get('Origin'),
        'cookies': handler.headers.get('Cookie', ''),
    }
    try:
        _state, grant_key, _grant = _require_grant(
            ctx['cookies'], peer_ip=ctx['peer_ip'], host=ctx['host'],
            server_port=ctx['server_port'], origin=ctx['origin'], store=store,
        )
    except _auth.Refused as e:
        return handler.reply(e.code, str(e), {'Cache-Control': 'no-store'})
    ticket = _term_ws_proto._term_ws_subprotocols(handler.headers)
    if ticket is None:
        return _no_store_reply(handler, 403, 'forbidden')
    reserved = reserve_ticket(
        ticket, grant_key=grant_key, session_key=session_key,
        user=user, job_id=job_id, origin=ctx['origin'], peer_ip=ctx['peer_ip'],
    )
    if reserved is None:
        return _no_store_reply(handler, 403, 'forbidden')
    rec, hold = reserved
    consumed = False
    proc = None
    reason = 'error'
    pty_rc = None
    host = target = engine = run_main = None
    try:
        if not flow_checker(job_id, user, session_key, rec['tokenHash']):
            return _no_store_reply(handler, 403, 'forbidden')
        try:
            host, target, engine, _records = _control.conveyor_host()
            run_main = engine if target is not None else _control.board_main()
        except ValueError:
            return _no_store_reply(handler, 503, 'host_unreachable')
        ws, ws_events, ws_utils, resp = _term_ws_proto._term_ws_accept(wsproto_mod, path, handler.headers)
        if ws is None:
            return _no_store_reply(handler, 400, 'invalid_input')
        consumed_rec = consume_ticket(
            ticket, hold, grant_key=grant_key, session_key=session_key,
            user=user, job_id=job_id, origin=ctx['origin'], peer_ip=ctx['peer_ip'],
        )
        if consumed_rec is None:
            return _no_store_reply(handler, 403, 'forbidden')
        consumed = True

        script = _update._conv_cmd(
            run_main, engine, ['login', 'pty', '--job', job_id, '--cols', str(int(cols)), '--rows', str(int(rows))],
            remote=target is not None,
        )
        argv = _ssh.host_argv(target, script)
        try:
            proc = subprocess.Popen(
                argv, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                start_new_session=True, close_fds=True,
            )
        except OSError:
            return _no_store_reply(handler, 500, 'host_start_failed')

        def recheck():
            fresh_store = _auth.read_store()
            if handler.authed(fresh_store) != user:
                return False
            if _auth.role_of(fresh_store, user) != 'admin':
                return False
            try:
                _require_grant(
                    ctx['cookies'], peer_ip=ctx['peer_ip'], host=ctx['host'],
                    server_port=ctx['server_port'], origin=ctx['origin'], store=fresh_store,
                )
            except _auth.Refused:
                return False
            return True

        handler.close_connection = True
        conn = handler.connection
        try:
            conn.settimeout(ACCT_WS_HANDSHAKE_TIMEOUT)
            conn.sendall(resp)
            conn.setblocking(False)
            initial_bytes = _term_ws_proto._term_drain_rfile(handler.rfile)
        except (OSError, ssl.SSLError, TimeoutError):
            reason = 'handshake-send-failed'
            return None
        _term_ws._term_ws_enable_nodelay(conn)
        reason = _pump_pty(
            conn, proc, ws, ws_events, ws_utils, initial_bytes,
            timeout_sec=ACCT_WS_TIMEOUT, recheck=recheck,
        )
        return None
    finally:
        if not consumed:
            release_ticket(ticket, hold)
        if proc is not None:
            _kill_proc_group(proc)
            pty_rc = proc.poll()
            _close_proc_pipes(proc)
        if consumed and host is not None and pty_rc != 0:
            _best_effort_cancel(handler, host, target, engine, run_main, job_id)
        del reason

# SPDX-License-Identifier: Apache-2.0
"""Shared loopback TLS server, isolated tmux server, and WebSocket handshake helpers
for terminal WebSocket tests (dashboard-term-ws.test.py, dashboard-term-ws-pump.test.py, dashboard-handlers-term-chain.test.py)."""
import functools
import http.client
import json
import os
import shutil
import socket
import ssl
import struct
import subprocess
import tempfile
import threading
import time

import dashboard_handlers as dh
from dashboard_handlers import ds


def read_http_head(sock, timeout=10.0):
    buf, deadline = bytearray(), time.monotonic() + timeout
    while b'\r\n\r\n' not in buf:
        sock.settimeout(max(0.05, deadline - time.monotonic()))
        chunk = sock.recv(8192)
        if not chunk:
            break
        buf.extend(chunk)
    return buf


def ws_handshake(sock, ws, path, *, host, origin=None, cookie='', subprotocols=None,
                 pipelined=(), timeout=10.0, ws_events=None):
    """Send a WS upgrade request over TLS and parse the HTTP response head.
    Returns (status, raw_head, raw_headers, headers, buf_bytes, body_rest)."""
    extra = ([] if origin is None else [(b'Origin', origin.encode('latin-1'))])
    extra += ([] if not cookie else [(b'Cookie', cookie.encode('latin-1'))])
    req = ws.send(ws_events.Request(host=host, target=path, subprotocols=list(subprotocols or ()), extra_headers=extra))
    sock.sendall(req + b''.join(pipelined))
    buf = read_http_head(sock, timeout)
    sep = buf.find(b'\r\n\r\n')
    if sep < 0:
        raise AssertionError(f'incomplete HTTP response: {bytes(buf)!r}')
    raw_head = bytes(buf[:sep])
    lines = raw_head.decode('latin-1').split('\r\n')
    status = int(lines[0].split(' ', 2)[1])
    raw_headers = []
    headers = {}
    for line in lines[1:]:
        k, _, v = line.partition(':')
        val = v.strip()
        raw_headers.append((k, val))
        headers[k.lower()] = val
    return status, raw_head, raw_headers, headers, bytes(buf), bytes(buf[sep + 4:])


def start_tls_server():
    """Start a loopback TLS Board server serving dh.OUT; return (srv, thread, port, origin, host)."""
    dh.quiet(ds.cli_make_cert, False)
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.minimum_version = ssl.TLSVersion.TLSv1_2
    ctx.load_cert_chain(ds.CERT, ds.KEY)
    srv = ds.Server(('127.0.0.1', 0), functools.partial(ds.Handler, directory=dh.OUT))
    port = srv.server_address[1]
    origin, host = f'https://127.0.0.1:{port}', f'127.0.0.1:{port}'
    srv.socket = ctx.wrap_socket(srv.socket, server_side=True, do_handshake_on_connect=False)
    thread = threading.Thread(target=srv.serve_forever, daemon=True)
    thread.start()
    return srv, thread, port, origin, host


def stop_tls_server(srv, thread):
    srv.shutdown()
    srv.server_close()
    thread.join(timeout=5)


def start_isolated_tmux(testcase, *, prefix, real_tmux, host_data, set_socket_env=False):
    """Start an isolated 0700 tmux server and point CONVEYOR_TERM_* at it.
    Returns (sock_dir, sock, tmux_env, saved_env)."""
    # Short isolated 0700 socket dir (< 85 bytes for Unix sun_path limits on macOS and Linux).
    sock_dir = tempfile.mkdtemp(prefix=prefix)
    os.chmod(sock_dir, 0o700)
    sock = os.path.join(sock_dir, 'tmux.sock')
    cfg = os.path.join(sock_dir, 'term.conf')
    dh.write(cfg, 'set-option -s exit-empty off\nset-option -s exit-unattached off\n'
                  'set-option -g status off\nset-option -g history-limit 10000\n', mode=0o600)
    tmux_env = {k: v for k, v in os.environ.items() if k != 'TMUX'}
    r = subprocess.run([real_tmux, '-S', sock, '-f', cfg, 'start-server'],
                       env=tmux_env, capture_output=True, text=True, check=False)
    testcase.assertEqual(r.returncode, 0, f'tmux start-server failed: {r.stderr!r}')
    dh.write(os.path.join(dh.M, 'conveyor', 'host.json'), json.dumps(host_data))
    keys = ('CONVEYOR_TERM_SOCKET_DIR', 'CONVEYOR_TERM_SOCKET', 'CONVEYOR_TERM_TMUX_BIN')
    saved = {k: os.environ.get(k) for k in keys}
    os.environ['CONVEYOR_TERM_SOCKET_DIR'] = sock_dir
    if set_socket_env:
        os.environ['CONVEYOR_TERM_SOCKET'] = sock
        os.environ['CONVEYOR_TERM_TMUX_BIN'] = real_tmux
    else:
        os.environ.pop('CONVEYOR_TERM_SOCKET', None)
        os.environ.pop('CONVEYOR_TERM_TMUX_BIN', None)
    return sock_dir, sock, tmux_env, saved


def stop_isolated_tmux(sock_dir, sock, tmux_env, saved, real_tmux):
    subprocess.run([real_tmux, '-N', '-S', sock, 'kill-server'],
                   env=tmux_env, capture_output=True, check=False)
    for k, v in saved.items():
        os.environ.pop(k, None) if v is None else os.environ.__setitem__(k, v)
    shutil.rmtree(sock_dir, ignore_errors=True)
    with ds.TERM_ATTACH_LOCK:
        ds.TERM_ATTACHMENTS.clear()


def ws_masked_text_frame(text):
    """Build a valid RFC 6455 masked client text frame (for pipelining right after HTTP upgrade headers)."""
    payload = text.encode('utf-8')
    mask, n = os.urandom(4), len(payload)
    if n < 126:
        hdr = bytes([0x81, 0x80 | n])
    elif n < 65536:
        hdr = bytes([0x81, 0x80 | 126]) + struct.pack('!H', n)
    else:
        hdr = bytes([0x81, 0x80 | 127]) + struct.pack('!Q', n)
    return hdr + mask + bytes(b ^ mask[i & 3] for i, b in enumerate(payload))


def make_open_ws_client(host, target, subprotocols, *, wsproto_mod, ws_events):
    ws = wsproto_mod.WSConnection(wsproto_mod.ConnectionType.CLIENT)
    req_bytes = ws.send(ws_events.Request(host=host, target=target, subprotocols=subprotocols))
    key = next(ln.split(b':', 1)[1].strip() for ln in req_bytes.split(b'\r\n')
               if ln.lower().startswith(b'sec-websocket-key:'))
    return ws, req_bytes, key


def make_server_ws(sid, *, ws_proto, ticket_prefix, wsproto_mod, ws_events):
    _, raw_up, _ = make_open_ws_client(
        '127.0.0.1', f'/ws/term/{sid}', [ws_proto, f'{ticket_prefix}tok'],
        wsproto_mod=wsproto_mod, ws_events=ws_events,
    )
    srv_ws = wsproto_mod.WSConnection(wsproto_mod.ConnectionType.SERVER)
    srv_ws.receive_data(raw_up)
    list(srv_ws.events())
    srv_ws.send(ws_events.AcceptConnection(subprotocol=ws_proto))
    return srv_ws


def synthetic_client_ws(host, target, subproto, *, wsproto_mod, ws_events, ws_utils):
    ws, _, key = make_open_ws_client(host, target, [subproto], wsproto_mod=wsproto_mod, ws_events=ws_events)
    resp = (
        b'HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n'
        b'Sec-WebSocket-Accept: ' + ws_utils.generate_accept_token(key)
        + b'\r\nSec-WebSocket-Protocol: ' + subproto.encode('ascii') + b'\r\n\r\n'
    )
    ws.receive_data(resp)
    list(ws.events())
    return ws


class FakeTlsSock:
    """Wraps a real nonblocking socket to inject SSLWantWriteError, SSLWantReadError, and pending()."""

    def __init__(self, sock, peer_sock, wake_bytes=b''):
        self._sock, self._peer, self._wake = sock, peer_sock, wake_bytes
        self._pend = []
        self.injected_rw = False
        self.injected_wr = False

    def fileno(self):
        return self._sock.fileno()

    def pending(self):
        return sum(len(x) for x in self._pend)

    def push_pending(self, data):
        self._pend.append(data)

    def recv(self, n):
        if not self.injected_rw:
            self.injected_rw = True
            raise ssl.SSLWantWriteError('renegotiate write')
        return self._pend.pop(0) if self._pend else self._sock.recv(n)

    def send(self, data):
        if not self.injected_wr:
            self.injected_wr = True
            if self._wake:
                self._peer.sendall(self._wake)
            raise ssl.SSLWantReadError('renegotiate read')
        return self._sock.send(data)


def audit_rows():
    return [json.loads(line) for line in dh.lines(dh.AU) if line.strip()]


def https_json(port, method, path, body=None, *, jar=None, origin=None, host=None):
    conn = http.client.HTTPSConnection('127.0.0.1', port, timeout=10, context=ssl._create_unverified_context())
    try:
        hdrs = {'Host': host or f'127.0.0.1:{port}'}
        if origin is not None:
            hdrs['Origin'] = origin
        if jar:
            hdrs['Cookie'] = jar.header()
        payload = json.dumps(body).encode() if body is not None else None
        if payload is not None:
            hdrs['Content-Type'] = 'application/json'
        conn.request(method, path, body=payload, headers=hdrs)
        resp = conn.getresponse()
        raw = resp.read()
        if jar is not None:
            jar.take(resp.msg)
        return resp.status, resp.msg, raw
    finally:
        conn.close()


def make_pump(testcase, sid, *, ws_proto, ticket_prefix, wsproto_mod, ws_events, ws_utils, sock=None):
    s_srv, s_cli = socket.socketpair()
    s_srv.setblocking(False)
    r_fd, w_fd = os.pipe()
    os.set_blocking(r_fd, False)
    os.set_blocking(w_fd, False)
    testcase.addCleanup(lambda: (s_srv.close(), s_cli.close(), os.close(r_fd), os.close(w_fd)))
    cli_ws = synthetic_client_ws('127.0.0.1', f'/ws/term/{sid}', ws_proto,
                                 wsproto_mod=wsproto_mod, ws_events=ws_events, ws_utils=ws_utils)
    srv_ws = make_server_ws(sid, ws_proto=ws_proto, ticket_prefix=ticket_prefix,
                            wsproto_mod=wsproto_mod, ws_events=ws_events)
    slot = ds._TermAttachment(sid, 'max', 1)
    pump = ds._TermWsPump(sock if sock is not None else s_srv, r_fd, srv_ws, ws_events, ws_utils,
                          cookies='', peer_ip='127.0.0.1',
                          host='127.0.0.1', server_port=8443, origin='https://127.0.0.1:8443',
                          slot=slot, session_id=sid)
    testcase.addCleanup(pump.sel.close)
    return pump, slot, cli_ws, s_srv


class WsTlsClient:
    """Real loopback TLS + wsproto client keeping raw 101 header bytes for exact assertion."""

    def __init__(self, port, path, *, wsproto_mod, ws_events, ws_utils, host=None, origin=None, cookie='',
                 subprotocols=None, pipelined_texts=None, timeout=10.0):
        self._ws_events = ws_events
        self._ws_utils = ws_utils
        self.host = host or f'127.0.0.1:{port}'
        self.ws = wsproto_mod.WSConnection(wsproto_mod.ConnectionType.CLIENT)
        self.raw_head, self.raw_body, self.raw_headers, self.headers = b'', b'', [], {}
        self.events, self.closed, self.close_event, self.eof = [], False, None, False
        raw = socket.create_connection(('127.0.0.1', port), timeout=timeout)
        self.sock = ssl._create_unverified_context().wrap_socket(raw, server_hostname='127.0.0.1')
        self.sock.settimeout(timeout)
        try:
            self._handshake(path, origin, cookie, subprotocols or [], pipelined_texts or [], timeout)
        except BaseException:
            self.sock.close()
            raise

    def _handshake(self, path, origin, cookie, subprotocols, pipelined, timeout):
        pipelined_frames = [ws_masked_text_frame(t) for t in pipelined]
        self.status, self.raw_head, self.raw_headers, self.headers, raw_buf, rest = ws_handshake(
            self.sock, self.ws, path, host=self.host, origin=origin, cookie=cookie,
            subprotocols=subprotocols, pipelined=pipelined_frames, timeout=timeout, ws_events=self._ws_events,
        )
        if self.status == 101:
            self._feed(raw_buf)
        else:
            self._read_error_body(rest)

    def _read_error_body(self, rest):
        self.raw_body = rest
        cl = self.headers.get('content-length')
        want = int(cl) if cl and cl.isdigit() else 0
        while len(self.raw_body) < want:
            chunk = self.sock.recv(min(4096, want - len(self.raw_body)))
            if not chunk:
                break
            self.raw_body += chunk

    def _feed(self, data):
        self.ws.receive_data(data)
        for ev in self.ws.events():
            if isinstance(ev, self._ws_events.CloseConnection):
                self.closed, self.close_event = True, ev
            self.events.append(ev)

    def send_json(self, obj):
        self.sock.sendall(self.ws.send(self._ws_events.TextMessage(data=json.dumps(obj))))

    def send_bytes(self, data):
        self.sock.sendall(self.ws.send(self._ws_events.BytesMessage(data=data)))

    def recv_more(self, timeout=5.0):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            self.sock.settimeout(min(0.25, max(0.05, deadline - time.monotonic())))
            try:
                chunk = self.sock.recv(32768)
            except TimeoutError:
                if self.events:
                    return True
                continue
            except (ssl.SSLZeroReturnError, ssl.SSLEOFError, OSError):
                self.eof = True
                return False
            if not chunk:
                self.eof = True
                return False
            self._feed(chunk)
            return True
        return False

    def pop_event(self, timeout=5.0):
        deadline = time.monotonic() + timeout
        while not self.events:
            left = deadline - time.monotonic()
            if left <= 0 or self.eof:
                return None
            self.recv_more(timeout=left)
        return self.events.pop(0)

    def wait_for_bytes(self, needle, timeout=6.0):
        buf, deadline = bytearray(), time.monotonic() + timeout
        while time.monotonic() < deadline:
            ev = self.pop_event(timeout=max(0.05, deadline - time.monotonic()))
            if ev is None or isinstance(ev, self._ws_events.CloseConnection):
                break
            if isinstance(ev, self._ws_events.BytesMessage):
                buf.extend(ev.data)
                if needle in buf:
                    return bytes(buf)
        raise AssertionError(f'did not see {needle!r} in PTY output (got {bytes(buf)!r})')

    def wait_close(self, timeout=5.0):
        deadline = time.monotonic() + timeout
        while not self.closed and not self.eof:
            if time.monotonic() >= deadline:
                raise AssertionError('WebSocket did not close in time')
            self.recv_more(timeout=max(0.05, deadline - time.monotonic()))
        return self.close_event

    def close(self):
        try:
            if self.status == 101 and not self.closed and not self.eof:
                self.closed = True
                try:
                    self.sock.sendall(self.ws.send(self._ws_events.CloseConnection(code=1000)))
                except (OSError, self._ws_utils.LocalProtocolError):
                    pass
        finally:
            try:
                self.sock.close()
            except OSError:
                pass

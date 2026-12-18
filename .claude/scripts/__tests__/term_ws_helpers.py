# SPDX-License-Identifier: Apache-2.0
"""Shared loopback TLS server, isolated tmux server, and WebSocket handshake helpers
for terminal WebSocket tests (dashboard-term-ws.test.py, dashboard-handlers-term-chain.test.py)."""
import functools
import json
import os
import shutil
import ssl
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
        ds.TERM_WRITERS.clear()

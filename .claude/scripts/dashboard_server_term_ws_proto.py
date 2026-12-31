# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: WebSocket subprotocol/handshake checks, TLS/rfile drain helpers, TIOCSWINSZ ioctl
# helper, and strict JSON control-frame parsers for the terminal WebSocket PTY bridge.
import fcntl
import importlib
import json
import re
import ssl
import struct
import termios

import dashboard_server_term_ws as _term_ws

TERM_WS_PROTO = 'conveyor-term-v1'
TERM_WS_TICKET_PREFIX = 'conveyor-ticket-'
TERM_WS_TICKET_TOK = re.compile(r'^[A-Za-z0-9_-]+$')
TERM_WS_MIN_COLS, TERM_WS_MAX_COLS = 1, 500
TERM_WS_MIN_ROWS, TERM_WS_MAX_ROWS = 1, 200


def _term_ws_subprotocols(headers, proto=TERM_WS_PROTO):
    """Strict allowlist parser for Sec-WebSocket-Protocol headers.
    Requires exactly two distinct tokens: `proto` and one conveyor-ticket-<tok>."""
    tokens = []
    for raw in headers.get_all('Sec-WebSocket-Protocol') or []:
        for part in raw.split(','):
            tok = part.strip(' \t')
            if not tok:
                return None
            tokens.append(tok)
    if len(tokens) != 2 or len(set(tokens)) != 2 or proto not in tokens:
        return None
    other = next(t for t in tokens if t != proto)
    if not other.startswith(TERM_WS_TICKET_PREFIX):
        return None
    ticket = other[len(TERM_WS_TICKET_PREFIX):]
    return ticket if TERM_WS_TICKET_TOK.fullmatch(ticket) else None


def _term_ws_upgrade_ok(headers):
    """Verify RFC 6455 HTTP/1.1 WebSocket upgrade headers before ticket consumption."""
    upgrade = {t.strip(' \t').lower() for raw in (headers.get_all('Upgrade') or []) for t in raw.split(',')}
    conn = {t.strip(' \t').lower() for raw in (headers.get_all('Connection') or []) for t in raw.split(',')}
    ver = (headers.get('Sec-WebSocket-Version') or '').strip()
    key = (headers.get('Sec-WebSocket-Key') or '').strip()
    return 'websocket' in upgrade and 'upgrade' in conn and ver == '13' and bool(key)


def _term_ws_accept(wsproto_mod, path, headers, proto=TERM_WS_PROTO):
    """Run wsproto's server handshake accepting ONLY `proto` (no extensions, never echoing the ticket)."""
    ws_events = importlib.import_module('wsproto.events')
    ws_utils = importlib.import_module('wsproto.utilities')
    ws = wsproto_mod.WSConnection(wsproto_mod.ConnectionType.SERVER)
    lines = [f'GET {path} HTTP/1.1']
    for name in ('Host', 'Upgrade', 'Connection', 'Sec-WebSocket-Key',
                 'Sec-WebSocket-Version', 'Sec-WebSocket-Protocol'):
        for val in headers.get_all(name) or []:
            lines.append(f'{name}: {val}')
    try:
        ws.receive_data(('\r\n'.join(lines) + '\r\n\r\n').encode('latin-1'))
        if not any(isinstance(ev, ws_events.Request) for ev in ws.events()):
            return None, None, None, None
        resp = ws.send(ws_events.AcceptConnection(
            subprotocol=proto,
            extensions=[],
            extra_headers=[(b'Cache-Control', b'no-store')],
        ))
    except (ws_utils.ProtocolError, ValueError, UnicodeEncodeError):
        return None, None, None, None
    return ws, ws_events, ws_utils, resp


def _term_drain_rfile(rfile):
    """Drain buffered bytes left in BaseHTTPRequestHandler.rfile after switching the socket nonblocking.
    Uses read1() so buffered bytes are returned before touching the raw socket and never dropped on WantRead."""
    chunks = []
    chunk_size = _term_ws.TERM_WS_CHUNK_SIZE
    while True:
        try:
            chunk = rfile.read1(chunk_size)
        except (BlockingIOError, ssl.SSLWantReadError, ssl.SSLWantWriteError):
            break
        if not chunk:
            break
        chunks.append(chunk)
    return b''.join(chunks)


def _term_ssl_pending(sock):
    """Return buffered decrypted TLS bytes waiting inside OpenSSL, or 0 for plain sockets."""
    pending = getattr(sock, 'pending', None)
    if not callable(pending):
        return 0
    try:
        n = pending()
    except (OSError, ssl.SSLError):
        return 0
    return n if isinstance(n, int) and n > 0 else 0


def _term_set_winsize(master_fd, cols, rows):
    """Apply terminal dimensions to the PTY master via TIOCSWINSZ."""
    fcntl.ioctl(master_fd, termios.TIOCSWINSZ, struct.pack('HHHH', rows, cols, 0, 0))


def _term_parse_window_size(stdout):
    """Strictly parse `#{window_width}\\t#{window_height}\\t#{status}` into (cols, pty_rows)
    including the session's status-line rows. Returns None on any unexpected or out-of-range shape."""
    line = (stdout or '').rstrip('\r\n')
    if not line or '\n' in line or '\r' in line:
        return None
    parts = line.split('\t')
    if len(parts) != 3:
        return None
    raw_w, raw_h, raw_status = parts
    if not (raw_w.isascii() and raw_w.isdigit() and raw_h.isascii() and raw_h.isdigit()):
        return None
    cols, win_rows = int(raw_w), int(raw_h)
    if cols <= 0 or win_rows <= 0:
        return None
    if raw_status in ('off', '0'):
        status_rows = 0
    elif raw_status in ('on', '1'):
        status_rows = 1
    elif raw_status.isascii() and raw_status.isdigit() and int(raw_status) <= 5:
        status_rows = int(raw_status)
    else:
        return None
    rows = win_rows + status_rows
    if not (TERM_WS_MIN_COLS <= cols <= TERM_WS_MAX_COLS
            and TERM_WS_MIN_ROWS <= rows <= TERM_WS_MAX_ROWS):
        return None
    return cols, rows


def _term_is_int(val):
    return isinstance(val, int) and not isinstance(val, bool)


def _term_parse_resize(msg):
    if set(msg) != {'type', 'cols', 'rows'}:
        return None, 'invalid-resize'
    cols, rows = msg['cols'], msg['rows']
    if not (_term_is_int(cols) and _term_is_int(rows)
            and TERM_WS_MIN_COLS <= cols <= TERM_WS_MAX_COLS
            and TERM_WS_MIN_ROWS <= rows <= TERM_WS_MAX_ROWS):
        return None, 'invalid-resize'
    return 'resize', (cols, rows)


def _term_parse_ack(msg):
    if set(msg) != {'type', 'bytes'} or not (_term_is_int(msg['bytes']) and msg['bytes'] > 0):
        return None, 'invalid-ack'
    return 'ack', msg['bytes']


def _term_parse_ping(msg):
    return ('ping', None) if set(msg) == {'type'} else (None, 'invalid-ping')


def _term_parse_copy_mode_track(msg):
    return ('copyModeTrack', None) if set(msg) == {'type'} else (None, 'invalid-copy-mode-track')


def _term_parse_exit_copy_mode(msg):
    return ('exitCopyMode', None) if set(msg) == {'type'} else (None, 'invalid-exit-copy-mode')


def _term_parse_user_input(msg):
    if set(msg) != {'type', 'data'} or not isinstance(msg['data'], str) or not msg['data']:
        return None, 'invalid-input'
    try:
        return 'userInput', msg['data'].encode('utf-8')
    except UnicodeEncodeError:
        return None, 'invalid-input'


_TERM_CTRL_PARSERS = {
    'resize': _term_parse_resize,
    'ack': _term_parse_ack,
    'ping': _term_parse_ping,
    'copyModeTrack': _term_parse_copy_mode_track,
    'exitCopyMode': _term_parse_exit_copy_mode,
    'userInput': _term_parse_user_input,
}


def _term_parse_control_msg(text):
    """Strict allowlist parser for text JSON control frames. Returns (kind, value) or (None, error_reason)."""
    try:
        msg = json.loads(text)
    except ValueError:
        return None, 'invalid-json'
    if not isinstance(msg, dict):
        return None, 'invalid-message'
    parser = _TERM_CTRL_PARSERS.get(msg.get('type'))
    return parser(msg) if parser is not None else (None, 'unknown-type')

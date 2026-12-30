# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: read-only site frameability check (GET /api/terms/frame-check?url=<url>)
# for /terminal's in-pane page panel (#4570). Resolves DNS, rejects non-public IPs on the initial host and
# every redirect hop, pins the connection to the validated IP, sends no cookies or auth, and caps total time at 4 s.
import http.client
import ipaddress
import socket
import ssl
import time
import urllib.parse

import dashboard_server_auth as _auth
import dashboard_server_base as _base
import dashboard_server_term_grants as _term_grants
import dashboard_server_term_policy as _term_policy

FRAME_CHECK_PATH = '/api/terms/frame-check'
FRAME_CHECK_TIMEOUT_SEC = 4.0
FRAME_CHECK_MAX_URL_LEN = 2048
FRAME_CHECK_MAX_REDIRECTS = 5
_REDIRECT_CODES = frozenset({301, 302, 303, 307, 308})
_ERR_HEADERS = {'X-Content-Type-Options': 'nosniff', 'Cache-Control': 'no-store'}
_REQUEST_HEADERS = {
    'User-Agent': 'Conveyor-Board-FrameCheck/1',
    'Accept': 'text/html,*/*;q=0.1',
    'Connection': 'close',
}


def _parse_query(query):
    """Strict allowlist parser for GET /api/terms/frame-check?url=<url>."""
    if not query:
        return None
    try:
        q = urllib.parse.parse_qs(query, keep_blank_values=True, strict_parsing=True)
    except ValueError:
        return None
    if set(q) != {'url'} or len(q['url']) != 1:
        return None
    raw = q['url'][0]
    if not raw or len(raw) > FRAME_CHECK_MAX_URL_LEN or _base.CONTROL_CHAR.search(raw):
        return None
    return raw


def _parse_target_url(raw):
    """Parse and validate an http/https URL without userinfo. Returns dict or None."""
    if not raw or len(raw) > FRAME_CHECK_MAX_URL_LEN or _base.CONTROL_CHAR.search(raw):
        return None
    try:
        parts = urllib.parse.urlsplit(raw)
    except ValueError:
        return None
    scheme = parts.scheme.lower()
    if scheme not in ('http', 'https'):
        return None
    if parts.username is not None or parts.password is not None:
        return None
    host = parts.hostname
    if not host:
        return None
    try:
        port = parts.port
    except ValueError:
        return None
    if port is None:
        port = 443 if scheme == 'https' else 80
    elif port < 1 or port > 65535:
        return None
    netloc_host = f'[{host}]' if ':' in host else host
    default_port = 443 if scheme == 'https' else 80
    host_hdr = netloc_host if port == default_port else f'{netloc_host}:{port}'
    origin = f'{scheme}://{host_hdr}'
    target = urllib.parse.urlunsplit(('', '', parts.path or '/', parts.query, ''))
    return {
        'scheme': scheme,
        'host': host,
        'port': port,
        'host_header': host_hdr,
        'origin': origin,
        'target': target,
        'href': urllib.parse.urlunsplit((scheme, host_hdr, parts.path or '/', parts.query, '')),
    }


def _is_public_ip(raw_ip):
    """Return canonical IP string only when raw_ip is strictly globally routable."""
    try:
        ip = ipaddress.ip_address(raw_ip)
    except ValueError:
        return None
    mapped = getattr(ip, 'ipv4_mapped', None)
    if mapped is not None:
        ip = mapped
    if (
        not ip.is_global
        or ip.is_private
        or ip.is_loopback
        or ip.is_link_local
        or ip.is_multicast
        or ip.is_reserved
        or ip.is_unspecified
    ):
        return None
    return ip.compressed


def _resolve_public_ip(host, port):
    """Resolve host via DNS and verify EVERY returned address is strictly public."""
    # Reject malformed/non-public literal forms before or alongside DNS lookup.
    try:
        infos = socket.getaddrinfo(host, port, type=socket.SOCK_STREAM)
    except OSError:
        return None, 'resolve-failed'
    if not infos:
        return None, 'resolve-failed'
    first_public = None
    for info in infos:
        addr = info[4][0] if info and len(info) > 4 and info[4] else ''
        # Strip IPv6 zone IDs (e.g., fe80::1%eth0) — zoned addresses are never global.
        if '%' in addr:
            return None, 'blocked-address'
        pub = _is_public_ip(addr)
        if pub is None:
            return None, 'blocked-address'
        if first_public is None:
            first_public = pub
    return first_public, None


class _PinnedHTTPSConnection(http.client.HTTPSConnection):
    """HTTPSConnection that dials a pre-validated IP while verifying TLS against server_hostname."""

    def __init__(self, ip, port, *, server_hostname, timeout, context):
        super().__init__(ip, port, timeout=timeout, context=context)
        self._server_hostname = server_hostname

    def connect(self):
        sock = socket.create_connection((self.host, self.port), self.timeout, self.source_address)
        try:
            self.sock = self._context.wrap_socket(sock, server_hostname=self._server_hostname)
        except Exception:
            sock.close()
            raise


def _open_pinned_connection(parsed, ip, timeout):
    if parsed['scheme'] == 'https':
        ctx = ssl.create_default_context()
        return _PinnedHTTPSConnection(ip, parsed['port'], server_hostname=parsed['host'], timeout=timeout, context=ctx)
    return http.client.HTTPConnection(ip, parsed['port'], timeout=timeout)


def _send_once(parsed, ip, method, deadline):
    remaining = deadline - time.monotonic()
    if remaining <= 0:
        raise TimeoutError('frame check timed out')
    conn = _open_pinned_connection(parsed, ip, remaining)
    try:
        headers = dict(_REQUEST_HEADERS)
        headers['Host'] = parsed['host_header']
        conn.request(method, parsed['target'], headers=headers)
        resp = conn.getresponse()
        return resp.status, resp.headers
    finally:
        conn.close()


def _parse_origin_header(raw):
    if not isinstance(raw, str) or not raw.strip():
        return None
    p = _parse_target_url(raw.strip())
    return (p['scheme'], p['host'].lower(), p['port'], p['origin']) if p else None


def _board_origin_of(handler):
    origin = _parse_origin_header(handler.headers.get('Origin'))
    if origin is not None:
        return origin
    name, port = _term_policy.term_parse_host(handler.headers.get('Host', ''))
    if name is None:
        return None
    scheme = 'https' if isinstance(getattr(handler, 'connection', None), ssl.SSLSocket) else 'http'
    eff = (443 if scheme == 'https' else 80) if port is None else port
    default_port = 443 if scheme == 'https' else 80
    netloc_host = f'[{name}]' if ':' in name else name
    host_hdr = netloc_host if eff == default_port else f'{netloc_host}:{eff}'
    return (scheme, name.lower(), eff, f'{scheme}://{host_hdr}')


def _host_source_matches(token, target_scheme, board):
    """Match a CSP frame-ancestors host-source or scheme-source against board=(scheme, host, port, origin)."""
    b_scheme, b_host, b_port, _ = board
    low = token.lower()
    if low == "'none'":
        return False
    if low == '*':
        return b_scheme in ('http', 'https')
    if low == "'self'":
        return False  # external target is never same-origin with Board
    if low in ('http:', 'https:'):
        return b_scheme == low[:-1]
    if low.endswith(':'):
        return False
    if '://' in low:
        s_scheme, rest = low.split('://', 1)
        if s_scheme != b_scheme:
            return False
    else:
        s_scheme = target_scheme
        if b_scheme != s_scheme and not (s_scheme == 'http' and b_scheme == 'https'):
            return False
        rest = low
    # Drop optional path part on host-source; CSP ignores path for frame-ancestors host matching.
    authority = rest.split('/', 1)[0]
    if not authority:
        return False
    if authority.startswith('['):
        end = authority.find(']')
        if end < 0:
            return False
        s_host = authority[1:end]
        tail = authority[end + 1:]
        s_port = tail[1:] if tail.startswith(':') else ''
    elif ':' in authority:
        s_host, s_port = authority.rsplit(':', 1)
    else:
        s_host, s_port = authority, ''
    if not s_host:
        return False
    if s_host == '*':
        host_ok = True
    elif s_host.startswith('*.'):
        suffix = s_host[1:]  # keeps leading dot
        host_ok = b_host.endswith(suffix) and len(b_host) > len(suffix)
    else:
        host_ok = b_host == s_host
    if not host_ok:
        return False
    if s_port == '*':
        return True
    if not s_port:
        return b_port == (443 if b_scheme == 'https' else 80)
    return s_port.isascii() and s_port.isdigit() and int(s_port) == b_port


def _can_frame_headers(headers, target_parsed, board):
    """Evaluate X-Frame-Options and Content-Security-Policy frame-ancestors headers."""
    xfo_values = headers.get_all('X-Frame-Options') or []
    for raw in xfo_values:
        for part in raw.split(','):
            val = part.strip().lower()
            if not val:
                continue
            if val in ('deny', 'sameorigin') or val.startswith('allow-from'):
                return False, 'x-frame-options'
    csp_values = headers.get_all('Content-Security-Policy') or []
    for raw in csp_values:
        for policy in raw.split(','):
            for directive in policy.split(';'):
                tokens = directive.strip().split()
                if not tokens or tokens[0].lower() != 'frame-ancestors':
                    continue
                sources = tokens[1:]
                if not sources:
                    return False, 'frame-ancestors'
                if board is None:
                    # Without a known Board origin, only wildcard or matching scheme allows framing.
                    if not any(s.lower() == '*' for s in sources):
                        return False, 'frame-ancestors'
                elif not any(_host_source_matches(s, target_parsed['scheme'], board) for s in sources):
                    return False, 'frame-ancestors'
    return True, 'ok'


def _probe_url(raw_url, board):
    """Follow up to FRAME_CHECK_MAX_REDIRECTS hops checking framing headers. Returns (http_status, payload)."""
    deadline = time.monotonic() + FRAME_CHECK_TIMEOUT_SEC
    current = _parse_target_url(raw_url)
    if current is None:
        return 400, {'allowed': False, 'reason': 'bad-url', 'error': 'Invalid URL.'}
    for hop in range(FRAME_CHECK_MAX_REDIRECTS + 1):
        ip, err = _resolve_public_ip(current['host'], current['port'])
        if err == 'blocked-address':
            return 400, {'allowed': False, 'reason': 'blocked-address', 'error': 'Refused: private or local address.'}
        if err is not None:
            return 502, {'allowed': False, 'reason': err, 'error': 'Could not resolve site.'}
        try:
            status, headers = _send_once(current, ip, 'HEAD', deadline)
            if status in (405, 501):
                status, headers = _send_once(current, ip, 'GET', deadline)
        except TimeoutError:
            return 502, {'allowed': False, 'reason': 'timeout', 'error': 'Site check timed out.'}
        except http.client.InvalidURL:
            if hop == 0:
                return 400, {'allowed': False, 'reason': 'bad-url', 'error': 'Invalid URL.'}
            return 502, {'allowed': False, 'reason': 'bad-redirect', 'error': 'Invalid redirect.'}
        except (OSError, http.client.HTTPException, UnicodeEncodeError):
            return 502, {'allowed': False, 'reason': 'unreachable', 'error': 'Could not reach site.'}
        if status in _REDIRECT_CODES:
            loc = headers.get('Location')
            if not loc:
                return 502, {'allowed': False, 'reason': 'bad-redirect', 'error': 'Invalid redirect.'}
            try:
                nxt = urllib.parse.urljoin(current['href'], loc.strip())
            except ValueError:
                return 502, {'allowed': False, 'reason': 'bad-redirect', 'error': 'Invalid redirect.'}
            parsed_next = _parse_target_url(nxt)
            if parsed_next is None:
                return 400, {'allowed': False, 'reason': 'blocked-redirect', 'error': 'Refused: unsupported redirect.'}
            current = parsed_next
            continue
        allowed, reason = _can_frame_headers(headers, current, board)
        return 200, {
            'origin': current['origin'],
            'allowed': allowed,
            'reason': reason,
            'checkedAt': int(time.time() * 1000),
        }
    return 502, {'allowed': False, 'reason': 'too-many-redirects', 'error': 'Too many redirects.'}


def term_frame_check_get(handler):
    """GET /api/terms/frame-check?url=<url>: check whether an external site allows iframe embedding."""
    store = _auth.read_store()
    user = handler.authed(store)
    if not user:
        handler._term_audit('term-frame-check', '-', result='refused', status=401, reason='unauthenticated')
        return handler.reply(401, 'log in to use terminals', _ERR_HEADERS)
    grant = _term_grants.term_check_grant(
        handler.headers.get('Cookie', ''),
        peer_ip=handler.client_address[0],
        host=handler.headers.get('Host', ''),
        server_port=handler.server.server_address[1],
        origin=handler.headers.get('Origin'),
        require_origin=False,
        store=store,
    )
    if grant is None:
        state = _term_policy.term_policy_state(store, _term_policy.read_term_policy())
        if state['enabled'] and state['mode'] == 'local' and _auth.role_of(store, user) != 'admin':
            handler._term_audit('term-frame-check', user, result='refused', status=403, reason='admin-required')
            return handler.reply(403, 'admin access is required to use terminals', _ERR_HEADERS)
        handler._term_audit('term-frame-check', user, result='refused', status=403, reason='grant-required')
        return handler.reply(403, 'terminal access is locked: unlock terminals first', _ERR_HEADERS)
    raw_url = _parse_query(urllib.parse.urlsplit(handler.path).query)
    if raw_url is None:
        return handler.json_reply(400, {'allowed': False, 'reason': 'bad-url', 'error': 'Invalid url parameter.'}, _ERR_HEADERS)
    status, payload = _probe_url(raw_url, _board_origin_of(handler))
    if status == 200:
        origin_req = _parse_target_url(raw_url)
        if origin_req is not None:
            payload['origin'] = origin_req['origin']
    return handler.json_reply(status, payload, _ERR_HEADERS)

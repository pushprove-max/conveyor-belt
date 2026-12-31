# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: managed Tailscale Serve HTTPS lifecycle, exact remote-origin allowlisting,
# and uninstall cleanup. The QR pairing API lives in dashboard_server_remote_pair.py.
import fcntl
import http.client
import json
import os
import re
import ssl
import subprocess
import sys

SERVE_PORTS = (443, 8443)
TAILSCALE_PATHS = (
    '/usr/local/bin/tailscale',
    '/opt/homebrew/bin/tailscale',
    '/Applications/Tailscale.app/Contents/MacOS/Tailscale',
)
TAILSCALE_TIMEOUT = 15
PROBE_TIMEOUT = 10
MAX_REMOTE_BODY = 4096
_LOOPBACK_HOSTS = frozenset({'', '127.0.0.1', 'localhost', '::1', '0.0.0.0', '::'})
_OPERATOR_DENIAL_RE = re.compile(
    r'access denied|permission denied|not an operator|set --operator|requires? (?:root|sudo|operator)',
    re.IGNORECASE,
)


def _norm_dns(name):
    if not isinstance(name, str):
        return ''
    return name.strip().rstrip('.').lower()


def _split_host_port(addr):
    """Parse 'host:port' or '[ipv6]:port' into (lower_host, int_port) or (None, None)."""
    if not isinstance(addr, str) or ':' not in addr:
        return None, None
    text = addr.strip()
    if text.startswith('['):
        end = text.find(']')
        if end < 1 or end + 2 > len(text) or text[end + 1] != ':':
            return None, None
        host, port_s = text[1:end], text[end + 2:]
    else:
        host, _, port_s = text.rpartition(':')
    if not port_s.isascii() or not port_s.isdigit():
        return None, None
    port = int(port_s)
    return (host.lower(), port) if 1 <= port <= 65535 else (None, None)


def _board_backend_url(board_port):
    return f'https+insecure://127.0.0.1:{int(board_port)}'


def _origin_for(fqdn, port):
    return f'https://{fqdn}' if int(port) == 443 else f'https://{fqdn}:{int(port)}'


def _origin_host(origin):
    if not isinstance(origin, str) or not origin.startswith('https://'):
        return None
    netloc = origin[len('https://'):]
    if netloc.startswith('['):
        end = netloc.find(']')
        return netloc[1:end].lower() if end > 1 else None
    host, _, _ = netloc.partition(':')
    return host.lower() or None


def _read_json_file(path):
    with open(path, encoding='utf-8') as f:
        data = json.load(f)
    return data if isinstance(data, dict) else {}


def _validate_remote_record(raw):
    """Validate a stored {'origin', 'port'} dict using stdlib only; return normalized dict or None."""
    if not isinstance(raw, dict):
        return None
    origin, port = raw.get('origin'), raw.get('port')
    if not isinstance(origin, str) or isinstance(port, bool) or not isinstance(port, int) or port not in SERVE_PORTS:
        return None
    if not origin.startswith('https://') or any(ord(c) <= 32 or ord(c) >= 127 for c in origin):
        return None
    netloc = origin[len('https://'):]
    if any(ch in netloc for ch in ('/', '?', '#', '@', '\\')):
        return None
    if netloc.startswith('['):
        return None
    host, sep, port_s = netloc.partition(':')
    if not host or host != host.lower():
        return None
    if port == 443:
        if sep:
            return None
    else:
        if not sep or port_s != str(port):
            return None
    return {'origin': origin, 'port': port}


def _tailscale_target():
    """Single source of truth for tailscale CLI path, base socket args, and managed flag."""
    import dashboard_server_remote_install as _install
    return _install.tailscale_target(TAILSCALE_PATHS)


def find_tailscale():
    """Return the first executable tailscale CLI path in PATH or known install locations, else None."""
    return _tailscale_target()[0]


def _with_socket_args(args, base_args=None):
    if args and isinstance(args[0], str) and args[0].startswith('--socket='):
        return list(args)
    if base_args is None:
        _, base_args, _ = _tailscale_target()
    return [*base_args, *args]


def _run_ts(ts_path, args, timeout=TAILSCALE_TIMEOUT):
    return subprocess.run(
        [ts_path, *_with_socket_args(args)],
        capture_output=True,
        text=True,
        timeout=timeout,
        check=False,
    )


def _run_ts_json(ts_path, args, timeout=TAILSCALE_TIMEOUT, allow_empty=False, base_args=None):
    """Run a tailscale command expecting JSON output; return (dict_or_None, error_str_or_None)."""
    import dashboard_server_remote_signin as _signin
    full_args = _with_socket_args(args, base_args=base_args)
    label = ' '.join(a for a in full_args if not a.startswith('--socket=')) or 'command'
    try:
        proc = _run_ts(ts_path, full_args, timeout=timeout)
    except subprocess.TimeoutExpired:
        return None, f'tailscale {label} timed out after {timeout}s'
    except (OSError, subprocess.SubprocessError) as e:
        detail = _signin.scrub_error_text(getattr(e, 'strerror', None) or str(e))
        return None, f'tailscale {label} failed: {detail}'
    if proc.returncode != 0:
        msg = _signin.last_error_line(proc.stderr or proc.stdout, f'exit {proc.returncode}')
        return None, f'tailscale {label} failed: {msg}'
    out = proc.stdout.strip()
    if not out:
        return ({}, None) if allow_empty else (None, f'tailscale {label} returned empty output')
    try:
        data = json.loads(out)
    except ValueError:
        return None, f'tailscale {label} returned invalid JSON'
    if not isinstance(data, dict):
        return None, f'tailscale {label} returned unexpected JSON shape'
    return data, None


def _parse_ts_status(data):
    """Parse `tailscale status --json` into readiness fields."""
    import dashboard_server_remote_probe as _probe
    backend_state = data.get('BackendState') if isinstance(data.get('BackendState'), str) else None
    running = backend_state == 'Running'
    self_obj = data.get('Self') if isinstance(data.get('Self'), dict) else {}
    fqdn = _norm_dns(self_obj.get('DNSName')) or None
    tailnet = data.get('CurrentTailnet') if isinstance(data.get('CurrentTailnet'), dict) else {}
    magic_dns = tailnet.get('MagicDNSEnabled') is True
    raw_certs = data.get('CertDomains')
    cert_domains = []
    if isinstance(raw_certs, list):
        for item in raw_certs:
            norm = _norm_dns(item)
            if norm and norm not in cert_domains:
                cert_domains.append(norm)
    cert_ready = bool(fqdn and fqdn in cert_domains)
    ready = bool(running and fqdn and magic_dns and cert_ready)
    return {
        'running': running,
        'backendState': backend_state,
        'fqdn': fqdn,
        'tailscaleIp': _probe.pick_tailscale_ip(self_obj, data),
        'magicDns': magic_dns,
        'certDomains': cert_domains,
        'certReady': cert_ready,
        'ready': ready,
    }


def _iter_serve_maps(serve_obj):
    if not isinstance(serve_obj, dict):
        return
    yield serve_obj, False
    fg = serve_obj.get('Foreground')
    if isinstance(fg, dict):
        for sub in fg.values():
            if isinstance(sub, dict):
                yield sub, True


def _parse_serve_status(serve_obj, board_port, expected_host=None):
    """Inspect top-level and Foreground serve maps for 443/8443 ownership, conflicts, Funnel, and raw --tcp forwards."""
    want_proxy = _board_backend_url(board_port)
    want_port = int(board_port)
    want_host = _norm_dns(expected_host) or None
    ports = {
        str(p): {'port': p, 'status': 'free', 'owned': False, 'conflict': False, 'funnel': False, 'detail': None}
        for p in SERVE_PORTS
    }
    web_entries = {p: [] for p in SERVE_PORTS}
    tcp_non_https = {p: False for p in SERVE_PORTS}
    tcp_seen = {p: False for p in SERVE_PORTS}
    tcp_fg = {p: False for p in SERVE_PORTS}
    funnel_active = False
    tcp_forward_alert = False
    alerts = []

    for smap, is_fg in _iter_serve_maps(serve_obj):
        tcp = smap.get('TCP')
        if isinstance(tcp, dict):
            for pk, cfg in tcp.items():
                p = int(pk) if isinstance(pk, str) and pk.isascii() and pk.isdigit() else None
                if isinstance(cfg, dict):
                    for fwd_key in ('TCPForward', 'TLSTerminatedTCPForward'):
                        target = cfg.get(fwd_key)
                        if isinstance(target, str) and target.strip():
                            th, tp = _split_host_port(target)
                            if tp == want_port and th in _LOOPBACK_HOSTS:
                                tcp_forward_alert = True
                                alerts.append(
                                    f'Raw --tcp forward on port {pk} points directly to the Board port ({target}).'
                                )
                    if p in SERVE_PORTS:
                        tcp_seen[p] = True
                        if is_fg:
                            tcp_fg[p] = True
                        if cfg.get('HTTPS') is not True or any(
                            cfg.get(k) for k in ('HTTP', 'TCPForward', 'TLSTerminatedTCPForward')
                        ):
                            tcp_non_https[p] = True
                elif p in SERVE_PORTS:
                    tcp_seen[p] = True
                    tcp_non_https[p] = True
                    if is_fg:
                        tcp_fg[p] = True

        allow_funnel = smap.get('AllowFunnel')
        if isinstance(allow_funnel, dict):
            for hp, on in allow_funnel.items():
                if on:
                    funnel_active = True
                    _, fp = _split_host_port(hp)
                    if fp in SERVE_PORTS:
                        ports[str(fp)]['funnel'] = True

        web = smap.get('Web')
        if isinstance(web, dict):
            for hp, entry in web.items():
                wh, wp = _split_host_port(hp)
                if wp in SERVE_PORTS:
                    handlers = entry.get('Handlers') if isinstance(entry, dict) else None
                    web_entries[wp].append((_norm_dns(wh), handlers, is_fg))

    if funnel_active:
        alerts.append('Tailscale Funnel is enabled on this machine.')

    owned_port = None
    for p in SERVE_PORTS:
        info = ports[str(p)]
        entries = web_entries[p]
        occupied = tcp_seen[p] or bool(entries) or info['funnel']
        is_owned = False
        if not info['funnel'] and not tcp_non_https[p] and not tcp_fg[p] and len(entries) == 1:
            ehost, handlers, is_fg = entries[0]
            root = handlers.get('/') if isinstance(handlers, dict) and set(handlers) == {'/'} else None
            host_ok = (want_host is None) or (ehost == want_host)
            if (not is_fg and host_ok and isinstance(root, dict)
                    and set(root) == {'Proxy'} and root.get('Proxy') == want_proxy):
                is_owned = True
        if info['funnel']:
            info['status'] = 'funnel'
            info['detail'] = f'Port {p} has Tailscale Funnel enabled.'
        elif is_owned:
            info['status'] = 'owned'
            info['owned'] = True
            if owned_port is None:
                owned_port = p
        elif occupied:
            info['status'] = 'conflict'
            info['conflict'] = True
            info['detail'] = f'Port {p} is already in use by another Tailscale Serve handler.'

    return {
        'ports': ports,
        'ownedPort': owned_port,
        'funnelActive': funnel_active,
        'tcpForwardAlert': tcp_forward_alert,
        'alerts': alerts,
    }


def _expected_host(status_info, saved):
    return status_info.get('fqdn') or (_origin_host(saved['origin']) if saved else None)


def _port_owned(serve_obj, port, board_port, expected_host=None):
    parsed = _parse_serve_status(serve_obj, board_port, expected_host=expected_host)
    return bool(parsed['ports'].get(str(int(port)), {}).get('owned'))


def _turn_serve_off(ts_path, port, base_args=None):
    """Run `tailscale serve --https=<port> off`; return error string or None."""
    import dashboard_server_remote_signin as _signin
    full_args = _with_socket_args(['serve', f'--https={int(port)}', 'off'], base_args=base_args)
    try:
        proc = _run_ts(ts_path, full_args)
    except subprocess.TimeoutExpired:
        return f'tailscale serve off timed out after {TAILSCALE_TIMEOUT}s'
    except (OSError, subprocess.SubprocessError) as e:
        detail = _signin.last_error_line(getattr(e, 'strerror', None) or str(e), 'command failed')
        return f'tailscale serve off failed: {detail}'
    if proc.returncode != 0:
        msg = _signin.last_error_line(proc.stderr or proc.stdout, f'exit {proc.returncode}')
        return f'tailscale serve off failed: {msg}'
    return None


def _turn_off_owned_ports(ts_path, serve_data, board_port, expected_host, base_args=None):
    """Turn off every port in SERVE_PORTS owned by this Board; return (turned_off_ports, error_str_or_None)."""
    turned_off = []
    for p in SERVE_PORTS:
        if _port_owned(serve_data, p, board_port, expected_host=expected_host):
            off_err = _turn_serve_off(ts_path, p, base_args=base_args)
            if off_err:
                return turned_off, off_err
            turned_off.append(p)
    return turned_off, None


def _probe_isolation(fqdn, port, board_port, timeout=PROBE_TIMEOUT, ts_path=None, base_args=None,
                     target_ip=None, cancel_event=None, stop_event=None):
    """Probe https://<fqdn>[:<port>]/me with forged Host and hop-by-hop X-Forwarded-* headers.
    Uses `tailscale nc` for the managed daemon (ts_path provided) and direct TLS for system Tailscale.
    Returns ('status', http_code) or ('error', reason)."""
    if ts_path:
        import dashboard_server_remote_probe as _probe
        return _probe.probe_via_nc(
            fqdn, port, board_port, ts_path, base_args, target_ip,
            timeout=timeout, cancel_event=cancel_event, stop_event=stop_event,
        )
    conn = None
    try:
        ctx = ssl.create_default_context()
        conn = http.client.HTTPSConnection(fqdn, int(port), timeout=timeout, context=ctx)
        conn.putrequest('GET', '/me', skip_host=True, skip_accept_encoding=True)
        conn.putheader('Host', f'localhost:{int(board_port)}')
        conn.putheader('Connection', 'X-Forwarded-Host, X-Forwarded-For')
        conn.endheaders()
        resp = conn.getresponse()
        resp.read()
        return 'status', resp.status
    except (OSError, ssl.SSLError, TimeoutError, http.client.HTTPException) as e:
        return 'error', str(e) or type(e).__name__
    finally:
        if conn is not None:
            try:
                conn.close()
            except OSError:
                pass


# --- Saved remote config & origin allowlist ---

def saved_remote(store=None):
    """Validated saved {'origin', 'port'} from dashboard-auth.json, or None."""
    import dashboard_server_auth as _auth
    import dashboard_server_term_policy as _term_policy
    st = _auth.read_store() if store is None else store
    rec = _validate_remote_record(st.get('remote') if isinstance(st, dict) else None)
    if rec is None:
        return None
    norm = _term_policy.term_normalize_origin(rec['origin'])
    return rec if norm == rec['origin'] else None


def saved_remote_origin(store=None):
    """Exact saved Tailscale Serve HTTPS origin, or None when remote access is disabled or invalid."""
    rec = saved_remote(store)
    return rec['origin'] if rec else None


def enrolled_term_origin():
    """Active enrolled HTTPS origin from dashboard-term.json, or None when absent, off, unpinned, or invalid."""
    import dashboard_server_term_policy as _term_policy
    pol = _term_policy.read_term_policy()
    if not isinstance(pol, dict) or pol.get('mode') not in ('local', 'admin-mfa') or not pol.get('origin'):
        return None
    state = _term_policy.term_policy_state(policy=pol)
    return state['origin'] if state['enabled'] else None


def extra_origin_ok(origin):
    """Whether origin exactly matches the active enrolled terminal origin or saved Tailscale Serve origin."""
    if not isinstance(origin, str) or not origin:
        return False
    return origin == enrolled_term_origin() or origin == saved_remote_origin()


# --- Readiness & Serve HTTP routes ---

def remote_status(board_port, store=None):
    """Collect on-demand Tailscale CLI, readiness, Serve port state, managed install state, and saved remote config."""
    import dashboard_server_auth as _auth
    import dashboard_server_remote_install as _install
    import dashboard_server_remote_pair as _remote_pair
    st = _auth.read_store() if store is None else store
    saved = saved_remote(st)
    ts_path = find_tailscale()
    _, base_args, managed = _tailscale_target()
    install_job = _install.job_public_state()
    out = {
        'installed': ts_path is not None,
        'path': ts_path,
        'managed': managed,
        'systemInstalled': bool(ts_path and not managed),
        'installSupported': _install.install_supported(TAILSCALE_PATHS),
        'platform': _install._host_os(),
        'install': install_job,
        'running': False,
        'backendState': None,
        'fqdn': None,
        'magicDns': False,
        'certDomains': [],
        'certReady': False,
        'ready': False,
        'enabled': saved is not None,
        'origin': saved['origin'] if saved else None,
        'port': saved['port'] if saved else None,
        'ownedPort': None,
        'ports': {
            str(p): {'port': p, 'status': 'free', 'owned': False, 'conflict': False, 'funnel': False, 'detail': None}
            for p in SERVE_PORTS
        },
        'funnelActive': False,
        'tcpForwardAlert': False,
        'alerts': [],
        'statusError': None,
        'serveError': None,
        'activePairing': _remote_pair.active_pairing_summary(st),
    }
    if not ts_path:
        return out
    if managed and install_job and install_job.get('active') and install_job.get('step', 0) < 3 and not os.path.exists(_install.ts_socket_path()):
        return out
    status_data, status_err = _run_ts_json(ts_path, ['status', '--json'], base_args=base_args)
    if status_err:
        out['statusError'] = status_err
    else:
        out.update(_parse_ts_status(status_data))
    serve_data, serve_err = _run_ts_json(ts_path, ['serve', 'status', '--json'], allow_empty=True, base_args=base_args)
    if serve_err:
        out['serveError'] = serve_err
    else:
        out.update(_parse_serve_status(serve_data, board_port, expected_host=_expected_host(out, saved)))
    return out


def _require_remote_admin(handler, *, write=False):
    """Validate optional own_page(), authed(), and admin role. Returns (store, user) or None after replying."""
    import dashboard_server_auth as _auth
    if write and not handler.own_page():
        handler.send_error(403)
        return None
    store = _auth.read_store()
    user = handler.authed(store)
    if not user:
        handler.reply(401, 'log in to manage remote access')
        return None
    if _auth.role_of(store, user) != 'admin':
        handler.reply(403, 'only an admin manages remote access')
        return None
    return store, user


def handle_get(handler, path):
    if path != '/api/remote':
        return handler.send_error(404)
    got = _require_remote_admin(handler, write=False)
    if got is None:
        return None
    store, _ = got
    return handler.json_reply(200, remote_status(handler.server.server_address[1], store), {'Cache-Control': 'no-store'})


def handle_post(handler, path):
    if path == '/api/remote':
        return _handle_remote_post(handler)
    if path == '/api/remote/install':
        return _handle_install_post(handler)
    if path == '/api/remote/install/cancel':
        return _handle_install_cancel(handler)
    if path == '/api/remote/remove':
        return _handle_remote_remove(handler)
    if path == '/api/remote/pair':
        import dashboard_server_remote_pair as _remote_pair
        return _remote_pair.handle_pair_create(handler)
    return handler.send_error(404)


def _handle_install_post(handler):
    import dashboard_server_remote_install as _install
    got = _require_remote_admin(handler, write=True)
    if got is None:
        return None
    _, user = got
    body = handler.json_body(MAX_REMOTE_BODY)
    if body is None:
        return None
    action = body.get('action', 'start')
    if set(body) - {'action'} or action not in ('start', 'retry'):
        return handler.json_reply(400, {'error': 'action must be start or retry'})
    code, payload = _install.start_install(
        handler.server.server_address[1], user, TAILSCALE_PATHS, retry=(action == 'retry'),
    )
    return handler.json_reply(code, payload, {'Cache-Control': 'no-store'})


def _handle_install_cancel(handler):
    import dashboard_server_remote_install as _install
    got = _require_remote_admin(handler, write=True)
    if got is None:
        return None
    body = handler.json_body(MAX_REMOTE_BODY)
    if body is None:
        return None
    if body:
        return handler.send_error(400)
    res = _install.cancel_install()
    return handler.json_reply(200 if res.get('ok') else 502, res, {'Cache-Control': 'no-store'})


def _handle_remote_remove(handler):
    import dashboard_server_base as _base
    import dashboard_server_remote_install as _install
    import dashboard_server_remote_pair as _remote_pair
    got = _require_remote_admin(handler, write=True)
    if got is None:
        return None
    _, user = got
    body = handler.json_body(MAX_REMOTE_BODY)
    if body is None:
        return None
    if body:
        return handler.send_error(400)
    res = _install.remove_managed(handler.server.server_address[1], TAILSCALE_PATHS, actor=user)
    if res.get('removed'):
        with _base.LOGIN:
            _remote_pair.clear_pairing()
    return handler.json_reply(200, res, {'Cache-Control': 'no-store'})


def handle_delete(handler, path):
    import dashboard_server_remote_pair as _remote_pair
    return _remote_pair.handle_delete(handler, path)


def _handle_remote_post(handler):
    got = _require_remote_admin(handler, write=True)
    if got is None:
        return None
    store, user = got
    body = handler.json_body(MAX_REMOTE_BODY)
    if body is None:
        return None
    action = body.get('action')
    if action == 'enable':
        if set(body) - {'allowPort8443'} != {'action'} or not isinstance(body.get('allowPort8443', False), bool):
            return handler.send_error(400)
        return _remote_enable(handler, user, bool(body.get('allowPort8443', False)))
    if action == 'disable':
        if set(body) != {'action'}:
            return handler.send_error(400)
        return _remote_disable(handler, store, user)
    return handler.json_reply(400, {'error': 'action must be enable or disable'})


def _select_serve_port(serve_info, allow_8443):
    """Choose 443 (preferred) or opt-in 8443, or return (None, response_dict)."""
    p443 = serve_info['ports']['443']
    if p443['status'] in ('free', 'owned'):
        return 443, None
    if not allow_8443:
        return None, {
            'ok': False,
            'error': p443['detail'] or 'Port 443 is already occupied by another Tailscale Serve handler.',
            'portConflict': 443,
            'funnel': p443['funnel'],
        }
    p8443 = serve_info['ports']['8443']
    if p8443['status'] in ('free', 'owned'):
        return 8443, None
    return None, {
        'ok': False,
        'error': 'Both ports 443 and 8443 are occupied by other Tailscale Serve handlers.',
        'portConflict': 8443,
        'funnel': p8443['funnel'],
    }


def _check_enable_ready(ts_path, board_port):
    if not ts_path:
        return None, (409, {'ok': False, 'error': 'Tailscale CLI was not found on this machine.'})
    status_data, status_err = _run_ts_json(ts_path, ['status', '--json'])
    if status_err:
        return None, (502, {'ok': False, 'error': status_err})
    ts_info = _parse_ts_status(status_data)
    if not ts_info['running']:
        return None, (409, {'ok': False, 'error': f'Tailscale is not running (state: {ts_info["backendState"] or "unknown"}).'})
    if not ts_info['fqdn'] or not ts_info['magicDns']:
        return None, (409, {'ok': False, 'error': 'Enable MagicDNS in Tailscale before enabling remote access.'})
    if not ts_info['certReady']:
        return None, (409, {'ok': False, 'error': f'HTTPS certificates are not enabled for {ts_info["fqdn"]}.'})
    serve_data, serve_err = _run_ts_json(ts_path, ['serve', 'status', '--json'], allow_empty=True)
    if serve_err:
        return None, (502, {'ok': False, 'error': serve_err})
    serve_info = _parse_serve_status(serve_data, board_port, expected_host=ts_info['fqdn'])
    if serve_info['tcpForwardAlert']:
        return None, (409, {
            'ok': False,
            'error': serve_info['alerts'][0],
            'tcpForwardAlert': True,
            'alerts': serve_info['alerts'],
        })
    return (ts_info, serve_info), None


def _remote_enable(handler, user, allow_8443):
    import dashboard_server_auth as _auth
    import dashboard_server_base as _base
    board_port = handler.server.server_address[1]
    ts_path = find_tailscale()
    _, base_args, managed = _tailscale_target()
    ready, err = _check_enable_ready(ts_path, board_port)
    if err is not None:
        return handler.json_reply(err[0], err[1], {'Cache-Control': 'no-store'})
    ts_info, serve_info = ready
    port, conflict = _select_serve_port(serve_info, allow_8443)
    if conflict is not None:
        return handler.json_reply(409, conflict, {'Cache-Control': 'no-store'})
    target = _board_backend_url(board_port)
    import dashboard_server_remote_signin as _signin
    try:
        proc = _run_ts(ts_path, ['serve', '--bg', '--yes', f'--https={port}', target])
    except subprocess.TimeoutExpired:
        return handler.json_reply(502, {'ok': False, 'error': f'tailscale serve timed out after {TAILSCALE_TIMEOUT}s'},
                                  {'Cache-Control': 'no-store'})
    except (OSError, subprocess.SubprocessError) as e:
        detail = _signin.last_error_line(getattr(e, 'strerror', None) or str(e), 'command failed')
        return handler.json_reply(502, {'ok': False, 'error': f'tailscale serve failed: {detail}'},
                                  {'Cache-Control': 'no-store'})
    if proc.returncode != 0:
        combined = (proc.stderr.strip() or proc.stdout.strip() or f'exit {proc.returncode}')
        last_line = _signin.last_error_line(combined, f'exit {proc.returncode}')
        if not managed and sys.platform.startswith('linux') and _OPERATOR_DENIAL_RE.search(combined):
            return handler.json_reply(403, {
                'ok': False,
                'error': last_line,
                'permissionRequired': True,
                'command': 'sudo tailscale set --operator=$USER',
            }, {'Cache-Control': 'no-store'})
        return handler.json_reply(502, {'ok': False, 'error': f'tailscale serve failed: {last_line}'},
                                  {'Cache-Control': 'no-store'})

    fqdn = ts_info['fqdn']
    origin = _origin_for(fqdn, port)
    if managed:
        import dashboard_server_remote_probe as _probe
        kind, result = _probe.probe_with_wait(
            _probe_isolation, fqdn, port, board_port,
            ts_path=ts_path, base_args=base_args, target_ip=ts_info.get('tailscaleIp'),
            timeout=PROBE_TIMEOUT,
        )
        if kind == 'error':
            off_err = _turn_serve_off(ts_path, port, base_args=base_args)
            msg = result if off_err is None else f'{result} {_probe.SERVE_OFF_FAILED_NOTE}'
            return handler.json_reply(502, {'ok': False, 'error': msg, 'disabled': off_err is None},
                                      {'Cache-Control': 'no-store'})
    else:
        kind, result = _probe_isolation(fqdn, port, board_port)
        if kind == 'error':
            return handler.json_reply(202, {
                'ok': False,
                'pending': True,
                'origin': origin,
                'port': port,
                'error': f'Waiting for Tailscale HTTPS certificate or network: {result}',
            }, {'Cache-Control': 'no-store'})
    if result == 200:
        off_err = _turn_serve_off(ts_path, port)
        def _clear(st):
            cur = _validate_remote_record(st.get('remote'))
            if cur and cur['origin'] == origin and cur['port'] == port:
                st.pop('remote', None)
                return None
            return _auth.STORE_UNCHANGED
        _auth.change_store(_clear)
        import dashboard_server_remote_pair as _remote_pair
        with _base.LOGIN:
            _remote_pair.clear_pairing()
        _auth.audit(user, 'remote-isolation-failed', '-', origin=origin, port=port)
        msg = 'Proxy isolation check failed: forged Host request to /me returned 200; Tailscale Serve was turned off.'
        if off_err:
            msg = f'{msg} ({off_err})'
        return handler.json_reply(502, {'ok': False, 'error': msg, 'disabled': off_err is None},
                                  {'Cache-Control': 'no-store'})
    if result != 401:
        return handler.json_reply(502, {
            'ok': False,
            'error': f'Proxy isolation check returned unexpected HTTP {result} (expected 401); remote origin was not saved.',
        }, {'Cache-Control': 'no-store'})

    changed_origin = [False]
    def _save(st):
        prev = _validate_remote_record(st.get('remote'))
        if handler.authed(st) != user:
            raise _auth.Refused('log in to manage remote access', 401)
        if _auth.role_of(st, user) != 'admin':
            raise _auth.Refused('only an admin manages remote access', 403)
        changed_origin[0] = prev is not None and prev['origin'] != origin
        st['remote'] = {'origin': origin, 'port': port}
    try:
        _auth.change_store(_save)
    except _auth.Refused as e:
        return handler.reply(e.code, str(e))
    except OSError as e:
        return handler.json_reply(500, {'ok': False, 'error': f'could not save remote config: {e.strerror or e}'},
                                  {'Cache-Control': 'no-store'})
    if changed_origin[0]:
        import dashboard_server_remote_pair as _remote_pair
        with _base.LOGIN:
            _remote_pair.clear_pairing()
    import dashboard_server_remote_install as _install
    if _install.is_managed():
        _install._update_job(
            step=4, status='connected', reason=None, error=None, failedStep=None,
            portConflict=None, origin=origin, port=port, authUrl=None, managed=True,
        )
    _auth.audit(user, 'remote-enable', '-', origin=origin, port=port)
    return handler.json_reply(200, {'ok': True, 'enabled': True, 'origin': origin, 'port': port},
                              {'Cache-Control': 'no-store'})


def _remote_disable(handler, store, user):
    import dashboard_server_auth as _auth
    import dashboard_server_base as _base
    board_port = handler.server.server_address[1]
    saved = saved_remote(store)
    ts_path = find_tailscale()
    turned_off = []
    serve_err = None
    if ts_path:
        serve_data, serve_err = _run_ts_json(ts_path, ['serve', 'status', '--json'], allow_empty=True)
        if serve_err is None:
            exp_host = _origin_host(saved['origin']) if saved else None
            if exp_host is None:
                st_data, st_err = _run_ts_json(ts_path, ['status', '--json'])
                if st_err is None:
                    exp_host = _parse_ts_status(st_data)['fqdn']
            turned_off, off_err = _turn_off_owned_ports(ts_path, serve_data, board_port, exp_host)
            if off_err:
                return handler.json_reply(502, {'ok': False, 'error': off_err}, {'Cache-Control': 'no-store'})
        elif saved:
            return handler.json_reply(502, {'ok': False, 'error': serve_err}, {'Cache-Control': 'no-store'})

    def _clear(st):
        if handler.authed(st) != user:
            raise _auth.Refused('log in to manage remote access', 401)
        if _auth.role_of(st, user) != 'admin':
            raise _auth.Refused('only an admin manages remote access', 403)
        if 'remote' not in st:
            return _auth.STORE_UNCHANGED
        st.pop('remote', None)
        return None
    try:
        _auth.change_store(_clear)
    except _auth.Refused as e:
        return handler.reply(e.code, str(e))
    except OSError as e:
        return handler.json_reply(500, {'ok': False, 'error': f'could not clear remote config: {e.strerror or e}'},
                                  {'Cache-Control': 'no-store'})
    import dashboard_server_remote_pair as _remote_pair
    with _base.LOGIN:
        _remote_pair.clear_pairing()
    _auth.audit(user, 'remote-disable', '-', **({'ports': turned_off} if turned_off else {}))
    return handler.json_reply(200, {'ok': True, 'enabled': False, 'turnedOff': turned_off},
                              {'Cache-Control': 'no-store'})


# --- Uninstall CLI (stdlib-only) ---

def _cli_serve_off(board_port):
    """Ownership-checked `tailscale serve --https=<port> off` for dashboard_service.sh uninstall()."""
    import dashboard_server_base as _base
    auth_path = _base.AUTH
    try:
        store = _read_json_file(auth_path)
    except FileNotFoundError:
        return 0
    except (OSError, ValueError) as e:
        print(f'dashboard: could not read {auth_path} for tailscale cleanup: {e}', file=sys.stderr)
        return 1
    saved = _validate_remote_record(store.get('remote'))
    if saved is None:
        return 0
    ts_path = find_tailscale()
    if ts_path is None:
        return 0
    serve_data, serve_err = _run_ts_json(ts_path, ['serve', 'status', '--json'], allow_empty=True)
    if serve_err:
        print(f'dashboard: {serve_err}', file=sys.stderr)
        return 1
    exp_host = _origin_host(saved['origin'])
    _, off_err = _turn_off_owned_ports(ts_path, serve_data, board_port, exp_host)
    if off_err:
        print(f'dashboard: {off_err}', file=sys.stderr)
        return 1
    # Clear saved remote record atomically under the same lock file as dashboard_server_auth.change_store().
    try:
        with os.fdopen(os.open(auth_path + '.lock', os.O_CREAT | os.O_RDWR, 0o600)) as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            cur = _read_json_file(auth_path)
            if 'remote' in cur:
                cur.pop('remote', None)
                tmp = f'{auth_path}.{os.getpid()}.tmp'
                with os.fdopen(os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), 'w', encoding='utf-8') as f:
                    json.dump(cur, f)
                os.replace(tmp, auth_path)
    except (OSError, ValueError) as e:
        print(f'dashboard: could not clear remote config in {auth_path}: {e}', file=sys.stderr)
        return 1
    return 0


def _main(argv):
    if len(argv) == 4 and argv[1] in ('serve-off', 'uninstall') and argv[2] == '--port' and argv[3].isascii() and argv[3].isdigit():
        port = int(argv[3])
        if 1 <= port <= 65535:
            rc = _cli_serve_off(port)
            if argv[1] == 'uninstall':
                import dashboard_server_remote_install as _install
                res = _install.remove_managed(port, TAILSCALE_PATHS)
                if res.get('warnings'):
                    for w in res['warnings']:
                        print(f'dashboard: tailscale remove warning: {w}', file=sys.stderr)
            sys.exit(rc)
    sys.exit('usage: dashboard_server_remote.py serve-off|uninstall --port <port>')


if __name__ == '__main__':
    _main(sys.argv)

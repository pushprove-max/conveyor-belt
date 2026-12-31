# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: outbound WSS client helper (reusing already-pinned wsproto via
# dashboard_server_term.term_wsproto) and the four ConnectorAdapter implementations for Telegram,
# Slack Socket Mode, Discord Gateway v10, and macOS iMessage (read-only chat.db + osascript argv).
import importlib
import json
import os
import re
import secrets
import select
import socket
import sqlite3
import ssl
import struct
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

import dashboard_server_webpush as _webpush

HTTP_TIMEOUT_SEC = 15.0
POLL_HTTP_TIMEOUT_SEC = 35.0
WS_CONNECT_TIMEOUT_SEC = 15.0
WS_MAX_BYTES = 1024 * 1024
OSASCRIPT_TIMEOUT_SEC = 15.0
DEFAULT_IMESSAGE_DB = os.path.expanduser('~/Library/Messages/chat.db')

# Static AppleScript: peer handle and message body ALWAYS arrive via `on run argv`, never interpolated.
IMESSAGE_APPLESCRIPT = (
    'on run argv\n'
    '  set targetHandle to item 1 of argv\n'
    '  set msgText to item 2 of argv\n'
    '  tell application "Messages"\n'
    '    set targetService to 1st account whose service type = iMessage\n'
    '    set targetBuddy to participant targetHandle of targetService\n'
    '    send msgText to targetBuddy\n'
    '  end tell\n'
    'end run\n'
)
IMESSAGE_PROBE_SCRIPT = 'tell application "Messages" to get name'
WS_MISSING_MSG = (
    'wsproto is not installed in the Board Python environment; '
    'run /conveyor-belt:setup to enable Slack and Discord outbound WebSockets'
)
DISCORD_DEFAULT_GATEWAY = 'wss://gateway.discord.gg/?v=10&encoding=json'
DISCORD_INTENTS = (1 << 9) | (1 << 12) | (1 << 15)  # GUILD_MESSAGES | DIRECT_MESSAGES | MESSAGE_CONTENT


class ConnectorError(Exception):
    """Base error for outbound connector transport or protocol failures."""


class WsUnavailableError(ConnectorError):
    """Raised when the Board Python environment lacks wsproto/h11."""


class ConnectorConflictError(ConnectorError):
    """Raised on HTTP 409 poller/webhook conflicts (e.g. Telegram getUpdates)."""


class ConnectorUnavailableError(ConnectorError):
    """Raised when a platform prerequisite is absent (e.g. iMessage on non-macOS)."""


class WsClosedError(ConnectorError):
    """Raised when an outbound WebSocket closes cleanly or hits EOF."""


def require_wsproto():
    """Return (wsproto, wsproto.events) via dashboard_server_term.term_wsproto(), or raise WsUnavailableError."""
    import dashboard_server_term as _term
    mod = _term.term_wsproto()
    if mod is None:
        raise WsUnavailableError(WS_MISSING_MSG)
    try:
        events = importlib.import_module('wsproto.events')
    except ImportError as exc:
        raise WsUnavailableError(WS_MISSING_MSG) from exc
    return mod, events


def wsproto_available():
    """Return (ok, reason) without raising."""
    try:
        require_wsproto()
    except WsUnavailableError as exc:
        return False, str(exc)
    return True, ''


def validate_wss_url(url):
    """Validate an outbound WebSocket URL is strict wss:// without credentials, fragment, or control chars."""
    if not isinstance(url, str) or not url or len(url) > 2048:
        raise ConnectorError('invalid WebSocket URL')
    if any(ord(c) <= 32 or ord(c) == 127 for c in url):
        raise ConnectorError('invalid WebSocket URL')
    parsed = urllib.parse.urlsplit(url)
    if parsed.scheme != 'wss' or not parsed.hostname or parsed.username is not None or parsed.password is not None:
        raise ConnectorError('WebSocket URL must use wss:// without credentials')
    if parsed.fragment:
        raise ConnectorError('WebSocket URL must not contain a fragment')
    try:
        port = parsed.port if parsed.port is not None else 443
    except ValueError as exc:
        raise ConnectorError('invalid WebSocket port') from exc
    target = parsed.path or '/'
    if parsed.query:
        target = f'{target}?{parsed.query}'
    return parsed.hostname, port, target


def _safe_json_loads(text):
    try:
        return json.loads(text)
    except (ValueError, TypeError):
        return None


def _http_json(method, url, *, headers=None, payload=None, timeout=HTTP_TIMEOUT_SEC):
    """Send an HTTPS JSON request via webpush's no-redirect opener. Returns (status, data_or_none, raw_text)."""
    data = None
    hdrs = dict(headers or {})
    if payload is not None:
        data = json.dumps(payload, separators=(',', ':')).encode('utf-8')
        hdrs.setdefault('Content-Type', 'application/json')
    req = urllib.request.Request(url, data=data, headers=hdrs, method=method)
    try:
        with _webpush._OPENER.open(req, timeout=timeout) as resp:
            raw = resp.read(WS_MAX_BYTES).decode('utf-8', 'replace')
            return resp.status, _safe_json_loads(raw), raw
    except urllib.error.HTTPError as err:
        try:
            raw = err.read(WS_MAX_BYTES).decode('utf-8', 'replace')
            return err.code, _safe_json_loads(raw), raw
        finally:
            err.close()
    except (OSError, ValueError) as exc:
        return 0, None, str(exc)


def _http_multipart(url, fields, file_name, file_bytes, *, file_field='photo', content_type='image/png', timeout=20.0):
    """POST multipart/form-data (used for Telegram sendPhoto) via webpush's no-redirect opener."""
    boundary = 'conveyor-' + secrets.token_hex(12)
    parts = []
    for key, value in fields.items():
        parts.append(f'--{boundary}\r\nContent-Disposition: form-data; name="{key}"\r\n\r\n{value}\r\n'.encode())
    safe_name = re.sub(r'[^A-Za-z0-9._-]', '_', file_name or 'shot.png')
    parts.append(
        (
            f'--{boundary}\r\nContent-Disposition: form-data; name="{file_field}"; filename="{safe_name}"\r\n'
            f'Content-Type: {content_type}\r\n\r\n'
        ).encode() + file_bytes + b'\r\n'
    )
    parts.append(f'--{boundary}--\r\n'.encode())
    body = b''.join(parts)
    headers = {'Content-Type': f'multipart/form-data; boundary={boundary}'}
    req = urllib.request.Request(url, data=body, headers=headers, method='POST')
    try:
        with _webpush._OPENER.open(req, timeout=timeout) as resp:
            raw = resp.read(WS_MAX_BYTES).decode('utf-8', 'replace')
            return resp.status, _safe_json_loads(raw), raw
    except urllib.error.HTTPError as err:
        try:
            raw = err.read(WS_MAX_BYTES).decode('utf-8', 'replace')
            return err.code, _safe_json_loads(raw), raw
        finally:
            err.close()
    except (OSError, ValueError) as exc:
        return 0, None, str(exc)


class WsClient:
    """Minimal outbound wss:// client using stdlib TLS sockets + already-pinned wsproto in CLIENT mode."""

    def __init__(self, url, *, timeout=WS_CONNECT_TIMEOUT_SEC):
        self.url = url
        self.timeout = timeout
        self.sock = None
        self.ws = None
        self.ws_events = None
        self._buf = []

    def connect(self):
        wsproto_mod, ws_events = require_wsproto()
        host, port, target = validate_wss_url(self.url)
        ctx = ssl.create_default_context()
        raw_sock = socket.create_connection((host, port), timeout=self.timeout)
        try:
            tls_sock = ctx.wrap_socket(raw_sock, server_hostname=host)
        except Exception:
            raw_sock.close()
            raise
        ws = wsproto_mod.WSConnection(wsproto_mod.ConnectionType.CLIENT)
        host_hdr = host if port == 443 else f'{host}:{port}'
        req_bytes = ws.send(ws_events.Request(host=host_hdr, target=target))
        tls_sock.settimeout(self.timeout)
        tls_sock.sendall(req_bytes)
        deadline = time.monotonic() + self.timeout
        while True:
            rem = deadline - time.monotonic()
            if rem <= 0:
                tls_sock.close()
                raise ConnectorError('WebSocket handshake timed out')
            tls_sock.settimeout(rem)
            data = tls_sock.recv(4096)
            if not data:
                tls_sock.close()
                raise ConnectorError('WebSocket closed during handshake')
            ws.receive_data(data)
            for ev in ws.events():
                if isinstance(ev, ws_events.AcceptConnection):
                    self.sock = tls_sock
                    self.ws = ws
                    self.ws_events = ws_events
                    return self
                if isinstance(ev, ws_events.RejectConnection):
                    tls_sock.close()
                    raise ConnectorError(f'WebSocket upgrade rejected (HTTP {ev.status_code})')

    def send_text(self, text):
        if self.sock is None or self.ws is None:
            raise WsClosedError('WebSocket is not connected')
        payload = self.ws.send(self.ws_events.Message(data=text))
        self.sock.sendall(payload)

    def recv_text(self, timeout=25.0):
        if self.sock is None or self.ws is None:
            raise WsClosedError('WebSocket is not connected')
        deadline = time.monotonic() + max(0.0, timeout)
        while True:
            for ev in self.ws.events():
                if isinstance(ev, self.ws_events.TextMessage):
                    self._buf.append(ev.data)
                    if ev.message_finished:
                        out = ''.join(self._buf)
                        self._buf.clear()
                        return out
                elif isinstance(ev, self.ws_events.Ping):
                    self.sock.sendall(self.ws.send(ev.response()))
                elif isinstance(ev, self.ws_events.CloseConnection):
                    self.close()
                    raise WsClosedError(f'WebSocket closed ({ev.code})')
            rem = deadline - time.monotonic()
            if rem <= 0:
                return None
            pending = getattr(self.sock, 'pending', lambda: 0)()
            if not pending:
                readable, _, _ = select.select([self.sock], [], [], rem)
                if not readable:
                    return None
            self.sock.settimeout(max(0.1, rem))
            data = self.sock.recv(16384)
            if not data:
                self.close()
                raise WsClosedError('WebSocket reached EOF')
            self.ws.receive_data(data)

    def close(self):
        sock, ws, ws_events = self.sock, self.ws, self.ws_events
        self.sock = None
        self.ws = None
        self._buf.clear()
        if sock is not None:
            if ws is not None and ws_events is not None:
                try:
                    sock.sendall(ws.send(ws_events.CloseConnection(code=1000)))
                except OSError:
                    pass
            try:
                sock.close()
            except OSError:
                pass


def _default_ws_factory(url):
    return WsClient(url).connect()


class ConnectorAdapter:
    """Common outbound-only adapter interface for Telegram, Slack, Discord, and macOS iMessage."""

    name = ''
    label = ''
    poll_interval_sec = 0.0
    supports_buttons = True

    def check(self, config):
        raise NotImplementedError

    def receive(self, config, state, timeout=25.0):
        raise NotImplementedError

    def ack(self, config, state, event):
        raise NotImplementedError

    def send(self, config, target, message):
        raise NotImplementedError


def _buttons_of(message):
    rows = message.get('buttons') if isinstance(message, dict) else None
    if not isinstance(rows, list):
        return []
    out = []
    for row in rows:
        if isinstance(row, list):
            clean = [
                {'label': str(b['label']), 'data': str(b['data'])}
                for b in row if isinstance(b, dict) and b.get('label') and b.get('data')
            ]
            if clean:
                out.append(clean)
    return out


class TelegramAdapter(ConnectorAdapter):
    """Telegram Bot API adapter using stdlib HTTPS getUpdates long-poll and inline keyboards."""

    name = 'telegram'
    label = 'Telegram'
    api_base = 'https://api.telegram.org'

    def __init__(self, *, http_fn=None, multipart_fn=None):
        self._http = http_fn or _http_json
        self._multipart = multipart_fn or _http_multipart

    def _url(self, token, method):
        return f'{self.api_base}/bot{token}/{method}'

    def _token(self, config):
        tok = (config or {}).get('botToken', '')
        return tok.strip() if isinstance(tok, str) else ''

    def check(self, config):
        tok = self._token(config)
        if not tok:
            return {'ok': False, 'status': 'unconfigured', 'reason': 'Telegram bot token is not configured'}
        code, data, _raw = self._http('GET', self._url(tok, 'getMe'), timeout=HTTP_TIMEOUT_SEC)
        if code == 409:
            return {'ok': False, 'status': 'conflict', 'reason': 'Telegram returned 409 Conflict'}
        if code != 200 or not isinstance(data, dict) or not data.get('ok'):
            desc = data.get('description') if isinstance(data, dict) else None
            return {'ok': False, 'status': 'error', 'reason': desc or f'Telegram getMe failed (HTTP {code})'}
        user = (data.get('result') or {}).get('username') or ''
        return {'ok': True, 'status': 'ok', 'reason': f'Connected as @{user}' if user else 'Connected', 'bot': user}

    def receive(self, config, state, timeout=25.0):
        tok = self._token(config)
        if not tok:
            raise ConnectorUnavailableError('Telegram bot token is not configured')
        poll_sec = max(1, min(50, int(timeout)))
        payload = {
            'offset': int(state.get('offset', 0) or 0),
            'timeout': poll_sec,
            'allowed_updates': ['message', 'callback_query'],
        }
        code, data, _raw = self._http(
            'POST', self._url(tok, 'getUpdates'), payload=payload, timeout=poll_sec + 10.0,
        )
        if code == 409:
            raise ConnectorConflictError(
                'Telegram returned 409 Conflict: another poller or webhook is active for this bot token'
            )
        if code != 200 or not isinstance(data, dict) or not data.get('ok'):
            desc = data.get('description') if isinstance(data, dict) else None
            raise ConnectorError(desc or f'Telegram getUpdates failed (HTTP {code})')
        events = []
        for upd in data.get('result') or []:
            if not isinstance(upd, dict) or not isinstance(upd.get('update_id'), int):
                continue
            uid = upd['update_id']
            emitted = None
            if isinstance(upd.get('callback_query'), dict):
                cb = upd['callback_query']
                sender = cb.get('from') or {}
                msg = cb.get('message') or {}
                chat = msg.get('chat') or {}
                if sender.get('id') is not None and chat.get('id') is not None:
                    emitted = {
                        'kind': 'callback',
                        'event_id': f'tg:{uid}',
                        'update_id': uid,
                        'peer_id': str(sender['id']),
                        'chat_id': str(chat['id']),
                        'callback_id': str(cb.get('id') or ''),
                        'callback_data': str(cb.get('data') or ''),
                        'message_id': msg.get('message_id'),
                    }
            elif isinstance(upd.get('message'), dict):
                msg = upd['message']
                sender = msg.get('from') or {}
                chat = msg.get('chat') or {}
                text = msg.get('text')
                if sender.get('id') is not None and chat.get('id') is not None and isinstance(text, str):
                    emitted = {
                        'kind': 'message',
                        'event_id': f'tg:{uid}',
                        'update_id': uid,
                        'peer_id': str(sender['id']),
                        'chat_id': str(chat['id']),
                        'text': text,
                        'message_id': msg.get('message_id'),
                    }
            if emitted is not None:
                events.append(emitted)
            elif not events:
                # Advance past leading non-text/unsupported updates so Telegram does not re-deliver them forever;
                # stop advancing once a valid event is queued so a crash before ack() cannot drop that event.
                state['offset'] = max(int(state.get('offset', 0) or 0), uid + 1)
        return events

    def ack(self, config, state, event):
        uid = event.get('update_id')
        if isinstance(uid, int):
            state['offset'] = max(int(state.get('offset', 0) or 0), uid + 1)
        tok = self._token(config)
        cb_id = event.get('callback_id')
        if tok and event.get('kind') == 'callback' and cb_id:
            payload = {'callback_query_id': cb_id}
            if event.get('ack_text'):
                payload['text'] = str(event['ack_text'])[:180]
            self._http('POST', self._url(tok, 'answerCallbackQuery'), payload=payload, timeout=HTTP_TIMEOUT_SEC)

    def send(self, config, target, message):
        tok = self._token(config)
        if not tok:
            raise ConnectorUnavailableError('Telegram bot token is not configured')
        text = str((message or {}).get('text') or '')
        rows = _buttons_of(message)
        markup = {'inline_keyboard': [[{'text': b['label'], 'callback_data': b['data']} for b in r] for r in rows]} if rows else None
        photo = (message or {}).get('photo_bytes')
        if photo:
            fields = {'chat_id': str(target), 'caption': text[:1024]}
            if markup is not None:
                fields['reply_markup'] = json.dumps(markup, separators=(',', ':'))
            code, data, _raw = self._multipart(
                self._url(tok, 'sendPhoto'), fields, message.get('photo_name') or 'shot.png',
                photo, content_type=message.get('photo_type') or 'image/png',
            )
        else:
            payload = {'chat_id': str(target), 'text': text[:4096], 'disable_web_page_preview': True}
            if markup is not None:
                payload['reply_markup'] = markup
            code, data, _raw = self._http('POST', self._url(tok, 'sendMessage'), payload=payload, timeout=HTTP_TIMEOUT_SEC)
        if code != 200 or not isinstance(data, dict) or not data.get('ok'):
            desc = data.get('description') if isinstance(data, dict) else None
            raise ConnectorError(desc or f'Telegram send failed (HTTP {code})')
        return data.get('result') or {}


class SlackAdapter(ConnectorAdapter):
    """Slack Socket Mode WSS (apps.connections.open) + Web API chat.postMessage adapter."""

    name = 'slack'
    label = 'Slack'
    api_base = 'https://slack.com/api'

    def __init__(self, *, http_fn=None, ws_factory=None):
        self._http = http_fn or _http_json
        self._ws_factory = ws_factory or _default_ws_factory

    def _bot_token(self, config):
        tok = (config or {}).get('botToken', '')
        return tok.strip() if isinstance(tok, str) else ''

    def _app_token(self, config):
        tok = (config or {}).get('appToken', '')
        return tok.strip() if isinstance(tok, str) else ''

    def _auth_hdr(self, token):
        return {'Authorization': f'Bearer {token}'}

    def check(self, config):
        ok, reason = wsproto_available()
        if not ok:
            return {'ok': False, 'status': 'wsproto-missing', 'reason': reason}
        bot_tok, app_tok = self._bot_token(config), self._app_token(config)
        if not bot_tok or not app_tok:
            return {'ok': False, 'status': 'unconfigured', 'reason': 'Slack botToken and appToken are both required'}
        code, data, _raw = self._http('POST', f'{self.api_base}/auth.test', headers=self._auth_hdr(bot_tok), payload={})
        if code != 200 or not isinstance(data, dict) or not data.get('ok'):
            err = data.get('error') if isinstance(data, dict) else None
            return {'ok': False, 'status': 'error', 'reason': f'Slack auth.test failed: {err or f"HTTP {code}"}'}
        return {'ok': True, 'status': 'ok', 'reason': f'Connected as {data.get("user") or "bot"}'}

    def _ensure_ws(self, config, state):
        if state.get('ws') is not None:
            return state['ws']
        require_wsproto()
        app_tok = self._app_token(config)
        if not app_tok:
            raise ConnectorUnavailableError('Slack appToken is not configured')
        code, data, _raw = self._http('POST', f'{self.api_base}/apps.connections.open', headers=self._auth_hdr(app_tok), payload={})
        if code != 200 or not isinstance(data, dict) or not data.get('ok') or not isinstance(data.get('url'), str):
            err = data.get('error') if isinstance(data, dict) else None
            raise ConnectorError(f'Slack apps.connections.open failed: {err or f"HTTP {code}"}')
        validate_wss_url(data['url'])
        ws = self._ws_factory(data['url'])
        state['ws'] = ws
        return ws

    def receive(self, config, state, timeout=25.0):
        ws = self._ensure_ws(config, state)
        try:
            raw = ws.recv_text(timeout=timeout)
        except WsClosedError:
            state['ws'] = None
            return []
        if raw is None:
            return []
        msg = _safe_json_loads(raw)
        if not isinstance(msg, dict):
            return []
        env_type = msg.get('type')
        env_id = msg.get('envelope_id')
        if env_type == 'disconnect':
            ws.close()
            state['ws'] = None
            return []
        payload = msg.get('payload') if isinstance(msg.get('payload'), dict) else {}
        if env_type == 'events_api':
            ev = payload.get('event') if isinstance(payload.get('event'), dict) else {}
            if ev.get('type') != 'message' or ev.get('bot_id') or ev.get('subtype'):
                if env_id:
                    ws.send_text(json.dumps({'envelope_id': env_id}))
                return []
            user, channel, text = ev.get('user'), ev.get('channel'), ev.get('text')
            if not (isinstance(user, str) and isinstance(channel, str) and isinstance(text, str)):
                if env_id:
                    ws.send_text(json.dumps({'envelope_id': env_id}))
                return []
            eid = str(payload.get('event_id') or ev.get('client_msg_id') or ev.get('ts') or env_id or '')
            return [{
                'kind': 'message',
                'event_id': f'slack:{eid}',
                'envelope_id': env_id,
                'peer_id': user,
                'chat_id': channel,
                'text': text,
            }]
        if env_type == 'interactive':
            actions = payload.get('actions') if isinstance(payload.get('actions'), list) else []
            act = actions[0] if actions and isinstance(actions[0], dict) else None
            user = (payload.get('user') or {}).get('id')
            channel = (payload.get('channel') or {}).get('id')
            if act and isinstance(user, str) and isinstance(channel, str) and isinstance(act.get('value'), str):
                eid = str(env_id or act.get('action_ts') or act.get('action_id') or '')
                return [{
                    'kind': 'callback',
                    'event_id': f'slack:{eid}',
                    'envelope_id': env_id,
                    'peer_id': user,
                    'chat_id': channel,
                    'callback_data': act['value'],
                }]
            if env_id:
                ws.send_text(json.dumps({'envelope_id': env_id}))
        return []

    def ack(self, config, state, event):
        ws = state.get('ws')
        env_id = event.get('envelope_id')
        if ws is not None and env_id:
            ws.send_text(json.dumps({'envelope_id': env_id}))

    def send(self, config, target, message):
        bot_tok = self._bot_token(config)
        if not bot_tok:
            raise ConnectorUnavailableError('Slack botToken is not configured')
        text = str((message or {}).get('text') or '')
        payload = {'channel': str(target), 'text': text[:3000]}
        rows = _buttons_of(message)
        if rows:
            blocks = [{'type': 'section', 'text': {'type': 'mrkdwn', 'text': text[:3000]}}]
            for idx, row in enumerate(rows):
                blocks.append({
                    'type': 'actions',
                    'elements': [
                        {
                            'type': 'button',
                            'text': {'type': 'plain_text', 'text': b['label'][:75]},
                            'action_id': f'cv_{idx}_{i}',
                            'value': b['data'],
                        }
                        for i, b in enumerate(row[:5])
                    ],
                })
            payload['blocks'] = blocks
        code, data, _raw = self._http('POST', f'{self.api_base}/chat.postMessage', headers=self._auth_hdr(bot_tok), payload=payload)
        if code != 200 or not isinstance(data, dict) or not data.get('ok'):
            err = data.get('error') if isinstance(data, dict) else None
            raise ConnectorError(f'Slack chat.postMessage failed: {err or f"HTTP {code}"}')
        return data


class DiscordAdapter(ConnectorAdapter):
    """Discord Gateway WSS v10 (heartbeat/resume) + REST v10 replies adapter."""

    name = 'discord'
    label = 'Discord'
    api_base = 'https://discord.com/api/v10'

    def __init__(self, *, http_fn=None, ws_factory=None, clock_fn=None):
        self._http = http_fn or _http_json
        self._ws_factory = ws_factory or _default_ws_factory
        self._clock = clock_fn or time.monotonic

    def _bot_token(self, config):
        tok = (config or {}).get('botToken', '')
        return tok.strip() if isinstance(tok, str) else ''

    def _auth_hdr(self, token):
        return {'Authorization': f'Bot {token}'}

    def check(self, config):
        ok, reason = wsproto_available()
        if not ok:
            return {'ok': False, 'status': 'wsproto-missing', 'reason': reason}
        tok = self._bot_token(config)
        if not tok:
            return {'ok': False, 'status': 'unconfigured', 'reason': 'Discord botToken is not configured'}
        code, data, _raw = self._http('GET', f'{self.api_base}/users/@me', headers=self._auth_hdr(tok))
        if code != 200 or not isinstance(data, dict) or not data.get('id'):
            return {'ok': False, 'status': 'error', 'reason': f'Discord users/@me failed (HTTP {code})'}
        return {'ok': True, 'status': 'ok', 'reason': f'Connected as {data.get("username") or data["id"]}'}

    def _ensure_ws(self, state):
        if state.get('ws') is not None:
            return state['ws']
        require_wsproto()
        url = state.get('resume_gateway_url') or DISCORD_DEFAULT_GATEWAY
        if '?' not in url:
            url = url.rstrip('/') + '/?v=10&encoding=json'
        validate_wss_url(url)
        ws = self._ws_factory(url)
        state['ws'] = ws
        state['next_heartbeat'] = None
        return ws

    def _send_heartbeat(self, ws, state):
        ws.send_text(json.dumps({'op': 1, 'd': state.get('seq')}))
        interval = state.get('heartbeat_interval')
        if interval:
            state['next_heartbeat'] = self._clock() + interval

    def receive(self, config, state, timeout=25.0):
        tok = self._bot_token(config)
        if not tok:
            raise ConnectorUnavailableError('Discord botToken is not configured')
        ws = self._ensure_ws(state)
        now = self._clock()
        next_hb = state.get('next_heartbeat')
        if next_hb is not None and now >= next_hb:
            self._send_heartbeat(ws, state)
            next_hb = state.get('next_heartbeat')
        wait = timeout if next_hb is None else min(timeout, max(0.05, next_hb - now))
        try:
            raw = ws.recv_text(timeout=wait)
        except WsClosedError:
            state['ws'] = None
            return []
        if raw is None:
            if state.get('next_heartbeat') is not None and self._clock() >= state['next_heartbeat']:
                self._send_heartbeat(ws, state)
            return []
        frame = _safe_json_loads(raw)
        if not isinstance(frame, dict):
            return []
        op = frame.get('op')
        d = frame.get('d')
        s = frame.get('s')
        if isinstance(s, int):
            state['seq'] = s
        if op == 10 and isinstance(d, dict):
            hb_ms = d.get('heartbeat_interval') or 41250
            state['heartbeat_interval'] = max(1.0, float(hb_ms) / 1000.0)
            state['next_heartbeat'] = self._clock() + state['heartbeat_interval']
            if state.get('session_id') and state.get('seq') is not None:
                ws.send_text(json.dumps({
                    'op': 6,
                    'd': {'token': tok, 'session_id': state['session_id'], 'seq': state['seq']},
                }))
            else:
                ws.send_text(json.dumps({
                    'op': 2,
                    'd': {
                        'token': tok,
                        'intents': DISCORD_INTENTS,
                        'properties': {'os': sys.platform, 'browser': 'conveyor', 'device': 'conveyor'},
                    },
                }))
            return []
        if op == 1:
            self._send_heartbeat(ws, state)
            return []
        if op == 11:
            state['heartbeat_acked'] = True
            return []
        if op == 7:
            ws.close()
            state['ws'] = None
            return []
        if op == 9:
            if not d:
                state['session_id'] = None
                state['seq'] = None
                state['resume_gateway_url'] = None
            ws.close()
            state['ws'] = None
            return []
        if op == 0 and isinstance(d, dict):
            t = frame.get('t')
            if t == 'READY':
                if isinstance(d.get('session_id'), str):
                    state['session_id'] = d['session_id']
                if isinstance(d.get('resume_gateway_url'), str):
                    state['resume_gateway_url'] = d['resume_gateway_url']
                return []
            if t == 'MESSAGE_CREATE':
                author = d.get('author') if isinstance(d.get('author'), dict) else {}
                if author.get('bot') or not author.get('id') or not d.get('channel_id'):
                    return []
                content = d.get('content')
                if not isinstance(content, str):
                    return []
                return [{
                    'kind': 'message',
                    'event_id': f'discord:{d.get("id") or s}',
                    'peer_id': str(author['id']),
                    'chat_id': str(d['channel_id']),
                    'text': content,
                }]
            if t == 'INTERACTION_CREATE':
                member = d.get('member') if isinstance(d.get('member'), dict) else {}
                user = (member.get('user') if isinstance(member.get('user'), dict) else None) or d.get('user') or {}
                idata = d.get('data') if isinstance(d.get('data'), dict) else {}
                custom_id = idata.get('custom_id')
                if not (user.get('id') and d.get('channel_id') and isinstance(custom_id, str)):
                    return []
                return [{
                    'kind': 'callback',
                    'event_id': f'discord:{d.get("id") or s}',
                    'interaction_id': str(d.get('id') or ''),
                    'interaction_token': str(d.get('token') or ''),
                    'peer_id': str(user['id']),
                    'chat_id': str(d['channel_id']),
                    'callback_data': custom_id,
                }]
        return []

    def ack(self, config, state, event):
        if event.get('kind') != 'callback':
            return
        iid, itok = event.get('interaction_id'), event.get('interaction_token')
        if iid and itok:
            payload = {'type': 6}
            if event.get('ack_text'):
                payload = {'type': 4, 'data': {'content': str(event['ack_text'])[:1900], 'flags': 64}}
            self._http('POST', f'{self.api_base}/interactions/{iid}/{itok}/callback', payload=payload)

    def send(self, config, target, message):
        tok = self._bot_token(config)
        if not tok:
            raise ConnectorUnavailableError('Discord botToken is not configured')
        text = str((message or {}).get('text') or '')
        payload = {'content': text[:2000]}
        rows = _buttons_of(message)
        if rows:
            payload['components'] = [
                {
                    'type': 1,
                    'components': [
                        {'type': 2, 'style': 1, 'label': b['label'][:80], 'custom_id': b['data'][:100]}
                        for b in row[:5]
                    ],
                }
                for row in rows[:5]
            ]
        code, data, _raw = self._http(
            'POST', f'{self.api_base}/channels/{target}/messages', headers=self._auth_hdr(tok), payload=payload,
        )
        if code not in (200, 201) or not isinstance(data, dict):
            raise ConnectorError(f'Discord send failed (HTTP {code})')
        return data


def decode_attributed_body(blob):
    """Decode plain text from a macOS Messages typedstream `attributedBody` NSString/NSMutableString blob."""
    if not isinstance(blob, (bytes, bytearray)) or not blob:
        return ''
    raw = bytes(blob)
    for marker in (b'NSMutableString', b'NSString'):
        idx = raw.find(marker)
        if idx < 0:
            continue
        pos = raw.find(b'+', idx + len(marker))
        if pos < 0 or pos + 1 >= len(raw):
            continue
        pos += 1
        tag = raw[pos]
        if tag == 0x81 and pos + 3 <= len(raw):
            length = struct.unpack_from('<H', raw, pos + 1)[0]
            start = pos + 3
        elif tag == 0x82 and pos + 5 <= len(raw):
            length = struct.unpack_from('<I', raw, pos + 1)[0]
            start = pos + 5
        elif tag < 0x80:
            length = tag
            start = pos + 1
        else:
            continue
        if length == 0 or start + length > len(raw):
            continue
        try:
            return raw[start:start + length].decode('utf-8')
        except UnicodeDecodeError:
            return raw[start:start + length].decode('utf-8', 'replace')
    return ''


def _default_osascript(argv, *, input_text=None, timeout=OSASCRIPT_TIMEOUT_SEC):
    return subprocess.run(
        argv, input=input_text, capture_output=True, text=True, timeout=timeout, check=False,
    )


class IMessageAdapter(ConnectorAdapter):
    """macOS-only iMessage adapter: read-only chat.db WAL polling (service == 'iMessage') + osascript argv send."""

    name = 'imessage'
    label = 'iMessage'
    poll_interval_sec = 2.0
    supports_buttons = False

    def __init__(self, *, platform=None, db_path=None, osascript_fn=None):
        self._platform = platform
        self._db_path = db_path
        self._osascript = osascript_fn or _default_osascript

    def _cur_platform(self):
        return self._platform if self._platform is not None else sys.platform

    def _resolve_db(self, config):
        raw = self._db_path or (config or {}).get('dbPath') or DEFAULT_IMESSAGE_DB
        return os.path.expanduser(str(raw))

    def _open_ro(self, db_path):
        quoted = urllib.parse.quote(os.path.abspath(db_path))
        return sqlite3.connect(f'file:{quoted}?mode=ro', uri=True, timeout=5.0)

    def check(self, config):
        if self._cur_platform() != 'darwin':
            return {'ok': False, 'status': 'unsupported-os', 'reason': 'iMessage connector requires a macOS host'}
        db_path = self._resolve_db(config)
        try:
            conn = self._open_ro(db_path)
            try:
                conn.execute('SELECT COUNT(*) FROM message LIMIT 1').fetchone()
            finally:
                conn.close()
        except (sqlite3.Error, OSError) as exc:
            return {
                'ok': False,
                'status': 'fda-missing',
                'reason': f'Full Disk Access is required to read {db_path} ({exc})',
            }
        try:
            res = self._osascript(['osascript', '-e', IMESSAGE_PROBE_SCRIPT], timeout=5.0)
        except (OSError, subprocess.SubprocessError) as exc:
            return {'ok': False, 'status': 'automation-missing', 'reason': f'Automation check for Messages failed: {exc}'}
        if res.returncode != 0:
            err = (res.stderr or '').strip() or f'exit {res.returncode}'
            return {
                'ok': False,
                'status': 'automation-missing',
                'reason': f'Automation permission for Messages is required ({err})',
            }
        return {'ok': True, 'status': 'ok', 'reason': 'iMessage chat.db and Messages Automation are ready'}

    def receive(self, config, state, timeout=1.0):
        if self._cur_platform() != 'darwin':
            raise ConnectorUnavailableError('iMessage connector requires a macOS host')
        db_path = self._resolve_db(config)
        try:
            conn = self._open_ro(db_path)
        except (sqlite3.Error, OSError) as exc:
            raise ConnectorUnavailableError(f'Full Disk Access is required to read {db_path} ({exc})') from exc
        try:
            if state.get('last_rowid') is None:
                row = conn.execute('SELECT COALESCE(MAX(ROWID), 0) FROM message').fetchone()
                state['last_rowid'] = int(row[0] or 0)
                return []
            last_rowid = int(state['last_rowid'])
            rows = conn.execute(
                'SELECT m.ROWID, m.guid, m.text, m.attributedBody, m.service, m.is_from_me, h.id '
                'FROM message m LEFT JOIN handle h ON m.handle_id = h.ROWID '
                'WHERE m.ROWID > ? AND m.is_from_me = 0 AND m.service = ? '
                'ORDER BY m.ROWID ASC LIMIT 50',
                (last_rowid, 'iMessage'),
            ).fetchall()
        finally:
            conn.close()
        events = []
        for rowid, guid, text, attr_body, service, is_from_me, handle_id in rows:
            # Defense in depth: strictly reject SMS/RCS/empty services and outgoing rows.
            emitted = None
            if service == 'iMessage' and is_from_me == 0 and isinstance(handle_id, str) and handle_id:
                body = text if isinstance(text, str) and text else decode_attributed_body(attr_body)
                if body:
                    emitted = {
                        'kind': 'message',
                        'event_id': f'imsg:{guid or rowid}',
                        'rowid': int(rowid),
                        'peer_id': handle_id,
                        'chat_id': handle_id,
                        'text': body,
                    }
            if emitted is not None:
                events.append(emitted)
            elif not events and isinstance(rowid, int):
                # Advance past leading non-text/invalid rows (tapbacks, attachments) so LIMIT 50 never stalls;
                # stop advancing once a valid event is queued so a crash before ack() cannot drop that event.
                state['last_rowid'] = max(int(state.get('last_rowid', 0) or 0), rowid)
        return events

    def ack(self, config, state, event):
        rowid = event.get('rowid')
        if isinstance(rowid, int):
            state['last_rowid'] = max(int(state.get('last_rowid', 0) or 0), rowid)

    def send(self, config, target, message):
        if self._cur_platform() != 'darwin':
            raise ConnectorUnavailableError('iMessage connector requires a macOS host')
        peer = str(target or '').strip()
        text = str((message or {}).get('text') or '')
        rows = _buttons_of(message)
        if rows:
            extra = [
                f"Reply {b['data']} for {b['label']}"
                for row in rows for b in row
                if b['data'] not in text
            ]
            if extra:
                text = (text + '\n' if text else '') + '\n'.join(extra)
        if not peer or '\x00' in peer or '\x00' in text:
            raise ConnectorError('invalid iMessage recipient or text')
        # Static script on stdin; untrusted recipient and text passed strictly via argv.
        res = self._osascript(['osascript', '-', peer, text], input_text=IMESSAGE_APPLESCRIPT, timeout=OSASCRIPT_TIMEOUT_SEC)
        if res.returncode != 0:
            err = (res.stderr or '').strip() or f'osascript exit {res.returncode}'
            raise ConnectorError(f'iMessage send failed: {err}')
        return {'ok': True}


def default_adapters():
    return {
        'telegram': TelegramAdapter(),
        'slack': SlackAdapter(),
        'discord': DiscordAdapter(),
        'imessage': IMessageAdapter(),
    }

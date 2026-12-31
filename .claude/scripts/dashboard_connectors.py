# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: outbound Two-Way Connector Hub for Telegram, Slack, Discord, and macOS iMessage.
# Zero inbound ports. Host state lives beside AUTH (0600 JSON + 0600 SQLite). Action tokens are 128-bit single-use
# SHA-256 hashed with 10-minute expiry and live user/role/toggle/askedAt/patchSha rechecks.
import base64
import binascii
import json
import os
import queue
import re
import sqlite3
import sys
import threading
import time

import dashboard_connectors_ws as _cws
import dashboard_server_auth as _auth
import dashboard_server_base as _base
import dashboard_server_control as _control
import dashboard_server_webpush as _webpush
import dashboard_server_webpush_rules as _wpr
from dashboard_connectors_store import (  # noqa: F401
    CRED_KEYS,
    DEFAULT_TOGGLES,
    PAIR_TTL_SEC,
    PROVIDER_LABELS,
    PROVIDERS,
    TOKEN_TTL_SEC,
    change_store,
    consume_action_token,
    consume_pair_code,
    db_path,
    decrypted_config,
    has_enabled_connectors,
    invalidate_provider_tokens,
    issue_action_token,
    issue_pair_code,
    public_provider_view,
    read_store,
    store_path,
)
from dashboard_connectors_store import (
    db_record_event as _db_record_event,
)
from dashboard_connectors_store import (
    encrypt_secret as _encrypt_secret,
)
from dashboard_term_state import term_stamp as _term_stamp

POLL_ERROR_BACKOFF_SEC = 10.0
POLL_IDLE_WAIT_SEC = 2.0
POLL_FAST_EMPTY_BACKOFF_SEC = 0.25
MAX_CONNECTOR_BODY = 16384
MAX_TOKEN_DATA_LEN = 64
TOKEN_PREFIX = 'cv:'
_NO_STORE = {'Cache-Control': 'no-store'}

_CONVEYOR_DIR = os.path.join(_control.PLUGIN_ROOT, 'conveyor')
if _CONVEYOR_DIR not in sys.path:
    sys.path.insert(0, _CONVEYOR_DIR)
from pylib.foreman import tell as _foreman_tell

_FILE_CMD_RE = re.compile(r'^/?file\s+#?([1-9][0-9]*)$', re.IGNORECASE)
_PAIR_CMD_RE = re.compile(r'^/?pair\s+([A-Za-z0-9_-]{8,64})$', re.IGNORECASE)
_TELL_CMD_RE = re.compile(r'^/?tell\s+foreman\s+(.+)$', re.IGNORECASE | re.DOTALL)
_TOKEN_RE = re.compile(r'^cv:([A-Za-z0-9_-]{16,48})$')
_FIXED_CMD_RE = re.compile(r'^/?(status|pause|resume|push)$', re.IGNORECASE)
_SAFE_CRED_RE = re.compile(r'^[^\x00-\x1f\x7f]{1,512}$')

COMMAND_USAGE = (
    'Commands: status, pause, resume, push, file <held issue>, tell foreman <message>'
)


# --- Command grammar parser ---

def parse_command(text):
    """Parse strict fixed grammar for inbound connector text. Returns (cmd, arg) or (None, error)."""
    if not isinstance(text, str):
        return None, COMMAND_USAGE
    raw = text.strip()
    if not raw:
        return None, COMMAND_USAGE
    m = _TOKEN_RE.fullmatch(raw)
    if m:
        return 'token', m.group(1)
    m = _PAIR_CMD_RE.fullmatch(raw)
    if m:
        return 'pair', m.group(1)
    m = _FIXED_CMD_RE.fullmatch(raw)
    if m:
        return m.group(1).lower(), None
    m = _FILE_CMD_RE.fullmatch(raw)
    if m:
        return 'file', m.group(1)
    m = _TELL_CMD_RE.fullmatch(raw)
    if m:
        msg = _foreman_tell.oneline(m.group(1))
        if not msg:
            return None, 'tell foreman requires a non-empty message'
        if len(msg) > _foreman_tell.MAX:
            return None, f'message exceeds {_foreman_tell.MAX} characters'
        return 'tell_foreman', msg
    return None, COMMAND_USAGE


# --- Default host integrations (reusing existing Board helpers) ---

def _default_patch_sha(repo, card):
    if not (_base.REPO.fullmatch(repo) and _base.CARD.fullmatch(card)):
        return ''
    try:
        run = _control.run_script(
            ['bash', os.path.join(_base.HERE, 'dashboard.sh'), '--diff', repo, card],
            _base.DONEWHEN_LIMIT,
        )
    except (OSError, ValueError):
        return ''
    if run.returncode != 0:
        return ''
    try:
        data = json.loads(run.stdout)
    except ValueError:
        return ''
    sha = data.get('patchSha') if isinstance(data, dict) else ''
    return sha if isinstance(sha, str) else ''


def _default_shot(repo, card, filename):
    if not (_base.REPO.fullmatch(repo) and _base.CARD.fullmatch(card) and _base.SHOT.fullmatch(filename)):
        return None
    try:
        run = _control.run_script(
            ['bash', os.path.join(_base.HERE, 'dashboard.sh'), '--shot', repo, card, filename],
            _base.SHOT_LIMIT,
        )
    except (OSError, ValueError):
        return None
    if run.returncode != 0:
        return None
    try:
        raw = base64.b64decode(run.stdout)
    except (binascii.Error, ValueError):
        return None
    return raw or None


def _default_decision_asked_at(repo, decision_id):
    try:
        env = dict(os.environ, CONVEYOR_LEDGER=_control.record_ledger(repo))
        run = _control.run_script(['bash', os.path.join(_base.HERE, 'decision.sh'), 'list'], 15, env)
    except (OSError, ValueError):
        return None
    if run.returncode != 0:
        return None
    try:
        rows = json.loads(run.stdout)
    except ValueError:
        return None
    for row in rows if isinstance(rows, list) else []:
        if isinstance(row, dict) and row.get('id') == decision_id and row.get('answeredAt') is None:
            return row.get('askedAt')
    return None


def _default_answer_fn(user, body, *, via=None):
    import dashboard_server_answer as _answer
    return _answer.record_answer(user, body, via=via)


def _default_control_fn(directory, body, user, *, via=None):
    import dashboard_server_handler as _handler
    return _handler.run_control(directory, body, user, via=via)


def _default_tell_fn(repo, message):
    import dashboard_server_term_foreman as _term_foreman
    from pylib.foreman import common as _foreman_common
    if not repo:
        return False, 'no default project repo is configured for this connector'
    try:
        project = _term_foreman._term_resolve_foreman_checkout(repo)
    except _auth.Refused as exc:
        return False, str(exc)
    msg = _foreman_tell.oneline(message)
    if not msg:
        return False, 'tell foreman requires a non-empty message'
    if len(msg) > _foreman_tell.MAX:
        return False, f'message exceeds {_foreman_tell.MAX} characters'
    pending_dir = os.path.join(project['foremanDir'], 'pending')
    if not _foreman_common.pending_put(f'Message from a connector: {msg}\n', directory=pending_dir):
        return False, 'Could not write the message to the Foreman wake queue'
    return True, 'Sent to Foreman'


def _default_repo_for(entry):
    if entry.get('defaultRepo'):
        return entry['defaultRepo']
    try:
        _host, _target, _main, records = _control.conveyor_host()
        return next(iter(records), '')
    except ValueError:
        return ''


def _default_log_ruling(question, answer, user, *, repo=None, via=None):
    return _control.log_ruling(question, answer, user, repo=repo, via=via)


# --- Hub ---

class ConnectorHub:
    """Outbound-only coordinator managing adapters, snapshot notifications, pairing, tokens, and routing."""

    def __init__(self, *, adapters=None, answer_fn=None, control_fn=None, tell_fn=None,
                 patch_sha_fn=None, shot_fn=None, decision_asked_at_fn=None, log_ruling_fn=None,
                 clock_fn=None, directory=None):
        self.adapters = adapters if adapters is not None else _cws.default_adapters()
        self._answer_fn = answer_fn or _default_answer_fn
        self._control_fn = control_fn or _default_control_fn
        self._tell_fn = tell_fn or _default_tell_fn
        self._patch_sha_fn = patch_sha_fn or _default_patch_sha
        self._shot_fn = shot_fn or _default_shot
        self._decision_asked_at_fn = decision_asked_at_fn or _default_decision_asked_at
        self._log_ruling_fn = log_ruling_fn or _default_log_ruling
        self._clock = clock_fn or time.time
        self.directory = directory or ''
        self.lock = threading.Lock()
        self.stopped = threading.Event()
        self.queue = queue.Queue()
        self.prev_panels = None
        self.prev_decisions = None
        self.seen = {}
        self._threads = {}
        self._sender = None

    def start(self, directory=None):
        if directory:
            self.directory = directory
        with self.lock:
            self.stopped.clear()
            if self._sender is None or not self._sender.is_alive():
                self._sender = threading.Thread(target=self._run_sender, name='connector-send', daemon=True)
                self._sender.start()
            for name in PROVIDERS:
                th = self._threads.get(name)
                if th is None or not th.is_alive():
                    th = threading.Thread(target=self._poll_loop, args=(name,), name=f'connector-{name}', daemon=True)
                    self._threads[name] = th
                    th.start()

    def stop(self):
        self.stopped.set()
        self.queue.put(None)

    def reset_state(self):
        with self.lock:
            self.prev_panels = None
            self.prev_decisions = None
            self.seen.clear()
        while True:
            try:
                self.queue.get_nowait()
            except queue.Empty:
                break

    def _set_status(self, provider, ok, status, reason):
        rec = {'ok': bool(ok), 'status': status, 'reason': str(reason)[:300], 'at': _term_stamp(self._clock())}

        def update(store):
            store['providers'][provider]['lastStatus'] = rec

        try:
            change_store(update)
        except OSError:
            pass
        return rec

    def _poll_loop(self, provider):
        adapter = self.adapters[provider]
        state = {}
        last_cursor = None
        while not self.stopped.is_set():
            store = read_store()
            entry = store['providers'][provider]
            if not entry['enabled']:
                self.stopped.wait(POLL_IDLE_WAIT_SEC)
                continue
            if not state and entry.get('cursor'):
                state.update(entry['cursor'])
            if last_cursor is None:
                last_cursor = dict(entry.get('cursor') or {})
            try:
                cfg = decrypted_config(entry, provider)
                started = time.monotonic()
                events = adapter.receive(cfg, state, timeout=20.0)
                elapsed = time.monotonic() - started
                for ev in events or []:
                    self.handle_event(provider, ev, adapter=adapter, cfg=cfg)
                    adapter.ack(cfg, state, ev)
                new_cursor = self._cursor_of(state)
                cursor_changed = new_cursor != last_cursor
                if new_cursor and cursor_changed:
                    self._persist_cursor(provider, state, new_cursor)
                    last_cursor = dict(new_cursor)
                if not events and not cursor_changed:
                    wait_sec = adapter.poll_interval_sec
                    if wait_sec <= 0 and elapsed < 0.05:
                        wait_sec = POLL_FAST_EMPTY_BACKOFF_SEC
                    if wait_sec > 0:
                        self.stopped.wait(wait_sec)
            except _cws.ConnectorConflictError as exc:
                self._set_status(provider, False, 'conflict', str(exc))
                self.stopped.wait(POLL_ERROR_BACKOFF_SEC)
            except _cws.WsUnavailableError as exc:
                self._set_status(provider, False, 'wsproto-missing', str(exc))
                self.stopped.wait(POLL_ERROR_BACKOFF_SEC)
            except _cws.ConnectorError as exc:
                self._set_status(provider, False, 'error', str(exc))
                self.stopped.wait(POLL_ERROR_BACKOFF_SEC)
            except (OSError, ValueError, KeyError, TypeError, sqlite3.Error) as exc:
                self._set_status(provider, False, 'error', f'unexpected error: {exc.__class__.__name__}')
                self.stopped.wait(POLL_ERROR_BACKOFF_SEC)

    @staticmethod
    def _cursor_of(state):
        return {k: state[k] for k in ('offset', 'last_rowid', 'seq', 'session_id', 'resume_gateway_url') if k in state}

    def _persist_cursor(self, provider, state, keep=None):
        keep = self._cursor_of(state) if keep is None else keep
        if not keep:
            return

        def update(store):
            store['providers'][provider]['cursor'] = keep

        try:
            change_store(update)
        except OSError:
            pass

    def _send_reply(self, adapter, cfg, target, text, *, buttons=None, photo=None, photo_name=None, photo_type=None):
        msg = {'text': text}
        if buttons:
            msg['buttons'] = buttons
        if photo:
            msg['photo_bytes'] = photo
            if photo_name:
                msg['photo_name'] = photo_name
            if photo_type:
                msg['photo_type'] = photo_type
        return adapter.send(cfg, target, msg)

    def _live_role(self, user):
        return _auth.role_of(_auth.read_store(), user)

    def _handle_pair(self, provider, event, code, adapter, cfg):
        board_user = consume_pair_code(provider, code, now=self._clock())
        if not board_user:
            return self._send_reply(adapter, cfg, event['chat_id'], 'Pairing code is invalid, expired, or already used.')
        if self._live_role(board_user) != 'admin':
            return self._send_reply(adapter, cfg, event['chat_id'], 'Pairing refused: user is no longer an admin.')
        peer_id = str(event['peer_id'])
        chat_id = str(event['chat_id'])
        paired_at = _term_stamp(self._clock())

        def save(store):
            store['providers'][provider]['paired'] = {
                'peerId': peer_id,
                'chatId': chat_id,
                'user': board_user,
                'pairedAt': paired_at,
            }

        change_store(save)
        try:
            _auth.audit(board_user, 'connector-pair', board_user, provider=provider, peer=peer_id)
        except OSError:
            pass
        self._send_reply(adapter, cfg, chat_id, f'Paired with Conveyor as {board_user} via {adapter.label}.')
        return {'ok': True, 'action': 'pair', 'user': board_user}

    def handle_event(self, provider, event, *, adapter=None, cfg=None):
        adapter = adapter or self.adapters[provider]
        store = read_store()
        entry = store['providers'][provider]
        if cfg is None:
            cfg = decrypted_config(entry, provider)
        now = self._clock()
        if not _db_record_event(provider, event.get('event_id'), now):
            return {'ok': False, 'reason': 'duplicate'}
        chat_id = str(event.get('chat_id') or event.get('peer_id') or '')
        peer_id = str(event.get('peer_id') or '')
        if event.get('kind') == 'message':
            cmd, arg = parse_command(event.get('text') or '')
            if cmd == 'pair':
                return self._handle_pair(provider, event, arg, adapter, cfg)
        paired = entry.get('paired')
        if not paired or str(paired.get('peerId')) != peer_id:
            return {'ok': False, 'reason': 'unpaired-peer'}
        user = paired['user']
        role = self._live_role(user)
        if role is None:
            self._send_reply(adapter, cfg, chat_id, 'Access refused: paired Board user no longer exists.')
            return {'ok': False, 'reason': 'user-missing'}
        if event.get('kind') == 'callback':
            data = str(event.get('callback_data') or '')
            m = _TOKEN_RE.fullmatch(data)
            if not m:
                return {'ok': False, 'reason': 'invalid-callback'}
            return self._handle_token(provider, entry, adapter, cfg, peer_id, chat_id, user, role, m.group(1), now)
        cmd, arg = parse_command(event.get('text') or '')
        if cmd == 'token':
            return self._handle_token(provider, entry, adapter, cfg, peer_id, chat_id, user, role, arg, now)
        if cmd is None:
            self._send_reply(adapter, cfg, chat_id, arg)
            return {'ok': False, 'reason': arg}
        return self._handle_command(provider, entry, adapter, cfg, chat_id, user, role, cmd, arg)

    def _handle_token(self, provider, entry, adapter, cfg, peer_id, chat_id, user, role, raw_token, now):
        tok, err = consume_action_token(raw_token, provider=provider, peer_id=peer_id, now=now)
        if tok is None:
            self._send_reply(adapter, cfg, chat_id, f'Refused: {err}.')
            return {'ok': False, 'reason': err}
        if tok['board_user'] != user:
            self._send_reply(adapter, cfg, chat_id, 'Refused: action token belongs to a different user.')
            return {'ok': False, 'reason': 'user-mismatch'}
        toggles = entry['toggles']
        action = tok['action']
        repo = tok['repo']
        if action == 'decision_answer':
            if not toggles['decisionReplies']:
                self._send_reply(adapter, cfg, chat_id, 'Decision replies are turned off for this connector.')
                return {'ok': False, 'reason': 'toggle-off'}
            live_asked = self._decision_asked_at_fn(repo, tok['target_id'])
            if not live_asked or live_asked != tok['asked_at']:
                self._send_reply(adapter, cfg, chat_id, 'Refused: decision was re-asked, answered, or closed.')
                return {'ok': False, 'reason': 'stale-asked-at'}
            ans = str(tok['payload'].get('answer') or '')
            body = {'id': tok['target_id'], 'answer': ans, 'askedAt': tok['asked_at'], 'repo': repo}
            code, msg = self._answer_fn(user, body, via=adapter.label)
            self._send_reply(adapter, cfg, chat_id, msg if code == 200 else f'Refused: {msg}')
            return {'ok': code == 200, 'status': code, 'message': msg}
        if action in ('approve_stage', 'approve_confirm'):
            if not toggles['directApprovals']:
                self._send_reply(adapter, cfg, chat_id, 'Direct 2-tap approvals are turned off for this connector.')
                return {'ok': False, 'reason': 'toggle-off'}
            if role != 'admin':
                self._send_reply(adapter, cfg, chat_id, 'Refused: only an admin may approve from a connector.')
                return {'ok': False, 'reason': 'not-admin'}
            expected_sha = tok['patch_sha'] or ''
            if tok['target_kind'] == 'waiting':
                live_sha = self._patch_sha_fn(repo, tok['target_id'])
            elif tok['target_kind'] == 'pipeline':
                live_sha = self._live_pipeline_sha(repo, tok['target_id'])
            else:
                live_sha = ''
            if not expected_sha or live_sha != expected_sha:
                self._send_reply(adapter, cfg, chat_id, 'Refused: patch is stale or changed since this button was sent.')
                return {'ok': False, 'reason': 'stale-patch'}
            if action == 'approve_stage':
                confirm_tok = issue_action_token(
                    provider=provider, peer_id=peer_id, board_user=user, repo=repo,
                    target_id=tok['target_id'], target_kind=tok['target_kind'],
                    patch_sha=expected_sha, action='approve_confirm', payload=tok['payload'], now=now,
                )
                short_sha = expected_sha[:12]
                approve_arg = str(tok['payload'].get('approveArg') or tok['target_id'])
                verb = 'Queue' if tok['target_kind'] == 'pipeline' else 'Approve'
                prompt = (
                    f'Confirm {verb} for {repo} {approve_arg} (patch {short_sha}).\n'
                    f'Reply {TOKEN_PREFIX}{confirm_tok} or tap Confirm below (expires in 10 min).'
                )
                self._send_reply(
                    adapter, cfg, chat_id, prompt,
                    buttons=[[{'label': f'Confirm {verb} ({short_sha[:7]})', 'data': f'{TOKEN_PREFIX}{confirm_tok}'}]],
                )
                return {'ok': True, 'action': 'approve_stage', 'confirmToken': confirm_tok}
            approve_arg = str(tok['payload'].get('approveArg') or tok['target_id'])
            if tok['target_kind'] == 'pipeline':
                ctl_action, done_verb = 'release', 'Queued'
            else:
                ctl_action, done_verb = 'approve', 'Approved'
            code, msg = self._control_fn(
                self.directory, {'action': ctl_action, 'repo': repo, 'args': [approve_arg]}, user, via=adapter.label,
            )
            reply = f'{done_verb} by {user} via {adapter.label}: {msg}' if code == 200 else f'Refused: {msg}'
            self._send_reply(adapter, cfg, chat_id, reply)
            return {'ok': code == 200, 'status': code, 'message': msg}
        self._send_reply(adapter, cfg, chat_id, 'Refused: unknown action token type.')
        return {'ok': False, 'reason': 'unknown-action'}

    def _handle_command(self, provider, entry, adapter, cfg, chat_id, user, role, cmd, arg):
        if not entry['toggles']['commands']:
            self._send_reply(adapter, cfg, chat_id, 'Belt & Foreman commands are turned off for this connector.')
            return {'ok': False, 'reason': 'toggle-off'}
        repo = _default_repo_for(entry)
        if cmd == 'status':
            snap = self._status_summary()
            self._send_reply(adapter, cfg, chat_id, snap)
            return {'ok': True, 'action': 'status', 'message': snap}
        if cmd == 'tell_foreman':
            ok, msg = self._tell_fn(repo, f'[{adapter.label}, {user}] {arg}')
            if ok:
                try:
                    self._log_ruling_fn(f'Connector tell foreman: {arg}', msg, user, repo=repo or None, via=adapter.label)
                except OSError:
                    pass
            self._send_reply(adapter, cfg, chat_id, msg)
            return {'ok': ok, 'action': 'tell_foreman', 'message': msg}
        if role != 'admin':
            self._send_reply(adapter, cfg, chat_id, 'Refused: only an admin may run belt control commands.')
            return {'ok': False, 'reason': 'not-admin'}
        if not repo:
            self._send_reply(adapter, cfg, chat_id, 'No default project repo is configured for this connector.')
            return {'ok': False, 'reason': 'no-repo'}
        action_map = {
            'pause': ('pause', []),
            'resume': ('resume', []),
            'push': ('push-now', []),
            'file': ('release', [arg]),
        }
        action, args = action_map[cmd]
        code, msg = self._control_fn(
            self.directory, {'action': action, 'repo': repo, 'args': args}, user, via=adapter.label,
        )
        reply = f'Done by {user} via {adapter.label}: {msg}' if code == 200 else f'Refused: {msg}'
        self._send_reply(adapter, cfg, chat_id, reply)
        return {'ok': code == 200, 'status': code, 'message': msg}

    def _status_summary(self):
        with self.lock:
            panels = self.prev_panels
        if not panels:
            return 'Conveyor status: no snapshot loaded yet.'
        belt = _wpr.part_data(panels.get('belt')) or {}
        needs = _wpr.part_data(panels.get('needs')) or {}
        cards = needs.get('cards') if isinstance(needs.get('cards'), dict) else {}
        active = _wpr.active_count(belt)
        blocked = len(cards.get('blocked') or [])
        asks = len(cards.get('asks') or [])
        waiting = len(cards.get('waiting') or [])
        return (
            f'Conveyor status: {active if active is not None else "?"} active, '
            f'{blocked} blocked, {asks} asks, {waiting} awaiting approval.'
        )

    def _live_pipeline_sha(self, repo, issue_id):
        with self.lock:
            panels = self.prev_panels
        if not panels:
            return ''
        needs = _wpr.part_data(panels.get('needs')) or {}
        cards = needs.get('cards') if isinstance(needs.get('cards'), dict) else {}
        for item in cards.get('pipeline') or []:
            if isinstance(item, dict) and (item.get('repo') or 'default') == repo and str(item.get('issue') or '') == str(issue_id):
                return _auth.sha(f'pipeline:{repo}:{item["issue"]}:{item.get("since") or ""}')
        return ''

    @staticmethod
    def _decision_event(item):
        repo = str(item.get('repo') or 'default')
        dec_id = str(item.get('id') or '')
        asked_at = str(item.get('askedAt') or '')
        if not dec_id or not asked_at:
            return None
        ev = _wpr._make_event(
            'needs', repo, 'decision', dec_id, asked_at,
            f'Decision waiting in {repo}', f'Needs decision: {dec_id}',
            'warn', {'kind': 'dock', 'filter': 'asks'},
        )
        ev['rawRepo'] = repo
        ev['rawId'] = dec_id
        ev['askedAt'] = asked_at
        return ev

    @classmethod
    def _decision_events(cls, prev_decisions, next_decisions, seen):
        if not isinstance(prev_decisions, list) or not isinstance(next_decisions, list):
            return []
        prev_keys = {
            ev['key']
            for item in prev_decisions if isinstance(item, dict)
            for ev in (cls._decision_event(item),) if ev is not None
        }
        out = []
        for item in next_decisions:
            if not isinstance(item, dict):
                continue
            ev = cls._decision_event(item)
            if ev is not None and ev['key'] not in prev_keys and ev['key'] not in seen:
                out.append(ev)
        return out

    @classmethod
    def _rearm_decision_seen(cls, next_decisions, seen):
        if not isinstance(next_decisions, list):
            return
        cur_keys = {
            ev['key']
            for item in next_decisions if isinstance(item, dict)
            for ev in (cls._decision_event(item),) if ev is not None
        }
        for key in list(seen):
            if isinstance(key, str) and ':decision:' in key and key not in cur_keys:
                seen.discard(key)

    def _find_needs_item(self, panels, ev):
        needs = _wpr.part_data(panels.get('needs')) or {}
        if ev.get('kind') == 'decision':
            want_repo = ev.get('rawRepo') or ev.get('repo')
            want_id = str(ev.get('rawId') or ev.get('id') or '')
            want_asked = ev.get('askedAt')
            for item in needs.get('decisions') or []:
                if not isinstance(item, dict):
                    continue
                if (
                    (item.get('repo') or 'default') == want_repo
                    and str(item.get('id') or '') == want_id
                    and (not want_asked or str(item.get('askedAt') or '') == str(want_asked))
                ):
                    return item
            return None
        cards = needs.get('cards') if isinstance(needs.get('cards'), dict) else {}
        group_map = {'ask': 'asks', 'waiting': 'waiting', 'pipeline': 'pipeline', 'before': 'before', 'blocked': 'blocked'}
        group = cards.get(group_map.get(ev.get('kind'), ''))
        if not isinstance(group, list):
            return None
        for item in group:
            if not isinstance(item, dict):
                continue
            repo = item.get('repo') or 'default'
            ident = str(item.get('card') or item.get('issue') or '')
            if repo == ev.get('repo') and ident == str(ev.get('id')):
                return item
        return None

    def _build_event_message(self, provider, entry, ev, panels, now):
        toggles = entry['toggles']
        paired = entry['paired']
        adapter = self.adapters.get(provider)
        supports_buttons = getattr(adapter, 'supports_buttons', True)
        item_repo = ev.get('rawRepo') or ev.get('repo')
        nav = _webpush.url_for_target(entry.get('origin', ''), ev.get('target'), repo=item_repo)
        text = f'{ev["title"]}\n{nav}'
        buttons = []
        photo = None
        photo_name = None
        photo_type = None
        item = self._find_needs_item(panels, ev)
        if toggles['richContent'] and item is not None:
            body_parts = [ev.get('body') or '']
            if ev['kind'] in ('ask', 'decision') and item.get('question'):
                body_parts.append(str(item['question']))
            elif ev['kind'] == 'waiting' and item.get('sentence'):
                body_parts.append(str(item['sentence']))
            elif ev['kind'] == 'pipeline' and item.get('cost'):
                body_parts.append(f'Cost to every card: {item["cost"]}')
            text = f'{ev["title"]}\n' + '\n'.join(p for p in body_parts if p) + f'\n{nav}'
            shots = item.get('shots') if isinstance(item.get('shots'), list) else None
            if shots and item.get('card'):
                first = shots[0]
                fname = first.get('file') if isinstance(first, dict) else first if isinstance(first, str) else ''
                m = _base.SHOT.fullmatch(fname) if isinstance(fname, str) else None
                if m:
                    raw = self._shot_fn(item_repo, item['card'], fname)
                    if raw:
                        photo = raw
                        photo_name = fname
                        photo_type = _base.SHOT_TYPES.get(m.group(2), 'image/png')
        if toggles['decisionReplies'] and ev['kind'] == 'decision' and item is not None:
            raw_opts = item.get('options') if isinstance(item.get('options'), list) else []
            opts = [o.strip() for o in raw_opts if isinstance(o, str) and o.strip()]
            if not opts and isinstance(item.get('proposedDefault'), str) and item['proposedDefault'].strip():
                opts = [item['proposedDefault'].strip()]
            dec_id = str(item.get('id') or '')
            asked_at = str(item.get('askedAt') or '')
            if dec_id and asked_at and opts:
                row = []
                for ans in opts[:4]:
                    tok = issue_action_token(
                        provider=provider, peer_id=paired['peerId'], board_user=paired['user'],
                        repo=item_repo, target_id=dec_id, target_kind='decision',
                        asked_at=asked_at, action='decision_answer', payload={'answer': ans}, now=now,
                    )
                    label = ans[:40]
                    row.append({'label': label, 'data': f'{TOKEN_PREFIX}{tok}'})
                    if not supports_buttons:
                        text += f'\nReply {TOKEN_PREFIX}{tok} for {label}'
                buttons.append(row)
        if toggles['directApprovals'] and ev['kind'] in ('waiting', 'pipeline') and item is not None:
            approve_arg = str(item.get('issue') or item.get('card') or '')
            target_id = str(item.get('card') or item.get('issue') or '')
            patch_sha = ''
            if ev['kind'] == 'waiting' and item.get('card'):
                patch_sha = self._patch_sha_fn(item_repo, item['card'])
            elif ev['kind'] == 'pipeline' and item.get('issue'):
                patch_sha = _auth.sha(f'pipeline:{item_repo}:{item["issue"]}:{item.get("since") or ""}')
            if patch_sha and target_id and approve_arg:
                tok = issue_action_token(
                    provider=provider, peer_id=paired['peerId'], board_user=paired['user'],
                    repo=item_repo, target_id=target_id, target_kind=ev['kind'],
                    patch_sha=patch_sha, action='approve_stage', payload={'approveArg': approve_arg}, now=now,
                )
                verb = 'Queue' if ev['kind'] == 'pipeline' else 'Approve'
                buttons.append([{'label': f'{verb} ({patch_sha[:7]})', 'data': f'{TOKEN_PREFIX}{tok}'}])
                text += f'\n{verb} token: {TOKEN_PREFIX}{tok}'
            elif ev['kind'] == 'waiting':
                text += '\nDirect approve unavailable: could not read kept patchSha.'
        return text, buttons, photo, photo_name, photo_type

    def on_snapshot(self, panels):
        next_snap = {k: panels[k] for k in _wpr.PARTS if isinstance(panels, dict) and k in panels}
        if not next_snap:
            return
        store = read_store()
        now = self._clock()
        raw_needs = _wpr.part_data(next_snap.get('needs'))
        raw_decisions = raw_needs.get('decisions') if isinstance(raw_needs, dict) and isinstance(raw_needs.get('decisions'), list) else None
        with self.lock:
            prev = self.prev_panels
            prev_dec = self.prev_decisions
            base_needs = _wpr.needs_baseline(prev.get('needs') if prev else None, next_snap.get('needs'))
            next_snap['needs'] = base_needs
            self.prev_panels = next_snap
            if raw_decisions is not None:
                self.prev_decisions = list(raw_decisions)
            for name in PROVIDERS:
                seen = self.seen.setdefault(name, set())
                _wpr.rearm_seen(next_snap, seen, prev)
                self._rearm_decision_seen(raw_decisions, seen)
            if prev is None and prev_dec is None:
                return
            job_panels = (
                dict(next_snap, needs=dict(base_needs if isinstance(base_needs, dict) else {}, decisions=list(raw_decisions)))
                if raw_decisions is not None else next_snap
            )
            deliveries = []
            prefs = {'enabled': True, 'events': {'needs': True, 'suite': True, 'idle': False, 'terminal': False}}
            for name in PROVIDERS:
                entry = store['providers'][name]
                if not (entry['enabled'] and entry['paired'] and entry['toggles']['notifications']):
                    continue
                seen = self.seen.setdefault(name, set())
                evs = _wpr.diff(prev, next_snap, prefs, seen) if prev is not None else []
                evs = evs + self._decision_events(prev_dec, raw_decisions, seen)
                for ev in evs:
                    seen.add(ev['key'])
                    deliveries.append({
                        'provider': name,
                        'peerId': entry['paired']['peerId'],
                        'user': entry['paired']['user'],
                        'ev': ev,
                        'panels': job_panels,
                        'now': now,
                    })
        for job in deliveries:
            self.queue.put(job)

    def deliver_one(self, job):
        name, ev, next_snap, now = job['provider'], job['ev'], job['panels'], job['now']
        entry = read_store()['providers'][name]
        paired = entry.get('paired')
        if not (entry['enabled'] and paired and entry['toggles']['notifications']):
            return False
        if paired.get('peerId') != job['peerId'] or paired.get('user') != job['user']:
            return False
        adapter = self.adapters[name]
        try:
            cfg = decrypted_config(entry, name)
            text, buttons, photo, photo_name, photo_type = self._build_event_message(name, entry, ev, next_snap, now)
            self._send_reply(
                adapter, cfg, paired['chatId'], text,
                buttons=buttons, photo=photo, photo_name=photo_name, photo_type=photo_type,
            )
            return True
        except _cws.ConnectorError as exc:
            self._set_status(name, False, 'error', str(exc))
            return False

    def drain_deliveries(self):
        while True:
            try:
                job = self.queue.get_nowait()
            except queue.Empty:
                return
            if job is not None:
                self.deliver_one(job)

    def _run_sender(self):
        while not self.stopped.is_set():
            job = self.queue.get()
            if job is None:
                return
            try:
                self.deliver_one(job)
            except (OSError, ValueError, KeyError, TypeError, sqlite3.Error) as exc:
                self._set_status(job['provider'], False, 'error', f'delivery error: {exc.__class__.__name__}')


CONNECTOR_HUB = ConnectorHub()


# --- Admin HTTP routes (/api/connectors and /api/connectors/*) ---

def _require_admin(handler, *, write=False):
    if write and not handler.own_page():
        handler.send_error(403)
        return None
    user = handler.authed()
    if not user:
        handler.reply(401, 'log in to manage connectors')
        return None
    if not _auth.is_admin(user):
        handler.reply(403, 'only an admin manages connectors')
        return None
    return user


def _provider_of(body):
    p = body.get('provider') if isinstance(body, dict) else None
    return p if isinstance(p, str) and p in PROVIDERS else None


def handle_get(handler, path):
    if path != '/api/connectors':
        return handler.send_error(404)
    if _require_admin(handler, write=False) is None:
        return None
    store = read_store()
    items = [public_provider_view(name, store['providers'][name], CONNECTOR_HUB.adapters[name]) for name in PROVIDERS]
    return handler.json_reply(200, {'connectors': items}, _NO_STORE)


def handle_post(handler, path):
    user = _require_admin(handler, write=True)
    if user is None:
        return None
    body = handler.json_body(MAX_CONNECTOR_BODY)
    if body is None:
        return None
    provider = _provider_of(body)
    if provider is None:
        return handler.reply(400, f'provider must be one of: {", ".join(PROVIDERS)}')
    if path == '/api/connectors/configure':
        return _handle_configure(handler, provider, body, user)
    if path == '/api/connectors/pair':
        return _handle_pair_issue(handler, provider, user)
    if path == '/api/connectors/test':
        return _handle_test(handler, provider)
    if path == '/api/connectors/toggles':
        return _handle_toggles(handler, provider, body, user)
    if path == '/api/connectors/revoke':
        return _handle_revoke(handler, provider, user)
    return handler.send_error(404)


def _handle_configure(handler, provider, body, user):
    allowed = {'provider', 'enabled', 'origin', 'defaultRepo', 'credentials'}
    if not set(body) <= allowed:
        return handler.reply(400, 'unexpected connector configuration fields')
    creds_in = body.get('credentials')
    if creds_in is not None and not isinstance(creds_in, dict):
        return handler.reply(400, 'credentials must be an object')
    for k, v in (creds_in or {}).items():
        if k not in CRED_KEYS[provider]:
            return handler.reply(400, f'unknown credential field {k!r} for {provider}')
        if v is not None and v != '' and not (isinstance(v, str) and _SAFE_CRED_RE.fullmatch(v.strip())):
            return handler.reply(400, f'invalid value for credential {k!r}')
    if 'origin' in body and body['origin'] != '':
        orig = body['origin']
        if not (isinstance(orig, str) and orig.startswith('https://') and len(orig) <= 256):
            return handler.reply(400, 'origin must be an https:// URL or empty')
    if 'defaultRepo' in body and body['defaultRepo'] != '' and not (
        isinstance(body['defaultRepo'], str) and _base.REPO.fullmatch(body['defaultRepo'])
    ):
        return handler.reply(400, 'invalid defaultRepo')
    if 'enabled' in body and not isinstance(body['enabled'], bool):
        return handler.reply(400, 'enabled must be a boolean')

    def update(store):
        entry = store['providers'][provider]
        if 'enabled' in body:
            entry['enabled'] = body['enabled']
        if 'origin' in body:
            entry['origin'] = body['origin'].rstrip('/')
        if 'defaultRepo' in body:
            entry['defaultRepo'] = body['defaultRepo']
        for k, v in (creds_in or {}).items():
            if v is None or v == '':
                entry['encryptedCreds'].pop(k, None)
            else:
                entry['encryptedCreds'][k] = _encrypt_secret(v.strip())
        return entry

    try:
        entry = change_store(update)
    except OSError as exc:
        return handler.reply(500, f'could not save connector config: {exc.strerror or exc}')
    try:
        _auth.audit(user, 'connector-configure', user, provider=provider, enabled=entry['enabled'])
    except OSError:
        pass
    _webpush._wake_feed()
    return handler.json_reply(200, public_provider_view(provider, entry, CONNECTOR_HUB.adapters[provider]), _NO_STORE)


def _handle_pair_issue(handler, provider, user):
    try:
        code, expires_at = issue_pair_code(provider, user)
    except (OSError, sqlite3.Error) as exc:
        return handler.reply(500, f'could not create pairing code: {exc}')
    try:
        _auth.audit(user, 'connector-pair-code', user, provider=provider)
    except OSError:
        pass
    return handler.json_reply(200, {'provider': provider, 'code': code, 'expiresAt': expires_at}, _NO_STORE)


def _handle_test(handler, provider):
    store = read_store()
    entry = store['providers'][provider]
    adapter = CONNECTOR_HUB.adapters[provider]
    try:
        cfg = decrypted_config(entry, provider)
        status = adapter.check(cfg)
    except _cws.ConnectorError as exc:
        status = {'ok': False, 'status': 'error', 'reason': str(exc)}
    sent = False
    if status.get('ok') and entry.get('paired'):
        try:
            adapter.send(cfg, entry['paired']['chatId'], {'text': f'Conveyor test message via {adapter.label}.'})
            sent = True
        except _cws.ConnectorError as exc:
            status = {'ok': False, 'status': 'send-error', 'reason': str(exc)}
    CONNECTOR_HUB._set_status(provider, status.get('ok', False), status.get('status', 'error'), status.get('reason', ''))
    return handler.json_reply(200 if status.get('ok') else 502, {**status, 'sent': sent}, _NO_STORE)


def _handle_toggles(handler, provider, body, user):
    toggles = body.get('toggles')
    if not isinstance(toggles, dict) or not set(toggles) <= set(DEFAULT_TOGGLES) or not all(isinstance(v, bool) for v in toggles.values()):
        return handler.reply(400, f'toggles must be booleans from: {", ".join(DEFAULT_TOGGLES)}')

    def update(store):
        entry = store['providers'][provider]
        entry['toggles'].update(toggles)
        return entry

    try:
        entry = change_store(update)
    except OSError as exc:
        return handler.reply(500, f'could not update connector toggles: {exc.strerror or exc}')
    try:
        _auth.audit(user, 'connector-toggles', user, provider=provider, toggles=dict(entry['toggles']))
    except OSError:
        pass
    _webpush._wake_feed()
    return handler.json_reply(200, {'provider': provider, 'toggles': dict(entry['toggles'])}, _NO_STORE)


def _handle_revoke(handler, provider, user):
    old_peer = None

    def update(store):
        nonlocal old_peer
        entry = store['providers'][provider]
        old_peer = entry['paired']['peerId'] if entry.get('paired') else None
        entry['paired'] = None
        return entry

    try:
        change_store(update)
        invalidate_provider_tokens(provider)
    except (OSError, sqlite3.Error) as exc:
        return handler.reply(500, f'could not revoke connector pairing: {exc}')
    try:
        _auth.audit(user, 'connector-revoke', user, provider=provider, peer=old_peer)
    except OSError:
        pass
    _webpush._wake_feed()
    return handler.json_reply(200, {'ok': True, 'provider': provider, 'revoked': old_peer is not None}, _NO_STORE)

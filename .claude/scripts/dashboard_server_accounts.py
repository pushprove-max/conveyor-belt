# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: admin-only account inventory, sign-in broker, and removal routes (/api/accounts/*,
# /ws/accounts/login). Every HTTP response sets Cache-Control: no-store. Every sign-in flow is bound to both the
# initiating session and a random flowToken (isolating separate LOCAL tabs), and canary secrets never enter rulings,
# HTTP logs, argv, exceptions, or persisted flow metadata.
import hmac
import json
import os
import secrets
import subprocess
import sys
import tempfile
import threading
import time
import urllib.parse

import dashboard_server_accounts_validate as _val
import dashboard_server_accounts_ws as _ws
import dashboard_server_auth as _auth
import dashboard_server_base as _base
import dashboard_server_control as _control
import dashboard_server_ssh as _ssh
import dashboard_server_term as _term
import dashboard_server_update as _update

MAX_ACCT_BODY = 1024
ACCT_READ_LIMIT = 30
ACCT_ACTION_LIMIT = 60
ACCT_FLOW_TTL = 1800.0
ACCT_FLOWS_FILE = os.path.join(os.path.dirname(_base.AUTH), 'account-login-flows.json')
ACCT_ADMIN_MSG = 'only an admin manages accounts and usage guards'
ACCT_LOGIN_MSG = 'log in to manage accounts'
NO_STORE = {'Cache-Control': 'no-store'}

ACCOUNT_CONTROL_ACTIONS = frozenset({
    'account', 'review-account', 'account-order', 'account-policy', 'guard', 'guard-5h',
})

_FLOWS_LOCK = threading.Lock()
_FLOWS_BY_DIR = {}


def reset_state():
    """Clear in-memory flow bindings and OpenCode WS tickets (used by tests for isolation)."""
    with _FLOWS_LOCK:
        _FLOWS_BY_DIR.clear()
    _ws.reset_tickets()


def account_control_ok(action, args):
    """Validate POST /control `account-order` and `account-policy` payloads."""
    return _val.account_control_ok(action, args)


def admin_required(action, _args, user):
    """Restrict POST /control account-pool, review-account, policy, and usage-guard mutations to admins."""
    if action in ACCOUNT_CONTROL_ACTIONS and not _auth.is_admin(user):
        return ACCT_ADMIN_MSG
    return None


def _session_key(handler, user=None):
    """Derive a caller-binding key from live auth cookie or LOCAL loopback mode.
    Trusted-device logins bind to pp_device so flow bindings survive Board restarts that clear SESSIONS."""
    jar = _auth.own_cookies(handler.headers.get('Cookie', ''))
    if 'pp_device' in jar and user and user != _base.LOCAL:
        dh = _auth.sha(jar['pp_device'])
        u = _auth.users_of(_auth.read_store()).get(user)
        now = time.time()
        if any(isinstance(d, dict) and isinstance(d.get('sha'), str)
               and hmac.compare_digest(d['sha'], dh) and _auth.device_ok(d, now)
               for d in _auth.devices_of(u).values()):
            return 'dev:' + dh
    if 'pp_session' in jar:
        s = _base.SESSIONS.get(_auth.sha(jar['pp_session']))
        if s is not None:
            return 'sess:' + _auth.sha(jar['pp_session'])
    return 'local'


def _flow_store_path():
    # Keep flow metadata beside _base.AUTH, outside the Board's static served directory.
    return os.path.join(os.path.dirname(_base.AUTH), 'account-login-flows.json')


def _load_flows_locked():
    path = _flow_store_path()
    if path in _FLOWS_BY_DIR:
        return _FLOWS_BY_DIR[path]
    flows = {}
    if os.path.isfile(path) and not os.path.islink(path):
        try:
            fd = os.open(path, os.O_RDONLY | getattr(os, 'O_NOFOLLOW', 0))
            with os.fdopen(fd, encoding='utf-8') as f:
                data = json.load(f)
            if isinstance(data, dict):
                now = time.time()
                for jid, rec in data.items():
                    if (
                        isinstance(jid, str) and _val.JOB_ID_RE.fullmatch(jid)
                        and isinstance(rec, dict)
                        and isinstance(rec.get('tokenHash'), str)
                        and isinstance(rec.get('sessionKey'), str)
                        and isinstance(rec.get('user'), str)
                        and rec.get('cli') in _val.SUPPORTED_CLIS
                        and isinstance(rec.get('exp'), (int, float))
                        and rec['exp'] > now
                    ):
                        flows[jid] = dict(rec)
        except (OSError, ValueError):
            flows = {}
    _FLOWS_BY_DIR[path] = flows
    return flows


def _save_flows_locked(flows):
    """Persist hash-only flow binding metadata atomically with mode 0600 (no secrets stored)."""
    path = _flow_store_path()
    if os.path.islink(path):
        return
    parent = os.path.dirname(path) or '.'
    os.makedirs(parent, mode=0o700, exist_ok=True)
    now = time.time()
    kept = {jid: rec for jid, rec in flows.items() if rec.get('exp', 0) > now}
    _FLOWS_BY_DIR[path] = kept
    fd = None
    tmp = None
    try:
        fd, tmp = tempfile.mkstemp(dir=parent, prefix='.account-login-flows.')
        with os.fdopen(fd, 'w', encoding='utf-8') as f:
            fd = None
            json.dump(kept, f, separators=(',', ':'))
        os.chmod(tmp, 0o600)
        os.replace(tmp, path)
        tmp = None
    except OSError:
        if fd is not None:
            try:
                os.close(fd)
            except OSError:
                pass
        if tmp is not None:
            try:
                os.remove(tmp)
            except OSError:
                pass


def _acct_label(account):
    return account if isinstance(account, str) and _base.ACCOUNT.fullmatch(account) else 'default'


def _status_for_error(err_code):
    if err_code in ('invalid_input', 'code_rejected', 'reserved_name', 'unsupported', 'invalid_url'):
        return 400
    if err_code in ('forbidden',):
        return 403
    if err_code in ('account_not_found', 'no_active_job'):
        return 404
    if err_code in ('worker_busy', 'account_busy', 'account_in_use', 'code_already_used', 'conflict_committing',
                    'duplicate_identity', 'identity_mismatch', 'inspection_failed'):
        return 409
    if err_code == 'host_timeout':
        return 504
    if err_code == 'host_start_failed':
        return 500
    if err_code == 'host_too_old':
        return 501
    return 502


def _looks_host_too_old(run):
    if run.returncode != 2:
        return False
    err = (run.stderr or '').lower()
    return 'unknown command' in err or 'usage:' in err


def _validate_start(body):
    err = _base.check_extra(body, ('cli', 'intent', 'account'))
    if err:
        return None, 'invalid_input'
    cli = body.get('cli')
    intent = body.get('intent')
    account = body.get('account')
    if cli not in _val.SUPPORTED_CLIS or intent not in _val.INTENTS:
        return None, 'invalid_input'
    if cli not in _val.MULTI_ACCOUNT_CLIS:
        if intent == 'add':
            return None, 'unsupported'
        if account is not None and account != 'default':
            return None, 'invalid_input'
        account = None
    elif account is not None:
        if not isinstance(account, str) or not _base.ACCOUNT.fullmatch(account):
            return None, 'invalid_input'
        if intent == 'add' and account.lower() == 'default':
            return None, 'reserved_name'
        if cli == 'codex' and account.lower() == 'review':
            return None, 'reserved_name'
    elif intent == 'add':
        return None, 'invalid_input'
    return {'cli': cli, 'intent': intent, 'account': account}, None


def _validate_flow_ref(body, *, allow_code=False):
    allowed = ('jobId', 'flowToken', 'code') if allow_code else ('jobId', 'flowToken')
    if _base.check_extra(body, allowed):
        return None, 'invalid_input'
    job_id = body.get('jobId')
    tok = body.get('flowToken')
    if not (isinstance(job_id, str) and _val.JOB_ID_RE.fullmatch(job_id)):
        return None, 'invalid_input'
    if not (isinstance(tok, str) and _val.TOKEN_RE.fullmatch(tok)):
        return None, 'forbidden'
    if allow_code:
        if not _val.is_valid_code(body.get('code')):
            return None, 'code_rejected'
        return {'jobId': job_id, 'flowToken': tok, 'code': body['code']}, None
    return {'jobId': job_id, 'flowToken': tok}, None


def _validate_remove(body):
    if _base.check_extra(body, ('cli', 'account')):
        return None, 'invalid_input'
    cli = body.get('cli')
    account = body.get('account')
    if cli not in _val.SUPPORTED_CLIS or not isinstance(account, str) or not _base.ACCOUNT.fullmatch(account):
        return None, 'invalid_input'
    if account.lower() == 'default':
        return None, 'reserved_name'
    if cli not in _val.MULTI_ACCOUNT_CLIS:
        return None, 'unsupported'
    return {'cli': cli, 'account': account}, None


class Accounts:
    """Mixin adding /api/accounts/* and /ws/accounts/login to Handler."""

    def do_GET(self):
        path = urllib.parse.urlsplit(self.path).path
        if path == '/ws/accounts/login':
            return self.accounts_ws(path)
        return super().do_GET()

    def do_POST(self):
        path = urllib.parse.urlsplit(self.path).path
        if path.startswith('/api/accounts/'):
            return self.accounts_post(path)
        return super().do_POST()

    def _acct_json(self, code, obj):
        return self.json_reply(code, obj, NO_STORE)

    def _acct_err(self, code, err_code, extra=None):
        payload = {'ok': False, 'error': err_code, 'message': _val.error_message(err_code)}
        if extra:
            payload.update(extra)
        return self._acct_json(code, payload)

    def _acct_host(self):
        try:
            host, target, engine, _records = _control.conveyor_host()
            run_main = engine if target is not None else _control.board_main()
        except ValueError:
            self._acct_err(503, 'host_unreachable')
            return None
        return host, target, engine, run_main

    def _acct_run_json(self, info, subargs, timeout, *, stdin_text=None):
        """Execute a host account/login CLI command without ever returning raw stderr or exception text."""
        _host, target, engine, run_main = info
        script = _update._conv_cmd(run_main, engine, subargs, remote=target is not None)
        argv = _ssh.host_argv(target, script)
        try:
            run = _control.run_script(argv, timeout, stdin=stdin_text)
        except subprocess.TimeoutExpired:
            return None, 'host_timeout'
        except OSError:
            return None, 'host_start_failed'
        if run.returncode == 255 and target is not None:
            return None, 'host_unreachable'
        raw_out = (run.stdout or '').strip()
        if not raw_out:
            if _looks_host_too_old(run):
                return None, 'host_too_old'
            return None, 'host_error'
        try:
            obj = json.loads(raw_out)
        except ValueError:
            if _looks_host_too_old(run):
                return None, 'host_too_old'
            return None, 'host_error'
        if not isinstance(obj, dict):
            return None, 'host_error'
        return obj, None

    def _acct_authorize(self, validator, *, max_body=MAX_ACCT_BODY, allow_empty=False):
        """Enforce own_page(), authed(), is_admin(), bounded JSON, and post-read auth recheck with no-store."""
        if not self.own_page():
            self._acct_err(403, 'forbidden')
            return None
        user = self.authed()
        if not user:
            self.reply(401, ACCT_LOGIN_MSG, NO_STORE)
            return None
        if not _auth.is_admin(user):
            self.reply(403, ACCT_ADMIN_MSG, NO_STORE)
            return None
        length = self.headers.get('Content-Length', '')
        if allow_empty and length in ('', '0'):
            body = {}
        else:
            if not length.isdigit() or int(length) > max_body:
                self._acct_err(413 if length.isdigit() else 400, 'invalid_input')
                return None
            try:
                body = json.loads(self.rfile.read(int(length)))
            except ValueError:
                self._acct_err(400, 'invalid_input')
                return None
            if not isinstance(body, dict):
                self._acct_err(400, 'invalid_input')
                return None
        data, verr = validator(body)
        if verr:
            self._acct_err(_status_for_error(verr), verr)
            return None
        if self.authed() != user:
            self.reply(401, ACCT_LOGIN_MSG, NO_STORE)
            return None
        if not _auth.is_admin(user):
            self.reply(403, ACCT_ADMIN_MSG, NO_STORE)
            return None
        return user, data, _session_key(self, user)

    def _acct_ruling(self, kind, cli, account, outcome, user):
        """Write a fixed-vocabulary ruling row with no URLs, codes, tokens, or emails."""
        safe_cli = cli if cli in _val.SUPPORTED_CLIS else 'unknown'
        safe_acct = _acct_label(account)
        safe_out = outcome if outcome in _val.ALL_PHASES or outcome in _val.FIXED_ERROR_CODES or outcome in ('started', 'removed') else 'login_failed'
        try:
            _control.log_ruling(f'Board account {kind}', f'{safe_cli} {safe_acct} | {safe_out}', user)
        except OSError:
            return False
        return True

    def _acct_check_flow(self, job_id, user, session_key, flow_token=None, token_hash=None):
        want_hash = token_hash if token_hash is not None else _auth.sha(flow_token)
        with _FLOWS_LOCK:
            flows = _load_flows_locked()
            rec = flows.get(job_id)
            if rec is None or rec.get('exp', 0) <= time.time():
                if rec is not None:
                    del flows[job_id]
                    _save_flows_locked(flows)
                return None
            if rec.get('user') != user:
                return None
            if not hmac.compare_digest(rec.get('sessionKey', ''), session_key):
                return None
            if not hmac.compare_digest(rec.get('tokenHash', ''), want_hash):
                return None
            return dict(rec)

    def _acct_store_flow(self, job_id, user, session_key, cli, intent, account):
        tok = secrets.token_urlsafe(32)
        now = time.time()
        rec = {
            'jobId': job_id,
            'user': user,
            'sessionKey': session_key,
            'tokenHash': _auth.sha(tok),
            'cli': cli,
            'intent': intent,
            'account': account,
            'createdAt': now,
            'exp': now + ACCT_FLOW_TTL,
            'terminalLogged': False,
        }
        with _FLOWS_LOCK:
            flows = _load_flows_locked()
            flows[job_id] = rec
            _save_flows_locked(flows)
        return tok

    def _acct_drop_flow(self, job_id):
        with _FLOWS_LOCK:
            flows = _load_flows_locked()
            if job_id in flows:
                del flows[job_id]
                _save_flows_locked(flows)

    def _acct_mark_terminal_logged(self, job_id):
        with _FLOWS_LOCK:
            flows = _load_flows_locked()
            rec = flows.get(job_id)
            if rec is None or rec.get('terminalLogged'):
                return False
            rec['terminalLogged'] = True
            _save_flows_locked(flows)
            return True

    def _acct_list(self, _user, _data, _skey):
        info = self._acct_host()
        if info is None:
            return None
        obj, err = self._acct_run_json(info, ['account', 'list', '--json'], ACCT_READ_LIMIT)
        if err:
            return self._acct_err(_status_for_error(err), err)
        if not obj.get('ok'):
            code = _val.normalize_error_code(obj.get('error'), 'host_error')
            return self._acct_err(_status_for_error(code), code)
        inv = _val.sanitize_inventory(obj.get('accounts'))
        if inv is None:
            return self._acct_err(502, 'host_error')
        active_job = None
        status_err = None
        st_obj, s_err = self._acct_run_json(info, ['login', 'status', '--json'], ACCT_READ_LIMIT)
        if s_err:
            status_err = s_err
        elif not st_obj.get('ok'):
            status_err = _val.normalize_error_code(st_obj.get('error'), 'host_error')
        elif st_obj.get('job') is not None:
            # Never expose prompt/URL/code from /api/accounts/list.
            active_job, _ = _val.sanitize_job(st_obj.get('job'), include_prompt=False)
            if active_job is None:
                status_err = 'host_error'
        payload = {'ok': True, 'accounts': inv, 'activeJob': active_job}
        if status_err is not None:
            print(f'dashboard: account login status error ({status_err})', file=sys.stderr, flush=True)
            payload['statusError'] = status_err
        return self._acct_json(200, payload)

    def _acct_start(self, user, data, skey):
        info = self._acct_host()
        if info is None:
            return None
        subargs = ['login', 'start', data['cli'], '--intent', data['intent']]
        if data['account'] is not None:
            subargs += ['--account', data['account']]
        subargs.append('--json')
        obj, err = self._acct_run_json(info, subargs, ACCT_ACTION_LIMIT)
        if err:
            return self._acct_err(_status_for_error(err), err)
        if not obj.get('ok'):
            code = _val.normalize_error_code(obj.get('error'), 'login_failed')
            return self._acct_err(_status_for_error(code), code)
        job, prompt_err = _val.sanitize_job(obj)
        if job is None:
            return self._acct_err(502, 'host_error')
        if prompt_err:
            return self._acct_err(502, prompt_err)
        tok = self._acct_store_flow(job['jobId'], user, skey, data['cli'], data['intent'], data['account'])
        self._acct_ruling('login', data['cli'], data['account'], 'started', user)
        print(f"dashboard: account login started ({data['cli']} {_acct_label(data['account'])}) by {user}", file=sys.stderr, flush=True)
        return self._acct_json(200, {'ok': True, 'flowToken': tok, 'job': job})

    def _acct_poll(self, user, data, skey):
        rec = self._acct_check_flow(data['jobId'], user, skey, flow_token=data['flowToken'])
        if rec is None:
            return self._acct_err(403, 'forbidden')
        info = self._acct_host()
        if info is None:
            return None
        obj, err = self._acct_run_json(info, ['login', 'status', '--job', data['jobId'], '--json'], ACCT_READ_LIMIT)
        if err:
            return self._acct_err(_status_for_error(err), err)
        if not obj.get('ok'):
            code = _val.normalize_error_code(obj.get('error'), 'host_error')
            return self._acct_err(_status_for_error(code), code)
        if obj.get('job') is None:
            return self._acct_err(404, 'no_active_job')
        job, prompt_err = _val.sanitize_job(obj.get('job'))
        if job is None:
            return self._acct_err(502, 'host_error')
        if prompt_err:
            job['prompt'] = None
            job['error'] = 'invalid_prompt_url'
            return self._acct_json(502, {'ok': False, 'error': 'invalid_prompt_url', 'message': _val.error_message('invalid_prompt_url'), 'job': job})
        if job['phase'] in _val.TERMINAL_PHASES and self._acct_mark_terminal_logged(data['jobId']):
            outcome = job['phase'] if job['phase'] == 'succeeded' else (job['error'] or job['phase'])
            self._acct_ruling('login', job['cli'], job['account'], outcome, user)
            self._acct_drop_flow(data['jobId'])
        return self._acct_json(200, {'ok': True, 'job': job})

    def _acct_code(self, user, data, skey):
        rec = self._acct_check_flow(data['jobId'], user, skey, flow_token=data['flowToken'])
        if rec is None:
            return self._acct_err(403, 'forbidden')
        info = self._acct_host()
        if info is None:
            return None
        # Pass the pasted code ONLY on stdin (never argv, env, files, logs, or rulings).
        obj, err = self._acct_run_json(
            info, ['login', 'code', '--job', data['jobId'], '--json'], ACCT_ACTION_LIMIT,
            stdin_text=data['code'] + '\n',
        )
        if err:
            return self._acct_err(_status_for_error(err), err)
        if not obj.get('ok'):
            code = _val.normalize_error_code(obj.get('error'), 'code_rejected')
            return self._acct_err(_status_for_error(code), code)
        return self._acct_json(200, {'ok': True, 'jobId': data['jobId'], 'accepted': True})

    def _acct_cancel(self, user, data, skey):
        rec = self._acct_check_flow(data['jobId'], user, skey, flow_token=data['flowToken'])
        if rec is None:
            return self._acct_err(403, 'forbidden')
        info = self._acct_host()
        if info is None:
            return None
        obj, err = self._acct_run_json(info, ['login', 'cancel', '--job', data['jobId'], '--json'], ACCT_ACTION_LIMIT)
        if err:
            return self._acct_err(_status_for_error(err), err)
        job = _val.sanitize_job(obj.get('job'), include_prompt=False)[0] if obj.get('job') is not None else None
        if not obj.get('ok'):
            code = _val.normalize_error_code(obj.get('error'), 'login_failed')
            return self._acct_err(_status_for_error(code), code, {'job': job} if job else None)
        if self._acct_mark_terminal_logged(data['jobId']):
            self._acct_ruling('login', rec['cli'], rec.get('account'), 'cancelled', user)
        self._acct_drop_flow(data['jobId'])
        return self._acct_json(200, {'ok': True, 'job': job})

    def _acct_ticket(self, user, data, skey):
        rec = self._acct_check_flow(data['jobId'], user, skey, flow_token=data['flowToken'])
        if rec is None:
            return self._acct_err(403, 'forbidden')
        if rec.get('cli') != 'opencode':
            return self._acct_err(400, 'unsupported')
        try:
            ticket, ttl = _ws.issue_opencode_ticket(
                self.headers.get('Cookie', ''),
                job_id=data['jobId'],
                session_key=skey,
                user=user,
                token_hash=rec['tokenHash'],
                peer_ip=self.client_address[0],
                host=self.headers.get('Host', ''),
                server_port=self.server.server_address[1],
                origin=self.headers.get('Origin'),
            )
        except _auth.Refused as e:
            return self.reply(e.code, str(e), NO_STORE)
        return self._acct_json(200, {
            'ok': True,
            'ticket': ticket,
            'expiresIn': ttl,
            'autoLinks': False,
            'osc52': False,
            'scrollback': 0,
        })

    def _acct_remove(self, user, data, _skey):
        info = self._acct_host()
        if info is None:
            return None
        obj, err = self._acct_run_json(info, ['account', 'remove', data['cli'], data['account'], '--json'], ACCT_ACTION_LIMIT)
        if err:
            return self._acct_err(_status_for_error(err), err)
        if not obj.get('ok'):
            code = _val.normalize_error_code(obj.get('error'), 'account_in_use')
            extra = {}
            if obj.get('affectedProjects') is not None:
                extra['affectedProjects'] = _val.sanitize_repo_list(obj.get('affectedProjects'))
            if obj.get('uninspectableProjects') is not None:
                extra['uninspectableProjects'] = _val.sanitize_uninspectable(obj.get('uninspectableProjects'))
            return self._acct_err(_status_for_error(code), code, extra)
        self._acct_ruling('remove', data['cli'], data['account'], 'removed', user)
        print(f"dashboard: account removed ({data['cli']} {data['account']}) by {user}", file=sys.stderr, flush=True)
        return self._acct_json(200, {
            'ok': True,
            'cli': data['cli'],
            'account': data['account'],
            'removed': True,
            'preservedCredentials': bool(obj.get('preservedCredentials', True)),
        })

    def accounts_post(self, path):
        routes = {
            '/api/accounts/list': (lambda b: ({}, 'invalid_input') if b else ({}, None), self._acct_list, 256, True),
            '/api/accounts/login/start': (_validate_start, self._acct_start, MAX_ACCT_BODY, False),
            '/api/accounts/login/poll': (_validate_flow_ref, self._acct_poll, MAX_ACCT_BODY, False),
            '/api/accounts/login/code': (lambda b: _validate_flow_ref(b, allow_code=True), self._acct_code, MAX_ACCT_BODY, False),
            '/api/accounts/login/cancel': (_validate_flow_ref, self._acct_cancel, MAX_ACCT_BODY, False),
            '/api/accounts/login/ticket': (_validate_flow_ref, self._acct_ticket, MAX_ACCT_BODY, False),
            '/api/accounts/remove': (_validate_remove, self._acct_remove, 512, False),
        }
        entry = routes.get(path)
        if entry is None:
            return self._acct_err(404, 'invalid_input')
        validator, fn, max_body, allow_empty = entry
        authed = self._acct_authorize(validator, max_body=max_body, allow_empty=allow_empty)
        if authed is None:
            return None
        user, data, skey = authed
        return fn(user, data, skey)

    def accounts_ws(self, path):
        store = _auth.read_store()
        user = self.authed(store)
        if not user:
            return self.reply(401, ACCT_LOGIN_MSG, NO_STORE)
        if not _auth.is_admin(user):
            return self.reply(403, ACCT_ADMIN_MSG, NO_STORE)
        if not self.own_origin():
            return self._acct_err(403, 'forbidden')
        wsproto_mod = _term.term_wsproto()
        if wsproto_mod is None:
            return self._acct_err(503, 'host_unreachable')
        skey = _session_key(self, user)

        def flow_ok(job_id, req_user, req_skey, tok_hash):
            rec = self._acct_check_flow(job_id, req_user, req_skey, token_hash=tok_hash)
            return rec is not None and rec.get('cli') == 'opencode'

        return _ws.serve_opencode_ws(self, path, user, store, skey, flow_ok, wsproto_mod)

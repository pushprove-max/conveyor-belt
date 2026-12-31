# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: standalone strict validators, fixed error vocabulary, streaming OSC52 stripper,
# and account-policy control validators for /api/accounts/* and /control account-order / account-policy.
# Delegates canonical URL, loopback, code, and constant definitions to conveyor/pylib/login_common.py and
# conveyor/pylib/control/routes.py so host and Board share one source of truth.
import json
import os
import re
import sys

import dashboard_server_base as _base


def _load_pylib():
    """Import canonical sign-in and account-policy modules from conveyor/pylib."""
    conveyor_dir = os.path.join(os.path.dirname(os.path.dirname(_base.HERE)), 'conveyor')
    if conveyor_dir not in sys.path:
        sys.path.insert(0, conveyor_dir)
    from pylib import login_common
    from pylib.control import routes
    return login_common, routes


_lc, _routes = _load_pylib()

SUPPORTED_CLIS = _lc.SUPPORTED_CLIS
MULTI_ACCOUNT_CLIS = _lc.MULTI_ACCOUNT_CLIS
INTENTS = _lc.INTENTS
ACTIVE_PHASES = _lc.ACTIVE_PHASES
TERMINAL_PHASES = _lc.TERMINAL_PHASES
ALL_PHASES = ACTIVE_PHASES | TERMINAL_PHASES

JOB_ID_RE = _lc.JOB_ID_RE
CODEX_CODE_RE = re.compile(r'^[A-Za-z0-9][A-Za-z0-9-]{3,31}$')
TOKEN_RE = re.compile(r'^[A-Za-z0-9_-]{16,128}$')
MAX_URL_LENGTH = _lc.MAX_URL_LENGTH
MAX_CODE_BYTES = _lc.MAX_CODE_BYTES

AGY_CALLBACK = _lc.AGY_CALLBACK
AGY_CHALLENGE_PARAMS = _lc.AGY_CHALLENGE_PARAMS
AGY_CONTINUE_HOSTS = _lc.AGY_CONTINUE_HOSTS

CODEX_RESERVED = _routes.CODEX_RESERVED
POLICY_KEYS = _routes.POLICY_KEYS
POLICY_MAX_JSON = 4096

ERROR_MESSAGES = {
    'account_busy': 'a live card is currently using this account',
    'account_in_use': 'this account is referenced by one or more projects',
    'account_not_found': 'account was not found on the host',
    'cancelled': 'sign-in was cancelled',
    'cli_missing': 'the CLI is not installed on the host',
    'code_already_used': 'a code has already been accepted for this sign-in',
    'code_rejected': 'the pasted code was rejected',
    'conflict_committing': 'sign-in is already committing credentials and cannot be cancelled',
    'credential_store_unavailable': 'the credential store is unavailable on the host',
    'duplicate_identity': 'this provider account is already registered',
    'forbidden': 'this session or flow token cannot access that sign-in job',
    'host_error': 'the host returned an unexpected response',
    'host_start_failed': 'could not start the host command',
    'host_timeout': 'the host did not finish in time',
    'host_too_old': 'the host engine does not support account sign-in yet',
    'host_unreachable': 'the host did not answer',
    'identity_mismatch': 'signed-in identity does not match the existing account',
    'inspection_failed': 'one or more projects could not be inspected',
    'invalid_input': 'request input is invalid',
    'invalid_prompt_url': 'the host returned an invalid authorization URL',
    'invalid_url': 'authorization URL was rejected',
    'login_expired': 'sign-in expired',
    'login_failed': 'sign-in failed',
    'no_active_job': 'no matching sign-in job was found',
    'reserved_name': 'that account name is reserved',
    'unsupported': 'this operation is not supported for that CLI',
    'verification_required': 'account verification is required before signing in',
    'worker_busy': 'another sign-in is already running on this host',
}

FIXED_ERROR_CODES = frozenset(ERROR_MESSAGES)


def error_message(code):
    return ERROR_MESSAGES.get(code, ERROR_MESSAGES['login_failed'])


def normalize_error_code(raw, fallback='login_failed'):
    return raw if isinstance(raw, str) and raw in FIXED_ERROR_CODES else fallback


def is_valid_code(val):
    if not isinstance(val, str):
        return False
    try:
        # Require exact match so trailing CR/LF accepted by validate_pasted_code is rejected in JSON.
        return _lc.validate_pasted_code(val.encode('utf-8')) == val
    except (UnicodeEncodeError, _lc.LoginError):
        return False


def _validate_url(fn, raw_url):
    if not isinstance(raw_url, str):
        return None
    try:
        url = fn(raw_url)
    except _lc.LoginError:
        return None
    # Require exact match so trailing punctuation stripped by login_common._clean_url_token is rejected.
    return url if url == raw_url else None


def validate_claude_auth_url(raw_url):
    return _validate_url(_lc.validate_claude_auth_url, raw_url)


def validate_codex_device_url(raw_url):
    return _validate_url(lambda u: _lc.validate_prompt_url('codex', u), raw_url)


def validate_agy_auth_url(raw_url):
    return _validate_url(_lc.validate_agy_auth_url, raw_url)


def validate_agy_challenge_url(raw_url):
    return _validate_url(_lc.validate_agy_challenge_url, raw_url)


def sanitize_prompt(cli, phase, raw_prompt):
    """Validate and return a safe prompt dict for phase=='waiting', or (None, error_code_or_None)."""
    if phase != 'waiting' or raw_prompt is None:
        return None, None
    if not isinstance(raw_prompt, dict):
        return None, 'invalid_prompt_url'
    if cli == 'opencode':
        return ({'mode': 'pty'}, None) if raw_prompt.get('mode') == 'pty' else (None, 'invalid_prompt_url')
    if cli == 'claude':
        url = validate_claude_auth_url(raw_prompt.get('url'))
        return ({'url': url}, None) if url else (None, 'invalid_prompt_url')
    if cli == 'codex':
        url = validate_codex_device_url(raw_prompt.get('url'))
        code = raw_prompt.get('code')
        if url and isinstance(code, str) and CODEX_CODE_RE.fullmatch(code):
            return {'url': url, 'code': code}, None
        return None, 'invalid_prompt_url'
    if cli == 'antigravity':
        url = validate_agy_auth_url(raw_prompt.get('url'))
        return ({'url': url}, None) if url else (None, 'invalid_prompt_url')
    return None, 'invalid_prompt_url'


def sanitize_job(raw, *, include_prompt=True):
    """Allowlist and independently validate a login job dict from the host.
    Returns (sanitized_dict_or_None, prompt_err_code_or_None)."""
    if not isinstance(raw, dict):
        return None, None
    job_id = raw.get('jobId')
    cli = raw.get('cli')
    phase = raw.get('phase')
    if not (isinstance(job_id, str) and JOB_ID_RE.fullmatch(job_id)):
        return None, None
    if cli not in SUPPORTED_CLIS or phase not in ALL_PHASES:
        return None, None
    intent = raw.get('intent') if raw.get('intent') in INTENTS else None
    account = raw.get('account')
    if not (account is None or (isinstance(account, str) and _base.ACCOUNT.fullmatch(account))):
        account = None

    err_raw = raw.get('error')
    err_code = normalize_error_code(err_raw) if err_raw is not None else None
    verify_url = None
    if cli == 'antigravity' and raw.get('verificationUrl') is not None:
        v = validate_agy_challenge_url(raw.get('verificationUrl'))
        if v is not None:
            verify_url = v
        elif err_code is None:
            err_code = 'invalid_prompt_url'

    prompt = None
    prompt_err = None
    if include_prompt and phase == 'waiting':
        prompt, prompt_err = sanitize_prompt(cli, phase, raw.get('prompt'))
        if prompt_err is not None and err_code is None:
            err_code = prompt_err

    out = {
        'jobId': job_id,
        'cli': cli,
        'intent': intent,
        'account': account,
        'phase': phase,
        'prompt': prompt if include_prompt and phase == 'waiting' else None,
        'error': err_code,
        'verificationUrl': verify_url if include_prompt else None,
        'expiresAt': raw.get('expiresAt') if isinstance(raw.get('expiresAt'), str) else None,
        'startedAt': raw.get('startedAt') if isinstance(raw.get('startedAt'), str) else None,
        'updatedAt': raw.get('updatedAt') if isinstance(raw.get('updatedAt'), str) else None,
        'codeAccepted': bool(raw.get('codeAccepted', False)),
    }
    return out, prompt_err


def _sanitize_state(raw):
    if not isinstance(raw, dict):
        return None
    out = {}
    for k in ('why', 'since', 'until', 'resetAt', 'observedAt', 'reason', 'at'):
        v = raw.get(k)
        if (isinstance(v, str) and len(v) <= 64 and v.isprintable() and '@' not in v) or (
            k in ('until', 'observedAt') and isinstance(v, (int, float)) and not isinstance(v, bool)
        ):
            out[k] = v
    count = raw.get('count')
    if type(count) is int and count >= 0:
        out['count'] = count
    return out or None


def sanitize_inventory(raw):
    """Allowlist host inventory fields, omitting emails and unknown keys."""
    if not isinstance(raw, dict):
        return None
    inv = {}
    for cli in SUPPORTED_CLIS:
        items = raw.get(cli)
        if not isinstance(items, list):
            return None
        cleaned = []
        for ent in items:
            if not isinstance(ent, dict):
                continue
            name = ent.get('name')
            if not isinstance(name, str) or not _base.ACCOUNT.fullmatch(name):
                continue
            rec = {
                'name': name,
                'isDefault': bool(ent.get('isDefault', False)),
                'sig': ent.get('sig') if isinstance(ent.get('sig'), str) and len(ent['sig']) <= 64 else None,
                'state': _sanitize_state(ent.get('state')),
            }
            if isinstance(ent.get('hasCredentials'), bool):
                rec['hasCredentials'] = ent['hasCredentials']
            for dir_key in ('configDir', 'home'):
                val = ent.get(dir_key)
                if isinstance(val, str) and len(val) <= 256 and val.isprintable() and '@' not in val:
                    rec[dir_key] = val
            cleaned.append(rec)
        inv[cli] = cleaned
    return inv


def sanitize_repo_list(raw):
    if not isinstance(raw, list):
        return []
    return [x for x in raw if isinstance(x, str) and _base.REPO.fullmatch(x)]


def sanitize_uninspectable(raw):
    if not isinstance(raw, list):
        return []
    out = []
    for item in raw:
        if isinstance(item, dict) and isinstance(item.get('repo'), str) and _base.REPO.fullmatch(item['repo']):
            out.append({'repo': item['repo'], 'error': 'inspection_failed'})
    return out


class Osc52Stripper:
    """Stateful streaming stripper for OSC52 clipboard sequences across chunk boundaries.
    Drops OSC52 payload bytes immediately with O(1) memory (no scrollback retention)."""

    _PREFIX = b'\x1b]52;'

    def __init__(self):
        self._in_osc = False
        self._seen_esc = False
        self._pending = bytearray()

    def feed(self, data):
        if not data:
            return b''
        out = bytearray()
        i = 0
        n = len(data)
        while i < n:
            if self._in_osc:
                b = data[i]
                i += 1
                if self._seen_esc:
                    self._seen_esc = False
                    if b == 0x5C:  # ESC \ (ST)
                        self._in_osc = False
                elif b == 0x07:  # BEL
                    self._in_osc = False
                elif b == 0x1B:
                    self._seen_esc = True
                continue

            if self._pending:
                b = data[i]
                i += 1
                cand = bytes(self._pending) + bytes((b,))
                if cand == self._PREFIX:
                    self._pending.clear()
                    self._in_osc = True
                    self._seen_esc = False
                elif self._PREFIX.startswith(cand):
                    self._pending.append(b)
                else:
                    # Flush partial non-OSC52 prefix; re-process b in normal mode if ESC.
                    if b == 0x1B:
                        out.extend(self._pending)
                        self._pending.clear()
                        self._pending.append(b)
                    else:
                        out.extend(cand)
                        self._pending.clear()
                continue

            esc = data.find(b'\x1b', i)
            if esc < 0:
                out.extend(data[i:])
                break
            if esc > i:
                out.extend(data[i:esc])
            self._pending.append(0x1B)
            i = esc + 1
        return bytes(out)

    def flush(self):
        if self._in_osc:
            return b''
        res = bytes(self._pending)
        self._pending.clear()
        return res


def _is_strict_int_range(val, lo, hi):
    return type(val) is int and lo <= val <= hi


def _valid_pool(val, cli):
    if not isinstance(val, list) or not val:
        return False
    seen = set()
    for item in val:
        if item is None:
            key = None
        elif isinstance(item, str) and _base.ACCOUNT.fullmatch(item):
            if cli == 'codex' and item.lower() in CODEX_RESERVED:
                return False
            if cli == 'claude' and item == 'default':
                return False
            key = item.lower()
        else:
            return False
        if key in seen:
            return False
        seen.add(key)
    return True


def _valid_policy_value(key, val):
    if key in ('guard', 'guard5h', 'codexGuard', 'codexGuard5h'):
        return val is None or _is_strict_int_range(val, 1, 100)
    if key in ('account', 'reviewAccount'):
        return val is None or (isinstance(val, str) and _base.ACCOUNT.fullmatch(val) is not None)
    if key == 'accountOrder':
        if val is None:
            return True
        if not isinstance(val, dict) or not (set(val) <= {'claude', 'codex'}):
            return False
        return all(_valid_pool(pool, cli) for cli, pool in val.items())
    return False


def validate_account_policy_payload(raw_json):
    """Validate the single JSON argument of `control account-policy <json>`."""
    if not isinstance(raw_json, str) or not raw_json or len(raw_json.encode('utf-8')) > POLICY_MAX_JSON:
        return False
    try:
        obj = json.loads(raw_json)
    except ValueError:
        return False
    if not isinstance(obj, dict) or set(obj) != {'expected', 'set'}:
        return False
    exp, updates = obj['expected'], obj['set']
    if not isinstance(exp, dict) or not isinstance(updates, dict) or not updates:
        return False
    if not (set(exp) <= POLICY_KEYS) or not (set(updates) <= POLICY_KEYS):
        return False
    for k, v in exp.items():
        if not _valid_policy_value(k, v):
            return False
    for k, v in updates.items():
        if not _valid_policy_value(k, v):
            return False
    return True


def account_control_ok(action, args):
    """Shape check for POST /control `account-order` and `account-policy`. Returns None for other actions."""
    if action == 'account-order':
        if len(args) < 2 or args[0] not in MULTI_ACCOUNT_CLIS:
            return False
        rest = args[1:]
        if rest == ['--clear']:
            return True
        if '--clear' in rest:
            return False
        return all(
            x == 'default' or (
                _base.ACCOUNT.fullmatch(x) is not None
                and (args[0] != 'codex' or x.lower() not in CODEX_RESERVED)
            )
            for x in rest
        )
    if action == 'account-policy':
        return len(args) == 1 and validate_account_policy_payload(args[0])
    return None

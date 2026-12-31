# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: POST /api/cards/<card>/feedback, delivering validated private retry notes
# (diff, pin, box, text) to `conveyor.sh retry <target> --notes - [--patch <sha>]` via stdin, with
# lock-checked stale-patch 409 responses, idempotent resends, and opt-in public issue comments.
import json
import math
import os
import re
import shlex
import subprocess
import sys
import time

import dashboard_server_base as _base
import dashboard_server_control as _control
import dashboard_server_pages as _pages
import dashboard_server_ssh as _ssh

FEEDBACK_PATH = re.compile(r'^/api/cards/([^/]+)/feedback$')
FEEDBACK_KEYS = frozenset({'repo', 'card', 'issue', 'patch', 'publicComment', 'notes'})
MAX_FEEDBACK_BODY = 65536  # matches conveyor/pylib/retrynotes.py NOTES_MAX_BYTES, MAX_FILE_BODY and MAX_NOTES_BODY
MAX_PUBLIC_COMMENT = 65000
COMMENT_FAIL_EXIT = 10
COMMENT_FAIL_PREFIX = 'conveyor: feedback retry succeeded, but posting the public comment failed'
IDEM_PREFIX = 'conveyor: retry notes already sent for card '
IDEM_SUFFIX = '; nothing changed'

_STALE_CHANGED_RE = re.compile(
    r'^(?:conveyor:\s*)?stale patch: kept patch of card \S+ changed \(expected [0-9a-f]{40,64}, got ([0-9a-f]{40,64})\)$'
)
_STALE_MISSING_RE = re.compile(
    r'^(?:conveyor:\s*)?stale patch: card \S+ has no kept patch \(expected [0-9a-f]{40,64}\)$'
)
_SHOT_ERR_RE = re.compile(
    r'^(?:conveyor:\s*)?(?:invalid|missing|mismatched) screenshot\b.*$'
)


def _retrynotes():
    """Import conveyor/pylib/retrynotes.py directly as the single source of truth for notes validation."""
    conveyor_dir = os.path.join(os.path.dirname(os.path.dirname(_base.HERE)), 'conveyor')
    if conveyor_dir not in sys.path:
        sys.path.insert(0, conveyor_dir)
    from pylib import retrynotes
    return retrynotes


class _FeedbackError(Exception):
    def __init__(self, code, message):
        super().__init__(message)
        self.code = code


def _stale_patch_of(stderr):
    """Return (current_patch, line) if stderr reports a pylib.retrynotes stale-patch refusal, else None."""
    for line in stderr.splitlines():
        text = line.strip()
        if (m := _STALE_CHANGED_RE.fullmatch(text)) is not None:
            return m.group(1), text
        if _STALE_MISSING_RE.fullmatch(text) is not None:
            return '', text
    return None


def _shot_error_of(stderr):
    """Return error line if stderr reports a pylib.retrynotes screenshot validation failure, else None."""
    for line in stderr.splitlines():
        text = line.strip()
        if _SHOT_ERR_RE.fullmatch(text) is not None:
            return text
    return None


def _idempotent_line(card):
    return f'{IDEM_PREFIX}{card}{IDEM_SUFFIX}'


def _valid_card_target(card):
    """Return the retry target when card matches BELTCARD with an issue-0 or ISSUE suffix, else None."""
    if not isinstance(card, str) or _base.BELTCARD.fullmatch(card) is None:
        return None
    target = _base.retry_target(card)
    if target == card or _base.ISSUE.fullmatch(target) is not None:
        return target
    return None


def _parse_feedback(url_card, raw_body):
    """Validate URL card id and raw JSON bytes; return normalized request dict or raise _FeedbackError."""
    target = _valid_card_target(url_card)
    if target is None:
        raise _FeedbackError(400, 'invalid card id')
    if not raw_body:
        raise _FeedbackError(400, 'feedback payload is empty')
    if b'\x00' in raw_body:
        raise _FeedbackError(400, 'feedback payload contains NUL byte')
    rn = _retrynotes()
    try:
        text = raw_body.decode('utf-8')
    except UnicodeDecodeError as err:
        raise _FeedbackError(400, f'feedback payload is not valid UTF-8: {err}') from None
    try:
        body = json.loads(text, parse_constant=rn._reject_constant)
    except (json.JSONDecodeError, ValueError) as err:
        raise _FeedbackError(400, f'feedback payload is not valid JSON: {err}') from None
    if not isinstance(body, dict):
        raise _FeedbackError(400, 'feedback payload must be a JSON object')
    extra = sorted(set(body) - FEEDBACK_KEYS)
    if extra:
        raise _FeedbackError(400, f'unexpected field(s): {", ".join(extra)}')
    repo = body.get('repo')
    if not isinstance(repo, str) or _base.REPO.fullmatch(repo) is None:
        raise _FeedbackError(400, 'repo is required and must match the Board repo shape')
    card = body.get('card')
    if _valid_card_target(card) is None:
        raise _FeedbackError(400, 'card is required and must be a valid card id')
    if card != url_card:
        raise _FeedbackError(400, f'card mismatch: URL names {url_card}, body names {card}')
    card_issue = int(url_card.rpartition('-')[2])
    if 'issue' in body:
        issue = body['issue']
        if issue is None:
            if card_issue != 0:
                raise _FeedbackError(400, f'issue mismatch: card {url_card} belongs to issue {card_issue}')
        elif type(issue) is not int or issue != card_issue:
            raise _FeedbackError(400, f'issue mismatch: card {url_card} expects issue {card_issue}')
    public_comment = body.get('publicComment', False)
    if not isinstance(public_comment, bool):
        raise _FeedbackError(400, 'publicComment must be a boolean')
    if public_comment and card_issue == 0:
        raise _FeedbackError(400, 'publicComment is not supported for a card with no GitHub issue')
    raw_patch = body.get('patch')
    if raw_patch is None or raw_patch == '':
        patch = ''
    elif isinstance(raw_patch, str) and rn.SHA_RE.fullmatch(raw_patch) is not None:
        patch = raw_patch
    else:
        raise _FeedbackError(400, 'patch must be a 40 to 64 character lowercase hex sha or empty')
    inner = {'card': url_card, 'notes': body.get('notes')}
    if patch:
        inner['patch'] = patch
    try:
        inner_raw = json.dumps(inner, ensure_ascii=False, separators=(',', ':')).encode('utf-8')
    except (TypeError, ValueError) as err:
        raise _FeedbackError(400, f'notes payload could not be encoded: {err}') from None
    if len(inner_raw) > rn.NOTES_MAX_BYTES:
        raise _FeedbackError(413, f'notes payload exceeds {rn.NOTES_MAX_BYTES} bytes')
    try:
        want_patch, notes = rn.validate_payload(inner_raw, url_card, patch)
    except (TypeError, ValueError) as err:
        raise _FeedbackError(400, str(err)) from None
    if not want_patch and any(n['kind'] != 'text' for n in notes):
        raise _FeedbackError(400, '--patch <sha> is required for diff, pin or box notes')
    payload = {'card': url_card, 'notes': notes}
    if want_patch:
        payload['patch'] = want_patch
    stdin_text = json.dumps(payload, ensure_ascii=False, separators=(',', ':')) + '\n'
    if len(stdin_text.encode('utf-8')) > rn.NOTES_MAX_BYTES:
        raise _FeedbackError(413, f'notes payload exceeds {rn.NOTES_MAX_BYTES} bytes')
    return {
        'repo': repo,
        'card': url_card,
        'issue': card_issue,
        'target': target,
        'patch': want_patch,
        'publicComment': public_comment,
        'notes': notes,
        'stdin': stdin_text,
    }


def format_public_comment(card, notes):
    """Build an explicit opt-in public tracker summary reusing pylib.retrynotes._format_note."""
    rn = _retrynotes()
    noun = 'note' if len(notes) == 1 else 'notes'
    header = f'Retry requested for card {card} ({len(notes)} {noun}):'
    body = '\n'.join(rn._format_note(note) for note in notes)
    text = f'{header}\n\n{body}'
    if len(text) > MAX_PUBLIC_COMMENT:
        suffix = '\n> (truncated to fit comment limit)'
        text = text[:MAX_PUBLIC_COMMENT - len(suffix)] + suffix
    return text


def feedback_script(req, main, record):
    """Build the host script that pipes stdin notes to `conveyor.sh retry` and posts opt-in public comments."""
    q = shlex.quote
    conv = f'{_base.OWNER_ENV}CONVEYOR_MAIN={q(record)} bash {q(main + "/conveyor/conveyor.sh")}'
    patch_arg = f' --patch {q(req["patch"])}' if req['patch'] else ''
    lines = [
        f'cd {q(record)} || exit 1',
        'nf=$(mktemp) || { echo "conveyor: a temporary file could not be made; nothing changed" >&2; exit 1; }',
        "trap 'rm -f \"$nf\"' EXIT",
        'cat > "$nf" || { echo "conveyor: could not buffer retry notes; nothing changed" >&2; exit 1; }',
        f'out=$({conv} retry {q(req["target"])} --notes -{patch_arg} < "$nf") || exit $?',
        '[ -z "$out" ] || printf \'%s\\n\' "$out"',
    ]
    if req['publicComment']:
        summary = format_public_comment(req['card'], req['notes'])
        idem = _idempotent_line(req['card'])
        lines.extend([
            f'if ! printf \'%s\\n\' "$out" | grep -Fqx -- {q(idem)}; then',
            (f'  cerr=$({conv} gh-write issue comment {q(str(req["issue"]))} --body {q(summary)} 2>&1 >/dev/null)'
             f' || {{ printf \'%s\\n\' {q(COMMENT_FAIL_PREFIX)} >&2;'
             f' [ -z "$cerr" ] || printf \'%s\\n\' "$cerr" >&2;'
             f' exit {COMMENT_FAIL_EXIT}; }}'),
            'fi',
        ])
    return '\n'.join(lines)


def _ruling_question(req):
    noun = 'note' if len(req['notes']) == 1 else 'notes'
    suffix = ', public' if req['publicComment'] else ''
    return f'Board feedback: {req["card"]} ({len(req["notes"])} {noun}{suffix})'


def _finish_reply(handler, req, user, host, target, run):
    """Map host subprocess result to HTTP response, cache invalidation, and metadata-only ruling log."""
    if run.returncode == 255 and target is not None:
        return handler.json_reply(502, {'error': f'{host} did not answer'})
    if run.returncode != 0 and run.returncode != COMMENT_FAIL_EXIT:
        stale = _stale_patch_of(run.stderr)
        if stale is not None:
            current_patch, err_line = stale
            return handler.json_reply(409, {'stale': True, 'currentPatch': current_patch, 'error': err_line})
        shot_err = _shot_error_of(run.stderr)
        if run.returncode == 4 or shot_err is not None:
            err_lines = run.stderr.strip().splitlines()
            said = shot_err or (err_lines or [f'{host} rejected screenshot reference (exit {run.returncode})'])[-1]
            return handler.json_reply(400, {'stale': False, 'error': said})
        err_lines = run.stderr.strip().splitlines()
        said = (err_lines or [f'{host} refused it (exit {run.returncode})'])[-1]
        return handler.json_reply(409, {'stale': False, 'error': said})
    _base.drop_history_key(handler.directory)
    _pages.drop_reads()
    answered = {'X-Answered-At': str(math.ceil(time.time()))}
    if run.returncode == COMMENT_FAIL_EXIT:
        raw_lines = [line.strip() for line in run.stderr.splitlines() if line.strip()]
        if COMMENT_FAIL_PREFIX in raw_lines:
            raw_lines = raw_lines[raw_lines.index(COMMENT_FAIL_PREFIX) + 1:]
        said = f'{COMMENT_FAIL_PREFIX}: {"; ".join(raw_lines)}' if raw_lines else COMMENT_FAIL_PREFIX
        try:
            _control.log_ruling(_ruling_question(req), said, user, repo=req['repo'])
        except OSError:
            pass
        return handler.json_reply(502, {'ok': False, 'retried': True, 'commentPosted': False, 'error': said}, answered)
    idem_line = _idempotent_line(req['card'])
    idempotent = any(line == idem_line for line in run.stdout.splitlines())
    comment_posted = bool(req['publicComment'] and not idempotent)
    said = (run.stdout.strip().splitlines() or ['done'])[-1]
    try:
        _control.log_ruling(_ruling_question(req), said, user, repo=req['repo'])
    except OSError:
        return handler.json_reply(500, {'ok': True, 'error': f'{said}; ruling NOT logged'}, answered)
    return handler.json_reply(200, {
        'ok': True,
        'card': req['card'],
        'issue': req['issue'],
        'target': req['target'],
        'patch': req['patch'],
        'publicComment': req['publicComment'],
        'commentPosted': comment_posted,
        'idempotent': idempotent,
        'message': said,
    }, answered)


def handle_post(handler, path):
    """POST /api/cards/<card>/feedback: authenticated private retry feedback route."""
    match = FEEDBACK_PATH.fullmatch(path)
    if match is None:
        return handler.send_error(404)
    if not handler.own_page():
        return handler.send_error(403)
    user = handler.authed()
    if not user:
        return handler.reply(401, 'log in to steer the loop')
    url_card = match.group(1)
    valid_target = _valid_card_target(url_card)
    target_for_role = valid_target if valid_target is not None else url_card
    if (reason := handler._admin_required('retry', [target_for_role], user)):
        return handler.reply(403, reason)
    if valid_target is None:
        return handler.reply(400, 'invalid card id')
    length = handler.headers.get('Content-Length', '')
    if not length.isdigit() or int(length) > MAX_FEEDBACK_BODY:
        return handler.send_error(413)
    raw_body = handler.rfile.read(int(length))
    try:
        req = _parse_feedback(url_card, raw_body)
    except _FeedbackError as err:
        return handler.reply(err.code, str(err))
    if handler.authed() != user:  # a logout, revoke or removal while the body was on its way
        return handler.reply(401, 'log in to steer the loop')
    try:
        host, target, main, records = _control.conveyor_host()
    except ValueError as err:
        return handler.reply(503, str(err))
    record = records.get(req['repo'])
    if record is None:
        return handler.reply(409, f'conveyor/host.json has no record {req["repo"]}; nothing changed')
    script = feedback_script(req, main, record)
    print(f'dashboard: feedback {req["card"]} by {user} from {handler.client_address[0]}', file=sys.stderr, flush=True)
    argv = _ssh.host_argv(target, script)
    try:
        run = _control.run_script(argv, _base.control_timeout('retry'), stdin=req['stdin'])
    except subprocess.TimeoutExpired:
        return handler.json_reply(504, {'error': f'{host} did not finish in time; the change may or may not have been made'})
    except OSError as err:
        return handler.json_reply(500, {'error': f'could not start {argv[0]}: {err}'})
    return _finish_reply(handler, req, user, host, target, run)

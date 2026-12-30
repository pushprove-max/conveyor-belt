# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: Conveyor self-update HTTP routes (/api/update*), run on the Conveyor host over ssh
# (two-machine) or locally (one machine). Handler (dashboard_server_handler.py) inherits Updates.
#   GET  /api/update                   any signed-in user: `self-update status --json` (+ skipped from update-dismissed.json)
#   GET  /api/update/versions[?limit=] any signed-in user: `self-update versions [--limit N] --json`
#   POST /api/update/check             admin, own_page: `self-update check [--channel c] [--force] --json`
#   POST /api/update/apply             admin, own_page: 202 flushed before update (or scope=board-only local sync)
#   POST /api/update/rollback          admin, own_page: 202 flushed before rollback
#   POST /api/update/pin               admin, own_page: 200 sync if target==running, else 202 flushed before switch
#   POST /api/update/unpin             admin, own_page: `self-update unpin`
#   POST /api/update/cancel            admin, own_page: `self-update cancel`
#   POST /api/update/skip              admin, own_page: atomic {"skipped": "vX.Y.Z"|null} in $OUT/update-dismissed.json
#   POST /api/update/policy            admin, own_page: `self-update policy <k>=<v>...`
# Every mutating POST writes a ruling row via log_ruling() with the acting admin user.
import json
import os
import re
import shlex
import subprocess
import sys
import tempfile
import urllib.parse

import dashboard_server_auth as _auth
import dashboard_server_base as _base
import dashboard_server_control as _control
import dashboard_server_ssh as _ssh

MAX_UPDATE_BODY = 4096
UPDATE_READ_LIMIT = 30
UPDATE_CHECK_LIMIT = 90
UPDATE_ACTION_LIMIT = 60
UPDATE_REMOTE_DRAIN_MIN = 120  # matches RESTART_LIMIT in conveyor/lib/machine.sh
UPDATE_REMOTE_STAGE_SEC = 300  # headroom for staging, precheck, apply, and verify
UPDATE_REMOTE_WAIT_LIMIT = UPDATE_REMOTE_DRAIN_MIN * 60 + UPDATE_REMOTE_STAGE_SEC + 60
UPDATE_LOCAL_LIMIT = 180
UPDATE_ADMIN_MSG = 'only an admin manages Conveyor updates'
UPDATE_DISMISSED = 'update-dismissed.json'
UPDATE_SHA = re.compile(r'^[0-9a-f]{40}$')
UPDATE_TAG = re.compile(r'^v[0-9]+\.[0-9]+\.[0-9]+$')
UPDATE_WINDOW = re.compile(r'^([01][0-9]|2[0-3]):[0-5][0-9]-([01][0-9]|2[0-3]):[0-5][0-9]$')
UPDATE_LIMIT = re.compile(r'^[1-9][0-9]?$')
UPDATE_MODES = ('idle', 'now')
UPDATE_SCOPES = ('machine', 'board-only')
UPDATE_POLICY_MODES = ('auto', 'notify', 'off')
UPDATE_CHANNELS = ('releases', 'main')
UPDATE_WHENS = ('idle', 'window')
UPDATE_POLICY_CLI = {
    'mode': 'mode',
    'channel': 'channel',
    'when': 'when',
    'windowUtc': 'window',
    'checkMinutes': 'every',
    'keepVersions': 'keep',
}
UPDATE_POST_ACTIONS = frozenset({'check', 'apply', 'rollback', 'pin', 'unpin', 'cancel', 'skip', 'policy'})


def _printable_ok(val, min_len, max_len):
    return isinstance(val, str) and min_len <= len(val) <= max_len and val.isprintable()


def _validate_target(val, required=False):
    if val is None and not required:
        return None, None
    if not isinstance(val, str) or not UPDATE_SHA.fullmatch(val):
        return None, 'target must be a 40-character lowercase hex commit id'
    return val, None


def _validate_mode_reason(body):
    mode = body.get('mode', 'idle')
    if not isinstance(mode, str) or mode not in UPDATE_MODES:
        return None, None, 'mode must be idle or now'
    reason = body.get('reason', '')
    if not _printable_ok(reason, 0, 240):
        return None, None, 'reason must be a printable string of 0 to 240 characters'
    return mode, reason, None


def _validate_check(body):
    err = _base.check_extra(body, ('channel', 'force'))
    if err:
        return None, err
    chan = body.get('channel')
    if 'channel' in body and (not isinstance(chan, str) or chan not in UPDATE_CHANNELS):
        return None, 'channel must be releases or main'
    force = body.get('force', True)
    if not isinstance(force, bool):
        return None, 'force must be a boolean'
    return {'channel': chan, 'force': force}, None


def _validate_skip(body):
    if set(body) != {'version'}:
        return None, 'skip expects only {"version": "vX.Y.Z" | null}'
    ver = body['version']
    if ver is not None and (not isinstance(ver, str) or not UPDATE_TAG.fullmatch(ver)):
        return None, 'version must match vX.Y.Z or be null'
    return {'version': ver}, None


def _validate_policy_field(key, val):
    checks = {
        'mode': (lambda v: isinstance(v, str) and v in UPDATE_POLICY_MODES, 'mode must be auto, notify, or off'),
        'channel': (lambda v: isinstance(v, str) and v in UPDATE_CHANNELS, 'channel must be releases or main'),
        'when': (lambda v: isinstance(v, str) and v in UPDATE_WHENS, 'when must be idle or window'),
        'windowUtc': (lambda v: isinstance(v, str) and UPDATE_WINDOW.fullmatch(v) is not None, 'windowUtc must be HH:MM-HH:MM (UTC)'),
        'checkMinutes': (lambda v: type(v) is int and 15 <= v <= 1440, 'checkMinutes must be an integer from 15 to 1440'),
        'keepVersions': (lambda v: type(v) is int and 2 <= v <= 10, 'keepVersions must be an integer from 2 to 10'),
    }
    ok, msg = checks[key]
    return None if ok(val) else msg


def _validate_policy(body):
    if not body:
        return None, 'policy requires at least one setting'
    err = _base.check_extra(body, UPDATE_POLICY_CLI, 'policy ')
    if err:
        return None, err
    for k, v in body.items():
        err = _validate_policy_field(k, v)
        if err:
            return None, err
    return dict(body), None


def _validate_apply(body):
    err = _base.check_extra(body, ('target', 'mode', 'reason', 'scope'))
    if err:
        return None, err
    scope = body.get('scope', 'machine')
    if not isinstance(scope, str) or scope not in UPDATE_SCOPES:
        return None, 'scope must be machine or board-only'
    sha, err = _validate_target(body.get('target'), required=(scope == 'board-only' or 'target' in body))
    if err:
        return None, err
    mode, reason, err = _validate_mode_reason(body)
    if err:
        return None, err
    return {'scope': scope, 'target': sha, 'mode': mode, 'reason': reason}, None


def _validate_rollback(body):
    err = _base.check_extra(body, ('target', 'mode', 'reason'))
    if err:
        return None, err
    sha, err = _validate_target(body.get('target'), required=('target' in body))
    if err:
        return None, err
    mode, reason, err = _validate_mode_reason(body)
    if err:
        return None, err
    return {'target': sha, 'mode': mode, 'reason': reason}, None


def _validate_pin(body):
    err = _base.check_extra(body, ('target', 'version', 'mode', 'reason'))
    if err:
        return None, err
    sha, err = _validate_target(body.get('target'), required=True)
    if err:
        return None, err
    ver = body.get('version')
    if 'version' in body and not _printable_ok(ver, 1, 128):
        return None, 'version must be a printable string of 1 to 128 characters'
    mode, reason, err = _validate_mode_reason(body)
    if err:
        return None, err
    return {'target': sha, 'version': ver, 'mode': mode, 'reason': reason}, None


_VALIDATORS = {
    'unpin': lambda b: ({}, None) if not b else (None, 'unpin accepts no body fields'),
    'cancel': lambda b: ({}, None) if not b else (None, 'cancel accepts no body fields'),
    'check': _validate_check,
    'skip': _validate_skip,
    'policy': _validate_policy,
    'apply': _validate_apply,
    'rollback': _validate_rollback,
    'pin': _validate_pin,
}


def validate_update_body(action, body):
    """Validate and normalize a POST /api/update/<action> JSON object.
    Returns (normalized_dict, None) or (None, error_message)."""
    fn = _VALIDATORS.get(action)
    if fn is None:
        return None, f'unknown update action: {action}'
    return fn(body)


def _local_conveyor_root():
    """Root directory of the Board's own Conveyor install/checkout."""
    return os.path.dirname(os.path.dirname(_base.HERE))


def _conv_cmd(main, engine, subargs, remote=False):
    """Build a shell command running conveyor.sh <subargs> with portable_path on remote SSH hosts."""
    q = shlex.quote
    prefix = _base.portable_path(engine) if remote else ''
    return f'{prefix}CONVEYOR_MAIN={q(main)} bash {q(engine + "/conveyor/conveyor.sh")} ' + ' '.join(q(a) for a in subargs)


def _remote_wait_and_check_script(main, expected_sha):
    """Wait for the remote self-update worker to finish, then verify servicecheck() for the resolved commit."""
    q = shlex.quote
    sha_arg = q(expected_sha or '')
    return (
        'set -uo pipefail; '
        f'{_base.portable_path(main)}'
        'mach=${XDG_CONFIG_HOME:-$HOME/.config}/conveyor/machine; '
        'st_file=$mach/self-update.json; '
        'lk_file=$mach/self-update.lock; '
        'sha=' + sha_arg + '; '
        'stale=0; '
        'poll=1; '
        f'lim=${{CONVEYOR_RESTART_LIMIT:-{UPDATE_REMOTE_DRAIN_MIN}}}; '
        f'[[ $lim =~ ^[1-9][0-9]*$ ]] || lim={UPDATE_REMOTE_DRAIN_MIN}; '
        f'end=$((SECONDS + lim * 60 + {UPDATE_REMOTE_STAGE_SEC})); '
        'while :; do '
        '  if [ -f "$st_file" ] && [ ! -L "$st_file" ]; then '
        '    cur_st=$(jq -r \'.state // ""\' "$st_file" 2>/dev/null || :); '
        '    cur_sha=$(jq -r \'.target.commit // ""\' "$st_file" 2>/dev/null || :); '
        '    cur_err=$(jq -r \'.error // ""\' "$st_file" 2>/dev/null || :); '
        '    if [ -z "$sha" ] && [[ $cur_sha =~ ^[0-9a-f]{40}$ ]]; then sha=$cur_sha; fi; '
        '    case $cur_st in '
        '      staging|precheck|draining|applying|verifying) '
        '        if [ "$cur_st" = draining ]; then poll=15; else poll=1; fi; '
        '        if [ -f "$lk_file" ] && ( flock -n 9 ) 9<"$lk_file" 2>/dev/null; then '
        '          stale=$((stale + 1)); '
        '          if [ "$stale" -ge 3 ]; then '
        '            echo "conveyor: remote self-update stopped in $cur_st${cur_err:+: $cur_err}" >&2; exit 1; '
        '          fi; '
        '        else stale=0; fi ;; '
        '      done) break ;; '
        '      failed|blocked) '
        '        echo "conveyor: remote self-update $cur_st${cur_err:+: $cur_err}" >&2; exit 1 ;; '
        '      idle) '
        '        if [ -n "$cur_err" ]; then echo "conveyor: remote self-update ended: $cur_err" >&2; exit 1; fi; '
        '        break ;; '
        '    esac; '
        '  fi; '
        '  [ "$SECONDS" -lt "$end" ] || { echo "conveyor: remote self-update did not finish in time" >&2; exit 1; }; '
        '  sleep "$poll"; '
        'done; '
        '[[ $sha =~ ^[0-9a-f]{40}$ ]] || { echo "conveyor: remote self-update produced no valid 40-hex target commit" >&2; exit 1; }; '
        f'CONVEYOR_MAIN={q(main)} MACH="$mach" HERE={q(main + "/conveyor")} bash -c '
        '\'. "$1/lib/portable.sh" && . "$1/lib/install.sh" && servicecheck "$2"\' '
        f'_ {q(main + "/conveyor")} "$sha" || exit $?; '
        'printf "REMOTE_TARGET=%s\\n" "$sha"'
    )


def _local_board_script(local_main, local_root, sha):
    """Install <sha> locally, record engine commit when following, refresh ~/.local/bin/conveyor, and run `conveyor.sh board`
    (which updates the Board service and runs termservice_ensure for conveyor-term). Launcher refresh runs before
    `conveyor.sh board` because `board` restarts this server's service."""
    q = shlex.quote
    conv_dir = local_root + '/conveyor'
    conv = conv_dir + '/conveyor.sh'
    return (
        'set -uo pipefail; '
        f'{_base.portable_path(local_root)}'
        'export VERSIONS="${XDG_DATA_HOME:-$HOME/.local/share}/conveyor/versions"; '
        'export MACH="${XDG_CONFIG_HOME:-$HOME/.config}/conveyor/machine"; '
        f'CONVEYOR_MAIN={q(local_main)} bash {q(conv)} install {q(sha)} || exit $?; '
        'bash -c \'set -uo pipefail; dir=$1 main=$2 sha=$3; '
        '. "$dir/lib/portable.sh" && . "$dir/lib/selfupdate.sh" && . "$dir/lib/selfupdateapply.sh" || exit 1; '
        '_su_launcher_ok "$sha" || exit 1; '
        'if [ -f "$main/.conveyor/project.json" ] && [ -f "$dir/lib/pack.sh" ]; then '
        '  follow=$("$dir/lib/pack.sh" get plugin.follow "$main/.conveyor/project.json" 2>/dev/null || :); '
        '  if [ -n "$follow" ]; then enginerecord "$main/.git/conveyor-engine.json" "$sha" "" || exit 1; fi; '
        'fi; '
        '_su_refresh_launcher "$sha" || exit 1\' '
        f'_ {q(conv_dir)} {q(local_main)} {q(sha)} || exit $?; '
        f'CONVEYOR_MAIN={q(local_main)} bash {q(conv)} board || exit $?'
    )


def _read_dismissed(directory):
    """Strict allowlist reader matching dashboard_service.sh read_update_dismissed(); returns None when absent
    or null, raises OSError/ValueError/TypeError on symlinks, non-regular files, or invalid content."""
    path = os.path.join(directory, UPDATE_DISMISSED)
    if os.path.islink(path):
        raise ValueError(f'{UPDATE_DISMISSED} must not be a symlink')
    if not os.path.exists(path):
        return None
    if not os.path.isfile(path):
        raise ValueError(f'{UPDATE_DISMISSED} must be a regular file')
    fd = os.open(path, os.O_RDONLY | getattr(os, 'O_NOFOLLOW', 0))
    with os.fdopen(fd, encoding='utf-8') as f:
        obj = json.loads(f.read())
    if not isinstance(obj, dict):
        raise TypeError('expected JSON object')
    if list(obj.keys()) != ['skipped']:
        raise ValueError('expected only key skipped')
    sk = obj['skipped']
    if sk is None:
        return None
    if isinstance(sk, str) and UPDATE_TAG.fullmatch(sk):
        return sk
    raise ValueError('skipped must match vX.Y.Z or be null')


def _write_dismissed(directory, version):
    """Atomically write {"skipped": version|null} to $OUT/update-dismissed.json, refusing symlinks."""
    path = os.path.join(directory, UPDATE_DISMISSED)
    if os.path.islink(path):
        raise PermissionError(f'{UPDATE_DISMISSED} must not be a symlink')
    fd, tmp = tempfile.mkstemp(dir=directory, prefix='.update-dismissed.json.')
    try:
        with os.fdopen(fd, 'w', encoding='utf-8') as f:
            json.dump({'skipped': version}, f, separators=(',', ':'))
            f.write('\n')
        os.chmod(tmp, 0o644)
        os.replace(tmp, path)
    except OSError:
        try:
            os.remove(tmp)
        except OSError:
            pass
        raise


def _cli_args_check(data, _user):
    return (['self-update', 'check']
            + (['--channel', data['channel']] if data['channel'] is not None else [])
            + (['--force'] if data['force'] else [])
            + ['--json'])


def _cli_args_apply(data, _user):
    # `self-update apply` has no --reason flag; the caller records data['reason'] in the ruling row.
    return (['self-update', 'apply']
            + (['--target', data['target']] if data['target'] is not None else [])
            + (['--now'] if data['mode'] == 'now' else []))


def _cli_args_rollback(data, _user):
    return (['self-update', 'rollback']
            + ([data['target']] if data['target'] is not None else [])
            + (['--now'] if data['mode'] == 'now' else [])
            + (['--reason', data['reason']] if data['reason'] else []))


def _cli_args_pin(data, user):
    return (['self-update', 'pin', data['target']]
            + (['--version', data['version']] if data['version'] is not None else [])
            + ['--by', user]
            + (['--reason', data['reason']] if data['reason'] else [])
            + (['--now'] if data['mode'] == 'now' else []))


def _cli_args_policy(data, _user):
    return ['self-update', 'policy'] + [f'{UPDATE_POLICY_CLI[k]}={data[k]}' for k in UPDATE_POLICY_CLI if k in data]


_CLI_BUILDERS = {
    'check': _cli_args_check,
    'apply': _cli_args_apply,
    'rollback': _cli_args_rollback,
    'pin': _cli_args_pin,
    'unpin': lambda _d, _u: ['self-update', 'unpin'],
    'cancel': lambda _d, _u: ['self-update', 'cancel'],
    'policy': _cli_args_policy,
}


def _update_cli_args(action, data, user):
    """Build `self-update <subcommand> ...` arguments from validated payload."""
    fn = _CLI_BUILDERS.get(action)
    if fn is None:
        raise ValueError(f'unsupported update action: {action}')
    return fn(data, user)


def _last_err_line(stderr, fallback):
    lines = (stderr or '').strip().splitlines()
    return lines[-1] if lines else fallback


def _parse_remote_target(stdout):
    for line in reversed((stdout or '').splitlines()):
        if line.startswith('REMOTE_TARGET='):
            sha = line.split('=', 1)[1].strip()
            if UPDATE_SHA.fullmatch(sha):
                return sha
    return None


class Updates:
    """Mixin adding /api/update and /api/update/* routes to Handler."""

    def _update_host(self):
        """Return (host, target, engine, run_main) or None after sending 503."""
        try:
            host, target, engine, _records = _control.conveyor_host()
            run_main = engine if target is not None else _control.board_main()
        except ValueError as e:
            self.reply(503, str(e))
            return None
        return host, target, engine, run_main

    def _update_run(self, host, target, script, timeout):
        """Run a shell script locally or over SSH; return (None, CompletedProcess) or ((code, msg), None)."""
        argv = _ssh.host_argv(target, script)
        try:
            run = _control.run_script(argv, timeout)
        except subprocess.TimeoutExpired:
            return (504, f'{host} did not finish in {timeout} s'), None
        except OSError as e:
            return (500, f'could not start {argv[0]}: {e}'), None
        if run.returncode == 255 and target is not None:
            return (502, f'{host} did not answer'), None
        return None, run

    def _update_read_json(self, host, target, engine, run_main, subargs, timeout):
        """Run a JSON-emitting self-update command; return (parsed_dict, None) or (None, (code, msg))."""
        script = _conv_cmd(run_main, engine, subargs, remote=target is not None)
        err, run = self._update_run(host, target, script, timeout)
        if err:
            return None, err
        if run.returncode != 0:
            code = 400 if run.returncode == 2 else 502
            try:
                err_obj = json.loads(run.stdout)
                msg = err_obj.get('error') if isinstance(err_obj, dict) and isinstance(err_obj.get('error'), str) and err_obj['error'] else None
            except ValueError:
                msg = None
            return None, (code, msg or _last_err_line(run.stderr, f'{host} refused it (exit {run.returncode})'))
        try:
            obj = json.loads(run.stdout)
        except ValueError:
            return None, (502, f'{host} gave invalid JSON')
        if not isinstance(obj, dict):
            return None, (502, f'{host} gave an unexpected JSON shape')
        return obj, None

    def _versions_subargs(self):
        q = urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query, keep_blank_values=True)
        if set(q) - {'limit'}:
            return None, 'only limit is supported on /api/update/versions'
        if 'limit' not in q:
            return ['self-update', 'versions', '--json'], None
        vals = q['limit']
        if len(vals) != 1 or not UPDATE_LIMIT.fullmatch(vals[0]) or not 1 <= int(vals[0]) <= 50:
            return None, 'limit must be an integer from 1 to 50'
        return ['self-update', 'versions', '--limit', vals[0], '--json'], None

    def update_get(self, path):
        """GET /api/update and GET /api/update/versions: read-only for any signed-in user."""
        if not self.authed():
            return self.reply(401, 'log in to see Conveyor updates')
        if path == '/api/update':
            subargs = ['self-update', 'status', '--json']
        elif path == '/api/update/versions':
            subargs, qerr = self._versions_subargs()
            if qerr:
                return self.reply(400, qerr)
        else:
            return self.send_error(404)
        info = self._update_host()
        if info is None:
            return None
        obj, err = self._update_read_json(*info, subargs, UPDATE_READ_LIMIT)
        if err:
            return self.reply(*err)
        if path == '/api/update':
            try:
                obj['skipped'] = _read_dismissed(self.directory)
            except (OSError, ValueError, TypeError) as e:
                return self.reply(500, f'could not read {UPDATE_DISMISSED}: {e}')
        return self.json_reply(200, obj, {'Cache-Control': 'no-store'})

    def _run_local_renewal(self, local_main, sha):
        """Install <sha> locally, refresh ~/.local/bin/conveyor, and run `conveyor.sh board`. Logs errors to stderr."""
        script = _local_board_script(local_main, _local_conveyor_root(), sha)
        err, run = self._update_run('this device', None, script, UPDATE_LOCAL_LIMIT)
        if err:
            print(f'dashboard: local Board renewal FAILED: {err[1]}', file=sys.stderr, flush=True)
            return False
        if run.returncode != 0:
            why = _last_err_line(run.stderr, f'exit {run.returncode}')
            print(f'dashboard: local Board renewal FAILED (exit {run.returncode}): {why}', file=sys.stderr, flush=True)
            return False
        return True

    def _run_async_switch(self, action, data, user, host, target, engine, run_main):
        """Execute apply, rollback, or switching pin after HTTP 202 has been flushed (matching restart_collector())."""
        if action == 'apply' and data['scope'] == 'board-only':
            try:
                local_main = _control.board_main()
            except ValueError as e:
                print(f'dashboard: board-only renewal FAILED: {e}', file=sys.stderr, flush=True)
                return
            self._run_local_renewal(local_main, data['target'])
            return

        subargs = _update_cli_args(action, data, user)
        remote = target is not None
        script = _conv_cmd(run_main, engine, subargs, remote=remote)
        err, run = self._update_run(host, target, script, UPDATE_ACTION_LIMIT)
        if err:
            print(f'dashboard: update {action} FAILED on {host}: {err[1]}', file=sys.stderr, flush=True)
            return
        if run.returncode != 0:
            why = _last_err_line(run.stderr, f'exit {run.returncode}')
            print(f'dashboard: update {action} FAILED on {host} (exit {run.returncode}): {why}', file=sys.stderr, flush=True)
            return
        if not remote:
            return
        if action == 'apply' and data['target'] is None and any(
                line.startswith('conveyor: engine is up to date') for line in (run.stdout or '').splitlines()):
            return

        # Two-machine SSH order: verify remote servicecheck() before installing and renewing the local Board.
        wait_script = _remote_wait_and_check_script(run_main, data['target'])
        err, check_run = self._update_run(host, target, wait_script, UPDATE_REMOTE_WAIT_LIMIT)
        if err:
            print(f'dashboard: remote servicecheck FAILED on {host}; local Board NOT updated: {err[1]}', file=sys.stderr, flush=True)
            return
        if check_run.returncode != 0:
            why = _last_err_line(check_run.stderr, f'exit {check_run.returncode}')
            print(f'dashboard: remote servicecheck FAILED on {host} (exit {check_run.returncode}); local Board NOT updated: {why}', file=sys.stderr, flush=True)
            return
        resolved = data['target'] or _parse_remote_target(check_run.stdout)
        if not resolved:
            print(f'dashboard: remote servicecheck on {host} returned no valid commit; local Board NOT updated', file=sys.stderr, flush=True)
            return
        try:
            local_main = _control.board_main()
        except ValueError as e:
            print(f'dashboard: remote servicecheck passed on {host} but local board_main() failed: {e}', file=sys.stderr, flush=True)
            return
        self._run_local_renewal(local_main, resolved)

    def _log_update_ruling(self, question, answer, user):
        try:
            return _control.log_ruling(question, answer, user), None
        except OSError:
            return None, (500, f'{answer}; ruling NOT logged')

    def _finish_sync_json(self, action, obj, said, user, log_msg):
        _, rerr = self._log_update_ruling(f'Board update {action}', said, user)
        if rerr:
            return self.reply(*rerr)
        print(f'dashboard: update {log_msg} by {user} from {self.client_address[0]}', file=sys.stderr, flush=True)
        return self.json_reply(200, obj, {'Cache-Control': 'no-store'})

    def _post_skip(self, data, user):
        ver = data['version']
        try:
            _write_dismissed(self.directory, ver)
        except PermissionError as e:
            return self.reply(409, str(e))
        except OSError as e:
            return self.reply(500, f'could not write {UPDATE_DISMISSED}: {e.strerror}')
        said = ver if ver is not None else 'cleared'
        return self._finish_sync_json('skip', {'skipped': ver}, said, user, f'skip {said}')

    def _post_cancel(self, info, user):
        host, target, engine, run_main = info
        script = _conv_cmd(run_main, engine, ['self-update', 'cancel'], remote=target is not None)
        e, run = self._update_run(host, target, script, UPDATE_ACTION_LIMIT)
        if e:
            return self.reply(*e)
        if run.returncode != 0:
            return self.reply(409, _last_err_line(run.stderr, f'{host} refused cancel (exit {run.returncode})'))
        said = _last_err_line(run.stdout, 'canceled')
        return self._finish_sync_json('cancel', {'status': 'cancelled', 'message': said}, said, user, 'cancel')

    def _post_sync_action(self, action, data, info, user):
        subargs = _update_cli_args(action, data, user)
        limit = UPDATE_CHECK_LIMIT if action == 'check' else UPDATE_ACTION_LIMIT
        obj, e = self._update_read_json(*info, subargs, limit)
        if e:
            return self.reply(*e)
        if action == 'check':
            latest = obj.get('latest') if isinstance(obj.get('latest'), dict) else {}
            said = str(latest.get('version') or obj.get('channel') or 'checked')
        elif action == 'policy':
            said = ' '.join(subargs[2:])
        else:
            said = 'unpinned'
        return self._finish_sync_json(action, obj, said, user, action)

    def _post_switch(self, action, data, info, user):
        host, target, engine, run_main = info
        # pin: pinning at the already-running commit returns 200 synchronously.
        if action == 'pin':
            st, st_err = self._update_read_json(*info, ['self-update', 'status', '--json'], UPDATE_READ_LIMIT)
            if st_err:
                return self.reply(*st_err)
            running_info = st.get('running') if isinstance(st.get('running'), dict) else {}
            running = running_info.get('machineCommit') or running_info.get('commit') or ''
            if running_info.get('machineState') != 'checkout' and running and data['target'] == running:
                obj, e = self._update_read_json(*info, _update_cli_args('pin', data, user), UPDATE_ACTION_LIMIT)
                if e:
                    return self.reply(*e)
                said = f"{data['target']} (running)" + (f": {data['reason']}" if data['reason'] else '')
                return self._finish_sync_json('pin', obj, said, user, f"pin {data['target']} (sync)")

        label = data['target'] or 'latest'
        scope = data.get('scope', 'machine')
        answer = f"{label} ({scope}, {data['mode']})" if action == 'apply' else f"{label} ({data['mode']})"
        if data['reason']:
            answer = f"{answer}: {data['reason']}"
        _, rerr = self._log_update_ruling(f'Board update {action}', answer, user)
        if rerr:
            return self.reply(*rerr)
        print(f'dashboard: update {action} {answer} by {user} from {self.client_address[0]}', file=sys.stderr, flush=True)
        payload = {'status': 'started', 'action': action, 'target': data['target'], 'mode': data['mode']}
        if action == 'apply':
            payload['scope'] = scope
        self.json_reply(202, payload, {'Cache-Control': 'no-store'})
        self.wfile.flush()
        self._run_async_switch(action, data, user, host, target, engine, run_main)

    def _authorize_update_post(self, action=None, *, max_body=MAX_UPDATE_BODY,
                               login_msg='log in to manage Conveyor updates',
                               admin_msg=UPDATE_ADMIN_MSG, validator=None):
        """Enforce own_page(), authed(), is_admin(), body size/schema validation, and post-read auth re-check.
        Returns (user, validated_data) or None after sending the error reply."""
        if not self.own_page():
            self.send_error(403)
            return None
        user = self.authed()
        if not user:
            self.reply(401, login_msg)
            return None
        if not _auth.is_admin(user):
            self.reply(403, admin_msg)
            return None
        body = self.json_body(max_body)
        if body is None:
            return None
        data, err = validator(body) if validator is not None else validate_update_body(action, body)
        if err:
            self.reply(400, err)
            return None
        if self.authed() != user:
            self.reply(401, login_msg)
            return None
        if not _auth.is_admin(user):
            self.reply(403, admin_msg)
            return None
        return user, data

    def update_post(self, path):
        """POST /api/update/{check,apply,rollback,pin,unpin,cancel,skip,policy}: admin-only, own_page(), <=4096 bytes."""
        action = path.removeprefix('/api/update/')
        if action not in UPDATE_POST_ACTIONS:
            return self.send_error(404)
        authed = self._authorize_update_post(action)
        if authed is None:
            return None
        user, data = authed
        if action == 'skip':
            return self._post_skip(data, user)
        info = self._update_host()
        if info is None:
            return None
        if action == 'cancel':
            return self._post_cancel(info, user)
        if action in ('check', 'policy', 'unpin'):
            return self._post_sync_action(action, data, info, user)
        return self._post_switch(action, data, info, user)

# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: isolated build-host SSH launcher (POST /api/terms {kind:
# 'shell-host', repo}) and remote conveyor-term tmux session discovery, history, kill, and attach argv.
# Only terminal polls share a master. Neither they nor the collector can disconnect an active attach.
import json
import re
import secrets
import shlex
import subprocess
import sys
import threading
import time

import dashboard_server_auth as _auth
import dashboard_server_base as _base
import dashboard_server_control as _control
import dashboard_server_ssh as _ssh
import dashboard_server_term as _term
import dashboard_server_term_create as _term_create
import dashboard_server_term_grants as _term_grants
import dashboard_server_term_state as _state

TERM_HOST_SESSION_PREFIX = 'host-'
TERM_SSH_TARGET_RE = re.compile(r'^[A-Za-z0-9][A-Za-z0-9._@-]*$')
TERM_REMOTE_SOCK_RE = re.compile(r'^/[A-Za-z0-9/._-]+$')
TERM_SSH_TIMEOUT = 10
TERM_HISTORY_MAX_BYTES = 4 * 1024 * 1024
TERM_HOST_PROBE_BACKOFF_BASE = 5.0
TERM_HOST_PROBE_BACKOFF_MAX = 60.0
# Subset of _TERM_TMUX_ABSENT that specifically indicates the remote socket itself is gone/unreachable.
_TERM_HOST_SOCK_ABSENT = (
    'tmux socket absent',
    'socket directory is missing',
    'no server running',
    'error connecting to',
)
_TERM_HOST_TMUX_MISSING = (
    'command not found',
)
# Serializes remote session creation and kill against the build host's conveyor-term tmux server.
TERM_HOST_SESSIONS_LOCK = threading.Lock()
_TERM_HOST_PROBE_LOCK = threading.Lock()
_TERM_HOST_SOCK_CACHE = {}       # target -> validated remote_sock
_TERM_HOST_PROBE_ONLY = object()  # marker: back off pane_dead probe only (host/list still reachable)
_TERM_HOST_PROBE_BACKOFF = {}    # target -> (fail_count, retry_after_monotonic, Refused | None | _TERM_HOST_PROBE_ONLY)
_TERM_HOST_CLOCK_AHEAD = {}      # target -> (least, most) seconds its clock is ahead of this host's, None if not known
# Interactive user-facing attachCommand keeps ControlMaster=no and ControlPath=none (so ssh_mux_clear() and
# polling never touch it) while omitting BatchMode=yes (allow prompts/2FA) and EscapeChar=none (allow ~.).
_TERM_SSH_COMMON_OPTS = (
    '-o', 'ConnectTimeout=5',
    '-o', 'ServerAliveInterval=15',
    '-o', 'ServerAliveCountMax=3',
    '-o', 'StrictHostKeyChecking=accept-new',
)
TERM_SSH_ATTACH_OPTS = (
    *_TERM_SSH_COMMON_OPTS,
    '-o', 'ControlMaster=no',
    '-o', 'ControlPath=none',
)
TERM_SSH_ISOLATED_OPTS = (
    '-o', 'BatchMode=yes',
    *TERM_SSH_ATTACH_OPTS,
    '-o', 'EscapeChar=none',
)

# Read-only POSIX snippet mirroring term_tmux_bin() in dashboard_term_service.sh for non-interactive remote SSH
# (checks CONVEYOR_TERM_TMUX_BIN, PATH, /opt/homebrew/bin/tmux, then /usr/local/bin/tmux).
_TERM_REMOTE_TMUX_RESOLVE = (
    't=${CONVEYOR_TERM_TMUX_BIN:-}; '
    'if [ -z "$t" ]; then '
    't=$(command -v tmux 2>/dev/null) || t=""; '
    'if [ -z "$t" ]; then '
    'for c in /opt/homebrew/bin/tmux /usr/local/bin/tmux; do '
    'if [ -f "$c" ] && [ -x "$c" ]; then t=$c; break; fi; '
    'done; '
    'fi; '
    'fi; '
    '[ -n "$t" ] || { echo "conveyor-term: tmux not found on PATH" >&2; exit 127; }; '
    'case "$t" in /*) ;; *) echo "conveyor-term: refusing unsafe path: $t" >&2; exit 1 ;; esac; '
    'case "$t" in */..|*/../*) echo "conveyor-term: refusing unsafe path: $t" >&2; exit 1 ;; esac; '
    '[ -f "$t" ] && [ -x "$t" ] || { echo "conveyor-term: tmux binary is not executable: $t" >&2; exit 1; }'
)

# Read-only POSIX script run over non-interactive SSH to locate and verify the remote conveyor-term socket
# using the same precedence (CONVEYOR_TERM_SOCKET > CONVEYOR_TERM_SOCKET_DIR > Darwin > XDG_RUNTIME_DIR >
# RUNTIME_DIRECTORY > /run/user/<uid>), macOS 103-byte sun_path fallback, path safety, ownership, non-symlink, and
# 0700 rules as dashboard_term_service.sh.
_TERM_REMOTE_SOCK_PROBE_SCRIPT = (
    'if [ -n "${CONVEYOR_TERM_SOCKET:-}" ]; then s=$CONVEYOR_TERM_SOCKET; '
    'elif [ -n "${CONVEYOR_TERM_SOCKET_DIR:-}" ]; then '
    'd=$CONVEYOR_TERM_SOCKET_DIR; while [ "$d" != "${d%/}" ]; do d=${d%/}; done; s=$d/tmux.sock; '
    'elif [ "$(uname -s)" = Darwin ]; then '
    'h=${HOME:-}; while [ "$h" != "${h%/}" ]; do h=${h%/}; done; '
    's=$h/Library/Caches/conveyor-term/tmux.sock; '
    'n=$(( $(LC_ALL=C printf "%s" "$s" | wc -c) )); '
    'if [ "$n" -gt 103 ]; then s=/tmp/ct-$(id -u)/tmux.sock; fi; '
    'elif [ -n "${XDG_RUNTIME_DIR:-}" ]; then '
    'd=$XDG_RUNTIME_DIR; while [ "$d" != "${d%/}" ]; do d=${d%/}; done; s=$d/conveyor-term/tmux.sock; '
    'elif [ -n "${RUNTIME_DIRECTORY:-}" ]; then '
    'd=${RUNTIME_DIRECTORY%%:*}; while [ "$d" != "${d%/}" ]; do d=${d%/}; done; s=$d/tmux.sock; '
    'else s=/run/user/$(id -u)/conveyor-term/tmux.sock; fi; '
    'case "$s" in /*) ;; *) echo "conveyor-term: refusing unsafe path: $s" >&2; exit 1 ;; esac; '
    'case "$s" in */..|*/../*) echo "conveyor-term: refusing unsafe path: $s" >&2; exit 1 ;; esac; '
    'd=${s%/*}; '
    '[ -n "$d" ] && [ ! -L "$d" ] && [ -d "$d" ] || { echo "conveyor-term: socket directory is missing: $d" >&2; exit 1; }; '
    '[ -O "$d" ] || { echo "conveyor-term: socket directory not owned by current user: $d" >&2; exit 1; }; '
    'm=$(LC_ALL=C stat -c "%a" "$d" 2>/dev/null || LC_ALL=C stat -f "%OMp%OLp" "$d" 2>/dev/null) '
    '|| { echo "conveyor-term: cannot stat socket directory: $d" >&2; exit 1; }; '
    'case "$m" in 700|0700) ;; *) echo "conveyor-term: socket directory mode is $m (want 0700): $d" >&2; exit 1 ;; esac; '
    '[ ! -L "$s" ] && [ -S "$s" ] && [ -O "$s" ] || { echo "conveyor-term: tmux socket absent: $s" >&2; exit 1; }; '
    'printf "%s\\n" "$s"'
)


def term_is_remote_session_id(session_id):
    """Whether a Board terminal session id refers to a session on the remote build host."""
    return isinstance(session_id, str) and session_id.startswith(TERM_HOST_SESSION_PREFIX)


def term_strip_remote_session_id(session_id):
    """Strip TERM_HOST_SESSION_PREFIX from a remote session id and validate the remote tmux session name."""
    if not term_is_remote_session_id(session_id):
        return None
    raw = session_id[len(TERM_HOST_SESSION_PREFIX):]
    if not raw or not _term.TERM_SESSION_ID.fullmatch(raw):
        return None
    return raw


def _term_valid_ssh_target(target):
    return isinstance(target, str) and bool(TERM_SSH_TARGET_RE.fullmatch(target))


def _term_valid_remote_sock(sock):
    return (
        isinstance(sock, str)
        and bool(TERM_REMOTE_SOCK_RE.fullmatch(sock))
        and not sock.endswith('/')
        and '..' not in sock.split('/')
    )


def _term_ssh_build_argv(target, remote_cmd, *, tty=False, opts=TERM_SSH_ISOLATED_OPTS):
    if not _term_valid_ssh_target(target):
        raise ValueError(f'invalid ssh target: {target!r}')
    if not isinstance(remote_cmd, str) or not remote_cmd or '\x00' in remote_cmd:
        raise ValueError('invalid remote ssh command')
    argv = ['ssh']
    if tty:
        argv.append('-tt')
    argv.extend(opts)
    argv.extend(['--', target, remote_cmd])
    return argv


def term_ssh_argv(target, remote_cmd, *, tty=False, poll=False):
    """Keep attaches and one-off commands off the terminal poll master."""
    opts = TERM_SSH_ISOLATED_OPTS
    if poll and not tty:
        sockd = _ssh.ssh_mux_dir(terminal_poll=True)
        if sockd is None:
            print('dashboard: no safe SSH socket directory for terminal polls, using isolated SSH', file=sys.stderr)
        else:
            opts = ('-o', 'BatchMode=yes', *_TERM_SSH_COMMON_OPTS, *_ssh.ssh_mux_options(sockd), '-o', 'EscapeChar=none')
    return _term_ssh_build_argv(target, remote_cmd, tty=tty, opts=opts)


def term_ssh_tmux_argv(target, remote_sock, tmux_args, *, tty=False, poll=False):
    """Build an ssh argv invoking tmux (`-N -S <remote_sock> <tmux_args...>`) on target."""
    if not _term_valid_remote_sock(remote_sock):
        raise ValueError(f'invalid remote conveyor-term socket path: {remote_sock!r}')
    cmd = ['-N', '-S', remote_sock, *tmux_args]
    return term_ssh_argv(target, f'{_TERM_REMOTE_TMUX_RESOLVE} && exec "$t" {shlex.join(cmd)}', tty=tty, poll=poll)


def _term_new_session_args(sid, cwd, kind, repo, owner, label, command=None, extra_options=(), browser_url=None):
    """Shared tmux new-session + @conveyor_* option argv builder for local and remote sessions."""
    args = ['new-session', '-d', '-P', '-F', '#{session_created}']
    if browser_url:
        # Keep -e flags before -s/-c so tmux callers and wrappers still see <command> right after -c <cwd>.
        args.extend([
            '-e', f'CB_BROWSER_URL={browser_url}',
            '-e', f'PLAYWRIGHT_MCP_CDP_ENDPOINT={browser_url}',
        ])
    args.extend(['-s', sid, '-c', cwd])
    if command is not None:
        args.append(command)
    args.extend([
        ';', 'set-option', '-t', f'={sid}:', '@conveyor_kind', kind,
        ';', 'set-option', '-t', f'={sid}:', '@conveyor_repo', repo,
        ';', 'set-option', '-t', f'={sid}:', '@conveyor_owner', owner,
        ';', 'set-option', '-t', f'={sid}:', '@conveyor_label', label,
    ])
    if browser_url:
        args.extend([';', 'set-option', '-t', f'={sid}:', '@conveyor_browser', browser_url])
    for opt_name, opt_val in extra_options:
        args.extend([';', 'set-option', '-t', f'={sid}:', opt_name, opt_val])
    return args


def _term_history_tmux_args(tmux_sid, line_count):
    """Build one tmux command sequence checking session existence, printing metadata, and capturing with -J."""
    target = f'={tmux_sid}:'
    dead_cap = shlex.join(['capture-pane', '-p', '-J', '-S', f'-{line_count}', '-t', target])
    live_cap = shlex.join(['capture-pane', '-p', '-J', '-S', f'-{line_count}', '-E', '-1', '-t', target])
    live_if = shlex.join(['if-shell', '-F', '-t', target, '#{!=:#{history_size},0}', live_cap])
    return [
        'has-session', '-t', f'={tmux_sid}', ';',
        'display-message', '-p', '-t', target, '#{history_size}\t#{alternate_on}\t#{pane_dead}', ';',
        'if-shell', '-F', '-t', target, '#{pane_dead}', dead_cap, live_if,
    ]


def _term_json_str_tail(text, max_json_bytes, dumps):
    """Return the longest suffix of text whose JSON-encoded representation (including quotes) fits max_json_bytes."""
    if max_json_bytes < 2:
        return ''
    if len(dumps(text)) <= max_json_bytes:
        return text
    lo, hi = 0, len(text)
    while lo < hi:
        mid = (lo + hi) // 2
        if len(dumps(text[mid:])) <= max_json_bytes:
            hi = mid
        else:
            lo = mid + 1
    return text[lo:]


def _term_cap_history_lines(lines, history_size, alternate_on, max_bytes=TERM_HISTORY_MAX_BYTES):
    """Drop oldest history lines so the serialized JSON response fits within max_bytes.
    Returns (kept_lines, truncated)."""
    if not lines:
        return lines, False
    dumps = json.dumps
    overhead = len(dumps(
        {'lines': [], 'historySize': history_size, 'alternateOn': alternate_on, 'truncated': True},
        separators=(',', ':'),
    ))
    budget = max(0, max_bytes - overhead)
    total = 0
    kept_rev = []
    truncated = False
    for idx in range(len(lines) - 1, -1, -1):
        line = lines[idx]
        cost = len(dumps(line)) + (1 if kept_rev else 0)
        if total + cost > budget:
            truncated = True
            if not kept_rev:
                kept_rev.append(_term_json_str_tail(line, budget, dumps))
            break
        kept_rev.append(line)
        total += cost
    if not truncated:
        return lines, False
    kept_rev.reverse()
    return kept_rev, True


def _term_parse_history_output(stdout, max_bytes=TERM_HISTORY_MAX_BYTES):
    """Strictly parse combined metadata + capture-pane stdout and enforce the bounded JSON byte cap."""
    refuse = _term_grants._term_refuse
    if '\n' not in stdout:
        raise refuse('unexpected terminal history metadata', 502, 'tmux-failed')
    meta_line, cap_out = stdout.split('\n', 1)
    meta_line = meta_line.removesuffix('\r')
    parts = meta_line.split('\t')
    if (len(parts) != 3 or not (parts[0].isascii() and parts[0].isdigit())
            or parts[1] not in ('0', '1') or parts[2] not in ('0', '1')):
        raise refuse('unexpected terminal history metadata', 502, 'tmux-failed')
    history_size, alternate_on, pane_dead = int(parts[0]), parts[1] == '1', parts[2] == '1'
    if not pane_dead and history_size == 0:
        if cap_out:
            raise refuse('unexpected terminal history metadata', 502, 'tmux-failed')
        return {'lines': [], 'historySize': 0, 'alternateOn': alternate_on}
    lines = cap_out.removesuffix('\n').split('\n') if cap_out else []
    if pane_dead:
        if lines and lines[-1].startswith('Pane is dead ('):
            status_line = lines.pop()
            while lines and lines[-1] == '':
                lines.pop()
            lines.append(status_line)
        else:
            while lines and lines[-1] == '':
                lines.pop()
    lines, truncated = _term_cap_history_lines(lines, history_size, alternate_on, max_bytes=max_bytes)
    res = {'lines': lines, 'historySize': history_size, 'alternateOn': alternate_on}
    if truncated:
        res['truncated'] = True
    return res


def _term_capture_history_with(run_fn, tmux_sid, line_count, check_rc_fn):
    """Single-call #{history_size}/#{alternate_on}/#{pane_dead} metadata check and plain-text capture-pane -J."""
    run = run_fn(*_term_history_tmux_args(tmux_sid, line_count))
    check_rc_fn(run, 'could not read terminal history')
    return _term_parse_history_output(run.stdout)


def _term_require_remote_host():
    """Return (host, target, engine, records) from conveyor_host(), refusing single-machine installs."""
    refuse = _term_grants._term_refuse
    try:
        host, target, engine, records = _control.conveyor_host()
    except ValueError as e:
        raise refuse(str(e), 503, 'invalid-repo') from None
    if not target:
        raise refuse(
            'no remote build host ssh target is configured in conveyor/host.json: '
            'use shell-local on this machine or add ssh to conveyor/host.json',
            409, 'host-not-configured',
        )
    if not _term_valid_ssh_target(target):
        raise refuse('conveyor/host.json names an invalid ssh target', 409, 'invalid-repo')
    return host, target, engine, records


def _term_run_isolated_ssh(argv, timeout, label, *, stdin=None, reply=None):
    refuse = _term_grants._term_refuse
    try:
        if reply is not None:
            return _control.run_script(argv, timeout, stdin=stdin, reply=reply)
        if stdin is not None:
            return _control.run_script(argv, timeout, stdin=stdin)
        return _control.run_script(argv, timeout)
    except subprocess.TimeoutExpired:
        raise refuse(f'{label} did not finish in time', 504, 'service-unavailable') from None
    except OSError as e:
        raise refuse(f'could not run ssh for {label}: {e}', 503, 'service-unavailable') from None
    except UnicodeDecodeError:
        raise refuse(f'could not decode {label} output', 502, 'tmux-failed') from None


def _term_host_sock_absent(stderr):
    return _term._term_tmux_matches(stderr, _TERM_HOST_SOCK_ABSENT)


def _term_host_tmux_absent(stderr):
    return (
        _term._term_tmux_matches(stderr, _term._TERM_TMUX_ABSENT)
        or _term._term_tmux_matches(stderr, _TERM_HOST_TMUX_MISSING)
    )


def _term_host_check_rc(run, session_id, target, fallback_msg, *, cached_sock=None):
    """Map non-zero remote ssh/tmux command exits to Refused errors without hiding SSH errors."""
    if run.returncode == 0:
        return
    if cached_sock is not None and _term_host_sock_absent(run.stderr):
        with _TERM_HOST_PROBE_LOCK:
            if _TERM_HOST_SOCK_CACHE.get(target) == cached_sock:
                del _TERM_HOST_SOCK_CACHE[target]
    refuse = _term_grants._term_refuse
    if _term_host_tmux_absent(run.stderr):
        raise refuse(f'remote conveyor-term service is not running on {target}: run /conveyor-belt:setup there',
                     503, 'service-unavailable')
    if run.returncode == 255:
        raise refuse(f'could not connect to build host {target} over SSH', 502, 'ssh-failed')
    if session_id is not None and _term._term_tmux_matches(run.stderr, _term._TERM_TMUX_NOT_FOUND):
        raise refuse(f'terminal session not found: {session_id}', 404, 'not-found')
    raise refuse(fallback_msg, 502, 'tmux-failed')


def term_host_socket_path(target, timeout=TERM_SSH_TIMEOUT):
    """Reuse a validated socket path or probe the remote host on a cache miss."""
    with _TERM_HOST_PROBE_LOCK:
        cached = _TERM_HOST_SOCK_CACHE.get(target)
    if cached is not None:
        return cached
    refuse = _term_grants._term_refuse
    argv = term_ssh_argv(target, _TERM_REMOTE_SOCK_PROBE_SCRIPT, tty=False)
    run = _term_run_isolated_ssh(argv, timeout, 'remote conveyor-term socket probe')
    if run.returncode != 0:
        _term_host_check_rc(run, None, target, f'could not locate conveyor-term socket on {target}')
    sock = (run.stdout.strip().splitlines() or [''])[-1].strip()
    if not _term_valid_remote_sock(sock):
        raise refuse(f'remote conveyor-term socket path on {target} is invalid', 502, 'tmux-failed')
    with _TERM_HOST_PROBE_LOCK:
        return _TERM_HOST_SOCK_CACHE.setdefault(target, sock)


def term_tmux_host_run(target, remote_sock, tmux_args, timeout=TERM_SSH_TIMEOUT, *, poll=None):
    """Run tmux over SSH against remote_sock. Defaults to sharing the poll mux for session/pane lists only."""
    use_poll = (tmux_args[0] in ('list-sessions', 'list-panes')) if poll is None else bool(poll)
    argv = term_ssh_tmux_argv(target, remote_sock, tmux_args, poll=use_poll)
    return _term_run_isolated_ssh(argv, timeout, 'remote conveyor-term tmux')


def term_host_targets():
    """Validated remote build-host shell launch targets from conveyor_host(), or [] on single-machine installs."""
    try:
        host, target, _, records = _control.conveyor_host()
    except ValueError:
        return []
    if not target or not _term_valid_ssh_target(target):
        return []
    out = []
    for repo, main in sorted(records.items()):
        if isinstance(main, str) and main.startswith('/') and not _base.CONTROL_CHAR.search(main):
            out.append({'kind': 'shell-host', 'repo': repo, 'label': f'{repo} ({host} shell)'})
    return out


def term_host_attach_command(target, remote_sock, raw_sid):
    """Build a shell-safe `ssh -tt ... -- <target> '<resolve tmux> && exec env -u TMUX "$t" -N -S ... attach-session
    -t ...'` command for a remote session (keeps ControlMaster=no and ControlPath=none; omits BatchMode=yes and
    EscapeChar=none)."""
    if not _term_valid_ssh_target(target) or not _term_valid_remote_sock(remote_sock):
        return None
    if not (isinstance(raw_sid, str) and _term.TERM_SESSION_ID.fullmatch(raw_sid)):
        return None
    quote = _term._term_shell_quote
    inner = (
        f'{_TERM_REMOTE_TMUX_RESOLVE} && exec env -u TMUX "$t" -N -S '
        f'{quote(remote_sock)} attach-session -t {quote("=" + raw_sid)}'
    )
    return shlex.join(_term_ssh_build_argv(target, inner, tty=True, opts=TERM_SSH_ATTACH_OPTS))


def _term_parse_host_sessions(stdout, host, target=None, remote_sock=None, *, panes, background=None):
    """Parse tmux list-sessions output lines, prefixing each valid id with TERM_HOST_SESSION_PREFIX."""
    sessions = []
    for line in stdout.splitlines():
        active = {}
        item = _term._term_parse_session_line(line, panes=active, background=background)
        if item is None:
            continue
        raw_sid = item['id']
        prefixed = f'{TERM_HOST_SESSION_PREFIX}{raw_sid}'
        if not _term.TERM_SESSION_ID.fullmatch(prefixed):
            continue
        if background and raw_sid in background:
            background[prefixed] = background.pop(raw_sid)
        item['id'] = prefixed
        item['host'] = host
        if 'agentDoneAt' in item and 'agentDoneSince' not in item:
            print(f'dashboard: tmux on {host} gave no time; the finished turn of {prefixed} becomes idle by the clock of '
                  'this machine, and Chat shows no time since its end', file=sys.stderr, flush=True)
        for (sid, created, *fields), row in active.items():
            panes[(sid, (target, remote_sock, created), *fields)] = row
        attach_cmd = term_host_attach_command(target, remote_sock, raw_sid) if (target and remote_sock) else None
        if attach_cmd:
            item['attachCommand'] = attach_cmd
        else:
            item.pop('attachCommand', None)
        sessions.append(item)
    return sessions


def _term_host_list_probe_state(target, remote_sock, require_service):
    """Return (skip, active_sock) for term_host_list_sessions; raises stored Refused during backoff."""
    if remote_sock is not None:
        return False, remote_sock
    with _TERM_HOST_PROBE_LOCK:
        if not require_service:
            backoff = _TERM_HOST_PROBE_BACKOFF.get(target)
            if backoff is not None and backoff[2] is not _TERM_HOST_PROBE_ONLY and time.monotonic() < backoff[1]:
                if backoff[2] is not None:
                    raise backoff[2]
                return True, None
        return False, _TERM_HOST_SOCK_CACHE.get(target)


def _term_host_list_run(target, active_sock, tmux_args):
    """Run a list-sessions/list-panes command (cold combined probe+tmux when active_sock is None)."""
    try:
        if active_sock is None:
            argv = term_ssh_argv(target, _term_host_sock_tmux_script(tmux_args), poll=True)
            return _term_run_isolated_ssh(argv, TERM_SSH_TIMEOUT, 'remote conveyor-term sessions')
        return term_tmux_host_run(target, active_sock, tmux_args)
    except _auth.Refused as e:
        _term_host_probe_fail(target, error=e)
        raise


def _term_host_list_error(res, target, sock, *, require_service, from_cold=False):
    """Handle a non-zero exit of the remote read of sessions and panes, updating cache/backoff."""
    if res.returncode == 1 and _term._term_tmux_matches(res.stderr, ('no sessions', 'no current target')):
        new_sock = _term_host_split_probe_stdout(res.stdout)[0] if from_cold else None
        with _TERM_HOST_PROBE_LOCK:
            if new_sock is not None:
                _TERM_HOST_SOCK_CACHE[target] = new_sock
            _TERM_HOST_PROBE_BACKOFF.pop(target, None)
        return []
    bad_sock = sock if sock and _term_host_sock_absent(res.stderr) else None
    if _term_host_tmux_absent(res.stderr):
        _term_host_probe_fail(target, invalidate_sock=bad_sock)
        if not require_service:
            return []
        raise _term_grants._term_refuse(
            f'remote conveyor-term service is not running on {target}: run /conveyor-belt:setup there',
            503, 'service-unavailable',
        )
    print(f'dashboard: term_host_list_sessions failed: {(res.stderr or "").strip()}', file=sys.stderr, flush=True)
    try:
        _term_host_check_rc(res, None, target, f'could not list remote terminal sessions on {target}')
    except _auth.Refused as e:
        _term_host_probe_fail(target, invalidate_sock=bad_sock, error=e)
        raise


def _term_host_rows(stdout, target, host, sock, panes, background):
    if sock is None:
        sock, stdout = _term_host_split_probe_stdout(stdout)
        if sock is None:
            err = _term_grants._term_refuse(f'remote conveyor-term socket path on {target} is invalid', 502, 'tmux-failed')
            _term_host_probe_fail(target, error=err)
            raise err
        with _TERM_HOST_PROBE_LOCK:
            _TERM_HOST_SOCK_CACHE[target] = sock
    return _term_parse_host_sessions(stdout, host, target, sock, panes=panes, background=background), sock


def _term_host_stamp_waits(target, sessions):
    """Give each waiting row waitingSince: when its wait began, by this host's clock, so that the Board can order it
    with local waits. A pane wait has that time already; a hook's time is the build host's. Without that host's clock,
    a hook wait gets waitingBy: the end of this second, by which it had certainly begun."""
    ahead = _TERM_HOST_CLOCK_AHEAD.get(target)
    for s in sessions:
        if s.get('agentState') != 'waiting':
            continue
        at = s.get('agentUpdatedAt')
        if at and s.get('agentSource') == 'pane':
            s['waitingSince'] = at
        elif at and ahead is not None:
            s['waitingSince'] = _auth.stamp(_state._term_iso_epoch(at) - round(sum(ahead) / 2))
        else:
            s['waitingBy'] = _auth.stamp(int(time.time()) + 1)
    return sessions


def _term_host_state(target, host, active_sock, deadline, observations):
    cold = active_sock is None
    with _TERM_HOST_PROBE_LOCK:
        backoff = _TERM_HOST_PROBE_BACKOFF.get(target)
    probing = not backoff or time.monotonic() >= backoff[1]

    def argv(args):
        if cold:
            return term_ssh_argv(target, _term_host_sock_tmux_script(args), poll=True)
        # A non-interactive SSH login may lack a UTF-8 locale. Keep the menu's selection mark.
        return term_ssh_tmux_argv(target, active_sock, ['-u', *args], poll=True)

    background = {}

    def parse(rows, panes):
        sessions, _ = _term_host_rows(rows, target, host, active_sock, panes, background)
        if backoff and probing:
            with _TERM_HOST_PROBE_LOCK:
                if _TERM_HOST_PROBE_BACKOFF.get(target) is backoff:
                    _TERM_HOST_PROBE_BACKOFF.pop(target)
        return sessions

    def on_clock(ahead):
        if ahead is None:
            print(f'dashboard: could not read the clock of {host}; its waits have no known time', file=sys.stderr, flush=True)
        elif ahead[1] - ahead[0] > 2:
            # The middle could be over a second off, and put waits in the wrong order.
            print(f'dashboard: the connection to {host} was too slow to compare clocks; its waits have no known time',
                  file=sys.stderr, flush=True)
            ahead = None
        _TERM_HOST_CLOCK_AHEAD[target] = ahead

    try:
        sessions, seen = _state._term_batch_state(
            deadline, argv, parse,
            lambda run: _term_host_list_error(run, target, active_sock, require_service=False, from_cold=cold),
            prefix=TERM_HOST_SESSION_PREFIX, capture=not cold and probing, on_clock=on_clock)
    except subprocess.TimeoutExpired:
        raise _term_grants._term_refuse(
            f'Terminal activity on {host} timed out.', 504, 'service-unavailable') from None
    except OSError as exc:
        raise _term_grants._term_refuse(
            f'Could not read terminal activity on {host}: {exc}', 503, 'service-unavailable') from exc
    observations.update(seen)
    import dashboard_server_term_chat_tasks as _term_chat_tasks
    _term_chat_tasks.prune_child_done(row['id'] for row in sessions)
    _state.update_background(sessions, background, target)
    return _term_host_stamp_waits(target, sessions)


def term_host_list_sessions(target, host, remote_sock=None, *, require_service=False, deadline=None, observations=None):
    """List active tmux sessions on the remote conveyor-term socket, prefixing exposed ids with host-.
    Reuses _TERM_HOST_SOCK_CACHE (single combined probe+list when cold) and updates/honors
    _TERM_HOST_PROBE_BACKOFF on failures when polling (remote_sock is None and not require_service)."""
    skip, active_sock = _term_host_list_probe_state(target, remote_sock, require_service)
    if skip:
        return []
    cold = active_sock is None
    if deadline is not None:
        return _term_host_state(target, host, active_sock, deadline, observations)
    run = _term_host_list_run(target, active_sock, list(_term.TERM_TMUX_LIST_ARGS))
    if run.returncode != 0:
        return _term_host_list_error(run, target, active_sock, require_service=require_service, from_cold=cold)
    panes = {}
    background = {}
    sessions, _ = _term_host_rows(run.stdout, target, host, active_sock, panes, background)
    _state.term_reuse_panes(panes)
    result = _term._term_reconcile_sessions(sessions, run.stdout, id_prefix=TERM_HOST_SESSION_PREFIX)
    import dashboard_server_term_chat_tasks as _term_chat_tasks
    _term_chat_tasks.prune_child_done(row['id'] for row in result)
    _state.update_background(result, background, target)
    with _TERM_HOST_PROBE_LOCK:
        _TERM_HOST_PROBE_BACKOFF.pop(target, None)
    return _term_host_stamp_waits(target, result)


def term_host_status_sessions(*, deadline=None, observations=None):
    """Fetch remote sessions for GET /api/terms; returns (sessions, error_or_None) so local sessions stay usable."""
    try:
        host, target, _, _ = _control.conveyor_host()
    except ValueError:
        return [], None
    if not target:
        return [], None
    try:
        return term_host_list_sessions(target=target, host=host, deadline=deadline, observations=observations), None
    except _auth.Refused as e:
        print(f'dashboard: term_host_status_sessions failed: {e}', file=sys.stderr, flush=True)
        return [], str(e)


def _term_host_shell_cmd(cwd, engine=None, *, session_id=None, repo=None, remote_sock=None):
    """Remote shell command that resolves the project's engine install bin/ via conveyor/lib/pluginpin.sh, puts it
    first on PATH (preserving it after login profile scripts), optionally reserves a browser port when CB_BROWSER_URL
    is unset, and execs a login shell."""
    q_cwd = shlex.quote(cwd)
    q_eng = shlex.quote(engine) if (
        isinstance(engine, str) and engine.startswith('/') and not _base.CONTROL_CHAR.search(engine)
    ) else "''"
    login_exec = _term_create.term_login_shell_exec_sh('"$b"')
    reserve_sh = ''
    if session_id:
        import dashboard_server_term_browser as _term_browser
        reserve_sh = _term_browser.remote_browser_shell_reserve_sh(session_id, repo, remote_sock) + '; '
    script = (
        f'cwd={q_cwd}; eng={q_eng}; '
        'p="$cwd/.conveyor/project.json"; e="$cwd/.git/conveyor-engine.json"; '
        'pin_res=""; b=""; '
        'if [ ! -e "$p" ] && [ ! -L "$p" ]; then '
        '[ -n "$eng" ] && [ -f "$eng/conveyor/conveyor.sh" ] && b="$eng/bin"; '
        'elif [ ! -L "$p" ] && [ -f "$p" ] && [ -n "$eng" ] && [ -f "$eng/conveyor/lib/pluginpin.sh" ]; then '
        f'pin_res=$(bash -c {shlex.quote(_term_create.TERM_PLUGINPIN_SH)} _ '
        '"$eng/conveyor/lib/pluginpin.sh" "$p" "$e" 2>/dev/null) || pin_res=""; '
        'case "$pin_res" in '
        'none) [ -f "$eng/conveyor/conveyor.sh" ] && b="$eng/bin" ;; '
        'commit:*) c=${pin_res#commit:}; '
        '[ -n "$c" ] && b="${XDG_DATA_HOME:-$HOME/.local/share}/conveyor/versions/$c/bin" ;; '
        'esac; '
        'fi; '
        "case \"$b\" in \"\"|*:*|*$'\\n'*) b=\"\" ;; *) [ -d \"$b\" ] || b=\"\" ;; esac; "
        f'{reserve_sh}'
        'if [ -n "$b" ]; then '
        f'{login_exec}; '
        'fi; '
        'exec "${SHELL:-/bin/sh}" -l'
    )
    return shlex.join(['bash', '-c', script])


def term_create_host_shell(repo, owner):
    """Create a detached shell-host tmux session on the remote build host over isolated non-multiplexed SSH."""
    refuse = _term_grants._term_refuse
    host, target, engine, records = _term_require_remote_host()
    cwd = records.get(repo)
    if cwd is None:
        raise refuse(f'conveyor/host.json has no record {repo}; nothing changed', 409, 'invalid-repo')
    if not (isinstance(cwd, str) and cwd.startswith('/') and not _base.CONTROL_CHAR.search(cwd)):
        raise refuse(f'remote checkout path for {repo} in conveyor/host.json is invalid', 409, 'invalid-repo')
    remote_sock = term_host_socket_path(target)
    label = f'{repo} ({host} shell)'
    import dashboard_server_term_browser as _term_browser
    with TERM_HOST_SESSIONS_LOCK:
        existing = term_host_list_sessions(target=target, host=host, remote_sock=remote_sock, require_service=True)
        existing_raw = {s['id'][len(TERM_HOST_SESSION_PREFIX):] for s in existing}
        raw_sid = f'ct-{secrets.token_hex(6)}'
        while raw_sid in existing_raw:
            raw_sid = f'ct-{secrets.token_hex(6)}'
        browser_url = _term_browser.reserve_remote_browser(target, remote_sock, raw_sid, repo, cwd, engine)
        cmd = _term_host_shell_cmd(cwd, engine, session_id=raw_sid, repo=repo, remote_sock=remote_sock)
        args = _term_new_session_args(raw_sid, cwd, 'shell-host', repo, owner, label,
                                      command=cmd, browser_url=browser_url)
        run = term_tmux_host_run(target, remote_sock, args)
    if run.returncode != 0 and browser_url:
        _term_browser.release_remote_browser(target, remote_sock, raw_sid, cwd, engine)
    _term_host_check_rc(run, None, target, f'could not create remote terminal session on {target}', cached_sock=remote_sock)
    created_s = (run.stdout.strip().splitlines() or [''])[-1].strip()
    created_at = _auth.stamp(int(created_s)) if created_s.isdigit() else _auth.stamp(time.time())
    session = {
        'id': f'{TERM_HOST_SESSION_PREFIX}{raw_sid}',
        'kind': 'shell-host',
        'repo': repo,
        'label': label,
        'owner': owner,
        'host': host,
        'createdAt': created_at,
        'attached': 0,
        'attachedCount': 0,
    }
    session['chatSupported'] = _term._term_chat._resolve_chat_source(session) is not None
    if browser_url:
        session['browserUrl'] = browser_url
    attach_cmd = term_host_attach_command(target, remote_sock, raw_sid)
    if attach_cmd:
        session['attachCommand'] = attach_cmd
    return session


def term_host_kill_session(session_id):
    """End a remote conveyor-term tmux session over isolated SSH and drop its tickets."""
    refuse = _term_grants._term_refuse
    raw_sid = term_strip_remote_session_id(session_id)
    if raw_sid is None:
        raise refuse('invalid terminal session id', 400, 'bad-body')
    _, target, engine, _ = _term_require_remote_host()
    remote_sock = term_host_socket_path(target)
    with TERM_HOST_SESSIONS_LOCK:
        run = term_tmux_host_run(target, remote_sock, ['kill-session', '-t', f'={raw_sid}'])
    _term_host_check_rc(run, session_id, target, f'could not end remote terminal session on {target}', cached_sock=remote_sock)
    import dashboard_server_term_browser as _term_browser
    _term_browser.release_remote_browser(target, remote_sock, raw_sid, '', engine)
    _term_grants._term_drop_tickets_for_session(session_id)
    return {'killed': True, 'sessionId': session_id}


def term_host_rename_session(session_id, label):
    """Update @conveyor_label on a remote conveyor-term tmux session over isolated SSH."""
    refuse = _term_grants._term_refuse
    raw_sid = term_strip_remote_session_id(session_id)
    if raw_sid is None:
        raise refuse('invalid terminal session id', 400, 'bad-body')
    _, target, _, _ = _term_require_remote_host()
    remote_sock = term_host_socket_path(target)
    with TERM_HOST_SESSIONS_LOCK:
        run = term_tmux_host_run(
            target, remote_sock,
            ['has-session', '-t', f'={raw_sid}', ';',
             'set-option', '-t', f'={raw_sid}:', '@conveyor_label', _state._tmux_escape_arg(label)],
        )
    _term_host_check_rc(run, session_id, target, f'could not rename remote terminal session on {target}', cached_sock=remote_sock)
    return {'sessionId': session_id, 'label': label}


def term_host_capture_history(session_id, line_count):
    """Read plain-text scrollback from a remote conveyor-term tmux session in one isolated SSH call.
    Reuses cached remote_sock per target and invalidates it only on socket-absent errors."""
    raw_sid = term_strip_remote_session_id(session_id)
    if raw_sid is None:
        raise _term_grants._term_refuse('invalid terminal session id', 400, 'bad-body')
    _, target, _, _ = _term_require_remote_host()
    with _TERM_HOST_PROBE_LOCK:
        cached_sock = _TERM_HOST_SOCK_CACHE.get(target)
    tmux_args = _term_history_tmux_args(raw_sid, line_count)
    if cached_sock is not None:
        run = term_tmux_host_run(target, cached_sock, tmux_args)
    else:
        argv = term_ssh_argv(target, _term_host_sock_tmux_script(tmux_args), tty=False)
        run = _term_run_isolated_ssh(argv, TERM_SSH_TIMEOUT, 'remote conveyor-term history')
    _term_host_check_rc(run, session_id, target, 'could not read terminal history', cached_sock=cached_sock)
    if cached_sock is not None:
        return _term_parse_history_output(run.stdout)
    new_sock, out = _term_host_split_probe_stdout(run.stdout)
    if new_sock is None:
        raise _term_grants._term_refuse(f'remote conveyor-term socket path on {target} is invalid',
                                        502, 'tmux-failed')
    result = _term_parse_history_output(out)
    with _TERM_HOST_PROBE_LOCK:
        _TERM_HOST_SOCK_CACHE[target] = new_sock
    return result


def term_host_capture_chat(session_id, *, cursor=None, tail=False, before=None):
    import dashboard_server_term_host_chat as _host_chat
    return _host_chat.term_host_capture_chat(session_id, cursor=cursor, tail=tail, before=before)


def term_host_capture_chat_media(session_id, ref):
    import dashboard_server_term_host_chat as _host_chat
    return _host_chat.term_host_capture_chat_media(session_id, ref)


def term_host_chat_send(session_id, actor, *, text='', attachments=(), pane_id=None, box_id=''):
    import dashboard_server_term_host_chat as _host_chat
    return _host_chat.term_host_chat_send(
        session_id, actor, text=text, attachments=attachments, pane_id=pane_id, box_id=box_id)


def term_host_chat_stop(session_id, actor, *, pane_id=None):
    import dashboard_server_term_host_chat as _host_chat
    return _host_chat.term_host_chat_stop(session_id, actor, pane_id=pane_id)


def term_host_chat_reply(session_id, actor, *, prompt_id, rev, action, choices=(), text='',
                         answers=None, pane_id=None):
    import dashboard_server_term_host_chat as _host_chat
    return _host_chat.term_host_chat_reply(
        session_id, actor, prompt_id=prompt_id, rev=rev, action=action,
        choices=choices, text=text, answers=answers, pane_id=pane_id,
    )


def _term_host_attach_argv(target, remote_sock, raw_sid, *, passive=False):
    attach_args = (['attach-session', '-f', 'ignore-size', '-t', f'={raw_sid}']
                   if passive else ['attach-session', '-t', f'={raw_sid}'])
    return term_ssh_tmux_argv(target, remote_sock, attach_args, tty=True)


def term_host_check_session(session_id, *, passive=False):
    """Verify remote session existence over isolated SSH and return the exact ssh -tt attach argv."""
    raw_sid = term_strip_remote_session_id(session_id)
    if raw_sid is None:
        raise _term_grants._term_refuse('invalid terminal session id', 400, 'bad-body')
    _, target, _, _ = _term_require_remote_host()
    remote_sock = term_host_socket_path(target)
    chk = term_tmux_host_run(target, remote_sock, ['has-session', '-t', f'={raw_sid}'])
    _term_host_check_rc(chk, session_id, target, f'could not attach to remote terminal session on {target}', cached_sock=remote_sock)
    return _term_host_attach_argv(target, remote_sock, raw_sid, passive=passive)


def term_host_check_passive_session(session_id):
    """Verify remote session existence and read active window (cols, pty_rows) in one SSH call.
    Returns (attach_argv, size_or_None, size_err_or_None); raises Refused on missing session, absent service, or SSH error."""
    raw_sid = term_strip_remote_session_id(session_id)
    if raw_sid is None:
        raise _term_grants._term_refuse('invalid terminal session id', 400, 'bad-body')
    _, target, _, _ = _term_require_remote_host()
    remote_sock = term_host_socket_path(target)
    chk = term_tmux_host_run(target, remote_sock, [
        'has-session', '-t', f'={raw_sid}', ';',
        'list-panes', '-s', '-t', f'={raw_sid}', '-F', _term.TERM_TMUX_PASSIVE_FMT,
    ])
    attach_argv = _term_host_attach_argv(target, remote_sock, raw_sid, passive=True)
    err_msg = f'Could not read remote terminal window size on {target}.'
    if chk.returncode != 0:
        if (_term_host_sock_absent(chk.stderr) or _term_host_tmux_absent(chk.stderr)
                or chk.returncode == 255 or _term._term_tmux_matches(chk.stderr, _term._TERM_TMUX_NOT_FOUND)):
            _term_host_check_rc(chk, session_id, target, err_msg, cached_sock=remote_sock)
        return attach_argv, None, err_msg
    _, size = _term._term_parse_passive_status(chk.stdout)
    if size is None:
        return attach_argv, None, err_msg
    return attach_argv, size, None


def _term_host_sock_tmux_script(tmux_args):
    """Single POSIX script verifying the remote socket and running `tmux -N -S "$s" <tmux_args...>`."""
    return (
        f'{_TERM_REMOTE_SOCK_PROBE_SCRIPT} && {_TERM_REMOTE_TMUX_RESOLVE} '
        f'&& exec "$t" -N -S "$s" {shlex.join(tmux_args)}'
    )


def _term_host_split_probe_stdout(stdout):
    """Split a cold probe script's leading socket line from tmux stdout; (None, None) if invalid."""
    if '\n' not in stdout:
        return None, None
    sock_line, rest = stdout.split('\n', 1)
    sock_line = sock_line.removesuffix('\r')
    if not _term_valid_remote_sock(sock_line):
        return None, None
    return sock_line, rest


def _term_host_probe_fail(target, *, invalidate_sock=None, error=None):
    now = time.monotonic()
    with _TERM_HOST_PROBE_LOCK:
        if invalidate_sock is not None and _TERM_HOST_SOCK_CACHE.get(target) == invalidate_sock:
            _TERM_HOST_SOCK_CACHE.pop(target, None)
        prev = _TERM_HOST_PROBE_BACKOFF.get(target)
        fails = (prev[0] if prev is not None else 0) + 1
        delay = min(TERM_HOST_PROBE_BACKOFF_BASE * (1 << min(fails - 1, 10)), TERM_HOST_PROBE_BACKOFF_MAX)
        _TERM_HOST_PROBE_BACKOFF[target] = (fails, now + delay, error)


def _term_host_parse_probe_output(stdout, cached_sock, parse_fn=None):
    """Parse a panes probe stdout, returning (parsed_result, sock_to_cache_or_None) or (None, None)."""
    parse = _term._term_parse_session_panes_dead if parse_fn is None else parse_fn
    if cached_sock is not None:
        return parse(stdout), None
    sock_line, dead_out = _term_host_split_probe_stdout(stdout)
    if sock_line is None:
        return None, None
    parsed = parse(dead_out)
    if parsed is None:
        return None, None
    return parsed, sock_line


def _term_host_probe_record_error(run, session_id, target, cached_sock):
    """Classify a non-zero pane_dead probe exit and record cache invalidation and backoff."""
    bad_sock = cached_sock if (cached_sock is not None and _term_host_sock_absent(run.stderr)) else None
    try:
        _term_host_check_rc(run, session_id, target, f'could not probe remote terminal session on {target}')
    except _auth.Refused as e:
        if e.reason == 'service-unavailable':
            _term_host_probe_fail(target, invalidate_sock=bad_sock)
        elif e.reason == 'not-found':
            _term_host_probe_fail(target, invalidate_sock=bad_sock, error=_TERM_HOST_PROBE_ONLY)
        else:
            _term_host_probe_fail(target, invalidate_sock=bad_sock, error=e)


def _term_host_run_tmux_probe(session_id, build_args, parse_fn, *, poll=True):
    """Run a single tmux SSH probe with socket caching and failure backoff."""
    raw_sid = term_strip_remote_session_id(session_id)
    if raw_sid is None:
        return None
    try:
        _, target, _, _ = _term_require_remote_host()
    except _auth.Refused:
        return None
    tmux_args = build_args(raw_sid)
    with _TERM_HOST_PROBE_LOCK:
        backoff = _TERM_HOST_PROBE_BACKOFF.get(target)
        if backoff is not None and time.monotonic() < backoff[1]:
            return None
        cached_sock = _TERM_HOST_SOCK_CACHE.get(target)
    try:
        if cached_sock is not None:
            run = term_tmux_host_run(target, cached_sock, tmux_args, timeout=TERM_SSH_TIMEOUT, poll=poll)
        else:
            argv = term_ssh_argv(target, _term_host_sock_tmux_script(tmux_args), poll=poll)
            run = _term_run_isolated_ssh(argv, TERM_SSH_TIMEOUT, 'remote conveyor-term pane_dead probe')
    except _auth.Refused as e:
        _term_host_probe_fail(target, error=e)
        return None
    if run.returncode != 0:
        _term_host_probe_record_error(run, session_id, target, cached_sock)
        return None
    parsed, new_sock = _term_host_parse_probe_output(run.stdout, cached_sock, parse_fn)
    if parsed is None:
        _term_host_probe_fail(target, error=_TERM_HOST_PROBE_ONLY)
        return None
    with _TERM_HOST_PROBE_LOCK:
        if new_sock is not None:
            _TERM_HOST_SOCK_CACHE[target] = new_sock
        _TERM_HOST_PROBE_BACKOFF.pop(target, None)
    return parsed


def _term_host_run_panes_probe(session_id, fmt, parse_fn):
    """Run a single `list-panes -s` SSH poll probe with socket caching and failure backoff."""
    return _term_host_run_tmux_probe(
        session_id,
        lambda raw_sid: ['list-panes', '-s', '-t', f'={raw_sid}', '-F', fmt],
        parse_fn,
    )


def term_host_pane_dead_status(session_id):
    """Best-effort #{pane_dead}/#{pane_dead_status} probe for a remote session over a single SSH poll.
    Caches remote_sock per target (invalidating only on socket-absent errors) and backs off on failures.
    Returns (is_dead, exit_status_or_None), or None when the remote host cannot be probed."""
    return _term_host_run_panes_probe(session_id, _term.TERM_TMUX_DEAD_FMT, _term._term_parse_session_panes_dead)


def term_host_passive_status(session_id):
    """Best-effort pane-dead and active window (cols, pty_rows) probe over the shared SSH poll connection."""
    def _parse(stdout):
        dead, size = _term._term_parse_passive_status(stdout)
        return None if (dead is None and size is None) else (dead, size)

    res = _term_host_run_panes_probe(session_id, _term.TERM_TMUX_PASSIVE_FMT, _parse)
    if res is None:
        return None, None
    dead, size = res
    if dead is not None and size is None:
        print(f'dashboard: could not parse remote window size for {session_id}', file=sys.stderr, flush=True)
    return dead, size


def term_host_copy_mode_status(session_id):
    """Best-effort active-pane copy-mode and mouse-reporting probe over the shared SSH poll connection."""
    return _term_host_run_tmux_probe(
        session_id,
        lambda raw_sid: ['display-message', '-p', '-t', f'={raw_sid}:', _term.TERM_TMUX_COPY_MODE_FMT],
        _term._term_parse_copy_mode_status,
    )


def term_host_exit_copy_mode(session_id):
    """Cancel tmux copy mode (if active) on a remote session and return (in_copy_mode, mouse_any) or None."""
    return _term_host_run_tmux_probe(
        session_id,
        _term._term_copy_mode_exit_args,
        _term._term_parse_copy_mode_status,
        poll=False,
    )

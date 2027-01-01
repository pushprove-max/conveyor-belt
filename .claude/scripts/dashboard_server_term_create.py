# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: single-entry POST /api/terms body validation, dispatch, and engine bin/ PATH helpers.
import os
import shlex
import stat
import subprocess

import dashboard_server_auth as _auth
import dashboard_server_base as _base
import dashboard_server_control as _control
import dashboard_server_term_foreman as _term_foreman
import dashboard_server_term_grants as _term_grants
import dashboard_server_term_host as _term_host
import dashboard_server_term_lane as _term_lane

# Shared bash 3.2+ snippet reusing conveyor/lib/pluginpin.sh (pluginpin and enginecommit) as the single pin parser.
# Args: $1=pluginpin.sh, $2=project.json, $3=conveyor-engine.json. Prints "none" or "commit:<40-hex>" on stdout.
TERM_PLUGINPIN_SH = (
    '. "$1" || exit 1; '
    'PATH="${PATH:+$PATH:}/opt/homebrew/bin:/usr/local/bin"; '
    'm=""; c=""; '
    'pluginpin "$2" m c "" "" || exit 1; '
    'case "$m" in '
    'none) printf "none\\n" ;; '
    'commit) printf "commit:%s\\n" "$c" ;; '
    'follow) '
    '[ ! -L "$3" ] && [ -f "$3" ] || exit 1; '
    'c=$(enginecommit "$3") || exit 1; '
    '[ -n "$c" ] || exit 1; '
    'printf "commit:%s\\n" "$c" ;; '
    '*) exit 1 ;; '
    'esac'
)


def term_login_shell_exec_sh(bin_expr):
    """POSIX sh snippet that puts bin_expr first on PATH and execs a login shell without losing it to profile scripts.

    Handles macOS/Linux login zsh (via a temporary ZDOTDIR that runs the user's startup files around /etc/zprofile's
    path_helper and ~/.zprofile's brew shellenv, restores ZDOTDIR and any HISTFILE derived from it by /etc/zshrc,
    and removes itself in .zlogin) and interactive login bash (via a temporary --rcfile that runs /etc/profile and
    the first login profile file, then removes itself).
    """
    return (
        f'__cv_bin={bin_expr}; '
        'PATH="$__cv_bin${PATH:+:$PATH}"; export PATH; '
        '__cv_sh="${SHELL:-/bin/sh}"; '
        'case "${__cv_sh##*/}" in '
        'zsh) '
        '__cv_zd=$(mktemp -d "${TMPDIR:-/tmp}/cv-zdot.XXXXXX" 2>/dev/null) || __cv_zd=""; '
        'if [ -n "$__cv_zd" ]; then '
        'export __cv_bin __cv_zd; '
        'export __cv_had_zd="${ZDOTDIR+1}" __cv_orig_zd="${ZDOTDIR-}"; '
        'printf \'%s\\n\' '
        '\'if [ -n "${__cv_had_zd:-}" ]; then ZDOTDIR=$__cv_orig_zd; else unset ZDOTDIR; fi\' '
        '\'if [ -r "${ZDOTDIR:-$HOME}/.zshenv" ]; then . "${ZDOTDIR:-$HOME}/.zshenv"; fi\' '
        '\'__cv_user_zd=${ZDOTDIR-}; __cv_user_had_zd=${ZDOTDIR+1}; ZDOTDIR=$__cv_zd\' > "$__cv_zd/.zshenv"; '
        'printf \'%s\\n\' '
        '\'if [ -n "${__cv_user_had_zd:-}" ]; then ZDOTDIR=$__cv_user_zd; else unset ZDOTDIR; fi\' '
        '\'if [ -r "${ZDOTDIR:-$HOME}/.zprofile" ]; then . "${ZDOTDIR:-$HOME}/.zprofile"; fi\' '
        '\'case "$PATH:" in "$__cv_bin:"*) ;; *) PATH="$__cv_bin${PATH:+:$PATH}"; export PATH ;; esac\' '
        '\'__cv_user_zd=${ZDOTDIR-}; __cv_user_had_zd=${ZDOTDIR+1}; ZDOTDIR=$__cv_zd\' > "$__cv_zd/.zprofile"; '
        'printf \'%s\\n\' '
        '\'if [ -n "${__cv_user_had_zd:-}" ]; then ZDOTDIR=$__cv_user_zd; else unset ZDOTDIR; fi\' '
        '\'case "${HISTFILE-}" in "$__cv_zd/"*) HISTFILE="${ZDOTDIR:-$HOME}/${HISTFILE#"$__cv_zd/"}" ;; esac\' '
        '\'if [ -r "${ZDOTDIR:-$HOME}/.zshrc" ]; then . "${ZDOTDIR:-$HOME}/.zshrc"; fi\' '
        '\'case "$PATH:" in "$__cv_bin:"*) ;; *) PATH="$__cv_bin${PATH:+:$PATH}"; export PATH ;; esac\' '
        '\'__cv_user_zd=${ZDOTDIR-}; __cv_user_had_zd=${ZDOTDIR+1}; ZDOTDIR=$__cv_zd\' > "$__cv_zd/.zshrc"; '
        'printf \'%s\\n\' '
        '\'command rm -rf -- "$__cv_zd" 2>/dev/null || :\' '
        '\'if [ -n "${__cv_user_had_zd:-}" ]; then ZDOTDIR=$__cv_user_zd; else unset ZDOTDIR; fi\' '
        '\'if [ -r "${ZDOTDIR:-$HOME}/.zlogin" ]; then . "${ZDOTDIR:-$HOME}/.zlogin"; fi\' '
        '\'case "$PATH:" in "$__cv_bin:"*) ;; *) PATH="$__cv_bin${PATH:+:$PATH}"; export PATH ;; esac\' '
        '\'unset __cv_zd __cv_bin __cv_user_zd __cv_user_had_zd __cv_orig_zd __cv_had_zd\' > "$__cv_zd/.zlogin"; '
        'ZDOTDIR="$__cv_zd"; export ZDOTDIR; '
        'exec "$__cv_sh" -l; '
        'fi ;; '
        'bash) '
        'if [ -t 0 ]; then '
        '__cv_rc=$(mktemp "${TMPDIR:-/tmp}/cv-brc.XXXXXX" 2>/dev/null) || __cv_rc=""; '
        'if [ -n "$__cv_rc" ]; then '
        'export __cv_bin __cv_rc; '
        'printf \'%s\\n\' '
        '\'command rm -f -- "$__cv_rc" 2>/dev/null || :\' '
        '\'if [ -r /etc/profile ]; then . /etc/profile; fi\' '
        '\'if [ -r "$HOME/.bash_profile" ]; then . "$HOME/.bash_profile"; '
        'elif [ -r "$HOME/.bash_login" ]; then . "$HOME/.bash_login"; '
        'elif [ -r "$HOME/.profile" ]; then . "$HOME/.profile"; fi\' '
        '\'case "$PATH:" in "$__cv_bin:"*) ;; *) PATH="$__cv_bin${PATH:+:$PATH}"; export PATH ;; esac\' '
        '\'unset __cv_bin __cv_rc\' > "$__cv_rc"; '
        'exec "$__cv_sh" --rcfile "$__cv_rc"; '
        'fi; '
        'fi ;; '
        'esac; '
        'exec "$__cv_sh" -l'
    )


def _valid_bin_dir(path):
    return (
        isinstance(path, str)
        and os.path.isabs(path)
        and not _base.CONTROL_CHAR.search(path)
        and ':' not in path
        and os.path.isdir(path)
    )


def _versions_bin_dir(commit):
    cdir = _term_foreman._term_local_checkout_mod().cache_dir()
    if not cdir:
        return None
    bin_dir = os.path.join(cdir, 'versions', commit, 'bin')
    return bin_dir if _valid_bin_dir(bin_dir) else None


def _default_bin_dir():
    bin_dir = os.path.join(_control.PLUGIN_ROOT, 'bin')
    return bin_dir if _valid_bin_dir(bin_dir) else None


def term_engine_bin_dir(main_dir=None):
    """Return the plugin bin/ folder of main_dir's Conveyor engine install, or None when absent.

    Delegates pin parsing to conveyor/lib/pluginpin.sh:
    - plugin.commit (40 lowercase hex) -> $XDG_DATA_HOME/conveyor/versions/<commit>/bin
    - plugin.follow ("main"|"releases") -> .commit from <main_dir>/.git/conveyor-engine.json -> .../versions/<commit>/bin
    - missing pack, no plugin key, or plugin is null -> _control.PLUGIN_ROOT/bin
    Returns None (never falling back to another version) on an unreadable/symlink/invalid pack or missing pinned bin/.
    """
    if not (isinstance(main_dir, str) and main_dir):
        return _default_bin_dir()
    pack_path = os.path.join(main_dir, '.conveyor', 'project.json')
    if not os.path.lexists(pack_path):
        return _default_bin_dir()
    try:
        st = os.lstat(pack_path)
    except OSError:
        return None
    if stat.S_ISLNK(st.st_mode) or not stat.S_ISREG(st.st_mode):
        return None
    pin_sh = os.path.join(_control.PLUGIN_ROOT, 'conveyor', 'lib', 'pluginpin.sh')
    if not os.path.isfile(pin_sh):
        return None
    eng_path = os.path.join(main_dir, '.git', 'conveyor-engine.json')
    try:
        run = _control.run_script(['bash', '-c', TERM_PLUGINPIN_SH, '_', pin_sh, pack_path, eng_path], timeout=5, stdin='')
    except (OSError, subprocess.TimeoutExpired):
        return None
    if run.returncode != 0:
        return None
    out = run.stdout.strip()
    if out == 'none':
        return _default_bin_dir()
    if out.startswith('commit:'):
        commit = out[len('commit:'):]
        return _versions_bin_dir(commit) if commit else None
    return None


_TERM_POSIX_LOGIN_SHELLS = 'sh|bash|zsh|dash|ksh|ash|mksh'


def term_login_shell_run_sh(has_bin):
    """POSIX sh snippet that resolves the user's login shell PATH (for POSIX login shells) before running the command.

    With has_bin=True, reads $1 as the engine bin/ dir and $2 as the command, keeping bin/ first on PATH even if login
    profiles (e.g. macOS path_helper or brew shellenv) rewrite PATH. With has_bin=False, reads $1 as the command.
    Exports __cv_bin/__cv_cmd so profile scripts that run `set --` cannot clobber them, and unsets both before exec.
    """
    prepend_bin = 'case "$PATH:" in "$__cv_bin:"*) ;; *) PATH="$__cv_bin${PATH:+:$PATH}"; export PATH ;; esac; '
    run_cmd = '__cv_run=$__cv_cmd; unset __cv_cmd; exec sh -c "$__cv_run"'
    if has_bin:
        inner = f'{prepend_bin}__cv_run=$__cv_cmd; unset __cv_bin __cv_cmd; exec sh -c "$__cv_run"'
        setup = '__cv_bin=$1; __cv_cmd=$2; export __cv_bin __cv_cmd; '
        fallback = inner
    else:
        inner = run_cmd
        setup = '__cv_cmd=$1; export __cv_cmd; '
        fallback = run_cmd
    return (
        f'{setup}'
        '__cv_sh="${SHELL:-/bin/sh}"; '
        'case "${__cv_sh##*/}" in '
        f'{_TERM_POSIX_LOGIN_SHELLS}) exec "$__cv_sh" -l -c {shlex.quote(inner)} ;; '
        f'*) {fallback} ;; '
        'esac'
    )


def term_prepend_path_cmd(bin_dir, command=None, env_args=()):
    """Wrap a tmux session command in POSIX sh so bin_dir is first on PATH (preserving the tmux server's PATH).

    When command is None, starts a login shell via term_login_shell_exec_sh() so macOS path_helper and login profiles
    cannot move bin_dir behind system or Homebrew directories. When command is provided, runs it through a POSIX login
    shell via term_login_shell_run_sh() so Fast lane, Research lane, and Foreman sessions resolve user login PATH
    entries while keeping bin_dir first. env_args (e.g. Fast lane env -u ... VAR=val) wrap the launched shell directly.
    """
    if command is None:
        if not bin_dir:
            if env_args:
                return shlex.join([*env_args, 'sh', '-c', 'exec "${SHELL:-/bin/sh}" -l'])
            return None
        return shlex.join([*env_args, 'sh', '-c', term_login_shell_exec_sh(shlex.quote(bin_dir))])
    if bin_dir:
        return shlex.join([*env_args, 'sh', '-c', term_login_shell_run_sh(True), '_', bin_dir, command])
    return shlex.join([*env_args, 'sh', '-c', term_login_shell_run_sh(False), '_', command])


def _parse_model(body):
    """Validate optional body['model'] (omitted or '' -> None; else must match seats.MODEL)."""
    if 'model' not in body:
        return True, None
    raw = body['model']
    if raw == '':
        return True, None
    if isinstance(raw, str) and _term_foreman._term_seats_mod().MODEL.fullmatch(raw):
        return True, raw
    return False, None


def _parse_effort(body):
    """Validate optional body['effort'] (omitted or '' -> None; else must be a known effort string)."""
    if 'effort' not in body:
        return True, None
    raw = body['effort']
    if raw == '':
        return True, None
    if isinstance(raw, str) and any(raw in effs for effs in _term_foreman._patterns.PS_EFFORTS_LIST.values()):
        return True, raw
    return False, None


def parse_create_body(body):
    """Validate POST /api/terms body once (including optional mode 'auto'|'yolo', default 'auto', model, and effort).
    Returns (parsed_dict, None) on success, or (None, message_or_None) for a 400 bad-body refusal."""
    kind, repo, cli = body.get('kind'), body.get('repo'), body.get('cli')
    repo_ok = isinstance(repo, str) and bool(_base.REPO.fullmatch(repo))
    shell_ok = kind in ('shell-local', 'shell-host') and set(body) == {'kind', 'repo'} and repo_ok
    foreman_ok = kind == 'foreman' and repo_ok and _term_foreman.term_foreman_body_ok(body)
    lane = _term_lane.TERM_LANE_LAUNCHERS.get(kind) if isinstance(kind, str) else None
    lane_allow = {'kind', 'repo', 'cli'} if cli == 'shell-local' else {'kind', 'repo', 'cli', 'mode', 'model', 'effort'}
    lane_ok = (lane is not None and {'kind', 'repo', 'cli'} <= set(body) <= lane_allow and repo_ok
               and isinstance(cli, str) and cli in lane[0])
    need_opts = foreman_ok or (lane_ok and cli != 'shell-local')
    mode_ok, perm_mode = _term_foreman._term_mode_mod().parse_mode(body) if need_opts else (True, None)
    model_ok, model = _parse_model(body) if need_opts else (True, None)
    effort_ok, effort = _parse_effort(body) if need_opts else (True, None)
    if not ((shell_ok or foreman_ok or lane_ok) and mode_ok and model_ok and effort_ok):
        return None, None
    if effort and not model:
        return None, 'effort requires a selected model'
    # Non-Claude Foremen run terminal.launch (deny_all) with no interactive permission prompts, so yolo is a no-op.
    if foreman_ok and cli != 'claude' and perm_mode == 'yolo':
        return None, f'foreman on {cli} runs with deny_all and does not support mode=yolo; use auto or claude'
    return {
        'kind': kind, 'repo': repo, 'cli': cli, 'lane': lane, 'mode': perm_mode, 'model': model, 'effort': effort,
    }, None


def handle_create(handler, user, store, max_bytes, create_local_shell):
    """Read, validate, authorize, dispatch, and audit POST /api/terms."""
    body = handler._term_read_json(max_bytes, 'term-create', user)
    if body is None:
        return None
    parsed, err_msg = parse_create_body(body)
    if parsed is None:
        handler._term_audit('term-create', user, result='refused', status=400, reason='bad-body')
        return handler.reply(400, err_msg) if err_msg else handler.send_error(400)
    kind, repo, cli, lane, perm_mode, model, effort = (
        parsed['kind'], parsed['repo'], parsed['cli'], parsed['lane'],
        parsed['mode'], parsed['model'], parsed['effort'],
    )
    more = {'cli': cli} if (kind == 'foreman' or lane is not None) else {}
    if model:
        more['model'] = model
    if effort:
        more['effort'] = effort
    if kind == 'foreman':
        more.update({k: True for k in ('takeover', 'new') if body.get(k) is True})
    try:
        _, grant = _term_grants.term_require_grant(
            handler.headers.get('Cookie', ''),
            peer_ip=handler.client_address[0],
            host=handler.headers.get('Host', ''),
            server_port=handler.server.server_address[1],
            origin=handler.headers.get('Origin'),
            store=store,
        )
        if kind == 'foreman':
            takeover, new = body.get('takeover') is True, body.get('new') is True
            session = _term_foreman.term_create_foreman(repo, cli, grant['user'], takeover=takeover, new=new,
                                                        mode=perm_mode, model=model, effort=effort, card=body.get('card'),
                                                        confirmed=body.get('confirmedCheckout'))
        elif lane is not None:
            session = lane[1](repo, cli, grant['user'], mode=perm_mode, model=model, effort=effort)
        elif kind == 'shell-host':
            session = _term_host.term_create_host_shell(repo, grant['user'])
        else:
            session = create_local_shell(repo, grant['user'])
    except _auth.Refused as e:
        reason = getattr(e, 'reason', None) or 'refused'
        handler._term_audit('term-create', user, '-', result='refused', status=e.code,
                            reason=reason, kind=kind, repo=repo, **more)
        return handler.reply(e.code, str(e), getattr(e, 'headers', None))
    import dashboard_server_term_history as _term_history
    _term_history.record_session(session, owner=grant['user'], status='live')
    handler._term_audit('term-create', user, grant['user'], result='ok', mode=grant['mode'],
                        kind=kind, repo=session['repo'], sessionId=session['id'], **more)
    return handler.json_reply(201, session, {'Cache-Control': 'no-store'})

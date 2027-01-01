# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: typed Fast lane (POST /api/terms {kind: 'lane-fast', repo, cli})
# and Research lane (POST /api/terms {kind: 'lane-research', repo, cli}) launchers. Reuses conveyor/lib/lane.sh
# for Fast lane checks and Git settings, verifies detached linked worktrees for Research lanes, and launches Research lanes
# exclusively through `conveyor.sh lane research exec --cli <cli>` so research guards stay intact.
import json
import os
import re
import shlex
import signal
import stat
import subprocess
import sys
import threading

import dashboard_server_auth as _auth
import dashboard_server_base as _base
import dashboard_server_control as _control
import dashboard_server_project_checkout as _project_checkout
import dashboard_server_term as _term
import dashboard_server_term_foreman as _term_foreman
import dashboard_server_term_grants as _term_grants

TERM_LANE_FAST_CLIS = _term_foreman.TERM_FOREMAN_CLIS | frozenset({'shell-local'})
TERM_LANE_RESEARCH_CLIS = _term_foreman.TERM_FOREMAN_CLIS
TERM_RESEARCH_SETUP_TIMEOUT = 120
RESEARCH_MODEL_NEEDED = 'Select a valid model for the Research lane.'
_TERM_RESEARCH_SETUP_LOCK = threading.Lock()
_TERM_LANE_UNSET_ENV = (
    'CONVEYOR_FOREMAN',
    'CONVEYOR_FOREMAN_DIR',
    'CONVEYOR_FOREMAN_TAKEOVER',
    'CONVEYOR_FOREMAN_LAUNCH',
    'CONVEYOR_CARD',
)
_TERM_LANE_PATH_SCRIPT = (
    'set -u\n'
    'lane_sh=$1; main=$2; host=$3\n'
    'source "$lane_sh" || exit 3\n'
    'MAIN=$main\n'
    'HOST=$host\n'
    'cd "$MAIN" || exit 2\n'
    'lanepath || exit 2\n'
    'printf "%s\\n" "$LANE"\n'
)
_TERM_LANE_FIND_SCRIPT = (
    'set -u\n'
    'lane_sh=$1; main=$2; host=$3; explicit=$4\n'
    'source "$lane_sh" || exit 3\n'
    'MAIN=$main\n'
    'HOST=$host\n'
    'cd "$MAIN" || exit 2\n'
    'lanefind "$explicit" || exit 2\n'
    'gd=$(git -C "$LANE" rev-parse --path-format=absolute --git-dir 2>/dev/null) || exit 2\n'
    'gcd=$(git -C "$LANE" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || exit 2\n'
    'if [ "$gd" = "$gcd" ]; then\n'
    '  echo "conveyor: main checkout is not a linked fast lane worktree" >&2\n'
    '  exit 4\n'
    'fi\n'
    'laneseal || exit 5\n'
    'printf "%s\\n" "$(cd "$LANE" && pwd -P)"\n'
)


_TERM_RESEARCH_FIND_SCRIPT = (
    'set -u\n'
    'main=$1; wt=$2\n'
    'gd=$(git -C "$wt" rev-parse --path-format=absolute --git-dir 2>/dev/null) || exit 2\n'
    'gcd=$(git -C "$wt" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || exit 2\n'
    'mgcd=$(git -C "$main" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || exit 2\n'
    'top=$(git -C "$wt" rev-parse --show-toplevel 2>/dev/null) || exit 2\n'
    'real_wt=$(cd "$wt" && pwd -P) || exit 2\n'
    'real_main=$(cd "$main" && pwd -P) || exit 2\n'
    '[ "$real_wt" != "$real_main" ] && [ "$gd" != "$gcd" ] || exit 4\n'
    '[ "$gcd" = "$mgcd" ] && [ "$top" = "$real_wt" ] || exit 2\n'
    '! git -C "$wt" symbolic-ref -q HEAD >/dev/null 2>&1 || exit 5\n'
    'printf "%s\\n" "$real_wt"\n'
)


def _term_clean_abs_dir(path):
    if not isinstance(path, str) or not path:
        return None
    return path.rstrip('/') or '/'


def _term_lane_env_args(main_real):
    args = ['env']
    for name in _TERM_LANE_UNSET_ENV:
        args.extend(['-u', name])
    args.append(f'CONVEYOR_MAIN={main_real}')
    return args


def _term_lane_override(raw_host, repo, lane_key, lane_label):
    """Return records[].lanes.<lane_key>.worktree for repo from host.json with tilde expanded, or None when unset."""
    refuse = _term_grants._term_refuse
    raw_recs = raw_host.get('records') if isinstance(raw_host, dict) else None
    rec = next((r for r in raw_recs if isinstance(r, dict) and r.get('repo') == repo), None) if isinstance(raw_recs, list) else None
    if rec is None:
        return None
    lanes = rec.get('lanes')
    if lanes is None:
        return None
    if not isinstance(lanes, dict):
        raise refuse(f'{lane_label} setting for {repo} in conveyor/host.json is invalid.', 409, 'invalid-repo')
    lane_cfg = lanes.get(lane_key)
    if lane_cfg is None:
        return None
    if not isinstance(lane_cfg, dict):
        raise refuse(f'{lane_label} setting for {repo} in conveyor/host.json is invalid.', 409, 'invalid-repo')
    wt = lane_cfg.get('worktree')
    if wt is None or wt == '':
        return None
    if not isinstance(wt, str):
        raise refuse(f'{lane_label} path for {repo} in conveyor/host.json is invalid.', 409, 'invalid-repo')
    return _term_foreman._term_expand_tilde(wt)


def _term_check_lane_path(path, repo, lane_label):
    """Return path without its last slash. Refuse one that is not absolute or has "..": also before a lane is made there."""
    refuse = _term_grants._term_refuse
    if not (isinstance(path, str) and os.path.isabs(path) and not _base.CONTROL_CHAR.search(path)):
        raise refuse(f'{lane_label} path for {repo} in conveyor/host.json is invalid.', 409, 'invalid-repo')
    clean = _term_clean_abs_dir(path)
    if '..' in clean.split('/'):
        raise refuse(f'{lane_label} path for {repo} in conveyor/host.json cannot contain "..".', 409, 'invalid-repo')
    return clean


def _term_check_lane_dir(path, repo, lane_label='Fast lane', create_cmd='conveyor.sh lane fast create'):
    """Verify path is an existing, non-symlink directory owned by this user (without following a symlink)."""
    refuse = _term_grants._term_refuse
    clean = _term_check_lane_path(path, repo, lane_label)
    try:
        st = os.lstat(clean)
    except FileNotFoundError:
        raise refuse(
            f'{lane_label} worktree for {repo} is missing. Run {create_cmd} in its checkout.',
            409, 'invalid-repo',
        ) from None
    except OSError:
        raise refuse(f'{lane_label} folder for {repo} cannot be read.', 409, 'invalid-repo') from None
    if stat.S_ISLNK(st.st_mode):
        raise refuse(f'{lane_label} folder for {repo} is a symlink, which is not allowed.', 409, 'invalid-repo')
    if not stat.S_ISDIR(st.st_mode):
        raise refuse(
            f'{lane_label} path for {repo} is not a folder. Run {create_cmd} in its checkout.',
            409, 'invalid-repo',
        )
    me = os.getuid()
    if st.st_uid != me:
        raise refuse(f'{lane_label} folder for {repo} is not owned by this user.', 409, 'invalid-repo')
    real = os.path.realpath(clean)
    try:
        rst = os.lstat(real)
    except OSError:
        raise refuse(f'{lane_label} folder for {repo} cannot be read.', 409, 'invalid-repo') from None
    if not stat.S_ISDIR(rst.st_mode) or rst.st_uid != me:
        raise refuse(f'{lane_label} folder for {repo} is not owned by this user.', 409, 'invalid-repo')
    return clean


def _term_run_lane_script(script, args, lane_label='Fast lane'):
    refuse = _term_grants._term_refuse
    try:
        return _control.run_script(['bash', '-c', script, '_', *args], _term_foreman.TERM_FOREMAN_TIMEOUT, stdin='')
    except subprocess.TimeoutExpired:
        raise refuse(f'{lane_label} verification timed out.', 504, 'service-unavailable') from None
    except OSError as e:
        raise refuse(f'Could not run {lane_label} checks: {e}', 503, 'service-unavailable') from None


def _term_default_fast_lane_path(lane_sh, main_real, host_json, repo):
    refuse = _term_grants._term_refuse
    path_run = _term_run_lane_script(_TERM_LANE_PATH_SCRIPT, [lane_sh, main_real, host_json])
    if path_run.returncode == 3:
        raise refuse('Could not load Fast lane checks.', 503, 'service-unavailable')
    candidate = (path_run.stdout.strip().splitlines() or [''])[-1].strip()
    if path_run.returncode != 0 or not candidate:
        raise refuse(f'Could not find Fast lane path for {repo} in conveyor/host.json.', 409, 'invalid-repo')
    return candidate


def _term_verify_fast_lane_worktree(lane_sh, main_real, host_json, clean, explicit, repo):
    refuse = _term_grants._term_refuse
    find_run = _term_run_lane_script(
        _TERM_LANE_FIND_SCRIPT,
        [lane_sh, main_real, host_json, clean if explicit is not None else ''],
    )
    if find_run.returncode == 3:
        raise refuse('Could not load Fast lane checks.', 503, 'service-unavailable')
    if find_run.returncode == 4:
        raise refuse(f'Fast lane folder for {repo} is the main checkout, not a linked worktree.', 409, 'invalid-repo')
    if find_run.returncode == 5:
        raise refuse(f'Could not set Git reads and block pushes in the Fast lane for {repo}. Check Git config permissions.', 409, 'invalid-repo')
    if find_run.returncode != 0:
        err = find_run.stderr or ''
        if 'is on ' in err and 'not fast-lane' in err:
            raise refuse(
                f'Fast lane for {repo} is not on branch fast-lane. Switch it back to fast-lane first.',
                409, 'invalid-repo',
            )
        raise refuse(
            f'Fast lane folder for {repo} is not a linked worktree of {repo}. '
            'Run conveyor.sh lane fast create in its checkout.',
            409, 'invalid-repo',
        )
    lane_real = (find_run.stdout.strip().splitlines() or [''])[-1].strip()
    if not lane_real or not os.path.isabs(lane_real) or not os.path.isdir(lane_real):
        raise refuse(f'Fast lane folder for {repo} could not be verified.', 409, 'invalid-repo')
    return lane_real


def _term_resolve_host_main(repo, *, copy=False, cli=None):
    """Return (host file, its path, repo's verified local main checkout, whether the build host is another machine).
    With a remote build host, copy makes the checkout when this machine has none, for a start of cli."""
    refuse = _term_grants._term_refuse
    lc = _term_foreman._term_local_checkout_mod()
    try:
        meta = _term_foreman._term_host_meta()
        raw_host = _control.host_file()
        host_json = _control.host_path()
    except ValueError as e:
        raise refuse(str(e), 503, 'invalid-repo') from None
    if repo not in meta['recordsMap']:
        raise refuse(f'No project named {repo} is in conveyor/host.json.', 409, 'invalid-repo')
    if not _term_foreman._term_is_remote(meta):
        main_real = lc.local_checkout(repo, _term_foreman._term_host_records(meta), meta['raw'])
        if main_real is None:
            raise refuse(
                f'Local checkout for {repo} is missing, a symlink, or not owned by this user.',
                409, 'invalid-repo',
            )
        return raw_host, host_json, main_real, False
    main_real, _ = _project_checkout.remote_project_checkout(repo, meta, copy=copy, cli=cli)
    return raw_host, host_json, main_real, True


def _term_make_lane(main_real, repo, lane, path, args, lane_label):
    """Run `conveyor.sh lane <lane> create`, which makes the lane at path. A copied project has no lanes, and no step
    but a start makes them here."""
    refuse = _term_grants._term_refuse
    _term_check_lane_path(path, repo, lane_label)
    conveyor_sh = _term_foreman._term_foreman_script()
    if conveyor_sh is None:
        raise refuse('conveyor.sh not found: run /conveyor-belt:setup.', 503, 'service-unavailable')
    try:
        run = _control.run_script(['bash', conveyor_sh, 'lane', lane, 'create', *args],
                                  TERM_RESEARCH_SETUP_TIMEOUT, env=_term_lane_create_env(main_real), stdin='')
    except subprocess.TimeoutExpired:
        raise refuse(f'{lane_label} setup for {repo} timed out.', 504, 'timeout') from None
    except OSError as e:
        raise refuse(f'Could not run conveyor.sh lane {lane} create: {e}', 503, 'service-unavailable') from None
    if run.returncode != 0:
        last = (run.stderr.strip().splitlines() or [f'exit {run.returncode}'])[-1]
        raise refuse(f'{lane_label} setup for {repo} failed: {last}', 409, 'setup-failed')


def _term_resolve_fast_lane(repo, *, copy_cli=None):
    """Look up repo's Fast lane worktree from local host config and verify it with conveyor/lib/lane.sh.
    copy_cli is the CLI of a start: with a remote build host, it copies a missing project and makes a missing lane."""
    lane_sh = os.path.join(_control.PLUGIN_ROOT, 'conveyor', 'lib', 'lane.sh')
    if not os.path.isfile(lane_sh):
        raise _term_grants._term_refuse('conveyor/lib/lane.sh not found: run /conveyor-belt:setup.', 503, 'service-unavailable')
    raw_host, host_json, main_real, remote = _term_resolve_host_main(repo, copy=copy_cli is not None, cli=copy_cli)
    explicit = _term_lane_override(raw_host, repo, 'fast', 'Fast lane')
    candidate = explicit
    if explicit is None or (remote and copy_cli is not None):
        default = _term_default_fast_lane_path(lane_sh, main_real, host_json, repo)
        candidate = default if explicit is None else explicit
        # `lane fast create` makes the lane at its default path only: another path in the host file is not replaced.
        if remote and copy_cli is not None and candidate == default and not os.path.lexists(default):
            _term_make_lane(main_real, repo, 'fast', default, ['--cli', copy_cli], 'Fast lane')
    clean = _term_check_lane_dir(candidate, repo)
    return main_real, _term_verify_fast_lane_worktree(lane_sh, main_real, host_json, clean, explicit, repo)


def _term_verify_research_lane_worktree(main_real, clean, repo):
    refuse = _term_grants._term_refuse
    find_run = _term_run_lane_script(_TERM_RESEARCH_FIND_SCRIPT, [main_real, clean], lane_label='Research lane')
    if find_run.returncode == 4:
        raise refuse(f'Research lane folder for {repo} is the main checkout, not a linked worktree.', 409, 'invalid-repo')
    if find_run.returncode == 5:
        raise refuse(
            f'Research lane for {repo} is on a branch, not a detached HEAD. Run conveyor.sh lane research create in its checkout.',
            409, 'invalid-repo',
        )
    if find_run.returncode != 0:
        raise refuse(
            f'Research lane folder for {repo} is not a linked worktree of {repo}. '
            'Run conveyor.sh lane research create in its checkout.',
            409, 'invalid-repo',
        )
    lane_real = (find_run.stdout.strip().splitlines() or [''])[-1].strip()
    if not lane_real or not os.path.isabs(lane_real) or not os.path.isdir(lane_real):
        raise refuse(f'Research lane folder for {repo} could not be verified.', 409, 'invalid-repo')
    return lane_real


def _term_research_create_args(cli, model, effort, raw_agy):
    """The `lane research create` flags that save this choice: no model means the CLI's own."""
    if not model:
        return ['--cli', cli, '--default-model']
    m_flag, e_flag = _term_research_exec_flags(cli, model, effort, raw_agy)
    return ['--cli', cli, '--model', m_flag, *(['--effort', e_flag] if e_flag else [])]


def _term_resolve_research_lane(repo, cli=None, model=None, effort=None):
    """Look up repo's Research lane worktree from local host config and verify it as a detached linked worktree.
    cli, model and effort are those of a start: with a remote build host, it makes the missing worktree of a
    configured lane. The lane keeps the model it names, and one that names none saves the start's."""
    raw_host, host_json, main_real, remote = _term_resolve_host_main(repo, copy=True, cli=cli)
    explicit = _term_lane_override(raw_host, repo, 'research', 'Research lane')
    candidate = explicit if explicit is not None else f'{main_real}-research'
    if remote and cli is not None:
        candidate, _ = _term_research_folder(raw_host, host_json, main_real, repo)
        research, err = _term_read_research(main_real, repo=repo)
        if err is None and not os.path.lexists(candidate):
            args = []
            if not research.get('model'):
                raw_agy = _term_foreman.term_validate_model(
                    repo, cli, model, main_real, _term_foreman._term_host_meta(), effort=effort)
                args = _term_research_create_args(cli, model, effort, raw_agy)
            _term_make_lane(main_real, repo, 'research', candidate, args, 'Research lane')
    clean = _term_check_lane_dir(
        candidate, repo, lane_label='Research lane', create_cmd='conveyor.sh lane research create',
    )
    return main_real, _term_verify_research_lane_worktree(main_real, clean, repo)


def _term_fast_model_effort_args(cli, model, effort, raw_agy):
    """Build CLI model and effort flags for a direct Fast lane launch."""
    m_flag, e_flag = _term_foreman.term_resolve_model_effort(cli, model, effort, raw_agy)
    if not m_flag:
        return []
    if cli == 'opencode':
        return ['-m', f'{m_flag}#{e_flag}' if e_flag else m_flag]
    if cli == 'codex':
        args = ['-m', m_flag]
        if e_flag:
            args.extend(['-c', f'model_reasoning_effort="{e_flag}"'])
        return args
    args = ['--model', m_flag]
    if e_flag:
        args.extend(['--effort', e_flag])
    return args


def term_cli_command(cli, argv):
    """Direct CLI starts and History resumes. Foreman and Research set their own limits."""
    from pylib import compact

    if cli == 'opencode':
        return argv
    try:
        tokens = compact.limit(_control.host_file(), cli)
    except ValueError as exc:
        raise _term_grants._term_refuse(str(exc), 409, 'invalid-repo') from exc
    if cli == 'antigravity':
        if tokens:
            return ['env', f'{compact.AGY}={tokens}', *argv]
        return ['env', '-u', compact.AGY, *argv]
    if cli == 'codex':
        return [*argv, *compact.codex_args(tokens)]
    if tokens:
        return [*argv, '--settings', json.dumps({'env': {compact.CLAUDE: tokens}}, separators=(',', ':'))]
    return argv


def check_fast_lane_free_in(existing, repo, exclude_sid=None):
    """Refuse when a live lane-fast session in existing, other than exclude_sid, holds repo's Fast lane. A launch calls
    it from before_create, so the list cannot change before the new session starts."""
    for s in existing:
        if s.get('dead') or s.get('kind') != 'lane-fast' or s.get('repo') != repo or s['id'] == exclude_sid:
            continue
        raise _term_grants._term_refuse(
            f"Fast lane for {repo} already has an active session ({s['id']})",
            409, 'pane-busy',
        )


def term_create_lane_fast(repo, cli, owner, *, mode=None, model=None, effort=None, exclude_sid=None):
    """Validate cli, model, effort, and repo, verify repo's Fast lane worktree via conveyor/lib/lane.sh, and start the
    selected CLI (claude, codex, opencode, antigravity, or shell-local) inside conveyor-term tmux. The POST handler
    validates mode, model, and effort once (and refuses them on shell-local). exclude_sid is the live Fast lane
    session that a handoff replaces; any other one refuses the start."""
    refuse = _term_grants._term_refuse
    mode_mod = _term_foreman._term_mode_mod()
    if not (isinstance(cli, str) and cli in TERM_LANE_FAST_CLIS):
        raise refuse(
            'Invalid Fast lane CLI: expected claude, codex, opencode, antigravity, or shell-local.',
            400, 'bad-body',
        )
    main_real, lane_real = _term_resolve_fast_lane(repo, copy_cli=cli)
    raw_agy = _term_foreman.term_validate_model(repo, cli, model, main_real, _term_foreman._term_host_meta(), effort=effort)
    label_cli = 'shell' if cli == 'shell-local' else cli
    label = f'{repo} fast lane ({label_cli})'
    env_args = _term_lane_env_args(main_real)
    extra_options = (('@conveyor_cli', cli),)
    extra_fields = {'cli': cli, **_project_checkout.trust_fields(cli, main_real)}
    conveyor_sh = _term_foreman._term_foreman_script()
    if conveyor_sh is None:
        raise refuse('conveyor.sh not found: run /conveyor-belt:setup.', 503, 'service-unavailable')
    check = shlex.join([*env_args, *_term_foreman.term_board_env(cli), 'bash', conveyor_sh, 'lane', 'fast', 'check', '--cli', cli])
    if cli == 'shell-local':
        create = _term_create_mod()
        command = create.term_prepend_path_cmd(create.term_engine_bin_dir(main_real), env_args=env_args)
    else:
        perm_mode = mode_mod.TERM_DEFAULT_MODE if mode is None else mode
        binary = 'agy' if cli == 'antigravity' else cli
        model_args = _term_fast_model_effort_args(cli, model, effort, raw_agy)
        argv = [binary, *model_args, *mode_mod.cli_mode_args(cli, perm_mode)]
        command = shlex.join([*env_args, *term_cli_command(cli, argv)])
        extra_options = (('@conveyor_cli', cli), ('@conveyor_mode', perm_mode))
        extra_fields['mode'] = perm_mode
        if model:
            extra_options += (('@conveyor_model', model),)
            extra_fields['model'] = model
        if effort:
            extra_options += (('@conveyor_effort', effort),)
            extra_fields['effort'] = effort
    # Keep the refusal visible even when the check finishes before the Board attaches.
    command = f'{check} || {{ echo "Press Enter to close."; read -r reply; exit 1; }}; exec {command}'
    return _term._term_create_session(
        kind='lane-fast',
        repo=repo,
        label=label,
        owner=owner,
        cwd=lane_real,
        command=command,
        extra_options=extra_options,
        before_create=lambda existing: check_fast_lane_free_in(existing, repo, exclude_sid),
        extra_fields=extra_fields,
        engine_main=main_real,
    )


def _term_research_facts_mod():
    conveyor_dir = os.path.join(_control.PLUGIN_ROOT, 'conveyor')
    if conveyor_dir not in sys.path:
        sys.path.insert(0, conveyor_dir)
    from pylib.snapshot import facts
    return facts


def _term_create_mod():
    import dashboard_server_term_create
    return dashboard_server_term_create


def _term_research_exec_flags(cli, model, effort, raw_agy):
    """Resolve (model_flag, effort_flag) for lane research create/exec."""
    if cli == 'opencode':
        return model, (effort or None)
    return _term_foreman.term_resolve_model_effort(cli, model, effort, raw_agy)


def _term_research_folder(raw_host, host_path, main_real, repo):
    """Return (folder_path, registered) matching conveyor/lanes/research.sh worktree resolution."""
    wt = _term_research_facts_mod().research_worktree(host_path, main_real, os.environ.get('HOME', ''), repo=repo) if host_path else ''
    if wt:
        return wt, True
    lanes = raw_host.get('lanes') if isinstance(raw_host, dict) else None
    res = lanes.get('research') if isinstance(lanes, dict) else None
    top_wt = res.get('worktree') if isinstance(res, dict) else None
    if isinstance(top_wt, str) and top_wt and '\0' not in top_wt:
        return _term_foreman._term_expand_tilde(top_wt), True
    return f'{main_real}-research', False


def _term_research_defaults(models, efforts):
    """Return (default_cli, default_model, default_effort) from conveyor/lib/control-defaults.json defaults.research."""
    cfg = _term_foreman._term_read_json_nofollow(
        os.path.join(_control.PLUGIN_ROOT, 'conveyor', 'lib', 'control-defaults.json'),
    )
    defaults = cfg.get('defaults') if isinstance(cfg, dict) else None
    res_def = defaults.get('research') if isinstance(defaults, dict) else None
    raw_model = res_def.get('model') if isinstance(res_def, dict) and isinstance(res_def.get('model'), str) else ''
    raw_effort = res_def.get('effort') if isinstance(res_def, dict) and isinstance(res_def.get('effort'), str) else ''
    claude_models = models.get('claude', [])
    def_model = raw_model if raw_model in claude_models else (claude_models[0] if claude_models else '')
    model_efforts = efforts.get('claude', {}).get(def_model, []) if def_model else []
    def_effort = raw_effort if raw_effort in model_efforts else (model_efforts[0] if model_efforts else '')
    return 'claude', def_model, def_effort


def _term_research_error_msg(repo, err):
    if err == 'invalid-host':
        return (
            f'lanes.research in conveyor/host.json for {repo} is invalid. '
            'Fix records[].lanes.research (cli: claude, codex, opencode, or antigravity).'
        )
    if err == 'invalid-pack':
        return (
            f'lanes.research in .conveyor/project.json for {repo} is invalid. '
            'Set lanes.research.cli to claude, codex, opencode, or antigravity.'
        )
    return (
        f'Research lane for {repo} is not configured in .conveyor/project.json. '
        'Set lanes.research and run conveyor.sh lane research create.'
    )


def _term_read_research(main_real, repo=None):
    """Read effective lanes.research dict (host record first, falling back to main_real/.conveyor/project.json).
    Returns (research_dict, None) when configured, or (None, 'missing' | 'invalid-host' | 'invalid-pack')."""
    pack = _term_foreman._term_read_json_nofollow(os.path.join(main_real, '.conveyor', 'project.json'))
    try:
        raw_host = _control.host_file()
    except ValueError:
        raw_host = {}
    return _term_research_facts_mod().read_research_lane(raw_host, pack, main=main_real, repo=repo)


def _term_read_research_cli(main_real, repo=None):
    """Read effective lanes.research.cli (default 'claude') from host record or main_real/.conveyor/project.json.
    Returns (cli, None) when configured and valid, or (None, 'missing' | 'invalid-host' | 'invalid-pack')."""
    research, err = _term_read_research(main_real, repo=repo)
    if err is not None:
        return None, err
    return research.get('cli', 'claude'), None


def _term_read_research_model(main_real, repo=None):
    """Read effective lanes.research.model string from host record or main_real/.conveyor/project.json, folding Antigravity effort suffixes."""
    research, err = _term_read_research(main_real, repo=repo)
    if err is not None:
        return None
    raw_model = research.get('model')
    if isinstance(raw_model, str) and _term_foreman._term_seats_mod().MODEL.fullmatch(raw_model):
        raw_cli = research.get('cli')
        if raw_cli == 'antigravity':
            return _term_foreman.term_fold_agy_model(raw_model) or raw_model
        return raw_model
    return None


def _term_local_repo_checkouts():
    """Return (meta, [(repo, main_real), ...]) for owned local main checkouts without running SSH.
    Delegates local and remote-SSH checkout resolution to conveyor/pylib/local_checkout.py."""
    lc = _term_foreman._term_local_checkout_mod()
    try:
        meta = _term_foreman._term_host_meta()
    except ValueError:
        return None, []
    host_cfg = meta['raw']
    recs = _term_foreman._term_host_records(meta)
    recs_by_repo = {r.get('repo'): r for r in recs if isinstance(r, dict)}
    remote = lc.is_remote_host(host_cfg)
    fb = _control.board_main() if remote else None
    out = []
    for repo in sorted(meta['recordsMap']):
        wt_mains = lc.lane_worktree_mains(recs_by_repo.get(repo)) if remote else []
        # local_checkout() reads the lanes' checkouts too, and takes only the saved repository's.
        if wt_mains and lc.cached_identity(meta['target'], repo, meta['recordsMap'][repo]) is None:
            main_real = wt_mains[0]
        else:
            main_real = lc.local_checkout(repo, recs, host_cfg, fallback_main=fb)
        if main_real is not None:
            out.append((repo, main_real))
    return meta, out


def term_research_clis():
    """Return {repo: cli} for owned local main checkouts with a valid lanes.research in host file or pack."""
    _, checkouts = _term_local_repo_checkouts()
    out = {}
    for repo, main_real in checkouts:
        cli, err = _term_read_research_cli(main_real, repo=repo)
        if err is None:
            out[repo] = cli
    return out


def term_research_models():
    """Return {repo: model} for owned local main checkouts with a valid lanes.research.model in host file or pack."""
    _, checkouts = _term_local_repo_checkouts()
    out = {}
    for repo, main_real in checkouts:
        model = _term_read_research_model(main_real, repo=repo)
        if model is not None:
            out[repo] = model
    return out


def term_research_setup():
    """Return {repo: state} for repos without a valid configured Research lane (without probing remote main)."""
    meta, checkouts = _term_local_repo_checkouts()
    if meta is None:
        return {}
    by_repo = dict(checkouts)
    remote = _term_foreman._term_is_remote(meta)
    try:
        raw_host = _control.host_file()
        host_path = _control.host_path()
    except ValueError:
        raw_host, host_path = {}, ''

    def choices(main_real, repo):
        folder, registered = _term_research_folder(raw_host, host_path, main_real, repo)
        models, efforts, _ = _term_foreman.term_cli_catalog(main_real, meta)
        def_cli, def_model, def_effort = _term_research_defaults(models, efforts)
        return {
            'folder': folder,
            'registered': registered,
            'defaultCli': def_cli,
            'defaultModel': def_model,
            'defaultEffort': def_effort,
        }

    out = {}
    for repo in sorted(meta['recordsMap']):
        main_real = by_repo.get(repo)
        if main_real is None and remote:
            # Setup copies the project beside the Board's checkout first.
            out[repo] = {
                'status': 'no-checkout',
                'copy': True,
                'error': f'{repo} has no main checkout on this machine.',
                **choices(_project_checkout.copy_path(repo, _control.board_main()), repo),
            }
            continue
        if main_real is None:
            out[repo] = {
                'status': 'no-checkout',
                'error': f'{repo} has no main checkout on this machine. Set up the Research lane on the machine that has its checkout.',
            }
            continue
        _, err = _term_read_research_cli(main_real, repo=repo)
        if err is None:
            continue
        if err in ('invalid-host', 'invalid-pack'):
            out[repo] = {
                'status': err,
                'error': _term_research_error_msg(repo, err),
            }
            continue
        out[repo] = {'status': 'setup', **choices(main_real, repo)}
    return out


def term_repo_catalog():
    """Return (models_by_repo, efforts_by_cli) from clis.json and efforts.json: for owned checkouts, or with a remote
    build host for every project from the Board's own report, also before its checkout is here."""
    meta, checkouts = _term_local_repo_checkouts()
    if meta is None:
        return {}, {}
    if _term_foreman._term_is_remote(meta):
        models, efforts, _ = _term_foreman.term_cli_catalog(None, meta)
        return dict.fromkeys(meta['recordsMap'], models), efforts
    models_out = {}
    efforts_out = {}
    for repo, main_real in checkouts:
        models, efforts, _ = _term_foreman.term_cli_catalog(main_real, meta)
        models_out[repo] = models
        for cli, by_model in efforts.items():
            dst = efforts_out.setdefault(cli, {})
            for model, effs in by_model.items():
                if model not in dst:
                    dst[model] = effs
    return models_out, efforts_out


def term_create_lane_research(repo, cli, owner, *, mode='auto', model=None, effort=None):
    """Validate cli, model, effort, and repo, verify repo's detached Research lane worktree and lanes.research config,
    and launch exclusively through `conveyor.sh lane research exec --cli <cli> [--model <m>] [--effort <e>] --mode
    <mode>` so all research guards and env stay intact. The POST handler validates mode, model, and effort once."""
    refuse = _term_grants._term_refuse
    if not (isinstance(cli, str) and cli in TERM_LANE_RESEARCH_CLIS):
        raise refuse(
            'Invalid Research lane CLI: expected claude, codex, opencode, or antigravity.',
            400, 'bad-body',
        )
    main_real, lane_real = _term_resolve_research_lane(repo, cli, model, effort)
    meta = _term_foreman._term_host_meta()
    raw_agy = _term_foreman.term_validate_model(repo, cli, model, main_real, meta, effort=effort)
    conveyor_sh = _term_foreman._term_foreman_script()
    if conveyor_sh is None:
        raise refuse('conveyor.sh not found: run /conveyor-belt:setup.', 503, 'service-unavailable')
    _, cli_err = _term_read_research_cli(main_real, repo=repo)
    if cli_err is not None:
        raise refuse(_term_research_error_msg(repo, cli_err), 409, 'invalid-repo')
    label = f'{repo} research lane ({cli})'
    exec_args = ['lane', 'research', 'exec', '--cli', cli]
    extra_options = (('@conveyor_cli', cli), ('@conveyor_mode', mode))
    extra_fields = {'cli': cli, 'mode': mode, **_project_checkout.trust_fields(cli, main_real)}
    if model:
        m_flag, e_flag = _term_research_exec_flags(cli, model, effort, raw_agy)
        exec_args.extend(['--model', m_flag])
        if e_flag:
            exec_args.extend(['--effort', e_flag])
        extra_options += (('@conveyor_model', model),)
        extra_fields['model'] = model
        if effort:
            extra_options += (('@conveyor_effort', effort),)
            extra_fields['effort'] = effort
    elif _term_foreman._term_is_remote(meta):
        exec_args.append('--default-model')
    exec_args.extend(['--mode', mode])
    command = shlex.join([*_term_lane_env_args(main_real), *_term_foreman.term_board_env(cli), 'bash', conveyor_sh, *exec_args])
    return _term._term_create_session(
        kind='lane-research',
        repo=repo,
        label=label,
        owner=owner,
        cwd=lane_real,
        command=command,
        extra_options=extra_options,
        extra_fields=extra_fields,
        engine_main=main_real,
    )


_RESEARCH_DIRTY_RE = re.compile(
    r"^conveyor: the research lane's worktree (.+) is on (\S+) with ([1-9][0-9]*) changed (file|files); "
    r"commit or drop them, or run create with --new-folder$",
)


def _parse_research_dirty(line, expected_folder=None):
    """Parse research.sh dirty-branch refusal line into {'folder', 'branch', 'changedFiles'}, or None."""
    if not isinstance(line, str) or not line:
        return None
    m = _RESEARCH_DIRTY_RE.fullmatch(line)
    if not m:
        return None
    folder, branch, count_s, noun = m.groups()
    count = int(count_s)
    if noun != ('file' if count == 1 else 'files'):
        return None
    if expected_folder and folder != expected_folder:
        return None
    return {'folder': folder, 'branch': branch, 'changedFiles': count}


def parse_research_setup_body(body):
    """Validate POST /api/terms/research/setup body strictly. Returns (parsed_dict, err_msg)."""
    if not isinstance(body, dict):
        return None, None
    keys = set(body)
    if not ({'repo', 'cli', 'model'} <= keys <= {'repo', 'cli', 'model', 'effort', 'newFolder'}):
        return None, None
    repo, cli = body.get('repo'), body.get('cli')
    if not (isinstance(repo, str) and bool(_base.REPO.fullmatch(repo))):
        return None, None
    if not (isinstance(cli, str) and cli in TERM_LANE_RESEARCH_CLIS):
        return None, 'Invalid Research lane CLI: expected claude, codex, opencode, or antigravity.'
    tc = _term_create_mod()
    model_ok, model = tc._parse_model(body)
    if not model_ok:
        return None, RESEARCH_MODEL_NEEDED
    effort_ok, effort = tc._parse_effort(body)
    if not effort_ok:
        return None, 'Select a valid effort for the Research lane.'
    new_folder = body.get('newFolder', False)
    if not isinstance(new_folder, bool):
        return None, 'Invalid newFolder value: expected a boolean.'
    return {'repo': repo, 'cli': cli, 'model': model, 'effort': effort, 'newFolder': new_folder}, None


def _term_lane_create_env(main_real):
    env = dict(os.environ)
    for name in _TERM_LANE_UNSET_ENV:
        env.pop(name, None)
    env['CONVEYOR_MAIN'] = main_real
    bin_dir = _term_create_mod().term_engine_bin_dir(main_real)
    if bin_dir:
        cur = env.get('PATH', '')
        env['PATH'] = f'{bin_dir}:{cur}' if cur else bin_dir
    return env


def _term_write_ndjson(handler, payload):
    raw = (json.dumps(payload, separators=(',', ':')) + '\n').encode('utf-8')
    handler.wfile.write(raw)
    handler.wfile.flush()


def _term_try_ndjson(handler, client_gone, payload):
    if client_gone:
        return True
    try:
        _term_write_ndjson(handler, payload)
    except OSError:
        return True
    return False


def _term_stream_research_create(handler, argv, env, timeout=TERM_RESEARCH_SETUP_TIMEOUT):
    # Spawn before sending 200 headers so an OSError from Popen still returns a clean 503 reply.
    proc = subprocess.Popen(
        argv,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        encoding='utf-8',
        errors='replace',
        start_new_session=True,
        env=env,
    )
    handler.send_response(200)
    handler.send_header('Content-Type', 'application/x-ndjson; charset=utf-8')
    handler.send_header('Cache-Control', 'no-store')
    handler.send_header('X-Content-Type-Options', 'nosniff')
    handler.send_header('Connection', 'close')
    handler.end_headers()
    handler.close_connection = True
    timed_out = False
    last_line = ''
    client_gone = False
    with proc:
        def _kill():
            nonlocal timed_out
            timed_out = True
            try:
                os.killpg(proc.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass

        timer = threading.Timer(timeout, _kill)
        timer.daemon = True
        timer.start()
        try:
            assert proc.stdout is not None
            for raw_line in proc.stdout:
                line = raw_line.rstrip('\r\n').split('\r')[-1].strip()
                if not line:
                    continue
                last_line = line
                client_gone = _term_try_ndjson(handler, client_gone, {'type': 'progress', 'line': line})
            rc = proc.wait()
        finally:
            timer.cancel()
    return timed_out, rc, last_line, client_gone


def _term_prepare_research_setup(repo, cli, model, effort, new_folder=False):
    """Validate checkout, config state, model/effort, and conveyor.sh path under the research setup lock."""
    refuse = _term_grants._term_refuse
    raw_host, host_json, main_real, remote = _term_resolve_host_main(repo, copy=True, cli=cli)
    # No model is CLI default, which the menu has only with a remote build host.
    if not model and not remote:
        raise refuse(RESEARCH_MODEL_NEEDED, 400, 'bad-body')
    _, cli_err = _term_read_research_cli(main_real, repo=repo)
    folder, _ = _term_research_folder(raw_host, host_json, main_real, repo)
    # A copied project can name its lane, but the lane's folder is not made yet.
    if cli_err is None and not (remote and not os.path.lexists(folder)):
        raise refuse(f'Research lane for {repo} is already configured.', 409, 'already-configured')
    if cli_err in ('invalid-host', 'invalid-pack'):
        raise refuse(_term_research_error_msg(repo, cli_err), 409, 'invalid-repo')
    if not new_folder:
        _term_check_lane_path(folder, repo, 'Research lane')
    raw_agy = _term_foreman.term_validate_model(
        repo, cli, model, main_real, _term_foreman._term_host_meta(), effort=effort,
    )
    conveyor_sh = _term_foreman._term_foreman_script()
    if conveyor_sh is None:
        raise refuse('conveyor.sh not found: run /conveyor-belt:setup.', 503, 'service-unavailable')
    argv = ['bash', conveyor_sh, 'lane', 'research', 'create', *_term_research_create_args(cli, model, effort, raw_agy)]
    if new_folder:
        argv.append('--new-folder')
    return main_real, folder, argv


def _term_finish_research_setup(handler, user, grant, repo, parsed, more, outcome, main_real, folder):
    """Audit and emit the terminal NDJSON event for handle_research_setup()."""
    timed_out, rc, last_line, client_gone = outcome
    if timed_out:
        status, reason, msg = 504, 'timeout', 'Research lane setup timed out.'
    elif rc != 0:
        dirty = None if parsed['newFolder'] else _parse_research_dirty(last_line, folder)
        if dirty is not None:
            handler._term_audit('term-research-setup', user, grant['user'], result='refused',
                                status=409, reason='dirty-branch', repo=repo, **more)
            _term_try_ndjson(handler, client_gone, {
                'type': 'dirty',
                'folder': dirty['folder'],
                'branch': dirty['branch'],
                'changedFiles': dirty['changedFiles'],
                'error': last_line,
            })
            return
        status, reason, msg = 409, 'setup-failed', last_line or 'Research lane setup failed.'
    elif _term_read_research_cli(main_real, repo=repo)[1] is not None:
        status, reason, msg = 409, 'setup-failed', last_line or f'Research lane setup for {repo} did not save a configuration.'
    else:
        handler._term_audit('term-research-setup', user, grant['user'], result='ok', mode=grant['mode'], repo=repo, **more)
        _term_try_ndjson(handler, client_gone, {
            'type': 'done', 'repo': repo, 'cli': parsed['cli'],
            **({'model': parsed['model']} if parsed['model'] else {}),
            **({'effort': parsed['effort']} if parsed['effort'] else {}),
        })
        return
    handler._term_audit('term-research-setup', user, grant['user'], result='refused', status=status, reason=reason, repo=repo, **more)
    _term_try_ndjson(handler, client_gone, {'type': 'error', 'error': msg})


def handle_research_setup(handler, user, store, max_bytes):
    """Validate, authorize, lock, and stream `conveyor.sh lane research create` as NDJSON."""
    body = handler._term_read_json(max_bytes, 'term-research-setup', user)
    if body is None:
        return None
    parsed, err_msg = parse_research_setup_body(body)
    if parsed is None:
        handler._term_audit('term-research-setup', user, result='refused', status=400, reason='bad-body')
        return handler.reply(400, err_msg) if err_msg else handler.send_error(400)
    repo, cli, model, effort, new_folder = (
        parsed['repo'], parsed['cli'], parsed['model'], parsed['effort'], parsed['newFolder'],
    )
    more = {
        'cli': cli,
        **({'model': model} if model else {}),
        **({'effort': effort} if effort else {}),
        **({'newFolder': True} if new_folder else {}),
    }
    try:
        _, grant = _term_grants.term_require_grant(
            handler.headers.get('Cookie', ''),
            peer_ip=handler.client_address[0],
            host=handler.headers.get('Host', ''),
            server_port=handler.server.server_address[1],
            origin=handler.headers.get('Origin'),
            store=store,
        )
    except _auth.Refused as e:
        reason = getattr(e, 'reason', None) or 'refused'
        handler._term_audit('term-research-setup', user, '-', result='refused', status=e.code, reason=reason, repo=repo, **more)
        return handler.reply(e.code, str(e))
    with _TERM_RESEARCH_SETUP_LOCK:
        try:
            main_real, folder, argv = _term_prepare_research_setup(repo, cli, model, effort, new_folder=new_folder)
        except _auth.Refused as e:
            reason = getattr(e, 'reason', None) or 'refused'
            handler._term_audit('term-research-setup', user, grant['user'], result='refused', status=e.code, reason=reason, repo=repo, **more)
            return handler.reply(e.code, str(e))
        try:
            outcome = _term_stream_research_create(handler, argv, _term_lane_create_env(main_real))
        except OSError as e:
            handler._term_audit('term-research-setup', user, grant['user'], result='refused', status=503,
                                reason='service-unavailable', repo=repo, **more)
            return handler.reply(503, f'Could not run conveyor.sh lane research create: {e}')
        _term_finish_research_setup(handler, user, grant, repo, parsed, more, outcome, main_real, folder)
    return None


TERM_LANE_LAUNCHERS = {
    'lane-fast': (TERM_LANE_FAST_CLIS, term_create_lane_fast),
    'lane-research': (TERM_LANE_RESEARCH_CLIS, term_create_lane_research),
}

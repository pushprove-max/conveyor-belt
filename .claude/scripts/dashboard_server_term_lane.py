# SPDX-License-Identifier: Apache-2.0
# A part of dashboard_server.py, run in its namespace (run_part()) after dashboard_server_term_foreman.py and before
# dashboard_server_term_ws.py, not a module of its own: typed Fast lane (POST /api/terms {kind: 'lane-fast', repo, cli})
# and Research lane (POST /api/terms {kind: 'lane-research', repo, cli}) launchers. Reuses conveyor/lib/lane.sh
# (unmodified) for Fast lane checks, verifies detached linked worktrees for Research lanes, and launches Research lanes
# exclusively through `conveyor.sh lane research exec --cli <cli>` so research guards stay intact.
import os
import shlex
import stat
import subprocess

TERM_LANE_FAST_CLIS = globals()['TERM_FOREMAN_CLIS'] | frozenset({'shell-local'})
TERM_LANE_RESEARCH_CLIS = globals()['TERM_FOREMAN_CLIS']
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
    'if [ -n "$explicit" ]; then\n'
    '  LANE=$explicit\n'
    '  lanepath() { return 0; }\n'
    'fi\n'
    'lanefind || exit 2\n'
    'gd=$(git -C "$LANE" rev-parse --path-format=absolute --git-dir 2>/dev/null) || exit 2\n'
    'gcd=$(git -C "$LANE" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || exit 2\n'
    'if [ "$gd" = "$gcd" ]; then\n'
    '  echo "conveyor: main checkout is not a linked fast lane worktree" >&2\n'
    '  exit 4\n'
    'fi\n'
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
    g = globals()
    refuse = g['_term_refuse']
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
    return g['_term_expand_tilde'](wt)


def _term_check_lane_dir(path, repo, lane_label='Fast lane', create_cmd='conveyor.sh lane fast create'):
    """Verify path is an existing, non-symlink directory owned by this user (without following a symlink)."""
    g = globals()
    refuse = g['_term_refuse']
    if not (isinstance(path, str) and os.path.isabs(path) and not g['CONTROL_CHAR'].search(path)):
        raise refuse(f'{lane_label} path for {repo} in conveyor/host.json is invalid.', 409, 'invalid-repo')
    clean = _term_clean_abs_dir(path)
    if '..' in clean.split('/'):
        raise refuse(f'{lane_label} path for {repo} in conveyor/host.json cannot contain "..".', 409, 'invalid-repo')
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
    g = globals()
    refuse = g['_term_refuse']
    try:
        return g['run_script'](['bash', '-c', script, '_', *args], g['TERM_FOREMAN_TIMEOUT'], stdin='')
    except subprocess.TimeoutExpired:
        raise refuse(f'{lane_label} verification timed out.', 504, 'service-unavailable') from None
    except OSError as e:
        raise refuse(f'Could not run {lane_label} checks: {e}', 503, 'service-unavailable') from None


def _term_default_fast_lane_path(lane_sh, main_real, host_json, repo):
    refuse = globals()['_term_refuse']
    path_run = _term_run_lane_script(_TERM_LANE_PATH_SCRIPT, [lane_sh, main_real, host_json])
    if path_run.returncode == 3:
        raise refuse('Could not load Fast lane checks.', 503, 'service-unavailable')
    candidate = (path_run.stdout.strip().splitlines() or [''])[-1].strip()
    if path_run.returncode != 0 or not candidate:
        raise refuse(f'Could not find Fast lane path for {repo} in conveyor/host.json.', 409, 'invalid-repo')
    return candidate


def _term_verify_fast_lane_worktree(lane_sh, main_real, host_json, clean, explicit, repo):
    refuse = globals()['_term_refuse']
    find_run = _term_run_lane_script(
        _TERM_LANE_FIND_SCRIPT,
        [lane_sh, main_real, host_json, clean if explicit is not None else ''],
    )
    if find_run.returncode == 3:
        raise refuse('Could not load Fast lane checks.', 503, 'service-unavailable')
    if find_run.returncode == 4:
        raise refuse(f'Fast lane folder for {repo} is the main checkout, not a linked worktree.', 409, 'invalid-repo')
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


def _term_lane_worktree_mains(raw_host, repo, lane_keys=('research', 'fast')):
    """Resolve owned local main checkouts from recorded non-symlink, user-owned lane worktrees via git-common-dir."""
    g = globals()
    me = os.getuid()
    out = []
    for lane_key in lane_keys:
        try:
            wt = _term_lane_override(raw_host, repo, lane_key, 'Lane')
        except g['Refused']:
            continue
        clean = _term_clean_abs_dir(wt)
        if not clean or not os.path.isabs(clean) or g['CONTROL_CHAR'].search(clean) or '..' in clean.split('/'):
            continue
        try:
            st = os.lstat(clean)
        except OSError:
            continue
        if not stat.S_ISDIR(st.st_mode) or st.st_uid != me:
            continue
        wt_main = g['_term_git_common_main'](clean)
        if wt_main is None:
            continue
        real = g['_term_dir_owned_by_me'](wt_main)
        if real is not None and real not in out:
            out.append(real)
    return out


def _term_resolve_host_main(repo):
    g = globals()
    refuse = g['_term_refuse']
    try:
        meta = g['_term_host_meta']()
        raw_host = g['host_file']()
        host_json = g['host_path']()
    except ValueError as e:
        raise refuse(str(e), 503, 'invalid-repo') from None
    if repo not in meta['recordsMap']:
        raise refuse(f'No project named {repo} is in conveyor/host.json.', 409, 'invalid-repo')
    primary_main = meta['recordsMap'][repo]
    main_real = g['_term_dir_owned_by_me'](_term_clean_abs_dir(primary_main))
    if main_real is None and meta['target']:
        main_real, _ = g['_term_match_remote_checkout'](
            repo,
            primary_main,
            meta,
            extra_cands=lambda: _term_lane_worktree_mains(raw_host, repo),
        )
    if main_real is None:
        raise refuse(
            f'Local checkout for {repo} is missing, a symlink, or not owned by this user.',
            409, 'invalid-repo',
        )
    return raw_host, host_json, main_real


def _term_resolve_fast_lane(repo):
    """Look up repo's Fast lane worktree from local host config and verify it with conveyor/lib/lane.sh."""
    lane_sh = os.path.join(globals()['PLUGIN_ROOT'], 'conveyor', 'lib', 'lane.sh')
    if not os.path.isfile(lane_sh):
        raise globals()['_term_refuse']('conveyor/lib/lane.sh not found: run /conveyor-belt:setup.', 503, 'service-unavailable')
    raw_host, host_json, main_real = _term_resolve_host_main(repo)
    explicit = _term_lane_override(raw_host, repo, 'fast', 'Fast lane')
    candidate = explicit if explicit is not None else _term_default_fast_lane_path(lane_sh, main_real, host_json, repo)
    clean = _term_check_lane_dir(candidate, repo)
    return main_real, _term_verify_fast_lane_worktree(lane_sh, main_real, host_json, clean, explicit, repo)


def _term_verify_research_lane_worktree(main_real, clean, repo):
    refuse = globals()['_term_refuse']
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


def _term_resolve_research_lane(repo):
    """Look up repo's Research lane worktree from local host config and verify it as a detached linked worktree."""
    raw_host, _, main_real = _term_resolve_host_main(repo)
    explicit = _term_lane_override(raw_host, repo, 'research', 'Research lane')
    candidate = explicit if explicit is not None else f'{main_real}-research'
    clean = _term_check_lane_dir(
        candidate, repo, lane_label='Research lane', create_cmd='conveyor.sh lane research create',
    )
    return main_real, _term_verify_research_lane_worktree(main_real, clean, repo)


def term_create_lane_fast(repo, cli, owner):
    """Validate cli and repo, verify repo's Fast lane worktree via conveyor/lib/lane.sh, and start the selected CLI
    (claude, codex, opencode, antigravity, or shell-local) inside conveyor-term tmux."""
    g = globals()
    refuse = g['_term_refuse']
    if not (isinstance(cli, str) and cli in TERM_LANE_FAST_CLIS):
        raise refuse(
            'Invalid Fast lane CLI: expected claude, codex, opencode, antigravity, or shell-local.',
            400, 'bad-body',
        )
    main_real, lane_real = _term_resolve_fast_lane(repo)
    label_cli = 'shell' if cli == 'shell-local' else cli
    label = f'{repo} fast lane ({label_cli})'
    env_args = _term_lane_env_args(main_real)
    if cli == 'shell-local':
        command = shlex.join([*env_args, 'sh', '-c', 'exec "${SHELL:-/bin/sh}" -l'])
    else:
        command = shlex.join([*env_args, 'agy' if cli == 'antigravity' else cli])
    return g['_term_create_session'](
        kind='lane-fast',
        repo=repo,
        label=label,
        owner=owner,
        cwd=lane_real,
        command=command,
        extra_options=(('@conveyor_cli', cli),),
        extra_fields={'cli': cli},
    )


def _term_read_research_cli(main_real):
    """Read lanes.research.cli (default 'claude') from main_real/.conveyor/project.json.
    Returns (cli, None) when configured and valid, or (None, 'missing' | 'invalid')."""
    pack = globals()['_term_read_json_nofollow'](os.path.join(main_real, '.conveyor', 'project.json'))
    if not isinstance(pack, dict):
        return None, 'missing'
    lanes = pack.get('lanes')
    if lanes is None:
        return None, 'missing'
    if not isinstance(lanes, dict):
        return None, 'invalid'
    research = lanes.get('research')
    if research is None:
        return None, 'missing'
    if not isinstance(research, dict):
        return None, 'invalid'
    raw_cli = research.get('cli')
    lane_cli = 'claude' if raw_cli is None else raw_cli
    if not (isinstance(lane_cli, str) and lane_cli in TERM_LANE_RESEARCH_CLIS):
        return None, 'invalid'
    return lane_cli, None


def term_research_clis():
    """Return {repo: cli} for owned local main checkouts whose .conveyor/project.json sets a valid lanes.research.
    On SSH build-host setups, resolves local checkouts without SSH via recorded lane worktrees or unambiguous
    remote-name matches."""
    g = globals()
    try:
        meta = g['_term_host_meta']()
    except ValueError:
        return {}
    raw_host = {}
    if meta['target']:
        try:
            raw_host = g['host_file']()
        except ValueError:
            raw_host = {}
    out = {}
    for repo, main in sorted(meta['recordsMap'].items()):
        main_real = g['_term_dir_owned_by_me'](_term_clean_abs_dir(main))
        if main_real is None and meta['target']:
            mains = _term_lane_worktree_mains(raw_host, repo, ('research', 'fast'))
            main_real = mains[0] if mains else g['_term_local_remote_checkout'](repo, main, meta)
        if main_real is None:
            continue
        cli, err = _term_read_research_cli(main_real)
        if err is None:
            out[repo] = cli
    return out


def term_create_lane_research(repo, cli, owner):
    """Validate cli and repo, verify repo's detached Research lane worktree and pack CLI, and launch exclusively
    through `conveyor.sh lane research exec --cli <cli>` so all research guards and env stay intact."""
    g = globals()
    refuse = g['_term_refuse']
    if not (isinstance(cli, str) and cli in TERM_LANE_RESEARCH_CLIS):
        raise refuse(
            'Invalid Research lane CLI: expected claude, codex, opencode, or antigravity.',
            400, 'bad-body',
        )
    main_real, lane_real = _term_resolve_research_lane(repo)
    conveyor_sh = g['_term_foreman_script'](main_real)
    if conveyor_sh is None:
        raise refuse('conveyor.sh not found: run /conveyor-belt:setup.', 503, 'service-unavailable')
    pack_cli, cli_err = _term_read_research_cli(main_real)
    if cli_err == 'missing':
        raise refuse(
            f'Research lane for {repo} is not configured in .conveyor/project.json. '
            'Set lanes.research and run conveyor.sh lane research create.',
            409, 'invalid-repo',
        )
    if cli_err == 'invalid':
        raise refuse(
            f'lanes.research in .conveyor/project.json for {repo} is invalid. '
            'Set lanes.research.cli to claude, codex, opencode, or antigravity.',
            409, 'invalid-repo',
        )
    if cli != pack_cli:
        raise refuse(
            f'Research lane for {repo} is set to {pack_cli} in .conveyor/project.json, not {cli}. '
            f'Select {pack_cli} or update lanes.research.',
            409, 'invalid-repo',
        )
    label = f'{repo} research lane ({cli})'
    command = shlex.join([*_term_lane_env_args(main_real), 'bash', conveyor_sh, 'lane', 'research', 'exec', '--cli', cli])
    return g['_term_create_session'](
        kind='lane-research',
        repo=repo,
        label=label,
        owner=owner,
        cwd=lane_real,
        command=command,
        extra_options=(('@conveyor_cli', cli),),
        extra_fields={'cli': cli},
    )


TERM_LANE_LAUNCHERS = {
    'lane-fast': (TERM_LANE_FAST_CLIS, term_create_lane_fast),
    'lane-research': (TERM_LANE_RESEARCH_CLIS, term_create_lane_research),
}

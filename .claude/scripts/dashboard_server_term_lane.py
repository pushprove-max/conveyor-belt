# SPDX-License-Identifier: Apache-2.0
# A part of dashboard_server.py, run in its namespace (run_part()) after dashboard_server_term_foreman.py and before
# dashboard_server_term_ws.py, not a module of its own: typed Fast lane launcher (POST /api/terms {kind: 'lane-fast',
# repo, cli}). Reuses conveyor/lib/lane.sh (unmodified) for path resolution (lanepath), linked-worktree containment,
# and branch verification (lanefind), and refuses missing, symlinked, wrong-owner, non-worktree, main-checkout, or
# wrong-branch folders with plain STE80 reasons.
import os
import shlex
import stat
import subprocess

TERM_LANE_FAST_CLIS = globals()['TERM_FOREMAN_CLIS'] | frozenset({'shell-local'})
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


def _term_clean_abs_dir(path):
    if not isinstance(path, str) or not path:
        return None
    return path.rstrip('/') or '/'


def _term_fast_lane_override(raw_host, repo):
    """Return records[].lanes.fast.worktree for repo from host.json with tilde expanded, or None when unset."""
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
        raise refuse(f'Fast lane setting for {repo} in conveyor/host.json is invalid.', 409, 'invalid-repo')
    fast = lanes.get('fast')
    if fast is None:
        return None
    if not isinstance(fast, dict):
        raise refuse(f'Fast lane setting for {repo} in conveyor/host.json is invalid.', 409, 'invalid-repo')
    wt = fast.get('worktree')
    if wt is None or wt == '':
        return None
    if not isinstance(wt, str):
        raise refuse(f'Fast lane path for {repo} in conveyor/host.json is invalid.', 409, 'invalid-repo')
    return g['_term_expand_tilde'](wt)


def _term_check_lane_dir(path, repo):
    """Verify path is an existing, non-symlink directory owned by this user (without following a symlink)."""
    g = globals()
    refuse = g['_term_refuse']
    if not (isinstance(path, str) and os.path.isabs(path) and not g['CONTROL_CHAR'].search(path)):
        raise refuse(f'Fast lane path for {repo} in conveyor/host.json is invalid.', 409, 'invalid-repo')
    clean = _term_clean_abs_dir(path)
    if '..' in clean.split('/'):
        raise refuse(f'Fast lane path for {repo} in conveyor/host.json cannot contain "..".', 409, 'invalid-repo')
    try:
        st = os.lstat(clean)
    except FileNotFoundError:
        raise refuse(
            f'Fast lane worktree for {repo} is missing. Run conveyor.sh lane fast create in its checkout.',
            409, 'invalid-repo',
        ) from None
    except OSError:
        raise refuse(f'Fast lane folder for {repo} cannot be read.', 409, 'invalid-repo') from None
    if stat.S_ISLNK(st.st_mode):
        raise refuse(f'Fast lane folder for {repo} is a symlink, which is not allowed.', 409, 'invalid-repo')
    if not stat.S_ISDIR(st.st_mode):
        raise refuse(
            f'Fast lane path for {repo} is not a folder. Run conveyor.sh lane fast create in its checkout.',
            409, 'invalid-repo',
        )
    me = os.getuid()
    if st.st_uid != me:
        raise refuse(f'Fast lane folder for {repo} is not owned by this user.', 409, 'invalid-repo')
    real = os.path.realpath(clean)
    try:
        rst = os.lstat(real)
    except OSError:
        raise refuse(f'Fast lane folder for {repo} cannot be read.', 409, 'invalid-repo') from None
    if not stat.S_ISDIR(rst.st_mode) or rst.st_uid != me:
        raise refuse(f'Fast lane folder for {repo} is not owned by this user.', 409, 'invalid-repo')
    return clean


def _term_run_lane_script(script, args):
    g = globals()
    refuse = g['_term_refuse']
    try:
        return g['run_script'](['bash', '-c', script, '_', *args], g['TERM_FOREMAN_TIMEOUT'], stdin='')
    except subprocess.TimeoutExpired:
        raise refuse('Fast lane verification timed out.', 504, 'service-unavailable') from None
    except OSError as e:
        raise refuse(f'Could not run Fast lane checks: {e}', 503, 'service-unavailable') from None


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


def _term_resolve_fast_lane(repo):
    """Look up repo's Fast lane worktree from local host config and verify it with conveyor/lib/lane.sh."""
    g = globals()
    refuse = g['_term_refuse']
    lane_sh = os.path.join(g['PLUGIN_ROOT'], 'conveyor', 'lib', 'lane.sh')
    if not os.path.isfile(lane_sh):
        raise refuse('conveyor/lib/lane.sh not found: run /conveyor-belt:setup.', 503, 'service-unavailable')
    try:
        meta = g['_term_host_meta']()
        raw_host = g['host_file']()
        host_json = g['host_path']()
    except ValueError as e:
        raise refuse(str(e), 503, 'invalid-repo') from None
    if repo not in meta['recordsMap']:
        raise refuse(f'No project named {repo} is in conveyor/host.json.', 409, 'invalid-repo')
    main_real = g['_term_dir_owned_by_me'](_term_clean_abs_dir(meta['recordsMap'][repo]))
    if main_real is None:
        raise refuse(
            f'Local checkout for {repo} is missing, a symlink, or not owned by this user.',
            409, 'invalid-repo',
        )
    explicit = _term_fast_lane_override(raw_host, repo)
    candidate = explicit if explicit is not None else _term_default_fast_lane_path(lane_sh, main_real, host_json, repo)
    clean = _term_check_lane_dir(candidate, repo)
    return _term_verify_fast_lane_worktree(lane_sh, main_real, host_json, clean, explicit, repo)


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
    lane_real = _term_resolve_fast_lane(repo)
    label_cli = 'shell' if cli == 'shell-local' else cli
    label = f'{repo} fast lane ({label_cli})'
    command = None if cli == 'shell-local' else shlex.join(['agy' if cli == 'antigravity' else cli])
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

# SPDX-License-Identifier: Apache-2.0
# A part of dashboard_server.py, run in its namespace (run_part()) after dashboard_server_term.py and before
# dashboard_server_term_ws.py, not a module of its own: typed Foreman launcher (POST /api/terms {kind: 'foreman',
# repo, cli}), verified local checkout resolution (directory ownership, main git checkout, exact host/owner/name
# git remote identity, and foreman.groups primary project), external-terminal detection, and GET /api/terms foreman
# status reporting.
import ipaddress
import json
import os
import re
import shlex
import stat
import subprocess
import sys
import urllib.parse

TERM_FOREMAN_CLIS = frozenset({'claude', 'codex', 'opencode', 'antigravity'})
TERM_GIT_SEG_RE = re.compile(r'^[a-z0-9._-]+$')
TERM_GIT_HOST_RE = re.compile(r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)*$')
TERM_GIT_SCHEMES = {'https': 443, 'http': 80, 'ssh': 22, 'git': 9418, 'git+ssh': 22}
TERM_SCP_RE = re.compile(r'^(?:[A-Za-z0-9._-]+@)?([A-Za-z0-9.-]+|\[[0-9A-Fa-f:]+\]):(.+)$')
TERM_FOREMAN_TIMEOUT = 10
_TERM_FOREMAN_RUNNING_CODE = (
    'import sys; '
    'sys.path.insert(0, sys.argv[1]); '
    'from pylib.foreman import common, start; '
    'common.FD = sys.argv[2]; '
    'common.MARK = common.FD + "/session"; '
    'common.PENDING = common.FD + "/pending"; '
    'print("1" if start.running(sys.argv[3]) else "0")'
)


def _term_norm_git_host(raw_host, port=None, default_port=None):
    if not isinstance(raw_host, str) or not raw_host:
        return None
    low = raw_host.strip('[]').lower()
    try:
        ip = ipaddress.ip_address(low)
        host = f'[{ip.compressed}]' if ip.version == 6 else ip.compressed
    except ValueError:
        if not TERM_GIT_HOST_RE.fullmatch(low):
            return None
        host = low
    if port is None or port == default_port:
        return host
    return f'{host}:{port}'


def _term_parse_git_path(raw_path):
    path = raw_path.strip('/')
    if not path or '\\' in path or '?' in path or '#' in path:
        return None
    path = path.removesuffix('.git')
    parts = [p.lower() for p in path.split('/')]
    if len(parts) < 2:
        return None
    if any(not p or p in ('.', '..') or not TERM_GIT_SEG_RE.fullmatch(p) for p in parts):
        return None
    return '/'.join(parts[:-1]), parts[-1]


def term_parse_git_remote(url):
    """Strict allowlist parser for a git remote URL into canonical (host[:port], owner_path, name) in lowercase,
    or None for local paths, file:// URLs, or malformed remotes. Never drops host or owner identity."""
    if not isinstance(url, str):
        return None
    raw = url.strip()
    if not raw or any(ord(c) <= 32 or ord(c) >= 127 for c in raw):
        return None
    if raw.startswith(('/', '.', '~')):
        return None
    if '://' in raw:
        parsed = urllib.parse.urlsplit(raw)
        scheme = parsed.scheme.lower()
        if scheme not in TERM_GIT_SCHEMES or parsed.query or parsed.fragment or '\\' in raw:
            return None
        try:
            port = parsed.port
        except ValueError:
            return None
        host = _term_norm_git_host(parsed.hostname, port=port, default_port=TERM_GIT_SCHEMES[scheme])
        path_pair = _term_parse_git_path(parsed.path)
        if host is None or path_pair is None:
            return None
        return host, path_pair[0], path_pair[1]
    match = TERM_SCP_RE.fullmatch(raw)
    if not match:
        return None
    host = _term_norm_git_host(match.group(1), port=None, default_port=22)
    path_pair = _term_parse_git_path(match.group(2))
    if host is None or path_pair is None:
        return None
    return host, path_pair[0], path_pair[1]


def _term_read_json_nofollow(path):
    try:
        fd = os.open(path, os.O_RDONLY | getattr(os, 'O_NOFOLLOW', 0))
    except OSError:
        return None
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode):
            return None
        with os.fdopen(fd, 'r', encoding='utf-8') as f:
            fd = -1
            return json.load(f)
    except (OSError, ValueError):
        return None
    finally:
        if fd >= 0:
            os.close(fd)


def _term_read_text_nofollow(path, limit=4096):
    try:
        fd = os.open(path, os.O_RDONLY | getattr(os, 'O_NOFOLLOW', 0))
    except OSError:
        return ''
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode):
            return ''
        with os.fdopen(fd, 'r', encoding='utf-8', errors='replace') as f:
            fd = -1
            return f.read(limit)
    except OSError:
        return ''
    finally:
        if fd >= 0:
            os.close(fd)


def _term_expand_tilde(path):
    if isinstance(path, str) and path.startswith('~/'):
        return os.path.join(os.path.expanduser('~'), path[2:])
    return path


def _term_valid_groups(raw_groups):
    if raw_groups is None or raw_groups is False:
        return []
    if not (isinstance(raw_groups, list)
            and all(isinstance(grp, list) and all(isinstance(x, str) for x in grp) for grp in raw_groups)):
        raise ValueError('conveyor/host.json foreman.groups must be lists of strings naming each project once at most')
    flat = [x for grp in raw_groups for x in grp]
    if len(flat) != len(set(flat)):
        raise ValueError('conveyor/host.json foreman.groups must name each project once at most')
    return raw_groups


def _term_host_meta():
    """Read hostfile.sh output plus raw host.json foreman.groups, stateDir, and records[].ledger."""
    g = globals()
    host_data = g['read_host_file'](g['board_main']())
    try:
        raw = g['host_file']()
    except ValueError:
        raw = {}
    if not isinstance(raw, dict):
        raw = {}
    fm = raw.get('foreman')
    groups = _term_valid_groups(fm.get('groups') if isinstance(fm, dict) else None)
    state_dir = raw.get('stateDir')
    state_dir = _term_expand_tilde(state_dir) if isinstance(state_dir, str) and state_dir else None
    if state_dir and (not os.path.isabs(state_dir) or g['CONTROL_CHAR'].search(state_dir)):
        state_dir = None
    ledgers = {}
    raw_recs = raw.get('records')
    if isinstance(raw_recs, list):
        for rec in raw_recs:
            if isinstance(rec, dict) and isinstance(rec.get('repo'), str) and isinstance(rec.get('ledger'), str):
                led = _term_expand_tilde(rec['ledger'])
                if os.path.isabs(led) and not g['CONTROL_CHAR'].search(led):
                    ledgers[rec['repo']] = led
    records = [(r['repo'], r['main']) for r in host_data['records']]
    return {
        'host': host_data['host'],
        'hostMain': host_data['main'],
        'engine': host_data['engine'],
        'target': host_data['target'],
        'records': records,
        'recordsMap': dict(records),
        'groups': groups,
        'stateDir': state_dir,
        'stateOwner': _term_state_owner(raw),
        'ledgers': ledgers,
    }


def _term_state_owner(raw):
    """Return paths.sh's stateDir owner: raw.main, else raw.records[0].main, else None (matches all checkouts)."""
    owner = raw.get('main')
    if owner is None or owner is False:
        recs = raw.get('records')
        first = recs[0] if isinstance(recs, list) and recs and isinstance(recs[0], dict) else None
        owner = first.get('main') if first is not None else None
    if owner is None or owner is False:
        return None
    return owner if isinstance(owner, str) else ''


def _term_state_owner_matches(checkout, owner):
    """True when owner matches checkout under the paths.sh stateDir rule."""
    if owner is None:
        return True
    return bool(isinstance(owner, str) and owner
                and (owner == checkout or os.path.realpath(checkout) == os.path.realpath(owner)))


def _term_group_for_repo(meta, repo):
    known = meta['recordsMap']
    for grp in meta['groups']:
        if repo in grp:
            projects = [r for r in grp if r in known]
            if projects:
                return projects
    return [repo]


def _term_foreman_dir_for(checkout, meta):
    """Resolve checkout's Foreman folder using the same stateDir rule as common.init() / lib/paths.sh."""
    state_dir = meta['stateDir']
    if state_dir and _term_state_owner_matches(checkout, meta['stateOwner']):
        return os.path.join(state_dir, 'foreman')
    return os.path.join(checkout, 'conveyor', 'state', 'foreman')


def _term_dir_owned_by_me(path):
    """Return realpath iff path is an existing, non-symlink directory owned by this uid, a main git checkout, and
    holds .conveyor/project.json; else None."""
    g = globals()
    if not (isinstance(path, str) and os.path.isabs(path) and not g['CONTROL_CHAR'].search(path)):
        return None
    try:
        st = os.lstat(path)
    except OSError:
        return None
    me = os.getuid()
    if not stat.S_ISDIR(st.st_mode) or st.st_uid != me:
        return None
    real = os.path.realpath(path)
    try:
        rst = os.lstat(real)
    except OSError:
        return None
    if not stat.S_ISDIR(rst.st_mode) or rst.st_uid != me:
        return None
    pack = os.path.join(real, '.conveyor', 'project.json')
    if not os.path.isfile(pack):
        return None
    try:
        run = g['run_script'](
            ['git', '-C', real, 'rev-parse', '--path-format=absolute', '--git-common-dir'],
            TERM_FOREMAN_TIMEOUT,
            stdin='',
        )
    except (OSError, subprocess.TimeoutExpired):
        return None
    common_dir = run.stdout.strip()
    if run.returncode != 0 or not common_dir:
        return None
    if os.path.realpath(common_dir) != os.path.realpath(os.path.join(real, '.git')):
        return None
    return real


def _term_checkout_remote(path):
    """Parse canonical (host[:port], owner_path, name) of the remote named by .conveyor/project.json (.remote)."""
    g = globals()
    pack = _term_read_json_nofollow(os.path.join(path, '.conveyor', 'project.json'))
    if not isinstance(pack, dict):
        return None
    remote = pack.get('remote')
    if not (isinstance(remote, str) and remote and not remote.startswith('-') and not g['CONTROL_CHAR'].search(remote)):
        remote = 'origin'
    try:
        run = g['run_script'](['git', '-C', path, 'remote', 'get-url', '--', remote], TERM_FOREMAN_TIMEOUT, stdin='')
    except (OSError, subprocess.TimeoutExpired):
        return None
    if run.returncode != 0:
        return None
    return term_parse_git_remote(run.stdout.strip())


def _term_expected_remote(primary_main, target):
    """Read the build host checkout's remote URL over SSH and parse its exact (host[:port], owner_path, name)."""
    g = globals()
    cmd = (
        f'cd {shlex.quote(primary_main)} || exit 1; '
        'r=$(jq -r \'.remote // "origin" | strings\' .conveyor/project.json 2>/dev/null); '
        'git remote get-url -- "${r:-origin}"'
    )
    try:
        run = g['run_script'](
            ['ssh', '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=5', '--', target, cmd],
            TERM_FOREMAN_TIMEOUT,
            stdin='',
        )
    except (OSError, subprocess.TimeoutExpired):
        return None
    if run.returncode != 0:
        return None
    return term_parse_git_remote(run.stdout.strip())


def _term_git_common_main(path):
    """Return the main checkout path for git directory or linked worktree path when common-dir ends with /.git."""
    try:
        run = globals()['run_script'](
            ['git', '-C', path, 'rev-parse', '--path-format=absolute', '--git-common-dir'],
            TERM_FOREMAN_TIMEOUT,
            stdin='',
        )
    except (OSError, subprocess.TimeoutExpired):
        return None
    common_dir = run.stdout.strip()
    if run.returncode == 0 and common_dir.endswith('/.git'):
        return common_dir[:-5]
    return None


def _term_registry_candidates():
    """Local checkout roots from registered Foremen (live non-empty session first), matching dashboard.sh."""
    base = os.environ.get('XDG_DATA_HOME') or os.path.join(os.path.expanduser('~'), '.local', 'share')
    reg = os.path.join(base, 'conveyor', 'foremen')
    active, other = [], []
    for line in _term_read_text_nofollow(reg, limit=65536).splitlines():
        fd = line.strip()
        if not fd or not os.path.isabs(fd) or not os.path.isdir(fd):
            continue
        sess = os.path.join(fd, 'session')
        if os.path.isfile(sess) and os.path.getsize(sess) > 0:
            active.append(fd)
        else:
            other.append(fd)
    out = []
    for fd in (*active, *other):
        main = _term_git_common_main(fd)
        if main is not None:
            out.append(main)
    return out


def _term_remote_candidates(primary_main, ledger):
    g = globals()
    cands = _term_registry_candidates()
    if ledger:
        cands.append(os.path.dirname(ledger))
    parent = os.path.dirname(g['board_main']())
    try:
        for name in sorted(os.listdir(parent)):
            path = os.path.join(parent, name)
            if os.path.isdir(path):
                cands.append(path)
    except OSError:
        pass
    if isinstance(primary_main, str) and os.path.isabs(primary_main):
        cands.append(primary_main)
    seen, out = set(), []
    for path in cands:
        key = os.path.realpath(path) if os.path.exists(path) else path
        if key not in seen:
            seen.add(key)
            out.append(path)
    return out


def _term_match_remote_checkout(repo, primary_main, meta, *, extra_cands=None):
    """Resolve and verify an owned local checkout for repo by exact SSH remote identity (host, owner, name)."""
    refuse = globals()['_term_refuse']
    expected = _term_expected_remote(primary_main, meta['target'])
    if expected is None:
        raise refuse(f'could not verify git remote identity for {repo}', 409, 'invalid-repo')
    seen = set()
    for cand in _term_remote_candidates(primary_main, meta['ledgers'].get(repo)):
        key = os.path.realpath(cand) if os.path.exists(cand) else cand
        seen.add(key)
        real = _term_dir_owned_by_me(cand)
        if real is not None and _term_checkout_remote(real) == expected:
            return real, expected
    if extra_cands is not None:
        for cand in extra_cands():
            if not cand:
                continue
            key = os.path.realpath(cand) if os.path.exists(cand) else cand
            if key in seen:
                continue
            seen.add(key)
            real = _term_dir_owned_by_me(cand)
            if real is not None and _term_checkout_remote(real) == expected:
                return real, expected
    raise refuse(
        f'no verified local checkout for {repo} matches remote {expected[0]}/{expected[1]}/{expected[2]}',
        409,
        'invalid-repo',
    )


def _term_local_remote_checkout(repo, primary_main, meta):
    """SSH-free lookup of an owned local checkout whose remote name matches repo with a single unique identity."""
    matches = []
    for cand in _term_remote_candidates(primary_main, meta['ledgers'].get(repo)):
        real = _term_dir_owned_by_me(cand)
        if real is None:
            continue
        remote = _term_checkout_remote(real)
        if remote is not None and remote[2] == repo.lower():
            matches.append((real, remote))
    if matches and len({remote for _, remote in matches}) == 1:
        return matches[0][0]
    return None


def _term_resolve_foreman_checkout(repo):
    """Resolve and verify the local main checkout for repo (or its group's first project)."""
    refuse = globals()['_term_refuse']
    try:
        meta = _term_host_meta()
    except ValueError as e:
        raise refuse(str(e), 503, 'invalid-repo') from None
    if repo not in meta['recordsMap']:
        raise refuse(f'conveyor/host.json has no record {repo}; nothing changed', 409, 'invalid-repo')
    projects = _term_group_for_repo(meta, repo)
    primary = projects[0]
    primary_main = meta['recordsMap'][primary]
    is_group = len(projects) > 1
    if not meta['target']:
        real = _term_dir_owned_by_me(primary_main)
        if real is None:
            raise refuse(f'verified local checkout for {primary} is missing or not owned by this user',
                         409, 'invalid-repo')
        return {
            'primaryRepo': primary,
            'projects': projects,
            'group': is_group,
            'cwd': real,
            'foremanDir': _term_foreman_dir_for(real, meta),
            'engine': meta['engine'],
            'remote': _term_checkout_remote(real),
        }
    real, expected = _term_match_remote_checkout(primary, primary_main, meta)
    return {
        'primaryRepo': primary,
        'projects': projects,
        'group': is_group,
        'cwd': real,
        'foremanDir': _term_foreman_dir_for(real, meta),
        'engine': None,
        'remote': expected,
    }


def _term_foreman_running(foreman_dir, sid):
    """Delegate liveness check to the engine's pylib.foreman.start.running(sid)."""
    g = globals()
    conveyor_dir = os.path.join(g['PLUGIN_ROOT'], 'conveyor')
    try:
        run = g['run_script'](
            [sys.executable, '-S', '-c', _TERM_FOREMAN_RUNNING_CODE, conveyor_dir, foreman_dir, sid],
            TERM_FOREMAN_TIMEOUT,
            stdin='',
        )
    except (OSError, subprocess.TimeoutExpired):
        return False
    return run.returncode == 0 and run.stdout.strip() == '1'


def _term_live_foreman(sessions, proj_set):
    return next(
        (s for s in sessions if s.get('kind') == 'foreman' and not s.get('dead') and s.get('repo') in proj_set),
        None,
    )


def term_foreman_external(foreman_dir, managed_sessions, projects):
    """Return True iff a live Foreman holds foreman_dir outside conveyor-term."""
    if not foreman_dir or not os.path.isdir(foreman_dir):
        return False
    if _term_live_foreman(managed_sessions, set(projects)) is not None:
        return False
    first = (_term_read_text_nofollow(os.path.join(foreman_dir, 'session'), limit=512).splitlines() or [''])[0]
    sid = (first.split() or [''])[0]
    if not sid:
        return False
    return _term_foreman_running(foreman_dir, sid)


def _term_local_foreman_dir(primary, primary_main, meta):
    """Find this machine's Foreman folder for read-only GET /api/terms without SSH, mirroring dashboard.sh.
    Requires _term_dir_owned_by_me(primary_main) directly; in SSH mode, requires an unambiguous full
    (host, owner, name) remote identity across owned local candidates matching primary."""
    real_primary = _term_dir_owned_by_me(primary_main)
    if real_primary is not None:
        return _term_foreman_dir_for(real_primary, meta)
    if meta['target']:
        real = _term_local_remote_checkout(primary, primary_main, meta)
        if real is not None:
            return _term_foreman_dir_for(real, meta)
        if meta['stateDir'] and _term_state_owner_matches(primary_main, meta['stateOwner']):
            return os.path.join(meta['stateDir'], 'foreman')
    return None


def term_foreman_statuses(sessions):
    """Read-only Foreman status list for unlocked GET /api/terms (never runs SSH or spawns Foremen)."""
    meta = _term_host_meta()
    seen, out = set(), []
    for repo, _ in meta['records']:
        projects = _term_group_for_repo(meta, repo)
        primary = projects[0]
        if primary in seen:
            continue
        seen.add(primary)
        matched = _term_live_foreman(sessions, set(projects))
        managed = matched is not None
        foreman_dir = None if managed else _term_local_foreman_dir(primary, meta['recordsMap'][primary], meta)
        external = False if managed else term_foreman_external(foreman_dir, sessions, projects)
        out.append({
            'repo': primary,
            'projects': projects,
            'group': len(projects) > 1,
            'external': external,
            'managed': managed,
            'sessionId': matched['id'] if matched else None,
        })
    return out


def term_foreman_status_fields(sessions):
    """Return {'foremen': [...]} or {'foremen': [], 'foremenError': '<reason>'} for GET /api/terms."""
    try:
        return {'foremen': term_foreman_statuses(sessions)}
    except ValueError as e:
        return {'foremen': [], 'foremenError': str(e)}


def _term_foreman_script(cwd):
    local_conv = os.path.join(cwd, 'conveyor', 'conveyor.sh')
    if os.path.isfile(local_conv):
        return local_conv
    plugin_conv = os.path.join(globals()['PLUGIN_ROOT'], 'conveyor', 'conveyor.sh')
    if os.path.isfile(plugin_conv):
        return plugin_conv
    return None


def term_foreman_body_ok(body):
    """Validate POST /api/terms fields for kind='foreman': required kind/repo/cli and optional boolean takeover/new."""
    keys = set(body)
    if not ({'kind', 'repo', 'cli'} <= keys <= {'kind', 'repo', 'cli', 'takeover', 'new'}):
        return False
    if 'takeover' in body and not isinstance(body['takeover'], bool):
        return False
    if 'new' in body and not isinstance(body['new'], bool):
        return False
    cli = body.get('cli')
    return isinstance(cli, str) and cli in TERM_FOREMAN_CLIS


def term_create_foreman(repo, cli, owner, *, takeover=False, new=False):
    """Validate cli and repo, resolve verified local checkout (or group's first project), enforce MAX_TERM_SESSIONS,
    detect external Foremen (refusing with 409 when external and takeover is False), and start the official
    `foreman --cli <cli>` (with `--new` when new is True) inside conveyor-term tmux. When takeover is True, sets
    CONVEYOR_FOREMAN_TAKEOVER=1 so the official launcher transfers the active claim under claim.lock."""
    g = globals()
    refuse = g['_term_refuse']
    if not (isinstance(cli, str) and cli in TERM_FOREMAN_CLIS):
        raise refuse('invalid foreman cli: expected claude, codex, opencode, or antigravity', 400, 'bad-body')
    info = _term_resolve_foreman_checkout(repo)
    conv_sh = _term_foreman_script(info['cwd'])
    if conv_sh is None:
        raise refuse('conveyor.sh not found: run /conveyor-belt:setup', 503, 'service-unavailable')
    primary = info['primaryRepo']
    label = f'{primary} foreman ({cli})'
    env_args = [f"CONVEYOR_MAIN={info['cwd']}"]
    if takeover:
        env_args.append('CONVEYOR_FOREMAN_TAKEOVER=1')
    argv = ['env', *env_args, 'bash', conv_sh, 'foreman', '--cli', cli]
    if new:
        argv.append('--new')
    cmd = shlex.join(argv)
    extra_fields = {'cli': cli, 'group': info['group'], 'projects': info['projects']}
    if takeover:
        extra_fields['takeover'] = True
    if new:
        extra_fields['new'] = True

    def before_create(existing):
        external = term_foreman_external(info['foremanDir'], existing, info['projects'])
        if external and not takeover:
            raise refuse(
                f'an external Foreman is already running for {primary}; use Take over in the session rail '
                '(or send takeover: true)',
                409,
                'foreman-external',
            )
        return {'external': external}

    return g['_term_create_session'](
        kind='foreman',
        repo=primary,
        label=label,
        owner=owner,
        cwd=info['cwd'],
        command=cmd,
        extra_options=(('@conveyor_cli', cli),),
        before_create=before_create,
        extra_fields=extra_fields,
    )

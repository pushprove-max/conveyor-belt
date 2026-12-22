# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: typed Foreman launcher (POST /api/terms {kind: 'foreman',
# repo, cli}), verified local checkout resolution (directory ownership, main git checkout, exact host/owner/name
# git remote identity, and foreman.groups primary project), external-terminal detection, and GET /api/terms foreman
# status reporting. Local checkout resolution delegates to conveyor/pylib/local_checkout.py.
import json
import os
import re
import shlex
import stat
import subprocess
import sys

import dashboard_server_base as _base
import dashboard_server_control as _control
import dashboard_server_patterns as _patterns
import dashboard_server_term as _term
import dashboard_server_term_grants as _term_grants

TERM_FOREMAN_CLIS = frozenset({'claude', 'codex', 'opencode', 'antigravity'})
_TERM_CLI_ORDER = ('claude', 'codex', 'opencode', 'antigravity')
_TERM_AGY_SLUG = re.compile(r'^[A-Za-z0-9][A-Za-z0-9._:-]*$')
_TERM_OC_SLUG = re.compile(r'^opencode:[^/]+/.')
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


def _term_local_checkout_mod():
    conveyor_dir = os.path.join(_control.PLUGIN_ROOT, 'conveyor')
    if conveyor_dir not in sys.path:
        sys.path.insert(0, conveyor_dir)
    from pylib import local_checkout
    return local_checkout


def _term_mode_mod():
    conveyor_dir = os.path.join(_control.PLUGIN_ROOT, 'conveyor')
    if conveyor_dir not in sys.path:
        sys.path.insert(0, conveyor_dir)
    from pylib import term_mode
    return term_mode


def _term_seats_mod():
    conveyor_dir = os.path.join(_control.PLUGIN_ROOT, 'conveyor')
    if conveyor_dir not in sys.path:
        sys.path.insert(0, conveyor_dir)
    from pylib.control import seats
    return seats


def _term_models0():
    """Read the MODELS0 JSON literal from conveyor/lib/paths.sh (single source of truth)."""
    paths_sh = os.path.join(_control.PLUGIN_ROOT, 'conveyor', 'lib', 'paths.sh')
    try:
        with open(paths_sh, encoding='utf-8') as f:
            for line in f:
                stripped = line.rstrip('\n')
                if stripped.startswith("MODELS0='") and stripped.endswith("'"):
                    return stripped[len("MODELS0='"):-1]
    except OSError:
        return ''
    return ''


def _term_cli_raw_list(cli, report, models0_map, seats_mod):
    """Return validated raw model list for cli from clis.json report, else MODELS0."""
    raw = report.get(cli) if isinstance(report, dict) else None
    src = raw if (isinstance(raw, list) and raw) else models0_map.get(cli)
    if not isinstance(src, list):
        return []
    out = []
    for item in src:
        if not isinstance(item, str) or not item:
            continue
        if cli == 'opencode':
            norm = item if item.startswith('opencode:') else f'opencode:{item}'
            if not _TERM_OC_SLUG.search(norm):
                continue
            item = norm
        elif cli == 'antigravity':
            if not _TERM_AGY_SLUG.fullmatch(item):
                continue
        elif not seats_mod.MODEL.fullmatch(item):
            continue
        if item not in out:
            out.append(item)
    return out


def term_fold_agy_model(slug, agy_efforts=None):
    """Strip trailing -<effort> suffix for Antigravity effort slugs (matching seats.modeleffs)."""
    efforts = _patterns.PS_EFFORTS_LIST.get('antigravity', []) if agy_efforts is None else agy_efforts
    if not efforts:
        return slug
    return re.sub(r'-(' + '|'.join(re.escape(e) for e in efforts) + r')$', '', slug)


def term_cli_catalog(main_real, meta):
    """Return (models, efforts, raw_agy) for main_real from clis.json (falling back per CLI to MODELS0)
    and efforts.json via seats.modeleffs()."""
    seats_mod = _term_seats_mod()
    efforts_map = _patterns.PS_EFFORTS_LIST
    state_dir = os.path.dirname(_term_foreman_dir_for(main_real, meta))
    clis_doc = _term_read_json_nofollow(os.path.join(state_dir, 'clis.json'))
    report = clis_doc.get('clis') if isinstance(clis_doc, dict) and isinstance(clis_doc.get('clis'), dict) else {}
    models0_raw = _term_models0()
    try:
        models0_map = json.loads(models0_raw) if models0_raw else {}
    except ValueError:
        models0_map = {}
    if not isinstance(models0_map, dict):
        models0_map = {}
    raw_agy = _term_cli_raw_list('antigravity', report, models0_map, seats_mod)
    agy_efforts = efforts_map.get('antigravity', [])
    agy_report = {'antigravity': raw_agy}
    models = {}
    efforts = {}
    for cli in _TERM_CLI_ORDER:
        raw_list = _term_cli_raw_list(cli, report, models0_map, seats_mod)
        if cli == 'antigravity':
            folded = []
            for slug in raw_list:
                base = term_fold_agy_model(slug, agy_efforts)
                if base and base not in folded:
                    folded.append(base)
            models[cli] = folded
            efforts[cli] = {m: list(seats_mod.modeleffs(m, cli, efforts_map, agy_report) or []) for m in folded}
        else:
            models[cli] = raw_list
            efforts[cli] = {m: list(seats_mod.modeleffs(m, cli, efforts_map, {}) or []) for m in raw_list}
    return models, efforts, frozenset(raw_agy)


def term_resolve_model_effort(cli, model, effort=None, raw_agy=()):
    """Resolve (model_flag, effort_flag) for cli: Antigravity uses <model>-<effort> when that slug is in raw_agy."""
    if not model:
        return None, None
    if cli == 'opencode':
        return model.removeprefix('opencode:'), (effort or None)
    if cli == 'antigravity' and effort and f'{model}-{effort}' in raw_agy:
        return f'{model}-{effort}', None
    return model, (effort or None)


def term_validate_model(repo, cli, model, main_real, meta, effort=None):
    """Verify optional model is offered by cli on this host (clis.json else MODELS0) and optional effort is valid
    for that model via modeleffs(); returns raw_agy frozenset or raises Refused(400, 'bad-body')."""
    if not model and not effort:
        return frozenset()
    refuse = _term_grants._term_refuse
    if effort and not model:
        raise refuse('Effort requires a selected model.', 400, 'bad-body')
    models, efforts, raw_agy = term_cli_catalog(main_real, meta)
    choices = models.get(cli, [])
    if model not in choices:
        raise refuse(f'Model {model} is not offered by {cli} in {repo}.', 400, 'bad-body')
    if effort:
        allowed_efforts = efforts.get(cli, {}).get(model, [])
        if effort not in allowed_efforts:
            raise refuse(f'Effort {effort} is not supported for {model} on {cli} in {repo}.', 400, 'bad-body')
    return raw_agy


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
    """Read hostfile.sh output plus raw host.json foreman.groups and stateDir."""
    host_data = _control.read_host_file(_control.board_main())
    try:
        raw = _control.host_file()
    except ValueError:
        raw = {}
    if not isinstance(raw, dict):
        raw = {}
    fm = raw.get('foreman')
    groups = _term_valid_groups(fm.get('groups') if isinstance(fm, dict) else None)
    state_dir = raw.get('stateDir')
    state_dir = _term_expand_tilde(state_dir) if isinstance(state_dir, str) and state_dir else None
    if state_dir and (not os.path.isabs(state_dir) or _base.CONTROL_CHAR.search(state_dir)):
        state_dir = None
    raw_recs = raw.get('records')
    records = [(r['repo'], r['main']) for r in host_data['records']]
    return {
        'host': host_data['host'],
        'hostMain': host_data['main'],
        'engine': host_data['engine'],
        'target': host_data['target'],
        'records': records,
        'recordsMap': dict(records),
        'recordsFull': raw_recs if isinstance(raw_recs, list) else None,
        'raw': raw,
        'groups': groups,
        'stateDir': state_dir,
        'stateOwner': _term_state_owner(raw),
    }


def _term_host_records(meta, override=None):
    raw_recs = meta.get('recordsFull')
    if isinstance(raw_recs, list) and raw_recs:
        recs = [dict(r) for r in raw_recs if isinstance(r, dict)]
    else:
        recs = [{'repo': r, 'main': m} for r, m in meta['records']]
    if override is not None:
        repo, main = override
        for rec in recs:
            if rec.get('repo') == repo:
                rec['main'] = main
                break
        else:
            recs.append({'repo': repo, 'main': main})
    return recs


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


def _term_expected_remote(primary_main, target):
    """Read the build host checkout's remote URL via run_script SSH and parse with local_checkout.parse_git_remote."""
    cmd = (
        f'cd {shlex.quote(primary_main)} || exit 1; '
        'r=$(jq -r \'.remote // "origin" | strings\' .conveyor/project.json 2>/dev/null); '
        'git remote get-url -- "${r:-origin}"'
    )
    try:
        run = _control.run_script(
            ['ssh', '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=5', '--', target, cmd],
            TERM_FOREMAN_TIMEOUT,
            stdin='',
        )
    except (OSError, subprocess.TimeoutExpired):
        return None
    if run.returncode != 0:
        return None
    return _term_local_checkout_mod().parse_git_remote(run.stdout.strip())


def _term_resolve_foreman_checkout(repo):
    """Resolve and verify the local main checkout for repo (or its group's first project) via local_checkout.py."""
    refuse = _term_grants._term_refuse
    lc = _term_local_checkout_mod()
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
    host_cfg = meta['raw']
    recs = _term_host_records(meta)
    if not lc.is_remote_host(host_cfg):
        real = lc.local_checkout(primary, recs, host_cfg)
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
            'remote': lc.checkout_remote(real),
        }
    expected = _term_expected_remote(primary_main, meta['target'])
    if expected is None:
        raise refuse(f'could not verify git remote identity for {primary}', 409, 'invalid-repo')
    real = lc.local_checkout(primary, recs, host_cfg, fallback_main=_control.board_main(), expected=expected)
    if real is None:
        raise refuse(
            f'no verified local checkout for {primary} matches remote {expected[0]}/{expected[1]}/{expected[2]}',
            409,
            'invalid-repo',
        )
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
    conveyor_dir = os.path.join(_control.PLUGIN_ROOT, 'conveyor')
    try:
        run = _control.run_script(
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
    """Find this machine's Foreman folder for read-only GET /api/terms without SSH, via local_checkout.py."""
    lc = _term_local_checkout_mod()
    host_cfg = meta['raw']
    recs = _term_host_records(meta, override=(primary, primary_main))
    remote = lc.is_remote_host(host_cfg)
    real = lc.local_checkout(primary, recs, host_cfg, fallback_main=_control.board_main() if remote else None)
    if real is not None:
        return _term_foreman_dir_for(real, meta)
    if remote and meta['stateDir'] and _term_state_owner_matches(primary_main, meta['stateOwner']):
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


def _term_foreman_script():
    plugin_conv = os.path.join(_control.PLUGIN_ROOT, 'conveyor', 'conveyor.sh')
    if os.path.isfile(plugin_conv):
        return plugin_conv
    return None


def term_foreman_body_ok(body):
    """Validate POST /api/terms fields for kind='foreman': required kind/repo/cli and optional
    takeover/new/mode/model/effort. The POST handler validates mode, model, and effort values once."""
    keys = set(body)
    if not ({'kind', 'repo', 'cli'} <= keys <= {'kind', 'repo', 'cli', 'takeover', 'new', 'mode', 'model', 'effort'}):
        return False
    if 'takeover' in body and not isinstance(body['takeover'], bool):
        return False
    if 'new' in body and not isinstance(body['new'], bool):
        return False
    cli = body.get('cli')
    return isinstance(cli, str) and cli in TERM_FOREMAN_CLIS


def _term_foreman_argv(conv_sh, cwd, cli, mode, *, takeover=False, new=False, model=None, effort=None, raw_agy=()):
    env_args = [f'CONVEYOR_MAIN={cwd}']
    if takeover:
        env_args.append('CONVEYOR_FOREMAN_TAKEOVER=1')
    argv = ['env', *env_args, 'bash', conv_sh, 'foreman', '--cli', cli]
    if new:
        argv.append('--new')
    m_flag, e_flag = term_resolve_model_effort(cli, model, effort, raw_agy)
    if m_flag:
        argv.extend(['--model', m_flag])
    if e_flag:
        argv.extend(['--effort', e_flag])
    if cli == 'claude':
        argv.extend(_term_mode_mod().cli_mode_args('claude', mode))
    return argv


def term_create_foreman(repo, cli, owner, *, takeover=False, new=False, mode='auto', model=None, effort=None):
    """Validate cli, model, effort, and repo, resolve verified local checkout (or group's first project), enforce
    MAX_TERM_SESSIONS, detect external Foremen (refusing with 409 when external and takeover is False), and start the
    official `foreman --cli <cli>` (with `--new`, `--model <m>`, `--effort <e>`, and `--permission-mode <...>` for
    Claude) inside conveyor-term tmux. Non-Claude Foremen run terminal.launch (deny_all) with no interactive CLI
    permission prompts and accept only mode='auto' (the POST handler validates mode once and refuses mode='yolo').
    When takeover is True, sets CONVEYOR_FOREMAN_TAKEOVER=1 so the official launcher transfers the active claim under
    claim.lock."""
    refuse = _term_grants._term_refuse
    if not (isinstance(cli, str) and cli in TERM_FOREMAN_CLIS):
        raise refuse('invalid foreman cli: expected claude, codex, opencode, or antigravity', 400, 'bad-body')
    info = _term_resolve_foreman_checkout(repo)
    conv_sh = _term_foreman_script()
    if conv_sh is None:
        raise refuse('conveyor.sh not found: run /conveyor-belt:setup', 503, 'service-unavailable')
    primary = info['primaryRepo']
    raw_agy = (
        term_validate_model(primary, cli, model, info['cwd'], _term_host_meta(), effort=effort)
        if (model or effort)
        else frozenset()
    )
    label = f'{primary} foreman ({cli})'
    cmd = shlex.join(_term_foreman_argv(
        conv_sh, info['cwd'], cli, mode, takeover=takeover, new=new, model=model, effort=effort, raw_agy=raw_agy,
    ))
    extra_options = (('@conveyor_cli', cli), ('@conveyor_mode', mode))
    extra_fields = {'cli': cli, 'mode': mode, 'group': info['group'], 'projects': info['projects']}
    if model:
        extra_options += (('@conveyor_model', model),)
        extra_fields['model'] = model
    if effort:
        extra_options += (('@conveyor_effort', effort),)
        extra_fields['effort'] = effort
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

    return _term._term_create_session(
        kind='foreman',
        repo=primary,
        label=label,
        owner=owner,
        cwd=info['cwd'],
        command=cmd,
        extra_options=extra_options,
        before_create=before_create,
        extra_fields=extra_fields,
    )

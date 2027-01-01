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
import threading
import time

import dashboard_server_auth as _auth
import dashboard_server_base as _base
import dashboard_server_control as _control
import dashboard_server_patterns as _patterns
import dashboard_server_project_checkout as _project_checkout
import dashboard_server_term as _term
import dashboard_server_term_grants as _term_grants

TERM_FOREMAN_CLIS = frozenset({'claude', 'codex', 'opencode', 'antigravity'})
TERM_FOREMAN_TIMEOUT = 10
TERM_CATALOG_TTL = 600      # seconds the Board's model list is used before New terminal reads it again
TERM_CATALOG_TIMEOUT = 120  # seconds for `conveyor.sh clis`: it gives each of four CLIs 20
_TERM_CATALOG_LOCK = threading.Lock()
_TERM_CATALOG_RUN = {'ended': float('-inf'), 'error': ''}  # the last `conveyor.sh clis` of this server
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


def term_fold_agy_model(slug, agy_efforts=None):
    """Strip trailing -<effort> suffix for Antigravity effort slugs (matching seats.modeleffs)."""
    efforts = _patterns.PS_EFFORTS_LIST.get('antigravity', []) if agy_efforts is None else agy_efforts
    if not efforts:
        return slug
    return re.sub(r'-(' + '|'.join(re.escape(e) for e in efforts) + r')$', '', slug)


def _term_is_remote(meta):
    return _term_local_checkout_mod().is_remote_host(meta['raw'])


def _term_clis_path(checkout, meta):
    return os.path.join(os.path.dirname(_term_foreman_dir_for(checkout, meta)), 'clis.json')


def _term_board_report(meta):
    """Return (clis.json of the Board's own checkout, whether it is under TERM_CATALOG_TTL old)."""
    doc = _term_read_json_nofollow(_term_clis_path(_control.board_main(), meta))
    if not (isinstance(doc, dict) and isinstance(doc.get('clis'), dict)):
        return None, False
    at = doc.get('at')
    return doc, isinstance(at, (int, float)) and 0 <= time.time() - at < TERM_CATALOG_TTL


def _term_run_clis(meta):
    """Run `conveyor.sh clis` in the Board's own checkout. Return why it gave no report, or ''."""
    conv_sh = _term_foreman_script()
    if conv_sh is None:
        return 'conveyor.sh not found: run /conveyor-belt:setup'
    main = _control.board_main()
    try:
        run = _control.run_script(['bash', conv_sh, 'clis'], TERM_CATALOG_TIMEOUT,
                                  env={**os.environ, 'CONVEYOR_MAIN': main}, stdin='')
    except subprocess.TimeoutExpired:
        return f'conveyor.sh clis did not finish in {TERM_CATALOG_TIMEOUT} seconds'
    except OSError as e:
        return f'conveyor.sh clis could not run: {e.strerror}'
    if run.returncode != 0:
        last = (run.stderr.strip().splitlines() or [f'exit {run.returncode}'])[-1]
        return f'conveyor.sh clis failed: {last}'
    if _term_board_report(meta)[0] is None:
        return f'conveyor.sh clis wrote no report at {_term_clis_path(main, meta)}'
    return ''


def term_refresh_board_catalog(meta, *, first_use=False):
    """With a remote build host, read the models of this machine's CLIs again when the Board's report is
    TERM_CATALOG_TTL old, or with first_use only when there is none. One read runs at a time."""
    if not _term_is_remote(meta):
        return
    asked = time.monotonic()

    def usable():
        doc, fresh = _term_board_report(meta)
        return doc is not None if first_use else fresh

    if usable():
        return
    with _TERM_CATALOG_LOCK:
        # The read this call waited for answers it too, also when it failed.
        if _TERM_CATALOG_RUN['ended'] >= asked or usable():
            return
        error = _term_run_clis(meta)
        _TERM_CATALOG_RUN.update(ended=time.monotonic(), error=error)


def term_catalog_faults(meta):
    """Return {cli: why its models could not be read on this machine} from the Board's report and its last read."""
    clis = _term_seats_mod().CLIS
    doc, fresh = _term_board_report(meta)
    if _TERM_CATALOG_RUN['error'] and not fresh:
        return dict.fromkeys(clis, _TERM_CATALOG_RUN['error'])
    if doc is None:
        return {}
    faults = doc.get('faults') if isinstance(doc.get('faults'), dict) else {}
    out = {}
    for cli in clis:
        if faults.get(cli):
            out[cli] = str(faults[cli])
        elif cli not in doc['clis']:
            out[cli] = f'{cli} is not installed on this machine (not on PATH)'
        elif not doc['clis'][cli]:
            out[cli] = f'{cli} gave no models'
    return out


def term_cli_catalog(main_real, meta):
    """Return models, efforts and raw Antigravity slugs from the host report: the Board's own with a remote build
    host, else the one of the checkout main_real."""
    seats_mod = _term_seats_mod()
    efforts_map = _patterns.PS_EFFORTS_LIST
    clis_doc = _term_read_json_nofollow(
        _term_clis_path(_control.board_main() if _term_is_remote(meta) else main_real, meta))
    report = clis_doc.get('clis') if isinstance(clis_doc, dict) and isinstance(clis_doc.get('clis'), dict) else {}
    raw_agy = seats_mod._norm_models('antigravity', report.get('antigravity'))
    agy_efforts = efforts_map.get('antigravity', [])
    agy_report = {'antigravity': raw_agy}
    models = {}
    efforts = {}
    for cli in seats_mod.CLIS:
        if cli == 'antigravity':
            folded = []
            for slug in raw_agy:
                base = term_fold_agy_model(slug, agy_efforts)
                if base and base not in folded:
                    folded.append(base)
            models[cli] = folded
            efforts[cli] = {m: list(seats_mod.modeleffs(m, cli, efforts_map, agy_report) or []) for m in folded}
        else:
            raw_list = seats_mod._norm_models(cli, report.get(cli))
            if cli in ('claude', 'codex'):
                raw_list = [m for m in raw_list if seats_mod.MODEL.fullmatch(m)]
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
    """Verify optional model is offered by cli on this host (clis.json) and optional effort is valid
    for that model via modeleffs(); returns raw_agy frozenset or raises Refused(400, 'bad-body')."""
    if not model and not effort:
        return frozenset()
    refuse = _term_grants._term_refuse
    if effort and not model:
        raise refuse('Effort requires a selected model.', 400, 'bad-body')
    term_refresh_board_catalog(meta, first_use=True)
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
    """Read the build host checkout's remote URL via run_script SSH and parse with local_checkout.parse_git_remote.
    Returns (identity, url, ''), or (None, '', why). BuildHostSilent when ssh gave no answer, which says nothing about
    the project."""
    cmd = _term_local_checkout_mod().remote_url_command(primary_main)
    try:
        run = _control.run_script(
            ['ssh', '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=5', '--', target, cmd],
            TERM_FOREMAN_TIMEOUT,
            stdin='',
        )
    except (OSError, subprocess.TimeoutExpired) as e:
        why = 'it did not answer in time' if isinstance(e, subprocess.TimeoutExpired) else e.strerror
        raise _project_checkout.BuildHostSilent(why) from None
    # `git remote get-url` exits 2 when there is no such remote.
    if run.returncode == 2:
        return None, '', _project_checkout.ONLY_BUILD_MACHINE
    if run.returncode != 0:
        last = (run.stderr.strip().splitlines() or [f'exit {run.returncode}'])[-1]
        if run.returncode == 255:  # ssh's own exit code: no connection
            raise _project_checkout.BuildHostSilent(last)
        return None, '', _project_checkout.NO_ADDRESS + last
    url = run.stdout.strip()
    identity = _term_local_checkout_mod().parse_git_remote(url)
    if identity is not None:
        return identity, url, ''
    if not url or url.startswith(('/', '.', '~', 'file:')):
        return None, '', _project_checkout.ONLY_BUILD_MACHINE
    return None, '', "The project's git address on the build machine is not one Conveyor can read, so it cannot be copied here."


def term_own_checkout(repo, meta):
    """The verified checkout of repo when the build host is this machine. Refused when it does not verify."""
    real = _term_local_checkout_mod().local_checkout(repo, _term_host_records(meta), meta['raw'])
    if real is None:
        raise _term_grants._term_refuse(f'verified local checkout for {repo} is missing or not owned by this user',
                                        409, 'invalid-repo')
    return real


def _term_resolve_foreman_checkout(repo, *, copy=False, cli='claude', confirmed=None):
    """Resolve and verify the local main checkout for repo (or its group's first project) via local_checkout.py.
    With a remote build host, copy makes the checkout when this machine has none, for a start of cli. hostFault of the
    answer says that the build host gave no answer, so the checkout was found by the saved address, or is the one that
    the user confirmed. A start with confirmed uses that checkout or is refused."""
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
    is_group = len(projects) > 1
    if not _term_is_remote(meta):
        real = term_own_checkout(primary, meta)
        remote = lc.checkout_remote(real)
        _project_checkout.require_confirmed(real, remote, confirmed)
        return {
            'primaryRepo': primary,
            'projects': projects,
            'group': is_group,
            'cwd': real,
            'foremanDir': _term_foreman_dir_for(real, meta),
            'engine': meta['engine'],
            'remote': remote,
        }
    fault = None
    try:
        real, expected = _project_checkout.remote_project_checkout(primary, meta, copy=copy, cli=cli, confirmed=confirmed)
    except _project_checkout.BuildHostSilent as e:
        if not copy:
            raise
        # No network stops no start of a Foreman whose checkout is here.
        real, expected = _project_checkout.remote_project_checkout(primary, meta, copy=True, cli=cli, silent=e,
                                                                   confirmed=confirmed)
        fault = f'{e}. The Foreman starts in the checkout that is here, of the address {"/".join(expected)}.'
    return {
        'hostFault': fault,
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


def term_models_fields():
    """The model lists and what depends on them, as GET /api/terms and POST /api/terms/models give them."""
    import dashboard_server_term_lane as _term_lane
    models, efforts = _term_lane.term_repo_catalog()
    return {
        'researchSetup': _term_lane.term_research_setup(),
        'models': models,
        'efforts': efforts,
        **_project_checkout.term_remote_fields(),
    }


def handle_models(handler, user, store, max_bytes):
    """POST /api/terms/models {}: New terminal opened. Refresh the Board's model list when it is old and return it."""
    body = handler._term_read_json(max_bytes, 'term-models', user)
    if body is None:
        return None
    if body != {}:
        handler._term_audit('term-models', user, result='refused', status=400, reason='bad-body')
        return handler.send_error(400)
    try:
        _, grant = handler._term_post_grant(store)
        meta = _term_host_meta()
        _project_checkout.save_project_identities(meta)
        term_refresh_board_catalog(meta)
    except _auth.Refused as e:
        handler._term_audit('term-models', user, result='refused', status=e.code,
                            reason=getattr(e, 'reason', None) or 'refused')
        return handler.reply(e.code, str(e))
    except ValueError as e:
        handler._term_audit('term-models', user, result='refused', status=503, reason='invalid-repo')
        return handler.reply(503, str(e))
    handler._term_audit('term-models', user, grant['user'], result='ok')
    return handler.json_reply(200, term_models_fields(), {'Cache-Control': 'no-store'})


def _term_foreman_script():
    plugin_conv = os.path.join(_control.PLUGIN_ROOT, 'conveyor', 'conveyor.sh')
    if os.path.isfile(plugin_conv):
        return plugin_conv
    return None


def term_foreman_body_ok(body):
    """Validate POST /api/terms fields for kind='foreman': required kind/repo/cli and optional
    takeover/new/mode/model/effort/card/confirmedCheckout. The POST handler validates mode, model, and effort values once."""
    required = {'kind', 'repo', 'cli'}
    if not (required <= set(body) <= required | {'takeover', 'new', 'mode', 'model', 'effort', 'card', 'confirmedCheckout'}):
        return False
    if 'card' in body and not (isinstance(body['card'], str) and _base.CARD.fullmatch(body['card'])):
        return False
    if 'confirmedCheckout' in body and not isinstance(body['confirmedCheckout'], str):
        return False
    if 'takeover' in body and not isinstance(body['takeover'], bool):
        return False
    if 'new' in body and not isinstance(body['new'], bool):
        return False
    cli = body.get('cli')
    return isinstance(cli, str) and cli in TERM_FOREMAN_CLIS


def term_board_env(cli):
    """The Board's own project, for the plugin check of a Claude Code start (board_main(), conveyor/pylib/claudeplugin.py)."""
    return [f'CONVEYOR_BOARD_MAIN={_control.board_main()}'] if cli == 'claude' else []


def _term_foreman_argv(conv_sh, cwd, cli, mode, *, takeover=False, new=False, model=None, effort=None, raw_agy=(), prompt=None):
    env_args = [f'CONVEYOR_MAIN={cwd}', *term_board_env(cli)]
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
        if prompt:
            argv.extend(['--', prompt])
    return argv


def term_foreman_card_prompt(repo, card):
    """The first prompt of a Foreman the owner starts on a blocked card in Needs You. The Foreman reads the findings."""
    return (f'Board request for {repo}: card {card} is blocked and needs you first. Read its block reason and its findings '
            'in the current snapshot. Then fix the card, or ask the owner about it with note --ask and its answers.')


def term_create_foreman(repo, cli, owner, *, takeover=False, new=False, mode='auto', model=None, effort=None, card=None,
                        confirmed=None):
    """Validate cli, model, effort, and repo, resolve verified local checkout (or group's first project; confirmed is
    the checkout that the user confirmed while the build host was silent: no other one is used),
    detect external Foremen (refusing with 409 when external and takeover is False), and start the
    official `foreman --cli <cli>` (with `--new`, `--model <m>`, `--effort <e>`, and `--permission-mode <...>` for
    Claude) inside conveyor-term tmux. Non-Claude Foremen run terminal.launch (deny_all) with no interactive CLI
    permission prompts and accept only mode='auto' (the POST handler validates mode once and refuses mode='yolo').
    When takeover is True, sets CONVEYOR_FOREMAN_TAKEOVER=1 so the official launcher transfers the active claim under
    claim.lock. card: the blocked card to look at first. Claude takes it as its first prompt; the other CLIs accept no
    prompt and take it from the Foreman's wake queue, which the session reads when it starts."""
    refuse = _term_grants._term_refuse
    if not (isinstance(cli, str) and cli in TERM_FOREMAN_CLIS):
        raise refuse('invalid foreman cli: expected claude, codex, opencode, or antigravity', 400, 'bad-body')
    info = _term_resolve_foreman_checkout(repo, copy=True, cli=cli, confirmed=confirmed)
    conv_sh = _term_foreman_script()
    if conv_sh is None:
        raise refuse('conveyor.sh not found: run /conveyor-belt:setup', 503, 'service-unavailable')
    primary = info['primaryRepo']
    raw_agy = term_validate_model(primary, cli, model, info['cwd'], _term_host_meta(), effort=effort)
    label = f'{primary} foreman ({cli})'
    prompt = term_foreman_card_prompt(repo, card) if card else None
    cmd = shlex.join(_term_foreman_argv(
        conv_sh, info['cwd'], cli, mode, takeover=takeover, new=new, model=model, effort=effort, raw_agy=raw_agy, prompt=prompt,
    ))
    extra_options = (('@conveyor_cli', cli), ('@conveyor_mode', mode))
    extra_fields = {'cli': cli, 'mode': mode, 'group': info['group'], 'projects': info['projects'],
                    **_project_checkout.trust_fields(cli, info['cwd'])}
    if info.get('hostFault'):
        extra_fields['hostFault'] = info['hostFault']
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
        if prompt and cli != 'claude':
            from pylib.foreman import common
            if not common.pending_put(prompt + '\n', directory=os.path.join(info['foremanDir'], 'pending')):
                raise refuse(f'could not write card {card} to the Foreman wake queue, so the Foreman was not started', 503, 'card-not-queued')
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

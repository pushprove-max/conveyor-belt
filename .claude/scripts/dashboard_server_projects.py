# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: admin-only HTTP routes for adding and creating projects (/api/projects/*), run on the
# Conveyor host over ssh (two-machine) or locally (one machine). Handler (dashboard_server_handler.py) inherits
# Projects after Terms and before Plans.
#   GET  /api/projects/options       admin: `conveyor.sh project options --json` (starters and GitHub sign-in state)
#   POST /api/projects/inspect       admin, own_page: `conveyor.sh project inspect <target> --json`
#   POST /api/projects/test          admin, own_page: unsaved tracker connection test via `conveyor.sh tracker test`
#   POST /api/projects/start         admin, own_page: start `project add|create` (202 with job id; 409 if one runs)
#   GET  /api/projects/job?id=<id>   admin: `conveyor.sh project status <id> --json` (+ host.json update on remote done)
#   POST /api/projects/retry         admin, own_page: `conveyor.sh project retry <id>` (202 with job id)
# Answers and tokens go on stdin only; tokens are never written to files, command arguments, logs, or responses.
import fcntl
import json
import os
import posixpath
import re
import shlex
import stat
import sys
import tempfile
import urllib.parse

import dashboard_server_auth as _auth
import dashboard_server_base as _base
import dashboard_server_control as _control
import dashboard_server_pages as _pages
import dashboard_server_tracker as _tracker
import dashboard_server_update as _update

MAX_PROJECTS_BODY = 64 * 1024
PROJECTS_READ_LIMIT = 30
PROJECTS_INSPECT_LIMIT = 90
PROJECTS_TEST_LIMIT = 45
PROJECTS_START_LIMIT = 45
PROJECTS_ADMIN_MSG = 'only an admin adds or creates projects'

JOB_ID_RE = re.compile(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,80}$')
HOST_NAME_RE = re.compile(r'^[A-Za-z0-9._-]+$')
HOST_PATH_RE = re.compile(r'^/[^\x00-\x1f\x7f]*$')
RUNNING_JOB_RE = re.compile(r'project job ([A-Za-z0-9][A-Za-z0-9._-]{0,80}) is already running')

_ADD_KEYS = frozenset({'kind', 'target', 'answers', 'token'})
_CREATE_KEYS = frozenset({'kind', 'name', 'folder', 'starter', 'home', 'public', 'answers', 'token'})
_ADD_ANSWER_KEYS = frozenset({'name', 'targetDir', 'setupArgs', 'tracker', 'authRef', 'preset', 'commitPack'})
_CREATE_ANSWER_KEYS = frozenset({'setupArgs', 'tracker', 'authRef', 'preset', 'commitPack'})
_TEST_KEYS = frozenset({'tracker', 'auth', 'remoteUrl', 'authOnly'})
_INSPECT_KEYS = frozenset({'target'})
_RETRY_KEYS = frozenset({'id', 'token'})

_PROJECT_TEST_DRIVER = _tracker._AUGMENT_CHECKS_PY + r'''
import json, os, shutil, subprocess, sys, tempfile, time
if sys.path[:1] == [""]:
    del sys.path[0]

def redact(text, secret):
    if secret and isinstance(text, str):
        return text.replace(secret, "[redacted]")
    return text

t0 = time.monotonic()
payload = json.loads(sys.stdin.read() or "{}")
engine = payload["engine"]
cfg = dict(payload.get("tracker") or {"type": "github"})
draft_auth = payload.get("auth")
remote_url = payload.get("remoteUrl")
auth_only = bool(payload.get("authOnly", False))
ttype = cfg.get("type", "github")
cfg["type"] = ttype

def fail_bad_remote(detail):
    ms = int((time.monotonic() - t0) * 1000)
    sys.stdout.write(json.dumps({"rc": 2, "stdout": "", "stderr": detail, "latencyMs": ms}) + "\n")
    sys.exit(0)

if remote_url:
    from pylib.forge.slug import parse_remote
    from pylib.projectcheck import apply_remote_defaults
    try:
        parsed_remote = parse_remote(remote_url)
    except ValueError as e:
        fail_bad_remote(f"invalid remoteUrl: {e}")
    cfg = apply_remote_defaults(cfg, parsed_remote)

orig_forge = cfg.get("forge", "auto")
linear_remote_url = remote_url if (ttype == "linear" and remote_url and orig_forge != "none") else None
if linear_remote_url is not None:
    cfg["forge"] = "none"

secret = None
env = dict(os.environ)
env.pop("CONVEYOR_TRACKER_TOKEN_HOST", None)
env.pop("CONVEYOR_MAIN", None)

def fail_auth(detail):
    ms = int((time.monotonic() - t0) * 1000)
    data = {
        "ok": False, "type": ttype, "host": cfg.get("host"),
        "repo": cfg.get("repo") or cfg.get("project"), "visibility": None,
        "latencyMs": ms,
        "checks": [
            {"name": "auth", "ok": False, "detail": detail},
            {"name": "access", "ok": False, "detail": "skipped until authenticated"},
            {"name": "labels", "ok": False, "detail": "skipped until authenticated"},
            {"name": "visibility", "ok": False, "detail": "fail-closed to public until verified"},
        ],
    }
    sys.stdout.write(json.dumps({"rc": 0, "stdout": json.dumps(data), "stderr": "", "latencyMs": ms}) + "\n")
    sys.exit(0)

if isinstance(draft_auth, dict):
    cfg.pop("authRef", None)
    method = draft_auth.get("method")
    if method == "env":
        ev = draft_auth.get("envVar") or ""
        tok = os.environ.get(ev, "")
        if not tok:
            fail_auth(f"env var {ev} is not set on host")
        secret = tok
    elif method == "token":
        tok = draft_auth.get("token") or ""
        if not tok:
            fail_auth("no credentials configured")
        secret = tok
    elif method != "cli":
        fail_auth("no credentials configured")

tmpdir = tempfile.mkdtemp(prefix="conveyor-proj-test-")
try:
    os.chmod(tmpdir, 0o700)
    if auth_only:
        spec_path = os.path.join(tmpdir, "spec.json")
        fd = os.open(spec_path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            json.dump({"tracker": cfg, "authOnly": True}, fh, separators=(",", ":"))
        cmd = [sys.executable, "-S", "-m", "pylib.project", "_check-tracker", "--spec", spec_path]
        run = subprocess.run(cmd, cwd=tmpdir, env=env, capture_output=True, text=True, timeout=40, check=False)
    else:
        cfg_path = os.path.join(tmpdir, "tracker.json")
        fd = os.open(cfg_path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            json.dump(cfg, fh, separators=(",", ":"))
        cmd = ["bash", os.path.join(engine, "conveyor", "conveyor.sh"), "tracker", "test", "--config", cfg_path, "--json"]
        if secret is not None:
            cmd.append("--token-stdin")
        run = subprocess.run(
            cmd, cwd=tmpdir, env=env,
            input=secret if secret is not None else None,
            capture_output=True, text=True, timeout=40, check=False,
        )
finally:
    shutil.rmtree(tmpdir, ignore_errors=True)

stdout = redact(run.stdout or "", secret)
stderr = redact(run.stderr or "", secret)
if run.returncode != 2 and stdout.strip():
    try:
        parsed = json.loads(stdout)
    except ValueError:
        parsed = None
    if isinstance(parsed, dict) and isinstance(parsed.get("checks"), list):
        checks = parsed["checks"]
        if auth_only:
            by_n = {c.get("name"): c for c in checks if isinstance(c, dict)}
            if bool(by_n.get("auth", {}).get("ok")):
                vis_hint = cfg.get("visibility")
                vis_detail = f"{vis_hint} (set when repository is created)" if vis_hint in ("public", "private") else "set when repository is created"
                checks = list(checks) + [
                    {"name": "access", "ok": True, "detail": "skipped until repository is created"},
                    {"name": "labels", "ok": True, "detail": "skipped until repository is created"},
                    {"name": "visibility", "ok": True, "detail": vis_detail},
                ]
            else:
                checks = list(checks) + [
                    {"name": "access", "ok": False, "detail": "skipped until authenticated"},
                    {"name": "labels", "ok": False, "detail": "skipped until authenticated"},
                    {"name": "visibility", "ok": False, "detail": "fail-closed to public until verified"},
                ]
            parsed.setdefault("type", ttype)
            parsed.setdefault("host", cfg.get("host") or "github.com")
            parsed.setdefault("repo", cfg.get("repo"))
        if linear_remote_url is not None:
            from pylib.tracker.linear_config import forge_pairing_check
            forge_check = forge_pairing_check(orig_forge, "origin", remote_url=linear_remote_url)
            checks = [forge_check if isinstance(item, dict) and item.get("name") == "forge" else item for item in checks]
        checks = augment_tracker_checks(ttype, cfg, parsed.get("visibility"), checks)
        parsed["checks"] = checks
        parsed["ok"] = bool(checks) and all(bool(c.get("ok")) for c in checks if isinstance(c, dict))
        stdout = redact(json.dumps(parsed, separators=(",", ":")), secret)

ms = int((time.monotonic() - t0) * 1000)
out = {
    "rc": run.returncode,
    "stdout": stdout,
    "stderr": stderr,
    "latencyMs": ms,
}
sys.stdout.write(json.dumps(out, separators=(",", ":")) + "\n")
'''

_PROJECT_JOB_DRIVER = r'''
import json, os, shutil, subprocess, sys, tempfile
if sys.path[:1] == [""]:
    del sys.path[0]

def redact(text, secret):
    if secret and isinstance(text, str):
        return text.replace(secret, "[redacted]")
    return text

payload = json.loads(sys.stdin.read() or "{}")
engine = payload["engine"]
cli_args = list(payload["cliArgs"])
answers = payload.get("answers")
token = payload.get("token")
env = dict(os.environ)
env.pop("CONVEYOR_MAIN", None)

tmpdir = None
try:
    cmd = ["bash", os.path.join(engine, "conveyor", "conveyor.sh"), "project", *cli_args]
    if answers is not None:
        tmpdir = tempfile.mkdtemp(prefix="conveyor-proj-start-")
        os.chmod(tmpdir, 0o700)
        ans_path = os.path.join(tmpdir, "answers.json")
        fd = os.open(ans_path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            json.dump(answers, fh, separators=(",", ":"))
        cmd.extend(["--answers", ans_path])
    if token is not None:
        cmd.append("--token-stdin")
    run = subprocess.run(
        cmd, env=env,
        input=token if token is not None else None,
        capture_output=True, text=True, timeout=40, check=False,
    )
finally:
    if tmpdir is not None:
        shutil.rmtree(tmpdir, ignore_errors=True)

out = {
    "rc": run.returncode,
    "stdout": redact(run.stdout or "", token),
    "stderr": redact(run.stderr or "", token),
}
sys.stdout.write(json.dumps(out, separators=(",", ":")) + "\n")
'''


def _redact_secret(val, secret):
    if not secret:
        return val
    if isinstance(val, str):
        return val.replace(secret, '[redacted]')
    if isinstance(val, list):
        return [_redact_secret(v, secret) for v in val]
    if isinstance(val, dict):
        return {k: _redact_secret(v, secret) for k, v in val.items()}
    return val


def _project_mod():
    _tracker._tracker_auth_mod()  # ensures PLUGIN_ROOT/conveyor is on sys.path
    from pylib import project
    return project


def _slug_mod():
    _tracker._tracker_auth_mod()  # ensures PLUGIN_ROOT/conveyor is on sys.path
    from pylib.forge import slug
    return slug


def _looks_like_url(raw):
    if '://' in raw:
        return True
    return '@' in raw and not raw.startswith(('/', './', '../'))


def _validate_target_text(raw, label='target'):
    if not isinstance(raw, str) or not raw or len(raw) > 1024:
        return None, f'{label} must be a non-empty string up to 1024 characters'
    if _tracker._has_ctrl(raw) or raw.startswith('-'):
        return None, f'{label} must not start with - or contain control characters'
    return raw, None


def _validate_url_no_creds(raw, label):
    val, err = _validate_target_text(raw, label)
    if err:
        return None, err
    proj = _project_mod()
    try:
        return proj._validate_url_no_creds(val), None
    except proj._UsageError as e:
        msg = str(e)
        return None, msg if label == 'target' else f'{label}: {msg}'


def _is_local_remote(raw):
    return raw.startswith(('/', './', '../', '~/')) or raw.lower().startswith('file://')


def _validate_remote_scheme(val, parsed, scheme, label):
    if scheme == 'file':
        if parsed.username is not None or parsed.password is not None or '@' in parsed.netloc:
            return None, f'{label}: repository address must not contain credentials'
        return val, None
    if any(c.isspace() for c in val) or '\\' in val:
        return None, f'{label}: repository address contains invalid characters'
    userinfo = parsed.netloc.rsplit('@', 1)[0] if '@' in parsed.netloc else ''
    if scheme == 'git+ssh':
        has_creds = parsed.password is not None or ':' in userinfo
    else:
        has_creds = parsed.username is not None or parsed.password is not None or '@' in parsed.netloc
    if has_creds:
        return None, f'{label}: repository address must not contain credentials'
    if _slug_mod().parse_remote(val) is None:
        return None, f'{label}: invalid repository address'
    return val, None


def _validate_remote_url(raw, label='remoteUrl'):
    val, err = _validate_target_text(raw, label)
    if err:
        return None, err
    if '://' in val:
        try:
            parsed = urllib.parse.urlsplit(val)
            scheme = parsed.scheme.lower()
            _ = parsed.hostname
            _ = parsed.port
        except ValueError:
            return None, f'{label}: invalid repository address'
        if scheme in ('file', 'http', 'git', 'git+ssh'):
            return _validate_remote_scheme(val, parsed, scheme, label)
        return _validate_url_no_creds(val, label)
    if _is_local_remote(val):
        return val, None
    return _validate_url_no_creds(val, label)


def _validate_folder_path(raw, label='folder'):
    if not isinstance(raw, str) or not raw or not os.path.isabs(raw) or len(raw) > 1024:
        return None, f'{label} must be a non-empty absolute path'
    if _tracker._has_ctrl(raw) or '..' in raw.split('/'):
        return None, f'{label} must not contain .. or control characters'
    return raw, None


def _validate_token_opt(body):
    if 'token' not in body or body['token'] is None:
        return None, None
    tauth = _tracker._tracker_auth_mod()
    try:
        return tauth._validate_token(body['token']), None
    except tauth.AuthError as e:
        return None, str(e)


def _validate_auth_ref_fields(raw, tauth):
    ref = tauth._validate_ref(raw.get('ref'))
    ttype = raw.get('type')
    method = raw.get('method')
    if not isinstance(ttype, str) or ttype not in tauth.AUTH_TYPES:
        return None, f'answers.authRef.type must be one of {", ".join(tauth.AUTH_TYPES)}'
    if not isinstance(method, str) or method not in tauth.AUTH_METHODS:
        return None, f'answers.authRef.method must be one of {", ".join(tauth.AUTH_METHODS)}'
    clean = {'ref': ref, 'type': ttype, 'method': method}
    for field in ('host', 'org'):
        if field in raw and raw[field] not in (None, ''):
            clean[field] = tauth._validate_opt_coord(raw[field], f'answers.authRef.{field}')
    if method == 'env':
        if 'envVar' not in raw:
            return None, "answers.authRef.method 'env' requires envVar"
        clean['envVar'] = tauth._validate_env_var(raw['envVar'])
    elif 'envVar' in raw:
        return None, f"answers.authRef.method '{method}' must not include envVar"
    return clean, None


def _check_auth_ref_match(clean, tracker, has_token):
    if has_token and clean['method'] != 'token':
        return "token is only valid when answers.authRef.method is 'token'"
    if isinstance(tracker, dict):
        if tracker['type'] != clean['type']:
            return 'answers.tracker.type must match answers.authRef.type'
        if tracker.get('authRef') is not None and tracker['authRef'] != clean['ref']:
            return 'answers.tracker.authRef must match answers.authRef.ref'
    return None


def _validate_auth_ref_answer(raw, tracker, has_token):
    if raw is None:
        return None, ("token requires answers.authRef with method 'token'" if has_token else None)
    if not isinstance(raw, dict):
        return None, 'answers.authRef must be a JSON object'
    if 'token' in raw:
        return None, 'answers.authRef must not contain a token; pass token at the top level'
    tauth = _tracker._tracker_auth_mod()
    err = _base.check_extra(raw, (set(tauth._ENTRY_KEYS) - {'token'}) | {'ref'}, 'answers.authRef.')
    if err:
        return None, err
    try:
        clean, ferr = _validate_auth_ref_fields(raw, tauth)
    except tauth.AuthError as e:
        return None, str(e)
    if ferr:
        return None, ferr
    merr = _check_auth_ref_match(clean, tracker, has_token)
    return (None, merr) if merr else (clean, None)


def _validate_answers(raw, allowed_keys, has_token):
    if raw is None:
        raw = {}
    if not isinstance(raw, dict):
        return None, 'answers must be a JSON object'
    err = _base.check_extra(raw, allowed_keys, 'answers.')
    if err:
        return None, err
    if _project_mod()._contains_key(raw, 'token'):
        return None, 'answers must not contain a token field; pass token at the top level'
    clean = dict(raw)
    tracker = None
    if clean.get('tracker') is not None:
        tracker, terr = _tracker._validate_tracker(clean['tracker'])
        if terr:
            return None, terr
        clean['tracker'] = tracker
    auth_ref, aerr = _validate_auth_ref_answer(clean.get('authRef'), tracker, has_token)
    if aerr:
        return None, aerr
    if auth_ref is not None:
        clean['authRef'] = auth_ref
    return clean, None


def _validate_inspect_body(body):
    err = _base.check_extra(body, _INSPECT_KEYS)
    if err:
        return None, err
    target, terr = _validate_target_text(body.get('target'))
    if terr:
        return None, terr
    if _looks_like_url(target):
        target, terr = _validate_url_no_creds(target, 'target')
        if terr:
            return None, terr
    return {'target': target}, None


def _validate_test_auth(tracker, auth):
    if auth is None:
        return None
    if auth['type'] != tracker['type']:
        return 'auth.type must match tracker.type'
    if tracker.get('authRef') is not None and tracker['authRef'] != auth['ref']:
        return 'tracker.authRef must match auth.ref'
    if tracker['type'] == 'local' and auth['method'] == 'token':
        return "token auth is not supported for tracker type 'local'"
    return None


def _validate_test_auth_only(body, tracker, auth):
    auth_only = body.get('authOnly', False)
    if not isinstance(auth_only, bool):
        return None, 'authOnly must be a boolean'
    if auth_only:
        if tracker['type'] != 'github':
            return None, "authOnly is only supported for tracker type 'github'"
        if auth is not None and auth['method'] != 'cli':
            return None, 'authOnly is only supported with CLI authentication'
    return auth_only, None


def _validate_test_body(body):
    err = _base.check_extra(body, _TEST_KEYS)
    if err:
        return None, err
    tracker, terr = _tracker._validate_tracker(body.get('tracker'))
    if terr:
        return None, terr
    auth, aerr = _tracker._validate_auth(body.get('auth'), tracker['type'])
    if aerr:
        return None, aerr
    auerr = _validate_test_auth(tracker, auth)
    if auerr:
        return None, auerr
    remote_url = None
    if body.get('remoteUrl') is not None:
        remote_url, rerr = _validate_remote_url(body['remoteUrl'], 'remoteUrl')
        if rerr:
            return None, rerr
    auth_only, aoerr = _validate_test_auth_only(body, tracker, auth)
    if aoerr:
        return None, aoerr
    return {'tracker': tracker, 'auth': auth, 'remoteUrl': remote_url, 'authOnly': auth_only}, None


def _validate_start_add(body, token):
    err = _base.check_extra(body, _ADD_KEYS)
    if err:
        return None, err
    target, target_err = _validate_target_text(body.get('target'))
    if target_err:
        return None, target_err
    if _looks_like_url(target):
        target, target_err = _validate_url_no_creds(target, 'target')
        if target_err:
            return None, target_err
    answers, aerr = _validate_answers(body.get('answers'), _ADD_ANSWER_KEYS, token is not None)
    if aerr:
        return None, aerr
    return {'kind': 'add', 'cliArgs': ['add', target], 'answers': answers, 'token': token, 'ruling': _slug_mod().redact_remote_url(target)}, None


def _validate_url_or_choice(raw, choices, label):
    if raw in choices:
        return raw, raw, None
    val, err = _validate_url_no_creds(raw, label)
    return (None, None, err) if err else (val, _slug_mod().redact_remote_url(val), None)


def _validate_create_flags(body, home, token):
    is_public = body.get('public', False)
    if not isinstance(is_public, bool):
        return None, 'public must be a boolean'
    if is_public and home != 'github':
        return None, "public is only supported when home is 'github'"
    if token is not None and home in ('local', 'github'):
        return None, f"token is not supported when home is '{home}'"
    return is_public, None


def _validate_start_create(body, token):
    err = _base.check_extra(body, _CREATE_KEYS)
    if err:
        return None, err
    name = body.get('name')
    if not isinstance(name, str) or not HOST_NAME_RE.fullmatch(name) or name in ('.', '..'):
        return None, "name must match ^[A-Za-z0-9._-]+$ and not be '.' or '..'"
    folder, ferr = _validate_folder_path(body.get('folder'), 'folder')
    if ferr:
        return None, ferr
    starter, safe_starter, serr = _validate_url_or_choice(body.get('starter'), ('node', 'python'), 'starter')
    if serr:
        return None, serr
    home, safe_home, herr = _validate_url_or_choice(body.get('home'), ('github', 'local'), 'home')
    if herr:
        return None, herr
    is_public, flerr = _validate_create_flags(body, home, token)
    if flerr:
        return None, flerr
    answers, aerr = _validate_answers(body.get('answers'), _CREATE_ANSWER_KEYS, token is not None)
    if aerr:
        return None, aerr
    cli_args = ['create', '--name', name, '--folder', folder, '--starter', starter, '--home', home]
    if is_public:
        cli_args.append('--public')
    return {'kind': 'create', 'cliArgs': cli_args, 'answers': answers, 'token': token, 'ruling': f'{name} (home={safe_home}, starter={safe_starter})'}, None


def _validate_start_body(body):
    kind = body.get('kind')
    if kind not in ('add', 'create'):
        return None, 'kind must be add or create'
    token, terr = _validate_token_opt(body)
    if terr:
        return None, terr
    return _validate_start_add(body, token) if kind == 'add' else _validate_start_create(body, token)


def _validate_retry_body(body):
    err = _base.check_extra(body, _RETRY_KEYS)
    if err:
        return None, err
    job_id = body.get('id')
    if not isinstance(job_id, str) or not JOB_ID_RE.fullmatch(job_id):
        return None, 'id must be a valid project job id'
    token, terr = _validate_token_opt(body)
    if terr:
        return None, terr
    return {'id': job_id, 'token': token}, None


def _host_py_script(engine, driver_src):
    q = shlex.quote
    return f'{_base.portable_path(engine)}PYTHONPATH={q(engine + "/conveyor")} python3 -S -c {q(driver_src)}'


def _host_records_list(doc):
    raw_records = doc.get('records')
    if 'records' in doc and raw_records is not None:
        if not isinstance(raw_records, list):
            raise TypeError('conveyor/host.json records must be a list')
        return list(raw_records)
    if isinstance(doc.get('main'), str) and doc['main']:
        return [{'repo': 'project', 'main': doc['main']}]
    return []


def _write_host_atomic(hpath, doc, mode):
    _tracker._tracker_auth_mod()  # ensures PLUGIN_ROOT/conveyor is on sys.path
    from pylib.tables import flushed
    tfd, tmp = tempfile.mkstemp(dir=os.path.dirname(hpath), prefix='.host.json.')
    try:
        with os.fdopen(tfd, 'w', encoding='utf-8') as fh:
            json.dump(doc, fh, indent=2)
            fh.write('\n')
            fh.flush()
            flushed(fh.fileno())
        os.chmod(tmp, mode)
        os.replace(tmp, hpath)
    except OSError:
        try:
            os.remove(tmp)
        except OSError:
            pass
        raise


def _read_host_doc_locked(hpath):
    if os.path.islink(hpath):
        raise ValueError('conveyor/host.json must not be a symlink')
    fd = os.open(hpath, os.O_RDONLY | getattr(os, 'O_NOFOLLOW', 0))
    with os.fdopen(fd, encoding='utf-8') as fh:
        mode = stat.S_IMODE(os.fstat(fh.fileno()).st_mode)
        doc = json.loads(fh.read())
    if not isinstance(doc, dict):
        raise TypeError('conveyor/host.json must be a JSON object')
    return doc, mode


def _ensure_host_record(repo_name, target_dir):
    """Idempotently append {repo, main} to the Board's own host.json under $HOST.lock (atomic replace).
    Returns True if added, False if a record for target_dir already exists; raises ValueError/TypeError/OSError on
    unsafe files or conflicting repo names."""
    if not isinstance(repo_name, str) or not HOST_NAME_RE.fullmatch(repo_name) or repo_name in ('.', '..'):
        raise ValueError('finished job returned an invalid project name')
    if not isinstance(target_dir, str) or not HOST_PATH_RE.fullmatch(target_dir):
        raise ValueError('finished job returned an invalid targetDir')
    hpath = _control.host_path()
    os.makedirs(os.path.dirname(hpath), mode=0o700, exist_ok=True)
    lfd = os.open(hpath + '.lock', os.O_CREAT | os.O_WRONLY | getattr(os, 'O_NOFOLLOW', 0), 0o600)
    try:
        fcntl.flock(lfd, fcntl.LOCK_EX)
        doc, mode = _read_host_doc_locked(hpath)
        records = _host_records_list(doc)
        want_main = target_dir.rstrip('/') or '/'
        if any(isinstance(r, dict) and isinstance(r.get('main'), str) and (r['main'].rstrip('/') or '/') == want_main for r in records):
            return False
        if any(isinstance(r, dict) and r.get('repo') == repo_name for r in records):
            raise ValueError(f'conveyor/host.json already has a different record named {repo_name}')
        records.append({'repo': repo_name, 'main': target_dir})
        doc['records'] = records
        _write_host_atomic(hpath, doc, mode)
    finally:
        os.close(lfd)
    # Re-read through hostfile.sh so the updated file is verified and cached cleanly.
    _control.read_host_file(_control.board_main())
    return True


def _conflict_payload(msg):
    match = RUNNING_JOB_RE.search(msg)
    if match:
        return {'error': msg, 'runningJobId': match.group(1)}
    return {'error': msg}


def _default_folder_base(records):
    for main in (records or {}).values():
        if not isinstance(main, str) or not HOST_PATH_RE.fullmatch(main):
            continue
        clean = main.rstrip('/')
        if not clean or '..' in clean.split('/'):
            continue
        parent = posixpath.dirname(clean)
        if parent and parent != '/' and HOST_PATH_RE.fullmatch(parent):
            return parent
    return None


class Projects:
    """Mixin adding /api/projects/* routes to Handler (between Terms and Plans in MRO)."""

    def do_GET(self):
        path = urllib.parse.urlsplit(self.path).path
        if path.startswith('/api/projects/'):
            return self.projects_get(path)
        return super().do_GET()

    def do_POST(self):
        path = urllib.parse.urlsplit(self.path).path
        if path.startswith('/api/projects/'):
            return self.projects_post(path)
        return super().do_POST()

    def _projects_reply_err(self, code, msg):
        return self.json_reply(code, {'error': msg}, {'Cache-Control': 'no-store'})

    def _projects_host(self):
        try:
            host, target, engine, _records = _control.conveyor_host()
        except ValueError as e:
            self._projects_reply_err(503, str(e))
            return None
        return host, target, engine

    def _authorize_project_get(self):
        user = self.authed()
        if not user:
            self._projects_reply_err(401, 'log in to manage projects')
            return None
        if not _auth.is_admin(user):
            self._projects_reply_err(403, PROJECTS_ADMIN_MSG)
            return None
        return user

    def _authorize_project_post(self, validator):
        if not self.own_page():
            self.send_error(403)
            return None
        user = self.authed()
        if not user:
            self._projects_reply_err(401, 'log in to manage projects')
            return None
        if not _auth.is_admin(user):
            self._projects_reply_err(403, PROJECTS_ADMIN_MSG)
            return None
        body = self.json_body(MAX_PROJECTS_BODY)
        if body is None:
            return None
        data, err = validator(body)
        if err:
            self._projects_reply_err(400, err)
            return None
        if self.authed() != user:
            self._projects_reply_err(401, 'log in to manage projects')
            return None
        if not _auth.is_admin(user):
            self._projects_reply_err(403, PROJECTS_ADMIN_MSG)
            return None
        return user, data

    def _projects_job_driver(self, host, target, engine, cli_args, answers=None, token=None):
        script = _host_py_script(engine, _PROJECT_JOB_DRIVER)
        stdin_text = json.dumps(
            {'engine': engine, 'cliArgs': cli_args, 'answers': answers, 'token': token},
            separators=(',', ':'),
        )
        err, run = self._tracker_exec(host, target, script, stdin_text, PROJECTS_START_LIMIT)
        if err:
            return err, None
        try:
            obj = json.loads(_update._last_err_line(run.stdout, ''))
        except ValueError:
            return (502, _redact_secret(_update._last_err_line(run.stderr, f'{host} gave invalid JSON'), token)), None
        if not isinstance(obj, dict) or not isinstance(obj.get('rc'), int):
            return (502, f'{host} gave an unexpected response shape'), None
        obj['stdout'] = _redact_secret(obj.get('stdout') or '', token)
        obj['stderr'] = _redact_secret(obj.get('stderr') or '', token)
        return None, obj

    def _projects_get_options(self):
        if urllib.parse.urlsplit(self.path).query:
            return self._projects_reply_err(400, 'options accepts no query parameters')
        try:
            host, target, engine, records = _control.conveyor_host()
        except ValueError as e:
            return self._projects_reply_err(503, str(e))
        q = shlex.quote
        script = f'{_base.portable_path(engine)}env -u CONVEYOR_MAIN bash {q(engine + "/conveyor/conveyor.sh")} project options --json'
        err, run = self._tracker_exec(host, target, script, None, PROJECTS_READ_LIMIT)
        if err:
            return self._projects_reply_err(*err)
        if run.returncode != 0:
            code = 400 if run.returncode == 2 else 502
            return self._projects_reply_err(code, _update._last_err_line(run.stderr, f'{host} refused it (exit {run.returncode})'))
        try:
            data = json.loads(run.stdout)
        except ValueError:
            return self._projects_reply_err(502, f'{host} returned invalid JSON')
        if not isinstance(data, dict):
            return self._projects_reply_err(502, f'{host} returned an unexpected JSON shape')
        if 'folderBase' not in data:
            base = _default_folder_base(records)
            if base:
                data['folderBase'] = base
        return self.json_reply(200, data, {'Cache-Control': 'no-store'})

    def _record_finished_remote(self, data):
        try:
            added = _ensure_host_record(data.get('name'), data.get('targetDir'))
        except (OSError, ValueError, TypeError) as e:
            return self._projects_reply_err(500, f'job finished, but could not update host.json: {e}')
        if added:
            _base.drop_history_key(self.directory)
            _pages.drop_reads()
        return None

    def _projects_get_job(self):
        qs, qerr = _tracker._parse_query(self.path, ('id',), required=('id',))
        if qerr:
            return self._projects_reply_err(400, qerr)
        job_id = qs['id']
        if not JOB_ID_RE.fullmatch(job_id):
            return self._projects_reply_err(400, 'id must be a valid project job id')
        info = self._projects_host()
        if info is None:
            return None
        host, target, engine = info
        q = shlex.quote
        script = f'{_base.portable_path(engine)}env -u CONVEYOR_MAIN bash {q(engine + "/conveyor/conveyor.sh")} project status {q(job_id)} --json'
        err, run = self._tracker_exec(host, target, script, None, PROJECTS_READ_LIMIT)
        if err:
            return self._projects_reply_err(*err)
        if run.returncode != 0:
            msg = _update._last_err_line(run.stderr, f'{host} refused it (exit {run.returncode})')
            if 'not found' in msg.lower():
                return self._projects_reply_err(404, msg)
            return self._projects_reply_err(400 if run.returncode == 2 else 502, msg)
        try:
            data = json.loads(run.stdout)
        except ValueError:
            return self._projects_reply_err(502, f'{host} returned invalid JSON')
        if not isinstance(data, dict):
            return self._projects_reply_err(502, f'{host} returned an unexpected JSON shape')
        if target is not None and data.get('state') == 'done' and self._record_finished_remote(data) is not None:
            return None
        return self.json_reply(200, data, {'Cache-Control': 'no-store'})

    def _projects_post_inspect(self, data):
        info = self._projects_host()
        if info is None:
            return None
        host, target, engine = info
        q = shlex.quote
        script = f'{_base.portable_path(engine)}env -u CONVEYOR_MAIN bash {q(engine + "/conveyor/conveyor.sh")} project inspect {q(data["target"])} --json'
        err, run = self._tracker_exec(host, target, script, None, PROJECTS_INSPECT_LIMIT)
        if err:
            return self._projects_reply_err(*err)
        if run.returncode != 0:
            msg = _update._last_err_line(run.stderr, f'{host} refused inspect (exit {run.returncode})')
            return self._projects_reply_err(400 if run.returncode == 2 else 409, msg)
        try:
            out = json.loads(run.stdout)
        except ValueError:
            return self._projects_reply_err(502, f'{host} returned invalid JSON')
        if not isinstance(out, dict):
            return self._projects_reply_err(502, f'{host} returned an unexpected JSON shape')
        return self.json_reply(200, out, {'Cache-Control': 'no-store'})

    def _projects_post_test(self, data):
        info = self._projects_host()
        if info is None:
            return None
        host, target, engine = info
        secret = data['auth'].get('token') if isinstance(data.get('auth'), dict) else None
        script = _host_py_script(engine, _PROJECT_TEST_DRIVER)
        stdin_text = json.dumps(
            {
                'engine': engine,
                'tracker': data['tracker'],
                'auth': data['auth'],
                'remoteUrl': data['remoteUrl'],
                'authOnly': bool(data.get('authOnly')),
            },
            separators=(',', ':'),
        )
        err, run = self._tracker_exec(host, target, script, stdin_text, PROJECTS_TEST_LIMIT)
        if err:
            return self._projects_reply_err(err[0], _redact_secret(err[1], secret))
        try:
            wrap = json.loads(_update._last_err_line(run.stdout, ''))
        except ValueError:
            return self._projects_reply_err(502, _redact_secret(_update._last_err_line(run.stderr, f'{host} gave invalid JSON'), secret))
        if not isinstance(wrap, dict) or not isinstance(wrap.get('rc'), int):
            return self._projects_reply_err(502, f'{host} gave an unexpected response shape')
        rc = wrap['rc']
        stdout = _redact_secret(wrap.get('stdout') or '', secret)
        stderr = _redact_secret(wrap.get('stderr') or '', secret)
        if rc == 2:
            return self._projects_reply_err(400, _update._last_err_line(stderr, 'invalid tracker test request'))
        try:
            parsed = json.loads(stdout)
        except ValueError:
            return self._projects_reply_err(502, _update._last_err_line(stderr, f'{host} returned invalid JSON'))
        if not isinstance(parsed, dict):
            return self._projects_reply_err(502, f'{host} returned an unexpected JSON shape')
        parsed = _redact_secret(parsed, secret)
        checks = _tracker._normalize_checks(parsed.get('checks'))
        resp = {
            'ok': bool(parsed.get('ok')) and all(c['ok'] for c in checks),
            'type': parsed.get('type', data['tracker']['type']),
            'host': parsed.get('host'),
            'repo': parsed.get('repo'),
            'visibility': parsed.get('visibility'),
            'latencyMs': parsed.get('latencyMs', wrap.get('latencyMs')),
            'checks': checks,
        }
        return self.json_reply(200, resp, {'Cache-Control': 'no-store'})

    def _projects_post_start(self, data, user):
        info = self._projects_host()
        if info is None:
            return None
        host, target, engine = info
        err, obj = self._projects_job_driver(
            host, target, engine, data['cliArgs'], answers=data['answers'], token=data['token'],
        )
        if err:
            return self._projects_reply_err(err[0], _redact_secret(err[1], data['token']))
        if obj['rc'] != 0:
            msg = _update._last_err_line(obj['stderr'], f'{host} refused project {data["kind"]} (exit {obj["rc"]})')
            if obj['rc'] == 2:
                return self._projects_reply_err(400, msg)
            if 'already running' in msg.lower():
                return self.json_reply(409, _conflict_payload(msg), {'Cache-Control': 'no-store'})
            return self._projects_reply_err(409 if obj['rc'] == 1 else 502, msg)
        job_id = _update._last_err_line(obj['stdout'], '')
        if not JOB_ID_RE.fullmatch(job_id):
            return self._projects_reply_err(502, f'{host} returned no valid project job id')
        try:
            _control.log_ruling(f'Board project {data["kind"]}', f'{job_id} ({data["ruling"]})', user)
        except OSError:
            return self.json_reply(
                500, {'error': f'job {job_id} started; ruling NOT logged', 'id': job_id},
                {'Cache-Control': 'no-store'},
            )
        print(f'dashboard: project {data["kind"]} {job_id} by {user} from {self.client_address[0]}', file=sys.stderr, flush=True)
        return self.json_reply(202, {'id': job_id, 'state': 'running'}, {'Cache-Control': 'no-store'})

    def _projects_post_retry(self, data, user):
        info = self._projects_host()
        if info is None:
            return None
        host, target, engine = info
        err, obj = self._projects_job_driver(
            host, target, engine, ['retry', data['id']], answers=None, token=data['token'],
        )
        if err:
            return self._projects_reply_err(err[0], _redact_secret(err[1], data['token']))
        if obj['rc'] != 0:
            msg = _update._last_err_line(obj['stderr'], f'{host} refused project retry (exit {obj["rc"]})')
            low = msg.lower()
            if 'not found' in low:
                return self._projects_reply_err(404, msg)
            if 'already running' in low:
                return self.json_reply(409, _conflict_payload(msg), {'Cache-Control': 'no-store'})
            if 'already finished' in low:
                return self._projects_reply_err(409, msg)
            return self._projects_reply_err(400 if obj['rc'] == 2 else 502, msg)
        job_id = _update._last_err_line(obj['stdout'], '') or data['id']
        if not JOB_ID_RE.fullmatch(job_id):
            return self._projects_reply_err(502, f'{host} returned no valid project job id')
        try:
            _control.log_ruling('Board project retry', job_id, user)
        except OSError:
            return self.json_reply(
                500, {'error': f'job {job_id} retried; ruling NOT logged', 'id': job_id},
                {'Cache-Control': 'no-store'},
            )
        print(f'dashboard: project retry {job_id} by {user} from {self.client_address[0]}', file=sys.stderr, flush=True)
        return self.json_reply(202, {'id': job_id, 'state': 'running'}, {'Cache-Control': 'no-store'})

    def projects_get(self, path):
        """Handle GET /api/projects/options and GET /api/projects/job?id=<id>."""
        if not self._authorize_project_get():
            return None
        if path == '/api/projects/options':
            return self._projects_get_options()
        if path == '/api/projects/job':
            return self._projects_get_job()
        return self.send_error(404)

    def projects_post(self, path):
        """Handle POST /api/projects/{inspect,test,start,retry}."""
        routes = {
            '/api/projects/inspect': (_validate_inspect_body, lambda d, _u: self._projects_post_inspect(d)),
            '/api/projects/test': (_validate_test_body, lambda d, _u: self._projects_post_test(d)),
            '/api/projects/start': (_validate_start_body, self._projects_post_start),
            '/api/projects/retry': (_validate_retry_body, self._projects_post_retry),
        }
        entry = routes.get(path)
        if entry is None:
            return self.send_error(404)
        validator, fn = entry
        authed = self._authorize_project_post(validator)
        if authed is None:
            return None
        user, data = authed
        return fn(data, user)

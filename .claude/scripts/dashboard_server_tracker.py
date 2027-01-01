# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: per-project Issue tracker HTTP routes (/api/tracker/*), run on the Conveyor host over ssh
# (two-machine) or locally (one machine). Handler (dashboard_server_handler.py) inherits Trackers.
#   GET    /api/tracker/config?repo=<repo>           any signed-in user: current tracker block, masked authRefs, active cards, detect hint
#   POST   /api/tracker/detect                       admin, own_page: run `conveyor.sh tracker detect --json` on project origin
#   POST   /api/tracker/test                         admin, own_page: test draft coordinates/auth without saving (4-point checks)
#   POST   /api/tracker/config                       admin, own_page: validate & atomically save tracker config (+ optional 0600 auth profile);
#                                                    refuses switching tracker.type while cards run (409) and holds open issues on switch
#   DELETE /api/tracker/auth?ref=<ref>[&repo=<repo>] admin, own_page: remove an unused machine-local authRef profile (409 if referenced)
#   GET    /api/tracker/local/issues[?repo=&state=]  admin: list local Markdown issues and labels
#   GET    /api/tracker/local/issues/<n>?repo=<repo> admin: read one local Markdown issue and comments
#   POST   /api/tracker/local/issues/check           admin, own_page: live issueform() check
#   POST   /api/tracker/local/issues                 admin, own_page: issueform() check and create in held or queue
#   PATCH  /api/tracker/local/issues/<n>             admin, own_page: edit title/body/labels/milestone, close, reopen
#   POST   /api/tracker/local/issues/<n>/comments    admin, own_page: append a comment
# Raw tokens are passed over stdin only, never written to .conveyor/project.json, never logged, and never echoed back.
import json
import os
import shlex
import subprocess
import sys
import urllib.parse

import dashboard_server_auth as _auth
import dashboard_server_base as _base
import dashboard_server_control as _control
import dashboard_server_ssh as _ssh
import dashboard_server_tracker_local as _local

MAX_TRACKER_BODY = 32 * 1024
TRACKER_READ_LIMIT = 30
TRACKER_TEST_LIMIT = 45
TRACKER_SAVE_LIMIT = 90
TRACKER_ADMIN_MSG = 'only an admin manages issue tracker settings'

TRACKER_SECRET_KEYS = frozenset({
    'token', 'apiKey', 'api_key', 'pat', 'password', 'passwd', 'secret', 'clientSecret',
})
TRACKER_CHECK_ORDER = ('auth', 'access', 'labels', 'visibility')
_SCHEMA_CACHE = {'path': None, 'mtime_ns': None, 'props': None}


def _tracker_auth_mod():
    """Import conveyor/pylib/tracker/auth.py directly from PLUGIN_ROOT (single source of truth)."""
    conveyor_dir = os.path.join(_control.PLUGIN_ROOT, 'conveyor')
    if conveyor_dir not in sys.path:
        sys.path.insert(0, conveyor_dir)
    from pylib.tracker import auth
    return auth


def _tracker_schema_props():
    """Read properties.tracker.properties from conveyor/schema/pack.schema.json (cached by mtime)."""
    schema_path = os.path.join(_control.PLUGIN_ROOT, 'conveyor', 'schema', 'pack.schema.json')
    mtime_ns = os.stat(schema_path).st_mtime_ns
    if _SCHEMA_CACHE['path'] == schema_path and _SCHEMA_CACHE['mtime_ns'] == mtime_ns:
        return _SCHEMA_CACHE['props']
    with open(schema_path, encoding='utf-8') as f:
        schema = json.load(f)
    props = schema['properties']['tracker']['properties']
    _SCHEMA_CACHE.update(path=schema_path, mtime_ns=mtime_ns, props=props)
    return props


def _has_ctrl(text):
    return any(ord(c) < 0x20 or 0x7F <= ord(c) <= 0x9F for c in text)


def _parse_query(path, allowed, required=()):
    qs = urllib.parse.parse_qs(urllib.parse.urlsplit(path).query, keep_blank_values=True)
    extra = set(qs) - set(allowed)
    if extra:
        return None, f'unknown query key(s): {", ".join(sorted(extra))}'
    out = {}
    for k in allowed:
        vals = qs.get(k)
        if not vals:
            if k in required:
                return None, f'missing query parameter {k}'
            continue
        if len(vals) != 1 or not vals[0]:
            return None, f'query parameter {k} must be given once with a non-empty value'
        out[k] = vals[0]
    return out, None


def _validate_str_schema(key, val, spec, tauth):
    min_len = spec.get('minLength', 0)
    if not isinstance(val, str) or len(val) < min_len or len(val) > 253 or _has_ctrl(val):
        return None, f'tracker.{key} must be a non-empty string up to 253 characters without control characters'
    if 'enum' in spec and val not in spec['enum']:
        return None, f'tracker.{key} must be one of {", ".join(spec["enum"])}'
    if key == 'authRef':
        try:
            tauth._validate_ref(val)
        except tauth.AuthError as e:
            return None, f'tracker.{key}: {e}'
    return val, None


def _validate_object_schema(key, val):
    if not isinstance(val, dict):
        return None, f'tracker.{key} must be a JSON object mapping state names to strings'
    clean = {}
    for sk, sv in val.items():
        if not isinstance(sk, str) or not sk or _has_ctrl(sk):
            return None, f'tracker.{key} keys must be non-empty strings'
        if not isinstance(sv, str) or not sv or _has_ctrl(sv):
            return None, f'tracker.{key}.{sk} must be a non-empty string'
        clean[sk] = sv
    return (clean if clean else None), None


def _validate_array_schema(key, val):
    if not isinstance(val, list) or not all(isinstance(x, str) and x and not _has_ctrl(x) for x in val):
        return None, f'tracker.{key} must be an array of non-empty strings'
    return list(val), None


def _validate_schema_value(key, val, spec, tauth):
    """Validate one tracker property value against its pack.schema.json definition."""
    kind = spec.get('type')
    if kind == 'string':
        return _validate_str_schema(key, val, spec, tauth)
    if kind == 'boolean':
        return (val, None) if type(val) is bool else (None, f'tracker.{key} must be a boolean')
    if kind == 'object':
        return _validate_object_schema(key, val)
    if kind == 'array':
        return _validate_array_schema(key, val)
    if kind == 'integer':
        return (val, None) if type(val) is int else (None, f'tracker.{key} must be an integer')
    if kind == 'number':
        ok = isinstance(val, (int, float)) and not isinstance(val, bool)
        return (val, None) if ok else (None, f'tracker.{key} must be a number')
    return val, None


def _validate_tracker(raw):
    """Validate and normalize a tracker config dict against pack.schema.json and auth.AUTH_TYPES; reject secrets."""
    if not isinstance(raw, dict):
        return None, 'tracker must be a JSON object'
    secrets = sorted(set(raw) & TRACKER_SECRET_KEYS)
    if secrets:
        return None, (
            f'secret key(s) {", ".join(secrets)} are not allowed in .conveyor/project.json; '
            'store credentials in tracker-auth.json via authRef'
        )
    tauth = _tracker_auth_mod()
    props = _tracker_schema_props()
    err = _base.check_extra(raw, props, 'tracker.')
    if err:
        return None, err
    ttype = raw.get('type', 'github')
    if not isinstance(ttype, str) or ttype not in tauth.AUTH_TYPES:
        return None, f'tracker.type must be one of {", ".join(tauth.AUTH_TYPES)}'
    out = {'type': ttype}
    for key, spec in props.items():
        if key == 'type' or key not in raw:
            continue
        val = raw[key]
        if val is None or (spec.get('type') == 'string' and val == ''):
            continue
        clean, verr = _validate_schema_value(key, val, spec, tauth)
        if verr:
            return None, verr
        if clean is not None:
            out[key] = clean
    return out, None


def _validate_auth(raw, tracker_type):
    """Validate optional auth profile payload by delegating to conveyor/pylib/tracker/auth.py."""
    if raw is None:
        return None, None
    if not isinstance(raw, dict):
        return None, 'auth must be a JSON object'
    tauth = _tracker_auth_mod()
    err = _base.check_extra(raw, set(tauth._ENTRY_KEYS) | {'ref'}, 'auth.')
    if err:
        return None, err
    try:
        ref = tauth._validate_ref(raw.get('ref'))
        entry = {
            k: v for k, v in raw.items()
            if k != 'ref' and not (k in ('host', 'org', 'user') and v in (None, ''))
        }
        entry.setdefault('type', tracker_type)
        clean_entry = tauth._validate_entry(entry, 'auth')
    except tauth.AuthError as e:
        return None, str(e)
    return {'ref': ref, **clean_entry}, None


def _sanitize_auth_refs(refs):
    """Defense-in-depth masking using pylib.tracker.auth.mask_token before returning to HTTP clients."""
    if not isinstance(refs, list):
        return []
    tauth = _tracker_auth_mod()
    out = []
    for item in refs:
        if not isinstance(item, dict):
            continue
        clean = dict(item)
        if 'token' in clean:
            val = clean['token']
            if not isinstance(val, str):
                clean['token'] = '****'
            elif not (val.startswith('****') and len(val) <= 8):
                clean['token'] = tauth.mask_token(val)
        out.append(clean)
    return out


def _normalize_checks(raw_checks, fallback_ok=False, fallback_detail='not checked'):
    """Normalize provider reach checks into the 4-point contract: auth, access, labels, visibility."""
    by_name = {}
    for item in raw_checks if isinstance(raw_checks, list) else []:
        if not isinstance(item, dict):
            continue
        name = item.get('name')
        if name == 'repo':
            name = 'access'
        if name in TRACKER_CHECK_ORDER and name not in by_name:
            by_name[name] = {
                'name': name,
                'ok': bool(item.get('ok')),
                'detail': str(item.get('detail') or ''),
            }
    return [
        by_name.get(name, {'name': name, 'ok': fallback_ok, 'detail': fallback_detail})
        for name in TRACKER_CHECK_ORDER
    ]


def _host_py_script(engine, repo_main, op, extra_env=None, driver=None, op_env='CONVEYOR_TRACKER_OP'):
    """Build a shell command that runs a small stdin-fed Python helper with engine on PYTHONPATH."""
    q = shlex.quote
    exports = [f'PYTHONPATH={q(engine + "/conveyor")}', f'CONVEYOR_MAIN={q(repo_main)}', f'{op_env}={q(op)}']
    for k, v in (extra_env or {}).items():
        exports.append(f'{k}={q(v)}')
    path = _base.portable_path(engine)
    return f'{path}{" ".join(exports)} python3 -S -c {q(_HOST_DRIVER if driver is None else driver)}'


# Shared Conveyor-host driver preamble (JSON reply, safe pack read, conveyor.sh runner) reused by _HOST_DRIVER and _LOCAL_HOST_DRIVER.
_HOST_COMMON = r'''
import json, os, subprocess, sys, time
if sys.path[:1] == [""]:
    del sys.path[0]
from pylib import nofollow

def out(obj, rc=0):
    sys.stdout.write(json.dumps(obj, separators=(",", ":")) + "\n")
    sys.exit(rc)

def read_pack(root):
    try:
        with nofollow.directory(root, ".conveyor") as dfd:
            raw = nofollow.read_regular_file(dfd, "project.json", 1024 * 1024, label="project.json")
    except FileNotFoundError:
        return None, {}
    except (OSError, ValueError) as e:
        out({"error": f"cannot read .conveyor/project.json: {e}"}, 1)
    try:
        doc = json.loads(raw.decode("utf-8"))
    except (UnicodeDecodeError, ValueError) as e:
        out({"error": f".conveyor/project.json is not valid JSON: {e}"}, 1)
    if not isinstance(doc, dict):
        out({"error": ".conveyor/project.json must be a JSON object"}, 1)
    return True, doc

def run_conv(engine, root, args, timeout=30, stdin_text=None):
    env = dict(os.environ, CONVEYOR_MAIN=root)
    if args[:2] == ["control", "hold"] or args == ["control", "start", "held"]:
        env["CONVEYOR_HOLDBY"] = "tracker"
    return subprocess.run(
        ["bash", os.path.join(engine, "conveyor", "conveyor.sh"), *args],
        cwd=root, env=env, input=stdin_text, capture_output=True, text=True, timeout=timeout, check=False,
    )
'''

_AUGMENT_CHECKS_PY = r'''
def augment_tracker_checks(ttype, cfg, vis, checks):
    if ttype == "local" and checks and all(bool(c.get("ok")) for c in checks):
        storage = cfg.get("storage", "state")
        path_txt = cfg.get("path") or "<state>/local-issues"
        checks = list(checks) + [
            {"name": "access", "ok": True, "detail": f"storage target: {path_txt if storage == 'repo' else '<state>/local-issues'}"},
            {"name": "labels", "ok": True, "detail": "local Markdown frontmatter labels supported"},
            {"name": "visibility", "ok": True, "detail": "private (local storage); paired forge controls repo visibility"},
        ]
    if ttype == "linear" and checks:
        by_n = {c.get("name"): c for c in checks if isinstance(c, dict)}
        extra = []
        if "access" not in by_n:
            if not bool(by_n.get("auth", {}).get("ok")):
                extra.append({"name": "access", "ok": False, "detail": "skipped until authenticated"})
            else:
                parts = [by_n[k] for k in ("team", "project", "states", "forge") if k in by_n]
                bad = [c for c in parts if not c.get("ok")]
                if not parts:
                    extra.append({"name": "access", "ok": False, "detail": "team not checked"})
                elif bad:
                    extra.append({"name": "access", "ok": False, "detail": "; ".join(f"{c['name']}: {c.get('detail') or 'failed'}" for c in bad)})
                else:
                    extra.append({"name": "access", "ok": True, "detail": "; ".join(c.get("detail") or f"{c['name']} ok" for c in parts)})
        if "visibility" not in by_n:
            if vis in ("public", "private"):
                extra.append({"name": "visibility", "ok": True, "detail": f"{vis} (Linear workspace); paired forge controls repo visibility"})
            else:
                extra.append({"name": "visibility", "ok": False, "detail": "fail-closed to public until verified"})
        if extra:
            checks = list(checks) + extra
    if ttype == "jira" and checks:
        by_n = {c.get("name"): c for c in checks if isinstance(c, dict)}
        forge_c = by_n.get("forge")
        updated = list(checks)
        if "access" in by_n:
            if isinstance(forge_c, dict):
                f_ok = bool(forge_c.get("ok"))
                f_txt = f"forge: {forge_c.get('detail') or 'failed'}" if not f_ok else (forge_c.get("detail") or "forge ok")
                updated = [
                    {**c, "ok": bool(c.get("ok")) and f_ok, "detail": f"{c.get('detail')}; {f_txt}" if c.get("detail") else f_txt}
                    if isinstance(c, dict) and c.get("name") == "access" else c
                    for c in updated
                ]
        elif not bool(by_n.get("auth", {}).get("ok")):
            updated.append({"name": "access", "ok": False, "detail": "skipped until authenticated"})
        elif isinstance(forge_c, dict) and not forge_c.get("ok"):
            updated.append({"name": "access", "ok": False, "detail": f"forge: {forge_c.get('detail') or 'failed'}"})
        else:
            updated.append({"name": "access", "ok": False, "detail": "project not checked"})
        if "visibility" not in by_n:
            updated.append({"name": "visibility", "ok": vis in ("public", "private"), "detail": (f"{vis} (Jira project); paired forge controls repo visibility" if vis in ("public", "private") else "fail-closed to public until verified")})
        checks = updated
    return checks
'''

_LOCAL_HOST_DRIVER = _HOST_COMMON + _local.LOCAL_HOST_BODY

# Executed on the Conveyor host (local or over SSH) with payload on stdin (JSON).
# Reuses conveyor/pylib/tracker/{auth,base,cli}, conveyor/lib/testfiles.sh (packset), and conveyor.sh cards/control.
_HOST_DRIVER = _HOST_COMMON + _AUGMENT_CHECKS_PY + r'''
from pylib.tracker import auth as tauth, base as tbase, cli as tcli

def active_cards(engine, root):
    r = run_conv(engine, root, ["cards"], timeout=25)
    if r.returncode != 0:
        err = (r.stderr or r.stdout or "").strip()
        return None, err or f"conveyor.sh cards failed (exit {r.returncode})"
    try:
        doc = json.loads(r.stdout)
    except ValueError:
        return None, "conveyor.sh cards returned invalid JSON"
    cards = doc.get("cards") if isinstance(doc, dict) else None
    if not isinstance(cards, list):
        return None, "conveyor.sh cards returned unexpected shape"
    ids = [str(c.get("card")) for c in cards if isinstance(c, dict) and c.get("result", "") == "" and c.get("card")]
    return ids, None

def detect(engine, root):
    r = run_conv(engine, root, ["tracker", "detect", "--json"], timeout=15)
    if r.returncode != 0:
        return None, (r.stderr or "").strip() or None
    try:
        return json.loads(r.stdout), None
    except ValueError:
        return None, "tracker detect returned invalid JSON"

def safe_refs():
    try:
        return tauth.list_refs(), None
    except tauth.AuthError as e:
        return [], str(e)

def _run_test_path(cfg, root, remote, env=None, secret=None, user=None):
    try:
        run_env = tcli._token_env(cfg, secret, base_env=env) if secret else (dict(env) if env is not None else dict(os.environ))
        if cfg.get("type") == "jira" and secret:
            if user:
                run_env["JIRA_EMAIL"] = user
            else:
                run_env.pop("JIRA_EMAIL", None)
        host, repo, vis, checks = tcli._run_test_checks(cfg, root, remote=remote, env=run_env)
    except (tbase.TrackerError, tauth.AuthError) as e:
        detail = tcli._redact_secret(str(e), secret) if secret else str(e)
        return cfg.get("host"), cfg.get("repo") or cfg.get("project"), None, [
            {"name": "auth", "ok": False, "detail": detail},
            {"name": "access", "ok": False, "detail": "skipped until authenticated"},
            {"name": "labels", "ok": False, "detail": "skipped until authenticated"},
            {"name": "visibility", "ok": False, "detail": "fail-closed to public until verified"},
        ]
    if secret:
        host = tcli._redact_secret(host, secret) if isinstance(host, str) else host
        repo = tcli._redact_secret(repo, secret) if isinstance(repo, str) else repo
        vis = tcli._redact_secret(vis, secret) if isinstance(vis, str) else vis
        checks = tcli._redact_checks(checks, secret)
    return host, repo, vis, checks

def test_tracker(engine, root, payload):
    t0 = time.monotonic()
    cfg = dict(payload.get("tracker") or {"type": "github"})
    draft_auth = payload.get("auth")
    ttype = cfg.get("type", "github")
    cfg["type"] = ttype
    _, doc = read_pack(root)
    remote = tcli._default_remote(doc) if isinstance(doc, dict) else "origin"
    host = cfg.get("host")
    repo = cfg.get("repo") or cfg.get("project")
    vis = None
    checks = []
    if isinstance(draft_auth, dict):
        clean_cfg = {k: v for k, v in cfg.items() if k != "authRef"}
        method = draft_auth.get("method")
        if method == "cli":
            clean_env = dict(os.environ)
            clean_env.pop(tauth.TOKEN_HOST_ENV, None)
            host, repo, vis, checks = _run_test_path(clean_cfg, root, remote, env=clean_env)
        elif method == "env":
            ev = draft_auth.get("envVar") or ""
            tok = os.environ.get(ev, "")
            if not tok:
                checks = [
                    {"name": "auth", "ok": False, "detail": f"env var {ev} is not set on host"},
                    {"name": "access", "ok": False, "detail": "skipped until authenticated"},
                    {"name": "labels", "ok": False, "detail": "skipped until authenticated"},
                    {"name": "visibility", "ok": False, "detail": "fail-closed to public until verified"},
                ]
            else:
                host, repo, vis, checks = _run_test_path(clean_cfg, root, remote, secret=tok, user=draft_auth.get("user"))
        elif method == "token" and draft_auth.get("token"):
            tok = draft_auth["token"]
            host, repo, vis, checks = _run_test_path(clean_cfg, root, remote, secret=tok, user=draft_auth.get("user"))
        else:
            checks = [
                {"name": "auth", "ok": False, "detail": "no credentials configured"},
                {"name": "access", "ok": False, "detail": "skipped until authenticated"},
                {"name": "labels", "ok": False, "detail": "skipped until authenticated"},
                {"name": "visibility", "ok": False, "detail": "fail-closed to public until verified"},
            ]
    else:
        clean_env = dict(os.environ)
        clean_env.pop(tauth.TOKEN_HOST_ENV, None)
        host, repo, vis, checks = _run_test_path(cfg, root, remote, env=clean_env)
    checks = augment_tracker_checks(ttype, cfg, vis, checks)
    if repo is None:
        repo = cfg.get("project")
    ms = int((time.monotonic() - t0) * 1000)
    by_name = {("access" if c.get("name") == "repo" else c.get("name")): c for c in checks if isinstance(c, dict)}
    all_ok = all(bool(by_name.get(k, {}).get("ok")) for k in ("auth", "access", "labels", "visibility")) and all(
        bool(c.get("ok")) for c in checks if isinstance(c, dict)
    )
    out({"ok": all_ok, "type": ttype, "host": host, "repo": repo, "visibility": vis, "latencyMs": ms, "checks": checks})

_PACKSET_SH = (
    'set -uo pipefail; '
    'HERE=$1/conveyor; export CONVEYOR_MAIN=$2; '
    '. "$HERE/lib/portable.sh" && p_path && p_tools || exit 1; '
    '. "$HERE/lib/paths.sh" || exit 1; '
    '. "$HERE/lib/records.sh" || exit 1; '
    '. "$HERE/lib/prompts.sh" || exit 1; '
    '. "$HERE/lib/testfiles.sh" || exit 1; '
    r'packset --argjson t "$(cat)" ".tracker = \$t"'
)

def save_config(engine, root, payload):
    new_tracker = payload["tracker"]
    auth_entry = payload.get("auth")
    _, doc = read_pack(root)
    old_raw = doc.get("tracker")
    old_type = old_raw.get("type", "github") if isinstance(old_raw, dict) else "github"
    switching = old_type != new_tracker["type"]
    if switching:
        ids, cerr = active_cards(engine, root)
        if cerr:
            out({"error": f"could not check active cards before switching tracker: {cerr}"}, 1)
        if ids:
            out({"error": f"cannot switch issue tracker while {len(ids)} card(s) are running: {', '.join(ids)}", "activeCardIds": ids, "activeCards": len(ids)}, 4)
    pr = subprocess.run(
        ["bash", "-c", _PACKSET_SH, "_", engine, root],
        cwd=root,
        env=dict(os.environ, CONVEYOR_MAIN=root),
        input=json.dumps(new_tracker, ensure_ascii=False),
        capture_output=True,
        text=True,
        timeout=30,
        check=False,
    )
    if pr.returncode != 0:
        err = (pr.stderr or pr.stdout or "packset failed").strip()
        is_schema = ("conveyor pack:" in err or "not a field" in err or "schema" in err.lower())
        out({"error": f"pack validation failed: {err}" if is_schema else f"cannot write .conveyor/project.json: {err}"}, 2 if is_schema else 1)
    auth_saved = None
    if isinstance(auth_entry, dict):
        args = ["tracker", "auth", "set", auth_entry["ref"], "--type", auth_entry["type"], "--method", auth_entry["method"]]
        if auth_entry.get("host"):
            args += ["--host", auth_entry["host"]]
        if auth_entry.get("org"):
            args += ["--org", auth_entry["org"]]
        if auth_entry.get("user"):
            args += ["--user", auth_entry["user"]]
        if auth_entry["method"] == "env":
            args += ["--env-var", auth_entry["envVar"]]
        stdin_tok = None
        if auth_entry["method"] == "token":
            args += ["--token-stdin"]
            stdin_tok = auth_entry["token"] + "\n"
        ar = run_conv(engine, root, args, timeout=20, stdin_text=stdin_tok)
        if ar.returncode != 0:
            out({"error": f"tracker saved, but credential store update failed: {(ar.stderr or ar.stdout).strip()}"}, 1)
        auth_saved = auth_entry["ref"]
    held_count = 0
    held_note = None
    if switching:
        sr = run_conv(engine, root, ["control", "start", "held"], timeout=20)
        if sr.returncode != 0:
            held_note = f"could not set start=held: {(sr.stderr or sr.stdout).strip()}"
        try:
            from pylib.tracker import get_tracker
            drv = get_tracker(new_tracker, repo_root=root)
            issues = drv.list_issues(state="open")
            nums = sorted({str(i["number"]) for i in issues if isinstance(i, dict) and isinstance(i.get("number"), int)})
            if nums:
                hr = run_conv(engine, root, ["control", "hold", *nums], timeout=30)
                if hr.returncode == 0:
                    held_count = len(nums)
                else:
                    held_note = f"could not hold open issues: {(hr.stderr or hr.stdout).strip()}"
        except tbase.TrackerError as e:
            held_note = str(e)
    refs, _ = safe_refs()
    out({
        "ok": True,
        "switched": switching,
        "tracker": new_tracker,
        "authSaved": auth_saved,
        "authRefs": refs,
        "heldIssues": held_count,
        "heldNote": held_note,
    })

def delete_auth(payload):
    ref = payload["ref"]
    records = payload.get("records") or {}
    used = []
    for repo_name, rpath in sorted(records.items()):
        if not rpath or not os.path.isdir(rpath):
            continue
        try:
            with nofollow.directory(rpath, ".conveyor") as dfd:
                raw = nofollow.read_regular_file(dfd, "project.json", 1024 * 1024, label="project.json")
            pdoc = json.loads(raw.decode("utf-8"))
            tr = pdoc.get("tracker") if isinstance(pdoc, dict) else None
            if isinstance(tr, dict) and tr.get("authRef") == ref:
                used.append(repo_name)
        except (FileNotFoundError, OSError, ValueError):
            continue
    if used:
        out({"error": f"auth profile {ref!r} is still used by: {', '.join(used)}", "usedBy": used}, 4)
    try:
        tauth.remove_ref(ref)
    except tauth.AuthError as e:
        msg = str(e)
        out({"error": msg}, 5 if "not found" in msg.lower() else 1)
    refs, _ = safe_refs()
    out({"ok": True, "removed": ref, "authRefs": refs})

op = os.environ["CONVEYOR_TRACKER_OP"]
payload = json.loads(sys.stdin.read() or "{}")
engine = payload["engine"]
root = payload["root"]

if op == "get":
    exists, doc = read_pack(root)
    raw = doc.get("tracker")
    configured = isinstance(raw, dict)
    tracker = dict(raw) if configured else {"type": "github"}
    ttype = tracker.get("type", "github")
    if ttype not in tbase.TRACKER_TYPES:
        ttype = "github"
    tracker["type"] = ttype
    refs, auth_err = safe_refs()
    ids, cards_err = active_cards(engine, root)
    det, _ = detect(engine, root)
    out({
        "tracker": tracker,
        "configured": configured,
        "authRefs": refs,
        "authError": auth_err,
        "activeCards": len(ids) if ids is not None else 0,
        "activeCardIds": ids or [],
        "cardsError": cards_err,
        "detected": det,
        "remoteUrl": (det or {}).get("remoteUrl") if isinstance(det, dict) else None,
        "capabilities": tbase.capabilities_for(ttype),
    })
elif op == "test":
    test_tracker(engine, root, payload)
elif op == "save":
    save_config(engine, root, payload)
elif op == "delete-auth":
    delete_auth(payload)
else:
    out({"error": f"unknown tracker op: {op}"}, 2)
'''


def exec_host_script(host, target, script, stdin_text, timeout):
    """Run script locally or over SSH; return (None, CompletedProcess) or ((code, msg), None)."""
    argv = _ssh.host_argv(target, script)
    try:
        run = _control.run_script(argv, timeout, stdin=stdin_text)
    except subprocess.TimeoutExpired:
        return (504, f'{host} did not finish in {timeout} s'), None
    except OSError as e:
        return (500, f'could not start {argv[0]}: {e}'), None
    if run.returncode == 255 and target is not None:
        return (502, f'{host} did not answer'), None
    return None, run


class Trackers:
    """Mixin adding /api/tracker/* routes to Handler."""

    def _tracker_host(self, repo=None):
        """Return (host, target, engine, records) or None after sending 503/400/404."""
        try:
            host, target, engine, records = _control.conveyor_host()
        except ValueError as e:
            self.reply(503, str(e))
            return None
        if repo is not None and repo not in records:
            self.reply(404, f'conveyor/host.json has no record {repo}')
            return None
        return host, target, engine, records

    def _tracker_admin(self):
        """Enforce CSRF, auth, and admin role; return acting username or None after replying."""
        if not self.own_page():
            self.send_error(403)
            return None
        user = self.authed()
        if not user:
            self.reply(401, 'log in to manage issue tracker settings')
            return None
        if not _auth.is_admin(user):
            self.reply(403, TRACKER_ADMIN_MSG)
            return None
        return user

    def _tracker_body(self, limit=MAX_TRACKER_BODY):
        """Read and parse a bounded JSON POST/PATCH body; return dict or None after replying."""
        length = self.headers.get('Content-Length', '')
        if not length.isdigit() or int(length) > limit:
            self.send_error(413)
            return None
        try:
            body = json.loads(self.rfile.read(int(length)))
        except ValueError:
            self.send_error(400)
            return None
        if not isinstance(body, dict):
            self.reply(400, 'request body must be a JSON object')
            return None
        return body

    def _tracker_exec(self, host, target, script, stdin_text, timeout):
        """Run script locally or over SSH; return (None, CompletedProcess) or ((code, msg), None)."""
        return exec_host_script(host, target, script, stdin_text, timeout)

    def _tracker_parse_op_run(self, host, target, script, body, timeout):
        """Execute a JSON-stdin host driver script and decode its JSON reply and exit code."""
        err, run = self._tracker_exec(host, target, script, body, timeout)
        if err:
            return None, err
        try:
            data = json.loads((run.stdout or '').strip().splitlines()[-1]) if (run.stdout or '').strip() else {}
        except (ValueError, IndexError):
            data = {}
        if run.returncode != 0:
            code = {2: 400, 4: 409, 5: 404}.get(run.returncode, 502)
            if isinstance(data, dict) and data.get('error'):
                return None, (code, data)
            msg = ((run.stderr or '').strip().splitlines() or [f'{host} refused it (exit {run.returncode})'])[-1]
            return None, (code, {'error': msg})
        return data, None

    def _tracker_op(self, host, target, engine, repo_main, op, payload, timeout):
        """Run one _HOST_DRIVER operation and parse JSON output; return (data, None) or (None, (code, obj_or_str))."""
        script = _host_py_script(engine, repo_main, op)
        body = json.dumps({**payload, 'engine': engine, 'root': repo_main}, separators=(',', ':')) + '\n'
        return self._tracker_parse_op_run(host, target, script, body, timeout)

    def _local_op(self, host, target, engine, repo_main, op, payload, timeout=TRACKER_READ_LIMIT):
        """Run one _LOCAL_HOST_DRIVER operation and parse JSON output."""
        script = _host_py_script(engine, repo_main, op, driver=_LOCAL_HOST_DRIVER, op_env='CONVEYOR_LOCAL_OP')
        body = json.dumps({**payload, 'engine': engine, 'root': repo_main}, separators=(',', ':')) + '\n'
        return self._tracker_parse_op_run(host, target, script, body, timeout)

    def _local_get(self, raw_path):
        op, num = _local.parse_local_route(raw_path, 'GET')
        if op == 'error':
            return self.json_reply(num[0], {'error': num[1]})
        allowed = ('repo', 'state') if op == 'list' else ('repo',)
        qs, qerr = _parse_query(raw_path, allowed, required=('repo',))
        if qerr:
            return self.json_reply(400, {'error': qerr})
        payload = {}
        if op == 'list':
            state = qs.get('state', 'open')
            if state not in _local.LOCAL_STATES:
                return self.json_reply(400, {'error': 'state must be open, closed, or all'})
            payload['state'] = state
        else:
            payload['number'] = num
        info = self._tracker_host(qs['repo'])
        if not info:
            return None
        host, target, engine, records = info
        data, err = self._local_op(host, target, engine, records[qs['repo']], op, payload)
        if err:
            return self.json_reply(err[0], err[1] if isinstance(err[1], dict) else {'error': err[1]})
        data['repo'] = qs['repo']
        return self.json_reply(200, data)

    def _local_post_check(self, body):
        clean, verr = _local.validate_check_body(body, _base.check_extra)
        if verr:
            return self.json_reply(400, {'error': verr})
        return self.json_reply(200, _local.check_issue_body(clean['body']))

    def _local_post(self, raw_path, user):
        op, num = _local.parse_local_route(raw_path, 'POST')
        if op == 'error':
            return self.json_reply(num[0], {'error': num[1]})
        body = self._tracker_body(_local.MAX_LOCAL_ISSUE_BODY)
        if body is None:
            return None
        if op == 'check':
            return self._local_post_check(body)
        validate = _local.validate_create_body if op == 'create' else (lambda b, _hc, ce: _local.validate_comment_body(b, ce))
        clean, verr = validate(body, _has_ctrl, _base.check_extra)
        if verr:
            return self.json_reply(400, {'error': verr})
        repo = clean['repo']
        info = self._tracker_host(repo)
        if not info:
            return None
        host, target, engine, records = info
        payload = {**{k: v for k, v in clean.items() if k != 'repo'}, 'author': user}
        if op == 'comment':
            payload['number'] = num
        data, err = self._local_op(host, target, engine, records[repo], op, payload, TRACKER_TEST_LIMIT)
        if err:
            return self.json_reply(err[0], err[1] if isinstance(err[1], dict) else {'error': err[1]})
        try:
            label = f'local issue create {repo}' if op == 'create' else f'local issue comment {repo} #{num}'
            detail = f'#{data["issue"]["number"]} {clean["destination"]}' if op == 'create' else 'commented'
            _control.log_ruling(label, detail, user)
        except OSError:
            pass
        _base.drop_history_key(self.directory)
        data['repo'] = repo
        return self.json_reply(201, data)

    def _local_patch(self, raw_path, user):
        op, num = _local.parse_local_route(raw_path, 'PATCH')
        if op == 'error':
            return self.json_reply(num[0], {'error': num[1]})
        body = self._tracker_body(_local.MAX_LOCAL_ISSUE_BODY)
        if body is None:
            return None
        clean, verr = _local.validate_patch_body(body, _has_ctrl, _base.check_extra)
        if verr:
            return self.json_reply(400, {'error': verr})
        repo = clean['repo']
        info = self._tracker_host(repo)
        if not info:
            return None
        host, target, engine, records = info
        payload = {**{k: v for k, v in clean.items() if k != 'repo'}, 'number': num, 'author': user}
        data, err = self._local_op(host, target, engine, records[repo], 'patch', payload, TRACKER_TEST_LIMIT)
        if err:
            return self.json_reply(err[0], err[1] if isinstance(err[1], dict) else {'error': err[1]})
        try:
            _control.log_ruling(f'local issue update {repo} #{num}', clean.get('state') or 'edited', user)
        except OSError:
            pass
        _base.drop_history_key(self.directory)
        data['repo'] = repo
        return self.json_reply(200, data)

    def tracker_get(self, path):
        """Handle GET /api/tracker/config?repo=<repo> and GET /api/tracker/local/issues*."""
        user = self.authed()
        if not user:
            return self.reply(401, 'log in to view issue tracker settings')
        if _local.is_local_route(path):
            if not _auth.is_admin(user):
                return self.reply(403, _local.LOCAL_ADMIN_MSG)
            return self._local_get(path)
        if urllib.parse.urlsplit(path).path != '/api/tracker/config':
            return self.send_error(404)
        qs, qerr = _parse_query(path, ('repo',), required=('repo',))
        if qerr:
            return self.json_reply(400, {'error': qerr})
        info = self._tracker_host(qs['repo'])
        if not info:
            return None
        host, target, engine, records = info
        data, err = self._tracker_op(host, target, engine, records[qs['repo']], 'get', {}, TRACKER_READ_LIMIT)
        if err:
            return self.json_reply(err[0], err[1] if isinstance(err[1], dict) else {'error': err[1]})
        data['repo'] = qs['repo']
        data['isAdmin'] = _auth.is_admin(user)
        data['authRefs'] = _sanitize_auth_refs(data.get('authRefs'))
        return self.json_reply(200, data)

    def tracker_post(self, path):
        """Handle POST /api/tracker/detect|test|config and POST /api/tracker/local/issues*."""
        user = self._tracker_admin()
        if not user:
            return None
        if _local.is_local_route(path):
            return self._local_post(path, user)
        body = self._tracker_body()
        if body is None:
            return None
        if path == '/api/tracker/detect':
            return self._tracker_post_detect(body)
        if path == '/api/tracker/test':
            return self._tracker_post_test(body)
        if path == '/api/tracker/config':
            return self._tracker_post_config(body, user)
        return self.send_error(404)

    def tracker_patch(self, path):
        """Handle PATCH /api/tracker/local/issues/<n>."""
        user = self._tracker_admin()
        if not user:
            return None
        if _local.is_local_route(path):
            return self._local_patch(path, user)
        return self.send_error(404)

    def _tracker_post_detect(self, body):
        err = _base.check_extra(body, ('repo',))
        if err or not isinstance(body.get('repo'), str) or not body['repo']:
            return self.json_reply(400, {'error': err or 'repo is required'})
        info = self._tracker_host(body['repo'])
        if not info:
            return None
        host, target, engine, records = info
        q = shlex.quote
        script = f'{_base.portable_path(engine)}cd {q(records[body["repo"]])} && CONVEYOR_MAIN={q(records[body["repo"]])} bash {q(engine + "/conveyor/conveyor.sh")} tracker detect --json'
        xerr, run = self._tracker_exec(host, target, script, None, TRACKER_READ_LIMIT)
        if xerr:
            return self.json_reply(xerr[0], {'error': xerr[1]})
        if run.returncode != 0:
            msg = ((run.stderr or run.stdout or '').strip().splitlines() or ['could not detect tracker from origin'])[-1]
            return self.json_reply(409, {'error': msg})
        try:
            data = json.loads(run.stdout)
        except ValueError:
            return self.json_reply(502, {'error': 'tracker detect returned invalid JSON'})
        return self.json_reply(200, data)

    def _tracker_post_test(self, body):
        err = _base.check_extra(body, ('repo', 'tracker', 'auth'))
        if err or not isinstance(body.get('repo'), str) or not body['repo']:
            return self.json_reply(400, {'error': err or 'repo is required'})
        tracker, terr = _validate_tracker(body.get('tracker'))
        if terr:
            return self.json_reply(400, {'error': terr})
        auth, aerr = _validate_auth(body.get('auth'), tracker['type'])
        if aerr:
            return self.json_reply(400, {'error': aerr})
        info = self._tracker_host(body['repo'])
        if not info:
            return None
        host, target, engine, records = info
        data, oerr = self._tracker_op(
            host, target, engine, records[body['repo']], 'test', {'tracker': tracker, 'auth': auth}, TRACKER_TEST_LIMIT
        )
        if oerr:
            return self.json_reply(oerr[0], oerr[1] if isinstance(oerr[1], dict) else {'error': oerr[1]})
        checks = _normalize_checks(data.get('checks'))
        resp = {
            'ok': bool(data.get('ok')) and all(c['ok'] for c in checks),
            'type': data.get('type', tracker['type']),
            'host': data.get('host'),
            'repo': data.get('repo'),
            'visibility': data.get('visibility'),
            'latencyMs': data.get('latencyMs'),
            'checks': checks,
        }
        return self.json_reply(200, resp)

    def _tracker_post_config(self, body, user):
        err = _base.check_extra(body, ('repo', 'tracker', 'auth'))
        if err or not isinstance(body.get('repo'), str) or not body['repo']:
            return self.json_reply(400, {'error': err or 'repo is required'})
        tracker, terr = _validate_tracker(body.get('tracker'))
        if terr:
            return self.json_reply(400, {'error': terr})
        auth, aerr = _validate_auth(body.get('auth'), tracker['type'])
        if aerr:
            return self.json_reply(400, {'error': aerr})
        if auth is not None and not tracker.get('authRef'):
            tracker['authRef'] = auth['ref']
        info = self._tracker_host(body['repo'])
        if not info:
            return None
        host, target, engine, records = info
        data, oerr = self._tracker_op(
            host, target, engine, records[body['repo']], 'save', {'tracker': tracker, 'auth': auth}, TRACKER_SAVE_LIMIT
        )
        if oerr:
            return self.json_reply(oerr[0], oerr[1] if isinstance(oerr[1], dict) else {'error': oerr[1]})
        try:
            _control.log_ruling(
                f'tracker config {body["repo"]}',
                f'type={tracker["type"]}' + (f' switched={data.get("switched")}' if data.get('switched') else ''),
                user,
            )
        except OSError:
            pass
        data['repo'] = body['repo']
        data['authRefs'] = _sanitize_auth_refs(data.get('authRefs'))
        return self.json_reply(200, data)

    def tracker_delete(self, path):
        """Handle DELETE /api/tracker/auth?ref=<ref>[&repo=<repo>]."""
        user = self._tracker_admin()
        if not user:
            return None
        if urllib.parse.urlsplit(path).path != '/api/tracker/auth':
            return self.send_error(404)
        qs, qerr = _parse_query(path, ('ref', 'repo'), required=('ref',))
        if qerr:
            return self.json_reply(400, {'error': qerr})
        tauth = _tracker_auth_mod()
        try:
            tauth._validate_ref(qs['ref'])
        except tauth.AuthError as e:
            return self.json_reply(400, {'error': str(e)})
        info = self._tracker_host(qs.get('repo'))
        if not info:
            return None
        host, target, engine, records = info
        repo_main = records[qs['repo']] if 'repo' in qs else next(iter(records.values()), engine)
        data, oerr = self._tracker_op(
            host, target, engine, repo_main, 'delete-auth', {'ref': qs['ref'], 'records': records}, TRACKER_READ_LIMIT
        )
        if oerr:
            return self.json_reply(oerr[0], oerr[1] if isinstance(oerr[1], dict) else {'error': oerr[1]})
        try:
            _control.log_ruling(f'tracker auth remove {qs["ref"]}', 'removed', user)
        except OSError:
            pass
        data['authRefs'] = _sanitize_auth_refs(data.get('authRefs'))
        return self.json_reply(200, data)

# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: Local Markdown issue CRUD helpers and host driver (/api/tracker/local/issues/*).
# Dispatched from dashboard_server_tracker.py Trackers mixin:
#   GET   /api/tracker/local/issues?repo=<repo>[&state=open|closed|all]  admin: list local issues + labels
#   GET   /api/tracker/local/issues/<n>?repo=<repo>                      admin: read one local issue + comments
#   POST  /api/tracker/local/issues/check                                admin, own_page: live issueform() check
#   POST  /api/tracker/local/issues                                      admin, own_page: issueform() gate + create in held|queue
#   PATCH /api/tracker/local/issues/<n>                                  admin, own_page: edit title/body/labels/milestone, close, reopen
#   POST  /api/tracker/local/issues/<n>/comments                         admin, own_page: append comment
import os
import re
import sys
import urllib.parse

import dashboard_server_control as _control

MAX_LOCAL_ISSUE_BODY = 256 * 1024
LOCAL_ADMIN_MSG = 'only an admin manages local issues'
LOCAL_STATES = frozenset({'open', 'closed', 'all'})
LOCAL_DESTINATIONS = frozenset({'held', 'queue'})
LOCAL_CLOSE_REASONS = frozenset({'completed', 'not planned'})
_LOCAL_PREFIX = '/api/tracker/local/'
_LOCAL_ITEM_RE = re.compile(r'^/api/tracker/local/issues/([1-9][0-9]{0,8})$')
_LOCAL_COMMENT_RE = re.compile(r'^/api/tracker/local/issues/([1-9][0-9]{0,8})/comments$')


def _issueform_mod():
    """Import conveyor/pylib/foreman/filing_donewhen.py from PLUGIN_ROOT (single source of truth)."""
    conveyor_dir = os.path.join(_control.PLUGIN_ROOT, 'conveyor')
    if conveyor_dir not in sys.path:
        sys.path.insert(0, conveyor_dir)
    from pylib.foreman import filing_donewhen
    return filing_donewhen


def is_local_route(raw_path):
    """Return True when raw_path targets /api/tracker/local/*."""
    return urllib.parse.urlsplit(raw_path).path.startswith(_LOCAL_PREFIX)


def _bad_path(raw_path):
    """Reject traversal, encoded separators/dots, or backslashes before routing."""
    path = urllib.parse.urlsplit(raw_path).path
    low = path.lower()
    if '%2e' in low or '%2f' in low or '%5c' in low or '\\' in path:
        return True
    decoded = urllib.parse.unquote(path)
    return '\\' in decoded or any(seg in ('.', '..') for seg in decoded.split('/'))


_LOCAL_EXACT = {
    '/api/tracker/local/issues': {'GET': 'list', 'POST': 'create'},
    '/api/tracker/local/issues/check': {'POST': 'check'},
}
_LOCAL_MATCHES = (
    (_LOCAL_ITEM_RE, {'GET': 'get', 'PATCH': 'patch'}),
    (_LOCAL_COMMENT_RE, {'POST': 'comment'}),
)


def parse_local_route(raw_path, method):
    """Parse a /api/tracker/local/* request into (op, number) or ('error', (code, msg))."""
    if _bad_path(raw_path):
        return 'error', (400, 'invalid local issue path: path traversal is not allowed')
    path = urllib.parse.urlsplit(raw_path).path
    if path in _LOCAL_EXACT:
        op = _LOCAL_EXACT[path].get(method)
        return (op, None) if op else ('error', (405, f'method {method} not allowed on {path}'))
    for pat, methods in _LOCAL_MATCHES:
        m = pat.fullmatch(path)
        if m:
            op = methods.get(method)
            return (op, int(m.group(1))) if op else ('error', (405, f'method {method} not allowed on {path}'))
    return 'error', (400, f'invalid local issue path: {path}')


def check_issue_body(text):
    """Run conveyor/pylib/foreman/filing_donewhen.issueform() on text and return {ok, error, items}."""
    mod = _issueform_mod()
    ok, why, _ = mod.issueform(text)
    items = len(mod._dwbullets(text.replace('\r\n', '\n').removesuffix('\r'))) if ok else 0
    return {'ok': ok, 'error': why, 'items': items}


def validate_check_body(body, check_extra):
    """Validate POST /api/tracker/local/issues/check payload."""
    err = check_extra(body, ('body',))
    if err:
        return None, err
    text = body.get('body')
    if not isinstance(text, str):
        return None, 'body must be a string'
    return {'body': text}, None


def _validate_labels(val, has_ctrl, field='labels'):
    if not isinstance(val, list) or not all(isinstance(x, str) and x.strip() and not has_ctrl(x) for x in val):
        return None, f'{field} must be an array of non-empty strings without control characters'
    out, seen = [], set()
    for item in val:
        if item not in seen:
            seen.add(item)
            out.append(item)
    return out, None


def validate_create_body(body, has_ctrl, check_extra):
    """Validate POST /api/tracker/local/issues payload including filing_donewhen.issueform()."""
    err = check_extra(body, ('repo', 'title', 'body', 'labels', 'milestone', 'destination'))
    if err:
        return None, err
    repo = body.get('repo')
    if not isinstance(repo, str) or not repo:
        return None, 'repo is required'
    title = body.get('title')
    if not isinstance(title, str) or not title.strip() or has_ctrl(title):
        return None, 'title must be a non-empty string without control characters'
    text = body.get('body')
    if not isinstance(text, str):
        return None, 'body must be a string'
    ok, why, _ = _issueform_mod().issueform(text)
    if not ok:
        return None, why
    labels = []
    if 'labels' in body and body['labels'] is not None:
        labels, lerr = _validate_labels(body['labels'], has_ctrl)
        if lerr:
            return None, lerr
    milestone = body.get('milestone')
    if milestone is not None and (not isinstance(milestone, str) or has_ctrl(milestone)):
        return None, 'milestone must be a string or null without control characters'
    dest = body.get('destination', 'held')
    if not isinstance(dest, str) or dest not in LOCAL_DESTINATIONS:
        return None, 'destination must be held or queue'
    return {
        'repo': repo,
        'title': title,
        'body': text,
        'labels': labels,
        'milestone': milestone or None,
        'destination': dest,
    }, None


def _validate_patch_text_fields(body, out, has_ctrl):
    if 'title' in body:
        title = body['title']
        if not isinstance(title, str) or not title.strip() or has_ctrl(title):
            return 'title must be a non-empty string without control characters'
        out['title'] = title
    if 'body' in body:
        if not isinstance(body['body'], str):
            return 'body must be a string'
        out['body'] = body['body']
    if 'milestone' in body:
        ms = body['milestone']
        if ms is not None and (not isinstance(ms, str) or has_ctrl(ms)):
            return 'milestone must be a string or null without control characters'
        out['milestone'] = ms or None
    if 'comment' in body and body['comment'] is not None:
        if not isinstance(body['comment'], str) or not body['comment'].strip():
            return 'comment must be a non-empty string'
        out['comment'] = body['comment']
    return None


def _validate_patch_label_fields(body, out, has_ctrl):
    if 'labels' in body and ('addLabels' in body or 'removeLabels' in body):
        return 'cannot combine labels with addLabels or removeLabels'
    for key in ('labels', 'addLabels', 'removeLabels'):
        if key in body and body[key] is not None:
            clean, lerr = _validate_labels(body[key], has_ctrl, key)
            if lerr:
                return lerr
            out[key] = clean
    return None


def _validate_patch_state_fields(body, out):
    if 'state' in body and body['state'] is not None:
        st = body['state']
        if not isinstance(st, str) or st not in ('open', 'closed'):
            return 'state must be open or closed'
        out['state'] = st
    if 'stateReason' in body and body['stateReason'] is not None:
        sr = body['stateReason']
        if out.get('state') != 'closed':
            return 'stateReason is only valid when state is closed'
        if not isinstance(sr, str) or sr.lower() not in LOCAL_CLOSE_REASONS:
            return 'stateReason must be completed or not planned'
        out['stateReason'] = sr.lower()
    return None


def validate_patch_body(body, has_ctrl, check_extra):
    """Validate PATCH /api/tracker/local/issues/<n> payload."""
    allowed = ('repo', 'title', 'body', 'labels', 'addLabels', 'removeLabels', 'milestone', 'state', 'stateReason', 'comment')
    err = check_extra(body, allowed)
    if err:
        return None, err
    repo = body.get('repo')
    if not isinstance(repo, str) or not repo:
        return None, 'repo is required'
    out = {'repo': repo}
    verr = _validate_patch_text_fields(body, out, has_ctrl) or _validate_patch_label_fields(body, out, has_ctrl) or _validate_patch_state_fields(body, out)
    if verr:
        return None, verr
    if len(out) == 1:
        return None, 'provide at least one field to update'
    return out, None


def validate_comment_body(body, check_extra):
    """Validate POST /api/tracker/local/issues/<n>/comments payload."""
    err = check_extra(body, ('repo', 'body'))
    if err:
        return None, err
    repo = body.get('repo')
    if not isinstance(repo, str) or not repo:
        return None, 'repo is required'
    text = body.get('body')
    if not isinstance(text, str) or not text.strip():
        return None, 'body must be a non-empty string'
    return {'repo': repo, 'body': text}, None


# Appended to dashboard_server_tracker._HOST_COMMON (reusing out, read_pack, run_conv) and run on the Conveyor host.
# Reuses conveyor/pylib/tracker, conveyor/pylib/foreman/filing_donewhen.py, and conveyor.sh control.
LOCAL_HOST_BODY = r'''
from pylib import local_checkout
from pylib.foreman import filing_donewhen
from pylib.tracker import get_tracker, local as tlocal
from pylib.tracker.base import TrackerError

def touch_wake(root):
    try:
        st = local_checkout.state_dir_for_main(root, tlocal._read_host_config(os.environ))
        if not os.path.isdir(st):
            return
        fd = os.open(os.path.join(st, "loop.wake"), os.O_WRONLY | os.O_CREAT | os.O_NOFOLLOW, 0o644)
        try:
            os.utime(fd, None)
        finally:
            os.close(fd)
    except (OSError, TrackerError, ValueError):
        pass

def read_tracker_cfg(root):
    exists, doc = read_pack(root)
    if not exists:
        out({"error": "project has no .conveyor/project.json tracker configuration"}, 4)
    tr = doc.get("tracker")
    if not isinstance(tr, dict) or tr.get("type") != "local":
        out({"error": "project is not configured for a local Markdown tracker"}, 4)
    return tr

def err_code(msg):
    low = msg.lower()
    if "not found" in low:
        return 5
    return 2

op = os.environ["CONVEYOR_LOCAL_OP"]
payload = json.loads(sys.stdin.read() or "{}")
engine = payload["engine"]
root = payload["root"]
cfg = read_tracker_cfg(root)

try:
    drv = get_tracker(cfg, repo_root=root)
except (TrackerError, ValueError, TypeError) as e:
    out({"error": str(e)}, err_code(str(e)))

author = payload.get("author")
if not isinstance(author, str) or not author.strip():
    author = None

try:
    if op == "list":
        state = payload.get("state", "open")
        issues = drv.list_issues(state=state)
        labels = drv.list_labels()
        out({"ok": True, "storage": drv.storage, "path": drv.rel_path, "state": state, "issues": issues, "labels": labels})
    elif op == "get":
        num = int(payload["number"])
        issue = drv.get_issue(num)
        labels = drv.list_labels()
        out({"ok": True, "storage": drv.storage, "path": drv.rel_path, "issue": issue, "labels": labels})
    elif op == "create":
        body = payload.get("body", "")
        ok, why, _ = filing_donewhen.issueform(body)
        if not ok:
            out({"error": why}, 2)
        issue = drv.create_issue(
            payload["title"],
            body,
            labels=payload.get("labels") or [],
            milestone=payload.get("milestone"),
            author=author,
        )
        dest = payload.get("destination", "held")
        ctl_cmd = "hold" if dest == "held" else "release"
        cr = run_conv(engine, root, ["control", ctl_cmd, str(issue["number"])], timeout=20)
        touch_wake(root)
        if cr.returncode != 0:
            err = (cr.stderr or cr.stdout or f"control {ctl_cmd} failed").strip()
            out({"ok": False, "issue": issue, "destination": dest, "error": f"issue #{issue['number']} created, but could not place in {dest}: {err}"}, 1)
        out({"ok": True, "destination": dest, "issue": issue})
    elif op == "patch":
        num = int(payload["number"])
        edit_kw = {}
        for src, dst in (("title", "title"), ("body", "body"), ("labels", "labels"), ("addLabels", "add_labels"), ("removeLabels", "remove_labels")):
            if src in payload:
                edit_kw[dst] = payload[src]
        if "milestone" in payload:
            # local.py edit_issue treats milestone=None as "unchanged" and "" as "clear to null".
            edit_kw["milestone"] = "" if payload["milestone"] is None else payload["milestone"]
        if edit_kw:
            drv.edit_issue(num, **edit_kw)
        state = payload.get("state")
        comment = payload.get("comment")
        if state == "closed":
            drv.close_issue(num, reason=payload.get("stateReason"), comment=comment)
        elif state == "open":
            drv.reopen_issue(num, comment=comment)
        elif comment is not None:
            drv.comment_issue(num, comment, author=author)
        out({"ok": True, "issue": drv.get_issue(num)})
    elif op == "comment":
        num = int(payload["number"])
        comment = drv.comment_issue(num, payload["body"], author=author)
        out({"ok": True, "comment": comment, "issue": drv.get_issue(num)})
    else:
        out({"error": f"unknown local issue op: {op}"}, 2)
except (TrackerError, ValueError, TypeError) as e:
    msg = str(e)
    out({"error": msg}, err_code(msg))
'''

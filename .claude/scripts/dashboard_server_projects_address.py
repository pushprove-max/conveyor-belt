# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: the checks of a repository address or folder that the project wizard sends
# (dashboard_server_projects.py). Each check returns (value, None) or (None, reason).
import urllib.parse

import dashboard_server_tracker as _tracker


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

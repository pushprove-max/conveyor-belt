# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: deterministic, manifest-derived CSS/JS startup bundles (/bundle/styles.css,
# /bundle/core.js, /bundle/panels.js) and the bundled index.html view served over HTTP, with representation-specific
# ETags, 304 and in-memory gzip caching.
import hashlib
import io
import json
import os
import re
import stat
import threading
import types

import dashboard_server_actions as _actions
import dashboard_server_base as _base

BUNDLE_ROUTES = {
    '/bundle/limits.js': 'text/javascript',
    '/bundle/styles.css': 'text/css',
    '/bundle/core.js': 'text/javascript',
    '/bundle/panels.js': 'text/javascript',
}

# In-memory caches keyed by (dir_key, name), invalidated immediately whenever any manifest or member stat changes.
# Compressed copies live in the base part's GZIPPED cache (gzipped() via Pages.reply_head()).
BUNDLE_LOCK = threading.Lock()
BUNDLE_MANIFESTS = {}  # (dir_key, rel) -> (stat_sig, parsed)
BUNDLES = {}           # (dir_key, route) -> (fsig, plain, mtime)


def _bundle_code_stamp():
    """Digest and mtime of this bundle formatter file so server format edits invalidate bundle and HTML ETags."""
    path = os.path.join(_base.HERE, 'dashboard_server_bundle.py')
    with open(path, 'rb') as f:
        data = f.read()
        mtime = os.fstat(f.fileno()).st_mtime
    return hashlib.sha256(data).hexdigest()[:16], mtime


BUNDLE_FORMAT_REV, BUNDLE_CODE_MTIME = _bundle_code_stamp()

_BUNDLE_SEG = re.compile(r'^[A-Za-z0-9._-]+$')
_BUNDLE_PANEL_ID = re.compile(r'^[a-z0-9][a-z0-9_-]*$')
_CSS_BLOCK = re.compile(r'(?:^[ \t]*<link rel="stylesheet" href="([^"]+)">[ \t]*\r?\n)+', re.MULTILINE)
_CSS_TAG = re.compile(r'<link rel="stylesheet" href="([^"]+)">')
_JS_BLOCK = re.compile(r'(?:^[ \t]*<script src="([^"]+)"></script>[ \t]*\r?\n)+', re.MULTILINE)
_JS_TAG = re.compile(r'<script src="([^"]+)"></script>')
_APP_PARTS_RE = re.compile(r'(?:^|\n)[ \t]*const PARTS\s*=\s*\[(.*?)\]\s*;', re.DOTALL)
_DASH_PANELS_RE = re.compile(r'(?:^|\n)[ \t]*window\.DASH_PANELS\s*=\s*\[(.*?)\]\s*;', re.DOTALL)
_DASH_PARTS_RE = re.compile(r'(?:^|\n)[ \t]*window\.DASH_PARTS\s*=\s*\[(.*?)\]\s*;', re.DOTALL)
_JS_ARRAY_TOK = re.compile(r'\s+|//[^\n]*|,|\'([^\'\\\n\r]+)\'|"([^"\\\n\r]+)"')


def _bundle_rel_ok(rel, ext):
    """Whether rel is a safe 1- or 2-segment relative path ending in ext with no traversal segments."""
    if not rel.endswith(ext):
        return False
    parts = rel.split('/')
    return 1 <= len(parts) <= 2 and all(_BUNDLE_SEG.fullmatch(p) and p not in ('.', '..') for p in parts)


def _parse_js_array(text, assign_re, label):
    """Strict parser for a JS string-literal array assignment; rejects unknown tokens or duplicate definitions."""
    matches = list(assign_re.finditer(text))
    if len(matches) != 1:
        raise ValueError(f'{label}: expected 1 manifest array, found {len(matches)}')
    body = matches[0].group(1)
    items, pos, end, want_item = [], 0, len(body), True
    while pos < end:
        m = _JS_ARRAY_TOK.match(body, pos)
        if m is None:
            line = text.count('\n', 0, matches[0].start(1) + pos) + 1
            raise ValueError(f'{label}:{line}: unexpected manifest token')
        pos = m.end()
        tok = m.group(0)
        if tok[0].isspace() or tok.startswith('//'):
            continue
        if tok == ',':
            if want_item:
                line = text.count('\n', 0, matches[0].start(1) + m.start()) + 1
                raise ValueError(f'{label}:{line}: unexpected comma in manifest')
            want_item = True
            continue
        val = m.group(1) if m.group(1) is not None else m.group(2)
        if not want_item:
            line = text.count('\n', 0, matches[0].start(1) + m.start()) + 1
            raise ValueError(f'{label}:{line}: missing comma in manifest')
        items.append(val)
        want_item = False
    return items


def _parse_index_manifest(text):
    """Extracts ordered CSS and initial JS manifests from index.html and builds the bundled HTTP HTML."""
    css_matches = list(_CSS_BLOCK.finditer(text))
    js_matches = list(_JS_BLOCK.finditer(text))
    if len(css_matches) != 1 or len(js_matches) != 1:
        raise ValueError('index.html: expected one stylesheet block and one script block')
    css_m, js_m = css_matches[0], js_matches[0]
    css_files = _CSS_TAG.findall(css_m.group(0))
    js_files = _JS_TAG.findall(js_m.group(0))
    if not css_files or not all(_bundle_rel_ok(f, '.css') for f in css_files):
        raise ValueError('index.html: invalid stylesheet manifest')
    if len(js_files) < 2 or js_files[-1] != 'boot.js':
        raise ValueError('index.html: script manifest must end with boot.js')
    init_files = js_files[:-1]
    if not all(_bundle_rel_ok(f, '.js') for f in init_files) or 'app.js' not in init_files or 'panels/index.js' not in init_files:
        raise ValueError('index.html: invalid initial script manifest')
    css_rep = f'<link rel="stylesheet" href="bundle/styles.css" data-fallback="{",".join(css_files)}">\n'
    js_rep = ('<script src="bundle/core.js"></script>\n'
              '<script src="bundle/panels.js"></script>\n'
              f'<script src="boot.js" data-bundles="1" data-init="{",".join(init_files)}"></script>\n')
    spans = sorted(((css_m.start(), css_m.end(), css_rep), (js_m.start(), js_m.end(), js_rep)), reverse=True)
    rewritten = text
    for start, stop, rep in spans:
        rewritten = rewritten[:start] + rep + rewritten[stop:]
    return {'css': css_files, 'init': init_files, 'html': rewritten.encode('utf-8')}


def _parse_app_parts(text):
    """Extracts the ordered DASH_APP.parts list from app.js."""
    parts = _parse_js_array(text, _APP_PARTS_RE, 'app.js')
    if not all(_bundle_rel_ok(f, '.js') for f in parts):
        raise ValueError('app.js: invalid PARTS entry')
    return parts


def _parse_panels_manifest(text):
    """Extracts the ordered DASH_PARTS and DASH_PANELS lists from panels/index.js."""
    parts = _parse_js_array(text, _DASH_PARTS_RE, 'panels/index.js')
    panels = _parse_js_array(text, _DASH_PANELS_RE, 'panels/index.js')
    if not all(_bundle_rel_ok(f, '.js') for f in parts):
        raise ValueError('panels/index.js: invalid DASH_PARTS entry')
    if not all(_BUNDLE_PANEL_ID.fullmatch(pid) for pid in panels):
        raise ValueError('panels/index.js: invalid DASH_PANELS entry')
    return {'parts': parts, 'panels': panels}


class _DirReader:
    """Opens a served directory once and stats/reads validated 1- or 2-segment relative files via dir_fd + O_NOFOLLOW."""

    def __init__(self, directory):
        flags = os.O_RDONLY | getattr(os, 'O_DIRECTORY', 0) | getattr(os, 'O_CLOEXEC', 0)
        self.root_fd = os.open(directory, flags)
        self.subdirs = {}

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        for fd in self.subdirs.values():
            os.close(fd)
        self.subdirs.clear()
        os.close(self.root_fd)

    def dir_key(self):
        st = os.fstat(self.root_fd)
        return (st.st_dev, st.st_ino)

    def _parent(self, rel):
        if '/' not in rel:
            return self.root_fd, rel
        sub, name = rel.split('/', 1)
        dfd = self.subdirs.get(sub)
        if dfd is None:
            flags = os.O_RDONLY | getattr(os, 'O_NOFOLLOW', 0) | getattr(os, 'O_DIRECTORY', 0) | getattr(os, 'O_CLOEXEC', 0)
            dfd = os.open(sub, flags, dir_fd=self.root_fd)
            self.subdirs[sub] = dfd
        return dfd, name

    def stat(self, rel):
        dfd, name = self._parent(rel)
        st = os.stat(name, dir_fd=dfd, follow_symlinks=False)
        if not stat.S_ISREG(st.st_mode):
            raise OSError('not a regular file')
        return st

    def read(self, rel):
        dfd, name = self._parent(rel)
        flags = os.O_RDONLY | getattr(os, 'O_NOFOLLOW', 0) | getattr(os, 'O_CLOEXEC', 0)
        fd = os.open(name, flags, dir_fd=dfd)
        try:
            st = os.fstat(fd)
            if not stat.S_ISREG(st.st_mode):
                raise OSError('not a regular file')
            with os.fdopen(fd, 'rb', closefd=False) as f:
                data = f.read()
            return st, data
        finally:
            os.close(fd)


def _load_manifest(reader, dir_key, rel, parser):
    """Returns (stat_result, parsed) for manifest rel, cached by (st_mtime_ns, st_size, st_ino)."""
    st = reader.stat(rel)
    sig = (st.st_mtime_ns, st.st_size, st.st_ino)
    with BUNDLE_LOCK:
        kept = BUNDLE_MANIFESTS.get((dir_key, rel))
    if kept is not None and kept[0] == sig:
        return st, kept[1]
    fst, raw = reader.read(rel)
    fsig = (fst.st_mtime_ns, fst.st_size, fst.st_ino)
    parsed = parser(raw.decode('utf-8'))
    with BUNDLE_LOCK:
        BUNDLE_MANIFESTS[(dir_key, rel)] = (fsig, parsed)
    return fst, parsed


def _bundle_spec(reader, dir_key, route):
    """Returns (manifest_stats, ordered_member_rels) for one bundle route."""
    if route == '/bundle/styles.css':
        st_idx, idx = _load_manifest(reader, dir_key, 'index.html', _parse_index_manifest)
        return [st_idx], idx['css']
    if route == '/bundle/core.js':
        st_idx, idx = _load_manifest(reader, dir_key, 'index.html', _parse_index_manifest)
        st_app, app_parts = _load_manifest(reader, dir_key, 'app.js', _parse_app_parts)
        return [st_idx, st_app], idx['init'] + app_parts
    st_pan, pan = _load_manifest(reader, dir_key, 'panels/index.js', _parse_panels_manifest)
    return [st_pan], pan['parts'] + [f'panels/{pid}.js' for pid in pan['panels']]


def _bundle_etag(sig, zipped):
    """Representation-specific ETag computed deterministically from bundle format rev and ordered member stats."""
    digest = hashlib.sha256(repr(sig).encode('utf-8')).hexdigest()[:24]
    return f'"b-{digest}{"-gz" if zipped else ""}"'


def _bundle_format(route, items):
    """Concatenates ordered bundle members; core.js marks loaded files and panels.js fault-isolates each member."""
    if route == '/bundle/styles.css':
        return b'\n'.join(raw for _, raw in items) + b'\n'
    if route == '/bundle/core.js':
        out = [b'window.__DASH_LOADED = window.__DASH_LOADED || Object.create(null);\n']
        for rel, raw in items:
            tag = json.dumps(rel).encode('ascii')
            out.append(b'// --- ' + rel.encode('ascii') + b' ---\n')
            out.append(raw)
            out.append(b'\n;window.__DASH_LOADED[' + tag + b'] = true;\n')
        out.append(b'window.__DASH_CORE_OK = true;\n')
        return b''.join(out)
    out = [b'if (window.__DASH_CORE_OK) {\nwindow.__DASH_LOADED = window.__DASH_LOADED || Object.create(null);\n']
    for rel, raw in items:
        tag = json.dumps(rel).encode('ascii')
        out.append(b'try {\n// --- ' + rel.encode('ascii') + b' ---\n')
        out.append(raw)
        out.append(b'\n} catch (e) {\n  console.error("dashboard bundle: " + '
                   + tag + b' + ":", e);\n} finally {\n  window.__DASH_LOADED[' + tag + b'] = true;\n}\n')
    out.append(b'}\n')
    return b''.join(out)


def serve_member_actions(handler):
    """Pulse binds its buttons from this list. Only admins get push and merge controls."""
    try:
        with _DirReader(handler.directory) as reader:
            _, raw = reader.read('actions.json')
        actions = [a for a in json.loads(raw) if a['id'] not in _actions.ADMIN_ACTIONS]
    except (OSError, ValueError, KeyError, TypeError) as e:
        handler.send_error(500, f'Cannot read actions.json: {e}')
        return None
    return io.BytesIO(handler.reply_head(200, 'application/json', json.dumps(actions).encode()))


def serve_bundle(handler, route):
    """Serve the server's control limits and the file bundles."""
    if route == '/bundle/limits.js':
        import dashboard_server_patterns as patterns
        actions = _base.CONTROL_TIMEOUT.keys() | patterns.AUDIT_ACTIONS | {patterns.CONTROL_AUDITS_ACTION, 'machine'}
        limits = {action: _base.control_timeout(action) for action in sorted(actions)}
        limits['default'] = _base.control_timeout('')
        body = f'window.DASH_LIMITS = {json.dumps(limits)};'
        return handler.own_text(route, BUNDLE_ROUTES[route], body.encode())
    rev, code_mtime = BUNDLE_FORMAT_REV, BUNDLE_CODE_MTIME
    read_items = None
    try:
        with _DirReader(handler.directory) as reader:
            dir_key = reader.dir_key()
            manifest_stats, members = _bundle_spec(reader, dir_key, route)
            member_stats = [(rel, reader.stat(rel)) for rel in members]
            sig = (route, rev, tuple((rel, st.st_mtime_ns, st.st_size, st.st_ino) for rel, st in member_stats))
            max_mtime = max([code_mtime] + [st.st_mtime for st in manifest_stats] + [st.st_mtime for _, st in member_stats])
            zipped = _base.accepts_gzip(handler.headers.get('Accept-Encoding'))
            handler.tag = _bundle_etag(sig, zipped)
            if handler.not_modified(types.SimpleNamespace(st_mtime=max_mtime)):
                return None
            cache_key = (dir_key, route)
            with BUNDLE_LOCK:
                kept = BUNDLES.get(cache_key)
            if kept is not None and kept[0] == sig:
                fsig, plain, actual_mtime = kept
            else:
                read_items = [(rel, *reader.read(rel)) for rel in members]
    except (OSError, ValueError):
        handler.tag = None
        handler.send_error(404, 'File not found')
        return None
    if read_items is not None:
        fsig = (route, rev, tuple((rel, fst.st_mtime_ns, fst.st_size, fst.st_ino) for rel, fst, _ in read_items))
        actual_mtime = max([code_mtime] + [st.st_mtime for st in manifest_stats] + [fst.st_mtime for _, fst, _ in read_items])
        plain = _bundle_format(route, [(rel, raw) for rel, _, raw in read_items])
        with BUNDLE_LOCK:
            BUNDLES[cache_key] = (fsig, plain, actual_mtime)
        handler.tag = _bundle_etag(fsig, zipped)
    body = handler.reply_head(
        200, BUNDLE_ROUTES[route], plain,
        headers={'Last-Modified': handler.date_time_string(actual_mtime)},
        kept=(('bundle', dir_key, route), fsig),
    )
    return io.BytesIO(body)


def serve_bundled_index(handler):
    """Serves GET/HEAD / and /index.html rewritten to use startup bundles when valid Board manifests are present.
    Returns (handled, stream): (False, None) lets send_head() fall through to file_head() for non-Board index pages."""
    rev, code_mtime = BUNDLE_FORMAT_REV, BUNDLE_CODE_MTIME
    try:
        with _DirReader(handler.directory) as reader:
            dir_key = reader.dir_key()
            st_idx, idx = _load_manifest(reader, dir_key, 'index.html', _parse_index_manifest)
            _load_manifest(reader, dir_key, 'app.js', _parse_app_parts)
            _load_manifest(reader, dir_key, 'panels/index.js', _parse_panels_manifest)
    except (OSError, ValueError):
        return False, None
    sig = ('/index.html', rev, st_idx.st_mtime_ns, st_idx.st_size, st_idx.st_ino)
    mtime = max(code_mtime, st_idx.st_mtime)
    zipped = _base.accepts_gzip(handler.headers.get('Accept-Encoding'))
    handler.tag = _bundle_etag(sig, zipped)
    if handler.not_modified(types.SimpleNamespace(st_mtime=mtime)):
        return True, None
    body = handler.reply_head(
        200, 'text/html', idx['html'],
        headers={'Last-Modified': handler.date_time_string(mtime)},
        kept=(('bundle', dir_key, '/index.html'), sig),
    )
    return True, io.BytesIO(body)

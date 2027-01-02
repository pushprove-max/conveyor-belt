# SPDX-License-Identifier: Apache-2.0
"""Auto-watch newly written local HTML mockups from PostToolUse hooks."""
from __future__ import annotations

import hashlib
import json
import os
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import time
from collections.abc import Mapping
from pathlib import Path
from typing import Any

if __package__:
    from . import auto_watch_pending as _pending
    from . import browserd as _browserd
    from . import cli as _cli
    from . import slots as _slots
else:
    import auto_watch_pending as _pending
    import browserd as _browserd
    import cli as _cli
    import slots as _slots

_FILE_TOOLS = frozenset({'Write', 'Edit', 'MultiEdit', 'NotebookEdit'})
_PATCH_TOOLS = frozenset({'patch', 'apply_patch'})
_SHELL_TOOLS = frozenset({'Bash', 'shell', 'run_command'})
_SCREEN_MJS = Path(__file__).resolve().parents[1] / 'opencode' / 'screen.mjs'
_KEY_BAD_RE = re.compile(r'[^A-Za-z0-9._-]')
_PRUNE_DIRS = frozenset({'.git', 'node_modules'})
_HTML_SCAN_LIMIT = 1024 * 1024
_FIRST_LOOK_SEC = 120.0
_MAX_SCAN_DEPTH = 4
_PRETOOL_WAIT_SEC = 10.0
_PRETOOL_POLL_SEC = 0.05


def session_key(env: Mapping[str, str]) -> str:
    """Derive a stable per-browser-session key shared by parent and subagents."""
    url = env.get('CB_BROWSER_URL', '').strip()
    if url:
        return _KEY_BAD_RE.sub('_', url)[:180]
    pane = env.get('TMUX_PANE', '').strip().lstrip('%')
    sock = env.get('CONVEYOR_TERM_SOCKET', '').strip()
    if not sock:
        tmux = env.get('TMUX', '').strip()
        sock = tmux.split(',', 1)[0].strip() if tmux else ''
    return f'pane_{_KEY_BAD_RE.sub("_", pane)}_{_KEY_BAD_RE.sub("_", sock)}'[:180]


def _state_paths(env: Mapping[str, str]) -> tuple[Path, Path] | None:
    rt = _browserd.default_runtime_dir(dict(env))
    if not rt.is_dir():
        return None
    aw_dir = rt / 'autowatch'
    key = session_key(env)
    return aw_dir, aw_dir / f'{key}.stamp'


def _log_error(msg: str, env: Mapping[str, str]) -> None:
    rt = _browserd.default_runtime_dir(dict(env))
    if not rt.is_dir():
        return
    log_path = rt / 'browserd.log'
    stamp = time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime())
    line = f'{stamp} browserd: auto-watch: {msg}\n'
    try:
        fd = _slots.open_private_log(log_path)
        try:
            os.write(fd, line.encode('utf-8', errors='replace'))
        finally:
            os.close(fd)
    except OSError:
        pass


def _git_call(root: Path, args: list[str], *, input_text: str | None = None) -> subprocess.CompletedProcess[str] | None:
    try:
        return subprocess.run(
            ['git', '-c', 'core.fsmonitor=false', '-C', str(root), *args],
            input=input_text,
            stdin=None if input_text is not None else subprocess.DEVNULL,
            capture_output=True,
            text=True,
            timeout=5,
            check=False,
        )
    except (OSError, subprocess.SubprocessError):
        return None


def _git_toplevel(directory: Path) -> Path | None:
    res = _git_call(directory, ['rev-parse', '--show-toplevel'])
    if res is None or res.returncode != 0:
        return None
    out = res.stdout.strip()
    return Path(os.path.realpath(out)) if out else None


def _git_is_tracked(root: Path, real: Path, env: Mapping[str, str]) -> bool:
    try:
        rel = real.relative_to(root)
    except ValueError:
        return True
    res = _git_call(root, ['ls-files', '--error-unmatch', '--', str(rel)])
    if res is None or res.returncode not in (0, 1):
        _log_error(f'git ls-files failed for {real}', env)
        return True
    return res.returncode == 0


def _git_is_ignored(root: Path, real: Path, env: Mapping[str, str]) -> bool:
    try:
        rel = real.relative_to(root)
    except ValueError:
        return True
    res = _git_call(root, ['check-ignore', '-q', '--', str(rel)])
    if res is None or res.returncode not in (0, 1):
        _log_error(f'git check-ignore failed for {real}', env)
        return True
    return res.returncode == 0


def _is_within(path: Path, folder: Path) -> bool:
    try:
        path.relative_to(folder)
        return True
    except ValueError:
        return False


def _reports_dirs(cwd: str, env: Mapping[str, str]) -> list[Path]:
    found: list[Path] = []
    seen_real: set[Path] = set()

    def add(p: str | Path) -> None:
        if not p:
            return
        real = Path(os.path.realpath(str(p)))
        if real.is_dir() and real not in seen_real:
            seen_real.add(real)
            found.append(real)

    res_reports = env.get('CONVEYOR_RESEARCH_REPORTS', '').strip()
    if res_reports:
        add(res_reports)
        parent = Path(res_reports).parent
        if parent.name == 'reports':
            add(parent)

    cur = Path(os.path.realpath(cwd)) if cwd else Path.cwd()
    while True:
        cand = cur / 'reports'
        if cand.is_dir():
            add(cand)
        if (cur / '.git').exists() or cur == cur.parent:
            break
        cur = cur.parent

    main_dir = env.get('CONVEYOR_MAIN', '').strip()
    if main_dir:
        add(Path(main_dir) / 'reports')
    return found


def _contains_html_tag(path: Path) -> bool:
    try:
        with path.open('rb') as f:
            data = f.read(_HTML_SCAN_LIMIT)
    except OSError:
        return False
    return b'<html' in data.lower()


def _git_dir(root: Path) -> Path | None:
    res = _git_call(root, ['rev-parse', '--path-format=absolute', '--git-dir'])
    if res is None or res.returncode != 0:
        return None
    out = res.stdout.strip()
    return Path(out) if out else None


def _is_ignored_in_reports(root: Path, real: Path, rdir: Path, env: Mapping[str, str]) -> bool:
    """Return True if real is ignored by a rule other than the reports folder's blanket ignore."""
    try:
        rel = real.relative_to(root)
    except ValueError:
        return True
    res = _git_call(root, ['check-ignore', '-v', '-z', '--stdin'], input_text=f'{rel}\0')
    if res is None or res.returncode not in (0, 1):
        _log_error(f'git check-ignore failed for {real}', env)
        return True
    if res.returncode == 1:
        return False

    blanket_files = {
        os.path.realpath(rdir / '.gitignore'),
        os.path.realpath(rdir / 'research' / '.gitignore'),
    }
    rdir_real = os.path.realpath(rdir)

    def parse_blanket(stdout: str) -> tuple[str, int] | None:
        parts = stdout.split('\0')
        if len(parts) < 3:
            return None
        source, lineno, pattern = parts[0], parts[1], parts[2]
        if not source or os.path.isabs(source) or not lineno.isdigit() or pattern.startswith('!'):
            return None
        src_path = Path(os.path.realpath(root / source))
        if not _is_within(src_path, root):
            return None
        src_real = str(src_path)
        is_blanket = (
            (pattern == '*' and src_real in blanket_files)
            or (source == '.gitignore' and os.path.realpath(root / pattern.strip('/')) == rdir_real)
        )
        if not is_blanket:
            return None
        return source, int(lineno)

    first = parse_blanket(res.stdout)
    if first is None:
        return True

    git_dir = _git_dir(root)
    if git_dir is None:
        _log_error(f'git rev-parse --git-dir failed for {root}', env)
        return True

    # Mirror only the .gitignore chain from root to real.parent so git evaluates the real path
    # without the matched blanket line(s), catching rules like /reports/research/dist/*.html.
    with tempfile.TemporaryDirectory(prefix='cb-gi-') as td:
        tmp = Path(td)
        chain = [root, *[root / Path(*rel.parts[:i]) for i in range(1, len(rel.parts))]]
        gi_lines: dict[str, list[str]] = {}
        for folder in chain:
            rel_folder = folder.relative_to(root)
            dst_dir = tmp / rel_folder
            dst_dir.mkdir(parents=True, exist_ok=True)
            src_gi = folder / '.gitignore'
            try:
                if src_gi.is_file() and not src_gi.is_symlink():
                    src_rel = str(src_gi.relative_to(root))
                    lines = src_gi.read_text(encoding='utf-8', errors='surrogateescape').splitlines(keepends=True)
                    gi_lines[src_rel] = lines
                    (dst_dir / '.gitignore').write_text(''.join(lines), encoding='utf-8', errors='surrogateescape')
            except OSError as exc:
                _log_error(f'could not read {src_gi}: {exc}', env)
                return True

        hit: tuple[str, int] | None = first
        for _ in range(6):
            source, lineno = hit
            lines = gi_lines.get(source)
            if lines is None or not (1 <= lineno <= len(lines)):
                return True
            lines[lineno - 1] = '\n'
            try:
                (tmp / source).write_text(''.join(lines), encoding='utf-8', errors='surrogateescape')
            except OSError as exc:
                _log_error(f'could not update mirrored {source}: {exc}', env)
                return True
            sub = _git_call(
                tmp,
                ['--git-dir', str(git_dir), '--work-tree', str(tmp),
                 'check-ignore', '-v', '-z', '--no-index', '--stdin'],
                input_text=f'{rel}\0',
            )
            if sub is None or sub.returncode not in (0, 1):
                _log_error(f'git check-ignore failed for {rel}', env)
                return True
            if sub.returncode == 1:
                return False
            hit = parse_blanket(sub.stdout)
            if hit is None:
                return True
    return True


def is_mockup(path: str, reports_dirs: list[Path], env: Mapping[str, str]) -> Path | None:
    """Return the resolved path if path is a local HTML mockup eligible for auto-watch, else None."""
    if not path or not isinstance(path, str) or any(ord(c) < 32 or ord(c) == 127 for c in path):
        return None
    try:
        real = Path(os.path.realpath(path))
        st = real.stat()
    except OSError:
        return None
    if not stat.S_ISREG(st.st_mode) or real.suffix.lower() != '.html':
        return None
    if not _contains_html_tag(real):
        return None
    root = _git_toplevel(real.parent)
    if root is not None and _git_is_tracked(root, real, env):
        return None
    matched_rdir = next((rdir for rdir in reports_dirs if _is_within(real, rdir)), None)
    if matched_rdir is not None:
        if root is not None and _is_ignored_in_reports(root, real, matched_rdir, env):
            return None
        return real
    if root is not None and not _git_is_ignored(root, real, env):
        return real
    return None


def _abs(cwd: str, raw: str) -> str:
    if os.path.isabs(raw):
        return raw
    return os.path.join(cwd or os.getcwd(), raw)


def _patch_calls(text: str, cwd: str, env: Mapping[str, str]) -> list[tuple[str, dict[str, Any]]]:
    """Delegate patch parsing to the canonical conveyor/opencode/screen.mjs patchcalls()."""
    node_bin = shutil.which('node')
    if not node_bin:
        _log_error('node not found; cannot parse patch payload with screen.mjs', env)
        return []
    script = (
        'import { readFileSync } from "node:fs";'
        'import { pathToFileURL } from "node:url";'
        'const { patchcalls } = await import(pathToFileURL(process.argv[1]).href);'
        'const { text, cwd } = JSON.parse(readFileSync(0, "utf8"));'
        'process.stdout.write(JSON.stringify(patchcalls(text, cwd, { markEmptyDelete: true })));'
    )
    try:
        res = subprocess.run(
            [node_bin, '--input-type=module', '-e', script, str(_SCREEN_MJS)],
            input=json.dumps({'text': text, 'cwd': cwd}),
            capture_output=True,
            text=True,
            timeout=5,
            check=False,
        )
    except (OSError, subprocess.SubprocessError) as exc:
        _log_error(f'patch parser failed: {exc}', env)
        return []
    if res.returncode != 0:
        _log_error(f'patch parser rejected payload: {(res.stderr or res.stdout).strip()[:300]}', env)
        return []
    try:
        parsed = json.loads(res.stdout)
    except ValueError as exc:
        _log_error(f'patch parser returned invalid JSON: {exc}', env)
        return []
    if not isinstance(parsed, list):
        return []
    calls: list[tuple[str, dict[str, Any]]] = []
    for entry in parsed:
        if isinstance(entry, list) and len(entry) == 2 and isinstance(entry[0], str) and isinstance(entry[1], dict):
            calls.append((entry[0], entry[1]))
    return calls


def _patch_paths(text: str, cwd: str, env: Mapping[str, str]) -> list[str]:
    return [
        ti['file_path']
        for _, ti in _patch_calls(text, cwd, env)
        if isinstance(ti.get('file_path'), str) and ti['file_path']
    ]


def _extract_file_paths(tool: str, ti: dict[str, Any], cwd: str, env: Mapping[str, str]) -> list[str]:
    if tool in _PATCH_TOOLS:
        raw = ti.get('patchText') or ti.get('input') or ti.get('patch') or ti.get('command') or ''
        return _patch_paths(raw, cwd, env) if isinstance(raw, str) else []
    paths: list[str] = []
    for key in ('file_path', 'notebook_path', 'path'):
        val = ti.get(key)
        if isinstance(val, str) and val:
            paths.append(_abs(cwd, val))
    edits = ti.get('edits')
    if isinstance(edits, list):
        for item in edits:
            if isinstance(item, dict):
                fp = item.get('file_path') or item.get('path')
                if isinstance(fp, str) and fp:
                    paths.append(_abs(cwd, fp))
    return paths


def _scan_reports_html(reports_dirs: list[Path], cutoff_ns: int) -> list[tuple[str, int]]:
    hits: list[tuple[str, int]] = []
    seen_real: set[str] = set()
    for rdir in reports_dirs:
        base_depth = len(rdir.parts)
        for root_str, dirnames, filenames in os.walk(rdir):
            depth = len(Path(root_str).parts) - base_depth
            if depth >= _MAX_SCAN_DEPTH:
                dirnames[:] = []
            else:
                dirnames[:] = [d for d in dirnames if d not in _PRUNE_DIRS]
            for name in filenames:
                if not name.lower().endswith('.html'):
                    continue
                full = os.path.join(root_str, name)
                try:
                    st = os.stat(full)
                except OSError:
                    continue
                stamp_ns = max(st.st_mtime_ns, st.st_ctime_ns)
                if not stat.S_ISREG(st.st_mode) or stamp_ns <= cutoff_ns:
                    continue
                real = os.path.realpath(full)
                if real not in seen_real:
                    seen_real.add(real)
                    hits.append((real, stamp_ns))
    return hits


def _touch_stamp(aw_dir: Path, stamp_path: Path, mtime_ns: int, env: Mapping[str, str]) -> None:
    try:
        _slots.ensure_private_dir(aw_dir)
        if not stamp_path.exists():
            stamp_path.touch(mode=0o600)
        os.utime(stamp_path, ns=(mtime_ns, mtime_ns))
    except OSError as exc:
        _log_error(f'could not update stamp: {exc}', env)


def _browser_ready(env: Mapping[str, str]) -> str | None:
    """Resolve the browser endpoint and return it only when a browser is available."""
    try:
        base_url = _cli.resolve_endpoint(env)
    except (OSError, RuntimeError, ValueError, subprocess.SubprocessError) as exc:
        if env.get('CB_BROWSER_URL', '').strip():
            _log_error(f'could not resolve browser endpoint: {exc}', env)
        return None
    try:
        st_code, st_data = _cli._http_call(base_url, 'GET', '/cb/v1/status', timeout=5.0)
    except (OSError, RuntimeError, ValueError, TimeoutError) as exc:
        _log_error(f'status request failed: {exc}', env)
        return None
    if st_code == 200 and isinstance(st_data, dict):
        browser_err = st_data.get('browserError')
        if browser_err:
            _log_error(str(browser_err), env)
            return None
        if st_data.get('hasBrowser') is False:
            return None
    return base_url


def _watch_candidates(base_url: str, candidates: list[str], reports_dirs: list[Path], env: Mapping[str, str]) -> None:
    for cand in candidates:
        real = is_mockup(cand, reports_dirs, env)
        if real is None:
            continue
        real_str = str(real)
        try:
            status, data = _cli._http_call(
                base_url, 'POST', '/cb/v1/watch', {'path': real_str, 'auto': True}, timeout=10.0,
            )
        except (OSError, RuntimeError, ValueError, TimeoutError) as exc:
            _log_error(f'watch request failed for {real_str}: {exc}', env)
            continue
        if status != 200:
            err = data.get('error') if isinstance(data, dict) else str(data)
            _log_error(f'watch failed ({status}) for {real_str}: {err}', env)


def _file_stat_sig(path: str) -> list[int] | None:
    try:
        st = os.stat(path)
    except OSError:
        return None
    if not stat.S_ISREG(st.st_mode):
        return None
    return [st.st_mtime_ns, st.st_ctime_ns, st.st_size, st.st_ino]


def _file_sha256(path: str) -> str | None:
    h = hashlib.sha256()
    try:
        with open(path, 'rb') as f:
            for chunk in iter(lambda: f.read(65536), b''):
                h.update(chunk)
    except OSError:
        return None
    return h.hexdigest()


def _has_utf8_bom(path: str) -> bool | None:
    try:
        with open(path, 'rb') as f:
            return f.read(3) == b'\xef\xbb\xbf'
    except FileNotFoundError:
        return False
    except OSError:
        return None


def _replace_patch_lines(current: str, old_string: str, replacement: str | None) -> str | None:
    """Delete (replacement=None) or replace a uniquely matching whole-line block, as OpenCode apply_patch does."""
    idx = current.find(old_string)
    if idx < 0 or current.find(old_string, idx + 1) >= 0:
        return None
    end = idx + len(old_string)
    if (idx == 0 or current[idx - 1] == '\n') and (end == len(current) or current[end] == '\n'):
        if replacement is not None:
            return current[:idx] + replacement + current[end:]
        if end < len(current):
            return current[:idx] + current[end + 1:]
        if idx > 0:
            return current[:idx - 1] + current[end:]
        return ''
    return None


def _apply_text_edit(
    current: str | None,
    old_string: str,
    new_string: str,
    replace_all: bool,
    *,
    allow_patch_hunk: bool = False,
    delete_lines: bool = False,
) -> str | None:
    if current is None:
        return None
    if not old_string:
        # OpenCode Edit rejects an empty oldString; patch insert-only hunks match screen.mjs.
        if not allow_patch_hunk:
            return None
        if not new_string:
            return current
        return new_string if current == '' else current + ('' if current.endswith('\n') else '\n') + new_string
    if old_string == new_string and not allow_patch_hunk:
        return None
    if replace_all:
        if old_string not in current:
            return None
        return current if old_string == new_string else current.replace(old_string, new_string)
    if delete_lines:
        return _replace_patch_lines(current, old_string, None)
    if allow_patch_hunk and not new_string:
        return _replace_patch_lines(current, old_string, '')
    if current.count(old_string) != 1:
        return None
    return current if old_string == new_string else current.replace(old_string, new_string, 1)


def _read_text_exact(path: str) -> tuple[bool, str | None]:
    try:
        with open(path, 'r', encoding='utf-8', newline='') as f:
            return True, f.read()
    except FileNotFoundError:
        return True, None
    except (OSError, UnicodeDecodeError):
        return False, None


def _next_patch_add_nl(cur: bool, prev: str | None, old_s: str, new_s: str, delete_lines: bool) -> bool:
    if not old_s and new_s:
        return False
    if prev is not None and not prev.endswith('\n') and old_s and old_s != new_s:
        if delete_lines:
            return True
        if not new_s or new_s.endswith('\n'):
            idx = prev.find(old_s)
            at_line = idx == 0 or prev[idx - 1] == '\n' or (idx == 1 and prev[0] == '\ufeff')
            return cur or (idx >= 0 and idx + len(old_s) == len(prev) and at_line)
    return cur


def _expected_html_hashes(tool: str, ti: dict[str, Any], cwd: str, env: Mapping[str, str]) -> dict[str, list[str]]:
    """Compute expected post-edit SHA-256 digests so a failed edit cannot match another writer's save."""
    is_patch = tool in _PATCH_TOOLS
    if is_patch:
        raw = ti.get('patchText') or ti.get('input') or ti.get('patch') or ti.get('command') or ''
        calls = _patch_calls(raw, cwd, env) if isinstance(raw, str) else []
    else:
        calls = [(tool, ti)]

    virtual_text: dict[str, str | None] = {}
    patch_add_nl: set[str] = set()
    invalid: set[str] = set()
    for call_tool, call_ti in calls:
        raw_fp = call_ti.get('file_path') or call_ti.get('notebook_path') or call_ti.get('path')
        if not isinstance(raw_fp, str) or not raw_fp:
            continue
        fp = _abs(cwd, raw_fp)
        if not fp.lower().endswith('.html') or fp in invalid:
            continue
        if call_tool == 'Write':
            content = call_ti.get('content')
            if not isinstance(content, str):
                invalid.add(fp)
                continue
            # OpenCode Write preserves an existing file's leading UTF-8 BOM.
            if not is_patch and content and not content.startswith('\ufeff'):
                bom = _has_utf8_bom(fp)
                if bom is None:
                    invalid.add(fp)
                    continue
                if bom:
                    content = '\ufeff' + content
            virtual_text[fp] = content
            if is_patch:
                patch_add_nl.add(fp)
        elif call_tool == 'Edit':
            old_s = call_ti.get('old_string')
            new_s = call_ti.get('new_string')
            if not isinstance(old_s, str) or not isinstance(new_s, str):
                invalid.add(fp)
                continue
            if fp not in virtual_text:
                ok, cur = _read_text_exact(fp)
                if not ok:
                    invalid.add(fp)
                    continue
                virtual_text[fp] = cur
            prev = virtual_text[fp]
            del_lines = call_ti.get('delete_lines') is True
            nxt = _apply_text_edit(
                prev,
                old_s,
                new_s,
                call_ti.get('replace_all') is True,
                allow_patch_hunk=is_patch,
                delete_lines=del_lines,
            )
            if nxt is None:
                invalid.add(fp)
                continue
            if is_patch:
                if _next_patch_add_nl(fp in patch_add_nl, prev, old_s, new_s, del_lines):
                    patch_add_nl.add(fp)
                else:
                    patch_add_nl.discard(fp)
            virtual_text[fp] = nxt
        elif call_tool == 'MultiEdit':
            edits = call_ti.get('edits')
            if not isinstance(edits, list):
                invalid.add(fp)
                continue
            if fp not in virtual_text:
                ok, cur = _read_text_exact(fp)
                if not ok:
                    invalid.add(fp)
                    continue
                virtual_text[fp] = cur
            cur_text = virtual_text[fp]
            eof_nl = fp in patch_add_nl
            for item in edits:
                if not isinstance(item, dict):
                    cur_text = None
                    break
                old_s = item.get('old_string')
                new_s = item.get('new_string')
                if not isinstance(old_s, str) or not isinstance(new_s, str):
                    cur_text = None
                    break
                prev = cur_text
                del_lines = item.get('delete_lines') is True
                cur_text = _apply_text_edit(
                    prev,
                    old_s,
                    new_s,
                    item.get('replace_all') is True,
                    allow_patch_hunk=is_patch,
                    delete_lines=del_lines,
                )
                if cur_text is None:
                    break
                if is_patch:
                    eof_nl = _next_patch_add_nl(eof_nl, prev, old_s, new_s, del_lines)
            if cur_text is None:
                invalid.add(fp)
                continue
            if is_patch:
                if eof_nl:
                    patch_add_nl.add(fp)
                else:
                    patch_add_nl.discard(fp)
            virtual_text[fp] = cur_text

    hashes: dict[str, list[str]] = {}
    for fp, text in virtual_text.items():
        if fp not in invalid and isinstance(text, str) and text:
            digests = [hashlib.sha256(text.encode('utf-8')).hexdigest()]
            # screen.mjs joins patch lines with '\n', omitting OpenCode's final newline on Add File
            # and on Update File deletes or EOF replacements ending in a blank line when the file lacked a trailing newline.
            if is_patch and (fp in patch_add_nl or not text.endswith('\n')):
                digests.append(hashlib.sha256((text + '\n').encode('utf-8')).hexdigest())
            hashes[fp] = digests
    return hashes


def pretool_snapshot(payload: dict[str, Any], *, env: Mapping[str, str] | None = None) -> dict[str, Any] | None:
    """Snapshot candidate HTML paths and expected content hashes before an edit in a legacy OpenCode session."""
    e = os.environ if env is None else env
    if e.get('CONVEYOR_CARD'):
        return None
    if not e.get('CB_BROWSER_URL', '').strip() and not e.get('TMUX_PANE', '').strip():
        return None
    tool = payload.get('tool_name') or ''
    if not isinstance(tool, str) or tool not in (_FILE_TOOLS | _PATCH_TOOLS):
        return None
    ti = payload.get('tool_input') if isinstance(payload.get('tool_input'), dict) else {}
    cwd = payload.get('cwd') if isinstance(payload.get('cwd'), str) else os.getcwd()
    base_url: str | None = None
    if tool in _PATCH_TOOLS:
        base_url = _browser_ready(e)
        if not base_url:
            return None
    expected = _expected_html_hashes(tool, ti, cwd, e)
    if not expected:
        return None
    if base_url is None:
        base_url = _browser_ready(e)
        if not base_url:
            return None
    reports_dirs = [str(d) for d in _reports_dirs(cwd, e)]
    owner = _pending.owner_fields(payload)
    if owner is None:
        return None
    return {
        **owner,
        'base_url': base_url,
        'reports_dirs': reports_dirs,
        'paths': {c: {'before': _file_stat_sig(c), 'sha256s': shas} for c, shas in expected.items()},
    }


def _pending_dir(env: Mapping[str, str]) -> tuple[Path, Path] | None:
    info = _state_paths(env)
    if info is None:
        return None
    aw_dir, _ = info
    return aw_dir, aw_dir / 'pending' / session_key(env)


def _save_pending_snapshot(snapshot: dict[str, Any], payload: dict[str, Any], env: Mapping[str, str]) -> Path | None:
    return _pending.save_pending_snapshot(_pending_dir(env), snapshot, payload, env, _log_error)


def _update_pending_file(pending_file: str, matched: list[str], env: Mapping[str, str]) -> None:
    _pending.update_pending_file(_pending_dir(env), pending_file, matched, env, _log_error)


_pending_lock = _pending.pending_lock
_cleanup_pending_dirs = _pending.cleanup_pending_dirs
_snapshot_fields = _pending.snapshot_fields


def _match_pending(
    record: Mapping[str, Any],
    base_url: str,
    reports_dirs: list[Path],
    pending: dict[str, dict[str, Any]],
    env: Mapping[str, str],
    *,
    pending_file: str | None = None,
) -> list[str]:
    """Match pending HTML paths and watch them only while the snapshot owner is still alive."""
    if not _pending.owner_alive(record):
        return []
    if pending_file is not None and not os.path.exists(pending_file):
        return []
    matched: list[str] = []
    for cand, spec in list(pending.items()):
        after = _file_stat_sig(cand)
        if after is None or after == spec.get('before') or after[2] <= 0:
            continue
        if _file_sha256(cand) in spec['sha256s']:
            matched.append(cand)
    if not matched:
        return []
    if not _pending.owner_alive(record):
        return []
    if pending_file is not None and not os.path.exists(pending_file):
        return []
    _watch_candidates(base_url, matched, reports_dirs, env)
    return matched


def wait_snapshot(snapshot: dict[str, Any], *, env: Mapping[str, str] | None = None,
                  timeout: float = _PRETOOL_WAIT_SEC, poll_sec: float = _PRETOOL_POLL_SEC) -> int:
    """Wait briefly for snapshotted HTML paths to match the expected content, then auto-watch them."""
    e = os.environ if env is None else env
    fields = _snapshot_fields(snapshot)
    if fields is None:
        return 0
    base_url, reports_dirs, pending = fields
    raw_pf = snapshot.get('pending_file')
    pending_file: str | None = None
    if isinstance(raw_pf, str) and raw_pf:
        info = _pending_dir(e)
        if info is not None and Path(raw_pf).parent == info[1]:
            pending_file = raw_pf
    deadline = time.monotonic() + timeout
    while pending and time.monotonic() < deadline:
        if not _pending.owner_alive(snapshot):
            if pending_file is not None:
                _update_pending_file(pending_file, list(pending), e)
            break
        if pending_file is not None and not os.path.exists(pending_file):
            break
        changed = _match_pending(snapshot, base_url, reports_dirs, pending, e, pending_file=pending_file)
        if changed:
            for cand in changed:
                del pending[cand]
            if pending_file is not None:
                _update_pending_file(pending_file, changed, e)
        if pending:
            time.sleep(poll_sec)
    return 0


def check_pending_snapshots(payload: dict[str, Any], *, env: Mapping[str, str] | None = None) -> int:
    """Check persisted legacy OpenCode pretool snapshots when a state event arrives."""
    e = os.environ if env is None else env
    if e.get('CONVEYOR_CARD'):
        return 0
    state = payload.get('state')
    if state not in ('working', 'idle', 'clear'):
        return 0
    sid = payload.get('session_id')
    if not isinstance(sid, str) or not sid:
        return 0
    stop = payload.get('stop') is True
    clear_prompt = payload.get('clearPrompt') if isinstance(payload.get('clearPrompt'), str) else ''
    info = _pending_dir(e)
    if info is None:
        return 0
    aw_dir, pending_dir = info
    if not pending_dir.is_dir():
        return 0
    to_check: list[tuple[Path, dict[str, Any], bool]] = []
    try:
        with _pending_lock(aw_dir):
            if not pending_dir.is_dir():
                return 0
            for p in sorted(pending_dir.glob('*.json')):
                try:
                    data = json.loads(p.read_text(encoding='utf-8'))
                except (OSError, ValueError):
                    p.unlink(missing_ok=True)
                    continue
                if not isinstance(data, dict):
                    p.unlink(missing_ok=True)
                    continue
                # Legacy OpenCode emits state only for top-level sessions, so check every snapshot in this pane.
                # Drop snapshots whose owner process exited or was replaced (PID reuse), and keep unmatched
                # snapshots from other session IDs while their process may still finish.
                if not _pending.owner_alive(data):
                    p.unlink(missing_ok=True)
                    continue
                same_sid = data.get('session_id') == sid
                call_id = data.get('tool_use_id') if isinstance(data.get('tool_use_id'), str) else ''
                done = same_sid and (
                    (state == 'idle' and stop) or state == 'clear' or bool(
                        call_id and clear_prompt == f'opencode:{call_id}'
                    )
                )
                to_check.append((p, data, done))
                if done:
                    p.unlink(missing_ok=True)
            _cleanup_pending_dirs(aw_dir, pending_dir)
    except OSError as exc:
        _log_error(f'could not read pending snapshots: {exc}', e)
        return 0

    for p, data, done in to_check:
        fields = _snapshot_fields(data)
        if fields is None:
            continue
        base_url, reports_dirs, pending = fields
        matched = _match_pending(
            data, base_url, reports_dirs, pending, e,
            pending_file=None if done else str(p),
        )
        if matched and not done:
            _update_pending_file(str(p), matched, e)
    return 0


def process_hook(payload: dict[str, Any], *, env: Mapping[str, str] | None = None) -> int:
    """Inspect one PostToolUse hook payload and auto-watch any newly written mockup."""
    e = os.environ if env is None else env
    if e.get('CONVEYOR_CARD'):
        return 0
    if not e.get('CB_BROWSER_URL', '').strip() and not e.get('TMUX_PANE', '').strip():
        return 0
    tool = payload.get('tool_name') or ''
    if not isinstance(tool, str):
        return 0
    ti = payload.get('tool_input') if isinstance(payload.get('tool_input'), dict) else {}
    cwd = payload.get('cwd') if isinstance(payload.get('cwd'), str) else os.getcwd()
    reports_dirs = _reports_dirs(cwd, e)
    paths_info = _state_paths(e)
    aw_dir, stamp_path = paths_info if paths_info else (None, None)

    is_shell = tool in _SHELL_TOOLS
    base_url: str | None = None
    candidates: list[str] = []
    max_ns = 0
    if is_shell:
        if not reports_dirs:
            return 0
        # Check browser availability before scanning reports so no-browser hosts do no work.
        base_url = _browser_ready(e)
        if not base_url:
            return 0
        if stamp_path is not None and stamp_path.is_file():
            try:
                cutoff_ns = stamp_path.stat().st_mtime_ns
            except OSError:
                cutoff_ns = int((time.time() - _FIRST_LOOK_SEC) * 1_000_000_000)
        else:
            cutoff_ns = int((time.time() - _FIRST_LOOK_SEC) * 1_000_000_000)
        hits = _scan_reports_html(reports_dirs, cutoff_ns)
        for p, ns in hits:
            candidates.append(p)
            max_ns = max(max_ns, ns)
    elif tool in _PATCH_TOOLS:
        base_url = _browser_ready(e)
        if not base_url:
            return 0
        candidates = _extract_file_paths(tool, ti, cwd, e)
    elif tool in _FILE_TOOLS:
        candidates = _extract_file_paths(tool, ti, cwd, e)
    else:
        return 0

    candidates = [c for c in candidates if c.lower().endswith('.html')]
    if not candidates:
        return 0

    if base_url is None:
        base_url = _browser_ready(e)
        if not base_url:
            return 0

    _watch_candidates(base_url, candidates, reports_dirs, e)

    if is_shell and max_ns > 0 and aw_dir is not None and stamp_path is not None:
        _touch_stamp(aw_dir, stamp_path, max_ns, e)
    return 0


def main(argv: list[str] | None = None) -> int:
    try:
        args = sys.argv[1:] if argv is None else argv
        raw = sys.stdin.read()
        if not raw.strip():
            return 0
        payload = json.loads(raw)
        if not isinstance(payload, dict):
            return 0
        if args == ['--pretool-snapshot']:
            snap = pretool_snapshot(payload)
            if snap is not None:
                saved = _save_pending_snapshot(snap, payload, os.environ)
                if saved is not None:
                    snap['pending_file'] = str(saved)
                sys.stdout.write(json.dumps(snap))
            return 0
        if args == ['--wait-snapshot']:
            return wait_snapshot(payload)
        if args == ['--check-pending']:
            return check_pending_snapshots(payload)
        return process_hook(payload)
    except Exception as exc:  # noqa: BLE001 — hook must never fail a tool call.
        _log_error(str(exc), os.environ)
        return 0


if __name__ == '__main__':
    sys.exit(main())

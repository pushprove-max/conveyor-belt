# SPDX-License-Identifier: Apache-2.0
"""Auto-watch newly written local HTML mockups from PostToolUse hooks."""
from __future__ import annotations

import json
import os
import re
import shutil
import stat
import subprocess
import sys
import time
from collections.abc import Mapping
from pathlib import Path
from typing import Any

if __package__:
    from . import browserd as _browserd
    from . import cli as _cli
    from . import slots as _slots
else:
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
    parts = res.stdout.split('\0')
    if len(parts) < 3:
        return True
    source, _, pattern = parts[0], parts[1], parts[2]
    src_real = os.path.realpath(root / source)
    blanket_files = {
        os.path.realpath(rdir / '.gitignore'),
        os.path.realpath(rdir / 'research' / '.gitignore'),
    }
    is_blanket = (
        (pattern == '*' and src_real in blanket_files)
        or (source == '.gitignore' and os.path.realpath(root / pattern.strip('/')) == os.path.realpath(rdir))
    )
    if not is_blanket:
        return True
    rel_base = Path(src_real).parent if (pattern == '*' and src_real in blanket_files) else rdir
    try:
        rel_to_rdir = real.relative_to(rel_base)
    except ValueError:
        return True
    sub = _git_call(root, ['check-ignore', '-q', '--no-index', '--', str(rel_to_rdir)])
    if sub is None or sub.returncode not in (0, 1):
        _log_error(f'git check-ignore failed for {rel_to_rdir}', env)
        return True
    return sub.returncode == 0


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


def _patch_paths(text: str, cwd: str, env: Mapping[str, str]) -> list[str]:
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
        'const paths = patchcalls(text, cwd).map(([, ti]) => ti.file_path).filter(p => typeof p === "string" && p);'
        'process.stdout.write(JSON.stringify(paths));'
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
    return [p for p in parsed if isinstance(p, str) and p] if isinstance(parsed, list) else []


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
    candidates: list[str] = []
    max_ns = 0
    if is_shell:
        if not reports_dirs:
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
    elif tool in _FILE_TOOLS or tool in _PATCH_TOOLS:
        candidates = _extract_file_paths(tool, ti, cwd, e)
    else:
        return 0

    candidates = [c for c in candidates if c.lower().endswith('.html')]
    if not candidates:
        return 0

    # Check browser availability before reading files or running git so no-browser hosts do no work.
    try:
        base_url = _cli.resolve_endpoint(e)
    except (OSError, RuntimeError, ValueError, subprocess.SubprocessError) as exc:
        if e.get('CB_BROWSER_URL', '').strip():
            _log_error(f'could not resolve browser endpoint: {exc}', e)
        return 0

    try:
        st_code, st_data = _cli._http_call(base_url, 'GET', '/cb/v1/status', timeout=5.0)
    except (OSError, RuntimeError, ValueError, TimeoutError) as exc:
        _log_error(f'status request failed: {exc}', e)
        return 0
    if st_code == 200 and isinstance(st_data, dict) and st_data.get('hasBrowser') is False:
        return 0

    for cand in candidates:
        real = is_mockup(cand, reports_dirs, e)
        if real is None:
            continue
        real_str = str(real)
        try:
            status, data = _cli._http_call(
                base_url, 'POST', '/cb/v1/watch', {'path': real_str, 'auto': True}, timeout=10.0,
            )
        except (OSError, RuntimeError, ValueError, TimeoutError) as exc:
            _log_error(f'watch request failed for {real_str}: {exc}', e)
            continue
        if status != 200:
            err = data.get('error') if isinstance(data, dict) else str(data)
            _log_error(f'watch failed ({status}) for {real_str}: {err}', e)

    if is_shell and max_ns > 0 and aw_dir is not None and stamp_path is not None:
        _touch_stamp(aw_dir, stamp_path, max_ns, e)
    return 0


def main() -> int:
    try:
        raw = sys.stdin.read()
        if not raw.strip():
            return 0
        payload = json.loads(raw)
        if not isinstance(payload, dict):
            return 0
        return process_hook(payload)
    except Exception as exc:  # noqa: BLE001 — hook must never fail a tool call.
        _log_error(str(exc), os.environ)
        return 0


if __name__ == '__main__':
    sys.exit(main())

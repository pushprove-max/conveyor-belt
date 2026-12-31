# SPDX-License-Identifier: Apache-2.0
"""Browser binary discovery, launch flags, Linux scope wrapping, and sandbox retry.

Sole file in the repository holding browser-discovery and launch strings for the
per-terminal browser manager (exact-path exemption in .conveyor/no-browser-tests.sh).
"""
from __future__ import annotations

import os
import platform
import re
import shutil
import signal
import subprocess
import threading
import time
from collections.abc import Callable, Mapping, Sequence
from dataclasses import dataclass
from pathlib import Path
from urllib.parse import urlparse

_DEVTOOLS_WS_RE = re.compile(r'DevTools listening on (ws://\S+)')
_BROWSER_UUID_RE = re.compile(r'^/devtools/browser/([^/?#]+)$')
_PW_REV_RE = re.compile(r'^[0-9]{1,9}$')

_SANDBOX_FAIL_PATTERNS = (
    re.compile(r'no usable sandbox', re.IGNORECASE),
    re.compile(r'suid sandbox', re.IGNORECASE),
    re.compile(r'setuid sandbox', re.IGNORECASE),
    re.compile(r'chrome[_-]sandbox', re.IGNORECASE),
    re.compile(r'sandbox_linux', re.IGNORECASE),
    re.compile(r'failed to move to new namespace', re.IGNORECASE),
    re.compile(r'fatal:zygote', re.IGNORECASE),
    re.compile(r'operation not permitted.*sandbox|sandbox.*operation not permitted', re.IGNORECASE),
    re.compile(r'zygote host.*not properly configured', re.IGNORECASE),
    re.compile(r'running as root without --no-sandbox', re.IGNORECASE),
)

_SYSTEM_NAMES = (
    'google-chrome',
    'google-chrome-stable',
    'chromium',
    'chromium-browser',
    'microsoft-edge',
    'microsoft-edge-stable',
    'brave-browser',
)

_MAC_APP_PATHS = (
    '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
    '/Applications/Chromium.app/Contents/MacOS/Chromium',
    '/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge',
    '/Applications/Brave Browser.app/Contents/MacOS/Brave Browser',
)

_BASE_LAUNCH_FLAGS = (
    '--headless=new',
    '--remote-debugging-address=127.0.0.1',
    '--remote-debugging-port=0',
    '--no-first-run',
    '--no-default-browser-check',
    '--window-size=1280,800',
    '--mute-audio',
    '--ignore-certificate-errors',
    '--disable-popup-blocking',
    '--disable-renderer-backgrounding',
    '--disable-background-timer-throttling',
    '--disable-backgrounding-occluded-windows',
    '--disable-dev-shm-usage',
    '--password-store=basic',
    '--use-mock-keychain',
)

INSTALL_HINT = (
    'No supported browser binary found. Install Chromium with '
    '`npx playwright install chromium` or install Chrome/Chromium/Edge/Brave, '
    'or set CB_BROWSER_BIN to the executable path.'
)


class BrowserNotFoundError(FileNotFoundError):
    """Raised when no usable browser binary can be resolved."""


class BrowserLaunchError(RuntimeError):
    """Raised when a browser process fails to start or emit its DevTools URL."""


@dataclass
class LaunchedBrowser:
    """Handle and parsed DevTools endpoint for a spawned browser process."""

    proc: subprocess.Popen
    binary: str
    ws_url: str
    host: str
    port: int
    browser_uuid: str
    used_no_sandbox: bool
    used_scope: bool
    command: list[str]
    stderr_tail: str = ''


def missing_browser_hint() -> str:
    """Return the actionable install hint shown when no browser binary is installed."""
    return INSTALL_HINT


def _is_executable(path: str) -> bool:
    return bool(path) and os.path.isfile(path) and os.access(path, os.X_OK)


def playwright_browsers_dir(
    env: Mapping[str, str] | None = None,
    *,
    system: str | None = None,
) -> Path:
    """Return the Playwright browsers cache directory (matches shotsbin() in shots.sh)."""
    e = os.environ if env is None else env
    override = e.get('PLAYWRIGHT_BROWSERS_PATH', '').strip()
    if override:
        return Path(override)
    sys_name = platform.system() if system is None else system
    home = Path(e.get('HOME') or str(Path.home()))
    if sys_name == 'Darwin':
        return home / 'Library' / 'Caches' / 'ms-playwright'
    xdg_cache = e.get('XDG_CACHE_HOME', '').strip()
    return (Path(xdg_cache) if xdg_cache else home / '.cache') / 'ms-playwright'


def find_playwright_chromium(
    env: Mapping[str, str] | None = None,
    *,
    system: str | None = None,
) -> str | None:
    """Return the newest completed Playwright Chromium executable, or None."""
    base = playwright_browsers_dir(env, system=system)
    if not base.is_dir():
        return None
    best_rev = -1
    best_path: str | None = None
    candidates = list(base.glob('chromium-[0-9]*/chrome-linux*/chrome'))
    candidates.extend(base.glob('chromium-[0-9]*/chrome-mac*/*.app/Contents/MacOS/*'))
    for cand in candidates:
        path_s = str(cand)
        if not _is_executable(path_s):
            continue
        try:
            rel = cand.relative_to(base)
        except ValueError:
            continue
        top = rel.parts[0] if rel.parts else ''
        if not top.startswith('chromium-'):
            continue
        rev_s = top[len('chromium-'):]
        if not _PW_REV_RE.fullmatch(rev_s):
            continue
        if not (base / top / 'INSTALLATION_COMPLETE').exists():
            continue
        rev = int(rev_s)
        if rev > best_rev:
            best_rev = rev
            best_path = path_s
    return best_path


def find_system_browser(
    *,
    which: Callable[[str], str | None] = shutil.which,
    system: str | None = None,
    mac_paths: Sequence[str] = _MAC_APP_PATHS,
) -> str | None:
    """Return the first system Chrome, Chromium, Edge, or Brave binary on PATH or macOS /Applications."""
    for name in _SYSTEM_NAMES:
        found = which(name)
        if found and _is_executable(found):
            return found
    sys_name = platform.system() if system is None else system
    if sys_name == 'Darwin':
        for path in mac_paths:
            if _is_executable(path):
                return path
    return None


def discover_browser(
    env: Mapping[str, str] | None = None,
    *,
    which: Callable[[str], str | None] = shutil.which,
    system: str | None = None,
    mac_paths: Sequence[str] = _MAC_APP_PATHS,
) -> str | None:
    """Resolve browser binary: CB_BROWSER_BIN -> Playwright Chromium -> system browser.

    Raises BrowserNotFoundError immediately when CB_BROWSER_BIN is explicitly set to a
    missing or non-executable path rather than silently substituting another binary.
    Returns None when CB_BROWSER_BIN is unset and no browser is installed.
    """
    e = os.environ if env is None else env
    explicit = e.get('CB_BROWSER_BIN', '').strip()
    if explicit:
        if _is_executable(explicit):
            return explicit
        if os.sep not in explicit:
            resolved = which(explicit)
            if resolved and _is_executable(resolved):
                return resolved
        raise BrowserNotFoundError(
            f'CB_BROWSER_BIN is set to {explicit!r}, which does not exist or is not executable.'
        )
    pw = find_playwright_chromium(e, system=system)
    if pw:
        return pw
    return find_system_browser(which=which, system=system, mac_paths=mac_paths)


def default_user_agent(system: str | None = None) -> str:
    """Return a normal desktop user-agent string without a headless marker."""
    sys_name = platform.system() if system is None else system
    if sys_name == 'Darwin':
        return (
            'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) '
            'AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36'
        )
    return (
        'Mozilla/5.0 (X11; Linux x86_64) '
        'AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36'
    )


def build_launch_args(
    profile_dir: str | os.PathLike[str],
    *,
    no_sandbox: bool = False,
    user_agent: str | None = None,
    extra_args: Sequence[str] = (),
    system: str | None = None,
) -> list[str]:
    """Build Chromium CLI flags for a per-terminal live browser profile."""
    args = list(_BASE_LAUNCH_FLAGS)
    args.append(f'--user-data-dir={os.fspath(profile_dir)}')
    args.append(f'--user-agent={user_agent or default_user_agent(system=system)}')
    if no_sandbox:
        args.append('--no-sandbox')
    args.extend(extra_args)
    args.append('about:blank')
    return args


def default_scope_available(
    *,
    which: Callable[[str], str | None] = shutil.which,
    runner: Callable[..., subprocess.CompletedProcess] = subprocess.run,
) -> bool:
    """Return True when systemd-run and a user systemd manager are both available."""
    if not which('systemd-run') or not which('systemctl'):
        return False
    try:
        res = runner(
            ['systemctl', '--user', 'show-environment'],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=3,
            check=False,
        )
        return res.returncode == 0
    except (OSError, subprocess.SubprocessError):
        return False


def wrap_linux_scope(
    cmd: Sequence[str],
    *,
    system: str | None = None,
    which: Callable[[str], str | None] = shutil.which,
    scope_check: Callable[[], bool] | None = None,
) -> tuple[list[str], bool]:
    """On Linux, wrap cmd in `systemd-run --user --scope` when available so OOM stays isolated."""
    sys_name = platform.system() if system is None else system
    if sys_name != 'Linux':
        return list(cmd), False
    if scope_check is not None:
        ok = bool(scope_check())
    else:
        ok = default_scope_available(which=which)
    if not ok:
        return list(cmd), False
    return ['systemd-run', '--user', '--scope', '--quiet', '--', *cmd], True


def is_sandbox_failure(stderr_text: str) -> bool:
    """Return True when stderr output indicates Chromium failed to initialize its sandbox."""
    if not stderr_text:
        return False
    return any(p.search(stderr_text) for p in _SANDBOX_FAIL_PATTERNS)


def parse_devtools_ws_url(text: str) -> str | None:
    """Extract the DevTools WebSocket URL from Chromium stderr text, or None."""
    m = _DEVTOOLS_WS_RE.search(text or '')
    return m.group(1) if m else None


def parse_browser_ws_parts(ws_url: str) -> tuple[str, int, str]:
    """Parse (host, port, browser_uuid) from a DevTools browser WebSocket URL."""
    parsed = urlparse(ws_url)
    host = parsed.hostname or '127.0.0.1'
    port = parsed.port or 0
    m = _BROWSER_UUID_RE.fullmatch(parsed.path or '')
    browser_uuid = m.group(1) if m else ''
    return host, port, browser_uuid


def terminate_process(proc: subprocess.Popen, grace_sec: float = 3.0) -> None:
    """Terminate a spawned browser process cleanly (SIGTERM, then SIGKILL after grace_sec)."""
    if proc.poll() is not None:
        return
    try:
        proc.terminate()
    except OSError:
        return
    deadline = time.monotonic() + grace_sec
    while time.monotonic() < deadline:
        if proc.poll() is not None:
            return
        time.sleep(0.05)
    try:
        if hasattr(os, 'killpg') and proc.pid > 0:
            try:
                os.killpg(proc.pid, signal.SIGKILL)
            except OSError:
                proc.kill()
        else:
            proc.kill()
    except OSError:
        pass
    try:
        proc.wait(timeout=2.0)
    except (OSError, subprocess.SubprocessError):
        pass


def _read_until_ws_url(
    proc: subprocess.Popen,
    timeout_sec: float,
) -> tuple[str | None, str, bool]:
    """Read proc.stderr until DevTools URL appears, process exits, or timeout expires."""
    chunks: list[str] = []
    found: list[str | None] = [None]
    done = threading.Event()

    def _reader() -> None:
        stream = proc.stderr
        if stream is None:
            done.set()
            return
        try:
            for raw in iter(stream.readline, ''):
                if found[0]:
                    # Keep draining stderr until EOF so the OS pipe buffer never fills and deadlocks Chromium.
                    continue
                text = raw.decode('utf-8', errors='replace') if isinstance(raw, bytes) else raw
                chunks.append(text)
                if len(chunks) > 400:
                    del chunks[:200]
                ws = parse_devtools_ws_url(text)
                if ws:
                    found[0] = ws
                    done.set()
        except (OSError, ValueError):
            pass
        finally:
            done.set()

    t = threading.Thread(target=_reader, daemon=True)
    t.start()
    timed_out = not done.wait(timeout=timeout_sec)
    if found[0]:
        return found[0], ''.join(chunks), False
    return None, ''.join(chunks), timed_out


def _spawn_once(
    binary: str,
    profile_dir: str | os.PathLike[str],
    *,
    no_sandbox: bool,
    env: Mapping[str, str] | None,
    system: str | None,
    which: Callable[[str], str | None],
    scope_check: Callable[[], bool] | None,
    popen: Callable[..., subprocess.Popen],
    read_timeout: float,
    kill_fn: Callable[[subprocess.Popen], None],
    extra_args: Sequence[str],
) -> tuple[LaunchedBrowser | None, str, int | None, bool]:
    args = build_launch_args(profile_dir, no_sandbox=no_sandbox, extra_args=extra_args, system=system)
    full_cmd, used_scope = wrap_linux_scope([binary, *args], system=system, which=which, scope_check=scope_check)
    spawn_env = dict(os.environ if env is None else env)
    proc = popen(
        full_cmd,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.PIPE,
        env=spawn_env,
        text=True,
        start_new_session=True,
    )
    ws_url, stderr_text, timed_out = _read_until_ws_url(proc, read_timeout)
    if ws_url:
        host, port, uuid = parse_browser_ws_parts(ws_url)
        return (
            LaunchedBrowser(
                proc=proc,
                binary=binary,
                ws_url=ws_url,
                host=host,
                port=port,
                browser_uuid=uuid,
                used_no_sandbox=no_sandbox,
                used_scope=used_scope,
                command=full_cmd,
                stderr_tail=stderr_text[-1200:],
            ),
            stderr_text,
            None,
            False,
        )
    rc = proc.poll()
    if rc is None:
        kill_fn(proc)
        rc = proc.poll()
    return None, stderr_text, rc, timed_out


def launch_browser(
    profile_dir: str | os.PathLike[str],
    *,
    env: Mapping[str, str] | None = None,
    which: Callable[[str], str | None] = shutil.which,
    popen: Callable[..., subprocess.Popen] = subprocess.Popen,
    scope_check: Callable[[], bool] | None = None,
    system: str | None = None,
    read_timeout: float = 30.0,
    kill_fn: Callable[[subprocess.Popen], None] = terminate_process,
    extra_args: Sequence[str] = (),
    mac_paths: Sequence[str] = _MAC_APP_PATHS,
) -> LaunchedBrowser:
    """Discover and start the browser for profile_dir, retrying once without sandbox on sandbox failure."""
    binary = discover_browser(env, which=which, system=system, mac_paths=mac_paths)
    if not binary:
        raise BrowserNotFoundError(missing_browser_hint())
    os.makedirs(os.fspath(profile_dir), mode=0o700, exist_ok=True)
    launched, stderr_text, rc, timed_out = _spawn_once(
        binary,
        profile_dir,
        no_sandbox=False,
        env=env,
        system=system,
        which=which,
        scope_check=scope_check,
        popen=popen,
        read_timeout=read_timeout,
        kill_fn=kill_fn,
        extra_args=extra_args,
    )
    if launched is not None:
        return launched
    if not timed_out and is_sandbox_failure(stderr_text):
        launched, retry_stderr, retry_rc, retry_timed_out = _spawn_once(
            binary,
            profile_dir,
            no_sandbox=True,
            env=env,
            system=system,
            which=which,
            scope_check=scope_check,
            popen=popen,
            read_timeout=read_timeout,
            kill_fn=kill_fn,
            extra_args=extra_args,
        )
        if launched is not None:
            return launched
        detail = 'timed out' if retry_timed_out else f'exit {retry_rc}'
        excerpt = (retry_stderr or stderr_text).strip()[-600:]
        raise BrowserLaunchError(
            f'browser failed to start even after --no-sandbox retry ({detail}): {excerpt}'
        )
    detail = 'timed out' if timed_out else f'exit {rc}'
    excerpt = stderr_text.strip()[-600:]
    raise BrowserLaunchError(f'browser failed to start ({detail}): {excerpt}')

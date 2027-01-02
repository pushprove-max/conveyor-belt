# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: userspace-networking Tailscale install job (macOS Homebrew formula,
# Linux pkgs.tailscale.com static archive with SHA-256 verification), per-user launchd / systemd --user
# service lifecycle, sign-in polling, cancellation, removal, and loopback peer-process verification.
import fcntl
import hashlib
import hmac
import json
import os
import platform
import re
import shutil
import signal
import subprocess
import sys
import tarfile
import tempfile
import threading
import time
import urllib.error
import urllib.request
from xml.sax.saxutils import escape as _xml_escape

import dashboard_server_base as _base
import dashboard_server_remote_signin as _signin

LAUNCHD_LABEL = 'com.conveyor.tailscale'
SYSTEMD_UNIT = 'conveyor-tailscale.service'
BREW_PATHS = ('/opt/homebrew/bin/brew', '/usr/local/bin/brew')
STABLE_META_URL = 'https://pkgs.tailscale.com/stable/?mode=json'
STABLE_BASE_URL = 'https://pkgs.tailscale.com/stable/'
AUTH_URL_PREFIX = _signin.AUTH_URL_PREFIX
SIGNIN_POLL_SECONDS = 2.0
SOCKET_WAIT_SECONDS = 15.0
DOWNLOAD_TIMEOUT = 120
BREW_TIMEOUT = 300
SERVICE_TIMEOUT = 30
UNIX_SOCKET_MAX_BYTES = 103
_VERSION_RE = re.compile(r'^\d+\.\d+\.\d+$')
_TARBALL_RE = re.compile(r'^tailscale_\d+\.\d+\.\d+_(amd64|arm64)\.tgz$')
_SHA256_RE = re.compile(r'^([0-9a-fA-F]{64})(?:\s+.*)?$')
_ARCH_MAP = {'x86_64': 'amd64', 'amd64': 'amd64', 'arm64': 'arm64', 'aarch64': 'arm64'}

_JOB_LOCK = threading.Lock()
_CLEANUP_LOCK = threading.Lock()
_ACTIVE_THREAD = None
_ACTIVE_PROC = None
_CANCEL_EVENT = threading.Event()
_STOP_EVENT = threading.Event()

validate_auth_url = _signin.validate_auth_url
_scrub_auth_urls = _signin.scrub_auth_urls
_scrub_error_text = _signin.scrub_error_text
_last_error_line = _signin.last_error_line
_extract_auth_url = _signin.extract_auth_url


def _host_os():
    """Return 'Darwin' or 'Linux' (or raw uname/sys.platform), honoring CONVEYOR_HOST_OS for tests."""
    env_os = os.environ.get('CONVEYOR_HOST_OS')
    if env_os:
        return env_os
    return 'Darwin' if sys.platform == 'darwin' else ('Linux' if sys.platform.startswith('linux') else sys.platform)


def _data_dir():
    return os.path.dirname(_base.AUTH)


def ts_root():
    return os.path.join(_data_dir(), 'tailscale')


def ts_bin_dir():
    return os.path.join(ts_root(), 'bin')


def ts_state_dir():
    return os.path.join(ts_root(), 'state')


def ts_socket_path():
    return os.path.join(ts_root(), 'tailscaled.sock')


def ts_log_path():
    return os.path.join(ts_root(), 'tailscaled.log')


def ts_job_path():
    return os.path.join(_data_dir(), 'tailscale-install.json')


def launchd_plist_path():
    return os.path.join(os.path.expanduser('~'), 'Library', 'LaunchAgents', f'{LAUNCHD_LABEL}.plist')


def systemd_unit_path():
    xdg = os.environ.get('XDG_CONFIG_HOME') or os.path.join(os.path.expanduser('~'), '.config')
    return os.path.join(xdg, 'systemd', 'user', SYSTEMD_UNIT)


def service_file_path():
    return launchd_plist_path() if _host_os() == 'Darwin' else systemd_unit_path()


def _norm_abs(path):
    return os.path.realpath(path) if isinstance(path, str) and path else ''


def _path_in_dir(path, folder):
    try:
        return os.path.commonpath([_norm_abs(path), _norm_abs(folder)]) == _norm_abs(folder)
    except ValueError:
        return False


def _read_job_unlocked():
    path = ts_job_path()
    try:
        with open(path, encoding='utf-8') as f:
            data = json.load(f)
    except (OSError, ValueError):
        return {}
    return data if isinstance(data, dict) else {}


def read_job():
    with _JOB_LOCK:
        return dict(_read_job_unlocked())


def _write_job_unlocked(data):
    path = ts_job_path()
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = f'{path}.{os.getpid()}.{threading.get_ident()}.tmp'
    with os.fdopen(os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), 'w', encoding='utf-8') as f:
        json.dump(data, f, separators=(',', ':'))
    os.replace(tmp, path)


def _update_job(**fields):
    with _JOB_LOCK:
        cur = _read_job_unlocked()
        if 'authUrl' in fields:
            fields['authUrl'] = validate_auth_url(fields['authUrl'])
        if 'error' in fields and fields['error'] is not None:
            fields['error'] = _scrub_error_text(str(fields['error']))
        cur.update(fields)
        cur['updatedAt'] = time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime())
        _write_job_unlocked(cur)
        return dict(cur)


def _delete_job_file():
    with _JOB_LOCK:
        try:
            os.remove(ts_job_path())
        except OSError:
            pass


def find_brew():
    """Return the first executable Homebrew CLI path in PATH or known install locations, else None."""
    found = shutil.which('brew')
    if found:
        return found
    for path in BREW_PATHS:
        if os.path.isfile(path) and os.access(path, os.X_OK):
            return path
    return None


def _is_exec(path):
    return isinstance(path, str) and bool(path) and os.path.isfile(path) and os.access(path, os.X_OK)


def _managed_bin_pair(job=None):
    """Return (tailscale_path, tailscaled_path) for a Conveyor-managed install, or (None, None)."""
    j = read_job() if job is None else job
    ts = j.get('binPath')
    tsd = j.get('tailscaledPath')
    if _is_exec(ts) and _is_exec(tsd):
        return ts, tsd
    bdir = ts_bin_dir()
    cand_ts = os.path.join(bdir, 'tailscale')
    cand_tsd = os.path.join(bdir, 'tailscaled')
    if _is_exec(cand_ts) and _is_exec(cand_tsd):
        return cand_ts, cand_tsd
    return None, None


def is_managed(job=None):
    """True when Conveyor owns the Tailscale install/service/state on this machine."""
    j = read_job() if job is None else job
    if j.get('managed') is True:
        return True
    return os.path.exists(service_file_path()) or os.path.isdir(ts_state_dir()) or os.path.exists(ts_socket_path())


def find_system_tailscale(fallback_paths, job=None):
    """Find a Tailscale binary not managed by Conveyor, else None."""
    j = read_job() if job is None else job
    if is_managed(j):
        return None
    bdir = ts_bin_dir()
    cands = []
    found = shutil.which('tailscale')
    if found:
        cands.append(found)
    cands.extend(fallback_paths)
    for path in cands:
        if _is_exec(path) and not _path_in_dir(path, bdir):
            return path
    return None


def tailscale_target(fallback_paths):
    """Single source of truth for invoking tailscale: returns (ts_path, base_args, managed_bool).
    Managed installs always target Conveyor's own socket."""
    j = read_job()
    if is_managed(j):
        ts, _ = _managed_bin_pair(j)
        if not ts:
            found = shutil.which('tailscale')
            ts = found if _is_exec(found) else next((p for p in fallback_paths if _is_exec(p)), None)
        if not ts:
            return None, [], True
        return ts, [f'--socket={ts_socket_path()}'], True
    sys_ts = find_system_tailscale(fallback_paths, j)
    return sys_ts, [], False


def install_supported(fallback_paths):
    """Whether one-click install from Remote access is available on this machine."""
    if is_managed() or find_system_tailscale(fallback_paths) is not None:
        return False
    os_name = _host_os()
    if os_name == 'Darwin':
        return find_brew() is not None
    if os_name == 'Linux':
        return platform.machine().lower() in _ARCH_MAP
    return False


def is_managed_running():
    """True while Conveyor's own managed tailscaled may be running and handling loopback connections."""
    j = read_job()
    if os.path.exists(ts_socket_path()) or os.path.isdir(ts_state_dir()) or os.path.exists(service_file_path()):
        return True
    return bool(j.get('managed') and j.get('status') not in ('idle', 'cancelled', 'removed') and (j.get('step') or 0) >= 2)


def _managed_tailscaled_path():
    _, tsd = _managed_bin_pair()
    return _norm_abs(tsd) if tsd else ''


def identify_loopback_peer(peer_ip, peer_port, server_ip, server_port):
    """Delegate loopback peer verification to dashboard_server_remote_peer."""
    import dashboard_server_remote_peer as _peer
    return _peer.identify_loopback_peer(peer_ip, peer_port, server_ip, server_port)


# --- Subprocess helper with cancellation ---

def _run_cancellable(argv, timeout, env=None):
    """Run argv with start_new_session so Cancel can terminate the whole group.
    Returns (returncode, stdout, stderr) or raises RuntimeError('cancelled')."""
    global _ACTIVE_PROC
    if _CANCEL_EVENT.is_set():
        raise RuntimeError('cancelled')
    if _STOP_EVENT.is_set():
        raise RuntimeError('stopped')
    proc = subprocess.Popen(
        argv, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
        start_new_session=True, env=env,
    )
    with _JOB_LOCK:
        _ACTIVE_PROC = proc
        if _CANCEL_EVENT.is_set():
            _ACTIVE_PROC = None
            _terminate_proc(proc)
            raise RuntimeError('cancelled')
        if _STOP_EVENT.is_set():
            _ACTIVE_PROC = None
            _terminate_proc(proc)
            raise RuntimeError('stopped')
    deadline = time.monotonic() + timeout
    try:
        while True:
            if _CANCEL_EVENT.is_set():
                _terminate_proc(proc)
                raise RuntimeError('cancelled')
            if _STOP_EVENT.is_set():
                _terminate_proc(proc)
                raise RuntimeError('stopped')
            left = deadline - time.monotonic()
            if left <= 0:
                _terminate_proc(proc)
                raise subprocess.TimeoutExpired(argv, timeout)
            try:
                out, err = proc.communicate(timeout=min(0.25, left))
                return proc.returncode, out or '', err or ''
            except subprocess.TimeoutExpired:
                continue
    finally:
        with _JOB_LOCK:
            if _ACTIVE_PROC is proc:
                _ACTIVE_PROC = None


def _terminate_proc(proc, grace=3.0):
    if proc is None or proc.poll() is not None:
        return
    try:
        os.killpg(proc.pid, signal.SIGTERM)
    except OSError:
        try:
            proc.terminate()
        except OSError:
            pass
    try:
        proc.wait(timeout=grace)
    except subprocess.TimeoutExpired:
        try:
            os.killpg(proc.pid, signal.SIGKILL)
        except OSError:
            try:
                proc.kill()
            except OSError:
                pass
        try:
            proc.wait(timeout=2)
        except subprocess.TimeoutExpired:
            pass


def stop_active_proc():
    """End any active install/sign-in subprocess on Board shutdown without cancelling the managed install."""
    _STOP_EVENT.set()
    with _JOB_LOCK:
        proc = _ACTIVE_PROC
        t = _ACTIVE_THREAD
    _terminate_proc(proc, grace=0.5)
    if t is not None and t is not threading.current_thread():
        t.join(timeout=1.0)


# --- Step 1: Install (macOS Homebrew formula / Linux static archive) ---

def _resolve_brew_tailscale(brew_path):
    """Locate tailscale and tailscaled binaries installed by Homebrew formula."""
    prefix = ''
    try:
        rc, out, _ = _run_cancellable([brew_path, '--prefix', 'tailscale'], 15)
        if rc == 0:
            prefix = out.strip()
    except (OSError, subprocess.SubprocessError):
        prefix = ''
    brew_dir = os.path.dirname(brew_path)
    roots = [r for r in (os.path.join(prefix, 'bin') if prefix else '', brew_dir, '/opt/homebrew/bin', '/usr/local/bin') if r]
    ts = next((os.path.join(r, 'tailscale') for r in roots if _is_exec(os.path.join(r, 'tailscale'))), None)
    tsd = next((os.path.join(r, 'tailscaled') for r in roots if _is_exec(os.path.join(r, 'tailscaled'))), None)
    return ts, tsd


def _install_macos_brew():
    brew = find_brew()
    if not brew:
        raise RuntimeError('Homebrew is not installed on this Mac.')
    _update_job(step=1, status='running', detail='Installing Tailscale with Homebrew', error=None, failedStep=None)
    rc, out, err = _run_cancellable([brew, 'install', '--formula', 'tailscale'], BREW_TIMEOUT)
    if rc != 0:
        raise RuntimeError(_last_error_line(err or out, f'brew install exited {rc}'))
    ts, tsd = _resolve_brew_tailscale(brew)
    if not ts or not tsd:
        raise RuntimeError('Homebrew finished, but tailscale or tailscaled was not found.')
    return {'binPath': ts, 'tailscaledPath': tsd, 'installedByConveyor': True, 'method': 'brew'}


def _fetch_bytes(url, timeout=DOWNLOAD_TIMEOUT):
    req = urllib.request.Request(url, headers={'User-Agent': 'Conveyor-Board'})
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return resp.read()


def _verify_sha256(archive_bytes, expected_text):
    m = _SHA256_RE.match((expected_text or '').strip())
    if not m:
        raise RuntimeError('Published SHA-256 checksum has an unexpected format.')
    want = m.group(1).lower()
    got = hashlib.sha256(archive_bytes).hexdigest().lower()
    if not hmac.compare_digest(got, want):
        raise RuntimeError(f'SHA-256 mismatch for Tailscale archive (expected {want[:12]}..., got {got[:12]}...).')


def _extract_static_binaries(archive_path, dest_dir):
    os.makedirs(dest_dir, mode=0o755, exist_ok=True)
    extracted = {}
    with tarfile.open(archive_path, 'r:gz') as tf:
        for member in tf.getmembers():
            if not member.isfile():
                continue
            parts = member.name.split('/')
            if any(p in ('', '..', '.') for p in parts[:-1]) or member.name.startswith('/'):
                continue
            name = parts[-1]
            if name not in ('tailscale', 'tailscaled'):
                continue
            src = tf.extractfile(member)
            if src is None:
                continue
            target = os.path.join(dest_dir, name)
            tmp = f'{target}.{os.getpid()}.tmp'
            try:
                with os.fdopen(os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o755), 'wb') as out:
                    shutil.copyfileobj(src, out)
                os.replace(tmp, target)
            except BaseException:
                try:
                    os.remove(tmp)
                except OSError:
                    pass
                raise
            extracted[name] = target
    if 'tailscale' not in extracted or 'tailscaled' not in extracted:
        for p in extracted.values():
            try:
                os.remove(p)
            except OSError:
                pass
        raise RuntimeError('Tailscale archive did not contain tailscale and tailscaled binaries.')
    return extracted['tailscale'], extracted['tailscaled']


def _install_linux_static():
    arch = _ARCH_MAP.get(platform.machine().lower())
    if not arch:
        raise RuntimeError(f'Unsupported Linux architecture: {platform.machine()}.')
    _update_job(step=1, status='running', detail='Checking latest Tailscale version', error=None, failedStep=None)
    meta_raw = _fetch_bytes(STABLE_META_URL, timeout=30)
    meta = json.loads(meta_raw.decode('utf-8'))
    version = meta.get('Version') if isinstance(meta, dict) else None
    tarballs = meta.get('Tarballs') if isinstance(meta, dict) else None
    tarball = tarballs.get(arch) if isinstance(tarballs, dict) else None
    if not (isinstance(version, str) and _VERSION_RE.fullmatch(version)):
        raise RuntimeError('Could not read a valid Tailscale stable version.')
    if not (isinstance(tarball, str) and _TARBALL_RE.fullmatch(tarball)):
        raise RuntimeError(f'No valid static archive found for Linux {arch}.')
    if _CANCEL_EVENT.is_set():
        raise RuntimeError('cancelled')
    _update_job(version=version, detail=f'Downloading Tailscale {version}')
    archive_bytes = _fetch_bytes(STABLE_BASE_URL + tarball)
    if _CANCEL_EVENT.is_set():
        raise RuntimeError('cancelled')
    sha_text = _fetch_bytes(STABLE_BASE_URL + tarball + '.sha256', timeout=30).decode('utf-8', errors='replace')
    _verify_sha256(archive_bytes, sha_text)
    fd, tmp_tgz = tempfile.mkstemp(prefix='conveyor-ts-', suffix='.tgz')
    try:
        with os.fdopen(fd, 'wb') as f:
            f.write(archive_bytes)
        if _CANCEL_EVENT.is_set():
            raise RuntimeError('cancelled')
        ts, tsd = _extract_static_binaries(tmp_tgz, ts_bin_dir())
    finally:
        try:
            os.remove(tmp_tgz)
        except OSError:
            pass
    return {'binPath': ts, 'tailscaledPath': tsd, 'installedByConveyor': True, 'method': 'static', 'version': version}


def _step_install():
    return _install_macos_brew() if _host_os() == 'Darwin' else _install_linux_static()


# --- Step 2: User service (launchd / systemd --user) ---

def _sd_quote(value):
    return value.replace('%', '%%').replace('\\', '\\\\').replace('"', '\\"').replace('$', '$$')


def render_launchd_plist(tailscaled_path, sock_path, state_dir, log_path):
    args = [tailscaled_path, '--tun=userspace-networking', f'--socket={sock_path}', f'--statedir={state_dir}']
    items = ''.join(f'    <string>{_xml_escape(a)}</string>\n' for a in args)
    return (
        '<?xml version="1.0" encoding="UTF-8"?>\n'
        '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n'
        '<plist version="1.0"><dict>\n'
        f'  <key>Label</key><string>{_xml_escape(LAUNCHD_LABEL)}</string>\n'
        '  <key>ProgramArguments</key><array>\n'
        f'{items}'
        '  </array>\n'
        '  <key>RunAtLoad</key><true/>\n'
        '  <key>KeepAlive</key><true/>\n'
        f'  <key>StandardOutPath</key><string>{_xml_escape(log_path)}</string>\n'
        f'  <key>StandardErrorPath</key><string>{_xml_escape(log_path)}</string>\n'
        '</dict></plist>\n'
    )


def render_systemd_unit(tailscaled_path, sock_path, state_dir):
    return (
        '[Unit]\n'
        'Description=Conveyor Tailscale (userspace networking)\n'
        'After=network-online.target\n\n'
        '[Service]\n'
        f'ExecStart="{_sd_quote(tailscaled_path)}" --tun=userspace-networking '
        f'"--socket={_sd_quote(sock_path)}" "--statedir={_sd_quote(state_dir)}"\n'
        'Restart=always\n'
        'RestartSec=2\n\n'
        '[Install]\n'
        'WantedBy=default.target\n'
    )


def _write_private_file(path, text, mode=0o644):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = f'{path}.{os.getpid()}.tmp'
    with os.fdopen(os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, mode), 'w', encoding='utf-8') as f:
        f.write(text)
    os.replace(tmp, path)


def _step_start_service(ts_path, tailscaled_path):
    _update_job(step=2, status='running', detail='Starting Tailscale service', error=None, failedStep=None, managed=True)
    root = ts_root()
    state_dir = ts_state_dir()
    sock = ts_socket_path()
    if len(sock.encode('utf-8')) > UNIX_SOCKET_MAX_BYTES:
        raise RuntimeError(f'Tailscale socket path exceeds {UNIX_SOCKET_MAX_BYTES} bytes.')
    os.makedirs(root, mode=0o700, exist_ok=True)
    os.makedirs(state_dir, mode=0o700, exist_ok=True)
    os.chmod(state_dir, 0o700)
    if _host_os() == 'Darwin':
        plist = launchd_plist_path()
        _write_private_file(plist, render_launchd_plist(tailscaled_path, sock, state_dir, ts_log_path()))
        target = f'gui/{os.getuid()}'
        _run_cancellable(['launchctl', 'bootout', f'{target}/{LAUNCHD_LABEL}'], SERVICE_TIMEOUT)
        rc, out, err = _run_cancellable(['launchctl', 'bootstrap', target, plist], SERVICE_TIMEOUT)
        if rc != 0:
            raise RuntimeError(_last_error_line(err or out, f'launchctl bootstrap exited {rc}'))
    else:
        unit = systemd_unit_path()
        _write_private_file(unit, render_systemd_unit(tailscaled_path, sock, state_dir))
        rc, out, err = _run_cancellable(['systemctl', '--user', 'daemon-reload'], SERVICE_TIMEOUT)
        if rc != 0:
            raise RuntimeError(_last_error_line(err or out, f'systemctl daemon-reload exited {rc}'))
        rc, out, err = _run_cancellable(['systemctl', '--user', 'enable', '--now', SYSTEMD_UNIT], SERVICE_TIMEOUT)
        if rc != 0:
            raise RuntimeError(_last_error_line(err or out, f'systemctl enable exited {rc}'))
    deadline = time.monotonic() + SOCKET_WAIT_SECONDS
    while time.monotonic() < deadline:
        if _CANCEL_EVENT.is_set():
            raise RuntimeError('cancelled')
        if os.path.exists(sock):
            rc, _, _ = _run_cancellable([ts_path, f'--socket={sock}', 'status', '--json'], 5)
            if rc == 0:
                return
        if _CANCEL_EVENT.wait(0.25):
            raise RuntimeError('cancelled')
    raise RuntimeError('Tailscale service started, but its socket did not respond in time.')


def _stop_and_remove_service():
    """Stop and delete Conveyor's managed launchd plist or systemd --user unit."""
    if _host_os() == 'Darwin':
        plist = launchd_plist_path()
        try:
            subprocess.run(['launchctl', 'bootout', f'gui/{os.getuid()}/{LAUNCHD_LABEL}'],
                           capture_output=True, text=True, timeout=SERVICE_TIMEOUT, check=False)
        except (OSError, subprocess.SubprocessError):
            pass
        try:
            os.remove(plist)
        except OSError:
            pass
    else:
        unit = systemd_unit_path()
        try:
            subprocess.run(['systemctl', '--user', 'disable', '--now', SYSTEMD_UNIT],
                           capture_output=True, text=True, timeout=SERVICE_TIMEOUT, check=False)
        except (OSError, subprocess.SubprocessError):
            pass
        try:
            os.remove(unit)
        except OSError:
            pass
        try:
            subprocess.run(['systemctl', '--user', 'daemon-reload'],
                           capture_output=True, text=True, timeout=SERVICE_TIMEOUT, check=False)
        except (OSError, subprocess.SubprocessError):
            pass


def _remove_state_dir():
    try:
        os.remove(ts_socket_path())
    except OSError:
        pass
    shutil.rmtree(ts_state_dir(), ignore_errors=True)


def _uninstall_brew_formula(job):
    """Uninstall the Homebrew tailscale formula if Conveyor installed it. Returns (ok, error_or_None)."""
    if _host_os() != 'Darwin' or not job.get('installedByConveyor') or job.get('method') != 'brew':
        return True, None
    brew = find_brew()
    if not brew:
        return False, 'Homebrew was not found to uninstall tailscale.'
    try:
        proc_b = subprocess.run([brew, 'uninstall', '--formula', 'tailscale'],
                                capture_output=True, text=True, timeout=BREW_TIMEOUT, check=False)
        if proc_b.returncode != 0:
            return False, _last_error_line(proc_b.stderr or proc_b.stdout, 'brew uninstall failed')
    except subprocess.TimeoutExpired:
        return False, f'brew uninstall timed out after {BREW_TIMEOUT}s'
    except (OSError, subprocess.SubprocessError) as e:
        return False, _last_error_line(getattr(e, 'strerror', None) or str(e), 'brew uninstall failed')
    return True, None


def _finish_cancel():
    """Stop service, remove state dir, and uninstall brew formula if Conveyor installed it.
    Keeps managed=True when brew uninstall fails so the install is never misclassified as system Tailscale."""
    with _CLEANUP_LOCK:
        j = read_job()
        if (j.get('status') == 'cancelled' and not j.get('installedByConveyor') and not j.get('managed')
                and not os.path.exists(service_file_path()) and not os.path.isdir(ts_state_dir())
                and not os.path.exists(ts_socket_path())):
            return {'ok': True, 'error': None}
        _stop_and_remove_service()
        _remove_state_dir()
        ok, err = _uninstall_brew_formula(j)
        if not ok:
            step = j.get('step') if isinstance(j.get('step'), int) and 1 <= j['step'] <= 4 else 1
            # Service and state dir are already deleted, so retry must restart at step 2 (or 1).
            resume_step = min(step, 2)
            _update_job(status='failed', step=resume_step, failedStep=resume_step, error=err, authUrl=None, managed=True)
            return {'ok': False, 'error': err}
        if j.get('installedByConveyor') and j.get('method') == 'static':
            shutil.rmtree(ts_bin_dir(), ignore_errors=True)
        _update_job(
            status='cancelled', step=0, authUrl=None, authUrlSeen=None, authUrlSeenAt=None, authUrlReplaced=False,
            error=None, failedStep=None, detail=None, portConflict=None, reason=None, managed=False,
            installedByConveyor=False, binPath=None, tailscaledPath=None, method=None,
        )
        return {'ok': True, 'error': None}


# --- Step 3: Sign in ---

def _step_signin(ts_path):
    return _signin.run_signin_step(sys.modules[__name__], ts_path)


# --- Step 4: Enable Serve ---

def _step_enable_serve(ts_path, board_port, actor):
    import dashboard_server_auth as _auth
    import dashboard_server_remote as _remote
    _update_job(step=4, status='running', detail='Turning on remote access', error=None, failedStep=None, authUrl=None)
    base_args = [f'--socket={ts_socket_path()}']
    st_data, st_err = _remote._run_ts_json(ts_path, [*base_args, 'status', '--json'])
    if st_err:
        raise RuntimeError(_scrub_error_text(st_err))
    ts_info = _remote._parse_ts_status(st_data)
    if not ts_info['running']:
        raise RuntimeError(f'Tailscale is not signed in (state: {ts_info["backendState"] or "unknown"}).')
    if not ts_info['fqdn'] or not ts_info['magicDns'] or not ts_info['certReady']:
        _update_job(step=4, status='needs-action', reason='https-off', detail='Enable HTTPS certificates in Tailscale.')
        return
    serve_data, serve_err = _remote._run_ts_json(ts_path, [*base_args, 'serve', 'status', '--json'], allow_empty=True)
    if serve_err:
        raise RuntimeError(_scrub_error_text(serve_err))
    serve_info = _remote._parse_serve_status(serve_data, board_port, expected_host=ts_info['fqdn'])
    if serve_info['tcpForwardAlert']:
        raise RuntimeError(serve_info['alerts'][0])
    port, conflict = _remote._select_serve_port(serve_info, False)
    if conflict is not None:
        _update_job(step=4, status='needs-action', reason='port-busy', portConflict=conflict.get('portConflict', 443),
                    error=conflict.get('error'))
        return
    target = _remote._board_backend_url(board_port)
    rc, out, err = _run_cancellable([ts_path, *base_args, 'serve', '--bg', '--yes', f'--https={port}', target], 30)
    if rc != 0:
        raise RuntimeError(_last_error_line(err or out, f'tailscale serve exited {rc}'))
    fqdn = ts_info['fqdn']
    origin = _remote._origin_for(fqdn, port)
    import dashboard_server_remote_probe as _probe
    def _mark_cert_wait():
        _update_job(step=4, status='running', detail=_probe.CERT_WAIT_DETAIL, error=None, failedStep=None, authUrl=None)
    kind, result = _probe.probe_with_wait(
        _remote._probe_isolation, fqdn, port, board_port,
        ts_path=ts_path, base_args=base_args, target_ip=ts_info.get('tailscaleIp'),
        timeout=_remote.PROBE_TIMEOUT, on_wait=_mark_cert_wait,
        cancel_event=_CANCEL_EVENT, stop_event=_STOP_EVENT,
    )
    if kind == 'cancelled':
        raise RuntimeError('cancelled')
    if kind == 'stopped':
        return
    if kind == 'error':
        off_err = _remote._turn_serve_off(ts_path, port, base_args=base_args)
        msg = result if off_err is None else f'{result} {_probe.SERVE_OFF_FAILED_NOTE}'
        raise RuntimeError(msg)
    if result == 200:
        _remote._turn_serve_off(ts_path, port, base_args=base_args)
        _auth.audit(actor or '-', 'remote-isolation-failed', '-', origin=origin, port=port)
        raise RuntimeError('Proxy isolation check failed: forged Host request returned 200; Serve was turned off.')
    if result != 401:
        raise RuntimeError(f'Proxy isolation check returned HTTP {result} (expected 401).')

    def _save(st):
        st['remote'] = {'origin': origin, 'port': port}
    _auth.change_store(_save)
    _auth.audit(actor or '-', 'remote-enable', '-', origin=origin, port=port)
    _update_job(step=4, status='connected', reason=None, error=None, failedStep=None, portConflict=None,
                origin=origin, port=port, authUrl=None, managed=True)


# --- Worker orchestration ---

def _run_job(start_step, board_port, actor, fallback_paths):
    cur_step = start_step
    try:
        j = read_job()
        ts_path, tsd_path = _managed_bin_pair(j)
        if cur_step <= 1 or not ts_path or not tsd_path:
            cur_step = 1
            info = _step_install()
            ts_path, tsd_path = info['binPath'], info['tailscaledPath']
            _update_job(managed=True, **info)
        if _CANCEL_EVENT.is_set():
            raise RuntimeError('cancelled')
        if _STOP_EVENT.is_set():
            return
        if cur_step <= 2:
            cur_step = 2
            _step_start_service(ts_path, tsd_path)
        if _CANCEL_EVENT.is_set():
            raise RuntimeError('cancelled')
        if _STOP_EVENT.is_set():
            return
        if cur_step <= 3:
            cur_step = 3
            _step_signin(ts_path)
        if _CANCEL_EVENT.is_set():
            raise RuntimeError('cancelled')
        if _STOP_EVENT.is_set():
            return
        cur_step = 4
        _step_enable_serve(ts_path, board_port, actor)
    except RuntimeError as e:
        if str(e) == 'cancelled' or _CANCEL_EVENT.is_set():
            _finish_cancel()
            return
        if str(e) == 'stopped' or _STOP_EVENT.is_set():
            return
        _update_job(status='failed', step=cur_step, failedStep=cur_step, error=_last_error_line(str(e)), authUrl=None)
    except subprocess.TimeoutExpired:
        if _CANCEL_EVENT.is_set():
            _finish_cancel()
            return
        if _STOP_EVENT.is_set():
            return
        msg = _signin.STEP_TIMEOUT_MESSAGES.get(cur_step, 'This step took too long.')
        _update_job(status='failed', step=cur_step, failedStep=cur_step, error=msg, authUrl=None)
    except subprocess.CalledProcessError as e:
        if _CANCEL_EVENT.is_set():
            _finish_cancel()
            return
        if _STOP_EVENT.is_set():
            return
        msg = f'Command failed (exit code {e.returncode}).'
        _update_job(status='failed', step=cur_step, failedStep=cur_step, error=msg, authUrl=None)
    except (OSError, ValueError, urllib.error.URLError, tarfile.TarError, subprocess.SubprocessError) as e:
        if _CANCEL_EVENT.is_set():
            _finish_cancel()
            return
        if _STOP_EVENT.is_set():
            return
        _update_job(status='failed', step=cur_step, failedStep=cur_step,
                    error=_last_error_line(getattr(e, 'strerror', None) or str(e)), authUrl=None)
    finally:
        global _ACTIVE_THREAD
        with _JOB_LOCK:
            _ACTIVE_THREAD = None


def _job_public_dict(j, alive):
    return {
        'status': j.get('status'),
        'step': int(j.get('step') or 0),
        'failedStep': j.get('failedStep'),
        'detail': j.get('detail'),
        'version': j.get('version'),
        'error': _scrub_error_text(j['error']) if j.get('error') else None,
        'authUrl': validate_auth_url(j.get('authUrl')),
        'authUrlReplaced': bool(j.get('authUrlReplaced')),
        'reason': j.get('reason'),
        'portConflict': j.get('portConflict'),
        'method': j.get('method'),
        'managed': bool(j.get('managed')),
        'active': alive,
    }


def job_public_state():
    """Return non-secret job snapshot for GET /api/remote, reconciling stale active states after restart."""
    with _JOB_LOCK:
        j = _read_job_unlocked()
        if not j:
            return None
        alive = _ACTIVE_THREAD is not None and _ACTIVE_THREAD.is_alive()
        snap_status = j.get('status')
        if alive or snap_status not in ('running', 'waiting-signin'):
            return _job_public_dict(j, alive)
        snap_step = int(j.get('step') or 1)
        ts_path, _ = _managed_bin_pair(j)
        sock = ts_socket_path()
    # Outside _JOB_LOCK: probe tailscaled if waiting-signin survived a Board restart.
    if snap_status == 'waiting-signin':
        signed_in = False
        if ts_path and os.path.exists(sock):
            import dashboard_server_remote as _remote
            st_data, st_err = _remote._run_ts_json(ts_path, [f'--socket={sock}', 'status', '--json'], timeout=5)
            signed_in = st_err is None and _remote._parse_ts_status(st_data)['running']
        if signed_in:
            next_step, msg = 4, 'Board restarted after sign-in. Click Try again to finish turning on remote access.'
        else:
            next_step, msg = 3, 'Board restarted while waiting for sign-in. Click Try again to continue.'
    else:
        next_step = max(1, min(4, snap_step))
        msg = 'Board restarted before setup finished. Click Try again to continue.'
    with _JOB_LOCK:
        alive = _ACTIVE_THREAD is not None and _ACTIVE_THREAD.is_alive()
        cur = _read_job_unlocked()
        if not alive and cur.get('status') == snap_status:
            cur.update({'status': 'failed', 'step': next_step, 'failedStep': next_step, 'error': msg, 'authUrl': None, 'authUrlReplaced': False})
            _write_job_unlocked(cur)
        return _job_public_dict(cur, alive)


def start_install(board_port, actor, fallback_paths, retry=False):
    """Start or join the managed install job. Never starts a second install beside a system Tailscale."""
    global _ACTIVE_THREAD
    if find_system_tailscale(fallback_paths) is not None and not is_managed():
        return 409, {'ok': False, 'error': 'Tailscale is already installed on this computer.'}
    if not is_managed() and not install_supported(fallback_paths):
        return 409, {'ok': False, 'error': 'Automatic Tailscale install is not available on this computer.'}
    with _JOB_LOCK:
        if _ACTIVE_THREAD is not None and _ACTIVE_THREAD.is_alive():
            return 202, {'ok': True, 'joined': True, 'install': job_public_state_unlocked()}
        cur = _read_job_unlocked()
        start_step = 1
        if retry and isinstance(cur.get('failedStep'), int) and 1 <= cur['failedStep'] <= 4:
            start_step = cur['failedStep']
        _CANCEL_EVENT.clear()
        _STOP_EVENT.clear()
        cur.update({
            'status': 'running',
            'step': start_step,
            'failedStep': None,
            'error': None,
            'reason': None,
            'portConflict': None,
            'detail': 'Installing Tailscale' if start_step == 1 else f'Resuming step {start_step}',
            'authUrl': None,
            'authUrlReplaced': False,
            'managed': True if start_step >= 2 else bool(cur.get('managed')),
        })
        if start_step < 3:
            cur['authUrlSeen'] = None
            cur['authUrlSeenAt'] = None
        _write_job_unlocked(cur)
        t = threading.Thread(
            target=_run_job, args=(start_step, board_port, actor, fallback_paths),
            name='conveyor-tailscale-install', daemon=True,
        )
        _ACTIVE_THREAD = t
        t.start()
        return 202, {'ok': True, 'joined': False, 'install': job_public_state_unlocked()}


def job_public_state_unlocked():
    j = _read_job_unlocked()
    alive = _ACTIVE_THREAD is not None and _ACTIVE_THREAD.is_alive()
    return _job_public_dict(j, alive)


def cancel_install():
    """Cancel the active job and leave no managed service, state dir, or Conveyor-installed binary."""
    _CANCEL_EVENT.set()
    with _JOB_LOCK:
        proc = _ACTIVE_PROC
        t = _ACTIVE_THREAD
    _terminate_proc(proc)
    if t is not None and t is not threading.current_thread():
        t.join(timeout=5)
    res = _finish_cancel()
    return {
        'ok': res['ok'],
        'cancelled': res['ok'],
        'install': job_public_state(),
        **({'error': res['error']} if res.get('error') else {}),
    }


def _clear_remote_record(auth_path):
    try:
        with os.fdopen(os.open(auth_path + '.lock', os.O_CREAT | os.O_RDWR, 0o600)) as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            cur = _base.load_auth_store(auth_path)
            if 'remote' in cur:
                cur.pop('remote', None)
                tmp = f'{auth_path}.{os.getpid()}.tmp'
                with os.fdopen(os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), 'w', encoding='utf-8') as f:
                    json.dump(cur, f)
                os.replace(tmp, auth_path)
    except FileNotFoundError:
        return None
    except (OSError, ValueError) as e:
        return f'could not clear remote config: {getattr(e, "strerror", None) or _scrub_error_text(str(e))}'
    return None


def remove_managed(board_port, fallback_paths, actor=None):
    """Sign out, stop service, remove state folder and binary/formula ONLY if Conveyor installed Tailscale."""
    import dashboard_server_remote as _remote
    j = read_job()
    if not is_managed(j):
        return {'ok': True, 'removed': False, 'reason': 'not-managed'}
    _CANCEL_EVENT.set()
    with _JOB_LOCK:
        proc = _ACTIVE_PROC
        t = _ACTIVE_THREAD
    _terminate_proc(proc)
    if t is not None and t is not threading.current_thread():
        t.join(timeout=5)
    sock = ts_socket_path()
    ts_path, _ = _managed_bin_pair(j)
    if not ts_path:
        cand = shutil.which('tailscale')
        ts_path = cand if _is_exec(cand) else next((p for p in fallback_paths if _is_exec(p)), None)
    errors = []
    if ts_path and os.path.exists(sock):
        base_args = [f'--socket={sock}']
        serve_data, serve_err = _remote._run_ts_json(ts_path, [*base_args, 'serve', 'status', '--json'], allow_empty=True)
        if serve_err is None:
            saved = None
            read_ok = True
            try:
                saved = _remote._validate_remote_record(_base.load_auth_store(_base.AUTH).get('remote'))
            except FileNotFoundError:
                pass
            except (OSError, ValueError) as e:
                read_ok = False
                errors.append(f'could not read remote config: {getattr(e, "strerror", None) or _scrub_error_text(str(e))}')
            if read_ok:
                exp_host = _remote._origin_host(saved['origin']) if saved else None
                _, off_err = _remote._turn_off_owned_ports(ts_path, serve_data, board_port, exp_host, base_args=base_args)
                if off_err:
                    errors.append(off_err)
        try:
            proc_out = subprocess.run([ts_path, *base_args, 'logout'], capture_output=True, text=True, timeout=15, check=False)
            if proc_out.returncode != 0:
                errors.append(_last_error_line(proc_out.stderr or proc_out.stdout, 'logout failed'))
        except subprocess.TimeoutExpired:
            errors.append('tailscale logout timed out after 15s')
        except (OSError, subprocess.SubprocessError) as e:
            errors.append(_last_error_line(getattr(e, 'strerror', None) or str(e), 'logout failed'))
    _stop_and_remove_service()
    _remove_state_dir()
    shutil.rmtree(ts_root(), ignore_errors=True)
    ok, brew_err = _uninstall_brew_formula(j)
    if not ok:
        errors.append(brew_err)
    clear_err = _clear_remote_record(_base.AUTH)
    if clear_err:
        errors.append(clear_err)
    _delete_job_file()
    if actor:
        import dashboard_server_auth as _auth
        _auth.audit(actor, 'remote-remove', '-', **({'errors': errors} if errors else {}))
    return {'ok': True, 'removed': True, **({'warnings': errors} if errors else {})}

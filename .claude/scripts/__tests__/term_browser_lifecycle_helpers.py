# SPDX-License-Identifier: Apache-2.0
"""Mocked fixture helpers for dashboard_server_term_browser and dashboard_term_service lifecycle tests."""
from __future__ import annotations

import importlib.util
import os
import re
import shutil
import subprocess
import sys
import types
from pathlib import Path
from unittest import mock


def load_term_browser_module(root: Path):
    """Load dashboard_server_term_browser with real dashboard_term_state and minimal Board fakes."""
    scripts = root / '.claude' / 'scripts'
    state_spec = importlib.util.spec_from_file_location('dashboard_term_state', scripts / 'dashboard_term_state.py')
    state_mod = importlib.util.module_from_spec(state_spec)
    state_spec.loader.exec_module(state_mod)
    fake_base = types.SimpleNamespace(
        HERE=str(scripts),
        CONTROL_CHAR=re.compile(r'[\x00-\x1f\x7f]'),
    )
    fake_auth = types.SimpleNamespace(Refused=type('Refused', (Exception,), {}))
    fake_create = types.SimpleNamespace(TERM_PLUGINPIN_SH='echo none')
    fake_host = types.SimpleNamespace(TERM_SSH_TIMEOUT=10, term_ssh_argv=lambda *a, **k: list(a))
    spec = importlib.util.spec_from_file_location(
        'dashboard_server_term_browser',
        scripts / 'dashboard_server_term_browser.py',
    )
    tb = importlib.util.module_from_spec(spec)
    with mock.patch.dict(sys.modules, {
        'dashboard_server_auth': fake_auth,
        'dashboard_server_base': fake_base,
        'dashboard_server_term_create': fake_create,
        'dashboard_server_term_host': fake_host,
        'dashboard_term_state': state_mod,
    }):
        spec.loader.exec_module(tb)
    return tb, state_mod


def start_one_shot_unix_release_server(sock_path: Path, ready_fifo: Path, out_file: Path) -> subprocess.Popen:
    """Start a single-request Unix HTTP server returning 200 OK and writing the request body to out_file."""
    code = (
        'import os, socket, sys\n'
        'sock_p, ready_p, out_p = sys.argv[1:4]\n'
        's = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)\n'
        's.bind(sock_p); s.listen(2); s.settimeout(10)\n'
        'with open(ready_p, "w", encoding="utf-8") as f: f.write("ok\\n")\n'
        'try:\n'
        '    c, _ = s.accept()\n'
        '    c.settimeout(10)\n'
        '    data = b""\n'
        '    while b"\\r\\n\\r\\n" not in data:\n'
        '        chunk = c.recv(4096)\n'
        '        if not chunk: break\n'
        '        data += chunk\n'
        '    head, body = data.split(b"\\r\\n\\r\\n", 1) if b"\\r\\n\\r\\n" in data else (data, b"")\n'
        '    clen = 0\n'
        '    for line in head.split(b"\\r\\n")[1:]:\n'
        '        if line.lower().startswith(b"content-length:"):\n'
        '            clen = int(line.split(b":", 1)[1].strip())\n'
        '            break\n'
        '    while len(body) < clen:\n'
        '        chunk = c.recv(4096)\n'
        '        if not chunk: break\n'
        '        body += chunk\n'
        '    with open(out_p, "wb") as f: f.write(body[:clen] if clen else body)\n'
        '    resp = b"{\\"ok\\":true}"\n'
        '    c.sendall(b"HTTP/1.1 200 OK\\r\\nContent-Length: " + str(len(resp)).encode() '
        '+ b"\\r\\nConnection: close\\r\\n\\r\\n" + resp)\n'
        '    c.close()\n'
        'finally:\n'
        '    s.close()\n'
    )
    return subprocess.Popen([sys.executable, '-c', code, str(sock_path), str(ready_fifo), str(out_file)])


def build_term_run_fixture(root: Path, base: Path, *, daemon_name: str, helper_mods: tuple[str, ...]):
    """Copy dashboard_term_service.sh and write stub daemon + tmux binaries inside base."""
    scripts = base / '.claude' / 'scripts'
    bdir = base / 'conveyor' / 'browser'
    bindir = base / 'bin'
    scripts.mkdir(parents=True)
    bdir.mkdir(parents=True)
    bindir.mkdir(parents=True)
    service_sh = scripts / 'dashboard_term_service.sh'
    shutil.copy2(root / '.claude' / 'scripts' / 'dashboard_term_service.sh', service_sh)
    shutil.copy2(root / '.claude' / 'scripts' / 'dashboard_term_probe.sh', scripts / 'dashboard_term_probe.sh')
    for mod in helper_mods:
        shutil.copy2(root / 'conveyor' / 'browser' / mod, bdir / mod)
    ready_fifo = base / 'bd.ready'
    os.mkfifo(ready_fifo)
    ppid_file = base / 'bd.ppid'
    stopped_file = base / 'bd.stopped'
    daemon_code = (
        'import os, signal, sys, time\n'
        'from pathlib import Path\n'
        'def default_runtime_dir(env=None):\n'
        '    e = os.environ if env is None else env\n'
        '    return Path(e["CB_BROWSER_STATE_DIR"])\n'
        'def default_control_socket(env=None):\n'
        f'    return default_runtime_dir(env) / {daemon_name.replace(".py", ".sock")!r}\n'
        'if __name__ == "__main__":\n'
        '    def _stop(_sig, _frm):\n'
        '        time.sleep(0.15)\n'
        f'        Path({str(stopped_file)!r}).write_text("stopped\\n", encoding="utf-8")\n'
        '        sys.exit(0)\n'
        '    signal.signal(signal.SIGTERM, _stop)\n'
        f'    Path({str(ppid_file)!r}).write_text(str(os.getppid()), encoding="utf-8")\n'
        f'    with open({str(ready_fifo)!r}, "w", encoding="utf-8") as f:\n'
        '        f.write("ready\\n")\n'
        '    while True:\n'
        '        time.sleep(1)\n'
    )
    (bdir / daemon_name).write_text(daemon_code, encoding='utf-8')
    tmux_stub = bindir / 'tmux'
    tmux_stub.write_text(
        '#!/usr/bin/env bash\n'
        'if [ "${1:-}" = -V ]; then echo "tmux 3.4"; exit 0; fi\n'
        'sock=""\n'
        'while [ $# -gt 0 ]; do\n'
        '  case "$1" in\n'
        '    -S) sock=$2; shift 2 ;;\n'
        '    -D)\n'
        '      exec python3 -c \'import signal, socket, sys, time\n'
        's = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); s.bind(sys.argv[1]); s.listen(1)\n'
        'signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))\n'
        'while True: time.sleep(1)\' "$sock" ;;\n'
        '    has-session|list-sessions) exit 0 ;;\n'
        '    *) shift ;;\n'
        '  esac\n'
        'done\n'
        'exit 0\n',
        encoding='utf-8',
    )
    tmux_stub.chmod(0o755)
    return service_sh, tmux_stub, ready_fifo, ppid_file, stopped_file


def assert_shadowed_python39_discovery(tc, tb, *, sock_name: str) -> None:
    """Verify _remote_browser_script() and _find_python39() check fallback Python 3.9+ paths after shadowing."""
    import json
    import tempfile

    with tempfile.TemporaryDirectory(prefix='cbpy-', dir='/tmp') as td:
        base = Path(td)
        bad_bin = base / 'bad'
        bad_bin.mkdir()
        for name in ('python3', 'python'):
            stub = bad_bin / name
            stub.write_text('#!/bin/sh\nexit 1\n', encoding='utf-8')
            stub.chmod(0o755)
        fake_hb = base / 'hb-python3'
        fake_ul = base / 'ul-python3'
        for p in (fake_hb, fake_ul):
            p.write_text(f'#!/bin/sh\nexec "{sys.executable}" "$@"\n', encoding='utf-8')
            p.chmod(0o755)

        rscript = tb._remote_browser_script('release', '', None, 'ct-f2', '', '/run/tmux.sock')
        tc.assertIn('for c in python3 python /opt/homebrew/bin/python3 /usr/local/bin/python3; do', rscript)

        # Shadow PATH with failing python3/python; verify both /opt/homebrew and /usr/local fallbacks deliver /release.
        for label, hb_body in (
            ('homebrew', f'#!/bin/sh\nexec "{sys.executable}" "$@"\n'),
            ('usr-local', '#!/bin/sh\nexit 1\n'),
        ):
            fake_hb.write_text(hb_body, encoding='utf-8')
            fake_hb.chmod(0o755)
            rt = base / f'rt-{label}'
            rt.mkdir(mode=0o700)
            ready = base / f'ready-{label}'
            os.mkfifo(ready)
            received = base / f'rel-{label}.json'
            srv = start_one_shot_unix_release_server(rt / sock_name, ready, received)
            try:
                with open(ready, encoding='utf-8') as f:
                    f.read()
                patched = (
                    rscript
                    .replace('/opt/homebrew/bin/python3', str(fake_hb))
                    .replace('/usr/local/bin/python3', str(fake_ul))
                )
                env = {'PATH': f'{bad_bin}:/usr/bin:/bin', 'CB_BROWSER_STATE_DIR': str(rt), 'HOME': str(base)}
                res = subprocess.run(['bash', '-c', patched], env=env, capture_output=True, text=True, check=False)
                tc.assertEqual(res.returncode, 0, f'{label}: {res.stderr}')
                srv.wait(timeout=5)
                tc.assertEqual(json.loads(received.read_text(encoding='utf-8')), {'sessionId': 'ct-f2'}, label)
            finally:
                if srv.poll() is None:
                    srv.kill()
                    srv.wait(timeout=5)

        fake_hb.write_text(f'#!/bin/sh\nexec "{sys.executable}" "$@"\n', encoding='utf-8')
        fake_hb.chmod(0o755)
        bad_py = str(bad_bin / 'python3')
        bad_p = str(bad_bin / 'python')
        for sys_exe, which_map, want in (
            (bad_py, {'python3': bad_py, 'python': None, '/opt/homebrew/bin/python3': str(fake_hb),
                      '/usr/local/bin/python3': None, bad_py: bad_py}, str(fake_hb)),
            (bad_py, {'python3': bad_py, 'python': bad_p, '/opt/homebrew/bin/python3': None,
                      '/usr/local/bin/python3': str(fake_ul), bad_py: bad_py}, str(fake_ul)),
            (str(fake_ul), {'python3': bad_py, 'python': None, '/opt/homebrew/bin/python3': None,
                            '/usr/local/bin/python3': None, str(fake_ul): str(fake_ul)}, str(fake_ul)),
        ):
            with mock.patch.object(tb.sys, 'executable', sys_exe), \
                    mock.patch.object(tb.shutil, 'which', side_effect=lambda n, m=which_map: m.get(n)):
                tc.assertEqual(tb._find_python39(), want)

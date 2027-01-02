# SPDX-License-Identifier: Apache-2.0
"""Mocked fixture helpers for dashboard_server_term_browser and dashboard_term_service lifecycle tests."""
from __future__ import annotations

import importlib.util
import json
import os
import re
import shutil
import stat
import subprocess
import sys
import threading
import time
import types
from concurrent.futures import ThreadPoolExecutor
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


def verify_service_update(h, root, cdp, cli):
    """A stale service must give both simultaneous opens the same live page after one restart."""
    from term_browser_fake_cdp import _open_viewer

    tb, _ = load_term_browser_module(root)
    source = Path(tb._BROWSE_DAEMON)
    code = h.tmp / 'code'
    code.mkdir()
    for path in source.parent.iterdir():
        if path.suffix in ('.py', '.js'):
            shutil.copyfile(path, code / path.name)
    runtime = h.tmp / 'update'
    runtime.mkdir(mode=0o700)
    sock = str(runtime / h.daemon.sock_path.name)
    processes = []
    page = 'https://example.com/kept'

    def spawn(*args, **kwargs):
        proc = subprocess.Popen(*args, **kwargs)
        processes.append(proc)
        return proc

    def ensure():
        return tb._ensure_local_daemon_detail(sock, popen=spawn)

    async def close_code(ws):
        while True:
            op, data = await ws.recv()
            if op == cdp.OP_CLOSE:
                return int.from_bytes(data[:2], 'big')

    # Only a child process can demonstrate bounded SIGTERM shutdown with a connected view.
    # A pipe reader stands in for the browser PID while the fixture serves its CDP page.
    with subprocess.Popen([sys.executable, '-c', 'import sys; sys.stdin.read()'], stdin=subprocess.PIPE) as browser, \
            mock.patch.dict(os.environ, CB_BROWSER_STATE_DIR=str(runtime), CB_BROWSER_PROFILES_DIR=str(h.profiles_dir)), \
            mock.patch.object(tb, '_BROWSE_DAEMON', str(code / source.name)):
        state = json.loads(h.daemon.state_path.read_text())
        rec = state['terminals']['ct-proxy']
        rec['browserPid'] = browser.pid
        (runtime / h.daemon.state_path.name).write_text(json.dumps(state))
        try:
            h.tc.assertEqual(ensure(), (sock, ''))
            before = tb.resolve_local_browser('ct-proxy', sock_path=sock)
            h.tc.assertEqual(before['pid'], browser.pid)
            status, tab = cli._http_call(before['cdpUrl'], 'POST', '/cb/v1/new', {'url': page})
            h.tc.assertEqual(status, 200)
            view = h.call_async(_open_viewer(cdp, rec['port']))
            with next(code.glob('*.js')).open('a') as asset:
                asset.write('\n// updated\n')
            h.tc.assertIsNone(tb.resolve_local_browser('ct-proxy', sock_path=sock))
            start = threading.Barrier(2, timeout=5)

            def open_view():
                start.wait()
                return ensure()

            with ThreadPoolExecutor(max_workers=2) as pool:
                answers = [pool.submit(open_view) for _ in range(2)]
                h.tc.assertEqual([f.result() for f in answers], [(sock, '')] * 2)
            h.tc.assertEqual(h.call_async(close_code(view)), 1012)
            h.tc.assertEqual(processes[0].wait(timeout=5), 0)
            h.tc.assertEqual(ensure(), (sock, ''))
            h.tc.assertEqual(len(processes), 2, 'concurrent opens or unchanged code restarted the service twice')
            info = tb.resolve_local_browser('ct-proxy', sock_path=sock)
            h.tc.assertEqual((info['port'], info['pid']), (rec['port'], browser.pid))
            status, tabs = cli._http_call(info['cdpUrl'], 'GET', '/cb/v1/tabs')
            h.tc.assertEqual((status, tabs['activeTargetId']), (200, tab['targetId']))
            h.tc.assertEqual([t['url'] for t in tabs['tabs'] if t['active']], [page])
            view = h.call_async(_open_viewer(cdp, rec['port']))
            # Interrupt the real health request before its final blank line. The
            # service must exit and its replacement must own the same endpoint.
            send = cli.UnixHTTPConnection.send

            def interrupt_probe(conn, data):
                if len(processes) == 2 and data.startswith(b'GET /health '):
                    send(conn, data[:-2])
                    processes[1].terminate()
                    return
                send(conn, data)

            deadline = time.monotonic() + 5
            with mock.patch.object(cli.UnixHTTPConnection, 'send', interrupt_probe):
                h.tc.assertEqual(ensure(), (sock, ''))
            h.tc.assertEqual(processes[1].wait(timeout=max(0, deadline - time.monotonic())), 0)
            restored = tb.resolve_local_browser('ct-proxy', sock_path=sock)
            h.tc.assertEqual((restored['port'], restored['pid']), (rec['port'], browser.pid))
            h.tc.assertEqual(h.call_async(close_code(view)), 1012)
            h.tc.assertIsNone(browser.poll(), 'SIGTERM also stopped the browser')
        finally:
            for proc in processes:
                if proc.poll() is None:
                    proc.kill()
                proc.wait(timeout=5)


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


def assert_load_state_errors_and_preserve(tc, daemon_mod, fixture_dir) -> None:
    """Verify missing, invalid JSON, read/move errors, and non-object shapes in daemon state loading (F7)."""
    import asyncio
    import contextlib
    import io

    def _run(coro):
        return asyncio.run(coro)

    def _new_daemon(label: str):
        base = Path(fixture_dir(tc.addCleanup, f'cbst-{label}.', 48))
        return daemon_mod.BrowserDaemon(runtime_dir=base / 'rt', profiles_dir=base / 'pf', reap_interval=0)

    # 1. Missing state.json starts cleanly with no terminals and no stderr line.
    d_miss = _new_daemon('miss')
    buf = io.StringIO()
    with contextlib.redirect_stderr(buf):
        _run(d_miss.start())
    try:
        tc.assertEqual(d_miss.terminals, {})
        tc.assertEqual(buf.getvalue(), '')
    finally:
        _run(d_miss.stop(close_browsers=True))

    # 2. Invalid JSON prints path + error, preserves original bytes after a later reserve() saves new state.
    d_bad = _new_daemon('bad')
    d_bad.state_path.write_text('{broken', encoding='utf-8')
    buf = io.StringIO()
    with contextlib.redirect_stderr(buf):
        _run(d_bad.start())
    try:
        err = buf.getvalue()
        tc.assertIn('browser' + 'd:', err)
        tc.assertIn(str(d_bad.state_path), err)
        backups = list(d_bad.runtime_dir.glob('state.json.bad-*'))
        tc.assertEqual(len(backups), 1)
        tc.assertEqual(backups[0].read_text(encoding='utf-8'), '{broken')
        with mock.patch.object(d_bad, '_ensure_browser', new=mock.AsyncMock()):
            _run(d_bad.reserve('ct-new', 'demo'))
        tc.assertEqual(backups[0].read_text(encoding='utf-8'), '{broken')
        saved = json.loads(d_bad.state_path.read_text(encoding='utf-8'))
        tc.assertIn('ct-new', saved['terminals'])
    finally:
        _run(d_bad.stop(close_browsers=True))

    # 3. Read error prints path + cause and preserves file; failed backup move stops start().
    d_read = _new_daemon('read')
    d_read.state_path.write_text('{"terminals": {}}', encoding='utf-8')
    buf = io.StringIO()
    with (
        mock.patch('os.open', side_effect=PermissionError('denied')),
        contextlib.redirect_stderr(buf),
    ):
        loaded = d_read._load_state()
    tc.assertEqual(loaded, {})
    tc.assertIn(str(d_read.state_path), buf.getvalue())
    tc.assertIn('denied', buf.getvalue())
    tc.assertEqual(len(list(d_read.runtime_dir.glob('state.json.bad-*'))), 1)

    d_mv = _new_daemon('mv')
    d_mv.state_path.write_text('{bad', encoding='utf-8')
    with (
        mock.patch('os.replace', side_effect=OSError('disk full')),
        contextlib.redirect_stderr(io.StringIO()),
        tc.assertRaisesRegex(OSError, 'disk full'),
    ):
        _run(d_mv.start())
    tc.assertEqual(d_mv.state_path.read_text(encoding='utf-8'), '{bad')

    # 4. Non-object top-level JSON and non-object terminals value fail loudly and move file aside.
    for tag, content in (('list', '[]'), ('badterms', '{"version": 1, "terminals": []}')):
        d_shape = _new_daemon(tag)
        d_shape.state_path.write_text(content, encoding='utf-8')
        buf = io.StringIO()
        with contextlib.redirect_stderr(buf):
            loaded = d_shape._load_state()
        tc.assertEqual(loaded, {})
        tc.assertIn(str(d_shape.state_path), buf.getvalue())
        tc.assertIn('object', buf.getvalue())
        backups = list(d_shape.runtime_dir.glob('state.json.bad-*'))
        tc.assertEqual(len(backups), 1)
        tc.assertEqual(backups[0].read_text(encoding='utf-8'), content)

    # 5. FIFO at state.json must not hang start(); report error, move FIFO aside, and open control socket.
    d_fifo = _new_daemon('fifo')
    os.mkfifo(d_fifo.state_path)
    buf = io.StringIO()
    with contextlib.redirect_stderr(buf):
        _run(d_fifo.start())
    try:
        err = buf.getvalue()
        tc.assertIn('browser' + 'd:', err)
        tc.assertIn(str(d_fifo.state_path), err)
        tc.assertIn('not a regular file', err)
        tc.assertTrue(d_fifo.sock_path.exists())
        backups = list(d_fifo.runtime_dir.glob('state.json.bad-*'))
        tc.assertEqual(len(backups), 1)
        tc.assertTrue(stat.S_ISFIFO(os.lstat(backups[0]).st_mode))
    finally:
        _run(d_fifo.stop(close_browsers=True))

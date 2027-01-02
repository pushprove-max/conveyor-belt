# SPDX-License-Identifier: Apache-2.0
"""Helper assertions for browserless hosts, live /dev/tcp probes, and CB_BROWSER_BIN errors."""
from __future__ import annotations

import os
import shutil
import socket
import subprocess
import threading
from pathlib import Path
from unittest import mock


def assert_no_browser_probe(
    tc,
    daemon_mod,
    cli_mod,
    harness_cls,
    *,
    base: Path,
    repo: Path,
    reports: Path,
    card_html: Path,
    hook_env: dict[str, str],
    spy_bin: Path,
    py_log: Path,
    run_hook,
    auto_watch_sh: Path,
) -> None:
    """Verify Bash auto-watch probes browser availability live without curl/jq and surfaces errors."""
    # F3/E1/E7: Real daemon with no browser binary returns hasBrowser=False; Bash hook exits before find/Python
    # even with no stamp, and file is never marked seen.
    nobin_h = harness_cls(tc)
    orig_launcher = nobin_h.daemon._launcher
    nobin_h.daemon._launcher = daemon_mod._launch.launch_browser
    nobin_res = nobin_h.call_async(nobin_h.daemon.reserve('ct-nobin', 'app-repo'))
    nobin_rec = nobin_h.daemon.terminals['ct-nobin']
    find_log = base / 'find.log'
    real_find = subprocess.check_output(['which', 'find'], text=True).strip()
    spy_find = spy_bin / 'find'
    spy_find.write_text(f'#!/usr/bin/env bash\necho "$@" >> "{find_log}"\nexec "{real_find}" "$@"\n', encoding='utf-8')
    spy_find.chmod(0o755)
    nobin_env = {**hook_env, 'CB_BROWSER_URL': nobin_res['cdpUrl'], 'CB_BROWSER_STATE_DIR': str(nobin_h.runtime_dir)}
    with mock.patch.object(daemon_mod._launch, 'discover_browser', return_value=None):
        st_code, st_info = cli_mod._http_call(nobin_res['cdpUrl'], 'GET', '/cb/v1/status')
        tc.assertEqual(st_code, 200)
        tc.assertFalse(st_info['hasBrowser'])
        tc.assertNotIn('browserError', st_info)
        py_log.unlink(missing_ok=True)
        find_log.unlink(missing_ok=True)
        r = run_hook({'cwd': str(repo), 'session_id': 's1', 'tool_name': 'Bash',
                      'tool_input': {'command': 'echo hi > reports/card.html'}}, nobin_env)
        tc.assertEqual((r.returncode, r.stdout, r.stderr), (0, '', ''))
        tc.assertFalse(find_log.exists(), 'find ran on a host without a browser')
        tc.assertFalse(py_log.exists(), 'Python ran on a host without a browser')
        tc.assertFalse((nobin_h.runtime_dir / 'autowatch').exists())
        # E1: Same check with CB_BROWSER_URL unset (Board reserves by sessionId and sets @conveyor_browser).
        spy_tmux = spy_bin / 'tmux'
        spy_tmux.write_text(
            '#!/usr/bin/env bash\n'
            f'for a in "$@"; do\n'
            f'  case "$a" in "#{{@conveyor_browser}}") echo "{nobin_res["cdpUrl"]}"; exit 0 ;; esac\n'
            f'done\n'
            'echo ct-nobin\n',
            encoding='utf-8',
        )
        spy_tmux.chmod(0o755)
        nobin_tmux_env = {k: v for k, v in nobin_env.items() if k != 'CB_BROWSER_URL'}
        nobin_tmux_env.update({'TMUX_PANE': '%12', 'CONVEYOR_TERM_SOCKET': '/tmp/ct-nobin.sock'})
        r = run_hook({'cwd': str(repo), 'session_id': 's1', 'tool_name': 'Bash',
                      'tool_input': {'command': 'echo hi > reports/card.html'}}, nobin_tmux_env)
        tc.assertEqual((r.returncode, r.stdout, r.stderr), (0, '', ''))
        tc.assertFalse(find_log.exists(), 'find ran on a browserless tmux terminal without CB_BROWSER_URL')
        tc.assertFalse(py_log.exists(), 'Python ran on a browserless tmux terminal without CB_BROWSER_URL')
        tc.assertFalse((nobin_h.runtime_dir / 'autowatch').exists())
        # Same check without curl or jq on PATH: live /dev/tcp header probe skips find and Python,
        # including via @conveyor_browser when CB_BROWSER_URL is unset and when CB_BROWSER_STATE_DIR differs (E1/E6).
        nocurl_bin = base / 'nocurl'
        nocurl_bin.mkdir()
        for cmd in ('bash', 'sh', 'env', 'cat', 'git', 'mkdir'):
            src = shutil.which(cmd)
            if src:
                (nocurl_bin / cmd).symlink_to(src)
        nocurl_path = str(spy_bin) + os.pathsep + str(nocurl_bin)
        tc.assertIsNone(shutil.which('curl', path=nocurl_path))
        tc.assertIsNone(shutil.which('jq', path=nocurl_path))
        other_rt = base / 'other-rt'
        other_rt.mkdir()
        for nc_env in (
            {**nobin_tmux_env, 'PATH': nocurl_path},
            {**nobin_env, 'PATH': nocurl_path},
            {**nobin_env, 'PATH': nocurl_path, 'CB_BROWSER_STATE_DIR': str(other_rt)},
        ):
            r = run_hook({'cwd': str(repo), 'session_id': 's1', 'tool_name': 'Bash',
                          'tool_input': {'command': 'echo hi > reports/card.html'}}, nc_env)
            tc.assertEqual((r.returncode, r.stdout, r.stderr), (0, '', ''))
            tc.assertFalse(find_log.exists(), 'find ran on a browserless host without curl on PATH')
            tc.assertFalse(py_log.exists(), 'Python ran on a browserless host without curl on PATH')
            tc.assertFalse((nobin_h.runtime_dir / 'autowatch').exists())
        # E5: Mixed-case X-Conveyor-Browser-State header is matched without Bash 4+ ${var,,}.
        r_hdr = subprocess.run(
            [
                'bash', '-c',
                ('eval "$(sed -n \'/^http_response_state()/,/^}/p\' "$1")"; '
                 'http_response_state <<<$\'HTTP/1.1 200 OK\\r\\nx-conveyor-browser-state: absent\\r\\n\\r\\n\''),
                '_', str(auto_watch_sh),
            ],
            capture_output=True, text=True, check=False,
        )
        tc.assertEqual(r_hdr.returncode, 0, f'mixed-case absent header failed: {r_hdr.stderr}')
        r_dup = subprocess.run(
            [
                'bash', '-c',
                ('eval "$(sed -n \'/^http_response_state()/,/^}/p\' "$1")"; '
                 'http_response_state <<<$\'HTTP/1.1 200 OK\\r\\nX-Conveyor-Browser-State: absent\\r\\n'
                 'X-Conveyor-Browser-State: available\\r\\n\\r\\n\''),
                '_', str(auto_watch_sh),
            ],
            capture_output=True, text=True, check=False,
        )
        tc.assertEqual(r_dup.returncode, 2, 'duplicate X-Conveyor-Browser-State header must fail closed')
        # E8: Older daemon returning HTTP 200 JSON without X-Conveyor-Browser-State still skips with curl+jq.
        if shutil.which('curl') and shutil.which('jq'):
            old_srv = socket.socket()
            old_srv.bind(('127.0.0.1', 0))
            old_srv.listen(1)
            old_port = old_srv.getsockname()[1]

            def _serve_old_status() -> None:
                try:
                    conn, _ = old_srv.accept()
                    with conn:
                        conn.recv(1024)
                        body = b'{"sessionId":"ct-old","hasBrowser":false}'
                        conn.sendall(daemon_mod.build_http_response(200, 'OK', body))
                except OSError:
                    pass

            old_thr = threading.Thread(target=_serve_old_status, daemon=True)
            old_thr.start()
            try:
                old_env = {**nobin_env, 'CB_BROWSER_URL': f'http://127.0.0.1:{old_port}'}
                find_log.unlink(missing_ok=True)
                py_log.unlink(missing_ok=True)
                r_old = run_hook({'cwd': str(repo), 'session_id': 's1', 'tool_name': 'Bash',
                                  'tool_input': {'command': 'echo hi > reports/card.html'}}, old_env)
                tc.assertEqual((r_old.returncode, r_old.stdout, r_old.stderr), (0, '', ''))
                tc.assertFalse(find_log.exists(), 'find ran against an older daemon returning hasBrowser: false')
                tc.assertFalse(py_log.exists(), 'Python ran against an older daemon returning hasBrowser: false')
            finally:
                old_srv.close()
                old_thr.join(timeout=2)
        # E5: Guard against Bash 4+ lowercase/uppercase expansions in auto-watch.sh (macOS ships Bash 3.2).
        hook_src = auto_watch_sh.read_text(encoding='utf-8')
        tc.assertNotRegex(hook_src, r'\$\{[A-Za-z_][A-Za-z0-9_]*(,,|,\^\^|\^\^|,|\^)\}')
        # Unreachable CB_BROWSER_URL port does not falsely skip.
        other_env = {**nobin_env, 'PATH': nocurl_path, 'CB_BROWSER_URL': 'http://127.0.0.1:1'}
        r = run_hook({'cwd': str(repo), 'session_id': 's1', 'tool_name': 'Bash',
                      'tool_input': {'command': 'echo hi > reports/card.html'}}, other_env)
        tc.assertEqual((r.returncode, r.stdout, r.stderr), (0, '', ''))
        tc.assertTrue(find_log.exists(), 'live probe skipped an unreachable CB_BROWSER_URL port')
        st, data = cli_mod._http_call(nobin_res['cdpUrl'], 'POST', '/cb/v1/watch',
                                      {'path': str(card_html), 'auto': True})
        tc.assertEqual((st, data), (200, {'skipped': True, 'reason': 'no-browser', 'watching': False}))
        tc.assertFalse(nobin_rec.auto_watched)
        tc.assertEqual(nobin_rec.last_error, '')

    # F7: Invalid explicit CB_BROWSER_BIN is surfaced on status, watch (503), and the daemon log instead of hidden.
    bad_bin_msg = "CB_BROWSER_BIN is set to '/missing/browser', which does not exist or is not executable."
    with mock.patch.object(daemon_mod._launch, 'discover_browser',
                           side_effect=daemon_mod._launch.BrowserNotFoundError(bad_bin_msg)):
        st_code, st_info = cli_mod._http_call(nobin_res['cdpUrl'], 'GET', '/cb/v1/status')
        tc.assertEqual(st_code, 200)
        tc.assertFalse(st_info['hasBrowser'])
        tc.assertIn('CB_BROWSER_BIN', st_info.get('browserError', ''))
        st, err_data = cli_mod._http_call(nobin_res['cdpUrl'], 'POST', '/cb/v1/watch',
                                          {'path': str(card_html), 'auto': True})
        tc.assertEqual(st, 503)
        tc.assertIn('CB_BROWSER_BIN', err_data.get('error', ''))
        tc.assertFalse(nobin_rec.auto_watched)
        r = run_hook({'cwd': str(repo), 'session_id': 's1', 'tool_name': 'Bash',
                      'tool_input': {'command': 'echo hi > reports/card.html'}}, {**nobin_env, 'PATH': nocurl_path})
        tc.assertEqual((r.returncode, r.stdout, r.stderr), (0, '', ''))
        logs = list(nobin_h.runtime_dir.glob('*.log'))
        tc.assertEqual(len(logs), 1)
        tc.assertIn('CB_BROWSER_BIN', logs[0].read_text(encoding='utf-8'))

    # E2: Right after a browser is installed (no daemon refresh), a Bash save without curl sees it live and opens.
    installed_html = reports / 'after-install.html'
    installed_html.write_text('<html><body>installed</body></html>', encoding='utf-8')
    nobin_h.daemon._launcher = orig_launcher
    find_log.unlink(missing_ok=True)
    py_log.unlink(missing_ok=True)
    r = run_hook({'cwd': str(repo), 'session_id': 's1', 'tool_name': 'Bash',
                  'tool_input': {'command': 'echo hi > reports/after-install.html'}},
                 {**nobin_env, 'PATH': nocurl_path})
    tc.assertEqual((r.returncode, r.stdout, r.stderr), (0, '', ''))
    tc.assertTrue(find_log.exists(), 'live probe suppressed Bash save right after browser install without curl')
    tc.assertTrue(py_log.exists(), 'Python did not run right after browser install without curl')
    tc.assertTrue(any(e.path == str(installed_html.resolve()) for e in nobin_rec.watch_tasks.values()))

    # Once a browser becomes available later, auto-watch can open that same file.
    st, opened = cli_mod._http_call(nobin_res['cdpUrl'], 'POST', '/cb/v1/watch',
                                    {'path': str(card_html), 'auto': True})
    tc.assertEqual(st, 200)
    tc.assertTrue(opened['watching'])

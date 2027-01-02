# SPDX-License-Identifier: Apache-2.0
"""Tests for automatic HTML mockup watching and <details> state preservation on reload."""
from __future__ import annotations

import asyncio
import hashlib
import importlib
import json
import os
import stat
import subprocess
import tempfile
import threading
import time
from pathlib import Path
from unittest import mock

from term_browser_autowatch_launchers import (
    HOOKS_JSON,
    ROOT,
    _git,
    _install_launchers,
    _run_hook,
    _run_opencode_plugin_after,
)


def assert_auto_watch_and_details(tc, daemon_mod, cli_mod, harness_cls) -> None:
    # Bug caught (#4927): mockups did not auto-open from PostToolUse hooks, closed/unwatched tabs reopened,
    # and reloads lost open/closed <details> state or scrolled before expanding <details>.
    auto_watch_mod = importlib.import_module(f'{daemon_mod.__package__}.auto_watch')

    h = harness_cls(tc)
    res = h.call_async(h.daemon.reserve('ct-auto', 'app-repo', tmux_socket='/tmp/ct.sock', tmux_pane='%9'))
    url = res['cdpUrl']
    rec = h.daemon.terminals['ct-auto']
    watch_mod = daemon_mod.watch

    with tempfile.TemporaryDirectory() as td:
        base = Path(os.path.realpath(td))
        repo = base / 'repo'
        repo.mkdir()
        (repo / '.conveyor').mkdir()
        (repo / '.conveyor' / 'project.json').write_text('{}\n', encoding='utf-8')
        _git(repo, 'init', '-q')
        (repo / 'tracked.html').write_text('<html><body>tracked</body></html>', encoding='utf-8')
        (repo / '.gitignore').write_text('build/\n/reports/research/dist/*.html\n', encoding='utf-8')
        _git(repo, 'add', 'tracked.html', '.gitignore', '.conveyor/project.json')
        _git(repo, 'commit', '-q', '-m', 'init')

        # 1. Tracked page and ignored build output outside reports never open.
        # Use a directory name distinct from reports/research/dist so the root rule cannot mask the anchored rule (E5).
        build_dir = repo / 'build'
        build_dir.mkdir()
        build_html = build_dir / 'index.html'
        build_html.write_text('<html><body>build</body></html>', encoding='utf-8')

        # 2. Partial file without <html does not open and is not marked seen.
        reports = repo / 'reports'
        reports.mkdir()
        partial = reports / 'partial.html'
        partial.write_text('<div>not full page</div>', encoding='utf-8')

        # 3. Spy PATH that records any Python invocation to verify no Python runs when no .html changed.
        py_log = base / 'py.log'
        spy_bin = base / 'spy'
        spy_bin.mkdir()
        real_py = subprocess.check_output(['which', 'python3'], text=True).strip()
        spy_py = spy_bin / 'python3'
        spy_py.write_text(f'#!/usr/bin/env bash\necho "$@" >> "{py_log}"\nexec "{real_py}" "$@"\n', encoding='utf-8')
        spy_py.chmod(0o755)

        fake_home = base / 'home'
        fake_home.mkdir()
        installed = _install_launchers(fake_home, repo)
        shm_dir = base / 'shm'
        shm_dir.mkdir()
        hooks_cfg = json.loads(HOOKS_JSON.read_text(encoding='utf-8'))
        post_cmds = [h_cfg.get('command', '') for g in hooks_cfg['hooks']['PostToolUse'] for h_cfg in g.get('hooks', [])]
        claude_cmd = next(c for c in post_cmds if 'conveyor/browser/auto-watch.sh' in c)

        hook_env = dict(os.environ)
        hook_env.update({
            'HOME': str(fake_home),
            'XDG_DATA_HOME': str(fake_home / 'data'),
            'XDG_STATE_HOME': str(fake_home / 'state'),
            'CLAUDE_PLUGIN_ROOT': str(ROOT),
            'CONVEYOR_TEST_SHM': str(shm_dir),
            'CONVEYOR_PROJECT_DIR': str(repo),
            'CB_BROWSER_URL': url,
            'CB_BROWSER_STATE_DIR': str(h.runtime_dir),
            'CONVEYOR_MAIN': str(repo),
            'PATH': str(spy_bin) + os.pathsep + hook_env.get('PATH', ''),
        })
        hook_env.pop('CONVEYOR_CARD', None)
        hook_env.pop('TMUX_PANE', None)
        hook_env.pop('TMUX', None)
        hook_env.pop('ANTIGRAVITY_ROOT_CONVERSATION_ID', None)

        # No Python runs for read tool, non-HTML file tool, Markdown mention, or patch header with trailing path (F4/E8).
        for tool, ti in (('Read', {'file_path': str(reports / 'partial.html')}),
                         ('Write', {'file_path': str(repo / 'app.py')}),
                         ('Write', {'file_path': str(reports / 'notes.md'), 'content': 'See [m](reports/mockup.html)'}),
                         ('patch', {'patchText': '*** Begin Patch\n*** Update File: reports/notes.md\n@@\n+See mockup.html\n*** End Patch\n'}),
                         ('patch', {'patchText': '*** Begin Patch\n*** Add File: reports/mockup.html notes.md\n+hello\n*** End Patch\n'}),
                         ('patch', {'patchText': '*** Begin Patch\n*** Add File: reports/notes.md\n+Example: *** Add File: reports/mockup.html\n*** End Patch\n'}),
                         ('patch', {'patchText': '*** Begin Patch\n*** Add File: reports/notes.md\n+"*** Add File: reports/mockup.html"\n*** End Patch\n'}),
                         ('apply_patch', {'input': '*** Begin Patch\n*** Add File: reports/notes.md\n+Example: \\n*** Add File: reports/mockup.html\n*** End Patch\n'})):
            r = _run_hook({'cwd': str(repo), 'session_id': 's1', 'tool_name': tool, 'tool_input': ti}, hook_env)
            tc.assertEqual((r.returncode, r.stdout), (0, ''))
        tc.assertFalse(py_log.exists(), 'Python ran for a read, non-HTML, or Markdown/trailing-text mention of .html')

        # Tracked, ignored build output, and partial file do not open.
        for fp in (repo / 'tracked.html', build_html, partial):
            r = _run_hook({'cwd': str(repo), 'session_id': 's1', 'tool_name': 'Write', 'tool_input': {'file_path': str(fp)}}, hook_env)
            tc.assertEqual((r.returncode, r.stdout), (0, ''))
        tc.assertEqual(h.launch_count, 0)

        # F5/E9: First complete save of partial.html opens via Claude's real hooks.json -> shim.sh handoff.
        partial.write_text('<html><body><details><summary>A</summary>x</details><details open><summary>B</summary>y</details></body></html>', encoding='utf-8')
        r = _run_hook({'cwd': str(repo), 'session_id': 's1', 'tool_name': 'Write', 'tool_input': {'file_path': str(partial)}},
                      hook_env, command=claude_cmd)
        tc.assertEqual((r.returncode, r.stdout), (0, ''))
        tc.assertEqual(len(rec.watch_tasks), 1)
        tid = next(iter(rec.watch_tasks))
        tc.assertEqual(rec.watch_tasks[tid].path, str(partial.resolve()))

        # F6: Filenames containing escaped double quotes match both Write and patch filters and open.
        quoted_html = reports / 'draft "A".html'
        quoted_html.write_text('<html><body>quoted</body></html>', encoding='utf-8')
        r = _run_hook({'cwd': str(repo), 'session_id': 's1', 'tool_name': 'Write',
                       'tool_input': {'file_path': str(quoted_html)}}, hook_env, command=claude_cmd)
        tc.assertEqual((r.returncode, r.stdout), (0, ''))
        tc.assertTrue(any(e.path == str(quoted_html.resolve()) for e in rec.watch_tasks.values()))

        quoted_patch_html = reports / 'patch "B".html'
        quoted_patch_html.write_text('<html><body>quoted patch</body></html>', encoding='utf-8')
        qpatch = '*** Begin Patch\n*** Add File: reports/patch "B".html\n+<html><body>quoted patch</body></html>\n*** End Patch\n'
        r = _run_hook({'cwd': str(repo), 'session_id': 's1', 'tool_name': 'patch',
                       'tool_input': {'patchText': qpatch}}, hook_env)
        tc.assertEqual((r.returncode, r.stdout), (0, ''))
        tc.assertTrue(any(e.path == str(quoted_patch_html.resolve()) for e in rec.watch_tasks.values()))

        # D5: Reload restores <details> (including closed default-open) BEFORE window.scrollTo.
        fake = h.fakes[0]
        fake.commands.clear()
        restore_exprs = []
        restored = threading.Event()
        reloaded = threading.Event()
        dispatch = fake._dispatch
        fake.eval_results[watch_mod._VIEW_STATE_JS] = {'scroll': [0, 220], 'details': [True, False]}

        async def observe(ws, msg):
            await dispatch(ws, msg)
            if msg['method'] == 'Page.reload':
                await fake.emit('Page.loadEventFired', {}, msg['sessionId'])
            expr = msg.get('params', {}).get('expression', '')
            if 'document.querySelectorAll("details")' in expr:
                restore_exprs.append(expr)
                restored.set()

        def notify(event):
            if event.get('action') == 'reload' and event['targetId'] == tid:
                reloaded.set()

        rec.viewer_listeners.add(notify)
        try:
            with mock.patch.object(fake, '_dispatch', observe):
                partial.write_text('<html><body>updated</body></html>', encoding='utf-8')
                tc.assertTrue(reloaded.wait(4), 'save did not reload')
                tc.assertTrue(restored.wait(4), 'details state was not restored')
        finally:
            rec.viewer_listeners.remove(notify)
        tc.assertEqual(len(restore_exprs), 1)
        expr = restore_exprs[0]
        tc.assertIn('[true, false]', expr)
        tc.assertLess(expr.index('details'), expr.index('window.scrollTo(0,220)'))

        # D4: Closing/unwatching stops auto-reopen at next save; manual watch still reopens.
        tc.assertEqual(cli_mod._http_call(url, 'POST', '/cb/v1/unwatch', {'targetId': tid})[0], 200)
        tc.assertFalse(any(e.path == str(partial.resolve()) for e in rec.watch_tasks.values()))
        status, skipped = cli_mod._http_call(url, 'POST', '/cb/v1/watch', {'path': str(partial), 'auto': True})
        tc.assertEqual(status, 200)
        tc.assertTrue(skipped['skipped'])
        tc.assertEqual(skipped['reason'], 'already-auto-watched')
        tc.assertFalse(any(e.path == str(partial.resolve()) for e in rec.watch_tasks.values()))

        status, manual = cli_mod._http_call(url, 'POST', '/cb/v1/watch', {'path': str(partial)})
        tc.assertEqual(status, 200)
        tc.assertTrue(manual['watching'])
        tc.assertTrue(any(e.path == str(partial.resolve()) for e in rec.watch_tasks.values()))
        # Auto-watch skips already-watched file without reloading.
        fake.commands.clear()
        status, already = cli_mod._http_call(url, 'POST', '/cb/v1/watch', {'path': str(partial), 'auto': True})
        tc.assertEqual(status, 200)
        tc.assertEqual(already['reason'], 'already-watched')
        tc.assertNotIn(('Page.reload', {'ignoreCache': True}, f'S-{manual["targetId"]}'), fake.commands)

        # F8/E3: Two concurrent HTTP POST /cb/v1/watch requests through the daemon handler share rec.watch_lock.
        race_html = reports / 'race.html'
        race_html.write_text('<html><body>race</body></html>', encoding='utf-8')
        entered = threading.Event()
        second_started = threading.Event()
        release_tab = asyncio.Event()
        orig_new_tab = rec.ctrl.new_tab
        orig_start = watch_mod.start
        starts = 0
        race_results: list[tuple[int, dict]] = []

        async def paused_new_tab(target_url):
            entered.set()
            await release_tab.wait()
            return await orig_new_tab(target_url)

        async def tracked_start(target_rec, entry):
            nonlocal starts
            starts += 1
            if starts == 2:
                second_started.set()
            return await orig_start(target_rec, entry)

        def post_race():
            race_results.append(cli_mod._http_call(url, 'POST', '/cb/v1/watch', {'path': str(race_html), 'auto': True}))

        fake.commands.clear()
        with mock.patch.object(rec.ctrl, 'new_tab', paused_new_tab), \
                mock.patch.object(watch_mod, 'start', tracked_start):
            t1 = threading.Thread(target=post_race)
            t2 = threading.Thread(target=post_race)
            try:
                t1.start()
                tc.assertTrue(entered.wait(4), 'first /cb/v1/watch did not reach new_tab')
                t2.start()
                tc.assertTrue(second_started.wait(4), 'second /cb/v1/watch did not reach watch.start')
            finally:
                h.loop.call_soon_threadsafe(release_tab.set)
                t1.join(4)
                if t2.ident is not None:
                    t2.join(4)
        creates = [c for c in fake.commands if c[0] == 'Target.createTarget']
        tc.assertEqual(len(creates), 1, f'expected 1 Target.createTarget, got {len(creates)}')
        tc.assertEqual([s for s, _ in race_results], [200, 200])
        bodies = [b for _, b in race_results]
        tc.assertEqual(sum(1 for b in bodies if b.get('watching') and not b.get('skipped')), 1)
        tc.assertEqual(sum(1 for b in bodies if b.get('reason') == 'already-watched'), 1)

        # F1/E4: Project rule /reports/research/dist/*.html still blocks under reports/research/.gitignore='*',
        # while a normal mockup under reports/research/ still opens.
        res_reports = repo / 'reports' / 'research'
        res_reports.mkdir(parents=True)
        (res_reports / '.gitignore').write_text('*\n', encoding='utf-8')
        res_dist = res_reports / 'dist'
        res_dist.mkdir()
        res_dist_html = res_dist / 'index.html'
        res_dist_html.write_text('<html><body>ignored build</body></html>', encoding='utf-8')
        r = _run_hook({'cwd': str(repo), 'session_id': 's1', 'tool_name': 'Write',
                       'tool_input': {'file_path': str(res_dist_html)}}, hook_env)
        tc.assertEqual((r.returncode, r.stdout), (0, ''))
        tc.assertFalse(any(e.path == str(res_dist_html.resolve()) for e in rec.watch_tasks.values()))

        res_ok_html = res_reports / 'mockup.html'
        res_ok_html.write_text('<html><body>research mockup</body></html>', encoding='utf-8')
        r = _run_hook({'cwd': str(repo), 'session_id': 's1', 'tool_name': 'Write',
                       'tool_input': {'file_path': str(res_ok_html)}}, hook_env)
        tc.assertEqual((r.returncode, r.stdout), (0, ''))
        tc.assertTrue(any(e.path == str(res_ok_html.resolve()) for e in rec.watch_tasks.values()))

        # E2: Two-call temporary-file workflow in a fresh reports folder (write .tmp, create stamp, mv preserving old mtime).
        e2_repo = base / 'e2-repo'
        e2_repo.mkdir()
        _git(e2_repo, 'init', '-q')
        e2_reports = e2_repo / 'reports' / 'research'
        e2_reports.mkdir(parents=True)
        (e2_reports / '.gitignore').write_text('*\n', encoding='utf-8')
        e2_env = dict(hook_env, CONVEYOR_MAIN=str(e2_repo))
        tmp_src = e2_reports / 'shell.tmp'
        tmp_src.write_text('<html><body>shell</body></html>', encoding='utf-8')
        old_ts = time.time() - 3600
        os.utime(tmp_src, (old_ts, old_ts))
        py_log.unlink(missing_ok=True)
        r = _run_hook({'cwd': str(e2_repo), 'session_id': 'sub-1', 'agent_id': 'a1', 'tool_name': 'Bash',
                       'tool_input': {'command': 'echo write tmp'}}, e2_env)
        tc.assertEqual((r.returncode, r.stdout), (0, ''))
        tc.assertFalse(py_log.exists(), 'Python ran for a Bash call with no .html file')
        shell_html = e2_reports / 'shell.html'
        os.replace(tmp_src, shell_html)
        os.utime(shell_html, (old_ts, old_ts))
        r = _run_hook({'cwd': str(e2_repo), 'session_id': 'sub-1', 'agent_id': 'a1', 'tool_name': 'Bash',
                       'tool_input': {'command': 'mv shell.tmp shell.html'}}, e2_env)
        tc.assertEqual((r.returncode, r.stdout), (0, ''))
        tc.assertTrue(any(e.path == str(shell_html.resolve()) for e in rec.watch_tasks.values()))

        # F5/E9: Installed hook handoffs for Codex, OpenCode (plugin -> launcher -> screen.mjs), and Antigravity subagent.
        codex_html = reports / 'codex.html'
        codex_html.write_text('<html><body>codex</body></html>', encoding='utf-8')
        patch_text = '*** Begin Patch\n*** Add File: reports/codex.html\n+<html><body>codex</body></html>\n*** End Patch\n'
        r = _run_hook({'cwd': str(repo), 'session_id': 's-codex', 'tool_name': 'apply_patch',
                       'tool_input': {'input': patch_text}}, hook_env,
                      command=str(installed['codex_cmd']))
        tc.assertEqual(r.returncode, 0, r.stderr)
        tc.assertTrue(any(e.path == str(codex_html.resolve()) for e in rec.watch_tasks.values()))

        oc_html = reports / 'opencode.html'
        oc_html.write_text('<html><body>oc</body></html>', encoding='utf-8')
        oc_patch = '<<EOF\n*** Begin Patch\n*** Add File: reports/opencode.html\n+<html><body>oc</body></html>\n*** End Patch\nEOF\n'
        r = _run_opencode_plugin_after(installed['oc_plugin'], repo, 'patch', {'patchText': oc_patch}, hook_env)
        tc.assertEqual(r.returncode, 0, r.stderr)
        tc.assertTrue(any(e.path == str(oc_html.resolve()) for e in rec.watch_tasks.values()))

        # F2/E3/E5: Legacy OpenCode session (pretool without posttool_html) opens a matching save,
        # and does not mistake another terminal's save for a failed edit.
        oc_fail_html = reports / 'oc-fail.html'
        oc_fail_html.write_text('<html><body>original</body></html>', encoding='utf-8')
        tc.assertIsNone(auto_watch_mod.pretool_snapshot(
            {'cwd': str(repo), 'session_id': 's-oc-old', 'tool_name': 'Edit',
             'tool_input': {'file_path': str(oc_fail_html), 'old_string': 'ABSENT', 'new_string': 'changed'}},
            env=hook_env,
        ))
        # E3: Empty oldString is rejected by OpenCode, so pretool must not predict an append.
        tc.assertIsNone(auto_watch_mod.pretool_snapshot(
            {'cwd': str(repo), 'session_id': 's-oc-old', 'tool_name': 'Edit',
             'tool_input': {'file_path': str(oc_fail_html), 'old_string': '', 'new_string': '<!-- ready -->'}},
            env=hook_env,
        ))
        r = _run_hook({'cwd': str(repo), 'session_id': 's-oc-old', 'tool_name': 'Edit',
                       'tool_input': {'file_path': str(oc_fail_html), 'old_string': 'ABSENT', 'new_string': 'changed'}},
                      hook_env, script=installed['oc_launcher'], args=('pretool',))
        tc.assertEqual(r.returncode, 0, r.stderr)
        oc_fail_html.write_text('<html><body>other-terminal</body></html>', encoding='utf-8')
        tc.assertFalse(any(e.path == str(oc_fail_html.resolve()) for e in rec.watch_tasks.values()))
        tc.assertEqual(auto_watch_mod.wait_snapshot(
            {'base_url': url, 'reports_dirs': [str(reports)],
             'paths': {str(oc_fail_html): {'before': None, 'sha256s': ['0' * 64]}}},
            env=hook_env, timeout=0.15, poll_sec=0.05,
        ), 0)
        tc.assertFalse(any(e.path == str(oc_fail_html.resolve()) for e in rec.watch_tasks.values()))

        # E7/E9/E10: Write preserves an existing UTF-8 BOM, Add File appends a final newline (including after a blank '+' line),
        # Update File allows a context-only hunk alongside a real change, deletes whole lines cleanly, and replaces a line
        # with a blank line ('+') rather than deleting it.
        oc_bom_html = reports / 'oc-bom.html'
        oc_bom_html.write_bytes(b'\xef\xbb\xbf<div>stub</div>')
        oc_nl_html = reports / 'oc-nl.html'
        oc_blank_html = reports / 'oc-blank.html'
        oc_ctx_html = reports / 'oc-ctx.html'
        oc_ctx_html.write_text('<html><body>draft</body></html>\n', encoding='utf-8')
        oc_del_html = reports / 'oc-del.html'
        oc_del_html.write_text('<html>\n<!-- remove -->\n</html>\n', encoding='utf-8')
        oc_del_eof_html = reports / 'oc-del-eof.html'
        oc_del_eof_html.write_text('<html>\n</html>\n<!-- remove -->', encoding='utf-8')
        oc_blank_repl_html = reports / 'oc-blank-repl.html'
        oc_blank_repl_html.write_text('<html>\n<!-- remove -->\n</html>\n', encoding='utf-8')
        # E10: Blank replacement at EOF on a file without a trailing newline must match OpenCode 2.x's extra newline.
        oc_blank_eof_html = reports / 'oc-blank-eof.html'
        oc_blank_eof_html.write_bytes(b'<html></html>\n<!-- remove -->')
        # Insert-only hunks (Edit or MultiEdit) on a file without a trailing newline must not accept an extra '\n'.
        oc_insert_no_nl = reports / 'oc-insert-no-nl.html'
        oc_insert_no_nl.write_bytes(b'<html></html>')
        ins_expected = hashlib.sha256(b'<html></html>\n<!-- added -->\n').hexdigest()
        ins_extra_nl = hashlib.sha256(b'<html></html>\n<!-- added -->\n\n').hexdigest()
        for patch_body in (
            '*** Begin Patch\n*** Update File: reports/oc-insert-no-nl.html\n@@\n+<!-- added -->\n+\n*** End Patch\n',
            (
                '*** Begin Patch\n*** Update File: reports/oc-insert-no-nl.html\n'
                '@@\n <html></html>\n@@\n+<!-- added -->\n+\n*** End Patch\n'
            ),
        ):
            digests = auto_watch_mod._expected_html_hashes(
                'patch', {'patchText': patch_body}, str(repo), hook_env,
            ).get(str(oc_insert_no_nl.resolve()), [])
            tc.assertIn(ins_expected, digests)
            tc.assertNotIn(ins_extra_nl, digests)
        eof_then_ins_digests = auto_watch_mod._expected_html_hashes(
            'patch',
            {'patchText': (
                '*** Begin Patch\n*** Update File: reports/oc-blank-eof.html\n'
                '@@\n-<!-- remove -->\n+\n@@\n+<!-- added -->\n+\n*** End Patch\n'
            )},
            str(repo),
            hook_env,
        ).get(str(oc_blank_eof_html.resolve()), [])
        tc.assertIn(ins_expected, eof_then_ins_digests)
        tc.assertNotIn(ins_extra_nl, eof_then_ins_digests)
        # E1: Replacing the last line without a trailing newline with nonblank + blank line must match '\n\n'.
        eof_repl_expected = hashlib.sha256(b'<html></html>\n<!-- new -->\n\n').hexdigest()
        for patch_body in (
            (
                '*** Begin Patch\n*** Update File: reports/oc-blank-eof.html\n'
                '@@\n-<!-- remove -->\n+<!-- new -->\n+\n*** End Patch\n'
            ),
            (
                '*** Begin Patch\n*** Update File: reports/oc-blank-eof.html\n'
                '@@\n <html></html>\n@@\n-<!-- remove -->\n+<!-- new -->\n+\n*** End Patch\n'
            ),
        ):
            eof_repl_digests = auto_watch_mod._expected_html_hashes(
                'patch', {'patchText': patch_body}, str(repo), hook_env,
            ).get(str(oc_blank_eof_html.resolve()), [])
            tc.assertIn(eof_repl_expected, eof_repl_digests)
        # E2: Partial-line replacement at EOF without a trailing newline must not add an extra '\n'.
        oc_partial_eof = reports / 'oc-partial-eof.html'
        oc_partial_eof.write_bytes(b'<html></html>\ntext<!-- old -->')
        partial_eof_extra = hashlib.sha256(b'<html></html>\ntext<!-- new -->\n\n').hexdigest()
        for patch_body in (
            (
                '*** Begin Patch\n*** Update File: reports/oc-partial-eof.html\n'
                '@@\n-<!-- old -->\n+<!-- new -->\n+\n*** End Patch\n'
            ),
            (
                '*** Begin Patch\n*** Update File: reports/oc-partial-eof.html\n'
                '@@\n <html></html>\n@@\n-<!-- old -->\n+<!-- new -->\n+\n*** End Patch\n'
            ),
        ):
            partial_digests = auto_watch_mod._expected_html_hashes(
                'patch', {'patchText': patch_body}, str(repo), hook_env,
            ).get(str(oc_partial_eof.resolve()), [])
            tc.assertNotIn(partial_eof_extra, partial_digests)
        # E3: A leading UTF-8 BOM is preserved outside line matching for Update File EOF replacements (Edit and MultiEdit).
        oc_bom_eof = reports / 'oc-bom-eof.html'
        oc_bom_eof.write_bytes(b'\xef\xbb\xbf<html></html>')
        bom_eof_expected = hashlib.sha256(b'\xef\xbb\xbf<html><body>new</body></html>\n\n').hexdigest()
        for patch_body in (
            (
                '*** Begin Patch\n*** Update File: reports/oc-bom-eof.html\n'
                '@@\n-<html></html>\n+<html><body>new</body></html>\n+\n*** End Patch\n'
            ),
            (
                '*** Begin Patch\n*** Update File: reports/oc-bom-eof.html\n'
                '@@\n <html></html>\n@@\n-<html></html>\n+<html><body>new</body></html>\n+\n*** End Patch\n'
            ),
        ):
            bom_digests = auto_watch_mod._expected_html_hashes(
                'patch', {'patchText': patch_body}, str(repo), hook_env,
            ).get(str(oc_bom_eof.resolve()), [])
            tc.assertIn(bom_eof_expected, bom_digests)
        # E4: Deleting the last line of a file without a trailing newline must still match OpenCode's saved newline (Edit and MultiEdit).
        oc_del_blank_eof = reports / 'oc-del-blank-eof.html'
        oc_del_blank_eof.write_bytes(b'<html></html>\n\n<!-- remove -->')
        del_blank_eof_expected = hashlib.sha256(b'<html></html>\n\n').hexdigest()
        for patch_body in (
            '*** Begin Patch\n*** Update File: reports/oc-del-blank-eof.html\n@@\n-<!-- remove -->\n*** End Patch\n',
            (
                '*** Begin Patch\n*** Update File: reports/oc-del-blank-eof.html\n'
                '@@\n <html></html>\n@@\n-<!-- remove -->\n*** End Patch\n'
            ),
        ):
            del_digests = auto_watch_mod._expected_html_hashes(
                'patch', {'patchText': patch_body}, str(repo), hook_env,
            ).get(str(oc_del_blank_eof.resolve()), [])
            tc.assertIn(del_blank_eof_expected, del_digests)
        # E5: Replacing two of three consecutive identical lines must accept the unique nonoverlapping match (Edit and MultiEdit).
        oc_overlap = reports / 'oc-overlap.html'
        oc_overlap.write_bytes(b'<html></html>\n<!-- row -->\n<!-- row -->\n<!-- row -->\n')
        overlap_expected = hashlib.sha256(b'<html></html>\n<!-- a -->\n<!-- b -->\n<!-- row -->\n').hexdigest()
        for patch_body in (
            (
                '*** Begin Patch\n*** Update File: reports/oc-overlap.html\n'
                '@@\n-<!-- row -->\n-<!-- row -->\n+<!-- a -->\n+<!-- b -->\n*** End Patch\n'
            ),
            (
                '*** Begin Patch\n*** Update File: reports/oc-overlap.html\n'
                '@@\n <html></html>\n@@\n-<!-- row -->\n-<!-- row -->\n+<!-- a -->\n+<!-- b -->\n*** End Patch\n'
            ),
        ):
            overlap_digests = auto_watch_mod._expected_html_hashes(
                'patch', {'patchText': patch_body}, str(repo), hook_env,
            ).get(str(oc_overlap.resolve()), [])
            tc.assertIn(overlap_expected, overlap_digests)
        # E6: Replacing the first line after a leading UTF-8 BOM with a bare '+' stays rejected (Edit and MultiEdit).
        oc_bom_blank = reports / 'oc-bom-blank.html'
        oc_bom_blank.write_bytes(b'\xef\xbb\xbf<!-- old -->\n<html></html>\n')
        for patch_body in (
            '*** Begin Patch\n*** Update File: reports/oc-bom-blank.html\n@@\n-<!-- old -->\n+\n*** End Patch\n',
            (
                '*** Begin Patch\n*** Update File: reports/oc-bom-blank.html\n'
                '@@\n <html></html>\n@@\n-<!-- old -->\n+\n*** End Patch\n'
            ),
        ):
            tc.assertEqual(auto_watch_mod._expected_html_hashes(
                'patch', {'patchText': patch_body}, str(repo), hook_env,
            ).get(str(oc_bom_blank.resolve()), []), [])
        # E9/E10: Patch delete and blank-line replacement hunks match whole lines only, not a substring inside another line.
        oc_del_sub_html = reports / 'oc-del-sub.html'
        oc_del_sub_html.write_text('<html>\n<div><!-- remove --></div>\n</html>\n', encoding='utf-8')
        tc.assertIsNone(auto_watch_mod.pretool_snapshot(
            {'cwd': str(repo), 'session_id': 's-oc-old', 'tool_name': 'patch',
             'tool_input': {'patchText': '*** Begin Patch\n*** Update File: reports/oc-del-sub.html\n@@\n-<!-- remove -->\n*** End Patch\n'}},
            env=hook_env,
        ))
        tc.assertIsNone(auto_watch_mod.pretool_snapshot(
            {'cwd': str(repo), 'session_id': 's-oc-old', 'tool_name': 'patch',
             'tool_input': {'patchText': '*** Begin Patch\n*** Update File: reports/oc-del-sub.html\n@@\n-<!-- remove -->\n+\n*** End Patch\n'}},
            env=hook_env,
        ))
        opened_events = {
            p.resolve().as_uri(): threading.Event()
            for p in (oc_bom_html, oc_nl_html, oc_blank_html, oc_ctx_html, oc_del_html, oc_del_eof_html,
                      oc_blank_repl_html, oc_blank_eof_html)
        }

        def on_e7(event):
            if event.get('action') == 'navigate' and event.get('url') in opened_events:
                opened_events[event['url']].set()

        rec.viewer_listeners.add(on_e7)
        try:
            r = _run_hook({'cwd': str(repo), 'session_id': 's-oc-old', 'tool_name': 'Write',
                           'tool_input': {'file_path': str(oc_bom_html), 'content': '<html><body>bom</body></html>'}},
                          hook_env, script=installed['oc_launcher'], args=('pretool',))
            tc.assertEqual(r.returncode, 0, r.stderr)
            oc_bom_html.write_bytes(b'\xef\xbb\xbf<html><body>bom</body></html>')
            tc.assertTrue(opened_events[oc_bom_html.resolve().as_uri()].wait(5),
                          'legacy OpenCode Write missed BOM-preserved save')

            one_line_patch = '*** Begin Patch\n*** Add File: reports/oc-nl.html\n+<html><body>nl</body></html>\n*** End Patch\n'
            r = _run_hook({'cwd': str(repo), 'session_id': 's-oc-old', 'tool_name': 'patch',
                           'tool_input': {'patchText': one_line_patch}},
                          hook_env, script=installed['oc_launcher'], args=('pretool',))
            tc.assertEqual(r.returncode, 0, r.stderr)
            oc_nl_html.write_text('<html><body>nl</body></html>\n', encoding='utf-8')
            tc.assertTrue(opened_events[oc_nl_html.resolve().as_uri()].wait(5),
                          'legacy OpenCode Add File patch missed trailing-newline save')

            blank_end_patch = (
                '*** Begin Patch\n*** Add File: reports/oc-blank.html\n'
                '+<html><body>draft</body></html>\n+\n*** End Patch\n'
            )
            r = _run_hook({'cwd': str(repo), 'session_id': 's-oc-old', 'tool_name': 'patch',
                           'tool_input': {'patchText': blank_end_patch}},
                          hook_env, script=installed['oc_launcher'], args=('pretool',))
            tc.assertEqual(r.returncode, 0, r.stderr)
            oc_blank_html.write_text('<html><body>draft</body></html>\n\n', encoding='utf-8')
            tc.assertTrue(opened_events[oc_blank_html.resolve().as_uri()].wait(5),
                          'legacy OpenCode Add File patch ending with a blank line missed preview')

            ctx_only_patch = (
                '*** Begin Patch\n*** Update File: reports/oc-ctx.html\n'
                '@@\n <html><body>draft</body></html>\n@@\n-draft\n+ready\n*** End Patch\n'
            )
            r = _run_hook({'cwd': str(repo), 'session_id': 's-oc-old', 'tool_name': 'patch',
                           'tool_input': {'patchText': ctx_only_patch}},
                          hook_env, script=installed['oc_launcher'], args=('pretool',))
            tc.assertEqual(r.returncode, 0, r.stderr)
            oc_ctx_html.write_text('<html><body>ready</body></html>\n', encoding='utf-8')
            tc.assertTrue(opened_events[oc_ctx_html.resolve().as_uri()].wait(5),
                          'legacy OpenCode patch with context-only hunk missed preview')

            del_line_patch = (
                '*** Begin Patch\n*** Update File: reports/oc-del.html\n'
                '@@\n-<!-- remove -->\n*** End Patch\n'
            )
            r = _run_hook({'cwd': str(repo), 'session_id': 's-oc-old', 'tool_name': 'patch',
                           'tool_input': {'patchText': del_line_patch}},
                          hook_env, script=installed['oc_launcher'], args=('pretool',))
            tc.assertEqual(r.returncode, 0, r.stderr)
            oc_del_html.write_text('<html>\n</html>\n', encoding='utf-8')
            tc.assertTrue(opened_events[oc_del_html.resolve().as_uri()].wait(5),
                          'legacy OpenCode patch deleting a line missed preview')

            del_eof_patch = (
                '*** Begin Patch\n*** Update File: reports/oc-del-eof.html\n'
                '@@\n-<!-- remove -->\n*** End Patch\n'
            )
            r = _run_hook({'cwd': str(repo), 'session_id': 's-oc-old', 'tool_name': 'patch',
                           'tool_input': {'patchText': del_eof_patch}},
                          hook_env, script=installed['oc_launcher'], args=('pretool',))
            tc.assertEqual(r.returncode, 0, r.stderr)
            oc_del_eof_html.write_text('<html>\n</html>\n', encoding='utf-8')
            tc.assertTrue(opened_events[oc_del_eof_html.resolve().as_uri()].wait(5),
                          'legacy OpenCode patch deleting last line without trailing newline missed preview')

            blank_repl_patch = (
                '*** Begin Patch\n*** Update File: reports/oc-blank-repl.html\n'
                '@@\n-<!-- remove -->\n+\n*** End Patch\n'
            )
            r = _run_hook({'cwd': str(repo), 'session_id': 's-oc-old', 'tool_name': 'patch',
                           'tool_input': {'patchText': blank_repl_patch}},
                          hook_env, script=installed['oc_launcher'], args=('pretool',))
            tc.assertEqual(r.returncode, 0, r.stderr)
            oc_blank_repl_html.write_text('<html>\n\n</html>\n', encoding='utf-8')
            tc.assertTrue(opened_events[oc_blank_repl_html.resolve().as_uri()].wait(5),
                          'legacy OpenCode patch replacing a line with a blank line missed preview')

            blank_eof_patch = (
                '*** Begin Patch\n*** Update File: reports/oc-blank-eof.html\n'
                '@@\n-<!-- remove -->\n+\n*** End Patch\n'
            )
            r = _run_hook({'cwd': str(repo), 'session_id': 's-oc-old', 'tool_name': 'patch',
                           'tool_input': {'patchText': blank_eof_patch}},
                          hook_env, script=installed['oc_launcher'], args=('pretool',))
            tc.assertEqual(r.returncode, 0, r.stderr)
            oc_blank_eof_html.write_bytes(b'<html></html>\n\n')
            tc.assertTrue(opened_events[oc_blank_eof_html.resolve().as_uri()].wait(5),
                          'legacy OpenCode patch replacing last line without trailing newline with a blank line missed preview')
        finally:
            rec.viewer_listeners.remove(on_e7)

        # E8: Legacy OpenCode session still opens after the 10s fast poll expires (e.g. slow edit:ask approval)
        # via the state hook that the pre-#4927 plugin emits in execute.after, and cleans up on idle/stop.
        tmux_env = {**hook_env, 'TMUX': f'{base}/missing.sock,1,0', 'TMUX_PANE': '%9'}
        pending_root = h.runtime_dir / 'autowatch' / 'pending'
        oc_ask_html = reports / 'oc-ask.html'
        ask_payload = {
            'cwd': str(repo), 'session_id': 's-oc-ask', 'tool_use_id': 'call-ask-1', 'tool_name': 'Write',
            'tool_input': {'file_path': str(oc_ask_html), 'content': '<html><body>approved-late</body></html>'},
        }
        r = _run_hook(ask_payload, tmux_env, script=installed['oc_launcher'], args=('pretool',))
        tc.assertEqual(r.returncode, 0, r.stderr)
        ask_files = list(pending_root.rglob('*.json'))
        tc.assertEqual(len(ask_files), 1, 'pretool did not persist pending snapshot for legacy OpenCode session')
        ask_pf = ask_files[0]
        # Simulate permission.replied with a different request ID: snapshot must remain pending.
        r = _run_hook({'cwd': str(repo), 'state': 'working', 'session_id': 's-oc-ask', 'clearPrompt': 'opencode:perm-9'},
                      tmux_env, script=installed['oc_launcher'], args=('state',))
        tc.assertEqual(r.returncode, 0, r.stderr)
        tc.assertTrue(ask_pf.is_file())
        # Simulate the 10s fast watcher expiring before approval.
        ask_snap = json.loads(ask_pf.read_text(encoding='utf-8'))
        tc.assertEqual(auto_watch_mod.wait_snapshot({**ask_snap, 'pending_file': str(ask_pf)}, env=tmux_env,
                                                    timeout=0.05, poll_sec=0.02), 0)
        tc.assertTrue(ask_pf.is_file())
        # Owner approves after >10s (no background wait_snapshot running): state hook opens the save and cleans up.
        oc_late_html = reports / 'oc-late.html'
        late_payload = {
            'cwd': str(repo), 'session_id': 's-oc-ask', 'tool_use_id': 'call-late-1', 'tool_name': 'Write',
            'tool_input': {'file_path': str(oc_late_html), 'content': '<html><body>approved-late</body></html>'},
        }
        late_snap = auto_watch_mod.pretool_snapshot(late_payload, env=tmux_env)
        tc.assertIsNotNone(late_snap)
        late_pf = auto_watch_mod._save_pending_snapshot(late_snap, late_payload, tmux_env)
        tc.assertIsNotNone(late_pf)
        # Closing call-ask-1 removes only its own snapshot and leaves call-late-1 intact.
        r = _run_hook({'cwd': str(repo), 'state': 'working', 'session_id': 's-oc-ask', 'clearPrompt': 'opencode:call-ask-1'},
                      tmux_env, script=installed['oc_launcher'], args=('state',))
        tc.assertEqual(r.returncode, 0, r.stderr)
        tc.assertFalse(ask_pf.exists())
        tc.assertTrue(late_pf.is_file())
        oc_late_html.write_text('<html><body>approved-late</body></html>', encoding='utf-8')
        r = _run_hook({'cwd': str(repo), 'state': 'working', 'session_id': 's-oc-ask', 'clearPrompt': 'opencode:call-late-1'},
                      tmux_env, script=installed['oc_launcher'], args=('state',))
        tc.assertEqual(r.returncode, 0, r.stderr)
        tc.assertTrue(any(e.path == str(oc_late_html.resolve()) for e in rec.watch_tasks.values()),
                      'legacy OpenCode state hook did not open save approved after wait_snapshot timed out')
        tc.assertFalse(late_pf.exists())
        tc.assertFalse(pending_root.exists())
        # With no pending snapshot, state hook does not start Python.
        py_log.unlink(missing_ok=True)
        r = _run_hook({'cwd': str(repo), 'state': 'working', 'session_id': 's-oc-ask'},
                      tmux_env, script=installed['oc_launcher'], args=('state',))
        tc.assertEqual(r.returncode, 0, r.stderr)
        tc.assertFalse(py_log.exists(), 'Python ran for OpenCode state hook with no pending snapshot')
        # Denied permission: idle with stop=True drops the pending snapshot without opening a preview.
        oc_deny_html = reports / 'oc-deny.html'
        deny_payload = {
            'cwd': str(repo), 'session_id': 's-oc-ask', 'tool_use_id': 'call-deny-1', 'tool_name': 'Write',
            'tool_input': {'file_path': str(oc_deny_html), 'content': '<html><body>denied</body></html>'},
        }
        r = _run_hook(deny_payload, tmux_env, script=installed['oc_launcher'], args=('pretool',))
        tc.assertEqual(r.returncode, 0, r.stderr)
        deny_files = list(pending_root.rglob('*.json'))
        tc.assertEqual(len(deny_files), 1)
        deny_pf = deny_files[0]
        r = _run_hook({'cwd': str(repo), 'state': 'idle', 'stop': True, 'session_id': 's-oc-ask'},
                      tmux_env, script=installed['oc_launcher'], args=('state',))
        tc.assertEqual(r.returncode, 0, r.stderr)
        tc.assertFalse(deny_pf.exists())
        tc.assertFalse(pending_root.exists())
        tc.assertFalse(any(e.path == str(oc_deny_html.resolve()) for e in rec.watch_tasks.values()))

        # E11: Pending snapshot lock delegates to the engine's conveyor.pylib.locks.held() flock on pending.lock.
        from conveyor.pylib import locks as engine_locks
        aw_dir = h.runtime_dir / 'autowatch'
        lock_path = aw_dir / 'pending.lock'
        with (
            mock.patch.object(engine_locks, 'held', wraps=engine_locks.held) as spy_held,
            auto_watch_mod._pending_lock(aw_dir),
        ):
            tc.assertEqual(spy_held.call_args_list, [mock.call(lock_path)])
            with (
                tc.assertRaises(BlockingIOError),
                engine_locks.held(lock_path, wait=False),
            ):
                pass
        with engine_locks.held(lock_path, wait=False):
            pass

        # F1: Pending snapshot writes delegate to login_common.write_private_json (mode 0600),
        # including when CB_BROWSER_STATE_DIR is relative.
        from conveyor.pylib import login_common as engine_login_common
        tc.assertFalse(hasattr(auto_watch_mod._pending, 'write_json_private'))
        f1_html = reports / 'f1-private.html'
        f1_payload = {
            'cwd': str(repo), 'session_id': 's-oc-f1', 'tool_use_id': 'call-f1-1', 'tool_name': 'Write',
            'tool_input': {'file_path': str(f1_html), 'content': '<html><body>f1</body></html>'},
        }
        f1_snap = auto_watch_mod.pretool_snapshot(f1_payload, env=tmux_env)
        tc.assertIsNotNone(f1_snap)
        with mock.patch.object(
            engine_login_common, 'write_private_json', wraps=engine_login_common.write_private_json
        ) as spy_write:
            f1_pf = auto_watch_mod._save_pending_snapshot(f1_snap, f1_payload, tmux_env)
        tc.assertIsNotNone(f1_pf)
        tc.assertEqual(spy_write.call_count, 1)
        tc.assertEqual(stat.S_IMODE(f1_pf.stat().st_mode), 0o600)
        f1_pf.unlink(missing_ok=True)
        auto_watch_mod._cleanup_pending_dirs(aw_dir, f1_pf.parent)

        first_key = next(iter(f1_snap['paths']))
        other_key = str(reports / 'f1-other.html')
        rel_snap = {
            **f1_snap,
            'paths': {
                first_key: f1_snap['paths'][first_key],
                other_key: {'before': None, 'sha256s': ['0' * 64]},
            },
        }
        old_cwd = os.getcwd()
        with tempfile.TemporaryDirectory() as rel_td:
            rel_base = Path(os.path.realpath(rel_td))
            (rel_base / '.browser-state').mkdir(mode=0o700)
            rel_env = {**tmux_env, 'CB_BROWSER_STATE_DIR': '.browser-state'}
            shared_child = rel_base / 'shared' / 'child'
            shared_rt = rel_base / 'shared' / 'browser-state'
            shared_child.mkdir(parents=True, mode=0o700)
            shared_rt.mkdir(parents=True, mode=0o700)
            (rel_base / 'link').symlink_to(shared_child)
            link_env = {**tmux_env, 'CB_BROWSER_STATE_DIR': 'link/../browser-state'}
            os.chdir(rel_base)
            try:
                rel_pf = auto_watch_mod._save_pending_snapshot(rel_snap, f1_payload, rel_env)
                tc.assertIsNotNone(rel_pf)
                tc.assertFalse(rel_pf.is_absolute())
                tc.assertEqual(stat.S_IMODE(rel_pf.stat().st_mode), 0o600)
                auto_watch_mod._update_pending_file(str(rel_pf), [first_key], rel_env)
                tc.assertEqual(set(json.loads(rel_pf.read_text(encoding='utf-8'))['paths']), {other_key})
                tc.assertEqual(stat.S_IMODE(rel_pf.stat().st_mode), 0o600)
                # E1: symlink/.. in CB_BROWSER_STATE_DIR must write and update under shared/browser-state,
                # not the lexically collapsed cwd/browser-state path.
                link_pf = auto_watch_mod._save_pending_snapshot(rel_snap, f1_payload, link_env)
                tc.assertIsNotNone(link_pf)
                tc.assertEqual(list(shared_rt.rglob('*.json')), [link_pf.resolve()])
                tc.assertFalse((rel_base / 'browser-state').exists())
                tc.assertEqual(stat.S_IMODE(link_pf.stat().st_mode), 0o600)
                auto_watch_mod._update_pending_file(str(link_pf), [first_key], link_env)
                shared_files = list(shared_rt.rglob('*.json'))
                tc.assertEqual(shared_files, [link_pf.resolve()])
                tc.assertEqual(set(json.loads(shared_files[0].read_text(encoding='utf-8'))['paths']), {other_key})
                tc.assertFalse((rel_base / 'browser-state').exists())
                tc.assertEqual(stat.S_IMODE(shared_files[0].stat().st_mode), 0o600)
            finally:
                os.chdir(old_cwd)

        # E8 (subagent): Legacy OpenCode emits state only for top-level sessions. A subagent snapshot stays
        # pending across parent working/clearPrompt and idle/stop events while its process is alive, opens once
        # the file matches on a parent state event, and is cleaned up when its process is gone.
        oc_sub_html = reports / 'oc-sub.html'
        sub_payload = {
            'cwd': str(repo), 'session_id': 's-oc-sub', 'tool_use_id': 'call-sub-1',
            'session_pid': os.getpid(), 'tool_name': 'Write',
            'tool_input': {'file_path': str(oc_sub_html), 'content': '<html><body>sub-late</body></html>'},
        }
        sub_snap = auto_watch_mod.pretool_snapshot(sub_payload, env=tmux_env)
        tc.assertIsNotNone(sub_snap)
        sub_pf = auto_watch_mod._save_pending_snapshot(sub_snap, sub_payload, tmux_env)
        tc.assertIsNotNone(sub_pf)
        r = _run_hook({'cwd': str(repo), 'state': 'working', 'session_id': 's-oc-parent', 'clearPrompt': 'opencode:call-sub-1'},
                      tmux_env, script=installed['oc_launcher'], args=('state',))
        tc.assertEqual(r.returncode, 0, r.stderr)
        tc.assertTrue(sub_pf.is_file())
        r = _run_hook({'cwd': str(repo), 'state': 'idle', 'stop': True, 'session_id': 's-oc-parent'},
                      tmux_env, script=installed['oc_launcher'], args=('state',))
        tc.assertEqual(r.returncode, 0, r.stderr)
        tc.assertTrue(sub_pf.is_file())
        oc_sub_html.write_text('<html><body>sub-late</body></html>', encoding='utf-8')
        r = _run_hook({'cwd': str(repo), 'state': 'working', 'session_id': 's-oc-parent'},
                      tmux_env, script=installed['oc_launcher'], args=('state',))
        tc.assertEqual(r.returncode, 0, r.stderr)
        tc.assertTrue(any(e.path == str(oc_sub_html.resolve()) for e in rec.watch_tasks.values()),
                      'legacy OpenCode parent state event did not open subagent save approved after wait_snapshot timed out')
        tc.assertFalse(sub_pf.exists())
        tc.assertFalse(pending_root.exists())

        oc_dead_html = reports / 'oc-dead.html'
        dead_payload = {
            'cwd': str(repo), 'session_id': 's-oc-dead', 'tool_use_id': 'call-dead-1',
            'session_pid': os.getpid(), 'tool_name': 'Write',
            'tool_input': {'file_path': str(oc_dead_html), 'content': '<html><body>dead</body></html>'},
        }
        # Simulate PID reuse: capture a past start time, write matching HTML, then check against live os.getpid().
        with mock.patch.object(auto_watch_mod._pending.procs, 'started', return_value='Mon Jan  1 00:00:00 1999'):
            dead_snap = auto_watch_mod.pretool_snapshot(dead_payload, env=tmux_env)
        tc.assertIsNotNone(dead_snap)
        dead_pf = auto_watch_mod._save_pending_snapshot(dead_snap, dead_payload, tmux_env)
        tc.assertIsNotNone(dead_pf)
        oc_dead_html.write_text('<html><body>dead</body></html>', encoding='utf-8')
        # E2: detached wait_snapshot must drop the snapshot without opening a tab while it is still polling.
        tc.assertEqual(auto_watch_mod.wait_snapshot(
            {**dead_snap, 'pending_file': str(dead_pf)}, env=tmux_env, timeout=0.5, poll_sec=0.01,
        ), 0)
        tc.assertFalse(dead_pf.exists())
        tc.assertFalse(pending_root.exists())
        tc.assertFalse(any(e.path == str(oc_dead_html.resolve()) for e in rec.watch_tasks.values()))
        # E1: startup check_pending_snapshots must also drop a snapshot whose owner PID was reused.
        dead_pf = auto_watch_mod._save_pending_snapshot(dead_snap, dead_payload, tmux_env)
        tc.assertIsNotNone(dead_pf)
        tc.assertEqual(auto_watch_mod.check_pending_snapshots(
            {'cwd': str(repo), 'state': 'working', 'session_id': 's-oc-parent', 'start': True},
            env=tmux_env,
        ), 0)
        tc.assertFalse(dead_pf.exists())
        tc.assertFalse(pending_root.exists())
        tc.assertFalse(any(e.path == str(oc_dead_html.resolve()) for e in rec.watch_tasks.values()))

        oc_legacy_html = reports / 'oc-legacy.html'
        legacy_opened = threading.Event()
        legacy_uri = oc_legacy_html.resolve().as_uri()

        def on_legacy(event):
            if event.get('action') == 'navigate' and event.get('url') == legacy_uri:
                legacy_opened.set()

        rec.viewer_listeners.add(on_legacy)
        try:
            r = _run_hook({'cwd': str(repo), 'session_id': 's-oc-old', 'tool_name': 'Write',
                           'tool_input': {'file_path': str(oc_legacy_html), 'content': '<html><body>legacy</body></html>'}},
                          hook_env, script=installed['oc_launcher'], args=('pretool',))
            tc.assertEqual(r.returncode, 0, r.stderr)
            oc_legacy_html.write_text('<html><body>legacy</body></html>', encoding='utf-8')
            tc.assertTrue(legacy_opened.wait(5), 'legacy OpenCode pretool watcher did not open first save')
        finally:
            rec.viewer_listeners.remove(on_legacy)
        tc.assertTrue(any(e.path == str(oc_legacy_html.resolve()) for e in rec.watch_tasks.values()))

        agy_html = reports / 'agy-sub.html'
        agy_html.write_text('<html><body>agy sub</body></html>', encoding='utf-8')
        r = _run_hook({
            'cwd': str(repo),
            'conversationId': 'sub-conv-1',
            'parentConversationId': 'parent-conv-1',
            'toolCall': {'id': 'tc-1', 'name': 'write_file', 'args': {'Path': str(agy_html), 'Content': '<html><body>agy sub</body></html>'}},
        }, hook_env, command=str(installed['agy_cmd']))
        tc.assertEqual(r.returncode, 0, r.stderr)
        tc.assertTrue(any(e.path == str(agy_html.resolve()) for e in rec.watch_tasks.values()))

        # E1: Ending the terminal and reserving a new terminal on the same port starts with fresh mockup history.
        reused_port = rec.port
        h.call_async(h.daemon.release('ct-auto'))
        with mock.patch.object(h.daemon, 'port_min', reused_port), mock.patch.object(h.daemon, 'port_max', reused_port):
            new_res = h.call_async(h.daemon.reserve('ct-auto-2', 'app-repo', tmux_socket='/tmp/ct.sock', tmux_pane='%10'))
        tc.assertEqual(new_res['port'], reused_port)
        r = _run_hook({'cwd': str(repo), 'session_id': 's-new', 'tool_name': 'Write',
                       'tool_input': {'file_path': str(partial)}}, hook_env)
        tc.assertEqual((r.returncode, r.stdout), (0, ''))
        new_rec = h.daemon.terminals['ct-auto-2']
        tc.assertTrue(any(e.path == str(partial.resolve()) for e in new_rec.watch_tasks.values()))

        # D6: Card session and no-browser session run no check and show no error.
        card_html = reports / 'card.html'
        card_html.write_text('<html><body>card</body></html>', encoding='utf-8')
        card_env = dict(hook_env, CONVEYOR_CARD='c-123')
        py_log.unlink(missing_ok=True)
        r = _run_hook({'cwd': str(repo), 'session_id': 's1', 'tool_name': 'Write',
                       'tool_input': {'file_path': str(card_html)}}, card_env)
        tc.assertEqual((r.returncode, r.stdout, r.stderr), (0, '', ''))
        tc.assertFalse(py_log.exists(), 'Python ran inside a card session')
        tc.assertFalse(any(e.path == str(card_html.resolve()) for e in new_rec.watch_tasks.values()))

        nobrowser_env = dict(hook_env)
        nobrowser_env.pop('CB_BROWSER_URL', None)
        nobrowser_env.pop('TMUX_PANE', None)
        r = _run_hook({'cwd': str(repo), 'session_id': 's1', 'tool_name': 'Write',
                       'tool_input': {'file_path': str(card_html)}}, nobrowser_env)
        tc.assertEqual((r.returncode, r.stdout, r.stderr), (0, '', ''))
        tc.assertFalse(py_log.exists(), 'Python ran with no browser env')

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
            r = _run_hook({'cwd': str(repo), 'session_id': 's1', 'tool_name': 'Bash',
                           'tool_input': {'command': 'echo hi > reports/card.html'}}, nobin_env)
            tc.assertEqual((r.returncode, r.stdout, r.stderr), (0, '', ''))
            tc.assertFalse(find_log.exists(), 'find ran on a host without a browser')
            tc.assertFalse(py_log.exists(), 'Python ran on a host without a browser')
            tc.assertFalse((nobin_h.runtime_dir / 'autowatch').exists())
            # E1: Same check with CB_BROWSER_URL unset (Board reserves by sessionId with no tmux_pane).
            spy_tmux = spy_bin / 'tmux'
            spy_tmux.write_text('#!/usr/bin/env bash\necho ct-nobin\n', encoding='utf-8')
            spy_tmux.chmod(0o755)
            nobin_tmux_env = {k: v for k, v in nobin_env.items() if k != 'CB_BROWSER_URL'}
            nobin_tmux_env.update({'TMUX_PANE': '%12', 'CONVEYOR_TERM_SOCKET': '/tmp/ct-nobin.sock'})
            r = _run_hook({'cwd': str(repo), 'session_id': 's1', 'tool_name': 'Bash',
                           'tool_input': {'command': 'echo hi > reports/card.html'}}, nobin_tmux_env)
            tc.assertEqual((r.returncode, r.stdout, r.stderr), (0, '', ''))
            tc.assertFalse(find_log.exists(), 'find ran on a browserless tmux terminal without CB_BROWSER_URL')
            tc.assertFalse(py_log.exists(), 'Python ran on a browserless tmux terminal without CB_BROWSER_URL')
            tc.assertFalse((nobin_h.runtime_dir / 'autowatch').exists())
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
            r = _run_hook({'cwd': str(repo), 'session_id': 's1', 'tool_name': 'Bash',
                           'tool_input': {'command': 'echo hi > reports/card.html'}}, nobin_env)
            tc.assertEqual((r.returncode, r.stdout, r.stderr), (0, '', ''))
            logs = list(nobin_h.runtime_dir.glob('*.log'))
            tc.assertEqual(len(logs), 1)
            tc.assertIn('CB_BROWSER_BIN', logs[0].read_text(encoding='utf-8'))

        # Once a browser becomes available later, auto-watch can open that same file.
        nobin_h.daemon._launcher = orig_launcher
        st, opened = cli_mod._http_call(nobin_res['cdpUrl'], 'POST', '/cb/v1/watch',
                                        {'path': str(card_html), 'auto': True})
        tc.assertEqual(st, 200)
        tc.assertTrue(opened['watching'])

# SPDX-License-Identifier: Apache-2.0
"""Tests for automatic HTML mockup watching and <details> state preservation on reload."""
from __future__ import annotations

import asyncio
import json
import os
import subprocess
import tempfile
import threading
import time
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[3]
AUTO_WATCH_SH = ROOT / 'conveyor' / 'browser' / 'auto-watch.sh'
CODEX_HOOK_SH = ROOT / 'hooks' / 'codex-hook.sh'
AGY_HOOK_SH = ROOT / 'hooks' / 'agy-hook.sh'
OPENCODE_HOOK_SH = ROOT / 'hooks' / 'opencode-hook.sh'
HOOKS_JSON = ROOT / 'hooks' / 'hooks.json'


def _git(cwd: Path, *args: str) -> None:
    subprocess.run(
        ['git', '-C', str(cwd), '-c', 'user.email=test@example.com', '-c', 'user.name=Test', *args],
        check=True,
        capture_output=True,
    )


def _run_hook(payload: dict, env: dict[str, str], *, script: Path = AUTO_WATCH_SH, args: tuple[str, ...] = ()) -> subprocess.CompletedProcess:
    return subprocess.run(
        ['bash', str(script), *args],
        input=json.dumps(payload),
        env=env,
        capture_output=True,
        text=True,
        timeout=15,
        check=False,
    )


def assert_auto_watch_and_details(tc, daemon_mod, cli_mod, harness_cls) -> None:
    # Bug caught (#4927): mockups did not auto-open from PostToolUse hooks, closed/unwatched tabs reopened,
    # and reloads lost open/closed <details> state or scrolled before expanding <details>.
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
        (repo / '.gitignore').write_text('dist/\n', encoding='utf-8')
        _git(repo, 'add', 'tracked.html', '.gitignore', '.conveyor/project.json')
        _git(repo, 'commit', '-q', '-m', 'init')

        # E9: Verify Claude Code's installed hooks.json registers auto-watch.sh under PostToolUse.
        hooks_cfg = json.loads(HOOKS_JSON.read_text(encoding='utf-8'))
        post_cmds = [h.get('command', '') for g in hooks_cfg['hooks']['PostToolUse'] for h in g.get('hooks', [])]
        tc.assertTrue(any('conveyor/browser/auto-watch.sh' in c for c in post_cmds))

        # 1. Tracked page and ignored build output outside reports never open.
        dist_dir = repo / 'dist'
        dist_dir.mkdir()
        build_html = dist_dir / 'index.html'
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
        hook_env = dict(os.environ)
        hook_env.update({
            'HOME': str(fake_home),
            'XDG_DATA_HOME': str(fake_home / 'data'),
            'XDG_STATE_HOME': str(fake_home / 'state'),
            'CB_BROWSER_URL': url,
            'CB_BROWSER_STATE_DIR': str(h.runtime_dir),
            'CONVEYOR_MAIN': str(repo),
            'PATH': str(spy_bin) + os.pathsep + hook_env.get('PATH', ''),
        })
        hook_env.pop('CONVEYOR_CARD', None)
        hook_env.pop('TMUX_PANE', None)
        hook_env.pop('TMUX', None)
        hook_env.pop('ANTIGRAVITY_ROOT_CONVERSATION_ID', None)

        # No Python runs for read tool, non-HTML file tool, or Markdown/patch mentioning .html in content (E8).
        for tool, ti in (('Read', {'file_path': str(reports / 'partial.html')}),
                         ('Write', {'file_path': str(repo / 'app.py')}),
                         ('Write', {'file_path': str(reports / 'notes.md'), 'content': 'See [m](reports/mockup.html)'}),
                         ('patch', {'patchText': '*** Begin Patch\n*** Update File: reports/notes.md\n@@\n+See mockup.html\n*** End Patch\n'})):
            r = _run_hook({'cwd': str(repo), 'session_id': 's1', 'tool_name': tool, 'tool_input': ti}, hook_env)
            tc.assertEqual((r.returncode, r.stdout), (0, ''))
        tc.assertFalse(py_log.exists(), 'Python ran for a read, non-HTML, or Markdown mention of .html')

        # Tracked, ignored build output, and partial file do not open.
        for fp in (repo / 'tracked.html', build_html, partial):
            r = _run_hook({'cwd': str(repo), 'session_id': 's1', 'tool_name': 'Write', 'tool_input': {'file_path': str(fp)}}, hook_env)
            tc.assertEqual((r.returncode, r.stdout), (0, ''))
        tc.assertEqual(h.launch_count, 0)

        # First complete save of partial.html opens it (proves partial wasn't marked seen).
        partial.write_text('<html><body><details><summary>A</summary>x</details><details open><summary>B</summary>y</details></body></html>', encoding='utf-8')
        r = _run_hook({'cwd': str(repo), 'session_id': 's1', 'tool_name': 'Write', 'tool_input': {'file_path': str(partial)}}, hook_env)
        tc.assertEqual((r.returncode, r.stdout), (0, ''))
        tc.assertEqual(len(rec.watch_tasks), 1)
        tid = next(iter(rec.watch_tasks))
        tc.assertEqual(rec.watch_tasks[tid].path, str(partial.resolve()))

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
        tc.assertFalse(rec.watch_tasks)
        status, skipped = cli_mod._http_call(url, 'POST', '/cb/v1/watch', {'path': str(partial), 'auto': True})
        tc.assertEqual(status, 200)
        tc.assertTrue(skipped['skipped'])
        tc.assertEqual(skipped['reason'], 'already-auto-watched')
        tc.assertFalse(rec.watch_tasks)

        status, manual = cli_mod._http_call(url, 'POST', '/cb/v1/watch', {'path': str(partial)})
        tc.assertEqual(status, 200)
        tc.assertTrue(manual['watching'])
        tc.assertEqual(len(rec.watch_tasks), 1)
        # Auto-watch skips already-watched file without reloading.
        fake.commands.clear()
        status, already = cli_mod._http_call(url, 'POST', '/cb/v1/watch', {'path': str(partial), 'auto': True})
        tc.assertEqual(status, 200)
        tc.assertEqual(already['reason'], 'already-watched')
        tc.assertNotIn(('Page.reload', {'ignoreCache': True}, f'S-{manual["targetId"]}'), fake.commands)

        # E3: Two concurrent auto-watch requests for one file send Target.createTarget exactly once.
        race_html = reports / 'race.html'
        race_html.write_text('<html><body>race</body></html>', encoding='utf-8')
        entered = asyncio.Event()
        release_tab = asyncio.Event()
        orig_new_tab = rec.ctrl.new_tab

        async def paused_new_tab(target_url):
            entered.set()
            await release_tab.wait()
            return await orig_new_tab(target_url)

        async def run_race():
            _, w1 = watch_mod.prepare(rec, 'POST', '/cb/v1/watch', {'path': str(race_html), 'auto': True})
            _, w2 = watch_mod.prepare(rec, 'POST', '/cb/v1/watch', {'path': str(race_html), 'auto': True})
            with mock.patch.object(rec.ctrl, 'new_tab', paused_new_tab):
                t1 = asyncio.create_task(watch_mod.start(rec, w1))
                await entered.wait()
                t2 = asyncio.create_task(watch_mod.start(rec, w2))
                await asyncio.sleep(0)
                release_tab.set()
                return await asyncio.gather(t1, t2)

        fake.commands.clear()
        r1, r2 = h.call_async(run_race())
        creates = [c for c in fake.commands if c[0] == 'Target.createTarget']
        tc.assertEqual(len(creates), 1, f'expected 1 Target.createTarget, got {len(creates)}')
        tc.assertEqual(sum(1 for r in (r1, r2) if r.get('watching') and not r.get('skipped')), 1)
        tc.assertEqual(sum(1 for r in (r1, r2) if r.get('reason') == 'already-watched'), 1)

        # E4: Ignored build output under reports/research/ (where .gitignore is '*') does not open,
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

        # E9: Installed hook handoffs for Codex, OpenCode (with screen.mjs patch parsing, E6), and Antigravity subagent.
        codex_html = reports / 'codex.html'
        codex_html.write_text('<html><body>codex</body></html>', encoding='utf-8')
        patch_text = '*** Begin Patch\n*** Add File: reports/codex.html\n+<html><body>codex</body></html>\n*** End Patch\n'
        r = _run_hook({'cwd': str(repo), 'session_id': 's-codex', 'tool_name': 'apply_patch',
                       'tool_input': {'input': patch_text}}, hook_env,
                      script=CODEX_HOOK_SH, args=('PostToolUse',))
        tc.assertEqual(r.returncode, 0)
        tc.assertTrue(any(e.path == str(codex_html.resolve()) for e in rec.watch_tasks.values()))

        oc_html = reports / 'opencode.html'
        oc_html.write_text('<html><body>oc</body></html>', encoding='utf-8')
        oc_patch = '<<EOF\n*** Begin Patch\n*** Add File: reports/opencode.html\n+<html><body>oc</body></html>\n*** End Patch\nEOF\n'
        r = _run_hook({'cwd': str(repo), 'session_id': 's-oc', 'tool_name': 'patch',
                       'tool_input': {'patchText': oc_patch}}, hook_env,
                      script=OPENCODE_HOOK_SH, args=('posttool',))
        tc.assertEqual(r.returncode, 0)
        tc.assertTrue(any(e.path == str(oc_html.resolve()) for e in rec.watch_tasks.values()))

        agy_html = reports / 'agy-sub.html'
        agy_html.write_text('<html><body>agy sub</body></html>', encoding='utf-8')
        r = _run_hook({
            'cwd': str(repo),
            'conversationId': 'sub-conv-1',
            'parentConversationId': 'parent-conv-1',
            'toolCall': {'id': 'tc-1', 'name': 'write_file', 'args': {'Path': str(agy_html), 'Content': '<html><body>agy sub</body></html>'}},
        }, hook_env, script=AGY_HOOK_SH, args=('PostToolUse',))
        tc.assertEqual(r.returncode, 0)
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

        # E7: Real daemon with no browser binary installed returns hasBrowser=False and never records the file as seen.
        nobin_h = harness_cls(tc)
        orig_launcher = nobin_h.daemon._launcher
        nobin_h.daemon._launcher = daemon_mod._launch.launch_browser
        nobin_res = nobin_h.call_async(nobin_h.daemon.reserve('ct-nobin', 'app-repo'))
        nobin_rec = nobin_h.daemon.terminals['ct-nobin']
        with mock.patch.object(daemon_mod._launch, 'discover_browser', return_value=None):
            st_code, st_info = cli_mod._http_call(nobin_res['cdpUrl'], 'GET', '/cb/v1/status')
            tc.assertEqual(st_code, 200)
            tc.assertFalse(st_info['hasBrowser'])
            st, data = cli_mod._http_call(nobin_res['cdpUrl'], 'POST', '/cb/v1/watch',
                                          {'path': str(card_html), 'auto': True})
            tc.assertEqual((st, data), (200, {'skipped': True, 'reason': 'no-browser', 'watching': False}))
            tc.assertFalse(nobin_rec.auto_watched)
            tc.assertEqual(nobin_rec.last_error, '')
        # Once a browser becomes available later, auto-watch can open that same file.
        nobin_h.daemon._launcher = orig_launcher
        st, opened = cli_mod._http_call(nobin_res['cdpUrl'], 'POST', '/cb/v1/watch',
                                        {'path': str(card_html), 'auto': True})
        tc.assertEqual(st, 200)
        tc.assertTrue(opened['watching'])

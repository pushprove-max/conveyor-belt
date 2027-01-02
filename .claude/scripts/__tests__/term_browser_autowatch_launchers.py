# SPDX-License-Identifier: Apache-2.0
"""Launcher and hook-runner helpers shared by automatic HTML mockup watching tests."""
from __future__ import annotations

import json
import os
import subprocess
import sys
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[3]
AUTO_WATCH_SH = ROOT / 'conveyor' / 'browser' / 'auto-watch.sh'
HOOKS_JSON = ROOT / 'hooks' / 'hooks.json'
TEST_PIN = 'a' * 40


def _git(cwd: Path, *args: str) -> None:
    subprocess.run(
        ['git', '-C', str(cwd), '-c', 'user.email=test@example.com', '-c', 'user.name=Test', *args],
        check=True,
        capture_output=True,
    )


def _run_hook(payload: dict, env: dict[str, str], *, script: Path = AUTO_WATCH_SH,
              args: tuple[str, ...] = (), command: str | None = None) -> subprocess.CompletedProcess:
    cmd = ['bash', '-c', command] if command is not None else ['bash', str(script), *args]
    return subprocess.run(
        cmd,
        input=json.dumps(payload),
        env=env,
        capture_output=True,
        text=True,
        timeout=15,
        check=False,
    )


def _install_launchers(fake_home: Path, repo: Path) -> dict[str, object]:
    """Install pinned engine symlink and real Codex/OpenCode/Antigravity launchers into fake_home."""
    data_home = fake_home / 'data'
    versions = data_home / 'conveyor' / 'versions'
    versions.mkdir(parents=True, exist_ok=True)
    pin_link = versions / TEST_PIN
    if not pin_link.exists():
        pin_link.symlink_to(ROOT)
    (repo / '.conveyor' / 'project.json').write_text(
        json.dumps({'plugin': {'commit': TEST_PIN}}) + '\n', encoding='utf-8',
    )
    codex_home = fake_home / 'codex'
    codex_home.mkdir(exist_ok=True)
    codex_hooks = codex_home / 'hooks.json'
    agy_hooks = fake_home / 'agy' / 'hooks.json'
    oc_plugins = fake_home / 'opencode' / 'plugins'
    conveyor_dir = str(ROOT / 'conveyor')
    added_path = False
    if conveyor_dir not in sys.path:
        sys.path.insert(0, conveyor_dir)
        added_path = True
    try:
        from pylib.foreman import common as foreman_common
        from pylib.foreman import main as foreman_main
        install_env = {
            'HOME': str(fake_home),
            'XDG_DATA_HOME': str(data_home),
            'CODEX_HOME': str(codex_home),
            'CONVEYOR_CODEX_HOOKS': str(codex_hooks),
            'CONVEYOR_AGY_HOOKS': str(agy_hooks),
        }
        with mock.patch.dict(os.environ, install_env, clear=False), \
                mock.patch.object(foreman_common, 'CODE', str(ROOT / 'conveyor')):
            if not foreman_main._codex_hooks():
                raise AssertionError('_codex_hooks failed')
            if not foreman_main._agy_hooks(str(fake_home)):
                raise AssertionError('_agy_hooks failed')
            if not foreman_main.install_opencode_plugin(str(oc_plugins)):
                raise AssertionError('install_opencode_plugin failed')
    finally:
        if added_path:
            sys.path.remove(conveyor_dir)
    codex_cfg = json.loads(codex_hooks.read_text(encoding='utf-8'))
    codex_cmd = codex_cfg['hooks']['PostToolUse'][0]['hooks'][0]['command']
    agy_cfg = json.loads(agy_hooks.read_text(encoding='utf-8'))
    agy_cmd = agy_cfg['conveyor']['PostToolUse'][0]['hooks'][0]['command']
    return {
        'codex_cmd': codex_cmd,
        'agy_cmd': agy_cmd,
        'oc_plugin': oc_plugins / 'conveyor-foreman.js',
        'oc_launcher': data_home / 'conveyor' / 'opencode-hook.sh',
    }


def _run_opencode_plugin_after(plugin_path: Path, cwd: Path, tool: str, call_input: dict,
                               env: dict[str, str]) -> subprocess.CompletedProcess:
    script = (
        'import { pathToFileURL } from "node:url";'
        'const mod = await import(pathToFileURL(process.argv[1]).href);'
        'const hooks = {};'
        'const ac = new AbortController();'
        'await mod.default.setup({'
        '  location: { directory: process.argv[2] },'
        '  signal: ac.signal,'
        '  session: { hook() {} },'
        '  tool: { hook(n, fn) { hooks[n] = fn } },'
        '  event: { async *subscribe() {} },'
        '});'
        'await hooks["execute.after"]({ sessionID: "s-oc", callID: "c1", tool: process.argv[3],'
        '  input: JSON.parse(process.argv[4]), output: "ok" });'
        'ac.abort();'
    )
    return subprocess.run(
        ['node', '--input-type=module', '-e', script, str(plugin_path), str(cwd), tool, json.dumps(call_input)],
        env=env,
        capture_output=True,
        text=True,
        timeout=15,
        check=False,
    )

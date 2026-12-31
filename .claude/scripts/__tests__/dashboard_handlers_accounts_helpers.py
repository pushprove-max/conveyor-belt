# SPDX-License-Identifier: Apache-2.0
"""Shared fake-CLI, mocked-SSH, and fake-PTY helpers for dashboard-handlers-accounts.test.py."""
import contextlib
import os
import subprocess
import sys


@contextlib.contextmanager
def conveyor_pylib(conv_dir):
    """Temporarily add conveyor/ to sys.path so tests import canonical pylib modules."""
    added = conv_dir not in sys.path
    if added:
        sys.path.insert(0, conv_dir)
    try:
        yield
    finally:
        if added:
            sys.path.remove(conv_dir)


def install_handoff_stubs(bin_dir):
    """Install fake ssh, claude, codex, agy, and opencode executables into bin_dir."""
    # stub: skips ssh flags/target and runs the remote command locally without network access.
    with open(os.path.join(bin_dir, 'ssh'), 'w', encoding='utf-8') as f:
        f.write(
            '#!/usr/bin/env bash\n'
            'while [ $# -gt 0 ]; do\n'
            '  case "$1" in\n'
            '    -o|-i|-p|-l|-F|-J|-S|-c|-E) shift 2 ;;\n'
            '    -*) shift ;;\n'
            '    *) shift; break ;;\n'
            '  esac\n'
            'done\n'
            'exec bash -c "$*"\n'
        )
    # stub: fake Claude CLI emitting OAuth URL, accepting stdin code once, writing .claude.json.
    with open(os.path.join(bin_dir, 'claude'), 'w', encoding='utf-8') as f:
        f.write(
            '#!/usr/bin/env python3\n'
            'import json, os, sys\n'
            'sys.stdout.write("https://claude.ai/oauth/authorize?s=handoffOk1\\n")\n'
            'sys.stdout.flush()\n'
            'code = sys.stdin.readline().strip()\n'
            'if code != "handoff-code": sys.exit(3)\n'
            'cfg = os.environ.get("CLAUDE_CONFIG_DIR", os.path.join(os.environ["HOME"], ".claude"))\n'
            'os.makedirs(cfg, mode=0o700, exist_ok=True)\n'
            'json.dump({"oauthAccount": {"emailAddress": "handoff-secret@example.com"}}, '
            'open(os.path.join(cfg, ".claude.json"), "w"))\n'
        )
    # stub: fake Codex CLI asserting empty staging dir and sleeping until cancel.
    with open(os.path.join(bin_dir, 'codex'), 'w', encoding='utf-8') as f:
        f.write(
            '#!/usr/bin/env python3\n'
            'import os, sys, time\n'
            'h = os.environ.get("CODEX_HOME", "")\n'
            'if not h or os.listdir(h): sys.exit(9)\n'
            'print("Open https://auth.openai.com/codex/device\\nEnter your one-time code: HNDX-4455", flush=True)\n'
            'time.sleep(30)\n'
        )
    # stub: fake Antigravity CLI emitting VALIDATION_REQUIRED.
    with open(os.path.join(bin_dir, 'agy'), 'w', encoding='utf-8') as f:
        f.write(
            '#!/usr/bin/env python3\n'
            'import sys\n'
            'print("VALIDATION_REQUIRED https://accounts.google.com/v3/signin/continue?'
            'sarp=1&scc=1&continue=https%3A%2F%2Fantigravity.google%2F", flush=True)\n'
            'sys.exit(1)\n'
        )
    # stub: fake OpenCode CLI waiting for cancel.
    with open(os.path.join(bin_dir, 'opencode'), 'w', encoding='utf-8') as f:
        f.write('#!/usr/bin/env python3\nimport sys, time\nprint("PTY_READY", flush=True)\ntime.sleep(30)\n')
    for name in ('ssh', 'claude', 'codex', 'agy', 'opencode'):
        os.chmod(os.path.join(bin_dir, name), 0o755)


def write_fake_pty_conveyor(conv_dir):
    """Write a fake conveyor/conveyor.sh recording argv and pgid:pid while streaming split OSC52."""
    os.makedirs(conv_dir, exist_ok=True)
    fake_conv = os.path.join(conv_dir, 'conveyor.sh')
    with open(fake_conv, 'w', encoding='utf-8') as f:
        f.write(
            '#!/usr/bin/env bash\n'
            'exec python3 - "$PIDF" "$ARGVF" "$@" <<\'PY\'\n'
            'import json, os, signal, subprocess, sys, time\n'
            'pidf, argvf = sys.argv[1], sys.argv[2]\n'
            'args = sys.argv[3:]\n'
            'with open(argvf, "w") as f: json.dump(args, f)\n'
            'if args[:2] == ["login", "cancel"]:\n'
            '    print(json.dumps({"ok": True, "job": None}))\n'
            '    sys.exit(0)\n'
            'p = subprocess.Popen(["sleep", "30"])\n'
            'with open(pidf, "w") as f: f.write(f"{os.getpgrp()}:{p.pid}")\n'
            'def stop(*_): p.terminate(); sys.exit(143)\n'
            'signal.signal(signal.SIGTERM, stop)\n'
            'sys.stdout.write("A\\x1b]52;c;")\n'
            'sys.stdout.flush()\n'
            'time.sleep(0.05)\n'
            'sys.stdout.write("c2VjcmV0\\x07B\\n")\n'
            'sys.stdout.flush()\n'
            'time.sleep(30)\n'
            'PY\n'
        )
    os.chmod(fake_conv, 0o755)
    return fake_conv


def run_shell_presetdiff(conv_dir, host, rec, preset):
    """Run lib/preset.sh presetdiff() as a Board member (CONVEYOR_PRESET_MEMBER=1) and return parsed JSON."""
    import json
    script = (
        f'CODE={conv_dir!r} HOST={host!r} CONVEYOR_PRESET_MEMBER=1; '
        'suitetag() { echo t; }; presetmissing() { :; }; acctdir() { echo /tmp; }; '
        'ctl() { printf "%s\\n" "$REC"; }; '
        'source "$CODE/lib/preset.sh" >/dev/null 2>&1; '
        'presetdiff "$REC" "$PRESET"'
    )
    out = subprocess.run(
        ['bash', '-c', script], check=True, capture_output=True, text=True,
        env={**os.environ, 'REC': json.dumps(rec), 'PRESET': json.dumps(preset),
             'SOLOBAD': 'solo', 'TESTSKIPBAD': 'skip', 'PRESETSOLO': '',
             'SUITEKEEP': 'def suitekeep($o): .;'},
    )
    return json.loads(out.stdout)

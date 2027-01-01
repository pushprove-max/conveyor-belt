# SPDX-License-Identifier: Apache-2.0
"""Fast lane compact settings in the project and in the expected tmux launch."""
import os
import subprocess

import dashboard_handlers as dh


def check_lane_restart_files(case):
    # The Board caches both the Fast lane launcher and its compact rules until restart.
    svc = os.path.join(dh.SCRIPTS, 'dashboard_service.sh')
    res = subprocess.run(['bash', '-c', 'source "$1" && printf "%s\\n" "${RESTART_FILES[@]}"', '_', svc],
                         capture_output=True, text=True, check=False)
    case.assertEqual(res.returncode, 0, res.stderr)
    files = set(res.stdout.splitlines())
    case.assertIn('.claude/scripts/dashboard_server_term_lane.py', files)
    case.assertIn('conveyor/pylib/compact.py', files)


def smaller_project_window(worktree):
    # Only --settings overrides the project's smaller window on a direct Fast start.
    dh.write(os.path.join(worktree, '.claude', 'settings.json'),
             '{"env":{"CLAUDE_CODE_AUTO_COMPACT_WINDOW":"200000"}}')


def default_window_command(cli, command):
    if cli == 'claude':
        return command + """ --settings '{"env":{"CLAUDE_CODE_AUTO_COMPACT_WINDOW":"400000"}}'"""
    if cli == 'codex':
        return command + ' -c model_auto_compact_token_limit=240000'
    if cli == 'antigravity':
        return command.replace(' agy ', ' env -u AGY_CLI_AUTO_COMPACT_OVERRIDE agy ', 1)
    return command

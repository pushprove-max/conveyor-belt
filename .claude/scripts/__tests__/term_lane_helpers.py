# SPDX-License-Identifier: Apache-2.0
import os
import subprocess

import dashboard_handlers as dh
from dashboard_handlers import ds
from term_lane_compact import default_window_command

LANE_UNSET_ENV = (
    'CONVEYOR_FOREMAN',
    'CONVEYOR_FOREMAN_DIR',
    'CONVEYOR_FOREMAN_TAKEOVER',
    'CONVEYOR_FOREMAN_LAUNCH',
    'CONVEYOR_CARD',
)


def lane_env_args(main_real):
    args = ['env']
    for name in LANE_UNSET_ENV:
        args.extend(['-u', name])
    args.append(f'CONVEYOR_MAIN={main_real}')
    return args


def write_fake_login_shell(path, profile_expr, rewrite_path=''):
    """Write a hermetic POSIX shell stub simulating `-l -c` profile sourcing without reading host /etc profiles."""
    dh.write(
        path,
        '#!/bin/sh\n'
        'mode=""\n'
        'cmd=""\n'
        'while [ "$#" -gt 0 ]; do\n'
        '  case "$1" in\n'
        '    -l) mode=login; shift ;;\n'
        '    -c) cmd="$2"; shift 2 ;;\n'
        '    *) shift ;;\n'
        '  esac\n'
        'done\n'
        'if [ "$mode" = login ]; then\n'
        f'{rewrite_path}'
        f'  [ -r {profile_expr} ] && . {profile_expr}\n'
        'fi\n'
        'exec /bin/sh -c "$cmd"\n',
        mode=0o755,
    )


def wrap_lane_cmd(cmd):
    return ds.term_prepend_path_cmd(os.path.join(ds.PLUGIN_ROOT, 'bin'), cmd)


def engine_env(env_prefix, cli):
    """The environment of the engine's own part of a start: a Claude Code start gets the Board's project too, for the
    plugin check (#4777)."""
    return f'{env_prefix} CONVEYOR_BOARD_MAIN={ds.board_main()}' if cli == 'claude' else env_prefix


def checked_fast_cmd(env_prefix, cli, command):
    command = default_window_command(cli, command)
    engine = os.path.join(ds.PLUGIN_ROOT, 'conveyor', 'conveyor.sh')
    return wrap_lane_cmd(
        f'{engine_env(env_prefix, cli)} bash {engine} lane fast check --cli {cli} || '
        f'{{ echo "Press Enter to close."; read -r reply; exit 1; }}; exec {command}'
    )


def init_main_repo(path):
    os.makedirs(path, exist_ok=True)
    subprocess.run(['git', 'init', '-q', '-b', 'main', path], check=True)
    subprocess.run(['git', '-C', path, 'config', 'user.name', 'test'], check=True)
    subprocess.run(['git', '-C', path, 'config', 'user.email', 'test@example.com'], check=True)
    dh.write(os.path.join(path, 'README.md'), 'base\n')
    dh.write(os.path.join(path, '.conveyor', 'project.json'), '{}')
    subprocess.run(['git', '-C', path, 'add', '.'], check=True)
    subprocess.run(['git', '-C', path, 'commit', '-qm', 'base'], check=True)
    return path


def add_worktree(main_repo, wt_path, branch, detach=False):
    args = ['git', '-C', main_repo, 'worktree', 'add', '-q']
    if detach:
        args.extend(['--detach', wt_path, 'HEAD'])
    else:
        args.extend(['-b', branch, wt_path, 'main'])
    subprocess.run(args, check=True)
    return wt_path

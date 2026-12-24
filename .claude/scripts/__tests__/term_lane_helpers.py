# SPDX-License-Identifier: Apache-2.0
import os
import subprocess

import dashboard_handlers as dh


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

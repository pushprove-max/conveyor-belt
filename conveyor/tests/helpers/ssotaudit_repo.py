# SPDX-License-Identifier: Apache-2.0
"""Shared git repository fixture helpers for SSOT audit unit tests."""
import os
import subprocess

GIT_ENV = {
    **os.environ,
    'GIT_AUTHOR_NAME': 'Test',
    'GIT_AUTHOR_EMAIL': 'test@example.com',
    'GIT_COMMITTER_NAME': 'Test',
    'GIT_COMMITTER_EMAIL': 'test@example.com',
    'GIT_OPTIONAL_LOCKS': '0',
    'LC_ALL': 'C',
}


def git(repo, *args):
    r = subprocess.run(['git', '-C', repo, *args], capture_output=True, env=GIT_ENV, check=False)
    if r.returncode != 0:
        raise AssertionError(f'git {" ".join(args)} failed: {r.stderr.decode("utf-8", "replace")}')
    return r.stdout.decode('utf-8', 'replace').strip()


def init_repo(root):
    os.makedirs(root, exist_ok=True)
    git(root, 'init', '-q')
    git(root, 'config', 'core.autocrlf', 'false')


def write_files(root, mapping):
    for rel, content in mapping.items():
        full = os.path.join(root, rel)
        os.makedirs(os.path.dirname(full), exist_ok=True)
        mode = 'wb' if isinstance(content, bytes) else 'w'
        kw = {} if isinstance(content, bytes) else {'encoding': 'utf-8'}
        with open(full, mode, **kw) as fh:
            fh.write(content)


def commit_all(root, msg='commit'):
    git(root, 'add', '-A')
    git(root, 'commit', '-q', '--allow-empty', '-m', msg)
    return git(root, 'rev-parse', 'HEAD')

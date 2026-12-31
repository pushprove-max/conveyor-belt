# SPDX-License-Identifier: Apache-2.0
"""A stub CLI with a trust question and a scrolling `/` menu, for the tests of dashboard_server_term_command_menu.py."""
import os
import select
import shutil
import signal
import sys
import tempfile
import time
import unittest
from unittest import mock

import dashboard_handlers as dh
import dashboard_server_term_command_menu as _menu
from term_tmux_helpers import REAL_TMUX

# The wrapped text of the third row starts with a slash, as a command does.
STUB_MENU = [(f'cmd-{i}', f'Command number {i}') for i in range(11)]
STUB_MENU[2] = ('cmd-2', 'Works like /cmd-3 or /not-a-command does')
STUB_MENU.append(('cmd-99', 'Command number 99'))

# Shows 4 commands at a time, and Down on the last one goes to the first. When the marker first gets to the last one,
# the stub adds /cmd-99 above the rows in view. It writes each start, its HOME, its CLAUDE* variables, each Enter, and
# what Enter would run, to the file `log` beside it. The file `fail` there makes it end with that text in
# place of its composer.
_STUB = r'''
import os, sys, tty
here = os.path.dirname(os.path.abspath(__file__))
def beside(name):
    path = os.path.join(here, name)
    return open(path, encoding='utf-8').read() if os.path.exists(path) else ''
def log(text):
    with open(os.path.join(here, 'log'), 'a', encoding='utf-8') as f:
        f.write(text + '\n')
if sys.argv[1:] == ['--version']:
    log('version')
    print(beside('version'))
    sys.exit()
log('server ' + os.environ['TMUX'].split(',')[1])
log('home ' + os.environ['HOME'])
for key in os.environ:
    if key.startswith('CLAUDE'):
        log('env ' + key)
def draw(text):
    os.write(1, ('\x1b[2J\x1b[H' + text).encode())
def read_key():
    first = os.read(0, 1)
    return first + os.read(0, 2) if first == b'\x1b' else first
tty.setraw(0)
yes = False
while True:
    marks = (' ', '>') if yes else ('>', ' ')
    draw('Trust this folder?\r\n ' + os.getcwd() + '\r\n %s No, exit\r\n %s Yes, I trust this folder' % marks)
    pressed = read_key()
    if pressed == b'\r':
        log('enter on trust' if yes else 'enter on exit')
        if not yes:
            sys.exit()
        break
    if pressed in (b'\x1b[B', b'\x1b[A'):
        yes = not yes
if beside('fail'):
    draw(beside('fail'))
    sys.exit(1)
menu = [(i, 'Command number %d' % i) for i in range(11)]
menu[2] = (2, 'Works like /cmd-3 or\r\n' + ' ' * 12 + '/not-a-command does')
typed, at, top = '', 0, 0
while True:
    rows = ''
    if typed == '/':
        for row in range(top, top + 4):
            rows += '\r\n%s /%-8s %s' % ('>' if row == at else ' ', 'cmd-%d' % menu[row][0], menu[row][1])
    draw('Stub\r\n> ' + typed + '\r\n-----' + rows + '\x1b[2;%dH' % (3 + len(typed)))
    pressed = read_key()
    if pressed == b'\r':
        log('ran cmd-%d' % menu[at][0])
    elif pressed == b'\x1b[B':
        at = (at + 1) % len(menu)
        if at == 10 and len(menu) == 11:
            menu.insert(6, (99, 'Command number 99'))
            at = 11
        top = min(max(top, at - 3), at)
    elif pressed in (b'\x7f', b'\x08'):
        typed = typed[:-1]
    elif len(pressed) == 1:
        typed += pressed.decode()
'''


class MenuCliTestCase(unittest.TestCase):
    """Puts the stub `claude` and its interpreter on the PATH of the login shell alone, for the real reader in a real
    tmux server. The `claude` on the Board's own PATH is one that no session starts, and it fails."""

    def setUp(self):
        if not REAL_TMUX:
            self.skipTest('tmux not installed')
        dh.fresh()
        self.stub_dir = tempfile.mkdtemp(prefix='menu-cli.')
        self.addCleanup(shutil.rmtree, self.stub_dir, ignore_errors=True)
        self.addCleanup(shutil.rmtree, _menu._state_dir(), ignore_errors=True)
        self.cli = os.path.join(self.stub_dir, 'claude')
        self.install_stub('1.0.0')
        os.symlink(sys.executable, os.path.join(self.stub_dir, 'menu-python'))
        home, board_bin = os.path.join(self.stub_dir, 'home'), os.path.join(self.stub_dir, 'board-bin')
        os.makedirs(home)
        os.makedirs(board_bin)
        dh.write(os.path.join(home, '.profile'), f'PATH="{self.stub_dir}:$PATH"\nexport PATH\n')
        # stub: a CLI of another install, which the reader must not start
        dh.write(os.path.join(board_bin, 'claude'), '#!/bin/sh\necho "the wrong claude" >&2\nexit 1\n', mode=0o755)
        env = mock.patch.dict(os.environ, {
            'HOME': home, 'SHELL': '/bin/sh', 'CLAUDE_CONFIG_DIR': os.path.join(home, '.claude'),
            'PATH': board_bin + os.pathsep + os.environ['PATH'],
        })
        env.start()
        self.addCleanup(env.stop)

    def install_stub(self, version, note=''):
        """Write the stub's file, as an install or an update of a CLI does. A new `note` or version changes its size."""
        dh.write(self.cli, f'#!/usr/bin/env menu-python\n{_STUB}# {version}{note}\n', mode=0o755)
        self.write_stub_file('version', version)

    def write_stub_file(self, name, text):
        dh.write(os.path.join(self.stub_dir, name), text)

    def stub_log(self):
        with open(os.path.join(self.stub_dir, 'log'), encoding='utf-8') as f:
            return f.read().splitlines()

    def assert_server_gone(self, log):
        """The tmux server the stub ran in has ended. A real process gives no event to a process that is not its
        parent, so this polls its pid."""
        pid = int(next(line for line in log if line.startswith('server ')).split()[1])
        deadline = time.monotonic() + 5
        while time.monotonic() < deadline:
            try:
                os.kill(pid, 0)
            except ProcessLookupError:
                return
            select.select([], [], [], 0.01)
        os.kill(pid, signal.SIGKILL)
        self.fail(f'the tmux server {pid} of the menu read still ran')

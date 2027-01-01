# SPDX-License-Identifier: Apache-2.0
"""A fake CLI in a tmux pane, with an input box drawn as the real CLIs draw it, for the chat send tests."""
import shlex
import subprocess
import threading

RULE = '─' * 60
MARKS = {'claude': '❯\xa0', 'codex': '\x1b[1m›\x1b[0m ', 'antigravity': '\x1b[94m>\x1b[39m '}
OPENCODE_HINT = 'Ask anything… "yes"'
# Screens of Antigravity 1.6.7 and Codex 0.180.0 with a permission prompt in place of the input box. The message `yes`
# is in the conversation above it.
PROMPT_SCREENS = {
    'antigravity': f'{"─" * 40}\n> yes\n\n● Ran (ls)\n\nCommand\n{RULE}\nRun this command?\n> 1. Yes, run command\n  2. No, cancel\n',
    'codex': '› yes\n\n  Would you like to run the following command?\n\n› 1. Yes, proceed (y)\n  2. No (esc)\n',
}


def _ok_tmux(stdout):
    return subprocess.CompletedProcess(['tmux'], 0, stdout, '')


def pane_line(*, pane='%1', kind='lane-fast', repo='repo', cli='codex',
              agent_sid='s1', transcript='', fm_dir='', fm_cli='', fm_sid='',
              cwd='/tmp/repo', dead='0', owner='max', command='codex', pane_pid='33049'):
    return (
        f'{pane}\t{kind}\t{repo}\t{cli}\t{agent_sid}\t{transcript}\t'
        f'{fm_dir}\t{fm_cli}\t{fm_sid}\t{cwd}\t{dead}\t{owner}\t{command}\t{pane_pid}\n'
    )


class _FakeCli:
    """The tmux calls of one session whose CLI draws its input box as the real one does, and ignores some Enters.
    on_read(timeout) runs at each read of the input box."""

    def __init__(self, cli, *, ignore=0, folds=False):
        self.cli, self.ignore, self.folds = cli, ignore, folds
        self.said, self.box, self.buffer, self.calls = [], '', '', []
        self.pane, self.prompt, self.full_screen = '%1', '', None
        self.on_enter, self.on_read = lambda: None, lambda timeout: None
        self.stopped, self.stop_marked = '', threading.Event()

    def keys(self):
        return [a[-1] for a in self.calls if a[0] == 'send-keys']

    def count(self, command):
        return sum(a[0] == command for a in self.calls)

    def screen(self):
        if self.full_screen is not None:
            return self.full_screen
        shown = '[Pasted text #1 +7 lines]' if self.folds and self.box else self.box
        if self.cli == 'opencode':
            # OpenCode 2.7.0: the box has one text color, and the hint of an empty box another.
            rows = [f'{row:<40}' for row in shown.split('\n')] if shown else [
                f'\x1b[38;2;128;128;128m{OPENCODE_HINT}\x1b[38;2;255;255;255m{" " * (40 - len(OPENCODE_HINT))}']
            bar = '  \x1b[38;2;72;72;72m┃\x1b[38;2;255;255;255m\x1b[48;2;32;32;32m'
            said = [line for text in self.said for line in (bar, f'{bar}  {text}', bar, '')]
            return '\n'.join([*said, bar, *(f'{bar}  {row}\x1b[48;2;8;8;8mside bar' for row in rows), bar,
                              f'{bar}  Build · Model', f'  ╹{"▀" * 42}', '  /tmp/repo', ''])
        mark = MARKS[self.cli]
        rows = shown.replace('\n', '\n  ') if shown else '\x1b[2myes\x1b[0m'  # a faint suggestion equal to the message
        return '\n'.join([*(f'{mark}{text}\n' for text in self.said), RULE, f'{mark}{rows}', RULE, '  ? for shortcuts', ''])

    def __call__(self, *args, stdin=None, timeout=None):
        self.calls.append(args)
        if args[0] == 'display-message':
            line = pane_line(pane=self.pane, cli=self.cli, command=self.cli)
            return _ok_tmux(f'{line}{self.prompt or "idle"}\n' if ';' in args else line)
        if args[0] == 'capture-pane':
            if '-e' in args:
                self.on_read(timeout)
            return _ok_tmux(self.screen())
        if args[0] == 'set-option':
            self.stopped = args[-1]
            self.stop_marked.set()
        elif args[0] == 'if-shell':
            # #{!=:#{@conveyor_chat_stop},<id of the send>}
            if args[-2].split(',')[-1].rstrip('}') != self.stopped:
                return self(*shlex.split(args[-1]))
        elif args[0] == 'load-buffer':
            self.buffer = stdin
        elif args[0] == 'paste-buffer':
            self.box += self.buffer
        elif args[0] == 'send-keys' and args[-1] == 'Enter':
            if self.ignore > 0:
                self.ignore -= 1
            elif self.box:
                self.said.append(self.box)
                self.box = ''
            self.on_enter()
        return _ok_tmux('')

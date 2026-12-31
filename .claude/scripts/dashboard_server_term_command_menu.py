# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: reads a CLI's own slash commands from its `/` menu, for the Chat / Commands picker
# (dashboard_server_term_suggest.py). The CLI runs in a throwaway tmux server, in an empty folder of the Board's state.
# Enter is pressed only on the CLI's question to trust that folder, never on a command.
import json
import os
import re
import shlex
import shutil
import stat
import subprocess
import sys
import tempfile
import threading
import time
from concurrent.futures import Future
from typing import NamedTuple

import dashboard_server_base as _base
import dashboard_server_control as _control
from dashboard_term_state import _ANSI_RE, _sanitize_agent_text

MENU_READ_LIMIT = 90      # seconds for one whole read, from the CLI's start to the last row
MENU_LOGIN_LIMIT = 15      # seconds for one login shell that finds the CLI or runs `<cli> --version`
MENU_TMUX_LIMIT = 10       # seconds for one tmux command
MENU_POLL = 0.03           # seconds between two looks at the screen
MENU_QUIET = 0.6           # a screen with no change for this long is ready for a key
MENU_BUSY_LIMIT = 3.0      # an animated screen gets its key after this long
MENU_STEP_LIMIT = 1.0      # a Down that changes no row in this time moved nothing
MENU_MAX_ESCAPES = 3       # startup notices closed before the menu shows
MENU_SKIP_LINES = 6        # lines between the composer and the nearest command row (a border, a count, a wrapped text)
MENU_DESC_MAX = 400
MENU_WIDTH, MENU_HEIGHT = 250, 60
_EDGE = ' \t\xa0┃│'
CMD_NAME = r'[A-Za-z0-9][A-Za-z0-9._:-]{0,63}'  # a command's or a skill's name, also for the scan of their files
_ROW_RE = re.compile(rf'[\s┃│❯›>]*/(?P<name>{CMD_NAME})(?: [(\[<]\S.*?)?(?:\s{{2,}}(?P<desc>\S.*))?')
_CHOICE_RE = re.compile(r'\s*(?P<mark>[❯›>])?\s*(?:\d+[.)]\s*)?(?P<word>Yes|No)\b')
_TRUST_RE = re.compile(r'\btrust\b', re.IGNORECASE)
_ESC_RE = re.compile(r'\besc\b', re.IGNORECASE)
_NO_SERVER = ('no server running', 'error connecting', 'server exited', 'lost server')
_TMUX_BIN_SH = '. "$1" && term_tmux_bin'
_FOREMAN_START_CODE = (
    'import json, sys; '
    'sys.path.insert(0, sys.argv[1]); '
    'from pylib.foreman import client, common; '
    'common.FD = sys.argv[2]; '
    'print(json.dumps([client.command(sys.argv[4]), client.profile(sys.argv[3])]))'
)

_READS_LOCK = threading.Lock()
_READS = {}  # (cli, *_binary_mark) -> the Future of the read that runs now


def _refuse(text, code=502, reason='menu-read-failed'):
    import dashboard_server_term_grants as _grants
    return _grants._term_refuse(text, code, reason)


class _Screen(NamedTuple):
    lines: list   # plain text
    styled: list  # the same lines with their colors: some CLIs mark the selected row by color alone
    x: int
    y: int


def _content_col(line):
    return len(line) - len(line.lstrip(_EDGE))


def menu_rows(lines, cursor_y):
    """Find the block of command rows nearest above or below the composer's line (cursor_y).

    Returns ([(name, description)], first line, end line), or None when no menu shows. A line that starts in the
    description column or right of it continues the description of the row above it."""
    clean = [line.rstrip(_EDGE) for line in lines]
    rows = [_ROW_RE.fullmatch(line) for line in clean]
    reach = range(1, MENU_SKIP_LINES + 2)
    near = next((y for y in (*(cursor_y - i for i in reach), *(cursor_y + i for i in reach))
                 if 0 <= y < len(rows) and rows[y]), None)
    if near is None:
        return None
    col = rows[near].start('name')
    desc_col = min((m.start('desc') for m in rows if m and m.start('name') == col and m['desc']), default=None)

    def in_menu(y):
        if y == cursor_y or not 0 <= y < len(rows) or not clean[y]:
            return False
        if rows[y] and rows[y].start('name') == col:
            return True
        return desc_col is not None and _content_col(clean[y]) >= desc_col

    first, end = near, near + 1
    while in_menu(first - 1):
        first -= 1
    while in_menu(end):
        end += 1
    found = []
    for y in range(first, end):
        if rows[y] and rows[y].start('name') == col:
            found.append((rows[y]['name'], rows[y]['desc'] or ''))
        elif found:
            found[-1] = (found[-1][0], f'{found[-1][1]} {clean[y].strip(_EDGE)}')
    return found, first, end


def _trust_moves(lines, folder):
    """How far below the marked choice Yes is, on a question to trust this folder. None when no such question shows."""
    home = os.path.expanduser('~')
    names = [folder] + ([f'~{folder[len(home):]}'] if folder.startswith(home + os.sep) else [])
    if not any(map(_TRUST_RE.search, lines)) or not any(line.strip(_EDGE) in names for line in lines):
        return None
    choices = [m for m in map(_CHOICE_RE.match, lines) if m]
    yes = [i for i, m in enumerate(choices) if m['word'] == 'Yes']
    marked = [i for i, m in enumerate(choices) if m['mark']]
    if len(yes) != 1 or len(marked) != 1:
        return None
    return yes[0] - marked[0]


class _MenuPane:
    """One CLI in a tmux server of its own, on a socket no other session uses."""

    def __init__(self, tmux_bin, env, deadline):
        self.tmux_bin, self.env, self.deadline = tmux_bin, env, deadline
        self.sock_dir = tempfile.mkdtemp(prefix='cm.')  # 0700, and short: a socket path has a small size limit
        self.last = ''

    def tmux(self, *args):
        try:
            return subprocess.run(
                [self.tmux_bin, '-u', '-S', os.path.join(self.sock_dir, 's'), '-f', '/dev/null', *args],
                env=self.env, stdin=subprocess.DEVNULL, capture_output=True, text=True, encoding='utf-8',
                errors='replace', timeout=MENU_TMUX_LIMIT, check=False)
        except subprocess.TimeoutExpired:
            raise _refuse('tmux did not finish in time during the menu read', 504) from None
        except OSError as exc:
            raise _refuse(f'could not run tmux: {exc.strerror}') from None

    def must(self, *args):
        run = self.tmux(*args)
        if run.returncode != 0:
            raise _refuse(f'tmux failed during the menu read: {_sanitize_agent_text(run.stderr, max_bytes=200)}')
        return run.stdout

    def start(self, argv, folder):
        self.must('new-session', '-d', '-s', 'menu', '-x', str(MENU_WIDTH), '-y', str(MENU_HEIGHT), '-c', folder,
                  *argv, ';', 'set-option', '-g', 'remain-on-exit', 'on')

    def end(self):
        """End the tmux server and the CLI in it. Raises when the server could still run."""
        run = self.tmux('kill-server')
        if run.returncode != 0 and not any(text in run.stderr for text in _NO_SERVER):
            raise _refuse('could not end the tmux server of the menu read: '
                          f'{_sanitize_agent_text(run.stderr, max_bytes=200)}')
        shutil.rmtree(self.sock_dir)

    def key(self, name):
        self.must('send-keys', '-t', 'menu', name)

    def look(self):
        meta, _, body = self.must(
            'display-message', '-p', '-t', 'menu', '#{cursor_x} #{cursor_y} #{pane_dead}', ';',
            'capture-pane', '-p', '-e', '-t', 'menu').partition('\n')
        x, y, dead = meta.split()
        styled = body.split('\n')
        lines = [_ANSI_RE.sub('', line) for line in styled]
        if dead == '1':
            # tmux scrolls the screen up for its own notice of the end, so the CLI's last line can be above it.
            lines = self.must('capture-pane', '-p', '-S', '-', '-t', 'menu').split('\n')
        self.last = next((line for line in reversed(lines) if line.strip() and not line.startswith('Pane is dead')), '')
        if dead == '1':
            raise _refuse(f'the CLI ended before its menu was read{self.saw()}')
        if time.monotonic() > self.deadline:
            raise _refuse(f'the CLI did not show its whole menu in {MENU_READ_LIMIT} seconds{self.saw()}', 504)
        return _Screen(lines, styled, int(x), int(y))

    def saw(self):
        text = _sanitize_agent_text(self.last, max_bytes=200)
        return f'. Its last line: {text}' if text else ''

    def settled(self):
        """The screen once it is not empty and stays the same, or changes for too long to wait."""
        since = began = time.monotonic()
        seen = self.look()
        while True:
            time.sleep(MENU_POLL)
            now = self.look()
            at = time.monotonic()
            if now.lines != seen.lines:
                seen, since = now, at
            if any(line.strip() for line in now.lines) and (at - since >= MENU_QUIET or at - began >= MENU_BUSY_LIMIT):
                return now

    def open_menu(self, folder):
        """Bring the CLI from its start to an open `/` menu."""
        trusted, escapes, typed_at = False, 0, None
        while True:
            screen = self.settled()
            if menu_rows(screen.lines, screen.y):
                return
            moves = None if trusted else _trust_moves(screen.lines, folder)
            before_cursor = screen.lines[screen.y][:screen.x].rstrip()
            if moves is not None:
                trusted = moves == 0
                self.key('Enter' if trusted else 'Down' if moves > 0 else 'Up')
            elif before_cursor.endswith('//'):
                self.key('BSpace')  # a slow start took both keys
            elif typed_at is not None and escapes < MENU_MAX_ESCAPES and any(map(_ESC_RE.search, screen.lines)):
                escapes += 1
                typed_at = None
                self.key('Escape')  # a startup notice covers the composer
            elif not before_cursor.endswith('/') and (typed_at is None or time.monotonic() - typed_at > MENU_BUSY_LIMIT):
                typed_at = time.monotonic()
                self.key('/')

    def frame(self, before=None):
        """The menu's rows and their colored lines, once two looks agree. With `before`, waits for other lines than
        those, and returns them again when the key moved nothing."""
        limit = time.monotonic() + MENU_STEP_LIMIT
        last = None
        while True:
            screen = self.look()
            menu = menu_rows(screen.lines, screen.y)
            now = (menu[0], screen.styled[menu[1]:menu[2]]) if menu else None
            if now and now == last and (before is None or now[1] != before[1]):
                return now
            if time.monotonic() > limit:
                if now is None:
                    raise _refuse(f'the CLI closed its menu during the read{self.saw()}')
                if now == last:
                    return now
            last = now
            time.sleep(MENU_POLL)

    def walk(self):
        """Move down the open menu until a whole round shows no new row, or it does not move.
        Returns [(name, description)]."""
        found = {}
        repeats = stuck = 0
        now = self.frame()
        while True:
            fresh = False
            for name, desc in now[0]:
                fresh = fresh or name not in found
                # A row at the menu's edge can show only a part of its description.
                found[name] = max(found.get(name, ''), desc, key=len)
            repeats = 0 if fresh else repeats + 1
            # A CLI can add a row late, above the marker (Codex does so with /voice): only a whole round shows it.
            if repeats > len(found) or stuck == 3:
                return list(found.items())
            before = now
            self.key('Down')
            now = self.frame(before)
            stuck = stuck + 1 if now == before else 0


def _cli_env():
    """The Board's environment without the variables of a parent Claude or Conveyor session."""
    return {k: v for k, v in os.environ.items() if not k.startswith(('CLAUDE', 'CONVEYOR_', 'TMUX'))}


def _state_dir():
    return os.path.join(os.path.dirname(_base.AUTH), 'dashboard-cli-menu')


def _empty_folder(cli):
    folder = os.path.join(os.path.realpath(_state_dir()), cli)
    try:
        os.makedirs(folder, mode=0o700, exist_ok=True)
        empty = stat.S_ISDIR(os.lstat(folder).st_mode) and not os.listdir(folder)
    except OSError as exc:
        raise _refuse(f'could not use the folder for the menu read, {folder}: {exc.strerror}') from None
    if not empty:
        raise _refuse(f'the folder for the menu read must be an empty folder: {folder}')
    return folder


def _tmux_bin():
    script = os.path.join(_base.HERE, 'dashboard_term_service.sh')
    run = _control.run_script(['bash', '-c', _TMUX_BIN_SH, '_', script], MENU_TMUX_LIMIT)
    if run.returncode != 0:
        raise _refuse(f'could not find tmux for the menu read: {run.stderr.strip()}')
    return run.stdout.strip()


def _foreman_start(cli, binary, foreman_dir):
    """The argv and environment with which the Foreman of foreman_dir starts cli: its private profile has its own
    sign-in."""
    engine = os.path.join(_control.PLUGIN_ROOT, 'conveyor')
    run, line = _login_run(shlex.join([sys.executable, '-S', '-c', _FOREMAN_START_CODE, engine, foreman_dir, cli, binary]))
    if run.returncode != 0:
        why = _sanitize_agent_text((run.stderr.strip().splitlines() or [''])[-1], max_bytes=200)
        raise _refuse(f'could not open the private Foreman profile of {cli}: {why}')
    return json.loads(line)


def read_menu(cli, binary, foreman_dir=None):
    """Start the CLI, read its whole `/` menu and end it. Returns [(name, description)]. With foreman_dir, the CLI
    runs in the private profile of that Foreman."""
    folder = _empty_folder(cli)
    if foreman_dir:
        argv, env = _foreman_start(cli, binary, foreman_dir)
    else:
        argv, env = _login_argv(f'exec {shlex.quote(binary)}'), _cli_env()
    pane = _MenuPane(_tmux_bin(), env, time.monotonic() + MENU_READ_LIMIT)
    try:
        pane.start(argv, folder)
        pane.open_menu(folder)
        return [(name, _sanitize_agent_text(desc, max_bytes=MENU_DESC_MAX)) for name, desc in pane.walk()]
    finally:
        pane.end()


def _login_argv(command):
    """The argv that runs a sh command as the Board starts a session's CLI: with the PATH of the login shell, which can
    name another CLI than the Board's own PATH, or the only one."""
    import dashboard_server_term_create as _create
    return ['sh', '-c', _create.term_login_shell_run_sh(False), '_', command]


def _login_run(command, env=None, folder=None):
    """Run a sh command through the login shell that env names, with env as its environment (None: _cli_env()). The
    shell starts in folder (None: the Board's own). Returns the run and the last line it printed: a profile can print
    lines of its own before, and the last of them can have no newline, so `echo` ends it."""
    argv = _login_argv(f'echo; {command}')
    if folder is not None:
        argv = ['sh', '-c', 'cd -- "$1" && shift && exec "$@"', '_', folder, *argv]
    try:
        run = _control.run_script(argv, MENU_LOGIN_LIMIT, env=_cli_env() if env is None else env)
    except subprocess.TimeoutExpired:
        raise _refuse(f'the login shell did not finish `{command}` in {MENU_LOGIN_LIMIT} seconds', 504) from None
    except OSError as exc:
        raise _refuse(f'could not run `{command}`: {exc.strerror}') from None
    return run, (run.stdout.strip().splitlines() or [''])[-1]


def _cli_binary(cli):
    """The file that a new session of cli starts."""
    import dashboard_server_term_history as _history
    run, path = _login_run(f'command -v {_history._cli_binary(cli)}')
    if run.returncode != 0 or not os.path.isabs(path):
        said = _sanitize_agent_text(run.stderr, max_bytes=200)
        raise _refuse(f'your login shell did not find {cli} on its PATH{f". It printed: {said}" if said else ""}',
                      reason='cli-missing')
    return path


def _binary_mark(binary):
    """What changes when an update replaces the CLI's file. Reading it starts no process."""
    real = os.path.realpath(binary)
    st = os.stat(real)
    return [real, st.st_ino, st.st_size, st.st_mtime_ns, st.st_ctime_ns]


def _cli_version(binary):
    run, line = _login_run(shlex.join([binary, '--version']))
    version = _sanitize_agent_text(line, max_bytes=200)
    if run.returncode != 0 or not version:
        raise _refuse(f'could not read the version of {os.path.basename(binary)}: '
                      f'{_sanitize_agent_text(run.stderr, max_bytes=200) or "it printed none"}')
    return version


def _kept_path(cli):
    return os.path.join(_state_dir(), f'{cli}.json')


def _read_kept(cli):
    """The kept {version, path, binary, commands} of cli, or None when none are kept."""
    import dashboard_server_term_grants as _grants
    path = _kept_path(cli)
    try:
        kept = _grants._term_read_json_strict(path, {})
    except FileNotFoundError:
        return None
    except OSError as exc:
        raise _refuse(f'cannot read the kept commands of the CLI: {exc.strerror}', 500) from exc
    mark, commands = kept.get('binary'), kept.get('commands')
    # Only what _keep() writes: a whole _binary_mark(), and at least one command, as a menu read never finds none.
    if not (isinstance(kept.get('version'), str) and isinstance(kept.get('path'), str) and os.path.isabs(kept['path'])
            and isinstance(mark, list) and [type(part) for part in mark] == [str, int, int, int, int]
            and isinstance(commands, list) and commands
            and all(isinstance(row, list) and len(row) == 2 and all(isinstance(text, str) for text in row)
                    for row in commands)):
        raise _refuse(f'the saved command list of {cli} is damaged. Delete {path}, then try again', 500)
    return kept


def _keep(cli, version, path, mark, commands):
    import dashboard_server_term_grants as _grants
    try:
        _grants._term_write_json_atomic(
            _kept_path(cli), {'version': version, 'path': path, 'binary': mark, 'commands': commands})
    except OSError as exc:
        raise _refuse(f'could not keep the commands of the CLI: {exc.strerror}', 500) from exc


def kept_commands(cli):
    """The commands kept for the CLI, or [] when none are kept or the file at its path has changed since. Starts no
    process, as the typed / picker asks on each key."""
    kept = _read_kept(cli)
    try:
        return kept['commands'] if kept and kept['binary'] == _binary_mark(kept['path']) else []
    except FileNotFoundError:  # the CLI was removed or moved
        return []


def builtin_commands(cli, foreman_dir=None):
    """The CLI's own commands, [(name, description)]: the kept list of its present version, else one read of its menu,
    in the private profile of the Foreman of foreman_dir when it is given. The CLI starts only when its file is not the
    one of the kept list: first for its version, which only the CLI can tell, then for a new version's menu. Requests
    that come during a read wait for it and get its result or its error."""
    binary = _cli_binary(cli)
    mark = _binary_mark(binary)
    key = (cli, *mark)
    with _READS_LOCK:
        read = _READS.get(key)
        mine = read is None
        if mine:
            kept = _read_kept(cli)
            if kept and kept['binary'] == mark:
                if kept['path'] != binary:  # a login shell can link the same file at a new path (fnm does)
                    _keep(cli, kept['version'], binary, mark, kept['commands'])
                return kept['commands']
            read = _READS[key] = Future()
    if not mine:
        return read.result()
    try:
        version = _cli_version(binary)
        commands = kept['commands'] if kept and kept['version'] == version else read_menu(cli, binary, foreman_dir)
        _keep(cli, version, binary, mark, commands)
        read.set_result(commands)
        return commands
    except BaseException as exc:
        read.set_exception(exc)
        raise
    finally:
        with _READS_LOCK:
            del _READS[key]

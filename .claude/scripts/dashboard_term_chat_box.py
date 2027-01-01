# SPDX-License-Identifier: Apache-2.0
# Reads the input box of a CLI from its screen: is the text of a Chat message still in it, not submitted?
# dashboard_server_term_chat_io.py calls look() for a session of this machine. For a build host,
# dashboard_server_term_host_chat.py sends this file over SSH stdin (remote_script), so the read and the Enter that
# depends on it are one call. For that reason it uses the standard library and _ANSI_RE only.
import hashlib
import json
import re
import subprocess
import sys
import unicodedata

from dashboard_term_state import _ANSI_RE

# The character at the start of the input box, for the CLIs that draw the box between two rules.
RULED_BOX_MARKS = {'claude': '❯', 'codex': '›', 'antigravity': '>'}
RULE_MIN = 8
TAIL_CHARS = 60
# A paste longer than this, or of more than one line, can show as a placeholder ("[Pasted text #1 +7 lines]").
FOLD_MIN_CHARS = 100
# The pane option with the id of the send that Stop cancelled. tmux itself tests it in the command that presses Enter.
STOP_OPTION = '@conveyor_chat_stop'
# The numbers of a color or style change, in a match of _ANSI_RE.
_SGR_RE = re.compile(r'\x1b\[([0-9;:]*)m')
# A marked row of a list, such as a question's choices. A marked row that starts with `/` is a command menu.
_MARKED_ROW_RE = re.compile(r'\s*[❯›>]\s+(?!/)\S')
_OPENCODE_END_RE = re.compile(rf'\s*╹(▀{{{RULE_MIN},}})')
# OpenCode 2.7.0 draws the hint of its empty box in a color of its own, so a color change is right before it. The same
# words typed have the color of the box, which starts at the spaces before them.
_OPENCODE_HINT_RE = re.compile(r'(\x1b\[[0-9;:]*m)(Ask anything…[^\x1b\n]*)')


def _squeeze(text):
    """The text with no white space, as a box wraps and indents it."""
    return ''.join(text.split())


def wanted(text, *, is_image=False, box_id=''):
    """What the end of the box shows while `text`, the last paste of a message, is still in it. With `box_id`, from an
    earlier look(), only a box with the same content counts: the owner can have put another text in it since."""
    fold = 'Image' if is_image else 'Pasted' if '\n' in text.strip() or len(text) > FOLD_MIN_CHARS else ''
    return {'tail': _squeeze(text)[-TAIL_CHARS:], 'fold': fold, 'boxId': box_id}


def _faint_after(sgr, faint):
    codes = iter(sgr.split(';'))
    for code in codes:
        if code in ('38', '48', '58'):  # a color: its own numbers follow
            for _ in range(3 if next(codes, '') == '2' else 1):
                next(codes, '')
        elif code == '2':
            faint = True
        elif code in ('', '0', '22'):
            faint = False
    return faint


def _screen_lines(screen):
    """The lines of a `capture-pane -e` screen without faint text: the CLIs draw a suggestion in an empty box faint."""
    out, faint, at = [], False, 0
    for m in _ANSI_RE.finditer(screen):
        part = screen[at:m.start()]
        out.append('\n' * part.count('\n') if faint else part)
        at = m.end()
        sgr = _SGR_RE.fullmatch(m[0])
        if sgr:
            faint = _faint_after(sgr[1], faint)
    part = screen[at:]
    out.append('\n' * part.count('\n') if faint else part)
    return [line.rstrip() for line in ''.join(out).split('\n')]


def _is_rule(line):
    return line.startswith('──') and line.endswith('──') and line.count('─') >= RULE_MIN


def _ruled_box(lines, mark):
    """The text between the last two rules of the screen, or None when they are not an input box."""
    rules = [i for i, line in enumerate(lines) if _is_rule(line)]
    if len(rules) < 2:
        return None
    first, *more = lines[rules[-2] + 1:rules[-1]] or ['']
    if first[:1] != mark or first[1:2].strip() or any(line[:2].strip() for line in more):
        return None
    if any(map(_MARKED_ROW_RE.match, lines[rules[-1] + 1:])):
        return None  # a question is open below these rules
    return '\n'.join([first[1:], *more])


def _cut(text, cells):
    """The start of the text, up to this number of terminal cells."""
    for i, char in enumerate(text):
        cells -= 2 if unicodedata.east_asian_width(char) in 'WF' else 1
        if cells < 0:
            return text[:i]
    return text


def _opencode_box(lines):
    """The text beside the last bar that ends in a corner, without its last row (agent and model), or None."""
    ends = [(i, m) for i, m in enumerate(map(_OPENCODE_END_RE.match, lines)) if m]
    if not ends:
        return None
    end, corner = ends[-1]
    col, width = corner.start(1) - 1, len(corner[1])
    first = end
    while first > 0 and lines[first - 1][col:col + 1] == '┃':
        first -= 1
    rows = [_cut(line[col + 1:], width) for line in lines[first:end]]
    return '\n'.join(rows[:-1]) if len(rows) > 1 else None


def box_state(cli, screen, want):
    """(state, id of the box's content). The state is 'held' when the input box ends with the message's text, 'gone' when
    it does not, and 'none' when no box shows. The id is '' unless the state is 'held'."""
    if cli == 'opencode':
        # Spaces in place of the hint keep the columns to its right where they are.
        text = _opencode_box(_screen_lines(_OPENCODE_HINT_RE.sub(lambda m: m[1] + ' ' * len(m[2]), screen)))
    else:
        text = _ruled_box(_screen_lines(screen), RULED_BOX_MARKS[cli]) if cli in RULED_BOX_MARKS else None
    if text is None:
        return 'none', ''
    text = _squeeze(text)
    if text.endswith(want['tail']) or (
            want['fold'] and re.search(rf'\[{want["fold"]}[^\[\]]*\](?:#\d+)?$', text)):
        box_id = hashlib.sha256(text.encode('utf-8', 'replace')).hexdigest()
        if want['boxId'] in ('', box_id):
            return 'held', box_id
    return 'gone', ''


def stop_args(pane, send_id):
    """The tmux arguments with which Stop forbids each later Enter of this send."""
    return 'set-option', '-p', '-t', pane, STOP_OPTION, send_id


def look(run, pane, cli, want, *, press=''):
    """(state and id of box_state() of the pane now, error text). `press` is the id of a send: when the state is 'held',
    also sends Enter, unless Stop cancelled that send. `run` takes tmux arguments and returns a CompletedProcess."""
    shot = run('capture-pane', '-p', '-e', '-t', pane)
    if shot.returncode != 0:
        return 'none', '', f'could not read the terminal screen: {(shot.stderr or "").strip()}'
    state, box_id = box_state(cli, shot.stdout, want)
    if press and state == 'held':
        # One tmux command tests the option and sends the key, so a Stop during the read above still counts.
        sent = run('if-shell', '-F', '-t', pane, f'#{{!=:#{{{STOP_OPTION}}},{press}}}', f'send-keys -t {pane} Enter')
        if sent.returncode != 0:
            return 'none', '', f'could not send Enter: {(sent.stderr or "").strip()}'
    return state, box_id, ''


def remote_script(sock, pane, cli, want, *, press):
    """A Python program for SSH stdin that prints look() as JSON. Its one argument is the path of tmux. The message's
    text is in the program, as an argument would show in the host's process list."""
    with open(__file__, encoding='utf-8') as f:
        source = f.read()
    return (
        "import re, sys, types\n_m = types.ModuleType('dashboard_term_state')\n"
        f"_m._ANSI_RE = re.compile({_ANSI_RE.pattern!r})\nsys.modules['dashboard_term_state'] = _m\n"
        f'{source}\n_print_look({sock!r}, {pane!r}, {cli!r}, {want!r}, {press!r})\n'
    )


def _print_look(sock, pane, cli, want, press):
    def run(*args):
        # -u: without a UTF-8 locale, as over SSH, tmux can print `_` for each character of the box.
        return subprocess.run([sys.argv[1], '-u', '-N', '-S', sock, *args], stdin=subprocess.DEVNULL,
                              capture_output=True, encoding='utf-8', errors='replace', check=False)
    print(json.dumps(look(run, pane, cli, want, press=press)))

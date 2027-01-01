# SPDX-License-Identifier: Apache-2.0
# Reads the input box of a CLI from its screen: is the text of a Chat message still in it, not submitted?
# dashboard_server_term_chat_io.py calls look() for a session of this machine. For a build host,
# dashboard_server_term_host_chat.py sends this file over SSH stdin (remote_script), so the read and the Enter that
# depends on it are one call. For that reason it uses the standard library and _ANSI_RE only.
import hashlib
import itertools
import json
import os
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
# The cells at the right of a box that a CLI can leave empty when it wraps a row.
WRAP_MARGIN = 2
# In the id of a box: its text has a row end that can be a line break or a wrap.
UNKNOWN_TEXT = '0' * 16
# The readings of such row ends that one look compares. A text with more of them is 'unsure', not 'changed'.
MAX_READINGS = 256
# The line with which the program on a build host asks to press Enter, and the server's answer that allows it.
ASK = 'enter?\n'
GO = 'go\n'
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
    earlier look(), only a box with the same content counts: the owner can have put another text in it since. `join` is
    what the box has right before `text`: a line break, a space, or '' when that is not known."""
    fold = 'Image' if is_image else 'Pasted' if '\n' in text.strip() or len(text) > FOLD_MIN_CHARS else ''
    return {'text': text, 'tail': _squeeze(text)[-TAIL_CHARS:], 'fold': fold, 'boxId': box_id, 'join': ''}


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
    """The lines of a `capture-pane -e` screen without faint text: the CLIs draw a suggestion in an empty box faint.
    Only plain spaces at a line's end are padding: another white space there, such as U+00A0, was typed."""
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
    return [line.rstrip(' ') for line in ''.join(out).split('\n')]


def _is_rule(line):
    return line.startswith('──') and line.endswith('──') and line.count('─') >= RULE_MIN


def _ruled_box(lines, mark):
    """(rows of text, cells in a row) between the last two rules of the screen, or None when they are not an input box."""
    rules = [i for i, line in enumerate(lines) if _is_rule(line)]
    if len(rules) < 2:
        return None
    first, *more = lines[rules[-2] + 1:rules[-1]] or ['']
    if first[:1] != mark or first[1:2].strip() or any(line[:2].strip() for line in more):
        return None
    if any(map(_MARKED_ROW_RE.match, lines[rules[-1] + 1:])):
        return None  # a question is open below these rules
    return [row[2:] for row in (first, *more)], _cells(lines[rules[-1]]) - 2


def _cells(text):
    return sum(2 if unicodedata.east_asian_width(char) in 'WF' else 1 for char in text)


def _cut(text, cells):
    """The start of the text, up to this number of terminal cells."""
    for i, char in enumerate(text):
        cells -= _cells(char)
        if cells < 0:
            return text[:i]
    return text


def _opencode_box(lines):
    """(rows of text, cells in a row) beside the last bar that ends in a corner, without its last row (agent and model),
    or None. OpenCode 2.7.0 indents each row by 2 cells, or by 1 on a narrow screen: the last row shows which."""
    ends = [(i, m) for i, m in enumerate(map(_OPENCODE_END_RE.match, lines)) if m]
    if not ends:
        return None
    end, corner = ends[-1]
    col, width = corner.start(1) - 1, len(corner[1])
    first = end
    while first > 0 and lines[first - 1][col:col + 1] == '┃':
        first -= 1
    rows = [_cut(line[col + 1:], width).rstrip(' ') for line in lines[first:end]]
    if len(rows) < 2:
        return None
    indent = len(rows[-1]) - len(rows[-1].lstrip(' '))
    return [row[indent:] for row in rows[:-1]], width - indent


def _draft_end(cli, rows):
    """What joins the text in the box to a paste after it: a line break when the last row is empty, or else a space.
    OpenCode draws one empty row below the text."""
    text = rows[:-1] if cli == 'opencode' else rows
    return ' ' if text and text[-1] else '\n'


def _row_ends(rows, width, message, join):
    """For each row end, a tuple of what the text can have there: a line break, or the white space that a wrap hides. At
    a wrap, the next word has no room in the row before. In `message` the text has the white space of `message` there.
    Right before it, the text has `join`. In the owner's text before that, a line break can look the same as a wrap, so
    the tuple has both."""
    shown, gaps = _squeeze(''.join(rows)), re.findall(r'(\s*)\S', message)
    same = len(os.path.commonprefix([shown[::-1], _squeeze(message)[::-1]]))
    ends, seen = [], len(_squeeze(rows[0]))
    for i, row in enumerate(rows[1:]):
        before = rows[i]
        text, left = row.lstrip(), len(shown) - seen
        seen += len(_squeeze(row))
        own = 0 < left < same
        gap = gaps[-left] if own else ' '
        start, end = before[len(before.rstrip()):], row[:len(row) - len(text)]
        wrapped = (
            before.strip() and text and '\n' not in gap
            and _cells(before.rstrip() + gap + text.split(' ')[0]) > width - WRAP_MARGIN)
        if not wrapped:
            can = ('\n',)
        elif own:
            fits = len(start + end) <= len(gap) and gap.startswith(start) and gap.endswith(end)
            can = (gap[len(start):len(gap) - len(end)] if fits else '\n',)
        else:
            known = '\n' if '\n' in gaps[0] else '' if gaps[0] else join
            # A row that is full, or ends in a hyphen, can also wrap where the text has no space.
            split = before.endswith('-') or _cells(before + text[0]) > width - WRAP_MARGIN
            sure = left == same == len(gaps) and known and not (start or end or split)
            can = (known,) if sure else ('' if start + end else ' ', '\n')
        ends.append(can)
    return ends


def _digest(text, size):
    return hashlib.sha256(text.encode('utf-8', 'replace')).hexdigest()[:size]


def _compare(rows, width, ends, old):
    """(state, id) of a box that ends with the message's text; `old` is the id from an earlier look(), or ''. An id is
    64 hex digits: the width (4), the rows as drawn (28), the text without its wraps (16, or UNKNOWN_TEXT when a row end
    does not tell) and the text without white space (16)."""
    texts = (_digest(rows[0] + ''.join(map(''.join, zip(picks, rows[1:]))), 16) for picks in itertools.product(*ends))
    sure = all(len(can) == 1 for can in ends)
    drawn, words = f'{width:04x}{_digest(chr(10).join(rows), 28)}', _digest(_squeeze(''.join(rows)), 16)
    if not old:
        return 'held', f'{drawn}{next(texts) if sure else UNKNOWN_TEXT}{words}'
    # At one width the rows must be equal. At another width the box wraps its text at other places.
    if old[:32] == drawn if old[:4] == drawn[:4] else old[32:48] in itertools.islice(texts, MAX_READINGS):
        # The text part stays the one of the first read, which knew how the owner's text ended before the paste.
        return 'held', drawn + old[32:]
    if old[:4] != drawn[:4] and old[48:] == words and (old[32:48] == UNKNOWN_TEXT or not sure):
        return 'unsure', _compare(rows, width, ends, '')[1]
    return 'changed', ''


def box_state(cli, screen, want):
    """(state, id of the box's content). The state is 'held' when the input box ends with the message's text, 'gone' when
    it does not, and 'none' when no box shows. It is 'changed' when the box ends with the text but is not the box that
    `want` names, and 'unsure' when the width changed and only a row end that looks like a wrap leaves that open. The id
    is '' unless the state is 'held' or 'unsure'. With no `want`, before the paste: ('draft', _draft_end())."""
    if cli == 'opencode':
        # Spaces in place of the hint keep the columns to its right where they are.
        box = _opencode_box(_screen_lines(_OPENCODE_HINT_RE.sub(lambda m: m[1] + ' ' * len(m[2]), screen)))
    else:
        box = _ruled_box(_screen_lines(screen), RULED_BOX_MARKS[cli]) if cli in RULED_BOX_MARKS else None
    if box is None:
        return 'none', ''
    if want is None:
        return 'draft', _draft_end(cli, box[0])
    squeezed, message = _squeeze(''.join(box[0])), want['text']
    if not squeezed.endswith(want['tail']):
        fold = want['fold'] and re.search(rf'\[{want["fold"]}[^\[\]]*\](?:#\d+)?$', squeezed)
        if not fold:
            return 'gone', ''
        message = ' '.join(fold[0])  # the CLI's own words: a row end in them is a wrap
    # The id keeps the white space: `ab` and `a b` are two messages.
    return _compare(*box, _row_ends(*box, message, want['join']), want['boxId'])


def look(run, pane, cli, want, *, press=None):
    """(state and id of box_state() of the pane now, error text). `press` is a function: when the state is 'held', it is
    called after the read, and Enter goes out if it returns true. `run` takes tmux arguments and returns a
    CompletedProcess."""
    shot = run('capture-pane', '-p', '-e', '-t', pane)
    if shot.returncode != 0:
        return 'none', '', f'could not read the terminal screen: {(shot.stderr or "").strip()}'
    state, box_id = box_state(cli, shot.stdout, want)
    if press and state == 'held' and press():
        sent = run('send-keys', '-t', pane, 'Enter')
        if sent.returncode != 0:
            return 'none', '', f'could not send Enter: {(sent.stderr or "").strip()}'
    return state, box_id, ''


def remote_script(sock, pane, cli, want, *, press):
    """A Python program for SSH stdin that prints look() as JSON. Its one argument is the path of tmux. The message's
    text is in the program, as an argument would show in the host's process list. With press, it prints ASK before the
    Enter and presses it only when GO comes on stdin."""
    with open(__file__, encoding='utf-8') as f:
        source = f.read()
    return (
        "import re, sys, types\n_m = types.ModuleType('dashboard_term_state')\n"
        f"_m._ANSI_RE = re.compile({_ANSI_RE.pattern!r})\nsys.modules['dashboard_term_state'] = _m\n"
        f'{source}\n_print_look({sock!r}, {pane!r}, {cli!r}, {want!r}, {press!r})\n'
    )


def remote_command(script):
    """The shell command that runs remote_script(). It reads the program by length, so stdin stays open for GO."""
    return f"python3 -IS -c 'import sys; exec(sys.stdin.buffer.read({len(script.encode('utf-8'))}))'"


def _print_look(sock, pane, cli, want, press):
    def ask():
        print(ASK, end='', flush=True)
        return sys.stdin.readline() == GO

    def run(*args):
        # -u: without a UTF-8 locale, as over SSH, tmux can print `_` for each character of the box.
        return subprocess.run([sys.argv[1], '-u', '-N', '-S', sock, *args], stdin=subprocess.DEVNULL,
                              capture_output=True, encoding='utf-8', errors='replace', check=False)
    print(json.dumps(look(run, pane, cli, want, press=ask if press else None)))

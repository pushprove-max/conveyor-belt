# SPDX-License-Identifier: Apache-2.0
"""Shell part of the performance scanner (perfaudit_scan.py): repeated-full-read, process-fanout and eager-startup.

Commands and loops are read from shell code with quotes, comments and here-documents blanked (pylib/shellline.py);
arguments are read from the raw text at the same place."""
import os
import re
from collections import namedtuple

from leakaudit_scan import _line_of, _scope_for_line, _shell_scopes, _site
from perfaudit_rules import (
    BACKOFF_RE,
    FANOUT_CMDS,
    GUARD_RE,
    REFRESH_NAME_RE,
    SMALL_LIMIT,
    STARTUP_NAME_RE,
    unsaved_stamp,
)

Loop = namedtuple('Loop', 'start body end small')
Command = namedtuple('Command', 'pos name args piped')

LOOP_WORD_RE = re.compile(r'(?:^|[;&|(){}!]|\b(?:do|then|else)\b)[ \t]*(for|while|until|select|done)\b', re.MULTILINE)
DO_RE = re.compile(r'(?:^|[;\s])do\b')
COMMAND_RE = re.compile(
    r'(?:^|[;&|()]|\b(?:then|do|else|if|elif|while|until)\b)[ \t]*(?:!\s*)?(?:[A-Za-z_]\w*=(?:"[^"\n]*"|[^\s("`])*[ \t]+)*(?:command[ \t]+)?'
    r'(?!(?:then|do|else|if|elif|while|until|for|case|done|fi|esac)\b)([A-Za-z0-9_./-]+)', re.MULTILINE)
COMMAND_END_RE = re.compile(r'(?<!\\)\n|[;|)]|(?<![<>])&(?!>)')
WORD_RE = re.compile(r'(?:\'[^\']*\'|"[^"]*"|[^\s\'"])+')
FIND_EXEC_RE = re.compile(r'\bfind\b[^\n]*?-exec\s+([^\s;\\+]+)[^;\n]*?(?:\\;|\';\'|";")')
XARGS_SINGLE_RE = re.compile(r'\bxargs\b[^|\n]*?(?:-n\s*1|-L\s*1|-I\s*\S+)\s+(?:-\S+\s+)*([A-Za-z0-9_./-]+)')
CASE_RE = re.compile(r'(?:^|[;&|])[ \t]*(case)\b[^\n]*?\bin\b(.*?)\besac\b', re.MULTILINE | re.DOTALL)
# Arguments that make the command itself read only a part.
READ_FILTER_RES = {
    'git': re.compile(r'\s(?:--(?:since|after|max-count)\b|-n\s*\S|-\d+\b)|[\w}"]\.\.(?:[\w$"{]|\s|$)'),
    'find': re.compile(r'\s-(?:newer\w*|[amc](?:time|min))\b'),
}
IF_WORD_RE = re.compile(r'(?<![\w$./-])(if|elif|then|fi)(?![\w=./-])')
FILE_TIME_RE = re.compile(r'%Y|\s-[no]t\s')
JQ_VALUES = {'--arg': 2, '--argjson': 2, '--slurpfile': 2, '--rawfile': 2, '--indent': 1, '-f': 1, '--from-file': 1, '-L': 1}


class _Script:
    def __init__(self, sf, code_text, emit):
        self.sf, self.emit = sf, emit
        codes, raws, comments_off = code_text.split('\n'), list(sf.lines), []
        for code, raw in zip(codes, raws):
            comments_off.append(raw[:len(code)])
        self.codes = codes
        self.code, self.raw = '\n'.join(codes), '\n'.join(comments_off)
        self.scopes = _shell_scopes(codes, codes)
        self.loops = self._find_loops()
        # A word that ends at once in `|` or `)` is a pattern (`find)`, `a|find|b`), not a command, unless `(` starts it.
        self.commands = [self._command(m) for m in COMMAND_RE.finditer(self.code)
                         if self.code[m.end():m.end() + 1] not in ('|', ')') or self.code[m.start(1) - 1] == '(']

    def line_no(self, pos):
        return self.code.count('\n', 0, pos) + 1

    def span(self, scope):
        """The characters of a function's lines."""
        starts = [0]
        for ln in self.codes:
            starts.append(starts[-1] + len(ln) + 1)
        return starts[scope[1] - 1], starts[min(scope[2], len(self.codes))]

    def _find_loops(self):
        out, stack = [], []
        for m in LOOP_WORD_RE.finditer(self.code):
            if m.group(1) != 'done':
                stack.append(m.start(1))
            elif stack:
                start = stack.pop()
                if do := DO_RE.search(self.code, start, m.start(1)):
                    out.append(Loop(start, do.end(), m.start(1), self._small(self.raw[start:do.start()])))
        return out

    @staticmethod
    def _small(header):
        if m := re.match(r'for\s*\(\([^;]*;[^;]*<=?\s*(\d+)\s*;', header):
            return int(m.group(1)) <= SMALL_LIMIT
        m = re.match(r'(?:for|select)\s+\w+\s+in\s+(.*)', header, re.DOTALL)
        words = m.group(1).rstrip('; \n').split() if m else []
        return bool(words) and len(words) <= SMALL_LIMIT and not re.search(r'[$`*?\[{]', m.group(1))

    def _command(self, m):
        end = COMMAND_END_RE.search(self.code, m.end())
        stop = end.start() if end else len(self.code)
        before = self.code[:m.start(1)].rstrip()
        return Command(m.start(1), os.path.basename(m.group(1)), self.raw[m.end():stop], before.endswith('|') and not before.endswith('||'))

    def loop_at(self, pos):
        """The innermost loop around pos that is not small."""
        around = [lp for lp in self.loops if lp.body <= pos < lp.end and not lp.small]
        return max(around, key=lambda lp: lp.start) if around else None

    def bound(self, loop):
        """The names the loop sets: its own variable, what `read` fills and what its body assigns."""
        text = self.code[loop.start:loop.end]
        out = set(re.findall(r'(?:^|[\s;&|({])([A-Za-z_]\w*)(?:\[[^\]]*\])?\+?=', text))
        out.update(re.findall(r'\b(?:for|select)\s+([A-Za-z_]\w*)', text))
        for m in re.finditer(r'\bread\b([^;<|&\n]*)', text):
            out.update(re.findall(r'(?<![-\w])[A-Za-z_]\w*', m.group(1)))
        return out

    @staticmethod
    def reads_file(cmd):
        """Whether the command reads a whole file, a folder tree or the full history, not its standard input."""
        args = [w for w in WORD_RE.findall(re.sub(r'\d?>>?\s*\S+', ' ', cmd.args))]
        if cmd.name == 'find':
            return True
        if cmd.name == 'git':
            return bool(re.match(r'(?:\s+-C\s+(?:"[^"]*"|\S+))*\s+log\b', cmd.args))
        if '<<' in cmd.args or cmd.name not in ('cat', 'jq'):
            return False
        if re.search(r'<\s*\S', re.sub(r"'[^']*'", '', cmd.args)):
            return True
        if cmd.name == 'cat':
            return any(not w.startswith('-') for w in args)
        operands, skip, program = 0, 0, False
        for w in args:
            if skip:
                skip -= 1
            elif w.startswith('-'):
                skip = JQ_VALUES.get(w, 0)
                program = program or w in ('-f', '--from-file')
                if w in ('--null-input', '--args', '--jsonargs') or re.fullmatch(r'-[a-zA-Z]*n[a-zA-Z]*', w):
                    return False
            else:
                operands += 1
        return operands >= (1 if program else 2) and not cmd.piped

    def same_source(self, cmd, loop):
        """Whether no name in the command's arguments changes from one iteration to the next."""
        args = re.sub(r"'[^']*'", '', cmd.args)
        if '$(' in args or '`' in args:
            return False
        used = {w for part in re.findall(r'\$\{[^}]*\}|\$\w+', args) for w in re.findall(r'[A-Za-z_]\w*', part)}
        return not used & self.bound(loop)

    def _given(self, loop):
        """The texts the loop gives each name, [] for a name it only binds."""
        out = {name: [] for name in self.bound(loop)}
        for m in re.finditer(r'(?:^|[\s;])([A-Za-z_]\w*)(?:\[[^\]\n]*\])?=([^\n;]*)', self.raw[loop.body:loop.end], re.MULTILINE):
            out.setdefault(m.group(1), []).append(self._plain(m.group(2)))
        return out

    @staticmethod
    def _plain(text):
        """Shell text in the form unsaved_stamp reads: bare names, cmd(args) for $(cmd args), and == for the = of a test."""
        text = re.sub(r'\$\(\s*(\w+)([^()]*)\)', r'\1(\2)', text)
        return re.sub(r'\s=\s', ' == ', re.sub(r'["{}$]', '', text))

    def _leaves(self, cmd, loop):
        """Whether a return, break or exit that always runs after the command ends the loop."""
        end = re.compile(r'(?<![\w$./-])(?:fi|elif|else|done)(?![\w=./-])').search(self.code, cmd.pos, loop.end)
        return bool(re.search(r'(?:^|[;\n{])\s*(?:return|break|exit)\b', self.code[cmd.pos:end.start() if end else loop.end]))

    def _read_guarded(self, cmd, lo, hi, loop=None):
        """Whether the command's own arguments filter the read, or a test on a saved revision or on the earlier result
        decides whether it runs. A guard that the code only mentions does not count, nor a test on a saved time that the
        loop never updates."""
        if (rx := READ_FILTER_RES.get(cmd.name)) and rx.search(cmd.args):
            return True
        line = self.raw[max(lo, self.raw.rfind('\n', 0, cmd.pos) + 1):cmd.pos]
        held = re.search(r'([A-Za-z_]\w*)="?\$\(\s*$', line)
        source = set(re.findall(r'\$\{?([A-Za-z_]\w*)', cmd.args))

        given = self._given(loop) if loop and not self._leaves(cmd, loop) else None

        def says(text):
            if given is not None and unsaved_stamp(self._plain(text), given):
                return False
            # The path of the read itself is no guard, whatever its name.
            text = re.sub(r'\$\{?([A-Za-z_]\w*)', lambda m: '' if m.group(1) in source else m.group(0), text)
            names = set(re.findall(r'\$\{?([A-Za-z_]\w*)', text))
            values = [v for n in names for v in re.findall(rf'(?:^|[\s;]){n}=([^\n;]*)', self.raw[lo:hi], re.MULTILINE)]
            return bool(held and held.group(1) in names) or any(GUARD_RE.search(t) or FILE_TIME_RE.search(t) for t in (text, *values))

        # Each open `if` is [where its condition starts, its conditions so far, where its first arm starts, the earlier exits in it].
        frames = [[lo, [], lo, []]]
        for m in IF_WORD_RE.finditer(self.code, lo, cmd.pos):
            word, top = m.group(1), frames[-1]
            if word == 'if':
                frames.append([m.end(), [], None, []])
            elif len(frames) == 1:
                continue
            elif word == 'elif':
                top[0] = m.end()
            elif word == 'then':
                top[1].append(self.raw[top[0]:m.start()])
                top[2] = top[2] or m.end()
            else:
                frames.pop()
                if top[2] and re.search(r'\b(?:continue|return|break|exit)\b', self.code[top[2]:m.start()]):
                    frames[-1][3].extend(top[1])
        short = re.findall(r'(?:^|;)([^\n;]*?)(?:&&|\|\|)\s*(?:\{\s*)?(?:continue|return|break|exit)\b', self.raw[lo:cmd.pos], re.MULTILINE)
        here = re.split(r';', line[:held.start()] if held else line)[-1]
        return any(says(t) for t in (*short, *(c for f in frames for c in (*f[1], *f[3])), *([here] if re.search(r'&&|\|\|', here) else [])))

    def _probe(self, cmd):
        """Whether the command's own result ends the loop early (`if cmd; then return`, `cmd && break`)."""
        end = COMMAND_END_RE.search(self.code, cmd.pos)
        rest = self.code[end.start():] if end else ''
        if re.match(r'&&\s*(?:return|break|exit)\b', rest):
            return True
        line = self.code[self.code.rfind('\n', 0, cmd.pos) + 1:cmd.pos]
        then = re.search(r'\bthen\b(.*?)(?:\belse\b|\belif\b|\bfi\b)', rest, re.DOTALL) if re.search(r'\b(?:if|elif)\b[^;]*$', line) else None
        return bool(then and re.search(r'\b(?:return|break|exit)\b', then.group(1)))

    def report(self, det, pos, amplifier, loop=None):
        no = self.line_no(pos)
        owner = _scope_for_line(self.scopes, no)[0]
        ctx = _site(self.sf.path, owner, self.line_no(loop.start), self.line_no(loop.start)) if loop else None
        self.emit(det, self.sf.path, owner, no, no, amplifier, _line_of(self.sf.lines, no), ctx)

    def per_item(self):
        for rx, desc in ((FIND_EXEC_RE, 'find -exec runs'), (XARGS_SINGLE_RE, 'xargs runs')):
            for m in rx.finditer(self.raw):
                if self.code[m.start()] == self.raw[m.start()] and (base := os.path.basename(m.group(1))) in FANOUT_CMDS:
                    self.report('process-fanout', m.start(), f'{desc} {base} per item')
        for cmd in self.commands:
            loop = self.loop_at(cmd.pos)
            if not loop:
                continue
            body = self.raw[loop.start:loop.end]
            if self.reads_file(cmd) and self.same_source(cmd, loop) and not self._read_guarded(cmd, loop.body, loop.end, loop):
                self.report('repeated-full-read', cmd.pos, f'repeated {cmd.name} in loop', loop)
            backoff = re.match(r'while\s+(?:true|:)\s*(?:;|\n|$)', self.code[loop.start:loop.body]) and BACKOFF_RE.search(body)
            if cmd.name in FANOUT_CMDS and '--batch' not in cmd.args and not backoff and not self._probe(cmd):
                self.report('process-fanout', cmd.pos, f'spawns {cmd.name} per loop item', loop)

    def refresh(self):
        for scope in self.scopes:
            lo, hi = self.span(scope)
            if not REFRESH_NAME_RE.search(scope[0]):
                continue
            if cmd := next((c for c in self.commands if lo <= c.pos < hi and self.reads_file(c) and not self._read_guarded(c, lo, hi)), None):
                self.report('repeated-full-read', cmd.pos, f'full read ({cmd.name}) in refresh path {scope[0]}')

    def _unconditional(self, pos, owner):
        """Whether pos is outside every loop and in the startup function itself (for the module: in no function)."""
        return not self.loop_at(pos) and _scope_for_line(self.scopes, self.line_no(pos))[0] == owner

    def eager(self):
        startup = [(sc[0], *self.span(sc)) for sc in self.scopes if STARTUP_NAME_RE.match(sc[0])]
        for owner, lo, hi in startup or [('<module>', 0, len(self.code))]:
            case = next((m for m in CASE_RE.finditer(self.code, lo, hi) if self._unconditional(m.start(1), owner)), None)
            if not case:
                continue
            cuts = [case.start(2)] + [m.end() for m in re.compile(r';;').finditer(self.code, *case.span(2))] + [case.end(2)]
            for cmd in self.commands:
                line = self.code.rfind('\n', 0, cmd.pos) + 1
                am = re.match(r'\s*(?:(?:local|declare|readonly|export)\s+)?([A-Za-z_]\w*)="?\$\(\s*$', self.raw[line:cmd.pos])
                if not am or not lo <= cmd.pos < case.start(1) or not self._unconditional(cmd.pos, owner) or not self.reads_file(cmd):
                    continue
                uses = [m.start() for m in re.finditer(rf'\$\{{?{am.group(1)}\b', self.raw[:hi]) if m.start() > cmd.pos]
                arms = {k for k in range(len(cuts) - 1) for u in uses if cuts[k] <= u < cuts[k + 1]}
                if len(arms) == 1 and all(case.start(2) <= u < case.end(2) for u in uses):
                    self.report('eager-startup', cmd.pos, f'{am.group(1)} loaded unconditionally at startup for 1 case arm')


def scan_shell(sf, code_text, emit):
    """Run the shell detectors over one script; code_text is its code from prepare_files()."""
    script = _Script(sf, code_text, emit)
    script.per_item()
    script.refresh()
    script.eager()

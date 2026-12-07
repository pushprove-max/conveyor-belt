# SPDX-License-Identifier: Apache-2.0
"""The shell lines the diff scan's traps read (tools/commitaudit.py: raw-realpath and test-sleep).

Shell reads a file's lines in turn (line()): of each, its code, with the text of its quotes blanked to spaces, and its
comment (a `#` at the start of a word outside quotes, to the end of the line). Quoted text stays code when it is a
`$(...)` inside double quotes, or when the line runs it: `bash -c`, `sh -c` or `eval` just before it. Quotes and
`$(...)` still open at the end of a line stay open on the next, and each `<<` opens a here-document after its line.
shellcode(text) is the code of one line; sleepcode(text) the same, but '' when its comment is `# sleep: <why>` with a
why that is not empty (an explained sleep, as .conveyor/test-lint.sh has it); shelllines(lines) the numbers (from 1) of
the lines of a file that are shell, and not of a here-document or of quoted text begun on a line before; sleeplines(lines)
of each line of a file that is not of a here-document, its number to its sleepcode, read with the quotes and `$(...)`
the lines before it left open."""
import re

RUNS = re.compile(r'(?:^|[\s;&|(])(?:(?:ba)?sh\s+-c|eval)\s*$')
HEREDOC = re.compile(r'<<(-?)\s*([\'"]?)([A-Za-z_][A-Za-z0-9_]*)\2')
EXPLAINED = re.compile(r'#\s*sleep:\s*\S')


class Shell:
    """A reader of shell lines; stack: the quotes ([quote, run, ansi]) and `$(` ([`(`, depth]) still open; docs: the
    here-documents ([word, tabs]) the last line opened."""

    def __init__(self):
        self.stack, self.docs = [], []

    def kept(self):
        """Whether the text read now is code: outside quotes, in a `$(...)`, or in quoted text the line runs."""
        return not self.stack or self.stack[-1][0] == '(' or self.stack[-1][1]

    def line(self, text):
        """(code, comment) of the next line <text>."""
        out, i = [], 0
        while i < len(text):
            top = self.stack[-1][0] if self.stack else '('
            if top == '(' and text[i] == '#' and (i == 0 or text[i - 1] in ' \t;&|()'):
                return ''.join(out), text[i:]
            kept = self.kept()
            n = self.code(text, i, ''.join(out)) if top == '(' else self.quoted(text, i, top)
            out.append(text[i:i + n] if kept else ' ' * len(text[i:i + n]))
            i += n
        return ''.join(out), ''

    def code(self, text, i, before):
        """How many characters of <text> from <i>, outside quotes, are one step; <before>: the line's code so far."""
        c = text[i]
        if c == '\\':
            return 2
        if c in '\'"':
            self.stack.append([c, bool(RUNS.search(before)), text[i - 1:i] == '$'])
        elif text.startswith('$(', i):
            self.stack.append(['(', 0])
            return 2
        elif c == '(' and self.stack:
            self.stack[-1][1] += 1
        elif c == ')' and self.stack:
            self.stack[-1][1] -= 1
            if self.stack[-1][1] < 0:
                self.stack.pop()
        elif m := HEREDOC.match(text, i):
            self.docs.append([m[3], m[1] == '-'])
            return len(m[0])
        return 1

    def quoted(self, text, i, quote):
        """How many characters of <text> from <i>, inside <quote>, are one step."""
        if text[i] == '\\' and (quote == '"' or self.stack[-1][2]):
            return 2
        if text[i] == quote:
            self.stack.pop()
        elif quote == '"' and text.startswith('$(', i):
            self.stack.append(['(', 0])
            return 2
        return 1


def shellcode(text):
    return Shell().line(text)[0]


def explained(comment):
    return bool(EXPLAINED.match(comment))


def sleepcode(text):
    code, comment = Shell().line(text)
    return '' if explained(comment) else code


def walk(lines):
    """(number from 1, whether the line starts as code, its code, its comment) of each line of <lines> that is not of
    a here-document, read in turn."""
    sh = Shell()
    for no, text in enumerate(lines, 1):
        if sh.docs:
            word, tabs = sh.docs[0]
            if (text.lstrip('\t') if tabs else text) == word:
                sh.docs.pop(0)
            continue
        kept = sh.kept()
        yield (no, kept, *sh.line(text))


def shelllines(lines):
    return {no for no, kept, _, _ in walk(lines) if kept}


def sleeplines(lines):
    return {no: '' if explained(comment) else code for no, _, code, comment in walk(lines)}

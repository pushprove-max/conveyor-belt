# SPDX-License-Identifier: Apache-2.0
"""jqargs.py <shell file>...: each jq call in the files whose program is one argument over LIMIT bytes, one line each,
`<file>:<line>: the jq program here is <n> bytes as one argument, over <LIMIT>: give it to jq with -f <file>`; exit 1
when there is one, 0 when there is none.

Linux refuses one argument over 128 KiB (MAX_ARG_STRLEN, "Argument list too long"), and a jq program the engine builds
from shared defs grows with each feature until exec refuses it (#2609: the snapshot's). LIMIT is half that limit.

A program's size is the bytes of its text (quotes removed) and, for what it puts in: a variable, the largest value an
assignment of that name gives it (each append adds its value to that); an UPPERCASE name is the engine's, assigned in
any of the files, any other name is its function's own. A command substitution that names a file under jq/
(`$(<"$CODE/jq/x.jq")`) adds the size of that file, as a name set by `jqran <name> x.jq` (lib/paths.sh) does; any
other command substitution, a positional parameter or a name nothing assigns (data from the caller or a command) adds 0. The program is the first argument that is not an option
or an option's value; after an array expansion ("${a[@]}", "$@") among the options, each such argument can be; a call
with -f or --from-file has none.

The shell is read by its quoting, command substitutions, parameter expansions, heredocs, [[ ]] and case patterns.
A file this reader cannot follow (a quote, a $( or a ${ left open, a ) with nothing to close) is refused: exit 2 with
`<file>:<line>: cannot read this shell: <why>`, never read as it guesses."""
import bisect
import re
import sys
from pathlib import Path

LIMIT = 65536
JQ_DIR = Path(__file__).resolve().parent.parent / "jq"
OPS = set(";&|()<>")
KEYWORDS = {"if", "then", "elif", "else", "do", "while", "until", "!", "time", "{"}
DECLARERS = {"local", "declare", "readonly", "export", "typeset"}
SHARED = re.compile(r"[A-Z][A-Z0-9_]*")
NAME = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")
ASSIGN = re.compile(r"([A-Za-z_][A-Za-z0-9_]*)(\+?)=")
JQFILE = re.compile(r"jq/([A-Za-z0-9_.-]+\.jq)\b")
VALUED = {"--arg": 3, "--argjson": 3, "--slurpfile": 3, "--rawfile": 3, "-L": 2, "--indent": 2}


class Unread(Exception):
    def __init__(self, line, why):
        super().__init__(why)
        self.line = line
        self.why = why


class Word:
    """A shell word: its parts, ("lit", text), ("var", name), ("arr", name) or ("sub", text), and its first line."""

    def __init__(self, line):
        self.line = line
        self.segs = []

    def lit(self):
        if all(s[0] == "lit" for s in self.segs):
            return "".join(s[1] for s in self.segs)
        return None


class Cmd:
    """The command being read at one level: its words, whether in [[ ]], and the case statements open there."""

    def __init__(self, reader):
        self.reader = reader
        self.words = []
        self.dbl = False
        self.case = []

    def flush(self):
        if self.words:
            self.reader.cmds.append(list(self.words))
        self.words.clear()

    def start(self):
        return all(x.lit() in KEYWORDS for x in self.words)


class Reader:
    def __init__(self, text):
        self.t = text
        self.i = 0
        self.starts = [0] + [m.end() for m in re.finditer("\n", text)]
        self.heredocs = []
        self.cmds = []
        self.funcs = []  # the line of each name() in the file, in order: a lowercase name is its function's own

    def scope(self, line):
        return bisect.bisect_right(self.funcs, line)

    def line(self, i=None):
        return bisect.bisect_right(self.starts, self.i if i is None else i)

    def ch(self, k=0):
        j = self.i + k
        return self.t[j] if j < len(self.t) else None

    def at(self, s):
        return self.t.startswith(s, self.i)

    def fail(self, why, at=None):
        raise Unread(self.line(at), why)

    def read_heredocs(self):
        for term, strip in self.heredocs:
            while True:
                if self.i >= len(self.t):
                    self.fail(f"the heredoc ending {term} is not ended")
                e = self.t.find("\n", self.i)
                e = len(self.t) if e < 0 else e
                body = self.t[self.i:e]
                self.i = e + 1
                if (body.lstrip("\t") if strip else body) == term:
                    break
        self.heredocs = []

    def commands(self, close=None):
        """Reads commands up to the end of the text, or up to and through the ) that closes `close`."""
        opened = self.i
        cmd = Cmd(self)
        while True:
            c = self.ch()
            if c is None:
                if close:
                    self.fail("a ( or $( is not closed", opened)
                cmd.flush()
                return
            if self.blank(c, cmd):
                continue
            if cmd.dbl:
                w = self.word(dbl=True)
                cmd.words.append(w)
                cmd.dbl = w.lit() != "]]"
            elif cmd.case and cmd.case[-1] == "pat":
                self.pattern(c, cmd)
            elif c in OPS:
                if self.operator(c, cmd, close):
                    return
            else:
                self.command_word(cmd)

    def blank(self, c, cmd):
        """Reads a blank, a joined line, a newline (and the heredocs it starts) or a comment; False at anything else."""
        if c in " \t":
            self.i += 1
        elif c == "\\" and self.ch(1) == "\n":
            self.i += 2
        elif c == "\n":
            self.i += 1
            self.read_heredocs()
            if not cmd.dbl:
                cmd.flush()
        elif c == "#":
            e = self.t.find("\n", self.i)
            self.i = len(self.t) if e < 0 else e
        else:
            return False
        return True

    def pattern(self, c, cmd):
        """A case pattern, up to its ), or the esac that ends the case."""
        if c == ")":
            self.i += 1
            cmd.case[-1] = "body"
            cmd.words.clear()
        elif c in "(|":
            self.i += 1
        else:
            w = self.word()
            if not cmd.words and w.lit() == "esac":
                cmd.case.pop()
            else:
                cmd.words.append(w)

    def operator(self, c, cmd, close):
        """An operator at c; True when it is the ) that closes this level."""
        if c == ";":
            n = 3 if self.at(";;&") else 2 if self.at(";;") or self.at(";&") else 1
            self.i += n
            cmd.flush()
            if n > 1 and cmd.case and cmd.case[-1] == "body":
                cmd.case[-1] = "pat"
        elif c == "&" and self.ch(1) == ">":
            self.i += 3 if self.ch(2) == ">" else 2
            self.word()
        elif c in "&|":
            self.i += 2 if self.ch(1) in ("&", "|") else 1
            cmd.flush()
        elif c == ")":
            if not close:
                self.fail("a ) closes nothing")
            cmd.flush()
            self.i += 1
            return True
        elif c == "(":
            self.paren(cmd)
        else:
            self.redirect(cmd)
        return False

    def paren(self, cmd):
        """A ( : an arithmetic command, the () of a function, or a subshell."""
        if not cmd.words and self.ch(1) == "(":
            self.skip_parens()
        elif self.ch(1) == ")":  # name(): its body is a command of its own
            self.funcs.append(self.line())
            self.i += 2
            cmd.words.clear()
        else:
            cmd.flush()
            self.i += 1
            self.commands(close=")")

    def redirect(self, cmd):
        """A < or >: a process substitution is a word; any other is a redirection with its target word."""
        if self.ch(1) == "(":
            cmd.words.append(self.word())
            return
        if self.at("<<<"):
            self.i += 3
        elif self.at("<<"):
            self.i += 2
            strip = self.ch() == "-"
            self.i += strip
            self.skip_blanks()
            t = self.word()
            self.heredocs.append(("".join(s[1] if s[0] == "lit" else "$" + s[1] for s in t.segs), strip))
            return
        else:
            self.i += 1
            while self.ch() in ("<", ">", "&", "|"):
                self.i += 1
        self.skip_blanks()
        self.word()

    def command_word(self, cmd):
        w = self.word()
        lit = w.lit()
        if lit is not None and lit.isdigit() and self.ch() in ("<", ">"):
            return  # a redirection's descriptor
        start = cmd.start()  # the command's own first word
        if lit == "[[" and start:
            cmd.dbl = True
        if start and lit == "case":
            cmd.case.append("word")
        elif cmd.case and cmd.case[-1] == "word" and lit == "in":
            cmd.case[-1] = "pat"
            cmd.words.clear()
            return
        elif start and lit == "esac" and cmd.case:
            cmd.case.pop()
            return
        cmd.words.append(w)

    def skip_blanks(self):
        while self.ch() in (" ", "\t"):
            self.i += 1

    def skip_parens(self):
        """Skips (( ... )) or $(( ... )): an arithmetic text, by its parentheses."""
        at = self.i
        depth = 0
        while True:
            c = self.ch()
            if c is None:
                self.fail("an arithmetic (( is not closed", at)
            self.i += 1
            if c == "(":
                depth += 1
            elif c == ")":
                depth -= 1
                if depth == 0:
                    return

    def single(self):
        at = self.i
        e = self.t.find("'", self.i + 1)
        if e < 0:
            self.fail("a ' is not closed", at)
        s = self.t[self.i + 1:e]
        self.i = e + 1
        return s

    def ansi(self):
        at = self.i
        self.i += 2
        out = []
        while True:
            c = self.ch()
            if c is None:
                self.fail("a $' is not closed", at)
            self.i += 1
            if c == "'":
                return "".join(out)
            if c == "\\":
                out.append(self.ch() or "")
                self.i += 1
            else:
                out.append(c)

    def dollar(self, w):
        """A $ at self.i: its expansion goes in w."""
        n = self.ch(1)
        if self.at("$(("):
            self.i += 1
            self.skip_parens()
            w.segs.append(("lit", "0"))
        elif n == "(":
            self.i += 2
            at = self.i
            self.commands(close=")")
            w.segs.append(("sub", self.t[at:self.i - 1]))
        elif n == "{":
            w.segs.append(self.brace())
        elif n == "'":
            w.segs.append(("lit", self.ansi()))
        elif n == '"':
            self.i += 1
            self.double(w)
        else:
            w.segs.append(self.plain(n))

    def plain(self, n):
        """$NAME, a special parameter, or a $ that is only a $."""
        m = NAME.match(self.t, self.i + 1)
        if m:
            self.i = m.end()
            return ("var", m.group(0))
        if n is not None and n in "0123456789@*#?$!-":
            self.i += 2
            return ("arr" if n in "@*" else "var", "")
        self.i += 1
        return ("lit", "$")

    def brace(self):
        """${...}: the name it expands, an array's ("arr"), or a number ("lit" 0: ${#x}, ${!x})."""
        at = self.i
        self.i += 2
        while True:
            c = self.ch()
            if c is None:
                self.fail("a ${ is not closed", at)
            if c == "'":
                self.single()
            elif c == '"':
                self.double(Word(0))
            elif c == "\\":
                self.i += 2
            elif c == "$" and self.ch(1) in ("{", "("):
                self.dollar(Word(0))
            else:
                self.i += 1
                if c == "}":  # a bare { nests nothing in bash; a ${ inside is read whole above
                    break
        inner = self.t[at + 2:self.i - 1]
        m = NAME.match(inner)
        if m and inner[m.end():].startswith(("[@]", "[*]")):
            return ("arr", m.group(0))
        if inner in ("@", "*"):
            return ("arr", "")
        return ("var", m.group(0)) if m and not inner.startswith(("#", "!")) else ("lit", "0")

    def backtick(self, w):
        at = self.i
        e = self.i + 1
        while e < len(self.t) and self.t[e] != "`":
            e += 2 if self.t[e] == "\\" else 1
        if e >= len(self.t):
            self.fail("a ` is not closed", at)
        w.segs.append(("sub", self.t[self.i + 1:e]))
        self.i = e + 1

    def double(self, w):
        at = self.i
        self.i += 1
        while True:
            c = self.ch()
            if c is None:
                self.fail('a " is not closed', at)
            if c == '"':
                self.i += 1
                return
            if c == "\\":
                n = self.ch(1)
                w.segs.append(("lit", n if n in ('$', '`', '"', '\\') else "" if n == "\n" else "\\" + (n or "")))
                self.i += 2
            elif c == "$":
                self.dollar(w)
            elif c == "`":
                self.backtick(w)
            else:
                e = self.i
                while e < len(self.t) and self.t[e] not in '"\\$`':
                    e += 1
                w.segs.append(("lit", self.t[self.i:e]))
                self.i = e

    def word(self, dbl=False):
        w = Word(self.line())
        if dbl and self.at("]]"):  # the end of [[ ]], before any ; or ) after it
            self.i += 2
            w.segs.append(("lit", "]]"))
            return w
        while True:
            c = self.ch()
            if c is None or c in " \t\n":
                return w
            if c in OPS and not dbl:
                if not self.inner(c, w):
                    return w
            else:
                self.part(c, w)

    def inner(self, c, w):
        """An operator character inside a word: a process substitution or an array's (...) goes in it (True)."""
        if c in "<>" and self.ch(1) == "(":
            self.i += 2
        elif c == "(" and w.segs and re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*\+?=", w.lit() or ""):
            self.i += 1
        else:
            return False
        self.commands(close=")")
        w.segs.append(("sub", ""))
        return True

    def part(self, c, w):
        if c == "'":
            w.segs.append(("lit", self.single()))
        elif c == '"':
            self.double(w)
        elif c == "$":
            self.dollar(w)
        elif c == "`":
            self.backtick(w)
        elif c == "\\":
            n = self.ch(1)
            if n != "\n":
                w.segs.append(("lit", n or ""))
            self.i += 2
        else:
            w.segs.append(("lit", c))
            self.i += 1


def jq_programs(args):
    """The words of a jq call's args that can be its program: the first that is not an option or an option's value;
    none with -f. After an array expansion ("${a[@]}", "$@") the options it holds are not known, so each word after it
    that is not an option or an option's value can be the program."""
    i = 0
    unknown = False
    out = []
    while i < len(args):
        a = args[i].lit()
        if a in VALUED:
            i += VALUED[a]
        elif a in ("-f", "--from-file") or (a and re.fullmatch(r"-[a-zA-Z]*f[a-zA-Z]*", a)):
            return []
        elif a is not None and a.startswith("-") and a != "-":
            i += 1
        elif any(s[0] == "arr" for s in args[i].segs):
            unknown = True
            i += 1
        else:
            out.append(args[i])
            if not unknown:
                return out
            i += 1
    return out


def key(name, where):
    """An UPPERCASE name is the engine's, shared by every file (the jq defs are such names); any other is its
    function's own: (name, file, the function it is in)."""
    return name if SHARED.fullmatch(name) else (name, *where)


def assignment(w):
    """(name, append, value parts) of an assignment word, or None."""
    head = ""
    n = 0
    for s in w.segs:
        if s[0] != "lit":
            break
        head += s[1]
        n += 1
    m = ASSIGN.match(head)
    if not m:
        return None
    return m.group(1), m.group(2) == "+", [("lit", head[m.end():])] + w.segs[n:]


def jqran_assign(p, r, words, assigns):
    """A `jqran <name> x.jq` command (lib/paths.sh) sets <name> to the text of jq/x.jq: adds it to assigns."""
    if len(words) == 3 and words[0].lit() == "jqran" and NAME.fullmatch(words[1].lit() or "") \
            and JQFILE.fullmatch("jq/" + (words[2].lit() or "")):
        where = (p, r.scope(words[0].line))
        assigns.setdefault(key(words[1].lit(), where), []).append((False, [("sub", "jq/" + words[2].lit())], where))


def read(p, assigns, calls):
    """Reads file p: each assignment into assigns, each jq program word into calls."""
    r = Reader(Path(p).read_text(encoding="utf-8", errors="replace"))
    try:
        r.commands()
    except Unread as e:
        print(f"{p}:{e.line}: cannot read this shell: {e.why}")
        sys.exit(2)
    for words in r.cmds:
        k = 0
        if words and words[0].lit() in DECLARERS:
            k = 1
            while k < len(words) and (words[k].lit() or "").startswith("-"):
                k += 1
        for w in words[k:]:
            a = assignment(w)
            if a is None and k == 0:
                break
            if a is not None:
                where = (p, r.scope(w.line))
                assigns.setdefault(key(a[0], where), []).append((a[1], a[2], where))
        jqran_assign(p, r, words, assigns)
        for j, w in enumerate(words):
            if w.lit() == "jq":
                calls += [(p, prog, (p, r.scope(prog.line))) for prog in jq_programs(words[j + 1:])]


class Sizes:
    def __init__(self, assigns):
        self.assigns = assigns
        self.memo = {}

    def of(self, segs, where):
        total = 0
        for kind, v in segs:
            if kind == "lit":
                total += len(v.encode())
            elif kind == "var":
                total += self.var(key(v, where))
            elif kind == "sub":
                total += sum((JQ_DIR / f).stat().st_size for f in set(JQFILE.findall(v)) if (JQ_DIR / f).is_file())
        return total

    def var(self, k):
        if k in self.memo:
            return self.memo[k]
        self.memo[k] = 0  # a name whose value holds itself adds nothing more
        sets = self.assigns.get(k, [])
        self.memo[k] = max([self.of(s, at) for add, s, at in sets if not add] or [0]) + sum(
            self.of(s, at) for add, s, at in sets if add)
        return self.memo[k]


def scan(paths):
    assigns = {}
    calls = []
    for p in paths:
        read(p, assigns, calls)
    sizes = Sizes(assigns)
    found = []
    for p, prog, where in calls:
        n = sizes.of(prog.segs, where)
        if n > LIMIT:
            found.append(f"{p}:{prog.line}: the jq program here is {n} bytes as one argument, over {LIMIT}: give it to jq with -f <file>")
    return found


def main(argv):
    if not argv:
        print(__doc__.split("\n", 1)[0], file=sys.stderr)
        return 2
    found = scan(argv)
    for f in found:
        print(f)
    return 1 if found else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

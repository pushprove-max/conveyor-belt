# SPDX-License-Identifier: Apache-2.0
"""jqargs.py <shell file>...: each jq call in the files whose program is one argument over LIMIT bytes, one line for
each line of the files (its largest), `<file>:<line>: the jq program here is <n> bytes as one argument, over <LIMIT>: give it to jq with -f <file>`; exit 1
when there is one, 0 when there is none.

Linux refuses one argument over 128 KiB (MAX_ARG_STRLEN, "Argument list too long"), and a jq program the engine builds
from shared defs grows with each feature until exec refuses it (#2609: the snapshot's). LIMIT is half that limit.

A program's size is the bytes of its text (quotes removed) and, for what it puts in: a variable, the largest value an
assignment of that name gives it (each append adds its value to that); an UPPERCASE name is the engine's, assigned in
any of the files, any other name is its function's own. A name or $N with a default (${x:-word}, ${4:-$X}) puts in the
larger of the two: a call that leaves out its argument gives jq the default. A command substitution that names a file under jq/
(`$(<"$CODE/jq/x.jq")`) adds the size of that file, as a name set by `jqran <name> x.jq` (lib/paths.sh) does; any
other command substitution, a positional parameter outside a helper (below) or a name nothing assigns (data from the
caller or a command) adds 0. The program is the first argument that is not an option or an option's value; after an
array expansion ("${a[@]}", "$@") among the options, each such argument can be; a call with -f or --from-file has none.

A helper is a function whose jq call (or call of another helper) takes the function's own arguments: "$@" ("${@:2}"),
$N, ${!#}, or a name of the function's own that an assignment gives one of those (`local f=$2`). Each call of a
helper is a jq call too, measured at the call's line, with the text the helper adds: "$@" is the call's arguments,
after an array expansion (a shift before it is not followed, so each can be the program); $N is the largest of the
call's arguments from the Nth on (${!#}, the last, from the 1st on). A name given more than one value takes a size no
less than each: the largest text, and for its $N the least N. A helper's function is the last name() before its line,
as for a name's scope.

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
POS = re.compile(r"[1-9][0-9]*")
DEFAULT = re.compile(r"([A-Za-z_][A-Za-z0-9_]*|[1-9][0-9]*):?[-=]")  # ${x:-word}'s head, Reader.brace()
SPLICE = [("arr", "")]  # "$@": a function's own arguments
DEPTH = 8  # helpers of helpers followed, at most (a function that calls itself would go on)


class Unread(Exception):
    def __init__(self, line, why):
        super().__init__(why)
        self.line = line
        self.why = why


class Word:
    """A shell word: its parts, ("lit", text), ("var", name), ("arr", name), ("sub", text) or ("any", words) (a
    name that holds its function's arguments, Inline, or a name or $N with its default, Reader.brace(): the largest of
    those words), and its first line. read() sets where, (file, scope), and at, (file,
    line): the place a program in it is reported."""

    def __init__(self, line):
        self.line = line
        self.segs = []
        self.where = None
        self.at = None
        self.owns = None  # own()'s answer, once asked: a word's parts are not changed after that
        self.size = None  # Sizes.word()'s, the same way
        self.formula = None  # form()'s, the same way

    def lit(self):
        if all(s[0] == "lit" for s in self.segs):
            return "".join(s[1] for s in self.segs)
        return None


UNKNOWN = Word(0)  # a helper's "$@" put before its call's arguments: an array expansion, the options it holds not known
UNKNOWN.segs = [("arr", "$@")]


class Cmd:
    """The command being read at one level: its words, whether in [[ ]], and the case statements open there."""

    def __init__(self, reader):
        self.reader = reader
        self.words = []
        self.redirs = []
        self.fd = None
        self.dbl = False
        self.case = []

    def flush(self):
        if self.words or self.redirs:
            self.reader.on_command(list(self.words), list(self.redirs))
            if self.words:
                self.reader.cmds.append(list(self.words))
        self.words.clear()
        self.redirs.clear()
        self.fd = None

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
        self.names = []  # the name of each, in the same order

    def on_command(self, words, redirs):
        """Hook for subclasses inspecting parsed simple commands and redirections."""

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
            start = self.i
            w = self.word()
            if not cmd.words and w.lit() == "esac" and self.t[start:self.i] == "esac":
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
            op = "&>>" if self.ch(2) == ">" else "&>"
            rline = self.line()
            self.i += len(op)
            self.skip_blanks()
            target = self.word()
            cmd.redirs.append((op, None, target, rline))
            cmd.fd = None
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
        if (cmd.start() or cmd.words[-1].lit() == "for") and self.ch(1) == "(":
            self.skip_parens()
        elif self.ch(1) == ")":  # name(): its body is a command of its own
            self.funcs.append(self.line())
            self.names.append(cmd.words[-1].lit() if cmd.words else None)
            self.i += 2
            cmd.words.clear()
        else:
            cmd.flush()
            self.i += 1
            self.commands(close=")")

    def redirect(self, cmd):
        """A < or >: a process substitution is a word; any other is a redirection with its target word."""
        if self.ch(1) == "(":
            cmd.fd = None
            cmd.words.append(self.word())
            return
        rline = self.line()
        fd = cmd.fd
        cmd.fd = None
        if self.at("<<<"):
            self.i += 3
            self.skip_blanks()
            target = self.word()
            cmd.redirs.append(("<<<", fd, target, rline))
            return
        elif self.at("<<"):
            self.i += 2
            strip = self.ch() == "-"
            self.i += strip
            self.skip_blanks()
            t = self.word()
            self.heredocs.append(("".join(s[1] if s[0] == "lit" else "$" + s[1] for s in t.segs), strip))
            cmd.redirs.append(("<<-" if strip else "<<", fd, t, rline))
            return
        else:
            start = self.i
            self.i += 1
            while self.ch() in ("<", ">", "&", "|"):
                self.i += 1
            op = self.t[start:self.i]
        self.skip_blanks()
        target = self.word()
        cmd.redirs.append((op, fd, target, rline))

    def command_word(self, cmd):
        start_pos = self.i
        w = self.word()
        lit = w.lit()
        if lit is not None and lit.isdigit() and self.t[start_pos:self.i].isdigit() and self.ch() in ("<", ">"):
            cmd.fd = lit
            return  # a redirection's descriptor
        cmd.fd = None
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

    def dollar(self, w, in_double=False):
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
        elif n == '"' and not in_double:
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
            return ("arr", "") if n in "@*" else ("var", n if n.isdigit() else "")
        self.i += 1
        return ("lit", "$")

    def brace(self):
        """${...}: the part it gives, expansion(); with a default (${x:-w}, ${4-w}, ${x:=w}) the larger of the two."""
        at = self.i
        m = DEFAULT.match(self.t, at + 2)
        if m:
            self.i = m.end()
            d, v = Word(self.line()), Word(self.line())
            while (c := self.ch()) != "}":
                if c is None:
                    self.fail("a ${ is not closed", at)
                self.part(c, d)
            self.i += 1
            v.segs.append(expansion(m.group(1)))
            return ("any", (v, d))
        self.i += 2
        while (c := self.ch()) != "}":  # a bare { nests nothing in bash; a ${ inside is read whole below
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
        self.i += 1
        return expansion(self.t[at + 2:self.i - 1])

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
                self.dollar(w, in_double=True)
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


def expansion(inner):
    """The part a ${inner} gives: the name it expands ("var"; $N's number, 1 for ${!#}), an array's ("arr"; "" for
    "$@", also "${@:2}"), or a number ("lit" 0: ${#x}, ${!x})."""
    m = NAME.match(inner)
    if m and inner[m.end():].startswith(("[@]", "[*]")):
        return ("arr", m.group(0))
    if inner in ("@", "*") or inner.startswith(("@:", "*:")):
        return ("arr", "")
    if inner == "!#":  # the last argument: in a helper, any of its call's arguments ($1 from the 1st on)
        return ("var", "1")
    n = POS.match(inner)
    if n:
        return ("var", n.group(0))
    return ("var", m.group(0)) if m and not inner.startswith(("#", "!")) else ("lit", "0")


def jq_programs(args):
    """The words of a jq call's args that can be its program: the first that is not an option or an option's value;
    none with -f. After an array expansion ("${a[@]}", "$@") the options it holds are not known, so each word after it
    that is not an option or an option's value can be the program. The array expansion is in the list too (it can hold
    the program; its size is 0, but a helper's "$@" there takes its caller's program, Calls)."""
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
            out.append(args[i])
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


def read(p, assigns, cmds):
    """Reads file p: each assignment into assigns, each command into cmds as (its words, the name of its function or
    None)."""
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
                place(a[2], where, (p, w.line))
                assigns.setdefault(key(a[0], where), []).append((a[1], a[2], where))
        jqran_assign(p, r, words, assigns)
        for w in words:
            w.where = (p, r.scope(w.line))
            w.at = (p, w.line)
            place(w.segs, w.where, w.at)
        s = r.scope(words[0].line) if words else 0
        cmds.append((words, r.names[s - 1] if s else None))


def place(segs, where, at):
    """Sets where and at on each word of an "any" in the parts segs (a default, Reader.brace()), as read() does."""
    for x in (x for k, v in segs if k == "any" for x in v):
        x.where, x.at = where, at
        place(x.segs, where, at)


def held(segs, where, at):
    """A word of the parts segs, read in where (file, scope), reported at at."""
    w = Word(at[1])
    w.segs = list(segs)
    w.where = where
    w.at = at
    return w


class Inline:
    """Each word with each name of its function's own whose value holds the function's arguments ($N, "$@") put in
    as its values ("any" of the values each assignment gives, then each append's), so form() reaches a helper's
    argument held in a name (`local f=$2; jq ... "...$f"`). Its size stays the name's: the largest value, plus each
    append."""

    def __init__(self, assigns):
        self.assigns = assigns
        self.memo = {}

    def values(self, k):
        if k not in self.memo:
            self.memo[k] = []  # a name whose value holds itself adds nothing more
            self.memo[k] = [(add, self.word(held(s, at, (at[0], 0)))) for add, s, at in self.assigns.get(k, [])]
        return self.memo[k]

    def word(self, w):
        segs = []
        for k, v in w.segs:
            vals = self.values(key(v, w.where)) if k == "var" and NAME.fullmatch(v) and not SHARED.fullmatch(v) else []
            if any(own(x) for _, x in vals):
                segs.append(("any", tuple(x for add, x in vals if not add)))
                segs += [("any", (x,)) for add, x in vals if add]
            elif k == "any":  # a name or $N with its default (Reader.brace()): each of the two put in the same way
                segs.append((k, tuple(self.word(x) for x in v)))
            else:
                segs.append((k, v))
        return w if segs == w.segs else held(segs, w.where, w.at)


def own(w):
    """Whether word w holds its function's own arguments: "$@", or $N (also in a name that holds them, Inline)."""
    if w.owns is None:
        w.owns = w.segs == SPLICE or any(k == "var" and POS.fullmatch(v) or k == "any" and any(own(x) for x in v)
                                         for k, v in w.segs)
    return w.owns


# A formula is a size in a function's own arguments: (fixed bytes, the N of each $N it holds, least first), each $N
# the largest of the arguments from the Nth on.
def fadd(a, b):
    return (a[0] + b[0], tuple(sorted(a[1] + b[1])))


def fmax(fs):
    """A formula no less than each of fs: the largest fixed bytes, and at each place of the $N taken (least first) the
    least N there (the arguments from an earlier N hold those of each later one)."""
    fs = list(fs)
    if not fs:
        return (0, ())
    w = max(len(f[1]) for f in fs)
    return (max(f[0] for f in fs), tuple(min(f[1][k] for f in fs if len(f[1]) > k) for k in range(w)))


def form(w, sizes):
    """The formula of word w: each $N, "$@" in it (any of the arguments) and each name that holds them (Inline) by
    its N, each other part measured (Sizes)."""
    if w.formula is None:
        f = (0, ())
        for k, v in w.segs:
            if k == "var" and POS.fullmatch(v):
                t = (0, (int(v),))
            elif k == "arr" and v == "":
                t = (0, (1,))
            elif k == "any":
                t = fmax(form(x, sizes) for x in v)
            else:
                t = (sizes.of([(k, v)], w.where), ())
            f = fadd(f, t)
        w.formula = f
    return w.formula


def apply(f, args, sizes):
    """Formula f of a helper, for a call with arguments args: its formula in the caller's own arguments. $N is the
    largest of args from the Nth on (a shift before it is not followed)."""
    out = (f[0], ())
    for n in f[1]:
        out = fadd(out, fmax(form(x, sizes) for x in args[n - 1:]))
    return out


def by_name(cmds):
    """Each word of the commands with a text of its own (any word can be a call), by that text: [(the word, the
    command's words, its index there, the command's function)]."""
    out = {}
    for words, fn in cmds:
        for j, w in enumerate(words):
            t = w.lit()
            if t:
                out.setdefault(t, []).append((w, words, j, fn))
    return out


class Calls:
    """Each jq program's size, with its place (out: [((file, line), bytes)]). Of each jq call, and of each call of a
    helper (a function whose jq call can take its own arguments as the program: "$@", $N, or a name that holds them,
    Inline), followed DEPTH helpers deep. A helper is kept as the formulas of its programs and whether its "$@" can
    be one."""

    def __init__(self, cmds, assigns, sizes):
        self.sizes = sizes
        self.out = []
        self.forms = {}  # a helper's name: the formulas of its programs
        self.new = ({}, set())  # the formulas, and the helpers whose "$@" can be a program, found in the last round
        inline = Inline(assigns)
        self.named = by_name([([inline.word(w) for w in words], fn) for words, fn in cmds])
        for _, words, j, fn in self.named.get("jq", []):
            self.take(jq_programs(words[j + 1:]), fn)
        splice = set()
        for _ in range(DEPTH):
            fs, ss = self.new[0], self.new[1] - splice
            if not fs and not ss:
                break
            splice |= ss
            self.new = ({}, set())
            for name in set(fs) | ss:
                self.round(name, fs.get(name, ()), name in ss)

    def round(self, name, fs, spliced):
        """Each call of helper name, for its formulas fs and, when spliced, its "$@"."""
        for w, words, j, fn in self.named.get(name, []):
            for f in fs:
                self.result(apply(f, words[j + 1:], self.sizes), fn, w.at)
            if spliced:  # the call's arguments after an array expansion (a shift is not followed)
                self.take(jq_programs([UNKNOWN, *words[j + 1:]]), fn)

    def take(self, progs, fn):
        """Programs progs of a jq call (or a helper's "$@") in function fn."""
        for p in progs:
            self.out.append((p.at, self.sizes.word(p)))  # its own size, each $N as 0
            if fn and own(p) and p.segs == SPLICE:
                self.new[1].add(fn)
            elif fn and own(p):
                self.result(form(p, self.sizes), fn, p.at)

    def result(self, f, fn, at):
        """Formula f of a program at place at in function fn: its size when it takes none of fn's arguments (or fn is
        none), else one of fn's own formulas."""
        if not fn or not f[1]:
            self.out.append((at, f[0]))
        elif f not in self.forms.setdefault(fn, set()):
            self.forms[fn].add(f)
            self.new[0].setdefault(fn, set()).add(f)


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
            elif kind == "any":
                total += max((self.word(w) for w in v), default=0)
        return total

    def word(self, w):
        """The size of word w, once: its parts are not changed after it is measured."""
        if w.size is None:
            w.size = self.of(w.segs, w.where)
        return w.size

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
    cmds = []
    for p in paths:
        read(p, assigns, cmds)
    sizes = Sizes(assigns)
    order = {p: i for i, p in reversed(list(enumerate(paths)))}
    found = {}  # a place met again (a helper's program at each call, a helper of more than one formula): its largest
    for at, n in Calls(cmds, assigns, sizes).out:
        if n > LIMIT:
            found[at] = max(n, found.get(at, 0))
    return [f"{p}:{line}: the jq program here is {n} bytes as one argument, over {LIMIT}: give it to jq with -f <file>"
            for (p, line), n in sorted(found.items(), key=lambda x: (order[x[0][0]], x[0][1]))]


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

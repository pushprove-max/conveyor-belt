# SPDX-License-Identifier: Apache-2.0
"""The one reader of Markdown code fences: unfenced(text) is the text without its fenced code blocks, and with mark
it keeps each line and marks the fenced ones. The filing hook and every issue check (pylib/foreman/, which
imports it; unfenced() of lib/issueform.sh, which runs this file) and the benefit hold (lib/benefit.sh through unfenced(), and
snapshot/benefitwait.py, which imports it) and the readers of a slice's note (ownbodied() of lib/grow.sh through
unfenced(), for the pick and the split checks, and snapshot/upnext.py, which imports it) read fences only here.

A fence is a line of three or more backticks or tildes, up to three spaces before them; an opener of backticks has no
backtick after them (Markdown). The block ends at a line of that fence character at least as often with nothing after
it, or at the end of the text. With inline (text written in a shell quote, as `--body '...'`) a fence may also follow
the quote that opens the body (and up to three spaces); that block also ends where its quote closes (the next quote of
that kind with no backslash before it), and a closing fence may be followed by the closing quote, where the text goes
on after it: quote is that quote, or empty for either. Without inline (a here-document or a body file, whose text is
Markdown as written) a quote is no part of a fence. A fence may follow list markers (`- `, `* `, `+ `, `1. `, `1) `,
nested too); its block then holds the lines indented at least as far as the item's text (blank lines too), and a line
indented less ends it, as it ends the item. Its closing fence is read after that indent. A fence on a later line of the
item, indented at least as far as its text, is in the item in the same way, and in the outer item when it is indented
less than a nested one. A thematic break (`***`, also `* * *`, which is no list item) ends the list and the paragraph
before it. A tab indents to the next multiple of four columns,
after a list marker too. An ordered marker that does not start at 1 is no list marker on a line that goes on a
paragraph (outside a list), as such a list cannot interrupt the paragraph. With mark each line is kept: a line in a
block gets \\x01 before it and its opening fence \\x02, and its closing fence stays as it is. With code a line of
indented code outside a block is left out too: a line indented four columns past the text of the list items it is in,
where no paragraph goes on (after a blank line, a heading or other indented code, or at the start of a list item); a
line so indented just after paragraph text goes on that paragraph and is kept. The readers of a slice's note use it, so
a note an issue pastes as code is not the issue's own.

The reader reads only the shapes above, and refuses a text with any other shape it would have to read to find the
fences (Unparsed, which names the line): a carriage return (GitHub reads it as a line end, this reader does not), and,
outside a block, a line that starts an HTML block or comment (after its indent and list markers: `<!--`, `<?`, `<!X`,
`<![CDATA[`, `<script`, `<pre`, `<style`, `<textarea`, a block tag such as `<details>` or `</div>`, or a whole tag alone
on its line, also after paragraph text), inside which GitHub reads no fence and shows no heading; and, outside a block,
a code fence in a quote (`> ````, after its indent and list markers), which GitHub shows as code. A `<` that starts no
HTML block (`<5 s`, `<home path>/x`, a tag inside a line of text) is read as text, as GitHub reads it.

Usage: python3 fences.py <inline 0|1> <quote> [<mark 0|1> [<code 0|1>]]: the text on stdin (never in the arguments, which any local
account can read: an issue body can be private), each line it keeps on stdout with a \\n after it; exit 2 with the
refusal (`line <n>: ...`; with mark, the benefit hold's line HELD that holds it) on stdout when it refuses the text,
and exit 64 for a wrong argument (code 1 goes with mark 0 only)."""
import re
import sys

# An ordered marker has one to nine digits (CommonMark 5.2): `1234567890.` is paragraph text.
ITEM = re.compile(r" {0,3}(?:[-*+]|[0-9]{1,9}[.)])[ \t]")
HEADING = re.compile(r" {0,3}#{1,6}(?:[ \t]|$)")
BREAK = re.compile(r" {0,3}(?:(?:\*[ \t]*){3,}|(?:-[ \t]*){3,}|(?:_[ \t]*){3,})$")
SETEXT = re.compile(r" {0,3}=+[ \t]*$")
HEREDOC = re.compile(r".*<<-?[ ]*[\"']?[A-Za-z_][A-Za-z_0-9]*[\"']?[ ]*\)*[ ]*$")
# The starts of an HTML block (CommonMark 0.31, 4.6), each read from the line after its indent and list markers: types
# 1 to 6, and type 7, a whole open or closing tag alone on its line, which cannot go on a paragraph.
BLOCKS = ("address|article|aside|base|basefont|blockquote|body|caption|center|col|colgroup|dd|details|dialog|dir|div|dl|"
          "dt|fieldset|figcaption|figure|footer|form|frame|frameset|h1|h2|h3|h4|h5|h6|head|header|hr|html|iframe|legend|"
          "li|link|main|menu|menuitem|nav|noframes|ol|optgroup|option|p|param|search|section|summary|table|tbody|td|"
          "tfoot|th|thead|title|tr|track|ul")
HTML = re.compile(r"<(?:(?:script|pre|style|textarea)(?:[ \t>]|$)|!--|\?|![A-Za-z]|!\[CDATA\[|/?(?:" + BLOCKS
                  + r")(?:[ \t]|/?>|$))", re.IGNORECASE)
ATTR = r"""[ \t]+[A-Za-z_:][A-Za-z0-9_.:-]*(?:[ \t]*=[ \t]*(?:[^ \t"'=<>`]+|'[^']*'|"[^"]*"))?"""
TAG7 = re.compile(r"(?:<[A-Za-z][A-Za-z0-9-]*(?:" + ATTR + r")*[ \t]*/?>|</[A-Za-z][A-Za-z0-9-]*[ \t]*>)[ \t]*$")
# A code fence in a quote (`> ````, nested quotes and list markers too), which GitHub shows as code: the reader reads no
# quote's fences, so it refuses the text. Bug: such a line was read as text, so a path in the quoted block counted as
# named outside a fence (the lint gate's waiver of the owner's yes).
QFENCE = re.compile(r" {0,3}>[ \t>]*(?:(?:[-*+]|[0-9]{1,9}[.)])[ \t]+[ \t>]*)*(?:`{3}|~{3})")
QUOTE = "a code fence in a quote (%s), which GitHub shows as code: the reader does not read a quote's fences. Take the fence out of the quote"
CR = "a carriage return (CR): the reader reads only LF line ends. Save the text with LF line ends"
TAG = ("a line that starts an HTML block or comment (%s), inside which GitHub reads no code fence and shows no heading: "
       "the reader does not read HTML. Put the text in backticks or take the HTML out")
# The benefit hold's line for a text the reader refuses (lib/benefit.sh through main() with mark, and
# snapshot/benefitwait.py): %s is the refusal, which names the line.
HELD = "conveyor: the benefit hold reads no fence in a text, so it stays held and gives no yes: %s"


class Unparsed(ValueError):
    """A text the reader refuses: line is its 1-based line number, and str() is `line <n>: <what is there>`."""

    def __init__(self, line, what):
        super().__init__(f"line {line}: {what}")
        self.line = line


def blank(x):
    return x.strip(" \t") == ""


def tab(v, ch):
    return v + 1 if ch == " " else v + 4 - v % 4


def col(x):
    """The column of the first character of x that is not a space or a tab."""
    v = 0
    for ch in x:
        if ch not in " \t":
            break
        v = tab(v, ch)
    return v


def cut(x, w):
    """x without w columns of its indent (a tab that goes past them leaves its rest as spaces)."""
    i = v = 0
    while v < w and i < len(x) and x[i] in " \t":
        v = tab(v, x[i])
        i += 1
    return " " * min(max(v - w, 0), 3) + x[i:]


def strip(x):
    """x without up to 3 leading spaces."""
    i = 0
    while i < 3 and x[i:i + 1] == " ":
        i += 1
    return x[i:]


class Reader:
    """One read of a text. Each attribute has the name of the awk variable it stood for (the reader was an awk
    program): W is the width of the list markers of the line read last, W1 the width of its first and I1 the indent of
    that first marker, M the width of each marker with those before it; S the indents of the text of the open list items,
    outer first; P: the line before goes on a paragraph; L: that paragraph is in a list, the text of whose last
    outermost item is at LI; open, n and oq: the fence character, length and quote of the open block; fq: the quote
    the fence read last follows."""

    def __init__(self, inline, quote, mark, code=False):
        self.inline, self.bq, self.mark, self.code = inline, quote, mark, code
        self.icode = False  # the line read last is indented code (para())
        self.W = self.W1 = self.I1 = self.LI = 0
        self.M, self.S = [], []
        self.P = self.L = self.Q = False  # Q: P as Markdown reads it (para())
        self.open, self.n, self.oq, self.fq, self.c, self.base = "", 0, "", "", "", ""

    def isq(self, c):
        return (c in ("'", '"')) if self.bq == "" else c == self.bq

    def item(self, x, para, b=0):
        """x without its list markers; W is the width they take (0 when none). Five spaces or more after a marker start
        an indented code block, so only the first of them goes on the marker. With para x goes on a paragraph, so a
        first ordered marker that does not start at 1 is none. b is the column x starts at in its line, which a tab
        after a marker is read from."""
        self.W, self.M = 0, []
        # A thematic break (`* * *`, `- - -`) is no list marker: CommonMark reads such a line as the break.
        while not BREAK.match(x) and (g := ITEM.match(x)):
            r = g.end() - 1
            m = x[:r]
            if not self.W and para and re.match(r" *[0-9]", m) and not re.match(r" *0*1[.)]", m):
                break
            # The gap after the marker is read as the spaces it takes: a tab in it goes to the next multiple of four.
            v, i = b + self.W + r, r
            while i < len(x) and x[i] in " \t":
                v = tab(v, x[i])
                i += 1
            x = m + " " * max(v - b - self.W - r, 0) + x[i:]
            r = len(m)
            s = len(x[r:]) - len(x[r:].lstrip(" "))
            r += 1 if s > 4 else s
            if not self.W:
                self.W1, self.I1 = r, len(m) - len(m.lstrip(" "))
            self.W += r
            self.M.append(self.W)
            x = x[r:]
        return x if self.W else strip(x)

    def lazy(self, x):
        """True when x (a line indented less than the item it would be in, without the indent of the items it is in)
        goes on the paragraph of the line before: it is no fence, heading, thematic break or list item."""
        if not self.P:
            return False
        if BREAK.match(x):
            return False
        x = strip(x)
        if re.match(r"[`~]|#{1,6}(?:[ \t]|$)", x):
            return False
        self.item(x, False)
        return not self.W

    def fence(self, line):
        """The line from its fence, or "" when none starts in it; c is the line without its indent and list markers. A
        line is in each open list item it is indented at least as far as, so it is read after the indent of the last
        of them. A line indented less than an item that is no paragraph text going on ends that item."""
        self.fq = ""
        k = len(self.S)
        if not blank(line):
            while k > 0 and self.S[k - 1] > col(line):
                k -= 1
            if k < len(self.S) and not self.lazy(cut(line, self.S[k - 1] if k else 0)):
                del self.S[k:]
        w = self.S[k - 1] if k else 0
        x = cut(line, w) if w else line
        c = self.item(x, self.P and not self.L, w)
        # base is the line in its item, before the up to three spaces item() strips: a break or an underline is read
        # from it, so a line indented four columns (`    ***`) goes on the paragraph.
        self.c, self.base = c, c if self.M else x
        self.W += w
        self.S += [w + m for m in self.M]
        w, w1, i1 = self.W, self.W1, self.I1
        if c[:1] in ("`", "~") and c:
            return c
        if self.inline:
            for i in range(len(line) - 1):
                if self.isq(line[i]) and (i == 0 or line[i - 1] in " \t$<"):
                    c = self.item(line[i + 1:], False)
                    if c[:1] in ("`", "~") and c:
                        self.fq = line[i]
                        return c
        self.W, self.W1, self.I1 = w, w1, i1
        return ""

    def qend(self, s, cq):
        """Where (1-based) the first quote cq with no backslash before it is in s, or 0 when none is."""
        i = 0
        while i < len(s):
            if s[i] == "\\":
                i += 1
            elif s[i] == cq:
                return i + 1
            i += 1
        return 0

    def para(self, rec):
        """P, L and LI after rec, a line that is no fence. A thematic break, and a `=` underline under a paragraph (a
        Setext heading), end the paragraph, so an ordered list that does not start at 1 can start on the next line. A
        line indented four columns in its item with no paragraph open, or at the start of a new list item (which no
        paragraph of the item before goes on), is indented code: it ends any paragraph and opens none, so a `=` line
        after it is text, not an underline."""
        self.icode = not blank(rec) and (not self.Q or bool(self.M)) and col(self.base) >= 4
        if blank(rec) or HEADING.match(rec) or BREAK.match(self.base) or (
                self.P and not self.M and SETEXT.match(self.base)) or (
                (not self.P or self.M) and col(self.base) >= 4):
            self.P = False
        elif self.W:
            if not self.L or self.I1 < self.LI:
                self.LI = self.W1
            self.P = self.L = True
        else:
            if not self.P and col(rec) < self.LI:
                self.L = False
            self.P = True
        # Q is P as Markdown reads it: a here-document line does not end a paragraph there, so an indented line after
        # it is that paragraph's text, not indented code. Bug: a `<<EOF` line ended the paragraph, and the code read
        # dropped the slice note indented under it.
        self.Q = self.P
        # The line that opens a here-document ends the command text: the body starts a new paragraph.
        if not self.inline and HEREDOC.match(rec):
            self.P = False

    def outside(self, no, rec, line, out):
        """Read line (rec, line no of the text, or the rest of it after a block's closing quote) outside a block: put
        what is kept of it in out. Returns the rest of the line to read again, or None when it is read."""
        c = self.fence(line)
        ch = c[:1]
        k = len(c) - len(c.lstrip(ch)) if ch else 0
        if not (k >= 3 and not (ch == "`" and "`" in c[k:])):
            # A tag alone on its line is refused also after paragraph text: whether it starts a block hangs on how
            # the lines before end a paragraph, so a wrong read of them can never hide a block.
            if HTML.match(self.c) or TAG7.match(self.c):
                raise Unparsed(no, TAG % self.c[:40])
            if QFENCE.match(self.c):
                raise Unparsed(no, QUOTE % self.c[:40])
            self.para(rec)
            if not (self.code and self.icode):
                out.append(line)
            return None
        self.open, self.n, self.oq, self.P, self.Q = ch, k, self.fq, False, False
        if self.W:
            if not self.L or self.I1 < self.LI:
                self.LI = self.W1
            self.L = True
        # A block after a quote can end on its own line, at its closing quote: read on from that quote. The rest of
        # the opening line is its info string, never a closing fence (`~~~ ~~~` stays open).
        j = self.qend(c[k:], self.oq) if self.oq else 0
        if not j:
            if self.mark:
                out.append("\x02" + line)
            return None
        self.open = ""
        return c[k:][j - 1:]

    def inside(self, line, out):
        """Read line in the open block: put what is kept of it in out. Returns the rest of the line to read again
        (after the closing quote of the block), or None when it is read."""
        # A closing fence is up to three columns past the item indent, tabs counted to their column.
        c = line.lstrip(" \t") if col(line) - self.W < 4 else line
        k = len(c) - len(c.lstrip(self.open))
        r = c[k:].lstrip(" \t")
        if k >= self.n and (r == "" or (self.inline and self.isq(r[:1]) and r)):
            self.open = ""
            if r:
                out.append(r)
            elif self.mark:
                out.append(line)
            return None
        # The quote that the block follows ends its text, so the block ends there too: the rest of the line is read
        # again from that quote.
        j = self.qend(line, self.oq) if self.oq else 0
        if not j:
            if self.mark:
                out.append("\x01" + line)
            return None
        self.open = ""
        return line[j - 1:]

    def record(self, no, rec, out):
        """Read the line rec (line no of the text) and put what is kept of it in out."""
        # A line indented less than the list item of an open fence ends the item, and its block with it.
        if self.open and self.W > 0 and not blank(rec) and col(rec) < self.W:
            self.open = ""
        line = rec
        while line is not None:
            line = self.inside(line, out) if self.open else self.outside(no, rec, line, out)


def unfenced(text, inline=False, quote="", mark=False, code=False):
    """The lines of text kept (see the module's text), each with a \\n after it: text is read as a line a \\n, and a
    last \\n ends its last line. With code, indented code is left out too. Raises Unparsed on a shape the reader does
    not read."""
    if "\r" in text:
        raise Unparsed(text[:text.index("\r")].count("\n") + 1, CR)
    recs = text.split("\n")
    if recs[-1] == "":
        recs.pop()
    r, out = Reader(inline, quote, mark, code), []
    for no, rec in enumerate(recs, 1):
        r.record(no, rec, out)
    return "".join(y + "\n" for y in out)


def main(argv):
    # code goes with mark 0 only: a marked text keeps each line.
    if len(argv) not in (2, 3, 4) or argv[0] not in ("0", "1") or any(x not in ("0", "1") for x in argv[2:]) or argv[2:] == ["1", "1"]:
        sys.stdout.write("usage: fences.py <inline 0|1> <quote> [<mark 0|1> [<code 0|1>]]\n")
        return 64
    text = sys.stdin.buffer.read().decode("utf-8", "surrogateescape")
    mark = len(argv) >= 3 and argv[2] == "1"
    try:
        got = unfenced(text, argv[0] == "1", argv[1], mark, len(argv) == 4 and argv[3] == "1")
    except Unparsed as e:
        got, rc = (HELD % e if mark else str(e)) + "\n", 2
    else:
        rc = 0
    sys.stdout.buffer.write(got.encode("utf-8", "surrogateescape"))
    return rc


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

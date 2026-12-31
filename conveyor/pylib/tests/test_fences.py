# SPDX-License-Identifier: Apache-2.0
"""pylib/fences.py, the one reader of Markdown code fences (pylib/foreman/ imports it for the filing hook and the
issue checks, and unfenced() of lib/issueform.sh runs it for gh_write and conveyor.sh parts; the benefit hold reads it through lib/benefit.sh and snapshot/benefitwait.py): one corpus
of the fence cases of the filing hook and the benefit hold, each run in this process, and the shapes it refuses.
Run by conveyor/unit/unit.sh when pylib/fences.py changes: PYTHONPATH=conveyor python3 -S -m unittest."""
# unit: conveyor/pylib/fences.py
# unit: conveyor/pylib/daemon.py
# unit: conveyor/pylib/tests/rpchelp.py
import io
import socket
import struct
import subprocess
import sys
import unittest
from unittest import mock

from pylib import daemon, fences
from pylib.snapshot import upnext
from pylib.tests import rpchelp

# (the bug the case catches, inline, quote, mark, the text, what unfenced() keeps of it). The text is given as the shell
# gives it (a here-string: the text and a \n). Each kept text is what the awk reader the module took the place of gave,
# so a case that fails is a change of what the hook and the hold read.
CORPUS = [
    # The cases of filing-cause.test.sh.
    ("text after a closing tilde fence was not read on",
     0, "", 0, "a\n~~~\nx\n~~~\nb\nc",
     "a\nb\nc\n"),
    ("text after a closing backtick fence was not read on",
     1, "", 0, "a\n```\nx\n```\nb",
     "a\nb\n"),
    ("an inline body's closing quote did not end the block, or its opener was not found",
     1, "'", 0, "x $'```md\ny\n```'\nafter",
     "'\nafter\n"),
    ("a here-document fence was closed by a quote, or not by the real fence",
     0, "", 0, 'a\n```\nx\n```"\ny\n```\nz',
     "a\nz\n"),
    ("a double quote ended a block of a single-quoted body",
     1, "'", 0, "x $'~~~\n~~~\"\nz\n~~~'\nafter",
     "'\nafter\n"),
    ("a backtick opener with a backtick in its info string hid text",
     0, "", 0, "a\n``` `x`\nb",
     "a\n``` `x`\nb\n"),
    ("a fence in a nested list item was not hidden, or not closed after the item's indent",
     0, "", 0, "a\n- * ~~~\n    x\n\n    y\n    ~~~\n    z\nb",
     "a\n    z\nb\n"),
    ("a tab counted as no indent, so a tab-indented line in the item ended its block early",
     0, "", 0, "- ~~~\n\tx\n  y\n  ~~~\nb",
     "b\n"),
    ("a fence four columns past the item indent (a tab between spaces) closed its block",
     0, "", 0, "- ~~~\n  \t  ~~~\n  x\n  ~~~\nb",
     "b\n"),
    ("a line indented less than the list item did not end its block",
     0, "", 0, "- ```\n  x\nb\n- c",
     "b\n- c\n"),
    ("a fence on a later line of a list item was not read after the item's indent, so it hid no block",
     0, "", 0, "- Example:\n    ~~~\n  x\n    ~~~\nb",
     "- Example:\nb\n"),
    ("a list item went on past a paragraph that ended it, so a fence 4 columns in hid text",
     0, "", 0, "- a\n\nb\n    ~~~\nx",
     "- a\n\nb\n    ~~~\nx\n"),
    ("the marked form did not mark each fenced line (a block in a list item, and one left open at the end)",
     0, "", 1, "a\n- ~~~\n  x\n\n  ~~~\nb\n```\ny",
     "a\n\x02- ~~~\n\x01  x\n\x01\n  ~~~\nb\n\x02```\n\x01y\n"),
    # The fence cases of the benefit hold's tests (benefit.test.sh, test_snapshot_more.py), in the marked form it reads.
    ("a claim only a backtick fence holds was read as outside it",
     0, "", 1, "Fix the docs.\n\n```\nBenefit: Not measured.\n```",
     "Fix the docs.\n\n\x02```\n\x01Benefit: Not measured.\n```\n"),
    ("a claim only a tilde fence holds was read as outside it",
     0, "", 1, "Fix the docs.\n\n~~~\nGuards: No live case.\n~~~",
     "Fix the docs.\n\n\x02~~~\n\x01Guards: No live case.\n~~~\n"),
    ("a claim only a list item's fence holds was read as outside it",
     0, "", 1, "Fix the docs.\n\n- An example:\n  ```\n  Benefit: Not measured.\n  ```",
     "Fix the docs.\n\n- An example:\n\x02  ```\n\x01  Benefit: Not measured.\n  ```\n"),
    ("a claim after a closed fence was read as fenced",
     0, "", 1, "Speed up the cache.\n\n```\nBenefit: Saves 2 s.\n```\nBenefit: Not measured.",
     "Speed up the cache.\n\n\x02```\n\x01Benefit: Saves 2 s.\n```\nBenefit: Not measured.\n"),
    ("a quoted line after a closed fence was read as fenced",
     0, "", 1, "Fix the docs.\n```\nBenefit: Not measured.\n```\n> Benefit: Not measured.",
     "Fix the docs.\n\x02```\n\x01Benefit: Not measured.\n```\n> Benefit: Not measured.\n"),
    ("a thematic break in a list item (indented as far as its text) ended the item, so its fence after it was not read",
     0, "", 1, "Fix the docs.\n\n- Example:\n\n  ***\n\n    ~~~\n    Benefit: Not measured.\n    ~~~",
     "Fix the docs.\n\n- Example:\n\n  ***\n\n\x02    ~~~\n\x01    Benefit: Not measured.\n    ~~~\n"),
    # Right after the item's text, so only the break (not a blank line) can end the list: read as a lazy line, it
    # would leave the item open and mark the 4-space fence after it.
    ("a thematic break at the left margin did not end the list, so an indented fence after it was read in the item",
     0, "", 1, "Fix the docs.\n\n- Example:\n***\n    ~~~\n    Benefit: Not measured.\n    ~~~",
     "Fix the docs.\n\n- Example:\n***\n    ~~~\n    Benefit: Not measured.\n    ~~~\n"),
    # A break or an underline ends the paragraph, so an ordered list that does not start at 1 can start after it.
    ("a `***` indented four columns was read as a break, so the paragraph ended and `2. ~~~` opened a fence",
     0, "", 1, "Notes\n    ***\n2. ~~~\nx", "Notes\n    ***\n2. ~~~\nx\n"),
    ("a Setext `=` underline was read as paragraph text, so the fence in the `2.` item after it was not read",
     0, "", 1, "Example\n=======\n2. ~~~\n   x", "Example\n=======\n\x022. ~~~\n\x01   x\n"),
    ("indented code opened a paragraph, so the `=` line after it was read as an underline and `2. ~~~` opened a fence",
     0, "", 1, "Fix the docs.\n\n    Example\n=======\n2. ~~~\n   ## Cause",
     "Fix the docs.\n\n    Example\n=======\n2. ~~~\n   ## Cause\n"),
    ("indented code starting a new item kept the item before's paragraph, so `=` was an underline and `2. ~~~` a fence",
     0, "", 1, "Fix the docs.\n\n- First item\n-     Example\n=======\n2. ~~~\n   ## Cause",
     "Fix the docs.\n\n- First item\n-     Example\n=======\n2. ~~~\n   ## Cause\n"),
    ("a ten-digit `1234567890.` was read as a list marker, so it ended the paragraph and the fence after was not read",
     0, "", 1, "- First item\n  1234567890.     Example\ncontinued\n    ~~~\n  ## Cause\n    ~~~",
     "- First item\n  1234567890.     Example\ncontinued\n\x02    ~~~\n\x01  ## Cause\n    ~~~\n"),
    ("a lazy `***` indented four columns past the outer item ended the inner item, so its fence was not read",
     0, "", 1, "- 1.    a\n      ***\n        ~~~\n        x\n        ~~~",
     "- 1.    a\n      ***\n\x02        ~~~\n\x01        x\n        ~~~\n"),
    ("a lazy line ended the list item, so the fence on the line after it was read as indented code",
     0, "", 1, "Fix the docs.\n\n- Example of the text\nthe docs keep:\n    ~~~\n    Benefit: Not measured.\n    ~~~",
     "Fix the docs.\n\n- Example of the text\nthe docs keep:\n\x02    ~~~\n\x01    Benefit: Not measured.\n    ~~~\n"),
    ("a blockquote did not end the list item, so an indented fence after it was read in the item",
     0, "", 1, "- a\n> note\n    ~~~\n    x\n    ~~~",
     "- a\n> note\n    ~~~\n    x\n    ~~~\n"),
    ("marks already in the text changed which lines are fenced",
     0, "", 1, "Fix the docs.\n\x02~~~\n\x01Benefit: Not measured.\nGuards: No live case.\n~~~",
     "Fix the docs.\n\x02~~~\n\x01Benefit: Not measured.\nGuards: No live case.\n\x02~~~\n"),
    ("an empty block did not close, so the claim after it read as fenced",
     0, "", 1, "Fix the docs.\n\n~~~\n~~~\nBenefit: Not measured.",
     "Fix the docs.\n\n\x02~~~\n~~~\nBenefit: Not measured.\n"),
    ("a block left open lost its blank lines at the end",
     0, "", 1, "Fix the docs.\n\n~~~\nBenefit: Not measured.\n\n\n",
     "Fix the docs.\n\n\x02~~~\n\x01Benefit: Not measured.\n\x01\n\x01\n\x01\n"),
    ("a `<` before a digit was read as HTML",
     0, "", 1, "Fix the docs in <5 s.\n~~~\nBenefit: Not measured.\n~~~",
     "Fix the docs in <5 s.\n\x02~~~\n\x01Benefit: Not measured.\n~~~\n"),
    # A Markdown reader's own cases: a heading in a fence, in a quote, and two headings of one name.
    ("a heading in a fence was read as a heading",
     0, "", 0, "## Cause\n```\n## Cause\n```\nx",
     "## Cause\nx\n"),
    ("of two headings of one name, the second was lost",
     0, "", 0, "## Cause\nx\n## Cause\ny",
     "## Cause\nx\n## Cause\ny\n"),
    # The other rules of the module's text.
    (("an ordered marker that does not start at 1 was read as a list marker in a paragraph, so the fence after it was "
      "read in an item"),
     0, "", 0, "a\n2. ```\nx\n```\nb",
     "a\n2. ```\nx\n"),
    ("five spaces after a marker were read as the item's indent, so the indented code after them was a fence",
     0, "", 0, "-      ```\nx\n- ~~~\n  y\n  ~~~\nz",
     "-      ```\nx\nz\n"),
    ("the line that opens a here-document went on a paragraph, so an ordered marker after it was no marker",
     0, "", 0, "cat <<'EOF'\n3. ~~~\n   x\n   ~~~\nb",
     "cat <<'EOF'\nb\n"),
    # Odd data: an empty text, and one of a line break alone.
    ("an empty text gave a line", 0, "", 0, "", "\n"),
    ("a text of empty lines lost one", 0, "", 1, "\n", "\n\n"),
]

# (the bug the case catches, the text, the line the refusal must name, a part of its text). A refusal names the first
# line the reader cannot read.
REFUSED = [
    ("a CR, which GitHub reads as a line end, was read as part of the line", "a\nb\rc", 2, "a carriage return"),
    ("a CRLF line end left a fence open that GitHub closes", "```\r\nx\r\n```\r\nb", 1, "a carriage return"),
    ("an HTML comment, which GitHub shows nothing of, let a heading in it count as a section",
     "x\n\n<!--\n## Cause\n-->", 3, "starts an HTML block or comment (<!--)"),
    ("an HTML block in a list item hid its fence from GitHub but not from the reader", "- <details>\n  ```\n  x", 1,
     "(<details>)"),
    ("a closing block tag was read as text", "a\n\n</DIV>", 3, "(</DIV>)"),
    ("a processing instruction was read as text", "<?x\n```", 1, "(<?x)"),
    ("a tag alone on its line after a blank line (an HTML block up to the next blank line) was read as text",
     "a\n\n<email>\n```", 3, "(<email>)"),
    ("of two such lines, the second was named", "x\n\n<span class='a'>\n<div>", 3, "(<span class='a'>)"),
    # Whether a tag alone on its line starts a block hangs on how the line before ends a paragraph; the reader refuses
    # it after any line, so a wrong read of that line (a Setext underline read as text) cannot hide a block.
    ("a tag after a Setext underline was read as paragraph text, so the claim after the fence in it was fenced",
     "Example\n=======\n<span>\n~~~\n\nBenefit: Not measured.", 3, "(<span>)"),
    ("a tag after paragraph text was read as text", "x\n<b>\n<i>", 2, "(<b>)"),
    ("a tag after a thematic break in a list item was read as text", "- ***\n  <span>", 2, "(<span>)"),
    # A fence in a quote is code on GitHub; the reader reads no quote's fences (it read the quoted lines as text, so a
    # path in them counted as named outside a fence: the lint gate waived the owner's yes).
    ("a code fence in a quote was read as text", "x\n\n> ```\n> .conveyor/lint-traps.sh\n> ```", 3, "a code fence in a quote (> ```)"),
    ("a tilde fence in a nested quote in a list item was read as text", "- > > ~~~\n  > > x", 1, "a code fence in a quote"),
]

# Texts the reader reads, with a `<` in them: in a block, in indented code, inside a line, in a quote, and a `<` that
# starts no tag (`<home path>` is the privacy check's mark, privmask(), lib/issues.sh).
READ = [
    ("```\n<b>\n```\nz", "z\n"),
    ("    <b>\nz", "    <b>\nz\n"),
    ("a <b> c", "a <b> c\n"),
    ("> <!--\n> x", "> <!--\n> x\n"),
    ("<home path>/x failed\n<5 s", "<home path>/x failed\n<5 s\n"),
    ("<details2> is no block tag", "<details2> is no block tag\n"),
]


class Corpus(unittest.TestCase):
    def test_corpus(self):
        for why, inline, quote, mark, text, want in CORPUS:
            with self.subTest(why):
                got = fences.unfenced(text + "\n", bool(inline), quote, bool(mark))
                self.assertEqual(got, want, f"{why}: unfenced({text + chr(10)!r}, {inline}, {quote!r}, {mark})")

    def test_refused(self):
        for why, text, line, part in REFUSED:
            with self.subTest(why):
                with self.assertRaises(fences.Unparsed, msg=f"{why}: unfenced({text!r}) was not refused") as e:
                    fences.unfenced(text + "\n")
                self.assertEqual(e.exception.line, line, f"{why}: unfenced({text!r}) named {e.exception}")
                self.assertTrue(str(e.exception).startswith(f"line {line}: "), f"unfenced({text!r}): {e.exception}")
                self.assertIn(part, str(e.exception), f"unfenced({text!r}): {e.exception}")

    def test_read(self):
        # Bug it catches: a refusal of a `<` that starts no HTML block on GitHub would refuse a good body, such as one the
        # privacy check masked (a line that starts `<home path>`), and the engine could not file it.
        for text, want in READ:
            with self.subTest(text):
                self.assertEqual(fences.unfenced(text + "\n"), want, f"unfenced({text!r})")

    def test_kept(self):
        # Bug it catches (follow-up to #4522 F1, E1): spdwmove() relies on Reader.kept to tell when a line ends a list
        # item, including a 1-space fence after `- ` (col 1 < 2), a same-width replacement (`12. ` after `  - `), and
        # a blockquote (`>`) interrupting a paragraph without a blank line.
        def trace(lines):
            r, out, got = fences.Reader(False, "", True), [], []
            for no, rec in enumerate(lines, 1):
                r.record(no, rec, out)
                got.append((len(r.S), r.kept))
            return got

        self.assertEqual(trace(["- a", "", " ~~~", " x", " ~~~", "- b"]),
                         [(1, 0), (1, 1), (0, 0), (0, 0), (0, 0), (1, 0)])
        self.assertEqual(trace(["  - a", "12. b"]), [(1, 0), (1, 0)])
        self.assertEqual(trace(["- a", "> Note: keep", "- b"]), [(1, 0), (0, 0), (1, 0)])
        self.assertEqual(trace(["- a", "  - b", "  > Note: keep", "- c"]), [(1, 0), (2, 1), (1, 1), (1, 0)])
        self.assertEqual(trace(["- a", "  ~~~", "  x", "  ~~~", "- b"]),
                         [(1, 0), (1, 1), (1, 1), (1, 1), (1, 0)])


class Cli(unittest.TestCase):
    def run_main(self, argv, text):
        out = io.BytesIO()
        stdin = io.TextIOWrapper(io.BytesIO(text.encode("utf-8", "surrogateescape")), encoding="utf-8")
        stdout = io.TextIOWrapper(out, encoding="utf-8")
        with mock.patch.object(sys, "stdin", stdin), mock.patch.object(sys, "stdout", stdout):
            rc = fences.main(argv)
            stdout.flush()
        return rc, out.getvalue().decode("utf-8", "surrogateescape")

    def test_main(self):
        # Bug it catches: unfenced() (lib/issueform.sh) reads the reader's exit and output; a refusal that exits 0 lets
        # issueform() (gh_write's check) and `conveyor.sh parts` pass a body the reader cannot read, one that names no
        # line leaves the writer without the line to fix, and a byte that is not UTF-8 must come back as it went in.
        self.assertEqual(self.run_main(["0", "", "1"], "a\n~~~\n\udcffx\n"), (0, "a\n\x02~~~\n\x01\udcffx\n"))
        self.assertEqual(self.run_main(["0", ""], "a\n<!--\n"), (2, "line 2: " + fences.TAG % "<!--" + "\n"))
        # Bug it catches: the benefit hold (lib/benefit.sh, mark 1) printed its own copy of the hold line; it now prints
        # the reader's, the one snapshot/benefitwait.py prints too.
        self.assertEqual(self.run_main(["0", "", "1"], "a\n<!--\n"),
                         (2, fences.HELD % ("line 2: " + fences.TAG % "<!--") + "\n"))
        # Bug it catches: the loose read (code 2) with mark would keep a text the benefit hold must refuse.
        for argv in ([], ["2", ""], ["0", "", "x"], ["0", "", "1", "1"], ["0", "", "1", "2"], ["0", "", "2"]):
            with self.subTest(argv):
                self.assertEqual(self.run_main(argv, "a\n")[0], 64, f"main({argv}) took a wrong argument")

    def test_loose_html(self):
        # Bugs it catches (the review of the loose read), in both readers of a slice note: the pick's (ownbodied(),
        # lib/splithelpers.sh, runs main with code 2) and the snapshot's (upnext.ownlines). The lines of a comment left open on
        # its first line, which GitHub hides, were kept, so the note in it held the issue as a slice; and `- <span>`
        # after `- Work` was read as that paragraph's text, not a new item's HTML block, so its `~~~` hid the note
        # GitHub shows, and the slice lost its hold.
        note = "Follow-up of #2: slice 1 of 2. Conveyor card c1 split #2."
        for text, want in (("<!-- template\n\n    " + note + "\n-->", "<!-- template\n"),
                           ("- Work\n- <span>\n  ~~~\n  " + note + "\n  ~~~", "- Work\n- <span>\n  ~~~\n  " + note + "\n  ~~~\n"),
                           # Bugs it catches: an HTML block in a list item waited for a blank line, though an unindented
                           # line ends the item, so the note in the `~~~` fence after it was kept (`- <details>`, and
                           # `- <span>` after `- Work`); and `  2. <span>` in the item of `- Work` was read as a new
                           # list, not that paragraph's text, so its HTML block kept the note GitHub shows as code.
                           ("- <details>\n~~~\n" + note + "\n~~~", "- <details>\n"),
                           ("- Work\n- <span>\n~~~\n" + note + "\n~~~", "- Work\n- <span>\n"),
                           ("- Work\n  2. <span>\n  ~~~\n  " + note + "\n  ~~~", "- Work\n  2. <span>\n")):
            with self.subTest(text):
                self.assertEqual(self.run_main(["0", "", "0", "2"], text + "\n"), (0, want), f"main(code 2) on {text!r}")
                self.assertEqual(upnext.ownlines(text), want.rstrip("\n").split("\n"), f"ownlines({text!r})")


class HeldLine(unittest.TestCase):
    def test_open_fence(self):
        # Bug it catches (review E3 of self-heals list hf5a089b89a28): the Board's filedheld read the body's last line
        # with no fence reader, so a follow-up whose last line is the held line inside a fence never closed (GitHub
        # shows it as code) was marked held. The same line outside a fence, as askfiled() files it, still holds.
        line = "Filed held: it names the path conveyor/lib/. It starts once the owner releases it."
        fu = [{"name": "follow-up"}]
        xs = [{"number": 1, "title": "a", "body": f"Fix a.txt, as:\n```\n{line}", "labels": fu, "authorAssociation": "OWNER"},
              {"number": 2, "title": "b", "body": f"Split it\n\n{line}\n", "labels": fu, "authorAssociation": "OWNER"}]
        o = {"mode": "", "all": "all", "ctl": {}, "sh": 99, "ow": [], "fu": "follow-up", "prio": ["P0", "P1", "P2"], "area": "area:", "np": [],
             "guarded": [], "nobenefit": "benefit", "built": "built", "now": 1794312000, "shuts": ["closed by hand"]}
        got = upnext.upnext(xs, [], [], o)
        self.assertEqual([[x["number"], x["hold"]] for x in got], [[1, False], [2, True]])
        # Removing a trailing example must not make an earlier line the filing notice.
        xs[1]["body"] += "```\necho ok\n```"
        self.assertFalse(upnext.upnext(xs, [], [], o)[1]["hold"])


class Daemon(unittest.TestCase):
    def setUp(self):
        for p in (mock.patch.object(daemon, "REQ", None),
                  mock.patch.dict(daemon.MODULES),
                  mock.patch.object(sys, "stdout", sys.stdout),
                  mock.patch.object(sys, "stderr", sys.stderr)):
            p.start()
            self.addCleanup(p.stop)
        daemon.start()

    def rpc_raw(self, args, data):
        a, b = socket.socketpair()
        fs = [(b"M", b"fences"), (b"F", b"/"), *((b"A", x.encode()) for x in args), (b"D", b""), (b"I", data), (b"E", b"")]
        with a:
            a.sendall(rpchelp.frames(*fs))
            daemon.request(b)
            got = b""
            while x := a.recv(1 << 16):
                got += x
        out = {b"O": b"", b"R": b"", b"X": b""}
        while got:
            n = struct.unpack(">I", got[1:5])[0]
            out[got[:1]] += got[5:5 + n]
            got = got[5 + n:]
        return struct.unpack(">I", out[b"X"])[0], out[b"O"], out[b"R"]

    def standalone_raw(self, args, data):
        r = subprocess.run([sys.executable, "-I", "-S", fences.__file__, *args],
                           input=data, capture_output=True, check=False)
        return r.returncode, r.stdout, r.stderr

    # Bug it catches: fences served by the daemon breaks on REQ.out lacking .buffer, alters non-UTF-8 bytes,
    # or diverges from standalone fences.py on stdout, stderr or exit code.
    def test_daemon_matches_standalone(self):
        for args, data in (
            (["0", "", "1"], b"a\n~~~\n\xffx\n"),
            (["0", ""], b"a\n<!--\n"),
            (["2", ""], b"a\n"),
        ):
            with self.subTest(args=args):
                self.assertEqual(self.rpc_raw(args, data), self.standalone_raw(args, data))


if __name__ == "__main__":
    unittest.main()

# SPDX-License-Identifier: Apache-2.0
"""branchon()'s check (lib/snapshot.sh, its awk): whether main still holds the change a branch made. br is the
branch's diff (`git diff -U0 -M` from the commit it was picked against to the branch merged there, <land>), mn main's
diff since <land>. main holds it unless a file of main's took out or changed a line the branch added, put back a line
the branch took out, deleted or changed the mode of a file the branch changed, or changed a file the branch changed
as a binary file."""
import re

MODE = re.compile(r"^(old mode|new mode|new file mode|deleted file mode) ")


def key(p):
    return f'diff --git "a/{p[1:]} "b/{p[1:]}' if p.startswith('"') else f"diff --git a/{p} b/{p}"


def hunk(line):
    """(A, B, C, D) of an @@ line: the old start and count, the new start and count."""
    w = line.split()
    o, n = w[1][1:].split(","), w[2][1:].split(",")
    return int(o[0] or 0), int(o[1]) if len(o) > 1 else 1, int(n[0] or 0), int(n[1]) if len(n) > 1 else 1


class Branch:
    """What the branch's diff did, by file."""

    def __init__(self, br):
        self.seen, self.mode, self.bin = set(), set(), set()
        self.adds, self.outs, self.gone = {}, {}, set()
        k, inh = None, False
        for y in br.split("\n"):
            if y.startswith("diff --git "):
                k, inh = y, False
                self.seen.add(k)
            elif not inh and self.head(y, k):
                k = key(y[10:]) if y.startswith("rename to ") else k
            elif y.startswith("@@ "):
                _, b, c, d = hunk(y)
                inh = True
                if d > 0:
                    self.adds.setdefault(k, []).append((c, c + d - 1))
                if b > 0:
                    self.outs.setdefault(k, []).append((c - 1 if d > 0 else c, c + d - 1 if d > 0 else c))
            elif inh and y.startswith("-"):
                self.gone.add((k, len(self.outs.get(k, [])), y[1:]))

    def head(self, y, k):
        """Whether y is a line of file k's header this reads (a mode, a rename, a binary file), noted."""
        if MODE.match(y):
            self.mode.add(k)
        elif y.startswith("rename from "):
            o = key(y[12:])
            self.seen.add(o)
            self.mode.add(o)
        elif y.startswith("rename to "):
            o = key(y[10:])
            self.seen.add(o)
            if k in self.mode:
                self.mode.add(o)
        elif y.startswith("Binary files "):
            self.bin.add(k)
        else:
            return False
        return True


class Main:
    """The walk of main's diff against the branch's."""

    def __init__(self, b):
        self.b, self.bad = b, False
        self.k, self.hd, self.mk, self.dl, self.inh = None, False, False, False, False
        self.h, self.add = (0, 0, 0, 0), []

    def done(self):
        a, b, _, d = self.h
        if not self.inh or d == 0:
            return
        s0, s1 = (a, a + b) if b == 0 else (a - 1, a + b - 1)
        for i, (p0, p1) in enumerate(self.b.outs.get(self.k, []), 1):
            if s0 <= p1 and s1 >= p0 and any((self.k, i, x) in self.b.gone for x in self.add):
                self.bad = True

    def hdr(self):
        if self.hd and self.k in self.b.seen and (self.dl or (self.mk and self.k in self.b.mode)):
            self.bad = True
        self.hd = False

    def header(self, y):
        """A line of a file's header; True when it is no more to read."""
        if y.startswith("rename from "):
            self.k = key(y[12:])
        elif y.startswith("rename to "):
            if key(y[10:]) in self.b.mode:
                self.bad = True
        elif re.match(r"^(old mode|new mode|new file mode) ", y):
            self.mk = True
        elif y.startswith("deleted file mode "):
            self.dl = True
        elif y.startswith(("Binary files ", "@@ ")):
            self.hdr()
            return False
        else:
            return False
        return True

    def line(self, y):
        if y.startswith("diff --git "):
            self.done()
            self.hdr()
            self.k, self.hd, self.mk, self.dl, self.inh, self.add = y, True, False, False, False, []
            return
        if self.hd and self.header(y):
            return
        if self.k not in self.b.seen:
            return
        if not self.inh and y.startswith("Binary files "):
            if self.k in self.b.bin or self.b.adds.get(self.k) or self.b.outs.get(self.k):
                self.bad = True
            return
        if y.startswith("@@ "):
            self.done()
            self.h, self.inh, self.add = hunk(y), True, []
            a, b = self.h[0], self.h[1]
            if b > 0 and any(a <= hi and a + b - 1 >= lo for lo, hi in self.b.adds.get(self.k, [])):
                self.bad = True
            return
        if self.inh and y.startswith("+"):
            self.add.append(y[1:])


def held(br, mn):
    """Whether main (its diff mn since <land>) still holds the change of the branch (its diff br)."""
    m = Main(Branch(br))
    ls = mn.split("\n")
    for y in ls[:-1] if ls and ls[-1] == "" else ls:
        m.line(y)
    m.done()
    m.hdr()
    return not m.bad

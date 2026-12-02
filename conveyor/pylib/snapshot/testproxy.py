# SPDX-License-Identifier: Apache-2.0
"""The proxy checks of a test file (PROXY_AWK, lib/testfiles.sh testproxy()): each line that starts another test file
or the suite runner (runs) or polls a real process (polls), with the comment that says why. The comments of PROXY_AWK
say what each step does; this is that program, a step a step, on a file's text read a character a byte (latin-1), as
awk reads it with LC_ALL=C. Positions are counted from 1, as awk's are."""
import re


def norm(s):
    """The command word on: quotes, braces, a variable set before it, the words that start no command of their own,
    timeout with its time, an interpreter with its options and ./ cut from the front."""
    while True:
        t = s
        s = re.sub(r"^[ \t!{})\"']+", "", s, count=1)
        s = re.sub(r"^[A-Za-z_][A-Za-z0-9_]*=([^ \t\"']|'[^']*'|\"[^\"]*\")*[ \t]+", "", s, count=1)
        s = re.sub(r"^(then|do|else|if|while|until|exec|time|command|nohup|env)([ \t]+|\Z)", "", s, count=1)
        s = re.sub(r"^timeout[ \t]+(-[^ \t]+[ \t]+)*[0-9.]+[smhd]?([ \t]+|\Z)", "", s, count=1)
        s = re.sub(r"^(bash|sh|zsh|node|python3?|ruby|perl|bun|deno)([ \t]+-[^ \t]+)*([ \t]+|\Z)", "", s, count=1)
        s = re.sub(r"^\./", "", s, count=1)
        if s == t:
            return s


def first(s):
    return re.sub(r"[\"')]+\Z", "", re.sub(r"[ \t].*", "", s, count=1, flags=re.DOTALL), count=1)


def ends(s, x):
    return s == x or (len(s) > len(x) and s.endswith("/" + x))


def said(s):
    s = re.sub(r"[ \t]+\Z", "", re.sub(r"^[ \t]+", "", s.replace("\t", " ")))
    return s[:300] + "..." if len(s) > 300 else s


def rx(s):
    return re.sub(r"([\]\[\\.^$|?*+(){}/])", r"\\\1", s)


class Proxy:
    """PROXY_AWK with its runners (PROXY_RUNNERS) and poll helpers (PROXY_POLLS), each a list of lines."""

    def __init__(self, runners, polls):
        self.rr = [norm(r) for r in runners]
        self.rw = [first(r) for r in self.rr]
        self.rt = [re.sub(r"^[^ \t]*[ \t]*", "", r, count=1) for r in self.rr]
        self.pp = polls
        cand = r"\.test\.[A-Za-z0-9]"
        cand += "".join("|" + rx(w) for w in self.rw if w != "")
        cand += "".join("|" + rx(p) for p in self.pp if p != "")
        self.cand = re.compile(cand)

    def scan(self, text):
        """(line, kind, text, why) of each mark of the file's text."""
        out, above, prev = [], "", False
        off, ln, tx, buf = [0], [0], [""], ""
        ys = text.split("\n")
        if ys[-1] == "":
            ys.pop()
        for n, y in enumerate(ys, 1):
            if len(off) == 1 and re.match(r"^[ \t]*(#|//)", y):
                c = re.sub(r"^[ \t]*(#+|//+)[ \t]*", "", y, count=1)
                above = (above + " " if prev else "") + c
                prev = True
                continue
            off.append(len(buf) + 1)
            ln.append(n)
            tx.append(y)
            buf += re.sub(r"\\\Z", "", y, count=1)
            if y.endswith("\\"):
                continue
            if self.cand.search(buf):
                out += self.line(buf, off, ln, tx, above)
            prev, above, off, ln, tx, buf = False, "", [0], [0], [""], ""
        return out

    def line(self, line, off, ln, tx, above):
        pn, df = len(off) - 1, ""
        m = re.match(r"^[ \t]*(function[ \t]+)?[A-Za-z_][A-Za-z0-9_]*[ \t]*\(\)", line)
        if m:
            df = re.sub(r"[ \t]*\(\)\Z", "", re.sub(r"^[ \t]*(function[ \t]+)?", "", m[0], count=1), count=1)
        cut, sf, seg = self.split(line)
        mk = self.marks(sf, seg, off, df)
        out = []
        for p in range(1, pn + 1):
            for kind in ("runs", "polls"):
                if (p, kind) in mk:
                    out.append(self.mark(kind, p, line, cut, off, ln, tx, above))
        return out

    @staticmethod
    def quote(ch, sq, dq, st):
        """One character's step through the quotes: (sq, dq, characters to skip, whether the step was only that)."""
        if sq:
            return ch != "'", dq, 0, True
        if ch == "\\":
            return sq, dq, 1, True
        if ch == "'" and not dq:
            return True, dq, 0, True
        if ch == '"':
            return sq, not dq, 0, True
        if ch == ")" and not dq and st:
            return sq, st.pop(), 0, True
        return sq, dq, 0, False

    def split(self, line):
        """The line's comment start (cut, past its end with none) and its commands, (starts, texts)."""
        sq, dq, st, frm, ll = False, False, [], 1, len(line)
        cut, sf, seg = ll + 1, [], []
        k = 1
        while k <= ll:
            ch, pc = line[k - 1], line[k - 2] if k >= 2 else ""
            sq, dq, skip, done = self.quote(ch, sq, dq, st)
            k += skip
            if not done:
                if ch == "(" and (not dq or pc == "$"):
                    st.append(dq)
                    dq = False
                if not dq and (k == 1 or pc in " \t") and (ch == "#" or re.match(r"//([ \t]|\Z)", line[k - 1:])):
                    cut = k
                    break
                if ch in ";&|(`" and not (dq and ch != "`" and not (ch == "(" and pc == "$")):
                    sf.append(frm)
                    seg.append(line[frm - 1:k - 1])
                    frm = k + 1
            k += 1
        sf.append(frm)
        seg.append(line[frm - 1:cut - 1])
        return cut, sf, seg

    def marks(self, sf, seg, off, df):
        """{(part, kind)}: the parts of the line (by their starts off) whose commands run or poll; df the function
        the line defines."""
        pn, mk = len(off) - 1, set()
        for j, (at, sg) in enumerate(zip(sf, seg), 1):
            s = norm(sg)
            w = first(s)
            rest = re.sub(r"^[^ \t]*[ \t]*", "", s, count=1)
            if w == "" or re.match(r"^[A-Za-z_][A-Za-z0-9_]*=", w):
                continue
            pos, p = at + len(sg) - len(s), 1
            while p < pn and off[p + 1] <= pos:
                p += 1
            if re.search(r"\.test\.[A-Za-z0-9]+\Z", w):
                mk.add((p, "runs"))
            norun = ends(w, ".conveyor/test-changed.sh") and re.match(r"^(--check|--checks|--map|--funcs|--parts)([ \t\"');]|\Z)", rest)
            for rw, rt in zip(self.rw, self.rt):
                if not norun and rw != "" and ends(w, rw) and (rt == "" or (rest + " ").startswith(rt + " ")):
                    mk.add((p, "runs"))
            for pp in self.pp:
                if pp != "" and w == pp and not (j == 1 and w == df):
                    mk.add((p, "polls"))
        return mk

    @staticmethod
    def mark(kind, p, buf, cut, off, ln, tx, above):
        t, why = tx[p], ""
        pn = len(off) - 1
        if cut < len(buf) + 1 and (p == pn or off[p + 1] > cut):
            why = re.sub(r"^(#+|//+)[ \t]*", "", buf[cut - 1:], count=1)
            t = t[:max(cut - off[p], 0)]
        t = re.sub(r"\\\Z", "", t, count=1)
        if why == "":
            why = above
        return ln[p], kind, said(t), said(why)

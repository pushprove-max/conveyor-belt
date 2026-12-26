# SPDX-License-Identifier: Apache-2.0
"""Resolve review citations and proof quotes against one index tree."""
import json
import re
import subprocess
import sys
from contextlib import ExitStack
from pathlib import Path

from pylib.snapshot.facts import writeatomic
from pylib.snapshot.jqv import loads
from pylib.views import enc


def cache(path, value):
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
    except OSError as exc:
        print(exc, file=sys.stderr)
        return
    if not writeatomic(path, value):
        print(f"Cannot cache review lines in {path}", file=sys.stderr)


def norm(line):
    return re.sub(r"[ \t\r\n]+", " ", line).strip(" ")


def valid_path(path):
    # A parent path can terminate cat-file and lose every later finding.
    return all(part not in ("", ".", "..") for part in path.split("/"))


class Reader:
    def __init__(self, worktree, stack):
        self.git = ["git", "-C", worktree]
        self.root = Path(worktree + ".excerpts")
        self.new = subprocess.check_output([*self.git, "write-tree"]).decode().strip()
        self.stack = stack
        self.batch = None
        self.deleted = {}

    def lines(self, tree, path, first, last):
        if self.batch is None:
            self.batch = self.stack.enter_context(subprocess.Popen(
                [*self.git, "cat-file", "--batch"], stdin=subprocess.PIPE, stdout=subprocess.PIPE))
        src, dst = self.batch.stdin, self.batch.stdout
        assert src is not None and dst is not None
        src.write(f"{tree}:{path}\n".encode())
        src.flush()
        header = dst.readline()
        if header.endswith(b" missing\n"):
            return []
        _, kind, size = header.split()
        remaining = int(size)
        out = []
        number = 0
        while remaining:
            line = dst.readline(remaining)
            if not line:
                raise EOFError(f"Short Git read for {tree}:{path}")
            remaining -= len(line)
            number += 1
            if kind == b"blob" and first <= number <= last:
                out.append(line.rstrip(b"\n").decode(errors="replace"))
        if dst.read(1) != b"\n":
            raise ValueError(f"Bad Git batch delimiter for {tree}:{path}")
        return out

    def removed(self, tree, path, a, b):
        key = tree, path
        if key not in self.deleted:
            diff = subprocess.check_output([*self.git, "diff", "--no-ext-diff", "--no-color",
                                            "--no-renames", "-U0", tree, self.new, "--", path])
            self.deleted[key] = [(int(start), int(count or 1)) for start, count in
                                 re.findall(rb"^@@ -(\d+)(?:,(\d+))? ", diff, re.MULTILINE)]
        return any(count and start <= b and start + count > a for start, count in self.deleted[key])

    def proof(self, quote):
        if not quote:
            return "none"
        path, num, want = quote
        # A line number beyond Git's maximum blob size cannot match.
        if not valid_path(path) or len(num.lstrip("0")) > 20:
            return "differs"
        n = int(num.lstrip("0") or "0")
        key = self.root / "proof" / self.new / f"{path.replace('/', '@')}:{n}"
        if key.exists():
            got = key.read_text()
        else:
            lines = self.lines(self.new, path, n, n)
            got = norm(lines[0]) if lines else ""
            cache(key, got)
        return "match" if got and got == norm(want) else "differs"

    def excerpts(self, cites, fix, context, limit, width):
        old = subprocess.run([*self.git, "rev-parse", "-q", "--verify", "HEAD^{tree}"],
                             stdout=subprocess.PIPE, check=False)
        if old.returncode not in (0, 1):
            old.check_returncode()
        trees = (self.new, old.stdout.decode().strip(), fix)
        out = []
        for path, start, end in cites:
            if not valid_path(path) or not int(start):
                continue
            at = f"{path}:{start}" + ("-" + end if end else "")
            a = int(start)
            b = min(a + width - 1, max(a, int(end or start)))
            first = max(1, a - context)
            kept = False
            folder = Path()
            for side, tree in zip(("new", "old", "fix"), trees):
                folder /= tree or "-"
                name = folder / f"{path.replace('/', '@')}:{a}-{b}"
                key = self.root / f"w{context}" / name
                if key.exists():
                    lines = json.loads(key.read_text() or "[]")
                else:
                    lines = []
                    if tree and (not kept or self.removed(tree, path, a, b)):
                        lines = [line[:300] for line in self.lines(tree, path, first, b + context)]
                    cache(key, enc(lines))
                    if context:
                        cache(self.root / "w0" / name, enc(lines[a - first:b - first + 1]))
                if lines:
                    kept |= len(lines) > a - first
                    out.append({"at": at, "side": side, "from": first, "lines": lines})
                    if len(out) == limit:
                        return out
        return out


def main():
    worktree, fix, context, mode, limit, width = sys.argv[1:]
    with ExitStack() as stack:
        reader = Reader(worktree, stack)
        if fix and (len(fix) != len(reader.new) or not re.fullmatch("[0-9a-f]+", fix)):
            raise ValueError("Invalid fix tree")
        if mode == "proof":
            for quote in json.load(sys.stdin):
                print(reader.proof(quote))
        elif mode == "excerpts":
            cites = (line.rstrip("\n").split("\t") for line in sys.stdin)
            print(enc(reader.excerpts(cites, fix, int(context), int(limit), int(width))))
        else:
            record, quotes, cites = loads(sys.stdin.read())
            for quote in quotes:
                record["proofLines"][reader.proof(quote)] += 1
            if cites:
                lines = reader.excerpts(cites, fix, 0, int(limit), int(width))
                if lines:
                    record["excerpts"] = lines
                else:
                    del record["excerpts"]
            print(enc(record))
        if reader.batch:
            reader.batch.stdin.close()
            if reader.batch.wait():
                raise RuntimeError("git cat-file --batch failed")


if __name__ == "__main__":
    main()

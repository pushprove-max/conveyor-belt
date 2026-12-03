# SPDX-License-Identifier: Apache-2.0
"""A lint script for a Python durability trap that ruff does not see: `python3 .conveyor/lint-py-traps.py <file>...`
prints each line that has one in the lint form (as the engine reads a lint command's findings),
`<file>:<line>: <rule>: <why>`:
- raw-fsync: `os.fsync` (or `fsync` taken with `from os import fsync`) in a function that does not ask for
  F_FULLFSYNC. On macOS os.fsync leaves the data in the drive's own cache, which a power cut loses. Call flushed() of
  conveyor/pylib/tables.py, which uses F_FULLFSYNC where fcntl has it. flushed() itself is the one place that may call
  os.fsync with no other why. A test file (test_*.py, *_test.py, *.test.py, or one under a tests/ or __tests__/
  folder) is not read.
A line opts out with `# lint-traps: <why>` on it or on the line above; the why is required. Exit 1 with a finding, 0
with none, 2 when a file cannot be read or parsed, or is not a .py file."""
import ast
import os
import re
import sys

OPTOUT = re.compile(r"#[ \t]*lint-traps:[ \t]*[^ \t]")
FULL = "F_FULLFSYNC"
# (path, function): the os.fsync that F_FULLFSYNC's fallback needs.
EXEMPT = ("conveyor/pylib/tables.py", "flushed")
WHY = "os.fsync leaves the data in the drive's cache on macOS; call flushed() (conveyor/pylib/tables.py)"


def istest(path):
    """Whether path is a test file, which is not read."""
    parts = path.replace("\\", "/").split("/")
    name = parts[-1]
    return (name.startswith("test_") or name.endswith(("_test.py", ".test.py"))
            or any(p in ("tests", "__tests__") for p in parts[:-1]))


def asksfull(node):
    """Whether the tree under node names F_FULLFSYNC: `fcntl.F_FULLFSYNC`, `F_FULLFSYNC` or the string."""
    for n in ast.walk(node):
        if (isinstance(n, ast.Attribute) and n.attr == FULL) or (isinstance(n, ast.Name) and n.id == FULL) \
                or (isinstance(n, ast.Constant) and n.value == FULL):
            return True
    return False


def names(tree):
    """The names os is bound to (`import os [as x]`) and fsync is bound to (`from os import fsync [as y]`)."""
    mods, funcs = set(), set()
    for n in ast.walk(tree):
        if isinstance(n, ast.Import):
            mods.update(a.asname or a.name for a in n.names if a.name == "os")
        elif isinstance(n, ast.ImportFrom) and n.module == "os" and not n.level:
            funcs.update(a.asname or a.name for a in n.names if a.name == "fsync")
    return mods, funcs


def findings(path, text):
    """The (line, rule, why) findings of the Python source text of path; SyntaxError when it cannot be parsed."""
    tree = ast.parse(text, filename=path)
    lines = text.splitlines()
    mods, funcs = names(tree)
    rel = os.path.normpath(os.path.relpath(path)).replace("\\", "/")
    out = []

    def visit(node, fn):
        for child in ast.iter_child_nodes(node):
            if isinstance(child, (ast.FunctionDef, ast.AsyncFunctionDef, ast.Lambda)):
                visit(child, child)
                continue
            raw = (isinstance(child, ast.Attribute) and child.attr == "fsync" and isinstance(child.value, ast.Name)
                   and child.value.id in mods) or (isinstance(child, ast.Name) and child.id in funcs
                                                   and isinstance(child.ctx, ast.Load))
            if raw and not ok(child.lineno, fn):
                out.append((child.lineno, "raw-fsync", WHY))
            visit(child, fn)

    def ok(line, fn):
        if fn is not None and (rel, getattr(fn, "name", None)) == EXEMPT:
            return True
        if fn is not None and asksfull(fn):
            return True
        near = lines[max(line - 2, 0):line]
        return any(OPTOUT.search(x) for x in near)

    visit(tree, None)
    return sorted(set(out))


def main(argv):
    rc = 0
    for f in argv:
        if not f.endswith(".py"):
            print(f"lint-py-traps: {f} is not a .py file", file=sys.stderr)
            rc = 2
            continue
        if istest(f):
            continue
        try:
            with open(f, encoding="utf-8") as h:
                text = h.read()
        except (OSError, UnicodeDecodeError) as e:
            print(f"lint-py-traps: {f} cannot be read: {e}", file=sys.stderr)
            rc = 2
            continue
        try:
            found = findings(f, text)
        except SyntaxError as e:
            print(f"lint-py-traps: {f}:{e.lineno}: cannot be parsed: {e.msg}", file=sys.stderr)
            rc = 2
            continue
        for line, rule, why in found:
            print(f"{f}:{line}: {rule}: {why}")
            if rc == 0:
                rc = 1
    return rc


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

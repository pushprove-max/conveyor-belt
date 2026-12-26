# SPDX-License-Identifier: Apache-2.0
"""A lint script for Python traps that ruff does not see: `python3 .conveyor/lint-py-traps.py
<file>...` prints each line that has one in the lint form (as the engine reads a lint command's findings),
`<file>:<line>: <rule>: <why>`:
- decision-io: even test files in the pick package must take their data from the record server.
- raw-fsync: `os.fsync` (or `fsync` taken with `from os import fsync`) in a function that does not ask for
  F_FULLFSYNC. On macOS os.fsync leaves the data in the drive's own cache, which a power cut loses. Call flushed() of
  conveyor/pylib/tables.py, which uses F_FULLFSYNC where fcntl has it. flushed() itself is the one place that may call
  os.fsync with no other why. A test file (test_*.py, *_test.py, *.test.py, or one under a tests/ or __tests__/
  folder) is exempt from this check.
- realpath-contain: an `os.path.realpath(...)` result that reaches, in the same function, a containment check:
  `startswith` (as its receiver or argument), `os.path.commonpath`, or a comparison with `..` or `os.pardir`, as an
  operand or inside one such as a set (as a relpath of the result is checked; a relpath of it is checked by each of
  these too). A symlink can change between that check and the open (.conveyor/rules/guards.md): open with O_NOFOLLOW
  or under a dirfd, and check the opened file. A realpath of a path made from `__file__` alone (`__file__` and
  strings through os.path's abspath, dirname, join, normpath or realpath, each name bound only by its import and to
  one function, in a file that never binds `__file__` itself) is not one; any other value in it (a parameter, an
  os.environ read) is, and test files are exempt from this check.
A line opts out of the last two checks with a `# lint-traps: <why>` comment on it or on the line above;
the why is required. Exit 1 with a finding, 0
with none, 2 when a file cannot be read or parsed, or is not a .py file."""
import ast
import io
import os
import re
import sys
import tokenize

OPTOUT = re.compile(r"#\s*lint-traps:\s*\S")
FULL = "F_FULLFSYNC"
# (path, function): the os.fsync that F_FULLFSYNC's fallback needs.
EXEMPT = ("conveyor/pylib/tables.py", "flushed")
WHY = "os.fsync leaves the data in the drive's cache on macOS; call flushed() (conveyor/pylib/tables.py)"
RWHY = ("a symlink can change after a realpath check that a path is in a folder; open with O_NOFOLLOW or under a "
        "dirfd and check the opened file (.conveyor/rules/guards.md)")
PATHFUNCS = ("realpath", "commonpath")
# The os.path functions a path made from __file__ alone may pass through (fileonly()).
FILEFUNCS = ("abspath", "dirname", "join", "normpath", "realpath")
SCOPES = (ast.FunctionDef, ast.AsyncFunctionDef, ast.Lambda)
BLOCKED = {"subprocess", "socket", "socketserver", "ssl", "http", "urllib", "urllib3", "requests", "httpx",
           "aiohttp", "websockets", "websocket", "ftplib", "smtplib", "poplib", "imaplib", "telnetlib",
           "nntplib", "xmlrpc", "asyncio", "sqlite3"}
OS_IO = {"system", "popen", "open", "fdopen"}
RECORD_MODULES = {"records", "state", "tables"}
RECORD_IO = {"readtext", "readjson", "lastline", "jsonlines", "writeatomic", "opened", "connect"}
FILE_IO = {"open", "read_text", "read_bytes", "write_text", "write_bytes"} | RECORD_IO


def istest(path):
    """Whether path is a test file."""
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
    """The names os is bound to (`import os [as x]`, `import os.path`) and fsync is bound to (`from os import fsync
    [as y]`)."""
    mods, funcs = set(), set()
    for n in ast.walk(tree):
        if isinstance(n, ast.Import):
            mods.update(a.asname or "os" for a in n.names if a.name == "os" or (a.name == "os.path" and not a.asname))
        elif isinstance(n, ast.ImportFrom) and n.module == "os" and not n.level:
            funcs.update(a.asname or a.name for a in n.names if a.name == "fsync")
    return mods, funcs


def decision(path):
    return os.path.relpath(path).startswith("conveyor/pylib/snapshot/upnext/")


def blocked_imports(node):
    from_import = isinstance(node, ast.ImportFrom)
    for a in node.names:
        module = (node.module or "") if from_import else a.name
        leaf = module.rsplit(".", 1)[-1]
        if module.split(".")[0] in BLOCKED or leaf in RECORD_MODULES:
            yield module
        elif (a.name in RECORD_MODULES or a.name.rsplit(".", 1)[-1] == "snapshot"
              or (from_import and leaf in {"", "snapshot"} and a.name in {"lines", "healthlines", "control", "*"})):
            yield a.name
        elif module == "os" and (a.name in OS_IO or a.name == "*"):
            yield "os." + a.name
        elif module in {"io", "builtins", "gzip", "bz2", "lzma"} and a.name == "open":
            yield module + ".open"


def decision_io(tree, mods):
    # A record path can be supplied at run time. Check the operation, not the filename.
    readers = RECORD_IO | {a.asname for n in ast.walk(tree) if isinstance(n, ast.ImportFrom)
                           for a in n.names if a.name in RECORD_IO and a.asname}
    for n in ast.walk(tree):
        if isinstance(n, (ast.Import, ast.ImportFrom)):
            for name in blocked_imports(n):
                yield n.lineno, name
        elif isinstance(n, ast.Attribute) and isinstance(n.value, ast.Name) and n.value.id in mods:
            if n.attr in OS_IO:
                yield n.lineno, n.attr
        elif isinstance(n, ast.Name) and n.id == "open" and isinstance(n.ctx, ast.Load):
            yield n.lineno, "open"
        elif isinstance(n, ast.Call) and isinstance(n.func, ast.Name) and n.func.id in readers:
            yield n.func.lineno, n.func.id
        elif isinstance(n, ast.Call) and isinstance(n.func, ast.Attribute) and n.func.attr in FILE_IO:
            yield n.func.lineno, n.func.attr


def findings(path, text):
    """The (line, rule, why) findings of the Python source text of path; SyntaxError when it cannot be parsed."""
    tree = ast.parse(text, filename=path)
    mods, funcs = names(tree)
    out = []
    if decision(path):
        out = [(line, "decision-io", f"Pick decisions cannot use {name}. Get the data from the record server.")
               for line, name in decision_io(tree, mods)]
    if not istest(path):
        out.extend(traps(path, text, tree, mods, funcs))
    return sorted(set(out))


def traps(path, text, tree, mods, funcs):
    # The lines whose comment (a COMMENT token, never a string) holds the opt-out.
    marked = {t.start[0] for t in tokenize.generate_tokens(io.StringIO(text).readline)
              if t.type == tokenize.COMMENT and OPTOUT.search(t.string)}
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
        return optout(line)

    def optout(line):
        return line in marked or line - 1 in marked

    visit(tree, None)
    which = pathnames(tree, mods)
    for scope in [tree, *(n for n in ast.walk(tree) if isinstance(n, SCOPES))]:
        out.extend((line, "realpath-contain", RWHY) for line in contained(scope, which) if not optout(line))
    return out


def pathnames(tree, mods):
    """The set of os.path functions of PATHFUNCS ("realpath", "commonpath") a call may name, by the file's imports
    anywhere in it: os (mods, as names() reads it), os.path (`import os.path as x`, `from os import path [as x]`) and
    the functions themselves (`from os.path import realpath [as x]`; a name imported as two functions may be either).
    Its fixed() names the one os.path function a call names, by those of the names the file binds only by these
    imports and to one function (rebound() reads the rest), else None; its filefixed says whether the file never
    binds __file__ itself (a parameter, an assignment, any import, an os one too), as fileonly() reads them."""
    imps = [a for n in ast.walk(tree) if isinstance(n, ast.Import) for a in n.names]
    froms = [(n.module, a) for n in ast.walk(tree) if isinstance(n, ast.ImportFrom) and not n.level for a in n.names]
    paths = {a.asname for a in imps if a.name == "os.path" and a.asname}
    paths |= {a.asname or a.name for m, a in froms if m == "os" and a.name == "path"}
    funcs = {}
    for m, a in froms:
        if m == "os.path":
            funcs.setdefault(a.asname or a.name, set()).add(a.name)
    bound, osbound = rebound(tree)
    fixed = ({m for m in mods if m not in bound}, {p for p in paths if p not in bound},
             {k: v for k, v in funcs.items() if k not in bound and len(v) == 1})

    def which(call):
        return pathcall(call, mods, paths, funcs) & set(PATHFUNCS)

    def one(call):
        name = pathcall(call, *fixed)
        return next(iter(name)) if len(name) == 1 else None
    which.fixed = one
    which.filefixed = "__file__" not in bound | osbound
    return which


def rebound(tree):
    """The names tree binds other than by an import of os, os.path or a name from them (an assignment, a for or with
    target, a parameter, a def or class, an except name, a match capture or any other import), and the names those
    imports bind, as a pair."""
    out, osn = set(), set()
    named = (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef, ast.ExceptHandler, ast.MatchAs, ast.MatchStar)
    for n in ast.walk(tree):
        if isinstance(n, ast.Name) and isinstance(n.ctx, (ast.Store, ast.Del)):
            out.add(n.id)
        elif isinstance(n, ast.arg):
            out.add(n.arg)
        elif isinstance(n, named) and n.name:
            out.add(n.name)
        elif isinstance(n, ast.MatchMapping) and n.rest:
            out.add(n.rest)
        elif isinstance(n, ast.Import):
            for a in n.names:
                (osn if a.name in ("os", "os.path") else out).add(a.asname or a.name.split(".")[0])
        elif isinstance(n, ast.ImportFrom):
            for a in n.names:
                (out if n.level or n.module not in ("os", "os.path") else osn).add(a.asname or a.name)
    return out, osn


def pathcall(call, mods, paths, funcs):
    """The set of os.path functions call may name, with the names os, os.path and the functions (each to a set) are
    bound to; empty when it names none."""
    f = call.func
    if isinstance(f, ast.Name):
        return set(funcs.get(f.id, ()))
    if not isinstance(f, ast.Attribute):
        return set()
    v = f.value
    if (isinstance(v, ast.Name) and v.id in paths) or (isinstance(v, ast.Attribute) and v.attr == "path"
                                                        and isinstance(v.value, ast.Name) and v.value.id in mods):
        return {f.attr}
    return set()


def own(scope):
    """The nodes of scope (the module, a function or a lambda) that are not inside a function or lambda nested in it."""
    todo = list(ast.iter_child_nodes(scope))
    while todo:
        n = todo.pop()
        yield n
        if not isinstance(n, SCOPES):
            todo.extend(ast.iter_child_nodes(n))


def fileonly(e, which):
    """Whether e is a path made from __file__ alone, in the only shapes known to be one: `__file__` (when the file
    never binds that name itself, which.filefixed), a string constant, or a call with no keywords and no starred
    argument of an os.path function of FILEFUNCS (named through a name the file binds only by its import, to that
    one function, which.fixed()) on such paths. Any other shape (an os.environ read, a parameter, an attribute) may
    carry a caller's value."""
    if isinstance(e, ast.Name):
        return e.id == "__file__" and which.filefixed
    if isinstance(e, ast.Constant):
        return isinstance(e.value, str)
    return (isinstance(e, ast.Call) and not e.keywords and which.fixed(e) in FILEFUNCS
            and all(fileonly(a, which) for a in e.args))


def source(n, which):
    """Whether n is a realpath call of anything but a path made from __file__ alone (fileonly())."""
    if not (isinstance(n, ast.Call) and "realpath" in which(n)):
        return False
    return not (fileonly(n, which) and any(isinstance(x, ast.Name) and x.id == "__file__" for x in ast.walk(n)))


def flows(e, which, tainted):
    """Whether a realpath result reaches expression e: a realpath call in it, or a name of tainted read after the
    (line, column) tainted keeps for it."""
    todo = [e]
    while todo:
        n = todo.pop()
        if source(n, which) or (isinstance(n, ast.Name) and isinstance(n.ctx, ast.Load)
                                and (n.lineno, n.col_offset) > tainted.get(n.id, (float("inf"),))):
            return True
        if not isinstance(n, SCOPES):
            todo.extend(ast.iter_child_nodes(n))
    return False


def taint(nodes, which):
    """{name: the (line, column) its first assignment from a realpath result ends at} of a scope's nodes; an
    assignment from a name so assigned (a relpath of it included) counts too."""
    sets = [(t, n.value, (n.end_lineno, n.end_col_offset)) for n in nodes
            if isinstance(n, (ast.Assign, ast.AnnAssign, ast.AugAssign, ast.NamedExpr)) and n.value is not None
            for t in (n.targets if isinstance(n, ast.Assign) else [n.target])]
    tainted, grew = {}, True
    while grew:
        grew = False
        for x, v, end in ((x, v, end) for t, v, end in sets for x in ast.walk(t) if isinstance(x, ast.Name)):
            if end < tainted.get(x.id, (float("inf"),)) and flows(v, which, tainted):
                tainted[x.id] = end
                grew = True
    return tainted


def checked(n, which):
    """The parts of node n that a containment check reads: a startswith call's receiver and arguments, an
    os.path.commonpath call's arguments, or the operands of a comparison with `..` (a string that starts with it, or
    os.pardir, as an operand or inside one, such as a set of them), as a relpath result is checked; else none."""
    if isinstance(n, ast.Call) and isinstance(n.func, ast.Attribute) and n.func.attr == "startswith":
        return [n.func.value, *n.args]
    if isinstance(n, ast.Call):
        return n.args if "commonpath" in which(n) else []
    ops = [n.left, *n.comparators] if isinstance(n, ast.Compare) else []
    up = any((isinstance(x, ast.Constant) and isinstance(x.value, str) and x.value.startswith(".."))
             or (isinstance(x, ast.Attribute) and x.attr == "pardir") for o in ops for x in ast.walk(o))
    return ops if up else []


def contained(scope, which):
    """The lines of scope's containment checks (checked()) that a realpath result reaches in scope (flows())."""
    nodes = list(own(scope))
    tainted = taint(nodes, which)
    return [n.lineno for n in nodes if any(flows(p, which, tainted) for p in checked(n, which))]


def main(argv):
    rc = 0
    for f in argv:
        if not f.endswith(".py"):
            print(f"lint-py-traps: {f} is not a .py file", file=sys.stderr)
            rc = 2
            continue
        if istest(f) and not decision(f):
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

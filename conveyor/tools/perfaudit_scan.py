# SPDX-License-Identifier: Apache-2.0
"""Whole-repo multi-language Performance Code Audit scanner (Python 3 stdlib only).

Implements seven high-precision three-proof detectors (costly primitive + scaling amplifier +
absent protection; suppress if any proof is missing):
  1. quadratic-lookup (CPU, Repeated work -> INDEX): Python, JS/TS/React, Go, Rust.
  2. growing-copy (RAM, Large input -> ACCUMULATE): Python, JS/TS, Go, Rust.
  3. db-n-plus-one (Disk I/O, Repeated work -> BATCH): Python, JS/TS/D1/SQLite, Go, Rust.
  4. repeated-full-read (Disk I/O, Repeated work -> REUSE): Python, Shell/Bash, JS/TS, Go, Rust.
  5. late-limit (RAM, Large input -> LIMIT-EARLY): Python, JS/TS, Go, Rust, SQL.
  6. process-fanout (Responsiveness, Repeated work -> BATCH): Shell/Bash, Python, JS/TS, Go, Rust.
  7. eager-startup (Responsiveness, Startup work -> DEFER): Python, JS/TS/React, Shell/Bash, Go, Rust.

This file holds the Python and SQL parts and the driver; perfaudit_brace.py holds JS/TS, Go and Rust,
perfaudit_shell.py shell, perfaudit_rules.py what they share.

Detection uses Python stdlib only, launches no external binaries, and reads no runtime, host, or
state data. Pinned Git reads happen strictly through auditcommon.load_files() in scan_repo().
"""
import argparse
import ast
import io
import json
import math
import os
import re
import sys
import tokenize
from collections import Counter, defaultdict, namedtuple

HERE = os.path.dirname(os.path.abspath(__file__))
ENGINE = os.path.dirname(HERE)
if HERE not in sys.path:
    sys.path.insert(0, HERE)
if ENGINE not in sys.path:
    sys.path.insert(0, ENGINE)
import auditcommon
import commitaudit as ca
from concurrencyaudit_scan import _py_scopes
from deadcodeaudit_scan import _is_in_area
from leakaudit_scan import _line_of, _site
from perfaudit_brace import scan_brace
from perfaudit_rules import (
    BACKOFF_RE,
    FANOUT_CMDS,
    GUARD_RE,
    PY_DEFS,
    PY_FUNCS,
    PY_INDEX_TYPES,
    REFRESH_NAME_RE,
    SMALL_LIMIT,
    SMALL_VAR_RE,
    SQL_LIMIT_RE,
    SQL_SET_QUERY_RE,
    SQL_VERB_RE,
    SQL_WRITE_RE,
    STARTUP_NAME_RE,
    STR_NAME_RE,
    TreeFacts,
    int_constants,
    is_small_py_literal,
    unsaved_stamp,
    walk_own_stmts,
)
from perfaudit_shell import scan_shell
from pylib.shellline import walk
from ssotaudit_scan import (
    BRACE_LANGS,
    CLIKE_SCAN,
    _py_call_name,
    _py_imports,
    evidence_digest,
    prepare_files,
    stable_digest,
)

VERSION = 1
PER_FILE = 4
PER_DETECTOR = 24
EXTRA_EXTS = frozenset({'.sql'})
SQL_SCAN = re.compile(r"--[^\n]*|/\*[\s\S]*?\*/|'(?:[^']|'')*'")
SUPPORTED_LANGS = frozenset({'python', 'javascript', 'typescript', 'shell', 'go', 'rust', 'sql'})
DET_PRIORITY = {
    'quadratic-lookup': 0,
    'db-n-plus-one': 1,
    'growing-copy': 2,
    'repeated-full-read': 3,
    'late-limit': 4,
    'process-fanout': 5,
    'eager-startup': 6,
}
DET_META = {
    'quadratic-lookup': ('CPU', 'Lookup', 'Repeated work', 'INDEX', 'O(n*m) -> O(n+m)'),
    'growing-copy': ('RAM', 'Allocation', 'Large input', 'ACCUMULATE', 'O(n^2) -> O(n)'),
    'db-n-plus-one': ('Disk I/O', 'Query loop', 'Repeated work', 'BATCH', 'O(n) queries -> O(1) batch'),
    'repeated-full-read': ('Disk I/O', 'Full read', 'Repeated work', 'REUSE', 'O(n*size) -> O(size)'),
    'late-limit': ('RAM', 'Materialization', 'Large input', 'LIMIT-EARLY', 'O(n) -> O(k)'),
    'process-fanout': ('Responsiveness', 'Process spawn', 'Repeated work', 'BATCH', 'O(n) spawns -> O(1) batch'),
    'eager-startup': ('Responsiveness', 'Startup load', 'Startup work', 'DEFER', 'O(size) startup -> O(0) unused'),
}

PY_DB_RECV = re.compile(r'(?:cur|cursor|conn|connection|db|session|tx|pool|engine|client)$', re.IGNORECASE)
PY_TXN_RE = re.compile(r'\b(?:conn|connection|db|session|tx|transaction|atomic|begin)\b', re.IGNORECASE)
PY_SUBPROC = frozenset({
    'subprocess.run', 'subprocess.call', 'subprocess.check_call',
    'subprocess.check_output', 'subprocess.Popen', 'os.system', 'os.popen',
})
PY_DECODE_CALLS = frozenset({'json.loads', 'yaml.safe_load', 'tomllib.loads'})
PY_READ_CALLS = frozenset({'json.load', 'tomllib.load', 'os.walk', 'glob.glob', 'glob.iglob'})
PY_READ_METHODS = frozenset({'read_text', 'read_bytes', 'readlines', 'rglob', 'glob'})
PY_SAME_CALLS = frozenset({'open', 'str', 'pathlib.Path', 'os.path.join', 'os.fspath'})
PY_LOOPS = (ast.For, ast.AsyncFor, ast.While)
PY_COMPS = (ast.ListComp, ast.SetComp, ast.DictComp, ast.GeneratorExp)
PY_EXITS = (ast.Continue, ast.Return, ast.Break)
# What a name holds in one scope: the fixed small enums, and the whole-number constants with their values.
Bounds = namedtuple('Bounds', 'enums caps')

__all__ = ['DET_META', 'EXTRA_EXTS', 'PER_DETECTOR', 'PER_FILE', 'SUPPORTED_LANGS', 'main', 'scan', 'scan_repo']


def _pair_id(project, det, path, symbol, ordinal):
    return f'{det}:{stable_digest([project, det, path, symbol, ordinal])}'


def _cut_comments(text, tokens):
    """The text with no comments and the same line numbers. tokens finds each comment and each string, and a string stays as
    it is. The spaces beside a comment go too, so that a new comment in a line leaves the code as it was."""
    marked = tokens.sub(lambda m: '\0' + '\n' * m[0].count('\n') if m[0].startswith(('//', '/*', '--')) else m[0], text)
    return re.sub(r'[ \t\0]*\0(?=[ \t]*(?:[),;\]\n]|\Z))|\0[ \t\0]*', '', marked)


def code_lines(sf):
    """The lines of a file with no comments. The masked texts of prepare_files() do not serve here: they cut a Python string
    at a #, blank the strings of shell, and leave spaces in the place of a comment."""
    text = '\n'.join(sf.lines)
    if sf.lang == 'sql':
        return _cut_comments(text, SQL_SCAN).split('\n')
    if sf.lang in BRACE_LANGS:
        return _cut_comments(text, CLIKE_SCAN).split('\n')
    if sf.lang == 'python':
        # The syntax tree has its line numbers from the text, and splitlines() ends a line at more characters.
        lines = sf.text.split('\n')
        for tok in tokenize.generate_tokens(io.StringIO(sf.text).readline):
            if tok.type == tokenize.COMMENT:
                lines[tok.start[0] - 1] = lines[tok.start[0] - 1][:tok.start[1]]
        return lines
    lines = list(sf.lines)
    for no, _, _, comment in walk(sf.lines):
        lines[no - 1] = lines[no - 1][:len(lines[no - 1]) - len(comment)]
    return lines


def site_text(lines, site):
    """The code of a site or context location with no indent, so that a move to another depth keeps the text. lines are
    those of code_lines(), and a line that had only a comment is left out."""
    return '\n'.join(ln.strip() for ln in lines[site['line'] - 1:site['endLine']] if ln.strip())


def _set_pair_ids(items, files, project):
    """Give each candidate its pair ID. The ordinal of a site is its text and the text of its loop. A plain position would
    give the ID of a fixed site, and its dismissal, to the next site.

    The text does not tell which of two copies in a symbol is the old one after a change. So the ordinal of a copy is also
    its number and the code of its file: any change to that code gives the copies new IDs, and they are shown again.
    A comment is in none of these texts."""
    groups = defaultdict(list)
    lines = {path: code_lines(files[path]) for path in {c['path'] for c in items}}
    for c in sorted(items, key=lambda c: (c['path'], c['line'])):
        texts = [site_text(lines[c['path']], loc) if loc else '' for loc in (c['site'], c['context'])]
        groups[c['detector'], c['path'], c['symbol'], *texts].append(c)
    for (det, path, symbol, *texts), copies in groups.items():
        for n, c in enumerate(copies, 1):
            code = [ln.rstrip() for ln in lines[path] if ln.strip()] if len(copies) > 1 else None
            ordinal = [*texts, n, stable_digest(code)] if code else texts
            c['id'] = _pair_id(project, det, path, symbol, ordinal)
            c['pairIds'] = [c['id']]


def _make_candidate(det, path, symbol, line, end_line, ordinal, amplifier, evidence, context):
    resource, kind, condition, fix, complexity = DET_META[det]
    site = _site(path, symbol, line, end_line)
    witness = {
        'detector': det, 'resource': resource, 'kind': kind, 'condition': condition,
        'fix': fix, 'amplifier': amplifier, 'complexity': complexity,
        'path': path, 'symbol': symbol, 'line': site['line'], 'ordinal': ordinal,
    }
    return {
        'detector': det, 'resource': resource, 'kind': kind,
        'condition': condition, 'fix': fix, 'amplifier': amplifier, 'complexity': complexity,
        'priority': 2 if condition in ('Repeated work', 'Startup work') else 3,
        'score': 40 - DET_PRIORITY[det] * 2, 'key': f'{symbol}:{det}:{line}',
        'path': path, 'line': site['line'], 'endLine': site['endLine'], 'symbol': symbol,
        'site': site, 'context': context, 'locations': [site] + ([context] if context else []),
        'evidence': evidence, 'evidenceFingerprint': evidence_digest([det, path, symbol, ordinal, site, context, amplifier, evidence, witness]),
        'witness': witness,
    }


# Python: what a node proves


def _names(node):
    return {n.id for n in ast.walk(node) if isinstance(n, ast.Name)}


def _const_str(call):
    """The text of the call's first argument when it is a string literal (of an f-string, its fixed parts), else ''."""
    arg = call.args[0] if call.args else None
    if isinstance(arg, ast.JoinedStr):
        return ' '.join(v.value if isinstance(v, ast.Constant) else '?' for v in arg.values)
    return arg.value if isinstance(arg, ast.Constant) and isinstance(arg.value, str) else ''


def _is_capped_py_slice(sl, caps, most):
    """Whether the slice keeps at most `most` items: its end is a number or a constant with a known value, or a name that says it is a cap."""
    if sl.upper is None:
        return False
    value = sl.upper.value if isinstance(sl.upper, ast.Constant) else caps.get(ast.unparse(sl.upper))
    if isinstance(value, int):
        return 0 <= value <= most
    if isinstance(sl.upper, ast.Name) and re.search(r'(?:limit|page|size|cap|max)', sl.upper.id, re.IGNORECASE):
        return True
    if isinstance(sl.upper, ast.BinOp) and isinstance(sl.upper.op, ast.Add):
        return bool(re.search(r'(?:limit|page|size|cap)', ast.unparse(sl.upper), re.IGNORECASE))
    return isinstance(sl.upper, ast.Call) and isinstance(sl.upper.func, ast.Name) and sl.upper.func.id == 'min'


def _is_small_py_iter(node, bounds):
    if (isinstance(node, ast.Call) and isinstance(node.func, ast.Name) and node.func.id == 'range'
            and len(node.args) == 1 and isinstance(node.args[0], ast.Constant) and isinstance(node.args[0].value, int)):
        return node.args[0].value <= SMALL_LIMIT
    if isinstance(node, (ast.Name, ast.Attribute)):
        name = node.id if isinstance(node, ast.Name) else node.attr
        return ast.unparse(node) in bounds.enums or bool(SMALL_VAR_RE.match(name))
    return is_small_py_literal(node) or (
        isinstance(node, ast.Subscript) and isinstance(node.slice, ast.Slice) and _is_capped_py_slice(node.slice, bounds.caps, 200))


def _is_small_py_loop(node, bounds):
    return isinstance(node, (ast.For, ast.AsyncFor)) and _is_small_py_iter(node.iter, bounds)


def _py_is_db_call(call, imports):
    if not isinstance(call.func, ast.Attribute):
        return False
    method, sql = call.func.attr, _const_str(call)
    recv = (_py_call_name(call, imports) or '').rsplit('.', 1)[0]
    if method == 'execute':
        return bool(SQL_VERB_RE.search(sql)) if sql else bool(PY_DB_RECV.search(recv))
    if method in ('get', 'filter') and recv.endswith('.objects'):
        return True
    if method in ('query', 'fetchrow', 'fetch', 'fetchval', 'raw') and PY_DB_RECV.search(recv):
        return True
    return method == 'get' and recv.split('.')[-1] in ('session', 'db_session') and len(call.args) > 1


def _py_type_hints(func_node, own_nodes, imports):
    """Return (indexes, lists, strings, every name bound here) of a function's or module's own names."""
    indexes, lists, strings, bound = set(), set(), set(), set()
    if isinstance(func_node, PY_FUNCS):
        args = func_node.args
        for a in args.posonlyargs + args.args + args.kwonlyargs:
            bound.add(a.arg)
            base = ast.unparse(a.annotation).split('[', 1)[0].split('.')[-1] if a.annotation else ''
            if base in PY_INDEX_TYPES:
                indexes.add(a.arg)
            elif base in ('list', 'List', 'tuple', 'Tuple', 'Sequence', 'Iterable'):
                lists.add(a.arg)
            elif base in ('str', 'bytes'):
                strings.add(a.arg)
    for node in own_nodes:
        tgt = node.targets[0] if isinstance(node, ast.Assign) and len(node.targets) == 1 else (
            node.target if isinstance(node, ast.AnnAssign) else None)
        if not isinstance(tgt, ast.Name):
            continue
        name, val = tgt.id, node.value
        bound.add(name)
        if isinstance(val, (ast.Set, ast.Dict, ast.SetComp, ast.DictComp)):
            indexes.add(name)
        elif isinstance(val, (ast.List, ast.ListComp)):
            lists.add(name)
        elif isinstance(val, ast.Constant) and isinstance(val.value, (str, bytes)):
            strings.add(name)
        elif isinstance(val, ast.Call):
            cn = (_py_call_name(val, imports) or '').split('.')[-1]
            if cn in PY_INDEX_TYPES:
                indexes.add(name)
            elif cn in ('list', 'sorted'):
                lists.add(name)
            elif cn in ('str', 'bytes'):
                strings.add(name)
    return indexes, lists, strings, bound


def _py_in_transaction(stmts, loop):
    """Whether a transaction is open at the loop: a `with` around it, a BEGIN with no commit before it, or a commit
    only after the loop (the DB-API opens the transaction itself)."""
    begun, commits = -1, []
    for node in walk_own_stmts(stmts):
        if (isinstance(node, (ast.With, ast.AsyncWith)) and node.lineno <= loop.lineno <= node.end_lineno
                and any(PY_TXN_RE.search(ast.unparse(i.context_expr)) for i in node.items)):
            return True
        if isinstance(node, ast.Call):
            sql = _const_str(node).strip().upper()
            if node.lineno < loop.lineno and re.match(r'BEGIN\b', sql):
                begun = max(begun, node.lineno)
            elif re.match(r'(?:COMMIT|END)\b', sql) or (isinstance(node.func, ast.Attribute) and node.func.attr == 'commit'):
                commits.append(node.lineno)
    if any(loop.lineno <= ln <= loop.end_lineno for ln in commits):
        return False
    return (begun >= 0 and not any(begun <= ln < loop.lineno for ln in commits)) or any(ln > loop.end_lineno for ln in commits)


def _py_branch_refs(stmts, var_name, def_stmt=None):
    branches_hit, uncond_used, has_dispatch = 0, False, False
    for node in stmts:
        if node is def_stmt:
            continue
        if isinstance(node, (ast.If, ast.Match)):
            has_dispatch = True
            if isinstance(node, ast.If):
                heads, arms, cur = [node.test], [node.body], node.orelse
                while len(cur) == 1 and isinstance(cur[0], ast.If):
                    heads.append(cur[0].test)
                    arms.append(cur[0].body)
                    cur = cur[0].orelse
                if cur:
                    arms.append(cur)
            else:
                heads, arms = [node.subject, *(c.guard for c in node.cases if c.guard)], [c.body for c in node.cases]
            uncond_used = uncond_used or any(var_name in _names(h) for h in heads)
            branches_hit += sum(1 for arm in arms if any(var_name in _names(st) for st in arm))
        elif var_name in _names(node):
            uncond_used = True
    return has_dispatch, branches_hit, uncond_used


def _py_is_file_read(call, imports):
    """Whether the call reads a whole file or walks a folder tree (os.read and read(n) take only a part)."""
    cname = _py_call_name(call, imports) or ''
    method = call.func.attr if isinstance(call.func, ast.Attribute) else ''
    return cname in PY_READ_CALLS or method in PY_READ_METHODS or (method == 'read' and not call.args and not call.keywords)


def _py_leaves(loop, call):
    """Whether a return or break that always runs with the call ends the loop."""
    for node in ast.walk(loop):
        for field in ('body', 'orelse', 'finalbody'):
            block = getattr(node, field, None)
            if isinstance(block, list):
                k = next((i for i, st in enumerate(block) if any(n is call for n in ast.walk(st))), len(block))
                if any(isinstance(st, (ast.Return, ast.Break)) for st in block[k:]):
                    return True
    return False


def _py_read_guarded(stmts, call, loop=None):
    """Whether something in stmts keeps the read from taking the whole file each time: a seek on its handle, or a test on
    a saved revision or on the earlier result that decides whether the read runs. A guard that is only mentioned does not,
    nor a test on a saved time that the loop never updates."""
    values, targets, source = defaultdict(list), set(), '|'.join(map(re.escape, _names(call)))
    handle = call.func.value if isinstance(call.func, ast.Attribute) and call.func.attr in ('read', 'readlines') else (
        call.args[0] if call.args else None)

    def has(node):
        return any(n is call for n in ast.walk(node))

    for n in walk_own_stmts(stmts):
        if isinstance(n, ast.Assign):
            for t in n.targets:
                values[ast.unparse(t)].append(ast.unparse(n.value))
                if has(n.value):
                    targets.add(ast.unparse(t.value if isinstance(t, ast.Subscript) else t))
        elif (handle is not None and isinstance(n, ast.Call) and isinstance(n.func, ast.Attribute) and n.func.attr == 'seek'
                and n.args and n.lineno <= call.lineno and ast.unparse(n.func.value) == ast.unparse(handle)
                and not (len(n.args) == 1 and isinstance(n.args[0], ast.Constant) and n.args[0].value == 0)):
            return True

    given = None
    if loop and not _py_leaves(loop, call):
        given = {}
        for n in ast.walk(loop):
            if isinstance(n, (ast.Name, ast.Attribute)) and isinstance(n.ctx, ast.Store):
                given.setdefault(ast.unparse(n), [])
            elif isinstance(n, ast.Call) and isinstance(n.func, ast.Attribute) and n.func.attr in ('update', 'setdefault', 'set', 'put'):
                given.setdefault(ast.unparse(n.func.value), [])
        for name, texts in values.items():
            given.setdefault(name.split('[')[0], []).extend(texts)

    def says(node):
        if given is not None and unsaved_stamp(ast.unparse(node), given):
            return False
        # The path of the read itself is no guard, whatever its name.
        text = re.sub(rf'(?<![\w.])(?:{source})(?!\w)', '', ast.unparse(node)) if source else ast.unparse(node)
        return bool(GUARD_RE.search(text)) or any(
            re.search(rf'(?<![\w.]){re.escape(name)}(?!\w)', text) and (name in targets or any(GUARD_RE.search(v) for v in values[name]))
            for name in targets | set(values))

    def in_block(block):
        k = next(i for i, st in enumerate(block) if has(st))
        return in_node(block[k]) or any(
            isinstance(st, ast.If) and says(st.test) and any(arm and isinstance(arm[-1], PY_EXITS) for arm in (st.body, st.orelse))
            for st in block[:k])

    def in_node(node):
        tests = []
        if isinstance(node, (ast.If, ast.IfExp)):
            tests = [] if has(node.test) else [node.test]
        elif isinstance(node, ast.BoolOp):
            tests = node.values[:next(i for i, v in enumerate(node.values) if has(v))]
        elif isinstance(node, ast.Match):
            tests = [] if has(node.subject) else [node.subject]
        elif isinstance(node, ast.Try) and any(has(h) for h in node.handlers):
            tests = node.body
        if any(says(t) for t in tests):
            return True
        for _, field in ast.iter_fields(node):
            if isinstance(field, list) and field and isinstance(field[0], ast.stmt):
                if any(has(st) for st in field):
                    return in_block(field)
                continue
            for child in field if isinstance(field, list) else [field]:
                if isinstance(child, ast.AST) and has(child):
                    return in_node(child)
        return False

    return in_block(stmts)


def _py_is_eager_call(val, imports):
    if not isinstance(val, ast.Call):
        return False
    cname = _py_call_name(val, imports) or ''
    return (_py_is_file_read(val, imports) or cname in PY_DECODE_CALLS or cname in PY_SUBPROC
            or (cname in ('list', 'sorted') and bool(val.args) and _py_is_eager_call(val.args[0], imports)))


def _py_is_full_materialization(node, imports):
    if isinstance(node, ast.ListComp):
        return True
    if not isinstance(node, ast.Call):
        return False
    cname = _py_call_name(node, imports) or ''
    if cname in ('list', 'sorted') and node.args:
        return not (isinstance(node.args[0], ast.Call)
                    and (_py_call_name(node.args[0], imports) or '').endswith(('islice', 'nsmallest', 'nlargest')))
    if isinstance(node.func, ast.Attribute) and node.func.attr in ('fetchall', 'splitlines'):
        return not (node.func.attr == 'fetchall' and isinstance(node.func.value, ast.Call)
                    and SQL_LIMIT_RE.search(_const_str(node.func.value)))
    return False


def _py_is_bounded_slice_or_idx(node, caps):
    if not isinstance(node, ast.Subscript):
        return False
    if isinstance(node.slice, ast.Slice):
        return _is_capped_py_slice(node.slice, caps, math.inf) or (node.slice.lower is not None and isinstance(node.slice.lower, ast.UnaryOp))
    return ((isinstance(node.slice, ast.Constant) and node.slice.value == 0)
            or (isinstance(node.slice, ast.UnaryOp) and isinstance(node.slice.op, ast.USub)
                and isinstance(node.slice.operand, ast.Constant) and node.slice.operand.value == 1))


def _py_late_limit_in_scope(sf, owner, stmts, own_nodes, imports, caps, emit):
    assigned, uses, parent = {}, defaultdict(list), {}
    for node in own_nodes:
        ln, end_ln = getattr(node, 'lineno', 1), getattr(node, 'end_lineno', getattr(node, 'lineno', 1))
        if (isinstance(node, ast.Assign) and len(node.targets) == 1 and isinstance(node.targets[0], ast.Name)
                and _py_is_full_materialization(node.value, imports)):
            assigned[node.targets[0].id] = (ln, end_ln)
        if (isinstance(node, ast.Call) and isinstance(node.func, ast.Name)
                and node.func.id in ('len', 'sum', 'any', 'all') and node.args
                and _py_is_full_materialization(node.args[0], imports)):
            emit('late-limit', sf.path, owner, ln, end_ln, f'{node.func.id}() over full materialization', _line_of(sf.lines, ln))
        if isinstance(node, ast.Subscript) and _py_is_bounded_slice_or_idx(node, caps) and _py_is_full_materialization(node.value, imports):
            emit('late-limit', sf.path, owner, ln, end_ln, 'bounded slice/index over full materialization', _line_of(sf.lines, ln))
    if not assigned:
        return
    # A use in a nested function is a use too: walk everything, not only this scope's own nodes.
    for st in stmts:
        for node in ast.walk(st):
            for ch in ast.iter_child_nodes(node):
                parent[ch] = node
            if isinstance(node, ast.Name) and node.id in assigned and not isinstance(node.ctx, ast.Store):
                uses[node.id].append(node)
    for var, (ln, end_ln) in assigned.items():
        if uses[var] and all(
            (isinstance(p := parent.get(u), ast.Subscript) and p.value is u and _py_is_bounded_slice_or_idx(p, caps))
            or (isinstance(p, ast.Call) and isinstance(p.func, ast.Name) and p.func.id in ('len', 'sum', 'any', 'all') and u in p.args)
            for u in uses[var]
        ):
            emit('late-limit', sf.path, owner, ln, end_ln, f'{var} materialized fully but only bounded/scalar read escapes', _line_of(sf.lines, ln))


def _py_cmd_exec(call):
    if not call.args:
        return None
    arg0 = call.args[0]
    if isinstance(arg0, (ast.List, ast.Tuple)) and arg0.elts:
        e0 = arg0.elts[0]
        return os.path.basename(e0.value) if isinstance(e0, ast.Constant) and isinstance(e0.value, str) else None
    if isinstance(arg0, ast.JoinedStr) and arg0.values:
        arg0 = arg0.values[0]
    words = arg0.value.split() if isinstance(arg0, ast.Constant) and isinstance(arg0.value, str) else []
    return os.path.basename(words[0]) if words else None


def _py_is_early_return_probe(body_stmts, call_node):
    """Whether the command's own result ends the loop early: it, or the name that holds it, is the test of a return or
    a break. A test for a failed command (`!= 0`, a bare returncode) only reports an error."""
    held = {t.id for st in body_stmts for n in ast.walk(st) if isinstance(n, ast.Assign) and call_node in ast.walk(n.value)
            for t in n.targets if isinstance(t, ast.Name)}
    for st in body_stmts:
        for node in ast.walk(st):
            if not isinstance(node, ast.If) or not any(isinstance(sub, (ast.Return, ast.Break)) for sub in node.body):
                continue
            if any(n is call_node for n in ast.walk(node.test)):
                return True
            if held & _names(node.test) and not re.search(r'!= 0|returncode$', ast.unparse(node.test)):
                return True
    return False


# Python: loops


class _PyLoop:
    """What one loop's own body changes. varying: names with a new value on each iteration; grown: collections the body
    adds to that are not started again on each iteration."""

    def __init__(self, node, imports):
        self.varying = _names(node.target) if not isinstance(node, ast.While) else set()
        self.grown, binds = set(), []
        for n in ast.walk(ast.Module(body=node.body, type_ignores=[])):
            if isinstance(n, ast.Assign):
                for t in n.targets:
                    if isinstance(t, ast.Subscript) and isinstance(t.value, ast.Name):
                        self.grown.add(t.value.id)
                    binds.append(({x.id for x in ast.walk(t) if isinstance(x, ast.Name) and isinstance(x.ctx, ast.Store)}, n.value))
            elif isinstance(n, (ast.AnnAssign, ast.NamedExpr)) and n.value and isinstance(n.target, ast.Name):
                binds.append(({n.target.id}, n.value))
            elif isinstance(n, ast.withitem) and n.optional_vars:
                binds.append((_names(n.optional_vars), n.context_expr))
            elif isinstance(n, (ast.For, ast.AsyncFor, ast.comprehension)):
                self.varying |= _names(n.target)
            elif (isinstance(n, ast.Call) and isinstance(n.func, ast.Attribute) and isinstance(n.func.value, ast.Name)
                    and n.func.attr in ('append', 'extend', 'insert', 'add', 'update', 'setdefault')):
                self.grown.add(n.func.value.id)
        changed = True
        while changed:
            changed = False
            for names, value in binds:
                if not names <= self.varying and not names & _names(value) and not self._same(value, imports):
                    self.varying |= names
                    changed = True
        self.grown -= self.varying

    def _same(self, value, imports):
        """Whether the value is the same on each iteration: only fixed names, literals and calls that build a path."""
        return all(
            n.id not in self.varying if isinstance(n, ast.Name)
            else (_py_call_name(n, imports) or '') in PY_SAME_CALLS if isinstance(n, ast.Call)
            else not isinstance(n, (ast.List, ast.Dict, ast.Set, ast.ListComp, ast.SetComp, ast.DictComp, ast.GeneratorExp, ast.Await))
            for n in ast.walk(value))


def _py_growing_copy(tgt, val, loop, imports):
    """Whether `tgt = val` copies a collection that grows on each iteration."""
    def holds(node, name):
        return isinstance(node, ast.Name) and node.id == name

    if isinstance(val, ast.ListComp):
        src = val.elt.value if isinstance(val.elt, ast.Subscript) else None
        return isinstance(src, ast.Name) and src.id not in {n for g in val.generators for n in _names(g.target)} and bool(
            loop.grown & {src.id, *_names(val.generators[0].iter)})
    if tgt in loop.varying:
        return False
    if isinstance(val, ast.BinOp) and isinstance(val.op, ast.Add):
        left = val.left
        return (holds(left, tgt) and isinstance(val.right, (ast.List, ast.Tuple, ast.ListComp))) or (
            isinstance(left, ast.Call) and _py_call_name(left, imports) == 'list' and bool(left.args) and holds(left.args[0], tgt))
    if isinstance(val, (ast.List, ast.Tuple)):
        return len(val.elts) > 1 and any(isinstance(e, ast.Starred) and holds(e.value, tgt) for e in val.elts)
    if isinstance(val, ast.Dict):
        spreads = [v for k, v in zip(val.keys, val.values) if k is None]
        return any(holds(v, tgt) for v in spreads) and (
            len(spreads) > 1 or any(k is not None and not isinstance(k, ast.Constant) for k in val.keys))
    return (isinstance(val, ast.Call) and _py_call_name(val, imports) in ('copy.deepcopy', 'copy.copy', 'sorted', 'list')
            and bool(val.args) and holds(val.args[0], tgt) and tgt in loop.grown)


def _py_comp_loop(comp, bounds):
    """The loop a comprehension runs, as a `for` statement over the first of its collections that is not small."""
    gens = comp.generators
    elts = [comp.key, comp.value] if isinstance(comp, ast.DictComp) else [comp.elt]
    body = [ast.Expr(e) for e in (*(g.iter for g in gens[1:]), *(test for g in gens for test in g.ifs), *elts)]
    src = next((g.iter for g in gens if not _is_small_py_iter(g.iter, bounds)), gens[0].iter)
    loop = ast.For(target=ast.Tuple([g.target for g in gens], ast.Store()), iter=src, body=body, orelse=[])
    for node in (loop, *body):
        ast.copy_location(node, comp)
    return loop


def _scan_python_loop(sf, owner, loop_node, scope_stmts, imports, bounds, hints, emit, probe=False):
    """Run the loop detectors over one loop; probe says that its reader stops it at the first match."""
    if _is_small_py_loop(loop_node, bounds):
        return
    indexes, lists, strings, _ = hints
    loop = _PyLoop(loop_node, imports)
    unbounded = isinstance(loop_node, ast.While) and isinstance(loop_node.test, ast.Constant)
    ctx = _site(sf.path, owner, loop_node.lineno, loop_node.lineno)

    def says(rx):
        return rx.search(ast.unparse(loop_node))

    def is_searched(node):
        """Whether node names a collection that is not indexed, not small, not text and the same on each iteration."""
        return (isinstance(node, ast.Name) and node.id not in indexes and node.id not in strings and node.id not in loop.varying
                and not STR_NAME_RE.match(node.id) and not _is_small_py_iter(node, bounds))

    def nested(node):
        return isinstance(node, PY_DEFS) or (isinstance(node, PY_LOOPS) and not _is_small_py_loop(node, bounds))

    for node in walk_own_stmts(loop_node.body, nested):
        def report(det, amplifier, at=node):
            emit(det, sf.path, owner, at.lineno, at.end_lineno, amplifier, _line_of(sf.lines, at.lineno), ctx)

        if isinstance(node, ast.Compare):
            for op, comp in zip(node.ops, node.comparators):
                if isinstance(op, (ast.In, ast.NotIn)) and is_searched(comp) and (comp.id in lists or comp.id in loop.grown):
                    report('quadratic-lookup', f'growing list {comp.id} scanned inside loop' if comp.id in loop.grown
                           else f'linear lookup in {comp.id} inside loop')
        elif isinstance(node, ast.Call):
            cname = _py_call_name(node, imports) or ''
            if (isinstance(node.func, ast.Attribute) and node.func.attr in ('index', 'count') and is_searched(node.func.value)
                    and node.func.value.id in lists | loop.grown):
                report('quadratic-lookup', f'{node.func.value.id}.{node.func.attr}() inside loop')
            if isinstance(node.func, ast.Name) and node.func.id in ('any', 'all', 'next', 'filter'):
                gen = next((a for a in node.args if isinstance(a, ast.GeneratorExp)), None)
                tgt = gen.generators[0].iter if gen else (node.args[1] if node.func.id == 'filter' and len(node.args) == 2 else None)
                if is_searched(tgt):
                    report('quadratic-lookup', f'{node.func.id}() scans {tgt.id} inside loop')
            if _py_is_db_call(node, imports):
                sql = _const_str(node)
                if not SQL_SET_QUERY_RE.search(sql) and not (SQL_WRITE_RE.search(sql) and _py_in_transaction(scope_stmts, loop_node)):
                    report('db-n-plus-one', f'DB call {cname} inside loop')
            if ((_py_is_file_read(node, imports) or cname in PY_DECODE_CALLS) and not _names(node) & loop.varying
                    and not _py_read_guarded(loop_node.body, node, loop_node)):
                report('repeated-full-read', f'repeated full read {cname or node.func.attr} in loop')
            if (cname in PY_SUBPROC and (cmd := _py_cmd_exec(node)) in FANOUT_CMDS and not (unbounded and says(BACKOFF_RE))
                    and not probe and not _py_is_early_return_probe(loop_node.body, node)):
                report('process-fanout', f'spawns {cmd} per loop item')
        elif isinstance(node, ast.Assign) and len(node.targets) == 1 and isinstance(node.targets[0], ast.Name):
            tgt = node.targets[0].id
            if _py_growing_copy(tgt, node.value, loop, imports):
                report('growing-copy', f'{tgt} rebuilt by full copy in loop')
        elif isinstance(node, ast.ListComp) and node.generators[0].ifs and is_searched(node.generators[0].iter):
            report('quadratic-lookup', f'filtered scan over {node.generators[0].iter.id} inside loop')


def _scan_python_eager(sf, owner, stmts, imports, emit):
    for st in stmts:
        if (isinstance(st, ast.Assign) and len(st.targets) == 1 and isinstance(st.targets[0], ast.Name)
                and _py_is_eager_call(st.value, imports)):
            has_disp, hits, uncond = _py_branch_refs(stmts, st.targets[0].id, st)
            if has_disp and hits == 1 and not uncond:
                emit('eager-startup', sf.path, owner, st.lineno, st.end_lineno,
                     f'{st.targets[0].id} loaded unconditionally at startup for 1 branch', _line_of(sf.lines, st.lineno))


def _scan_python_loops(sf, owner, stmts, nodes, imports, bounds, hints, emit):
    stopped = {id(arg) for n in nodes if isinstance(n, ast.Call) and isinstance(n.func, ast.Name) and n.func.id in ('any', 'all', 'next')
               for arg in n.args}
    for node in nodes:
        if isinstance(node, PY_LOOPS):
            _scan_python_loop(sf, owner, node, stmts, imports, bounds, hints, emit)
        elif isinstance(node, PY_COMPS):
            _scan_python_loop(sf, owner, _py_comp_loop(node, bounds), stmts, imports, bounds, hints, emit, probe=id(node) in stopped)


def _scan_python(sf, tree, small_enums, tree_indexes, tree_caps, emit):
    imports = _py_imports(tree)
    nodes = list(walk_own_stmts(tree.body))
    module = _py_type_hints(tree, nodes, imports)
    module[0].update(set(tree_indexes) - module[3])
    _py_late_limit_in_scope(sf, '<module>', tree.body, nodes, imports, tree_caps, emit)
    _scan_python_eager(sf, '<module>', tree.body, imports, emit)
    _scan_python_loops(sf, '<module>', tree.body, nodes, imports, Bounds(set(small_enums), tree_caps), module, emit)
    for owner, _start, _end, _is_async, node in _py_scopes(sf, tree):
        short = owner.split('.')[-1]
        nodes = list(walk_own_stmts(node.body))
        own = _py_type_hints(node, nodes, imports)
        hints = [mine | (outer - own[3]) for mine, outer in zip(own, module)]
        local = own[3] | {n.id for n in nodes if isinstance(n, ast.Name) and isinstance(n.ctx, ast.Store)}
        caps = {name: value for name, value in tree_caps.items() if name not in local} | int_constants(nodes)
        _py_late_limit_in_scope(sf, owner, node.body, nodes, imports, caps, emit)
        cached = any(re.search(r'cache|memo', ast.unparse(d), re.IGNORECASE) for d in node.decorator_list)
        if STARTUP_NAME_RE.match(short) and not cached:
            _scan_python_eager(sf, owner, node.body, imports, emit)
        _scan_python_loops(sf, owner, node.body, nodes, imports, Bounds(set(small_enums) - own[3], caps), hints, emit)
        if REFRESH_NAME_RE.search(short) and not cached:
            read = next((sub for sub in nodes if isinstance(sub, ast.Call) and _py_is_file_read(sub, imports)
                         and not _py_read_guarded(node.body, sub)), None)
            if read:
                emit('repeated-full-read', sf.path, owner, read.lineno, read.end_lineno,
                     f'full read in refresh path {short}', _line_of(sf.lines, read.lineno))


# SQL


def _scan_sql(sf, emit):
    clean = _cut_comments(sf.text, SQL_SCAN)
    for m in re.finditer(r'\bWITH\s+([A-Za-z_]\w*)\s+AS\s*\(([^;]+?)\)\s*(SELECT\b[^;]+)', clean, re.IGNORECASE | re.DOTALL):
        if (re.search(r'\bSELECT\b', m.group(2), re.IGNORECASE) and not SQL_LIMIT_RE.search(m.group(2))
                and (SQL_LIMIT_RE.search(m.group(3)) or re.search(r'\b(?:COUNT|EXISTS)\s*\(', m.group(3), re.IGNORECASE))):
            ln = clean.count('\n', 0, m.start()) + 1
            emit('late-limit', sf.path, '<sql>', ln, ln, f'CTE {m.group(1)} has no LIMIT before outer cap/aggregate', _line_of(sf.lines, ln))
    for m in re.finditer(r'\bSELECT\b[^;]*?\bFROM\s*\(\s*(SELECT\b[^;]+?)\s*\)\s*(?:AS\s+)?[A-Za-z_]\w*([^;]*)', clean, re.IGNORECASE | re.DOTALL):
        if not SQL_LIMIT_RE.search(m.group(1)) and (SQL_LIMIT_RE.search(m.group(2)) or re.search(r'\b(?:COUNT|EXISTS)\s*\(', m.group(0)[:m.start(1) - m.start()], re.IGNORECASE)):
            ln = clean.count('\n', 0, m.start()) + 1
            emit('late-limit', sf.path, '<sql>', ln, ln, 'subquery has no LIMIT before outer cap/aggregate', _line_of(sf.lines, ln))


def select(candidates, exclude_ids=None, fingerprints=None):
    """Rank the candidates, a `Measured hot` one first, and keep the open ones within the quotas.

    Returns (kept, number handled, number over a quota)."""
    ranked = sorted(candidates, key=lambda c: (c.get('measured', {}).get('state') != 'hot', c['priority'],
                                               DET_PRIORITY[c['detector']], c['path'], c['line'], c['id']))
    # A handled candidate must not use up the quota of an open one, or no later scan shows the open one.
    actionable, handled = auditcommon.filter_handled(ranked, exclude_ids or frozenset(), fingerprints)
    kept, per_file, per_det, dropped = [], Counter(), Counter(), 0
    for item in actionable:
        if per_file[item['path']] >= PER_FILE or per_det[item['detector']] >= PER_DETECTOR:
            dropped += 1
            continue
        per_file[item['path']] += 1
        per_det[item['detector']] += 1
        kept.append(item)
    return kept, handled, dropped


def scan(files, project, area=None, unbounded=False):
    """Run all 7 three-proof detectors over the production files in the area; the other files give only name facts."""
    supported = [sf for sf in files if sf.production and sf.lang in SUPPORTED_LANGS]
    sql_files = [sf for sf in supported if sf.lang == 'sql' and _is_in_area(sf.path, area)]
    prepared, parse_errors = prepare_files([sf for sf in supported if sf.lang != 'sql'])
    trees = {pf.sf.path: pf.py_tree for pf in prepared if pf.py_tree is not None}
    facts = TreeFacts([pf.sf for pf in prepared], trees, {pf.sf.path: pf.cleaned_text for pf in prepared})
    scanned = [pf for pf in prepared if _is_in_area(pf.sf.path, area)]
    raw_items, ordinals, seen = [], Counter(), set()

    def emit(det, path, symbol, line, end_line, amplifier, evidence, context=None):
        # One site is one candidate, also when two rules of a detector (a loop and a refresh path) name it.
        if (det, path, line) in seen:
            return
        seen.add((det, path, line))
        n = ordinals[(det, path, symbol)]
        ordinals[(det, path, symbol)] += 1
        raw_items.append(_make_candidate(det, path, symbol, line, end_line, n, amplifier, evidence, context))

    for pf in scanned:
        sf = pf.sf
        small_enums, indexes, caps = facts.visible(sf)
        if sf.lang == 'python':
            _scan_python(sf, pf.py_tree, small_enums, indexes, caps, emit)
        elif sf.lang == 'shell':
            scan_shell(sf, pf.cleaned_text, emit)
        else:
            scan_brace(sf, pf.cleaned_text, pf.masked_text, small_enums, indexes, emit)
    for sf in sql_files:
        _scan_sql(sf, emit)

    _set_pair_ids(raw_items, {sf.path: sf for sf in supported}, project)
    raw_items.sort(key=lambda c: (c['priority'], DET_PRIORITY[c['detector']], c['path'], c['line'], c['id']))
    selected, handled, quota_dropped = (raw_items, 0, 0) if unbounded else select(raw_items)
    return {
        'candidates': selected,
        'coverage': {
            'scannedFiles': len(scanned) + len(sql_files),
            'parseErrors': parse_errors,
            'candidateGroupsTotal': len(raw_items),
            'handledGroups': handled,
            'quotaDropped': quota_dropped,
            'wholeTreeEnums': len(facts.enums),
            'wholeTreeIndexes': len(facts.indexes),
        },
        'parseErrors': parse_errors,
    }


def _skip_path(path, mode, extra_exts, extra_names):
    return auditcommon.skip_reason_path(path, mode, extra_exts, extra_names) or (
        'nonProduction' if auditcommon.is_non_prod_path(path) else None)


def scan_repo(root, sha, project=None, area=None, unbounded=False):
    """Load the tracked production blobs at the pinned commit SHA (docs and tests are never read) and run the scanner."""
    proj = project or os.path.basename(root) or 'repo'
    files, skipped = auditcommon.load_files(root, sha, None, extra_exts=EXTRA_EXTS, skip_path=_skip_path)
    result = scan(files, proj, area=area, unbounded=unbounded)
    coverage = result['coverage']
    skipped.setdefault('nonProduction', 0)
    skipped['parseErrors'] += coverage.pop('parseErrors')
    return {
        'version': VERSION, 'project': proj, 'sha': sha, 'area': area,
        'skipped': skipped, **coverage, 'candidates': result['candidates'],
    }


def main(argv=None):
    ap = argparse.ArgumentParser(description='Pinned pure-code performance audit scanner')
    ap.add_argument('--repo', default='.')
    ap.add_argument('--sha', default='HEAD')
    ap.add_argument('--project', default=None)
    ap.add_argument('--area', default=None)
    ap.add_argument('--unbounded', action='store_true')
    args = ap.parse_args(argv)
    try:
        root = ca.git(args.repo, 'rev-parse', '--show-toplevel')
        sha = ca.revision(root, args.sha, '--sha')
        doc = scan_repo(root, sha, project=args.project, area=args.area, unbounded=args.unbounded)
    except ValueError as exc:
        sys.stderr.write(f'perfaudit_scan: {exc}\n')
        return 1
    sys.stdout.write(json.dumps(doc, separators=(',', ':'), sort_keys=True) + '\n')
    return 0


if __name__ == '__main__':
    sys.exit(main())

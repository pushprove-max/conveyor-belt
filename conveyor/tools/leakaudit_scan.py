# SPDX-License-Identifier: Apache-2.0
"""Whole-repo multi-language Resource Leaks & Unbounded Growth scanner (Python 3 stdlib only).

Implements four high-precision v1 detectors across Python, JS/TS, Shell, Go, and Rust:
  1. undisposed-listener (P1, Never released): timers, sockets, observers, or listeners on
     long-lived targets in repeatable scopes missing matching teardown.
  2. unreleased-handle (P1 Never released / P2 Error path leaks): unmanaged FDs, sockets, locks,
     tickers, HTTP bodies, SQL rows, or manual Rust allocations missing scoped cleanup.
  3. unreaped-child-temp (P1 Never released / P2 Error path leaks): unreaped subprocesses in
     long-lived code, plus temp files (mktemp/mkstemp/delete=False/CreateTemp/mkdtemp) even in CLIs.
  4. unbounded-growth (P2, Grows forever): persistent collections with dynamic keys in proven
     long-lived scopes and zero eviction or bound in any production file (cross-file alias aware).
"""
import ast
import os
import re
import sys
from collections import Counter

HERE = os.path.dirname(os.path.abspath(__file__))
ENGINE = os.path.dirname(HERE)
if HERE not in sys.path:
    sys.path.insert(0, HERE)
if ENGINE not in sys.path:
    sys.path.insert(0, ENGINE)
import auditcommon
from deadcodeaudit_scan import _is_in_area
from leakaudit_graph import (
    build_import_graph,
    build_residency,
    collect_growth_candidates,
)
from ssotaudit_scan import (
    _find_brace_end,
    _py_call_name,
    _py_imports,
    evidence_digest,
    prepare_files,
    stable_digest,
)

PER_FILE = 3
PER_DETECTOR = 10
SUPPORTED_LANGS = frozenset({'python', 'javascript', 'typescript', 'shell', 'go', 'rust'})
DET_PRIORITY = {
    'undisposed-listener': 0,
    'unreleased-handle': 1,
    'unreaped-child-temp': 2,
    'unbounded-growth': 3,
}

LONG_LIVED_TARGETS = frozenset({
    'window', 'document', 'process', 'globalThis', 'self', 'global', 'emitter', 'bus',
    'eventBus', 'events', 'hub', 'broker', 'socket', 'ws', 'signal', 'signals',
})
REPEATABLE_SCOPE_RE = re.compile(
    r'^(?:useEffect|useLayoutEffect|componentDidMount|connectedCallback|mount\w*|onMount|'
    r'render\w*|draw\w*|open\w*|connect\w*|reconnect\w*|attach\w*|subscribe\w*|initSession|start|setup|register|'
    r'handle\w*|on[A-Z]\w*)$'
)
TEARDOWN_METHOD_RE = re.compile(
    r'(?:^|_)(?:__exit__|__del__|close|dispose|destroy|unmount|disconnectedCallback|'
    r'componentWillUnmount|teardown|cleanup|shutdown|stop|release|disconnect)(?:$|_)',
    re.IGNORECASE,
)
LOCAL_DOM_RE = re.compile(
    r'\b(?:const|let|var)\s+([A-Za-z_$][A-Za-z0-9_$]*)\s*=\s*(?:document\.createElement|'
    r'document\.createDocumentFragment|new\s+(?:HTMLElement|Element|Image|Audio|EventTarget|AbortController))\b'
)
INIT_LATCH_RE = re.compile(
    r'\bif\s*\(\s*(?:this\.|self\._?|_)?(?:initialized|inited|installed|bound|registered|didInit|once)\b'
    r'[^;{]{0,40}\)\s*return\b',
    re.IGNORECASE,
)
PY_HANDLE_CALLS = frozenset({
    'os.open', 'socket.socket', 'socket', 'sqlite3.connect', 'urllib.request.urlopen',
    'http.client.HTTPConnection', 'http.client.HTTPSConnection', 'open',
})
GO_FUNC_RE = re.compile(r'^\s*func\s+(?:\([^)]*\)\s*)?([A-Za-z_][A-Za-z0-9_]*)\s*\(')
JS_FUNC_RE = re.compile(
    r'^\s*(?:export\s+)?(?:default\s+)?(?:async\s+)?function\s*\*?\s*([A-Za-z_$][\w$]*)\s*\(|'
    r'^\s*(?:export\s+)?(?:const|let|var)\s+([A-Za-z_$][\w$]*)\s*(?::[^=]+)?=\s*(?:async\s+)?\([^)]*\)\s*=>|'
    r'^\s*(?:async\s+)?([A-Za-z_$][\w$]*)\s*\([^)]*\)\s*\{'
)
JS_CLASS_RE = re.compile(r'^\s*(?:export\s+)?(?:default\s+)?(?:abstract\s+)?class\s+([A-Za-z_$][\w$]*)\b')
RUST_FUNC_RE = re.compile(r'^\s*(?:pub(?:\([^)]*\))?\s+)?(?:async\s+)?fn\s+([A-Za-z_][A-Za-z0-9_]*)\s*[<(]')
SH_FUNC_RE = re.compile(r'^\s*(?:function\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*\(\s*\)\s*\{')
SH_MKTEMP_RE = re.compile(r'^\s*(?:local\s+|export\s+|readonly\s+)?([A-Za-z_][A-Za-z0-9_]*)=(?:"|\')?(?:\$\(\s*mktemp\b|`\s*mktemp\b)')
SH_EXEC_FD_RE = re.compile(r'^\s*exec\s+(\d+)(?:>>?|<>)(\S+)')
SH_CLOSE_FD_RE = re.compile(r'\bexec\s+{fd}(?:>&-|<>-|<&-)')
SH_EARLY_EXIT_RE = re.compile(r'\b(?:return|exit|die|fail)\b')
BRACE_RESERVED = frozenset({'if', 'for', 'while', 'switch', 'catch', 'with', 'else', 'try', 'return', 'new', 'function'})

__all__ = ['PER_DETECTOR', 'PER_FILE', 'scan', 'target_pair_id', 'verify_witness']


def target_pair_id(project, det, path, owner, target, n=0):
    """Target-based identity: fixing one target never renumbers sibling targets."""
    return f'{det}:{stable_digest([project, det, path, owner, target, n])}'


def _site(path, symbol, line, end_line=None):
    return {'path': path, 'symbol': symbol, 'line': max(1, line), 'endLine': max(1, line, end_line or line)}


def _make_candidate(project, det, kind, condition, priority, score, path, owner, target, n,
                    acquire, lifecycle, evidence, subkind):
    pid = target_pair_id(project, det, path, owner, target, n)
    witness = {
        'detector': det, 'path': path, 'owner': owner, 'target': target, 'n': n,
        'acquireLine': acquire['line'], 'kind': kind, 'condition': condition, 'subkind': subkind,
    }
    fp = evidence_digest([det, path, owner, target, n, acquire, lifecycle, evidence, witness])
    locs = [acquire] + ([lifecycle] if lifecycle else [])
    return {
        'id': pid, 'pairIds': [pid], 'detector': det, 'kind': kind, 'condition': condition,
        'priority': priority, 'score': score, 'key': f'{owner}:{target}',
        'path': path, 'line': acquire['line'], 'endLine': acquire['endLine'], 'symbol': owner,
        'acquire': acquire, 'lifecycle': lifecycle, 'locations': locs,
        'evidence': evidence, 'evidenceFingerprint': fp, 'witness': witness,
    }


def _line_of(lines, idx):
    return lines[idx - 1].strip() if 1 <= idx <= len(lines) else ''


def _brace_scopes(lines, lang, masked_lines=None):
    """Extract (owner, start_line, end_line, is_class_method) scopes for brace languages."""
    mlines = masked_lines if masked_lines is not None else lines
    pat = JS_FUNC_RE if lang in ('javascript', 'typescript') else (GO_FUNC_RE if lang == 'go' else RUST_FUNC_RE)
    scopes = []
    class_stack = []
    for i in range(min(len(lines), len(mlines))):
        raw = mlines[i]
        if lang in ('javascript', 'typescript') and (cm := JS_CLASS_RE.match(raw)):
            if '{' in raw:
                end = _find_brace_end(mlines, i)
                if end is None:
                    continue
                class_stack.append((cm.group(1), end + 1))
            else:
                class_stack.append((cm.group(1), i + 1))
            continue
        while class_stack and i + 1 > class_stack[-1][1]:
            class_stack.pop()
        if m := pat.match(raw):
            name = next((g for g in m.groups() if g), None)
            if not name or name in BRACE_RESERVED:
                continue
            if '{' not in raw and i + 1 < len(mlines) and '{' not in mlines[i + 1]:
                continue
            end_idx = _find_brace_end(mlines, i if '{' in raw else i + 1)
            if end_idx is None:
                continue
            owner = f'{class_stack[-1][0]}.{name}' if class_stack else name
            scopes.append((owner, i + 1, max(i + 1, end_idx + 1), bool(class_stack)))
    return scopes


def _shell_scopes(lines, masked_lines=None):
    mlines = masked_lines if masked_lines is not None else lines
    scopes, i = [], 0
    while i < len(mlines):
        m = SH_FUNC_RE.match(mlines[i])
        if m:
            end_idx = _find_brace_end(mlines, i)
            if end_idx is None:
                i += 1
                continue
            scopes.append((m.group(1), i + 1, max(i + 1, end_idx + 1), False))
            i = max(i + 1, end_idx + 1)
        else:
            i += 1
    return scopes


def _scope_for_line(scopes, line_no):
    best = ('<module>', 1, 10**9, False)
    for sc in scopes:
        if sc[1] <= line_no <= sc[2] and (sc[2] - sc[1]) <= (best[2] - best[1]):
            best = sc
    return best


def _py_arg_matches_target(arg, target_name):
    if isinstance(arg, ast.Name) and arg.id == target_name:
        return True
    return (isinstance(arg, ast.Attribute) and arg.attr == 'name'
            and isinstance(arg.value, ast.Name) and arg.value.id == target_name)


def _py_call_cleans_target(call, target_name, methods, imports):
    cname = _py_call_name(call, imports) or ''
    if any(
        cname == f'{target_name}.{m}'
        or ((cname == m or cname.endswith(f'.{m}'))
            and any(_py_arg_matches_target(a, target_name) for a in call.args))
        for m in methods
    ):
        return True
    return (isinstance(call.func, ast.Attribute) and call.func.attr in methods
            and isinstance(call.func.value, ast.Call)
            and (_py_call_name(call.func.value, imports) or '').endswith('Path')
            and any(_py_arg_matches_target(a, target_name) for a in call.func.value.args))


def _py_has_finally_cleanup(stmts, target_name, methods, imports):
    for node in stmts:
        if isinstance(node, ast.Try):
            for fstmt in node.finalbody:
                for sub in ast.walk(fstmt):
                    if isinstance(sub, ast.Call) and _py_call_cleans_target(sub, target_name, methods, imports):
                        return True
    return False


def _py_returned_or_stored(stmts, target_name, has_teardown):
    for node in stmts:
        for sub in ast.walk(node):
            if (isinstance(sub, ast.Return) and sub.value is not None
                    and any(isinstance(n, ast.Name) and n.id == target_name for n in ast.walk(sub.value))):
                return True
            if has_teardown and isinstance(sub, ast.Assign):
                for t in sub.targets:
                    if (isinstance(t, ast.Attribute) and isinstance(t.value, ast.Name) and t.value.id == 'self'
                            and any(isinstance(n, ast.Name) and n.id == target_name for n in ast.walk(sub.value))):
                        return True
    return False


def _py_thread_wait(stmts, target_name):
    for node in stmts:
        for sub in ast.walk(node):
            if isinstance(sub, ast.Call):
                for kw in sub.keywords:
                    if (kw.arg == 'target' and isinstance(kw.value, ast.Attribute)
                            and isinstance(kw.value.value, ast.Name) and kw.value.value.id == target_name
                            and kw.value.attr in ('wait', 'communicate', 'kill', 'terminate')):
                        return True
    return False


def _py_early_exit_before(stmts, target_name, cleanup_line, start_line):
    for node in stmts:
        ln = getattr(node, 'lineno', 0)
        if ln <= start_line or ln >= cleanup_line:
            continue
        for sub in ast.walk(node):
            if isinstance(sub, (ast.Return, ast.Raise)):
                return ln
    return 0


def _py_cleanup_line(stmts, target_name, methods, start_line, imports):
    for node in stmts:
        ln = getattr(node, 'lineno', 0)
        if ln <= start_line:
            continue
        for sub in ast.walk(node):
            if isinstance(sub, ast.Call) and _py_call_cleans_target(sub, target_name, methods, imports):
                return ln
    return 0


def _py_is_temp_delete_false(call, imports):
    cname = _py_call_name(call, imports) or ''
    return (cname in ('tempfile.NamedTemporaryFile', 'NamedTemporaryFile')
            and any(kw.arg == 'delete' and isinstance(kw.value, ast.Constant) and kw.value.value is False
                    for kw in call.keywords))


def _scan_python(sf, tree, is_long, ignore_residency, project, emit):
    imports = _py_imports(tree)

    classes = {n.name: n for n in ast.walk(tree) if isinstance(n, ast.ClassDef)}
    class_teardown = {
        cname: any(isinstance(m, (ast.FunctionDef, ast.AsyncFunctionDef)) and TEARDOWN_METHOD_RE.search(m.name)
                   for m in cnode.body)
        for cname, cnode in classes.items()
    }

    def scan_body(owner, stmts, cls_name=None, is_init=False):
        has_td = bool(cls_name and class_teardown.get(cls_name))
        local_dom = set()

        # Check try-body acquires cleaned in their enclosing try's finalbody, or a later
        # try/finally in the same block with no intervening return/raise.
        def _covered_by_finally(name, methods, cur_st, cur_scope):
            for outer in stmts:
                if (isinstance(outer, ast.Try) and any(s is cur_st for s in outer.body)
                        and _py_has_finally_cleanup([outer], name, methods, imports)):
                    return True
            cur_end = getattr(cur_st, 'end_lineno', cur_st.lineno)
            for node in cur_scope:
                if (isinstance(node, ast.Try) and node.lineno > cur_end
                        and _py_has_finally_cleanup([node], name, methods, imports)
                        and not (isinstance(cur_st, (ast.With, ast.AsyncWith))
                                 and _py_early_exit_before(cur_st.body, name, node.lineno, cur_st.lineno))
                        and not _py_early_exit_before(cur_scope, name, node.lineno, cur_st.lineno)):
                    return True
            return False

        # Flatten top-level and compound body statements.
        flat = []
        for st in stmts:
            flat.append((st, stmts))
            if isinstance(st, (ast.If, ast.For, ast.AsyncFor, ast.While)):
                flat.extend((sub, st.body) for sub in st.body)
                flat.extend((sub, st.orelse) for sub in st.orelse)
            elif isinstance(st, (ast.With, ast.AsyncWith, ast.Try)):
                flat.extend((sub, st.body) for sub in st.body)
        for st, scope_stmts in flat:
            if isinstance(st, (ast.With, ast.AsyncWith)):
                for item in st.items:
                    if not isinstance(item.context_expr, ast.Call):
                        continue
                    if not _py_is_temp_delete_false(item.context_expr, imports):
                        continue
                    path_var = item.optional_vars.id if isinstance(item.optional_vars, ast.Name) else ''
                    if not path_var or _py_returned_or_stored(stmts, path_var, has_td):
                        continue
                    methods = ('unlink', 'remove', 'rmtree', 'replace', 'move')
                    if _covered_by_finally(path_var, methods, st, scope_stmts):
                        continue
                    cline = _py_cleanup_line(st.body, path_var, methods, st.lineno, imports)
                    if cline:
                        early = _py_early_exit_before(st.body, path_var, cline, st.lineno)
                    else:
                        cline = _py_cleanup_line(scope_stmts, path_var, methods, st.lineno, imports)
                        early = (
                            _py_early_exit_before(st.body, path_var, cline, st.lineno)
                            or _py_early_exit_before(scope_stmts, path_var, cline, st.lineno)
                        ) if cline else 0
                    if cline:
                        if early:
                            emit('unreaped-child-temp', 'Subprocess/temp', 'Error path leaks', 2,
                                 sf.path, owner, path_var, _site(sf.path, owner, st.lineno, getattr(st, 'end_lineno', st.lineno)),
                                 _site(sf.path, owner, early, early), _line_of(sf.lines, st.lineno), 'temp')
                    else:
                        emit('unreaped-child-temp', 'Subprocess/temp', 'Never released', 1,
                             sf.path, owner, path_var, _site(sf.path, owner, st.lineno, getattr(st, 'end_lineno', st.lineno)),
                             None, _line_of(sf.lines, st.lineno), 'temp')
                continue

            if isinstance(st, ast.Assign) and len(st.targets) == 1 and isinstance(st.targets[0], ast.Name):
                cname = _py_call_name(st.value, imports) if isinstance(st.value, ast.Call) else ''
                if cname in ('os.open', 'socket.socket', 'socket', 'sqlite3.connect',
                             'urllib.request.urlopen', 'http.client.HTTPConnection',
                             'http.client.HTTPSConnection', 'open',
                             'tempfile.mkstemp', 'mkstemp', 'tempfile.mkdtemp', 'mkdtemp',
                             'tempfile.NamedTemporaryFile', 'NamedTemporaryFile',
                             'subprocess.Popen', 'Popen'):
                    pass
                elif cname and 'createElement' in cname:
                    local_dom.add(st.targets[0].id)

            # Collect calls assigned or bare at statement level.
            if isinstance(st, ast.Assign) and isinstance(st.value, ast.Call):
                call = st.value
                tname = st.targets[0].id if isinstance(st.targets[0], ast.Name) else (
                    f'self.{st.targets[0].attr}' if isinstance(st.targets[0], ast.Attribute)
                    and isinstance(st.targets[0].value, ast.Name) and st.targets[0].value.id == 'self' else None
                )
            elif isinstance(st, ast.Expr) and isinstance(st.value, ast.Call):
                call, tname = st.value, None
            elif isinstance(st, ast.Assign) and isinstance(st.value, ast.Tuple) and len(st.targets) == 1:
                continue
            else:
                call, tname = None, None
            if call is None:
                continue
            cname = _py_call_name(call, imports) or ''
            # Handle `fd, path = tempfile.mkstemp()`
            raw_targets = []
            if isinstance(st, ast.Assign) and len(st.targets) == 1:
                t0 = st.targets[0]
                if isinstance(t0, ast.Tuple):
                    raw_targets = [e.id for e in t0.elts if isinstance(e, ast.Name)]
                elif isinstance(t0, ast.Name):
                    raw_targets = [t0.id]

            # 1. Temp files (CHECKED EVEN IN CLIs!)
            if cname in ('tempfile.mkstemp', 'mkstemp', 'tempfile.mkdtemp', 'mkdtemp') or _py_is_temp_delete_false(call, imports):
                check_names = raw_targets if raw_targets else ([tname] if tname else [])
                # For mkstemp(), the path is the second unpacked var when unpacked as fd, path.
                path_var = raw_targets[1] if cname.endswith('mkstemp') and len(raw_targets) >= 2 else (check_names[0] if check_names else '')
                if not path_var:
                    continue
                if _py_returned_or_stored(stmts, path_var, has_td):
                    continue
                methods = ('unlink', 'remove', 'rmtree', 'replace', 'move')
                if _covered_by_finally(path_var, methods, st, scope_stmts):
                    continue
                cline = _py_cleanup_line(scope_stmts, path_var, methods, st.lineno, imports)
                if cline:
                    early = _py_early_exit_before(scope_stmts, path_var, cline, st.lineno)
                    if early:
                        emit('unreaped-child-temp', 'Subprocess/temp', 'Error path leaks', 2,
                             sf.path, owner, path_var, _site(sf.path, owner, st.lineno, getattr(st, 'end_lineno', st.lineno)),
                             _site(sf.path, owner, early, early), _line_of(sf.lines, st.lineno), 'temp')
                else:
                    emit('unreaped-child-temp', 'Subprocess/temp', 'Never released', 1,
                         sf.path, owner, path_var, _site(sf.path, owner, st.lineno, getattr(st, 'end_lineno', st.lineno)),
                         None, _line_of(sf.lines, st.lineno), 'temp')
                continue

            # Everything below is suppressed in one-shot CLIs unless ignore_residency.
            if not (is_long or ignore_residency):
                continue

            # 2. Subprocess Popen
            if cname in ('subprocess.Popen', 'Popen') and tname:
                if _py_returned_or_stored(stmts, tname, has_td) or _py_thread_wait(stmts, tname):
                    continue
                methods = ('wait', 'communicate', 'kill', 'terminate')
                if _covered_by_finally(tname, methods, st, scope_stmts):
                    continue
                cline = _py_cleanup_line(scope_stmts, tname, methods, st.lineno, imports)
                if cline:
                    early = _py_early_exit_before(scope_stmts, tname, cline, st.lineno)
                    if early:
                        emit('unreaped-child-temp', 'Subprocess/temp', 'Error path leaks', 2,
                             sf.path, owner, tname, _site(sf.path, owner, st.lineno, getattr(st, 'end_lineno', st.lineno)),
                             _site(sf.path, owner, early, early), _line_of(sf.lines, st.lineno), 'subprocess')
                else:
                    emit('unreaped-child-temp', 'Subprocess/temp', 'Never released', 1,
                         sf.path, owner, tname, _site(sf.path, owner, st.lineno, getattr(st, 'end_lineno', st.lineno)),
                         None, _line_of(sf.lines, st.lineno), 'subprocess')
                continue

            # 3. Unreleased handles (os.open, socket, lock.acquire, open, sqlite3.connect)
            is_lock_acq = cname.endswith('.acquire')
            if cname in PY_HANDLE_CALLS or is_lock_acq:
                if tname and tname.startswith('self.') and has_td:
                    continue
                hname = cname[:-8] if is_lock_acq else (tname or cname)
                if tname and _py_returned_or_stored(stmts, tname, has_td):
                    continue
                methods = ('release',) if is_lock_acq else ('close',)
                if _covered_by_finally(hname, methods, st, scope_stmts):
                    continue
                cline = _py_cleanup_line(scope_stmts, hname, methods, st.lineno, imports)
                if cline:
                    early = _py_early_exit_before(scope_stmts, hname, cline, st.lineno)
                    if early:
                        emit('unreleased-handle', 'Handle/lock', 'Error path leaks', 2,
                             sf.path, owner, hname, _site(sf.path, owner, st.lineno, getattr(st, 'end_lineno', st.lineno)),
                             _site(sf.path, owner, early, early), _line_of(sf.lines, st.lineno), 'handle')
                elif tname or is_lock_acq:
                    emit('unreleased-handle', 'Handle/lock', 'Never released', 1,
                         sf.path, owner, hname, _site(sf.path, owner, st.lineno, getattr(st, 'end_lineno', st.lineno)),
                         None, _line_of(sf.lines, st.lineno), 'handle')
                continue

            # 4. Listeners / subscriptions in repeatable Python scopes
            if cname.endswith(('.subscribe', '.add_listener', '.on')) and not is_init:
                recv = cname.rsplit('.', 1)[0]
                if recv in local_dom:
                    continue
                if (recv in LONG_LIVED_TARGETS or (cls_name and not has_td)) and (
                    not _covered_by_finally(recv, ('unsubscribe', 'remove_listener', 'off'), st, scope_stmts)
                    and not _py_cleanup_line(scope_stmts, recv, ('unsubscribe', 'remove_listener', 'off'), st.lineno, imports)
                ):
                    emit('undisposed-listener', 'Listener/timer', 'Never released', 1,
                         sf.path, owner, cname, _site(sf.path, owner, st.lineno, getattr(st, 'end_lineno', st.lineno)),
                         None, _line_of(sf.lines, st.lineno), 'listener')

    # Walk module and functions/methods
    scan_body('<module>', tree.body)
    for node in tree.body:
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
            scan_body(node.name, node.body)
        elif isinstance(node, ast.ClassDef):
            for m in node.body:
                if isinstance(m, (ast.FunctionDef, ast.AsyncFunctionDef)):
                    scan_body(f'{node.name}.{m.name}', m.body, cls_name=node.name, is_init=(m.name == '__init__'))


def _scan_js(sf, lines, is_long, ignore_residency, project, emit, masked_lines=None):
    scopes = _brace_scopes(lines, sf.lang, masked_lines)
    class_has_td = {}
    for owner, _, _, is_m in scopes:
        if is_m:
            cls, meth = owner.split('.', 1)
            class_has_td[cls] = class_has_td.get(cls, False) or bool(TEARDOWN_METHOD_RE.search(meth))
    nested = [(a, b) for _, a, b, _ in scopes]
    for sc_owner, sline, eline, is_m in scopes + [('<module>', 1, len(lines), False)]:
        if sc_owner == '<module>':
            body_items = [(idx, lines[idx - 1]) for idx in range(1, len(lines) + 1)
                          if not any(a <= idx <= b for a, b in nested)]
        else:
            body_items = [(idx, lines[idx - 1]) for idx in range(sline, eline + 1)]
        if not body_items:
            continue
        body = '\n'.join(ln for _, ln in body_items)
        if INIT_LATCH_RE.search(body):
            continue
        cls_name = sc_owner.split('.', 1)[0] if is_m else None
        has_td = bool(cls_name and class_has_td.get(cls_name))
        local_dom = {m.group(1) for m in LOCAL_DOM_RE.finditer(body)}
        if not (is_long or ignore_residency):
            # Still check mkdtemp/mkdtempSync in CLIs!
            for idx, ln in body_items:
                m = re.search(r'\b(?:const|let|var)\s+([A-Za-z_$][\w$]*)\s*=\s*(?:await\s+)?(?:fs\.)?(?:promises\.)?mkdtemp(?:Sync)?\s*\(', ln)
                if m:
                    var = m.group(1)
                    if not re.search(rf'\b(?:rm|rmSync|rmdir|rmdirSync)\s*\(\s*{re.escape(var)}\b', body):
                        emit('unreaped-child-temp', 'Subprocess/temp', 'Never released', 1,
                             sf.path, sc_owner, var, _site(sf.path, sc_owner, idx, idx), None, ln.strip(), 'temp')
            continue

        # Also check mkdtemp in long-lived code.
        for idx, ln in body_items:
            if m := re.search(r'\b(?:const|let|var)\s+([A-Za-z_$][\w$]*)\s*=\s*(?:await\s+)?(?:fs\.)?(?:promises\.)?mkdtemp(?:Sync)?\s*\(', ln):
                var = m.group(1)
                if not re.search(rf'\b(?:rm|rmSync|rmdir|rmdirSync)\s*\(\s*{re.escape(var)}\b', body):
                    emit('unreaped-child-temp', 'Subprocess/temp', 'Never released', 1,
                         sf.path, sc_owner, var, _site(sf.path, sc_owner, idx, idx), None, ln.strip(), 'temp')

            # setInterval without matching clearInterval
            if m := re.search(r'(?:(?:const|let|var)\s+([A-Za-z_$][\w$]*)\s*=\s*)?(?:this\.([A-Za-z_$][\w$]*)\s*=\s*)?\bsetInterval\s*\(', ln):
                var = m.group(1) or (f'this.{m.group(2)}' if m.group(2) else 'setInterval')
                if (m.group(2) and has_td) or (
                    var != 'setInterval' and re.search(rf'\bclearInterval\s*\(\s*{re.escape(var)}\s*\)', body)
                ) or (
                    var == 'setInterval' and re.search(r'\bclearInterval\s*\(', body)
                ):
                    pass
                elif not (var != 'setInterval' and re.search(rf'\breturn\s+{re.escape(var)}\b', body)):
                    emit('undisposed-listener', 'Listener/timer', 'Never released', 1,
                         sf.path, sc_owner, var, _site(sf.path, sc_owner, idx, idx), None, ln.strip(), 'listener')

            # addEventListener on long-lived targets without matching removeEventListener (incl. capture) / {once:true} / signal
            if m := re.search(r'\b([A-Za-z_$][\w$.]*)\.addEventListener\s*\(\s*([\'"`][^\'"`]+[\'"`]|[^,]+)\s*,\s*([^,)]+)(?:,\s*([^)]*))?\)', ln):
                recv, ev, handler, opts = m.group(1), m.group(2).strip(), m.group(3).strip(), (m.group(4) or '').strip()
                if recv in local_dom or re.search(r'\bonce\s*:\s*true\b|\bsignal\s*[:}]|\bsignal\b', opts):
                    continue
                is_ll_target = recv in LONG_LIVED_TARGETS or recv.startswith(('window.', 'document.', 'process.'))
                meth_name = sc_owner.split('.', 1)[-1]
                repeatable = bool(REPEATABLE_SCOPE_RE.match(meth_name)) or bool(re.search(r'\buseEffect\s*\(', body))
                if is_ll_target and (repeatable or sc_owner == '<module>' or (cls_name and not has_td)):
                    add_capture = bool(re.search(r'\bcapture\s*:\s*true\b', opts)) or opts == 'true'
                    rm_hits = re.findall(rf'{re.escape(recv)}\.removeEventListener\s*\(\s*{re.escape(ev)}\s*,\s*{re.escape(handler)}\s*(?:,\s*([^)]*))?\)', body)
                    matched_rm = any(
                        (bool(re.search(r'\bcapture\s*:\s*true\b', r_opts)) or r_opts.strip() == 'true') == add_capture
                        for r_opts in rm_hits
                    )
                    if not matched_rm and not (has_td and re.search(rf'\.removeEventListener\s*\(\s*{re.escape(ev)}\s*,', '\n'.join(lines))):
                        emit('undisposed-listener', 'Listener/timer', 'Never released', 1,
                             sf.path, sc_owner, f'{recv}.addEventListener({ev})', _site(sf.path, sc_owner, idx, idx),
                             None, ln.strip(), 'listener')

            # Observers / WebSocket / EventSource without disconnect/close
            if m := re.search(r'(?:(?:const|let|var)\s+([A-Za-z_$][\w$]*)\s*=\s*)?(?:this\.([A-Za-z_$][\w$]*)\s*=\s*)?\bnew\s+(MutationObserver|ResizeObserver|IntersectionObserver|PerformanceObserver|WebSocket|EventSource)\s*\(', ln):
                var = m.group(1) or (f'this.{m.group(2)}' if m.group(2) else m.group(3))
                if m.group(2) and has_td:
                    continue
                td_re = r'\.disconnect\s*\(' if 'Observer' in m.group(3) else r'\.close\s*\('
                if not re.search(td_re, body) and not re.search(rf'\breturn\s+{re.escape(var)}\b', body):
                    emit('undisposed-listener', 'Observer/socket', 'Never released', 1,
                         sf.path, sc_owner, var, _site(sf.path, sc_owner, idx, idx), None, ln.strip(), 'observer')

            # fs.open / fs.openSync / fs.promises.open without finally close
            if m := re.search(r'\b(?:const|let|var)\s+([A-Za-z_$][\w$]*)\s*=\s*(?:await\s+)?(?:fs\.)?(?:promises\.)?open(?:Sync)?\s*\(', ln):
                var = m.group(1)
                if (not re.search(rf'\bfinally\s*\{{[^}}]*\bclose(?:Sync)?\s*\(\s*{re.escape(var)}\b|\b{re.escape(var)}\.close\s*\(', body)
                        and not re.search(rf'\breturn\s+{re.escape(var)}\b', body)):
                    emit('unreleased-handle', 'Handle/lock', 'Never released', 1,
                         sf.path, sc_owner, var, _site(sf.path, sc_owner, idx, idx), None, ln.strip(), 'handle')

            # child_process.spawn without close/exit/kill
            if m := re.search(r'\b(?:const|let|var)\s+([A-Za-z_$][\w$]*)\s*=\s*(?:child_process\.)?spawn\s*\(', ln):
                var = m.group(1)
                if not re.search(rf'\b{re.escape(var)}\.(?:on|once)\s*\(\s*[\'"](?:close|exit)[\'"]|\b{re.escape(var)}\.kill\s*\(|\breturn\s+{re.escape(var)}\b', body):
                    emit('unreaped-child-temp', 'Subprocess/temp', 'Never released', 1,
                         sf.path, sc_owner, var, _site(sf.path, sc_owner, idx, idx), None, ln.strip(), 'subprocess')


def _scan_shell(sf, lines, is_long, ignore_residency, project, emit, masked_lines=None):
    scopes = _shell_scopes(lines, masked_lines)
    for sc_owner, sline, eline, _ in scopes + [('<module>', 1, len(lines), False)]:
        body_lines = lines[sline - 1:eline]
        body = '\n'.join(body_lines)
        # Skip lines inside nested functions when scanning <module>.
        nested = [(a, b) for _, a, b, _ in scopes] if sc_owner == '<module>' else []

        def in_nested(ln, ranges=nested):
            return any(a <= ln <= b for a, b in ranges)

        # 1. mktemp (ALWAYS checked even in one-shot CLIs!)
        for idx, ln in enumerate(body_lines, sline):
            if in_nested(idx):
                continue
            if m := SH_MKTEMP_RE.match(ln):
                var = m.group(1)
                trap_hits = re.findall(r'\btrap\s+([\'"])([^\'"]*)\1\s+(?:[A-Z0-9]+\s+)*(?:EXIT|RETURN)\b', body)
                if any(re.search(rf'\b(?:rm|mv)\b.*\b{re.escape(var)}\b', cmd) for _, cmd in trap_hits):
                    continue
                # Also allow `trap cleanup EXIT` where cleanup() removes $var.
                fn_traps = re.findall(r'\btrap\s+([A-Za-z_][A-Za-z0-9_]*)\s+(?:[A-Z0-9]+\s+)*(?:EXIT|RETURN)\b', body)
                if any(
                    (fn_re := next((s for s in scopes if s[0] == fname), None))
                    and re.search(rf'\b(?:rm|mv)\b.*\b{re.escape(var)}\b', '\n'.join(lines[fn_re[1] - 1:fn_re[2]]))
                    for fname in fn_traps
                ):
                    continue
                # Find explicit rm/mv line after mktemp
                rm_line = 0
                for j in range(idx + 1, eline + 1):
                    if in_nested(j):
                        continue
                    if re.search(rf'\b(?:rm|mv)\b.*\$\{{?{re.escape(var)}\b', lines[j - 1]):
                        rm_line = j
                        break
                if rm_line:
                    early = 0
                    for j in range(idx + 1, rm_line):
                        if in_nested(j):
                            continue
                        if SH_EARLY_EXIT_RE.search(lines[j - 1]):
                            early = j
                            break
                    if early:
                        emit('unreaped-child-temp', 'Subprocess/temp', 'Error path leaks', 2,
                             sf.path, sc_owner, var, _site(sf.path, sc_owner, idx, idx),
                             _site(sf.path, sc_owner, early, early), ln.strip(), 'temp')
                else:
                    emit('unreaped-child-temp', 'Subprocess/temp', 'Never released', 1,
                         sf.path, sc_owner, var, _site(sf.path, sc_owner, idx, idx), None, ln.strip(), 'temp')

            # 2. Shell exec <fd>>... (only in long-lived code unless ignore_residency)
            if (is_long or ignore_residency) and (m := SH_EXEC_FD_RE.match(ln)):
                fd = m.group(1)
                if int(fd) >= 3 and not re.search(SH_CLOSE_FD_RE.pattern.format(fd=re.escape(fd)), body):
                    emit('unreleased-handle', 'Handle/lock', 'Never released', 1,
                         sf.path, sc_owner, f'fd:{fd}', _site(sf.path, sc_owner, idx, idx), None, ln.strip(), 'handle')


def _scan_go(sf, lines, is_long, ignore_residency, project, emit, masked_lines=None):
    mlines = masked_lines if masked_lines is not None else lines
    scopes = _brace_scopes(lines, 'go', mlines)
    for sc_owner, sline, eline, _ in scopes:
        body_lines = lines[sline - 1:eline]
        masked_body = mlines[sline - 1:eline]
        body = '\n'.join(body_lines)
        for idx, ln in enumerate(body_lines, sline):
            # 1. Temp files: os.CreateTemp / os.MkdirTemp (checked even in CLIs!)
            if m := re.search(r'\b([A-Za-z_][A-Za-z0-9_]*)\s*(?:,\s*[A-Za-z_][A-Za-z0-9_]*)?\s*:?=\s*(?:os|ioutil)\.(CreateTemp|MkdirTemp|TempFile|TempDir)\s*\(', ln):
                var = m.group(1)
                defer_m = re.search(rf'\bdefer\s+os\.Remove(?:All)?\s*\(\s*{re.escape(var)}\b', body)
                if defer_m:
                    dline = sline + body[:defer_m.start()].count('\n')
                    early = _go_early_return(body_lines, idx, dline, sline, masked_body)
                    if early:
                        emit('unreaped-child-temp', 'Subprocess/temp', 'Error path leaks', 2,
                             sf.path, sc_owner, var, _site(sf.path, sc_owner, idx, idx),
                             _site(sf.path, sc_owner, early, early), ln.strip(), 'temp')
                elif not re.search(rf'\breturn\b.*\b{re.escape(var)}\b', body):
                    emit('unreaped-child-temp', 'Subprocess/temp', 'Never released', 1,
                         sf.path, sc_owner, var, _site(sf.path, sc_owner, idx, idx), None, ln.strip(), 'temp')
                continue

            if not (is_long or ignore_residency):
                continue

            # 2. Go handles: http.Get/Do (resp.Body), sql Query (rows), NewTicker, os.Open
            if m := re.search(r'\b([A-Za-z_][A-Za-z0-9_]*)\s*(?:,\s*[A-Za-z_][A-Za-z0-9_]*)?\s*:?=\s*(?:http\.(?:Get|Post|Do)|[A-Za-z_]\w*\.Do)\s*\(', ln):
                var = f'{m.group(1)}.Body'
                _go_check_defer(sf, sc_owner, var, 'Close', idx, ln, body_lines, body, sline, emit, masked_body)
            elif m := re.search(r'\b([A-Za-z_][A-Za-z0-9_]*)\s*(?:,\s*[A-Za-z_][A-Za-z0-9_]*)?\s*:?=\s*[A-Za-z_][\w.]*\.Query(?:Context)?\s*\(', ln):
                _go_check_defer(sf, sc_owner, m.group(1), 'Close', idx, ln, body_lines, body, sline, emit, masked_body)
            elif m := re.search(r'\b([A-Za-z_][A-Za-z0-9_]*)\s*:?=\s*time\.NewTicker\s*\(', ln):
                _go_check_defer(sf, sc_owner, m.group(1), 'Stop', idx, ln, body_lines, body, sline, emit, masked_body)
            elif m := re.search(r'\b([A-Za-z_][A-Za-z0-9_]*)\s*(?:,\s*[A-Za-z_][A-Za-z0-9_]*)?\s*:?=\s*(?:os\.(?:Open|OpenFile|Create)|net\.Dial)\s*\(', ln):
                _go_check_defer(sf, sc_owner, m.group(1), 'Close', idx, ln, body_lines, body, sline, emit, masked_body)

            # 3. Go subprocess cmd.Start() without Wait()
            elif m := re.search(r'\b([A-Za-z_][A-Za-z0-9_]*)\.Start\s*\(', ln):
                var = m.group(1)
                if not re.search(rf'\b{re.escape(var)}\.(?:Wait|Process\.Kill)\s*\(', body):
                    emit('unreaped-child-temp', 'Subprocess/temp', 'Never released', 1,
                         sf.path, sc_owner, var, _site(sf.path, sc_owner, idx, idx), None, ln.strip(), 'subprocess')


def _go_early_return(body_lines, acq_line, defer_line, sline, masked_body=None):
    # Skip the immediate `if err != nil { ... }` block right after acquire; flag any later return before defer.
    mlines = masked_body if masked_body is not None else body_lines
    saw_acquire_check = False
    skip_until = -1
    for ln_no in range(acq_line + 1, defer_line):
        if ln_no <= skip_until:
            continue
        idx = ln_no - sline
        txt = body_lines[idx].strip()
        mtxt = mlines[idx].strip()
        if not saw_acquire_check and re.match(r'^if\s+err\s*!=\s*nil\b', txt):
            saw_acquire_check = True
            if '{' in mtxt:
                end_idx = _find_brace_end(mlines, idx)
                if end_idx is not None:
                    skip_until = sline + end_idx
            continue
        if re.search(r'\breturn\b', txt):
            return ln_no
    return 0


def _go_check_defer(sf, sc_owner, var, method, idx, ln, body_lines, body, sline, emit, masked_body=None):
    if re.search(rf'\breturn\b.*\b{re.escape(var.split(".")[0])}\b', body):
        return
    dm = re.search(rf'\bdefer\s+{re.escape(var)}\.{method}\s*\(', body)
    if dm:
        dline = sline + body[:dm.start()].count('\n')
        early = _go_early_return(body_lines, idx, dline, sline, masked_body)
        if early:
            emit('unreleased-handle', 'Handle/lock', 'Error path leaks', 2,
                 sf.path, sc_owner, var, _site(sf.path, sc_owner, idx, idx),
                 _site(sf.path, sc_owner, early, early), ln.strip(), 'handle')
    elif not re.search(rf'\b{re.escape(var)}\.{method}\s*\(', body):
        emit('unreleased-handle', 'Handle/lock', 'Never released', 1,
             sf.path, sc_owner, var, _site(sf.path, sc_owner, idx, idx), None, ln.strip(), 'handle')


def _scan_rust(sf, lines, is_long, ignore_residency, project, emit, masked_lines=None):
    scopes = _brace_scopes(lines, 'rust', masked_lines)
    for sc_owner, sline, eline, _ in scopes:
        body_lines = lines[sline - 1:eline]
        body = '\n'.join(body_lines)
        for idx, ln in enumerate(body_lines, sline):
            # 1. Temp files via env::temp_dir() without remove_file (suppress tempfile::NamedTempFile/TempDir Drop)
            if m := re.search(r'\blet\s+(?:mut\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=.*env::temp_dir\s*\(', ln):
                var = m.group(1)
                if (not re.search(rf'\bremove_(?:file|dir_all)\s*\(\s*&?{re.escape(var)}\b', body)
                        and not re.search(r'NamedTempFile|TempDir', body)):
                    emit('unreaped-child-temp', 'Subprocess/temp', 'Never released', 1,
                         sf.path, sc_owner, var, _site(sf.path, sc_owner, idx, idx), None, ln.strip(), 'temp')

            if not (is_long or ignore_residency):
                continue

            # 2. Subprocess Command::spawn() without wait()/wait_with_output()/kill()
            if m := re.search(r'\blet\s+(?:mut\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=.*\.spawn\s*\(', ln):
                var = m.group(1)
                if not re.search(rf'\b{re.escape(var)}\.(?:wait|wait_with_output|kill|try_wait)\s*\(|\bOk\(\s*{re.escape(var)}\s*\)|\breturn\s+{re.escape(var)}\b', body):
                    emit('unreaped-child-temp', 'Subprocess/temp', 'Never released', 1,
                         sf.path, sc_owner, var, _site(sf.path, sc_owner, idx, idx), None, ln.strip(), 'subprocess')

            # 3. Manual non-Drop leaks only (Box::into_raw, mem::forget, libc::open/socket)
            # Rust Drop types (File, MutexGuard, TcpStream, etc.) are intentionally suppressed.
            if m := re.search(r'\b(?:Box::into_raw|mem::forget|std::mem::forget)\s*\(\s*([A-Za-z_][A-Za-z0-9_]*)', ln):
                var = m.group(1)
                if not re.search(r'\bBox::from_raw\s*\(', body):
                    emit('unreleased-handle', 'Handle/lock', 'Never released', 1,
                         sf.path, sc_owner, var, _site(sf.path, sc_owner, idx, idx), None, ln.strip(), 'handle')
            elif m := re.search(r'\blet\s+(?:mut\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=\s*libc::(open|socket)\s*\(', ln):
                var = m.group(1)
                if not re.search(rf'\blibc::close\s*\(\s*{re.escape(var)}\b', body):
                    emit('unreleased-handle', 'Handle/lock', 'Never released', 1,
                         sf.path, sc_owner, var, _site(sf.path, sc_owner, idx, idx), None, ln.strip(), 'handle')


def scan(files, project, area=None, exclude_ids=None, fingerprints=None, unbounded=False, ignore_residency=False):
    """Run all 4 leak detectors across the full repo, then filter by area and apply quotas."""
    supported = [sf for sf in files if sf.production and sf.lang in SUPPORTED_LANGS]
    prepared, parse_errors = prepare_files(supported)
    trees = {pf.sf.path: pf.py_tree for pf in prepared if pf.py_tree is not None}
    cleaned = {pf.sf.path: pf.cleaned_text for pf in prepared}
    masked = {pf.sf.path: pf.masked_text for pf in prepared}
    valid = [pf.sf for pf in prepared]
    edges, aliases, mod_aliases = build_import_graph(valid, trees)
    long_lived = build_residency(valid, cleaned, edges)

    raw_items = []
    ordinals = Counter()

    def emit(det, kind, condition, priority, path, owner, target, acquire, lifecycle, evidence, subkind):
        key = (det, path, owner, target)
        n = ordinals[key]
        ordinals[key] += 1
        score = (4 - priority) * 10 + (3 - DET_PRIORITY[det])
        raw_items.append(_make_candidate(
            project, det, kind, condition, priority, score, path, owner, target, n,
            acquire, lifecycle, evidence, subkind,
        ))

    for sf in valid:
        is_long = sf.path in long_lived
        mlines = masked[sf.path].split('\n')
        if sf.lang == 'python':
            _scan_python(sf, trees[sf.path], is_long, ignore_residency, project, emit)
        elif sf.lang in ('javascript', 'typescript'):
            _scan_js(sf, cleaned[sf.path].split('\n'), is_long, ignore_residency, project, emit, mlines)
        elif sf.lang == 'shell':
            # Keep quoted strings (e.g. rm -f "$tmp") while stripping full-line comments.
            _scan_shell(sf, [re.sub(r'^\s*#.*', '', ln) for ln in sf.lines], is_long, ignore_residency, project, emit, mlines)
        elif sf.lang == 'go':
            _scan_go(sf, cleaned[sf.path].split('\n'), is_long, ignore_residency, project, emit, mlines)
        elif sf.lang == 'rust':
            _scan_rust(sf, cleaned[sf.path].split('\n'), is_long, ignore_residency, project, emit, mlines)

    collect_growth_candidates(
        valid, trees, cleaned, aliases, mod_aliases, long_lived, ignore_residency,
        emit, _site, _line_of, _brace_scopes, _shell_scopes, _scope_for_line, masked,
    )

    if area:
        raw_items = [c for c in raw_items if _is_in_area(c['path'], area)]

    raw_items.sort(key=lambda c: (c['priority'], DET_PRIORITY[c['detector']], c['path'], c['line'], c['id']))
    total_before_quota = len(raw_items)
    if unbounded:
        selected = raw_items
        quota_dropped = 0
    else:
        selected, per_file, per_det, quota_dropped = [], Counter(), Counter(), 0
        for item in raw_items:
            if per_file[item['path']] >= PER_FILE or per_det[item['detector']] >= PER_DETECTOR:
                quota_dropped += 1
                continue
            per_file[item['path']] += 1
            per_det[item['detector']] += 1
            selected.append(item)

    actionable, handled = auditcommon.filter_handled(selected, exclude_ids or frozenset(), fingerprints)
    return {
        'candidates': actionable,
        'coverage': {
            'scannedFiles': len(valid),
            'parseErrors': parse_errors,
            'candidateGroupsTotal': total_before_quota,
            'handledGroups': handled,
            'quotaDropped': quota_dropped,
            'longLivedFiles': len(long_lived),
        },
        'parseErrors': parse_errors,
    }


def verify_witness(files, project, pair_id, witness, acquire_path='', acquire_symbol=None, lifecycle_path=''):
    """Replay a stored witness without quotas or residency cutoffs."""
    det = witness.get('detector', '')
    path = acquire_path or witness.get('path', '')
    owner = acquire_symbol if acquire_symbol is not None else witness.get('owner', '')
    target = witness.get('target', '')
    if not path or not det:
        return 'Could not verify', 'witness missing detector or path'
    check_paths = [path] + ([lifecycle_path] if lifecycle_path and lifecycle_path != path else [])
    for cpath in check_paths:
        sf = next((f for f in files if f.path == cpath), None)
        if sf is None:
            return 'Could not verify', f'{cpath} is missing or moved'
        if sf.lang == 'python':
            try:
                ast.parse(sf.text, filename=sf.path)
            except (SyntaxError, ValueError):
                return 'Could not verify', f'{cpath} has a syntax error'
    report = scan(files, project, area=None, unbounded=True, ignore_residency=True)
    for item in report['candidates']:
        if item['id'] == pair_id:
            return 'Still present', f'{det} for {target} in {path} is still present'
        w = item.get('witness', {})
        if (w.get('detector'), w.get('path'), w.get('owner'), w.get('target')) == (det, path, owner, target) and (
            witness.get('n') is None or w.get('n') == witness.get('n')
        ):
            return 'Still present', f'{det} for {target} in {path} is still present'
    return 'Verified', f'{det} for {target} in {path} is no longer present'

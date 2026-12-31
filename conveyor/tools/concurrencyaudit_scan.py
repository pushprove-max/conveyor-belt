# SPDX-License-Identifier: Apache-2.0
"""Whole-repo multi-language Concurrency, Atomicity & Missing Timeouts scanner (Python 3 stdlib only).

Implements four high-precision v1 detectors across Python, JS/TS, Shell, Go, and Rust:
  1. missing-timeout (P1 Hangs forever / P3 Stalls work): unbounded network or remote-CLI calls in
     server, daemon, worker, or held-lock contexts; checks up to 2 caller hops for outer bounds.
  2. unsafe-write (P1 Corrupts state): in-place truncating overwrites (torn-write -> ATOMIC-WRITE)
     or unlocked same-function read-modify-write (lost-update -> ADD-LOCK) on persistent shared files
     joined to a second reader or writer (or concurrent RMW context).
  3. blocking-lock (P1 Hangs forever / P3 Stalls work): blocking network/subprocess/sleep inside
     async event loops (including Rust std::sync::MutexGuard across .await) or shared mutex/flock
     critical sections acquired by another function (1 same-file helper hop).
  4. stale-async (P2 Stale response, corpus-gated): repeatable UI/worker async operations mutating
     outer/DOM/shared state keyed by a changeable selection without AbortController, generation
     counter, or identity check. Enabled in production scans only when precision >= 50% on the
     labelled corpus.
"""
import ast
import os
import re
import sys
from collections import Counter, defaultdict

HERE = os.path.dirname(os.path.abspath(__file__))
ENGINE = os.path.dirname(HERE)
if HERE not in sys.path:
    sys.path.insert(0, HERE)
if ENGINE not in sys.path:
    sys.path.insert(0, ENGINE)
import auditcommon
from concurrencyaudit_corpus import STALE_ASYNC_CORPUS
from deadcodeaudit_scan import _is_in_area
from leakaudit_graph import (
    CLI_MARKER_RE,
    DOM_ROOT_RE,
    SERVER_ROOT_RE,
    build_import_graph,
    build_residency,
)
from leakaudit_scan import (
    _brace_scopes,
    _line_of,
    _shell_scopes,
    _site,
    target_pair_id,
)
from ssotaudit_scan import (
    _py_call_name,
    _py_imports,
    evidence_digest,
    prepare_files,
)

PER_FILE = 4
PER_DETECTOR = 16
MAX_CALLER_HOPS = 2
STALE_ASYNC_MIN_PRECISION = 0.50
SUPPORTED_LANGS = frozenset({'python', 'javascript', 'typescript', 'shell', 'go', 'rust'})
DET_PRIORITY = {
    'missing-timeout': 0,
    'unsafe-write': 1,
    'blocking-lock': 2,
    'stale-async': 3,
}
LEGAL_FIXES = {
    'missing-timeout': frozenset({'ADD-TIMEOUT'}),
    'unsafe-write': frozenset({'ATOMIC-WRITE', 'ADD-LOCK'}),
    'blocking-lock': frozenset({'MOVE-OUT-OF-LOCK', 'OFFLOAD-BLOCKING', 'ADD-TIMEOUT'}),
    'stale-async': frozenset({'GUARD-STALE-ASYNC'}),
}
REMOTE_CLIS = frozenset({
    'gh', 'ssh', 'scp', 'rsync', 'curl', 'wget', 'security',
    'aws', 'gcloud', 'az', 'kubectl', 'docker',
})
UNATTENDED_NAME_RE = re.compile(
    r'(?:^|_)(?:serve|server|daemon|worker|cron|job|handler|handle|route|endpoint|webhook|'
    r'poll|loop|watch|sync|fetch_loop|do_GET|do_POST|do_PUT|do_DELETE|on_request|on_message|'
    r'background|dispatch|process_task|run_worker|run_server|run_daemon|start_worker)(?:$|_)|'
    r'(?:^|[a-z])(?:Serve|Server|Daemon|Worker|Cron|Job|Handler|Handle|Route|Endpoint|Webhook|'
    r'OnRequest|OnMessage|Background|Dispatch)(?:$|[A-Z0-9_])|'
    r'^(?:serve|handle|dispatch|process|runWorker|runServer|runDaemon|startWorker)[A-Z]'
)
UNATTENDED_BODY_RE = re.compile(
    r'\b(?:threading\.Thread|asyncio\.create_task|setInterval|http\.Handle(?:Func)?|'
    r'tokio::spawn|std::thread::spawn|addEventListener)\b|'
    r'\bgo\s+func\s*\(|@(?:app\.route|router\.)|\bapp\.(?:get|post|put|delete|patch)\s*\('
)
LOCK_ACQUIRE_RE = re.compile(
    r'\b(?:flock|fcntl\.flock|proper-lockfile|lockfile)\b|'
    r'\b([A-Za-z_][A-Za-z0-9_]*)\.(?:acquire|Lock|RLock|lock|write|read)\s*\('
)
PY_NET_CALLS = frozenset({
    'requests.get', 'requests.post', 'requests.put', 'requests.delete',
    'requests.patch', 'requests.head', 'requests.options', 'requests.request',
    'urllib.request.urlopen', 'urlopen',
    'http.client.HTTPConnection', 'http.client.HTTPSConnection',
    'HTTPConnection', 'HTTPSConnection',
})
PY_SUBPROC_CALLS = frozenset({
    'subprocess.run', 'subprocess.call', 'subprocess.check_call',
    'subprocess.check_output', 'subprocess.Popen',
})
PY_OFFLOAD_RE = re.compile(r'\b(?:asyncio\.to_thread|run_in_executor|to_thread)\b')
SCOPED_TIMEOUT_RE = re.compile(
    r'\b(?:signal\.alarm|context\.WithTimeout|context\.WithDeadline|AbortSignal\.timeout)\b'
)
OUTER_TIMEOUT_RE = re.compile(
    r'\b(?:timeout\s+\d+|signal\.alarm|asyncio\.wait_for|asyncio\.timeout|'
    r'context\.WithTimeout|context\.WithDeadline|AbortSignal\.timeout|'
    r'tokio::time::timeout|Promise\.race)\b|'
    r'\b(?:ConnectTimeout=|timeout\s*[=:])|'
    r'(?<!\w)--(?:max-time|connect-timeout)\b|\.timeout\s*\('
)
TEMP_HINT_RE = re.compile(
    r'(?:^|[_/.-])(?:tmp|temp|tempfile|mktemp|mkstemp|createtemp|namedtemporaryfile|part|staging)(?:$|[_/.-])|'
    r'\.(?:tmp|part|new|swp)\b|^/tmp/',
    re.IGNORECASE,
)
LOG_HINT_RE = re.compile(r'(?:\.log$|log_?file|audit\.log|event\.log|access\.log)', re.IGNORECASE)
STALE_SCOPE_RE = re.compile(
    r'^(?:useEffect|useLayoutEffect|onChange|onSelect|onInput|onClick|handle\w*|load\w*|'
    r'fetch\w*|render\w*|select\w*|update\w*|refresh\w*|search\w*|sync\w*|on_\w+|load_\w+|'
    r'handle_\w+|refresh_\w+|search_\w+|select_\w+|update_\w+|fetch_\w+|sync_\w+)$',
    re.IGNORECASE,
)
STALE_GUARD_RE = re.compile(
    r'\b(?:AbortController|controller\.abort|signal|reqId|requestId|gen|generation|'
    r'seq|seqId|latestId|latestReq|currentReq|currentId|cancelled|canceled|aborted|'
    r'isCurrent|isStale|isMounted|req_id|request_id|cancel_token)\b|'
    r'\bctx\.(?:Err|Done)\s*\(|===|!=='
)
JS_STATE_WRITE_RE = re.compile(
    r'(?:\.(?:innerHTML|textContent|innerText|value)\s*=|\bset[A-Z]\w*\s*\(|'
    r'\b(?:state|cache|store|data|results|view|panel|el|node)\s*(?:\.[A-Za-z_$]\w*|\[[^\]]+\])\s*=|'
    r'\bthis\.[A-Za-z_$]\w*\s*=)'
)
CALL_RE = re.compile(r'\b([A-Za-z_$][A-Za-z0-9_$]*)\s*\(')
SH_CALL_RE = re.compile(r'(?:^\s*|[;&|]\s*|\$\(\s*|(?:timeout\s+\S+\s+))([A-Za-z_][A-Za-z0-9_]*)\b')
SH_REMOTE_RE = re.compile(r'(?:^\s*|[;&|]\s*|\$\(\s*)(?:timeout\s+\S+\s+)?(curl|ssh|scp|rsync|gh|wget)\b([^\n;&|]*)')
SH_RENAME_RE = re.compile(r'\bmv\s+(?:-[A-Za-z]+\s+)*\S+\s+(?:"([^"]+)"|\'([^\']+)\'|([^\s;&|]+))')
JS_RENAME_RE = re.compile(r'\b(?:fs\.(?:promises\.)?)?(?:renameSync|rename)\(\s*[^,]+,\s*([^,\)]+)')
GO_RENAME_RE = re.compile(r'\bos\.Rename\(\s*[^,]+,\s*([^,\)]+)\s*\)')
RUST_RENAME_RE = re.compile(r'\b(?:std::)?fs::rename\(\s*[^,]+,\s*([^,\)]+)\s*\)')
SH_WRITE_RE = re.compile(r'(?<![>0-9&])>\|?\s*(?:"([^"]+)"|\'([^\']+)\'|([^\s;&|<>]+))')
SH_READ_RE = re.compile(r'\b(?:cat|jq|grep|awk|sed|read)\b[^;&|\n]*?(?:"([^"]+)"|\'([^\']+)\'|\$(\{?[A-Za-z_][A-Za-z0-9_]*\}?))')
SH_FLOCK_RE = re.compile(r'\bflock\b[^;&|\n]*?(?:"([^"]+)"|\'([^\']+)\'|([^\s;&|]+))')
GO_HTTP_CALL_RE = re.compile(r'\b(http\.(?:Get|Post|PostForm|Head))\s*\(')
GO_EXEC_RE = re.compile(r'\bexec\.Command\(\s*"([^"]+)"')
GO_WRITE_RE = re.compile(r'\b(?:os|ioutil)\.WriteFile\(\s*([^,\)]+)')
GO_READ_RE = re.compile(r'\b(?:os|ioutil)\.ReadFile\(\s*([^,\)]+)\s*\)')
GO_LOCK_RE = re.compile(r'\b([A-Za-z_][A-Za-z0-9_.]*)\.Lock\(\)')
RUST_REQWEST_RE = re.compile(r'\b(reqwest::get|Client::new\s*\(\s*\)|client\.(?:get|post|put|delete|patch|send)\s*\()')
RUST_CMD_RE = re.compile(r'\bCommand::new\(\s*"([^"]+)"')
RUST_WRITE_RE = re.compile(r'\b(?:std::)?fs::write\(\s*([^,\)]+)|\bFile::create\(\s*([^,\)]+)\s*\)')
RUST_READ_RE = re.compile(r'\b(?:std::)?fs::read(?:_to_string)?\(\s*([^,\)]+)\s*\)')
RUST_LOCK_RE = re.compile(r'\blet\s+(?:mut\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=\s*([A-Za-z_][A-Za-z0-9_.]*)\.lock\(\)')
JS_FETCH_RE = re.compile(r'\b(fetch|axios(?:\.(?:get|post|put|delete|patch|head|request))?)\s*\(')
JS_WRITE_RE = re.compile(r'\b(?:fs\.(?:promises\.)?)?(writeFileSync|writeFile)\(\s*([^,\)]+)')
JS_READ_RE = re.compile(r'\b(?:fs\.(?:promises\.)?)?(readFileSync|readFile)\(\s*([^,\)]+)')
JS_EXEC_RE = re.compile(r'\b(?:child_process\.)?(execSync|spawnSync|exec|execFile)\(\s*([^,\)]+)')
JS_SLEEP_RE = re.compile(r'\bAtomics\.wait\s*\(')
BLOCKING_SLEEP_RE = re.compile(r'\b(?:time\.sleep|time\.Sleep|std::thread::sleep|thread::sleep|sleep\s+\d+)\b')
__all__ = [
    'LEGAL_FIXES',
    'PER_DETECTOR',
    'PER_FILE',
    'STALE_ASYNC_CORPUS',
    'STALE_ASYNC_MIN_PRECISION',
    'measure_stale_async_precision',
    'scan',
    'target_pair_id',
]


def _make_candidate(project, det, kind, condition, priority, score, path, owner, target, n,
                    site, contender, evidence, subkind, callers=()):
    pid = target_pair_id(project, det, path, owner, target, n)
    witness = {
        'detector': det, 'path': path, 'owner': owner, 'target': target, 'n': n,
        'siteLine': site['line'], 'kind': kind, 'condition': condition, 'subkind': subkind,
        'contenderPath': contender['path'] if contender else None,
        'contenderSymbol': contender['symbol'] if contender else None,
        'callers': list(callers),
    }
    fp = evidence_digest([det, path, owner, target, n, site, contender, evidence, witness])
    locs = [site] + ([contender] if contender else [])
    return {
        'id': pid, 'pairIds': [pid], 'detector': det, 'kind': kind, 'condition': condition,
        'priority': priority, 'score': score, 'key': f'{owner}:{target}',
        'path': path, 'line': site['line'], 'endLine': site['endLine'], 'symbol': owner,
        'site': site, 'contender': contender, 'locations': locs,
        'evidence': evidence, 'evidenceFingerprint': fp, 'witness': witness,
    }


def _norm_target(raw):
    s = (raw or '').strip()
    s = re.sub(r'^(?:Path|pathlib\.Path|os\.path\.join|filepath\.Join)\s*\((.*)\)$', r'\1', s)
    s = s.strip().strip('"\'').strip()
    s = s.strip('$').strip('{}')
    s = re.sub(r'^self\.', '', s)
    return s.split(',')[0].strip().strip('"\'').strip()


def _is_temp_target(raw):
    return bool(not raw or TEMP_HINT_RE.search(raw))


def _is_log_target(raw):
    return bool(raw and LOG_HINT_RE.search(raw))


def _py_const_str(node):
    if isinstance(node, ast.Constant) and isinstance(node.value, str):
        return node.value
    if isinstance(node, ast.Name):
        return node.id
    if isinstance(node, ast.Attribute) and isinstance(node.value, ast.Name):
        return f'{node.value.id}.{node.attr}'
    if isinstance(node, ast.Call):
        fn = _py_call_name(node, {})
        if fn in ('str', 'Path', 'pathlib.Path') and node.args:
            return _py_const_str(node.args[0])
    return ''


def _py_has_kw(call, name):
    return any(kw.arg == name and not (isinstance(kw.value, ast.Constant) and kw.value.value is None)
               for kw in call.keywords)


def _py_remote_cli(call):
    if not call.args:
        return None
    arg0 = call.args[0]
    cmd = None
    if isinstance(arg0, (ast.List, ast.Tuple)) and arg0.elts:
        cmd = _py_const_str(arg0.elts[0])
    elif isinstance(arg0, ast.Constant) and isinstance(arg0.value, str):
        cmd = arg0.value.strip().split()[0] if arg0.value.strip() else None
    if not cmd:
        return None
    base = os.path.basename(cmd)
    return base if base in REMOTE_CLIS else None


def _py_scopes(sf, tree):
    """Collect (owner, start_line, end_line, is_async, node) for Python defs and module."""
    scopes = []
    class_stack = []

    def walk_body(stmts):
        for stmt in stmts:
            if isinstance(stmt, ast.ClassDef):
                class_stack.append(stmt.name)
                walk_body(stmt.body)
                class_stack.pop()
            elif isinstance(stmt, (ast.FunctionDef, ast.AsyncFunctionDef)):
                owner = f'{class_stack[-1]}.{stmt.name}' if class_stack else stmt.name
                end = getattr(stmt, 'end_lineno', stmt.lineno)
                scopes.append((owner, stmt.lineno, max(stmt.lineno, end),
                               isinstance(stmt, ast.AsyncFunctionDef), stmt))
                walk_body(stmt.body)

    walk_body(tree.body)
    return scopes


def _py_own_nodes(node):
    """Yield AST nodes in a function body without descending into nested defs or classes."""
    stack = list(reversed(node.body))
    while stack:
        cur = stack.pop()
        yield cur
        if not isinstance(cur, (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef)):
            stack.extend(reversed(list(ast.iter_child_nodes(cur))))


def _nonpy_scopes(sf, lines, mlines):
    if sf.lang == 'shell':
        return [(o, s, e, False) for o, s, e, _ in _shell_scopes(lines, mlines)]
    return [(o, s, e, False) for o, s, e, _ in _brace_scopes(lines, sf.lang, mlines)]


def _build_call_graphs(valid, trees, cleaned, masked):
    """Build same-file scope map and reverse callers (for 2-hop checks)."""
    scopes_by_file = {}
    scope_text = {}
    scope_meta = {}  # (path, owner) -> (start, end, is_async, is_unattended, has_timeout)
    callers = defaultdict(set)  # (path, callee) -> set((path, caller_owner, call_line))
    for sf in valid:
        lines = sf.lines if sf.lang == 'shell' else cleaned[sf.path].split('\n')
        mlines = masked[sf.path].split('\n')
        if sf.lang == 'python' and sf.path in trees:
            py_sc = _py_scopes(sf, trees[sf.path])
            scopes_by_file[sf.path] = [(o, s, e, a) for o, s, e, a, _ in py_sc]
            for o, s, e, a, node in py_sc:
                short = o.split('.')[-1]
                txt = '\n'.join(lines[s - 1:e])
                scope_text[(sf.path, o)] = txt
                unatt = bool(UNATTENDED_NAME_RE.search(short) or SERVER_ROOT_RE.search(txt)
                             or UNATTENDED_BODY_RE.search(txt) or DOM_ROOT_RE.search(txt))
                has_to = bool(OUTER_TIMEOUT_RE.search(txt))
                scope_meta[(sf.path, o)] = (s, e, a, unatt, has_to)
                for sub in _py_own_nodes(node):
                    if isinstance(sub, ast.Call):
                        cname = None
                        if isinstance(sub.func, ast.Name):
                            cname = sub.func.id
                        elif isinstance(sub.func, ast.Attribute):
                            cname = sub.func.attr
                        if cname and cname != short:
                            callers[(sf.path, cname)].add((sf.path, o, getattr(sub, 'lineno', s)))
        else:
            sc_list = _nonpy_scopes(sf, lines, mlines)
            scopes_by_file[sf.path] = sc_list
            for o, s, e, _ in sc_list:
                short = o.split('.')[-1]
                txt = '\n'.join(lines[s - 1:e])
                scope_text[(sf.path, o)] = txt
                is_async = bool(re.match(r'^\s*(?:export\s+|pub(?:\([^)]*\))?\s+)*async\b', lines[s - 1]))
                unatt = bool(UNATTENDED_NAME_RE.search(short) or SERVER_ROOT_RE.search(txt)
                             or UNATTENDED_BODY_RE.search(txt) or DOM_ROOT_RE.search(txt))
                has_to = bool(OUTER_TIMEOUT_RE.search(txt))
                scope_meta[(sf.path, o)] = (s, e, is_async, unatt, has_to)
                pat = SH_CALL_RE if sf.lang == 'shell' else CALL_RE
                for li in range(s, min(e, len(lines)) + 1):
                    for m in pat.finditer(lines[li - 1]):
                        cname = m.group(1)
                        if cname != short:
                            callers[(sf.path, cname)].add((sf.path, o, li))
        # Module-level lines for shell/scripts
        mod_txt = cleaned[sf.path] if sf.lang != 'shell' else '\n'.join(sf.lines)
        scope_text[(sf.path, '<module>')] = mod_txt
        mod_unatt = bool(SERVER_ROOT_RE.search(mod_txt) or UNATTENDED_BODY_RE.search(mod_txt))
        scope_meta[(sf.path, '<module>')] = (1, max(1, len(sf.lines)), False, mod_unatt, False)
    return scopes_by_file, scope_text, scope_meta, callers


def _caller_context(path, owner, line, scope_meta, scope_text, callers, long_lived, is_cli_file):
    """Walk up to MAX_CALLER_HOPS callers: return (has_outer_timeout, has_unattended_ctx, caller_refs)."""
    # Resolve owner matching exact short name too for cross-call lookups.
    own_key = (path, owner)
    own_meta = scope_meta.get(own_key)
    seen = {own_key}
    frontier = [(path, owner, 0)]
    has_timeout = False
    has_ctx = bool(own_meta and own_meta[3])
    if not has_ctx and path in long_lived and not is_cli_file:
        has_ctx = True
    refs = []
    while frontier:
        cur_p, cur_o, hop = frontier.pop(0)
        if hop >= MAX_CALLER_HOPS:
            continue
        short = cur_o.split('.')[-1]
        for key in ((cur_p, cur_o), (cur_p, short)):
            for cp, co, cline in sorted(callers.get(key, ())):
                if (cp, co) in seen:
                    continue
                seen.add((cp, co))
                refs.append(f'{cp}:{co}:{cline}')
                c_lines = scope_text.get((cp, co), '').splitlines()
                c_start = scope_meta.get((cp, co), (1,))[0]
                rel = cline - c_start
                call_ln = c_lines[rel] if 0 <= rel < len(c_lines) else ''
                ctx_win = '\n'.join(c_lines[max(0, rel - 1):min(len(c_lines), rel + 2)])
                before_txt = '\n'.join(c_lines[:max(0, rel + 1)])
                if (OUTER_TIMEOUT_RE.search(call_ln) or OUTER_TIMEOUT_RE.search(ctx_win)
                        or SCOPED_TIMEOUT_RE.search(before_txt)):
                    has_timeout = True
                if scope_meta.get((cp, co), (0, 0, False, False, False))[3]:
                    has_ctx = True
                frontier.append((cp, co, hop + 1))
    return has_timeout, has_ctx, refs


def _record_rw(rw_events, target_raw, op, path, owner, line, is_atomic=False, is_locked=False):
    key = _norm_target(target_raw)
    if not key or _is_temp_target(key) or _is_log_target(key) or key == '/dev/null':
        return
    if key.startswith('/'):
        norm = key
    else:
        norm = re.sub(r'[^a-z0-9_]', '_', key.lower()).strip('_')
    if not norm or norm in ('stdout', 'stderr', 'stdin', 'fd', 'f', 'fh', 'fp'):
        return
    rw_events.append({
        'key': norm, 'raw': key, 'op': op, 'path': path, 'owner': owner,
        'line': line, 'atomic': is_atomic, 'locked': is_locked,
    })


def _record_lock(lock_events, lock_name, path, owner, acquire_line, end_line):
    lname = _norm_target(lock_name) or 'lock'
    lock_events.append({
        'lock': lname, 'path': path, 'owner': owner,
        'line': acquire_line, 'endLine': max(acquire_line, end_line),
    })


def _py_in_lock_lines(node):
    """Return list of (lock_name, start_line, end_line) for `with <lock>:` blocks."""
    blocks = []
    for sub in _py_own_nodes(node):
        if isinstance(sub, ast.With):
            for item in sub.items:
                txt = _py_const_str(item.context_expr) or ast.unparse(item.context_expr)
                if re.search(r'lock|mutex|flock', txt, re.IGNORECASE):
                    blocks.append((txt.split('(')[0], sub.lineno, getattr(sub, 'end_lineno', sub.lineno)))
    return blocks


def _py_is_blocking_call(call, imports):
    fn = _py_call_name(call, imports)
    if fn in PY_NET_CALLS or fn in PY_SUBPROC_CALLS:
        return True, fn, 'Hangs forever' if not _py_has_kw(call, 'timeout') else 'Stalls work'
    if fn == 'time.sleep' or fn == 'sleep':
        return True, fn, 'Stalls work'
    return False, '', ''


def _collect_python(sf, tree, rw_events, lock_events, raw_hits):
    imports = _py_imports(tree)
    src_lines = sf.lines
    py_sc = _py_scopes(sf, tree)
    # Build helper blocking map for 1-hop blocking-lock checks.
    py_blocking_helpers = {}
    for owner, s, e, is_async, node in py_sc:
        for sub in _py_own_nodes(node):
            if isinstance(sub, ast.Call):
                blk, fn, cond = _py_is_blocking_call(sub, imports)
                if blk:
                    py_blocking_helpers[owner.split('.')[-1]] = (fn, cond, sub.lineno)
                    break

    for owner, s, e, is_async, node in py_sc:
        body_txt = '\n'.join(src_lines[s - 1:e])
        lock_blocks = _py_in_lock_lines(node)
        for lname, ls, le in lock_blocks:
            _record_lock(lock_events, lname, sf.path, owner, ls, le)
        has_scope_lock = bool(lock_blocks or re.search(r'\b(?:flock|fcntl\.flock|\.acquire\s*\()\b', body_txt))
        own_nodes = list(_py_own_nodes(node))

        # Check stale-async in repeatable async def mutating self/outer state.
        if is_async and STALE_SCOPE_RE.search(owner.split('.')[-1]):
            awaits = [n for n in own_nodes if isinstance(n, ast.Await)]
            if awaits and not STALE_GUARD_RE.search(body_txt):
                aw_line = awaits[0].lineno
                state_write = None
                for n in own_nodes:
                    if isinstance(n, ast.Assign) and n.lineno > aw_line:
                        for tgt in n.targets:
                            if isinstance(tgt, (ast.Attribute, ast.Subscript)):
                                state_write = n.lineno
                                break
                    if state_write:
                        break
                if state_write:
                    raw_hits.append(('stale-async', sf.path, owner, 'state', aw_line, state_write,
                                     'Async UI', 'Stale response', 2, _line_of(src_lines, aw_line),
                                     'stale-async', False, None, []))

        for sub in own_nodes:
            if not isinstance(sub, ast.Call):
                continue
            fn = _py_call_name(sub, imports)
            ln = sub.lineno
            ln_txt = _line_of(src_lines, ln)
            in_lock = next(((l, ls, le) for l, ls, le in lock_blocks if ls <= ln <= le), None)

            # 1. missing-timeout
            is_net = fn in PY_NET_CALLS or (fn.endswith(('.get', '.post', '.put', '.delete', '.patch', '.head', '.request'))
                                            and 'session' in fn.lower() and 'httpx' not in fn.lower())
            if 'httpx' in fn.lower():
                is_net = False
            if is_net:
                has_to = _py_has_kw(sub, 'timeout') or (fn.endswith(('urlopen', 'HTTPConnection', 'HTTPSConnection'))
                                                         and len(sub.args) >= 3)
                if not has_to:
                    raw_hits.append(('missing-timeout', sf.path, owner, fn, ln, ln,
                                     'Network/DB', 'Hangs forever', 1, ln_txt,
                                     'missing-timeout', bool(in_lock), in_lock[0] if in_lock else None, []))
            elif fn in PY_SUBPROC_CALLS:
                rc = _py_remote_cli(sub)
                if rc and not _py_has_kw(sub, 'timeout'):
                    raw_hits.append(('missing-timeout', sf.path, owner, rc, ln, ln,
                                     'Subprocess/CLI', 'Hangs forever', 1, ln_txt,
                                     'missing-timeout', bool(in_lock), in_lock[0] if in_lock else None, []))

            # 2. unsafe-write tracking (reads and writes)
            if fn in ('open', 'io.open') and sub.args:
                mode = ''
                if len(sub.args) >= 2 and isinstance(sub.args[1], ast.Constant) and isinstance(sub.args[1].value, str):
                    mode = sub.args[1].value
                else:
                    for kw in sub.keywords:
                        if kw.arg == 'mode' and isinstance(kw.value, ast.Constant) and isinstance(kw.value.value, str):
                            mode = kw.value.value
                tgt = _py_const_str(sub.args[0])
                if 'a' in mode or 'x' in mode:
                    continue
                if 'w' in mode or '+' in mode:
                    _record_rw(rw_events, tgt, 'write', sf.path, owner, ln, is_atomic=False, is_locked=has_scope_lock)
                elif mode in ('', 'r', 'rb', 'rt'):
                    _record_rw(rw_events, tgt, 'read', sf.path, owner, ln, is_locked=has_scope_lock)
            elif fn.endswith(('.write_text', '.write_bytes')):
                tgt = _py_const_str(sub.func.value) if isinstance(sub.func, ast.Attribute) else ''
                _record_rw(rw_events, tgt, 'write', sf.path, owner, ln, is_atomic=False, is_locked=has_scope_lock)
            elif fn.endswith(('.read_text', '.read_bytes')):
                tgt = _py_const_str(sub.func.value) if isinstance(sub.func, ast.Attribute) else ''
                _record_rw(rw_events, tgt, 'read', sf.path, owner, ln, is_locked=has_scope_lock)
            elif fn in ('os.replace', 'os.rename') and len(sub.args) >= 2:
                dst = _py_const_str(sub.args[1])
                _record_rw(rw_events, dst, 'write', sf.path, owner, ln, is_atomic=True, is_locked=has_scope_lock)

            # 3. blocking-lock (async event loop + held lock, 1 same-file helper hop)
            blk, bfn, bcond = _py_is_blocking_call(sub, imports)
            offloaded = bool(PY_OFFLOAD_RE.search(ln_txt))
            if not offloaded and is_async and blk:
                raw_hits.append(('blocking-lock', sf.path, owner, bfn, ln, s,
                                 'Lock scope', bcond, 1 if bcond == 'Hangs forever' else 3,
                                 ln_txt, 'async-blocking', True, None, []))
            if not offloaded and in_lock:
                if blk:
                    raw_hits.append(('blocking-lock', sf.path, owner, bfn, ln, in_lock[1],
                                     'Lock scope', bcond, 1 if bcond == 'Hangs forever' else 3,
                                     ln_txt, 'held-lock-blocking', False, in_lock[0], []))
                elif isinstance(sub.func, ast.Name) and sub.func.id in py_blocking_helpers:
                    hfn, hcond, _ = py_blocking_helpers[sub.func.id]
                    raw_hits.append(('blocking-lock', sf.path, owner, f'{sub.func.id}->{hfn}', ln, in_lock[1],
                                     'Lock scope', hcond, 1 if hcond == 'Hangs forever' else 3,
                                     ln_txt, 'held-lock-helper-blocking', False, in_lock[0], [f'{sf.path}:{sub.func.id}']))


def _balanced_window(lines, line_idx, open_col, open_ch='(', close_ch=')', max_lines=5):
    """Return text from open_col's delimiter through its matching close, capped at max_lines."""
    chunk = '\n'.join(lines[line_idx:min(len(lines), line_idx + max_lines)])
    start = chunk.find(open_ch, open_col)
    if start == -1:
        return lines[line_idx]
    depth = 0
    for i in range(start, len(chunk)):
        ch = chunk[i]
        if ch == open_ch:
            depth += 1
        elif ch == close_ch:
            depth -= 1
            if depth == 0:
                return chunk[start:i + 1]
    return chunk[start:]


def _collect_js(sf, lines, scopes, rw_events, lock_events, raw_hits):
    js_helpers = {}
    for owner, s, e, _ in scopes:
        txt = '\n'.join(lines[s - 1:e])
        if JS_EXEC_RE.search(txt) or JS_SLEEP_RE.search(txt):
            js_helpers[owner.split('.')[-1]] = 'execSync'
    for owner, s, e, _ in scopes:
        body_txt = '\n'.join(lines[s - 1:e])
        is_async = bool(re.match(r'^\s*(?:export\s+|default\s+)*async\b', lines[s - 1]))
        has_lock = bool(re.search(r'\b(?:proper-lockfile|lockfile|mutex\.acquire|withLock)\b', body_txt))
        lock_names = [
            m.group(1) or 'lock'
            for m in LOCK_ACQUIRE_RE.finditer(body_txt)
            if re.search(r'lock|mutex', m.group(0), re.IGNORECASE)
        ]
        lock_name = lock_names[0] if lock_names else None
        for lname in dict.fromkeys(lock_names):
            _record_lock(lock_events, lname, sf.path, owner, s, e)

        # stale-async for JS/TS UI/worker scopes
        if STALE_SCOPE_RE.search(owner.split('.')[-1]) and not STALE_GUARD_RE.search(body_txt):
            fetch_ln = next((li for li in range(s, e + 1) if JS_FETCH_RE.search(lines[li - 1])), None)
            write_ln = next((li for li in range(fetch_ln + 1, e + 1) if JS_STATE_WRITE_RE.search(lines[li - 1])), None) if fetch_ln else None
            if fetch_ln and write_ln:
                raw_hits.append(('stale-async', sf.path, owner, 'fetch', fetch_ln, write_ln,
                                 'Async UI', 'Stale response', 2, _line_of(lines, fetch_ln),
                                 'stale-async', False, None, []))

        for li in range(s, min(e, len(lines)) + 1):
            ln = lines[li - 1]
            if m := JS_FETCH_RE.search(ln):
                win = _balanced_window(lines, li - 1, m.end() - 1)
                if not re.search(r'\b(?:signal|timeout|AbortSignal)\b', win):
                    raw_hits.append(('missing-timeout', sf.path, owner, m.group(1), li, li,
                                     'Network/DB', 'Hangs forever', 1, ln.strip(),
                                     'missing-timeout', False, None, []))
            if m := JS_EXEC_RE.search(ln):
                cmd_arg = m.group(2).strip().strip('"\'`').split()[0] if m.group(2).strip() else ''
                cmd_base = os.path.basename(cmd_arg)
                if cmd_base in REMOTE_CLIS and not re.search(r'\btimeout\s*:', ln):
                    raw_hits.append(('missing-timeout', sf.path, owner, cmd_base, li, li,
                                     'Subprocess/CLI', 'Hangs forever', 1, ln.strip(),
                                     'missing-timeout', False, None, []))
                if is_async and m.group(1) in ('execSync', 'spawnSync'):
                    raw_hits.append(('blocking-lock', sf.path, owner, m.group(1), li, s,
                                     'Lock scope', 'Stalls work', 3, ln.strip(),
                                     'async-blocking', True, None, []))
            elif is_async and JS_SLEEP_RE.search(ln):
                raw_hits.append(('blocking-lock', sf.path, owner, 'Atomics.wait', li, s,
                                 'Lock scope', 'Stalls work', 3, ln.strip(),
                                 'async-blocking', True, None, []))
            if (m := JS_WRITE_RE.search(ln)) and not re.search(r"flag\s*:\s*['\"][ax]", ln):
                _record_rw(rw_events, m.group(2), 'write', sf.path, owner, li, is_atomic=False, is_locked=has_lock)
            if m := JS_RENAME_RE.search(ln):
                _record_rw(rw_events, m.group(1), 'write', sf.path, owner, li, is_atomic=True, is_locked=has_lock)
            if m := JS_READ_RE.search(ln):
                _record_rw(rw_events, m.group(2), 'read', sf.path, owner, li, is_locked=has_lock)
            if lock_name and (JS_EXEC_RE.search(ln) or JS_SLEEP_RE.search(ln)):
                raw_hits.append(('blocking-lock', sf.path, owner, 'blocking-in-lock', li, s,
                                 'Lock scope', 'Hangs forever', 1, ln.strip(),
                                 'held-lock-blocking', False, lock_name, []))
            elif lock_name:
                for cm in CALL_RE.finditer(ln):
                    cname = cm.group(1)
                    if cname != owner.split('.')[-1] and cname in js_helpers:
                        raw_hits.append(('blocking-lock', sf.path, owner, f'{cname}->{js_helpers[cname]}', li, s,
                                         'Lock scope', 'Hangs forever', 1, ln.strip(),
                                         'held-lock-helper-blocking', False, lock_name,
                                         [f'{sf.path}:{cname}']))


def _collect_shell(sf, scopes, rw_events, lock_events, raw_hits):
    lines = [re.sub(r'^\s*#.*', '', ln) for ln in sf.lines]
    eff_scopes = list(scopes) if scopes else [('<module>', 1, max(1, len(lines)), False)]
    sh_helpers = {}
    for owner, s, e, _ in eff_scopes:
        txt = '\n'.join(lines[s - 1:e])
        if SH_REMOTE_RE.search(txt) or re.search(r'\bsleep\s+\d+\b', txt):
            sh_helpers[owner] = 'remote-cli'
    for owner, s, e, _ in eff_scopes:
        body_txt = '\n'.join(lines[s - 1:e])
        flock_m = SH_FLOCK_RE.search(body_txt)
        lock_name = None
        if flock_m:
            lock_name = next((g for g in flock_m.groups() if g), 'flock')
            _record_lock(lock_events, lock_name, sf.path, owner, s, e)
        has_lock = lock_name is not None
        for li in range(s, min(e, len(lines)) + 1):
            ln = lines[li - 1]
            if not ln.strip():
                continue
            if m := SH_REMOTE_RE.search(ln):
                cmd = m.group(1)
                bounded = bool(re.search(r'\btimeout\s+\d+|--max-time\b|-m\s+\d+|--connect-timeout\b|ConnectTimeout=|--timeout\b', ln))
                if not bounded:
                    raw_hits.append(('missing-timeout', sf.path, owner, cmd, li, li,
                                     'Subprocess/CLI', 'Hangs forever', 1, ln.strip(),
                                     'missing-timeout', has_lock, lock_name, []))
                if has_lock:
                    raw_hits.append(('blocking-lock', sf.path, owner, cmd, li, s,
                                     'Lock scope', 'Hangs forever', 1, ln.strip(),
                                     'held-lock-blocking', False, lock_name, []))
            if has_lock:
                for cm in SH_CALL_RE.finditer(ln):
                    cname = cm.group(1)
                    if cname != owner and cname in sh_helpers:
                        raw_hits.append(('blocking-lock', sf.path, owner, f'{cname}->remote', li, s,
                                         'Lock scope', 'Hangs forever', 1, ln.strip(),
                                         'held-lock-helper-blocking', False, lock_name, [f'{sf.path}:{cname}']))
            if re.search(r'(?<!>)>>', ln):
                continue
            if m := SH_WRITE_RE.search(ln):
                tgt = next((g for g in m.groups() if g), '')
                _record_rw(rw_events, tgt, 'write', sf.path, owner, li, is_atomic=False, is_locked=has_lock)
            if m := SH_RENAME_RE.search(ln):
                tgt = next((g for g in m.groups() if g), '')
                _record_rw(rw_events, tgt, 'write', sf.path, owner, li, is_atomic=True, is_locked=has_lock)
            if m := SH_READ_RE.search(ln):
                tgt = next((g for g in m.groups() if g), '')
                _record_rw(rw_events, tgt, 'read', sf.path, owner, li, is_locked=has_lock)


def _collect_go(sf, lines, scopes, rw_events, lock_events, raw_hits):
    go_helpers = {}
    for owner, s, e, _ in scopes:
        txt = '\n'.join(lines[s - 1:e])
        if GO_HTTP_CALL_RE.search(txt) or 'time.Sleep(' in txt or GO_EXEC_RE.search(txt):
            go_helpers[owner.split('.')[-1]] = 'blocking'
    for owner, s, e, _ in scopes:
        body_txt = '\n'.join(lines[s - 1:e])
        lock_m = GO_LOCK_RE.search(body_txt)
        lock_name = lock_m.group(1) if lock_m else None
        if lock_name:
            _record_lock(lock_events, lock_name, sf.path, owner, s, e)
        has_lock = lock_name is not None
        for li in range(s, min(e, len(lines)) + 1):
            ln = lines[li - 1]
            if m := GO_HTTP_CALL_RE.search(ln):
                raw_hits.append(('missing-timeout', sf.path, owner, m.group(1), li, li,
                                 'Network/DB', 'Hangs forever', 1, ln.strip(),
                                 'missing-timeout', has_lock, lock_name, []))
                if has_lock:
                    raw_hits.append(('blocking-lock', sf.path, owner, m.group(1), li, s,
                                     'Lock scope', 'Hangs forever', 1, ln.strip(),
                                     'held-lock-blocking', False, lock_name, []))
            elif 'http.Client{}' in ln or re.search(r'http\.Client\s*\{', ln):
                col = ln.find('http.Client')
                cwin = _balanced_window(lines, li - 1, max(0, col), '{', '}')
                if not re.search(r'\bTimeout\s*:', cwin):
                    raw_hits.append(('missing-timeout', sf.path, owner, 'http.Client{}', li, li,
                                     'Network/DB', 'Hangs forever', 1, ln.strip(),
                                     'missing-timeout', has_lock, lock_name, []))
            if m := GO_EXEC_RE.search(ln):
                cmd = os.path.basename(m.group(1))
                if cmd in REMOTE_CLIS:
                    raw_hits.append(('missing-timeout', sf.path, owner, cmd, li, li,
                                     'Subprocess/CLI', 'Hangs forever', 1, ln.strip(),
                                     'missing-timeout', has_lock, lock_name, []))
            if has_lock and 'time.Sleep(' in ln:
                raw_hits.append(('blocking-lock', sf.path, owner, 'time.Sleep', li, s,
                                 'Lock scope', 'Stalls work', 3, ln.strip(),
                                 'held-lock-blocking', False, lock_name, []))
            elif has_lock:
                for cm in CALL_RE.finditer(ln):
                    cname = cm.group(1)
                    if cname != owner.split('.')[-1] and cname in go_helpers:
                        raw_hits.append(('blocking-lock', sf.path, owner, f'{cname}->blocking', li, s,
                                         'Lock scope', 'Hangs forever', 1, ln.strip(),
                                         'held-lock-helper-blocking', False, lock_name, [f'{sf.path}:{cname}']))
            if m := GO_WRITE_RE.search(ln):
                _record_rw(rw_events, m.group(1), 'write', sf.path, owner, li, is_atomic=False, is_locked=has_lock)
            if m := GO_RENAME_RE.search(ln):
                _record_rw(rw_events, m.group(1), 'write', sf.path, owner, li, is_atomic=True, is_locked=has_lock)
            if m := GO_READ_RE.search(ln):
                _record_rw(rw_events, m.group(1), 'read', sf.path, owner, li, is_locked=has_lock)


def _collect_rust(sf, lines, scopes, rw_events, lock_events, raw_hits):
    rust_helpers = {}
    for owner, s, e, _ in scopes:
        txt = '\n'.join(lines[s - 1:e])
        if BLOCKING_SLEEP_RE.search(txt) or RUST_CMD_RE.search(txt):
            rust_helpers[owner.split('.')[-1]] = 'blocking'
    for owner, s, e, _ in scopes:
        body_txt = '\n'.join(lines[s - 1:e])
        is_async = bool(re.match(r'^\s*(?:pub(?:\([^)]*\))?\s+)?async\s+fn\b', lines[s - 1]))
        locks_held = []
        for li in range(s, min(e, len(lines)) + 1):
            ln = lines[li - 1]
            if m := RUST_LOCK_RE.search(ln):
                guard, lname = m.group(1), m.group(2)
                locks_held.append((guard, lname, li))
                _record_lock(lock_events, lname, sf.path, owner, li, e)
            has_lock = bool(locks_held)
            if is_async and '.await' in ln:
                for guard, lname, gln in locks_held:
                    span_txt = '\n'.join(lines[gln - 1:li])
                    dropped = re.search(rf'\bdrop\(\s*{re.escape(guard)}\s*\)', span_txt)
                    # A guard declared inside an inner block that closed before .await is already dropped.
                    closed = span_txt.count('{') - span_txt.count('}') < 0
                    if not dropped and not closed and li > gln:
                        raw_hits.append(('blocking-lock', sf.path, owner, f'{lname}.lock', gln, li,
                                         'Lock scope', 'Hangs forever', 1, ln.strip(),
                                         'mutex-across-await', True, lname, []))
            if has_lock and not is_async:
                for cm in CALL_RE.finditer(ln):
                    cname = cm.group(1)
                    if cname != owner.split('.')[-1] and cname in rust_helpers:
                        raw_hits.append(('blocking-lock', sf.path, owner, f'{cname}->blocking', li, locks_held[0][2],
                                         'Lock scope', 'Hangs forever', 1, ln.strip(),
                                         'held-lock-helper-blocking', False, locks_held[0][1], [f'{sf.path}:{cname}']))
            if (is_async and 'reqwest::blocking' not in ln and 'reqwest::blocking' not in body_txt
                    and (m := RUST_REQWEST_RE.search(ln))
                    and not re.search(r'\.timeout\s*\(|tokio::time::timeout', body_txt)):
                raw_hits.append(('missing-timeout', sf.path, owner, 'reqwest', li, li,
                                 'Network/DB', 'Hangs forever', 1, ln.strip(),
                                 'missing-timeout', has_lock, None, []))
            if m := RUST_CMD_RE.search(ln):
                cmd = os.path.basename(m.group(1))
                if cmd in REMOTE_CLIS and not re.search(r'timeout', body_txt, re.IGNORECASE):
                    raw_hits.append(('missing-timeout', sf.path, owner, cmd, li, li,
                                     'Subprocess/CLI', 'Hangs forever', 1, ln.strip(),
                                     'missing-timeout', has_lock, None, []))
            if is_async and not re.search(r'\bspawn_blocking\b', ln) and BLOCKING_SLEEP_RE.search(ln):
                raw_hits.append(('blocking-lock', sf.path, owner, 'std::thread::sleep', li, s,
                                 'Lock scope', 'Stalls work', 3, ln.strip(),
                                 'async-blocking', True, None, []))
            if m := RUST_WRITE_RE.search(ln):
                tgt = m.group(1) or m.group(2)
                _record_rw(rw_events, tgt, 'write', sf.path, owner, li, is_atomic=False, is_locked=has_lock)
            if m := RUST_RENAME_RE.search(ln):
                _record_rw(rw_events, m.group(1), 'write', sf.path, owner, li, is_atomic=True, is_locked=has_lock)
            if m := RUST_READ_RE.search(ln):
                _record_rw(rw_events, m.group(1), 'read', sf.path, owner, li, is_locked=has_lock)


def _resolve_rw_candidates(rw_events, scope_meta, long_lived, lines_by_path, emit):
    by_key = defaultdict(list)
    for ev in rw_events:
        by_key[ev['key']].append(ev)
    for key, events in sorted(by_key.items()):
        writers = [ev for ev in events if ev['op'] == 'write']
        for w in writers:
            others = [ev for ev in events if (ev['path'], ev['owner']) != (w['path'], w['owner'])]
            same_reads = [ev for ev in events if ev['op'] == 'read'
                          and (ev['path'], ev['owner']) == (w['path'], w['owner'])
                          and ev['line'] != w['line']]
            if not w['atomic'] and others:
                other = others[0]
                emit('unsafe-write', 'File state', 'Corrupts state', 1,
                     w['path'], w['owner'], key,
                     _site(w['path'], w['owner'], w['line'], w['line']),
                     _site(other['path'], other['owner'], other['line'], other['line']),
                     _line_of(lines_by_path[w['path']], w['line']), 'torn-write',
                     [f'{other["path"]}:{other["owner"]}:{other["line"]}'])
            # Unlocked same-function RMW is a lost-update bug even when write uses atomic replace.
            if not w['locked'] and same_reads:
                has_ctx = bool(others or w['path'] in long_lived
                               or scope_meta.get((w['path'], w['owner']), (0, 0, False, False, False))[3])
                if has_ctx:
                    cont = others[0] if others else same_reads[0]
                    emit('unsafe-write', 'File state', 'Corrupts state', 1,
                         w['path'], w['owner'], f'{key}:rmw',
                         _site(w['path'], w['owner'], w['line'], w['line']),
                         _site(cont['path'], cont['owner'], cont['line'], cont['line']),
                         _line_of(lines_by_path[w['path']], w['line']), 'lost-update',
                         [f'{cont["path"]}:{cont["owner"]}:{cont["line"]}'])


def _collect_all(valid, trees, cleaned, masked, long_lived, scope_meta, scopes_by_file, scope_text, callers,
                 use_stale_async, emit):
    lines_by_path = {sf.path: sf.lines for sf in valid}
    rw_events = []
    lock_events = []
    raw_hits = []
    cli_files = {sf.path for sf in valid if CLI_MARKER_RE.search(cleaned[sf.path])
                 and not SERVER_ROOT_RE.search(cleaned[sf.path])}

    for sf in valid:
        clines = cleaned[sf.path].split('\n')
        scopes = scopes_by_file[sf.path]
        if sf.lang == 'python':
            _collect_python(sf, trees[sf.path], rw_events, lock_events, raw_hits)
        elif sf.lang in ('javascript', 'typescript'):
            _collect_js(sf, clines, scopes, rw_events, lock_events, raw_hits)
        elif sf.lang == 'shell':
            _collect_shell(sf, scopes, rw_events, lock_events, raw_hits)
        elif sf.lang == 'go':
            _collect_go(sf, clines, scopes, rw_events, lock_events, raw_hits)
        elif sf.lang == 'rust':
            _collect_rust(sf, clines, scopes, rw_events, lock_events, raw_hits)

    # Map lock_name -> list of acquisition events for positive contention check.
    locks_by_name = defaultdict(list)
    for lev in lock_events:
        locks_by_name[lev['lock']].append(lev)

    for hit in raw_hits:
        det, path, owner, target, line, sec_line, kind, cond, prio, ev, subkind, self_ctx, lock_name, extra = hit
        if det == 'stale-async':
            if not use_stale_async:
                continue
            emit(det, kind, cond, prio, path, owner, target,
                 _site(path, owner, line, line), _site(path, owner, sec_line, sec_line),
                 ev, subkind, extra)
        elif det == 'missing-timeout':
            has_to, has_ctx, refs = _caller_context(
                path, owner, line, scope_meta, scope_text, callers, long_lived, path in cli_files,
            )
            if has_to or (not has_ctx and not self_ctx):
                continue
            cont = None
            if refs:
                rp, ro, rl = refs[0].rsplit(':', 2)
                if (rp, int(rl)) != (path, line):
                    cont = _site(rp, ro, int(rl), int(rl))
            emit(det, kind, cond, prio, path, owner, target,
                 _site(path, owner, line, line), cont, ev, subkind, refs + extra)
        elif det == 'blocking-lock':
            if subkind in ('mutex-across-await', 'async-blocking'):
                emit(det, kind, cond, prio, path, owner, target,
                     _site(path, owner, line, line), _site(path, owner, sec_line, sec_line),
                     ev, subkind, extra)
            else:
                acquirers = [lev for lev in locks_by_name.get(lock_name or '', ())
                             if (lev['path'], lev['owner']) != (path, owner)]
                if not acquirers:
                    continue
                other = acquirers[0]
                emit(det, kind, cond, prio, path, owner, target,
                     _site(path, owner, line, line),
                     _site(other['path'], other['owner'], other['line'], other['line']),
                     ev, subkind, extra + [f'{other["path"]}:{other["owner"]}:{other["line"]}'])

    _resolve_rw_candidates(rw_events, scope_meta, long_lived, lines_by_path, emit)


def _scan_core(files, project, area=None, exclude_ids=None, fingerprints=None, unbounded=False,
               use_stale_async=True, verify_info=None):
    supported = [sf for sf in files if sf.production and sf.lang in SUPPORTED_LANGS]
    prepared, parse_errors = prepare_files(supported)
    trees = {pf.sf.path: pf.py_tree for pf in prepared if pf.py_tree is not None}
    cleaned = {pf.sf.path: pf.cleaned_text for pf in prepared}
    masked = {pf.sf.path: pf.masked_text for pf in prepared}
    valid = [pf.sf for pf in prepared]
    edges, _, _ = build_import_graph(valid, trees)
    long_lived = build_residency(valid, cleaned, edges)
    scopes_by_file, scope_text, scope_meta, callers = _build_call_graphs(valid, trees, cleaned, masked)
    if verify_info is not None:
        present_symbols = set()
        for sf in valid:
            present_symbols.add((sf.path, '<module>'))
            for o, _, _, _ in scopes_by_file.get(sf.path, ()):
                present_symbols.add((sf.path, o))
        verify_info['present_files'] = {sf.path for sf in valid}
        verify_info['present_symbols'] = present_symbols
        verify_info['parse_errors'] = parse_errors

    raw_items = []
    ordinals = Counter()

    def emit(det, kind, condition, priority, path, owner, target, site, contender, evidence, subkind, caller_refs):
        key = (det, path, owner, target)
        n = ordinals[key]
        ordinals[key] += 1
        score = (4 - priority) * 10 + (3 - DET_PRIORITY[det])
        raw_items.append(_make_candidate(
            project, det, kind, condition, priority, score, path, owner, target, n,
            site, contender, evidence, subkind, callers=caller_refs,
        ))

    _collect_all(valid, trees, cleaned, masked, long_lived, scope_meta, scopes_by_file, scope_text,
                 callers, use_stale_async, emit)

    if area:
        raw_items = [c for c in raw_items if _is_in_area(c['path'], area)]
    raw_items.sort(key=lambda c: (c['priority'], DET_PRIORITY[c['detector']], c['path'], c['line'], c['id']))
    total_before_quota = len(raw_items)
    if unbounded:
        selected, quota_dropped = raw_items, 0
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
    return actionable, {
        'scannedFiles': len(valid),
        'parseErrors': parse_errors,
        'candidateGroupsTotal': total_before_quota,
        'handledGroups': handled,
        'quotaDropped': quota_dropped,
        'longLivedFiles': len(long_lived),
    }


def measure_stale_async_precision(corpus=None):
    """Run stale-async over a labelled corpus and report precision/recall/enabled."""
    items = STALE_ASYNC_CORPUS if corpus is None else corpus
    tp = fp = tn = fn = 0
    for _, lang, path, code, expected in items:
        sf = auditcommon.ScannedFile(path, lang, code, tuple(code.splitlines()), True)
        cands, _ = _scan_core([sf], 'corpus', unbounded=True, use_stale_async=True)
        got = any(c['detector'] == 'stale-async' for c in cands)
        if expected and got:
            tp += 1
        elif not expected and got:
            fp += 1
        elif not expected and not got:
            tn += 1
        else:
            fn += 1
    denom = tp + fp
    precision = (tp / denom) if denom else 0.0
    recall = (tp / (tp + fn)) if (tp + fn) else 0.0
    return {
        'tp': tp, 'fp': fp, 'tn': tn, 'fn': fn,
        'precision': round(precision, 4), 'recall': round(recall, 4),
        'enabled': tp > 0 and precision >= STALE_ASYNC_MIN_PRECISION,
    }


def scan(files, project, area=None, exclude_ids=None, fingerprints=None, unbounded=False,
         stale_async_corpus=None, verify_info=None):
    """Run all 4 concurrency detectors across the full repo, apply caps, and report coverage."""
    sa_metrics = measure_stale_async_precision(stale_async_corpus)
    actionable, coverage = _scan_core(
        files, project, area=area, exclude_ids=exclude_ids, fingerprints=fingerprints,
        unbounded=unbounded, use_stale_async=sa_metrics['enabled'], verify_info=verify_info,
    )
    coverage['staleAsyncEnabled'] = sa_metrics['enabled']
    coverage['staleAsyncPrecision'] = sa_metrics['precision']
    return {'candidates': actionable, 'coverage': coverage}

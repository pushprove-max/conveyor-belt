# SPDX-License-Identifier: Apache-2.0
"""Import graph, positive residency graph, and cross-file unbounded-growth detector for leakaudit_scan.py."""
import ast
import os
import posixpath
import re
import sys
from collections import defaultdict

HERE = os.path.dirname(os.path.abspath(__file__))
if HERE not in sys.path:
    sys.path.insert(0, HERE)
from ssotaudit_scan import _py_call_name, _py_imports

# Residency seeds: positive server/daemon roots vs. DOM-only roots vs. CLI markers.
# Never treat `while True` alone as a daemon root.
SERVER_ROOT_RE = re.compile(
    r'\b(?:serve_forever|run_forever|ListenAndServe|ListenAndServeTLS|HTTPServer|TCPServer|'
    r'ThreadingHTTPServer|socketserver\.|createServer|WebSocketServer|start_server|uvicorn\.run|'
    r'websockets\.serve|grpc\.NewServer|axum::serve|HttpServer::new|TcpListener::bind|'
    r'warp::serve|tonic::transport::Server|inotifywait\s+-m|nc(?:at)?\s+-l|socat\b|tail\s+-f)\b'
    r'|\.accept\s*\(|\.listen\s*\(|(?<![A-Za-z0-9_])(?:app|server|srv)\.run\s*\(|'
    r'\bhttp\.Handle(?:Func)?\s*\(',
)
DOM_ROOT_RE = re.compile(
    r'\b(?:useEffect|useLayoutEffect|connectedCallback|componentDidMount|requestAnimationFrame|'
    r'customElements\.define|ReactDOM\.render|createRoot|document\.querySelector|'
    r'window\.addEventListener|document\.addEventListener)\b'
)
CLI_MARKER_RE = re.compile(
    r'\b(?:argparse|click\.|typer\.|optparse|sys\.argv|process\.argv|commander|yargs|minimist|'
    r'flag\.Parse|cobra\.|urfave/cli|os\.Args|clap::|structopt|std::env::args|getopts)\b|'
    r'require\.main\s*===\s*module'
)
ALL_CAPS_RE = re.compile(r'^[A-Z][A-Z0-9_]*$')
ENUM_ATTR_RE = re.compile(r'^[A-Z][A-Za-z0-9_]*\.[A-Z][A-Z0-9_]*$')
PY_SAFE_KEY_RE = re.compile(r"""^(?:['"][^'"]*['"]|-?\d+)$""")
EVICT_NAME_RE = re.compile(
    r'(?:evict|prune|expire|purge|trim|flush|drain|clear|reset|cleanup|sweep|compact|reap)',
    re.IGNORECASE,
)
PY_BOUND_TYPES = frozenset({'WeakKeyDictionary', 'WeakValueDictionary', 'WeakSet'})
PY_COLL_CALLS = frozenset({'dict', 'list', 'set', 'defaultdict', 'OrderedDict', 'deque', 'Counter'})
SH_ARR_DECL_RE = re.compile(r'^\s*declare\s+-[Aa]\s+([A-Za-z_][A-Za-z0-9_]*)')
JS_IMP_RE = re.compile(
    r"""(?:import\s+(?:(?P<def>[A-Za-z_$][\w$]*)\s*,?\s*)?(?:\{(?P<named>[^}]*)\}\s*)?from\s+['"](?P<src1>[^'"]+)['"]"""
    r"""|(?:const|let|var)\s+(?:(?P<cdef>[A-Za-z_$][\w$]*)|\{(?P<cnamed>[^}]*)\})\s*=\s*require\s*\(\s*['"](?P<src2>[^'"]+)['"]\s*\))"""
)
RUST_USE_RE = re.compile(r'\buse\s+crate::([A-Za-z0-9_:]+)(?:\s*::\s*\{([^}]+)\}|\s+as\s+([A-Za-z0-9_]+))?')
RUST_MOD_RE = re.compile(r'\bmod\s+([A-Za-z_][A-Za-z0-9_]*)\s*;')
GO_IMP_RE = re.compile(r'"([^"]+)"')


def _is_dynamic_key_str(raw):
    s = raw.strip()
    if not s or PY_SAFE_KEY_RE.fullmatch(s) or ALL_CAPS_RE.fullmatch(s) or ENUM_ATTR_RE.fullmatch(s):
        return False
    return s not in ('true', 'false', 'True', 'False', 'None', 'null', 'nil')


def _is_py_dynamic_key(node):
    if isinstance(node, ast.Constant):
        return False
    if isinstance(node, ast.Name) and ALL_CAPS_RE.fullmatch(node.id):
        return False
    if isinstance(node, ast.Attribute) and ALL_CAPS_RE.fullmatch(node.attr):
        return False
    if isinstance(node, ast.Tuple):
        return any(_is_py_dynamic_key(e) for e in node.elts)
    return True


def _resolve_py_mod(mod, level, cur_path, path_set):
    parts = mod.split('.') if mod else []
    base = posixpath.dirname(cur_path)
    if level > 0:
        for _ in range(level - 1):
            base = posixpath.dirname(base)
        rel = '/'.join(p for p in (base, *parts) if p)
    else:
        rel = '/'.join(parts)
    if not rel:
        return None
    for cand in (f'{rel}.py', f'{rel}/__init__.py'):
        if cand in path_set:
            return cand
    return None


def _resolve_js_mod(spec, cur_path, path_set):
    if not spec.startswith('.'):
        return None
    base = posixpath.normpath(posixpath.join(posixpath.dirname(cur_path), spec))
    # './modes/', '.' and '..' name a folder: Node never tries modes.js for them.
    files = () if posixpath.basename(spec) in ('', '.', '..') else ('', '.js', '.mjs', '.cjs', '.ts', '.mts', '.cts', '.tsx', '.jsx')
    for ext in (*files, '/index.js', '/index.ts', '/index.tsx', '/index.jsx', '/index.mjs', '/index.cjs', '/index.mts', '/index.cts'):
        if (cand := posixpath.normpath(base + ext)) in path_set:
            return cand
    return None


def build_import_graph(files, trees):
    """Map importer -> set(target_path) and (importer, local_name) -> (target_path, orig_name)."""
    path_set = {sf.path for sf in files}
    by_dir_go = defaultdict(list)
    for sf in files:
        if sf.lang == 'go':
            by_dir_go[posixpath.dirname(sf.path)].append(sf.path)
    edges = defaultdict(set)
    aliases = {}
    mod_aliases = defaultdict(set)
    for sf in files:
        if sf.lang == 'python' and sf.path in trees:
            for node in ast.walk(trees[sf.path]):
                if isinstance(node, ast.ImportFrom):
                    tgt = _resolve_py_mod(node.module or '', node.level, sf.path, path_set)
                    if tgt:
                        edges[sf.path].add(tgt)
                        for al in node.names:
                            aliases[(sf.path, al.asname or al.name)] = (tgt, al.name)
                    for al in node.names:
                        sub_mod = f'{node.module}.{al.name}' if node.module else al.name
                        sub_tgt = _resolve_py_mod(sub_mod, node.level, sf.path, path_set)
                        if sub_tgt:
                            edges[sf.path].add(sub_tgt)
                            mod_aliases[(sf.path, al.asname or al.name)].add(sub_tgt)
                elif isinstance(node, ast.Import):
                    for al in node.names:
                        tgt = _resolve_py_mod(al.name, 0, sf.path, path_set)
                        if tgt:
                            edges[sf.path].add(tgt)
                            if al.asname:
                                mod_aliases[(sf.path, al.asname)].add(tgt)
                            else:
                                mod_aliases[(sf.path, al.name)].add(tgt)
                                mod_aliases[(sf.path, al.name.split('.')[-1])].add(tgt)
        elif sf.lang in ('javascript', 'typescript'):
            for m in JS_IMP_RE.finditer(sf.text):
                src = m.group('src1') or m.group('src2')
                tgt = _resolve_js_mod(src, sf.path, path_set)
                if not tgt:
                    continue
                edges[sf.path].add(tgt)
                if dname := (m.group('def') or m.group('cdef')):
                    mod_aliases[(sf.path, dname)].add(tgt)
                named = m.group('named') or m.group('cnamed') or ''
                for part in named.split(','):
                    part = part.strip()
                    if not part:
                        continue
                    if ' as ' in part:
                        orig, loc = [x.strip() for x in part.split(' as ', 1)]
                    elif ':' in part:
                        orig, loc = [x.strip() for x in part.split(':', 1)]
                    else:
                        orig = loc = part
                    aliases[(sf.path, loc)] = (tgt, orig)
        elif sf.lang == 'go':
            cur_dir = posixpath.dirname(sf.path)
            for peer in by_dir_go[cur_dir]:
                if peer != sf.path:
                    edges[sf.path].add(peer)
            for m in GO_IMP_RE.finditer(sf.text):
                tail = m.group(1).rstrip('/').split('/')[-1]
                for pdir, peers in by_dir_go.items():
                    if posixpath.basename(pdir) == tail and pdir != cur_dir:
                        for peer in peers:
                            edges[sf.path].add(peer)
                            mod_aliases[(sf.path, tail)].add(peer)
        elif sf.lang == 'rust':
            cur_dir = posixpath.dirname(sf.path)
            for m in RUST_MOD_RE.finditer(sf.text):
                for cand in (posixpath.join(cur_dir, f'{m.group(1)}.rs'), posixpath.join(cur_dir, m.group(1), 'mod.rs')):
                    if (norm := posixpath.normpath(cand)) in path_set:
                        edges[sf.path].add(norm)
            for m in RUST_USE_RE.finditer(sf.text):
                parts = m.group(1).split('::')
                for k in range(len(parts), 0, -1):
                    stem = '/'.join(parts[:k])
                    for cand in (f'src/{stem}.rs', f'{stem}.rs', f'src/{stem}/mod.rs', f'{stem}/mod.rs'):
                        if cand in path_set:
                            edges[sf.path].add(cand)
                            if k < len(parts):
                                orig = parts[k]
                                aliases[(sf.path, m.group(3) or orig)] = (cand, orig)
                            if m.group(2):
                                for item in m.group(2).split(','):
                                    item = item.strip()
                                    if ' as ' in item:
                                        orig, loc = [x.strip() for x in item.split(' as ', 1)]
                                    else:
                                        orig = loc = item
                                    if orig:
                                        aliases[(sf.path, loc)] = (cand, orig)
                            break
    return edges, aliases, mod_aliases


def build_residency(files, cleaned, edges):
    """Positive residency graph: return set of long-lived file paths."""
    long_lived = set()
    for sf in files:
        if not sf.production:
            continue
        txt = cleaned[sf.path]
        has_server = bool(SERVER_ROOT_RE.search(txt))
        has_dom = bool(DOM_ROOT_RE.search(txt))
        has_cli = bool(CLI_MARKER_RE.search(txt))
        if has_server or (has_dom and not has_cli):
            long_lived.add(sf.path)
    queue = list(long_lived)
    while queue:
        cur = queue.pop()
        for nxt in edges.get(cur, ()):
            if nxt not in long_lived:
                long_lived.add(nxt)
                queue.append(nxt)
    return long_lived


def _py_dotted_name(node):
    parts = []
    cur = node
    while isinstance(cur, ast.Attribute):
        parts.append(cur.attr)
        cur = cur.value
    if isinstance(cur, ast.Name):
        parts.append(cur.id)
        return '.'.join(reversed(parts))
    return None


def _py_ref_canon(fpath, node, lookup_ref, cur_cls=None):
    if isinstance(node, ast.Name):
        return lookup_ref(fpath, node.id)
    if isinstance(node, ast.Attribute):
        if isinstance(node.value, ast.Name) and node.value.id in ('cls', 'self') and cur_cls:
            return lookup_ref(fpath, f'{cur_cls}.{node.attr}')
        if (mod_name := _py_dotted_name(node.value)) is not None:
            return lookup_ref(fpath, node.attr, mod_name) or lookup_ref(fpath, f'{mod_name}.{node.attr}')
    return None


def collect_growth_candidates(files, trees, cleaned, aliases, mod_aliases, long_lived, ignore_residency,
                              emit, site_fn, line_fn, brace_scopes_fn, shell_scopes_fn, scope_for_line_fn,
                              masked=None):
    """Cross-file persistent collection & eviction analysis (always runs on full repo)."""
    defs = {}
    inserts = defaultdict(list)
    evicted = set()

    def resolve_canon(fpath, name):
        cur, seen = (fpath, name), set()
        while cur in aliases and cur not in seen:
            seen.add(cur)
            cur = aliases[cur]
        return cur if cur in defs else None

    for sf in files:
        if not sf.production:
            continue
        lines = cleaned[sf.path].splitlines()
        if sf.lang == 'python' and sf.path in trees:
            tree = trees[sf.path]
            py_imp = _py_imports(tree)
            for node in tree.body:
                if isinstance(node, ast.Assign) and len(node.targets) == 1 and isinstance(node.targets[0], ast.Name):
                    name, val = node.targets[0].id, node.value
                    if isinstance(val, (ast.Dict, ast.List, ast.Set)):
                        defs[(sf.path, name)] = (node.lineno, 'collection', '<module>')
                    elif isinstance(val, ast.Call):
                        cn = (_py_call_name(val, py_imp) or '').split('.')[-1]
                        if cn in PY_BOUND_TYPES:
                            continue
                        if cn == 'deque' and any(
                            kw.arg == 'maxlen' and not (isinstance(kw.value, ast.Constant) and kw.value.value is None)
                            for kw in val.keywords
                        ):
                            continue
                        if cn in PY_COLL_CALLS:
                            defs[(sf.path, name)] = (node.lineno, cn, '<module>')
                elif isinstance(node, ast.ClassDef):
                    for cst in node.body:
                        if (isinstance(cst, ast.Assign) and len(cst.targets) == 1
                                and isinstance(cst.targets[0], ast.Name)
                                and isinstance(cst.value, (ast.Dict, ast.List, ast.Set))):
                            defs[(sf.path, f'{node.name}.{cst.targets[0].id}')] = (cst.lineno, 'collection', node.name)
        elif sf.lang in ('javascript', 'typescript'):
            for i, ln in enumerate(lines, 1):
                if (m := re.match(r'^(?:export\s+)?(?:const|let|var)\s+([A-Za-z_$][\w$]*)\s*(?::[^=]+)?=\s*(?:new\s+(Map|Set|WeakMap|WeakSet)\s*\(|\{\s*\}|\[\s*\])', ln)) and m.group(2) not in ('WeakMap', 'WeakSet'):
                    defs[(sf.path, m.group(1))] = (i, m.group(2) or 'collection', '<module>')
        elif sf.lang == 'go':
            for i, ln in enumerate(lines, 1):
                if m := re.match(r'^var\s+([A-Za-z_][A-Za-z0-9_]*)\s+(?:map\[[^\]]+\][A-Za-z0-9_*]+|\[\][A-Za-z0-9_*]+|=\s*make\((?:map|\[))', ln):
                    defs[(sf.path, m.group(1))] = (i, 'collection', '<module>')
        elif sf.lang == 'rust':
            for i, ln in enumerate(lines, 1):
                if m := re.match(r'^(?:pub(?:\([^)]*\))?\s+)?static\s+([A-Za-z_][A-Za-z0-9_]*)\s*:.*\b(?:HashMap|BTreeMap|HashSet|Vec|DashMap)\b', ln):
                    defs[(sf.path, m.group(1))] = (i, 'collection', '<module>')
        elif sf.lang == 'shell':
            for i, ln in enumerate(lines, 1):
                if m := SH_ARR_DECL_RE.match(ln):
                    defs[(sf.path, m.group(1))] = (i, 'array', '<module>')

    go_pkg_defs = defaultdict(dict)
    for (p, n) in defs:
        if p.endswith('.go'):
            go_pkg_defs[posixpath.dirname(p)][n] = (p, n)

    def lookup_ref(fpath, name, mod=None):
        if mod and (fpath, mod) in mod_aliases:
            for tgt in sorted(mod_aliases[(fpath, mod)]):
                if (tgt, name) in defs:
                    return (tgt, name)
        if (c := resolve_canon(fpath, name)) is not None:
            return c
        if fpath.endswith('.go') and name in go_pkg_defs[posixpath.dirname(fpath)]:
            return go_pkg_defs[posixpath.dirname(fpath)][name]
        return None

    for sf in files:
        if not sf.production:
            continue
        lines = cleaned[sf.path].splitlines()
        txt = cleaned[sf.path]
        is_ll = sf.path in long_lived or ignore_residency
        if sf.lang == 'python' and sf.path in trees:
            tree = trees[sf.path]
            py_imp = _py_imports(tree)
            items_to_walk = [(n.name, n, None) for n in tree.body if isinstance(n, (ast.FunctionDef, ast.AsyncFunctionDef))]
            for cls_node in (n for n in tree.body if isinstance(n, ast.ClassDef)):
                for m in cls_node.body:
                    if isinstance(m, (ast.FunctionDef, ast.AsyncFunctionDef)):
                        items_to_walk.append((f'{cls_node.name}.{m.name}', m, cls_node.name))
            items_to_walk.append(('<module>', tree, None))
            for owner, fn, cur_cls in items_to_walk:
                walk_nodes = (
                    (sub for st in fn.body if not isinstance(st, (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef))
                     for sub in ast.walk(st))
                    if owner == '<module>' else ast.walk(fn)
                )
                for sub in walk_nodes:
                    if isinstance(sub, ast.Delete):
                        for t in sub.targets:
                            if isinstance(t, ast.Subscript) and (ref := _py_ref_canon(sf.path, t.value, lookup_ref, cur_cls)):
                                evicted.add(ref)
                    elif isinstance(sub, ast.Call):
                        if (isinstance(sub.func, ast.Attribute)
                                and sub.func.attr in ('pop', 'popitem', 'clear', 'remove', 'discard', 'move_to_end')
                                and (ref := _py_ref_canon(sf.path, sub.func.value, lookup_ref, cur_cls))):
                            evicted.add(ref)
                        elif (is_ll and isinstance(sub.func, ast.Attribute)
                                and sub.func.attr in ('append', 'extend', 'add', 'setdefault')
                                and (ref := _py_ref_canon(sf.path, sub.func.value, lookup_ref, cur_cls))):
                            if sub.func.attr == 'setdefault' and sub.args and not _is_py_dynamic_key(sub.args[0]):
                                continue
                            inserts[ref].append((sf.path, owner, sub.lineno, line_fn(sf.lines, sub.lineno)))
                    elif isinstance(sub, ast.Compare) and isinstance(sub.left, ast.Call) and _py_call_name(sub.left, py_imp) == 'len' and sub.left.args:
                        if ref := _py_ref_canon(sf.path, sub.left.args[0], lookup_ref, cur_cls):
                            evicted.add(ref)
                    elif is_ll and isinstance(sub, ast.Assign):
                        for t in sub.targets:
                            if (isinstance(t, ast.Subscript) and _is_py_dynamic_key(t.slice)
                                    and (ref := _py_ref_canon(sf.path, t.value, lookup_ref, cur_cls))):
                                inserts[ref].append((sf.path, owner, sub.lineno, line_fn(sf.lines, sub.lineno)))
                    if isinstance(sub, ast.Assign) and len(sub.targets) == 1 and isinstance(sub.targets[0], ast.Name):
                        ref = lookup_ref(sf.path, sub.targets[0].id)
                        if ref and (sf.path, sub.lineno) != (ref[0], defs[ref][0]) and (
                            isinstance(sub.value, ast.Subscript) and isinstance(sub.value.slice, ast.Slice)
                            or (isinstance(sub.value, ast.Dict) and not sub.value.keys)
                            or (isinstance(sub.value, ast.List) and not sub.value.elts)
                        ):
                            evicted.add(ref)
        else:
            mlines = masked[sf.path].split('\n') if masked and sf.path in masked else lines
            scopes = shell_scopes_fn(lines, mlines) if sf.lang == 'shell' else brace_scopes_fn(lines, sf.lang, mlines)
            for idx, ln in enumerate(lines, 1):
                owner = scope_for_line_fn(scopes, idx)[0]
                for m in re.finditer(r'(?:([A-Za-z_$][\w$]*)\.)?([A-Za-z_$][\w$]*)\.(?:delete|clear|pop|shift|splice|remove|retain|drain|truncate|pop_front|pop_back)\s*\(', ln):
                    if ref := lookup_ref(sf.path, m.group(2), m.group(1)):
                        evicted.add(ref)
                for m in re.finditer(r'\bdelete\s*\(\s*(?:([A-Za-z_]\w*)\.)?([A-Za-z_]\w*)\s*,|\bclear\s*\(\s*(?:([A-Za-z_]\w*)\.)?([A-Za-z_]\w*)\s*\)', ln):
                    if ref := lookup_ref(sf.path, m.group(2) or m.group(4), m.group(1) or m.group(3)):
                        evicted.add(ref)
                for m in re.finditer(r'\bdelete\s+([A-Za-z_$][\w$]*)\[|\bunset\s+[\'"]?([A-Za-z_]\w*)\[|\b([A-Za-z_]\w*)=\(\s*\)', ln):
                    if ref := lookup_ref(sf.path, m.group(1) or m.group(2) or m.group(3)):
                        evicted.add(ref)
                for m in re.finditer(r'\b(?:len\s*\(\s*([A-Za-z_]\w*)\s*\)|([A-Za-z_$][\w$]*)\.(?:size|length)|([A-Za-z_]\w*)\.len\s*\(\s*\))\s*(?:>=|>|<=|<)', ln):
                    if ref := lookup_ref(sf.path, m.group(1) or m.group(2) or m.group(3)):
                        evicted.add(ref)
                if not is_ll:
                    continue
                for m in re.finditer(r'(?:([A-Za-z_$][\w$]*)\.)?([A-Za-z_$][\w$]*)\.(?:set|insert|push|add|Store)\s*\(\s*([^,)]+)', ln):
                    if _is_dynamic_key_str(m.group(3)) and (ref := lookup_ref(sf.path, m.group(2), m.group(1))):
                        inserts[ref].append((sf.path, owner, idx, ln.strip()))
                for m in re.finditer(r'\b(?:([A-Za-z_$][\w$]*)\.)?([A-Za-z_$][\w$]*)\[([^\]]+)\]\s*=(?!=)', ln):
                    if _is_dynamic_key_str(m.group(3)) and (ref := lookup_ref(sf.path, m.group(2), m.group(1))):
                        inserts[ref].append((sf.path, owner, idx, ln.strip()))
                for m in re.finditer(r'\b([A-Za-z_]\w*)\s*=\s*append\s*\(\s*\1\b|\b([A-Za-z_]\w*)\+=\(', ln):
                    if ref := lookup_ref(sf.path, m.group(1) or m.group(2)):
                        inserts[ref].append((sf.path, owner, idx, ln.strip()))
        for m in re.finditer(r'\b([A-Za-z_]\w*)\s*\(\s*([A-Za-z_]\w*)', txt):
            if EVICT_NAME_RE.search(m.group(1)) and (ref := lookup_ref(sf.path, m.group(2))):
                evicted.add(ref)

    for ref, hits in sorted(inserts.items()):
        if ref in evicted:
            continue
        def_path, name = ref
        def_line, _, _ = defs[ref]
        ins_path, ins_owner, ins_line, evidence = hits[0]
        lifecycle = site_fn(def_path, name, def_line, def_line) if (def_path != ins_path or def_line != ins_line) else None
        emit('unbounded-growth', 'Collection', 'Grows forever', 2,
             ins_path, ins_owner, name, site_fn(ins_path, ins_owner, ins_line, ins_line),
             lifecycle, evidence, 'growth')

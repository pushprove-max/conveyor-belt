# SPDX-License-Identifier: Apache-2.0
"""Whole-repo 3-bucket dead-code scanner for conveyor/tools/deadcodeaudit.py.

Implements three high-precision v1 detectors using Python 3 stdlib only:
  1. test-only-symbol (P2, Test-only): production function/class with 0 live/meta refs and >= 1 test ref
     (collapsing 100%-dead test-only shim files into a single <module> candidate).
  2. unreferenced-symbol (P3, Unreferenced): non-entry, non-public production function, class, or
     literal-valued constant with 0 live, meta, or test refs outside its own body.
  3. orphan-module (P3, Unreferenced): non-entry tracked production file with 0 incoming imports,
     source/., exec, path-string, config, or doc refs (absorbs symbol findings inside it).
"""
import ast
import json
import os
import posixpath
import re
import sys
from collections import Counter, defaultdict
from dataclasses import dataclass

HERE = os.path.dirname(os.path.abspath(__file__))
ENGINE = os.path.dirname(HERE)
if HERE not in sys.path:
    sys.path.insert(0, HERE)
if ENGINE not in sys.path:
    sys.path.insert(0, ENGINE)
import auditcommon
from deadcodeaudit_refs import (
    _build_basename_index,
    _build_py_module_map,
    _scan_js_go_refs,
    _scan_meta_refs,
    _scan_py_file_refs,
    _scan_shell_refs,
)
from pylib.shellline import walk as shellwalk
from ssotaudit_scan import (
    CONST_NAME_RE,
    SHELL_DEF,
    _find_brace_end,
    evidence_digest,
    mask_clike,
    stable_digest,
)

PER_FILE = 4
PER_DETECTOR = 24
MAX_CALLERS = 5

SUPPORTED_LANGS = frozenset({'python', 'javascript', 'typescript', 'shell', 'go'})

# integration/, examples/, bench/, demo/, samples/ are never treated as tests.
DEADCODE_TEST_DIRS = auditcommon.TEST_DIRS - {'integration'}
META_EXTS = frozenset({
    '.json', '.yaml', '.yml', '.toml', '.html', '.htm', '.xml',
    '.md', '.rst', '.txt', '.ini', '.cfg', '.conf', '.mk', '.env',
})
META_NAMES = frozenset({'makefile', 'dockerfile', 'gnumakefile', 'justfile', 'procfile'})
PY_ENTRY_BASENAMES = frozenset({
    '__init__.py', '__main__.py', 'conftest.py', 'setup.py', 'manage.py', 'wsgi.py', 'asgi.py',
})

JS_FUNC_RE = re.compile(
    r'^\s*(?:export\s+)?(default\s+)?(?:async\s+)?function\s*\*?\s+([A-Za-z_$][A-Za-z0-9_$]*)\s*\('
)
JS_DEFAULT_RE = re.compile(r'^\s*export\s+default\b')
JS_DEFAULT_IDENT_RE = re.compile(r'^\s*export\s+default\s+([A-Za-z_$][A-Za-z0-9_$]*)\s*;?\s*$')
JS_CLASS_RE = re.compile(r'^\s*(?:export\s+)?(default\s+)?(?:abstract\s+)?class\s+([A-Za-z_$][A-Za-z0-9_$]*)\b')
JS_ARROW_RE = re.compile(
    r'^\s*(?:export\s+)?(?:const|let|var)\s+([A-Za-z_$][A-Za-z0-9_$]*)\s*'
    r'(?::\s*[^=]+)?=\s*(?:async\s+)?(?:\([^)]*\)|[A-Za-z_$][A-Za-z0-9_$]*)\s*(?::\s*[^=>{]+)?=>'
)
JS_CONST_RE = re.compile(r'^\s*(?:export\s+)?const\s+([A-Z][A-Z0-9_]{3,})\s*(?::[^=]+)?=\s*(.+?)\s*;?\s*$')

SH_CONST_RE = re.compile(r'^(?:readonly\s+)?([A-Z][A-Z0-9_]{3,})=([^\s;&|]+|\'[^\']*\'|"[^"$`]*")\s*$')

GO_FUNC_RE = re.compile(r'^\s*func\s+([A-Za-z_][A-Za-z0-9_]*)\s*(?:\[[^\]]*\])?\s*\(')
GO_TYPE_RE = re.compile(r'^\s*type\s+([A-Za-z_][A-Za-z0-9_]*)\s+(?:struct|interface)\b')
GO_CONST_RE = re.compile(r'^\s*(?:const\s+)?([A-Z][A-Z0-9_]{3,})\s*(?:[A-Za-z0-9_.*\[\]]+\s*)?=\s*(.+?)\s*$')

JS_LIT_RE = re.compile(
    r"""^(?:-?\d+(?:\.\d+)?|true|false|null|undefined|'[^']*'|"[^"]*"|`[^`$]*`|\[[^\[\]]*\]|\{[^{}]*\})$"""
)
GO_LIT_RE = re.compile(r"""^(?:-?\d+(?:\.\d+)?|true|false|nil|'[^']*'|"[^"]*"|`[^`]*`|iota)$""")


@dataclass(frozen=True)
class SymDef:
    path: str
    lang: str
    family: str
    name: str
    kind: str  # 'Function' | 'Class' | 'Constant'
    line: int
    end_line: int
    exempt: bool = False


def classify_bucket(path, lang=''):
    """Classify a tracked file into 'meta', 'test', or 'live'.

    examples/, bench/, demo/, samples/, and integration/ are classified as 'live', never 'test'.
    """
    if lang == 'symlink':
        return 'meta'
    parts = [p.lower() for p in path.split('/')]
    dirs = parts[:-1]
    base = parts[-1]
    ext = os.path.splitext(base)[1]
    if ('.github' in dirs or '.circleci' in dirs or base == '.gitlab-ci.yml'
            or 'docs' in dirs or base in META_NAMES or base.startswith('readme')):
        return 'meta'
    if any(p in DEADCODE_TEST_DIRS for p in dirs) or auditcommon.TEST_NAME.search(path.rsplit('/', 1)[-1]):
        return 'test'
    if any(p in auditcommon.FIXTURE_DIRS for p in dirs) or auditcommon.FIXTURE_NAME.search(base):
        return 'test'
    if ext in META_EXTS or base.endswith('.dockerfile') or base.startswith('dockerfile.'):
        return 'meta'
    return 'live'


def _is_py_literal(node):
    if isinstance(node, ast.Constant):
        return True
    if isinstance(node, ast.UnaryOp) and isinstance(node.op, (ast.UAdd, ast.USub, ast.Not, ast.Invert)):
        return _is_py_literal(node.operand)
    if isinstance(node, (ast.Tuple, ast.List, ast.Set)):
        return all(_is_py_literal(elt) for elt in node.elts)
    if isinstance(node, ast.Dict):
        return all(k is not None and _is_py_literal(k) and _is_py_literal(v)
                   for k, v in zip(node.keys, node.values))
    return False


def _is_py_main_guard(node):
    if not isinstance(node, ast.If):
        return False
    test = node.test
    return (isinstance(test, ast.Compare) and len(test.ops) == 1 and isinstance(test.ops[0], ast.Eq)
            and isinstance(test.left, ast.Name) and test.left.id == '__name__'
            and len(test.comparators) == 1 and isinstance(test.comparators[0], ast.Constant)
            and test.comparators[0].value == '__main__')


def _py_all_names(tree):
    names = set()
    for node in tree.body:
        target_val = None
        if isinstance(node, ast.Assign):
            if any(isinstance(t, ast.Name) and t.id == '__all__' for t in node.targets):
                target_val = node.value
        elif isinstance(node, ast.AugAssign) and isinstance(node.target, ast.Name) and node.target.id == '__all__':
            target_val = node.value
        if isinstance(target_val, (ast.List, ast.Tuple, ast.Set)):
            for elt in target_val.elts:
                if isinstance(elt, ast.Constant) and isinstance(elt.value, str):
                    names.add(elt.value)
    return names


def _extract_py_defs(sf, tree):
    defs = []
    exported = _py_all_names(tree)
    has_main = any(_is_py_main_guard(n) for n in tree.body)
    for node in tree.body:
        end = getattr(node, 'end_lineno', node.lineno)
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef)):
            kind = 'Class' if isinstance(node, ast.ClassDef) else 'Function'
            exempt = (
                (node.name.startswith('__') and node.name.endswith('__'))
                or bool(node.decorator_list)
                or node.name in exported
                or (kind == 'Function' and has_main and node.name == 'main')
            )
            defs.append(SymDef(sf.path, sf.lang, 'python', node.name, kind, node.lineno, end, exempt))
        elif isinstance(node, (ast.Assign, ast.AnnAssign)) and node.value is not None:
            target = node.targets[0] if isinstance(node, ast.Assign) and len(node.targets) == 1 else getattr(node, 'target', None)
            if isinstance(target, ast.Name) and CONST_NAME_RE.match(target.id) and _is_py_literal(node.value):
                defs.append(SymDef(sf.path, sf.lang, 'python', target.id, 'Constant', node.lineno, end,
                                   target.id in exported))
    is_entry = os.path.basename(sf.path) in PY_ENTRY_BASENAMES or has_main or sf.text.startswith('#!')
    return defs, is_entry


def _is_js_literal(expr):
    cleaned = expr.strip()
    if JS_LIT_RE.fullmatch(cleaned):
        return True
    if cleaned.startswith('[') and cleaned.endswith(']'):
        inner = cleaned[1:-1].strip()
        return not inner or all(JS_LIT_RE.fullmatch(p.strip()) for p in inner.split(',') if p.strip())
    return False


def _brace_end(masked_lines, idx):
    if '{' not in masked_lines[idx]:
        return idx + 1
    end_idx = _find_brace_end(masked_lines, idx)
    return (end_idx + 1) if end_idx is not None else (idx + 1)


def _extract_js_defs(sf, masked_lines, clean_lines):
    defs, default_names, has_default = [], set(), False
    depth = 0
    for idx, line in enumerate(masked_lines):
        if depth == 0:
            clean = clean_lines[idx]
            if m := JS_DEFAULT_IDENT_RE.match(clean):
                has_default = True
                default_names.add(m.group(1))
            elif m := JS_FUNC_RE.match(clean):
                is_def = bool(m.group(1))
                has_default |= is_def
                defs.append(SymDef(sf.path, sf.lang, 'js', m.group(2), 'Function', idx + 1,
                                   _brace_end(masked_lines, idx), is_def))
            elif m := JS_CLASS_RE.match(clean):
                is_def = bool(m.group(1))
                has_default |= is_def
                defs.append(SymDef(sf.path, sf.lang, 'js', m.group(2), 'Class', idx + 1,
                                   _brace_end(masked_lines, idx), is_def))
            elif JS_DEFAULT_RE.match(clean):
                has_default = True
            elif m := JS_ARROW_RE.match(clean):
                defs.append(SymDef(sf.path, sf.lang, 'js', m.group(1), 'Function', idx + 1,
                                   _brace_end(masked_lines, idx)))
            elif (m := JS_CONST_RE.match(clean)) and _is_js_literal(m.group(2)):
                defs.append(SymDef(sf.path, sf.lang, 'js', m.group(1), 'Constant', idx + 1, idx + 1))
        depth = max(depth + line.count('{') - line.count('}'), 0)
    if default_names:
        defs = [
            SymDef(d.path, d.lang, d.family, d.name, d.kind, d.line, d.end_line, True)
            if d.name in default_names else d
            for d in defs
        ]
    return defs, has_default or sf.text.startswith('#!')


def _walk_shell_once(lines):
    """Run shellline.walk once and return (codes_by_line, raw_without_comments)."""
    codes, raw_clean = {}, {}
    for no, kept, code, comment in shellwalk(lines):
        codes[no] = code
        if kept:
            raw = lines[no - 1]
            raw_clean[no] = raw[:-len(comment)] if comment else raw
    return codes, raw_clean


def _extract_shell_defs(sf, codes, raw_clean):
    defs = []
    depth = 0
    n = len(sf.lines)
    for line_no in range(1, n + 1):
        code = codes.get(line_no, '')
        if depth == 0:
            if m := SHELL_DEF.match(code):
                end_no, d = line_no, 0
                for cur in range(line_no, n + 1):
                    c = codes.get(cur, '')
                    d += c.count('{') - c.count('}')
                    if d <= 0:
                        end_no = cur
                        break
                defs.append(SymDef(sf.path, sf.lang, 'shell', m.group(1), 'Function', line_no, end_no))
            elif m := SH_CONST_RE.match(raw_clean.get(line_no, '').strip()):
                defs.append(SymDef(sf.path, sf.lang, 'shell', m.group(1), 'Constant', line_no, line_no))
        depth = max(depth + code.count('{') - code.count('}'), 0)
    return defs, sf.text.startswith('#!')


def _is_go_public(path, name):
    if not name or not name[0].isupper():
        return False
    dirs = [p.lower() for p in path.split('/')[:-1]]
    return 'internal' not in dirs and 'cmd' not in dirs


def _extract_go_defs(sf, masked_lines, clean_lines):
    defs = []
    depth = 0
    in_const_block = False
    for idx, line in enumerate(masked_lines):
        clean = clean_lines[idx]
        if depth == 0:
            if re.match(r'^\s*const\s*\(', line):
                in_const_block = True
            elif in_const_block and line.strip().startswith(')'):
                in_const_block = False
            elif m := GO_FUNC_RE.match(clean):
                name = m.group(1)
                exempt = name in ('init', 'main') or _is_go_public(sf.path, name)
                defs.append(SymDef(sf.path, sf.lang, 'go', name, 'Function', idx + 1,
                                   _brace_end(masked_lines, idx), exempt))
            elif m := GO_TYPE_RE.match(clean):
                name = m.group(1)
                defs.append(SymDef(sf.path, sf.lang, 'go', name, 'Class', idx + 1,
                                   _brace_end(masked_lines, idx), _is_go_public(sf.path, name)))
            elif ((in_const_block or line.lstrip().startswith('const '))
                  and (m := GO_CONST_RE.match(clean))
                  and GO_LIT_RE.fullmatch(m.group(2).strip())):
                name = m.group(1)
                defs.append(SymDef(sf.path, sf.lang, 'go', name, 'Constant', idx + 1, idx + 1,
                                   _is_go_public(sf.path, name)))
        depth = max(depth + line.count('{') - line.count('}'), 0)
    return defs, sf.text.startswith('#!')


def _collect_pkg_json_entries(files, all_paths):
    """Parse package.json main/module/types/typings/bin/exports to exempt entry files."""
    entries = set()

    def add_rel(base_dir, raw):
        if not isinstance(raw, str) or not raw.strip():
            return
        if '*' in raw:
            return
        rel = posixpath.normpath(posixpath.join(base_dir, raw) if base_dir else raw)
        rel = rel.lstrip('./')
        for cand in (rel, rel + '.js', rel + '.mjs', rel + '.cjs', rel + '.ts', rel + '.tsx',
                     rel + '/index.js', rel + '/index.ts'):
            if cand in all_paths:
                entries.add(cand)

    def walk_exports(base_dir, node):
        if isinstance(node, str):
            add_rel(base_dir, node)
        elif isinstance(node, dict):
            for val in node.values():
                walk_exports(base_dir, val)
        elif isinstance(node, list):
            for item in node:
                walk_exports(base_dir, item)

    for sf in files:
        if os.path.basename(sf.path) != 'package.json':
            continue
        try:
            data = json.loads(sf.text)
        except (ValueError, TypeError):
            continue
        if not isinstance(data, dict):
            continue
        base_dir = os.path.dirname(sf.path)
        for key in ('main', 'module', 'types', 'typings', 'bin', 'exports'):
            if key in data:
                walk_exports(base_dir, data[key])
    return entries


def _non_self(items, sym):
    return [h for h in items if not (h.path == sym.path and sym.line <= h.line <= sym.end_line)]


def _refs_for_symbol(sym, ctx, py_def_files):
    """Return (live_meta_hits, test_hits, ambiguous)."""
    meta_str_live = _non_self(ctx['ident_refs'].get(('meta', sym.name), ()), sym)
    meta_str_live.extend(_non_self(ctx['str_refs'].get(('live', sym.name), ()), sym))
    str_test = _non_self(ctx['str_refs'].get(('test', sym.name), ()), sym)
    if sym.family == 'python':
        live_hits = [h for h in ctx['py_sym_refs'].get((sym.path, sym.name), ()) if h.bucket in ('live', 'meta')]
        test_hits = [h for h in ctx['py_sym_refs'].get((sym.path, sym.name), ()) if h.bucket == 'test']
        for h in _non_self(ctx['py_local_refs'].get((sym.path, sym.name), ()), sym):
            (live_hits if h.bucket in ('live', 'meta') else test_hits).append(h)
        live_hits.extend(meta_str_live)
        test_hits.extend(str_test)
        # If multiple Python files define this symbol and an unresolved bare ref exists, treat as ambiguous.
        if (len(py_def_files.get(sym.name, ())) > 1 and not live_hits
                and any(h.path != sym.path for b in ('live', 'test')
                        for h in ctx['py_bare_refs'].get((b, sym.name), ()))):
            return [], [], True
        return live_hits, test_hits, False

    live_hits = _non_self(ctx['lang_ident_refs'].get((sym.family, 'live', sym.name), ()), sym) + meta_str_live
    test_hits = _non_self(ctx['lang_ident_refs'].get((sym.family, 'test', sym.name), ()), sym) + str_test
    return live_hits, test_hits, False


def _is_in_area(path, area):
    if not area:
        return True
    prefix = area.rstrip('/') + '/'
    return path == area.rstrip('/') or path.startswith(prefix)


def _format_callers(test_hits):
    seen, out = set(), []
    for h in sorted(test_hits, key=lambda x: (x.path, x.line)):
        key = (h.path, h.line)
        if key in seen:
            continue
        seen.add(key)
        out.append({'path': h.path, 'symbol': '<module>', 'line': h.line, 'endLine': h.line, 'code': h.code})
        if len(out) >= MAX_CALLERS:
            break
    return out


def _make_candidate(project, det, path, symbol, kind, condition, priority, start, end, evidence, callers, mentions=()):
    pid = f'{det}:{stable_digest([project, det, path, symbol])}'
    caller_sigs = sorted((c['path'], c['line'], c['code']) for c in callers)
    fp = evidence_digest([evidence, caller_sigs, sorted(mentions)])
    site = {'path': path, 'symbol': symbol, 'line': start, 'endLine': end}
    locations = [site, *[{k: c[k] for k in ('path', 'symbol', 'line', 'endLine')} for c in callers]]
    return {
        'id': pid,
        'pairIds': [pid],
        'detector': det,
        'kind': kind,
        'condition': condition,
        'priority': priority,
        'key': symbol,
        'path': path,
        'symbol': symbol,
        'line': start,
        'endLine': end,
        'evidence': evidence,
        'evidenceFingerprint': fp,
        'callers': callers,
        'locations': locations,
    }


def scan(files, project, *, area=None, unbounded=False, verify_info=None, exclude_ids=None, fingerprints=None):
    """Scan a full-repo corpus from auditcommon.load_corpus() and return ranked dead-code candidates."""
    ordered = sorted(files, key=lambda f: f.path)
    all_paths = {f.path for f in ordered}
    by_base = _build_basename_index(all_paths)
    by_mod, pkg_dir_files = _build_py_module_map(ordered)
    go_dirs = defaultdict(set)
    for f in ordered:
        if f.lang == 'go':
            d = os.path.dirname(f.path)
            if d:
                parts = d.split('/')
                for i in range(len(parts)):
                    go_dirs['/'.join(parts[i:])].add(f.path)

    pkg_entries = _collect_pkg_json_entries(ordered, all_paths)
    ctx = {
        'all_paths': all_paths,
        'by_base': by_base,
        'by_mod': by_mod,
        'pkg_dir_files': pkg_dir_files,
        'go_dirs': go_dirs,
        'mod_refs': defaultdict(list),
        'py_sym_refs': defaultdict(list),
        'py_local_refs': defaultdict(list),
        'py_bare_refs': defaultdict(list),
        'lang_ident_refs': defaultdict(list),
        'str_refs': defaultdict(list),
        'ident_refs': defaultdict(list),
        'dyn_prefixes': set(),
        'protected_files': set(),
        'test_idents': set(),
    }

    parse_errors = set()
    defs_by_file, py_trees, clike_cache, shell_cache = {}, {}, {}, {}
    entry_files = set(pkg_entries)
    prod_files, test_texts, dropped = [], [], Counter()

    # Pass 1: parse files once, classify buckets, extract top-level defs and entry points.
    buckets = {}
    for sf in ordered:
        bucket = classify_bucket(sf.path, sf.lang)
        buckets[sf.path] = bucket
        if bucket == 'test':
            test_texts.append((sf.path, sf.text))
        if sf.lang == 'python':
            try:
                py_trees[sf.path] = ast.parse(sf.text, filename=sf.path)
            except (SyntaxError, ValueError):
                parse_errors.add(sf.path)
                continue
        elif sf.lang in ('javascript', 'typescript', 'go') and bucket != 'meta':
            clean = mask_clike(sf.text, keep_strings=True)
            clike_cache[sf.path] = clean
        elif sf.lang == 'shell' and bucket != 'meta':
            shell_cache[sf.path] = _walk_shell_once(sf.lines)
        if sf.production and sf.lang in SUPPORTED_LANGS and bucket == 'live':
            prod_files.append(sf)
            if sf.lang == 'python':
                defs, is_entry = _extract_py_defs(sf, py_trees[sf.path])
            elif sf.lang == 'shell':
                defs, is_entry = _extract_shell_defs(sf, *shell_cache[sf.path])
            else:
                masked_lines = mask_clike(sf.text, keep_strings=False).splitlines()
                clean_lines = clike_cache[sf.path].splitlines()
                fn = _extract_js_defs if sf.lang in ('javascript', 'typescript') else _extract_go_defs
                defs, is_entry = fn(sf, masked_lines, clean_lines)
            defs_by_file[sf.path] = defs
            if is_entry:
                entry_files.add(sf.path)

    # Pass 2: build whole-repo 3-bucket reference index reusing Pass 1 parses.
    for sf in ordered:
        bucket = buckets[sf.path]
        if bucket == 'meta':
            _scan_meta_refs(sf, ctx)
        elif sf.lang == 'python' and sf.path in py_trees:
            local_defs = {d.name for d in defs_by_file.get(sf.path, ())}
            _scan_py_file_refs(sf, py_trees[sf.path], bucket, ctx, local_defs)
        elif sf.path in clike_cache:
            _scan_js_go_refs(sf, bucket, ctx, clike_cache[sf.path])
        elif sf.path in shell_cache:
            _scan_shell_refs(sf, bucket, ctx, shell_cache[sf.path][1])

    # Index symbol name collisions per language family.
    sym_files_by_family = defaultdict(lambda: defaultdict(set))
    all_symbol_files = defaultdict(set)
    present_symbols = set()
    for path, defs in defs_by_file.items():
        for d in defs:
            sym_files_by_family[d.family][d.name].add(path)
            all_symbol_files[d.name].add(path)
            present_symbols.add((path, d.name))

    py_def_files = sym_files_by_family['python']

    # Pass 3: classify each production file and its symbols.
    raw_candidates = []
    no_live_files = set()
    for sf in prod_files:
        if not _is_in_area(sf.path, area):
            dropped['areaFiltered'] += 1
            continue
        if sf.path in ctx['protected_files']:
            dropped['dynamicProtected'] += 1
            continue
        defs = defs_by_file.get(sf.path, ())
        mod_hits = [h for h in ctx['mod_refs'].get(sf.path, ()) if h.path != sf.path]
        mod_live_hits = [h for h in mod_hits if h.bucket in ('live', 'meta')]
        mod_test_hits = [h for h in mod_hits if h.bucket == 'test']

        sym_states = []
        any_cross_file_sym_ref = False
        any_live_sym = False
        any_exempt_sym = False
        has_dyn_protected = False
        file_test_callers = []

        for d in defs:
            if d.exempt:
                any_exempt_sym = True
                continue
            if d.family != 'python' and len(sym_files_by_family[d.family][d.name]) > 1:
                dropped['ambiguousCollision'] += 1
                any_live_sym = True
                continue
            if any(d.name.startswith(pref) for pref in ctx['dyn_prefixes']):
                dropped['dynamicPrefix'] += 1
                has_dyn_protected = True
                any_live_sym = True
                continue
            live_hits, test_hits, ambiguous = _refs_for_symbol(d, ctx, py_def_files)
            if ambiguous:
                dropped['ambiguousCollision'] += 1
                any_live_sym = True
                continue
            if any(h.path != sf.path for h in live_hits) or any(h.path != sf.path for h in test_hits):
                any_cross_file_sym_ref = True
            if live_hits:
                any_live_sym = True
                continue
            if test_hits:
                if d.kind in ('Function', 'Class'):
                    sym_states.append(('test-only', d, test_hits))
                    file_test_callers.extend(test_hits)
                else:
                    # Constants with test refs are not flagged as test-only-symbol or unreferenced-symbol.
                    any_live_sym = True
            else:
                sym_states.append(('unreferenced', d, []))

        is_entry = sf.path in entry_files
        if not is_entry and not mod_live_hits and not any_live_sym and not any_exempt_sym and not has_dyn_protected:
            no_live_files.add(sf.path)
        # 1. orphan-module absorbs all symbol findings inside it.
        if (not is_entry and not mod_hits and not any_cross_file_sym_ref
                and not has_dyn_protected and not any_exempt_sym):
            end_line = max(1, len(sf.lines))
            raw_candidates.append(_make_candidate(
                project, 'orphan-module', sf.path, '<module>', 'File', 'Unreferenced', 'P3',
                1, end_line, sf.text, [],
            ))
            dropped['absorbedByOrphan'] += len(sym_states)
            continue

        # 2. Collapse 100%-dead test-only shim files into a single <module> candidate.
        test_only_syms = [s for s in sym_states if s[0] == 'test-only']
        unreferenced_syms = [s for s in sym_states if s[0] == 'unreferenced']
        if (not is_entry and not mod_live_hits and not any_live_sym and not any_exempt_sym
                and not unreferenced_syms and test_only_syms and len(test_only_syms) == len(defs)):
            all_hits = file_test_callers + mod_test_hits
            callers = _format_callers(all_hits)
            file_mentions = sorted({f'{h.path}:{h.line}' for h in all_hits})
            end_line = max(1, len(sf.lines))
            raw_candidates.append(_make_candidate(
                project, 'test-only-symbol', sf.path, '<module>', 'File', 'Test-only', 'P2',
                1, end_line, sf.text, callers, file_mentions,
            ))
            dropped['collapsedTestOnly'] += len(test_only_syms)
            continue

        # 3. Emit individual symbol candidates.
        for state, d, t_hits in sym_states:
            body = '\n'.join(sf.lines[d.line - 1:d.end_line])
            if state == 'test-only':
                callers = _format_callers(t_hits)
                mentions = sorted({f'{h.path}:{h.line}' for h in t_hits})
                raw_candidates.append(_make_candidate(
                    project, 'test-only-symbol', sf.path, d.name, d.kind, 'Test-only', 'P2',
                    d.line, d.end_line, body, callers, mentions,
                ))
            else:
                raw_candidates.append(_make_candidate(
                    project, 'unreferenced-symbol', sf.path, d.name, d.kind, 'Unreferenced', 'P3',
                    d.line, d.end_line, body, [],
                ))

    priority_rank = {'test-only-symbol': 0, 'unreferenced-symbol': 1, 'orphan-module': 2}
    raw_candidates.sort(key=lambda c: (priority_rank[c['detector']], c['path'], c['line'], c['symbol'], c['detector']))

    total = len(raw_candidates)
    handled = 0
    actionable = raw_candidates
    if exclude_ids or fingerprints:
        actionable, handled = auditcommon.filter_handled(raw_candidates, exclude_ids or frozenset(), fingerprints)

    if unbounded:
        candidates = actionable
    else:
        candidates = []
        by_path, by_det = Counter(), Counter()
        for item in actionable:
            if by_path[item['path']] >= PER_FILE:
                dropped['fileQuota'] += 1
            elif by_det[item['detector']] >= PER_DETECTOR:
                dropped['detectorQuota'] += 1
            else:
                by_path[item['path']] += 1
                by_det[item['detector']] += 1
                candidates.append(item)

    if verify_info is not None:
        verify_info.update({
            'present_files': all_paths,
            'present_symbols': present_symbols,
            'parse_errors': parse_errors,
            'symbol_files': all_symbol_files,
            'test_idents': ctx['test_idents'],
            'test_texts': test_texts,
            'no_live_files': no_live_files,
        })

    return {
        'candidates': candidates,
        'coverage': {
            'scannedFiles': len(prod_files),
            'totalFiles': len(ordered),
            'parseErrors': len(parse_errors),
            'candidateGroupsTotal': total,
            'handledGroups': handled,
            'suppressed': dict(dropped),
        },
    }

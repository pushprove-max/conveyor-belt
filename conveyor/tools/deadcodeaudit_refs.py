# SPDX-License-Identifier: Apache-2.0
"""Reference-index builders and per-language scanners for conveyor/tools/deadcodeaudit_scan.py."""
import ast
import os
import posixpath
import re
import sys
from collections import defaultdict
from dataclasses import dataclass

HERE = os.path.dirname(os.path.abspath(__file__))
ENGINE = os.path.dirname(HERE)
if HERE not in sys.path:
    sys.path.insert(0, HERE)
if ENGINE not in sys.path:
    sys.path.insert(0, ENGINE)
from ssotaudit_scan import _py_imports

FAMILY = {'python': 'python', 'javascript': 'js', 'typescript': 'js', 'shell': 'shell', 'go': 'go'}

IDENT_RE = re.compile(r'\b([A-Za-z_][A-Za-z0-9_]*)\b')
PATH_TOKEN_RE = re.compile(
    r'(?<![A-Za-z0-9_./-])'
    r'((?:\.{1,2}/)+[A-Za-z0-9_.-]+(?:/[A-Za-z0-9_.-]+)*'
    r'|\.?[A-Za-z0-9_-]+(?:[./][A-Za-z0-9_.-]+)+)'
    r'(?![A-Za-z0-9_-])'
)
PARAM_PREFIX_RE = re.compile(r'(?:\$\{[^}\n]+\}|\$[A-Za-z_][A-Za-z0-9_]*)(?:\\?["\'])?/')
REL_PREFIX_RE = re.compile(r'^(?:\.\.?/)+')

JS_IMPORT_RE = re.compile(
    r"""(?:\bfrom\s+|\bimport\s*\(\s*|\bimport\s+|\brequire\s*\(\s*)['"]([^'"\n]+)['"]"""
)
JS_DYN_TEMPLATE_RE = re.compile(r'`([A-Za-z_][A-Za-z0-9_-]{1,}_)\$\{')
JS_DYN_CONCAT_RE = re.compile(r"""['"]([A-Za-z_][A-Za-z0-9_-]{1,}_)['"]\s*\+""")
SH_DYN_PREFIX_RE = re.compile(r"""["']([A-Za-z_][A-Za-z0-9_-]{1,}_)\$\{?[A-Za-z_]""")

GO_IMPORT_SINGLE_RE = re.compile(r'^\s*import\s+(?:[A-Za-z_][A-Za-z0-9_]*\s+|_\s+|\.\s+)?"([^"]+)"', re.MULTILINE)
GO_IMPORT_BLOCK_RE = re.compile(r'^\s*import\s*\(([^)]*)\)', re.DOTALL | re.MULTILINE)
GO_IMPORT_LINE_RE = re.compile(r'"([^"]+)"')
STR_LITERAL_RE = re.compile(r"""'(?:\\.|[^'\\\n])*'|"(?:\\.|[^"\\\n])*"|`(?:\\.|[^`\\])*`""")


@dataclass(frozen=True)
class RefHit:
    path: str
    bucket: str  # 'live' | 'meta' | 'test'
    line: int
    symbol: str = '<module>'
    code: str = ''


def _build_py_module_map(files):
    """Map dotted module names and package paths to Python file paths."""
    by_mod, pkg_dir_files = defaultdict(set), defaultdict(set)
    for sf in files:
        if sf.lang != 'python':
            continue
        parts = sf.path.removesuffix('.py').split('/')
        is_init = parts[-1] == '__init__'
        mod_parts = parts[:-1] if is_init else parts
        if is_init and mod_parts:
            pkg_dir_files['/'.join(mod_parts)].add(sf.path)
        for i in range(len(mod_parts)):
            by_mod['.'.join(mod_parts[i:])].add(sf.path)
    return by_mod, pkg_dir_files


def _resolve_py_target(mod_name, by_mod, pkg_dir_files, all_paths, base_dir='', level=0):
    """Resolve a Python module name (or relative import) to matching tracked file path(s)."""
    if level > 0:
        dir_parts = base_dir.split('/') if base_dir else []
        up = level - 1
        if up > len(dir_parts):
            return set()
        anchor = dir_parts[:len(dir_parts) - up]
        rel_parts = anchor + (mod_name.split('.') if mod_name else [])
        cand_file = '/'.join(rel_parts) + '.py'
        cand_init = '/'.join(rel_parts + ['__init__.py'])
        hits = set()
        if cand_file in all_paths:
            hits.add(cand_file)
        if cand_init in pkg_dir_files.get('/'.join(rel_parts), ()):
            hits.add(cand_init)
        return hits
    if not mod_name:
        return set()
    return set(by_mod.get(mod_name, ()))


def _resolve_js_import(src_path, spec, all_paths):
    if not spec.startswith('.'):
        return set()
    base_dir = os.path.dirname(src_path)
    norm = posixpath.normpath(posixpath.join(base_dir, spec) if base_dir else spec)
    hits = set()
    for ext in ('', '.js', '.mjs', '.cjs', '.jsx', '.ts', '.mts', '.cts', '.tsx',
                '/index.js', '/index.mjs', '/index.ts', '/index.tsx'):
        cand = norm + ext
        if cand in all_paths:
            hits.add(cand)
    return hits


def _dynamic_prefix_from_ast(node):
    val = None
    if isinstance(node, ast.JoinedStr) and node.values:
        first = node.values[0]
        if isinstance(first, ast.Constant) and isinstance(first.value, str):
            val = first.value
    elif (isinstance(node, ast.BinOp) and isinstance(node.op, (ast.Add, ast.Mod))
          and isinstance(node.left, ast.Constant) and isinstance(node.left.value, str)):
        val = node.left.value.split('%', 1)[0]
    elif (isinstance(node, ast.Call) and isinstance(node.func, ast.Attribute) and node.func.attr == 'format'
          and isinstance(node.func.value, ast.Constant) and isinstance(node.func.value.value, str)):
        val = node.func.value.value.split('{', 1)[0]
    if val and len(val) >= 2 and re.fullmatch(r'[A-Za-z_][A-Za-z0-9_-]*_', val):
        return val
    return None


def _build_basename_index(all_paths):
    by_base = defaultdict(set)
    for p in all_paths:
        by_base[os.path.basename(p)].add(p)
    return by_base


def _record_path_refs(text, src_path, bucket, all_paths, by_base, mod_refs):
    """Extract path-string/filename references to other tracked files."""
    if not text:
        return
    cleaned = PARAM_PREFIX_RE.sub('', text)
    for m in PATH_TOKEN_RE.finditer(cleaned):
        tok = m.group(1)
        if tok in all_paths:
            if tok != src_path:
                mod_refs[tok].append(RefHit(src_path, bucket, 1))
            continue
        if '/' in tok:
            norm = posixpath.normpath(posixpath.join(os.path.dirname(src_path), tok))
            if norm in all_paths and norm != src_path:
                mod_refs[norm].append(RefHit(src_path, bucket, 1))
                continue
            rel_suffix = REL_PREFIX_RE.sub('', tok)
            if rel_suffix in all_paths and rel_suffix != src_path:
                mod_refs[rel_suffix].append(RefHit(src_path, bucket, 1))
                continue
            if not tok.startswith(('./', '../')):
                base = tok.rsplit('/', 1)[-1]
                cands = by_base.get(base)
                if cands:
                    suffix = '/' + rel_suffix
                    for p in cands:
                        if p != src_path and p.endswith(suffix):
                            mod_refs[p].append(RefHit(src_path, bucket, 1))
        elif '.' in tok:
            cands = by_base.get(tok)
            if cands:
                for p in cands:
                    if p != src_path:
                        mod_refs[p].append(RefHit(src_path, bucket, 1))


def _scan_py_file_refs(sf, tree, bucket, ctx, local_def_names=()):
    """Scan Python AST for resolved imports, symbol refs, dynamic dispatch, and string literals."""
    src_path = sf.path
    base_dir = os.path.dirname(src_path)
    package = tuple(base_dir.split('/')) if base_dir else ()
    imports = _py_imports(tree, package)
    local_mod_aliases = {}
    local_sym_aliases = {}
    by_mod, pkg_dir_files, all_paths = ctx['by_mod'], ctx['pkg_dir_files'], ctx['all_paths']

    def add_mod_ref(target_paths, line):
        for tp in target_paths:
            if tp != src_path:
                ctx['mod_refs'][tp].append(RefHit(src_path, bucket, line))

    def add_py_sym_ref(target_paths, sym, line, code=''):
        for tp in target_paths:
            ctx['py_sym_refs'][tp, sym].append(RefHit(src_path, bucket, line, code=code))

    # First pass over imports so nested/lazy imports resolve regardless of AST walk order.
    for node in ast.walk(tree):
        line = getattr(node, 'lineno', 1)
        code = sf.lines[line - 1].strip() if 1 <= line <= len(sf.lines) else ''
        if isinstance(node, ast.Import):
            for alias in node.names:
                targets = _resolve_py_target(alias.name, by_mod, pkg_dir_files, all_paths)
                add_mod_ref(targets, line)
                local_mod_aliases[alias.asname or alias.name] = targets
                if not alias.asname and '.' in alias.name:
                    top = alias.name.split('.')[0]
                    local_mod_aliases[top] = _resolve_py_target(top, by_mod, pkg_dir_files, all_paths)
        elif isinstance(node, ast.ImportFrom):
            targets = _resolve_py_target(node.module or '', by_mod, pkg_dir_files, all_paths, base_dir, node.level)
            add_mod_ref(targets, line)
            for alias in node.names:
                if alias.name == '*':
                    if bucket in ('live', 'meta'):
                        ctx['protected_files'].update(targets)
                    continue
                if bucket == 'test':
                    ctx['test_idents'].add(alias.name)
                sub_mod = f'{node.module}.{alias.name}' if node.module else alias.name
                sub_targets = _resolve_py_target(sub_mod, by_mod, pkg_dir_files, all_paths, base_dir, node.level)
                if sub_targets:
                    add_mod_ref(sub_targets, line)
                    local_mod_aliases[alias.asname or alias.name] = sub_targets
                else:
                    add_py_sym_ref(targets, alias.name, line, code)
                    local_sym_aliases[alias.asname or alias.name] = (targets, alias.name)

    # Map docstring expressions so docstrings on defs/modules don't mask dead code.
    docstrings = set()
    if tree.body and isinstance(tree.body[0], ast.Expr) and isinstance(tree.body[0].value, ast.Constant):
        docstrings.add(id(tree.body[0].value))
    for node in ast.walk(tree):
        if (isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef))
                and node.body and isinstance(node.body[0], ast.Expr)
                and isinstance(node.body[0].value, ast.Constant)):
            docstrings.add(id(node.body[0].value))

    for node in ast.walk(tree):
        line = getattr(node, 'lineno', 1)
        code = sf.lines[line - 1].strip() if 1 <= line <= len(sf.lines) else ''
        if isinstance(node, ast.Attribute):
            parts = []
            cur = node
            while isinstance(cur, ast.Attribute):
                parts.append(cur.attr)
                cur = cur.value
            if isinstance(cur, ast.Name):
                chain = cur.id + '.' + '.'.join(reversed(parts[1:])) if len(parts) > 1 else cur.id
                if chain in local_mod_aliases:
                    add_py_sym_ref(local_mod_aliases[chain], parts[0], line, code)
                    add_mod_ref(local_mod_aliases[chain], line)
        elif isinstance(node, ast.Call):
            fn = node.func.id if isinstance(node.func, ast.Name) else ''
            attr = node.func.attr if isinstance(node.func, ast.Attribute) else ''
            if fn == 'globals' and bucket in ('live', 'meta'):
                ctx['protected_files'].add(src_path)
            elif (fn == 'vars' and node.args and isinstance(node.args[0], ast.Name)
                  and bucket in ('live', 'meta') and node.args[0].id in local_mod_aliases):
                ctx['protected_files'].update(local_mod_aliases[node.args[0].id])
            elif fn == 'getattr' and len(node.args) >= 2:
                arg = node.args[1]
                if isinstance(arg, ast.Constant) and isinstance(arg.value, str):
                    ctx['str_refs'][bucket, arg.value].append(RefHit(src_path, bucket, line, code=code))
                    if bucket == 'test':
                        ctx['test_idents'].add(arg.value)
                    if isinstance(node.args[0], ast.Name) and node.args[0].id in local_mod_aliases:
                        add_py_sym_ref(local_mod_aliases[node.args[0].id], arg.value, line, code)
                elif bucket in ('live', 'meta') and (pref := _dynamic_prefix_from_ast(arg)):
                    ctx['dyn_prefixes'].add(pref)
            elif (fn == '__import__' or attr == 'import_module') and node.args:
                if isinstance(node.args[0], ast.Constant) and isinstance(node.args[0].value, str):
                    add_mod_ref(_resolve_py_target(node.args[0].value, by_mod, pkg_dir_files, all_paths), line)
                elif bucket in ('live', 'meta') and (pref := _dynamic_prefix_from_ast(node.args[0])):
                    ctx['dyn_prefixes'].add(pref)
        elif isinstance(node, ast.Name) and isinstance(node.ctx, ast.Load):
            name = node.id
            if name in local_sym_aliases:
                targets, orig = local_sym_aliases[name]
                add_py_sym_ref(targets, orig, line, code)
            elif name in local_def_names:
                ctx['py_local_refs'][src_path, name].append(RefHit(src_path, bucket, line, code=code))
            elif name not in imports:
                ctx['py_bare_refs'][bucket, name].append(RefHit(src_path, bucket, line, code=code))
        elif isinstance(node, ast.Constant) and isinstance(node.value, str) and id(node) not in docstrings:
            val = node.value
            toks = IDENT_RE.findall(val)
            for tok in toks:
                ctx['str_refs'][bucket, tok].append(RefHit(src_path, bucket, line, code=code))
            if bucket == 'test':
                ctx['test_idents'].update(toks)
            _record_path_refs(val, src_path, bucket, all_paths, ctx['by_base'], ctx['mod_refs'])
            if bucket in ('live', 'meta'):
                for m in SH_DYN_PREFIX_RE.finditer(val):
                    ctx['dyn_prefixes'].add(m.group(1))
        if bucket == 'test':
            if isinstance(node, ast.Name):
                ctx['test_idents'].add(node.id)
            elif isinstance(node, ast.Attribute):
                ctx['test_idents'].add(node.attr)


def _scan_js_go_refs(sf, bucket, ctx, clean):
    src_path = sf.path
    family = FAMILY[sf.lang]
    if sf.lang in ('javascript', 'typescript'):
        for m in JS_IMPORT_RE.finditer(clean):
            ln = clean.count('\n', 0, m.start()) + 1
            for tp in _resolve_js_import(src_path, m.group(1), ctx['all_paths']):
                if tp != src_path:
                    ctx['mod_refs'][tp].append(RefHit(src_path, bucket, ln))
        if bucket in ('live', 'meta'):
            for rx in (JS_DYN_TEMPLATE_RE, JS_DYN_CONCAT_RE):
                ctx['dyn_prefixes'].update(m.group(1) for m in rx.finditer(clean))
    elif sf.lang == 'go':
        for m in GO_IMPORT_SINGLE_RE.finditer(clean):
            _mark_go_import_dir(m.group(1), src_path, bucket, clean.count('\n', 0, m.start()) + 1, ctx)
        for bm in GO_IMPORT_BLOCK_RE.finditer(clean):
            base_ln = clean.count('\n', 0, bm.start()) + 1
            for lm in GO_IMPORT_LINE_RE.finditer(bm.group(1)):
                _mark_go_import_dir(lm.group(1), src_path, bucket, base_ln + bm.group(1).count('\n', 0, lm.start()), ctx)
    for ln, line in enumerate(clean.splitlines(), 1):
        code = sf.lines[ln - 1].strip() if ln <= len(sf.lines) else ''
        for m in IDENT_RE.finditer(line):
            name = m.group(1)
            ctx['lang_ident_refs'][family, bucket, name].append(RefHit(src_path, bucket, ln, code=code))
            if bucket == 'test':
                ctx['test_idents'].add(name)
        for sm in STR_LITERAL_RE.finditer(line):
            inner = sm.group(0)[1:-1]
            for tok in IDENT_RE.findall(inner):
                ctx['str_refs'][bucket, tok].append(RefHit(src_path, bucket, ln, code=code))
            _record_path_refs(inner, src_path, bucket, ctx['all_paths'], ctx['by_base'], ctx['mod_refs'])


def _mark_go_import_dir(imp_path, src_path, bucket, line, ctx):
    parts = [p for p in imp_path.split('/') if p]
    for n in range(len(parts), 0, -1):
        suffix = '/'.join(parts[-n:])
        if suffix in ctx['go_dirs']:
            for tp in ctx['go_dirs'][suffix]:
                if tp != src_path:
                    ctx['mod_refs'][tp].append(RefHit(src_path, bucket, line))
            return


def _scan_shell_refs(sf, bucket, ctx, raw_clean):
    src_path = sf.path
    for ln, line in raw_clean.items():
        code = sf.lines[ln - 1].strip() if ln <= len(sf.lines) else ''
        _record_path_refs(line, src_path, bucket, ctx['all_paths'], ctx['by_base'], ctx['mod_refs'])
        if bucket in ('live', 'meta'):
            ctx['dyn_prefixes'].update(m.group(1) for m in SH_DYN_PREFIX_RE.finditer(line))
        for m in IDENT_RE.finditer(line):
            name = m.group(1)
            ctx['lang_ident_refs']['shell', bucket, name].append(RefHit(src_path, bucket, ln, code=code))
            if bucket == 'test':
                ctx['test_idents'].add(name)
        for sm in STR_LITERAL_RE.finditer(line):
            for tok in IDENT_RE.findall(sm.group(0)[1:-1]):
                ctx['str_refs'][bucket, tok].append(RefHit(src_path, bucket, ln, code=code))


def _scan_meta_refs(sf, ctx):
    src_path = sf.path
    text = sf.text
    if sf.lang == 'symlink':
        rel = posixpath.normpath(posixpath.join(os.path.dirname(src_path), text.strip()))
        if rel in ctx['all_paths'] and rel != src_path:
            ctx['mod_refs'][rel].append(RefHit(src_path, 'meta', 1))
        _record_path_refs(text.strip(), src_path, 'meta', ctx['all_paths'], ctx['by_base'], ctx['mod_refs'])
        return
    for ln, line in enumerate(sf.lines, 1):
        code = line.strip()
        for m in IDENT_RE.finditer(line):
            ctx['ident_refs']['meta', m.group(1)].append(RefHit(src_path, 'meta', ln, code=code))
        for m in SH_DYN_PREFIX_RE.finditer(line):
            ctx['dyn_prefixes'].add(m.group(1))
    _record_path_refs(text, src_path, 'meta', ctx['all_paths'], ctx['by_base'], ctx['mod_refs'])

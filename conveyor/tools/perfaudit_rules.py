# SPDX-License-Identifier: Apache-2.0
"""Patterns and whole-tree name facts the performance scanner's language parts share (perfaudit_scan.py,
perfaudit_brace.py, perfaudit_shell.py)."""
import ast
import os
import re
from collections import Counter, defaultdict

from leakaudit_graph import _resolve_js_mod, _resolve_py_mod
from ssotaudit_scan import _py_call_name, _py_imports

PY_FUNCS = (ast.FunctionDef, ast.AsyncFunctionDef)
PY_DEFS = (*PY_FUNCS, ast.ClassDef)

SMALL_LIMIT = 8
PAGE_SLICE_RE = re.compile(
    r'(?:\[\s*(?:\d+|start|offset)?\s*:\s*(?:\d+|limit|page_?size|offset\s*\+\s*\w+|min\([^)]+\))\s*\]|'
    r'\.slice\s*\(\s*(?:0|start|offset)\s*,[^)]*\)|\.take\s*\(\s*(?:\d+|limit|page_?size|k|n)\s*\))\s*$',
    re.IGNORECASE,
)
SMALL_VAR_RE = re.compile(r'^(?:dirty_?keys?|pending_?ids?|worklist|small_\w+|fixed_\w+|known_\w+)$', re.IGNORECASE)
REFRESH_NAME_RE = re.compile(
    r'(?:(?:^|_)(?:refresh|poll|tick|watch|reload|render|sync_loop)|(?:Refresh|Poll|Tick|Watch|Reload|Render))(?![a-z])')
STARTUP_NAME_RE = re.compile(r'^(?:main|init|startup|cli|run|boot|bootstrap|App|<module>)$')
STR_NAME_RE = re.compile(r'^(?:line|text|msg|message|s|str|raw|buf|body|content|path|url|name|header|query|sql|cmd)$', re.IGNORECASE)
SQL_VERB_RE = re.compile(r'\b(SELECT|INSERT|UPDATE|DELETE)\b', re.IGNORECASE)
SQL_WRITE_RE = re.compile(r'\b(INSERT|UPDATE|DELETE)\b', re.IGNORECASE)
SQL_LIMIT_RE = re.compile(r'\b(?:LIMIT\s+\S+|FETCH\s+(?:FIRST|NEXT)\s+\S+\s+ROWS?|TOP\s+\(?\d+)', re.IGNORECASE)
SQL_SET_QUERY_RE = re.compile(r'\b(?:IN\s*\(|JOIN\b|ANY\s*\()', re.IGNORECASE)
# A saved revision, position or result. It protects a read only where a test on it decides whether the read runs.
GUARD_RE = re.compile(
    r'mtime|mod_?time|offset|cursor|etag|cache|memo(?!r)|modified|revision|last_?(?:pos|rev|sha)', re.IGNORECASE)
# A comparison of two values that are not literals. A saved time or revision (STAMP_RE) on one side must change in the loop.
STAMP_RE = re.compile(r'mtime|mod_?time|modified|etag|revision|last_?(?:rev|sha)|%Y', re.IGNORECASE)
VALUE = r'[A-Za-z_$][\w$]*(?:\??\.[A-Za-z_$][\w$]*|\((?:[^()]|\([^()]*\))*\)|\[[^\[\]]*\])*'
STAMP_TEST_RE = re.compile(
    rf'({VALUE})\??\s*(?:[!=]==?|[<>]=?|-(?:eq|ne|[gl][te])\b)\s*[+*&(]*({VALUE})|({VALUE})\.(?:Equal|After|Before|Compare)\s*\(\s*({VALUE})\s*\)')
NO_VALUES = frozenset({'nil', 'null', 'undefined', 'None', 'true', 'false', 'True', 'False'})
BACKOFF_RE = re.compile(r'\b(?:sleep|Sleep|setTimeout|backoff|retry|attempt|reconnect)\b', re.IGNORECASE)
FANOUT_CMDS = frozenset({
    'jq', 'sed', 'awk', 'grep', 'egrep', 'fgrep', 'rg', 'stat', 'cat', 'wc', 'head', 'tail',
    'cut', 'tr', 'sort', 'uniq', 'dirname', 'basename', 'sha256sum', 'md5sum', 'git', 'gh',
    'curl', 'python', 'python3', 'node', 'yq', 'sqlite3', 'openssl', 'file', 'readlink', 'realpath',
})
PY_INDEX_TYPES = frozenset({'set', 'frozenset', 'dict', 'defaultdict', 'OrderedDict', 'Counter', 'Set', 'FrozenSet', 'Dict', 'Mapping', 'AbstractSet'})

LITERAL_RE = re.compile(r"""(?:'[^']*'|"[^"]*"|-?\d+(?:\.\d+)?|true|false|null|nil|[A-Z][A-Z0-9_.]*)""")
MODULE_DEF_RES = {
    'js': re.compile(r'^(?:export\s+)?(?:const|let|var)\s+([A-Za-z_$][\w$]*)\s*(?::[^=\n]+)?=\s*'
                     r'(?:(?P<list>\[)(?P<items>[^\]]*)\]|(?P<index>new\s+(?:Set|Map|WeakSet|WeakMap)\b))?', re.MULTILINE),
    'go': re.compile(r'^(?:var|const)\s+([A-Za-z_]\w*)\s*(?:=\s*)?'
                     r'(?:(?P<list>\[\]\w+\{)(?P<items>[^}]*)\}|(?P<index>(?:make\s*\(\s*)?map\[))?', re.MULTILINE),
    'rust': re.compile(r'^(?:pub(?:\([^)]*\))?\s+)?(?:const|static)\s+([A-Z][A-Z0-9_]*)\s*:'
                       r'(?:(?P<index>[^=\n]*(?:HashSet|BTreeSet|HashMap|BTreeMap)\b)|[^=\n]*=\s*(?P<list>&?\[)(?P<items>[^\]]*)\])?', re.MULTILINE),
}
MUTATED = r'\b{}\s*(?:\.(?:append|extend|insert|push|unshift)\b|\+=)'
JS_IMPORT_RE = re.compile(r'\b(?:import|export)\b(\s*(?:type\s+)?(?:[\w$]+\s*,?\s*)?(?:\{[^{}]*\}|\*\s*as\s+[\w$]+)?\s*)\bfrom\s*[\'"]([^\'"]+)|'
                          r'\b(?:const|let|var)\s*(\{[^}]*\}|[\w$]+)\s*=\s*(?:await\s+import|require)\s*\(\s*[\'"]([^\'"]+)')
RUST_PATH_RE = re.compile(r'\b((?:crate|self|super)(?:::\w+)*)::(?:\{([^{}]*)\}|([A-Z][A-Z0-9_]*)\b(?:\s+as\s+(\w+))?)')


def lang_key(lang):
    return 'js' if lang in ('javascript', 'typescript') else lang


def count_literal_list(raw):
    """Return the element count when raw holds only literals and at most SMALL_LIMIT of them, else None."""
    parts = [p.strip() for p in raw.split(',') if p.strip()]
    return len(parts) if len(parts) <= SMALL_LIMIT and all(LITERAL_RE.fullmatch(p) for p in parts) else None


def is_small_py_literal(node):
    return (isinstance(node, (ast.List, ast.Tuple, ast.Set)) and len(node.elts) <= SMALL_LIMIT
            and all(isinstance(e, ast.Constant) for e in node.elts))


def unsaved_stamp(test, given):
    """Whether test compares a file's time or revision with a value that no iteration changes: once the two differ, every
    iteration passes the test. given holds the texts the loop gives each name ([] for a name it changes in another way)."""
    def texts(value):
        held = [given[p] for p in (value[:m.start()] for m in re.finditer(r'[.\[(?]|$', value)) if p in given]
        return [t for part in held for t in part] if held else None

    for m in STAMP_TEST_RE.finditer(test):
        sides = [re.sub(r'\.(?:getTime|valueOf|Unix\w*)\(\)$', '', side) for side in m.groups() if side]
        if NO_VALUES & set(sides) or not any(STAMP_RE.search(t) for side in sides for t in (side, *(texts(side) or ()))):
            continue
        for side, other in (sides, sides[::-1]):
            # A call gives a new value each time. A value read before the loop is safe where the loop saves it in the other side.
            if '(' not in side and texts(side) is None and not any(
                    re.search(rf'(?<![\w$]){re.escape(side)}(?![\w$])', t) for t in texts(other) or ()):
                return True
    return False


def walk_own_stmts(stmts, stop=lambda node: isinstance(node, PY_DEFS)):
    stack = list(reversed(stmts))
    while stack:
        cur = stack.pop()
        if stop(cur):
            continue
        yield cur
        stack.extend(reversed(list(ast.iter_child_nodes(cur))))


def int_constants(nodes):
    """Return {name: value} of the names these nodes bind once, to a whole number (`A, B = 5, 50` too)."""
    stores, values = Counter(), {}
    for node in nodes:
        if isinstance(node, ast.Name) and isinstance(node.ctx, ast.Store):
            stores[node.id] += 1
        if not isinstance(node, (ast.Assign, ast.AnnAssign)):
            continue
        for tgt in node.targets if isinstance(node, ast.Assign) else [node.target]:
            both = isinstance(tgt, ast.Tuple) and isinstance(node.value, ast.Tuple) and len(tgt.elts) == len(node.value.elts)
            for t, val in zip(tgt.elts, node.value.elts) if both else [(tgt, node.value)]:
                if isinstance(t, ast.Name) and isinstance(val, ast.Constant) and type(val.value) is int:
                    values[t.id] = val.value
    return {name: value for name, value in values.items() if stores[name] == 1}


def _module_names(sf, tree, clean):
    """Return (fixed small enums, indexes, whole-number constants with their values, other names) a file defines at its top level."""
    enums, indexes, caps, others = set(), set(), {}, set()
    if sf.lang == 'python':
        caps = int_constants(walk_own_stmts(tree.body))
        for node in tree.body:
            tgt = node.targets[0] if isinstance(node, ast.Assign) and len(node.targets) == 1 else (
                node.target if isinstance(node, ast.AnnAssign) else None)
            if not isinstance(tgt, ast.Name):
                continue
            val = node.value
            if is_small_py_literal(val) and val.elts and not re.search(MUTATED.format(tgt.id), clean):
                enums.add(tgt.id)
            elif isinstance(val, (ast.Set, ast.Dict, ast.DictComp, ast.SetComp)) or (
                    isinstance(val, ast.Call) and _py_call_name(val, {}).split('.')[-1] in PY_INDEX_TYPES):
                indexes.add(tgt.id)
            else:
                others.add(tgt.id)
    elif rx := MODULE_DEF_RES.get(lang_key(sf.lang)):
        for m in rx.finditer(clean):
            name = m.group(1)
            if m.group('list') and count_literal_list(m.group('items')) and not re.search(MUTATED.format(re.escape(name)), clean):
                enums.add(name)
            else:
                (indexes if m.group('index') else others).add(name)
    return dict.fromkeys(enums, True), dict.fromkeys(indexes, True), caps, others


def _module_path(path):
    """The path a module is imported by: no extension, and the folder for a package's own file."""
    stem = os.path.splitext(path)[0]
    return os.path.dirname(stem) if os.path.basename(stem) in ('__init__', 'index') else stem


class TreeFacts:
    """Fixed small enums, indexes and whole-number constants of the whole tree. A file sees its own names, and another
    file's only through an import that leads to that file (in Go, also from the same package)."""

    def __init__(self, files, trees, cleaned):
        self.trees, self.cleaned = trees, cleaned
        self.langs = {sf.path: lang_key(sf.lang) for sf in files}
        self.own = {sf.path: _module_names(sf, trees.get(sf.path), cleaned[sf.path]) for sf in files}
        self.enums, self.indexes = (set().union(*(own[kind] for own in self.own.values())) for kind in (0, 1))
        self.modules, self.packages, self.links = defaultdict(list), defaultdict(list), {}
        for path, lang in self.langs.items():
            self.modules[lang, os.path.basename(_module_path(path))].append(path)
            self.packages[lang, os.path.dirname(path)].append(path)

    def _ending(self, lang, module):
        """The files whose import path ends with module: the import root is not known."""
        return [p for p in self.modules[lang, os.path.basename(module)] if f'/{_module_path(p)}'.endswith(f'/{module}')]

    def _py_links(self, path):
        tree, folder = self.trees[path], os.path.dirname(path)

        def files(module):
            hit = _resolve_py_mod(module, 1, path, self.own) or _resolve_py_mod(module, 0, path, self.own)
            return [hit] if hit else self._ending('python', module.replace('.', '/'))

        for local, full in _py_imports(tree, tuple(p for p in folder.split('/') if p)).items():
            module, _, name = full.rpartition('.')
            if module:
                yield local, name, files(module)
            yield local, None, files(full)
        for node in ast.walk(tree):
            if isinstance(node, ast.Import):
                yield from ((a.name, None, files(a.name)) for a in node.names if not a.asname and '.' in a.name)

    def _js_links(self, path):
        for m in JS_IMPORT_RE.finditer(self.cleaned[path]):
            clause, spec = m.group(1) or m.group(3) or '', m.group(2) or m.group(4)
            if spec.startswith('.'):
                # TypeScript names the built file: './modes.js' can be modes.ts.
                hit = _resolve_js_mod(spec, path, self.own) or _resolve_js_mod(os.path.splitext(spec)[0], path, self.own)
                paths = [hit] if hit else []
            else:
                paths = self._ending('js', os.path.splitext(spec[2:])[0]) if spec.startswith(('@/', '~/')) else []
            if whole := re.search(r'\*\s*as\s+([\w$]+)', clause) or (m.group(3) and re.fullmatch(r'([\w$]+)', clause)):
                yield whole.group(1), None, paths
            for part in ''.join(re.findall(r'\{([^}]*)\}', clause)).split(','):
                if words := re.findall(r'[\w$]+', re.sub(r'^\s*type\s+(?=[\w$])', '', part)):
                    yield words[-1], words[0], paths

    def _rust_links(self, path):
        parts = path.split('/')
        root = '/'.join(parts[:len(parts) - parts[::-1].index('src')]) if 'src' in parts else os.path.dirname(path)
        stem = os.path.splitext(path)[0]
        here = os.path.dirname(path) if os.path.basename(stem) in ('mod', 'lib', 'main') else stem
        for m in RUST_PATH_RE.finditer(self.cleaned[path]):
            base, rest = here, m.group(1).split('::')
            while rest and rest[0] in ('crate', 'self', 'super'):
                word = rest.pop(0)
                base = root if word == 'crate' else os.path.dirname(base) if word == 'super' else base
            target = '/'.join(p for p in (base, *rest) if p)
            ends = ('.rs', '/mod.rs') if rest else ('.rs', '/mod.rs', '/lib.rs', '/main.rs')
            paths = next(([target + end] for end in ends if target + end in self.own), [])
            for part in m.group(2).split(',') if m.group(2) is not None else [f'{m.group(3)} as {m.group(4) or m.group(3)}']:
                if words := re.fullmatch(r'\s*(\w+)(?:\s+as\s+(\w+))?\s*', part):
                    yield words.group(2) or words.group(1), words.group(1), paths

    def _go_links(self, path):
        for other in self.packages['go', os.path.dirname(path)]:
            if other != path:
                yield from ((name, name, [other]) for kind in range(3) for name in self.own[other][kind])

    def _links_of(self, path):
        """The (local name, name in the other file or None for the whole module, its files) of each import that leads to a file."""
        if path not in self.links:
            read = {'python': self._py_links, 'js': self._js_links, 'rust': self._rust_links, 'go': self._go_links}.get(self.langs[path])
            self.links[path] = [link for link in read(path) if link[2]] if read else []
        return self.links[path]

    def _value(self, paths, name, kind, seen=()):
        """What name is in every one of the files, also when they import it themselves; None when one does not define it so."""
        values = []
        for path in paths:
            own = self.own[path]
            value = own[kind].get(name)
            if value is None and path not in seen and not any(name in names for names in own):
                value = next((v for local, inner, files in self._links_of(path) if local == name and inner
                              and (v := self._value(files, inner, kind, (*seen, path))) is not None), None)
            values.append(value)
        return None if None in values else max(values)

    def visible(self, sf):
        """Return (small enums, indexes, whole-number constants) that hold in this file, each {name or module.name: value}."""
        own = self.own[sf.path]
        out, defined = [dict(own[kind]) for kind in range(3)], set().union(*own)
        for local, name, paths in self._links_of(sf.path):
            if local in defined:
                continue
            for kind, names in enumerate(out):
                if name:
                    if (value := self._value(paths, name, kind)) is not None:
                        names[local] = value
                else:
                    for inner in self.own[paths[0]][kind]:
                        if (value := self._value(paths, inner, kind)) is not None:
                            names[f'{local}.{inner}'] = value
        return out

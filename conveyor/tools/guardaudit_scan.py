# SPDX-License-Identifier: Apache-2.0
"""Scan explicit, single-line literal contracts for Guard Conflicts."""
import ast
import hashlib
import json
import re
from collections import Counter, defaultdict

import auditcommon
from ssotaudit_scan import (
    _py_call_name,
    _py_imports,
    mask_clike,
    prepare_files,
    stable_digest,
)

CONFIG = {'.json', '.toml', '.yaml', '.yml', '.html'}
LANGS = {'python', 'javascript', 'typescript', 'shell'} | {ext[1:] for ext in CONFIG}
BLOCKS = 'guard-blocks-feature'
CONTRADICTION = 'guard-contradiction'
JUDGE = {'guard-false-positive', 'guard-breaks-recovery'}

NAME = r'[A-Za-z_]\w*'
STRING = r"""(?:"[^"\\$\n]*\$?"|'[^'\\$\n]*\$?')"""
ASSIGN = rf"""(?<![\w.-])["']?({NAME})["']?\s*[:=]\s*"""
FIELD = re.compile(ASSIGN + rf'({STRING})(?=\s*(?:[,;}})\]]|$))')
LIST = re.compile(ASSIGN + r'\[([^\]]*)\]')
DENY = re.compile(rf'\b(?:if|elif|assert)\s+({NAME})\s+not in\s+[\[{{(]([^\]}})]*)[\]}})]\s*:')
INCLUDES = re.compile(rf'!\s*\[([^\]]*)\]\.includes\(\s*({NAME})\s*\)')
MATCH = re.compile(rf'\b(?:if|elif)\s+not re\.fullmatch\(r?({STRING}),\s*({NAME})\s*\)\s*:')
CAP = re.compile(rf"""(?<![\w.-])["']?({NAME}_(?:MIB|KIB|BYTES|CARDS|MS|SECONDS|UPLOAD_BODY))["']?
                     \s*[:=]\s*(\d{{1,12}})((?:\s*\*\s*1024){{0,2}})(?=\s*(?:[,;}}\#]|$))""",
                 re.IGNORECASE | re.VERBOSE)
ROUTE = re.compile(r"""["']?\b(?:route|page|url)["']?\s*[:=]\s*["'](/[-\w./]*)["']""")
FETCH = re.compile(r"""\bfetch\(\s*["'](/[-\w./]*)["']""")
EXPORT = re.compile(rf'^\s*export\s+({NAME})=({STRING})\s*$')
HEADER = re.compile(r"""["']?\b(required|allowed|expected)?[_-]?(content[-_]type|csp|origin|content-security-policy)
                        ["']?\s*[:=]\s*(""" + STRING + ')', re.IGNORECASE | re.VERBOSE)
PLURALS = {'actions': 'action', 'flags': 'flag', 'tools': 'tool_name', 'origins': 'origin'}


def scan_repo(root, sha, project):
    files, skipped = auditcommon.load_files(root, sha, None, extra_exts=CONFIG)
    return scan(files, project), skipped


def _values(body):
    if re.fullmatch(rf'\s*{STRING}(?:\s*,\s*{STRING})*\s*,?\s*', body):
        return [value[1:-1] for value in re.findall(STRING, body)]
    return []


def _validators(line, scope):
    for name, body in LIST.findall(line):
        if name.lower().startswith('allowed_') and (values := _values(body)):
            key = name[8:].lower()
            yield 'enum', scope + PLURALS.get(key, key), values
    for name, body in DENY.findall(line):
        if values := _values(body):
            yield 'enum', scope + name.lower(), values
    for body, name in INCLUDES.findall(line):
        if values := _values(body):
            yield 'enum', scope + name.lower(), values
    for pattern, name in MATCH.findall(line):
        yield 'regex', scope + name.lower(), pattern[1:-1]


def _facts(line, route='', bindings=None):
    """Yield role, concrete flow key and replay operand. Never infer a key from proximity."""
    routes = ROUTE.findall(line) + FETCH.findall(line)
    if len(routes) > 1:
        return
    scope = routes[0] + ':' if routes else route
    for kind, key, expected in _validators(line, scope):
        if scope or key == 'tool_name':
            yield kind, key, expected
        elif bindings and key in bindings:
            yield kind, bindings[key], expected
    if match := EXPORT.match(line):
        yield 'literal', 'env:' + match[1], match[2][1:-1]
    yield from _fields(line, scope)
    yield from _caps(line, scope if routes else '')
    if scope:
        for required, header, raw in HEADER.findall(line):
            header = header.lower().replace('_', '-')
            if header == 'content-security-policy':
                header = 'csp'
            yield 'header' if required else 'response', scope + header, raw[1:-1]


def _fields(line, scope):
    for name, raw in FIELD.findall(line):
        name = name.lower()
        value = raw[1:-1]
        if scope and name.endswith('_pattern'):
            yield 'regex', scope + name[:-8], value
        elif name == 'matcher' and re.fullmatch(r'\w+(?:\|\w+)*', value):
            for tool in value.split('|'):
                yield 'literal', scope + 'tool_name', tool
        elif scope:
            yield 'literal', scope + name, value


def _caps(line, scope):
    for name, number, factors in CAP.findall(line):
        name = name.lower()
        amount = int(number) * 1024 ** factors.count('*')
        if name.endswith('_upload_body'):
            if not factors:
                continue
            # The upload body and file viewer share the prefix before their role.
            yield 'cap', scope + name.removesuffix('_upload_body') + '_file_bytes', amount
            continue
        limit = name.startswith('max_') or '_max_' in name
        key = name.removeprefix('max_').replace('_max_', '_')
        yield 'cap' if limit else 'amount', scope + key, amount


def _conflicts(kind, key, expected, producers):
    field = key.rsplit(':', 1)[-1]
    if field == 'auth_method' or (field == 'lane' and expected == ['read-only']):
        return
    if kind == 'regex':
        # Only a single repeated class. Never run a general repository expression.
        if not re.fullmatch(r'\^?\[-?(?:a-z|A-Z|0-9|[a-zA-Z0-9_./]){1,64}-?\][+*]\$?', expected):
            return
        pattern = re.compile(expected)
    conflicts = []
    for value, site in producers:
        if kind == 'enum' and value in expected:
            continue
        if kind == 'regex' and (len(value) > 512 or '..' in value.split('/') or pattern.fullmatch(value)):
            continue
        if kind == 'cap' and value <= expected:
            continue
        if kind == 'header' and value == expected:
            continue
        conflicts.append({'caller': site, 'actual': value})
    return conflicts


def dossier(project, detector, site, symbol, ordinal, witness=None):
    if detector not in JUDGE and detector not in (BLOCKS, CONTRADICTION):
        raise ValueError(f'unknown detector {detector}')
    verifiable = detector not in JUDGE
    if verifiable != bool(witness):
        raise ValueError(f'{detector}: inconsistent witness')
    digest = stable_digest([project, detector, site['path'], symbol, ordinal])
    item = dict(site, id=f'{detector}:{digest}', detector=detector, symbol=symbol,
                ordinal=ordinal, verifiable=verifiable)
    if witness:
        item['witness'] = witness
    evidence = json.dumps([site['code'], witness], sort_keys=True, separators=(',', ':'))
    item['evidenceFingerprint'] = hashlib.sha256(evidence.encode()).hexdigest()
    return item


def _string(node):
    return node.value if isinstance(node, ast.Constant) and isinstance(node.value, str) else None


def _handler_route(fn):
    paths = [_string(d.args[0]) for d in fn.decorator_list
             if isinstance(d, ast.Call) and d.args and isinstance(d.func, ast.Attribute)
             and d.func.attr in ('route', 'get', 'post', 'put', 'delete')]
    return paths[0] + ':' if len(paths) == 1 and paths[0] and paths[0].startswith('/') else ''


def _bind_env(node, imports, bindings):
    value = node.value
    for target in node.targets:
        if isinstance(target, ast.Name):
            bindings.pop(target.id, None)
            if (isinstance(value, ast.Call) and value.args
                    and _py_call_name(value, imports) in ('os.getenv', 'os.environ.get')
                    and (env := _string(value.args[0]))):
                bindings[target.id] = 'env:' + env


def _arguments(node, name, module, functions):
    if '.' not in name:
        name = module + '.' + name
    elif name not in functions:
        name = module.rpartition('.')[0] + '.' + name
    fn = functions.get(name)
    if not fn:
        return
    for arg, value in zip(fn.args.args, node.args):
        if isinstance(value, ast.Starred):
            break
        if (literal := _string(value)) is not None:
            yield name + ':' + arg.arg, literal
    for kw in node.keywords:
        if kw.arg and (literal := _string(kw.value)) is not None:
            yield name + ':' + kw.arg, literal


def _branch_route(node):
    if isinstance(node, ast.If):
        test = node.test
        if (isinstance(test, ast.Compare) and len(test.ops) == 1 and isinstance(test.ops[0], ast.Eq)
                and isinstance(test.left, ast.Name) and test.left.id in ('path', 'route', 'url')
                and (path := _string(test.comparators[0])) and path.startswith('/')):
            return path + ':'
    return ''


def _python_flows(tree, module, functions):
    """Bind a guard to its handler, environment read or direct function argument."""
    imports = _py_imports(tree, module.split('.')[:-1])
    contexts = {}
    calls = defaultdict(list)

    def visit(node, route, bindings):
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
            route = _handler_route(node)
            bindings = {}
            if functions.get(module + '.' + node.name) is node:
                bindings = {arg.arg: f'{module}.{node.name}:{arg.arg}'
                            for arg in node.args.args + node.args.kwonlyargs}
        if isinstance(node, ast.stmt):
            contexts[node.lineno] = route, bindings.copy()
        if isinstance(node, ast.Assign):
            _bind_env(node, imports, bindings)
        if isinstance(node, ast.Call):
            calls[node.lineno].extend(_arguments(node, _py_call_name(node, imports), module, functions))
        branch_route = _branch_route(node)
        branch = bindings.copy() if branch_route else bindings
        for child in ast.iter_child_nodes(node):
            if branch_route and child in node.body:
                visit(child, branch_route, branch)
            else:
                visit(child, route, bindings)

    visit(tree, '', {})
    return contexts, calls


def _sites(files):
    files = sorted((sf for sf in files if sf.production and sf.lang in LANGS), key=lambda f: f.path)
    prepared, errors = prepare_files(sf for sf in files if sf.lang == 'python')
    if errors:
        raise ValueError(f'Guard Conflicts: could not parse {errors} Python files')
    trees = {pf.sf.path: pf.py_tree for pf in prepared}
    functions = {path[:-3].replace('/', '.') + '.' + fn.name: fn
                 for path, tree in trees.items() for fn in tree.body
                 if isinstance(fn, (ast.FunctionDef, ast.AsyncFunctionDef)) and not fn.args.posonlyargs}
    for sf in files:
        contexts, calls = {}, {}
        if sf.lang == 'python':
            contexts, calls = _python_flows(trees[sf.path], sf.path[:-3].replace('/', '.'), functions)
        lines = sf.lines
        if sf.lang in ('javascript', 'typescript'):
            lines = mask_clike(sf.text, keep_strings=True).splitlines()
        for n, line in enumerate(lines, 1):
            if auditcommon.COMMENT_START.match(line):
                continue
            site = {'path': sf.path, 'line': n, 'code': sf.lines[n - 1].strip()}
            for key, value in calls.get(n, ()):
                yield 'literal', key, value, site
            for kind, key, value in _facts(line, *contexts.get(n, ())):
                yield kind, key, value, site


def contracts(files):
    producers = defaultdict(list)
    guards = []
    ordinals = Counter()
    for kind, key, value, site in _sites(files):
        if kind in ('literal', 'amount', 'response'):
            producers[kind, key].append((value, site))
            continue
        if kind == 'cap':
            producers['amount', key].append((value, site))
        detector = CONTRADICTION if kind in ('cap', 'header') else BLOCKS
        identity = detector, site['path'], key
        ordinals[identity] += 1
        guards.append((kind, key, value, site, detector, ordinals[identity]))
    for kind, key, expected, site, detector, ordinal in guards:
        role = {'cap': 'amount', 'header': 'response'}.get(kind, 'literal')
        yield kind, key, expected, site, detector, ordinal, producers[role, key]


def scan(files, project):
    results = []
    for kind, key, expected, site, detector, ordinal, bucket in contracts(files):
        conflicts = _conflicts(kind, key, expected, bucket)
        if conflicts:
            witness = {'kind': kind, 'key': key, 'expected': expected, 'conflicts': conflicts}
            results.append(dossier(project, detector, site, key, ordinal, witness))
    return sorted(results, key=lambda item: -len(item['witness']['conflicts']))

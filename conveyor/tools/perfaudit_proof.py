# SPDX-License-Identifier: Apache-2.0
"""Says whether the plain text of the new code proves that the repeated work of a performance finding is gone.

The scan of a fixed site finds nothing, and it also finds nothing when the same work runs through an alias, a bound method,
a lambda or a wrapper. So this check has a list of the calls it knows, and does not look for the ways to hide a call. A call
that is not in the list is no proof, and perfaudit.py then gives Could not verify.
"""
import ast
import keyword
import re
from difflib import SequenceMatcher

from concurrencyaudit_scan import _nonpy_scopes, _py_scopes
from leakaudit_graph import _resolve_py_mod
from perfaudit_brace import CLOSERS
from perfaudit_rules import SQL_LIMIT_RE, lang_key
from ssotaudit_scan import BRACE_LANGS, CLIKE_SCAN, prepare_files

LOOPS = (ast.For, ast.AsyncFor, ast.While)
COMPREHENSIONS = (ast.ListComp, ast.SetComp, ast.DictComp, ast.GeneratorExp)
DEFS = (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef)
# Plain calls that cost the same for each item, whatever the size of the input.
ITEM_CALLS = frozenset({'len', 'str', 'int', 'bool', 'range', 'enumerate', 'zip', 'isinstance'})
# Plain calls and methods that read their input once.
ONCE_CALLS = ITEM_CALLS | {'set', 'dict', 'list', 'tuple', 'frozenset', 'sorted', 'sum', 'min', 'max', 'open', 'Set', 'Map'}
ONCE_METHODS = frozenset({'execute', 'executemany', 'fetchall', 'fetchone', 'fetchmany', 'commit', 'batch', 'join', 'extend', 'update',
                          'append', 'add', 'push', 'items', 'keys', 'values', 'get', 'close', 'Close'})
# Methods that cost the same for each item on a list, set or map that the same code makes.
CONTAINER_METHODS = frozenset({'append', 'push', 'add', 'has', 'get', 'set', 'setdefault'})
# These detectors find work that needs no loop, so the call of the site is no proof outside a loop either.
NO_LOOP = frozenset({'late-limit', 'eager-startup'})
WORD_RE = re.compile(r'[^\W\d]\w*')
LOOP_RE = re.compile(r'\b(?:for|while|until|loop|do)\b')
CALL_RE = re.compile(r'([\w.:?]*[.:?])?(\w+)(!?)[ \t]*\(')
# A function in the code, a call of a result, a tagged template, or a call in the text of a template.
CLOSURE_RE = re.compile(r'=>|\b(?:function|func|fn)\b|[)\]][ \t]*\(|\w`')
TEMPLATE_CALL_RE = re.compile(r'\$\{[^}]*\(')
COPY_RE = re.compile(r'\.\.\.|(?<!\+)\+(?!\+)|\[[^\]\n]*:[^\]\n]*\]')
MADE_RE = re.compile(r'\b(?:const|let|var)\s+(\w+)[ \t]*(?::[^=\n]+)?=[ \t]*(?:new\s+(?:Set|Map)\([^()\n]*\)|\[\]|\{\})[ \t]*;?[ \t]*$', re.MULTILINE)
# The literals that CLIKE_SCAN does not know: a regex, a raw string, a string over many lines, and the quote of a lifetime.
LITERALS = {
    'js': r'(?:(?<=[=(,:;!&|?{\[>\n])|(?<=\breturn))[ \t]*/(?![/*])(?:\\.|\[(?:\\.|[^\]\\\n])*\]|[^/\\\n\[])+/[a-z]*',
    'go': r'`[^`]*`',
    'rust': r'''\bb?r(#*)"[\s\S]*?"\1|"(?:\\[\s\S]|[^"\\])*"|'(?=[A-Za-z_]\w*\b(?!'))''',
}
# An operator with no value after it. A second + or -, a ::* and the dots of a range or of a rest argument need none.
DANGLING_RE = re.compile(r'(?:=>|(?<!\+)\+|(?<!-)-|(?<!:)\*|(?<![.\d])\.|[=/%<&|^])\s*(?=[;,)\]}]|\Z)')
# The start of a Rust macro's rules or input. The tokens in it are free, so an operator there can stand alone: $($x),* or (+).
RUST_MACRO_RE = re.compile(r'(?:\bmacro_rules!\s*\w+|\w!)\s*[(\[{]')
BRACE_WORDS = frozenset({'if', 'for', 'while', 'switch', 'catch', 'match', 'return', 'await', 'typeof', 'range', 'in', 'of'})
# A command that runs other code for its input, or a command whose name is in a variable.
SHELL_RUN_RE = re.compile(r'\b(?:xargs|parallel|find|eval|source|exec|env|bash|sh)\b|\.(?:sh|py|js|mjs)\b|(?:^|[;|&(])\s*"?\$[\w{]', re.MULTILINE)


def unproven(target, text, beside, sites, old_files, new_files):
    """Why the new code does not prove the fix of the target, or None.

    text is the text of the target's site, beside has the sites of the same detector that its symbol has now, and sites the
    (path, symbol) of each site of the detector."""
    sf = new_files[target['path']]
    if beside and sf.lang != 'python':
        return f'{target["symbol"]} has another site of the same type at {sf.path}:{beside[0]["line"]}, which can have its input'
    if sf.lang == 'sql':
        return None
    if sf.lang == 'python':
        return _PyProof(target, beside, sites, old_files, new_files).miss()
    return _text_miss(target, text, old_files, new_files)


# Python: the syntax tree gives each call and the loop around it


def _is_block(node):
    return isinstance(node, (*LOOPS, ast.If, ast.With, ast.AsyncWith, ast.Try))


def _own_parts(node):
    """The code of a statement without the statements in it."""
    if not _is_block(node):
        return [node]
    return [getattr(node, part) for part in ('test', 'iter') if hasattr(node, part)] + getattr(node, 'items', [])


def _units(body, module=False):
    """Each statement as (node, its text, its lines). A block gives its header and then its statements. A definition in a
    module does no work until a call, so it is no statement of the module."""
    out = []
    for node in body:
        if module and isinstance(node, DEFS):
            continue
        shown = ast.unparse(node)
        if not _is_block(node):
            out.append((node, shown, range(node.lineno, node.end_lineno + 1)))
            continue
        out.append((node, shown.split('\n')[0], range(node.lineno, max(node.body[0].lineno, node.lineno + 1))))
        for part in ('body', 'handlers', 'orelse', 'finalbody'):
            for child in getattr(node, part, ()):
                out += _units(child.body if isinstance(child, ast.ExceptHandler) else [child], module)
    return out


def _words(text):
    return set(WORD_RE.findall(text)) - set(keyword.kwlist)


def _touched(old, new, span):
    """The numbers of the new statements that the change can reach.

    It reaches each statement that it writes, each one that is left of the target's loop (the lines in span), and each one
    that shares a name with those. A name that the old loop also has gives no new input to the code around the loop."""
    own = set().union(*(_words(text) for _, text, lines in old if lines.start in span))
    reached, names = set(), set()
    for op, a, b, c, d in SequenceMatcher(None, [u[1] for u in old], [u[1] for u in new], autojunk=False).get_opcodes():
        if op == 'equal':
            reached |= {c + i - a for i in range(a, b) if old[i][2].start in span}
        else:
            reached |= set(range(c, d))
            names = names.union(*(_words(u[1]) for u in old[a:b] + new[c:d]))
    names -= own
    grown = True
    while grown:
        grown = {i for i, u in enumerate(new) if i not in reached and names & _words(u[1])}
        reached |= grown
        names = names.union(*(_words(new[i][1]) for i in grown)) - own
    return reached


def _containers(nodes, params):
    """The names that the code only ever binds to a new list, set or dict, each with its kind."""
    made, stores = {}, [n.id for n in nodes if isinstance(n, ast.Name) and isinstance(n.ctx, ast.Store)]
    for node in nodes:
        targets = node.targets if isinstance(node, ast.Assign) else [node.target] if isinstance(node, ast.AnnAssign) else []
        if len(targets) != 1 or not isinstance(targets[0], ast.Name):
            continue
        value = node.value
        name = value.func.id if isinstance(value, ast.Call) and isinstance(value.func, ast.Name) else ''
        if isinstance(value, (ast.Set, ast.Dict, ast.SetComp, ast.DictComp)) or name in ('set', 'dict', 'frozenset'):
            made.setdefault(targets[0].id, []).append('hash')
        elif isinstance(value, (ast.List, ast.ListComp)) or name == 'list':
            made.setdefault(targets[0].id, []).append('list')
    return {name: kinds[0] for name, kinds in made.items()
            if len(set(kinds)) == 1 and len(kinds) == stores.count(name) and name not in params}


def _params(node):
    return {a.arg for a in ast.walk(node.args) if isinstance(a, ast.arg)} if hasattr(node, 'args') else set()


class _PyFiles:
    """The parsed Python files of a commit, with the functions that a plain call in one of them runs."""

    def __init__(self, files):
        prepared, _ = prepare_files([sf for sf in files.values() if sf.production and sf.lang == 'python'])
        self.trees = {pf.sf.path: pf.py_tree for pf in prepared}
        self.nodes, self.named, self.info = {}, {}, {}
        for pf in prepared:
            self.nodes[pf.sf.path, '<module>'] = [pf.py_tree]
            for symbol, _, _, _, node in _py_scopes(pf.sf, pf.py_tree):
                key = pf.sf.path, symbol
                self.nodes.setdefault(key, []).append(node)
                self.named.setdefault(node.name, []).append(key)

    def node(self, key):
        """The one definition of the symbol, or None."""
        found = self.nodes.get(key, [])
        return found[0] if len(found) == 1 else None

    def names(self, path):
        """What the names of a file mean: those with a value set in the file, its top functions, and its imports."""
        if path not in self.info:
            nodes = list(ast.walk(self.trees[path]))
            bound = {n.id for n in nodes if isinstance(n, ast.Name) and isinstance(n.ctx, ast.Store)}
            bound |= {n.attr for n in nodes if isinstance(n, ast.Attribute) and isinstance(n.ctx, ast.Store)}
            bound |= {n.arg for n in nodes if isinstance(n, ast.arg)}
            top = {n.name for n in self.trees[path].body if isinstance(n, DEFS[:2])}
            imports = {}
            for node in nodes:
                if isinstance(node, (ast.Import, ast.ImportFrom)):
                    for a in node.names:
                        where = (_resolve_py_mod(node.module, node.level, path, self.trees)
                                 if isinstance(node, ast.ImportFrom) else None)
                        imports[a.asname or a.name] = where, a.name
            self.info[path] = bound, top, imports
        return self.info[path]

    def resolve(self, name, path):
        """The function that a plain call of the name runs, or None when the text does not say it."""
        bound, top, imports = self.names(path)
        if name in bound:
            return None
        key = (path, name) if name in top and name not in imports else imports.get(name, (None, name))
        return key if key[0] and key[1] in self.names(key[0])[1] and self.node(key) else None


class _PyProof:
    def __init__(self, target, beside, sites, old_files, new_files):
        self.target, self.beside, self.sites = target, beside, sites
        self.detector = target['detector']
        self.key = target['path'], target['symbol']
        self.old, self.new = _PyFiles(old_files), _PyFiles(new_files)
        self.costly, self.todo = set(), []

    def miss(self):
        path, symbol = self.key
        old, new = self.old.node(self.key), self.new.node(self.key)
        if old is None or new is None:
            return f'{symbol} has more than one definition in {path}'
        module = symbol == '<module>'
        before, after = _units(old.body, module), _units(new.body, module)
        span = self._loop_lines(old)
        site = range(self.target['line'], self.target['endLine'] + 1)
        self.costly = {_call_name(n) for n in ast.walk(old) if isinstance(n, ast.Call) and n.lineno in site} - {''}
        reached = _touched(before, after, span)
        for c in self.beside:
            lines = {c['line'], *([c['context']['line']] if c['context'] else [])}
            if any(lines & set(after[i][2]) for i in reached):
                return f'other code of {symbol} changed too, so the site at {path}:{c["line"]} can have its input'
        if not module and [ast.unparse(n) for n in (old.args, *old.decorator_list)] != [ast.unparse(n) for n in (new.args, *new.decorator_list)]:
            return f'the parameters or decorators of {symbol} changed, so a caller can do the same work'
        whole = 0 if self.target['context'] and self.detector not in NO_LOOP else 1
        why = self._check(self.key, whole, {id(after[i][0]) for i in reached})
        if why:
            return why
        # A statement that the change does not reach can still call a function that the change wrote.
        rest = [part for i, (node, _, _) in enumerate(after) if i not in reached for part in _own_parts(node)]
        self.todo += [(key, 1, (self.key,)) for key in self._changed_calls(rest, path)]
        seen = set()
        while self.todo:
            key, loops, trail = self.todo.pop()
            if key in trail:
                return f'{symbol} can now give its work to {key[1]} in {key[0]}, which calls itself'
            if (key, loops) in seen:
                continue
            seen.add((key, loops))
            node = self.new.node(key)
            if key in self.sites or node is None or node.decorator_list or self._check(key, loops, None, trail):
                return f'{symbol} can now give its work to {key[1]} in {key[0]}'
        return None

    def _loop_lines(self, node):
        """The lines of the target's loop in the old code, or of its site when it has none."""
        context, first = self.target['context'], self.target['line']
        if context:
            loops = [n for n in ast.walk(node) if isinstance(n, LOOPS) and n.lineno == context['line'] and first <= n.end_lineno]
            if loops:
                return range(loops[0].lineno, loops[0].end_lineno + 1)
        units = [lines for _, _, lines in _units(node.body, self.key[1] == '<module>') if first in lines]
        return units[0] if units else range(first, self.target['endLine'] + 1)

    def _changed_calls(self, nodes, path):
        """The functions that the change wrote, of those that the code calls or that these call."""
        out, seen, todo = [], {self.key}, [(n, path) for n in nodes]
        while todo:
            node, where = todo.pop()
            for call in ast.walk(node):
                name = _call_name(call) if isinstance(call, ast.Call) else ''
                if not name:
                    continue
                keys = [self.new.resolve(name, where)] if isinstance(call.func, ast.Name) else [k for k in self.new.named.get(name, []) if k[0] == where]
                for key in keys:
                    if not key or key in seen:
                        continue
                    seen.add(key)
                    now, was = self.new.nodes[key], self.old.nodes.get(key, [])
                    if [ast.unparse(n) for n in now] != [ast.unparse(n) for n in was]:
                        out.append(key)
                    todo += [(n, key[0]) for n in now]
        return out

    def _check(self, key, loops, only=None, trail=()):
        """Why a function, or only the statements with an id in only, has code that the check does not know. Each function
        that the code calls goes to todo."""
        node = self.new.node(key)
        nodes = [n for stmt in node.body if key[1] != '<module>' or not isinstance(stmt, DEFS) for n in ast.walk(stmt)]
        made = _containers(nodes, _params(node))
        where = f'in {key[1]}, so the same work can still run'

        def expr(node, depth, once=False):
            """Check an expression that runs in so many loops. once: a query with a LIMIT."""
            if node is None:
                return None
            if isinstance(node, (ast.Lambda, *DEFS)):
                return f'line {node.lineno} has a function {where}'
            if isinstance(node, COMPREHENSIONS):
                first, *more = node.generators
                parts = [node.key, node.value] if isinstance(node, ast.DictComp) else [node.elt]
                return (nested(node, depth + len(more)) or expr(first.iter, depth, once)
                        or any_miss([*parts, *first.ifs], depth + 1))
            if isinstance(node, LOOPS):
                return f'the check cannot follow the loop at line {node.lineno} {where}'
            if isinstance(node, ast.Call):
                why = call(node, 0 if once else depth)
                if why:
                    return why
            if depth and self.detector == 'quadratic-lookup' and isinstance(node, ast.Compare):
                for op, side in zip(node.ops, node.comparators):
                    if isinstance(op, (ast.In, ast.NotIn)) and not (isinstance(side, ast.Name) and made.get(side.id) == 'hash'):
                        return f'line {node.lineno} has a lookup in a loop {where}'
            if depth and self.detector == 'growing-copy' and (
                    isinstance(node, (ast.Starred, ast.Slice, ast.JoinedStr)) or isinstance(node, ast.Dict) and None in node.keys
                    or isinstance(node, ast.BinOp) and isinstance(node.op, ast.Add)):
                return f'the code can still make a copy in a loop {where}'
            return any_miss(ast.iter_child_nodes(node), depth, once)

        def any_miss(nodes, depth, once=False):
            return next((why for n in nodes for why in [expr(n, depth, once)] if why), None)

        def nested(node, depth):
            return f'line {node.lineno} has a loop in a loop {where}' if depth else None

        def call(node, depth):
            name, plain = _call_name(node), isinstance(node.func, ast.Name)
            miss = f'the check cannot follow the call {ast.unparse(node.func)}() at line {node.lineno} {where}'
            if not name or any(k.arg == 'key' for k in node.keywords):
                return miss
            bound, _, imports = self.new.names(key[0])
            if plain:
                found = self.new.resolve(name, key[0])
                if found:
                    self.todo.append((found, 1 if depth else 0, (*trail, key)))
                    return None
                known = ITEM_CALLS if depth else ONCE_CALLS | self.costly
                return None if name in known and name not in bound and (name not in imports or name in self.costly) else miss
            owner = node.func.value
            if isinstance(owner, ast.Name) and owner.id in made and name in CONTAINER_METHODS:
                return None
            if depth or name in bound or name not in ONCE_METHODS | self.costly:
                return miss
            # An object of the project can have a method with this name.
            self.todo += [(k, 0, (*trail, key)) for k in self.new.named.get(name, [])]
            return None

        def block(body, depth):
            for stmt in body:
                if key[1] == '<module>' and isinstance(stmt, DEFS):
                    continue
                checked = only is None or id(stmt) in only
                inside = depth
                why = None
                if isinstance(stmt, LOOPS):
                    inside = depth + 1
                    if checked:
                        why = nested(stmt, depth) or (expr(stmt.test, inside) if isinstance(stmt, ast.While)
                                                      else expr(stmt.iter, depth))
                elif isinstance(stmt, ast.If):
                    why = expr(stmt.test, depth) if checked else None
                elif isinstance(stmt, (ast.With, ast.AsyncWith)):
                    why = any_miss([i.context_expr for i in stmt.items], depth) if checked else None
                elif not isinstance(stmt, ast.Try) and checked:
                    once = self.detector == 'late-limit' and any(
                        isinstance(n, ast.Constant) and isinstance(n.value, str) and SQL_LIMIT_RE.search(n.value) for n in ast.walk(stmt))
                    if depth and self.detector == 'growing-copy' and isinstance(stmt, ast.AugAssign):
                        why = f'the code can still make a copy in a loop {where}'
                    why = why or expr(stmt, depth, once)
                if why:
                    return why
                for part, times in (('body', inside), ('orelse', depth), ('finalbody', depth)):
                    if _is_block(stmt) and (why := block(getattr(stmt, part, []), times)):
                        return why
                for handler in getattr(stmt, 'handlers', []):
                    if why := expr(handler.type, depth) or block(handler.body, depth):
                        return why
            return None

        return block(node.body, loops)


def _call_name(node):
    """The name that a call gives, without its object, or '' for the call of a result."""
    return node.func.id if isinstance(node.func, ast.Name) else node.func.attr if isinstance(node.func, ast.Attribute) else ''


# Other languages: no syntax tree, so all of the symbol must have only calls that the check knows


def syntax_miss(sf):
    """Why a file in JavaScript, TypeScript, Go or Rust does not parse, or None. This is no parser: it finds brackets that do
    not pair and, outside a Rust macro, operators with no value after them."""
    literal = LITERALS.get(lang_key(sf.lang))
    if literal is None:
        return None

    def blank(m):
        return ('' if m[0].startswith(('//', '/*')) else '0') + '\n' * m[0].count('\n')

    code = re.sub(f'{literal}|{CLIKE_SCAN.pattern}', blank, sf.text)
    starts = {m.end() - 1 for m in RUST_MACRO_RE.finditer(code)} if sf.lang == 'rust' else ()
    unpaired, opened, macros = None, [], []
    for m in re.finditer(r'[()\[\]{}]', code):
        if m[0] not in CLOSERS:
            opened.append(m)
        elif opened and opened[-1][0] == CLOSERS[m[0]]:
            start = opened.pop().start()
            if start in starts:
                macros.append((start, m.start()))
        else:
            unpaired = opened[-1] if opened else m
            break
    dangling = (m for m in DANGLING_RE.finditer(code) if not any(a < m.start() < b for a, b in macros))
    bad = next(dangling, None) or unpaired or (opened[-1] if opened else None)
    if bad is None:
        return None
    line = code.count('\n', 0, bad.start()) + 1
    return f'{sf.path} has a parse error at line {line}'


def _body(sf, symbol):
    """The header and the lines after it of the one definition of a symbol, each with the text of its strings blank in the
    brace languages, and the lines with their strings; or None."""
    prepared, _ = prepare_files([sf])
    if not prepared:
        return None
    lines, shown = prepared[0].masked_text.split('\n'), prepared[0].cleaned_text.split('\n')
    spans = [(first, last) for name, first, last, *_ in _nonpy_scopes(sf, shown, lines) if name == symbol]
    if sf.lang == 'shell':
        # Both prepared texts of shell have blank strings, and a string can hold a command.
        shown = sf.lines
    if symbol == '<module>':
        return '', '\n'.join(lines), '\n'.join(shown)
    if len(spans) != 1:
        return None
    first, last = spans[0]
    text, raw = '\n'.join(lines[first - 1:last]), '\n'.join(shown[first - 1:last])
    cut = text.find('{') + 1
    return text[:cut], text[cut:], raw[raw.find('{') + 1:]


def _function_names(files, langs):
    """The functions of the files as {name: (path, symbol)}."""
    out = {}
    prepared, _ = prepare_files([sf for sf in files.values() if sf.production and sf.lang in langs])
    for pf in prepared:
        for symbol, *_ in _nonpy_scopes(pf.sf, pf.cleaned_text.split('\n'), pf.masked_text.split('\n')):
            out.setdefault(symbol.rpartition('.')[2], (pf.sf.path, symbol))
    return out


def _text_miss(target, text, old_files, new_files):
    path, symbol = target['path'], target['symbol']
    sf = new_files[path]
    old, new = _body(old_files[path], symbol), _body(sf, symbol)
    if old is None or new is None:
        return f'{symbol} has no single definition in {path}'
    if old[0] != new[0]:
        return f'the parameters of {symbol} changed, so a caller can do the same work'
    whole = not target['context'] or target['detector'] in NO_LOOP
    check = _shell_miss if sf.lang == 'shell' else _brace_miss
    named = _function_names(new_files, {'shell'} if sf.lang == 'shell' else BRACE_LANGS)
    return check(target, text, whole, new[1], new[2], named)


def _shell_miss(target, text, whole, code, shown, named):
    """In shell each word can be a command, also one in a string."""
    where = f'in {target["symbol"]}, so the same work can still run'
    words = set(WORD_RE.findall(shown))
    for name in sorted(words & set(named)):
        path, symbol = named[name]
        return f'{target["symbol"]} can now give its work to {symbol} in {path}'
    if LOOP_RE.search(code):
        return f'the check cannot follow a loop {where}'
    if SHELL_RUN_RE.search(shown):
        return f'the check cannot follow a command {where}'
    if whole and words & set(re.findall(r'(?<![$\w{])[A-Za-z_]\w*', text)):
        return f'a command of the site is still {where}'
    return None


def _brace_miss(target, text, whole, code, shown, named):
    where = f'in {target["symbol"]}, so the same work can still run'
    if CLOSURE_RE.search(code) or TEMPLATE_CALL_RE.search(shown):
        return f'the check cannot follow a function {where}'
    loops = [m.start() for m in LOOP_RE.finditer(code)]
    if len(loops) > 1 or whole and loops:
        return f'the check cannot follow more than one loop {where}'
    start = 0 if whole else loops[0] if loops else len(code)
    if target['detector'] == 'growing-copy' and COPY_RE.search(code, start):
        return f'the code can still make a copy in a loop {where}'
    made = {n for n in MADE_RE.findall(code) if len(re.findall(rf'\b{n}\b[^=\n]*=(?![=>])', code)) == 1}
    costly = {name for _, name, _ in CALL_RE.findall(text)}
    for m in CALL_RE.finditer(code):
        owner, name, macro = m.groups()
        if not owner and name in BRACE_WORDS:
            continue
        if owner and owner[:-1] in made and name in CONTAINER_METHODS:
            continue
        known = (ITEM_CALLS if not owner else ()) if m.start() >= start else (ONCE_METHODS if owner else ONCE_CALLS) | costly
        if macro or name not in known or name in named or re.search(rf'\b{re.escape(name)}\s*:?=(?!=)', code):
            return f'the check cannot follow the call {name}() {where}'
    return None

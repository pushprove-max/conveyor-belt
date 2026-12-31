# SPDX-License-Identifier: Apache-2.0
"""Route normalization, mount/proxy prefix resolution, and HTTP/WS route & payload drift detectors.

Split out of conveyor/tools/contractaudit_scan.py to keep both modules under the repository file-size limit.
"""
import ast
import itertools
import os
import re
import sys
from collections import defaultdict

HERE = os.path.dirname(os.path.abspath(__file__))
if HERE not in sys.path:
    sys.path.insert(0, HERE)
from ssotaudit_scan import (
    _find_brace_end,
    _py_call_name,
    evidence_digest,
    stable_digest,
)

MAX_ALT_EXPANSIONS = 32
HTTP_METHODS = frozenset({'GET', 'POST', 'PUT', 'PATCH', 'DELETE', 'HEAD', 'OPTIONS', 'WS', 'ALL'})
PROXY_ORIGIN_RE = re.compile(r'^(?:https?|wss?)://(?:localhost|127\.0\.0\.1|\[::1\]|0\.0\.0\.0)(?::\d+)?', re.IGNORECASE)
EXT_ORIGIN_RE = re.compile(r'^(?:https?|wss?)://', re.IGNORECASE)
PARAM_RE = re.compile(r'\$\{[^}]+\}|<[^>]+>|\{[^}]*\}|:[A-Za-z_][A-Za-z0-9_]*')
SAFE_PARAM_GROUP_RE = re.compile(r'\((?:\?(?:P<[^>]+>|:))?(?:\[\^/\]\+|\\d\+|\\w\+|\[[0-9a-zA-Z_-]+\]\+|\.\+)\)')
ALT_GROUP_RE = re.compile(r'\((?:\?:)?([^()]+)\)')
OPEN_SHAPE_JS_RE = re.compile(r'\.\.\.[A-Za-z_$]|\bObject\.assign\s*\(|\bgetattr\s*\(|\[[^\]]*[A-Za-z_$][^\]]*\]\s*:')
JS_BUILTIN_PROPS = frozenset({
    'length', 'map', 'filter', 'forEach', 'then', 'catch', 'finally', 'ok', 'status', 'statusText',
    'headers', 'json', 'text', 'blob', 'arrayBuffer', 'clone', 'toString', 'valueOf',
    'hasOwnProperty', 'keys', 'values', 'entries', 'includes', 'indexOf', 'slice', 'splice',
    'join', 'push', 'pop', 'shift', 'unshift', 'find', 'findIndex', 'some', 'every', 'reduce',
    'sort', 'reverse', 'concat', 'flat', 'flatMap', 'trim', 'split', 'replace', 'match',
    'startsWith', 'endsWith', 'toLowerCase', 'toUpperCase', 'get', 'set', 'has', 'delete',
    'size', 'clear', 'add', 'prototype', 'constructor',
})


def directed_pair_id(project, det, channel, prod_path, prod_sym, cons_path, cons_sym, slot=''):
    """Directed SHA-256 prefix identity (never sorted like SSOT)."""
    return f'{det}:{stable_digest([project, det, channel, [prod_path, prod_sym], [cons_path, cons_sym], slot])}'


def _make_candidate(project, det, kind, condition, priority, score, channel, slot,
                    prod, cons, evidence, witness):
    pid = directed_pair_id(
        project, det, channel, prod['path'], prod['symbol'], cons['path'], cons['symbol'], slot,
    )
    fp = evidence_digest([det, channel, slot, prod, cons, evidence, witness])
    return {
        'id': pid, 'pairIds': [pid], 'detector': det, 'kind': kind, 'condition': condition,
        'priority': priority, 'score': score, 'key': channel, 'channel': channel, 'slot': slot,
        'path': cons['path'], 'line': cons['line'], 'symbol': cons['symbol'],
        'producer': prod, 'consumer': cons, 'locations': [prod, cons],
        'evidence': evidence, 'evidenceFingerprint': fp, 'witness': witness,
    }


def _site(path, symbol, line, end_line=None):
    return {'path': path, 'symbol': symbol, 'line': line, 'endLine': max(line, end_line or line)}


def _open_payload():
    return {'reqRequired': set(), 'reqOptional': set(), 'reqClosed': False, 'reqOpen': True,
            'respKeys': set(), 'respOpen': True}


def _py_str(node):
    return node.value if isinstance(node, ast.Constant) and isinstance(node.value, str) else None


def _py_resolve_str(node, consts):
    if (lit := _py_str(node)) is not None:
        return lit
    if isinstance(node, ast.Name) and node.id in consts:
        return consts[node.id]
    if isinstance(node, ast.BinOp) and isinstance(node.op, ast.Add):
        left = _py_resolve_str(node.left, consts)
        right = _py_resolve_str(node.right, consts)
        if left is not None and right is not None:
            return left + right
    if isinstance(node, ast.JoinedStr):
        parts = []
        for v in node.values:
            if isinstance(v, ast.Constant) and isinstance(v.value, str):
                parts.append(v.value)
            elif isinstance(v, ast.FormattedValue):
                parts.append(consts[v.value.id] if isinstance(v.value, ast.Name) and v.value.id in consts else '{}')
            else:
                return None
        return ''.join(parts)
    return None


def _py_string_consts(tree):
    consts = {}
    for node in tree.body:
        if isinstance(node, ast.Assign) and len(node.targets) == 1 and isinstance(node.targets[0], ast.Name):
            val = _py_str(node.value)
            if val is not None:
                consts[node.targets[0].id] = val
    return consts


def _js_string_consts(text):
    return {
        m.group(1): m.group(3)
        for m in re.finditer(r'^\s*(?:export\s+)?(?:const|let|var)\s+([A-Za-z_$]\w*)\s*=\s*([\'"`])([^\\\'"`$]*)\2\s*;?\s*$', text, re.MULTILINE)
    }


def _js_resolve_expr(expr, consts):
    expr = expr.strip()
    if not expr:
        return None
    if len(expr) >= 2 and expr[0] == expr[-1] and expr[0] in ('"', "'"):
        return expr[1:-1]
    if expr.startswith('`') and expr.endswith('`'):
        def repl(m):
            ident = m.group(1).strip()
            return consts.get(ident, '{}')
        return re.sub(r'\$\{([^}]+)\}', repl, expr[1:-1])
    if '+' in expr:
        parts = [_js_resolve_expr(tok, consts) for tok in expr.split('+')]
        return None if any(p is None for p in parts) else ''.join(parts)
    return consts.get(expr)


def _match_balanced_brace(text, open_idx):
    if open_idx < 0 or open_idx >= len(text) or text[open_idx] != '{':
        return -1
    depth, in_q, i = 0, None, open_idx
    while i < len(text):
        ch = text[i]
        if in_q:
            if ch == '\\':
                i += 2
                continue
            if ch == in_q:
                in_q = None
        else:
            if ch in ('"', "'", '`'):
                in_q = ch
            elif ch == '{':
                depth += 1
            elif ch == '}':
                depth -= 1
                if depth == 0:
                    return i
        i += 1
    return -1


def _join_url_prefix(prefix, path):
    if not prefix:
        return path
    p = prefix.rstrip('/')
    r = path if path.startswith('/') else '/' + path
    return (p or '/') if r == '/' else ((p + r) if p else r)


def normalize_route(raw, *, is_regex=False):
    """Return list of normalized route paths (parameters -> '{}'), or [] if unsupported/external."""
    if not isinstance(raw, str):
        return []
    s = raw.strip()
    if not s:
        return []
    m = PROXY_ORIGIN_RE.match(s)
    if m:
        s = s[m.end():] or '/'
    elif EXT_ORIGIN_RE.match(s):
        return []
    if is_regex:
        s = s.lstrip('^').rstrip('$').removesuffix('/?')
        s = SAFE_PARAM_GROUP_RE.sub('{}', s.replace(r'\/', '/'))
        # Reject unbounded quantifiers or wildcards remaining outside finite alternations.
        if any(tok in s for tok in ('.*', '.+', '[', ']', '(?=', '(?!', '(?<')):
            return []
        groups = list(ALT_GROUP_RE.finditer(s))
        if groups:
            options = []
            for g in groups:
                inner = g.group(1)
                if '|' not in inner:
                    return []
                alts = [a.strip() for a in inner.split('|')]
                if not alts or any(not a or any(ch in a for ch in '?*+\\()') for a in alts):
                    return []
                options.append(alts)
            total = 1
            for opts in options:
                total *= len(opts)
                if total > MAX_ALT_EXPANSIONS:
                    return []
            out = []
            for combo in itertools.product(*options):
                cur, offset = s, 0
                for g, val in zip(groups, combo):
                    st, en = g.start() + offset, g.end() + offset
                    cur = cur[:st] + val + cur[en:]
                    offset += len(val) - (en - st)
                out.extend(normalize_route(cur, is_regex=False))
            return list(dict.fromkeys(out))
    s = s.split('?', 1)[0].split('#', 1)[0]
    if not s.startswith('/'):
        return []
    s = re.sub(r'/+', '/', PARAM_RE.sub('{}', s))
    if len(s) > 1 and s.endswith('/'):
        s = s.rstrip('/')
    return [] if '*' in s else [s]


def _route_segments(path):
    return [seg for seg in path.split('/') if seg]


def _route_namespace(path):
    segs = _route_segments(path)
    return '' if not segs or segs[0] == '{}' else '/' + segs[0]


def _route_tail(path):
    segs = [s for s in _route_segments(path) if s != '{}']
    return segs[-1] if segs else ''


def _routes_match(client_path, server_path):
    cs, ss = _route_segments(client_path), _route_segments(server_path)
    return len(cs) == len(ss) and all(c == s or s == '{}' or c == '{}' for c, s in zip(cs, ss))


def _methods_compatible(client_method, server_methods):
    return 'ALL' in server_methods or client_method in server_methods


def _proxy_rewrites(files):
    """Extract simple dev-server proxy prefix rules from vite/next/webpack config files."""
    rules = []
    cfg_re = re.compile(r'(?:vite|next|webpack)\.config\.[cm]?[jt]s$')
    pair_re = re.compile(
        r'''['"](/[^'"]*)['"]\s*:\s*\{[^{}]*?rewrite\s*:\s*\([^)]*\)\s*=>\s*\w+\.replace\(\s*/\^?((?:\\/|[^/])+)/\s*,\s*['"]([^'"]*)['"]\s*\)[^{}]*\}''',
        re.DOTALL,
    )
    for sf in files:
        if not sf.production or not cfg_re.search(sf.path):
            continue
        for m in pair_re.finditer(sf.text):
            prefix = m.group(1).rstrip('/')
            src = (m.group(2) or '').replace('\\/', '/')
            if prefix and src:
                rules.append((prefix, src, m.group(3) or ''))
    return rules


def _apply_proxy(path, rules):
    matched = [r for r in rules if path == r[0] or path.startswith(r[0] + '/')]
    if not matched:
        return [path]
    # Apply only the most specific matching proxy prefix so raw and rewritten paths are not double-counted.
    _, src, dst = max(matched, key=lambda r: len(r[0]))
    rewritten = re.sub('^' + re.escape(src), dst, path)
    rewritten = re.sub(r'/+', '/', rewritten if rewritten.startswith('/') else '/' + rewritten)
    return [rewritten]


def _extract_py_dict_keys(node, consts):
    """Return (closed_keys_set, open_bool) for a Python dict literal or simple variable."""
    if isinstance(node, ast.Dict):
        keys = set()
        for k in node.keys:
            ks = _py_str(k) if k is not None else None
            if ks is None:
                return set(), True
            keys.add(ks)
        return keys, False
    if isinstance(node, ast.Name) and node.id in consts:
        return consts[node.id]
    return set(), True


def _py_has_open_shape(fn_node):
    for n in ast.walk(fn_node):
        if isinstance(n, (ast.FunctionDef, ast.AsyncFunctionDef)) and n is not fn_node:
            continue
        if isinstance(n, ast.arguments) and n.kwarg is not None:
            return True
        if isinstance(n, ast.Call):
            name = _py_call_name(n, {})
            if (name in ('getattr', 'setattr', 'Object.assign') or name.endswith('.getattr')
                    or any(isinstance(a, ast.Starred) for a in n.args)
                    or any(kw.arg is None for kw in n.keywords)):
                return True
        if isinstance(n, ast.Dict) and any(k is None for k in n.keys):
            return True
    return False


def _py_schema_models(tree):
    """Extract closed Pydantic/TypedDict/dataclass request models defined in a module."""
    models = {}
    for node in tree.body:
        if not isinstance(node, ast.ClassDef):
            continue
        bases = {ast.unparse(b) for b in node.bases}
        if not (any('BaseModel' in b for b in bases) or any('TypedDict' in b for b in bases)
                or any('dataclass' in ast.unparse(d) for d in node.decorator_list)):
            continue
        total = not any(kw.arg == 'total' and isinstance(kw.value, ast.Constant) and kw.value.value is False
                        for kw in node.keywords)
        req, opt, closed, is_open = set(), set(), False, False
        for stmt in node.body:
            if isinstance(stmt, ast.Assign) and any(isinstance(t, ast.Name) and t.id == 'model_config' for t in stmt.targets):
                txt = ast.unparse(stmt.value)
                closed, is_open = closed or 'forbid' in txt, is_open or 'allow' in txt
            elif isinstance(stmt, ast.ClassDef) and stmt.name == 'Config':
                txt = ast.unparse(stmt)
                closed, is_open = closed or 'forbid' in txt, is_open or 'allow' in txt
            elif isinstance(stmt, ast.AnnAssign) and isinstance(stmt.target, ast.Name):
                fname = stmt.target.id
                if fname.startswith('_') or fname == 'model_config':
                    continue
                ann = ast.unparse(stmt.annotation)
                is_opt = ((not total) or stmt.value is not None or 'Optional[' in ann
                          or any(part.strip() == 'None' for part in ann.split('|')))
                (opt if is_opt else req).add(fname)
        models[node.name] = {'required': req, 'optional': opt, 'closed': closed, 'open': is_open,
                             'line': node.lineno, 'endLine': getattr(node, 'end_lineno', node.lineno)}
    return models


def _py_handler_payload_info(fn_node, models):
    """Analyze a Python handler for request keys/closed validator and response emitted keys."""
    is_open = _py_has_open_shape(fn_node)
    local_dicts, req_keys, sub_req_keys, opt_keys, resp_keys = {}, set(), set(), set(), set()
    req_closed, req_open, resp_open, saw_resp = False, is_open, is_open, False
    for arg in fn_node.args.args + fn_node.args.kwonlyargs:
        if arg.annotation and (aname := ast.unparse(arg.annotation)) in models:
            m = models[aname]
            req_keys |= m['required']
            opt_keys |= m['optional']
            req_closed |= m['closed']
            req_open |= m['open']

    def record_resp(node_val):
        nonlocal saw_resp, resp_open
        ks, op = _extract_py_dict_keys(node_val, local_dicts)
        saw_resp = True
        resp_open |= op
        resp_keys.update(ks)

    for n in ast.walk(fn_node):
        if isinstance(n, ast.Assign) and len(n.targets) == 1 and isinstance(n.targets[0], ast.Name):
            if isinstance(n.value, ast.Dict):
                local_dicts[n.targets[0].id] = _extract_py_dict_keys(n.value, local_dicts)
            elif (isinstance(n.value, ast.Call) and _py_call_name(n.value, {}) in ('body.get', 'data.get', 'payload.get')
                  and n.value.args and (ks := _py_str(n.value.args[0]))):
                opt_keys.add(ks)
        elif isinstance(n, ast.Subscript) and isinstance(n.value, ast.Name) and n.value.id in ('body', 'data', 'payload', 'req_body'):
            if (ks := _py_str(n.slice)):
                sub_req_keys.add(ks)
            else:
                req_open = True
        elif isinstance(n, ast.Compare) and len(n.ops) == 1 and isinstance(n.ops[0], (ast.NotIn, ast.In)):
            left = _py_str(n.left)
            if left and n.comparators and isinstance(n.comparators[0], ast.Name) and n.comparators[0].id in ('body', 'data', 'payload', 'req_body'):
                (req_keys if isinstance(n.ops[0], ast.NotIn) else opt_keys).add(left)
        elif isinstance(n, ast.Call):
            cname = _py_call_name(n, {})
            if cname in ('body.get', 'data.get', 'payload.get') and n.args and (ks := _py_str(n.args[0])):
                opt_keys.add(ks)
            if cname in ('self._json', 'self.send_json') and n.args:
                record_resp(n.args[0])
        elif isinstance(n, ast.Return) and n.value is not None:
            val = n.value
            if isinstance(val, ast.Dict) or (isinstance(val, ast.Name) and val.id in local_dicts):
                record_resp(val)
            elif isinstance(val, ast.Call):
                cname = _py_call_name(val, {})
                if cname in ('jsonify', 'JSONResponse', 'flask.jsonify') and val.args:
                    record_resp(val.args[0])
                elif val.args and cname.endswith('Response'):
                    saw_resp, resp_open = True, True
            elif isinstance(val, ast.Tuple) and val.elts and isinstance(val.elts[0], ast.Dict):
                record_resp(val.elts[0])

    req_keys |= (sub_req_keys - opt_keys)

    if re.search(r'extra\s*=\s*[\'"]forbid[\'"]|additionalProperties[\'"]?\s*:\s*False|unknown\s*=\s*set\(', ast.unparse(fn_node)):
        req_closed = True
    return {'reqRequired': req_keys, 'reqOptional': opt_keys, 'reqClosed': req_closed,
            'reqOpen': req_open, 'respKeys': resp_keys, 'respOpen': resp_open or (not saw_resp)}


def _extract_py_routes_and_clients(pf, server_routes, client_calls, router_imports):
    tree = pf.py_tree
    if not tree:
        return
    path, consts, models = pf.sf.path, _py_string_consts(tree), _py_schema_models(tree)
    router_prefixes, include_prefixes = {}, {}

    for node in tree.body:
        if (isinstance(node, ast.Assign) and len(node.targets) == 1 and isinstance(node.targets[0], ast.Name)
                and isinstance(node.value, ast.Call) and _py_call_name(node.value, {}).endswith(('APIRouter', 'Blueprint'))):
            for kw in node.value.keywords:
                if kw.arg in ('prefix', 'url_prefix') and (p := _py_resolve_str(kw.value, consts)):
                    router_prefixes[node.targets[0].id] = p
        elif (isinstance(node, ast.Expr) and isinstance(node.value, ast.Call)
              and _py_call_name(node.value, {}).endswith(('include_router', 'register_blueprint')) and node.value.args):
            target = ast.unparse(node.value.args[0])
            for kw in node.value.keywords:
                if kw.arg in ('prefix', 'url_prefix') and (p := _py_resolve_str(kw.value, consts)):
                    include_prefixes[target] = p
                    router_imports.append((path, target, p))

    def add_srv(symbol, line, end_line, raw, methods, router_var='', payload=None, is_regex=False):
        for npath in normalize_route(raw, is_regex=is_regex):
            server_routes.append({
                'path': path, 'symbol': symbol, 'line': line, 'endLine': end_line,
                'rawPath': raw, 'normPath': npath, 'methods': methods,
                'routerVar': router_var, 'payload': payload or _open_payload(),
            })

    for node in ast.walk(tree):
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
            for dec in node.decorator_list:
                if not isinstance(dec, ast.Call) or not isinstance(dec.func, ast.Attribute) or not dec.args:
                    continue
                attr = dec.func.attr.lower()
                if attr not in ('route', 'get', 'post', 'put', 'patch', 'delete', 'head', 'options', 'websocket'):
                    continue
                owner = ast.unparse(dec.func.value)
                raw = _py_resolve_str(dec.args[0], consts)
                if not raw:
                    continue
                prefix = _join_url_prefix(include_prefixes.get(owner, ''), router_prefixes.get(owner, ''))
                full_raw = _join_url_prefix(prefix, raw)
                if attr == 'websocket':
                    methods = {'WS'}
                elif attr == 'route':
                    methods = set()
                    for kw in dec.keywords:
                        if kw.arg == 'methods' and isinstance(kw.value, (ast.List, ast.Tuple, ast.Set)):
                            methods = {(_py_str(e) or '').upper() for e in kw.value.elts if _py_str(e)}
                    methods = methods or {'GET', 'HEAD'}
                else:
                    methods = {attr.upper()}
                add_srv(node.name, dec.lineno, getattr(dec, 'end_lineno', dec.lineno),
                        full_raw, methods, owner, _py_handler_payload_info(node, models))

            if node.name.startswith('do_') and node.name[3:].upper() in HTTP_METHODS:
                method = node.name[3:].upper()
                for sub in ast.walk(node):
                    if isinstance(sub, ast.Compare) and len(sub.ops) == 1 and isinstance(sub.ops[0], ast.Eq):
                        if ast.unparse(sub.left).endswith(('path', 'self.path')):
                            raw = _py_resolve_str(sub.comparators[0], consts)
                            if raw and raw.startswith('/'):
                                add_srv(node.name, sub.lineno, sub.lineno, raw, {method})
                    elif isinstance(sub, ast.Call):
                        cname = _py_call_name(sub, {})
                        if cname.endswith('endswith') and sub.args and isinstance(sub.args[0], (ast.Tuple, ast.List)):
                            for el in sub.args[0].elts:
                                raw = _py_str(el)
                                if raw and raw.startswith('/'):
                                    add_srv(node.name, sub.lineno, sub.lineno, raw, {method})
                        elif cname in ('re.fullmatch', 're.match') and sub.args:
                            raw = _py_str(sub.args[0])
                            if raw and '/' in raw:
                                add_srv(node.name, sub.lineno, sub.lineno, raw, {method}, is_regex=True)

        elif isinstance(node, ast.Call):
            cname = _py_call_name(node, {})
            if cname in ('path', 're_path', 'django.urls.path', 'django.urls.re_path') and node.args:
                raw = _py_str(node.args[0])
                if raw is not None:
                    full = raw if raw.startswith(('/', '^')) else '/' + raw
                    add_srv('<module>', node.lineno, node.lineno, full, {'ALL'}, is_regex=cname.endswith('re_path'))
            m = re.fullmatch(r'(?:requests|httpx)\.(get|post|put|patch|delete|head|options)', cname)
            if m and node.args and (raw := _py_resolve_str(node.args[0], consts)):
                req_keys, req_open = set(), True
                for kw in node.keywords:
                    if kw.arg == 'json':
                        req_keys, req_open = _extract_py_dict_keys(kw.value, {})
                for npath in normalize_route(raw):
                    client_calls.append({
                        'path': path, 'symbol': '<module>', 'line': node.lineno,
                        'endLine': getattr(node, 'end_lineno', node.lineno),
                        'rawPath': raw, 'normPath': npath, 'method': m.group(1).upper(),
                        'reqKeys': req_keys, 'reqOpen': req_open, 'respKeys': set(), 'respOpen': True,
                    })


def _extract_js_obj_keys(body):
    """Parse flat JS object literal interior into (keys_set, is_open)."""
    if not body or OPEN_SHAPE_JS_RE.search(body):
        return set(), True
    keys, depth, buf = set(), 0, []
    for ch in body + ',':
        if ch in '({[':
            depth += 1
            buf.append(ch)
        elif ch in ')}]':
            depth -= 1
            buf.append(ch)
        elif ch == ',' and depth == 0:
            part = ''.join(buf).strip()
            buf = []
            if not part:
                continue
            if part.startswith('...'):
                return set(), True
            if ':' in part:
                k = part.split(':', 1)[0].strip().strip('"\'')
                if not re.fullmatch(r'[A-Za-z_$][A-Za-z0-9_$-]*', k):
                    return set(), True
                keys.add(k)
            elif re.fullmatch(r'[A-Za-z_$][A-Za-z0-9_$]*', part):
                keys.add(part)
            else:
                return set(), True
        else:
            buf.append(ch)
    return keys, False


def _extract_js_routes_and_clients(pf, server_routes, client_calls, proxy_rules):
    text = pf.cleaned_text
    if not text:
        return
    path, lines, masked_lines, consts = pf.sf.path, text.splitlines(), pf.masked_text.splitlines(), _js_string_consts(text)
    mounts = {}
    for m in re.finditer(r'\b\w+\.use\(\s*([\'"`][^\'"`]+[\'"`])\s*,\s*([A-Za-z_$]\w*)\b', text):
        pref = _js_resolve_expr(m.group(1), consts)
        if pref and pref.startswith('/'):
            mounts[m.group(2)] = pref

    skip_vars = {'axios', 'http', 'https', 'client', 'api', 'req', 'res', 'params', 'searchParams', 'headers', 'map', 'cache', 'store', 'window', 'document'}
    srv_re = re.compile(r'\b([A-Za-z_$]\w*)\.(get|post|put|patch|delete|head|options|all|ws)\(\s*([\'"`][^\'"`]+[\'"`]|[A-Za-z_$]\w*(?:\s*\+\s*[\'"`][^\'"`]+[\'"`])?)\s*,', re.MULTILINE)
    for m in srv_re.finditer(text):
        var, method = m.group(1), m.group(2).upper()
        if var in skip_vars:
            continue
        raw = _js_resolve_expr(m.group(3), consts)
        if not raw or not raw.startswith(('/', '${')):
            continue
        if var in mounts:
            raw = _join_url_prefix(mounts[var], raw)
        ln = text.count('\n', 0, m.start()) + 1
        end_ln = _find_brace_end(masked_lines, ln - 1)
        block = '\n'.join(lines[ln - 1:(end_ln + 1 if end_ln is not None else min(len(lines), ln + 30))])
        req_open, req_req, req_opt, req_closed = bool(OPEN_SHAPE_JS_RE.search(block)), set(), set(), False
        if (zod_m := re.search(r'z\.object\(\s*(\{)', block)):
            bi = block.find('{', zod_m.start())
            if (be := _match_balanced_brace(block, bi)) > bi:
                tail = block[be + 1:be + 20]
                req_closed, req_open = '.strict()' in tail, req_open or '.passthrough()' in tail
                for zm in re.finditer(r'["\']?([A-Za-z_$]\w*)["\']?\s*:\s*([^,\n]+)', block[bi + 1:be]):
                    (req_opt if any(t in zm.group(2) for t in ('.optional()', '.default(', '.nullable()')) else req_req).add(zm.group(1))
        if (dest_m := re.search(r'(?:const|let|var)\s*\{([^}]+)\}\s*=\s*(?:await\s+)?req\.body\b', block)):
            for item in (it.strip() for it in dest_m.group(1).split(',') if it.strip()):
                if item.startswith('...'):
                    req_open = True
                elif '=' in item:
                    req_opt.add(item.split('=', 1)[0].strip().split(':')[0].strip())
                else:
                    req_req.add(item.split(':', 1)[0].strip())
        resp_keys, resp_open, saw_resp = set(), req_open, False
        for rm in re.finditer(r'(?:res\.json|res\.send|NextResponse\.json|Response\.json)\(\s*(\{)', block):
            bi = block.find('{', rm.start())
            if (be := _match_balanced_brace(block, bi)) > bi:
                ks, op = _extract_js_obj_keys(block[bi + 1:be])
                saw_resp, resp_open = True, resp_open or op
                resp_keys |= ks
        payload = {'reqRequired': req_req, 'reqOptional': req_opt, 'reqClosed': req_closed,
                   'reqOpen': req_open, 'respKeys': resp_keys, 'respOpen': resp_open or (not saw_resp)}
        for npath in normalize_route(raw):
            server_routes.append({
                'path': path, 'symbol': f'{var}.{method.lower()}', 'line': ln,
                'endLine': (end_ln + 1) if end_ln is not None else ln,
                'rawPath': raw, 'normPath': npath, 'methods': {method}, 'routerVar': var, 'payload': payload,
            })

    cli_patterns = (
        ('FETCH', re.compile(r'\bfetch\(\s*([\'"`][^\'"`]+[\'"`]|[A-Za-z_$]\w*(?:\s*\+\s*[\'"`][^\'"`]+[\'"`])?)\s*(?:,\s*(\{))?', re.MULTILINE)),
        ('WS', re.compile(r'\bnew\s+WebSocket\(\s*([\'"`][^\'"`]+[\'"`])', re.MULTILINE)),
        ('GET', re.compile(r'\bnew\s+EventSource\(\s*([\'"`][^\'"`]+[\'"`])', re.MULTILINE)),
        ('AXIOS', re.compile(r'\baxios\.(get|post|put|patch|delete|head|options)\(\s*([\'"`][^\'"`]+[\'"`])\s*(?:,\s*(\{))?', re.MULTILINE)),
    )
    for kind, cre in cli_patterns:
        for m in cre.finditer(text):
            if kind == 'AXIOS':
                method, raw_expr, brace_start = m.group(1).upper(), m.group(2), m.start(3) if m.group(3) else -1
            else:
                raw_expr = m.group(1)
                brace_start = m.start(2) if m.lastindex and m.lastindex >= 2 and m.group(2) else -1
                method = 'GET' if kind == 'FETCH' else kind
            raw = _js_resolve_expr(raw_expr, consts)
            if not raw:
                continue
            ln, req_keys, req_open = text.count('\n', 0, m.start()) + 1, set(), True
            if brace_start >= 0 and (be := _match_balanced_brace(text, brace_start)) > brace_start:
                opts = text[brace_start:be + 1]
                if kind == 'FETCH':
                    if (mm := re.search(r'\bmethod\s*:\s*[\'"]([A-Za-z]+)[\'"]', opts)):
                        method = mm.group(1).upper()
                    if (bm := re.search(r'\bbody\s*:\s*JSON\.stringify\(\s*(\{)', opts)):
                        bi = opts.find('{', bm.start())
                        if (obe := _match_balanced_brace(opts, bi)) > bi:
                            req_keys, req_open = _extract_js_obj_keys(opts[bi + 1:obe])
                elif kind == 'AXIOS' and method in ('POST', 'PUT', 'PATCH'):
                    req_keys, req_open = _extract_js_obj_keys(opts[1:-1])
            resp_keys, resp_open = set(), False
            next_fetch = re.search(r'\bfetch\(|\n\}\s*$', text[m.end():m.end() + 600])
            tail_window = text[m.start():(m.end() + next_fetch.start() if next_fetch else m.end() + 600)]
            if (am := re.search(r'(?:const|let|var)\s+(\w+)\s*=\s*await\s+fetch\(', text[max(0, m.start() - 40):m.end() + 5])):
                res_var = am.group(1)
                if (jm := re.search(rf'(?:const|let|var)\s*\{{([^}}]+)\}}\s*=\s*await\s+{re.escape(res_var)}\.json\(\)', tail_window)):
                    for item in (it.strip() for it in jm.group(1).split(',') if it.strip()):
                        if item.startswith('...'):
                            resp_open = True
                        elif '=' not in item:
                            resp_keys.add(item.split(':', 1)[0].strip())
                if (dm := re.search(rf'(?:const|let|var)\s+(\w+)\s*=\s*await\s+{re.escape(res_var)}\.json\(\)', tail_window)):
                    dvar = dm.group(1)
                    if re.search(rf'\bObject\.assign\([^)]*\b{re.escape(dvar)}\b|\.\.\.{re.escape(dvar)}\b', tail_window):
                        resp_open = True
                    for pm in re.finditer(rf'\b{re.escape(dvar)}(?!\?\.)\.([A-Za-z_$][A-Za-z0-9_$]*)\b', tail_window):
                        if pm.group(1) not in JS_BUILTIN_PROPS:
                            resp_keys.add(pm.group(1))
            for cand_raw in _apply_proxy(raw, proxy_rules):
                for npath in normalize_route(cand_raw):
                    client_calls.append({
                        'path': path, 'symbol': f'fetch:{method}' if kind == 'FETCH' else kind.lower(),
                        'line': ln, 'endLine': ln, 'rawPath': raw, 'normPath': npath, 'method': method,
                        'reqKeys': req_keys, 'reqOpen': req_open, 'respKeys': resp_keys, 'respOpen': resp_open,
                    })


def _extract_go_routes(pf, server_routes):
    text = pf.cleaned_text
    if not text:
        return
    for m in re.finditer(r'\b\w+\.(HandleFunc|Handle|Get|Post|Put|Patch|Delete)\(\s*"([^"]+)"', text):
        verb, raw = m.group(1), m.group(2)
        ln = text.count('\n', 0, m.start()) + 1
        methods = {'ALL'} if verb in ('HandleFunc', 'Handle') else {verb.upper()}
        for npath in normalize_route(raw):
            server_routes.append({
                'path': pf.sf.path, 'symbol': verb, 'line': ln, 'endLine': ln,
                'rawPath': raw, 'normPath': npath, 'methods': methods, 'routerVar': '', 'payload': _open_payload(),
            })


def _collect_routes_and_clients(prepared, proxy_rules):
    server_routes, client_calls, router_imports = [], [], []
    for pf in prepared:
        if not pf.sf.production:
            continue
        if pf.sf.lang == 'python':
            _extract_py_routes_and_clients(pf, server_routes, client_calls, router_imports)
        elif pf.sf.lang in ('javascript', 'typescript'):
            _extract_js_routes_and_clients(pf, server_routes, client_calls, proxy_rules)
        elif pf.sf.lang == 'go':
            _extract_go_routes(pf, server_routes)
    prefix_by_var, ambiguous = {}, set()
    for _, var, pref in router_imports:
        if var in prefix_by_var and prefix_by_var[var] != pref:
            ambiguous.add(var)
        else:
            prefix_by_var[var] = pref
    for var in ambiguous:
        prefix_by_var.pop(var, None)
    for r in server_routes:
        rv = r['routerVar']
        if rv in prefix_by_var and not r['rawPath'].startswith(prefix_by_var[rv]):
            full = _join_url_prefix(prefix_by_var[rv], r['rawPath'])
            if (norm := normalize_route(full)):
                r['rawPath'], r['normPath'] = full, norm[0]
    return server_routes, client_calls


def detect_routes_and_payloads(prepared, proxy_rules, project):
    """Run route-drift and payload-key-drift over all prepared production files."""
    server_routes, client_calls = _collect_routes_and_clients(prepared, proxy_rules)
    srv_paths = {r['path'] for r in server_routes}
    server_text_blob = '\n'.join(pf.sf.text for pf in prepared if pf.sf.path in srv_paths)
    srv_by_ns = defaultdict(list)
    for r in server_routes:
        if (ns := _route_namespace(r['normPath'])):
            srv_by_ns[ns].append(r)
    matched_ns = {
        ns for c in client_calls
        if (ns := _route_namespace(c['normPath']))
        and any(_routes_match(c['normPath'], r['normPath']) for r in srv_by_ns.get(ns, ()))
    }

    candidates, seen_route, seen_payload = [], set(), set()
    for cli in client_calls:
        ns = _route_namespace(cli['normPath'])
        path_matches = [r for r in server_routes if _routes_match(cli['normPath'], r['normPath'])]
        if not path_matches:
            if ns not in matched_ns:
                continue
            tail = _route_tail(cli['normPath'])
            if tail and tail in server_text_blob:
                continue
            anchor = srv_by_ns[ns][0]
            key = (cli['path'], cli['line'], cli['method'], cli['normPath'])
            if key in seen_route:
                continue
            seen_route.add(key)
            prod = _site(anchor['path'], anchor['symbol'], anchor['line'], anchor['endLine'])
            cons = _site(cli['path'], cli['symbol'], cli['line'], cli['endLine'])
            witness = {'subtype': 'missing-path', 'method': cli['method'], 'normPath': cli['normPath'],
                       'rawPath': cli['rawPath'], 'serverMethods': [], 'clientPath': cli['path'],
                       'clientLine': cli['line'], 'serverPath': anchor['path']}
            candidates.append(_make_candidate(
                project, 'route-drift', 'HTTP/WS route', 'Breaks call', 'P1', 100,
                f'{cli["method"]} {cli["normPath"]}', 'missing-path', prod, cons,
                f'client {cli["method"]} {cli["rawPath"]} has no server route (namespace {ns})', witness,
            ))
            continue

        compat = [r for r in path_matches if _methods_compatible(cli['method'], r['methods'])]
        if not compat:
            anchor = path_matches[0]
            srv_methods = sorted({m for r in path_matches for m in r['methods']})
            key = (cli['path'], cli['line'], cli['method'], cli['normPath'])
            if key in seen_route:
                continue
            seen_route.add(key)
            prod = _site(anchor['path'], anchor['symbol'], anchor['line'], anchor['endLine'])
            cons = _site(cli['path'], cli['symbol'], cli['line'], cli['endLine'])
            witness = {'subtype': 'method-mismatch', 'method': cli['method'], 'normPath': cli['normPath'],
                       'rawPath': cli['rawPath'], 'serverMethods': srv_methods, 'clientPath': cli['path'],
                       'clientLine': cli['line'], 'serverPath': anchor['path']}
            candidates.append(_make_candidate(
                project, 'route-drift', 'HTTP/WS route', 'Breaks call', 'P1', 95,
                f'{cli["method"]} {cli["normPath"]}', 'method-mismatch', prod, cons,
                f'client {cli["method"]} {cli["normPath"]} mismatches server methods {srv_methods}', witness,
            ))
            continue

        if len(compat) != 1:
            continue
        srv = compat[0]
        pl = srv['payload']
        if not cli['reqOpen'] and not pl['reqOpen'] and (cli['reqKeys'] or pl['reqRequired']):
            for k in sorted(pl['reqRequired'] - cli['reqKeys']):
                pk = ('missing-request-key', cli['path'], srv['path'], cli['normPath'], k)
                if pk not in seen_payload:
                    seen_payload.add(pk)
                    prod = _site(cli['path'], cli['symbol'], cli['line'], cli['endLine'])
                    cons = _site(srv['path'], srv['symbol'], srv['line'], srv['endLine'])
                    wit = {'subtype': 'missing-request-key', 'method': cli['method'], 'normPath': cli['normPath'],
                           'key': k, 'producerPath': prod['path'], 'consumerPath': cons['path']}
                    candidates.append(_make_candidate(
                        project, 'payload-key-drift', 'JSON payload', 'Missing requirement', 'P1', 90,
                        f'{cli["method"]} {cli["normPath"]}', f'req:{k}', prod, cons,
                        f'request {cli["method"]} {cli["normPath"]} omits required key {k!r}', wit,
                    ))
            if pl['reqClosed']:
                for k in sorted(cli['reqKeys'] - (pl['reqRequired'] | pl['reqOptional'])):
                    pk = ('rejected-request-key', cli['path'], srv['path'], cli['normPath'], k)
                    if pk not in seen_payload:
                        seen_payload.add(pk)
                        prod = _site(cli['path'], cli['symbol'], cli['line'], cli['endLine'])
                        cons = _site(srv['path'], srv['symbol'], srv['line'], srv['endLine'])
                        wit = {'subtype': 'rejected-request-key', 'method': cli['method'], 'normPath': cli['normPath'],
                               'key': k, 'producerPath': prod['path'], 'consumerPath': cons['path']}
                        candidates.append(_make_candidate(
                            project, 'payload-key-drift', 'JSON payload', 'Breaks call', 'P1', 88,
                            f'{cli["method"]} {cli["normPath"]}', f'rej:{k}', prod, cons,
                            f'request {cli["method"]} {cli["normPath"]} sends key {k!r} rejected by closed validator', wit,
                        ))

        if not cli['respOpen'] and not pl['respOpen'] and cli['respKeys']:
            for k in sorted(cli['respKeys'] - pl['respKeys']):
                pk = ('unemitted-response-key', srv['path'], cli['path'], cli['normPath'], k)
                if pk not in seen_payload:
                    seen_payload.add(pk)
                    prod = _site(srv['path'], srv['symbol'], srv['line'], srv['endLine'])
                    cons = _site(cli['path'], cli['symbol'], cli['line'], cli['endLine'])
                    wit = {'subtype': 'unemitted-response-key', 'method': cli['method'], 'normPath': cli['normPath'],
                           'key': k, 'producerPath': prod['path'], 'consumerPath': cons['path']}
                    candidates.append(_make_candidate(
                        project, 'payload-key-drift', 'JSON payload', 'Incompatible response', 'P2', 80,
                        f'{cli["method"]} {cli["normPath"]}', f'resp:{k}', prod, cons,
                        f'response {cli["method"]} {cli["normPath"]} client reads unemitted key {k!r}', wit,
                    ))
    return candidates, server_routes, client_calls

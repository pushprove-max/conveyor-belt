# SPDX-License-Identifier: Apache-2.0
"""Stdlib-only multi-language security pre-scanner (zero external SAST calls).

Detects 10 vulnerability patterns across 5 families:
  Candidate -> Judge (8 detectors):
    untrusted-command (CWE-78/94), untrusted-query (CWE-89), untrusted-markup (CWE-79/1336),
    untrusted-path (CWE-22), untrusted-url (CWE-918), unsafe-decode (CWE-502),
    authz-parity (CWE-862), weak-verification (CWE-347/295/208/916/942).
  Direct / Zero-LLM (2 detectors):
    exposed-secret (CWE-798), ci-privilege (CWE-94/829).
"""
import ast
import hashlib
import os
import re
import sys
from collections import defaultdict

HERE = os.path.dirname(os.path.abspath(__file__))
ENGINE = os.path.dirname(HERE)
if HERE not in sys.path:
    sys.path.insert(0, HERE)
if ENGINE not in sys.path:
    sys.path.insert(0, ENGINE)

import auditcommon
from deadcodeaudit_scan import _is_in_area
from pylib.privacy import TOKEN_RX
from ssotaudit_scan import evidence_digest, mask_clike, stable_digest

EXTRA_EXTS = frozenset({
    '.sql', '.yml', '.yaml', '.html', '.jinja', '.j2', '.ejs', '.hbs', '.toml', '.ini',
})
EXTRA_NAMES = frozenset({'Dockerfile', 'Containerfile'})

CANDIDATE_DETECTORS = (
    'untrusted-command', 'untrusted-query', 'untrusted-markup', 'untrusted-path',
    'untrusted-url', 'unsafe-decode', 'authz-parity', 'weak-verification',
)
DIRECT_DETECTORS = ('exposed-secret', 'ci-privilege')
ALL_DETECTORS = CANDIDATE_DETECTORS + DIRECT_DETECTORS

PER_FILE = 4
PER_DETECTOR = 24
_EXAMPLE_ENV = re.compile(r'(^|/)\.env\.(example|sample|template)$', re.IGNORECASE)
_TOKEN_RE = re.compile(TOKEN_RX, re.MULTILINE)
_DB_URI_RE = re.compile(
    r'\b((?:postgres(?:ql)?|mysql|mariadb|mongodb(?:\+srv)?|rediss?|amqps?)://[^:/@\s\'"]+:)([^@\s\'"/]{4,})(@[^/\s\'"]+)',
    re.IGNORECASE,
)
_PLACEHOLDER_PW_RE = re.compile(
    r'^(?:\*+|\$\{.*\}|%|\{\{.*\}\}|<.*>|\[REDACTED.*\]|example|password|passwd|changeme|'
    r'placeholder|secret|dummy|test|fake|your[_-].*|pass|xxx+|none|null)$',
    re.IGNORECASE,
)
_UNTRUSTED_PY_RE = re.compile(
    r'\b(?:request\.(?:args|form|json|values|headers|cookies|data|files|get_json|get_data|query_params|path_params)'
    r'|sys\.argv|os\.environ|os\.getenv|input\s*\(|req\.(?:query|body|params|headers|cookies|url)|event\b'
    r'|user_input|raw_input)\b'
)
_UNTRUSTED_GEN_RE = re.compile(
    r'\b(?:req\.(?:query|body|params|headers|cookies|url|originalUrl|path|form|args)'
    r'|request\.(?:query|body|params|headers|json|text|url|form)'
    r'|process\.argv|process\.env|window\.location|location\.(?:search|hash|href)|document\.URL'
    r'|searchParams\.get|formData\.get|r\.URL\.Query|r\.FormValue|r\.PostFormValue|r\.Header\.Get|r\.Body'
    r'|c\.Query|c\.Param|c\.PostForm|os\.Args|os\.Getenv|env::args|env::var'
    r'|web::(?:Query|Path|Json)|QUERY_STRING|HTTP_[A-Z_]+|INPUT_[A-Z_]+)\b'
    r'|\$(?:1|@|\*|\{1\})'
)
_PY_CMD_GUARD = re.compile(r'\bshlex\.quote\b')
_PY_PATH_GUARD = re.compile(r'\b(?:commonpath|is_relative_to|secure_filename|basename|send_from_directory)\b')
_JS_PATH_GUARD = re.compile(r'\bpath\.basename\b|\bpath\.resolve\b[\s\S]{0,120}\bstartsWith\b')
_GO_PATH_GUARD = re.compile(r'\bfilepath\.Base\b|\bfilepath\.Clean\b[\s\S]{0,120}\bstrings\.HasPrefix\b')
_RS_PATH_GUARD = re.compile(r'\.file_name\s*\(|\.canonicalize\s*\([\s\S]{0,120}\.starts_with\s*\(')
_URL_GUARD = re.compile(
    r'\b(?:allow(?:ed)?_?hosts?|host_?allow(?:list)?|whitelist|ipaddress|is_private|is_loopback|'
    r'is_link_local|URL_ALLOWLIST|ALLOWED_ORIGINS)\b',
    re.IGNORECASE,
)
_PUBLIC_ROUTE_RE = re.compile(
    r'^/(?:healthz?|readyz?|livez?|ping|status|metrics|login|signin|logout|signup|register|'
    r'public(?:/|$)|static(?:/|$)|assets(?:/|$)|favicon\.ico$)',
    re.IGNORECASE,
)
_AUTH_HINT_RE = re.compile(
    r'\b(?:login_required|require_auth|auth_required|permission_required|roles_required|jwt_required|'
    r'requireAuth|ensureAuth|isAuthenticated|authMiddleware|authenticate|verifyToken|verify_token|'
    r'get_current_user|check_auth|require_login|require_user|withAuth|authorize|protected)\b'
)
_ROUTER_MW_RE = re.compile(
    r'\b(?:before_request|app\.use\s*\([^)]*auth|router\.use\s*\([^)]*auth|'
    r'dependencies\s*=\s*\[\s*Depends\s*\()',
    re.IGNORECASE,
)
_DYNAMIC_DISPATCH_RE = re.compile(r'\b(?:dispatch|handlers|routes)\s*\[')
_PRIV_TRIGGERS_RE = re.compile(r'\b(pull_request_target|workflow_run|issue_comment)\b')
_GHA_EXPR_RE = re.compile(r'\$\{\{\s*([^}]*github\.event\.[^}]*)\}\}')
_SAFE_GHA_EXPR_RE = re.compile(r'^github\.event\.(?:number|id|issue\.number|pull_request\.number|workflow_run\.id)$')
_PEM_BLOCK_RE = re.compile(r'-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?(?:-----END [A-Z ]*PRIVATE KEY-----|\Z)')
_SECRET_COMPARE_NAME_RE = re.compile(r'\b(?:hmac|sig(?:nature)?|digest|token|secret|api_?key|webhook_?sig|mac|expected_?sig)\b', re.IGNORECASE)
_PWD_NAME_RE = re.compile(r'\b(?:password|passwd|pwd|user_pass|raw_password)\b', re.IGNORECASE)


def _hash8(text):
    return hashlib.sha256(text.encode('utf-8', 'replace')).hexdigest()[:8]


def _secret_kind(matched):
    if matched.startswith(('ghp_', 'gho_', 'ghu_', 'ghs_', 'ghr_')):
        return 'github-token'
    if matched.startswith('github_pat_'):
        return 'github-pat'
    if matched.startswith('AKIA'):
        return 'aws-key'
    if 'sk-' in matched[:6]:
        return 'api-key'
    if matched.startswith(('xoxb-', 'xoxp-', 'xoxa-', 'xoxr-', 'xoxs-')):
        return 'slack-token'
    if 'PRIVATE KEY' in matched:
        return 'private-key'
    return 'token'


def redact_secrets(text):
    """Replace known tokens, PEM key blocks, and non-placeholder DB URI passwords with tagged markers."""
    def _repl_pem(m):
        return f'[REDACTED:private-key:{_hash8(m.group(0))}]'

    def _repl_tok(m):
        full = m.group(0)
        prefix = m.group(2)
        raw = full[len(prefix):] if prefix is not None else full
        tag = f'[REDACTED:{_secret_kind(raw)}:{_hash8(raw)}]'
        return f'{prefix}{tag}' if prefix is not None else tag

    def _repl_db(m):
        pw = m.group(2)
        if _PLACEHOLDER_PW_RE.fullmatch(pw):
            return m.group(0)
        # Replace '@' so pitfallnamed() does not read '@<host>' after ']' as a handle.
        return f'{m.group(1)}[REDACTED:db-password:{_hash8(pw)}] at {m.group(3)[1:]}'

    out = _PEM_BLOCK_RE.sub(_repl_pem, text)
    out = _TOKEN_RE.sub(_repl_tok, out)
    return _DB_URI_RE.sub(_repl_db, out)


def redact_worktree_text(text):
    """Mask TOKEN_RX spans with [REDACTED] (matching auditcommon._verify_quote), plus key bodies and DB passwords."""
    def _repl_pem(m):
        lines = m.group(0).splitlines()
        out = ['[REDACTED]']
        for ln in lines[1:]:
            if '-----END ' in ln:
                out.append(ln)
            else:
                out.append('[REDACTED]')
        return '\n'.join(out)

    def _repl_db(m):
        pw = m.group(2)
        if _PLACEHOLDER_PW_RE.fullmatch(pw):
            return m.group(0)
        return f'{m.group(1)}[REDACTED]{m.group(3)}'

    out = _PEM_BLOCK_RE.sub(_repl_pem, text)
    out = auditcommon.mask_tokens(out)
    return _DB_URI_RE.sub(_repl_db, out)


def _is_workflow_file(path):
    low = path.replace('\\', '/').lower()
    return (low.startswith('.github/workflows/') or '/.github/workflows/' in low) and low.endswith(('.yml', '.yaml'))


def _is_dockerfile(path):
    base = os.path.basename(path).lower()
    return base in ('dockerfile', 'containerfile') or base.startswith('dockerfile.')


def _is_compose_file(path):
    base = os.path.basename(path).lower()
    return base in ('docker-compose.yml', 'docker-compose.yaml', 'compose.yml', 'compose.yaml')


def _is_env_or_key_file(path):
    base = os.path.basename(path).lower()
    return base == '.env' or base.startswith('.env.') or base.endswith(('.pem', '.key'))


def _is_security_prod(sf):
    if sf.lang == 'symlink':
        return False
    if _EXAMPLE_ENV.search(sf.path):
        return False
    if _is_workflow_file(sf.path) or _is_dockerfile(sf.path) or _is_compose_file(sf.path):
        parts = [p.lower() for p in sf.path.split('/')]
        return not any(p in auditcommon.FIXTURE_DIRS or p in auditcommon.TEST_DIRS for p in parts[:-1])
    if _is_env_or_key_file(sf.path):
        parts = [p.lower() for p in sf.path.split('/')]
        return (
            not auditcommon.is_non_prod_path(sf.path)
            and not any(p in auditcommon.FIXTURE_DIRS for p in parts[:-1])
            and not auditcommon.FIXTURE_NAME.search(parts[-1])
        )
    if sf.path.endswith(('.html', '.jinja', '.j2', '.ejs', '.hbs', '.sql')):
        return not auditcommon.is_non_prod_path(sf.path) and not any(
            p.lower() in auditcommon.FIXTURE_DIRS for p in sf.path.split('/')[:-1]
        )
    return sf.production


def _sec_id(project, detector, path, key):
    return f'{detector}:{stable_digest([project, detector, path, key])}'


def _make_loc(path, line, symbol, end_line=None):
    return {'path': path, 'line': line, 'endLine': max(line, end_line or line), 'symbol': symbol}


def _make_candidate(project, detector, cwe, path, line, symbol, key, extra_locs=(), end_line=None, lines=(),
                    condition='Anyone', score=80):
    pid = _sec_id(project, detector, path, key)
    locs = [_make_loc(path, line, symbol, end_line), *extra_locs]
    ev_lines = lines[max(0, line - 2):min(len(lines), (end_line or line) + 1)] if lines else ()
    fp = evidence_digest([(path, symbol, [redact_secrets(ln) for ln in ev_lines])])
    return {
        'id': pid,
        'pairIds': [pid],
        'kind': detector,
        'detector': detector,
        'cwe': cwe,
        'key': key,
        'condition': condition,
        'score': score,
        'locations': locs,
        'evidenceFingerprint': fp,
    }


def _make_direct(project, detector, cwe, kind, condition, fix, path, line, symbol, key, quote, summary,
                 trust_boundary, dataflow, checked, impact):
    pid = _sec_id(project, detector, path, key)
    clean_quote = redact_secrets(quote)
    clean_sum = redact_secrets(summary)
    return {
        'pairId': pid,
        'detector': detector,
        'cwe': cwe,
        'kind': kind,
        'condition': condition,
        'fix': fix,
        'lintGuard': False,
        'direct': True,
        'trustBoundary': trust_boundary,
        'dataflow': dataflow,
        'checked': checked,
        'impact': impact,
        'summary': clean_sum,
        'site': {
            'path': path,
            'startLine': line,
            'endLine': line,
            'symbol': symbol,
            'quote': clean_quote,
        },
        'forceHeld': False,
        'key': key,
        'locations': [_make_loc(path, line, symbol)],
    }


def _py_call_dotted(node):
    if isinstance(node, ast.Name):
        return node.id
    if isinstance(node, ast.Attribute):
        base = _py_call_dotted(node.value)
        return f'{base}.{node.attr}' if base else node.attr
    return ''


def _is_const_expr(node):
    if isinstance(node, ast.Constant):
        return True
    if isinstance(node, (ast.List, ast.Tuple)):
        return all(_is_const_expr(e) for e in node.elts)
    return False


def _is_dynamic_sql_expr(node):
    if isinstance(node, ast.JoinedStr):
        return any(isinstance(v, ast.FormattedValue) for v in node.values)
    if isinstance(node, ast.BinOp) and isinstance(node.op, (ast.Add, ast.Mod)):
        return not (_is_const_expr(node.left) and _is_const_expr(node.right))
    if isinstance(node, ast.Call) and isinstance(node.func, ast.Attribute) and node.func.attr == 'format':
        return bool(node.args or node.keywords)
    return False


def _kw_bool(call, name):
    for kw in call.keywords:
        if kw.arg == name and isinstance(kw.value, ast.Constant):
            return kw.value.value
    return None


def _py_func_scopes(tree):
    funcs = {}
    for node in ast.walk(tree):
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
            funcs[node.name] = node
    return funcs


def _py_caller_taint(tree, funcs, src_text):
    tainted_params = {}
    for caller in funcs.values():
        c_src = ast.get_source_segment(src_text, caller) or ''
        c_has_src = bool(_UNTRUSTED_PY_RE.search(c_src)) or _py_is_route_handler(caller)
        if not c_has_src:
            continue
        for sub in ast.walk(caller):
            if isinstance(sub, ast.Call) and isinstance(sub.func, ast.Name) and sub.func.id in funcs:
                callee = funcs[sub.func.id]
                for i, arg in enumerate(sub.args):
                    arg_src = ast.get_source_segment(src_text, arg) or ''
                    if i < len(callee.args.args) and not _is_const_expr(arg) and (
                        _UNTRUSTED_PY_RE.search(arg_src) or _py_is_route_handler(caller)
                    ):
                        tainted_params.setdefault(callee.name, []).append(
                            (callee.args.args[i].arg, caller.name, caller.lineno)
                        )
    return tainted_params


def _py_is_route_handler(fn):
    for dec in fn.decorator_list:
        name = _py_call_dotted(dec.func if isinstance(dec, ast.Call) else dec)
        if any(name.endswith(sfx) for sfx in ('.route', '.get', '.post', '.put', '.delete', '.patch')):
            return True
    arg_names = [a.arg for a in fn.args.args]
    return any(n in ('request', 'req') for n in arg_names)


def _py_extract_route(fn):
    for dec in fn.decorator_list:
        if not isinstance(dec, ast.Call):
            continue
        name = _py_call_dotted(dec.func)
        if (any(name.endswith(sfx) for sfx in ('.route', '.get', '.post', '.put', '.delete', '.patch'))
                and dec.args and isinstance(dec.args[0], ast.Constant) and isinstance(dec.args[0].value, str)):
            return dec.args[0].value
    return None


def _py_has_auth(fn, src_text):
    for dec in fn.decorator_list:
        dsrc = ast.get_source_segment(src_text, dec) or ''
        if _AUTH_HINT_RE.search(dsrc):
            return True
    bsrc = ast.get_source_segment(src_text, fn) or ''
    head = '\n'.join(bsrc.splitlines()[:8])
    return bool(_AUTH_HINT_RE.search(head))


def _scan_py_authz(sf, tree, project, out):
    if _ROUTER_MW_RE.search(sf.text) or _DYNAMIC_DISPATCH_RE.search(sf.text):
        return
    routes = []
    for node in ast.walk(tree):
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
            path = _py_extract_route(node)
            if path is None or _PUBLIC_ROUTE_RE.match(path):
                continue
            routes.append((node, path, _py_has_auth(node, sf.text)))
    if len(routes) < 3:
        return
    guarded = [r for r in routes if r[2]]
    unguarded = [r for r in routes if not r[2]]
    if len(guarded) * 4 >= len(routes) * 3 and 1 <= len(unguarded) <= 2:
        sib_node, _, _ = guarded[0]
        sib_loc = _make_loc(sf.path, sib_loc_line := sib_node.lineno, sib_node.name, getattr(sib_node, 'end_lineno', sib_loc_line))
        for fn, rpath, _ in unguarded:
            out.append(_make_candidate(
                project, 'authz-parity', 'CWE-862', sf.path, fn.lineno, fn.name,
                f'{sf.path}:{rpath}', extra_locs=(sib_loc,),
                end_line=getattr(fn, 'end_lineno', fn.lineno), lines=sf.lines,
                condition='Signed-in user', score=85,
            ))


def _scan_py_sinks(sf, tree, project, out, suppressed):
    funcs = _py_func_scopes(tree)
    caller_taint = _py_caller_taint(tree, funcs, sf.text)
    scope_items = [('<module>', tree, sf.text)]
    for name, fn in funcs.items():
        scope_items.append((name, fn, ast.get_source_segment(sf.text, fn) or ''))

    seen_lines = set()
    for scope_name, scope_node, scope_src in scope_items:
        has_local_src = bool(_UNTRUSTED_PY_RE.search(scope_src))
        if isinstance(scope_node, (ast.FunctionDef, ast.AsyncFunctionDef)) and _py_is_route_handler(scope_node):
            has_local_src = True
        tainted = caller_taint.get(scope_name, [])
        has_src = has_local_src or bool(tainted)
        extra_locs = ()
        if not has_local_src and tainted:
            _, cname, cline = tainted[0]
            extra_locs = (_make_loc(sf.path, cline, cname),)

        def _emit_or_suppress(det, cwe, node, key, guard_rx=None,
                              _scope_name=scope_name, _scope_src=scope_src, _has_src=has_src, _extra_locs=extra_locs):
            ln = node.lineno
            if (det, ln) in seen_lines:
                return
            if guard_rx and guard_rx.search(_scope_src):
                return
            if not _has_src:
                suppressed['unknownSource'] += 1
                return
            seen_lines.add((det, ln))
            out.append(_make_candidate(
                project, det, cwe, sf.path, ln, _scope_name, key,
                extra_locs=_extra_locs, end_line=getattr(node, 'end_lineno', ln), lines=sf.lines,
            ))

        for node in ast.walk(scope_node):
            if scope_name == '<module>' and isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
                continue
            if scope_name == '<module>' and any(
                node is sub for fn in funcs.values() for sub in ast.walk(fn)
            ):
                continue
            if isinstance(node, ast.Call):
                cname = _py_call_dotted(node.func)
                args = node.args
                if cname in ('os.system', 'os.popen', 'eval', 'exec') and args and not _is_const_expr(args[0]):
                    _emit_or_suppress('untrusted-command', 'CWE-78', node, f'{scope_name}:{cname}', _PY_CMD_GUARD)
                elif cname.startswith('subprocess.') and _kw_bool(node, 'shell') is True and args and not _is_const_expr(args[0]):
                    _emit_or_suppress('untrusted-command', 'CWE-78', node, f'{scope_name}:{cname}:shell', _PY_CMD_GUARD)
                elif cname.endswith(('.execute', '.executemany', '.raw')) and args and _is_dynamic_sql_expr(args[0]):
                    _emit_or_suppress('untrusted-query', 'CWE-89', node, f'{scope_name}:sql')
                elif cname in ('mark_safe', 'Markup', 'render_template_string') and args and not _is_const_expr(args[0]):
                    _emit_or_suppress('untrusted-markup', 'CWE-79', node, f'{scope_name}:{cname}', re.compile(r'\b(?:escape|bleach\.clean)\b'))
                elif cname.endswith('.render') and 'Template(' in (ast.get_source_segment(sf.text, node.func) or ''):
                    _emit_or_suppress('untrusted-markup', 'CWE-1336', node, f'{scope_name}:template-render')
                elif cname in ('open', 'Path', 'send_file', 'flask.send_file') and args and not _is_const_expr(args[0]):
                    _emit_or_suppress('untrusted-path', 'CWE-22', node, f'{scope_name}:{cname}', _PY_PATH_GUARD)
                elif cname in (
                    'requests.get', 'requests.post', 'requests.put', 'requests.delete', 'requests.head',
                    'requests.request', 'httpx.get', 'httpx.post', 'httpx.put', 'httpx.delete',
                    'urllib.request.urlopen', 'urlopen',
                ):
                    if _kw_bool(node, 'verify') is False:
                        seen_lines.add(('weak-verification', node.lineno))
                        out.append(_make_candidate(
                            project, 'weak-verification', 'CWE-295', sf.path, node.lineno,
                            scope_name, f'{scope_name}:tls-verify-false', lines=sf.lines, score=88,
                        ))
                    elif args and not _is_const_expr(args[0]):
                        _emit_or_suppress('untrusted-url', 'CWE-918', node, f'{scope_name}:{cname}', _URL_GUARD)
                elif cname in (
                    'pickle.load', 'pickle.loads', 'cPickle.loads', 'marshal.load', 'marshal.loads',
                    'dill.load', 'dill.loads', 'shelve.open',
                ) and args and not _is_const_expr(args[0]):
                    _emit_or_suppress('unsafe-decode', 'CWE-502', node, f'{scope_name}:{cname}')
                elif cname == 'yaml.load' and args and not _is_const_expr(args[0]):
                    call_src = ast.get_source_segment(sf.text, node) or ''
                    if 'SafeLoader' not in call_src and 'CSafeLoader' not in call_src:
                        _emit_or_suppress('unsafe-decode', 'CWE-502', node, f'{scope_name}:yaml.load')
                elif cname == 'jwt.decode':
                    call_src = ast.get_source_segment(sf.text, node) or ''
                    if _kw_bool(node, 'verify') is False or re.search(r"""['"]verify_signature['"]\s*:\s*False""", call_src) or re.search(r"""['"]none['"]""", call_src, re.IGNORECASE):
                        seen_lines.add(('weak-verification', node.lineno))
                        out.append(_make_candidate(
                            project, 'weak-verification', 'CWE-347', sf.path, node.lineno,
                            scope_name, f'{scope_name}:jwt-unverified', lines=sf.lines, score=90,
                        ))
                elif cname in ('hashlib.md5', 'hashlib.sha1', 'hashlib.sha256') and args:
                    arg_src = ast.get_source_segment(sf.text, args[0]) or ''
                    if _PWD_NAME_RE.search(arg_src):
                        seen_lines.add(('weak-verification', node.lineno))
                        out.append(_make_candidate(
                            project, 'weak-verification', 'CWE-916', sf.path, node.lineno,
                            scope_name, f'{scope_name}:weak-pwd-hash', lines=sf.lines, score=82,
                        ))
            elif isinstance(node, ast.Compare) and len(node.ops) == 1 and isinstance(node.ops[0], (ast.Eq, ast.NotEq)):
                cmp_src = ast.get_source_segment(sf.text, node) or ''
                if (_SECRET_COMPARE_NAME_RE.search(cmp_src) and 'compare_digest' not in scope_src and has_src
                        and not _is_const_expr(node.left) and not _is_const_expr(node.comparators[0])
                        and ('weak-verification', node.lineno) not in seen_lines):
                    seen_lines.add(('weak-verification', node.lineno))
                    out.append(_make_candidate(
                        project, 'weak-verification', 'CWE-208', sf.path, node.lineno,
                        scope_name, f'{scope_name}:timing-compare', lines=sf.lines, score=84,
                    ))
    if (re.search(r'Access-Control-Allow-Origin', sf.text)
            and re.search(r'Access-Control-Allow-Credentials[\'"]?\s*[:=,]\s*[\'"]?true', sf.text, re.IGNORECASE)
            and re.search(r'headers(?:\.get)?\s*[\[(]\s*[\'"]Origin[\'"]', sf.text, re.IGNORECASE)):
        for idx, ln in enumerate(sf.lines, 1):
            if 'Access-Control-Allow-Origin' in ln:
                out.append(_make_candidate(
                    project, 'weak-verification', 'CWE-942', sf.path, idx,
                    '<module>', f'{sf.path}:cors-reflect', lines=sf.lines, score=86,
                ))
                break


def _scan_python(sf, project, out, suppressed):
    try:
        tree = ast.parse(sf.text, filename=sf.path)
    except SyntaxError:
        suppressed['parseErrors'] += 1
        return
    _scan_py_sinks(sf, tree, project, out, suppressed)
    _scan_py_authz(sf, tree, project, out)


_JS_ROUTE_RE = re.compile(r'\b(?:app|router)\.(get|post|put|delete|patch)\s*\(\s*[\'"`]([^\'"`]+)[\'"`]([^\n]{0,160})')


def _scan_text_patterns(sf, project, out, suppressed):
    """Scan JS/TS, Go, Rust, Shell, SQL, and templates with comment-masked regex rules."""
    lang = sf.lang
    cleaned = mask_clike(sf.text, keep_strings=True) if lang in ('javascript', 'typescript', 'go', 'rust') else sf.text
    lines = cleaned.splitlines()
    has_src = bool(_UNTRUSTED_GEN_RE.search(cleaned))
    seen = set()

    def _emit(det, cwe, ln, sym, key, require_src=True, guard=False, score=80):
        if (det, ln) in seen or guard:
            return
        if require_src and not has_src:
            suppressed['unknownSource'] += 1
            return
        seen.add((det, ln))
        out.append(_make_candidate(project, det, cwe, sf.path, ln, sym, key, lines=sf.lines, score=score))

    for idx, line in enumerate(lines, 1):
        # 1. untrusted-command
        if lang in ('javascript', 'typescript') and re.search(r'\b(?:execSync|child_process\.exec|\beval|\bnew\s+Function)\s*\((?![\'"]).+', line):
            if not re.search(r'\b(?:execFile|execFileSync|spawn)\b', line):
                _emit('untrusted-command', 'CWE-78', idx, '<module>', f'{sf.path}:cmd:{idx if False else "js"}')
        elif lang == 'go' and re.search(r'exec\.Command\s*\(\s*"(?:sh|bash)"\s*,\s*"-c"\s*,\s*(?!")', line):
            _emit('untrusted-command', 'CWE-78', idx, '<module>', f'{sf.path}:cmd:go')
        elif lang == 'rust' and re.search(r'Command::new\s*\(\s*"(?:sh|bash)"\s*\)', line) and '-c' in cleaned:
            if re.search(r'\.arg\s*\(\s*(?!["\'-])', line) or re.search(r'\.arg\s*\(\s*&?[a-zA-Z_]', '\n'.join(lines[idx - 1:idx + 3])):
                _emit('untrusted-command', 'CWE-78', idx, '<module>', f'{sf.path}:cmd:rs')
        elif lang == 'shell' and not line.lstrip().startswith('#') and re.search(r'\beval\s+.*\$(?:1|\{1\}|@|\*|[a-zA-Z_]\w*)', line):
            _emit('untrusted-command', 'CWE-78', idx, '<module>', f'{sf.path}:cmd:sh')

        # 2. untrusted-query
        if lang in ('javascript', 'typescript', 'go', 'rust', 'sql'):
            if re.search(r'\.(?:query|execute|raw|Query|Exec|QueryRow)\s*\(\s*(?:`[^`]*\$\{|"[^"]*"\s*\+|\'[^\']*\'\s*\+|fmt\.Sprintf\(|&?format!\()', line):
                _emit('untrusted-query', 'CWE-89', idx, '<module>', f'{sf.path}:sql:{lang}')
            elif lang == 'rust' and re.search(r'sqlx::query\s*\(\s*&?format!\(', line):
                _emit('untrusted-query', 'CWE-89', idx, '<module>', f'{sf.path}:sql:rs')

        # 3. untrusted-markup
        if lang in ('javascript', 'typescript'):
            if re.search(r'\.(?:innerHTML|outerHTML)\s*=|document\.write\s*\(|dangerouslySetInnerHTML|ejs\.render\s*\(', line):
                guarded = bool(re.search(r'DOMPurify\.sanitize|escapeHtml|textContent', cleaned))
                if not re.search(r'\.(?:innerHTML|outerHTML)\s*=\s*[\'"][^\'"${]*[\'"]', line):
                    _emit('untrusted-markup', 'CWE-79', idx, '<module>', f'{sf.path}:xss:js', guard=guarded)
        elif (lang in ('html', 'jinja', 'j2', 'ejs', 'hbs')
              and re.search(r'\|\s*safe\b|\{\{\{[^}]+\}\}\}|<%-\s*[^%]+%>', line)):
            _emit('untrusted-markup', 'CWE-79', idx, '<module>', f'{sf.path}:xss:tpl', require_src=False, score=76)

        # 4. untrusted-path
        if lang in ('javascript', 'typescript') and re.search(r'\b(?:readFileSync|readFile|writeFileSync|writeFile|sendFile|createReadStream)\s*\((?![\'"])', line):
            _emit('untrusted-path', 'CWE-22', idx, '<module>', f'{sf.path}:path:js', guard=bool(_JS_PATH_GUARD.search(cleaned)))
        elif lang == 'go' and re.search(r'\b(?:os\.Open|os\.ReadFile|http\.ServeFile)\s*\((?:[^,)]*,\s*)?(?![\'"])', line):
            _emit('untrusted-path', 'CWE-22', idx, '<module>', f'{sf.path}:path:go', guard=bool(_GO_PATH_GUARD.search(cleaned)))
        elif lang == 'rust' and re.search(r'\b(?:fs::read|fs::read_to_string|File::open)\s*\((?![\'"])', line):
            _emit('untrusted-path', 'CWE-22', idx, '<module>', f'{sf.path}:path:rs', guard=bool(_RS_PATH_GUARD.search(cleaned)))

        # 5. untrusted-url
        if lang in ('javascript', 'typescript') and re.search(r'\b(?:fetch|axios\.(?:get|post|put|delete|request)|https?\.get)\s*\((?![\'"])', line):
            _emit('untrusted-url', 'CWE-918', idx, '<module>', f'{sf.path}:url:js', guard=bool(_URL_GUARD.search(cleaned)))
        elif lang == 'go' and re.search(r'\b(?:http\.Get|http\.Post|client\.Get)\s*\((?![\'"])', line):
            _emit('untrusted-url', 'CWE-918', idx, '<module>', f'{sf.path}:url:go', guard=bool(_URL_GUARD.search(cleaned)))
        elif lang == 'rust' and re.search(r'\b(?:reqwest::get|client\.get)\s*\((?![\'"])', line):
            _emit('untrusted-url', 'CWE-918', idx, '<module>', f'{sf.path}:url:rs', guard=bool(_URL_GUARD.search(cleaned)))

        # 6. unsafe-decode
        if lang in ('javascript', 'typescript') and re.search(r'\b(?:node-serialize\.unserialize|unserialize|js-yaml\.load|yaml\.load)\s*\(', line):
            if 'JSON_SCHEMA' not in cleaned and 'safeLoad' not in line:
                _emit('unsafe-decode', 'CWE-502', idx, '<module>', f'{sf.path}:decode:js')
        elif lang == 'go' and re.search(r'\bgob\.NewDecoder\s*\(', line):
            _emit('unsafe-decode', 'CWE-502', idx, '<module>', f'{sf.path}:decode:go')

        # 8. weak-verification
        if re.search(r'rejectUnauthorized\s*:\s*false|InsecureSkipVerify\s*:\s*true|danger_accept_invalid_certs\s*\(\s*true\s*\)', line):
            _emit('weak-verification', 'CWE-295', idx, '<module>', f'{sf.path}:tls', require_src=False, score=88)
        elif re.search(r"""algorithms?\s*[:=]\s*\[?\s*['"]none['"]""", line, re.IGNORECASE):
            _emit('weak-verification', 'CWE-347', idx, '<module>', f'{sf.path}:jwt-alg-none', require_src=False, score=90)
        elif lang in ('javascript', 'typescript') and re.search(r'createHash\s*\(\s*[\'"](?:md5|sha1|sha256)[\'"]\s*\)', line):
            if _PWD_NAME_RE.search('\n'.join(lines[max(0, idx - 2):idx + 2])):
                _emit('weak-verification', 'CWE-916', idx, '<module>', f'{sf.path}:weak-pwd-hash', require_src=False, score=82)
        elif lang in ('javascript', 'typescript') and re.search(r'===|==', line) and _SECRET_COMPARE_NAME_RE.search(line):
            if 'timingSafeEqual' not in cleaned and has_src:
                _emit('weak-verification', 'CWE-208', idx, '<module>', f'{sf.path}:timing-compare', require_src=False, score=84)
        elif (lang == 'go' and re.search(r'==', line) and _SECRET_COMPARE_NAME_RE.search(line)
              and 'hmac.Equal' not in cleaned and 'ConstantTimeCompare' not in cleaned and has_src):
            _emit('weak-verification', 'CWE-208', idx, '<module>', f'{sf.path}:timing-compare-go', require_src=False, score=84)

    # Reflected CORS origin + credentials
    if (re.search(r'credentials\s*:\s*true|Access-Control-Allow-Credentials[\'"]?\s*[:=,]\s*[\'"]?true', cleaned, re.IGNORECASE)
            and re.search(r'origin\s*:\s*true|req\.headers\.origin|Access-Control-Allow-Origin', cleaned, re.IGNORECASE)):
        for idx, ln in enumerate(lines, 1):
            if re.search(r'Access-Control-Allow-Origin|origin\s*:\s*(?:true|req\.headers\.origin)', ln, re.IGNORECASE):
                _emit('weak-verification', 'CWE-942', idx, '<module>', f'{sf.path}:cors-reflect', require_src=False, score=86)
                break

    # 7. JS/TS authz-parity
    if lang in ('javascript', 'typescript') and not _ROUTER_MW_RE.search(cleaned) and not _DYNAMIC_DISPATCH_RE.search(cleaned):
        routes = []
        for m in _JS_ROUTE_RE.finditer(cleaned):
            rpath = m.group(2)
            if _PUBLIC_ROUTE_RE.match(rpath):
                continue
            ln = cleaned.count('\n', 0, m.start()) + 1
            guarded = bool(_AUTH_HINT_RE.search(m.group(3)))
            routes.append((ln, rpath, guarded))
        if len(routes) >= 3:
            guarded = [r for r in routes if r[2]]
            unguarded = [r for r in routes if not r[2]]
            if len(guarded) * 4 >= len(routes) * 3 and 1 <= len(unguarded) <= 2:
                sib_ln, sib_path, _ = guarded[0]
                sib_loc = _make_loc(sf.path, sib_ln, sib_path)
                for ln, rpath, _ in unguarded:
                    out.append(_make_candidate(
                        project, 'authz-parity', 'CWE-862', sf.path, ln, rpath,
                        f'{sf.path}:{rpath}', extra_locs=(sib_loc,), lines=sf.lines,
                        condition='Signed-in user', score=85,
                    ))


def _scan_direct_secrets(sf, project, direct_out):
    for m in _TOKEN_RE.finditer(sf.text):
        full = m.group(0)
        prefix = m.group(2)
        raw = full[len(prefix):] if prefix is not None else full
        kind = _secret_kind(raw)
        ln = sf.text.count('\n', 0, m.start()) + 1
        quote = sf.lines[ln - 1] if 0 < ln <= len(sf.lines) else raw
        direct_out.append(_make_direct(
            project, 'exposed-secret', 'CWE-798', 'Secret', 'Exposed secret', 'SAFE-API',
            sf.path, ln, f'secret:{kind}', f'{kind}:{_hash8(raw)}', quote,
            f'Remove hardcoded {kind} from {sf.path}',
            'Repository source is readable by anyone with repo access',
            f'Hardcoded {kind} literal committed directly in {sf.path}:{ln}',
            'Verified token prefix matches high-confidence credential pattern',
            'Credential exposure enables unauthorized access until rotated',
        ))
    for m in _DB_URI_RE.finditer(sf.text):
        pw = m.group(2)
        if _PLACEHOLDER_PW_RE.fullmatch(pw):
            continue
        ln = sf.text.count('\n', 0, m.start()) + 1
        quote = sf.lines[ln - 1] if 0 < ln <= len(sf.lines) else m.group(0)
        direct_out.append(_make_direct(
            project, 'exposed-secret', 'CWE-798', 'Secret', 'Exposed secret', 'SAFE-API',
            sf.path, ln, 'secret:db-password', f'db-password:{_hash8(pw)}', quote,
            f'Remove hardcoded database credential from {sf.path}',
            'Repository source is readable by anyone with repo access',
            f'Hardcoded database URI password committed directly in {sf.path}:{ln}',
            'Verified URI contains non-placeholder password component',
            'Database credential exposure enables unauthorized data access until rotated',
        ))


def _scan_direct_ci(sf, project, direct_out):
    if _is_workflow_file(sf.path):
        trig = _PRIV_TRIGGERS_RE.search(sf.text)
        if not trig:
            return
        trigger = trig.group(1)
        if trigger == 'pull_request_target':
            for idx, ln in enumerate(sf.lines, 1):
                if re.search(r'github\.event\.pull_request\.head\.(?:sha|ref)|refs/pull/', ln):
                    direct_out.append(_make_direct(
                        project, 'ci-privilege', 'CWE-829', 'Injection', 'Local or CI input', 'ADD-CHECK',
                        sf.path, idx, f'workflow:{trigger}', f'pr-target-checkout:{sf.path}', ln,
                        f'Avoid checking out PR head under pull_request_target in {sf.path}',
                        'Untrusted PR code executes with privileged repository secrets and write token',
                        f'{trigger} workflow checks out PR head ref at {sf.path}:{idx}',
                        'Confirmed pull_request_target trigger paired with PR head checkout',
                        'Untrusted pull request code can steal secrets or modify the repository',
                    ))
                    break
        in_run = False
        run_indent = 0
        for idx, ln in enumerate(sf.lines, 1):
            m_run = re.match(r'^(\s*)(?:-\s+)?run\s*:', ln)
            if m_run:
                in_run = True
                run_indent = len(m_run.group(1))
            elif in_run and ln.strip():
                cur_indent = len(ln) - len(ln.lstrip(' '))
                if cur_indent <= run_indent and re.match(r'^\s*(?:-\s+)?[A-Za-z_-]+\s*:', ln):
                    in_run = False
            if in_run:
                for em in _GHA_EXPR_RE.finditer(ln):
                    expr = em.group(1).strip()
                    if not _SAFE_GHA_EXPR_RE.fullmatch(expr):
                        direct_out.append(_make_direct(
                            project, 'ci-privilege', 'CWE-94', 'Injection', 'Local or CI input', 'PARAMETERIZE',
                            sf.path, idx, f'workflow:{trigger}', f'gha-expr:{sf.path}:{expr}', ln,
                            f'Pass {expr} via env variable instead of inline run script in {sf.path}',
                            'Untrusted GitHub event field interpolated into shell script under privileged trigger',
                            f'${{{{ {expr} }}}} interpolated directly into run: block at {sf.path}:{idx}',
                            f'Confirmed privileged trigger {trigger} with direct event expression in run:',
                            'Crafted PR/issue text can inject shell commands in CI',
                        ))
                        break
    elif _is_dockerfile(sf.path) or _is_compose_file(sf.path):
        for idx, ln in enumerate(sf.lines, 1):
            stripped = ln.lstrip()
            if stripped.startswith('#'):
                continue
            if re.search(r'--privileged\b|\bprivileged\s*:\s*true\b', ln):
                direct_out.append(_make_direct(
                    project, 'ci-privilege', 'CWE-250', 'Access control', 'Local or CI input', 'SAFE-API',
                    sf.path, idx, 'container:privileged', f'privileged:{sf.path}', ln,
                    f'Remove privileged container flag in {sf.path}',
                    'Container process gains full host capabilities',
                    f'Privileged container setting found at {sf.path}:{idx}',
                    'Confirmed privileged flag in container definition',
                    'Container breakout grants full host access',
                ))
            elif '/var/run/docker.sock' in ln:
                direct_out.append(_make_direct(
                    project, 'ci-privilege', 'CWE-250', 'Access control', 'Local or CI input', 'SAFE-API',
                    sf.path, idx, 'container:docker-sock', f'docker-sock:{sf.path}', ln,
                    f'Remove /var/run/docker.sock mount in {sf.path}',
                    'Container process gains Docker daemon control over host',
                    f'Docker socket mount found at {sf.path}:{idx}',
                    'Confirmed docker.sock mount in container definition',
                    'Docker socket access is equivalent to host root access',
                ))


def scan(corpus, project, area=None, exclude_ids=None, fingerprints=None, unbounded=False):
    """Run all 10 security detectors deterministically across corpus."""
    candidates, direct = [], []
    suppressed = {'unknownSource': 0, 'parseErrors': 0}
    scanned_files = 0
    for sf in sorted(corpus, key=lambda s: s.path):
        if not _is_security_prod(sf):
            continue
        if area and not _is_in_area(sf.path, area):
            continue
        scanned_files += 1
        _scan_direct_secrets(sf, project, direct)
        _scan_direct_ci(sf, project, direct)
        if sf.lang == 'python':
            _scan_python(sf, project, candidates, suppressed)
        elif sf.lang in ('javascript', 'typescript', 'go', 'rust', 'shell', 'sql', 'html', 'jinja', 'j2', 'ejs', 'hbs'):
            _scan_text_patterns(sf, project, candidates, suppressed)

    # Deduplicate by pairId deterministically.
    cand_map, direct_map = {}, {}
    for c in candidates:
        cand_map.setdefault(c['id'], c)
    for d in direct:
        direct_map.setdefault(d['pairId'], d)
    candidates = sorted(cand_map.values(), key=lambda c: (-c['score'], c['detector'], c['locations'][0]['path'], c['id']))
    direct = sorted(direct_map.values(), key=lambda d: (d['detector'], d['site']['path'], d['pairId']))

    if not unbounded:
        per_file, per_det, kept = defaultdict(int), defaultdict(int), []
        for c in candidates:
            fp = c['locations'][0]['path']
            det = c['detector']
            if per_file[fp] >= PER_FILE or per_det[det] >= PER_DETECTOR:
                continue
            per_file[fp] += 1
            per_det[det] += 1
            kept.append(c)
        candidates = kept

    exclude = frozenset(exclude_ids or ())
    direct = [d for d in direct if d['pairId'] not in exclude]
    actionable, handled_groups = auditcommon.filter_handled(candidates, exclude, fingerprints)
    return {
        'candidates': actionable,
        'direct': direct,
        'coverage': {
            'scannedFiles': scanned_files,
            'candidateGroupsTotal': len(candidates),
            'handledGroups': handled_groups,
            'suppressed': {'unknownSource': suppressed['unknownSource']},
            'parseErrors': suppressed['parseErrors'],
        },
    }

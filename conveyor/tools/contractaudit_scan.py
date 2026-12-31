# SPDX-License-Identifier: Apache-2.0
"""Whole-repo cross-boundary contract & API drift scanner (Python 3 stdlib only).

Detects four asymmetric Producer <-> Consumer drift classes:
  1. route-drift (P1, HTTP/WS route, Breaks call)
  2. payload-key-drift (P1 Missing requirement / Breaks call, P2 Incompatible response, JSON payload)
  3. cli-flag-drift (P1, CLI flag, Breaks call)
  4. env-name-drift (P2, Env/config, Incompatible response)

Route normalization, proxy resolution, and HTTP/WS route & payload detectors live in
contractaudit_routes.py to keep both modules under the repository file-size limit.
"""
import ast
import os
import posixpath
import re
import sys
import xml.etree.ElementTree as ET
from collections import Counter, defaultdict

HERE = os.path.dirname(os.path.abspath(__file__))
ENGINE = os.path.dirname(HERE)
if HERE not in sys.path:
    sys.path.insert(0, HERE)
if ENGINE not in sys.path:
    sys.path.insert(0, ENGINE)
import auditcommon
from contractaudit_routes import (
    _make_candidate,
    _match_balanced_brace,
    _methods_compatible,
    _proxy_rewrites,
    _py_resolve_str,
    _py_str,
    _py_string_consts,
    _routes_match,
    _site,
    detect_routes_and_payloads,
    directed_pair_id,
    normalize_route,
)
from deadcodeaudit_scan import _is_in_area
from pylib.shellline import walk as shellwalk
from ssotaudit_scan import _py_call_name, prepare_files

PER_FILE = 4
PER_DETECTOR = 24

EXTRA_EXTS = frozenset({
    '.env', '.yaml', '.yml', '.toml', '.json', '.ini', '.cfg', '.conf',
    '.service', '.plist', '.dockerfile',
})
EXTRA_NAMES = frozenset({
    'dockerfile', '.env', '.env.example', '.env.sample', '.env.local', '.env.template',
    'docker-compose.yml', 'docker-compose.yaml', 'compose.yml', 'compose.yaml',
    'procfile', 'makefile', 'justfile',
})

DET_PRIORITY = {
    'route-drift': 0,
    'payload-key-drift': 1,
    'cli-flag-drift': 2,
    'env-name-drift': 3,
}

AMBIENT_ENV = frozenset({
    'PATH', 'HOME', 'USER', 'LOGNAME', 'SHELL', 'PWD', 'OLDPWD', 'TMPDIR', 'TEMP', 'TMP',
    'LANG', 'LC_ALL', 'LC_CTYPE', 'TERM', 'TZ', 'EDITOR', 'VISUAL', 'PAGER', 'HOSTNAME',
    'HOST', 'PORT', 'NODE_ENV', 'DEBUG', 'VERBOSE', 'CI', 'USERPROFILE', 'DISPLAY',
    'COLORTERM', 'NO_COLOR', 'FORCE_COLOR', 'IFS', 'OPTIND', 'OPTARG', 'RANDOM', 'SECONDS',
    'LINENO', 'UID', 'EUID', 'PPID', 'SHLVL', 'REPLY', 'COLUMNS', 'LINES', 'PYTHONPATH',
    'NODE_PATH', 'LD_LIBRARY_PATH', 'DYLD_LIBRARY_PATH', 'HTTP_PROXY', 'HTTPS_PROXY',
    'NO_PROXY', 'SSL_CERT_FILE', 'SSL_CERT_DIR', 'VIRTUAL_ENV', 'CONDA_PREFIX',
})
AMBIENT_PREFIXES = ('XDG_', 'GH_', 'GITHUB_', 'GIT_', 'CI_', 'RUNNER_', 'ACTIONS_', 'LC_', 'SSH_', 'BASH_')
UPPER_ENV_RE = re.compile(r'^[A-Z][A-Z0-9_]{2,}$')
UNIVERSAL_FLAGS = frozenset({'--help', '--version', '--'})

__all__ = [
    'EXTRA_EXTS', 'EXTRA_NAMES', 'PER_DETECTOR', 'PER_FILE',
    'directed_pair_id', 'normalize_route', 'scan', 'verify_witness',
]


def _is_ambient_env(name):
    return name in AMBIENT_ENV or name.startswith(AMBIENT_PREFIXES)


def _strip_quotes(s):
    s = s.strip()
    return s[1:-1] if len(s) >= 2 and s[0] == s[-1] and s[0] in ('"', "'", '`') else s


def _resolve_script_path(raw_parts, caller_path, all_paths):
    """Uniquely resolve a script path by exact path, caller-relative path, or unique suffix tuple."""
    if not raw_parts:
        return None
    norm = posixpath.normpath('/'.join(raw_parts).replace('\\', '/'))
    if norm.startswith('/') or norm == '.':
        return None
    if norm in all_paths:
        return norm
    caller_dir = posixpath.dirname(caller_path)
    if caller_dir:
        rel = posixpath.normpath(posixpath.join(caller_dir, norm))
        if rel in all_paths:
            return rel
    segs = tuple(p for p in norm.split('/') if p and p != '.')
    if not segs or '..' in segs:
        return None
    hits = [
        p for p in sorted(all_paths)
        if len(p.split('/')) >= len(segs) and tuple(p.split('/'))[-len(segs):] == segs
    ]
    return hits[0] if len(hits) == 1 else None


# ---------------------------------------------------------------------------
# CLI flag extraction & drift (Detector 3)
# ---------------------------------------------------------------------------

def _allowed_cli_flags(parser, subcmd):
    if subcmd and subcmd in parser['subflags']:
        return parser['subflags'][subcmd] | parser['rootFlags']
    return parser['flags']


def _cli_flag_accepted(parser, subcmd, flag):
    if flag in _allowed_cli_flags(parser, subcmd):
        return True
    in_other_sub = subcmd in parser['subflags'] and flag in parser['flags']
    return not in_other_sub and flag in parser['text']


def _extract_cli_parser(pf):
    """Return {'flags': set, 'rootFlags': set, 'subflags': dict, 'line': int, 'symbol': str, 'text': str} or None if open/not a parser."""
    sf, text = pf.sf, pf.sf.text
    if sf.lang == 'python' and pf.py_tree:
        if re.search(r'\bparse_known_(?:intermixed_)?args\b', text):
            return None
        flags, root_flags, subflags, sub_vars, parser_line = set(), set(), defaultdict(set), {}, None
        for node in ast.walk(pf.py_tree):
            if (isinstance(node, ast.Assign) and len(node.targets) == 1 and isinstance(node.targets[0], ast.Name)
                    and isinstance(node.value, ast.Call) and _py_call_name(node.value, {}).endswith('add_parser')
                    and node.value.args and (sname := _py_str(node.value.args[0]))):
                sub_vars[node.targets[0].id] = sname
            if isinstance(node, ast.Call) and _py_call_name(node, {}).endswith('add_argument') and node.args:
                parser_line = parser_line or node.lineno
                owner = node.func.value.id if isinstance(node.func, ast.Attribute) and isinstance(node.func.value, ast.Name) else ''
                bool_opt = any(kw.arg == 'action' and 'BooleanOptionalAction' in ast.unparse(kw.value) for kw in node.keywords)
                found_any = False
                for a in node.args:
                    if (s := _py_str(a)) is None:
                        continue
                    found_any = True
                    if s.startswith('--'):
                        flags.add(s)
                        (subflags[sub_vars[owner]] if owner in sub_vars else root_flags).add(s)
                        if bool_opt and not s.startswith('--no-'):
                            nf = '--no-' + s[2:]
                            flags.add(nf)
                            (subflags[sub_vars[owner]] if owner in sub_vars else root_flags).add(nf)
                if not found_any:
                    return None
        if parser_line is None:
            disp_flags = set()
            for node in ast.walk(pf.py_tree):
                if isinstance(node, ast.Call) and isinstance(node.func, ast.Attribute) and node.func.attr in ('endswith', 'startswith') and node.args:
                    elts = node.args[0].elts if isinstance(node.args[0], (ast.Tuple, ast.List)) else [node.args[0]]
                    for el in elts:
                        if (s := _py_str(el)) and s.startswith('--'):
                            disp_flags.add(s.split('=', 1)[0])
                            parser_line = parser_line or node.lineno
                elif isinstance(node, ast.Compare) and any(isinstance(op, ast.In) for op in node.ops) and node.comparators:
                    comp = node.comparators[0]
                    if isinstance(comp, (ast.Tuple, ast.List, ast.Set)):
                        lits = [_py_str(el) for el in comp.elts]
                        if lits and all(isinstance(x, str) and x.startswith('--') for x in lits):
                            disp_flags.update(x.split('=', 1)[0] for x in lits)
                            parser_line = parser_line or node.lineno
            if not disp_flags:
                return None
            flags = disp_flags
        return {'flags': flags, 'rootFlags': root_flags, 'subflags': dict(subflags), 'line': parser_line or 1,
                'symbol': '<parser>', 'text': pf.cleaned_text}

    if sf.lang in ('javascript', 'typescript'):
        pa = re.search(r'\bparseArgs\(\s*(\{)', pf.cleaned_text)
        if not pa or (be := _match_balanced_brace(pf.cleaned_text, pa.start(1))) <= pa.start(1):
            return None
        body = pf.cleaned_text[pa.start(1):be + 1]
        if re.search(r'\bstrict\s*:\s*false\b', body):
            return None
        om = re.search(r'\boptions\s*:\s*(\{)', body)
        if not om or (obe := _match_balanced_brace(body, om.start(1))) <= om.start(1):
            return None
        flags = {
            '--' + km.group(1)
            for km in re.finditer(r'(?:^|[,{])\s*["\']?([A-Za-z][A-Za-z0-9_-]*)["\']?\s*:\s*\{', body[om.start(1) + 1:obe])
        }
        if not flags:
            return None
        return {'flags': flags, 'rootFlags': set(), 'subflags': {},
                'line': pf.cleaned_text.count('\n', 0, pa.start()) + 1, 'symbol': 'parseArgs', 'text': pf.cleaned_text}

    if sf.lang == 'shell':
        # Bail out when the script forwards arguments.
        if re.search(r'"?\$@"|\$\*|\$\{@:|\$\{args\[@\]\}', text):
            return None
        code = '\n'.join(pf.shell_codes.get(i, '') for i in range(1, len(sf.lines) + 1)) if pf.shell_codes else text
        shell_text = '\n'.join(
            sf.lines[i - 1][:len(pf.shell_codes[i])] if i in pf.shell_codes else ''
            for i in range(1, len(sf.lines) + 1)
        ) if pf.shell_codes else pf.cleaned_text
        case_m = re.search(r'\bcase\s+"?\$\{?(?:1|arg|opt|flag)(?::-[^}]*)?\}?"?\s+in\b(.*?)\besac\b', text, re.DOTALL)
        if not case_m:
            return None
        cbody = case_m.group(1)
        if not re.search(r'(?:-\*|\*)\)[\s\S]{0,120}?(?:exit|return|die|usage|error|unknown)', cbody, re.IGNORECASE):
            return None
        flags = set()
        for arm in re.finditer(r'^\s*(--[A-Za-z0-9_.*=|/-]+)\)', cbody, re.MULTILINE):
            for tok in arm.group(1).split('|'):
                tok = tok.strip().split('=', 1)[0].rstrip('*')
                if tok.startswith('--') and len(tok) > 2:
                    flags.add(tok)
        if not flags or not code:
            return None
        return {'flags': flags, 'rootFlags': set(), 'subflags': {},
                'line': text.count('\n', 0, case_m.start()) + 1, 'symbol': 'case', 'text': shell_text}
    return None


def _py_extract_argv_parts(node, consts):
    """Extract (path_parts, flags, subcommand) from a subprocess argv list."""
    if not isinstance(node, (ast.List, ast.Tuple)) or not node.elts:
        return None, [], ''

    def path_segs(el):
        if (s := _py_resolve_str(el, consts)) is not None:
            return [p for p in s.split('/') if p]
        if isinstance(el, ast.Call) and _py_call_name(el, {}).endswith(('join', 'Path', 'str')):
            out = []
            for a in el.args:
                if not isinstance(a, ast.Name) and (sub := path_segs(a)):
                    out.extend(sub)
            return out or None
        if isinstance(el, ast.BinOp) and isinstance(el.op, ast.Div):
            left = path_segs(el.left) or []
            right = path_segs(el.right)
            return (left + right) if right else None
        return None

    first = _py_str(node.elts[0]) or ast.unparse(node.elts[0])
    start = 1 if len(node.elts) > 1 and any(tok in first for tok in ('python', 'sys.executable', 'bash', 'sh', 'node', 'env')) else 0
    parts = path_segs(node.elts[start])
    if not parts:
        return None, [], ''
    flags, subcmd = [], ''
    for el in node.elts[start + 1:]:
        if (s := _py_str(el)) is None:
            continue
        if s.startswith('--'):
            flags.append(s.split('=', 1)[0])
        elif not subcmd and re.fullmatch(r'[a-z][a-z0-9_-]*', s):
            subcmd = s
    return parts, flags, subcmd


def _collect_cli_calls(prepared, all_paths):
    calls = []
    for pf in prepared:
        if not pf.sf.production:
            continue
        path = pf.sf.path
        if pf.sf.lang == 'python' and pf.py_tree:
            consts = _py_string_consts(pf.py_tree)
            for node in ast.walk(pf.py_tree):
                if isinstance(node, ast.Call) and node.args and _py_call_name(node, {}) in (
                    'subprocess.run', 'subprocess.Popen', 'subprocess.check_output',
                    'subprocess.call', 'subprocess.check_call', 'run', 'Popen', 'check_output',
                ):
                    parts, flags, subcmd = _py_extract_argv_parts(node.args[0], consts)
                    if parts and flags and (target := _resolve_script_path(parts, path, all_paths)):
                        for fl in flags:
                            calls.append({'caller': path, 'symbol': '<module>', 'line': node.lineno,
                                          'target': target, 'flag': fl, 'subcmd': subcmd})
        elif pf.sf.lang in ('javascript', 'typescript'):
            pat = re.compile(r'\b(?:execFile|execFileSync|spawn|spawnSync)\(\s*([\'"][^\'"]+[\'"])\s*,\s*\[([^\]]*)\]', re.MULTILINE)
            for m in pat.finditer(pf.cleaned_text):
                prog = _strip_quotes(m.group(1))
                items = [_strip_quotes(x) for x in m.group(2).split(',') if x.strip()]
                if not items:
                    continue
                script_tok, rest = (items[0], items[1:]) if prog in ('node', 'python', 'python3', 'bash', 'sh') else (prog, items)
                if not (target := _resolve_script_path([p for p in script_tok.split('/') if p], path, all_paths)):
                    continue
                ln = pf.cleaned_text.count('\n', 0, m.start()) + 1
                subcmd = next((x for x in rest if re.fullmatch(r'[a-z][a-z0-9_-]*', x)), '')
                for tok in rest:
                    if tok.startswith('--'):
                        calls.append({'caller': path, 'symbol': '<module>', 'line': ln,
                                      'target': target, 'flag': tok.split('=', 1)[0], 'subcmd': subcmd})
        elif pf.sf.lang == 'shell':
            for no, is_code, code, _ in shellwalk(pf.sf.lines):
                if not is_code or not code:
                    continue
                uncommented = pf.sf.lines[no - 1][:len(code)]
                m = re.search(r'(?:^|[;&|]\s*)(?:(?:bash|sh|python3?|node)\s+)?(\./[^\s;|&]+|[A-Za-z0-9_./-]+\.(?:py|sh|js|mjs|cjs|ts))((?:\s+[^;&|]+)+)', uncommented)
                if not m or not (target := _resolve_script_path([p for p in m.group(1).split('/') if p], path, all_paths)):
                    continue
                rest = m.group(2).split()
                subcmd = next((x for x in rest if re.fullmatch(r'[a-z][a-z0-9_-]*', x)), '')
                for tok in rest:
                    if tok.startswith('--'):
                        calls.append({'caller': path, 'symbol': '<module>', 'line': no,
                                      'target': target, 'flag': tok.split('=', 1)[0], 'subcmd': subcmd})
    return calls


def _detect_cli_flags(prepared, all_paths, project):
    parsers = {pf.sf.path: p for pf in prepared if pf.sf.production and (p := _extract_cli_parser(pf)) is not None}
    calls = _collect_cli_calls(prepared, all_paths)
    candidates, seen = [], set()
    for c in calls:
        fl = c['flag']
        if fl in UNIVERSAL_FLAGS or not (parser := parsers.get(c['target'])):
            continue
        if _cli_flag_accepted(parser, c['subcmd'], fl):
            continue
        key = (c['target'], c['caller'], c['line'], fl)
        if key in seen:
            continue
        seen.add(key)
        prod = _site(c['target'], parser['symbol'], parser['line'])
        cons = _site(c['caller'], c['symbol'], c['line'])
        wit = {'script': c['target'], 'flag': fl, 'subcommand': c['subcmd'],
               'callerPath': c['caller'], 'callerLine': c['line']}
        candidates.append(_make_candidate(
            project, 'cli-flag-drift', 'CLI flag', 'Breaks call', 'P1', 92,
            f'{c["target"]}:{fl}', c['subcmd'] or fl, prod, cons,
            f'{c["caller"]} passes unknown flag {fl} to {c["target"]}', wit,
        ))
    return candidates, parsers, calls


# ---------------------------------------------------------------------------
# Environment variable extraction & drift (Detector 4)
# ---------------------------------------------------------------------------

def _edit_distance(a, b):
    if a == b:
        return 0
    la, lb = len(a), len(b)
    if abs(la - lb) > 3:
        return abs(la - lb)
    dp = list(range(lb + 1))
    for i in range(1, la + 1):
        prev, dp[0] = dp[0], i
        for j in range(1, lb + 1):
            cur = dp[j]
            dp[j] = min(dp[j] + 1, dp[j - 1] + 1, prev + (0 if a[i - 1] == b[j - 1] else 1))
            prev = cur
    return dp[lb]


def _env_close(a, b):
    if a == b or '_' not in a or '_' not in b or a.split('_', 1)[0] != b.split('_', 1)[0]:
        return None
    dist, max_len = _edit_distance(a, b), max(len(a), len(b))
    ratio = 1.0 - (dist / max_len)
    return (dist, -ratio) if dist <= max(2, max_len // 5) and ratio >= 0.70 else None


def _collect_env_facts(files, prepared, all_paths):
    writers, readers, launchers = defaultdict(list), defaultdict(list), []
    pf_by_path = {pf.sf.path: pf for pf in prepared}

    for sf in files:
        if not sf.production:
            continue
        path, base = sf.path, os.path.basename(sf.path).lower()
        ext = os.path.splitext(base)[1]
        if base.startswith('.env'):
            for no, line in enumerate(sf.lines, 1):
                if (m := re.match(r'^\s*(?:export\s+)?([A-Z][A-Z0-9_]{2,})\s*=', line)) and not _is_ambient_env(m.group(1)):
                    writers[m.group(1)].append(_site(path, m.group(1), no))
        elif base == 'dockerfile' or ext == '.dockerfile':
            for no, line in enumerate(sf.lines, 1):
                if re.match(r'^\s*(?:ENV|ARG)\s+', line):
                    for km in re.finditer(r'(?:^|\s)([A-Z][A-Z0-9_]{2,})(?:=|\s|$)', re.sub(r'^\s*(?:ENV|ARG)\s+', '', line)):
                        if not _is_ambient_env(km.group(1)):
                            writers[km.group(1)].append(_site(path, km.group(1), no))
        elif ext in ('.yml', '.yaml'):
            in_env, env_indent = False, -1
            for no, line in enumerate(sf.lines, 1):
                if not line.strip() or line.lstrip().startswith('#'):
                    continue
                ind = len(line) - len(line.lstrip())
                if re.match(r'^\s*environment\s*:\s*$', line):
                    in_env, env_indent = True, ind
                elif in_env and ind <= env_indent:
                    in_env = False
                elif in_env and (m := re.match(r'^\s*(?:-\s*)?([A-Z][A-Z0-9_]{2,})\s*(?:[:=]|$)', line)) and not _is_ambient_env(m.group(1)):
                    writers[m.group(1)].append(_site(path, m.group(1), no))
        elif ext == '.service':
            for no, line in enumerate(sf.lines, 1):
                if re.match(r'^\s*Environment\s*=', line):
                    for km in re.finditer(r'([A-Z][A-Z0-9_]{2,})=', line):
                        if not _is_ambient_env(km.group(1)):
                            writers[km.group(1)].append(_site(path, km.group(1), no))
        elif ext == '.plist':
            try:
                root = ET.fromstring(sf.text)
            except ET.ParseError:
                continue
            for d in root.iter('dict'):
                children = list(d)
                for idx, el in enumerate(children[:-1]):
                    if el.tag == 'key' and el.text == 'EnvironmentVariables' and children[idx + 1].tag == 'dict':
                        for k_el in children[idx + 1]:
                            if k_el.tag == 'key' and k_el.text and UPPER_ENV_RE.fullmatch(k_el.text) and not _is_ambient_env(k_el.text):
                                ln = next((i for i, l in enumerate(sf.lines, 1) if k_el.text in l), 1)
                                writers[k_el.text].append(_site(path, k_el.text, ln))
        elif ext in ('.toml', '.ini', '.cfg', '.conf'):
            for no, line in enumerate(sf.lines, 1):
                if (m := re.match(r'^\s*([A-Z][A-Z0-9_]{2,})\s*=', line)) and '_' in m.group(1) and not _is_ambient_env(m.group(1)):
                    writers[m.group(1)].append(_site(path, m.group(1), no))
        elif sf.lang == 'python' and path in pf_by_path and pf_by_path[path].py_tree:
            tree = pf_by_path[path].py_tree
            consts = _py_string_consts(tree)
            for node in ast.walk(tree):
                if isinstance(node, ast.Assign):
                    for t in node.targets:
                        if (isinstance(t, ast.Subscript) and ast.unparse(t.value) == 'os.environ'
                                and (k := _py_str(t.slice)) and UPPER_ENV_RE.fullmatch(k) and not _is_ambient_env(k)):
                            writers[k].append(_site(path, k, node.lineno))
                elif isinstance(node, ast.Subscript) and ast.unparse(node.value) == 'os.environ' and not isinstance(getattr(node, 'ctx', None), ast.Store):
                    if (k := _py_str(node.slice)) and UPPER_ENV_RE.fullmatch(k) and not _is_ambient_env(k):
                        readers[k].append(_site(path, k, node.lineno))
                elif isinstance(node, ast.Call):
                    cname = _py_call_name(node, {})
                    if cname in ('os.getenv', 'os.environ.get') and node.args:
                        if (k := _py_str(node.args[0])) and UPPER_ENV_RE.fullmatch(k) and not _is_ambient_env(k):
                            readers[k].append(_site(path, k, node.lineno))
                    elif cname in ('subprocess.run', 'subprocess.Popen', 'subprocess.check_output', 'subprocess.call') and node.args:
                        parts, _, _ = _py_extract_argv_parts(node.args[0], consts)
                        if parts and (target := _resolve_script_path(parts, path, all_paths)):
                            for kw in node.keywords:
                                if kw.arg == 'env' and isinstance(kw.value, ast.Dict):
                                    env_map = {}
                                    for dk in kw.value.keys:
                                        if (ks := _py_str(dk)) and UPPER_ENV_RE.fullmatch(ks) and not _is_ambient_env(ks):
                                            s = _site(path, ks, node.lineno)
                                            env_map[ks] = s
                                            writers[ks].append(s)
                                    if env_map:
                                        launchers.append({'launcher': path, 'target': target, 'env': env_map})
        elif sf.lang in ('javascript', 'typescript'):
            txt = pf_by_path[path].cleaned_text if path in pf_by_path else sf.text
            for m in re.finditer(r'\b(?:process\.env|import\.meta\.env)(?:\.([A-Z][A-Z0-9_]{2,})|\[\s*[\'"]([A-Z][A-Z0-9_]{2,})[\'"]\s*\])(\s*=(?!=))?', txt):
                name = m.group(1) or m.group(2)
                if not _is_ambient_env(name):
                    (writers if m.group(3) else readers)[name].append(_site(path, name, txt.count('\n', 0, m.start()) + 1))
        elif sf.lang == 'go':
            txt = pf_by_path[path].cleaned_text if path in pf_by_path else sf.text
            for m in re.finditer(r'\bos\.(Getenv|LookupEnv|Setenv)\(\s*"([A-Z][A-Z0-9_]{2,})"', txt):
                if not _is_ambient_env(m.group(2)):
                    (writers if m.group(1) == 'Setenv' else readers)[m.group(2)].append(_site(path, m.group(2), txt.count('\n', 0, m.start()) + 1))
        elif sf.lang == 'shell':
            assigned_local = set()
            for no, is_code, code, _ in shellwalk(sf.lines):
                if not is_code or not code:
                    continue
                raw = sf.lines[no - 1][:len(code)]
                if (em := re.match(r'^\s*export\s+([A-Z][A-Z0-9_]{2,})=', raw)):
                    if not _is_ambient_env(em.group(1)):
                        writers[em.group(1)].append(_site(path, em.group(1), no))
                    continue
                if (lm := re.match(r'^\s*((?:[A-Z][A-Z0-9_]{2,}=\S+\s+)+)(?:(?:bash|sh|python3?|node)\s+)?(\./[^\s;&|]+|[A-Za-z0-9_./-]+\.(?:py|sh|js|mjs|cjs|ts))\b', raw)):
                    target = _resolve_script_path([p for p in lm.group(2).split('/') if p], path, all_paths)
                    env_map = {}
                    for vm in re.finditer(r'([A-Z][A-Z0-9_]{2,})=', lm.group(1)):
                        if not _is_ambient_env(vm.group(1)):
                            s = _site(path, vm.group(1), no)
                            env_map[vm.group(1)] = s
                            writers[vm.group(1)].append(s)
                    if target and env_map:
                        launchers.append({'launcher': path, 'target': target, 'env': env_map})
                    continue
                if (am := re.match(r'^\s*(?:local\s+|readonly\s+)?([A-Z][A-Z0-9_]{2,})=', raw)):
                    assigned_local.add(am.group(1))
                for rm in re.finditer(r'\$\{?([A-Z][A-Z0-9_]{2,})(?=[^A-Za-z0-9_]|$)', raw):
                    if rm.group(1) not in assigned_local and not _is_ambient_env(rm.group(1)):
                        readers[rm.group(1)].append(_site(path, rm.group(1), no))
    return writers, readers, launchers


def _mutual_best_pairs(left_names, right_names):
    best_l = {}
    for w in left_names:
        ms = sorted((sc, r) for r in right_names if (sc := _env_close(w, r)) is not None)
        if ms and (len(ms) == 1 or ms[0][0] < ms[1][0]):
            best_l[w] = ms[0][1]
    best_r = {}
    for r in right_names:
        ms = sorted((sc, w) for w in left_names if (sc := _env_close(w, r)) is not None)
        if ms and (len(ms) == 1 or ms[0][0] < ms[1][0]):
            best_r[r] = ms[0][1]
    return [(w, r) for w, r in sorted(best_l.items()) if best_r.get(r) == w]


def _detect_env_drift(files, prepared, all_paths, project):
    writers, readers, launchers = _collect_env_facts(files, prepared, all_paths)
    candidates, seen = [], set()

    for lch in launchers:
        target = lch['target']
        child_reads = {k: [s for s in v if s['path'] == target] for k, v in readers.items()}
        child_reads = {k: v for k, v in child_reads.items() if v}
        l_only = sorted(set(lch['env']) - set(child_reads))
        c_only = sorted(set(child_reads) - set(lch['env']))
        for w, r in _mutual_best_pairs(l_only, c_only):
            prod, cons = lch['env'][w], child_reads[r][0]
            key = (w, r, prod['path'], cons['path'])
            if key not in seen:
                seen.add(key)
                wit = {'subtype': 'launcher-child', 'writtenName': w, 'readName': r,
                       'producerPath': prod['path'], 'consumerPath': cons['path']}
                candidates.append(_make_candidate(
                    project, 'env-name-drift', 'Env/config', 'Incompatible response', 'P2', 85,
                    f'{w}->{r}', 'launcher-child', prod, cons,
                    f'launcher {lch["launcher"]} sets {w} but child {target} reads {r}', wit,
                ))

    written_only = sorted(set(writers) - set(readers))
    read_only = sorted(set(readers) - set(writers))
    for w, r in _mutual_best_pairs(written_only, read_only):
        prod, cons = writers[w][0], readers[r][0]
        key = (w, r, prod['path'], cons['path'])
        if key not in seen:
            seen.add(key)
            wit = {'subtype': 'two-orphan', 'writtenName': w, 'readName': r,
                   'producerPath': prod['path'], 'consumerPath': cons['path']}
            candidates.append(_make_candidate(
                project, 'env-name-drift', 'Env/config', 'Incompatible response', 'P2', 75,
                f'{w}->{r}', 'two-orphan', prod, cons,
                f'written-only env {w} matches read-only env {r}', wit,
            ))
    return candidates, writers, readers


# ---------------------------------------------------------------------------
# Public scan & witness replay entry points
# ---------------------------------------------------------------------------

def _run_all(files, project):
    sorted_files = sorted(files, key=lambda f: f.path)
    all_paths = {f.path for f in sorted_files if f.production}
    code_files = [f for f in sorted_files if f.production and f.lang in ('python', 'javascript', 'typescript', 'shell', 'go')]
    prepared, parse_errors = prepare_files(code_files)
    route_cands, server_routes, client_calls = detect_routes_and_payloads(prepared, _proxy_rewrites(sorted_files), project)
    cli_cands, cli_parsers, cli_calls = _detect_cli_flags(prepared, all_paths, project)
    env_cands, env_writers, env_readers = _detect_env_drift(sorted_files, prepared, all_paths, project)
    all_cands = sorted(
        route_cands + cli_cands + env_cands,
        key=lambda c: (DET_PRIORITY[c['detector']], -c['score'], c['path'], c['line'], c['channel'], c['slot'], c['id']),
    )
    return {
        'candidates': all_cands, 'prepared': prepared, 'parseErrors': parse_errors, 'allPaths': all_paths,
        'serverRoutes': server_routes, 'clientCalls': client_calls,
        'cliParsers': cli_parsers, 'cliCalls': cli_calls,
        'envWriters': env_writers, 'envReaders': env_readers,
    }


def scan(files, project, *, area=None, exclude_ids=None, fingerprints=None, unbounded=False):
    """Run all 4 detectors over the whole repo, filter by --area after matching, then apply quotas."""
    run = _run_all(files, project)
    dropped, all_cands = Counter(), run['candidates']
    if area:
        kept = []
        for c in all_cands:
            if _is_in_area(c['producer']['path'], area) or _is_in_area(c['consumer']['path'], area):
                kept.append(c)
            else:
                dropped['areaFiltered'] += 1
        all_cands = kept
    total = len(all_cands)
    actionable, handled = (
        auditcommon.filter_handled(all_cands, exclude_ids or frozenset(), fingerprints)
        if (exclude_ids or fingerprints) else (all_cands, 0)
    )
    if unbounded:
        candidates = actionable
    else:
        candidates, by_path, by_det = [], Counter(), Counter()
        for item in actionable:
            if by_path[item['path']] >= PER_FILE:
                dropped['fileQuota'] += 1
            elif by_det[item['detector']] >= PER_DETECTOR:
                dropped['detectorQuota'] += 1
            else:
                by_path[item['path']] += 1
                by_det[item['detector']] += 1
                candidates.append(item)
    return {
        'candidates': candidates,
        'coverage': {
            'scannedFiles': len([f for f in files if f.production]),
            'parseErrors': run['parseErrors'],
            'candidateGroupsTotal': total,
            'handledGroups': handled,
            'suppressed': dict(dropped),
        },
    }


def verify_witness(files, project, pair_id, witness, prod_path, cons_path, prod_symbol=None, cons_symbol=None):
    """Replay a stored finding witness at HEAD (unbounded). Returns (status, reason)."""
    det = pair_id.split(':', 1)[0]
    by_path = {f.path: f for f in files}
    for label, p in (('producer', prod_path), ('consumer', cons_path)):
        if not p or p not in by_path:
            return 'Could not verify', f'{label} path {p or "<missing>"} is missing or unreadable'

    run = _run_all(files, project)
    prepared_paths = {pf.sf.path for pf in run['prepared']}
    for label, p in (('producer', prod_path), ('consumer', cons_path)):
        if by_path[p].lang in ('python', 'javascript', 'typescript', 'shell', 'go') and p not in prepared_paths:
            return 'Could not verify', f'{label} path {p} had a parse error'

    if any(c['id'] == pair_id for c in run['candidates']):
        return 'Still present', f'{det} {pair_id} is still detected'

    if det == 'route-drift':
        norm_path, method = witness.get('normPath', ''), witness.get('method', '')
        if not norm_path or not method:
            return 'Could not verify', 'incomplete route-drift witness'
        cli_hits = [c for c in run['clientCalls'] if c['path'] == cons_path and c['normPath'] == norm_path and c['method'] == method]
        srv_hits = [r for r in run['serverRoutes'] if _routes_match(norm_path, r['normPath'])]
        if not cli_hits:
            return 'Could not verify', f'client call {method} {norm_path} not found in {cons_path}'
        if any(_methods_compatible(method, r['methods']) for r in srv_hits):
            return 'Verified', f'route {method} {norm_path} now matches server handler'
        if srv_hits:
            return 'Still present', f'route {norm_path} still lacks compatible method {method}'
        return 'Still present', f'route {method} {norm_path} still has no server handler'

    if det == 'payload-key-drift':
        norm_path, method, key, subtype = (witness.get(k, '') for k in ('normPath', 'method', 'key', 'subtype'))
        if not norm_path or not method or not key:
            return 'Could not verify', 'incomplete payload-key-drift witness'
        srv_hits = [r for r in run['serverRoutes'] if _routes_match(norm_path, r['normPath']) and _methods_compatible(method, r['methods'])]
        cli_hits = [c for c in run['clientCalls'] if _routes_match(c['normPath'], norm_path) and c['method'] == method and c['path'] in (prod_path, cons_path)]
        if len(srv_hits) != 1 or len(cli_hits) != 1:
            return 'Could not verify', f'route {method} {norm_path} is missing or ambiguous'
        srv, cli = srv_hits[0], cli_hits[0]
        pl = srv['payload']
        if subtype in ('missing-request-key', 'rejected-request-key'):
            if cli['reqOpen'] or pl['reqOpen']:
                return 'Could not verify', f'request shape for {method} {norm_path} is open'
            if subtype == 'missing-request-key' and key in pl['reqRequired'] and key not in cli['reqKeys']:
                return 'Still present', f'request still omits required key {key!r}'
            if subtype == 'rejected-request-key' and pl['reqClosed'] and key in (cli['reqKeys'] - (pl['reqRequired'] | pl['reqOptional'])):
                return 'Still present', f'request still sends rejected key {key!r}'
            return 'Verified', f'request key {key!r} is now aligned on {method} {norm_path}'
        if subtype == 'unemitted-response-key':
            if cli['respOpen'] or pl['respOpen']:
                return 'Could not verify', f'response shape for {method} {norm_path} is open'
            if key in (cli['respKeys'] - pl['respKeys']):
                return 'Still present', f'client still reads unemitted response key {key!r}'
            return 'Verified', f'response key {key!r} is now aligned on {method} {norm_path}'
        return 'Could not verify', f'unknown payload-key-drift subtype {subtype!r}'

    if det == 'cli-flag-drift':
        script, flag, subcmd = witness.get('script', prod_path), witness.get('flag', ''), witness.get('subcommand', '')
        if not script or not flag:
            return 'Could not verify', 'incomplete cli-flag-drift witness'
        if not (parser := run['cliParsers'].get(script)):
            return 'Could not verify', f'parser in {script} is missing or open'
        accepted = _cli_flag_accepted(parser, subcmd, flag)
        still_passed = any(
            c['target'] == script and c['caller'] == cons_path and c['flag'] == flag and c['subcmd'] == subcmd
            for c in run['cliCalls']
        )
        if still_passed and not accepted:
            return 'Still present', f'{cons_path} still passes unknown flag {flag} to {script}'
        if accepted:
            return 'Verified', f'{script} now accepts flag {flag}'
        if any(c['target'] == script and c['caller'] == cons_path for c in run['cliCalls']) or os.path.basename(script) in by_path[cons_path].text:
            return 'Verified', f'{cons_path} no longer passes unknown flag {flag} to {script}'
        return 'Could not verify', f'{cons_path} no longer references {script}'

    if det == 'env-name-drift':
        w_name, r_name = witness.get('writtenName', ''), witness.get('readName', '')
        if not w_name or not r_name:
            return 'Could not verify', 'incomplete env-name-drift witness'
        writers, readers = run['envWriters'], run['envReaders']
        if (any(s['path'] == prod_path for s in writers.get(w_name, ()))
                and any(s['path'] == cons_path for s in readers.get(r_name, ()))):
            return 'Still present', f'env mismatch {w_name} -> {r_name} still present'
        for canon in (w_name, r_name):
            if (any(s['path'] == prod_path for s in writers.get(canon, ()))
                    and any(s['path'] == cons_path for s in readers.get(canon, ()))):
                return 'Verified', f'env variable aligned on {canon}'
        return 'Could not verify', f'env witness {w_name} -> {r_name} no longer resolves unambiguously'

    return 'Could not verify', f'unknown detector {det}'

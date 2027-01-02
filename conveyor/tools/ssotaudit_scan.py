# SPDX-License-Identifier: Apache-2.0
"""Detectors and structural extractors for conveyor/tools/ssotaudit.py.

Implements the three generic, language-agnostic SSOT drift detectors using Python 3 stdlib
(with optional read-only `ast-grep --stdin` call-site confirmation when available):
  1. duplicate-helper: normalized token-shingle clustering of helper functions across files.
  2. diverged-contract: repeated or diverged constants, enums, and state-contract definitions.
  3. wrapper-bypass: direct raw-primitive calls bypassing a repo-local canonical wrapper module.
"""
import ast
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
from dataclasses import dataclass

HERE = os.path.dirname(os.path.abspath(__file__))
ENGINE = os.path.dirname(HERE)
if ENGINE not in sys.path:
    sys.path.insert(0, ENGINE)
from pylib.shellline import walk as shellwalk

MAX_LOCS = 8
SHINGLE_K = 5
MIN_FUNC_LINES = 5
MIN_FUNC_TOKENS = 20
SIMILARITY_MIN = 0.65
MAX_SHINGLE_DF = 25
MAX_WRAPPER_LINES = 60

FAMILY = {'javascript': 'js', 'typescript': 'js', 'kotlin': 'java'}
BRACE_LANGS = frozenset({'javascript', 'typescript', 'go', 'rust', 'java', 'kotlin', 'c', 'csharp', 'php', 'swift'})
AST_GREP_LANG = {'javascript': 'javascript', 'typescript': 'typescript', 'go': 'go', 'rust': 'rust'}

KEYWORDS = frozenset({
    'if', 'else', 'elif', 'for', 'while', 'do', 'switch', 'case', 'default', 'match', 'try',
    'catch', 'except', 'finally', 'throw', 'raise', 'return', 'yield', 'break', 'continue',
    'in', 'not', 'and', 'or', 'is', 'as', 'with', 'from', 'import', 'export', 'const', 'let',
    'var', 'local', 'readonly', 'async', 'await', 'new', 'delete', 'typeof', 'instanceof',
    'true', 'false', 'null', 'none', 'nil', 'undefined', 'then', 'fi', 'done', 'esac', 'end',
    'func', 'fn', 'def', 'function', 'class', 'struct', 'enum', 'pub', 'defer', 'go', 'select',
})
STOP_CONSTANTS = frozenset({
    'HERE', 'ROOT', 'BASE', 'DIR', 'PATH', 'ENV', 'TMP', 'TEMP', 'TEST', 'MAIN', 'NAME', 'TYPE',
    'KIND', 'CODE', 'DATA', 'ARGS', 'OPTS', 'LINE', 'TEXT', 'FILE', 'FILES', 'MODE', 'FLAG',
    'TRUE', 'FALSE', 'NONE', 'NULL', 'SELF', 'THIS', 'SPEC', 'TOOL', 'ENGINE', 'VERSION',
    'DEBUG', 'VERBOSE', 'COLORS', 'STYLES', 'THEME', 'WIDTH', 'HEIGHT', 'SPDX', 'LICENSE',
    'VALUE', 'ERROR', 'ITEMS', 'COUNT', 'INDEX', 'TOTAL', 'TITLE', 'LABEL', 'QUERY', 'FIELD',
    'ENTRY', 'START', 'MATCH', 'REGEX', 'WORDS', 'LINES', 'TESTS', 'PATHS', 'NAMES', 'TYPES',
    'EMPTY', 'FIRST', 'OTHER', 'SHORT', 'VALID', 'RESET', 'CLOSE', 'WRITE', 'CHECK', 'RULES',
})
GENERIC_FUNCS = frozenset({
    'main', 'run', 'init', 'setup', 'teardown', 'handler', 'handle', 'index', 'app', 'start',
    'stop', 'close', 'open', 'get', 'set', 'read', 'write', 'load', 'save', 'parse', 'format',
    'check', 'test', 'render', 'update', 'create', 'delete', 'process', 'execute', 'call',
    'history', 'doctor', 'status', 'clean', 'reset', 'build', 'wait', 'list', 'show', 'help',
    'print', 'dump', 'copy', 'move', 'send', 'find', 'scan', 'walk', 'emit', 'eval', 'exec',
    'exit', 'kill', 'poll', 'step', 'next', 'prev', 'push', 'pull', 'lock', 'unlock',
})
WRAPPER_HINTS = re.compile(
    r'(portable|compat|wrap|safe|atomic|client|http|fetch|fs|io|storage|exec|cmd|proc|'
    r'util|helper|common|guard|table|flush|fsync|sync|file|path|net|request|db|sql)',
    re.IGNORECASE,
)
CONTROL_KEYWORDS = frozenset({'if', 'for', 'while', 'switch', 'catch', 'with', 'else', 'return', 'match', 'loop'})

CLIKE_SCAN = re.compile(
    r'//[^\n]*|/\*[\s\S]*?\*/|"(?:\\.|[^"\\\n])*"|\'(?:\\.|[^\'\\\n])*\'|`(?:\\.|[^`\\])*`'
)
TOKEN_RE = re.compile(
    r'("""[\s\S]*?"""|\'\'\'[\s\S]*?\'\'\'|"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\'|`(?:\\.|[^`\\])*`'
    r'|\b0[xX][0-9a-fA-F_]+\b|\b\d+(?:\.\d+)?\b'
    r'|\.[A-Za-z_$][A-Za-z0-9_$]*|\b[A-Za-z_$][A-Za-z0-9_$]*\b'
    r'|===|!==|==|!=|<=|>=|&&|\|\||=>|->|::|\+=|-=|\*=|/=|[()\[\]{}.,:;+\-*/%=<>!?&|^~])'
)
BRACE_DEF = re.compile(
    r'^\s*(?:export\s+)?(?:default\s+)?(?:pub(?:\([^)]*\))?\s+)?(?:async\s+)?(?:unsafe\s+)?'
    r'(?:(?:function|func|fn)\s+(?:\([^)]*\)\s*)?([A-Za-z_$]\w*)'
    r'|(?:const|let|var)\s+([A-Za-z_$]\w*)\s*=\s*(?:async\s+)?(?:\([^)]*\)|[A-Za-z_$]\w*)\s*(?::\s*[^=>{]+)?=>\s*\{'
    r'|(?:(?:public|private|protected|static|final|override|virtual|inline)\s+)*[\w<>\[\]*&]+\s+([A-Za-z_$]\w*)\s*\([^;]*\)\s*\{'
    r'|([A-Za-z_$]\w*)\s*\([^;]*\)\s*(?::\s*[^{;]+)?\{)'
)
SHELL_DEF = re.compile(r'^\s*(?:function\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*(?:\(\))?\s*\{')
NON_TEST_SH_DEF = re.compile(r'^\s*(?:function\s+)?(?!t_)[A-Za-z_][A-Za-z0-9_]*\s*(?:\(\))?\s*\{', re.MULTILINE)
CONST_NAME_RE = re.compile(r'^[A-Z][A-Z0-9_]{3,}$')
JS_CONST = re.compile(r'^\s*(?:export\s+)?const\s+([A-Z][A-Z0-9_]{3,})\s*(?::[^=]+)?=\s*(.+?);?\s*$')
JS_ENUM = re.compile(r'(?:export\s+)?(?:const\s+)?enum\s+([A-Za-z_]\w*)\s*\{([^}]*)\}', re.DOTALL)
TS_UNION = re.compile(r'^\s*(?:export\s+)?type\s+([A-Za-z_]\w*)\s*=\s*((?:[\'"][^\'"]+[\'"]\s*\|\s*)+[\'"][^\'"]+[\'"])\s*;?\s*$')
SHELL_CONST = re.compile(r'^(?:readonly\s+|export\s+)?([A-Z][A-Z0-9_]{3,})=([^\s;&|]+|\'[^\']*\'|"[^"$`]*")\s*$')
GO_CONST = re.compile(r'^\s*(?:const\s+)?([A-Z][A-Z0-9_]{3,})\s*(?:[\w.*\[\]]+\s*)?=\s*(.+?)\s*$')
RUST_CONST = re.compile(r'^\s*(?:pub(?:\([^)]*\))?\s+)?const\s+([A-Z][A-Z0-9_]{3,})\s*:[^=]+=\s*(.+?);\s*$')
CLIKE_CONST = re.compile(
    r'^\s*(?:#define\s+|(?:(?:public|private|protected|internal|static|final|const|readonly)\s+)+[\w<>\[\]]+\s+)'
    r'([A-Z][A-Z0-9_]{3,})\s*(?:=\s*)?(.+?);?\s*$'
)
CALL_IDENT_RE = re.compile(r'\b([A-Za-z_$][A-Za-z0-9_$]{3,})\s*\(')
WORD_IDENT_RE = re.compile(r'\b([A-Za-z_$][A-Za-z0-9_$]{3,})\b')

RAW_PRIMITIVES = {
    'python': (
        'os.fsync', 'os.replace', 'os.path.realpath', 'subprocess.run', 'subprocess.Popen',
        'subprocess.check_output', 'subprocess.call', 'subprocess.check_call',
        'urllib.request.urlopen', 'sqlite3.connect', 'shutil.rmtree', 'yaml.load',
        'requests.get', 'requests.post', 'requests.request', 'httpx.get', 'httpx.post',
    ),
    'js': (
        'fetch', 'child_process.execSync', 'child_process.exec', 'child_process.spawn',
        'child_process.spawnSync', 'execSync', 'spawnSync', 'fs.writeFileSync',
        'fs.readFileSync', 'fs.rmSync', 'fs.renameSync', 'fs.realpathSync',
        'axios.get', 'axios.post', 'axios.request',
    ),
    'shell': ('date -d', 'stat -c', 'sed -i', 'readlink -f', 'realpath', 'curl', 'wget', 'flock'),
    'go': (
        'exec.Command', 'exec.CommandContext', 'http.Get', 'http.Post',
        'os.WriteFile', 'os.ReadFile', 'os.RemoveAll', 'filepath.EvalSymlinks', 'sql.Open',
    ),
    'rust': ('Command::new', 'fs::write', 'fs::read_to_string', 'fs::remove_dir_all', 'fs::canonicalize', 'reqwest::get'),
}


@dataclass(frozen=True)
class FuncSpan:
    path: str
    name: str
    line: int
    end_line: int
    code_lines: int


@dataclass(frozen=True)
class FuncItem:
    path: str
    lang: str
    family: str
    name: str
    line: int
    end_line: int
    production: bool
    code_lines: int
    shingles: frozenset
    literal_sig: str


@dataclass(frozen=True)
class FactItem:
    path: str
    subtype: str
    key: str
    raw_name: str
    line: int
    value_json: str
    preview: str
    trivial: bool


@dataclass
class PreparedFile:
    sf: object
    py_tree: object = None
    cleaned_text: str = ''
    masked_text: str = ''
    shell_codes: dict = None


def norm_key(name):
    """Canonical snake_case key from CamelCase, UPPER_SNAKE, or kebab-case."""
    s = re.sub(r'([a-z0-9])([A-Z])', r'\1_\2', name.strip())
    s = re.sub(r'[^A-Za-z0-9]+', '_', s).strip('_').lower()
    return s or name.strip().lower()


def evidence_digest(parts):
    raw = json.dumps(parts, separators=(',', ':'), ensure_ascii=True).encode('utf-8')
    return hashlib.sha256(raw).hexdigest()


def stable_digest(parts):
    return evidence_digest(parts)[:16]


def pair_id(project, kind, key, loc_a, loc_b):
    members = sorted([list(loc_a), list(loc_b)])
    return f'{kind}:{stable_digest([project, kind, key, members])}'


def _pair_ep(path, symbol, line, end_line=None, role=None):
    ep = {'path': path, 'symbol': symbol, 'line': line, 'endLine': line if end_line is None else end_line}
    if role is not None:
        ep['role'] = role
    return ep


def group_id(project, kind, key, members):
    ordered = sorted({tuple(m) for m in members})
    return f'{kind}:{stable_digest([project, kind, key, [list(m) for m in ordered]])}'


def _blank_newlines(seg):
    return ''.join('\n' if c == '\n' else ' ' for c in seg)


def mask_clike(text, keep_strings=False):
    """Blank comments (and optionally string interiors) in C-like/JS/TS/Go/Rust text, preserving newlines."""
    def repl(m):
        seg = m.group(0)
        if seg[0] == '/':
            return _blank_newlines(seg)
        if keep_strings:
            return seg
        return seg[0] + _blank_newlines(seg[1:-1]) + seg[-1]

    return CLIKE_SCAN.sub(repl, text)


def prepare_files(files):
    """Pre-parse and mask each scanned file once; return (prepared, parse_errors)."""
    prepared, parse_errors = [], 0
    for sf in files:
        pf = PreparedFile(sf=sf)
        if sf.lang == 'python':
            try:
                pf.py_tree = ast.parse(sf.text, filename=sf.path)
            except (SyntaxError, ValueError):
                parse_errors += 1
                continue
            pf.cleaned_text = '\n'.join(re.sub(r'(^|\s)#.*$', '', ln) for ln in sf.lines)
            pf.masked_text = pf.cleaned_text
        elif sf.lang in BRACE_LANGS:
            pf.cleaned_text = mask_clike(sf.text, keep_strings=True)
            pf.masked_text = mask_clike(sf.text, keep_strings=False)
        elif sf.lang == 'shell':
            if sf.production or NON_TEST_SH_DEF.search(sf.text):
                pf.shell_codes = {no: code for no, _, code, _ in shellwalk(sf.lines)}
                pf.cleaned_text = '\n'.join(pf.shell_codes.get(i, '') for i in range(1, len(sf.lines) + 1))
                pf.masked_text = pf.cleaned_text
        else:
            continue
        prepared.append(pf)
    return prepared, parse_errors


INTERP_RE = re.compile(r'(\$?\{)([A-Za-z_$][A-Za-z0-9_$]*)([}:])')


def _norm_interp(tok, prev_tok, mapping):
    if tok[0] == '`' or prev_tok in ('f', 'fr', 'rf', 'F', 'FR', 'RF'):
        return INTERP_RE.sub(lambda m: m.group(1) + mapping.get(m.group(2), m.group(2)) + m.group(3), tok)
    return tok


def tokenize_body(body_text):
    """Return (canonical_tokens, literal_signature_sha256) for structural shingle comparison."""
    canon, lits, mapping, prev = [], [], {}, ''
    for m in TOKEN_RE.finditer(body_text):
        tok = m.group(0)
        if tok[0] in ('"', "'", '`'):
            canon.append('STR')
            lits.append('S:' + _norm_interp(tok, prev, mapping))
        elif tok[0].isdigit():
            canon.append('NUM')
            lits.append('N:' + tok)
        elif tok[0] == '.':
            canon.append(tok)
            lits.append(tok)
        elif tok[0].isalpha() or tok[0] in ('_', '$'):
            low = tok.lower()
            slot = low if low in KEYWORDS else mapping.setdefault(tok, f'V{len(mapping)}')
            canon.append(slot)
            lits.append(slot)
        else:
            canon.append(tok)
            lits.append(tok)
        prev = tok
    sig = hashlib.sha256('\x1f'.join(lits).encode('utf-8')).hexdigest()[:16]
    return canon, sig


def make_shingles(tokens):
    if len(tokens) < SHINGLE_K:
        return frozenset()
    out = set()
    for i in range(len(tokens) - SHINGLE_K + 1):
        win = '\x1f'.join(tokens[i:i + SHINGLE_K]).encode('utf-8')
        out.add(hashlib.blake2b(win, digest_size=8).digest())
    return frozenset(out)


def _build_func(sf, name, start, end, cleaned_body):
    if not sf.production and name.startswith(('test_', 't_', 'Test')):
        return None
    if name.startswith('__') and name.endswith('__'):
        return None
    code_lines = sum(1 for ln in cleaned_body.splitlines() if ln.strip())
    if code_lines < MIN_FUNC_LINES:
        return None
    tokens, lit_sig = tokenize_body(cleaned_body)
    if len(tokens) < MIN_FUNC_TOKENS:
        return None
    shingles = make_shingles(tokens)
    if not shingles:
        return None
    return FuncItem(sf.path, sf.lang, FAMILY.get(sf.lang, sf.lang), name, start, end,
                    sf.production, code_lines, shingles, lit_sig)


def _extract_py_funcs(pf):
    sf = pf.sf
    clean_lines = pf.cleaned_text.splitlines()
    items, spans = [], []
    for node in ast.walk(pf.py_tree):
        if not isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
            continue
        end = getattr(node, 'end_lineno', node.lineno)
        body_start = node.body[0].lineno if node.body else node.lineno
        if (node.body and isinstance(node.body[0], ast.Expr)
                and isinstance(node.body[0].value, ast.Constant)
                and isinstance(node.body[0].value.value, str)):
            body_start = getattr(node.body[0], 'end_lineno', body_start) + 1
        body = '\n'.join(clean_lines[body_start - 1:end])
        spans.append(FuncSpan(sf.path, node.name, node.lineno, end, max(1, end - body_start + 1)))
        item = _build_func(sf, node.name, node.lineno, end, body)
        if item:
            items.append(item)
    return items, spans


def _find_brace_end(lines, start_idx):
    depth, started = 0, False
    for idx in range(start_idx, len(lines)):
        for ch in lines[idx]:
            if ch == '{':
                depth += 1
                started = True
            elif ch == '}':
                depth -= 1
                if started and depth == 0:
                    return idx
    return None


def _extract_brace_funcs(pf):
    sf = pf.sf
    masked_lines = pf.masked_text.splitlines()
    clean_lines = pf.cleaned_text.splitlines()
    items, spans = [], []
    for idx, line in enumerate(masked_lines):
        if '{' not in line:
            continue
        m = BRACE_DEF.match(line)
        if not m:
            continue
        name = next((g for g in m.groups() if g), '')
        if not name or name in CONTROL_KEYWORDS:
            continue
        end_idx = _find_brace_end(masked_lines, idx)
        if end_idx is None or end_idx <= idx:
            continue
        spans.append(FuncSpan(sf.path, name, idx + 1, end_idx + 1, max(1, end_idx - idx)))
        body = '\n'.join(clean_lines[idx + 1:end_idx])
        item = _build_func(sf, name, idx + 1, end_idx + 1, body)
        if item:
            items.append(item)
    return items, spans


def _extract_shell_funcs(pf):
    if pf.shell_codes is None:
        return [], []
    sf, codes = pf.sf, pf.shell_codes
    items, spans, n = [], [], len(sf.lines)
    for line_no in range(1, n + 1):
        m = SHELL_DEF.match(codes.get(line_no, ''))
        if not m:
            continue
        depth, end_no = 0, None
        for cur in range(line_no, n + 1):
            c = codes.get(cur, '')
            depth += c.count('{') - c.count('}')
            if depth <= 0:
                end_no = cur
                break
        if end_no is None or end_no < line_no:
            continue
        name = m.group(1)
        spans.append(FuncSpan(sf.path, name, line_no, end_no, max(1, end_no - line_no + 1)))
        if end_no > line_no:
            body = '\n'.join(codes.get(i, '') for i in range(line_no + 1, end_no))
            item = _build_func(sf, name, line_no, end_no, body)
            if item:
                items.append(item)
    return items, spans


def extract_all_funcs(prepared):
    """Extract (FuncItem list for shingling, FuncSpan map by path for wrapper detection)."""
    funcs, spans_by_path = [], {}
    for pf in prepared:
        lang = pf.sf.lang
        if lang == 'python':
            items, spans = _extract_py_funcs(pf)
        elif lang in BRACE_LANGS:
            items, spans = _extract_brace_funcs(pf)
        elif lang == 'shell':
            items, spans = _extract_shell_funcs(pf)
        else:
            continue
        funcs.extend(items)
        if spans:
            spans_by_path[pf.sf.path] = spans
    return funcs, spans_by_path


class UnionFind:
    def __init__(self, n):
        self.parent = list(range(n))

    def find(self, x):
        while self.parent[x] != x:
            self.parent[x] = self.parent[self.parent[x]]
            x = self.parent[x]
        return x

    def union(self, a, b):
        ra, rb = self.find(a), self.find(b)
        if ra != rb:
            if ra < rb:
                self.parent[rb] = ra
            else:
                self.parent[ra] = rb


def _shingle_overlaps(funcs):
    index = {}
    for idx, fn in enumerate(funcs):
        for sh in fn.shingles:
            index.setdefault(sh, []).append(idx)
    overlap, dropped = {}, set()
    for sh, posting in index.items():
        if len(posting) < 2:
            continue
        if len(posting) > MAX_SHINGLE_DF:
            dropped.add(sh)
            continue
        for pos, i in enumerate(posting):
            for j in posting[pos + 1:]:
                if funcs[i].path != funcs[j].path and funcs[i].family == funcs[j].family:
                    pair = (i, j) if i < j else (j, i)
                    overlap[pair] = overlap.get(pair, 0) + 1
    return overlap, dropped


def detect_duplicate_helpers(funcs, project):
    """Detector 1: structural/normalized token-shingle duplicate helpers across files."""
    overlap, dropped = _shingle_overlaps(funcs)
    uf = UnionFind(len(funcs))
    sims = {}
    for (i, j), shared in overlap.items():
        union = len(funcs[i].shingles) + len(funcs[j].shingles) - shared
        sim = shared / union if union else 0.0
        if sim >= SIMILARITY_MIN:
            uf.union(i, j)
            sims[(i, j)] = sim
    groups = {}
    for idx in range(len(funcs)):
        groups.setdefault(uf.find(idx), []).append(idx)
    return _build_dup_candidates(funcs, groups, sims, project), uf, dropped


def _dedupe_func_members(members):
    ordered = sorted(members, key=lambda m: (m.path, norm_key(m.name), m.line))
    seen, out = set(), []
    for m in ordered:
        sig = (m.path, norm_key(m.name))
        if sig not in seen:
            seen.add(sig)
            out.append(m)
    return out


def _pick_group_key(keys):
    counts = {}
    for k in keys:
        counts[k] = counts.get(k, 0) + 1
    return min(counts, key=lambda k: (-counts[k], k))


def _build_dup_candidates(funcs, groups, sims, project):
    candidates = []
    for idxs in groups.values():
        members = [funcs[i] for i in idxs]
        paths = {m.path for m in members}
        prod_paths = {m.path for m in members if m.production}
        if len(paths) < 2 or not prod_paths:
            continue
        pair_sims = [sims[(a, b)] for a in idxs for b in idxs if a < b and (a, b) in sims]
        min_sim = min(pair_sims) if pair_sims else 1.0
        avg_sim = sum(pair_sims) / len(pair_sims) if pair_sims else 1.0
        diverged = (min_sim < 1.0) or (len({m.literal_sig for m in members}) > 1)
        ordered = _dedupe_func_members(members)
        key = _pick_group_key([norm_key(m.name) for m in ordered])
        ident_members = [(m.path, norm_key(m.name)) for m in ordered]
        pair_map = {}
        for i, a in enumerate(ordered[:MAX_LOCS]):
            for b in ordered[i + 1:MAX_LOCS]:
                if a.path != b.path:
                    pid = pair_id(project, 'duplicate-helper', min(norm_key(a.name), norm_key(b.name)),
                                  (a.path, norm_key(a.name)), (b.path, norm_key(b.name)))
                    pair_map.setdefault(pid, [_pair_ep(a.path, a.name, a.line, a.end_line),
                                              _pair_ep(b.path, b.name, b.line, b.end_line)])
        pids = sorted(pair_map)
        all_prod = len(prod_paths) == len(paths)
        max_lines = max(m.code_lines for m in ordered)
        score = (40 if diverged else 0) + (30 if all_prod else 15) + 15
        score += min(15, int(avg_sim * 15)) + min(10, max_lines // 5) + min(10, 3 * (len(paths) - 2))
        state = 'diverged' if diverged else 'identical'
        candidates.append({
            'id': group_id(project, 'duplicate-helper', key, ident_members),
            'pairIds': pids,
            'pairs': {pid: pair_map[pid] for pid in pids},
            'kind': 'duplicate-helper',
            'key': key,
            'diverged': diverged,
            'productionFiles': len(prod_paths),
            'score': score,
            'similarity': round(avg_sim, 3),
            'summary': f'{len(paths)} files define structurally similar helper functions ({state})',
            'locations': [
                {'path': m.path, 'symbol': m.name, 'line': m.line, 'endLine': m.end_line,
                 'production': m.production}
                for m in ordered[:MAX_LOCS]
            ],
        })
    return candidates


def _py_const(node):
    """Extract static JSON-serializable literal from Python AST node, or (False, None)."""
    if isinstance(node, ast.Constant) and isinstance(node.value, (str, int, float, bool, type(None))):
        return True, node.value
    if isinstance(node, ast.UnaryOp) and isinstance(node.op, (ast.USub, ast.UAdd)):
        ok, val = _py_const(node.operand)
        if ok and isinstance(val, (int, float)) and not isinstance(val, bool):
            return True, (-val if isinstance(node.op, ast.USub) else val)
    if isinstance(node, (ast.List, ast.Tuple, ast.Set)):
        vals = [_py_const(e) for e in node.elts]
        if vals and all(ok for ok, _ in vals):
            out = [v for _, v in vals]
            return True, sorted(out, key=lambda x: json.dumps(x, sort_keys=True)) if isinstance(node, ast.Set) else out
    if isinstance(node, ast.Dict):
        pairs = [(_py_const(k), _py_const(v)) for k, v in zip(node.keys, node.values) if k is not None]
        if pairs and len(pairs) == len(node.keys) and all(ok1 and ok2 and isinstance(k, str) for (ok1, k), (ok2, _) in pairs):
            return True, {k: v for (_, k), (_, v) in pairs}
    if (isinstance(node, ast.Call) and isinstance(node.func, ast.Name)
            and node.func.id in ('frozenset', 'set', 'tuple') and len(node.args) == 1 and not node.keywords):
        ok, val = _py_const(node.args[0])
        if ok and isinstance(val, list):
            return True, sorted(val, key=lambda x: json.dumps(x, sort_keys=True)) if 'set' in node.func.id else val
    return False, None


def _is_trivial_value(val):
    if isinstance(val, (list, dict)):
        return len(val) == 0
    if isinstance(val, bool) or val is None:
        return True
    if isinstance(val, (int, float)):
        return val in (0, 1, -1)
    return isinstance(val, str) and len(val) <= 1


def _const_name_ok(name):
    return bool(CONST_NAME_RE.match(name)) and ('_' in name or len(name) >= 5) and name not in STOP_CONSTANTS


def _make_fact(path, subtype, raw_name, line, val):
    vj = json.dumps(val, sort_keys=True, separators=(',', ':'))
    preview = vj if len(vj) <= 80 else vj[:77] + '...'
    return FactItem(path, subtype, norm_key(raw_name), raw_name, line, vj, preview, _is_trivial_value(val))


def _py_enum_facts(path, cls):
    bases = {getattr(b, 'id', getattr(b, 'attr', '')) for b in cls.bases}
    if not (bases & {'Enum', 'IntEnum', 'StrEnum', 'Flag', 'IntFlag'}):
        return []
    members = {}
    for stmt in cls.body:
        if isinstance(stmt, ast.Assign) and len(stmt.targets) == 1 and isinstance(stmt.targets[0], ast.Name):
            ok, val = _py_const(stmt.value)
            if ok:
                members[stmt.targets[0].id] = val
    return [_make_fact(path, 'enum', cls.name, cls.lineno, members)] if len(members) >= 2 else []


def _py_assign_facts(path, stmt):
    if isinstance(stmt, ast.Assign):
        ok, val = _py_const(stmt.value)
        if not ok:
            return []
        return [_make_fact(path, 'constant', t.id, stmt.lineno, val)
                for t in stmt.targets if isinstance(t, ast.Name) and _const_name_ok(t.id)]
    if (isinstance(stmt, ast.AnnAssign) and isinstance(stmt.target, ast.Name)
            and stmt.value is not None and _const_name_ok(stmt.target.id)):
        ok, val = _py_const(stmt.value)
        return [_make_fact(path, 'constant', stmt.target.id, stmt.lineno, val)] if ok else []
    return []


def extract_py_facts(pf):
    out = []
    for stmt in pf.py_tree.body:
        if isinstance(stmt, ast.ClassDef):
            out.extend(_py_enum_facts(pf.sf.path, stmt))
        else:
            out.extend(_py_assign_facts(pf.sf.path, stmt))
    return out


def _parse_simple_literal(raw):
    s = raw.strip().rstrip(';,')
    if not s or '$' in s or '`' in s:
        return False, None
    if s in ('true', 'True'):
        return True, True
    if s in ('false', 'False'):
        return True, False
    if re.fullmatch(r'-?\d+(?:\.\d+)?', s):
        return True, float(s) if '.' in s else int(s)
    if len(s) >= 2 and s[0] == s[-1] and s[0] in ('"', "'") and s[0] not in s[1:-1]:
        return True, s[1:-1]
    if s.startswith('[') and s.endswith(']'):
        try:
            val = json.loads(s.replace("'", '"'))
            if isinstance(val, list) and all(isinstance(x, (str, int, float, bool)) for x in val):
                return True, val
        except json.JSONDecodeError:
            return False, None
    return False, None


def _parse_js_enum_members(body):
    members = {}
    for item in body.split(','):
        item = item.strip()
        if not item:
            continue
        if '=' in item:
            k, v = item.split('=', 1)
            ok, val = _parse_simple_literal(v)
            members[k.strip()] = val if ok else v.strip()
        else:
            members[item] = item
    return members


def _extract_js_facts(pf):
    path, cleaned = pf.sf.path, pf.cleaned_text
    out = []
    for no, line in enumerate(cleaned.splitlines(), 1):
        if (m := JS_CONST.match(line)) and _const_name_ok(m.group(1)):
            ok, val = _parse_simple_literal(m.group(2))
            if ok:
                out.append(_make_fact(path, 'constant', m.group(1), no, val))
        elif m := TS_UNION.match(line):
            parts = sorted(re.findall(r'[\'"]([^\'"]+)[\'"]', m.group(2)))
            if len(parts) >= 2:
                out.append(_make_fact(path, 'enum', m.group(1), no, parts))
    for m in JS_ENUM.finditer(cleaned):
        members = _parse_js_enum_members(m.group(2))
        if len(members) >= 2:
            line_no = cleaned.count('\n', 0, m.start()) + 1
            out.append(_make_fact(path, 'enum', m.group(1), line_no, members))
    return out


def _extract_other_facts(pf):
    sf = pf.sf
    out = []
    if sf.lang == 'shell':
        for no, code in (pf.shell_codes or {}).items():
            if (m := SHELL_CONST.match(code)) and _const_name_ok(m.group(1)):
                ok, val = _parse_simple_literal(m.group(2))
                if ok:
                    out.append(_make_fact(sf.path, 'constant', m.group(1), no, val))
        return out
    rx = GO_CONST if sf.lang == 'go' else RUST_CONST if sf.lang == 'rust' else CLIKE_CONST
    for no, line in enumerate(pf.cleaned_text.splitlines(), 1):
        if (m := rx.match(line)) and _const_name_ok(m.group(1)):
            ok, val = _parse_simple_literal(m.group(2))
            if ok:
                out.append(_make_fact(sf.path, 'constant', m.group(1), no, val))
    return out


def detect_diverged_contracts(prepared, project):
    """Detector 2: repeated or diverged constants, enums, and state-contract definitions."""
    grouped = {}
    for pf in prepared:
        sf = pf.sf
        if not sf.production:
            continue
        if sf.lang == 'python':
            facts = extract_py_facts(pf)
        elif sf.lang in ('javascript', 'typescript'):
            facts = _extract_js_facts(pf)
        else:
            facts = _extract_other_facts(pf)
        for item in facts:
            grouped.setdefault((item.subtype, item.key), []).append(item)
    return _build_fact_candidates(grouped, project), grouped


def _build_fact_candidates(grouped, project):
    candidates = []
    for (subtype, key), items in sorted(grouped.items()):
        by_path = {}
        for it in sorted(items, key=lambda x: (x.path, x.line)):
            by_path.setdefault(it.path, it)
        if len(by_path) < 2:
            continue
        ordered = list(by_path.values())
        vals = list(dict.fromkeys(it.value_json for it in ordered))
        diverged = len(vals) > 1
        if not diverged and ordered[0].trivial:
            continue
        ident_members = [(it.path, it.key) for it in ordered]
        pair_map = {}
        for i, a in enumerate(ordered[:MAX_LOCS]):
            for b in ordered[i + 1:MAX_LOCS]:
                pid = pair_id(project, 'diverged-contract', key, (a.path, a.key), (b.path, b.key))
                pair_map.setdefault(pid, [_pair_ep(a.path, a.raw_name, a.line), _pair_ep(b.path, b.raw_name, b.line)])
        pids = sorted(pair_map)
        score = (40 if diverged else 0) + 30 + (20 if diverged else 10)
        score += (10 if subtype == 'enum' else 0) + min(10, 3 * (len(ordered) - 2))
        state = 'diverged' if diverged else 'duplicated'
        candidates.append({
            'id': group_id(project, 'diverged-contract', key, ident_members),
            # An enum's declaration line and abbreviated preview can both hide a changed member.
            'evidenceFingerprint': evidence_digest([(it.path, it.raw_name, it.value_json) for it in ordered]),
            'pairIds': pids,
            'pairs': {pid: pair_map[pid] for pid in pids},
            'kind': 'diverged-contract',
            'key': key,
            'subtype': subtype,
            'diverged': diverged,
            'productionFiles': len(ordered),
            'score': score,
            'values': list(dict.fromkeys(it.preview for it in ordered))[:4],
            'summary': f'{len(ordered)} files define {subtype} `{key}` ({state})',
            'locations': [
                {'path': it.path, 'symbol': it.raw_name, 'line': it.line, 'value': it.preview,
                 'production': True}
                for it in ordered[:MAX_LOCS]
            ],
        })
    return candidates


def _find_ast_grep():
    if os.environ.get('CONVEYOR_NO_AST_GREP'):
        return None
    cb = os.path.join(os.path.dirname(ENGINE), 'bin', 'cb-ast')
    if os.path.isfile(cb) and os.access(cb, os.X_OK):
        return cb
    return shutil.which('ast-grep')


def _ast_grep_call_lines(binary, lang, text, prim):
    """Optional read-only ast-grep --stdin verification for non-Python call sites."""
    ag_lang = AST_GREP_LANG.get(lang)
    if not binary or not ag_lang:
        return None
    try:
        r = subprocess.run([binary, 'run', '--stdin', '-l', ag_lang, '-p', f'{prim}($$$)', '--json'],
                           input=text.encode('utf-8'), capture_output=True, timeout=5, check=False)
    except (OSError, subprocess.TimeoutExpired):
        return None
    if r.returncode != 0:
        return None
    try:
        hits = json.loads(r.stdout.decode('utf-8', 'replace') or '[]')
    except json.JSONDecodeError:
        return None
    return {int(h['range']['start']['line']) + 1 for h in hits if isinstance(h, dict) and 'range' in h}


def _py_call_name(call, imports):
    fn = call.func
    if isinstance(fn, ast.Name):
        return imports.get(fn.id, fn.id)
    parts, cur = [], fn
    while isinstance(cur, ast.Attribute):
        parts.append(cur.attr)
        cur = cur.value
    if not isinstance(cur, ast.Name):
        return ''
    parts.append(imports.get(cur.id, cur.id))
    return '.'.join(reversed(parts))


def _py_imports(tree, package=()):
    imports = {}
    for node in ast.walk(tree):
        if isinstance(node, ast.Import):
            for a in node.names:
                imports[a.asname or a.name.split('.')[0]] = a.name if a.asname else a.name.split('.')[0]
        elif isinstance(node, ast.ImportFrom):
            module = node.module
            if node.level:
                if node.level > len(package):
                    continue
                parent = '.'.join(package[:len(package) + 1 - node.level])
                module = f'{parent}.{module}' if module else parent
            for a in node.names:
                imports[a.asname or a.name] = f'{module}.{a.name}'
    return imports


def _scan_py_primitives(pf):
    imports = _py_imports(pf.py_tree)
    prims = set(RAW_PRIMITIVES['python'])
    hits = []

    def walk_node(node, fn_name, fn_lines):
        for child in ast.iter_child_nodes(node):
            if isinstance(child, (ast.FunctionDef, ast.AsyncFunctionDef)):
                end = getattr(child, 'end_lineno', child.lineno)
                walk_node(child, child.name, max(1, end - child.lineno + 1))
                continue
            if isinstance(child, ast.Call):
                full = _py_call_name(child, imports)
                if full in prims:
                    hits.append((full, fn_name or '<module>', child.lineno, fn_lines))
            walk_node(child, fn_name, fn_lines)

    walk_node(pf.py_tree, None, 0)
    return hits


def enclosing_span(spans, line_no):
    return next((sp for sp in reversed(spans) if sp.line <= line_no <= sp.end_line), None)


def _prim_regex(fam, prim):
    if fam == 'shell':
        return re.compile(r'(?:^|[\s;&|(])' + re.escape(prim) + r'(?:\s|$)')
    return re.compile(r'(?<![\w.$])' + re.escape(prim) + r'\s*\(')


def _scan_nonpy_primitives(pf, spans):
    sf = pf.sf
    fam = FAMILY.get(sf.lang, sf.lang)
    prims = RAW_PRIMITIVES.get(fam, ())
    if not prims:
        return []
    if sf.lang == 'shell':
        code_lines = list((pf.shell_codes or {}).items())
    else:
        code_lines = list(enumerate(pf.masked_text.splitlines(), 1))
    hits = []
    for prim in prims:
        rx = _prim_regex(fam, prim)
        for no, line in code_lines:
            if rx.search(line):
                span = enclosing_span(spans, no)
                fn_name, fn_lines = (span.name, span.code_lines) if span else ('<module>', 0)
                hits.append((prim, fn_name, no, fn_lines))
    return hits


def _build_caller_index(prod_prepared):
    """Map identifier -> set of production file paths that invoke it (O(1) wrapper-adoption lookup)."""
    call_idx, shell_idx = {}, {}
    for pf in prod_prepared:
        path, lang = pf.sf.path, pf.sf.lang
        if lang == 'shell':
            for ident in set(WORD_IDENT_RE.findall(pf.masked_text)):
                shell_idx.setdefault(ident, set()).add(path)
        else:
            for ident in set(CALL_IDENT_RE.findall(pf.masked_text)):
                call_idx.setdefault(ident, set()).add(path)
    return call_idx, shell_idx


def _find_wrappers(fam, hits, call_idx, shell_idx):
    idx = shell_idx if fam == 'shell' else call_idx
    wrappers = {}
    for path, fn_name, line, fn_lines in hits:
        if (fn_name == '<module>' or len(fn_name) < 4 or norm_key(fn_name) in GENERIC_FUNCS
                or fn_lines > MAX_WRAPPER_LINES):
            continue
        key = (path, fn_name)
        if key in wrappers:
            continue
        callers = len(idx.get(fn_name, set()) - {path})
        hinted = bool(WRAPPER_HINTS.search(path) or WRAPPER_HINTS.search(fn_name))
        if callers >= 2 or (callers >= 1 and hinted):
            wrappers[key] = (path, fn_name, line, callers)
    return sorted(wrappers.values(), key=lambda x: (-x[3], x[0], x[1]))


def _refine_bypasses(bypasses, prim, pf_by_path, ag_bin):
    if not ag_bin:
        return bypasses
    confirmed_cache, out = {}, []
    for path, fn_name, line in bypasses:
        pf = pf_by_path.get(path)
        if pf and pf.sf.lang in AST_GREP_LANG:
            if path not in confirmed_cache:
                confirmed_cache[path] = _ast_grep_call_lines(ag_bin, pf.sf.lang, pf.sf.text, prim)
            ok_lines = confirmed_cache[path]
            if ok_lines is not None and line not in ok_lines:
                continue
        out.append((path, fn_name, line))
    return out


def _dedupe_bypasses(hits, wrapper_paths):
    seen, out = set(), []
    for path, fn_name, line, _ in sorted(hits, key=lambda x: (x[0], norm_key(x[1]), x[2])):
        if path in wrapper_paths:
            continue
        sig = (path, norm_key(fn_name))
        if sig not in seen:
            seen.add(sig)
            out.append((path, fn_name, line))
    return out


def detect_wrapper_bypasses(prepared, spans_by_path, project):
    """Detector 3: direct raw-primitive calls bypassing an existing canonical wrapper module."""
    prod_prepared = [pf for pf in prepared if pf.sf.production]
    pf_by_path = {pf.sf.path: pf for pf in prod_prepared}
    call_idx, shell_idx = _build_caller_index(prod_prepared)
    by_prim = {}
    for pf in prod_prepared:
        fam = FAMILY.get(pf.sf.lang, pf.sf.lang)
        hits = (_scan_py_primitives(pf) if pf.sf.lang == 'python'
                else _scan_nonpy_primitives(pf, spans_by_path.get(pf.sf.path, ())))
        for prim, fn_name, line, fn_lines in hits:
            by_prim.setdefault((fam, prim), []).append((pf.sf.path, fn_name, line, fn_lines))
    return _build_wrapper_candidates(by_prim, call_idx, shell_idx, pf_by_path, _find_ast_grep(), project)


def _build_wrapper_candidates(by_prim, call_idx, shell_idx, pf_by_path, ag_bin, project):
    candidates, checked = [], []
    for (fam, prim), hits in sorted(by_prim.items()):
        wrappers = _find_wrappers(fam, hits, call_idx, shell_idx)
        wrapper_paths = {w[0] for w in wrappers}
        if not wrapper_paths or len(wrapper_paths) > 2:
            continue
        bypasses = _refine_bypasses(_dedupe_bypasses(hits, wrapper_paths), prim, pf_by_path, ag_bin)
        total_callers = sum(w[3] for w in wrappers)
        if len({b[0] for b in bypasses}) > max(8, 3 * total_callers):
            continue
        checked.append((fam, prim, wrappers[:2], hits))
        if not bypasses:
            continue
        w_locs = [{'path': w[0], 'symbol': w[1], 'line': w[2], 'role': 'wrapper', 'production': True}
                  for w in wrappers[:2]]
        b_locs = [{'path': b[0], 'symbol': b[1], 'line': b[2], 'role': 'bypass', 'production': True}
                  for b in bypasses[:MAX_LOCS - len(w_locs)]]
        locs = w_locs + b_locs
        ident_members = [(loc['path'], norm_key(loc['symbol'])) for loc in locs]
        pair_map = {}
        for w in w_locs:
            for b in b_locs:
                pid = pair_id(project, 'wrapper-bypass', prim,
                              (w['path'], norm_key(w['symbol'])), (b['path'], norm_key(b['symbol'])))
                pair_map.setdefault(pid, [_pair_ep(w['path'], w['symbol'], w['line'], role='wrapper'),
                                          _pair_ep(b['path'], b['symbol'], b['line'], role='bypass')])
        pids = sorted(pair_map)
        score = 40 + 30 + 25 + min(15, 3 * total_callers) + min(10, 2 * len(bypasses))
        candidates.append({
            'id': group_id(project, 'wrapper-bypass', prim, ident_members),
            'pairIds': pids,
            'pairs': {pid: pair_map[pid] for pid in pids},
            'kind': 'wrapper-bypass',
            'key': prim,
            'diverged': True,
            'productionFiles': len({loc['path'] for loc in locs}),
            'score': score,
            'wrapperCallers': total_callers,
            'summary': f'{len(bypasses)} direct `{prim}` call site(s) bypass wrapper `{w_locs[0]["path"]}:{w_locs[0]["symbol"]}`',
            'locations': locs,
        })
    return candidates, checked

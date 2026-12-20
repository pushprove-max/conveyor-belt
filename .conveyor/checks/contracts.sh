#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 30
# Static contract checks (runs no test files, uses zero sleeps):
# 1. Every SSH remote wrapper in .claude/scripts/dashboard_server_*.py that invokes mapfile, readarray, jq,
#    or gh must first source portable.sh and call p_path (directly, via a local variable or prefix helper, or at every
#    caller that prepends it), except exact pre-existing sites listed in SSH_WRAPPER_BASELINE.
# 2. No direct records[].main local-filesystem check outside the canonical local-checkout helpers (#3794) and the
#    exact pre-existing sites listed in RECORDS_MAIN_BASELINE.
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd -P)
if [ $# -gt 0 ]; then
  echo "FAIL [contracts]: unknown arguments: $*" >&2
  exit 2
fi

python3 -IS - "$ROOT" <<'PY'
import ast
from collections import Counter
import os
import re
import sys
import tempfile

PORTABLE_MARK = '\x01PORTABLE\x01'
CALL_MARK_RE = re.compile(r'\x02CALL:([A-Za-z_][A-Za-z0-9_]*)\x02')
TOOL_PATTERNS = (
    ('mapfile', re.compile(r'(?:^|[;&|(\n]|\$\()\s*(?:[A-Za-z_][A-Za-z0-9_]*=\S*\s+)*(mapfile)(?=\s|$|[;|&)])')),
    ('readarray', re.compile(r'(?:^|[;&|(\n]|\$\()\s*(?:[A-Za-z_][A-Za-z0-9_]*=\S*\s+)*(readarray)(?=\s|$|[;|&)])')),
    ('jq', re.compile(r'(?:^|[;&|(\n]|\$\()\s*(?:[A-Za-z_][A-Za-z0-9_]*=\S*\s+)*(jq)(?=\s+(?:-[A-Za-z]|\'|"))')),
    ('gh', re.compile(r'(?:^|[;&|(\n]|\$\()\s*(?:[A-Za-z_][A-Za-z0-9_]*=\S*\s+)*(gh)(?=\s+(?:issue|pr|api|repo|label|release|run|auth|search|status)\b)')),
)
PORTABLE_INLINE_RE = re.compile(r'portable\.sh.*?\bp_path\b', re.DOTALL)
BASH_C_RE = re.compile(r'\bbash\s+-c\b')
FMT_SPEC_RE = re.compile(r'%%|%[sd]')
SH_FUNC_START_RE = re.compile(r'^(?:function[ \t]+)?([A-Za-z_][A-Za-z0-9_]*)[ \t]*\(\)[ \t]*\{')
SH_FUNC_END_RE = re.compile(r'^\}(?:[ \t]|$)')
SH_RECORDS_MAIN_RE = re.compile(r'\.records\b[^\n]*\.main\b')
SH_LOCAL_FS_RE = re.compile(
    r'(?:^|[;&|({\n]|\$\()[ \t]*(?:'
    r'cd(?:[ \t]+--)?[ \t]+"?\$'
    r'|(?:\[\[?|test)[ \t]+(?:-[defL][ \t]|[^\n]*[ \t]-ef[ \t])'
    r'|git[ \t]+-C[ \t]'
    r'|(?:(?:p_)?realpath|stat)[ \t]'
    r')'
)

CANONICAL_HELPERS = {
    'conveyor/pylib/local_checkout.py',
    'conveyor/lib/hostlocal.sh',
    'conveyor/pylib/foreman/common_local.py',
}

# Pre-existing SSH remote tool call lacking portable.sh + p_path (tracked as a follow-up card).
# Keyed by (relpath, function, tool, normalized_line) with exact count; any new or duplicated line fails.
SSH_WRAPPER_BASELINE = Counter({
    ('.claude/scripts/dashboard_server_term_foreman.py', '_term_expected_remote', 'jq',
     "f'cd {shlex.quote(primary_main)} || exit 1; '"): 1,
})

# Pre-existing non-canonical records[].main local-fs checks from before #3794.
# Keyed by (relpath, scope, normalized_line) with exact count; any new or duplicated line fails with file:line.
RECORDS_MAIN_BASELINE = Counter({
    ('.claude/scripts/dashboard_limit_usage.py', 'accounts',
     'rec = next((r for r in recs if os.path.realpath(r["main"]) == os.path.realpath(m)), None)'): 1,
    ('.claude/scripts/dashboard_limit_usage.py', 'accounts',
     'st = host.get("stateDir") if not isinstance(hmain, str) or os.path.realpath(hmain) == os.path.realpath(m) else None'): 1,
    ('.claude/scripts/dashboard_server_term.py', 'term_create_local_shell',
     'if not (isinstance(cwd, str) and os.path.isabs(cwd) and not g[\'CONTROL_CHAR\'].search(cwd) and os.path.isdir(cwd)):'): 1,
    ('.claude/scripts/dashboard_server_term.py', 'term_local_targets',
     'if isinstance(main, str) and os.path.isabs(main) and not globals()[\'CONTROL_CHAR\'].search(main) and os.path.isdir(main):'): 1,
    ('conveyor/lib/lanenote.sh', 'lanenote_write_locked',
     '[ "$m" = "$main" ] || { [[ $m == /* ]] && [ "$m" -ef "$main" ]; } || continue'): 1,
    ('conveyor/lib/paths.sh', '<top>',
     'declare -A whose=(); [ -z "$hm" ] || whose[$(p_realpath "${hp[0]:-$hm/conveyor/state}")]=$hm'): 1,
    ('conveyor/lib/paths.sh', '<top>',
     'p=$(cd "$m" 2>/dev/null && pwd -P) && [ "$p" != "$hm" ] || continue'): 1,
    ('conveyor/lib/paths.sh', '<top>',
     '| while IFS=$\'\\t\' read -r r m; do [ "$m" = "$MAIN" ] || [ "$(cd "$m" 2>/dev/null && pwd -P)" = "$(cd "$MAIN" 2>/dev/null && pwd -P)" ] && { echo "$r"; break; }; done)'): 1,
    ('conveyor/lib/paths.sh', 'choosecards',
     'p=$(cd "$m" 2>/dev/null && pwd -P) && [ "$p" != "$me" ] && [ "$(cd "$m/.." 2>/dev/null && pwd -P)" = "$up" ] || continue'): 1,
    ('conveyor/lib/setup.sh', 'doctorrecord',
     '[ "$(cd "$t" 2>/dev/null && pwd -P)" != "$p" ] || { e=1; break; }'): 1,
    ('conveyor/lib/setup.sh', 'hostput',
     '[ "$(cd "$n" 2>/dev/null && pwd -P)" = "$p" ] || continue'): 1,
    ('conveyor/pylib/snapshot/facts.py', 'research_worktree',
     'if m == main or (m.startswith("/") and os.path.exists(m) and os.path.exists(main) and os.path.samefile(m, main)):'): 1,
    ('conveyor/pylib/snapshot/parts.py', 'foremandir',
     'if m and os.path.isdir(m) and not os.path.samefile(m, f.main):'): 1,
    ('hooks/codex-hook.sh', 'research_lane_dir',
     '[ "$rec" = "$main" ] || { [[ $rec == /* ]] && [ "$rec" -ef "$main" ]; } || continue'): 1,
    ('hooks/codex-hook.sh', 'research_lane_dir',
     '[ -d "$w" ] && [ "$w" -ef "$real_top" ] && { printf \'%s\\n\' "$real_top"; return 0; }'): 1,
    ('hooks/codex-hook.sh', 'research_lane_dir',
     '[ -n "$w" ] && [ -d "$w" ] && [ "$w" -ef "$real_top" ] && { printf \'%s\\n\' "$real_top"; return 0; }'): 1,
    ('hooks/units-fetch.sh', '<top>',
     'if [ "$m" != "$here" ] && { [[ $m != /* ]] || [ ! "$m" -ef "$here" ]; }; then'): 1,
    ('hooks/units-fetch.sh', '<top>',
     '[ "$m" = "$mmain" ] || { [ "$remote" = 0 ] && [ "$m" -ef "$here" ]; } || continue'): 1,
})

SSH_CALL_ARG_IDX = {
    'host_argv': 1,
    'plan_host': 2,
    'term_ssh_argv': 1,
    '_term_ssh_build_argv': 1,
}


def norm_line(raw_lines, lineno):
    if 1 <= lineno <= len(raw_lines):
        return ' '.join(raw_lines[lineno - 1].split())
    return ''


def ssh_cmd_exprs_in_node(node):
    """Yield remote command AST expressions passed to host_argv/plan_host/term_ssh_argv or ['ssh', ..., cmd]."""
    if isinstance(node, ast.Call):
        cn = call_name(node.func)
        if cn in SSH_CALL_ARG_IDX:
            idx = SSH_CALL_ARG_IDX[cn]
            if len(node.args) > idx:
                yield node.args[idx]
    if (isinstance(node, ast.List)
            and len(node.elts) >= 3
            and isinstance(node.elts[0], ast.Constant)
            and node.elts[0].value == 'ssh'):
        yield node.elts[-1]


def iter_expr_nodes(root):
    """Yield AST nodes under root without descending into nested FunctionDef or Lambda bodies."""
    stack = [root]
    while stack:
        n = stack.pop()
        yield n
        if isinstance(n, (ast.FunctionDef, ast.AsyncFunctionDef, ast.Lambda, ast.ClassDef)):
            continue
        stack.extend(ast.iter_child_nodes(n))


def relpath(root, path):
    return os.path.relpath(path, root).replace(os.sep, '/')


def call_name(node):
    if isinstance(node, ast.Name):
        return node.id
    if isinstance(node, ast.Attribute):
        return node.attr
    if (isinstance(node, ast.Subscript)
            and isinstance(node.value, ast.Call)
            and isinstance(node.value.func, ast.Name)
            and node.value.func.id == 'globals'
            and isinstance(node.slice, ast.Constant)
            and isinstance(node.slice.value, str)):
        return node.slice.value
    if (isinstance(node, ast.Subscript)
            and isinstance(node.value, ast.Name)
            and node.value.id == 'g'
            and isinstance(node.slice, ast.Constant)
            and isinstance(node.slice.value, str)):
        return node.slice.value
    return None


def is_docstring_stmt(stmt):
    return isinstance(stmt, ast.Expr) and isinstance(stmt.value, ast.Constant) and isinstance(stmt.value.value, str)


def iter_body_no_doc(stmts):
    for i, s in enumerate(stmts):
        if i == 0 and is_docstring_stmt(s):
            continue
        yield s


def is_ssh_script_string(node):
    if isinstance(node, ast.Constant) and isinstance(node.value, str):
        return bool(BASH_C_RE.search(node.value))
    if isinstance(node, ast.JoinedStr):
        return any(isinstance(v, ast.Constant) and isinstance(v.value, str) and BASH_C_RE.search(v.value) for v in node.values)
    return False


def flatten_expr(node, env, prefix_fns):
    """Flatten a string-building AST expr into text with portable and call sentinels."""
    if isinstance(node, ast.Constant) and isinstance(node.value, str):
        return node.value
    if isinstance(node, ast.Name):
        return env.get(node.id, '')
    if isinstance(node, ast.Call):
        name = call_name(node.func)
        if name in prefix_fns:
            return PORTABLE_MARK
        arg_text = ''.join(flatten_expr(a, env, prefix_fns) for a in node.args)
        if name:
            return f'\x02CALL:{name}\x02{arg_text}'
        return arg_text
    if isinstance(node, ast.JoinedStr):
        return ''.join(
            v.value if isinstance(v, ast.Constant) and isinstance(v.value, str)
            else flatten_expr(v.value, env, prefix_fns)
            for v in node.values
            if isinstance(v, (ast.Constant, ast.FormattedValue))
        )
    if isinstance(node, ast.BinOp) and isinstance(node.op, ast.Add):
        return flatten_expr(node.left, env, prefix_fns) + flatten_expr(node.right, env, prefix_fns)
    if isinstance(node, ast.BinOp) and isinstance(node.op, ast.Mod):
        fmt = flatten_expr(node.left, env, prefix_fns)
        args = [flatten_expr(e, env, prefix_fns) for e in (node.right.elts if isinstance(node.right, (ast.Tuple, ast.List)) else [node.right])]
        idx = 0
        def repl(m):
            nonlocal idx
            if m.group(0) == '%%':
                return '%'
            val = args[idx] if idx < len(args) else ''
            idx += 1
            return val
        return FMT_SPEC_RE.sub(repl, fmt)
    if isinstance(node, ast.IfExp):
        return flatten_expr(node.body, env, prefix_fns) + '\n' + flatten_expr(node.orelse, env, prefix_fns)
    return ''


def has_portable_before(text):
    return PORTABLE_MARK in text or bool(PORTABLE_INLINE_RE.search(text))


def first_tool_hit(text):
    best = None
    for tool, pat in TOOL_PATTERNS:
        m = pat.search(text)
        if m and (best is None or m.start() < best[0]):
            best = (m.start(), tool)
    return best


def expr_lineno_for_text(node, target_pos, env, prefix_fns, base_line):
    """Best-effort source line for an offset inside a flattened string expression."""
    cur = 0
    if isinstance(node, ast.Constant) and isinstance(node.value, str):
        return node.lineno + node.value[:max(0, target_pos)].count('\n')
    if isinstance(node, ast.JoinedStr):
        for v in node.values:
            seg = v.value if isinstance(v, ast.Constant) and isinstance(v.value, str) else flatten_expr(v.value, env, prefix_fns)
            if cur <= target_pos < cur + len(seg):
                ln = getattr(v, 'lineno', base_line)
                return ln + seg[:target_pos - cur].count('\n')
            cur += len(seg)
    if isinstance(node, ast.BinOp) and isinstance(node.op, ast.Add):
        left = flatten_expr(node.left, env, prefix_fns)
        if target_pos < len(left):
            return expr_lineno_for_text(node.left, target_pos, env, prefix_fns, base_line)
        return expr_lineno_for_text(node.right, target_pos - len(left), env, prefix_fns, base_line)
    if isinstance(node, ast.BinOp) and isinstance(node.op, ast.Mod):
        return expr_lineno_for_text(node.left, target_pos, env, prefix_fns, base_line)
    return getattr(node, 'lineno', base_line)


def is_string_expr(node):
    return (
        (isinstance(node, ast.Constant) and isinstance(node.value, str))
        or isinstance(node, ast.JoinedStr)
        or (isinstance(node, ast.BinOp) and isinstance(node.op, (ast.Add, ast.Mod)))
    )


def collect_fns(trees):
    fns = {}
    for rel, tree in trees:
        for node in ast.walk(tree):
            if isinstance(node, ast.FunctionDef):
                fns.setdefault(node.name, []).append((rel, node))
    return fns


def compute_prefix_fns(trees):
    """Functions that unconditionally return a shell prefix sourcing portable.sh + p_path."""
    all_fns = []
    for rel, tree in trees:
        for node in ast.walk(tree):
            if isinstance(node, ast.FunctionDef):
                all_fns.append(node)
    prefix_fns = set()
    for _ in range(10):
        changed = False
        for fn in all_fns:
            if fn.name in prefix_fns:
                continue
            rets = [n.value for n in ast.walk(fn) if isinstance(n, ast.Return) and n.value is not None]
            if not rets:
                continue
            ok = True
            for r in rets:
                flat = flatten_expr(r, {}, prefix_fns)
                hit = first_tool_hit(flat)
                if not has_portable_before(flat if hit is None else flat[:hit[0]]):
                    ok = False
                    break
            if ok:
                prefix_fns.add(fn.name)
                changed = True
        if not changed:
            break
    return prefix_fns


def collect_wrapper_fns(trees):
    """Functions that construct SSH remote scripts via *_script, host_argv/plan_host/term_ssh_argv, ['ssh',...], or bash -c."""
    wrappers = set()
    host_arg_vars = []
    for _rel, tree in trees:
        for node in ast.walk(tree):
            if isinstance(node, ast.FunctionDef):
                if node.name.endswith('_script'):
                    wrappers.add(node.name)
                for sub in ast.walk(node):
                    for arg in ssh_cmd_exprs_in_node(sub):
                        wrappers.add(node.name)
                        if isinstance(arg, ast.Call):
                            acn = call_name(arg.func)
                            if acn:
                                wrappers.add(acn)
                        elif isinstance(arg, ast.Name):
                            host_arg_vars.append((node, arg.id))
                    if is_ssh_script_string(sub):
                        wrappers.add(node.name)
    for fn, vname in host_arg_vars:
        for sub in ast.walk(fn):
            if isinstance(sub, ast.Assign):
                if any(isinstance(t, ast.Name) and t.id == vname for t in sub.targets):
                    if isinstance(sub.value, ast.Call):
                        acn = call_name(sub.value.func)
                        if acn:
                            wrappers.add(acn)
    return wrappers


def scan_fn_calls_for_prefix(trees, prefix_fns):
    """For each callee name, record whether every string call site supplies portable.sh + p_path before it."""
    sites = {}
    def inspect_expr(expr, env):
        flat = flatten_expr(expr, env, prefix_fns)
        for m in CALL_MARK_RE.finditer(flat):
            callee = m.group(1)
            sites.setdefault(callee, []).append(has_portable_before(flat[:m.start()]))

    def walk_stmts(stmts, env):
        env = dict(env)
        for s in iter_body_no_doc(stmts):
            if isinstance(s, ast.Assign) and len(s.targets) == 1 and isinstance(s.targets[0], ast.Name):
                inspect_expr(s.value, env)
                if is_string_expr(s.value) or isinstance(s.value, ast.Call):
                    env[s.targets[0].id] = flatten_expr(s.value, env, prefix_fns)
            elif isinstance(s, ast.Return) and s.value is not None:
                inspect_expr(s.value, env)
            elif isinstance(s, ast.If):
                walk_stmts(s.body, env)
                walk_stmts(s.orelse, env)
            elif isinstance(s, (ast.For, ast.While, ast.With)):
                walk_stmts(s.body, env)
                if hasattr(s, 'orelse'):
                    walk_stmts(s.orelse, env)

    for _rel, tree in trees:
        for node in ast.walk(tree):
            if isinstance(node, ast.FunctionDef):
                walk_stmts(node.body, {})
    return sites


def check_ssh_wrappers(root):
    scripts_dir = os.path.join(root, '.claude', 'scripts')
    if not os.path.isdir(scripts_dir):
        return []
    trees = []
    sources = {}
    errors = []
    for name in sorted(os.listdir(scripts_dir)):
        if not (name.startswith('dashboard_server_') and name.endswith('.py')):
            continue
        path = os.path.join(scripts_dir, name)
        rel = relpath(root, path)
        with open(path, encoding='utf-8') as f:
            src = f.read()
        try:
            tree = ast.parse(src, filename=rel)
        except SyntaxError as exc:
            errors.append(f'{rel}:{exc.lineno or 1}: syntax error: {exc.msg}')
            continue
        trees.append((rel, tree))
        sources[rel] = src.splitlines()

    prefix_fns = compute_prefix_fns(trees)
    wrappers = collect_wrapper_fns(trees)
    caller_sites = scan_fn_calls_for_prefix(trees, prefix_fns)
    direct_host_fns = set()
    for _rel, tree in trees:
        for node in ast.walk(tree):
            for arg in ssh_cmd_exprs_in_node(node):
                if isinstance(arg, ast.Call):
                    cn = call_name(arg.func)
                    if cn:
                        direct_host_fns.add(cn)

    pending = {}

    def check_expr(rel, fn, expr, env, env_lines, has_bash_c):
        if not (is_string_expr(expr) or isinstance(expr, ast.Name)):
            return None
        flat = flatten_expr(expr, env, prefix_fns)
        hit = first_tool_hit(flat)
        if hit is None:
            return None
        pos, tool = hit
        if has_portable_before(flat[:pos]):
            return None
        if isinstance(expr, ast.Name) and expr.id in env_lines:
            ln = env_lines[expr.id]
        else:
            ln = expr_lineno_for_text(expr, pos, env, prefix_fns, fn.lineno)
        key = (rel, fn.name, ln, tool)
        forced = has_bash_c or bool(BASH_C_RE.search(flat))
        pending[key] = pending.get(key, False) or forced
        return ln

    def check_ssh_calls(rel, fn, node, env, env_lines):
        for sub in iter_expr_nodes(node):
            for arg in ssh_cmd_exprs_in_node(sub):
                check_expr(rel, fn, arg, env, env_lines, True)

    def walk_wrapper(rel, fn, stmts, env, env_lines):
        env = dict(env)
        env_lines = dict(env_lines)
        for s in iter_body_no_doc(stmts):
            if isinstance(s, ast.Assign) and len(s.targets) == 1 and isinstance(s.targets[0], ast.Name):
                tname = s.targets[0].id
                check_ssh_calls(rel, fn, s.value, env, env_lines)
                if isinstance(s.value, ast.Call) and call_name(s.value.func) in prefix_fns:
                    env[tname] = PORTABLE_MARK
                    env_lines.pop(tname, None)
                elif is_string_expr(s.value):
                    hit_ln = check_expr(rel, fn, s.value, env, env_lines, False)
                    env[tname] = flatten_expr(s.value, env, prefix_fns)
                    if hit_ln is not None:
                        env_lines[tname] = hit_ln
                    else:
                        env_lines.pop(tname, None)
                elif isinstance(s.value, ast.Name) and s.value.id in env:
                    env[tname] = env[s.value.id]
                    if s.value.id in env_lines:
                        env_lines[tname] = env_lines[s.value.id]
                    else:
                        env_lines.pop(tname, None)
            elif isinstance(s, ast.Return) and s.value is not None:
                check_ssh_calls(rel, fn, s.value, env, env_lines)
                check_expr(rel, fn, s.value, env, env_lines, False)
            elif isinstance(s, ast.Expr):
                check_ssh_calls(rel, fn, s.value, env, env_lines)
            elif isinstance(s, ast.If):
                check_ssh_calls(rel, fn, s.test, env, env_lines)
                walk_wrapper(rel, fn, s.body, env, env_lines)
                walk_wrapper(rel, fn, s.orelse, env, env_lines)
            elif isinstance(s, (ast.For, ast.While, ast.With)):
                if isinstance(s, ast.For):
                    check_ssh_calls(rel, fn, s.iter, env, env_lines)
                elif isinstance(s, ast.While):
                    check_ssh_calls(rel, fn, s.test, env, env_lines)
                elif isinstance(s, ast.With):
                    for item in s.items:
                        check_ssh_calls(rel, fn, item.context_expr, env, env_lines)
                walk_wrapper(rel, fn, s.body, env, env_lines)
                if hasattr(s, 'orelse'):
                    walk_wrapper(rel, fn, s.orelse, env, env_lines)
            elif isinstance(s, ast.Try):
                walk_wrapper(rel, fn, s.body, env, env_lines)
                for h in s.handlers:
                    walk_wrapper(rel, fn, h.body, env, env_lines)
                walk_wrapper(rel, fn, s.orelse, env, env_lines)
                walk_wrapper(rel, fn, s.finalbody, env, env_lines)
            elif isinstance(s, ast.FunctionDef):
                walk_wrapper(rel, s, s.body, {}, {})

    for rel, tree in trees:
        for node in ast.walk(tree):
            if isinstance(node, ast.FunctionDef) and node.name in wrappers and node.name not in prefix_fns:
                walk_wrapper(rel, node, node.body, {}, {})

    seen_base = Counter()
    for (rel, fn_name, ln, tool), forced in sorted(pending.items()):
        if not forced and fn_name not in direct_host_fns:
            cs = caller_sites.get(fn_name, [])
            if cs and all(cs):
                continue
        sig = (rel, fn_name, tool, norm_line(sources.get(rel, []), ln))
        seen_base[sig] += 1
        if seen_base[sig] <= SSH_WRAPPER_BASELINE.get(sig, 0):
            continue
        errors.append(
            f'{rel}:{ln}: SSH wrapper {fn_name}() invokes "{tool}" without portable.sh + p_path'
        )
    return errors


def is_test_path(rel):
    parts = rel.split('/')
    if 'tests' in parts or '__tests__' in parts:
        return True
    if rel.startswith('conveyor/state/'):
        return True
    base = parts[-1]
    return '.test.' in base or '.unit.' in base


def iter_prod_files(root):
    for top in ('conveyor', '.claude/scripts', 'hooks'):
        base = os.path.join(root, top)
        if not os.path.isdir(base):
            continue
        for dirpath, dirnames, filenames in os.walk(base):
            dirnames[:] = sorted(d for d in dirnames if d not in ('tests', '__tests__', 'node_modules', '__pycache__', 'state'))
            for name in sorted(filenames):
                if not (name.endswith('.py') or name.endswith('.sh')):
                    continue
                full = os.path.join(dirpath, name)
                rel = relpath(root, full)
                if rel in CANONICAL_HELPERS or is_test_path(rel):
                    continue
                yield rel, full


def py_has_records_main_local_fs(rel, src):
    try:
        tree = ast.parse(src, filename=rel)
    except SyntaxError as exc:
        return [(exc.lineno or 1, f'syntax error: {exc.msg}')]

    raw_lines = src.splitlines()
    hits = []
    seen_base = Counter()
    scopes = [('<top>', [s for s in tree.body if not isinstance(s, (ast.FunctionDef, ast.ClassDef))])]
    for node in ast.walk(tree):
        if isinstance(node, ast.FunctionDef):
            scopes.append((node.name, list(iter_body_no_doc(node.body))))

    for scope_name, stmts in scopes:
        rec_vars = set()
        rec_map_vars = set()  # {repo: main} dict returned as element 3 of conveyor_host()
        main_vars = set()
        has_rec_main = False

        def is_conveyor_host_call(e):
            return isinstance(e, ast.Call) and call_name(e.func) == 'conveyor_host'

        def is_records_map_expr(e):
            if isinstance(e, ast.Name) and e.id in rec_map_vars:
                return True
            if (isinstance(e, ast.Subscript)
                    and is_conveyor_host_call(e.value)
                    and isinstance(e.slice, ast.Constant)
                    and e.slice.value == 3):
                return True
            return False

        def unwrap_sorted(e):
            if isinstance(e, ast.Call) and call_name(e.func) == 'sorted' and e.args:
                return e.args[0]
            return e

        def is_records_expr(e):
            if isinstance(e, ast.Name) and e.id in rec_vars:
                return True
            if isinstance(e, ast.Subscript) and isinstance(e.slice, ast.Constant) and e.slice.value == 'records':
                return True
            if isinstance(e, ast.Call) and isinstance(e.func, ast.Attribute) and e.func.attr == 'get':
                if e.args and isinstance(e.args[0], ast.Constant) and e.args[0].value == 'records':
                    return True
            if isinstance(e, ast.Call) and call_name(e.func) in ('records', 'records_from_host'):
                return True
            if isinstance(e, ast.Call) and isinstance(e.func, ast.Attribute) and e.func.attr == 'get':
                return False
            if isinstance(e, ast.IfExp):
                return is_records_expr(e.body) or is_records_expr(e.orelse)
            return False

        def is_record_item_expr(e):
            if isinstance(e, ast.Name) and e.id in rec_vars:
                return True
            if isinstance(e, ast.Subscript) and is_records_expr(e.value):
                return True
            return False

        def is_main_access(e):
            if isinstance(e, ast.Subscript):
                if isinstance(e.slice, ast.Constant) and e.slice.value == 'main' and is_record_item_expr(e.value):
                    return True
                if is_records_map_expr(e.value):
                    return True
            if isinstance(e, ast.Call) and isinstance(e.func, ast.Attribute) and e.func.attr == 'get':
                if e.args and isinstance(e.args[0], ast.Constant) and e.args[0].value == 'main':
                    if is_record_item_expr(e.func.value):
                        return True
                if is_records_map_expr(e.func.value):
                    return True
            return False

        nodes = []
        for st in stmts:
            nodes.extend(ast.walk(st))

        def expr_uses_main(e):
            if is_main_access(e):
                return True
            if isinstance(e, ast.Name) and e.id in main_vars:
                return True
            for child in ast.iter_child_nodes(e):
                if expr_uses_main(child):
                    return True
            return False

        # Track derived aliases from records[].main (e.g., own["main"], m = r.get("main"), conveyor_host()[3]).
        def bind_assign(target, val):
            if isinstance(target, ast.Tuple) and is_conveyor_host_call(val) and len(target.elts) >= 4:
                if isinstance(target.elts[3], ast.Name):
                    rec_map_vars.add(target.elts[3].id)
                return False
            if isinstance(target, ast.Tuple) and isinstance(val, ast.Tuple) and len(target.elts) == len(val.elts):
                return any([bind_assign(t, v) for t, v in zip(target.elts, val.elts)])
            if not isinstance(target, ast.Name):
                return False
            tid = target.id
            if is_records_map_expr(val):
                rec_map_vars.add(tid)
            if is_records_expr(val) or isinstance(val, ast.ListComp) and any(
                is_records_expr(g.iter) for g in val.generators
            ):
                rec_vars.add(tid)
            if is_main_access(val) or (isinstance(val, ast.BoolOp) and any(expr_uses_main(v) for v in val.values)):
                main_vars.add(tid)
                return True
            if isinstance(val, ast.Call) and call_name(val.func) == 'next':
                if val.args and isinstance(val.args[0], ast.GeneratorExp):
                    gen = val.args[0]
                    if any(is_records_expr(g.iter) for g in gen.generators):
                        rec_vars.add(tid)
                        if expr_uses_main(gen.elt):
                            main_vars.add(tid)
                            return True
            return False

        for _ in range(4):
            for n in nodes:
                if isinstance(n, ast.Assign) and len(n.targets) == 1:
                    if bind_assign(n.targets[0], n.value):
                        has_rec_main = True
                elif isinstance(n, (ast.For, ast.comprehension)):
                    it = unwrap_sorted(n.iter)
                    if (isinstance(it, ast.Call) and isinstance(it.func, ast.Attribute)
                            and is_records_map_expr(it.func.value)):
                        if it.func.attr == 'items' and isinstance(n.target, ast.Tuple) and len(n.target.elts) == 2:
                            if isinstance(n.target.elts[1], ast.Name):
                                main_vars.add(n.target.elts[1].id)
                                has_rec_main = True
                        elif it.func.attr == 'values' and isinstance(n.target, ast.Name):
                            main_vars.add(n.target.id)
                            has_rec_main = True
                    elif is_records_expr(it):
                        if isinstance(n.target, ast.Name):
                            rec_vars.add(n.target.id)
                        elif isinstance(n.target, ast.Tuple):
                            for elt in n.target.elts:
                                if isinstance(elt, ast.Name):
                                    rec_vars.add(elt.id)
                    elif expr_uses_main(it) and isinstance(n.target, ast.Name):
                        main_vars.add(n.target.id)
                elif is_main_access(n):
                    has_rec_main = True

        if not has_rec_main:
            continue

        flagged_lines = set()
        for n in nodes:
            if not isinstance(n, ast.Call):
                continue
            f = n.func
            arg_hits = any(expr_uses_main(a) for a in n.args)
            fs_line = None
            if isinstance(f, ast.Attribute):
                if isinstance(f.value, ast.Attribute) and isinstance(f.value.value, ast.Name):
                    if f.value.value.id == 'os' and f.value.attr == 'path' and f.attr in (
                        'exists', 'lexists', 'isdir', 'isfile', 'islink', 'realpath',
                    ) and arg_hits:
                        fs_line = n.lineno
                elif isinstance(f.value, ast.Name) and f.value.id == 'os' and f.attr in (
                    'lstat', 'stat', 'access', 'scandir', 'listdir',
                ) and arg_hits:
                    fs_line = n.lineno
                elif f.attr in ('exists', 'is_dir', 'is_file', 'is_symlink', 'resolve', 'lstat', 'stat'):
                    if isinstance(f.value, ast.Call) and call_name(f.value.func) == 'Path' and any(
                        expr_uses_main(a) for a in f.value.args
                    ):
                        fs_line = n.lineno
                elif isinstance(f.value, ast.Name) and f.value.id == 'subprocess' and f.attr in ('run', 'check_output', 'Popen'):
                    if n.args and isinstance(n.args[0], ast.List):
                        elts = [e.value for e in n.args[0].elts if isinstance(e, ast.Constant) and isinstance(e.value, str)]
                        if len(elts) >= 2 and elts[0] == 'git' and elts[1] == '-C' and any(
                            expr_uses_main(e) for e in n.args[0].elts[2:]
                        ):
                            fs_line = n.lineno
            if fs_line is None or fs_line in flagged_lines:
                continue
            flagged_lines.add(fs_line)
            sig = (rel, scope_name, norm_line(raw_lines, fs_line))
            seen_base[sig] += 1
            if seen_base[sig] <= RECORDS_MAIN_BASELINE.get(sig, 0):
                continue
            hits.append((fs_line, f'direct records[].main local-fs check in {scope_name}() (use local_checkout.py)'))
    return hits


def strip_sh_comment(line):
    in_sq = False
    for i, ch in enumerate(line):
        if ch == "'":
            in_sq = not in_sq
        elif ch == '#' and not in_sq and (i == 0 or line[i - 1] in ' \t'):
            return line[:i]
    return line


def sh_has_records_main_local_fs(rel, src):
    """Group shell file into functions + top-level and flag .records[].main jq reads paired with local-fs checks."""
    scopes = {}
    cur = '<top>'
    for idx, raw in enumerate(src.splitlines(), 1):
        line = strip_sh_comment(raw)
        if not line.strip():
            continue
        if cur == '<top>':
            m = SH_FUNC_START_RE.match(line)
            if m:
                cur = m.group(1)
                scopes.setdefault(cur, []).append((idx, line))
                if re.search(r'\}(?:[ \t]+[0-9>&/A-Za-z._-]+)*[ \t]*$', line):
                    cur = '<top>'
                continue
        else:
            scopes.setdefault(cur, []).append((idx, line))
            if SH_FUNC_END_RE.match(line):
                cur = '<top>'
            continue
        scopes.setdefault(cur, []).append((idx, line))

    raw_lines = src.splitlines()
    hits = []
    seen_base = Counter()
    for scope_name, lines in scopes.items():
        text = '\n'.join(l for _, l in lines)
        if not SH_RECORDS_MAIN_RE.search(text):
            continue
        # Track variables bound from `.records[].main` jq calls (`while ... read ... m`, `mapfile ... arr`, `for m in "${arr[@]}"`).
        rec_vars = set()
        for l in (x for _, x in lines):
            mm = re.search(r'\bmapfile\b.*?\s([A-Za-z_][A-Za-z0-9_]*)\s*<\s*<\(.*\.records\b', l)
            if mm:
                rec_vars.add(mm.group(1))
        for i, (_, l) in enumerate(lines):
            if 'done <' not in l:
                continue
            window = '\n'.join(x for _, x in lines[i:i + 4])
            if not re.search(r'\.records\b.*?\.main\b', window, re.DOTALL):
                continue
            for _, pl in reversed(lines[:i + 1]):
                for rm in re.finditer(r"\bread\b(?:\s+-[A-Za-z]+|\s+-d\s+'')*\s+([A-Za-z_][A-Za-z0-9_ \t]*)\b", pl):
                    rec_vars.update(rm.group(1).split())
                if 'while ' in pl:
                    break
        for l in (x for _, x in lines):
            am = re.search(r'\b([A-Za-z_][A-Za-z0-9_]*)=\$\{([A-Za-z_][A-Za-z0-9_]*)\[', l)
            if am and am.group(2) in rec_vars:
                rec_vars.add(am.group(1))
            fm = re.search(r'\bfor\s+([A-Za-z_][A-Za-z0-9_]*)\s+in\s+"?\$\{([A-Za-z_][A-Za-z0-9_]*)\[@', l)
            if fm and fm.group(2) in rec_vars:
                rec_vars.add(fm.group(1))
        # If no variable was captured directly, still check local-fs lines inside the scope unless they only run remotely.
        has_ssh = 'ssh ' in text
        for ln, l in lines:
            if has_ssh and ("'" in l and ('ssh ' in l or l.lstrip().startswith('kc='))):
                continue
            if not SH_LOCAL_FS_RE.search(l):
                continue
            no_sq = re.sub(r"'[^']*'", '', l)
            if rec_vars and not any(re.search(rf'(?<!\\)\$\{{?{re.escape(v)}\b', no_sq) for v in rec_vars):
                continue
            sig = (rel, scope_name, norm_line(raw_lines, ln))
            seen_base[sig] += 1
            if seen_base[sig] <= RECORDS_MAIN_BASELINE.get(sig, 0):
                continue
            hits.append((ln, f'direct records[].main local-fs check in {scope_name} (use hostlocal.sh)'))
    return hits


def check_records_main(root):
    errors = []
    for rel, full in iter_prod_files(root):
        with open(full, encoding='utf-8') as f:
            src = f.read()
        hits = py_has_records_main_local_fs(rel, src) if rel.endswith('.py') else sh_has_records_main_local_fs(rel, src)
        for ln, msg in hits:
            errors.append(f'{rel}:{ln}: {msg}')
    return errors


def scan(root):
    return check_ssh_wrappers(root) + check_records_main(root)


def write_fx(root, rel, content):
    full = os.path.join(root, rel)
    os.makedirs(os.path.dirname(full), exist_ok=True)
    with open(full, 'w', encoding='utf-8') as f:
        f.write(content)


def self_test():
    with tempfile.TemporaryDirectory() as d:
        # Check 1: bare mapfile, jq, gh, portable.sh without p_path, and jq before portable_path must fail with file:line.
        write_fx(d, '.claude/scripts/dashboard_server_base.py', '''
def portable_path(main):
    return f'. {main}/conveyor/lib/portable.sh && p_path || exit 1; '
''')
        write_fx(d, '.claude/scripts/dashboard_server_bad.py', '''
def bad_mapfile_script(conv):
    return f'mapfile -t a < f && {conv}'

def bad_jq_script(conv):
    return f'{conv} health | jq -r .x'

def bad_gh_script(conv):
    return f'b=$(gh issue view 1 --json body)'

def bad_no_ppath_script(main):
    return f'. {main}/conveyor/lib/portable.sh && jq -r .x f'

def bad_order_script(main):
    return f'jq -r .x f; {portable_path(main)}'
''')
        # Check 1: portable_path prefix, callee helper, and caller-prepended prefix must pass.
        write_fx(d, '.claude/scripts/dashboard_server_good.py', '''
def good_prefix(main):
    return portable_path(main) + 'x=1; '

def good_direct_script(main):
    return portable_path(main) + 'jq -r .x f && gh issue view 1'

def good_callee_script(main):
    return good_prefix(main) + 'jq -e .ok f'

def good_inner_script(card):
    return f'jq -e --arg c {card} .ok f'

def good_caller_script(main, card):
    p = globals()["portable_path"](main)
    return p + good_inner_script(card)
''')
        # Check 1: raw ['ssh', ..., cmd] argv and inline host_argv/plan_host calls inside assign/return (E1).
        write_fx(d, '.claude/scripts/dashboard_server_ssh_e1.py', '''
def bad_raw_ssh(target, p):
    cmd = f'cd {p} && jq -r .remote .conveyor/project.json'
    return run_script(['ssh', '-o', 'BatchMode=yes', '--', target, cmd], 10)

def bad_assign_host_argv(target, f):
    run = g['run_script'](g['host_argv'](target, f'jq -r .x {f}'), 10)
    return run

def bad_return_plan_host(self, h, t, f):
    return self.plan_host(h, t, f'jq -r .x {f}', 10)

def good_assign_host_argv(main, target, f):
    run = g['run_script'](g['host_argv'](target, portable_path(main) + f'jq -r .x {f}'), 10)
    return run

def good_raw_ssh(main, target, p):
    cmd = portable_path(main) + f'cd {p} && jq -r .remote .conveyor/project.json'
    return run_script(['ssh', '-o', 'BatchMode=yes', '--', target, cmd], 10)
''')
        # Check 2: direct records[].main local-fs checks in Python (including conveyor_host and records_from_host) and shell must fail.
        write_fx(d, 'conveyor/pylib/bad_rec.py', '''
import os
def bad(host):
    recs = host.get("records")
    for r in recs:
        if os.path.isdir(r["main"]):
            return r["main"]

def bad_conveyor_host(repo):
    host, target, engine, records = g['conveyor_host']()
    if os.path.isdir(records[repo]):
        return records[repo]

def bad_conveyor_host_items():
    _, _, _, records = g['conveyor_host']()
    for repo, m in sorted(records.items()):
        if os.path.isdir(m):
            return m

def bad_records_from_host(cfg):
    for r in records_from_host(cfg):
        if os.path.isdir(r['main']):
            return r['main']
''')
        write_fx(d, 'conveyor/lib/bad_rec.sh', '''
bad_fn() {
  local m
  while IFS= read -r m; do
    [ -d "$m" ] && echo "$m"
  done < <(jq -r '.records[].main' "$HOST")
}
''')
        # Check 2: a NEW check added inside a baselined scope (paths.sh <top>) must still fail (E3).
        write_fx(d, 'conveyor/lib/paths.sh', '''
while IFS= read -r m; do
  [ -d "$m" ] && echo "$m"
done < <(jq -r '.records[].main' "$HOST")
''')
        # Check 2: canonical helpers and pure JSON extraction must pass.
        write_fx(d, 'conveyor/pylib/local_checkout.py', '''
import os
def ok(host):
    recs = host.get("records")
    for r in recs:
        if os.path.isdir(r["main"]):
            return r["main"]
''')
        write_fx(d, 'conveyor/pylib/pure_read.py', '''
def ok(host):
    recs = host.get("records")
    return [(r["repo"], r["main"]) for r in recs]
''')

        errs = scan(d)
        joined = '\n'.join(errs)
        for want in (
            '.claude/scripts/dashboard_server_bad.py:3:',
            '.claude/scripts/dashboard_server_bad.py:6:',
            '.claude/scripts/dashboard_server_bad.py:9:',
            '.claude/scripts/dashboard_server_bad.py:12:',
            '.claude/scripts/dashboard_server_bad.py:15:',
            '.claude/scripts/dashboard_server_ssh_e1.py:3:',
            '.claude/scripts/dashboard_server_ssh_e1.py:7:',
            '.claude/scripts/dashboard_server_ssh_e1.py:11:',
            'conveyor/pylib/bad_rec.py:6:',
            'conveyor/pylib/bad_rec.py:11:',
            'conveyor/pylib/bad_rec.py:17:',
            'conveyor/pylib/bad_rec.py:22:',
            'conveyor/lib/bad_rec.sh:5:',
            'conveyor/lib/paths.sh:3:',
        ):
            if want not in joined:
                print(f'FAIL [contracts]: self-test expected {want!r} in:\n{joined}', file=sys.stderr)
                return 1
        for forbid in (
            'dashboard_server_good.py',
            'good_assign_host_argv',
            'good_raw_ssh',
            'conveyor/pylib/local_checkout.py',
            'conveyor/pylib/pure_read.py',
        ):
            if forbid in joined:
                print(f'FAIL [contracts]: self-test unexpected hit {forbid!r} in:\n{joined}', file=sys.stderr)
                return 1
    return 0


def main():
    root = sys.argv[1]
    errs = scan(root)
    if errs:
        for e in errs:
            print(f'FAIL [contracts]: {e}', file=sys.stderr)
        return 1
    rc = self_test()
    if rc != 0:
        return rc
    print('ok [contracts]: SSH wrappers use portable.sh + p_path and no new direct records[].main local-fs checks')
    return 0


sys.exit(main())
PY

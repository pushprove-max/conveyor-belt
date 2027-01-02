# SPDX-License-Identifier: Apache-2.0
"""Shell-aware lexical extraction for Concurrency unsafe-write detection (Python 3 stdlib only).

Reuses jqargs.Reader to respect quoting, comments, heredocs, here-strings, arithmetic, [[ ... ]],
case patterns, command/process substitutions, and command boundaries. Resolves per-scope variable
bindings and proven mktemp temporaries before recording read/write/rename events.
"""
import os
import re
from collections import defaultdict

import jqargs
from leakaudit_scan import _scope_for_line

DEV_NON_FILES = frozenset({'/dev/null', '/dev/stdout', '/dev/stderr', '/dev/stdin', '/dev/tty'})
SH_KEYWORDS = jqargs.KEYWORDS | {'for'}
BRANCH_CLOSE_KEYWORDS = frozenset({'fi', 'else', 'elif', 'esac', 'done'})
PRIVATE_TEMP = object()
AMBIGUOUS = object()
MAX_ALIAS_DEPTH = 8
MKTEMP_BASES = frozenset({'mktemp'})
JQ_NO_FILE_FLAGS = frozenset({'--null-input', '--args', '--jsonargs'})
GREP_VALUED = frozenset({
    '-e', '-f', '-m', '-A', '-B', '-C', '-d', '-D',
    '--regexp', '--file', '--max-count', '--after-context', '--before-context',
    '--context', '--include', '--exclude', '--exclude-dir', '--label',
    '--color', '--colour', '--binary-files', '--devices', '--directories',
})
AWK_VALUED = frozenset({'-F', '-v', '-f', '-W'})
SED_VALUED = frozenset({'-e', '-f', '-l', '--expression', '--file', '--line-length'})
MV_VALUED = frozenset({'-S', '--suffix'})
AWK_ASSIGN_RE = re.compile(r'^[A-Za-z_][A-Za-z0-9_]*=')
FD_ALLOC_RE = re.compile(r'^\{([A-Za-z_][A-Za-z0-9_]*)\}$')
SPECIAL_VARS = frozenset({'', '@', '*', '#', '?', '$', '!', '-'})
TARGET_DIR_PREFIX = '--target-directory='


class _ShellReader(jqargs.Reader):
    """Subclass of jqargs.Reader that records parsed commands, redirections, and backtick bodies."""

    def __init__(self, text, line_offset=0):
        super().__init__(text)
        self.line_offset = line_offset
        self.events = []  # list of (words, redirs)

    def line(self, i=None):
        return super().line(i) + self.line_offset

    def on_command(self, words, redirs):
        self.events.append((words, redirs))

    def backtick(self, w):
        start_line = self.line(self.i)
        super().backtick(w)
        raw = w.segs[-1][1]
        inner = re.sub(r'\\([`$\\])', r'\1', raw)
        sub = _ShellReader(inner, line_offset=start_line - 1)
        sub.commands()
        self.events.extend(sub.events)
        w.segs[-1] = ('sub', inner)


def _segs_text(segs):
    """Render Word segments into an unquoted target representation, or None if unsupported."""
    out = []
    for kind, val in segs:
        if kind == 'lit':
            out.append(val)
        elif kind == 'var':
            if not val:
                return None
            out.append(f'${val}')
        elif kind == 'arr':
            out.append(f'${{{val}[@]}}' if val else '$@')
        elif kind == 'sub':
            out.append(f'$({val})')
        elif kind == 'any':
            # Parameter expansion with default (${x:-def}): preserve ambiguous shape for review.
            v_txt = _segs_text(val[0].segs) if val and len(val) == 2 else None
            d_txt = _segs_text(val[1].segs) if val and len(val) == 2 else None
            if v_txt and d_txt:
                out.append(f'${{{v_txt.lstrip("$")}:-{d_txt}}}')
            elif v_txt:
                out.append(v_txt)
            elif d_txt:
                out.append(d_txt)
            else:
                return None
        else:
            return None
    return ''.join(out)


def _word_text(w):
    return _segs_text(w.segs) if w is not None else None


def _is_dev_non_file(target):
    return target in DEV_NON_FILES or target.startswith('/dev/fd/')


def _is_mktemp_sub(sub_text):
    """Return True only when a command substitution unambiguously invokes mktemp alone."""
    text = (sub_text or '').strip()
    if not text:
        return False
    reader = _ShellReader(text)
    try:
        reader.commands()
    except jqargs.Unread:
        return False
    if len(reader.events) != 1:
        return False
    words, _ = reader.events[0]
    idx = _command_start(words)
    if idx is None:
        return False
    name = _word_text(words[idx])
    if not name or '$' in name:
        return False
    return os.path.basename(name) in MKTEMP_BASES


def _command_start(words):
    """Return index of the command name word after leading shell keywords and env prefixes."""
    i = 0
    while i < len(words):
        lit = words[i].lit()
        if lit in SH_KEYWORDS:
            i += 1
            continue
        if jqargs.assignment(words[i]) is not None:
            i += 1
            continue
        if lit == 'command':
            i += 1
            while i < len(words) and (words[i].lit() or '').startswith('-'):
                if words[i].lit() == '--':
                    i += 1
                    break
                i += 1
            continue
        return i
    return None


def _is_concrete_segs(segs, allow_pos=False):
    """Return True if segments contain no substitutions, arrays, defaults, or (unless allow_pos) positional params."""
    for kind, val in segs:
        if kind == 'lit':
            continue
        if kind == 'var':
            if val in SPECIAL_VARS:
                return False
            if val.isdigit() and not allow_pos:
                return False
            continue
        return False
    return bool(segs)


def _is_empty_segs(segs):
    return all(kind == 'lit' and val == '' for kind, val in segs)


def _collect_bindings(events, scopes):
    """Collect (local_names_by_owner, bindings_by_scope_name, close_indices) from parsed shell events."""
    local_names = defaultdict(set)
    bindings = defaultdict(list)  # (owner, name) -> list of (event_idx, rhs_segs, is_append)
    close_indices = []
    for ev_idx, (words, _) in enumerate(events):
        if not words:
            continue
        if any(w.lit() in BRANCH_CLOSE_KEYWORDS for w in words):
            close_indices.append(ev_idx)
        k = 0
        while k < len(words) and words[k].lit() in SH_KEYWORDS:
            k += 1
        if k >= len(words):
            continue
        first_lit = words[k].lit()
        owner = _scope_for_line(scopes, words[k].line)[0]
        if first_lit in jqargs.DECLARERS:
            j = k + 1
            flags = set()
            while j < len(words):
                fl = words[j].lit()
                if not fl or not fl.startswith('-') or fl == '--':
                    if fl == '--':
                        j += 1
                    break
                flags.add(fl)
                j += 1
            is_local = (
                first_lit == 'local'
                or (first_lit in ('declare', 'typeset') and '-g' not in flags and owner != '<module>')
            )
            for w in words[j:]:
                a = jqargs.assignment(w)
                if a is not None:
                    name, is_app, rhs_segs = a
                    if is_local:
                        local_names[owner].add(name)
                    bindings[(owner, name)].append((ev_idx, rhs_segs, is_app))
                else:
                    lit = w.lit()
                    if is_local and lit and jqargs.NAME.fullmatch(lit):
                        local_names[owner].add(lit)
            continue
        # Only pure assignment commands (no command word following) persist variable bindings.
        pending = []
        j = k
        while j < len(words):
            a = jqargs.assignment(words[j])
            if a is None:
                pending = []
                break
            pending.append(a)
            j += 1
        for name, is_app, rhs_segs in pending:
            bindings[(owner, name)].append((ev_idx, rhs_segs, is_app))
    return local_names, bindings, close_indices


def _lookup_bindings(owner, name, local_names, bindings):
    if (owner, name) in bindings:
        return owner, bindings[(owner, name)]
    if name in local_names.get(owner, ()):
        return owner, []
    if owner != '<module>' and ('<module>', name) in bindings:
        return '<module>', bindings[('<module>', name)]
    return owner, []


def _collect_call_sites(events, scopes, func_names):
    """Map callee function name -> list of (caller_owner, ev_idx, arg_words) for in-file calls."""
    calls = defaultdict(list)
    for ev_idx, (words, _) in enumerate(events):
        idx = _command_start(words)
        if idx is None:
            continue
        name = _word_text(words[idx])
        if name in func_names:
            caller = _scope_for_line(scopes, words[idx].line)[0]
            calls[name].append((caller, ev_idx, words[idx + 1:]))
    return calls


def _collect_fd_vars(events):
    """Collect variable names allocated as shell file descriptors (coproc / exec {NAME}>...)."""
    fd_vars = set()
    for words, redirs in events:
        idx = _command_start(words)
        if idx is None:
            continue
        cmd = _word_text(words[idx])
        if cmd == 'coproc':
            if idx + 1 < len(words):
                name = words[idx + 1].lit()
                if name and jqargs.NAME.fullmatch(name):
                    fd_vars.add(name)
            else:
                fd_vars.add('COPROC')
        elif cmd == 'exec' and redirs:
            for w in words[idx + 1:]:
                lit = w.lit()
                m = FD_ALLOC_RE.fullmatch(lit) if lit else None
                if m:
                    fd_vars.add(m.group(1))
    return fd_vars


def _segs_ref_fd_var(segs, fd_vars, owner, local_names, bindings, visiting=frozenset(), depth=0):
    """Return True if segs reference a known FD variable or a direct alias of one."""
    if not fd_vars or depth >= MAX_ALIAS_DEPTH:
        return False
    for kind, val in segs:
        if kind == 'var':
            if val in fd_vars:
                return True
            if val and val not in SPECIAL_VARS and not val.isdigit():
                b_owner, vals = _lookup_bindings(owner, val, local_names, bindings)
                key = (b_owner, val)
                if vals and key not in visiting:
                    for _, rhs_segs, _ in vals:
                        if _segs_ref_fd_var(rhs_segs, fd_vars, b_owner, local_names, bindings,
                                            visiting | {key}, depth + 1):
                            return True
        elif kind == 'any' and val:
            for sub_w in val:
                if _segs_ref_fd_var(sub_w.segs, fd_vars, owner, local_names, bindings, visiting, depth + 1):
                    return True
    return False


def _has_branch_close_between(close_indices, start_idx, end_idx):
    return any(start_idx < ci < end_idx for ci in close_indices)


def _resolve_positional(owner, pos_str, local_names, bindings, close_indices, call_sites, visiting, depth):
    """Resolve a function's positional parameter ($1, $2, ...) when all in-file call sites agree."""
    if depth >= MAX_ALIAS_DEPTH or not call_sites or not pos_str.isdigit():
        return AMBIGUOUS
    idx = int(pos_str) - 1
    if idx < 0:
        return AMBIGUOUS
    calls = call_sites.get(owner)
    if not calls:
        return AMBIGUOUS
    key = (owner, pos_str)
    if key in visiting:
        return AMBIGUOUS
    next_visiting = visiting | {key}
    resolved = []
    for caller, call_ev_idx, args in calls:
        if idx >= len(args):
            return AMBIGUOUS
        val = _resolve_segs(
            caller, args[idx].segs, local_names, bindings, close_indices,
            call_ev_idx, next_visiting, depth + 1, call_sites=call_sites, allow_fallback=True,
        )
        # Never propagate PRIVATE_TEMP across a call site in case another file calls the same function.
        if val is PRIVATE_TEMP or val is AMBIGUOUS or not val:
            return AMBIGUOUS
        resolved.append(val)
    unique = set(resolved)
    return next(iter(unique)) if len(unique) == 1 else AMBIGUOUS


def _resolve_var(owner, name, local_names, bindings, close_indices=(), ev_idx=None,
                 visiting=frozenset(), depth=0, call_sites=None):
    """Resolve a variable in scope to PRIVATE_TEMP, a concrete/aliased string, or AMBIGUOUS."""
    if depth >= MAX_ALIAS_DEPTH or name in SPECIAL_VARS or name.isdigit():
        return AMBIGUOUS
    b_owner, vals = _lookup_bindings(owner, name, local_names, bindings)
    if not vals:
        return AMBIGUOUS
    key = (b_owner, name)
    if key in visiting:
        return AMBIGUOUS
    next_visiting = visiting | {key}
    # If a local variable is reassigned to mktemp right before use (no branch close between),
    # treat that use as a proven private temporary.
    if ev_idx is not None:
        prior = [entry for entry in vals if entry[0] < ev_idx]
        if prior:
            last_idx, last_segs, last_app = prior[-1]
            if not last_app and not _has_branch_close_between(close_indices, last_idx, ev_idx):
                last_val = _resolve_segs(b_owner, last_segs, local_names, bindings, close_indices,
                                         last_idx, next_visiting, depth + 1, call_sites=call_sites)
                if last_val is PRIVATE_TEMP:
                    return PRIVATE_TEMP
    non_empty = [entry for entry in vals if entry[2] or not _is_empty_segs(entry[1])]
    if not non_empty:
        return AMBIGUOUS
    resolved = []
    for a_idx, rhs_segs, is_app in non_empty:
        if is_app:
            return AMBIGUOUS
        val = _resolve_segs(b_owner, rhs_segs, local_names, bindings, close_indices,
                            a_idx, next_visiting, depth + 1, call_sites=call_sites)
        resolved.append(val)
    if all(v is PRIVATE_TEMP for v in resolved):
        return PRIVATE_TEMP
    if any(v is PRIVATE_TEMP or v is AMBIGUOUS for v in resolved):
        return AMBIGUOUS
    unique = set(resolved)
    if len(unique) == 1:
        val = next(iter(unique))
        return val if val else AMBIGUOUS
    return AMBIGUOUS


def _resolve_segs(owner, segs, local_names, bindings, close_indices=(), ev_idx=None,
                  visiting=frozenset(), depth=0, call_sites=None, allow_fallback=False):
    """Resolve Word segments to PRIVATE_TEMP, a concrete/aliased string, or AMBIGUOUS."""
    if not segs or depth >= MAX_ALIAS_DEPTH:
        return AMBIGUOUS
    # Proven private temp: leading non-empty segment is a mktemp sub or a proven mktemp variable.
    first = next((s for s in segs if not (s[0] == 'lit' and s[1] == '')), None)
    if first is None:
        return AMBIGUOUS
    first_k, first_v = first
    if first_k == 'sub' and _is_mktemp_sub(first_v):
        return PRIVATE_TEMP
    if first_k == 'var' and first_v not in SPECIAL_VARS and not first_v.isdigit():
        fv = _resolve_var(owner, first_v, local_names, bindings, close_indices, ev_idx,
                          visiting, depth + 1, call_sites=call_sites)
        if fv is PRIVATE_TEMP:
            return PRIVATE_TEMP
    if not _is_concrete_segs(segs, allow_pos=bool(call_sites) or allow_fallback):
        return AMBIGUOUS
    out = []
    for kind, val in segs:
        if kind == 'lit':
            out.append(val)
        elif kind == 'var':
            if val.isdigit():
                rv = _resolve_positional(owner, val, local_names, bindings, close_indices,
                                         call_sites, visiting, depth + 1)
                if rv is AMBIGUOUS:
                    if allow_fallback:
                        out.append(f'${val}')
                    else:
                        return AMBIGUOUS
                else:
                    out.append(rv)
            else:
                rv = _resolve_var(owner, val, local_names, bindings, close_indices, ev_idx,
                                  visiting, depth + 1, call_sites=call_sites)
                if rv is PRIVATE_TEMP or rv is AMBIGUOUS:
                    out.append(f'${val}')
                else:
                    out.append(rv)
    return ''.join(out)


def _resolve_target(word, owner, local_names, bindings, close_indices, ev_idx, call_sites=None):
    """Return resolved target string, PRIVATE_TEMP (skip), or None (skip empty/non-file)."""
    resolved = _resolve_segs(owner, word.segs, local_names, bindings, close_indices, ev_idx,
                             call_sites=call_sites)
    if resolved is PRIVATE_TEMP:
        return PRIVATE_TEMP
    if resolved is AMBIGUOUS:
        raw = _word_text(word)
        return raw if raw else None
    return resolved if resolved else None


def _strip_prefix_segs(segs, prefix_len):
    """Remove a leading literal prefix of prefix_len characters from Word segments."""
    out = []
    rem = prefix_len
    for kind, val in segs:
        if rem <= 0:
            out.append((kind, val))
        elif kind == 'lit':
            if len(val) <= rem:
                rem -= len(val)
            else:
                out.append(('lit', val[rem:]))
                rem = 0
        else:
            return None
    return out


def _word_basename(word, resolved):
    """Return the filename component of an mv source word without splitting inside $(...)."""
    if resolved and resolved is not PRIVATE_TEMP and '$(' not in resolved:
        base = os.path.basename(resolved.rstrip('/'))
        return base if base and base not in ('.', '..') else None
    tail = []
    for kind, val in reversed(word.segs):
        if kind == 'lit' and '/' in val:
            after = val.rsplit('/', 1)[1]
            if after:
                tail.append((kind, after))
            break
        tail.append((kind, val))
    tail.reverse()
    base = _segs_text(tail)
    if not base or base in ('.', '..'):
        return None
    return base


def _extract_mv_spec(args):
    """Return (dst_word, src_words, explicit_dir) for an `mv` command, or None."""
    i = 0
    opts_done = False
    pos = []
    target_dir = None
    while i < len(args):
        lit = args[i].lit()
        if not opts_done and lit == '--':
            opts_done = True
            i += 1
            continue
        if not opts_done and lit is not None and lit.startswith('-') and lit != '-':
            if lit == '-t' and i + 1 < len(args):
                target_dir = args[i + 1]
                i += 2
                continue
            if lit in MV_VALUED:
                i += 2
                continue
            i += 1
            continue
        if not opts_done and (_word_text(args[i]) or '').startswith(TARGET_DIR_PREFIX):
            rest = _strip_prefix_segs(args[i].segs, len(TARGET_DIR_PREFIX))
            if rest:
                td = jqargs.Word(args[i].line)
                td.segs = rest
                target_dir = td
            i += 1
            continue
        pos.append(args[i])
        i += 1
    if target_dir is not None:
        return (target_dir, pos, True) if pos else None
    if len(pos) >= 2:
        return (pos[-1], pos[:-1], len(pos) > 2)
    return None


def _extract_cat_reads(args):
    reads = []
    opts_done = False
    for a in args:
        lit = a.lit()
        if not opts_done and lit == '--':
            opts_done = True
            continue
        if not opts_done and lit is not None and lit.startswith('-') and lit != '-':
            continue
        if lit == '-':
            continue
        reads.append(a)
    return reads


def _extract_jq_reads(args):
    """Extract data file operands from a `jq` invocation, skipping its program and options."""
    i = 0
    opts_done = False
    has_prog = False
    no_files = False
    pos = []
    reads = []
    while i < len(args):
        lit = args[i].lit()
        if not opts_done and lit == '--':
            opts_done = True
            i += 1
            continue
        if not opts_done and lit in jqargs.VALUED:
            if lit in ('--slurpfile', '--rawfile') and i + 2 < len(args):
                reads.append(args[i + 2])
            i += jqargs.VALUED[lit]
            continue
        if not opts_done and lit in ('-f', '--from-file'):
            has_prog = True
            i += 2
            continue
        if not opts_done and lit is not None and lit.startswith('-') and lit != '-':
            if lit in JQ_NO_FILE_FLAGS:
                no_files = True
            elif not lit.startswith('--'):
                short = lit[1:]
                if 'f' in short:
                    has_prog = True
                    # If f ends the cluster, the next word is the program file.
                    if short.endswith('f'):
                        i += 2
                        continue
                if 'n' in short:
                    no_files = True
            i += 1
            continue
        pos.append(args[i])
        i += 1
    if no_files:
        return reads
    file_args = pos if has_prog else pos[1:]
    for a in file_args:
        if a.lit() != '-':
            reads.append(a)
    return reads


def _extract_prog_cmd_reads(cmd_name, args):
    """Extract file operands from grep/awk/sed, skipping options and the pattern/program arg."""
    valued = GREP_VALUED if cmd_name in ('grep', 'egrep', 'fgrep') else (AWK_VALUED if cmd_name in ('awk', 'gawk', 'mawk', 'nawk') else SED_VALUED)
    i = 0
    opts_done = False
    has_prog = False
    pos = []
    while i < len(args):
        lit = args[i].lit()
        if not opts_done and lit == '--':
            opts_done = True
            i += 1
            continue
        if not opts_done and lit is not None and lit.startswith('-') and lit != '-':
            if lit in valued:
                if lit in ('-e', '-f', '--regexp', '--file', '--expression'):
                    has_prog = True
                i += 2
                continue
            if not lit.startswith('--'):
                if any(lit.startswith(v) and len(lit) > len(v) for v in valued):
                    if lit.startswith(('-e', '-f')):
                        has_prog = True
                    i += 1
                    continue
                if any(ch in lit[1:] for ch in ('e', 'f')):
                    has_prog = True
            elif lit.startswith(('--regexp=', '--file=', '--expression=')):
                has_prog = True
            i += 1
            continue
        pos.append(args[i])
        i += 1
    file_args = pos if has_prog else pos[1:]
    reads = []
    for a in file_args:
        lit = a.lit()
        if lit == '-':
            continue
        if cmd_name in ('awk', 'gawk', 'mawk', 'nawk') and lit and AWK_ASSIGN_RE.match(lit):
            continue
        reads.append(a)
    return reads


def _collect_created_dirs(events, scopes, local_names, bindings, close_indices, call_sites):
    """Collect (owner, target) pairs created by `mkdir` in this file."""
    dirs = set()
    for ev_idx, (words, _) in enumerate(events):
        idx = _command_start(words)
        if idx is None or _word_text(words[idx]) != 'mkdir':
            continue
        owner = _scope_for_line(scopes, words[idx].line)[0]
        opts_done = False
        i = idx + 1
        while i < len(words):
            lit = words[i].lit()
            if not opts_done and lit == '--':
                opts_done = True
                i += 1
                continue
            if not opts_done and lit is not None and lit.startswith('-') and lit != '-':
                i += 2 if lit in ('-m', '--mode') else 1
                continue
            tgt = _resolve_target(words[i], owner, local_names, bindings, close_indices, ev_idx, call_sites)
            if tgt and tgt is not PRIVATE_TEMP:
                dirs.add((owner, tgt.rstrip('/')))
            i += 1
    return dirs


def collect_shell_rw(sf, scopes, lock_by_scope, rw_events, record_rw):
    """Parse a shell file with jqargs.Reader and record reads, writes, and atomic renames.

    Returns True when parsed cleanly, False when the shell syntax could not be parsed.
    """
    reader = _ShellReader(sf.text)
    try:
        reader.commands()
    except jqargs.Unread:
        return False

    eff_scopes = list(scopes) if scopes else [('<module>', 1, max(1, len(sf.lines)), False)]
    func_names = {owner for owner, *_ in eff_scopes if owner != '<module>'}
    local_names, bindings, close_indices = _collect_bindings(reader.events, eff_scopes)
    call_sites = _collect_call_sites(reader.events, eff_scopes, func_names)
    fd_vars = _collect_fd_vars(reader.events)
    created_dirs = _collect_created_dirs(reader.events, eff_scopes, local_names, bindings, close_indices, call_sites)

    def emit_resolved(target, op, owner, line, atomic=False):
        if target is None or target is PRIVATE_TEMP or _is_dev_non_file(target):
            return
        record_rw(
            rw_events, target, op, sf.path, owner, line,
            is_atomic=atomic, is_locked=lock_by_scope.get(owner, False),
        )

    def emit_target(word, op, line, ev_idx, atomic=False):
        owner = _scope_for_line(eff_scopes, line)[0]
        target = _resolve_target(word, owner, local_names, bindings, close_indices, ev_idx, call_sites)
        emit_resolved(target, op, owner, line, atomic=atomic)

    def is_file_dup_write(target_word, owner, ev_idx):
        """Return True when `>&word` (no leading fd) unambiguously writes to a file rather than an FD."""
        lit = target_word.lit()
        if lit is not None:
            return bool(lit and lit != '-' and not lit.isdigit())
        if _segs_ref_fd_var(target_word.segs, fd_vars, owner, local_names, bindings):
            return False
        resolved = _resolve_segs(owner, target_word.segs, local_names, bindings, close_indices, ev_idx,
                                 call_sites=call_sites)
        if resolved is PRIVATE_TEMP:
            return False
        if resolved is not AMBIGUOUS and '$' not in resolved:
            return bool(resolved and resolved != '-' and not resolved.isdigit())
        raw = resolved if isinstance(resolved, str) else (_word_text(target_word) or '')
        return '/' in raw

    for ev_idx, (words, redirs) in enumerate(reader.events):
        # 1. Real shell redirections (outside quotes, arithmetic, [[ ]], comments, heredocs).
        for op, fd, target_word, rline in redirs:
            if op in ('<<', '<<-', '<<<', '>>', '&>>'):
                continue
            if op in ('>&', '<&'):
                if op == '>&' and fd is None:
                    owner = _scope_for_line(eff_scopes, rline)[0]
                    if is_file_dup_write(target_word, owner, ev_idx):
                        emit_target(target_word, 'write', rline, ev_idx, atomic=False)
                continue
            if op in ('>', '>|', '&>'):
                emit_target(target_word, 'write', rline, ev_idx, atomic=False)
            elif op == '<>':
                emit_target(target_word, 'read', rline, ev_idx)
                emit_target(target_word, 'write', rline, ev_idx, atomic=False)
            elif op == '<':
                emit_target(target_word, 'read', rline, ev_idx)

        # 2. Parsed command operands (mv, cat, jq, grep, awk, sed).
        idx = _command_start(words)
        if idx is None:
            continue
        cmd_raw = _word_text(words[idx])
        if not cmd_raw or '$' in cmd_raw:
            continue
        cmd_name = os.path.basename(cmd_raw)
        args = words[idx + 1:]
        cmd_line = words[idx].line
        if cmd_name == 'mv':
            spec = _extract_mv_spec(args)
            if spec is None:
                continue
            dst_word, src_words, explicit_dir = spec
            owner = _scope_for_line(eff_scopes, dst_word.line)[0]
            dst_target = _resolve_target(dst_word, owner, local_names, bindings, close_indices, ev_idx, call_sites)
            if dst_target is None or dst_target is PRIVATE_TEMP:
                continue
            into_dir = explicit_dir or dst_target.endswith('/') or (owner, dst_target.rstrip('/')) in created_dirs
            if into_dir and src_words:
                base_dir = dst_target.rstrip('/')
                for src in src_words:
                    src_target = _resolve_target(src, owner, local_names, bindings, close_indices, ev_idx, call_sites)
                    if src_target is PRIVATE_TEMP:
                        emit_resolved(dst_target, 'write', owner, dst_word.line, atomic=True)
                        continue
                    fname = _word_basename(src, src_target)
                    final = f'{base_dir}/{fname}' if fname else dst_target
                    emit_resolved(final, 'write', owner, dst_word.line, atomic=True)
            else:
                emit_resolved(dst_target, 'write', owner, dst_word.line, atomic=True)
        elif cmd_name == 'cat':
            for src in _extract_cat_reads(args):
                emit_target(src, 'read', cmd_line, ev_idx)
        elif cmd_name == 'jq':
            for src in _extract_jq_reads(args):
                emit_target(src, 'read', cmd_line, ev_idx)
        elif cmd_name in ('grep', 'egrep', 'fgrep', 'awk', 'gawk', 'mawk', 'nawk', 'sed'):
            for src in _extract_prog_cmd_reads(cmd_name, args):
                emit_target(src, 'read', cmd_line, ev_idx)
    return True

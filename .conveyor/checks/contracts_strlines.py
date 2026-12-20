# SPDX-License-Identifier: Apache-2.0
"""Source-line attribution helpers for flattened Python string expressions."""
import ast
import re

STR_START_RE = re.compile(r'([rRuUbBfF]*)("""|\'\'\'|"|\')')


def _utf8_slice(line, start=None, end=None):
    return line.encode('utf-8')[start:end].decode('utf-8', errors='replace')


def _slice_span(raw_lines, lineno, col, end_lineno, end_col):
    if lineno == end_lineno:
        return _utf8_slice(raw_lines[lineno - 1], col, end_col)
    parts = [_utf8_slice(raw_lines[lineno - 1], col)]
    parts.extend(raw_lines[lineno:end_lineno - 1])
    parts.append(_utf8_slice(raw_lines[end_lineno - 1], None, end_col))
    return '\n'.join(parts)


def _decode_str_piece(raw_chunk, quote, is_raw, is_fstr):
    prefix = 'r' if is_raw else ''
    try:
        val = ast.literal_eval(prefix + quote + raw_chunk + quote)
    except (SyntaxError, ValueError):
        val = raw_chunk
    if is_fstr:
        val = val.replace('{{', '{').replace('}}', '}')
    return val


def _consume_quoted(text, start, start_line, quote, is_raw, is_fstr):
    """Consume inside an open string literal; return (piece, next_idx, next_line, closed)."""
    qlen = len(quote)
    n = len(text)
    i = start
    while i < n:
        if text[i] == '\\' and not is_raw:
            i += 2
            continue
        if text.startswith(quote, i):
            raw_chunk = text[start:i]
            piece = (start_line, _decode_str_piece(raw_chunk, quote, is_raw, is_fstr))
            return piece, i + qlen, start_line + raw_chunk.count('\n'), True
        i += 1
    raw_chunk = text[start:]
    return (start_line, _decode_str_piece(raw_chunk, quote, is_raw, is_fstr)), n, start_line + raw_chunk.count('\n'), False


def _scan_str_tokens(text, start_line, state=(None, False, False)):
    """Split adjacent Python string literals into ([(lineno, decoded), ...], (quote, is_raw, is_fstr))."""
    pieces = []
    line = start_line
    cur_quote, cur_raw, cur_fstr = state
    i = 0
    n = len(text)
    while i < n:
        if cur_quote is not None:
            piece, i, line, closed = _consume_quoted(text, i, line, cur_quote, cur_raw, cur_fstr)
            pieces.append(piece)
            if closed:
                cur_quote, cur_raw, cur_fstr = None, False, False
            continue
        ch = text[i]
        if ch in ' \t\r\n\\()':
            line += ch == '\n'
            i += 1
            continue
        if ch == '#':
            nl = text.find('\n', i)
            if nl == -1:
                break
            line += 1
            i = nl + 1
            continue
        m = STR_START_RE.match(text, i)
        if not m:
            break
        prefs = m.group(1).lower()
        cur_quote = m.group(2)
        cur_raw = 'r' in prefs
        cur_fstr = 'f' in prefs
        i = m.end()
    return pieces, (cur_quote, cur_raw, cur_fstr)


def _const_pieces(raw_lines, node, state=(None, False, False)):
    """Return ([(lineno, text), ...], end_state) for an ast.Constant string node."""
    end_ln = getattr(node, 'end_lineno', None)
    if not raw_lines or end_ln is None:
        return [(node.lineno, node.value)], state
    if end_ln == node.lineno:
        if state[0] is not None:
            span = _slice_span(raw_lines, node.lineno, node.col_offset, end_ln, node.end_col_offset)
            _, next_state = _scan_str_tokens(span, node.lineno, state)
            return [(node.lineno, node.value)], next_state
        return [(node.lineno, node.value)], state
    span = _slice_span(raw_lines, node.lineno, node.col_offset, end_ln, node.end_col_offset)
    pieces, next_state = _scan_str_tokens(span, node.lineno, state)
    if ''.join(t for _, t in pieces) == node.value:
        return pieces, next_state
    return [(node.lineno, node.value)], state


def _lookup_piece_line(pieces, target_pos, fallback):
    cur = 0
    for pln, ptext in pieces:
        if cur <= target_pos < cur + len(ptext):
            return pln + ptext[:target_pos - cur].count('\n')
        cur += len(ptext)
    return fallback


def _joined_str_hit_origin(node, target_pos, env, prefix_fns, base_line, raw_lines, flatten_expr, fmt_spec_re):
    cur = 0
    prev_end = (node.lineno, node.col_offset) if raw_lines else None
    jstate = (None, False, False)
    for v in node.values:
        if raw_lines and prev_end is not None:
            gap = _slice_span(raw_lines, prev_end[0], prev_end[1], v.lineno, v.col_offset)
            if gap:
                _, jstate = _scan_str_tokens(gap, prev_end[0], jstate)
        if isinstance(v, ast.Constant) and isinstance(v.value, str):
            pieces, jstate = _const_pieces(raw_lines, v, jstate)
            seg = v.value
            if cur <= target_pos < cur + len(seg):
                return ('lit', _lookup_piece_line(pieces, target_pos - cur, getattr(v, 'lineno', base_line)))
            cur += len(seg)
        elif isinstance(v, ast.FormattedValue):
            seg = flatten_expr(v.value, env, prefix_fns)
            if cur <= target_pos < cur + len(seg):
                return expr_hit_origin(
                    v.value,
                    target_pos - cur,
                    env,
                    prefix_fns,
                    getattr(v, 'lineno', base_line),
                    raw_lines,
                    flatten_expr,
                    fmt_spec_re,
                )
            cur += len(seg)
        if raw_lines and getattr(v, 'end_lineno', None) is not None:
            prev_end = (v.end_lineno, v.end_col_offset)
    return ('lit', getattr(node, 'lineno', base_line))


def _mod_hit_origin(node, target_pos, env, prefix_fns, base_line, raw_lines, fmt_spec_re, flatten_expr):
    fmt = flatten_expr(node.left, env, prefix_fns)
    arg_nodes = list(node.right.elts) if isinstance(node.right, (ast.Tuple, ast.List)) else [node.right]
    arg_flats = [flatten_expr(e, env, prefix_fns) for e in arg_nodes]
    fmt_pos = 0
    out_pos = 0
    idx = 0
    for m in fmt_spec_re.finditer(fmt):
        lit_len = m.start() - fmt_pos
        if out_pos <= target_pos < out_pos + lit_len:
            return expr_hit_origin(node.left, fmt_pos + (target_pos - out_pos), env, prefix_fns, base_line, raw_lines, flatten_expr, fmt_spec_re)
        out_pos += lit_len
        if m.group(0) == '%%':
            if target_pos == out_pos:
                return expr_hit_origin(node.left, m.start(), env, prefix_fns, base_line, raw_lines, flatten_expr, fmt_spec_re)
            out_pos += 1
        else:
            val = arg_flats[idx] if idx < len(arg_flats) else ''
            if out_pos <= target_pos < out_pos + len(val) and idx < len(arg_nodes):
                return expr_hit_origin(arg_nodes[idx], target_pos - out_pos, env, prefix_fns, base_line, raw_lines, flatten_expr, fmt_spec_re)
            out_pos += len(val)
            idx += 1
        fmt_pos = m.end()
    return expr_hit_origin(node.left, fmt_pos + max(0, target_pos - out_pos), env, prefix_fns, base_line, raw_lines, flatten_expr, fmt_spec_re)


def expr_hit_origin(node, target_pos, env, prefix_fns, base_line, raw_lines, flatten_expr, fmt_spec_re=None):
    """Return ('var', name) or ('lit', lineno) for an offset inside a flattened string expression."""
    if isinstance(node, ast.Name):
        return ('var', node.id)
    if isinstance(node, ast.Constant) and isinstance(node.value, str):
        pieces, _ = _const_pieces(raw_lines, node)
        return ('lit', _lookup_piece_line(pieces, max(0, target_pos), node.lineno))
    if isinstance(node, ast.JoinedStr):
        return _joined_str_hit_origin(node, target_pos, env, prefix_fns, base_line, raw_lines, flatten_expr, fmt_spec_re)
    if isinstance(node, ast.BinOp) and isinstance(node.op, ast.Add):
        left = flatten_expr(node.left, env, prefix_fns)
        if target_pos < len(left):
            return expr_hit_origin(node.left, target_pos, env, prefix_fns, base_line, raw_lines, flatten_expr, fmt_spec_re)
        return expr_hit_origin(node.right, target_pos - len(left), env, prefix_fns, base_line, raw_lines, flatten_expr, fmt_spec_re)
    if isinstance(node, ast.BinOp) and isinstance(node.op, ast.Mod) and fmt_spec_re is not None:
        return _mod_hit_origin(node, target_pos, env, prefix_fns, base_line, raw_lines, fmt_spec_re, flatten_expr)
    if isinstance(node, ast.IfExp):
        body = flatten_expr(node.body, env, prefix_fns)
        if target_pos < len(body):
            return expr_hit_origin(node.body, target_pos, env, prefix_fns, base_line, raw_lines, flatten_expr, fmt_spec_re)
        return expr_hit_origin(node.orelse, max(0, target_pos - len(body) - 1), env, prefix_fns, base_line, raw_lines, flatten_expr, fmt_spec_re)
    return ('lit', getattr(node, 'lineno', base_line))

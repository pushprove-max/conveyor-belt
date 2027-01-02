# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server_term_host.py: tmux history command building, bounded JSON capping, and parsing.
import json
import shlex

import dashboard_server_term_grants as _term_grants

TERM_HISTORY_MAX_BYTES = 4 * 1024 * 1024


def _term_history_tmux_args(tmux_sid, line_count):
    """Build one tmux command sequence checking session existence, printing metadata, and capturing with -J."""
    target = f'={tmux_sid}:'
    dead_cap = shlex.join(['capture-pane', '-p', '-J', '-S', f'-{line_count}', '-t', target])
    live_cap = shlex.join(['capture-pane', '-p', '-J', '-S', f'-{line_count}', '-E', '-1', '-t', target])
    live_if = shlex.join(['if-shell', '-F', '-t', target, '#{!=:#{history_size},0}', live_cap])
    return [
        'has-session', '-t', f'={tmux_sid}', ';',
        'display-message', '-p', '-t', target, '#{history_size}\t#{alternate_on}\t#{pane_dead}', ';',
        'if-shell', '-F', '-t', target, '#{pane_dead}', dead_cap, live_if,
    ]


def _term_json_str_tail(text, max_json_bytes, dumps):
    """Return the longest suffix of text whose JSON-encoded representation (including quotes) fits max_json_bytes."""
    if max_json_bytes < 2:
        return ''
    if len(dumps(text)) <= max_json_bytes:
        return text
    lo, hi = 0, len(text)
    while lo < hi:
        mid = (lo + hi) // 2
        if len(dumps(text[mid:])) <= max_json_bytes:
            hi = mid
        else:
            lo = mid + 1
    return text[lo:]


def _term_cap_history_lines(lines, history_size, alternate_on, max_bytes=TERM_HISTORY_MAX_BYTES):
    """Drop oldest history lines so the serialized JSON response fits within max_bytes.
    Returns (kept_lines, truncated)."""
    if not lines:
        return lines, False
    dumps = json.dumps
    overhead = len(dumps(
        {'lines': [], 'historySize': history_size, 'alternateOn': alternate_on, 'truncated': True},
        separators=(',', ':'),
    ))
    budget = max(0, max_bytes - overhead)
    total = 0
    kept_rev = []
    truncated = False
    for idx in range(len(lines) - 1, -1, -1):
        line = lines[idx]
        cost = len(dumps(line)) + (1 if kept_rev else 0)
        if total + cost > budget:
            truncated = True
            if not kept_rev:
                kept_rev.append(_term_json_str_tail(line, budget, dumps))
            break
        kept_rev.append(line)
        total += cost
    if not truncated:
        return lines, False
    kept_rev.reverse()
    return kept_rev, True


def _term_parse_history_output(stdout, max_bytes=TERM_HISTORY_MAX_BYTES):
    """Strictly parse combined metadata + capture-pane stdout and enforce the bounded JSON byte cap."""
    refuse = _term_grants._term_refuse
    if '\n' not in stdout:
        raise refuse('unexpected terminal history metadata', 502, 'tmux-failed')
    meta_line, cap_out = stdout.split('\n', 1)
    meta_line = meta_line.removesuffix('\r')
    parts = meta_line.split('\t')
    if (len(parts) != 3 or not (parts[0].isascii() and parts[0].isdigit())
            or parts[1] not in ('0', '1') or parts[2] not in ('0', '1')):
        raise refuse('unexpected terminal history metadata', 502, 'tmux-failed')
    history_size, alternate_on, pane_dead = int(parts[0]), parts[1] == '1', parts[2] == '1'
    if not pane_dead and history_size == 0:
        if cap_out:
            raise refuse('unexpected terminal history metadata', 502, 'tmux-failed')
        return {'lines': [], 'historySize': 0, 'alternateOn': alternate_on}
    lines = cap_out.removesuffix('\n').split('\n') if cap_out else []
    if pane_dead:
        if lines and lines[-1].startswith('Pane is dead ('):
            status_line = lines.pop()
            while lines and lines[-1] == '':
                lines.pop()
            lines.append(status_line)
        else:
            while lines and lines[-1] == '':
                lines.pop()
    lines, truncated = _term_cap_history_lines(lines, history_size, alternate_on, max_bytes=max_bytes)
    res = {'lines': lines, 'historySize': history_size, 'alternateOn': alternate_on}
    if truncated:
        res['truncated'] = True
    return res


def _term_capture_history_with(run_fn, tmux_sid, line_count, check_rc_fn):
    """Single-call #{history_size}/#{alternate_on}/#{pane_dead} metadata check and plain-text capture-pane -J."""
    run = run_fn(*_term_history_tmux_args(tmux_sid, line_count))
    check_rc_fn(run, 'could not read terminal history')
    return _term_parse_history_output(run.stdout)

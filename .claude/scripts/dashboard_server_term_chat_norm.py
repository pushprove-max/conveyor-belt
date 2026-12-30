# SPDX-License-Identifier: Apache-2.0
# Pure-stdlib transcript path validator, incremental JSONL/SQLite/Foreman reader,
# and 5-source canonical event normalizer. Also executed over SSH stdin for host-* sessions.
import base64
import errno
import glob
import hashlib
import heapq
import json
import os
import re
import sqlite3
import stat
import sys
import time
from contextlib import closing
from datetime import UTC, datetime
from pathlib import Path

TERM_CHAT_MAX_BYTES = 4 * 1024 * 1024
TERM_CHAT_MAX_LINE_BYTES = 1 * 1024 * 1024
TERM_CHAT_TAIL_EVENTS = 200
TERM_CHAT_TAIL_SEEK_BYTES = 512 * 1024
TERM_CHAT_HEAD_BYTES = 256
TERM_CHAT_OPENCODE_OVERLAP_MS = 1000
TERM_CHAT_CURSOR_RE = re.compile(r'^[A-Za-z0-9._:=-]{1,512}$')
TERM_CHAT_CLIS = frozenset({'claude', 'codex', 'opencode', 'antigravity'})
TERM_CHAT_PANE_FMT = (
    '#{pane_id}\t#{@conveyor_kind}\t#{@conveyor_repo}\t#{@conveyor_cli}\t'
    '#{@conveyor_agent_session}\t#{@conveyor_agent_transcript}\t'
    '#{@conveyor_foreman_dir}\t#{@conveyor_foreman_cli}\t#{@conveyor_foreman_session}\t'
    '#{pane_current_path}\t#{pane_dead}'
)


def _iso_ts(value):
    if value is None or value == '':
        return None
    if isinstance(value, (int, float)) and not isinstance(value, bool):
        secs = value / 1000.0 if value > 1e11 else float(value)
        try:
            return datetime.fromtimestamp(secs, tz=UTC).isoformat().replace('+00:00', 'Z')
        except (OSError, OverflowError, ValueError):
            return None
    return value if isinstance(value, str) else None


def _encode_cursor(payload):
    raw = json.dumps(payload, separators=(',', ':'), sort_keys=True).encode('utf-8')
    return base64.urlsafe_b64encode(raw).decode('ascii').rstrip('=')


def _decode_cursor(token):
    if not token or not isinstance(token, str) or not TERM_CHAT_CURSOR_RE.fullmatch(token):
        return None
    pad = '=' * (-len(token) % 4)
    try:
        data = json.loads(base64.urlsafe_b64decode(token + pad).decode('utf-8'))
    except (ValueError, UnicodeDecodeError):
        return None
    if not isinstance(data, dict) or data.get('v') != 1 or not isinstance(data.get('s'), str):
        return None
    return data


def _clean_path(path):
    if not isinstance(path, str) or not path or not os.path.isabs(path):
        return None
    if any(ord(c) < 0x20 or ord(c) == 0x7F for c in path):
        return None
    if '..' in path.split('/'):
        return None
    return path


def _walk_nofollow_open(root_real, rel_path, *, max_bytes=None):
    parts = [p for p in rel_path.split('/') if p and p != '.']
    if not parts or any(p == '..' for p in parts):
        raise ValueError(f'unsafe relative path: {rel_path!r}')
    flags_dir = os.O_RDONLY | getattr(os, 'O_DIRECTORY', 0)
    flags_nf = os.O_RDONLY | getattr(os, 'O_NOFOLLOW', 0) | getattr(os, 'O_NONBLOCK', 0)
    fds = []
    try:
        cur = os.open(root_real, flags_dir)
        fds.append(cur)
        for part in parts[:-1]:
            cur = os.open(part, flags_nf | getattr(os, 'O_DIRECTORY', 0), dir_fd=cur)
            fds.append(cur)
        leaf = os.open(parts[-1], flags_nf, dir_fd=cur)
        st = os.fstat(leaf)
        if not stat.S_ISREG(st.st_mode):
            os.close(leaf)
            raise ValueError('transcript path is not a regular file')
        if max_bytes is not None and st.st_size > max_bytes:
            os.close(leaf)
            raise ValueError('transcript file exceeds size limit')
        return leaf, st
    finally:
        for fd in fds:
            os.close(fd)


def open_validated_regular(path, allowed_roots, *, max_bytes=None):
    """Validate path sits under an allowed root by dirfd walk with O_NOFOLLOW and S_ISREG."""
    clean = _clean_path(path)
    if clean is None:
        raise ValueError('invalid transcript path')
    for root in allowed_roots:
        if not isinstance(root, str) or not root or not os.path.isabs(root):
            continue
        try:
            root_real = os.path.realpath(root)
        except OSError:
            continue
        rel = None
        for prefix in (root.rstrip('/') + '/', root_real.rstrip('/') + '/'):
            if clean.startswith(prefix):
                rel = clean[len(prefix):]
                break
        if not rel:
            continue
        try:
            return _walk_nofollow_open(root_real, rel, max_bytes=max_bytes)
        except OSError as exc:
            if exc.errno == errno.ELOOP:
                raise ValueError('transcript path cannot traverse a symlink') from exc
            if exc.errno == errno.ENXIO:
                raise ValueError('transcript path is not a regular file') from exc
            if exc.errno == errno.ENOENT:
                raise FileNotFoundError(clean) from exc
            raise ValueError(f'cannot open transcript path: {exc.strerror}') from exc
    raise ValueError('transcript path is outside allowed roots')


def _read_head_hash(fd, length):
    if length <= 0:
        return hashlib.sha256(b'').hexdigest()
    os.lseek(fd, 0, os.SEEK_SET)
    chunks = []
    remaining = length
    while remaining > 0:
        chunk = os.read(fd, remaining)
        if not chunk:
            break
        chunks.append(chunk)
        remaining -= len(chunk)
    return hashlib.sha256(b''.join(chunks)).hexdigest()


def _check_codex_session_meta(fd, expected_sid, max_line_bytes=TERM_CHAT_MAX_LINE_BYTES):
    """Verify line 1 session_meta.payload.id when tail seeking skips the start of a Codex rollout."""
    if not expected_sid:
        return
    os.lseek(fd, 0, os.SEEK_SET)
    buf = b''
    while len(buf) <= max_line_bytes:
        chunk = os.read(fd, min(65536, max_line_bytes + 1 - len(buf)))
        if not chunk:
            break
        nl = chunk.find(b'\n')
        if nl != -1:
            buf += chunk[:nl]
            break
        buf += chunk
    if not buf:
        return
    try:
        meta = json.loads(buf.decode('utf-8'))
    except (UnicodeDecodeError, ValueError):
        return
    if isinstance(meta, dict) and meta.get('type') == 'session_meta':
        payload = meta.get('payload')
        meta_id = payload.get('id') if isinstance(payload, dict) else None
        if meta_id and meta_id != expected_sid:
            raise ValueError('codex rollout session id mismatch')


def _read_jsonl_incremental(path, allowed_roots, source, file_id, cursor_tok, tail, *,
                            max_line_bytes=TERM_CHAT_MAX_LINE_BYTES, header_check=None):
    """Read complete JSONL lines incrementally with truncation/replacement reset and oversized-line skip."""
    fd, st = open_validated_regular(path, allowed_roots)
    try:
        cur = _decode_cursor(cursor_tok)
        reset = False
        offset = 0
        if cur is not None:
            head_len = cur.get('hl')
            valid = (
                cur.get('s') == source and cur.get('id') == file_id
                and type(cur.get('dev')) is int and cur['dev'] == st.st_dev
                and type(cur.get('ino')) is int and cur['ino'] == st.st_ino
                and type(cur.get('off')) is int and 0 <= cur['off'] <= st.st_size
                and type(head_len) is int and 0 <= head_len <= st.st_size
                and isinstance(cur.get('head'), str)
                and _read_head_hash(fd, head_len) == cur['head']
            )
            if valid:
                offset = cur['off']
            else:
                reset = True
        elif cursor_tok is not None:
            reset = True
        if tail and offset == 0 and st.st_size > TERM_CHAT_TAIL_SEEK_BYTES:
            seek_pos = st.st_size - TERM_CHAT_TAIL_SEEK_BYTES
            os.lseek(fd, seek_pos, os.SEEK_SET)
            buf = b''
            while True:
                chunk = os.read(fd, 65536)
                if not chunk:
                    offset = st.st_size
                    break
                nl = chunk.find(b'\n')
                if nl != -1:
                    offset = seek_pos + len(buf) + nl + 1
                    break
                buf += chunk
            if header_check is not None:
                header_check(fd)
        os.lseek(fd, offset, os.SEEK_SET)
        records, oversized = [], []
        pos = line_start = offset
        pending = b''
        skipping, skip_len = False, 0
        while pos < st.st_size:
            chunk = os.read(fd, min(65536, st.st_size - pos))
            if not chunk:
                break
            pos += len(chunk)
            idx = 0
            while idx < len(chunk):
                nl = chunk.find(b'\n', idx)
                if nl == -1:
                    seg = chunk[idx:]
                    if skipping:
                        skip_len += len(seg)
                    elif len(pending) + len(seg) > max_line_bytes:
                        skipping, skip_len, pending = True, len(pending) + len(seg), b''
                    else:
                        pending += seg
                    idx = len(chunk)
                else:
                    seg = chunk[idx:nl + 1]
                    if skipping:
                        oversized.append((line_start, skip_len + len(seg)))
                        skipping, skip_len = False, 0
                    elif len(pending) + len(seg) > max_line_bytes:
                        oversized.append((line_start, len(pending) + len(seg)))
                        pending = b''
                    else:
                        records.append((line_start, pending + seg))
                        pending = b''
                    line_start = pos - (len(chunk) - (nl + 1))
                    idx = nl + 1
        new_hl = min(st.st_size, TERM_CHAT_HEAD_BYTES)
        new_cursor = _encode_cursor({
            'v': 1, 's': source, 'id': file_id, 'dev': st.st_dev, 'ino': st.st_ino,
            'off': line_start, 'hl': new_hl, 'head': _read_head_hash(fd, new_hl),
        })
        return records, oversized, new_cursor, reset
    finally:
        os.close(fd)


def _text_from_blocks(content):
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        parts = []
        for item in content:
            if isinstance(item, str):
                parts.append(item)
            elif isinstance(item, dict):
                t = item.get('text') or item.get('thinking')
                if isinstance(t, str):
                    parts.append(t)
        return '\n'.join(parts)
    if isinstance(content, dict):
        return json.dumps(content, ensure_ascii=False)
    return '' if content is None else str(content)


def _merge_tool_event(events, by_id, call_id, *, ts=None, tool=None, tool_input=None, output=None,
                      is_error=False, status=None, ev_id=None, rev=None):
    bid = ev_id or f'tool:{call_id}'
    if bid in by_id:
        ev = by_id[bid]
        if output is not None:
            ev.update(output=output, isError=bool(is_error),
                      status='error' if is_error else (status or 'ok'),
                      rev=max(ev['rev'] + 1, rev or 2))
        if tool and not ev.get('tool'):
            ev['tool'] = tool
        if tool_input is not None and ev.get('input') is None:
            ev['input'] = tool_input
        if ts and not ev.get('ts'):
            ev['ts'] = ts
        return ev
    ev = {
        'id': bid, 'kind': 'tool', 'rev': rev if rev is not None else (2 if output is not None else 1),
        'role': 'assistant', 'ts': ts, 'callId': call_id, 'tool': tool or '',
        'input': tool_input, 'output': output, 'isError': bool(is_error),
        'status': status or (('error' if is_error else 'ok') if output is not None else 'pending'),
        'text': output if isinstance(output, str) else (tool or ''),
    }
    by_id[bid] = ev
    events.append(ev)
    return ev


def _oversized_events(oversized):
    return [{
        'id': f'meta:oversized:{start}', 'kind': 'meta', 'rev': 1, 'role': 'system',
        'ts': None, 'metaType': 'oversized', 'text': f'Skipped oversized record ({length} bytes).',
    } for start, length in oversized]


def _normalize_claude(records, oversized):
    events, by_id = [], {}
    for start, raw in records:
        try:
            rec = json.loads(raw.decode('utf-8'))
        except (UnicodeDecodeError, ValueError):
            continue
        if not isinstance(rec, dict):
            continue
        rtype, ts = rec.get('type'), _iso_ts(rec.get('timestamp'))
        uid = rec.get('uuid') or rec.get('id') or f'line-{start}'
        if rtype in ('user', 'assistant'):
            msg = rec.get('message')
            content = msg.get('content') if isinstance(msg, dict) else rec.get('content')
            if isinstance(content, str):
                events.append({'id': f'{uid}:0', 'kind': rtype, 'rev': 1, 'role': rtype, 'ts': ts, 'text': content})
            elif isinstance(content, list):
                for idx, block in enumerate(content):
                    if not isinstance(block, dict):
                        continue
                    btype = block.get('type')
                    if btype == 'text':
                        events.append({'id': f'{uid}:{idx}', 'kind': rtype, 'rev': 1, 'role': rtype,
                                       'ts': ts, 'text': block.get('text', '')})
                    elif rtype == 'user' and btype == 'tool_result':
                        call_id = block.get('tool_use_id') or f'{uid}:{idx}'
                        _merge_tool_event(events, by_id, call_id, ts=ts,
                                          output=_text_from_blocks(block.get('content')),
                                          is_error=bool(block.get('is_error')), rev=2)
                    elif rtype == 'assistant' and btype == 'thinking':
                        events.append({'id': f'{uid}:{idx}', 'kind': 'thinking', 'rev': 1, 'role': 'assistant',
                                       'ts': ts, 'text': block.get('thinking', '')})
                    elif rtype == 'assistant' and btype == 'tool_use':
                        call_id, name, tin = block.get('id') or f'{uid}:{idx}', block.get('name') or '', block.get('input')
                        if name == 'AskUserQuestion':
                            qs = tin.get('questions', []) if isinstance(tin, dict) else []
                            qtext = qs[0].get('question', '') if qs and isinstance(qs[0], dict) else _text_from_blocks(tin)
                            events.append({'id': f'prompt:{call_id}', 'kind': 'prompt', 'rev': 1, 'role': 'assistant',
                                           'ts': ts, 'promptId': call_id, 'tool': name, 'questions': qs, 'text': qtext})
                        else:
                            _merge_tool_event(events, by_id, call_id, ts=ts, tool=name, tool_input=tin, rev=1)
        elif rtype in ('system', 'summary'):
            text = rec.get('summary') or rec.get('message') or rec.get('content') or ''
            if isinstance(text, dict):
                text = _text_from_blocks(text.get('content'))
            events.append({'id': f'{uid}:0', 'kind': 'meta', 'rev': 1, 'role': 'system',
                           'ts': ts, 'metaType': rtype, 'text': str(text)})
    events.extend(_oversized_events(oversized))
    return events


def _normalize_codex(records, oversized, expected_sid=None):
    events, by_id, seen_text = [], {}, set()
    for start, raw in records:
        try:
            rec = json.loads(raw.decode('utf-8'))
        except (UnicodeDecodeError, ValueError):
            continue
        if not isinstance(rec, dict):
            continue
        rtype, ts = rec.get('type'), _iso_ts(rec.get('timestamp'))
        payload = rec.get('payload') if isinstance(rec.get('payload'), dict) else {}
        if rtype == 'session_meta':
            meta_id = payload.get('id')
            if expected_sid and meta_id and meta_id != expected_sid:
                raise ValueError('codex rollout session id mismatch')
            events.append({'id': f'meta:session:{meta_id or start}', 'kind': 'meta', 'rev': 1, 'role': 'system',
                           'ts': ts, 'metaType': 'session_meta', 'text': str(meta_id or '')})
        elif rtype == 'event_msg':
            ptype = payload.get('type')
            if ptype == 'task_started':
                seen_text.clear()
                continue
            mapping = {'user_message': ('user', 'user', 'message'),
                       'agent_message': ('assistant', 'assistant', 'message'),
                       'agent_reasoning': ('thinking', 'assistant', 'text')}
            if ptype in mapping:
                kind, role, field = mapping[ptype]
                text = payload.get(field) or ''
                key = (kind, text.strip())
                if text and key not in seen_text:
                    seen_text.add(key)
                    events.append({'id': f'codex:{kind[0]}:{start}', 'kind': kind, 'rev': 1,
                                   'role': role, 'ts': ts, 'text': text})
        elif rtype == 'response_item':
            ptype = payload.get('type')
            if ptype == 'message':
                role = payload.get('role')
                text = _text_from_blocks(payload.get('content'))
                kind = 'user' if role == 'user' else ('assistant' if role == 'assistant' else 'meta')
                key = (kind, text.strip())
                if kind in ('user', 'assistant') and text and key in seen_text:
                    continue
                if kind in ('user', 'assistant') and text:
                    seen_text.add(key)
                ev = {'id': payload.get('id') or f'codex:m:{start}', 'kind': kind, 'rev': 1,
                      'role': role or 'system', 'ts': ts, 'text': text}
                if kind == 'meta':
                    ev['metaType'] = 'message'
                events.append(ev)
            elif ptype == 'reasoning':
                text = _text_from_blocks(payload.get('summary') or payload.get('content'))
                key = ('thinking', text.strip())
                if text and key not in seen_text:
                    seen_text.add(key)
                    events.append({'id': payload.get('id') or f'codex:r:{start}', 'kind': 'thinking', 'rev': 1,
                                   'role': 'assistant', 'ts': ts, 'text': text})
            elif ptype in ('function_call', 'custom_tool_call'):
                call_id = payload.get('call_id') or f'call-{start}'
                name = payload.get('name') or ''
                tin = payload.get('arguments') if ptype == 'function_call' else payload.get('input')
                if name in ('request_user_input', 'ask_question', 'ask'):
                    events.append({'id': f'prompt:{call_id}', 'kind': 'prompt', 'rev': 1, 'role': 'assistant',
                                   'ts': ts, 'promptId': call_id, 'tool': name, 'text': str(tin or '')})
                else:
                    _merge_tool_event(events, by_id, call_id, ts=ts, tool=name, tool_input=tin, rev=1)
            elif ptype in ('function_call_output', 'custom_tool_call_output'):
                call_id = payload.get('call_id') or f'call-{start}'
                raw_out = payload.get('output')
                out = raw_out if isinstance(raw_out, str) else json.dumps(raw_out, ensure_ascii=False)
                _merge_tool_event(events, by_id, call_id, ts=ts, output=out,
                                  is_error=isinstance(raw_out, dict) and bool(raw_out.get('error')), rev=2)
    events.extend(_oversized_events(oversized))
    return events


def _normalize_opencode_row(msg_id, msg_type, msg_updated, ordinal, part_type, call_id, part_updated, raw_data):
    try:
        data = json.loads(raw_data) if isinstance(raw_data, str) else (raw_data if isinstance(raw_data, dict) else {})
    except ValueError:
        data = {}
    if not isinstance(data, dict):
        data = {}
    bid = f'{msg_id}:{ordinal}'
    rev = int(max(part_updated or 0, msg_updated or 0) or 1)
    ts = _iso_ts(rev)
    role = 'user' if msg_type == 'user' else ('assistant' if msg_type == 'assistant' else 'system')
    if part_type == 'text':
        return {'id': bid, 'kind': 'user' if role == 'user' else 'assistant', 'rev': rev,
                'role': role, 'ts': ts, 'text': str(data.get('text') or '')}
    if part_type == 'reasoning':
        return {'id': bid, 'kind': 'thinking', 'rev': rev, 'role': 'assistant', 'ts': ts,
                'text': str(data.get('text') or '')}
    if part_type in ('tool', 'tool-invocation'):
        name = str(data.get('tool') or data.get('name') or '')
        state = data.get('state') if isinstance(data.get('state'), dict) else {}
        if name in ('question', 'ask', 'ask_question'):
            return {'id': bid, 'kind': 'prompt', 'rev': rev, 'role': 'assistant', 'ts': ts,
                    'promptId': call_id or bid, 'tool': name, 'input': state.get('input', data.get('input')),
                    'text': str(state.get('title') or data.get('text') or name)}
        st_name = state.get('status') or data.get('status') or 'pending'
        is_err = st_name == 'error' or bool(state.get('error'))
        norm_st = 'error' if is_err else ('ok' if st_name in ('completed', 'done', 'ok') else 'pending')
        out = state.get('output') if 'output' in state else data.get('output')
        if out is not None and not isinstance(out, str):
            out = json.dumps(out, ensure_ascii=False)
        return {'id': bid, 'kind': 'tool', 'rev': rev, 'role': 'assistant', 'ts': ts,
                'callId': call_id or bid, 'tool': name, 'input': state.get('input', data.get('input')),
                'output': out, 'isError': is_err, 'status': norm_st,
                'text': out if isinstance(out, str) else name}
    return {'id': bid, 'kind': 'meta', 'rev': rev, 'role': role, 'ts': ts,
            'metaType': str(part_type or 'part'), 'text': str(data.get('reason') or data.get('text') or '')}


def _read_opencode(db_path, allowed_roots, session_id, cursor_tok, tail):
    fd, st = open_validated_regular(db_path, allowed_roots)
    os.close(fd)
    cur = _decode_cursor(cursor_tok)
    reset = cursor_tok is not None and cur is None
    since_ts = None
    if cur is not None:
        if (
            cur.get('s') == 'opencode' and cur.get('id') == session_id
            and type(cur.get('ts')) is int and cur['ts'] >= 0
            and type(cur.get('dev')) is int and cur['dev'] == st.st_dev
            and type(cur.get('ino')) is int and cur['ino'] == st.st_ino
        ):
            since_ts = cur['ts']
        else:
            reset = True
    uri = Path(os.path.realpath(db_path)).as_uri() + '?mode=ro'
    with closing(sqlite3.connect(uri, uri=True, timeout=1.0)) as db:
        row = db.execute(
            'SELECT max(p.time_updated), max(m.time_updated) '
            'FROM session_part p JOIN session_message m ON p.message_id = m.id AND p.session_id = m.session_id '
            'WHERE p.session_id = ?',
            (session_id,),
        ).fetchone()
        max_updated = max(int(row[0] or 0), int(row[1] or 0)) if row else 0
        if since_ts is not None and max_updated < since_ts:
            reset, since_ts = True, None
        sql = (
            'SELECT m.id, m.type, m.seq, m.time_updated, p.ordinal, p.type, p.call_id, p.time_updated, p.data '
            'FROM session_part p JOIN session_message m ON p.message_id = m.id AND p.session_id = m.session_id '
            'WHERE p.session_id = ? '
        )
        if since_ts is not None:
            rows = db.execute(
                sql + 'AND MAX(COALESCE(p.time_updated, 0), COALESCE(m.time_updated, 0)) >= ? '
                'ORDER BY m.seq ASC, p.ordinal ASC, p.time_updated ASC',
                (session_id, max(0, since_ts - TERM_CHAT_OPENCODE_OVERLAP_MS)),
            ).fetchall()
        else:
            rows = db.execute(sql + 'ORDER BY m.seq ASC, p.ordinal ASC, p.time_updated ASC', (session_id,)).fetchall()
    dedup, order = {}, []
    row_max_ts = None
    for m_id, m_type, _m_seq, m_upd, p_ord, p_type, call_id, p_upd, p_data in rows:
        ev_ts = max(int(p_upd or 0), int(m_upd or 0))
        row_max_ts = ev_ts if row_max_ts is None else max(row_max_ts, ev_ts)
        ev = _normalize_opencode_row(m_id, m_type, m_upd, p_ord, p_type, call_id, p_upd, p_data)
        bid = ev['id']
        if bid not in dedup:
            dedup[bid] = ev
            order.append(bid)
        elif ev['rev'] >= dedup[bid]['rev']:
            dedup[bid] = ev
    events = [dedup[bid] for bid in order]
    if tail and since_ts is None and len(events) > TERM_CHAT_TAIL_EVENTS:
        events = events[-TERM_CHAT_TAIL_EVENTS:]
    new_ts = row_max_ts if row_max_ts is not None else (max_updated if since_ts is None else since_ts)
    new_cursor = _encode_cursor({'v': 1, 's': 'opencode', 'id': session_id, 'ts': int(new_ts),
                                 'dev': st.st_dev, 'ino': st.st_ino})
    return events, new_cursor, reset


def _normalize_antigravity(records, oversized):
    events, by_id = [], {}
    for start, raw in records:
        try:
            rec = json.loads(raw.decode('utf-8'))
        except (UnicodeDecodeError, ValueError):
            continue
        if not isinstance(rec, dict):
            continue
        ts = _iso_ts(rec.get('timestamp') or rec.get('ts'))
        sid_base = rec.get('step_index') if rec.get('step_index') is not None else (rec.get('id') or f'line-{start}')
        ev_name = rec.get('event')
        data = rec[ev_name] if ev_name in ('step_update', 'result', 'init') and isinstance(rec.get(ev_name), dict) else rec
        stype = data.get('step_type') or rec.get('type') or rec.get('role')
        stype_low = stype.lower() if isinstance(stype, str) else stype
        if stype_low in ('user', 'user_input'):
            text = _text_from_blocks(data.get('content') or data.get('message') or data.get('text') or data.get('lastUserInput'))
            events.append({'id': f'agy:{sid_base}:0', 'kind': 'user', 'rev': 1, 'role': 'user', 'ts': ts, 'text': text})
        elif stype_low in ('assistant', 'agent_response', 'planner_response') or ev_name == 'result':
            if data.get('thinking'):
                events.append({'id': f'agy:{sid_base}:thinking', 'kind': 'thinking', 'rev': 1, 'role': 'assistant',
                               'ts': ts, 'text': _text_from_blocks(data.get('thinking'))})
            content = data['content'] if 'content' in data else (data.get('response') or data.get('text') or '')
            if isinstance(content, list):
                for idx, block in enumerate(content):
                    if not isinstance(block, dict):
                        continue
                    btype = block.get('type')
                    if btype == 'thinking':
                        events.append({'id': f'agy:{sid_base}:{idx}', 'kind': 'thinking', 'rev': 1, 'role': 'assistant',
                                       'ts': ts, 'text': str(block.get('thinking') or block.get('text') or '')})
                    elif btype in ('tool_use', 'tool_call'):
                        cid, name, tin = block.get('id') or f'{sid_base}:{idx}', str(block.get('name') or ''), block.get('input') or block.get('args')
                        if name == 'ask_question':
                            events.append({'id': f'prompt:{cid}', 'kind': 'prompt', 'rev': 1, 'role': 'assistant',
                                           'ts': ts, 'promptId': cid, 'tool': name, 'text': _text_from_blocks(tin)})
                        else:
                            _merge_tool_event(events, by_id, cid, ts=ts, tool=name, tool_input=tin, rev=1)
                    elif btype == 'tool_result':
                        cid = block.get('tool_use_id') or block.get('id') or f'{sid_base}:{idx}'
                        _merge_tool_event(events, by_id, cid, ts=ts, output=_text_from_blocks(block.get('content')),
                                          is_error=bool(block.get('is_error')), rev=2)
                    else:
                        events.append({'id': f'agy:{sid_base}:{idx}', 'kind': 'assistant', 'rev': 1,
                                       'role': 'assistant', 'ts': ts, 'text': str(block.get('text') or '')})
            elif content or (not data.get('thinking') and not data.get('tool_calls')):
                events.append({'id': f'agy:{sid_base}:0', 'kind': 'assistant', 'rev': 1, 'role': 'assistant',
                               'ts': ts, 'text': _text_from_blocks(content)})
            tcs = data.get('tool_calls')
            if isinstance(tcs, list):
                for idx, tc in enumerate(tcs):
                    if not isinstance(tc, dict):
                        continue
                    cid, name = tc.get('id') or f'agy-call-{sid_base}-{idx}', str(tc.get('name') or '')
                    args = tc['args'] if 'args' in tc else (tc['arguments'] if 'arguments' in tc else tc.get('input'))
                    if name == 'ask_question':
                        events.append({'id': f'prompt:{cid}', 'kind': 'prompt', 'rev': 1, 'role': 'assistant',
                                       'ts': ts, 'promptId': cid, 'tool': name, 'input': args, 'text': _text_from_blocks(args)})
                    else:
                        _merge_tool_event(events, by_id, cid, ts=ts, tool=name, tool_input=args, rev=1)
        elif stype_low == 'thinking':
            events.append({'id': f'agy:{sid_base}:0', 'kind': 'thinking', 'rev': 1, 'role': 'assistant', 'ts': ts,
                           'text': _text_from_blocks(data.get('thinking') or data.get('text') or data.get('content'))})
        elif stype_low == 'tool_call' or isinstance(data.get('toolCall'), dict):
            tc = data['toolCall'] if isinstance(data.get('toolCall'), dict) else data
            cid, name = tc.get('id') or f'agy-call-{sid_base}', str(tc.get('name') or '')
            args = tc['args'] if 'args' in tc else tc.get('input')
            if name == 'ask_question':
                events.append({'id': f'prompt:{cid}', 'kind': 'prompt', 'rev': 1, 'role': 'assistant',
                               'ts': ts, 'promptId': cid, 'tool': name, 'input': args, 'text': _text_from_blocks(args)})
            else:
                _merge_tool_event(events, by_id, cid, ts=ts, tool=name, tool_input=args, rev=1)
        elif stype_low == 'tool_result' or 'toolResponse' in data or 'toolError' in data:
            cid = data.get('tool_use_id') or data.get('call_id') or data.get('id') or f'agy-call-{sid_base}'
            err = data.get('toolError') or data.get('error')
            out = err if err is not None else data.get('toolResponse', data.get('output', data.get('content')))
            if out is not None and not isinstance(out, str):
                out = json.dumps(out, ensure_ascii=False)
            _merge_tool_event(events, by_id, cid, ts=ts, output=out, is_error=bool(err), rev=2)
        elif stype_low in ('system', 'system_message') or ev_name == 'init':
            events.append({'id': f'agy:{sid_base}:0', 'kind': 'meta', 'rev': 1, 'role': 'system', 'ts': ts,
                           'metaType': str(stype or ev_name),
                           'text': _text_from_blocks(data.get('message') or data.get('text') or data.get('content') or '')})
    events.extend(_oversized_events(oversized))
    return events


def _read_foreman_file_rows(path, allowed_roots):
    try:
        fd, _ = open_validated_regular(path, allowed_roots)
    except FileNotFoundError:
        return []
    rows = []
    with os.fdopen(fd, 'rb') as f:
        for raw in f:
            try:
                row = json.loads(raw.decode('utf-8'))
            except (UnicodeDecodeError, ValueError):
                continue
            if isinstance(row, dict) and type(row.get('seq')) is int and row['seq'] >= 1:
                rows.append(row)
    return rows


def _read_foreman(foreman_dir, allowed_roots, cursor_tok, tail):
    merged = {}
    for name in ('turns-display.jsonl', 'turns.jsonl'):
        for row in _read_foreman_file_rows(os.path.join(foreman_dir, name), allowed_roots):
            seq, data = row['seq'], row.get('data')
            is_out = isinstance(data, dict) and 'outstanding' in data
            prev = merged.get(seq)
            if prev is None or (isinstance(prev.get('data'), dict) and 'outstanding' in prev['data'] and not is_out):
                merged[seq] = row
    fdir_id = hashlib.sha256(os.path.realpath(foreman_dir).encode('utf-8')).hexdigest()[:16]
    cur = _decode_cursor(cursor_tok)
    reset = cursor_tok is not None and cur is None
    since_seq, max_seq = 0, max(merged) if merged else 0
    if cur is not None:
        if cur.get('s') == 'foreman' and cur.get('id') == fdir_id and type(cur.get('seq')) is int and 0 <= cur['seq'] <= max_seq:
            since_seq = cur['seq']
        else:
            reset = True
    events, by_id = [], {}
    for seq in sorted(merged):
        if seq <= since_seq:
            continue
        row = merged[seq]
        k, data = row.get('kind'), row.get('data') if isinstance(row.get('data'), dict) else {}
        ts, turn, mark = _iso_ts(row.get('utc')), row.get('turn'), row.get('mark')
        base = {'seq': seq, 'turn': turn, 'mark': mark, 'ts': ts}
        if k == 'owner':
            events.append({'id': f'fm:{seq}', 'kind': 'user', 'rev': 1, 'role': 'user', 'text': str(data.get('text') or ''), **base})
        elif k == 'reply':
            events.append({'id': f'fm:{seq}', 'kind': 'assistant', 'rev': 1, 'role': 'assistant', 'text': str(data.get('text') or ''), **base})
        elif k == 'wake':
            ev = {'id': f'fm:{seq}', 'kind': 'meta', 'rev': 1, 'role': 'system', 'metaType': 'wake',
                  'text': str(data.get('text') or data.get('outstanding') or ''), **base}
            if 'files' in data:
                ev['files'] = data['files']
            events.append(ev)
        elif k == 'read':
            out = data.get('outstanding') if 'outstanding' in data else data
            text = out if isinstance(out, str) else (out.get('text') or f"{out.get('root', '')}:{out.get('path', '')}")
            events.append({'id': f'fm:{seq}', 'kind': 'tool', 'rev': 1, 'role': 'assistant', 'callId': str(seq),
                           'tool': 'read', 'input': out, 'output': str(text), 'isError': False, 'status': 'ok',
                           'text': str(text), **base})
        elif k == 'request':
            tool = 'act' if 'act' in data else ('edit' if 'edit' in data else 'request')
            ev = _merge_tool_event(events, by_id, str(seq), ev_id=f'fm:call:{seq}', ts=ts, tool=tool, tool_input=data, rev=1)
            ev.update({'seq': seq, 'turn': turn, 'mark': mark})
        elif k == 'result':
            cid = str(data['call']) if data.get('call') is not None else str(seq)
            ev = _merge_tool_event(events, by_id, cid, ev_id=f'fm:call:{cid}', ts=ts,
                                   output=json.dumps(data, ensure_ascii=False),
                                   is_error=bool(data.get('error')) or data.get('status') == 'absent', rev=2)
            ev.update({'seq': seq, 'turn': turn, 'mark': mark})
        elif k == 'ask':
            ask_obj = data.get('ask') if isinstance(data.get('ask'), dict) else {}
            events.append({'id': f'fm:ask:{seq}', 'kind': 'prompt', 'rev': 1, 'role': 'assistant',
                           'promptId': str(data.get('decisionId') or seq), 'tool': 'ask', 'ask': ask_obj,
                           'text': str(ask_obj.get('question') or ''), **base})
        elif k == 'pick':
            ev = {'id': f'fm:{seq}', 'kind': 'meta', 'rev': 1, 'role': 'system', 'metaType': 'pick',
                  'text': str(data.get('answer') or data.get('text') or ''), **base}
            if 'decisionId' in data:
                ev['decisionId'] = data['decisionId']
            events.append(ev)
        elif k == 'accepted':
            events.append({'id': f'fm:{seq}', 'kind': 'meta', 'rev': 1, 'role': 'system', 'metaType': 'accepted',
                           'text': 'interrupted' if data.get('interrupted') else 'accepted', **base})
        elif k in ('correction', 'push'):
            text = data.get('check') if k == 'correction' else f"{data.get('project', '')} {data.get('card') or ''}".strip()
            events.append({'id': f'fm:{seq}', 'kind': 'meta', 'rev': 1, 'role': 'system', 'metaType': k,
                           'text': str(text or ''), **base})
    if tail and since_seq == 0 and len(events) > TERM_CHAT_TAIL_EVENTS:
        events = events[-TERM_CHAT_TAIL_EVENTS:]
    return events, _encode_cursor({'v': 1, 's': 'foreman', 'id': fdir_id, 'seq': max_seq}), reset


def _truncate_single_event(ev, budget):
    out = dict(ev)
    for field in ('output', 'text'):
        if isinstance(out.get(field), str):
            raw = out[field]
            lo, hi = 0, len(raw)
            while lo < hi:
                mid = (lo + hi + 1) // 2
                cand = dict(out, **{field: raw[:mid]})
                if len(json.dumps(cand, separators=(',', ':')).encode('utf-8')) <= budget:
                    lo = mid
                else:
                    hi = mid - 1
            out[field] = raw[:lo]
            if len(json.dumps(out, separators=(',', ':')).encode('utf-8')) <= budget:
                return out
    return {'id': out.get('id', 'truncated'), 'kind': out.get('kind', 'meta'),
            'rev': out.get('rev', 1), 'role': out.get('role', 'system'), 'ts': out.get('ts'), 'text': ''}


def _cap_chat_response(envelope, events, max_bytes=TERM_CHAT_MAX_BYTES):
    """Drop oldest events (or trim a single oversized event) so serialized JSON stays within max_bytes."""
    dumps = json.dumps
    base = dict(envelope, truncated=False, events=[])
    full = dict(base, events=events)
    if len(dumps(full, separators=(',', ':')).encode('utf-8')) <= max_bytes:
        return full
    base['truncated'] = True
    budget = max(0, max_bytes - len(dumps(base, separators=(',', ':')).encode('utf-8')))
    kept_rev, total = [], 0
    for idx in range(len(events) - 1, -1, -1):
        ev = events[idx]
        cost = len(dumps(ev, separators=(',', ':')).encode('utf-8')) + (1 if kept_rev else 0)
        if total + cost > budget:
            if not kept_rev:
                kept_rev.append(_truncate_single_event(ev, budget))
            break
        kept_rev.append(ev)
        total += cost
    kept_rev.reverse()
    base['events'] = kept_rev
    return base


def _default_agy_roots(home, now):
    state = Path(os.getenv('XDG_STATE_HOME') or os.path.join(home, '.local/state'))
    folders = [Path(home) / '.gemini/antigravity-cli', Path(os.getenv('ANTIGRAVITY_APP_DATA_DIR', ''))]
    try:
        entries = json.loads((state / 'conveyor/agy-data-dirs.json').read_text(encoding='utf-8'))
        if isinstance(entries, dict):
            folders.extend(Path(p) for p, seen in entries.items() if type(seen) is int and now - 30 * 86400 <= seen <= now)
    except (OSError, ValueError):
        pass
    return [str(f) for f in dict.fromkeys(folders) if f.is_absolute() and f.is_dir()]


def _find_codex_rollout(root, session_id, rollout_iter=None):
    if not session_id:
        return None
    if rollout_iter is None:
        paths = []
        for p in Path(root).glob('sessions/*/*/*/rollout-*.jsonl'):
            try:
                paths.append((p.stat().st_mtime, p))
            except OSError:
                continue
    else:
        paths = rollout_iter(Path(root))
    sessions_root = str(Path(root) / 'sessions')
    for _, p in heapq.nlargest(200, paths):
        try:
            fd, _ = open_validated_regular(str(p), [sessions_root])
        except (OSError, ValueError):
            continue
        try:
            with os.fdopen(fd, 'rb') as f:
                meta = json.loads(f.readline().decode('utf-8'))
            if isinstance(meta, dict) and meta.get('type') == 'session_meta':
                payload = meta.get('payload')
                if isinstance(payload, dict) and payload.get('id') == session_id:
                    return str(p)
        except (OSError, ValueError, UnicodeDecodeError):
            continue
    return None


def _safe_session_id(session_id):
    if not isinstance(session_id, str) or not session_id or session_id in ('.', '..'):
        return False
    if '/' in session_id or '\\' in session_id:
        return False
    return not any(ord(c) < 0x20 or ord(c) == 0x7F for c in session_id)


def _first_in_roots(cands, roots):
    for cand in cands:
        try:
            fd, _ = open_validated_regular(cand, roots)
        except FileNotFoundError:
            continue
        os.close(fd)
        return cand
    return None


def _find_agy_transcript(roots, session_id):
    if not _safe_session_id(session_id):
        return None
    cands = [
        cand
        for root in roots
        for cand in (
            os.path.join(root, 'brain', session_id, '.system_generated', 'logs', 'transcript.jsonl'),
            os.path.join(root, 'conversations', f'{session_id}.jsonl'),
            os.path.join(root, f'{session_id}.jsonl'),
        )
    ]
    return _first_in_roots(cands, roots)


def _parse_pane_meta(stdout):
    lines = (stdout or '').splitlines()
    if not lines:
        return None
    parts = lines[0].split('\t', 10)
    parts += [''] * (11 - len(parts))
    return {
        'paneId': parts[0] if re.fullmatch(r'%[0-9]+', parts[0]) else None,
        'kind': parts[1], 'repo': parts[2], 'cli': parts[3],
        'agentSessionId': parts[4] or parts[8] or None,
        'transcriptPath': parts[5] or None, 'foremanDir': parts[6] or None,
        'foremanCli': parts[7] or None, 'foremanSession': parts[8] or None,
        'cwd': parts[9] or None, 'dead': parts[10] == '1',
    }


def _resolve_chat_source(meta):
    fdir, fcli, kind, cli = meta.get('foremanDir'), meta.get('foremanCli'), meta.get('kind'), meta.get('cli')
    if (fdir and fcli in TERM_CHAT_CLIS and fcli != 'claude') or (kind == 'foreman' and cli in TERM_CHAT_CLIS and cli != 'claude'):
        return 'foreman'
    eff_cli = fcli if fcli in TERM_CHAT_CLIS else cli
    if eff_cli in TERM_CHAT_CLIS and (kind in ('foreman', 'lane-fast', 'lane-research') or fdir):
        return eff_cli
    return None


def read_chat_from_meta(session_id, meta, *, cursor=None, tail=False,
                        claude_roots=None, codex_root=None, opencode_root=None,
                        agy_roots=None, foreman_roots=None, claude_candidates_fn=None,
                        codex_find_fn=None, max_bytes=TERM_CHAT_MAX_BYTES):
    """Read and normalize one session's transcript from validated pane metadata."""
    source = _resolve_chat_source(meta)
    if source is None:
        raise ValueError('chat transcript is not supported for this session')
    home, agent_sid = os.path.expanduser('~'), meta.get('agentSessionId')
    envelope = {'source': source, 'sessionId': session_id, 'paneId': meta.get('paneId'),
                'agentSessionId': agent_sid, 'cursor': '', 'reset': False}
    if source == 'claude':
        roots = list(claude_roots) if claude_roots is not None else [
            os.path.join(os.environ.get('CLAUDE_CONFIG_DIR') or os.path.join(home, '.claude'), 'projects')]
        tpath = meta.get('transcriptPath')
        if not tpath:
            if not agent_sid:
                raise FileNotFoundError('missing Claude session id')
            if not _safe_session_id(agent_sid):
                raise ValueError('invalid transcript path')
            if claude_candidates_fn is not None:
                cands = claude_candidates_fn(agent_sid, meta.get('cwd'))
            else:
                enc = re.sub(r'[^A-Za-z0-9]', '-', meta.get('cwd') or '')
                cands = [os.path.join(roots[0], enc, f'{agent_sid}.jsonl')] if len(enc) <= 200 else sorted(
                    glob.glob(f'{glob.escape(roots[0])}/{enc[:200]}-*/{glob.escape(agent_sid + ".jsonl")}'))
            tpath = _first_in_roots(cands, roots)
        if not tpath:
            raise FileNotFoundError('Claude transcript not found')
        records, oversized, new_cur, reset = _read_jsonl_incremental(tpath, roots, 'claude', agent_sid or tpath, cursor, tail)
        events = _normalize_claude(records, oversized)
        if tail and cursor is None and len(events) > TERM_CHAT_TAIL_EVENTS:
            events = events[-TERM_CHAT_TAIL_EVENTS:]
        return _cap_chat_response(dict(envelope, cursor=new_cur, reset=reset), events, max_bytes=max_bytes)
    if source == 'codex':
        croot = Path(codex_root) if codex_root is not None else Path(os.environ.get('CODEX_HOME') or os.path.join(home, '.codex'))
        tpath = meta.get('transcriptPath') or (codex_find_fn(croot, agent_sid) if codex_find_fn else _find_codex_rollout(croot, agent_sid))
        if not tpath:
            raise FileNotFoundError('Codex rollout transcript not found')
        records, oversized, new_cur, reset = _read_jsonl_incremental(
            tpath, [str(croot / 'sessions')], 'codex', agent_sid or tpath, cursor, tail,
            header_check=(lambda fd: _check_codex_session_meta(fd, agent_sid)) if agent_sid else None,
        )
        events = _normalize_codex(records, oversized, expected_sid=agent_sid)
        if tail and cursor is None and len(events) > TERM_CHAT_TAIL_EVENTS:
            events = events[-TERM_CHAT_TAIL_EVENTS:]
        return _cap_chat_response(dict(envelope, cursor=new_cur, reset=reset), events, max_bytes=max_bytes)
    if source == 'opencode':
        if not agent_sid:
            raise FileNotFoundError('missing OpenCode session id')
        oroot = Path(opencode_root) if opencode_root is not None else Path(os.environ.get('XDG_DATA_HOME') or os.path.join(home, '.local/share')) / 'opencode'
        events, new_cur, reset = _read_opencode(str(oroot / 'opencode.db'), [str(oroot)], agent_sid, cursor, tail)
        return _cap_chat_response(dict(envelope, cursor=new_cur, reset=reset), events, max_bytes=max_bytes)
    if source == 'antigravity':
        roots = list(agy_roots) if agy_roots is not None else _default_agy_roots(home, time.time())
        tpath = meta.get('transcriptPath')
        if not tpath:
            if agent_sid and not _safe_session_id(agent_sid):
                raise ValueError('invalid transcript path')
            tpath = _find_agy_transcript(roots, agent_sid)
        if not tpath:
            raise FileNotFoundError('Antigravity transcript not found')
        records, oversized, new_cur, reset = _read_jsonl_incremental(tpath, roots, 'antigravity', agent_sid or tpath, cursor, tail)
        events = _normalize_antigravity(records, oversized)
        if tail and cursor is None and len(events) > TERM_CHAT_TAIL_EVENTS:
            events = events[-TERM_CHAT_TAIL_EVENTS:]
        return _cap_chat_response(dict(envelope, cursor=new_cur, reset=reset), events, max_bytes=max_bytes)
    fdir = meta.get('foremanDir')
    if not fdir:
        raise FileNotFoundError('Foreman directory not bound')
    if not foreman_roots:
        raise ValueError('transcript path is outside allowed roots')
    events, new_cur, reset = _read_foreman(fdir, list(foreman_roots), cursor, tail)
    return _cap_chat_response(dict(envelope, cursor=new_cur, reset=reset), events, max_bytes=max_bytes)


def _remote_main():
    meta = _parse_pane_meta(sys.argv[1] if len(sys.argv) > 1 else '')
    opts = json.loads(sys.argv[2]) if len(sys.argv) > 2 else {}
    if meta is None:
        print(json.dumps({'error': 'not-found', 'message': 'terminal session not found'}))
        return 0
    foreman_roots = opts.get('foremanRoots')
    if not isinstance(foreman_roots, list) or not all(isinstance(r, str) for r in foreman_roots):
        foreman_roots = []
    try:
        res = read_chat_from_meta(opts.get('sessionId', ''), meta, cursor=opts.get('cursor'),
                                  tail=bool(opts.get('tail')), foreman_roots=foreman_roots)
    except FileNotFoundError as exc:
        print(json.dumps({'error': 'not-found', 'message': str(exc)}))
        return 0
    except (ValueError, sqlite3.Error, OSError) as exc:
        print(json.dumps({'error': 'invalid', 'message': str(exc)}))
        return 0
    sys.stdout.write(json.dumps(res, separators=(',', ':')))
    return 0


if __name__ == '__main__':
    raise SystemExit(_remote_main())

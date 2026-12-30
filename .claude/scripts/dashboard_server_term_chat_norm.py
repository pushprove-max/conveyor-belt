# SPDX-License-Identifier: Apache-2.0
# Pure-stdlib transcript path validator, incremental JSONL/SQLite/Foreman reader,
# and 5-source canonical event normalizer. Also executed over SSH stdin for host-* sessions.
import base64
import glob
import hashlib
import json
import os
import re
import sqlite3
import sys
import time
from contextlib import closing
from datetime import UTC, datetime
from pathlib import Path

if 'dashboard_server_term_chat_msg' not in sys.modules and '__file__' in globals():
    _norm_dir = os.path.dirname(os.path.abspath(__file__))
    if _norm_dir not in sys.path:
        sys.path.insert(0, _norm_dir)
from dashboard_server_term_chat_media import (
    TERM_CHAT_MEDIA_MAX_BYTES,
    extract_codex_output_images,
    extract_content_image,
    extract_opencode_part_images,
    extract_tool_result_images,
    read_jsonl_image_by_ref,
    read_opencode_image_by_ref,
    src_tag,
    strip_oversized_image_data,
)
from dashboard_server_term_chat_media import image_path_obj as _image_path_obj
from dashboard_server_term_chat_msg import (
    TERM_CHAT_MAX_BYTES,
    _append_user_text,
    _attach_record_images,
    _before_cutoff,
    _cap_chat_response,
    _default_agy_roots,
    _find_agy_transcript,
    _find_codex_rollout,
    _first_in_roots,
    _flush_oversized_events,
    _jsonl_chat_page,
    _mark_new_origins,
    _merge_tool_event,
    _meta_ev,
    _origin_kind,
    _oversized_events,
    _prompt_ev,
    _read_jsonl_forward,
    _read_jsonl_lines_before,
    _safe_session_id,
    _scan_jsonl_complete_eof,
    _text_from_blocks,
    _tool_output_text,
    _touch_origin,
    _valid_file_cursor,
    open_validated_regular,
)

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
        if _valid_file_cursor(fd, st, cur, source, file_id, _read_head_hash, is_before=False):
            offset = cur['off']
        elif cursor_tok is not None:
            reset = True
        if tail and offset == 0:
            eof_off = _scan_jsonl_complete_eof(fd, st.st_size)
            if eof_off > 0 and header_check is not None:
                header_check(fd)
            records, oversized, _, _ = _read_jsonl_lines_before(
                fd, eof_off, TERM_CHAT_TAIL_EVENTS, max_line_bytes, strip_oversized_image_data,
            )
            line_start = eof_off
        else:
            records, oversized, _, line_start = _read_jsonl_forward(fd, st, offset, max_line_bytes, strip_oversized_image_data)
        new_hl = min(st.st_size, TERM_CHAT_HEAD_BYTES)
        new_cursor = _encode_cursor({
            'v': 1, 's': source, 'id': file_id, 'dev': st.st_dev, 'ino': st.st_ino,
            'off': line_start, 'hl': new_hl, 'head': _read_head_hash(fd, new_hl),
        })
        return records, oversized, new_cursor, reset
    finally:
        os.close(fd)


def _normalize_claude(records, oversized, *, file_id='', max_media_bytes=None, origins=None):
    events, by_id, tag = [], {}, src_tag('claude', file_id)
    over_pairs = sorted(zip((s for s, _ in oversized), _oversized_events(oversized)), key=lambda x: x[0])
    over_idx = 0
    for start, raw in records:
        over_idx = _flush_oversized_events(events, over_pairs, over_idx, origins, start)
        try:
            rec = json.loads(raw.decode('utf-8'))
        except (UnicodeDecodeError, ValueError):
            continue
        if not isinstance(rec, dict):
            continue
        rtype, ts = rec.get('type'), _iso_ts(rec.get('timestamp'))
        uid = rec.get('uuid') or rec.get('id') or f'line-{start}'
        okind, is_meta = _origin_kind(rec), bool(rec.get('isMeta'))
        is_queued, queued_human, inlined_imgs = False, False, []
        if rtype == 'queue-operation':
            continue
        if rtype == 'attachment':
            att = rec.get('attachment')
            if not isinstance(att, dict) or att.get('type') != 'queued_command':
                continue
            rtype, content, is_queued = 'user', att.get('prompt'), True
            okind = _origin_kind(rec, att)
            is_meta = bool(att.get('isMeta') or rec.get('isMeta') or okind != 'human')
            queued_human = not is_meta
            if queued_human and isinstance(att.get('inlinedImagePaths'), list):
                inlined_imgs = [im for p in att['inlinedImagePaths'] if (im := _image_path_obj(p))]
        elif rtype in ('user', 'assistant'):
            msg = rec.get('message')
            content = msg.get('content') if isinstance(msg, dict) else rec.get('content')
        if rtype in ('user', 'assistant'):
            if isinstance(content, str):
                if rtype == 'user':
                    target_ev = _touch_origin(origins, _append_user_text(events, f'{uid}:0', ts, content, origin_kind=okind,
                                              is_meta=is_meta, source='claude', new_user=queued_human), start)
                    if inlined_imgs:
                        _touch_origin(origins, _attach_record_images(events, f'{uid}:img', ts, 'user', inlined_imgs,
                                      target=target_ev, new_user=queued_human), start)
                else:
                    events.append({'id': f'{uid}:0', 'kind': rtype, 'rev': 1, 'role': rtype, 'ts': ts, 'text': content})
            elif isinstance(content, list):
                rec_imgs, target_ev, queued_texts, first_text_idx = [], None, [], None
                for idx, block in enumerate(content):
                    if not isinstance(block, dict):
                        continue
                    btype = block.get('type')
                    if btype == 'text':
                        if queued_human:
                            raw_t = block.get('text', '')
                            if isinstance(raw_t, str) and raw_t.strip():
                                if first_text_idx is None:
                                    first_text_idx = idx
                                queued_texts.append(raw_t)
                        elif rtype == 'user':
                            target_ev = _touch_origin(origins, _append_user_text(events, f'{uid}:{idx}', ts, block.get('text', ''),
                                                      origin_kind=okind, is_meta=is_meta, source='claude'), start) or target_ev
                        else:
                            target_ev = {'id': f'{uid}:{idx}', 'kind': rtype, 'rev': 1, 'role': rtype, 'ts': ts, 'text': block.get('text', '')}
                            events.append(target_ev)
                    elif btype in ('image', 'input_image', 'image_url'):
                        desc = extract_content_image(start, tag, idx, block, max_bytes=max_media_bytes)
                        if desc:
                            rec_imgs.append(desc)
                    elif rtype == 'user' and not is_queued and btype == 'tool_result':
                        call_id = block.get('tool_use_id') or f'{uid}:{idx}'
                        t_imgs = extract_tool_result_images(start, tag, idx, block.get('content'), max_bytes=max_media_bytes)
                        _touch_origin(origins, _merge_tool_event(events, by_id, call_id, ts=ts,
                                          output=_tool_output_text(block.get('content')),
                                          is_error=bool(block.get('is_error')), rev=2, images=t_imgs), start)
                    elif rtype == 'assistant' and btype == 'thinking':
                        events.append({'id': f'{uid}:{idx}', 'kind': 'thinking', 'rev': 1, 'role': 'assistant',
                                       'ts': ts, 'text': block.get('thinking', '')})
                    elif rtype == 'assistant' and btype == 'tool_use':
                        call_id, name, tin = block.get('id') or f'{uid}:{idx}', block.get('name') or '', block.get('input')
                        if name == 'AskUserQuestion':
                            qs = tin.get('questions', []) if isinstance(tin, dict) else []
                            qtext = qs[0].get('question', '') if qs and isinstance(qs[0], dict) else _text_from_blocks(tin)
                            events.append(_prompt_ev(call_id, ts, name, qtext, questions=qs))
                        else:
                            _touch_origin(origins, _merge_tool_event(events, by_id, call_id, ts=ts, tool=name, tool_input=tin, rev=1), start)
                if queued_human and queued_texts:
                    target_ev = _touch_origin(origins, _append_user_text(events, f'{uid}:{first_text_idx}', ts, '\n'.join(queued_texts),
                                              origin_kind=okind, is_meta=is_meta, source='claude', new_user=True), start) or target_ev
                if inlined_imgs:
                    rec_imgs.extend(inlined_imgs)
                _touch_origin(origins, _attach_record_images(events, f'{uid}:img', ts, rtype, rec_imgs,
                              target=target_ev, new_user=queued_human), start)
            elif inlined_imgs:
                _touch_origin(origins, _attach_record_images(events, f'{uid}:img', ts, 'user', inlined_imgs, new_user=True), start)
        elif rtype in ('system', 'summary'):
            text = rec.get('summary') or rec.get('message') or rec.get('content') or ''
            if isinstance(text, dict):
                text = _text_from_blocks(text.get('content'))
            text = str(text).strip()
            if text:
                events.append(_meta_ev(f'{uid}:0', ts, rtype, text))
        _mark_new_origins(events, origins, start)
    _flush_oversized_events(events, over_pairs, over_idx, origins)
    return events


def _normalize_codex(records, oversized, expected_sid=None, *, file_id='', max_media_bytes=None, origins=None):
    events, by_id, seen_ev, seen_ri, tag = [], {}, {}, {}, src_tag('codex', file_id)
    over_pairs = sorted(zip((s for s, _ in oversized), _oversized_events(oversized)), key=lambda x: x[0])
    over_idx = 0
    for start, raw in records:
        over_idx = _flush_oversized_events(events, over_pairs, over_idx, origins, start)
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
            if meta_id:
                events.append(_meta_ev(f'meta:session:{meta_id}', ts, 'session_meta', str(meta_id)))
        elif rtype == 'event_msg':
            ptype = payload.get('type')
            if ptype == 'task_started':
                seen_ev.clear()
                seen_ri.clear()
                continue
            mapping = {'user_message': ('user', 'user', 'message'),
                       'agent_message': ('assistant', 'assistant', 'message'),
                       'agent_reasoning': ('thinking', 'assistant', 'text')}
            if ptype in mapping:
                kind, role, field = mapping[ptype]
                text = payload.get(field) or ''
                ev_imgs = [d for i, im in enumerate(payload.get('images') or []) if isinstance(payload.get('images'), list)
                           and (d := extract_content_image(start, tag, i, im, prefix='i', max_bytes=max_media_bytes))]
                key = (kind, text.strip())
                target_ev = None
                if text and seen_ri.get(key, 0) > 0:
                    seen_ri[key] -= 1
                elif text:
                    seen_ev[key] = seen_ev.get(key, 0) + 1
                    if kind == 'user':
                        target_ev = _touch_origin(origins, _append_user_text(events, f'codex:u:{start}', ts, text,
                                                      origin_kind=_origin_kind(rec, payload),
                                                      is_meta=bool(payload.get('isMeta') or rec.get('isMeta')), source='codex'), start)
                    else:
                        target_ev = {'id': f'codex:{kind[0]}:{start}', 'kind': kind, 'rev': 1, 'role': role, 'ts': ts, 'text': text}
                        events.append(target_ev)
                if ev_imgs:
                    _touch_origin(origins, _attach_record_images(events, f'codex:ui:{start}', ts, role, ev_imgs, target=target_ev), start)
        elif rtype == 'response_item':
            ptype = payload.get('type')
            if ptype == 'message':
                role = payload.get('role')
                raw_content = payload.get('content')
                text = _text_from_blocks(raw_content)
                c_imgs = [d for i, blk in enumerate(raw_content)
                          if (d := extract_content_image(start, tag, i, blk, max_bytes=max_media_bytes))] if isinstance(raw_content, list) else []
                kind = 'user' if role == 'user' else ('assistant' if role == 'assistant' else 'meta')
                key = (kind, text.strip())
                if kind in ('user', 'assistant') and text and seen_ev.get(key, 0) > 0:
                    seen_ev[key] -= 1
                    if c_imgs:
                        _touch_origin(origins, _attach_record_images(events, payload.get('id') or f'codex:mi:{start}', ts, role or 'user', c_imgs), start)
                        _mark_new_origins(events, origins, start)
                    continue
                if kind in ('user', 'assistant') and text:
                    seen_ri[key] = seen_ri.get(key, 0) + 1
                target_ev = None
                if kind == 'user':
                    target_ev = _touch_origin(origins, _append_user_text(events, payload.get('id') or f'codex:m:{start}', ts, text,
                                                  origin_kind=_origin_kind(rec, payload),
                                                  is_meta=bool(payload.get('isMeta') or rec.get('isMeta')), source='codex'), start)
                elif kind == 'meta':
                    if text.strip():
                        events.append(_meta_ev(payload.get('id') or f'codex:m:{start}', ts, 'message', text, role=role or 'system'))
                else:
                    target_ev = {'id': payload.get('id') or f'codex:m:{start}', 'kind': kind, 'rev': 1,
                                 'role': role or 'system', 'ts': ts, 'text': text}
                    events.append(target_ev)
                if c_imgs:
                    _touch_origin(origins, _attach_record_images(events, payload.get('id') or f'codex:mi:{start}', ts, role or 'user', c_imgs, target=target_ev), start)
            elif ptype == 'reasoning':
                text = _text_from_blocks(payload.get('summary') or payload.get('content'))
                key = ('thinking', text.strip())
                if text and seen_ev.get(key, 0) > 0:
                    seen_ev[key] -= 1
                elif text:
                    seen_ri[key] = seen_ri.get(key, 0) + 1
                    events.append({'id': payload.get('id') or f'codex:r:{start}', 'kind': 'thinking', 'rev': 1,
                                   'role': 'assistant', 'ts': ts, 'text': text})
            elif ptype in ('function_call', 'custom_tool_call'):
                call_id = payload.get('call_id') or f'call-{start}'
                name = payload.get('name') or ''
                tin = payload.get('arguments') if ptype == 'function_call' else payload.get('input')
                if name in ('request_user_input', 'ask_question', 'ask'):
                    events.append(_prompt_ev(call_id, ts, name, str(tin or '')))
                else:
                    _touch_origin(origins, _merge_tool_event(events, by_id, call_id, ts=ts, tool=name, tool_input=tin, rev=1), start)
            elif ptype in ('function_call_output', 'custom_tool_call_output'):
                call_id = payload.get('call_id') or f'call-{start}'
                raw_out = payload.get('output')
                out, out_imgs = extract_codex_output_images(start, tag, raw_out, max_bytes=max_media_bytes)
                _touch_origin(origins, _merge_tool_event(events, by_id, call_id, ts=ts, output=out,
                                  is_error=isinstance(raw_out, dict) and bool(raw_out.get('error')),
                                  rev=2, images=out_imgs), start)
        _mark_new_origins(events, origins, start)
    _flush_oversized_events(events, over_pairs, over_idx, origins)
    return events


def _normalize_opencode_row(msg_id, msg_type, msg_updated, ordinal, part_type, call_id, part_updated, raw_data,
                            *, file_id='', max_media_bytes=None):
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
    tag = src_tag('opencode', file_id)
    if part_type == 'text':
        raw_text = str(data.get('text') or '')
        if role == 'user':
            tmp = []
            return _append_user_text(tmp, bid, ts, raw_text, origin_kind=_origin_kind(data),
                                     is_meta=bool(data.get('isMeta') or data.get('synthetic')), rev=rev, source='opencode')
        return {'id': bid, 'kind': 'assistant', 'rev': rev, 'role': role, 'ts': ts, 'text': raw_text}
    if part_type in ('file', 'image'):
        imgs = extract_opencode_part_images(tag, msg_id, ordinal, part_type, data, max_bytes=max_media_bytes)
        if imgs:
            kind = 'user' if role == 'user' else 'assistant'
            return {'id': bid, 'kind': kind, 'rev': rev, 'role': role, 'ts': ts, 'text': '', 'images': imgs}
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
        imgs = extract_opencode_part_images(tag, msg_id, ordinal, part_type, data, max_bytes=max_media_bytes)
        ev = {'id': bid, 'kind': 'tool', 'rev': rev, 'role': 'assistant', 'ts': ts,
              'callId': call_id or bid, 'tool': name, 'input': state.get('input', data.get('input')),
              'output': out, 'isError': is_err, 'status': norm_st,
              'text': out if isinstance(out, str) else name}
        if imgs:
            ev['images'] = imgs
        return ev
    mtext = str(data.get('reason') or data.get('text') or '').strip()
    return _meta_ev(bid, ts, str(part_type or 'part'), mtext, role=role, rev=rev) if mtext else None


def _read_opencode_page(db_path, allowed_roots, session_id, envelope, cursor_tok, tail, before_tok, *,
                        max_bytes=TERM_CHAT_MAX_BYTES, max_media_bytes=None):
    fd, st = open_validated_regular(db_path, allowed_roots)
    os.close(fd)
    reset, since_ts, before_key = False, None, None
    if before_tok is not None:
        cur = _decode_cursor(before_tok)
        if (cur is not None and cur.get('s') == 'opencode' and cur.get('id') == session_id
                and cur.get('b') == 1 and type(cur.get('dev')) is int and cur['dev'] == st.st_dev
                and type(cur.get('ino')) is int and cur['ino'] == st.st_ino
                and type(cur.get('mseq')) is int and type(cur.get('pord')) is int):
            before_key = (cur['mseq'], cur['pord'])
        else:
            reset = True
    elif cursor_tok is not None:
        cur = _decode_cursor(cursor_tok)
        if (cur is not None and cur.get('s') == 'opencode' and cur.get('id') == session_id
                and not cur.get('b') and type(cur.get('ts')) is int and cur['ts'] >= 0
                and type(cur.get('dev')) is int and cur['dev'] == st.st_dev
                and type(cur.get('ino')) is int and cur['ino'] == st.st_ino):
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
        if before_key is not None:
            rows = db.execute(
                sql + 'AND (m.seq < ? OR (m.seq = ? AND p.ordinal < ?)) '
                'ORDER BY m.seq ASC, p.ordinal ASC, p.time_updated ASC',
                (session_id, before_key[0], before_key[0], before_key[1]),
            ).fetchall()
        elif since_ts is not None:
            rows = db.execute(
                sql + 'AND MAX(COALESCE(p.time_updated, 0), COALESCE(m.time_updated, 0)) >= ? '
                'ORDER BY m.seq ASC, p.ordinal ASC, p.time_updated ASC',
                (session_id, max(0, since_ts - TERM_CHAT_OPENCODE_OVERLAP_MS)),
            ).fetchall()
        else:
            rows = db.execute(sql + 'ORDER BY m.seq ASC, p.ordinal ASC, p.time_updated ASC', (session_id,)).fetchall()
    dedup, order, ev_keys, row_max_ts = {}, [], {}, None
    for m_id, m_type, m_seq, m_upd, p_ord, p_type, call_id, p_upd, p_data in rows:
        ev_ts = max(int(p_upd or 0), int(m_upd or 0))
        row_max_ts = ev_ts if row_max_ts is None else max(row_max_ts, ev_ts)
        ev = _normalize_opencode_row(m_id, m_type, m_upd, p_ord, p_type, call_id, p_upd, p_data,
                                     file_id=session_id, max_media_bytes=max_media_bytes)
        if ev is None:
            continue
        bid = ev['id']
        if bid not in dedup:
            dedup[bid] = ev
            ev_keys[bid] = (int(m_seq), int(p_ord))
            order.append(bid)
        elif ev['rev'] >= dedup[bid]['rev']:
            dedup[bid] = ev
    events = [dedup[bid] for bid in order]
    if since_ts is not None:
        new_ts = row_max_ts if row_max_ts is not None else since_ts
        live_cur = _encode_cursor({'v': 1, 's': 'opencode', 'id': session_id, 'ts': int(new_ts),
                                   'dev': st.st_dev, 'ino': st.st_ino})
        return _cap_chat_response(dict(envelope, cursor=live_cur, reset=False), events, max_bytes=max_bytes)
    live_cur = '' if before_key is not None else _encode_cursor({
        'v': 1, 's': 'opencode', 'id': session_id,
        'ts': int(row_max_ts if row_max_ts is not None else max_updated),
        'dev': st.st_dev, 'ino': st.st_ino,
    })
    apply_tail = tail or before_key is not None or reset
    base_cut = max(0, len(events) - TERM_CHAT_TAIL_EVENTS) if apply_tail else 0
    kept = events[base_cut:]
    mk_b = (lambda ci: _encode_cursor({
        'v': 1, 's': 'opencode', 'id': session_id, 'b': 1,
        'dev': st.st_dev, 'ino': st.st_ino,
        'mseq': ev_keys[kept[ci]['id']][0], 'pord': ev_keys[kept[ci]['id']][1],
    })) if kept else None
    has_more = base_cut > 0
    bc = mk_b(0) if (has_more and mk_b) else None
    return _cap_chat_response(
        dict(envelope, cursor=live_cur, reset=reset, hasMore=has_more, beforeCursor=bc),
        kept, max_bytes=max_bytes, make_before=mk_b,
    )


def _read_opencode(db_path, allowed_roots, session_id, cursor_tok, tail, *, max_media_bytes=None):
    res = _read_opencode_page(db_path, allowed_roots, session_id, {}, cursor_tok, tail, None,
                              max_bytes=1 << 60, max_media_bytes=max_media_bytes)
    return res['events'], res['cursor'], res['reset']


def _normalize_antigravity(records, oversized, *, file_id='', max_media_bytes=None, origins=None):
    events, by_id, tag = [], {}, src_tag('antigravity', file_id)
    over_pairs = sorted(zip((s for s, _ in oversized), _oversized_events(oversized)), key=lambda x: x[0])
    over_idx = 0
    for start, raw in records:
        over_idx = _flush_oversized_events(events, over_pairs, over_idx, origins, start)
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
            raw_c = data.get('content') or data.get('message') or data.get('text') or data.get('lastUserInput')
            target_ev = _touch_origin(origins, _append_user_text(events, f'agy:{sid_base}:0', ts, _text_from_blocks(raw_c),
                                          origin_kind=_origin_kind(rec, data),
                                          is_meta=bool(data.get('isMeta') or rec.get('isMeta')), source='antigravity'), start)
            u_imgs = [d for i, b in enumerate(raw_c) if (d := extract_content_image(start, tag, i, b, max_bytes=max_media_bytes))] if isinstance(raw_c, list) else []
            u_imgs += [d for i, b in enumerate(data.get('images') or []) if isinstance(data.get('images'), list) and (d := extract_content_image(start, tag, i, b, prefix='i', max_bytes=max_media_bytes))]
            _touch_origin(origins, _attach_record_images(events, f'agy:{sid_base}:img', ts, 'user', u_imgs, target=target_ev), start)
        elif stype_low in ('assistant', 'agent_response', 'planner_response') or ev_name == 'result':
            if data.get('thinking'):
                events.append({'id': f'agy:{sid_base}:thinking', 'kind': 'thinking', 'rev': 1, 'role': 'assistant',
                               'ts': ts, 'text': _text_from_blocks(data.get('thinking'))})
            content = data['content'] if 'content' in data else (data.get('response') or data.get('text') or '')
            if isinstance(content, list):
                a_imgs, target_ev = [], None
                for idx, block in enumerate(content):
                    if not isinstance(block, dict):
                        continue
                    btype = block.get('type')
                    if btype == 'thinking':
                        events.append({'id': f'agy:{sid_base}:{idx}', 'kind': 'thinking', 'rev': 1, 'role': 'assistant',
                                       'ts': ts, 'text': str(block.get('thinking') or block.get('text') or '')})
                    elif btype in ('image', 'input_image', 'image_url') or 'inline_data' in block or 'inlineData' in block:
                        desc = extract_content_image(start, tag, idx, block, max_bytes=max_media_bytes)
                        if desc:
                            a_imgs.append(desc)
                    elif btype in ('tool_use', 'tool_call'):
                        cid, name, tin = block.get('id') or f'{sid_base}:{idx}', str(block.get('name') or ''), block.get('input') or block.get('args')
                        if name == 'ask_question':
                            events.append(_prompt_ev(cid, ts, name, _text_from_blocks(tin)))
                        else:
                            _touch_origin(origins, _merge_tool_event(events, by_id, cid, ts=ts, tool=name, tool_input=tin, rev=1), start)
                    elif btype == 'tool_result':
                        cid = block.get('tool_use_id') or block.get('id') or f'{sid_base}:{idx}'
                        t_imgs = extract_tool_result_images(start, tag, idx, block.get('content'), max_bytes=max_media_bytes)
                        _touch_origin(origins, _merge_tool_event(events, by_id, cid, ts=ts, output=_text_from_blocks(block.get('content')),
                                          is_error=bool(block.get('is_error')), rev=2, images=t_imgs), start)
                    else:
                        target_ev = {'id': f'agy:{sid_base}:{idx}', 'kind': 'assistant', 'rev': 1,
                                     'role': 'assistant', 'ts': ts, 'text': str(block.get('text') or '')}
                        events.append(target_ev)
                _touch_origin(origins, _attach_record_images(events, f'agy:{sid_base}:img', ts, 'assistant', a_imgs, target=target_ev), start)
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
                        events.append(_prompt_ev(cid, ts, name, _text_from_blocks(args), input=args))
                    else:
                        _touch_origin(origins, _merge_tool_event(events, by_id, cid, ts=ts, tool=name, tool_input=args, rev=1), start)
        elif stype_low == 'thinking':
            events.append({'id': f'agy:{sid_base}:0', 'kind': 'thinking', 'rev': 1, 'role': 'assistant', 'ts': ts,
                           'text': _text_from_blocks(data.get('thinking') or data.get('text') or data.get('content'))})
        elif stype_low == 'tool_call' or isinstance(data.get('toolCall'), dict):
            tc = data['toolCall'] if isinstance(data.get('toolCall'), dict) else data
            cid, name = tc.get('id') or f'agy-call-{sid_base}', str(tc.get('name') or '')
            args = tc['args'] if 'args' in tc else tc.get('input')
            if name == 'ask_question':
                events.append(_prompt_ev(cid, ts, name, _text_from_blocks(args), input=args))
            else:
                _touch_origin(origins, _merge_tool_event(events, by_id, cid, ts=ts, tool=name, tool_input=args, rev=1), start)
        elif stype_low == 'tool_result' or 'toolResponse' in data or 'toolError' in data:
            cid = data.get('tool_use_id') or data.get('call_id') or data.get('id') or f'agy-call-{sid_base}'
            err = data.get('toolError') or data.get('error')
            raw_out = data.get('toolResponse', data.get('output', data.get('content')))
            if err is not None:
                out, out_imgs = (err if isinstance(err, str) else json.dumps(err, ensure_ascii=False)), []
            else:
                out, out_imgs = extract_codex_output_images(start, tag, raw_out, max_bytes=max_media_bytes)
            _touch_origin(origins, _merge_tool_event(events, by_id, cid, ts=ts, output=out, is_error=bool(err), rev=2, images=out_imgs), start)
        elif stype_low in ('system', 'system_message') or ev_name == 'init':
            mtext = _text_from_blocks(data.get('message') or data.get('text') or data.get('content') or '').strip()
            if mtext:
                events.append(_meta_ev(f'agy:{sid_base}:0', ts, str(stype or ev_name), mtext))
        _mark_new_origins(events, origins, start)
    _flush_oversized_events(events, over_pairs, over_idx, origins)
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


def _read_foreman_page(foreman_dir, allowed_roots, envelope, cursor_tok, tail, before_tok, *,
                       max_bytes=TERM_CHAT_MAX_BYTES):
    merged = {}
    for name in ('turns-display.jsonl', 'turns.jsonl'):
        for row in _read_foreman_file_rows(os.path.join(foreman_dir, name), allowed_roots):
            seq, data = row['seq'], row.get('data')
            is_out = isinstance(data, dict) and 'outstanding' in data
            prev = merged.get(seq)
            if prev is None or (isinstance(prev.get('data'), dict) and 'outstanding' in prev['data'] and not is_out):
                merged[seq] = row
    fdir_id = hashlib.sha256(os.path.realpath(foreman_dir).encode('utf-8')).hexdigest()[:16]
    reset, since_seq, before_seq, prev_skip, max_seq = False, None, None, 0, (max(merged) if merged else 0)
    if before_tok is not None:
        cur = _decode_cursor(before_tok)
        skip = cur.get('skip', 0) if cur is not None else -1
        if (cur is not None and cur.get('s') == 'foreman' and cur.get('id') == fdir_id
                and cur.get('b') == 1 and type(cur.get('seq')) is int and 1 <= cur['seq'] <= max_seq + 1
                and type(skip) is int and skip >= 0):
            before_seq, prev_skip = cur['seq'], skip
        else:
            reset = True
    elif cursor_tok is not None:
        cur = _decode_cursor(cursor_tok)
        if (cur is not None and cur.get('s') == 'foreman' and cur.get('id') == fdir_id
                and not cur.get('b') and type(cur.get('seq')) is int and 0 <= cur['seq'] <= max_seq):
            since_seq = cur['seq']
        else:
            reset = True
    events, by_id, ev_seqs = [], {}, {}
    for seq in sorted(merged):
        if since_seq is not None and seq <= since_seq:
            continue
        if before_seq is not None and seq >= before_seq:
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
            ev = _touch_origin(ev_seqs, _merge_tool_event(events, by_id, str(seq), ev_id=f'fm:call:{seq}', ts=ts, tool=tool, tool_input=data, rev=1), seq)
            ev.update({'seq': seq, 'turn': turn, 'mark': mark})
        elif k == 'result':
            cid = str(data['call']) if data.get('call') is not None else str(seq)
            ev = _touch_origin(ev_seqs, _merge_tool_event(events, by_id, cid, ev_id=f'fm:call:{cid}', ts=ts,
                                   output=json.dumps(data, ensure_ascii=False),
                                   is_error=bool(data.get('error')) or data.get('status') == 'absent', rev=2), seq)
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
        _mark_new_origins(events, ev_seqs, seq)
    if since_seq is not None:
        live_cur = _encode_cursor({'v': 1, 's': 'foreman', 'id': fdir_id, 'seq': max_seq})
        return _cap_chat_response(dict(envelope, cursor=live_cur, reset=False), events, max_bytes=max_bytes)
    live_cur = '' if before_seq is not None else _encode_cursor({'v': 1, 's': 'foreman', 'id': fdir_id, 'seq': max_seq})
    full_events = events
    if prev_skip > 0:
        events = full_events[:-prev_skip] if prev_skip < len(full_events) else []
    apply_tail = tail or before_seq is not None or reset
    base_cut = max(0, len(events) - TERM_CHAT_TAIL_EVENTS) if apply_tail else 0
    kept = events[base_cut:]
    mk_b = (lambda ci: _encode_cursor(
        dict({'v': 1, 's': 'foreman', 'id': fdir_id, 'b': 1}, **dict(zip(
            ('seq', 'skip'),
            _before_cutoff(full_events, ev_seqs, base_cut + ci, lambda s: s + 1),
        )))
    )) if kept else None
    has_more = base_cut > 0
    bc = mk_b(0) if (has_more and mk_b) else None
    return _cap_chat_response(
        dict(envelope, cursor=live_cur, reset=reset, hasMore=has_more, beforeCursor=bc),
        kept, max_bytes=max_bytes, make_before=mk_b,
    )


def _read_foreman(foreman_dir, allowed_roots, cursor_tok, tail):
    res = _read_foreman_page(foreman_dir, allowed_roots, {}, cursor_tok, tail, None, max_bytes=1 << 60)
    return res['events'], res['cursor'], res['reset']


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


def _resolve_transcript_target(source, meta, *, claude_roots=None, codex_root=None, opencode_root=None,
                               agy_roots=None, claude_candidates_fn=None, codex_find_fn=None):
    home, agent_sid = os.path.expanduser('~'), meta.get('agentSessionId')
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
        return tpath, roots, agent_sid or tpath
    if source == 'codex':
        croot = Path(codex_root) if codex_root is not None else Path(os.environ.get('CODEX_HOME') or os.path.join(home, '.codex'))
        tpath = meta.get('transcriptPath') or (codex_find_fn(croot, agent_sid) if codex_find_fn else _find_codex_rollout(croot, agent_sid))
        if not tpath:
            raise FileNotFoundError('Codex rollout transcript not found')
        return tpath, [str(croot / 'sessions')], agent_sid or tpath
    if source == 'opencode':
        if not agent_sid:
            raise FileNotFoundError('missing OpenCode session id')
        oroot = Path(opencode_root) if opencode_root is not None else Path(os.environ.get('XDG_DATA_HOME') or os.path.join(home, '.local/share')) / 'opencode'
        return str(oroot / 'opencode.db'), [str(oroot)], agent_sid
    if source == 'antigravity':
        roots = list(agy_roots) if agy_roots is not None else _default_agy_roots(home, time.time())
        tpath = meta.get('transcriptPath')
        if not tpath:
            if agent_sid and not _safe_session_id(agent_sid):
                raise ValueError('invalid transcript path')
            tpath = _find_agy_transcript(roots, agent_sid)
        if not tpath:
            raise FileNotFoundError('Antigravity transcript not found')
        return tpath, roots, agent_sid or tpath
    return None, [], None


def read_chat_from_meta(session_id, meta, *, cursor=None, tail=False, before=None,
                        claude_roots=None, codex_root=None, opencode_root=None,
                        agy_roots=None, foreman_roots=None, claude_candidates_fn=None,
                        codex_find_fn=None, max_bytes=TERM_CHAT_MAX_BYTES, max_media_bytes=None):
    """Read and normalize one session's transcript from validated pane metadata."""
    source = _resolve_chat_source(meta)
    if source is None:
        raise ValueError('chat transcript is not supported for this session')
    agent_sid = meta.get('agentSessionId')
    envelope = {'source': source, 'sessionId': session_id, 'paneId': meta.get('paneId'),
                'agentSessionId': agent_sid, 'cursor': '', 'reset': False,
                'hasMore': False, 'beforeCursor': None}
    if source in ('claude', 'codex', 'opencode', 'antigravity'):
        tpath, roots, file_id = _resolve_transcript_target(
            source, meta, claude_roots=claude_roots, codex_root=codex_root, opencode_root=opencode_root,
            agy_roots=agy_roots, claude_candidates_fn=claude_candidates_fn, codex_find_fn=codex_find_fn,
        )
    jp_kw = {'max_bytes': max_bytes, 'max_line_bytes': TERM_CHAT_MAX_LINE_BYTES,
             'head_bytes': TERM_CHAT_HEAD_BYTES, 'tail_events': TERM_CHAT_TAIL_EVENTS,
             'strip_fn': strip_oversized_image_data, 'encode_fn': _encode_cursor,
             'decode_fn': _decode_cursor, 'head_hash_fn': _read_head_hash}
    if source == 'claude':
        return _jsonl_chat_page(
            tpath, roots, 'claude', file_id, envelope,
            lambda r, o, orig: _normalize_claude(r, o, file_id=file_id, max_media_bytes=max_media_bytes, origins=orig),
            cursor, tail, before, **jp_kw,
        )
    if source == 'codex':
        return _jsonl_chat_page(
            tpath, roots, 'codex', file_id, envelope,
            lambda r, o, orig: _normalize_codex(r, o, expected_sid=agent_sid, file_id=file_id,
                                                max_media_bytes=max_media_bytes, origins=orig),
            cursor, tail, before, **jp_kw,
            header_check=(lambda fd: _check_codex_session_meta(fd, agent_sid)) if agent_sid else None,
        )
    if source == 'opencode':
        return _read_opencode_page(tpath, roots, agent_sid, envelope, cursor, tail, before,
                                   max_bytes=max_bytes, max_media_bytes=max_media_bytes)
    if source == 'antigravity':
        return _jsonl_chat_page(
            tpath, roots, 'antigravity', file_id, envelope,
            lambda r, o, orig: _normalize_antigravity(r, o, file_id=file_id, max_media_bytes=max_media_bytes, origins=orig),
            cursor, tail, before, **jp_kw,
        )
    fdir = meta.get('foremanDir')
    if not fdir:
        raise FileNotFoundError('Foreman directory not bound')
    if not foreman_roots:
        raise ValueError('transcript path is outside allowed roots')
    return _read_foreman_page(fdir, list(foreman_roots), envelope, cursor, tail, before, max_bytes=max_bytes)


def read_chat_media_from_meta(meta, ref, *, claude_roots=None, codex_root=None, opencode_root=None,
                              agy_roots=None, claude_candidates_fn=None, codex_find_fn=None,
                              max_media_bytes=None):
    """Read and decode a single transcript image block referenced by ref from meta's own session."""
    source = _resolve_chat_source(meta)
    if source not in ('claude', 'codex', 'opencode', 'antigravity'):
        raise FileNotFoundError('image reference not found for this session')
    tpath, roots, file_id = _resolve_transcript_target(
        source, meta, claude_roots=claude_roots, codex_root=codex_root, opencode_root=opencode_root,
        agy_roots=agy_roots, claude_candidates_fn=claude_candidates_fn, codex_find_fn=codex_find_fn,
    )
    if source == 'opencode':
        fd, _ = open_validated_regular(tpath, roots)
        os.close(fd)
        uri = Path(os.path.realpath(tpath)).as_uri() + '?mode=ro'
        with closing(sqlite3.connect(uri, uri=True, timeout=1.0)) as db:
            return read_opencode_image_by_ref(db, meta['agentSessionId'], file_id, ref, max_bytes=max_media_bytes)
    fd, st = open_validated_regular(tpath, roots)
    try:
        return read_jsonl_image_by_ref(fd, st, source, file_id, ref, max_bytes=max_media_bytes)
    finally:
        os.close(fd)


def remote_script(*, max_media_bytes=None):
    """Return a self-contained Python bundle (msg + media + normalizer) for SSH stdin execution."""
    here = os.path.dirname(os.path.abspath(__file__))
    with open(os.path.join(here, 'dashboard_server_term_chat_msg.py'), 'r', encoding='utf-8') as f:
        msg_src = f.read()
    with open(os.path.join(here, 'dashboard_server_term_chat_media.py'), 'r', encoding='utf-8') as f:
        media_src = f.read()
    with open(os.path.abspath(__file__), 'r', encoding='utf-8') as f:
        norm_src = f.read()
    lim = TERM_CHAT_MEDIA_MAX_BYTES if max_media_bytes is None else int(max_media_bytes)
    return (
        'import sys, types\n'
        '_mm = types.ModuleType("dashboard_server_term_chat_media")\n'
        f'exec(compile({media_src!r}, "dashboard_server_term_chat_media.py", "exec"), _mm.__dict__)\n'
        f'_mm.TERM_CHAT_MEDIA_MAX_BYTES = {lim}\n'
        'sys.modules["dashboard_server_term_chat_media"] = _mm\n'
        '_m = types.ModuleType("dashboard_server_term_chat_msg")\n'
        f'exec(compile({msg_src!r}, "dashboard_server_term_chat_msg.py", "exec"), _m.__dict__)\n'
        'sys.modules["dashboard_server_term_chat_msg"] = _m\n'
        + norm_src
    )


def _remote_main():
    meta = _parse_pane_meta(sys.argv[1] if len(sys.argv) > 1 else '')
    opts = json.loads(sys.argv[2]) if len(sys.argv) > 2 else {}
    if meta is None:
        if opts.get('action') == 'media':
            print('ERR 404 terminal session not found')
        else:
            print(json.dumps({'error': 'not-found', 'message': 'terminal session not found'}))
        return 0
    max_media = opts.get('maxMediaBytes')
    if opts.get('action') == 'media':
        try:
            mime, data = read_chat_media_from_meta(meta, opts.get('ref', ''), max_media_bytes=max_media)
        except FileNotFoundError as exc:
            print(f'ERR 404 {exc}')
            return 0
        except ValueError as exc:
            msg = str(exc)
            code = 413 if 'too large' in msg.lower() else (
                403 if 'outside allowed roots' in msg or 'symlink' in msg or 'not a regular file' in msg else 400
            )
            print(f'ERR {code} {msg}')
            return 0
        except (sqlite3.Error, OSError) as exc:
            print(f'ERR 500 {exc}')
            return 0
        print('OK ' + json.dumps({'mime': mime, 'size': len(data)}, separators=(',', ':')))
        sys.stdout.write(base64.b64encode(data).decode('ascii'))
        return 0
    foreman_roots = opts.get('foremanRoots')
    if not isinstance(foreman_roots, list) or not all(isinstance(r, str) for r in foreman_roots):
        foreman_roots = []
    try:
        res = read_chat_from_meta(opts.get('sessionId', ''), meta, cursor=opts.get('cursor'),
                                  tail=bool(opts.get('tail')), before=opts.get('before'),
                                  foreman_roots=foreman_roots, max_media_bytes=max_media)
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

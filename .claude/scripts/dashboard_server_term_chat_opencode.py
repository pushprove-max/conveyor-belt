# SPDX-License-Identifier: Apache-2.0
# OpenCode SQLite transcript normalizer and reader for dashboard_server_term_chat_norm.py.
import json
import os
import sqlite3
from contextlib import closing
from pathlib import Path

from dashboard_server_term_chat_media import (
    _block_image_info,
    _image_desc_from_block,
    extract_opencode_part_images,
    image_path_obj,
    opencode_msg_b64,
    src_tag,
    strip_image_markers,
)
from dashboard_server_term_chat_msg import (
    _TERM_IMG_EXTS,
    TERM_CHAT_MAX_BYTES,
    _append_user_text,
    _cap_chat_response,
    _merge_images,
    _meta_ev,
    _origin_kind,
    open_validated_regular,
)
from dashboard_server_term_chat_step import (
    _iso_ts,
    compacted_meta,
    extract_question_text,
    finalize_pending_steps,
    step_kind_and_label,
)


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
            tin = state.get('input', data.get('input'))
            qtext = extract_question_text(tin) or str(state.get('title') or data.get('text') or 'Question')
            return {'id': bid, 'kind': 'prompt', 'rev': rev, 'role': 'assistant', 'ts': ts,
                    'promptId': call_id or bid, 'tool': name, 'input': tin, 'text': qtext}
        st_name = state.get('status') or data.get('status') or 'pending'
        is_err = st_name == 'error' or bool(state.get('error'))
        norm_st = 'error' if is_err else ('ok' if st_name in ('completed', 'done', 'ok') else 'pending')
        out = state.get('output') if 'output' in state else data.get('output')
        if out is not None and not isinstance(out, str):
            out = json.dumps(out, ensure_ascii=False)
        tin = state.get('input', data.get('input'))
        step_kind, label = step_kind_and_label(name, tin)
        imgs = extract_opencode_part_images(tag, msg_id, ordinal, part_type, data, max_bytes=max_media_bytes)
        ev = {'id': bid, 'kind': 'tool', 'rev': rev, 'role': 'assistant', 'ts': ts,
              'callId': call_id or bid, 'tool': name, 'stepKind': step_kind, 'label': label,
              'input': tin, 'output': out, 'isError': is_err, 'status': norm_st,
              'text': out if isinstance(out, str) else name}
        tinfo = state.get('time') if isinstance(state.get('time'), dict) else None
        if (tinfo and isinstance(tinfo.get('start'), (int, float)) and isinstance(tinfo.get('end'), (int, float))
                and not isinstance(tinfo['start'], bool) and not isinstance(tinfo['end'], bool)
                and tinfo['end'] >= tinfo['start']):
            ev['durationSec'] = round((tinfo['end'] - tinfo['start']) / 1000.0, 3)
        if imgs:
            ev['images'] = imgs
        return ev
    if part_type == 'compaction':
        detail = str(data.get('summary') or data.get('text') or '').strip()
        return compacted_meta(bid, ts, detail, rev=rev)
    if part_type == 'step-finish' and data.get('reason') == 'stop':
        return None
    mtext = str(data.get('reason') or data.get('text') or '').strip()
    return _meta_ev(bid, ts, str(part_type or 'part'), mtext, role=role, rev=rev) if mtext else None


def _normalize_opencode_message(msg_id, msg_type, msg_updated, raw_data, *, file_id='', max_media_bytes=None):
    """Build a user event or failed-turn error meta event from OpenCode 2.5.1 session_message.data."""
    if msg_type not in ('user', 'idle') or not raw_data:
        return None
    try:
        data = json.loads(raw_data) if isinstance(raw_data, str) else (raw_data if isinstance(raw_data, dict) else {})
    except ValueError:
        return None
    if not isinstance(data, dict):
        return None
    bid = f'{msg_id}:0'
    rev = int(msg_updated or 1)
    ts = _iso_ts(rev)
    if msg_type == 'idle':
        if data.get('outcome') != 'failed':
            return None
        err = data.get('error')
        msg = err.get('message') if isinstance(err, dict) else None
        text = msg.strip() if isinstance(msg, str) else ''
        if not text:
            return None
        return _meta_ev(bid, ts, 'error', text, role='system', rev=rev)
    raw_text = data.get('text') if isinstance(data.get('text'), str) else ''
    raw_files = data.get('files') if isinstance(data.get('files'), list) else []
    tag = src_tag('opencode', file_id)
    m_b64 = opencode_msg_b64(msg_id)
    files, imgs = [], []
    for idx, item in enumerate(raw_files):
        if isinstance(item, dict) and _block_image_info(item) is not None:
            desc = _image_desc_from_block(f'o:{tag}:{m_b64}:0:m.{idx}', item, max_bytes=max_media_bytes)
            if desc:
                imgs.append(desc)
            continue
        path_val = item if isinstance(item, str) else (item.get('path') if isinstance(item, dict) else None)
        ext = os.path.splitext(path_val.strip())[1].lower() if isinstance(path_val, str) else ''
        if ext in _TERM_IMG_EXTS:
            img_obj = image_path_obj(path_val)
            if img_obj is not None:
                imgs.append(img_obj)
            continue
        files.append(item)
    origin_kind = _origin_kind(data)
    is_meta = bool(data.get('isMeta') or data.get('synthetic'))
    tmp = []
    ev = _append_user_text(tmp, bid, ts, raw_text, origin_kind=origin_kind, is_meta=is_meta, rev=rev, source='opencode')
    if ev is None:
        if not (files or imgs) or is_meta or (origin_kind and origin_kind != 'human'):
            return None
        ev = {'id': bid, 'kind': 'user', 'rev': rev, 'role': 'user', 'ts': ts, 'text': ''}
    if ev.get('kind') == 'user':
        if files:
            ev['files'] = files
        if imgs:
            _merge_images(ev, imgs)
        ev['text'] = strip_image_markers(ev.get('text') or '', len(ev.get('images') or ()))
    return ev


def _read_opencode_page(db_path, allowed_roots, session_id, envelope, cursor_tok, tail, before_tok, *,
                        decode_cursor_fn, encode_cursor_fn, overlap_ms, tail_events,
                        max_bytes=TERM_CHAT_MAX_BYTES, max_media_bytes=None):
    fd, st = open_validated_regular(db_path, allowed_roots)
    os.close(fd)
    reset, since_ts, before_key = False, None, None
    if before_tok is not None:
        cur = decode_cursor_fn(before_tok)
        if (cur is not None and cur.get('s') == 'opencode' and cur.get('id') == session_id
                and cur.get('b') == 1 and type(cur.get('dev')) is int and cur['dev'] == st.st_dev
                and type(cur.get('ino')) is int and cur['ino'] == st.st_ino
                and type(cur.get('mseq')) is int and type(cur.get('pord')) is int):
            before_key = (cur['mseq'], cur['pord'])
        else:
            reset = True
    elif cursor_tok is not None:
        cur = decode_cursor_fn(cursor_tok)
        if (cur is not None and cur.get('s') == 'opencode' and cur.get('id') == session_id
                and not cur.get('b') and type(cur.get('ts')) is int and cur['ts'] >= 0
                and type(cur.get('dev')) is int and cur['dev'] == st.st_dev
                and type(cur.get('ino')) is int and cur['ino'] == st.st_ino):
            since_ts = cur['ts']
        else:
            reset = True
    uri = Path(os.path.realpath(db_path)).as_uri() + '?mode=ro'
    with closing(sqlite3.connect(uri, uri=True, timeout=1.0)) as db:
        has_msg_data = any(col[1] == 'data' for col in db.execute('PRAGMA table_info(session_message)').fetchall())
        msg_data_col = 'm.data' if has_msg_data else 'NULL'
        row = db.execute(
            'SELECT '
            '(SELECT max(p.time_updated) FROM session_part p WHERE p.session_id = ?), '
            '(SELECT max(m.time_updated) FROM session_message m WHERE m.session_id = ?)',
            (session_id, session_id),
        ).fetchone()
        max_updated = max(int(row[0] or 0), int(row[1] or 0)) if row else 0
        if since_ts is not None and max_updated < since_ts:
            reset, since_ts = True, None
        sql = (
            f'SELECT m.id, m.type, m.seq, m.time_updated, {msg_data_col}, '
            'p.ordinal, p.type, p.call_id, p.time_updated, p.data '
            'FROM session_message m '
            'LEFT JOIN session_part p ON p.message_id = m.id AND p.session_id = m.session_id '
            'WHERE m.session_id = ? '
        )
        if before_key is not None:
            rows = db.execute(
                sql + 'AND (m.seq < ? OR (m.seq = ? AND COALESCE(p.ordinal, 0) < ?)) '
                'ORDER BY m.seq ASC, COALESCE(p.ordinal, 0) ASC, COALESCE(p.time_updated, 0) ASC',
                (session_id, before_key[0], before_key[0], before_key[1]),
            ).fetchall()
        elif since_ts is not None:
            rows = db.execute(
                sql + 'AND MAX(COALESCE(p.time_updated, 0), COALESCE(m.time_updated, 0)) >= ? '
                'ORDER BY m.seq ASC, COALESCE(p.ordinal, 0) ASC, COALESCE(p.time_updated, 0) ASC',
                (session_id, max(0, since_ts - overlap_ms)),
            ).fetchall()
        else:
            rows = db.execute(
                sql + 'ORDER BY m.seq ASC, COALESCE(p.ordinal, 0) ASC, COALESCE(p.time_updated, 0) ASC',
                (session_id,),
            ).fetchall()
    dedup, order, ev_keys, row_max_ts = {}, [], {}, None
    for m_id, m_type, m_seq, m_upd, m_data, p_ord, p_type, call_id, p_upd, p_data in rows:
        ev_ts = max(int(p_upd or 0), int(m_upd or 0))
        row_max_ts = ev_ts if row_max_ts is None else max(row_max_ts, ev_ts)
        if p_type in ('step-finish', 'compaction'):
            finalize_pending_steps([dedup[k] for k in order])
        if p_ord is None:
            ev = _normalize_opencode_message(m_id, m_type, m_upd, m_data,
                                             file_id=session_id, max_media_bytes=max_media_bytes)
            p_ord_key = 0
        else:
            ev = _normalize_opencode_row(m_id, m_type, m_upd, p_ord, p_type, call_id, p_upd, p_data,
                                         file_id=session_id, max_media_bytes=max_media_bytes)
            p_ord_key = int(p_ord)
        if ev is None:
            continue
        if m_type == 'idle' and ev.get('metaType') == 'error':
            finalize_pending_steps([dedup[k] for k in order])
        if ev.get('kind') == 'user':
            finalize_pending_steps([dedup[k] for k in order])
        bid = ev['id']
        if bid not in dedup:
            dedup[bid] = ev
            ev_keys[bid] = (int(m_seq), p_ord_key)
            order.append(bid)
        elif ev['rev'] >= dedup[bid]['rev']:
            dedup[bid] = ev
    events = [dedup[bid] for bid in order]
    if since_ts is not None:
        new_ts = row_max_ts if row_max_ts is not None else since_ts
        live_cur = encode_cursor_fn({'v': 1, 's': 'opencode', 'id': session_id, 'ts': int(new_ts),
                                     'dev': st.st_dev, 'ino': st.st_ino})
        return _cap_chat_response(dict(envelope, cursor=live_cur, reset=False), events, max_bytes=max_bytes)
    live_cur = '' if before_key is not None else encode_cursor_fn({
        'v': 1, 's': 'opencode', 'id': session_id,
        'ts': int(row_max_ts if row_max_ts is not None else max_updated),
        'dev': st.st_dev, 'ino': st.st_ino,
    })
    apply_tail = tail or before_key is not None or reset
    base_cut = max(0, len(events) - tail_events) if apply_tail else 0
    kept = events[base_cut:]
    mk_b = (lambda ci: encode_cursor_fn({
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

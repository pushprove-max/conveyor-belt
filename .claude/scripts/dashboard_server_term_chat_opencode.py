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
    extract_bg_task_ids,
    extract_question_text,
    extract_stopped_task_id,
    finalize_pending_steps,
    insert_cut_bg_fallbacks,
    is_bg_launch,
    record_step_details,
    step_kind_and_label,
)


def _nonneg_int(value):
    return value if type(value) is int and value >= 0 else None


def _usage_entry(tokens, limit=None):
    if type(tokens) is not int or tokens < 0:
        return None
    lim = limit if type(limit) is int and limit > 0 and tokens <= limit else None
    pct = round(tokens * 100 / lim) if lim is not None else None
    return {'tokens': tokens, 'limit': lim, 'pct': pct}


def _running_entry(model, *efforts):
    """The running model of a record with the first effort that is set, or None when the record names no model."""
    if not isinstance(model, str) or not model.strip():
        return None
    running = {'model': model.strip()}
    for effort in efforts:
        if isinstance(effort, str) and effort.strip():
            running['effort'] = effort.strip()
            break
    return running


def _connect_opencode_db(db_path):
    return sqlite3.connect(Path(os.path.realpath(db_path)).as_uri() + '?mode=ro', uri=True, timeout=1.0)


def _opencode_running_from_data(raw):
    """The model and variant that an assistant session_message.data JSON payload records, or None."""
    try:
        data = json.loads(raw) if isinstance(raw, str) else None
    except ValueError:
        return None
    model = data.get('model') if isinstance(data, dict) else None
    return _running_entry(model.get('id'), model.get('variant')) if isinstance(model, dict) else None


def _opencode_running(db, session_id):
    """The model and variant of the newest answer of this session, for a page that does not read its messages."""
    for (raw,) in db.execute(
        "SELECT data FROM session_message WHERE session_id = ? AND type = 'assistant' ORDER BY seq DESC", (session_id,),
    ):
        running = _opencode_running_from_data(raw)
        if running is not None:
            return running
    return None


def _opencode_usage_from_data(raw_data):
    """Extract latest context usage from an OpenCode assistant session_message.data JSON payload."""
    if not raw_data:
        return None
    try:
        data = json.loads(raw_data) if isinstance(raw_data, str) else raw_data
    except ValueError:
        return None
    if not isinstance(data, dict):
        return None
    tok = data.get('tokens')
    if not isinstance(tok, dict):
        return None
    cache = tok.get('cache')
    if cache is not None and not isinstance(cache, dict):
        return None
    total = 0
    seen = False
    for present, val in (
        ('input' in tok, tok.get('input')),
        (isinstance(cache, dict) and 'read' in cache, cache.get('read') if isinstance(cache, dict) else None),
        (isinstance(cache, dict) and 'write' in cache, cache.get('write') if isinstance(cache, dict) else None),
    ):
        if not present:
            continue
        n = _nonneg_int(val)
        if n is None:
            return None
        total += n
        seen = True
    if not seen or total <= 0:
        return None
    return _usage_entry(total, None)


def _normalize_opencode_row(msg_id, msg_type, msg_updated, ordinal, part_type, call_id, part_updated, raw_data,
                            *, file_id='', max_media_bytes=None, session_repo=None, bg_state=None,
                            allow_bg_update=False, bg_fallbacks=None):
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
            ev = _append_user_text(tmp, bid, ts, raw_text, origin_kind=_origin_kind(data),
                                   is_meta=bool(data.get('isMeta') or data.get('synthetic')), rev=rev, source='opencode',
                                   session_repo=session_repo, bg_state=bg_state, allow_bg_update=allow_bg_update,
                                   bg_fallbacks=bg_fallbacks)
            if ev is not None and bg_state is not None and ev.get('kind') == 'tool' and ev is bg_state[0].get(f"tool:{ev.get('callId')}") and not ev.get('bgUpdate'):
                return None
            return ev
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
        if not is_err and is_bg_launch(out):
            norm_st = 'running'
        tin = state.get('input', data.get('input'))
        step_kind, label = step_kind_and_label(name, tin)
        imgs = extract_opencode_part_images(tag, msg_id, ordinal, part_type, data, max_bytes=max_media_bytes)
        ev = {'id': bid, 'kind': 'tool', 'rev': rev, 'role': 'assistant', 'ts': ts,
              'callId': call_id or bid, 'tool': name, 'stepKind': step_kind, 'label': label,
              'input': tin, 'output': out, 'isError': is_err, 'status': norm_st,
              'text': out if isinstance(out, str) else name}
        record_step_details(ev)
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


def _normalize_opencode_message(msg_id, msg_type, msg_updated, raw_data, *, file_id='', max_media_bytes=None,
                                session_repo=None, bg_state=None, allow_bg_update=False, bg_fallbacks=None):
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
    ev = _append_user_text(tmp, bid, ts, raw_text, origin_kind=origin_kind, is_meta=is_meta, rev=rev, source='opencode',
                           session_repo=session_repo, bg_state=bg_state, allow_bg_update=allow_bg_update,
                           bg_fallbacks=bg_fallbacks)
    if ev is not None and bg_state is not None and ev.get('kind') == 'tool' and ev is bg_state[0].get(f"tool:{ev.get('callId')}") and not ev.get('bgUpdate'):
        return None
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


def _message_data_column(db):
    return 'm.data' if any(col[1] == 'data' for col in db.execute('PRAGMA table_info(session_message)')) else 'NULL'


def _read_opencode_page(db_path, allowed_roots, session_id, envelope, cursor_tok, tail, before_tok, *,
                        decode_cursor_fn, encode_cursor_fn, overlap_ms, tail_events,
                        max_bytes=TERM_CHAT_MAX_BYTES, max_media_bytes=None, session_repo=None):
    fd, st = open_validated_regular(db_path, allowed_roots)
    os.close(fd)
    reset, since_ts, before_key = False, None, None
    answer_seq, running = -1, {}  # The newest answer whose model the page has: an older one never replaces it.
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
            if type(cur.get('ans')) is int:
                answer_seq = cur['ans']
        else:
            reset = True
    from dashboard_server_term_chat_tasks import read_jobs
    with closing(_connect_opencode_db(db_path)) as db:
        msg_data_col = _message_data_column(db)
        read_jobs(db, session_id, msg_data_col).apply(envelope, [])
        row = db.execute(
            'SELECT '
            '(SELECT max(p.time_updated) FROM session_part p WHERE p.session_id = ?), '
            '(SELECT max(m.time_updated) FROM session_message m WHERE m.session_id = ?)',
            (session_id, session_id),
        ).fetchone()
        max_updated = max(int(row[0] or 0), int(row[1] or 0)) if row else 0
        if since_ts is not None and max_updated < since_ts:
            reset, since_ts, answer_seq = True, None, -1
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
        prior_tool_rows = []
        if since_ts is not None and any(
            m_type == 'user' and (
                (p_type == 'text' and isinstance(p_data, str) and 'task-notification' in p_data.lower())
                or (p_ord is None and isinstance(m_data, str) and 'task-notification' in m_data.lower())
            )
            for _, m_type, _, _, m_data, p_ord, p_type, _, _, p_data in rows
        ):
            prior_tool_rows = db.execute(
                'SELECT m.id, p.ordinal, p.call_id, p.data FROM session_message m '
                'JOIN session_part p ON p.message_id = m.id AND p.session_id = m.session_id '
                "WHERE m.session_id = ? AND p.type IN ('tool', 'tool-invocation') "
                'AND MAX(COALESCE(p.time_updated, 0), COALESCE(m.time_updated, 0)) < ? '
                'ORDER BY m.seq ASC, COALESCE(p.ordinal, 0) ASC',
                (session_id, max(0, since_ts - overlap_ms)),
            ).fetchall()
    dedup, order, ev_keys, row_max_ts = {}, [], {}, None
    by_call_id, bg_tasks, stopped_tasks, bg_fallbacks = {}, {}, set(), []
    usage, last_usage_msg = None, None
    for pm_id, p_ord, p_cid, p_raw in prior_tool_rows:
        try:
            pdata = json.loads(p_raw) if isinstance(p_raw, str) else {}
        except ValueError:
            continue
        if not isinstance(pdata, dict):
            continue
        pname = str(pdata.get('tool') or pdata.get('name') or '')
        pstate = pdata.get('state') if isinstance(pdata.get('state'), dict) else {}
        stid = extract_stopped_task_id(pname, pstate.get('input', pdata.get('input')))
        if stid:
            stopped_tasks.add(stid)
        pout = pstate.get('output') if 'output' in pstate else pdata.get('output')
        if pout is not None and not isinstance(pout, str):
            pout = json.dumps(pout, ensure_ascii=False)
        cid = str(p_cid or f'{pm_id}:{p_ord}')
        for tid in extract_bg_task_ids(None, pout or ''):
            bg_tasks[tid] = cid
    for m_id, m_type, m_seq, m_upd, m_data, p_ord, p_type, call_id, p_upd, p_data in rows:
        if before_key is None and m_type == 'assistant' and m_id != last_usage_msg and m_data:
            last_usage_msg = m_id
            found_running = _opencode_running_from_data(m_data) if int(m_seq) >= answer_seq else None
            if found_running is not None:
                answer_seq, running = int(m_seq), found_running
            found_usage = _opencode_usage_from_data(m_data) if before_tok is None else None
            if found_usage is not None:
                usage = found_usage
        ev_ts = max(int(p_upd or 0), int(m_upd or 0))
        row_max_ts = ev_ts if row_max_ts is None else max(row_max_ts, ev_ts)
        if p_type in ('step-finish', 'compaction'):
            finalize_pending_steps([dedup[k] for k in order])
        p_ord_key = 0 if p_ord is None else int(p_ord)
        bg_state = (by_call_id, bg_tasks, stopped_tasks, None, (int(m_seq), p_ord_key))
        if p_ord is None:
            ev = _normalize_opencode_message(m_id, m_type, m_upd, m_data,
                                             file_id=session_id, max_media_bytes=max_media_bytes,
                                             session_repo=session_repo, bg_state=bg_state,
                                             allow_bg_update=since_ts is not None, bg_fallbacks=bg_fallbacks)
        else:
            ev = _normalize_opencode_row(m_id, m_type, m_upd, p_ord, p_type, call_id, p_upd, p_data,
                                         file_id=session_id, max_media_bytes=max_media_bytes,
                                         session_repo=session_repo, bg_state=bg_state,
                                         allow_bg_update=since_ts is not None, bg_fallbacks=bg_fallbacks)
        if ev is None:
            continue
        if m_type == 'idle' and ev.get('metaType') == 'error':
            finalize_pending_steps([dedup[k] for k in order])
        if ev.get('kind') == 'tool' and not ev.get('bgUpdate'):
            cid = str(ev.get('callId') or '')
            if cid:
                by_call_id[f'tool:{cid}'] = ev
                stid = extract_stopped_task_id(ev.get('tool'), ev.get('input'))
                if stid:
                    stopped_tasks.add(stid)
                for tid in extract_bg_task_ids(None, ev.get('output') or ''):
                    bg_tasks[tid] = cid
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
    envelope = dict(envelope, **running)
    if since_ts is not None:
        new_ts = row_max_ts if row_max_ts is not None else since_ts
        live_cur = encode_cursor_fn({'v': 1, 's': 'opencode', 'id': session_id, 'ts': int(new_ts),
                                     'dev': st.st_dev, 'ino': st.st_ino, 'ans': answer_seq})
        res_env = dict(envelope, cursor=live_cur, reset=False)
        if usage is not None:
            res_env['usage'] = usage
        return _cap_chat_response(res_env, events, max_bytes=max_bytes)
    live_cur = '' if before_key is not None else encode_cursor_fn({
        'v': 1, 's': 'opencode', 'id': session_id,
        'ts': int(row_max_ts if row_max_ts is not None else max_updated),
        'dev': st.st_dev, 'ino': st.st_ino, 'ans': answer_seq,
    })
    apply_tail = tail or before_key is not None or reset
    base_cut = max(0, len(events) - tail_events) if apply_tail else 0
    kept = events[base_cut:]
    kept_keys = [(ev_keys[ev['id']], ev_keys[ev['id']]) for ev in kept]
    if bg_fallbacks and base_cut > 0:
        min_key = kept_keys[0][0] if kept_keys else None
        kept, kept_keys = insert_cut_bg_fallbacks(
            kept, kept_keys, {id(e) for e in events[:base_cut]}, bg_fallbacks, min_key=min_key, max_key=before_key,
        )
    mk_b = (lambda ci: encode_cursor_fn({
        'v': 1, 's': 'opencode', 'id': session_id, 'b': 1,
        'dev': st.st_dev, 'ino': st.st_ino,
        'mseq': kept_keys[ci][1][0], 'pord': kept_keys[ci][1][1],
    })) if kept else None
    has_more = base_cut > 0
    bc = mk_b(0) if (has_more and mk_b) else None
    res_env = dict(envelope, cursor=live_cur, reset=reset, hasMore=has_more, beforeCursor=bc)
    if before_tok is None and usage is not None:
        res_env['usage'] = usage
    return _cap_chat_response(res_env, kept, max_bytes=max_bytes, make_before=mk_b)

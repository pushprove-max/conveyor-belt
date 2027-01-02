# SPDX-License-Identifier: Apache-2.0
# Antigravity JSONL transcript normalizer for dashboard_server_term_chat_norm.py.
import json
from collections import deque

from dashboard_server_term_chat_media import (
    extract_codex_output_images,
    extract_content_image,
    extract_tool_result_images,
    src_tag,
)
from dashboard_server_term_chat_msg import (
    _append_user_text,
    _attach_record_images,
    _flush_oversized_events,
    _mark_new_origins,
    _merge_tool_event,
    _meta_ev,
    _origin_kind,
    _oversized_events,
    _prompt_ev,
    _text_from_blocks,
    _touch_origin,
)
from dashboard_server_term_chat_step import (
    _iso_sec,
    _iso_ts,
    apply_bg_completion,
    compacted_meta,
    extract_bg_task_ids,
    extract_question_text,
    extract_stopped_task_id,
    finalize_pending_steps,
    parse_agy_bg_message,
    parse_agy_generic,
    parse_agy_system_message,
    unquote_agy_args,
)


def _agy_system_text(data):
    return _text_from_blocks(data.get('message') or data.get('text') or data.get('content') or '')


def _agy_rec_meta(start, raw):
    try:
        rec = json.loads(raw.decode('utf-8'))
    except (UnicodeDecodeError, ValueError):
        return None
    if not isinstance(rec, dict):
        return None
    sid_base = rec.get('step_index') if rec.get('step_index') is not None else (rec.get('id') or f'line-{start}')
    ev_name = rec.get('event')
    data = rec[ev_name] if ev_name in ('step_update', 'result', 'init') and isinstance(rec.get(ev_name), dict) else rec
    stype = data.get('step_type') or rec.get('type') or rec.get('role')
    stype_low = stype.lower() if isinstance(stype, str) else stype
    return rec, data, sid_base, ev_name, stype_low


def _agy_call_ids_in_rec(data, sid_base, ev_name, stype_low, *, include_questions=False):
    """Return (is_boundary, is_call_turn, call_ids) for pairing GENERIC results from history."""
    if stype_low in ('user', 'user_input', 'checkpoint'):
        return True, False, []
    if stype_low in ('assistant', 'agent_response', 'planner_response') or ev_name == 'result':
        content = data['content'] if 'content' in data else (data.get('response') or data.get('text') or '')
        tcs = data.get('tool_calls')
        tcs_list = tcs if isinstance(tcs, list) else []
        cids = []
        if isinstance(content, list):
            for idx, block in enumerate(content):
                if isinstance(block, dict) and block.get('type') in ('tool_use', 'tool_call'):
                    name = str(block.get('name') or '')
                    if include_questions or name != 'ask_question':
                        cids.append(str(block.get('id') or f'{sid_base}:{idx}'))
        for idx, tc in enumerate(tcs_list):
            if isinstance(tc, dict) and (include_questions or str(tc.get('name') or '') != 'ask_question'):
                cids.append(str(tc.get('id') or f'agy-call-{sid_base}-{idx}'))
        if cids:
            return True, True, cids
        if content:
            return True, False, []
        return False, False, []
    if stype_low == 'tool_call' or isinstance(data.get('toolCall'), dict):
        tc = data['toolCall'] if isinstance(data.get('toolCall'), dict) else data
        if include_questions or str(tc.get('name') or '') != 'ask_question':
            return False, False, [str(tc.get('id') or f'agy-call-{sid_base}')]
    return False, False, []


def _agy_context_from_history(read_before, end_off, records):
    """Recover pending call IDs, background task mappings, and stopped task IDs before end_off."""
    needs_pending = False
    needs_bg = False
    saw_pending_boundary = False
    for start, raw in records:
        parsed = _agy_rec_meta(start, raw)
        if not parsed:
            continue
        _, data, _, ev_name, stype_low = parsed
        if stype_low == 'system_message':
            raw_m = _agy_system_text(data)
            if parse_agy_bg_message(raw_m, sender=data.get('sender')) is not None:
                needs_bg = True
        if not needs_pending and not saw_pending_boundary:
            if stype_low in ('user', 'user_input', 'checkpoint'):
                saw_pending_boundary = True
            elif stype_low in ('generic', 'tool_result') or 'toolResponse' in data or 'toolError' in data:
                needs_pending = True
    if not needs_pending and not needs_bg:
        return [], {}, set()
    win_recs, scan_end, batch = [], end_off, 64
    while scan_end > 0 and len(win_recs) < 4096:
        recs, _, _, next_start = read_before(scan_end, batch)
        if not recs:
            break
        win_recs = recs + win_recs
        scan_end = next_start
        if not needs_bg and any((m := _agy_rec_meta(s, r)) and _agy_call_ids_in_rec(m[1], m[2], m[3], m[4])[0] for s, r in recs):
            break
        batch = min(batch * 2, 4096)
    pending = deque()
    bg_tasks = {}
    stopped_tasks = set()
    for start, raw in win_recs:
        parsed = _agy_rec_meta(start, raw)
        if not parsed:
            continue
        _, data, sid_base, ev_name, stype_low = parsed
        is_bound, is_call_turn, cids = _agy_call_ids_in_rec(data, sid_base, ev_name, stype_low)
        if stype_low in ('assistant', 'agent_response', 'planner_response') or ev_name == 'result':
            tcs = data.get('tool_calls')
            if isinstance(tcs, list):
                for tc in tcs:
                    if isinstance(tc, dict):
                        stid = extract_stopped_task_id(tc.get('name'), unquote_agy_args(tc.get('args') or tc.get('input')))
                        if stid:
                            stopped_tasks.add(stid)
        if is_bound:
            pending.clear()
            if is_call_turn:
                pending.extend(cids)
        elif cids:
            pending.extend(cids)
        elif stype_low in ('generic', 'tool_result') or 'toolResponse' in data or 'toolError' in data:
            explicit = data.get('tool_use_id') or data.get('call_id') or (data.get('id') if stype_low != 'generic' else None)
            if explicit:
                cid = str(explicit)
                if cid in pending:
                    pending.remove(cid)
            elif pending:
                cid = pending.popleft()
            else:
                cid = ''
            if cid:
                raw_out = data.get('content', data.get('output', data.get('toolResponse')))
                for tid in extract_bg_task_ids(data, _text_from_blocks(raw_out)):
                    bg_tasks[tid] = cid
    return list(pending), bg_tasks, stopped_tasks


def _apply_generic_result(events, by_id, pending_calls, bg_tasks, origins, start, rec, sid_base, tag, max_media_bytes):
    raw_out = rec.get('content', rec.get('output', rec.get('toolResponse')))
    err = rec.get('toolError') or rec.get('error')
    if err is not None:
        out_text = err if isinstance(err, str) else json.dumps(err, ensure_ascii=False)
        out_imgs = []
        out, is_err, status, start_ts, end_ts, has_hdr_ts = parse_agy_generic(dict(rec, status='ERROR'), out_text)
    else:
        out_text, out_imgs = extract_codex_output_images(start, tag, raw_out, max_bytes=max_media_bytes)
        out, is_err, status, start_ts, end_ts, has_hdr_ts = parse_agy_generic(rec, out_text)
    explicit_cid = rec.get('tool_use_id') or rec.get('call_id')
    if explicit_cid:
        cid = str(explicit_cid)
        if cid in pending_calls:
            pending_calls.remove(cid)
    elif pending_calls:
        cid = pending_calls.popleft()
    else:
        return
    for tid in extract_bg_task_ids(rec, out):
        bg_tasks[tid] = cid
    ev = _touch_origin(origins, _merge_tool_event(
        events, by_id, cid, ts=end_ts, output=out, is_error=is_err,
        status=status, rev=2, images=out_imgs,
    ), start)
    t0, t1 = _iso_sec(start_ts), _iso_sec(end_ts)
    if has_hdr_ts and t0 is not None and t1 is not None and t1 >= t0:
        ev['ts'] = start_ts
        ev['durationSec'] = round(t1 - t0, 3)
    elif ev.get('durationSec') is None and t0 is not None and t1 is not None and t1 >= t0:
        ev['durationSec'] = round(t1 - t0, 3)
    if not ev.get('ts') and start_ts:
        ev['ts'] = start_ts


def _normalize_antigravity(records, oversized, *, file_id='', max_media_bytes=None, origins=None,
                           pending_in=None, bg_tasks_in=None, stopped_tasks_in=None, session_repo=None,
                           allow_bg_update=False, bg_fallbacks=None):
    events, by_id, tag = [], {}, src_tag('antigravity', file_id)
    pending_calls = deque(str(x) for x in (pending_in or []) if isinstance(x, str) and x)
    bg_tasks = dict(bg_tasks_in or {})
    stopped_tasks = set(stopped_tasks_in or ())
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
        ts = _iso_ts(rec.get('created_at') or rec.get('timestamp') or rec.get('ts'))
        sid_base = rec.get('step_index') if rec.get('step_index') is not None else (rec.get('id') or f'line-{start}')
        ev_name = rec.get('event')
        data = rec[ev_name] if ev_name in ('step_update', 'result', 'init') and isinstance(rec.get(ev_name), dict) else rec
        stype = data.get('step_type') or rec.get('type') or rec.get('role')
        stype_low = stype.lower() if isinstance(stype, str) else stype
        if stype_low in ('user', 'user_input'):
            finalize_pending_steps(events)
            pending_calls.clear()
            raw_c = data.get('content') or data.get('message') or data.get('text') or data.get('lastUserInput')
            target_ev = _touch_origin(origins, _append_user_text(events, f'agy:{sid_base}:0', ts, _text_from_blocks(raw_c),
                                          origin_kind=_origin_kind(rec, data),
                                          is_meta=bool(data.get('isMeta') or rec.get('isMeta')), source='antigravity',
                                          session_repo=session_repo,
                                          bg_state=(by_id, bg_tasks, stopped_tasks, origins, start),
                                          allow_bg_update=allow_bg_update, bg_fallbacks=bg_fallbacks), start)
            u_imgs = [d for i, b in enumerate(raw_c) if (d := extract_content_image(start, tag, i, b, max_bytes=max_media_bytes))] if isinstance(raw_c, list) else []
            u_imgs += [d for i, b in enumerate(data.get('images') or []) if isinstance(data.get('images'), list) and (d := extract_content_image(start, tag, i, b, prefix='i', max_bytes=max_media_bytes))]
            _touch_origin(origins, _attach_record_images(events, f'agy:{sid_base}:img', ts, 'user', u_imgs, target=target_ev), start)
        elif stype_low == 'generic':
            _apply_generic_result(events, by_id, pending_calls, bg_tasks, origins, start, data, sid_base, tag, max_media_bytes)
        elif stype_low == 'checkpoint':
            finalize_pending_steps(events)
            pending_calls.clear()
            detail = _text_from_blocks(data.get('content') or data.get('summary') or data.get('message') or '')
            events.append(compacted_meta(f'agy:{sid_base}:0', ts, detail))
        elif stype_low in ('assistant', 'agent_response', 'planner_response') or ev_name == 'result':
            if data.get('thinking'):
                events.append({'id': f'agy:{sid_base}:thinking', 'kind': 'thinking', 'rev': 1, 'role': 'assistant',
                               'ts': ts, 'text': _text_from_blocks(data.get('thinking'))})
            content = data['content'] if 'content' in data else (data.get('response') or data.get('text') or '')
            tcs = data.get('tool_calls')
            tcs_list = tcs if isinstance(tcs, list) else []
            has_content_tcs = False
            cleared_for_rec = False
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
                        has_content_tcs = True
                        if not cleared_for_rec:
                            finalize_pending_steps(events)
                            pending_calls.clear()
                            cleared_for_rec = True
                        cid, name = block.get('id') or f'{sid_base}:{idx}', str(block.get('name') or '')
                        tin = unquote_agy_args(block.get('input') or block.get('args'))
                        if name == 'ask_question':
                            qtext = extract_question_text(tin) or _text_from_blocks(tin)
                            events.append(_prompt_ev(cid, ts, name, qtext, input=tin))
                        else:
                            stid = extract_stopped_task_id(name, tin)
                            if stid:
                                stopped_tasks.add(stid)
                            _touch_origin(origins, _merge_tool_event(events, by_id, cid, ts=ts, tool=name, tool_input=tin, rev=1), start)
                            pending_calls.append(cid)
                    elif btype == 'tool_result':
                        cid = block.get('tool_use_id') or block.get('id') or f'{sid_base}:{idx}'
                        t_imgs = extract_tool_result_images(start, tag, idx, block.get('content'), max_bytes=max_media_bytes)
                        out, is_err, st_name, _, end_ts, _ = parse_agy_generic(block, _text_from_blocks(block.get('content')))
                        for tid in extract_bg_task_ids(block, out):
                            bg_tasks[tid] = cid
                        is_err = is_err or bool(block.get('is_error'))
                        _touch_origin(origins, _merge_tool_event(events, by_id, cid, ts=end_ts or ts, output=out,
                                          is_error=is_err, status='error' if is_err else st_name, rev=2, images=t_imgs), start)
                    else:
                        target_ev = {'id': f'agy:{sid_base}:{idx}', 'kind': 'assistant', 'rev': 1,
                                     'role': 'assistant', 'ts': ts, 'text': str(block.get('text') or '')}
                        events.append(target_ev)
                _touch_origin(origins, _attach_record_images(events, f'agy:{sid_base}:img', ts, 'assistant', a_imgs, target=target_ev), start)
            elif content or (not data.get('thinking') and not tcs_list):
                events.append({'id': f'agy:{sid_base}:0', 'kind': 'assistant', 'rev': 1, 'role': 'assistant',
                               'ts': ts, 'text': _text_from_blocks(content)})
            if tcs_list:
                if not cleared_for_rec:
                    finalize_pending_steps(events)
                    pending_calls.clear()
                for idx, tc in enumerate(tcs_list):
                    if not isinstance(tc, dict):
                        continue
                    cid, name = tc.get('id') or f'agy-call-{sid_base}-{idx}', str(tc.get('name') or '')
                    raw_args = tc['args'] if 'args' in tc else (tc['arguments'] if 'arguments' in tc else tc.get('input'))
                    args = unquote_agy_args(raw_args)
                    if name == 'ask_question':
                        qtext = extract_question_text(args) or _text_from_blocks(args)
                        events.append(_prompt_ev(cid, ts, name, qtext, input=args))
                    else:
                        stid = extract_stopped_task_id(name, args)
                        if stid:
                            stopped_tasks.add(stid)
                        _touch_origin(origins, _merge_tool_event(events, by_id, cid, ts=ts, tool=name, tool_input=args, rev=1), start)
                        pending_calls.append(cid)
            elif content and not has_content_tcs:
                finalize_pending_steps(events)
                pending_calls.clear()
        elif stype_low == 'thinking':
            events.append({'id': f'agy:{sid_base}:0', 'kind': 'thinking', 'rev': 1, 'role': 'assistant', 'ts': ts,
                           'text': _text_from_blocks(data.get('thinking') or data.get('text') or data.get('content'))})
        elif stype_low == 'tool_call' or isinstance(data.get('toolCall'), dict):
            tc = data['toolCall'] if isinstance(data.get('toolCall'), dict) else data
            cid, name = tc.get('id') or f'agy-call-{sid_base}', str(tc.get('name') or '')
            raw_args = tc['args'] if 'args' in tc else tc.get('input')
            args = unquote_agy_args(raw_args)
            if name == 'ask_question':
                qtext = extract_question_text(args) or _text_from_blocks(args)
                events.append(_prompt_ev(cid, ts, name, qtext, input=args))
            else:
                stid = extract_stopped_task_id(name, args)
                if stid:
                    stopped_tasks.add(stid)
                _touch_origin(origins, _merge_tool_event(events, by_id, cid, ts=ts, tool=name, tool_input=args, rev=1), start)
                pending_calls.append(cid)
        elif stype_low == 'tool_result' or 'toolResponse' in data or 'toolError' in data:
            cid = data.get('tool_use_id') or data.get('call_id') or data.get('id')
            if not cid and pending_calls:
                cid = pending_calls.popleft()
            elif cid and pending_calls and pending_calls[0] == cid:
                pending_calls.popleft()
            cid = cid or f'agy-call-{sid_base}'
            err = data.get('toolError') or data.get('error')
            raw_out = data.get('toolResponse', data.get('output', data.get('content')))
            if err is not None:
                out_text = err if isinstance(err, str) else json.dumps(err, ensure_ascii=False)
                out, is_err, st_name, _, end_ts, _ = parse_agy_generic(dict(data, status='ERROR'), out_text)
                out_imgs = []
            else:
                out_text, out_imgs = extract_codex_output_images(start, tag, raw_out, max_bytes=max_media_bytes)
                out, is_err, st_name, _, end_ts, _ = parse_agy_generic(data, out_text)
            for tid in extract_bg_task_ids(data, out):
                bg_tasks[tid] = cid
            _touch_origin(origins, _merge_tool_event(events, by_id, cid, ts=end_ts or ts, output=out,
                              is_error=is_err, status=st_name, rev=2, images=out_imgs), start)
        elif stype_low in ('system', 'system_message') or ev_name == 'init':
            raw_m = _agy_system_text(data)
            if stype_low == 'system_message':
                bg_info = parse_agy_bg_message(raw_m, sender=data.get('sender'))
                if bg_info is not None:
                    apply_bg_completion(
                        events, by_id, bg_tasks, stopped_tasks, origins, start,
                        f'agy:{sid_base}:0', ts, bg_info, meta_fn=_meta_ev, touch_fn=_touch_origin,
                        allow_bg_update=allow_bg_update, bg_fallbacks=bg_fallbacks,
                    )
                else:
                    parsed = parse_agy_system_message(raw_m, sender=data.get('sender'), session_repo=session_repo)
                    if parsed is not None:
                        ev = _meta_ev(f'agy:{sid_base}:0', ts, parsed[0], parsed[1], parsed[2])
                        if parsed[0] == 'hook' and parsed[2] and 'detail' not in ev:
                            ev['detail'] = parsed[2]
                        events.append(ev)
            else:
                mtext = raw_m.strip()
                if mtext:
                    events.append(_meta_ev(f'agy:{sid_base}:0', ts, str(stype or ev_name), mtext))
        _mark_new_origins(events, origins, start)
    _flush_oversized_events(events, over_pairs, over_idx, origins)
    return events

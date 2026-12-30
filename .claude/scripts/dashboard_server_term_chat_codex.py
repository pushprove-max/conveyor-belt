# SPDX-License-Identifier: Apache-2.0
# Codex rollout JSONL transcript normalizer for dashboard_server_term_chat_norm.py.
import json
import re

from dashboard_server_term_chat_media import (
    extract_codex_output_images,
    extract_content_image,
    src_tag,
)
from dashboard_server_term_chat_msg import (
    _TASK_NOTIF_WHOLE_RE,
    _append_user_text,
    _attach_record_images,
    _flush_oversized_events,
    _mark_new_origins,
    _match_balanced_end,
    _merge_tool_event,
    _meta_ev,
    _origin_kind,
    _oversized_events,
    _parse_task_notification,
    _prompt_ev,
    _text_from_blocks,
    _touch_origin,
)
from dashboard_server_term_chat_step import (
    _as_input_obj,
    _first_str,
    _iso_ts,
    clean_codex_exec_output,
    compacted_meta,
    extract_question_text,
    finalize_pending_steps,
    is_codex_exec_output,
    strip_codex_startup_blocks,
)

_TURN_END_EVENTS = frozenset({'task_complete', 'turn_complete', 'turn_aborted'})
_CODEX_EXEC_TOOLS = frozenset({'exec', 'exec_command', 'shell'})
_TASK_NOTIF_SEARCH_RE = re.compile(
    r'<task-notification\b[^>]*>(?:(?!<task-notification\b)[\s\S])*</task-notification>',
    re.IGNORECASE,
)


def _pick_wait_target(tin, last_exec_id, exec_ids):
    obj = _as_input_obj(tin)
    if obj is not None:
        ref = _first_str(obj, ('call_id', 'cell_id', 'id', 'session_id'))
        if ref and (ref in exec_ids or not last_exec_id):
            return ref
    return last_exec_id


def _codex_context_from_history(read_before, end_off, records):
    """Recover Codex exec call ids, last exec id, and pending wait targets before end_off."""
    needs = False
    for _, raw in records:
        try:
            rec = json.loads(raw.decode('utf-8'))
        except (UnicodeDecodeError, ValueError):
            continue
        if not isinstance(rec, dict):
            continue
        rtype = rec.get('type')
        payload = rec.get('payload') if isinstance(rec.get('payload'), dict) else {}
        ptype = payload.get('type')
        if rtype == 'compacted' or (rtype == 'event_msg' and ptype in ({'task_started'} | _TURN_END_EVENTS)):
            break
        if rtype == 'response_item' and (
            ptype in ('function_call_output', 'custom_tool_call_output')
            or (ptype in ('function_call', 'custom_tool_call') and payload.get('name') == 'wait')
        ):
            needs = True
            break
    if not needs:
        return set(), None, {}
    win_recs, scan_end, batch = [], end_off, 64
    while scan_end > 0 and len(win_recs) < 4096:
        recs, _, _, next_start = read_before(scan_end, batch)
        if not recs:
            break
        win_recs = recs + win_recs
        scan_end = next_start
        stop = False
        for _, raw in recs:
            try:
                rec = json.loads(raw.decode('utf-8'))
            except (UnicodeDecodeError, ValueError):
                continue
            if not isinstance(rec, dict):
                continue
            payload = rec.get('payload') if isinstance(rec.get('payload'), dict) else {}
            if rec.get('type') == 'compacted' or (
                rec.get('type') == 'event_msg' and payload.get('type') in ({'task_started'} | _TURN_END_EVENTS)
            ):
                stop = True
                break
        if stop:
            break
        batch = min(batch * 2, 4096)
    exec_ids, last_exec_id, wait_targets = set(), None, {}
    for start, raw in win_recs:
        try:
            rec = json.loads(raw.decode('utf-8'))
        except (UnicodeDecodeError, ValueError):
            continue
        if not isinstance(rec, dict):
            continue
        rtype = rec.get('type')
        payload = rec.get('payload') if isinstance(rec.get('payload'), dict) else {}
        ptype = payload.get('type')
        if rtype == 'compacted' or (rtype == 'event_msg' and ptype in ({'task_started'} | _TURN_END_EVENTS)):
            exec_ids.clear()
            last_exec_id = None
            wait_targets.clear()
        elif rtype == 'response_item' and ptype in ('function_call', 'custom_tool_call'):
            call_id = payload.get('call_id') or f'call-{start}'
            name = payload.get('name') or ''
            tin = payload.get('arguments') if ptype == 'function_call' else payload.get('input')
            if name in _CODEX_EXEC_TOOLS:
                exec_ids.add(call_id)
                if name == 'exec':
                    last_exec_id = call_id
            elif name == 'wait':
                target_id = _pick_wait_target(tin, last_exec_id, exec_ids)
                if target_id:
                    wait_targets[call_id] = target_id
        elif rtype == 'response_item' and ptype in ('function_call_output', 'custom_tool_call_output'):
            wait_targets.pop(payload.get('call_id') or f'call-{start}', None)
    return exec_ids, last_exec_id, wait_targets


def _normalize_codex(records, oversized, expected_sid=None, *, file_id='', max_media_bytes=None, origins=None,
                     exec_ids_in=None, last_exec_in=None, wait_targets_in=None):
    events, by_id, seen_ev, seen_ri, tag = [], {}, {}, {}, src_tag('codex', file_id)
    over_pairs = sorted(zip((s for s, _ in oversized), _oversized_events(oversized)), key=lambda x: x[0])
    over_idx = 0
    exec_ids = set(exec_ids_in or ())
    last_exec_id = last_exec_in
    wait_targets = dict(wait_targets_in or {})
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
            continue
        if rtype == 'compacted':
            finalize_pending_steps(events)
            detail = payload.get('message') or payload.get('summary') or rec.get('message') or ''
            events.append(compacted_meta(f'codex:cp:{start}', ts, _text_from_blocks(detail)))
        elif rtype == 'event_msg':
            ptype = payload.get('type')
            if ptype == 'task_started':
                finalize_pending_steps(events)
                seen_ev.clear()
                seen_ri.clear()
                continue
            if ptype in _TURN_END_EVENTS:
                finalize_pending_steps(events)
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
                    stripped = strip_codex_startup_blocks(text.strip(), _match_balanced_end)
                    if stripped:
                        if _TASK_NOTIF_WHOLE_RE.fullmatch(stripped):
                            title, detail = _parse_task_notification(stripped)
                            events.append(_meta_ev(payload.get('id') or f'codex:m:{start}', ts, 'task-notification', title, detail, role=role or 'system'))
                        elif role == 'developer':
                            notif = _TASK_NOTIF_SEARCH_RE.search(stripped)
                            if notif:
                                title, detail = _parse_task_notification(notif.group(0))
                                events.append(_meta_ev(payload.get('id') or f'codex:m:{start}', ts, 'task-notification', title, detail, role=role))
                        else:
                            events.append(_meta_ev(payload.get('id') or f'codex:m:{start}', ts, 'message', stripped, role=role or 'system'))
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
                    qtext = extract_question_text(tin) or str(tin or '')
                    events.append(_prompt_ev(call_id, ts, name, qtext, input=_as_input_obj(tin) or tin))
                elif name == 'wait':
                    target_id = _pick_wait_target(tin, last_exec_id, exec_ids)
                    if target_id:
                        wait_targets[call_id] = target_id
                else:
                    _touch_origin(origins, _merge_tool_event(events, by_id, call_id, ts=ts, tool=name, tool_input=tin, rev=1), start)
                    if name in _CODEX_EXEC_TOOLS:
                        exec_ids.add(call_id)
                        if name == 'exec':
                            last_exec_id = call_id
            elif ptype in ('function_call_output', 'custom_tool_call_output'):
                raw_cid = payload.get('call_id') or f'call-{start}'
                is_wait = raw_cid in wait_targets
                call_id = wait_targets.pop(raw_cid, raw_cid)
                raw_out = payload.get('output')
                is_err = isinstance(raw_out, dict) and bool(raw_out.get('error'))
                if is_err and isinstance(raw_out.get('output'), str):
                    out, out_imgs = raw_out['output'], []
                else:
                    out, out_imgs = extract_codex_output_images(start, tag, raw_out, max_bytes=max_media_bytes)
                target_ev = by_id.get(f'tool:{call_id}')
                if is_wait or call_id in exec_ids or (target_ev and target_ev.get('tool') in _CODEX_EXEC_TOOLS) or is_codex_exec_output(out):
                    out, out_err = clean_codex_exec_output(out)
                    is_err = is_err or out_err
                _touch_origin(origins, _merge_tool_event(events, by_id, call_id, ts=ts, output=out,
                                  is_error=is_err, rev=2, images=out_imgs), start)
        _mark_new_origins(events, origins, start)
    _flush_oversized_events(events, over_pairs, over_idx, origins)
    return events

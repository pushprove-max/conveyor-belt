# SPDX-License-Identifier: Apache-2.0
# Codex rollout JSONL transcript normalizer for dashboard_server_term_chat_norm.py.
import json
import re

from dashboard_server_term_chat_media import (
    extract_codex_output_images,
    extract_content_image,
    image_path_obj,
    src_tag,
    strip_image_markers,
)
from dashboard_server_term_chat_msg import (
    _append_user_text,
    _attach_record_images,
    _flush_oversized_events,
    _mark_new_origins,
    _match_balanced_end,
    _merge_tool_event,
    _meta_ev,
    _origin_kind,
    _oversized_events,
    _prompt_ev,
    _text_from_blocks,
    _touch_origin,
)
from dashboard_server_term_chat_step import (
    _TASK_NOTIF_SEARCH_RE,
    _TASK_NOTIF_WHOLE_RE,
    _as_input_obj,
    _first_str,
    _iso_ts,
    apply_bg_completion,
    clean_codex_exec_output,
    compacted_meta,
    extract_bg_task_ids,
    extract_question_text,
    extract_stopped_task_id,
    finalize_pending_steps,
    is_codex_exec_output,
    parse_task_notification_info,
    strip_codex_startup_blocks,
)

_TURN_END_EVENTS = frozenset({'task_complete', 'turn_complete', 'turn_aborted'})
_INPUT_TOOLS = ('request_user_input_async', 'request_user_input')


def codex_needs_focus(screen):
    footer = '\n'.join([line for line in (screen or '').splitlines() if line.strip()][-12:])
    return bool(re.search(r'(?im)^\s*shift\+(?:←|left)\s+to answer\s*$', footer))


def codex_answer_focused(screen):
    return bool(re.search(r'(?i)^\s*enter submit\b.*\bmain prompt\b', screen.rstrip().split('\n')[-1]))


def codex_question_visible(screen):
    # The call can stay accepted in the rollout after the user skips it in Term.
    return bool(screen) and (codex_needs_focus(screen) or codex_answer_focused(screen))


def open_codex_question(read_before, end):
    """Read back from the live end, even on an empty incremental poll. Async acceptance is not an answer."""
    closed = set()
    while end:
        records, _, _, end = read_before(end, 32)
        for offset, raw in reversed(records):
            try:
                rec = json.loads(raw)
            except ValueError as exc:
                raise ValueError(f'Cannot read the Codex question at byte {offset}: {exc}') from exc
            p = rec.get('payload') if isinstance(rec, dict) else None
            if not isinstance(p, dict):
                continue
            kind = p.get('type')
            if rec.get('type') == 'event_msg' and kind in (*_TURN_END_EVENTS, 'task_started'):
                return None
            cid = p.get('call_id')
            if rec.get('type') != 'response_item' or not isinstance(cid, str) or not cid:
                continue
            if kind == 'function_call_output':
                if (_as_input_obj(p.get('output')) or {}).get('accepted') is not True:
                    closed.add(cid)
            elif kind == 'function_call' and p.get('name') in _INPUT_TOOLS:
                if cid in closed:
                    return None
                args = _as_input_obj(p.get('arguments')) or {}
                return {'id': cid, 'questions': args.get('questions')}
    return None


_CODEX_EXEC_TOOLS = frozenset({'exec', 'exec_command', 'shell'})
_CODEX_IMAGE_TAG_RE = re.compile(
    r'(<image\b(?=[^>]*\b(?:name|path)\s*=)(?:[^>]*?\bpath\s*=\s*(?:"([^"]*)"|\'([^\']*)\'|([^\s/>]+)))?[^>]*>)'
    r'|(</image\s*>)',
    re.IGNORECASE,
)


def _strip_codex_image_tags_in_text(text, open_tags, unmatched_paths):
    """Remove Codex <image name=... path=...> and paired </image> tags from one text part."""
    if '<image' not in text.lower() and '</image' not in text.lower():
        return text
    out = []
    pos = 0
    for m in _CODEX_IMAGE_TAG_RE.finditer(text):
        out.append(text[pos:m.start()])
        open_tok = m.group(1)
        if open_tok is not None:
            raw_path = m.group(2) if m.group(2) is not None else (m.group(3) if m.group(3) is not None else m.group(4))
            if open_tok.rstrip().endswith('/>'):
                if raw_path:
                    unmatched_paths.append(raw_path)
            else:
                open_tags.append({'path': raw_path, 'has_media': False})
        elif open_tags:
            tag_info = open_tags.pop()
            if not tag_info['has_media'] and tag_info['path']:
                unmatched_paths.append(tag_info['path'])
        else:
            out.append(m.group(5))
        pos = m.end()
    out.append(text[pos:])
    return ''.join(out)


def _extract_codex_user_parts(raw_content, start, tag, max_media_bytes, extra_imgs=None):
    """Return (text_without_tags, images) for a Codex user message, turning orphan paths into images once."""
    c_imgs = []
    text_parts = []
    open_tags = []
    unmatched_paths = []
    matched_in_tag = 0
    if isinstance(raw_content, list):
        for i, blk in enumerate(raw_content):
            desc = extract_content_image(start, tag, i, blk, max_bytes=max_media_bytes)
            if desc:
                c_imgs.append(desc)
                if open_tags:
                    open_tags[-1]['has_media'] = True
                    matched_in_tag += 1
                continue
            raw_t = blk if isinstance(blk, str) else (
                (blk.get('text') or blk.get('thinking')) if isinstance(blk, dict) else None
            )
            if isinstance(raw_t, str):
                cleaned = _strip_codex_image_tags_in_text(raw_t, open_tags, unmatched_paths)
                if cleaned.strip():
                    text_parts.append(cleaned)
    elif isinstance(raw_content, str):
        cleaned = _strip_codex_image_tags_in_text(raw_content, open_tags, unmatched_paths)
        if cleaned.strip():
            text_parts.append(cleaned)
    else:
        raw_t = _text_from_blocks(raw_content)
        if raw_t:
            text_parts.append(raw_t)
    for tag_info in open_tags:
        if not tag_info['has_media'] and tag_info['path']:
            unmatched_paths.append(tag_info['path'])
    all_imgs = list(extra_imgs or ()) + c_imgs
    extra_media = max(0, len(all_imgs) - matched_in_tag)
    seen_paths = set()
    for raw_path in unmatched_paths:
        if extra_media > 0:
            extra_media -= 1
            continue
        obj = image_path_obj(raw_path)
        if obj is not None and obj['path'] not in seen_paths:
            seen_paths.add(obj['path'])
            all_imgs.append(obj)
    return '\n'.join(text_parts), all_imgs


def _consume_seen(counts, aliases, key, raw_key):
    for cand in (key, aliases.get(raw_key), raw_key):
        if cand is not None and counts.get(cand, 0) > 0:
            counts[cand] -= 1
            return True
    return False


def _pick_wait_target(tin, last_exec_id, exec_ids):
    obj = _as_input_obj(tin)
    if obj is not None:
        ref = _first_str(obj, ('call_id', 'cell_id', 'id', 'session_id'))
        if ref and (ref in exec_ids or not last_exec_id):
            return ref
    return last_exec_id


def _codex_context_from_history(read_before, end_off, records):
    """Recover Codex exec call ids, last exec id, pending wait targets, and bg task mappings before end_off."""
    needs = False
    needs_bg = False
    saw_boundary = False
    for _, raw in records:
        if b'task-notification' in raw:
            needs_bg = True
        try:
            rec = json.loads(raw.decode('utf-8'))
        except (UnicodeDecodeError, ValueError):
            continue
        if not isinstance(rec, dict):
            continue
        rtype = rec.get('type')
        payload = rec.get('payload') if isinstance(rec.get('payload'), dict) else {}
        ptype = payload.get('type')
        if not needs and not saw_boundary:
            if rtype == 'compacted' or (rtype == 'event_msg' and ptype in ({'task_started'} | _TURN_END_EVENTS)):
                saw_boundary = True
            elif rtype == 'response_item' and (
                ptype in ('function_call_output', 'custom_tool_call_output')
                or (ptype in ('function_call', 'custom_tool_call') and payload.get('name') == 'wait')
            ):
                needs = True
    if not needs and not needs_bg:
        return set(), None, {}, {}, set()
    win_recs, scan_end, batch = [], end_off, 64
    while scan_end > 0 and len(win_recs) < 4096:
        recs, _, _, next_start = read_before(scan_end, batch)
        if not recs:
            break
        win_recs = recs + win_recs
        scan_end = next_start
        stop = False
        if not needs_bg:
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
    bg_tasks, stopped_tasks = {}, set()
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
            stid = extract_stopped_task_id(name, tin)
            if stid:
                stopped_tasks.add(stid)
            if name in _CODEX_EXEC_TOOLS:
                exec_ids.add(call_id)
                if name == 'exec':
                    last_exec_id = call_id
            elif name == 'wait':
                target_id = _pick_wait_target(tin, last_exec_id, exec_ids)
                if target_id:
                    wait_targets[call_id] = target_id
        elif rtype == 'response_item' and ptype in ('function_call_output', 'custom_tool_call_output'):
            raw_cid = payload.get('call_id') or f'call-{start}'
            call_id = wait_targets.pop(raw_cid, raw_cid)
            raw_out = payload.get('output')
            out_txt = raw_out.get('output', '') if isinstance(raw_out, dict) and isinstance(raw_out.get('output'), str) else _text_from_blocks(raw_out)
            for tid in extract_bg_task_ids(payload, out_txt):
                bg_tasks[tid] = call_id
    return exec_ids, last_exec_id, wait_targets, bg_tasks, stopped_tasks


def _normalize_codex(records, oversized, expected_sid=None, *, file_id='', max_media_bytes=None, origins=None,
                     exec_ids_in=None, last_exec_in=None, wait_targets_in=None,
                     bg_tasks_in=None, stopped_tasks_in=None, session_repo=None,
                     allow_bg_update=False, bg_fallbacks=None):
    events, by_id, seen_ev, seen_ri, tag = [], {}, {}, {}, src_tag('codex', file_id)
    ev_aliases, ri_aliases = {}, {}
    over_pairs = sorted(zip((s for s, _ in oversized), _oversized_events(oversized)), key=lambda x: x[0])
    over_idx = 0
    exec_ids = set(exec_ids_in or ())
    last_exec_id = last_exec_in
    wait_targets = dict(wait_targets_in or {})
    bg_tasks = dict(bg_tasks_in or {})
    stopped_tasks = set(stopped_tasks_in or ())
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
                ev_aliases.clear()
                ri_aliases.clear()
                continue
            if ptype in _TURN_END_EVENTS:
                finalize_pending_steps(events)
                continue
            mapping = {'user_message': ('user', 'user', 'message'),
                       'agent_message': ('assistant', 'assistant', 'message'),
                       'agent_reasoning': ('thinking', 'assistant', 'text')}
            if ptype in mapping:
                kind, role, field = mapping[ptype]
                raw_text = payload.get(field) or ''
                ev_imgs = [d for i, im in enumerate(payload.get('images') or []) if isinstance(payload.get('images'), list)
                           and (d := extract_content_image(start, tag, i, im, prefix='i', max_bytes=max_media_bytes))]
                if kind == 'user':
                    text_no_tags, ev_imgs = _extract_codex_user_parts(raw_text, start, tag, max_media_bytes, extra_imgs=ev_imgs)
                    text = strip_image_markers(text_no_tags, len(ev_imgs))
                    raw_key = (kind, text_no_tags.strip())
                else:
                    text = raw_text
                    raw_key = (kind, text.strip())
                key = (kind, text.strip())
                target_ev = None
                if (text or raw_key[1]) and _consume_seen(seen_ri, ri_aliases, key, raw_key):
                    if ev_imgs:
                        merged_ev = _touch_origin(origins, _attach_record_images(events, f'codex:ui:{start}', ts, role, ev_imgs), start)
                        if kind == 'user' and merged_ev is not None and merged_ev.get('kind') == 'user':
                            merged_ev['text'] = strip_image_markers(merged_ev.get('text') or '', len(merged_ev.get('images') or ()))
                        _mark_new_origins(events, origins, start)
                    continue
                if text or (kind == 'user' and ev_imgs and raw_key[1]):
                    seen_ev[key] = seen_ev.get(key, 0) + 1
                    if raw_key != key and raw_key[1]:
                        ev_aliases[raw_key] = key
                if text:
                    if kind == 'user':
                        target_ev = _touch_origin(origins, _append_user_text(events, f'codex:u:{start}', ts, text,
                                                      origin_kind=_origin_kind(rec, payload),
                                                      is_meta=bool(payload.get('isMeta') or rec.get('isMeta')), source='codex',
                                                      session_repo=session_repo,
                                                      bg_state=(by_id, bg_tasks, stopped_tasks, origins, start),
                                                      allow_bg_update=allow_bg_update, bg_fallbacks=bg_fallbacks), start)
                    else:
                        target_ev = {'id': f'codex:{kind[0]}:{start}', 'kind': kind, 'rev': 1, 'role': role, 'ts': ts, 'text': text}
                        events.append(target_ev)
                if ev_imgs:
                    _touch_origin(origins, _attach_record_images(events, f'codex:ui:{start}', ts, role, ev_imgs, target=target_ev,
                                  new_user=(kind == 'user' and target_ev is None)), start)
        elif rtype == 'response_item':
            ptype = payload.get('type')
            if ptype == 'message':
                role = payload.get('role')
                raw_content = payload.get('content')
                kind = 'user' if role == 'user' else ('assistant' if role == 'assistant' else 'meta')
                if kind == 'user':
                    text_no_tags, c_imgs = _extract_codex_user_parts(raw_content, start, tag, max_media_bytes)
                    text = strip_image_markers(text_no_tags, len(c_imgs))
                    raw_key = (kind, text_no_tags.strip())
                else:
                    text = _text_from_blocks(raw_content)
                    c_imgs = [d for i, blk in enumerate(raw_content)
                              if (d := extract_content_image(start, tag, i, blk, max_bytes=max_media_bytes))] if isinstance(raw_content, list) else []
                    raw_key = (kind, text.strip())
                key = (kind, text.strip())
                if kind in ('user', 'assistant') and (text or raw_key[1]) and _consume_seen(seen_ev, ev_aliases, key, raw_key):
                    if c_imgs:
                        merged_ev = _touch_origin(origins, _attach_record_images(events, payload.get('id') or f'codex:mi:{start}', ts, role or 'user', c_imgs), start)
                        if kind == 'user' and merged_ev is not None and merged_ev.get('kind') == 'user':
                            merged_ev['text'] = strip_image_markers(merged_ev.get('text') or '', len(merged_ev.get('images') or ()))
                        _mark_new_origins(events, origins, start)
                    continue
                if kind in ('user', 'assistant') and (text or (kind == 'user' and c_imgs and raw_key[1])):
                    seen_ri[key] = seen_ri.get(key, 0) + 1
                    if raw_key != key and raw_key[1]:
                        ri_aliases[raw_key] = key
                target_ev = None
                if kind == 'user':
                    target_ev = _touch_origin(origins, _append_user_text(events, payload.get('id') or f'codex:m:{start}', ts, text,
                                                  origin_kind=_origin_kind(rec, payload),
                                                  is_meta=bool(payload.get('isMeta') or rec.get('isMeta')), source='codex',
                                                  session_repo=session_repo,
                                                  bg_state=(by_id, bg_tasks, stopped_tasks, origins, start),
                                                  allow_bg_update=allow_bg_update, bg_fallbacks=bg_fallbacks), start)
                elif kind == 'meta':
                    stripped = strip_codex_startup_blocks(text.strip(), _match_balanced_end)
                    if stripped:
                        if _TASK_NOTIF_WHOLE_RE.fullmatch(stripped):
                            info = parse_task_notification_info(stripped)
                            apply_bg_completion(
                                events, by_id, bg_tasks, stopped_tasks, origins, start,
                                payload.get('id') or f'codex:m:{start}', ts, info,
                                meta_fn=lambda *a, _role=role, **kw: _meta_ev(*a, role=_role or 'system', **kw),
                                touch_fn=_touch_origin, allow_bg_update=allow_bg_update, bg_fallbacks=bg_fallbacks,
                            )
                        elif role == 'developer':
                            notif = _TASK_NOTIF_SEARCH_RE.search(stripped)
                            if notif:
                                info = parse_task_notification_info(notif.group(0))
                                apply_bg_completion(
                                    events, by_id, bg_tasks, stopped_tasks, origins, start,
                                    payload.get('id') or f'codex:m:{start}', ts, info,
                                    meta_fn=lambda *a, _role=role, **kw: _meta_ev(*a, role=_role, **kw),
                                    touch_fn=_touch_origin, allow_bg_update=allow_bg_update, bg_fallbacks=bg_fallbacks,
                                )
                        else:
                            events.append(_meta_ev(payload.get('id') or f'codex:m:{start}', ts, 'message', stripped, role=role or 'system'))
                else:
                    target_ev = {'id': payload.get('id') or f'codex:m:{start}', 'kind': kind, 'rev': 1,
                                 'role': role or 'system', 'ts': ts, 'text': text}
                    events.append(target_ev)
                if c_imgs:
                    _touch_origin(origins, _attach_record_images(events, payload.get('id') or f'codex:mi:{start}', ts, role or 'user', c_imgs, target=target_ev,
                                  new_user=(kind == 'user' and target_ev is None)), start)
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
                if name in (*_INPUT_TOOLS, 'ask_question', 'ask'):
                    qtext = extract_question_text(tin) or str(tin or '')
                    events.append(_prompt_ev(call_id, ts, name, qtext, input=_as_input_obj(tin) or tin))
                elif name == 'wait':
                    target_id = _pick_wait_target(tin, last_exec_id, exec_ids)
                    if target_id:
                        wait_targets[call_id] = target_id
                else:
                    stid = extract_stopped_task_id(name, tin)
                    if stid:
                        stopped_tasks.add(stid)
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
                for tid in extract_bg_task_ids(payload, out):
                    bg_tasks[tid] = call_id
                _touch_origin(origins, _merge_tool_event(events, by_id, call_id, ts=ts, output=out,
                                  is_error=is_err, rev=2, images=out_imgs), start)
        _mark_new_origins(events, origins, start)
    _flush_oversized_events(events, over_pairs, over_idx, origins)
    return events

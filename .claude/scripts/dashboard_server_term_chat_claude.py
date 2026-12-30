# SPDX-License-Identifier: Apache-2.0
# Claude Code JSONL transcript normalizer for dashboard_server_term_chat_norm.py.
import json

from dashboard_server_term_chat_media import (
    extract_content_image,
    extract_tool_result_images,
    src_tag,
)
from dashboard_server_term_chat_media import image_path_obj as _image_path_obj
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
    _tool_output_text,
    _touch_origin,
)
from dashboard_server_term_chat_step import (
    _iso_ts,
    compacted_meta,
    extract_question_text,
    finalize_pending_steps,
)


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
                    if not is_meta and not is_queued:
                        finalize_pending_steps(events)
                    target_ev = _touch_origin(origins, _append_user_text(events, f'{uid}:0', ts, content, origin_kind=okind,
                                              is_meta=is_meta, source='claude', new_user=queued_human), start)
                    if inlined_imgs:
                        _touch_origin(origins, _attach_record_images(events, f'{uid}:img', ts, 'user', inlined_imgs,
                                      target=target_ev, new_user=queued_human), start)
                else:
                    events.append({'id': f'{uid}:0', 'kind': rtype, 'rev': 1, 'role': rtype, 'ts': ts, 'text': content})
            elif isinstance(content, list):
                rec_imgs, target_ev, queued_texts, first_text_idx = [], None, [], None
                has_tool_result = False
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
                        has_tool_result = True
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
                            qtext = extract_question_text(tin) or _text_from_blocks(tin)
                            events.append(_prompt_ev(call_id, ts, name, qtext, questions=qs))
                        else:
                            _touch_origin(origins, _merge_tool_event(events, by_id, call_id, ts=ts, tool=name, tool_input=tin, rev=1), start)
                if rtype == 'user' and not is_meta and not is_queued and not has_tool_result and target_ev is not None:
                    finalize_pending_steps(events)
                if queued_human and queued_texts:
                    target_ev = _touch_origin(origins, _append_user_text(events, f'{uid}:{first_text_idx}', ts, '\n'.join(queued_texts),
                                              origin_kind=okind, is_meta=is_meta, source='claude', new_user=True), start) or target_ev
                if inlined_imgs:
                    rec_imgs.extend(inlined_imgs)
                _touch_origin(origins, _attach_record_images(events, f'{uid}:img', ts, rtype, rec_imgs,
                              target=target_ev, new_user=queued_human), start)
            elif inlined_imgs:
                _touch_origin(origins, _attach_record_images(events, f'{uid}:img', ts, 'user', inlined_imgs, new_user=True), start)
        elif rtype == 'summary' or (rtype == 'system' and rec.get('subtype') == 'compact_boundary'):
            finalize_pending_steps(events)
            text = rec.get('summary') or rec.get('message') or rec.get('content') or ''
            if isinstance(text, dict):
                text = _text_from_blocks(text.get('content'))
            events.append(compacted_meta(f'{uid}:0', ts, str(text).strip()))
        elif rtype == 'system':
            subtype = rec.get('subtype')
            if subtype == 'turn_duration':
                finalize_pending_steps(events)
            text = rec.get('summary') or rec.get('message') or rec.get('content') or ''
            if isinstance(text, dict):
                text = _text_from_blocks(text.get('content'))
            text = str(text).strip()
            if text:
                events.append(_meta_ev(f'{uid}:0', ts, rtype, text))
        _mark_new_origins(events, origins, start)
    _flush_oversized_events(events, over_pairs, over_idx, origins)
    return events

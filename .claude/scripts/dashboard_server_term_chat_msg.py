# SPDX-License-Identifier: Apache-2.0
# Pure-stdlib message/event shaping helpers for dashboard_server_term_chat_norm.py:
# timestamps, block text extraction, tool pairing with durationSec, <system-reminder>
# stripping, <task-notification> and hook feedback parsing, and [Image: source: ...] refs.
import json
import os
import re
from datetime import UTC, datetime

_SYS_REMINDER_RE = re.compile(r'<system-reminder\b[^>]*>[\s\S]*?</system-reminder>', re.IGNORECASE)
_IMAGE_REF_RE = re.compile(r'\[Image:\s*source:\s*([^\]]+?)\]')
_IMG_PATH_RE = re.compile(r'^(?:/|~/)|\.(?:png|jpe?g|gif|webp|svg)$', re.IGNORECASE)
_TASK_NOTIF_WHOLE_RE = re.compile(r'^<task-notification\b[^>]*>((?:(?!<task-notification\b)[\s\S])*)</task-notification>$', re.IGNORECASE)
_TASK_META_TAG_RE = re.compile(r'<(task-id|tool-use-id|output-file|status|summary)\b[^>]*>[\s\S]*?</\1>', re.IGNORECASE)
_TASK_ID_TAG_RE = re.compile(r'<(task-id|tool-use-id|output-file)\b[^>]*>[\s\S]*?</\1>', re.IGNORECASE)
_SUMMARY_TAG_RE = re.compile(r'<summary\b[^>]*>([\s\S]*?)</summary>', re.IGNORECASE)
_TAG_RE = re.compile(r'</?[A-Za-z][A-Za-z0-9_:-]*(?:\s[^<>]*)?>')
_HOOK_HEAD_RE = re.compile(r'^([A-Za-z][A-Za-z0-9 _-]{0,40}?hook(?:\s+feedback)?)\s*(?::\s*([\s\S]*)|\n([\s\S]*))?$', re.IGNORECASE)


def _iso_sec(value):
    if isinstance(value, (int, float)) and not isinstance(value, bool):
        return value / 1000.0 if value > 1e11 else float(value)
    if isinstance(value, str) and value:
        try:
            dt = datetime.fromisoformat(value[:-1] + '+00:00' if value.endswith('Z') else value)
            return (dt if dt.tzinfo else dt.replace(tzinfo=UTC)).timestamp()
        except ValueError:
            return None
    return None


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
            upd = {'output': output, 'isError': bool(is_error),
                   'status': 'error' if is_error else (status or 'ok'),
                   'rev': max(ev['rev'] + 1, rev or 2)}
            t0, t1 = _iso_sec(ev.get('ts')), _iso_sec(ts)
            if t0 is not None and t1 is not None and t1 >= t0:
                upd['durationSec'] = round(t1 - t0, 3)
            ev.update(upd)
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


def _origin_kind(rec, payload=None):
    for src in (payload, rec):
        origin = src.get('origin') if isinstance(src, dict) else None
        if isinstance(origin, dict) and origin.get('kind'):
            return str(origin['kind'])
    return None


def _prompt_ev(call_id, ts, name, text, **extra):
    return {'id': f'prompt:{call_id}', 'kind': 'prompt', 'rev': 1, 'role': 'assistant',
            'ts': ts, 'promptId': call_id, 'tool': name, 'text': text, **extra}


def _meta_ev(eid, ts, meta_type, text, detail='', role='system', rev=1, **extra):
    ev = {'id': eid, 'kind': 'meta', 'rev': rev, 'role': role, 'ts': ts, 'metaType': meta_type, 'text': text, **extra}
    if detail and detail != text:
        ev['detail'] = detail
    return ev


def _parse_task_notification(raw):
    m = _TASK_NOTIF_WHOLE_RE.fullmatch(raw.strip())
    inner = m.group(1) if m else raw
    sm = _SUMMARY_TAG_RE.search(inner)
    if sm:
        title = ' '.join(_TAG_RE.sub('', sm.group(1)).split())
        extra = _TAG_RE.sub('', _TASK_META_TAG_RE.sub('', inner))
        detail = '\n'.join(l.strip() for l in extra.splitlines() if l.strip())
        return (title or 'Background task notification'), detail
    rest = _TAG_RE.sub('', _TASK_ID_TAG_RE.sub('', inner))
    lines = [l.strip() for l in rest.splitlines() if l.strip()]
    return (lines[0], '\n'.join(lines[1:])) if lines else ('Background task notification', '')


def _parse_hook_meta(raw):
    clean = _SYS_REMINDER_RE.sub('', raw).strip() or _TAG_RE.sub('', raw)
    clean = _TAG_RE.sub('', clean).replace('\r\n', '\n').strip()
    if not clean:
        return None
    m = _HOOK_HEAD_RE.fullmatch(clean)
    if m:
        body = (m.group(2) if m.group(2) is not None else (m.group(3) or '')).strip()
        return m.group(1).strip(), '\n'.join(l.strip() for l in body.splitlines() if l.strip())
    lines = [l.strip() for l in clean.splitlines() if l.strip()]
    return (lines[0].rstrip(':') or lines[0]), '\n'.join(lines[1:])


def _append_user_text(events, eid, ts, raw_text, *, origin_kind=None, is_meta=False, rev=1):
    refs = []

    def _take_img(m):
        p = m.group(1).strip()
        if p and _IMG_PATH_RE.search(p) and not any(ord(c) < 0x20 or ord(c) == 0x7F for c in p):
            refs.append(p)
            return ''
        return m.group(0)

    text = _IMAGE_REF_RE.sub(_take_img, raw_text)
    img_objs = [{'path': p, 'name': os.path.basename(p) or p} for p in refs]
    is_machine = bool(is_meta) or (bool(origin_kind) and origin_kind != 'human')
    if img_objs and not text.strip():
        for prev in reversed(events):
            if prev.get('kind') == 'user':
                prev.setdefault('images', []).extend(img_objs)
                return prev
            if prev.get('kind') != 'meta' or prev.get('metaType') not in ('image-ref', 'oversized'):
                break
        ev = _meta_ev(eid, ts, 'image-ref', '', role='user', rev=rev, images=img_objs)
        events.append(ev)
        return ev
    if not is_machine:
        clean = _SYS_REMINDER_RE.sub('', text).strip()
        if not clean and not img_objs:
            return None
        if not origin_kind and not is_meta and _TASK_NOTIF_WHOLE_RE.fullmatch(clean):
            title, detail = _parse_task_notification(clean)
            ev = _meta_ev(eid, ts, 'task-notification', title, detail, rev=rev)
        else:
            ev = {'id': eid, 'kind': 'user', 'rev': rev, 'role': 'user', 'ts': ts, 'text': clean}
            if img_objs:
                ev['images'] = img_objs
        events.append(ev)
        return ev
    if origin_kind == 'task-notification' or _TASK_NOTIF_WHOLE_RE.fullmatch(text.strip()):
        title, detail = _parse_task_notification(text)
        ev = _meta_ev(eid, ts, 'task-notification', title, detail, rev=rev)
    else:
        parsed = _parse_hook_meta(text)
        if parsed is None:
            return None
        ev = _meta_ev(eid, ts, 'hook', parsed[0], parsed[1], rev=rev)
    events.append(ev)
    return ev

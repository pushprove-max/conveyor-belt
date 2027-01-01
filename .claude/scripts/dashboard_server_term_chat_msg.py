# SPDX-License-Identifier: Apache-2.0
# Pure-stdlib message/event shaping helpers for dashboard_server_term_chat_norm.py:
# timestamps, block text extraction, tool pairing with durationSec, <system-reminder>
# stripping, <task-notification> and hook feedback parsing, and [Image: source: ...] refs.
import errno
import heapq
import json
import os
import re
import stat
from pathlib import Path

from dashboard_server_term_chat_media import image_path_obj as _image_path_obj
from dashboard_server_term_chat_media import (
    strip_image_dims_lines as _strip_image_dims_lines,
)
from dashboard_server_term_chat_step import (
    _TASK_NOTIF_WHOLE_RE,
    _XML_TAG_RE,
    _iso_sec,
    apply_bg_completion,
    insert_cut_bg_fallbacks,
    is_bg_launch,
    parse_hook_feedback,
    parse_task_notification_info,
    record_step_command,
    step_kind_and_label,
    strip_codex_startup_blocks,
    unwrap_claude_pasted_content,
)

TERM_CHAT_MAX_BYTES = 4 * 1024 * 1024

_SYS_REMINDER_RE = re.compile(r'<system-reminder\b[^>]*>[\s\S]*?</system-reminder>', re.IGNORECASE)
_IMAGE_REF_RE = re.compile(r'\[Image:\s*source:\s*([^\]]+?)\]')
# Synced with dashboard_server_term_file._TERM_FILE_TYPES (this file is bundled standalone over SSH).
_TERM_IMG_EXTS = frozenset({'.png', '.jpg', '.jpeg', '.gif', '.webp', '.svg'})
_TERM_FILE_EXTS = _TERM_IMG_EXTS | frozenset({
    '.pdf', '.mp4', '.webm', '.mov', '.mp3', '.m4a', '.wav', '.ogg',
    '.md', '.txt', '.json', '.log', '.sh', '.py', '.js', '.css', '.html', '.htm',
})
_AGY_OPEN_RE = re.compile(r'<([A-Z][A-Z0-9_]*)>')
_UPLOAD_LINE_RE = re.compile(r'\bupload(?:ed|s)?\b', re.IGNORECASE)
_UPLOAD_CONT_RE = re.compile(r'^\s*(?:(?:[-*]|\d+[.)])\s+|(?:/|~/|[\'"`]))')
_QUOTED_LOCAL_PATH_RE = re.compile(r'''(['"`])((?:/|~/)[^'"`\r\n]+?)\1''')
_BARE_LOCAL_PATH_RE = re.compile(r'(?:^|[\s:(,])((?:/|~/)\S+)')
_CLAUDE_WRAP_TAGS = (
    'local-command-caveat', 'command-name', 'command-message', 'command-args',
    'bash-input', 'local-command-stdout', 'bash-stdout', 'bash-stderr',
)
_CLAUDE_OPEN_RE = re.compile(r'<(' + '|'.join(_CLAUDE_WRAP_TAGS) + r')\b[^>]*>', re.IGNORECASE)
_CLAUDE_CLOSE_RES = {tag: re.compile(rf'</{tag}>', re.IGNORECASE) for tag in _CLAUDE_WRAP_TAGS}
_TAG_RE = _XML_TAG_RE


def _tool_output_text(content):
    if isinstance(content, list):
        parts = []
        for item in content:
            raw = item if isinstance(item, str) else (
                item.get('text') or item.get('thinking') if isinstance(item, dict) else None
            )
            if isinstance(raw, str):
                cleaned = _strip_image_dims_lines(raw)
                if cleaned or not raw:
                    parts.append(cleaned)
        return '\n'.join(parts)
    return _strip_image_dims_lines(_text_from_blocks(content))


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


def _merge_images(target, images):
    if not images:
        return
    cur = target.setdefault('images', [])
    seen = {(img.get('ref'), img.get('path')) for img in cur if isinstance(img, dict)}
    for img in images:
        if not isinstance(img, dict):
            continue
        key = (img.get('ref'), img.get('path'))
        if key in seen:
            continue
        if img.get('ref') and not img.get('path'):
            match = next((i for i, prev in enumerate(cur)
                          if isinstance(prev, dict) and prev.get('path') and not prev.get('ref')
                          and (not img.get('name') or prev.get('name') == img.get('name'))), None)
            if match is not None:
                merged = dict(img)
                if not merged.get('name') and cur[match].get('name'):
                    merged['name'] = cur[match]['name']
                cur[match] = merged
                seen.add(key)
                continue
        elif img.get('path') and not img.get('ref'):
            match = next((i for i, prev in enumerate(cur)
                          if isinstance(prev, dict) and prev.get('ref') and not prev.get('name')), None)
            if match is not None:
                if img.get('name'):
                    cur[match] = dict(cur[match], name=img['name'])
                seen.add(key)
                continue
        seen.add(key)
        cur.append(img)


def _merge_tool_event(events, by_id, call_id, *, ts=None, tool=None, tool_input=None, output=None,
                      is_error=False, status=None, ev_id=None, rev=None, images=None):
    if status is None and not is_error and output is not None and is_bg_launch(output):
        status = 'running'
    bid = ev_id or f'tool:{call_id}'
    if bid in by_id:
        ev = by_id[bid]
        if output is not None or images:
            upd = {'rev': max(ev['rev'] + 1, rev or 2)}
            if output is not None:
                upd.update({'output': output, 'isError': bool(is_error),
                            'status': 'error' if is_error else (status or 'ok')})
            t0, t1 = _iso_sec(ev.get('ts')), _iso_sec(ts)
            if t0 is not None and t1 is not None and t1 >= t0:
                upd['durationSec'] = round(t1 - t0, 3)
            ev.update(upd)
        if images:
            _merge_images(ev, images)
        if tool and not ev.get('tool'):
            ev['tool'] = tool
        if tool_input is not None and ev.get('input') is None:
            ev['input'] = tool_input
        if tool or tool_input is not None:
            sk, lbl = step_kind_and_label(ev.get('tool') or '', ev.get('input'))
            if tool or not ev.get('stepKind') or ev.get('stepKind') == 'other':
                ev['stepKind'] = sk
            if tool or not ev.get('label'):
                ev['label'] = lbl
            record_step_command(ev)
        if ts and not ev.get('ts'):
            ev['ts'] = ts
        return ev
    sk, lbl = step_kind_and_label(tool or '', tool_input)
    ev = {
        'id': bid, 'kind': 'tool', 'rev': rev if rev is not None else (2 if output is not None else 1),
        'role': 'assistant', 'ts': ts, 'callId': call_id, 'tool': tool or '',
        'stepKind': sk, 'label': lbl,
        'input': tool_input, 'output': output, 'isError': bool(is_error),
        'status': status or (('error' if is_error else 'ok') if output is not None else 'pending'),
        'text': output if isinstance(output, str) else (tool or ''),
    }
    record_step_command(ev)
    if images:
        ev['images'] = list(images)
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


def _parse_hook_meta(raw, *, session_repo=None):
    clean = _SYS_REMINDER_RE.sub('', raw).strip() or _TAG_RE.sub('', raw)
    return parse_hook_feedback(clean, session_repo=session_repo)


def _attach_record_images(events, eid, ts, role, images, *, target=None, new_user=False):
    if not images:
        return target
    if target is not None and target.get('kind') in ('user', 'assistant'):
        _merge_images(target, images)
        return target
    if role == 'user':
        if not new_user:
            for prev in reversed(events):
                if prev.get('kind') == 'user':
                    _merge_images(prev, images)
                    return prev
                if prev.get('kind') != 'meta' or prev.get('metaType') not in ('image-ref', 'oversized'):
                    break
        ev = {'id': eid, 'kind': 'user', 'rev': 1, 'role': 'user', 'ts': ts, 'text': ''}
        _merge_images(ev, images)
        if target is not None and target.get('kind') == 'meta' and target.get('metaType') == 'image-ref':
            _merge_images(ev, target.get('images'))
            try:
                events.remove(target)
            except ValueError:
                pass
    else:
        ev = {'id': eid, 'kind': 'assistant', 'rev': 1, 'role': role, 'ts': ts, 'text': '', 'images': list(images)}
    events.append(ev)
    return ev


def _extract_uploaded_files(meta_body):
    """Extract openable local paths named as uploaded inside Antigravity ADDITIONAL_METADATA."""
    imgs, files, seen = [], [], set()
    in_upload = False
    for line in meta_body.splitlines():
        if not line.strip():
            in_upload = False
            continue
        if _UPLOAD_LINE_RE.search(line):
            in_upload = True
        elif not (in_upload and _UPLOAD_CONT_RE.match(line)):
            in_upload = False
            continue
        cands = [m.group(2).strip() for m in _QUOTED_LOCAL_PATH_RE.finditer(line)]
        rem = _QUOTED_LOCAL_PATH_RE.sub(' ', line)
        cands.extend(m.group(1).rstrip('.,;:)]') for m in _BARE_LOCAL_PATH_RE.finditer(rem))
        for p in cands:
            if not p or p.startswith('//') or p in seen or '..' in p.split('/'):
                continue
            if any(ord(c) < 0x20 or ord(c) == 0x7F for c in p):
                continue
            ext = os.path.splitext(p)[1].lower()
            if ext not in _TERM_FILE_EXTS:
                continue
            seen.add(p)
            item = {'path': p, 'name': os.path.basename(p) or p}
            (imgs if ext in _TERM_IMG_EXTS else files).append(item)
    return imgs, files


def _close_spans_rev(s, start, tag, close_res=None):
    if close_res is None:
        needle = f'</{tag}>'
        out, limit = [], len(s)
        while True:
            idx = s.rfind(needle, start, limit)
            if idx == -1:
                return out
            out.append((idx, idx + len(needle)))
            limit = idx
    return [(m.start(), m.end()) for m in reversed(list(close_res[tag.lower()].finditer(s, start)))]


def _parse_blocks_to_end(s, open_re, close_res=None):
    """Parse consecutive closed wrapper blocks covering all of s, trying rightmost closes first."""
    if not s.endswith('>'):
        return None
    n = len(s)
    failed = set()
    stack = []
    pos = 0
    while True:
        while pos < n and s[pos].isspace():
            pos += 1
        if pos == n:
            return [(f[1], s[f[2]:f[3][f[4]][0]]) for f in stack]
        if pos not in failed:
            m = open_re.match(s, pos)
            if m:
                tag = m.group(1)
                closes = _close_spans_rev(s, m.end(), tag, close_res)
                if closes:
                    stack.append([pos, tag, m.end(), closes, 0])
                    pos = closes[0][1]
                    continue
            failed.add(pos)
        while stack:
            top = stack[-1]
            if top[4] + 1 < len(top[3]):
                top[4] += 1
                pos = top[3][top[4]][1]
                break
            failed.add(top[0])
            stack.pop()
        else:
            return None


def _match_balanced_end(s, start, tag_re):
    depth = 1
    for m in tag_re.finditer(s, start):
        tok = m.group(0)
        if tok.startswith('</'):
            depth -= 1
            if depth == 0:
                return m.end()
        elif not tok.endswith('/>'):
            depth += 1
    return None


def _parse_antigravity_user(text):
    """Unwrap leading <USER_REQUEST> and trailing closed ALL-CAPS blocks; None if not a full wrapper."""
    s = text.strip()
    if not s.startswith('<USER_REQUEST>'):
        return None
    blocks = _parse_blocks_to_end(s, _AGY_OPEN_RE)
    if not blocks or blocks[0][0] != 'USER_REQUEST':
        return None
    extra_imgs, extra_files = [], []
    for tag, body in blocks[1:]:
        if tag == 'ADDITIONAL_METADATA':
            bi, bf = _extract_uploaded_files(body)
            extra_imgs.extend(bi)
            extra_files.extend(bf)
    return blocks[0][1].strip(), extra_imgs, extra_files


def _strip_codex_wrappers(text):
    """Strip consecutive closed Codex instruction/context blocks from the start of text."""
    return strip_codex_startup_blocks(text, _match_balanced_end)


def _parse_claude_wrappers(text):
    """Parse consecutive closed Claude slash/shell/output/caveat blocks; None if not a full wrapper."""
    s = text.strip()
    if not s.startswith('<'):
        return None
    blocks = _parse_blocks_to_end(s, _CLAUDE_OPEN_RE, _CLAUDE_CLOSE_RES)
    if blocks is None:
        return None
    cmd_name = bash_cmd = None
    cmd_args = ''
    saw_cmd_meta = False
    out_parts = []
    for raw_tag, body in blocks:
        tag = raw_tag.lower()
        if tag == 'command-name':
            if cmd_name is not None:
                return None
            cmd_name = body.strip()
        elif tag == 'command-message':
            saw_cmd_meta = True
        elif tag == 'command-args':
            saw_cmd_meta = True
            cmd_args = body.strip()
        elif tag == 'bash-input':
            if bash_cmd is not None:
                return None
            bash_cmd = body.strip()
        elif tag in ('local-command-stdout', 'bash-stdout', 'bash-stderr') and body.strip():
            out_parts.append(body.strip('\r\n'))
    if (cmd_name is not None and not cmd_name) or (saw_cmd_meta and cmd_name is None):
        return None
    if cmd_name is not None and bash_cmd is not None:
        return None
    if cmd_name is not None:
        head = cmd_name if cmd_name.startswith('/') else f'/{cmd_name}'
        user_text = f'{head} {cmd_args}' if cmd_args else head
    elif bash_cmd:
        user_text = f'! {bash_cmd}'
    else:
        user_text = ''
    return user_text, '\n'.join(out_parts)


def _append_user_text(events, eid, ts, raw_text, *, origin_kind=None, is_meta=False, rev=1, source=None, new_user=False,
                      session_repo=None, bg_state=None, allow_bg_update=False, bg_fallbacks=None):
    img_objs = []

    def _take_img(m):
        obj = _image_path_obj(m.group(1))
        if obj is not None:
            img_objs.append(obj)
            return ''
        return m.group(0)

    text = _IMAGE_REF_RE.sub(_take_img, _strip_image_dims_lines(raw_text))
    attach_objs = []
    is_machine = bool(is_meta) or (bool(origin_kind) and origin_kind != 'human')
    if img_objs and not text.strip():
        if new_user and not is_machine:
            ev = {'id': eid, 'kind': 'user', 'rev': rev, 'role': 'user', 'ts': ts, 'text': ''}
            _merge_images(ev, img_objs)
            events.append(ev)
            return ev
        for prev in reversed(events):
            if prev.get('kind') == 'user':
                _merge_images(prev, img_objs)
                return prev
            if prev.get('kind') != 'meta' or prev.get('metaType') not in ('image-ref', 'oversized'):
                break
        ev = _meta_ev(eid, ts, 'image-ref', '', role='user', rev=rev, images=img_objs)
        events.append(ev)
        return ev
    no_rem = _SYS_REMINDER_RE.sub('', text).strip()
    if source == 'claude':
        wrapped = _parse_claude_wrappers(no_rem)
        if wrapped is not None:
            user_text, out_text = wrapped
            user_ev = None
            if user_text or img_objs:
                user_ev = {'id': eid, 'kind': 'user', 'rev': rev, 'role': 'user', 'ts': ts, 'text': user_text}
                if img_objs:
                    _merge_images(user_ev, img_objs)
                events.append(user_ev)
            out_ev = None
            if out_text:
                out_id = f'{eid}:out' if user_ev is not None else eid
                out_ev = _meta_ev(out_id, ts, 'command-output', 'Command output', out_text, rev=rev)
                if out_text == 'Command output':
                    out_ev['detail'] = out_text
                events.append(out_ev)
            return user_ev or out_ev
        unwrapped = unwrap_claude_pasted_content(no_rem, _match_balanced_end)
        if unwrapped != no_rem:
            text = no_rem = unwrapped
    elif source == 'codex':
        stripped = _strip_codex_wrappers(no_rem)
        if stripped != no_rem:
            if not stripped and not img_objs:
                return None
            text = no_rem = stripped
    if not is_machine:
        clean = no_rem
        if source == 'antigravity':
            parsed_agy = _parse_antigravity_user(clean)
            if parsed_agy is not None:
                clean, extra_imgs, attach_objs = parsed_agy
                seen_paths = {im['path'] for im in img_objs if isinstance(im, dict) and im.get('path')}
                for im in extra_imgs:
                    if im['path'] not in seen_paths:
                        seen_paths.add(im['path'])
                        img_objs.append(im)
        if not clean and not img_objs and not attach_objs:
            return None
        if not origin_kind and not is_meta and _TASK_NOTIF_WHOLE_RE.fullmatch(clean):
            info = parse_task_notification_info(clean)
            if bg_state is not None:
                return apply_bg_completion(events, *bg_state, eid, ts, info, meta_fn=_meta_ev, touch_fn=_touch_origin,
                                           allow_bg_update=allow_bg_update, bg_fallbacks=bg_fallbacks)
            return apply_bg_completion(events, None, None, None, None, 0, eid, ts, info, meta_fn=_meta_ev, touch_fn=None)
        ev = {'id': eid, 'kind': 'user', 'rev': rev, 'role': 'user', 'ts': ts, 'text': clean}
        if img_objs:
            _merge_images(ev, img_objs)
        if attach_objs:
            ev['attachments'] = attach_objs
        events.append(ev)
        return ev
    if origin_kind == 'task-notification' or _TASK_NOTIF_WHOLE_RE.fullmatch(text.strip()):
        info = parse_task_notification_info(text)
        if bg_state is not None:
            return apply_bg_completion(events, *bg_state, eid, ts, info, meta_fn=_meta_ev, touch_fn=_touch_origin,
                                       allow_bg_update=allow_bg_update, bg_fallbacks=bg_fallbacks)
        return apply_bg_completion(events, None, None, None, None, 0, eid, ts, info, meta_fn=_meta_ev, touch_fn=None)
    parsed = _parse_hook_meta(text, session_repo=session_repo)
    if parsed is None:
        return None
    extra = {}
    if parsed[2]:
        extra['hookName'] = parsed[2]
    if parsed[3]:
        extra['hookKind'] = parsed[3]
    ev = _meta_ev(eid, ts, 'hook', parsed[0], parsed[1], rev=rev, **extra)
    if parsed[1] and 'detail' not in ev:
        ev['detail'] = parsed[1]
    events.append(ev)
    return ev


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


def _match_root(clean, allowed_roots):
    for root in allowed_roots:
        if not isinstance(root, str) or not root or not os.path.isabs(root):
            continue
        try:
            root_real = os.path.realpath(root)
        except OSError:
            continue
        for prefix in (root.rstrip('/') + '/', root_real.rstrip('/') + '/'):
            if clean.startswith(prefix):
                rel = clean[len(prefix):]
                if rel:
                    return root_real, rel
    return None


def _path_under_roots(path, allowed_roots):
    clean = _clean_path(path)
    return clean is not None and _match_root(clean, allowed_roots) is not None


def open_validated_regular(path, allowed_roots, *, max_bytes=None):
    """Validate path sits under an allowed root by dirfd walk with O_NOFOLLOW and S_ISREG."""
    clean = _clean_path(path)
    if clean is None:
        raise ValueError('invalid transcript path')
    matched = _match_root(clean, allowed_roots)
    if matched is None:
        raise ValueError('transcript path is outside allowed roots')
    root_real, rel = matched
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


def _oversized_events(oversized):
    return [{
        'id': f'meta:oversized:{start}', 'kind': 'meta', 'rev': 1, 'role': 'system',
        'ts': None, 'metaType': 'oversized', 'text': f'Skipped oversized record ({length} bytes).',
    } for start, length in oversized]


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


def _cap_chat_response(envelope, events, max_bytes=TERM_CHAT_MAX_BYTES, make_before=None):
    """Drop oldest events (or trim a single oversized event) so serialized JSON stays within max_bytes."""
    dumps = json.dumps
    base = dict(envelope, truncated=False,
                hasMore=bool(envelope.get('hasMore', False)),
                beforeCursor=envelope.get('beforeCursor'),
                events=[])
    full = dict(base, events=events)
    if len(dumps(full, separators=(',', ':')).encode('utf-8')) <= max_bytes:
        return full
    base['truncated'] = True
    if make_before is not None and len(events) > 1:
        est = dict(base, hasMore=True, beforeCursor=make_before(0))
        overhead = len(dumps(est, separators=(',', ':')).encode('utf-8')) + 24
    else:
        overhead = len(dumps(base, separators=(',', ':')).encode('utf-8'))
    budget = max(0, max_bytes - overhead)
    kept_rev, total = [], 0
    for idx in range(len(events) - 1, -1, -1):
        ev = events[idx]
        cost = len(dumps(ev, separators=(',', ':')).encode('utf-8')) + (1 if kept_rev else 0)
        if total + cost > budget:
            break
        kept_rev.append(ev)
        total += cost
    if not kept_rev:
        cut_idx = len(events) - 1
        if cut_idx > 0 and make_before is not None:
            base['hasMore'] = True
            base['beforeCursor'] = make_before(cut_idx)
        exact_budget = max(0, max_bytes - len(dumps(base, separators=(',', ':')).encode('utf-8')))
        base['events'] = [_truncate_single_event(events[-1], exact_budget)]
        return base
    while kept_rev:
        cut_idx = len(events) - len(kept_rev)
        if cut_idx > 0 and make_before is not None:
            base['hasMore'] = True
            base['beforeCursor'] = make_before(cut_idx)
        else:
            base['hasMore'] = bool(envelope.get('hasMore', False))
            base['beforeCursor'] = envelope.get('beforeCursor')
        cand = dict(base, events=kept_rev[::-1])
        if len(dumps(cand, separators=(',', ':')).encode('utf-8')) <= max_bytes:
            return cand
        if len(kept_rev) == 1:
            exact_budget = max(0, max_bytes - len(dumps(base, separators=(',', ':')).encode('utf-8')))
            base['events'] = [_truncate_single_event(events[-1], exact_budget)]
            return base
        kept_rev.pop()
    base['events'] = []
    return base


def _scan_jsonl_complete_eof(fd, size):
    """Return byte offset immediately after the last newline in fd[0:size], or 0 if none."""
    scan_end = size
    while scan_end > 0:
        scan_start = max(0, scan_end - 65536)
        os.lseek(fd, scan_start, os.SEEK_SET)
        chunk = os.read(fd, scan_end - scan_start)
        if not chunk:
            break
        nl = chunk.rfind(b'\n')
        if nl != -1:
            return scan_start + nl + 1
        scan_end = scan_start
    return 0


def _read_jsonl_line(fd, line_start, line_end, max_line_bytes, strip_fn):
    """Read one complete line [line_start, line_end), stripping oversized image data when possible."""
    full_len = line_end - line_start
    if full_len > max_line_bytes:
        stripped = strip_fn(fd, line_start, line_end - 1, max_line_bytes) if strip_fn is not None else None
        if stripped is not None:
            return True, (line_start, stripped)
        return False, (line_start, full_len)
    os.lseek(fd, line_start, os.SEEK_SET)
    chunks = []
    remaining = full_len
    while remaining > 0:
        chunk = os.read(fd, min(65536, remaining))
        if not chunk:
            break
        chunks.append(chunk)
        remaining -= len(chunk)
    return True, (line_start, b''.join(chunks))


def _read_jsonl_lines_before(fd, end_off, min_lines, max_line_bytes, strip_fn):
    """Scan backward from complete newline boundary end_off and return up to min_lines lines."""
    if end_off <= 0 or min_lines <= 0:
        return [], [], {}, end_off
    bounds = []
    cur_line_end = end_off
    scan_end = end_off - 1
    while scan_end > 0 and len(bounds) < min_lines:
        scan_start = max(0, scan_end - 65536)
        os.lseek(fd, scan_start, os.SEEK_SET)
        chunk = os.read(fd, scan_end - scan_start)
        if not chunk:
            break
        idx = len(chunk)
        while idx > 0 and len(bounds) < min_lines:
            nl = chunk.rfind(b'\n', 0, idx)
            if nl == -1:
                break
            abs_pos = scan_start + nl
            bounds.append((abs_pos + 1, cur_line_end))
            cur_line_end = abs_pos + 1
            idx = nl
        scan_end = scan_start
    if len(bounds) < min_lines and cur_line_end > 0:
        bounds.append((0, cur_line_end))
    bounds.reverse()
    records, oversized, line_ends = [], [], {}
    for ls, le in bounds:
        ok, item = _read_jsonl_line(fd, ls, le, max_line_bytes, strip_fn)
        line_ends[ls] = le
        if ok:
            records.append(item)
        else:
            oversized.append(item)
    return records, oversized, line_ends, bounds[0][0] if bounds else end_off


def _flush_oversized_events(events, over_pairs, over_idx, origins, before_start=None):
    """Append oversized-record notices whose byte offset precedes before_start (or all if None)."""
    while over_idx < len(over_pairs) and (before_start is None or over_pairs[over_idx][0] < before_start):
        ostart, ev = over_pairs[over_idx]
        events.append(ev)
        if origins is not None:
            origins[id(ev)] = [ostart, ostart]
        over_idx += 1
    return over_idx


def _mark_new_origins(events, origins, start):
    """Map newly appended event objects to [first_start, last_start] source offset or seq."""
    if origins is None:
        return
    for ev in reversed(events):
        eid = id(ev)
        if eid in origins:
            break
        origins[eid] = [start, start]


def _touch_origin(origins, ev, start):
    """Extend an existing event's latest source line offset or seq and return ev."""
    if origins is not None and ev is not None:
        pair = origins.get(id(ev))
        if pair is not None and start > pair[1]:
            pair[1] = start
    return ev


def _before_cutoff(events, origins, cut_idx, end_of):
    """Compute exclusive (end, skip) cutoff over un-sliced events preserving updates to events[:cut_idx]."""
    first_start = origins[id(events[cut_idx])][0]
    if cut_idx > 0:
        last_end = max(end_of(origins[id(ev)][1]) for ev in events[:cut_idx])
        if last_end > first_start:
            skip = sum(1 for ev in events[cut_idx:] if origins[id(ev)][0] < last_end)
            return last_end, skip
    return first_start, 0


def _jsonl_before_payload(base_cur, line_ends, events, origins, cut_idx):
    """Build a before-cursor payload for cutting events[:cut_idx] out of an un-sliced JSONL window."""
    if isinstance(cut_idx, tuple):
        first_start = cut_idx[0]
        earlier = [ev for ev in events if origins[id(ev)][0] < first_start]
        if earlier:
            last_end = max(line_ends[origins[id(ev)][1]] for ev in earlier)
            if last_end > first_start:
                skip = sum(1 for ev in events if first_start <= origins[id(ev)][0] < last_end)
                return dict(base_cur, b=1, off=last_end, skip=skip, fbmax=first_start)
        return dict(base_cur, b=1, off=first_start, skip=0)
    end_off, skip = _before_cutoff(events, origins, cut_idx, lambda s: line_ends[s])
    return dict(base_cur, b=1, off=end_off, skip=skip)


def _valid_file_cursor(fd, st, cur, source, file_id, head_hash_fn, *, is_before=False):
    if cur is None or bool(cur.get('b')) != is_before:
        return False
    head_len = cur.get('hl')
    off_ok = type(cur.get('off')) is int and 0 <= cur['off'] <= st.st_size
    if is_before:
        skip = cur.get('skip', 0)
        if type(skip) is not int or skip < 0 or not off_ok:
            return False
        fbmax = cur.get('fbmax')
        if fbmax is not None and (type(fbmax) is not int or not (0 <= fbmax <= cur['off'])):
            return False
    return (
        cur.get('s') == source and cur.get('id') == file_id
        and type(cur.get('dev')) is int and cur['dev'] == st.st_dev
        and type(cur.get('ino')) is int and cur['ino'] == st.st_ino
        and off_ok
        and type(head_len) is int and 0 <= head_len <= st.st_size
        and isinstance(cur.get('head'), str)
        and head_hash_fn(fd, head_len) == cur['head']
    )


def _read_jsonl_forward(fd, st, offset, max_line_bytes, strip_fn):
    os.lseek(fd, offset, os.SEEK_SET)
    records, oversized, line_ends = [], [], {}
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
                line_end = pos - (len(chunk) - (nl + 1))
                line_ends[line_start] = line_end
                if skipping or len(pending) + len(seg) > max_line_bytes:
                    full_len = (skip_len if skipping else len(pending)) + len(seg)
                    stripped = strip_fn(fd, line_start, line_end - 1, max_line_bytes) if strip_fn is not None else None
                    if stripped is not None:
                        records.append((line_start, stripped))
                    else:
                        oversized.append((line_start, full_len))
                    os.lseek(fd, pos, os.SEEK_SET)
                    skipping, skip_len, pending = False, 0, b''
                else:
                    records.append((line_start, pending + seg))
                    pending = b''
                line_start = line_end
                idx = nl + 1
    return records, oversized, line_ends, line_start


def _jsonl_chat_page(tpath, roots, source, file_id, envelope, norm_fn, cursor_tok, tail, before_tok, *,
                     max_bytes, max_line_bytes, head_bytes, tail_events,
                     strip_fn, encode_fn, decode_fn, head_hash_fn, header_check=None,
                     context_fn=None, bg_fallbacks=None):
    fd, st = open_validated_regular(tpath, roots)
    try:
        new_hl = min(st.st_size, head_bytes)
        base_cur = {'v': 1, 's': source, 'id': file_id, 'dev': st.st_dev, 'ino': st.st_ino,
                    'hl': new_hl, 'head': head_hash_fn(fd, new_hl)}
        reset, mode, end_off, prev_skip, prev_fb_max = False, 'live', 0, 0, None
        if before_tok is not None:
            cur = decode_fn(before_tok)
            if _valid_file_cursor(fd, st, cur, source, file_id, head_hash_fn, is_before=True):
                mode, end_off, prev_skip, prev_fb_max = 'before', cur['off'], cur.get('skip', 0), cur.get('fbmax')
            else:
                reset, mode = True, 'tail'
        elif cursor_tok is not None:
            cur = decode_fn(cursor_tok)
            if _valid_file_cursor(fd, st, cur, source, file_id, head_hash_fn, is_before=False):
                records, oversized, _, line_start = _read_jsonl_forward(fd, st, cur['off'], max_line_bytes, strip_fn)
                if context_fn is not None and records and cur['off'] > 0:
                    context_fn(lambda end, n: _read_jsonl_lines_before(fd, end, n, max_line_bytes, strip_fn),
                               cur['off'], records)
                events = norm_fn(records, oversized, None)
                live_cur = encode_fn(dict(base_cur, off=line_start))
                return _cap_chat_response(dict(envelope, cursor=live_cur, reset=False), events, max_bytes=max_bytes)
            reset, mode = True, 'tail'
        elif tail:
            mode = 'tail'
        else:
            records, oversized, line_ends, line_start = _read_jsonl_forward(fd, st, 0, max_line_bytes, strip_fn)
            origins = {}
            events = norm_fn(records, oversized, origins)
            live_cur = encode_fn(dict(base_cur, off=line_start))
            mk_b = (lambda ci: encode_fn(_jsonl_before_payload(base_cur, line_ends, events, origins, ci))) if events else None
            return _cap_chat_response(dict(envelope, cursor=live_cur, reset=False), events,
                                      max_bytes=max_bytes, make_before=mk_b)
        if mode == 'tail':
            end_off = _scan_jsonl_complete_eof(fd, st.st_size)
        win_end, win_recs, win_over, line_ends = end_off, [], [], {}
        batch = max(tail_events + 1, 250)
        full_events, events, origins = [], [], {}
        while True:
            recs, over, le_map, next_start = _read_jsonl_lines_before(fd, win_end, batch, max_line_bytes, strip_fn)
            win_recs = recs + win_recs
            win_over = over + win_over
            line_ends.update(le_map)
            win_end = next_start
            if header_check is not None and win_end > 0:
                header_check(fd)
            origins = {}
            full_events = norm_fn(win_recs, win_over, origins)
            events = (full_events[:-prev_skip] if prev_skip < len(full_events) else []) if prev_skip > 0 else full_events
            if len(events) > tail_events or win_end == 0:
                break
            batch = min(batch * 2, 4096)
        live_cur = encode_fn(dict(base_cur, off=end_off)) if mode == 'tail' else ''
        base_cut = max(0, len(events) - tail_events)
        has_more = base_cut > 0 or win_end > 0
        kept = events[base_cut:]
        kept_keys = [(origins[id(ev)][0], base_cut + i) for i, ev in enumerate(kept)]
        if bg_fallbacks and base_cut > 0:
            min_key = kept_keys[0][0] if kept_keys else None
            max_key = origins[id(full_events[len(events)])][0] if len(events) < len(full_events) else None
            if prev_fb_max is not None and (max_key is None or prev_fb_max < max_key):
                max_key = prev_fb_max
            kept, kept_keys = insert_cut_bg_fallbacks(
                kept, kept_keys, {id(e) for e in events[:base_cut]}, bg_fallbacks,
                min_key=min_key, max_key=max_key, trailing_ref=lambda k: (k,),
            )
        mk_b = (lambda ci: encode_fn(_jsonl_before_payload(
            base_cur, line_ends, full_events, origins, kept_keys[ci][1],
        ))) if kept else None
        bc = mk_b(0) if (has_more and mk_b) else None
        if mode == 'before':
            # An older page ends before the newest record, so it names no running model. The cap counts only what is sent.
            envelope = {k: v for k, v in envelope.items() if k not in ('model', 'effort')}
        return _cap_chat_response(
            dict(envelope, cursor=live_cur, reset=reset, hasMore=has_more, beforeCursor=bc),
            kept, max_bytes=max_bytes, make_before=mk_b,
        )
    finally:
        os.close(fd)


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

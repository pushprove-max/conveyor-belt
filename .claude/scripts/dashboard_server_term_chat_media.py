# SPDX-License-Identifier: Apache-2.0
# Pure-stdlib transcript image descriptor extraction, streaming oversized-line image stripping,
# and ref-based single-image reader for dashboard_server_term_chat_norm.py (also bundled over SSH).
import base64
import binascii
import hashlib
import json
import os
import re

TERM_CHAT_MEDIA_MAX_BYTES = 25 * 1024 * 1024  # synced from dashboard_server_base.TERM_MEDIA_MAX_BYTES
TERM_CHAT_MEDIA_TYPES = frozenset({'image/png', 'image/jpeg', 'image/gif', 'image/webp'})
TERM_CHAT_MEDIA_REF_RE = re.compile(
    r'^(?:j:[0-9a-f]{8}:[0-9]{1,12}:(?:[ctoi]\.[0-9]{1,4}(?:\.[0-9]{1,4})?)'
    r'|o:[0-9a-f]{8}:[A-Za-z0-9_-]{1,128}:[0-9]{1,6}:(?:f|(?:a|m)\.[0-9]{1,4}))$'
)
_DATA_URI_RE = re.compile(r'^data:(image/(?:png|jpeg|jpg|gif|webp));base64,([\s\S]*)$', re.IGNORECASE)
_STRIP_SENTINEL_PREFIX = '__cv_b64__:'
_STRIP_SENTINEL_RE = re.compile(r'^__cv_b64__:([0-9]+):([0-2])$')
_B64_BYTES = frozenset(b'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=')
_WS_BYTES = frozenset(b' \t\r\n')
_DATA_URI_HEAD_RE = re.compile(rb'^data:(image/(?:png|jpeg|jpg|gif|webp));base64,', re.IGNORECASE)
_IMAGE_DIMS_LINE_RE = re.compile(r'^[ \t]*\[Image:[^\r\n\]]*\bMultiply coordinates by\b[^\r\n\]]*\][ \t]*$', re.IGNORECASE)
_IMAGE_MARKER_RE = re.compile(r'[ \t]*\[Image(?:\s*#|\s+)([1-9]\d*)\][ \t]*', re.IGNORECASE)
_IMG_PATH_RE = re.compile(r'^(?:/|~/)|\.(?:png|jpe?g|gif|webp|svg)$', re.IGNORECASE)
_STRIP_CHUNK = 64 * 1024
_READ_IMG_LINE_CAP = 96 * 1024 * 1024


def strip_image_dims_lines(text):
    """Omit standalone CLI image dimension notices containing 'Multiply coordinates by'."""
    if not isinstance(text, str) or 'multiply coordinates by' not in text.lower():
        return text
    lines = text.splitlines()
    kept = [ln for ln in lines if not _IMAGE_DIMS_LINE_RE.match(ln)]
    return text if len(kept) == len(lines) else re.sub(r'\n{3,}', '\n\n', '\n'.join(kept))


def strip_image_markers(text, image_count):
    """Remove Codex/OpenCode [Image #n] and [Image n] markers when image_count >= n."""
    if not isinstance(text, str) or not text or image_count <= 0 or '[image' not in text.lower():
        return text
    removed = False

    def _repl(m):
        nonlocal removed
        if int(m.group(1)) > image_count:
            return m.group(0)
        removed = True
        tok = m.group(0)
        return ' ' if tok[0] in ' \t' and tok[-1] in ' \t' else ''

    out = _IMAGE_MARKER_RE.sub(_repl, text)
    if not removed:
        return text
    return re.sub(r'\n{3,}', '\n\n', out).strip()


def image_path_obj(raw):
    """Validate and shape a local image path into {'path', 'name'}, or None if unsafe/invalid."""
    if not isinstance(raw, str):
        return None
    p = raw.strip()
    if not p or p.startswith('//') or '..' in p.split('/') or not _IMG_PATH_RE.search(p):
        return None
    if any(ord(c) < 0x20 or ord(c) == 0x7F for c in p):
        return None
    return {'path': p, 'name': os.path.basename(p) or p}


def _effective_max_bytes(max_bytes=None):
    if max_bytes is not None:
        return int(max_bytes)
    return TERM_CHAT_MEDIA_MAX_BYTES


def src_tag(source, file_id):
    """Short opaque 8-hex fingerprint tying a media ref to one transcript source and session/file id."""
    return hashlib.sha256(f'{source}:{file_id}'.encode()).hexdigest()[:8]


def _norm_mime(raw):
    if not isinstance(raw, str):
        return None
    low = raw.split(';', 1)[0].strip().lower()
    if low == 'image/jpg':
        low = 'image/jpeg'
    return low if low in TERM_CHAT_MEDIA_TYPES else None


def _parse_sentinel(val):
    if not isinstance(val, str) or not val.startswith(_STRIP_SENTINEL_PREFIX):
        return None
    m = _STRIP_SENTINEL_RE.fullmatch(val)
    if not m:
        return None
    return int(m.group(1)), int(m.group(2))


def _b64_size_from_str(raw):
    sen = _parse_sentinel(raw)
    if sen is not None:
        nonws, pad = sen
        return max(0, (nonws // 4) * 3 - pad), True
    if not isinstance(raw, str) or not raw:
        return 0, False
    compact = ''.join(raw.split())
    if not compact:
        return 0, False
    pad = 2 if compact.endswith('==') else (1 if compact.endswith('=') else 0)
    return max(0, (len(compact) // 4) * 3 - pad), False


def _parse_data_uri(raw):
    if not isinstance(raw, str):
        return None
    m = _DATA_URI_RE.fullmatch(raw.strip())
    if not m:
        return None
    mime = _norm_mime(m.group(1))
    if not mime:
        return None
    return mime, m.group(2)


def _decode_b64_strict(b64_text, max_bytes):
    if _parse_sentinel(b64_text) is not None:
        raise FileNotFoundError('image data unavailable')
    compact = ''.join(b64_text.split())
    if not compact:
        raise FileNotFoundError('image data is empty')
    pad = 2 if compact.endswith('==') else (1 if compact.endswith('=') else 0)
    est = max(0, (len(compact) // 4) * 3 - pad)
    if est > max_bytes:
        raise ValueError(f'Image is too large (max 25 MiB).|{est}')
    try:
        data = base64.b64decode(compact.encode('ascii'), validate=True)
    except (UnicodeEncodeError, binascii.Error, ValueError):
        raise FileNotFoundError('invalid image base64 data') from None
    if len(data) > max_bytes:
        raise ValueError(f'Image is too large (max 25 MiB).|{len(data)}')
    return data


def _block_image_info(block):
    """Return (mime, payload, name) if block is an allowed base64/data-URI image, else None."""
    if isinstance(block, str):
        parsed = _parse_data_uri(block)
        return (parsed[0], parsed[1], '') if parsed else None
    if not isinstance(block, dict):
        return None
    btype = block.get('type')
    name = block.get('name') or block.get('filename') or ''
    name = name if isinstance(name, str) else ''
    if btype == 'image':
        src = block.get('source')
        if isinstance(src, dict) and src.get('type') == 'base64':
            mime = _norm_mime(src.get('media_type'))
            data = src.get('data')
            if mime and isinstance(data, str) and data:
                return mime, data, name
        elif isinstance(src, dict) and isinstance(src.get('url'), str):
            parsed = _parse_data_uri(src['url'])
            if parsed:
                return parsed[0], parsed[1], name
    for key in ('inline_data', 'inlineData'):
        inner = block.get(key)
        if isinstance(inner, dict):
            mime = _norm_mime(inner.get('mime_type') or inner.get('mimeType'))
            data = inner.get('data')
            if mime and isinstance(data, str) and data:
                return mime, data, name
    if btype in ('input_image', 'image_url'):
        raw_url = block.get('image_url')
        if isinstance(raw_url, dict):
            raw_url = raw_url.get('url')
        if not isinstance(raw_url, str):
            raw_url = block.get('url') or block.get('data_url')
        if isinstance(raw_url, str):
            parsed = _parse_data_uri(raw_url)
            if parsed:
                return parsed[0], parsed[1], name
    if isinstance(block.get('url'), str):
        parsed = _parse_data_uri(block['url'])
        if parsed:
            return parsed[0], parsed[1], name
    mime = _norm_mime(block.get('mime') or block.get('media_type') or block.get('mimeType'))
    if mime and isinstance(block.get('data'), str) and block['data']:
        return mime, block['data'], name
    return None


def _make_desc(ref, mime, size, name='', max_bytes=None):
    lim = _effective_max_bytes(max_bytes)
    desc = {'ref': ref, 'mime': mime, 'size': size}
    if name:
        desc['name'] = os.path.basename(name) or name
    if size > lim:
        desc['tooLarge'] = True
    return desc


def _clear_block_payload(block):
    if not isinstance(block, dict):
        return
    src = block.get('source')
    if isinstance(src, dict) and isinstance(src.get('data'), str):
        src['data'] = ''
    if isinstance(src, dict) and isinstance(src.get('url'), str):
        src['url'] = ''
    for key in ('inline_data', 'inlineData'):
        inner = block.get(key)
        if isinstance(inner, dict) and isinstance(inner.get('data'), str):
            inner['data'] = ''
    for key in ('image_url', 'url', 'data_url', 'data'):
        val = block.get(key)
        if isinstance(val, str):
            block[key] = ''
        elif isinstance(val, dict) and isinstance(val.get('url'), str):
            val['url'] = ''


def _has_sentinel(obj):
    if isinstance(obj, str):
        return _STRIP_SENTINEL_PREFIX in obj
    if isinstance(obj, dict):
        return any(_has_sentinel(v) for v in obj.values())
    if isinstance(obj, list):
        return any(_has_sentinel(v) for v in obj)
    return False


def _image_desc_from_block(ref, block, *, max_bytes=None, consume=False):
    info = _block_image_info(block)
    if not info:
        return None
    mime, payload, name = info
    size, _ = _b64_size_from_str(payload)
    if consume:
        _clear_block_payload(block)
    return _make_desc(ref, mime, size, name, max_bytes=max_bytes)


def extract_tool_result_images(start, tag, outer_idx, content, *, max_bytes=None, consume=False):
    """Extract image descriptors from a tool_result content field (list or dict)."""
    out = []
    if isinstance(content, dict):
        desc = _image_desc_from_block(f'j:{tag}:{start}:t.{outer_idx}', content, max_bytes=max_bytes, consume=consume)
        if desc:
            out.append(desc)
        return out
    if isinstance(content, list):
        for sub_idx, item in enumerate(content):
            desc = _image_desc_from_block(
                f'j:{tag}:{start}:t.{outer_idx}.{sub_idx}', item, max_bytes=max_bytes, consume=consume,
            )
            if desc:
                out.append(desc)
    return out


def extract_content_image(start, tag, idx, block, *, prefix='c', max_bytes=None, consume=False):
    return _image_desc_from_block(f'j:{tag}:{start}:{prefix}.{idx}', block, max_bytes=max_bytes, consume=consume)


def extract_codex_output_images(start, tag, raw_out, *, max_bytes=None, consume=False):
    """Return (sanitized_text, images) for a Codex function_call_output/custom_tool_call_output payload."""
    images = []
    if isinstance(raw_out, list):
        text_parts = []
        for idx, item in enumerate(raw_out):
            desc = _image_desc_from_block(f'j:{tag}:{start}:o.{idx}', item, max_bytes=max_bytes, consume=consume)
            if desc:
                images.append(desc)
            elif isinstance(item, dict) and isinstance(item.get('text'), str):
                text_parts.append(item['text'])
            elif isinstance(item, str):
                text_parts.append(item)
            else:
                text_parts.append(json.dumps(item, ensure_ascii=False))
        return '\n'.join(text_parts), images
    if isinstance(raw_out, str):
        return raw_out, images
    if isinstance(raw_out, dict):
        desc = _image_desc_from_block(f'j:{tag}:{start}:o.0', raw_out, max_bytes=max_bytes, consume=consume)
        if desc:
            return '', [desc]
    return json.dumps(raw_out, ensure_ascii=False), images


def opencode_msg_b64(msg_id):
    return base64.urlsafe_b64encode(str(msg_id).encode('utf-8')).decode('ascii').rstrip('=')


def opencode_msg_from_b64(tok):
    pad = '=' * (-len(tok) % 4)
    try:
        return base64.urlsafe_b64decode(tok + pad).decode('utf-8')
    except (ValueError, UnicodeDecodeError):
        return None


def extract_opencode_part_images(tag, msg_id, ordinal, part_type, data, *, max_bytes=None):
    """Extract image descriptors from an OpenCode file/image part or tool state.attachments."""
    if not isinstance(data, dict):
        return []
    m_b64 = opencode_msg_b64(msg_id)
    out = []
    if part_type in ('file', 'image'):
        desc = _image_desc_from_block(f'o:{tag}:{m_b64}:{ordinal}:f', data, max_bytes=max_bytes)
        if desc:
            out.append(desc)
    elif part_type in ('tool', 'tool-invocation'):
        state = data.get('state') if isinstance(data.get('state'), dict) else {}
        atts = state.get('attachments')
        if isinstance(atts, list):
            for idx, item in enumerate(atts):
                desc = _image_desc_from_block(f'o:{tag}:{m_b64}:{ordinal}:a.{idx}', item, max_bytes=max_bytes)
                if desc:
                    out.append(desc)
    return out


def _record_has_real_stripped_images(stripped_bytes):
    try:
        rec = json.loads(stripped_bytes.decode('utf-8'))
    except (UnicodeDecodeError, ValueError):
        return False
    if not isinstance(rec, dict):
        return False
    found = 0
    # Consume placeholders across Claude, Codex, and Antigravity shapes.
    def _consume_list(items, prefix):
        nonlocal found
        if not isinstance(items, list):
            return
        for idx, item in enumerate(items):
            info = _block_image_info(item)
            if info:
                _, is_sen = _b64_size_from_str(info[1])
                if is_sen:
                    found += 1
                if isinstance(item, str):
                    items[idx] = ''
                else:
                    _clear_block_payload(item)
            elif prefix == 'c' and isinstance(item, dict) and item.get('type') == 'tool_result':
                inner = item.get('content')
                if isinstance(inner, dict):
                    info2 = _block_image_info(inner)
                    if info2:
                        _, is_sen = _b64_size_from_str(info2[1])
                        if is_sen:
                            found += 1
                        _clear_block_payload(inner)
                elif isinstance(inner, list):
                    for s_idx, sub in enumerate(inner):
                        info2 = _block_image_info(sub)
                        if info2:
                            _, is_sen = _b64_size_from_str(info2[1])
                            if is_sen:
                                found += 1
                            if isinstance(sub, str):
                                inner[s_idx] = ''
                            else:
                                _clear_block_payload(sub)

    msg = rec.get('message')
    if isinstance(msg, dict):
        _consume_list(msg.get('content'), 'c')
    _consume_list(rec.get('content'), 'c')
    att = rec.get('attachment')
    if isinstance(att, dict) and att.get('type') == 'queued_command':
        _consume_list(att.get('prompt'), 'c')
    payload = rec.get('payload')
    if isinstance(payload, dict):
        _consume_list(payload.get('content'), 'c')
        _consume_list(payload.get('output'), 'o')
        _consume_list(payload.get('images'), 'i')
        if isinstance(payload.get('output'), dict):
            _consume_list([payload['output']], 'o')
    ev_name = rec.get('event')
    data = rec[ev_name] if ev_name in ('step_update', 'result', 'init') and isinstance(rec.get(ev_name), dict) else rec
    if isinstance(data, dict):
        _consume_list(data.get('content'), 'c')
        if isinstance(data.get('content'), dict):
            _consume_list([data['content']], 'o')
        _consume_list(data.get('toolResponse'), 'o')
        if isinstance(data.get('toolResponse'), dict):
            _consume_list([data['toolResponse']], 'o')
        _consume_list(data.get('output'), 'o')
        if isinstance(data.get('output'), dict):
            _consume_list([data['output']], 'o')
        _consume_list(data.get('images'), 'i')
    return found > 0 and not _has_sentinel(rec)


def _strip_b64_byte_step(b, skip_esc, nonws, last2):
    if skip_esc:
        if b == ord('/'):
            return True, False, nonws + 1, (last2[1], b)
        if b in (ord('n'), ord('r'), ord('t')):
            return True, False, nonws, last2
        return False, False, nonws, last2
    if b == ord('\\'):
        return True, True, nonws, last2
    if b in _B64_BYTES:
        return True, False, nonws + 1, (last2[1], b)
    if b in _WS_BYTES:
        return True, False, nonws, last2
    return False, False, nonws, last2


def strip_oversized_image_data(fd, line_start, line_end, max_line_bytes):
    """Stream an oversized JSONL line, replacing image base64 payloads with compact length sentinels.
    Returns stripped bytes only when at least one real image block was stripped and no unknown sentinel
    remains, keeping output strictly <= max_line_bytes. Returns None otherwise (caller emits oversized)."""
    if line_end <= line_start:
        return None
    out = bytearray()
    in_str = False
    str_esc = False
    str_mode = None  # 'buf' | 'skip_uri' | 'skip_data'
    str_buf = bytearray()
    uri_prefix = b''
    pending_key = None
    last_str = None
    saw_colon = False
    skip_esc = False
    nonws = 0
    last2 = (0, 0)
    replaced = False

    def _pad(l2):
        if l2[1] == ord('='):
            return 2 if l2[0] == ord('=') else 1
        return 0

    def _emit_sentinel():
        nonlocal replaced
        replaced = True
        sen = f'{_STRIP_SENTINEL_PREFIX}{nonws}:{_pad(last2)}'.encode('ascii')
        out.extend(uri_prefix)
        out.extend(sen)
        out.append(ord('"'))

    os.lseek(fd, line_start, os.SEEK_SET)
    remaining = line_end - line_start
    while remaining > 0:
        chunk = os.read(fd, min(_STRIP_CHUNK, remaining))
        if not chunk:
            return None
        remaining -= len(chunk)
        for b in chunk:
            if not in_str:
                if b == ord('"'):
                    in_str = True
                    str_esc = False
                    str_mode = 'buf'
                    str_buf.clear()
                    uri_prefix = b''
                    out.append(b)
                else:
                    if b == ord(':'):
                        if last_str is not None:
                            pending_key = last_str
                        saw_colon = True
                    elif b in (ord(','), ord('{'), ord('['), ord('}'), ord(']')):
                        pending_key = None
                        last_str = None
                        saw_colon = False
                    elif b not in _WS_BYTES:
                        saw_colon = False
                    out.append(b)
                if len(out) > max_line_bytes:
                    return None
                continue

            if str_mode == 'skip_uri' or str_mode == 'skip_data':
                if not skip_esc and b == ord('"'):
                    _emit_sentinel()
                    in_str = False
                    str_mode = None
                    last_str = None
                    if len(out) > max_line_bytes:
                        return None
                    continue
                ok, skip_esc, nonws, last2 = _strip_b64_byte_step(b, skip_esc, nonws, last2)
                if not ok:
                    return None
                continue

            # Buffering start of string until we know whether to skip.
            if str_esc:
                str_buf.append(b)
                str_esc = False
                if len(str_buf) > max_line_bytes:
                    return None
                continue
            if b == ord('\\'):
                str_buf.append(b)
                str_esc = True
                continue
            if b == ord('"'):
                raw_s = bytes(str_buf)
                out.extend(raw_s)
                out.append(b)
                if len(out) > max_line_bytes:
                    return None
                try:
                    last_str = raw_s.decode('utf-8') if len(raw_s) <= 64 else None
                except UnicodeDecodeError:
                    last_str = None
                in_str = False
                str_mode = None
                continue
            str_buf.append(b)
            if len(str_buf) <= 64:
                m_uri = _DATA_URI_HEAD_RE.match(str_buf)
                if m_uri:
                    uri_prefix = bytes(m_uri.group(0))
                    str_mode = 'skip_uri'
                    skip_esc = False
                    nonws = 0
                    last2 = (0, 0)
                    str_buf.clear()
                    continue
            if pending_key == 'data' and saw_colon and len(str_buf) == 256:
                valid = True
                tmp_esc, tmp_nonws, tmp_last2 = False, 0, (0, 0)
                for sb in str_buf:
                    valid, tmp_esc, tmp_nonws, tmp_last2 = _strip_b64_byte_step(sb, tmp_esc, tmp_nonws, tmp_last2)
                    if not valid:
                        break
                if valid:
                    uri_prefix = b''
                    str_mode = 'skip_data'
                    skip_esc = tmp_esc
                    nonws = tmp_nonws
                    last2 = tmp_last2
                    str_buf.clear()
                    continue
            if len(str_buf) + len(out) > max_line_bytes:
                return None

    if in_str or not replaced:
        return None
    stripped = bytes(out)
    if not _record_has_real_stripped_images(stripped):
        return None
    return stripped


def _read_jsonl_line_at(fd, st, offset):
    if offset < 0 or offset >= st.st_size:
        raise FileNotFoundError('image reference out of range')
    if offset > 0:
        os.lseek(fd, offset - 1, os.SEEK_SET)
        if os.read(fd, 1) != b'\n':
            raise FileNotFoundError('image reference is not at a record boundary')
    os.lseek(fd, offset, os.SEEK_SET)
    chunks = []
    total = 0
    while total <= _READ_IMG_LINE_CAP:
        chunk = os.read(fd, min(_STRIP_CHUNK, _READ_IMG_LINE_CAP + 1 - total))
        if not chunk:
            break
        nl = chunk.find(b'\n')
        if nl != -1:
            chunks.append(chunk[:nl])
            return b''.join(chunks)
        chunks.append(chunk)
        total += len(chunk)
    raise ValueError('Image record is too large (max 25 MiB).')


def _select_jsonl_block(rec, source, sel):
    parts = sel.split('.')
    kind = parts[0]
    try:
        idxs = [int(p) for p in parts[1:]]
    except ValueError:
        return None
    if source == 'claude':
        if rec.get('type') == 'attachment':
            att = rec.get('attachment')
            content = att.get('prompt') if isinstance(att, dict) and att.get('type') == 'queued_command' else None
        else:
            msg = rec.get('message')
            content = msg.get('content') if isinstance(msg, dict) else rec.get('content')
        if not isinstance(content, list) or idxs[0] >= len(content):
            return None
        blk = content[idxs[0]]
        if kind == 'c' and len(idxs) == 1:
            return blk
        if kind == 't' and isinstance(blk, dict) and blk.get('type') == 'tool_result':
            inner = blk.get('content')
            if len(idxs) == 1 and isinstance(inner, dict):
                return inner
            if len(idxs) == 2 and isinstance(inner, list) and idxs[1] < len(inner):
                return inner[idxs[1]]
        return None
    if source == 'codex':
        payload = rec.get('payload')
        if not isinstance(payload, dict):
            return None
        if kind == 'c' and len(idxs) == 1:
            arr = payload.get('content')
            return arr[idxs[0]] if isinstance(arr, list) and idxs[0] < len(arr) else None
        if kind == 'o':
            out = payload.get('output')
            if len(idxs) == 1 and isinstance(out, list) and idxs[0] < len(out):
                return out[idxs[0]]
            if len(idxs) == 1 and idxs[0] == 0 and isinstance(out, dict):
                return out
            return None
        if kind == 'i' and len(idxs) == 1:
            arr = payload.get('images')
            return arr[idxs[0]] if isinstance(arr, list) and idxs[0] < len(arr) else None
        return None
    if source == 'antigravity':
        ev_name = rec.get('event')
        data = rec[ev_name] if ev_name in ('step_update', 'result', 'init') and isinstance(rec.get(ev_name), dict) else rec
        if not isinstance(data, dict):
            return None
        if kind == 'c' and len(idxs) == 1:
            arr = data.get('content')
            return arr[idxs[0]] if isinstance(arr, list) and idxs[0] < len(arr) else None
        if kind == 't':
            arr = data.get('content')
            if not isinstance(arr, list) or idxs[0] >= len(arr):
                return None
            blk = arr[idxs[0]]
            if isinstance(blk, dict) and blk.get('type') == 'tool_result':
                inner = blk.get('content')
                if len(idxs) == 1 and isinstance(inner, dict):
                    return inner
                if len(idxs) == 2 and isinstance(inner, list) and idxs[1] < len(inner):
                    return inner[idxs[1]]
            return None
        if kind == 'o' and len(idxs) == 1:
            raw_out = data.get('toolResponse', data.get('output', data.get('content')))
            if isinstance(raw_out, list) and idxs[0] < len(raw_out):
                return raw_out[idxs[0]]
            if idxs[0] == 0 and isinstance(raw_out, dict):
                return raw_out
            return None
        if kind == 'i' and len(idxs) == 1:
            arr = data.get('images')
            return arr[idxs[0]] if isinstance(arr, list) and idxs[0] < len(arr) else None
        return None
    return None


def read_jsonl_image_by_ref(fd, st, source, file_id, ref, max_bytes=None):
    """Validate ref against source/file_id, read the target JSONL record, and decode image bytes."""
    if not isinstance(ref, str) or not TERM_CHAT_MEDIA_REF_RE.fullmatch(ref):
        raise FileNotFoundError('invalid image reference')
    parts = ref.split(':', 3)
    if len(parts) != 4 or parts[0] != 'j':
        raise FileNotFoundError('invalid image reference')
    if parts[1] != src_tag(source, file_id):
        raise FileNotFoundError('image reference does not match this session')
    offset = int(parts[2])
    sel = parts[3]
    raw = _read_jsonl_line_at(fd, st, offset)
    try:
        rec = json.loads(raw.decode('utf-8'))
    except (UnicodeDecodeError, ValueError):
        raise FileNotFoundError('invalid transcript record') from None
    if not isinstance(rec, dict):
        raise FileNotFoundError('invalid transcript record')
    block = _select_jsonl_block(rec, source, sel)
    info = _block_image_info(block)
    if info is None:
        raise FileNotFoundError('referenced block is not a supported image')
    mime, b64_text, _ = info
    return mime, _decode_b64_strict(b64_text, _effective_max_bytes(max_bytes))


def read_opencode_image_by_ref(db, session_id, file_id, ref, max_bytes=None):
    """Validate ref against OpenCode session_id/file_id and decode image bytes from session_message or session_part."""
    if not isinstance(ref, str) or not TERM_CHAT_MEDIA_REF_RE.fullmatch(ref):
        raise FileNotFoundError('invalid image reference')
    parts = ref.split(':', 4)
    if len(parts) != 5 or parts[0] != 'o':
        raise FileNotFoundError('invalid image reference')
    if parts[1] != src_tag('opencode', file_id):
        raise FileNotFoundError('image reference does not match this session')
    msg_id = opencode_msg_from_b64(parts[2])
    if msg_id is None:
        raise FileNotFoundError('invalid image reference')
    ordinal = int(parts[3])
    sel = parts[4]
    if sel.startswith('m.'):
        try:
            idx = int(sel[2:])
        except ValueError:
            raise FileNotFoundError('invalid image reference') from None
        has_msg_data = any(col[1] == 'data' for col in db.execute('PRAGMA table_info(session_message)').fetchall())
        if not has_msg_data:
            raise FileNotFoundError('image reference not found')
        row = db.execute(
            'SELECT m.data FROM session_message m WHERE m.session_id = ? AND m.id = ?',
            (session_id, msg_id),
        ).fetchone()
        if not row:
            raise FileNotFoundError('image reference not found')
        try:
            data = json.loads(row[0]) if isinstance(row[0], str) else row[0]
        except ValueError:
            raise FileNotFoundError('invalid image message data') from None
        files = data.get('files') if isinstance(data, dict) else None
        block = files[idx] if isinstance(files, list) and 0 <= idx < len(files) else None
    else:
        row = db.execute(
            'SELECT p.type, p.data FROM session_part p '
            'WHERE p.session_id = ? AND p.message_id = ? AND p.ordinal = ?',
            (session_id, msg_id, ordinal),
        ).fetchone()
        if not row:
            raise FileNotFoundError('image reference not found')
        part_type, raw_data = row
        try:
            data = json.loads(raw_data) if isinstance(raw_data, str) else raw_data
        except ValueError:
            raise FileNotFoundError('invalid image part data') from None
        if not isinstance(data, dict):
            raise FileNotFoundError('invalid image part data')
        block = None
        if sel == 'f' and part_type in ('file', 'image'):
            block = data
        elif sel.startswith('a.') and part_type in ('tool', 'tool-invocation'):
            try:
                idx = int(sel[2:])
            except ValueError:
                raise FileNotFoundError('invalid image reference') from None
            state = data.get('state') if isinstance(data.get('state'), dict) else {}
            atts = state.get('attachments')
            if isinstance(atts, list) and 0 <= idx < len(atts):
                block = atts[idx]
    info = _block_image_info(block)
    if info is None:
        raise FileNotFoundError('referenced block is not a supported image')
    mime, b64_text, _ = info
    return mime, _decode_b64_strict(b64_text, _effective_max_bytes(max_bytes))

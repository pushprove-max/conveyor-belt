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
import stat
import sys
import time
from contextlib import closing
from pathlib import Path

if 'dashboard_server_term_chat_msg' not in sys.modules and '__file__' in globals():
    _norm_dir = os.path.dirname(os.path.abspath(__file__))
    if _norm_dir not in sys.path:
        sys.path.insert(0, _norm_dir)
if 'pylib.agymodel' not in sys.modules and '__file__' in globals():
    _conveyor_dir = os.path.join(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))), 'conveyor')
    if _conveyor_dir not in sys.path:
        sys.path.insert(0, _conveyor_dir)
from dashboard_server_term_chat_agy import (
    _agy_context_from_history,
    _normalize_antigravity,
)
from dashboard_server_term_chat_claude import (
    _claude_context_from_history,
    _normalize_claude,
)
from dashboard_server_term_chat_codex import (
    _codex_context_from_history,
    _normalize_codex,
    codex_question_visible,
    open_codex_question,
)
from dashboard_server_term_chat_media import (
    TERM_CHAT_MEDIA_MAX_BYTES,
    read_jsonl_image_by_ref,
    read_opencode_image_by_ref,
    strip_oversized_image_data,
)
from dashboard_server_term_chat_meta import (
    TERM_CHAT_CLIS,
    _parse_pane_meta,
    _resolve_chat_source,
)
from dashboard_server_term_chat_msg import (
    TERM_CHAT_MAX_BYTES,
    _before_cutoff,
    _cap_chat_response,
    _default_agy_roots,
    _find_agy_transcript,
    _find_codex_rollout,
    _first_in_roots,
    _mark_new_origins,
    _merge_tool_event,
    _path_under_roots,
    _read_jsonl_forward,
    _read_jsonl_lines_before,
    _safe_session_id,
    _scan_jsonl_complete_eof,
    _touch_origin,
    _valid_file_cursor,
    open_validated_regular,
)
from dashboard_server_term_chat_opencode import (
    _connect_opencode_db,
    _nonneg_int,
    _normalize_opencode_row,  # noqa: F401
    _opencode_running,
    _read_opencode_page,
    _running_entry,
    _usage_entry,
)
from dashboard_server_term_chat_step import _iso_sec, _iso_ts, step_kind_and_label
from dashboard_server_term_chat_tasks import (
    CHILD_DONE_SEP,
    _jsonl_chat_page,
    background_counts,
    chat_envelope,
    read_jobs,
    read_tasks,
)
from pylib.agymodel import EFFORT_SUFFIX

TERM_CHAT_MAX_LINE_BYTES = 1 * 1024 * 1024
TERM_CHAT_TAIL_EVENTS = 200
TERM_CHAT_TAIL_SEEK_BYTES = 512 * 1024
TERM_CHAT_HEAD_BYTES = 256
TERM_CHAT_OPENCODE_OVERLAP_MS = 1000
TERM_CHAT_CURSOR_RE = re.compile(r'^[A-Za-z0-9._:=-]{1,512}$')
TERM_CHAT_PANE_FMT = (
    '#{pane_id}\t#{@conveyor_kind}\t#{@conveyor_repo}\t#{@conveyor_cli}\t'
    '#{@conveyor_agent_session}\t#{@conveyor_agent_transcript}\t'
    '#{@conveyor_foreman_dir}\t#{@conveyor_foreman_cli}\t#{@conveyor_foreman_session}\t'
    '#{pane_current_path}\t#{pane_dead}'
)


_CLAUDE_DATE_SUFFIX_RE = re.compile(r'-\d{8}$')
_CLAUDE_USAGE_KEYS = ('input_tokens', 'cache_creation_input_tokens', 'cache_read_input_tokens')
_CLAUDE_MODEL_CATALOG_CACHE = {}
# Session id -> [the Codex Foreman rollout's [inode, size, mtime], the running model and effort found in it]. A build
# host reads each page in a new process, so the Board keeps its entry and sends it along (term_host_capture_chat()).
_CODEX_FOREMAN_RUNNING = {}


def _claude_config_dir(claude_config_dir=None):
    if claude_config_dir:
        return os.path.abspath(os.path.expanduser(claude_config_dir))
    env = os.environ.get('CLAUDE_CONFIG_DIR')
    if env:
        return os.path.abspath(os.path.expanduser(env))
    return os.path.join(os.path.expanduser('~'), '.claude')


def _read_claude_model_catalog(claude_config_dir=None):
    cat_dir = os.path.join(_claude_config_dir(claude_config_dir), 'cache', 'model-catalog')
    newest = None
    try:
        paths = glob.glob(os.path.join(glob.escape(cat_dir), '*-cc.json'))
    except OSError:
        paths = []
    for path in paths:
        try:
            st = os.stat(path)
        except OSError:
            continue
        if not stat.S_ISREG(st.st_mode):
            continue
        key = (st.st_mtime_ns, path)
        if newest is None or key > newest[0]:
            newest = (key, (path, st.st_mtime_ns, st.st_size, st.st_ino))
    if newest is None:
        _CLAUDE_MODEL_CATALOG_CACHE.pop(cat_dir, None)
        return {}
    sig = newest[1]
    cached = _CLAUDE_MODEL_CATALOG_CACHE.get(cat_dir)
    if cached is not None and cached[0] == sig:
        return cached[1]
    models_map = {}
    try:
        with open(sig[0], 'r', encoding='utf-8') as f:
            data = json.load(f)
        catalog = data.get('catalog') if isinstance(data, dict) else None
        config = catalog.get('config') if isinstance(catalog, dict) else None
        models = config.get('models') if isinstance(config, dict) else None
        if isinstance(models, list):
            for entry in models:
                if not isinstance(entry, dict):
                    continue
                mid = entry.get('id')
                rt = entry.get('runtime')
                if not isinstance(mid, str) or not isinstance(rt, dict):
                    continue
                lim = rt.get('max_input_tokens')
                mid_norm = mid.strip().lower()
                if mid_norm and type(lim) is int and lim > 0:
                    models_map[mid_norm] = lim
    except (OSError, UnicodeDecodeError, ValueError):
        models_map = {}
    _CLAUDE_MODEL_CATALOG_CACHE[cat_dir] = (sig, models_map)
    return models_map


def _claude_context_limit(model, *, claude_config_dir=None):
    if not isinstance(model, str):
        return None
    ml = model.strip().lower()
    if not ml:
        return None
    if ml.endswith('[1m]'):
        return 1_000_000
    catalog = _read_claude_model_catalog(claude_config_dir)
    if not catalog:
        return None
    if ml in catalog:
        return catalog[ml]
    base = _CLAUDE_DATE_SUFFIX_RE.sub('', ml)
    if base != ml and base in catalog:
        return catalog[base]
    return None


def _claude_usage_from_record(rec, *, claude_config_dir=None):
    if rec.get('type') != 'assistant':
        return None
    msg = rec.get('message')
    if not isinstance(msg, dict):
        return None
    model = msg.get('model')
    if isinstance(model, str) and model.strip().lower() == '<synthetic>':
        return None
    usage = msg.get('usage')
    if not isinstance(usage, dict):
        return None
    total = 0
    seen = False
    for key in _CLAUDE_USAGE_KEYS:
        if key not in usage:
            continue
        val = _nonneg_int(usage[key])
        if val is None:
            return None
        total += val
        seen = True
    if not seen or total <= 0:
        return None
    return _usage_entry(total, _claude_context_limit(model, claude_config_dir=claude_config_dir))


def _claude_running_from_record(rec):
    """The model that wrote this answer of the session itself, with its effort when the record has one."""
    msg = rec.get('message')
    if rec.get('type') != 'assistant' or rec.get('isSidechain') is True or not isinstance(msg, dict):
        return None
    model = msg.get('model')
    if isinstance(model, str) and model.strip().lower() == '<synthetic>':
        return None
    return _running_entry(model, rec.get('effort'), rec.get('perTurnEffort'))


def _codex_running_from_record(rec):
    payload = rec.get('payload')
    if rec.get('type') != 'turn_context' or not isinstance(payload, dict):
        return None
    return _running_entry(payload.get('model'), payload.get('effort'), payload.get('reasoning_effort'))


def _agy_running_from_record(rec):
    model = rec.get('model')
    match = EFFORT_SUFFIX.match(model.strip()) if isinstance(model, str) else None
    return _running_entry(match.string[:match.start(1) - 1], match.group(1)) if match else _running_entry(model)


def _codex_usage_from_record(rec):
    if rec.get('type') != 'event_msg':
        return None
    payload = rec.get('payload')
    if not isinstance(payload, dict) or payload.get('type') != 'token_count':
        return None
    info = payload.get('info')
    if not isinstance(info, dict):
        return None
    last = info.get('last_token_usage')
    if not isinstance(last, dict):
        return None
    inp = None
    if 'input_tokens' in last:
        inp = _nonneg_int(last['input_tokens'])
        if inp is None:
            return None
    if inp is not None and inp > 0:
        tokens = inp
    elif 'total_tokens' in last:
        tot = _nonneg_int(last['total_tokens'])
        if tot is None or tot <= 0:
            return None
        tokens = tot
    else:
        return None
    win = info.get('model_context_window')
    limit = win if type(win) is int and win > 0 else None
    return _usage_entry(tokens, limit)


def _latest_usage(records, extract_fn):
    latest = None
    for _, raw in records:
        try:
            rec = json.loads(raw.decode('utf-8'))
        except (UnicodeDecodeError, ValueError):
            continue
        if not isinstance(rec, dict):
            continue
        found = extract_fn(rec)
        if found is not None:
            latest = found
    return latest


def _set_running(envelope, records, extract_fn):
    for key in ('model', 'effort'):
        envelope.pop(key, None)
    envelope.update(_latest_usage(records, extract_fn) or {})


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
    """Verify line 1 session_meta.payload.id when tail seeking skips the start of a Codex rollout, and return the
    payload, or None when line 1 is no complete session_meta."""
    if not expected_sid:
        return None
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
        return None
    try:
        meta = json.loads(buf.decode('utf-8'))
    except (UnicodeDecodeError, ValueError):
        return None
    payload = meta.get('payload') if isinstance(meta, dict) and meta.get('type') == 'session_meta' else None
    if not isinstance(payload, dict):
        return None
    if payload.get('id') and payload['id'] != expected_sid:
        raise ValueError('codex rollout session id mismatch')
    return payload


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


def _read_opencode(db_path, allowed_roots, session_id, cursor_tok, tail, *, max_media_bytes=None):
    res = _read_opencode_page(
        db_path, allowed_roots, session_id, {}, cursor_tok, tail, None,
        decode_cursor_fn=_decode_cursor, encode_cursor_fn=_encode_cursor,
        overlap_ms=TERM_CHAT_OPENCODE_OVERLAP_MS, tail_events=TERM_CHAT_TAIL_EVENTS,
        max_bytes=1 << 60, max_media_bytes=max_media_bytes,
    )
    return res['events'], res['cursor'], res['reset']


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


def _foreman_mark(meta):
    return meta.get('foremanSession') or meta.get('agentSessionId')


def _foreman_native_id(foreman_dir, allowed_roots, meta, cli):
    """The CLI's conversation that client.json names for the mark of this pane, and when the file was saved. The
    conversation is None before its first step ends, and both are None when the file is not of this pane."""
    path = os.path.join(foreman_dir, 'client.json')
    try:
        fd, st = open_validated_regular(path, allowed_roots)
    except FileNotFoundError:
        return None, None
    with os.fdopen(fd, 'rb') as f:
        try:
            client = json.loads(f.read().decode('utf-8'))
        except ValueError as exc:
            raise ValueError(f'cannot read the Foreman conversation from {path}: {exc}') from exc
    mark = _foreman_mark(meta)
    if not isinstance(client, dict) or not mark or (client.get('mark'), client.get('cli')) != (mark, cli):
        return None, None
    native = client.get('nativeId')
    if native is None:
        return None, st.st_mtime
    return (native, st.st_mtime) if _safe_session_id(native) else (None, None)


def _codex_running_before(fd, end_off, floor):
    """Search back from end_off for the newest turn_context, and no further than the line that holds floor."""
    batch = TERM_CHAT_TAIL_EVENTS
    while end_off > floor:
        records, _, _, end_off = _read_jsonl_lines_before(
            fd, end_off, batch, TERM_CHAT_MAX_LINE_BYTES, strip_oversized_image_data)
        found = _latest_usage(records, _codex_running_from_record)
        if found is not None:
            return found
        batch = min(batch * 2, 4096)
    return None


def _cursor_run(cur):
    """The [inode, size, mtime] of the Codex rollout that a Foreman cursor carries, or None."""
    run = cur.get('run')
    return run if isinstance(run, list) and len(run) == 3 and all(type(n) is int and n >= 0 for n in run) else None


def remember_codex_running(session_id, page, *, opened):
    """Keep what a build host's page found in the rollout, for the next page's read. `opened`: it had no cursor."""
    run = _cursor_run(_decode_cursor(page.get('cursor')) or {})
    if run is not None and (opened or 'model' in page):
        _CODEX_FOREMAN_RUNNING[session_id] = [run, {k: page[k] for k in ('model', 'effort') if k in page}]


def codex_running_entry(session_id):
    return _CODEX_FOREMAN_RUNNING.get(session_id)


def _refused_mark(sids):
    """The count and digest of the newest rollouts, all refused: a cursor has no room for every ID
    (TERM_CHAT_CURSOR_RE)."""
    return [len(sids), hashlib.sha256('\n'.join(sids).encode('utf-8')).hexdigest()[:16]]


def _codex_foreman_rollout(paths, allowed_roots, mark, saved, accepted, refused):
    """While the first step still runs: the newest rollout of the Foreman `mark`, or None, and the _refused_mark() of the
    newer ones, which are not its own.

    The start time alone is no proof: a Foreman that lost the role can start Codex after client.json was `saved`. So the
    step's folder, which Codex records, must have the mark in its name (_run() in conveyor/pylib/foreman/step.py).
    The first line of a rollout never changes, so a refusal is final. A rollout is not opened again while `accepted`, the
    [inode, size, mtime] of those found to be its own, has it, or while `refused`, the mark from the page's cursor, is
    still that of the newest ones."""
    live = []
    for path in sorted(paths, reverse=True):
        st = os.stat(path, follow_symlinks=False)
        if st.st_mtime >= saved:
            live.append((path, Path(path).stem[-36:], [st.st_ino, st.st_size, st.st_mtime_ns]))
    sids = [sid for _, sid, _ in live]
    known = refused[0] if refused and _refused_mark(sids[:refused[0]]) == refused else 0
    found, others = None, known
    for i, (path, sid, sig) in enumerate(live[known:], known):
        if sig in accepted:
            found = path
            break
        fd, _ = open_validated_regular(path, allowed_roots)
        try:
            head = _check_codex_session_meta(fd, sid)
        finally:
            os.close(fd)
        if head is None:  # Codex still writes the first line: the next poll reads it.
            continue
        started, cwd = _iso_sec(head.get('timestamp')), head.get('cwd')
        if (started is not None and started >= saved and isinstance(cwd, str)
                and os.path.basename(cwd).startswith(f'{mark}.')):
            found = path
            break
        if others == i:  # none before it is unread
            others = i + 1
    return found, _refused_mark(sids[:others])


def _codex_foreman_running(path, allowed_roots, session_id, seen):
    """Return the rollout's [inode, size, mtime] and its running model and effort, {} when `seen`, that list from the
    page's cursor, has no news."""
    st = os.stat(path, follow_symlinks=False)
    sig = [st.st_ino, st.st_size, st.st_mtime_ns]
    if sig == seen:
        return sig, {}
    c_sig, c_running = _CODEX_FOREMAN_RUNNING.get(session_id, (None, None))
    if c_sig == sig:
        return sig, c_running
    cached = c_sig is not None and c_sig[0] == sig[0]
    fd, st = open_validated_regular(path, allowed_roots)
    try:
        sig = [st.st_ino, st.st_size, st.st_mtime_ns]
        _check_codex_session_meta(fd, Path(path).stem[-36:])
        read = c_sig if cached else seen
        floor = read[1] if read and read[0] == sig[0] and read[1] < sig[1] else 0
        found = _codex_running_before(fd, _scan_jsonl_complete_eof(fd, st.st_size), floor)
    finally:
        os.close(fd)
    if found is None and floor:
        if not cached:
            return sig, {}
        found = c_running
    running = found or {}
    _CODEX_FOREMAN_RUNNING[session_id] = [sig, running]
    return sig, running


def _read_codex_question(path, roots, sid, envelope):
    fd, st = open_validated_regular(path, roots)
    try:
        _check_codex_session_meta(fd, sid)
        def read_before(end, count):
            return _read_jsonl_lines_before(fd, end, count, TERM_CHAT_MAX_LINE_BYTES, strip_oversized_image_data)
        call = open_codex_question(read_before, _scan_jsonl_complete_eof(fd, st.st_size))
        if call:
            envelope['codexQuestion'] = call
    finally:
        os.close(fd)


def _foreman_running(foreman_dir, allowed_roots, meta, session_id, cur, envelope):
    """Return what the next cursor must carry, and the running model and effort. `cur` is the page's own cursor."""
    cli = meta['foremanCli'] if meta.get('foremanCli') in TERM_CHAT_CLIS else meta.get('cli')
    if cli not in ('codex', 'opencode'):
        return {}, {}
    native, saved = _foreman_native_id(foreman_dir, allowed_roots, meta, cli)
    if cli == 'codex' and saved is not None:
        name = f'rollout-*-{glob.escape(native)}.jsonl' if native else 'rollout-*.jsonl'
        paths = [str(p) for p in Path(foreman_dir, 'clients/codex/.codex/sessions').glob(f'*/*/*/{name}')]
        seen, live = _cursor_run(cur), {}
        if native:
            path = max(paths, default=None)
        else:
            other = cur.get('other')
            refused = other if isinstance(other, list) and len(other) == 2 and type(other[0]) is int and other[0] > 0 else None
            accepted = [s for s in (seen, _CODEX_FOREMAN_RUNNING.get(session_id, (None,))[0]) if s]
            path, others = _codex_foreman_rollout(paths, allowed_roots, _foreman_mark(meta), saved, accepted, refused)
            if others[0]:
                live['other'] = others
        if path is None:
            return live, {}
        if meta.get('questionVisible'):
            _read_codex_question(path, allowed_roots, Path(path).stem[-36:], envelope)
        live['run'], running = _codex_foreman_running(path, allowed_roots, session_id, seen)
        read_tasks(path, allowed_roots, cli, TERM_CHAT_MAX_LINE_BYTES, strip_oversized_image_data).apply(envelope, [])
        return live, running
    if native is None:
        return {}, {}
    db_path = os.path.join(foreman_dir, 'clients/opencode/data/opencode/opencode.db')
    try:
        fd, _ = open_validated_regular(db_path, allowed_roots)
    except FileNotFoundError:
        return {}, {}
    os.close(fd)
    with closing(_connect_opencode_db(db_path)) as db:
        read_jobs(db, native).apply(envelope, [])
        return {}, _opencode_running(db, native) or {}


def _read_foreman_page(foreman_dir, allowed_roots, envelope, cursor_tok, tail, before_tok, *,
                       max_bytes=TERM_CHAT_MAX_BYTES, running_fn=None):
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
    live, seen = {'v': 1, 's': 'foreman', 'id': fdir_id, 'seq': max_seq}, {}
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
            since_seq, seen = cur['seq'], cur
        else:
            reset = True
    if running_fn is not None and before_seq is None:
        carried, running = running_fn(seen)
        envelope = dict(envelope, **running)
        live.update(carried)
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
            sk, lbl = step_kind_and_label('read', out if isinstance(out, dict) else data)
            events.append({'id': f'fm:{seq}', 'kind': 'tool', 'rev': 1, 'role': 'assistant', 'callId': str(seq),
                           'tool': 'read', 'stepKind': sk, 'label': lbl, 'input': out, 'output': str(text),
                           'isError': False, 'status': 'ok', 'text': str(text), **base})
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
        live_cur = _encode_cursor(live)
        return _cap_chat_response(dict(envelope, cursor=live_cur, reset=False), events, max_bytes=max_bytes)
    live_cur = '' if before_seq is not None else _encode_cursor(live)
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


def _resolve_transcript_target(source, meta, *, claude_roots=None, codex_root=None, opencode_root=None,
                               agy_roots=None, claude_candidates_fn=None, codex_find_fn=None):
    home, agent_sid = os.path.expanduser('~'), meta.get('agentSessionId')
    if source == 'claude':
        roots = list(claude_roots) if claude_roots is not None else [
            os.path.join(_claude_config_dir(), 'projects')]
        tpath = meta.get('transcriptPath')
        if tpath and not _path_under_roots(tpath, roots):
            tpath = None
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
        roots = [str(croot / 'sessions')]
        tpath = meta.get('transcriptPath')
        if tpath and not _path_under_roots(tpath, roots):
            tpath = None
        if not tpath:
            tpath = codex_find_fn(croot, agent_sid) if codex_find_fn else _find_codex_rollout(croot, agent_sid)
        if not tpath:
            raise FileNotFoundError('Codex rollout transcript not found')
        return tpath, roots, agent_sid or tpath
    if source == 'opencode':
        if not agent_sid:
            raise FileNotFoundError('missing OpenCode session id')
        oroot = Path(opencode_root) if opencode_root is not None else Path(os.environ.get('XDG_DATA_HOME') or os.path.join(home, '.local/share')) / 'opencode'
        return str(oroot / 'opencode.db'), [str(oroot)], agent_sid
    if source == 'antigravity':
        roots = list(agy_roots) if agy_roots is not None else _default_agy_roots(home, time.time())
        tpath = meta.get('transcriptPath')
        if tpath and not _path_under_roots(tpath, roots):
            tpath = None
        if not tpath:
            if agent_sid and not _safe_session_id(agent_sid):
                raise ValueError('invalid transcript path')
            tpath = _find_agy_transcript(roots, agent_sid)
        if not tpath:
            raise FileNotFoundError('Antigravity transcript not found')
        return tpath, roots, agent_sid or tpath
    return None, [], None


def read_chat_from_meta(session_id, meta, *, cursor=None, tail=False, before=None,
                        claude_roots=None, claude_config_dir=None, codex_root=None, opencode_root=None,
                        agy_roots=None, foreman_roots=None, claude_candidates_fn=None,
                        codex_find_fn=None, max_bytes=TERM_CHAT_MAX_BYTES, max_media_bytes=None,
                        child_done_in=None, child_done_out=None):
    """Read and normalize one session's transcript from validated pane metadata."""
    source = _resolve_chat_source(meta)
    if source is None:
        raise ValueError('chat transcript is not supported for this session')
    agent_sid = meta.get('agentSessionId')
    envelope = chat_envelope(session_id, meta, source)
    if source in ('claude', 'codex', 'opencode', 'antigravity'):
        tpath, roots, file_id = _resolve_transcript_target(
            source, meta, claude_roots=claude_roots, codex_root=codex_root, opencode_root=opencode_root,
            agy_roots=agy_roots, claude_candidates_fn=claude_candidates_fn, codex_find_fn=codex_find_fn,
        )
    jp_kw = {'max_bytes': max_bytes, 'max_line_bytes': TERM_CHAT_MAX_LINE_BYTES,
             'head_bytes': TERM_CHAT_HEAD_BYTES, 'tail_events': TERM_CHAT_TAIL_EVENTS,
             'strip_fn': strip_oversized_image_data, 'encode_fn': _encode_cursor,
             'decode_fn': _decode_cursor, 'head_hash_fn': _read_head_hash}
    session_repo = meta.get('repo') or None
    if source == 'claude':
        cl_state = {'bg': {}, 'stopped': set(), 'inc': False, 'fallbacks': []}
        def _cl_ctx(read_before, end_off, records):
            cl_state['inc'] = True
            cl_state['bg'], cl_state['stopped'] = _claude_context_from_history(read_before, end_off, records)
        def _cl_norm(r, o, orig):
            cl_state['fallbacks'].clear()
            if before is None:
                envelope.pop('usage', None)
                found = _latest_usage(r, lambda rec: _claude_usage_from_record(rec, claude_config_dir=claude_config_dir))
                if found is not None:
                    envelope['usage'] = found
            _set_running(envelope, r, _claude_running_from_record)
            return _normalize_claude(r, o, file_id=file_id, max_media_bytes=max_media_bytes, origins=orig,
                                     bg_tasks_in=cl_state['bg'], stopped_tasks_in=cl_state['stopped'],
                                     session_repo=session_repo, allow_bg_update=cl_state['inc'],
                                     bg_fallbacks=cl_state['fallbacks'])
        return _jsonl_chat_page(
            tpath, roots, 'claude', file_id, envelope, _cl_norm,
            cursor, tail, before, **jp_kw, context_fn=_cl_ctx, bg_fallbacks=cl_state['fallbacks'],
        )
    if source == 'codex':
        if meta.get('questionVisible'):
            _read_codex_question(tpath, roots, agent_sid, envelope)
        cx_state = {'exec_ids': set(), 'last_exec': None, 'waits': {}, 'bg': {}, 'stopped': set(), 'inc': False, 'fallbacks': []}
        def _cx_ctx(read_before, end_off, records):
            cx_state['inc'] = True
            (cx_state['exec_ids'], cx_state['last_exec'], cx_state['waits'],
             cx_state['bg'], cx_state['stopped']) = _codex_context_from_history(read_before, end_off, records)
        def _cx_norm(r, o, orig):
            cx_state['fallbacks'].clear()
            if before is None:
                envelope.pop('usage', None)
                found = _latest_usage(r, _codex_usage_from_record)
                if found is not None:
                    envelope['usage'] = found
            _set_running(envelope, r, _codex_running_from_record)
            return _normalize_codex(r, o, expected_sid=agent_sid, file_id=file_id,
                                    max_media_bytes=max_media_bytes, origins=orig,
                                    exec_ids_in=cx_state['exec_ids'],
                                    last_exec_in=cx_state['last_exec'],
                                    wait_targets_in=cx_state['waits'],
                                    bg_tasks_in=cx_state['bg'],
                                    stopped_tasks_in=cx_state['stopped'],
                                    session_repo=session_repo, allow_bg_update=cx_state['inc'],
                                    bg_fallbacks=cx_state['fallbacks'])
        return _jsonl_chat_page(
            tpath, roots, 'codex', file_id, envelope, _cx_norm,
            cursor, tail, before, **jp_kw,
            header_check=(lambda fd: _check_codex_session_meta(fd, agent_sid)) if agent_sid else None,
            context_fn=_cx_ctx, bg_fallbacks=cx_state['fallbacks'],
        )
    if source == 'opencode':
        return _read_opencode_page(
            tpath, roots, agent_sid, envelope, cursor, tail, before,
            decode_cursor_fn=_decode_cursor, encode_cursor_fn=_encode_cursor,
            overlap_ms=TERM_CHAT_OPENCODE_OVERLAP_MS, tail_events=TERM_CHAT_TAIL_EVENTS,
            max_bytes=max_bytes, max_media_bytes=max_media_bytes, session_repo=session_repo,
        )
    if source == 'antigravity':
        agy_state = {'in': [], 'bg': {}, 'stopped': set(), 'inc': False, 'fallbacks': []}
        def _agy_ctx(read_before, end_off, records):
            agy_state['inc'] = True
            agy_state['in'], agy_state['bg'], agy_state['stopped'] = _agy_context_from_history(read_before, end_off, records)
        def _agy_norm(r, o, orig):
            agy_state['fallbacks'].clear()
            _set_running(envelope, r, _agy_running_from_record)
            return _normalize_antigravity(
                r, o, file_id=file_id, max_media_bytes=max_media_bytes, origins=orig,
                pending_in=agy_state['in'], bg_tasks_in=agy_state['bg'],
                stopped_tasks_in=agy_state['stopped'], session_repo=session_repo,
                allow_bg_update=agy_state['inc'], bg_fallbacks=agy_state['fallbacks'],
            )
        return _jsonl_chat_page(
            tpath, roots, 'antigravity', file_id, envelope, _agy_norm,
            cursor, tail, before, **jp_kw, context_fn=_agy_ctx, bg_fallbacks=agy_state['fallbacks'],
            child_done_in=child_done_in, child_done_out=child_done_out,
        )
    fdir = meta.get('foremanDir')
    if not fdir:
        raise FileNotFoundError('Foreman directory not bound')
    if not foreman_roots:
        raise ValueError('transcript path is outside allowed roots')
    roots = list(foreman_roots)
    return _read_foreman_page(fdir, roots, envelope, cursor, tail, before, max_bytes=max_bytes,
                              running_fn=lambda seen: _foreman_running(fdir, roots, meta, session_id, seen, envelope))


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
        with closing(_connect_opencode_db(tpath)) as db:
            return read_opencode_image_by_ref(db, meta['agentSessionId'], file_id, ref, max_bytes=max_media_bytes)
    fd, st = open_validated_regular(tpath, roots)
    try:
        return read_jsonl_image_by_ref(fd, st, source, file_id, ref, max_bytes=max_media_bytes)
    finally:
        os.close(fd)


def remote_script(*, max_media_bytes=None, opts=None, child_done=None):
    """Return a self-contained Python bundle (all chat normalizer modules) for SSH stdin execution."""
    here = os.path.dirname(os.path.abspath(__file__))
    order = (
        'pylib.agymodel',
        'dashboard_server_term_chat_media',
        'dashboard_server_term_chat_hook',
        'dashboard_server_term_chat_step',
        'dashboard_server_term_chat_meta',
        'dashboard_server_term_chat_msg',
        'dashboard_server_term_chat_claude',
        'dashboard_server_term_chat_codex',
        'dashboard_server_term_chat_opencode',
        'dashboard_server_term_chat_agy',
        'dashboard_server_term_chat_tasks',
    )
    lim = TERM_CHAT_MEDIA_MAX_BYTES if max_media_bytes is None else int(max_media_bytes)
    parts = ['import sys, types\n']
    for name in order:
        folder = os.path.join(here, '..', '..', 'conveyor') if name.startswith('pylib.') else here
        with open(os.path.join(folder, *name.split('.')) + '.py', 'r', encoding='utf-8') as f:
            src = f.read()
        parts.append(
            f'_m = types.ModuleType({name!r})\n'
            f'exec(compile({src!r}, {name + ".py"!r}, "exec"), _m.__dict__)\n'
        )
        if name == 'dashboard_server_term_chat_media':
            parts.append(f'_m.TERM_CHAT_MEDIA_MAX_BYTES = {lim}\n')
        parts.append(f'sys.modules[{name!r}] = _m\n')
    with open(os.path.abspath(__file__), 'r', encoding='utf-8') as f:
        norm_src = f.read()
    for name, val in (('_REMOTE_OPTS', opts), ('_REMOTE_CHILD_DONE', child_done)):
        if val is not None:
            parts.append(f'{name} = {json.dumps(val, separators=(",", ":"))!r}\n')
    parts.append(norm_src)
    return ''.join(parts)


def _remote_main():
    meta = _parse_pane_meta(sys.argv[1] if len(sys.argv) > 1 else '')
    opts = json.loads(globals()['_REMOTE_OPTS']) if '_REMOTE_OPTS' in globals() else (json.loads(sys.argv[2]) if len(sys.argv) > 2 else {})
    if '_REMOTE_CHILD_DONE' in globals():
        opts['childDone'] = json.loads(globals()['_REMOTE_CHILD_DONE'])
    if opts.get('action') == 'background':
        done_out = {}
        counts = background_counts(sys.modules[__name__], opts['sessions'], opts['foremanRoots'],
                                   child_done_in=opts.get('childDone'), done_out=done_out)
        print(json.dumps({'counts': counts, 'childDone': done_out}))
        return 0
    if meta is None:
        if opts.get('action') == 'media':
            print('ERR 404 terminal session not found')
        else:
            print(json.dumps({'error': 'not-found', 'message': 'terminal session not found'}))
        return 0
    meta['questionVisible'] = len(sys.argv) > 3 and codex_question_visible(json.loads(sys.argv[3])['screen'])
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
    if 'codexRunning' in opts:
        _CODEX_FOREMAN_RUNNING[opts.get('sessionId', '')] = opts['codexRunning']
    done_out = [] if _resolve_chat_source(meta) == 'antigravity' else None
    try:
        res = read_chat_from_meta(opts.get('sessionId', ''), meta, cursor=opts.get('cursor'),
                                  tail=bool(opts.get('tail')), before=opts.get('before'),
                                  foreman_roots=foreman_roots, max_media_bytes=max_media,
                                  child_done_in=opts.get('childDone'), child_done_out=done_out)
    except FileNotFoundError as exc:
        page = chat_envelope(opts['sessionId'], meta, _resolve_chat_source(meta))
        print(json.dumps(dict(page, error='not-found', message=str(exc))))
        return 0
    except (ValueError, sqlite3.Error, OSError) as exc:
        print(json.dumps({'error': 'invalid', 'message': str(exc)}))
        return 0
    sys.stdout.write(json.dumps(res, separators=(',', ':')))
    if done_out is not None:
        sys.stdout.write(CHILD_DONE_SEP + json.dumps(done_out, separators=(',', ':')))
    return 0


if __name__ == '__main__':
    raise SystemExit(_remote_main())

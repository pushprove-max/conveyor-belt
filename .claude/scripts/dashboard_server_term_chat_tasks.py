# SPDX-License-Identifier: Apache-2.0
"""Background work survives both a turn boundary and the Chat page boundary."""
import copy
import hashlib
import json
import os
import re
import sqlite3
import threading
from collections import OrderedDict, deque
from contextlib import closing
from functools import partial
from urllib.parse import unquote, urlsplit

from dashboard_server_term_chat_agy import (
    _agy_call_ids_in_rec,
    _agy_rec_meta,
    _agy_system_text,
)
from dashboard_server_term_chat_claude import async_launch
from dashboard_server_term_chat_codex import _CODEX_EXEC_TOOLS
from dashboard_server_term_chat_msg import (
    _merge_tool_event,
    _origin_kind,
    _read_jsonl_forward,
    _read_jsonl_lines_before,
    _scan_jsonl_complete_eof,
    _text_from_blocks,
    open_validated_regular,
)
from dashboard_server_term_chat_step import (
    _AGENT_START_TOOLS,
    _TASK_NOTIF_SEARCH_RE,
    _TASK_NOTIF_WHOLE_RE,
    _as_input_obj,
    _first_str,
    _iso_ts,
    _one_line,
    _parse_agy_msg_envelope,
    bg_status,
    clean_agy_system_text,
    clean_codex_exec_output,
    extract_bg_task_ids,
    extract_stopped_task_id,
    is_bg_launch,
    is_codex_exec_output,
    parse_agy_bg_message,
    parse_agy_generic,
    parse_task_notification_info,
    step_kind_and_label,
    unquote_agy_args,
)


def chat_envelope(session_id, meta, source):
    return {'source': source, 'sessionId': session_id, 'paneId': meta.get('paneId'),
            'agentSessionId': meta.get('agentSessionId'), 'cursor': '', 'reset': False,
            'hasMore': False, 'beforeCursor': None}


def _object(value):
    return value if isinstance(value, dict) else {}


def _agent_field(text, key):
    match = re.search(r'["\x60]?\b' + key + r'["\x60]?\s*[:=]\s*["\x60]?([^"\x60,\s}]+)', text)
    return match[1] if match else ''


def match_task_notification(text, *, origin_kind=None, search_embedded=False):
    """Return parsed <task-notification> info when `text` carries a valid notification, else None."""
    if origin_kind == 'human':
        return None
    s = str(text or '').strip()
    if origin_kind != 'task-notification' and not _TASK_NOTIF_WHOLE_RE.fullmatch(s):
        if not search_embedded:
            return None
        match = _TASK_NOTIF_SEARCH_RE.search(s)
        if not match:
            return None
        s = match.group(0)
    if '<task-notification' not in s.lower():
        return None
    return parse_task_notification_info(s)


class Tasks:
    def __init__(self):
        self.calls = {}
        self.pending = deque()
        self.tasks = {}
        self.steps = {}
        self.children = {}
        self.child_done = set()
        self.child_done_sigs = {}
        self.missing = ''
        self.ends = {}
        self.end_counts = {}

    def dump_state(self):
        return {
            'calls': {k: list(v) for k, v in self.calls.items()},
            'pending': list(self.pending),
            'tasks': {tid: dict(ev) for tid, ev in self.tasks.items()},
            'children': dict(self.children),
            'childDone': sorted(self.child_done),
            'childDoneSigs': dict(self.child_done_sigs),
            'missing': self.missing,
            'ends': dict(self.ends),
            'endCounts': dict(self.end_counts),
        }

    @classmethod
    def from_state(cls, data):
        if not isinstance(data, dict) or set(data) != {
                'calls', 'pending', 'tasks', 'children', 'childDone', 'childDoneSigs', 'missing', 'ends', 'endCounts'}:
            return None
        calls = data['calls']
        if not isinstance(calls, dict) or not all(
                isinstance(k, str) and isinstance(v, list) and len(v) == 3
                and isinstance(v[0], str) and isinstance(v[1], str) and (v[2] is None or isinstance(v[2], str))
                for k, v in calls.items()):
            return None
        pending = data['pending']
        if not isinstance(pending, list) or not all(isinstance(x, str) for x in pending):
            return None
        raw_tasks = data['tasks']
        if not isinstance(raw_tasks, dict) or not all(
                isinstance(k, str) and isinstance(v, dict)
                and isinstance(v.get('status'), str) and isinstance(v.get('stepKind'), str)
                for k, v in raw_tasks.items()):
            return None
        children = data['children']
        if not isinstance(children, dict) or not all(
                isinstance(k, str) and isinstance(v, str) for k, v in children.items()):
            return None
        child_done = data['childDone']
        if not isinstance(child_done, list) or not all(isinstance(x, str) for x in child_done):
            return None
        sigs = data['childDoneSigs']
        if not isinstance(sigs, dict) or not all(
                isinstance(k, str) and isinstance(v, str) and _CHILD_DONE_HEX_RE.fullmatch(v)
                for k, v in sigs.items()):
            return None
        ends = data['ends']
        if not isinstance(ends, dict) or not all(
                isinstance(k, str) and (v is None or isinstance(v, str)) for k, v in ends.items()):
            return None
        end_counts = data['endCounts']
        if not isinstance(end_counts, dict) or not all(
                isinstance(k, str) and type(v) is int and v >= 0 for k, v in end_counts.items()):
            return None
        if not isinstance(data['missing'], str):
            return None
        obj = cls()
        obj.calls = {k: tuple(v) for k, v in calls.items()}
        obj.pending = deque(pending)
        obj.tasks = {tid: dict(ev) for tid, ev in raw_tasks.items()}
        obj.steps = {ev['callId']: ev for ev in obj.tasks.values() if isinstance(ev.get('callId'), str)}
        obj.children = dict(children)
        obj.child_done = set(child_done)
        obj.child_done_sigs = dict(sigs)
        obj.missing = data['missing']
        obj.ends = dict(ends)
        obj.end_counts = dict(end_counts)
        return obj

    def done_sigs(self):
        return list(self.child_done_sigs.values())

    def start(self, tid, cid, ts, title='', kind='agent'):
        if not isinstance(tid, str) or not tid or not isinstance(cid, str) or not cid:
            return
        name, label, start = self.calls.pop(cid, ('Agent', '', ts))
        if tid in self.tasks and self.tasks[tid]['status'] == 'running':
            self.end(tid, 'ok', ts)
        event = _merge_tool_event([], {}, cid, tool=name, ts=start or ts, status='running')
        event.update(stepKind=kind, label=_one_line(title or label or tid), rev=2)
        self.tasks[tid] = self.steps[cid] = event
        self.ends.pop(tid, None)
        self.child_done.discard(tid)
        self.child_done_sigs.pop(tid, None)

    def end(self, tid, status, ts):
        if not isinstance(tid, str):
            return
        if tid not in self.tasks or (self.tasks[tid]['status'] != 'running' and tid not in self.children):
            return
        if status in ('stopped', 'error'):
            self.children.pop(tid, None)
            self.child_done.discard(tid)
            self.child_done_sigs.pop(tid, None)
        elif status == 'ok':
            self.child_done.discard(tid)
            self.child_done_sigs.pop(tid, None)
        self.tasks[tid].update(status=status, rev=3, isError=status == 'error')
        self.ends[tid] = ts
        self.end_counts[tid] = self.end_counts.get(tid, 0) + 1

    def call(self, cid, name, args, ts):
        if not isinstance(cid, str) or not isinstance(name, str):
            return
        obj = _object(_as_input_obj(args))
        target = _first_str(obj, ('target', 'id', 'agentId', 'conversationId', 'ConversationId', 'recipient', 'Recipient'))
        if target and target not in self.tasks and f'/root/{target}' in self.tasks:
            target = f'/root/{target}'
        action = str(obj.get('Action') or obj.get('action') or '').lower()
        stop = extract_stopped_task_id(name, args)
        if name == 'manage_subagents' and action in ('kill_all', 'kill', 'close', 'stop', 'interrupt', 'terminate'):
            targets = obj.get('ConversationIds', [target])
            if action == 'kill_all':
                targets = [tid for tid, task in self.tasks.items() if task['stepKind'] == 'agent']
            if isinstance(targets, list):
                for tid in targets:
                    self.end(tid, 'stopped', ts)
        elif stop or name in ('close_agent', 'stop_agent', 'interrupt_agent', 'stop_subagent', 'close_subagent'):
            self.end(stop or target, 'stopped', ts)
        elif name in ('send_message', 'send_input', 'followup_task', 'resume_agent', 'send_message_to_agent') or (
                name == 'manage_subagents' and action in ('send_message', 'message', 'resume')):
            prev = self.tasks.get(target)
            if prev and (prev['status'] != 'running' or target in self.ends):
                self.start(target, cid, ts, prev['label'])
        else:
            kind, label = step_kind_and_label(name, args)
            if kind != 'run':
                label = _first_str(obj, ('description', 'task_name', 'name', 'Role', 'role'))
            self.calls[cid] = (name, _one_line(label), ts)

    def notification(self, text, ts, *, origin_kind=None, search_embedded=False):
        info = match_task_notification(text, origin_kind=origin_kind, search_embedded=search_embedded)
        if info:
            self.end(info['task_id'], bg_status(info['exit_code'], info['raw_status'], info['raw_text']), ts)

    def command(self, cid, text, ts):
        if is_bg_launch(text):
            self.start(extract_bg_task_ids(None, text)[0], cid, ts, kind='run')
        else:
            self.calls.pop(cid, None)

    def claude(self, rec, ts):
        rtype = rec.get('type')
        is_queued = False
        if rtype == 'attachment':
            att = _object(rec.get('attachment'))
            if att.get('type') != 'queued_command':
                return
            rtype, content, is_queued = 'user', att.get('prompt'), True
            okind = _origin_kind(rec, att)
        elif rtype in ('user', 'assistant'):
            content = _object(rec.get('message')).get('content', rec.get('content'))
            okind = _origin_kind(rec)
        else:
            return
        if isinstance(content, str):
            if rtype == 'user':
                self.notification(content, ts, origin_kind=okind)
            return
        user_texts = []
        for block in content if isinstance(content, list) else []:
            block = _object(block)
            if block.get('type') == 'tool_use' and rtype == 'assistant':
                self.call(block.get('id'), block.get('name'), block.get('input'), ts)
            elif block.get('type') == 'text' and rtype == 'user':
                text = _text_from_blocks(block.get('text'))
                if text.strip():
                    user_texts.append(text)
            elif block.get('type') == 'tool_result' and rtype == 'user' and not is_queued and not block.get('is_error'):
                cid = block.get('tool_use_id')
                if not isinstance(cid, str):
                    continue
                text = _text_from_blocks(block.get('content'))
                tid, data = async_launch(rec, block, text)
                if tid:
                    title = _first_str(data, ('description',)) or self.tasks.get(tid, {}).get('label')
                    agent = data.get('agentId') or data.get('resumedAgentId')
                    self.start(tid, cid, ts, title, 'agent' if agent else 'other')
                else:
                    self.command(cid, text, ts)
        if user_texts:
            self.notification('\n'.join(user_texts), ts, origin_kind=okind)

    def codex(self, rec, ts):
        p = _object(rec.get('payload')) or rec
        kind, cid = p.get('type'), p.get('call_id')
        if kind in ('function_call', 'custom_tool_call'):
            self.call(cid, p.get('name'), p.get('arguments' if kind == 'function_call' else 'input'), ts)
        elif kind in ('function_call_output', 'custom_tool_call_output') and isinstance(cid, str):
            out = p.get('output')
            name = self.calls.get(cid, ('',))[0]
            if name == 'spawn_agent':
                self.start(_object(_as_input_obj(out)).get('task_name'), cid, ts)
            else:
                text = _text_from_blocks(out)
                if name in _CODEX_EXEC_TOOLS or is_codex_exec_output(text):
                    text, _ = clean_codex_exec_output(text)
                self.command(cid, text, ts)
        elif kind == 'agent_message':
            message = _text_from_blocks(p.get('message') or p.get('content'))
            if re.search(r'(?m)^Message Type: FINAL_ANSWER\s*$', message):
                self.end(p.get('author') or rec.get('author'), 'ok', ts)
        elif kind == 'message' and p.get('role') in ('user', 'developer'):
            self.notification(_text_from_blocks(p.get('content')), ts,
                              origin_kind=_origin_kind(rec, p),
                              search_embedded=p.get('role') == 'developer')

    def agy(self, meta, ts):
        _, data, sid, event, kind = meta
        boundary, _, ids = _agy_call_ids_in_rec(data, sid, event, kind)
        if boundary:
            self.pending.clear()
        if ids:
            content = data.get('content')
            calls = [b for b in content if _object(b).get('type') in ('tool_call', 'tool_use')] if isinstance(content, list) else []
            tools = data.get('tool_calls')
            calls.extend(tools if isinstance(tools, list) else [data.get('toolCall') or data])
            for cid, call in zip(ids, (c for c in calls if isinstance(c, dict) and c.get('name') != 'ask_question')):
                args = call.get('args') or call.get('arguments') or call.get('input')
                self.call(cid, call.get('name'), unquote_agy_args(args), ts)
                self.pending.append(cid)
        text = _text_from_blocks(data.get('content') or data.get('output') or data.get('toolResponse'))
        if kind in ('generic', 'tool_result') or (
                kind not in ('user', 'user_input', 'checkpoint', 'system', 'system_message',
                             'assistant', 'agent_response', 'planner_response')
                and ('toolResponse' in data or 'toolError' in data)):
            cid = data.get('tool_use_id') or data.get('call_id') or (self.pending[0] if self.pending else f'agy:{sid}')
            if not isinstance(cid, str):
                return
            if cid in self.pending:
                self.pending.remove(cid)
            if (self.calls.get(cid, ('',))[0] in _AGENT_START_TOOLS
                    and not (data.get('toolError') or data.get('error'))
                    and 'Created the following subagent:' in text):
                body = text.partition('Created the following subagent:')[2].strip()
                fields = _object(_as_input_obj(body)) or data
                tid = _first_str(fields, ('conversationId',)) or _agent_field(text, 'conversationId')
                title = _first_str(fields, ('title', 'name', 'role', 'description'))
                self.start(tid, cid, ts, title)
                uri = _first_str(fields, ('logAbsoluteUri',)) or _agent_field(text, 'logAbsoluteUri')
                if uri and tid in self.tasks:
                    self.children[tid] = uri
            else:
                self.command(cid, parse_agy_generic(data, text)[0], ts)
        elif kind in ('system', 'system_message'):
            text = _agy_system_text(data) or text
            cleaned = clean_agy_system_text(text)
            sender = data.get('sender') or (_parse_agy_msg_envelope(cleaned) or {}).get('sender')
            info = parse_agy_bg_message(cleaned, sender=sender)
            if info:
                self.end(info['task_id'], bg_status(info['exit_code'], info['raw_status'], info['raw_text']), ts)
            elif isinstance(sender, str) and self.tasks.get(sender, {}).get('stepKind') == 'agent':
                self.end(sender, 'ok', ts)

    def apply(self, envelope, events):
        for ev in events:
            task = self.steps.get(ev.get('callId'))
            if task and task['stepKind'] != 'run' and ev.get('kind') == 'tool':
                ev.update(status=task['status'], label=task['label'], stepKind=task['stepKind'],
                          ts=task['ts'] or ev.get('ts'), rev=max(task['rev'], ev['rev']))
                if task['status'] == 'running':
                    ev.pop('durationSec', None)
        envelope['background'] = self.running()
        envelope['backgroundEnds'] = {ev['id']: ev['status'] for ev in self.steps.values()
                                      if ev['status'] != 'running'}
        if self.missing:
            envelope['backgroundError'] = self.missing
        return events

    def running(self):
        return [ev for ev in self.tasks.values() if ev['status'] == 'running']


def _jsonl_chat_page(path, roots, source, file_id, envelope, normalize, *args, **kwargs):
    from dashboard_server_term_chat_msg import _jsonl_chat_page as page
    child_done_in = kwargs.pop('child_done_in', None)
    child_done_out = kwargs.pop('child_done_out', None)

    def with_tasks(records, oversized, origins):
        events = normalize(records, oversized, origins)
        tasks = read_tasks(path, roots, source, kwargs['max_line_bytes'], kwargs['strip_fn'],
                           header_check=kwargs.get('header_check'), child_done_in=child_done_in)
        if child_done_out is not None:
            child_done_out[:] = tasks.done_sigs()
        return tasks.apply(envelope, events)

    return page(path, roots, source, file_id, envelope, with_tasks, *args, **kwargs)


def read_jobs(db, session_id, msg_data_col=None):
    tasks = Tasks()
    if db.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name='job'").fetchone():
        for child, kind, title, created in db.execute(
                "SELECT child_session_id, kind, title, time_created FROM job "
                "WHERE session_id = ? AND status = 'running' ORDER BY time_created", (session_id,)):
            if kind == 'subagent' and child:
                tasks.start(child, f'job:{child}', _iso_ts(created), title)
    # A notification can occupy a whole user message with no parts.
    from dashboard_server_term_chat_opencode import (
        _message_data_column,
        _normalize_opencode_row,
    )

    if db.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name='session_part'").fetchone():
        data = msg_data_col or _message_data_column(db)
        for row in db.execute(
                'SELECT m.id,m.type,m.time_updated,p.ordinal,p.type,p.call_id,'
                f'coalesce(p.time_updated,m.time_updated),coalesce(p.data,{data}) '
                'FROM session_message m LEFT JOIN session_part p ON p.session_id=m.session_id AND p.message_id=m.id '
                "WHERE m.session_id=? AND (p.type IN ('tool','tool-invocation') OR "
                "(m.type='user' AND (p.type='text' OR p.ordinal IS NULL) AND "
                f"coalesce(p.data,{data}) LIKE '%task-notification%')) ORDER BY m.seq,p.ordinal",
                (session_id,)):
            if row[4] in ('text', None):
                tasks.notification(_first_str(_as_input_obj(row[7]), ('text',)), _iso_ts(row[6]))
                continue
            ev = _normalize_opencode_row(*row, file_id=session_id)
            if ev:
                stopped = extract_stopped_task_id(ev.get('tool'), ev.get('input'))
                if stopped:
                    tasks.end(stopped, 'stopped', ev['ts'])
            if ev and ev.get('status') == 'running':
                for tid in extract_bg_task_ids(None, ev['output']):
                    tasks.start(tid, ev['callId'], ev['ts'], ev['label'], 'run')
                    tasks.tasks[tid]['id'] = ev['id']
    return tasks


def background_counts(norm, sessions, foreman_roots, *, child_done_in=None, done_out=None,
                      task_cache_in=None, task_cache_out=None):
    known_map = {} if child_done_in is None else _valid_child_done_map(child_done_in)
    if known_map is None:
        raise ValueError('invalid childDone option')
    cache_in = {} if task_cache_in is None else _valid_task_cache_map(task_cache_in, _valid_task_seed_in)
    if cache_in is None:
        raise ValueError('invalid taskCache option')
    results = {}
    for sid, meta in sessions.items():
        source = norm._resolve_chat_source(meta)
        try:
            if source == 'foreman':
                envelope = {}
                if not meta.get('foremanDir'):
                    raise FileNotFoundError('Foreman directory not bound')
                norm._foreman_running(meta['foremanDir'], foreman_roots, meta, sid, {}, envelope)
                count = len(envelope.get('background', []))
            else:
                path, roots, native = norm._resolve_transcript_target(source, meta)
                if source == 'opencode':
                    fd, _ = open_validated_regular(path, roots)
                    os.close(fd)
                    with closing(norm._connect_opencode_db(path)) as db:
                        count = len(read_jobs(db, native).running())
                else:
                    check_header = None
                    if source == 'codex':
                        check_header = partial(norm._check_codex_session_meta, expected_sid=meta.get('agentSessionId'))
                    meta_out = {} if task_cache_out is not None else None
                    tasks = read_tasks(path, roots, source, norm.TERM_CHAT_MAX_LINE_BYTES,
                                       norm.strip_oversized_image_data, header_check=check_header,
                                       child_done_in=known_map.get(sid),
                                       seed=cache_in.get(sid), meta_out=meta_out)
                    if done_out is not None and source == 'antigravity':
                        done_out[sid] = tasks.done_sigs()
                    if tasks.missing:
                        results[sid] = tasks.missing
                        continue
                    if task_cache_out is not None and meta_out:
                        task_cache_out[sid] = meta_out
                    count = len(tasks.running())
            results[sid] = max(0, count)
        except (OSError, ValueError, sqlite3.Error) as exc:
            results[sid] = f'Could not read background tasks for {source}: {exc}'
    return results


def remote_background_reply(norm, opts):
    done_out = {}
    cache_out = {}
    counts = background_counts(
        norm, opts['sessions'], opts['foremanRoots'],
        child_done_in=opts.get('childDone'), done_out=done_out,
        task_cache_in=opts.get('taskCache'), task_cache_out=cache_out,
    )
    return {'counts': counts, 'childDone': done_out, 'taskCache': cache_out}


CHILD_DONE_SEP = '\n\x1d'
_CHILD_DONE_HEX_RE = re.compile(r'^[0-9a-f]{16}$')
_REMOTE_BG_CHECKS_MAX_BYTES = 32768
_remote_child_done = {}
_remote_task_cache = {}
_cache = OrderedDict()
_lock = threading.Lock()


def _valid_child_done_list(raw):
    if not isinstance(raw, list):
        return None
    if not all(isinstance(x, str) and _CHILD_DONE_HEX_RE.fullmatch(x) for x in raw):
        return None
    return raw


def _valid_child_done_map(raw):
    if not isinstance(raw, dict):
        return None
    for k, v in raw.items():
        if not isinstance(k, str) or not k or _valid_child_done_list(v) is None:
            return None
    return raw


def _is_nonneg_int(value):
    return type(value) is int and value >= 0


def _valid_task_seed_in(raw):
    if not isinstance(raw, dict) or set(raw) != {'path', 'dev', 'ino', 'size', 'mtimeNs', 'offset', 'state'}:
        return None
    if not (isinstance(raw['path'], str) and raw['path']
            and _is_nonneg_int(raw['dev']) and _is_nonneg_int(raw['ino'])
            and _is_nonneg_int(raw['size']) and type(raw['mtimeNs']) is int
            and _is_nonneg_int(raw['offset']) and raw['offset'] <= raw['size']):
        return None
    if Tasks.from_state(raw['state']) is None:
        return None
    return raw


def _valid_task_cache_out(raw):
    if not isinstance(raw, dict):
        return None
    base = {'source', 'path', 'real', 'dev', 'ino', 'size', 'mtimeNs', 'offset', 'unchanged', 'hasPendingChild'}
    keys = set(raw)
    if keys != base and keys != (base | {'state'}):
        return None
    if not (raw['source'] in ('claude', 'codex', 'antigravity')
            and isinstance(raw['path'], str) and raw['path']
            and isinstance(raw['real'], str) and raw['real']
            and _is_nonneg_int(raw['dev']) and _is_nonneg_int(raw['ino'])
            and _is_nonneg_int(raw['size']) and type(raw['mtimeNs']) is int
            and _is_nonneg_int(raw['offset']) and raw['offset'] <= raw['size']
            and type(raw['unchanged']) is bool and type(raw['hasPendingChild']) is bool):
        return None
    if raw['unchanged']:
        return raw if 'state' not in raw else None
    if 'state' not in raw or Tasks.from_state(raw['state']) is None:
        return None
    return raw


def _valid_task_cache_map(raw, validator):
    if not isinstance(raw, dict):
        return None
    for k, v in raw.items():
        if not isinstance(k, str) or not k or validator(v) is None:
            return None
    return raw


def task_cache_key(source, meta):
    return (
        source,
        meta.get('agentSessionId') or '',
        meta.get('transcriptPath') or '',
        meta.get('cwd') or '',
        meta.get('foremanDir') or '',
        meta.get('foremanCli') or '',
    )


def task_cache_for(target, meta_keys):
    out = {}
    with _lock:
        for sid, mkey in meta_keys.items():
            entry = _remote_task_cache.get(sid)
            if not entry or entry['target'] != target or entry['metaKey'] != mkey:
                continue
            out[sid] = {
                'path': entry['path'], 'dev': entry['dev'], 'ino': entry['ino'],
                'size': entry['size'], 'mtimeNs': entry['mtimeNs'], 'offset': entry['offset'],
                'state': entry['state'],
            }
    return out


def eligible_task_cache_checks(background, target, source_fn):
    """Return remote check entries when every session in background is eligible, else None."""
    checks = []
    size = 2
    with _lock:
        for sid, meta in background.items():
            source = source_fn(meta)
            entry = _remote_task_cache.get(sid)
            if (source not in ('claude', 'codex', 'antigravity') or not entry
                    or entry['target'] != target or entry['hasPendingChild']
                    or entry['metaKey'] != task_cache_key(source, meta)):
                return None
            item = [sid, entry['source'], entry['path'], entry['dev'], entry['ino'], entry['size'], entry['mtimeNs']]
            cost = len(json.dumps(item, separators=(',', ':'))) + 1
            if size + cost > _REMOTE_BG_CHECKS_MAX_BYTES:
                return None
            checks.append(item)
            size += cost
    return checks


def remote_bg_check_script(checks, norm):
    """Build a small remote check reusing _resolve_transcript_target and open_validated_regular."""
    import inspect

    from dashboard_server_term_chat_msg import (
        _clean_path,
        _default_agy_roots,
        _find_agy_transcript,
        _find_codex_rollout,
        _first_in_roots,
        _match_root,
        _path_under_roots,
        _safe_session_id,
        _walk_nofollow_open,
        open_validated_regular,
    )
    srcs = [
        inspect.getsource(fn)
        for fn in (
            norm._claude_config_dir, norm._resolve_transcript_target,
            _clean_path, _walk_nofollow_open, _match_root, _path_under_roots,
            open_validated_regular, _default_agy_roots, _find_codex_rollout,
            _safe_session_id, _first_in_roots, _find_agy_transcript,
        )
    ]
    checks_json = json.dumps(checks, separators=(',', ':'))
    return (
        'import errno,glob,heapq,json,os,re,stat,sys,time\n'
        'from pathlib import Path\n'
        + '\n'.join(srcs)
        + '\nout={}\n'
        f'for sid,source,p,dev,ino,sz,mt in json.loads({checks_json!r}):\n'
        ' fd=None\n'
        ' try:\n'
        '  tpath,roots,_=_resolve_transcript_target(source,{"transcriptPath":p})\n'
        '  if tpath!=p:\n'
        '   out[sid]=0; continue\n'
        '  fd,st=open_validated_regular(tpath,roots)\n'
        '  out[sid]=int(st.st_dev==dev and st.st_ino==ino and st.st_size==sz and st.st_mtime_ns==mt)\n'
        ' except (OSError,ValueError):\n'
        '  out[sid]=0\n'
        ' finally:\n'
        '  if fd is not None:\n'
        '   try: os.close(fd)\n'
        '   except OSError: pass\n'
        'print(json.dumps(out,separators=(",",":")))\n'
    )


def apply_task_cache_checks(background, target, source_fn, stats):
    counts = {}
    dirty = {}
    with _lock:
        for sid, meta in background.items():
            source = source_fn(meta)
            entry = _remote_task_cache.get(sid)
            if (stats.get(sid) == 1 and entry and entry['target'] == target
                    and not entry['hasPendingChild'] and entry['metaKey'] == task_cache_key(source, meta)):
                counts[sid] = entry['count']
            else:
                dirty[sid] = meta
    return counts, dirty


def remember_task_cache(target, sid, meta_key, count, entry):
    if not isinstance(sid, str) or not sid or _valid_task_cache_out(entry) is None:
        return
    with _lock:
        if entry['unchanged']:
            prev = _remote_task_cache.get(sid)
            if not (prev and prev['target'] == target and prev['metaKey'] == meta_key
                    and prev['path'] == entry['path'] and prev['dev'] == entry['dev']
                    and prev['ino'] == entry['ino'] and prev['size'] == entry['size']
                    and prev['mtimeNs'] == entry['mtimeNs'] and prev['offset'] == entry['offset']):
                _remote_task_cache.pop(sid, None)
                return
            state = prev['state']
        else:
            state = entry['state']
        _remote_task_cache[sid] = {
            'target': target, 'metaKey': meta_key, 'source': entry['source'],
            'path': entry['path'], 'real': entry['real'],
            'dev': entry['dev'], 'ino': entry['ino'],
            'size': entry['size'], 'mtimeNs': entry['mtimeNs'], 'offset': entry['offset'],
            'count': max(0, count), 'hasPendingChild': entry['hasPendingChild'],
            'state': state,
        }


def drop_task_cache(sid):
    with _lock:
        _remote_task_cache.pop(sid, None)


def child_done_entry(session_id):
    with _lock:
        sigs = _remote_child_done.get(session_id)
        return list(sigs) if sigs else None


def child_done_for(session_ids):
    with _lock:
        return {sid: list(_remote_child_done[sid]) for sid in session_ids if _remote_child_done.get(sid)}


def remember_child_done(session_id, sigs):
    if not isinstance(session_id, str) or not session_id:
        return
    clean = _valid_child_done_list(sigs)
    if clean is None:
        return
    with _lock:
        if clean:
            _remote_child_done[session_id] = list(clean)
        else:
            _remote_child_done.pop(session_id, None)


def prune_child_done(present_ids):
    keep = set(present_ids)
    with _lock:
        for sid in [k for k in _remote_child_done if k not in keep]:
            _remote_child_done.pop(sid, None)
        for sid in [k for k in _remote_task_cache if k not in keep]:
            _remote_task_cache.pop(sid, None)


def _child_done_sig(st, tasks, tid, uri):
    raw = json.dumps([st.st_dev, st.st_ino, tid, tasks.tasks[tid].get('callId', ''),
                      tasks.ends.get(tid, ''), tasks.end_counts.get(tid, 0), uri], separators=(',', ':'))
    return hashlib.sha256(raw.encode('utf-8')).hexdigest()[:16]


def read_tasks(path, roots, source, max_line_bytes, strip_fn, *, header_check=None, child_done_in=None,
               seed=None, meta_out=None):
    """Advance only over complete records. Keep no prompts or result bodies in the index."""
    known = set()
    if child_done_in is not None:
        if _valid_child_done_list(child_done_in) is None:
            raise ValueError('invalid childDone option')
        known = set(child_done_in)
    if seed is not None and _valid_task_seed_in(seed) is None:
        raise ValueError('invalid taskCache option')
    fd, st = open_validated_regular(path, roots)
    try:
        if header_check:
            header_check(fd)
        with _lock:
            key = source, path, st.st_dev, st.st_ino
            from_seed = False
            if key in _cache:
                offset, size, modified, tasks = _cache.pop(key)
            elif seed is not None and (seed['path'] == path and seed['dev'] == st.st_dev and seed['ino'] == st.st_ino):
                offset, size, modified = seed['offset'], seed['size'], seed['mtimeNs']
                tasks = Tasks.from_state(seed['state'])
                from_seed = True
            else:
                offset, size, modified, tasks = 0, 0, 0, Tasks()
            if st.st_size < size or (st.st_size == size and st.st_mtime_ns != modified):
                offset, tasks, from_seed = 0, Tasks(), False
            file_unchanged = (from_seed or (size > 0 or offset > 0)) and st.st_size == size and st.st_mtime_ns == modified
            if file_unchanged:
                records = []
            else:
                records, _, _, offset = _read_jsonl_forward(fd, st, offset, max_line_bytes, strip_fn)
            for start, raw in records:
                meta = _agy_rec_meta(start, raw)
                if not meta:
                    continue
                rec = meta[0]
                ts = _iso_ts(rec.get('timestamp') or rec.get('created_at') or rec.get('ts'))
                if source == 'claude':
                    tasks.claude(rec, ts)
                elif source == 'codex':
                    tasks.codex(rec, ts)
                else:
                    tasks.agy(meta, ts)
            tasks.missing = ''
            child_changed = False
            for tid, uri in tasks.children.items():
                if tid not in tasks.ends or tid in tasks.child_done:
                    continue
                child = urlsplit(uri)
                if child.scheme not in ('', 'file') or child.netloc:
                    raise ValueError('invalid subagent log URI')
                sig = _child_done_sig(st, tasks, tid, uri)
                if sig in known:
                    tasks.child_done.add(tid)
                    tasks.child_done_sigs[tid] = sig
                    child_changed = True
                    continue
                try:
                    cfd, cs = open_validated_regular(unquote(child.path), roots)
                except FileNotFoundError:
                    tasks.missing = f'Cannot check agent {tid}. Its log is missing.'
                    tasks.tasks[tid].update(status='error', isError=True)
                    child_changed = True
                    continue
                try:
                    end = _scan_jsonl_complete_eof(cfd, cs.st_size)
                    rows = _read_jsonl_lines_before(cfd, end, 1, max_line_bytes, strip_fn)[0]
                    last = _agy_rec_meta(*rows[-1]) if rows else None
                    if last:
                        _, _, calls = _agy_call_ids_in_rec(*last[1:], include_questions=True)
                        finished = last[3] == 'result' or (last[4] in ('planner_response', 'agent_response', 'assistant')
                                                           and not calls and not last[1].get('thinking'))
                        tasks.tasks[tid].update(status='ok' if finished else 'running', isError=False)
                        if finished:
                            tasks.child_done.add(tid)
                            tasks.child_done_sigs[tid] = sig
                        child_changed = True
                finally:
                    os.close(cfd)
            _cache[key] = offset, st.st_size, st.st_mtime_ns, tasks
            if len(_cache) > 64:
                _cache.popitem(last=False)
            if meta_out is not None:
                unchanged = from_seed and st.st_size == size and st.st_mtime_ns == modified and not child_changed
                meta_out.update(
                    source=source, path=path, real=os.path.realpath(path),
                    dev=st.st_dev, ino=st.st_ino, size=st.st_size, mtimeNs=st.st_mtime_ns,
                    offset=offset, unchanged=unchanged,
                    hasPendingChild=any(tid in tasks.ends and tid not in tasks.child_done for tid in tasks.children),
                )
                if not unchanged:
                    meta_out['state'] = tasks.dump_state()
            return copy.deepcopy(tasks)
    finally:
        os.close(fd)

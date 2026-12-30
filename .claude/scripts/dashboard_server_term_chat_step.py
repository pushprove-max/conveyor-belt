# SPDX-License-Identifier: Apache-2.0
# Shared step contract, timestamp helpers, and CLI-specific call/result parsers for the
# four transcript normalizers (Claude Code, Codex, OpenCode, Antigravity). Pure stdlib.
import json
import re
from datetime import UTC, datetime

STEP_KINDS = frozenset({'run', 'read', 'edit', 'search', 'agent', 'other'})
COMPACTED_TEXT = 'Conversation shortened'

_RUN_TOOLS = frozenset({
    'bash', 'shell', 'run_command', 'exec_command', 'exec', 'act', 'request',
    'terminal', 'command_execution', 'command', 'command_status',
})
_READ_TOOLS = frozenset({
    'read', 'read_file', 'view_file', 'ls', 'list_dir', 'list_directory',
    'view_file_outline', 'view_code_item',
})
_EDIT_TOOLS = frozenset({
    'edit', 'write', 'multiedit', 'edit_file', 'write_file', 'replace_in_file',
    'replace_file_content', 'multi_replace_file_content', 'write_to_file', 'apply_patch',
    'str_replace_editor', 'patch', 'notebookedit',
})
_WRITE_TOOLS = frozenset({'write', 'write_file', 'write_to_file'})
_SEARCH_TOOLS = frozenset({
    'grep', 'glob', 'grep_search', 'find_by_name', 'search_web', 'web_search',
    'websearch', 'webfetch', 'web_fetch', 'read_url_content', 'find', 'search',
    'codebase_search',
})
_AGENT_TOOLS = frozenset({
    'task', 'agent', 'invoke_subagent', 'spawn_agent', 'send_message',
    'define_subagent', 'manage_subagents', 'subagent',
})
_AGENT_START_TOOLS = frozenset({'task', 'agent', 'invoke_subagent', 'spawn_agent'})
_STEPS_TOOLS = frozenset({'update_steps', 'todowrite', 'update_plan'})

_PATCH_FILE_RE = re.compile(r'^\*\*\* (Update|Add|Delete) File:\s*(.+)$', re.MULTILINE)
_TOOLS_CALL_RE = re.compile(r'\btools\.([A-Za-z_][A-Za-z0-9_]*)\s*\(')
_EXEC_CMD_OBJ_RE = re.compile(
    r'tools\.exec_command\s*\(\s*\{[^{}]*\b(?:cmd|command)\s*:\s*'
    r'(?:"((?:\\.|[^"\\])*)"|\'((?:\\.|[^\'\\])*)\'|`([^`$]*)`)',
    re.DOTALL,
)
_EXEC_CMD_STR_RE = re.compile(
    r'tools\.exec_command\s*\(\s*'
    r'(?:"((?:\\.|[^"\\])*)"|\'((?:\\.|[^\'\\])*)\'|`([^`$]*)`)\s*[,)]',
    re.DOTALL,
)
_CODEX_HDR_RE = re.compile(r'^(?:Script completed\b[^\r\n]*|Wall time(?:\s*:|\b)[^\r\n]*)$', re.IGNORECASE)
_CODEX_SCRIPT_DONE_RE = re.compile(r'^\s*Script completed\b', re.IGNORECASE)
_CODEX_OUT_HDR_RE = re.compile(r'^Output:\s*(.*)$', re.IGNORECASE)
_EXIT_CODE_RE = re.compile(r'(?:^|\n)(?:Process exited with code|Command exited with code|Exit code:?|exit_code:?)\s+(\d+)', re.IGNORECASE)
_AGY_HDR_RE = re.compile(r'^(Created At|Completed At):\s*(\S[^\r\n]*)$')
_AGY_NUM_RE = re.compile(r'-?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?')
_AGY_SYS_PREAMBLE_RE = re.compile(
    r'^\s*The following is a\s*<SYSTEM_MESSAGE>\s*not actually sent by the user[^\r\n]*(?:\r?\n)?',
    re.IGNORECASE,
)
_AGY_SYS_TAG_RE = re.compile(r'</?SYSTEM_MESSAGE\b[^>]*>', re.IGNORECASE)
_AGY_BG_RE = re.compile(
    r'(?:background\s+(?:command|task)|task)\s*(?:"([^"]+)"|\'([^\']+)\'|([^\r\n]+?))\s+'
    r'(?:completed|finished|exited|ended)(?:\s*\((?:exit\s+code|code|status)\s*(\d+)\)|\s+with\s+(?:exit\s+code|code|status)\s*(\d+))?',
    re.IGNORECASE,
)
_AGY_AGENT_MSG_RE = re.compile(
    r'^\[?\s*Message from\s+([^\]\r\n:]+?)\s*\]?\s*(?::\s*([\s\S]*)|\r?\n([\s\S]*)|$)',
    re.IGNORECASE,
)
_AGY_HOOK_RE = re.compile(
    r'^(?:Hook\s+([A-Za-z0-9 _.-]{1,40}?)|([A-Za-z][A-Za-z0-9 _-]{0,40}?hook(?:\s+feedback)?))\s*(?::\s*([\s\S]*)|\r?\n([\s\S]*)|$)',
    re.IGNORECASE,
)
_XML_TAG_RE = re.compile(r'</?[A-Za-z][A-Za-z0-9_:-]*(?:\s[^<>]*)?>')
_CODEX_STARTUP_TAGS = (
    'permissions instructions', 'multi_agent_role', 'collaboration_mode',
    'skills_instructions', 'environment_context', 'user_instructions',
    'instructions', 'app-context', 'turn_aborted',
)
_CODEX_STARTUP_OPEN_RE = re.compile(
    r'# AGENTS\.md instructions(?:[ \t][^\r\n]*)?\r?\n[ \t\r\n]*<(INSTRUCTIONS)\b[^>]*>'
    r'|<(' + '|'.join(re.escape(t) for t in _CODEX_STARTUP_TAGS) + r')\b[^>]*>',
    re.IGNORECASE,
)
_CLAUDE_PASTED_OPEN_RE = re.compile(r'<pasted_content\b([^>]*)>', re.IGNORECASE)
_CLAUDE_PASTED_ID_RE = re.compile(r'\bid=(?:"([^"]+)"|\'([^\']+)\'|([^\s/>]+))', re.IGNORECASE)
_CLAUDE_PASTED_ANY_TAG_RE = re.compile(r'(?:<pasted_content\b[^>]*>|</pasted_content(?:\s+[^>]*)?>)', re.IGNORECASE)
_CODEX_STARTUP_TAG_RES = {
    t: re.compile(rf'(?:<{re.escape(t)}\b[^>]*>|</{re.escape(t)}>)', re.IGNORECASE)
    for t in _CODEX_STARTUP_TAGS
}
_JS_ESCAPES = {'n': '\n', 'r': '\r', 't': '\t', '\\': '\\', '"': '"', "'": "'"}


def _iso_ts(value):
    if value is None or value == '':
        return None
    if isinstance(value, (int, float)) and not isinstance(value, bool):
        secs = value / 1000.0 if value > 1e11 else float(value)
        try:
            return datetime.fromtimestamp(secs, tz=UTC).isoformat().replace('+00:00', 'Z')
        except (OSError, OverflowError, ValueError):
            return None
    return value if isinstance(value, str) else None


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


def _one_line(text, max_len=120):
    for line in str(text or '').splitlines():
        clean = ' '.join(line.split())
        if clean:
            return clean[:max_len]
    return ''


def _basename(path):
    s = str(path or '').replace('\\', '/').rstrip('/')
    return s.rsplit('/', 1)[-1] if s else ''


def humanize_tool_name(name):
    s = str(name or '').strip()
    if not s:
        return 'Tool'
    s = re.sub(r'[_\-.]+', ' ', s)
    s = re.sub(r'([a-z0-9])([A-Z])', r'\1 \2', s)
    words = s.split()
    if not words:
        return 'Tool'
    joined = ' '.join(w.lower() for w in words)
    return joined[0].upper() + joined[1:]


def _as_input_obj(tool_input):
    if isinstance(tool_input, dict):
        return tool_input
    if isinstance(tool_input, str):
        s = tool_input.strip()
        if s.startswith('{'):
            try:
                parsed = json.loads(s)
                if isinstance(parsed, dict):
                    return parsed
            except ValueError:
                return None
    return None


def _first_str(obj, keys):
    if not isinstance(obj, dict):
        return ''
    for k in keys:
        v = obj.get(k)
        if isinstance(v, str) and v.strip():
            return v
    return ''


def _unescape_js_literal(double_q, single_q, tick_q):
    if double_q is not None:
        try:
            return json.loads(f'"{double_q}"')
        except ValueError:
            return double_q
    if single_q is not None:
        return re.sub(r'\\(.)', lambda m: _JS_ESCAPES.get(m.group(1), m.group(1)), single_q)
    return tick_q if tick_q is not None else ''


def parse_codex_exec_code(tool_input):
    """Classify Codex exec JS code into (label, is_script, code_text)."""
    obj = _as_input_obj(tool_input)
    if obj is not None:
        code = _first_str(obj, ('code', 'input', 'cmd', 'command'))
    elif isinstance(tool_input, str):
        code = tool_input
    else:
        code = ''
    names = _TOOLS_CALL_RE.findall(code)
    unique = list(dict.fromkeys(names))
    if len(names) == 1 and names[0] == 'exec_command':
        m = _EXEC_CMD_OBJ_RE.search(code) or _EXEC_CMD_STR_RE.search(code)
        if m:
            cmd = _one_line(_unescape_js_literal(m.group(1), m.group(2), m.group(3)))
            if cmd:
                return cmd, False, code
    label = f"Script: {', '.join(unique)}" if unique else 'Script'
    return label, True, code


def is_codex_exec_output(text):
    """Return True when text begins with Codex's exec wrapper header."""
    return bool(_CODEX_SCRIPT_DONE_RE.match(str(text or '')))


def clean_codex_exec_output(text):
    """Strip Codex Script completed / Wall time / Output: headers and return (cleaned, is_error)."""
    raw = str(text or '').replace('\r\n', '\n')
    em = _EXIT_CODE_RE.search(raw)
    is_error = bool(em and int(em.group(1)) != 0)
    lines = raw.split('\n')
    i = 0
    saw_header = False
    while i < len(lines):
        line = lines[i]
        if not line.strip():
            i += 1
            continue
        if _CODEX_HDR_RE.match(line.strip()):
            saw_header = True
            i += 1
            continue
        om = _CODEX_OUT_HDR_RE.match(line.strip())
        if om:
            saw_header = True
            tail = om.group(1)
            if tail:
                lines[i] = tail
                break
            i += 1
            break
        break
    cleaned = '\n'.join(lines[i:]) if saw_header else raw
    if saw_header:
        cleaned = cleaned.lstrip('\n')
    return cleaned, is_error


def step_kind_and_label(tool_name, tool_input):
    """Return canonical (stepKind, label) for any CLI tool call."""
    raw_name = str(tool_name or '').strip()
    low = raw_name.lower()
    obj = _as_input_obj(tool_input)
    if low == 'exec':
        label, _, _ = parse_codex_exec_code(tool_input)
        return 'run', label
    if low in _RUN_TOOLS:
        desc = _first_str(obj, ('description', 'Description', 'toolSummary', 'summary'))
        if desc:
            return 'run', _one_line(desc)
        cmd = _first_str(obj, ('command', 'CommandLine', 'cmd'))
        if not cmd and isinstance(tool_input, str) and obj is None:
            cmd = tool_input
        return 'run', (_one_line(cmd) or humanize_tool_name(raw_name) or 'Command')
    if low in _READ_TOOLS:
        fp = _first_str(obj, ('file_path', 'filePath', 'AbsolutePath', 'Path', 'path', 'target_file', 'TargetFile', 'DirectoryPath', 'SearchPath'))
        return 'read', f'Read {_basename(fp)}' if fp else 'Read file'
    if low in _EDIT_TOOLS:
        verb = 'Wrote' if low in _WRITE_TOOLS else 'Edited'
        fp = _first_str(obj, ('file_path', 'filePath', 'Path', 'path', 'TargetFile'))
        if not fp:
            patch_text = tool_input if isinstance(tool_input, str) else _first_str(obj, ('input', 'patch', 'patchText', 'command'))
            matches = _PATCH_FILE_RE.findall(patch_text)
            if matches:
                fp = matches[0][1].strip()
                if all(op == 'Add' for op, _ in matches):
                    verb = 'Wrote'
        return 'edit', f'{verb} {_basename(fp)}' if fp else f'{verb} file'
    if low in _SEARCH_TOOLS:
        q = _first_str(obj, ('pattern', 'query', 'Query', 'Pattern', 'url', 'Url', 'regex', 'command'))
        if not q:
            fp = _first_str(obj, ('path', 'SearchPath', 'SearchDirectory', 'DirectoryPath'))
            q = _basename(fp)
        return 'search', (f'Searched {_one_line(q, 80)}' if q else 'Searched')
    if low in _AGENT_START_TOOLS:
        name = _first_str(obj, ('Role', 'role', 'subagent_type', 'name', 'TypeName', 'agent_type', 'description', 'Description'))
        return 'agent', (f'Started agent {_one_line(name, 80)}' if name else 'Started agent')
    if low in _AGENT_TOOLS:
        return 'agent', humanize_tool_name(raw_name)
    if low in _STEPS_TOOLS:
        return 'other', 'Updated the steps'
    return 'other', humanize_tool_name(raw_name)


def extract_question_text(tool_input):
    """Extract human-readable question text from any CLI prompt tool input."""
    obj = _as_input_obj(tool_input)
    if isinstance(obj, dict):
        qs = obj.get('questions')
        if isinstance(qs, list):
            texts = []
            for q in qs:
                if isinstance(q, dict):
                    qt = _first_str(q, ('question', 'prompt', 'title', 'text', 'header'))
                    if qt:
                        texts.append(qt.strip())
                elif isinstance(q, str) and q.strip():
                    texts.append(q.strip())
            if texts:
                return '\n\n'.join(texts)
        for k in ('question', 'prompt', 'title', 'text', 'message'):
            v = obj.get(k)
            if isinstance(v, str) and v.strip():
                return v.strip()
        return ''
    if isinstance(tool_input, str):
        s = tool_input.strip()
        return '' if s.startswith('{') else s
    return ''


def bg_command_line(label, exit_code=0):
    clean = _one_line(_XML_TAG_RE.sub('', str(label or '')), 120) or 'command'
    code = exit_code if type(exit_code) is int else 0
    return f'Background command "{clean}" completed (exit code {code})'


def compacted_meta(eid, ts, detail='', *, rev=1):
    ev = {
        'id': eid, 'kind': 'meta', 'rev': rev, 'role': 'system',
        'ts': ts, 'metaType': 'compacted', 'text': COMPACTED_TEXT,
    }
    clean = str(detail or '').strip()
    if clean and clean != COMPACTED_TEXT:
        ev['detail'] = clean
    return ev


def finalize_pending_steps(events):
    """End any pending tool steps whose turn ended with no result."""
    for ev in events:
        if ev.get('kind') == 'tool' and ev.get('status') == 'pending':
            ev['status'] = 'ok'
            ev['isError'] = False
            if ev.get('output') is None:
                ev['output'] = None


def unquote_agy_args(args):
    """Decode Antigravity JSON-encoded string values inside tool_calls[].args."""
    if not isinstance(args, dict):
        return args
    out = {}
    for k, v in args.items():
        if isinstance(v, str):
            s = v.strip()
            if ((len(s) >= 2 and s[0] == '"' and s[-1] == '"')
                    or (len(s) >= 2 and s[0] in '{[' and s[-1] in '}]')
                    or s in ('true', 'false', 'null')
                    or _AGY_NUM_RE.fullmatch(s)):
                try:
                    out[k] = json.loads(s)
                    continue
                except ValueError:
                    pass
        out[k] = v
    return out


def parse_agy_generic(rec, text):
    """Parse Antigravity GENERIC record into (output, is_error, status, start_ts, end_ts)."""
    raw = str(text or '').replace('\r\n', '\n')
    lines = raw.split('\n')
    created_hdr = completed_hdr = None
    i = 0
    saw_hdr = False
    while i < len(lines):
        line = lines[i]
        m = _AGY_HDR_RE.match(line)
        if m:
            saw_hdr = True
            if m.group(1) == 'Created At':
                created_hdr = m.group(2).strip()
            else:
                completed_hdr = m.group(2).strip()
            i += 1
            continue
        if saw_hdr and not line.strip():
            i += 1
            break
        break
    body = '\n'.join(lines[i:]) if saw_hdr else raw
    if body.strip() == 'OK':
        body = ''
    rec_status = str(rec.get('status') or '').upper()
    exit_code = rec.get('exit_code')
    if exit_code is None:
        em = _EXIT_CODE_RE.search(body)
        if em:
            exit_code = int(em.group(1))
    is_error = rec_status == 'ERROR' or (type(exit_code) is int and exit_code != 0)
    # RUNNING means a background command continues; its step ends here and SYSTEM_MESSAGE brings the result.
    status = 'error' if is_error else 'ok'
    fallback_ts = _iso_ts(rec.get('created_at') or rec.get('timestamp') or rec.get('ts'))
    hdr_start = _iso_ts(created_hdr)
    hdr_end = _iso_ts(completed_hdr)
    start_ts = hdr_start or fallback_ts
    end_ts = hdr_end or fallback_ts
    return body, is_error, status, start_ts, end_ts, bool(hdr_start and hdr_end)


def parse_agy_system_message(raw, *, sender=None):
    """Parse Antigravity SYSTEM_MESSAGE into (metaType, headline, detail) or None when empty."""
    cleaned = _AGY_SYS_PREAMBLE_RE.sub('', str(raw or '').replace('\r\n', '\n'))
    cleaned = _AGY_SYS_TAG_RE.sub('', cleaned)
    cleaned = _XML_TAG_RE.sub('', cleaned).strip()
    if not cleaned:
        return None
    if sender:
        clean_sender = ' '.join(_XML_TAG_RE.sub('', str(sender)).split())
        if clean_sender:
            return 'agent-message', f'Message from {clean_sender}', cleaned
    am = _AGY_AGENT_MSG_RE.fullmatch(cleaned)
    if am:
        name = ' '.join(am.group(1).split())
        if name:
            raw_body = am.group(2) if am.group(2) is not None else (am.group(3) or '')
            return 'agent-message', f'Message from {name}', raw_body.strip()
    hm = _AGY_HOOK_RE.fullmatch(cleaned)
    if hm:
        name = ' '.join((hm.group(1) or hm.group(2) or '').split())
        if name:
            raw_body = hm.group(3) if hm.group(3) is not None else (hm.group(4) or '')
            return 'hook', name, '\n'.join(l.strip() for l in raw_body.splitlines() if l.strip())
    bm = _AGY_BG_RE.search(cleaned)
    if bm:
        label = (bm.group(1) or bm.group(2) or bm.group(3) or '').strip()
        code_raw = bm.group(4) or bm.group(5)
        code = int(code_raw) if code_raw is not None else 0
        # Keep any extra lines after the completion summary as detail.
        rest = cleaned[:bm.start()] + cleaned[bm.end():]
        detail = '\n'.join(l.strip() for l in rest.splitlines() if l.strip())
        return 'task-notification', bg_command_line(label, code), detail
    lines = [l.strip() for l in cleaned.splitlines() if l.strip()]
    if not lines:
        return None
    return 'system_message', lines[0], '\n'.join(lines[1:])


def strip_codex_startup_blocks(text, match_balanced_fn):
    """Strip consecutive closed Codex startup/instruction blocks from the start of text."""
    pos = 0
    while pos < len(text):
        while pos < len(text) and text[pos].isspace():
            pos += 1
        if pos == len(text):
            return ''
        m = _CODEX_STARTUP_OPEN_RE.match(text, pos)
        if not m or m.group(0).endswith('/>'):
            break
        tag = (m.group(1) or m.group(2)).lower()
        end = match_balanced_fn(text, m.end(), _CODEX_STARTUP_TAG_RES[tag])
        if end is None:
            break
        pos = end
    return text[pos:].strip()


def unwrap_claude_pasted_content(text, match_balanced_fn):
    """Unwrap a leading closed Claude <pasted_content> block while keeping unclosed or inner tags intact."""
    m = _CLAUDE_PASTED_OPEN_RE.match(text)
    if not m or m.group(0).endswith('/>'):
        return text
    id_m = _CLAUDE_PASTED_ID_RE.search(m.group(1))
    block_id = next((g for g in id_m.groups() if g is not None), None) if id_m else None
    if block_id is not None:
        esc = re.escape(block_id)
        tag_re = re.compile(
            rf'(?:<pasted_content\b[^>]*\bid=(?:"{esc}"|\'{esc}\'|{esc})(?=[\s/>])[^>]*>'
            rf'|</pasted_content\s+id=(?:"{esc}"|\'{esc}\'|{esc})\s*>)',
            re.IGNORECASE,
        )
    else:
        tag_re = _CLAUDE_PASTED_ANY_TAG_RE
    end = match_balanced_fn(text, m.end(), tag_re)
    if end is None:
        return text
    close_start = text.rfind('</', m.end(), end)
    if close_start < m.end():
        return text
    inner = text[m.end():close_start]
    after = text[end:]
    if not inner.strip() and not after.strip():
        return ''
    return inner.strip('\r\n') + after

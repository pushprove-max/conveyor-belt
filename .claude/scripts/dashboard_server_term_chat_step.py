# SPDX-License-Identifier: Apache-2.0
# Shared step contract, timestamp helpers, and CLI-specific call/result parsers for the
# four transcript normalizers (Claude Code, Codex, OpenCode, Antigravity). Pure stdlib.
import json
import re
from datetime import datetime, timedelta, timezone

from dashboard_server_term_chat_hook import (
    _AGY_HOOK_INJECT_RE,
    _AGY_HOOK_RE,
    _HOOK_BLOCK_FRAME_RE,
    _HOOK_SUFFIX_RE,
    _XML_TAG_RE,
    parse_hook_feedback,
)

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
_STEPS_TOOLS = {
    'update_steps': ('steps', ('title',)),
    'todowrite': ('todos', ('content', 'activeForm')),
    'update_plan': ('plan', ('step',)),
}

_PATCH_FILE_RE = re.compile(r'^\*\*\* (Update|Add|Delete) File:\s*(.+)$', re.MULTILINE)
_TOOLS_CALL_RE = re.compile(r'\btools\.([A-Za-z_][A-Za-z0-9_]*)\s*\(')
# A JavaScript string literal, then any spaces and comments. Each pattern below also matches the character that ends the
# value: without it, the first part of `"a " + b` reads as the whole command.
_JS_LITERAL = (
    r'(?:"((?:\\.|[^"\\])*)"|\'((?:\\.|[^\'\\])*)\'|`([^`$]*)`)'
    r'(?:\s|//[^\r\n]*[\r\n]|/\*(?:[^*]|\*(?!/))*\*/)*'
)
_EXEC_CMD_OBJ_RE = re.compile(
    r'tools\.exec_command\s*\(\s*\{[^{}]*\b(?:cmd|command)\s*:\s*' + _JS_LITERAL + r'[,}]',
    re.DOTALL,
)
_EXEC_CMD_STR_RE = re.compile(r'tools\.exec_command\s*\(\s*' + _JS_LITERAL + r'[,)]', re.DOTALL)
_CODEX_HDR_RE = re.compile(r'^(?:Script completed\b[^\r\n]*|Wall time(?:\s*:|\b)[^\r\n]*)$', re.IGNORECASE)
_CODEX_SCRIPT_DONE_RE = re.compile(r'^\s*Script completed\b', re.IGNORECASE)
_CODEX_OUT_HDR_RE = re.compile(r'^Output:\s*(.*)$', re.IGNORECASE)
_EXIT_CODE_RE = re.compile(r'(?:^|\n)(?:Process exited with code|Command exited with code|Exit code:?|exit_code:?)\s+(\d+)', re.IGNORECASE)
_BG_EXIT_CODE_RE = re.compile(
    r'(?:^|[\s.;:,(\[])(?:process exited with code|command exited with code|exit\s+code:?|exit_code:?)\s+(\d+)\b',
    re.IGNORECASE,
)
_BG_PAREN_CODE_RE = re.compile(
    r'(?:\(\s*(?:exit\s+code|code|status)\s+(\d+)\s*\)|\bwith\s+(?:exit\s+code|code|status)\s+(\d+)\b)',
    re.IGNORECASE,
)
_BG_EXIT_TRAIL_RE = re.compile(
    r'(?:^|[\r\n]+|[ \t]+)(?:process exited with code|command exited with code|exit\s+code:?|exit_code:?)\s+\d+\.?[ \t]*$',
    re.IGNORECASE,
)
_BG_STOP_WORD_RE = re.compile(r'\b(?:stopped|killed|cancelled|canceled|terminated|aborted|sigterm|sigkill)\b', re.IGNORECASE)
_BG_DURATION_RE = re.compile(
    r'\b(?:duration|elapsed|wall\s+time)\s*[:=]\s*(?:(\d+)\s*m\s*)?(\d+(?:\.\d+)?)\s*s\b',
    re.IGNORECASE,
)
_BG_RUNNING_STUB_LINE_RE = re.compile(
    r'^(?:started in background\.?|(?:command (?:is )?(?:still )?)?running in (?:the )?background[^\r\n]*|'
    r'(?:task|command|shell)[_\s]+id\s*[:=]?\s*(?:"[^"]+"|\'[^\']+\'|\S+)\.?)$',
    re.IGNORECASE,
)


def is_bg_running_stub(text):
    """Return True when every non-empty line is a background-running or task-id stub."""
    lines = [ln.strip() for ln in str(text or '').splitlines() if ln.strip()]
    return bool(lines) and all(_BG_RUNNING_STUB_LINE_RE.match(ln) for ln in lines)


def is_bg_launch(output):
    return is_bg_running_stub(output) and bool(extract_bg_task_ids(None, output))


_BG_FAIL_STATUSES = frozenset({'failed', 'error', 'errored', 'crashed'})


def insert_cut_bg_fallbacks(kept, kept_keys, cut_ids, bg_fallbacks, *, min_key=None, max_key=None, trailing_ref=None):
    """Insert quiet failure/stop lines for background completions whose starting step was cut from kept."""
    if not bg_fallbacks or not cut_ids:
        return kept, kept_keys
    latest = {}
    for target_ev, fb_meta, comp_key in bg_fallbacks:
        if id(target_ev) not in cut_ids:
            continue
        if min_key is not None and comp_key < min_key:
            continue
        if max_key is not None and comp_key >= max_key:
            continue
        prev = latest.get(id(target_ev))
        if prev is None or comp_key >= prev[1]:
            latest[id(target_ev)] = (fb_meta, comp_key)
    if not latest:
        return kept, kept_keys
    out_evs, out_keys = list(kept), list(kept_keys)
    for fb_meta, comp_key in sorted(latest.values(), key=lambda x: x[1]):
        pos = len(out_evs)
        for i, k in enumerate(out_keys):
            if k[0] > comp_key:
                pos = i
                break
        if pos < len(out_keys):
            fallback_ref = out_keys[pos][1]
        else:
            fallback_ref = trailing_ref(comp_key) if trailing_ref is not None else comp_key
        out_evs.insert(pos, fb_meta)
        out_keys.insert(pos, (comp_key, fallback_ref))
    return out_evs, out_keys
_BG_TASK_ID_RES = (
    re.compile(r'\btask\s+id\s*[:=]?\s*(?:"([^"]+)"|\'([^\']+)\'|([^\s,.;)\]]+))', re.IGNORECASE),
    re.compile(r'\bbackground\s+(?:command|task|bash|shell)\s+(?:with\s+)?id\s*[:=]?\s*(?:"([^"]+)"|\'([^\']+)\'|([^\s,.;)\]]+))', re.IGNORECASE),
    re.compile(r'\btask_id\s*[:=]\s*(?:"([^"]+)"|\'([^\']+)\'|([^\s,.;)\]]+))', re.IGNORECASE),
    re.compile(r'\bcommand\s+id\s*[:=]\s*(?:"([^"]+)"|\'([^\']+)\'|([^\s,.;)\]]+))', re.IGNORECASE),
    re.compile(r'\brunning\s+in\s+(?:the\s+)?background[^.\r\n]{0,40}?\bid\s*[:=]?\s*(?:"([^"]+)"|\'([^\']+)\'|([^\s,.;)\]]+))', re.IGNORECASE),
)
_BG_TASK_TOKEN_RE = re.compile(r'^(?:[A-Za-z0-9._-]+/)*[A-Za-z0-9._-]*\d[A-Za-z0-9._-]*$')
_BG_TASK_REC_KEYS = ('resumedAgentId', 'agentId', 'task_id', 'taskId', 'background_task_id', 'backgroundTaskId',
                     'shell_id', 'shellId', 'command_id', 'commandId', 'workflowId')
_BG_STOP_TOOL_NAMES = frozenset({'taskstop', 'killshell', 'manage_task', 'kill_task', 'stop_task', 'cancel_task'})
_AGY_HDR_RE = re.compile(r'^(Created At|Completed At):\s*(\S[^\r\n]*)$')
_AGY_NUM_RE = re.compile(r'-?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?')
_AGY_SYS_PREAMBLE_RE = re.compile(
    r'^\s*The following is a\s*<SYSTEM_MESSAGE>\s*not actually sent by the user[^\r\n]*(?:\r?\n)?',
    re.IGNORECASE,
)
_AGY_SYS_TAG_RE = re.compile(r'</?SYSTEM_MESSAGE\b[^>]*>', re.IGNORECASE)
_AGY_MSG_HEAD_RE = re.compile(r'^\[Message\]\s+', re.IGNORECASE)
_AGY_MSG_KV_RE = re.compile(r'^(timestamp|sender|priority)=(\S+)(?:\s+|$)', re.IGNORECASE)
_AGY_TASK_SENDER_RE = re.compile(r'(?:^|/)task-\d+$', re.IGNORECASE)
_AGY_SESSION_ID_RE = re.compile(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
    re.IGNORECASE,
)
_AGY_BG_RUNNING_RE = re.compile(
    r'^background\s+(?:command|task)\s+(?:is\s+)?still\s+running'
    r'(?:\s+after\s+\d+(?:\.\d+)?\s*(?:ms|s|sec|secs|seconds?|m|min|mins|minutes?))?'
    r'(?:\s*[:\-\r\n][\s\S]*|\s*\.?\s*)$',
    re.IGNORECASE,
)
_AGY_TASK_FAIL_RE = re.compile(
    r'(?:^(?:error|failed)\b|\b(?:background\s+(?:command|task)|command|task)\s+(?:has\s+)?(?:failed|crashed|errored)\b)',
    re.IGNORECASE,
)
_AGY_TASK_RES_RE = re.compile(
    r'^Task\s+id\s+(?:"([^"]+)"|\'([^\']+)\'|(\S+))\s+'
    r'(?:was\s+)?(finished|completed|failed|exited|ended|stopped|killed|cancelled|canceled|terminated)'
    r'(?:\s+with\s+result\s*:\s*([\s\S]*)|\s*[:\-]\s*([\s\S]*)|(?:\s*\((?:exit\s+code|code|status)\s*(\d+)\)|\s+with\s+(?:exit\s+code|code|status)\s*(\d+))?([\s\S]*))?$',
    re.IGNORECASE,
)
_AGY_BG_SUMMARY_RE = re.compile(
    r'^background\s+(?:command|task)\s*(?:"([^"]+)"|\'([^\']+)\'|([^\r\n]+?))\s+'
    r'(?:was\s+)?(completed|finished|failed|exited|ended|stopped|killed|cancelled|canceled|terminated)'
    r'(?:\s*\((?:exit\s+code|code|status)\s*(\d+)\)|\s+with\s+(?:exit\s+code|code|status)\s*(\d+))?'
    r'(?:[\s.:]+([\s\S]*))?$',
    re.IGNORECASE,
)
_AGY_AGENT_MSG_RE = re.compile(
    r'^\[?\s*Message from\s+([^\]\r\n:]+?)\s*\]?\s*(?::\s*([\s\S]*)|\r?\n([\s\S]*)|$)',
    re.IGNORECASE,
)
_TASK_NOTIF_WHOLE_RE = re.compile(r'^<task-notification\b[^>]*>((?:(?!<task-notification\b)[\s\S])*)</task-notification>$', re.IGNORECASE)
_TASK_NOTIF_SEARCH_RE = re.compile(
    r'<task-notification\b[^>]*>(?:(?!<task-notification\b)[\s\S])*</task-notification>',
    re.IGNORECASE,
)
_TASK_META_TAG_RE = re.compile(r'<(task-id|tool-use-id|output-file|status|summary|result)\b[^>]*>[\s\S]*?</\1>', re.IGNORECASE)
_TASK_TAG_BODIES = {
    name: re.compile(rf'<{name}\b[^>]*>([\s\S]*?)</{name}>', re.IGNORECASE)
    for name in ('task-id', 'tool-use-id', 'status', 'summary', 'result')
}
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
            return datetime.fromtimestamp(secs, tz=timezone(timedelta(0))).isoformat().replace('+00:00', 'Z')  # Python 3.9+; ruff 0.17 enables UP017 by default
        except (OSError, OverflowError, ValueError):
            return None
    return value if isinstance(value, str) else None


def _iso_sec(value):
    if isinstance(value, (int, float)) and not isinstance(value, bool):
        return value / 1000.0 if value > 1e11 else float(value)
    if isinstance(value, str) and value:
        try:
            dt = datetime.fromisoformat(value[:-1] + '+00:00' if value.endswith('Z') else value)
            return (dt if dt.tzinfo else dt.replace(tzinfo=timezone(timedelta(0)))).timestamp()  # Python 3.9+; ruff 0.17 enables UP017 by default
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


def _codex_commands(code):
    """The commands of the exec_command calls in code, or [] when one of them is not a literal."""
    cmds = []
    for call in _TOOLS_CALL_RE.finditer(code):
        if call.group(1) != 'exec_command':
            continue
        m = _EXEC_CMD_OBJ_RE.match(code, call.start()) or _EXEC_CMD_STR_RE.match(code, call.start())
        cmd = _unescape_js_literal(*m.groups()).strip() if m else ''
        if not cmd:
            return []
        cmds.append(cmd)
    return cmds


def parse_codex_exec_code(tool_input):
    """Classify Codex exec JS code into (command or script label, is_script, code_text)."""
    obj = _as_input_obj(tool_input)
    if obj is not None:
        code = _first_str(obj, ('code', 'input', 'cmd', 'command'))
    elif isinstance(tool_input, str):
        code = tool_input
    else:
        code = ''
    names = _TOOLS_CALL_RE.findall(code)
    unique = list(dict.fromkeys(names))
    cmds = _codex_commands(code)
    if len(names) == 1 and cmds:
        return cmds[0], False, code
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


def _step_command(low, tool_input):
    """The whole command of a run step of the tool low (each command of a Codex script, in lines), or '' when it has none."""
    if low == 'exec':
        return '\n'.join(_codex_commands(parse_codex_exec_code(tool_input)[2]))
    if low not in _RUN_TOOLS:
        return ''
    obj = _as_input_obj(tool_input)
    cmd = _first_str(obj, ('command', 'CommandLine', 'cmd'))
    if not cmd and isinstance(tool_input, str) and obj is None:
        cmd = tool_input
    return cmd.strip()


def record_checklist(ev):
    fields = _STEPS_TOOLS.get(str(ev.get('tool') or '').strip().lower())
    if not fields:
        return
    key, titles = fields
    items = (_as_input_obj(ev.get('input')) or {}).get(key)
    if not isinstance(items, list):
        return
    steps = []
    for item in items:
        title = _one_line(_first_str(item, titles))
        status = _first_str(item, ('status',)).strip().lower()
        if status == 'completed':
            status = 'done'
        if not title or status not in ('done', 'in_progress', 'pending', 'skipped', 'failed'):
            return  # Keep malformed calls in the ordinary tool fold with their input.
        steps.append({'title': title, 'status': status})
        if len(steps) == 20:
            break
    if steps:
        ev['steps'] = steps


def record_step_details(ev):
    """Keep checklist items and the whole command when its label is a description or a cut line."""
    cmd = _step_command(str(ev.get('tool') or '').strip().lower(), ev.get('input'))
    if cmd and cmd != ev.get('label'):
        ev['command'] = cmd
    record_checklist(ev)


def step_kind_and_label(tool_name, tool_input):
    """Return canonical (stepKind, label) for any CLI tool call."""
    raw_name = str(tool_name or '').strip()
    low = raw_name.lower()
    obj = _as_input_obj(tool_input)
    if low == 'exec':
        label, is_script, _ = parse_codex_exec_code(tool_input)
        return 'run', label if is_script else _one_line(label)
    if low in _RUN_TOOLS:
        desc = _first_str(obj, ('description', 'Description', 'toolSummary', 'summary'))
        return 'run', (_one_line(desc) or _one_line(_step_command(low, tool_input)) or humanize_tool_name(raw_name) or 'Command')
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


def bg_command_line(status, exit_code=None):
    word = 'stopped' if status == 'stopped' else 'failed'
    if type(exit_code) is int:
        return f'Background command {word} (exit code {exit_code})'
    return f'Background command {word}'


def _extract_bg_exit_code(text, *, fallback_paren=True, raw_status=''):
    s = str(text or '')
    code = None
    matches = _BG_EXIT_CODE_RE.findall(s)
    if matches:
        code = int(matches[-1])
    elif fallback_paren:
        pmatches = _BG_PAREN_CODE_RE.findall(s)
        if pmatches:
            last = pmatches[-1]
            code = int(last[0] or last[1])
    if code == 0 and str(raw_status or '').strip().lower() in _BG_FAIL_STATUSES:
        return None
    return code


def _extract_bg_duration(text):
    m = _BG_DURATION_RE.search(str(text or ''))
    if not m:
        return None
    mins = int(m.group(1)) if m.group(1) else 0
    return round(mins * 60 + float(m.group(2)), 3)


def bg_status(exit_code, raw_status='', text='', *, was_stopped=False):
    rs = str(raw_status or '').strip().lower()
    is_stop_status = rs in ('stopped', 'killed', 'cancelled', 'canceled', 'terminated', 'aborted') or bool(_BG_STOP_WORD_RE.search(rs))
    is_fail_status = rs in _BG_FAIL_STATUSES
    if exit_code == 0:
        if is_stop_status:
            return 'stopped'
        return 'error' if is_fail_status else 'ok'
    if type(exit_code) is int and exit_code != 0:
        if exit_code in (137, 143) and (was_stopped or is_stop_status or _BG_STOP_WORD_RE.search(str(text or ''))):
            return 'stopped'
        return 'error'
    if is_stop_status or was_stopped:
        return 'stopped'
    if is_fail_status:
        return 'error'
    return 'ok'


def extract_bg_task_ids(rec, text=''):
    """Extract background task/command/shell IDs from a tool result record or text."""
    ids = []
    seen = set()

    def _add(val):
        if not isinstance(val, str):
            return
        tok = val.strip()
        if not tok or tok in seen:
            return
        seen.add(tok)
        ids.append(tok)

    if isinstance(rec, dict):
        for key in _BG_TASK_REC_KEYS:
            _add(rec.get(key))
    raw = str(text or '')
    for pat in _BG_TASK_ID_RES:
        for m in pat.finditer(raw):
            quoted = m.group(1) or m.group(2)
            bare = m.group(3)
            if quoted:
                _add(quoted)
            elif bare and _BG_TASK_TOKEN_RE.fullmatch(bare):
                _add(bare)
    return ids


def extract_stopped_task_id(tool_name, tool_input):
    """Return target task/shell ID if tool_name/tool_input stops or kills a background task."""
    low = str(tool_name or '').strip().lower()
    if low not in _BG_STOP_TOOL_NAMES:
        return None
    obj = _as_input_obj(tool_input)
    if not isinstance(obj, dict):
        return None
    if low == 'manage_task':
        action = str(obj.get('Action') or obj.get('action') or '').strip().lower()
        if action not in ('kill', 'stop', 'cancel'):
            return None
    return _first_str(obj, ('TaskId', 'task_id', 'taskId', 'shell_id', 'shellId', 'id')).strip() or None


def _strip_bg_output(body, task_id=''):
    lines = str(body or '').replace('\r\n', '\n').splitlines()
    out_lines = []
    for line in lines:
        s = line.strip()
        if not s:
            if out_lines:
                out_lines.append('')
            continue
        if task_id and s == task_id:
            continue
        out_lines.append(line)
    cleaned = '\n'.join(out_lines).strip()
    cleaned = _BG_EXIT_TRAIL_RE.sub('', cleaned).strip()
    return cleaned


def _parse_agy_msg_envelope(text):
    if not _AGY_MSG_HEAD_RE.match(text):
        return None
    rest = _AGY_MSG_HEAD_RE.sub('', text, count=1)
    env = {'ts': None, 'sender': None, 'priority': None, 'content': ''}
    while True:
        km = _AGY_MSG_KV_RE.match(rest)
        if not km:
            break
        env[km.group(1).lower() if km.group(1).lower() != 'timestamp' else 'ts'] = km.group(2)
        rest = rest[km.end():]
    if rest.lower().startswith('content='):
        env['content'] = rest[len('content='):].strip()
        return env
    if not rest and env['sender']:
        return env
    return None


def _clean_agy_sender(raw_sender):
    return ' '.join(_XML_TAG_RE.sub('', str(raw_sender or '')).split())


def _agy_sender_ev(clean_sender, body):
    if _AGY_TASK_SENDER_RE.search(clean_sender):
        return None
    label = 'a helper' if _AGY_SESSION_ID_RE.fullmatch(clean_sender) else clean_sender
    return 'agent-message', f'Message from {label}', body


def clean_agy_system_text(raw):
    """Strip Antigravity SYSTEM_MESSAGE preamble and XML tags."""
    cleaned = _AGY_SYS_PREAMBLE_RE.sub('', str(raw or '').replace('\r\n', '\n'))
    cleaned = _AGY_SYS_TAG_RE.sub('', cleaned)
    return _XML_TAG_RE.sub('', cleaned).strip()


def parse_agy_bg_message(raw, *, sender=None):
    """Parse an Antigravity background command SYSTEM_MESSAGE into a normalized dict, or None."""
    cleaned = clean_agy_system_text(raw)
    if not cleaned:
        return None
    env = _parse_agy_msg_envelope(cleaned)
    msg_ts = _iso_ts(env['ts']) if env else None
    msg_sender = (env['sender'] if env and env['sender'] else (str(sender).strip() if sender else ''))
    content = env['content'] if env else cleaned
    if _AGY_BG_RUNNING_RE.match(content):
        return None
    tm = _AGY_TASK_RES_RE.fullmatch(content)
    if tm:
        task_id = (tm.group(1) or tm.group(2) or tm.group(3) or '').strip()
        raw_status = tm.group(4) or ''
        body = tm.group(5) if tm.group(5) is not None else (tm.group(6) if tm.group(6) is not None else (tm.group(9) or ''))
        explicit_code = tm.group(7) or tm.group(8)
        code = int(explicit_code) if explicit_code is not None else _extract_bg_exit_code(body, raw_status=raw_status)
        return {
            'task_id': task_id or msg_sender,
            'tool_use_id': '',
            'exit_code': code,
            'raw_status': raw_status,
            'raw_text': content,
            'output': _strip_bg_output(body, task_id or msg_sender),
            'ts': msg_ts,
            'duration_sec': _extract_bg_duration(body),
        }
    sm = _AGY_BG_SUMMARY_RE.fullmatch(content)
    if sm:
        raw_status = sm.group(4) or ''
        explicit_code = sm.group(5) or sm.group(6)
        rest = sm.group(7) or ''
        code = int(explicit_code) if explicit_code is not None else _extract_bg_exit_code(rest, raw_status=raw_status)
        return {
            'task_id': msg_sender if _AGY_TASK_SENDER_RE.search(msg_sender) else '',
            'tool_use_id': '',
            'exit_code': code,
            'raw_status': raw_status,
            'raw_text': content,
            'output': _strip_bg_output(rest, msg_sender),
            'ts': msg_ts,
            'duration_sec': _extract_bg_duration(rest),
        }
    if msg_sender and _AGY_TASK_SENDER_RE.search(msg_sender):
        is_fail = bool(_AGY_TASK_FAIL_RE.search(content))
        raw_status = 'failed' if is_fail else ''
        code = _extract_bg_exit_code(content, raw_status=raw_status)
        if code is not None or is_fail or _BG_STOP_WORD_RE.search(content):
            return {
                'task_id': msg_sender,
                'tool_use_id': '',
                'exit_code': code,
                'raw_status': raw_status,
                'raw_text': content,
                'output': _strip_bg_output(content, msg_sender),
                'ts': msg_ts,
                'duration_sec': _extract_bg_duration(content),
            }
    return None


def parse_task_notification_info(raw):
    """Parse a <task-notification> XML block into a normalized background-completion dict."""
    s = str(raw or '').strip()
    m = _TASK_NOTIF_WHOLE_RE.fullmatch(s)
    inner = m.group(1) if m else s

    def _tag(name):
        tm = _TASK_TAG_BODIES[name].search(inner)
        return ' '.join(_XML_TAG_RE.sub('', tm.group(1)).split()) if tm else ''

    def _tag_raw(name):
        tm = _TASK_TAG_BODIES[name].search(inner)
        return _XML_TAG_RE.sub('', tm.group(1)).strip() if tm else ''

    task_id = _tag('task-id')
    tool_use_id = _tag('tool-use-id')
    raw_status = _tag('status')
    summary = _tag('summary')
    result_text = _tag_raw('result')
    extra = _XML_TAG_RE.sub('', _TASK_META_TAG_RE.sub('', inner))
    extra_clean = '\n'.join(ln.strip() for ln in extra.splitlines() if ln.strip())
    raw_text = '\n'.join(part for part in (summary, result_text, extra_clean) if part)
    code = _extract_bg_exit_code(summary)
    if code is None:
        code = _extract_bg_exit_code(extra_clean, raw_status=raw_status)
    if code is None:
        code = _extract_bg_exit_code(result_text, raw_status=raw_status)
    if result_text or extra_clean:
        output = '\n'.join(part for part in (result_text, extra_clean) if part)
        output = _strip_bg_output(output, task_id)
    else:
        output = ''
    return {
        'task_id': task_id,
        'tool_use_id': tool_use_id,
        'exit_code': code,
        'raw_status': raw_status,
        'raw_text': raw_text,
        'output': output,
        'ts': None,
        'duration_sec': _extract_bg_duration(raw_text),
    }


def apply_bg_completion(events, by_id, bg_tasks, stopped_tasks, origins, start, eid, ts, bg_info, *, meta_fn, touch_fn,
                        allow_bg_update=False, bg_fallbacks=None):
    """Match a background command completion to its starting step, or emit a quiet failure/stop line."""
    task_id = bg_info.get('task_id') or ''
    call_id = bg_info.get('tool_use_id') or (bg_tasks.get(task_id) if bg_tasks and task_id else '')
    if not call_id and task_id and by_id is not None and f'tool:{task_id}' in by_id:
        call_id = task_id
    was_stopped = bool(
        (stopped_tasks and task_id and task_id in stopped_tasks)
        or (stopped_tasks and call_id and call_id in stopped_tasks)
    )
    code = bg_info.get('exit_code')
    status = bg_status(code, bg_info.get('raw_status') or '', bg_info.get('raw_text') or '', was_stopped=was_stopped)
    is_error = status == 'error'
    out = bg_info.get('output') or ''
    end_ts = bg_info.get('ts') or ts
    dur = bg_info.get('duration_sec')
    if call_id and by_id is not None and f'tool:{call_id}' in by_id:
        ev = by_id[f'tool:{call_id}']
        ev['rev'] = max(ev.get('rev', 1) + 1, 3)
        prev_out = (ev.get('output') or '').strip()
        if out or not prev_out or is_bg_running_stub(prev_out):
            ev['output'] = out
            ev['text'] = out
        ev['isError'] = is_error
        ev['status'] = status
        if type(code) is int:
            ev['exitCode'] = code
        if dur is not None:
            ev['durationSec'] = round(dur, 3)
        else:
            t0, t1 = _iso_sec(ev.get('ts')), _iso_sec(end_ts)
            if t0 is not None and t1 is not None and t1 >= t0:
                ev['durationSec'] = round(t1 - t0, 3)
        if touch_fn is not None:
            touch_fn(origins, ev, start)
        if bg_fallbacks is not None and status != 'ok':
            extra = {'status': status}
            if type(code) is int:
                extra['exitCode'] = code
            fb = meta_fn(eid, end_ts, 'task-notification', bg_command_line(status, code), out, **extra)
            bg_fallbacks.append((ev, fb, start))
        return ev
    if call_id and allow_bg_update:
        # Starting step sits before the incremental cursor window: let the client merge into it,
        # hide a success if unloaded, or show a quiet failed/stopped line if unloaded.
        ev = {
            'id': f'tool:{call_id}', 'kind': 'tool', 'rev': 3, 'role': 'assistant',
            'ts': end_ts, 'callId': call_id, 'tool': '', 'bgUpdate': True,
            'output': out, 'isError': is_error, 'status': status, 'text': out,
        }
        if type(code) is int:
            ev['exitCode'] = code
        if dur is not None:
            ev['durationSec'] = round(dur, 3)
        if by_id is not None:
            by_id[ev['id']] = ev
        events.append(ev)
        return ev
    if status == 'ok':
        return None
    extra = {'status': status}
    if type(code) is int:
        extra['exitCode'] = code
    ev = meta_fn(eid, end_ts, 'task-notification', bg_command_line(status, code), out, **extra)
    events.append(ev)
    return ev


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
    # A later SYSTEM_MESSAGE brings the result of a running command.
    status = 'error' if is_error else ('running' if rec_status == 'RUNNING' else 'ok')
    fallback_ts = _iso_ts(rec.get('created_at') or rec.get('timestamp') or rec.get('ts'))
    hdr_start = _iso_ts(created_hdr)
    hdr_end = _iso_ts(completed_hdr)
    start_ts = hdr_start or fallback_ts
    end_ts = hdr_end or fallback_ts
    return body, is_error, status, start_ts, end_ts, bool(hdr_start and hdr_end)


def parse_agy_system_message(raw, *, sender=None, session_repo=None):
    """Parse Antigravity SYSTEM_MESSAGE into (metaType, headline, detail) or None when empty/hidden."""
    cleaned = clean_agy_system_text(raw)
    if not cleaned:
        return None
    bg = parse_agy_bg_message(raw, sender=sender)
    if bg is not None:
        code = bg['exit_code']
        st = bg_status(code, bg['raw_status'], bg['raw_text'])
        if st == 'ok':
            return None
        return 'task-notification', bg_command_line(st, code), bg['output']
    env = _parse_agy_msg_envelope(cleaned)
    if env:
        if _AGY_BG_RUNNING_RE.match(env['content']):
            return None
        clean_sender = _clean_agy_sender(env['sender'])
        if clean_sender:
            return _agy_sender_ev(clean_sender, env['content'])
    if _AGY_BG_RUNNING_RE.match(cleaned):
        return None
    clean_sender = _clean_agy_sender(sender)
    if clean_sender:
        return _agy_sender_ev(clean_sender, cleaned)
    am = _AGY_AGENT_MSG_RE.fullmatch(cleaned)
    if am:
        clean_name = _clean_agy_sender(am.group(1))
        if clean_name:
            return _agy_sender_ev(clean_name, (am.group(2) if am.group(2) is not None else (am.group(3) or '')).strip())
    ihm = _AGY_HOOK_INJECT_RE.fullmatch(cleaned)
    if ihm:
        norm_name = _HOOK_SUFFIX_RE.sub('', ' '.join(ihm.group(1).split())).strip()
        if norm_name.split(':', 1)[0].strip().lower() == 'sessionstart':
            return None
        raw_body = ihm.group(2) if ihm.group(2) is not None else (ihm.group(3) or '')
        parsed = parse_hook_feedback(raw_body, hook_name=norm_name, session_repo=session_repo)
        return ('hook', parsed[0], parsed[1]) if parsed is not None else None
    hm = _AGY_HOOK_RE.fullmatch(cleaned)
    if hm:
        name = ' '.join((hm.group(1) or hm.group(2) or '').split())
        if name:
            raw_body = hm.group(3) if hm.group(3) is not None else (hm.group(4) or '')
            norm_name = _HOOK_SUFFIX_RE.sub('', name).strip()
            if norm_name.split(':', 1)[0].strip().lower() == 'sessionstart':
                return None
            parsed = parse_hook_feedback(raw_body, hook_name=norm_name, session_repo=session_repo)
            if parsed is None:
                return None
            return 'hook', parsed[0], parsed[1]
    if _HOOK_BLOCK_FRAME_RE.match(cleaned):
        parsed = parse_hook_feedback(cleaned, session_repo=session_repo)
        if parsed is None:
            return None
        return 'hook', parsed[0], parsed[1]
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

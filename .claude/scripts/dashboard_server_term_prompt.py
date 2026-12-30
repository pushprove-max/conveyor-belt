# SPDX-License-Identifier: Apache-2.0
"""Pure-stdlib canonical prompt parser, validator, and quiet-Codex extractor for GET /api/terms/<id>/chat."""
import hashlib
import json
import re
import time
from collections import deque

from dashboard_term_state import (
    _AGENTS,
    _PERMISSION,
    _PROMPT,
    TERM_QUIET_PANE_SEC,
    _sanitize_agent_text,
    _term_epoch,
    _term_permission_output,
)

TERM_CHAT_PROMPT_ID_RE = re.compile(r'^[A-Za-z0-9._:-]{1,128}$')
TERM_CHAT_CHOICE_ID_RE = re.compile(r'^[A-Za-z0-9._:-]{1,64}$')
TERM_CHAT_PROMPT_MAX_BYTES = 4096
TERM_CHAT_PROMPT_WIRE_MAX_BYTES = 64 * 1024
TERM_CHAT_PROMPT_CHOICES_MAX = 12
TERM_CHAT_PROMPT_KINDS = frozenset({'permission', 'question', 'pick'})
TERM_CHAT_PROMPT_CLIS = frozenset({'claude', 'codex', 'opencode', 'antigravity', 'foreman'})
TERM_CHAT_PROMPT_SEP = '\n\x1e\n'
TERM_CHAT_PROMPT_META_FMT = (
    '#{@conveyor_agent_state}\t#{@conveyor_agent_detail}\t#{@conveyor_agent_at}\t'
    '#{window_activity}\t#{pane_current_command}\t#{@conveyor_agent_prompt_rev}\t'
    '#{@conveyor_agent_prompt}'
)
_CODEX_CHOICE_RE = re.compile(r'^(?:[>›❯●*]\s*)?([1-9][0-9]*)\.\s+(.+)$')
_CODEX_CMD_RE = re.compile(r'^(?:Run command|Command|\$):\s*(.+)$|^\$\s+(.+)$', re.IGNORECASE)
_CODEX_FOOTER_RE = re.compile(r'^(?:Press enter to confirm|Esc to cancel|Use arrow keys|Enter to confirm)', re.IGNORECASE)


def parse_prompt_meta(line):
    """Parse one TERM_CHAT_PROMPT_META_FMT line (7 tab-delimited fields; prompt JSON may follow field 6)."""
    if not isinstance(line, str) or not line:
        return None
    raw = line.removesuffix('\n')
    if not raw or '\n' in raw or '\r' in raw:
        return None
    parts = raw.split('\t', 6)
    if len(parts) < 6:
        return None
    parts += [''] * (7 - len(parts))
    rev_raw = parts[5]
    return {
        'state': parts[0],
        'detail': parts[1],
        'at': parts[2],
        'active': parts[3],
        'command': parts[4],
        'promptRev': int(rev_raw) if rev_raw.isascii() and rev_raw.isdigit() else 0,
        'promptRaw': parts[6],
    }


def normalize_prompt(raw):
    """Validate and normalize a structured prompt dict or JSON string into the canonical Chat API schema."""
    if isinstance(raw, str):
        if not raw or len(raw.encode('utf-8')) > TERM_CHAT_PROMPT_MAX_BYTES:
            return None
        try:
            obj = json.loads(raw)
        except ValueError:
            return None
    elif isinstance(raw, dict):
        obj = raw
    else:
        return None
    if not isinstance(obj, dict):
        return None
    pid = obj.get('id')
    rev = obj.get('rev')
    kind = obj.get('kind')
    cli = obj.get('cli')
    if not (isinstance(pid, str) and TERM_CHAT_PROMPT_ID_RE.fullmatch(pid)):
        return None
    if type(rev) is not int or rev < 1:
        return None
    if kind not in TERM_CHAT_PROMPT_KINDS or cli not in TERM_CHAT_PROMPT_CLIS:
        return None
    multi = obj.get('multiSelect', False)
    allow_other = obj.get('allowOther', False)
    if type(multi) is not bool or type(allow_other) is not bool:
        return None
    raw_choices = obj.get('choices', [])
    if not isinstance(raw_choices, list):
        return None
    choices = []
    for item in raw_choices[:TERM_CHAT_PROMPT_CHOICES_MAX]:
        if not isinstance(item, dict):
            return None
        cid = item.get('id')
        label = _sanitize_agent_text(item.get('label', ''), max_bytes=200)
        desc = _sanitize_agent_text(item.get('description', ''), max_bytes=200)
        if not (isinstance(cid, str) and TERM_CHAT_CHOICE_ID_RE.fullmatch(cid)) or not label:
            return None
        choices.append({'id': cid, 'label': label, 'description': desc})
    title = _sanitize_agent_text(obj.get('title', ''), max_bytes=120)
    command = _sanitize_agent_text(obj.get('command', ''), max_bytes=500)
    body = _sanitize_agent_text(obj.get('body', ''), max_bytes=800)
    if not title:
        title = 'Permission requested' if kind == 'permission' else ('Question' if kind == 'question' else 'Select an option')
    return {
        'id': pid,
        'rev': rev,
        'kind': kind,
        'cli': cli,
        'title': title,
        'command': command,
        'body': body,
        'choices': choices,
        'multiSelect': multi,
        'allowOther': allow_other,
    }


def _effective_codex(prompt_meta, meta):
    cli = (meta or {}).get('foremanCli') or (meta or {}).get('cli') or ''
    cmd = (prompt_meta or {}).get('command') or ''
    return cli == 'codex' or cmd == 'codex' or cmd.startswith('codex-')


def _quiet_codex_candidate(prompt_meta, meta, now_ts):
    state = prompt_meta['state']
    kind = (meta or {}).get('kind') or ''
    is_working = state == 'working' or (state not in ('idle', 'working', 'done', 'waiting') and kind in _AGENTS)
    active = _term_epoch(prompt_meta['active'])
    return (
        is_working
        and _effective_codex(prompt_meta, meta)
        and active is not None
        and now_ts - active >= TERM_QUIET_PANE_SEC
    )


def needs_prompt_screen(prompt_meta, meta, now=None):
    """Return True when resolving the prompt requires inspecting the active pane's current screen."""
    if not prompt_meta:
        return False
    now_ts = time.time() if now is None else now
    updated = _term_epoch(prompt_meta['at'])
    active = _term_epoch(prompt_meta['active'])
    stored = normalize_prompt(prompt_meta['promptRaw']) if prompt_meta['promptRaw'] else None
    if stored is not None:
        item = {'agentState': prompt_meta['state'], 'agentDetail': stored['kind']}
        return _term_permission_output(item, updated, active)
    return _quiet_codex_candidate(prompt_meta, meta, now_ts)


def _extract_codex_choices(lines):
    runs = []
    cur = []
    for idx, line in enumerate(lines):
        m = _CODEX_CHOICE_RE.match(line)
        if not m:
            if cur:
                runs.append(cur)
                cur = []
            continue
        num = int(m.group(1))
        if num == 1:
            if cur:
                runs.append(cur)
            cur = []
        elif not cur or num != len(cur) + 1:
            if cur:
                runs.append(cur)
                cur = []
            continue
        label = _sanitize_agent_text(m.group(2), max_bytes=200)
        if label and len(cur) < TERM_CHAT_PROMPT_CHOICES_MAX:
            cur.append((idx, {'id': str(num), 'label': label, 'description': ''}))
    if cur:
        runs.append(cur)
    if not runs:
        return [], set()
    chosen = runs[-1]
    return [c for _, c in chosen], {i for i, _ in chosen}


def extract_codex_prompt(screen, prompt_rev=0):
    """Extract a canonical Codex approval prompt from a quiet pane screen, or None if not recognized."""
    if not isinstance(screen, str) or not screen:
        return None
    lines = list(deque((line.strip() for line in screen.splitlines() if line.strip()), maxlen=12))
    if not lines or not any(_PERMISSION.search(line) for line in lines):
        return None
    choices, choice_idxs = _extract_codex_choices(lines)
    clean_lines = [_sanitize_agent_text(line, max_bytes=500) for line in lines]
    command = ''
    body_lines = []
    title = ''
    for idx, text in enumerate(clean_lines):
        if idx in choice_idxs or not text or _CODEX_FOOTER_RE.match(text):
            continue
        cmd_m = _CODEX_CMD_RE.match(text)
        if cmd_m and not command:
            command = _sanitize_agent_text(cmd_m.group(1) or cmd_m.group(2), max_bytes=500)
            continue
        if not title and ('?' in text or _PERMISSION.search(text)):
            title = _sanitize_agent_text(text, max_bytes=120)
            continue
        body_lines.append(text)
    if not title:
        title = 'Codex approval'
    body = _sanitize_agent_text(' '.join(body_lines[-6:]), max_bytes=800)
    norm_block = '\n'.join([title, command, body, *(f"{c['id']}:{c['label']}" for c in choices)])
    pid = 'codex:' + hashlib.sha256(norm_block.encode()).hexdigest()[:16]
    rev_digest = hashlib.sha256(f'{prompt_rev}\0{pid}\0{norm_block}'.encode()).hexdigest()
    rev = 1 + (int(rev_digest[:8], 16) % 999999999)
    return {
        'id': pid,
        'rev': rev,
        'kind': 'permission',
        'cli': 'codex',
        'title': title,
        'command': command,
        'body': body,
        'choices': choices,
        'multiSelect': False,
        'allowOther': False,
    }


def _screen_has_prompt(screen):
    if not isinstance(screen, str) or not screen:
        return False
    lines = deque((line.strip() for line in screen.splitlines() if line.strip()), maxlen=12)
    return any(_PERMISSION.search(line) or _PROMPT.search(line) for line in lines)


def resolve_active_prompt(prompt_meta, meta=None, *, screen=None, now=None):
    """Resolve the active pane's canonical prompt object, clearing stale/resumed permission prompts."""
    if not prompt_meta:
        return None
    now_ts = time.time() if now is None else now
    updated = _term_epoch(prompt_meta['at'])
    active = _term_epoch(prompt_meta['active'])
    stored = normalize_prompt(prompt_meta['promptRaw']) if prompt_meta['promptRaw'] else None
    if stored is not None:
        if prompt_meta['state'] != 'waiting':
            return None
        item = {'agentState': prompt_meta['state'], 'agentDetail': stored['kind']}
        if _term_permission_output(item, updated, active) and screen is not None and not _screen_has_prompt(screen):
            return None
        return stored
    if _quiet_codex_candidate(prompt_meta, meta, now_ts):
        return extract_codex_prompt(screen, prompt_rev=prompt_meta['promptRev'])
    return None

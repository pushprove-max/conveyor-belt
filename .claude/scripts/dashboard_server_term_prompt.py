# SPDX-License-Identifier: Apache-2.0
"""Canonical hook and screen prompts for GET /api/terms/<id>/chat."""
import hashlib
import json
import re
import time
from collections import deque

from dashboard_server_term_chat_codex import codex_answer_focused
from dashboard_term_state import (
    _AGENTS,
    _PERMISSION,
    _PROMPT,
    _UNSAFE_TEXT_RE,
    TERM_QUIET_PANE_SEC,
    _sanitize_agent_text,
    _term_epoch,
    _term_permission_output,
    startup_menu,
)

TERM_PANE_ID_RE = re.compile(r'^%[0-9]+$')
TERM_CHAT_PROMPT_ID_RE = re.compile(r'^[A-Za-z0-9._:-]{1,128}$')
TERM_CHAT_CHOICE_ID_RE = re.compile(r'^[A-Za-z0-9._:-]{1,64}$')
TERM_CHAT_PROMPT_MAX_BYTES = 16384
TERM_CHAT_PROMPT_WIRE_MAX_BYTES = 64 * 1024
TERM_CHAT_PROMPT_CHOICES_MAX = 12
TERM_CHAT_PROMPT_QUESTIONS_MAX = 4
TERM_CHAT_PROMPT_KINDS = frozenset({'permission', 'question', 'pick'})
TERM_CHAT_PROMPT_CLIS = frozenset({'claude', 'codex', 'opencode', 'antigravity', 'foreman'})
TERM_CHAT_PROMPT_ACTIONS = frozenset({'allow_once', 'allow_session', 'deny', 'submit', 'cancel'})
TERM_CHAT_PROMPT_TEXT_MAX_BYTES = 500
# The body of a question or a pick: hooks/term-state.sh and terminal-chat-prompt.js use the same limit and ending.
TERM_CHAT_QUESTION_MAX_CHARS = 8000
TERM_CHAT_QUESTION_MORE = '…\nThe rest is in Term.'
TERM_CHAT_PROMPT_SEP = '\n\x1e\n'
TERM_CHAT_PROMPT_META_FMT = (
    '#{@conveyor_agent_state}\t#{@conveyor_agent_detail}\t#{@conveyor_agent_at}\t'
    '#{window_activity}\t#{pane_current_command}\t#{@conveyor_agent_prompt_rev}\t'
    '#{@conveyor_agent_prompt}'
)
_CODEX_CHOICE_RE = re.compile(r'^(?:[>›❯●*]\s*)?([1-9][0-9]*)\.\s+(.+)$')
_CODEX_CMD_RE = re.compile(r'^(?:Run command|Command|\$):\s*(.+)$|^\$\s+(.+)$', re.IGNORECASE)
_CODEX_FOOTER_RE = re.compile(r'^(?:Press enter to confirm|Esc to cancel|Use arrow keys|Enter to confirm)', re.IGNORECASE)
_ALLOW_SESSION_RE = re.compile(r"\b(?:session|always|don'?t\s+ask|remember)\b", re.IGNORECASE)
_ALLOW_ONCE_RE = re.compile(r'\b(?:yes|allow|approve|proceed|accept)\b', re.IGNORECASE)
_DENY_LABEL_RE = re.compile(r'^\s*(?:no\b|deny\b|reject\b|cancel\b|decline\b)', re.IGNORECASE)


def _parse_reply_choices_and_text(raw_choices, raw_text):
    if not isinstance(raw_choices, list) or len(raw_choices) > TERM_CHAT_PROMPT_CHOICES_MAX:
        return None
    choices = []
    seen = set()
    for cid in raw_choices:
        if not (isinstance(cid, str) and TERM_CHAT_CHOICE_ID_RE.fullmatch(cid)) or cid in seen:
            return None
        seen.add(cid)
        choices.append(cid)
    if not isinstance(raw_text, str):
        return None
    if raw_text and (len(raw_text.encode('utf-8')) > TERM_CHAT_PROMPT_TEXT_MAX_BYTES or _UNSAFE_TEXT_RE.search(raw_text)):
        return None
    return choices, raw_text.strip()


def _parse_reply_body(body):
    """Strict semantic allowlist parser for POST /api/terms/<id>/chat/reply (rejects raw keys)."""
    if not isinstance(body, dict):
        return None
    if not (set(body) <= {'promptId', 'rev', 'action', 'choices', 'text', 'answers', 'paneId'}):
        return None
    prompt_id = body.get('promptId')
    rev = body.get('rev')
    action = body.get('action')
    if not (isinstance(prompt_id, str) and TERM_CHAT_PROMPT_ID_RE.fullmatch(prompt_id)):
        return None
    if type(rev) is not int or rev < 1:
        return None
    if not (isinstance(action, str) and action in TERM_CHAT_PROMPT_ACTIONS):
        return None
    has_answers = 'answers' in body
    if has_answers and ('choices' in body or 'text' in body):
        return None
    answers = None
    choices = []
    text = ''
    if has_answers:
        raw_answers = body.get('answers')
        if not isinstance(raw_answers, list) or not (1 <= len(raw_answers) <= TERM_CHAT_PROMPT_QUESTIONS_MAX):
            return None
        answers = []
        for item in raw_answers:
            if not isinstance(item, dict) or not (set(item) <= {'choices', 'text'}):
                return None
            parsed_item = _parse_reply_choices_and_text(item.get('choices', []), item.get('text', ''))
            if parsed_item is None:
                return None
            ic, it = parsed_item
            answers.append({'choices': ic, 'text': it})
    else:
        parsed_ct = _parse_reply_choices_and_text(body.get('choices', []), body.get('text', ''))
        if parsed_ct is None:
            return None
        choices, text = parsed_ct
    pane_id = body.get('paneId')
    if pane_id is not None and not (isinstance(pane_id, str) and TERM_PANE_ID_RE.fullmatch(pane_id)):
        return None
    return {
        'promptId': prompt_id,
        'rev': rev,
        'action': action,
        'choices': choices,
        'text': text,
        'answers': answers,
        'paneId': pane_id,
    }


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


def _question_body(question):
    text = _sanitize_agent_text(question.get('body', ''), keep_newlines=True)
    if len(text) > TERM_CHAT_QUESTION_MAX_CHARS:
        text = text[:TERM_CHAT_QUESTION_MAX_CHARS - len(TERM_CHAT_QUESTION_MORE)].rstrip() + TERM_CHAT_QUESTION_MORE
        return {'body': text, 'bodyCut': True}
    if 'bodyCut' in question:
        if question['bodyCut'] is not True or not text.endswith(TERM_CHAT_QUESTION_MORE):
            return None
        return {'body': text, 'bodyCut': True}
    return {'body': text}


def prompt_asks(prompt, question):
    """Whether a prompt asks that question, in its whole text. Of a body that hooks/term-state.sh cut, its bodySha tells:
    the session writes the body, so the ending of a cut proves nothing."""
    text = _sanitize_agent_text(question, keep_newlines=True)
    if 'bodySha' in prompt:
        return prompt['bodySha'] == hashlib.sha256(text.encode('utf-8')).hexdigest()
    return prompt['body'] == text


def _normalize_choices(raw_choices, *, keep_newlines, claude_question):
    if not isinstance(raw_choices, list):
        return None
    choices = []
    for item in raw_choices[:TERM_CHAT_PROMPT_CHOICES_MAX]:
        if not isinstance(item, dict):
            return None
        cid = item.get('id')
        label = _sanitize_agent_text(item.get('label', ''), max_bytes=200)
        desc = _sanitize_agent_text(item.get('description', ''), max_bytes=None if claude_question else 200,
                                    keep_newlines=keep_newlines)
        if claude_question and len(desc) > 600:
            desc = desc[:599] + '…'
        if not (isinstance(cid, str) and TERM_CHAT_CHOICE_ID_RE.fullmatch(cid)) or not label:
            return None
        choices.append({'id': cid, 'label': label, 'description': desc})
    return choices


def _normalize_questions(raw_questions, claude_question):
    if not isinstance(raw_questions, list) or not (2 <= len(raw_questions) <= TERM_CHAT_PROMPT_QUESTIONS_MAX):
        return None
    out = []
    for q in raw_questions:
        if not isinstance(q, dict):
            return None
        multi = q.get('multiSelect', False)
        allow_other = q.get('allowOther', False)
        if type(multi) is not bool or type(allow_other) is not bool:
            return None
        choices = _normalize_choices(q.get('choices', []), keep_newlines=True, claude_question=claude_question)
        body = _question_body(q)
        if choices is None or body is None:
            return None
        out.append({
            'header': _sanitize_agent_text(q.get('header', ''), max_bytes=120),
            **body,
            'choices': choices,
            'multiSelect': multi,
            'allowOther': allow_other,
        })
    return out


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
    keep_newlines = kind != 'permission'
    claude_question = cli == 'claude' and kind == 'question'
    choices = _normalize_choices(obj.get('choices', []), keep_newlines=keep_newlines, claude_question=claude_question)
    if choices is None:
        return None
    questions = None
    if 'questions' in obj:
        if kind != 'question':
            return None
        questions = _normalize_questions(obj['questions'], claude_question)
        if questions is None:
            return None
    title = _sanitize_agent_text(obj.get('title', ''), max_bytes=120)
    command = _sanitize_agent_text(obj.get('command', ''), max_bytes=500)
    raw_body = obj.get('body', '')
    body = _question_body(obj) if keep_newlines else {'body': _sanitize_agent_text(raw_body, max_bytes=800)}
    if body is None:
        return None
    if not title:
        title = 'Permission requested' if kind == 'permission' else ('Question' if kind == 'question' else 'Select an option')
    out = {
        'id': pid,
        'rev': rev,
        'kind': kind,
        'cli': cli,
        'title': title,
        'command': command,
        **body,
        'choices': choices,
        'multiSelect': multi,
        'allowOther': allow_other,
    }
    if questions is not None:
        out['questions'] = questions
    if 'bodySha' in obj:
        if not (isinstance(obj['bodySha'], str) and re.fullmatch(r'[0-9a-f]{64}', obj['bodySha'])):
            return None
        out['bodySha'] = obj['bodySha']
    return out


def _effective_codex(prompt_meta, meta):
    cli = (meta or {}).get('foremanCli') or (meta or {}).get('cli') or ''
    cmd = (prompt_meta or {}).get('command') or ''
    return cli == 'codex' or cmd == 'codex' or cmd.startswith('codex-')


def _quiet_candidate(prompt_meta, meta, now_ts):
    state = prompt_meta['state']
    kind = (meta or {}).get('kind') or ''
    startup = not state and kind in _AGENTS and not prompt_meta['promptRaw']
    active = _term_epoch(prompt_meta['active'])
    return (
        (startup or (state == 'working' and _effective_codex(prompt_meta, meta)))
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
    return _quiet_candidate(prompt_meta, meta, now_ts)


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


def codex_question_prompt(call):
    """Convert both Codex question formats without dropping rows that count toward Down."""
    pid = hashlib.sha256(json.dumps(call, sort_keys=True).encode()).hexdigest()
    base = {'id': 'codex:q:' + pid, 'rev': 1, 'cli': 'codex', 'kind': 'question', 'choices': []}
    raw = call.get('questions')
    if not isinstance(raw, list) or not 1 <= len(raw) <= TERM_CHAT_PROMPT_QUESTIONS_MAX:
        return normalize_prompt(base)
    questions = []
    for q in raw:
        if not isinstance(q, dict):
            return normalize_prompt(base)
        body = q.get('title') or q.get('question')
        options = q.get('options')
        if (not _sanitize_agent_text(body) or q.get('multiSelect') or q.get('multiple') or q.get('is_multi_select')
                or not isinstance(options, list) or not 1 <= len(options) <= TERM_CHAT_PROMPT_CHOICES_MAX):
            return normalize_prompt(base)
        choices = []
        for i, opt in enumerate(options, 1):
            if isinstance(opt, str):
                opt = {'label': opt}
            if not isinstance(opt, dict) or not _sanitize_agent_text(opt.get('label')):
                return normalize_prompt(base)
            choices.append({'id': str(i), 'label': opt['label'], 'description': opt.get('description', '')})
        questions.append({'header': q.get('header', ''), 'body': body, 'choices': choices,
                          'multiSelect': False, 'allowOther': True})
    if len(questions) == 1:
        base.update(questions[0])
    else:
        base['questions'] = questions
    return normalize_prompt(base)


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


def _menu_id(menu, cli):
    # The mark moves between checks. Everything else must stay the same.
    return 'menu:' + hashlib.sha256(json.dumps([cli, *menu[:3]]).encode()).hexdigest()


def _menu_prompt(menu, cli, activity):
    body, rows, _, marked = menu
    labels = rows
    numbered = [_CODEX_CHOICE_RE.match(row) for row in rows]
    if any(numbered):
        labels = [m[2] for i, m in enumerate(numbered, 1) if m and m[1] == str(i)]
        if len(labels) != len(rows):
            labels = []
    if len(labels) > TERM_CHAT_PROMPT_CHOICES_MAX or any(
            not label or len(label) > 200 or _UNSAFE_TEXT_RE.search(label) for label in labels):
        labels = []
    return {
        'id': _menu_id(menu, cli), 'rev': activity + 1,
        'quietMs': TERM_QUIET_PANE_SEC * 1000,
        'kind': 'question', 'cli': cli, 'title': '', 'command': '',
        **_question_body({'body': body}),
        'choices': [{'id': str(i), 'label': label, 'description': ''} for i, label in enumerate(labels, 1)],
        'multiSelect': False, 'allowOther': False, 'marked': marked,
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
    if _quiet_candidate(prompt_meta, meta, now_ts):
        if not prompt_meta['state'] and (menu := startup_menu(screen)):
            if prompt_meta.get('screenCut'):
                menu = ('Chat could not read the whole menu. Answer in Terminal.', [], '', 0)
            return _menu_prompt(menu, meta.get('foremanCli') or meta.get('cli'), active)
        if _effective_codex(prompt_meta, meta):
            return extract_codex_prompt(screen, prompt_rev=prompt_meta['promptRev'])
    return None


class PromptReplyError(ValueError):
    """Typed refusal from plan_prompt_reply distinguishing ambiguous prompts (409) from bad input (400)."""

    def __init__(self, message, *, status=400, reason='bad-body'):
        super().__init__(message)
        self.status = status
        self.reason = reason


def _resolve_choice_indices(available, selected_ids):
    if not selected_ids:
        return []
    index_by_id = {c['id']: idx for idx, c in enumerate(available, 1)}
    out = []
    seen = set()
    for cid in selected_ids:
        idx = index_by_id.get(cid)
        if idx is None or cid in seen:
            raise PromptReplyError('selected choice is not valid for this prompt', status=400, reason='bad-body')
        seen.add(cid)
        out.append(idx)
    return out


def _plan_permission_reply(prompt, action, selected):
    cli = prompt['cli']
    choices = prompt['choices']
    if action not in ('allow_once', 'allow_session', 'deny', 'cancel', 'submit'):
        raise PromptReplyError('unsupported permission action', status=400, reason='bad-body')
    if cli in ('claude', 'opencode'):
        if action not in ('allow_once', 'allow_session', 'deny'):
            raise PromptReplyError('unsupported permission action', status=400, reason='bad-body')
        if selected:
            raise PromptReplyError('permission actions do not accept choices', status=400, reason='bad-body')
        choice_ids = {c['id'] for c in choices}
        if action not in choice_ids:
            raise PromptReplyError('answer this prompt in the live terminal', status=409, reason='ambiguous-prompt')
        if cli == 'claude':
            spec_map = {'allow_once': [('lit', '1')], 'allow_session': [('lit', '2')], 'deny': [('named', 'Escape')]}
        else:
            spec_map = {'allow_once': [('named', 'Enter')], 'allow_session': [('lit', 'a')], 'deny': [('named', 'Escape')]}
        specs = spec_map[action]
        return specs, [v for _, v in specs]
    if cli == 'codex':
        if action in ('deny', 'cancel'):
            return [('named', 'Escape')], ['Escape']
        if action == 'submit':
            if len(selected) != 1:
                raise PromptReplyError('select exactly one choice', status=400, reason='bad-body')
            idxs = _resolve_choice_indices(choices, selected)
            return [('lit', str(idxs[0]))], [str(idxs[0])]
        if selected:
            raise PromptReplyError('permission actions do not accept choices', status=400, reason='bad-body')
        if action == 'allow_once':
            first = choices[0]
            if _DENY_LABEL_RE.search(first['label']) or _ALLOW_SESSION_RE.search(first['label']):
                raise PromptReplyError('answer this prompt in the live terminal', status=409, reason='ambiguous-prompt')
            if not _ALLOW_ONCE_RE.search(first['label']):
                raise PromptReplyError('answer this prompt in the live terminal', status=409, reason='ambiguous-prompt')
            return [('lit', '1')], ['1']
        if action == 'allow_session':
            for idx, c in enumerate(choices, 1):
                if not _DENY_LABEL_RE.search(c['label']) and _ALLOW_SESSION_RE.search(c['label']):
                    return [('lit', str(idx))], [str(idx)]
            raise PromptReplyError('no session-approval option found; answer in the live terminal',
                                   status=409, reason='ambiguous-prompt')
    raise PromptReplyError('answer this prompt in the live terminal', status=409, reason='ambiguous-prompt')


def _plan_foreman_pick_reply(prompt, action, selected, text):
    choices = prompt['choices']
    if len(choices) > 4:
        raise PromptReplyError('answer this prompt in the live terminal', status=409, reason='ambiguous-prompt')
    if action in ('cancel', 'deny'):
        return [('named', 'Escape')], ['Escape']
    if action != 'submit':
        raise PromptReplyError('unsupported picker action', status=400, reason='bad-body')
    multi = prompt['multiSelect']
    allow_other = prompt['allowOther']
    if text and not allow_other:
        raise PromptReplyError('free-text reply is not allowed for this prompt', status=400, reason='bad-body')
    idxs = _resolve_choice_indices(choices, selected)
    if not multi:
        if idxs and text:
            raise PromptReplyError('choose an option or enter custom text, not both', status=400, reason='bad-body')
        if text:
            specs = [('named', 'Tab'), ('lit', text), ('named', 'Enter')]
            return specs, ['Tab', text, 'Enter']
        if len(idxs) != 1:
            raise PromptReplyError('select exactly one option', status=400, reason='bad-body')
        d = str(idxs[0])
        return [('lit', d), ('named', 'Enter')], [d, 'Enter']
    if not idxs and not text:
        raise PromptReplyError('select at least one option or enter custom text', status=400, reason='bad-body')
    specs = [('lit', str(i)) for i in idxs]
    if text:
        specs.extend([('named', 'Tab'), ('lit', text)])
    specs.append(('named', 'Enter'))
    return specs, [v for _, v in specs]


def _collapse_ws(text):
    return re.sub(r'\s+', ' ', text).strip()


def _question_screen_matcher(q):
    body = q.get('body') or ''
    lines = [ln.strip() for ln in body.splitlines() if ln.strip()]
    raw_target = lines[0] if lines else (q.get('header') or (q['choices'][0]['label'] if q.get('choices') else ''))
    if len(raw_target) < 4 and body:
        raw_target = body
    target = _collapse_ws(raw_target)[:40]
    if not target:
        return 'next question', None
    return target, (lambda screen, t=target: t in _collapse_ws(screen))


def claude_question_page(questions, screen):
    """A checked prefix identifies the next tab even when the options hide the body."""
    total = len(questions)
    headers = [_collapse_ws(q['header']) for q in questions]
    page = None
    if all(headers):
        pattern = r'\bAsk ' + ' '.join(re.escape(h) + r'(?: ?(✔))?' for h in headers) + r' Submit\b'
        for line in screen.splitlines():
            match = re.search(pattern, _collapse_ws(line))
            if not match:
                continue
            if page is not None:
                return None
            checked = list(map(bool, match.groups()))
            page = sum(checked)
            if checked != [i < page for i in range(total)]:
                return None
            screen = screen.partition(line)[2]
    title = re.split(r'(?m)^[^\w\n]*1\.\s+', screen, maxsplit=1)[0]
    bodies = [i for i, q in enumerate(questions) if (match := _question_screen_matcher(q)[1]) and match(title)]
    if re.search(r'(?m)^[^\w\n]*1\.\s+Submit answers\s*$', screen):
        return total if page == total or (page is None and not bodies) else None
    if page == total:
        return None
    if page is not None:
        return page if not bodies or page in bodies else None
    return bodies[0] if len(bodies) == 1 else None


def claude_editing(screen):
    return 'enter to submit' in _collapse_ws(screen).lower()


def _claude_answer_steps(questions, idx, idxs, text):
    q = questions[idx]
    label = _question_screen_matcher(q)[0]
    specs = [('lit', str(i)) for i in sorted(idxs)]

    def on_question(screen):
        return claude_question_page(questions, screen) == idx

    def choosing(screen):
        return on_question(screen) and not claude_editing(screen)

    if not text:
        if q['multiSelect']:
            specs.append(('named', 'Right'))
        return [(specs, (label, choosing))]

    row = str(len(q['choices']) + 1)
    specs.append(('lit', row))

    def row_text(screen):
        lines = re.findall(r'(?m)^[^\w\n]*' + row + r'\.[ \t]*(.*)$', screen)
        return _collapse_ws(lines[0]) if len(lines) == 1 else None

    def ready(screen):
        return (on_question(screen) and claude_editing(screen)
                and row_text(screen) in ('', 'Type something.', 'Type something…', 'Type something...'))

    def filled(screen):
        return on_question(screen) and row_text(screen) == _collapse_ws(text)

    steps = [
        (specs, (label, lambda s: choosing(s) and row_text(s) != _collapse_ws(text))),
        ([('lit', text)], ('enter to submit', ready)),
        ([('named', 'Enter')], ('your answer', filled)),
    ]
    if q['multiSelect']:
        # The first Enter saves the text. Claude redraws the choices before Enter confirms them.
        steps.append(([('named', 'Enter')], (label, choosing)))
    return steps


def _question_page(cli, q, idx, total):
    label, matches = _question_screen_matcher(q)
    if cli == 'antigravity':
        marker = f'Question {idx + 1}/{total}:'
        return marker, lambda screen: marker in screen and matches(screen.rsplit(marker, 1)[1])
    if cli == 'opencode':
        def selected_tab(screen):
            page = screen.rsplit('Questions', 1)[-1]
            return '↑↓' in page and matches(page.partition('Submit')[2])

        return label, selected_tab
    if cli == 'codex':
        left = total - idx

        def focused(screen):
            page = screen.rsplit('Queued follow-up inputs', 1)[-1]
            if not codex_answer_focused(page):
                return False
            title, cursor, _ = page.rpartition('› 1.')
            counts = re.split(r'(?m)^\s*(\d+ of \d+)\s*$', title)
            count = counts[-2] if len(counts) > 1 else ''
            return bool(cursor and count == (f'1 of {left}' if left > 1 else '') and matches(counts[-1]))

        return label, focused
    return label, matches


def _opencode_submit(screen):
    page = screen.rsplit('Questions', 1)[-1]
    return 'Submit' in page and 'enter submit' in page and '↑↓' not in page


def _validate_question_answer(q, selected, text):
    choices = q['choices']
    multi = q['multiSelect']
    allow_other = q['allowOther']
    if text and not allow_other:
        raise PromptReplyError('free-text reply is not allowed for this prompt', status=400, reason='bad-body')
    idxs = _resolve_choice_indices(choices, selected)
    if not multi:
        if idxs and text:
            raise PromptReplyError('choose an option or enter custom text, not both', status=400, reason='bad-body')
        if not text and len(idxs) != 1:
            raise PromptReplyError('select exactly one option', status=400, reason='bad-body')
    elif not idxs and not text:
        raise PromptReplyError('select at least one option or enter custom text', status=400, reason='bad-body')
    return idxs


def _plan_question_reply(prompt, action, selected, text):
    choices = prompt['choices']
    if action in ('cancel', 'deny'):
        return [('named', 'Escape')], ['Escape']
    if action != 'submit':
        raise PromptReplyError('unsupported question action', status=400, reason='bad-body')
    multi = prompt['multiSelect']
    allow_other = prompt['allowOther']
    idxs = _validate_question_answer(prompt, selected, text)
    cli = prompt.get('cli')
    if cli in ('antigravity', 'opencode'):
        specs = []
        pos = 1
        for idx in sorted(idxs):
            specs.extend([('named', 'Down')] * (idx - pos))
            if multi:
                specs.append(('named', 'Space' if cli == 'antigravity' else 'Enter'))
            pos = idx
        if text:
            specs.extend([('named', 'Down')] * (len(choices) + 1 - pos))
            specs.extend([('named', 'Enter'), ('lit', text), ('named', 'Enter')])
        if multi and cli == 'opencode':
            specs.append(('named', 'Tab'))
        elif not text:
            specs.append(('named', 'Enter'))
        return specs, [v for _, v in specs]
    if cli != 'claude' and (cli != 'codex' or multi):
        raise PromptReplyError('answer this prompt in the live terminal', status=409, reason='ambiguous-prompt')
    if not multi:
        if text:
            specs = [('named', 'Down')] * len(choices) + [('lit', text), ('named', 'Enter')]
            return specs, [v for _, v in specs]
        specs = [('named', 'Down')] * (idxs[0] - 1) + [('named', 'Enter')]
        return specs, [v for _, v in specs]
    if len(choices) > 9:
        raise PromptReplyError('answer this prompt in the live terminal', status=409, reason='ambiguous-prompt')
    specs = [('lit', str(i)) for i in sorted(idxs)]
    if text:
        specs.extend([('named', 'Down')] * len(choices))
        specs.append(('lit', text))
        specs.append(('named', 'Down'))
    else:
        specs.extend([('named', 'Down')] * (len(choices) + (1 if allow_other else 0)))
    specs.append(('named', 'Enter'))
    return specs, [v for _, v in specs]


def _answer_steps(cli, q, specs, text, idx, total):
    expect = _question_page(cli, q, idx, total) if total > 1 or cli == 'codex' else None
    steps = []
    if text and cli == 'codex':
        # Codex groups an immediate Enter with pasted text and leaves the question open.
        steps.append((specs[:-1], expect))
        row = f'› {len(q["choices"]) + 1}. {_collapse_ws(text)}'
        expect = ('Other', lambda s: codex_answer_focused(s) and row in _collapse_ws(s))
        specs = specs[-1:]
    if text and cli in ('opencode', 'antigravity'):
        start = specs.index(('lit', text))
        steps.append((specs[:start], expect))
        specs = specs[start:]
        if cli == 'antigravity':
            expect = ('Your answer:', lambda s: 'Your answer:' in s)
        else:
            expect = ('answer field', lambda s: 'esc close' in s and 'enter' in s)
    steps.append((specs, expect))
    if cli == 'opencode' and idx + 1 == total and (total > 1 or q['multiSelect']):
        steps.append(([('named', 'Enter')], ('Submit', _opencode_submit)))
    return steps


def _plan_multi_question_steps(prompt, action, answers):
    if action in ('cancel', 'deny'):
        return [([('named', 'Escape')], None)]
    if action != 'submit':
        raise PromptReplyError('unsupported question action', status=400, reason='bad-body')
    questions = prompt.get('questions')
    cli = prompt.get('cli')
    if (cli not in ('claude', 'opencode', 'antigravity', 'codex') or not isinstance(questions, list)
            or not (2 <= len(questions) <= TERM_CHAT_PROMPT_QUESTIONS_MAX)):
        raise PromptReplyError('answer this prompt in the live terminal', status=409, reason='ambiguous-prompt')
    for q in questions:
        choices = q.get('choices') if isinstance(q, dict) else None
        if not choices:
            raise PromptReplyError('answer this prompt in the live terminal', status=409, reason='ambiguous-prompt')
        max_choices = 8 if q.get('allowOther') else 9
        if cli == 'claude' and len(choices) > max_choices:
            raise PromptReplyError('answer this prompt in the live terminal', status=409, reason='ambiguous-prompt')
    if not isinstance(answers, list) or len(answers) != len(questions):
        raise PromptReplyError('answer count does not match question count', status=400, reason='bad-body')
    steps = []
    for idx, (q, ans) in enumerate(zip(questions, answers)):
        if not isinstance(ans, dict):
            raise PromptReplyError('invalid answer entry', status=400, reason='bad-body')
        selected = list(ans.get('choices') or ())
        text = ans.get('text') or ''
        if cli != 'claude':
            specs, _ = _plan_question_reply(dict(q, cli=cli), action, selected, text)
            steps.extend(_answer_steps(cli, q, specs, text, idx, len(questions)))
            continue
        idxs = _validate_question_answer(q, selected, text)
        steps.extend(_claude_answer_steps(questions, idx, idxs, text))
    if cli == 'claude':
        steps.append(([('lit', '1')], ('Submit answers', lambda s: claude_question_page(questions, s) == len(questions))))
    return steps


def _menu_steps(prompt, choices, text):
    target, = _validate_question_answer(prompt, choices, text)
    start = prompt['marked']

    def at(index):
        def matches(screen):
            menu = startup_menu(screen)
            return menu is not None and menu[-1] == index and _menu_id(menu, prompt['cli']) == prompt['id']
        return prompt['choices'][index - 1]['label'], matches

    arrow, step = ('Down', 1) if target > start else ('Up', -1)
    steps = [([('named', arrow)], at(i)) for i in range(start, target, step)]
    steps.append(([('named', 'Enter')], at(target)))
    return steps


def plan_prompt_steps(prompt, *, action, choices=(), text='', answers=None):
    """Map a semantic Chat reply action to screen-verified keystroke steps, or raise PromptReplyError."""
    if not isinstance(prompt, dict):
        raise PromptReplyError('answer this prompt in the live terminal', status=409, reason='ambiguous-prompt')
    if 'marked' in prompt:
        if not prompt['choices'] or action != 'submit' or answers is not None:
            raise PromptReplyError('Answer in Terminal.', status=409, reason='ambiguous-prompt')
        return _menu_steps(prompt, choices, text)
    if prompt.get('cli') == 'codex' and prompt.get('kind') == 'question' and action != 'submit':
        raise PromptReplyError('skip this question in Terminal', status=409, reason='ambiguous-prompt')
    if 'questions' in prompt:
        if action not in TERM_CHAT_PROMPT_ACTIONS:
            raise PromptReplyError('unsupported reply action', status=400, reason='bad-body')
        if prompt.get('kind') != 'question':
            raise PromptReplyError('answer this prompt in the live terminal', status=409, reason='ambiguous-prompt')
        if action == 'submit' and answers is None:
            raise PromptReplyError('answers list is required for multi-question prompts', status=400, reason='bad-body')
        return _plan_multi_question_steps(prompt, action, answers)
    if answers is not None:
        raise PromptReplyError('answers list is only valid for multi-question prompts', status=400, reason='bad-body')
    specs, _ = plan_prompt_reply(prompt, action=action, choices=choices, text=text)
    if prompt['kind'] == 'question' and action == 'submit':
        return _answer_steps(prompt['cli'], prompt, specs, text, 0, 1)
    return [(specs, None)]


def plan_prompt_reply(prompt, *, action, choices=(), text='', answers=None):
    """Map a semantic Chat reply action to a verified CLI keystroke sequence, or raise PromptReplyError."""
    if not isinstance(prompt, dict):
        raise PromptReplyError('answer this prompt in the live terminal', status=409, reason='ambiguous-prompt')
    if 'questions' in prompt:
        steps = plan_prompt_steps(prompt, action=action, choices=choices, text=text, answers=answers)
        specs = [spec for step_specs, _ in steps for spec in step_specs]
        return specs, [v for _, v in specs]
    if answers is not None:
        raise PromptReplyError('answers list is only valid for multi-question prompts', status=400, reason='bad-body')
    if not prompt.get('choices'):
        raise PromptReplyError('answer this prompt in the live terminal', status=409, reason='ambiguous-prompt')
    if action not in TERM_CHAT_PROMPT_ACTIONS:
        raise PromptReplyError('unsupported reply action', status=400, reason='bad-body')
    kind = prompt.get('kind')
    cli = prompt.get('cli')
    selected = list(choices or ())
    if kind == 'permission':
        return _plan_permission_reply(prompt, action, selected)
    if kind == 'pick' and cli == 'foreman':
        return _plan_foreman_pick_reply(prompt, action, selected, text)
    if kind == 'question':
        return _plan_question_reply(prompt, action, selected, text)
    raise PromptReplyError('answer this prompt in the live terminal', status=409, reason='ambiguous-prompt')

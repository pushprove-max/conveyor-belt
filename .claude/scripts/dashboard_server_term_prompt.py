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


def _normalize_choices(raw_choices, *, keep_newlines):
    if not isinstance(raw_choices, list):
        return None
    choices = []
    for item in raw_choices[:TERM_CHAT_PROMPT_CHOICES_MAX]:
        if not isinstance(item, dict):
            return None
        cid = item.get('id')
        label = _sanitize_agent_text(item.get('label', ''), max_bytes=200)
        desc = _sanitize_agent_text(item.get('description', ''), max_bytes=200, keep_newlines=keep_newlines)
        if not (isinstance(cid, str) and TERM_CHAT_CHOICE_ID_RE.fullmatch(cid)) or not label:
            return None
        choices.append({'id': cid, 'label': label, 'description': desc})
    return choices


def _normalize_questions(raw_questions):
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
        choices = _normalize_choices(q.get('choices', []), keep_newlines=True)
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
    choices = _normalize_choices(obj.get('choices', []), keep_newlines=keep_newlines)
    if choices is None:
        return None
    questions = None
    if 'questions' in obj:
        if kind != 'question':
            return None
        questions = _normalize_questions(obj['questions'])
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


def _submit_answers_screen_match(screen):
    return 'Submit answers' in _collapse_ws(screen)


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
    if not multi:
        if text:
            specs = [('named', 'Down')] * len(choices) + [('lit', text), ('named', 'Enter')]
            return specs, [v for _, v in specs]
        specs = [('named', 'Down')] * (idxs[0] - 1) + [('named', 'Enter')]
        return specs, [v for _, v in specs]
    if prompt.get('cli') == 'claude':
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
    specs = []
    pos = 1
    for idx in sorted(idxs):
        specs.extend([('named', 'Down')] * (idx - pos))
        specs.append(('named', 'Space'))
        pos = idx
    if text:
        specs.extend([('named', 'Down')] * ((len(choices) + 1) - pos))
        specs.append(('lit', text))
    specs.append(('named', 'Enter'))
    return specs, [v for _, v in specs]


def _plan_claude_multi_question_steps(prompt, action, answers):
    if action in ('cancel', 'deny'):
        return [([('named', 'Escape')], None)]
    if action != 'submit':
        raise PromptReplyError('unsupported question action', status=400, reason='bad-body')
    questions = prompt.get('questions')
    if (prompt.get('cli') != 'claude' or not isinstance(questions, list)
            or not (2 <= len(questions) <= TERM_CHAT_PROMPT_QUESTIONS_MAX)):
        raise PromptReplyError('answer this prompt in the live terminal', status=409, reason='ambiguous-prompt')
    for q in questions:
        choices = q.get('choices') if isinstance(q, dict) else None
        if not choices:
            raise PromptReplyError('answer this prompt in the live terminal', status=409, reason='ambiguous-prompt')
        max_choices = 8 if q.get('allowOther') else 9
        if len(choices) > max_choices:
            raise PromptReplyError('answer this prompt in the live terminal', status=409, reason='ambiguous-prompt')
    if not isinstance(answers, list) or len(answers) != len(questions):
        raise PromptReplyError('answer count does not match question count', status=400, reason='bad-body')
    steps = []
    for idx, (q, ans) in enumerate(zip(questions, answers)):
        if not isinstance(ans, dict):
            raise PromptReplyError('invalid answer entry', status=400, reason='bad-body')
        selected = list(ans.get('choices') or ())
        text = ans.get('text') or ''
        idxs = _validate_question_answer(q, selected, text)
        n = len(q['choices'])
        if not q['multiSelect']:
            specs = [('lit', str(n + 1)), ('lit', text), ('named', 'Enter')] if text else [('lit', str(idxs[0]))]
        else:
            specs = [('lit', str(i)) for i in sorted(idxs)]
            if text:
                specs.extend([('lit', str(n + 1)), ('lit', text), ('named', 'Enter'), ('named', 'Enter')])
            else:
                specs.append(('named', 'Right'))
        expect = None if idx == 0 else _question_screen_matcher(q)
        steps.append((specs, expect))
    steps.append(([('lit', '1')], ('Submit answers', _submit_answers_screen_match)))
    return steps


def plan_prompt_steps(prompt, *, action, choices=(), text='', answers=None):
    """Map a semantic Chat reply action to screen-verified keystroke steps, or raise PromptReplyError."""
    if not isinstance(prompt, dict):
        raise PromptReplyError('answer this prompt in the live terminal', status=409, reason='ambiguous-prompt')
    if 'questions' in prompt:
        if action not in TERM_CHAT_PROMPT_ACTIONS:
            raise PromptReplyError('unsupported reply action', status=400, reason='bad-body')
        if prompt.get('kind') != 'question':
            raise PromptReplyError('answer this prompt in the live terminal', status=409, reason='ambiguous-prompt')
        if action == 'submit' and answers is None:
            raise PromptReplyError('answers list is required for multi-question prompts', status=400, reason='bad-body')
        return _plan_claude_multi_question_steps(prompt, action, answers)
    if answers is not None:
        raise PromptReplyError('answers list is only valid for multi-question prompts', status=400, reason='bad-body')
    specs, _ = plan_prompt_reply(prompt, action=action, choices=choices, text=text)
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

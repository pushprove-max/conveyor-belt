# SPDX-License-Identifier: Apache-2.0
# Hook feedback parsing helpers shared by the transcript normalizers. Pure stdlib.
import re

_HOOK_NAME_RE = r'[A-Za-z][A-Za-z0-9 _-]{0,40}?(?::[A-Za-z0-9_.-]{1,40})*'
_AGY_HOOK_RE = re.compile(
    rf'^(?:Hook\s+([A-Za-z0-9 _.-]{{1,40}}?)|({_HOOK_NAME_RE}\s*hook(?:\s+feedback)?))\s*(?::\s*([\s\S]*)|\r?\n([\s\S]*)|$)',
    re.IGNORECASE,
)
_AGY_HOOK_INJECT_RE = re.compile(
    rf'^The following system message was injected by an?\s+({_HOOK_NAME_RE})\s+hook'
    r'\s*(?::\s*([\s\S]*)|\r?\n([\s\S]*)|$)',
    re.IGNORECASE,
)
_HOOK_HEAD_RE = re.compile(rf'^({_HOOK_NAME_RE}\s*hook(?:\s+feedback)?)\s*(?::\s*([\s\S]*)|\n([\s\S]*))?$', re.IGNORECASE)
_HOOK_BLOCK_FRAME_RE = re.compile(
    rf'^(?:({_HOOK_NAME_RE})\s+)?hook\s+blocking\s+error\s+from\s+command\s+(?:"[^"]*"|\'[^\']*\')\s*:\s*',
    re.IGNORECASE,
)
_HOOK_SUFFIX_RE = re.compile(r'\s*hook(?:\s+feedback)?$', re.IGNORECASE)
_CONVEYOR_PREFIX_RE = re.compile(r'^Conveyor:\s*', re.IGNORECASE)
_FIRST_SENT_RE = re.compile(r'(?<=\S)[.!?](?=\s|$)')
_XML_TAG_RE = re.compile(r'</?[A-Za-z][A-Za-z0-9_:-]*(?:\s[^<>]*)?>')


def first_sentence(text, max_len=140):
    line = ''
    for raw in str(text or '').splitlines():
        s = ' '.join(raw.split())
        if s:
            line = s
            break
    if not line:
        return ''
    m = _FIRST_SENT_RE.search(line)
    sent = line[:m.end()].strip() if m else line
    return sent[:max_len].rstrip()


def strip_hook_blocking_frame(text):
    """Strip Claude Code's '<Name> hook blocking error from command "...":' frame and return (name, cleaned)."""
    found_name = ''
    out_lines = []
    for raw in str(text or '').replace('\r\n', '\n').splitlines():
        line = raw.strip()
        if not line:
            continue
        m = _HOOK_BLOCK_FRAME_RE.match(line)
        if m:
            if not found_name and m.group(1):
                found_name = m.group(1).strip()
            line = line[m.end():].strip()
        if line:
            out_lines.append(line)
    return found_name, '\n'.join(out_lines)


def format_conveyor_wake(text, session_repo=None):
    """Format a Conveyor wake summary line, omitting session_repo when it matches."""
    lines = [ln.strip() for ln in str(text or '').replace('\r\n', '\n').splitlines() if ln.strip()]
    if not lines:
        return 'Conveyor'
    first = _CONVEYOR_PREFIX_RE.sub('', lines[0], count=1).strip()
    if not first:
        return 'Conveyor'
    repo = str(session_repo or '').strip()
    repo_low = repo.lower()
    parts = []
    for seg in first.split(' | '):
        s = seg.strip()
        if repo_low and s.lower().startswith(repo_low + ': '):
            s = s[len(repo) + 2:].strip()
        if s:
            parts.append(s)
    return f"Conveyor: {' | '.join(parts)}" if parts else 'Conveyor'


def parse_hook_feedback(raw, *, hook_name=None, session_repo=None):
    """Parse hook feedback into (headline, detail, hook_name, hook_kind) with blocking frames removed."""
    clean = _XML_TAG_RE.sub('', str(raw or '')).replace('\r\n', '\n').strip()
    if not clean:
        return None
    name = str(hook_name or '').strip()
    body = clean
    if not name:
        m = _HOOK_HEAD_RE.fullmatch(clean)
        if m:
            name = _HOOK_SUFFIX_RE.sub('', m.group(1).strip()).strip()
            body = (m.group(2) if m.group(2) is not None else (m.group(3) or '')).strip()
    frame_name, stripped_body = strip_hook_blocking_frame(body)
    if frame_name and not name:
        name = _HOOK_SUFFIX_RE.sub('', frame_name).strip()
    detail = stripped_body
    if not detail:
        if not name:
            return None
        headline = 'Stop hook asked for a change' if name.lower() == 'stop' else f'{name} hook'
        return headline, '', name, 'hook'
    if _CONVEYOR_PREFIX_RE.match(detail):
        headline = format_conveyor_wake(detail, session_repo=session_repo)
        return headline, detail, name or 'Stop', 'conveyor'
    sent = first_sentence(detail)
    if name.lower() == 'stop':
        headline = f'Stop hook asked for a change: {sent}' if sent else 'Stop hook asked for a change'
        return headline, detail, 'Stop', 'hook'
    if name:
        headline = f'{name} hook: {sent}' if sent else f'{name} hook'
        return headline, detail, name, 'hook'
    return sent or detail.splitlines()[0], detail, '', 'hook'

# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: plugin-bugs.md note parsing, issue drafting, plugin repo lookup, and privacy check.
import contextlib
import json
import os
import platform
import re
import subprocess
import sys
import tempfile

import dashboard_server_control as _control

NOTE_LINE = re.compile(r'- (?P<at>\S+) · card (?P<card>\S+) · (?P<text>.*)')  # a plugin-bugs.md note (foreman/stop.sh)
# The note's guessed cause (foreman/stop.sh's "cause not checked: <text>" part): it ends at the card, evidence or filed part, each in its own shape, a card id or "-", a path or "-" (so a cause that says ", card lookups" goes on).
NOTE_CAUSE = re.compile(r'(?:, |^)cause not checked: (?P<cause>.*?)(?=, card (?:(?:c[0-9]{8}T[0-9]{6}-|<card>)\S*|-)(?:, |$)|, evidence (?:\S*/\S*|-)(?:, |$)|, filed as #|$)', re.IGNORECASE)
_NOTE_FILED = None


def filed_note():
    """The compiled pattern of a note that names the issue it was filed as, from
    conveyor/pylib/foreman/context.py:filed_note() (loaded lazily so standalone imports skip pylib)."""
    global _NOTE_FILED
    if _NOTE_FILED is None:
        conveyor_dir = os.path.join(_control.PLUGIN_ROOT, 'conveyor')
        if conveyor_dir not in sys.path:
            sys.path.insert(0, conveyor_dir)
        from pylib.foreman import context
        _NOTE_FILED = context.filed_note()
    return _NOTE_FILED


NOTE_PRICE = re.compile(r' · No built-in price for (?P<model>[^ :]+): ')  # the Foreman's note for a model with no price (noprice(), lib/control.sh)
PRIVACY_KINDS = frozenset({'email', 'home path', 'token', 'private term'})
PRIVACY_KEYS = frozenset({'field', 'line', 'start', 'end', 'text', 'kind'})
_PRIVACY_MOD = None


def _privacy_module():
    """Lazily load conveyor/pylib/privacy.py so standalone imports stay cheap and rules have one source of truth."""
    global _PRIVACY_MOD
    if _PRIVACY_MOD is None:
        conveyor_dir = os.path.join(_control.PLUGIN_ROOT, 'conveyor')
        if conveyor_dir not in sys.path:
            sys.path.insert(0, conveyor_dir)
        from pylib import privacy
        _PRIVACY_MOD = privacy
    return _PRIVACY_MOD


def parse_accepted_hits(raw):
    """Validate accepted privacy hits ({field, kind, text}) and refuse token hits."""
    return _privacy_module().parse_accepted_hits(raw)


def partition_accepted(hits, accepted):
    """Split privacy hits into (matched, unaccepted) using exact (field, kind, text) triples."""
    return _privacy_module().partition_accepted(hits, accepted)


def plugin_note_body_ok(act, body):
    """Validate the top-level JSON shape of POST /plugin-dismiss, /plugin-preview or /plugin-file."""
    base = ('file', 'line', 'title', 'body') if act == 'file' else ('file', 'line')
    allowed = set(base) | ({'accepted'} if act == 'file' else set())
    if not set(base).issubset(body) or not set(body).issubset(allowed) \
            or not all(isinstance(body[k], str) for k in base) \
            or not body['line'].startswith('- ') or '\n' in body['line'] or '\r' in body['line']:
        return False
    return act != 'file' or (bool(body['title'].strip()) and '\n' not in body['title'] and '\r' not in body['title'])


def accepted_counts_note(hits):
    """Audit-line suffix containing only counts per kind, never matched text."""
    return _privacy_module().accepted_counts_note(hits)


@contextlib.contextmanager
def accepted_temp_file(matched):
    """Write matched non-token hits as a 0600 temp JSON file for gh_write, removing it on exit."""
    if not matched:
        yield None
        return
    dedup = parse_accepted_hits([{'field': h['field'], 'kind': h['kind'], 'text': h['text']} for h in matched])
    fd, path = tempfile.mkstemp(prefix='conveyor-accept-', suffix='.json')
    try:
        os.fchmod(fd, 0o600)
        with os.fdopen(fd, 'w', encoding='utf-8') as f:
            json.dump(dedup, f)
        yield path
    finally:
        try:
            os.remove(path)
        except OSError:
            pass


def notes_lock(path):
    """The lock file serve appends its price notes to the plugin-bugs.md path under (noprice.lock beside it, noprice(),
    lib/control.sh), opened: the caller takes the lock on it, and closing it frees the lock."""
    return open(os.path.join(os.path.dirname(path), 'noprice.lock'), 'a')


def price_model(line):
    """The model a note of the Foreman's for a model with no built-in price names (NOTE_PRICE), else None."""
    m = NOTE_PRICE.search(line)
    return m.group('model') if m else None


def is_filed(line):
    """Whether the note line names the issue it was filed as (filed_note())."""
    return bool(filed_note().search(line))
# Any card id a note's text or evidence names (its card field's, or another card's, or a card's evidence file name): it
# ends at its last '-<issue or lane>' part, so a file's extension (c...-alpha-7.err) and the stop that ends a sentence
# (see c...-alpha-7.) stay out of it.
NOTE_CARDS = re.compile(r'(?<![A-Za-z0-9])c[0-9]{8}T[0-9]{6}-[A-Za-z0-9._-]*?-[A-Za-z0-9]+(?=\.[A-Za-z]+\b|[._-]*(?:[^A-Za-z0-9._-]|$))')


def note_issue(line):
    """The issue a Plugin problems note proposes, as (title, body): the title is the note's first clause (its text before
    the first ' · ', cut at the first , ; : or . that ends a clause), but a repeated-block note's (repeatnote(),
    lib/repeats.sh) is its signature and count, up to the ': ' after its '(<n> cards in <n> days)'; the body is the note, then the plugin's version,
    the engine commit and the system of the checkout this Board runs from, then the "## Done when" section with one
    bullet that the engine's GitHub write asks of every issue it files (issueform(), conveyor/lib/issueform.sh).
    Card ids stay out: one names a project, so
    each card id the note's text or evidence says (its own card's, another card it compares, a card's evidence file
    name), whatever its card field is, is <card> in the body. An issue number names no project and stays.
    The note's ' · evidence: <path>' part (the last one, as foreman/stop.sh reads it) is not in the body as it is: the
    body has the text alone when the text already names the path (or the part is '-' or not there), else the text and
    a line 'Evidence: <path>'. The note's 'cause not checked: <text>' part is not in the text: the body has it as its
    own last line 'Cause (not checked): <text>', and has no such line when the note has no such part."""
    plugin_root = _control.PLUGIN_ROOT
    m = NOTE_LINE.fullmatch(line)
    text = m.group('text') if m else line[2:]
    text, sep, evidence = text.rpartition(' · evidence: ')
    if not sep:
        text, evidence = evidence, ''
    evidence = evidence.strip()
    text, evidence = NOTE_CARDS.sub('<card>', text), NOTE_CARDS.sub('<card>', evidence)
    cause = NOTE_CAUSE.search(text)
    claim = text
    if cause:
        claim = text[:cause.start()].strip(', ')
        text = (text[:cause.start()] + text[cause.end():]).lstrip(', ')
        if not claim:  # the hook put the whole claim in the cause (a [likely] tag): the title is from it, not 'card <card>'
            claim = cause.group('cause')
    title = ((rep := re.match(r'Repeated block: .+? \([0-9]+ cards in [0-9]+ days\)(?=: )', claim)) and rep.group(0)) or re.split(r'[,;:.](?=\s|$)', claim.split(' · ')[0], maxsplit=1)[0].strip() or 'Plugin problem'
    if evidence not in ('', '-') and evidence not in text:  # after the title: the Evidence line is no part of it
        text += '\nEvidence: ' + evidence
    if cause and cause.group('cause').strip():
        text += '\nCause (not checked): ' + cause.group('cause').strip()
    try:
        with open(os.path.join(plugin_root, '.claude-plugin', 'plugin.json'), encoding='utf-8') as f:
            version = json.load(f).get('version')
    except (OSError, ValueError, AttributeError):
        version = None
    try:
        commit = subprocess.run(['git', '-C', plugin_root, 'rev-parse', 'HEAD'], capture_output=True, text=True,
                                timeout=10, check=True).stdout.strip()
    except (OSError, subprocess.SubprocessError):
        commit = ''
    noted = f"Noted: {m.group('at')}\n" if m else ''
    ver = version if isinstance(version, str) and version else 'not known'
    body = (f'{text}\n\n{noted}Plugin version: {ver}\nEngine commit: {commit or "not known"}\n'
            f'System: {platform.system()} {platform.release()} {platform.machine()}\n')
    return title, body + '\n## Done when\n- The problem this note names does not occur, and a test shows it.\n'


def plugin_repo():
    """The owner/name of the GitHub repository .claude-plugin/plugin.json names (its repository), where a plugin
    problem is filed. ValueError when it names none."""
    try:
        with open(os.path.join(_control.PLUGIN_ROOT, '.claude-plugin', 'plugin.json'), encoding='utf-8') as f:
            url = json.load(f).get('repository')
    except (OSError, ValueError, AttributeError) as e:
        raise ValueError('.claude-plugin/plugin.json does not read') from e
    m = re.fullmatch(r'https://github\.com/([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+?)(?:\.git)?/?', url) if isinstance(url, str) else None
    if not m:
        raise ValueError('.claude-plugin/plugin.json names no GitHub repository')
    return m.group(1)


def _privacy_terms():
    """The host file's readable terms file path, or None when no host file or terms path is set.
    ValueError when the host file exists but cannot be read, or when its terms file cannot be read."""
    try:
        cfg = _control.host_file()
    except ValueError:
        if os.path.exists(_control.host_path()):
            raise ValueError("the host file does not read, so its terms file cannot be read") from None
        cfg = None
    terms = cfg.get('terms') if isinstance(cfg, dict) else None
    if not terms:
        return None
    if isinstance(terms, str) and terms.startswith('~/'):
        terms = os.path.expanduser(terms)
    if not (isinstance(terms, str) and os.path.isfile(terms) and os.access(terms, os.R_OK)):
        raise ValueError("the host file's terms file cannot be read")
    return terms


def _privacy_hit(entry, idx, title_lines, total_lines):
    """Validate one raw privacy check hit and map its combined line to a title or body hit dict."""
    if (not isinstance(entry, dict) or set(entry) != PRIVACY_KEYS or entry['field'] != '-'
            or type(entry['line']) is not int or not (1 <= entry['line'] <= total_lines)
            or type(entry['start']) is not int or entry['start'] < 0
            or type(entry['end']) is not int or entry['end'] <= entry['start']
            or not isinstance(entry['text'], str) or not entry['text']
            or entry['kind'] not in PRIVACY_KINDS):
        raise ValueError(f'the privacy check failed at entry {idx}')
    if entry['line'] <= title_lines:
        field, line_no = 'title', entry['line']
    else:
        field, line_no = 'body', entry['line'] - title_lines
    return {'field': field, 'line': line_no, 'start': entry['start'], 'end': entry['end'], 'text': entry['text'], 'kind': entry['kind']}


def privacy_hits(title, body):
    """conveyor/privacy/check.sh --json on the title and body, with the host file's terms file as gh_write reads it
    (lib/issues.sh): each hit as {field, line, start, end, text, kind} with field 'title' or 'body', line 1-based in
    that field, and no terms file line number. Only note_file() returns these hits to a user allowed to file; never
    log them or include matched text in errors. ValueError when the check could not run or returned unexpected output,
    which files nothing either. As in gh_write, a host file that is there but does not read may name a terms file, so
    it fails the check; only a missing one means no terms."""
    terms = _privacy_terms()
    try:
        r = subprocess.run(['bash', os.path.join(_control.PLUGIN_ROOT, 'conveyor', 'privacy', 'check.sh')] + (['--terms', terms] if terms else []) + ['--json'],
                           input=title + '\n' + body + '\n', capture_output=True, text=True, timeout=30, check=False)
    except (OSError, subprocess.SubprocessError) as e:
        raise ValueError('the privacy check could not run') from e
    if r.returncode not in (0, 1):
        raise ValueError('the privacy check failed')
    try:
        raw = json.loads(r.stdout)
    except ValueError:
        raise ValueError('the privacy check failed') from None
    if not isinstance(raw, list) or (r.returncode == 1) != bool(raw):
        raise ValueError('the privacy check failed')
    title_lines = title.count('\n') + 1
    total_lines = title_lines + body.count('\n') + 1
    return [_privacy_hit(h, idx, title_lines, total_lines) for idx, h in enumerate(raw, 1)]

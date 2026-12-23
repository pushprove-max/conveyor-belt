# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: plugin-bugs.md note parsing, issue drafting, plugin repo lookup, and privacy check.
import json
import os
import platform
import re
import subprocess
import sys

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


def privacy_hits(title, body):
    """conveyor/privacy/check.sh on the title (line 1) and the body (the lines after it), with the host file's terms
    file as gh_write reads it (lib/issues.sh): each hit as 'the title: <pattern>' or 'body line <n>: <pattern>', never
    the matched text. ValueError when the check could not be made, which files nothing either. As in gh_write, a host
    file that is there but does not read may name a terms file, so it fails the check; only a missing one means no terms."""
    try:
        cfg = _control.host_file()
    except ValueError:
        if os.path.exists(_control.host_path()):
            raise ValueError("the host file does not read, so its terms file cannot be read") from None
        cfg = None
    terms = cfg.get('terms') if isinstance(cfg, dict) else None
    if terms:
        terms = os.path.expanduser(terms) if isinstance(terms, str) and terms.startswith('~/') else terms
        if not (isinstance(terms, str) and os.path.isfile(terms) and os.access(terms, os.R_OK)):
            raise ValueError("the host file's terms file cannot be read")
    try:
        r = subprocess.run(['bash', os.path.join(_control.PLUGIN_ROOT, 'conveyor', 'privacy', 'check.sh')] + (['--terms', terms] if terms else []),
                           input=title + '\n' + body + '\n', capture_output=True, text=True, timeout=30, check=False)
    except (OSError, subprocess.SubprocessError) as e:
        raise ValueError('the privacy check could not run') from e
    hits = [re.fullmatch(r'-:([0-9]+): (.+)', x) for x in r.stdout.splitlines()]
    if r.returncode not in (0, 1) or not all(hits) or (r.returncode == 1) != bool(hits):
        raise ValueError('the privacy check failed')
    return [f'the title: {h.group(2)}' if h.group(1) == '1' else f'body line {int(h.group(1)) - 1}: {h.group(2)}' for h in hits]

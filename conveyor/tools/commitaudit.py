# SPDX-License-Identifier: Apache-2.0
"""commitaudit.py [--repo <checkout>] (--since <sha|tag|Nd|all> [--head <sha>] | --diff <base>..<head> | --diff <sha>)
[--area <path>] [--diffs none|hotspots|all] [--patterns <file>] [--shas <file>] [--dismissed <id>[,<id>...]]
[--landed <file> [--tests <regex>]] [--state <dir> [--source commits|selfheals|both]] [--prompt] --out <file>: the bug classes of a
project's git history, as a complete JSON object. With --prompt it also prints one review window per line.
It reads:
  the commits of the range (`git log --no-merges`, newest first), up to --head (HEAD when it is
      not given; --diff names its own): --since all, every commit of it; --since <sha|tag>, the commits after it, never it; --since <N>d, those of the last N days;
      --diff <base>..<head>, those of that range, and --diff <sha> that commit alone. --area <path> keeps the commits
      that touch <path>, and of those only the lines of <path>;
  each commit's message: its findings, a single finding's subject (`fix(<scope>): [P<n>] <file>:<line> ...`) or each
      `### F<n>` section's `Finding: [P<n>] ...` (and its `Where: <file>:<line>`) of a batched one (`Review
      follow-ups`), with no section the subject's; its `Follow-up depth: <n>` (0 when it has none). A commit's
      trailers and its `## Done when` section are never read as findings (strip()). A bug commit is a `fix` commit or
      one with a finding;
  their diffs, in one `git log -p -U0 --text` stream (events()), so the repository's own attributes (`-diff`) hide no
      line: --diffs all, every file's; hotspots (the default), only the hotspot files' (found by a `--numstat` pass
      first, whose line counts this pass replaces); none, no lines, so no diffSignatures, and the line counts of
      --numstat alone, which counts none in a file git takes as binary;
  the patterns: PATTERNS, and those of --patterns <file> (a JSON list of objects of the same keys, pattern()); only a
      pattern's own files and exclude drop a hit, raw-fsync's guarded fallback in flushed(), raw-realpath's line of a
      here-document or quoted block, and what VIEWS leave of a line for raw-realpath and test-sleep (Matches; test-sleep's read with the lines before it);
  the defenses: the core card rules (CONVEYOR_CARD_RULES, else ../rules/card-core.md, as lib/paths.sh RULES), the
      pack's card rules (<repo>/.conveyor/card-rules.md), its area
      rules (areas) and its lint commands (lint.commands) in <repo>/.conveyor/project.json.
It writes {repo, headSha, mode (history or diff), range, scannedCommits (merges too), nonMergeCommits, bugCommits,
unpackedFindings, severityCounts {P0..P3}, fixOnFixRate (the bug commits of depth 1 or more, of all bug commits),
depthCounts {<depth>: <bug commits>}, cascades, diffSignatures, patternHits, defenses, hotspots, dismissed, landed}:
  dismissed: the pattern ids of --dismissed (the owner's accepted limits, lib/patternscan.sh), sorted, which a scan
      does not propose again;
  landed [{id, landedSha, before, after, outcome, baselineHealsPerWeek, afterHealsPerWeek}]: for each entry of
      --landed <file> (a JSON list of {id, landedSha, signature, area, and healIds, match and matchGlob if any}, landedlist() of pylib/landrate.py) whose
      landedSha the head holds, the {hits, exposed} commits of its signature, else of its match (whose test files
      are those --tests finds), in its area, as many commits before landedSha as after it (sides(), in a child process
      ended after COUNTSEC seconds), and their state (pylib/landrate.py);
      each null for neither a signature of a pattern nor a match; and, with --state, the self-heals a week on the files of its
      healIds before and after landedSha (null with none, healrates() of pylib/healaudit.py) (landed());
  cascades [{file, findings, p0, p1, days (first to last finding), diffChurn (the lines its bug commits changed in
      it), stillRate (the share of its findings that say the bug is still there), sampleShas}]: each file with
      WINDOWFINDINGS findings or more within WINDOWDAYS days, or DEEPCOMMITS commits or more of depth DEEPDEPTH or
      more that name it, most findings first;
  diffSignatures [{id, commits, recentCommits, p01Commits, sampleShas}]: each pattern that an added (or, for side
      del, a removed) line of a commit matches; recent is within RECENTDAYS days of the head commit;
  patternHits [{patternId, file, line, reason}]: in diff mode, each line of the whole diff of <base>..<head> that a
      pattern matches, at its line in <head> (a removed line: in <base>); [] in history mode;
  defenses {cardCoreWords, cardRulesWords, areaRules [{glob, file, words}], lintScripts};
  hotspots [{file, bugCommits, recentBugCommits, diffLines}]: the files the most bug commits changed.
With --state <dir> and --source selfheals or both (both is the default with --state; commits, with none), it reads the
self-heals list, its dropped entries and the docs list of the state folder <dir> (a missing file as empty) and writes
selfHeals too (selfheals(), pylib/healaudit.py), whose hotspots count the bug commits of the range above; --source
selfheals with no --since or --diff reads the whole history (--since all), and its JSON holds only repo, headSha,
mode, range, scannedCommits, defenses, selfHeals and, each when not empty, diffSignatures, dismissed and landed: no
commit audit. --source selfheals or both with no --state
is a bad argument.
sampleShas are newest first, at most MAXSAMPLES. With --shas <file>, the SHAs of the commits it read (newest first) go to <file>, one a line, written as <file> is: lib/patternscan.sh checks a card's PROOF
against them. A bad argument, a git failure or a patterns file it cannot read exits 1 with why.
commitaudit.py --similar [--repo <checkout>] reads a scan's cards ([{n, tier, target, proof, rule}], lib/patternscan.sh
psnotes()) on stdin and prints {<n>: <note>} for each card whose RULE is like a rule of the project's rule files
(similar()); cards it cannot read, or a git failure, exit 1 with why.
"""
import argparse
import fnmatch
import itertools
import json
import os
import re
import sqlite3
import subprocess
import sys
import tempfile
from collections import deque
from contextlib import closing, nullcontext

# The engine's Python library (../pylib), as `python3 -I -S` puts no PYTHONPATH on the path: its atomic writer.
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
from pylib.healaudit import (
    MAXSAMPLES,
    healrates,
    healtimes,
    selfheals,
)
from pylib.landrate import COUNTSEC, TIMELIMIT, landedlist, limited, outcome
from pylib.ruletext import defenses, notes
from pylib.shellline import shellcode, shelllines, sleepcode, sleeplines
from pylib.snapshot.facts import writeatomic

MAXBYTES = 65536
WINDOWDAYS = 7
WINDOWFINDINGS = 5
DEEPDEPTH = 2
DEEPCOMMITS = 3
RECENTDAYS = 30
DAY = 86400
WEEKDAYS = 7
HEADER, FIELD = '\x1e', '\x1f'
HERE = os.path.dirname(os.path.abspath(__file__))
ENV = {**os.environ, 'GIT_OPTIONAL_LOCKS': '0', 'LC_ALL': 'C'}
# --text: a file the change's own .gitattributes marks binary (`-diff`) still gives its lines, so it hides no trap.
GITLOG = ['-c', 'core.quotePath=false', 'log', '--no-merges', '--no-renames', '--no-color', '--no-ext-diff',
          '--no-textconv', '--text', f'--format={HEADER}%H{FIELD}%ct{FIELD}%B{FIELD}']
GITLOGM = ['-M' if x == '--no-renames' else x for x in GITLOG]  # sides(): a moved file is no new lines
GITDIFF = ['-c', 'core.quotePath=false', 'diff', '-U0', '--no-renames', '--no-color', '--no-ext-diff', '--no-textconv',
           '--text']
# The built-in diff traps: bugs this engine fixed more than once. The engine's portable helpers file is their one home,
# and the records' flush (flushed(), with its F_FULLFSYNC) is os.fsync's: of that file, only its guarded fallback
# (FALLBACK, at the end of `def flushed(fd):`) is no raw-fsync hit (fallback()); any other os.fsync there is.
# CODE: a line that is not a comment (a `#` line of shell or Python). VIEWS: what a built-in trap's regex reads of a
# line (pylib/shellline.py): raw-realpath, its shell code (quoted text left out but a `$(...)` or a `bash -c` text), on a line of shell only
# (Matches.shell()); test-sleep, the same, and nothing of a line with a `# sleep: <why>` comment. fixtures: a trap's own lines, [<file>, <line>],
# that it must match (hit) and must not (safe): the 13 safe lines of raw-realpath and test-sleep are the false hits of the 1.36.0 scan; pylib/tests/test_commitaudit.py runs them.
PORTABLE = 'conveyor/lib/portable.sh'
FSYNC = 'conveyor/pylib/tables.py'
FALLBACK = ['    full = getattr(fcntl, "F_FULLFSYNC", None)', '    if full is None:', '        os.fsync(fd)']
CODE = r'^(?!\s*#)'
T = 'conveyor/tests/x.test.sh'
PATTERNS = [
    {'id': 'raw-fsync', 'regex': CODE + r'.*\bos\.fsync\(',
     'reason': "os.fsync does not make a macOS drive flush its own cache, so a synced write can still be lost in a power cut",
     'fixtures': {'hit': [['conveyor/pylib/x.py', '    os.fsync' + '(fd)']],  # split: no hit of this file's own
                  'safe': [['conveyor/pylib/x.py', '    # os.fsync' + '(fd) alone is not enough']]}},
    {'id': 'raw-realpath', 'regex': CODE + r'(?:^|.*[\s;|&(\'"])realpath(?:\s|$)', 'files': ['*.sh'], 'exclude': [PORTABLE],
     'reason': 'realpath follows links out of the folder it checks, and stock macOS realpath has no -m: use p_realpath (lib/portable.sh)',
     'fixtures': {'hit': [['conveyor/lib/x.sh', 'd=$(realpath -m "$p")'], ['x.sh', 'realpath "$f"'],
                          ['x.sh', 'x="$(realpath -- "$p")"'], ['x.sh', 'cd /; realpath .'], ['x.sh', "sh -c 'realpath x'"]],
                  'safe': [
        ['.claude/hooks/codex-dispatch.sh', '        roots = [os.path.realpath(r) for r in roots]'],
        ['conveyor/pylib/snapshot/healthin.py', '    return a == b or (os.path.isdir(a) and os.path.isdir(b) and os.path.realpath(a) == os.path.realpath(b))'],
        ['conveyor/pylib/tests/foreman/test_plugin_notes.py', 'CODE = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.realpath(__file__)))))'],
        ['conveyor/pylib/tests/foreman/test_plugin_notes.py', '        self.t = os.path.realpath(tempfile.mkdtemp())'],
        ['conveyor/pylib/tests/foreman/test_plugin_notes_status.py', 'CODE = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.realpath(__file__)))))'],
        ['conveyor/pylib/tests/foreman/test_plugin_notes_status.py', '        self.t = os.path.realpath(tempfile.mkdtemp())'],
        ['x.sh', 'roots = [os.path.realpath(r) for r in roots]'], ['x.sh', 'd=$(p_realpath "$p")'],
        ['x.sh', 'echo "use realpath here"'], [PORTABLE, '  realpath -m -- "$1"'], ['docs/x.md', 'realpath -m "$p"']]}},
    {'id': 'gnu-only-call', 'regex': CODE + r'.*(\bdate\s+-d\b|\bstat\s+-c\b|-newermt\b)', 'files': ['*.sh'],
     'exclude': [PORTABLE], 'reason': 'a GNU-only date, stat or find call outside lib/portable.sh fails on macOS',
     'fixtures': {'hit': [['conveyor/lib/x.sh', 't=$(date -d "$d" +%s)']],
                  'safe': [[PORTABLE, 't=$(date -d "$d" +%s)'], ['x.py', "run(['date', '-d', d])  # date -d"]]}},
    {'id': 'test-sleep', 'regex': CODE + r'(?:^|.*[\s;&|(\'"])sleep\s+(?:--\s+)?(?!0+(?:\.0*)?(?![0-9.]))[0-9]',
     'files': ['*.test.sh'], 'reason': 'a sleep in a test waits its full time and fails under load: wait on an event barrier',
     'fixtures': {'hit': [[T, 'sleep 5'], [T, 'sleep 5 # sleep:'], [T, "echo '# sleep: x'; sleep 5"], [T, 'sleep 0.5'],
                          [T, 'bash -c "sleep 5"'], [T, "eval 'sleep 1'"], [T, 'x=$(sleep 1; echo)'], [T, 'sleep -- 2']],
                  'safe': [
        ['conveyor/tests/revive.test.sh', "  sleep 0 & ended=$!; wait $ended # sleep: a stand-in for the card's process, ended"],
        ['conveyor/tests/revive.test.sh', "  sleep 0 & ended=$!; wait $ended # sleep: a stand-in for the cards' processes, ended"],
        ['conveyor/tests/revive.test.sh', "  sleep 0 & ended=$!; wait $ended # sleep: a stand-in for the card's process, ended"],
        ['conveyor/tests/doctorchecks.test.sh', '  sleep 0 & gone=$!; wait $gone # sleep: a stand-in for the killed loop, ended'],
        ['conveyor/tests/doctorchecks.test.sh', '  ( exec 9>>"$ST/cards.jsonl.run" && flock 9 && echo held > "$STUB/held" && exec sleep 60 ) & hp=$! # sleep: a stand-in card that holds the run lock until killed below'],
        ['conveyor/tests/cardgit.test.sh', '    printf \'if [ "$1" = -C ] && [ "$2" = %q ] && [ -s "$STUB/hang" ] && [ "$3" = "$(cat "$STUB/hang")" ]; then rm -f "$STUB/hang"; exec sleep 30; fi\\n\' "$FXWT" # sleep: the stand-in\'s git call that hangs, stopped by cardgit()'],
        ['.claude/hooks/__tests__/bash-guardrails-deadline.test.sh', "WAIT='i=0; while [ ! -s /tmp/x.rc ] && [ $i -lt 45 ]; do sleep 5; i=$((i + 1)); done'"],
        [T, 'sleep 0'], [T, 'sleep 0.0'], [T, 'sleep -- 0'], [T, '  # sleep 5'], [T, 'sleep 3 # sleep: time must pass'],
        ['x.sh', 'sleep 5']]}},
]
PATTERNKEYS = ('id', 'regex', 'side', 'files', 'exclude', 'reason', 'fixtures')
VIEWS = {'raw-realpath': shellcode, 'test-sleep': sleepcode}
SUBJECT = re.compile(r'(\w+)(?:\([^)]*\))?!?:\s*(.*)')
TAG = re.compile(r'\[P([0-3])\]\s*(?:\[[A-Z]\d+\]\s*)*(\S*)')
SECTION = re.compile(r'### F\d+\s*')
DEPTH = re.compile(r'^Follow-up depth:\s*(\d+)\s*$', re.MULTILINE)
TRAILER = re.compile(r'(Conveyor card \S+|Co-Authored-By:.*|Closes #\d+.*|Follow-up depth:.*|Depends on:.*'
                     r'|Signed-off-by:.*|Rollout:.*)', re.IGNORECASE)
STILL = re.compile(r'\bstill\b', re.IGNORECASE)
HUNK = re.compile(r'@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@')
NUMSTAT = re.compile(r'(\d+|-)\t(\d+|-)\t(.+)')
# The share of a card's RULE words a rule must have for the card's note (similar()): a first value; it changes the note alone.
SIMILAR = 0.6


def pattern(entry, where):
    """One pattern, checked: an object of PATTERNKEYS only, else a ValueError that names <where>."""
    if not isinstance(entry, dict):
        raise TypeError(f'{where}: not an object')
    extra = sorted(set(entry) - set(PATTERNKEYS))
    if extra:
        raise ValueError(f'{where}: unknown key {extra[0]!r} (keys: {", ".join(PATTERNKEYS)})')
    pid, reason = entry.get('id'), entry.get('reason')
    if not isinstance(pid, str) or not re.fullmatch(r'[a-z0-9][a-z0-9-]*', pid):
        raise ValueError(f'{where}: id must be a name of a-z, 0-9 and -, not {pid!r}')
    compiled = regex(entry, 'regex', f'{where} ({pid})')
    side = entry.get('side', 'add')
    if side not in ('add', 'del'):
        raise ValueError(f'{where} ({pid}): side must be "add" or "del", not {side!r}')
    globs = {}
    for k in ('files', 'exclude'):
        v = entry.get(k, [])
        if not isinstance(v, list) or not all(isinstance(g, str) and g for g in v):
            raise ValueError(f'{where} ({pid}): {k} must be a list of non-empty strings')
        globs[k] = v
    if not isinstance(reason, str) or not reason.strip():
        raise ValueError(f'{where} ({pid}): reason must be a non-empty string')
    fx = entry.get('fixtures', {})
    if not isinstance(fx, dict) or set(fx) - {'hit', 'safe'} or not all(
            isinstance(v, list) and all(isinstance(x, list) and len(x) == 2 and all(isinstance(s, str) for s in x)
                                        for x in v) for v in fx.values()):
        raise ValueError(f'{where} ({pid}): fixtures must be {{"hit": [[<file>, <line>], ...], "safe": [...]}}')
    return {'id': pid, 'rx': compiled, 'side': side, 'files': globs['files'], 'exclude': globs['exclude'],
            'reason': reason, 'view': None}


def regex(entry, key, where):
    """The compiled regex of a pattern's <key>, a non-empty string; else a ValueError that names <where>."""
    rx = entry.get(key)
    if not isinstance(rx, str) or not rx:
        raise ValueError(f'{where}: {key} must be a non-empty string')
    try:
        return re.compile(rx)
    except re.error as e:
        raise ValueError(f'{where}: {key} {rx!r} does not compile: {e}') from None


class Matches:
    """The patterns the changed lines of <rev> (a commit, or a diff's head) in <repo> match. Only a pattern's own file
    scope (files, exclude) drops a hit, of raw-fsync's, the guarded fallback of flushed() as <rev> has it
    (fallback()), of raw-realpath's and test-sleep's, the line read in its file (shell()), and a built-in's view (VIEWS): no other line of the change can, so a comment or a name added beside a trap never hides it."""

    def __init__(self, pats, repo, rev):
        self.pats, self.found, self.repo, self.rev, self.files = pats, [], repo, rev, {}

    def line(self, side, path, no, text):
        self.found += [(p, path, no) for p in self.pats if p['side'] == side and matches(p, path, text)
                       and not (p['id'] == 'raw-fsync' and path == FSYNC and self.fallback(path, no, text))
                       and not (p['id'] in VIEWS and not self.shell(p, path, no, text))]

    def shell(self, p, path, no, text):
        """Whether <p>'s hit on line <no> of <path> stands in the file at the revision (pylib/shellline.py): raw-realpath's on a line of shell (shelllines()), not of a here-document or a quoted block; test-sleep's when its view of the line, read with the quotes and here-documents of the lines before (sleeplines()), still matches. A file it cannot read, or whose line is not <text>, keeps the hit."""
        lines = self.read(path)
        if no > len(lines) or lines[no - 1] != text:
            return True
        return no in shelllines(lines) if p['id'] == 'raw-realpath' else bool(p['rx'].search(sleeplines(lines).get(no, '')))

    def read(self, path):
        if path not in self.files:
            r = subprocess.run(['git', '-C', self.repo, 'cat-file', 'blob', f'{self.rev}:{path}'],
                               capture_output=True, env=ENV, check=False)
            self.files[path] = r.stdout.decode('utf-8', 'replace').split('\n') if r.returncode == 0 else []
        return self.files[path]

    def fallback(self, path, no, text):
        """Whether line <no> of <path> at the revision is the hit's own <text> and ends FALLBACK, under
        `def flushed(fd):` as the last line above it that starts in column 1; a file the revision does not have is no
        fallback. Its lines are cut at '\\n' only, as git numbers them: splitlines() also cuts at U+2028 and the like,
        so a docstring could move the fallback's text onto the line number of a raw os.fsync."""
        lines = self.read(path)
        if no < len(FALLBACK) or no > len(lines) or lines[no - 1] != text \
                or lines[no - len(FALLBACK):no] != FALLBACK:
            return False
        return next((x for x in reversed(lines[:no]) if x[:1].strip()), None) == 'def flushed(fd):'


def patterns(path):
    """PATTERNS, then those of the patterns file <path> (a JSON list), each id once."""
    out = [{**pattern(p, f'built-in pattern {i}'), 'view': VIEWS.get(p['id'])} for i, p in enumerate(PATTERNS, 1)]
    if path:
        try:
            with open(path, encoding='utf-8') as fh:
                data = json.load(fh)
        except OSError as e:
            raise ValueError(f'the patterns file {path} cannot be read: {e.strerror}') from None
        except json.JSONDecodeError as e:
            raise ValueError(f'the patterns file {path} is not JSON at line {e.lineno}: {e.msg}') from None
        if not isinstance(data, list):
            raise ValueError(f'the patterns file {path} is not a JSON list of patterns')
        out += [pattern(p, f'{path} entry {i}') for i, p in enumerate(data, 1)]
    seen = set()
    for p in out:
        if p['id'] in seen:
            raise ValueError(f'the pattern id {p["id"]} is given twice')
        seen.add(p['id'])
    return out


def matches(p, path, text):
    """Whether pattern <p> matches line <text> of <path>: its files, and its regex over the line (or its view of it)."""
    return applies(p, path) and bool(p['rx'].search(p['view'](text) if p['view'] else text))


def applies(p, path):
    return (not p['files'] or any(fnmatch.fnmatchcase(path, g) for g in p['files'])) \
        and not any(fnmatch.fnmatchcase(path, g) for g in p['exclude']) and not (p.get('skip') and p['skip'](path))


def strip(lines):
    """A message's lines less Conveyor's boilerplate: its trailers and its `## Done when` section."""
    out, skip = [], False
    for line in lines:
        if line.startswith('#'):
            skip = line.strip() == '## Done when'
        if not skip and not TRAILER.fullmatch(line.strip()):
            out.append(line)
    return out


def filepart(token):
    """The file of a finding's `<file>:<line>` token, or None for a token that names no file."""
    t = re.sub(r'(:\d+)+(-\d+)?[.,;:]?$', '', (token or '').strip('`'))
    return t if t and ('/' in t or '.' in t) and not t.startswith(('[', '(')) else None


def finding(text, where=None):
    """{sev, file, still} of a `[P<n>] <file>:<line> ...` text, or None for a text with no such tag at its start."""
    m = TAG.match(text.strip())
    if not m:
        return None
    w = (where or '').split()
    return {'sev': f'P{m[1]}', 'file': filepart(w[0]) if w else filepart(m[2]), 'still': bool(STILL.search(text))}


def findings(message):
    """The findings of one commit message: its `### F<n>` sections' or, with none, its subject's."""
    lines = message.split('\n')
    out, cur = [], None
    for line in strip(lines[1:]) + ['#']:
        if line.startswith('#'):
            if cur and cur['finding']:
                f = finding(cur['finding'], cur['where'])
                out += [f] if f else []
            cur = {'finding': None, 'where': None} if SECTION.fullmatch(line) else None
        elif cur is not None and line.startswith('Finding: '):
            cur['finding'] = line[len('Finding: '):]
        elif cur is not None and line.startswith('Where: '):
            cur['where'] = line[len('Where: '):]
    if out:
        return out
    m = SUBJECT.fullmatch(lines[0].strip())
    f = finding(m[2] if m else lines[0])
    return [f] if f else []


def commit(header):
    """A commit of a `git log` header: {sha, time, findings, depth, bug, files: {<path>: [added, removed]}, sigs}."""
    sha, ct, message = header.split(FIELD, 3)[:3]
    fs = findings(message.strip('\n'))
    m = SUBJECT.fullmatch(message.split('\n', 1)[0].strip())
    d = DEPTH.search(message)
    return {'sha': sha, 'time': int(ct), 'findings': fs, 'depth': int(d[1]) if d else 0,
            'bug': bool(fs) or bool(m and m[1].lower() == 'fix'), 'files': {}, 'sigs': set()}


def diffpath(rest):
    """The new path of a `diff --git a/<x> b/<y>` line's <rest>."""
    if rest.endswith('"'):
        return rest[rest.rfind(' "b/') + 4:-1]
    return rest[rest.rfind(' b/') + 3:]


class Stream:
    """The reader of a git log or diff stream, a line at a time (feed()): its events are ('commit', header),
    ('file', path), ('stat', path, added, removed) and ('add'|'del', path, line, text), a 'del' path a moved file's old
    one. A hunk's lines are read by its counts, so an added line that looks like a header is still a line."""

    def __init__(self):
        self.head: list[str] | None = None
        self.path = self.old = ''
        self.left = [0, 0]
        self.no = [0, 0]

    def feed(self, line):
        if self.head is not None:
            return self.header(line)
        if self.left[0] or self.left[1]:
            ev = self.hunk(line)
            if ev is not None:
                return ev
        if line.startswith(HEADER):
            self.head, self.path = [], ''
            return self.header(line[1:])
        return self.meta(line)

    def header(self, line):
        assert self.head is not None
        self.head.append(line)
        text = '\n'.join(self.head)
        if text.count(FIELD) < 3:
            return []
        self.head = None
        return [('commit', text)]

    def hunk(self, line):
        """The event of a line of the hunk being read, [] for a `\\ No newline` line, None when the hunk is over."""
        side = {'-': 0, '+': 1}.get(line[:1])
        if side is not None and self.left[side]:
            self.left[side] -= 1
            self.no[side] += 1
            return [('del' if side == 0 else 'add', self.old if side == 0 else self.path, self.no[side] - 1, line[1:])]
        if line.startswith('\\'):
            return []
        self.left = [0, 0]
        return None

    def meta(self, line):
        if line.startswith('diff --git '):
            self.path = self.old = diffpath(line[len('diff --git '):])
            return [('file', self.path)]
        if line.startswith(('--- a/', '+++ b/')):
            setattr(self, 'old' if line[0] == '-' else 'path', line[len('--- a/'):])
        elif m := HUNK.match(line):
            self.no = [int(m[1]), int(m[3])]
            self.left = [1 if m[2] is None else int(m[2]), 1 if m[4] is None else int(m[4])]
        elif m := NUMSTAT.fullmatch(line):
            return [('stat', m[3], 0 if m[1] == '-' else int(m[1]), 0 if m[2] == '-' else int(m[2]))]
        return []


def events(lines):
    """The events (Stream) of the byte lines of a git log or diff stream."""
    s = Stream()
    for raw in lines:
        yield from s.feed(raw.decode('utf-8', 'replace').rstrip('\n'))


def gitlines(repo, args):
    """The lines of `git <args>` in <repo>, as they come; a ValueError with git's error when it fails."""
    with tempfile.TemporaryFile() as err:
        p = subprocess.Popen(['git', '-C', repo, *args], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                             stderr=err, env=ENV)
        assert p.stdout is not None
        try:
            yield from p.stdout
        finally:
            p.stdout.close()
            rc = p.wait()
        if rc:
            err.seek(0)
            raise ValueError(f'git {args[2] if args[0] == "-c" else args[0]} failed: '
                             f'{err.read().decode("utf-8", "replace").strip()}')


def git(repo, *args, data=None):
    r = subprocess.run(['git', '-C', repo, *args], input=data, capture_output=True, env=ENV, check=False)
    if r.returncode:
        raise ValueError(f'git {args[0]} {" ".join(args[1:2])} failed: {r.stderr.decode("utf-8", "replace").strip()}')
    return r.stdout.decode('utf-8', 'replace').strip()


def scan(repo, revs, paths, diffs, pats, renames=False, inside=None):
    return list(walk(repo, revs, paths, diffs, pats, renames, inside))


def walk(repo, revs, paths, diffs, pats, renames=False, inside=None):
    """The commits of `git log <revs> -- <paths>`, newest first, each once its diff is read, with their files, sigs and
    hits (found: [(pattern, path, line)]); a moved file is a file removed and one added, or with renames a move (-M over
    each commit's whole diff, --full-diff, so one moved in from outside <paths> too); inside(path) keeps its files."""
    cur, log = None, GITLOGM + ['--full-diff'] if renames else GITLOG
    stream = events(gitlines(repo, log + (['-p', '-U0'] if diffs else ['--numstat']) + revs + ['--', *paths]))
    for ev in itertools.chain(stream, [('commit', None)]):  # the last commit ends at the stream's end
        if ev[0] == 'commit':
            if cur is not None:
                cur['sigs'] = {p['id'] for p, _, _ in cur.setdefault('found', cur.pop('m').found)}
                yield cur
            cur = None if ev[1] is None else {**(c := commit(ev[1])), 'm': Matches(pats, repo, c['sha'])}
        elif cur is None or (inside and not inside(ev[1])):
            continue
        elif ev[0] == 'file':
            cur['files'].setdefault(ev[1], [0, 0])
        elif ev[0] == 'stat':
            f = cur['files'].setdefault(ev[1], [0, 0])
            f[0] += ev[2]
            f[1] += ev[3]
        else:
            f = cur['files'].setdefault(ev[1], [0, 0])
            f[0 if ev[0] == 'add' else 1] += 1
            cur['m'].line(*ev)


def samples(commits):
    return [c['sha'] for c in sorted(commits, key=lambda c: -c['time'])][:MAXSAMPLES]


def history(commits, headtime, evidence, shas):
    """Fold the stream once. Sort findings on disk so bursts can span any number of pages."""
    recent = headtime - RECENTDAYS * DAY
    hot, sigs, depths = {}, {}, {}
    sevs = {f'P{i}': 0 for i in range(4)}
    count = bugs = 0
    with closing(sqlite3.connect('')) as db:
        db.execute('CREATE TABLE burst(file, stamp, sha, sev, still, depth, churn)')
        for c in commits:
            count += 1
            if shas:
                print(c['sha'], file=shas)
            if evidence:
                row = {'sha': c['sha']}
                if c['bug']:
                    row.update(depth=c['depth'], findings=c['findings'], files=list(c['files']))
                if c['sigs']:
                    row['signatures'] = sorted(c['sigs'])
                print(compact(row), file=evidence)
            if c['bug']:
                bugs += 1
                depths[c['depth']] = depths.get(c['depth'], 0) + 1
                for file, lines in c['files'].items():
                    h = hot.setdefault(file, {'file': file, 'bugCommits': 0, 'recentBugCommits': 0, 'diffLines': 0})
                    h['bugCommits'] += 1
                    h['recentBugCommits'] += c['time'] >= recent
                    h['diffLines'] += sum(lines)
            for f in c['findings']:
                sevs[f['sev']] += 1
                if f['file']:
                    db.execute('INSERT INTO burst VALUES (?,?,?,?,?,?,?)',
                               (f['file'], c['time'], c['sha'], f['sev'], f['still'], c['depth'],
                                sum(c['files'].get(f['file'], ()))))
            for key in c['sigs']:
                s = sigs.setdefault(key, {'id': key, 'commits': 0, 'recentCommits': 0, 'p01Commits': 0, 'sampleShas': []})
                s['commits'] += 1
                s['recentCommits'] += c['time'] >= recent
                s['p01Commits'] += any(f['sev'] in ('P0', 'P1') for f in c['findings'])
                s['sampleShas'].append({'time': c['time'], 'sha': c['sha']})
                s['sampleShas'].sort(key=lambda x: -x['time'])
                del s['sampleShas'][MAXSAMPLES:]
        for s in sigs.values():
            s['sampleShas'] = samples(s['sampleShas'])
        bursts = []
        rows = db.execute('SELECT * FROM burst ORDER BY file, stamp DESC, rowid')
        for file, group in itertools.groupby(rows, lambda r: r[0]):
            times = deque(maxlen=WINDOWFINDINGS)
            own, prev, burst = [], None, False
            p0 = p1 = still = deep = churn = n = 0
            for _, stamp, sha, sev, remains, depth, lines in group:
                if not n:
                    newest = stamp
                n += 1
                p0 += sev == 'P0'
                p1 += sev == 'P1'
                still += remains
                times.append(stamp)
                burst |= len(times) == WINDOWFINDINGS and times[0] - stamp <= WINDOWDAYS * DAY
                if sha != prev:
                    prev = sha
                    deep += depth >= DEEPDEPTH
                    churn += lines
                    if len(own) < MAXSAMPLES:
                        own.append(sha)
            if burst or deep >= DEEPCOMMITS:
                bursts.append({'file': file, 'findings': n, 'p0': p0, 'p1': p1, 'days': round((newest - stamp) / DAY, 1),
                               'diffChurn': churn, 'stillRate': round(still / n, 2), 'sampleShas': own})
    return {'nonMergeCommits': count, 'bugCommits': bugs, 'unpackedFindings': sum(sevs.values()),
            'severityCounts': sevs, 'fixOnFixRate': round((bugs - depths.get(0, 0)) / bugs, 3) if bugs else 0.0,
            'depthCounts': {str(k): depths[k] for k in sorted(depths)},
            'cascades': sorted(bursts, key=lambda x: (-x['findings'], -(x['p0'] + x['p1']), x['file'])),
            'diffSignatures': sorted(sigs.values(), key=lambda x: (-x['commits'], x['id'])),
            'hotspots': sorted(hot.values(), key=lambda h: (-h['bugCommits'], -h['diffLines'], h['file']))}


def reviewed(repo, revs, paths, diffs, pats):
    if diffs != 'hotspots':
        yield from walk(repo, revs, paths, diffs == 'all', pats)
        return
    # Filter the patch stream in-process. Passing every hot path to git can overflow argv.
    hot = {f for c in walk(repo, revs, paths, False, pats) if c['bug'] for f in c['files']}
    yield from walk(repo, revs, paths, bool(hot), pats, inside=hot.__contains__)


def similar(repo, cards):
    """The note of each card of <cards> whose RULE is like a rule of the project's rule files, SIMILAR or more of its
    words (notes(), pylib/ruletext.py), with the files each proof commit changed read from <repo>."""
    return notes(repo, cards, lambda s: [p for p in git(repo, 'diff-tree', '-r', '--root', '--no-commit-id', '--no-renames',
                                                         '--name-only', '-z', s).split('\0') if p], SIMILAR)


def revision(repo, rev, what):
    if not rev or rev.startswith('-'):
        raise ValueError(f'{what} {rev!r} is not a commit')
    try:
        return git(repo, 'rev-parse', '--verify', '--quiet', f'{rev}^{{commit}}')
    except ValueError:
        raise ValueError(f'{what} {rev!r} is not a commit of {repo}') from None


def hits(repo, base, head, paths, pats):
    m = Matches(pats, repo, head)
    for ev in events(gitlines(repo, GITDIFF + [base, head, '--', *paths])):
        if ev[0] in ('add', 'del'):
            m.line(*ev)
    return [{'patternId': p['id'], 'file': path, 'line': no, 'reason': p['reason']} for p, path, no in m.found]


def compact(value):
    return json.dumps(value, separators=(',', ':'))


def pages(facts, evidence, topics, width):
    """Repeat global counts. Each list item belongs to one window, including overflow evidence."""
    groups = []

    def header(obj, path=()):
        out = {}
        for key, value in obj.items():
            if isinstance(value, list):
                groups.append((path + (key,), value))
                out[key] = []
            elif isinstance(value, dict) and len(compact(value)) > 4096 and all(isinstance(n, int) for n in value.values()):
                groups.append((path + (key,), [{k: v} for k, v in value.items()]))
                out[key] = {}
            elif isinstance(value, dict):
                out[key] = header(value, path + (key,))
            else:
                out[key] = value
        return out

    base = compact(header(facts))
    if len(base) > MAXBYTES // 2:
        raise ValueError('the global counts exceed the review page size')
    groups.sort(key=lambda item: item[0][-1] != 'dropStale')
    if topics:
        groups.insert(0, (('known',), reversed(topics['known'])))
        groups.insert(1, (('closed',), reversed(topics['closed'])))
    if evidence:
        evidence.seek(0)
        groups.append((('commits',), map(json.loads, evidence)))
    sent = False
    page = json.loads(base)
    used = len(base)
    for path, rows in groups:
        for index, row in enumerate(rows):
            data = compact(row)
            if len(data) > MAXBYTES // 2 - 256:
                # One commit or cluster may itself span pages. Keep its identity and ordered JSON fragments.
                if used > len(base):
                    yield compact(page)
                    page, used = json.loads(base), len(base)
                sent = True
                for start in range(0, len(data), 8192):
                    yield compact(dict(page, fragment={'path': path, 'index': index, 'offset': start, 'length': len(data),
                                                       'json': data[start:start + 8192]}))
                continue
            full = path[-1] == 'dropStale' and len(page['selfHeals']['dropStale']) >= 50
            if path[0] in ('known', 'closed'):
                full = len(page.get(path[0], ())) >= width
            if used + len(data) + 32 > MAXBYTES or full:
                yield compact(page)
                page, used = json.loads(base), len(base)
            target = page
            for key in path[:-1]:
                target = target[key]
            if isinstance(target.get(path[-1]), dict):
                target[path[-1]].update(row)
            else:
                target.setdefault(path[-1], []).append(row)
            used += len(data) + 32
    if used > len(base) or not sent:
        yield compact(page)


def revrange(repo, a):
    """(mode, base, head, revs, range text) of --diff or --since; base is None in history mode."""
    base = None
    if a.diff:
        mode = 'diff'
        if '..' in a.diff:
            b, h = a.diff.split('..', 1)
            if h.startswith('.'):
                raise ValueError(f'--diff {a.diff!r}: give <base>..<head>, not a ... range')
            base, head = revision(repo, b, '--diff base'), revision(repo, h, '--diff head')
            revs, rng = [f'{base}..{head}'], f'{base}..{head}'
        else:
            head = revision(repo, a.diff, '--diff')
            try:
                base = git(repo, 'rev-parse', '--verify', '--quiet', f'{head}^1')
                revs = [f'{head}^!']
            except ValueError:
                base = git(repo, 'hash-object', '-t', 'tree', '--stdin', data=b'')
                revs = [head, '--max-count=1']
            rng = f'{head}^!'
    else:
        mode, head = 'history', revision(repo, a.head or 'HEAD', '--head')
        if a.since == 'all':
            revs, rng = [head], 'all'
        elif re.fullmatch(r'\d+d', a.since):
            # Pin the cutoff once for both log passes and the count.
            cutoff = git(repo, 'rev-parse', f'--since={a.since[:-1]} days ago')
            revs, rng = [head, cutoff], f'last {a.since[:-1]} days'
        else:
            s = revision(repo, a.since, '--since')
            revs, rng = [f'{s}..{head}'], f'{s}..{head}'
    return mode, base, head, revs, rng


def dismissed(text):
    """The pattern ids of --dismissed <id>[,<id>...], sorted; a ValueError that names an id that is not one."""
    ids = text.split(',') if text else []
    for i, x in enumerate(ids, 1):
        if not re.fullmatch(r'[a-z0-9][a-z0-9-]{0,63}', x):
            raise ValueError(f'--dismissed id {i} {x!r} is not a pattern id of a-z, 0-9 and -')
    return sorted(set(ids))


def sides(repo, head, sha, area, p):
    """{before, after}, each {hits, exposed}, of pattern p around landedSha sha, which is on neither side: after, the
    non-merge commits of sha..head; before, as many before sha (fewer when the history is shorter). Both keep only the
    commits and lines of area, when given. The log is read with -M over each commit's whole diff, so a moved file's
    lines are no hits, a file moved into area from outside it too. A commit is exposed when it adds or removes a line of
    a file p counts (applies()), and a hit when such a line matches p."""
    a = area.rstrip('/') if area else ''
    paths, inside = ([f':(top,literal){a}'], lambda f: f == a or f.startswith(a + '/')) if a else ([], None)
    parents = git(repo, 'rev-list', '--parents', '--max-count=1', sha).split()[1:]
    def side(revs):
        count = hits = exposed = 0
        if revs:
            for c in walk(repo, revs, paths, True, [p], renames=True, inside=inside):
                count += 1
                if any((a or d) and applies(p, f) for f, (a, d) in c['files'].items()):
                    exposed += 1
                    hits += p['id'] in c['sigs']
        return count, {'hits': hits, 'exposed': exposed}

    n, after = side([f'{sha}..{head}'])
    _, before = side(parents + [f'--max-count={n}'] if parents and n else [])
    return {'before': before, 'after': after}


def landed(repo, head, headtime, pats, patfile, entries, heals, tests=''):
    """[{id, landedSha, before, after, outcome, baselineHealsPerWeek, afterHealsPerWeek}] of each entry whose
    landedSha is a commit that head holds (any other is left out): sides() of its signature, else of its match, each
    less the fixtures and test files that pylib/detector.py skipper() leaves out (with the test files' expression
    tests), in its area, counted in a child process of its own
    (tools/detectors.py --count, pylib/landrate.py limited()) that is ended after COUNTSEC seconds, and its outcome() of
    the two; one that is ended has before and after null and the outcome TIMELIMIT, and the scan goes on. One with
    neither a signature of a pattern nor a match is not counted: before, after and outcome null. The heal rates
    are those of the self-heals heals (healtimes()) on the files of its healIds, in as many weeks (at least 1) before
    landedSha as after it (healrates()); null with none."""
    ids, out = {p['id'] for p in pats}, []
    for e in entries:
        sha, sig = e['landedSha'], e['signature']
        if subprocess.run(['git', '-C', repo, 'merge-base', '--is-ancestor', sha, head],
                          capture_output=True, env=ENV, check=False).returncode:
            continue
        at = int(git(repo, 'log', '-1', '--format=%ct', sha))
        b, f = healrates(heals, set(e.get('healIds', [])), at, max((headtime - at) / (WEEKDAYS * DAY), 1), WEEKDAYS * DAY)
        s, state = None, None
        det = sig if sig in ids else e.get('match') and {'match': e['match'], 'glob': e['matchGlob']}
        if det:
            r = limited([sys.executable, '-I', '-S', os.path.join(HERE, 'detectors.py'), '--count',
                         json.dumps([repo, head, sha, e['area'], det, patfile, tests])], COUNTSEC)
            if r is not None and r[0]:
                raise ValueError(f'the count of {e["id"]} failed: {r[2].strip()}')
            s = None if r is None else json.loads(r[1])
            state = TIMELIMIT if s is None else outcome(s)
        out.append({'id': e['id'], 'landedSha': sha, 'before': s and s['before'], 'after': s and s['after'],
                    'outcome': state, 'baselineHealsPerWeek': b, 'afterHealsPerWeek': f})
    return out


def run(a, evidence):
    repo = git(a.repo, 'rev-parse', '--show-toplevel')
    paths = [f':(top,literal){a.area}'] if a.area else []
    pats = patterns(a.patterns)
    topics = None
    if a.topics:
        with open(a.topics, encoding='utf-8') as src:
            topics = json.load(src)
        a.dismissed = ','.join(topics['dismissed'])
    gone, entries = dismissed(a.dismissed), landedlist(a.landed) if a.landed else []
    mode, base, head, revs, rng = revrange(repo, a)
    headtime = int(git(repo, 'log', '-1', '--format=%ct', head))
    commits = reviewed(repo, revs, paths, a.diffs, pats)
    if a.shas:
        with tempfile.NamedTemporaryFile(mode='w', encoding='ascii', dir=os.path.dirname(a.shas), delete=False) as shas:
            try:
                stats = history(commits, headtime, evidence, shas)
                shas.close()
                os.replace(shas.name, a.shas)
            except BaseException:
                os.unlink(shas.name)
                raise
    else:
        stats = history(commits, headtime, evidence, None)
    scanned = int(git(repo, 'rev-list', '--count', *revs, '--', *paths))
    doc = {'repo': repo, 'headSha': head, 'mode': mode, 'range': rng, 'scannedCommits': scanned}
    doc.update(stats)
    doc['patternHits'] = hits(repo, base, head, paths, pats) if mode == 'diff' else []
    doc['defenses'] = defenses(repo)
    heals = healtimes(a.state, TAG) if a.state and any(e.get('healIds') for e in entries) else []
    doc['dismissed'], doc['landed'] = gone, landed(repo, head, headtime, pats, a.patterns, entries, heals, a.tests)
    keys = ('repo', 'headSha', 'mode', 'range', 'scannedCommits', 'nonMergeCommits', 'bugCommits', 'unpackedFindings',
            'severityCounts', 'fixOnFixRate', 'depthCounts', 'cascades', 'diffSignatures', 'patternHits', 'defenses',
            'hotspots', 'dismissed', 'landed')
    if a.source == 'selfheals':
        # The self-heals alone: no commit audit, but each key the scan's reader reads (lib/patternscan.sh): the
        # defenses, and, when not empty (a missing one reads as empty there), the diff signatures a PATTERN names
        # (psparse()), the dismissed patterns and the landed measurements (psstore()).
        keys = ('repo', 'headSha', 'mode', 'range', 'scannedCommits', 'defenses') + tuple(
            k for k in ('diffSignatures', 'dismissed', 'landed') if doc[k])
    facts = {k: doc[k] for k in keys}
    if a.source != 'commits':
        sh = facts['selfHeals'] = healsof(repo, a.state, head, stats['hotspots'])
        for key in ('dropStale', 'promoteHarm', 'clusters'):
            sh[key + 'Count'] = len(sh[key])
    if a.prompt:
        for page in pages(facts, evidence, topics, a.topic_page):
            print(page)
    return compact(facts) + '\n'


def healsof(repo, state, head, hot):
    tree = {p for p in git(repo, 'ls-tree', '-r', '--name-only', '-z', head).split('\0') if p}
    churn = {h['file']: h['bugCommits'] for h in hot}
    return selfheals(state, tree, lambda p: git(repo, 'cat-file', 'blob', f'{head}:{p}'), churn, TAG, STILL)


def similarmain(argv):
    """commitaudit.py --similar [--repo <checkout>]: the cards on stdin, their notes (similar()) on stdout."""
    p = argparse.ArgumentParser(prog='commitaudit.py --similar')
    p.add_argument('--repo', default='.')
    a = p.parse_args(argv)
    try:
        print(json.dumps(similar(git(a.repo, 'rev-parse', '--show-toplevel'), json.load(sys.stdin))))
    except (ValueError, TypeError, OSError) as e:
        print(f'commitaudit.py: {e}', file=sys.stderr)
        return 1
    return 0


def main(argv=None):
    argv = sys.argv[1:] if argv is None else argv
    p = argparse.ArgumentParser(prog='commitaudit.py', description=__doc__.split('\n', 1)[0])
    p.add_argument('--repo', default='.')
    g = p.add_mutually_exclusive_group()
    g.add_argument('--since')
    g.add_argument('--diff')
    p.add_argument('--area')
    p.add_argument('--diffs', choices=('none', 'hotspots', 'all'), default='hotspots')
    p.add_argument('--patterns')
    p.add_argument('--shas')
    p.add_argument('--dismissed', default='')
    p.add_argument('--topics')
    p.add_argument('--topic-page', type=int, default=100)
    p.add_argument('--landed')
    p.add_argument('--tests', default='')
    p.add_argument('--head')
    p.add_argument('--state')
    p.add_argument('--source', choices=('commits', 'selfheals', 'both'))
    p.add_argument('--out', required=True)
    p.add_argument('--prompt', action='store_true', help='print one review page per line')
    a = p.parse_args(argv)
    a.source = a.source or ('both' if a.state is not None else 'commits')
    if a.source != 'commits' and (a.state is None or not os.path.isdir(a.state)):
        p.error(f'--source {a.source} needs --state <dir>, the state folder' + (f': {a.state!r} is no folder' if a.state else ''))
    if a.since is None and a.diff is None:
        if a.source != 'selfheals':
            p.error('one of the arguments --since --diff is required')
        a.since = 'all'
    if a.head is not None and a.diff:
        p.error('--head is for --since; --diff names its own head')
    if a.area is not None and (not a.area.strip('/') or a.area.startswith(('-', '/')) or '..' in a.area.split('/')):
        p.error(f'--area {a.area!r} is not a path in the repository')
    if a.area:
        a.area = a.area.rstrip('/')
    try:
        re.compile(a.tests)
    except re.error as e:
        p.error(f'--tests {a.tests!r} is not a regular expression: {e}')
    try:
        spool = a.prompt and a.source != 'selfheals'
        with tempfile.TemporaryFile(mode='w+', encoding='utf-8') if spool else nullcontext() as evidence:
            text = run(a, evidence)
        if not writeatomic(a.out, text):
            raise ValueError(f'{a.out} could not be written')
    except (ValueError, TypeError, OSError, sqlite3.Error) as e:
        print(f'commitaudit.py: {e}', file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(similarmain(sys.argv[2:]) if sys.argv[1:2] == ['--similar'] else main())

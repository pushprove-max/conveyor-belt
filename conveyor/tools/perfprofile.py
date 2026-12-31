# SPDX-License-Identifier: Apache-2.0
"""Turn a local performance profile into schema v1: leaf cost by code of one Git commit, with no private data.

{version: 1, commit, capturedAt, source, metric, total, entries: [{path, symbol?, line?, self, calls?}]}

normalize() reads schema v1 JSON (.json), a V8 CPU profile (.cpuprofile) or collapsed stacks (.folded). export() reads
a Python pstats file, which is marshal data: only `conveyor.sh perf-export` calls it, on a file the user trusts.
Only a schema v1 file names its own commit. For the other formats the caller gives the commit that was profiled.
`total` is the whole measured cost, that of dropped frames included, so an entry's share of it is honest.
An error never quotes the profile, because its text can be private.
"""
import json
import marshal
import os
import re
import stat
import subprocess
import sys
import tempfile
from collections import Counter
from datetime import datetime, timedelta, timezone
from pathlib import PurePosixPath
from urllib.parse import unquote

HERE = os.path.dirname(os.path.abspath(__file__))
if HERE not in sys.path:
    sys.path.insert(0, HERE)
import auditcommon
import commitaudit as ca
from concurrencyaudit_scan import _nonpy_scopes, _py_scopes
from pylib.privacy import PrivacyError, scan_file
from ssotaudit_scan import prepare_files

MAX_BYTES = 64 * 1024 * 1024
MAX_ENTRIES = 200_000  # entries, V8 nodes, V8 samples, stack lines or pstats functions of one file
MAX_NESTING = 32  # brackets of a JSON file
MAX_STACK = 4096  # frames of one collapsed stack
MAX_MEASURE = 2 ** 53  # the largest whole number that every JSON reader keeps exact
METRICS = frozenset({'cpu_us', 'wall_us', 'allocated_bytes', 'read_bytes', 'written_bytes', 'queries', 'samples'})
SOURCES = frozenset({'json', 'cpuprofile', 'folded', 'pstats'})
TIME_FORMAT = '%Y-%m-%dT%H:%M:%SZ'
COMMIT_RE = re.compile(r'[0-9a-f]{40}|[0-9a-f]{64}')
# A string that a cut file leaves open runs to the end: a scan again from each quote in it takes quadratic time.
JSON_TOKEN_RE = re.compile(r'"[^"\\]*(?:\\.[^"\\]*)*"?|([\[{])|([\]}])', re.DOTALL)
COUNT_RE = re.compile(r'[0-9]{1,16}')
# `symbol (path:line)` as py-spy writes it, or `path:symbol:line`; the line is optional in both.
FRAME_RES = (
    re.compile(r'(?P<symbol>.+?) \((?P<path>.+?)(?::(?P<line>[0-9]{1,9}))?\)'),
    re.compile(r'(?P<path>(?:file://)?[^:]+):(?P<symbol>[^:]+)(?::(?P<line>[0-9]{1,9}))?'),
)


class ProfileError(ValueError):
    """The profile cannot be used; the text says why and holds nothing of the profile."""


def _measure(value, what):
    # NaN fails both comparisons, and an int too large for a float compares without an error.
    if isinstance(value, bool) or not isinstance(value, (int, float)) or not 0 <= value <= MAX_MEASURE:
        raise ProfileError(f'{what} is not a number from 0 to 2^53')
    return value


def _text(value, what):
    if not isinstance(value, str):
        raise ProfileError(f'{what} is not text')
    return value


def _whole(value, what):
    if isinstance(value, bool) or not isinstance(value, int):
        raise ProfileError(f'{what} is not a whole number')
    return value


def _bounded(items, what):
    if len(items) > MAX_ENTRIES:
        raise ProfileError(f'the profile has more than {MAX_ENTRIES} {what}')
    return items


def _read(file):
    """The bytes of a regular file within the size limit, and the UTC time it was last written."""
    try:
        if not stat.S_ISREG(os.stat(file).st_mode):  # before open(), which waits on a FIFO
            raise ProfileError('the profile is not a regular file')
        with open(file, 'rb') as f:
            written = os.fstat(f.fileno()).st_mtime
            raw = f.read(MAX_BYTES + 1)
    except OSError as exc:
        raise ProfileError(f'the profile cannot be read: {exc.strerror}') from None
    if len(raw) > MAX_BYTES:
        raise ProfileError(f'the profile is larger than {MAX_BYTES} bytes')
    return raw, datetime.fromtimestamp(written, timezone(timedelta(0))).strftime(TIME_FORMAT)


def _decode(raw):
    try:
        return raw.decode('utf-8')
    except UnicodeDecodeError:
        raise ProfileError('the profile is not UTF-8 text') from None


def _json_object(raw):
    text = _decode(raw)
    depth = 0
    for token in JSON_TOKEN_RE.finditer(text):
        depth += bool(token.group(1)) - bool(token.group(2))
        if depth > MAX_NESTING:
            raise ProfileError(f'the profile nests deeper than {MAX_NESTING} levels')
    try:
        doc = json.loads(text)
    except ValueError:
        raise ProfileError('the profile is not valid JSON') from None
    if not isinstance(doc, dict):
        raise ProfileError('the profile is not a JSON object')
    return doc


def _rows(doc, key):
    rows = doc.get(key)
    if not isinstance(rows, list):
        raise ProfileError(f'{key} is not a list')
    return rows


# Each reader returns the fields of the profile it knows, with `frames`: (raw path, symbol, line, self, calls) of each
# leaf, of any project. A symbol, line or calls that the format does not give is None.

def _read_json(raw):
    doc = _json_object(raw)
    if _whole(doc.get('version'), 'version') != 1:
        raise ProfileError('version is not 1')
    if not COMMIT_RE.fullmatch(_text(doc.get('commit'), 'commit')):
        raise ProfileError('commit is not a full commit hash')
    try:
        captured = datetime.strptime(_text(doc.get('capturedAt'), 'capturedAt'), TIME_FORMAT)
    except ValueError:
        raise ProfileError('capturedAt is not a UTC time such as 2026-01-31T09:30:00Z') from None
    for key, known in (('source', SOURCES), ('metric', METRICS)):
        if _text(doc.get(key), key) not in known:
            raise ProfileError(f'{key} is not one of {", ".join(sorted(known))}')
    frames = []
    for n, entry in enumerate(_bounded(_rows(doc, 'entries'), 'entries'), 1):
        if not isinstance(entry, dict):
            raise ProfileError(f'entry {n} is not an object')
        symbol, line, calls = (entry.get(key) for key in ('symbol', 'line', 'calls'))
        if symbol is not None:
            _text(symbol, f'symbol of entry {n}')
        if line is not None and _whole(line, f'line of entry {n}') < 1:
            raise ProfileError(f'line of entry {n} is less than 1')
        if calls is not None:
            _measure(_whole(calls, f'calls of entry {n}'), f'calls of entry {n}')
        frames.append((_text(entry.get('path'), f'path of entry {n}'), symbol, line,
                       _measure(entry.get('self'), f'self of entry {n}'), calls))
    total = _measure(doc.get('total'), 'total')
    # The margin is for producers that add floats in another order.
    if sum(frame[3] for frame in frames) > total * (1 + 1e-9):
        raise ProfileError('total is less than the sum of its entries')
    return {'commit': doc['commit'], 'capturedAt': captured.strftime(TIME_FORMAT), 'source': doc['source'],
            'metric': doc['metric'], 'total': total, 'frames': frames}


def _read_cpuprofile(raw):
    doc = _json_object(raw)
    leaves = {}
    for n, node in enumerate(_bounded(_rows(doc, 'nodes'), 'nodes'), 1):
        call = node.get('callFrame') if isinstance(node, dict) else None
        if not isinstance(call, dict):
            raise ProfileError(f'node {n} has no callFrame')
        key = _whole(node.get('id'), f'id of node {n}')
        if key in leaves:
            raise ProfileError(f'node {n} repeats an id')
        # V8 counts lines from 0, and gives -1 to code that has none.
        line = _whole(call.get('lineNumber'), f'lineNumber of node {n}') + 1
        leaves[key] = (_text(call.get('url'), f'url of node {n}'),
                       _text(call.get('functionName'), f'functionName of node {n}') or None, line if line > 0 else None)
    samples, deltas = _bounded(_rows(doc, 'samples'), 'samples'), _rows(doc, 'timeDeltas')
    if len(samples) != len(deltas):
        raise ProfileError('samples and timeDeltas differ in length')
    for n, delta in enumerate(deltas, 1):
        _measure(delta, f'time delta {n}')
    # A delta is the time before its sample, so a sample lasts for the next one's delta, and the last to the end.
    last = _measure(doc.get('endTime'), 'endTime') - _measure(doc.get('startTime'), 'startTime') - sum(deltas)
    costs = Counter()
    for n, (key, cost) in enumerate(zip(samples, [*deltas[1:], _measure(last, 'the time after the last sample')]), 1):
        if _whole(key, f'sample {n}') not in leaves:
            raise ProfileError(f'sample {n} names no node')
        costs[key] += cost
    # An idle process uses no CPU.
    frames = [(*leaves[key], cost, None) for key, cost in costs.items() if leaves[key][:2] != ('', '(idle)')]
    return {'source': 'cpuprofile', 'metric': 'cpu_us', 'frames': frames}


def _read_folded(raw):
    frames = []
    for n, row in enumerate(_bounded(_decode(raw).removesuffix('\n').split('\n'), 'lines'), 1):
        if not row.strip():
            continue
        stack, _, count = row.rstrip().rpartition(' ')
        if not COUNT_RE.fullmatch(count) or not stack:
            raise ProfileError(f'line {n} does not end with a sample count from 0')
        if stack.count(';') >= MAX_STACK:
            raise ProfileError(f'line {n} has more than {MAX_STACK} frames')
        leaf = stack.rpartition(';')[2].strip()
        found = next((m for m in (rx.fullmatch(leaf) for rx in FRAME_RES) if m), None)
        # A leaf with no path, such as native code, counts in the total alone.
        path, symbol, line = found.group('path', 'symbol', 'line') if found else ('', None, None)
        frames.append((path, symbol, int(line or 0) or None, _measure(int(count), f'the count of line {n}'), None))
    # A stack is free text: only a path and a symbol that both match prove that a frame is the project's.
    return {'source': 'folded', 'metric': 'samples', 'frames': frames, 'needsSymbol': True}


def _read_pstats(raw):
    try:
        stats = marshal.loads(raw)
    except (EOFError, ValueError, TypeError):
        stats = None
    if not isinstance(stats, dict):
        raise ProfileError('the profile is not a pstats file of this Python version')
    frames = []
    for n, (key, value) in enumerate(_bounded(stats, 'functions').items(), 1):
        if not (isinstance(key, tuple) and len(key) == 3 and isinstance(value, tuple) and len(value) == 5):
            raise ProfileError(f'function {n} is not a pstats record')
        path, line, symbol = key
        seconds = _measure(value[2], f'the own time of function {n}')
        line = _measure(_whole(line, f'the line of function {n}'), f'the line of function {n}')
        calls = _measure(_whole(value[1], f'the calls of function {n}'), f'the calls of function {n}')
        frames.append((_text(path, f'the file of function {n}'), _text(symbol, f'the name of function {n}'),
                       line or None, _measure(seconds * 1_000_000, f'the own time of function {n}'), calls))
    # cProfile's default timer is a wall clock. The file does not name its timer, so perf-export tells the user that.
    return {'source': 'pstats', 'metric': 'wall_us', 'frames': frames}


READERS = {'.json': _read_json, '.cpuprofile': _read_cpuprofile, '.folded': _read_folded}


def _tracked_path(raw, root, files):
    """The tracked path that a frame's path or file URL names, or None for code of anything else.

    `files` gives the tracked path of each absolute one."""
    if raw.startswith('file://'):
        raw = unquote(re.split('[?#]', raw[len('file://'):], maxsplit=1)[0])
        if not raw.startswith('/'):
            return None
    # Only the text counts: a link in the path can have changed since the capture, so nothing here follows one.
    # `link/../work.py` is a file beside the link's target. PurePosixPath keeps the `..`, so it matches no tracked path.
    return files.get(str(PurePosixPath(root, raw)))


def _file_scopes(root, oids):
    """{path: [(symbol, first line, last line)]} of the files at the commit, named as the performance audit names them."""
    blobs = auditcommon.batch_read_blobs(root, list(dict.fromkeys(oids.values())))
    scopes = {}
    for pf in prepare_files(auditcommon._decode_blobs(list(oids.items()), blobs, Counter()))[0]:
        if pf.py_tree is not None:
            # Python gives a decorated function the line of its first decorator.
            found = [(owner, min([first, *(d.lineno for d in node.decorator_list)]), last)
                     for owner, first, last, _, node in _py_scopes(pf.sf, pf.py_tree)]
        else:
            found = [scope[:3] for scope in
                     _nonpy_scopes(pf.sf, pf.cleaned_text.split('\n'), pf.masked_text.split('\n'))]
        scopes[pf.sf.path] = found
    return scopes


def _symbol(name, line, scopes):
    """The one symbol of the file that has this name (with or without its class) and holds the line, or None."""
    if name is None or name == '<module>':
        return name
    # With their lines, because two functions of a file can have the same name.
    found = {(owner, first, last) for owner, first, last in scopes
             if (owner == name or owner.endswith('.' + name)) and (line is None or first <= line <= last)}
    return found.pop()[0] if len(found) == 1 else None


def _check_private(entries):
    """Refuse a path or symbol that the project's privacy check refuses: Git can track a file with a private name."""
    texts = sorted({entry[key] for entry in entries for key in ('path', 'symbol') if key in entry})
    try:
        with tempfile.NamedTemporaryFile() as f:
            f.write('\n'.join([*texts, '']).encode('utf-8', 'surrogateescape'))
            f.flush()
            hits = scan_file(f.name, 'profile', [])
    except (OSError, PrivacyError):
        raise ProfileError('the privacy check of the profile could not be made') from None
    if hits:
        raise ProfileError(f'a path or symbol of the profile fails the privacy check: {hits[0].rpartition(": ")[2]}')


def _build(found, root, commit, written):
    """Schema v1 of what a reader found, with only the code that is tracked at the commit."""
    if not COMMIT_RE.fullmatch(commit):
        raise ProfileError('the commit to match is not a full commit hash')
    root = os.path.realpath(root)
    tracked = {path: (oid, size) for mode, _, oid, size, path in auditcommon.list_tree(root, commit, '')
               if mode in ('100644', '100755')}
    total = _measure(found['total'] if 'total' in found else sum(frame[3] for frame in found['frames']), 'total')
    if not total:
        raise ProfileError('the profile has no measured cost')
    files = {os.path.join(root, path): path for path in tracked}
    paths = {raw: _tracked_path(raw, root, files) for raw in {frame[0] for frame in found['frames']}}
    frames = [(path, *frame[1:]) for frame in found['frames'] if (path := paths[frame[0]])]
    # As in the audits, a file over the size limit is not read, so no symbol but `<module>` is known.
    blobs = {path: tracked[path] for path in dict.fromkeys(frame[0] for frame in frames)}
    scopes = _file_scopes(root, {path: oid for path, (oid, size) in blobs.items() if size <= auditcommon.MAX_BLOB_BYTES})
    merged = {}
    for path, name, line, cost, calls in frames:
        symbol = _symbol(name, line, scopes.get(path, ()))
        if symbol is None and found.get('needsSymbol'):
            continue
        entry = merged.setdefault((path, symbol or '', line or 0), {
            'path': path, **({'symbol': symbol} if symbol else {}), **({'line': line} if line else {}), 'self': 0})
        entry['self'] += cost
        if calls is not None:
            entry['calls'] = entry.get('calls', 0) + calls
    entries = [entry for _, entry in sorted(merged.items(), key=lambda item: (-item[1]['self'], item[0]))]
    _check_private(entries)
    return {'version': 1, 'commit': found.get('commit', commit), 'capturedAt': found.get('capturedAt', written),
            'source': found['source'], 'metric': found['metric'], 'total': total, 'entries': entries}


def normalize(file, root, commit):
    """Schema v1 of a .json, .cpuprofile or .folded file, matched with the files that `commit` tracks in `root`."""
    reader = READERS.get(os.path.splitext(file)[1])
    if reader is None:
        raise ProfileError(f'the profile is not a {", ".join(READERS)} file')
    raw, written = _read(file)
    return _build(reader(raw), root, commit, written)


def export(file, root, commit):
    """Schema v1 of a trusted pstats file, measured in the checkout `root` at `commit`."""
    raw, written = _read(file)
    profile = _build(_read_pstats(raw), root, commit, written)
    r = subprocess.run(['git', '-C', root, 'diff', '--name-only', '--no-renames', '-z', commit, '--'],
                       capture_output=True, env=ca.ENV, check=False)
    if r.returncode:
        raise ProfileError('git cannot compare the checkout with its commit')
    changed = set(r.stdout.decode('utf-8', 'surrogateescape').split('\0'))
    if edited := {entry['path'] for entry in profile['entries']} & changed:
        raise ProfileError(f'{len(edited)} profiled file(s) differ from commit {commit[:9]} (see `git diff --name-only '
                           'HEAD`); commit the change and profile again')
    return profile


def main(argv):
    if len(argv) != 5 or argv[1] != 'export':
        print('usage: perfprofile.py export <pstats file> <checkout> <commit>', file=sys.stderr)
        return 2
    try:
        profile = export(*argv[2:])
    except ValueError as exc:
        print(f'conveyor: perf-export: {exc}', file=sys.stderr)
        return 1
    print(json.dumps(profile, indent=2))
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))

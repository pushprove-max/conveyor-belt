# SPDX-License-Identifier: Apache-2.0
"""Turn a local performance profile into schema v1: leaf cost by code of one Git commit, with no private data.

{version: 1, commit, capturedAt, source, metric, total, entries: [{path, symbol?, line?, self, calls?}]}

normalize() reads schema v1 JSON (.json), a V8 CPU profile (.cpuprofile) or collapsed stacks (.folded). export() reads
a Python pstats file, which is marshal data: only `conveyor.sh perf-export` calls it, on a file the user trusts.
Only a schema v1 file names its own commit. For the other formats the caller gives the commit to match the paths with.
prepare() and measure() rank the candidates of `perf-audit --profile <name>`: the first runs once when the audit is
queued, the second when the scan of the code has ended. `total` is the whole measured cost, that of dropped frames included, so an entry's share of it is honest.
An error never quotes the profile, because its text can be private.
"""
import ast
import json
import marshal
import os
import re
import stat
import subprocess
import sys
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
from perfaudit_rules import PY_FUNCS
from pylib.privacy import PrivacyError, scan_file
from ssotaudit_scan import prepare_files

OUTSIDE_RX = os.path.join(os.path.dirname(HERE), 'lib', 'outside-source.rx')
MAX_BYTES = 64 * 1024 * 1024
MAX_ENTRIES = 200_000  # entries, V8 nodes, V8 samples, stack lines or pstats functions of one file
MAX_NESTING = 32  # brackets of a JSON file
MAX_STACK = 4096  # frames of one collapsed stack
MAX_MEASURE = 2 ** 53  # the largest whole number that every JSON reader keeps exact
MIB = 1024 * 1024
NO_SCOPES = (), ()  # of a file that _file_scopes() did not read
# Of each metric: the least cost that can make a finding `Measured hot` (None: no cost can), the size of the unit it is
# shown in, its name.
COSTS = {
    'cpu_us': (100_000, 1000, 'ms CPU'), 'wall_us': (100_000, 1000, 'ms wall time'),
    'time_us': (100_000, 1000, 'ms wall or CPU time'),  # of a timer that the profile does not name
    'allocated_bytes': (16 * MIB, MIB, 'MiB allocated'), 'read_bytes': (16 * MIB, MIB, 'MiB read'),
    'written_bytes': (None, MIB, 'MiB written'), 'queries': (100, 1, 'queries'), 'samples': (100, 1, 'samples'),
}
METRICS = frozenset(COSTS)
HOT_PERCENT = 5  # of the total, at least
FRESH = timedelta(days=7)
OUT_OF_DATE = 'Profile is out of date'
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
        # The line is where the function starts, not where its cost is. Of a module it is always line 1, which can hold a
        # function: as a line of cost, it would give the module's cost to that function.
        if symbol == '<module>':
            line = None
        calls = _measure(_whole(value[1], f'the calls of function {n}'), f'the calls of function {n}')
        frames.append((_text(path, f'the file of function {n}'), _text(symbol, f'the name of function {n}'),
                       line or None, _measure(seconds * 1_000_000, f'the own time of function {n}'), calls))
    # The file does not name its timer, which can be a wall clock (cProfile's default) or a CPU clock.
    return {'source': 'pstats', 'metric': 'time_us', 'frames': frames}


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


def _own_start(node):
    """The first line of a Python function's own cost. The code around the function runs the lines before it: the
    decorators, the arguments and the `def`. A line that also holds the start of the body is the function's own, because
    nothing tells which of the two a cost there is of."""
    header_end = max(node.lineno, *(getattr(sub, 'end_lineno', 0) for part in ast.iter_child_nodes(node)
                                    if not isinstance(part, ast.stmt) for sub in ast.walk(part)))
    return min(header_end + 1, node.body[0].lineno)


def _file_scopes(root, oids):
    """{path: ([(symbol, first line, last line)], [(first line, first line of its own cost, last line)])} of the files at
    the commit: the functions that the performance audit names, by its names, and every function, also one under an `if`
    or a `try`."""
    blobs = auditcommon.batch_read_blobs(root, list(dict.fromkeys(oids.values())))
    scopes = {}
    for pf in prepare_files(auditcommon._decode_blobs(list(oids.items()), blobs, Counter()))[0]:
        if pf.py_tree is not None:
            # Python gives a decorated function the line of its first decorator.
            spans = {node: (min([node.lineno, *(d.lineno for d in node.decorator_list)]), node.end_lineno)
                     for node in ast.walk(pf.py_tree) if isinstance(node, PY_FUNCS)}
            named = [(owner, *spans[node]) for owner, _, _, _, node in _py_scopes(pf.sf, pf.py_tree)]
            every = [(first, _own_start(node), last) for node, (first, last) in spans.items()]
        else:
            named = [scope[:3] for scope in
                     _nonpy_scopes(pf.sf, pf.cleaned_text.split('\n'), pf.masked_text.split('\n'))]
            every = [(first, first, last) for _, first, last in named]
        scopes[pf.sf.path] = named, every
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
    """Refuse a path or symbol that the project's privacy check refuses, or that holds a link or a person's handle.

    Git can track a file with a private name. Only perfprivate() (lib/codeaudit-profile.sh) also knows people's names."""
    texts = sorted({entry[key] for entry in entries for key in ('path', 'symbol') if key in entry})
    try:
        with open(OUTSIDE_RX, encoding='utf-8') as f:  # pitfallnamed() (lib/pitfalls.sh) reads it too
            outside = re.compile(f.read().rstrip('\n'))
        hits = scan_file('\n'.join([*texts, '']).encode('utf-8', 'surrogateescape'), 'profile', [])
    except (OSError, PrivacyError):
        raise ProfileError('the privacy check of the profile could not be made') from None
    if hits:
        raise ProfileError(f'a path or symbol of the profile fails the privacy check: {hits[0].rpartition(": ")[2]}')
    if any(map(outside.search, texts)):
        raise ProfileError('a path or symbol of the profile fails the privacy check: it holds an email, a link or a handle')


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
        symbol = _symbol(name, line, scopes.get(path, NO_SCOPES)[0])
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


def normalize(file, root, commit, fd=None):
    """Schema v1 of a .json, .cpuprofile or .folded file, matched with the files that `commit` tracks in `root`.

    With `fd`, an open descriptor of the file, the path gives only the format."""
    reader = READERS.get(os.path.splitext(file)[1])
    if reader is None:
        raise ProfileError(f'the profile is not a {", ".join(READERS)} file')
    raw, written = _read(file if fd is None else fd)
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


def _open_inside(name, folder):
    """(path, open descriptor) of the file that a name gives in the profiles folder. A link can lead to another file of
    the folder, not out of it."""
    if not name or '\0' in name or name.startswith('/') or '..' in name.split('/'):
        raise ProfileError('its name is not a path inside the profiles folder')
    folder = os.path.realpath(folder)
    file = os.path.realpath(os.path.join(folder, name))
    # lint-traps: the loop below opens each part under its folder with O_NOFOLLOW, so a link made after this check fails.
    if not file.startswith(os.path.join(folder, '')):
        raise ProfileError('it is a link to a file outside the profiles folder')
    fd = None
    try:
        fd = os.open(folder, os.O_RDONLY | os.O_DIRECTORY)
        for part in file[len(folder):].strip('/').split('/'):
            parent = fd
            try:
                # O_NONBLOCK: the open of a FIFO does not wait. _read() refuses it.
                fd = os.open(part, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=parent)
            finally:
                os.close(parent)
    except OSError as exc:
        raise ProfileError(f'the profile cannot be read: {exc.strerror}') from None
    return file, fd


def prepare(name, folder, root, sha, now):
    """The profile that the audit of commit `sha` ranks with, and why it can rank nothing first, or ''.

    The commit is None when the file's format names none: nothing proves then which code was measured."""
    file, fd = _open_inside(name, folder)
    profile = normalize(file, root, sha, fd)
    captured, now = (datetime.strptime(text, TIME_FORMAT) for text in (profile['capturedAt'], now))
    if captured > now:
        raise ProfileError('its capture time is in the future')
    fresh_until = captured + FRESH
    profile['freshUntil'] = fresh_until.strftime(TIME_FORMAT)
    if not file.endswith('.json'):
        profile['commit'] = None
    why = ('it is more than 7 days old' if now > fresh_until else
           'its format names no commit' if profile['commit'] is None else
           'it is from another commit' if profile['commit'] != sha else
           'no limit is set for its metric' if COSTS[profile['metric']][0] is None else '')
    return profile, why


def _shown(value):
    """A cost or a percentage with one decimal, cut and not rounded, so that 4.96% does not read as 5%."""
    cut = int(value * 10) / 10
    return f'{cut:.1f}'.removesuffix('.0') if cut else 'under 0.1'


def _cost(cand, entries, named_scopes, every):
    """(own cost, where) of the function of a candidate, or of its lines alone when no entry names the function.

    `named_scopes` and `every` are the two lists of the file in _file_scopes()."""
    symbol, line = cand['symbol'], cand['line']
    spans = {(first, last) for owner, first, last in named_scopes if owner == symbol}
    around = [(0, float('inf'))] if symbol == '<module>' else [span for span in spans if span[0] <= line <= span[1]]

    def in_function(entry):
        if len(around) != 1:
            return False
        at, (first, last) = entry.get('line'), around[0]
        if at is None:  # Two functions of a file can have one name: then only a line says which one it is.
            return len(spans) <= 1
        # A line in a function that starts further inside is the cost of that one, whatever name the entry gives.
        return first <= at <= last and not any(first < start and own <= at <= end for start, own, end in every)

    named = sum(e['self'] for e in entries if e.get('symbol') == symbol and in_function(e))
    # A frame with no known function, such as a comprehension, counts when it is on the lines of the site.
    at_site = sum(e['self'] for e in entries if 'symbol' not in e and line <= e.get('line', 0) <= cand['endLine'])
    return named + at_site, 'in this function' if named else 'on these lines'


def measure(candidates, profile, root, sha, now):
    """Set `measured` {state, text, freshUntil} on each candidate that the profile says something about.

    `now` is the time of the ranking: a profile can expire while its audit waits in the queue. Only the state `hot` can
    rank a finding first. `measured` is below a limit of it, `context` is of another commit with the same file or of a
    format that names no commit, and `stale` is of an old profile or a file that changed since."""
    entries = {}
    for entry in profile['entries']:
        entries.setdefault(entry['path'], []).append(entry)
    found = [cand for cand in candidates if cand['path'] in entries]

    def oids(commit):
        paths = {cand['path'] for cand in found}
        return {path: oid for _, _, oid, _, path in auditcommon.list_tree(root, commit, '') if path in paths}

    pinned = oids(sha)
    expired = datetime.strptime(now, TIME_FORMAT) > datetime.strptime(profile['freshUntil'], TIME_FORMAT)
    exact = profile['commit'] == sha
    then = pinned
    if not exact and profile['commit'] is not None:
        try:
            then = oids(profile['commit'])
        except ValueError:  # Git does not have the commit, so nothing proves that a file is the same.
            then = {}
    scopes = _file_scopes(root, pinned)
    floor, unit, label = COSTS[profile['metric']]
    for cand in found:
        path = cand['path']
        if expired or then.get(path) != pinned[path]:
            cand['measured'] = {'state': 'stale', 'text': OUT_OF_DATE, 'freshUntil': profile['freshUntil']}
            continue
        cost, where = _cost(cand, entries[path], *scopes.get(path, NO_SCOPES))
        if not cost:
            continue
        percent = cost * 100 / profile['total']
        text = f'{_shown(cost / unit)} {label} {where} · {_shown(percent)}% of profile'
        state = 'hot' if floor is not None and cost >= floor and percent >= HOT_PERCENT else 'measured'
        if not exact:
            state = 'context'
            text += (' · context only: the profile names no commit' if profile['commit'] is None else
                     ' · context only: from another commit with the same file')
        cand['measured'] = {'state': state, 'text': text, 'freshUntil': profile['freshUntil']}


def _prepare_main(name, folder, root, sha, now):
    """Print why the profile is not used (exit 1), or two lines: why it can rank nothing first, or '', and its JSON.

    It writes no file: psprivate(), which the caller runs, has not approved the paths and names yet."""
    try:
        profile, why = prepare(name, folder, root, sha, now)
    except ProfileError as exc:
        print(exc)
        return 1
    except ValueError:  # Its text can hold a private path of the host.
        print('it could not be matched with the code of the project')
        return 1
    print(why)
    print(json.dumps(profile))
    return 0


def main(argv):
    if len(argv) == 7 and argv[1] == 'prepare':
        return _prepare_main(*argv[2:])
    if len(argv) != 5 or argv[1] != 'export':
        print('usage: perfprofile.py export <pstats file> <checkout> <commit>\n'
              '       perfprofile.py prepare <name> <profiles folder> <checkout> <commit> <time>', file=sys.stderr)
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

# SPDX-License-Identifier: Apache-2.0
"""The words of a landed pattern's count (tools/commitaudit.py landed()), and the child process each count runs in.
outcome() gives the one state of a count {before: {hits, exposed}, after: {hits, exposed}}: NOTENOUGH when a side has
under MINEXPOSED exposed commits, NOHITS when both sides have 0 hits, LOWER when the after share of hits is lower than
the before share, else NOTLOWER. The words say what was counted, not what caused it. limited() runs a command in a
process group of its own and ends the group after <sec> seconds: a count that is ended gives TIMELIMIT and no numbers.
landedlist() reads the landed patterns commitaudit.py --landed is given."""
import json
import os
import re
import signal
import subprocess

from pylib.detector import limits

LANDEDKEYS = ('id', 'landedSha', 'signature', 'area')
HEALID = re.compile(r'[hd][0-9a-f]{12}')
MINEXPOSED = 30
COUNTSEC = 10
NOTENOUGH, NOHITS, LOWER, NOTLOWER = 'Not enough commits', 'No hits before or after', 'Lower after', 'Not lower after'
TIMELIMIT = 'Rate not available: time limit'


def landedlist(path):
    """The entries of --landed <file>: a JSON list of {id, landedSha, signature, area} (LANDEDKEYS, each given), an id
    and a full SHA, a signature and an area each a string or null, and healIds, a list of self-heal ids (HEALID), if
    given, and match and matchGlob, both null or both within the limits of a match (pylib/detector.py limits()), if
    given; a ValueError that names the first entry of another shape."""
    try:
        with open(path, encoding='utf-8') as fh:
            data = json.load(fh)
    except OSError as e:
        raise ValueError(f'the landed file {path} cannot be read: {e.strerror}') from None
    except json.JSONDecodeError as e:
        raise ValueError(f'the landed file {path} is not JSON at line {e.lineno}: {e.msg}') from None
    if not isinstance(data, list):
        raise TypeError(f'the landed file {path} is not a JSON list')
    for i, e in enumerate(data, 1):
        landedentry(f'the landed file {path} entry {i}', e)
    return data


def landedentry(where, e):
    """None when e is one entry of the shape landedlist() takes; a ValueError that starts with where otherwise."""
    if not isinstance(e, dict) or set(e) - {'healIds', 'match', 'matchGlob'} != set(LANDEDKEYS):
        raise ValueError(f'{where}: not an object of the keys {", ".join(LANDEDKEYS)} (and healIds, match, matchGlob)')
    if e.get('match') is not None or e.get('matchGlob') is not None:
        why = limits(e.get('match'), e.get('matchGlob'))
        if why:
            raise ValueError(f'{where}: match {e.get("match")!r} of the glob {e.get("matchGlob")!r}: {why}')
    if not isinstance(e.get('healIds', []), list) or not all(isinstance(x, str) and HEALID.fullmatch(x) for x in e.get('healIds', [])):
        raise ValueError(f'{where}: healIds {e["healIds"]!r} is not a list of self-heal ids')
    if not isinstance(e['id'], str) or not re.fullmatch(r'[a-z0-9][a-z0-9-]{0,63}', e['id']):
        raise ValueError(f'{where}: id {e["id"]!r} is not a pattern id')
    if not isinstance(e['landedSha'], str) or not re.fullmatch(r'[0-9a-f]{40,64}', e['landedSha']):
        raise ValueError(f'{where}: landedSha {e["landedSha"]!r} is not a full SHA')
    for k in ('signature', 'area'):
        if e[k] is not None and (not isinstance(e[k], str) or not e[k] or e[k].startswith(('-', '/'))
                                 or '..' in e[k].split('/')):
            raise ValueError(f'{where}: {k} {e[k]!r} is not a string of a name or path, or null')


def outcome(s):
    """The state of the count s (see the module's text)."""
    b, a = s['before'], s['after']
    if min(b['exposed'], a['exposed']) < MINEXPOSED:
        return NOTENOUGH
    if not b['hits'] and not a['hits']:
        return NOHITS
    return LOWER if a['hits'] * b['exposed'] < b['hits'] * a['exposed'] else NOTLOWER


def limited(argv, sec):
    """(returncode, stdout, stderr) of argv, or None when it ran over sec seconds: then it and each process it started
    (its own process group) are killed."""
    p = subprocess.Popen(argv, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                         start_new_session=True)
    try:
        out, err = p.communicate(timeout=sec)
    except subprocess.TimeoutExpired:
        try:
            os.killpg(p.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        p.communicate()
        return None
    return p.returncode, out.decode('utf-8', 'replace'), err.decode('utf-8', 'replace')

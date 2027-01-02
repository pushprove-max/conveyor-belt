# SPDX-License-Identifier: Apache-2.0
"""Read/write event matching and candidate resolution for Concurrency unsafe-write detection."""
import os
import re
from collections import defaultdict

from leakaudit_scan import _line_of, _site


def dedup_events(events):
    seen = set()
    out = []
    for ev in events:
        k = (ev['path'], ev['owner'], ev['line'])
        if k not in seen:
            seen.add(k)
            out.append(ev)
    return out


def rw_match_key(raw):
    # Preserve '/' and '.' so path-separated targets (d/raw) never collide with dotted names (d.raw),
    # and keep a trailing '/' so a directory/glob (k/, l/*) never collides with a plain file (k, l).
    if raw.startswith('/'):
        return os.path.normpath(raw) + ('/' if raw.endswith('/') and raw != '/' else '')
    trailing = '/' if raw.endswith('/') else ''
    norm = os.path.normpath(raw).lower()
    if norm == '.':
        return ''
    return re.sub(r'[^a-z0-9_/.]', '_', norm).strip('_') + trailing


def resolve_rw_candidates(rw_events, scope_meta, long_lived, lines_by_path, emit):
    by_key = defaultdict(list)
    for ev in rw_events:
        mk = rw_match_key(ev['raw'])
        if mk:
            by_key[mk].append(ev)
    for _, events in sorted(by_key.items()):
        writers = [ev for ev in events if ev['op'] == 'write']
        for w in writers:
            key = w['key']
            others = [ev for ev in events if (ev['path'], ev['owner']) != (w['path'], w['owner'])]
            same_reads = [ev for ev in events if ev['op'] == 'read'
                          and (ev['path'], ev['owner']) == (w['path'], w['owner'])
                          and ev['line'] != w['line']]
            if not w['atomic'] and others:
                uniq_others = dedup_events(others)
                other_sites = [_site(ev['path'], ev['owner'], ev['line'], ev['line']) for ev in uniq_others]
                other_refs = [f'{ev["path"]}:{ev["owner"]}:{ev["line"]}' for ev in uniq_others]
                emit('unsafe-write', 'File state', 'Corrupts state', 1,
                     w['path'], w['owner'], key,
                     _site(w['path'], w['owner'], w['line'], w['line']),
                     other_sites[0],
                     _line_of(lines_by_path[w['path']], w['line']), 'torn-write',
                     other_refs, extra_locations=other_sites[1:])
            # Unlocked same-function RMW is a lost-update bug even when write uses atomic replace.
            if not w['locked'] and same_reads:
                has_ctx = bool(others or w['path'] in long_lived
                               or scope_meta.get((w['path'], w['owner']), (0, 0, False, False, False))[3])
                if has_ctx:
                    conts = dedup_events(others if others else same_reads)
                    cont_sites = [_site(ev['path'], ev['owner'], ev['line'], ev['line']) for ev in conts]
                    cont_refs = [f'{ev["path"]}:{ev["owner"]}:{ev["line"]}' for ev in conts]
                    emit('unsafe-write', 'File state', 'Corrupts state', 1,
                         w['path'], w['owner'], f'{key}:rmw',
                         _site(w['path'], w['owner'], w['line'], w['line']),
                         cont_sites[0],
                         _line_of(lines_by_path[w['path']], w['line']), 'lost-update',
                         cont_refs, extra_locations=cont_sites[1:])

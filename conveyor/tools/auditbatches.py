# SPDX-License-Identifier: Apache-2.0
"""Pack complete evidence in ordered, byte-bounded requests."""
import hashlib
import json
import os

from pylib.snapshot.facts import writeatomic


def _serialize(doc):
    return json.dumps(doc, separators=(',', ':'), sort_keys=True) + '\n'


def _distinct_pair_ids(candidates):
    return sorted({
        pid for c in candidates if isinstance(c, dict)
        for pid in (c.get('pairIds') or ()) if isinstance(pid, str)
    })


def _slice_candidate(item, sub):
    part = dict(item, pairIds=sub)
    if isinstance(item.get('pairs'), dict):
        part['pairs'] = {pid: item['pairs'][pid] for pid in sub if pid in item['pairs']}
    return part


def partition_batches(doc, actionable, total, handled_groups, max_groups, max_bytes, max_batches, batches_dir):
    """Cover every actionable group, flushing a window of max_batches files at a time."""
    base = {**doc, 'candidateGroupsTotal': total, 'handledGroups': handled_groups,
            'truncated': False, 'truncationReason': None,
            'limits': {'maxGroups': max_groups, 'maxBytes': max_bytes}}
    os.makedirs(batches_dir, exist_ok=True)
    files, window, groups, unresolved = [], [], [], []
    digest = hashlib.sha256()
    included = set()
    batch = []

    def render(items):
        return _serialize({**base, 'batch': len(files) + len(window) + 1,
                           'includedGroups': len(items), 'expectedPairs': len(_distinct_pair_ids(items)),
                           'candidates': items})

    def flush():
        for text in window:
            name = f'batch-{len(files) + 1:02d}.json'
            path = os.path.join(batches_dir, name)
            if not writeatomic(path, text):
                raise ValueError(f'{path} could not be written')
            files.append(name)
        window.clear()

    def emit():
        window.append(render(batch))
        batch.clear()
        if len(window) == max_batches:
            flush()

    if len(render([]).encode()) > max_bytes:
        raise ValueError(f'dossier header exceeds --max-bytes ({max_bytes}) with 0 candidates')
    for index, candidate in enumerate(actionable):
        ids = candidate['pairIds']
        if not ids:
            raise ValueError(f'group {index + 1} has no pairIds')
        digest.update(_serialize(candidate).encode())
        parts = [candidate]
        while parts:
            item = parts.pop()
            if batch and (len(batch) == max_groups or len(render(batch + [item]).encode()) > max_bytes):
                emit()
            if not batch and len(render([item]).encode()) > max_bytes:
                # Only split the requested IDs. Every part keeps all the original proof locations.
                pairs = item['pairIds']
                mid = len(pairs) // 2
                if mid:
                    parts.extend([_slice_candidate(item, pairs[mid:]), _slice_candidate(item, pairs[:mid])])
                else:
                    unresolved.extend(pairs)
                continue
            batch.append(item)
            included.add(index)
        groups.append(ids)
    if batch:
        emit()
    flush()
    reason = 'max_bytes' if unresolved else 'quota' if len(included) < total - handled_groups else None
    manifest = {**base, 'includedGroups': len(included), 'batchFiles': files, 'batchCount': len(files),
                'expectedPairs': len({pid for group in groups for pid in group} - set(unresolved)),
                'truncated': bool(reason), 'truncationReason': reason,
                'limits': {**base['limits'], 'maxBatches': max_batches},
                'requiredGroups': groups, 'evidenceDigest': digest.hexdigest(), 'oversizedPairs': unresolved}
    manifest.pop('candidates', None)
    return _serialize(manifest)

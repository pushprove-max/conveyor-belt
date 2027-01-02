# SPDX-License-Identifier: Apache-2.0
"""Apply watch's running cards to the snapshot shared by the Board and Pulse."""


def without_picks(queue, running):
    # snapshot.sh's recordsNow matches issues by number, local cards by pin and main fixes by commit.
    issues = {c['issue'] for c in running if c.get('issue')}
    local = [c for c in running if not c.get('issue')]
    pins = {c[k] for c in local for k in ('card', 'entry') if c.get(k)}
    red = {c['mainRed'] for c in local if c.get('mainRed')}
    out = dict(queue)
    for key in ('next', 'order', 'holding', 'waiting', 'skipped'):
        if isinstance(queue.get(key), list):
            out[key] = [c for c in queue[key] if c.get('issue') not in issues]
    if isinstance(queue.get('cards'), list):
        out['cards'] = [c for c in queue['cards'] if pins.isdisjoint(c.get('pins') or [c.get('card')])]
    if isinstance(queue.get('red'), list):
        out['red'] = [c for c in queue['red'] if c.get('sha') not in red]
    if isinstance(queue.get('unserved'), list):
        left = {c[field] for key, field in (('order', 'issue'), ('cards', 'card'), ('red', 'sha'))
                for c in out.get(key) or [] if field in c}
        out['unserved'] = []
        for group in queue['unserved']:
            cards = [k for k in group['cards'] if k in left]
            if cards:
                out['unserved'].append(dict(group, cards=cards, count=len(cards)))
    return out


def merge(snap, running):
    old = {b['card']: b for b in snap.get('belt') or [] if isinstance(b, dict) and 'card' in b}
    rows = []
    moved = set()
    for card in running:
        prev = old.pop(card['card'], None)
        if prev is None:
            rows.append(dict(card, landed=False, fromRecords=True))
        elif (prev.get('step'), prev.get('stepAt')) != (card['step'], card.get('stepAt')):
            # Pulse reads the track label before step. It, the last action, review, and githubFix belong to the old step or attempt.
            moved.add(card['card'])
            rows.append({**prev, **card, 'track': None, 'live': None, 'review': None, 'githubFix': None, 'landed': False})
        else:
            rows.append(prev)
    rows.extend(b for b in old.values() if b.get('landed'))
    result = dict(snap, belt=rows)
    if isinstance(snap.get('queue'), dict):
        result['queue'] = without_picks(snap['queue'], running)
    return result, moved

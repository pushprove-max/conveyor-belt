# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server_webpush.py: pure notification rules with parity to .claude/dashboard/parts/ct-notify-rules.js.
import math
import re
from datetime import UTC, datetime

PARTS = ('needs', 'belt', 'release', 'landed', 'board', 'belt3d')
MAX_BATCH = 5
TERMINAL_SUITES = frozenset({'passed', 'failed', 'flaky'})
DEFAULTS = {
    'enabled': False,
    'events': {'needs': True, 'suite': True, 'idle': False, 'terminal': False},
    'sound': False,
}
TERMINAL_PREFIX = 'conveyor-term-waiting:'


def _is_obj(v):
    return isinstance(v, dict)


def _pos_int(v):
    return isinstance(v, int) and not isinstance(v, bool) and v > 0


def _short_sha(sha):
    return sha.strip()[:7] if isinstance(sha, str) and sha.strip() else ''


def _list_of(v):
    return v if isinstance(v, list) else []


def _str_or(v, fallback):
    return v.strip() if isinstance(v, str) and v.strip() else fallback


def _strip_control(value):
    return ''.join(' ' if (ord(ch) < 32 or ord(ch) == 127 or ch == '`') else ch for ch in value)


def clean_text(value, max_len=140):
    if not isinstance(value, str):
        return ''
    text = re.sub(r'\s+', ' ', _strip_control(value)).strip()
    if not text:
        return ''
    if len(text) > max_len:
        return text[:max(0, max_len - 1)].rstrip() + '…'
    return text


def _key_part(value, fallback='item'):
    raw = _strip_control('' if value is None else str(value))
    s = re.sub(r'[:\s]+', '-', raw).strip('-')
    return s or fallback


def normalize_prefs(raw):
    src = raw if _is_obj(raw) else {}
    ev = src.get('events') if _is_obj(src.get('events')) else {}
    return {
        'enabled': src['enabled'] if isinstance(src.get('enabled'), bool) else DEFAULTS['enabled'],
        'events': {
            'needs': ev['needs'] if isinstance(ev.get('needs'), bool) else DEFAULTS['events']['needs'],
            'suite': ev['suite'] if isinstance(ev.get('suite'), bool) else DEFAULTS['events']['suite'],
            'idle': ev['idle'] if isinstance(ev.get('idle'), bool) else DEFAULTS['events']['idle'],
            'terminal': ev['terminal'] if isinstance(ev.get('terminal'), bool) else DEFAULTS['events']['terminal'],
        },
        'sound': src['sound'] if isinstance(src.get('sound'), bool) else DEFAULTS['sound'],
    }


def keep_remote_sessions(rows, previous):
    for session in _list_of(previous):
        if not _is_obj(session):
            continue
        sid = session.get('id')
        if isinstance(sid, str) and sid.startswith('host-') and sid not in rows:
            rows[sid] = session


def _waiting(s):
    return _is_obj(s) and not s.get('dead') and s.get('agentState') == 'waiting' and isinstance(s.get('id'), str)


def _terminal_key(s):
    updated = s.get('agentUpdatedAt')
    return TERMINAL_PREFIX + s['id'] + (':' + updated if updated else '')


def _done_turns(s):
    """(key, turn) for each finished turn of a session: a split session can have one in each pane. The key is the same
    when the session becomes idle, so that change gives no alert. It has the pane's id, as two panes can finish in the same
    second, also when one of them closes between two reads."""
    if not _is_obj(s) or s.get('dead') or not isinstance(s.get('id'), str):
        return []
    return [(f'conveyor-term-done:{s["id"]}:{turn["agentDoneAt"]}{turn.get("agentDonePane", "")}', turn)
            for turn in (s, *_list_of(s.get('agentMoreDone'))) if turn.get('agentDoneAt')]


def terminal_diff(prev_sessions, next_sessions, prefs, seen, active_session_id=None):
    p = normalize_prefs(prefs)
    if prev_sessions is None or not p['enabled'] or not p['events']['terminal']:
        return []
    prior = {s['id'] for s in _list_of(prev_sessions) if _waiting(s)}
    events = []
    for s in _list_of(next_sessions):
        for done, turn in _done_turns(s):
            # Only in the minute after the end: after a host outage, the first read of the turn can be of an idle session.
            if not turn.get('agentJustDone') or s['id'] == active_session_id or done in seen:
                continue
            events.append({
                'key': done,
                'title': 'Finished turn',
                'body': clean_text(s.get('label') or s['id']),
                'sessionId': s['id'],
                'done': True,
            })
        if not _waiting(s) or s['id'] == active_session_id or s['id'] in prior:
            continue
        prior.add(s['id'])
        key = _terminal_key(s)
        if key not in seen:
            events.append({
                'key': key,
                'title': 'Waiting for input',
                'body': clean_text(s.get('label') or s['id']),
                'sessionId': s['id'],
            })
    return events


def rearm_terminal_seen(next_sessions, seen, prev_sessions=None):
    """Call it before terminal_diff(). A wait that ended can alert again. A finished turn that an earlier read had
    never does, also if another pane hides it for a time."""
    seen.update(key for s in _list_of(prev_sessions) for key, _ in _done_turns(s))
    current = {_terminal_key(s) for s in _list_of(next_sessions) if _waiting(s)}
    for key in list(seen):
        if isinstance(key, str) and key.startswith(TERMINAL_PREFIX) and key not in current:
            seen.discard(key)


def part_data(part):
    if not _is_obj(part):
        return None
    err = part.get('error')
    if isinstance(err, str) and err:
        return None
    if 'data' in part:
        return part['data'] if _is_obj(part['data']) else None
    return part


def _safe_repo(item):
    return _str_or(item.get('repo') if _is_obj(item) else None, 'default')


def _item_label(item):
    if _str_or(item.get('name'), '') != '':
        return clean_text(item['name'], 48)
    if _pos_int(item.get('issue')):
        return f'#{item["issue"]}'
    if _str_or(item.get('card'), '') != '':
        return clean_text(item['card'], 48)
    return 'item'


def _item_id(item):
    if _str_or(item.get('card'), '') != '':
        return _key_part(item['card'])
    if _pos_int(item.get('issue')):
        return str(item['issue'])
    if _str_or(item.get('name'), '') != '':
        return _key_part(item['name'])
    return 'item'


def _make_event(category, repo, kind, ident, state, title, body, tone, target):
    r = _key_part(repo, 'default')
    k = _key_part(kind, 'event')
    i = _key_part(ident, 'item')
    st = _key_part(state, 'open')
    return {
        'key': f'{r}:{k}:{i}:{st}',
        'category': category,
        'repo': r,
        'kind': k,
        'id': i,
        'state': st,
        'title': clean_text(title, 90),
        'body': clean_text(body, 140),
        'tone': tone if tone in ('ok', 'warn', 'bad', 'info') else 'info',
        'target': target,
    }


def _card_title(prefix, item):
    ref = _item_label(item)
    title = clean_text(item.get('title'), 64)
    return f'{prefix}: {ref} {title}' if title else f'{prefix}: {ref}'


def _blocked_event(x):
    repo = _safe_repo(x)
    if x.get('push') is True:
        return _make_event(
            'needs', repo, 'push', _item_id(x), 'failed',
            f'Push failed in {repo}', _card_title('Push failed', x),
            'bad', {'kind': 'view', 'dest': 'live', 'sub': 'push'},
        )
    return _make_event(
        'needs', repo, 'blocked', _item_id(x), 'blocked',
        f'Card blocked in {repo}', _card_title('Blocked', x),
        'bad', {'kind': 'dock', 'filter': 'blocked'},
    )


def _group_events(items, kind, label, prefix, state, tone, filt):
    return [
        _make_event(
            'needs', _safe_repo(x), kind, _item_id(x), state,
            f'{label} in {_safe_repo(x)}', _card_title(prefix, x),
            tone, {'kind': 'dock', 'filter': filt},
        )
        for x in _list_of(items) if _is_obj(x)
    ]


def _main_red_events(tests):
    out = []
    for x in _list_of(tests):
        if not _is_obj(x):
            continue
        repo = _safe_repo(x)
        ident = str(x['issue']) if _pos_int(x.get('issue')) else 'main'
        ref = f'#{x["issue"]}' if _pos_int(x.get('issue')) else 'main'
        out.append(_make_event(
            'needs', repo, 'main-red', ident, 'failed',
            f'Main tests failing in {repo}', f'Full test failed on main ({ref}).',
            'bad', {'kind': 'dock', 'filter': 'alerts'},
        ))
    return out


def _needs_events(d):
    cards = d.get('cards') if _is_obj(d) and _is_obj(d.get('cards')) else None
    out = []
    if cards is not None:
        out.extend(_blocked_event(x) for x in _list_of(cards.get('blocked')) if _is_obj(x))
        out.extend(_group_events(cards.get('asks'), 'ask', 'Question waiting', 'Needs answer', 'asked', 'warn', 'asks'))
        out.extend(_group_events(cards.get('waiting'), 'waiting', 'Approval needed', 'Approval needed', 'approval', 'info', 'held'))
        out.extend(_group_events(cards.get('before'), 'before', 'Approve before build', 'Approve before build', 'approval', 'info', 'held'))
        out.extend(_group_events(cards.get('pipeline'), 'pipeline', 'Pipeline approval held', 'Pipeline approval held', 'approval', 'warn', 'held'))
    out.extend(_main_red_events(d.get('tests') if _is_obj(d) else None))
    return out


def _is_suite_kind(s):
    return _is_obj(s) and s.get('kind') in ('release', 'full test')


def _suite_tone(state):
    return 'ok' if state == 'passed' else ('warn' if state == 'flaky' else 'bad')


def _parse_ts(value):
    if value is None or value == '':
        return None
    if not isinstance(value, str):
        return math.nan
    raw = value.strip()
    if not raw:
        return None
    try:
        dt = datetime.fromisoformat(raw[:-1] + '+00:00' if raw.endswith(('Z', 'z')) else raw)
    except ValueError:
        return math.nan
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=UTC)
    return dt.timestamp()


def _suite_run_key(repo, s):
    # Key each suite by its immutable identity: release and concurrent release-prep share a version and keep step,
    # version, and since fixed, while full tests rewrite since from command start to test start (or None) and are
    # bounded below by the running entry's since timestamp so an earlier pass cannot match a rerun.
    if s['kind'] == 'release':
        return (repo, 'release', s.get('step') or '', s.get('version') or _short_sha(s.get('sha')) or '', s.get('since') or '')
    return (repo, s['kind'], s.get('step') or '', _short_sha(s.get('sha')) or '')


def _running_suites(rel_data):
    out = {}
    for rec in _list_of(rel_data.get('records') if _is_obj(rel_data) else None):
        if not _is_obj(rec):
            continue
        repo = _safe_repo(rec)
        for s in _list_of(rec.get('suites')):
            if _is_suite_kind(s) and s.get('state') == 'running' and s.get('ended') is None:
                out.setdefault(_suite_run_key(repo, s), []).append(s.get('since'))
    return out


def _full_test_matches_since(prev_since, s):
    p_ts = _parse_ts(prev_since)
    if p_ts is None:
        return True
    if math.isnan(p_ts):
        return s.get('since') == prev_since
    end_ts = _parse_ts(s.get('ended'))
    if end_ts is None or math.isnan(end_ts) or end_ts < p_ts:
        return False
    s_ts = _parse_ts(s.get('since'))
    return s_ts is None or (not math.isnan(s_ts) and s_ts >= p_ts)


def _matches_running_suite(running, repo, s):
    sinces = running.get(_suite_run_key(repo, s))
    if sinces is None:
        return False
    if s['kind'] == 'release':
        return True
    return any(_full_test_matches_since(prev_since, s) for prev_since in sinces)


def _release_suite_event(repo, s):
    is_rel = s['kind'] == 'release'
    base = s.get('version') or _short_sha(s.get('sha'))
    stamp = s.get('ended') or s.get('since')
    detail = f'v{clean_text(str(s["version"]), 24)}' if s.get('version') else _short_sha(s.get('sha'))
    run_id = _key_part(f'{base}-{stamp}' if (stamp and base) else (stamp or base or 'run'), 'run')
    return _make_event(
        'suite', repo, 'release' if is_rel else 'fulltest', run_id, s['state'],
        f'{"Release" if is_rel else "Full test"} suite {s["state"]}',
        f'{repo} · {detail} · {s["state"]}' if detail else f'{repo} · {s["state"]}',
        _suite_tone(s['state']),
        {'kind': 'view', 'dest': 'live', 'sub': 'release' if is_rel else 'push'},
    )


def _release_suite_events(prev_release, next_release, fulltest_repos):
    if not prev_release or not next_release:
        return []
    running = _running_suites(prev_release)
    out = []
    for rec in _list_of(next_release.get('records')):
        if not _is_obj(rec):
            continue
        repo = _safe_repo(rec)
        for s in _list_of(rec.get('suites')):
            if not _is_suite_kind(s) or s.get('state') not in TERMINAL_SUITES or not _matches_running_suite(running, repo, s):
                continue
            if s['kind'] == 'full test':
                fulltest_repos.add(repo)
            out.append(_release_suite_event(repo, s))
    return out


def _belt_suite_events(prev_belt, next_belt, fulltest_repos):
    prev_pushes = prev_belt.get('pushes') if _is_obj(prev_belt) else None
    next_pushes = next_belt.get('pushes') if _is_obj(next_belt) else None
    if not isinstance(prev_pushes, list) or not isinstance(next_pushes, list):
        return []
    prev_map = {p['repo']: p for p in prev_pushes if _is_obj(p) and isinstance(p.get('repo'), str)}
    out = []
    for p in next_pushes:
        if not _is_obj(p) or not isinstance(p.get('repo'), str) or p['repo'] in fulltest_repos:
            continue
        was = prev_map.get(p['repo'])
        if not was or was.get('suite') != 'running' or p.get('suite') not in TERMINAL_SUITES:
            continue
        out.append(_make_event(
            'suite', p['repo'], 'fulltest', _key_part(p.get('lastPushAt') or 'latest', 'latest'),
            p['suite'], f'Full test suite {p["suite"]}', f'{p["repo"]} · {p["suite"]}',
            _suite_tone(p['suite']), {'kind': 'view', 'dest': 'live', 'sub': 'push'},
        ))
    return out


def _suite_events(prev_release, next_release, prev_belt, next_belt):
    fulltest_repos = set()
    return _release_suite_events(prev_release, next_release, fulltest_repos) + \
        _belt_suite_events(prev_belt, next_belt, fulltest_repos)


def active_count(belt_data):
    cards = belt_data.get('cards') if _is_obj(belt_data) else None
    if not isinstance(cards, list):
        return None
    return sum(1 for c in cards if _is_obj(c) and c.get('landed') is not True)


def _board_queue_ready(board):
    total = len(board['queue'])
    others = board.get('others') if _is_obj(board.get('others')) else {}
    repos = board.get('repos')
    if isinstance(repos, list) and len(repos) > 1:
        for repo in repos:
            if repo == board.get('repo'):
                continue
            other = others.get(repo)
            if not _is_obj(other) or not isinstance(other.get('queue'), list):
                return None
            total += len(other['queue'])
        return total
    for other in others.values():
        if not _is_obj(other):
            continue
        if other.get('queue') is None:
            return None
        if isinstance(other.get('queue'), list):
            total += len(other['queue'])
    return total


def queue_ready_count(snap):
    belt3d = part_data(snap.get('belt3d') if _is_obj(snap) else None)
    if belt3d and _is_obj(belt3d.get('queue')) and isinstance(belt3d['queue'].get('next'), list):
        return len(belt3d['queue']['next'])
    board = part_data(snap.get('board') if _is_obj(snap) else None)
    if board and isinstance(board.get('queue'), list):
        return _board_queue_ready(board)
    belt = part_data(snap.get('belt') if _is_obj(snap) else None)
    qr = belt.get('queueReady') if belt else None
    if isinstance(qr, (int, float)) and not isinstance(qr, bool) and math.isfinite(qr):
        return qr
    return None


def needs_baseline(prev, part):
    data = part_data(part)
    if not data or not _is_obj(data.get('cards')):
        return prev
    if data['cards'].get('before') is not None:
        return data
    prev_before = prev['cards'].get('before') if _is_obj(prev) and _is_obj(prev.get('cards')) else None
    return dict(data, cards=dict(data['cards'], before=prev_before))


def _new_needs(prev_needs, next_needs):
    if not prev_needs or not next_needs:
        return []
    prev_keys = {ev['key'] for ev in _needs_events(prev_needs)}
    prev_before = prev_needs.get('cards', {}).get('before') if _is_obj(prev_needs.get('cards')) else None
    return [
        ev for ev in _needs_events(next_needs)
        if ev['key'] not in prev_keys and (ev['kind'] != 'before' or prev_before is not None)
    ]


def _idle_event(prev_belt, next_belt, next_snap):
    prev_active = active_count(prev_belt)
    next_active = active_count(next_belt)
    if prev_active is None or next_active is None or prev_active < 1 or next_active != 0:
        return []
    if queue_ready_count(next_snap) != 0:
        return []
    landed = part_data(next_snap.get('landed'))
    raw_count = landed.get('count') if landed else None
    count = raw_count if isinstance(raw_count, int) and not isinstance(raw_count, bool) and raw_count >= 0 else None
    body = 'No active cards and nothing ready in the queue.' if count is None else \
        f'No active cards and empty queue ({count} landed today).'
    return [_make_event(
        'idle', 'all', 'idle', 'belt', 'idle',
        'Belt is idle', body, 'info',
        {'kind': 'view', 'dest': 'live', 'sub': 'active'},
    )]


def diff(prev_snap, next_snap, prefs, seen):
    if not _is_obj(prev_snap) or not _is_obj(next_snap):
        return []
    p = normalize_prefs(prefs)
    if not p['enabled']:
        return []
    prev_belt = part_data(prev_snap.get('belt'))
    next_belt = part_data(next_snap.get('belt'))
    candidates = []
    if p['events']['needs']:
        candidates.extend(_new_needs(part_data(prev_snap.get('needs')), part_data(next_snap.get('needs'))))
    if p['events']['suite']:
        candidates.extend(_suite_events(part_data(prev_snap.get('release')), part_data(next_snap.get('release')), prev_belt, next_belt))
    if p['events']['idle']:
        candidates.extend(_idle_event(prev_belt, next_belt, next_snap))
    batch = set()
    out = []
    for ev in candidates:
        if ev['key'] in seen or ev['key'] in batch:
            continue
        batch.add(ev['key'])
        if len(out) < MAX_BATCH:
            out.append(ev)
    if len(batch) > len(out):
        last = out[-1]
        suffix = f' and {len(batch) - len(out)} more'
        last['body'] = clean_text(last['body'], 140 - len(suffix)) + suffix
    return out


def _release_full_test_repos(rel):
    out = set()
    for rec in _list_of(rel.get('records') if _is_obj(rel) else None):
        if _is_obj(rec) and any(_is_obj(s) and s.get('kind') == 'full test' for s in _list_of(rec.get('suites'))):
            out.add(_safe_repo(rec))
    return out


def rearm_seen(next_snap, seen, prev_snap=None):
    for ev in _new_needs(part_data(next_snap.get('needs') if _is_obj(next_snap) else None),
                         part_data(prev_snap.get('needs') if _is_obj(prev_snap) else None)):
        seen.discard(ev['key'])
    next_belt = part_data(next_snap.get('belt') if _is_obj(next_snap) else None)
    active = active_count(next_belt)
    if active is not None and active >= 1:
        seen.discard('all:idle:belt:idle')
    pushes = next_belt.get('pushes') if _is_obj(next_belt) else None
    if not isinstance(pushes, list):
        return
    rel_full_repos = _release_full_test_repos(part_data(next_snap.get('release') if _is_obj(next_snap) else None))
    for p in pushes:
        if _is_obj(p) and isinstance(p.get('repo'), str) and p.get('suite') == 'running' and _safe_repo(p) not in rel_full_repos:
            prefix = f'{_key_part(p["repo"], "default")}:fulltest:'
            for k in list(seen):
                if isinstance(k, str) and k.startswith(prefix):
                    seen.discard(k)

# SPDX-License-Identifier: Apache-2.0
"""The issuesNow line of `conveyor.sh watch` (watch.py): open issues absent from the last snapshot or whose hold differs,
computed from the feed's own GitHub issue read and control.json with no snapshot build and no added GitHub call.

The line carries {"type": "issuesNow", "at": <UTC>, "issues": [{"issue", "title", "priority", "areas", "held", "now"}]}
sorted by issue number. Closed issues, pull requests, umbrellas, issues already in the snapshot outside the queue
(belt, awaitingDeploy, umbrellas, and open.held rows not waiting for a yes, such as blocked cards),
and issues excluded by the project's label rules (built, rules.never, rules.followups: false, rules.<priority>: false) are
left out. Missing or unreadable pack, control.json (checked with pylib.control.core) or issues file emits nothing rather
than guessing."""
import json
import os
import re
import subprocess

from .control import core

HERE = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..')
DEFAULTS_FILE = os.path.join(HERE, 'lib', 'control-defaults.json')
PR_URL = re.compile(r'/pull/[0-9]+(?:$|[/?#])')

_CTL_DEFAULTS = None
_CTL_FACTS = None


def _ctl_defaults():
    """The engine's control defaults via pylib.control.core.defaults(); cached once read."""
    global _CTL_DEFAULTS
    if _CTL_DEFAULTS is None:
        try:
            _CTL_DEFAULTS = core.defaults(DEFAULTS_FILE)
        except core.Refused:
            return None
    return _CTL_DEFAULTS


def _ctl_facts():
    """The control-record check facts from their one source (conveyor/lib/control.sh); cached once read."""
    global _CTL_FACTS
    if _CTL_FACTS is None:
        script = (
            'HERE=$1; CODE=$1; . "$CODE/lib/control.sh" >/dev/null || exit 1; '
            'printf "%s\\n%s\\n%s\\n%s\\n" "$CARDIDRE" "$LANEKINDS" "$LANESMAX" "$NOWMAX"'
        )
        try:
            r = subprocess.run(['bash', '-c', script, 'ctlfacts', HERE],
                               capture_output=True, text=True, timeout=10, check=False, stdin=subprocess.DEVNULL)
        except (OSError, subprocess.TimeoutExpired):
            return None
        if r.returncode != 0:
            return None
        lines = r.stdout.splitlines()
        if len(lines) != 4:
            return None
        try:
            _CTL_FACTS = {
                'cardidre': lines[0],
                'lanekinds': json.loads(lines[1]),
                'lanesmax': int(lines[2]),
                'nowmax': int(lines[3]),
            }
        except ValueError:
            return None
    return _CTL_FACTS


def _ints(val):
    """Whole issue numbers from a validated control-record list (skipping string card ids in now)."""
    return {int(n) for n in val if not isinstance(n, bool) and (isinstance(n, int) or (isinstance(n, float) and n.is_integer()))}


def _issue_nums(rows):
    if not isinstance(rows, list):
        return set()
    return {
        x['issue'] for x in rows
        if isinstance(x, dict) and isinstance(x.get('issue'), int) and not isinstance(x.get('issue'), bool) and x['issue'] > 0
    }


def _add_open_held(held_rows, queue_held, other):
    """Classify open.held rows: those with an approve reason enter queue_held as not held (preserving any queue.holding
    value); the rest outside queue_held go into other."""
    if not isinstance(held_rows, list):
        return
    for h in held_rows:
        if not isinstance(h, dict):
            continue
        n = h.get('issue')
        if not (isinstance(n, int) and not isinstance(n, bool) and n > 0):
            continue
        rs = h.get('reasons')
        if isinstance(rs, list) and any(isinstance(r, dict) and r.get('kind') == 'approve' for r in rs):
            queue_held.setdefault(n, False)
        elif n not in queue_held:
            other.add(n)


def _baseline(snap):
    """(queue_held, other) from a sent snapshot: queue_held maps issue -> held bool for order/waiting/holding (and,
    as not held, open issues in queue.skipped or marked {"kind": "approve"} in open.held so a hold change on them
    emits); other holds issues already on the belt, awaiting deploy, umbrellas, and the remaining open.held rows outside
    queue_held (such as blocked cards, landed-open issues, split parents and unready card follow-ups)."""
    queue_held = {}
    other = set()
    q = snap.get('queue')
    if isinstance(q, dict):
        for n in _issue_nums(q.get('order')):
            queue_held[n] = False
        for n in _issue_nums(q.get('waiting')):
            queue_held[n] = False
        for n in _issue_nums(q.get('holding')):
            queue_held[n] = True
        for n in _issue_nums(q.get('skipped')):
            queue_held.setdefault(n, False)
    other.update(_issue_nums(snap.get('belt')))
    other.update(_issue_nums(snap.get('awaitingDeploy')))
    op = snap.get('open')
    if isinstance(op, dict):
        other.update(_issue_nums(op.get('umbrellas')))
        _add_open_held(op.get('held'), queue_held, other)
    return queue_held, other


def _is_excluded_kind(x):
    """True for a closed issue, a pull request, or an umbrella issue with sub-issues."""
    st = x.get('state')
    if st is not None and (not isinstance(st, str) or st.upper() != 'OPEN'):
        return True
    if x.get('isPullRequest') is True or x.get('pull_request') is not None or x.get('pullRequest') is not None:
        return True
    url = x.get('url')
    if isinstance(url, str) and PR_URL.search(url):
        return True
    parts = x.get('parts')
    return isinstance(parts, list) and bool(parts)


def _valid_num(x):
    """The positive int issue number of dict x, else None."""
    if not isinstance(x, dict):
        return None
    num = x.get('number')
    return num if isinstance(num, int) and not isinstance(num, bool) and num > 0 else None


def _label_names(x):
    """String label names from issue dict x's labels list."""
    raw = x.get('labels')
    if not isinstance(raw, list):
        return []
    return [y['name'] for y in raw if isinstance(y, dict) and isinstance(y.get('name'), str)]


def _issue_entry(norm, ctx):
    """The issuesNow dict for one normalized open non-excluded issue when absent from the snapshot or its hold differs,
    else None."""
    from .rowsview import JqError
    from .snapshot.cards import title as snap_title
    from .snapshot.upnext import filedheld, heldnew, level

    num = norm['number']
    if num in ctx['other']:
        return None
    ls = [lb['name'] for lb in norm['labels']]
    priorities, area_prefix, built, followup, owners = ctx['pack']
    if built in ls or any(lb in ctx['never'] for lb in ls):
        return None
    prio = level(ls, priorities)
    is_fu = followup in ls
    rules = ctx['rules']
    if (is_fu and not rules.get('followups')) or (not is_fu and rules.get(prio) is False):
        return None
    held = (num in ctx['held']) or ((heldnew(norm, owners, ctx['ctl']) or filedheld(norm, followup)) and num not in ctx['start_seen'])
    if num in ctx['queue_held'] and ctx['queue_held'][num] == held:
        return None
    try:
        t = snap_title(norm)
    except (JqError, TypeError):
        return None
    return {
        'issue': num,
        'title': t,
        'priority': prio,
        'areas': sorted(lb for lb in ls if lb.startswith(area_prefix)),
        'held': held,
        'now': num in ctx['now'],
    }


class IssuesNow:
    """Tracks the last snapshot's queue baseline and last emitted issuesNow list so a line goes only on a change.
    Callers hold the stream's emit lock."""

    def __init__(self, state, main, github):
        self.state = state
        self.main = main
        self.github = github
        self.baseline = None  # (queue_held, other) once a snapshot has been sent
        self.sent = None  # list of dicts last emitted, or None before first emit / after absorbed snapshot
        self._pack_key = None
        self._pack_val = None

    def _pack(self):
        path = os.path.join(self.main, '.conveyor', 'project.json')
        try:
            st = os.stat(path)
        except OSError:
            self._pack_key = None
            self._pack_val = None
            return None
        key = (st.st_ino, st.st_mtime_ns, st.st_size)
        if key == self._pack_key:
            return self._pack_val
        from .snapshot.facts import Facts, PackError

        self._pack_key = key
        try:
            f = Facts.for_project(self.state, self.main, '')
            priorities = f.get('labels.priorities')
            area_prefix = f.get('labels.areaPrefix')
            built = f.get('labels.built')
            followup = f.get('labels.followup')
            owners = f.get('owners')
        except (PackError, OSError, ValueError):
            self._pack_val = None
            return None
        if not (isinstance(priorities, list) and priorities and all(isinstance(p, str) for p in priorities)
                and isinstance(area_prefix, str) and isinstance(built, str) and isinstance(followup, str)):
            self._pack_val = None
            return None
        self._pack_val = (priorities, area_prefix, built, followup, owners if isinstance(owners, list) else [])
        return self._pack_val

    def _control(self):
        defaults = _ctl_defaults()
        facts = _ctl_facts()
        if defaults is None or facts is None:
            return None
        path = os.path.join(self.state, 'control.json')
        try:
            ctl, _ = core.read(path, defaults, facts)
        except core.Refused:
            return None
        return ctl

    def _issues(self):
        path = os.path.join(self.github, 'issues')
        try:
            with open(path, encoding='utf-8') as f:
                data = json.load(f)
        except (OSError, ValueError):
            return None
        return data if isinstance(data, list) else None

    def _compute(self):
        if self.baseline is None:
            return None
        pack = self._pack()
        if pack is None:
            return None
        ctl = self._control()
        if ctl is None:
            return None
        raw_issues = self._issues()
        if raw_issues is None:
            return None

        from .snapshot.records import adopted

        norm_issues = [
            {**x, 'labels': [{'name': lb} for lb in _label_names(x)]}
            for x in raw_issues
            if _valid_num(x) is not None and not _is_excluded_kind(x)
        ]
        _, _, _, followup, owners = pack
        ctl = adopted(ctl, norm_issues, followup, owners, None, None)

        queue_held, other = self.baseline
        rules = ctl['rules']
        ctx = {
            'queue_held': queue_held,
            'other': other,
            'pack': pack,
            'ctl': ctl,
            'rules': rules,
            'never': set(rules['never']) if isinstance(rules.get('never'), list) else set(),
            'held': _ints(ctl.get('held')),
            'now': _ints(ctl.get('now')),
            'start_seen': _ints(ctl.get('startSeen')),
        }
        out = [e for norm in norm_issues if (e := _issue_entry(norm, ctx)) is not None]
        out.sort(key=lambda o: o['issue'])
        return out

    def note_snapshot(self, snap):
        """Record a sent snapshot as the new baseline. When the snapshot absorbed every previously emitted delta,
        reset sent so no redundant empty line follows; when deltas remain (an older snapshot), keep sent so a later
        revert or close still emits []."""
        self.baseline = _baseline(snap)
        if self.sent is not None:
            delta = self._compute()
            if delta == []:
                self.sent = None

    def changed(self):
        """The issuesNow list when it differs from the last emitted one (skipping an initial empty delta), else None."""
        delta = self._compute()
        if delta is None or delta == self.sent:
            return None
        if self.sent is None and not delta:
            return None
        self.sent = delta
        return delta

# SPDX-License-Identifier: Apache-2.0
# A part of dashboard_server.py, run in its namespace (run_part()) after dashboard_server_base.py, not a module of its
# own: the live SSE feed (GET /events), per-project and Self-heals scoping (shown_part, shown_only, part_of), and
# per-scope revision tracking (scope_texts, Events, Feed).
import json  # already in the namespace run_part() gives; named here so ruff finds the names the code below uses
import os
import threading
import time

# GET /events.
PING = float(os.environ.get('CONVEYOR_DASHBOARD_PING') or 15)
MAX_FOLLOWERS = 20
# The feed sends each panel at most once in SEND_GAP seconds: a panel that changes again sooner is sent once, with its
# newest data, SEND_GAP seconds after its last send.
SEND_GAP = 1.0
# The parts that hold every project of the host ({repo, ..., repos, others: {repo: the same part}}, dashboard_panels.sh):
# each SSE snapshot and panel event holds only the shown project's (others empty; rules adds every project's model
# names, modelNames; board adds every project's open-issue split, openSplits), and declined omits the full Self-heals
# list (heals) in favor of its compact active summary (healsSummary). GET /part gives the rest, one project's parts of
# one tab at a time (PART_TABS: the tab, then the parts it gives).
PROJECT_PARTS = ('board', 'rules', 'tests', 'bench')
PART_TABS = {'overview': ('board', 'rules'), 'board': ('board',), 'rules': ('rules',), 'tests': ('tests',), 'bench': ('bench',), 'heals': ('declined',)}
# The fields such a part has at its top for the whole host, beside the steered project's own: its project list, and
# the Rules part's cores (the machine's reserved cores and test slots). Each project's data carries them.
HOST_FIELDS = ('repos', 'cores')


def part_data(p):
    """A part's data when the part could be read ({error, data} with data an object), else None."""
    return p['data'] if isinstance(p, dict) and isinstance(p.get('data'), dict) else None


def one_project(d, repo):
    """Project repo's data of a part's data d that holds every project, in the shape of the part itself: its host fields
    (HOST_FIELDS, those d has) and no others. None when d holds no such project."""
    if d.get('repo') == repo:
        return dict(d, others={})
    o = d.get('others')
    if not isinstance(o, dict) or not isinstance(o.get(repo), dict):
        return None
    return dict(o[repo], **{k: d[k] for k in HOST_FIELDS if k in d}, others={})


def heals_summary(heals):
    """Compact active-entry counts of the declined part's heals list ({active, byRepo: {repo: count}}): counts each
    project's live Self-heals entries (not docs or dropped), so cut snapshots paint the badge without fetching heals."""
    active, by_repo = 0, {}
    for x in heals:
        if not isinstance(x, dict):
            continue
        entries = x.get('entries')
        n = sum(1 for e in entries if isinstance(e, dict)) if isinstance(entries, list) else 0
        active += n
        r = x.get('repo')
        if isinstance(r, str) and r:
            by_repo[r] = by_repo.get(r, 0) + n
    return {'active': active, 'byRepo': by_repo}


def model_names(d):
    """Each project's model names of the Rules part's data d ({repo: {overrides, names}}, from its prices): the page
    names a card's model by its own project's pack (app-text.js modelName), and the Belt shows every project's cards
    while SSE events hold the shown project's prices alone."""
    o = d.get('others') if isinstance(d.get('others'), dict) else {}
    every = [(d.get('repo'), d)] + list(o.items())
    return {r: {x: v['prices'].get(x) for x in ('overrides', 'names')} for r, v in every
            if isinstance(r, str) and isinstance(v, dict) and isinstance(v.get('prices'), dict)}


def open_splits(d):
    """Each project's open-issue split of the Board part's data d ({repo: {queued, you, labelOrRule}}): head.js sums
    Waiting to build across every project while SSE events hold the shown project's Board part alone."""
    o = d.get('others') if isinstance(d.get('others'), dict) else {}
    every = [(d.get('repo'), d)] + list(o.items())
    out = {}
    for r, v in every:
        if isinstance(r, str) and r and isinstance(v, dict):
            s = v.get('open', {}).get('split') if isinstance(v.get('open'), dict) else None
            out[r] = {k: s[k] for k in ('queued', 'you', 'labelOrRule') if isinstance(s, dict) and k in s}
    return out


_PART_EXTRAS = {'rules': ('modelNames', model_names), 'board': ('openSplits', open_splits)}


def shown_part(key, part, repo=None):
    """One panel of data.js as an SSE event (snapshot or panel) sends it to a page that shows project repo (None: the
    project the Board steers): a part of PROJECT_PARTS with that project's data alone (one_project; the part itself
    when it holds no such project), every project's model names on rules (model_names) and open-issue splits on board
    (open_splits), declined with no heals plus its compact healsSummary when heals is a list, and every other part or
    unread part as it is."""
    d = part_data(part)
    if d is None:
        return part
    if key == 'declined':
        cut = {x: v for x, v in d.items() if x not in ('heals', 'healsSummary')}
        if isinstance(d.get('heals'), list):
            cut['healsSummary'] = heals_summary(d['heals'])
        return dict(part, data=cut)
    if key in PROJECT_PARTS and 'others' in d:
        scoped = (repo and one_project(d, repo)) or dict(d, others={})
        if key in _PART_EXTRAS:
            field, build = _PART_EXTRAS[key]
            scoped = dict(scoped, **{field: build(d)})
        return dict(part, data=scoped)
    return part


def shown_only(panels, repo=None):
    """data.js's panels as the snapshot event sends them to a page that shows project repo (None: the part itself, the
    project the Board steers): each part of PROJECT_PARTS and declined trimmed by shown_part; every other part, and a
    part not read, as it is."""
    out = dict(panels)
    for k in PROJECT_PARTS + ('declined',):
        if k in out:
            out[k] = shown_part(k, out[k], repo)
    return out


def part_of(panels, repo, tab):
    """GET /part's panels for one project's tab (PART_TABS), each part in the snapshot event's shape: a project's part
    as the shown project's is (its repos, no others); heals, the declined part's Self-heals list of every project (the
    Self-heals tab lists each project's entries). A part that could not be read is given as it is. None when the
    project is not one of the host's (the repos the parts of PROJECT_PARTS name), or a part does not hold it."""
    lists = [part_data(panels.get(k)) for k in PROJECT_PARTS]
    if not any(isinstance(d, dict) and isinstance(d.get('repos'), list) and repo in d['repos'] for d in lists):
        return None
    out = {}
    for k in PART_TABS[tab]:
        p, d = panels.get(k), part_data(panels.get(k))
        if d is None:
            out[k] = p if isinstance(p, dict) else {'error': f'data.js has no {k} part', 'data': None}
        elif k == 'declined':
            heals = d.get('heals')
            out[k] = {'error': None, 'data': {'heals': heals}} if isinstance(heals, list) else {'error': 'the declined part has no Self-heals list', 'data': None}
        elif (v := one_project(d, repo)) is not None:
            out[k] = {'error': p.get('error'), 'data': v}
        else:
            return None
    return out


def scope_texts(key, part):
    """Per-scope JSON texts for trimmed SSE parts: {'heals': ...} for declined, {repo: ...} for PROJECT_PARTS."""
    d = part_data(part)
    if d is None:
        return {}
    if key == 'declined':
        return {'heals': json.dumps(d['heals'], sort_keys=True)} if isinstance(d.get('heals'), list) else {}
    if key in PROJECT_PARTS and 'others' in d:
        o = d.get('others') if isinstance(d.get('others'), dict) else {}
        repos = ([d['repo']] if isinstance(d.get('repo'), str) and d['repo'] else []) + [r for r in o if isinstance(r, str) and r and r != d.get('repo')]
        return {r: json.dumps(v, sort_keys=True) for r in repos if (v := one_project(d, r)) is not None}
    return {}


class Events:
    """One feed version's events and GET /part replies as the bytes sent: each is encoded once per distinct payload
    and kept for every other caller of that version."""

    def __init__(self, data, revs, run=None, part_revs=None):
        self.data, self.revs, self.run, self.part_revs = data, revs, run, part_revs or {}
        self.done, self.parts, self.lock, self.part_lock = {}, {}, threading.Lock(), threading.Lock()

    def event(self, kind, key=None, repo=None):
        """The snapshot, a panel's event (key: its id, repo: the project the page shows or None) or the updated event,
        encoded once per distinct payload. The snapshot adds `revs` (panel id -> rev), `revsRun` (the Feed's run), and
        `partRevs` (per-scope revs for trimmed parts: declined.heals and each project of PROJECT_PARTS); a panel event
        adds its panel's `rev` and, when trimmed, its `partRevs` so clients keep unchanged loaded details without a
        re-fetch and refresh only invalidated scopes."""
        scope = repo if kind == 'panel' and key in PROJECT_PARTS else None
        cache = (kind, key, scope)
        with self.lock:
            if cache not in self.done:
                d = self.data
                if kind == 'snapshot':
                    body = dict(d, panels=shown_only(d['panels'], key), revs=self.revs, revsRun=self.run)
                    if self.part_revs:
                        body['partRevs'] = self.part_revs
                elif kind == 'panel':
                    body = {'id': key, 'part': shown_part(key, d['panels'][key], scope), 'rev': self.revs[key], 'updatedAt': d.get('updatedAt')}
                    if key in self.part_revs:
                        body['partRevs'] = self.part_revs[key]
                else:
                    body = {'updatedAt': d.get('updatedAt')}
                self.done[cache] = f'event: {kind}\ndata: {json.dumps(body, separators=(",", ":"))}\n\n'.encode()
            return self.done[cache]

    def part(self, repo, tab, zipped=False):
        """GET /part's compact JSON bytes for (repo, tab), gzip-compressed when zipped is True, cached per (repo, tab,
        zipped) for this feed version. Returns None without caching when part_of() finds no such project."""
        key = (repo, tab, bool(zipped))
        with self.part_lock:
            hit = self.parts.get(key)
            if hit is not None:
                return hit
            plain = self.parts.get((repo, tab, False))
            if plain is None:
                parts = part_of(self.data['panels'], repo, tab)
                if parts is None:
                    return None
                plain = json.dumps({'panels': parts, 'updatedAt': self.data.get('updatedAt')}, separators=(',', ':')).encode()
                self.parts[(repo, tab, False)] = plain
            if not zipped:
                return plain
            gz = globals()['gzipped'](None, None, plain)  # the base part's: this part runs in the server's namespace
            self.parts[key] = gz
            return gz


class Feed:
    """data.js as the page's live feed: one thread looks at the file every 0.2 s while at least one /events follower
    is connected (sleeping when none are, so an idle server skips parsing and panel serialization) and, when it
    changed, reads it whole; on-demand callers (GET /part, GET /bench, and each new /events follower) refresh
    synchronously via look(), and every /events client waits on the one condition for a newer version. Each panel's
    text (sorted keys), which a client compares to find the panels that changed, is worked out here once a version,
    not once a client; so is each event a client sends (Events). Each panel id has a rev, 1 at its first load and
    raised by 1 at each load where its text differs from the last load's (or the last load had no such panel): ranks
    holds the last rev of every id seen, so a panel that comes back never gets a rev a page has seen."""

    def __init__(self, directory):
        self.path = os.path.join(directory, 'data.js')
        self.cond = threading.Condition()
        self.version, self.data, self.texts, self.events, self.seen = 0, None, None, None, None
        self.ranks, self.scope_ranks, self.read_scopes = {}, {}, {}
        # revs_run: names this Feed's revs, which count from 1 again in a server started again (Events, revsRun).
        self.revs_run = os.urandom(8).hex()
        # read: each panel's text at the last load. texts: the text a follower was last sent, which lags read for a
        # panel held. sent: panel id -> time.monotonic() of its last send. gap: the seconds a panel waits after a send
        # before it is sent again; run() sets it to SEND_GAP, and a caller that only looks sends every change at once.
        self.read, self.sent, self.gap = None, {}, 0.0
        self.followers = 0
        self.stopped = False
        self.loading = threading.Lock()

    def follow(self):
        """Registers one SSE follower (up to MAX_FOLLOWERS) and wakes run() when the first attaches; False at cap."""
        with self.cond:
            if self.followers >= MAX_FOLLOWERS:
                return False
            self.followers += 1
            if self.followers == 1:
                self.cond.notify_all()
            return True

    def unfollow(self):
        """Removes one SSE follower and wakes run() when the last leaves so it sleeps while idle."""
        with self.cond:
            self.followers -= 1
            if self.followers == 0:
                self.cond.notify_all()

    def stop(self):
        """Stops the background loop (run()), waking it if idle or sleeping between ticks."""
        with self.cond:
            self.stopped = True
            self.cond.notify_all()

    def look(self):
        # The feed's thread, GET /part, bench_tag() and each new /events page look: under one lock, a second look at a
        # new data.js waits for the first and finds it read, so the file is parsed and its version counted once, not
        # once a caller.
        with self.loading:
            self.load()

    def _advance_revs(self, panels, texts):
        last, scopes = self.read or {}, {}
        for k, t in texts.items():
            if last.get(k) != t:
                self.ranks[k] = self.ranks.get(k, 0) + 1
                sc, prev = scope_texts(k, panels[k]), self.read_scopes.get(k, {})
                for sk, st_text in sc.items():
                    if prev.get(sk) != st_text:
                        self.scope_ranks[(k, sk)] = self.scope_ranks.get((k, sk), 0) + 1
                if sc:
                    scopes[k] = sc
            elif k in self.read_scopes:
                scopes[k] = self.read_scopes[k]
        revs = {k: self.ranks[k] for k in texts}
        part_revs = {k: {sk: self.scope_ranks[(k, sk)] for sk in sc} for k, sc in scopes.items()}
        return scopes, revs, part_revs

    def load(self):
        try:
            st = os.stat(self.path)
            key = (st.st_mtime_ns, st.st_size, st.st_ino)
        except OSError:
            return
        if key == self.seen:
            return
        try:
            with open(self.path, encoding='utf-8') as f:
                # The key of the file read: one put in place since the stat above is not saved under the old file's key,
                # which would read the same data again at the next look.
                st = os.fstat(f.fileno())
                key = (st.st_mtime_ns, st.st_size, st.st_ino)
                if key == self.seen:
                    return
                text = f.read()
            data = json.loads(text[text.index('{'):text.rindex('}') + 1])
        except (OSError, ValueError):
            return  # half a file, or none: the next look reads it again
        if not isinstance(data, dict) or not isinstance(data.get('panels'), dict):
            return
        texts = {k: json.dumps(v, sort_keys=True) for k, v in data['panels'].items()}
        scopes, revs, part_revs = self._advance_revs(data['panels'], texts)
        with self.cond:
            self.seen, self.data, self.events, self.read, self.read_scopes = key, data, Events(data, revs, self.revs_run, part_revs), texts, scopes
            self.texts, self.version = self.publish(time.monotonic()), self.version + 1
            self.cond.notify_all()

    def publish(self, now):
        """The texts a follower compares, from the last load's: a panel sent less than `gap` seconds ago keeps the text
        it was sent with, so it is held and not sent again; any other changed panel is sent now. A panel's event
        carries its part from the newest load, so a held panel is sent at the end of its gap with its newest data."""
        last, out = self.texts or {}, {}
        for k, t in self.read.items():
            if k in last and last[k] != t and now - self.sent[k] < self.gap:
                out[k] = last[k]
                continue
            if last.get(k) != t:
                self.sent[k] = now
            out[k] = t
        return out

    def release(self):
        """Sends the held panels whose gap has ended, as a new version of the same load. The seconds until the next
        held panel's gap ends, or None when no panel is held."""
        with self.loading, self.cond:
            if not self.texts or self.texts == self.read:
                return None
            now = time.monotonic()
            texts = self.publish(now)
            if texts != self.texts:
                self.texts, self.version = texts, self.version + 1
                self.cond.notify_all()
            held = [self.sent[k] + self.gap - now for k, t in texts.items() if self.read.get(k) != t]
            return max(0.0, min(held)) if held else None

    def run(self):
        self.gap = SEND_GAP
        while True:
            with self.cond:
                self.cond.wait_for(lambda: self.followers > 0 or self.stopped)
                if self.stopped:
                    return
            self.look()
            due = self.release()
            delay = 0.2 if due is None else min(0.2, due)
            with self.cond:
                self.cond.wait_for(lambda: self.stopped or self.followers == 0, delay)

    def wait(self, version, timeout):
        """(version, data, texts, events, read): the newest, once it is newer than `version` or `timeout` seconds have
        gone; texts holds each panel's text as last sent, events its Events, and read each panel's text in data, as the
        snapshot sends it (it differs from texts for a panel held)."""
        with self.cond:
            self.cond.wait_for(lambda: self.version != version, timeout)
            return self.version, self.data, self.texts, self.events, self.read


FEED = [None]

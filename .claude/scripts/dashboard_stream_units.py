# SPDX-License-Identifier: Apache-2.0
"""Snapshot projection helpers for Pulse (re-exported by dashboard_stream.py)."""

# The parts of a record's snapshot that Pulse draws (hooks/sources.ts parseRecord). The rest (tests, testActions ...)
# is the Board's alone and grows with the Tests page's history. `declined` and `declinedRest` are cut to the judge's
# lines, by id, who and time; `open` to the two lists Pulse reads; `control` to its order, the pins that put the
# follow-up cards to build next in pick order, and its mode, which gives the pane's Actions tab Pause, Resume and Stop
# now. Of `fullTest` it keeps command and running for Push landed and Run full test suite. Only when runs is an array
# does it send runs to signal that the engine writes suiteStarted (hooks/sources.ts suiteStarts), keeping only
# {kind, started, sha, time} for release entries (for fullTestSuiteEnd on older SSH hosts without suiteEnded) and [] otherwise.
# It cuts `release` to its tag, for
# Release without tests, and drafts, the release notes drafts that give it Release notes <version>; `recordsNow` to its building and waitingCount, the
# loop's counts now that Pulse gives while the snapshot is behind (the snapshot carries recordsNow then); `testMap` to the test map's
# state (conveyor/lib/testmap.sh mapstate()), which Pulse shows from the feed while its stream is live and has a
# record of the checkout (by its main), and asks the fetch for otherwise. `metrics` is cut to units_metrics, what the
# METRICS lines draw.
UNITS_PARTS = ('health', 'needsYou', 'belt', 'landed', 'landedCount', 'queue', 'cost', 'awaitingDeploy', 'suites', 'snapshotAt', 'testMap', 'testSkip', 'pushedCards', 'release')
TEST_MAP_PARTS = ('state', 'done', 'of', 'started', 'why', 'sources', 'tests', 'age')
# Each part units_snap cuts to the keys named here (testMap less its notMapped list, which grows with the project's tests).
UNITS_SUBPARTS = {
    'testMap': TEST_MAP_PARTS,
    'open': ('umbrellas', 'held'),
    'control': ('order', 'mode'),
    'fullTest': ('command', 'running'),
    'release': ('tag', 'drafts'),
}


def rate_window(w):
    """One window of metrics.rates (h24, d7, or its prev) less what the METRICS lines draw none of: costly. The same cut
    as win in hooks/units-fetch.sh."""
    if not isinstance(w, dict):
        return w
    out = {k: v for k, v in w.items() if k != 'costly'}
    if isinstance(out.get('prev'), dict):
        out['prev'] = rate_window(out['prev'])
    return out


def units_metrics(m):
    """Keep the two rate windows, projection and live steps, as in hooks/units-fetch.sh."""
    out = {k: m[k] for k in ('rates', 'projection', 'steps') if k in m}
    if isinstance(out.get('rates'), dict):
        out['rates'] = {k: rate_window(out['rates'][k]) for k in ('h24', 'd7') if k in out['rates']}
    else:
        out.pop('rates', None)
    return out


def units_snap(snap):
    if not isinstance(snap, dict):
        return snap
    out = {k: snap[k] for k in UNITS_PARTS if k in snap}
    for part, keys in UNITS_SUBPARTS.items():
        if isinstance(snap.get(part), dict):
            out[part] = {k: snap[part][k] for k in keys if k in snap[part]}
    if isinstance(out.get('fullTest'), dict) and isinstance(snap['fullTest'].get('runs'), list):
        out['fullTest']['runs'] = [
            {k: x[k] for k in ('kind', 'started', 'sha', 'time')}
            for x in snap['fullTest']['runs']
            if isinstance(x, dict) and x.get('kind') == 'release'
            and all(isinstance(x.get(k), str) and x[k] for k in ('started', 'sha', 'time'))
        ]
    if isinstance(snap.get('recordsNow'), dict):
        out['recordsNow'] = {k: snap['recordsNow'].get(k) for k in ('building', 'waitingCount')}
    if isinstance(snap.get('metrics'), dict):
        out['metrics'] = units_metrics(snap['metrics'])
    # pushedCards: Pulse counts the cards that wait in the open landing pull request by card and pr alone
    # (prCardsOf(), hooks/sources.ts): the rows of health.landingPr with no merged time, by its number or a card it
    # carried. Only those rows are kept, each cut to card and pr: a row also holds its whole landed line (about 35 KB),
    # and the list keeps every card of an open pull request and the pushes of others, which Pulse never draws, so a
    # project that merges at a release put megabytes of it in the feed and Pulse refused the feed as over its size cap.
    if isinstance(snap.get('pushedCards'), list):
        h = snap.get('health')
        lp = h.get('landingPr') if isinstance(h, dict) else None
        lp = lp if isinstance(lp, dict) and lp.get('merged') is None else {}
        n = lp.get('number')
        n = n if isinstance(n, int) and not isinstance(n, bool) else None
        carried = lp.get('carried') if isinstance(lp.get('carried'), list) else []
        out['pushedCards'] = [{'card': x.get('card'), 'pr': x.get('pr')} for x in snap['pushedCards']
                              if isinstance(x, dict) and ((n is not None and x.get('pr') == n) or x.get('card') in carried)]
    for k in ('declined', 'declinedRest'):
        if isinstance(snap.get(k), list):
            out[k] = [{f: x.get(f) for f in ('id', 'by', 'time')} for x in snap[k] if isinstance(x, dict) and x.get('by') == 'judge']
    return out


def units_doc(d):
    """d with each record's snapshot cut to the parts Pulse draws."""
    if not isinstance(d.get('records'), list):
        return d
    return dict(d, records=[dict(r, snap=units_snap(r.get('snap'))) if isinstance(r, dict) else r for r in d['records']])

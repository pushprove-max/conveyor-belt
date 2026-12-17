// SPDX-License-Identifier: Apache-2.0
// How many cards a batch of the self-heals list or a docs sweep files, for the batch sheet's button (parts/heals-page.js, which asks
// for it by name: DASH_APP.use). The page does not count them: it asks the build machine, `conveyor.sh heals batch|docs
// <area | -> --count <id>...` (healsbatch(), lib/heals.sh), which prints the number from the batch's own packing and
// waits, and files nothing. A count of a large batch takes the build machine many seconds, under the list's lock that a
// filing takes too, so the sheet asks it once for each set of ids kept: the answer is kept in the sheet (sh.count) by
// that set's key, the sorted ids. A redraw or a new snapshot with the same set asks nothing; at most one ask of a sheet
// is on its way, and none while the sheet's filing is. It also holds the Self-heals page's other rules that take data
// and return data: the harm button's label, the sheet a selection opens, the filing limit and an area's age parts.
(() => {
  'use strict';
  // The count for the sheet sh, which keeps the entry ids ids: a number, or null while it is asked, while a filing or an
  // ask of another set is on its way, or when the answer was no count (a refusal, no answer or other text: the set is
  // not asked again). filing: the sheet's filing is on its way. post: the page's POST; redraw: called when an ask ends,
  // so the sheet draws its count, or asks for the set it keeps now. No id kept is 0 cards, asked of no one: with no id
  // the command counts the whole area. More ids than the host takes (most()) are null, asked of no one: it refuses them.
  function countOf(sh, ids, filing, post, redraw) {
    if (!ids.length) return 0;
    if (ids.length > most()) return null;
    const key = ids.slice().sort().join(' '), c = sh.count || (sh.count = { key: null, n: null, flying: false });
    if (c.key === key) return c.n;
    if (c.flying || filing) return null;
    Object.assign(c, { key, n: null, flying: true });
    post('control', { action: 'heals', args: [sh.list === 'docs' ? 'docs' : 'batch', sh.area || '-', '--count', ...ids], repo: sh.repo })
      .then((res) => res.text().then((t) => (res.ok && /^[0-9]+$/.test(String(t).trim()) ? Number(String(t).trim()) : null)))
      .catch(() => null)
      .then((n) => { c.flying = false; c.n = n; redraw(); });
    return null;
  }
  // The label of the selection bar's harm button for the kinds of the checked rows: Queue N harm cards when each is a
  // Real bug (kind harm), else Move up to harm. plural: the page's count formatter (parts/heals-page.js). Plain data: no
  // row is drawn to choose it.
  const upLabel = (kinds, plural) => (kinds.length && kinds.every((k) => k === 'harm') ? `Queue ${plural(kinds.length, 'harm card', 'harm cards')}` : 'Move up to harm');
  // What a selection bar's sheet opens with, for the checked rows rs ({ key, e: { repo, area } }): one project (repos
  // is how many projects they are in; a bar with more than one files no card), the area with the most entries checked
  // (null for no area; the first of a tie, by order of rs) and every key checked, those of other areas too. Plain data,
  // used by the Self-heals bar (parts/heals-page.js) and the Docs bar (parts/heals-docs.js). No row: null.
  function sheetOf(rs) {
    if (!rs.length) return null;
    // Each area's count and first row, in one pass: a bar redraws with every row checked.
    const by = new Map();
    rs.forEach((r) => { const k = r.e.area || '', a = by.get(k); if (a) a.n += 1; else by.set(k, { n: 1, first: r }); });
    let top = null;
    by.forEach((a) => { if (!top || a.n > top.n) top = a; });
    top = top.first;
    return { repos: new Set(rs.map((r) => r.e.repo)).size, repo: top.e.repo, area: top.e.area || null, keys: rs.map((r) => r.key) };
  }
  // The most entry ids one filing of the batch sheet, or one count of it (countOf), may send: the host refuses more
  // (heals batch|docs, .claude/scripts/dashboard_server_control.py), read from the Board's one copy of the control's
  // limits (DASH_APP.healsMax, parts/heals-audit.js). overBy(n): how many of n kept entries are past it, 0 when none.
  const most = () => window.DASH_APP.healsMax.batch, overBy = (n) => Math.max(0, n - most());
  // An area card's age bar (ageBar(), parts/heals-page.js): the entries rs ({age, stays}, age in days or null) in three
  // parts by age, for days d, the days an entry stays unseen (a number, or null when not read). The parts end at whole
  // days, at least a day apart, and the last holds every older entry. Under 3 days, whole days would put the second end
  // at or past the day an entry leaves (healsexpiry(), conveyor/lib/heals.sh), so the parts end at thirds of the days, in
  // hours. ends: the two ends in unit ('day' or 'hour'; null with no days); unread: entries of no age, or all with no
  // days; stay: the Real bugs, which never expire and are in no part.
  function ageParts(rs, d) {
    const parts = [0, 0, 0], whole = d >= 3;
    const b1 = d ? (whole ? Math.floor(d / 3) : d / 3) : null, b2 = d ? (whole ? Math.max(b1 + 1, Math.floor((2 * d) / 3)) : (2 * d) / 3) : null;
    let unread = 0, stay = 0;
    rs.forEach((r) => { if (r.stays) stay += 1; else if (r.age === null || !d) unread += 1; else parts[r.age < b1 ? 0 : r.age < b2 ? 1 : 2] += 1; });
    const unit = !d ? null : whole ? 'day' : 'hour', ends = !d ? null : whole ? [b1, b2] : [Math.round(b1 * 24), Math.round(b2 * 24)];
    return { parts, unread, stay, unit, ends };
  }
  // Active Self-heals entry count of declined part data d: when the full heals list is loaded, counts live entries not
  // locally removed (gone, a Set of "repo:id" keys); otherwise reads the compact healsSummary via summaryCount (0 when
  // absent). Reads d.heals at most once so a getter sees one read per cache miss.
  function activeCount(d, gone, summaryCount) {
    if (!d || typeof d !== 'object') return 0;
    const hs = d.heals;
    if (Array.isArray(hs)) {
      let n = 0;
      for (const x of hs) {
        if (!x || typeof x !== 'object' || !Array.isArray(x.entries)) continue;
        for (const e of x.entries) if (e && (!gone || !gone.has(`${e.repo}:${e.id}`))) n += 1;
      }
      return n;
    }
    const s = typeof summaryCount === 'function' ? summaryCount(d) : null;
    return typeof s === 'number' ? s : 0;
  }
  const DROPPED_PAGE = 50;  // dropped entries drawn per page in the Self-heals Dropped entries list
  // The newest page of dropped entries to render: sorted newest drop first (entries with no dropped.time last, tied
  // timestamps ordered by repo then id), sliced to limit (defaulting to step, DROPPED_PAGE). Returns { items, total,
  // shown, remaining, next }: total is the full count for the toggle button; next is what the next Show more reveals.
  function droppedPage(gone, limit = DROPPED_PAGE, step = DROPPED_PAGE) {
    const all = Array.isArray(gone) ? gone.filter((e) => e && e.dropped) : [];
    const size = Number.isInteger(step) && step > 0 ? step : DROPPED_PAGE;
    const cap = Number.isInteger(limit) && limit > 0 ? limit : size;
    const sorted = all.sort((a, b) => String(b.dropped.time || '').localeCompare(String(a.dropped.time || ''))
      || String(a.repo || '').localeCompare(String(b.repo || ''))
      || String(a.id || '').localeCompare(String(b.id || '')));
    const items = sorted.slice(0, cap), total = sorted.length, shown = items.length, remaining = total - shown;
    return { items, total, shown, remaining, next: Math.min(size, remaining) };
  }
  // Whether a moved-up-to-harm entry has a stuck card (blocked or no record, with a dropped harm record that Queue
  // again can act on: again !== false).
  function isStuckHarm(e) {
    if (!e || !e.dropped || e.dropped.why !== 'harm' || e.again === false) return false;
    return e.dropped.state === 'blocked' || e.dropped.state === 'no record';
  }
  // Promoted Moved up to harm (30d) order: stuck cards (Queue again) first, then newest drop time, repo, id.
  function sortHarms(harms) {
    const all = Array.isArray(harms) ? harms.filter((e) => e && e.dropped) : [];
    return all.sort((a, b) => Number(isStuckHarm(b)) - Number(isStuckHarm(a))
      || String(b.dropped.time || '').localeCompare(String(a.dropped.time || ''))
      || String(a.repo || '').localeCompare(String(b.repo || ''))
      || String(a.id || '').localeCompare(String(b.id || '')));
  }
  // Filter dropped history entries by drop reason (all, harm, fixed, expired, dropped) and search query (finding,
  // card or issue).
  function filterDropped(gone, opts = {}) {
    const all = Array.isArray(gone) ? gone.filter((e) => e && e.dropped) : [];
    const why = typeof opts.why === 'string' && opts.why ? opts.why : 'all';
    const q = String(opts.q || '').trim().toLowerCase().replace(/^#/, '');
    return all.filter((e) => (why === 'all' || e.dropped.why === why)
      && (!q || [e.finding, e.card, e.issue ? String(e.issue) : ''].some((s) => String(s || '').toLowerCase().includes(q))));
  }
  // Split sorted area groups into Ready to batch (at or above threshold) and Below threshold.
  function splitAreas(areas, ready = 10) {
    const out = { ready: [], below: [] };
    (Array.isArray(areas) ? areas : []).forEach((a) => {
      if (a && Array.isArray(a.rs)) (a.rs.length >= ready ? out.ready : out.below).push(a);
    });
    return out;
  }
  window.DASH_APP.part('heals-cards', () => ({ countOf, upLabel, sheetOf, MOST: most(), overBy, ageParts, activeCount, DROPPED_PAGE, droppedPage, isStuckHarm, sortHarms, filterDropped, splitAreas }));
})();

// SPDX-License-Identifier: Apache-2.0
// How many cards a batch of the self-heals list files, for the batch sheet's button (parts/heals-page.js, which asks
// for it by name: DASH_APP.use). The page does not count them: it asks the build machine, `conveyor.sh heals batch
// <area | -> --count <id>...` (healsbatch(), lib/heals.sh), which prints the number from the batch's own packing and
// waits, and files nothing. A count of a large batch takes the build machine many seconds, under the list's lock that a
// filing takes too, so the sheet asks it once for each set of ids kept: the answer is kept in the sheet (sh.count) by
// that set's key, the sorted ids. A redraw or a new snapshot with the same set asks nothing; at most one ask of a sheet
// is on its way, and none while the sheet's filing is.
(() => {
  'use strict';
  // The count for the sheet sh, which keeps the entry ids ids: a number, or null while it is asked, while a filing or an
  // ask of another set is on its way, or when the answer was no count (a refusal, no answer or other text: the set is
  // not asked again). filing: the sheet's filing is on its way. post: the page's POST; redraw: called when an ask ends,
  // so the sheet draws its count, or asks for the set it keeps now. No id kept is 0 cards, asked of no one: with no id
  // the command counts the whole area.
  function countOf(sh, ids, filing, post, redraw) {
    if (!ids.length) return 0;
    const key = ids.slice().sort().join(' '), c = sh.count || (sh.count = { key: null, n: null, flying: false });
    if (c.key === key) return c.n;
    if (c.flying || filing) return null;
    Object.assign(c, { key, n: null, flying: true });
    post('control', { action: 'heals', args: ['batch', sh.area || '-', '--count', ...ids], repo: sh.repo })
      .then((res) => res.text().then((t) => (res.ok && /^[0-9]+$/.test(String(t).trim()) ? Number(String(t).trim()) : null)))
      .catch(() => null)
      .then((n) => { c.flying = false; c.n = n; redraw(); });
    return null;
  }
  // The label of the selection bar's harm button for the kinds of the checked rows: Queue N harm cards when each is a
  // Real bug (kind harm), else Move up to harm. Plain data: no row is drawn to choose it.
  const upLabel = (kinds) => (kinds.length && kinds.every((k) => k === 'harm') ? `Queue ${kinds.length} ${kinds.length === 1 ? 'harm card' : 'harm cards'}` : 'Move up to harm');
  // What a selection bar's sheet opens with, for the checked rows rs ({ key, e: { repo, area } }): one project (repos
  // is how many projects they are in; a bar with more than one files no card), the area with the most entries checked
  // (null for no area; the first of a tie, by order of rs) and every key checked, those of other areas too. Plain data,
  // used by the Self-heals bar (parts/heals-page.js) and the Docs bar (parts/heals-docs.js). No row: null.
  function sheetOf(rs) {
    if (!rs.length) return null;
    const by = new Map();
    rs.forEach((r) => { const k = r.e.area || ''; by.set(k, (by.get(k) || []).concat(r)); });
    const top = Array.from(by.values()).sort((x, y) => y.length - x.length)[0][0];
    return { repos: new Set(rs.map((r) => r.e.repo)).size, repo: top.e.repo, area: top.e.area || null, keys: rs.map((r) => r.key) };
  }
  // The most entry ids one filing of the batch sheet may send: the host refuses more (heals batch|docs,
  // .claude/scripts/dashboard_server_control.py). overBy(n): how many of n kept entries are past it, 0 when none.
  const MOST = 400, overBy = (n) => Math.max(0, n - MOST);
  window.DASH_APP.part('heals-cards', () => ({ countOf, upLabel, sheetOf, MOST, overBy }));
})();

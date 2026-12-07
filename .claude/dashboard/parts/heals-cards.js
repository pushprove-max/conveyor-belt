// SPDX-License-Identifier: Apache-2.0
// How many cards a batch of the self-heals list files, for the batch sheet's button (parts/heals-page.js, which asks
// for it by name: DASH_APP.use). The page does not count them: it asks the build machine, `conveyor.sh heals batch
// <area | -> --count <id>...` (healsbatch(), lib/heals.sh), which prints the number from the batch's own packing and
// waits, and files nothing. An answer is kept for its sheet, the snapshot it was asked in and the ids it was asked for:
// a change of the ids kept or a new snapshot (an entry's card may have landed, so the entry no longer waits) asks again,
// and an answer for an ask the sheet no longer has is dropped.
(() => {
  'use strict';
  const asked = new WeakMap(); // a sheet -> { at: the snapshot, ids: the ids asked for, n: their count, null until a count comes }
  // The count for the sheet sh, which keeps the entry ids ids in the snapshot at (its time, or null): a number, or null
  // while it is asked or when the answer was no count (a refusal, no answer or other text). While a new snapshot's ask
  // for the same ids is on its way, the last count stays. post: the page's POST; redraw: called when the answer
  // changes the count of the ask the sheet still has. No id kept is 0 cards, asked of no one: with no id the command
  // counts the whole area.
  function countOf(sh, ids, at, post, redraw) {
    if (!ids.length) return 0;
    const key = ids.join(' '), had = asked.get(sh);
    if (had && had.ids === key && had.at === at) return had.n;
    const c = { at, ids: key, n: had && had.ids === key ? had.n : null };
    asked.set(sh, c);
    post('control', { action: 'heals', args: ['batch', sh.area || '-', '--count', ...ids], repo: sh.repo })
      .then((res) => res.text().then((t) => (res.ok && /^[0-9]+$/.test(String(t).trim()) ? Number(String(t).trim()) : null)))
      .catch(() => null)
      .then((n) => { if (asked.get(sh) === c && c.n !== n) { c.n = n; redraw(); } });
    return c.n;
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

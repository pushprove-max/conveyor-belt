// SPDX-License-Identifier: Apache-2.0
// How many cards a batch of the self-heals list files, for the batch sheet's button (parts/heals-page.js, which asks
// for it by name: DASH_APP.use). The rule is healsgroups()'s (lib/heals.sh): the entries grouped by the file each
// finding names, the groups and the entries in each soonest to leave the list first, packed in that order into cards
// of at most MAX entries. A group that does not fit in the card being filled starts the next card; a group of more than
// MAX is cut into cards of MAX, its last part the card being filled.
// The file is the entry's file, which the snapshot gives (healssnap(), lib/snapshot.sh) by the engine's own fileof()
// (lib/areas.sh) with the pack's area map, so a root file the map names counts as the engine counts it. An entry with
// no file (null, missing or not a text) is in the group of no file, as in the engine.
(() => {
  'use strict';
  const MAX = 10;
  const fileOf = (e) => (typeof e.file === 'string' && e.file !== '' ? e.file : null);
  // healsexpiry()'s order: oldest seen, else time; an entry with neither last.
  const leave = (e) => { const t = Date.parse(e.seen || e.time); return Number.isFinite(t) ? t : Infinity; };
  // The cards of the entries es (the list's entries as the snapshot gives them): a list of lists of entries.
  function cardsOf(es) {
    const groups = new Map();
    es.forEach((e) => { const f = fileOf(e); if (!groups.has(f)) groups.set(f, []); groups.get(f).push(e); });
    // As jq's group_by: the groups by file (no file first), so groups that leave at once keep that order.
    const byFile = ([a], [b]) => (a === b ? 0 : a === null ? -1 : b === null ? 1 : a < b ? -1 : 1);
    const byLeave = (a, b) => leave(a) - leave(b) || 0;
    const gs = Array.from(groups).sort(byFile).map(([, g]) => g.slice().sort(byLeave)).sort((a, b) => byLeave(a[0], b[0]));
    return gs.reduce((cards, g) => {
      if (g.length > MAX) for (let i = 0; i < g.length; i += MAX) cards.push(g.slice(i, i + MAX));
      else if (cards.length && cards[cards.length - 1].length + g.length <= MAX) cards[cards.length - 1].push(...g);
      else cards.push(g.slice());
      return cards;
    }, []);
  }
  window.DASH_APP.part('heals-cards', () => ({ cardsOf }));
})();

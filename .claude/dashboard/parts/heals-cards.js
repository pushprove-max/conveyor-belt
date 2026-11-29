// SPDX-License-Identifier: Apache-2.0
// How many cards a batch of the self-heals list files, for the batch sheet's button (parts/heals-page.js, which asks
// for it by name: DASH_APP.use). The rule is healsgroups()'s (lib/heals.sh), step for step, so the count is the number
// the batch files:
// - Clusters: each file's entries with a line, by line (then soonest to leave), a run of entries each within 40 lines
//   of the one before as one cluster; the file's entries with no line, soonest to leave first, one more. A cluster of
//   more than MAX is cut in its order into parts of MAX.
// - Groups: a cluster of a source file with tests, soonest to leave first, takes the clusters of those test files
//   that no group took yet; then each other cluster is a group of its own. A group of more than MAX is cut between its
//   clusters, each cluster going to the first part it fits in.
// - Cards: a card takes the group soonest to leave whole, then, while one fits, the group whose files share the most
//   leading path segments with its first group's, the soonest to leave of those that share as many.
// The snapshot gives each entry the engine's own reading of it (healssnap(), lib/snapshot.sh; healspos(),
// lib/healspos.sh): file (null for none), line (null when the test map does not name the file or the finding gives
// no line in it) and tests (the test files the map maps the file to). A value of another type reads as none.
(() => {
  'use strict';
  const MAX = 10, NEAR = 40;
  const fileOf = (e) => (typeof e.file === 'string' && e.file !== '' ? e.file : null);
  const lineOf = (e) => (Number.isInteger(e.line) ? e.line : null);
  const testsOf = (e) => (Array.isArray(e.tests) ? e.tests.filter((t) => typeof t === 'string') : []);
  // healsexpiry()'s order: oldest seen, else time; an entry with neither last.
  const leave = (e) => { const t = Date.parse(e.seen || e.time); return Number.isFinite(t) ? t : Infinity; };
  const byLeave = (a, b) => leave(a) - leave(b) || 0;
  const first = (es) => Math.min(...es.map(leave));
  const byFirst = (a, b) => first(a.es) - first(b.es) || 0;
  // As jq's group_by: the files in order, no file first, so groups that leave at once keep that order.
  const byFile = ([a], [b]) => (a === b ? 0 : a === null ? -1 : b === null ? 1 : a < b ? -1 : 1);
  const segs = (a, b) => {
    if (a === null || b === null) return 0;
    const x = a.split('/'), y = b.split('/'), n = Math.min(x.length, y.length);
    let i = 0;
    while (i < n && x[i] === y[i]) i += 1;
    return i;
  };
  const near = (fs, gs) => Math.max(0, ...fs.flatMap((a) => gs.map((b) => segs(a, b))));
  const size = (us) => us.reduce((n, u) => n + u.es.length, 0);
  // The clusters of the entries es, each {f, ts, es}, soonest to leave first.
  function clusters(es) {
    const files = new Map();
    es.forEach((e) => { const f = fileOf(e); if (!files.has(f)) files.set(f, []); files.get(f).push(e); });
    const us = [];
    Array.from(files).sort(byFile).forEach(([f, fes]) => {
      const ks = [];
      fes.filter((e) => lineOf(e) !== null).sort((a, b) => lineOf(a) - lineOf(b) || byLeave(a, b)).forEach((e) => {
        const k = ks[ks.length - 1];
        if (k && lineOf(e) - lineOf(k[k.length - 1]) <= NEAR) k.push(e); else ks.push([e]);
      });
      const bare = fes.filter((e) => lineOf(e) === null).sort(byLeave);
      if (bare.length) ks.push(bare);
      ks.forEach((k) => { for (let i = 0; i < k.length; i += MAX) us.push({ f, ts: testsOf(k[0]), es: k.slice(i, i + MAX) }); });
    });
    return us.sort(byFirst);
  }
  // The groups of the clusters us, each cut into parts of at most MAX: a list of {fs, es}, soonest to leave first.
  function parts(us) {
    const taken = new Set(), out = [];
    const order = us.map((_, i) => i).sort((i, j) => (us[i].ts.length ? 0 : 1) - (us[j].ts.length ? 0 : 1));
    order.forEach((i) => {
      if (taken.has(i)) return;
      const js = us.map((_, j) => j).filter((j) => j !== i && !taken.has(j) && us[i].ts.includes(us[j].f));
      [i, ...js].forEach((j) => taken.add(j));
      const ps = [];
      [i, ...js].forEach((j) => { const p = ps.find((q) => size(q) + us[j].es.length <= MAX); if (p) p.push(us[j]); else ps.push([us[j]]); });
      ps.forEach((p) => out.push({ fs: p.map((u) => u.f), es: p.flatMap((u) => u.es) }));
    });
    return out.sort(byFirst);
  }
  // The cards of the entries es (the list's entries as the snapshot gives them): a list of lists of entries.
  function cardsOf(es) {
    let left = parts(clusters(es));
    const cards = [];
    while (left.length) {
      const [head, ...rest] = left, card = head.es.slice();
      left = rest;
      for (;;) {
        let best = -1, most = -1;
        left.forEach((p, k) => { if (card.length + p.es.length <= MAX && near(head.fs, p.fs) > most) { most = near(head.fs, p.fs); best = k; } });
        if (best < 0) break;
        card.push(...left[best].es);
        left = left.filter((_, k) => k !== best);
      }
      cards.push(card);
    }
    return cards;
  }
  window.DASH_APP.part('heals-cards', () => ({ cardsOf }));
})();

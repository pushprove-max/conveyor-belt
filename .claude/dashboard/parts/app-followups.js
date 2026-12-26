// SPDX-License-Identifier: Apache-2.0
// The pick place of a card and the open follow-ups of a snapshot, the one source of both for the Board and for /units:
// the Board loads this file before the other parts of app.js (DASH_APP.parts), and /units imports it
// (hooks/sources.ts). It sets DASH_FOLLOWUPS on the global object, as it uses nothing of the page.
(() => {
  'use strict';
  const objs = (l) => (Array.isArray(l) ? l.filter((x) => x && typeof x === 'object') : []);
  // A card's place in the control record's order (order: `control order`'s pins): the first place of its pins (its
  // id, its parent issue and that issue's umbrellas: the snapshot's queue.cards), else of its id; Infinity when none
  // is placed. Pick takes the placed cards first, lowest first, and the rest in record order (testpick(),
  // conveyor/lib/testaction.sh).
  function place(order, x) {
    const at = (p) => { const k = order.indexOf(p); return k < 0 ? Infinity : k; };
    return Math.min(...(Array.isArray(x.pins) && x.pins.length ? x.pins : [x.card]).map(at));
  }
  // The open follow-ups, each counted once, by its card id or its issue number. belt: of the cards on the belt (with or
  // without a GitHub issue), the follow-ups, but not one that landed and waits for its push. next: of the queued cards
  // with no GitHub issue (cards: the snapshot's queue.cards), those of cardKind followup that can start, in pick order
  // (order: the control record's order, place()); held: those of them the owner holds. issues: of the queued issues,
  // the follow-ups. A card, held or not, that a rule skips (rule), that waits on an open issue (waitsFor) or that waits
  // for a release is in none: pick passes it over (ready, which Queue forecast's readyCards() in
  // parts/rules-produce.js shares). A card on the belt that the
  // queue still lists counts on the belt only. A list that is not one is empty.
  const ready = (x) => !x.rule && !(Array.isArray(x.waitsFor) && x.waitsFor.length) && !x.release;
  // The queued cards with no GitHub issue (cards) that keep keeps and that can start (ready), in pick order (order).
  function inPick(cards, order, keep) {
    const o = Array.isArray(order) ? order : [];
    return objs(cards).filter((x) => keep(x) && ready(x)).map((x, i) => [x, place(o, x), i])
      .sort((a, b) => (a[1] === b[1] ? a[2] - b[2] : a[1] < b[1] ? -1 : 1)).map(([x]) => x);
  }
  function followups(lists) {
    const seen = new Set(), keys = (x) => [typeof x.card === 'string' && x.card ? `card:${x.card}` : null, Number.isInteger(x.issue) && x.issue > 0 ? `issue:${x.issue}` : null].filter(Boolean);
    const once = (x) => { const k = keys(x); if (!k.length || k.some((y) => seen.has(y))) return false; k.forEach((y) => seen.add(y)); return true; };
    const belt = objs(lists.belt).filter((x) => x.followup === true && x.landed !== true).filter(once);
    const cards = inPick(lists.cards, lists.order, (x) => x.cardKind === 'followup').filter(once);
    return { belt, next: cards.filter((x) => x.held !== true), held: cards.filter((x) => x.held === true), issues: objs(lists.queue).filter((x) => x.followup === true).filter(once) };
  }
  // The queued cards with no GitHub issue of every other kind (a slice of a split, a test fix) that pick takes: not
  // held and ready, in pick order, each card id once. A card the belt (lists.belt) holds is on the belt, not queued.
  function readyCards(lists) {
    const seen = new Set(objs(lists.belt).map((x) => x.card).filter((c) => typeof c === 'string' && c));
    return inPick(lists.cards, lists.order, (x) => x.cardKind !== 'followup' && x.held !== true)
      .filter((x) => typeof x.card === 'string' && x.card && !seen.has(x.card) && seen.add(x.card));
  }
  // The queued cards with no GitHub issue that pick takes next, of every kind (the follow-ups of followups()'s next and
  // the cards of readyCards()), as one list in pick order: pick takes them all from one queue, so a pinned card of any
  // kind comes before an unpinned follow-up. Each card id once. got: followups(lists).next and readyCards(lists) when
  // the caller has them already (the Board's Queue), so they are not built again.
  function nextCards(lists, got) {
    const both = got || { next: followups(lists).next, cards: readyCards(lists) };
    const take = new Set(both.next.concat(both.cards)), seen = new Set();
    return inPick(lists.cards, lists.order, (x) => take.has(x)).filter((x) => typeof x.card !== 'string' || (!seen.has(x.card) && !!seen.add(x.card)));
  }
  // Waiting issues and local edits have no pick position. Keep their pins in the forecast.
  function pickRows(issues, cards, reds, order, rank = (x) => x.pick) {
    // nextUp already ranked waiting issues. Keep each unpinned one before its next ranked issue.
    const anchors = new Map();
    let next = Infinity;
    for (let i = issues.length - 1; i >= 0; i -= 1) {
      const x = issues[i];
      if (Number.isInteger(rank(x))) next = rank(x);
      else if (!order.includes(x.issue)) anchors.set(x, next);
    }
    const position = (x) => {
      if (Number.isInteger(rank(x))) return rank(x);
      if (anchors.has(x)) return anchors.get(x);
      if (x.cardKind === 'red') return -1;
      if (x.issue === undefined) return place(order, x);
      const i = order.indexOf(x.issue);
      return i < 0 ? Infinity : i;
    };
    return [...reds, ...objs(cards).filter((x) => !x.held && ready(x)), ...issues].sort((a, b) => position(a) - position(b));
  }
  globalThis.DASH_FOLLOWUPS = { place, ready, inPick, followups, readyCards, nextCards, pickRows };
})();

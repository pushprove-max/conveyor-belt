// SPDX-License-Identifier: Apache-2.0
// The open follow-up cards on the Board: how many there are on the Queue head and in a split line of their own, and
// the queued cards with no GitHub issue under Queue: those that pick takes next, follow-ups and cards of every other
// kind (a slice of a split, a test fix) in one group in pick order, and the held follow-ups in a second group. Part of panels/board.js, which asks for it by name
// (DASH_APP.use) and gives it what it uses; boot.js loads it before the panels. On the belt's head counts its own
// (panels/belt.js).
(() => {
  'use strict';
  // What this part uses of panels/board.js, set when board.js asks for the part (DASH_APP.part, at the end).
  let S, issues, ctl, lanes, relength, shape, startOn, laneWait, selKey, selBox, selAll;
  const plural = (n, one, many) => `${n} ${n === 1 ? one : many}`;
  // The open follow-up cards of the Board part (followups() of parts/app-followups.js, which /units uses too): of the
  // cards on the belt (building and in review), of the part's cards in the control record's order, and of the issues
  // in Queue; as cards, the queued cards with no GitHub issue of every other kind that pick takes (readyCards()); and,
  // as soon, the follow-ups of next and those cards in one pick order (nextCards()).
  function followups() {
    const F = window.DASH_FOLLOWUPS, lists = { belt: issues(S.d.building).concat(issues(S.d.review)), cards: S.d.cards, order: (ctl() || {}).order, queue: lanes().queue };
    const f = F.followups(lists), cards = F.readyCards(lists);
    return Object.assign(f, { cards, soon: F.nextCards(lists, { next: f.next, cards }) });
  }
  const queued = (f) => f.next.length + f.held.length + f.issues.length;
  // The Queue head's chip: the queued follow-ups, cards and issues, and how many of them are held; null with none.
  function queueChip(f) {
    const n = queued(f);
    return n ? S.ctx.chip(`${plural(n, 'follow-up', 'follow-ups')}${f.held.length ? `, ${f.held.length} held` : ''}`, 'info') : null;
  }
  // The split line of the follow-ups, under the line of open issues (which counts the follow-up issues among its
  // queued ones, but no card with no GitHub issue); null with none.
  function split(f) {
    const all = f.belt.length + queued(f), h = S.ctx.h, count = S.ctx.text.count;
    if (!all) return null;
    const p = h('p', 'board-split');
    p.dataset.figure = 'followups';
    p.append(count(all, all === 1 ? 'follow-up card' : 'follow-up cards'), count(f.belt.length, 'on the belt', 'info'),
      count(f.next.length, 'queued'), count(f.held.length, 'held', 'warn'),
      ...(f.issues.length ? [count(f.issues.length, 'follow-up issues queued')] : []));
    return p;
  }
  // A queued card's row: its title, a follow-up's finding, filled as the Rules tab's card rows fill it
  // (cardRow, parts/rules-produce.js), then drawn as a finding when the Board ends its draw (ctx.textParts: the level
  // chip first, no [P1] or [E1] mark, the place at the end as code); then its kind, the project, the Follow-up chip
  // of a follow-up and, held, the Held chip, else the lanes its kind waits for (laneWait, parts/board-cards.js); and Start now (startOn, parts/board-cards.js), by its card id.
  function row(x, held) {
    const h = S.ctx.h, T = window.DASH_APP.text, li = h('li', 'row'), title = typeof x.title === 'string' && x.title ? x.title : 'untitled', sel = selKey(x);
    li.dataset.card = String(x.card);
    const t = T.fill(h('p', 'board-title'), title, S.d.repoUrl, new Set(T.pathsIn(title)), 'declined');
    const meta = h('p', 'row-meta');
    meta.append(S.ctx.issueLink({ name: typeof x.kind === 'string' && x.kind ? x.kind : x.card }), S.ctx.tag(S.d.repo), ...(x.cardKind === 'followup' ? [S.ctx.chip('Follow-up', 'info')] : []),
      ...(held ? [S.ctx.chip('Held', 'quiet')] : []), ...[held ? null : laneWait(x.cardKind)].filter(Boolean).map((t) => S.ctx.chip(t, 'quiet')));
    // While Select is on, its box in place of Start now (parts/board-select.js).
    li.append(...selBox(li, sel, String(x.card)), t, meta, ...[sel ? null : startOn(x)].filter(Boolean));
    return li;
  }
  // The two groups under Queue (the cards with no GitHub issue to build next, follow-ups and cards of every other kind
  // in one pick order as pick takes them; the held follow-up cards), each a numbered list in pick order of the cards the Board's filter keeps (shape, as
  // it keeps an issue: the card id in place of a number; a card has no area or label, so a filter by one hides it),
  // open until the owner closes it (kept as Held's groups are, S.groups); a group with no card shown is not drawn. Its
  // count is "N of M" when the filter hides some.
  const kept = (xs) => shape('queue', xs.map((x) => Object.assign({}, x, { issue: x.card })));
  function groups(f) {
    const h = S.ctx.h;
    return [['cards-next', 'Cards with no GitHub issue to build next', f.soon, false], ['followups-held', 'Held follow-up cards', f.held, true]].map(([k, words, all, held]) => [k, words, kept(all), held, all.length]).filter(([, , xs]) => xs.length).map(([k, words, xs, held, of]) => {
      const det = h('details', 'queue-group'), ol = h('ol', 'rows numbered'), key = k;
      det.dataset.group = key;
      det.open = S.groups.has(key) ? S.groups.get(key) : true;
      det.addEventListener('toggle', () => { S.groups.set(key, det.open); relength(); });
      ol.setAttribute('aria-label', words);
      ol.append(...xs.map((x) => row(x, held)));
      const sum = h('summary', null, `${words} (${xs.length === of ? of : `${xs.length} of ${of}`})`);
      selAll(sum, ol.children);
      det.append(sum, ol);
      return det;
    });
  }
  // Whether the Queue draws the pinned card id id (withPins(), panels/board.js): while a card with no GitHub issue in the
  // snapshot's queue (cards) has it as its id or as one of its pins, and the Board's filter keeps that card. The record
  // keeps the pin of a card that landed or started (adopted(), lib/control.sh), but pick takes only a queued card. A
  // snapshot with no list of cards (no queue record) has no queued card, so it draws no id. With all, the filter is not
  // asked: the id names a queued card.
  function pinLive(id, all) {
    const cs = S.d && S.d.cards;
    if (!Array.isArray(cs)) return false;
    const named = cs.filter((x) => x && typeof x === 'object' && (x.card === id || (Array.isArray(x.pins) && x.pins.includes(id))));
    return (all ? named : kept(named)).length > 0;
  }
  // The pinned card ids of the control record's order, each once in its first place, that pinLive() passes (all: as
  // pinLive's): the ids the Queue draws (withPins(), panels/board.js) and counts (pinCount).
  const pinIds = (all) => [...new Set(issues((ctl() || {}).order).filter((n) => typeof n === 'string'))].filter((n) => pinLive(n, all));
  // The Queue head's count of pinned card ids: shown, the ids the Queue draws (pinLive); all, the ids of queued cards.
  function pinCount() {
    return { shown: pinIds().length, all: pinIds(true).length };
  }
  window.DASH_APP.part('board-followups', function (shared) {
    ({ S, issues, ctl, lanes, relength, shape, startOn, laneWait, selKey, selBox, selAll } = shared);
    return { followups, queueChip, followSplit: split, followGroups: groups, pinLive, pinIds, pinCount };
  });
})();

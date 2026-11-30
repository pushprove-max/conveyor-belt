// SPDX-License-Identifier: Apache-2.0
// The open follow-up cards on the Board: how many there are on the Queue head and in a split line of their own, and
// the queued ones with no GitHub issue in two groups under Queue. Part of panels/board.js, which asks for it by name
// (DASH_APP.use) and gives it what it uses; boot.js loads it before the panels. On the belt's head counts its own
// (panels/belt.js).
(() => {
  'use strict';
  // What this part uses of panels/board.js, set when board.js asks for the part (DASH_APP.part, at the end).
  let S, issues, ctl, lanes, relength, shape;
  const plural = (n, one, many) => `${n} ${n === 1 ? one : many}`;
  // The open follow-up cards of the Board part, each counted once, by its card id or its issue number: belt, the cards
  // on the belt (building and in review, with followup: with or without a GitHub issue, but not one that landed and
  // waits for its push); next, the queued cards with no GitHub issue (the part's cards, cardKind followup) that can
  // start, and held, the held ones that could start once the owner releases them, in pick order; issues, the follow-up
  // issues in Queue. A card, held or not, that a rule skips (rule), that waits on an open issue (waitsFor) or that
  // waits for a release is in neither: pick passes it over (readyCards(), parts/rules-produce.js). A card on the belt that the queue still lists counts on the
  // belt only.
  function followups() {
    const seen = new Set(), keys = (x) => [typeof x.card === 'string' && x.card ? `card:${x.card}` : null, Number.isInteger(x.issue) && x.issue > 0 ? `issue:${x.issue}` : null].filter(Boolean);
    const once = (x) => { const k = keys(x); if (!k.length || k.some((y) => seen.has(y))) return false; k.forEach((y) => seen.add(y)); return true; };
    const obj = (x) => x && typeof x === 'object';
    const belt = issues(S.d.building).concat(issues(S.d.review)).filter((x) => obj(x) && x.followup === true && x.landed !== true).filter(once);
    const ready = (x) => !x.rule && !issues(x.waitsFor).length && !x.release;
    // Pick takes a card placed by the control record's order first (control.place, parts/app-pins.js).
    const order = issues((ctl() || {}).order), place = (x) => window.DASH_APP.control.place(order, x);
    const cards = issues(S.d.cards).filter((x) => obj(x) && x.cardKind === 'followup' && ready(x)).map((x, i) => [x, place(x), i]).sort((a, b) => (a[1] === b[1] ? a[2] - b[2] : a[1] < b[1] ? -1 : 1)).map(([x]) => x).filter(once);
    const queue = lanes().queue;
    return { belt, next: cards.filter((x) => x.held !== true), held: cards.filter((x) => x.held === true), issues: issues(queue).filter((x) => x.followup === true).filter(once) };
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
    const all = f.belt.length + queued(f), h = S.ctx.h;
    if (!all) return null;
    const p = h('p', 'board-split');
    p.dataset.figure = 'followups';
    p.append(h('span', 'board-value', plural(all, 'follow-up card', 'follow-up cards')), h('span', null, `${f.belt.length} on the belt`),
      h('span', null, `${f.next.length} queued`), h('span', null, `${f.held.length} held`),
      ...(f.issues.length ? [h('span', null, `${f.issues.length} follow-up issues queued`)] : []));
    return p;
  }
  // A queued follow-up card's row: its title, which is its finding, filled as the Rules tab's card rows fill it
  // (cardRow, parts/rules-produce.js), then drawn as a finding when the Board ends its draw (ctx.textParts: the level
  // chip first, no [P1] or [E1] mark, the place at the end as code); then its kind, the project, the Follow-up chip
  // and, held, the Held chip.
  function row(x, held) {
    const h = S.ctx.h, T = window.DASH_APP.text, li = h('li', 'row'), title = typeof x.title === 'string' && x.title ? x.title : 'untitled';
    li.dataset.card = String(x.card);
    const t = T.fill(h('p', 'board-title'), title, S.d.repoUrl, new Set(T.pathsIn(title)), 'declined');
    const meta = h('p', 'row-meta');
    meta.append(S.ctx.issueLink({ name: typeof x.kind === 'string' && x.kind ? x.kind : x.card }), S.ctx.tag(S.d.repo), S.ctx.chip('Follow-up', 'info'),
      ...(held ? [S.ctx.chip('Held', 'quiet')] : []));
    li.append(t, meta);
    return li;
  }
  // The two groups under Queue, each a numbered list in pick order of the cards the Board's filter keeps (shape, as
  // it keeps an issue: the card id in place of a number; a card has no area or label, so a filter by one hides it),
  // open until the owner closes it (kept as Held's groups are, S.groups); a group with no card shown is not drawn. Its
  // count is "N of M" when the filter hides some.
  function groups(f) {
    const h = S.ctx.h;
    const kept = (xs) => shape('queue', xs.map((x) => Object.assign({}, x, { issue: x.card })));
    return [['next', 'Follow-up cards to build next', f.next, false], ['held', 'Held follow-up cards', f.held, true]].map(([k, words, all, held]) => [k, words, kept(all), held, all.length]).filter(([, , xs]) => xs.length).map(([k, words, xs, held, of]) => {
      const det = h('details', 'queue-group'), ol = h('ol', 'rows numbered'), key = `followups-${k}`;
      det.dataset.group = key;
      det.open = S.groups.has(key) ? S.groups.get(key) : true;
      det.addEventListener('toggle', () => { S.groups.set(key, det.open); relength(); });
      ol.setAttribute('aria-label', words);
      ol.append(...xs.map((x) => row(x, held)));
      det.append(h('summary', null, `${words} (${xs.length === of ? of : `${xs.length} of ${of}`})`), ol);
      return det;
    });
  }
  window.DASH_APP.part('board-followups', function (shared) {
    ({ S, issues, ctl, lanes, relength, shape } = shared);
    return { followups, queueChip, followSplit: split, followGroups: groups };
  });
})();

// SPDX-License-Identifier: Apache-2.0
// Umbrellas view rows: open parent issues with GitHub sub-issues (open.umbrellas) and open issues whose split has
// parts as cards with no GitHub issue (open.held[].sliceCards). Pure helpers take data and return data; parents()
// draws the rows for parts/board-push.js.
(() => {
  'use strict';
  const asList = (xs) => (Array.isArray(xs) ? xs : []);
  const sliceCardsOf = (h) => asList(h && h.sliceCards).filter((c) => c && typeof c.card === 'string' && c.card);

  // State, step, title, and live card of one sliceCards entry (s: {card, state, now?, title?}).
  function sliceCardState(s, raw, cards, beltState) {
    const ref = typeof s.now === 'string' && s.now ? s.now : s.card;
    const ids = [ref, s.card];
    const of = (k, keep = () => true) => asList(raw && raw[k]).find((x) => x && ids.includes(x.card) && keep(x)) || null;
    const titleOf = (c) => (c && typeof c.title === 'string' && c.title ? c.title : s.title);
    const belt = beltState(of);
    if (belt && belt.card?.landed !== true) return { ...belt, ref, title: titleOf(belt.card), isCard: true };
    let c;
    if ((c = of('needs', (x) => !x.waiting))) return { ref, state: 'blocked', card: c, col: 'needs', title: titleOf(c), isCard: true };
    if ((c = of('landed'))) return { ref, state: 'landed', card: c, col: 'landed', title: titleOf(c), isCard: true };
    if (s.state === 'landed' || s.state === 'ended') return { ref, state: s.state, title: titleOf(belt?.card), isCard: true };
    if (belt) return { ref, state: 'landed', title: titleOf(belt.card), isCard: true };
    if ((c = of('needs'))) return { ref, state: 'waiting', card: c, col: 'needs', title: titleOf(c), isCard: true };
    const queued = asList(cards).find((x) => x && (ids.includes(x.card) || asList(x.pins).some((id) => ids.includes(id))));
    if (queued) {
      return { ref: queued.card || ref, state: queued.held === true ? 'held' : 'waiting', card: queued,
        col: queued.held === true ? 'held' : 'queue', title: titleOf(queued), isCard: true };
    }
    return { ref, state: s.state === 'shut' ? 'shut' : 'waiting', title: s.title, isCard: true };
  }

  // Umbrella rows for the Umbrellas view: GitHub sub-issue parents first, then deduplicated split-into-cards issues.
  function umbrellaRows(open, raw, cards, deps) {
    const { num, partsDone, umbrellaPart, beltState } = deps;
    const seen = new Set(), rows = [];
    for (const u of asList(open && open.umbrellas)) {
      if (!u || num(u.issue) === null) continue;
      seen.add(u.issue);
      const refs = asList(u.parts).filter((r) => typeof r === 'string'), closed = asList(u.closed);
      const counts = partsDone(u, refs, closed);
      const parts = refs.map((ref) => umbrellaPart(ref, closed, raw, asList(u.built)));
      rows.push({ kind: 'github', u, closed, parts, ...counts });
    }
    for (const h of asList(open && open.held)) {
      if (!h || num(h.issue) === null || seen.has(h.issue)) continue;
      const sc = sliceCardsOf(h);
      if (!sc.length) continue;
      seen.add(h.issue);
      const parts = sc.map((s) => sliceCardState(s, raw, cards, beltState));
      const done = parts.filter((p) => p.state === 'landed' || p.state === 'ended').length, all = parts.length;
      rows.push({ kind: 'cards', u: { ...h, notClosed: 0 }, closed: [], parts, done, all, text: `${done} of ${all} done` });
    }
    return rows;
  }

  function parents(deps) {
    const { S, SHARED, num, unshaped, drawerButton, partChip, cardLink, partsDone, umbrellaPart, beltState } = deps;
    const h = S.ctx.h, box = h('div', 'board-parents'), raw = unshaped(), groups = [];
    const list = umbrellaRows(S.d.open, raw, S.d.cards, { num, partsDone, umbrellaPart, beltState });
    list.forEach(({ kind, u, closed, parts, done, all, text }) => {
      const det = h('details', 'board-parent');
      det.dataset.issue = String(u.issue);
      det.open = S.partsOpen.has(u.issue);
      det.addEventListener('toggle', () => { if (det.open) S.partsOpen.add(u.issue); else S.partsOpen.delete(u.issue); });
      const sum = h('summary', 'board-parent-head');
      const now = parts.filter((p) => p.state === 'building');
      const blocked = parts.filter((p) => p.state === 'blocked').length;
      const bar = window.DASH_APP.use('metrics-spark').segbar(S.ctx, [
        ['fill-landed', done, `${done} done`],
        ['parent-building', now.length, `${now.length} building`],
        ['parent-blocked', blocked, `${blocked} blocked`],
        ['parent-other', all - done - now.length - blocked, 'Other parts'],
      ], `${done} of ${all} parts done, ${now.length} building, ${blocked} blocked`);
      bar.classList.add('board-parent-bar');
      sum.append(S.ctx.issueLink(u), h('span', 'board-parent-title', u.title || 'untitled'));
      if (now.length) sum.append(S.ctx.chip(now.map((p) => `${p.ref} ${p.step}`).join(', '), 'info'));
      sum.append(h('span', 'board-parent-done', text), bar);
      const ul = h('ul', 'board-parent-parts');
      ul.append(...parts.map((p) => {
        const li = h('li', 'board-part');
        li.dataset.part = p.ref; li.dataset.state = p.state;
        const title = p.card ? p.card.title || p.title : p.title;
        if (p.isCard) {
          li.append(SHARED.partPick(p.ref), S.ctx.text.named('card', p.ref));
          if (title) {
            const T = window.DASH_APP.text;
            li.append(T.fill(h('span', 'board-part-title'), title, S.d.repoUrl, new Set(T.pathsIn(title)), 'declined'));
          }
          li.append(partChip(p));
          if (p.card?.dependsOn?.length && (p.col === 'held' || p.col === 'queue')) {
            SHARED.depList(li, { ...p.card, issue: p.ref });
          }
          const b = drawerButton(p);
          if (b) li.append(b);
          return li;
        }
        li.append(SHARED.partPick(p.ref), h('span', 'issue', p.ref));
        if (title) li.append(h('span', 'board-part-title', title));
        li.append(partChip(p));
        if (kind === 'github' && p.state === 'landed' && !closed.includes(p.ref)) li.append(S.ctx.chip('Not closed yet', 'warn'));
        if (p.card && num(p.card.issue) !== null && (p.col === 'held' || p.col === 'queue')) li.append(cardLink(p.card.issue, p.col));
        // A part being built, blocked or landed opens its card in a drawer (parts/board-drawers.js), on a page with drawers.
        else { const b = drawerButton(p); if (b) li.append(b); }
        return li;
      }));
      det.append(sum, ul);
      groups.push({ det, u, children: parts });
      box.append(det);
    });
    SHARED.partTools(box, groups);
    return box;
  }

  window.DASH_APP.part('board-umbrellas', () => ({ sliceCardsOf, sliceCardState, umbrellaRows, parents }));
})();

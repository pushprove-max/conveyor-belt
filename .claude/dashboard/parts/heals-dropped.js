// SPDX-License-Identifier: Apache-2.0
// The Self-heals tab's Dropped & Harm subribbon pane (parts/heals-page.js asks for it by name, DASH_APP.use):
// promotes Moved up to harm (30d) with stuck harm cards (blocked or no record, Queue again) first, above a
// searchable, reason-filterable, paginated dropped history list. Renders lazily only when the Dropped & Harm view
// is active, keeping row nodes and armed Queue again buttons in place across live refreshes.
(() => {
  'use strict';
  const REASONS = [['all', 'All'], ['harm', 'Moved up to harm'], ['fixed', 'Fixed on main'], ['expired', 'Expired'], ['dropped', 'Dropped by you']];
  let S, h, patch, cards, harmsOf, keyOf, levelOf, copyRef, text, placeOf, fromOf, titleOf, said, notesOf, send, chk, fix, NOT_READ;
  // A dropped entry's key: its entry and its drop (never an entry key alone, so it is never a list row's key).
  const goneKey = (e) => `${keyOf(e)}|${e.dropped.time}`;
  // A dropped entry, in Dropped & Harm and Fix comments rows: its title, where and why it left, and its notes.
  let stuckOnly = false;
  function goneEl(e, view) {
    const li = h('li', e.dropped.why === 'harm' ? 'sh-harm' : null), meta = h('p', 'sh-row-meta'), WHY = { expired: 'expired', dropped: 'dropped by you', harm: 'moved up to harm', fixed: 'fixed on main' };
    if (view === 'harm') li.classList.add('vfy-card', `sev-${levelOf(e) || 'info'}`);
    li.dataset.key = goneKey(e);  // the row of a drop, kept through a refresh
    // Why it left is a chip (moved up to harm red, fixed on main green), then filed: the card it was filed as (harm), or
    // the landed card that fixed it (fixed), an issue's link or a card's chip.
    const why = h('span', 'sh-gone-why'), f = e.dropped.filed, T = S.ctx.text;
    why.append(S.ctx.chip(WHY[e.dropped.why] || e.dropped.why, { harm: 'bad', fixed: 'ok' }[e.dropped.why]));
    if (f) why.append(` ${e.dropped.why === 'fixed' ? 'by' : 'as'} `, typeof f === 'number' ? T.named('issue', `#${f}`, e.repoUrl ? `${e.repoUrl}/issues/${f}` : undefined) : T.named('card', String(f)));
    // A move up to harm's card state (healsended(), the snapshot's state on the mark; none from an older engine): a
    // badge, bad when the card did not land and nothing runs it; Queue again (heals harm --again) only from a dropped harm record.
    const st = e.dropped.why === 'harm' && typeof e.dropped.state === 'string' ? e.dropped.state : null, bad = st === 'blocked' || st === 'no record', stuck = cards.isStuckHarm(e);
    if (st) why.append(' ', S.ctx.chip(st, bad ? 'bad' : 'quiet'));
    meta.append(h('code', 'sh-at', placeOf(text(e)) || `file ${NOT_READ}`), h('span', 'sh-from', `from ${fromOf(e)}`), why, S.ctx.since(e.dropped.time, ' ago'));
    if (view === 'history') meta.append(copyRef(placeOf(text(e)), titleOf(e)));
    if (stuck) { const b = h('button', 'btn', 'Queue again'); b.type = 'button'; b.dataset.act = 'harm-again'; b.dataset.key = 'harm-again'; b.disabled = S.busy; meta.append(' ', S.ctx.twice(b, 'spend', 'Click again to queue its card', () => send([{ e, key: goneKey(e) }], 'again'))); }
    li.append(said(h('span', 'sh-row-title'), titleOf(e), e), meta, ...chk.gone(e, meta), ...fix.gone(e, meta), ...notesOf(e));
    return li;
  }

  function build(pane) {
    const harmSec = h('section', 'sh-harm-section'), harmHead = h('div', 'sh-section-head');
    const harmCount = h('span', 'sh-section-count'), harmStuck = h('span', 'sh-harm-stuck');
    const toggle = h('button', 'sh-chip', 'Stuck only');
    toggle.type = 'button';
    toggle.onclick = () => { stuckOnly = !stuckOnly; draw(S.m, true); };
    harmHead.append(h('h3', 'sh-sub', 'Moved up to harm (30d)'), harmCount, harmStuck, toggle);
    const harmList = h('ul', 'sh-dropped sh-harm-list'), harmNone = h('p', 'sh-none');
    harmSec.append(harmHead, harmNone, harmList);

    const histSec = h('section', 'sh-dropped-section'), histHead = h('div', 'sh-section-head');
    const histCount = h('span', 'sh-section-count');
    histHead.append(h('h3', 'sh-sub', 'Dropped history'), histCount);
    const tools = h('div', 'sh-tools sh-dropped-tools'), q = h('input', 'sh-search sh-dropped-search'), chips = h('div', 'sh-chips sh-dropped-chips');
    q.type = 'search'; q.value = S.dropQ; q.placeholder = 'Search dropped finding, file or card';
    q.dataset.focus = 'dropped-search';
    q.setAttribute('aria-label', 'Search dropped entries by finding, file or card');
    const search = () => { S.dropQ = q.value; S.dropLimit = null; draw(S.m, true); S.ctx.textParts(pane); };
    q.addEventListener('input', search);
    chips.setAttribute('role', 'group'); chips.setAttribute('aria-label', 'Filter dropped entries by reason');
    const reset = h('button', 'btn btn-quiet', 'Reset filters');
    reset.type = 'button';
    reset.onclick = () => {
      S.dropWhy = 'all';
      q.value = '';
      search();
      S.ctx.focusInto(q);
    };
    tools.append(q, chips, reset);

    const listEl = h('ul', 'sh-dropped sh-dropped-list'), noneEl = h('p', 'sh-none');
    const more = h('div', 'sh-dropped-more'), moreCount = h('span', 'sh-dropped-count'), moreBtn = h('button', 'btn btn-quiet sh-dropped-more-btn');
    moreBtn.type = 'button'; moreBtn.dataset.act = 'dropped-more'; moreBtn.dataset.focus = 'dropped-more';
    moreBtn.addEventListener('click', () => {
      const had = document.activeElement === moreBtn;
      S.dropLimit = (S.dropLimit || cards.DROPPED_PAGE) + cards.DROPPED_PAGE;
      draw(S.m, true);
      S.ctx.textParts(pane);
      if (had && moreBtn.hidden) { moreCount.tabIndex = -1; S.ctx.focusQuiet(moreCount); }
    });
    more.append(moreCount, moreBtn);
    histSec.append(histHead, tools, noneEl, listEl, more);
    pane.replaceChildren(harmSec, histSec);
    return { toggle, reset, harmCount, harmStuck, harmNone, harmList, histCount, q, chips, noneEl, listEl, more, moreCount, moreBtn };
  }

  function drawChips(chips, gone) {
    const by = new Map();
    gone.forEach((e) => { if (e && e.dropped && e.dropped.why) by.set(e.dropped.why, (by.get(e.dropped.why) || 0) + 1); });
    S.ctx.list(chips, REASONS, ([k]) => k, ([k, label]) => {
      const b = h('button', `sh-chip sh-drop-${k}`);
      b.type = 'button'; b.dataset.why = k; b.dataset.focus = `dropped-why:${k}`;
      b.append(`${label} `, h('span', 'sh-chip-n'));
      b.addEventListener('click', () => { S.dropWhy = k; S.dropLimit = null; draw(S.m, true); S.ctx.textParts(S.parts.panes.dropped); });
      return b;
    }, (b, [k]) => {
      S.ctx.setAttr(b, 'aria-pressed', String(S.dropWhy === k));
      S.ctx.setText(b.lastChild, String(k === 'all' ? gone.length : by.get(k) || 0));
    });
  }

  function drawMore(ui, page, omitted, truncated) {
    const paged = page.total > cards.DROPPED_PAGE;
    ui.more.hidden = !paged && !truncated;
    if (paged) {
      const done = page.remaining <= 0;
      const tail = truncated ? ` loaded (${omitted} not loaded)` : '';
      S.ctx.setText(ui.moreCount, done ? `Showing all ${page.total}${tail}` : `Showing ${page.shown} of ${page.total}${tail}`);
      if (ui.moreBtn.hidden !== done) ui.moreBtn.hidden = done;
      if (!done) S.ctx.setText(ui.moreBtn, `Show ${page.next} more`);
    } else if (truncated) {
      S.ctx.setText(ui.moreCount, `${omitted} not loaded`);
      if (!ui.moreBtn.hidden) ui.moreBtn.hidden = true;
    }
  }

  function draw(m, active) {
    const gone = m.dropped;
    if (!gone.length) S.dropLimit = null;
    if (!active) return;
    const ctx = S.ctx, pane = S.parts.panes.dropped;
    if (!S.parts.droppedUi || !pane.contains(S.parts.droppedUi.harmList)) S.parts.droppedUi = build(pane);
    const ui = S.parts.droppedUi;

    // 1. Promoted Moved up to harm (30d): stuck harm cards (blocked / no record) surfaced first.
    const all = cards.sortHarms(harmsOf(m)), blocked = all.filter(cards.isStuckHarm);
    const harms = stuckOnly ? blocked : all, stuck = blocked.length;
    ctx.setAttr(ui.toggle, 'aria-pressed', String(stuckOnly));
    ctx.setText(ui.harmNone, stuckOnly ? 'No stuck harm cards.' : 'No active entry moved up to harm in the last 30 days.');
    ui.reset.hidden = !S.dropQ && S.dropWhy === 'all';
    ctx.setText(ui.harmCount, String(harms.length));
    patch(ui.harmStuck, stuck ? [ctx.chip(`${stuck} stuck`, 'bad')] : []);
    ui.harmNone.hidden = harms.length > 0;
    ui.harmList.hidden = harms.length === 0;
    if (harms.length) patch(ui.harmList, harms.map((e) => goneEl(e, 'harm')));
    else if (ui.harmList.childNodes.length) ui.harmList.replaceChildren();

    // 2. Filterable, paginated dropped history.
    const total = m.lists.reduce((n, r) => n + window.CT_SHELL.droppedCount(r), 0);
    const truncated = total > gone.length, omitted = total - gone.length;
    ctx.setText(ui.histCount, truncated ? `${total} (${gone.length} loaded)` : String(total));
    if (ui.q.value !== S.dropQ) ui.q.value = S.dropQ;
    drawChips(ui.chips, gone);
    const filtered = cards.filterDropped(gone, { q: S.dropQ, why: S.dropWhy });
    const page = cards.droppedPage(filtered, S.dropLimit);
    ui.noneEl.hidden = page.total > 0;
    if (page.total === 0) ctx.setText(ui.noneEl, gone.length ? 'No dropped entry matches this search or reason.' : truncated ? 'Dropped entries not loaded.' : 'No dropped entry yet.');
    ui.listEl.hidden = page.total === 0;
    if (page.total > 0) patch(ui.listEl, page.items.map((e) => goneEl(e, 'history')));
    else if (ui.listEl.childNodes.length) ui.listEl.replaceChildren();
    drawMore(ui, page, omitted, truncated);
  }

  window.DASH_APP.part('heals-dropped', (shared) => {
    ({ S, h, patch, cards, harmsOf, keyOf, levelOf, copyRef, text, placeOf, fromOf, titleOf, said, notesOf, send, chk, fix, NOT_READ } = shared);
    return { draw, goneEl };
  });
})();

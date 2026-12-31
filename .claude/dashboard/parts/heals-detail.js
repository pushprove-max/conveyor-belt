// SPDX-License-Identifier: Apache-2.0
// The Self-heals tab's entry detail panel and stacked narrow-viewport detail drawer (parts/heals-page.js asks for it
// by name, DASH_APP.use, with what it shares). Opens inline beside the list in wide viewports, or as a modal drawer
// over the list on explicit row click when .sh-split is single-column (viewport <= 900px or narrowed .main-col <= 820px),
// updating in place on passive refreshes and restoring focus and list scroll on close.
(() => {
  'use strict';
  const STACK_MAX = 900, SPLIT_MAX = 820;
  let S, h, OV, liveCtl, holdScroll, redo, pTag, kindPill, leavesIn, said, fromOf, placeOf, proofOf, fixOf, copyRef, leavesStep, areaOf, byLeft, openSheet, send, chk, fix, NAMES, SOON, NOT_READ;
  let detailDrawer = null, detailKey = null, restoreScroll = null, resizeWired = false, splitObs = null, resizeQueued = false;
  const detailShown = () => Boolean(detailDrawer && OV() && OV().shows(detailDrawer));
  function isStacked() {
    if (typeof window.matchMedia === 'function' && window.matchMedia(`(max-width: ${STACK_MAX}px)`).matches) return true;
    const w = S.parts ? S.parts.split.getBoundingClientRect().width : 0;
    return w > 0 && w <= SPLIT_MAX;
  }
  function putBackScroll() {
    const fn = restoreScroll;
    restoreScroll = null;
    if (fn) fn();
  }
  function closeDetail(back = true) {
    S.detailOpen = false;
    const fn = restoreScroll;
    restoreScroll = null;
    if (detailShown()) OV().close(back, true);
    if (fn) fn();
  }
  function detailOpener() {
    const opens = Array.from(S.parts.rows.querySelectorAll('button.sh-open'));
    const same = detailKey && opens.find((b) => b.dataset.focus === `open:${detailKey}`);
    if (liveCtl(same)) return same;
    const any = opens.find(liveCtl);
    if (any) return any;
    const live = Array.from(S.el.querySelectorAll('button, a[href]')).find(liveCtl);
    if (live) return live;
    const tab = document.querySelector('#subribbon [role="tab"][aria-selected="true"]');
    return liveCtl(tab) ? tab : null;
  }
  function unwatchSplit() {
    if (splitObs && typeof splitObs.disconnect === 'function') splitObs.disconnect();
    splitObs = null;
  }
  function watchSplit(split) {
    unwatchSplit();
    if (typeof window.ResizeObserver !== 'function') return;
    splitObs = new window.ResizeObserver(onSplitResize);
    splitObs.observe(split);
  }
  function onSplitResize() {
    if (resizeQueued) return;
    resizeQueued = true;
    const run = () => { resizeQueued = false; onResize(); };
    if (typeof window.requestAnimationFrame === 'function') window.requestAnimationFrame(run);
    else run();
  }
  function onResize() {
    if (!S.m || !S.parts || !S.el || !S.el.contains(S.parts.root)) return;
    if (S.parts.panes.entries.hidden || S.el.closest('[data-ct-off], [hidden]')) return;
    if (isStacked()) return;
    const was = S.detailOpen || detailShown();
    if (was || (S.sel && S.parts.detail.dataset.sig !== S.sel)) drawDetail(S.m.es.find((x) => x.key === S.sel) || null);
  }
  function wireResize() {
    if (resizeWired) return;
    resizeWired = true;
    const heightOnly = window.DASH_APP.heightOnlyWatch();
    window.addEventListener('resize', () => { if (!heightOnly()) onResize(); });
  }
  function detailDrawerEl() {
    if (detailDrawer) return detailDrawer;
    const d = h('div', 'drawer sh-detail-drawer'), head = h('header', 'sheet-head'), title = h('h2', null, 'Entry detail'), back = h('button', 'btn btn-quiet', 'Back to list');
    const body = h('div', 'sheet-body sh-detail');
    d.hidden = true;
    d.setAttribute('role', 'dialog'); d.setAttribute('aria-modal', 'true');
    title.id = 'sh-detail-drawer-title';
    d.setAttribute('aria-labelledby', title.id);
    back.type = 'button'; back.dataset.act = 'detail-close';
    back.addEventListener('click', () => closeDetail(true));
    head.append(title, back);
    body.setAttribute('aria-label', 'The entry picked');
    d.append(head, body);
    document.getElementById('overlay-bg').addEventListener('click', (e) => { if (e.target === e.currentTarget && !d.hidden) closeDetail(true); });
    new window.MutationObserver(() => {
      if (!d.hidden) return;
      S.detailOpen = false;
      putBackScroll();
    }).observe(d, { attributes: true, attributeFilter: ['hidden'] });
    detailDrawer = d;
    return d;
  }
  // The judge's reason: for a Real bug it says why it is harm, or why it got no follow-up card, not why it self-heals.
  function whyEl(e) {
    const why = h('div', 'sh-why');
    why.append(h('p', 'sh-label', 'The judge\'s reason'), said(h('p', null), e.why || 'The judge gave no reason.', e));
    return why;
  }
  function detailEl(r) {
    if (!r) return [h('p', 'sh-detail-none', 'Pick an entry to see the judge\'s reason, its proof and its history.')];
    const ctx = S.ctx, e = r.e, out = [], top = h('div', 'sh-detail-top');
    top.append(pTag(r.level), kindPill(r.kind), h('span', `sh-leaves${r.left !== null && r.left <= SOON ? ' is-soon' : ''}`, leavesIn(r)), copyRef(r.place, r.title));
    out.push(top, said(h('h4', 'sh-detail-title'), r.title, e));
    const dl = h('dl', 'sh-facts'), fact = (k, ...v) => { dl.append(h('dt', null, k)); const dd = h('dd', null); dd.append(...v); dl.append(dd); };
    fact('Area', e.area || 'No area');
    // A card with no GitHub issue has no issue to link: its card is named.
    const found = e.issue ? ctx.issueLink(e) : h('span', null);
    found.textContent = `${fromOf(e)} review`;
    fact('Found in', found);
    fact('File', r.place ? window.DASH_APP.text.codeEl(e.repoUrl, r.place, new Set(), 'sh-file').el : `file ${NOT_READ}`);
    fact('Seen again', r.seen ? `${r.seen}×, last ` : 'not seen again yet', ...(r.seen && e.seen ? [ctx.since(e.seen, ' ago')] : []));
    out.push(dl);
    const proof = proofOf(e), suggested = fixOf(e);
    out.push(h('p', 'sh-label', 'Proof'), said(h('div', 'sh-proof'), proof || `Proof ${NOT_READ}`, e));
    if (suggested) out.push(h('p', 'sh-label', 'Suggested Fix'), said(h('div', 'sh-proof sh-suggested'), suggested, e));
    out.push(whyEl(e), ...chk.detailEls(r), ...fix.detailEls(r));  // Last check and Last fix run, keyed as the guard below
    if (r.kind === 'guarded') {
      // Keyed: a refresh that puts it in or takes it out does not move the parts after it (patch() matches the others by
      // their place), so the actions are kept, with the focus and an armed button.
      const g = placeOf(e.why), box = h('div', 'sh-guard');
      box.dataset.key = 'guard';
      box.append(h('p', 'sh-label', 'Guarded by'), g ? window.DASH_APP.text.codeEl(e.repoUrl, g, new Set(), 'sh-file').el : h('span', null, `the guard is ${NOT_READ}`));
      out.push(box);
    }
    const hist = h('ol', 'sh-history'), step = (s, t) => { const li = h('li', null, s); if (t) li.append(' ', ctx.since(t, ' ago')); hist.append(li); };
    step(`Found in the review of ${fromOf(e)}`, e.time);
    step(`Judged ${r.kind ? NAMES[r.kind].toLowerCase() : e.effect || 'self-heals'}`);
    step(r.seen ? `Seen again ${r.seen}×, last` : 'Not seen again yet', r.seen ? e.seen : null);
    step(leavesStep(r));
    const acts = h('div', 'sh-acts'), add = h('button', 'btn btn-quiet', `Add to the ${areaOf(e.area).name} batch`);
    const up = h('button', 'btn btn-primary', r.kind === 'harm' ? 'Queue harm card' : 'Move up to harm'), drop = h('button', 'btn btn-quiet', 'Drop entry');
    // A refresh keeps these buttons (the detail is written in place): each reads the entry of its key as it is now.
    const now = () => S.m.es.find((x) => x.key === r.key);
    add.type = 'button'; add.dataset.act = 'heals-batch';
    add.addEventListener('click', () => {
      const c = now();
      if (c) openSheet('batch', c.e.repo, c.e.area || null, S.m.es.filter((x) => x.e.repo === c.e.repo && (x.e.area || null) === (c.e.area || null)).sort(byLeft).map((x) => x.key));
    });
    up.type = 'button'; up.dataset.act = 'harm'; up.dataset.focus = `detail-harm:${r.key}`; up.disabled = S.busy;
    drop.type = 'button'; drop.dataset.act = 'drop'; drop.dataset.focus = `detail-drop:${r.key}`; drop.disabled = S.busy;
    ctx.twice(up, 'spend', 'Click again to file its own follow-up card', () => { const c = now(); if (c) send([c], 'harm', { focus: up.dataset.focus, btn: up }); });
    ctx.twice(drop, 'final', 'Click again to drop it now', () => { const c = now(); if (c) send([c], 'drop', { focus: drop.dataset.focus, btn: drop }); });
    acts.append(up, drop, add);
    window.ACT_FEEDBACK?.apply?.(up, `heals:harm:${up.dataset.focus}`);
    window.ACT_FEEDBACK?.apply?.(drop, `heals:drop:${drop.dataset.focus}`);
    out.push(acts, h('p', 'sh-hint', `${r.kind === 'harm' ? 'Queue its harm card' : 'Move up to harm'} when it shows up in real logs or records. It then gets its own follow-up card at once.`));
    out.push(h('p', 'sh-label', 'History'), hist);
    return out;
  }
  function drawDetail(r) {
    const p = S.parts, stacked = isStacked();
    if (S.detailOpen && OV() && r && stacked && !p.panes.entries.hidden && !S.sheet) {
      const d = detailDrawerEl(), body = d.querySelector('.sh-detail'), wasShown = detailShown();
      const hadFocus = wasShown && d.contains(document.activeElement);
      detailKey = r.key;
      redo(body, r.key, () => detailEl(r));
      window.ACT_FEEDBACK?.sync?.(d);
      if (!wasShown) body.scrollTop = 0;
      redo(p.detail, '', () => detailEl(null));
      if (!wasShown) {
        restoreScroll = holdScroll();
        OV().dialog(d, 'drawer', d.querySelector('[data-act="detail-close"]'), detailOpener, true);
      } else if (hadFocus && !d.contains(document.activeElement)) {
        S.ctx.focusQuiet(d.querySelector('[data-act="detail-close"]'));
      }
      return;
    }
    if (S.detailOpen || detailShown()) closeDetail(true);
    const inline = r && (!stacked || !OV()) ? r : null;
    redo(p.detail, inline ? inline.key : '', () => detailEl(inline));
    window.ACT_FEEDBACK?.sync?.(p.detail);
  }
  window.DASH_APP.part('heals-detail', (shared) => {
    ({ S, h, OV, liveCtl, holdScroll, redo, pTag, kindPill, leavesIn, said, fromOf, placeOf, proofOf, fixOf, copyRef, leavesStep, areaOf, byLeft, openSheet, send, chk, fix, NAMES, SOON, NOT_READ } = shared);
    return { isStacked, detailShown, closeDetail, putBackScroll, watchSplit, unwatchSplit, wireResize, drawDetail };
  });
})();

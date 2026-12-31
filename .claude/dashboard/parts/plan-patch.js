// SPDX-License-Identifier: Apache-2.0
// In-place live/Decisions DOM patching and focus capture/restore for the Plan page.
// It loads before plan-page.js (panels/index.js DASH_PARTS), which reads window.PLAN_PATCH at each draw.
(() => {
  'use strict';
  function liveEventsSig(plan, dr, run, kind) {
    if (kind === 'review') return [0, null];
    const ev = plan?.id && dr?.liveEvents?.[plan.id];
    const items = ev && ev.run === run && Array.isArray(ev.items) ? ev.items : null;
    return [items ? items.length : 0, items?.length ? items[items.length - 1] : null];
  }
  function liveSigOf(plan, dr) {
    const l = plan?.live;
    if (!l || typeof l !== 'object') return '';
    return JSON.stringify([l.kind || '', l.run ?? null, l.startedAt || '', l.alive ?? null, l.lastOutputAt || '',
      Number.isFinite(l.usd) ? l.usd : null, l.activity || null, ...liveEventsSig(plan, dr, l.run, l.kind),
      Boolean(dr?.notifyWhenDone)]);
  }
  const sameButton = (a, b) => Boolean(a && b) && a.id === b.id && a.textContent === b.textContent
    && a.disabled === b.disabled && a.getAttribute('aria-description') === b.getAttribute('aria-description');
  function patchNotifyToggle(row, nextRow) {
    const cn = row.querySelector('.plan-notify-toggle'), nn = nextRow.querySelector('.plan-notify-toggle');
    if (cn && nn) {
      const cIn = cn.querySelector('input'), nIn = nn.querySelector('input');
      if (cIn && nIn) { cIn.checked = nIn.checked; cIn.disabled = nIn.disabled; }
    } else if (!cn && nn) row.append(nn);
    else if (cn && !nn) cn.remove();
  }
  // The scroll of the review drawer and of the spec preview. data-scroll: the plan and text whose scroll it is.
  function holdDrawer(el) {
    const held = ['.plan-review.drawer', '.plan-spec-body'].map((sel) => {
      const box = el.querySelector(sel);
      return { sel, top: box?.scrollTop || 0, of: box?.dataset.scroll };
    });
    return () => held.forEach(({ sel, top, of }) => {
      const next = el.querySelector(sel);
      if (next && top > 0 && next.dataset.scroll === of) next.scrollTop = top;
    });
  }
  function holdActivity(root) {
    const list = root.querySelector('.plan-activity-list');
    if (!list || !list.dataset.activityKey) return () => {};
    const key = list.dataset.activityKey, top = list.scrollTop;
    const atBottom = list.scrollHeight > list.clientHeight && top + list.clientHeight >= list.scrollHeight - 4;
    return () => {
      const next = root.querySelector('.plan-activity-list');
      if (!next || next.dataset.activityKey !== key) return;
      next.scrollTop = atBottom ? next.scrollHeight : top;
    };
  }
  function patchActivity(row, nextRow) {
    const ca = row.querySelector('.plan-activity'), na = nextRow.querySelector('.plan-activity');
    if (ca && na) {
      const cs = ca.querySelector(':scope > summary'), ns = na.querySelector(':scope > summary');
      if (cs && ns && cs.textContent !== ns.textContent) cs.replaceChildren(...ns.childNodes);
      const cl = ca.querySelector('.plan-activity-body'), nl = na.querySelector('.plan-activity-body');
      if (cl && nl) {
        const curList = cl.querySelector('.plan-activity-list'), nextList = nl.querySelector('.plan-activity-list');
        if (curList && nextList && curList.dataset.activityKey === nextList.dataset.activityKey) {
          const top = curList.scrollTop;
          const atBottom = curList.scrollHeight > curList.clientHeight && top + curList.clientHeight >= curList.scrollHeight - 4;
          curList.replaceChildren(...nextList.childNodes);
          curList.scrollTop = atBottom ? curList.scrollHeight : top;
        } else cl.replaceWith(nl);
      }
    } else if (!ca && na) row.append(na);
    else if (ca && !na) ca.remove();
  }
  function patchBanners(el, ctx, selected, dr, r, bannerApi) {
    const canvas = el.querySelector('.plan-canvas');
    if (!canvas) return;
    const cur = Array.from(canvas.querySelectorAll(':scope > .run-banner'));
    const next = window.PLAN_ACTIONS.banners(ctx.h, ctx, selected, dr, r, bannerApi);
    if (cur.length !== next.length) {
      const restore = holdActivity(canvas);
      cur.forEach((n) => n.remove());
      canvas.prepend(...next);
      restore();
      window.ACT_FEEDBACK?.sync?.(canvas);
      return;
    }
    cur.forEach((row, i) => {
      const cw = row.querySelector('.plan-bar-what'), nw = next[i].querySelector('.plan-bar-what');
      if (cw && nw) cw.replaceWith(nw);
      const cb = row.querySelector('button'), nb = next[i].querySelector('button');
      if (cb && nb && !sameButton(cb, nb)) {
        const focused = document.activeElement === cb;
        cb.replaceWith(nb);
        if (focused) ctx.focusQuiet(nb);
      }
      patchNotifyToggle(row, next[i]);
      patchActivity(row, next[i]);
    });
    window.ACT_FEEDBACK?.sync?.(canvas);
  }
  function patchListSpend(el, ctx, list) {
    if (!Array.isArray(list)) return;
    const cards = el.querySelectorAll('.saved-card');
    if (!cards.length) return;
    const byId = new Map();
    for (const p of list) if (p?.id) byId.set(p.id, p);
    for (const card of cards) {
      const id = card.querySelector('.plan-title')?.id;
      if (!id?.startsWith('plan-title-')) continue;
      const item = byId.get(id.slice(11));
      if (!item) continue;
      const next = window.CT_SHELL.planCardMeta(item, { money: ctx.money }).spend;
      const cur = card.querySelector('.saved-card-spend');
      if (next) {
        if (cur?.textContent === next) continue;
        const chip = window.PLAN_LIST.spendChip(ctx, next);
        if (cur) cur.replaceWith(chip);
        else {
          const meta = card.querySelector('.saved-card-meta');
          if (meta) meta.insertBefore(chip, meta.querySelector('.chip:not(.saved-card-seat)'));
        }
      } else if (cur) cur.remove();
    }
  }
  function patchLive(view, dr, r, plan, selected, bannerApi) {
    const { el, ctx } = view;
    const spend = el.querySelector('.plan-tools > .fact-measure .fact-value');
    if (spend && plan) {
      const nextSpend = window.PLAN_ACTIONS.spendOf(ctx, plan);
      if (spend.textContent !== nextSpend) spend.textContent = nextSpend;
    }
    patchListSpend(el, ctx, view.target.r?.list);
    const nextLive = liveSigOf(selected, dr);
    if (nextLive !== view.liveSig) {
      patchBanners(el, ctx, selected, dr, r, bannerApi);
      const revTime = el.querySelector('#plan-review-elapsed');
      if (revTime && selected?.live?.kind === 'review' && ctx.parse(selected.live.startedAt) !== null && revTime.dateTime !== selected.live.startedAt) {
        revTime.dateTime = selected.live.startedAt;
      }
      view.liveSig = nextLive;
    }
    if (el.querySelector('#plan-elapsed, #plan-output-age, #plan-review-elapsed, #plan-file-elapsed')) window.PLAN_ACTIONS.tick(el, ctx);
  }
  function syncAttrs(cur, next) {
    for (const { name } of Array.from(cur.attributes)) {
      if (!next.hasAttribute(name)) cur.removeAttribute(name);
    }
    for (const { name, value } of Array.from(next.attributes)) {
      if (cur.getAttribute(name) !== value) cur.setAttribute(name, value);
    }
  }
  function patchAround(curParent, curKeep, nextParent, nextKeep) {
    syncAttrs(curParent, nextParent);
    while (curKeep.previousSibling) curKeep.previousSibling.remove();
    while (curKeep.nextSibling) curKeep.nextSibling.remove();
    const before = [], after = [];
    for (let n = nextParent.firstChild; n && n !== nextKeep; n = n.nextSibling) before.push(n);
    for (let n = nextKeep.nextSibling; n; n = n.nextSibling) after.push(n);
    if (before.length) curKeep.before(...before);
    if (after.length) curKeep.after(...after);
  }
  const samePreview = (a, b) => Boolean(a && b)
    && a.getAttribute('sandbox') === '' && a.getAttribute('inert') === ''
    && b.getAttribute('sandbox') === '' && b.getAttribute('inert') === ''
    && a.srcdoc === b.srcdoc;
  // Patch the mounted Decisions DOM in place whenever an unchanged preview iframe can stay connected,
  // so the iframe never disconnects from the document and never reloads srcdoc.
  function patchDecisionsInPlace(el, studio) {
    const curStudio = el.childNodes.length === 1 && el.firstElementChild?.classList.contains('plan-studio') ? el.firstElementChild : null;
    const chain = [];
    let cur = curStudio, next = studio;
    for (const sel of [':scope > .plan-canvas', ':scope > .onboard-work', ':scope > .plan-decisions', ':scope > .plan-dec-main', ':scope > .options-grid']) {
      if (!cur || !next) return false;
      const cc = cur.querySelector(sel), nc = next.querySelector(sel);
      if (!cc || !nc) return false;
      chain.push([cur, cc, next, nc]);
      cur = cc; next = nc;
    }
    const curCards = Array.from(cur.children), nextCards = Array.from(next.children);
    const keep = curCards.map((c, i) => {
      const n = nextCards[i];
      if (!n) return null;
      const cOpt = c.querySelector('[data-opt]')?.dataset.opt, nOpt = n.querySelector('[data-opt]')?.dataset.opt;
      const cPre = c.querySelector(':scope > .opt-preview'), nPre = n.querySelector(':scope > .opt-preview');
      const cFrame = cPre?.querySelector(':scope > iframe'), nFrame = nPre?.querySelector(':scope > iframe');
      return cOpt && cOpt === nOpt && samePreview(cFrame, nFrame) ? [c, cPre, cFrame, n, nPre, nFrame] : null;
    });
    if (!keep.some(Boolean)) return false;
    syncAttrs(cur, next);
    for (let i = 0; i < curCards.length; i++) {
      if (keep[i]) {
        const [c, cPre, cFrame, n, nPre, nFrame] = keep[i];
        patchAround(cPre, cFrame, nPre, nFrame);
        patchAround(c, cPre, n, nPre);
      } else if (i < nextCards.length) curCards[i].replaceWith(nextCards[i]);
      else curCards[i].remove();
    }
    if (nextCards.length > curCards.length) cur.append(...nextCards.slice(curCards.length));
    for (let i = chain.length - 1; i >= 0; i--) patchAround(...chain[i]);
    return true;
  }
  // Keep a mounted Plan picker iframe connected across structural redraws so it never reloads or loses its MessagePort.
  function patchPickerInPlace(el, studio) {
    const curStudio = el.childNodes.length === 1 && el.firstElementChild?.classList.contains('plan-studio') ? el.firstElementChild : null;
    const chain = [];
    let cur = curStudio, next = studio;
    for (const sel of [':scope > .plan-canvas', ':scope > .onboard-work', ':scope > #plan-document-view', ':scope > .plan-doc',
      ':scope > .plan-picker-card', ':scope > .plan-picker-grid', ':scope > .plan-picker-frame-wrap']) {
      if (!cur || !next) return false;
      const cc = cur.querySelector(sel), nc = next.querySelector(sel);
      if (!cc || !nc) return false;
      chain.push([cur, cc, next, nc]);
      cur = cc; next = nc;
    }
    const curFrame = cur.querySelector(':scope > iframe.plan-picker-frame');
    const nextFrame = next.querySelector(':scope > .plan-picker-frame-slot, :scope > iframe.plan-picker-frame');
    if (!curFrame || !nextFrame || curFrame.getAttribute('sandbox') !== 'allow-scripts') return false;
    if (!curFrame.dataset.frameUrl || curFrame.dataset.plan !== nextFrame.dataset.plan || curFrame.dataset.frameUrl !== nextFrame.dataset.frameUrl) return false;
    patchAround(cur, curFrame, next, nextFrame);
    for (let i = chain.length - 1; i >= 0; i--) patchAround(...chain[i]);
    return true;
  }
  const FOCUS_SEL = 'a[href], button, summary, select, input, textarea';
  function focusSig(node) {
    const md = node.closest('[data-markdown]')?.dataset.markdown || '';
    return `${node.tagName}|${node.className}|${node.getAttribute('aria-label') || ''}|${node.getAttribute('href') || ''}|${md}`;
  }
  function captureFocus(el) {
    const a = document.activeElement;
    if (!a || !el.contains(a)) return null;
    const caret = typeof a.selectionStart === 'number' ? [a.value, a.selectionStart, a.selectionEnd, a.selectionDirection] : null;
    if (a.id) return { id: a.id, caret };
    const sig = focusSig(a);
    const index = Array.from(el.querySelectorAll(FOCUS_SEL)).filter((x) => focusSig(x) === sig).indexOf(a);
    return index >= 0 ? { sig, index, caret } : null;
  }
  function restoreFocus(ctx, el, saved) {
    if (!saved) return;
    let b = saved.id ? document.getElementById(saved.id) : null;
    if (!b && saved.sig !== undefined) {
      b = Array.from(el.querySelectorAll(FOCUS_SEL)).filter((x) => focusSig(x) === saved.sig)[saved.index] || null;
    }
    if (!b || !el.contains(b)) return;
    ctx.focusQuiet(b);
    if (saved.caret && typeof b.selectionStart === 'number' && b.value === saved.caret[0]) {
      b.setSelectionRange(saved.caret[1], saved.caret[2], saved.caret[3]);
    }
  }
  function centerDecision(el) {
    const active = el.querySelector('.plan-dec-rail [aria-current="step"]');
    if (!active) return;
    const rail = active.parentElement;
    rail.scrollLeft = window.CT_SHELL.navLeft(rail.getBoundingClientRect(), active.getBoundingClientRect(), rail.scrollLeft);
  }
  window.PLAN_PATCH = { liveSigOf, patchLive, patchDecisionsInPlace, patchPickerInPlace, holdActivity, holdDrawer, captureFocus, restoreFocus, centerDecision };
})();

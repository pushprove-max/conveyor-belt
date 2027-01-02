// SPDX-License-Identifier: Apache-2.0
// DOM helpers and row decoration for shared inline action feedback (parts/act-feedback.js).
// index.html and pulse.html load this file immediately before parts/act-feedback.js.
(() => {
  'use strict';
  const DEFAULT_ROW_WORDS = { waiting: 'Waiting', filing: 'Filing', filed: 'Filed', notFiled: 'Not filed', notSent: 'Not sent' };

  const h = (tag, cls, text) => {
    const el = document.createElement(tag);
    if (cls) el.className = cls;
    if (text !== undefined && text !== null) el.textContent = text;
    return el;
  };

  function ringEl() {
    const r = h('i', 'af-ring');
    r.setAttribute('aria-hidden', 'true');
    return r;
  }

  function fillText(el, text) {
    window.DASH_APP.text.fill(el, String(text ?? ''), null, new Set(), 'notes');
    return el;
  }

  function linkForRef(ref, repoUrl, url) {
    const text = String(ref || '');
    const m = /^(?:#|[A-Z][A-Z0-9_]*-)([1-9][0-9]*)$/.exec(text);
    const linkFn = window.CT_OVERLAYS?.issueLink;
    if (m && typeof linkFn === 'function') {
      // repoUrl is a repository's link; or the name of a project that keeps the issue itself (Local Markdown), or a
      // filing's place in another tracker: then only the tracker's own link opens the issue, as no address can be made.
      const from = /^https?:/.test(repoUrl || '') || !repoUrl ? (url ? { url } : {}) : { issueUrl: url || '' };
      const el = linkFn({ issue: Number(m[1]), ...(text.startsWith('#') ? {} : { issueKey: text }), ...from }, repoUrl);
      el.classList.add('issue-link');
      return el;
    }
    const a = h('a', 'issue-link', text || 'Open card');
    a.href = 'index.html?tab=overview&view=board';
    a.addEventListener('click', (e) => {
      if (e.button || e.ctrlKey || e.metaKey || e.shiftKey || e.altKey) return;
      if (window.CT_OVERLAYS && typeof window.CT_OVERLAYS.go === 'function') {
        e.preventDefault();
        window.CT_OVERLAYS.go('queue', 'board');
      }
    });
    return a;
  }

  // Decorates a card row <li> using either a synced action state (st) or reload recovery from filedRef.
  function rowState(li, st, itemKey, filedRef, repoUrl, reloading) {
    const k = String(itemKey);
    const words = st?.rowWords || DEFAULT_ROW_WORDS;
    let info = null;
    if (st) {
      info = st.itemStates.get(k) || null;
      if (!info && filedRef) info = { state: 'filed', ref: filedRef };
    } else if (filedRef) {
      info = { state: 'filed', ref: filedRef };
    } else if (reloading) {
      info = { state: 'waiting' };
    }
    li.classList.remove('is-now', 'is-bad', 'is-done', 'is-wait');
    if (!info) return null;
    const slot = h('span', 'af-state');
    const w = st?.itemWords || null;
    if (info.state === 'waiting') {
      li.classList.add('is-wait');
      slot.append(window.DASH_APP.chip(w?.waitChip || words.waiting, 'quiet'));
    } else if (info.state === 'filing') {
      li.classList.add('is-now');
      slot.append(ringEl(), h('span', null, w?.activeChip || words.filing));
      slot.setAttribute('role', 'status');
    } else if (info.state === 'filed') {
      li.classList.add('is-done');
      slot.append(window.DASH_APP.chip(info.doneChip || w?.doneChip || words.filed, info.tone || 'ok'));
      const ref = info.ref || filedRef;
      if (ref) slot.append(linkForRef(ref, repoUrl, info.url));
      if (info.reason) {
        const why = h('span', 'af-why');
        fillText(why, info.reason);
        why.setAttribute('role', 'alert');
        slot.append(why);
      }
    } else if (info.state === 'skipped') {
      li.classList.add('is-wait');
      slot.append(window.DASH_APP.chip(w?.skipChip || 'Skipped', 'quiet'));
      if (info.reason) {
        const why = h('span', 'af-sum');
        fillText(why, info.reason);
        slot.append(why);
      }
    } else if (info.state === 'not-filed') {
      li.classList.add('is-bad');
      const why = h('span', 'af-why');
      const fallback = w && !Array.isArray(w) && words.notFiled === DEFAULT_ROW_WORDS.notFiled ? 'Not done.' : `${words.notFiled}.`;
      fillText(why, info.reason || fallback);
      why.setAttribute('role', 'alert');
      slot.append(window.DASH_APP.chip(w?.badChip || words.notFiled, 'bad'), why);
    } else if (info.state === 'not-sent') {
      li.classList.add('is-wait');
      slot.append(window.DASH_APP.chip(w?.notSentChip || words.notSent, 'quiet'));
    }
    return slot;
  }

  window.ACT_FEEDBACK_DOM = {
    DEFAULT_ROW_WORDS,
    h,
    ringEl,
    fillText,
    linkForRef,
    rowState,
  };
})();

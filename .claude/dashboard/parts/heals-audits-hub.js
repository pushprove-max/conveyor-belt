// SPDX-License-Identifier: Apache-2.0
// Unified Code Audits hub inside Self-heals: renders scanner switcher pills from the ordered DASH_APP.codeAudits
// registry and keeps each scanner's mounted pane in S.parts.panes[key] so switching pills preserves drafts,
// filters, expanded cards, and checkbox selections.
window.DASH_APP.part('heals-audits-hub', (deps) => {
  'use strict';
  const { S, h, patch } = deps;
  const instances = new Map();
  let lastKey = null, pillBar = null, bodyEl = null, scannerPanes = {};
  document.addEventListener('visibilitychange', () => {
    const inst = instances.get(lastKey);
    if (!inst) return;
    if (document.hidden) inst.progress?.suspend?.();
    else if (S.drawnView === 'audits') inst.progress?.resume?.(S.ctx, scannerPanes[lastKey]);
  });

  const registry = () => (window.CT_SHELL?.auditRegistry?.() || [])
    .filter((e) => typeof e.part === 'string' && e.part);
  const keys = () => registry().map((e) => e.key);
  const hasKey = (k) => typeof k === 'string' && keys().includes(k);

  function instanceOf(entry) {
    if (!instances.has(entry.key)) instances.set(entry.key, window.DASH_APP.use(entry.part, deps));
    return instances.get(entry.key);
  }

  function resolveKey(ctx) {
    const list = keys();
    if (!list.length) return null;
    const fromAudit = ctx.param('audit');
    if (list.includes(fromAudit)) return fromAudit;
    const fromView = ctx.param('view');
    if (list.includes(fromView)) return fromView;
    return list[0];
  }

  function ensurePane(entry) {
    if (scannerPanes[entry.key]) return scannerPanes[entry.key];
    const p = h('div', `sh-pane sh-pane-${entry.key}`);
    p.id = `sh-audit-pane-${entry.key}`;
    p.dataset.view = entry.key;
    p.setAttribute('role', 'tabpanel');
    p.setAttribute('aria-labelledby', `sh-audit-pill-${entry.key}`);
    p.hidden = true;
    scannerPanes[entry.key] = p;
    if (S.parts && S.parts.panes) S.parts.panes[entry.key] = p;
    if (bodyEl) bodyEl.append(p);
    return p;
  }

  function summaryFor(m, key) {
    const summarize = window.CT_SHELL?.auditSummary;
    if (typeof summarize === 'function') {
      return summarize({ read: () => ({ heals: m.lists }), one: null }, key);
    }
    return null;
  }

  function selectKey(key) {
    const entry = registry().find((e) => e.key === key);
    if (!entry) return;
    if (S.el) S.el.dataset.healsAudit = key;
    if (S.ctx) S.ctx.params({ view: 'audits', audit: key, list: null });
    if (S.m) draw(S.m, true);
    window.ACT_FEEDBACK?.refreshToasts?.();
  }

  function onTabKey(ev) {
    const list = keys();
    if (!list.length) return;
    const curBtn = ev.target.closest('[data-audit]');
    if (!curBtn) return;
    const i = list.indexOf(curBtn.dataset.audit);
    if (i < 0) return;
    let next = -1;
    if (ev.key === 'ArrowRight') next = (i + 1) % list.length;
    else if (ev.key === 'ArrowLeft') next = (i - 1 + list.length) % list.length;
    else if (ev.key === 'Home') next = 0;
    else if (ev.key === 'End') next = list.length - 1;
    if (next < 0) return;
    ev.preventDefault();
    const targetKey = list[next];
    selectKey(targetKey);
    const btn = pillBar?.querySelector(`[data-audit="${targetKey}"]`);
    if (btn) S.ctx.focusQuiet(btn);
  }

  function build() {
    // A rebuilt panel needs new DOM panes, but keeps in-flight scanner requests.
    scannerPanes = {};
    const pane = h('div', 'sh-pane sh-pane-audits');
    pane.dataset.view = 'audits';
    pillBar = h('div', 'sh-audits-hub');
    pillBar.setAttribute('role', 'tablist');
    pillBar.setAttribute('aria-label', 'Code audit scanners');
    pillBar.addEventListener('keydown', onTabKey);
    bodyEl = h('div', 'sh-audits-body');
    for (const entry of registry()) ensurePane(entry);
    const hint = S.ctx.text.fill(h('p', 'sh-hint'),
      'Recommended order, left to right. Land the fixes from one audit before you start the next.', null, new Set(), 'notes');
    pane.append(hint, pillBar, bodyEl);
    return { pane, scannerPanes };
  }

  function pillEl(entry, active, sum) {
    const b = h('button', `sh-audits-pill${active ? ' active' : ''}`);
    b.type = 'button';
    b.id = `sh-audit-pill-${entry.key}`;
    b.dataset.audit = entry.key;
    b.dataset.key = entry.key;
    b.dataset.focus = `audit-pill:${entry.key}`;
    b.setAttribute('role', 'tab');
    b.setAttribute('aria-selected', String(active));
    b.setAttribute('aria-controls', `sh-audit-pane-${entry.key}`);
    b.tabIndex = active ? 0 : -1;
    b.addEventListener('click', () => selectKey(entry.key));
    if (sum?.live) {
      const dot = h('span', 'sh-dot sh-audit-dot-live');
      dot.setAttribute('aria-hidden', 'true');
      b.append(dot);
    }
    b.append(entry.label || entry.key);
    if (sum) {
      const badge = sum.live ? 'LIVE' : String(sum.open);
      const tone = sum.live ? 'info' : (sum.open > 0 ? (entry.openTone || 'info') : 'quiet');
      b.append(' ', S.ctx.chip(badge, tone));
    }
    return b;
  }

  function redrawPills() {
    if (!pillBar || !S.m || S.drawnView !== 'audits') return;
    const entries = registry();
    const chosen = lastKey || resolveKey(S.ctx);
    patch(pillBar, entries.map((entry) => pillEl(entry, entry.key === chosen, summaryFor(S.m, entry.key))));
  }
  window.DASH_APP.redrawAuditPills = redrawPills;

  function draw(m, active) {
    if (!active) instances.get(lastKey)?.suspend?.();
    if (!active || !pillBar || !bodyEl) return;
    const prevKey = lastKey;
    const entries = registry();
    for (const entry of entries) ensurePane(entry);
    const chosen = resolveKey(S.ctx);
    if (prevKey !== chosen) instances.get(prevKey)?.suspend?.();
    lastKey = chosen;
    const pills = entries.map((entry) => pillEl(entry, entry.key === chosen, summaryFor(m, entry.key)));
    patch(pillBar, pills);
    for (const entry of entries) {
      const p = scannerPanes[entry.key];
      const on = entry.key === chosen;
      if (p && p.hidden !== !on) p.hidden = !on;
    }
    const activeEntry = entries.find((e) => e.key === chosen);
    if (activeEntry) instanceOf(activeEntry).draw(m, true);
    if (prevKey !== chosen) window.ACT_FEEDBACK?.refreshToasts?.();
  }

  function tick() {
    instances.get(lastKey)?.progress?.update(S.ctx, scannerPanes[lastKey]);
    const box = scannerPanes[lastKey]?.querySelector('.sh-audit-wait');
    if (!box) return;
    window.DASH_APP.auditStart.tick(S.ctx, box);
    instances.get(lastKey)?.checkFailure?.();
  }

  return { build, draw, tick, hasKey, activeKey: () => lastKey };
});

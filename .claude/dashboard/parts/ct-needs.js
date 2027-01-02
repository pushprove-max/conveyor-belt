// SPDX-License-Identifier: Apache-2.0
// The Action Dock header and filters follow the groups that panels/needs.js drew.
window.CT_NEEDS = function drawNeeds(ctx) {
  'use strict';
  const { app, p, el, dock, keyed, fig, h, counts, c, foreman = 0 } = ctx;
  const CT = window.CT_SHELL;
  // Its count, the project Scope shows (none at every project: the mockup's M7374), and Expand or Compact.
  function drawDockHead() {
    const n = c ? c.all : null, count = el.querySelector('.dock-count'), wide = el.querySelector('#dock-expand-btn');
    const scope = el.querySelector('.dock-scope'), one = app.projectOnly();
    if (keyed(count, [n])) count.replaceChildren(app.chip(`${fig(n)} open`, n === null ? 'quiet' : n ? 'warn' : 'ok'));
    if (keyed(scope, [one])) scope.replaceChildren(...(one ? [app.tag(one)] : []));
    if (keyed(wide, [dock.wide])) {
      wide.title = dock.wide ? 'Switch to compact dock' : 'Expand Needs You to 1080px at most';
      wide.setAttribute('aria-label', dock.wide ? 'Compact dock' : 'Expand dock');
      wide.replaceChildren(app.icon(dock.wide ? 'shrink' : 'expand'));
    }
  }
  // Keep all five counts together, including zeroes. When a filter empties, focus follows the selection.
  function drawFilters() {
    const pilot = el.querySelector('#btn-autopilot-drawer');
    const board = app.lacks('board') ? null : app.partData('board');
    const repo = board ? app.project(board)?.repo : app.projectOnly();
    const a = CT.autopilotOf(app.partData(CT.DOCKED), repo);
    const label = CT.autopilotLabel(a);
    if (keyed(pilot, [label])) pilot.textContent = label;
    const box = el.querySelector('.dock-filters'), on = c ? CT.DOCK_FILTERS : [];
    app.setHidden(box, !on.length);
    if (!keyed(box, [on, c, dock.filter, foreman])) return;
    const was = box.contains(document.activeElement) ? document.activeElement.dataset.dockFilter : null;
    box.replaceChildren(...on.map(([k, label]) => {
      const b = h('button', `tab dock-fbtn${dock.filter === k ? ' active' : ''}`);
      b.type = 'button'; b.dataset.dockFilter = k; b.setAttribute('aria-pressed', String(dock.filter === k));
      b.disabled = k !== 'all' && !c[k] && !(k === 'blocked' && foreman > 0);
      b.append(h('span', null, label), h('span', 'ct-mono', ` (${c[k]})`));
      return b;
    }));
    if (!was) return;
    const again = box.querySelector(`[data-dock-filter="${was}"]:enabled`) || box.querySelector('[aria-pressed="true"]');
    if (again) DASH_FOCUS.focusQuiet(again); else { p.el.tabIndex = -1; DASH_FOCUS.focusQuiet(p.el); }
  }
  // The panel's groups under the mockup's sections (CT.dockSections, M6850-6862): each section's head, its title and
  // count, before its groups. A group's own title shows under Pipeline & System Alerts alone (ct-shell.css). Each section is
  // one bordered deck (ct-shell.css): its head opens it, each of its groups carries its key (data-dock-in), and its last
  // group shown closes it (data-dock-end). The groups stay children of the panel's body, where panels/needs.js finds
  // them. The nodes move only when their order is wrong: a node moved loses the focus in it.
  function drawSections() {
    const groups = Array.from(p.body.querySelectorAll('section.group[data-group]')), box = groups.length ? groups[0].parentElement : p.body;
    const heads = new Map(Array.from(box.querySelectorAll(':scope > .dock-sec'), (x) => [x.dataset.dockSec, x])), want = [];
    const secCounts = counts ? { ...counts, foremanHas: foreman, foremanDone: p.body.querySelectorAll('section.group[data-group="foremanDone"] > .rows > li').length } : counts;
    CT.dockSections(groups.map((g) => g.dataset.group), secCounts).forEach((s) => {
      const head = heads.get(s.key) || h('h3', 'dock-sec'), gs = s.groups.map((k) => groups.find((g) => g.dataset.group === k));
      heads.delete(s.key);
      app.setData(head, 'dockSec', s.key);
      if (keyed(head, [s.title, s.n, s.tone])) head.replaceChildren(h('span', null, s.title), app.chip(fig(s.n), s.n === null ? 'quiet' : s.tone));
      app.setHidden(head, gs.every((g) => g.hidden));
      app.setAttr(head, 'data-dock-off', CT.dockShows(dock.filter, s.key) ? null : '');
      const end = gs.filter((g) => !g.hidden).pop();
      gs.forEach((g) => {
        app.setAttr(g, 'data-dock-alert', s.key === 'alerts' ? '' : null);
        app.setAttr(g, 'data-dock-in', s.key);
        app.setAttr(g, 'data-dock-end', g === end ? '' : null);
      });
      want.push(head, ...gs);
    });
    heads.forEach((x) => x.remove());
    // They go before the line that says the snapshot is behind (ctx.behind, app-tabs.js), which stays under the groups.
    const now = Array.from(box.children).filter((x) => want.includes(x)), tail = box.querySelector(':scope > .behind');
    if (now.length !== want.length || now.some((x, i) => x !== want[i])) { if (tail) tail.before(...want); else box.append(...want); }
  }
  drawDockHead();
  drawFilters();
  drawSections();
  p.body.querySelectorAll('section.group[data-group]').forEach((g) => app.setAttr(g, 'data-dock-off', CT.dockShows(dock.filter, g.dataset.group) ? null : ''));
};
window.CT_NEEDS.mount = function mountDock(ctx) {
  'use strict';
  const { app, DA, OV, CT, dock, docked, byId, h, fullScreenDock, showDock, drawDock, drawDockState } = ctx;
  const p = docked(), el = byId('action-dock');
  if (!p || !el) return;
  const mode = app.param('dock');
  dock.pending = !fullScreenDock() && mode !== 'closed' && mode !== 'open';
  dock.open = mode === 'open' && !fullScreenDock();  // apply() also honors this on folded routes and phones
  const want = app.param('dockFilter');
  if (want && CT.DOCK_FILTERS.some(([k]) => k === want)) dock.filter = want;
  const btn = (id, fn) => { const b = h('button', 'btn btn-sm btn-quiet'); b.type = 'button'; b.id = id; b.addEventListener('click', fn); return b; };
  const head = h('div', 'dock-head needs-hero'), title = h('div', 'dock-title'), acts = h('div', 'dock-acts'), body = h('div', 'dock-body');
  const close = btn('dock-close-btn', () => showDock(false));
  close.title = 'Close Needs You dock'; close.textContent = 'Close';
  title.append(h('span', 'dock-name', 'Needs You'), h('span', 'dock-count'), h('span', 'dock-scope'));
  acts.append(btn('dock-expand-btn', () => { dock.wide = !dock.wide; drawDock(); }), close);
  head.append(title, acts);
  const canvas = h('div', 'needs-deck-canvas'), subbar = h('div', 'needs-subbar');
  const pilot = btn('btn-autopilot-drawer', () => {
    pilot.dispatchEvent(new window.CustomEvent('open-drawer', { bubbles: true }));
  });
  pilot.setAttribute('aria-controls', 'needs-autopilot');
  pilot.setAttribute('aria-expanded', 'false');
  const drawer = byId('needs-autopilot');
  el.addEventListener('open-drawer', () => OV.dialog(drawer, 'drawer', null, pilot, false, pilot));
  drawer.parentElement.addEventListener('click', (e) => {
    if (e.target === e.currentTarget && !drawer.hidden) OV.close(true);
  });
  const filters = h('div', 'dock-filters ct-seg');
  filters.setAttribute('role', 'group'); filters.setAttribute('aria-label', 'Filter Needs You categories');
  filters.addEventListener('click', (e) => {
    const b = e.target.closest('[data-dock-filter]');
    if (!b) return;
    dock.filter = b.dataset.dockFilter;
    drawDock();
    canvas.scrollTop = 0;
  });
  // The dock's head is the panel's head. A layout index.html keeps can have the panel collapsed; the dock has no
  // collapse, so the panel opens here.
  p.el.querySelector(':scope > .panel-head').hidden = true;
  p.el.dataset.collapsed = 'false';
  if (p.dirty) app.draw(p, p.later, true);
  p.body.hidden = false;
  body.append(p.el);
  pilot.title = 'Items handled today by Autopilot. Open rules and activity.';
  acts.prepend(pilot);
  subbar.append(filters);
  canvas.append(head, subbar, body);
  el.replaceChildren(canvas);
  // The panel calls it at the end of each of its draws, and after a walk-through's step (Read them, Later, Next, Stop),
  // which draws its group alone: the dock's count, filters and sections follow at once.
  DA.needsDrawn = drawDockState;
};

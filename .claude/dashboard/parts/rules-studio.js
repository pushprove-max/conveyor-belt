// SPDX-License-Identifier: Apache-2.0
// The Rules tab's views (#2538, slice 1). Part of panels/rules.js, which asks for it by name (DASH_APP.use) after the
// setup's overlay, so each draw reads the project the setup just took (S.d); boot.js loads it before the panels. Above
// the panels (#rules-subnav, before #grid and the setup's line) it draws a button for each view, each with a live count,
// and on the right a search of every rule and the preset in force. The view is the address's ?view= (with none: Setup
// while the project is not set up and its setup asks a rule, else Rules); #grid's data-rules-view names it, each of the
// tab's panels not in it has data-view-off, and app.css shows only the view's panel (the setup's box, #onboard, for
// Setup); the layout packs only the panels shown (app-layout.js). Setup opens the setup, by its button or the address,
// and the setup shut (Later, Finish) shows Rules (or, with Rules hidden, the first view shown). ?rule= at load opens Rules, expanded, where rules-rows.js picks the
// rule's group (a link in the page sets ?view= with it: panels/needs.js). The bar is drawn again after each draw of
// the Rules panels (panels/rules.js draw()), so its counts and preset follow a change made here. While the tab shows
// the project choice (All projects), the bar hides and every panel shows, the choice with them.
(() => {
  'use strict';
  // Each view: key, name, the panel it shows (null: the setup's box), and what its count counts.
  const VIEWS = [['rules', 'Rules', 'rules', 'rules differ from the preset in force'], ['presets', 'Presets', 'rules-presets', 'presets'],
    ['setup', 'Setup', null, 'rules to review'], ['prices', 'Model prices', 'rules-prices', 'models have no price'], ['projects', 'Projects', 'machine', 'projects']];
  const KEYS = VIEWS.map(([k]) => k);
  let sh;  // the Rules part's shared parts (panels/rules.js)
  // nav: the bar, once made; d and ctx: the part and the overlay's ctx of the last draw; rule: the address had ?rule= at
  // load (rules-rows.js takes it out at its first draw, which can come first); shown: the view drawn last; setupFor:
  // the project whose setup the Setup view opened (it opens once each time the view is picked); busy: a paint runs.
  const N = { nav: null, d: null, ctx: null, rule: new URLSearchParams(window.location.search).has('rule'), shown: null, setupFor: null, busy: false };
  const onTab = () => window.DASH_APP.tab === 'rules' && !!N.d && !!sh.S.d && !N.ctx.picking();
  const record = () => (sh.S.d && sh.S.d.repo !== null ? sh.ctl() : null);
  function viewNow() {
    const v = N.ctx.param('view');
    if (KEYS.includes(v)) return v;
    const c = record();
    return c && sh.onbTodo(c).length && !sh.onbSetUp(c) ? 'setup' : 'rules';
  }
  // The count on view k's button: null (no count shown) when its figure is not read. Presets counts the project in
  // view (S.d), as its panel lists them; Projects, every project of the part.
  function count(k) {
    const S = sh.S, c = record();
    if (k === 'rules') { const p = sh.presetNow(); return p ? p.drift : null; }
    if (k === 'presets') return sh.PANELS.find((x) => x[0] === 'rules-presets')[4](S.d);
    if (k === 'setup') return c ? sh.onbTodo(c).length : null;
    if (k === 'prices') return S.d.prices && typeof S.d.prices === 'object' ? sh.priceFacts(S.d.prices).unpriced.length : null;
    return Array.isArray(N.d.repos) ? N.d.repos.length : null;
  }
  // View v shown: kept in the address (a reload or a link keeps it).
  function go(v) { N.ctx.params({ view: v }); paint(); }
  // Search any rule: the Rules view, filtered as its own search box filters it (rules-rows.js), over every rule (a
  // search here leaves Modified from preset, as a group picked does); a collapsed Rules panel takes the text at its next draw.
  function search(q) {
    sh.S.ruleFind = q; sh.S.ruleModified = false;
    go('rules');
    const f = document.querySelector('#panel-rules [data-act="rules-find"]');
    if (f) { f.value = q; f.dispatchEvent(new window.Event('input')); }
  }
  // The bar's search shows the text the Rules panel filters by (S.ruleFind): its own search, or a group picked, changes it.
  function syncFind() {
    const f = N.nav && N.nav.querySelector('[data-act="rules-subnav-find"]');
    if (f && f.value !== sh.S.ruleFind) f.value = sh.S.ruleFind;
  }
  function parts(v) {
    const h = N.ctx.h, OB = sh.OB, views = h('div', 'rules-subnav-views'), side = h('div', 'rules-subnav-side');
    views.append(...VIEWS.map(([k, name, , what]) => {
      const n = count(k), b = sh.button(name, 'btn-quiet rules-subnav-item', `rules-view-${k}`, n > 0 ? `${name}: ${n} ${what}` : `Show ${name}`, () => go(k));
      b.setAttribute('aria-pressed', String(k === v));
      if (n > 0) { const c = h('span', 'panel-count', String(n)); c.title = `${n} ${what}`; b.append(c); }
      return b;
    }));
    const find = h('input', 'field rules-field rules-subnav-find'), p = sh.presetNow();
    find.type = 'search'; find.placeholder = 'Search any rule'; find.value = sh.S.ruleFind; find.dataset.act = 'rules-subnav-find';
    find.setAttribute('aria-label', 'Search any rule, in the Rules view');
    find.addEventListener('input', () => search(find.value));
    side.append(find, N.ctx.chip(p ? `Preset: ${p.name}` : 'No preset', p ? 'info' : 'quiet'));
    const out = [views, side];
    // Setup with no setup to show (its line and its box hidden): a line says why the view is empty.
    if (v === 'setup' && (!OB.line || OB.line.hidden) && (!OB.box || OB.box.hidden)) {
      out.push(h('p', 'board-from rules-subnav-note', 'Conveyor is set up for this project. No new rule waits for review.'));
    }
    return out;
  }
  // The bar drawn in place (rules-place.js) with a Rules panel's ctx, so the search box keeps the focus and the caret
  // through a draw; before any Rules panel drew, it is drawn whole. A paint that a paint starts (a panel expanded draws
  // the panels again) is left to the one that runs.
  function paint() {
    const grid = document.getElementById('grid'), ctx = N.ctx;
    if (!grid || !ctx || N.busy) return;
    N.busy = true;
    try { paintNow(grid, ctx); } finally { N.busy = false; }
  }
  function paintNow(grid, ctx) {
    const on = onTab(), at = Array.from(sh.S.at.values()).find((p) => p.ctx && typeof p.ctx.list === 'function');
    if (on && !N.nav) {
      N.nav = ctx.h('section', 'rules-subnav');
      N.nav.id = 'rules-subnav'; N.nav.setAttribute('aria-label', 'Rules views'); N.nav.hidden = true;
      (document.getElementById('onboard-line') || grid).before(N.nav);
    }
    if (N.nav) ctx.setHidden(N.nav, !on);
    // Once: a ?rule= left in the address must not hold every later pick. Rules shows, and opens when it is collapsed,
    // so its draw takes the rule (the overlay's ctx expands it: a collapsed panel draws no ctx of its own).
    if (on && N.rule) { N.rule = false; ctx.params({ view: 'rules' }); ctx.expand('rules'); }
    const v = on ? viewNow() : null, panel = v && VIEWS.find(([k]) => k === v)[2];
    ctx.setAttr(grid, 'data-rules-view', v);
    grid.querySelectorAll(':scope > .panel[data-tab="rules"]').forEach((p) => ctx.setAttr(p, 'data-view-off', v && p.id !== `panel-${panel}` ? 'true' : null));
    // Setup opens the setup, once each time it is picked (by its button or the address), as its line's Set up does.
    const setupFor = v === 'setup' ? sh.S.d.repo : null;
    if (setupFor !== null && N.setupFor !== setupFor) { sh.OB.later.delete(setupFor); sh.drawOnboard(true); }
    N.setupFor = setupFor;
    if (!on) { N.shown = null; return; }
    if (at) sh.placed(N.nav, () => parts(v), () => {}, at.ctx); else N.nav.replaceChildren(...parts(v));
    if (N.shown !== v && at) at.ctx.relength();  // another view: the tab is laid out with its panels only
    // Projects opens Projects and Foremen when it starts collapsed, once each time the view is picked.
    if (v === 'projects' && N.shown !== 'projects') ctx.expand('machine');
    N.shown = v;
  }
  window.DASH_APP.part('rules-studio', function (shared) {
    sh = shared;
    // The setup line's Set up (or Review) shows the Setup view first, so the setup's title it focuses is on the page.
    document.addEventListener('click', (e) => {
      if (N.ctx && e.target.closest && e.target.closest('#onboard-line [data-act="onboard-open"]')) go('setup');
    }, true);
    document.addEventListener('input', syncFind);
    document.addEventListener('click', syncFind);
    // The setup shut by Later or Finish (rules-setup.js onbToPanels): the Rules view, whose panel takes the focus; with
    // Rules hidden in Customize, the first view whose panel shows (a view of a hidden panel shows none to focus).
    sh.leaveSetup = () => {
      if (!N.ctx || N.shown !== 'setup') return;
      const v = VIEWS.find(([, , id]) => { const p = id && document.getElementById(`panel-${id}`); return p && !p.hidden; });
      go(v ? v[0] : 'rules');
    };
    sh.paintViews = paint;  // after each draw of the Rules panels (panels/rules.js draw())
    window.DASH_APP.overlay({ part: 'rules', draw(d, ctx) { N.d = d; N.ctx = ctx; paint(); } });
    return {};
  });
})();

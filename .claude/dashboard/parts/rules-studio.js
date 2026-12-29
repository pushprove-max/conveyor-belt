// SPDX-License-Identifier: Apache-2.0
// The Rules tab's views (#2538, slice 1). Part of panels/rules.js, which asks for it by name (DASH_APP.use) after the
// setup's overlay, so each draw reads the project the setup just took (S.d); boot.js loads it before the panels. Above
// the panels (#rules-subnav, before #grid and the setup's line) it draws a button for each view, each with a live count,
// and on the right a search of every rule and the preset in force. The view is the address's ?view= (with none:
// Onboarding & Setup (setup) while the project is not set up and its setup asks a rule, else Rules: a project set up
// before stays on Rules, its new rules counted as new on the setup's button); #grid's data-rules-view names it, each of the
// tab's panels not in it (but All projects, ALL, the machine's, in Projects) has data-view-off, and ct-base.css shows only the view's panel (the setup's box, #onboard, for
// setup); the layout packs only the panels shown (app-layout.js). The setup view opens the setup, by its button or the address,
// or with none to show, the Setup complete card (a project set up; else a line); the setup shut (Later, Finish) shows Rules (or, with Rules hidden, the first view shown). ?rule= at load opens Rules, expanded, where rules-rows.js picks the
// rule's group (a link in the page sets ?view= with it: panels/needs.js); ?group= at load the same, at that group. The bar is drawn again after draws of
// the Rules panels (panels/rules.js draw(), unless views is false on a filter-only redraw), so its counts and preset follow a change made here. While the tab shows
// the project choice (All projects), the bar hides and every panel shows, the choice with them. Under the buttons, the
// bar's summary strip (tiles()) shows Presets or a group of Rules; under #grid, the Undo bar (undoBar()).
(() => {
  'use strict';
  // Each view: key, name, the panel it shows (null: the setup's box), and what its count counts.
  // Lanes shows the Rules panel with its Belt concurrency card alone (lanesIndex, parts/rules-lanes.js).
  const VIEWS = [['rules', 'Rules', 'rules', 'rules differ from the preset in force'], ['lanes', 'Lanes', 'rules', 'cards at once, each a lane'], ['presets', 'Presets', 'rules-presets', 'presets'],
    ['setup', 'Onboarding & Setup', null, 'rules to review'], ['prices', 'Model prices', 'rules-prices', 'models have no price'], ['projects', 'Projects', 'machine', 'projects']];
  const ALL = 'machine-all';  // the panel the Projects view shows above its own
  const KEYS = VIEWS.map(([k]) => k);
  let sh;  // the Rules part's shared parts (panels/rules.js)
  // nav: the bar, once made; d and ctx: the part and the overlay's ctx of the last draw; rule: the address had ?rule= or ?group= at
  // load (rules-rows.js takes it out at its first draw, which can come first); shown: the view drawn last; setupFor:
  // the project whose setup the Setup view opened (it opens once each time the view is picked); busy: a paint runs;
  // undoRepo: the project of the Undo bar's last Undo, whose answer its own line holds.
  const N = { nav: null, undo: null, d: null, ctx: null, rule: ['rule', 'group'].some((k) => new URLSearchParams(window.location.search).has(k)), shown: null, setupFor: null, busy: false, undoRepo: null };
  const onTab = () => window.DASH_APP.tab === 'rules' && !!N.d && !!sh.S.d && !N.ctx.picking();
  const isWizard = () => window.DASH_APP.tab === 'rules' && !!N.ctx && N.ctx.param('view') === 'add-project';
  const record = () => (sh.S.d && sh.S.d.repo !== null ? sh.ctl() : null);
  function viewNow() {
    const v = N.ctx.param('view');
    if (KEYS.includes(v)) return v;
    if (v === 'settings') return 'rules';  // the Rules view's second name (Rules › Self-heals, parts/heals-page.js)
    const c = record();
    return c && sh.onbTodo(c).length && !sh.onbSetUp(c) ? 'setup' : 'rules';
  }
  // The count on view k's button: null (no count shown) when its figure is not read. Presets counts the project in
  // view (S.d), as its panel lists them; Projects, the count its panel shows.
  function count(k) {
    const S = sh.S, c = record();
    if (k === 'rules') { const p = sh.presetNow(); return p ? p.drift : null; }
    if (k === 'lanes') return c ? sh.capOf(S.d, c) : null;
    if (k === 'presets') return sh.PANELS.find((x) => x[0] === 'rules-presets')[4](S.d);
    if (k === 'setup') return c ? sh.onbTodo(c).length : null;
    if (k === 'prices') return S.d.prices && typeof S.d.prices === 'object' ? sh.priceFacts(S.d.prices).unpriced.length : null;
    // Projects: the count its panel, Projects and Foremen, shows in its head (putCount(), parts/app-feed.js, of the data
    // as the panel shows it, cut to the project the page is filtered to); none while the panel shows none.
    const shown = document.querySelector('#panel-machine > .panel-head > .panel-count');
    const n = shown && !shown.hidden ? Number(shown.textContent) : NaN;
    return Number.isInteger(n) ? n : null;
  }
  // View v shown: kept in the address (a reload or a link keeps it).
  function go(v) { N.ctx.params({ view: v }); paint(); }
  // The summary strip (#2538, slice 2): a tile for the preset in force, which shows Presets, and one for each of four
  // groups of the Rules view (SETS, by key), which shows Rules at that group, as its pill does (rules-rows.js). Each
  // says the value in force of the group's main rule, from the record shown (record()).
  const TILES = ['preset', 'belt', 'models', 'landing', 'spend'];
  function tileValue(k, c) {
    const p = sh.presetNow(), m = sh.S.d.modelSettings, g = c && sh.num(c.guard);
    if (k === 'preset') return p ? `${p.name}, ${sh.plural(p.drift, 'rule differs', 'rules differ')}` : 'No preset';
    if (!c) return 'Not read';
    if (k === 'belt') return `${sh.plural(sh.capOf(sh.S.d, c), 'card', 'cards')} at once`;
    if (k === 'models') return m && m.builder ? `Builder: ${sh.roleInForce('builder', 'model', m.builder).s.model || 'the default'}` : 'No models named yet';
    if (k === 'landing') return `Landed cards go to ${sh.landNow(c) === 'pr' ? 'a pull request' : 'main'}`;
    return g === null ? 'No weekly limit pause' : `Pause at ${g}% of the weekly limit`;
  }
  function tiles() {
    const h = N.ctx.h, c = record(), strip = h('div', 'rules-summary');
    strip.setAttribute('role', 'group'); strip.setAttribute('aria-label', 'Summary of the rules');
    strip.append(...TILES.map((k) => {
      const name = k === 'preset' ? 'Active preset' : sh.SETS.find((s) => s[0] === k)[1], value = tileValue(k, c);
      const b = sh.button('', 'btn-quiet rules-tile', `rules-tile-${k}`, `${name}: ${value}. Show ${k === 'preset' ? 'Presets' : `the ${name} rules`}`, () => jump(k));
      b.append(h('span', 'rules-tile-name', name), window.DASH_APP.text.fill(h('span', 'rules-tile-value'), value, null, new Set(), 'notes'));
      return b;
    }));
    return strip;
  }
  // A tile pressed: Presets, or Rules at the tile's group with no search and no filter (opened when it is collapsed).
  function jump(k) {
    if (k === 'preset') { go('presets'); return; }
    Object.assign(sh.S, { ruleSet: k, ruleFind: '', ruleModified: false });
    N.ctx.expand('rules');
    go('rules');
    sh.draw('rules');
  }
  // Rules at group k (a key of SETS), for the command palette (parts/ct-overlays.js): as a tile shows it once the tab
  // has drawn; before that, the tab's first draw shows it. An unknown k changes nothing.
  function showGroup(k) {
    if (!sh.SETS.some((s) => s[0] === k)) return;
    if (N.ctx) jump(k); else Object.assign(sh.S, { ruleSet: k, ruleFind: '', ruleModified: false });
  }
  // Search any rule: the Rules view, filtered as its own search box filters it (rules-rows.js), over every rule (a
  // search here leaves Modified from preset, as a group picked does); a collapsed Rules panel takes the text at its next draw.
  function search(q) {
    sh.S.ruleFind = q; sh.S.ruleModified = false;
    if (N.shown !== 'rules') go('rules');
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
    // A project set up before counts its new rules as new (its setup is a Review of them).
    const review = !!record() && sh.onbSetUp(record());
    views.append(...VIEWS.map(([k, name, , what]) => {
      const n = count(k), b = sh.button(name, 'btn-quiet rules-subnav-item', `rules-view-${k}`, n > 0 ? `${name}: ${n} ${what}` : `Show ${name}`, () => go(k));
      b.setAttribute('aria-pressed', String(k === v));
      if (n > 0) { const c = h('span', 'panel-count', k === 'setup' && review ? `${n} new` : String(n)); c.title = `${n} ${what}`; b.append(c); }
      return b;
    }));
    const find = h('input', 'field rules-field rules-subnav-find'), p = sh.presetNow();
    find.type = 'search'; find.placeholder = 'Search any rule'; find.value = sh.S.ruleFind; find.dataset.act = 'rules-subnav-find';
    find.setAttribute('aria-label', 'Search any rule, in the Rules view');
    find.addEventListener('input', () => search(find.value));
    side.append(find, N.ctx.chip(p ? `Preset: ${p.name}` : 'No preset', p ? 'info' : 'quiet'));
    const out = [views, side, tiles()];
    // Onboarding & Setup with no setup to show (its line and its box hidden) for a project set up (its record confirms
    // a rule: onbSetUp): the Setup complete card, whose Back to Rules shows the Rules view. It sends nothing. A record
    // that confirms none (an older engine's, with no onboarded key, which cannot save one) gets a line, not the card.
    const idle = v === 'setup' && (!OB.line || OB.line.hidden) && (!OB.box || OB.box.hidden);
    if (idle && !sh.onbSetUp(record())) out.push(h('p', 'board-from rules-subnav-note', 'This project\'s engine keeps no setup. Set its rules in the Rules view.'));
    else if (idle) {
      const done = h('section', 'onboard-complete');
      done.setAttribute('aria-label', 'Setup complete');
      done.append(h('h3', 'board-head', 'Setup complete'), h('p', 'board-from', 'Conveyor is set up for this project. No new rule waits for review.'),
        sh.button('Back to Rules', 'btn-primary', 'onboard-complete-back', 'Back to the Rules view', () => go('rules')));
      out.push(done);
    }
    // A view whose panel is hidden in Customize (by a view button, a tile or the address): a line says where to bring
    // it back, in the words of the head's tiles (ctx.hiddenSaid, app-feed.js goTo()), so the view is not empty with no
    // word.
    const id = VIEWS.find(([k]) => k === v)[2], el = id && document.getElementById(`panel-${id}`);
    if (el && el.hidden) {
      const title = el.querySelector('.panel-title');
      out.push(h('p', 'board-from rules-subnav-note', N.ctx.hiddenSaid(title ? title.textContent : id)));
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
    try { if (isWizard()) paintWizard(grid, ctx); else paintNow(grid, ctx); } finally { N.busy = false; }
  }
  // The Undo bar (#2538, slice 2): after #grid, pinned to the bottom of the window (ct-base.css), the line Last change here
  // as the Rules panel's head draws it (lastLine), shown in each view while that line has an Undo; so its Undo asks
  // again for a change that skips queued issues and refuses one for another project (undoAsk), and sends no lanes
  // changed since (lanesStill). Its controls are off while a change is out (lock), as a panel's are.
  function undoBar(grid, ctx, on, at) {
    if (on && !N.undo) {
      N.undo = ctx.h('section', 'rules-undo-bar');
      N.undo.id = 'rules-undo-bar'; N.undo.setAttribute('aria-label', 'Undo the last change'); N.undo.hidden = true;
      grid.after(N.undo);
    }
    if (!N.undo) return;
    const line = on ? sh.lastLine('undo-bar') : null, can = !!line && !!line.querySelector('[data-act="undo-bar"]');
    // Its own line says the answer to its Undo (BAR) only in the project that Undo was for (undoRepo): another project
    // picked empties it. Bug: one project's answer showed in the bar of another. With no Undo, the bar still shows on
    // the tab while that line says something, alone. Bug: a successful Undo that left no Undo for the new last change
    // hid the bar, and the answer, in Setup and Projects.
    const kept = N.undo.querySelector(':scope > .rules-note');
    if (kept && (!sh.S.d || N.undoRepo !== sh.S.d.repo)) kept.replaceChildren();
    const said = on && !!kept && kept.textContent !== '';
    ctx.setHidden(N.undo, !can && !said);
    // Hidden: its line goes too, so an Undo left armed in it does not hold the page's reload (app-feed.js busy()).
    if (!can) { N.undo.replaceChildren(...(said ? [kept] : [])); return; }
    // Its Undo goes from the panel the view shows (run() reads S.from, and says the host's answer in that panel's line),
    // never as the setup's when the setup was used last; in a view that shows no panel of the Rules part (Setup,
    // Projects), or one collapsed (data-collapsed, set at the click: its body hides once it has folded), from the bar, whose own line under it says the answer (BAR). Bug: it
    // went from the Rules panel, so in Presets the host's refusal was said in a hidden panel.
    line.addEventListener('click', () => {
      const p = VIEWS.find(([k]) => k === viewNow())[2], at = sh.S.at.get(p);
      sh.S.from = at && !at.el.closest('[hidden], [data-collapsed="true"]') ? p : sh.BAR;
      N.undoRepo = sh.S.d.repo;
    }, true);
    const note = kept || ctx.h('p', 'board-note rules-note');
    if (!note.isConnected) N.undo.append(note);
    if (at) sh.placed(N.undo, () => [line], sh.lock, at.ctx); else { sh.lock(line); N.undo.replaceChildren(line, note); }
  }
  function paintWizard(grid, ctx) {
    if (N.nav) ctx.setHidden(N.nav, true);
    if (N.undo) { ctx.setHidden(N.undo, true); N.undo.replaceChildren(); }
    if (sh.OB && sh.OB.box) { sh.OB.open = false; ctx.setHidden(sh.OB.box, true); }
    if (sh.OB && sh.OB.line) ctx.setHidden(sh.OB.line, true);
    ctx.setAttr(grid, 'data-rules-view', 'add-project');
    grid.querySelectorAll(':scope > .panel[data-tab="rules"]').forEach((p) => ctx.setAttr(p, 'data-view-off', 'true'));
    N.setupFor = null;
    N.shown = 'add-project';
  }
  function paintNow(grid, ctx) {
    const on = onTab(), at = Array.from(sh.S.at.values()).find((p) => p.ctx && typeof p.ctx.list === 'function');
    if (on && !N.nav) {
      N.nav = ctx.h('section', 'rules-subnav');
      N.nav.id = 'rules-subnav'; N.nav.setAttribute('aria-label', 'Rules views'); N.nav.hidden = true;
      (document.getElementById('onboard-line') || grid).before(N.nav);
    }
    if (N.nav) ctx.setHidden(N.nav, !on);
    undoBar(grid, ctx, on, at);
    // Once: a ?rule= or ?group= left in the address must not hold every later pick. Rules shows, and opens when it is collapsed,
    // so its draw takes the rule (the overlay's ctx expands it: a collapsed panel draws no ctx of its own).
    if (on && N.rule) { N.rule = false; ctx.params({ view: 'rules' }); ctx.expand('rules'); }
    const v = on ? viewNow() : null, panel = v && VIEWS.find(([k]) => k === v)[2];
    ctx.setAttr(grid, 'data-rules-view', v);
    // All projects (panels/machine.js), the machine's own settings, shows above Projects only: in another view, one
    // project's, it would push that view's panel down.
    const shows = (p) => p.id === `panel-${panel}` || (v === 'projects' && p.id === `panel-${ALL}`);
    grid.querySelectorAll(':scope > .panel[data-tab="rules"]').forEach((p) => ctx.setAttr(p, 'data-view-off', v && !shows(p) ? 'true' : null));
    // Setup opens the setup, once each time it is picked (by its button or the address), as its line's Set up does.
    const setupFor = v === 'setup' ? sh.S.d.repo : null;
    if (setupFor !== null && N.setupFor !== setupFor) { sh.OB.later.delete(setupFor); sh.drawOnboard(true); }
    N.setupFor = setupFor;
    if (!on) { N.shown = null; return; }
    if (at) sh.placed(N.nav, () => parts(v), () => {}, at.ctx); else N.nav.replaceChildren(...parts(v));
    // Into or out of Lanes: the Rules panel shows its rows for the view now (index() ends with lanesIndex), as a view
    // picked does not draw the panel again.
    const side = (N.shown === 'lanes') !== (v === 'lanes') && document.querySelector('#panel-rules .rules-indexed');
    if (side) sh.index(side.closest('.rules-side'));
    if (N.shown !== v && at) at.ctx.relength();  // another view: the tab is laid out with its panels only
    // Projects opens Projects and Foremen when it starts collapsed, once each time the view is picked.
    if (v === 'projects' && N.shown !== 'projects') ctx.expand('machine');
    if (v === 'presets' && N.shown !== 'presets') sh.retryPreset();
    N.shown = v;
  }
  window.DASH_APP.part('rules-studio', function (shared) {
    sh = shared;
    // The setup line's Set up (or Review) shows the Setup view first, so the setup's title it focuses is on the page;
    // the machine head's Raise or turn off the limit (head.js, a plain click) shows Projects first, so All projects is.
    document.addEventListener('click', (e) => {
      if (N.ctx && e.target.closest && e.target.closest('#onboard-line [data-act="onboard-open"]')) go('setup');
      if (N.ctx && e.target.closest && e.target.closest('[data-act="machine-raise"]') && !(e.button || e.ctrlKey || e.metaKey || e.shiftKey || e.altKey)) go('projects');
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
    sh.paintViews = paint;  // after draws of the Rules panels unless views is false (panels/rules.js draw())
    // The command palette's Rules groups (parts/ct-overlays.js): each by its key and name, and show(k).
    window.DASH_APP.ruleGroups = Object.freeze({ list: sh.SETS.map(([key, name]) => ({ key, name })), show: showGroup });
    window.DASH_APP.overlay({ part: 'rules', draw(d, ctx) { N.d = d; N.ctx = ctx; paint(); } });
    return {};
  });
})();

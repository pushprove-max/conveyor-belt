// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's shell (index.html): the Top Telemetry Strip (the 10
// destinations, Scope, Machine Pulse, Needs you and the utilities), the alert strip, the sub-view ribbon, the
// page heading, the Needs you Action Dock and the fixed layout of the panels. It draws round app.js and does not change it: the panels, the live
// feed, the head's 7 tiles (head.js, in the KPI ribbon), the machine head (in Machine Pulse) and Preferences are
// app.js's own, drawn from the same data as on the old Board. index.html loads this file after panels/index.js,
// parts/ct-shell-rules.js and parts/ct-overlays.js, and before boot.js; boot.js calls DASH_APP.start() once every file is in, and the start
// here runs app.js's start, then puts the shell round it. Its rules (the routes, the badges, the views' figures, the
// weekly meter, the project steered and the tiles' links) are parts/ct-shell-rules.js's: window.CT_SHELL. Its
// popovers, Preferences and Keys take the one overlay slot of parts/ct-overlays.js (window.CT_OVERLAYS).
(() => {
  'use strict';
  const CT = window.CT_SHELL, DA = window.DASH_APP, OV = window.CT_OVERLAYS, TOP = window.CT_TOP, CT_TERM = window.CT_SHELL_TERM, CT_UPD = window.CT_SHELL_UPDATE, CT_ALERTS = window.CT_SHELL_ALERTS, UPD_R = window.UPDATE_RULES;  // TOP: parts/ct-top.js, header and tabs
  if (!CT || !OV || !TOP || !CT_TERM || !CT_UPD || !CT_ALERTS || !UPD_R || !DA || typeof DA.start !== 'function' || typeof DA.core !== 'function') return;
  const { DESTS, route, addressOf, shownPanels, landing, subsOf, subOf, destOf, firstSub } = CT;
  // app: app.js's names (DASH_APP.core); base: app.js's own setTab, goTo, drawTabs and tick, which the shell's wrap.
  let app = null, base = null, started = false, jumping = false, cur = { dest: 'live', sub: 'active' },
    autoOpenTerm = false, userMoved = false;
  const last = {};  // the view last shown of each destination: its button opens it again
  const byId = (id) => document.getElementById(id);
  const h = (...a) => app.h(...a);
  const num = (v) => typeof v === 'number' && Number.isFinite(v);
  const fig = (v) => (num(v) ? String(v) : '—');
  const narrow = (px) => typeof window.matchMedia === 'function' && window.matchMedia(`(max-width: ${px}px)`).matches;
  const fullScreenDock = () => narrow(720);  // .action-dock in ct-shell.css
  // The panels of tab in the grid: Needs you is in the Action Dock (CT.DOCKED), in no view and out of the layout.
  const idsOn = (tab) => app.idsOf(tab).filter((id) => id !== CT.DOCKED);
  // Part id's data for the project in view (the one steered, or the one the page is filtered to), or null; null too
  // while the part lacks that project (app.lacks: its GET part not answered), as the project's panels wait then.
  const read = (id) => { const d = app.lacks(id) ? null : app.partData(id); return d ? app.project(d) : null; };
  // ---- the address and the panels in view ----
  function fromAddress() {
    let hash = '', q = new URLSearchParams();
    try { hash = decodeURIComponent(window.location.hash.slice(1)); q = new URL(window.location.href).searchParams; } catch { /* a page opened from a file */ }
    return route(app.tab, app.param('view'), hash, { notesOf: q.has('notesOf'), notes: q.has('notes'), declined: q.has('declined'), list: q.get('list'), ids: idsOn(app.tab) });
  }
  // The address of the view in view, as a new place in Back (push) or in place of the one there. set: a jump's
  // one-time ask (app.js's params), put in that address alone.
  function write(push, set) {
    let to;
    try {
      to = addressOf(window.location.href, cur.dest, cur.sub);
      if (set) { const u = new URL(to); app.setParams(u, set); to = u.toString(); }
    } catch { return; }
    if (to === window.location.href) return;
    try { window.history[push ? 'pushState' : 'replaceState']({ tab: destOf(cur.dest)[2], view: cur.sub }, '', to); } catch { /* the view then lasts for this visit */ }
  }
  // The panels of the view in view show; the tab's others are marked data-ct-off (ct-shell.css hides them) and
  // aria-hidden, and the page root carries the active destination and sub-view.
  function markView() {
    byId('main-col')?.removeAttribute('data-drawn');
    const tab = destOf(cur.dest)[2], ids = idsOn(tab), on = new Set(shownPanels(cur.dest, cur.sub, ids));
    ids.forEach((id) => {
      const p = app.panels.get(id);
      if (!p) return;
      app.setAttr(p.el, 'data-ct-off', on.has(id) ? null : '');
      app.setAttr(p.el, 'aria-hidden', on.has(id) ? null : 'true');
    });
    document.documentElement.dataset.ctDest = cur.dest;
    document.documentElement.dataset.ctSub = cur.sub || '';
    return { tab, ids, on };
  }
  function apply(openParams, auto = false) {
    const { tab, ids, on } = markView();
    term.syncTermView(openParams);
    app.pruneStale(null);
    if (cur.sub) last[cur.dest] = cur.sub;
    // Keep ?dock=open across the initial auto-open redirect to Terminal (e.g. Web Push jumps) unless the user acted.
    const requestedOpen = (dock.at === null || (auto && !userMoved && dock.open)) && app.param('dock') === 'open';
    Object.assign(dock, CT.dockMove(dock, cur.dest));
    if (requestedOpen) dock.open = true;
    else if (dock.open && fullScreenDock()) showDock(false);
    // Panels hidden behind data-ct-off leave view too (as app-layout.js does for hidden, collapsed or other-tab panels).
    if (tab === app.tab) {
      ids.forEach((id) => {
        if (on.has(id)) return;
        const p = app.panels.get(id);
        if (p && typeof p.mod.away === 'function') {
          try { p.mod.away(); } catch { /* the view is applied all the same */ }
        }
      });
    }
    healthView();
    testsView();
    healsView();
    if (cur.dest === 'plan') syncPlan(true);
    if (DA.projectWizard && typeof DA.projectWizard.redraw === 'function') DA.projectWizard.redraw();
    if (DA.rulesAutomations && typeof DA.rulesAutomations.redraw === 'function') DA.rulesAutomations.redraw();
    // Panels of the active tab deferred while hidden under data-ct-off draw immediately once shown again (unless collapsed).
    if (tab === app.tab) {
      ids.forEach((id) => {
        if (!on.has(id)) return;
        const p = app.panels.get(id);
        if (p && p.dirty && !p.body.hidden) app.draw(p, app.last ? app.last.panels[app.partOf(id)] : p.later);
        else if (p && !p.body.hidden && p.state === 'ready' && typeof p.mod.wake === 'function') p.mod.wake(p.body, p.ctx);
      });
    }
    app.arrangeSoon();
  }
  // The Tests panel draws the parts of the Tests view in view (CT.testsParts; parts/tests-rows.js reads the view from
  // the page's root): it is drawn again when they change. A view that does not show the panel (Diff Scan) is kept
  // too, as a snapshot or redrawAll() there draws every part: the return to a Tests view draws the panel again when
  // the body shows other parts. testsWas: the parts of the view in view at the last call; testsBody: the parts the
  // body showed then; testsDraws: p.draws after that draw (incremented by drawBody, not keptThrough).
  let testsWas = null, testsBody = null, testsDraws = 0;
  function testsView() {
    const now = CT.testsParts(cur.dest, cur.sub), p = app.panels.get('tests'), was = testsWas;
    testsWas = now;
    if (!p || !p.ctx) return;
    // A body draw since the last call drew the body under the view then (was); with none, the body is the one it was.
    const body = p.draws !== testsDraws ? was : testsBody;
    testsBody = body; testsDraws = p.draws;
    // The return to Suite reset from another destination draws it again too, though the body shows its parts: that
    // open asks for a new report (parts/tests-reset.js ask()).
    if (!now || (now === body && !(was !== now && now.includes('reset')))) return;
    // A body kept through a failed read (its note: app-feed.js keptThrough) shows another view's parts: drawn as the
    // error it is, not kept again under this view.
    if (p.note) p.state = 'error';
    p.ctx.redraw();
    testsBody = now; testsDraws = p.draws;
  }
  // The Self-heals panel draws one of its subribbon panes (parts/heals-page.js reads the view from the page's root
  // and records it on p.body.dataset.healsView / healsAudit): draw it again when the view or audit scanner changes,
  // including after a failed read.
  function healsView() {
    const now = cur.dest === 'selfheals' ? cur.sub : null, p = app.panels.get('selfheals');
    if (!now || !p || !p.ctx) return;
    const audit = now === 'audits' ? (app.param('audit') || '') : '';
    if (p.body.dataset.healsView === now && (now !== 'audits' || p.body.dataset.healsAudit === audit)) return;
    if (p.note) p.state = 'error';
    p.ctx.redraw();
  }
  // The Health panel shows the tab of the view in view (CT.healthTab; parts/health-tuning.js reads the view from the
  // page's root): it is drawn again when that tab changes, so Performance's live reads stop when its view is left.
  let healthWas = null;
  function healthView() {
    const now = CT.healthTab(cur.dest, cur.sub), p = app.panels.get('health');
    if (now === healthWas) return;
    healthWas = now;
    // Drawn in its every state: with no Health reading, or one that failed, AI CLIs, Performance and Machine Tuning still read
    // their own data (panels/health.js empty and error draw the tabs too).
    if (p && p.ctx) p.ctx.redraw();
  }
  // The System badge counts the checks of the Health panel as drawn last (healthCounts), but app.js draws only the
  // panels shown on the tab in view, and a collapsed or data-ct-off panel when it opens: each snapshot and part draws
  // Health here too when it is on another tab, collapsed or hidden under data-ct-off, from the part the page holds (a
  // part drawn already draws nothing again).
  function keepHealth() {
    const p = app.panels.get('health');
    if (!p || !app.last || (app.tabOf('health') === app.tab && !p.body.hidden && !p.el.hasAttribute('data-ct-off'))) return;
    app.draw(p, app.last.panels[app.partOf('health')], true);
  }
  // The same at each 1 s tick: app.js ticks only the panels shown on the tab in view, and a lost feed brings no part, so
  // Health is ticked here on another tab or while hidden under data-ct-off (its Data row turns failing 90 s after the
  // host's last beat), and drawn when its tick asked for a draw that its collapse or data-ct-off put off (dirty).
  function tickHealth() {
    const p = app.panels.get('health');
    if (!p || p.state !== 'ready' || typeof p.mod.tick !== 'function') return;
    if (app.tabOf('health') !== app.tab || p.el.hasAttribute('data-ct-off')) {
      try { p.mod.tick(p.body, p.ctx); } catch { /* the next part that differs draws the panel whole */ }
    }
    if (p.dirty) keepHealth();
  }
  // A view of Rules or Benchmarks picked while it is in view (was: the tab before): parts/rules-studio.js and
  // panels/bench.js read the view from the address at their draw, and app.js draws no panel for a tab that stays.
  function viewChanged(was) { if ((was === 'rules' || was === 'bench') && app.tab === was) app.redrawAll(); }
  function go(dest, sub, push = true, auto = false, openParams = null, set = null) {
    const d = destOf(dest), was = app.tab;
    if (!d || (dest === 'terminal' && !term.isOn())) return;
    if (!auto) { userMoved = true; autoOpenTerm = false; }
    cur = { dest, sub: subOf(dest, sub) ? sub : firstSub(dest) };
    write(push, set);
    markView();
    jumping = true;
    try { base.setTab(d[2], false); } finally { jumping = false; }
    viewChanged(was);
    apply(openParams, auto);
    const v = subOf(cur.dest, cur.sub);
    draw();
    if (!auto && cur.dest === 'terminal') term.focusTermFrame();
    app.say(v ? `${d[1]}: ${v[1]}` : d[1]);
  }
  function sync() { cur = fromAddress(); write(false); apply(); draw(); }
  // A jump to panel id: the address of its destination's view is written first (a new place in Back), so the tab's
  // panels and Rules' own views are drawn for it; then app.js scrolls to it and gives it the focus (run()). set: the
  // jump's one-time ask for the new address (goTo's: ?view= picks the view it lands on, ?rule=), put in that address
  // alone as it is pushed (write), never in the address it left, so Back returns to that view (also when the address
  // names the view); run(set) when no view shows the panel.
  function jump(id, run, set) {
    userMoved = true; autoOpenTerm = false;
    const tab = app.tabOf(id), at = landing(id, tab, idsOn(tab), set && set.view), was = app.tab;
    if (at) { cur = at; write(true, set); apply(); viewChanged(was === tab ? was : null); }
    jumping = true;
    try { run(at ? undefined : set); } finally { jumping = false; }
    if (!at) sync(); else draw();
  }
  // app.js's setTab, goTo, drawTabs and tick, wrapped. The parts of app.js and the panels call them by their names
  // in app (a panel's link to another tab, the machine head's Raise the limit), so the destination follows each jump.
  // A call inside the part that has the function is not wrapped: app-feed.js's tiles call its own goTo (onTile), and
  // app-feed.js / app-tabs.js run drawHead() right before drawTabs(), which is the shell's moment to draw once the
  // machine head and overlays are updated.
  function wraps(given) {
    app = given;
    base = { setTab: app.setTab, goTo: app.goTo, drawTabs: app.drawTabs, tick: app.tick, params: app.params, panelHref: app.panelHref };
    return {
      setTab(t, push, set) { if (started && !jumping) { userMoved = true; autoOpenTerm = false; } base.setTab(t, push, set); if (started && !jumping) sync(); },
      // A view of the destination in view set in the address by a panel (Rules' own bar, its summary tiles and its
      // search) shows that view's panels. A view set before a panel's jump to another tab is left to that jump.
      params(set) {
        base.params(set);
        if (!started || jumping || !set) return;
        const hasView = Object.prototype.hasOwnProperty.call(set, 'view');
        const hasAudit = Object.prototype.hasOwnProperty.call(set, 'audit');
        if (!hasView && !hasAudit) return;
        if (set.view) { userMoved = true; autoOpenTerm = false; }
        const at = fromAddress();
        const sameSub = at.sub === cur.sub && !(hasAudit && cur.dest === 'selfheals' && cur.sub === 'audits');
        if (at.dest !== cur.dest || sameSub) { if (set.view && at.dest === cur.dest) term.syncTermView(); return; }
        userMoved = true; autoOpenTerm = false;
        cur = at;
        apply();
        draw();
      },
      // A jump to the panel of the Action Dock shows the dock, and leaves the view as it is.
      goTo(id, set) { if (started && id === CT.DOCKED && docked()) showDock(true); else if (started && app.modules.has(id)) jump(id, (s) => base.goTo(id, s), set); else base.goTo(id, set); },
      // A panel's link (a click with a key held opens it: Release's Open the Diff Scan) is this page's address of the
      // view that shows the panel, as a tile's (CT.tileHref), not app-feed.js's index.html one. Rules and Benchmarks
      // pick their own views (no firstSub): their link names none, and a caller adds its own ?view= (needs.js, heals-page.js).
      panelHref(id) {
        const was = base.panelHref(id);
        if (!app.modules.has(id)) return was;
        const tab = app.tabOf(id), at = landing(id, tab, idsOn(tab));
        try {
          const u = new URL(was, window.location.href);
          u.pathname = new URL(window.location.href).pathname;
          return CT.tileHref(u.toString(), id, tab, at && firstSub(at.dest) ? at : null);
        } catch { return was; }  // a page opened from a file
      },
      // Whether the project chip opens a choice for the current view (steerFacts is the one source of this fact).
      steering: () => Boolean(byId('steer') && steerFacts(started && destOf(cur.dest)[2] === app.tab ? cur : fromAddress())),
      steer: (repo) => { if (typeof repo === 'string' && app.repoNames().includes(repo)) steer(repo); },
      terminalsOn: () => term.isOn(),
      termsWaiting: () => term.waitingCount(),
      drawTabs() { base.drawTabs(); if (started) { keepHealth(); draw(); } },
      // The badges too: a panel's tick can draw it again (Health's Data row turns failing as it ages: tickHealth). A
      // page in a background tab draws nothing, as app.js's tick: the next tick once it is shown draws them.
      tick() { base.tick(); if (started && !document.hidden) { tickHealth(); term.refreshIfDue(); drawNav(); drawSub(); drawAlerts(); } },
    };
  }
  // A tile of the KPI ribbon (its own click, in app-feed.js, opens its panel): the address of the panel's view is
  // written before that click (capture, on #stats), as a jump does; the shell draws after it (on #kpi-strip). A first
  // tap on a tile with words to say (a figure that leaves something out, or a dash: app-feed.js tileWords()) only says
  // them, and a click with a key held opens the tile's link (tileLinks()): neither moves the destination.
  let tiling = false;  // a tile's click jumps
  function onTileBefore(e) {
    const a = e.target.closest('a.stat'), t = a && app.headMod && app.headMod.tiles.find((x) => x.key === a.dataset.stat);
    if (!t || !plain(e) || !app.modules.has(t.panel)) return;
    const gap = a.querySelector('.stat-gap'), says = a.dataset.known === 'false' || a.classList.contains('stat-partial');
    if (says && gap && gap.hidden) return;
    // The Needs you tile hides or shows the Action Dock (the mockup's: M5983), in place of app-feed.js's jump.
    if (t.panel === CT.DOCKED && docked()) { e.preventDefault(); e.stopPropagation(); showDock(!dock.open); return; }
    const tab = app.tabOf(t.panel), at = landing(t.panel, tab, idsOn(tab)), was = app.tab;
    if (!at) return;
    tiling = true;
    userMoved = true; autoOpenTerm = false;
    cur = at;
    write(true);
    apply();
    viewChanged(was === tab ? was : null);
    jumping = true;
  }
  function onTileAfter() {
    if (!tiling) return;
    tiling = false;
    jumping = false;
    draw();
  }
  // Each tile's link is v2's address of the view that shows its panel (app-feed.js gives index.html's).
  function tileLinks() {
    (app.headMod ? app.headMod.tiles : []).forEach((t) => {
      const a = document.querySelector(`#stats a.stat[data-stat="${t.key}"]`);
      if (!a || !app.modules.has(t.panel)) return;
      const tab = app.tabOf(t.panel);
      try { app.setAttr(a, 'href', CT.tileHref(window.location.href, t.panel, tab, landing(t.panel, tab, idsOn(tab)))); } catch { /* a page opened from a file */ }
    });
  }
  // ---- the strip: the destinations, Scope, Machine Pulse and Needs you ----
  function buildNav() {
    byId('top-nav').replaceChildren(...DESTS.map(([k, name]) => {
      const b = h('button', 'nav-btn'), badge = h('span', 'nav-badge');
      b.type = 'button'; b.id = `nav-${k}`; b.dataset.nav = k; badge.hidden = true;
      b.append(h('span', 'nav-name', name), badge);
      return b;
    }));
  }
  // System's badge and its Health Status figure: the checks failing (a fault or a warning) in the Health panel as it
  // was drawn last (panels/health.js keeps the count on its body), as the mockup counts them. It is no module
  // attention(), which would add them to the Overview tab's count and the page's title, and never to Needs you.
  const healthCounts = () => {
    const p = app.panels.get('health');
    return p && p.state === 'ready' ? CT.healthCounts(p.body.dataset) : { faults: 0, warnings: 0, total: 0 };
  };
  // The spoken words of a badge that does not count what needs you (the others: app-tabs.js countSaid()).
  const SAID = { terminal: (n) => `${n} running`, live: (n) => `${n} paused`, tests: (n) => `${n} test ${n === 1 ? 'file' : 'files'} flaky or slower than usual`, telemetry: (_, hc) => CT.healthSaid(hc.faults, hc.warnings) };
  function drawNav() {
    const nav = byId('top-nav'), m = app.machinePart(), t = read('tests'), hc = healthCounts();
    const got = CT.badges({ terms: term.count(), waitingCount: term.waitingCount(), projects: m && m.projects, paused: (m !== null && app.machineState() === 'paused') || limited(),
      files: t?.tests?.files, warnings: t?.testSummary?.warnings, heals: app.attention('selfheals'), faults: hc.faults, healthWarnings: hc.warnings, rules: app.attention('rules') });
    const density = document.documentElement.dataset.density || '', isNarrow = narrow(1100);
    if (!keyed(nav, [cur.dest, got, hc, term.isOn(), term.count(), density, isNarrow, window.innerWidth])) return;
    DESTS.forEach(([k, name, tab]) => {
      const b = byId(`nav-${k}`), badge = b.querySelector('.nav-badge'), [n, tone] = got[k] || [0, 'warn'];
      if (k === 'terminal') app.setHidden(b, !term.isOn());
      b.classList.toggle('active', k === cur.dest);
      app.setAttr(b, 'aria-current', k === cur.dest ? 'page' : null);
      app.setAttr(badge, 'class', `nav-badge ${tone}`);
      const waiting = k === 'terminal' && n && tone === 'warn';
      app.setText(badge, waiting ? `${n} waiting` : n ? String(n) : '');
      app.setHidden(badge, !n);
      app.setAttr(b, 'aria-label', waiting ? `Terminal: ${n} waiting for input` : n && SAID[k] ? `${name}: ${SAID[k](n, hc)}` : app.countSaid(name, tab, n));
    });
    TOP.navFit(cur.dest, isNarrow);
  }
  // A tile of the KPI ribbon read as head.js reads it ({value, fmt, left, ...}), or null.
  function tileRead(key) {
    const t = app.headMod && app.headMod.tiles.find((x) => x.key === key);
    try { return t ? t.read(app.partData, { money: app.money }) : null; } catch { return null; }
  }
  // Keyed: the pill is drawn again only when what it shows changed.
  function keyed(el, parts) {
    const key = JSON.stringify(parts);
    if (el.dataset.key === key) return false;
    el.dataset.key = key;
    return true;
  }
  // On phones keep Show and the count in the accessible name so the label fits.
  function drawScope() {
    const b = byId('pill-scope'), repos = app.repoNames(), one = app.projectOnly(), sorted = app.projectSort(), phone = narrow(700);
    const label = one || 'All projects', name = one || `${label} (${repos.length})`;
    app.setHidden(b, repos.length <= 1);
    if (!keyed(b, [repos, one, sorted, phone])) return;
    b.replaceChildren(...(phone ? [h('span', 'scope-name', label), h('span', 'scope-arrow', '▾')] : [h('span', 'ct-muted', 'Show:'), h('span', null, name)]));
    if (phone) b.setAttribute('aria-label', `Show: ${name}${sorted ? ', sorted' : ''}`); else b.removeAttribute('aria-label');
    if (sorted) b.append(h('span', 'nav-badge info', 'Sorted'));
  }
  // The machine head (head.js, in Machine Pulse) says the state: its chip, and its Raise the limit link while the
  // all-projects daily limit holds the picks.
  const headEl = () => byId('machine-head');
  const limited = () => Boolean(headEl().querySelector('[data-act="machine-raise"]'));
  // The pill's figures: the machine slots in use (of its cap), and today's cost of every project (of the all-projects
  // daily limit), as the Cost today tile reads it.
  function pulseFigures(m) {
    const c = tileRead('today') || { value: null };
    return {
      slots: !m || !num(m.used) ? '—' : num(m.cap) ? `${m.used}/${m.cap}` : String(m.used),
      cost: num(c.value) ? (c.fmt || app.money)(c.value) : '—',
      day: m && num(m.dayUsd) && m.dayUsd > 0 ? ` / ${app.money(m.dayUsd)}` : '',
      left: c.left || '',
      said: c.said || '',
    };
  }
  function drawPulse() {
    const b = byId('pill-pulse'), m = app.machinePart(), chip = headEl().querySelector(':scope > .chip');
    const pip = upd.pipInfo();
    const baseTone = (chip && (/chip-(ok|warn|bad)/.exec(chip.className) || [])[1]) || 'warn';
    const tone = pip && pip.dotTone && (pip.dotTone === 'bad' || (pip.dotTone === 'warn' && baseTone === 'ok')) ? pip.dotTone : baseTone;
    const word = !m || !chip ? 'Not read' : limited() ? 'Limit paused' : chip.textContent;
    const { slots, cost, day, left, said: costSaid } = pulseFigures(m), said = headEl().querySelector('.machine-slots');
    app.setAttr(b, 'title', [app.answerer() === 'the build machine' ? 'Build machine' : 'This machine', said ? said.dataset.said || '' : '', left, costSaid].filter(Boolean).join(' · '));
    if (!keyed(b, [tone, word, slots, cost, day, left, pip])) return;
    b.replaceChildren(h('span', `pulse-dot ${tone}`), h('span', 'ct-mono pulse-word', word), h('span', 'ct-dim', '·'), h('span', 'ct-mono', `${slots} slots`),
      h('span', 'ct-dim', '·'), h('span', 'ct-mono', `${cost}${day}`));
    if (left) { const mark = h('span', 'pulse-left'); mark.append(app.icon('warn')); b.append(mark); }
    const pipEl = upd.makePipEl(pip);
    if (pipEl) b.append(pipEl);
    b.setAttribute('aria-label', `Machine Pulse: ${word}, ${slots} slots, ${cost}${day} today${pip ? `, ${pip.label}` : ''}`);
  }
  // What needs you in the project Scope shows: head.js's Needs you tile over each part as its panel shows it.
  function needsCount() {
    const t = app.headMod && app.headMod.tiles.find((x) => x.key === 'needs');
    return t ? CT.needsCount((part) => t.read(part, { money: app.money }), app.partData, (id, d) => (app.modules.has(id) ? app.shownData(app.modules.get(id), d) : d)) : null;
  }
  function drawNeeds() {
    const b = byId('pill-needs'), n = needsCount();
    // Wait for the project list before trusting a count filtered by the address.
    if (dock.pending && n !== null && !app.lacks(CT.DOCKED) && (!app.param('project') || app.partData('machine'))) {
      dock.pending = false;
      if (n > 0 && !fullScreenDock()) Object.assign(dock, CT.dockMove({ open: true, at: null }, cur.dest));
    }
    if (!keyed(b, [n])) return;
    b.classList.toggle('zero', n === 0);
    b.classList.toggle('unread', n === null);
    b.replaceChildren(app.icon(n === null ? 'quiet' : n ? 'bad' : 'ok'), h('span', null, 'Needs you'), h('span', 'ct-mono', fig(n)));
    b.setAttribute('aria-label', n === null ? 'Needs you: not read' : `Needs you: ${n}`);
  }
  // ---- the alert strip, the view ribbon and the page heading ----
  const alerts = CT_ALERTS.create({ app: () => app, byId, headEl, limited, toggle, keyed, upd: () => upd });
  const restartFeed = (btn, focus, page, onShow) => alerts.restartFeed(btn, focus, page, onShow);
  const drawAlerts = () => alerts.drawAlerts();
  // The count a panel's head shows (app-feed.js putCount()), or null.
  const panelCount = (id) => { const p = app.panels.get(id); return p && p.count && !p.count.hidden && p.count.textContent !== '' ? p.count.textContent : null; };
  // The count Rules' own bar gives view k (parts/rules-studio.js, its buttons hidden here: ct-shell.css), or null.
  // Its buttons are named by data-act: they have no id (a lookup by #rules-view-<k> found none, so no Rules view had a figure).
  const rulesCount = (k) => { const c = document.querySelector(`#rules-subnav [data-act="rules-view-${k}"] > .panel-count`); return c && c.textContent !== '' ? c.textContent : null; };
  // Rules with no view in the address: the view parts/rules-studio.js shows.
  const activeSub = () => cur.sub || (cur.dest === 'rules' && app.grid.dataset.rulesView) || null;
  // A link can arrive before the first plan list. Once it arrives, the page owns changes
  // from opening a saved plan, starting a run or losing the selected plan.
  let planFlow, pendingPlanAddress = false;
  function syncPlan(address) {
    // A project switch also loads a list. Only replay an actual navigation.
    pendingPlanAddress = address && !planFlow?.ready;
    if (!planFlow?.ready) return drawSub();
    const { active, steps, planId } = planFlow;
    // An entry a File link opened (followLink() of parts/plan-page.js) opens File again with its tab off, for its plan alone.
    const linked = planId !== null && window.history.state?.planFile === planId;
    if (address && cur.sub !== active && (!steps[cur.sub].off || linked)) return planFlow.open(cur.sub);
    if (cur.sub !== active) {
      cur.sub = last.plan = document.documentElement.dataset.ctSub = active;
      write(!address);
    }
    drawSub();
    drawTitle();
  }
  DA.planTabs = (flow, open) => {
    planFlow = flow && { ...flow, open };
    if (started && !jumping && cur.dest === 'plan') syncPlan(pendingPlanAddress);
  };
  function drawSub() {
    const on = activeSub();
    const el = byId('subribbon'), subs = subsOf(cur.dest).filter(([k]) => k !== 'add-project' || upd.isAdmin()), repos = app.repoNames(), one = app.projectOnly(), m = app.machinePart();
    const figs = CT.subFigures(cur.dest, { count: panelCount, read, rules: rulesCount,
      cliUpdates: cur.dest === 'telemetry' && DA.use('health-clis', {}).count(read('health')?.cliVersions), faults: healthCounts().total, money: app.money, one });
    app.setHidden(el, !subs.length);
    const steps = cur.dest === 'plan' && planFlow?.steps;
    if (!keyed(el, [cur.dest, on, subs.length, figs, steps, repos, one, m && m.host])) return;
    if (!subs.length) { el.replaceChildren(); return; }
    const tabs = h('div', 'sub-tabs');
    tabs.setAttribute('role', 'tablist'); tabs.setAttribute('aria-label', `${destOf(cur.dest)[1]} views`);
    subs.forEach(([k, label, , more]) => {
      const b = h('button', `sub-tab${k === on ? ' active' : ''}`, k === 'add-project' ? `+ ${label}` : label);
      if (more) b.append(h('span', null, ` ${more}`));
      b.type = 'button'; b.dataset.sub = k; b.id = `sub-${k}`; b.tabIndex = k === on || (!on && k === subs[0][0]) ? 0 : -1;
      b.setAttribute('role', 'tab'); b.setAttribute('aria-selected', String(k === on));
      if (cur.dest === 'plan') {
        const step = steps?.[k];
        b.disabled = !step || Boolean(step.off);
        if (step) {
          b.id = step.id;
          if (step.title) b.title = step.title;
          if (step.done) b.classList.add('done');
          if (k === on) b.setAttribute('aria-current', 'step');
          figs[k] = step.count;
        }
      }
      if (figs[k] !== undefined) b.append(h('span', 'sub-count', String(figs[k])));
      tabs.append(b);
    });
    const fleet = h('div', 'ct-row sub-fleet');
    fleet.append(h('span', null, one ? `Filtered to ${one}` : `Fleet: ${repos.length ? repos.join(' · ') : '—'}`), h('span', 'ct-dim', '|'), h('span', 'ct-mono', m && m.host ? m.host : '—'));
    // A live count that changed draws the tabs again: the focus goes to the new copy of the view tab it was on.
    const was = el.contains(document.activeElement) ? document.activeElement.dataset.sub : null;
    const left = el.querySelector('.sub-tabs')?.scrollLeft;
    el.replaceChildren(tabs, fleet);
    TOP.fitTabs(left);
    const again = was ? tabs.querySelector(`[data-sub="${was}"]`) : null;
    if (again) DASH_FOCUS.focusQuiet(again);
  }
  // On a view with a panel that holds one project, while every project is shown: the project those panels show, picked
  // here (?repo=) apart from Show's filter, which Filter whole Board sets to it.
  function steerFacts(at = cur) {
    const d = destOf(at.dest), repos = app.repoNames();
    // Setup and Schedules edit or view the Rules project without displaying the Rules panel.
    const view = at.dest === 'rules' && (at.sub === 'setup' || at.sub === 'automations') ? 'rules' : at.sub;
    const ones = shownPanels(at.dest, view, idsOn(d[2])).filter((id) => app.modules.has(id) && app.holdsOne(app.modules.get(id)));
    if (app.projectOnly() || repos.length < 2 || !ones.length) return null;
    const held = app.partData(app.partOf(ones[0]));
    return { repos, now: CT.steered(app.param('repo'), repos, held && held.repo) };
  }
  function steer(repo) {
    app.params({ repo, plan: null });  // a plan link not answered yet names a plan of the project left
    app.refollow();
    app.askParts();
    app.redrawAll();
    app.say(`Steering ${repo}`);
  }
  function drawTitle() {
    const view = cur.dest === 'benchmarks' ? app.grid.querySelector('.bench-page')?.dataset.page : activeSub();
    app.setText(byId('page-title'), CT.pageTitle(cur.dest, view || cur.sub));
  }
  // Move the live count so local panel redraws also update the page heading.
  let counted = null;
  function drawPage() {
    const s = steerFacts(), pop = byId('steer'), pick = byId('page-scope'), label = byId('page-project');
    drawTitle();
    const ids = shownPanels(cur.dest, activeSub(), idsOn(app.tab));
    const panel = ids.length === 1 ? app.panels.get(ids[0]) : null;
    if (panel !== counted) {
      if (counted) counted.heading.after(counted.count);
      if (panel) byId('page-title').after(panel.count);
      counted = panel;
    }
    app.setText(byId('page-area'), cur.dest.toUpperCase());
    app.setHidden(pick, !s);
    app.setHidden(label, Boolean(s));
    // Rules and Trim Tests show one project, so with one project on the Board its name is the scope.
    const repos = app.repoNames(), one = ids.length === 1 && (ids[0] === 'rules' || (cur.dest === 'tests' && activeSub() === 'trim'));
    const only = repos.length === 1 && one ? repos[0] : null;
    app.setText(s ? pick : label, s ? s.now : app.projectOnly() || only || 'All projects');
    if (!keyed(pop, [cur.dest, cur.sub, s])) return;
    if (OV.shows(pop)) OV.close(true);
    if (!s) { pop.replaceChildren(); return; }
    const body = h('div', 'sheet-body'), all = h('button', 'btn btn-quiet', `Filter whole Board to ${s.now}`);
    s.repos.forEach((r) => body.append(scopeButton(r, '', r === s.now, true)));
    all.type = 'button'; all.dataset.act = 'steer-filter';
    all.addEventListener('click', () => { OV.close(true); app.setProject(s.now); });
    body.append(all);
    pop.replaceChildren(body);
  }
  function draw() {
    drawNav(); drawScope(); drawPulse(); drawNeeds(); drawDock(); drawSub(); drawPage(); drawAlerts(); TOP.place(narrow); tileLinks();
    if (OV.shows(byId('pulse-pop')) && !byId('pulse-more').contains(document.activeElement)) drawPulseMore();
    if (OV.shows(byId('scope-pop'))) drawScopePop();
    upd.renderIfOpen();
    window.CT_MARK_DRAWN(app, cur, shownPanels(cur.dest, cur.sub, idsOn(app.tab)));
  }
  // ---- the popovers: Scope, Machine Pulse and Menu, and app.js's Preferences, in the overlay slot ----
  const POPS = { 'page-scope': ['steer'], 'pill-scope': ['scope-pop', () => drawScopePop()], 'pill-pulse': ['pulse-pop', () => drawPulseMore()], 'btn-mobile-menu': ['menu-pop', () => drawMenu()] };
  // keep: a popover that shows is drawn again, not closed.
  function toggle(id, keep = false) {
    const [pop, fill] = POPS[id];
    if (keep && OV.shows(byId(pop))) { fill(); return; }
    OV.popover(byId(id), byId(pop), fill);
  }
  // Preferences: its button shows and hides it (app.js wireCustomize), and the slot holds it while it shows. opener:
  // where Esc gives the focus back.
  function prefs(opener) {
    const sheet = byId('customize'), open = byId('customize-open');
    if (sheet.hidden) open.click();
    OV.follow(sheet, open, opener);
  }
  function popHead(title, side) {
    const el = h('div', 'sheet-head');
    el.append(h('span', 'ct-fw7', title));
    if (side) el.append(h('span', 'ct-mono ct-muted', side));
    return el;
  }
  function drawScopePop() {
    const repos = app.repoNames(), one = app.projectOnly(), m = app.machinePart() || {};
    const projects = new Map((Array.isArray(m.projects) ? m.projects : []).filter((p) => p && typeof p.repo === 'string').map((p) => [p.repo, p]));
    const list = h('div', 'ct-col pop-list'), body = h('div', 'sheet-body'), sort = h('label', 'ct-row pop-sort'), box = h('input');
    list.append(scopeButton(null, `${repos.length} repos`, !one));
    repos.forEach((r) => { const p = projects.get(r); list.append(scopeButton(r, p ? `${fig(p.used)}/${fig(p.cap)} · ${DA.stateLabel(String(p.state || 'not read'))}` : '', one === r)); });
    if (upd.isAdmin()) {
      const add = h('button', 'btn btn-quiet pop-row', 'Add project');
      add.type = 'button'; add.dataset.act = 'add-project';
      add.addEventListener('click', () => { OV.close(false); DA.openAddProject(); });
      list.append(add);
    }
    box.type = 'checkbox'; box.checked = app.projectSort(); box.dataset.act = 'psort';
    box.addEventListener('change', () => app.setProjectSort(box.checked));
    sort.append(box, h('span', null, 'Sort every multi-project list by project'));
    body.append(list, sort);
    app.patch(byId('scope-pop'), [popHead('Project scope and sort', `${repos.length} projects`), body]);
  }
  function scopeButton(repo, side, on, local = false) {
    const b = h('button', `btn ${on ? 'btn-primary' : 'btn-quiet'} pop-row`);
    b.type = 'button'; b.dataset.act = local ? 'steer-project' : 'scope'; b.dataset.project = repo || '';
    b.setAttribute('aria-pressed', String(on));
    b.append(repo ? app.tag(repo) : h('span', null, 'All projects'), h('span', 'ct-mono', side));
    b.addEventListener('click', () => { OV.close(true); if (local) steer(repo); else app.setProject(repo); });
    return b;
  }
  function between(title, side) {
    const el = h('div', 'ct-between');
    el.append(h('span', 'ct-fw6', title));
    if (side) el.append(side);
    return el;
  }
  // A meter of pct percent (null: not read), with a mark at mark percent: the widths are CSSOM writes (el.style).
  DA.meter = function meter(pct, mark, tone, said) {
    const el = h('div', 'ct-meter'), fill = h('div', `ct-meter-fill ${tone}`);
    el.setAttribute('role', 'img'); el.setAttribute('aria-label', said);
    fill.style.width = `${num(pct) ? Math.max(0, Math.min(100, pct)) : 0}%`;
    el.append(fill);
    if (num(mark)) { const at = h('div', 'ct-meter-mark'); at.style.left = `${mark}%`; el.append(at); }
    return el;
  };
  function limitBlock(m) {
    const el = h('div', 'pulse-block'), day = num(m.dayUsd) && m.dayUsd > 0 ? m.dayUsd : null, held = limited();
    const go = h('button', `btn ${held ? 'btn-primary' : 'btn-quiet'}`, held ? 'Raise or turn off the limit' : 'Manage limit');
    go.type = 'button'; go.dataset.act = 'pulse-limit';
    // The jump lands on Rules' All projects view, which shows the limit's panel (jump()).
    go.addEventListener('click', () => { OV.close(false); app.goTo('machine-all'); });
    el.append(between('All-projects daily dollar limit', go));
    if (!day) { el.append(h('p', 'ct-muted', 'Off: no project waits for an all-projects limit.')); return el; }
    const c = tileRead('today') || { value: null }, pct = num(c.value) ? Math.round((c.value / day) * 100) : null;
    const spent = num(c.value) ? `Today ${(c.fmt || app.money)(c.value)} of ${app.money(day)} (${pct}%).` : `Today's spend is not priced, of ${app.money(day)}.`;
    // The pause mark is All projects' own (panels/machine.js PAUSE_AT); none when that panel file is not loaded.
    const R = window.DASH_MACHINE_RULES, at = R && num(R.PAUSE_AT) ? R.PAUSE_AT : null, mark = at === null ? null : Math.round(at * 100);
    el.append(DA.meter(pct, mark, held ? 'warn' : 'ok', `${num(pct) ? `${pct}%` : 'not read'} of the all-projects daily limit${at === null ? '' : `; the pause comes at ${mark}%`}`));
    // While the limit holds the picks, the machine head above says why, with its spend rule.
    if (!held) el.append(h('p', 'ct-mono ct-muted', at === null ? spent : `${spent} Pause comes at ${app.money(day * at)}.`));
    return el;
  }
  // The weekly limit of the account the cards run on, against the weekly-limit guard of that reading's own project
  // (parts/ct-shell-rules.js weekly()).
  function weeklyBlock(m) {
    const el = h('div', 'pulse-block'), hp = app.partData('health'), R = window.BELT_RULES;
    const rows = R && R.weeklyMeters ? R.weeklyMeters(m, app.partData('board'), hp, app.partData('belt')?.cards, null, window.DASH_APP.use('seat-menus', {})) : [];
    if (!rows.length) { el.append(between('Claude weekly limit used', h('span', 'ct-mono', 'Not read'))); return el; }
    rows.forEach((r) => {
      const g = r.guard, old = r.readAt && DA.oldReading(r.readAt), hasWeek = num(r.pct), hasFive = !hasWeek && num(r.fiveHourPct), val = hasWeek ? r.pct : hasFive ? r.fiveHourPct : null, raw = hasWeek && num(r.rawPct) ? r.rawPct : val;
      el.append(between(r.label, h('span', 'ct-mono', hasWeek ? `${r.pct}%${g !== null ? ` / guard ${g}%` : ''}` : hasFive ? `${r.fiveHourPct}% (5h)` : 'Not read')));
      if (val !== null) el.append(DA.meter(val, hasWeek ? g : null, hasWeek && g !== null && raw >= g ? 'bad' : old || r.error || (hasFive && val >= 90) ? 'warn' : 'ok', `${val}% of the ${r.shortLabel} ${hasFive ? 'five-hour' : 'weekly'} limit used${hasWeek && g !== null ? `; the guard pauses at ${g}%` : ''}`));
      if (val !== null && (old || r.error)) el.append(between('Old reading', r.readAt ? app.since(r.readAt, ' ago') : '—'));
      if (r.error) el.append(between('Status', r.error));
    });
    return el;
  }
  function projectsBlock(m) {
    const el = h('div', 'pulse-block'), list = h('div', 'ct-col');
    (Array.isArray(m.projects) ? m.projects : []).filter((p) => p && typeof p.repo === 'string').forEach((p) => list.append(projectRow(p)));
    el.append(h('div', 'ct-fw6', 'Projects on this machine'), list);
    return el;
  }
  // One project's quick pause: Pause after current, or Resume, as its own record says (mode; else its state).
  function projectRow(p) {
    const row = h('div', 'ct-between pulse-project'), left = h('div', 'ct-row'), right = h('div', 'ct-row'), state = String(p.state || 'not read');
    const act = CT.projectAct(p), focus = `pulse-proj:${p.repo}:${act}`;
    left.append(app.tag(p.repo), app.chip(window.DASH_APP.stateLabel(state), state === 'running' ? 'ok' : state.startsWith('paused') ? 'warn' : 'bad'));
    const b = h('button', 'btn btn-quiet', act === 'pause' ? 'Pause' : 'Resume');
    b.type = 'button'; b.dataset.act = `project-${act}`; b.dataset.project = p.repo; b.dataset.focus = focus;
    b.setAttribute('aria-label', act === 'pause' ? `Pause ${p.repo} after current` : `Resume ${p.repo}`);
    b.onclick = () => quickPause(p.repo, act, b, focus);
    const costText = h('span', 'ct-mono ct-muted', `${fig(p.used)}/${fig(p.cap)} · ${num(p.todayUsd) ? app.money(p.todayUsd) : '—'}`);
    const split = window.DASH_APP.costSplitText?.(p.todayParts, { money: app.money });
    if (split) costText.title = split;
    right.append(costText, b);
    row.append(left, right);
    return row;
  }
  function quickPause(repo, act, btn = null, focus = `pulse-proj:${repo}:${act}`) {
    const af = window.ACT_FEEDBACK, key = `pulse:proj:${repo}`, who = app.answerer();
    if (af?.isRunning(key)) return;
    const doneWord = act === 'pause' ? 'Started' : 'Resumed';
    const handle = af?.start({
      key,
      focus,
      btn,
      page: 'Machine Pulse',
      running: act === 'pause' ? 'Pausing' : 'Resuming',
      done: doneWord,
      onShow: () => toggle('pill-pulse', true),
      onDraw: () => { if (OV.shows(byId('pulse-pop'))) drawPulseMore(); },
      onRetry: () => quickPause(repo, act, null, focus),
    });
    app.post('control', { action: act, args: [], repo }).then((r) => window.DASH_APP.textOrStatus(r).then((t) => {
      const said = String(t).trim();
      if (r.ok) {
        let rec = null;
        try { rec = JSON.parse(said); } catch { /* text answer */ }
        if (rec && typeof rec === 'object' && typeof rec.mode === 'string') DA.control.answered(null, repo, rec, DA.answeredAt(r), true);
        const msg = `${act === 'pause' ? `Paused ${repo} after current` : `Resumed ${repo}`}. The Board shows it in about a minute.`;
        handle?.ok({ doneText: doneWord, detail: msg, doneAction: { label: 'Undo', run: () => quickPause(repo, act === 'pause' ? 'resume' : 'pause') }, showToast: true });
        return;
      }
      handle?.fail({ reason: `Not changed: ${said || `${who} answered ${r.status}`}` });
    }), (e) => {
      handle?.fail({ reason: e?.localError || `Not changed: ${who} did not answer. Check it is on, then try again.` });
    });
  }
  function pauseMachine(act, back = false) {
    const mach = app.headMod && app.headMod.machine;
    if (mach && mach.key && window.ACT_FEEDBACK?.isRunning(mach.key)) return;
    const send = mach && mach.send;
    if (typeof send !== 'function' || !send(act, back, null, null, { focus: `machine-${act}` })) {
      OV.toast(`Not changed: ${app.answerer()} state is not ready.`, 'bad');
    }
  }
  // The feed's state as the status mark says it, and its restart: two clicks, as the costed restart is on index.html.
  function feedBlock() {
    const el = h('div', 'ct-between pulse-block'), left = h('div', 'ct-col'), b = h('button', 'btn', 'Restart feed');
    left.append(h('span', 'ct-fw6', 'Board\'s live feed'), h('span', 'ct-mono ct-muted', `State: ${byId('status').textContent.trim() || 'Loading'} · Updated ${byId('updated').textContent}`));
    b.type = 'button'; b.dataset.act = 'pulse-restart'; b.dataset.focus = 'pulse-restart';
    app.twice(b, 'spend', 'Click again to restart the Board\'s feed', () => restartFeed(b, 'pulse-restart', 'Machine Pulse', () => toggle('pill-pulse', true)));
    el.append(left, b);
    return el;
  }
  function drawPulseMore() {
    const m = app.machinePart() || {}, ver = upd.pulseBlock();
    byId('pulse-more').replaceChildren(limitBlock(m), ...(ver ? [ver] : []), weeklyBlock(m), projectsBlock(m), feedBlock());
    window.ACT_FEEDBACK?.sync?.(byId('pulse-more'));
  }
  function drawMenu() {
    const body = h('div', 'sheet-body'), item = (label, fn) => { const b = h('button', 'btn btn-quiet pop-row', label); b.type = 'button'; b.addEventListener('click', fn); return b; };
    const link = (label, href, blank) => { const a = h('a', 'btn btn-quiet pop-row', label); a.href = href; if (blank) { a.target = '_blank'; a.rel = 'noopener'; } return a; };
    const cmdk = item('Command Palette', () => OV.palette()), menu = byId('btn-mobile-menu'); cmdk.append(h('kbd', null, '⌘K'));
    // The project picker stays in the header or follows the figures in the scrolling strip (parts/ct-top.js).
    body.append(cmdk, item('Account and security', () => window.CT_ACCOUNT.open(menu)));
    body.append(link('Open Pulse', '/pulse', true));
    const termItem = item('Terminal', () => { OV.close(false); go('terminal', last.terminal || null); }); termItem.dataset.act = 'menu-terminal';
    body.append(termItem);
    // A feed fault's Restart (app.js status() shows #restart): a click in Menu leaves it open, for the second click.
    // Shown only during a fault (menuRestart).
    const r = item('Restart feed', () => {}); r.dataset.act = 'menu-restart'; r.dataset.focus = 'menu-restart';
    app.twice(r, 'spend', 'Click again to restart the Board\'s feed', () => restartFeed(r, 'menu-restart', 'Menu', () => toggle('btn-mobile-menu', true)));
    body.append(r, item('Preferences', () => prefs(menu)), item('Keyboard Shortcuts', () => OV.keys()), link('User Guide', 'guide.html', true));
    byId('menu-pop').replaceChildren(popHead('Menu'), body);
    menuRestart();
    window.ACT_FEEDBACK?.apply(r, 'feed-restart');
    term.menuTerminal();
  }
  // Menu's Restart feed shows while the feed has a fault (#restart shows, app-feed.js status()), set in place as Menu is
  // drawn and each time #restart shows or hides (watchRestart): an open Menu follows a fault that starts or clears at
  // once, and keeps its focus and Restart's first click.
  function menuRestart() {
    const r = byId('menu-pop').querySelector('[data-act="menu-restart"]');
    if (r) app.setHidden(r, byId('restart').hidden);
  }
  function watchRestart() {
    const rs = byId('restart');
    if (rs && typeof window.MutationObserver === 'function') new window.MutationObserver(menuRestart).observe(rs, { attributes: true, attributeFilter: ['hidden'] });
  }
  // ---- the Needs you Action Dock (the mockup's: M7350-7425) ----
  // The dock holds the Needs you panel (CT.DOCKED) on every view, beside the panels of the view, under its own head:
  // its count, Expand (1080px at most: ct-shell.css) and Close. Only a positive count opens it automatically. Close, the Needs you
  // pill, the Needs you tile and n hide and show it, and a jump to the panel (app.goTo) shows it; Plan and Terminal fold it away and
  // a move out restores it on wider screens, while at 720px or less apply() keeps it closed (CT.dockMove, apply()). Its filters show the panel's groups of one kind
  // (CT.dockShows), under the mockup's sections (CT.dockSections); the panel draws its groups, rows and answers as on index.html.
  const dock = { open: false, pending: false, wide: false, filter: 'all', kept: null, at: null };
  const FOOT_PART = 'board';  // the part DASH_APP.cardFoot reads (panels/board.js)
  const docked = () => app.panels.get(CT.DOCKED) || null;
  function mountDock() {
    window.CT_NEEDS.mount({ app, DA, OV, CT, dock, docked, byId, h, fullScreenDock, showDock, drawDock, drawDockState });
  }
  // Each group's count (panels/needs.js counts()) from the panel's part as it shows it (the project Scope filters to),
  // or null when not read.
  function groupCounts() {
    const mod = app.modules.get(CT.DOCKED), d = app.partData(CT.DOCKED);
    try { return d && typeof mod.counts === 'function' ? mod.counts(app.shownData(mod, d)) : null; } catch { return null; }
  }
  function foremanCount() {
    const mod = app.modules.get(CT.DOCKED), d = app.partData(CT.DOCKED);
    try { return d && typeof mod.foremanCount === 'function' ? mod.foremanCount(app.shownData(mod, d)) : 0; } catch { return 0; }
  }
  function drawDock() {
    const el = byId('action-dock'), p = docked();
    if (!p || !el.contains(p.el)) return;
    app.setHidden(el, !dock.open);
    el.classList.toggle('expanded', dock.wide);
    app.setAttr(byId('pill-needs'), 'aria-expanded', String(dock.open));
    // app.js draws the panels of the tab in view alone: on another tab the dock draws its panel from the part held, after
    // an open panel of the Board's part, which its cards' seats, steps and Done when come from (DASH_APP.cardFoot). The
    // page asks for that part of the project in view on every tab (app.alsoAsks, set in DA.start).
    if (dock.open && app.last && app.tabOf(CT.DOCKED) !== app.tab) {
      const feed = Array.from(app.panels.values()).find((q) => app.partOf(q.mod.id) === FOOT_PART && !q.body.hidden);
      [feed, p].forEach((q) => { if (q) app.draw(q, app.last.panels[app.partOf(q.mod.id)]); });
    }
    drawDockState();
  }
  // The dock's head, filters and sections, and the groups its filter shows, from the panel as it is drawn now.
  function drawDockState() {
    const el = byId('action-dock'), p = docked();
    if (!p || !el.contains(p.el)) return;
    const counts = groupCounts(), c = CT.dockCounts(counts), foreman = foremanCount();
    if (c !== null) dock.filter = CT.dockFilter(dock.filter, c, foreman);
    window.CT_NEEDS({ app, p, el, dock, keyed, fig, h, counts, c, foreman });
  }
  // Shows (on) or hides the dock, optionally switching its filter. Shown, the panel takes the focus; hidden with the focus in it, the pill takes it.
  function showDock(on, filter) {
    const el = byId('action-dock'), p = docked();
    if (!p) return;
    const inside = el.contains(document.activeElement);
    dock.pending = false;
    dock.open = on;
    if (!on) app.params({ dock: null, dockFilter: null });
    if (typeof filter === 'string' && filter) dock.filter = filter;
    drawDock();
    if (on) { p.el.tabIndex = -1; DASH_FOCUS.focusQuiet(p.el); } else if (inside) DASH_FOCUS.focusInto(byId('pill-needs'));
    app.say(on ? 'Needs you shown' : 'Needs you hidden');
  }
  function openNeeds(filter) {
    if (cur.dest === 'plan' || cur.dest === 'terminal') go('live', 'active');
    if (filter && CT.DOCK_FILTERS.some(([k]) => k === filter)) dock.filter = filter;
    showDock(true);
  }
  // ---- the page's clicks and keys ----
  const plain = (e) => !(e.button || e.ctrlKey || e.metaKey || e.shiftKey || e.altKey);
  const upd = CT_UPD.create({ app: () => app, R: UPD_R, OV, go, redraw: () => {
    if (!started) return;
    draw();
    // On the belt, only a card that waits on GitHub shows something by the user's role (Land without it).
    const onBelt = app.partData('belt')?.cards, github = Array.isArray(onBelt) && onBelt.some((c) => Array.isArray(c.acts) && c.acts.includes('github'));
    for (const id of [...(github ? ['belt'] : []), 'health', 'machine-all', 'machine', 'tests', 'selfheals', 'bench', 'cost', 'rules']) {
      const p = app.panels.get(id);
      if (!p?.ctx || p.body.hidden || p.el.hasAttribute('data-ct-off')) continue;
      if (p.state === 'ready' || (id === 'health' && cur.sub === 'clis')) p.ctx.redraw();
    }
    const needsPanel = app.panels.get('needs');
    if (needsPanel?.ctx && !needsPanel.body.hidden && !needsPanel.el.hasAttribute('data-ct-off') && (needsPanel.state === 'ready' || needsPanel.state === 'empty')) {
      DA.needsPoolAlerts?.(needsPanel.body, needsPanel.ctx);
    }
    if (DA.projectWizard && typeof DA.projectWizard.redraw === 'function') DA.projectWizard.redraw();
    if (DA.rulesAutomations && typeof DA.rulesAutomations.redraw === 'function') DA.rulesAutomations.redraw();
  } });
  DA.update = upd;
  DA.redrawSub = drawSub;
  DA.openAddProject = () => {
    const reset = DA.projectWizard && typeof DA.projectWizard.resetIfJob === 'function' ? DA.projectWizard.resetIfJob() : false;
    go('rules', 'add-project', true, false, null, reset ? { job: null } : null);
  };
  DA.openPlanBrief = () => go('plan', 'brief');
  const term = CT_TERM.create({
    app: () => app,
    CT,
    byId,
    plain,
    getCur: () => cur,
    getUserMoved: () => userMoved,
    getAutoOpenTerm: () => autoOpenTerm,
    setAutoOpenTerm: (v) => { autoOpenTerm = v; },
    go,
    drawNav,
  });
  function onNav(e) {
    const b = e.target.closest('[data-nav]');
    if (!b || !plain(e)) return;
    e.preventDefault();
    go(b.dataset.nav, last[b.dataset.nav] || null);
  }
  function onSubKey(e) {
    const b = e.target.closest('[data-sub]'), by = { ArrowRight: 1, ArrowLeft: -1 }[e.key];
    if (!b || !by) return;
    e.preventDefault();
    const subs = Array.from(byId('subribbon').querySelectorAll('[data-sub]:enabled')), i = subs.indexOf(b);
    if (i < 0) return;
    pickSub(subs[(i + by + subs.length) % subs.length].dataset.sub, true);
  }
  // View k of the destination in view picked from the ribbon (a click, Enter or an arrow): the ribbon is drawn anew,
  // so restore focus for arrow navigation. Brief and File focus the composer and Issues on activation.
  function pickSub(k, arrow = false) {
    if (cur.dest === 'plan') {
      if (!planFlow || planFlow.steps[k].off) return;
      planFlow.open(k);
      if (!arrow && (k === 'brief' || k === 'file')) return;
    } else if (cur.dest === 'rules' && k === 'add-project') DA.openAddProject();
    else go(cur.dest, k);
    DASH_FOCUS.focusQuiet(byId('subribbon').querySelector(`[data-sub="${k}"]`));
  }
  // Before app.js's own keys (capture): 1 to 9 open the destinations, and app.js's 1 to 6 then do nothing. A modal or
  // a drawer stops them (parts/ct-overlays.js prevents the key's default before this runs).
  function onKey(e) {
    if (e.ctrlKey || e.altKey || e.metaKey || e.defaultPrevented || document.querySelector('dialog[open]')) return;
    const frame = byId('term-frame');
    if (cur.dest === 'terminal' && frame && (e.target === frame || document.activeElement === frame)) { e.stopPropagation(); return; }
    if (e.target && e.target.closest && e.target.closest('input, textarea, select, [contenteditable]:not([contenteditable="false"])')) return;
    if (!OV.kind() && /^[a-z]$/i.test(e.key)) {
      const button = e.target.closest?.('.ops-item')?.querySelector('button[data-key="' + e.key.toLowerCase() + '"]');
      if (button) {
        e.preventDefault();
        if (!e.repeat) button.click();
        return;
      }
    }
    if (e.key === '/' && (cur.dest === 'tests' || (cur.dest === 'queue' && ['issues', 'umbrellas'].includes(cur.sub)))) {
      const search = [...app.grid.querySelectorAll(cur.dest === 'tests' ? '.tests-search, .vfy-search' : '.rules-search')].find((el) => !el.closest('[hidden], [data-ct-off]'));
      if (search) { e.preventDefault(); DASH_FOCUS.focusInto(search); }
      return;
    }
    if (cur.dest === 'selfheals' && !OV.kind() && ['/', 'j', 'k'].includes(e.key)) {
      window.CT_HEALS_KEY(e);
      if (e.key === '/') return;
    }
    // n hides or shows the Action Dock; app.js's own n (a jump to the panel) then does nothing.
    if (e.key === 'n') { e.preventDefault(); showDock(!dock.open); return; }
    const d = CT.destByKey(e.key);
    if (!d) return;
    e.preventDefault(); go(d[0], last[d[0]] || null);
  }
  // The layout is fixed: every panel shows, in the default order and at its own length, with no control to move it,
  // set its width or drag its length (hidden here, so a screen reader does not offer them either; ct-shell.css hides
  // them too). Only panels sharing a view can fold. This is for this page alone: app.fixedLayout keeps index.html's layout
  // (Customize's hide, order and length) as it was saved (app-layout.js save()).
  function fixLayout() {
    // Open Live Floor even when an earlier layout kept both panels folded.
    const floor = subOf('live', 'active')[2];
    app.TABS.forEach(([t]) => {
      const l = app.layouts[t];
      if (l) Object.assign(l, { order: idsOn(t), hidden: [], collapsed: l.collapsed.filter((id) => !floor.includes(id)), lengths: {} });
    });
    app.panels.forEach((p) => {
      [p.el.querySelector('.panel-head .drag'), p.tools.size, p.tools.up, p.tools.down, p.el.querySelector('.panel-length')].forEach((el) => { if (el) el.hidden = true; });
    });
    app.applyLayout();
  }
  function wire() {
    // Benchmarks can replace its view without navigating the shell.
    const bench = app.panels.get('bench');
    if (bench) new window.MutationObserver(drawTitle).observe(bench.body, { childList: true, subtree: true, attributeFilter: ['data-page'] });
    const nav = byId('top-nav');
    nav.addEventListener('click', onNav);
    if (typeof window.ResizeObserver === 'function') new window.ResizeObserver(() => TOP.navFit(cur.dest, narrow(1100))).observe(nav);
    byId('stats').addEventListener('click', onTileBefore, true);
    byId('kpi-strip').addEventListener('click', onTileAfter);
    const heightOnly = DA.heightOnlyWatch();
    window.addEventListener('resize', () => {
      if (heightOnly()) return;
      drawScope();
      TOP.place(narrow);
      drawNav();
      TOP.fitTabs();
    });
    document.querySelector('.ct-brand').addEventListener('click', onNav);
    byId('subribbon').addEventListener('click', (e) => { const b = e.target.closest('[data-sub]'); if (b) pickSub(b.dataset.sub); });
    byId('subribbon').addEventListener('keydown', onSubKey);
    Object.keys(POPS).forEach((id) => byId(id).addEventListener('click', () => toggle(id)));
    byId('pill-needs').addEventListener('click', () => showDock(!dock.open));
    byId('btn-keys').addEventListener('click', () => OV.keys(byId('btn-keys')));
    // After app.js's own click, which shows or hides Preferences.
    byId('customize-open').addEventListener('click', () => OV.follow(byId('customize'), byId('customize-open'), byId('customize-open')));
    // After app.js's Close, which gives the focus to Preferences' button (hidden on a phone): to the slot's opener (Menu).
    byId('customize-close').addEventListener('click', () => OV.back(byId('customize')));
    byId('workspace').addEventListener('click', term.onDeepLink);
    document.addEventListener('keydown', onKey, true);
    window.addEventListener('message', (ev) => {
      if (ev.origin !== window.location.origin) return;
      const frame = byId('term-frame');
      if (!frame || ev.source !== frame.contentWindow) return;
      if (!ev.data || typeof ev.data !== 'object' || ev.data.type !== 'conveyor-term-focus-escape') return;
      DASH_FOCUS.focusQuiet(byId('nav-terminal') || byId('top-nav'));
    });
    // app.js reads the address first on Back and on a hash change. Expand a Plan
    // fragment before setTab writes the previous view over it.
    window.addEventListener('popstate', () => {
      if (window.location.hash.startsWith('#plan/') || (window.location.search.includes('tab=tests') && window.location.search.includes('view=patterns'))) expandAddress();
    }, true);
    window.addEventListener('popstate', () => {
      const was = app.tab;
      userMoved = true; autoOpenTerm = false; cur = fromAddress();
      if (cur.dest === 'terminal' && term.isKnown() && !term.isOn()) cur = { dest: 'live', sub: firstSub('live') };
      viewChanged(was); apply(); draw();
    });
  }
  function expandAddress() {
    // A plan link's project comes before a Show filter that names another one.
    const repo = app.param('plan') && app.param('repo');
    if (repo && app.param('project') !== repo) app.params({ project: null });
    const to = CT.destAddress(window.location.href);
    if (to) window.history.replaceState(window.history.state, '', to);
  }
  const start0 = DA.start;
  // The shell starts once app.js's start has drawn the panels, even when its last step (the first read of the data)
  // throws: the strip, its Restart and the alerts are what is left to act with then. The error still goes up. Before
  // it: the page heading picks the project of each panel that holds one (app-tabs.js needsPick()), the layout is not
  // saved (fixLayout()), and Projects and Foremen is on the Overview tab, where System's Projects & Foremen shows it.
  DA.start = function start() {
    DA.core(wraps);
    app.steers = true;
    app.fixedLayout = true;
    for (const id of CT.singlePanels(app.modules.keys())) app.modules.get(id).collapsible = false;
    // The Action Dock shows Needs you on every tab, with its cards' lines from the Board's part (drawDock): the page
    // asks for the parts of that panel's tab too, for the project in view (app-tabs.js askParts).
    app.alsoAsks = app.modules.has(CT.DOCKED) ? [app.tabOf(CT.DOCKED)] : [];
    const machine = app.modules.get('machine');
    if (machine) machine.tab = 'overview';
    // A link with a destination's key for its tab (?tab=benchmarks) is put in that destination's own address first,
    // which app.js's start reads (CT.destAddress).
    try {
      autoOpenTerm = CT.shouldAutoOpenTerm(window.location.href);
      expandAddress();
    } catch { /* a page opened from a file */ }
    try { start0(); } finally { if (app.grid && byId('top-nav') && !started) shell(); }
  };
  function shell() {
    fixLayout();
    mountDock();
    buildNav();
    TOP.start(app.setAttr);
    cur = fromAddress();
    write(false);
    apply();
    // The overlays' keys first (capture, in this order): a modal's or a drawer's stop the shell's.
    OV.start({ app, go, showDock, showPulse: () => toggle('pill-pulse', true), pauseProject: (repo, act) => quickPause(repo, act), pauseMachine, update: upd });
    window.CT_NOTIFY?.start?.({ app, go, openNeeds, showTermAlerts: term.showAlerts });
    window.CT_ACCOUNT.start(app, OV);
    wire();
    watchRestart();
    term.watchTerminal();
    term.loadTerminalCapability();
    upd.loadMe();
    started = true;
    draw();
  }
})();

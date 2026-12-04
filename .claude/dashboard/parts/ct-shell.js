// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's shell (v2.html, until the swap puts it on index.html): the Top Telemetry Strip (the 8
// destinations, Scope, Machine Pulse, Needs you and the utilities), the alert strip, the sub-view ribbon, the
// steering bar and the fixed layout of the panels. It draws round app.js and does not change it: the panels, the live
// feed, the head's 7 tiles (head.js, in the KPI ribbon), the machine head (in Machine Pulse) and Preferences are
// app.js's own, drawn from the same data as on index.html. v2.html loads this file after panels/index.js,
// parts/ct-shell-rules.js and parts/ct-overlays.js, and before boot.js; boot.js calls DASH_APP.start() once every file is in, and the start
// here runs app.js's start, then puts the shell round it. Its rules (the routes, the badges, the views' figures, the
// weekly meter, the project steered and the tiles' links) are parts/ct-shell-rules.js's: window.CT_SHELL. Its
// popovers, Preferences and Keys take the one overlay slot of parts/ct-overlays.js (window.CT_OVERLAYS).
(() => {
  'use strict';
  const CT = window.CT_SHELL, DA = window.DASH_APP, OV = window.CT_OVERLAYS;
  if (!CT || !OV || !DA || typeof DA.start !== 'function' || typeof DA.core !== 'function') return;
  const { DESTS, route, addressOf, shownPanels, landing, subsOf, subOf, destOf, firstSub } = CT;
  // app: app.js's names (DASH_APP.core); base: app.js's own setTab, goTo, drawHead and tick, which the shell's wrap.
  let app = null, base = null, started = false, jumping = false, cur = { dest: 'live', sub: 'active' };
  const last = {};  // the view last shown of each destination: its button opens it again
  const byId = (id) => document.getElementById(id);
  const h = (...a) => app.h(...a);
  const num = (v) => typeof v === 'number' && Number.isFinite(v);
  const fig = (v) => (num(v) ? String(v) : '—');
  const idsOn = (tab) => app.idsOf(tab);
  // Part id's data for the project in view (the one steered, or the one the page is filtered to), or null.
  const read = (id) => { const d = app.partData(id); return d ? app.project(d) : null; };

  // ---- the address and the panels in view ----
  function fromAddress() {
    let hash = '', q = new URLSearchParams();
    try { hash = decodeURIComponent(window.location.hash.slice(1)); q = new URL(window.location.href).searchParams; } catch { /* a page opened from a file */ }
    return route(app.tab, app.param('view'), hash, { notesOf: q.has('notesOf'), notes: q.has('notes'), declined: q.has('declined') });
  }
  // The address of the view in view, as a new place in Back (push) or in place of the one there.
  function write(push) {
    let to;
    try { to = addressOf(window.location.href, cur.dest, cur.sub); } catch { return; }
    if (to === window.location.href) return;
    try { window.history[push ? 'pushState' : 'replaceState']({ tab: destOf(cur.dest)[2], view: cur.sub }, '', to); } catch { /* the view then lasts for this visit */ }
  }
  // The panels of the view in view show; the tab's others are marked data-ct-off (ct-shell.css hides them) and
  // aria-hidden.
  function apply() {
    const tab = destOf(cur.dest)[2], ids = idsOn(tab), on = new Set(shownPanels(cur.dest, cur.sub, ids));
    ids.forEach((id) => {
      const p = app.panels.get(id);
      if (!p) return;
      app.setAttr(p.el, 'data-ct-off', on.has(id) ? null : '');
      app.setAttr(p.el, 'aria-hidden', on.has(id) ? null : 'true');
    });
    if (cur.sub) last[cur.dest] = cur.sub;
    document.documentElement.dataset.ctDest = cur.dest;
    app.arrangeSoon();
  }
  // A view of Rules picked while Rules is in view (was: the tab before): parts/rules-studio.js reads the view from the
  // address at its draw, and app.js draws no panel for a tab that stays.
  function viewChanged(was) { if (was === 'rules' && app.tab === 'rules') app.redrawAll(); }
  function go(dest, sub, push = true) {
    const d = destOf(dest), was = app.tab;
    if (!d) return;
    cur = { dest, sub: subOf(dest, sub) ? sub : firstSub(dest) };
    write(push);
    jumping = true;
    try { base.setTab(d[2], false); } finally { jumping = false; }
    viewChanged(was);
    apply();
    const v = openOne();
    draw();
    app.say(v ? `${d[1]}: ${v[1]}` : d[1]);
  }
  // A view of one panel opens it when it is collapsed (Projects & Foremen starts so), once each time it is picked or
  // its address is loaded. Gives the view in view, or null.
  function openOne() {
    const v = subOf(cur.dest, cur.sub);
    if (v && Array.isArray(v[2]) && v[2].length === 1 && app.modules.has(v[2][0])) app.expand(v[2][0]);
    return v;
  }
  function sync() { cur = fromAddress(); write(false); apply(); draw(); }
  // A jump to panel id: the address of its destination's view is written first (a new place in Back), so the tab's
  // panels and Rules' own views are drawn for it; then app.js scrolls to it and gives it the focus (run()).
  function jump(id, run) {
    const tab = app.tabOf(id), at = landing(id, tab, idsOn(tab)), was = app.tab;
    if (at) { cur = at; write(true); apply(); viewChanged(was === tab ? was : null); }
    jumping = true;
    try { run(); } finally { jumping = false; }
    if (!at) sync(); else draw();
  }
  // app.js's setTab, goTo, drawTabs and tick, wrapped. The parts of app.js and the panels call them by their names
  // in app (a panel's link to another tab, the machine head's Raise the limit), so the destination follows each jump.
  // A call inside the part that has the function is not wrapped: app-feed.js's tiles call its own goTo (onTile), and
  // it draws the head with its own drawHead, always beside a drawTabs (each snapshot, a project picked), which is the
  // shell's moment to draw: the head first, as the shell reads the machine head (in Machine Pulse).
  function wraps(given) {
    app = given;
    base = { setTab: app.setTab, goTo: app.goTo, drawTabs: app.drawTabs, drawHead: app.drawHead, tick: app.tick, params: app.params };
    return {
      setTab(t, push, set) { base.setTab(t, push, set); if (started && !jumping) sync(); },
      // A view of the destination in view set in the address by a panel (Rules' own bar, its summary tiles and its
      // search) shows that view's panels. A view set before a panel's jump to another tab is left to that jump.
      params(set) {
        base.params(set);
        if (!started || jumping || !set || !Object.prototype.hasOwnProperty.call(set, 'view')) return;
        const at = fromAddress();
        if (at.dest !== cur.dest || at.sub === cur.sub) return;
        cur = at;
        apply();
        draw();
      },
      goTo(id) { if (started && app.modules.has(id)) jump(id, () => base.goTo(id)); else base.goTo(id); },
      drawTabs() { base.drawTabs(); if (started) { base.drawHead(); draw(); } },
      tick() { base.tick(); if (started) { drawSub(); drawAlerts(); menuRestart(); } },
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
    const tab = app.tabOf(t.panel), at = landing(t.panel, tab, idsOn(tab)), was = app.tab;
    if (!at) return;
    tiling = true;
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
    const box = byId('stats');
    (app.headMod ? app.headMod.tiles : []).forEach((t) => {
      const a = box.querySelector(`a.stat[data-stat="${t.key}"]`);
      if (!a || !app.modules.has(t.panel)) return;
      const tab = app.tabOf(t.panel);
      try { app.setAttr(a, 'href', CT.tileHref(window.location.href, t.panel, tab, landing(t.panel, tab, idsOn(tab)))); } catch { /* a page opened from a file */ }
    });
  }

  // ---- the strip: the destinations, Scope, Machine Pulse and Needs you ----
  function buildNav() {
    byId('top-nav').replaceChildren(...DESTS.map(([k, name]) => {
      const b = h('button', 'nav-btn'), badge = h('span', 'nav-badge');
      b.type = 'button'; b.id = `nav-${k}`; b.dataset.nav = k;
      badge.hidden = true;
      b.append(h('span', 'nav-name', name), badge);
      return b;
    }));
  }
  // What Health's panel says needs you: Telemetry's badge and its Health Status figure.
  const healthFaults = () => app.attention('overview', (id) => id === 'health');
  // The spoken words of a badge that does not count what needs you (the others: app-tabs.js countSaid()).
  const SAID = { live: (n) => `${n} paused`, tests: (n) => `${n} test ${n === 1 ? 'file' : 'files'} flaky or slower than usual`, telemetry: (n) => `${n} Health ${n === 1 ? 'fault' : 'faults'}` };
  function drawNav() {
    const m = app.machinePart(), t = read('tests');
    const got = CT.badges({ projects: m && m.projects, paused: (m !== null && app.machineState() === 'paused') || limited(),
      files: t && t.tests && t.tests.files, heals: app.attention('selfheals'), faults: healthFaults(), rules: app.attention('rules') });
    DESTS.forEach(([k, name, tab]) => {
      const b = byId(`nav-${k}`), badge = b.querySelector('.nav-badge'), [n, tone] = got[k] || [0, 'warn'];
      b.classList.toggle('active', k === cur.dest);
      app.setAttr(b, 'aria-current', k === cur.dest ? 'page' : null);
      app.setAttr(badge, 'class', `nav-badge ${tone}`);
      app.setText(badge, n ? String(n) : '');
      app.setHidden(badge, !n);
      app.setAttr(b, 'aria-label', n && SAID[k] ? `${name}: ${SAID[k](n)}` : app.countSaid(name, tab, n));
    });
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
  function drawScope() {
    const b = byId('pill-scope'), repos = app.repoNames(), one = app.projectOnly(), sorted = app.projectSort();
    app.setHidden(b, repos.length <= 1);
    if (!keyed(b, [repos, one, sorted])) return;
    b.replaceChildren(h('span', 'ct-muted', 'Show:'), h('span', null, one || `All projects (${repos.length})`));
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
    };
  }
  function drawPulse() {
    const b = byId('pill-pulse'), m = app.machinePart(), chip = headEl().querySelector(':scope > .chip');
    const tone = (chip && (/chip-(ok|warn|bad)/.exec(chip.className) || [])[1]) || 'warn';
    const word = !m || !chip ? 'Not read' : limited() ? 'Limit paused' : chip.textContent;
    const { slots, cost, day, left } = pulseFigures(m), said = headEl().querySelector('.machine-slots');
    b.title = [app.answerer() === 'the build machine' ? 'Build machine' : 'This machine', said ? said.textContent : '', left].filter(Boolean).join(' · ');
    if (!keyed(b, [tone, word, slots, cost, day, left])) return;
    b.replaceChildren(h('span', `pulse-dot ${tone}`), h('span', 'ct-mono pulse-word', word), h('span', 'ct-dim', '·'), h('span', 'ct-mono', `${slots} slots`),
      h('span', 'ct-dim', '·'), h('span', 'ct-mono', `${cost}${day}`));
    if (left) { const mark = h('span', 'pulse-left'); mark.append(app.icon('warn')); b.append(mark); }
    b.setAttribute('aria-label', `Machine Pulse: ${word}, ${slots} slots, ${cost}${day} today`);
  }
  // What needs you in the project Scope shows: head.js's Needs you tile over each part as its panel shows it.
  function needsCount() {
    const t = app.headMod && app.headMod.tiles.find((x) => x.key === 'needs');
    return t ? CT.needsCount((part) => t.read(part, { money: app.money }), app.partData, (id, d) => (app.modules.has(id) ? app.shownData(app.modules.get(id), d) : d)) : null;
  }
  function drawNeeds() {
    const b = byId('pill-needs'), n = needsCount();
    if (!keyed(b, [n])) return;
    b.classList.toggle('zero', n === 0);
    b.classList.toggle('unread', n === null);
    b.replaceChildren(app.icon(n === null ? 'quiet' : n ? 'bad' : 'ok'), h('span', null, 'Needs you'), h('span', 'ct-mono', fig(n)));
    b.setAttribute('aria-label', n === null ? 'Needs you: not read' : `Needs you: ${n}`);
  }

  // ---- the alert strip, the view ribbon and the steering bar ----
  // A line of the alert strip; its button runs fn, on a second click when twice (a restart costs the collector's time).
  function alertRow(word, text, label, fn, twice) {
    const row = h('div', 'ct-row-wrap ct-alert'), b = h('button', 'btn btn-primary', label);
    b.type = 'button';
    if (twice) app.twice(b, 'spend', 'Click again to restart the Board\'s feed', fn); else b.addEventListener('click', fn);
    row.append(app.chip(word, 'warn'), h('span', null, text), b);
    return row;
  }
  // A control of the machine head, pressed from the strip; Machine Pulse opens on what the host answered.
  const pressHead = (act) => () => { const el = headEl().querySelector(`[data-act="${act}"]`); if (el) el.click(); if (act === 'machine-resume') toggle('pill-pulse', true); };
  // The feed restarted (the strip, Machine Pulse or Menu): what the host answers goes in the strip's note, which shows it.
  function restartFeed() { app.restart(); drawAlerts(); }
  function drawAlerts() {
    const box = byId('ct-alerts'), paused = app.machinePart() !== null && app.machineState() === 'paused', limit = limited();
    const why = headEl().querySelector('.machine-paused'), text = why ? why.textContent : '';
    // Polling (app-feed.js status()): fresh data with no live feed, which index.html does not count a fault.
    const polling = byId('status').dataset.word === 'Polling';
    if (keyed(box, [paused, limit, text, polling])) {
      const rows = [];
      if (paused) rows.push(alertRow('Machine paused', text || app.pausedSaid('paused', null, null), 'Resume all projects', pressHead('machine-resume')));
      if (limit) rows.push(alertRow('Paused by the all-projects daily limit', text, 'Raise or turn off the limit', pressHead('machine-raise')));
      if (polling) rows.push(alertRow('Polling', 'The live feed is not open. The page reads the Board\'s data again at each refresh.', 'Restart the Board\'s feed', restartFeed, true));
      box.replaceChildren(...rows);
    }
    const banner = byId('banner'), feed = !banner.hidden || !byId('restart').hidden, fresh = !byId('new-view').hidden;
    const noted = byId('restart-note').textContent.trim() !== '';
    app.setHidden(byId('alert-strip'), !(box.childElementCount || feed || fresh || noted));
    app.setData(byId('alert-strip'), 'tone', box.childElementCount ? 'warn' : feed ? banner.dataset.tone || 'bad' : 'info');
  }
  // The count a panel's head shows (app-feed.js putCount()), or null.
  const panelCount = (id) => { const p = app.panels.get(id); return p && p.count && !p.count.hidden && p.count.textContent !== '' ? p.count.textContent : null; };
  // The count Rules' own bar gives view k (parts/rules-studio.js, its buttons hidden here: ct-shell.css), or null.
  const rulesCount = (k) => { const c = document.querySelector(`#rules-view-${k} .panel-count`); return c && c.textContent !== '' ? c.textContent : null; };
  function drawSub() {
    const el = byId('subribbon'), subs = subsOf(cur.dest), repos = app.repoNames(), one = app.projectOnly(), m = app.machinePart();
    // Rules with no view in the address: the view parts/rules-studio.js shows.
    const on = cur.sub || (cur.dest === 'rules' && app.grid.dataset.rulesView) || null;
    const figs = CT.subFigures(cur.dest, { count: panelCount, read, rules: rulesCount, faults: healthFaults(), money: app.money, one });
    app.setHidden(el, !subs.length);
    if (!keyed(el, [cur.dest, on, figs, repos, one, m && m.host])) return;
    if (!subs.length) { el.replaceChildren(); return; }
    const tabs = h('div', 'sub-tabs');
    tabs.setAttribute('role', 'tablist'); tabs.setAttribute('aria-label', `${destOf(cur.dest)[1]} views`);
    subs.forEach(([k, label]) => {
      const b = h('button', `sub-tab${k === on ? ' active' : ''}`, label);
      b.type = 'button'; b.dataset.sub = k; b.id = `sub-${k}`; b.tabIndex = k === on || (!on && k === subs[0][0]) ? 0 : -1;
      b.setAttribute('role', 'tab'); b.setAttribute('aria-selected', String(k === on));
      if (figs[k] !== undefined) b.append(h('span', 'sub-count', figs[k]));
      tabs.append(b);
    });
    const fleet = h('div', 'ct-row sub-fleet');
    fleet.append(h('span', null, one ? `Filtered to ${one}` : `Fleet: ${repos.length ? repos.join(' · ') : '—'}`), h('span', 'ct-dim', '|'), h('span', 'ct-mono', m && m.host ? m.host : '—'));
    el.replaceChildren(tabs, fleet);
  }
  // On a view with a panel that holds one project, while every project is shown: the project those panels show, picked
  // here (?repo=) apart from Show's filter, which Filter whole Board sets to it.
  function steerFacts() {
    const d = destOf(cur.dest), repos = app.repoNames();
    const ones = shownPanels(cur.dest, cur.sub, idsOn(d[2])).filter((id) => app.modules.has(id) && app.holdsOne(app.modules.get(id)));
    if (app.projectOnly() || repos.length < 2 || !ones.length) return null;
    const held = app.partData(app.partOf(ones[0]));
    return { name: d[1], repos, now: CT.steered(app.param('repo'), repos, held && held.repo) };
  }
  function steer(repo) {
    app.params({ repo });
    app.askParts();
    app.redrawAll();
    app.say(`Steering ${repo}`);
  }
  function drawSteer() {
    const el = byId('steer'), s = steerFacts();
    app.setHidden(el, !s);
    if (!keyed(el, s ? [s.name, s.repos, s.now] : [])) return;
    if (!s) { el.replaceChildren(); return; }
    const row = h('div', 'ct-row-wrap'), seg = h('div', 'ct-seg'), text = h('span', 'steer-text'), all = h('button', 'btn btn-quiet', `Filter whole Board to ${s.now}`);
    seg.setAttribute('role', 'group'); seg.setAttribute('aria-label', 'Pick the project to steer');
    s.repos.forEach((r) => {
      const b = h('button', r === s.now ? 'active' : null, r);
      b.type = 'button'; b.dataset.act = 'steer-project'; b.dataset.project = r;
      b.setAttribute('aria-pressed', String(r === s.now));
      b.addEventListener('click', () => steer(r));
      seg.append(b);
    });
    text.append(h('strong', null, s.name), ' steers one project at a time (Global scope is All projects). Steering:');
    row.append(app.chip('Single-project steering', 'info'), text, seg);
    all.type = 'button'; all.dataset.act = 'steer-filter';
    all.addEventListener('click', () => app.setProject(s.now));
    el.replaceChildren(row, all);
  }
  function draw() {
    drawNav(); drawScope(); drawPulse(); drawNeeds(); drawSub(); drawSteer(); drawAlerts(); tileLinks();
    if (OV.shows(byId('pulse-pop')) && !byId('pulse-more').contains(document.activeElement)) drawPulseMore();
  }

  // ---- the popovers: Scope, Machine Pulse and Menu, and app.js's Preferences, in the overlay slot ----
  const POPS = { 'pill-scope': ['scope-pop', () => drawScopePop()], 'pill-pulse': ['pulse-pop', () => drawPulseMore()], 'btn-mobile-menu': ['menu-pop', () => drawMenu()] };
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
    repos.forEach((r) => { const p = projects.get(r); list.append(scopeButton(r, p ? `${fig(p.used)}/${fig(p.cap)} · ${p.state}` : '', one === r)); });
    box.type = 'checkbox'; box.checked = app.projectSort(); box.dataset.act = 'psort';
    box.addEventListener('change', () => app.setProjectSort(box.checked));
    sort.append(box, h('span', null, 'Sort every multi-project list by project'));
    body.append(list, sort);
    byId('scope-pop').replaceChildren(popHead('Project scope and sort', `${repos.length} projects`), body);
  }
  function scopeButton(repo, side, on) {
    const b = h('button', `btn ${on ? 'btn-primary' : 'btn-quiet'} pop-row`);
    b.type = 'button'; b.dataset.act = 'scope'; b.dataset.project = repo || '';
    b.setAttribute('aria-pressed', String(on));
    b.append(repo ? app.tag(repo) : h('span', null, 'All projects'), h('span', 'ct-mono', side));
    b.addEventListener('click', () => { OV.close(true); app.setProject(repo); });
    return b;
  }
  function between(title, side) {
    const el = h('div', 'ct-between');
    el.append(h('span', 'ct-fw6', title));
    if (side) el.append(side);
    return el;
  }
  // A meter of pct percent (null: not read), with a mark at mark percent: the widths are CSSOM writes (el.style).
  function meter(pct, mark, tone, said) {
    const el = h('div', 'ct-meter'), fill = h('div', `ct-meter-fill ${tone}`);
    el.setAttribute('role', 'img'); el.setAttribute('aria-label', said);
    fill.style.width = `${num(pct) ? Math.max(0, Math.min(100, pct)) : 0}%`;
    el.append(fill);
    if (num(mark)) { const at = h('div', 'ct-meter-mark'); at.style.left = `${mark}%`; el.append(at); }
    return el;
  }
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
    el.append(meter(pct, 90, held ? 'warn' : 'ok', `${num(pct) ? `${pct}%` : 'not read'} of the all-projects daily limit; the pause comes at 90%`));
    // While the limit holds the picks, the machine head above says why, with its spend rule.
    if (!held) el.append(h('p', 'ct-mono ct-muted', `${spent} Pause comes at ${app.money(day * 0.9)}.`));
    return el;
  }
  // The weekly limit of the account the cards run on, against the weekly-limit guard of that reading's own project
  // (parts/ct-shell-rules.js weekly()).
  function weeklyBlock(m) {
    const hp = app.partData('health'), wk = CT.weekly(hp && hp.limits, m.projects), g = wk ? wk.guard : null;
    const el = h('div', 'pulse-block');
    el.append(between('Weekly Claude limit used (primary)', h('span', 'ct-mono', wk ? `${wk.pct}%${g !== null ? ` / guard ${g}%` : ''}` : 'Not read')));
    if (wk) el.append(meter(wk.pct, g, g !== null && wk.pct >= g ? 'bad' : 'ok', `${wk.pct}% of the weekly limit used${g !== null ? `; the guard pauses at ${g}%` : ''}`));
    return el;
  }
  // What the host answered to the last quick pause: the note keeps it through each draw of Machine Pulse.
  let pauseSaid = '';
  function projectsBlock(m) {
    const el = h('div', 'pulse-block'), list = h('div', 'ct-col'), note = h('p', 'ct-muted pulse-note', pauseSaid);
    note.setAttribute('role', 'status');
    (Array.isArray(m.projects) ? m.projects : []).filter((p) => p && typeof p.repo === 'string').forEach((p) => list.append(projectRow(p, note)));
    el.append(h('div', 'ct-fw6', 'Projects on this machine'), list, note);
    return el;
  }
  // One project's quick pause: Pause after current, or Resume, as its own record says (mode; else its state).
  function projectRow(p, note) {
    const row = h('div', 'ct-between pulse-project'), left = h('div', 'ct-row'), right = h('div', 'ct-row'), state = String(p.state || 'not read');
    const act = p.mode ? (p.mode === 'run' ? 'pause' : 'resume') : (state === 'running' ? 'pause' : 'resume');
    left.append(app.tag(p.repo), app.chip(state, state === 'running' ? 'ok' : state.startsWith('paused') ? 'warn' : 'bad'));
    const b = h('button', 'btn btn-quiet', act === 'pause' ? 'Pause' : 'Resume');
    b.type = 'button'; b.dataset.act = `project-${act}`; b.dataset.project = p.repo;
    b.setAttribute('aria-label', act === 'pause' ? `Pause ${p.repo} after current` : `Resume ${p.repo}`);
    b.addEventListener('click', () => { b.disabled = true; quickPause(p.repo, act, note); });
    right.append(h('span', 'ct-mono ct-muted', `${fig(p.used)}/${fig(p.cap)} · ${num(p.todayUsd) ? app.money(p.todayUsd) : '—'}`), b);
    row.append(left, right);
    return row;
  }
  function quickPause(repo, act, note) {
    const who = app.answerer(), say = (text) => { pauseSaid = text; const now = byId('pulse-more').querySelector('.pulse-note'); app.setText(now || note, text); };
    say(`Asking ${who} to ${act} ${repo}…`);
    app.post('control', { action: act, args: [], repo }).then((r) => r.text().then((t) => (r.ok
      ? `${act === 'pause' ? `Paused ${repo} after current` : `Resumed ${repo}`}. The Board shows it in about a minute.`
      : `Not changed: ${String(t).trim() || `${who} answered ${r.status}`}`)), () => `Not changed: ${who} did not answer. Check it is on, then try again.`)
      .then(say);
  }
  // The feed's state as the status mark says it, and its restart: two clicks, as the costed restart is on index.html.
  function feedBlock() {
    const el = h('div', 'ct-between pulse-block'), left = h('div', 'ct-col'), b = h('button', 'btn', 'Restart feed');
    left.append(h('span', 'ct-fw6', 'Board\'s live feed'), h('span', 'ct-mono ct-muted', `State: ${byId('status').textContent.trim() || 'Loading'} · Updated ${byId('updated').textContent}`));
    b.type = 'button'; b.dataset.act = 'pulse-restart';
    app.twice(b, 'spend', 'Click again to restart the Board\'s feed', restartFeed);
    el.append(left, b);
    return el;
  }
  function drawPulseMore() {
    const m = app.machinePart() || {};
    byId('pulse-more').replaceChildren(limitBlock(m), weeklyBlock(m), projectsBlock(m), feedBlock());
  }
  function drawMenu() {
    const body = h('div', 'sheet-body'), item = (label, fn) => { const b = h('button', 'btn btn-quiet pop-row', label); b.type = 'button'; b.addEventListener('click', fn); return b; };
    const link = (label, href, blank) => { const a = h('a', 'btn btn-quiet pop-row', label); a.href = href; if (blank) { a.target = '_blank'; a.rel = 'noopener'; } return a; };
    const cmdk = item('Command Palette', () => OV.palette()), menu = byId('btn-mobile-menu');
    cmdk.append(h('kbd', null, '⌘K'));
    body.append(cmdk, link('Account and security', 'account.html', false));
    // A feed fault's Restart (app.js status() shows #restart): a click in Menu leaves it open, for the second click.
    // Shown only during a fault (menuRestart).
    const r = item('Restart feed', () => {});
    r.dataset.act = 'menu-restart';
    app.twice(r, 'spend', 'Click again to restart the Board\'s feed', restartFeed);
    body.append(r, item('Preferences', () => prefs(menu)), item('Keyboard Shortcuts', () => OV.keys()), link('User Guide', 'guide.html', true));
    byId('menu-pop').replaceChildren(popHead('Menu'), body);
    menuRestart();
  }
  // Menu's Restart feed shows while the feed has a fault (#restart shows, app-feed.js status()), set in place as Menu is
  // drawn and at each 1 s tick, as the alert strip is: an open Menu follows a fault that starts or clears, and keeps
  // its focus and Restart's first click.
  function menuRestart() {
    const r = byId('menu-pop').querySelector('[data-act="menu-restart"]');
    if (r) r.hidden = byId('restart').hidden;
  }

  // ---- the page's clicks and keys ----
  const plain = (e) => !(e.button || e.ctrlKey || e.metaKey || e.shiftKey || e.altKey);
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
    const subs = subsOf(cur.dest), i = subs.findIndex((s) => s[0] === b.dataset.sub);
    pickSub(subs[(i + by + subs.length) % subs.length][0]);
  }
  // View k of the destination in view picked from the ribbon (a click, Enter or an arrow): the ribbon is drawn anew,
  // so the focus goes to k's new tab, not to the page.
  function pickSub(k) {
    go(cur.dest, k);
    const again = byId(`sub-${k}`);
    if (again) again.focus();
  }
  // Before app.js's own keys (capture): 1 to 8 open the destinations, and app.js's 1 to 6 then do nothing. A modal or
  // a drawer stops them (parts/ct-overlays.js prevents the key's default before this runs).
  function onKey(e) {
    if (e.ctrlKey || e.altKey || e.metaKey || e.defaultPrevented) return;
    if (e.target && e.target.closest && e.target.closest('input, textarea, select, [contenteditable]:not([contenteditable="false"])')) return;
    const n = '12345678'.indexOf(e.key);
    if (e.key.length !== 1 || n < 0) return;
    e.preventDefault();
    go(DESTS[n][0], last[DESTS[n][0]] || null);
  }
  // The layout is fixed: every panel shows, in the default order and at its own length, with no control to move it,
  // set its width or drag its length (hidden here, so a screen reader does not offer them either; ct-shell.css hides
  // them too). Each panel keeps its collapse. This is for this page alone: app.fixedLayout keeps index.html's layout
  // (Customize's hide, order and length) as it was saved (app-layout.js save()).
  function fixLayout() {
    app.TABS.forEach(([t]) => {
      const l = app.layouts[t];
      if (l) Object.assign(l, { order: idsOn(t), hidden: [], lengths: {} });
    });
    app.panels.forEach((p) => {
      [p.el.querySelector('.panel-head .drag'), p.tools.size, p.tools.up, p.tools.down, p.el.querySelector('.panel-length')].forEach((el) => { if (el) el.hidden = true; });
    });
    app.applyLayout();
  }
  function wire() {
    byId('top-nav').addEventListener('click', onNav);
    byId('stats').addEventListener('click', onTileBefore, true);
    byId('kpi-strip').addEventListener('click', onTileAfter);
    document.querySelector('.ct-brand').addEventListener('click', onNav);
    byId('subribbon').addEventListener('click', (e) => { const b = e.target.closest('[data-sub]'); if (b) pickSub(b.dataset.sub); });
    byId('subribbon').addEventListener('keydown', onSubKey);
    Object.keys(POPS).forEach((id) => byId(id).addEventListener('click', () => toggle(id)));
    byId('pill-needs').addEventListener('click', () => app.goTo('needs'));
    byId('btn-keys').addEventListener('click', () => OV.keys(byId('btn-keys')));
    // After app.js's own click, which shows or hides Preferences.
    byId('customize-open').addEventListener('click', () => OV.follow(byId('customize'), byId('customize-open'), byId('customize-open')));
    // After app.js's Close, which gives the focus to Preferences' button (hidden on a phone): to the slot's opener (Menu).
    byId('customize-close').addEventListener('click', () => OV.back(byId('customize')));
    document.addEventListener('keydown', onKey, true);
    window.addEventListener('popstate', () => { cur = fromAddress(); apply(); draw(); });
  }
  const start0 = DA.start;
  // The shell starts once app.js's start has drawn the panels, even when its last step (the first read of the data)
  // throws: the strip, its Restart and the alerts are what is left to act with then. The error still goes up. Before
  // it: the steering bar picks the project of each panel that holds one (app-tabs.js needsPick()), the layout is not
  // saved (fixLayout()), and Projects and Foremen is on the Overview tab, where Telemetry's Projects & Foremen shows it.
  DA.start = function start() {
    DA.core(wraps);
    app.steers = true;
    app.fixedLayout = true;
    const machine = app.modules.get('machine');
    if (machine) machine.tab = 'overview';
    try { start0(); } finally { if (app.grid && byId('top-nav') && !started) shell(); }
  };
  function shell() {
    fixLayout();
    buildNav();
    cur = fromAddress();
    write(false);
    apply();
    openOne();
    // The overlays' keys first (capture, in this order): a modal's or a drawer's stop the shell's.
    OV.start({ app, go });
    wire();
    started = true;
    draw();
  }
})();

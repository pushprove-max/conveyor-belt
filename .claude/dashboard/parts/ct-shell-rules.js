// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's rules (index.html): the destination an address opens, a
// destination's address, the panels each view shows, the parts of the Tests panel each Tests view draws, the
// destinations' badges, the views' figures, the weekly meter, the project the steering bar steers, the KPI tiles'
// links, the Needs you count in Scope, the command palette's entries and matches, the Action Dock's filters and
// sections and its fold on Plan, the destination each key opens, the Plan stepper's stages, Start plan's sources, seats, body and armed confirmation, a role's model roster (the Rules picker's too), and the strip's scroll to its active destination. Each takes data and gives data, with no page: window.CT_SHELL holds them. parts/ct-shell.js draws from them; dashboard-logic.ct2-shell.test.mjs tests them.
(() => {
  'use strict';
  const num = (v) => typeof v === 'number' && Number.isFinite(v);
  const obj = (v) => (v && typeof v === 'object' ? v : null);
  // Each destination: its key, its name and the app.js tab it shows (the server's PART_TABS name that tab's parts).
  // The strip draws them in this order and the keys 1 to 9 open them by position in it (destByKey).
  const DESTS = [['live', 'Live Floor', 'overview'], ['queue', 'Queue', 'overview'], ['belt3d', '3D View', 'belt3d'], ['plan', 'Plan', 'plan'],
    ['rules', 'Rules', 'rules'], ['tests', 'Tests', 'tests'], ['selfheals', 'Self-heals', 'selfheals'], ['telemetry', 'Telemetry', 'overview'],
    ['benchmarks', 'Benchmarks', 'bench']];
  // The destination one key opens ('1' to '9', in DESTS' order), or null.
  const destByKey = (key) => (typeof key === 'string' && /^[1-9]$/.test(key) ? DESTS[Number(key) - 1] || null : null);
  // Each destination's views, its ?view=: [key, label, the panels it shows (null: each panel of its tab)]. Projects &
  // Foremen shows the machine's projects panel, which index.html puts on the Overview tab (parts/ct-shell.js). Rules'
  // views are parts/rules-studio.js's own: it shows their panels, and picks the view when the address names none.
  // Needs you is in the Action Dock on every view (DOCKED, below), in no view.
  const SUBS = {
    live: [['active', 'On the Belt', ['board-loop', 'belt']], ['push', 'Push & Checks', ['board-push']], ['release', 'Release', ['release']],
      ['landed', 'Landed Today', ['landed']], ['declined', 'Declined Findings', ['declined']], ['lanes', 'Lanes', ['lanes']]],
    queue: [['board', 'Held & Queued', ['board']], ['issues', 'All Open Issues', ['rules-issues']], ['umbrellas', 'Umbrellas', ['board']],
      ['forecast', 'Queue Forecast', ['rules-produce']]],
    tests: [['explorer', 'File Explorer', ['tests']], ['patterns', 'Commit Patterns', ['tests']], ['diffscan', 'Diff Scan', ['release-diffscan']],
      ['map', 'Test Map & Suite Speed', ['tests']], ['history', 'Edits, Removed & Actions', ['tests']], ['reset', 'Suite Reset', ['tests']],
      ['settings', 'Test Settings & Auto-file', ['tests-settings']]],
    benchmarks: window.DASH_BENCH_PAGES.map(([k, label]) => [k, label, null]),  // panels/index.js: the panel's own pages
    telemetry: [['health', 'Health Status', ['health']], ['perf', 'Performance (8 charts)', ['health']], ['tuning', 'Machine Tuning', ['health']],
      ['metrics', 'Metrics & Projections', ['metrics']], ['cost', 'Cost & Judge Replay', ['cost']], ['projects', 'Projects & Foremen', ['machine']]],
    rules: [['projects', 'All projects', ['machine-all']], ['rules', 'Rules (7 groups)', ['rules']], ['lanes', 'Lanes', ['rules']],
      ['presets', 'Presets', ['rules-presets']], ['setup', 'Setup Wizard', []], ['prices', 'Model Prices', ['rules-prices']]],
  };
  // The destinations whose page part picks the view when the address names none (Rules: Setup or Rules; Benchmarks:
  // the Live Run while a run goes, else the Scoreboard).
  const OWN = new Set(['rules', 'benchmarks']);
  const subsOf = (dest) => SUBS[dest] || [];
  const subOf = (dest, key) => subsOf(dest).find((s) => s[0] === key) || null;
  const destOf = (key) => DESTS.find((d) => d[0] === key) || null;
  const firstSub = (dest) => (OWN.has(dest) || !subsOf(dest).length ? null : subsOf(dest)[0][0]);

  // The destination and view an address opens: tab, the app.js tab in view; view, the address's ?view=; hash, its
  // hash with no #; has, which of its other parameters it has ({notesOf, notes, declined}), and ids, the tab's panels. A
  // view no destination of the tab has opens the tab's first destination, but Release's notes and a card's declined
  // findings, on Live Floor, and a #panel-<id> of one of ids (an old Board's KPI tile link) the view that shows it.
  function route(tab, view, hash, has = {}) {
    const dests = DESTS.filter((d) => d[2] === tab);
    if (!dests.length) return { dest: 'live', sub: firstSub('live') };
    const hit = dests.find(([d]) => subOf(d, view));
    if (hit) return { dest: hit[0], sub: view };
    const panel = typeof hash === 'string' && hash.startsWith('panel-') ? hash.slice(6) : '';
    const at = panel && Array.isArray(has.ids) && has.ids.includes(panel) ? landing(panel, tab, has.ids) : null;
    if (at) return at;
    if (tab === 'overview' && (hash === 'release-notes' || has.notesOf || has.notes)) return { dest: 'live', sub: 'release' };
    if (tab === 'overview' && has.declined) return { dest: 'live', sub: 'declined' };
    return { dest: dests[0][0], sub: firstSub(dests[0][0]) };
  }
  // The address of destination dest at view sub, made from address href: the tab and the view (?view=; Rules and
  // Benchmarks keep their own while they stay on it: OWN). Every other parameter stays, but Rules' ?rule= and ?group= on
  // another tab. The hash goes, but #release-notes on Release. A
  // destination that is not one gives href as it was.
  function addressOf(href, dest, sub) {
    const u = new URL(href), d = destOf(dest);
    if (!d) return u.toString();
    const stays = u.searchParams.get('tab') === d[2];
    u.searchParams.set('tab', d[2]);
    if (subOf(dest, sub)) u.searchParams.set('view', sub);
    else if (!(stays && OWN.has(dest))) u.searchParams.delete('view');
    // ?rule= and ?group= are Rules' one-time asks (rules-rows.js reads them once a project shows): no other tab keeps them.
    if (d[2] !== 'rules') ['rule', 'group'].forEach((k) => u.searchParams.delete(k));
    if (!(dest === 'live' && sub === 'release' && u.hash === '#release-notes')) u.hash = '';
    return u.toString();
  }
  // An address that names a destination by its key in ?tab= where its app.js tab has another name (a link at
  // ?tab=benchmarks&view=compare): the destination's own address (addressOf), at the address's view when the
  // destination has that view, else at its first. null for every other address (an app.js tab, or no destination).
  function destAddress(href) {
    const u = new URL(href), d = destOf(u.searchParams.get('tab'));
    if (!d || d[0] === d[2]) return null;
    const view = u.searchParams.get('view');
    return addressOf(href, d[0], subOf(d[0], view) ? view : firstSub(d[0]));
  }
  // The panels of ids (the panels of dest's tab, in order) that view sub of dest shows. A panel that no view of its tab
  // names shows on the first view of the tab's first destination: a new panel is never left out of every view.
  function shownPanels(dest, sub, ids) {
    const d = destOf(dest), s = subOf(dest, sub);
    if (!d || !s || !Array.isArray(s[2])) return ids.slice();
    const mates = DESTS.filter((x) => x[2] === d[2]).map((x) => x[0]);
    const named = new Set(mates.flatMap((k) => subsOf(k).flatMap((x) => (Array.isArray(x[2]) ? x[2] : []))));
    const home = mates[0] === dest && firstSub(dest) === sub;
    return ids.filter((id) => s[2].includes(id) || (home && !named.has(id)));
  }
  // The tab of the Health panel (parts/health-tuning.js) that view sub of dest shows: Telemetry's Performance and
  // Machine Tuning views show those tabs, and every other view (Health Status, or a view where the panel is hidden)
  // shows Status, so Performance's live reads stop when its view is left.
  const healthTab = (dest, sub) => (dest === 'telemetry' && (sub === 'perf' || sub === 'tuning') ? sub : 'status');
  // The parts of the Tests panel that each of the Tests views showing it draws (parts/tests-rows.js reads the view
  // from the page's root): table (the figures, the table and the bar of the files selected), patterns (Commit
  // patterns), map (the Test map and Suite speed), history (Test edits by cards, Removed by Optimize and Recent
  // actions) and reset (Suite reset, parts/tests-reset.js: drawn on its own view alone, never where each part shows).
  // null: each part (index.html, or a view that does not show the panel).
  const TESTS_PARTS = { explorer: ['table'], patterns: ['patterns'], map: ['map'], history: ['history'], reset: ['reset'] };
  const testsParts = (dest, sub) => (dest === 'tests' && Object.hasOwn(TESTS_PARTS, sub) ? TESTS_PARTS[sub] : null);
  // Where a jump to panel id (of tab, whose panels are ids) lands: view, the view the jump asks for (Needs you's View in
  // Lanes asks Rules › Lanes), when a destination of tab has it and it shows the panel; else the first view that shows
  // it, or null.
  function landing(id, tab, ids, view) {
    const asked = DESTS.find(([d, , t]) => t === tab && typeof view === 'string' && subOf(d, view) && shownPanels(d, view, ids).includes(id));
    if (asked) return { dest: asked[0], sub: view };
    for (const [d, , t] of DESTS) {
      if (t !== tab) continue;
      if (!subsOf(d).length) return { dest: d, sub: null };
      const s = subsOf(d).find((x) => shownPanels(d, x[0], ids).includes(id));
      if (s) return { dest: d, sub: s[0] };
    }
    return null;
  }
  // A KPI tile's link (a click with a key held opens it): v2's address of the view that shows panel id, from href,
  // with the panel's anchor. at: landing() of the panel; none gives the address of the tab alone.
  function tileHref(href, id, tab, at) {
    const u = new URL(at ? addressOf(href, at.dest, at.sub) : href);
    if (!at) { u.searchParams.set('tab', tab); u.searchParams.delete('view'); }
    u.hash = `panel-${id}`;
    return u.toString();
  }

  // Each destination's badge, {key: [count, tone]} (no key: none), as the mockup counts them: Live Floor, the loops
  // paused (each project not running, and one for the machine paused by you or by the all-projects daily limit); Tests,
  // the test files flaky or slower than usual; Self-heals, the entries on its list; Telemetry, Health's faults; Rules,
  // what its panels say needs you. f: {projects (the machine part's), paused, files (the Tests part's), heals, faults, rules}.
  function badges(f) {
    const out = {}, put = (k, n, tone) => { if (num(n) && n > 0) out[k] = [n, tone]; };
    const projects = Array.isArray(f.projects) ? f.projects.filter((p) => obj(p)) : [];
    const files = Array.isArray(f.files) ? f.files.filter((x) => obj(x) && ((num(x.flaky) && x.flaky > 0) || x.slower === true)) : [];
    put('live', projects.filter((p) => p.state !== 'running').length + (f.paused ? 1 : 0), 'warn');
    put('tests', files.length, 'warn');
    put('selfheals', f.heals, 'info');
    put('telemetry', f.faults, 'bad');
    put('rules', f.rules, 'warn');
    return out;
  }
  // The figure on each view's tab of dest, {key: text} (no key: none). x: {count(id): the count panel id's head shows,
  // or null; read(id): part id's data for the project in view, or null; rules(k): the count Rules' own bar gives view k,
  // or null; faults: Health's faults; money(usd): a dollar figure; one: the project the page is filtered to, or null}.
  // Benchmarks' Live Run says LIVE or Idle; Rules' Lanes, the cards at once in force. Push & Checks counts the commits landed and not pushed of the project in
  // view; Lanes, the lanes set up (Fast and Research) of each project, or of the one the page is filtered to.
  const lanesOf = (r) => (obj(r.fast) ? 1 : 0) + (obj(r.research) ? 1 : 0);
  const FIGURES = {
    live: {
      active: (x) => x.count('belt'), landed: (x) => x.count('landed'), declined: (x) => x.count('declined'),
      push: (x) => { const b = obj(x.read('board')); return b && Array.isArray(b.unpushed) ? b.unpushed.length : null; },
      lanes: (x) => {
        const l = obj(x.read('lanes'));
        if (!l || !Array.isArray(l.records)) return null;
        return l.records.filter((r) => obj(r) && (!x.one || r.repo === x.one)).reduce((n, r) => n + lanesOf(r), 0);
      },
    },
    queue: {
      board: (x) => { const b = obj(x.read('board')); return b && Array.isArray(b.queue) && Array.isArray(b.held) ? b.queue.length + b.held.length : null; },
      issues: (x) => { const o = obj(obj(x.read('rules')) && x.read('rules').open); return o && num(o.count) ? o.count : null; },
    },
    tests: {
      explorer: (x) => { const t = obj(obj(x.read('tests')) && x.read('tests').tests); return t && Array.isArray(t.files) ? t.files.length : null; },
      history: (x) => { const t = obj(obj(x.read('tests')) && x.read('tests').tests); return t && Array.isArray(t.edits) ? t.edits.length : null; },
    },
    benchmarks: { run: (x) => { const b = obj(x.read('bench')); if (!b) return null; const l = obj(obj(b.bench) && b.bench.live); return l && l.state === 'running' ? 'LIVE' : 'Idle'; } },
    telemetry: { health: (x) => (num(x.faults) && x.faults > 0 ? x.faults : null), projects: (x) => x.count('machine') },
    rules: {
      projects: (x) => { const m = obj(x.read('machine')); return !m ? null : num(m.dayUsd) && m.dayUsd > 0 ? x.money(m.dayUsd) : 'Off'; },
      rules: (x) => x.rules('rules'), presets: (x) => x.rules('presets'), setup: (x) => x.rules('setup'), prices: (x) => x.rules('prices'),
      // Lanes: Cards at once in force (each card at once is a lane), as the mockup says it: "3 cards".
      lanes: (x) => { const n = x.rules('lanes'); return n === null ? null : `${n} ${n === '1' ? 'card' : 'cards'}`; },
    },
  };
  function subFigures(dest, x) {
    const out = {};
    Object.entries(FIGURES[dest] || {}).forEach(([k, fn]) => {
      let v;
      try { v = fn(x); } catch { v = null; }
      if (v !== null && v !== undefined && v !== '') out[k] = String(v);
    });
    return out;
  }
  // The weekly meter of Machine Pulse: the first weekly-limit reading of the Health part (limits) and the weekly-limit
  // guard of that reading's own project (the machine part's projects), never another project's. null: none read.
  function weekly(limits, projects) {
    const lim = Array.isArray(limits) ? limits.find((l) => obj(l) && num(l.pct)) : null;
    if (!lim) return null;
    const p = Array.isArray(projects) ? projects.find((x) => obj(x) && typeof x.repo === 'string' && x.repo === lim.repo) : null;
    return { pct: Math.round(lim.pct), guard: p && num(p.guard) ? p.guard : null, repo: typeof lim.repo === 'string' ? lim.repo : null };
  }
  // Machine Pulse's quick action of one project (the machine part's project): 'pause' or 'resume', as its own record
  // says (mode: run is Pause), else as its state says (running is Pause).
  const projectAct = (p) => (obj(p) && p.mode ? (p.mode === 'run' ? 'pause' : 'resume') : (obj(p) && p.state === 'running' ? 'pause' : 'resume'));
  // The project the steering bar steers, of repos (the host's projects): the address's ?repo= (want) when it is one,
  // else the one the panels' part holds (held: the project the server steers for none), else the first.
  function steered(want, repos, held) {
    const list = Array.isArray(repos) ? repos.filter((r) => typeof r === 'string') : [];
    if (list.includes(want)) return want;
    return list.includes(held) ? held : (list[0] || null);
  }
  // The Needs you count of the project Scope shows (issue 2776): head.js's Needs you tile (read) over each part as its
  // panel shows it (shown(id, data): the part cut to the project Scope filters to, app-tabs.js shownData), so a card of
  // a project Scope leaves out is not counted. null when the tile reads no count.
  function needsCount(read, part, shown) {
    const scoped = (id) => { const d = part(id); return obj(d) ? shown(id, d) : d; };
    try { const r = read(scoped); return obj(r) && num(r.value) ? r.value : null; } catch { return null; }
  }
  // The command palette's entries (parts/ct-overlays.js): each view of each destination ("Tests › Diff Scan"; a
  // destination with no views by its name), and the actions. Group: the chip.
  const GROUPS = { live: 'Operate', queue: 'Operate', belt3d: 'Operate', tests: 'Verify', selfheals: 'Verify', benchmarks: 'Verify', telemetry: 'Observe', rules: 'Configure', plan: 'Plan' };
  const PALETTE = Object.freeze([
    ...DESTS.flatMap(([k, name]) => (subsOf(k).length ? subsOf(k).map(([s, label]) => ({ label: `${name} › ${label}`, group: GROUPS[k], dest: k, sub: s })) : [{ label: name, group: GROUPS[k], dest: k, sub: null }])),
    { label: 'Toggle Dark / Light Theme', group: 'Prefs', act: 'theme' },
    { label: 'Toggle Comfortable / Compact Density', group: 'Prefs', act: 'density' },
    { label: 'Account & Security (Users / MFA)', group: 'Admin', act: 'account' },
  ].map((e) => Object.freeze(e)));
  // The entries whose label or group holds the words typed (q; any case), the first max of them in the list's order.
  // A label is read as the palette shows it: a `code` span's backticks are not shown (ct-overlays.js paint), so a
  // search across one finds it.
  function paletteHits(entries, q, max = 16) {
    const want = String(q || '').trim().toLowerCase();
    return (Array.isArray(entries) ? entries : []).filter((e) => obj(e) && typeof e.label === 'string' && (!want || e.label.replace(/`/g, '').toLowerCase().includes(want) || String(e.group || '').toLowerCase().includes(want))).slice(0, max);
  }
  // The palette's entries now (the mockup's: M5885-5887): base (PALETTE), then each card on the belt (cards: the Belt
  // part's, {repo, card, issue, title}) at Live Floor › On the Belt, then each Rules group (groups: panels/rules.js's,
  // {key, name}) at Rules › Rules. A card or a group of any other shape is left out. ref(card): the Board's label of a
  // card (parts/app-text.js issueLabel: "#57", or an issue-0 card's snapshot name); a card's entry keeps it and its
  // title apart (ref, title), and its label is the two, which the search reads.
  function paletteEntries(base, cards, groups, ref) {
    const str = (v) => typeof v === 'string' && v !== '';
    const belt = (Array.isArray(cards) ? cards : []).filter((c) => obj(c) && Number.isInteger(c.issue) && c.issue >= 0 && str(c.title) && str(c.repo) && str(c.card))
      .map((c) => { const r = ref(c); return { label: `${r} ${c.title}`, ref: r, title: c.title, group: `On the belt · ${c.repo}`, dest: 'live', sub: 'active', card: `${c.repo}:${c.card}` }; });
    const sets = (Array.isArray(groups) ? groups : []).filter((g) => obj(g) && str(g.key) && str(g.name))
      .map((g) => ({ label: `Rule Group: ${g.name}`, group: 'Rules', dest: 'rules', sub: 'rules', set: g.key }));
    return (Array.isArray(base) ? base : []).concat(belt, sets);
  }
  // The t and d keys: the Theme and the Density they change to from now (Theme: dark and light in turn, System to dark).
  const TOGGLES = { theme: ['dark', 'light'], density: ['comfortable', 'compact'] };
  const toggled = (name, now) => { const [a, b] = TOGGLES[name]; return now === a ? b : a; };
  // The Needs you Action Dock (the mockup's: M7350-7367): the panel it holds on every view (DOCKED: in no view's list)
  // and its filters, each [key, label]. Each group of the panel (its data-group: a kind of
  // .claude/scripts/dashboard_needs.json, decisions or opened) is under one filter: asks and decisions under Asks &
  // Decisions; waiting, before and pipeline under Approvals; blocked under Blocked; opened under External; each other
  // kind, one added to that list later too, under Alerts.
  const DOCKED = 'needs';
  const DOCK_FILTERS = Object.freeze([['all', 'All'], ['asks', 'Asks & Decisions'], ['approvals', 'Approvals'], ['blocked', 'Blocked'], ['external', 'External'], ['alerts', 'Alerts']]);
  const DOCK_OF = Object.freeze({ asks: 'asks', decisions: 'asks', waiting: 'approvals', before: 'approvals', pipeline: 'approvals', blocked: 'blocked', opened: 'external' });
  const dockFilterOf = (group) => (Object.prototype.hasOwnProperty.call(DOCK_OF, group) ? DOCK_OF[group] : 'alerts');
  // Each filter's count ({all, asks, approvals, blocked, external, alerts}) of counts ({group: n}, panels/needs.js
  // counts()). A count that is not a whole number above 0 counts nothing; counts not read (null) give null.
  function dockCounts(counts) {
    if (!obj(counts)) return null;
    const c = Object.fromEntries(DOCK_FILTERS.map(([k]) => [k, 0]));
    Object.entries(counts).forEach(([g, n]) => { if (Number.isInteger(n) && n > 0) { c[dockFilterOf(g)] += n; c.all += n; } });
    return c;
  }
  // The filter the dock shows: want while it is a filter that counts something (c: dockCounts()), else All, so a
  // filter whose last item was answered goes back to All.
  const dockFilter = (want, c) => (want !== 'all' && DOCK_FILTERS.some(([k]) => k === want) && obj(c) && c[want] > 0 ? want : 'all');
  // Whether filter f shows the panel's group, or the dock's section of that key (DOCK_SECTIONS).
  const dockShows = (f, group) => f === 'all' || dockFilterOf(group) === f;
  // The dock's sections, in the mockup's order (M7401-7408), each [key, title, the tone of its count]: each section
  // holds the panel's group of its key, and System & Queue Alerts holds each other group (each kind with no section
  // here, one added to the list later too). The mockup's indigo and violet counts are info here: app.chip() has no such tone.
  const DOCK_SECTIONS = Object.freeze([['opened', 'Issues from others', 'info'], ['asks', 'Active Asks', 'warn'], ['decisions', 'Open Decisions', 'info'],
    ['waiting', 'Approve visible change', 'info'], ['before', 'Approve before build', 'info'], ['blocked', 'Blocked cards', 'bad'],
    ['pipeline', 'Pipeline changes held for you', 'warn'], ['alerts', 'System & Queue Alerts', 'bad']]);
  const dockSectionOf = (group) => (DOCK_SECTIONS.some(([k]) => k === group) ? group : 'alerts');
  // The sections of the panel's groups (their keys, in the panel's order) with each one's count (counts: {group: n},
  // panels/needs.js counts(); a count that is not a whole number above 0 counts nothing): [{key, title, tone, n,
  // groups}], in the mockup's order, each with its groups in the panel's order; a section with no group is left out.
  // counts not read (null: the part failed, and the panel keeps its last rows): each n is null, never 0.
  function dockSections(groups, counts) {
    const c = obj(counts), gs = Array.isArray(groups) ? groups.filter((g) => typeof g === 'string' && g) : [];
    return DOCK_SECTIONS.map(([key, title, tone]) => {
      const own = gs.filter((g) => dockSectionOf(g) === key);
      return { key, title, tone, n: c ? own.reduce((s, g) => s + (Number.isInteger(c[g]) && c[g] > 0 ? c[g] : 0), 0) : null, groups: own };
    }).filter((s) => s.groups.length);
  }
  // The destinations that fold the Action Dock away on entry (Plan: its stepper takes the page's width).
  const DOCK_FOLDS = new Set(['plan']);
  // The dock after a move to destination to: dock is {open, kept, at} (at: the destination it was last set for; kept:
  // whether it was open on the entry to a folding destination, else null). The entry closes it and keeps its state, a
  // move out puts that state back, and every other move leaves it as it is, so n still shows or hides it there.
  function dockMove(dock, to) {
    const from = DOCK_FOLDS.has(dock.at), into = DOCK_FOLDS.has(to);
    if (!from && into) return { open: false, kept: dock.open, at: to };
    if (from && !into) return { open: typeof dock.kept === 'boolean' ? dock.kept : dock.open, kept: null, at: to };
    return { open: dock.open, kept: dock.kept, at: to };
  }
  // The Plan stepper's stages (the mockup's M2291-2297), each [number, name, line, the artifact that completes it]:
  // plan (the plan's saved record, plan.json), decision and mockup (its artifacts), review (a review round done and
  // not stale) and filed (its held issues filed).
  const PLAN_STAGES = Object.freeze([[1, 'Start plan', 'Brief and seats', 'plan'], [2, 'Decisions', 'Choose options', 'decision'],
    [3, 'Mockup lab', 'Pin and compare', 'mockup'], [4, 'Review plan', 'Reviewers and judge', 'review'], [5, 'File held issues', 'Preflight and batch', 'filed']]);
  // The stages from saved ({artifact: true} for each artifact the plan has saved) at stage at: each {n, name, line,
  // done, open}. Done comes from the saved artifact alone, never from a click; a stage is open when each stage before it
  // is done, so the way forward stays shut until the stage before has its artifact. Stage 3 is open too while the plan
  // has a saved mockup (saved.mockup): a mockup version opens in the Mockup lab while a decision has no pick. A saved
  // mockup with version false (no version listed, as a batch that needs none saves it: PLAN_MOCKUP.savedOf) does not
  // open it, as the lab would have no version to show. Stage 4 is open too while the Decisions tick is (saved.decision):
  // a plan that needs no mockup gets the Mockup lab tick only from a batch drafted with none, and Review plan is the
  // Board's way to draft it (bug: such a plan could never reach Review plan). Stage 5 is
  // open too while the plan has a filing journal (saved.filing): a filing begun can go on, or wait for what GitHub
  // holds, after its review went stale; and while it has a batch (saved.batch, PLAN_MOCKUP.savedOf): the drafted
  // issues show while their review runs or after it fails (File stays gated by a preflight, which checks the review).
  // at: the stage asked for, cut to the last open stage (an unknown one is 1). met: the count done.
  function planStages(saved, want) {
    const s = obj(saved) || {};
    let open = true;
    const stages = PLAN_STAGES.map(([n, name, line, art]) => {
      const kept = (art === 'mockup' && s.mockup === true && s.version !== false) || (art === 'review' && s.decision === true)
        || (art === 'filed' && (s.filing === true || s.batch === true));
      const st = { n, name, line, done: s[art] === true, open: open || kept };
      open = open && st.done;
      return st;
    });
    const asked = Number.isInteger(want) && want >= 1 && want <= stages.length ? want : 1;
    const at = stages.filter((x) => x.open && x.n <= asked).pop().n;
    return { stages, at, met: stages.filter((x) => x.done).length };
  }
  // Stage s's button (the mockup's M2340-2347) with stage at in view: num, a tick when s is done and not in view, else
  // its number. A saved plan shows a short count and keeps the full line for the tooltip.
  function planStepLine(s, at, c) {
    const num = s.done && s.n !== at ? '✓' : String(s.n);
    if (!obj(c)) return { num, line: s.line };
    if (s.n === ({ start: 1, chat: 2, mockup: 3, review: 4 })[c.kind]) return { num, count: 'running', line: 'running' };
    if (s.n === 1) return { num, count: c.spend, line: s.line };
    if (s.n === 2) {
      const count = `${c.decided}/${c.decisions}`;
      return { num, count, line: `${count} decided` };
    }
    if (s.n === 3) return { num, count: c.version || 'Optional', line: `${c.version || 'No version yet'} · ${c.pins} open pins` };
    if (s.n === 4) return { num, count: c.review, line: `${c.findings} findings · ${c.open} open` };
    const line = c.issues === null ? 'Batch refused' : `${c.issues} issues`;
    return { num, count: c.held ? 'Held' : c.issues === 0 ? 'No draft' : line, line };
  }
  // The artifacts a plan record of GET api/plans (`conveyor.sh plan list`) shows saved: plan, for a record with its id;
  // decision, mockup, review and filed from its saved ({decision, mockup, review, filed}, lib/planrun.sh plansaved()),
  // each only when it is true. A record with no id, or no saved of that shape (an older engine's), saves none of them.
  // filing: the record has a filing journal (its filing, lib/planrun.sh planfiling()).
  const SAVED_KEYS = ['decision', 'filed', 'mockup', 'review'];
  function planSaved(rec) {
    const plan = Boolean(obj(rec) && typeof rec.id === 'string' && /^[0-9a-f]{12}$/.test(rec.id)), s = plan ? obj(rec.saved) : null;
    const ok = Boolean(s) && !Array.isArray(s) && Object.keys(s).sort().join() === SAVED_KEYS.join() && SAVED_KEYS.every((k) => typeof s[k] === 'boolean');
    return Object.assign({ plan, filing: plan && obj(rec.filing) !== null }, ...SAVED_KEYS.map((k) => ({ [k]: ok && s[k] })));
  }
  function planReviewNeedsWork(p) {
    const review = window.PLAN_REVIEW.roundOf(p);
    return review.bad || review.left || review.round?.stale || review.round?.findings.some((f) => !window.PLAN_REVIEW.dispOf(f));
  }
  // Ready opens File for preflight. Only File can decide whether the batch may be filed.
  function planDestination(p) {
    if (p.deletedAt) return ['Trash', null];
    const saved = planSaved(p);
    if (saved.filed) return ['Filed', 5];
    if (planBusy([p])) return ['Running', p.filing?.running ? 5 : p.round?.state === 'running' ? 4 : 2];
    if (saved.filing) return ['Needs you', 5];
    const D = window.PLAN_DEC, { list, bad } = D.decisionsOf(p);
    if (planResumable(p) || !saved.decision || bad || D.decidedOf(list, D.revisitOf(p)) < list.length) return ['Needs you', 2];
    if (planReviewNeedsWork(p)) return ['Needs you', 4];
    if (saved.review && p.batchFresh === true && window.PLAN_FILE.batchOf(p).list.length) return ['Ready', 5];
    return ['Needs you', p.round || p.batch ? 4 : saved.mockup ? 3 : 2];
  }
  const PLAN_QUERY_MAX = 128;
  function planList(list, { q, filter, sort }) {
    const counts = { All: 0, 'Needs you': 0, Running: 0, Ready: 0, Filed: 0, Trash: 0 }, rows = [];
    const query = q.slice(0, PLAN_QUERY_MAX).trim().toLowerCase();
    for (const p of list) {
      const [status, stage] = planDestination(p);
      counts[status]++;
      if (status !== 'Trash') counts.All++;
      if (filter === 'All' ? status === 'Trash' : status !== filter) continue;
      const title = window.PLAN_STEPPER.titleOf(p);
      if (!title.toLowerCase().includes(query) && !p.id.toLowerCase().includes(query)) continue;
      const time = Date.parse(sort === 'Newest' ? p.created : p.updated);
      rows.push({ p, title, stage, time: Number.isFinite(time) ? time : -Infinity });
    }
    rows.sort((a, b) => (sort === 'Name' ? a.title.localeCompare(b.title, 'en', { sensitivity: 'base' }) : b.time - a.time)
      || a.p.id.localeCompare(b.p.id));
    return { counts, rows };
  }
  // ---- Plan's stage 1, Start plan (parts/plan-page.js) ----
  // The sources a plan starts from (the mockup's M1762-1766), each [key, label, what one record of it is called]: a new
  // prompt has no record; an issue, a report or a note is picked from its list (planRecords), and comes before the
  // brief in the message the planner gets.
  const PLAN_SOURCES = Object.freeze([['prompt', 'New prompt', null], ['issue', 'GitHub issue', 'open issue'],
    ['report', 'Research report', 'research report'], ['note', 'Foreman note', 'Foreman note']]);
  // The badge of source key's card (the mockup's M1762-1766), from recs, its record list (planRecords): "Empty brief"
  // for a new prompt, else the count of the list with the source's word; "not read" while the list is not read.
  const BADGE_WORDS = { issue: 'open', report: 'reports', note: 'items' };
  function planSourceBadge(key, recs) {
    if (!Object.prototype.hasOwnProperty.call(BADGE_WORDS, key)) return 'Empty brief';
    return Array.isArray(recs) ? `${recs.length} ${BADGE_WORDS[key]}` : 'not read';
  }
  // The model family of seat ({cli, model}), by the rule of the mockup's M539-549: by its model's name (claude, gpt,
  // gemini, and the OpenCode families of the mockup's model list: deepseek, qwen), else by its CLI's own models
  // (Claude's, Codex's); 'unknown' for any other.
  const FAMILY_NAMES = [['claude', 'anthropic'], ['gpt', 'openai'], ['gemini', 'google'], ['deepseek', 'deepseek'], ['qwen', 'qwen']];
  function seatFamily(seat) {
    const s = obj(seat) || {}, m = typeof s.model === 'string' ? s.model.toLowerCase() : '';
    const named = FAMILY_NAMES.find(([word]) => m.includes(word));
    if (named) return named[1];
    return s.cli === 'claude' ? 'anthropic' : s.cli === 'codex' ? 'openai' : 'unknown';
  }
  // A reviewer seat's family chip against the planner's (M549-554), {text, tone}: Unknown family when either family is
  // unknown, Same family (a warning: a reviewer of the planner's family shares its blind spots), else Other family.
  function planFamily(planner, seat) {
    const pf = seatFamily(planner), rf = seatFamily(seat);
    if (pf === 'unknown' || rf === 'unknown') return { text: 'Unknown family', tone: 'quiet' };
    return pf === rf ? { text: 'Same family', tone: 'warn' } : { text: 'Other family', tone: 'ok' };
  }
  // A plan's cap in dollars as `plan start --usd` takes it: PLAN_USD of dashboard_server_plans.py, from PLAN_USD_MIN.
  const PLAN_USD = /^[0-9]{1,6}(\.[0-9]{1,6})?$/;
  // The least cap: the route checks Python's str() of the number sent, which is in e-notation below 0.0001 (1e-05).
  const PLAN_USD_MIN = 0.0001;
  // The cap typed (text), as {usd} (null when none is typed: the host's default) or {error}.
  function planCap(text) {
    const t = typeof text === 'string' ? text.trim() : '';
    if (!t) return { usd: null };
    const usd = Number(t);
    return PLAN_USD.test(t) && usd >= PLAN_USD_MIN ? { usd } : { error: `A budget cap is a number of dollars from ${PLAN_USD_MIN}, up to 6 digits and 6 decimals, not ${t}.` };
  }
  // The dollars of cap usd (a planCap usd) as its chip shows them: the number sent, with 2 decimals at least ($7.50,
  // $0.001), never rounded to cents. PLAN_USD_MIN keeps String() out of e-notation.
  function planCapText(usd) {
    const s = String(usd);
    return `$${(s.split('.')[1] || '').length > 2 ? s : usd.toFixed(2)}`;
  }
  // The grounding state of a plan record (its `ground`, which `plan list` gives: lib/planrun.sh) as stage 1 shows it
  // (M1791, M1824-1832): {state, tone (the chip's), step (step 1's tone: info only while the run grounds)}. A value
  // other than the engine's 4, or none (no plan in view), is pending.
  const PLAN_GROUND_TONES = { pending: 'quiet', running: 'info', complete: 'ok', failed: 'bad' };
  const PLAN_GROUND_STEPS = ['1. Sync read-only worktree', '2. Read pack and area rules', '3. Harvest :root CSS tokens', '4. Generate grounded decisions'];
  function planGround(ground) {
    const state = Object.hasOwn(PLAN_GROUND_TONES, ground) ? ground : 'pending';
    return { state, tone: PLAN_GROUND_TONES[state], step: state === 'running' ? 'info' : 'quiet' };
  }
  const RECORD_LABEL = 160;  // the most characters of a record's text in its menu entry
  const cut = (s, n) => (s.length > n ? `${s.slice(0, n - 1)}…` : s);
  const text = (v) => (typeof v === 'string' ? v.trim() : '');
  // Part data d's own record of project repo: d itself, or its others' entry (the Board and Rules parts); else null.
  const partOf = (d, repo) => (obj(d) && d.repo === repo ? d : obj(d) && obj(d.others) && Object.prototype.hasOwnProperty.call(d.others, repo) ? obj(d.others[repo]) : null);
  // The records Start plan's source key lists for project repo (the mockup's M1773-1779), each {id, label, brief}, the
  // brief a pick puts in the brief box (M1862-1865), with what the planner cannot read in its worktree of main: an
  // issue, each open issue of the Rules part's open.issues (the same list the Board part has), its brief with the
  // issue's lead (the first paragraph of its body); a report, each of the Rules part's researchReports (the snapshot's:
  // the research lane's reports/), its brief with what the report found (its line of reports/INDEX.md); a note, each
  // note of the Health part's pluginBugs of repo (the Foreman's plugin-bugs.md). parts is {health, rules}, each a
  // part's data or null. null when the part that lists them is not read, or its list is not there.
  function planRecords(key, parts, repo) {
    const p = obj(parts) || {};
    if (key === 'issue') {
      const b = partOf(p.rules, repo), op = b && obj(b.open), xs = op && Array.isArray(op.issues) ? op.issues : null;
      return xs && xs.filter((x) => obj(x) && Number.isInteger(x.issue) && x.issue > 0).map((x) => {
        const t = text(x.title), id = `#${x.issue}`, lead = text(x.lead);
        return { id, label: cut(t ? `${id} ${t}` : id, RECORD_LABEL), brief: `${t ? `Plan GitHub issue ${id}: ${t}` : `Plan GitHub issue ${id}.`}${lead ? `\n\n${lead}` : ''}` };
      });
    }
    if (key === 'report') {
      const r = partOf(p.rules, repo), xs = r && Array.isArray(r.researchReports) ? r.researchReports : null;
      return xs && xs.filter((x) => obj(x) && text(x.path)).map((x) => {
        const t = text(x.title), id = text(x.path), found = text(x.found);
        return { id, label: cut(t && t !== id ? `${t} (${id})` : id, RECORD_LABEL), brief: `Plan from research report ${id}${t ? `: ${t}` : '.'}${found ? `\n\nIt found: ${found}` : ''}` };
      });
    }
    if (key === 'note') {
      const h = obj(p.health), bugs = h && Array.isArray(h.pluginBugs) ? h.pluginBugs : null;
      if (!bugs) return null;
      const seen = new Map();  // a note's id given again (two notes of one time and card) is told apart by its count
      return bugs.filter((b) => obj(b) && b.repo === repo && Array.isArray(b.notes)).flatMap((b) => b.notes
        .filter((n) => obj(n) && text(n.text)).map((n) => {
          const at = text(n.at), card = text(n.card) && n.card !== '-' ? text(n.card) : '';
          const one = [at, card && `card ${card}`].filter(Boolean).join(' · ') || cut(text(n.text), 60), k = (seen.get(one) || 0) + 1;
          seen.set(one, k);
          return { id: k > 1 ? `${one} (${k})` : one, label: cut(`${at ? `${at} · ` : ''}${text(n.text)}`, RECORD_LABEL), brief: text(n.text) };
        }));
    }
    return null;
  }
  // Plan's local choice lasts until the Board scope changes or the project leaves the host.
  function planProject(data, global, local) {
    const repos = Array.isArray(data.repos) && data.repos.includes(global) ? data.repos : [global];
    const repo = repos.includes(local) ? local : global;
    const d = repo === data.repo ? data : Object.prototype.hasOwnProperty.call(data.others || {}, repo) && data.others[repo];
    return { repos, repo, d: d && d.repo === repo ? d : null };
  }
  // A new draft or a missing selection must never borrow another plan's workspace.
  function planInView(list, open) {
    return open && Array.isArray(list) ? list.find((x) => obj(x) && x.id === open) || null : null;
  }
  const strs = (v) => (Array.isArray(v) ? v.filter((x) => typeof x === 'string' && x) : []);
  const PLAN_MODEL = /^[A-Za-z0-9][A-Za-z0-9._:/@[\]-]{0,191}$/;  // a model name, as dashboard_server.py's MODEL takes it
  // A role's model roster, the Rules tab's role picker's (parts/rules-rows.js) and Start plan's seats': bareModel, an
  // OpenCode model as OpenCode lists it and the record holds it, without the opencode: mark it is in force with;
  // roleModels, what an installed CLI c offers (o: its models) with the pack's models for it (role s's allowed) after
  // them, each once; ownEfforts, the efforts the Antigravity model m takes, from role s's modelEfforts (modeleffs() of
  // lib/paths.sh: agy refuses another), else null: its CLI's.
  const bareModel = (c, m) => (c === 'opencode' && typeof m === 'string' ? m.replace(/^opencode:/, '') : m);
  const roleModels = (s, c, o) => (!o ? [] : Array.from(new Set(strs(o.models).concat(strs(obj(s) && obj(s.allowed) ? s.allowed[c] : null)))));
  const ownEfforts = (s, cli, m) => (cli === 'antigravity' && obj(s) && obj(s.modelEfforts) && Array.isArray(s.modelEfforts[m]) ? s.modelEfforts[m] : null);
  // A seat ({cli, model, effort, other}) from a role of the Rules part (modelSettings.<role>: agent, model, effort in
  // force; an OpenCode model bare, as its roster lists it). A role on the default names no CLI: its seat starts empty.
  function planSeatOf(role) {
    const r = obj(role) || {}, cli = typeof r.agent === 'string' ? r.agent : '';
    const model = cli && typeof r.model === 'string' ? bareModel(cli, r.model) : '';
    return { cli, model, effort: model && typeof r.effort === 'string' ? r.effort : '', other: false };
  }
  // Why the seat on cli (of: what the host's CLI offers) cannot start, from its role r, else null.
  const seatCannot = (r, cli, of) => (!cli ? null : !of ? `${cli} is not installed here` : (cli === r.agent && typeof r.missing === 'string' && r.missing) || null);
  // Claude and Codex require a listed model. Other CLIs also take a name typed in.
  function planRoster(role, seat) {
    const r = obj(role) || {}, s = obj(seat) || {}, clis = obj(r.clis) || {};
    const cli = typeof s.cli === 'string' ? s.cli : '', of = cli ? obj(clis[cli]) : null, typed = cli !== 'claude' && cli !== 'codex';
    const models = roleModels(r, cli, of);
    const model = typeof s.model === 'string' ? s.model.trim() : '', own = ownEfforts(r, cli, model);
    const unlisted = !(s.other && typed) && model !== '' && !models.includes(model);
    let cannot = seatCannot(r, cli, of);
    if (!cannot && !typed) {
      if (!models.length) cannot = `the build machine names no ${cli} models a plan runs on`;
      else if (unlisted) cannot = `a plan runs ${cli} on ${models.join(', ')}, not ${model}`;
    }
    return { clis: Object.keys(clis).filter((c) => obj(clis[c])), models, efforts: own ? strs(own) : of ? strs(of.efforts) : [],
      typed, other: typed && Boolean(s.other), unlisted, cannot };
  }
  // The seat after change ({cli}, {model, other} or {effort}). A new CLI starts on its first model. The effort is kept
  // when the new seat takes it, else it is high, else the last one the seat takes ('' when it takes none).
  function planSeatMove(role, seat, change) {
    const s = Object.assign({ cli: '', model: '', effort: '', other: false }, obj(seat), obj(change));
    if (obj(change) && 'cli' in change) Object.assign(s, { model: planRoster(role, { cli: s.cli }).models[0] || '', other: false });
    const es = planRoster(role, s).efforts;
    s.effort = es.includes(s.effort) ? s.effort : es.includes('high') ? 'high' : es[es.length - 1] || '';
    return s;
  }
  function planStartText(d) {
    const src = PLAN_SOURCES.find(([k]) => k === d.source) || PLAN_SOURCES[0];
    const brief = typeof d.brief === 'string' ? d.brief.trim() : '', rec = typeof d.record === 'string' ? d.record.trim() : '';
    const message = src[2] && rec ? `From ${src[1]} ${rec}:\n\n${brief}` : brief;
    return { src, rec, brief, message, length: Array.from(message).length };
  }
  // The body of POST api/plans (with no repo) from draft ({source, record, brief, planner, cap}), the planner's role:
  // {body: {cli, model, effort, message, usd?}}, or {error} when the brief is blank, a source's record is not
  // named, the message with its source's prefix is over PLAN_MESSAGE_MAX, the cap typed is no cap (planCap), or the
  // planner seat is not whole or cannot start. An OpenCode model is sent as opencode:<provider>/<model>. With no cap
  // typed, the body has no usd: the host's default cap holds.
  function planStartBody(draft, role) {
    const d = obj(draft) || {}, { src, rec, brief, message, length } = planStartText(d);
    if (!brief) return { error: 'Write a brief before you start a plan.' };
    if (src[2] && !rec) return { error: `Name the ${src[1]} before you start a plan.` };
    const over = length - PLAN_MESSAGE_MAX;
    if (over > 0) return { error: `The brief with its source is over ${PLAN_MESSAGE_MAX} characters: cut ${over} before you start a plan.` };
    const cap = planCap(d.cap);
    if (cap.error) return cap;
    const got = planSeatSent(d.planner, role, 'Planner', 'start a plan');
    return got.error ? got : { body: Object.assign(got.seat, { message }, cap.usd === null ? {} : { usd: cap.usd }) };
  }
  // The brief and record of draft d once the server took the start that sent sent ({brief, record} as they were then):
  // both cleared for a fresh draft, or both kept when either was changed while the start was in flight (bug: text
  // added to the brief then was lost with no word).
  const planStartLeft = (d, sent) => (d.brief === sent.brief && d.record === sent.record ? { brief: '', record: '' } : { brief: d.brief, record: d.record });
  // The most characters of one message to the planner: PLAN_MESSAGE_MAX of dashboard_server_plans.py, which counts
  // them as Python's len does (code points, not UTF-16 units). Start plan's brief box takes no more.
  const PLAN_MESSAGE_MAX = 20000;
  // Seat (of the draft) as a request sends it, {seat: {cli, model, effort}}, or {error} naming the seat (name) and what
  // it is for (doing) when it is not whole or cannot start. An OpenCode model is sent as opencode:<provider>/<model>.
  function planSeatSent(seat0, role, name, doing) {
    const seat = obj(seat0) || {}, ro = planRoster(role, seat), model = typeof seat.model === 'string' ? seat.model.trim() : '';
    if (!seat.cli || !model) return { error: `Pick the ${name}'s CLI and model before you ${doing}.` };
    if (ro.cannot) return { error: `The ${name} cannot start: ${ro.cannot}.` };
    if (!ro.models.includes(model)) return { error: `Pick a listed model for the ${name} before you ${doing}.` };
    if (!PLAN_MODEL.test(model)) return { error: 'A model is one word of letters, digits and . _ : / @ [ ] -, starting with a letter or a digit.' };
    if (!ro.efforts.includes(seat.effort)) return { error: `Pick the ${name}'s effort before you ${doing}.` };
    return { seat: { cli: seat.cli, model: sentModel(seat.cli, model), effort: seat.effort } };
  }
  // Model m of a seat of CLI c as a plan request sends it (planseat(), lib/planrun.sh): an OpenCode model as
  // opencode:<provider>/<model>, the opposite of bareModel(); any other as it is. Start plan's and Review plan's
  // (parts/plan-review.js) seats. Bug: Review plan sent the bare OpenCode model, which `plan review` refused.
  const sentModel = (c, m) => (c === 'opencode' && typeof m === 'string' && !m.startsWith('opencode:') ? `opencode:${m}` : m);
  // The revision an action is armed on, from the plan list (GET api/plans, newest first): the plan id's (a resume), or
  // the newest plan's (a start, id null), as "<id>@<planRev>"; '' when there is no such plan.
  function planRevOf(list, id) {
    const p = (Array.isArray(list) ? list : []).find((x) => obj(x) && (id ? x.id === id : true));
    return p ? `${p.id}@${p.planRev}` : '';
  }
  // A changed revision, a trashed plan or a newer plan for a start cancels confirmation. Even at the same revision,
  // a stop needs the same live run or round and a retry needs an unanswered turn below the cap.
  function planArmedLive(armed, list) {
    if (!obj(armed) || armed.rev !== planRevOf(list, armed.id)) return null;
    if (!armed.id) return Array.isArray(list) && list.some((p) => p?.live) ? null : armed;
    const p = planInView(list, armed.id);
    if (!p || p.deletedAt || !Number.isInteger(p.planRev)) return null;
    if (armed.act === 'resume') {
      if (planAtCap(p) || armed.retryRun !== planDeadRun(p)) return null;
      if (!armed.retryRun && (p.live || !planResumable(p))) return null;
    } else if (p.live && armed.act !== 'stop') return null;
    if (armed.act === 'stop' && !planStops(p).some(({ body }) =>
      body.run === armed.body?.run && body.round === armed.body?.round)) return null;
    return armed;
  }
  const planAtCap = (p) => Number.isFinite(p?.planusd) && p.planusd > 0 && Number.isFinite(p.spent) && p.spent >= p.planusd;
  const planCheckReview = (p) => ['failed', 'stopped'].includes(p?.round?.state);
  // Whether a plan record (GET api/plans) may be resumed: its last turn has no answer (plango(), lib/planrun.sh). A
  // run that ended done saved its answer (planfinish()). A lost runner can also leave a turn unanswered.
  const PLAN_RESUMABLE = ['new', 'failed', 'refused', 'stopped', 'timed out'];
  const planResumable = (p) => Boolean(obj(p)) && PLAN_RESUMABLE.includes(p.state);
  // The run a stop of plan record p names: the run of p whose answer the chat follows (live, {id, run}), never one of
  // another plan; with none, the run the plan list says runs; else null (no run of p runs).
  const planStopRun = (live, p) => (obj(live) && obj(p) && live.id === p.id ? live.run : obj(p) && p.state === 'running' ? p.run : null);
  // The review round a stop of plan record p ends: its latest round, when that round runs, a planner turn of p live or
  // not (`plan stop <id> --round <n>` stops that round alone, planstop() in lib/planrun.sh); else null.
  const planStopRound = (p) => (obj(p) && obj(p.round) && p.round.state === 'running'
    && Number.isInteger(p.round.round) && p.round.round > 0 && p.round.round <= 999999 ? p.round.round : null);
  // Only offer a stop for a run number the host accepts.
  const planStopOf = (n) => (Number.isInteger(n) && n > 0 && n <= 999999999 ? { run: n } : {});
  // A review round can have the same number as the planner turn. Only the planner accepts resume.
  const planDeadRun = (p) => p?.state === 'running' && p.live?.alive === false && p.live.kind !== 'review'
    && p.live.run === p.run ? planStopOf(p.run).run : undefined;
  // A dead runner can leave its CLI running. A refused retry must let the user stop that run.
  const planRetryOnly = (p, run, refused) => !!run && planDeadRun(p) === run && !planAtCap(p)
    && !(refused?.id === p.id && refused.run === run);
  // The stops the Plan page's bar offers for plan record p, one for its turn that runs and one for its review round that
  // runs (a plan can have both): {what, word, id, body} each, where body names the run or the round, so the engine stops
  // that one alone and refuses the stop when a newer one runs. A run of no number of the shape names none.
  const planStops = (p) => {
    const k = planStopRound(p), out = [];
    if (obj(p) && p.state === 'running' && planStopOf(p.run).run) out.push({ what: `run ${p.run}`, word: 'Stop run', id: `plan-stop-${p.id}`, body: planStopOf(p.run) });
    if (k !== null) out.push({ what: `review round ${k}`, word: 'Stop review', id: `plan-stop-review-${p.id}`, body: { round: k } });
    return out;
  };
  // Whether something of the plan list (GET api/plans) runs now: a plan in the state running, a review round in the
  // state running (its round), or a filing whose command runs (its filing journal). The Plan page reads the list again
  // more often while one does. A list of another shape, or none, runs nothing.
  const planBusy = (list) => (Array.isArray(list) ? list : []).some((p) => obj(p) && (p.state === 'running'
    || (obj(p.round) && p.round.state === 'running') || (obj(p.filing) && p.filing.state === 'filing' && p.filing.running === true)));
  function planRunLabel({ kind, run }) {
    if (kind === 'start') return 'The planner is working';
    if (kind === 'chat') return 'The planner answers the chat';
    if (kind === 'mockup') return 'The mockup is being created';
    if (kind === 'review') return `Review round ${run} is running`;
    return 'The plan is running';
  }
  function planRunTime(now, at, output = false) {
    const sec = Math.max(0, Math.floor((now - at) / 1000));
    return output ? `${sec} s ago` : `${Math.floor(sec / 60)}m ${sec % 60}s`;
  }
  const planCopyReady = (p) => p?.state === 'done' && (p.filing == null || p.filing.state === 'done');
  const planCopyName = (title) => Array.from(title).slice(0, 73).join('') + ' (copy)';
  // The saved talk of plan id (GET api/plans/<id>/talk, its messages.jsonl, lib/planrun.sh: [{run, role: user or
  // assistant or note, text}]) as its chat lines, oldest first, each with its run: the owner's 'you', the planner's on
  // seat (in words), and the engine's note (a decision block not kept: plandecnote()) as an 'error' of conveyor plan.
  // A planner's answer keeps mockup (planline()): the version its mockup turn saved (planmocksave()), or null for
  // another turn; it has none when saved before the engine wrote it, or when it is of another shape. A line keeps its
  // time (a text), and a planner's answer its usd (a number: its run's spend, planfinish()); a line saved before usd
  // was written, or with one of another shape, has none. A message of a run in skip, and a message of another shape,
  // is left out. Bug: a note was left out, so after a reload the owner was not told a block was not kept.
  function planTalk(messages, id, seat, skip) {
    const runs = Array.isArray(skip) ? skip : [];
    const who = { user: ['you', 'you'], assistant: ['planner', seat || 'planner'], note: ['error', 'conveyor plan'] };
    return (Array.isArray(messages) ? messages : [])
      .filter((m) => obj(m) && Number.isInteger(m.run) && Object.hasOwn(who, m.role) && typeof m.text === 'string' && !runs.includes(m.run))
      .map((m) => ({ role: who[m.role][0], actor: who[m.role][1], text: m.text, live: false, plan: id, run: m.run, saved: true,
        ...(typeof m.time === 'string' && m.time ? { time: m.time } : {}),
        ...(m.role === 'assistant' && num(m.usd) && m.usd >= 0 ? { usd: m.usd } : {}),
        ...(m.mockup === null || (typeof m.mockup === 'string' && /^v[1-9]\d*$/.test(m.mockup)) ? { mockup: m.mockup } : {}) }));
  }
  // The chat of plan id, in run order: its saved talk (messages, as planTalk() reads them, on seat) and the lines the
  // page said for it (local: a run's prompt or answer, {role: 'you' or 'planner', run}, or a note with at, the plan's
  // last run when it was said). The saved talk is the one record of a run: a page line of run n shows only while the
  // saved talk has no line of its role for run n (a prompt not read yet, an answer still written or never saved).
  // At one run, the saved lines come first, then the page's in the order said.
  function planChat(messages, local, id, seat) {
    const saved = planTalk(messages, id, seat), has = new Set(saved.map((m) => `${m.run} ${m.role}`));
    const mine = (Array.isArray(local) ? local : []).filter((m) => obj(m) && !(Number.isInteger(m.run) && has.has(`${m.run} ${m.role}`)));
    const key = (m) => (Number.isInteger(m.run) ? m.run : Number.isInteger(m.at) ? m.at : 0);
    return saved.map((m, i) => ({ m, k: key(m), s: 0, i })).concat(mine.map((m, i) => ({ m, k: key(m), s: 1, i })))
      .sort((a, b) => a.k - b.k || a.s - b.s || a.i - b.i).map((x) => x.m);
  }
  // The strip's scroll (its scrollLeft now: left) that puts the active button in its middle, where there is room: nav
  // and btn are their boxes on the page ({left, width}). A box that is not read leaves the scroll as it is.
  function navLeft(nav, btn, left) {
    if (![nav && nav.left, nav && nav.width, btn && btn.left, btn && btn.width, left].every(num)) return left;
    return Math.max(0, Math.round(left + btn.left + btn.width / 2 - (nav.left + nav.width / 2)));
  }
  window.CT_SHELL = { DESTS, SUBS, subsOf, subOf, destOf, firstSub, route, addressOf, destAddress, shownPanels, healthTab, testsParts, landing, tileHref, badges, subFigures, weekly, projectAct, steered,
    needsCount, navLeft, PALETTE, paletteHits, paletteEntries, toggled, DOCKED, DOCK_FILTERS, dockCounts, dockFilter, dockShows, dockSections,
    destByKey, dockMove, PLAN_STAGES, planStages, planStepLine, planSaved, PLAN_SOURCES, planSourceBadge, planFamily, planCap, planCapText, PLAN_GROUND_STEPS, planGround, planSeatOf, planRoster, planSeatMove, planSeatSent, planStartText, planStartBody, planStartLeft, PLAN_MESSAGE_MAX, planRevOf, planArmedLive, planAtCap, planCheckReview, planResumable, planStopRun, planStopRound, planStopOf, planStops, planBusy, planCopyReady, planCopyName, planTalk, planChat,
    planDeadRun, planRetryOnly, planRunLabel, planRunTime, planRecords, planProject, planInView, planList, PLAN_QUERY_MAX, bareModel, sentModel, roleModels, ownEfforts };
})();

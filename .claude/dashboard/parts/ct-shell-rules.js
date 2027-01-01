// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's rules (index.html): the destination an address opens, a
// destination's address, the panels each view shows, the parts of the Tests panel each Tests view draws, the
// destinations' badges, the views' figures, the weekly meter, the project the scope chip selects, the KPI tiles'
// links, the Needs you count in Scope, the command palette's entries and matches, the Action Dock's filters and
// sections and its fold on Plan, the destination each key opens, the plan list, Start plan's sources, seats, body and armed confirmation, a role's model roster (the Rules picker's too), and the strip's scroll to its active destination. Each takes data and gives data, with no page: window.CT_SHELL holds them. parts/ct-shell.js draws from them; dashboard-logic.ct2-shell.test.mjs tests them.
(() => {
  'use strict';
  const num = (v) => typeof v === 'number' && Number.isFinite(v);
  const obj = (v) => (v && typeof v === 'object' ? v : null);
  // Each destination: its key, its name and the app.js tab it shows (the server's PART_TABS name that tab's parts).
  // The strip draws them in this order. Keys 1 to 9 map to the 9 panel destinations (Live Floor through Benchmarks).
  const DESTS = [['terminal', 'Terminal', 'terminal'], ['live', 'Live Floor', 'overview'], ['queue', 'Queue', 'overview'], ['belt3d', '3D View', 'belt3d'], ['plan', 'Plan', 'plan'],
    ['rules', 'Rules', 'rules'], ['tests', 'Tests', 'tests'], ['selfheals', 'Self-heals', 'selfheals'], ['telemetry', 'System', 'overview'],
    ['benchmarks', 'Benchmarks', 'bench']];
  const KEY_DESTS = DESTS.filter((d) => d[0] !== 'terminal');
  // The destination one key opens ('1' to '9', in Live Floor..Benchmarks order), or null.
  const destByKey = (key) => (typeof key === 'string' && /^[1-9]$/.test(key) ? KEY_DESTS[Number(key) - 1] || null : null);
  // Each destination's views, its ?view=: [key, label, the panels it shows (null: each panel of its tab), what its tab
  // and its palette entry say after the label, and the page title does not]. Projects &
  // Foremen shows the machine's projects panel, which index.html puts on the Overview tab (parts/ct-shell.js). Rules'
  // views are parts/rules-studio.js's own: it shows their panels, and picks the view when the address names none.
  // Needs you is in the Action Dock on every view (DOCKED, below), in no view.
  const SUBS = {
    plan: [['brief', '1. Brief & Plans', ['plan']], ['decisions', '2. Decisions', ['plan']],
      ['draft', '3. Draft & Review', ['plan']], ['file', '4. Preflight & File', ['plan']]],
    live: [['active', 'On the Belt', ['board-loop', 'belt']], ['push', 'Push & Checks', ['board-push']], ['release', 'Release', ['release']],
      ['landed', 'Landed Today', ['landed']], ['declined', 'Declined Findings', ['declined']], ['lanes', 'Lanes', ['lanes']]],
    queue: [['board', 'Held & Queued', ['board']], ['issues', 'All Open Issues', ['rules-issues']], ['umbrellas', 'Umbrellas', ['board']],
      ['forecast', 'Queue Forecast', ['rules-produce']]],
    tests: [['explorer', 'File Explorer', ['tests']], ['diffscan', 'Diff Scan', ['release-diffscan']],
      ['map', 'Test Map & Suite Speed', ['tests']], ['history', 'Edits, Removed & Actions', ['tests']], ['reset', 'Suite Reset', ['tests']],
      ['trim', 'Trim Tests', ['tests']],
      ['settings', 'Test Settings & Auto-file', ['tests-settings']]],
    selfheals: [['areas', 'Overview & Areas', ['selfheals']], ['entries', 'Entries', ['selfheals']], ['docs', 'Docs', ['selfheals']],
      ['audits', 'Code Audits', ['selfheals']],
      ['tools', 'Checks & Auto-Fix', ['selfheals']], ['dropped', 'Dropped & Harm', ['selfheals']]],
    benchmarks: window.DASH_BENCH_PAGES.map(([k, label]) => [k, label, null]),  // panels/index.js: the panel's own pages
    telemetry: [['health', 'Health Status', ['health']], ['clis', 'AI CLIs', ['health']], ['perf', 'Performance', ['health']], ['tuning', 'Machine Tuning', ['health']],
      ['metrics', 'Metrics & Projections', ['metrics']], ['cost', 'Cost & Judge Replay', ['cost']], ['projects', 'Projects & Foremen', ['machine']]],
    rules: [['projects', 'All projects', ['machine-all']], ['rules', 'Rules', ['rules'], '(7 groups)'], ['lanes', 'Lanes', ['rules']],
      ['presets', 'Presets', ['rules-presets']], ['setup', 'Setup Wizard', []], ['prices', 'Model Prices', ['rules-prices']],
      ['automations', 'Schedules', []], ['add-project', 'Add project', []]],
  };
  // The destinations whose page part picks the view when the address names none (Rules: Setup or Rules; Benchmarks:
  // the Live Run while a run goes, else the Scoreboard).
  const OWN = new Set(['rules', 'benchmarks']);
  const subsOf = (dest) => SUBS[dest] || [];
  const subOf = (dest, key) => subsOf(dest).find((s) => s[0] === key) || null;
  const destOf = (key) => DESTS.find((d) => d[0] === key) || null;
  function singlePanels(ids) {
    const shared = new Set(Object.values(SUBS).flat().flatMap(([, , group]) => group?.length > 1 ? group : []));
    return Array.from(ids).filter((id) => !shared.has(id));
  }
  function pageTitle(dest, sub) {
    if (dest === 'belt3d') return 'Interactive 3D Factory Floor';
    return subOf(dest, sub)?.[1] || destOf(dest)[1];
  }
  const firstSub = (dest) => (OWN.has(dest) || !subsOf(dest).length ? null : subsOf(dest)[0][0]);

  // The destination and view an address opens: tab, the app.js tab in view; view, the address's ?view=; hash, its
  // hash with no #; has, which of its other parameters it has ({notesOf, notes, declined, list}), and ids, the tab's panels. A
  // view no destination of the tab has opens the tab's first destination, but Release's notes and a card's declined
  // findings, on Live Floor, a legacy ?list=docs on Self-heals, and a #panel-<id> of one of ids (an old Board's KPI tile link) the view that shows it.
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
    if (tab === 'selfheals' && has.list === 'docs') return { dest: 'selfheals', sub: 'docs' };
    if ((tab === 'selfheals' || (tab === 'tests' && view === 'patterns')) && auditKeys().includes(view)) return { dest: 'selfheals', sub: 'audits', audit: view };
    return { dest: dests[0][0], sub: firstSub(dests[0][0]) };
  }
  // The address of destination dest at view sub, made from address href: the tab and the view (?view=; Rules and
  // Benchmarks keep their own while they stay on it: OWN). Every other parameter stays, but Rules' ?rule= and ?group= on
  // another tab, ?plan= outside Plan, ?job= outside Rules' add-project view, Self-heals' legacy ?list=docs once mapped to ?view=, and
  // ?audit= outside Self-heals' audits view (legacy ?view=<scannerKey> maps to ?view=audits&audit=<scannerKey>). The hash
  // goes, but #release-notes on Release. A destination that is not one gives href as it was.
  function addressOf(href, dest, sub) {
    const u = new URL(href), d = destOf(dest), prevView = u.searchParams.get('view');
    if (!d) return u.toString();
    const stays = u.searchParams.get('tab') === d[2];
    u.searchParams.set('tab', d[2]);
    if (subOf(dest, sub)) u.searchParams.set('view', sub);
    else if (!(stays && OWN.has(dest))) u.searchParams.delete('view');
    // ?rule= and ?group= are Rules' one-time asks (rules-rows.js reads them once a project shows): no other tab keeps them.
    if (d[2] !== 'rules') ['rule', 'group'].forEach((k) => u.searchParams.delete(k));
    if (!(d[2] === 'rules' && u.searchParams.get('view') === 'add-project')) u.searchParams.delete('job');
    if (d[2] === 'selfheals' || u.searchParams.get('list') === 'docs') u.searchParams.delete('list');
    if (dest === 'selfheals' && sub === 'audits') {
      if (auditKeys().includes(prevView) && !u.searchParams.get('audit')) u.searchParams.set('audit', prevView);
    } else u.searchParams.delete('audit');
    if (d[2] !== 'terminal') ['session', 'open'].forEach((k) => u.searchParams.delete(k));
    if (d[2] !== 'plan') u.searchParams.delete('plan');  // a plan link (parts/plan-page.js followLink())
    u.searchParams.delete('dockFilter');
    if (!(dest === 'live' && sub === 'release' && u.hash === '#release-notes')) u.hash = '';
    return u.toString();
  }
  // An address that names a destination by its key in ?tab= where its app.js tab has another name (a link at
  // ?tab=benchmarks&view=compare): the destination's own address (addressOf), at the address's view when the
  // destination has that view, else at its first. Queue and Plan also accept #destination/view.
  function destAddress(href) {
    const u = new URL(href), d = destOf(u.searchParams.get('tab'));
    const [, dest, sub] = /^#(queue|plan)\/([^/]+)$/.exec(u.hash) || [];
    if (dest && subOf(dest, sub)) return addressOf(href, dest, sub);
    if (u.searchParams.get('tab') === 'tests' && u.searchParams.get('view') === 'patterns') return addressOf(href, 'selfheals', 'audits');
    if (!d || d[0] === d[2]) return null;
    const view = u.searchParams.get('view');
    return addressOf(href, d[0], subOf(d[0], view) ? view : firstSub(d[0]));
  }
  const AUTO_TERM_EXCLUDE = ['tab', 'view', 'notesOf', 'notes', 'declined', 'rule', 'group', 'list', 'dock', 'dockFilter'];
  const TERM_REFRESH_MS = 30000;
  const TERM_QUERY_KEYS = ['open', 'repo', 'session', 'card'];
  // Extract only allowlisted, trimmed non-empty string Terminal params (TERM_QUERY_KEYS) from a URL, query string, or object.
  function termOpenParams(input) {
    const out = {};
    let has = false;
    if (typeof input === 'string') {
      const raw = input.trim();
      if (!raw) return null;
      let sp;
      try {
        sp = new URL(raw.startsWith('?') ? `/${raw}` : raw, 'http://localhost').searchParams;
      } catch {
        return null;
      }
      for (const k of TERM_QUERY_KEYS) {
        const v = sp.get(k);
        if (typeof v === 'string' && v.trim()) { out[k] = v.trim(); has = true; }
      }
      return has ? out : null;
    }
    if (!obj(input) || Array.isArray(input)) return null;
    for (const k of TERM_QUERY_KEYS) {
      if (!Object.prototype.hasOwnProperty.call(input, k)) continue;
      const v = input[k];
      if (typeof v === 'string' && v.trim()) { out[k] = v.trim(); has = true; }
    }
    return has ? out : null;
  }
  function termFrameSrc(input) {
    const clean = termOpenParams(input);
    if (!clean) return '/terminal';
    const u = new URL('/terminal', 'http://localhost');
    for (const k of TERM_QUERY_KEYS) {
      if (Object.prototype.hasOwnProperty.call(clean, k)) u.searchParams.set(k, clean[k]);
    }
    return `${u.pathname}${u.search}`;
  }
  function termOpenMessage(input) {
    const clean = termOpenParams(input);
    return clean ? { type: 'conveyor-term-open', ...clean } : null;
  }
  // Whether href is a bare Board address that should auto-open Terminal when terminals are enabled.
  function shouldAutoOpenTerm(href) {
    const u = new URL(href), q = u.searchParams;
    return !(AUTO_TERM_EXCLUDE.some((k) => q.has(k)) || (u.hash && u.hash !== '#'));
  }
  // Parse an /api/terms response; missing or invalid data clears on and count instead of leaving stale state.
  function termCapability(data, attached = new Map()) {
    const valid = Boolean(obj(data) && typeof data.mode === 'string' && data.mode);
    const explicitOff = valid && data.mode === 'off';
    const on = valid && !explicitOff;
    if (!on || data.unlocked !== true || !Array.isArray(data.sessions)) return { valid, explicitOff, on, count: 0 };
    const sessions = new Map(data.sessions.filter(s => obj(s) && typeof s.id === 'string' && s.id).map(s => [s.id, s]));
    for (const [id, row] of attached) {
      if (!sessions.get(id)?.dead) sessions.set(id, row);
    }
    const live = [...sessions.values()].filter(s => !s.dead);
    const waitingSessions = live.filter(s => s.agentState === 'waiting');
    return { valid, explicitOff, on, count: sessions.size, live: live.length, liveSessions: live, waitingSessions, waitingCount: waitingSessions.length };
  }
  const termRefreshDue = (now, lastAt, interval = TERM_REFRESH_MS) => num(now) && (!num(lastAt) || now - lastAt >= interval);
  // Whether the shell is still waiting on the first /api/terms response before showing Live Floor.
  const termWaiting = (known, moved, dest, autoOpen) => !known && !moved && (dest === 'terminal' || Boolean(autoOpen));
  // Whether a transient /api/terms failure keeps Terminal accessible because its frame is already mounted.
  const termKeepOpen = (cap, wasOn, hasFrame) => Boolean(obj(cap) && !cap.on && !cap.explicitOff && wasOn === true && hasFrame === true);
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
  // Return to Status when Health is hidden so the other tabs stop their live reads.
  const healthTab = (dest, sub) => (dest === 'telemetry' && ['clis', 'perf', 'tuning'].includes(sub) ? sub : 'status');
  // The parts of the Tests panel that each of the Tests views showing it draws (parts/tests-rows.js reads the view
  // from the page's root): table (the figures, the table and the bar of the files selected), patterns (Commit
  // patterns), map (the Test map and Suite speed), history (Test edits by cards, Removed by Optimize, Deleted from main
  // and Recent actions), reset (Suite reset, parts/tests-reset.js) and trim (Trim Tests, parts/tests-trim.js): these two are drawn
  // on their own view alone, never where each part shows.
  // null: each part (index.html, or a view that does not show the panel).
  const TESTS_PARTS = { explorer: ['table'], map: ['map'], history: ['history'], reset: ['reset'], trim: ['trim'] };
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
  // the active tracked test files flaky or slower than usual; Self-heals, the entries on its list; System, Health's
  // faults and warnings (bad when there is a fault, warn when only warnings); Rules, what its panels say needs you.
  // f: {projects (the machine part's), paused, files (the Tests part's), heals, faults, healthWarnings, rules}.
  const healthCounts = (ds) => {
    const t = Number(ds?.faults), total = Number.isInteger(t) && t > 0 ? t : 0;
    const f = ds?.faultCount == null || ds.faultCount === '' ? total : Number(ds.faultCount);
    const faults = Number.isInteger(f) && f >= 0 ? Math.min(f, total) : total;
    return { faults, warnings: total - faults, total };
  };
  const healthSaid = (f, w) => (f > 0 && w > 0 ? `${f} Health ${f === 1 ? 'fault' : 'faults'}, ${w} ${w === 1 ? 'warning' : 'warnings'}` : f > 0 ? `${f} Health ${f === 1 ? 'fault' : 'faults'}` : w > 0 ? `${w} Health ${w === 1 ? 'warning' : 'warnings'}` : '');
  // Active tracked test file on main (not removed by Optimize and not deleted outside Optimize; an older snapshot row
  // with no tracked field stays active) vs a deleted historical file (not removed by Optimize, tracked false).
  const activeTestFile = (x) => Boolean(obj(x) && x.removed !== true && x.tracked !== false);
  const historicalTestFile = (x) => Boolean(obj(x) && x.removed !== true && x.tracked === false);
  function badges(f) {
    const out = {}, put = (k, n, tone) => { if (num(n) && n > 0) out[k] = [n, tone]; };
    const projects = Array.isArray(f.projects) ? f.projects.filter((p) => obj(p)) : [];
    const files = Array.isArray(f.files) ? f.files.filter((x) => activeTestFile(x) && ((num(x.flaky) && x.flaky > 0) || x.slower === true)) : [];
    if (f.waitingCount > 0) put('terminal', f.waitingCount, 'warn');
    else put('terminal', f.terms, 'info');
    put('live', projects.filter((p) => p.state !== 'running').length + (f.paused ? 1 : 0), 'warn');
    put('tests', Array.isArray(f.files) ? files.length : f.warnings, 'warn');
    put('selfheals', f.heals, 'info');
    const hf = num(f.faults) && f.faults > 0 ? f.faults : 0, hw = num(f.healthWarnings) && f.healthWarnings > 0 ? f.healthWarnings : 0;
    put('telemetry', hf + hw, hf > 0 ? 'bad' : 'warn');
    put('rules', f.rules, 'warn');
    return out;
  }
  // The demo's address rules and tests for Plan, Rules presets, the project wizard and safeControls omit ct-shell-heals.js and ct-shell-figures.js.
  const heals = window.CT_SHELL_HEALS?.(obj);
  const auditKeys = () => heals?.auditKeys?.() || [];
  const subFigures = window.CT_SHELL_FIGURES?.({ obj, num, activeTestFile, heals });
  // Health and Machine Pulse show the configured weekly guard even during a five-hour hold.
  function weeklyGuard(repo, projects) {
    const p = Array.isArray(projects) ? projects.find((x) => obj(x) && typeof x.repo === 'string' && x.repo === repo) : null;
    return p && num(p.guard) ? p.guard : null;
  }
  // The weekly meter of Machine Pulse: the first weekly-limit reading of the Health part (limits) and the weekly-limit
  // guard of that reading's own project (the machine part's projects), never another project's. null: none read.
  function weekly(limits, projects) {
    const lim = Array.isArray(limits) ? limits.find((l) => obj(l) && num(l.pct)) : null;
    if (!lim) return null;
    return { pct: Math.round(lim.pct), guard: weeklyGuard(lim.repo, projects),
      repo: typeof lim.repo === 'string' ? lim.repo : null, readAt: lim.readAt };
  }
  // Machine Pulse's quick action of one project (the machine part's project): 'pause' or 'resume', as its own record
  // says (mode: run is Pause), else as its state says (running is Pause).
  const projectAct = (p) => (obj(p) && p.mode ? (p.mode === 'run' ? 'pause' : 'resume') : (obj(p) && p.state === 'running' ? 'pause' : 'resume'));
  // The project the scope chip selects, of repos (the host's projects): the address's ?repo= (want) when it is one,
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
  const GROUPS = { terminal: 'Operate', live: 'Operate', queue: 'Operate', belt3d: 'Operate', tests: 'Verify', selfheals: 'Verify', benchmarks: 'Verify', telemetry: 'Observe', rules: 'Configure', plan: 'Plan' };
  const PALETTE = Object.freeze([
    ...DESTS.flatMap(([k, name]) => (subsOf(k).length ? subsOf(k).filter(([s]) => !(k === 'rules' && s === 'add-project')).map(([s, label, , more]) => ({ label: `${name} › ${label}${more ? ` ${more}` : ''}`, group: GROUPS[k], dest: k, sub: s })) : [{ label: name, group: GROUPS[k], dest: k, sub: null }])),
    ...(heals?.auditRegistry() || []).map(({ key, label }) => ({
      label: `Self-heals › Code Audits › ${label}`, group: GROUPS.selfheals, dest: 'selfheals', sub: 'audits', audit: key,
    })),
    { label: 'Open Pulse', group: 'Observe', act: 'pulse' },
    { label: 'Toggle Dark / Light Theme', group: 'Prefs', act: 'theme' },
    { label: 'Toggle Comfortable / Compact Density', group: 'Prefs', act: 'density' },
    { label: 'Account & Security (Users / MFA)', group: 'Admin', act: 'account' },
  ].map((e) => Object.freeze(e)));
  // The entries whose label or group holds the words typed (q; any case), the first max of them in the list's order.
  // A label's `code` span backticks are stripped during matching; issue-number queries rank matching cards first.
  function paletteHits(entries, q, max = 16) {
    const want = String(q || '').trim().toLowerCase();
    const list = (Array.isArray(entries) ? entries : []).filter((e) => obj(e) && typeof e.label === 'string' && (!want || e.label.replace(/`/g, '').toLowerCase().includes(want) || String(e.group || '').toLowerCase().includes(want) || String(e.hint || '').replace(/`/g, '').toLowerCase().includes(want)));
    const numQ = /^#?(\d+)$/.exec(want);
    if (!numQ) return list.slice(0, max);
    const digits = numQ[1];
    const rank = (e) => {
      if (typeof e.ref !== 'string') return 3;
      const r = e.ref.replace(/^#/, '').toLowerCase();
      return r === digits ? 0 : r.startsWith(digits) ? 1 : 2;
    };
    return list.sort((a, b) => rank(a) - rank(b)).slice(0, max);
  }
  function paletteActions(d) {
    const str = (v) => typeof v === 'string' && v !== '', out = [];
    const repos = [...new Set((Array.isArray(d.repos) ? d.repos : []).filter(str))];
    const st = obj(d.steered) && str(d.steered.repo) ? d.steered : null;
    if (st) {
      const pa = projectAct(st);
      out.push({ label: `${pa === 'pause' ? 'Pause' : 'Resume'} ${st.repo}`, group: 'Control', act: 'project-toggle', repo: st.repo, doAct: pa });
    }
    if (repos.length || str(d.machineState)) {
      const ma = d.machineState === 'paused' ? 'resume' : 'pause';
      out.push({ label: `${ma === 'pause' ? 'Pause' : 'Resume'} all projects`, group: 'Control', act: 'machine-toggle', doAct: ma });
    }
    const un = st && st.unpushed;
    if (Array.isArray(un) ? un.length > 0 : num(un) && un > 0) out.push({ label: `Push landed (${st.repo})`, group: 'Control', act: 'push-landed', repo: st.repo });
    if (repos.length) out.push({ label: 'Switch scope: All projects', group: 'Scope', act: 'scope', repo: null }, ...repos.map((r) => ({ label: `Switch scope: ${r}`, group: 'Scope', act: 'scope', repo: r })));
    if (d.terminalsOn === true) {
      const tRepos = repos.length ? repos : (st ? [st.repo] : []);
      const termKinds = [['foreman', 'Foreman'], ['lane-fast', 'Fast lane'], ['lane-research', 'Research lane']];
      tRepos.forEach((r) => termKinds.forEach(([open, name]) => out.push({ label: `Open ${name} terminal (${r})`, group: 'Terminal', act: 'terminal-open', open, repo: r })));
    }
    return out;
  }
  // Palette entries: base (PALETTE), cards across belt/needs/queue/held/landed (or legacy belt array), Rules groups,
  // and quick actions when data is an object ({belt, queue, held, blocked, landed, repos, steered, terminalsOn, machineState}).
  // Cards/issues are deduplicated by repo:card and repo:#issue (issue > 0) in state priority order.
  // Held gets its own copy of the earlier keys so an open issue cannot hide its landed card.
  function paletteEntries(base, data, groups, ref) {
    const str = (v) => typeof v === 'string' && v !== '', seen = new Set();
    const d = Array.isArray(data) ? { belt: data } : (obj(data) ? data : {});
    const isCard = (c) => obj(c) && Number.isInteger(c.issue) && c.issue >= 0 && str(c.title) && str(c.repo) && str(c.card);
    const isIssue = (c) => obj(c) && Number.isInteger(c.issue) && c.issue > 0 && str(c.title) && str(c.repo);
    const fresh = (c, keys) => {
      const ck = str(c.card) ? `${c.repo}:${c.card}` : null, ik = c.issue > 0 ? `${c.repo}:#${c.issue}` : null;
      if ((ck && keys.has(ck)) || (ik && keys.has(ik))) return false;
      if (ck) keys.add(ck); if (ik) keys.add(ik);
      return true;
    };
    const pick = (list, ok, extra, keys = seen) => (Array.isArray(list) ? list : []).filter((c) => ok(c) && fresh(c, keys))
      .map((c) => { const r = ref(c); return { label: `${r} ${c.title}`, ref: r, title: c.title, ...extra(c) }; });
    const items = [
      ...pick(d.belt, isCard, (c) => ({ group: `On the belt · ${c.repo}`, dest: 'live', sub: 'active', card: `${c.repo}:${c.card}` })),
      ...pick(d.blocked, isCard, (c) => ({ group: `Needs you · ${c.repo}`, section: 'needs', repo: c.repo, card: c.card, issue: c.issue })),
      ...pick(d.queue, isIssue, (c) => ({ group: `Queue · ${c.repo}`, dest: 'queue', sub: 'board', col: 'queue', repo: c.repo, issue: c.issue })),
      ...pick(d.held, isIssue, (c) => ({ group: `Held · ${c.repo}`, dest: 'queue', sub: 'board', col: 'held', repo: c.repo, issue: c.issue }), new Set(seen)),
      ...pick(d.landed, isCard, (c) => ({ group: `Landed today · ${c.repo}`, dest: 'live', sub: 'landed', landed: `${c.repo}/${c.card}`, repo: c.repo, card: c.card })),
    ];
    const sets = (Array.isArray(groups) ? groups : []).filter((g) => obj(g) && str(g.key) && str(g.name))
      .map((g) => ({ label: `Rule Group: ${g.name}`, group: 'Rules', dest: 'rules', sub: 'rules', set: g.key }));
    return (Array.isArray(base) ? base : []).concat(items, sets, !Array.isArray(data) && obj(data) ? paletteActions(d) : []);
  }
  // The t and d keys: the Theme and the Density they change to from now (Theme: dark and light in turn, System to dark).
  const TOGGLES = { theme: ['dark', 'light'], density: ['comfortable', 'compact'] };
  const toggled = (name, now) => { const [a, b] = TOGGLES[name]; return now === a ? b : a; };
  // The Needs you Action Dock (the mockup's: M7350-7367): the panel it holds on every view (DOCKED: in no view's list)
  // and its filters, each [key, label]. Operations include push failures split from blocked cards by the panel.
  const DOCKED = 'needs';
  const DOCK_FILTERS = Object.freeze([['all', 'All'], ['asks', 'Questions'], ['blocked', 'Blocked'], ['alerts', 'Ops & Deps'], ['held', 'Held Intake']]);
  const DOCK_OF = Object.freeze({ asks: 'asks', foremanAsks: 'asks', foremanDone: 'asks', decisions: 'asks', waiting: 'held', before: 'held', pipeline: 'held', heldCards: 'held', covered: 'held', blocked: 'blocked', opened: 'held', foremanHas: 'blocked' });
  const dockFilterOf = (group) => (Object.prototype.hasOwnProperty.call(DOCK_OF, group) ? DOCK_OF[group] : 'alerts');
  function safeControls(items, isGiven) {
    const controls = new Map();
    for (const row of Object.values(items).flat()) {
      const { repo, card, triage } = row;
      if (triage?.safe !== true || triage.guardrail != null || isGiven(row)) continue;
      const { action, args } = triage.recommended || {};
      if (!repo || typeof action !== 'string' || !action || !Array.isArray(args)
          || !args.every((a) => typeof a === 'string' || Number.isSafeInteger(a))) continue;
      const body = { repo, action, args: args.map(String) };
      controls.set(JSON.stringify([card, body]), body);
    }
    return controls;
  }
  function autopilotOf(needs, repo) {
    if (!obj(needs)) return null;
    if (obj(needs.byRepo)) {
      const entry = repo && Object.prototype.hasOwnProperty.call(needs.byRepo, repo) ? needs.byRepo[repo] : null;
      return obj(entry) ? entry.autopilot ?? null : null;
    }
    return needs.autopilot ?? null;
  }
  const handledCount = (a) => Number.isSafeInteger(a?.handledToday) && a.handledToday >= 0 ? a.handledToday : '—';
  function autopilotLabel(a) {
    if (typeof a?.on !== 'boolean') return 'Autopilot unavailable';
    const n = handledCount(a);
    return `Autopilot ${a.on ? 'ON' : 'OFF'}${!a.on && n === 0 ? '' : ` · ${n}`} · Rules`; // OFF with none: the mockup's text
  }
  function canUndoAuto(r) {
    return !r.void && typeof r.id === 'string' && /^[A-Za-z0-9]+-\d{8}-\d{6}-[0-9a-z]+-[0-9a-z]+$/.test(r.id)
      && typeof r.answer === 'string' && /^(hold|release) #?[1-9]\d{0,8}$/.test(r.answer);
  }
  function keywordsAfter(terms, op, term) {
    const word = term.trim();
    if (op === 'remove') return terms.filter(t => t !== term);
    return terms.some(t => t.trim().toLowerCase() === word.toLowerCase()) ? terms : [...terms, word];
  }
  function autopilotLog(a, day, kinds) {
    const standing = [];
    if (Array.isArray(a?.standing)) {
      const enabled = new Set(a.standing);
      for (const [kind, label, description] of kinds) standing.push({ kind, label, description, on: enabled.has(kind) });
    }
    const recent = Array.isArray(a?.recentRulings) ? a.recentRulings : [];
    const today = recent.filter((r) => day && r.source === 'standing' && r.kind !== 'asked-fix'
      && (r.time ?? r.utc)?.startsWith(day));
    return { count: handledCount(a), today, standing, reserved: Array.isArray(a?.reserved) ? a.reserved : [], recent };
  }
  function rulingProvenance(r) {
    const via = typeof r?.via === 'string' ? r.via.trim() : '';
    if (!via) return null;
    const user = typeof r?.user === 'string' ? r.user.trim() : '';
    return { user, via, label: user ? `Answered by ${user}` : '', badge: `via ${via}` };
  }
  // Each filter's count of counts ({group: n}, panels/needs.js
  // counts()). A count that is not a whole number above 0 counts nothing; counts not read (null) give null.
  function dockCounts(counts) {
    if (!obj(counts)) return null;
    const c = Object.fromEntries(DOCK_FILTERS.map(([k]) => [k, 0]));
    Object.entries(counts).forEach(([g, n]) => { if (Number.isInteger(n) && n > 0) { c[dockFilterOf(g)] += n; c.all += n; } });
    return c;
  }
  // The filter the dock shows: want while it is a filter that counts something (c: dockCounts()), else All, so a
  // filter whose last item was answered goes back to All.
  const dockFilter = (want, c, foreman = 0) => (want !== 'all' && DOCK_FILTERS.some(([k]) => k === want) && obj(c)
    && (c[want] > 0 || (want === 'blocked' && Number.isInteger(foreman) && foreman > 0)) ? want : 'all');
  // Whether filter f shows the panel's group, or the dock's section of that key (DOCK_SECTIONS).
  const dockShows = (f, group) => f === 'all' || dockFilterOf(group) === f;
  // The dock's sections, in the mockup's order (M7401-7408), each [key, title, the tone of its count]: each section
  // holds the panel's group of its key, and Pipeline & System Alerts holds each other group (each kind with no section
  // here, one added to the list later too). The mockup's indigo and violet counts are info here: app.chip() has no such tone.
  const DOCK_SECTIONS = Object.freeze([['opened', 'Issues from others', 'info'], ['foremanAsks', 'Questions from the Foreman', 'warn'], ['asks', 'Active Asks', 'warn'], ['decisions', 'Open Decisions', 'info'],
    ['waiting', 'Approve visible change', 'info'], ['before', 'Approve before build', 'info'], ['blocked', 'Blocked, no answer from the Foreman', 'bad'],
    ['pipeline', 'Pipeline changes held for you', 'warn'], ['heldCards', 'Held cards', 'warn'],
    ['covered', 'Covered findings', 'info'], ['alerts', 'Pipeline & System Alerts', 'bad'], ['foremanDone', 'Answered', 'ok'], ['foremanHas', 'Foreman has it', 'info']]);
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
  // The destinations that fold the Action Dock away on entry (Plan: its workspace takes the page's width;
  // Terminal: the dock opens there only when asked).
  const DOCK_FOLDS = new Set(['plan', 'terminal']);
  // The dock after a move to destination to: dock is {open, kept, at} (at: the destination it was last set for; kept:
  // whether it was open on the entry to a folding destination, else null). The entry closes it and keeps its state, a
  // move out puts that state back, moving between two folding destinations closes it while keeping the saved state,
  // and every other move leaves it as it is, so n still shows or hides it there.
  function dockMove(dock, to) {
    const from = DOCK_FOLDS.has(dock.at), into = DOCK_FOLDS.has(to);
    if (!from && into) return { open: false, kept: dock.open, at: to };
    if (from && !into) return { open: typeof dock.kept === 'boolean' ? dock.kept : dock.open, kept: null, at: to };
    if (from && into && dock.at !== to) return { open: false, kept: dock.kept, at: to };
    return { open: dock.open, kept: dock.kept, at: to };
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
  function planDecisionBadge(rec) {
    const D = window.PLAN_DEC, { list, bad } = D.decisionsOf(rec);
    if (bad) return { text: 'Unreadable', tone: 'bad' };
    const done = D.decidedOf(list, D.revisitOf(rec));
    if (done === list.length && planSaved(rec).review && !planReviewNeedsWork(rec)) return { text: 'Reviewed', tone: 'ok' };
    return { text: `Decisions ${done}/${list.length}`, tone: list.length > 0 && done === list.length ? 'ok' : 'info' };
  }
  function planStageBadge(p, opts) {
    const rec = obj(p) || {}, o = obj(opts) || {};
    if (rec.deletedAt) return { text: 'Trash', tone: 'bad' };
    if (rec.archivedAt) return { text: 'Archived', tone: 'quiet' };
    if (rec.live || planBusy([rec])) return { text: 'Running', tone: 'info' };
    if (rec.filing?.state === 'done' || planSaved(rec).filed) return { text: 'Filed', tone: 'ok' };
    if (window.PLAN_FILE?.currentPreflight?.(rec, o.pre)?.ok === true) return { text: 'Preflight passed', tone: 'ok' };
    if (Array.isArray(rec.batch) && rec.batch.length > 0 && rec.batchFresh !== false) return { text: 'Draft ready', tone: 'ok' };
    const { list, bad } = window.PLAN_DEC.decisionsOf(rec);
    if (rec.spec && !list.length && !bad && !rec.batch && !rec.filing) return { text: 'Spec imported', tone: 'info' };
    return planDecisionBadge(rec);
  }
  // The settled spend of plan plus live in-flight planner spend, or null when settled spend is not priced.
  // Review live.usd already includes blind-reviewer spend from spend.jsonl, so only an in-flight planner turn adds live.usd.
  function planSpendAmount(p) {
    const rec = obj(p);
    if (!rec || !num(rec.spent)) return null;
    const live = obj(rec.live);
    if (rec.state === 'running' && live && live.kind !== 'review'
      && Number.isInteger(rec.run) && live.run === rec.run
      && num(live.usd) && live.usd > 0) return rec.spent + live.usd;
    return rec.spent;
  }
  function planCardMeta(p, opts) {
    const rec = obj(p) || {}, o = obj(opts) || {};
    const modelName = typeof o.modelName === 'function' ? o.modelName : (m) => m;
    const amount = planSpendAmount(rec);
    const spend = amount !== null && typeof o.money === 'function'
      ? o.money(amount) + (num(rec.planusd) && rec.planusd > 0 ? ' / ' + o.money(rec.planusd) : '') : null;
    const cli = typeof rec.cli === 'string' && rec.cli.trim() ? rec.cli.trim() : '';
    const rawModel = typeof rec.model === 'string' && rec.model.trim() ? bareModel(cli, rec.model.trim()) : '';
    const model = rawModel ? modelName(rawModel) : '';
    const seat = [cli, model].filter(Boolean).join(' · ') || null;
    const shots = Array.isArray(rec.shots) ? rec.shots.length : 0;
    return { spend, seat, shots };
  }
  function planIssueCount(shown, total, filtered) {
    const n = Number.isInteger(total) && total >= 0 ? total : 0;
    const m = Number.isInteger(shown) && shown >= 0 ? shown : 0;
    const noun = n === 1 ? 'issue' : 'issues';
    return filtered ? `Showing ${m} of ${n} open ${noun}` : `Showing ${n} open ${noun}`;
  }
  function planCard(p, title, opts) {
    const pre = obj(opts?.file) && obj(opts.file[p.id]) ? opts.file[p.id].pre : null;
    const { text: badge, tone } = planStageBadge(p, { pre });
    const meta = planCardMeta(p, opts);
    const time = Date.parse(p.updated);
    return { p, title, badge, tone, ...meta, time: Number.isFinite(time) ? time : -Infinity,
      when: p.deletedAt || p.archivedAt || p.updated,
      label: p.deletedAt ? 'Deleted' : p.archivedAt ? 'Archived' : 'Updated',
      locked: Boolean(p.live || planBusy([p]) || (p.filing && p.filing.state !== 'done')) };
  }
  const PLAN_QUERY_MAX = 128;
  function planList(list, { q, filter }, opts) {
    const counts = { Active: 0, Archived: 0, Trash: 0 }, rows = [];
    const query = q.slice(0, PLAN_QUERY_MAX).trim().toLowerCase();
    for (const p of list) {
      const status = p.deletedAt ? 'Trash' : p.archivedAt ? 'Archived' : 'Active';
      counts[status]++;
      if (status !== filter) continue;
      const title = window.PLAN_ACTIONS.titleOf(p);
      if (![title, p.id, p.description, p.issueNum ? `#${p.issueNum}` : '', p.issueKey].some((v) => typeof v === 'string' && v.toLowerCase().includes(query))) continue;
      rows.push(planCard(p, title, opts));
    }
    rows.sort((a, b) => b.time - a.time || a.p.id.localeCompare(b.p.id));
    return { counts, rows };
  }
  function planEmptyState(state, counts) {
    const s = obj(state) || {}, c = obj(counts) || {};
    const q = typeof s.q === 'string' ? s.q.trim() : '';
    if (q) return { heading: 'No matching plans', body: 'Try another search.', action: { id: 'plan-clear', label: 'Clear search', kind: 'clear' } };
    if (s.filter === 'Archived') return { heading: 'No archived plans', body: 'Plans you archive appear here.', action: null };
    if (s.filter === 'Trash') return { heading: 'Trash is empty', body: 'Plans you delete appear here.', action: null };
    const archived = Number(c.Archived) || 0;
    if (archived) return { heading: 'No active plans yet', body: 'Start a new plan above, or view archived plans.', action: { id: 'plan-view-archived', label: 'View Archived', kind: 'archived' } };
    if (Number(c.Active) || Number(c.Trash)) return { heading: 'No active plans yet', body: 'Start a new plan above, or check Trash.', action: null };
    return { heading: 'No saved plans yet', body: 'Start with a plan brief above.', action: null };
  }
  function planDraftState(dr) {
    const hasBrief = typeof dr?.brief === 'string' && dr.brief.trim().length > 0;
    const hasIdea = typeof dr?.idea === 'string' && dr.idea.trim().length > 0;
    const hasIssue = typeof dr?.record === 'string' && dr.record.trim().length > 0;
    const shotCount = Array.isArray(dr?.shots) ? dr.shots.length : 0;
    const needsConfirm = hasBrief || hasIdea || shotCount > 0 || planImportHeld(dr).length > 0;
    return { hasBrief, hasIdea, hasIssue, shotCount, hasDraft: needsConfirm || hasIssue, needsConfirm };
  }
  // What Import spec of draft dr holds, in words.
  function planImportHeld(dr) {
    const { spec, mockup, notes } = obj(dr?.imported) || {};
    return [spec?.file && 'the imported spec', mockup?.file && 'the mockup', notes?.trim() && 'the steering notes'].filter(Boolean);
  }
  // Whether title is one the host takes for a plan (plannameread() of conveyor/lib/planrename.sh).
  function planTitleOk(title) {
    const n = Array.from(title.trim()).length;
    return n >= 1 && n <= 80 && !/[\p{Cc}\p{Zl}\p{Zp}]/u.test(title);
  }
  function planImportGate({ spec, title } = {}) {
    if (!spec?.file) return { disabled: true, reason: 'spec', title: 'Choose a spec file first.' };
    if (!planTitleOk(title)) return { disabled: true, reason: 'title', title: 'Enter a plan title of 1 to 80 characters on one line.' };
    return { disabled: false, reason: '', title: '' };
  }
  function planStartGate(dr, opts) {
    const { selected, blocked, running, needProject, project } = obj(opts) || {};
    const d = obj(dr) || {}, issue = d.source === 'issue';
    const files = d.source === 'spec' ? d.imported : null;
    const reading = Array.isArray(d.shots) && d.shots.some((shot) => !shot?.src) || files?.spec.reading || files?.mockup.reading;
    if (running) return { disabled: true, reason: 'running', title: 'This plan is running.' };
    if (blocked || d.busy || reading) return { disabled: true, reason: 'blocked', title: '' };
    if (needProject && !project) return { disabled: true, reason: 'project', title: 'Choose a project before starting.' };
    if (d.source === 'spec') return planImportGate(d.imported || undefined);
    if (!issue && !planDraftState(d).hasBrief) return { disabled: true, reason: 'brief', title: 'Write a plan brief before starting.' };
    if (issue && !selected) return { disabled: true, reason: 'issue', title: `Pick ${window.DASH_TRACKER.aIssue(project)} before starting.` };
    return { disabled: false, reason: '', title: '' };
  }
  function planShortTitle(title, max = 32) {
    const text = typeof title === 'string' ? title.trim() : '';
    const chars = Array.from(text);
    return chars.length > max ? chars.slice(0, max - 1).join('') + '…' : text;
  }
  // An issue adds its key before the brief. A new idea needs only the brief.
  const PLAN_SOURCES = Object.freeze([['prompt', 'New idea', null], ['spec', 'Import spec', null], ['issue', 'Issue', 'open issue']]);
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
  function planRecords(issues, query = '') {
    const q = query.trim().toLowerCase();
    return issues.filter((x) => Number.isSafeInteger(x?.number) && x.number > 0 && x.number < 1e10 &&
      typeof x.title === 'string' && (`${window.DASH_TRACKER.issueKeyOf(x.key, x.number)} ${x.title}`.toLowerCase().includes(q) ||
        (Array.isArray(x.labels) && x.labels.some((label) => typeof label?.name === 'string' && label.name.toLowerCase().includes(q)))));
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
  // A role's model roster, shared across the Rules tab, Start plan, Self-heals, card Settings, Presets and Tests:
  // bareModel, an OpenCode model without its opencode: mark; roleModels, what an installed CLI c offers (o.models) with
  // the catalogue's models for that CLI (role s's models[c]) after them, each once (never another CLI's models);
  // ownEfforts, the efforts an Antigravity model m takes from role s's modelEfforts, else null (its CLI's).
  const bareModel = (c, m) => (c === 'opencode' && typeof m === 'string' ? m.replace(/^opencode:/, '') : m);
  const roleModels = (s, c, o) => (!o || !c ? [] : Array.from(new Set(strs(o.models).concat(strs(obj(s) && obj(s.models) ? s.models[c] : null)))));
  const ownEfforts = (s, cli, m) => (cli === 'antigravity' && obj(s) && obj(s.modelEfforts) && Array.isArray(s.modelEfforts[m]) ? s.modelEfforts[m] : null);
  // Antigravity model IDs that embed their effort as a trailing suffix (e.g. gemini-4-neon-high,
  // claude-opus-5-5-medium); returns the encoded effort or null for other CLIs and suffix-free models.
  const MODEL_EFFORT_SUFFIX = /^[A-Za-z0-9].*-(low|medium|high|xhigh|max)$/;
  function modelEncodesEffort(cli, model) {
    if (cli !== 'antigravity' || typeof model !== 'string') return null;
    const hit = MODEL_EFFORT_SUFFIX.exec(model.trim());
    return hit ? hit[1] : null;
  }
  // When seat's model embeds an effort suffix accepted by efforts, returns { effort, title }; else null.
  function planEffortLock(seat, efforts) {
    const s = obj(seat) || {}, embedded = modelEncodesEffort(s.cli, bareModel(s.cli, s.model));
    return embedded && Array.isArray(efforts) && efforts.includes(embedded)
      ? { effort: embedded, title: `Effort (${embedded}) is set by the selected model.` }
      : null;
  }
  // A seat ({cli, model, effort, other}) from a role of the Rules part (modelSettings.<role>: agent, model, effort in
  // force; an OpenCode model bare, as its roster lists it). A role on the default names no CLI: its seat starts empty.
  function planSeatOf(role) {
    const r = obj(role) || {}, cli = typeof r.agent === 'string' ? r.agent : '';
    const model = cli && typeof r.model === 'string' ? bareModel(cli, r.model) : '';
    return { cli, model, effort: model && typeof r.effort === 'string' ? r.effort : '', other: false };
  }
  // Why the seat on cli (of: what the host's CLI offers) cannot start, from its role r, else null.
  const seatCannot = (r, cli, of) => (!cli ? null : !of ? `${cli} is not installed here` : (cli === r.agent && typeof r.missing === 'string' && r.missing) || null);
  // Every installed CLI takes any model from its catalogue or a typed name (Other…).
  function planRoster(role, seat) {
    const r = obj(role) || {}, s = obj(seat) || {}, clis = obj(r.clis) || {};
    const cli = typeof s.cli === 'string' ? s.cli : '', of = cli ? obj(clis[cli]) : null, typed = true;
    const models = roleModels(r, cli, of);
    const model = typeof s.model === 'string' ? s.model.trim() : '', own = ownEfforts(r, cli, model);
    const unlisted = !s.other && model !== '' && !models.includes(model);
    const cannot = seatCannot(r, cli, of);
    return { clis: Object.keys(clis).filter((c) => obj(clis[c])), models, efforts: own ? strs(own) : of ? strs(of.efforts) : [],
      typed, other: Boolean(s.other), unlisted, cannot };
  }
  // The seat after change ({cli}, {model, other} or {effort}). A new CLI starts on its first model. When the model
  // embeds its effort suffix and the seat takes it, effort syncs to that suffix; else the effort is kept when the new
  // seat takes it, else high, else the last one the seat takes ('' when it takes none).
  function planSeatMove(role, seat, change) {
    const s = Object.assign({ cli: '', model: '', effort: '', other: false }, obj(seat), obj(change));
    if (obj(change) && 'cli' in change) Object.assign(s, { model: planRoster(role, { cli: s.cli }).models[0] || '', other: false });
    const es = planRoster(role, s).efforts, locked = planEffortLock(s, es);
    s.effort = locked ? locked.effort
      : es.includes(s.effort) ? s.effort : es.includes('high') ? 'high' : es[es.length - 1] || '';
    return s;
  }
  function planStartText(d) {
    const src = PLAN_SOURCES.find(([k]) => k === d.source) || PLAN_SOURCES[0];
    const brief = typeof d.brief === 'string' ? d.brief.trim() : '', rec = typeof d.record === 'string' ? d.record.trim() : '';
    const kind = window.DASH_TRACKER.issuePhrase(d.targetRepo);
    const message = src[2] && rec ? (brief ? `From ${kind} ${rec}:\n\n${brief}` : `Refine ${kind} ${rec}.`) : brief;
    return { src, rec, kind, brief, message, length: Array.from(message).length };
  }
  // The body of POST api/plans (without repo) from the draft and planner role. The host sets the cap.
  // Refuse a blank idea, a missing source record, an overlong message or an invalid planner seat.
  function planStartBody(draft, role) {
    const d = obj(draft) || {}, { src, rec, kind, brief, message, length } = planStartText(d);
    if (!src[2] && !brief) return { error: 'Write a plan brief before you start a plan.' };
    if (src[2] && !/^(?:#|[A-Z][A-Z0-9_]*-)[1-9]\d{0,9}$/.test(rec)) return { error: `Name the ${kind} before you start a plan.` };
    const over = length - PLAN_MESSAGE_MAX;
    if (over > 0) return { error: `The brief with its source is over ${PLAN_MESSAGE_MAX} characters: cut ${over} before you start a plan.` };
    const got = planSeatSent(d.planner, role, 'Planner', 'start a plan');
    // A key goes whole: its number alone names another issue once the project's tracker has another prefix.
    if (!got.error && src[2]) got.seat.issue = rec.startsWith('#') ? Number(rec.slice(1)) : rec;
    return got.error ? got : { body: { ...got.seat, message } };
  }
  // The body of POST api/plans/<id>/draft (without repo) from plan, optional dr.reseat[plan.id], planner role and
  // optional revise message. Attaches a validated seat when reseated, or returns {error} when the seat or rev is invalid.
  function planDraftBody(plan, reseat, role, message) {
    const p = obj(plan);
    if (!p || !Number.isInteger(p.planRev) || p.planRev < 0) return { error: 'The plan list gives no valid planRev to draft.' };
    const body = { rev: p.planRev };
    if (typeof message === 'string' && message.trim()) body.message = message.trim();
    if (reseat) {
      const got = planSeatSent(reseat, role, 'Planner', 'draft');
      if (got.error) return got;
      body.seat = got.seat;
    }
    return { body };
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
    const locked = planEffortLock({ cli: seat.cli, model }, ro.efforts);
    const effort = locked ? locked.effort : seat.effort;
    if (!ro.efforts.includes(effort)) return { error: `Pick the ${name}'s effort before you ${doing}.` };
    return { seat: { cli: seat.cli, model: sentModel(seat.cli, model), effort } };
  }
  // Model m of a seat of CLI c as a plan request sends it (planseat(), lib/planlaunch.sh): an OpenCode model as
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
  // a retry needs the same unanswered turn below the cap.
  function planArmedLive(armed, list) {
    if (!obj(armed) || armed.rev !== planRevOf(list, armed.id)) return null;
    if (!armed.id) return Array.isArray(list) && list.some((p) => p?.live) ? null : armed;
    const p = planInView(list, armed.id);
    if (!p || p.deletedAt || !Number.isInteger(p.planRev)) return null;
    if (armed.act === 'resume') {
      if (planAtCap(p) || armed.retryRun !== planDeadRun(p)) return null;
      if (!armed.retryRun && (p.live || !planResumable(p))) return null;
    } else if (p.live) return null;
    return armed;
  }
  const planAtCap = (p) => Number.isFinite(p?.planusd) && p.planusd > 0 && Number.isFinite(p.spent) && p.spent >= p.planusd;
  // Whether a plan record (GET api/plans) may be resumed: its last turn has no answer (plango(), lib/planlaunch.sh). A
  // later user line can survive a failed launch while the previous run still says done.
  const PLAN_RESUMABLE = ['new', 'failed', 'refused', 'stopped', 'timed out'];
  const planResumable = (p) => Boolean(obj(p)) && (PLAN_RESUMABLE.includes(p.state)
    || (p.state === 'done' && p.unanswered === true));
  // A completed run cannot tell us the mode of a later message that failed to launch.
  const planRunResumable = (p, run) => Boolean(run && run === p.run && PLAN_RESUMABLE.includes(p.state));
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
  const draftRunMatches = (plan, run) => Number.isInteger(run) && run > 0
    && (plan?.draftRun === run || plan?.repairRun === run);
  const planIsDraftRun = (live, plan) => Boolean(obj(live)
    && (live.kind === 'draft'
      || (live.kind !== 'review' && live.kind !== 'mockup' && draftRunMatches(plan, live.run))));
  const planDraftInFlight = (p) => Boolean(obj(p) && p.state === 'running'
    && (planIsDraftRun(p.live, p) || draftRunMatches(p, p.run)));
  function planRunLabel(live, plan) {
    const { kind, run } = obj(live) ? live : {};
    if (planIsDraftRun(live, plan)) return 'Drafting the plan and issues';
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
  const PLAN_PHASE_LABEL = { reading: 'Reading files', thinking: 'Thinking', writing: 'Writing answer' };
  const PLAN_TOOL_LABEL = /^(?:Reading|Searching|Running|Listing|Editing) /;
  const planReadCount = (n) => (Number.isInteger(n) && n > 0 ? `${n} ${n === 1 ? 'read' : 'reads'}` : '');
  // Short inline activity line from live.activity ({phase, reads, recent} for start/chat/draft or {reads, files, phase, recent} for mockup).
  function planActivitySummary(live) {
    const a = obj(live) && obj(live.activity) ? live.activity : null;
    if (!a) return '';
    const count = planReadCount(a.reads);
    const join = (text) => (text && count ? `${text} · ${count}` : text || count);
    if (Array.isArray(a.recent)) {
      const recent = a.recent.filter((s) => typeof s === 'string' && s.trim()).map((s) => s.trim());
      const latest = recent.length ? recent[recent.length - 1] : '';
      const phase = typeof a.phase === 'string' ? a.phase : '';
      const body = latest.replace(/^\[[^\]]+\]\s+/, '');
      if (phase === 'thinking') return join(body.startsWith('Thinking') ? latest : PLAN_PHASE_LABEL.thinking);
      if (phase === 'writing') {
        const stale = !body || PLAN_TOOL_LABEL.test(body) || body.startsWith('Thinking');
        return join(stale ? PLAN_PHASE_LABEL.writing : latest);
      }
      return join(latest || PLAN_PHASE_LABEL[phase] || '');
    }
    if (Array.isArray(a.files)) {
      const files = a.files.filter((s) => typeof s === 'string' && s.trim()).map((s) => s.trim());
      const latest = files.length ? `Reading ${files[files.length - 1]}` : '';
      return join(latest);
    }
    return count;
  }
  function planEventItem(e) {
    if (!obj(e)) return null;
    const time = typeof e.time === 'string' ? e.time : '';
    if (e.kind === 'start') {
      const seat = [(typeof e.lens === 'string' && e.lens.trim()) || e.role, e.cli, e.model, e.effort].map((x) => (typeof x === 'string' ? x.trim() : '')).filter(Boolean).join(' · ');
      const detail = e.sharedAccount ? (seat ? `${seat} · shared account` : 'shared account') : seat;
      return { kind: 'start', label: 'Start', detail: detail || 'Run started', time };
    }
    if (e.kind === 'saved') {
      const art = typeof e.artifact === 'string' && e.artifact.trim() ? e.artifact.trim() : 'artifact';
      return { kind: 'saved', label: 'Saved', detail: art, time };
    }
    if (e.kind === 'note' && typeof e.text === 'string' && e.text.trim()) {
      return { kind: 'note', label: e.level === 'error' ? 'Warning' : 'Note', detail: e.text.trim(), time };
    }
    return null;
  }
  function planLiveActivityRows(live) {
    const a = obj(live) && obj(live.activity) ? live.activity : null;
    if (!a) return [];
    if (Array.isArray(a.recent)) {
      return a.recent.slice(-15).filter((s) => typeof s === 'string' && s.trim())
        .map((s) => ({ kind: 'activity', label: 'Activity', detail: s.trim(), time: '' }));
    }
    if (Array.isArray(a.files)) {
      return a.files.slice(-5).filter((f) => typeof f === 'string' && f.trim())
        .map((f) => ({ kind: 'activity', label: 'Read', detail: `Reading ${f.trim()}`, time: '' }));
    }
    return [];
  }
  // Bounded activity rows ({kind, label, detail, time}) for the collapsible Activity drawer, combining
  // retained events.jsonl items (start, saved, note) with live.activity recent steps or files.
  function planActivityItems(live, events) {
    const out = Array.isArray(events) ? events.map(planEventItem).filter(Boolean) : [];
    out.push(...planLiveActivityRows(live));
    return out.length > 20 ? out.slice(-20) : out;
  }
  const planTitleForNotice = (next, prev) => [next?.name, next?.title, prev?.name, prev?.title]
    .find((v) => typeof v === 'string' && v.trim())?.trim() || `Plan ${next.id}`;
  const planHasPlannerRun = (p) => p.state === 'running' || (obj(p.live) && p.live.kind !== 'review');
  const PLAN_READY_TEXT = { draft: 'draft ready', mockup: 'mockup ready' };
  function planCompletedKind(prev, next) {
    const run = Number.isInteger(next.run) && next.run > 0 ? next.run : 0;
    if (planIsDraftRun(prev.live, prev) || draftRunMatches(next, run)) return 'draft';
    if (prev.live?.kind === 'mockup' || (run > 0 && next.mockupRun === run)) return 'mockup';
    return prev.live?.kind || prev.kind || 'chat';
  }
  function planCompletedRun(prev, next, title) {
    if (!planHasPlannerRun(prev) || planHasPlannerRun(next) || next.state === 'stopped') return null;
    const kind = planCompletedKind(prev, next);
    const done = next.state === 'done';
    const suffix = done ? (PLAN_READY_TEXT[kind] || 'decisions ready') : `run ${next.state || 'ended'}`;
    return {
      id: next.id,
      run: Number.isInteger(next.run) ? next.run : (prev.run || 0),
      kind,
      state: next.state || '',
      title,
      tone: done ? 'ok' : next.state === 'timed out' ? 'warn' : 'bad',
      message: `Plan "${title}" ${suffix}`,
      stage: kind === 'draft' || kind === 'mockup' ? 'document' : 2,
    };
  }
  // Older rounds could say done even when no reviewer answered.
  const planReviewState = (r) => r.state === 'done' && r.consensus?.ok === 0 ? 'failed' : r.state;
  function planCompletedReview(prev, next, title) {
    if (!obj(prev.round) || prev.round.state !== 'running') return null;
    const nextRev = obj(next.round) ? next.round : null;
    if (!nextRev || nextRev.state === 'running' || nextRev.state === 'stopped') return null;
    const state = planReviewState(nextRev), done = state === 'done';
    return {
      id: next.id,
      run: Number.isInteger(nextRev.round) ? nextRev.round : (prev.round.round || 0),
      kind: 'review',
      state: state || '',
      title,
      tone: done ? 'ok' : 'bad',
      message: `Plan "${title}" ${done ? 'review ready' : `review ${state || 'ended'}`}`,
      stage: 'document',
    };
  }
  // Detect plans whose planner run or review round transitioned from running to idle between list polls.
  // Skips manual stops and trashed plans. Returns [{id, run, kind, state, title, tone, message, stage}].
  function planCompletedRuns(prevList, nextList) {
    if (!Array.isArray(prevList) || !Array.isArray(nextList)) return [];
    const byId = new Map();
    for (const p of prevList) if (obj(p) && typeof p.id === 'string' && p.id) byId.set(p.id, p);
    const out = [];
    for (const next of nextList) {
      if (!obj(next) || typeof next.id !== 'string' || !next.id || next.deletedAt) continue;
      const prev = byId.get(next.id);
      if (!prev) continue;
      const title = planTitleForNotice(next, prev);
      const runDone = planCompletedRun(prev, next, title);
      if (runDone) out.push(runDone);
      const revDone = planCompletedReview(prev, next, title);
      if (revDone) out.push(revDone);
    }
    return out;
  }
  const planCopyReady = (p) => p?.state === 'done' && (p.filing == null || p.filing.state === 'done');
  const planCopyName = (title) => Array.from(title).slice(0, 73).join('') + ' (Copy)';
  // Whether Plan renders its own project picker: only with 2+ Plan repos when the shell's project picker
  // is not shown above the panel (ctx.steering(), backed by steerFacts() in parts/ct-shell.js).
  const planShowLocalPicker = (repos, steering) => !steering && strs(repos).length > 1;
  // Whether two seats (a plan's recorded seat and the Planner bar's active seat) pick the same CLI, model and effort.
  function planSameSeat(a, b) {
    if (!obj(a) || !obj(b)) return false;
    const cliA = typeof a.cli === 'string' ? a.cli.trim() : '';
    const cliB = typeof b.cli === 'string' ? b.cli.trim() : '';
    const modA = bareModel(cliA, typeof a.model === 'string' ? a.model.trim() : '');
    const modB = bareModel(cliB, typeof b.model === 'string' ? b.model.trim() : '');
    const effA = typeof a.effort === 'string' ? a.effort.trim() : '';
    const effB = typeof b.effort === 'string' ? b.effort.trim() : '';
    return cliA === cliB && modA === modB && effA === effB;
  }
  // The strip's scroll (its scrollLeft now: left) that puts the active button in its middle, where there is room: nav
  // and btn are their boxes on the page ({left, width}). A box that is not read leaves the scroll as it is.
  function navLeft(nav, btn, left) {
    if (![nav && nav.left, nav && nav.width, btn && btn.left, btn && btn.width, left].every(num)) return left;
    return Math.max(0, Math.round(left + btn.left + btn.width / 2 - (nav.left + nav.width / 2)));
  }
  // Which horizontal edges of #top-nav have hidden overflow to fade: {left, right}.
  function navOverflow(scrollLeft, clientWidth, scrollWidth) {
    if (![scrollLeft, clientWidth, scrollWidth].every(num) || clientWidth <= 0 || scrollWidth <= clientWidth + 1) {
      return { left: false, right: false };
    }
    return { left: scrollLeft > 1, right: scrollLeft + clientWidth < scrollWidth - 1 };
  }
  window.CT_SHELL = { singlePanels, pageTitle, DESTS, SUBS, subsOf, subOf, destOf, firstSub, route, addressOf, destAddress, shouldAutoOpenTerm, termCapability, termRefreshDue, termWaiting, termKeepOpen, termOpenParams, termFrameSrc, termOpenMessage, shownPanels, healthTab, testsParts, landing, tileHref, badges, healthCounts, healthSaid, subFigures, droppedCount: heals?.droppedCount, weekly, weeklyGuard, projectAct, steered,
    needsCount, navLeft, navOverflow, PALETTE, paletteHits, paletteEntries, toggled, DOCKED, autopilotOf, autopilotLabel, autopilotLog, rulingProvenance, keywordsAfter, canUndoAuto, safeControls, DOCK_FILTERS, dockCounts, dockFilter, dockShows, dockSections, auditRegistry: heals?.auditRegistry, auditSummary: heals?.auditSummary, auditKeys,
    destByKey, dockMove, planSaved, PLAN_SOURCES, planFamily, planSeatOf, planRoster, planSeatMove, planSeatSent, planStartText, planStartBody, planDraftBody, planStartLeft, planEmptyState, planDraftState, planImportHeld, planStartGate, planShortTitle, PLAN_MESSAGE_MAX, planRevOf, planArmedLive, planAtCap, planResumable, planRunResumable, planStopRound, planStops, planBusy, planCopyReady, planCopyName, planShowLocalPicker, planSameSeat,
    planDeadRun, planRetryOnly, planDraftInFlight, planRunLabel, planRunTime, planActivitySummary, planActivityItems, planReviewState, planCompletedRuns, planRecords, planProject, planInView, planStageBadge, planSpendAmount, planCardMeta, planIssueCount, planList, PLAN_QUERY_MAX, bareModel, sentModel, roleModels, ownEfforts, modelEncodesEffort, planEffortLock, activeTestFile, historicalTestFile };
})();

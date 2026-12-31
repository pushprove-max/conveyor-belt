// SPDX-License-Identifier: Apache-2.0
// The tabs and the address, every project of the machine in one list (the filter, the sort and the tag), the older
// entries of the lists (the history), the words a phone can open and the parts of a panel's frame. Part of app.js,
// which hands it `app` (its names, and its state through getters and setters) as it loads (DASH_APP.core); boot.js
// loads it before the panels.
(() => {
  'use strict';
  // What this part uses of app.js and of its other parts, each bound as it loads (app.bind, at the end).
  let app, NOTHING, TABS, TAB_KEY, applyLayout, arrange, arrangeSoon, byId, doc, draw, drawHead, drawTabs, fill, h, helpLine, icon, idsOf,
    follow, modules, now, panels, partOf, restart, say, setAttr, setData, setHidden, setStyle, setText, tabOf, twice, when;
  const bindNames = () => ({ NOTHING, TABS, TAB_KEY, applyLayout, arrange, arrangeSoon, byId, doc, draw, drawHead, drawTabs, fill, h,
    helpLine, icon, idsOf, follow, modules, now, panels, partOf, restart, say, setAttr, setData, setHidden, setStyle, setText, tabOf, twice, when } = app);

  // ---- the tabs (TABS), kept in the address and in this browser ----
  // The Control tab's parts are on Overview now: an old address to it opens Overview.
  const tabFromAddress = () => {
    try {
      const t = new URL(window.location.href).searchParams.get('tab');
      return t === 'control' ? 'overview' : TABS.some((x) => x[0] === t) ? t : null;
    } catch { return null; }
  };
  // An address ending #<anchor> names the panel whose module declares that anchor (its anchor: Release's
  // release-notes, which the Pulse link ends with). At start (start(), after readLayout()) that panel's tab is the one
  // in view and the panel is expanded, though it starts collapsed; one the owner hid stays hidden. Gives back the
  // panel's tab, or null when no module declares the address's anchor. only (a tab, or null): the anchor is applied
  // only when its panel is on that tab, else null and nothing expanded: an address that keeps #<anchor> after a move to
  // another tab (address() keeps the hash) names that tab, not the panel.
  function anchored(only = null) {
    let a = '';
    try { a = decodeURIComponent(window.location.hash.slice(1)); } catch { return null; }
    const mod = a ? Array.from(modules.values()).find((m) => m.anchor === a) : null;
    if (!mod || (only && mod.tab !== only)) return null;
    const l = app.layouts[mod.tab];
    if (l) l.collapsed = l.collapsed.filter((id) => id !== mod.id);
    if (mod.anchor === 'release-notes') {
      const of = param('notesOf'), cur = param('project'), known = repoNames();
      if (of && cur && cur !== of && (!known.length || known.includes(of))) params({ project: of, repo: of });
    }
    return mod.tab;
  }
  // set: params() of this address alone (an ask for the tab opened), never of the one it was opened from.
  function address(t, push, set = {}) {
    try {
      const u = new URL(window.location.href), same = u.searchParams.get('tab') === t;
      // ?view= is the view of the tab in the address (the Rules tab's: parts/rules-studio.js; on index.html, each
      // destination's: parts/ct-shell.js): the tab keeps it, and another tab's address does not. A move to Rules keeps
      // it: a link to a Rules view (Needs you's Model prices, Raise the limit) sets it in set. ?rule= and ?group= are
      // Rules' one-time asks (rules-rows.js reads them once a project shows): another tab's address does not keep them.
      if (same && !Object.keys(set).length) return;
      u.searchParams.set('tab', t);
      if (!same && t !== 'rules') ['view', 'rule', 'group'].forEach((k) => u.searchParams.delete(k));
      setParams(u, set);
      if (push) window.history.pushState({ tab: t }, '', u.toString()); else window.history.replaceState({ tab: t }, '', u.toString());
    } catch { /* a page opened from a file keeps the tab in this browser only */ }
  }
  // A panel's choices kept in the address beside the tab (the project picked, a filter, a sort), so a reload or a
  // link keeps them: param(name) reads one (null when unset), params({name: value}) sets them (null or '' clears).
  function param(name) { try { return new URL(window.location.href).searchParams.get(name); } catch { return null; } }
  function setParams(u, set) {
    Object.entries(set).forEach(([k, v]) => { if (v === null || v === undefined || v === '') u.searchParams.delete(k); else u.searchParams.set(k, String(v)); });
  }
  function params(set) {
    try {
      const u = new URL(window.location.href);
      setParams(u, set);
      window.history.replaceState(window.history.state, '', u.toString());
    } catch { /* a page opened from a file keeps the choice for this view only */ }
  }
  // A project picked from a panel (Projects and Foremen's "open its Board") is set as the machine head's Show sets it,
  // which every tab obeys. The tabs that hold one project also offer the choice (pickBlock), with Show at every project.
  function pickRepo(repo) { setProject(repo); }
  // A part that holds every project on the host ({repo, ..., repos, others: {repo: part}}, as the Board's and the
  // Rules part are): the part of the project the address picks (?repo=), else the part itself (host.json's main). The
  // live feed's snapshot has no others: until askParts() has put the project's in, the panel waits (waiting()).
  function project(d) {
    if (!d) return d;
    // Only a record of the host file: a name like __proto__ is no project.
    // The project the page is filtered to (?project=, which a link may carry with no ?repo=) comes first: the Board and
    // the Rules never show, or steer, another project than the one every list is cut to.
    const want = projectOnly() || param('repo'), o = d.others && typeof d.others === 'object' ? d.others : {};
    const known = want && want !== d.repo && Array.isArray(d.repos) && d.repos.includes(want) && Object.prototype.hasOwnProperty.call(o, want);
    return known && o[want] && typeof o[want] === 'object' ? Object.assign({}, o[want], { repos: d.repos, others: o }) : d;
  }
  // ---- every project of the machine in one list: the filter, the sort and the tag ----
  // The machine head's filter (?project=) shows one project only, and its sort (?psort=1) puts each project's rows
  // together, on every panel that lists rows of more than one project (a module with projects: true). The Board, the
  // Rules, the Tests and the Benchmarks hold one project at a time: the filter picks theirs (setProject's ?repo= with
  // it), and with every project shown they show a choice of project (pickBlock) and no project's data.
  // The data of the part the machine head is drawn from (head.js names it), or null. The host's projects, in its order,
  // are its repos; its state is the whole machine's (Pause all projects leaves each project's own state as it was).
  const machinePart = () => { const m = app.last && app.last.panels && app.headMod && app.headMod.machine && app.last.panels[app.headMod.machine.part]; return m && m.data && typeof m.data === 'object' ? m.data : null; };
  const repoNames = () => { const d = machinePart(); return d && Array.isArray(d.repos) ? d.repos.filter((r) => typeof r === 'string') : []; };
  // The machine's state: the one the host just took it to (Pause or Resume all projects, head.js set) until a snapshot
  // reads a new state, else the one read.
  const machineState = () => {
    const d = machinePart(), read = d && typeof d.state === 'string' ? d.state : null, set = app.headMod && app.headMod.machine.set;
    return (read && typeof set === 'function' && set(read)) || read;
  };
  const projectOnly = () => { const p = param('project'); return p && repoNames().includes(p) ? p : null; };
  const projectSort = () => param('psort') === '1';
  // A part with only the rows of one project, or with each project's rows together: every list in it whose items all
  // name their project (repo) is filtered, then sorted by project, the order inside a project kept. A part's byRepo
  // ({repo: fields}) holds what is one project's where the part itself holds the sum of all (the belt's cap): filtered,
  // the part carries that project's.
  function byProject(d, repo, sort) {
    if (Array.isArray(d)) {
      let a = d.map((x) => byProject(x, repo, sort));
      if (a.length && a.every((x) => x && typeof x === 'object' && typeof x.repo === 'string')) {
        if (repo) a = a.filter((x) => x.repo === repo);
        if (sort) a = a.map((x, i) => [x, i]).sort((x, y) => (x[0].repo < y[0].repo ? -1 : x[0].repo > y[0].repo ? 1 : x[1] - y[1])).map((x) => x[0]);
      }
      return a;
    }
    if (!d || typeof d !== 'object') return d;
    const o = {};
    Object.keys(d).forEach((k) => { o[k] = k === 'byRepo' ? d[k] : byProject(d[k], repo, sort); });
    const hs = repo ? healsSummary(d) : null;
    if (hs) o.healsSummary = { active: healsSummaryCount(d, repo), byRepo: hs.byRepo };
    const forRepo = repo && d.byRepo && typeof d.byRepo === 'object' && Object.prototype.hasOwnProperty.call(d.byRepo, repo) ? d.byRepo[repo] : null;
    return forRepo && typeof forRepo === 'object' ? Object.assign(o, forRepo) : o;
  }
  // ---- the history: the older entries of the lists the snapshot cuts to its newest (conveyor/README.md, The snapshot) ----
  // A panel with older(live, history) is drawn from its live part with the older entries laid in from the history:
  // the page server's GET /history, the same part built from every entry. It is asked for when such a panel is drawn
  // and shown (on the tab in view, not hidden, not collapsed), at most once every HISTORY_MS, with the ETag of the
  // last one in If-None-Match: the server's 304 confirms the copy on hand. When the server sent that copy
  // lately, it answers with only the patch from it ({base, patch}: dashboard_server_history.py), so a read after a card
  // lands does not fetch the whole archive again. The page keeps one parsed copy (hist), which a patch builds the next
  // from. A change to the history or its read error draws those panels again. A failed read leaves the live part
  // and any history already read on screen with a notice. The history changes
  // where the live part does not (an older declined line filed), and the feed never draws again a part that does not
  // change: so each read, whether it came or failed, sets a timer that HISTORY_MS later reads it again while such a panel is shown and the page is shown; and
  // such a panel drawn when the last read is HISTORY_MS old (the tab or the page shown again after the timer found
  // those panels hidden, or one expanded again) reads it again too.
  const HISTORY_MS = 60000;
  let hist = null, histTag = null, histAt = null, histVer = 0, histTimer = null, histError = '';
  const histCan = () => /^https?:$/.test(window.location.protocol) && typeof window.fetch === 'function';
  const histDue = () => histCan() && (histAt === null || now() - histAt >= HISTORY_MS);
  const olderShown = () => Boolean(app.last) && Array.from(panels).some(([id, p]) => typeof p.mod.older === 'function' && tabOf(id) === app.tab
    && !app.layouts[app.tab].collapsed.includes(id) && !app.layouts[app.tab].hidden.includes(id));
  function drawOlder() {
    const inner = app.holdInner();
    if (app.last) panels.forEach((p, id) => { if (typeof p.mod.older === 'function' && tabOf(id) === app.tab) draw(p, app.last.panels[partOf(id)]); });
    app.putInner(inner);
    arrangeSoon();
    app.putCutSoon();
  }
  async function readHistory() {
    histAt = now();
    if (histTimer !== null) window.clearTimeout(histTimer);
    histTimer = window.setTimeout(() => { histTimer = null; if (!doc.hidden && olderShown()) readHistory(); }, HISTORY_MS);
    let next, error = '';
    try {
      // X-History-Patch: 2 asks for a patch of the {r} form (dashboard_server_history.py).
      const r = await window.fetch('history', histTag ? { headers: { 'If-None-Match': histTag, 'X-History-Patch': '2' } } : undefined);
      if (!r.ok && r.status !== 304) {
        const reason = (await window.DASH_APP.textOrStatus(r)).trim();
        throw new Error(`HTTP ${r.status}${reason ? ': ' + reason : ''}`);
      }
      next = r.status === 304 ? hist : historyOf(await r.json(), r.headers.get('ETag'));
    } catch (e) {
      next = hist;
      error = String(e);
    }
    if (next === hist && error === histError) return;
    hist = next;
    histError = error;
    histVer += 1;
    // A hidden page draws it when shown again (shownAgain()). A scrolling page waits for the scroll to end.
    if (!doc.hidden) app.hold('history', drawOlder);
  }
  function historyOf(x, tag) {
    let next;
    if (x && Object.hasOwn(x, 'patch')) {
      if (tag && tag === histTag) return hist;  // another read already applied this patch
      next = hist && x.base === histTag ? (x.patch === null ? hist : patched(hist, x.patch)) : undefined;
      if (!isObj(next)) {
        histTag = null;  // ask for the whole history next time
        throw new Error('The Board could not apply the history changes.');
      }
    } else if (isObj(x?.panels)) {
      next = hist && sameJson(hist, x.panels) ? hist : x.panels;
    } else throw new Error('The history reply has no panels.');
    histTag = tag;
    return next;
  }
  const isObj = (v) => Boolean(v) && typeof v === 'object' && !Array.isArray(v);
  // patched(old, node): old with a patch node of GET /history laid in (its forms: dashboard_server_history.py), as new
  // objects and arrays that share the parts it leaves; old is not changed. undefined for a node of any other form, or
  // one that does not fit old.
  function patched(old, node) {
    if (!isObj(node)) return undefined;
    const keys = Object.keys(node).sort().join();
    if (keys === 'v') return node.v;
    if (keys === 'o,x' && isObj(old) && isObj(node.o) && Array.isArray(node.x)) {
      const out = {}, put = (k, v) => Object.defineProperty(out, k, { value: v, enumerable: true, writable: true, configurable: true });
      Object.keys(old).forEach((k) => { if (!node.x.includes(k)) put(k, old[k]); });
      for (const k of Object.keys(node.o)) {
        const v = patched(Object.prototype.hasOwnProperty.call(old, k) ? old[k] : undefined, node.o[k]);
        if (v === undefined) return undefined;
        put(k, v);
      }
      return out;
    }
    if (keys !== 'r' || !Array.isArray(old) || !Array.isArray(node.r)) return undefined;
    let out = [];
    for (const run of node.r) {
      const items = runItems(old, run);
      if (items === undefined) return undefined;
      out = out.concat(items);
    }
    return out;
  }
  // runItems(old, run): the items a run of an {r} node gives: [i, n], the n items of old from index i, or {v: [<items>]},
  // items the new array adds; undefined for a run of any other form, or one past the end of old.
  function runItems(old, run) {
    if (Array.isArray(run) && run.length === 2 && Number.isInteger(run[0]) && Number.isInteger(run[1]) && run[0] >= 0 && run[1] >= 0
      && run[0] + run[1] <= old.length) return old.slice(run[0], run[0] + run[1]);
    if (isObj(run) && Object.keys(run).join() === 'v' && Array.isArray(run.v)) return run.v;
    return undefined;
  }
  // sameJson(a, b): whether two values read from JSON are the same, key order too, as their JSON texts would be: a
  // whole history equal to the one held draws nothing, with no second copy of it kept as text.
  function sameJson(a, b) {
    if (a === b) return true;
    if (Array.isArray(a)) return Array.isArray(b) && a.length === b.length && a.every((v, i) => sameJson(v, b[i]));
    if (!isObj(a) || !isObj(b)) return false;
    const ka = Object.keys(a), kb = Object.keys(b);
    return ka.length === kb.length && ka.every((k, i) => k === kb[i] && sameJson(a[k], b[k]));
  }
  function withOlder(mod, live) {
    if (typeof mod.older !== 'function') return live;
    const old = hist && hist[mod.id];
    return old && !old.error && old.data && typeof old.data === 'object' ? mod.older(live, old.data) : live;
  }
  // joined(live, older, key): the live list, then each entry of older that no live entry has the key of (a live entry
  // is the newer reading of the same thing). A live list that is not one (the host gave none) stays as it is.
  function joined(live, older, key) {
    if (!Array.isArray(live) || !Array.isArray(older)) return live;
    const seen = new Set(live.map(key));
    return live.concat(older.filter((x) => !seen.has(key(x))));
  }
  // The data a panel is drawn from: its part's, cut to the project filtered to and sorted by project when it lists rows
  // of every project and either is asked for.
  function shownData(mod, data) {
    const repo = projectOnly(), sort = projectSort();
    return mod.projects === true && (repo || sort) ? byProject(data, repo, sort) : data;
  }
  // A panel that holds one project at a time: one that does not list every project's rows (projects, panel() in
  // app.js), such as the Board's panels on Overview. With more than one project on the host and Show at every project,
  // it shows pickBlock in place of its data. On index.html (parts/ct-shell.js sets app.steers) the scope chip picks the
  // project such a panel shows (?repo=, apart from Show's filter), so the panel shows that project's data.
  const holdsOne = (mod) => !mod.projects;
  const needsPick = (mod) => holdsOne(mod) && !projectOnly() && !app.steers && repoNames().length > 1;
  // What a tab's panels of one project at a time hold, as the project choice names it; 'data' for a tab not named here.
  const PICK_WHAT = { overview: 'issues and controls', rules: 'settings', tests: 'test files', bench: 'benchmark runs' };
  // What pickBlock(mod) draws, as one string: '' when the panel shows its data. A panel builds the choice again only when
  // this changes, so a snapshot that keeps the project list leaves the buttons, and the focus on one, as they were; a
  // change to it draws a panel whose own part did not change (a project joined or left).
  const pickKey = (mod) => (needsPick(mod) ? JSON.stringify(repoNames()) : '');
  // The project choice: each such panel names what its tab holds and has a button for each project (the same filter as
  // the machine head's Show). Its icon is the neutral info mark, not the check mark of a state that is fine.
  function pickBlock(mod) {
    const t = tabOf(mod.id);
    const el = stateBlock('pick', `${TABS.find((x) => x[0] === t)[1]} holds one project's ${PICK_WHAT[t] || 'data'}`, 'Pick a project to see them.'), row = h('div', 'project-pick');
    row.setAttribute('role', 'group'); row.setAttribute('aria-label', 'Pick a project');
    repoNames().forEach((r) => {
      const b = h('button', 'btn btn-quiet', r);
      b.dataset.act = 'pick-project'; b.dataset.project = r;
      b.addEventListener('click', () => setProject(r));
      row.append(b);
    });
    el.append(row);
    return el;
  }
  function redrawAll() {
    panels.forEach((p) => { p.drawn = undefined; });
    if (app.last) idsOf(app.tab).forEach((id) => draw(panels.get(id), app.last.panels[partOf(id)]));
    // The head before the tabs' marks: ct-shell draws after drawHead so machine head and overlays are current.
    drawHead();
    drawTabs();
    arrangeSoon();
  }
  // ---- what the live feed's events leave out: another project's parts and the Self-heals list (GET part) ----
  // Each snapshot and panel event holds the parts of one project alone, the one the feed asked for (feedRepo(),
  // below; the project the Board steers when it asked for none, or for one the server does not hold): the Board's,
  // the Rules', the Tests' and the Benchmarks' others are empty, and the declined part omits heals in favor of
  // healsSummary. A testsRev marks a summary even for the selected project. Full exports have no such marker.
  // Each tab, with the server's name of it and the parts it asks for. Rules asks for every project's (Presets and Set
  // up a project list each one); Self-heals for its list, which holds every project's entries. Plan (parts/plan-page.js)
  // asks for the Rules part of the steered project alone, and waits for it.
  const PART_TABS = { overview: ['overview', ['board', 'rules']], rules: ['rules', ['rules']], tests: ['tests', ['tests']], bench: ['bench', ['bench']], selfheals: ['heals', ['declined']],
    plan: ['rules', ['rules']] };
  const PARTS_OF = Object.fromEntries(Object.values(PART_TABS));  // the server's tab -> its parts
  const CACHE_PARTS = Array.from(new Set(Object.values(PARTS_OF).flat()));  // every part GET /part fetches
  // The tabs whose parts the panels of tab t read too (reads, panel(): the Rules tab's Card Spine row reads the Tests
  // part, parts/rules-spine.js): their asks go out with t's own, and their answer draws those panels again (redrawParts).
  const readTabs = (t) => Object.keys(PART_TABS).filter((k) => k !== t && idsOf(t).some((id) => app.readsOf(id).includes(PART_TABS[k][1][0])));
  const own = (o, k) => Boolean(o) && typeof o === 'object' && Object.prototype.hasOwnProperty.call(o, k);
  const nonNegInt = (v) => typeof v === 'number' && Number.isInteger(v) && v >= 0;
  // Compact active Self-heals counts attached to a cut declined snapshot (dashboard_server_feed.py heals_summary):
  // {active, byRepo: {repo: count}}. Null when absent or of another shape (an older server's cut snapshot).
  function healsSummary(d) {
    const s = isObj(d) ? d.healsSummary : null;
    if (!isObj(s) || !nonNegInt(s.active) || !isObj(s.byRepo)) return null;
    for (const v of Object.values(s.byRepo)) if (!nonNegInt(v)) return null;
    return s;
  }
  // Active count from d's healsSummary for one project (repo) or the whole host (falsy repo); null with no valid summary.
  function healsSummaryCount(d, repo) {
    const s = healsSummary(d);
    if (!s) return null;
    if (!repo) return s.active;
    return own(s.byRepo, repo) ? s.byRepo[repo] : 0;
  }
  // Whether a cut declined snapshot with no heals list still needs a background heals fetch to paint the tab badge:
  // true only for an older server whose cut snapshot carries no valid healsSummary.
  const healsBadgeNeedsFetch = (d) => isObj(d) && !own(d, 'heals') && !healsSummary(d);
  const partData = (id) => { const p = app.last && app.last.panels[id]; return p && !p.error && p.data && typeof p.data === 'object' ? p.data : null; };
  // Whether part data d holds project r: its own, one of its others, or no project of its list (nothing to ask for).
  const holds = (d, r) => !d || d.repo === r || !Array.isArray(d.repos) || !d.repos.includes(r) || own(d.others, r);
  // The asks tab t still needs, each [the server's tab, project]: none with data.js's data. When includeStale is true
  // (askParts), also includes loaded details kept visible while refreshing after an invalidation; waiting() leaves it
  // false so kept details never flash a loading skeleton or error state.
  const staleKey = (id, repo) => (id === 'declined' ? 'declined' : `${id} ${repo}`);
  function partsNeeded(t, includeStale = false) {
    const at = PART_TABS[t];
    if (!at || !app.last) return [];
    if (!app.last.cut && !partData('tests')?.testsRev && !partData('declined')?.healParts) return [];
    const [tab, ids] = at;
    if (tab === 'heals') {
      const d = partData('declined'), r = projectOnly() || repoNames()[0];
      return d && (!own(d, 'heals') || (includeStale && partStale.has('declined'))) && r ? [[tab, r]] : [];
    }
    const d = partData(ids[0]), want = t === 'rules' ? (d && Array.isArray(d.repos) ? d.repos : []) : [projectOnly() || param('repo') || d?.repo];
    return want.filter((r) => typeof r === 'string' && ids.some((id) => {
      const pd = partData(id);
      if (id === 'tests' && (pd?.repo === r ? pd : pd?.others?.[r])?.testsRev) return includeStale || !partStale.has(staleKey(id, r));
      if (!holds(pd, r)) return true;
      return includeStale && pd && pd.repo !== r && partStale.has(staleKey(id, r));
    })).map((r) => [tab, r]);
  }
  // Each ask out (its key: the tab and project) with its request token, the reason of each that failed, stale loaded
  // details being refreshed in the background (partStale), and live watchers of extra [serverTab, repo] scopes shown
  // on screen outside activeTabs()'s own project (Plan's picker, open Card Inspector, Push & Checks multi-project view).
  const partOut = new Map(), partFailed = new Map(), partStale = new Set(), partWatchers = new Set();
  const partRetry = new Map(), partBuiltAt = new Map();
  // A revision can change during the cooldown and then stay still. Only a visible page asks again.
  function retryParts(now) {
    for (const [key, due] of partRetry) {
      if (due > now) continue;
      const [tab, repo] = key.split(' ');
      if (tab === 'heals' ? !activeTabs().includes('selfheals') : !needRepo(tab, repo)) continue;
      partRetry.delete(key);
      askOne(tab, repo);
    }
  }
  function watchParts(fn) { partWatchers.add(fn); }
  function extraAsks() {
    if (!app.last || !app.last.cut) return [];
    const seen = new Set(), out = [];
    for (const fn of partWatchers) {
      for (const [tab, repo] of fn()) {
        const k = `${tab} ${repo}`;
        if (seen.has(k)) continue;
        seen.add(k);
        out.push([tab, repo]);
      }
    }
    return out;
  }
  // Drops in-flight, failure and asked markers for server tabs covering any part in ids (server restart / full reset):
  // late responses from earlier asks see their token gone and are ignored.
  function dropPartCache(ids) {
    const affected = new Set(Object.entries(PARTS_OF).filter(([, ps]) => ps.some((id) => ids.includes(id))).map(([tab]) => tab));
    for (const k of Array.from(partOut.keys())) if (affected.has(k.split(' ')[0])) partOut.delete(k);
    for (const k of Array.from(partFailed.keys())) if (affected.has(k.split(' ')[0])) partFailed.delete(k);
    for (const k of Array.from(projectAsked)) if (affected.has(k.split(' ')[0])) projectAsked.delete(k);
  }
  // Tabs whose parts are actively needed right now: the tab in view, tabs whose parts it reads (Rules -> Tests),
  // Action Dock tabs (alsoAsks), and Self-heals only for older servers without healsSummary.
  function activeTabs() {
    const tabs = [app.tab, ...readTabs(app.tab), ...(Array.isArray(app.alsoAsks) ? app.alsoAsks : [])];
    if (healsBadgeNeedsFetch(partData('declined'))) tabs.push('selfheals');
    return Array.from(new Set(tabs));
  }
  // Whether project repo's extra copy in part id.others is actively shown right now and must stay visible while
  // refreshing instead of flashing a loading state.
  function needRepo(id, repo) {
    const tabs = activeTabs();
    if (id === 'rules' && tabs.includes('rules')) return true;
    const cur = projectOnly() || param('repo') || partData(id)?.repo;
    if (cur === repo && tabs.some((t) => PART_TABS[t] && PART_TABS[t][1].includes(id))) return true;
    return extraAsks().some(([tab, r]) => r === repo && PARTS_OF[tab].includes(id));
  }
  // Asks for what the tab in view needs and the page does not hold (or holds as stale): from setProject(), setTab(),
  // each snapshot and each incremental panel event. An ask that failed is asked again then.
  function askParts() {
    if (!/^https?:$/.test(window.location.protocol) || typeof window.fetch !== 'function') return;
    activeTabs().flatMap((t) => partsNeeded(t, true)).forEach(([tab, repo]) => askOne(tab, repo));
    extraAsks().forEach(([tab, repo]) => {
      if (partFailed.has(`${tab} ${repo}`)) return;
      if (PARTS_OF[tab].some((id) => {
        const pd = partData(id);
        return !holds(pd, repo) || (pd && pd.repo !== repo && partStale.has(staleKey(id, repo)));
      })) askOne(tab, repo);
    });
    projectWanted.forEach((repo) => askProject(repo));
  }
  // Clears stale markers for every part served by one completed GET /part (tab, repo).
  function clearStale(tab, repo) {
    PARTS_OF[tab].forEach((id) => partStale.delete(staleKey(id, repo)));
  }
  // One ask: the server's tab's parts of project repo, once while its token stays current.
  function askOne(tab, repo) {
    const k = `${tab} ${repo}`;
    if (tab === 'tests' && window.document?.hidden) {
      partRetry.set(k, 0);
      return;
    }
    if (partOut.has(k)) return;
    const token = {};
    partOut.set(k, token); partFailed.delete(k);
    const done = (why) => {
      if (partOut.get(k) !== token) return;
      partOut.delete(k);
      if (why) partFailed.set(k, why);
      else {
        clearStale(tab, repo);
        if (tab === 'overview') projectWanted.delete(repo);
      }
      redrawParts(PARTS_OF[tab]);
      if ((tab === 'tests' || tab === 'heals' || tab === 'bench') && !why) window.ACT_FEEDBACK?.onSnapshot?.();
      const then = projectThen.get(k);
      projectThen.delete(k);
      if (then) then();
    };
    window.fetch(`part?repo=${encodeURIComponent(repo)}&tab=${tab}`).then(async (r) => {
      if (partOut.get(k) !== token) return;
      if (tab === 'tests' || tab === 'heals') {
        const delay = Number(r.headers?.get?.('Retry-After'));
        if (delay > 0) partRetry.set(k, app.now() + delay * 1000);
        else partRetry.delete(k);
        const built = Number(r.headers?.get?.('X-Built-At'));
        if (Number.isFinite(built) && built > 0) partBuiltAt.set(k, built * 1000);
        else partBuiltAt.delete(k);
        if (r.status === 202) {
          partOut.delete(k);
          return;
        }
      }
      if (!r.ok) throw new Error(String(await r.text()).trim() || `the Board answered ${r.status}`);
      const x = await r.json();
      if (partOut.get(k) !== token) return;
      done(keepPart(x, tab, repo));
    }).catch((e) => done(String((e && e.message) || e)));
  }
  // The Board's and Rules' parts of project repo, for a card of it that a panel shows while another project is steered
  // (the Card Inspector, through the Board's cardFoot): asked for as askParts() asks, whatever tab is in view, once a
  // snapshot or invalidated panel rev, so a failed ask is not sent again before the next one; askParts() asks again
  // until the page holds them (projectWanted). Gives back '' while they are asked for (the Board's panels are drawn
  // again with the answer), why the last ask failed, or null with nothing to wait for (the page holds them, the host
  // has no such project, or the page cannot ask: data.js holds every project's). then: called once the ask out ends,
  // as a failed ask changes no part (the caller's own panel is then drawn again).
  const projectAsked = new Set(), projectThen = new Map();  // asks tried in this version; callback when done
  const projectWanted = new Set();  // the projects asked for that the page does not hold yet
  function askProject(repo, then) {
    if (typeof repo !== 'string' || !repo || !app.last || !app.last.cut || !/^https?:$/.test(window.location.protocol) || typeof window.fetch !== 'function') return null;
    const k = `overview ${repo}`;
    if (PARTS_OF.overview.every((id) => holds(partData(id), repo))) { projectWanted.delete(repo); projectThen.delete(k); return null; }
    projectWanted.add(repo);
    if (typeof then === 'function') projectThen.set(k, then);
    if (!projectAsked.has(k)) { projectAsked.add(k); askOne('overview', repo); }
    if (!partOut.has(k)) projectThen.delete(k);
    return partFailed.get(k) || '';
  }
  // Draws again, whole, the panels of the parts ids an ask's answer changed (or that waited for it), and the tabs' marks
  // and the head: a panel of another part is left as it was, so the Self-heals answer leaves the Belt card's issue link
  // that has the focus in place (redrawAll drew every panel whole). The part keeps its rev, so each panel of it on
  // another tab is marked to draw whole when its tab opens.
  function redrawParts(ids) {
    app.hold(`parts:${ids.join(',')}`, () => {
      const from = (id) => ids.some((x) => app.drawsFrom(id, x));  // drawn from one of the parts, or reads one
      panels.forEach((p, id) => { if (from(id)) p.drawn = undefined; });
      const inner = app.holdInner();
      if (app.last) idsOf(app.tab).filter(from).forEach((id) => draw(panels.get(id), app.last.panels[partOf(id)]));
      drawHead();
      drawTabs();
      app.putInner(inner);
      arrangeSoon();
      app.putCutSoon();
    });
  }
  // Puts the answer to one ask into the parts the page holds; gives back what is wrong with it ('' when nothing).
  function keepPart(x, tab, repo) {
    const ps = x && typeof x === 'object' && x.panels && typeof x.panels === 'object' ? x.panels : null;
    if (!ps) return 'the Board sent no parts';
    for (const id of PARTS_OF[tab]) {
      const p = ps[id];
      if (!p || typeof p !== 'object') return `the Board sent no ${id} part`;
      if (p.error) return String(p.error);
      if (!p.data || typeof p.data !== 'object') return `the Board sent no ${id} data`;
      if (id === 'tests') {
        p.data.testsReadAt = x.updatedAt;
        p.data.refreshError = x.refreshError;
        p.data.testsStale = partRetry.has(`tests ${repo}`);
        p.data.testsBuiltAt = partBuiltAt.get(`tests ${repo}`) ?? null;
      } else if (id === 'declined') {
        p.data.healsStale = partRetry.has(`heals ${repo}`);
        p.data.healsBuiltAt = partBuiltAt.get(`heals ${repo}`) ?? null;
        p.data.refreshError = x.refreshError;
      }
      const why = keepOne(id, p.data, repo, true);
      if (why) return why;
    }
    return '';
  }
  // One part of an answer (its data p) into the part id the page holds: declined's Self-heals list, or project repo's
  // part under others. replace: true to overwrite stale carried-forward data. What is wrong with it, or ''.
  function keepOne(id, p, repo, replace = false) {
    const d = partData(id), put = (data) => { app.last.panels[id] = Object.assign({}, app.last.panels[id], { data: Object.assign({}, d, data) }); };
    if (id === 'declined') {
      if (!Array.isArray(p.heals)) return 'the Board sent no Self-heals list';
      if (d && (!own(d, 'heals') || replace)) put({ heals: p.heals, healsMissing: p.healsMissing,
        healsStale: p.healsStale, healsBuiltAt: p.healsBuiltAt, refreshError: p.refreshError });
      return '';
    }
    if (p.repo !== repo) return `the Board sent the ${id} part of another project`;
    if (id === 'tests' && d?.repo === repo) {
      if (p.testsRev || !own(p, 'tests')) return 'the Board sent no Tests list';
      put({ tests: p.tests, testMap: p.testMap, testActions: p.testActions, testsReadAt: p.testsReadAt,
        testsSource: p.testsSource, testsStale: d.testsRev ? p.testsSource !== d.testsRev : p.testsStale,
        testsBuiltAt: p.testsBuiltAt, refreshError: p.refreshError, testsRev: null });
      return '';
    }
    const v = Object.assign({}, p);
    delete v.repos; delete v.others; delete v.modelNames; delete v.openSplits;
    // fromEntries: a key is a key (a project named __proto__ sets no prototype, as Object.assign's would).
    if (d && d.repo !== repo && Array.isArray(d.repos) && d.repos.includes(repo) && (!own(d.others, repo) || replace)) {
      put({ others: Object.fromEntries(Object.entries(d.others && typeof d.others === 'object' ? d.others : {}).concat([[repo, v]])) });
    }
    return '';
  }
  const dataOf = (p) => (p && !p.error && p.data && typeof p.data === 'object' ? p.data : null);
  const subRevOf = (id, scope) => {
    const m = app.last && app.last.partRevs instanceof Map ? app.last.partRevs.get(id) : null;
    return m instanceof Map ? m.get(scope) : undefined;
  };
  // Whether scope of part id did not change between the previous and current event of the same server run: compares
  // per-scope partRevs when present (so unrelated changes to declined.lines or another project never invalidate), and
  // falls back to the panel rev for older servers without partRevs.
  function sameScopeRev(id, scope, wasRev, wasPartRevs, sameRun) {
    if (!sameRun) return false;
    const curSub = subRevOf(id, scope), wasSub = wasPartRevs instanceof Map ? wasPartRevs.get(scope) : undefined;
    if (curSub) return wasSub === curSub;
    const curRev = app.last && app.last.revs instanceof Map ? app.last.revs.get(id) : undefined;
    return Boolean(curRev && wasRev === curRev);
  }
  // Invalidates cached ask state for one (tab, repo) or every repo of a tab: drops any superseded in-flight token so
  // its late response cannot overwrite a newer rev, and clears failure/asked markers so the scope fetches fresh data.
  function invalidateKey(k) {
    partOut.delete(k);
    partFailed.delete(k);
    projectAsked.delete(k);
  }
  function invalidatePart(id, repo) {
    const tabs = Object.entries(PARTS_OF).filter(([, ps]) => ps.includes(id)).map(([tab]) => tab);
    if (repo) tabs.forEach((tab) => invalidateKey(`${tab} ${repo}`));
    else {
      const match = (k) => tabs.includes(k.split(' ')[0]);
      Array.from(new Set([...partOut.keys(), ...partFailed.keys(), ...projectAsked])).filter(match).forEach(invalidateKey);
    }
  }
  // Reconciles loaded Self-heals details from wasPart into app.last.panels.declined.
  function reconcileDeclined(d, old, wasRev, wasPartRevs, sameRun) {
    if (!d || own(d, 'heals')) { partStale.delete('declined'); return; }
    const unchanged = sameScopeRev('declined', 'heals', wasRev, wasPartRevs, sameRun);
    const fresh = !partStale.has('declined') && unchanged;
    if (old && Array.isArray(old.heals)) {
      if (fresh) {
        // Like serve_rows, only advance the read time of confirmed entries, never a stale /part reply.
        if (d.healParts && !old.healsStale) {
          const times = new Map(d.healParts.map((x) => [x.repo, x.readAt]));
          const heals = old.heals.map((x) => ({ ...x, readAt: times.get(x.repo) }));
          keepOne('declined', { ...old, heals }, '', true);
        } else keepOne('declined', old, '', true);
        return;
      }
      if (activeTabs().includes('selfheals')) { keepOne('declined', old, '', true); partStale.add('declined'); }
      else partStale.delete('declined');
      if (!unchanged) invalidatePart('declined', null);
    } else if (!fresh) {
      partStale.delete('declined');
      invalidatePart('declined', null);
    }
  }
  // Reconciles loaded extra details (declined.heals or PROJECT_PARTS others) from wasPart into app.last.panels[id]:
  // unchanged scopes stay fresh with zero re-fetch; invalidated scopes that are actively shown stay visible while
  // refreshing in the background (partStale); invalidated unused scopes are dropped so stale data is never shown.
  function reconcilePart(id, wasPart, wasRev, wasPartRevs, sameRun) {
    const d = partData(id), old = dataOf(wasPart);
    if (id === 'declined') { reconcileDeclined(d, old, wasRev, wasPartRevs, sameRun); return; }
    if (!d) { for (const sk of Array.from(partStale)) if (sk.startsWith(`${id} `)) partStale.delete(sk); return; }
    const repos = Array.isArray(d.repos) ? d.repos : [];
    for (const sk of Array.from(partStale)) {
      if (sk.startsWith(`${id} `) && (!repos.includes(sk.slice(id.length + 1)) || (sk === staleKey(id, d.repo) && !d.testsRev))) partStale.delete(sk);
    }
    const oldMap = new Map();
    if (old) {
      if (typeof old.repo === 'string' && old.repo) {
        // Carry only the loaded part. The pending revision belongs to the incoming summary.
        if (!old.testsRev) oldMap.set(old.repo, old);
        else if (old.tests) oldMap.set(old.repo, { ...old, testsRev: null });
      }
      if (old.others && typeof old.others === 'object') Object.entries(old.others).forEach(([r, v]) => { if (v && typeof v === 'object' && !v.testsRev) oldMap.set(r, v); });
    }
    repos.forEach((r) => {
      if (typeof r !== 'string') return;
      if (r === d.repo && !(id === 'tests' && d.testsRev)) return;
      const sk = staleKey(id, r), unchanged = sameScopeRev(id, r, wasRev, wasPartRevs, sameRun);
      const fresh = !partStale.has(sk) && unchanged;
      if (oldMap.has(r) && fresh) { keepOne(id, oldMap.get(r), r, true); return; }
      if (!fresh) {
        if (oldMap.has(r) && needRepo(id, r)) {
          keepOne(id, oldMap.get(r), r, true);
          if (r === d.repo) partData(id).testsRev = d.testsRev;
          partStale.add(sk);
        }
        else partStale.delete(sk);
        if (!unchanged) invalidatePart(id, r);
      }
    });
  }
  // Removes stale carried-forward details that are no longer actively needed (or belong to dropRepo, which just became
  // the active project and must not render stale cached data while its fresh data loads).
  function pruneStale(dropRepo) {
    if (!app.last || !app.last.cut) return;
    for (const repo of Array.from(projectWanted)) {
      if (repo === dropRepo || !needRepo('board', repo)) projectWanted.delete(repo);
    }
    if (!partStale.size) return;
    if (partStale.has('declined') && !activeTabs().includes('selfheals')) {
      const d = partData('declined');
      if (d && own(d, 'heals')) {
        const next = Object.assign({}, d);
        delete next.heals;
        app.last.panels.declined = Object.assign({}, app.last.panels.declined, { data: next });
      }
      partStale.delete('declined');
    }
    for (const sk of Array.from(partStale)) {
      if (sk === 'declined') continue;
      const sp = sk.indexOf(' '), id = sk.slice(0, sp), repo = sk.slice(sp + 1);
      if (repo !== dropRepo && needRepo(id, repo)) continue;
      const d = partData(id);
      if (id === 'tests' && d?.repo === repo && d.testsRev) {
        d.tests = null;
        d.testActions = null;
      }
      if (d && d.others && typeof d.others === 'object' && own(d.others, repo)) {
        const nextOthers = Object.fromEntries(Object.entries(d.others).filter(([r]) => r !== repo));
        app.last.panels[id] = Object.assign({}, app.last.panels[id], { data: Object.assign({}, d, { others: nextOthers }) });
      }
      partStale.delete(sk);
    }
  }
  // A new snapshot reconciles loaded details against the previous snapshot: on the same server run, unchanged scopes
  // stay fresh and failed asks clear so offline failures retry; on a new server run (restart), old in-flight requests
  // are cancelled while actively shown details stay visible until fresh /part replies arrive.
  function keepAsked(was) {
    // Polls have no server revision counters. Save the compact tokens before merging loaded parts.
    const tests = partData('tests'), heals = partData('declined')?.healParts;
    const poll = !app.last.cut && (tests?.testsRev || heals);
    if (poll) {
      app.last.partRevs = new Map();
      if (tests?.testsRev) app.last.partRevs.set('tests', new Map([tests, ...Object.values(tests.others || {})].map((t) => [t.repo, t.testsRev])));
      if (heals) app.last.partRevs.set('declined', new Map([['heals', JSON.stringify(heals.map((x) => [x.repo, x.rev]))]]));
    }
    const sameRun = Boolean(was && (poll ? !was.cut : app.last.cut && app.last.run && was.run === app.last.run));
    if (!sameRun) {
      dropPartCache(CACHE_PARTS);
      if (!was || (!app.last.cut && !poll)) { partStale.clear(); projectWanted.clear(); return; }
    } else {
      partFailed.clear();
      projectAsked.clear();
    }
    const ids = poll ? app.last.partRevs.keys() : CACHE_PARTS;
    for (const id of ids) reconcilePart(id, was.panels[id], was.revs.get(id), was.partRevs && was.partRevs.get(id), sameRun);
  }
  // An incremental panel event replaced app.last.panels[id]: reconcile loaded Self-heals or multi-project details
  // (keeping unchanged scopes fresh, keeping actively shown invalidated scopes visible while refreshing, dropping
  // unused stale scopes) and start any needed background fetches.
  function panelUpdated(id, wasPart, wasRev, wasPartRevs) {
    if (!app.last || !app.last.cut || !CACHE_PARTS.includes(id)) return;
    reconcilePart(id, wasPart, wasRev, wasPartRevs, Boolean(app.last.run));
    askParts();
  }
  // Whether part id the page holds lacks the project in view (a snapshot of another, before GET part answers): what
  // shows that project or acts on it (the Rules' setup, a tab's mark) waits, as its panels do.
  const lacks = (id) => Boolean(app.last && app.last.cut) && !holds(partData(id), projectOnly() || param('repo'));
  // What a panel shows while its tab waits for an ask: null when it waits for none; else {failed: the reason, or null
  // while the ask is out}. A panel of a part the tab does not ask for never waits.
  function waiting(mod) {
    if (mod.id === 'selfheals') {
      const repo = projectOnly();
      const missing = partData('declined')?.healsMissing?.find((x) => x.repo === repo);
      if (missing) return { failed: missing.error };
    }
    const at = PART_TABS[tabOf(mod.id)];
    if (!at || !at[1].includes(partOf(mod.id))) return null;
    const keys = partsNeeded(tabOf(mod.id)).map(([tab, r]) => `${tab} ${r}`);
    return keys.length ? { failed: keys.map((k) => partFailed.get(k)).find(Boolean) || null } : null;
  }
  // The project each snapshot and incremental panel event of the live feed holds the parts of: the address filter
  // (?project=), or the steered project (?repo=) on pages with a project choice (app.steers); read from the
  // address alone, as the project list comes with the first snapshot. The server gives the steered project for none or
  // for a name it does not hold.
  const feedRepo = () => param('project') || (app.steers ? param('repo') || '' : '');
  let feedFor = '';  // the project of the feed the page has (app.feed)
  function feedAsk() { feedFor = feedRepo(); return feedFor; }
  // A connecting or open socket still streams the previous project's panels until we replace it.
  function refollow() {
    const next = feedRepo();
    if (feedFor !== next) {
      const active = projectOnly() || param('repo');
      if (active) projectWanted.delete(active);
      pruneStale(active);
    }
    const es = app.feed;
    if (!es || feedFor === next) return;
    es.close(); app.feed = null; follow();
  }
  // The filter set from the machine head: one project (the Board and the Rules tab show it too), or every project (null).
  function setProject(repo) {
    if (repo !== param('repo')) params({ plan: null });  // a plan link not answered yet names a plan of the project left
    params(repo ? { project: repo, repo } : { project: null, repo: null });  // every project: no ?repo= kept to name one
    window.DASH_APP.showChanged?.(repo);  // Needs you ends a walk-through of another project (panels/needs.js)
    refollow();  // resubscribe the live feed to the project now in view (healthy or reconnecting)
    askParts();
    redrawAll();
    say(repo ? `Showing ${repo} only` : 'Showing every project');
  }
  function setProjectSort(on) {
    params({ psort: on ? '1' : null });
    redrawAll();
    say(on ? 'Sorted by project' : 'Not sorted by project');
  }
  // A row's project, as a tag with the project's own colour (its place among the host's projects) beside its name:
  // never colour alone.
  function tag(repo) {
    const el = h('span', 'project-tag', repo), i = repoNames().indexOf(repo);
    if (i >= 0) el.dataset.hue = String(i % 5);
    el.dataset.project = String(repo);
    return el;
  }
  // While a project's snapshot is behind its card records (a part's behind, [{repo, at}]: its recordsNewer), what a
  // panel shows of that project is as of when the snapshot was made: one line a project under it (el) says so, "As of
  // <time>, the belt has changed since." The line goes once no project is behind. It is last in el but for the help
  // lines the page put after it (helpLine), which stay.
  function behind(el, list) {
    const xs = (Array.isArray(list) ? list : []).filter((b) => b && typeof b.repo === 'string');
    let box = el.querySelector(':scope > .behind');
    if (!xs.length) { if (box) box.remove(); return; }
    const said = xs.map((b) => [b.repo, b.notice ? `Data from ${when(b.at)}, ${b.notice}` : `As of ${when(b.at)}, the belt has changed since.`]), key = JSON.stringify(said);
    if (!box) { box = h('div', 'behind'); box.setAttribute('role', 'status'); }
    if (box.key !== key) { box.key = key; box.replaceChildren(...said.map(([r, t]) => { const p = h('p', 'hint'); p.append(tag(r), ` ${t}`); return p; })); }
    let last = el.lastElementChild;
    while (last && last !== box && helpLine(last)) last = last.previousElementSibling;
    if (last !== box) el.append(box);
  }
  // What needs attention on a tab: each of its panels may say how many things (attention(data) of its module).
  // keep(id): the panels counted (index.html counts each destination of a tab apart: parts/ct-shell.js); with none,
  // all of the tab's.
  function attention(t, keep) {
    if (!app.last || !app.last.panels) return 0;
    return Array.from(modules).reduce((n, [id, mod]) => {
      const p = mod.part || id, part = app.last.panels[p];
      if (mod.tab !== t || (keep && !keep(id)) || typeof mod.attention !== 'function' || !part || !part.data || typeof part.data !== 'object' || lacks(p)) return n;
      try { const k = Number(mod.attention(shownData(mod, part.data))); return n + (Number.isFinite(k) && k > 0 ? k : 0); } catch { return n; }
    }, 0);
  }
  // A tab whose count is not of things that need the owner: what its count is of, for the tab's spoken name.
  const COUNTED = { selfheals: (n) => `${n} ${n === 1 ? 'entry' : 'entries'} on the list` };
  // The spoken name of a tab (or a index.html destination) named name, on tab t, with count n.
  const countSaid = (name, t, n) => (!n ? name : COUNTED[t] ? `${name}: ${COUNTED[t](n)}` : `${name}: ${n} ${n === 1 ? 'thing needs' : 'things need'} attention`);
  // The tab in view: its panels are put in the page and drawn from the last data; the other tab's are taken out.
  // set: params() for the tab's own new address (address()), as a one-time ask: Back then returns to an address with
  // no ask, which a later visit of the tab would read again. Only a push takes set.
  function setTab(t, push, set) {
    if (!TABS.some((x) => x[0] === t)) return;
    if (push) address(t, true, set);
    try { window.localStorage.setItem(TAB_KEY, t); } catch { /* the tab then lasts for this visit */ }
    if (t === app.tab) return;
    app.tab = t;
    pruneStale(null);
    askParts();
    app.grid.classList.remove('fresh');
    applyLayout();
    if (app.last) idsOf(app.tab).forEach((id) => draw(panels.get(id), app.last.panels[partOf(id)]));
    else if (!app.loaded && app.failedLoads) idsOf(app.tab).forEach((id) => draw(panels.get(id), { error: NOTHING, data: null }));
    // The head and its overlays again: an overlay hides over a tab that shows the project choice (the Rules' setup).
    drawHead();
    arrange();
    say(`${TABS.find((x) => x[0] === t)[1]} tab`);
  }
  // text: a string, drawn as it is; or a list of lines, each drawn with its own code spans (`x`) as code (fill,
  // app-text.js) and joined by " · ": a code span never runs from one line into the next. The title has the lines
  // without their backticks. output: the lines are what a command said (fill's output).
  const tipLine = (s, output) => fill(h('span'), s, null, new Set(), 'tip', false, undefined, output);
  function tip(el, text, output = false) {
    const lines = Array.isArray(text) ? text.filter((s) => typeof s === 'string' && s) : null;
    const plain = lines ? lines.map((s) => tipLine(s, output).textContent).join(' · ') : text;
    // Written only when it differs: a draw sets the same tip again on each refresh (the head's tiles, a card's steps).
    setAttr(el, 'title', plain || null); setData(el, 'tip', plain || null);
    setData(el, 'tipLines', lines && lines.length ? JSON.stringify(lines) : null);
    setData(el, 'tipOutput', output && lines && lines.length ? '1' : null);
    if (el === app.tipAt) { if (plain) openTip(el); else closeTip(); }
    return el;
  }
  function tipBox() {
    let box = byId('tip');
    if (!box) { box = h('div', 'tip-pop'); box.id = 'tip'; box.setAttribute('role', 'tooltip'); box.hidden = true; doc.body.append(box); }
    return box;
  }
  function closeTip() {
    if (!app.tipAt) return;
    app.tipAt.removeAttribute('aria-describedby');
    app.tipAt = null;
    tipBox().hidden = true;
  }
  // Each value written only when it differs: a draw that sets an open tip's item to the same tip (tip()) opens it again.
  function openTip(el) {
    const box = tipBox(), lines = el.dataset.tipLines, output = Boolean(el.dataset.tipOutput);
    const of = lines ? `${output ? 'output' : 'lines'}:${lines}` : `text:${el.dataset.tip}`;
    if (box.dataset.of !== of) {
      if (lines) box.replaceChildren(...JSON.parse(lines).flatMap((s, i) => (i ? [' · ', tipLine(s, output)] : [tipLine(s, output)])));
      else setText(box, el.dataset.tip);
      box.dataset.of = of;
    }
    setHidden(box, false);
    placeTip(el);
    setAttr(el, 'aria-describedby', box.id);
    app.tipAt = el;
  }
  // Under the item, inside the window's width. arrange() places it again, as a draw can move a kept item (a new row
  // above it).
  function placeTip(el) {
    const box = tipBox(), r = el.getBoundingClientRect(), room = doc.documentElement.clientWidth;
    setStyle(box, 'left', `${Math.max(8, Math.min(r.left, room - box.offsetWidth - 8)) + window.scrollX}px`);
    setStyle(box, 'top', `${r.bottom + 4 + window.scrollY}px`);
  }
  function wireTips() {
    doc.addEventListener('click', (e) => {
      const el = e.target && e.target.closest ? e.target.closest('[data-tip]') : null;
      if (!el) { closeTip(); return; }
      const ctl = el.parentElement && el.parentElement.closest('a, button');
      if (ctl) { e.preventDefault(); e.stopPropagation(); }
      const again = el === app.tipAt;
      closeTip();
      if (!again) openTip(el);
    }, true);
    doc.addEventListener('keydown', (e) => { if (e.key === 'Escape') closeTip(); });
    // A lint command's name shows its whole command when the keyboard reaches it (a click already does, and a mouse
    // press would open and close it at once, so only a keyboard focus counts).
    doc.addEventListener('focusin', (e) => {
      const el = e.target && e.target.closest ? e.target.closest('.lint-cmd-word[data-tip]') : null;
      const keyboard = () => { try { return el.matches(':focus-visible'); } catch { return true; } };
      if (el && keyboard() && el !== app.tipAt) { closeTip(); openTip(el); }
    });
    doc.addEventListener('focusout', (e) => { if (e.target === app.tipAt && e.target.classList.contains('lint-cmd-word')) closeTip(); });
  }

  // ---- one panel's frame ----
  function tool(cls, label, glyph, onClick) {
    const b = h('button', `tool ${cls}`);
    b.type = 'button'; b.setAttribute('aria-label', label); b.title = label;
    if (glyph) b.append(icon(glyph));
    b.addEventListener('click', onClick);
    return b;
  }
  function skeleton() {
    const el = h('div', 'skeleton');
    el.setAttribute('aria-hidden', 'true');
    el.append(h('span', 'bar w60'), h('span', 'bar w90'), h('span', 'bar w75'));
    return el;
  }
  // Where Conveyor runs, as the page says it (#112): "the build machine" only when the host file sets one up (Health's
  // host.local is not true). On one machine, and before any data has loaded, the page names no build machine.
  function remote() {
    const host = app.last && app.last.panels && app.last.panels.health && app.last.panels.health.data && app.last.panels.health.data.host;
    return !!(host && typeof host === 'object' && host.local !== true);
  }
  const machineWord = () => (remote() ? 'the build machine' : 'this machine');
  // Who answers a press: the build machine, where the action runs over SSH, or on one machine the Board itself.
  const answerer = () => (remote() ? 'the build machine' : 'the Board');
  // A read that failed says what is not seen and the one thing to try (text: retryText() for what Conveyor sends);
  // the reader's own reason, which names files and internal parts, only on tap: on one machine, that reason is what
  // to correct. A note in the panel, or a state's detail (draw()). The text sends the owner to the panel's own
  // restart button (restartHere()), which the panel shows next to it (#115): the head's shows only at a fault.
  const retryText = () => (remote() ? 'Make sure that the build machine is on. Then press Restart the Board\'s feed in this panel.'
    : 'Press Restart the Board\'s feed in this panel. If this continues, the details say what to correct.');
  // A "Restart the Board's feed" button for a text that tells the owner to press it: progress and result show
  // through ACT_FEEDBACK on the button and in the shared toast. A restart costs the collector's time: a second click.
  let restartSeq = 0;
  function restartHere(scope) {
    const focus = scope ? `panel-restart:${scope}` : `panel-restart:${++restartSeq}`;
    const box = h('span', 'restart-here'), b = h('button', 'btn btn-quiet', 'Restart the Board\'s feed');
    b.type = 'button'; b.dataset.act = 'restart'; b.dataset.focus = focus;
    twice(b, 'spend', 'Click again to restart the Board\'s feed', () => {
      restart({ btn: b, focus, page: 'Board' });
    });
    box.append(b);
    window.ACT_FEEDBACK?.apply(b, 'feed-restart');
    return box;
  }
  // Whether a panel of the tab in view, Health aside, could not read or draw its data (an error, or a note over the
  // data it read last). Health's Data row shows its restart then (ctx.faults()), and is drawn again when it changes.
  // A collapsed panel not drawn yet (dirty: app-feed.js, defer) has its fault in q.fault, from the part it was given.
  let faultsShown = false;
  const panelFaults = () => Array.from(panels.values()).some((q) => q.mod.id !== 'health' && tabOf(q.mod.id) === app.tab && (q.dirty ? !!q.fault : (q.state === 'error' || !!q.note)));
  function faultsChanged() {
    const f = panelFaults(), hp = panels.get('health');
    if (f === faultsShown) return;
    faultsShown = f;
    if (hp && hp.state === 'ready' && tabOf('health') === app.tab && app.last) { hp.drawn = undefined; draw(hp, app.last.panels[partOf('health')]); }
  }
  const details = (raw) => (raw ? `Details: ${raw}` : '');
  function unread(text, raw) { return tip(h('p', 'warn-note', text), details(raw)); }
  function stateBlock(kind, title, detail) {
    const el = h('div', `state state-${kind}`);
    el.append(icon(kind === 'error' ? 'bad' : kind === 'pick' ? 'info' : 'ok'), h('p', 'state-title', title));
    if (detail) el.append(h('p', 'state-detail', detail));
    return el;
  }
  // Last, so that every name above is set before app.js reads what this part gives back.
  window.DASH_APP.core((given) => {
    app = given;
    app.bind(bindNames);
    window.DASH_APP.healsSummaryCount = healsSummaryCount;
    window.DASH_APP.watchParts = watchParts;
    window.DASH_APP.pruneStale = () => pruneStale(null);
    return { params, setParams, redrawAll, param, projectOnly, tip, histDue, olderShown, readHistory, patched, placeTip, attention, countSaid, repoNames, machinePart, partData, holdsOne,
      setTab, pickRepo, project, projectSort, tag, behind, tool, skeleton, machineWord, machineState, answerer, retryText,
      restartHere, panelFaults, details, unread, stateBlock, withOlder, shownData, byProject, healsSummary, healsSummaryCount, healsBadgeNeedsFetch, needsPick, pickKey, pickBlock, remote, faultsChanged, setProject,
      setProjectSort, closeTip, tabFromAddress, anchored, address, wireTips, joined, askParts, retryParts, askProject, waiting, keepAsked, panelUpdated, lacks, feedAsk, refollow, watchParts, pruneStale,
      askRules(repo, retry) {
        const why = partFailed.get(`rules ${repo}`);
        if (why && !retry) return why;
        askOne('rules', repo);
        return '';
      },
      askTests(repo) { if (repo) askOne('tests', repo); },
      askHeals(repo) { if (repo) askOne('heals', repo); },
      get histVer() { return histVer; }, get histError() { return histError; } };
  });
})();

// SPDX-License-Identifier: Apache-2.0
// The Benchmarks tab (#326; rebuilt to the owner's approved mockup, #1177): SWE-bench Verified runs (`conveyor.sh bench
// swe`) and their arms, on a tab of its own after Tests, for one project at a time. The snapshot's part holds the run in
// progress, the versions and the drift watch; the runs, the arms, each results key's figures and the pinned task order
// (GET bench?repo=…: `bench swe history`) and a run's tasks (GET bench?repo=…&run=…: `bench swe show <run>`) are read
// from the page server when shown, and read again when the run in progress moves on.
// Seven pages, picked from the row of page buttons at its top, each with the question it answers and a verdict first:
//   Scoreboard (parts/bench-score.js): each arm's ended runs on its results key, judged on the tasks every arm graded (the noise of
//     sqrt(2n) tasks), with the run history folded at its foot (Archive, Restore, Delete).
//   Versions and Compare (parts/bench-versions.js): the Conveyor arm's resolve rate by engine version, the drift watch and
//     the tasks that flipped; any two arms or versions head to head.
//   Live run, Task and Task map (parts/bench-run.js): the run that goes now (else the last run), one task across every
//     arm, and every task of the set by repository.
//   Plan a run (parts/bench-plan.js): the question first, then the arms, the tasks and the cost; Start.
// This file holds what the pages share: the reads, the actions (POST control {action: bench}, an admin's: the server
// refuses a member), the study (studyOf), the figures of a cell and the page's building blocks. A figure a result has
// not kept (one kept before the grade's report was, #1176) shows "not kept", never 0. The page shown, the task of the
// Task page and Compare's two sides are kept in the address (?view=, ?task=, ?cmpa=, ?cmpb=), so a reload, a link,
// Back and a return to the tab show them again. With no page in the address, the tab opens on the Live Run when a run
// goes, else on the Scoreboard. The page names are the mockup's (Control Tower v2's view ribbon names them too).
(function () {
  'use strict';
  const PAGES = window.DASH_BENCH_PAGES;  // panels/index.js: [key, label] a page, which the v2 ribbon shows too
  const B = {
    el: null, ctx: null, d: null, repo: undefined,
    page: 'score',
    hist: null,         // the history read: {repo, stamp, busy, data, error, read (when it ended, by the Board's clock)}
    runs: new Map(),    // each run's tasks read, by `${repo}|${id}`: {stamp, busy, data, error}
    task: null,         // the task the Task page shows (null: the first shared task)
    from: null,         // the page the task was opened from, which the Task page's Back button opens (null: the Scoreboard)
    sel: [],            // the runs ticked in the run history
    cmp: { a: '', b: '', n: 0 },   // Compare's two sides, and how many times they changed (a diff that failed is asked again once after a change; a change of project and back keeps it: keptOf); at: the address's sides last read (fromAddr)
    diffs: new Map(),   // each pair of results keys' diff (`bench swe diff`) of the project shown (keptOf), asked once while the Board is open and again when a later run adds a flipped task, a pair asked again once a run deleted took results under one of its keys (parts/bench-versions.js)
    kept: new Map(),    // each project's diffs, its history as last read and Compare's change count (cmp.n), by its name: a change of project and back keeps them (keptOf)
    plan: null,         // Plan a run: the question, the tasks and the arms ticked
    by: 'all',          // what the Task map is coloured by
    folds: new Set(),   // the folds opened (fold), by their key, so a redraw keeps them open
    busy: false, held: false, late: false, keep: null,
    checks: false,      // a check was sent and no read of the arms has answered since: the arms are read again until one does
    landed: false,      // the page the tab opens on was chosen for this showing of the tab
    seen: null,         // the address's place in Back, view, task and sides as this panel last read or wrote them (seenNow)
    said: new Map(),    // each action's answer, by its key: {text, tone}, shown beside that action (saidAt)
  };
  function planNew() { return { q: 'better', n: 50, arms: null }; }
  B.plan = planNew();
  const num = (v) => (typeof v === 'number' && Number.isFinite(v) ? v : null);
  const list = (v) => (Array.isArray(v) ? v : []);
  const obj = (v) => (v && typeof v === 'object' && !Array.isArray(v) ? v : null);
  const plural = (k, one, many) => `${k} ${k === 1 ? one : many || `${one}s`}`;
  const NOT_KEPT = 'not kept';
  const pct = (x) => (num(x) === null ? NOT_KEPT : `${Math.round(x * 100)}%`);
  const usd = (x) => (num(x) === null ? 'not priced' : `$${x >= 100 ? x.toFixed(0) : x.toFixed(2)}`);
  const fmtMin = (m) => (num(m) === null ? NOT_KEPT : m >= 90 ? `${(m / 60).toFixed(1)} h` : `${Math.round(m)} min`);
  const kTok = (t) => (num(t) === null ? NOT_KEPT : t >= 1e6 ? `${(t / 1e6).toFixed(1)}M` : `${Math.round(t / 1e3)}k`);
  // The 95% range of k of n (Wilson), and the noise of docs/benchmarks.md: with n shared tasks, a difference under about
  // sqrt(2n) tasks is run-to-run noise.
  function wilson(k, n) {
    if (!n) return [0, 1];
    const z = 1.96, p = k / n, d = 1 + z * z / n, c = p + z * z / (2 * n), m = z * Math.sqrt(p * (1 - p) / n + z * z / (4 * n * n));
    return [Math.max(0, (c - m) / d), Math.min(1, (c + m) / d)];
  }
  const noise = (n) => Math.sqrt(2 * n);
  // The noise in whole tasks, as the engine says it (bench/swe.sh SWE_NOISED): sqrt(2n) rounded up, at most n.
  const noised = (n) => Math.min(Math.ceil(noise(n)), n);
  const noiseSaid = (n) => String(noised(n));
  const told = (d, n) => n > 0 && Math.abs(d) >= noised(n);
  // The noise as a share of n tasks, in whole points: rounded up where a gap of it "shows" (rounded down, a gap of it
  // can be under the noise: 6% of 500 is 30 tasks, under 32), rounded down where arms "closer than" it share a tier.
  const noisePct = (n, down) => `${(down ? Math.floor : Math.ceil)(noised(n) * 100 / n)}%`;
  const median = window.DASH_APP.median;
  const mean = (xs) => (xs.length ? xs.reduce((a, b) => a + b, 0) / xs.length : null);
  // f of each cell, or null (not kept) when one cell has not kept it.
  function kept(cells, f) { const v = cells.map(f); return v.some((x) => x === null || x === undefined) ? null : v; }
  const sum = (xs) => (xs === null ? null : xs.reduce((a, b) => a + b, 0));

  // ---- a cell of `bench swe show` (one arm on one task) ----
  // Its result: yes (resolved), no (graded, not resolved), nr (not run), or null (no result yet).
  const said = (c) => (!obj(c) ? null : c.result === 'resolved' || c.resolved === true ? 'yes' : typeof c.result === 'string' && c.result.startsWith('not run') ? 'nr' : c.result || c.resolved === false ? 'no' : null);
  const graded = (c) => ['yes', 'no'].includes(said(c));
  // A cost `bench swe` recorded: {usd, state}, known, estimate (an agent arm's tokens at its model's list price), partial
  // or unknown; anything else (a result from before costs were recorded) is unknown, never $0.
  const costOf = (c) => { const o = obj(c); return o && ['known', 'estimate', 'partial'].includes(o.state) && num(o.usd) !== null ? { usd: o.usd, state: o.state } : { usd: null, state: 'unknown' }; };
  // A cost as a cell shows it: the figure alone, as the mockup does; a partial one says partial under it, as the figure
  // is not the whole cost.
  const costSaid = (c) => { const k = costOf(c); return k.state === 'partial' ? sub(usd(k.usd), 'partial') : usd(k.usd); };
  // The cost of several cells: usd null when one is not priced in whole (a total that left it out would read as the whole).
  function costSum(cells) {
    let total = 0, est = false;
    for (const c of cells) {
      const k = costOf(c.cost);
      if (k.state !== 'known' && k.state !== 'estimate') return { usd: null, est };
      total += k.usd; est = est || k.state === 'estimate';
    }
    return { usd: total, est };
  }
  // The steps of a Conveyor arm's card that tell where two runs went apart (bench/swe.sh SWE_STAGE), and the stage each is.
  const SEQ = ['build', 'review', 'fix', 'rebase', 'test', 'landed', 'blocked'];
  const STAGE_SAID = { build: 'build', review: 'review', fix: 'fix round', test: 'test step', land: 'landing' };
  function stageOf(s) {
    if (s.step === 'blocked') { const m = /^(build|review|fix|test|land)/.exec(String(s.reason || '')); return m ? m[1] : 'land'; }
    return s.step === 'landed' ? 'land' : s.step === 'rebase' ? 'fix' : s.step;
  }
  // The first step where two runs of a task went apart, as `bench swe diff` finds it: build when their steps are the same.
  function apart(a, b) {
    const x = list(a).filter((s) => obj(s) && SEQ.includes(s.step)), y = list(b).filter((s) => obj(s) && SEQ.includes(s.step));
    for (let i = 0; i < Math.max(x.length, y.length); i += 1) {
      if (!x[i] || !y[i] || x[i].step !== y[i].step || x[i].result !== y[i].result) return STAGE_SAID[stageOf(x[i] || y[i])] || 'build';
    }
    return 'build';
  }
  // Where a Conveyor arm's unresolved task first went wrong, read from its card's steps: test step (a test step failed,
  // also when the card was blocked after its fix round), blocked (never landed, with no test step failed), build (no
  // change to review), fix round (a fix round changed it and it is still wrong), else review (a review passed a wrong
  // change). null when the result keeps no steps.
  function lossOf(c) {
    const steps = list(c && c.steps).filter(obj);
    if (!steps.length) return null;
    if (steps.some((s) => s.step === 'test' && s.result === 'fail')) return 'test step';
    if (steps.some((s) => s.step === 'blocked')) return 'blocked';
    if (!steps.some((s) => s.step === 'review')) return 'build';
    return steps.some((s) => s.step === 'fix') ? 'fix round' : 'review';
  }
  // The hidden tests of a cell: [failToPass passed, of, passToPass passed, of], or null when its grade is not kept.
  function testsOf(c) {
    const t = obj(c && c.tests), f = obj(t && t.failToPass), p = obj(t && t.passToPass);
    if (!f || !p || num(f.passed) === null || num(p.passed) === null) return null;
    return [f.passed, f.passed + (num(f.failed) || 0), p.passed, p.passed + (num(p.failed) || 0)];
  }
  const testsSaid = (c) => { const t = testsOf(c); return t ? `${t[0]} of ${t[1]} fail-to-pass · ${t[2]} of ${t[3]} pass-to-pass` : NOT_KEPT; };
  // A file of a patch is a test file as docs/benchmarks.md says: under a test or tests folder, or test_*.py, *_test.py, conftest.py.
  const isTest = (p) => /(^|\/)tests?\//.test(p) || /(^|\/)(test_[^/]*\.py|[^/]*_test\.py|conftest\.py)$/.test(p);
  // A cell's lines: {code: [added, removed], test, files}, from its measures, else from the patch it keeps; null when neither is kept.
  function linesOf(c) {
    const m = obj(c && c.measures);
    if (m && num(m.codeAdded) !== null) return { add: m.codeAdded, del: num(m.codeRemoved) || 0, test: num(m.testAdded) || 0, files: num(m.files) || 0 };
    if (!Array.isArray(c && c.patch)) return null;
    const code = c.patch.filter((f) => !isTest(String(f.path))), tests = c.patch.filter((f) => isTest(String(f.path)));
    const add = (fs, k) => fs.reduce((x, f) => x + (num(f[k]) || 0), 0);
    return { add: add(code, 'added'), del: add(code, 'removed'), test: add(tests, 'added'), files: c.patch.length };
  }

  // ---- an arm as a run's column names it ----
  const commit7 = (c) => String(c.engine || '').slice(0, 7);
  const isConveyor = (c) => c.kind === 'conveyor' || c.arm === 'conveyor';
  // A version (v1.9.0), main with its commit, or the commit alone for a run of no version named (a commit that may not
  // be main's tip); not kept when neither is kept.
  const verOf = (c) => (c.version === 'main' ? `main ${commit7(c)}`.trim() : c.version ? `v${String(c.version).replace(/^v/, '')}` : commit7(c) || NOT_KEPT);
  function colName(c) {
    const label = c.label || c.arm || '?';
    if (isConveyor(c) || c.engine) return `${label} ${verOf(c)}`;
    return `${label}${c.model && c.key && c.key !== c.arm && !label.includes(c.model) ? ` (${c.model})` : ''}`;
  }
  // Each arm its own colour, the same on every page whatever arms are beside it (the mockup's): the Conveyor arm the
  // first series, another Conveyor arm the sixth, Claude alone the fourth, Claude then a review the third, a Codex arm
  // the second, Caveman the seventh, and any other arm (Claude with a plugin or method) the fifth.
  const SERIES = { conveyor: 1, solo: 4, 'solo-review': 3, caveman: 7 };
  const seriesOf = (a) => SERIES[a.arm] || (isConveyor(a) ? 6 : /^codex/.test(String(a.arm)) ? 2 : 5);
  function paint(arms) { arms.forEach((a) => { a.s = seriesOf(a); }); return arms; }

  // ---- the page's building blocks ----
  function h(tag, cls, text) { return B.ctx.h(tag, cls, text); }
  const chip = (word, tone) => B.ctx.chip(word, tone);
  function button(text, cls, act, label, fn) {
    const b = h('button', `btn ${cls || ''}`.trim(), text);
    b.type = 'button'; b.dataset.act = act; b.setAttribute('aria-label', label || text);
    b.addEventListener('click', (e) => { if (b.disabled || e.currentTarget?.dataset?.afRetry) return; fn(e); });
    return b;
  }
  const add = (el, x) => { [].concat(x).forEach((v) => { if (v !== null && v !== undefined && v !== '') el.append(v); }); return el; };
  // The line under the page row: the question the page answers, and how it answers it.
  function answers(q, how) {
    const p = h('p', 'bench-answers');
    p.append(h('b', null, 'This page answers:'), ` ${q}`);
    if (how) p.append(' ', h('span', null, how));
    return p;
  }
  // The verdict at the top of a page: its tone (ok, warn, bad, quiet), what it judges, the verdict and why.
  function verdict(tone, k, v, w) {
    const d = h('div', `bench-verdict bench-verdict-${tone}`);
    d.append(h('div', 'bench-vk', k), add(h('div', 'bench-vv'), v));
    if (w) d.append(add(h('div', 'bench-vw'), w));
    return d;
  }
  // A card of the page: its heading (a text, or a text and a chip), the line under it, then what is appended to it.
  function box(title, sub, cls) {
    const s = h('section', `bench-box${cls ? ` ${cls}` : ''}`), name = [].concat(title)[0];
    // Keyed by its title: a page drawn in place (draw) keeps each box when a box before it comes or leaves.
    if (typeof name === 'string' && name) s.dataset.key = `box:${name}`;
    if (title) s.append(add(h('h3', 'bench-h'), title));
    if (sub) s.append(add(h('p', 'bench-hsub'), sub));
    return s;
  }
  const grid = (kind, ...kids) => add(h('div', `bench-grid bench-g-${kind}`), kids);
  function stat(n, l, d) {
    const s = h('div', 'bench-box bench-stat');
    s.append(h('div', 'bench-stat-n', n), h('div', 'bench-stat-l', l), add(h('div', 'bench-stat-d'), d));
    return s;
  }
  const note = (text) => add(h('p', 'bench-note'), text);
  // A table cell's figure with a small line under it (a tie, how it was priced); the figure alone when s is empty.
  const sub = (v, s) => [v, s ? h('div', 'bench-tie', s) : ''];
  const callout = (text, tone) => add(h('div', `bench-callout${tone ? ` bench-callout-${tone}` : ''}`), text);
  const dot = (s) => h('span', `bench-dot bench-s${s || 7}`);
  const armSaid = (a) => add(h('span', 'bench-arm'), [dot(a.s), a.label]);
  // A table: each head a text, or [text, 'r' for a figure, its title]; each row an array of cells, each a text, a node,
  // an array of them, or {v, c}: its content and class. on(tr, i) is given each row.
  function table(heads, rows, cls, on) {
    const t = h('table', `bench-t${cls ? ` ${cls}` : ''}`), hr = h('tr'), body = h('tbody'), head = h('thead');
    heads.forEach((x) => { const [text, c, title] = [].concat(x); const th = h('th', c || null, text); if (title) th.title = title; hr.append(th); });
    head.append(hr); t.append(head, body);
    const seen = new Map();
    rows.forEach((r, i) => {
      const tr = h('tr');
      r.forEach((x) => { const o = obj(x) && !(x instanceof window.Node) ? x : { v: x }; tr.append(add(h('td', o.c || null), o.v)); });
      if (on) on(tr, i);
      // A row of a run, an arm or a task is keyed by it, another by its first cell (the arm or task it names; a second
      // one the same by its count): the page is drawn in place (draw), each row the node it is.
      const id = ['run', 'arm', 'cmp', 'task'].find((k) => tr.dataset[k] !== undefined);
      if (id) tr.dataset.key = `${id}:${tr.dataset[id]}`;
      else {
        const name = tr.firstElementChild ? tr.firstElementChild.textContent : '', n = seen.get(name) || 0;
        seen.set(name, n + 1);
        tr.dataset.key = n ? `row:${name}#${n}` : `row:${name}`;
      }
      body.append(tr);
    });
    return t;
  }
  // A fold (details) that a redraw keeps open or shut as it was left.
  function fold(key, summary, cls) {
    const d = h('details', cls || null), s = h('summary');
    add(s, summary);
    d.dataset.fold = key; d.dataset.key = `fold:${key}`; d.open = B.folds.has(key); d.append(s);
    d.addEventListener('toggle', () => { if (d.open) B.folds.add(key); else B.folds.delete(key); });
    return d;
  }
  const kv = (pairs) => { const dl = h('dl', 'bench-kv'); pairs.forEach(([k, v]) => dl.append(h('dt', null, k), add(h('dd'), v))); return dl; };
  // A bar of a share (0 to 1), its fill in a tone or series class.
  function bar(frac, cls) {
    const b = h('div', 'bench-bar'), f = h('span', cls || 'bench-fill');
    f.style.width = `${Math.max(0, Math.min(1, num(frac) || 0)) * 100}%`;
    b.append(f);
    return b;
  }
  // The resolve rate of k of n with its 95% range (Wilson). Of no task (n 0) there is no rate: the
  // range has no point, so it does not read as 0%.
  function ciBar(k, n) {
    const [lo, hi] = wilson(k, n), d = h('div', 'bench-ci'), band = h('span', 'bench-ci-band');
    d.title = `95% range ${pct(lo)} to ${pct(hi)}`;
    band.style.left = `${lo * 100}%`; band.style.width = `${(hi - lo) * 100}%`;
    d.append(band);
    if (n) { const pt = h('span', 'bench-ci-pt'); pt.style.left = `${k / n * 100}%`; d.append(pt); }
    return d;
  }
  const SVG = 'http://www.w3.org/2000/svg';
  function svg(tag, attrs, text) {
    const el = document.createElementNS(SVG, tag);
    Object.entries(attrs || {}).forEach(([k, v]) => el.setAttribute(k, String(v)));
    if (text !== undefined) el.textContent = String(text);
    return el;
  }
  // Each action's answer stays beside its own control until that action is used again; one given for one project does
  // not show on another's page.
  const saidKey = (key, repo) => `${repo === undefined ? B.repo : repo}\n${key}`;
  function say(key, text, tone, repo, more) { B.said.set(saidKey(key, repo), { ...more, text, tone: tone || 'quiet' }); draw(); }
  function saidAt(key) {
    const m = B.said.get(saidKey(key));
    if (!m) return '';
    const p = h('p', `bench-said bench-said-${m.tone}`, m.text);
    p.dataset.said = key; p.setAttribute('role', 'status');
    return p;
  }
  // The mockup has no line of receipt under Start, Check the arms first or Stop: only a refusal shows, so a failed action is not silent.
  function refusedAt(key) { const p = saidAt(key); return p && p.classList.contains('bench-said-bad') ? p : ''; }
  // The page, the task and Compare's two sides, put in the address (each empty one taken out of it). push: a new place
  // in Back (a page, a task or a side the owner opened), when the address changes; else in place of the one there.
  const ADDR = ['view', 'task', 'cmpa', 'cmpb'];
  const addrNow = () => ADDR.map((k) => B.ctx.param(k) || '').join('|');
  // Each place in Back the panel reads or writes has a mark of its own in its history state (bench), which params()
  // keeps: an address of the same page at a place in Back with another mark (Back, Forward) is not the one the panel
  // left. A place with no mark is one the panel did not see (a return from another destination or tab). Each marked
  // place also keeps the page its task was opened from (benchFrom: B.from), so Back gives that task's own Back button.
  let marks = 0;
  const freshMark = () => `${Date.now().toString(36)}.${++marks}`;
  const markOf = () => { const s = obj(window.history.state); return s && typeof s.bench === 'string' ? s.bench : null; };
  function seenNow() {
    let m = markOf();
    if (m === null) {
      m = freshMark();
      try { window.history.replaceState({ ...obj(window.history.state), bench: m, benchFrom: B.from }, '', window.location.href); } catch { /* as params() */ }
    }
    return { mark: m, addr: addrNow() };
  }
  const leftHere = () => { const s = B.seen, m = markOf(); return Boolean(s) && s.addr === addrNow() && (m === null || m === s.mark); };
  // Compare's two sides as the address has them (fromAddr), so a side written to it is not read as a change again.
  const cmpAt = () => `${B.ctx.param('cmpa')}|${B.ctx.param('cmpb')}`;
  function keepAddr(push) {
    const set = { view: B.page, task: B.task, cmpa: B.cmp.a, cmpb: B.cmp.b };
    // A copy of the place there first, which params() then changes in place: Back gives the place before again.
    if (push && ADDR.some((k) => (B.ctx.param(k) || '') !== (set[k] || ''))) {
      try { window.history.pushState({ ...obj(window.history.state), bench: freshMark() }, '', window.location.href); } catch { /* as params(): a page opened from a file */ }
    }
    B.ctx.params(set);
    try { window.history.replaceState({ ...obj(window.history.state), benchFrom: B.from }, '', window.location.href); } catch { /* as params() */ }
    B.cmp.at = cmpAt();
    B.seen = seenNow();
  }
  // The address's page, task and Compare's sides, read at each whole draw (a reload, a link, Back, a view picked from
  // the ribbon). A page the address names is the page chosen for this showing of the tab; a task or a side it does not
  // name is none (the Task page's first shared task; Compare's own pick), as a reload of that address shows. The sides
  // are read when the address's changed since the last read (B.cmp.at), so Compare's own choice in place of a side it
  // does not have (bench-versions.js defaults()) stays; a side that changed asks for Compare's diff again (B.cmp.n).
  function fromAddr() {
    const p = (k) => B.ctx.param(k), v = p('view'), at = cmpAt();
    if (PAGES.some(([k]) => k === v)) Object.assign(B, { page: v, landed: true });
    B.task = p('task') || null;
    // A marked place (Back, Forward, a reload) gives its own task's origin; an unmarked one keeps the last.
    const s = obj(window.history.state);
    if (s && typeof s.bench === 'string') B.from = PAGES.some(([k]) => k === s.benchFrom) ? s.benchFrom : null;
    if (at === B.cmp.at) return;
    const a = p('cmpa') || '', b = p('cmpb') || '';
    B.cmp.at = at;
    if (a !== B.cmp.a || b !== B.cmp.b) Object.assign(B.cmp, { a, b, n: B.cmp.n + 1 });
  }
  const go = (page) => { B.page = page; keepAddr(true); draw(); };
  const openTask = (id) => { B.task = id; if (B.page !== 'task') B.from = B.page; go('task'); };

  // ---- reads from the page server ----
  const live = () => obj(obj(B.d && B.d.bench) && B.d.bench.live);
  // `seq`, the read revision, goes up when the active step changes and `done` stays the same.
  const liveStamp = () => { const l = live(); return l ? `${l.id}|${l.state}|${l.done}|${l.seq}` : ''; };
  async function getJSON(url) {
    const ac = new window.AbortController();
    const timer = window.setTimeout(() => ac.abort(new Error('The build machine did not answer in 60 seconds.')), 60000);
    try {
      const r = await window.fetch(url, { signal: ac.signal });
      if (!r.ok) throw new Error((await r.text()).trim() || `the server answered ${r.status}`);
      return await r.json();
    } finally {
      window.clearTimeout(timer);
    }
  }
  // The history's stamp: the run in progress, the control record's guard (`control guard` changes the history's
  // guard and weekLeft.stop with no run moved) and the runs file's key (runsKey: a run archived or deleted on the
  // build machine changes the runs file alone).
  function readHist(again) {
    const rk = obj(B.d && B.d.bench) ? B.d.bench.runsKey : undefined;
    const repo = B.repo, stamp = `${liveStamp()}|${JSON.stringify(B.d && B.d.guard !== undefined ? B.d.guard : null)}|${typeof rk === 'string' ? rk : ''}`, was = B.hist;
    if (typeof repo !== 'string' || (!again && was && was.repo === repo && (was.busy || was.stamp === stamp))) return;
    const o = { repo, stamp, busy: true, data: was && was.repo === repo ? was.data : null, error: null };
    B.hist = o;
    getJSON(`bench?repo=${encodeURIComponent(repo)}`).then((x) => {
      if (!obj(x)) { o.error = 'the answer did not read'; return; }
      // A run gone from the history was deleted (on the build machine, too, while another project was shown): a new run
      // can write its results under a results key it emptied, so a diff kept of that key is of results gone (forget).
      const own = keptOf(repo), ids = new Set(list(x.runs).filter(obj).map((r) => r.id)), gone = list(own.data && own.data.runs).filter((r) => obj(r) && !ids.has(r.id));
      if (gone.length) P.forget(own.diffs, P.goneKeys(gone, gone.map((r) => r.id)));
      o.data = x; own.data = x;
      // Only the read shown answers a check: an older one that ends after a newer one failed leaves the arms read again.
      if (B.hist === o) B.checks = false;
    },
      (e) => { o.error = e && e.message ? e.message : 'no answer'; }).then(() => { o.busy = false; o.read = B.ctx.now(); if (B.hist === o) draw(); });
  }
  // Run reads settling in the same tick coalesce into one redraw (queueRunDraw), checking at flush time that at least
  // one queued read still owns its slot in B.runs (not deleted, superseded, or cleared on project switch).
  let runDrawQueued = false;
  const runDrawReady = [];
  function flushRunDraw() {
    runDrawQueued = false;
    const ready = runDrawReady.splice(0);
    if (ready.some(([k, o]) => B.runs.get(k) === o)) draw();
  }
  function queueRunDraw(k, o) {
    runDrawReady.push([k, o]);
    if (runDrawQueued) return;
    runDrawQueued = true;
    window.queueMicrotask(flushRunDraw);
  }
  // A page can use the same run for several arms. Show its read failure once on that page.
  const staleRuns = new Map();
  // A run's tasks: read once, and again while it is the run in progress and the snapshot says it moved on.
  function readRun(id) {
    const repo = B.repo, k = `${repo}|${id}`, was = B.runs.get(k), l = live();
    const stamp = l && l.id === id ? liveStamp() : '';
    if (typeof repo !== 'string' || (was && (was.busy || was.stamp === stamp))) {
      if (was && was.data && was.error) staleRuns.set(id, was);
      return was;
    }
    const o = { stamp, busy: true, data: was ? was.data : null, error: null };
    B.runs.set(k, o);
    getJSON(`bench?repo=${encodeURIComponent(repo)}&run=${encodeURIComponent(id)}`).then((x) => { if (obj(x) && obj(x.run)) o.data = x; else o.error = 'the answer did not read'; },
      (e) => { o.error = e && e.message ? e.message : 'no answer'; }).then(() => { o.busy = false; queueRunDraw(k, o); });
    return o;
  }
  // A project's kept Compare state (B.kept), made the first time it is asked for: diffs, data (its history as last read,
  // the runs a read finds gone are of it), n (cmp.n as the project was left: a return is no change of the pickers) and
  // a and b (Compare's sides then: a return whose address names them is no change of the pickers either).
  function keptOf(repo) { if (!B.kept.has(repo)) B.kept.set(repo, { diffs: new Map(), data: null, n: 0, a: '', b: '' }); return B.kept.get(repo); }
  const hist = () => obj(B.hist && B.hist.data) || null;
  const allRuns = () => list(hist() && hist().runs).filter((r) => obj(r) && typeof r.id === 'string');
  // An archived run (bench swe's archived, its time) is in the run history alone: in no figure, Compare or plan.
  const runsOf = () => allRuns().filter((r) => typeof r.archived !== 'string');
  // A page's empty verdict: what the page lacks (none), or that no run counts yet. "not kept" is for a figure a run
  // did not keep, never for an empty page.
  const noRuns = (none) => (runsOf().length ? none : allRuns().length ? 'Every run is archived.' : 'No runs yet.');
  const armsOf = () => list(hist() && hist().arms).filter((a) => obj(a) && typeof a.name === 'string');
  const colsOf = (r) => list(r && r.cols).filter(obj);
  const keysOf = () => list(hist() && hist().keys).filter(obj);
  const benchOf = () => obj(B.d && B.d.bench) || {};
  const setSize = () => list(hist() && hist().order).length || num(benchOf().max) || 500;
  // While the history (or a run) is read, or why it could not be.
  function reading(what, o) {
    const x = o || B.hist;
    if (x && x.error) {
      const st = x.data
        ? callout([B.ctx.text.fill(h('span'), `The Board could not read ${what} again. It shows the last data it read. ${x.error}`, null, new Set(), 'bench-read'), ' '], 'warn')
        : B.ctx.state('error', `The Board could not read ${what}`, x.error);
      st.append(button('Try again', 'btn-quiet', 'read-again', 'Read the benchmarks again', () => { if (o) o.stamp = null; readHist(true); draw(); }));
      return st;
    }
    return B.ctx.state('empty', `Reading ${what}…`, 'The runs and their figures are read from the build machine when this tab is shown.');
  }

  // The guards whose arms' trials used the share of the week that a guard's reading shows in run r: both when they read
  // one login (the run's weekStart or its weekLeft keeps shared: true; a login that became shared during the run has it in
  // weekLeft alone), else the guard alone.
  const weekPool = (r, kind) => (obj(r) && [r.weekStart, r.weekLeft].some((w) => obj(w) && w.shared === true) ? ['conveyor', 'agent'] : [kind]);
  // The share of the week left at run r's start for a guard's pool (weekPool): one reading for a shared pool, the larger
  // of its guards' (a login that became shared during the run read apart at the start; each guard's own start made
  // Plan and Live run give the pool a use that hung on the guard asked); else the guard's own. Null when none is kept.
  const weekFrom = (r, kind) => {
    const start = obj(r) && obj(r.weekStart) ? r.weekStart : {};
    const xs = weekPool(r, kind).map((k) => num(start[k])).filter((x) => x !== null);
    return xs.length ? Math.max(...xs) : null;
  };

  // ---- the study: what the Scoreboard, Task, Task map and Compare read ----
  // The runs that ended (not archived, not going, not refused), the newest first.
  const ended = () => runsOf().filter((r) => r.state !== 'running' && r.state !== 'refused');
  // Each arm's results: its newest ended run with a task done names the arm's results key, and every ended run of the
  // arm on that key adds its tasks (a short run after a long one keeps the long one's other tasks).
  function sources() {
    const seen = new Map();
    ended().forEach((r) => colsOf(r).forEach((c) => {
      if (typeof c.arm !== 'string' || (num(c.done) || 0) <= 0) return;
      const s = seen.get(c.arm);
      if (!s) seen.set(c.arm, { run: r, col: c, runs: [r] });
      else if (typeof c.key === 'string' && c.key === s.col.key && !s.runs.includes(r)) s.runs.push(r);
    }));
    return Array.from(seen.values());
  }
  // The runs given read (`bench swe show`), by ID; else wait, the read of the first one not read yet, and its id.
  function showsOf(runs) {
    const reads = runs.map((r) => [r.id, readRun(r.id)]), wait = reads.find(([, o]) => !o || !o.data);
    return wait ? { wait: wait[1] || null, id: wait[0] } : { shows: new Map(reads.map(([id, o]) => [id, o.data])) };
  }
  // One arm of the runs read (the newest first): its cells by task, each from the newest run that graded it (else the
  // newest that has it), and from, the run of each cell.
  function armOf(run, col, show, older) {
    const cells = new Map(), from = new Map();
    [[run, show]].concat(older || []).forEach(([r, d]) => list(d && d.tasks).filter(obj).forEach((t) => {
      const c = list(t.cells).find((x) => obj(x) && x.arm === col.arm), was = cells.get(t.id);
      if (c && (!was || (!graded(was) && graded(c)))) { cells.set(t.id, c); from.set(t.id, r); }
    }));
    return { arm: col.arm, key: col.key, col, run, runs: [run].concat((older || []).map(([r]) => r)), from, label: colName(col), kind: isConveyor(col) ? 'conveyor' : 'agent', cells };
  }
  const armOfRuns = (s, shows) => armOf(s.run, s.col, shows.get(s.run.id), s.runs.slice(1).map((r) => [r, shows.get(r.id)]));
  // Each arm's results (sources), and the shared tasks, those every arm graded. reading: a run not read yet.
  function studyOf() {
    const src = sources(), titles = new Map(), all = Array.from(new Set(src.flatMap((s) => s.runs))), { shows, wait, id } = showsOf(all);
    if (!shows) return { reading: wait, id, arms: [], shared: [], n: 0 };
    const arms = paint(src.map((s) => armOfRuns(s, shows)));
    shows.forEach((d) => list(d.tasks).filter(obj).forEach((t) => { if (!titles.has(t.id)) titles.set(t.id, t.title || null); }));
    const ids = Array.from(titles.keys()), shared = arms.length ? ids.filter((x) => arms.every((a) => graded(a.cells.get(x)))) : [];
    return { arms, shared, n: shared.length, titles, ids, runs: all };
  }
  // The arm's figures on the tasks given: resolved, cost (null when one cell is not priced), minutes and the rest.
  function figsOf(a, ids) {
    const cs = ids.map((id) => a.cells.get(id)).filter(obj), ok = cs.filter((c) => said(c) === 'yes'), cost = costSum(cs);
    const mins = kept(cs, (c) => num(c.minutes)), toks = kept(cs, (c) => num(c.tokens)), sess = kept(cs, (c) => num(c.sessions));
    return { a, cs, ok, k: ok.length, n: cs.length, cost: cost.usd, est: cost.est, minutes: mins && median(mins), wall: sum(mins),
      tokens: sum(toks), sessions: sess && mean(sess) };
  }
  // The engine versions of the Conveyor arm in the order of their releases (vX.Y.Z; a version named by a commit comes
  // after the releases, by its newest run's start), each with its newest run's column, its runs on that results key and,
  // once they are read, arm (armOf: its cells), n (tasks graded) and k (resolved); else wait, the read not done yet.
  const relOf = (e) => { const m = /^v(\d+)\.(\d+)\.(\d+)/.exec(e.v); return m ? m.slice(1).map(Number) : null; };
  function byRelease(a, b) {
    const x = relOf(a), y = relOf(b);
    if (x && y) return x[0] - y[0] || x[1] - y[1] || x[2] - y[2];
    return x || y ? (x ? -1 : 1) : String(a.date || '').localeCompare(String(b.date || ''));
  }
  // arm: the Conveyor arm to read (the one named conveyor unless Compare asks for another, as conveyor-codex-claude).
  function versionsOf(arm) {
    const seen = new Map(), which = arm || 'conveyor';
    ended().forEach((r) => colsOf(r).filter((c) => c.arm === which).forEach((c) => {
      const v = verOf(c), s = seen.get(v);
      if (!s && (num(c.done) || 0) - (num(c.notRun) || 0) > 0) seen.set(v, { v, run: r, col: c, date: r.started, runs: [r] });
      else if (s && typeof c.key === 'string' && c.key === s.col.key && !s.runs.includes(r)) s.runs.push(r);
    }));
    const vs = Array.from(seen.values()).sort(byRelease);
    vs.forEach((e) => {
      const { shows, wait, id } = showsOf(e.runs);
      if (!shows) { Object.assign(e, { wait: { o: wait, id }, arm: null, n: 0, k: 0 }); return; }
      const arm = armOfRuns(e, shows), g = Array.from(arm.cells.values()).filter(graded);
      Object.assign(e, { arm, n: g.length, k: g.filter((c) => said(c) === 'yes').length });
    });
    return vs.filter((e) => !e.arm || e.n > 0);
  }
  // The change from one version to another on the tasks both graded (another seed or size grades other tasks), in
  // tasks and in points of the resolve rate, and whether it is past the noise of those tasks; null while one is read.
  // few: fewer than 3 tasks both graded (the Scoreboard's few), where nothing is told, though 1 of 1 is past the noise.
  function moved(p, v) {
    if (!p.arm || !v.arm) return null;
    const ids = Array.from(v.arm.cells.keys()).filter((id) => graded(v.arm.cells.get(id)) && graded(p.arm.cells.get(id)));
    const k = (e) => ids.filter((id) => said(e.arm.cells.get(id)) === 'yes').length, kp = k(p), kv = k(v), d = kv - kp, shared = ids.length, few = shared < 3;
    return { d, kp, kv, shared, few, pts: shared ? Math.round(d / shared * 100) : 0, sig: !few && told(d, shared) };
  }

  // ---- actions (POST control, action bench) ----
  const RUNS_META = {
    archive: { running: 'Archiving', done: (n) => `${plural(n, 'run')} archived`, itemWords: ['archived', 'not archived', 'not sent'],
      rowWords: { waiting: 'Waiting', filing: 'Archiving', filed: 'Archived', notFiled: 'Not archived', notSent: 'Not sent' } },
    restore: { running: 'Restoring', done: (n) => `${plural(n, 'run')} restored`, itemWords: ['restored', 'not restored', 'not sent'],
      rowWords: { waiting: 'Waiting', filing: 'Restoring', filed: 'Restored', notFiled: 'Not restored', notSent: 'Not sent' } },
    delete: { running: 'Deleting', done: (n) => `${plural(n, 'run')} deleted`, itemWords: ['deleted', 'not deleted', 'not sent'],
      rowWords: { waiting: 'Waiting', filing: 'Deleting', filed: 'Deleted', notFiled: 'Not deleted', notSent: 'Not sent' } },
  };
  const runsFbKey = (verb) => `bench:${B.repo}:runs:${verb}`;
  const activeRunsFb = () => ['archive', 'restore', 'delete'].map((v) => runsFbKey(v)).find((k) => window.ACT_FEEDBACK?.isActive?.(k)) || null;
  const runsTargets = new Map();
  // Clears stale runs feedback when the selection clears or changes; preserves the original selection signature across
  // partial retries so a failed retry of a subset keeps its error state, row outcome and Retry button while B.sel stays intact.
  function clearStaleRunsFb(runs) {
    const af = window.ACT_FEEDBACK, selSig = runs.map((r) => r.id).join(',');
    const verb = runs.length ? (runs.every((r) => typeof r.archived === 'string') ? 'restore' : 'archive') : null;
    for (const v of ['archive', 'restore', 'delete']) {
      const k = runsFbKey(v), st = af?.stateOf?.(k);
      if (!st || st.phase === 'run' || (st.phase === 'ok' && !runs.length)) continue;
      if (!runs.length || (v !== verb && v !== 'delete') || runsTargets.get(k) !== selSig) {
        af.clear(k);
        runsTargets.delete(k);
      }
    }
  }
  function parseFailedRun(ids, text) {
    const s = String(text || '');
    return ids.find((id) => s.includes(id)) || null;
  }
  // Sends POST control {action: bench, args} through ACT_FEEDBACK so progress, errors and host results appear at the button (or toast when the view changes).
  function send(key, args, done, then, no, more, fb) {
    if (B.busy) { say(key, 'Wait for the answer to the last action.', 'warn'); return; }
    const repo = B.repo, af = window.ACT_FEEDBACK, opt = obj(fb) || {};
    const fbKey = opt.key || `bench:${repo}:${key}`;
    const ctrl = af ? af.start({
      key: fbKey, focus: opt.focus || key, btn: opt.btn, repo, page: 'Benchmarks', dest: 'benchmarks', sub: '',
      retry: Boolean(opt.retry), running: opt.running || 'Working', done: opt.done || 'Done',
      items: opt.items, itemNoun: opt.itemNoun || ['run', 'runs'], itemWords: opt.itemWords, rowWords: opt.rowWords,
      hasRows: Boolean(opt.hasRows), realCountOnly: Boolean(opt.realCountOnly), readItem: opt.readItem,
      onDraw: () => draw(), onRetry: opt.onRetry || (() => send(key, args, done, then, no, more, { ...opt, retry: true })),
    }) : null;
    if (af && !ctrl) return;
    B.busy = true; B.said.delete(saidKey(key, repo));
    if (!ctrl) say(key, typeof fb === 'string' ? fb : (opt.running || 'Working'), 'quiet', repo, { ...more, out: true });
    else draw();
    B.ctx.post('control', { action: 'bench', args, repo }).then((r) => window.DASH_APP.textOrStatus(r).then((t) => [r.ok, String(t).trim() || `the build machine answered ${r.status}`, false]),
      (e) => [false, 'the build machine did not answer', true, e?.localError]).then(([ok, text, lost, error]) => {
      B.busy = false;
      if (ok) {
        const detail = done(text);
        if (then && repo === B.repo) then(text);
        if (ctrl) ctrl.ok({ count: opt.items?.length, note: detail });
        else say(key, detail, 'ok', repo, more);
        draw();
      } else {
        if (no) no();
        const reason = error || B.ctx.refusal(text);
        if (ctrl) {
          if (lost) ctrl.lost({ msg: error || undefined });
          else ctrl.fail({ reason, failedKey: typeof opt.failedKey === 'function' ? opt.failedKey(text) : opt.failedKey });
        } else say(key, error || `Not done: ${reason}`, 'bad', repo, more);
        draw();
      }
    });
  }
  // A diff takes no part in B.busy. The pair keeps its own answer or refusal across project changes.
  async function ask(args) {
    let r, text;
    try {
      r = await B.ctx.post('control', { action: 'bench', args, repo: B.repo });
      text = await r.text();
    } catch (err) {
      throw new Error(err?.localError || window.DASH_APP.NO_ANSWER, { cause: err });
    }
    if (!r.ok) throw new Error(B.ctx.refusal(text.trim() || `the build machine answered ${r.status}`));
    return text;
  }
  // Stop the run: it names the run (`bench swe stop <id>`: a Stop that comes late never stops the run after it) and uses ACT_FEEDBACK for progress, errors and host results.
  function stopRun(id, stopping) {
    const key = `stop-${id}`, fbKey = `bench:${B.repo}:${key}`, focus = `bench-stop:${B.repo}:${id}`;
    const b = button('Stop the run', '', 'stop-run', `Stop the run ${id}`, () => send(key, ['stop', id], (t) => t.replace(/^conveyor: /, ''),
      () => { readHist(true); const o = B.runs.get(`${B.repo}|${id}`); if (o) o.stamp = null; }, null, null,
      { key: fbKey, focus, btn: b, running: 'Stopping', done: 'Run stopped' }));
    b.dataset.focus = focus;
    b.disabled = Boolean(stopping) || Boolean(window.ACT_FEEDBACK?.isRunning?.(fbKey));
    window.ACT_FEEDBACK?.apply?.(b, fbKey);
    return window.DASH_APP.update.adminOnly(b);
  }
  // Archive (Restore, for runs archived) and Delete of the runs given: `bench swe runs archive | restore | delete
  // <id>...`, one request for them all. Delete takes a second click (ctx.twice) whose words name the runs and say how
  // many of their results stay because a run not deleted with them shows them too (history's shared). A run that has not
  // ended (going, or its process gone with no end written) has both off, with the reason. The answer is kept under RUNS_SAID.
  const RUNS_SAID = 'runs';
  const unended = (r) => r.state === 'running' || (r.gone === true && !r.ended);
  // A run's state in words: one whose process ended with no end written (gone) was interrupted, never stopped by you.
  const STATE = { done: ['done', 'ok'], stopped: ['stopped', 'warn'], guard: ['stopped at the usage guard', 'warn'], refused: ['did not start', 'bad'], running: ['running', 'info'] };
  const stateOf = (r) => (r.state === 'stopped' && r.gone === true ? ['interrupted', 'warn'] : STATE[r.state] || [String(r.state || 'not read'), 'quiet']);
  // A run's wall time in minutes, from its start to its end; null when not read (or not ended).
  const elapsed = (r) => { const a = Date.parse(r.started), b = Date.parse(r.ended); return Number.isFinite(a) && Number.isFinite(b) ? Math.max(0, (b - a) / 60000) : null; };
  function runActs(runs) {
    const ids = runs.map((r) => r.id), names = ids.join(' and '), back = runs.every((r) => typeof r.archived === 'string');
    const stays = new Set(runs.flatMap((r) => Object.entries(obj(r.shared) || {}).filter(([, by]) => list(by).some((x) => !ids.includes(x))).map(([k]) => k)));
    const shared = stays.size, going = runs.filter(unended);
    const verb = back ? 'restore' : 'archive', word = back ? 'Restore' : 'Archive';
    const archFocus = `bench-runs-${verb}:${B.repo}`, delFocus = `bench-runs-delete:${B.repo}`;
    const arch = button(word, 'btn-quiet btn-sm', `${verb}-runs`, `${word} ${names}`, () => changeRuns(verb, ids, { btn: arch, focus: archFocus }));
    const del = button('Delete', 'btn-quiet btn-sm', 'delete-runs', `Delete ${names}`, () => {});
    arch.dataset.focus = archFocus; del.dataset.focus = delFocus;
    B.ctx.twice(del, 'final', `Click again: delete ${names}${shared ? ` (${plural(shared, 'result')} another run shows ${shared === 1 ? 'stays' : 'stay'}; the rest goes)` : ''}`, () => changeRuns('delete', ids, { btn: del, focus: delFocus }));
    const af = window.ACT_FEEDBACK;
    clearStaleRunsFb(runs);
    af?.apply?.(arch, runsFbKey(verb));
    af?.apply?.(del, runsFbKey('delete'));
    window.DASH_APP.update.adminOnly(arch);
    window.DASH_APP.update.adminOnly(del);
    if (!going.length) return [arch, del];
    arch.disabled = true; del.disabled = true;
    return [arch, del, h('span', 'bench-note', `${going.map((r) => r.id).join(' and ')} ${going.length === 1 ? 'has' : 'have'} not ended: stop ${going.length === 1 ? 'it' : 'them'} first to archive or delete.`)];
  }
  // A run's shared with the runs ids taken out of each result's list, and a result no run left shows too taken out.
  const unshared = (s, ids) => Object.fromEntries(Object.entries(obj(s) || {}).map(([k, by]) => [k, list(by).filter((x) => !ids.includes(x))]).filter(([, by]) => by.length));
  function changeRuns(verb, ids, opts = {}) {
    const meta = RUNS_META[verb] || RUNS_META.archive, fbKey = runsFbKey(verb);
    const readRunState = (id) => {
      const r = allRuns().find((x) => x.id === id);
      if (verb === 'delete') return !r && hist() ? { state: 'filed', ref: '' } : null;
      if (!r) return null;
      const ok = verb === 'archive' ? typeof r.archived === 'string' : typeof r.archived !== 'string';
      return ok ? { state: 'filed', ref: '' } : null;
    };
    if (!B.busy && !window.ACT_FEEDBACK?.isRunning?.(fbKey) && !opts.retry) runsTargets.set(fbKey, ids.join(','));
    send(RUNS_SAID, ['runs', verb, ...ids], (t) => t.replace(/^conveyor: /, '').replace(/^./, (c) => c.toUpperCase()), () => {
      ids.forEach((id) => { const o = B.runs.get(`${B.repo}|${id}`); if (o) o.stamp = null; });
      B.sel = B.sel.filter((x) => !ids.includes(x));
      if (verb === 'delete') {
        ids.forEach((id) => B.runs.delete(`${B.repo}|${id}`));
        const gone = allRuns().filter((r) => ids.includes(r.id));
        // The page does not ask for a run just deleted before the history is read again, and no run left names it in
        // its shared: Delete on another run does not count a result as staying for it.
        if (hist()) hist().runs = allRuns().filter((r) => !ids.includes(r.id)).map((r) => ({ ...r, shared: unshared(r.shared, ids) }));
        // A new run can write its results under a key the delete emptied: a diff kept of that key is of results gone.
        P.forget(B.diffs, P.goneKeys(gone, ids));
      }
      readHist(true);
    }, null, null, {
      key: fbKey, focus: opts.focus || `bench-runs-${verb}:${B.repo}`, btn: opts.btn, retry: Boolean(opts.retry),
      running: meta.running, done: meta.done, itemNoun: ['run', 'runs'], itemWords: meta.itemWords, rowWords: meta.rowWords,
      items: ids.slice(), hasRows: true, realCountOnly: true, readItem: readRunState,
      failedKey: (text) => parseFailedRun(ids, text),
      onRetry: (retryKeys) => { const next = retryKeys.length ? retryKeys : ids; changeRuns(verb, next, { ...opts, retry: true }); },
    });
  }

  // ---- the page row and the panel ----
  function pages() {
    const nav = h('nav', 'bench-pnav');
    nav.setAttribute('aria-label', 'Benchmark pages');
    nav.setAttribute('role', 'tablist');
    PAGES.forEach(([p, t], i) => {
      const b = button(t, 'btn-quiet', `page-${p}`, t, () => go(p));
      b.setAttribute('role', 'tab');
      b.setAttribute('aria-selected', String(B.page === p));
      // As the Health and Metrics tabs: Tab stops on the page shown alone; an arrow key, Home or End opens another
      // page, and the draw moves the focus to its tab (B.keep).
      b.tabIndex = B.page === p ? 0 : -1;
      b.addEventListener('keydown', (e) => {
        const to = { ArrowRight: i + 1, ArrowLeft: i - 1, Home: 0, End: PAGES.length - 1 }[e.key];
        if (to === undefined) return;
        e.preventDefault();
        const q = PAGES[(to + PAGES.length) % PAGES.length][0];
        B.keep = `page-${q}`;
        go(q);
      });
      nav.append(b);
    });
    return nav;
  }
  const K = { B, PAGES, NOT_KEPT, num, list, obj, plural, pct, usd, fmtMin, kTok, wilson, noise, noised, noiseSaid, noisePct, told, median, mean, kept, sum,
    said, graded, costOf, costSaid, costSum, apart, lossOf, testsOf, testsSaid, linesOf, isTest, isConveyor, colName, verOf, paint, h, chip, button, add,
    answers, verdict, box, grid, stat, note, sub, callout, dot, armSaid, table, fold, kv, bar, ciBar, svg, say, saidAt, refusedAt, go, openTask, live, readHist,
    readRun, hist, allRuns, runsOf, noRuns, armsOf, colsOf, keysOf, benchOf, setSize, reading, studyOf, armOf, figsOf, versionsOf, moved, send, ask,
    stopRun, runActs, RUNS_SAID, runsFbKey, activeRunsFb, clearStaleRunsFb, stateOf, elapsed, weekPool, weekFrom, draw: () => draw() };
  const P = {};
  ['bench-score', 'bench-versions', 'bench-run', 'bench-plan'].forEach((name) => Object.assign(P, window.DASH_APP.use(name, K)));
  function draw() {
    const el = B.el;
    if (!el || B.ctx.picking()) return;  // Show at every project: the page shows the project choice, a reply that came back draws no project over it
    if (B.held) { B.late = true; return; }  // a control pressed in the panel keeps its node until the release (below)
    runDrawReady.length = 0;
    if (B.d.repo === null) { el.replaceChildren(B.ctx.state('empty', 'No benchmarks to show', 'Conveyor did not run on this project on the build machine yet. Pick a project under Show, above the tabs.')); return; }
    readHist(false);
    const a = document.activeElement && el.contains(document.activeElement) && document.activeElement.dataset ? document.activeElement.dataset.act : null;
    const root = h('div', 'bench'), page = h('div', 'bench-page');
    page.dataset.page = B.page;
    // Drawn in place (#1940, B.ctx.patch): the page shown stays the node it is, each row of a run, an arm or a task too
    // (table), with its new figures; another page picked is drawn anew (its key).
    page.dataset.key = B.page;
    staleRuns.clear();
    const contents = P[B.page]();
    if (hist() && B.hist.error) page.append(reading('the runs'));
    staleRuns.forEach((o, id) => page.append(reading(`the run ${id}`, o)));
    page.append(...contents);
    root.append(pages(), page);
    B.ctx.patch(el, [root]);
    window.ACT_FEEDBACK?.sync?.(el);
    // A control that is off while an answer is out (Start, Check the arms first: K.B.busy) cannot take the focus: its key
    // is kept until the answer's draw turns it on again.
    const keep = B.keep || a;
    B.keep = null;
    if (keep) {
      const k = Array.from(el.querySelectorAll('[data-act]')).find((x) => x.dataset.act === keep);
      if (k && !k.disabled) B.ctx.focusQuiet(k);
      else if (B.busy) B.keep = keep;
    }
  }
  function render(el, d, ctx) {
    const view = ctx.project(d);
    ctx.title(Array.isArray(view.repos) && view.repos.length > 1 && view.repo ? `Benchmarks: ${view.repo}` : null);
    if (B.repo !== undefined && view.repo !== B.repo) {
      Object.assign(keptOf(B.repo), { n: B.cmp.n, a: B.cmp.a, b: B.cmp.b });
      // The sides the project had when it was left, when the address came with the project and names them (Back to its
      // place): fromAddr() then reads no picker change, so a reading still missing is not asked again. Bug: they were
      // set to none, and each such return asked the model again. Any other address is read by fromAddr() as before.
      const k = keptOf(view.repo), here = leftHere(), same = !here && (ctx.param('cmpa') || '') === k.a && (ctx.param('cmpb') || '') === k.b;
      Object.assign(B, { sel: [], task: null, from: null, cmp: { a: same ? k.a : '', b: same ? k.b : '', n: k.n }, plan: planNew(), landed: false });
      B.runs.clear();
      // The page, the task and the sides the address has still as the panel left them (B.seen), at no other place in
      // Back, were the other project's (the project steered in place, or on another tab before): the page is chosen
      // again. Others came with the project (Back, Forward, a link), even of the same page: they are its own, and stay.
      // The task's origin kept at that place (benchFrom) was the other project's too: fromAddr() would give it back.
      if (here) {
        ctx.params({ view: null, task: null, cmpa: null, cmpb: null });
        try { window.history.replaceState({ ...obj(window.history.state), benchFrom: null }, '', window.location.href); } catch { /* as params() */ }
      }
    }
    Object.assign(B, { el, ctx, d: view, repo: view.repo, diffs: keptOf(view.repo).diffs });
    watchOut();
    fromAddr();
    // With no page in the address, the tab opens on the work that needs attention, each time it is shown: the Live Run
    // while a run goes, else the Scoreboard. A run that starts while the tab is shown does not move the page.
    if (!B.landed && typeof view.repo === 'string') {
      B.landed = true;
      const l = live();
      B.page = l && l.state === 'running' && typeof l.id === 'string' ? 'run' : 'score';
      keepAddr(false);
    }
    B.seen = seenNow();
    draw();
  }
  // The panel taken out of the page (another tab shown: the Board removes the other tabs' panels) makes the next draw
  // choose the page again. The Board draws a panel shown again with a part equal to the last one through same().
  let watched = null;
  function watchOut() {
    const el = B.el && B.el.closest('[data-panel]'), parent = el && el.parentNode;
    if (!parent || parent === watched || typeof window.MutationObserver !== 'function') return;
    watched = parent;
    new window.MutationObserver(() => { if (B.el && !B.el.isConnected) B.landed = false; }).observe(parent, { childList: true });
  }
  function same(el, d, ctx) { if (!B.landed) render(el, d, ctx); }
  // While an arm's check runs, or a read after a check sent was lost, the arms are read again on the Board's clock, one read at a time and at most one each
  // CHECK_MS after the last one ended: a check alone moves no run, so the Board sends the panel no update for it.
  const CHECK_MS = 5000;
  function tick() {
    const was = B.hist;
    if (!was || was.repo !== B.repo || was.busy || !(B.checks || armsOf().some((x) => x.state === 'checking'))) return;
    if (B.ctx.now() - (was.read || 0) >= CHECK_MS) readHist(true);
  }
  // Each draw puts in anew each control drawn otherwise (ctx.patch). A control drawn anew between its press and its release lost the click, so a draw
  // asked for while the pointer is pressed in the panel (a part that comes, a read or an action that answers) comes after the release (as on the Tests page).
  document.addEventListener('pointerdown', (e) => { B.held = Boolean(B.el && B.el.contains(e.target)); }, true);
  const release = () => { if (!B.held) return; B.held = false; if (B.late) { B.late = false; setTimeout(draw, 0); } };
  document.addEventListener('pointerup', release, true);
  document.addEventListener('pointercancel', release, true);
  window.addEventListener('blur', release);

  window.DASH_APP.panel({
    id: 'bench',
    title: 'Benchmarks',
    size: 'full',
    tab: 'bench',  // a tab of its own, after Tests
    rows: 'all',
    rowSelector: '.bench-t tbody tr',
    isEmpty: (d) => d.repo === null && !(Array.isArray(d.repos) && d.repos.length),
    empty(el, ctx) { el.append(ctx.state('empty', 'No benchmarks to show', 'Conveyor did not run on this project on the build machine yet. Start Conveyor there, and its benchmarks show here.')); },
    error(el, message, ctx) { el.append(ctx.state('error', 'The Board could not read the benchmarks', message)); },
    render,
    same,
    tick,
  });
}());

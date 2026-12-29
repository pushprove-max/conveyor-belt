// SPDX-License-Identifier: Apache-2.0
// The Tests panel's figures, its table, an opened row and its events, Test limits, the Test map part, and the draws
// of the Tests and Test settings panels (drawTests, drawSet). Part of panels/tests.js, which asks for it by name
// (DASH_APP.use) and gives it what it uses; boot.js loads it before the panels.
(() => {
  'use strict';
  // What this part uses of panels/tests.js, set when tests.js asks for the part (DASH_APP.part, at the end).
  let NEVER, ROWS, PACK, CONTROL, MARKS, S, num, list, obj, one, pct, tests, settings, dk, shown, marks, look, timed, wallOnly,
    clockTook, COLS, SORTS, say, button, row, section, setting, control, ENDED, SENDING, ta, actions, mmss, hollowOf, proxyOf,
    proxySaid, hollowSaid, verdictOf, causesOf, causeSaid, failsOf, caughtOf, partsOf, kindSaid, casesSaid, plural,
    failKinds, mutDone, mutQueued, survivors, trimmed, mutState, mutCell, progress, send, verdictChip, reasonOf, box, rowAction,
    caseHit, shows, neverWhy, wholeCost, wallWhy, runBy, stepButtons, judged, rowActions, actionsHead,
    selBar, optsOf, gainOf, helpedChip, optParts, optRuns, optRunSaid, historyParts,
    weakened, editsOf, editSaid, editIssue, surveyPart, autofile, anyIssueUrl, COUNT, debugBtn, debugBox, debugRun, suitePart, patternsPart, resetPart, headRow, sortPick, draw, cancelSearch, flushSearch, scheduleSearch, placed, viewHas, headChips;

  // ---- the figures ----
  // A figure that counts the files of a status is a button that shows that status alone, as its filter chip does
  // (disabled when no file has the status that the chip counts).
  function figures(files, counts) {
    const h = S.ctx.h, st = obj(tests().totals?.steps) || {}, el = h('div', 'tests-figs vfy-kpis');
    const ui = window.DASH_APP.use('verify-ui', S.ctx);
    const fig = (key, label, value, sub, status, tone) => {
      const by = MARKS.find(([k]) => k === key);
      const filter = key === 'files' ? 'all' : key;
      const x = ui.kpiTileEl({ label, value, sub, status, tone, active: S.filter === filter, onClick: (by || filter === 'all') && (() => {
        S.filter = filter;
        S.keep = { act: `figure-${key}` };
        draw();
        say(`Showing: ${by ? by[1] : 'All'}`);
      }) });
      x.dataset.figure = key;
      x.querySelector('.vfy-kpi-val').classList.add('rules-big');
      if (by || filter === 'all') {
        x.dataset.act = `figure-${key}`;
        x.setAttribute('aria-label', `${label}: ${value}. ${by ? 'Show them.' : 'Show all statuses.'}`);
        x.disabled = filter !== 'all' && !counts[key];
      }
      return x;
    };
    if (files.length) {
      const timedFiles = files.filter((f) => (num(f.timedRuns) || 0) > 0).length;
      const release = num(tests().releaseTier?.files);
      const tiers = release === null ? `${files.length} tracked` : `${release} Release Tier`;
      el.append(fig('files', 'Timed Files', timedFiles, `${counts.spine} in Card Spine · ${tiers}`, 'Active', 'info'),
        fig('slower', 'Slower Than Usual', counts.slower || 0, 'Above the usual CPU time', 'Needs look', 'warn'),
        fig('waits', 'Waits > 2× CPU', counts.waits || 0, 'Clock time > 2× recorded CPU', 'I/O or sleep', 'info'));
    }
    const took = (s) => num(s) === null ? '—' : S.ctx.took(s);
    const times = fig('wait', '7d Card Test Steps', took(st.runSec), `${took(st.waitSec)} slot wait · ${num(st.count) ?? '—'} steps`,
      window.DASH_TESTS_RULES.workShare(st), 'ok');
    times.querySelector('.vfy-kpi-val').dataset.figure = 'run';
    el.append(times);
    const unkept = num(tests().unkept);
    if (unkept !== null) el.append(fig('unkept', 'Passes Not Kept', unkept, 'Last test run with the cache', 'Test cache', unkept ? 'warn' : 'ok'));
    return el;
  }

  // ---- the table of test files ----
  function bars(f) {
    const h = S.ctx.h, runs = list(f.runs).filter((r) => obj(r) && num(r.cpu) !== null).slice().reverse(), el = h('span', 'tests-bars');
    const top = Math.max(...runs.map((r) => r.cpu), 0), opt = optRuns(f);
    // The run where a landed Optimize took effect has a mark (ct-views.css) and says so on hover.
    runs.forEach((r) => {
      const b = h('span', opt.has(r) ? 'tests-bar tests-bar-opt' : 'tests-bar');
      b.style.transform = `scaleY(${top > 0 ? Math.max(0.04, r.cpu / top) : 0})`;
      if (opt.has(r)) b.title = `${one(r.cpu)} CPU s: the ${optRunSaid(opt.get(r))}`;
      el.append(b);
    });
    el.setAttribute('role', 'img');
    el.setAttribute('aria-label', runs.length ? `Last runs, oldest first: ${runs.map((r) => `${one(r.cpu)}${opt.has(r) ? ` (the ${optRunSaid(opt.get(r))})` : ''}`).join(', ')} CPU s` : 'No runs');
    if (!runs.length) el.append('—');  // no CPU run (a Wall only file): a dash, as each figure with no value shows
    return el;
  }
  // ---- an opened row (#130, the owner's mockup D): the tabs Overview, Timeline (N), Judge and Mutation ----
  const TABS = [['overview', 'Overview'], ['timeline', 'Timeline'], ['judge', 'Judge'], ['mutation', 'Mutation']];
  const tabOf = (file) => S.tabs.get(dk(file)) || 'overview';
  const showTab = (file, k) => {
    if (k === 'timeline' && (S.older.get(dk(file)) || {}).error) S.older.delete(dk(file));  // a failed read is tried again
    S.tabs.set(dk(file), k); S.keep = { act: `tab-${k}`, file }; draw();
  };
  // Its landed Optimize issues whose numbers are on record, oldest first, each with what it did.
  const gains = (f) => optsOf(f).filter((o) => o.state === 'landed').reverse().map((o) => ({ o, g: gainOf(o) })).filter((x) => x.g);
  // Its state in one paragraph: its CPU s now, after which Optimize cards, and its trend.
  function stateOf(f) {
    if (f.wholeOnly === true) return 'This file runs only in whole-suite runs (wholeOnly in the pack): a card\'s Test step never runs it. It runs other test files, and each of them is timed on its own.';
    if (!timed(f)) return 'Not timed yet: no run of it is on record.';
    if (wallOnly(f)) return `Wall only: no CPU time is on record. Its last run took ${clockTook((obj(f.lastRun) || {}).sec)}. ${wallWhy(f)}`;
    const done = gains(f), mark = shown(`mark:${f.file}`);
    const after = done.length ? ` after ${COUNT[done.length] || done.length} Optimize ${done.length === 1 ? 'card' : 'cards'} (${done.map((x) => pct(x.g.change)).join(', then ')})` : '';
    const s = mark ? `Slow on purpose: ${mark}.` : `${one(f.cpu)} CPU s${after}.`;
    const k = marks(f).map((m) => m[0]);
    const trend = k.includes('slower') ? `It is slower than usual: ${pct(f.change)} against its median.` : k.includes('faster') ? `It is faster than usual: ${pct(f.change)} against its median.`
      : num(f.change) !== null ? `Its runs are steady: ${pct(f.change)} against its median.` : '';
    return trend ? `${s} ${trend}` : s;
  }
  // The diagnosis box (#130): the state, the judge's verdict with its reason in one line (its full report on the
  // Judge tab), and the next steps, the suggested one primary (omitted for read-only historical rows).
  function diagnosis(f, readOnly = false) {
    const h = S.ctx.h, el = h('div', 'tests-diag'), v = verdictOf(f.file), line = h('p', 'tests-diag-verdict');
    line.append(h('span', 'board-label', 'Judge: '));
    if (v) {
      const why = reasonOf(S.texts.get(v.id) || '');
      line.append(verdictChip(v.verdict));
      if (v.hasText && !S.texts.has(v.id)) {
        const reason = h('span', 'tests-diag-why');
        line.append(reason);
        S.output(v.id, reason, reasonOf);
      } else if (why) line.append(h('span', 'tests-diag-why', why));
      line.append(button('Full report', 'btn-quiet tests-act', 'judge-report', `The judge's full report on ${f.file}`, () => showTab(f.file, 'judge')));
    } else line.append(h('span', 'board-from', 'Not judged yet.'));
    el.append(h('p', 'tests-diag-state', stateOf(f)), line,
      readOnly ? h('p', 'board-from tests-readonly', 'Deleted from main: read-only history.') : stepButtons(f));
    return el;
  }
  // A tile of the Overview: its label, its value and the lines under it.
  function tile(key, label, value, ...sub) {
    const h = S.ctx.h, t = h('div', 'tests-tile');
    t.dataset.tile = key;
    t.append(h('span', 'tests-tile-label', label), typeof value === 'string' ? h('span', 'tests-tile-big', value) : value);
    sub.filter(Boolean).forEach((s) => t.append(typeof s === 'string' ? h('span', 'tests-tile-sub', s) : s));
    return t;
  }
  // Its last 4 timed runs as bars, oldest first: each bar takes the focus and shows its value on hover and on focus (ct-views.css).
  function lastBars(f) {
    const h = S.ctx.h, runs = list(f.runs).filter((r) => obj(r) && num(r.cpu) !== null).slice(0, 4).reverse();
    if (!runs.length) return h('span', 'tests-tile-big', '—');
    const el = h('span', 'tests-bars tests-tile-bars'), top = Math.max(...runs.map((r) => r.cpu));
    el.setAttribute('role', 'group'); el.setAttribute('aria-label', 'Last runs, oldest first');
    runs.forEach((r) => {
      const b = h('span', 'tests-bar'), said = `${one(r.cpu)} CPU s, ${runBy(r)}, ${S.ctx.when(r.time)}`;
      b.style.height = `${top > 0 ? Math.max(4, Math.round((r.cpu / top) * 100)) : 4}%`;
      b.tabIndex = 0; b.dataset.value = one(r.cpu); b.title = said;
      b.setAttribute('role', 'img'); b.setAttribute('aria-label', said);
      el.append(b);
    });
    return el;
  }
  // The six tiles: CPU now with its median, the last 4 runs, the last Optimize, the clock, the bugs caught and the mutants.
  function tiles(f) {
    const h = S.ctx.h, el = h('div', 'tests-tiles'), last = obj(f.lastRun) || {}, lo = gains(f).pop(), m = mutDone(f), n = num(f.runsOnRecord) || 0;
    let opt = tile('optimize', 'Last Optimize', '—', 'No Optimize landed.');
    if (lo) {
      const sub = h('span', 'tests-tile-sub');
      sub.append(S.ctx.issueLink(lo.o), ` · ${one(lo.g.before)} → ${one(lo.g.after)} CPU s `, helpedChip(lo.g));
      opt = tile('optimize', 'Last Optimize', pct(lo.g.change), sub);
    }
    el.append(tile('cpu', 'CPU now', num(f.cpu) === null ? '—' : `${one(f.cpu)} CPU s`, num(f.median) === null ? null : `Median: ${one(f.median)} CPU s.`),
      tile('runs', 'Last 4 runs', lastBars(f)), opt,
      tile('clock', 'Clock', clockTook(last.sec), num(last.clockPerCpu) === null ? null : `${one(last.clockPerCpu)}× clock / CPU`),
      tile('caught', 'Bugs caught', String(num(f.caught) || 0), `in ${n} ${n === 1 ? 'run' : 'runs'}`),
      tile('mutants', 'Mutants', m ? `${m.killed} / ${m.of}` : 'not checked', m ? 'caught' : null));
    return el;
  }
  // ---- its events: runs, Optimize issues, test edits and judge runs, newest first ----
  const KINDS = [['all', 'All'], ['runs', 'Runs'], ['optimize', 'Optimize'], ['edits', 'Test edits'], ['judge', 'Judge']];
  const EVENT = { runs: 'Run', optimize: 'Optimize', edits: 'Test edit', judge: 'Judge' };
  // A file's runs and test edits are its newest few (runs, the snapshot's edits) and the older ones on record, which
  // the snapshot does not carry (#251): read from the page server (GET older: `conveyor.sh history test <file>` on the
  // build machine) when its Timeline is opened, and again when a newer run or edit pushes one of the newest out (the
  // stamp: its runs on record, the times of its newest runs, and the cards of its newest edits; #1036: a new survey
  // time replaces the last one, so the count of runs stays and only the newest runs' times change). A failed read is
  // tried again when the Timeline is opened again.
  const olderStamp = (f) => [f.runsOnRecord].concat(list(f.runs).map((r) => (obj(r) ? r.time : '')),
    editsOf().filter((e) => e.file === f.file).map((e) => e.card)).join('|');
  function readOlder(f) {
    const key = dk(f.file), repo = S.d.repo, was = S.older.get(key), stamp = olderStamp(f);
    if (typeof repo !== 'string' || (was && (was.busy || was.stamp === stamp))) return;
    const o = { stamp, busy: true, data: was ? was.data : null, error: null };
    S.older.set(key, o);
    window.fetch(`older?repo=${encodeURIComponent(repo)}&file=${encodeURIComponent(f.file)}`)
      .then((r) => (r.ok ? r.json() : r.text().then((t) => Promise.reject(new Error(String(t).trim() || `the server answered ${r.status}`)))))
      .then((x) => { if (obj(x)) o.data = x; else o.error = 'the answer did not read'; }, (e) => { o.error = e && e.message ? e.message : 'no answer'; })
      .then(() => { o.busy = false; if (S.older.get(key) === o) draw(); });
  }
  function eventParts(f) {
    const od = obj((S.older.get(dk(f.file)) || {}).data) || {};
    return {
      runs: list(f.runs).concat(list(od.olderRuns)).filter(obj),
      opts: optsOf(f),
      edits: editsOf().filter((e) => e.file === f.file).concat(list(od.olderEdits).filter((e) => obj(e) && e.file === f.file)),
      judges: actions().filter((a) => a.file === f.file && judged(a)),
    };
  }
  function eventCount(f) {
    const p = eventParts(f);
    return p.runs.length + p.opts.length + p.edits.length + p.judges.length;
  }
  function events(f) {
    const p = eventParts(f);
    return p.runs.map((r) => ({ kind: 'runs', t: r.time, r }))
      .concat(p.opts.map((o) => ({ kind: 'optimize', t: o.state === 'landed' && o.landed ? o.landed : o.time, o })),
        p.edits.map((e) => ({ kind: 'edits', t: e.time, e })),
        p.judges.map((a) => ({ kind: 'judge', t: a.end || a.start, a })))
      .sort((x, y) => (Date.parse(y.t) || 0) - (Date.parse(x.t) || 0));
  }
  // One event: when, its kind and what it was. A run: its CPU and clock time and what ran it, marked when it is the
  // first after an Optimize landed (opt: optRuns()). An Optimize issue: its link and state; landed, its fix, before →
  // after with the change, Helped or Did not help, and its mutants. A test edit: its card's issue and its counts,
  // Weakened marked. A judge run: how it ended and its verdict. full: on the Timeline (its kind's class and data).
  // An event's key in its list (PLACE): its kind and what stays the same while it changes (a run its time, an
  // Optimize its issue, an edit its card, a judge its action), never its time shown: an Optimize that lands shows
  // its landing time in the row it had. An Optimize card of no issue by its id (optKey, parts/tests-runs.js: each is
  // named "No issue", its card null until picked).
  function eventKey(x) {
    const id = x.kind === 'runs' ? x.r.time : x.kind === 'optimize' ? window.DASH_TESTS_RULES.optKey(x.o) : x.kind === 'edits' ? x.e.card ?? x.e.issue ?? x.e.time : x.a.id;
    return `${x.kind}|${id}`;
  }
  function eventLine(x, opt, any, full) {
    const h = S.ctx.h, li = h('li', 'tests-tl-item'), what = h('span', 'tests-tl-what');
    li.dataset.kind = x.kind;
    li.dataset.item = eventKey(x);
    li.append(h('span', 'board-from tests-tl-when', S.ctx.when(x.t)), h('span', 'board-label tests-tl-kind', EVENT[x.kind]), what);
    if (x.kind === 'runs') {
      const r = x.r;
      if (full) li.classList.add(...(opt.has(r) ? ['tests-run', 'tests-run-opt'] : ['tests-run']));
      what.append(`${num(r.cpu) === null ? 'CPU not recorded' : `${one(r.cpu)} CPU s`} · ${num(r.sec) === null ? 'clock not recorded' : `${one(r.sec)} s on the clock`} · `);
      if (r.whole === true || num(r.issue) === null) what.append(runBy(r)); else what.append('card ', S.ctx.issueLink(r));
      if (opt.has(r)) what.append(h('span', 'tests-run-mark', ` · the ${optRunSaid(opt.get(r))}`));
    } else if (x.kind === 'optimize') {
      const o = x.o;
      if (full) { li.classList.add('tests-opt'); li.dataset.issue = String(o.issue); }
      what.classList.add('fact-row'); what.append(S.ctx.issueLink(o), ...optParts(o, true));
    } else if (x.kind === 'edits') {
      const e = x.e;
      if (full) { li.classList.add('tests-edit'); li.dataset.file = e.file; }
      what.append(editIssue(e, any), h('span', 'tests-edit-counts', ` · ${editSaid(e)}`));
      if (weakened(e)) what.append(' ', S.ctx.chip('Weakened', 'bad'));
    } else {
      const a = x.a;
      what.append(`${ENDED[a.state] || String(a.state)} · ${a.cli} · ${a.model} · ${a.effort}`);
      if (typeof a.verdict === 'string') what.append(' ', verdictChip(a.verdict));
    }
    return li;
  }
  // The Timeline tab: every event, newest first, with filter chips All, Runs, Optimize, Test edits and Judge.
  function timeline(f, all, opt, any) {
    const h = S.ctx.h, el = h('div', 'tests-timeline'), on = S.tl.get(dk(f.file)) || 'all', bar = h('div', 'tests-filters');
    bar.setAttribute('role', 'group'); bar.setAttribute('aria-label', `Show the events of ${f.file}`);
    KINDS.forEach(([k, words]) => {
      const n = k === 'all' ? all.length : all.filter((x) => x.kind === k).length;
      const b = button(`${words} ${n}`, 'rules-tog', `tl-${k}`, `${words}: ${n} ${n === 1 ? 'event' : 'events'}`, () => { S.tl.set(dk(f.file), k); S.keep = { act: `tl-${k}`, file: f.file }; draw(); });
      b.dataset.filter = k; b.setAttribute('aria-pressed', String(on === k));
      bar.append(b);
    });
    const picked = on === 'all' ? all : all.filter((x) => x.kind === on), ul = h('ul', 'tests-runs tests-tl');
    ul.setAttribute('aria-label', `Events of ${f.file}, newest first`);
    picked.forEach((x) => ul.append(eventLine(x, opt, any, true)));
    el.append(bar, picked.length ? ul : h('p', 'board-from', all.length ? 'No event of this kind on record.' : 'No event on record.'));
    const o = S.older.get(dk(f.file));
    if (o && o.busy) el.append(h('p', 'board-from tests-tl-older', 'Reading the older runs and test edits…'));
    else if (o && o.error) el.append(h('p', 'board-from tests-tl-older', `The Board could not read the older runs and test edits: ${o.error}`));
    return el;
  }
  // The Judge tab: the judge behind Overview's verdict (verdictOf()), else the file's newest ended judge, its verdict
  // said once at the top, then its full report (box()); a note when a newer judge ended with no verdict; and its hollow
  // cases, each with its kind and reason.
  function judgePane(f, readOnly = false) {
    const h = S.ctx.h, el = h('div', 'tests-acts tests-judge'), newest = actions().find((x) => x.file === f.file && judged(x)), now = rowAction(f.file);
    const a = verdictOf(f.file) || newest;
    if (!readOnly && now && now.action === 'judge' && !judged(now)) el.append(h('p', 'board-from', 'A judge of this file is under way: it shows on Overview until it ends.'));
    if (newest && newest !== a) el.append(h('p', 'board-from tests-judge-newer', `A newer judge ended with no verdict (${ENDED[newest.state] || newest.state}). It shows on Timeline.`));
    if (a) el.append(box(a, f, readOnly));
    else el.append(h('p', 'board-from', readOnly ? 'Not judged.' : 'Not judged yet. Judge, on Overview, asks the Tests model whether this file is worth what it costs.'));
    const hollow = hollowOf(f);
    if (hollow.length) {
      const ul = h('ul', 'tests-runs tests-hollow');
      ul.setAttribute('aria-label', `Hollow cases of ${f.file}`);
      hollow.forEach((x) => { const li = h('li', 'tests-hollow-case', hollowSaid(x)); li.dataset.item = `${x.case}|${x.kind}`; ul.append(li); });
      el.append(h('p', 'board-head', 'Hollow cases'), ul);
    }
    // The causes of its failures the judge named (#188), each as its CAUSE line gave it.
    const causes = causesOf(f.file);
    if (causes.length) {
      const ul = h('ul', 'tests-runs tests-causes');
      ul.setAttribute('aria-label', `Causes of the failures of ${f.file}`);
      causes.forEach((x) => { const li = h('li', 'tests-cause', causeSaid(x)); li.dataset.item = `${x.case}|${x.kind}`; ul.append(li); });
      el.append(h('p', 'board-head', 'Causes of its failures'), ul);
    }
    return el;
  }
  // Its failures (#188), on Overview: the card failures, apart, with their cards; then each failed test step,
  // newest first: when, its kind, its card and its failing cases, a line for each verdict its cases have (partsOf()).
  // null with none.
  function failures(f, readOnly = false) {
    const h = S.ctx.h, xs = failsOf(f), caught = caughtOf(f);
    if (!xs.length) return null;
    const el = h('div', 'tests-failures');
    el.append(h('p', 'board-head', 'Failures'));
    if (caught.length) {
      const p = h('p', 'tests-fact tests-caught-list', `Failed on ${plural(caught.length, 'card change', 'card changes')} (the card's own change made it fail; not counted as Fails often): `);
      caught.forEach((x, i) => p.append(...(i ? [', '] : []), S.ctx.issueLink(x)));
      el.append(p);
    }
    const ul = h('ul', 'tests-runs tests-fail-list');
    ul.setAttribute('aria-label', `Failed test steps of ${f.file}, newest first`);
    const openOuts = new Set(S.el ? Array.from(S.el.querySelectorAll('details.tests-fail-out[open]'), (d) => d.dataset.item) : []);
    xs.forEach((step) => {
      const stepKey = `${step.time ?? ''}|${step.issue ?? ''}|${step.card ?? ''}`;
      const li = h('li', 'tests-fail-step');
      li.dataset.item = `step|${stepKey}`;
      partsOf(step).forEach((x) => {
        const line = h('div', 'tests-fail');
        line.dataset.verdict = x.verdict === null ? 'none' : x.verdict;
        line.dataset.item = `${x.time}|${x.issue}|${line.dataset.verdict}`;  // its key (PLACE): a newer failure comes above it
        // partsOf() gives each verdict its own line, so the line's cases all have its verdict.
        line.append(h('span', 'board-from', S.ctx.when(x.time)), ' · ', h('span', 'board-label', kindSaid(x.verdict)), ' · card ', S.ctx.issueLink(x), ` · ${casesSaid(x)}`);
        if (!readOnly) {
          // Debug, on each case of the line: the "Debug a case" box opens under this list (parts/tests-debug.js).
          const dbg = h('span', 'tests-debug-cases');
          list(x.cases).filter((c) => typeof c === 'string').forEach((c) => dbg.append(' ', debugBtn(f.file, c, 'failures')));
          line.append(dbg);
        }
        li.append(line);
      });
      if (step.tailId || (typeof step.tail === 'string' && step.tail.trim())) {
        const det = h('details', 'tests-fail-out'), outKey = `out|${dk(f.file)}|${stepKey}`;
        det.dataset.item = outKey;
        det.open = openOuts.has(outKey);
        const pre = h('pre', 'tests-out', step.tail || S.texts.get(step.tailId) || '');
        det.append(h('summary', 'tests-fail-out-sum', 'Show output · End of failed output'), pre);
        if (step.tailId) det.addEventListener('toggle', () => {
          if (det.open) S.output(step.tailId, pre);
        });
        li.append(det);
      } else {
        li.append(h('p', 'board-from tests-fail-no-out', 'No output kept'));
      }
      ul.append(li);
    });
    el.append(ul, ...(readOnly ? [] : [debugBox(f.file, 'failures')].filter(Boolean)));
    return el;
  }
  // Overview: the diagnosis and full status notes at every width,
  // less the Wall only reason when the diagnosis (stateOf) shows it (a wholeOnly file's state is the whole-suite
  // sentence, so its notes keep that reason), the rest of its actions, the editors picked, the tiles, its failures,
  // its Debug run and the 3 latest events. Historical deleted files render read-only without actions, editors or debuggers.
  function overviewPane(f, readOnly, all, opt, any) {
    const h = S.ctx.h, file = f.file, ov = h('div', 'tests-overview'), acts = readOnly ? null : rowActions(f), fl = failures(f, readOnly), notes = h('div', 'tests-notes-whole'), state = stateOf(f);
    notesOf(f).filter((n) => n[0] !== 'tests-wall-why' || !state.includes(n[1])).forEach((n) => notes.append(noteEl(n)));
    const n = num(f.caught) || 0, cards = caughtOf(f), c = h('span', 'tests-quiet tests-card-fails', `failed on ${plural(cards.length, 'card change', 'card changes')}`);
    if (n > 0) notes.append(h('span', 'tests-quiet tests-caught-cards', `caught ${plural(n, 'card change', 'card changes')}`));
    c.title = `The card's own change made it fail: ${cards.map((x) => (num(x.issue) ? `#${x.issue}` : String(x.card))).join(', ')}. Caught counts one only when its card landed and left the file as it was.`;
    if (cards.length) notes.append(c);
    if ((num(f.runsOnRecord) || 0) >= NEVER && num(f.caught) === 0) notes.append(h('span', 'tests-quiet tests-never', 'Never caught anything'));
    if (timed(f)) {
      const last = obj(f.lastRun) || {};
      const took = h('span', 'tests-quiet', `Timed runs: ${num(f.timedRuns) ?? '—'} · Last run took ${clockTook(last.sec)}`);
      if (num(last.sec) !== null && typeof last.time === 'string' && !Number.isNaN(Date.parse(last.time))) {
        took.title = `${S.ctx.stamp(Date.parse(last.time), { date: true, seconds: true })}, ${window.DASH_TESTS_RULES.runKind(last) || 'card'}`;
      }
      notes.append(took);
    }
    ov.append(diagnosis(f, readOnly));
    if (notes.childNodes.length) ov.append(notes);
    if (acts) ov.append(acts);
    if (!readOnly) ov.append(...editors(f));
    ov.append(tiles(f));
    if (fl) ov.append(fl);
    const dr = readOnly ? null : debugRun(f);  // its debug runs' reports, side by side (parts/tests-debug.js)
    if (dr) ov.append(dr);
    const latest = h('div', 'tests-latest'), ul = h('ul', 'tests-runs tests-tl');
    ul.setAttribute('aria-label', `The latest events of ${file}`);
    all.slice(0, 3).forEach((x) => ul.append(eventLine(x, opt, any, false)));
    latest.append(h('p', 'board-head', 'Latest'), all.length ? ul : h('p', 'board-from', 'No event on record.'),
      button(`Timeline (${all.length})`, 'btn-quiet tests-act', 'timeline-all', `Every event of ${file}: Timeline (${all.length})`, () => showTab(file, 'timeline')));
    ov.append(latest);
    return ov;
  }
  function more(f, readOnly = false) {
    const h = S.ctx.h, el = h('div', 'tests-more'), file = f.file, on = tabOf(file);
    if (on === 'timeline') readOlder(f);
    // Construct only the active tab pane; inactive panes stay empty hidden placeholders until showTab() redraws them.
    const needEvents = on === 'overview' || on === 'timeline';
    const all = needEvents ? events(f) : null, opt = needEvents ? optRuns(f) : null, any = needEvents ? anyIssueUrl([f]) : null;
    const tlCount = all ? all.length : eventCount(f);
    const activePane = on === 'overview' ? overviewPane(f, readOnly, all, opt, any)
      : on === 'timeline' ? timeline(f, all, opt, any)
      : on === 'judge' ? judgePane(f, readOnly)
      : mutationPane(f, readOnly);
    // The tabs, each tied to its pane; only the open one's pane shows. Left and right arrows move between them.
    if (!S.uid.has(dk(file))) S.uid.set(dk(file), `tests-row-${S.uid.size + 1}`);
    const bar = h('div', 'tests-tabs'), id = S.uid.get(dk(file));
    bar.setAttribute('role', 'tablist'); bar.setAttribute('aria-label', `${file}: views`);
    const tools = h('div', 'vfy-tools');
    tools.append(S.ctx.copyActs(file, 'Copy path'), button('Close drawer', 'btn-quiet', 'open', `Close drawer for ${file}`, () => {
      S.open.delete(file);
      S.keep = { act: 'open', file };
      draw();
    }));
    el.append(tools, bar);
    TABS.forEach(([k, words], i) => {
      const t = button(k === 'timeline' ? `${words} (${tlCount})` : words, 'btn-quiet tests-tab', `tab-${k}`, null, () => showTab(file, k));
      t.id = `${id}-tab-${k}`; t.tabIndex = k === on ? 0 : -1;
      t.setAttribute('role', 'tab'); t.setAttribute('aria-selected', String(k === on)); t.setAttribute('aria-controls', `${id}-${k}`);
      t.addEventListener('keydown', (e) => {
        const step = e.key === 'ArrowRight' ? 1 : e.key === 'ArrowLeft' ? -1 : 0;
        if (step) { e.preventDefault(); showTab(file, TABS[(i + step + TABS.length) % TABS.length][0]); }
      });
      bar.append(t);
      const p = h('section', 'tests-pane');
      p.id = `${id}-${k}`; p.dataset.pane = k; p.hidden = k !== on;
      p.setAttribute('role', 'tabpanel'); p.setAttribute('aria-labelledby', t.id);
      if (k === on) p.append(activePane);
      el.append(p);
    });
    return el;
  }
  // Mutation (more): its check's state with generated and no-result counts, any sources that could not be mutated
  // folded, and each mutant its tests did not catch with its commit-pinned link (or plain code) and change.
  function mutationPane(f, readOnly = false) {
    const h = S.ctx.h, file = f.file, mut = h('div', 'tests-mutation'), m = obj(f.mutation);
    const state = h('p', 'tests-fact tests-mut-state', readOnly && !m ? 'No mutation check on record.' : mutState(f));
    const of = m ? num(m.of) : null, nores = m ? num(m.noresult) : null;
    // Hide counts until mutants are made (of > 0) and while a check is queued (unless running, which mutState prefers).
    if (of > 0 && (m.state === 'running' || mutQueued(f) === null)) {
      const counts = nores !== null ? `${of} generated · ${nores} gave no result` : `${of} generated`;
      state.append(h('span', 'board-from tests-mut-counts', ` ${counts}`));
    }
    mut.append(state);
    const surv = survivors(f);
    if (surv.length) {
      const repo = S.ctx.text.repoOf({ repoUrl: S.d.repoUrl });
      const sha = m && typeof m.sha === 'string' ? m.sha : '';
      const ul = h('ul', 'tests-runs tests-survivors');
      ul.setAttribute('aria-label', `Surviving mutants of ${file}`);
      surv.forEach((x) => {
        const li = h('li', 'tests-survivor');
        li.dataset.item = `${x.source}|${x.line}|${x.before}`;  // its key (PLACE)
        li.append(S.ctx.text.codeEl(repo, `${x.source}:${x.line}`, new Set([x.source]), 'tests-survivor-at', sha).el,
          h('span', 'board-from', typeof x.kind === 'string' ? ` (${x.kind}) ` : ' '),
          h('code', 'tests-mut-before', trimmed(x.before)), h('span', null, ' → '), h('code', 'tests-mut-after', trimmed(x.after)),
          h('span', 'board-from', ' · tests still passed'));
        ul.append(li);
      });
      mut.append(ul);
    }
    const notMut = m ? list(m.notMutated).filter((s) => typeof s === 'string' && s) : [];
    if (notMut.length) {
      const d = h('details', 'tests-mut-not');
      d.dataset.item = 'not-mutated';
      const prevRow = S.el && Array.from(S.el.querySelectorAll('.tests-open')).find((r) => r.dataset.file === file);
      d.open = !!(prevRow && prevRow.querySelector('.tests-mut-not[open]'));
      d.append(h('summary', null, `Sources that could not be mutated (${notMut.length})`));
      const ul = h('ul', 'tests-list tests-mut-not-list');
      notMut.forEach((s) => {
        const li = h('li', null);
        li.dataset.item = s;
        li.append(S.ctx.text.named('file', s));
        ul.append(li);
      });
      d.append(ul);
      mut.append(d);
    }
    return mut;
  }
  // The editor of its mark, shown once picked (from More), and while a value typed, refused or saved here is in it. A
  // runner (wholeOnly) is never slower than usual, so a slow-on-purpose mark set here would never apply: it has none.
  function editors(f) {
    const file = f.file, out = [];
    if (f.wholeOnly === true) return out;
    const editing = (what, key) => S.edit.has(`${dk(file)}|${what}`) || S.drafts.has(dk(key)) || S.pending.has(dk(key)) || (S.refused && S.refused.dk === dk(key));
    if (editing('mark', `mark:${file}`)) out.push(markEditor(file));
    return out;
  }
  function markEditor(file) {
    const editor = row('mark', 'Mark as slow on purpose', 'No CPU test rule files an issue about this file', PACK, ...setting(`mark:${file}`, {
        act: 'slow-mark', file, label: `Why ${file} is slow on purpose`, placeholder: 'Why it is slow on purpose', clear: 'Clear', ask: true,
        check: (v, set) => (v === '' ? (set === '' ? 'Type why the file is slow on purpose first.' : null) : null),
        send: (v) => control(v === '' ? ['slow-mark-clear', file] : ['slow-mark', file, v]),
        said: (v) => (v === '' ? `${file} is no longer marked slow on purpose` : `${file} is marked slow on purpose`) }));
    editor.dataset.file = file;
    return editor;
  }
  // The files of each status, by its key, in one pass over files (each marks() result cached for the draw).
  function countsOf(files) {
    const counts = Object.fromEntries(MARKS.map(([k]) => [k, 0]));
    files.forEach((f) => marks(f).forEach(([k]) => { counts[k] += 1; }));
    return counts;
  }
  // A file's issue as a link, "#NN": the snapshot gives its number, and the project's repository is its repoUrl, else
  // that of a run's card issue (each run is this project's): any, one such address, read once a draw. With neither,
  // "#NN" as text. Bug: a part whose runs were all whole-suite runs (no url) drew text, though it has the repoUrl.
  function issueOf(f, any) {
    const repo = S.ctx.text.repoOf({ repoUrl: S.d.repoUrl, url: any });
    const a = S.ctx.issueLink({ issue: f.issue, url: repo ? `${repo}/issues/${f.issue}` : null });
    a.title = 'Its issue';
    return a;
  }
  function table(files, counts) {
    const h = S.ctx.h, el = h('section', 'tests-files'), any = anyIssueUrl(files);
    const bar = filterBar(files, counts), find = searchBox();
    const q = S.query.trim().toLowerCase(), { shownFiles, col } = shownOf(files, q);
    if (S.query || S.filter !== 'all') find.append(button('Reset filters', 'btn-quiet', 'reset-filters', null, () => {
      S.filter = 'all';
      S.query = '';
      draw();
    }));
    const toolbar = window.DASH_APP.use('verify-ui', S.ctx).selToolbarEl(shownFiles.map((f) => f.file), S.sel, (next) => {
      S.sel = next;
      draw();
    }, `${shownFiles.length} of ${files.length} files match · Sort and select across all pages`);
    const t = h('table', 'tests-table'), head = headRow(shownFiles, col), thead = h('thead'), body = h('tbody'); thead.append(head);
    if (!shownFiles.length) { const tr = h('tr', 'tests-none'), td = h('td', 'board-from', 'No test file matches'); td.colSpan = COLS.length; tr.append(td); body.append(tr); }
    // A page of rows, then each open file past it (a Health link opens one), then the shared Show more and Show all (ctx.more, #2628: all drawn froze the page); the search, filters
    // and sort read every file. A click draws both panels again (rows are drawn in place, PLACE); ctx.more then focuses the first row added (an open file's detail row: data-detail).
    // The box on the page is given as kept: PLACE keeps its node, and its buttons must act on this draw's files. ctx.more
    // shows this draw in the kept box itself, so the new copy holds a copy of it: the box stays where it is on the page.
    let drawn = false;
    const kept = S.el && S.el.querySelector('.tests-files > .show-more');
    const more = S.ctxs.tests.more('files', shownFiles, (part) => { if (drawn) { draw(); return; } drawn = true;
      part.concat(shownFiles.slice(part.length).filter((f) => S.open.has(f.file))).forEach((f) => body.append(...fileRow(f, q, any))); }, ROWS, kept);
    t.append(thead, body);
    const wrap = h('div', 'tests-scroll vfy-table');
    wrap.append(t);
    bar.append(find);
    el.append(bar, sortPick(shownFiles, col), toolbar, wrap, more === kept ? more.cloneNode(true) : more);
    return el;
  }
  // The filter chips over the table (table): All, and each status with its count of files.
  function filterBar(files, counts) {
    const h = S.ctx.h, bar = h('div', 'tests-filters');
    bar.setAttribute('role', 'group'); bar.setAttribute('aria-label', 'Show the files');
    [['all', 'All', files.length]].concat(MARKS.filter(([k]) => counts[k]).map(([k, name]) => [k, name, counts[k]])).forEach(([k, name, n]) => {
      const b = button(`${name} ${n}`, 'vfy-tab-pill', 'filter', `${name}: ${n} ${n === 1 ? 'file' : 'files'}`, () => { S.filter = k; draw(); say(`Showing: ${name}`); });
      b.dataset.filter = k; b.setAttribute('aria-pressed', String(S.filter === k));
      bar.append(b);
    });
    return bar;
  }
  // The search box: any part of the path or of a case name, in any case, with the filter chip picked. The draw in place
  // (PLACE) keeps the box on the page from one draw to the next, so it keeps the caret: its handlers read only itself.
  // Keystrokes update S.query immediately and debounce the table redraw; clear, Enter/search submit and refreshes flush.
  function searchBox() {
    const h = S.ctx.h, s = h('input', 'field tests-search');
    s.type = 'search'; s.placeholder = 'Search file or case (/)'; s.dataset.act = 'search'; s.setAttribute('aria-label', 'Search the test files by path or case name');
    s.addEventListener('input', () => {
      if (s.value === S.query && S.searchTimer === null && !S.searchDirty) return;
      S.query = s.value;
      S.searchDirty = true;
      if (!S.query) flushSearch();
      else scheduleSearch();
    });
    s.addEventListener('keydown', (e) => {
      if (e.key !== 'Enter') return;
      if (s.value !== S.query) { S.query = s.value; S.searchDirty = true; }
      flushSearch();
    });
    s.addEventListener('search', () => {
      if (s.value !== S.query) { S.query = s.value; S.searchDirty = true; }
      flushSearch();
    });
    s.value = S.query;
    const find = h('div', 'tests-filters'); find.append(s);
    return find;
  }
  // The files the table shows (shownFiles), in their order, and the column they are sorted by (col), or null. q: the
  // search text.
  function shownOf(files, q) {
    // With no sort picked, the timed files first, then the rows that need a look; the snapshot's order (the highest CPU s
    // first) inside each. A sort keeps that order among equal values.
    let shownFiles = files.map((f, i) => [f, i]).filter(([f]) => (S.filter === 'all' || marks(f).some((m) => m[0] === S.filter)) && shows(f, q))
      .sort((a, b) => (timed(b[0]) - timed(a[0])) || (look(b[0]) - look(a[0])) || (a[1] - b[1])).map(([f]) => f);
    const col = S.sort && SORTS.find((c) => c[0] === S.sort.key);
    // A file not timed has no value but its name and its Mutants caught: sortFiles() (parts/tests-runs.js).
    if (col) shownFiles = window.DASH_TESTS_RULES.sortFiles(shownFiles, col[0], S.sort.dir === 'asc' ? 1 : -1, timed, col[2]);
    return { shownFiles, col };
  }
  // The table's head row and the phone's Sort select: parts/tests-sort.js.
  const cell = (x, cls) => { const td = S.ctx.h('td', cls); td.append(x); return td; };
  // The long notes of file f's status, each [class, text]: why it failed (#188, with its failKinds third), what each proxy
  // line does, why it never ran (#189), what a whole-only file costs and why a Wall only file has no CPU time (#190).
  function notesOf(f) {
    const kinds = failKinds(f), out = kinds.length ?[['tests-fail-kinds', `Failed: ${kinds.map(([k, w]) => `${k} ${w}`).join(', ')}`, kinds]] : [];
    if (marks(f).some((m) => m[0] === 'proxy')) proxyOf(f).forEach((x) => out.push(['tests-proxy-why', proxySaid(x)]));
    if (marks(f).some((m) => m[0] === 'never') && neverWhy(f)) out.push(['tests-never-why', `Not run: ${neverWhy(f)}`]);
    if (f.wholeOnly === true) out.push(['tests-whole-cost', wholeCost()]);
    if (wallOnly(f)) out.push(['tests-wall-why', wallWhy(f)]);
    return out;
  }
  function noteEl([cls, text, tiles]) {
    const el = S.ctx.h('p', `tests-quiet ${tiles ? 'fact-row ' : ''}${cls}`);
    if (tiles) el.append(S.ctx.h('span', null, 'Failed:'), ...tiles.map(([n, word, kind]) => S.ctx.text.count(n, word, kind)));
    else S.ctx.text.fill(el, text, S.ctx.text.repoOf({ repoUrl: S.d.repoUrl }), new Set(), 'notes');
    return el;
  }
  const archiveHeads = ['Historical File', 'Last Recorded CPU', 'Last Run', 'Note'];
  const seconds = (x) => num(x) === null ? '—' : `${one(x)}s`;
  // The row of file f in the table, and under it its open runs (more) when it is open. q: the search text; any: the
  // project's issue address (issueOf); readOnly: a historical row deleted from main (no selection checkbox or active controls).
  function fileRow(f, q, any, readOnly = false) {
    const h = S.ctx.h, open = S.open.has(f.file), tr = h('tr', readOnly ? 'tests-historical-row' : 'tests-row');
    tr.dataset.file = f.file;
    const name = button(f.file, 'btn-quiet tests-name', 'open', `${f.file}: ${open ? 'close' : 'open'} its ${readOnly ? 'history' : 'runs'}`, () => { if (S.open.has(f.file)) S.open.delete(f.file); else S.open.add(f.file); S.keep = { act: 'open', file: f.file }; draw(); });
    name.setAttribute('aria-expanded', String(open));
    const fileCell = h('td', 'tests-file');
    if (!readOnly) {
      const check = h('input', 'tests-check');
      check.type = 'checkbox'; check.dataset.act = 'select'; check.checked = S.sel.has(f.file);
      check.setAttribute('aria-label', `Select ${f.file}`);
      check.addEventListener('change', () => { if (check.checked) S.sel.add(f.file); else S.sel.delete(f.file); S.keep = { act: 'select', file: f.file }; draw(); });
      fileCell.append(check);
    }
    fileCell.append(name);
    // A row the search found by a case name, not by its path, names that case beside the file name.
    const hit = !readOnly && caseHit(f, q);
    if (hit) fileCell.append(h('span', 'tests-quiet tests-matched', `Case: ${hit}`));
    const chips = fileChips(f, any);
    if (readOnly) {
      tr.append(fileCell, cell(seconds(f.cpu), 'tests-num'), cell(f.lastRun?.time ? S.ctx.when(f.lastRun.time) : '—'), cell(chips.childElementCount ? chips : '—'));
    } else if (!timed(f)) {
      // A file never timed: one cell in place of its timing figures, then its Mutants caught, which no run gives.
      const none = cell('Not timed yet', 'tests-untimed');
      none.colSpan = COLS.length - 3;
      tr.append(fileCell, none, mutTd(f), cell(chips, 'tests-status'));
    } else tr.append(fileCell, ...figureCells(f), cell(chips, 'tests-status'));
    if (!open) return [tr];
    const more2 = h('tr', readOnly ? 'tests-open tests-historical-open' : 'tests-open'), td = h('td');
    td.colSpan = readOnly ? archiveHeads.length : COLS.length; td.append(more(f, readOnly)); more2.dataset.file = f.file; more2.dataset.detail = ''; more2.append(td);
    return [tr, more2];
  }
  // Historical test files deleted from main outside Optimize (tracked false, removed false): shown in Edits, Removed & Actions
  // separate from Removed by Optimize, paginated with ctx.more, with no checkboxes or active-file actions.
  function historicalSection(deleted, every) {
    const h = S.ctx.h, el = h('section', 'tests-historical'), any = anyIssueUrl(every);
    el.append(h('p', 'tests-archive-note', 'Files deleted outside Optimize are excluded from File Explorer active counts and kept here for auditability.'));
    const ordered = deleted.map((f, i) => [f, i]).sort((a, b) => (timed(b[0]) - timed(a[0])) || (a[1] - b[1])).map(([f]) => f);
    const t = h('table', 'tests-table tests-historical-table'), thead = h('thead'), head = h('tr'), body = h('tbody');
    archiveHeads.forEach((words) => { const th = h('th', null, words); th.scope = 'col'; head.append(th); });
    thead.append(head);
    let drawn = false;
    const kept = S.el && S.el.querySelector('.tests-historical > .show-more');
    const moreBtn = S.ctxs.tests.more('historical', ordered, (part) => { if (drawn) { draw(); return; } drawn = true;
      part.concat(ordered.slice(part.length).filter((f) => S.open.has(f.file))).forEach((f) => body.append(...fileRow(f, '', any, true))); }, ROWS, kept);
    t.append(thead, body);
    const wrap = h('div', 'tests-scroll vfy-table'); wrap.append(t);
    el.append(wrap, moreBtn === kept ? moreBtn.cloneNode(true) : moreBtn);
    return el;
  }
  function fileChips(f, any) {
    const chips = S.ctx.h('span', 'rules-marks');
    marks(f).forEach(([k, words, tone]) => {
      if (k === 'proxy') {
        const p = proxyOf(f), c = S.ctx.chip(words, tone);
        c.classList.add('tests-proxy');
        c.title = p.map((x) => `${x.line}: ${x.text}`).join('\n');
        chips.append(c);
        return;
      }
      chips.append(k === 'issue' ? issueOf(f, any) : S.ctx.chip(k === 'slower' ? 'Slower' : words, tone));
    });
    return chips;
  }
  // The figures of a timed file f (fileRow), a cell each, from CPU s to Mutants caught, each with its column's heading
  // (data-label), which ct-panels.css shows over it on a phone, where the head row is hidden.
  function figureCells(f) {
    const last = obj(f.lastRun) || {};
    const tone = window.DASH_TESTS_RULES.deltaTone(num(f.change));
    const caught = cell(num(f.caught) === null ? '—' : String(f.caught), 'tests-num tests-caught');
    if (num(f.caught) !== null) caught.title = `Edited until it passed: ${num(f.changedToPass) || 0}`;
    return [cell(seconds(f.cpu), 'tests-num'), cell(seconds(f.median), 'tests-num'), cell(pct(f.change), `tests-num tests-delta-${tone}`),
      cell(bars(f)), cell(num(last.clockPerCpu) === null ? '—' : `${one(last.clockPerCpu)}×`, 'tests-num'), caught, mutTd(f)]
      .map((td, i) => { td.dataset.label = COLS[i + 1][1]; return td; });
  }
  // The Mutants caught cell of file f, timed or not (fileRow, figureCells): "—" before a check; when and on which
  // commit its newest done check ran, on hover.
  function mutTd(f) {
    const mut = cell(mutCell(f), 'tests-num tests-mutants'), md = mutDone(f);
    if (md) mut.title = `Checked ${S.ctx.when(md.at)} on commit ${String(md.sha || 'not recorded').slice(0, 7)}`;
    mut.dataset.label = COLS.find((c) => c[0] === 'mutants')[1];
    return mut;
  }

  // ---- Test limits ----
  function limits() {
    const h = S.ctx.h, el = section('tests-limits section-box', 'Test Limits & Survey', PACK), s = settings();
    const active = list(tests().files).filter((f) => window.CT_SHELL.activeTestFile(f) && !f.wholeOnly && typeof f.file === 'string');
    const files = new Set([...Object.keys(obj(s.files) || {}), ...active.map((f) => f.file)]);
    const chips = h('div', 'tests-filters'), pick = h('select', 'field');
    pick.setAttribute('aria-label', 'Add a slow file');
    pick.dataset.act = 'slow-add';
    const prompt = h('option', '', 'Add a file…');
    prompt.value = '';
    pick.append(prompt);
    for (const file of files) {
      const reason = shown(`mark:${file}`);
      if (!reason) continue;
      const chip = h('span', 'chip chip-quiet tests-purpose');
      chip.dataset.file = file;
      S.ctx.text.fill(chip, `\`${file}\` · ${reason}`, null, new Set(), 'notes');
      chip.append(button('×', 'btn-quiet', 'slow-remove', `Remove ${file}`, () => {
        S.slowFile = file;
        S.drafts.set(dk(`mark:${file}`), '');
        draw();
      }));
      chips.append(chip);
    }
    for (const { file } of active) {
      if (shown(`mark:${file}`)) continue;
      const option = h('option', '', file);
      option.value = file;
      pick.append(option);
    }
    if (files.has(S.slowFile) && !shown(`mark:${S.slowFile}`)) pick.value = S.slowFile;
    pick.onchange = (e) => { S.slowFile = e.currentTarget.value; draw(); };
    // #457's row, only when the snapshot names it. The pack's slowIssues has no effect now, so it has no row (issue 2641):
    // an On / Off toggle that changes nothing.
    const box = obj(s.box);
    if (box) el.append(row('box', 'Hard box for each test file', 'A test file gets no more CPU or memory than its test slot. The engine sets this. You cannot change it.', null, h('span', 'board-value', box.on === false ? 'Off' : 'On')));
    el.append(surveyPart(), history());
    el.append(row('purpose', 'Slow on purpose', 'The CPU test rules file no issue about these files.', null, chips, pick));
    if (files.has(S.slowFile)) el.append(markEditor(S.slowFile));
    return el;
  }
  // Test history: "Test history starts at", the control record's testsFrom, which the snapshot gives as
  // settings.historyStart. The figures, failures, card steps, whole-suite run and drafts count only the runs on or after
  // it; nothing is deleted. A section of its own: it saves to the control record, the Test limits to the pack file.
  function history() {
    const el = section('tests-history', 'Test history', CONTROL);
    // Keep complete drafts in UTC across preference changes. Leave incomplete input as typed.
    const format = (v) => v === '' ? '' : v.invalid ?? S.ctx.stamp(Date.parse(v), { date: true, seconds: true });
    const placeholder = format('2026-11-21T00:00:00Z');
    el.append(row('history-start', 'Test history starts at', 'Only the runs, failed steps and flaky entries on or after this time count on this page, in its drafts and for the Tests judge. Older ones are kept, not counted. Empty: every run counts.', null,
      ...setting('historyStart', { act: 'history-start', label: 'Test history starts at', placeholder, format, clear: 'Count every run',
        parse: (v) => v.trim() === '' ? '' : window.DASH_APP.parseStamp(v.trim()) ?? { invalid: v },
        check: (v) => typeof v === 'string' ? null : `Enter a date and time like ${placeholder} in ${window.DASH_APP.timezone().id}, or leave it empty. Avoid skipped or repeated hours.`,
        send: (v) => control(['history-start', v === '' ? 'clear' : v]),
        said: (v) => (v === '' ? 'Every run counts again' : `Test history starts at ${format(v)}`) })));
    return el;
  }

  // ---- the Test map part (#178), at the top of the page ----
  const MAPS = { made: 'Made', failed: 'Failed', stopped: 'Stopped' };
  const at = (sec) => (num(sec) === null ? null : new Date(sec * 1000).toISOString());
  const mapLive = (b) => b && (b.state === 'running' || b.state === 'waiting');
  // The map's state, as the map page shows it; while a run makes it, a bar of its test files done of all; the last build by
  // hand's or update's result; Update the test map (a map behind main), Build the test map (tool, suite time), or Stop.
  function mapPart(m) {
    const h = S.ctx.h, el = h('section', 'tests-map'), b = obj(m.build), live = mapLive(b);
    el.append(h('h3', 'board-head', 'Test Map'));
    // A Build or Update sent here shows as starting until a snapshot names a build begun since, or a map made since.
    if (S.mapSent && (live || (b && b.start !== S.mapSent.was) || m.made !== S.mapSent.made)) S.mapSent = null;
    el.append(mapLine(m, live));
    const not = notMapped(m), res = lastBuild(lastOf(b, obj(m.updated)), live), ctl = mapCtl(m, b, live);
    if (not) el.append(not);
    if (res) el.append(res);
    if (ctl.childNodes.length) el.append(ctl);
    if (S.mapRefused) { const no = h('p', 'rules-refused', `Not started: ${S.mapRefused}`); no.setAttribute('role', 'alert'); el.append(no); }
    return el;
  }
  // The map's state line (mapPart).
  function mapLine(m, live) {
    const h = S.ctx.h, line = h('p', 'tests-map-state');
    if (m.state === 'running') {
      line.append(progress(`Test map: ${m.done} of ${m.of} test files`, num(m.done) || 0, num(m.of) || 0),
        h('span', null, ` Being made: ${m.done} of ${m.of} test files run${num(m.started) === null ? '' : `, ${mmss(S.ctx.now() / 1000 - m.started)} so far`}.`));
    } else if (live) {
      line.append(progress('Test map: waiting for a test slot'), h('span', null, ' Waiting for a test slot on the build machine.'));
    } else if (S.mapSent) {
      line.append(progress('Test map: starting'), h('span', null, ` Starting: ${SENDING}`));
    } else if (m.state === 'made') {
      // A map the project keeps itself (mapOwn, an older snapshot's too) is not one Conveyor made: "Made" beside "Conveyor does not make it" said both.
      line.append(S.ctx.chip(window.DASH_TESTS_RULES.mapOwn(m) ? 'Project-maintained map' : 'Made', 'ok'), madeSaid(m));
    } else if (m.state === 'off') {
      line.append(S.ctx.chip('Off', 'quiet'), ' The pack\'s test.map is "off": a card\'s tests are found by name. To turn it on, remove test.map from the pack, then build the map here or run setup.');
    } else if (m.state === 'failed') {
      line.append(S.ctx.chip('Failed', 'bad'), ` ${m.why || 'no reason given'}`);
    } else {
      line.append(S.ctx.chip('Not made yet', 'warn'), ' A card\'s tests are found by name until the map is made.');
    }
    return line;
  }
  // A made map's line (mapLine): how many files it maps, and how old it is.
  function madeSaid(m) {
    const age = num(m.age) === null ? '' : m.age ? ` · ${m.age} ${m.age === 1 ? 'commit' : 'commits'} behind main` : ' · up to date with main';
    const when = typeof m.made === 'string' ? ` · made ${S.ctx.when(m.made)}` : '';
    const took = num(m.seconds) === null ? '' : `, in ${mmss(m.seconds)}`;
    const nm = Array.isArray(m.notMapped) ? m.notMapped.length : 0;
    const not = nm ? `, ${nm} test ${nm === 1 ? 'file' : 'files'} not mapped` : '';
    return ` ${m.sources} source files and ${m.tests} test files mapped${not}${age}${when}${took}.`;
  }
  // The test files the made map could not map, each with why, folded; null for none.
  function notMapped(m) {
    if (!(m.state === 'made' && Array.isArray(m.notMapped) && m.notMapped.length)) return null;
    const h = S.ctx.h, d = h('details', 'tests-map-not');
    // Opened by the user: it stays open at a refresh (the draw in place keeps the fold, and sets its open from this copy).
    d.open = !!(S.el && S.el.querySelector('.tests-map-not[open]'));
    d.append(h('summary', null, `Test files not mapped: ${m.notMapped.length}. The map does not use them to pick a card's tests.`));
    const ul = h('ul', 'tests-list');
    m.notMapped.forEach((x) => { const li = h('li', null, `${x.file}: `); li.dataset.file = String(x.file); li.append(h('pre', 'tests-out', String(x.why || 'no reason given'))); ul.append(li); });
    d.append(ul);
    return d;
  }
  // The last build's or update's record (b), with the files a made update ran again (up: the map's updated); an update
  // with no test file to run again writes no record (mapask()), so an updated newer than the record's end (its start, with none) stands for it.
  const lastOf = (b, up) => { const e = up && num(up.ran) !== null ? Date.parse(up.at) / 1000 : NaN, r = e >= 0 && !(b && (num(b.end) ?? num(b.start) ?? 0) >= e) ?{ kind: 'update', state: 'made', start: e - (num(up.seconds) || 0), end: e } : b;
    return r && r.kind === 'update' && r.state === 'made' && e >= 0 ? { ...r, ran: up.ran } : r; }; // in place once ended; null while one runs or with none
  function lastBuild(b, live) {
    if (!(b && !live && MAPS[b.state])) return null;
    // Its result as a chip, then measures: the files it ran again, how long it took and when it ended; its reason a sentence.
    const T = S.ctx.text, res = S.ctx.h('p', 'tests-map-result fact-row');
    res.append(S.ctx.chip(`Last ${b.kind === 'update' ? 'update' : 'build'}: ${MAPS[b.state]}`, b.state === 'made' ? 'ok' : b.state === 'failed' ? 'bad' : 'quiet'));
    res.append(...[num(b.ran) !== null ? T.measure('Ran again', plural(b.ran, 'test file', 'test files')) : null, num(b.start) !== null && num(b.end) !== null ? T.measure('Took', mmss(b.end - b.start)) : null,
      num(b.end) !== null ? T.measure('Ended', S.ctx.when(at(b.end))) : null, typeof b.reason === 'string' && b.reason ? S.ctx.h('span', 'board-from', b.reason) : null].filter(Boolean));
    return res;
  }
  // Update the test map (a map behind main, also one a failed run kept), Build the test map (tool and suite time named); or, while either runs, Stop.
  function mapCtl(m, b, live) {
    const h = S.ctx.h, ctl = h('div', 'tests-act-row'), behind = (m.state === 'made' || m.state === 'failed') && num(m.age) > 0;
    if (live) {
      ctl.append(button('Stop', 'btn-quiet', 'map-stop', 'Stop the build of the test map', () => send('testmap', ['stop'], (t) => `Stop sent: the build of the test map. ${t}`)));
    } else if (m.state !== 'running' && m.state !== 'off' && !S.mapSent) {
      if (m.tool) {
        const start = (k) => () => { S.mapRefused = null; const was = b ? b.start : null, made = m.made;
          send('testmap', [k], (t) => `${/^conveyor: updated /.test(t) ? '' : 'Started: '}${t.replace(/^conveyor: /, '')}`, () => { S.mapSent = { was, made }; }, (why) => { S.mapRefused = why; }); };
        ctl.append(...(behind ? [button('Update map', 'btn-primary', 'map-update', 'Update the test map', start('update')), h('span', 'board-from', 'Runs again only the test files that changed or cover a changed file.')] : []),
          button(m.state === 'made' ? 'Rebuild' : 'Build the test map', behind ? 'btn-quiet' : 'btn-primary', 'map-build', 'Build the test map', start('build')));
        ctl.append(h('span', 'board-from', `Runs the whole suite once with ${m.tool}. ${num(m.suiteSec) === null
          ? 'No whole-suite run is recorded: it takes about as long as the whole suite, or more.'
          : `The last whole-suite run took ${mmss(m.suiteSec)}: it takes about that long, or more.`}`));
      } else if (window.DASH_TESTS_RULES.mapOwn(m)) {
        ctl.append(h('span', 'board-from', `${S.ctx.cap(m.toolWhy || 'the project keeps this map itself: Conveyor does not make it')}.`));
      } else {
        ctl.append(h('span', 'board-from', `No test map can be made: ${m.toolWhy || 'no coverage tool'}.`));
      }
    }
    return ctl;
  }

  // A control that is used tells which panel's note says what it did (say()).
  const hooked = new WeakSet();
  function hook(el, from) {
    if (hooked.has(el)) return;
    hooked.add(el);
    ['click', 'change', 'input', 'keydown'].forEach((e) => el.addEventListener(e, () => { S.from = from; }, true));
  }
  // A panel's note, which keeps the text it said over a new draw.
  function noteOf(el) {
    const note = S.ctx.h('p', 'board-note tests-note'), was = el.querySelector('.tests-note');
    note.setAttribute('aria-live', 'polite');
    if (was) note.textContent = was.textContent;
    return note;
  }
  // While a change waits for its answer, the panel's controls wait too, except those that only show or pick.
  function still(root) {
    if (!S.busy) return;
    root.querySelectorAll('button, input, select, textarea').forEach((b) => {
      if (b.matches('[data-local], .vfy-search, .vfy-kpi, .output-copy, [data-act="reset-filters"], input[type="checkbox"][data-act="suite-card"]')) return;
      if (['pattern-preview', 'pattern-expand-specs', 'pattern-expand-IDs', 'pattern-entries', 'pattern-radar',
        'pattern-search', 'pattern-sort', 'pattern-reset', 'pattern-copy', 'pattern-copy-ids', 'pattern-spec-copy',
        'pattern-card', 'pattern-clear', 'pattern-harm', 'pattern-harm-all', 'pattern-harm-clear',
        'pattern-drop', 'pattern-drop-all', 'pattern-drop-clear'].includes(b.dataset.act)) return;
      if (!['filter', 'edits-filter', 'open', 'goto', 'copy', 'search', 'select', 'select-all', 'select-pick', 'more', 'timeline-all', 'judge-report', 'list-more', 'list-all'].includes(b.dataset.act) && !/^(sort|figure|tab|tl)-/.test(b.dataset.act || '')) b.disabled = true;
    });
  }
  // Both panels are drawn in place (#1938, parts/rules-place.js placed): a draw makes the parts anew, and a row with
  // the key of one on the page (a file, a setting, a figure, a filter, a control) keeps its node and shows its copy's
  // text; the rows that came are added and those that left are taken out. The controls of stay are kept and show their
  // new copy: a button (button(): its onclick) and the header checkbox (its onchange) take their new copy's handler,
  // which reads the new snapshot; the search, a row's checkbox, a figure, a link and a fold read only the page and S.
  // So a button whose count changed (a filter chip, a tab) and a group that holds buttons (Failures with Debug, a
  // judge's line with Full report) keep their nodes. Another control (a setting's field, a pick), and its part, is put
  // in as its new copy at each draw: its handler reads the snapshot and the parts beside it in its copy. The field
  // the user is in is the one kept, when it is drawn the same (graft, rules-place.js): it takes its copy's handlers. A fold
  // (details: the files not mapped, an answer's text) and a group of rows (an opened file's tabs, its
  // Failures and actions, the Auto-file guards and rules) is a box of rows: it keeps its node, so it stays open, and
  // its rows are put in place in it (an open Debug a case box under them is put in as its new copy). A row's key is the data it shows (item: an edit by its card and file, an event, a failure, a match, a log
  // line), never its place in the list.
  const PLACE = { ids: ['item', 'file', 'limit', 'rule', 'figure', 'filter', 'id', 'issue', 'pane', 'act'],
    nest: ['section, ul, ol, li, table, thead, tbody, tr, th, td, details, summary, .tests-scroll, .tests-filters, .rules-stats',
      '.rules-row, .rules-key, .rules-marks, .tests-result-line, .tests-more, .tests-tabs, .tests-overview, .tests-latest',
      '.vfy-head, .vfy-scan-row, .vfy-filters, .vfy-tools, .vfy-meta, .vfy-footer, .vfy-pair',
      '.vfy-kpis, .vfy-tabs, .vfy-scanbar, .vfy-selbar, .vfy-dismiss-bar, .vfy-quotes, .vfy-dock',
      '.tests-timeline, .tests-auto-guards, .tests-auto-rules, .tests-rule, .tests-failures, .tests-acts'].join(', '),
    stay: 'button.btn, .vfy-search, [data-act="search"], [data-act="select"], [data-act="select-all"], [data-act^="figure-"], a[href], details, summary' };
  // A panel's box (cls) the parts go in: made with the panel's note at its first draw, or after a state (No tests to
  // show) took its place.
  function rootOf(el, cls) {
    const was = el.querySelector(':scope > .tests');
    if (was) return was;
    const root = S.ctx.h('div', cls);
    el.replaceChildren(root, noteOf(el));
    return root;
  }
  // The Test settings panel (#1088): Test actions, Test limits, Test history, Test-speed survey and Auto-file. With no test figures (the pack does not
  // read: tests is null) it says so and holds none of them: Test limits and Auto-file read the figures, and the Tests
  // model is only for Judge and Explain the slowdown, which act on the table's files, and there is no table then.
  function drawSet() {
    const el = S.setEl, h = S.ctx.h;
    hook(el, 'set');
    if (S.d.repo === null) {
      el.replaceChildren(S.ctx.state('empty', 'No test settings to show', 'Conveyor did not run on this project on the build machine yet. Pick a project under Show, above the tabs.'));
      return;
    }
    // Drawn inside placed() (a function, not the parts): a kept field takes the handlers the draw adds to its copy (carry, parts/app-parts.js).
    const parts = () => (tests() ? [window.DASH_APP.use('verify-ui', S.ctx).panelHeadEl('Test Settings & Auto-file', headChips(), S.d.repo), actionsHead(), limits(), autofile()].filter(Boolean)
      : [h('p', 'warn-note', 'Conveyor could not read the test settings of this project. Its pack does not read, or the build machine runs an older Conveyor.')]);
    placed(rootOf(el, 'tests tests-set vfy-panel'), parts, still, S.ctx, PLACE);
  }
  // The table's empty state: no card with file times ran its tests on this project yet.
  const noTimes = () => S.ctx.state('empty', 'No file times for this project',
    'Conveyor records the times of each test file from the test runner\'s own report (the pack\'s test.report), or when the test command prints a "TESTRUN sec" line for it. The helper conveyor/tools/testtime.sh prints this line. The table starts when the first card with file times runs its tests.');
  // A file selected or open in an active-file preview/menu that is no longer an active tracked file is cleared.
  function pruneActiveState(files) {
    const active = new Set(files.map((f) => f.file));
    S.sel.forEach((x) => { if (!active.has(x)) S.sel.delete(x); });
    if (!S.sel.size) S.answers = null;
    if (S.ask && S.ask.repo === S.d.repo && typeof S.ask.file === 'string' && !active.has(S.ask.file)) S.ask = null;
    if (S.menu && !active.has(S.menu)) S.menu = null;
    if (S.debugAsk && S.debugAsk.repo === S.d.repo && !active.has(S.debugAsk.file)) S.debugAsk = null;
  }
  // Build the Tests panel's child sections for the active view (called inside placed() so kept fields take fresh handlers).
  function testsParts(has, t, every, files, deleted, gone) {
    const chips = headChips();
    const title = has('table') ? 'File Explorer' : has('map') ? 'Test Map & Suite Speed'
      : has('history') ? 'Edits, Removed & Actions' : 'Suite Reset';
    const parts = has('patterns') ? [] : [window.DASH_APP.use('verify-ui', S.ctx).panelHeadEl(title, chips, S.d.repo)];
    // The Suite speed box, beside the Test map (ct-board.css): parts/tests-suite.js
    if (has('map')) parts.push(...suitePart(obj(S.d.testMap) ? mapPart(S.d.testMap) : null));
    if (has('patterns')) parts.push(patternsPart(chips));
    if (has('reset') && !has('table')) parts.push(resetPart());
    if (!t) {
      // index.html's Commit Patterns view draws its box alone: it reads no test figures.
      if (has('table') || has('map') || has('history')) parts.push(S.ctx.h('p', 'warn-note', 'Conveyor could not read the test figures of this project. Its pack does not read, or the build machine runs an older Conveyor.'));
      return parts;
    }
    if (has('table')) {
      const counts = countsOf(files);
      if (S.filter !== 'all' && !counts[S.filter]) S.filter = 'all';
      parts.push(figures(files, counts), files.length ? table(files, counts) : noTimes());
    }
    if (has('history')) parts.push(...historyParts(every, files, deleted, gone, historicalSection));
    if (has('table') && S.sel.size) parts.push(selBar(files));
    return parts;
  }
  function drawTests() {
    cancelSearch();
    const el = S.el;
    hook(el, 'tests');
    if (S.d.repo === null) {
      el.replaceChildren(S.ctx.state('empty', 'No tests to show', 'Conveyor did not run on this project on the build machine yet. Pick a project under Show, above the tabs.'));
      return;
    }
    const has = viewHas(), t = tests(), every = list(t && t.files).filter((f) => obj(f) && typeof f.file === 'string');
    const { activeTestFile, historicalTestFile } = window.CT_SHELL;
    // Active tracked files show in File Explorer; files deleted outside Optimize (tracked false, removed false) show
    // read-only under Deleted from main in Edits, Removed & Actions; files a landed Optimize deleted or merged (removed) show under Removed by Optimize.
    const files = every.filter(activeTestFile), deleted = every.filter(historicalTestFile), gone = every.filter((f) => f.removed === true);
    pruneActiveState(files);
    // The table scrolls sideways when wider than the panel (ct-board.css): a new snapshot keeps its place.
    const side = el.querySelector('.tests-scroll'), left = side ? side.scrollLeft : 0;
    // An opened row's tab pane scrolls inside (ct-views.css): a new snapshot keeps the place read in it, by file and tab,
    // also where the pane is put in anew (its file's row opened again by its key).
    const paneKey = (p) => `${(p.closest('[data-file]') || { dataset: {} }).dataset.file}|${p.dataset.pane}`;
    const read = new Map(Array.from(el.querySelectorAll('.tests-pane'), (p) => [paneKey(p), p.scrollTop]));
    const root = rootOf(el, 'tests');
    root.classList.toggle('vfy-panel', !has('patterns'));
    S.ctx.toggle(root, 'tests-has-selbar', S.sel.size > 0 && has('table'));
    const prevMarks = S.marksCache, prevSpine = S.spineIndex, prevHollow = S.hollowIndex;
    S.marksCache = new Map();
    S.spineIndex = window.DASH_TESTS_RULES.spineSet(t && t.spine);
    S.hollowIndex = window.DASH_TESTS_RULES.hollowIndex(ta().actions);
    try {
      placed(root, () => testsParts(has, t, every, files, deleted, gone), still, S.ctx, PLACE);
    } finally {
      S.marksCache = prevMarks; S.spineIndex = prevSpine; S.hollowIndex = prevHollow;
    }
    const wide = root.querySelector('.tests-scroll');
    if (wide && wide.scrollLeft !== left) wide.scrollLeft = left;
    root.querySelectorAll('.tests-pane').forEach((p) => { const top = read.get(paneKey(p)); if (top) p.scrollTop = top; });
  }
  window.DASH_APP.part('tests-rows', function (shared) {
    ({ NEVER, ROWS, PACK, CONTROL, MARKS, S, num, list, obj, one, pct, tests, settings, dk, shown, marks, look, timed, wallOnly,
      clockTook, COLS, SORTS, say, button, row, section, setting, control, ENDED, SENDING, ta, actions, mmss, hollowOf, proxyOf,
      proxySaid, hollowSaid, verdictOf, causesOf, causeSaid, failsOf, caughtOf, partsOf, kindSaid, casesSaid, plural,
      failKinds, mutDone, mutQueued, survivors, trimmed, mutState, mutCell, progress, send, verdictChip, reasonOf, box,
      rowAction, caseHit, shows, neverWhy, wholeCost, wallWhy, runBy, stepButtons, judged, rowActions,
      actionsHead, selBar, optsOf, gainOf, helpedChip, optParts, optRuns,
      optRunSaid, historyParts, weakened, editsOf, editSaid, editIssue, surveyPart, autofile, anyIssueUrl,
      COUNT, debugBtn, debugBox, debugRun, suitePart, patternsPart, resetPart, headRow, sortPick, draw, cancelSearch, flushSearch, scheduleSearch, viewHas, headChips } = shared);
    ({ placed } = window.DASH_APP.use('rules-place'));
    return { drawSet, drawTests };
  });
})();

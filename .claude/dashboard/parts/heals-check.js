// SPDX-License-Identifier: Apache-2.0
// The Self-heals tab's Check which are fixed (parts/heals-page.js asks for it by name, DASH_APP.use, with what it
// shares): `conveyor.sh heals check` (lib/healscheck.sh) of the one project the page shows, and what the snapshot gives
// of it (the project's check: its record, and each entry's own check). Its parts:
//   the Checks & Auto-Fix button: on a second click (twice(), app.js: a check costs model
//     time) it posts control {action: heals-check}; its ask names the entries and the cost, the last done check's usd
//     for each entry it read when it ran on the models a check runs on now, else ESTIMATE an entry with both readers at
//     the default, else "no estimate for this model". The texts name the two readers by the models the check ran on (namesOf). While a check runs it is Stop check (heals-check-stop of its run id). With more
//     than one project shown it is disabled, as Audit is; under it, the last done check's line (sh-read);
//   the check box in the Checks & Auto-Fix pane: a state chip, main's commit and the usd; three step cards while it is not done, its
//     four result tiles and what each model read once done; not drawn with no check;
//   the chip of an entry row (rowChips), the detail panel's Last check with Drop as fixed (`heals fixed`) and Keep
//     (`heals check keep`) for an entry marked fixed-unchanged (detailEls; a Docs row of parts/heals-docs.js shows
//     both too), and the chip and line of an entry the check dropped (gone).
// A check reads the two lists: the ask counts the open entries of both, and the last check's line names the Docs part.
(() => {
  // The usd of an entry with no done check to count from (#2741: the default models, Haiku and Sonnet, at list price):
  // for those models alone (healsAtDefault, parts/board-seats.js); with another one there is no estimate until a check is done.
  const ESTIMATE = 0.02;
  // The step cards, each [key, name, what], n: the readers' short names (namesOf).
  const STEPS = [['first', (n) => `1. ${n.first} reads each entry`, (n) => `${n.first} reads each open entry in a copy of main, read-only.`],
    ['second', (n) => `2. ${n.second} reads again`, (n) => `${n.second} reads each entry that ${n.first} did not call open. Its verdict counts.`],
    ['files', () => '3. Did the file change?', () => 'For each fixed entry: did main change its file since the entry?']];
  const STATE = { running: ['Running', 'info'], done: ['Done', 'ok'], stopped: ['Stopped', 'quiet'], failed: ['Failed', 'bad'] };
  const VERDICT = { 'fixed-unchanged': ['Fixed, file unchanged', 'warn'], open: ['Open', 'quiet'], unsure: ['Unsure', 'quiet'], kept: ['Kept open', 'quiet'] };
  let S, h, said, plural, patch, send, audit, num, seats;
  const obj = (v) => (v && typeof v === 'object' && !Array.isArray(v) ? v : {});
  // The name of model id m a label gives: "Haiku" for claude-haiku-5-5; another id as it is.
  const short = (m) => { const x = /^claude-([a-z]+)/i.exec(String(m || '')); return x ? x[1].charAt(0).toUpperCase() + x[1].slice(1).toLowerCase() : String(m || 'the model'); };
  // The model step key of project list x runs on (healsOf, parts/board-seats.js): the control record's heals
  // (x.settings), else the step's default (x.stepModels).
  const modelOf = (x, key) => seats.healsOf(x && x.settings, x && x.stepModels, key, x && x.seats);
  // Whether each step of run g (check or fix) of list x is at its default (healsAtDefault, parts/board-seats.js).
  const atDefault = (x, g) => seats.healsAtDefault(x && x.settings, x && x.stepModels, g, x && x.seats);
  // The models check record rec's two readers ran on (models.first.model, models.second.model), each null when the
  // record keeps none (a check from before they were kept).
  const ranOn = (rec) => { const m = (k) => { const v = obj(obj(rec && rec.models)[k]).model; return typeof v === 'string' && v ? v : null; }; return { first: m('first'), second: m('second') }; };
  // The short names of the readers of check record rec (ranOn), not the ones chosen since: first and second; a
  // reader it keeps no model of, or no record, is "the first reader" or "the second reader".
  function namesOf(rec) {
    const m = ranOn(rec);
    return { first: m.first ? short(m.first) : 'the first reader', second: m.second ? short(m.second) : 'the second reader' };
  }
  // The one project's list (heals-audit's repoOf), else null; and its check record, else null.
  const listOf = () => { const repo = audit.repoOf(); return repo ? S.m.lists.find((x) => x.repo === repo) : null; };
  const listFor = (repo) => S.m.lists.find((x) => x.repo === repo) || null;
  const entriesOf = (x) => (x && Array.isArray(x.entries) ? x.entries.filter((e) => e && typeof e === 'object') : []);
  // A check's step names before they were first and second, as the snapshot reader reads them (checknames and checkby
  // of conveyor/pylib/snapshot/heals.py): a Board that keeps its last good data.js (dashboard_panels.sh) can serve them.
  const OLDSTEP = { haiku: 'first', sonnet: 'second' }, oldStep = (k) => typeof k === 'string' && Object.hasOwn(OLDSTEP, k);
  // Check record rec with old names (steps[].name, models.haiku, models.sonnet) read as first and second; a model key
  // whose new name is also there is kept as it is. A part of no shape it reads stays as it is.
  function checkNames(rec) {
    const s = rec.steps, m = rec.models, out = { ...rec };
    if (Array.isArray(s)) out.steps = s.map((x) => (x && typeof x === 'object' && oldStep(x.name) ? { ...x, name: OLDSTEP[x.name] } : x));
    if (m && typeof m === 'object' && !Array.isArray(m)) {
      out.models = Object.fromEntries(Object.entries(m).map(([k, v]) => [oldStep(k) && !Object.hasOwn(m, OLDSTEP[k]) ? OLDSTEP[k] : k, v]));
    }
    return out;
  }
  // The reader of an entry's check (check.by), an old name read as first or second.
  const byOf = (c) => (oldStep(c.by) ? OLDSTEP[c.by] : c.by);
  const recOf = (x) => (x && x.check && typeof x.check === 'object' && STATE[x.check.state] ? checkNames(x.check) : null);
  // The readers' short names (namesOf) of an entry's check c: the models c keeps (models.first.model,
  // models.second.model; healscheckmark(), lib/healscheck.sh), as a later check writes over the record; else those of
  // check record rec (recOf's) when it made c (c.run: its id), for a check from before an entry kept them.
  const checkNamesOf = (c, rec) => { const m = ranOn(c); return namesOf(m.first || m.second ? c : rec && c.run && rec.id === c.run ? rec : null); };
  const runNames = (repo, c) => checkNamesOf(c, recOf(listFor(repo)));
  const day = (t, time) => { const ms = S.ctx.parse(t); return ms === null ? 'not read' : S.ctx.stamp(ms, { date: true, time, showZone: time }); };
  const read = (rec) => num(obj(obj(rec.models).first).entries);
  // What the page draws of check record rec (recOf's): the title line's count, a step card's done and of, the Still
  // open tile's split; and who read an entry's check c. n: the readers' short names (namesOf).
  const fixedOf = (rec) => { const c = obj(rec.counts); return `${(num(c.fixedDropped) || 0) + (num(c.fixedUnchanged) || 0)} fixed of ${read(rec) || 0}`; };
  // The Docs part of fixedOf's count: ", N of them docs" from counts.docs (lib/healscheck.sh: the totals count the two
  // lists, docs the docs list's part), "" for a record that keeps no docs part (a check from before it read the docs list).
  const docsOf = (rec) => { const c = obj(rec.counts).docs; if (!c || typeof c !== 'object' || Array.isArray(c)) return ''; return `, ${(num(c.fixedDropped) || 0) + (num(c.fixedUnchanged) || 0)} of them docs`; };
  const stepOf = (rec, k) => { const s = obj((Array.isArray(rec.steps) ? rec.steps : []).find((y) => obj(y).name === k)); return { done: num(s.done) || 0, of: num(s.of) || 0 }; };
  // A record from before it kept each reader's open count: the entries of list es that this check (its id) marked open,
  // by their reader, when they are all still on the list (as many as counts.open), else no split.
  function splitOf(rec, n, es = []) {
    const kept = (k) => num(obj(obj(rec.models)[k]).open);
    const mine = es.map(markOf).filter((c) => c && c.verdict === 'open' && rec.id && c.run === rec.id);
    const by = (k) => mine.filter((c) => byOf(c) === k).length, all = mine.length === num(obj(rec.counts).open);
    const open = (k) => (kept('first') !== null && kept('second') !== null ? kept(k) : all ? by(k) : null);
    return open('first') !== null && open('second') !== null ? `${open('first')} ${n.first} · ${open('second')} ${n.second}` : '';
  }
  const readBy = (c, n) => (byOf(c) === 'second' ? `${n.first}, then ${n.second}` : n.first);
  // An effort as the price reads it: null for the default (medium or empty string), else the effort string.
  const effortOf = (e) => (typeof e === 'string' && e && e !== 'medium' ? e : null);
  // Whether a run's recorded effort (ran) matches the effort now: a pre-upgrade record that did not record effort
  // (not a string) could have run at any effort and never matches.
  const sameEffort = (ran, now) => typeof ran === 'string' && effortOf(ran) === effortOf(now);
  // What a check of n entries costs, in usd: the last done check's (rec) usd for each entry it read, when its readers
  // ran on the models and recorded efforts a check runs on now (now: {first, second, efforts: {first, second}}); else
  // ESTIMATE an entry while both readers are at the default (dflt), else null: the Board has no estimate for that model.
  function estimate(rec, n, dflt, now) {
    const m = ranOn(rec), ms = obj(rec && rec.models), at = obj(now && now.efforts);
    const same = (m.first || m.second ? !!now && m.first === now.first && m.second === now.second : dflt)
      && ['first', 'second'].every((k) => sameEffort(obj(ms[k]).effort, at[k]));
    const per = same && rec && rec.state === 'done' && num(rec.usd) !== null && read(rec) ? rec.usd / read(rec) : dflt ? ESTIMATE : null;
    return per === null ? null : per * n;
  }
  // The ask of a start of n entries at usd (estimate's).
  const askOf = (n, usd) => `Click again to check ${plural(n, 'entry', 'entries')} (${usd === null ? 'no estimate for this model' : `about ${S.ctx.money(usd)}`})`;
  // POST control {action, args} for repo through ACT_FEEDBACK; host facts show in .af-sum or toast.
  function post(action, args, repo, fail, fb = null) {
    const ctx = S.ctx, af = window.ACT_FEEDBACK;
    const fbKey = fb?.key || `heals-post:${repo}:${action}:${args.join(':')}`;
    const focus = fb?.focus || action;
    const verb = fb?.running || (action.endsWith('-stop') ? 'Stopping' : action.endsWith('-land') ? 'Landing' : action === 'heals' && args[0] === 'keep' ? 'Keeping' : 'Starting');
    const done = fb?.done || (action.endsWith('-stop') ? 'Stopped' : action.endsWith('-land') ? 'Landed' : action === 'heals' && args[0] === 'keep' ? 'Kept open' : 'Started');
    const ctrl = af ? af.start({
      key: fbKey, focus, btn: fb?.btn, repo, multiRepo: Boolean(fb?.multiRepo), page: 'Self-heals', dest: 'selfheals', sub: fb?.sub || 'tools',
      running: verb, done, onDraw: () => ctx.redraw(), onRetry: () => post(action, args, repo, fail, fb),
    }) : null;
    if (af && !ctrl) return Promise.resolve();
    S.busy = true; S.note = ''; ctx.redraw();
    return ctx.post('control', { action, args, repo })
      .then((res) => window.DASH_APP.textOrStatus(res).then((t) => ({ ok: res.ok, said: String(t).trim() || `the build machine answered ${res.status}` })), (e) => ({ ok: false, localError: e?.localError, said: window.DASH_APP.NO_ANSWER }))
      .then((a) => {
        S.busy = false;
        if (a.ok) {
          if (ctrl) ctrl.ok({ note: a.said });
          else S.note = a.said;
        } else {
          const reason = a.localError || `${fail}: ${ctx.refusal(a.said)}`;
          if (ctrl) ctrl.fail({ reason });
          else S.note = reason;
        }
        ctx.redraw();
      });
  }

  // ---- the title line ----
  // A button for what the check is now (sig: the project, and start with its ask or stop with the run), made anew when
  // that changes, armed or not: twice() keeps the ask it was given, and the second click acts on the project and the
  // run the first click confirmed (repo; run, the id a stop names: `heals check stop <run id>` stops no other check,
  // such as one started from the CLI since the Board last drew), never on another one shown since.
  function make(sig, stop, ask, repo, run) {
    const focus = stop ? 'heals-check-stop' : 'heals-check';
    const b = S.ctx.text.fill(h('button', 'btn btn-primary sh-check-btn'), stop ? 'Stop check' : 'Run check now', null, new Set(), 'notes');
    b.type = 'button'; b.dataset.act = stop ? 'heals-check-stop' : 'heals-check'; b.dataset.focus = focus; b.dataset.sig = sig;
    if (!sig) return b;
    const words = S.ctx.text.fill(document.createDocumentFragment(), stop ? 'Click again to stop the check' : ask, null, new Set(), 'notes');
    return S.ctx.twice(b, stop ? 'final' : 'spend', words, () => {
      if (repo) post(stop ? 'heals-check-stop' : 'heals-check', stop ? [run] : [], repo, stop ? 'Not stopped' : 'Not started',
        { key: `heals-check:${repo}:${stop ? `stop:${run}` : 'start'}`, focus, btn: b, running: stop ? 'Stopping' : 'Starting', done: stop ? 'Check stopped' : 'Check started' });
    });
  }
  const button = () => make('', false, '', null);
  const readEl = () => h('p', 'sh-read sh-check-read');
  // At each draw of the title line: the button and the last done check's line.
  function draw(head) {
    const x = listOf(), rec = recOf(x), n = entriesOf(x).length + entriesOf(x && x.docs).length, r1 = modelOf(x, 'check.first'), r2 = modelOf(x, 'check.second');
    const now = { first: r1.model, second: r2.model, efforts: { first: r1.effort, second: r2.effort } };
    const ask = askOf(n, estimate(rec, n, atDefault(x, 'check'), now));
    const repo = x ? x.repo : null, stop = !!rec && rec.state === 'running', sig = JSON.stringify([repo, stop ? `stop|${rec.id}` : `start|${ask}`]);
    let b = head.querySelector('.sh-check-btn');
    if (b.dataset.sig !== sig) { window.ACT_FEEDBACK?.clearSiblings?.(b); const f = make(sig, stop, ask, repo, stop ? rec.id : null); b.replaceWith(f); b = f; }
    b.disabled = !x || S.busy;
    if (x) { b.dataset.focus = stop ? 'heals-check-stop' : 'heals-check'; S.ctx.setAttr(b, 'title', 'Checks each open entry of the Self-heals and Docs lists against main. Drops the fixed entries whose file changed, and marks the others for you'); }
    else { delete b.dataset.focus; audit.choose(b); }
    if (x) window.ACT_FEEDBACK?.apply?.(b, `heals-check:${repo}:${stop ? `stop:${rec.id}` : 'start'}`);
    const line = head.querySelector('.sh-check-read'), done = rec && rec.state === 'done';
    line.hidden = !done;
    if (done) S.ctx.setText(line, `last check ${day(rec.ended, true)}, ${fixedOf(rec)}${docsOf(rec)}`);
  }

  // ---- the check box ----
  function summary(rec) {
    const c = rec.state === 'done' ? obj(rec.counts) : {};
    return [['Dropped fixed', num(c.fixedDropped)], ['Still present', num(c.open)], ['Fixed-unchanged', num(c.fixedUnchanged)]];
  }
  function drawRuns(box, lists, record, results, cost) {
    const ctx = S.ctx, { kpiTileEl } = window.DASH_APP.use('verify-ui', ctx);
    box.hidden = !lists.length;
    patch(box, lists.map((x) => {
      const run = h('section', 'sh-tool-run'), head = h('div', 'sh-chk-head'), rec = record(x);
      run.dataset.key = x.repo;
      head.append(said(h('strong'), x.repo, x));
      run.append(head);
      if (!rec) {
        head.append(ctx.chip('No run recorded', 'quiet'));
        return run;
      }
      head.append(ctx.chip(...STATE[rec.state]));
      if (rec.ended || rec.started) head.append(h('span', 'sh-hint', day(rec.ended || rec.started, true)));
      if (rec.state === 'failed' && rec.reason) run.append(said(h('p', 'sh-hint'), rec.reason, x));
      const tiles = h('div', 'vfy-kpis');
      for (const [label, value] of results(rec)) tiles.append(kpiTileEl({ label, value: value ?? '—' }));
      tiles.append(kpiTileEl({ label: cost, value: ctx.money(rec.usd) }));
      run.append(tiles);
      return run;
    }));
  }
  const boxEl = () => { const box = h('section', 'sh-chk'); box.hidden = true; return box; };
  function drawBox(m) {
    const ctx = S.ctx, box = S.parts.chkBox, x = listOf(), rec = recOf(x);
    if (!x) return drawRuns(box, m.lists, recOf, summary, 'Last run cost');
    box.hidden = !rec;
    if (!rec) { box.replaceChildren(); return; }
    const [word, tone] = STATE[rec.state], t0 = ctx.parse(rec.started), t1 = ctx.parse(rec.ended);
    const when = rec.state === 'running' ? (t0 === null ? '' : ` · ${ctx.dur(Math.max(0, m.now - t0) / 1000)}`)
      : rec.state === 'done' ? ` · ${day(rec.ended, true)}${t0 !== null && t1 !== null ? ` · ${ctx.dur(Math.max(0, t1 - t0) / 1000)}` : ''}` : '';
    const head = h('div', 'sh-chk-head');
    head.append(h('h3', 'sh-sub', 'Check which are fixed'), ctx.chip(`${word}${when}`, tone));
    if (typeof rec.sha === 'string' && rec.sha) head.append(ctx.chip(rec.sha.slice(0, 7), 'quiet'));
    head.append(ctx.chip(`${ctx.money(rec.usd)}${rec.state === 'running' ? ' so far' : ''}`, 'quiet'));
    const out = [head];
    if (rec.state === 'failed' && rec.reason) out.push(said(h('p', 'sh-hint'), `Why it failed: ${rec.reason}`, x));
    out.push(...(rec.state === 'done' ? doneEls(rec, namesOf(rec), entriesOf(x)) : [stepsEl(rec, namesOf(rec))]));
    patch(box, out);
  }
  function stepsEl(rec, names) {
    const box = h('div', 'sh-chk-steps');
    STEPS.forEach(([k, name, what]) => {
      const { done, of } = stepOf(rec, k), card = h('div', 'sh-chk-step');
      const bar = h('span', 'meter'), fill = h('span', 'meter-fill');
      fill.style.transform = `scaleX(${of ? Math.min(1, done / of) : 0})`;
      bar.append(fill);
      const top = h('p', 'sh-chk-step-name');
      top.append(h('strong', null, name(names)), S.ctx.chip(`${done} / ${of}`, of && done >= of ? 'ok' : 'info'));
      card.dataset.step = k;
      card.append(top, bar, h('p', 'sh-chk-step-what', what(names)));
      box.append(card);
    });
    return box;
  }
  // Still open is the check's own count and split by model, as its record keeps them (healscheckmark(),
  // lib/healscheck.sh): an entry it marked open can leave the list since (a batch card takes it, a landing drops it),
  // and the snapshot shows no batched entry. A record with no split (a check before the split was kept) counts the
  // split from the list's entries (es) that it marked open, while all of them are still there (splitOf); else none.
  // names: the readers' short names (namesOf).
  function doneEls(rec, names, es) {
    const ctx = S.ctx, c = obj(rec.counts), split = splitOf(rec, names, es), tiles = h('div', 'sh-tiles sh-chk-tiles');
    [['dropped', 'Fixed on main, dropped', 'ok', c.fixedDropped, 'left the list as fixed'], ['unchanged', 'Fixed, file unchanged', 'warn', c.fixedUnchanged, 'on the list, marked for you'],
      ['open', 'Still open', '', c.open, split], ['unsure', 'Unsure', '', c.unsure, `${names.second} could not tell`]].forEach(([k, label, tone, n, sub]) => {
      const t = h('div', `sh-tile${tone ? ` is-${tone}` : ''}`);
      t.dataset.result = k;
      t.append(h('span', 'sh-tile-label', label), h('span', 'sh-tile-n', String(num(n) || 0)), h('span', 'sh-tile-sub', sub));
      tiles.append(t);
    });
    const dl = h('dl', 'sh-facts sh-chk-models'), fact = (k, v) => dl.append(h('dt', null, k), h('dd', null, v));
    const model = (k) => { const v = obj(obj(rec.models)[k]); return `${plural(num(v.entries) || 0, 'entry', 'entries')} · ${ctx.money(v.usd)}`; };
    fact(names.first, model('first'));
    fact(names.second, model('second'));
    fact('Per entry', read(rec) && num(rec.usd) !== null ? ctx.money(rec.usd / read(rec)) : ctx.money(null));
    return [tiles, dl];
  }

  // ---- an entry ----
  // The check of entry e that marks it (a verdict), else null.
  const markOf = (e) => (e && e.check && VERDICT[e.check.verdict] ? e.check : null);
  const marked = (e) => (markOf(e) || {}).verdict === 'fixed-unchanged';
  // An entry row's chip, before its kind chip: none for an entry with no check.
  function rowChips(e) {
    const c = markOf(e);
    if (!c) return [];
    return [S.ctx.chip(c.verdict === 'fixed-unchanged' ? 'Check: fixed, file unchanged' : `Check: ${VERDICT[c.verdict][0].toLowerCase()} · ${day(c.time, false)}`, VERDICT[c.verdict][1])];
  }
  // The detail panel's Last check of row r, keyed (a refresh that puts it in or takes it out keeps the other parts).
  function detailEls(r) {
    const ctx = S.ctx, e = r.e, c = markOf(e);
    if (!c) return [];
    const box = h('div', 'sh-last-check'), dl = h('dl', 'sh-facts'), fact = (k, ...v) => { const dd = h('dd', null); dd.append(...v); dl.append(h('dt', null, k), dd); };
    box.dataset.key = 'check';
    fact('Verdict', ctx.chip(VERDICT[c.verdict][0], VERDICT[c.verdict][1]));
    fact('Read by', [readBy(c, runNames(e.repo, c)), day(c.time, false), typeof c.sha === 'string' ? c.sha.slice(0, 7) : ''].filter(Boolean).join(' · '));
    fact('Why', said(h('span', null), c.why || 'The check gave no reason.', e));
    if (typeof c.file === 'string' && c.file) fact('File', window.DASH_APP.text.codeEl(e.repoUrl, c.file, new Set(), 'sh-file').el, ' · no change since the entry');
    box.append(h('p', 'sh-label', 'Last check'), dl);
    if (c.verdict === 'fixed-unchanged') {
      const acts = h('div', 'sh-acts'), drop = h('button', 'btn btn-primary', 'Drop as fixed'), keep = h('button', 'btn btn-quiet', 'Keep (clear the mark)');
      const now = () => S.m.es.concat(S.m.docs).find((x) => x.key === r.key && marked(x.e));  // a Docs row's too (parts/heals-docs.js)
      drop.type = 'button'; drop.dataset.act = 'heals-fixed'; drop.dataset.focus = `heals-fixed:${r.key}`; drop.disabled = S.busy;
      keep.type = 'button'; keep.dataset.act = 'heals-keep'; keep.dataset.focus = `heals-keep:${r.key}`; keep.disabled = S.busy;
      ctx.twice(drop, 'final', 'Click again to drop it as fixed', () => { const x = now(); if (x) send([x], 'fixed', { focus: drop.dataset.focus, btn: drop }); });
      keep.addEventListener('click', (ev) => { if (keep.disabled || ev.currentTarget?.dataset?.afRetry) return; const x = now(); if (x) post('heals', ['keep', x.e.id], x.e.repo, 'Not kept', { key: `heals-keep:${r.key}`, focus: keep.dataset.focus, btn: keep, multiRepo: true, sub: document.documentElement.dataset.ctSub || 'entries', running: 'Keeping', done: 'Kept open' }); });
      acts.append(drop, keep);
      window.ACT_FEEDBACK?.apply?.(drop, `heals:fixed:${drop.dataset.focus}`);
      window.ACT_FEEDBACK?.apply?.(keep, `heals-keep:${r.key}`);
      box.append(acts);
    }
    return [box];
  }
  // A dropped entry the check found fixed: its chip in the row's meta line, and the second reader's sentence as a line.
  // Only the check's own drop (its check has no verdict) and Drop as fixed of its fixed-unchanged mark are; an entry a
  // landing fixed (dropped.filed: its card) keeps whatever mark it had, the first reader's open one too, and is not the check's.
  function gone(e, meta) {
    const c = e.check;
    if (!e.dropped || e.dropped.why !== 'fixed' || (e.dropped.filed ?? null) !== null || !c || typeof c !== 'object' || !c.run
      || !(c.verdict === undefined || c.verdict === 'fixed-unchanged')) return [];
    meta.append(S.ctx.chip(`Fixed on main · check of ${day(c.time, false)}`, 'ok'));
    return c.why ? [said(h('p', 'sh-fix sh-check-why'), `${runNames(e.repo, c).second}: ${c.why}`, e)] : [];
  }
  window.DASH_APP.part('heals-check', (shared) => {
    ({ S, h, said, plural, patch, send, audit, num, seats } = shared);
    // post, day, STATE, short, modelOf, atDefault, seats: Fix comments' too (parts/heals-fix.js)
    return { seats, atDefault, namesOf, checkNamesOf, button, readEl, draw, boxEl, drawBox, drawRuns, summary, marked, rowChips, detailEls, gone, post, day, STATE, short, modelOf, recOf, fixedOf, docsOf, stepOf, splitOf, readBy, estimate, effortOf, sameEffort, ESTIMATE };
  });
})();

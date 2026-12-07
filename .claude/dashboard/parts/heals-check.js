// SPDX-License-Identifier: Apache-2.0
// The Self-heals tab's Check which are fixed (parts/heals-page.js asks for it by name, DASH_APP.use, with what it
// shares): `conveyor.sh heals check` (lib/healscheck.sh) of the one project the page shows, and what the snapshot gives
// of it (the project's check: its record, and each entry's own check). Its parts:
//   the title line's button, after Audit self-heal patterns: on a second click (twice(), app.js: a check costs model
//     time) it posts control {action: heals-check}; its ask names the entries and the cost, the last done check's usd
//     for each entry it read, else ESTIMATE an entry. While a check runs it is Stop check (heals-check-stop of its run id). With more
//     than one project shown it is disabled, as Audit is; under it, the last done check's line (sh-read);
//   the check box under the tiles: a state chip, main's commit and the usd; three step cards while it is not done, its
//     four result tiles and what each model read once done; not drawn with no check;
//   the chip of an entry row (rowChips), the detail panel's Last check with Drop as fixed (`heals fixed`) and Keep
//     (`heals check keep`) for an entry marked fixed-unchanged (detailEls), and the chip and line of an entry the
//     check dropped (gone).
(() => {
  const ESTIMATE = 0.02;  // the usd of an entry with no done check to count from (#2741: Haiku and Sonnet at list price)
  const STEPS = [['first', '1. Haiku reads each entry', 'Haiku reads each open entry in a copy of main, read-only.'],
    ['second', '2. Sonnet reads again', 'Sonnet reads each entry that Haiku did not call open. Its verdict counts.'],
    ['files', '3. Did the file change?', 'For each fixed entry: did main change its file since the entry?']];
  const STATE = { running: ['Running', 'info'], done: ['Done', 'ok'], stopped: ['Stopped', 'quiet'], failed: ['Failed', 'bad'] };
  const VERDICT = { 'fixed-unchanged': ['Fixed, file unchanged', 'warn'], open: ['Open', 'quiet'], unsure: ['Unsure', 'quiet'], kept: ['Kept open', 'quiet'] };
  const NO_ANSWER = 'the build machine did not answer. Make sure that it is on. Then try again';
  let S, h, said, plural, patch, send, audit, num;
  const obj = (v) => (v && typeof v === 'object' && !Array.isArray(v) ? v : {});
  // The one project's list (heals-audit's repoOf), else null; and its check record, else null.
  const listOf = () => { const repo = audit.repoOf(); return repo ? S.m.lists.find((x) => x.repo === repo) : null; };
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
  const day = (t, time) => { const ms = S.ctx.parse(t); return ms === null ? 'not read' : S.ctx.stamp(ms, { date: true, time }); };
  const read = (rec) => num(obj(obj(rec.models).first).entries);
  // What the page draws of check record rec (recOf's): the title line's count, a step card's done and of, the Still
  // open tile's split; and who read an entry's check c.
  const fixedOf = (rec) => { const c = obj(rec.counts); return `${(num(c.fixedDropped) || 0) + (num(c.fixedUnchanged) || 0)} fixed of ${read(rec) || 0}`; };
  const stepOf = (rec, k) => { const s = obj((Array.isArray(rec.steps) ? rec.steps : []).find((y) => obj(y).name === k)); return { done: num(s.done) || 0, of: num(s.of) || 0 }; };
  function splitOf(rec) {
    const open = (k) => num(obj(obj(rec.models)[k]).open);
    return open('first') !== null && open('second') !== null ? `${open('first')} Haiku · ${open('second')} Sonnet` : '';
  }
  const readBy = (c) => (byOf(c) === 'second' ? 'Haiku, then Sonnet' : 'Haiku');
  // What a check of n entries costs: the last done check's usd for each entry it read, else ESTIMATE an entry.
  function estimate(rec, n) {
    const per = rec && rec.state === 'done' && num(rec.usd) !== null && read(rec) ? rec.usd / read(rec) : ESTIMATE;
    return S.ctx.money(per * n);
  }
  // POST control {action, args} for repo; the host's answer, or why not with fail before it, in the page's note.
  function post(action, args, repo, fail) {
    const ctx = S.ctx;
    S.busy = true; S.note = 'Sending…'; ctx.redraw();
    return ctx.post('control', { action, args, repo })
      .then((res) => res.text().then((t) => ({ ok: res.ok, said: String(t).trim() || `the build machine answered ${res.status}` })), () => ({ ok: false, said: NO_ANSWER }))
      .then((a) => { S.note = a.ok ? a.said : `${fail}: ${ctx.refusal(a.said)}`; S.busy = false; ctx.redraw(); });
  }

  // ---- the title line ----
  // A button for what the check is now (sig: the project, and start with its ask or stop with the run), made anew when
  // that changes, armed or not: twice() keeps the ask it was given, and the second click acts on the project and the
  // run the first click confirmed (repo; run, the id a stop names: `heals check stop <run id>` stops no other check,
  // such as one started from the CLI since the Board last drew), never on another one shown since.
  function make(sig, stop, ask, repo, run) {
    const b = S.ctx.text.fill(h('button', 'btn btn-quiet sh-check-btn'), stop ? 'Stop check' : 'Check which are fixed', null, new Set(), 'notes');
    b.type = 'button'; b.dataset.act = stop ? 'heals-check-stop' : 'heals-check'; b.dataset.focus = 'heals-check'; b.dataset.sig = sig;
    if (!sig) return b;
    const words = S.ctx.text.fill(document.createDocumentFragment(), stop ? 'Click again to stop the check' : ask, null, new Set(), 'notes');
    return S.ctx.twice(b, stop ? 'final' : 'spend', words, () => {
      if (repo) post(stop ? 'heals-check-stop' : 'heals-check', stop ? [run] : [], repo, stop ? 'Not stopped' : 'Not started');
    });
  }
  const button = () => make('', false, '', null);
  const readEl = () => h('p', 'sh-read sh-check-read');
  // At each draw of the title line: the button and the last done check's line.
  function draw(head) {
    const x = listOf(), rec = recOf(x), n = entriesOf(x).length, ask = `Click again to check ${plural(n, 'entry', 'entries')} (about ${estimate(rec, n)})`;
    const repo = x ? x.repo : null, stop = !!rec && rec.state === 'running', sig = JSON.stringify([repo, stop ? `stop|${rec.id}` : `start|${ask}`]);
    let b = head.querySelector('.sh-check-btn');
    if (b.dataset.sig !== sig) { const f = make(sig, stop, ask, repo, stop ? rec.id : null); b.replaceWith(f); b = f; }
    b.disabled = !x || S.busy;
    S.ctx.setAttr(b, 'title', x ? 'Checks each open entry against main. Drops the fixed entries whose file changed, and marks the others for you' : audit.ONE);
    const line = head.querySelector('.sh-check-read'), done = rec && rec.state === 'done';
    line.hidden = !done;
    if (done) S.ctx.setText(line, `last check ${day(rec.ended, true)}, ${fixedOf(rec)}`);
  }

  // ---- the check box ----
  const boxEl = () => { const box = h('section', 'sh-chk'); box.hidden = true; return box; };
  function drawBox(m) {
    const ctx = S.ctx, box = S.el.querySelector(':scope > .sh-pane > .sh-chk'), x = listOf(), rec = recOf(x);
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
    out.push(...(rec.state === 'done' ? doneEls(rec) : [stepsEl(rec)]));
    patch(box, out);
  }
  function stepsEl(rec) {
    const box = h('div', 'sh-chk-steps');
    STEPS.forEach(([k, name, what]) => {
      const { done, of } = stepOf(rec, k), card = h('div', 'sh-chk-step');
      const bar = h('span', 'meter'), fill = h('span', 'meter-fill');
      fill.style.transform = `scaleX(${of ? Math.min(1, done / of) : 0})`;
      bar.append(fill);
      const top = h('p', 'sh-chk-step-name');
      top.append(h('strong', null, name), S.ctx.chip(`${done} / ${of}`, of && done >= of ? 'ok' : 'info'));
      card.dataset.step = k;
      card.append(top, bar, h('p', 'sh-chk-step-what', what));
      box.append(card);
    });
    return box;
  }
  // Still open is the check's own count and split by model, as its record keeps them (healscheckmark(),
  // lib/healscheck.sh): an entry it marked open can leave the list since (a batch card takes it, a landing drops it),
  // and the snapshot shows no batched entry. A record with no split (a check before the split was kept) shows none.
  function doneEls(rec) {
    const ctx = S.ctx, c = obj(rec.counts), split = splitOf(rec), tiles = h('div', 'sh-tiles sh-chk-tiles');
    [['dropped', 'Fixed on main, dropped', 'ok', c.fixedDropped, 'left the list as fixed'], ['unchanged', 'Fixed, file unchanged', 'warn', c.fixedUnchanged, 'on the list, marked for you'],
      ['open', 'Still open', '', c.open, split], ['unsure', 'Unsure', '', c.unsure, 'Sonnet could not tell']].forEach(([k, label, tone, n, sub]) => {
      const t = h('div', `sh-tile${tone ? ` is-${tone}` : ''}`);
      t.dataset.result = k;
      t.append(h('span', 'sh-tile-label', label), h('span', 'sh-tile-n', String(num(n) || 0)), h('span', 'sh-tile-sub', sub));
      tiles.append(t);
    });
    const dl = h('dl', 'sh-facts sh-chk-models'), fact = (k, v) => dl.append(h('dt', null, k), h('dd', null, v));
    const model = (k) => { const v = obj(obj(rec.models)[k]); return `${plural(num(v.entries) || 0, 'entry', 'entries')} · ${ctx.money(v.usd)}`; };
    fact('Haiku', model('first'));
    fact('Sonnet', model('second'));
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
    fact('Read by', [readBy(c), day(c.time, false), typeof c.sha === 'string' ? c.sha.slice(0, 7) : ''].filter(Boolean).join(' · '));
    fact('Why', said(h('span', null), c.why || 'The check gave no reason.', e));
    if (typeof c.file === 'string' && c.file) fact('File', window.DASH_APP.text.codeEl(e.repoUrl, c.file, new Set(), 'sh-file').el, ' · no change since the entry');
    box.append(h('p', 'sh-label', 'Last check'), dl);
    if (c.verdict === 'fixed-unchanged') {
      const acts = h('div', 'sh-acts'), drop = h('button', 'btn btn-primary', 'Drop as fixed'), keep = h('button', 'btn btn-quiet', 'Keep (clear the mark)');
      const now = () => S.m.es.find((x) => x.key === r.key && marked(x.e));
      drop.type = 'button'; drop.dataset.act = 'heals-fixed'; drop.disabled = S.busy;
      keep.type = 'button'; keep.dataset.act = 'heals-keep'; keep.disabled = S.busy;
      ctx.twice(drop, 'final', 'Click again to drop it as fixed', () => { const x = now(); if (x) send([x], 'fixed'); });
      keep.addEventListener('click', () => { const x = now(); if (x) post('heals', ['keep', x.e.id], x.e.repo, 'Not kept'); });
      acts.append(drop, keep);
      box.append(acts);
    }
    return [box];
  }
  // A dropped entry the check found fixed: its chip in the row's meta line, and Sonnet's sentence as a line. Only the
  // check's own drop (its check has no verdict) and Drop as fixed of its fixed-unchanged mark are; an entry a landing
  // fixed (dropped.filed: its card) keeps whatever mark it had, Haiku's open one too, and is not the check's.
  function gone(e, meta) {
    const c = e.check;
    if (!e.dropped || e.dropped.why !== 'fixed' || (e.dropped.filed ?? null) !== null || !c || typeof c !== 'object' || !c.run
      || !(c.verdict === undefined || c.verdict === 'fixed-unchanged')) return [];
    meta.append(S.ctx.chip(`Fixed on main · check of ${day(c.time, false)}`, 'ok'));
    return c.why ? [said(h('p', 'sh-fix sh-check-why'), `Sonnet: ${c.why}`, e)] : [];
  }
  window.DASH_APP.part('heals-check', (shared) => {
    ({ S, h, said, plural, patch, send, audit, num } = shared);
    return { button, readEl, draw, boxEl, drawBox, marked, rowChips, detailEls, gone, post, day, STATE, recOf, fixedOf, stepOf, splitOf, readBy };  // post, day, STATE: Fix comments with Haiku's too (parts/heals-fix.js)
  });
})();

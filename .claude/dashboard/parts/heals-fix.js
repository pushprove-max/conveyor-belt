// SPDX-License-Identifier: Apache-2.0
// The Self-heals tab's Fix comments with <the fixer> (parts/heals-page.js asks for it by name, DASH_APP.use, with what it
// shares): `conveyor.sh heals fix` (lib/healsfix.sh) of the one project the page shows, and what the snapshot gives of
// it (the project's fix: its record healsfix.json with entries, the lines of its run's file; its fixable: the ids a
// start takes now and the pack's heals.fix.estimate; the model of each step; and each entry's own fix mark). Its parts:
//   the title line's button, after Check which are fixed, named by the fixer a start runs on (fixerOf()): on a second
//     click (twice(), app.js: a run costs model time) it posts control {action: heals-fix}; its ask names the entries
//     it takes (fixable()) and the cost (estimate(); "no estimate for this model" with a step off its default).
//     While a run is on it is Stop the fix run (heals-fix-stop of its run id). With no entry to take it is off and
//     says "No comment or doc entry is open"; with more than one project shown, or with no ids to count, it is off.
//     Under it, the last run's line, or the count of the entries it takes;
//   the run box under the check's box: a state chip, main's commit and the usd; four step cards while it runs (or
//     failed), its four result tiles, the cost lines and the rows of the entries it dropped once done or stopped; not
//     drawn with no run;
//   the chip of an entry the run left open (rowChips) and its Last fix run in the detail panel (detailEls), and the
//     chips of an entry it dropped, with the comment before and after (gone).
// The rules (which entries, the estimate, the labels, the tiles and the costs) are functions of data alone, for
// dashboard-logic.heals-fix.test.mjs.
(() => {
  const GRADE = { correct: 'correct', partial: 'partly right', false: 'not true', needless: 'not needed', missed: 'missed' };
  const obj = (v) => (v && typeof v === 'object' && !Array.isArray(v) ? v : {});
  const n0 = (v) => (typeof v === 'number' && Number.isFinite(v) ? v : null);
  const linesOf = (rec) => (rec && Array.isArray(rec.entries) ? rec.entries.filter((x) => x && typeof x === 'object') : []);
  // The page's rows (entryOf(), heals-page.js: {e, place}) a run takes: those the project's fixable part names (its ids,
  // healsfixentries() of lib/healsfix.sh against main's head, so an entry whose file main lacks is not one); null when
  // the part gives no ids (git could not list main's files, or a snapshot from before it).
  const fixable = (rows, part) => {
    const ids = part && Array.isArray(part.ids) ? new Set(part.ids) : null;
    return ids ? rows.filter((r) => r && r.e && ids.has(r.e.id)) : null;
  };
  // The name of model id m a label gives (heals-check.js's short): "Haiku" for claude-haiku-5-5; another id as it is.
  const short = (m) => chk.short(m);
  // What a run of n entries costs, in usd. With each step at its default (atDefault: healsAtDefault, parts/board-seats.js):
  // n times the pack's heals.fix.estimate (the fixable part's estimate, the engine's default when not set), as `heals
  // fix` gives it; null when the part gives no number. With another model: the usd an entry of the last run (rec)
  // once it is done on the models and efforts a run takes now (now: {fixer, judge, second, efforts: {fixer, judge,
  // second}}, as its record's models and efforts; chk.effortOf reads an effort), else null: the Board has no estimate for that model.
  const sameModels = (rec, now) => !!now && ['fixer', 'judge', 'second'].every((k) => typeof now[k] === 'string' && obj(rec.models)[k] === now[k]
    && chk.effortOf(obj(rec.efforts)[k]) === chk.effortOf(obj(now.efforts)[k]));
  const estimate = (part, n, atDefault = true, rec = null, now = null) => (atDefault ? (part && n0(part.estimate) !== null ? part.estimate * n : null)
    : rec && rec.state === 'done' && sameModels(rec, now) && costsOf(rec).perEntry !== null ? costsOf(rec).perEntry * n : null);
  // The chips of an entry marked by a run (mark: its fix {run, result, why}; line: its run's line, or null), each
  // [label, tone]: the result, then the second model's yes to an already fixed entry or the judge's grade when not correct.
  // A landed entry names the step that landed it only from its line: a mark of an older run (no line) says Landed alone.
  // A fixed mark with nothing: true, on it or its line, says Already on main: main held its change, so the run landed no
  // commit for it. An open mark stays Still open with it too (the other commit's landing failed, so nothing was dropped).
  function chipsOf(mark, line) {
    const m = obj(mark), l = obj(line), sec = obj(l.second), jg = obj(l.judge), out = [];
    if (m.result === 'fixed') {
      out.push(m.nothing === true || l.nothing === true ? ['Already on main', 'ok'] : obj(sec.proof).pass === true ? [`Landed · fixed by ${short(sec.model)}`, 'info']
        : jg.grade === 'correct' ? [`Landed · ${short(obj(l.fixer).model || jg.model)}, judged`, 'ok'] : ['Landed', 'ok']);
    }
    else if (m.result === 'stale') out.push(['Already fixed · dropped', 'ok'], ...(sec.model ? [[`${short(sec.model)} agreed`, 'quiet']] : []));
    else if (m.result === 'open') out.push([`Still open${sec.verdict === 'NOTCOMMENT' ? ' · not a comment job' : ''}`, 'warn']);
    else return [];
    if (typeof jg.grade === 'string' && jg.grade !== 'correct' && GRADE[jg.grade]) out.push([`Judge: ${GRADE[jg.grade]}`, 'warn']);
    return out;
  }
  // The four result tiles of a done or stopped run, from its record's counts: [key, label, tone, count, sub].
  function tilesOf(rec) {
    const c = obj(rec && rec.counts), m = obj(rec && rec.models), k = (v) => n0(v) || 0;
    return [['judge', `Landed after the ${short(m.judge)} judge`, 'ok', k(c.judgeLanded), 'its checks and the judge passed'],
      ['second', `Landed, fixed by ${short(m.second)}`, '', k(c.secondLanded), 'its change passed the checks'],
      ['stale', 'Already fixed, dropped', 'ok', k(c.staleDropped), `${short(m.second)} agreed`],
      ['open', 'Still open', 'warn', k(c.open), openWhy(rec)]];
  }
  // Why the run's entries stay open, from its lines and landing, each cause once: a failed landing, a NOTCOMMENT
  // answer, a change of the second model that failed the checks, a FIXED of it that changed nothing (no proof: no check
  // ran), no verdict of it, and a stop before it took an entry. "none" with no open line; with open lines of none of
  // these, each entry's own why.
  function openWhy(rec) {
    const ls = linesOf(rec).filter((l) => l.result === 'open'), why = [];
    const any = (f) => ls.some((l) => f(obj(l.second), l));
    if ((Array.isArray(rec && rec.landing) ? rec.landing : []).some((x) => obj(x).landed !== true)) why.push('a landing failed');
    if (any((s) => s.verdict === 'NOTCOMMENT')) why.push('not a comment job');
    if (any((s) => s.verdict === 'FIXED' && s.proof && obj(s.proof).pass !== true)) why.push('a check failed');
    if (any((s) => s.verdict === 'FIXED' && !s.proof)) why.push('the second model changed nothing');
    if (any((s, l) => l.second && !['FIXED', 'STALE', 'NOTCOMMENT'].includes(s.verdict))) why.push('the second model gave no verdict');
    if (rec && rec.state === 'stopped' && any((s, l) => !l.second)) why.push('stopped before the second model took it');
    return why.length ? why.join(', ') : ls.length ? 'each entry says why' : 'none';
  }
  // The cost lines of a run: the entries each model took and its usd. A judge and a second session take one entry
  // each, so their usd add up; a fixer session takes up to 10 entries of a file, and each of its lines names the
  // session's usd, so the fixer's is the run's usd less theirs (null when one of them is not known).
  function costsOf(rec) {
    const ls = linesOf(rec), m = obj(rec && rec.models), sum = (k) => ls.reduce((a, l) => (a === null || !l[k] ? a : n0(obj(l[k]).usd) === null ? null : a + l[k].usd), 0);
    const j = sum('judge'), s = sum('second'), all = n0(rec && rec.usd);
    return { fixer: { model: m.fixer, fixed: ls.filter((l) => obj(l.fixer).verdict === 'FIXED').length, usd: all === null || j === null || s === null ? null : Math.max(0, all - j - s) },
      judge: { model: m.judge, judged: ls.filter((l) => l.judge).length, usd: j }, second: { model: m.second, entries: ls.filter((l) => l.second).length, usd: s },
      perEntry: all !== null && ls.length ? all / ls.length : null };
  }
  // The commits run rec landed on main: its landed steps, not one with nothing to land (main held its change) or a
  // pre-update no-op record whose sha is still main's starting commit (rec.sha).
  const commitsOf = (rec) => {
    const base = rec && typeof rec.sha === 'string' ? rec.sha : '';
    return (Array.isArray(rec && rec.landing) ? rec.landing.map(obj) : [])
      .filter((l) => l.landed === true && l.nothing !== true && !(base && typeof l.sha === 'string' && l.sha.length >= 7 && base.startsWith(l.sha))).length;
  };
  const logic = { fixable, short, estimate, chipsOf, tilesOf, costsOf, commitsOf };

  const STEPS = [['fixer', (m) => `1. ${short(m.fixer)} fixes`, 'One session for each file, comment and doc text only', ''],
    ['checks', () => '2. No code changed?', 'A parser proof and the check step, with no model', ' files'],
    ['judge', (m) => `3. ${short(m.judge)} judges`, 'A second session reads each new comment against the code', ''],
    ['second', (m) => `4. ${short(m.second)} takes the rest`, 'Each entry a check or the judge did not pass', '']];
  let S, h, said, plural, patch, audit, num, chk, goneEl;
  const listOf = () => { const repo = audit.repoOf(); return repo ? S.m.lists.find((x) => x.repo === repo) : null; };
  const recOf = (x) => (x && x.fix && typeof x.fix === 'object' && chk.STATE[x.fix.state] ? x.fix : null);
  const rowsOf = (x) => (x ? S.m.es.filter((r) => r.e.repo === x.repo) : []);

  // ---- the title line ----
  // A button for what the run is now (sig: the project, and start with its ask, stop with the run, or none), made anew
  // when that changes, as heals-check.js's make(): the second click acts on the project and the run the first confirmed.
  // fixer: the short name of the fixer a start runs on (fixerOf), null when the list names none.
  const fixerOf = (x) => { const m = x ? chk.modelOf(x, 'fix.fixer').model : null; return m ? short(m) : null; };
  function make(sig, mode, ask, repo, run, fixer) {
    const label = mode === 'stop' ? 'Stop the fix run' : mode === 'none' ? 'No comment or doc entry is open' : `Fix comments${fixer ? ` with ${fixer}` : ''}`;
    const b = S.ctx.text.fill(h('button', 'btn btn-quiet sh-fixrun-btn'), label, null, new Set(), 'notes');
    b.type = 'button'; b.dataset.act = mode === 'stop' ? 'heals-fix-stop' : 'heals-fix'; b.dataset.focus = 'heals-fix'; b.dataset.sig = sig;
    if (!sig || mode === 'none') return b;
    const words = S.ctx.text.fill(document.createDocumentFragment(), mode === 'stop' ? 'Click again to stop the fix run' : ask, null, new Set(), 'notes');
    return S.ctx.twice(b, mode === 'stop' ? 'final' : 'spend', words, () => {
      if (repo) chk.post(mode === 'stop' ? 'heals-fix-stop' : 'heals-fix', mode === 'stop' ? [run] : [], repo, mode === 'stop' ? 'Not stopped' : 'Not started');
    });
  }
  const button = () => make('', 'start', '', null);
  const readEl = () => h('p', 'sh-read sh-fixrun-read');
  // The price of a start at usd (estimate's): none when the pack gives no number, and "no estimate for this model"
  // with a step off its default (atDefault false).
  const priceOf = (usd, atDefault, about) => (usd !== null ? `about ${S.ctx.money(usd)}${about}` : atDefault ? '' : 'no estimate for this model');
  // The ask of a start of n entries at usd.
  const askOf = (n, usd, atDefault) => { const p = priceOf(usd, atDefault, ''); return `Click again to fix ${plural(n, 'comment entry', 'comment entries')}${p ? ` (${p})` : ''}`; };
  // The button's title: one project to show, the ids to count (unknown: n null on a start), else what a run does at per an entry.
  function titleOf(x, unknown, per, atDefault) {
    if (!x) return audit.ONE;
    if (unknown) return 'The entries a run takes could not be read: main\'s files were not listed';
    const p = priceOf(per, atDefault, ' an entry');
    return `${fixerOf(x) || 'The fixer'} fixes, a judge reads each change, a larger model takes the rest${p ? `: ${p}` : ''}`;
  }
  function draw(head) {
    const x = listOf(), rec = recOf(x), part = x && x.fixable, rs = fixable(rowsOf(x), part), n = rs ? rs.length : null;
    const steps = ['fixer', 'judge', 'second'].map((k) => [k, chk.modelOf(x, `fix.${k}`)]);
    const now = { ...Object.fromEntries(steps.map(([k, s]) => [k, s.model])), efforts: Object.fromEntries(steps.map(([k, s]) => [k, s.effort])) };
    const at = chk.atDefault(x, 'fix'), ask = askOf(n || 0, estimate(part, n || 0, at, rec, now), at), fixer = fixerOf(x);
    const mode = rec && rec.state === 'running' ? 'stop' : x && n === 0 ? 'none' : 'start', repo = x ? x.repo : null, unknown = mode === 'start' && n === null;
    const sig = JSON.stringify([repo, mode === 'stop' ? `stop|${rec.id}` : `${mode}|${ask}|${fixer}`]);
    let b = head.querySelector('.sh-fixrun-btn');
    if (b.dataset.sig !== sig) { const f = make(sig, mode, ask, repo, mode === 'stop' ? rec.id : null, fixer); b.replaceWith(f); b = f; }
    b.disabled = !x || S.busy || mode === 'none' || unknown;
    S.ctx.setAttr(b, 'title', titleOf(x, unknown, estimate(part, 1, at, rec, now), at));
    const line = head.querySelector('.sh-fixrun-read'), said1 = readSaid(rec, mode === 'start' ? n || 0 : 0);
    line.hidden = !said1;
    S.ctx.setText(line, said1);
  }
  // The line under the button: the last ended run's, else the count of the entries a start takes (n), else none.
  function readSaid(rec, n) {
    if (rec && (rec.state === 'done' || rec.state === 'stopped')) {
      const c = obj(rec.counts);
      return `last fix run ${chk.day(rec.ended, true)}: ${(num(c.judgeLanded) || 0) + (num(c.secondLanded) || 0)} landed of ${linesOf(rec).length}`;
    }
    return n ? plural(n, 'open comment or doc entry', 'open comment and doc entries') : '';
  }

  // ---- the run box ----
  const boxEl = () => { const box = h('section', 'sh-chk sh-fixrun'); box.hidden = true; return box; };
  function drawBox(m) {
    const ctx = S.ctx, box = S.el.querySelector(':scope > .sh-pane > .sh-fixrun'), x = listOf(), rec = recOf(x);
    box.hidden = !rec;
    if (!rec) { box.replaceChildren(); return; }
    const [word, tone] = chk.STATE[rec.state], t0 = ctx.parse(rec.started), t1 = ctx.parse(rec.ended);
    const when = rec.state === 'running' ? (t0 === null ? '' : ` · ${ctx.dur(Math.max(0, m.now - t0) / 1000)}`)
      : rec.state === 'done' ? ` · ${chk.day(rec.ended, true)}${t0 !== null && t1 !== null ? ` · ${ctx.dur(Math.max(0, t1 - t0) / 1000)}` : ''}` : '';
    const head = h('div', 'sh-chk-head');
    // The run's own fixer (its record's models), not one chosen since; none named when the record keeps none.
    const fixer = obj(rec.models).fixer ? short(rec.models.fixer) : null;
    head.append(h('h3', 'sh-sub', `Fix comments${fixer ? ` with ${fixer}` : ''}`), ctx.chip(`${word}${when}`, tone));
    if (typeof rec.sha === 'string' && rec.sha) head.append(ctx.chip(`main ${rec.sha.slice(0, 7)}`, 'quiet'));
    head.append(ctx.chip(`${ctx.money(rec.usd)}${rec.state === 'running' ? ' so far' : ''}`, 'quiet'));
    const out = [head];
    if (rec.state === 'failed' && rec.reason) out.push(said(h('p', 'sh-hint'), `Why it failed: ${rec.reason}`, x));
    out.push(...(rec.state === 'done' || rec.state === 'stopped' ? doneEls(rec, x) : [stepsEl(rec)]));
    patch(box, out);
  }
  function stepsEl(rec) {
    const box = h('div', 'sh-chk-steps sh-fixrun-steps'), steps = Array.isArray(rec.steps) ? rec.steps : [], models = obj(rec.models);
    STEPS.forEach(([k, name, what, unit]) => {
      const s = obj(steps.find((y) => obj(y).name === k)), done = num(s.done) || 0, of = num(s.of) || 0, card = h('div', 'sh-chk-step');
      const bar = h('span', 'meter'), fill = h('span', 'meter-fill');
      fill.style.transform = `scaleX(${of ? Math.min(1, done / of) : 0})`;
      bar.append(fill);
      const top = h('p', 'sh-chk-step-name');
      // Step 4's of is set when it starts, after the judge: while the run is on it may grow, so it says "so far".
      const more = k === 'second' && rec.state === 'running' ? ' so far' : '';
      top.append(h('strong', null, name(models)), S.ctx.chip(`${done} / ${of}${unit}${more}`, of && done >= of ? 'ok' : 'info'));
      card.dataset.step = k;
      card.append(top, bar, h('p', 'sh-chk-step-what', what));
      box.append(card);
    });
    return box;
  }
  function doneEls(rec, x) {
    const ctx = S.ctx, tiles = h('div', 'sh-tiles sh-chk-tiles'), c = costsOf(rec);
    tilesOf(rec).forEach(([k, label, tone, n, sub]) => {
      const t = h('div', `sh-tile${tone ? ` is-${tone}` : ''}`);
      t.dataset.result = k;
      t.append(h('span', 'sh-tile-label', label), h('span', 'sh-tile-n', String(n)), h('span', 'sh-tile-sub', sub));
      tiles.append(t);
    });
    const dl = h('dl', 'sh-facts sh-fixrun-costs'), fact = (k, ...v) => { const dd = h('dd', null); dd.append(...v); dl.append(h('dt', null, k), dd); };
    if (c.fixer.model && c.fixer.model === c.judge.model) fact(short(c.fixer.model), `${c.fixer.fixed} fixed · ${c.judge.judged} judged · ${c.fixer.usd === null || c.judge.usd === null ? ctx.money(null) : ctx.money(c.fixer.usd + c.judge.usd)}`);
    else { fact(short(c.fixer.model), `${c.fixer.fixed} fixed · ${ctx.money(c.fixer.usd)}`); fact(short(c.judge.model), `${c.judge.judged} judged · ${ctx.money(c.judge.usd)}`); }
    fact(short(c.second.model), `${plural(c.second.entries, 'entry', 'entries')} · ${ctx.money(c.second.usd)}`);
    fact('Per entry', ctx.money(c.perEntry));
    const ls = Array.isArray(rec.landing) ? rec.landing.map(obj) : [];
    fact('Landed as', `${plural(commitsOf(rec), 'commit', 'commits')} on main, comment and doc text only`);
    ls.filter((l) => l.landed !== true).forEach((l) => fact('Not landed', said(h('span', null), `The ${l.step === 'second' ? 'second model' : 'judge'} commit: ${l.reason || 'no reason on record'}`, x)));
    // The entries this run took off the list, each as the Dropped entries draw it (goneEl(), heals-page.js: its chips
    // and the comment before and after), here at once: the Dropped entries are closed until opened.
    const rows = h('ul', 'sh-dropped sh-fixrun-rows'), mine = (Array.isArray(x && x.dropped) ? x.dropped : []).filter((e) => e && dropOf(e) && e.fix.run === rec.id);
    rows.dataset.key = 'rows';
    mine.forEach((e) => rows.append(goneEl(e)));
    return [tiles, dl, ...(mine.length ? [rows] : [])];
  }

  // ---- an entry ----
  // Entry e's fix mark, and its line in its project's last run (null when another run marked it).
  const markOf = (e) => (e && e.fix && typeof e.fix === 'object' && typeof e.fix.result === 'string' ? e.fix : null);
  // Whether dropped entry e left the list by a run: dropped as fixed, its mark fixed or stale.
  const dropOf = (e) => { const mk = markOf(e); return !!(e.dropped && e.dropped.why === 'fixed' && mk && (mk.result === 'fixed' || mk.result === 'stale')); };
  function lineOf(e) {
    const mk = markOf(e), x = mk && S.m.lists.find((y) => y.repo === e.repo), rec = x && x.fix;
    return rec && rec.id === mk.run ? linesOf(rec).find((l) => l.id === e.id) || null : null;
  }
  const chipEls = (e) => chipsOf(markOf(e), lineOf(e)).map(([t, tone]) => S.ctx.chip(t, tone));
  // The comment before and after (the changed lines of its file, Was and Now), and the judge's reason when its grade
  // was not correct; null with neither.
  function cmpEl(e, l) {
    const old = Array.isArray(l.old) ? l.old : [], now = Array.isArray(l.new) ? l.new : [], jg = obj(l.judge);
    const bad = typeof jg.grade === 'string' && jg.grade !== 'correct' && jg.why;
    if (!old.length && !now.length && !bad) return null;
    const dl = h('dl', 'sh-facts sh-fixrun-cmp'), code = (ls) => ls.map((s) => h('code', 'finding-code', String(s)));
    const fact = (k, cls, ...v) => { const dd = h('dd', cls); dd.append(...v); dl.append(h('dt', null, k), dd); };
    if (old.length) fact('Was', 'sh-fixrun-was', ...code(old));
    if (bad) fact('Judge', null, said(h('span', null), jg.why, e));
    if (now.length) fact('Now', null, ...code(now));
    return dl;
  }
  function rowChips(e) { const mk = markOf(e); return mk && mk.result === 'open' ? chipEls(e) : []; }
  // The detail panel's Last fix run of row r, keyed as heals-check.js's Last check.
  function detailEls(r) {
    const e = r.e, mk = markOf(e);
    if (!mk) return [];
    const box = h('div', 'sh-last-check sh-fixrun-last'), chips = h('p', 'sh-row-meta'), l = lineOf(e), cmp = l && cmpEl(e, l);
    box.dataset.key = 'fix';
    chips.append(...chipEls(e));
    box.append(h('p', 'sh-label', 'Last fix run'), chips, said(h('p', null), mk.why || 'The run gave no reason.', e), ...(cmp ? [cmp] : []));
    return [box];
  }
  // A dropped entry a run fixed or found already fixed: its chips in the row's meta line, and the comment before and after.
  function gone(e, meta) {
    if (!dropOf(e)) return [];
    meta.append(...chipEls(e));
    const l = lineOf(e), cmp = l && cmpEl(e, l);
    return cmp ? [cmp] : [];
  }
  window.DASH_APP.part('heals-fix', (shared) => {
    ({ S, h, said, plural, patch, audit, num, chk, goneEl } = shared || {});
    return { ...logic, button, readEl, draw, boxEl, drawBox, rowChips, detailEls, gone };
  });
})();

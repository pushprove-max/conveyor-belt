// SPDX-License-Identifier: Apache-2.0
// The Self-heals tab's Fix comments with <the fixer> (parts/heals-page.js asks for it by name, DASH_APP.use, with what it
// shares): `conveyor.sh heals fix` (lib/healsfix.sh) of the one project the page shows, and what the snapshot gives of
// it (the project's fix: its record healsfix.json with entries, the lines of its run's file; its fixable: the ids a
// start takes now and the pack's heals.fix.estimate; the model of each step; and each entry's own fix mark). Its parts:
//   the Checks & Auto-Fix button, after Check which are fixed, named by the fixer a start runs on (fixerOf()): on a second
//     click (twice(), app.js: a run costs model time) it posts control {action: heals-fix}; its ask names the entries
//     it takes (fixable()) and the cost (estimate(); "no estimate for this model" with a step off its default).
//     While a run is on it is Stop the fix run (heals-fix-stop of its run id). With no entry to take it is off and
//     says "No comment or doc entry is open"; with more than one project shown, or with no ids to count, it is off.
//     Under it, the last run's line, or the count of the entries it takes;
//   the run box under the check's box in Checks & Auto-Fix: a state chip, main's commit and the usd; four step cards
//     with times once recorded, its four result tiles, the cost lines and the rows of the entries it dropped once done or stopped; not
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
  // once it is done on the models and recorded efforts a run takes now (now: {fixer, judge, second, efforts: {fixer,
  // judge, second}}, as its record's models and efforts; chk.sameEffort rejects missing efforts), else null.
  const sameModels = (rec, now) => !!now && ['fixer', 'judge', 'second'].every((k) => typeof now[k] === 'string' && obj(rec.models)[k] === now[k]
    && chk.sameEffort(obj(rec.efforts)[k], obj(now.efforts)[k]));
  const estimate = (part, n, atDefault = true, rec = null, now = null) => (atDefault ? (part && n0(part.estimate) !== null ? part.estimate * n : null)
    : rec && rec.state === 'done' && sameModels(rec, now) && costsOf(rec).perEntry !== null ? costsOf(rec).perEntry * n : null);
  // The chips of an entry marked by a run (mark: its fix {run, result, why}; line: its run's line, or null), each
  // [label, tone]: the result, then the second model's yes to an already fixed entry or the judge's grade when not correct.
  // A landed entry names the step that landed it only from its line: a mark of an older run (no line) says Landed alone.
  // A fixed mark with nothing: true, on it or its line, says Already on main: main held its change, so the run landed no
  // commit for it.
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
  function openWhy(rec) {
    const counts = new Map(), changed = new Set();
    for (const l of linesOf(rec)) {
      if (l.result !== 'open') continue;
      if (l.changed) { changed.add(l.file); continue; }
      const s = obj(l.second);
      const why = s.verdict === 'NOTCOMMENT' ? 'not a comment job'
        : s.verdict === 'FIXED' && !s.proof ? 'the second model changed nothing'
        : s.verdict === 'FIXED' && !s.proof.pass ? 'a check failed'
        : l.second && !s.verdict ? 'the second model gave no verdict'
        : rec.state === 'stopped' && !l.second ? 'stopped before the second model took it'
        : /landing failed|commit failed/.test(l.why) ? 'a landing failed' : 'other entries (see reasons)';
      counts.set(why, (counts.get(why) || 0) + 1);
    }
    const why = [...counts].map(([reason, count]) => `${count} ${reason}`);
    if (changed.size) why.unshift(`${changed.size} file${changed.size === 1 ? '' : 's'} changed on main`);
    return why.join(', ') || 'none';
  }
  function notLanded(rec) {
    const open = new Set(linesOf(rec).filter((l) => l.changed && l.result === 'open').map((l) => l.file));
    const reasons = [];
    for (const l of (Array.isArray(rec.landing) ? rec.landing : []).map(obj)) {
      const files = (l.changed || []).filter((f) => open.delete(f));
      if (files.length) reasons.push(`${files.length} of ${l.total} files changed on main during the run: ${files.join(', ')}`);
      if (!l.landed && !files.length) reasons.push(l.reason || 'no reason on record');
    }
    return reasons;
  }
  function savedCount(rec) {
    if (!rec || rec.state === 'running' || !Array.isArray(rec.landing)) return 0;
    const kept = new Set(rec.landing.filter((l) => obj(l).kept).map((l) => l.step));
    const lines = linesOf(rec);
    const rejected = new Set(lines.filter((l) => l.second || obj(l.judge).grade !== 'correct' || !obj(l.proof).pass).map((l) => l.file));
    return lines.filter((l) => {
      if (l.result !== 'open') return false;
      if ('step' in l) return !l.changed && kept.has(l.step);
      return kept.has(obj(obj(l.second).proof).pass ? 'second' : rejected.has(l.file) ? null : 'judge');
    }).length;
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
  // A stopped fix marks what landed before it stopped. A stopped check publishes no counts.
  const hasResults = (rec) => rec.state === 'done' || rec.state === 'stopped';
  function summary(rec) {
    const ready = hasResults(rec), c = ready ? obj(rec.counts) : {}, haveEntries = ready && Array.isArray(rec.entries);
    const landed = n0(c.judgeLanded) === null || n0(c.secondLanded) === null ? null : c.judgeLanded + c.secondLanded;
    const rejected = linesOf(rec).filter(({ judge }) => judge?.grade && judge.grade !== 'correct');
    return [['Comments fixed', landed], ['Escalated larger', haveEntries ? costsOf(rec).second.entries : null],
      ['Judge rejected', haveEntries ? rejected.length : null]];
  }
  const logic = { fixable, short, estimate, chipsOf, tilesOf, costsOf, commitsOf, notLanded, savedCount, summary };

  const STEPS = [['fixer', (m) => `1. ${short(m.fixer)} fixes`, 'One session for each file, comment and doc text only', ''],
    ['checks', () => '2. No code changed?', 'Only comment or doc text changed in one file, within the size limit', ' files'],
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
    const label = mode === 'land' ? 'Land the saved work' : mode === 'stop' ? 'Stop the fix run' : mode === 'none' ? 'No comment or doc entry is open' : `Run comment fix${fixer ? ` with ${fixer}` : ''}`;
    const focus = mode === 'land' ? 'heals-fix-land' : mode === 'stop' ? 'heals-fix-stop' : 'heals-fix';
    const b = S.ctx.text.fill(h('button', 'btn btn-primary sh-fixrun-btn'), label, null, new Set(), 'notes');
    b.type = 'button'; b.dataset.act = run ? `heals-fix-${mode}` : 'heals-fix'; b.dataset.focus = focus; b.dataset.sig = sig;
    if (!sig || mode === 'none') return b;
    const words = S.ctx.text.fill(document.createDocumentFragment(), mode === 'stop' ? 'Click again to stop the fix run' : ask, null, new Set(), 'notes');
    return S.ctx.twice(b, mode === 'stop' ? 'final' : 'spend', words, () => {
      if (repo) chk.post(b.dataset.act, run ? [run] : [], repo, mode === 'land' ? 'Not landed' : mode === 'stop' ? 'Not stopped' : 'Not started',
        { key: `heals-fix:${repo}:${mode}:${run || 'start'}`, focus: b.dataset.focus, btn: b, running: mode === 'land' ? 'Landing' : mode === 'stop' ? 'Stopping' : 'Starting', done: mode === 'land' ? 'Landed' : mode === 'stop' ? 'Fix stopped' : 'Fix started' });
    });
  }
  const button = () => make('', 'start', '', null);
  const readEl = () => h('p', 'sh-read sh-fixrun-read');
  // The price of a start at usd (estimate's): none when the pack gives no number, and "no estimate for this model"
  // with a step off its default (atDefault false).
  const priceOf = (usd, atDefault, about) => (usd !== null ? `about ${S.ctx.money(usd)}${about}` : atDefault ? '' : 'no estimate for this model');
  // The ask of a start of n entries at usd.
  const askOf = (n, usd, atDefault) => { const p = priceOf(usd, atDefault, ''); return `Click again to fix ${plural(n, 'comment entry', 'comment entries')}${p ? ` (${p})` : ''}`; };
  // The button's title for one project, including the price per entry when known.
  function titleOf(fixer, unknown, per, atDefault) {
    if (unknown) return 'The entries a run takes could not be read: main\'s files were not listed';
    const p = priceOf(per, atDefault, ' an entry');
    return `${fixer || 'The fixer'} fixes, a judge reads each change, a larger model takes the rest${p ? `: ${p}` : ''}`;
  }
  function draw(head) {
    const x = listOf(), rec = recOf(x), part = x && x.fixable, rs = fixable(rowsOf(x), part), n = rs ? rs.length : null;
    const steps = ['fixer', 'judge', 'second'].map((k) => [k, chk.modelOf(x, `fix.${k}`)]);
    const now = { ...Object.fromEntries(steps.map(([k, s]) => [k, s.model])), efforts: Object.fromEntries(steps.map(([k, s]) => [k, s.effort])) };
    const at = chk.atDefault(x, 'fix'), ask = askOf(n || 0, estimate(part, n || 0, at, rec, now), at), fixer = fixerOf(x);
    const mode = rec && rec.state === 'running' ? 'stop' : x && n === 0 ? 'none' : 'start', repo = x ? x.repo : null, unknown = mode === 'start' && n === null;
    const sig = JSON.stringify([repo, mode === 'stop' ? `stop|${rec.id}` : `${mode}|${ask}|${fixer}`]);
    let b = head.querySelector('.sh-fixrun-btn');
    if (b.dataset.sig !== sig) { window.ACT_FEEDBACK?.clearSiblings?.(b); const f = make(sig, mode, ask, repo, mode === 'stop' ? rec.id : null, fixer); b.replaceWith(f); b = f; }
    b.disabled = !x || S.busy || mode === 'none' || unknown;
    if (x) { b.dataset.focus = mode === 'stop' ? 'heals-fix-stop' : 'heals-fix'; S.ctx.setAttr(b, 'title', titleOf(fixer, unknown, estimate(part, 1, at, rec, now), at)); }
    else { delete b.dataset.focus; audit.choose(b); }
    if (x) window.ACT_FEEDBACK?.apply?.(b, `heals-fix:${repo}:${mode}:${mode === 'stop' ? rec.id : 'start'}`);
    const count = savedCount(rec), key = JSON.stringify([repo, rec && rec.id, count]);
    let land = head.querySelector('[data-act="heals-fix-land"]');
    if (land && land.dataset.sig !== key) { window.ACT_FEEDBACK?.clearSiblings?.(land); land.remove(); land = null; }
    if (count && !land) {
      land = make(key, 'land', `Click again to land up to ${plural(count, 'entry', 'entries')}`, repo, rec.id);
      b.after(land);
    }
    if (land) { land.disabled = S.busy; if (x) window.ACT_FEEDBACK?.apply?.(land, `heals-fix:${repo}:land:${rec.id}`); }
    const line = head.querySelector('.sh-fixrun-read'), said1 = readSaid(rec, mode === 'start' ? n || 0 : 0);
    line.hidden = !said1;
    S.ctx.setText(line, said1);
  }
  // The line under the button: the last ended run's, else the count of the entries a start takes (n), else none.
  function readSaid(rec, n) {
    if (rec && hasResults(rec)) {
      const c = obj(rec.counts);
      return `last fix run ${chk.day(rec.ended, true)}: ${(num(c.judgeLanded) || 0) + (num(c.secondLanded) || 0)} landed of ${linesOf(rec).length}`;
    }
    return n ? plural(n, 'open comment or doc entry', 'open comment and doc entries') : '';
  }

  // ---- the run box ----
  const boxEl = () => { const box = h('section', 'sh-chk sh-fixrun'); box.hidden = true; return box; };
  function drawBox(m) {
    const ctx = S.ctx, box = S.parts.fixBox, x = listOf(), rec = recOf(x);
    if (!x) return chk.drawRuns(box, m.lists, recOf, summary, 'Fix run cost');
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
    const finished = hasResults(rec);
    if (!finished || (Array.isArray(rec.steps) && rec.steps.some((s) => s?.started))) out.push(stepsEl(rec));
    if (finished) out.push(...doneEls(rec, x));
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
      // Files can reach step 4 while others are still with the fixer or judge.
      const more = k === 'second' && rec.state === 'running' ? ' so far' : '';
      top.append(h('strong', null, name(models)), S.ctx.chip(`${done} / ${of}${unit}${more}`, of && done >= of ? 'ok' : 'info'));
      card.dataset.step = k;
      card.append(top, bar, h('p', 'sh-chk-step-what', what));
      if (s.started && s.ended) {
        card.append(h('p', 'sh-row-meta', `${chk.day(s.started, true)} – ${chk.day(s.ended, true)} · Sessions ${S.ctx.took(s.sessionSec)} · Checks ${S.ctx.took(s.checkSec)}`));
      }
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
    fact('Landed as', `${plural(commitsOf(rec), 'commit', 'commits')} on main, comment and doc text only`);
    notLanded(rec).forEach((reason) => fact('Not landed', said(h('span', null), reason, x)));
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
    return { ...logic, button, readEl, draw, boxEl, drawBox, rowChips, detailEls, gone, lineOf };
  });
})();

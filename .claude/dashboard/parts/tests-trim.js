// SPDX-License-Identifier: Apache-2.0
// The Tests page's Trim Tests view: finds the test cases that nobody needs and makes the cards that remove or rewrite
// them. Part of panels/tests.js, which asks for it by name (DASH_APP.use); parts/tests-rows.js draws it on the view Trim
// Tests alone (parts/ct-shell-rules.js TESTS_PARTS). Three steps, each a button in the head once it has something to show:
//   1. Choose: areas or files (chosenOf()), then Find unneeded tests: POST control tests-trim [scan, <file>...].
//   2. Review: each case of the scans with its verdict, reason and time (reviewOf()). Save for later posts [save,
//      <choices json>]; Trim tests posts [cards, <choices json>] with one group a card (cardsOf()).
//   3. Trim: the cards made, the time before and now, and the removed cases, each with Put back: [back, <id>, <file>, <case>].
// It reads the snapshot's tests.trim (pylib/snapshot/teststrim.py). A card's state is that of its first file's row
// (tests.files[].optimize), as each card the Tests page makes. The rules are data functions with no page:
// dashboard-logic.tests-trim.test.mjs tests them.
(function () {
  'use strict';
  const SLOW = 60;         // seconds: a file of this time or more is a slow file
  const FIRST = 40;        // the most files chosen before the owner chooses
  const SCAN_MAX = 300;    // the most files of one scan (dashboard_server_teststrim.py TRIM_FILES_MAX)
  const CARD_FILES = 3;    // the most files of one card
  const ROOT = 'Repository root';
  const str = (v) => typeof v === 'string';
  const num = (v) => (typeof v === 'number' && Number.isFinite(v) ? v : null);
  const isObj = (v) => !!v && typeof v === 'object' && !Array.isArray(v);
  const objs = (v) => (Array.isArray(v) ? v.filter(isObj) : []);
  const plural = (n, w) => `${n.toLocaleString('en-US')} ${w}${n === 1 ? '' : 's'}`;
  const secs = (x) => `${Math.round(x).toLocaleString('en-US')} s`;
  const sum = (xs) => xs.reduce((a, b) => a + b, 0);
  const base = (f) => f.split('/').pop();
  const short = (f) => base(f).replace(/\.(test|spec)\.[^.]+$/, '');
  const byTime = (a, b) => (b.sec ?? -1) - (a.sec ?? -1) || (a.name < b.name ? -1 : 1);

  // tests.trim of the tests part t, an empty part when it has none.
  function trimOf(t) {
    const r = isObj(t) && isObj(t.trim) ? t.trim : {};
    return { files: isObj(r.files) ? r.files : {}, scanned: Array.isArray(r.scanned) ? r.scanned : [], progress: isObj(r.progress) ? r.progress : null, cards: objs(r.cards),
      draft: isObj(r.draft) ? r.draft : null, areas: isObj(r.areas) ? r.areas : {}, areasError: str(r.areasError) ? r.areasError : null };
  }
  // The test files of rows (the tests part's) with the area or folder each is in: [{file, name, sec, cases, group}].
  // sec: its newest run with a time, null with none; cases: how many the Board knows, null when it knows none.
  function filesOf(rows, trim) {
    return objs(rows).filter((f) => str(f.file) && f.removed !== true && f.tracked !== false).map((f) => {
      const run = [f.lastRun, ...objs(f.runs)].find((r) => isObj(r) && num(r.sec) !== null);
      const dir = f.file.split('/').slice(0, -1).join('/');
      return { file: f.file, name: base(f.file), sec: run ? run.sec : null, cases: Array.isArray(f.cases) && f.cases.length ? f.cases.length : null,
        group: str(trim.areas[f.file]) ? trim.areas[f.file] : dir || ROOT };
    });
  }
  // files by group, the longest time first: [{name, files, sec, cases}]; sec and cases null when a part is not known.
  function groupsOf(files) {
    const by = new Map();
    [...files].sort(byTime).forEach((f) => { if (!by.has(f.group)) by.set(f.group, []); by.get(f.group).push(f); });
    return [...by].map(([name, fs]) => {
      const timed = fs.filter((f) => f.sec !== null);
      return { name, files: fs, sec: timed.length ? sum(timed.map((f) => f.sec)) : null,
        cases: fs.every((f) => f.cases !== null) ? sum(fs.map((f) => f.cases)) : null };
    }).sort(byTime);
  }
  // The slow files; with no slow file, each file with a time.
  function slowOf(files) {
    const slow = files.filter((f) => f.sec !== null && f.sec >= SLOW);
    return slow.length ? slow : files.filter((f) => f.sec !== null);
  }
  // What is chosen before the owner chooses: the slowest groups of slow files, whole, while they have at most FIRST files;
  // the slowest FIRST files of the first group when it alone has more.
  function firstOf(files) {
    const gs = groupsOf(slowOf(files)), out = new Set();
    for (const g of gs) {
      if (out.size + g.files.length > FIRST) break;
      g.files.forEach((f) => out.add(f.file));
    }
    if (!out.size && gs.length) gs[0].files.slice(0, FIRST).forEach((f) => out.add(f.file));
    return out;
  }
  // The line under the choice: {files, sec, untimed, calls}. calls: the files with no result of their present content.
  function chosenOf(files, chosen, trim) {
    const fs = files.filter((f) => chosen.has(f.file)), timed = fs.filter((f) => f.sec !== null);
    const valid = (f) => { const r = trim.files[f.file]; return isObj(r) && r.state === 'done' && r.fresh === true; };
    return { files: fs.map((f) => f.file), sec: sum(timed.map((f) => f.sec)), untimed: fs.length - timed.length, calls: fs.filter((f) => !valid(f)).length };
  }
  // The state of a card of trimcards.jsonl in rows: its entry of its first file's optimize, or null before the next snapshot.
  function cardOf(c, rows) {
    const file = c.event === 'back' ? c.file : objs(c.files)[0]?.file, row = objs(rows).find((f) => f.file === file);
    return objs(row?.optimize).find((o) => (num(c.issue) !== null ? o.issue === c.issue : str(c.card) && o.id === c.card)) || null;
  }
  // What the review shows: {files: [{file, name, group, id, whole, sec, cases}], errors: [{file, reason}]}, of the files
  // of the newest scan alone: one that the owner left out of it goes in no card. A result that is in a card already
  // is left out, unless that card was closed. Each case has pick, the choice in force: this page's (picks, by pickKey()),
  // else the one saved for later for the same scan, else the scan's verdict.
  const pickKey = (id, c) => `${id}|${c}`;
  function reviewOf(files, rows, trim, picks) {
    const used = new Set(trim.cards.filter((c) => c.event === 'card' && cardOf(c, rows)?.state !== 'closed').flatMap((c) => objs(c.files).map((f) => f.id)));
    const saved = new Map(objs(trim.draft?.groups).flatMap((g) => objs(g.files)).map((f) => [f.id, isObj(f.picks) ? f.picks : {}]));
    const out = { files: [], errors: [] }, scanned = new Set(trim.scanned);
    files.filter((f) => scanned.has(f.file)).forEach((f) => {
      const r = trim.files[f.file];
      if (!isObj(r)) return;
      if (r.state === 'failed' || r.state === 'timed out') {
        out.errors.push({ file: f.file, reason: r.state === 'timed out' ? 'The Tests model did not answer in time.' : str(r.reason) ? r.reason : 'No reason on record.' });
      } else if (r.state === 'done' && r.fresh === true && !used.has(r.id)) {
        out.files.push({ file: f.file, name: f.name, group: f.group, id: r.id, whole: r.whole === true, sec: f.sec, cases: objs(r.cases).map((c) => ({ ...c,
          sec: r.whole === true ? f.sec : num(c.sec), pick: picks.get(pickKey(r.id, c.case)) ?? saved.get(r.id)?.[c.case] ?? c.verdict })) });
      }
    });
    out.files.sort(byTime);
    return out;
  }
  // The time of cases: {sec (of those with a time), missing (those with none)}; then: after the trim, null when not known.
  function timeOf(cases) {
    const timed = cases.filter((c) => c.sec !== null);
    const left = cases.map((c) => (c.pick === 'remove' ? 0 : c.pick === 'keep' ? c.sec : num(c.after)));
    return { sec: sum(timed.map((c) => c.sec)), missing: cases.length - timed.length, then: left.includes(null) ? null : sum(left) };
  }
  function timeSaid(cases) {
    const t = timeOf(cases);
    if (!cases.length) return '0 s';
    if (t.missing === cases.length) return 'No time on record';
    return secs(t.sec) + (t.missing ? `, ${t.missing} with no time` : '');
  }
  // A file's time after the trim: its time now by the share that its cases keep; null when a time is not known.
  function thenOf(f) {
    if (f.sec === null) return null;
    if (f.cases.every((c) => c.pick === 'keep')) return f.sec;
    if (f.cases.every((c) => c.pick === 'remove')) return 0;
    const t = timeOf(f.cases);
    return t.missing || t.then === null || !t.sec ? null : Math.min(f.sec, (f.sec * t.then) / t.sec);
  }
  function countsOf(files) {
    const cs = files.flatMap((f) => f.cases);
    return Object.fromEntries(['keep', 'direct', 'remove'].map((k) => [k, cs.filter((c) => c.pick === k)]).concat([['all', cs]]));
  }
  const choice = (f) => ({ file: f.file, id: f.id, sec: f.sec, picks: Object.fromEntries(f.cases.filter((c) => c.pick !== c.verdict).map((c) => [c.case, c.pick])) });
  const named = (files) => { const m = new Map(); files.forEach((f) => m.set(f.group, [...(m.get(f.group) || []), f])); return [...m]; };
  // The choices that Save for later sends: each file of the review.
  const savedOf = (files) => ({ groups: named(files).map(([name, fs]) => ({ name, files: fs.map(choice) })) });
  // The cards that Trim tests makes: the files with a case to remove or rewrite, by group, at most CARD_FILES a card.
  function cardsOf(files) {
    return { groups: named(files.filter((f) => f.cases.some((c) => c.pick !== 'keep'))).flatMap(([name, fs]) => {
      const sorted = [...fs].sort((a, b) => (a.file < b.file ? -1 : 1)), parts = [];
      for (let i = 0; i < sorted.length; i += CARD_FILES) parts.push(sorted.slice(i, i + CARD_FILES));
      return parts.map((p, i) => ({ name: parts.length > 1 ? `${name}, part ${i + 1}` : name, files: p.map(choice) }));
    }) };
  }
  // The result: {cards: [{line, state, card}], before, now, waiting, removed: [{id, file, case, reason, back}]}. before: the
  // time of the files of the cards not closed, when each card was made; now: with the newest time of each file that ran
  // after its card landed; waiting: the files of landed cards with no such run, which count with their time before.
  function resultOf(rows, trim) {
    const state = (c) => { const card = cardOf(c, rows); return { line: c, state: card ? card.state : 'open', card }; };
    // The newest press first; the cards of one press have one time and keep their order (part 1, part 2).
    const cards = trim.cards.filter((c) => c.event === 'card').sort((a, b) => Date.parse(b.time) - Date.parse(a.time)).map(state), backs = trim.cards.filter((c) => c.event === 'back').map(state);
    const out = { cards, before: 0, now: 0, waiting: 0, removed: [] };
    cards.filter((c) => c.state !== 'closed').forEach((c) => objs(c.line.files).forEach((f) => {
      const before = num(f.sec);
      if (c.state === 'landed') {
        objs(f.removed).forEach((x) => out.removed.push({ id: c.line.id, file: f.file, case: x.case, reason: x.reason,
          back: backs.filter((b) => b.line.of === c.line.id && b.line.file === f.file && b.line.case === x.case).pop() || null }));
      }
      if (before === null) return;
      const row = objs(rows).find((r) => r.file === f.file), run = isObj(row?.lastRun) ? row.lastRun : {};
      const gone = c.state === 'landed' && (!row || row.tracked === false || row.removed === true);
      const after = c.state === 'landed' && num(run.sec) !== null && Date.parse(run.time) > Date.parse(c.card?.landed) ? run.sec : null;
      if (c.state === 'landed' && !gone && after === null) out.waiting += 1;
      out.before += before;
      out.now += gone ? 0 : after ?? before;
    }));
    return out;
  }
  // The step shown: the one pressed while it has something to show, else the newest one that has.
  function stepOf(asked, has) {
    if (asked && (asked === 1 || has[asked])) return asked;
    return has[2] ? 2 : has[3] ? 3 : 1;
  }

  // ---- the view ----
  let S, h, button, send, dk, near, draw, tmodel, ROWS, NO_SEAT;
  const ui = () => window.DASH_APP.use('verify-ui', S.ctx);
  const said = (el, text) => S.ctx.text.fill(el, text, null, new Set(), 'trim');
  const redraw = (act, el, file) => { S.keep = { act, file, near: el ? near(el) : undefined }; draw('tests'); };
  function off(b, why) { if (why) { b.disabled = true; b.title = why; } return b; }

  function head(step, has) {
    const row = h('div', 'tests-trim-steps');
    row.append(...[['1. Choose', true], ['2. Review', has[2]], ['3. Trim', has[3]]].map(([w, on], i) => {
      const b = button('', 'tests-trim-step', `trim-step-${i + 1}`, w, () => { S.tmStep.set(dk('step'), i + 1); redraw(`trim-step-${i + 1}`); });
      b.replaceChildren(S.ctx.chip(w, i + 1 === step ? 'info' : i + 1 < step ? 'ok' : 'quiet'));
      b.disabled = !on;
      if (i + 1 === step) b.setAttribute('aria-current', 'step');
      return b;
    }));
    const [title, text] = [['1. Choose what to look at', 'The slowest files are chosen first. You see the number of model calls before it starts.'],
      ['2. Review what it found', 'Each test has a reason and a choice.'],
      ['3. See the result', 'Conveyor builds the cards. You can put a removed test back.']][step - 1];
    return [row, h('h3', 'tests-trim-title', title), h('p', 'tests-trim-hint', text)];
  }
  function dock(strong, em, ...btns) {
    const el = h('div', 'tests-trim-dock'), text = h('span'), box = h('span', 'tests-trim-btns');
    text.append(h('strong', null, strong), h('em', null, em));
    box.append(...btns);
    el.append(text, box);
    return el;
  }
  function scanning(p) {
    const el = h('div', 'tests-trim-dock tests-trim-live'), bar = h('progress');
    bar.max = num(p.total) || 1; bar.value = num(p.done) || 0;
    bar.setAttribute('aria-label', 'Files read');
    const text = h('span');
    text.append(h('strong', null, `Reading ${bar.value + 1 > bar.max ? bar.max : bar.value + 1} of ${plural(bar.max, 'file')}`), bar);
    el.append(text, button('Stop', 'btn-quiet', 'trim-stop', 'Stop the scan', () => send('tests-trim', ['stop'], (t) => t)));
    return el;
  }

  // --- 1. Choose ---
  function pick(label, sub, sec, files, chosen, key) {
    const el = h('li', 'tests-trim-area'), lab = h('label'), box = h('input'), text = h('span'), n = files.filter((f) => chosen.has(f.file)).length;
    el.dataset.item = key;
    box.type = 'checkbox'; box.checked = n === files.length; box.indeterminate = n > 0 && n < files.length;
    box.dataset.act = 'trim-pick';
    box.addEventListener('change', () => {
      const next = new Set(chosen);
      files.forEach((f) => { if (n === files.length) next.delete(f.file); else next.add(f.file); });
      S.tmChosen.set(dk('chosen'), next);
      redraw('trim-pick', el);
    });
    text.append(h('strong', null, label), h('em', null, sub));
    lab.append(box, text);
    el.append(lab, h('span', 'tests-trim-num', sec === null ? 'No time' : secs(sec)));
    return el;
  }
  function list(key, items, rowOf) {
    // As parts/tests-reset.js: the Show more box kept on the page acts for this draw's items; a press draws again.
    const ul = h('ul', 'tests-trim-list'), kept = S.el && S.el.querySelector('section.tests-trim > .show-more');
    ul.dataset.item = key;
    let drawn = false;
    const more = S.ctx.more(key, items, (xs) => {
      if (drawn) { draw('tests'); return; }
      drawn = true;
      ul.replaceChildren(...xs.map(rowOf));
    }, ROWS, kept);
    more.dataset.item = `${key}-more`;
    return [ul, more === kept ? more.cloneNode(true) : more];
  }
  function choose(files, trim) {
    const mode = S.tmMode.get(dk('mode')) || 'slow', chosen = S.tmChosen.get(dk('chosen')) || firstOf(files), c = chosenOf(files, chosen, trim);
    const row = ui().pillsEl(['slow', 'area', 'files'], mode, (k) => { S.tmMode.set(dk('mode'), k); draw('tests'); },
      (k) => ({ slow: 'Slow files', area: 'By area', files: 'Files I choose' })[k]);
    row.classList.add('tests-trim-row');
    const q = S.tmFind.trim().toLowerCase();
    if (mode === 'files') row.append(ui().searchEl('Filter by file', S.tmFind, (v) => { S.tmFind = v; draw('tests'); }));
    const rows = mode === 'files' ? list('trim-files', [...files].sort(byTime).filter((f) => f.file.toLowerCase().includes(q)),
      (f) => pick(f.file, f.cases === null ? f.group : `${f.group} · ${plural(f.cases, 'case')}`, f.sec, [f], chosen, `trim-file:${f.file}`))
      : list(`trim-${mode}`, groupsOf(mode === 'slow' ? slowOf(files) : files),
        (g) => pick(g.name, plural(g.files.length, 'file') + (g.cases === null ? '' : ` · ${plural(g.cases, 'case')}`), g.sec, g.files, chosen, `trim-area:${g.name}`));
    if (!rows[0].childElementCount) rows[0] = h('p', 'tests-fact', mode === 'slow' ? 'No test file has a time on record. Use By area or Files I choose.' : 'No test file matches.');
    const why = !tmodel() ? `${NO_SEAT} It is on this tab, in the view Test Settings & Auto-file.` : trim.progress ? 'A scan runs now.'
      : !c.files.length ? 'Choose a file first.' : c.files.length > SCAN_MAX ? `One scan takes at most ${SCAN_MAX} files.` : null;
    const find = off(button('Find unneeded tests', 'btn-primary', 'trim-find', null, () => {
      S.tmStep.delete(dk('step'));
      send('tests-trim', ['scan', ...c.files], (t) => t);
    }), why);
    const out = [h('p', 'tests-trim-lead', 'Finds tests that nobody needs, one test case at a time. Nothing changes until you press Trim.')];
    if (trim.areasError) out.push(said(h('p', 'warn-note'), `Areas: ${trim.areasError}.`));
    out.push(row, ...rows, dock(`${plural(c.files.length, 'file')}, ${secs(c.sec)} chosen${c.untimed ? `, ${c.untimed} with no time` : ''}`,
      `About ${plural(c.calls, 'call')} of the Tests model, one for each file. No calls for files that did not change since the last scan.`, find));
    if (why && !trim.progress) out.push(h('p', 'tests-trim-hint', why));
    return out;
  }

  // --- 2. Review ---
  function caseRow(f, c) {
    const el = h('li', 'tests-trim-case'), text = h('div', 'tests-trim-ct'), seg = h('span', 'rules-seg');
    el.dataset.file = f.file; el.dataset.item = `trim-case:${f.file}:${c.case}`;
    text.append(h('code', null, f.whole ? 'The complete file' : c.case), said(h('span', 'tests-trim-why'), c.reason));
    if (str(c.other) && !c.reason.includes(c.other)) {
      const other = h('span', 'tests-trim-why', 'The other case: ');
      other.append(h('code', null, c.other));
      text.append(other);
    }
    if (str(c.raised)) text.append(said(h('span', 'tests-trim-why'), c.raised));
    if (str(c.protects)) text.append(S.ctx.chip(`Protects: ${c.protects}`, 'info'));
    seg.setAttribute('role', 'group'); seg.setAttribute('aria-label', `What to do with ${c.case}`);
    [['keep', 'Keep'], ['direct', 'Direct check'], ['remove', 'Remove']].forEach(([k, w]) => {
      const b = button(w, `rules-tog${k === 'remove' ? ' tests-trim-rm' : ''}`, `trim-${k}`, `${w}: ${c.case}`, () => {
        S.tmPicks.set(pickKey(f.id, c.case), k); redraw(`trim-${k}`, b, f.file);
      });
      b.setAttribute('aria-pressed', String(c.pick === k));
      seg.append(b);
    });
    el.append(text, h('span', 'tests-trim-num', c.sec === null ? 'No time' : secs(c.sec)), seg);
    return el;
  }
  function fileBox(f, cases) {
    const el = h('section', 'tests-trim-file'), title = h('h3'), ul = h('ul', 'tests-trim-cases'), then = thenOf(f);
    el.dataset.item = `trim-result:${f.file}`;
    title.title = f.file;
    title.append(h('code', null, f.name), h('span', null, `${plural(f.cases.length, 'case')} · ${f.sec === null ? 'no time on record' : secs(f.sec)}${then === null || then === f.sec ? '' : `, then about ${secs(then)}`}`));
    ul.append(...cases.map((c) => caseRow(f, c)));
    el.append(title, ul);
    return el;
  }
  function review(r, trim) {
    const n = countsOf(r.files), out = [], total = sum(r.files.map((f) => f.sec ?? 0)), untimed = r.files.filter((f) => f.sec === null).length;
    if (r.errors.length) {
      const ul = h('ul', 'tests-trim-list tests-trim-errors');
      ul.append(...r.errors.map((x) => {
        const li = h('li', 'tests-trim-area'), text = h('span');
        li.dataset.item = `trim-error:${x.file}`;
        text.append(h('code', null, x.file), said(h('em'), `No verdict: ${x.reason}`));
        li.append(text, S.ctx.chip('Not read', 'bad'));
        return li;
      }));
      out.push(ul);
    }
    if (!r.files.length) return out;
    const kpis = h('div', 'vfy-kpis tests-trim-kpis'), d = timeOf(n.direct);
    kpis.append(ui().kpiTileEl({ label: 'Cases', value: n.all.length, status: plural(r.files.length, 'file'), tone: 'quiet', sub: `${secs(total)} today${untimed ? `, ${plural(untimed, 'file')} with no time` : ''}` }),
      ui().kpiTileEl({ label: 'Keep', value: n.keep.length, status: 'Real risk', tone: 'info', sub: timeSaid(n.keep) }),
      ui().kpiTileEl({ label: 'Direct check', value: n.direct.length, status: 'Rewrite', tone: 'warn', sub: timeSaid(n.direct) + (n.direct.length && !d.missing && d.then !== null ? `, then about ${secs(d.then)}` : '') }),
      ui().kpiTileEl({ label: 'Remove', value: n.remove.length, status: 'Not needed', tone: 'bad', sub: timeSaid(n.remove) }));
    const show = S.tmShow.get(dk('show')) || 'all', q = S.tmQuery.trim().toLowerCase();
    const row = ui().pillsEl(['all', 'remove', 'direct', 'keep'], show, (k) => { S.tmShow.set(dk('show'), k); draw('tests'); },
      (k) => `${{ all: 'All', remove: 'Remove', direct: 'Direct check', keep: 'Keep' }[k]} ${n[k].length}`);
    row.classList.add('tests-trim-row');
    row.append(ui().searchEl('Filter by test or file', S.tmQuery, (v) => { S.tmQuery = v; draw('tests'); }));
    out.push(kpis, row);
    const boxes = r.files.map((f) => [f, f.cases.filter((c) => (show === 'all' || c.pick === show) && `${f.file} ${c.case}`.toLowerCase().includes(q))]).filter(([, cs]) => cs.length);
    const [ul, more] = list('trim-review', boxes, ([f, cs]) => { const li = h('li'); li.dataset.item = `trim-row:${f.file}`; li.append(fileBox(f, cs)); return li; });
    ul.className = 'tests-trim-results';
    out.push(...(boxes.length ? [ul, more] : [h('p', 'tests-fact', 'No test case matches.')]));
    out.push(h('p', 'tests-trim-hint', 'You can change each choice. A test that protects a secret, your files, money or an approval is always marked, and is never removed by itself.'));
    const cards = cardsOf(r.files), now = r.files.map(thenOf), known = !untimed && !now.includes(null);
    const why = trim.progress ? 'A scan runs now.' : !cards.groups.length ? 'Each test is Keep, so there is nothing to trim.' : null;
    const save = button('Save for later', 'btn-quiet', 'trim-save', null, () => send('tests-trim', ['save', JSON.stringify(savedOf(r.files))], (t) => t));
    const trimBtn = off(button('Trim tests', 'btn-primary', 'trim-cards', null, () => {
      send('tests-trim', ['cards', JSON.stringify(cards)], (t) => t, () => { S.tmStep.set(dk('step'), 3); });
    }), why);
    out.push(dock(`Remove ${n.remove.length}, rewrite ${n.direct.length}, keep ${n.keep.length}`,
      `Makes ${plural(cards.groups.length, 'card')}, one for each group of files.${known ? ` ${secs(total)} goes down to about ${secs(sum(now))}.` : ''}`, save, trimBtn));
    if (why && !trim.progress) out.push(h('p', 'tests-trim-hint', why));
    return out;
  }

  // --- 3. Trim ---
  const STATES = { landed: ['Landed', 'ok'], building: ['Building', 'info'], open: ['Waiting', 'quiet'], blocked: ['Blocked', 'bad'], closed: ['Closed', 'quiet'] };
  const stateChip = (s) => S.ctx.chip(...(STATES[s] || STATES.open));
  function cardRow(c) {
    const el = h('li', 'tests-trim-area'), text = h('span'), side = h('span', 'tests-trim-btns'), fs = objs(c.line.files);
    const cut = sum(fs.map((f) => objs(f.removed).length)), made = sum(fs.map((f) => num(f.direct) || 0)), done = c.state === 'landed';
    el.dataset.item = `trim-card:${c.line.id}`;
    text.append(h('strong', null, str(c.line.name) ? c.line.name : 'Trim card'),
      h('em', null, `${fs.map((f) => short(f.file)).join(', ')} · ${plural(cut, 'case')} ${done ? 'removed' : 'to remove'}, ${made} ${done ? 'rewritten' : 'to rewrite'}`));
    if (c.state === 'blocked' && str(c.card?.reason)) text.append(said(h('em'), c.card.reason));
    if (c.card) side.append(S.ctx.issueLink(c.card));
    side.append(stateChip(c.state));
    el.append(text, side);
    return el;
  }
  function bar(label, sec, of, ok) {
    const el = h('div'), fill = h('i', ok ? 'ok' : null);
    fill.style.width = `${of ? Math.round((sec / of) * 100) : 0}%`;
    el.append(h('span', null, label), fill, h('b', null, secs(sec)));
    return el;
  }
  function result(r) {
    const out = list('trim-cards', r.cards, cardRow);
    if (r.before) {
      const bars = h('div', 'tests-trim-bars');
      bars.append(bar('Before', r.before, r.before), bar('Now', r.now, Math.max(r.before, r.now), true));
      out.push(bars);
      if (r.waiting) out.push(h('p', 'tests-trim-hint', `${plural(r.waiting, 'file')} did not run after the card landed, and ${r.waiting === 1 ? 'counts' : 'count'} with the time before.`));
    }
    if (!r.removed.length) return out;
    const fold = h('details', 'tests-trim-fold'), ul = h('ul', 'tests-trim-removed');
    fold.dataset.item = 'trim-removed';
    fold.open = S.tmFold.get(dk('fold')) !== false;
    fold.addEventListener('toggle', (e) => S.tmFold.set(dk('fold'), e.currentTarget.open));
    ul.append(...r.removed.map((x) => {
      const li = h('li'), row = [h('code', null, x.case), said(h('span'), x.reason)];
      li.dataset.item = `trim-gone:${x.id}:${x.file}:${x.case}`; li.dataset.file = x.file;
      if (x.back && x.back.state !== 'closed') {
        const chip = stateChip(x.back.state);
        if (x.back.card) row.push(S.ctx.issueLink(x.back.card));
        row.push(h('em', null, 'Put back:'), chip);
      } else row.push(button('Put back', 'btn-sm btn-quiet', 'trim-back', `Put back: ${x.case}`, () => send('tests-trim', ['back', x.id, x.file, x.case], (t) => t)));
      li.append(...row);
      return li;
    }));
    fold.append(h('summary', null, `Removed tests (${r.removed.length})`), ul);
    out.push(fold);
    return out;
  }
  function trimPart() {
    const el = h('section', 'tests-trim');
    if (S.d.repo === null || !isObj(S.d.tests)) return el;
    const trim = trimOf(S.d.tests), rows = S.d.tests.files, files = filesOf(rows, trim);
    const r = reviewOf(files, rows, trim, S.tmPicks), res = resultOf(rows, trim);
    const has = { 2: r.files.length + r.errors.length > 0, 3: res.cards.length > 0 }, step = stepOf(S.tmStep.get(dk('step')), has);
    el.append(...head(step, has));
    if (trim.progress) el.append(scanning(trim.progress));
    el.append(...(step === 3 ? result(res) : step === 2 ? review(r, trim) : choose(files, trim)));
    return el;
  }
  window.DASH_APP.part('tests-trim', function (shared) {
    ({ S, button, send, dk, near, draw, tmodel, ROWS, NO_SEAT } = shared);
    if (S) {
      h = (...a) => S.ctx.h(...a);
      Object.assign(S, { tmStep: new Map(), tmMode: new Map(), tmChosen: new Map(), tmShow: new Map(), tmFold: new Map(), tmPicks: new Map(), tmFind: '', tmQuery: '' });
    }
    return { trimPart, trimOf, filesOf, groupsOf, firstOf, chosenOf, reviewOf, timeOf, thenOf, countsOf, savedOf, cardsOf, resultOf, stepOf };
  });
})();

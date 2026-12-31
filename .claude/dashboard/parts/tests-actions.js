// SPDX-License-Identifier: Apache-2.0
// The Tests panel's actions: the Tests model, the bar of the files selected, Optimize, Recent actions, Removed
// by Optimize, Test edits by cards, Test-speed survey and Auto-file. Part of panels/tests.js, which asks for it by name
// (DASH_APP.use) and gives it what it uses; boot.js loads it before the panels.
(() => {
  'use strict';
  // What this part uses of panels/tests.js, set when tests.js asks for the part (DASH_APP.part, at the end).
  let ROWS, PACK, CONTROL, S, num, list, obj, one, pct, tests, rules, dk, inForce, shown, marks, say, button, row,
    section, setting, ACTS, bulk, RUNNER_WHY, MODEL, OTHER, ID, NO_SEAT, SENDING, ta, CAME, LOST, printableLine,
    ctlTests, actions, mmss, limitOf, used, seatOf, tmodel, MUT_WHY, mutAsk, progress, mutNow, actBtn, send, copy,
    actArgs, actSaid, stopButton, result, running, queued, live, queuedSaid, actNow, shows, asking, field,
    anyIssueUrl, noIssue, draw, MARKS, fixable, askIssue, draftFix, control;

  // A model seat as three measures: CLI, Model and Effort (In force, a running action's line).
  const seatFacts = (cli, model, effort) => [['CLI', cli], ['Model', model], ['Effort', effort]].map(([k, x]) => S.ctx.text.measure(k, x));
  // ---- the Tests model: CLI, model (Other… for a typed name) and effort, as the Rules tab's roles ----
  function seatCtl() {
    const h = S.ctx.h, repo = S.d.repo, clis = obj(S.d.clis) || {}, inForce = tmodel();
    const set = { cli: inForce ? inForce.cli : '', model: inForce ? inForce.model : '', effort: inForce && inForce.effort ? inForce.effort : '' };
    const v = S.tmodel.get(repo) || Object.assign({ other: false }, set);
    const of = v.cli ? obj(clis[v.cli]) : null;
    // An installed CLI offers its own models with the catalog's models for it (testActions.models) after them, each
    // once, as the Rules tab's roles do; then Other… for a name typed in.
    const listed = window.CT_SHELL.roleModels(ta(), v.cli, of);
    const typed = !!v.cli && (v.other || (v.model !== '' && !listed.includes(v.model)) || !listed.length);
    const unsaved = () => { const d = S.tmodel.get(repo); return !!d && (d.cli !== set.cli || d.model.trim() !== set.model || d.effort !== set.effort); };
    const edit = (o) => {
      window.ACT_FEEDBACK?.clear(`tests:${repo}:tmodel-save:${repo}`);
      const d = Object.assign({}, S.tmodel.get(repo) || v, o);
      if (d.cli === set.cli && d.model.trim() === set.model && d.effort === set.effort && !d.other) S.tmodel.delete(repo); else S.tmodel.set(repo, d);
      draw();
    };
    const select = seatSelect;
    const cli = select('tmodel-cli', 'Tests model: CLI', seatClis(clis, v.cli), v.cli,
      (x) => edit({ cli: x, model: '', effort: '', other: false }));
    const model = select('tmodel-model', 'Tests model: model', v.cli ? [['', 'Pick a model']].concat(listed.map((m) => [m, m]), [[OTHER, 'Other…']]) : [['', 'No model']],
      typed ? OTHER : v.model, (x) => (x === OTHER ? edit({ other: true, model: listed.includes(v.model) ? '' : v.model }) : edit({ model: x, other: false })));
    model.disabled = !v.cli;
    const out = [row('cli', 'CLI', 'Installed on the build machine', null, cli)];
    const models = [model];
    if (typed) {
      models.push(field('tmodel-model-other', 'Tests model: model, not listed', v.model, (x) => { S.tmodel.set(repo, Object.assign({}, S.tmodel.get(repo) || v, { model: x, other: true })); mark(); },
        { placeholder: `a ${v.cli} model`, max: 192 }));
    }
    const effort = select('tmodel-effort', 'Tests model: effort', [['', 'Default effort']].concat(list(of && of.efforts).filter((e) => typeof e === 'string').map((e) => [e, e])), v.effort, (x) => edit({ effort: x }));
    effort.disabled = !v.cli;
    const flag = S.ctx.chip('Unsaved', 'warn');
    const seatKey = `tests:${repo}:tmodel-save:${repo}`, seatFocus = `tmodel-save:${repo}`;
    const save = button('Save seat', 'btn-primary af-one', 'tmodel-save', 'Save the Tests model: CLI, model and effort', () => seatSave(repo));
    save.dataset.focus = seatFocus;
    const cancel = button('Cancel', 'btn-quiet', 'tmodel-cancel', 'Put the Tests model back as it is in force', () => {
      window.ACT_FEEDBACK?.clear(seatKey);
      S.tmodel.delete(repo);
      draw();
    });
    // In force says what is saved only while the selects show another value (an unsaved change): else it repeats them.
    // A saved CLI this host does not have lists no efforts, so its effort cannot show: In force shows then too.
    const was = seatWas(h, inForce);
    const lost = !!set.cli && !obj(clis[set.cli]);
    function mark() {
      const on = unsaved();
      flag.hidden = !on;
      save.disabled = !on && !window.ACT_FEEDBACK?.isActive(seatKey);
      cancel.disabled = !on;
      was.hidden = !on && !lost;
    }
    mark();
    window.ACT_FEEDBACK?.apply(save, seatKey);
    out.push(row('model', 'Model', 'Selected model ID', null, ...models),
      row('effort', 'Effort', 'Reasoning budget', null, effort),
      row('tmodel', 'Tests model', 'Judge and Explain the slowdown use this seat. Run uses none.', null, flag, cancel, save, was));
    return out;
  }
  // The Tests model's CLI menu: Default, each CLI of this host, and a picked CLI this host does not have (off its
  // PATH), as on the Rules tab, so it shows as picked.
  function seatClis(clis, picked) {
    const gone = picked && !obj(clis[picked]) ? [[picked, `${picked} (not installed)`]] : [];
    return [['', 'Default (none)']].concat(Object.keys(clis).map((c) => [c, c]), gone);
  }
  // The Tests model's In force line: the saved seat's facts, or none.
  function seatWas(h, inForce) {
    const was = h('span', 'tests-in-force fact-row');
    was.append(h('span', 'board-label', 'In force'), ...(inForce ? seatFacts(inForce.cli, inForce.model, inForce.effort || 'default effort') : [h('span', 'board-from', 'none')]));
    return was;
  }
  // A menu of the Tests model (seatCtl): opts [value, text], value picked; fn(value) on a change.
  function makeSeatSelect(h, act, label, opts, value, fn) {
    const s = h('select', 'field board-select');
    opts.forEach(([x, t]) => { const o = h('option', null, t); o.value = x; o.selected = x === value; s.append(o); });
    s.dataset.act = act; s.setAttribute('aria-label', label);
    s.addEventListener('change', () => fn(s.value));
    return s;
  }
  function seatSelect(act, label, opts, value, fn) {
    return makeSeatSelect(S.ctx.h, act, label, opts, value, fn);
  }
  // Save of the Tests model (seatCtl): sends the model picked for project repo, or says what is missing.
  function seatSave(repo) {
    const d = S.tmodel.get(repo);
    if (!d) return;
    const m = d.model.trim();
    if (d.cli && !m) { say('Pick a model first.'); return; }
    if (d.cli && !MODEL.test(m)) { say('A model is one word of letters, digits and . _ : / @ [ ] -, starting with a letter or a digit.'); return; }
    const args = d.cli ? [d.cli, m].concat(d.effort ? [d.effort] : []) : ['default'];
    send('tests', args, () => `Saved: the Tests model is now ${d.cli ? `${d.cli} · ${m} · ${d.effort || 'default effort'}` : 'not set'}.`, (t, at) => {
      S.tmodel.delete(repo);
      S.seatSaved = { repo, value: d.cli ? { cli: d.cli, model: m, effort: d.effort || null } : null, was: seatOf(ctlTests()), at, read: S.read };
    }, null, false, repo, { key: `tests:${repo}:tmodel-save:${repo}`, focus: `tmodel-save:${repo}`, running: 'Saving', done: 'Saved' });
  }
  function actionsHead() {
    const el = section('tests-actions section-box', 'Tests Model Seat', CONTROL);
    el.append(...seatCtl());
    return el;
  }

  // ---- the bar of the files selected: Judge, Optimize, Run and Clear, and the answer for each file ----
  // The files an action of the bar acts on, in the table's order, and those it leaves out with why.
  function chosen(files, how) {
    const out = { files: [], left: [] };
    files.filter((f) => S.sel.has(f.file)).forEach((f) => {
      const why = how === 'judge' && !tmodel() ? NO_SEAT : how === 'optimize' && window.DASH_TESTS_RULES.runner(f) ? RUNNER_WHY : null;
      if (why) out.left.push({ file: f.file, why }); else out.files.push(f);
    });
    return out;
  }
  // A line of the bar's answer: an action started, its state now (its record, else as started here) and, once it
  // ended, its text to open; a Mutation check, its file's check now; else what the build machine answered.
  function answerLine(a, l, files) {
    const h = S.ctx.h, li = h('li', l.ok ? null : 'tests-refused'), f = files.find((x) => x.file === l.file);
    li.dataset.file = l.file;
    const s = S.started.get(dk(l.file)), x = a.kind === 'act' && l.ok ? actions().find((y) => y.id === l.text) || (s && s.id === l.text ? s : null) : null;
    if (x) {
      li.append(`${l.file}: ${a.what}: `, ...actNow(x));
      const text = S.texts.get(x.id) || '';
      if (!live(x) && x.hasText && !text) li.append(S.showOutput(x));
      if (!live(x) && text) {
        const d = h('details', 'tests-bar-text');
        d.open = S.barText.has(x.id);
        d.addEventListener('toggle', () => { if (d.open) S.barText.add(x.id); else S.barText.delete(x.id); });
        d.append(h('summary', null, 'Its text'), x.action === 'run' ? h('pre', 'tests-out', text) : S.ctx.md(text));
        li.append(d);
      }
    } else if (a.kind === 'mutate' && l.ok && f) li.append(`${l.file}: ${a.what}: `, ...mutNow(f));
    else li.textContent = `${l.file}: ${l.ok ? `${a.what}, taken: ${l.text}` : `${a.what}, refused: ${l.text}`}`;
    return li;
  }
  function startMany(how, files) {
    const { files: fs, left } = chosen(files, how), names = fs.map((f) => f.file);
    if (!names.length) { S.answers = { what: ACTS[how], kind: 'act', lines: [], left, note: 'No file to act on.' }; draw(); return; }
    bulk(ACTS[how], 'testaction', fs, left, (wave) => [...actArgs(how), ...wave.map((f) => f.file)], (lines) => lines.forEach((l) => {
      if (!l.ok || !ID.test(l.text)) return;
      S.started.set(dk(l.file), { id: l.text, action: how, file: l.file, start: new Date(S.ctx.now()).toISOString(), state: 'asked' });
    }));
  }
  function selBar(files) {
    const h = S.ctx.h, el = h('section', 'tests-selbar'), picked = files.filter((f) => S.sel.has(f.file)), n = picked.length;
    el.setAttribute('aria-label', 'Selected test files');
    const status = h('div', 'tests-selbar-status');
    status.setAttribute('aria-live', 'polite');
    status.append(h('p', 'board-label tests-selbar-count', `${n} selected`));
    const btns = h('div', 'tests-act-row');
    // With no Tests model (or every file a runner, for Optimize) a click says why in the bar: each file left out.
    const judge = actBtn('Judge', 'bulk-judge', `Judge the ${n} selected files`, () => startMany('judge', picked));
    judge.dataset.focus = `bulk-judge:${S.d.repo}`;
    if (!tmodel()) judge.title = NO_SEAT;
    const opt = actBtn('Optimize', 'bulk-optimize', 'Bulk Optimize: plan up to five files', () => {
      const { files: fs, left } = chosen(picked, 'optimize');
      const batch = fs.slice(0, 5);
      for (const f of fs.slice(5)) left.push({ file: f.file, why: 'Five files per batch.' });
      const a = S.answers = { what: 'Optimize', lines: [], left, pending: !!batch.length };
      if (!batch.length) { draw(); return; }
      send('testaction', ['optimize-bulk', ...batch.map((f) => f.file)], () => a.said, (text) => {
        a.pending = false;
        // The engine ranks files and may reuse a plan. Match IDs to files only from the snapshot.
        a.ids = text.split('\n').filter((id) => ID.test(id));
        a.ids.forEach((id) => S.keptPlans.delete(dk(id)));
        a.said = `Open each file to review its plan. ${text}`;
      }, (reason, lost, came) => {
        a.pending = false;
        if (lost) {
          a.said = came ? CAME : LOST;
          return a.said;
        }
        a.note = reason;
      }, false, S.d.repo, { key: `tests:${S.d.repo}:bulk-optimize`, focus: `bulk-optimize:${S.d.repo}`, running: 'Planning',
        done: () => { const k = a.ids ? a.ids.length : batch.length; return `${k} ${k === 1 ? 'plan' : 'plans'} started`; } });
    });
    opt.dataset.focus = `bulk-optimize:${S.d.repo}`;
    if (!chosen(picked, 'optimize').files.length) opt.title = RUNNER_WHY;
    const mut = actBtn('Mutation check', 'bulk-mutate', `Queue a mutation check for the ${n} selected files. ${MUT_WHY}`,
      () => mutAsk(picked, true));
    mut.dataset.focus = `bulk-mutate:${S.d.repo}`;
    mut.title = MUT_WHY;
    const run = actBtn('Run', 'bulk-run', `Run the ${n} selected files now`, () => startMany('run', picked));
    run.dataset.focus = `bulk-run:${S.d.repo}`;
    btns.append(judge, opt, run, mut,
      actBtn('Clear', 'bulk-clear', 'Clear the selection', () => {
        S.sel.clear(); S.answers = null; draw(); say('Selection cleared.');
      }));
    if (!tmodel()) btns.append(h('span', 'tests-why', `Judge: ${NO_SEAT}`));
    const a = S.answers;
    if (a) {
      const ul = h('ul', 'tests-selbar-answers');
      if (a.pending) { const li = h('li', 'tests-sending'); li.append(progress(`Sending: ${a.what}`), a.wave || `${a.what}: ${SENDING}`); ul.append(li); }
      a.lines.forEach((l) => ul.append(answerLine(a, l, files)));
      if (a.ids) actions().filter((x) => a.ids.includes(x.id)).forEach((x) => {
        const li = h('li');
        li.append(button(x.file, 'btn-quiet', 'goto', `Open ${x.file}`, () => {
          S.tabs.set(dk(x.file), 'overview');
          goto(x.file);
        }), ...actNow(x));
        ul.append(li);
      });
      a.left.forEach((l) => { const li = h('li', 'tests-why', `${l.file}: left out of ${a.what}: ${l.why}`); li.dataset.file = l.file; ul.append(li); });
      if (a.note) ul.append(h('li', 'tests-refused', a.note));
      if (a.said) ul.append(h('li', 'tests-why tests-said', a.said));
      status.append(ul);
    }
    el.append(status, btns);
    return el;
  }
  function proof(speed) {
    const el = S.ctx.h('span', 'tests-box-head'), T = S.ctx.text;
    el.append(T.measure('Paired proof', speed.outcome));
    if (speed.medians) {
      const { base, change } = speed.medians;
      const { planSeconds } = window.DASH_TESTS_RULES;
      for (const [key, label] of [['cpu', 'CPU'], ['caseSec', 'Sum of case times'], ['wallSec', 'Wall clock']]) {
        el.append(T.measure('Median ' + label, `${planSeconds(base[key]) ?? '—'} → ${planSeconds(change[key]) ?? '—'} s`));
      }
      el.append(T.measure('CPU s saved per pair', speed.pairs.map((p) => p.delta).join(', ')));
    }
    return el;
  }

  function planBox(a, f) {
    const h = S.ctx.h, el = h('div', 'tests-box'), key = dk(a.id), file = f.file;
    el.dataset.id = a.id;
    if (S.keptPlans.has(key)) {
      el.append(button('Show kept plan', 'btn-quiet', 'plan-show', null, () => { S.keptPlans.delete(key); draw(); }));
      return el;
    }
    const line = (label, value) => {
      const row = h('div', 'tests-fact'), body = h('span');
      window.DASH_APP.text.fill(body, value, null, new Set(), 'notes');
      row.append(h('span', 'board-label', label + ' '), body);
      el.append(row);
    };
    line('Optimize Plan', a.verdict);
    const p = a.profile, notes = a.challengerNotes, savings = a.expectedSavings;
    if (!p) { line('Profile', 'Missing. Run Optimize again.'); return el; }
    const facts = window.DASH_TESTS_RULES.planFacts(a);
    line('Profile', `${p.fileCpu ?? '—'} CPU s · ${facts.elapsed ?? '—'} s sum of case times · ${p.wallSec} s file wall clock · confidence ${p.confidence}`);
    const hot = facts.hot.map((c) => `${c.case} (${c.sec} s, ${c.cpu ?? '—'} CPU s)`);
    line('Hot cases by elapsed time and CPU', hot.join(' · ') || 'No case times reported.');
    if (a.rootCause) line('Root cause', a.rootCause);
    if (a.levers) line('Changes', a.levers.join(' · '));
    if (a.permittedHelpers) line('Permitted helpers', a.permittedHelpers.join(', ') || 'None');
    if (savings) line('Expected savings', `CPU ${savings.cpu} · wall clock ${savings.wall}`);
    if (a.invariants) line('Checks to keep', a.invariants.join(' · '));
    if (notes) line('Challenger', [notes.disposition, ...notes.objections].join(' · '));
    if (a.slowOnPurpose) line('Reason', a.slowOnPurpose);
    const last = optsOf(f)[0];
    if (last?.speed) {
      line('Latest card for this file', last.issue ? '#' + last.issue : last.card);
      el.append(proof(last.speed));
    }
    if (a.built) line('Build requested', a.built);
    if (window.DASH_TESTS_RULES.runner(f)) { line('Unavailable', RUNNER_WHY); return el; }
    const buttons = h('div', 'tests-box-btns');
    if (facts.build) {
      const buildBtn = button('Build', 'btn-primary', 'plan-build', null, () => {
        send('optimize-plan', ['build', a.id], (text) => text, (text) => {
          S.keptPlans.add(key);
          S.notes.set(dk(file), { what: 'Build', state: 'done', text });
        });
      });
      buildBtn.dataset.focus = `plan-build:${S.d.repo}:${a.id}`;
      buttons.append(buildBtn);
    }
    buttons.append(button('Keep', 'btn-quiet', 'plan-keep', null, () => { S.keptPlans.add(key); draw(); }),
      button('Mark slow on purpose', 'btn-quiet', 'plan-mark', null, () => {
        const draft = dk(`mark:${file}`);
        if (!S.drafts.has(draft)) {
          const reason = printableLine(facts.reason).trimStart(), max = window.DASH_APP.filingLimits.said;
          S.drafts.set(draft, reason.length > max ? printableLine(reason.slice(0, max - 1)) + '…' : reason);
        }
        S.keep = { file, act: 'slow-mark-field', scroll: true };
        draw();
      }));
    el.append(buttons);
    return el;
  }
  // ---- Optimize: each issue the Board filed for a file, and each Tests page card of no issue (issue null, with its
  // name, "No issue", which issueLink() shows), as its cards left it (the snapshot's optimize) ----
  const optsOf = (f) => list(f.optimize).filter((o) => obj(o) && (num(o.issue) !== null || (o.issue === null && typeof o.name === 'string')))
    .sort((x, y) => (Date.parse(y.time) || 0) - (Date.parse(x.time) || 0));
  // The state of an Optimize issue that is not blocked (optParts() says a blocked one's reason apart).
  function stateSaid(o) {
    if (o.state === 'landed') return `landed${typeof o.sha === 'string' && o.sha ? ` as ${o.sha.slice(0, 7)}` : ''}`;
    return o.state === 'closed' ? 'closed without landing' : String(o.state || 'open');
  }
  // The files that took its cases, each as code, joined with ", " (lead before them); null when none is on record.
  function intoEl(o, lead, rows) {
    const files = list(o.into).filter((x) => typeof x === 'string');
    if (!files.length) return null;
    const el = S.ctx.h('span', 'tests-into', lead || null);
    files.forEach((x, i) => el.append(...(i ? [', '] : []), rows?.has(x) ? fileEl(x, rows) : S.ctx.text.named('file', x)));
    return el;
  }
  // The fix its card made: sped up, split into <files>, merged into <files> or deleted.
  const fixSaid = (o) => ((o.fix === 'split' || o.fix === 'merged') && intoEl(o, `${o.fix} into `)) || (typeof o.fix === 'string' ? o.fix : null);
  // What a landed Optimize did (#130): its proof's CPU s before and after (with no after, the median of the file's runs
  // since it landed), the change, and whether it helped (the file got faster); null when its numbers are not on record.
  function gainOf(o) {
    const b = num(o.before), a = num(o.after) !== null ? o.after : num(o.since);
    if (!b || a === null) return null;
    const change = (a - b) / b;
    return { before: b, after: a, change, helped: Math.round(change * 100) < 0 };
  }
  const gainSaid = (g) => `${one(g.before)} → ${one(g.after)} CPU s (${pct(g.change)})`;
  const helpedChip = (g) => S.ctx.chip(g.helped ? 'Helped' : 'Did not help', g.helped ? 'ok' : 'warn');
  const STATE_TONE = { landed: 'ok', blocked: 'bad', closed: 'quiet' };
  // An Optimize issue's facts after its link, as parts: its state as a chip ("filed, " before a state other than
  // landed on the Timeline, a blocked one's reason after it); landed, its fix, its CPU s before → after with the
  // change, Helped or Did not help, the median of the file's runs since it landed, and on the Timeline (timeline) the
  // mutants its file's tests caught of those generated before it landed and after (#79: historical {at, killed, of}
  // records, when both are on record) as measures with a bar.
  function optParts(o, timeline) {
    const h = S.ctx.h, T = S.ctx.text, landed = o.state === 'landed', blocked = o.state === 'blocked';
    const out = [S.ctx.chip(`${timeline && !landed ? 'filed, ' : ''}${blocked ? 'blocked' : stateSaid(o)}`, STATE_TONE[o.state] || 'info')];
    if (blocked) out.push(h('span', 'board-from', typeof o.reason === 'string' && o.reason ? o.reason : 'no reason recorded'));
    if (o.speed) out.push(proof(o.speed));
    if (!landed) return out;
    const fix = fixSaid(o), g = gainOf(o);
    if (fix) out.push(T.measure('Fix', fix));
    if (g) {
      out.push(T.measure('CPU', gainSaid(g)), helpedChip(g));
      const n = num(o.sinceRuns) || 0;
      if (num(o.since) !== null && num(o.after) !== null) out.push(T.measure('Since it landed', `${one(o.since)} CPU s, the median of ${n} ${n === 1 ? 'run' : 'runs'}`));
    }
    const b = obj(o.mutantsBefore), a = obj(o.mutantsAfter), ok = (m) => m && num(m.killed) !== null && num(m.of) !== null;
    if (timeline && ok(b) && ok(a)) out.push(T.measure('Mutants caught (of generated) before', b.killed, b.of), T.measure('Mutants caught (of generated) after', a.killed, a.of));
    return out;
  }
  // The runs where a landed Optimize took effect: the first timed run of the file after it landed, to its issue. The
  // row keeps only the last runs: when fewer of them come after it than its sinceRuns (all the timed runs since it
  // landed), that first run is no longer kept and no run is marked.
  function optRuns(f) {
    const out = new Map(), runs = list(f.runs).filter((r) => obj(r) && !Number.isNaN(Date.parse(r.time))).sort((x, y) => Date.parse(x.time) - Date.parse(y.time));
    optsOf(f).filter((o) => o.state === 'landed' && !Number.isNaN(Date.parse(o.landed))).forEach((o) => {
      const after = runs.filter((x) => Date.parse(x.time) > Date.parse(o.landed) && num(x.cpu) !== null), r = after[0];
      if (r && after.length >= (num(o.sinceRuns) ?? Infinity) && !out.has(r)) out.set(r, o);
    });
    return out;
  }
  const optRunSaid = (o) => `first run after ${num(o.issue) !== null ? `Optimize #${o.issue}` : 'the Optimize card of no issue'} landed`;

  // ---- Recent actions: each kept action, mutation check and Optimize issue, newest first ----
  // A file named there opens its row: the search and the filter let it show.
  function reveal(file) {
    const f = list(tests() && tests().files).find((x) => obj(x) && x.file === file), q = S.query.trim().toLowerCase();
    if (f && ((S.filter !== 'all' && !marks(f).some((m) => m[0] === S.filter)) || !shows(f, q))) { S.filter = 'all'; S.query = ''; }
    S.open.add(file);
  }
  // On index.html a Tests view draws its parts alone (CT_SHELL.testsParts of the view on the page's root); a page
  // with no v2 shell draws all.
  const viewHas = (r = document.documentElement.dataset, on = window.CT_SHELL && r.ctDest !== undefined ? window.CT_SHELL.testsParts(r.ctDest, r.ctSub) : null) => (k) => !on || on.includes(k);
  function goto(file) {
    reveal(file); S.keep = { act: 'open', file };
    // On index.html a view with no table (Edits, Removed & Actions) opens File Explorer, where the row is (the shell reads
    // the address again at popstate), as parts/health-tuning.js opens Machine Tuning.
    if (!viewHas()('table')) {
      window.history.pushState(null, '', window.CT_SHELL.addressOf(window.location.href, 'tests', 'explorer'));
      window.dispatchEvent(new window.PopStateEvent('popstate'));
    }
    draw();
    const tr = Array.from(S.el.querySelectorAll('.tests-row')).find((r) => r.dataset.file === file);
    if (tr && typeof tr.scrollIntoView === 'function') tr.scrollIntoView({ block: 'nearest' });
    say(`Opened: ${file}`);
  }
  const fileEl = (file, rows) => (rows.has(file)
    ? button(file, 'btn-quiet tests-result-file', 'goto', `Open the row of ${file}`, () => goto(file))
    : S.ctx.h('span', 'tests-result-file', file));
  function historyParts(every, files, deleted, gone, historicalSection) {
    const h = S.ctx.h, ui = window.DASH_APP.use('verify-ui', S.ctx);
    const all = actions(), edits = editsOf(), rows = new Set(files.map((f) => f.file));
    // An action of no file (a suite plan, a pattern scan: file null) has an empty file and no file part in its row.
    const items = all.map((a) => ({ t: a.start || a.asked, a, file: typeof a.file === 'string' ? a.file : '' }))
      .concat(every.flatMap((f) => optsOf(f).map((o) => ({ t: o.time, o, file: f.file }))),
        every.filter((f) => obj(f.mutation)).map((f) => ({ t: f.mutation.end || f.mutation.at, f, file: f.file })))
      .sort((x, y) => (Date.parse(y.t) || 0) - (Date.parse(x.t) || 0));
    const tiles = h('div', 'vfy-kpis'), tabs = h('div', 'vfy-tabs');
    const weak = edits.filter(weakened).length;
    for (const [key, label, value, title, status, tone, sub] of [
      ['edits', 'Test Edits', edits.length, 'Weakened Edits', 'Review', 'warn', `Out of ${edits.length} card test edits`],
      ['removed', 'Removed by Optimize', gone.length, 'Removed by Optimize', 'Saved CPU', 'ok', 'Deleted or merged test files'],
      ['deleted', 'Historical Deleted', deleted.length, 'Historical Deleted', 'Archive', 'quiet', 'Untracked outside Optimize'],
      ['actions', 'Recent Actions', items.length, 'Recent Actions', `${all.filter(running).length} running`, 'info', 'Judge, Run, Debug & Mutation log'],
    ]) {
      const active = S.historyTab === key, onClick = () => { S.historyTab = key; draw(); };
      tiles.append(ui.kpiTileEl({ label: title, value: key === 'edits' ? weak : value, status, tone, sub, active, onClick }));
      const tab = button(label, active ? 'active' : '', `tab-history-${key}`, label, onClick);
      tab.append(ui.countEl(value));
      tab.setAttribute('aria-pressed', String(active));
      tabs.append(tab);
    }
    const parts = [tiles, tabs];
    if (S.historyTab === 'deleted') return [...parts, deleted.length ? historicalSection(deleted, every) : h('p', 'board-from', 'No deleted files.')];
    const filter = { edits: 'file or issue', removed: 'removed files', actions: 'actions' };
    parts.push(ui.searchEl(`Filter ${filter[S.historyTab]} (/)`, S.historyQuery, (q) => { S.historyQuery = q; draw(); }));
    const query = S.historyQuery.trim().toLowerCase();
    const matches = (...fields) => fields.join(' ').toLowerCase().includes(query);
    if (S.historyTab === 'edits') parts.push(editsSection(every, rows, edits.filter((e) => matches(e.file, e.card, e.issue, editSaid(e)))));
    if (S.historyTab === 'removed') parts.push(removed(gone.filter((f) => matches(f.file, ...optsOf(f).flatMap((o) => [o.issue, o.fix, ...list(o.into)]))), rows));
    if (S.historyTab === 'actions') {
      const pills = ui.pillsEl(['All', 'Optimize', 'Judge', 'Run', 'Mutation', 'Debug'], S.actionType, (type) => { S.actionType = type; draw(); });
      pills.querySelectorAll('button').forEach((b) => b.classList.add('vfy-tab-pill'));
      parts.push(pills);
      parts.push(recent(all, rows, items.filter(({ a, f, o, file }) => {
        const kind = f ? 'mutation' : a?.action || 'optimize';
        return (S.actionType === 'All' || S.actionType.toLowerCase() === kind)
          && matches(file, ACTS[kind] || kind, a?.state, f?.mutation.state, o?.state, o?.issue);
      })));
    }
    return parts;
  }
  function historyTable(el, items, labels, render, empty) {
    const key = `history-${S.historyTab}`;
    const kept = S.el.querySelector(`.show-more[data-item="${key}"]`);
    let drawn = false;
    const more = S.ctxs.tests.more(key, items, (part) => {
      if (drawn) return draw();
      drawn = true;
      window.DASH_APP.use('verify-ui', S.ctx).table(el, labels, part.map(render), empty);
    }, ROWS, kept);
    more.dataset.item = key;
    el.append(more === kept ? more.cloneNode(true) : more);
  }
  function historyRow(cls, ...cells) {
    const tr = S.ctx.h('tr', cls);
    for (const value of cells) tr.appendChild(S.ctx.h('td')).append(value);
    return tr;
  }
  function recent(all, rows, items) {
    const h = S.ctx.h, el = h('section', 'tests-results');
    el.append(h('h3', 'board-head', `Recent actions: ${all.filter(running).length} running, ${all.filter(queued).length} queued`));
    historyTable(el, items, ['Action', 'File', 'Model', 'Result', 'Took', 'Controls'], ({ t, a, o, f, file }) => {
      const line = h('div', 'tests-result-line'), name = a ? ACTS[a.action] || String(a.action) : f ? 'Mutation' : 'Optimize';
      const model = h('span', 'fact-row'), took = h('span'), controls = h('div', 'tests-result-line');
      const action = h('div');
      action.append(S.ctx.chip(name, 'info'), h('div', 'board-from', S.ctx.when(t)));
      const li = historyRow('tests-result-row', action, file ? fileEl(file, rows) : '—', model, line, took, controls);
      if (f) {
        li.dataset.item = `mutation|${file}`;
        line.append(...mutNow(f));
      } else if (o) {
        li.dataset.issue = String(o.issue);
        li.dataset.item = `optimize|${window.DASH_TESTS_RULES.optKey(o)}|${file}`;  // its key (tests-rows.js PLACE)
        line.append(S.ctx.issueLink(o), ...optParts(o, false));
      } else {
        li.dataset.id = a.id;
        if (running(a)) {
          // Its seat as measures (an engine command its words), and its time used as Runs, of its limit with a bar.
          const lim = limitOf(a), u = used(a);
          model.append(...(a.action === 'run' ? [h('span', 'board-from', 'engine command, no session')] : seatFacts(a.cli, a.model, a.effort)));
          took.append(lim ? S.ctx.text.measure('Runs', mmss(u), mmss(lim), u / lim) : S.ctx.text.measure('Runs', mmss(u)));
        } else if (queued(a)) line.append(h('span', 'board-from', queuedSaid(a)));
        else line.append(...result(a, true, { model, took }));
        if (live(a) && ID.test(a.id)) controls.append(stopButton(a, `Stop: ${actSaid(a)}`));
        else if (a.hasText && !S.texts.has(a.id)) controls.append(S.showOutput(a));
        else controls.append(button('Copy', 'btn-quiet', 'copy', `Copy the text: ${actSaid(a)}`, () => copy(S.texts.get(a.id) || '')));
        if (a.hasText && S.texts.has(a.id)) line.append(h('pre', 'tests-out', S.texts.get(a.id)));
      }
      return li;
    }, 'No actions to show.');
    return el;
  }
  // ---- Removed by Optimize: each file a landed Optimize deleted or merged, with its last numbers ----
  function removed(gone, rows) {
    const h = S.ctx.h, el = h('section', 'tests-removed');
    el.append(h('h3', 'board-head', 'Removed by Optimize'));
    historyTable(el, gone, ['Removed File', 'Action', 'Its last run', 'Its median', 'Landed', 'Destination / Coverage', 'Issue'], (f) => {
      const o = optsOf(f).find((x) => x.state === 'landed' && (x.fix === 'deleted' || x.fix === 'merged')) || {}, T = S.ctx.text;
      const cpu = (v) => num(v) === null ? '—' : `${one(v)} CPU s`;
      const tr = historyRow('tests-gone', T.named('file', f.file), S.ctx.chip(o.fix || 'removed', 'ok'),
        cpu(f.cpu), cpu(f.median), o.landed ? S.ctx.when(o.landed, { showZone: true }) : '—',
        intoEl(o, '', rows) || 'No test file is on record for its cases.',
        num(o.issue) !== null || typeof o.name === 'string' ? S.ctx.issueLink(o) : '—');
      tr.dataset.file = f.file;
      return tr;
    }, 'No removed files to show.');
    return el;
  }

  // ---- Test edits by cards (#76): what each landed card did to the test files main had ----
  // The five counts of an edit (the engine's testedits()), with their words for one and for more.
  const EDITS = [['removedAsserts', 'assertion removed', 'assertions removed'], ['changedExpected', 'expected value changed', 'expected values changed'],
    ['skipsAdded', 'skip, only or todo mark added', 'skip, only or todo marks added'], ['timeoutsRaised', 'timeout raised', 'timeouts raised'],
    ['casesDeleted', 'case deleted', 'cases deleted']];
  const weakened = (e) => EDITS.some(([k]) => (num(e[k]) || 0) > 0);
  const editsOf = () => list((tests() || {}).edits).filter((e) => obj(e) && typeof e.file === 'string');
  // An edit's counts above 0, each [its number, its words for that number].
  const editCounts = (e) => EDITS.filter(([k]) => (num(e[k]) || 0) > 0).map(([k, one1, more1]) => [e[k], e[k] === 1 ? one1 : more1]);
  function editSaid(e) {
    if (e.read === false) return 'Edited, not read';
    const said = editCounts(e).map(([n, word]) => `${n} ${word}`);
    return said.length ? said.join(', ') : 'Edited, nothing weakened';
  }
  // The same as parts: each count a red count tile (it weakened the tests, as the Weakened chip), or the chip of an
  // edit not read or of one that weakened nothing.
  function editParts(e) {
    if (e.read === false) return [S.ctx.chip('Edited, not read', 'warn')];
    const said = editCounts(e).map(([n, word]) => S.ctx.text.count(n, word, 'bad'));
    return said.length ? said : [S.ctx.chip('Edited, nothing weakened', 'ok')];
  }
  // An edit's card by its issue, "#NN" (a link to it in the project's GitHub repoUrl, else in the repository of any, an
  // issue URL of a test run; no link when neither is on record), never by the card's id (#130): "a card" when it has none.
  function editIssue(e, any) {
    if (num(e.issue) === null) return S.ctx.h('span', 'issue', 'a card');
    const repo = S.ctx.text.repoOf({ repoUrl: S.d.repoUrl, url: any });
    return S.ctx.issueLink({ issue: e.issue, url: repo ? `${repo}/issues/${e.issue}` : null });
  }
  // One edit: its card's issue, the file, its time and its counts.
  function editLine(e, rows, any) {
    const counts = S.ctx.h('span', 'tests-edit-counts fact-row');
    if (weakened(e)) counts.append(S.ctx.chip('Weakened', 'warn'));
    counts.append(...editParts(e));
    const li = historyRow('tests-edit', editIssue(e, any), rows.has(e.file) ? fileEl(e.file, rows) : S.ctx.text.named('file', e.file), counts, S.ctx.when(e.time));
    li.dataset.file = e.file;
    // Its key (tests-rows.js PLACE): its card and file, as two cards can edit one file.
    li.dataset.item = `${e.card ?? e.issue ?? e.time}|${e.file}`;
    return li;
  }
  function editsSection(files, rows, all) {
    const h = S.ctx.h, el = h('section', 'tests-edits'), weak = all.filter(weakened), any = anyIssueUrl(files);
    el.append(h('h3', 'board-head', 'Test edits by cards'));
    const bar = h('div', 'tests-filters');
    bar.setAttribute('role', 'group'); bar.setAttribute('aria-label', 'Show the test edits');
    [['weakened', 'Weakened only', weak.length], ['all', 'All edits', all.length]].forEach(([k, name, n]) => {
      const b = button(`${name} (${n})`, 'vfy-tab-pill', 'edits-filter', `${name}: ${n} ${n === 1 ? 'edit' : 'edits'}`, () => { S.edits = k; draw(); say(`Showing: ${name}`); });
      b.dataset.filter = k; b.setAttribute('aria-pressed', String(S.edits === k));
      bar.append(b);
    });
    const shown = S.edits === 'all' ? all : weak;
    el.append(bar);
    historyTable(el, shown, ['Issue', 'Test File', 'Changes Detected', 'When'], (e) => editLine(e, rows, any),
      S.historyQuery.trim() ? 'No edits match.' : S.edits === 'all' ? 'No landed card changed a test file that main had.' : 'No landed card weakened a test file that main had.');
    return el;
  }

  // ---- Auto-file: the switch, the preview, the guards, the rules and the log ----
  const rulesCmd = (args) => ['control', { action: 'testrules', args, repo: S.d.repo }];
  const WHOLE1 = /^[1-9][0-9]{0,5}$/, WHOLE0 = /^[0-9]{1,6}$/, LIMIT = /^[0-9]{1,6}(\.[0-9]{1,3})?$/;
  const ONOFF = [['true', 'On'], ['false', 'Off']];
  const MEASURES = [['usual', 'CPU s over its usual'], ['clock', 'Clock s over its CPU s'], ['flaky', 'Kept off as flaky'], ['failed', 'Failed test steps']];
  // A setting's check: why the value is not sent, or null.
  const checkBy = (re, words) => (v) => (re.test(v) ? null : words);
  function matchSaid(m) {
    const v = obj(m.values) || {};
    return Object.entries(v).map(([k, x]) => `${k} ${Array.isArray(x) ? x.map((y) => (num(y) === null ? String(y) : one(y))).join(', ') : x}`).join('; ');
  }
  function resultSaid(m) {
    if (m.result === 'filed') return `Filed #${m.issue}`;
    if (m.result === 'stopped') return `Stopped by ${m.guard}: ${m.why}`;
    if (m.result === 'not filed') return 'Not filed: GitHub did not take it';
    return 'Would file';
  }
  function previewTable(r) {
    const h = S.ctx.h, last = obj(r.last), matches = list(last && last.matches).filter(obj), el = h('div', 'tests-set-box tests-auto-preview');
    el.append(h('p', 'board-head', last ? `Preview: what the rules matched at ${S.ctx.when(last.time)}, with the result of the guards for each match` : 'Preview: the rules did not run yet'));
    if (!matches.length) { el.append(h('p', 'board-from', last ? 'The rules matched no file.' : 'The rules run after each card test step.')); return el; }
    const t = h('table', 'tests-table tests-auto-table'), head = h('tr'), body = h('tbody'), thead = h('thead');
    ['Rule', 'File', 'Measured', 'Result'].forEach((x) => { const th = h('th', null, x); th.scope = 'col'; head.append(th); });
    matches.forEach((m) => {
      const tr = h('tr', 'tests-auto-match');
      tr.dataset.item = `${m.rule}|${m.file}`;  // its key (tests-rows.js PLACE)
      [m.rule, m.file, matchSaid(m), resultSaid(m)].forEach((x) => tr.append(h('td', null, String(x))));
      body.append(tr);
    });
    thead.append(head); t.append(thead, body);
    el.append(t);
    return el;
  }
  // ---- Test-speed survey: the pack's test.survey and test.surveyHour (conveyor/README.md, The test-speed survey), as
  // the snapshot's tests.settings.survey gives them (surveystate(), snapshot/suite.py). Off (the default), Weekly or
  // Monthly, and the build machine's hour, 00 to 23 (setting(): Unsaved, then Save sends `conveyor.sh
  // test-settings survey <off | weekly | monthly>` or `survey-hour <hour>`), and a line with the last survey filed and
  // the next due date, or Off. A snapshot with no survey state shows no rows.
  // The line reads the values shown (a value saved here and not yet in a snapshot, else the snapshot's): the next date
  // is the snapshot's only while both are the snapshot's own, as the engine works it out from them.
  const SURVEYS = [['off', 'Off'], ['weekly', 'Weekly'], ['monthly', 'Monthly']];
  function surveyHour(sv, hour, date = false) {
    const at = sv.hours?.[hour];
    if (at === null) return `Hour ${hour} skipped by the clock change`;
    if (!Number.isFinite(at)) return 'Survey time not supplied by the build machine';
    return S.ctx.stamp(at, { date, showZone: true });
  }
  function surveySaid(sv) {
    const on = shown('survey'), hour = shown('surveyHour');
    const last = obj(sv.last), when = last && typeof last.at === 'string' ? ` ${S.ctx.when(last.at, { showZone: true })}` : '';
    const filed = last ? `#${num(last.issue) === null ? '?' : last.issue}${when}` : 'none yet';
    const next = on === 'off' ? 'Off'
      : on !== inForce('survey') || hour !== inForce('surveyHour') ? 'shown once the build machine reads the new setting'
      : typeof sv.next === 'string' ? surveyHour(sv, hour, true) : 'not known';
    return `Last survey filed: ${filed}. Next due: ${next}.`;
  }
  function surveyPart() {
    const h = S.ctx.h, sv = obj(obj(tests() && tests().settings) && tests().settings.survey);
    const el = section('tests-survey', `Test-speed survey (${window.DASH_APP.timezone().abbr})`, sv ? PACK : null);
    el.id = 'tests-survey';
    if (!sv) { el.append(h('p', 'board-from', 'The build machine does not name the survey. It runs an older Conveyor.')); return el; }
    el.querySelector('.tests-set-head').append(' ', window.DASH_APP.zoneLink('Change timezone'));
    el.append(row('survey', 'Survey', 'A card that runs each test file alone while the machine is quiet, and records its clock and CPU seconds. Off by default.', null,
      ...setting('survey', { act: 'survey', label: 'Test-speed survey', choices: SURVEYS, check: () => null, send: (v) => control(['survey', v]),
        said: (v) => `Test-speed survey is now ${(SURVEYS.find(([k]) => k === v) || [v, v])[1]}` })));
    if (Array.isArray(sv.hours) && sv.hours.length === 24) {
      const choices = sv.hours.map((_, i) => [String(i), surveyHour(sv, i)]);
      el.append(row('survey-hour', 'Survey hour', 'Times use your time zone. The build machine keeps the schedule on its clock.', null,
        ...setting('surveyHour', { act: 'survey-hour', label: 'Survey hour', choices, check: () => null, send: (v) => control(['survey-hour', v]),
          said: (v) => `Survey hour is now ${surveyHour(sv, v)}` })));
    } else el.append(h('p', 'board-from', 'The build machine did not supply the survey hours.'));
    el.append(row('survey-state', 'Last and next', 'The last survey issue filed, and the day the next one is due.', null, h('span', 'board-value', surveySaid(sv))));
    return el;
  }
  function autofile() {
    const h = S.ctx.h, r = rules(), named = obj(tests() && tests().rules), el = section('tests-auto section-box', 'Auto-File Rules', named ? PACK : null);
    if (!named) { el.append(h('p', 'board-from', 'The build machine names no auto-file rules. It runs an older Conveyor.')); return el; }
    const on = shown('rules-on') === 'true', confirm = asking('on');
    el.querySelector('.tests-set-head').append(' ', S.ctx.chip(on ? 'On' : 'Off', on ? 'ok' : 'quiet'));
    const sw = on
      ? actBtn('Turn off', 'auto-off', 'Turn auto-file off', () => sendRule('rules-on', ['off'], 'false', 'Auto-file is now Off.'))
      : actBtn('Turn on (preview matches)', 'auto-on', 'Turn auto-file on: shows the preview first', () => {
        window.ACT_FEEDBACK?.clear(`tests:${S.d.repo}:auto-on-confirm:${S.d.repo}`);
        S.ask = { kind: 'on', repo: S.d.repo }; S.keep = { act: 'auto-on-confirm' }; draw(); say('Check the preview. Then click "Turn on: confirm".');
      });
    if (on) sw.dataset.focus = `auto-off:${S.d.repo}`;
    el.append(row('auto-switch', 'Auto-file test issues', 'One switch for all the rules. On: the rules file issues after each card test step. Off: they file none.', null,
      confirm ? null : sw));
    if (confirm && !on) {
      const c = h('div', 'tests-preview');
      c.dataset.armed = '';
      const confirmBtn = button('Turn on: confirm', 'btn-primary', 'auto-on-confirm', 'Turn auto-file on', () => { S.ask = null; sendRule('rules-on', ['on'], 'true', 'Auto-file is now On.'); });
      confirmBtn.dataset.focus = `auto-on-confirm:${S.d.repo}`;
      c.append(h('p', 'board-head', 'Check the preview below. With the switch on, the rules file such issues after each card test step.'),
        confirmBtn,
        button('Cancel', 'btn-quiet', 'auto-on-cancel', 'Cancel: keep auto-file off', () => { S.ask = null; draw(); say('Canceled. Auto-file stays Off.'); }));
      el.append(c);
    }
    el.append(previewTable(r));
    // The rules, each with its fields.
    const rs = h('div', 'tests-auto-rules');
    rs.append(h('p', 'board-head', 'Rules'));
    const all = list(r.list).filter((x) => obj(x) && typeof x.name === 'string');
    if (!all.length) rs.append(h('p', 'board-from', 'No rule. Add one with conveyor.sh testrules add on the build machine.'));
    all.forEach((x) => rs.append(autoRule(x)));
    el.append(rs);
    const extras = h('details', 'tests-auto-extra');
    extras.open = S.setEl.querySelector('.tests-auto-extra')?.open ?? true;
    extras.append(h('summary', null, 'Guards and filing log'), autoGuards(), autoLog(r));
    el.append(extras);
    return el;
  }
  // The guards for all the auto-file rules (autofile).
  function autoGuards() {
    const h = S.ctx.h, g = h('div', 'tests-auto-guards');
    g.append(h('p', 'board-head', 'Guards for all rules'));
    [['perDay', 'Most issues in one day', WHOLE1, 'a whole number of 1 or more', 'The rules file no more issues than this in one day. The rest wait for the next day.'],
      ['maxOpen', 'Most issues open at one time', WHOLE1, 'a whole number of 1 or more', 'The rules file no issue while this many of their issues are open.'],
      ['quietDays', 'Days with no issue for a file after its last issue closed', WHOLE0, 'a whole number of 0 or more', 'The rules file no issue about a file for this many days after its last issue closed.']].forEach(([k, words, re, what, help]) => {
      g.append(row(`guard-${k}`, words, help, null, ...setting(`guard:${k}`, { act: `guard-${k}`, label: words, type: 'number',
        check: checkBy(re, `${words} is ${what}.`), send: (v) => rulesCmd(['guard', k, v]), said: (v) => `${words}: now ${v}` })));
    });
    g.append(row('guard-burst', 'Stop a burst', 'On: when one run of the rules matches more files than one day allows, it files nothing. Off: it files up to the day\'s limit.', null, ...setting('guard:burst', { act: 'guard-burst', label: 'Stop a burst', choices: ONOFF,
      check: () => null, send: (v) => rulesCmd(['guard', 'burst', v]), said: (v) => `Stop a burst is now ${v === 'true' ? 'On' : 'Off'}` })));
    return g;
  }
  // One auto-file rule x, with its fields (autofile).
  function autoRule(x) {
    const h = S.ctx.h, box2 = h('div', 'tests-rule'), name = x.name;
    box2.dataset.rule = name;
    box2.append(h('p', 'board-label', `Rule: ${name}`));
    // What the saved measure means (before a snapshot names it too, as its field shows it): parts/tests-runs.js.
    const rule = window.DASH_TESTS_RULES.autoRuleFields(shown(`rule:measure:${name}`));
    if (rule.ignored) { box2.append(h('p', 'board-from', rule.note)); return box2; }
    const fld =(k, words, help, o) => box2.append(row(`rule-${k}`, words, help, null, ...setting(`rule:${k}:${name}`, Object.assign({ act: `rule-${k}`, label: `${words} of rule ${name}`,
      send: (v) => rulesCmd(['set', name, k, v]), said: (v) => `rule ${name}: ${k} now ${v}` }, o))));
    fld('on', 'Rule status', 'A paused rule files no issues.', { toggle: true, check: () => null });
    fld('measure', 'Measure', 'What the rule measures in the test runs of each file.', { choices: MEASURES, check: () => null });
    fld('limit', 'Limit (times, or a count)', rule.limitHelp, { type: 'number', check: checkBy(LIMIT, 'The limit is a number of 0 or more, as 1 or 1.5.') });
    fld('runs', 'Runs in a row', rule.runsHelp, { type: 'number', check: checkBy(WHOLE1, 'Runs in a row is a whole number of 1 or more.') });
    fld('minRuns', 'Least runs on record', 'The rule does not look at a file with fewer runs on record.', { type: 'number', check: checkBy(WHOLE0, 'Least runs on record is a whole number of 0 or more.') });
    if (rule.count) fld('days', 'Days', 'The rule counts the test steps of this many past days.', { type: 'number', check: checkBy(WHOLE1, 'Days is a whole number of 1 or more.') });
    if (rule.minClock) fld('minClock', 'Least clock s of a run', 'A file matches only when each of those runs took at least this many clock seconds.', { type: 'number', check: checkBy(LIMIT, 'Least clock s is a number of 0 or more.') });
    return box2;
  }
  // What auto-file did (autofile), from the rules' record r.
  function autoLog(r) {
    const h = S.ctx.h;
    const log = list(r.log).filter(obj), ul = h('ul', 'tests-auto-log'), T = S.ctx.text, any = anyIssueUrl(list(tests() && tests().files));
    // Each as parts: its time, Filed with the issue's link or Stopped with the guard By, the rule and the file as code,
    // and why as its sentence.
    log.forEach((l) => {
      const li = h('li', 'tests-auto-line fact-row'), filed = l.event === 'filed';
      li.append(h('span', 'board-from', S.ctx.when(l.time)), S.ctx.chip(filed ? 'Filed' : 'Stopped', filed ? 'ok' : 'warn'),
        filed ? editIssue({ issue: l.issue }, any) : T.measure('By', String(l.guard)), T.measure('Rule', T.named('rule', String(l.rule))), T.named('file', String(l.file)));
      if (l.why) li.append(h('span', 'board-from', String(l.why)));
      li.dataset.item = `${l.time}|${l.event}|${l.rule}|${l.file}`;  // its key (tests-rows.js PLACE)
      ul.append(li);
    });
    if (!log.length) ul.append(h('li', 'board-from', 'Auto-file filed nothing and stopped nothing yet.'));
    // The preview and the log are boxes of their own (ct-views.css), apart from the settings rows.
    const did = h('div', 'tests-set-box tests-auto-did');
    did.append(h('p', 'board-head', 'What auto-file did'), ul);
    return did;
  }
  // ---- an ask in the address from Health or Release ----
  // ?testFile=<file> opens the row without starting a Fix failures preview.
  // ?filter=<a filter> (all, or a status of MARKS) shows only the files with that status; ?fixfails=<file> opens that
  // file's row with its Fix failures preview, as the row's own button does (askIssue(draftFix)). Each is read once, for
  // the project the address names (?repo=, none: the one shown), then cleared from the address; a value this page has
  // no filter or file for is refused, named in the line.
  function fromAddress() {
    const p = S.ctx.param, filter = p('filter'), inspect = p('testFile'), file = inspect ?? p('fixfails'), repo = p('repo');
    if ((filter === null && file === null) || S.d.repo === null || !tests() || (repo !== null && repo !== S.d.repo)) return null;
    S.ctx.params({ filter: null, fixfails: null, testFile: null });
    let note = null;
    if (filter !== null) {
      if (filter === 'all' || MARKS.some(([k]) => k === filter)) S.filter = filter;
      else note = `Not shown: the address asks for the filter "${filter}", which the Tests page does not have.`;
    }
    if (file === null) return note;
    const found = list(tests().files).find((x) => obj(x) && x.file === file);
    if (found && window.CT_SHELL.historicalTestFile(found)) {
      return `Not opened${inspect === null ? ' for Fix failures' : ''}: ${file} is no longer tracked on main. Inspect its history under Edits, Removed & Actions.`;
    }
    const f = found && window.CT_SHELL.activeTestFile(found) ? found : null;
    if (!f) return `Not opened: the Tests page has no test file ${file}.`;
    reveal(file);
    if (inspect !== null) {
      S.keep = { act: 'open', file };
      return note;
    }
    if (!fixable(f).length) return `No Fix failures for ${file}: no failure of it counts that a card's change did not cause.`;
    // With Skip GitHub issues for: Tests page actions On (noIssue()), askIssue() starts a card at once: an address never does that,
    // so the row opens and its own Fix failures button is the one press that starts it.
    if (noIssue()) return `Opened: ${file}. Press Fix failures on its row to start a card with no ${window.DASH_TRACKER.issuePhrase(S.d?.repo)}.`;
    askIssue(draftFix, f, { act: 'issue-title', file, scroll: true });
    return note;
  }
  // The switch, saved as the other settings are: it shows as saved until a snapshot names it.
  function sendRule(key, args, v, said) {
    const was = inForce(key);
    send('testrules', args, () => said, (t, at) => { S.pending.set(dk(key), { key, v, was, at, read: S.read }); });
  }
  window.DASH_APP.seatSelect = makeSeatSelect;
  window.DASH_APP.part('tests-actions', function (shared) {
    ({ ROWS, PACK, CONTROL, S, num, list, obj, one, pct, tests, rules, dk, inForce, shown, marks, say, button, row,
      section, setting, ACTS, bulk, RUNNER_WHY, MODEL, OTHER, ID, NO_SEAT, SENDING, CAME, LOST, printableLine,
      ta, ctlTests, actions, mmss, limitOf, used, seatOf, tmodel, MUT_WHY, mutAsk, progress, mutNow, actBtn, send,
      copy, actArgs, actSaid, stopButton, result, running, queued, live, queuedSaid, actNow, shows, asking, field,
      anyIssueUrl, noIssue, draw, MARKS, fixable, askIssue, draftFix, control } = shared);
    return { actionsHead, selBar, planBox, optsOf, gainOf, helpedChip, optParts, optRuns,
      optRunSaid, historyParts, fileEl, weakened, editsOf, editSaid, editIssue, surveyPart, autofile, fromAddress, seatSelect, viewHas, goto };
  });
})();

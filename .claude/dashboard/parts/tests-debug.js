// SPDX-License-Identifier: Apache-2.0
// The Tests panel's debug runs: Debug a case and the Debug run box. Part of panels/tests.js, which asks for it by name
// (DASH_APP.use) and gives it what it uses; boot.js loads it before the panels.
// Debug, on each case of a line of an opened file's Failures (and on each of its flaky cases), opens the "Debug a case"
// box under that list: 1 to TADEBUGMAX debugger rows (the snapshot's testActions.debug), each a CLI on the host,
// a model (the CLI's own models with the pack's for it, as the Tests model's
// list, or one typed when it lists none) and an effort (the CLI's), the first row the Tests model's when it runs on one
// of them, then the run's limits in two lines; "Start <n> debuggers" sends POST control {action: testaction, args: [debug, file, case, <cli>:<model>:<effort>...]}
// (`conveyor.sh testaction debug`), Cancel closes it.
// The Debug run box of a file (on Overview, after its failures): a round, the debuggers of one Start (the snapshot's
// testActions records with action debug and the same round), its newest, or the earlier one picked from the list of
// its earlier debug runs. GET debug?repo=…&round=… (dashboard.sh --debug: `conveyor.sh history debug`) gives each
// debugger's whole report and diff, each Evidence line of its report compared on the host at the run's commit and on
// main now, and moved, main's commits past that commit: "Main moved <n> commits since this run" shows when it is past.
// Each debugger, side by side: its CLI, model and effort and its state as chips, a bar while it runs ("running <mm:ss>
// of <limit>", and "No report yet" with no report part), the Fault and Runs of its report as chips, its Cause, its Evidence lines each with "matches main" or "changed on main" and its text, and for an
// ended one each heading (Cause, Evidence, Fault, Runs, Fix) its report does not have as "the report has no <heading>",
// warn, and "▸ Show the fix (<n> lines, <k> file)", its diff in place. Stop (one debugger), Stop all (each running or queued one of the round), Full report (its whole text and diff)
// and File this fix: test-issue (`conveyor.sh testissue`) with the title "Fix <case> in <file>" and a body of the
// report's Cause, Evidence, Fault, Runs and the diff, each cut to its share of the most the server takes. GET debug is
// read again when a debugger of the round changes state, and once a minute old at a draw, as main moves.
(() => {
  'use strict';
  // What this part uses of panels/tests.js and its parts, set when tests.js asks for the part (DASH_APP.part, at the end).
  let S, list, obj, num, button, field, say, send, CAME, progress, live, used, limitOf, mmss, actions, ta, tmodel, MODEL,
    ID, TITLE_MAX, BODY_MAX, WAIT, plural, draw;
  // The limits of a debug run, as the engine's start command reads them (the snapshot's testActions.debug: TADEBUGMAX
  // debuggers of one Start, TADEBUGLIMIT seconds each, TAMAX test actions at once); null for one the snapshot lacks.
  const limits = () => obj(ta().debug) || {};
  const debugMax = () => num(limits().max) || 1;  // with none on record, one debugger: the engine takes 1 at least
  const COUNT = ['no', 'one', 'two', 'three', 'four', 'five', 'six', 'seven', 'eight', 'nine'];
  const HEADS = ['Cause', 'Evidence', 'Fault', 'Runs', 'Fix'];  // the report's headings, in their order (TADEBUG)
  const HEAD = /^[#*\s]*(Cause|Evidence|Fault|Runs|Fix)[*\s]*(?::|$)\s*(.*)$/;
  const STATE = { queued: ['Queued', 'quiet'], running: ['Running', 'info'], done: ['Done', 'ok'], failed: ['Failed', 'bad'], stopped: ['Stopped', 'quiet'], 'timed out': ['Timed out', 'bad'] };
  const AT = { same: ['matches main', 'ok'], changed: ['changed on main', 'warn'] };

  // ---- Debug a case ----
  const clis = () => obj(S.d.clis) || {};
  const installed = () => Object.keys(clis()).filter((c) => obj(clis()[c]));
  const strs = (xs) => list(xs).filter((x) => typeof x === 'string' && x);
  const modelsOf = (cli) => window.CT_SHELL.roleModels(ta(), cli, obj(clis()[cli]));
  const effortsOf = (cli) => (obj(clis()[cli]) ? strs(clis()[cli].efforts) : []);
  const effortFor = (cli, want) => { const es = effortsOf(cli); return es.includes(want) ? want : es.includes('medium') ? 'medium' : es[0] || ''; };
  // A new row: the Tests model when it runs on a CLI a debugger runs on, else the first such CLI with its first model.
  function newRow() {
    const seat = tmodel(), cli = seat && installed().includes(seat.cli) ? seat.cli : installed()[0] || '';
    return { cli, model: seat && seat.cli === cli ? seat.model : modelsOf(cli)[0] || '', effort: effortFor(cli, seat && seat.cli === cli ? seat.effort : '') };
  }
  // Debug on case c of file, on a line of the list from (failures or flaky): opens the box under that list.
  function debugBtn(file, c, from) {
    const b = button(`Debug ${c}`, 'btn-quiet tests-act', 'debug-case', `Debug the case ${c} of ${file}`, () => {
      S.debugAsk = { repo: S.d.repo, file, case: c, from, rows: [newRow()] };
      draw();
    });
    b.dataset.case = c;
    if (!installed().length) { b.disabled = true; b.title = 'The build machine has no CLI for a debugger.'; }
    return b;
  }
  function pick(act, label, opts, value, fn) {
    const s = S.ctx.h('select', 'field board-select');
    opts.forEach((x) => { const o = S.ctx.h('option', null, x); o.value = x; o.selected = x === value; s.append(o); });
    s.dataset.act = act; s.setAttribute('aria-label', label);
    s.addEventListener('change', () => fn(s.value));
    return s;
  }
  // The "Debug a case" box of file under the list from, when it is the one open; null else.
  function debugBox(file, from) {
    const a = S.debugAsk, h = S.ctx.h;
    if (!a || a.repo !== S.d.repo || a.file !== file || a.from !== from) return null;
    const el = h('div', 'tests-box tests-debug-ask'), head = h('div', 'tests-box-head');
    head.append(h('span', 'board-label', 'Debug a case'), h('code', null, a.case), h('span', 'board-from', file));
    el.append(head);
    a.rows.forEach((r, i) => {
      const line = h('div', 'tests-box-btns tests-debug-row'), n = `Debugger ${i + 1}`, ms = modelsOf(r.cli);
      line.dataset.row = String(i);
      line.append(h('span', 'board-label', n), pick('debug-cli', `${n}: CLI`, installed(), r.cli, (x) => { Object.assign(r, { cli: x, model: modelsOf(x)[0] || '', effort: effortFor(x, r.effort) }); draw(); }),
        // A model the CLI does not list (a Tests model typed in) shows as typed, never as the list's first.
        ms.includes(r.model) ? pick('debug-model', `${n}: model`, ms, r.model, (x) => { r.model = x; })
          : field('debug-model', `${n}: model, not listed`, r.model, (x) => { r.model = x; }, { placeholder: `a ${r.cli} model`, max: 192 }),
        pick('debug-effort', `${n}: effort`, effortsOf(r.cli), r.effort, (x) => { r.effort = x; }));
      if (a.rows.length > 1) line.append(button('Remove', 'btn-quiet', 'debug-remove', `Remove ${n}`, () => { a.rows.splice(i, 1); draw(); }));
      el.append(line);
    });
    // Under the rows, what limits them: the engine's limits (the snapshot's), each line only with its numbers on record.
    const L = limits(), max = num(L.max), secs = num(L.limit), places = num(L.places);
    if (max) el.append(h('p', 'board-from tests-debug-note', `${S.ctx.cap(COUNT[max] || String(max))} ${max === 1 ? 'debugger' : 'debuggers'} at most. The lists are the models and efforts the Tests seat offers.`));
    if (secs && places) el.append(h('p', 'board-from tests-debug-note', `${Math.ceil(secs / 60)} min at most each. They take the ${places} test-action places, so a Judge or Run waits until they end.`));
    const btns = h('div', 'tests-box-btns'), n = a.rows.length, start = `Start ${n} ${n === 1 ? 'debugger' : 'debuggers'}`;
    if (n < debugMax()) btns.append(button('Add a debugger', 'btn-quiet', 'debug-add', `Add a debugger, up to ${debugMax()}`, () => { a.rows.push(newRow()); draw(); }));
    const startBtn = button(start, 'btn-primary', 'debug-start', `${start} on ${a.case}`, debugStart);
    startBtn.dataset.focus = `debug-start:${S.d.repo}:${a.file}:${a.case}`;
    btns.append(startBtn,
      button('Cancel', 'btn-quiet', 'debug-cancel', 'Close Debug a case: start nothing', () => { S.debugAsk = null; draw(); }));
    el.append(btns);
    return el;
  }
  // Start: one testaction debug with each row; the round started (the first id the engine prints) is the one shown.
  function debugStart() {
    const a = S.debugAsk;
    if (!a) return;
    if (a.rows.some((r) => !r.cli || !MODEL.test(r.model.trim()) || !r.effort)) { say('Pick a CLI, a model and an effort for each debugger.'); return; }
    if (S.busy) { say(WAIT); return; }
    const args = ['debug', a.file, a.case].concat(a.rows.map((r) => `${r.cli}:${r.model.trim()}:${r.effort}`));
    send('testaction', args, () => `Started: Debug ${a.case}, ${a.file}, with ${a.rows.length} debugger${a.rows.length === 1 ? '' : 's'}.`, (text) => {
      const id = String(text).split('\n').map((x) => x.trim()).find((x) => ID.test(x));
      if (id) S.debugPick.set(`${a.repo}|${a.file}`, id);
      S.debugAsk = null;
    });
  }

  // ---- the Debug run box ----
  // The file's rounds, newest first: {round, case, start, items (its debuggers, first asked first)}.
  function rounds(file) {
    const m = new Map();
    actions().filter((a) => a.action === 'debug' && a.file === file && typeof a.round === 'string' && ID.test(a.round)).forEach((a) => {
      if (!m.has(a.round)) m.set(a.round, []);
      m.get(a.round).push(a);
    });
    return Array.from(m, ([round, items]) => {
      items.sort((x, y) => (num(x.asked) || 0) - (num(y.asked) || 0));
      return { round, case: String(items[0].case || ''), start: items.map((x) => x.start).filter(Boolean).sort()[0] || null, items };
    }).sort((x, y) => (Date.parse(y.start) || 0) - (Date.parse(x.start) || 0));
  }
  // GET debug of round r, read again when one of its debuggers changes state (its report and diff are then final), and
  // at a draw once the last read is READ_AGAIN old: main moves with no change in the round, and its compare with it.
  // A snapshot that changes nothing of the Tests panel draws nothing, so while Tests is on the page and the round's
  // box is drawn, one timer waits the remaining time until READ_AGAIN; off the page it stops without re-arming, and
  // switching back to Tests draws and reads again (or re-arms for the remaining time).
  const READ_AGAIN = 60000;
  const onPage = () => !!S.el && S.el.isConnected;
  function readDebug(r) {
    const repo = S.d.repo, key = `${repo}|${r.round}`, was = S.debugReads.get(key), stamp = r.items.map((a) => `${a.id}:${a.state}`).join('|');
    if (typeof repo !== 'string' || !onPage()) return;
    const left = was ? READ_AGAIN - (Date.now() - was.at) : 0;
    if (was && (was.busy || (was.stamp === stamp && left > 0))) {
      if (!was.busy && was.stamp === stamp && left > 0) drawLater(key, was, left);
      return;
    }
    const o = { stamp, at: Date.now(), busy: true, armed: false, data: was ? was.data : null, error: null };
    S.debugReads.set(key, o);
    window.fetch(`debug?repo=${encodeURIComponent(repo)}&round=${encodeURIComponent(r.round)}`)
      .then((x) => (x.ok ? x.json() : x.text().then((t) => Promise.reject(new Error(String(t).trim() || `the server answered ${x.status}`)))))
      .then((x) => { if (obj(x) && Array.isArray(x.debuggers)) o.data = x; else o.error = 'the answer did not read'; }, (e) => { o.error = e && e.message ? e.message : 'no answer'; })
      .then(() => { o.busy = false; if (S.debugReads.get(key) === o && onPage()) draw(); });
  }
  // One draw wait ms after read o of key, while o is the round's last read and Tests is on the page; off the page it stops.
  function drawLater(key, o, wait = READ_AGAIN) {
    if (o.armed) return;
    o.armed = true;
    setTimeout(() => { o.armed = false; if (S.debugReads.get(key) === o && onPage()) draw(); }, wait);
  }
  // A report's parts by heading: {Cause: text, ...}, the text after its heading's line (and on it) to the next heading.
  function parse(text) {
    const out = {};
    let cur = null;
    String(text || '').replace(/\r\n?/g, '\n').split('\n').forEach((l) => {
      const m = l.match(HEAD);
      if (m && !(m[1] in out)) { cur = m[1]; out[cur] = m[2] ? [m[2]] : []; } else if (cur) out[cur].push(l);
    });
    return Object.fromEntries(Object.entries(out).map(([k, v]) => [k, v.join('\n').trim()]));
  }
  // The server takes a body of printable lines: a tab is spaces, another control character goes.
  // eslint-disable-next-line no-control-regex
  const clean = (s) => String(s).replace(/\t/g, '    ').replace(/[\u0000-\u0008\u000b-\u001f\u007f]/g, '');
  // A part of the body at most n characters long, cut with a mark.
  const cutTo = (s, n) => (s.length <= n ? s : `${s.slice(0, Math.max(0, n - 11))} [cut here]`);
  // File this fix: the report's Cause, Evidence, Fault and Runs and the diff, whole when the body holds them all; else
  // each part cut to its share of the body (a long Evidence never pushes out the parts after it), then as much of the
  // diff as the body holds. The "## Done when" section the engine's GitHub write asks of every issue (issueform.sh)
  // comes first, ended by a heading: a fence the cut parts leave open after it hides no part of it, and no bullet of
  // the report is read as an item of it (donewhen.sh).
  function fileFix(r, a, rep, diff) {
    const title = `Fix ${r.case} in ${a.file}`.slice(0, TITLE_MAX).trim(), d = clean(diff || '(no diff)'), fence = (s) => `\`\`\`diff\n${s}\n\`\`\``;
    const headOf = (part) => clean([`A debug run of the case "${r.case}" of ${a.file} (${a.cli} · ${a.model} · ${a.effort}) found this.`, '',
      '## Done when', `- The case ${r.case} fails no more for the cause below, and a test forces that cause.`, '', '## The debug report', '',
      'Cause:', part('Cause', 0.2), '', 'Evidence:', part('Evidence', 0.35), '', `Fault: ${part('Fault', 0.05)}`, '', `Runs: ${part('Runs', 0.05)}`, '', 'Fix:', ''].join('\n'));
    const whole = headOf((k) => clean(rep[k] || '')) + fence(d);
    const head = headOf((k, share) => cutTo(clean(rep[k] || ''), Math.floor(BODY_MAX * share)));
    const cut = '\n[the diff is cut here]', room = BODY_MAX - head.length - fence('').length;
    const shown = d.length <= room ? d : d.slice(0, Math.max(0, room - cut.length)) + cut;
    const body = whole.length <= BODY_MAX ? whole : `${head}${fence(shown)}`.slice(0, BODY_MAX);
    // came: a 200 whose text was lost, so the issue was filed: File this fix turns off too, or a click files it again.
    send('test-issue', [a.file, title, body], (t) => `Filed: ${title}. ${t}`, (t) => { S.debugFiled.set(a.id, t); }, (no, lost, came) => { if (came) S.debugFiled.set(a.id, CAME); });
  }
  // Stop all: a stop for each running or queued debugger of the round, one after the other.
  function stopAll(xs) {
    const [a, ...rest] = xs;
    if (!a) return;
    send('testaction', ['stop', a.id], (t) => `Stop sent: Debug a case, ${a.file}. ${t}`, () => { S.stopping.add(a.id); stopAll(rest); });
  }
  const wrap = (tag, cls, ...kids) => { const x = S.ctx.h(tag, cls); x.append(...kids); return x; };
  // One debugger's column: d is its part of GET debug (null before it came).
  function column(r, a, d) {
    const h = S.ctx.h, chip = S.ctx.chip, el = h('div', 'tests-box tests-debug-col');
    // While it runs, its text as the snapshot brings it; ended, its whole report as GET debug read it then.
    const text = !live(a) && d && typeof d.text === 'string' ? d.text : typeof a.text === 'string' ? a.text : '', rep = parse(text);
    el.dataset.id = a.id;
    el.append(colChips(a, rep));
    // Running: the time it has run of its limit (its record's, TADEBUGLIMIT), and a bar of that share (progress caps it).
    if (a.state === 'running') el.append(wrap('div', 'tests-box-btns', progress(`Debugging: ${r.case}`, used(a), limitOf(a)), h('span', 'board-from', `running ${mmss(used(a))} of ${mmss(limitOf(a))}`)));
    if (live(a) && !Object.keys(rep).length) el.append(h('p', 'board-from tests-debug-none', 'No report yet. The report shows here when the debugger ends.'));
    if (rep.Cause) el.append(h('p', 'board-head', 'Cause'), S.ctx.md(rep.Cause));
    el.append(...colEvidence(a, d, rep));
    if (!live(a)) HEADS.filter((k) => !(k in rep)).forEach((k) => el.append(wrap('p', 'tests-debug-gap', chip(`the report has no ${k}`, 'warn'))));
    if (!live(a)) el.append(...colFix(a, d));
    const full = !live(a) && S.debugFull.has(a.id);
    if (full) el.append(S.ctx.md(text || 'No report.'), h('pre', 'tests-box-text', d && typeof d.diff === 'string' ? d.diff : 'No diff.'));
    el.append(colButtons(r, a, d, rep, full));
    return el;
  }
  // Its CLI, model and effort, its state, and its report's Fault and Runs, as chips: "fault in the test" (or engine),
  // "fix: <n> of <m> passed" (the runs after its fix) and "before: <n> of <m> failed".
  function colChips(a, rep) {
    const chip = S.ctx.chip, [st, tone] = STATE[a.state] || [String(a.state), 'quiet'];
    const fault = (rep.Fault || '').match(/\b(test|engine)\b/i), before = (rep.Runs || '').match(/before:\s*([0-9]+) of ([0-9]+) failed/i), after = (rep.Runs || '').match(/after:\s*([0-9]+) of ([0-9]+) passed/i);
    return wrap('div', 'tests-box-head', chip(`${a.cli} · ${a.model} · ${a.effort}`, 'info'), chip(st, tone),
      ...(fault ? [chip(`fault in the ${fault[1].toLowerCase()}`, 'warn')] : []),
      ...(after ? [chip(`fix: ${after[1]} of ${after[2]} passed`, after[1] === after[2] ? 'ok' : 'bad')] : []),
      ...(before ? [chip(`before: ${before[1]} of ${before[2]} failed`, 'quiet')] : []));
  }
  // Show the fix: a toggle that opens its diff (GET debug's, as Full report reads it) in place, named by its lines and
  // files (each "diff --git" header a file); none while the diff is not read or is empty.
  function colFix(a, d) {
    const diff = d && typeof d.diff === 'string' ? d.diff.replace(/\n+$/, '') : '';
    if (!diff.trim()) return [];
    const n = diff.split('\n').length, k = (diff.match(/^diff --git /gm) || []).length, open = S.debugFix.has(a.id);
    const what = `${plural(n, 'line', 'lines')}${k ? `, ${plural(k, 'file', 'files')}` : ''}`;
    const b = button(`${open ? '▾' : '▸'} Show the fix (${what})`, 'btn-quiet', 'debug-fix', `Show the fix (${what}) of ${a.cli} · ${a.model}`, () => { if (open) S.debugFix.delete(a.id); else S.debugFix.add(a.id); draw(); });
    b.setAttribute('aria-expanded', String(open));
    return open ? [b, S.ctx.h('pre', 'tests-box-text tests-debug-fix', diff)] : [b];
  }
  // Its Evidence lines as the server compared them (GET debug), each with "matches main" or "changed on main" and the
  // line of the report that cites it, as written (its list mark left out); before that answer, the report's Evidence
  // part as written.
  function colEvidence(a, d, rep) {
    const h = S.ctx.h, ev = d ? list(d.evidence).filter((x) => obj(x) && typeof x.path === 'string') : [];
    if (!ev.length) return rep.Evidence ? [h('p', 'board-head', 'Evidence'), S.ctx.md(rep.Evidence)] : [];
    const ul = h('ul', 'tests-runs tests-debug-evidence'), lines = String(rep.Evidence || '').split('\n'), taken = new Set();
    ul.setAttribute('aria-label', `Evidence of ${a.cli} · ${a.model}`);
    ev.forEach((x) => {
      const [w, t] = AT[x.at] || ["not in the run's commit", 'quiet'], at = `${x.path}:${x.line}`;
      // The report's line that cites path:line, not path:line<more digits>; each line once, in the report's order.
      const i = lines.findIndex((l, k) => !taken.has(k) && l.split(at).slice(1).some((rest) => !/^[0-9]/.test(rest)));
      if (i >= 0) taken.add(i);
      const said = i >= 0 ? lines[i].replace(/^\s*(?:[-*]|\d{1,4}[.)])\s+/, '').trim() : '';
      ul.append(wrap('li', 'tests-debug-ev', S.ctx.chip(w, t), ' ', said ? S.ctx.md(said) : h('code', null, at)));
    });
    return [h('p', 'board-head', 'Evidence'), ul];
  }
  // Stop while it runs or waits; ended, Full report and, done, File this fix (once GET debug gave its diff).
  function colButtons(r, a, d, rep, full) {
    const btns = S.ctx.h('div', 'tests-box-btns');
    if (live(a)) {
      const stop = button(S.stopping.has(a.id) ? 'Stopping…' : 'Stop', 'btn-quiet', 'debug-stop', `Stop the debugger ${a.cli} · ${a.model}`,
        () => send('testaction', ['stop', a.id], (t) => `Stop sent: Debug a case, ${a.file}. ${t}`, () => S.stopping.add(a.id)));
      stop.dataset.focus = `debug-stop:${S.d.repo}:${a.id}`;
      btns.append(stop);
      return btns;
    }
    btns.append(button(full ? 'Hide the report' : 'Full report', 'btn-quiet', 'debug-full', `The whole report of ${a.cli} · ${a.model}`, () => { if (full) S.debugFull.delete(a.id); else S.debugFull.add(a.id); draw(); }));
    if (a.state !== 'done') return btns;
    const filed = S.debugFiled.get(a.id), b = button(filed ? 'Filed' : 'File this fix', 'btn-primary', 'debug-file', `File this fix: Fix ${r.case} in ${a.file}`, () => fileFix(r, a, rep, d && d.diff));
    b.dataset.focus = `debug-file:${S.d.repo}:${a.id}`;
    if (filed || !d) { b.disabled = true; b.title = filed ? `Filed: ${filed}` : 'Reading the diff of this debugger from the build machine…'; }
    btns.append(b);
    return btns;
  }
  // The file's Debug run box: null when it has no debug run on record.
  function debugRun(f) {
    const rs = rounds(f.file), h = S.ctx.h;
    if (!rs.length) return null;
    const picked = S.debugPick.get(`${S.d.repo}|${f.file}`), r = rs.find((x) => x.round === picked) || rs[0];
    readDebug(r);
    const read = S.debugReads.get(`${S.d.repo}|${r.round}`) || {}, d = obj(read.data), el = h('div', 'tests-box tests-debug-run'), head = h('div', 'tests-box-head');
    el.dataset.round = r.round;
    head.append(h('span', 'board-label', 'Debug run'), h('code', null, r.case), h('span', 'board-from', S.ctx.when(r.start)));
    const going = r.items.filter((a) => live(a) && ID.test(a.id));
    if (going.length > 1) {
      const stopAllBtn = button('Stop all', 'btn-quiet', 'debug-stop-all', `Stop all the debuggers of ${r.case}`, () => stopAll(going));
      stopAllBtn.dataset.focus = `debug-stop-all:${S.d.repo}:${r.round}`;
      head.append(stopAllBtn);
    }
    el.append(head);
    const moved = d ? num(d.moved) : null;
    if (moved) el.append(wrap('p', 'tests-debug-moved', S.ctx.chip(`Main moved ${moved} commit${moved === 1 ? '' : 's'} since this run`, 'warn')));
    if (read.error) el.append(h('p', 'board-from', `The reports could not be checked against main: ${read.error}`));
    const cols = h('div', 'tests-debug-cols');
    r.items.forEach((a) => cols.append(column(r, a, d ? list(d.debuggers).find((x) => obj(x) && x.id === a.id) || null : null)));
    el.append(cols);
    if (r.items.some((a) => a.state === 'done')) el.append(h('p', 'board-from tests-debug-note', 'File this fix files a held issue with the fix and its evidence.'));
    if (rs.length > 1) {
      const ul = h('ul', 'tests-runs tests-debug-rounds');
      ul.setAttribute('aria-label', `Debug runs of ${f.file}, newest first`);
      rs.forEach((x) => {
        const li = h('li', 'tests-debug-round');
        li.dataset.item = `${x.case}|${x.round}`;  // its key (tests-rows.js PLACE): a newer run comes above it
        li.append(button(`${x.case} · ${S.ctx.when(x.start)}`, 'btn-quiet', 'debug-round', `Show the debug run of ${x.case}`, () => { S.debugPick.set(`${S.d.repo}|${f.file}`, x.round); draw(); }));
        if (x.round === r.round) li.append(' ', S.ctx.chip('Shown', 'quiet'));
        ul.append(li);
      });
      el.append(h('p', 'board-head', 'Earlier debug runs'), ul);
    }
    return el;
  }

  window.DASH_APP.part('tests-debug', function (shared) {
    ({ S, list, obj, num, button, field, say, send, CAME, progress, live, used, limitOf, mmss, actions, ta, tmodel, MODEL,
      ID, TITLE_MAX, BODY_MAX, WAIT, plural, draw } = shared);
    Object.assign(S, { debugAsk: null, debugPick: new Map(), debugReads: new Map(), debugFull: new Set(), debugFix: new Set(), debugFiled: new Map() });
    // the lists, the Commit patterns box's too; readDebug for its test (dashboard-logic.tests-debug.test.mjs)
    return { COUNT, debugBtn, debugBox, debugRun, modelsOf, effortsOf, effortFor, readDebug };
  });
})();

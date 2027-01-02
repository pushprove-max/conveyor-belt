// SPDX-License-Identifier: Apache-2.0
// The Tests panel's Suite speed box (#2067), beside the Test map part. Part of panels/tests.js, which asks for it by
// name (DASH_APP.use) and gives it what it uses; boot.js loads it before the panels.
// The box shows the newest full-suite run timed start to end (the snapshot's tests.suiteNow.run: its wall and CPU
// seconds and its files, and how long it waited for card test runs: yieldLine), the CPU budget of the Target (min) typed (the machine's cores now, tests.suiteNow.cores, x
// the minutes x 60, as conveyor/tools/suiteaudit.py counts it), and the tmpfs, worker pool and manifest cache chips
// (the accelerators now, tests.suiteNow.accelerators, so a setting applied shows at once), the last 20 whole-suite
// run sparklines (tests.suiteNow.trend) with the comparison against the previous full run (tests.suiteNow.comparison:
// transition counts, skip/todo reporting coverage and a folded list of file changes and top 5 slower files), and a
// list of the top 5 tracked test files by recorded card-test CPU over the last 7 days
// (tests.suiteNow.weeklyCardCost). Plan suite speed sends POST control {action: suite-plan, args:
// [--target, <min>]} (`conveyor.sh testaction suite-plan`); with no Tests model it is disabled and says so. While a plan
// runs, the box shows a bar of its time used, Show output, Stop (suite-plan [stop, <id>]) and Copy. The newest
// plan that ended done (tests.suitePlan) opens in a drawer: a checkbox for each TOGGLE line with Apply N settings
// (suite-plan-apply [<id>, <setting>...]: the values are the plan's), and its cards by wave, each with a checkbox, the
// CPU seconds it saves and a fold to edit its title and text, with File N selected cards (suite-plan-file [<id>,
// --cards <n>,..., --edit <n> <title> <text>...]: an edit only for a card whose title or text was changed). A box
// ticked or a text typed sends nothing: only those two buttons change a setting or file a card. Once each filed card
// landed (the plan's landed), it shows the newest timed full-suite run at the plan's start (the plan's before)
// against the newest one of a commit that holds the cards (the plan's after); until that run, it says it waits for one.
(function () {
  'use strict';
  let S, num, list, obj, one, tests, button, say, send, actNow, copy, actions, live, tmodel,
    clockTook, field, plural, NO_SEAT, TITLE_MAX, WAIT, draw, goto, fileEl, NAME;
  const TARGET = '10';  // the target's minutes until one is typed: suiteaudit.py's default (--target)
  const MINUTES = /^[1-9][0-9]{0,3}$/, MINUTES_MAX = 1440;  // a target, as dashboard_server.py's suite_plan_ok and lib/suiteplan.sh take it
  const FILE_MAX = 4 * 8192;  // the most a filing's texts may be, as dashboard_server.py's SUITE_FILE_BODY
  // The accelerators the box shows, by the name the plan's facts give each: [name, words].
  const CHIPS = [['testTmpfs', 'tmpfs'], ['test.poolCommand', 'Worker pool'], ['test.cache', 'Manifest cache']];
  const now = () => obj(tests() && tests().suiteNow);
  const suite = () => obj(now() && now().run);
  const trendRows = () => (now() && Array.isArray(now().trend) ? now().trend.filter(obj) : null);
  const comparison = () => obj(now() && now().comparison);
  const weekly = () => obj(now() && now().weeklyCardCost);
  const cnt = (v) => (num(v) !== null && v >= 0 ? Math.floor(v) : null);
  const cntText = (v) => { const n = cnt(v); return n === null ? '—' : String(n); };
  const yieldedSec = (r) => { const y = num(r && r.yieldSec); return y !== null && y > 0 ? y : null; };
  const BUCKETS = [
    ['startedFailing', 'Started failing'],
    ['passedAgain', 'Passed again'],
    ['added', 'Newly present'],
    ['absent', 'Absent'],
  ];
  const plan = () => { const p = obj(tests() && tests().suitePlan); return p && typeof p.id === 'string' ? p : null; };
  const cardsOf = (p) => list(p.cards).filter((c) => obj(c) && num(c.n) !== null && typeof c.title === 'string' && typeof c.body === 'string');
  const togglesOf = (p) => list(p.toggles).filter((t) => obj(t) && typeof t.setting === 'string');
  const filedOf = (p, n) => { const f = obj(p.filed); return f && typeof f[String(n)] === 'string' ? f[String(n)] : null; };
  // The choices made in the drawer of plan p: the settings and cards checked (all but the cards filed, at first), the
  // cards whose editor is open and the texts typed, kept until another plan is the newest.
  function picks(p) {
    if (!S.spPick || S.spPick.id !== p.id) {
      S.spPick = { id: p.id, toggles: new Set(togglesOf(p).map((t) => t.setting)),
        cards: new Set(cardsOf(p).filter((c) => !filedOf(p, c.n)).map((c) => c.n)), edits: new Map() };
    }
    return S.spPick;
  }
  const running = () => actions().find((a) => a.action === 'suite-plan' && live(a)) || null;

  // The newest whole-suite run: its label over a row of measures, Wall time, CPU, Files and Ended (the last two only
  // when the run has them).
  function runLine() {
    const s = suite(), h = S.ctx.h, T = S.ctx.text;
    if (!s || (num(s.wall) === null && num(s.cpu) === null)) return h('p', 'tests-fact tests-speed-run', 'No full-suite run timed yet.');
    const el = h('div', 'tests-fact tests-speed-run'), row = h('p', 'fact-row');
    row.append(T.measure('Wall time', clockTook(s.wall)), T.measure('CPU', `${one(s.cpu)} s`));
    if (num(s.files) !== null) row.append(T.measure('Files', String(s.files)));
    if (typeof s.time === 'string') row.append(T.measure('Ended', S.ctx.when(s.time)));
    el.append(h('p', 'board-label', 'Latest full-suite run'), row);
    return el;
  }
  // How long that run waited for card test runs (its yieldSec: a Board full run's), as the Board's Control part says it
  // (DASH_APP.yieldNote, parts/board-push.js). null when it did not wait, or has no such field (a release's run).
  function yieldLine() {
    const s = suite(), p = s && window.DASH_APP.yieldNote ? window.DASH_APP.yieldNote(s, S.ctx) : null;
    if (p) p.classList.add('tests-fact');
    return p;
  }
  // Target (min), typed and kept here, and the CPU budget it gives with the machine's cores now.
  function targetRow() {
    const h = S.ctx.h, row = h('div', 'tests-act-row tests-speed-target'), n = now(), cores = n && num(n.cores) > 0 ? num(n.cores) : null;
    const input = h('input', 'field rules-field tests-field rules-load');
    input.type = 'number'; input.min = '1'; input.max = String(MINUTES_MAX); input.step = '1';
    input.value = S.spTarget; input.dataset.act = 'suite-target'; input.setAttribute('aria-label', 'Target (min)');
    const budget = h('span', 'board-from tests-speed-budget');
    const said = () => {
      const m = S.spTarget.trim();
      budget.textContent = !MINUTES.test(m) || Number(m) > MINUTES_MAX ? `The target is a whole number of minutes from 1 to ${MINUTES_MAX}.`
        : cores === null ? 'CPU budget: not known: the cores of this machine could not be read.'
          : `CPU budget: ${Math.round(cores * Number(m) * 60)} CPU s (${plural(cores, 'core', 'cores')} × ${m} min).`;
    };
    input.addEventListener('input', () => { S.spTarget = input.value; said(); });
    said();
    row.append(h('span', 'board-label', 'Target (min)'), input, budget);
    return row;
  }
  // The accelerators' chips, as this machine has them now; "not known" for one that could not be read.
  function chipsRow() {
    const h = S.ctx.h, row = h('p', 'tests-act-row tests-speed-chips'), acc = obj(now() && now().accelerators);
    CHIPS.forEach(([k, words]) => {
      const a = acc && obj(acc[k]), on = a && typeof a.on === 'boolean' ? a.on : null;
      const c = S.ctx.chip(`${words}: ${on === null ? 'not known' : on ? 'on' : 'off'}`, on ? 'ok' : 'quiet');
      c.dataset.item = k;
      c.title = on === null ? `${k} could not be read on this machine.` : `${k} now: ${JSON.stringify(a.value ?? null)}`;
      row.append(c);
    });
    return row;
  }
  // A plan that runs or waits: a bar of its time used, Show output, Stop and Copy.
  function runBox(a) {
    const h = S.ctx.h, el = h('div', 'tests-box tests-speed-live'), head = h('div', 'tests-box-head'), btns = h('div', 'tests-box-btns');
    const text = S.texts.get(a.id) || '';
    el.dataset.id = a.id;
    head.append(h('span', 'board-label', NAME));
    head.append(...actNow(a, false));
    const out = a.hasText && !text ? S.showOutput(a) : h('pre', 'tests-out', text || 'Started. No output yet.');
    out.setAttribute('aria-live', 'polite');
    const stop = button(S.stopping.has(a.id) ? 'Stopping…' : 'Stop', 'btn-quiet', 'suite-stop', `Stop: ${NAME}`,
      () => send('suite-plan', ['stop', a.id], (t) => `Stop sent: ${NAME}. ${t}`, () => S.stopping.add(a.id)));
    stop.dataset.focus = `suite-stop:${S.d.repo}:${a.id}`;
    btns.append(stop);
    if (text) btns.append(button('Copy', 'btn-quiet', 'suite-copy', `Copy the text: ${NAME}`, () => copy(text)));
    el.append(head, out, btns);
    return el;
  }
  // Plan suite speed, or why it cannot start.
  function planRow() {
    const h = S.ctx.h, row = h('div', 'tests-act-row'), seat = !!tmodel();
    const b = button('Plan suite speed', 'btn-primary', 'suite-plan', 'Plan suite speedup', () => {
      const m = S.spTarget.trim();
      if (!MINUTES.test(m) || Number(m) > MINUTES_MAX) { say(`Not started: the target is a whole number of minutes from 1 to ${MINUTES_MAX}.`); return; }
      send('suite-plan', ['--target', m], (t) => `Started: ${NAME}, target ${m} min. ${t.replace(/^conveyor: /, '')}`.trim());
    });
    b.dataset.focus = `suite-plan:${S.d.repo}`;
    b.disabled = !seat;
    window.DASH_APP.update.adminOnly(b);
    row.append(b, h('span', 'board-from', seat ? 'A session on the Tests model reads the suite and plans settings and cards. It changes nothing.' : NO_SEAT));
    return row;
  }

  // ---- the drawer of the newest plan that ended done ----
  function toggleList(p, pk) {
    const h = S.ctx.h, el = h('div', 'tests-speed-toggles'), ts = togglesOf(p);
    el.append(h('h4', 'board-head', 'Settings to switch'));
    if (!ts.length) { el.append(h('p', 'board-from', 'The plan names no setting to switch.')); return el; }
    const ul = h('ul', 'tests-list');
    ts.forEach((t) => {
      const li = h('li', 'tests-speed-toggle'), box = h('input');
      li.dataset.item = `toggle:${t.setting}`;
      box.type = 'checkbox'; box.checked = pk.toggles.has(t.setting); box.dataset.act = 'suite-toggle';
      box.setAttribute('aria-label', `Apply ${t.setting}`);
      box.addEventListener('change', () => { if (box.checked) pk.toggles.add(t.setting); else pk.toggles.delete(t.setting); draw(); });
      const why = S.ctx.h('span', 'tests-speed-why');
      S.ctx.text.fill(why, `\`${t.setting}\` to \`${String(t.value)}\`: ${typeof t.reason === 'string' ? t.reason : ''}`, null, new Set(), 'notes');
      li.append(box, ' ', why);
      ul.append(li);
    });
    const sel = ts.filter((t) => pk.toggles.has(t.setting)).map((t) => t.setting);
    const applyKey = `tests:${S.d.repo}:suite-apply:${p.id}`, applyFocus = `suite-apply:${S.d.repo}:${p.id}`;
    const af = window.ACT_FEEDBACK;
    const apply = button(`Apply ${sel.length} ${sel.length === 1 ? 'setting' : 'settings'}`, 'btn-primary af-one', 'suite-apply', `Apply the ${sel.length} settings checked`,
      () => send('suite-plan-apply', [p.id, ...sel], (t) => `Applied: ${t.replace(/\n/g, ' ')}`, null, null, false, S.d.repo,
        { key: applyKey, focus: applyFocus, running: 'Applying', done: `${sel.length} ${sel.length === 1 ? 'setting' : 'settings'} applied` }));
    apply.dataset.focus = applyFocus;
    apply.disabled = !sel.length && !af?.isActive(applyKey);
    window.DASH_APP.update.adminOnly(apply);
    af?.apply(apply, applyKey);
    el.append(ul, apply);
    return el;
  }
  function editOf(c, pk) {
    const e = pk.edits.get(c.n);
    return e && (e.title !== c.title || e.body !== c.body) ? e : null;
  }
  // A card's editor (a fold): its title and its text, as typed here, else the plan's. o: the box's class (its cards are
  // .<cls>-card), the act of its fields and the most its text may be; the Commit patterns box's cards use it too
  // (parts/tests-patterns.js).
  function editor(c, pk, o = { cls: 'tests-speed', act: 'suite-card', max: FILE_MAX }, host = null) {
    const st = host?.S || S, fld = host?.field || field, tMax = host?.TITLE_MAX || TITLE_MAX;
    const h = st.ctx.h, d = h('details', `${o.cls}-edit`), was = st.el && st.el.querySelector(`.${o.cls}-card[data-item="card:${c.n}"] .${o.cls}-edit`);
    d.open = !!(was && was.open);
    const change = (key, value) => {
      const edit = pk.edits.get(c.n) || { title: c.title, body: c.body };
      edit[key] = value;
      pk.edits.set(c.n, edit);
      o.onEdit?.();
    };
    const cur = pk.edits.get(c.n) || c;
    d.append(h('summary', null, o.label || 'Edit the title and text'),
      fld(`${o.act}-title`, `Title of card ${c.n}`, cur.title, (v) => change('title', v), { max: tMax }),
      fld(`${o.act}-body`, `Text of card ${c.n}`, cur.body, (v) => change('body', v), { area: true, max: o.max }));
    return d;
  }
  // Read repo's Tests part from the live snapshot (works off-tab and after project switches), matching rules-spine.js.
  function testsOfRepo(repo) {
    const t = window.DASH_APP?.partData?.('tests');
    if (!t || typeof t !== 'object') return null;
    const o = t.others && typeof t.others === 'object' ? t.others : {};
    const v = t.repo === repo ? t : Object.prototype.hasOwnProperty.call(o, repo) ? o[repo] : null;
    return v && v.tests && typeof v.tests === 'object' ? v.tests : null;
  }
  const liveFiled = (repo, id, n) => {
    const rec = obj(testsOfRepo(repo)?.suitePlan);
    return rec && rec.id === id ? filedOf(rec, n) : null;
  };
  const parseRefs = (text) => {
    const refs = {};
    for (const line of String(text || '').split('\n')) {
      const m = /^Card\s+(\d+)(?:,\s*wave\s+\d+)?:\s*(.+)$/.exec(line.trim());
      if (!m) continue;
      const tail = m[2].trim();
      const previous = /^filed before as (\S+)$/.exec(tail);
      const issue = /\/issues\/(\d+)\b/.exec(tail);
      const card = /^card\s+(\S+)\s+queued\b/i.exec(tail);
      if (previous) refs[m[1]] = { ref: previous[1] };
      else if (issue) refs[m[1]] = { ref: `#${issue[1]}`, url: tail };
      else if (card) refs[m[1]] = { ref: card[1] };
      else if (/^#\d+$/.test(tail)) refs[m[1]] = { ref: tail };
    }
    return refs;
  };
  function cardList(p, pk) {
    const h = S.ctx.h, el = h('div', 'tests-speed-cards'), cs = cardsOf(p);
    el.append(h('h4', 'board-head', 'Cards'));
    if (!cs.length) { el.append(h('p', 'board-from', 'The plan has no card.')); return el; }
    const af = window.ACT_FEEDBACK, repoUrl = S.ctx.text.repoOf({ repoUrl: S.d.repoUrl });
    const fbKey = `tests:${S.d.repo}:suite-plan-file:${p.id}`, focus = `suite-file:${S.d.repo}:${p.id}`;
    const reloading = Boolean(!af?.isActive(fbKey) && af?.rules?.hasReloadFiling(cs.map((c) => c.n), (n) => filedOf(p, n)));
    const ids = cs.filter((c) => !filedOf(p, c.n)).map((c) => c.n);
    pk.cards = new Set(ids.filter((id) => pk.cards.has(id)));
    el.append(window.DASH_APP.use('verify-ui', S.ctx).selToolbarEl(ids, pk.cards, (next) => {
      pk.cards = next;
      draw();
    }));
    [...new Set(cs.map((c) => num(c.wave)))].sort((a, b) => (a ?? Infinity) - (b ?? Infinity)).forEach((w) => {
      const ul = h('ul', 'tests-list af-list tests-speed-wave');
      ul.dataset.item = `wave:${w}`;
      ul.append(h('li', 'board-label', w === null ? 'No wave' : `Wave ${w}`));
      cs.filter((c) => num(c.wave) === w).sort((a, b) => a.n - b.n).forEach((c) => {
        const li = h('li', 'tests-speed-card af-card'), label = h('label'), box = h('input'), filed = filedOf(p, c.n);
        li.dataset.item = `card:${c.n}`;
        box.type = 'checkbox'; box.dataset.act = 'suite-card'; box.setAttribute('aria-label', `File card ${c.n}`);
        box.checked = !filed && pk.cards.has(c.n); box.disabled = !!filed;
        box.addEventListener('change', () => { if (box.checked) pk.cards.add(c.n); else pk.cards.delete(c.n); draw(); });
        const title = h('span', 'tests-speed-title');
        S.ctx.text.fill(title, `${c.n}. ${(pk.edits.get(c.n) || c).title}`, null, new Set(), 'notes');
        label.append(box, title);
        const deps = list(c.depends).filter((x) => num(x) !== null);
        li.append(label, ' ', S.ctx.chip(`${num(c.saves) === null ? '—' : one(c.saves)} CPU s saved`, 'info'));
        const rowSlot = af?.rowState(li, fbKey, c.n, filed, repoUrl, reloading);
        if (rowSlot) li.append(' ', rowSlot);
        else if (filed) li.append(' ', S.ctx.chip(`Filed as ${filed}`, 'ok'));
        if (deps.length) li.append(h('span', 'board-from', ` Needs card ${deps.join(', ')}.`));
        if (!filed) li.append(editor(c, pk));
        ul.append(li);
      });
      el.append(ul);
    });
    const sel = cs.filter((c) => !filedOf(p, c.n) && pk.cards.has(c.n));
    const foot = h('div', 'af-foot');
    const file = button(`File ${sel.length} selected ${sel.length === 1 ? 'card' : 'cards'}`, 'btn-primary af-go', 'suite-file', `File the ${sel.length} cards selected`, () => fileCards(p, pk, sel, 'suite-plan-file', { allCards: cs }));
    file.dataset.focus = focus;
    file.disabled = !sel.length && !af?.isActive(fbKey);
    window.DASH_APP.update.adminOnly(file);
    foot.append(file);
    af?.apply(file, fbKey);
    el.append(foot);
    return el;
  }
  // File the cards selected: each one edited here goes with its title and text; one with a title of more than one line
  // or none, or with no text, is said and nothing is sent. Callers in other tabs pass opts.host, opts.readItem, opts.poll,
  // opts.onShow and opts.waves (parts/heals-patterns.js).
  function fileCards(p, pk, sel, action = 'suite-plan-file', opts = {}) {
    const host = opts.host || { S, say, send, draw, WAIT };
    const edits = new Map();
    for (const c of sel) {
      const e = editOf(c, pk);
      if (!e) continue;
      const t = e.title.trim(), b = e.body.trim();
      if (!t || /[\r\n]/.test(t)) { host.say(`Not filed: the title of card ${c.n} is one line, not empty.`); return; }
      if (!b) { host.say(`Not filed: the text of card ${c.n} is empty.`); return; }
      edits.set(c.n, ['--edit', String(c.n), t, b]);
    }
    const repo = host.S.d.repo, af = window.ACT_FEEDBACK, allCards = opts.allCards || sel;
    if (host.S.busy) { host.say(host.WAIT); return; }
    const fbKey = `tests:${repo}:${action}:${p.id}`;
    const focus = opts.focus || `suite-file:${repo}:${p.id}`;
    const itemKeys = sel.map((c) => String(c.n));
    const readItem = opts.readItem || ((k) => { const ref = liveFiled(repo, p.id, k); return ref ? { state: 'filed', ref } : null; });
    const poll = opts.poll || (() => window.CT_OVERLAYS?.refreshTests?.(repo));
    const ctrl = af ? af.start({
      key: fbKey, focus, repo, page: opts.page || 'Tests', dest: opts.dest || 'tests', sub: opts.sub || 'map',
      onShow: opts.onShow, retry: Boolean(opts.retry),
      running: 'Filing', done: (n) => `${n} ${n === 1 ? 'card' : 'cards'} filed`,
      items: itemKeys, itemNoun: ['card', 'cards'], hasRows: true,
      readItem, poll,
      onDraw: () => host.draw(),
      onRetry: (retryKeys) => {
        const nextSel = allCards.filter((c) => retryKeys.includes(String(c.n)));
        if (nextSel.length) fileCards(p, pk, nextSel, action, { ...opts, allCards, retry: true, focus });
      },
    }) : null;
    if (af && !ctrl) return;  // already running: ignore second press
    const waves = opts.waves ? opts.waves(sel) : [sel];
    const replies = [];
    let allRefs = {}, filedSoFar = 0;
    const filed = () => `Filed: ${replies.join(' ')}`;
    function file(i) {
      const cards = waves[i];
      const args = [p.id, '--cards', cards.map((c) => c.n).join(','), ...cards.flatMap((c) => edits.get(c.n) || [])];
      if (action === 'pattern-scan-file') args.push('--queue');
      host.send(action, args, filed, (t) => {
        const refs = parseRefs(t);
        allRefs = { ...allRefs, ...refs };
        filedSoFar += cards.length;
        replies.push(t.replace(/\n/g, ' '));
        ctrl?.progress({ completed: filedSoFar, refs });
        if (i + 1 < waves.length) file(i + 1);
        else ctrl?.ok({ count: itemKeys.length, refs: allRefs });
      }, (reason, lost) => {
        if (lost) {
          const lr = ctrl?.lost({ refs: allRefs });
          if (i) return { prefix: `${filed()} Request ${i + 1}: ` };
          return lr?.msg;
        }
        if (action === 'pattern-scan-file') {
          allRefs = { ...allRefs, ...parseRefs(reason) };
          const queueWarn = reason.includes('is filed, but could not be queued');
          ctrl?.fail({ reason, refs: allRefs, forceToast: queueWarn,
            taken: itemKeys.every(k => allRefs[k]), takenTitle: queueWarn ? 'Filed, not queued' : 'Filed' });
        } else ctrl?.fail({ reason, refs: allRefs });
        if (i) return { prefix: `${filed()} Request ${i + 1}: ` };
      }, true, repo, { ctrl, keepOpen: true });
    }
    file(0);
  }
  // Once the filed cards landed: the newest timed full-suite run at the plan's start against the first one of a
  // commit that holds the cards (p.after, spsnap()): a run that ended after they landed may have tested an older commit.
  // Also compares the recorded CPU saving against the sum of SAVES on the filed cards (suitePlanSaving()).
  function savingNote(cmp) {
    if (!cmp) return '';
    const saved10 = Math.round(cmp.saved * 10);
    const missing = cmp.total - cmp.counted;
    const missNote = missing > 0 ? `, ${plural(missing, 'filed card has', 'filed cards have')} no SAVES` : '';
    if (cmp.expected === null) {
      const base = saved10 > 0 ? `saved ${one(cmp.saved)} CPU s` : saved10 < 0 ? `${one(-cmp.saved)} CPU s higher` : 'no CPU change (0.0 CPU s saved)';
      return `${base}${missNote}`;
    }
    const exp10 = Math.round(cmp.expected * 10), diff10 = saved10 - exp10;
    const diffText = diff10 === 0 ? 'on target'
      : `${one(Math.abs(diff10) / 10)} CPU s ${diff10 > 0 ? 'more' : 'short'}`;
    if (saved10 > 0) return `saved ${one(cmp.saved)} vs ${one(cmp.expected)} CPU s expected (${diffText}${missNote})`;
    if (saved10 < 0) return `${one(-cmp.saved)} CPU s higher vs ${one(cmp.expected)} CPU s expected (${diffText}${missNote})`;
    return `no change (0.0 saved vs ${one(cmp.expected)} CPU s expected, ${diffText}${missNote})`;
  }
  function afterLine(p) {
    if (typeof p.landed !== 'string') return null;
    const h = S.ctx.h, s = obj(p.after), b = obj(p.before);
    if (!b) return h('p', 'tests-fact tests-speed-after', 'Its filed cards landed. No full-suite run was timed before the plan, so there are no times to compare.');
    if (!s || typeof s.time !== 'string' || !(s.time > p.landed)) return h('p', 'tests-fact tests-speed-after', 'Its filed cards landed. The times after show once a full-suite run has run since.');
    const note = savingNote(window.DASH_TESTS_RULES.suitePlanSaving(p));
    return h('p', 'tests-fact tests-speed-after', `Full suite, before → after its cards: wall ${clockTook(b.wall)} → ${clockTook(s.wall)} · CPU ${one(b.cpu)} → ${one(s.cpu)} CPU s${note ? ` · ${note}` : ''}.`);
  }
  function drawer(p) {
    const h = S.ctx.h, d = h('details', 'tests-speed-plan'), was = S.el && S.el.querySelector('.tests-speed-plan'), pk = picks(p);
    d.open = was ? was.open : true;
    d.append(h('summary', null, `Plan of ${S.ctx.when(p.end || p.start)}: ${plural(togglesOf(p).length, 'setting', 'settings')}, ${plural(cardsOf(p).length, 'card', 'cards')}`));
    const after = afterLine(p);
    if (after) d.append(after);
    d.append(toggleList(p, pk), cardList(p, pk));
    return d;
  }

  // Top 5 tracked test files by recorded card-test CPU over the last 7 days (tests.suiteNow.weeklyCardCost), open
  // on first draw. Clicking a file opens its File Explorer row via goto(file).
  function weeklyCostPart() {
    const w = weekly();
    if (!w) return null;
    const h = S.ctx.h, d = h('details', 'tests-speed-weekly'), was = S.el && S.el.querySelector('.tests-speed-weekly');
    d.open = was ? was.open : true;
    d.append(h('summary', null, 'Most CPU used by card tests · 7 days'));
    const rows = list(w.top).filter((x) => obj(x) && typeof x.file === 'string' && num(x.cpu) !== null && num(x.runs) !== null).slice(0, 5);
    if (!rows.length) {
      d.append(h('p', 'board-from tests-speed-weekly-empty', 'No card-test CPU was recorded in the last 7 days.'));
    } else {
      const wrap = h('div', 'tests-speed-weekly-wrap vfy-table'), table = h('table', 'tests-speed-weekly-table');
      const thead = h('thead'), hr = h('tr');
      hr.append(h('th', null, 'File'), h('th', 'tests-speed-weekly-num', 'Recorded CPU'), h('th', 'tests-speed-weekly-num', 'Timed card runs'));
      thead.append(hr);
      const tbody = h('tbody');
      rows.forEach((x) => {
        const tr = h('tr'), fileTd = h('td'), fileWrap = h('div', 'tests-speed-weekly-file');
        tr.dataset.item = `weekly:${x.file}`;
        fileWrap.append(button(`${x.file} · Inspect →`, 'btn-quiet tests-result-file', 'goto', `Inspect the row of ${x.file}`, () => goto(x.file)));
        if (x.spine === true) fileWrap.append(S.ctx.chip('Spine', 'info'));
        fileTd.append(fileWrap);
        tr.append(fileTd, h('td', 'tests-speed-weekly-num', `${one(x.cpu)} CPU s`), h('td', 'tests-speed-weekly-num', String(x.runs)));
        tbody.append(tr);
      });
      table.append(thead, tbody);
      wrap.append(table);
      d.append(wrap);
    }
    const unm = num(w.unmeasuredRuns), unmeasured = unm !== null && unm > 0 ? Math.floor(unm) : 0;
    const note = 'Totals sum recorded card-test CPU only; surveys, hand runs, whole-suite runs, reused passes, and carried timings are excluded.'
      + (unmeasured > 0 ? ` ${plural(unmeasured, 'card run', 'card runs')} in this window had no CPU measurement.` : '');
    d.append(h('p', 'board-from tests-speed-weekly-note', note));
    return d;
  }

  // A sparkline card for one metric across whole-suite runs (reusing parts/metrics-spark.js spark()), marking runs
  // that waited for card tests (yieldSec > 0) with .spark-yield rings and accessible labels. Returns {card, hasYield}.
  function sparkCard(runs, key, label, emptyLabel, fmt) {
    const h = S.ctx.h, card = h('div', 'tests-speed-spark');
    card.dataset.metric = key;
    card.append(h('span', 'board-label', label));
    const vals = runs.map((r) => num(r[key])), have = vals.filter((v) => v !== null);
    if (have.length < 2) {
      const msg = have.length === 0 ? `No ${emptyLabel} readings in these runs.` : `Needs two runs with ${emptyLabel} readings.`;
      card.append(h('p', 'board-from tests-speed-spark-empty', msg));
      return { card, hasYield: false };
    }
    const parts = runs.map((r, i) => {
      const v = vals[i], y = yieldedSec(r), text = v === null ? 'no reading' : fmt(v);
      return y !== null ? `run ${i + 1} ${text} (yielded ${clockTook(y)})` : `run ${i + 1} ${text}`;
    });
    const marks = [];
    runs.forEach((r, i) => {
      const y = yieldedSec(r);
      if (vals[i] === null || y === null) return;
      marks.push({
        i, class: 'spark-yield', r: 3.5,
        title: `Yielded ${clockTook(y)} for card test runs`,
        attrs: { 'data-yield-index': String(i) },
      });
    });
    const yieldCount = marks.length;
    const aria = `${label}, last ${plural(runs.length, 'full run', 'full runs')}: ${parts.join(', ')}`
      + (yieldCount > 0 ? `. ${plural(yieldCount, 'yielded run', 'yielded runs')} waited for card test runs.` : '');
    const svg = window.DASH_APP.use('metrics-spark').spark(vals, {
      class: 'tests-speed-spark-svg', 'aria-label': aria, 'data-yielded': String(yieldCount),
    }, marks);
    card.append(svg);
    return { card, hasYield: yieldCount > 0 };
  }
  // Side-by-side Wall time and Recorded CPU sparklines for tests.suiteNow.trend (up to 20 newest eligible runs).
  function trendPart() {
    const runs = trendRows();
    if (runs === null) return null;
    const h = S.ctx.h;
    if (runs.length < 2) {
      const msg = runs.length === 0
        ? 'No eligible full-suite runs yet. Trends and comparisons start after two full-suite runs.'
        : 'One full-suite run recorded. One more full-suite run is needed for trends and a comparison.';
      return h('p', 'tests-fact board-from tests-speed-trend-empty', msg);
    }
    const wrap = h('div', 'tests-speed-trend');
    wrap.append(h('p', 'board-label', `Trend · last ${plural(runs.length, 'full run', 'full runs')}`));
    const grid = h('div', 'tests-speed-trends');
    const wall = sparkCard(runs, 'wall', 'Wall time', 'wall time', clockTook);
    const cpu = sparkCard(runs, 'cpu', 'Recorded CPU', 'recorded CPU', (v) => `${one(v)} CPU s`);
    grid.append(wall.card, cpu.card);
    wrap.append(grid);
    if (wall.hasYield || cpu.hasYield) {
      wrap.append(window.DASH_APP.use('metrics-spark').legend(S.ctx, [['spark-yield-swatch', 'Yielded run (waited for card tests)']]));
    }
    return wrap;
  }
  function unknownNoteText(counts) {
    const unk = cnt(counts.unknown) || 0, lUnk = cnt(counts.latestUnknown) || 0;
    const bits = [];
    if (unk > 0) bits.push(`${plural(unk, 'shared file', 'shared files')} had an unknown result and did not count as a pass or fail transition`);
    if (lUnk > 0) bits.push(`${plural(lUnk, 'file', 'files')} in the latest run had an unknown result (not counted as passing)`);
    return bits.length ? `${bits.join('. ')}.` : '';
  }
  function popNoteText(cmp, prevFiles, latestFiles, added, absent) {
    const differs = prevFiles !== null && latestFiles !== null && prevFiles !== latestFiles;
    if (!(cmp.populationChanged === true || differs || added > 0 || absent > 0)) return '';
    if (differs) return `File count changed: ${prevFiles} in the previous run and ${latestFiles} in the latest run (${added} newly present, ${absent} absent).`;
    if (prevFiles !== null && latestFiles !== null) return `File set changed: both runs had ${latestFiles} files (${added} newly present, ${absent} absent).`;
    return `File set changed between the previous and latest runs (${added} newly present, ${absent} absent).`;
  }
  // Compact summary comparing the two newest eligible whole-suite runs (tests.suiteNow.comparison), keeping null
  // skips as unknown and unknown results distinct from passes.
  function summaryPart(cmp) {
    const h = S.ctx.h, T = S.ctx.text, counts = obj(cmp.counts) || {}, sk = obj(cmp.skip) || {};
    const prev = obj(cmp.previous), latest = obj(cmp.latest);
    const prevFiles = prev ? cnt(prev.files) : null, latestFiles = latest ? cnt(latest.files) : null;
    const box = h('div', 'tests-fact tests-speed-summary'), row = h('p', 'fact-row');
    BUCKETS.forEach(([k, label]) => row.append(T.measure(label, cntText(counts[k]))));
    const skipped = cnt(sk.skipped), todo = cnt(sk.todo);
    row.append(T.measure('Skipped', skipped === null ? 'unknown' : String(skipped)),
      T.measure('Todo', todo === null ? 'unknown' : String(todo)));
    box.append(h('p', 'board-label', 'Since the previous full run'), row);
    const rep = cnt(sk.reportingFiles), tot = cnt(sk.totalFiles);
    if (rep !== null || tot !== null) {
      box.append(h('p', 'board-from tests-speed-skip-coverage', `Counts from ${rep === null ? 'unknown' : rep} of ${tot === null ? 'unknown' : tot} files.`));
    }
    const unkNote = unknownNoteText(counts);
    if (unkNote) box.append(h('p', 'board-from tests-speed-unknown-note', unkNote));
    const popNote = popNoteText(cmp, prevFiles, latestFiles, cnt(counts.added) || 0, cnt(counts.absent) || 0);
    if (popNote) box.append(h('p', 'board-from tests-speed-pop-note', popNote));
    return box;
  }
  const activeFiles = () => new Set(list(tests() && tests().files)
    .filter((f) => window.CT_SHELL.activeTestFile(f) && typeof f.file === 'string')
    .map((f) => f.file));
  function bucketPart(k, label, counts, preview, rows) {
    const h = S.ctx.h, items = list(preview[k]).filter((f) => typeof f === 'string'), total = cnt(counts[k]);
    if ((total === null || total === 0) && !items.length) return null;
    const sec = h('div', 'tests-speed-diff-bucket');
    sec.dataset.item = `diff-bucket:${k}`;
    sec.append(h('p', 'board-label', `${label} (${total === null ? items.length : total})`));
    if (total !== null && total > items.length) {
      sec.append(h('p', 'board-from tests-speed-diff-more', `Showing ${items.length} of ${total}.`));
    }
    if (items.length) {
      const ul = h('ul', 'tests-list tests-speed-diff-list');
      items.forEach((file) => {
        const li = h('li', 'tests-speed-diff-item');
        li.dataset.item = `diff:${k}:${file}`;
        li.append(fileEl(file, rows));
        ul.append(li);
      });
      sec.append(ul);
    }
    return sec;
  }
  function slowerPart(cmp, rows) {
    const h = S.ctx.h, slowSec = h('div', 'tests-speed-slower');
    const slower = list(cmp.slower)
      .filter((x) => obj(x) && typeof x.file === 'string' && num(x.previous) !== null && num(x.latest) !== null && num(x.delta) !== null)
      .slice(0, 5);
    slowSec.append(h('h4', 'board-head', 'Largest timing increases'));
    if (!slower.length) { slowSec.append(h('p', 'board-from tests-speed-slower-empty', 'No comparable timing increases.')); return slowSec; }
    const wrap = h('div', 'tests-speed-weekly-wrap'), table = h('table', 'tests-speed-weekly-table');
    const thead = h('thead'), hr = h('tr'), tbody = h('tbody');
    hr.append(h('th', null, 'File'), h('th', 'tests-speed-weekly-num', 'Previous'),
      h('th', 'tests-speed-weekly-num', 'Latest'), h('th', 'tests-speed-weekly-num', 'Change'));
    thead.append(hr);
    slower.forEach((x) => {
      const unit = x.metric === 'sec' ? 's' : 'CPU s', tr = h('tr'), fileTd = h('td');
      tr.dataset.item = `slower:${x.file}`;
      fileTd.append(fileEl(x.file, rows));
      tr.append(fileTd, h('td', 'tests-speed-weekly-num', `${one(x.previous)} ${unit}`),
        h('td', 'tests-speed-weekly-num', `${one(x.latest)} ${unit}`), h('td', 'tests-speed-weekly-num', `+${one(x.delta)} ${unit}`));
      tbody.append(tr);
    });
    table.append(thead, tbody);
    wrap.append(table);
    slowSec.append(wrap);
    return slowSec;
  }
  // Collapsible list of comparison buckets and top 5 comparable timing increases. File buttons use act "goto" so
  // still() (parts/tests-rows.js) keeps them enabled while another Tests action waits for its answer.
  function changesFold(cmp) {
    const h = S.ctx.h, counts = obj(cmp.counts) || {}, preview = obj(cmp.preview) || {}, rows = activeFiles();
    const d = h('details', 'tests-speed-diff'), was = S.el && S.el.querySelector('.tests-speed-diff');
    d.open = !!(was && was.open);
    d.append(h('summary', null, 'Changes since previous run'),
      h('p', 'board-from tests-speed-diff-note', 'Suite outcomes are recorded before isolated reruns, so they differ from causal verdicts.'));
    const secs = BUCKETS.map(([k, label]) => bucketPart(k, label, counts, preview, rows)).filter(Boolean);
    if (secs.length) d.append(...secs);
    else d.append(h('p', 'board-from tests-speed-diff-empty', 'No file transitions or population changes between these runs.'));
    d.append(slowerPart(cmp, rows));
    return d;
  }

  function suitePart(map) {
    const h = S.ctx.h, el = h('section', 'tests-speed'), a = running(), p = plan(), wc = weeklyCostPart();
    const m = S.d.testMap, run = suite(), acc = now()?.accelerators;
    const on = CHIPS.filter(([key]) => acc?.[key]?.on === true).length;
    const known = CHIPS.every(([key]) => typeof acc?.[key]?.on === 'boolean');
    const tiles = h('div', 'vfy-kpis'), ui = window.DASH_APP.use('verify-ui', S.ctx);
    tiles.append(ui.kpiTileEl({ label: 'Test Map Coverage', value: m?.state === 'made' && num(m.tests) !== null
      ? `${m.tests} mapped` : m?.state || '—', sub: m?.state === 'made' ? `${list(m.notMapped).length} not mapped` : '' }),
      ui.kpiTileEl({ label: 'Whole Suite Wall', value: clockTook(run?.wall),
        sub: num(now()?.cores) === null ? '' : `${now().cores} host cores` }),
      ui.kpiTileEl({ label: 'Whole Suite CPU', value: clockTook(run?.cpu), sub: num(run?.cpu) === null ? '' : `${one(run.cpu)} CPU s` }),
      ui.kpiTileEl({ label: 'Accelerators', value: known ? `${on} of ${CHIPS.length} on` : 'Not known',
        sub: CHIPS.filter(([key]) => acc?.[key]?.on).map(([, label]) => label).join(' · ') }));
    const tr = trendPart(), cmp = comparison();
    el.append(h('h3', 'board-head', 'Suite Speed Trends'), chipsRow(), runLine());
    const waited = yieldLine();
    if (waited) el.append(waited);
    if (tr) el.append(tr);
    if (cmp) el.append(summaryPart(cmp), changesFold(cmp));
    const box = h('section', 'tests-speed tests-speed-planning');
    box.append(h('h3', 'board-head', 'Suite Speed Plan'), targetRow(), a ? runBox(a) : planRow());
    if (p) box.append(drawer(p));
    return [tiles, map, el, wc, box].filter(Boolean);
  }

  // The Tests page head's chip while the pack names test.main and the rule nightly is off (tests.nightlyOff, the
  // snapshot's words: NIGHTLYOFF, lib/control.sh), in a link to that rule on the Rules tab (?rule=nightly); else none.
  // The link keeps the project Show picked and names repo, so it opens that project's rule (DASH_APP.ruleChip, app.js).
  // t, ctx and repo: the Tests data, a panel's ctx and the project of t; by default the Tests part last drawn, its ctx
  // and its project (panels/tests.js folded gives a part that a collapsed panel did not draw).
  const shownRepo = () => (S.d && typeof S.d.repo === 'string' ? S.d.repo : null);
  function nightlyChip(t = tests(), ctx = S.ctx, repo = shownRepo()) {
    const words = t && typeof t.nightlyOff === 'string' ? t.nightlyOff : '';
    if (!words) return null;
    const link = window.DASH_APP.ruleChip(ctx, 'Nightly off', 'nightly', 'tests-nightly', 'nightly-rule', repo);
    link.title = words;
    return link;
  }
  // The Tests page head's Card Spine warning while the Spine is set and the rule Skip the Test step is on (tests.spine,
  // spineOff(), parts/tests-runs.js), in a link to that rule (?rule=testskip); else none. t, ctx and repo: as
  // nightlyChip's.
  function spineChip(t = tests(), ctx = S.ctx, repo = shownRepo()) {
    const words = window.DASH_TESTS_RULES.spineOff(t && t.spine);
    if (!words) return null;
    const link = window.DASH_APP.ruleChip(ctx, 'Spine off', 'testskip', 'tests-spine-off', 'spine-rule', repo);
    link.title = words;
    return link;
  }
  // The Tests page head's Release-Tier chip, with a Card Spine (tests.releaseTier): "Release Tier: <n> files · last whole
  // run <date>", a warning when that run is old or there is none (releaseLine(), parts/tests-runs.js); else none.
  // t and ctx: as nightlyChip's.
  function releaseChip(t = tests(), ctx = S.ctx) {
    const rt = t && t.releaseTier, r = window.DASH_TESTS_RULES.releaseLine(rt, ctx.parse(rt && rt.lastWhole), ctx.now());
    if (!r) return null;
    const run = r.at === null ? 'no whole run on record' : `last whole run ${ctx.stamp(r.at, { date: true, time: false })}`;
    const el = ctx.chip(`Release Tier: ${plural(r.files, 'file', 'files')} · ${run}`, r.warn ? 'warn' : 'quiet');
    el.classList.add('tests-release');
    return el;
  }
  // The notices that head each view of the Tests tab (the Tests panel's views, Test Settings & Auto-file, and Diff
  // Scan, parts/release-scan.js): the one list each of them draws, so a view cannot show one notice and not the other.
  // Each names the project of t in its data-repo, so Diff Scan draws only the notices of the project in view (inView(),
  // parts/release-scan.js).
  const headChips = (t = tests(), ctx = S.ctx, repo = shownRepo()) => (t?.noTestsYet === true
    ? [ctx.chip('no tests yet', 'quiet')]
    : [nightlyChip(t, ctx, repo), spineChip(t, ctx, repo), releaseChip(t, ctx)])
    .filter(Boolean).map((c) => { c.dataset.repo = repo || ''; return c; });
  // Each Tests panel's folded (panels/tests.js; parts/app-feed.js defer): collapsed, it is not drawn and draw() does not
  // run, so its part gives Diff Scan its head notices here, and they never say what an older part said. S.foldHeads
  // keeps them, so a draw of the Tests part before the next part it takes (panels/tests.js take()) gives these too.
  const folded = (d, ctx) => window.DASH_APP.use('release-scan').heads(S.foldHeads = () => {
    const p = ctx.project(d);
    return headChips(obj(p.tests), ctx, typeof p.repo === 'string' ? p.repo : null);
  });

  window.DASH_APP.cardFile = { filedOf, editOf, parseRefs, editor, fileCards };
  window.DASH_APP.part('tests-suite', function (shared) {
    ({ S, num, list, obj, one, tests, button, say, send, actNow, copy, actions, live, tmodel,
      clockTook, field, plural, NO_SEAT, TITLE_MAX, WAIT, draw, goto, fileEl } = shared);
    NAME = shared.ACTS['suite-plan'];
    Object.assign(S, { spTarget: TARGET, spPick: null });
    return { suitePart, editor, editOf, fileCards, filedOf, headChips, folded };
  });
})();

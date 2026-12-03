// SPDX-License-Identifier: Apache-2.0
// The Tests panel's Commit patterns box (#2665), after the Suite speed box. Part of panels/tests.js, which asks for it by
// name (DASH_APP.use) and gives it what it uses; boot.js loads it before the panels.
// The box reads the snapshot's tests.patternScan (lib/patternscan.sh pssnap()): the commits on main since the store's
// watermark ("N commits since last scan", or "Not scanned yet" with no watermark) and, of the landed patterns that have
// a rate before and after (tracked), how many recur less now. A mode picks the commits the scan reads: Incremental (from
// the watermark: no flag, which the engine takes so), Last 30d (--since 30d), All commits (--since all), Area / file
// (--since all --area <path>) or Diff scan (--diff <base>..<head> or <sha>). CLI, Model and Effort pick a model for
// this run alone (--model <cli>:<model>:<effort>), from the lists of the Debug a case box (parts/tests-debug.js); with
// none picked, the Tests model runs it. Run scan sends POST control {action: pattern-scan, args: [the flags]}
// (`conveyor.sh testaction pattern-scan`); with no Tests model and no model picked it is disabled and says so. While a
// scan runs, the box shows a bar of its time used, its text as it comes, Stop (pattern-scan [stop, <id>]) and Copy.
// The newest scan that ended done (latest) opens in a drawer: its patterns by tier, each with its severity, how often
// it recurs a week, its status in the store and Dismiss (pattern-scan-dismiss [<id>, <pattern>, --why, <reason>]); under
// each pattern its cards, each with a checkbox, the commits that prove it (linked in the project's repoUrl), its text and
// a fold to edit its title and text (none for a card filed: the scan's filed), and File N selected cards
// (pattern-scan-file [<id>, --cards <n>,..., --edit <n> <title> <text>...], as the Suite speed box files: fileCards(),
// parts/tests-suite.js). Each landed pattern shows its rate a week before → after its card landed: Helped (lower),
// Still recurring, Waiting for commits (no rate after yet), or Not measured (no signature to count). A mode, a model, a box ticked or a
// text typed is kept here (S.psForm, S.psPick) and sends nothing: only Run scan, Stop, Dismiss and File send.
(function () {
  'use strict';
  let S, num, list, obj, tests, button, say, send, actNow, copy, actions, live, tmodel, field, plural, seatSelect,
    modelsOf, effortsOf, effortFor, editor, fileCards, filedOf, MODEL, NO_SEAT, BODY_MAX, draw, NAME;
  const WHY_MAX = 300;  // a reason to dismiss, as dashboard_server.py's said_ok (MAX_SAID) takes it
  const MODES = [['incremental', 'Incremental'], ['30d', 'Last 30d'], ['all', 'All commits'], ['area', 'Area / file'], ['diff', 'Diff scan']];
  // The tiers of a prevention (PSTIERS, lib/patternscan.sh), in the order the drawer shows them, each with its words.
  const TIERS = [['LINT', 'Lint checks'], ['TEST-INVARIANT', 'Test invariants'], ['AREA-RULE', 'Area rules'],
    ['BRIEF-HINT', 'Brief hints'], ['REFACTOR', 'Refactors'], ['RULE-AUDIT', 'Ignored rules']];
  const TONE = { P0: 'bad', P1: 'bad', P2: 'warn', P3: 'quiet' };
  const SHA = /^[0-9a-f]{7,64}$/;
  const ps = () => obj(tests() && tests().patternScan) || {};
  const latest = () => { const l = obj(ps().latest); return l && typeof l.id === 'string' ? l : null; };
  const patternsOf = (l) => list(l.patterns).filter((p) => obj(p) && typeof p.id === 'string' && typeof p.summary === 'string' && typeof p.target === 'string');
  const cardsOf = (l) => list(l.cards).filter((c) => obj(c) && num(c.n) !== null && typeof c.title === 'string' && typeof c.body === 'string' && typeof c.pattern === 'string');
  const tracked = () => list(ps().tracked).filter((t) => obj(t) && typeof t.id === 'string' && num(t.baselinePerWeek) !== null && num(t.afterPerWeek) !== null);
  // A pattern's entry in the store (proposed, filed, landed or dismissed); null when the store has none.
  const stored = (id) => list(ps().patterns).find((x) => obj(x) && x.id === id) || null;
  const gone = (id) => (stored(id) || {}).status === 'dismissed';
  // The choices made in the drawer of scan l: the cards checked (at first, each card not filed (l.filed, as the Suite
  // speed box reads a plan's: filedOf()) of a pattern still proposed), the texts typed and the reasons to dismiss, kept
  // until another scan is the newest.
  function picks(l) {
    if (!S.psPick || S.psPick.id !== l.id) {
      const open = (c) => { const s = stored(c.pattern); return !filedOf(l, c.n) && (!s || s.status === 'proposed'); };
      S.psPick = { id: l.id, cards: new Set(cardsOf(l).filter(open).map((c) => c.n)), edits: new Map(), why: new Map() };
    }
    return S.psPick;
  }
  const running = () => {
    const a = actions().find((x) => x.action === 'pattern-scan' && live(x)), r = obj(ps().running);
    return a || (r && typeof r.id === 'string' && live(r) ? r : null);
  };

  // The watermark and what the landed patterns did, in words.
  function facts() {
    const h = S.ctx.h, p = ps(), n = num(p.commitsSinceWatermark), t = tracked();
    const mark = typeof p.watermarkSha !== 'string' ? 'Not scanned yet.'
      : n === null ? 'The commits since the last scan are not known: main does not hold its commit.' : `${plural(n, 'commit', 'commits')} since last scan.`;
    const eff = t.length ? `${t.filter((x) => x.afterPerWeek < x.baselinePerWeek).length} of ${t.length} landed patterns reduced recurrence.` : 'No landed pattern has a rate after it yet.';
    return [h('p', 'tests-fact tests-patterns-mark', mark), h('p', 'tests-fact tests-patterns-eff', eff)];
  }
  // The mode, with its path or range typed, and the model of this run.
  function form() {
    const h = S.ctx.h, f = S.psForm, mode = h('div', 'tests-act-row tests-patterns-mode');
    mode.append(h('span', 'board-label', 'Scan'), seatSelect('pattern-mode', 'Scan mode', MODES, f.mode, (x) => { f.mode = x; draw(); }));
    if (f.mode === 'area') mode.append(field('pattern-area', 'Area or file: a path of the project', f.area, (v) => { f.area = v; }, { placeholder: 'src/', max: 200 }));
    if (f.mode === 'diff') mode.append(field('pattern-diff', 'Diff scan: base..head or a commit SHA', f.diff, (v) => { f.diff = v; }, { placeholder: 'base..head', max: 120 }));
    const clis = Object.keys(obj(S.d.clis) || {}), seat = tmodel(), model = h('div', 'tests-act-row tests-patterns-model');
    model.append(h('span', 'board-label', 'Model'), seatSelect('pattern-cli', 'CLI of this scan', [['', seat ? `Tests model (${seat.cli} · ${seat.model})` : 'Tests model']].concat(clis.map((c) => [c, c])), f.cli,
      (x) => { Object.assign(f, { cli: x, model: x ? modelsOf(x)[0] || '' : '', effort: x ? effortFor(x, f.effort) : '' }); draw(); }));
    if (f.cli) {
      const ms = modelsOf(f.cli);
      model.append(ms.includes(f.model) ? seatSelect('pattern-model', 'Model of this scan', ms.map((m) => [m, m]), f.model, (x) => { f.model = x; })
        : field('pattern-model', 'Model of this scan, not listed', f.model, (v) => { f.model = v; }, { placeholder: `a ${f.cli} model`, max: 192 }),
      seatSelect('pattern-effort', 'Effort of this scan', effortsOf(f.cli).map((e) => [e, e]), f.effort, (x) => { f.effort = x; }));
    }
    return [mode, model];
  }
  // The flags of Run scan, or why it cannot start (a string). A path or range typed goes as typed: the build machine
  // checks it (dashboard_server_patterns.py) and its refusal shows in the note.
  function scanArgs() {
    const f = S.psForm, out = [], area = f.area.trim(), diff = f.diff.trim(), m = f.model.trim();
    if (f.mode === '30d' || f.mode === 'all') out.push('--since', f.mode);
    if (f.mode === 'area') { if (!area) return 'type the area or file to scan.'; out.push('--since', 'all', '--area', area); }
    if (f.mode === 'diff') { if (!diff) return 'type the range (base..head) or the commit SHA to scan.'; out.push('--diff', diff); }
    if (f.cli) {
      if (!MODEL.test(m) || !f.effort) return `pick a model and an effort of ${f.cli} for this scan.`;
      out.push('--model', `${f.cli}:${m}:${f.effort}`);
    }
    return out;
  }
  function runRow() {
    const h = S.ctx.h, row = h('div', 'tests-act-row'), can = !!(S.psForm.cli || tmodel());
    const b = button('Run scan', 'btn-primary', 'pattern-run', 'Run scan', () => {
      const args = scanArgs();
      if (typeof args === 'string') { say(`Not started: ${args}`); return; }
      send('pattern-scan', args, (t) => `Started: ${NAME}. ${t.replace(/^conveyor: /, '')}`.trim());
    });
    b.disabled = !can;
    row.append(b, h('span', 'board-from', can ? 'A session reads the commits, finds the bugs that come back and proposes cards to stop them. It changes nothing. Admins only.'
      : `${NO_SEAT} Or pick a CLI, a model and an effort for this scan.`));
    return row;
  }
  // A scan that runs or waits: a bar of its time used, its text as it comes, Stop and Copy.
  function runBox(a) {
    const h = S.ctx.h, el = h('div', 'tests-box tests-patterns-live'), head = h('div', 'tests-box-head'), btns = h('div', 'tests-box-btns');
    const text = S.texts.get(a.id) || '';
    el.dataset.id = a.id;
    head.append(h('span', 'board-label', NAME), ...actNow(a, false));
    const out = h('pre', 'tests-out', text || 'Started. Its text shows here as it comes.');
    out.setAttribute('aria-live', 'polite');
    btns.append(button(S.stopping.has(a.id) ? 'Stopping…' : 'Stop', 'btn-quiet', 'pattern-stop', `Stop: ${NAME}`,
      () => send('pattern-scan', ['stop', a.id], (t) => `Stop sent: ${NAME}. ${t}`, () => S.stopping.add(a.id))),
    button('Copy', 'btn-quiet', 'pattern-copy', `Copy the text: ${NAME}`, () => copy(S.texts.get(a.id) || '')));
    el.append(head, out, btns);
    return el;
  }

  // ---- the drawer of the newest scan that ended done ----
  // A commit of a card's PROOF: a link to it on GitHub when the project's repository is on GitHub (its repoUrl, from its
  // origin), else its short SHA as code.
  function proofEl(sha, repo) {
    const c = S.ctx.h('code', 'why-code', sha.slice(0, 7));
    c.title = sha;
    return repo ? S.ctx.text.linkTo(c, `${repo}/commit/${sha}`, 'tests-patterns-proof') : c;
  }
  // A card: its checkbox, title, proof and text (as fill draws it), and its editor; a card filed (filedOf()) or of a
  // dismissed pattern can be neither chosen nor edited, as the build machine refuses to file it again.
  function cardRow(l, c, pk, repo) {
    const h = S.ctx.h, li = h('li', 'tests-patterns-card'), box = h('input'), filed = filedOf(l, c.n), no = gone(c.pattern) || !!filed;
    const cur = pk.edits.get(c.n) || c;
    li.dataset.item = `card:${c.n}`;
    box.type = 'checkbox'; box.dataset.act = 'pattern-card'; box.setAttribute('aria-label', `File card ${c.n}`);
    box.checked = !no && pk.cards.has(c.n); box.disabled = no;
    box.addEventListener('change', () => { if (box.checked) pk.cards.add(c.n); else pk.cards.delete(c.n); draw(); });
    const title = h('span', 'tests-patterns-title');
    S.ctx.text.fill(title, `${c.n}. ${cur.title}`, repo, new Set(), 'notes');
    li.append(box, ' ', title);
    if (filed) li.append(' ', S.ctx.chip(`Filed as ${filed}`, 'ok'));
    const shas = list(c.proof).filter((x) => typeof x === 'string' && SHA.test(x));
    if (shas.length) li.append(' ', h('span', 'board-from', 'Proof:'), ...shas.flatMap((x) => [' ', proofEl(x, repo)]));
    li.append(S.ctx.textRows(cur.body, 'why-block tests-patterns-body', `Copy the text of card ${c.n}`));
    if (!no) li.append(editor(c, pk, { cls: 'tests-patterns', act: 'pattern-card', max: BODY_MAX }));
    return li;
  }
  // A pattern's state in the store, as a chip: filed (with its issue or card), landed or dismissed (with the reason, as
  // fill draws it: its code spans as code).
  function statusEls(p, repo) {
    const s = stored(p.id), st = s ? s.status : 'proposed';
    if (st === 'filed') return [S.ctx.chip(s.filedIssue === null || s.filedIssue === undefined ? 'Filed' : `Filed as ${typeof s.filedIssue === 'number' ? `#${s.filedIssue}` : s.filedIssue}`, 'info')];
    if (st === 'landed') return [S.ctx.chip('Landed', 'ok')];
    if (st !== 'dismissed') return [];
    const why = typeof s.dismissReason === 'string' && s.dismissReason.trim() ? S.ctx.text.fill(S.ctx.h('span', 'tests-patterns-why'), s.dismissReason, repo, new Set(), 'notes') : null;
    return [S.ctx.chip('Dismissed', 'quiet'), ...(why ? [' ', why] : [])];
  }
  // Dismiss: the pattern is an accepted limit, with a reason of one line; a reason typed sends nothing.
  function dismissRow(l, p, pk) {
    const h = S.ctx.h, row = h('div', 'tests-act-row tests-patterns-dismiss');
    row.append(field('pattern-why', `Why ${p.id} is an accepted limit`, pk.why.get(p.id) || '', (v) => { pk.why.set(p.id, v); }, { max: WHY_MAX, placeholder: 'Why it is an accepted limit, one line' }),
      button('Dismiss', 'btn-quiet', 'pattern-dismiss', `Dismiss the pattern ${p.id}`, () => {
        const why = (pk.why.get(p.id) || '').trim();
        if (!why) { say(`Not dismissed: give the reason ${p.id} is an accepted limit.`); return; }
        send('pattern-scan-dismiss', [l.id, p.id, '--why', why], (t) => t.replace(/\n/g, ' '));
      }));
    return row;
  }
  function patternRow(l, p, cs, pk, repo) {
    const h = S.ctx.h, li = h('li', 'tests-patterns-pattern'), per = num(p.baselinePerWeek), st = statusEls(p, repo);
    li.dataset.item = `pattern:${p.id}`;
    const said = h('span', 'tests-patterns-summary');
    S.ctx.text.fill(said, `\`${p.target}\`: ${p.summary}`, repo, new Set(), 'notes');
    li.append(S.ctx.chip(String(p.severity), TONE[p.severity] || 'quiet'), ' ', S.ctx.chip(per === null ? 'Recurs: not known' : `Recurs ${per} a week`, 'info'), ' ', said);
    if (st.length) li.append(' ', ...st);
    if (!gone(p.id)) li.append(dismissRow(l, p, pk));
    const mine = cs.filter((c) => c.pattern === p.id);
    if (mine.length) { const ul = h('ul', 'tests-list tests-patterns-cards'); mine.forEach((c) => ul.append(cardRow(l, c, pk, repo))); li.append(ul); }
    return li;
  }
  function drawer(l) {
    const h = S.ctx.h, d = h('details', 'tests-patterns-drawer'), was = S.el && S.el.querySelector('.tests-patterns-drawer'), pk = picks(l);
    const pats = patternsOf(l), cs = cardsOf(l), repo = S.ctx.text.repoOf({ repoUrl: S.d.repoUrl });
    d.open = was ? was.open : true;
    d.append(h('summary', null, `Scan of ${S.ctx.when(l.end || l.start)}: ${plural(pats.length, 'pattern', 'patterns')}, ${plural(cs.length, 'card', 'cards')}`));
    if (!pats.length) d.append(h('p', 'board-from', 'The scan found no pattern that comes back.'));
    TIERS.forEach(([tier, words]) => {
      const xs = pats.filter((p) => p.tier === tier);
      if (!xs.length) return;
      const ul = h('ul', 'tests-list tests-patterns-tier');
      ul.dataset.item = `tier:${tier}`;
      ul.append(h('li', 'board-label', words));
      xs.forEach((p) => ul.append(patternRow(l, p, cs, pk, repo)));
      d.append(ul);
    });
    const sel = cs.filter((c) => !gone(c.pattern) && !filedOf(l, c.n) && pk.cards.has(c.n));
    const file = button(`File ${sel.length} selected ${sel.length === 1 ? 'card' : 'cards'}`, 'btn-primary', 'pattern-file', `File the ${sel.length} cards selected`,
      () => fileCards(l, pk, sel, 'pattern-scan-file'));
    file.disabled = !sel.length;
    d.append(file);
    return d;
  }
  // Each landed pattern of the store: its rate a week before → after its card landed, and whether that helped. One with
  // no signature is never measured (commitaudit.py landed() counts the commits of a signature only): Not measured.
  function landed() {
    const h = S.ctx.h, xs = list(ps().patterns).filter((x) => obj(x) && typeof x.id === 'string' && x.status === 'landed');
    if (!xs.length) return null;
    const ul = h('ul', 'tests-list tests-patterns-landed');
    ul.dataset.item = 'landed';
    ul.append(h('li', 'board-label', 'Landed patterns'));
    xs.forEach((x) => {
      const t = tracked().find((y) => y.id === x.id), li = h('li', 'tests-patterns-after'), said = h('span', 'tests-patterns-summary');
      const sig = typeof x.signature === 'string' && x.signature !== '';
      const [word, tone] = t ? (t.afterPerWeek < t.baselinePerWeek ? ['Helped', 'ok'] : ['Still recurring', 'warn']) : sig ? ['Waiting for commits', 'quiet'] : ['Not measured', 'quiet'];
      const rate = t ? `Before → After: ${t.baselinePerWeek} → ${t.afterPerWeek} a week` : sig ? 'Before → After: no rate after yet' : 'Before → After: no signature to count';
      li.dataset.item = `landed:${x.id}`;
      S.ctx.text.fill(said, `\`${x.id}\`${typeof x.summary === 'string' ? `: ${x.summary}` : ''}`, null, new Set(), 'notes');
      li.append(S.ctx.chip(rate, 'info'), ' ', S.ctx.chip(word, tone), ' ', said);
      ul.append(li);
    });
    return ul;
  }

  function patternsPart() {
    const h = S.ctx.h, el = h('section', 'tests-patterns'), a = running(), l = latest(), done = landed();
    el.append(h('h3', 'board-head', 'Commit patterns'), ...facts(), ...form());
    el.append(a ? runBox(a) : runRow());
    if (l) el.append(drawer(l));
    if (done) el.append(done);
    return el;
  }

  window.DASH_APP.part('tests-patterns', function (shared) {
    ({ S, num, list, obj, tests, button, say, send, actNow, copy, actions, live, tmodel, field, plural, seatSelect,
      modelsOf, effortsOf, effortFor, editor, fileCards, filedOf, MODEL, NO_SEAT, BODY_MAX, draw } = shared);
    NAME = shared.ACTS['pattern-scan'];
    Object.assign(S, { psForm: { mode: 'incremental', area: '', diff: '', cli: '', model: '', effort: '' }, psPick: null });
    return { patternsPart };
  });
})();

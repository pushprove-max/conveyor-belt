// SPDX-License-Identifier: Apache-2.0
// The Tests panel's Commit patterns box (#2665), after the Suite speed box. Part of panels/tests.js, which asks for it by
// name (DASH_APP.use) and gives it what it uses; boot.js loads it before the panels.
// The box reads the snapshot's tests.patternScan (lib/patternscan.sh pssnap()): the commits on main since the store's
// watermark ("N commits since last scan", or "Not scanned yet" with no watermark) and, of the landed patterns that have
// a rate before and after (tracked), how many recur less now. A mode picks the commits the scan reads: Incremental (from
// the watermark: no flag, which the engine takes so), Last 30d (--since 30d), All commits (--since all), Area / file
// (--since all --area <path>) or Diff scan (--diff <base>..<head> or <sha>). Source picks what it reads, always sent:
// Commits + Self-heals (--source both), Commits only (--source commits) or Self-heals only (--source selfheals; the
// Self-heals tab's Audit self-heal patterns starts one, parts/heals-audit.js). Not picked, it is Commits only for a
// Diff scan (the engine's default with --diff, lib/patternscan.sh) and Commits + Self-heals else. CLI, Model and Effort pick a model for
// this run alone (--model <cli>:<model>:<effort>), from the lists of the Debug a case box (parts/tests-debug.js); with
// none picked, the Tests model runs it. Run scan sends POST control {action: pattern-scan, args: [the flags]}
// (`conveyor.sh testaction pattern-scan`); with no Tests model and no model picked it is disabled and says so. From its
// click until the data shows the scan, the box shows a bar and the sending state, then the answer (S.psSent, sentBox());
// a refusal shows under Run scan (#2680). While a
// scan runs, the box shows a bar of its time used, Show output, Stop (pattern-scan [stop, <id>]) and Copy.
// The newest scan that ended done (latest) opens in a drawer (one the reader closed stays closed: drawer()), whose
// summary says the counts in each pattern are of the day the scan started: its patterns by tier (not one the store holds as
// closed: the Closed patterns fold under it lists those with their reason, closedPart(); nor one it holds as landed:
// the Landed patterns table lists those, landed(); the Earlier patterns fold
// lists each proposed, filed or dismissed pattern of the store that the scan does not give, earlierPart()), each with its severity, how often
// it recurs a week, its status in the store, Matches <n> of <m> proof commits when its MATCH line was matched
// (matchText()) and Dismiss (pattern-scan-dismiss [<id>, <pattern>, --why, <reason>]); under
// each pattern its cards, each with a checkbox, the commits that prove it (linked in the project's repoUrl), its note
// (Similar to a rule you have, when its RULE is like one), its text and
// a fold to edit its title and text (none for a card filed: the scan's filed), then the recent commits its detector
// also fits (alsoFits(): an Also fits line and up to 3 linked commits with their file and line), and File N selected cards
// (pattern-scan-file [<id>, --cards <n>,..., --edit <n> <title> <text>...], as the Suite speed box files: fileCards(),
// parts/tests-suite.js). Each landed pattern shows the hits and exposed commits before and after its card landed and
// their state (landedRow()), the time limit of a count that was ended, the old rates a week as an estimate, Waiting for
// commits (no count yet), or Not measured (no signature to count, or one no scan counts: signatureKnown false).
// A scan that read the self-heals (latest.selfHeals: its dossier's, or a triage line of its text) has four more parts in
// its drawer (triage()): Promote to harm (its PROMOTE-HARM lines, then the dossier's promoteHarm), whose checked entries
// Move N up to harm sends as heals [harm, <id>...]; Drop stale / duplicate (DROP-STALE, then dropStale; an entry both
// give shows the dossier's fields, such as the keptId of a duplicate, under the line's), whose Drop N stale/duplicate
// sends heals [drop, <id>...], each in requests of at most the ids the build machine takes (DASH_APP.healsMax,
// parts/heals-page.js); Root-cause clusters (CLUSTER-BATCH),
// each with File prevention card (pattern-scan-file of the scan's cards of a tier's pattern whose PROOF cites an entry of it) or, with no
// such card, Batch-fix cluster (heals [batch, <area, or - for multi>, <id>...]: one batch card or more); the move, the
// drop and the batch each act on a second click (ctx.twice, app.js; data-arm names the entries, so a change of them
// asks again); and Escalation radar (the entries moved
// up to harm before, by area, file and family). Both lists show only open entries. Drop checks all of them at first,
// Move up to harm checks only the scan's own lines. Entries moved or dropped here leave both lists.
// A mode, a model, a box ticked or a text typed is kept here (S.psForm, S.psPick) and sends nothing: only Run scan,
// Stop, Dismiss, File and the triage buttons send.
(function () {
  'use strict';
  let S, num, list, obj, tests, button, say, send, actNow, copy, actions, live, tmodel, field, plural, seatSelect,
    modelsOf, effortsOf, effortFor, editor, fileCards, filedOf, MODEL, NO_SEAT, BODY_MAX, draw, progress, SENDING, WAIT, CAME, NAME;
  const WHY_MAX = 300;  // a reason to dismiss, as dashboard_server.py's said_ok (MAX_SAID) takes it
  const MODES = [['incremental', 'Incremental'], ['30d', 'Last 30d'], ['all', 'All commits'], ['area', 'Area / file'], ['diff', 'Diff scan']];
  const SOURCES = [['both', 'Commits + Self-heals'], ['commits', 'Commits only'], ['selfheals', 'Self-heals only']];
  // The tiers of a prevention (PSTIERS, lib/patternscan.sh), in the order the drawer shows them, each with its words.
  const TIERS = [['LINT', 'Lint checks'], ['TEST-INVARIANT', 'Test invariants'], ['AREA-RULE', 'Area rules'],
    ['BRIEF-HINT', 'Brief hints'], ['REFACTOR', 'Refactors'], ['RULE-AUDIT', 'Ignored rules']];
  const TONE = { P0: 'bad', P1: 'bad', P2: 'warn', P3: 'quiet' };
  const SHA = /^[0-9a-f]{7,64}$/;
  // The Source of form f: the one picked, else Commits only for a Diff scan (the engine reads no self-heals with --diff
  // unless --source both is given) and Commits + Self-heals for the other modes.
  const sourceOf = (f) => f.source || (f.mode === 'diff' ? 'commits' : 'both');
  const ps = () => obj(tests() && tests().patternScan) || {};
  const latest = () => { const l = obj(ps().latest); return l && typeof l.id === 'string' ? l : null; };
  const patternsOf = (l) => list(l.patterns).filter((p) => obj(p) && typeof p.id === 'string' && typeof p.summary === 'string' && typeof p.target === 'string');
  const cardsOf = (l) => list(l.cards).filter((c) => obj(c) && num(c.n) !== null && typeof c.title === 'string' && typeof c.body === 'string' && typeof c.pattern === 'string');
  // The tracked entries the Board reads (pssnap()): a count with its outcome, or the old rates a week as an estimate.
  const tracked = () => list(ps().tracked).filter((t) => obj(t) && typeof t.id === 'string'
    && (typeof t.outcome === 'string' || (obj(t.estimate) && num(t.estimate.baselinePerWeek) !== null && num(t.estimate.afterPerWeek) !== null)));
  // A pattern's entry in the store (proposed, filed, landed, dismissed or closed); null when the store has none.
  const stored = (id) => list(ps().patterns).find((x) => obj(x) && x.id === id) || null;
  // A dismissed or closed pattern, whose cards the build machine refuses to file (psheld(), lib/patternscan.sh).
  const gone = (id) => ['dismissed', 'closed'].includes((stored(id) || {}).status);
  // The patterns pats of a scan that its drawer shows in their tiers: each but those the store xs holds as closed or
  // landed (the Landed patterns table lists a landed one, whose status psstore() keeps when a new scan gives it again).
  function openOf(pats, xs) {
    const shut = new Set(list(xs).filter((x) => obj(x) && ['closed', 'landed'].includes(x.status)).map((x) => x.id));
    return pats.filter((p) => !shut.has(p.id));
  }
  // The drawer's line when its tiers are empty: all, the scan's patterns, and open, those openOf() keeps. A scan whose
  // patterns are all closed or landed found patterns, so the line does not say it found none. Null when open has one.
  function noneText(all, open) {
    if (open.length) return null;
    return all.length ? 'Each pattern the scan found is closed or landed: the Closed patterns fold or the Landed patterns table lists it.'
      : 'The scan found no pattern that comes back.';
  }
  // File only checked cards in the drawer, excluding dismissed patterns and cards already filed.
  function toFile(l, shown, chosen) {
    return shown.filter((c) => !gone(c.pattern) && !filedOf(l, c.n) && chosen.has(c.n));
  }
  // The closed patterns of the store xs, of every scan, for the Closed patterns fold: each of them, newest closedAt
  // first (one with no closedAt that reads as a time last).
  function closedOf(xs) {
    const at = (x) => { const ms = typeof x.closedAt === 'string' ? Date.parse(x.closedAt) : NaN; return Number.isNaN(ms) ? -Infinity : ms; };
    return list(xs).filter((x) => obj(x) && typeof x.id === 'string' && x.status === 'closed')
      .sort((a, b) => at(b) - at(a));
  }
  // The patterns of the store xs that the drawer of the newest scan l (null: none) does not show, for the Earlier
  // patterns fold: each proposed, filed or dismissed one (a closed one is in the Closed patterns fold, a landed one in
  // the Landed patterns table), the last the scans wrote first (the store keeps them in the order they were written).
  function earlierOf(l, xs) {
    const own = new Set(l ? patternsOf(l).map((p) => p.id) : []);
    return list(xs).filter((x) => obj(x) && typeof x.id === 'string' && ['proposed', 'filed', 'dismissed'].includes(x.status) && !own.has(x.id))
      .reverse();
  }
  // The date alone of time t (ctx.stamp, in the Date set in Customize); null for one that does not read as a time.
  const dayOf = (t) => { const ms = typeof t === 'string' ? Date.parse(t) : NaN; return Number.isNaN(ms) ? null : S.ctx.stamp(ms, { date: true, time: false }); };
  // The choices made in the drawer of scan l: the cards checked (at first, each card not filed (l.filed, as the Suite
  // speed box reads a plan's: filedOf()) of a pattern still proposed), the texts typed and the reasons to dismiss, kept
  // until another scan is the newest.
  // With the self-heal triage: the entries checked to move up to harm (harm) and to drop (drop), at first those of the
  // scan's own harm lines and all stale entries, plus entries moved or dropped here and the clusters batched here.
  function picks(l) {
    if (!S.psPick || S.psPick.id !== l.id) {
      const open = (c) => { const s = stored(c.pattern); return !filedOf(l, c.n) && (!s || s.status === 'proposed'); };
      S.psPick = { id: l.id, cards: new Set(cardsOf(l).filter(open).map((c) => c.n)), edits: new Map(), why: new Map(),
        harm: new Set(healRows(l, 'promoteHarm').filter((x) => x.own).map((x) => x.id)),
        drop: new Set(healRows(l, 'dropStale').map((x) => x.id)), done: new Set(), reply: {}, batched: new Set() };
    }
    return S.psPick;
  }
  // The entries of a triage list k (promoteHarm or dropStale) of scan l: its own lines' (own), then those of its
  // dossier's selfHeals that they do not name, each id once. An entry both name keeps the line's fields over the
  // dossier's: the dossier's alone (file, line, the keptId of a duplicate) still show.
  function healRows(l, k) {
    const by = new Map(), sh = obj(l.selfHeals) || {};
    [[l[k], true], [sh[k], false]].forEach(([xs, own]) => list(xs).forEach((x) => {
      if (!obj(x) || typeof x.id !== 'string') return;
      const was = by.get(x.id);
      by.set(x.id, was ? { ...x, ...was } : { ...x, own });
    }));
    return Array.from(by.values());
  }
  function openRows(l, kind, pk, entries) {
    const open = new Set(list(entries));
    return healRows(l, kind === 'harm' ? 'promoteHarm' : 'dropStale').filter((x) => open.has(x.id) && !pk.done.has(x.id));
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
    return [h('p', 'tests-fact tests-patterns-mark', mark), h('p', 'tests-fact tests-patterns-eff', effLine(t))];
  }
  // What the landed patterns did, in words, from the tracked entries t: of those counted (numbers on both sides,
  // sidesOf(): a count the time limit ended is not one), how many are Lower after.
  function effLine(t) {
    const c = t.filter((x) => typeof x.outcome === 'string' && sidesOf(x));
    return c.length ? `Lower after: ${c.filter((x) => x.outcome === 'Lower after').length} of ${plural(c.length, 'counted landed pattern', 'counted landed patterns')}.` : 'No landed pattern has a count after it yet.';
  }
  // The sides {b, a} of the tracked entry t, each {hits, exposed}; null when either has no numbers.
  function sidesOf(t) {
    const side = (s) => (obj(s) && num(s.hits) !== null && num(s.exposed) !== null ? s : null);
    const b = side(t.before), a = side(t.after);
    return b && a ? { b, a } : null;
  }
  // The mode, with its path or range typed, and the model of this run.
  function form() {
    const h = S.ctx.h, f = S.psForm, mode = h('div', 'tests-act-row tests-patterns-mode');
    mode.append(h('span', 'board-label', 'Scan'), seatSelect('pattern-mode', 'Scan mode', MODES, f.mode, (x) => { f.mode = x; draw(); }));
    if (f.mode === 'area') mode.append(field('pattern-area', 'Area or file: a path of the project', f.area, (v) => { f.area = v; }, { placeholder: 'src/', max: 200 }));
    if (f.mode === 'diff') mode.append(field('pattern-diff', 'Diff scan: base..head or a commit SHA', f.diff, (v) => { f.diff = v; }, { placeholder: 'base..head', max: 120 }));
    const src = h('div', 'tests-act-row tests-patterns-source');
    src.append(filled('span', 'board-label', 'Source', null), seatSelect('pattern-source', 'Source of this scan', SOURCES, sourceOf(f), (x) => { f.source = x; }));
    const clis = Object.keys(obj(S.d.clis) || {}), seat = tmodel(), model = h('div', 'tests-act-row tests-patterns-model');
    model.append(h('span', 'board-label', 'Model'), seatSelect('pattern-cli', 'CLI of this scan', [['', seat ? `Tests model (${seat.cli} · ${seat.model})` : 'Tests model']].concat(clis.map((c) => [c, c])), f.cli,
      (x) => { Object.assign(f, { cli: x, model: x ? modelsOf(x)[0] || '' : '', effort: x ? effortFor(x, f.effort) : '' }); draw(); }));
    if (f.cli) {
      const ms = modelsOf(f.cli);
      model.append(ms.includes(f.model) ? seatSelect('pattern-model', 'Model of this scan', ms.map((m) => [m, m]), f.model, (x) => { f.model = x; })
        : field('pattern-model', 'Model of this scan, not listed', f.model, (v) => { f.model = v; }, { placeholder: `a ${f.cli} model`, max: 192 }),
      seatSelect('pattern-effort', 'Effort of this scan', effortsOf(f.cli).map((e) => [e, e]), f.effort, (x) => { f.effort = x; }));
    }
    return [mode, src, model];
  }
  // The flags of Run scan, or why it cannot start (a string). A path or range typed goes as typed: the build machine
  // checks it (dashboard_server_patterns.py) and its refusal shows under Run scan (runRow()).
  function scanArgs() {
    const f = S.psForm, out = [], area = f.area.trim(), diff = f.diff.trim(), m = f.model.trim();
    if (f.mode === '30d' || f.mode === 'all') out.push('--since', f.mode);
    if (f.mode === 'area') { if (!area) return 'type the area or file to scan.'; out.push('--since', 'all', '--area', area); }
    if (f.mode === 'diff') { if (!diff) return 'type the range (base..head) or the commit SHA to scan.'; out.push('--diff', diff); }
    out.push('--source', sourceOf(f));
    if (f.cli) {
      if (!MODEL.test(m) || !f.effort) return `pick a model and an effort of ${f.cli} for this scan.`;
      out.push('--model', `${f.cli}:${m}:${f.effort}`);
    }
    return out;
  }
  // Run scan's state from its click until the data shows the scan (#2680), kept on this page alone: S.psSent, by the
  // project it was sent for, {at: the click's ms, state: sending, started or refused, text: the answer or why,
  // took: the ms the started answer came}. Sending and started show the live box at once (sentBox()); a refusal shows
  // under Run scan, and not in the panel's note. It goes when the data shows the scan running, or a scan of the store
  // begun at or after the click's second (one that ran and ended between two refreshes: the store keeps whole seconds); a
  // started scan not shown so LATE_MS after its answer gives Run scan back with a line that says so. Each project keeps
  // its own: another shows none of it, and keeps it for a switch back. Bug: a switch away and back, or a scan sent in
  // the other project meanwhile, dropped it.
  const LATE_MS = 5 * 60 * 1000;
  const late = (s) => s.state === 'started' && S.ctx.now() - s.took >= LATE_MS;
  function sent(a) {
    const repo = S.d.repo, s = S.psSent.get(repo), l = latest(), t = l && typeof l.start === 'string' ? Date.parse(l.start) : NaN;
    // A send that went out with nothing (send() refuses one while another is busy) leaves sending with nothing busy.
    // An answer for another project still sets started or refused here (Run scan's send() runs its callbacks for any).
    if (s && (a || (s.state === 'started' && t >= Math.floor(s.at / 1000) * 1000) || (s.state === 'sending' && !S.busy))) S.psSent.delete(repo);
    return S.psSent.get(repo) || null;
  }
  function runRow(s) {
    const h = S.ctx.h, row = h('div', 'tests-act-row'), can = !!(S.psForm.cli || tmodel());
    const b = button('Run scan', 'btn-primary', 'pattern-run', 'Run scan', () => {
      const args = scanArgs(), at = S.ctx.now(), repo = S.d.repo, back = (state, text) => { S.psSent.set(repo, { at, state, text, took: S.ctx.now() }); };
      if (typeof args === 'string' || S.busy) { back('refused', typeof args === 'string' ? args : WAIT); draw(); return; }
      back('sending', '');
      // A refresh with the same data draws nothing, so the line of a scan not shown LATE_MS on is drawn by a timer.
      const wait = () => { const s = S.psSent.get(repo); setTimeout(() => { if (S.psSent.get(repo) === s) draw(); }, LATE_MS); };
      // The refusal shows under Run scan alone: no gives send() an empty note in place of its "Not done:".
      send('pattern-scan', args, (t) => `Started: ${NAME}. ${t.replace(/^conveyor: /, '')}`.trim(), (t) => { back('started', t.replace(/^conveyor: /, '')); wait(); },
        (no, lost, came) => { back(came ? 'started' : 'refused', came ? CAME : no); if (came) wait(); return ''; }, true);
    });
    b.disabled = !can;
    window.DASH_APP.update.adminOnly(b);
    row.append(b, h('span', 'board-from', can ? 'A session reads the commits, finds the bugs that come back and proposes cards to stop them. It changes nothing.'
      : `${NO_SEAT} Or pick a CLI, a model and an effort for this scan.`));
    if (!s) return [row];
    return [row, filled('p', 'tests-fact tests-refused', s.state === 'refused' ? `Not started: ${s.text}`
      : `The build machine took the scan at ${S.ctx.stamp(s.took)}, but the Board has not shown it running.`, null)];
  }
  // Run scan sent and not yet shown in the data: runBox()'s look, with a bar that goes on, and the build machine's answer.
  function sentBox(s) {
    const h = S.ctx.h, el = h('div', 'tests-box tests-patterns-live'), head = h('div', 'tests-box-head');
    head.append(h('span', 'board-label', NAME), progress(`${s.state === 'sending' ? 'Sending' : 'Started'}: ${NAME}`));
    if (s.state === 'sending') head.append(h('span', 'board-from', SENDING));
    el.append(head);
    if (s.state === 'started') el.append(h('pre', 'tests-out', 'Started. Select Show output when the log is ready.'), ...(s.text ? [filled('p', 'board-from', s.text, null)] : []));
    return el;
  }
  // A scan that runs or waits: a bar of its time used, Show output, Stop and Copy.
  function runBox(a) {
    const h = S.ctx.h, el = h('div', 'tests-box tests-patterns-live'), head = h('div', 'tests-box-head'), btns = h('div', 'tests-box-btns');
    const text = S.texts.get(a.id) || '';
    el.dataset.id = a.id;
    head.append(h('span', 'board-label', NAME), ...actNow(a, false));
    const out = a.hasText && !text ? S.showOutput(a) : h('pre', 'tests-out', text || 'Started. No output yet.');
    out.setAttribute('aria-live', 'polite');
    btns.append(button(S.stopping.has(a.id) ? 'Stopping…' : 'Stop', 'btn-quiet', 'pattern-stop', `Stop: ${NAME}`,
      () => send('pattern-scan', ['stop', a.id], (t) => `Stop sent: ${NAME}. ${t}`, () => S.stopping.add(a.id))));
    if (text) btns.append(button('Copy', 'btn-quiet', 'pattern-copy', `Copy the text: ${NAME}`, () => copy(text)));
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
  // A card: its checkbox, title, proof, its note under them (a RULE like a rule the project has: psnotes(),
  // lib/patternscan.sh; drawn as Run scan's refusal line is), text (as fill draws it), and its editor; a card filed (filedOf()) or of a
  // dismissed or closed pattern (gone()) can be neither chosen nor edited, as the build machine refuses to file it.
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
    if (typeof c.note === 'string' && c.note.trim()) li.append(filled('p', 'tests-fact tests-patterns-note', c.note, repo));
    li.append(S.ctx.textRows(cur.body, 'why-block tests-patterns-body', `Copy the text of card ${c.n}`));
    if (!no) li.append(editor(c, pk, { cls: 'tests-patterns', act: 'pattern-card', max: BODY_MAX }));
    return li;
  }
  // A pattern's state in the store, as a chip: filed (with its issue or card), dismissed or closed (with the
  // reason, as fill draws it: its code spans as code).
  function statusEls(p, repo) {
    const s = stored(p.id), st = s ? s.status : 'proposed';
    if (st === 'filed') return [S.ctx.chip(s.filedIssue === null || s.filedIssue === undefined ? 'Filed' : `Filed as ${typeof s.filedIssue === 'number' ? `#${s.filedIssue}` : s.filedIssue}`, 'info')];
    if (st !== 'dismissed' && st !== 'closed') return [];
    const r = st === 'closed' ? s.closedReason : s.dismissReason;
    const why = typeof r === 'string' && r.trim() ? S.ctx.text.fill(S.ctx.h('span', 'tests-patterns-why'), r, repo, new Set(), 'notes') : null;
    return [S.ctx.chip(st === 'closed' ? 'Closed' : 'Dismissed', 'quiet'), ...(why ? [' ', why] : [])];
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
  // The chip text of a pattern of the scan whose MATCH line was matched (matchProof {shows, of}, lib/patternscan.sh
  // psmatches()): "Matches <n> of <m> proof commits"; null for any other pattern or a matchProof it does not read.
  function matchText(p) {
    const m = obj(p.matchProof), n = m && num(m.shows), of = m && num(m.of);
    return n === null || of === null ? null : `Matches ${n} of ${of} proof commits`;
  }
  // The Also fits part of a pattern (alsoFits {hits, commits, days, partial, head, sample}, tools/detectors.py also(),
  // kept on the pattern by lib/patternscan.sh psmatches()): {line, sample}, the line "Also fits <hits> of the <commits>
  // commits through <short head> (<days> days)" or, with 0 hits, "Fits no other commit of the <commits> through ...",
  // ending ", stopped at the time limit" when partial; sample, its entries {sha, file, line} that read. null for
  // alsoFits null (no detector, or no commit read) or one it does not read.
  function alsoFits(p) {
    const a = obj(p.alsoFits), hits = a && num(a.hits), n = a && num(a.commits), days = a && num(a.days);
    if (hits === null || n === null || days === null || typeof a.head !== 'string' || !SHA.test(a.head)) return null;
    const at = `through ${a.head.slice(0, 7)} (${plural(days, 'day', 'days')})${a.partial === true ? ', stopped at the time limit' : ''}`;
    const sample = list(a.sample).filter((x) => obj(x) && typeof x.sha === 'string' && SHA.test(x.sha) && typeof x.file === 'string' && x.file && num(x.line) !== null);
    return { line: hits ? `Also fits ${hits} of the ${n} commits ${at}` : `Fits no other commit of the ${n} ${at}`, sample };
  }
  // The Also fits list under a pattern's cards: its line, then each sample entry as its short SHA (linked as a proof
  // commit is, proofEl()) and its `file:line` as code, a link to that line at the sample's own commit (codeEl(), ref
  // the sample's sha: the line may have moved or gone at HEAD); null with no Also fits part.
  function alsoPart(p, repo) {
    const a = alsoFits(p);
    if (!a) return null;
    const ul = S.ctx.h('ul', 'tests-list tests-patterns-also');
    ul.dataset.item = 'also';
    ul.append(filled('li', 'board-from', a.line, repo));
    a.sample.forEach((x) => {
      const li = S.ctx.h('li', 'tests-patterns-also-hit');
      li.append(proofEl(x.sha, repo), ' ', S.ctx.text.codeEl(repo, `${x.file}:${x.line}`, new Set([x.file]), 'tests-patterns-proof', x.sha).el);
      ul.append(li);
    });
    return ul;
  }
  function patternRow(l, p, cs, pk, repo) {
    const h = S.ctx.h, li = h('li', 'tests-patterns-pattern'), per = num(p.baselinePerWeek), st = statusEls(p, repo);
    li.dataset.item = `pattern:${p.id}`;
    const said = h('span', 'tests-patterns-summary');
    S.ctx.text.fill(said, `\`${p.target}\`: ${p.summary}`, repo, new Set(), 'notes');
    li.append(S.ctx.chip(String(p.severity), TONE[p.severity] || 'quiet'), ' ', S.ctx.chip(per === null ? 'Recurs: not known' : `Recurs ${per} a week`, 'info'), ' ', said);
    if (st.length) li.append(' ', ...st);
    const m = matchText(p);
    if (m) li.append(' ', S.ctx.chip(m, 'ok'));
    if (!gone(p.id)) li.append(dismissRow(l, p, pk));
    const mine = cs.filter((c) => c.pattern === p.id);
    if (mine.length) { const ul = h('ul', 'tests-list tests-patterns-cards'); mine.forEach((c) => ul.append(cardRow(l, c, pk, repo))); li.append(ul); }
    const also = alsoPart(p, repo);
    if (also) li.append(also);
    return li;
  }
  // ---- the self-heal triage of a scan that read the self-heals ----
  const filled = (tag, cls, s, repo) => S.ctx.text.fill(S.ctx.h(tag, cls), s, repo, new Set(), 'notes');
  // A button of the triage, its words as fill draws them; with ask (drawn by fill too), it acts on a second click
  // (ctx.twice, tier spend or final) for the entries ids of the button at slot (the scan and the kind, or the cluster).
  // The Tests page keeps a button's node from one draw to the next with the listeners of its first draw (PLACE,
  // parts/tests-rows.js), and shows the new copy's words: so a first click is kept in S.psArmed, one a slot: the
  // entries it was for and the end of its window. Each draw of the slot takes it out, and only a draw for the same
  // entries in that window arms its copy up to the same end: so the words shown and the kept node's armed click always
  // agree, and a draw for other entries ends the first click for good (checking an entry, then unchecking it, does not
  // bring it back). slot and ids are the node's key there too (data-item), so other entries get a new button.
  function act2(text, act, label, go, ask, tier, slot, ids = '') {
    const b = S.ctx.text.fill(button('', 'btn-quiet', act, label, ask ? null : go), text, null, new Set(), 'notes');
    if (!ask) return b;
    const arm = `${slot}:${ids}`, was = S.psArmed.get(slot);
    b.dataset.arm = arm; b.dataset.item = `arm:${arm}`;
    S.psArmed.delete(slot);
    S.ctx.twice(b, tier, S.ctx.text.fill(document.createDocumentFragment(), ask, null, new Set(), 'notes'), () => { S.psArmed.delete(slot); go(); });
    b.addEventListener('click', () => { if (b.dataset.armed !== undefined) S.psArmed.set(slot, { arm, end: Number(b.dataset.armEnd) }); });
    if (was && was.arm === arm && was.end > Date.now()) { b.dataset.armEnd = String(was.end); b.click(); }
    return b;
  }
  // heals [kind, <id>...] of the ids, in requests of at most the ids the build machine takes (DASH_APP.healsMax), one
  // after another; the first refusal stops the rest. Each entry a request took is marked done at once.
  function healsSend(kind, ids, o, pk) {
    const max = window.DASH_APP.healsMax[kind], said = [];
    const go = (i) => {
      const xs = ids.slice(i, i + max);
      pk.reply[kind] = [...said, 'Sending…'].join(' ');
      send('heals', [kind, ...xs], (t) => `${o.did}: ${said.join('; ') || t}`, (t) => {
        said.push(t.replace(/\n/g, ' '));
        pk.reply[kind] = said.join('; ');
        xs.forEach((id) => pk.done.add(id));
        if (i + max < ids.length) go(i + max);
      }, (why, lost, came) => {
        pk.reply[kind] = [...said, came ? CAME : `Not done: ${why}`].join(' ');
      });
    };
    go(0);
  }
  const HEALS = {
    harm: { head: 'Promote to harm', act: 'pattern-harm-move', tier: 'spend', box: 'Move up to harm', did: 'Moved up to harm',
      what: 'Self-heals that are real bugs. Each one you move up gets its own follow-up card at once (`conveyor.sh heals harm`).',
      none: 'No self-heal from this scan is open to move up to harm.', label: (n) => `Move ${n} up to harm`, ask: (n) => `Click again to move ${n} up to harm` },
    drop: { head: 'Drop stale / duplicate', act: 'pattern-drop-now', tier: 'final', box: 'Drop', did: 'Dropped',
      what: 'Self-heals whose file is gone, whose quoted line is gone, or that repeat a newer entry on the same line (`conveyor.sh heals drop`). A drop cannot be undone.',
      none: 'No stale or duplicate self-heal from this scan is open.', label: (n) => `Drop ${n} stale/duplicate`, ask: (n) => `Click again to drop ${n} now` },
  };
  function healRow(x, kind, pk, repo) {
    const h = S.ctx.h, li = h('li', 'tests-patterns-heal'), box = h('input'), set = pk[kind];
    const tag = kind === 'harm' ? x.severity : x.kind, kept = typeof x.keptId === 'string' ? `The newer entry \`${x.keptId}\` stays.` : null;
    const where = typeof x.file === 'string' && x.file ? `\`${x.file}${num(x.line) !== null ? `:${x.line}` : ''}\`` : null;
    li.dataset.item = `${kind}:${x.id}`;
    box.type = 'checkbox'; box.dataset.act = `pattern-${kind}`; box.setAttribute('aria-label', `${HEALS[kind].box}: ${x.id}`);
    box.checked = set.has(x.id);
    box.addEventListener('change', () => { if (box.checked) set.add(x.id); else set.delete(x.id); draw(); });
    li.append(box, ' ', filled('span', 'tests-patterns-heal-id', `\`${x.id}\``, repo));
    if (typeof tag === 'string') li.append(' ', S.ctx.chip(tag, kind === 'harm' ? TONE[tag] || 'quiet' : 'quiet'));
    const said = [where, typeof x.reason === 'string' ? x.reason : null, kept].filter(Boolean).join(' ');
    if (said) li.append(' ', filled('span', 'tests-patterns-summary', said, repo));
    return li;
  }
  // Promote to harm or Drop stale / duplicate: its entries, and its button, which acts on the second click for the
  // entries checked at the first (data-arm: the scan, the kind and the ids).
  function healPart(l, kind, pk, repo) {
    const h = S.ctx.h, o = HEALS[kind], rows = openRows(l, kind, pk, S.d.healsOpen), ul = h('ul', `tests-list tests-patterns-${kind}`);
    ul.dataset.item = `triage:${kind}`;
    const none = Array.isArray(S.d.healsOpen) ? o.none : 'The snapshot has no list of open self-heals.';
    ul.append(filled('li', 'board-label', o.head, repo), filled('li', 'board-from', rows.length ? o.what : none, repo));
    rows.forEach((x) => ul.append(healRow(x, kind, pk, repo)));
    if (!rows.length && !pk.reply[kind]) return ul;
    const sel = rows.filter((x) => pk[kind].has(x.id)).map((x) => x.id), words = o.label(sel.length);
    const b = act2(words, o.act, words, () => { if (sel.length) healsSend(kind, sel, o, pk); }, o.ask(sel.length), o.tier, `${l.id}:${kind}`, sel.join(','));
    if (!sel.length || S.busy) b.disabled = true;
    const li = h('li', 'tests-act-row');
    li.dataset.item = `${kind}-act`;
    li.append(b);
    const status = filled('span', 'board-from', pk.reply[kind] || '', repo);
    status.setAttribute('role', 'status');
    li.append(status);
    ul.append(li);
    return ul;
  }
  // Whether a root-cause cluster c is already batched (in-memory pk.batched, or every entry of c is already held/fixed
  // by a batch card in the snapshot's healsBatched) and which of its ids stay open to send.
  function clusterState(c, pk, batched) {
    const ids = list(c && c.ids).filter((x) => typeof x === 'string');
    if (pk && pk.batched && pk.batched.has(c && c.id)) return { done: true, openIds: [] };
    const held = obj(batched);
    const openIds = held ? ids.filter((id) => !Object.prototype.hasOwnProperty.call(held, id)) : ids;
    return { done: ids.length > 0 && openIds.length === 0, openIds };
  }
  // Root-cause clusters: each CLUSTER-BATCH line, with File prevention card (the cards cs, of the tiers, not filed whose PROOF
  // cites an entry of it) or else Batch-fix cluster, on a second click (batch cards of its entries, in its area, - for
  // multi: heals batch puts at most rules.batchsize entries in a card, healsbatchmax() in lib/heals.sh, so a large cluster files more than one).
  function clusterPart(l, cs, pk, repo) {
    const h = S.ctx.h, ul = h('ul', 'tests-list tests-patterns-clusters'), batched = obj(S.d && S.d.healsBatched);
    const xs = list(l.clusterBatches).filter((c) => obj(c) && typeof c.id === 'string' && typeof c.area === 'string' && Array.isArray(c.ids));
    const families = list(l.selfHeals && l.selfHeals.clusters);
    ul.dataset.item = 'triage:clusters';
    ul.append(filled('li', 'board-label', 'Root-cause clusters', repo));
    // Family samples are evidence, not a list of ids approved for a batch.
    families.forEach((c) => ul.append(filled('li', 'tests-patterns-family',
      `\`${c.id}\`: ${plural(c.count, 'entry', 'entries')} in ${plural(c.areaCount, 'area', 'areas')}`, repo)));
    ul.append(filled('li', 'board-from', xs.length
      ? 'Self-heals with one root cause, in one area or more. File the scan\'s card that prevents the cause, or batch cards that fix the entries (`conveyor.sh heals batch`).'
      : 'The scan proposed no batch.', repo));
    xs.forEach((c) => {
      const li = h('li', 'tests-patterns-cluster'), ids = c.ids.filter((x) => typeof x === 'string'), multi = c.area === 'multi';
      const cause = typeof c.cause === 'string' ? `: ${c.cause}` : '';
      const st = clusterState(c, pk, batched);
      li.dataset.item = `cluster:${c.id}`;
      li.append(S.ctx.chip(plural(ids.length, 'entry', 'entries'), 'info'), ' ',
        filled('span', 'tests-patterns-summary', `\`${c.id}\`, ${multi ? 'many areas' : `area \`${c.area}\``}${cause}`, repo), ' ',
        filled('span', 'board-from', ids.map((x) => `\`${x}\``).join(' '), repo));
      const prev = cs.filter((k) => !gone(k.pattern) && !filedOf(l, k.n) && list(k.proof).some((x) => ids.includes(x)));
      if (prev.length) {
        li.append(' ', act2('File prevention card', 'pattern-cluster-file', `File the ${plural(prev.length, 'card', 'cards')} that prevent ${c.id}`, () => fileCards(l, pk, prev, 'pattern-scan-file')));
      } else if (st.done) {
        li.append(' ', S.ctx.chip('Batch cards filed', 'ok'));
      } else {
        const sendIds = st.openIds;
        li.append(' ', act2('Batch-fix cluster', 'pattern-cluster-batch', `File batch cards of the ${plural(sendIds.length, 'entry', 'entries')} of ${c.id}`,
          () => send('heals', ['batch', multi ? '-' : c.area, ...sendIds], (t) => `Batch cards filed: ${t.replace(/\n/g, ' ')}`, () => pk.batched.add(c.id)),
          `Click again to file batch cards of ${plural(sendIds.length, 'entry', 'entries')}`, 'spend', `${l.id}:batch:${c.id}`, sendIds.join(',')));
      }
      ul.append(li);
    });
    return ul;
  }
  // Escalation radar: the self-heals moved up to harm before, by area, file and family (the dossier's escalationRadar).
  function radarPart(sh, repo) {
    const h = S.ctx.h, ul = h('ul', 'tests-list tests-patterns-radar'), r = obj(sh && sh.escalationRadar), n = r ? num(r.count) : null;
    ul.dataset.item = 'triage:radar';
    ul.append(filled('li', 'board-label', 'Escalation radar', repo));
    if (!n) { ul.append(filled('li', 'board-from', 'No self-heal was moved up to harm before.', repo)); return ul; }
    ul.append(filled('li', 'board-from', `${plural(n, 'self-heal was', 'self-heals were')} moved up to harm before. The scan puts the patterns of these places first.`, repo));
    [['areas', 'area', 'Areas'], ['files', 'file', 'Files'], ['families', 'family', 'Families']].forEach(([k, f, words]) => {
      const xs = list(r[k]).filter((x) => obj(x) && typeof x[f] === 'string' && num(x.count) !== null);
      if (!xs.length) return;
      const li = h('li', 'tests-patterns-radar-row');
      li.dataset.item = `radar:${k}`;
      li.append(filled('span', 'board-label', words, repo), ...xs.flatMap((x) => [' ', filled('span', 'tests-patterns-radar-hit', `\`${x[f]}\`: ${x.count}`, repo)]));
      ul.append(li);
    });
    return ul;
  }
  // The four triage parts, for a scan that read the self-heals: its dossier has selfHeals, or its text gave a triage line.
  function triage(l, cs, pk, repo) {
    const sh = obj(l.selfHeals);
    if (!sh && !['promoteHarm', 'dropStale', 'clusterBatches'].some((k) => list(l[k]).length)) return [];
    return [healPart(l, 'harm', pk, repo), healPart(l, 'drop', pk, repo), clusterPart(l, cs, pk, repo), radarPart(sh, repo)];
  }
  function drawer(l) {
    const h = S.ctx.h, d = h('details', 'tests-patterns-drawer'), pk = picks(l);
    // A pattern the store holds as closed or landed is in no tier and not counted: the Closed patterns fold
    // (closedPart()) or the Landed patterns table (landed()) lists it.
    const pats = openOf(patternsOf(l), ps().patterns), cs = cardsOf(l), repo = S.ctx.text.repoOf({ repoUrl: S.d.repoUrl });
    const shown = cs.filter((c) => pats.some((p) => p.id === c.pattern)), day = dayOf(l.start || l.end);
    // Closed by the reader stays closed (S.psShut, by project and scan), whatever view is drawn between: the drawer of
    // another view's draw is gone from the page, so the page cannot hold that choice. The scan is read from the drawer
    // at the toggle (data-shut): a redraw for a newer scan keeps this node, with that draw's attributes but this listener.
    const shut = `${S.d.repo}\n${l.id}`;
    d.open = !S.psShut.has(shut); d.dataset.shut = shut;
    d.addEventListener('toggle', () => { const k = d.dataset.shut; if (d.open) S.psShut.delete(k); else S.psShut.add(k); });
    // The summary of each pattern is the scan model's text, with the counts the engine read as the scan started (its
    // dossier, before the model runs): the line says the day of start, not of end, for a scan that ran past midnight.
    d.append(h('summary', null, `Scan of ${S.ctx.when(l.end || l.start)}: ${plural(pats.length, 'pattern', 'patterns')}, ${plural(shown.length, 'card', 'cards')}.${day ? ` The counts in each pattern are of ${day}.` : ''}`));
    const none = noneText(patternsOf(l), pats);
    if (none) d.append(h('p', 'board-from', none));
    // Each of the six tiers shows, a tier with no pattern with a line that says so.
    TIERS.forEach(([tier, words]) => {
      const xs = pats.filter((p) => p.tier === tier);
      const ul = h('ul', 'tests-list tests-patterns-tier');
      ul.dataset.item = `tier:${tier}`;
      ul.append(h('li', 'board-label', words));
      if (!xs.length) ul.append(h('li', 'board-from tests-patterns-none', 'No patterns in this tier.'));
      xs.forEach((p) => ul.append(patternRow(l, p, cs, pk, repo)));
      d.append(ul);
    });
    const sel = toFile(l, shown, pk.cards);
    const file = button(`File ${sel.length} selected ${sel.length === 1 ? 'card' : 'cards'}`, 'btn-primary', 'pattern-file', `File the ${sel.length} cards selected`,
      () => fileCards(l, pk, sel, 'pattern-scan-file'));
    file.disabled = !sel.length;
    window.DASH_APP.update.adminOnly(file);
    // The clusters' File prevention card files only cards of the tiers' patterns (shown), as File selected cards does.
    d.append(file, ...triage(l, shown, pk, repo));
    return d;
  }
  // The Recurrence text and the Outcome chip {rate, word, tone} of the landed pattern x of the store, from its tracked
  // entry t (pssnap()), or none: a count gives "<hits> of <exposed> commits before, <hits> of <exposed> after" and its
  // outcome (commitaudit.py landed()); a count the time limit ended, that state and no numbers; a record kept with only
  // the old rates a week, those rates as an estimate. With no t: Waiting for commits while a scan can count its
  // signature, else Not measured (no signature, or one a scan found it counts no commits of: signatureKnown false,
  // psstore(), such as the typo raw-fsyn).
  function landedRow(t, x) {
    const named = typeof x.signature === 'string' && x.signature !== '', sig = named && x.signatureKnown !== false;
    if (t && typeof t.outcome === 'string') {
      const s = sidesOf(t);
      return { rate: s ? `${s.b.hits} of ${s.b.exposed} commits before, ${s.a.hits} of ${s.a.exposed} after` : 'No numbers: the count was ended',
        word: t.outcome, tone: { 'Lower after': 'ok', 'Not lower after': 'warn' }[t.outcome] || 'quiet' };
    }
    if (t && obj(t.estimate)) return { rate: `Before → After: ${t.estimate.baselinePerWeek} → ${t.estimate.afterPerWeek} a week, estimate`, word: 'Estimate', tone: 'quiet' };
    if (sig) return { rate: 'Before → After: no count yet', word: 'Waiting for commits', tone: 'quiet' };
    return { rate: named ? 'Before → After: no scan counts its signature' : 'Before → After: no signature to count', word: 'Not measured', tone: 'quiet' };
  }
  // Each landed pattern of the store (landedRow()): a table of Pattern, Summary, Recurrence and Outcome, which says so
  // when no pattern has landed.
  function landed() {
    const h = S.ctx.h, xs = list(ps().patterns).filter((x) => obj(x) && typeof x.id === 'string' && x.status === 'landed');
    const box = h('div', 'tests-patterns-landed'), tbl = h('table', 'tests-table'), head = h('tr'), thead = h('thead'), body = h('tbody');
    box.dataset.item = 'landed';
    ['Pattern', 'Summary', 'Recurrence', 'Outcome'].forEach((x) => { const th = h('th', null, x); th.scope = 'col'; head.append(th); });
    if (!xs.length) {
      const td = h('td', 'board-from', 'No landed patterns measured yet.');
      td.colSpan = 4;
      body.appendChild(h('tr')).append(td);
    }
    xs.forEach((x) => {
      const tr = h('tr', 'tests-patterns-after'), out = h('td');
      const { rate, word, tone } = landedRow(tracked().find((y) => y.id === x.id), x);
      tr.dataset.item = `landed:${x.id}`;
      out.append(S.ctx.chip(word, tone));
      tr.append(filled('td', null, `\`${x.id}\``, null), filled('td', 'tests-patterns-summary', typeof x.summary === 'string' ? x.summary : '', null), h('td', null, rate), out);
      body.append(tr);
    });
    thead.append(head); tbl.append(thead, body);
    box.append(h('p', 'board-label', `Landed patterns (${xs.length})`), tbl);
    return box;
  }

  // The Closed patterns fold, under the scan's tiers (closedOf()): a row a closed pattern of the store, with its id, tier
  // and severity, its summary and "Closed <date>: <reason>"; no checkbox or button, as the build machine files no card
  // of it. Closed at the start; one the reader opened stays open across a redraw (S.psFold, by project, read from
  // data-fold at the toggle, as drawer() keeps S.psShut). Null when the store has no closed pattern.
  function closedPart() {
    const h = S.ctx.h, xs = closedOf(ps().patterns);
    if (!xs.length) return null;
    const d = h('details', 'tests-patterns-drawer'), ul = h('ul', 'tests-list tests-patterns-closed'), repo = S.ctx.text.repoOf({ repoUrl: S.d.repoUrl });
    d.dataset.item = 'closed'; d.dataset.fold = S.d.repo; d.open = S.psFold.has(S.d.repo);
    d.addEventListener('toggle', () => { const k = d.dataset.fold; if (d.open) S.psFold.add(k); else S.psFold.delete(k); });
    d.append(h('summary', null, `Closed patterns (${xs.length})`), ul);
    xs.forEach((x) => {
      const li = h('li', 'tests-patterns-pattern'), why = typeof x.closedReason === 'string' && x.closedReason.trim() ? x.closedReason : 'no reason given';
      li.dataset.item = `closed:${x.id}`;
      li.append(filled('span', 'tests-patterns-heal-id', `\`${x.id}\``, repo));
      if (typeof x.tier === 'string') li.append(' ', S.ctx.chip(x.tier, 'quiet'));
      if (typeof x.severity === 'string') li.append(' ', S.ctx.chip(x.severity, TONE[x.severity] || 'quiet'));
      if (typeof x.summary === 'string' && x.summary) li.append(' ', filled('span', 'tests-patterns-summary', x.summary, repo));
      li.append(filled('p', 'tests-fact tests-patterns-why', `Closed ${dayOf(x.closedAt) || 'on a day not known'}: ${why}`, repo));
      ul.append(li);
    });
    return d;
  }
  // The Earlier patterns fold, under the scan's drawer (earlierOf()): a row a pattern of the store that the newest
  // scan l does not give, with its id, tier, severity and status, its summary and a line of its status: "Last given by
  // a scan of <date>" (writtenAt) for a proposed one, "Filed as <issue>" or "Dismissed: <reason>". Closed at the start
  // and kept open across a redraw as the Closed patterns fold is (S.psFold). Null when there is no such pattern.
  function earlierPart(l) {
    const h = S.ctx.h, xs = earlierOf(l, ps().patterns);
    if (!xs.length) return null;
    const d = h('details', 'tests-patterns-drawer'), ul = h('ul', 'tests-list tests-patterns-earlier'), repo = S.ctx.text.repoOf({ repoUrl: S.d.repoUrl });
    d.dataset.item = 'earlier'; d.dataset.fold = `${S.d.repo}\nearlier`; d.open = S.psFold.has(d.dataset.fold);
    d.addEventListener('toggle', () => { const k = d.dataset.fold; if (d.open) S.psFold.add(k); else S.psFold.delete(k); });
    d.append(h('summary', null, `Earlier patterns (${xs.length})`), ul);
    xs.forEach((x) => {
      const li = h('li', 'tests-patterns-pattern'), ref = typeof x.filedIssue === 'number' ? `#${x.filedIssue}` : x.filedIssue;
      const why = typeof x.dismissReason === 'string' && x.dismissReason.trim() ? x.dismissReason : 'no reason given';
      li.dataset.item = `earlier:${x.id}`;
      li.append(filled('span', 'tests-patterns-heal-id', `\`${x.id}\``, repo));
      if (typeof x.tier === 'string') li.append(' ', S.ctx.chip(x.tier, 'quiet'));
      if (typeof x.severity === 'string') li.append(' ', S.ctx.chip(x.severity, TONE[x.severity] || 'quiet'));
      li.append(' ', S.ctx.chip(x.status, 'quiet'));
      if (typeof x.summary === 'string' && x.summary) li.append(' ', filled('span', 'tests-patterns-summary', x.summary, repo));
      const line = x.status === 'dismissed' ? `Dismissed: ${why}` : x.status === 'filed' ? `Filed as ${typeof ref === 'string' && ref ? ref : 'an issue not known'}`
        : `Last given by a scan of ${dayOf(x.writtenAt) || 'a day not known'}. The newest scan does not give it.`;
      li.append(filled('p', 'tests-fact tests-patterns-why', line, repo));
      ul.append(li);
    });
    return d;
  }

  function patternsPart() {
    // Sync open/closed choices from live drawers before building copies: a browser queues toggle as a task, so a
    // snapshot redraw arriving right after a click would otherwise overwrite the live drawer's open attribute.
    if (S.el) {
      S.el.querySelectorAll('details.tests-patterns-drawer').forEach((w) => {
        if (w.dataset.shut) { if (w.open) S.psShut.delete(w.dataset.shut); else S.psShut.add(w.dataset.shut); }
        else if (w.dataset.fold) { if (w.open) S.psFold.add(w.dataset.fold); else S.psFold.delete(w.dataset.fold); }
      });
    }
    const h = S.ctx.h, el = h('section', 'tests-patterns'), a = running(), l = latest(), s = sent(a), shut = closedPart(), early = earlierPart(l);
    el.append(h('h3', 'board-head', 'Commit patterns'), ...facts(), ...form());
    if (a) el.append(runBox(a));
    else if (s && s.state !== 'refused' && !late(s)) el.append(sentBox(s));
    else el.append(...runRow(s));
    if (l) el.append(drawer(l));
    if (early) el.append(early);
    if (shut) el.append(shut);
    el.append(landed());
    return el;
  }
  window.DASH_APP.part('tests-patterns', function (shared) {
    ({ S, num, list, obj, tests, button, say, send, actNow, copy, actions, live, tmodel, field, plural, seatSelect,
      modelsOf, effortsOf, effortFor, editor, fileCards, filedOf, MODEL, NO_SEAT, BODY_MAX, draw, progress, SENDING, WAIT, CAME } = shared);
    NAME = shared.ACTS['pattern-scan'];
    Object.assign(S, { psForm: { mode: 'incremental', source: null, area: '', diff: '', cli: '', model: '', effort: '' }, psPick: null, psArmed: new Map(), psSent: new Map(), psShut: new Set(), psFold: new Set() });
    return { patternsPart, landedRow, effLine, patternRow, openOf, closedOf, earlierOf, clusterState, openRows };
  });
})();

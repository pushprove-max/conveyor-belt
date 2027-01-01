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
// Proposals shows the latest open patterns. History lists closed and earlier patterns. Preview spec shows
// Markdown and detector samples. Only Confirm dismiss sends a reason. The filing dock sends checked cards
// (pattern-scan-file [<id>, --cards <n>,..., --edit <n> <title> <text>...], as the Suite speed box files: fileCards(),
// parts/tests-suite.js). Each landed pattern shows the hits and exposed commits before and after its card landed and
// their state (landedRow()), the time limit of a count that was ended, the old rates a week as an estimate, Waiting for
// commits (no count yet), or Not measured (no signature to count, or one no scan counts: signatureKnown false).
// A scan that read the self-heals (latest.selfHeals: its dossier's, or a triage line of its text) has four more parts in
// Self-Heal Triage (triage()): Promote to harm (its PROMOTE-HARM lines, then the dossier's promoteHarm), whose checked entries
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
  let S, pct, ROWS, num, list, obj, tests, button, say, send, actNow, copy, actions, live, tmodel, field, plural, seatSelect,
    modelsOf, effortsOf, editor, editOf, fileCards, filedOf, MODEL, NO_SEAT, BODY_MAX, draw, progress, SENDING, WAIT, CAME, NAME;
  const WHY_MAX = 300;  // a reason to dismiss, as dashboard_server.py's said_ok (MAX_SAID) takes it
  const MODES = [['incremental', 'Incremental'], ['30d', 'Last 30d'], ['all', 'All commits'], ['area', 'Area / file'], ['diff', 'Diff scan']];
  const SOURCES = [['both', 'Commits + Self-heals'], ['commits', 'Commits only'], ['selfheals', 'Self-heals only']];
  // Prevention tiers in filter order (PSTIERS, lib/patternscan.sh).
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
  // History and Landed Impact own closed and landed patterns.
  function openOf(pats, xs) {
    const shut = new Set(list(xs).filter((x) => obj(x) && ['closed', 'landed'].includes(x.status)).map((x) => x.id));
    return pats.filter((p) => !shut.has(p.id));
  }
  // The line when Proposals is empty: all, the scan's patterns, and open, those openOf() keeps. A scan whose
  // patterns are all closed or landed found patterns, so the line does not say it found none. Null when open has one.
  function noneText(all, open) {
    if (open.length) return null;
    return all.length ? 'Each pattern the scan found is closed or landed. See History or Landed Impact.'
      : 'The scan found no pattern that comes back.';
  }
  function page(box, rows, f) {
    const scope = JSON.stringify([f.tier, f.kind, f.outcome, f.query, f.sort]);
    if (scope !== f.scope) { f.scope = scope; f.start = 0; }
    f.start = Math.min(f.start, Math.max(0, Math.floor((rows.length - 1) / ROWS) * ROWS));
    const part = rows.slice(f.start, f.start + ROWS);
    if (rows.length > ROWS) box.append(verify().resultBar(f.start, part.length, rows.length, delta => {
      f.start += delta * ROWS;
      draw();
    }));
    return part;
  }

  function evidence(x, repo) {
    const details = S.ctx.h('details', 'sh-audit-evidence');
    details.append(S.ctx.h('summary', null, 'Stored evidence'));
    for (const item of [x, ...list(x.filedEvidence)]) {
      for (const key of ['ref', 'target', 'signature', 'match', 'matchGlob', 'area', 'healIds', 'baselinePerWeek']) {
        if (item?.[key] != null) details.append(filled('p', 'why-block', key + ' · ' + item[key], repo));
      }
    }
    return details;
  }
  // The closed patterns of every scan for History, newest closedAt
  // first (one with no closedAt that reads as a time last).
  function closedOf(xs) {
    const at = (x) => { const ms = typeof x.closedAt === 'string' ? Date.parse(x.closedAt) : NaN; return Number.isNaN(ms) ? -Infinity : ms; };
    return list(xs).filter((x) => obj(x) && typeof x.id === 'string' && x.status === 'closed')
      .sort((a, b) => at(b) - at(a));
  }
  // Earlier in History lists proposed, filed and dismissed patterns absent from the newest scan, newest write first.
  function earlierOf(l, xs) {
    const own = new Set(l ? patternsOf(l).map((p) => p.id) : []);
    return list(xs).filter((x) => obj(x) && typeof x.id === 'string' && ['proposed', 'filed', 'dismissed'].includes(x.status) && !own.has(x.id))
      .reverse();
  }
  // The date alone of time t (ctx.stamp, in the Date set in Customize); null for one that does not read as a time.
  const dayOf = (t) => { const ms = typeof t === 'string' ? Date.parse(t) : NaN; return Number.isNaN(ms) ? null : S.ctx.stamp(ms, { date: true, time: false }); };
  // The choices made for scan l: the cards checked (at first, each card not filed (l.filed, as the Suite
  // speed box reads a plan's: filedOf()) of a pattern still proposed), the texts typed and the reasons to dismiss, kept
  // until another scan is the newest.
  // With the self-heal triage: the entries checked to move up to harm (harm) and to drop (drop), at first those of the
  // scan's own harm lines and all stale entries, plus entries moved or dropped here and the clusters batched here.
  function picks(l) {
    if (!S.psPick || S.psPick.id !== l.id) {
      S.psArmed.clear();
      const open = (c) => { const s = stored(c.pattern); return !filedOf(l, c.n) && (!s || s.status === 'proposed'); };
      S.psPick = { id: l.id, cards: new Set(cardsOf(l).filter(open).map((c) => c.n)), edits: new Map(), why: new Map(),
        specs: new Set(), ids: new Set(),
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

  const TABS = ['Proposals', 'Self-Heal Triage', 'Landed Impact', 'History'];
  const verify = () => window.DASH_APP.use('verify-ui', S.ctx);
  const counted = (t) => t.filter((x) => typeof x.outcome === 'string' && sidesOf(x));
  const lower = (t) => t.filter((x) => x.outcome === 'Lower after').length;
  function choose(tab) {
    if (tab === S.psTab) return;
    S.psTab = tab;
    S.psArmed.clear();
    draw();
  }
  function facts(pending, handled, harm, drop, clusters, ready, impact, counts, historyCount) {
    const urgent = harm + drop;
    const h = S.ctx.h, strip = h('div', 'vfy-kpis'), tabs = h('div', 'vfy-tabs');
    const active = new Set(pending.map((p) => p.tier)), high = pending.filter((p) => ['P0', 'P1'].includes(p.severity));
    const p = ps(), n = num(p.commitsSinceWatermark), day = dayOf(p.lastScanAt);
    const fresh = typeof p.watermarkSha !== 'string' ? 'Not scanned yet' : n === null ? 'Unknown' : plural(n, 'commit', 'commits');
    const measured = counted(counts);
    const totals = [pending.length, urgent || clusters, impact.length, historyCount];
    const radar = num(latest()?.selfHeals?.escalationRadar?.count);
    const triage = ready || !clusters ? `${ready} ready to act` : `All clusters batched${radar === null ? '' : ` · ${radar} radar hits`}`;
    const missing = impact.filter((x) => x.group === 'No signature').length;
    const limited = impact.filter((x) => x.group === 'Time limit').length;
    const result = measured.length ? `${impact.length} landed total` : missing || limited ? `${missing} missing signature · ${limited} time-limited` : effLine(counts);
    const tiles = [
      ['Pending Review', plural(pending.length, 'card', 'cards'), `Across ${active.size} active ${active.size === 1 ? 'tier' : 'tiers'} · ${handled} handled`,
        high.length ? `${high.length} ${high.some((x) => x.severity === 'P0') ? 'P0/P1' : 'P1'}` : 'Clear', high.length ? 'bad' : 'ok'],
      [TABS[1], urgent ? `${harm} harm · ${drop} drop` : plural(clusters, 'cluster', 'clusters'), triage,
        urgent ? `${urgent} action` : Array.isArray(S.d.healsOpen) ? 'All clear' : 'Unknown', urgent ? 'warn' : Array.isArray(S.d.healsOpen) ? 'ok' : 'quiet'],
      [TABS[2], measured.length ? `${lower(measured)} / ${measured.length} lower` : `0 / ${impact.length} measured`, result,
        measured.length ? `${Math.round(lower(measured) / measured.length * 100)}% improved` : 'Unmeasured', measured.length ? 'ok' : 'quiet'],
      ['Scan Freshness', fresh, fresh === 'Unknown' ? 'Main does not hold the saved commit.' : day ? `Since scan on ${day} · click to configure` : 'Scan commits',
        n === null ? 'Unknown' : `${n} new`, 'info'],
    ];
    tiles.forEach(([label, value, sub, status, tone], i) => {
      const tab = TABS[i], active = i < 3 && S.psTab === tab;
      const onClick = () => {
        if (i < 3) return choose(tab);
        S.ctx.focusInto(S.el.querySelector('[data-act="pattern-mode"], .tests-patterns-live'));
      };
      strip.append(verify().kpiTileEl({ label, value, sub, status, tone, active, onClick }));
      const b = pill(tab, S.psTab === tab, () => choose(tab));
      b.append(verify().countEl(totals[i], i === 1 && urgent > 0));
      tabs.append(b);
    });
    return { strip, tabs };
  }
  // What the landed patterns did, in words, from the tracked entries t: of those counted (numbers on both sides,
  // sidesOf(): a count the time limit ended is not one), how many are Lower after.
  function effLine(t) {
    const c = counted(t);
    return c.length ? `Lower after: ${lower(c)} of ${plural(c.length, 'counted landed pattern', 'counted landed patterns')}.` : 'No landed pattern has a count after it yet.';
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
    const n = num(ps().commitsSinceWatermark);
    const modes = n === null ? MODES : [['incremental', `Incremental (${plural(n, 'commit', 'commits')})`], ...MODES.slice(1)];
    mode.append(h('span', 'board-label', 'Scan'), seatSelect('pattern-mode', 'Scan mode', modes, f.mode, (x) => { f.mode = x; draw(); }));
    if (f.mode === 'area') mode.append(field('pattern-area', 'Area or file: a path of the project', f.area, (v) => { f.area = v; }, { placeholder: 'src/', max: 200 }));
    if (f.mode === 'diff') mode.append(field('pattern-diff', 'Diff scan: base..head or a commit SHA', f.diff, (v) => { f.diff = v; }, { placeholder: 'base..head', max: 120 }));
    const src = h('div', 'tests-act-row tests-patterns-source');
    src.append(filled('span', 'board-label', 'Source', null), seatSelect('pattern-source', 'Source of this scan', SOURCES, sourceOf(f), (x) => { f.source = x; }));
    const mp = window.DASH_APP.use('model-picker');
    const clisMap = obj(S.d.clis) || {}, clis = mp.installedClis(clisMap), seat = tmodel();
    const cli = f.cli || seat?.cli, model = f.cli ? f.model : seat?.model, effort = f.cli ? f.effort : seat?.effort;
    const group = (label, input) => {
      const el = h('label', 'tests-scan-field');
      el.append(h('span', 'board-label', label), input);
      return el;
    };
    const choose = (values) => {
      // A scan override requires a concrete effort even when the Tests seat leaves it to the CLI.
      if (!f.cli) Object.assign(f, { cli, model, effort: effort ?? mp.effortFor(cli, '', clisMap) });
      Object.assign(f, values);
    };
    const pick = seatSelect('pattern-cli', 'CLI of this scan', [['', seat ? `Tests model (${seat.cli})` : 'Choose CLI']].concat(clis.map((c) => [c, c])), f.cli,
      (x) => { Object.assign(f, { cli: x, model: x ? mp.modelsOf(obj(S.d.testActions), x, clisMap)[0] || '' : '', effort: x ? mp.effortFor(x, effort, clisMap) : '' }); draw(); });
    const models = cli ? modelsOf(cli) : [], efforts = cli ? effortsOf(cli) : [];
    const options = (xs, v) => (v && !xs.includes(v) ? [v, ...xs] : xs).map((x) => [x, x]);
    const modelInput = mp.renderModelField({ h, act: 'pattern-model', label: models.length ? 'Model of this scan' : 'Model of this scan, not listed',
      cli, model: model || '', catalog: obj(S.d.testActions), clis: clisMap, keepSelect: true,
      onSelect: (x) => { choose({ model: x }); draw(); },
      onInput: (v) => { const inherited = !f.cli; choose({ model: v }); if (inherited) draw(); } });
    const effortOptions = options(efforts, effort);
    if (seat && !f.cli && effort === null) effortOptions.unshift(['', 'Default effort']);
    const effortInput = seatSelect('pattern-effort', 'Effort of this scan', effortOptions, effort ?? '', (x) => { choose({ effort: x }); draw(); });
    modelInput.disabled = effortInput.disabled = !cli;
    return [mode, src, group('CLI', pick), group('Model', modelInput), group('Effort', effortInput)];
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
      const mp = window.DASH_APP.use('model-picker');
      if (!mp.validRow({ cli: f.cli, model: m, effort: f.effort }, MODEL)) return `pick a model and an effort of ${f.cli} for this scan.`;
      out.push('--model', mp.formatSpec({ cli: f.cli, model: m, effort: f.effort }));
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
    const repo = S.d.repo, s = S.psSent.get(repo), l = ps().status || latest(), t = l && typeof l.start === 'string' ? Date.parse(l.start) : NaN;
    // A send that went out with nothing (send() refuses one while another is busy) leaves sending with nothing busy.
    // An answer for another project still sets started or refused here (Run scan's send() runs its callbacks for any).
    if (s && (a || (s.state === 'started' && t >= Math.floor(s.at / 1000) * 1000) || (s.state === 'sending' && !S.busy))) S.psSent.delete(repo);
    return S.psSent.get(repo) || null;
  }
  function runRow(s, mark) {
    const h = S.ctx.h, row = h('div', 'vfy-scan-row'), can = !!(S.psForm.cli || tmodel());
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
    b.dataset.focus = `pattern-run:${S.d.repo}`;
    b.disabled = !can;
    window.DASH_APP.update.adminOnly(b);
    row.append(...form(), b);
    const caption = h('span', '', can ? 'Read-only session: finds recurring bug patterns and proposes prevention cards. Changes nothing until you file.'
      : `${NO_SEAT} Or pick a CLI, a model and an effort for this scan.`);
    const bar = verify().scanBarEl(row, caption, mark);
    if (!s) return [bar];
    return [bar, filled('p', 'tests-fact tests-refused', s.state === 'refused' ? `Not started: ${s.text}`
      : `The build machine took the scan at ${S.ctx.stamp(s.took, { date: true, showZone: true })}, but the Board has not shown it running.`, null)];
  }
  // Run scan sent and not yet shown in the data: runBox()'s look, with a bar that goes on, and the build machine's answer.
  function sentBox(s) {
    const h = S.ctx.h, el = h('div', 'vfy-scanlive tests-patterns-live'), head = h('div', 'tests-box-head');
    head.append(h('span', 'board-label', NAME), progress(`${s.state === 'sending' ? 'Sending' : 'Started'}: ${NAME}`));
    if (s.state === 'sending') head.append(h('span', 'board-from', SENDING));
    el.append(head);
    if (s.state === 'started') el.append(h('pre', 'tests-out', 'Started. Select Show output when the log is ready.'), ...(s.text ? [filled('p', 'board-from', s.text, null)] : []));
    return el;
  }
  // A scan that runs or waits: a bar of its time used, Show output, Stop and Copy.
  function runBox(a) {
    const h = S.ctx.h, el = h('div', 'vfy-scanlive tests-patterns-live'), head = h('div', 'tests-box-head'), btns = h('div', 'tests-box-btns');
    const text = S.texts.get(a.id) || '';
    el.dataset.id = a.id;
    head.append(S.ctx.chip(a.state === 'queued' ? 'Queued' : 'Running', 'info'), h('span', 'board-label', NAME), ...actNow(a, false));
    const out = a.hasText && !text ? S.showOutput(a) : h('pre', 'tests-out', text || 'Started. No output yet.');
    out.setAttribute('aria-live', 'polite');
    if (text) btns.append(button('Copy log', 'btn-quiet', 'pattern-copy', `Copy the text: ${NAME}`, () => copy(text)));
    const stop = button(S.stopping.has(a.id) ? 'Stopping…' : 'Stop scan', 'btn-armed', 'pattern-stop', `Stop: ${NAME}`,
      () => send('pattern-scan', ['stop', a.id], (t) => `Stop sent: ${NAME}. ${t}`, () => S.stopping.add(a.id)));
    stop.dataset.focus = `pattern-stop:${S.d.repo}:${a.id}`;
    btns.append(stop);
    head.append(btns);
    el.append(head, out);
    return el;
  }

  // Proposal cards of the newest completed scan.
  // A commit of a card's PROOF: a link to it on GitHub when the project's repository is on GitHub (its repoUrl, from its
  // origin), else its short SHA as code.
  function proofEl(sha, repo) {
    const c = S.ctx.h('code', 'why-code', sha.slice(0, 7));
    c.title = sha;
    return repo ? S.ctx.text.linkTo(c, `${repo}/commit/${sha}`, 'tests-patterns-proof') : c;
  }
  // The title and summary precede Guards and any rule overlap. Proof and actions sit above the folded spec.
  // The build machine refuses filed cards and dismissed or closed patterns, so disable selection and editing.
  function cardRow(l, c, pk, repo, p, fits, fbKey, reloading) {
    const h = S.ctx.h, li = h('li', 'tests-patterns-card af-card'), box = h('input'), filed = filedOf(l, c.n), no = gone(c.pattern) || !!filed;
    const cur = editOf(c, pk) || c;
    li.dataset.item = `card:${c.n}`;
    box.type = 'checkbox'; box.dataset.act = 'pattern-card'; box.setAttribute('aria-label', `File card ${c.n}`);
    box.checked = !no && pk.cards.has(c.n); box.disabled = no;
    box.addEventListener('change', () => { if (box.checked) pk.cards.add(c.n); else pk.cards.delete(c.n); draw(); });
    const title = h('span', 'tests-patterns-title');
    S.ctx.text.fill(title, cur.title, repo, new Set(), 'notes');
    const heading = h('div', 'vfy-title');
    heading.append(h('span', 'vfy-number', `#${c.n}`), title);
    li.append(box, heading, filled('p', 'tests-patterns-summary', p.summary, repo));
    if (typeof c.rule === 'string' && c.rule.trim()) {
      const guards = h('p', 'vfy-guards');
      guards.append(h('strong', '', 'Guards: '), filled('span', '', c.rule, repo));
      li.append(guards);
    }
    if (typeof c.note === 'string' && c.note.trim()) {
      const note = h('p', 'tests-fact tests-patterns-note');
      note.append(h('strong', '', 'Rule overlap: '), filled('span', '', c.note, repo));
      li.append(note);
    }
    const shas = list(c.proof).filter((x) => typeof x === 'string' && SHA.test(x));
    const proof = h('div', 'vfy-proofs');
    if (shas.length) proof.append(h('span', '', 'Proof:'), ...shas.map((x) => proofEl(x, repo)));
    if (fits) proof.append(S.ctx.chip(fits.chip, 'quiet'));
    const body = h('div', 'why-block tests-patterns-body'), open = pk.specs?.has(c.n);
    const tools = h('div', 'vfy-footer');
    const preview = button(open ? 'Hide spec' : 'Preview spec', 'btn-quiet', 'pattern-preview', open ? 'Collapse spec' : null, () => {
      toggle(pk.specs, [c.n], !open);
    });
    tools.append(proof, preview);
    if (!no) tools.append(editor(c, pk, { cls: 'tests-patterns', act: 'pattern-card', max: BODY_MAX, label: 'Edit', onEdit: draw }));
    tools.append(button('Copy', 'btn-quiet', 'pattern-spec-copy', null, () => copy(cur.body)));
    const rowSlot = window.ACT_FEEDBACK?.rowState(li, fbKey, c.n, filed, repo, reloading);
    if (rowSlot) tools.append(rowSlot);
    if (open) {
      body.append(S.ctx.md(cur.body));
      const also = alsoPart(fits, repo);
      if (also) body.append(also);
    }
    li.append(tools, body);
    return li;
  }
  // A pattern's state in the store, as a chip: filed (with its issue or card), dismissed or closed (with the
  // reason, as fill draws it: its code spans as code).
  function statusEls(p, repo, filed) {
    const s = stored(p.id), st = s ? s.status : 'proposed';
    if (st === 'filed') {
      const issue = typeof s.filedIssue === 'number' ? `#${s.filedIssue}` : s.filedIssue;
      if (issue == null ? filed?.size : filed?.has(issue)) return [];
      return [S.ctx.chip(issue == null ? 'Filed' : `Filed as ${issue}`, 'info')];
    }
    if (st !== 'dismissed' && st !== 'closed') return [];
    const r = st === 'closed' ? s.closedReason : s.dismissReason;
    const why = typeof r === 'string' && r.trim() ? S.ctx.text.fill(S.ctx.h('span', 'tests-patterns-why'), r, repo, new Set(), 'notes') : null;
    return [S.ctx.chip(st === 'closed' ? 'Closed' : 'Dismissed', 'quiet'), ...(why ? [' ', why] : [])];
  }
  // Dismiss: the pattern is an accepted limit, with a reason of one line; a reason typed sends nothing.
  function dismissRow(l, p, pk, n) {
    const cancel = () => { pk.why.delete(p.id); draw(); };
    if (!pk.why.has(p.id) || pk.why.get(p.id).n !== n) return button('Dismiss', 'btn-quiet', 'pattern-dismiss', `Dismiss the pattern ${p.id}`, (e) => {
      const card = e.currentTarget.closest('.tests-patterns-pattern');
      pk.why.set(p.id, { n, text: pk.why.get(p.id)?.text || '' });
      draw();
      S.ctx.focusInto(card.querySelector('[data-act="pattern-why"]'));
    });
    const row = verify().inlineDismissEl(() => {
      const why = pk.why.get(p.id).text.trim();
      if (!why) { say(`Not dismissed: give the reason ${p.id} is an accepted limit.`); return; }
      send('pattern-scan-dismiss', [l.id, p.id, '--why', why], (t) => t.replace(/\n/g, ' '), cancel);
    }, cancel);
    const reason = row.querySelector('input'), confirm = row.querySelector('button');
    row.prepend(S.ctx.h('span', 'vfy-label', 'Dismiss pattern'));
    reason.placeholder = 'Why is this an accepted limit? (one line required)';
    reason.required = true;
    reason.dataset.act = 'pattern-why';
    reason.maxLength = WHY_MAX;
    reason.value = pk.why.get(p.id).text;
    reason.addEventListener('input', (e) => { pk.why.get(p.id).text = e.target.value; });
    confirm.textContent = 'Confirm dismiss';
    confirm.dataset.act = 'pattern-dismiss';
    confirm.dataset.focus = `pattern-dismiss:${S.d.repo}:${p.id}`;
    window.DASH_APP.update.adminOnly(confirm);
    return row;
  }
  // The chip text of a pattern of the scan whose MATCH line was matched (matchProof {shows, of}, lib/patternscan.sh
  // psmatches()): "Matches <n> of <m> proof commits"; null for any other pattern or a matchProof it does not read.
  function matchText(p) {
    const m = obj(p.matchProof), n = m && num(m.shows), of = m && num(m.of);
    return n === null || of === null ? null : `Matches ${n} of ${of} proof commits`;
  }
  // The Also fits part of a pattern (alsoFits {hits, commits, days, partial, head, sample}, tools/detectors.py also(),
  // kept on the pattern by lib/patternscan.sh psmatches()): a chip and, with a head, "Also fits <hits> of the <commits>
  // commits through <short head> (<days> days)" or, with 0 hits, "Fits no other commit of the <commits> through ...",
  // ending ", stopped at the time limit" when partial; sample, its entries {sha, file, line} that read. null for
  // alsoFits null (no detector, or no commit read) or one it does not read.
  function alsoFits(p) {
    const a = obj(p.alsoFits), hits = a && num(a.hits), n = a && num(a.commits), days = a && num(a.days);
    if (hits === null || n === null || days === null) return null;
    const chip = `Also fits ${hits}/${n} (${days}d)`;
    if (typeof a.head !== 'string' || !SHA.test(a.head)) return { chip };
    const at = `through ${a.head.slice(0, 7)} (${plural(days, 'day', 'days')})${a.partial === true ? ', stopped at the time limit' : ''}`;
    const sample = list(a.sample).filter((x) => obj(x) && typeof x.sha === 'string' && SHA.test(x.sha) && typeof x.file === 'string' && x.file && num(x.line) !== null);
    return { chip, line: hits ? `Also fits ${hits} of the ${n} commits ${at}` : `Fits no other commit of the ${n} ${at}`, sample };
  }
  // The Also fits list under a pattern's cards: its line, then each sample entry as its short SHA (linked as a proof
  // commit is, proofEl()) and its `file:line` as code, a link to that line at the sample's own commit (codeEl(), ref
  // the sample's sha: the line may have moved or gone at HEAD); null with no Also fits part.
  function alsoPart(a, repo) {
    if (!a?.line) return null;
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
  function patternRow(l, p, cs, pk, repo, pairing, fbKey, reloading) {
    const mine = cs.filter((c) => c.pattern === p.id);
    const selected = mine.some((c) => !gone(p.id) && !filedOf(l, c.n) && pk.cards.has(c.n));
    const h = S.ctx.h, li = h('li', `tests-patterns-pattern vfy-card sev-${p.severity}${gone(p.id) ? ' dismissed' : selected ? ' selected' : ''}`);
    li.dataset.item = `pattern:${p.id}`;
    const meta = h('div', 'vfy-meta'), per = num(p.baselinePerWeek);
    meta.append(S.ctx.chip(String(p.severity), TONE[p.severity] || 'quiet'));
    if (pairing) meta.append(h('span', 'chip chip-purple', pairing));
    if (p.tier) meta.append(S.ctx.chip(TIERS.find(([id]) => id === p.tier)?.[1] || p.tier, 'info'));
    meta.append(S.ctx.chip(per === null ? 'Recurs: not known' : `Recurs ${per}/wk`, 'quiet'), filled('span', '', `\`${p.target}\``, repo));
    const m = matchText(p);
    if (m) meta.append(S.ctx.chip(m, 'ok'));
    const issues = new Set();
    for (const c of mine) {
      const filed = filedOf(l, c.n);
      if (editOf(c, pk)) meta.append(S.ctx.chip('Edited', 'info'));
      if (filed) issues.add(filed);
    }
    for (const issue of issues) meta.append(S.ctx.chip(`Filed as ${issue}`, 'ok'));
    meta.append(...statusEls(p, repo, issues));
    const dismissing = pk.why.has(p.id) && pk.why.get(p.id).n === mine[0]?.n;
    const dismiss = !gone(p.id) && dismissRow(l, p, pk, mine[0]?.n);
    if (dismiss && !dismissing) meta.append(dismiss);
    li.append(meta, evidence(stored(p.id) || p, repo));
    const fits = alsoFits(p);
    if (mine.length) {
      const ul = h('ul', 'tests-list tests-patterns-cards');
      mine.forEach((c) => ul.append(cardRow(l, c, pk, repo, p, fits, fbKey, reloading)));
      li.append(ul);
    } else {
      li.append(filled('p', 'tests-patterns-summary', p.summary, repo));
      const also = alsoPart(fits, repo);
      if (also) li.append(also);
    }
    if (dismiss && dismissing) li.append(dismiss);
    return li;
  }
  // ---- the self-heal triage of a scan that read the self-heals ----
  const filled = (tag, cls, s, repo) => S.ctx.text.fill(S.ctx.h(tag, cls), s, repo, new Set(), 'notes');
  // A button of the triage, its words as fill draws them; with ask (drawn by fill too), it acts on a second click
  // (ctx.twice, tier spend or final) for the entries ids of the button at slot (the scan and the kind, or the cluster).
  // PLACE keeps the live button and its ctx.twice timer for the same IDs. Give its copy the live question too.
  // A different selection gets a new key and must start again, even if the first selection later comes back.
  function act2(text, act, label, go, ask, tier, slot, ids = '') {
    const cls = act === 'pattern-harm-move' || act === 'pattern-cluster-file' ? 'btn-primary' : 'btn-quiet';
    const b = S.ctx.text.fill(button('', cls, act, label, ask ? null : go), text, null, new Set(), 'notes');
    if (!ask) return b;
    const arm = `${slot}:${ids}`, was = S.psArmed.get(slot);
    if (was?.isConnected && was.dataset.arm === arm && was.dataset.armed !== undefined) {
      const copy = was.cloneNode(true);
      copy.disabled = false;
      return copy;
    }
    b.dataset.arm = arm; b.dataset.item = `arm:${arm}`;
    S.psArmed.delete(slot);
    S.ctx.twice(b, tier, S.ctx.text.fill(document.createDocumentFragment(), ask, null, new Set(), 'notes'), () => { S.psArmed.delete(slot); go(); });
    b.addEventListener('click', () => { if (b.dataset.armed !== undefined) S.psArmed.set(slot, b); });
    return b;
  }
  // heals [kind, <id>...] of the ids, in requests of at most the ids the build machine takes (DASH_APP.healsMax), one
  // after another; the first refusal stops the rest. Each entry a request took is marked done at once.
  function healsSend(kind, ids, o, pk, lId, focus) {
    if (S.busy) { say(WAIT); return; }
    const max = window.DASH_APP.healsMax[kind], said = [], repo = S.d.repo, af = window.ACT_FEEDBACK;
    const fbKey = `tests:${repo}:heals:${kind}:${lId}`;
    const ctrl = af ? af.start({
      key: fbKey, focus, repo, page: 'Code Audits', dest: 'selfheals', sub: 'audits',
      onShow: S.openPatterns ? () => S.openPatterns(repo) : undefined,
      running: kind === 'harm' ? 'Moving' : 'Dropping', done: (n) => `${n} ${n === 1 ? 'entry' : 'entries'} ${kind === 'harm' ? 'moved' : 'dropped'}`,
      items: ids.length > max ? ids : [], itemNoun: ['entry', 'entries'], hasRows: false,
      onDraw: () => draw(),
    }) : null;
    if (ctrl) S.psHealsSent.set(fbKey, ids.slice());
    let doneN = 0;
    const doneRefs = {};
    const go = (i) => {
      const xs = ids.slice(i, i + max);
      pk.reply[kind] = said.join(' ');
      send('heals', [kind, ...xs], (t) => `${o.did}: ${said.join('; ') || t}`, (t) => {
        said.push(t.replace(/\n/g, ' '));
        pk.reply[kind] = said.join('; ');
        xs.forEach((id) => { pk.done.add(id); doneRefs[id] = { ref: 'done' }; });
        doneN += xs.length;
        ctrl?.progress({ completed: doneN, refs: doneRefs });
        if (i + max < ids.length) go(i + max);
        else { S.psHealsSent.delete(fbKey); ctrl?.ok({ count: doneN, refs: doneRefs }); }
      }, (why, lost, came) => {
        pk.reply[kind] = [...said, came ? CAME : lost ? 'No answer came back. The Board checks the next snapshot.' : `Not done: ${why}`].join(' ');
        if (came) { S.psHealsSent.delete(fbKey); ctrl?.ok({ count: ids.length, refs: doneRefs }); }
        else if (lost) ctrl?.lost({ refs: doneRefs });
        else ctrl?.fail({ reason: why, failedKey: xs[0], refs: doneRefs });
      }, false, repo, { ctrl, keepOpen: true });
    };
    go(0);
  }
  const HEALS = {
    harm: { head: 'Promote to Harm', act: 'pattern-harm-move', tier: 'spend', box: 'Move up to harm', did: 'Moved up to harm',
      what: 'Self-heals that are real bugs. Each one you move up gets its own follow-up card at once (`conveyor.sh heals harm`).',
      label: (n) => `Move ${n} up to harm`, ask: (n) => `Click again to move ${n} up to harm` },
    drop: { head: 'Drop Stale / Duplicate', act: 'pattern-drop-now', tier: 'final', box: 'Drop', did: 'Dropped',
      what: 'Self-heals whose file is gone, whose quoted line is gone, or that repeat a newer entry on the same line (`conveyor.sh heals drop`). A drop cannot be undone.',
      label: (n) => `Drop ${n} stale/duplicate`, ask: (n) => `Click again to drop ${n} now` },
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
    const h = S.ctx.h, o = HEALS[kind], rows = openRows(l, kind, pk, S.d.healsOpen);
    const ul = h('ul', `tests-list vfy-card tests-patterns-${kind}`), head = filled('li', 'board-label', o.head, repo);
    ul.dataset.item = `triage:${kind}`;
    ul.append(head);
    if (rows.length) {
      head.append(S.ctx.chip(String(rows.length), kind === 'harm' ? 'bad' : 'warn'));
      const select = (xs) => { pk[kind] = new Set(xs.map((x) => x.id)); draw(); };
      head.append(' ', button(`Select all (${rows.length})`, 'btn-quiet', `pattern-${kind}-all`, null, () => select(rows)),
        button('Clear', 'btn-quiet', `pattern-${kind}-clear`, null, () => select([])));
      ul.append(filled('li', 'board-from', o.what, repo));
      rows.forEach((x) => ul.append(healRow(x, kind, pk, repo)));
    } else {
      S.psArmed.delete(`${l.id}:${kind}`);
      if (Array.isArray(S.d.healsOpen)) head.append(' ', S.ctx.chip('All clear', 'ok'));
      else ul.append(h('li', 'board-from', 'The snapshot has no list of open self-heals.'));
      if (pk.reply[kind]) {
        const status = filled('li', 'tests-act-row board-from', pk.reply[kind], repo);
        status.setAttribute('role', 'status');
        ul.append(status);
      }
      return ul;
    }
    const sel = rows.filter((x) => pk[kind].has(x.id)).map((x) => x.id), words = o.label(sel.length);
    const focus = `pattern-${kind}:${S.d.repo}:${l.id}`, fbKey = `tests:${S.d.repo}:heals:${kind}:${l.id}`;
    const af = window.ACT_FEEDBACK, st = af?.stateOf(fbKey);
    const sent = st ? (st.items.length ? st.items : list(S.psHealsSent.get(fbKey))) : [];
    const remaining = st ? sent.filter((id) => !st.refs.has(id)) : [];
    if (st && st.phase === 'bad' && sent.join(',') !== sel.join(',') && remaining.join(',') !== sel.join(',')) {
      af.clear(fbKey);
      S.psHealsSent.delete(fbKey);
    }
    const b = act2(words, o.act, words, () => { if (sel.length) healsSend(kind, sel, o, pk, l.id, focus); }, o.ask(sel.length), o.tier, `${l.id}:${kind}`, sel.join(','));
    b.dataset.focus = focus;
    if (!sel.length && !af?.isActive(fbKey)) b.disabled = true;
    else if (S.busy && !af?.isActive(fbKey)) b.disabled = true;
    af?.apply(b, fbKey);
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
    const families = list(l.selfHeals && l.selfHeals.clusters).filter((c) => obj(c) && typeof c.id === 'string');
    const family = families.find((c) => c.id === pk.family);
    const xs = batches(l).filter((c) => !family || c.id === family.id || c.ids.some((id) => list(family.sampleIds).includes(id)));
    ul.dataset.item = 'triage:clusters';
    const head = filled('li', 'board-label', 'Root-Cause Clusters', repo);
    head.append(S.ctx.chip(plural(xs.length, 'batch', 'batches'), 'info'));
    ul.append(head);
    // Family samples can identify a batch but never supply the IDs sent to heals.
    const filters = h('li', 'tests-act-row');
    families.forEach((c) => {
      const b = pill(`${c.id} · ${plural(c.count, 'entry', 'entries')} in ${plural(c.areaCount, 'area', 'areas')}`, family === c,
        () => { pk.family = family === c ? null : c.id; draw(); });
      b.classList.add('tests-patterns-family');
      filters.append(b);
    });
    if (xs.length) filters.append(expander(pk.ids, xs.map((c) => c.id), 'IDs'));
    else filters.append(h('span', 'board-from', family ? 'No proposed batch matches this family.' : 'The scan proposed no batch.'));
    ul.append(filters);
    xs.forEach((c) => {
      const li = h('li', 'tests-patterns-cluster vfy-card'), ids = c.ids, multi = c.area === 'multi';
      const cause = typeof c.cause === 'string' ? `: ${c.cause}` : '';
      const st = clusterState(c, pk, batched);
      li.dataset.item = `cluster:${c.id}`;
      const show = pk.ids.has(c.id);
      const entries = button(plural(ids.length, 'entry', 'entries'), 'btn-quiet', 'pattern-entries', null, () => toggle(pk.ids, [c.id], !show));
      entries.setAttribute('aria-expanded', String(show));
      li.append(entries, ' ', filled('span', 'tests-patterns-summary', `\`${c.id}\`, ${multi ? 'many areas' : `area \`${c.area}\``}${cause}`, repo));
      if (show) {
        const drawer = filled('div', 'vfy-drawer', ids.map((x) => `\`${x}\``).join(' '), repo);
        drawer.append(' ', button('Copy IDs', 'btn-quiet', 'pattern-copy-ids', null, () => copy(ids.join('\n'))));
        li.append(drawer);
      }
      const prev = cs.filter((k) => !gone(k.pattern) && !filedOf(l, k.n) && list(k.proof).some((x) => ids.includes(x)));
      if (prev.length) {
        const clusterFocus = `pattern-cluster-file:${S.d.repo}:${c.id}`;
        const fb = act2('File prevention card', 'pattern-cluster-file', `File the ${plural(prev.length, 'card', 'cards')} that prevent ${c.id}`,
          () => fileCards(l, pk, prev, 'pattern-scan-file', { allCards: cs, focus: clusterFocus }));
        fb.dataset.focus = clusterFocus;
        window.ACT_FEEDBACK?.apply(fb, `tests:${S.d.repo}:pattern-scan-file:${l.id}`);
        li.append(' ', fb);
      } else if (st.done) {
        li.append(' ', S.ctx.chip('Batch cards filed', 'ok'));
      } else {
        const sendIds = st.openIds;
        const bb = act2('Batch-fix cluster', 'pattern-cluster-batch', `File batch cards of the ${plural(sendIds.length, 'entry', 'entries')} of ${c.id}`,
          () => send('heals', ['batch', multi ? '-' : c.area, ...sendIds], (t) => `Batch cards filed: ${t.replace(/\n/g, ' ')}`, () => pk.batched.add(c.id)),
          `Click again to file batch cards of ${plural(sendIds.length, 'entry', 'entries')}`, 'spend', `${l.id}:batch:${c.id}`, sendIds.join(','));
        bb.dataset.focus = `pattern-cluster-batch:${S.d.repo}:${c.id}`;
        li.append(' ', bb);
      }
      ul.append(li);
    });
    return ul;
  }
  // Escalation radar: the self-heals moved up to harm before, by area, file and family (the dossier's escalationRadar).
  function radarPart(sh, repo, pk) {
    const h = S.ctx.h, ul = h('ul', 'tests-list tests-patterns-radar'), r = obj(sh && sh.escalationRadar), n = r ? num(r.count) : null;
    ul.dataset.item = 'triage:radar';
    const head = filled('li', 'board-label', 'Escalation Radar', repo), grid = h('li', 'vfy-radar');
    ul.append(head);
    if (!n) { ul.append(filled('li', 'board-from', 'No self-heal was moved up to harm before.', repo)); return ul; }
    head.append(S.ctx.chip(`${n} moved to harm`, 'bad'));
    ul.append(filled('li', 'board-from', `${plural(n, 'self-heal was', 'self-heals were')} moved up to harm before. The scan puts the patterns of these places first.`, repo));
    ul.append(grid);
    let long = false;
    [['areas', 'area', 'Areas'], ['files', 'file', 'Files'], ['families', 'family', 'Families']].forEach(([k, f, words]) => {
      const xs = list(r[k]).filter((x) => obj(x) && typeof x[f] === 'string' && num(x.count) !== null);
      const col = h('div', 'tests-patterns-radar-row');
      col.dataset.item = `radar:${k}`;
      const bars = verify().radarBarsEl(xs.map((x) => ({ label: `\`${x[f]}\``, count: x.count })));
      if (xs.length > 6) long = true;
      if (!pk.radarAll) Array.from(bars.children).slice(6).forEach((row) => row.remove());
      const title = h('span', 'board-label', `Top ${words}`);
      title.append(h('span', 'vfy-utility', String(xs.length)));
      col.append(title, bars);
      grid.append(col);
    });
    if (long) head.append(' ', button(pk.radarAll ? 'Show top 6' : 'Show all', 'btn-quiet', 'pattern-radar', null, () => {
      pk.radarAll = !pk.radarAll;
      draw();
    }));
    return ul;
  }
  // The four triage parts, for a scan that read the self-heals: its dossier has selfHeals, or its text gave a triage line.
  function triage(l, cs, pk, repo) {
    const sh = obj(l.selfHeals);
    if (!sh && !['promoteHarm', 'dropStale', 'clusterBatches'].some((k) => list(l[k]).length)) return [S.ctx.h('p', 'board-from', 'This scan has no self-heal data.')];
    const pair = S.ctx.h('div', 'vfy-pair');
    pair.append(healPart(l, 'harm', pk, repo), healPart(l, 'drop', pk, repo));
    return [pair, clusterPart(l, cs, pk, repo), radarPart(sh, repo, pk)];
  }
  function batches(l) {
    return list(l.clusterBatches).filter((c) => obj(c) && typeof c.id === 'string' && typeof c.area === 'string'
      && Array.isArray(c.ids) && c.ids.length && c.ids.every((id) => typeof id === 'string'));
  }
  function toggle(set, ids, on) {
    ids.forEach((id) => { if (on) set.add(id); else set.delete(id); });
    draw();
  }
  function expander(set, ids, label) {
    const open = ids.length && ids.every((id) => set.has(id));
    const b = button(`${open ? 'Collapse' : 'Expand'} all ${label}`, 'btn-quiet', `pattern-expand-${label}`, null, () => toggle(set, ids, !open));
    b.disabled = !ids.length;
    return b;
  }
  function pill(text, active, go) {
    const b = button(text, 'btn-quiet vfy-tab-pill', 'filter', null, go);
    b.setAttribute('aria-pressed', String(active));
    if (active) b.classList.add('active');
    return b;
  }
  function options(bar, f, key, choices) {
    choices.forEach(([value, label, count]) => {
      const b = pill(label, (f[key] || '') === value, () => { f[key] = value; draw(); });
      b.dataset.item = key === 'kind' ? value : `${key}:${value}`;
      if (count !== undefined) b.append(verify().countEl(count));
      bar.append(b);
    });
  }
  function tierBar(xs, f, proposals = false) {
    const bar = S.ctx.h('div', 'tests-act-row vfy-filters'), tiers = new Set(xs.map((x) => x.tier));
    const empty = TIERS.filter(([id]) => !tiers.has(id));
    options(bar, f, 'tier', [['', 'All', xs.length], ...TIERS.filter(([id]) => tiers.has(id)).map(([id, name]) =>
      [id, name, xs.filter((x) => x.tier === id).length])]);
    if (empty.length) bar.append(S.ctx.h('span', 'board-from', `0 in ${empty.map(([, name]) => name).join(', ')}`));
    bar.append(search(f, proposals));
    return bar;
  }
  function search(f, proposals = false) {
    const bar = S.ctx.h('div', 'vfy-tools'), label = `Search ${S.psTab}`;
    const input = field('pattern-search', label, f.query || '', (v) => { f.query = v; draw(); }, { placeholder: proposals ? 'Filter proposals (/)' : label });
    if (f.tier || f.kind || f.outcome || f.query?.trim()) {
      bar.append(button(proposals ? 'Reset filters' : 'Reset', 'btn-quiet', 'pattern-reset', null, () => {
        S.psFilters[S.psTab] = {};
        draw();
      }));
    }
    if (proposals) {
      input.setAttribute('aria-keyshortcuts', '/');
      bar.append(seatSelect('pattern-sort', 'Sort proposals', [['rate', 'Sort: Highest recurrence'], ['severity', 'Sort: Severity'], ['number', 'Sort: Card #']],
        f.sort || 'rate', (v) => { f.sort = v; draw(); }));
    }
    bar.append(input);
    return bar;
  }
  const matches = (f, x, ...extra) => (!f.tier || f.tier === x.tier) &&
    [x.id, x.target, x.summary, x.severity, x.tier, ...extra].join(' ').toLowerCase().includes((f.query || '').trim().toLowerCase());
  function proposalRows(pats, cs, edits, f, editing) {
    const rows = [];
    pats.forEach((p) => {
      const mine = cs.filter((c) => c.pattern === p.id);
      if (!mine.length && matches(f, p)) rows.push({ p });
      mine.forEach((c, i) => {
        const cur = edits.get(c.n) || c;
        // An edit can remove the last search match while the user is still typing.
        const filter = editing === `card:${c.n}` ? { tier: f.tier } : f;
        if (matches(filter, p, cur.title, cur.body, c.rule, c.note, c.n)) {
          const pair = mine.length === 2 ? ` · paired with #${mine[1 - i].n}` : '';
          const pairing = mine.length > 1 ? `Multi-card pattern (${i + 1} of ${mine.length}${pair})` : '';
          rows.push({ p, c, pairing });
        }
      });
    });
    const number = (row) => row.c?.n ?? Infinity;
    return rows.sort((a, b) => {
      if (f.sort === 'severity') return String(a.p.severity).localeCompare(String(b.p.severity)) || number(a) - number(b);
      if (f.sort === 'number') return number(a) - number(b);
      return ((num(b.p.baselinePerWeek) ?? -1) - (num(a.p.baselinePerWeek) ?? -1)) || number(a) - number(b);
    });
  }
  function proposals(l, pats, shown, pk, repo, f, total) {
    const h = S.ctx.h, d = h('section', 'tests-patterns-drawer'), ul = h('ul', 'tests-list');
    d.dataset.item = `scan:${l.id}`;
    const active = S.el.querySelector('.tests-patterns-edit :focus');
    const editing = active?.closest('.tests-patterns-drawer').dataset.item === d.dataset.item
      ? active.closest('.tests-patterns-card').dataset.item : null;
    d.append(tierBar(pats, f, true));
    const all = proposalRows(pats, shown, pk.edits, f, editing);
    const kept = S.el.querySelector('.tests-patterns-drawer > .show-more');
    let rows;
    const more = S.ctxs.tests.more(`pattern-proposals:${l.id}`, all, (part) => {
      if (rows) draw();
      else rows = part;
    }, ROWS, kept);
    const visible = rows.map(({ c }) => c).filter(Boolean);
    const ids = visible.filter((c) => !gone(c.pattern) && !filedOf(l, c.n)).map((c) => c.n);
    pk.cards = new Set(ids.filter(id => pk.cards.has(id)));
    const sel = visible.filter(c => pk.cards.has(c.n));
    const select = (next) => { pk.cards = next; draw(); };
    const bar = verify().selToolbarEl(ids, new Set(sel.map((c) => c.n)), select, expander(pk.specs, visible.map((c) => c.n), 'specs'));
    d.append(bar, ul, more === kept ? more.cloneNode(true) : more);
    if (!rows.length) d.append(h('p', 'board-from', noneText(patternsOf(l), pats) || 'No proposals match these filters.'));
    const af = window.ACT_FEEDBACK, fbKey = `tests:${S.d.repo}:pattern-scan-file:${l.id}`, focus = `pattern-file:${S.d.repo}:${l.id}`;
    const reloading = Boolean(!af?.isActive(fbKey) && af?.rules?.hasReloadFiling(shown.map((c) => c.n), (n) => filedOf(l, n)));
    rows.forEach(({ p, c, pairing }) => {
      const item = h('li'), list = h('ul', 'tests-list af-list');
      item.dataset.item = c ? `proposal:${c.n}` : `proposal:${p.id}`;
      list.append(patternRow(l, p, c ? [c] : [], pk, repo, pairing, fbKey, reloading));
      item.append(list);
      ul.append(item);
    });
    if (!sel.length && !af?.isActive(fbKey)) return d;
    const file = button(`File ${sel.length} selected ${sel.length === 1 ? 'card' : 'cards'}`, 'btn-primary af-go', 'pattern-file', `File the ${sel.length} cards selected`,
      () => fileCards(l, pk, sel, 'pattern-scan-file', { allCards: shown }));
    file.dataset.focus = focus;
    window.DASH_APP.update.adminOnly(file);
    const dock = h('div', 'vfy-dock');
    dock.append(h('strong', '', `${sel.length} of ${total} cards selected`), h('span', 'board-from', sel.map((c) => `#${c.n}`).join(', ')));
    dock.append(button('Clear', 'btn-quiet', 'pattern-clear', null, () => select(new Set())));

    dock.append(file);
    af?.apply(file, fbKey);
    d.append(dock);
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
  const OUTCOMES = ['Lower after', 'Not lower', 'Waiting', 'Time limit', 'No signature'];
  function impactRow(x, t) {
    const { word, tone, rate } = landedRow(t, x);
    const group = { 'Not lower after': 'Not lower', 'Rate not available: time limit': 'Time limit',
      'Waiting for commits': 'Waiting', 'Not measured': 'No signature', 'Not enough commits': 'Waiting' }[word] || word;
    const s = t && sidesOf(t);
    if (!s) return { x, word, tone, rate, group };
    const { a, b } = s;
    const delta = b.hits && b.exposed && a.exposed ? ` (${pct((a.hits * b.exposed) / (b.hits * a.exposed) - 1)})` : '';
    return { x, word, tone, group, rate: `${b.hits} of ${b.exposed} → ${a.hits} of ${a.exposed}${delta}` };
  }
  function landed(xs, f, repo) {
    const h = S.ctx.h, box = h('section', 'tests-patterns-landed'), bar = h('div', 'tests-act-row vfy-filters');
    box.dataset.item = 'landed';
    const rows = xs.filter(({ x, group, word }) => (!f.outcome || f.outcome === group) && matches(f, x, word));
    const head = h('div', 'tests-act-row');
    head.append(h('h4', '', 'Effectiveness Scorecard'), h('span', 'vfy-utility', `Showing ${rows.length} of ${xs.length} landed`));
    box.append(head);
    const groups = [...new Set([...OUTCOMES, ...xs.map((r) => r.group)])];
    const strip = h('div', 'patterns-outcomes'), filters = [['', `All (${xs.length})`]];
    groups.forEach((name, i) => {
      const count = xs.filter((r) => r.group === name).length;
      const label = `${name} (${count})`;
      filters.push([name, label]);
      if (!count) return;
      const segment = h('span');
      segment.style.flex = String(count);
      segment.style.background = `var(--${['ok', 'warn', 'info', 'bad', 'quiet'][i] || 'purple'})`;
      segment.title = label;
      strip.append(segment);
    });
    if (xs.length) box.append(strip);
    if (xs.length && xs.every((r) => r.group === 'No signature')) {
      box.append(h('p', 'vfy-guards', 'No landed pattern has a signature the scan can count. The scan needs a signature or a match to compare commits.'));
    }
    options(bar, f, 'outcome', filters);
    bar.append(search(f));
    box.append(bar);
    verify().table(box, ['Pattern', 'Summary', 'Before → After', 'Outcome'], page(box, rows, f).map(({ x, word, tone, rate }) => {
      const tr = h('tr', 'tests-patterns-after'), out = h('td');
      tr.dataset.item = `landed:${x.id}`;
      out.append(S.ctx.chip(word, tone), evidence(x, repo));
      tr.append(filled('td', null, `\`${x.id}\``, repo), filled('td', 'tests-patterns-summary', x.summary || '', repo), h('td', null, rate), out);
      return tr;
    }), xs.length ? 'No outcomes match these filters.' : 'No landed patterns measured yet.');
    return box;
  }
  function history(l, repo, f) {
    const h = S.ctx.h, box = h('section', 'tests-patterns-history'), bar = h('div', 'tests-act-row');
    const earlier = earlierOf(l, ps().patterns), closed = closedOf(ps().patterns), xs = [...earlier, ...closed];
    options(bar, f, 'kind', [['', `All (${xs.length})`], ['earlier', `Earlier (${earlier.length})`], ['closed', `Closed (${closed.length})`]]);
    const head = h('div', 'tests-act-row');
    head.append(h('h4', '', 'Pattern History'), bar);
    box.append(head, tierBar(xs, f));
    const kind = (x) => x.status === 'closed' ? 'closed' : 'earlier';
    const rows = xs.filter((x) => (!f.kind || f.kind === kind(x)) && matches(f, x, x.status, x.dismissReason, x.closedReason, x.filedIssue));
    const part = page(box, rows, f);
    verify().table(box, ['Pattern', 'Tier', 'Summary', 'Status', 'Date'], part.map((x) => {
      const tr = h('tr'), state = h('td'), id = filled('td', null, `\`${x.id}\``, repo);
      tr.dataset.item = `${kind(x)}:${x.id}`;
      if (x.severity) id.append(' ', S.ctx.chip(x.severity, TONE[x.severity] || 'quiet'));
      if (x.status === 'proposed') state.append(S.ctx.chip('Proposed', 'info'));
      else state.append(...statusEls(x, repo));
      state.append(evidence(x, repo));
      const day = dayOf(x.status === 'closed' ? x.closedAt : x.writtenAt);
      tr.append(id, h('td', null, x.tier || '—'), filled('td', 'tests-patterns-summary', x.summary || '', repo), state, h('td', null, day || 'Unknown'));
      return tr;
    }), 'No patterns match this view.');
    return box;
  }

  function patternsPart(chips) {
    const h = S.ctx.h, el = h('section', 'tests-patterns vfy-panel'), a = running(), l = latest(), s = sent(a);
    const repo = S.ctx.text.repoOf({ repoUrl: S.d.repoUrl });
    if (S.psRepo !== S.d.repo) {
      S.psRepo = S.d.repo;
      S.psFilters = {};
      S.psTab = TABS[0];
      S.psPick = null;
      S.psArmed.clear();
    }
    const pk = l && picks(l), pats = l ? openOf(patternsOf(l), ps().patterns) : [];
    const byId = new Map(pats.map((p) => [p.id, p]));
    const shown = l ? cardsOf(l).filter((c) => byId.has(c.pattern)) : [];
    const pending = shown.filter((c) => !gone(c.pattern) && !filedOf(l, c.n)).map((c) => byId.get(c.pattern));
    const harm = l ? openRows(l, 'harm', pk, S.d.healsOpen).length : 0;
    const drop = l ? openRows(l, 'drop', pk, S.d.healsOpen).length : 0;
    const clusters = l ? batches(l) : [];
    const ready = clusters.filter((c) => !clusterState(c, pk, S.d.healsBatched).done).length;
    const counts = tracked(), byPattern = new Map(counts.map((t) => [t.id, t]));
    const impact = list(ps().patterns).filter((x) => obj(x) && typeof x.id === 'string' && x.status === 'landed')
      .map((x) => impactRow(x, byPattern.get(x.id)));
    const historyCount = earlierOf(l, ps().patterns).length + closedOf(ps().patterns).length;
    const { strip, tabs } = facts(pending, shown.length - pending.length, harm, drop, clusters.length, ready, impact, counts, historyCount);
    const scan = ps(), n = num(scan.commitsSinceWatermark);
    const info = typeof scan.watermarkSha === 'string' ? `${n === null ? 'Unknown commits' : plural(n, 'commit', 'commits')} since last scan · Watermark ${scan.watermarkSha.slice(0, 7)}` : 'Not scanned yet';
    el.append(verify().panelHeadEl(chips, info), strip);
    const review = a || scan.status;
    if (review?.total) {
      const active = review.activeWindow ? ` Reviewing window ${review.activeWindow}.` : '';
      const reason = review.partialReason ? ` Review stopped. ${review.partialReason}` : '';
      const next = review.canContinue ? ' Run the same scan to continue.' : '';
      el.append(filled('p', 'board-from', `${review.scannedCommits} commits scanned. Reviewed ${review.reviewed} of ${review.total} evidence windows. ${review.remaining} remaining.${active}${reason}${next}`, repo));
    }
    const day = l && dayOf(l.start || l.end);
    const mark = h('span', 'tests-patterns-mark', l ? `Last scan: ${S.ctx.when(l.end || l.start, { showZone: true })} · ${plural(pats.length, 'pattern', 'patterns')}, ${plural(shown.length, 'card', 'cards')}.` : 'No completed scan yet.');
    if (day) tabs.append(h('span', 'vfy-utility', `Counts as of ${day}`));
    if (a || (s && s.state !== 'refused' && !late(s))) {
      const live = a ? runBox(a) : sentBox(s);
      live.tabIndex = -1;
      live.append(mark);
      el.append(live);
    } else el.append(...runRow(s, mark));
    el.append(tabs);
    const f = S.psFilters[S.psTab] ||= {};
    if (S.psTab === TABS[3]) el.append(history(l, repo, f));
    else if (S.psTab === TABS[2]) el.append(landed(impact, f, repo));
    else if (!l) return el;
    else if (S.psTab === TABS[1]) el.append(...triage(l, shown, pk, repo));
    else el.append(proposals(l, pats, shown, pk, repo, f, pending.length));
    return el;
  }
  window.DASH_APP.part('tests-patterns', function (shared) {
    ({ S, pct, ROWS, num, list, obj, tests, button, say, send, actNow, copy, actions, live, tmodel, field, plural, seatSelect,
      modelsOf, effortsOf, editor, editOf, fileCards, filedOf, MODEL, NO_SEAT, BODY_MAX, draw, progress, SENDING, WAIT, CAME } = shared);
    NAME = shared.ACTS['pattern-scan'];
    Object.assign(S, { psForm: { mode: 'incremental', source: null, area: '', diff: '', cli: '', model: '', effort: '' }, psPick: null, psArmed: new Map(), psSent: new Map(), psHealsSent: new Map(), psTab: TABS[0], psFilters: {} });
    return { patternsPart, proposalRows, impactRow, landedRow, effLine, patternRow, openOf, closedOf, earlierOf, clusterState, openRows };
  });
})();

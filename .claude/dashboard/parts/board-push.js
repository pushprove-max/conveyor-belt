// SPDX-License-Identifier: Apache-2.0
// The Board's Push landed and full test suite panel (pushTest), how the open issues split (its counts filter), and the row of each open
// parent's parts. Part of panels/board.js, which asks for it by name (DASH_APP.use) and gives it what it uses; boot.js
// loads it before the panels.
(() => {
  'use strict';
  // What this part uses of panels/board.js, set when board.js asks for the part (DASH_APP.part, at the end).
  let STEP, S, num, waitsOn, issues, notPushed, waitsOnly, PART, elOf, send, button, arm, filtering,
    clearFilters, unshaped, drawerButton, draw, readOf, shape, SHARED;
  // ---- what landed and is not pushed, and the full test suite (the part's unpushed and fullTest) ----
  // Actions, not rules: Push landed (the full test suite on main, then, green, the push of the commit it tested), Push
  // now (the push alone, below) and Run full test suite (the suite on main by itself, pushing nothing), with the run under way and the last
  // result: each failed case and what was done with it, and beside a red run Push anyway, on a second click whose words
  // name the failed cases, sent with that run's id so a later red run is not what it pushes over. A full run costs time
  // and a push cannot be undone: each acts on a second click (guarded). A button that cannot work is greyed, and says
  // why beside it.
  // The Board record of the project whose controls pushTest draws now (R, set only while it draws them), else the
  // project shown (S.d). other(): that project's name when it is not the one shown, else undefined: an action drawn for
  // it goes to it (send's repo), and its arm keys start with it, so a first click in one project's controls never arms
  // another's.
  let R = null;
  const rec = () => R || S.d;
  const other = () => (R && R.repo !== S.d.repo ? R.repo : undefined);
  const fullOf = () => (rec().fullTest && typeof rec().fullTest === 'object' ? rec().fullTest : null);
  const unpushed = () => (Array.isArray(rec().unpushed) ? rec().unpushed : null);
  const short = (sha) => (typeof sha === 'string' ? sha.slice(0, 12) : '');
  // A change that costs money or time ('spend') or cannot be undone ('final') acts on a second click within ARM_MS: the
  // first turns the button to `ask` (its consequence, for a final one). key names it apart from every other. A kept
  // button (rows()) has the attributes of the last draw, and its click reads its key there (data-arm), and go reads
  // what it acts on there (go(b)), the project it goes to too (data-to, toOf): the handler is the first draw's, and a
  // section drawn first for the project shown is another project's once another project is steered. ms: how long the
  // first click waits (arm()'s own, ARM_MS, when not given; Close issue on the Queue page's bar waits longer).
  function guarded(k, tier, text, ask, act, label, go, ms) {
    const key = other() ? `${other()}:${k}` : k, on = S.armed === key, d = rec();
    const b = button(on ? ask : text, tier === 'final' ? 'btn-final' : 'btn-cost', act, on ? ask : label, () => {
      if (S.armed !== b.dataset.arm) { arm(b.dataset.arm, ms); return; }
      S.armed = false;
      go(b);
    });
    b.dataset.arm = key;
    b.dataset.to = d && typeof d.repo === 'string' ? d.repo : '';
    b.dataset.guard = tier;
    b.setAttribute('aria-pressed', String(on));
    if (on) b.dataset.armed = '';
    return b;
  }
  // The project a guarded button b acts on, as its last draw set it (send's repo; '' sends to the project shown).
  const toOf = (b) => b.dataset.to || undefined;
  // Why neither button can work, or null when they can: no suite in the pack, or a run under way (a second press is
  // refused on the host too).
  function fullOff(f = fullOf()) {
    if (!f) return 'Conveyor on the build machine is too old to run this project\'s full test suite from here';
    // The snapshot's why names the setting's file key: said in plain words instead.
    if (f.command !== true) return 'this project has no full test suite set up for Conveyor';
    if (f.running && typeof f.running === 'object') return `a full test run is under way on ${short(f.running.sha)}, and one runs at a time`;
    return null;
  }
  // A failed case of a run and what was done with it: its fix card (and why it is not a new one, when it is not), on the
  // flaky record, declined with the reason (which says it is outside the code), or not confirmed as a code bug, with
  // why (no issue filed). A verdict VERDICTS does not know: not judged.
  function caseItem(x) {
    const h = S.ctx.h, li = h('li', 'board-push-case'), v = VERDICTS.find(([k]) => k === x.verdict);
    li.dataset.verdict = String(x.verdict || '');
    li.dataset.case = String(x.case || '');  // its key in place (board-rows.js), so a refresh keeps each case's own row
    const what = x.verdict === 'flaky' ? `flaky: ${window.DASH_APP.text.rerunSaid(x)}` : (v ? v[4](x) : NOT_JUDGED);
    li.append(h('span', 'board-push-name', String(x.case || '')), window.DASH_APP.text.fill(h('span', 'board-from'), what, null, new Set(), 'declined'));
    return li;
  }
  // The verdicts of a failed case, in the order the fold's summary counts them: [verdict, its count word for one, for
  // more, the tile's kind, its row's words for case x (caseItem)]. One table for both, so the rows and the summary
  // never disagree on which verdicts there are.
  const NOT_JUDGED = 'not judged';
  const VERDICTS = [
    ['fix', 'confirmed as a code bug', 'confirmed as code bugs', 'bad',
      (x) => `${num(x.issue) !== null ? `fix card #${x.issue}${x.reused ? ' (reused)' : ''}` : 'no fix card filed'}${x.why ? `: ${x.why}` : ''}`],
    ['flaky', 'flaky', 'flaky', 'warn', () => 'flaky: passed its one rerun'],
    ['declined', 'declined', 'declined', null, (x) => `declined: ${x.why || 'outside the code'}`],
    ['unconfirmed', 'not confirmed as a code bug', 'not confirmed as code bugs', null, (x) => `not confirmed as a code bug, no issue filed${x.why ? `: ${x.why}` : ''}`]];
  // The failed cases fold's summary, as count tiles [n, word, kind]: how many cases first, then how many of each
  // verdict (VERDICTS' words), in VERDICTS' order, a verdict with none left out. [[3, 'failed cases', 'bad'],
  // [1, 'confirmed as a code bug', 'bad'], [2, 'not confirmed as code bugs', null]].
  function caseCounts(cases) {
    const all = Array.isArray(cases) ? cases : [];
    const of = (v) => all.filter((x) => (x && x.verdict) === v).length;
    const known = new Set(VERDICTS.map(([v]) => v));
    const rest = all.filter((x) => !known.has(x && x.verdict)).length;
    const parts = VERDICTS.map(([v, one, many, kind]) => [of(v), one, many, kind]).concat([[rest, NOT_JUDGED, NOT_JUDGED, null]])
      .filter(([n]) => n > 0).map(([n, one, many, kind]) => [n, n === 1 ? one : many, kind]);
    return [[all.length, all.length === 1 ? 'failed case' : 'failed cases', 'bad'], ...parts];
  }
  // How many failed cases of run x were not confirmed as code bugs (its line's unconfirmed): none filed an issue. null
  // for a run with none, or a line from before the field.
  function unconfirmedNote(x) {
    const n = Array.isArray(x.unconfirmed) ? x.unconfirmed.length : 0;
    if (!n) return null;
    const p = S.ctx.h('p', 'board-from');
    p.append(S.ctx.text.count(n, `${n === 1 ? 'failure' : 'failures'} not confirmed as ${n === 1 ? 'a code bug' : 'code bugs'}`, 'warn'), ': no issue filed');
    p.dataset.figure = 'unconfirmed';
    return p;
  }
  // How long run x waited for the cards' test runs (its line's yieldSec): it starts no new test file while a card's
  // test run waits for a test slot. null for a run that did not wait, or a line from before the field. The Tests page's
  // Suite speed box (parts/tests-suite.js) draws it too, for its run, through DASH_APP.yieldNote, with its own ctx.
  function yieldNote(x, ctx = S.ctx) {
    const s = num(x.yieldSec);
    if (!s || s < 0) return null;
    const p = ctx.h('p', 'board-from', `Waited ${ctx.dur(s)} for card test runs to get a test slot`);
    p.dataset.figure = 'yield';
    return p;
  }
  // A run that ended with no result (state error) more than this long ago is no longer shown as a current error.
  const OLD_ERROR_MS = 24 * 3600000;
  // The last run (or push over a red suite) and its outcome, with its age (lastLine); beside a red run with landed
  // commits to push, Push anyway. A red run keeps its chip at any age.
  function lastResult(x) {
    const h = S.ctx.h, box = h('div', 'board-push-last'), cases = issues(x.cases), at = short(x.sha), p = x.pushed && typeof x.pushed === 'object' ? x.pushed : null;
    box.dataset.state = String(x.state || '');
    const pushed = p ? (p.ok ? `pushed ${at}` : `the push failed: ${p.reason || 'Conveyor recorded no reason'}`) : 'Conveyor pushed nothing';
    box.append(...lastLine(x, at, cases, pushed));
    return runParts(box, x, cases);
  }
  // The parts under the line that belong to a run x of the action (fullTest.last): what it reused, the failures not
  // confirmed, its test-slot wait, the failed-cases fold and Push anyway, appended to box (lastResult, wholeResult).
  function runParts(box, x, cases = issues(x.cases)) {
    const h = S.ctx.h, scope = reusedScope(x);
    if (scope) box.append(scope);
    const unconfirmed = x.kind === 'run' ? unconfirmedNote(x) : null;
    if (unconfirmed) box.append(unconfirmed);
    const gave = x.kind === 'run' ? yieldNote(x) : null;
    if (gave) box.append(gave);
    if (cases.length) {
      // Closed on first draw: a red run can list a hundred cases. A kept row takes its new copy's attributes (board-rows.js
      // sync), so the fold the reader opened is drawn open as it is drawn now, else from S.casesOpen (foldOpen). The
      // handler is the first draw's on a kept fold: it reads the run's key from the fold, which each draw sets.
      const det = h('details', 'board-push-fold'), ul = h('ul', 'board-push-cases');
      det.dataset.run = `${rec().repo || ''}:${x.id || x.time || ''}`;
      det.open = foldOpen(det.dataset.run, (y) => y.dataset.run === det.dataset.run);
      det.addEventListener('toggle', (e) => { const d = e.currentTarget; if (d.open) S.casesOpen.add(d.dataset.run); else S.casesOpen.delete(d.dataset.run); });
      cases.forEach((c) => ul.append(caseItem(c)));
      // The tiles in one wrapping row with the facts' gap (.fact-row), beside the fold's marker.
      const sum = h('summary', 'board-push-sum'), tiles = h('span', 'fact-row');
      tiles.append(...caseCounts(cases).map(([n, word, kind]) => S.ctx.text.count(n, word, kind)));
      sum.append(tiles);
      det.append(sum, ul);
      box.append(det);
    }
    const anyway = anywayButton(x, cases);
    if (anyway) box.append(anyway);
    return box;
  }
  // The whole days an error run x is old at read (ms: the project's snapshot time, board.js readOf; null: the page's
  // clock) when that is over OLD_ERROR_MS, else null: such a run shows as one muted line with no chip (lastLine).
  function oldDays(x, read, ctx) {
    const t = ctx.parse(x.time), age = t === null ? null : (read ?? ctx.now()) - t;
    return x.kind !== 'anyway' && x.state === 'error' && age !== null && age > OLD_ERROR_MS ? Math.floor(age / OLD_ERROR_MS) : null;
  }
  // The newest full test run's oldDays in the project view at read, and in each other project Push & Checks draws from
  // whole (pushScope, at its own snapshot time), as text: board.js's render redraws when it changes, so a snapshot that
  // differs only in its read time takes the chip off at the cutoff and counts the days on.
  function agedMark(view, read, ctx, whole = null) {
    const one = (d, at) => {
      const f = d && typeof d.fullTest === 'object' ? d.fullTest : null, x = f && f.last && typeof f.last === 'object' ? f.last : null;
      return x ? String(oldDays(x, at, ctx)) : '';
    };
    const others = whole ? pushScope(whole, view, ctx.param('project')).recs.filter((d) => d !== view) : [];
    return [one(view, read), ...others.map((d) => `${d.repo}:${one(d, readOf(d, ctx))}`)].join(' ');
  }
  // The chip and head line of the last run x (lastResult), with its age; an error run over OLD_ERROR_MS old at the
  // project's snapshot time (S.read) is one muted line with no chip. The reason is drawn as the Board's shared text.
  function lastLine(x, at, cases, pushed) {
    const h = S.ctx.h, fill = window.DASH_APP.text.fill, days = oldDays(x, other() ? readOf(rec(), S.ctx) : S.read, S.ctx);
    if (days !== null) {
      return [fill(h('span', 'board-from'), `The last full test, ${days} ${days === 1 ? 'day' : 'days'} ago, ended without a result: ${x.reason || 'Conveyor recorded no reason'}`, null, new Set(), 'declined')];
    }
    const head = fill(h('span', 'board-push-head'), lastHead(x, at, cases, pushed), null, new Set(), 'declined');
    // The space and the age in one span: a redraw with no time drops both (the patch keeps a bare text node).
    if (S.ctx.parse(x.time) !== null) { const age = h('span', 'board-push-age', ' '); age.append(S.ctx.since(x.time, ' ago')); head.append(age); }
    return [S.ctx.chip(x.kind === 'anyway' ? 'pushed anyway' : String(x.state || ''), x.state === 'passed' && x.kind !== 'anyway' ? 'ok' : 'warn'), head];
  }
  // The head line of the last run x (lastResult), on commit at, with its failed cases and what it pushed. A flaky run's
  // cases passed their one rerun; of a record an older engine saved (rerunSaid, app-text.js) the line says only that
  // they passed when run again, and each case's row says how.
  function lastHead(x, at, cases, pushed) {
    if (x.kind === 'anyway') return `${x.by || 'The owner'} pushed over a red suite: ${pushed}`;
    if (x.state === 'passed') return `Passed on ${at}; ${pushed}`;
    if (x.state === 'flaky') {
      const one = window.DASH_APP.text.rerunSaid({}), how = cases.every((c) => window.DASH_APP.text.rerunSaid(c) === one) ? 'passed their one rerun' : 'passed when run again';
      return `Flaky on ${at}: ${cases.length} ${cases.length === 1 ? 'case' : 'cases'} failed in the run and ${how}; ${pushed}`;
    }
    if (x.state === 'failed') return `Failed on ${at}: ${cases.length} ${cases.length === 1 ? 'case' : 'cases'} failed, and Conveyor pushed nothing${x.push ? '. When main is green, press Push landed again.' : ''}`;
    // A pass its time limit stopped (fulltest.sh, state cut) ran some cases: its reason says how many.
    if (x.state === 'cut') return `Cut short on ${at}: ${x.reason || 'stopped at its time limit'}, and Conveyor pushed nothing`;
    return `Did not run on ${at}: ${x.reason || 'Conveyor recorded no reason'}`;
  }
  // A run that reused the results of an earlier whole-suite run (a full test's, Push landed's or a release's): the
  // green run it took with no test run, or how many files it reran; null for another run.
  function reusedScope(x) {
    const u = x.kind === 'run' && x.reused && typeof x.reused === 'object' && Array.isArray(x.reused.ran) && num(x.reused.kept) !== null ? x.reused : null;
    if (!u) return null;
    const n = u.ran.length, scope = S.ctx.h('span', 'board-from', !n
      ? `Reused the green run of ${typeof u.time === 'string' ? S.ctx.clock(u.time) : 'an earlier time'} on ${short(u.sha)}`
      : `Reran ${n} ${n === 1 ? 'file' : 'files'}, reused ${u.kept} passed ${u.kept === 1 ? 'file' : 'files'} from ${short(u.sha)}`);
    scope.dataset.figure = 'suite-scope';
    return scope;
  }
  // Whether red run x's commit can hold a landing of un (unpushed: {sha, since}), which `full-test anyway` asks
  // (fullowed, conveyor/lib/fulltest.sh: a landing in the history of that commit). The Board cannot see that history, so
  // the engine judges, and the Board leaves out only what the engine surely refuses: each landing landed after the run
  // started (x.started, falling back to x.time when absent), so none can be in the commit the run checked out. A landing
  // that is the run's commit, or that landed before that cutoff, can be in it; a time not known counts as can.
  const runHolds = (x, un) => {
    const at = S.ctx.parse(x.started) ?? S.ctx.parse(x.time);
    return issues(un).some((u) => isObj(u) && ((typeof x.sha === 'string' && u.sha === x.sha) || at === null || !(S.ctx.parse(u.since) > at)));
  };
  // Whether red run x can be pushed over (Push anyway): a failed action run with a 12-hex id, landed commits in un
  // that its commit can hold (runHolds), a configured full test command and no run under way.
  const canAnyway = (x, f, un) => Boolean(isObj(x) && x.kind === 'run' && x.state === 'failed'
    && /^[0-9a-f]{12}$/.test(String(x.id || '')) && Array.isArray(un) && runHolds(x, un) && isObj(f) && f.command === true && !f.running);
  // Push anyway, beside a red run x whose commit holds landed commits to push (canAnyway); null when it is not offered.
  function anywayButton(x, cases) {
    const f = fullOf(), un = unpushed();
    if (!canAnyway(x, f, un)) return null;
    // A push cannot be undone: a second click whose words say what it pushes over.
    const names = cases.map((c) => c.case).filter(Boolean);
    const ask = `Click again: push ${un.length} landed ${un.length === 1 ? 'card' : 'cards'} over a red suite, with no new run. ${names.length ? `These cases failed: ${names.join(', ')}.` : 'The run named no failed case.'}`;
    const b = guarded(`anyway:${x.id}`, 'final', 'Push anyway', ask, 'push-anyway', 'Push what landed over this red suite, with no new run', (at) => send('full-test', ['anyway', at.dataset.run], null, toOf(at)));
    b.dataset.run = String(x.id);
    return b;
  }
  // What runs at each stage of a push (pushing() in conveyor/lib/push.sh); a record with no stage is the hook's.
  const PUSH_STAGE = { worktree: 'Getting the worktree ready', choosing: 'Choosing the test files',
    checking: 'Checking which test files can be skipped',
    tests: 'Tests before the push running', ready: 'Getting the push ready (worktree, dependencies, test slot)',
    hook: 'Pre-push hook running', push: 'Push running with no pre-push hook', ended: 'git push ended, finishing the push', pushed: 'Pushed, waiting for GitHub' };
  // The push (health's pushing and pushLast), so a slow push is told from a stuck one. In progress: what runs (its
  // stage, PUSH_STAGE), since when, on which commit, its process and the time it has taken, then the last lines of
  // its log (pushTail); stale, with its log, when its process is gone and it did not end. Else the last push
  // that ended: passed, or failed with the failed check and its log, or started no push; and main still ahead of the
  // remote (the last push's ahead, which health counts again from main at each read: lib/views.sh). Under a push in
  // progress: the push's own ahead, counted from main now, so a landing since the last push counts, and a first push
  // has it too. null: none.
  function pushState() {
    const d = rec(), h = S.ctx.h, r = d.pushing && typeof d.pushing === 'object' ? d.pushing : null, l = d.pushLast && typeof d.pushLast === 'object' ? d.pushLast : null;
    const box = h('div', 'board-push-state');
    if (r?.unknown) {
      box.append(h('span', 'board-push-bad', r.unknown));
      return box;
    }
    if (r) { pushRunning(box, { ...r, unreachable: d.unreachable }); box.append(...pushAhead(r)); return box; }
    if (!l) return null;
    return pushEnded(box, l);
  }
  const pushStr = (v) => (typeof v === 'string' ? v : ''), pushOn = (sha) => (pushStr(sha) ? ` on ${short(sha)}` : '');
  const pushLog = (f) => (pushStr(f) ? [S.ctx.h('span', 'board-from', `Log: ${f}`)] : []);
  // Main still ahead of the remote, by the push record l (pushState); none when l counts no commit. Its first
  // class is its own: the in-place redraw (ctx.patch) pairs a child by its tag and first class, so a running push that
  // turns stale would put its stale line in this node, after the log.
  const pushAhead = (l) => (l && num(l.ahead) ? [S.ctx.h('span', 'board-push-ahead board-push-bad',`Main is still ${l.ahead} ${l.ahead === 1 ? 'commit' : 'commits'} ahead of the remote.`)] : []);
  // The push in progress r (pushState) in box: what runs and since when, or stale.
  function pushRunning(box, r) {
    const h = S.ctx.h;
    box.dataset.state = r.stale === true ? 'stale' : 'running';
    const pid = num(r.pid) !== null ? `pid ${r.pid}` : '';
    if (r.stale === true) {
      box.append(...window.UNITS.pushWarning(h, r), ...pushLog(r.log));
      return box;
    }
    const step = ['retry', 'search', 'tests'].includes(r.stage) && window.UNITS.pushProgress(r);
    const what = step?.text ? `${step.tag}: ${step.text}` :
      (typeof r.stage === 'string' && Object.prototype.hasOwnProperty.call(PUSH_STAGE, r.stage) ? PUSH_STAGE[r.stage] : '') || PUSH_STAGE.hook;
    const head = h('span', 'board-from', `${what}${pushOn(r.sha)}${typeof r.since === 'string' ? ` since ${S.ctx.clock(r.since)}` : ''}${pid ? ` · ${pid}` : ''}`);
    if (typeof r.since === 'string') head.append(' · ', S.ctx.since(r.since, ''));
    box.append(head, ...window.UNITS.pushWarning(h, r));
    if (step?.file) box.append(window.UNITS.pushFile(h, step));
    for (const [label, file] of step?.facts || []) {
      const failure = h('span', 'board-push-bad', label + ': ');
      failure.append(h('code', null, file));
      box.append(failure);
    }
    box.append(...pushCarries(r), ...pushTail(r), ...pushLog(r.log));
    return box;
  }
  // The output of the push in progress r (pushRunning): the last lines of its log that are not blank (health's
  // pushing.tail) in the shared terminal box, so each line the pre-push hook wrote shows, not the newest alone; and its
  // newest line or last "N/M passed" (line) above it when the box does not hold that line. A record from before tail:
  // that line alone.
  // The box it replaces (was) keeps the Wrap the reader turned on, over each new line the hook writes.
  function pushTail(r) {
    const tail = Array.isArray(r.tail) ? r.tail.filter((x) => typeof x === 'string') : [];
    const line = pushStr(r.line) && !tail.includes(r.line) ? [S.ctx.h('span', 'board-push-line', r.line)] : [];
    const sec = drawnSection(), was = sec ? sec.querySelector('.board-push-state > .term-box') : null;
    return tail.length ? [...line, S.ctx.text.termBox(tail.join('\n'), { title: 'Push log', was })] : line;
  }
  // rec()'s section of Push & Checks as the last draw put it in the page (pushTests sets its data-repo), or null.
  function drawnSection() {
    const repo = String(rec().repo);
    return Array.from(document.querySelectorAll('.board-pushes > section.board-push')).find((x) => x.dataset.repo === repo) || null;
  }
  // Whether the fold of key in rec()'s section (pick finds it among the drawn folds) is drawn open: as the page shows
  // it now, else (no such fold drawn) as S.casesOpen holds it. S.casesOpen alone lags the reader's click: the toggle
  // event it queues can come after a redraw, which would close the fold (the lint fold reads its drawn fold too:
  // parts/app-steps.js).
  function foldOpen(key, pick) {
    const sec = drawnSection(), was = sec ? Array.from(sec.querySelectorAll('details.board-push-fold')).find(pick) : null;
    return was ? was.open : S.casesOpen.has(key);
  }
  // The cards the push in progress r carries (health's pushing.cards) and how long the whole push has run (started):
  // the time above starts again at each stage, and a hook that writes nothing gives no line. None from a record without them.
  function pushCarries(r) {
    const h = S.ctx.h, cards = Array.isArray(r.cards) ? r.cards.filter((c) => c && typeof c === 'object') : null;
    if (!cards && typeof r.started !== 'string') return [];
    const names = (cards || []).map((c) => (num(c.issue) ? `#${c.issue}` : pushStr(c.card))).filter(Boolean);
    const el = h('span', 'board-from', cards ? (names.length ? `Cards in this push: ${names.join(', ')}` : 'No landed card in this push') : '');
    if (typeof r.started === 'string') el.append(`${cards ? ' · ' : ''}Push started ${S.ctx.clock(r.started)} · `, S.ctx.since(r.started, ''));
    return [el];
  }
  // The last push that ended, l (pushState), in box.
  function pushEnded(box, l) {
    const h = S.ctx.h;
    const who = l.by === 'now' ? 'Push now' : l.by === 'full' ? 'Push landed' : 'The push';
    const ahead = pushAhead(l);
    box.dataset.state = l.started === false ? 'none' : l.ok === true ? 'passed' : 'failed';
    const text = l.started === false ? `${who} started no push${pushStr(l.why) ? `: ${l.why}` : ''}.`
      : l.ok === true ? `${who}${pushOn(l.sha)} passed.` : `${who}${pushOn(l.sha)} failed${pushStr(l.check) ? `: ${l.check} failed` : ''}.`;
    const head = h('span', l.ok === true && l.started !== false ? 'board-from' : 'board-push-bad', text);
    if (typeof l.time === 'string') head.append(' ', S.ctx.since(l.time, ' ago'));
    box.append(head, ...(l.ok === true ? [] : pushLog(l.log)), ...ahead);
    return box;
  }
  // The help line under the first reason a button cannot work, for control record c: how Conveyor pushes on its own,
  // together when its rules have Batch pushes after combined tests On, else each card by itself.
  function autoPushHelp(c) {
    const rules = isObj(c) && isObj(c.rules) ? c.rules : {};
    return rules.pushbatch === true
      ? 'With the rules Auto-push landed cards and Batch pushes after combined tests On (Rules page), Conveyor pushes the cards together after their combined test run has passed.'
      : 'With the rule Auto-push landed cards On (Rules page), Conveyor pushes each card by itself.';
  }
  // The control record in force for rec()'s project: one a control answer brought (a rule turned on the Rules page)
  // until a snapshot has it (projectOf, parts/board-seats.js), else the snapshot's.
  function ctlNow() {
    const P = SHARED.projectOf(rec().repo);
    return P ? P.ctl : isObj(rec().control) ? rec().control : null;
  }
  // The two actions, with what they act on: the landed cards origin lacks, each by its issue, and the suite's run.
  function pushTest() {
    const h = S.ctx.h, el = h('section', 'board-push'), un = unpushed(), f = fullOf(), off = fullOff();
    el.setAttribute('aria-label', 'Push what landed, and the full test suite');
    el.append(landedCtl(un, f, off), fullCtl(f, off));
    const merge = mergeCtl();
    if (merge) el.append(merge);
    // One help line, under the first reason a button cannot work (none while each one can).
    const why = el.querySelector('.board-push-why');
    if (why) why.insertAdjacentElement('afterend', h('p', 'board-from help-line', autoPushHelp(ctlNow())));
    return el;
  }
  const isObj = (x) => !!x && typeof x === 'object' && !Array.isArray(x);
  // Whether Board record d has something to push or check: landed commits origin lacks, a push in progress (or stale),
  // a full test run under way or red, a release's suite under way or red as the FULL TEST SUITE line shows it
  // (releaseRunning, newestRun), an open Landing PR, or a check run of its own.
  function pushBusy(d) {
    const f = isObj(d.fullTest) ? d.fullTest : null, rel = isObj(d.releaseRun) && d.releaseRun.kind === 'release' ? d.releaseRun : null;
    const relRed = () => { const { run } = newestRun(f, rel); return !!run && run.kind === 'release' && run.state === 'failed'; };
    return (Array.isArray(d.unpushed) && d.unpushed.length > 0) || isObj(d.pushing) || !!(f && (isObj(f.running) || (isObj(f.last) && f.last.state === 'failed')))
      || relSuiteOn(rel) || relRed()
      || (isObj(d.landingPr) && Number.isInteger(d.landingPr.number)) || (Array.isArray(d.checkRuns) && d.checkRuns.some((x) => isObj(x) && x.repo === d.repo));
  }
  // The Board records Push & Checks draws controls for (the mockup's: each project in scope with something to push or
  // check). whole: the Board's part as the page holds it ({repo, repos: every project on the host, others: {repo: its
  // record}}); view: the project shown; only: the project the page is filtered to (?project=), or null. With a filter
  // that names a project of repos, or one project on the host: view alone. Else each project of repos the page holds a
  // record of (view for the project shown, whole for its own, else others'), in that order, kept when pushBusy; with
  // none kept, every one. missing: the projects of repos the page holds no record of (a live feed's snapshot), in order.
  function pushScope(whole, view, only) {
    if (!isObj(view)) return { recs: [], missing: [] };
    const repos = isObj(whole) && Array.isArray(whole.repos) ? [...new Set(whole.repos.filter((r) => typeof r === 'string' && r))] : [];
    if ((only && repos.includes(only)) || repos.length < 2) return { recs: [view], missing: [] };
    const others = isObj(whole.others) ? whole.others : {};
    const held = repos.map((r) => [r, r === view.repo ? view : r === whole.repo ? whole : Object.hasOwn(others, r) && isObj(others[r]) ? others[r] : null]);
    const recs = held.filter(([, d]) => d).map(([, d]) => d), busy = recs.filter(pushBusy);
    return { recs: busy.length ? busy : recs, missing: held.filter(([, d]) => !d).map(([r]) => r) };
  }
  // Push & Checks' controls (pushTest), one section a project of pushScope, each named by its project's tag when there
  // are more than one, or when the one section is another project's than the one shown. whole: the Board's part as the
  // page holds it (board.js's S.raw). ask: the panel is in view (on its tab, and not marked data-ct-off, as index.html
  // marks a panel of another view). In view, the page asks for each project's record it lacks (ctx.askProject), and a
  // line under the controls says which are asked for, or why one did not come. The ask's end, failed or not, draws the
  // Overview's parts again (askOne, parts/app-tabs.js), this panel with them.
  function pushTests(whole, ask) {
    const h = S.ctx.h, { recs, missing } = pushScope(whole, S.d, S.ctx.param('project'));
    const out = recs.map((d) => {
      R = d === S.d ? null : d;
      try {
        const el = pushTest();
        el.dataset.repo = String(d.repo);
        // Named when another project's: the steering bar names the project shown, not this one.
        if (recs.length > 1 || d !== S.d) el.prepend(S.ctx.tag(d.repo));
        return el;
      } finally { R = null; }
    });
    const said = ask && typeof S.ctx.askProject === 'function' ? missing.map((r) => [r, S.ctx.askProject(r)]).filter(([, w]) => w !== null) : [];
    const asking = said.filter(([, w]) => !w).map(([r]) => r);
    if (asking.length) { const p = h('p', 'board-from', `Asking the build machine for the push controls of ${asking.join(', ')}.`); p.dataset.figure = 'push-asking'; out.push(p); }
    said.filter(([, w]) => w).forEach(([r, w]) => {
      const p = window.DASH_APP.text.fill(h('p', 'board-from board-push-why'), `The build machine did not send the push controls of ${r}: ${w}`, null, new Set(), 'declined');
      p.dataset.figure = `push-failed:${r}`;
      out.push(p);
    });
    return out;
  }
  // Push & Checks asks for the projects it lacks only while it is in view (pushTests). index.html shows a panel of the tab
  // by taking data-ct-off off it, with no new draw: the panel of el (its body, board.js's render) is drawn again then,
  // so it asks at once. Through the page's own draw of it (ctx.redraw), whole, from the part it has: that draw keeps the
  // state it is in (a load error, the project choice), where the Board's last record is another project's.
  function drawnWhenShown(el, ctx) {
    const panel = el.closest('.panel');
    if (!panel || typeof window.MutationObserver !== 'function') return;
    new window.MutationObserver(() => { if (!panel.hasAttribute('data-ct-off')) ctx.redraw(); })
      .observe(panel, { attributes: true, attributeFilter: ['data-ct-off'] });
  }
  const cannot =(text) => S.ctx.h('span', 'board-from board-push-why', `Cannot work now: ${text}.`);
  // Push landed and Push now (pushTest), with the landed cards they push (un), and the push in progress or the last.
  // off: why no run can start now (fullOff); f: the full test's record (fullOf).
  function landedCtl(un, f, off) {
    const h = S.ctx.h, why = cannot;
    const landed = h('div', 'board-ctl');
    landed.dataset.push = 'landed';
    const cards = h('span', 'board-push-list');
    (un || []).forEach((x) => { const item = h('span', 'board-push-item', typeof x.name === 'string' && x.name ? x.name : `#${x.issue}`); item.dataset.issue = String(x.issue); item.title = String(x.card || ''); cards.append(item); });
    const { push, pushNow, whyNot } = pushPair(un, f, off);
    landed.append(h('span', 'board-label', 'Landed, not pushed'), h('span', 'board-value', un === null ? 'not known' : `${un.length} landed, not pushed`),
      ...(un && un.length ? [cards] : []), push, pushNow, ...whyNot.map(why));
    const ps = pushState();
    if (ps) landed.append(ps);
    return landed;
  }
  // Why neither Push landed nor Push now can work for the landed cards un (null: not known) with the push record
  // pushing (health's push in progress, or null), else null. A push in progress holds the push lock, so a second one
  // starts no push; a stale one (its process is gone) stops neither.
  function pushBlocked(un, pushing) {
    if (un === null) return 'the Board does not know which landed cards wait for a push';
    if (!un.length) return 'nothing that landed waits for a push';
    return isObj(pushing) && pushing.stale !== true ? 'a push is under way for this project' : null;
  }
  // Push landed and Push now, each greyed when it cannot work, and the reasons why (whyNot, each once): landedCtl and
  // Health's Dashboard code row (DASH_APP.pushPair) draw them. un, f, off: as landedCtl has them. at: Health's
  // {repo, where, pushing}: the project the pair pushes, the name of its answer line (say), which also prefixes its arm
  // keys, so a first click in Push and tests never arms Health's copy, nor the reverse, and its push in progress.
  function pushPair(un = unpushed(), f = fullOf(), off = fullOff(), at = null) {
    const key = (k) => (at ? `${at.where}:${k}` : k);
    const go = (action, args) => (b) => { if (at) S.from = at.where; return send(action, args, null, at ? at.repo : toOf(b)); };
    const push = guarded(key('push-landed'), 'spend', 'Push landed', 'Click again to run the full suite, then push', 'push-landed','Run the full test suite on main. When it is green, Conveyor pushes what landed', go('full-test', ['push']));
    const nothing = pushBlocked(un, at ? at.pushing : rec().pushing);
    push.disabled = !!(off || nothing);
    // Push now: what landed, pushed as Conveyor pushes a card when the push rule is on (the test files changed by the
    // landings and those that failed in the last push first, when Test before a push or Batch pushes after combined tests is on, or every test file but the
    // suite runners when pushbatchtests is all (pushtests(), lib/pushrun.sh), then the project's pre-push hook), with
    // no full test run. It needs no suite in the pack, so only a run under way, a push under way
    // or nothing to push stops it.
    const nowOff = f && f.command !== true ? null : off;
    const pushNow = guarded(key('push-now'), 'final', 'Push now', 'Click again to push now, with no full suite run', 'push-now', 'Push what landed now, with no full test run. When Test before a push or Batch pushes after combined tests is on, the test files changed by the landings and those that failed in the last push run first. When Batch pushes after combined tests has pushbatchtests set to all, every test file of the commit runs in their place, except the runners of the whole suite. Then the push goes through the project\'s pre-push hook', go('push-now', []));
    pushNow.disabled = !!(nowOff || nothing);
    return { push, pushNow, whyNot: [...new Set([off, nothing, nowOff].filter(Boolean))] };
  }
  // Health's Dashboard code row (DASH_APP.pushPair) gets Push landed and Push now as the Board draws them (pushPair),
  // for rec, Health's record of the Board checkout's own project ({repo, unpushed, fullTest, pushing}), whichever project the
  // Board shows, then why one cannot work and the line that shows the answer (footNote, by HEALTH_AT). null for a rec
  // it cannot read. ctx (Health's) makes the buttons while no Board panel has been drawn (each folded): the Board's
  // first draw puts its own. redraw (Health's) draws the row again after each click, when the first click is
  // forgotten and when another control's first click takes its place (arm in panels/board.js), so the row shows what a
  // second click does. row: another Health row's own name
  // (the Last push row of a project), so its pair is armed and answered apart from the Dashboard code row's.
  const HEALTH_AT = 'health:push';
  function healthPair(rec, ctx, redraw, row = null) {
    if (!rec || typeof rec !== 'object' || typeof rec.repo !== 'string' || !rec.repo || !ctx) return null;
    if (!S.ctx) S.ctx = ctx;
    const f = rec.fullTest && typeof rec.fullTest === 'object' ? rec.fullTest : null, where = row ? `${HEALTH_AT}:${row}` : HEALTH_AT;
    const { push, pushNow, whyNot } = pushPair(Array.isArray(rec.unpushed) ? rec.unpushed : null, f, fullOff(f), { repo: rec.repo, where, pushing: rec.pushing });
    // Only the panel whose button was clicked owns the confirmation, even if another panel draws last.
    [push, pushNow].forEach((b) => b.addEventListener('click', () => {
      S.armRedraw = redraw;
      armRedraw();
    }));
    const foot = S.ctx.h('div', 'board-foot');
    foot.append(SHARED.footNote(where));
    return [push, pushNow, ...whyNot.map(cannot), foot];
  }
  // Redraw Health or the belt. ctx.patch keeps a node with data-armed as it is, so a guarded button that is no
  // longer armed loses it first, and shows its own words again. Only guarded()'s buttons (data-to marks them), whose
  // arm is S.armed: a two-click button of another part (ctx.twice, as Restart the Board's feed) keeps its marker while
  // it waits for its second click, which the page's reload check (busy(), parts/app-feed.js) reads.
  function armRedraw() {
    if (!S.armRedraw) return;
    document.querySelectorAll('button[data-guard][data-armed][data-to]').forEach((b) => { if (b.dataset.arm !== S.armed) delete b.dataset.armed; });
    S.armRedraw();
  }
  // Run full test suite (pushTest), with the run in progress and the last run's result.
  function fullCtl(f, off) {
    const h = S.ctx.h, why = cannot, full = h('div', 'board-ctl');
    full.dataset.push = 'full-test';
    const runBtn = guarded('full-test', 'spend', 'Run full test suite', 'Click again to run the full suite', 'full-test','Run the full test suite on main; it pushes nothing', (b) => send('full-test', [], null, toOf(b)));
    runBtn.disabled = !!off;
    const run = f && f.running && typeof f.running === 'object' ? f.running : null;
    const now = run ? h('span', 'board-from', `${run.how === 'anyway' ? 'pushing' : 'running'} on ${short(run.sha)}${run.how === 'push' ? ', to push it if green' : ''}`) : null;
    if (now && typeof run.since === 'string') now.append(' · ', S.ctx.since(run.since, ' ago'));
    full.append(h('span', 'board-label', 'Full test suite'), runBtn, ...(now ? [now] : []), ...(off ? [why(off)] : []));
    const rel = releaseOf(), relNow = releaseRunning(rel);
    if (relNow) full.insertBefore(relNow, runBtn.nextSibling);
    full.append(...[newestResult(f, rel), earlierRuns(f)].filter(Boolean));
    return full;
  }
  // The runs of fullTest f under the newest (f.runs[1..9], its records only): at most 9; [] with one run or none.
  const earlierOf = (f) => (isObj(f) && Array.isArray(f.runs) ? f.runs.filter(isObj).slice(1, 10) : []);
  // Earlier runs, under the line: earlierOf(f) as rows in one closed fold (kept open over a redraw: foldOpen); null
  // with one run or none. It takes a whole line of .board-ctl, and a row wraps on a phone (ct-panels.css).
  function earlierRuns(f) {
    const h = S.ctx.h, runs = earlierOf(f);
    if (!runs.length) return null;
    const det = h('details', 'board-push-fold board-push-earlier'), ul = h('ul', 'rows compact'), key = `${rec().repo || ''}:earlier-runs`;
    det.dataset.figure = 'earlier-runs'; det.open = foldOpen(key, (y) => y.dataset.figure === 'earlier-runs');
    det.addEventListener('toggle', (e) => { if (e.currentTarget.open) S.casesOpen.add(key); else S.casesOpen.delete(key); });
    det.append(h('summary', null, `Earlier runs (${runs.length}) ›`), ul);
    runs.forEach((r) => {
      const state = String(r.state || ''), li = h('li', 'row board-push-run'), age = h('span', 'board-push-age'), sec = num(r.sec);
      if (S.ctx.parse(r.time) !== null) age.append(S.ctx.since(r.time, ' ago'));
      const rest = h('span', 'board-push-run-rest', `${byOf(r)} · ${num(r.done) ?? 0} done, ${num(r.failed) ?? 0} failed${sec > 0 ? ` · took ${S.ctx.dur(sec)}` : ''}`);
      ul.append(li); li.append(S.ctx.chip(state, state === 'passed' ? 'ok' : 'warn'), h('code', null, short(r.sha)), rest, age);
    });
    return det;
  }
  // Whether the release record rel runs its suite now: running, not ended, and its tests started (suiteStarted,
  // release-prep.sh). While it drafts its notes it is running with no suite yet.
  const relSuiteOn = (rel) => !!(rel && rel.ended === null && rel.state === 'running' && typeof rel.suiteStarted === 'string');
  // A release's suite in progress (rel: releaseOf()), drawn as fullCtl draws the action's run in progress; null when none runs.
  function releaseRunning(rel) {
    if (!relSuiteOn(rel)) return null;
    const r = S.ctx.h('span', 'board-from', `running on ${short(rel.sha)} for release ${rel.version || ''}`);
    r.dataset.figure = 'release-running'; r.append(' · ', S.ctx.since(rel.suiteStarted, ' ago')); return r;
  }
  // The run the FULL TEST SUITE line (fullCtl) shows, of fullTest f, as data: {run, last}. run: the newest whole-suite
  // run (f.runs[0], a line of suite-runs.jsonl); with no line yet (an engine from before it), a line made of the
  // release's record rel when its suite started (since; a record with none, its ended) after the action's run (f.last)
  // ended, else null. Its start, not its end: a release that took release-prep's pass keeps that run's since but ends
  // at the cut. A line with no red (an engine from before it) takes rel's files.failed when rel is that run. last:
  // f.last when it is the action's record of run (same start and commit: a Push landed that reused the pass has none;
  // a record with no started key, from the engine before it, when it ended on run's commit within run's span), or of
  // no run; else null.
  function newestRun(f, rel) {
    const last = isObj(f) && isObj(f.last) ? f.last : null, runs = isObj(f) && Array.isArray(f.runs) ? f.runs.filter(isObj) : [];
    if (!runs.length) return releaseLine(rel, last);
    const r = runs[0], own = r.kind === 'full test' && last && last.kind === 'run' && typeof r.started === 'string' && ownRecord(r, last);
    const same = r.kind === 'release' && isObj(rel) && rel.sha === r.sha && rel.version === r.version;
    return { run: Array.isArray(r.red) || !same ? r : { ...r, red: redOf(rel) }, last: own ? last : null };
  }
  // Whether the action's record last is run r's own (newestRun()): same commit, and same start, or, with no started key
  // (the engine before it), an end within r's span.
  function ownRecord(r, last) {
    const at = msOf(last.time);
    return last.sha === r.sha && (Object.hasOwn(last, 'started') ? last.started === r.started : at >= msOf(r.started) && at <= msOf(r.time));
  }
  // redOf: the failed files of a release's record x (files.failed), [] with none. msOf: a time as a number to order by
  // (the Board's parse), -Infinity for none.
  const redOf = (x) => (isObj(x.files) && Array.isArray(x.files.failed) ? x.files.failed : []);
  const msOf = (x) => S.ctx.parse(x) ?? -Infinity;
  // newestRun() with no line of suite-runs.jsonl: the release's suite that ended (rel) as a line when it started after
  // last ended (its shown time: a release-prep's end, or a release's since, as a release's end is the cut's), else last.
  function releaseLine(rel, last) {
    const done = isObj(rel) && typeof rel.ended === 'string' && (rel.suiteResult === 'passed' || rel.suiteResult === 'failed') ? rel : null;
    if (!done) return { run: null, last };
    const start = msOf(done.since) > -Infinity ? done.since : done.ended;
    if (last && msOf(start) <= msOf(last.time)) return { run: null, last };
    return { run: { time: done.step === 'release' ? start : done.ended, kind: 'release', version: done.version ?? null, sha: done.sha,
      state: done.suiteResult, done: done.done, failed: done.failed, red: redOf(done) }, last: null };
  }
  // The FULL TEST SUITE line of fullTest f (newestRun()): a run cut at its time limit (stopped) with the action's own
  // record keeps that record's line, its cut chip and reason (lastHead). Under a release's run, Push anyway when the
  // action's last run (f.last) still offers it (anywayButton). null with no run.
  function newestResult(f, rel) {
    const { run, last } = newestRun(f, rel);
    if (!run || (run.state === 'stopped' && last)) return last ? lastResult(last) : null;
    const box = wholeResult(run, last), x = run.kind === 'release' && isObj(f) && isObj(f.last) ? f.last : null;
    const anyway = x ? anywayButton(x, issues(x.cases)) : null;
    return anyway ? (box.append(anyway), box) : box;
  }
  // The release's record of the project shown (the Board part's releaseRun: the snapshot's suite of kind release), or null.
  const releaseOf = () => (isObj(rec().releaseRun) && rec().releaseRun.kind === 'release' ? rec().releaseRun : null);
  // The newest whole-suite run r (a line of fullTest.runs: suite-runs.jsonl), of either starter: its chip, "<Passed or
  // Failed> on <commit>: <done> done, <failed> failed", what started it and its age. Under the action's run, the
  // action's parts of last (its record, newestRun()); under a release's red run, its red files (the line's red), at
  // most RED_SHOWN, and a link to the Release panel. byOf: what started a run r (wholeResult, earlierRuns).
  const RED_SHOWN = 5, byOf = (r) => (r.kind === 'release' ? `by release ${r.version || ''}` : 'by Run full test suite');
  function wholeResult(r, last) {
    const h = S.ctx.h, box = h('div', 'board-push-last'), at = short(r.sha), state = String(r.state || '');
    box.dataset.state = state; box.dataset.kind = String(r.kind || '');
    const word = state ? state[0].toUpperCase() + state.slice(1) : 'Ended';
    const head = h('span', 'board-push-head', `${word} on ${at}: ${num(r.done) ?? 0} done, ${num(r.failed) ?? 0} failed, ${byOf(r)}`);
    if (S.ctx.parse(r.time) !== null) { const age = h('span', 'board-push-age', ' '); age.append(S.ctx.since(r.time, ' ago')); head.append(age); }
    box.append(S.ctx.chip(state, state === 'passed' ? 'ok' : 'warn'), head);
    if (r.kind === 'full test' && last) runParts(box, last);
    else if (r.kind === 'release' && state === 'failed') box.append(...redFiles(r), releaseLink());
    return box;
  }
  // The red files of a release's red run r (wholeResult): its line's red, at most RED_SHOWN, then "and N more". [] when none.
  function redFiles(r) {
    const h = S.ctx.h, files = Array.isArray(r.red) ? r.red.map(String) : [];
    if (!files.length) return [];
    const p = h('p', 'board-from', 'Red files: '); p.dataset.figure = 'release-red';
    files.slice(0, RED_SHOWN).forEach((x, i) => p.append(...(i ? [', '] : []), h('code', null, x)));
    if (files.length > RED_SHOWN) p.append(`, and ${files.length - RED_SHOWN} more`);
    return [p];
  }
  // A link to Live Floor's Release view of the project drawn (rec(): the shell's address of it, with the project it
  // steers, ?repo=, set to it, opened in place as parts/belt-inspect.js's pushLink is), or to the Release panel on a
  // page with no shell.
  function releaseLink() {
    const a = S.ctx.h('a', 'board-push-item', 'Open the Release panel'), CT = window.CT_SHELL;
    a.dataset.figure = 'release-link'; if (!CT) { a.href = '#panel-release'; return a; }
    const u = new URL(CT.addressOf(window.location.href, 'live', 'release'));
    if (typeof rec().repo === 'string' && rec().repo) u.searchParams.set('repo', rec().repo);
    a.href = u.toString();
    a.addEventListener('click', (e) => {
      if (e.button !== 0 || e.metaKey || e.ctrlKey || e.shiftKey || e.altKey) return;
      e.preventDefault();
      window.history.pushState(null, '', e.currentTarget.href);
      window.dispatchEvent(new window.PopStateEvent('popstate'));
    });
    return a;
  }
  // The pull requests an ok Merge answered for (S.merged, held): repo -> {number, at: its answer's time, or null}, one
  // hold a project, so a Merge in one project never ends another project's hold. mergeHeld: whether pull request
  // number of repo is held. mergeFree: a snapshot of repo begun at read whose landing PR (lp) no longer is the held
  // one ends its hold, when begun at or after the answer (with no time, the next). An ok Merge means merged (or merged
  // already), so no time brings it back: the collector can date a snapshot after the merge that still read it open
  // (#1932), for minutes (#1998).
  const mergeHold = (held, repo, number, at) => { held.set(repo, { number, at }); };
  const mergeHeld = (held, repo, number) => { const m = held.get(repo); return !!m && m.number === number; };
  function mergeFree(held, repo, lp, read) {
    const m = held.get(repo);
    if (!m || (isObj(lp) && lp.number === m.number)) return;
    if (m.at === null || (read !== null && read >= m.at)) held.delete(repo);
  }
  // Merge: the open pull request of Land as pr (health's landingPr), with its card count and link, whatever the rule
  // Merge PR says. A merge cannot be undone: it acts on a second click. GitHub's reason for a refused merge shows here.
  // null with no open pull request, and for the one an ok Merge answered for (S.merged) while the data still names it:
  // a second click on it would send a second merge (#1932, #1998).
  function mergeCtl() {
    const h = S.ctx.h, d = rec(), pr =d.landingPr && typeof d.landingPr === 'object' && Number.isInteger(d.landingPr.number) ? d.landingPr : null;
    if (!pr) return null;
    if (mergeHeld(S.merged, d.repo, pr.number)) return null;
    const box = h('div', 'board-ctl'), n = Number.isInteger(pr.cards) ? pr.cards : 0, link = h('a', 'board-push-item', `PR #${pr.number}`);
    box.dataset.push = 'merge';
    if (typeof pr.url === 'string' && /^https:\/\//.test(pr.url)) { link.href = pr.url; link.target = '_blank'; link.rel = 'noopener'; }
    // The key names the pull request, so a first click for one never arms Merge for the next.
    const merge = guarded(`merge-pr:${pr.number}`, 'final', 'Merge the pull request',`Click again to merge pull request #${pr.number} into the default branch`, 'merge-pr',
      'Merge the open pull request now, with a merge commit', (b) => {
        const repo = toOf(b) || S.d.repo, number = Number(b.dataset.pr);
        // With the browser's time zone: a merge GitHub's limit refused says when the limit resets in it. send calls its
        // done only for the project shown: an ok Merge of another project's pull request takes it off too.
        send('merge-pr', [String(number), '--time', new Intl.DateTimeFormat().resolvedOptions().timeZone], (at) => { mergeHold(S.merged, repo, number, at); }, repo)
          .then((ok) => { if (ok && repo !== S.d.repo) { mergeHold(S.merged, repo, number, null); draw(); } });
      });
    merge.dataset.pr = String(pr.number);
    box.append(h('span', 'board-label', 'Landing PR'), link, h('span', 'board-value', `(${n} landed ${n === 1 ? 'card' : 'cards'})`), merge);
    const m = pr.merge && typeof pr.merge === 'object' ? pr.merge : null;
    // GitHub's reason can name a check in backticks: drawn as a code span (the shared fill).
    if (m && m.result === 'refused') {
      box.append(window.DASH_APP.text.fill(h('span', 'board-from board-push-why'), `GitHub refused the last merge: ${typeof m.reason === 'string' && m.reason ? m.reason : 'it gave no reason'}`,
        null, new Set(), 'declined'));
    }
    return box;
  }

  // Open-issue split buckets for the Status smart filter chip (statusChip/syncStatusChip) and countLine():
  // [key, chipLabel, lineWord]. Each bucket except landed, not pushed and landed, open for unmet items is selectable;
  // pressing one filters the page to the issues it counts (S.count, counted()), pressing All or the active bucket shows
  // all again. A bucket of 0 is disabled (tilesOf). Numbers reflect the snapshot plus holds and releases made on the
  // Board since (countNow), regardless of other active filters. With no split known the chip hides and splitNote() says why.
  const counts = () => [
    ['count', 'All', 'open'],
    ['queued', 'Up Next', 'queued'],
    ...Object.entries(SHARED.holdTitles).map(([key, title]) => [key, title, title.toLowerCase()]),
    ['labelOrRule', 'Held by a label or skipped by a rule', 'held by a label or skipped by a rule'],
    ['belt', 'On the belt', 'on the belt'],
  ];
  // On a phone Held is closed to its heading until opened (ct-floor.css): a press on a held bucket opens it, as its
  // Show button does, so the issues it counts show.
  const pickCount = (k) => {
    S.count = k; draw();
    const el = Object.hasOwn(SHARED.holdTitles, k) || k === 'labelOrRule' ? elOf(PART) : null, fold = el && el.querySelector('.board-col[data-col="held"]:not(.open) .board-fold');
    if (fold) fold.click();
  };
  const pressed = () => (S.count && S.d.open && typeof S.d.open === 'object' && S.d.open.split ? S.count : null);
  function splitNote() {
    const o = S.d.open;
    if (o && typeof o === 'object' && o.split) return null;
    const p = S.ctx.h('p', 'board-split');
    p.dataset.figure = 'split-none';
    p.textContent = S.d.issuesError ? '' : 'The Board does not know how the open issues split: the host did not say.';
    p.hidden = !p.textContent;
    return p;
  }
  function fillStatusPop(pop, raw) {
    const h = S.ctx.h, items = tilesOf(raw).map(({ k, label, n, active, pressed: isOn }) => {
      const b = h('button', `board-status-item${isOn ? ' is-active' : ''}`);
      b.type = 'button'; b.dataset.filter = `count:${k}`;
      b.disabled = !active;
      b.setAttribute('aria-pressed', String(isOn));
      b.append(h('span', 'board-status-label', label), h('span', 'panel-count', String(num(n) ?? 0)));
      b.addEventListener('click', () => {
        if (window.CT_OVERLAYS && typeof window.CT_OVERLAYS.close === 'function') window.CT_OVERLAYS.close(true);
        else { pop.hidden = true; S.statusBtn?.setAttribute('aria-expanded', 'false'); }
        pickCount(k === 'count' || S.count === k ? null : k);
      });
      return b;
    });
    const extra = [['landed', 'Landed, not pushed'], ['landedOpen', window.DASH_REASONS.LANDED_OPEN_GROUP]]
      .map(([k, label]) => [label, countNow(k, raw)])
      .filter(([, n]) => num(n) > 0)
      .map(([label, n]) => {
        const row = h('div', 'board-status-info');
        row.append(h('span', 'board-status-label', label), h('span', 'panel-count', String(n)));
        return row;
      });
    pop.replaceChildren(...items, ...extra);
  }
  function syncStatusChip() {
    if (!S.statusWrap || !S.statusBtn || !S.statusPop) return;
    const o = S.d && S.d.open;
    if (!o || typeof o !== 'object' || !o.split) {
      S.statusWrap.hidden = true;
      if (!S.statusPop.hidden) {
        if (window.CT_OVERLAYS && window.CT_OVERLAYS.shows?.(S.statusPop)) window.CT_OVERLAYS.close(false);
        else { S.statusPop.hidden = true; S.statusBtn.setAttribute('aria-expanded', 'false'); }
      }
      return;
    }
    const raw = unshaped(), activeKey = pressed(), options = counts(), cur = options.find(([k]) => k === activeKey) || options[0];
    const n = cur[0] === 'count' ? o.count : countNow(cur[0], raw);
    S.statusWrap.hidden = false;
    S.statusBtn.classList.toggle('is-active', Boolean(activeKey));
    S.ctx.setText(S.statusText, `Status: ${cur[1]} (${num(n) ?? 0})`);
    if (!S.statusPop.hidden) fillStatusPop(S.statusPop, raw);
  }
  // Persistent Status chip + popover nodes so CT_OVERLAYS.popover() keeps stable references across live refreshes.
  function statusChip() {
    if (!S.statusWrap) {
      const h = S.ctx.h, wrap = h('div', 'board-status-wrap');
      wrap.dataset.filter = 'status-wrap';
      const btn = h('button', 'btn board-smart-chip board-status-chip');
      btn.type = 'button'; btn.dataset.filter = 'status-chip';
      btn.setAttribute('aria-haspopup', 'dialog'); btn.setAttribute('aria-expanded', 'false'); btn.setAttribute('aria-controls', 'board-status-pop');
      const text = h('span', 'board-chip-text', '');
      btn.append(text, h('span', 'board-chip-caret', '▾'));
      const pop = h('div', 'board-status-pop');
      pop.id = 'board-status-pop'; pop.setAttribute('role', 'dialog'); pop.setAttribute('aria-label', 'Filter by open issue status'); pop.hidden = true;
      btn.addEventListener('click', () => {
        if (!S.d?.open?.split) return;
        const raw = unshaped();
        if (window.CT_OVERLAYS && typeof window.CT_OVERLAYS.popover === 'function') {
          window.CT_OVERLAYS.popover(btn, pop, () => fillStatusPop(pop, raw));
        } else {
          const open = pop.hidden;
          if (open) fillStatusPop(pop, raw);
          pop.hidden = !open; btn.setAttribute('aria-expanded', String(open));
        }
      });
      wrap.append(btn, pop);
      S.statusWrap = wrap; S.statusBtn = btn; S.statusText = text; S.statusPop = pop;
    }
    syncStatusChip();
    return S.statusWrap;
  }
  // The column of the page each count's issues are in: landed, not pushed and landed, open for unmet items are held too (they filter nothing).
  const COUNT_COL = new Map([['queued', 'queue'], ['you', 'held'], ['labelOrRule', 'held'], ['landed', 'held'], ['landedOpen', 'held'], ['belt', 'belt']]);
  // The count each open issue is in, by its number: the snapshot's countIn (open.issues, openpart() in
  // pylib/snapshot/snapopen.py), the count its split counts it in. An issue with no number, or a countIn of another
  // shape, is in no count. open: the snapshot's open part, or null.
  function countMap(open) {
    const by = new Map();
    if (!open || typeof open !== 'object' || !Array.isArray(open.issues)) return by;
    open.issues.forEach((x) => { if (x && typeof x === 'object' && Number.isFinite(x.issue) && COUNT_COL.has(x.countIn)) by.set(x.issue, x.countIn); });
    return by;
  }
  let countsOf = null, countsBy = new Map();  // countMap() of the open part last read (S.d.open)
  const countBy = () => { if (countsOf !== S.d.open) { countsOf = S.d.open; countsBy = countMap(countsOf); } return countsBy; };
  // Use the visible hold origin even when the snapshot counts a split on the belt or a second reason under labels.
  const countOf = (col, x) => {
    if (col === 'held') {
      const hold = SHARED.holdGroup(x);
      if (hold) return hold;
    }
    const k = countBy().get(x.issue), from = COUNT_COL.get(k);
    if (from === col) return k;
    return from === 'held' && col === 'queue' ? 'queued' : undefined;
  };
  // Count hold origins from the unfiltered rows. Adjust the other snapshot totals for rows that changed groups.
  const countNow = (k, raw) => {
    const origin = Object.hasOwn(SHARED.holdTitles, k);
    const n = origin ? 0 : S.d.open.split[k], seen = new Set();
    if (num(n) === null) return n;
    let d = 0;
    ['held', 'queue'].forEach((col) => issues(raw[col]).forEach((x) => {
      if (!isObj(x) || seen.has(x.issue)) return;
      seen.add(x.issue);
      const was = countBy().get(x.issue), now = countOf(col, x);
      if (origin) d += Number(now === k);
      else if (was !== now && now !== undefined) d += (now === k) - (was === k);
    }));
    return n + d;
  };
  // Status filter buckets for fillStatusPop(), as data: {k, label, n, active, pressed}.
  const tilesOf = (raw) => counts().map(([k, label]) => {
    const n = k === 'count' ? S.d.open.count : countNow(k, raw);
    return { k, label, n, active: num(n) > 0, pressed: k === 'count' ? !S.count : S.count === k };
  });
  // Whether the count pressed keeps x of column col (countOf): shape() asks it with the other filters. A card with no
  // GitHub issue is no open issue: no count keeps it. No count pressed keeps all.
  const counted = (col, x) => { const k = pressed(); return !k || (!!x && countOf(col, x) === k); };
  // Whether column col shows under the count pressed, got being what shape() left of it (null: not listed): no column
  // holds the issues on the belt (countLine lists them), and a column the filters leave empty is not drawn.
  const colShown = (col, got) => { const k = pressed(); return !k || (k !== 'belt' && (got === null || got.length > 0)); };
  // Under a count pressed, the line that says it, with Show all; under on the belt, the open issues on the belt the
  // other filters keep (no column holds them), each drawn as a parent's part: its issue, title, step and its card's
  // drawer. Its Show its card carries the card as the drawer shows it (data-card): a card that changed changes the
  // button, so the row kept through a redraw (rows()) gets a new one, which opens the card now.
  function countLine() {
    const k = pressed(), c = counts().find(([x]) => x === k);
    if (!c) return [];
    const h = S.ctx.h, p = h('p', 'board-from board-count-line');
    p.dataset.figure = 'count-line';
    p.append(`Showing ${countNow(k, unshaped())} ${c[2]} `,button('Show all', 'btn-quiet', 'count-all', 'Show every open issue', () => pickCount(null)));
    if (k !== 'belt') return [p];
    const raw = unshaped(), held = new Set(issues(raw.held).filter(SHARED.holdGroup).map((x) => x.issue));
    const xs = shape('belt', issues(S.d.open.issues).filter((x) => x && !held.has(x.issue) && countBy().get(x.issue) === 'belt'));
    if (!xs || !xs.length) return [p];
    const ul = h('ul', 'board-parent-parts board-count-belt');
    ul.setAttribute('aria-label', 'On the belt');
    ul.append(...xs.map((x) => {
      const st = partState(`#${x.issue}`, [], raw), li = h('li', 'board-part'), open = drawerButton(st);
      li.dataset.issue = String(x.issue); li.dataset.state = st.state;
      if (open) open.dataset.card = JSON.stringify(st.card);
      li.append(S.ctx.issueLink(x), window.DASH_APP.text.fill(h('span', 'board-part-title'), x.title || 'untitled', null, new Set(), 'title'), partChip(st), ...(open ? [open] : []));
      return li;
    }));
    return [p, ul];
  }

  // The parts of each open parent (an issue with GitHub sub-issues: open.umbrellas) as one row: the parent's title, its parts done of all
  // with a bar (partsDone), and its parts being built with their step. The row opens to every part with its state (landed: closed, landed
  // today, landed and not pushed, or counted done by the snapshot; building, with its step; blocked; held; queued; waiting) and, for a part whose card is in Held or Queue
  // (a blocked part too, when Held lists it), a link to that card. A part whose card is only in On the belt, Needs you or Landed today,
  // which this panel does not draw, has Show its card on a page with drawers (index.html: parts/board-drawers.js); else no link.
  // raw: every column's cards (unshaped); a part's card is looked up there, in the column it is in, closed or not.
  // A part's card on the belt (Building or Review), with the step it is at; null when neither column lists it.
  function beltState(of) {
    let c = of('building');
    if (c) return { state: 'building', step: c.step === 'waiting' ? waitsOn(c.waitsOn) : STEP[c.step] || c.step || 'in progress', card: c, col: 'building' };
    if ((c = of('review'))) return { state: 'building', step: `review ${c.review || '?'} of ${c.of || 3}`, card: c, col: 'review' };
    return null;
  }
  // A part's or a slice's state ({state, step}: partState, sliceState), or the state of an issue a card waits on (the snapshot's
  // waitsOn, with no step), as its chip: "building: <step>" while built with a step; landed ok, building info, blocked bad, any other quiet.
  const partChip = (p) => S.ctx.chip(p.state === 'building' && p.step ? `building: ${p.step}` : p.state,{ landed: 'ok', building: 'info', blocked: 'bad' }[p.state]);
  // A parent's parts count as the snapshot gives it (u: its open.umbrellas entry; with no done or all, its closed refs and refs): "<done> of <all> done", and ", <n> not closed yet" for the done parts still open on GitHub (notClosed).
  const partsDone = (u, refs, closed) => { const done = num(u.done) ?? closed.length, all = num(u.all) ?? refs.length, open = num(u.notClosed) ?? 0; return { done, all, text: `${done} of ${all} done${open > 0 ? `, ${open} not closed yet` : ''}` }; };
  function partState(ref, closed, raw, built = []) {
    const m = /^#(\d+)$/.exec(ref), n = m ? Number(m[1]) : null;
    const of = (k, keep = () => true) => (n === null ? null : (raw[k] || []).find((x) => x && x.issue === n && keep(x)) || null);
    const at = (col, card) => (card ? { card, col } : {});
    if (closed.includes(ref)) return { state: 'landed', ...at('landed', of('landed')) };
    const belt = beltState(of);
    if (belt) return belt;
    let c;
    // A blocked part, or one waiting for the owner's yes, that Held or Queue also lists is linked to its card there:
    // the Needs you list is not drawn in this panel.
    const drawn = ['held', 'queue'].find((k) => of(k));
    if ((c = of('needs', (x) => !x.waiting))) return { state: 'blocked', ...(drawn ? at(drawn, of(drawn)) : at('needs', c)) };
    if ((c = of('landed'))) return { state: 'landed', card: c, col: 'landed' };
    // Landed on an earlier day with push off, not pushed yet: Landed today no longer lists it, Held does.
    if ((c = of('held', notPushed))) return { state: 'landed', card: c, col: 'held' };
    // Queued, waiting on another issue (in Queue), held or waiting for the owner's yes (Needs you): not being built; landed when the snapshot counts it done (built: its parent's open.umbrellas built), as on a later day with its pull request not merged.
    const col = drawn || (of('needs') ? 'needs' : undefined);
    const open = n === null ? null : issues(S.d.open && S.d.open.issues).find((x) => x && x.issue === n);
    return { state: built.includes(ref) ? 'landed' : 'waiting', ...at(col, col && of(col)), title: ((col && of(col)) || open || {}).title };
  }
  const sliceStatus = (st) => st.state === 'waiting' && st.col === 'held' && !waitsOnly(st.card) ? 'held' : st.state;
  // Queue also lists parts that still wait on another issue.
  function umbrellaPart(ref, closed, raw, built) {
    const st = partState(ref, closed, raw, built);
    const queued = st.state === 'waiting' && st.col === 'queue' && !SHARED.waiting(st.card);
    return { ref, ...st, state: queued ? 'queued' : sliceStatus(st) };
  }
  // The slices of an umbrella (a split issue's, or a parent's parts: its held entry's umbrella), as numbers.
  const slicesOf = (x) => issues(x && x.umbrella).filter((n) => num(n) !== null);
  // A slice's state on an umbrella's card, {state, step}: landed (closed: no longer an open issue, or its card landed),
  // building (with step: the step its card is at, as a parent's part says it), blocked, held (in Held for a reason other
  // than a wait) or waiting (queued, waiting on another issue, in Queue or in Held, or waiting for a yes). parent: the
  // umbrella's issue: a slice its open.umbrellas entry counts built is landed, as the parent's row says (parents()).
  function sliceState(n, raw, parent = null) {
    const open = S.d.open && Array.isArray(S.d.open.issues) ? S.d.open.issues : null;
    const u = issues(S.d.open && S.d.open.umbrellas).find((y) => y && y.issue === parent);
    const st = partState(`#${n}`, open && !open.some((x) => x && x.issue === n) ? [`#${n}`] : [], raw, issues(u && u.built));
    return { state: sliceStatus(st), step: st.step };
  }
  // Search and umbrella links both need the live row after filters and paging change.
  function revealCard(n, col) {
    const column = elOf(PART).querySelector(`.board-col[data-col="${col}"]`);
    const find = () => column.querySelector(`.bcard[data-issue="${n}"]`);
    if (!find() && pressed()) pickCount(null);
    if (!find() && filtering()) clearFilters();
    if (!find()) column.querySelector('.show-more [data-act="list-all"]')?.click();
    const c = find();
    if (!c) return;
    if (!column.classList.contains('open')) column.querySelector(':scope > .board-head .board-fold')?.click();
    const g = c.closest('details');
    if (g && !g.open) g.open = true;
    if (typeof c.scrollIntoView === 'function') c.scrollIntoView({ block: 'nearest' });
    if (c.tabIndex < 0) c.tabIndex = -1;
    S.ctx.focusQuiet(c);
    return c;
  }
  function cardLink(n, col) {
    const a = S.ctx.h('a', 'board-part-card', 'Show its card');
    a.href = `#board-card-${n}`;
    a.dataset.act = 'part-card';
    a.dataset.col = col;  // a part whose card moved to the other column has a new link (rows() keeps one drawn the same)
    a.addEventListener('click', (e) => {
      e.preventDefault();
      if (document.documentElement.dataset.ctSub === 'umbrellas') S.ctx.setTab('overview', true, { view: 'board' });
      revealCard(n, col);
    });
    return a;
  }
  function parents() {
    const h = S.ctx.h, list = issues(S.d.open && S.d.open.umbrellas).filter((u) => u && num(u.issue) !== null);
    const box = h('div', 'board-parents'), raw = unshaped(), groups = [];
    list.forEach((u) => {
      const refs = issues(u.parts).filter((r) => typeof r === 'string'), closed = issues(u.closed);
      const { done, all, text } = partsDone(u, refs, closed);
      const parts = refs.map((ref) => umbrellaPart(ref, closed, raw, issues(u.built)));
      const det = h('details', 'board-parent');
      det.dataset.issue = String(u.issue);
      det.open = S.partsOpen.has(u.issue);
      det.addEventListener('toggle', () => { if (det.open) S.partsOpen.add(u.issue); else S.partsOpen.delete(u.issue); });
      const sum = h('summary', 'board-parent-head');
      const now = parts.filter((p) => p.state === 'building');
      const blocked = parts.filter((p) => p.state === 'blocked').length;
      const bar = window.DASH_APP.use('metrics-spark').segbar(S.ctx, [
        ['fill-landed', done, `${done} done`],
        ['parent-building', now.length, `${now.length} building`],
        ['parent-blocked', blocked, `${blocked} blocked`],
        ['parent-other', all - done - now.length - blocked, 'Other parts'],
      ], `${done} of ${all} parts done, ${now.length} building, ${blocked} blocked`);
      bar.classList.add('board-parent-bar');
      sum.append(S.ctx.issueLink(u), h('span', 'board-parent-title', u.title || 'untitled'));
      if (now.length) sum.append(S.ctx.chip(now.map((p) => `${p.ref} ${p.step}`).join(', '), 'info'));
      sum.append(h('span', 'board-parent-done', text), bar);
      const ul = h('ul', 'board-parent-parts');
      ul.append(...parts.map((p) => {
        const li = h('li', 'board-part');
        li.dataset.part = p.ref; li.dataset.state = p.state;
        const title = p.card ? p.card.title : p.title;
        li.append(SHARED.partPick(p.ref), h('span', 'issue', p.ref));
        if (title) li.append(h('span', 'board-part-title', title));
        li.append(partChip(p));
        if (p.state === 'landed' && !closed.includes(p.ref)) li.append(S.ctx.chip('Not closed yet', 'warn'));
        if (p.card && num(p.card.issue) !== null && (p.col === 'held' || p.col === 'queue')) li.append(cardLink(p.card.issue, p.col));
        // A part being built, blocked or landed opens its card in a drawer (parts/board-drawers.js), on a page with drawers.
        else { const b = drawerButton(p); if (b) li.append(b); }
        return li;
      }));
      det.append(sum, ul);
      groups.push({ det, u, children: parts });
      box.append(det);
    });
    SHARED.partTools(box, groups);
    return box;
  }
  window.DASH_APP.part('board-push', function (shared) {
    SHARED = shared;  // footNote (parts/board-cards.js, a later part) is read from it when Health draws
    ({ STEP, S, num, waitsOn, issues, notPushed, waitsOnly, PART, elOf, send, button, arm, filtering,
      clearFilters, unshaped, drawerButton, draw, readOf, shape } = shared);
    window.DASH_APP.pushPair = healthPair;
    window.DASH_APP.yieldNote = yieldNote;
    // The count pressed ends when the owner leaves the Queue page's Held & Queued (ct-shell.js names the page and its
    // view in view on the root): Umbrellas draws the same panel, and a count hides its parents' rows. A load with no
    // page (the logic tests) has no root to watch.
    if (typeof window.MutationObserver === 'function') {
      const root = document.documentElement;
      new window.MutationObserver(() => { if (S.count && (root.dataset.ctDest !== 'queue' || root.dataset.ctSub !== 'board')) pickCount(null); })
        .observe(root, { attributes: true, attributeFilter: ['data-ct-dest', 'data-ct-sub'] });
    }
    return { caseCounts, autoPushHelp, pushTests, drawnWhenShown, pushScope, agedMark, armRedraw, pushBlocked, mergeHold, mergeHeld, mergeFree, guarded, splitNote, statusChip, countMap, counted, colShown, countLine, countPressed: pressed,
      revealCard, slicesOf, sliceState, partChip, partsDone, partState, umbrellaPart, parents, lastHead, newestRun, runHolds, canAnyway, pushBusy, earlierOf, countNow, tilesOf };
  });
})();

// SPDX-License-Identifier: Apache-2.0
// Issue 409, the pause controls made clear: the pause controls named by scope and cost, and a paused loop saying who
// paused it and how to resume (UX10); a dependency's title beside its number and a cycle refused in plain words
// (UX19); one filter row, and a column the filter empties saying so with Clear (UX20). On Control Tower v2's page
// (v2.html), at Queue's view Held & Queued. Then dependencies: the waiting list in Queue Forecast, the dependency
// guard and Queue anyway, and Depends on… in Held & Queued. Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { T0, clone, deliver, next, settle, later, P, CONTROL, full, bcard, column, inCol, act, note, cases, record, ruled, rulesP, produced, figure, nextUp } from './dashboard-view.helpers.mjs';
import { $, v2, shown, queue } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
// The machine head, in Machine Pulse opened as a user opens it (its pill on the strip). Throws when it stays hidden,
// so a check never reads the Pause or Resume of a closed popover.
const head = (w) => {
  if ($(w, '#pulse-pop').hidden) $(w, '#pill-pulse').click();
  const h = $(w, '#machine-head');
  if ($(w, '#pulse-pop').hidden || h.hidden) throw new Error('Machine Pulse does not open on its pill, or its machine head stays hidden');
  return h;
};
// Each panel in the view that shows it (shown()): Projects and Foremen at Telemetry's Projects & Foremen, Pause and
// stop (the loop bar) at Live Floor's On the Belt.
const project = (w) => shown(w, 'machine').querySelector('.project[data-project="sample"]');
const loop = (w) => shown(w, 'board-loop');
// Rules, its view Rules, as a user opens it (its views are rules-studio's own, so shown() does not reach them).
const rulesV = (w) => { $(w, '#nav-rules').click(); $(w, '#sub-rules').click(); return ruled(w); };
const said = (ok, text) => ({ ok, status: ok ? 200 : 409, text: () => Promise.resolve(text), headers: { get: () => null } });

// Bug: five stop controls on one screen ("Pause the machine", "Pause <project>", "Pause after current", "Stop now")
// did not say what each stops, Stop now hid its cost (the cards it sends back) in hover text, and a paused loop did
// not say who paused it or how to start it again. Redesign B: a project's one pause is Pause and stop's.
test('UX10: the machine and the Board name what each pause stops; Stop now carries how many cards it requeues', () => {
  const w = queue();
  deliver(w, full());
  assert.equal(act(head(w), 'machine-pause').textContent, 'Pause all projects');
  assert.equal(act(loop(w), 'pause').textContent, 'Pause sample after current');
  // Building #5 and Review #63 are in progress.
  assert.equal(act(loop(w), 'stop').textContent, 'Stop now and requeue 2 cards');
  assert.equal(loop(w).querySelector('.board-paused'), null, 'a running loop says nothing of a pause');
  assert.equal(project(w).querySelector('.project-paused'), null);
  assert.equal(head(w).querySelector('.machine-paused'), null);
  // One more building is in progress.
  const d = full(T0 + 60000), b = d.panels.board.data;
  b.building.push({ ...b.building[0], card: 'c9-10', issue: 10, step: 'tests' });
  next(w, d);
  assert.equal(act(loop(w), 'stop').textContent, 'Stop now and requeue 3 cards');
  // Bug: the count took in cards the engine's stop leaves running (halt() in conveyor/lib/run.sh): landed and still
  // pushing, filing its follow-ups, landing, or filed them, so the label promised to requeue cards it never would.
  // The server marks each such card stays (dashboard-cards.test.sh proves it from the snapshot's fields).
  b.building.push({ ...b.building[0], card: 'c9-9', issue: 9, step: 'push', stays: true },
    { ...b.building[0], card: 'c9-12', issue: 12, step: 'landing', stays: true });
  b.review.push({ ...b.review[0], card: 'c9-13', issue: 13, stays: true });
  next(w, d);
  assert.equal(act(loop(w), 'stop').textContent, 'Stop now and requeue 3 cards', 'cards Stop now leaves running are not requeued');
  b.building = []; b.review = [];
  next(w, d);
  assert.equal(act(loop(w), 'stop').textContent, 'Stop now and requeue 0 cards');
});

test('UX10: paused, paused by the guard or stopped, each says in one line who did it and how to resume', async () => {
  const at = (state, mode, guard = 90) => {
    const d = full(), b = d.panels.board.data, p = d.panels.machine.data.projects[0];
    Object.assign(b, { state, control: { ...CONTROL, mode, guard } });
    Object.assign(p, { state, mode, guard });
    return d;
  };
  const w = queue();
  deliver(w, at('paused', 'pause'));
  const line = 'Paused by you (Pause sample). Resume sample to pick again.';
  assert.equal(loop(w).querySelector('.board-paused').textContent, line);
  assert.equal(project(w).querySelector('.project-paused').textContent, line);
  assert.equal(act(loop(w), 'resume').textContent, 'Resume sample', 'the button the line names');
  // Bug it catches: at 62% with the guard at 50%, the Board's line gave only the 50% and the manual ways out, not the
  // reading nor that picks resume once it falls under the guard. Projects has no reading, so it says when picks resume.
  // Bug it catches: at 97% with the guard at 90%, the Board and Projects said any raise of the guard resumes picks, but
  // a guard of 95% still holds them (state(), lib/control.sh). The Board shows health's guard.said (guardhold()), the
  // engine's one line, never its own copy; Projects, with no reading, says to set the guard above the reading.
  const g = queue(), gd = at('paused by guard', 'run', 90);
  const gsaid = 'picks held by the usage guard: 97% of 90%; picks resume when the weekly reading falls under 90%, or the guard is set above 97% or turned off (conveyor.sh control guard, or Pause at the weekly Claude limit in Rules)';
  gd.panels.board.data.guard = { ...gd.panels.board.data.guard, at: 90, reading: 97, said: gsaid };
  deliver(g, gd);
  assert.equal(loop(g).querySelector('.board-paused').textContent, `P${gsaid.slice(1)}.`, 'Board line at reading 97, guard 90: health\'s guard.said');
  assert.equal(project(g).querySelector('.project-paused').textContent,
    'Paused by the weekly-limit guard at 90%. Picks resume when the weekly reading falls under 90%, or when you set "Pause at the weekly Claude limit" in Rules above the weekly reading, or turn it off.',
    'Projects line at guard 90, no reading');
  // The finding's proof: select 95% in Rules. Until the next snapshot, guard.said still speaks of 90%, so the Board says
  // the guard in force with the reading it must go above; it never says the raise to 95% resumes picks.
  g.reply = record({ guard: 95 });
  act(rulesV(g), 'guard-95').click();
  await settle();
  assert.deepEqual(g.posts.splice(0).map((p) => p.body), [{ action: 'guard', args: ['95'], repo: 'sample' }], 'Rules saves 95%');
  const held95 = 'Paused by the weekly-limit guard at 95%: the weekly reading is 97%. Picks resume when the weekly reading falls under 95%, or when you set "Pause at the weekly Claude limit" in Rules above 97%, or turn it off.';
  assert.equal(loop(g).querySelector('.board-paused').textContent, held95, 'Board line once Rules saved 95%, the snapshot still at guard 90 and reading 97');
  // The next snapshot: the engine still holds the picks at 95% (state()), and guard.said speaks of 95%.
  const g95 = at('paused by guard', 'run', 95), said95 = gsaid.replace('97% of 90%', '97% of 95%').replace('under 90%', 'under 95%');
  g95.panels.board.data.guard = { ...g95.panels.board.data.guard, at: 95, reading: 97, said: said95 };
  next(g, g95);
  assert.equal(loop(g).querySelector('.board-paused').textContent, `P${said95.slice(1)}.`, 'Board line at reading 97, guard 95: health\'s guard.said');
  // A snapshot with no guard.said (an engine before it): the Board's own line.
  g95.panels.board.data.guard = { ...g95.panels.board.data.guard, said: null };
  next(g, g95);
  assert.equal(loop(g).querySelector('.board-paused').textContent, held95, 'Board line at reading 97, guard 95, guard.said null');
  const s = queue();
  deliver(s, at('stopped', 'stop'));
  assert.match(loop(s).querySelector('.board-paused').textContent, /^Stopped by Stop now: the cards in progress went back to the queue\. Resume sample to pick again\.$/);
  // The machine paused for every project.
  const m = queue(), d = full();
  d.panels.machine.data.state = 'paused';
  deliver(m, d);
  assert.equal(act(head(m), 'machine-resume').textContent, 'Resume all projects');
  assert.equal(head(m).querySelector('.machine-paused').textContent, 'Every project paused by you (Pause all projects). Resume all projects to pick again.');
});

// Bug it catches: the engine's state "paused by daily limit" had no entry in the Board's states, so This project showed
// the raw words in a grey chip, and no line said what paused the loop, what was spent or how to pick again.
test('paused by the daily limit: a warn pill "Paused by daily limit" and a line with today\'s spend and the limit', () => {
  const day = (spent, dayusd, todayEstimate = 0, reason = null) => {
    const d = full(), b = d.panels.board.data, p = d.panels.machine.data.projects[0];
    const rules = dayusd === undefined ? { ...CONTROL.rules } : { ...CONTROL.rules, dayusd };
    Object.assign(b, { state: 'paused by daily limit', reason, todayUsd: spent, todayEstimate, control: { ...CONTROL, rules } });
    Object.assign(p, { state: 'paused by daily limit', reason, todayUsd: spent, todayEstimate, rules });
    return d;
  };
  const pill = (el, sel) => { const c = el.querySelector(sel); return [c.textContent, c.className]; };
  const w = queue();
  deliver(w, day(9.2, 10));
  const line = 'Paused: today\'s spend $9.20 reached 90% of the $10.00 daily limit. Raise or turn off the limit on the Rules tab, or wait for midnight.';
  assert.deepEqual(pill(loop(w), '.board-state .chip'), ['Paused by daily limit', 'chip chip-warn'], 'This project, spend 9.2 of 10');
  assert.equal(loop(w).querySelector('.board-paused').textContent, line, 'This project, spend 9.2 of 10');
  assert.deepEqual(pill(project(w), '.project-head .chip'), ['Paused by daily limit', 'chip chip-warn'], 'Projects, spend 9.2 of 10');
  assert.equal(project(w).querySelector('.project-paused').textContent, line, 'Projects, spend 9.2 of 10');
  // A snapshot with no spend and a record with no limit: the line names no figure rather than "$NaN" or "not priced".
  next(w, day(null, undefined));
  const bare = 'Paused: today\'s spend reached 90% of the daily limit. Raise or turn off the limit on the Rules tab, or wait for midnight.';
  assert.equal(loop(w).querySelector('.board-paused').textContent, bare, 'This project, spend null, no dayusd');
  assert.equal(project(w).querySelector('.project-paused').textContent, bare, 'Projects, spend null, no dayusd');
  // Bug it catches: with a $10 limit, $9 of priced steps and $2 estimated for an unread step, cost.today is $11 but the
  // guard (daywhy(), which counts no estimate) paused at $9: the line showed $11 beside the guard's $9 reason. A spend
  // with an estimate in it, or with no estimate count (an older snapshot), is not the guard's: the line names none.
  const guard = 'today\'s spend $9.00 is 90% or more of the $10 daily limit';
  const limitOnly = 'Paused: today\'s spend reached 90% of the $10.00 daily limit. Raise or turn off the limit on the Rules tab, or wait for midnight.';
  // Two estimated steps: a check that reads only an estimate of exactly 1 as "has an estimate" shows $11 here.
  for (const [est, what] of [[1, 'spend 11 with 1 estimated step'], [2, 'spend 11 with 2 estimated steps'], [undefined, 'spend 11, estimate count not given']]) {
    const d = day(11, 10, est, guard);
    if (est === undefined) { delete d.panels.board.data.todayEstimate; delete d.panels.machine.data.projects[0].todayEstimate; }
    next(w, d);
    assert.equal(loop(w).querySelector('.board-paused').textContent, limitOnly, `This project, ${what}, guard reason "${guard}"`);
    assert.equal(project(w).querySelector('.project-paused').textContent, limitOnly, `Projects, ${what}, guard reason "${guard}"`);
    assert.equal(project(w).querySelector('.reason').textContent, guard, `Projects keeps the guard's reason, ${what}`);
  }
});

// Bug (issue 135): a loop that paused itself on an expired sign-in was shown as "Paused by you", with no word of the
// sign-in or what to run.
test('a loop paused by a sign-in failure shows that reason, not a pause by you', () => {
  const why = 'build: the Claude sign-in expired; run claude /login (or set up the proxy route), then conveyor.sh control resume';
  const d = full(), b = d.panels.board.data, p = d.panels.machine.data.projects[0];
  Object.assign(b, { state: 'paused', reason: why, control: { ...CONTROL, mode: 'pause' } });
  Object.assign(p, { state: 'paused', reason: why, mode: 'pause' });
  const w = queue();
  deliver(w, d);
  const line = 'Paused by Conveyor for the reason shown. Fix it, then Resume sample to pick again.';
  assert.equal(loop(w).querySelector('.board-from').textContent, why);
  assert.equal(loop(w).querySelector('.board-paused').textContent, line);
  assert.equal(project(w).querySelector('.reason').textContent, why);
  assert.equal(project(w).querySelector('.project-paused').textContent, line);
});

// Bug: "Depends on…" took bare numbers, so the owner could not see which issue a number was; the host's refusal of a
// cycle came back as its own text.
test('UX19: each number typed into "Depends on…", and each dependency set, shows its title; a cycle is refused as what already waits on what', async () => {
  const d = full();
  d.panels.board.data.open = { count: 3, split: { queued: 3, you: 0, labelOrRule: 0, belt: 0 }, held: [],
    issues: [{ issue: 20, title: 'Next up', dependsOn: [21] }, { issue: 21, title: 'Later', dependsOn: [] }, { issue: 22, title: 'Last', dependsOn: [] }] };
  const w = queue();
  deliver(w, d);
  act(bcard(w, 20), 'depends').click();
  await settle();
  assert.deepEqual(Array.from(bcard(w, 20).querySelectorAll('.board-dep'), (x) => x.textContent), ['× #21Later'], 'the dependency set, with its title');
  const f = act(bcard(w, 20), 'dep-input');
  f.value = '22, 999, 20'; f.dispatchEvent(new w.Event('input'));
  assert.deepEqual(Array.from(bcard(w, 20).querySelectorAll('.dep-picked li'), (x) => x.textContent),
    ['#22 Last', '#999 is not an open issue of this project', '#20 is this issue itself'], 'each number with its title as it is typed');
  f.value = '22'; f.dispatchEvent(new w.Event('input'));
  w.reply = said(false, 'conveyor: #20 depending on #22 would make a dependency cycle (#20, #22): none of them would ever be picked; nothing changed');
  act(bcard(w, 20), 'dep-add').click();
  await settle(); await settle();
  assert.equal(note(w), 'Not done: #20 cannot wait on #22: #22 already waits on #20.');
  // A longer cycle names the issues between.
  w.reply = said(false, 'conveyor: #20 depending on #22 would make a dependency cycle (#20, #21, #22): none of them would ever be picked; nothing changed');
  act(bcard(w, 20), 'dep-add').click();
  await settle(); await settle();
  assert.equal(note(w), 'Not done: #20 cannot wait on #22: #22 already waits on #20 through #21.');
  // Any other refusal is the host's own words.
  w.reply = said(false, 'conveyor: #20: its card is already running; the dependency would not stop it; nothing changed');
  act(bcard(w, 20), 'dep-add').click();
  await settle(); await settle();
  assert.equal(note(w), 'Not done: conveyor: #20: its card is already running; the dependency would not stop it; nothing changed');
});

test('UX19: the Queue forecast\'s waiting list shows each dependency\'s title and each number typed with its title, and says a cycle plainly', async () => {
  const d = full(), r = d.panels.rules.data;
  r.waits = [{ repo: 'sample', card: null, issue: 24, title: 'Second half', url: `${P}/24`, priority: 'P2', waitsFor: [20] }];
  r.open = { ...(r.open || {}), issues: [{ issue: 24, title: 'Second half', dependsOn: [20] }, { issue: 20, title: 'Next up', dependsOn: [] }, { issue: 21, title: 'Later', dependsOn: [] }] };
  const w = queue();
  deliver(w, d);
  const produce = shown(w, 'rules-produce');  // at Queue's view Queue Forecast
  act(produce, 'waits-open').click();
  await settle();
  const row = () => produce.querySelector('.rules-wait[data-issue="24"]');
  assert.deepEqual(Array.from(row().querySelectorAll('.board-dep'), (x) => x.textContent), ['× #20Next up']);
  act(row(), 'depends').click();
  await settle();
  const f = act(row(), 'dep-input');
  f.value = '21'; f.dispatchEvent(new w.Event('input'));
  assert.deepEqual(Array.from(row().querySelectorAll('.dep-picked li'), (x) => x.textContent), ['#21 Later']);
  w.reply = said(false, 'conveyor: #24 depending on #21 would make a dependency cycle (#21, #24): none of them would ever be picked; nothing changed');
  act(row(), 'dep-add').click();
  await settle(); await settle();
  assert.equal(produce.querySelector('.rules-note').textContent, 'Not done: #24 cannot wait on #21: #21 already waits on #24.');
});

// Bug: a filter left on emptied a column, which then read "The queue is empty." as if the queue were empty.
test('UX20: a column the filter empties says "Nothing queued matches the filter · Clear", and Clear shows every card again', () => {
  const w = queue('&bprio=P0');
  deliver(w, full());
  assert.equal(column(w, 'queue').querySelector('.board-unmatched').textContent, 'Nothing queued matches the filter · Clear');
  assert.equal(column(w, 'queue').querySelector('.board-head .panel-count').textContent, '0 of 3', 'the count says the filter hides them');
  assert.doesNotMatch(column(w, 'queue').textContent, /The queue is empty/);
  act(column(w, 'queue'), 'filter-clear').click();
  assert.deepEqual(inCol(w, 'queue'), [20, 21, 22]);
  assert.equal(new URL(w.location.href).searchParams.get('bprio'), null, 'the address drops the filter');
  assert.equal(shown(w, 'board').querySelector('[data-act="bprio"]').value, '');
  // A column that is empty with no filter on, or empty before the filter, still says it is empty.
  const e = queue('&bprio=P0'), d = full();
  d.panels.board.data.queue = [];
  deliver(e, d);
  assert.match(column(e, 'queue').querySelector('.board-empty').textContent, /^Nothing queued/);
  assert.doesNotMatch(column(e, 'queue').textContent, /matches the filter/, 'not said as the filter\'s');
  // One row: the text filter is in it, and no column has filters of its own.
  assert.ok(shown(e, 'board').querySelector('.board-viewbar [data-filter="text"]'));
  assert.equal(shown(e, 'board').querySelectorAll('.board-col select, .board-col input').length, 0);
});

// Dependencies: what each waiting card waits on, the dependency guard and Queue anyway, at Queue's views Queue
// Forecast and Held & Queued, and the guard in Rules.
// #24 waits on #20 (queued), #63 (on the belt, testing) and #7 (landed, its push still to come).
const WAITER = { repo: 'sample', card: null, issue: 24, title: 'Second half', url: `${P}/24`, priority: 'P2', followup: false, retried: false, waitsFor: [20, 63, 7] };
function waiting(over = {}) {
  const d = full(), r = d.panels.rules.data;
  r.waits = [clone(WAITER)];
  r.beltSteps = [{ issue: 63, step: 'tests', landed: false }, { issue: 7, step: 'push', landed: true }];
  r.open.held = r.open.held.map((x) => (x.issue === 24 ? { ...x, reasons: [{ kind: 'waits', waitsFor: [20, 63, 7] }] } : x));
  r.control = { ...r.control, ...over };
  return d;
}
// v2's page at Queue Forecast, fed d.
function forecast(d) {
  const w = v2({ query: '?tab=overview&view=forecast' });
  deliver(w, d);
  return w;
}
const waitRows = (w) => Array.from(produced(w).querySelectorAll('.rules-wait'), (x) => [Number(x.dataset.issue), x.textContent]);

// Bug: the Rules tab said only how many cards wait ("waiting on another card"), never which, on what, nor how far
// that card had come, so cards meant to build in sequence were released together.
test('Queue Forecast: "waiting on another card" opens the list of each waiting card, the cards it waits on and where each is', async () => {
  const w = forecast(waiting());
  assert.equal(figure(w, 'waiting'), '1');
  assert.deepEqual(waitRows(w), [], 'the list starts closed');
  const open = act(produced(w), 'waits-open');
  assert.equal(open.getAttribute('aria-expanded'), 'false');
  open.click();
  await settle();
  assert.equal(act(produced(w), 'waits-open').getAttribute('aria-expanded'), 'true');
  const rows = waitRows(w);
  assert.equal(rows.length, 1);
  assert.equal(rows[0][0], 24);
  assert.match(rows[0][1], /Second half.*waits on #20 \(queued\), #63 \(testing\), #7 \(landed\)/);
  assert.equal(act(produced(w), 'force'), null, 'the guard on: no Build anyway');
  act(produced(w), 'waits-open').click();
  await settle();
  assert.deepEqual(waitRows(w), [], 'a second click closes it');
});

// Bug (#2621, review E5): an issue whose Depends on: line names a card had that card's id said as "(another
// repository)" in the waiting list; it is said as a card, and another repository's issue still as one.
test('Queue Forecast: an issue waiting on a card names it as a card, not as another repository', async () => {
  const d = waiting(), c = 'c20261202T123937-main-0';
  d.panels.rules.data.waits[0].waitsFor = [20, c, 'other/repo#600'];
  const w = forecast(d);
  act(produced(w), 'waits-open').click();
  await settle();
  assert.match(waitRows(w)[0][1], new RegExp(`waits on #20 \\(queued\\), card ${c}, other/repo#600 \\(another repository\\)`));
});

// Bug: a waiting card also held by you, or also skipped by a rule, was left out of the waiting list, so what it waits
// on and where each is could not be seen; Build anyway is not offered on one, as something else still keeps it.
test('Queue Forecast: the waiting list shows a waiting card also held or skipped, with what else keeps it', async () => {
  const d = waiting({ held: [76, 24], depGuard: false }), r = d.panels.rules.data;
  r.waits.push({ ...clone(WAITER), issue: 23, title: 'Infra thing', url: `${P}/23`, waitsFor: [20] });
  r.open.held = r.open.held.map((x) => (x.issue === 23 ? { ...x, reasons: [...x.reasons, { kind: 'waits', waitsFor: [20] }] } : x));
  const w = forecast(d);
  assert.equal(figure(w, 'waiting'), '2', 'the count matches the list it opens');
  act(produced(w), 'waits-open').click();
  await settle();
  const rows = waitRows(w);
  assert.deepEqual(rows.map((x) => x[0]), [24, 23]);
  assert.match(rows[0][1], /waits on #20 \(queued\), #63 \(testing\), #7 \(landed\)also held by you/);
  assert.match(rows[1][1], /waits on #20 \(queued\)also skipped: Conveyor never builds area:infra/);
  assert.equal(act(produced(w), 'force'), null, 'no Build anyway on a card something else keeps');
  assert.ok(!Array.from(produced(w).querySelectorAll('.rules-flow li'), (x) => x.textContent).some((t) => /Second half|Infra thing/.test(t)),
    'Next up still leaves them out');
});

// Bug: the guard off, the owner had no way to build one waiting card before its dependency lands; and a Queue anyway
// that sent at once would build a card early on one stray click. Issue 407: it was "Build anyway" (one of five words
// for queueing) and asked in a browser dialog, unlike every other guard on the page. The guard on (no Queue anyway)
// is checked in the waiting list's first case above.
test('Queue Forecast: Queue anyway is drawn with the dependency guard off, and sends force on a second click', async () => {
  const w = forecast(waiting({ depGuard: false }));
  act(produced(w), 'waits-open').click();
  await settle();
  w.confirm = () => { throw new Error('no browser dialog'); };
  assert.equal(act(produced(w), 'force').textContent, 'Queue anyway');
  assert.equal(act(produced(w), 'force').dataset.guard, 'spend');
  act(produced(w), 'force').click();
  await settle();
  assert.equal(act(produced(w), 'force').textContent, 'Click again: build #24 before #20, #63 and #7 land');
  assert.deepEqual(w.posts, [], 'the first click only asks');
  later(w);
  assert.equal(act(produced(w), 'force').textContent, 'Queue anyway', 'unanswered, it is forgotten');
  w.reply = record({ depGuard: false, forced: [24] });
  act(produced(w), 'force').click();
  act(produced(w), 'force').click();
  await settle();
  assert.deepEqual(w.posts, [{ url: 'control', body: { action: 'force', args: ['24'], repo: 'sample' } }]);
});

// Bug: the guard could not be seen or set from the Board.
test('Rules: the dependency guard is On or Off, and a click sends dep-guard', async () => {
  const w = v2();
  deliver(w, waiting());
  const row = rulesV(w).querySelector('[data-rule="dep-guard"]');
  assert.match(row.textContent, /Wait for the issues it depends on/);
  assert.deepEqual(['dep-guard-on', 'dep-guard-off'].map((a) => act(rulesP(w), a).getAttribute('aria-pressed')), ['true', 'false'], 'On, the default');
  assert.doesNotMatch(row.textContent, /needs a newer Conveyor/);
  w.reply = record({ depGuard: false });
  act(rulesP(w), 'dep-guard-off').click();
  await settle();
  assert.deepEqual(w.posts, [{ url: 'control', body: { action: 'dep-guard', args: ['off'], repo: 'sample' } }]);
  assert.equal(act(rulesP(w), 'dep-guard-off').getAttribute('aria-pressed'), 'true');
});

// Bug: a project on an older pinned engine was sent actions its `control` refuses.
test('Rules: the dependency guard is drawn disabled for an engine that does not know it, and sends nothing', async () => {
  const old = v2();
  const d = waiting();
  delete d.panels.rules.data.control.depGuard; delete d.panels.rules.data.control.forced;
  deliver(old, d);
  rulesV(old);
  const gOn = act(rulesP(old), 'dep-guard-on'), gOff = act(rulesP(old), 'dep-guard-off');
  assert.ok(gOn.disabled && gOff.disabled, 'both choices disabled');
  assert.match(ruled(old).querySelector('[data-rule="dep-guard"]').textContent, /needs a newer Conveyor/);
  gOff.click();
  await settle();
  shown(old, 'rules-produce');  // Queue Forecast is Queue's view
  act(produced(old), 'waits-open').click();
  await settle();
  assert.equal(act(produced(old), 'force'), null, 'no Build anyway for an engine that does not know force');
  assert.deepEqual(old.posts, [], 'nothing sent to an older engine');
});

// Bug: a card in Held did not say it waits on another, and releasing it gave no sign that it still would not be built.
test('Held & Queued: a waiting card in Held carries "Waits on #N"; released, it says at once it still waits', async () => {
  const w = queue();
  const d = full(), b = d.panels.board.data;
  b.control = { ...clone(CONTROL), held: [76, 44] };
  b.held = b.held.concat([{ repo: 'sample', card: null, issue: 44, title: 'Second half', url: `${P}/44` }]);
  b.open = { count: 9, split: { queued: 3, you: 2, labelOrRule: 2, belt: 2 }, held: [
    { repo: 'sample', issue: 76, title: 'Split the PROD stack', url: `${P}/76`, priority: 'P2', labels: [], reasons: [{ kind: 'you' }] },
    { repo: 'sample', issue: 44, title: 'Second half', url: `${P}/44`, priority: 'P2', labels: [], reasons: [{ kind: 'you' }, { kind: 'waits', waitsFor: [20] }] },
  ] };
  deliver(w, d);
  assert.ok(inCol(w, 'held').includes(44));
  assert.deepEqual(Array.from(bcard(w, 44).querySelectorAll('.chip[data-reason]'), (c) => c.textContent), ['Held by you', 'Waiting on #20']);
  w.reply = record({ held: [76] });
  act(bcard(w, 44), 'release').click();
  await settle(); await settle();
  assert.deepEqual(w.posts, [{ url: 'control', body: { action: 'release', args: ['44'], repo: 'sample' } }]);
  assert.ok(inCol(w, 'held').includes(44), 'still in Held: it waits');
  assert.match(bcard(w, 44).textContent, /Released from hold\. Still waits on #20\./);
  // One that waits on nothing says nothing of the kind.
  w.reply = record({ held: [] });
  act(bcard(w, 76), 'release').click();
  await settle(); await settle();
  assert.ok(!bcard(w, 76) || !/Still waits/.test(bcard(w, 76).textContent));
});

// Bug: a card forced past its wait (`control force`, the guard off) lost what it waits on once queued: Next up drew it
// "ready", and the Board's queue drew it with no tag.
test('a forced card keeps its dependency tag: "forced past #N" in Queue Forecast\'s Next up and "Forced past #N" in Held & Queued', () => {
  const forced = { ...clone(WAITER), waitsFor: [20], forced: true };
  const d = waiting({ depGuard: false, forced: [24] }), r = d.panels.rules.data;
  r.waits = [clone(forced)];
  r.queue = [clone(forced)].concat(r.queue);
  r.open.held = r.open.held.filter((x) => x.issue !== 24);
  d.panels.board.data.queue = [clone(forced)].concat(d.panels.board.data.queue);
  d.panels.board.data.waits = [clone(forced)];
  d.panels.board.data.control = { ...d.panels.board.data.control, depGuard: false, forced: [24] };

  const c = forecast(d);
  assert.deepEqual(nextUp(c).find(([n]) => n === 24), [24, 'forced past #20'], 'not "ready", not "waits on"');
  assert.equal(figure(c, 'waiting'), '0', 'not counted as waiting');
  shown(c, 'board');
  assert.ok(inCol(c, 'queue').includes(24));
  const chips = Array.from(bcard(c, 24).querySelectorAll('.board-tags .chip'), (x) => x.textContent);
  assert.ok(chips.includes('Forced past #20') && !chips.some((t) => /^Waits on/.test(t)), `its tags: ${chips.join(' | ')}`);
});

// Bug (issue 605): a dependency in another repository ("other/repo#600" in waitsFor and dependsOn) was drawn as
// "#other/repo#600" or as a link to this project's #600, and the Depends on… control offered a × the host refuses.
test('another repository\'s dependency is said as owner/repo#N in Held & Queued and in Depends on… (no ×)', async () => {
  const d = full(), b = d.panels.board.data;
  b.open = { count: 1, split: { queued: 0, you: 0, labelOrRule: 1, belt: 0 },
    held: [{ repo: 'sample', issue: 76, title: 'Split the PROD stack', url: `${P}/76`, priority: 'P2', labels: [], reasons: [{ kind: 'waits', waitsFor: [20, 'other/repo#600'] }] }],
    issues: [{ issue: 76, title: 'Split the PROD stack', priority: 'P2', labels: [], dependsOn: [20, 'other/repo#600'] }] };
  const w = queue();
  deliver(w, d);
  const chip = bcard(w, 76).querySelector('.chip[data-reason="waits"]');
  assert.equal(chip.textContent, 'Waiting on #20, other/repo#600');
  assert.deepEqual(Array.from(chip.querySelectorAll('a'), (a) => a.textContent), ['#20'], 'only this project\'s issue is a link to it');
  act(bcard(w, 76), 'depends').click();
  await settle();
  assert.deepEqual(Array.from(bcard(w, 76).querySelectorAll('[data-act="dep-remove"]'), (x) => x.textContent), ['× #20']);
  assert.match(bcard(w, 76).querySelector('.board-deps').textContent, /other\/repo#600in another repository/);
});

// Bug: a dependency could be set only by editing the issue on GitHub; the Board showed the wait but had no way to add
// one, and an answered add left the card looking as if nothing had changed until the next snapshot.
// The text typed in the Depends on… field of the Held & Queued card for issue n.
const typeDep = (win, n, text) => { const f = act(bcard(win, n), 'dep-input'); f.value = text; f.dispatchEvent(new win.Event('input')); };
test('Held & Queued: "Depends on…" on an open issue sends depends <issue> add <n>, and the card then says it waits on #<n>', async () => {
  const w = queue();
  deliver(w, full());
  const n = inCol(w, 'queue')[0];
  assert.equal(act(bcard(w, n), 'dep-input'), null, 'the field starts closed');
  act(bcard(w, n), 'depends').click();
  await settle();
  typeDep(w, n, String(n));
  act(bcard(w, n), 'dep-add').click();
  await settle();
  assert.deepEqual(w.posts, [], 'a self-dependency is not sent');
  typeDep(w, n, '76');
  w.reply = said(true, `conveyor: #${n} now waits on #76`);
  act(bcard(w, n), 'dep-add').click();
  await settle(); await settle();
  assert.deepEqual(w.posts, [{ url: 'control', body: { action: 'depends', args: [String(n), 'add', '76'], repo: 'sample' } }]);
  assert.match(bcard(w, n).textContent, /waits on #76/);
  assert.equal(act(bcard(w, n), 'dep-input'), null, 'the field closes once it is answered');
});

// Bug: a refused add left the card claiming a wait the host did not keep, with no reason said.
test('Held & Queued: a refused "Depends on…" add says the host\'s reason and claims no wait', async () => {
  const r = queue();
  deliver(r, full());
  const n = inCol(r, 'queue')[0];
  act(bcard(r, n), 'depends').click();
  await settle();
  typeDep(r, n, '76');
  r.reply = said(false, 'conveyor: it would make a dependency cycle (#76, #20); nothing changed');
  act(bcard(r, n), 'dep-add').click();
  await settle(); await settle();
  assert.doesNotMatch(bcard(r, n).textContent, /waits on #76/);
  assert.match(shown(r, 'board').querySelector('.board-note').textContent, /Not done: .*dependency cycle/);
});

// Bug: the Rules waiting list named what each card waits on but could not take a dependency off it or add one. And
// the × came from waitsFor, which adds the open follow-ups of a dependency (#63 here) and leaves out a closed one
// (#50): the host refuses removing a number the issue's Depends on: lines do not name, and #50 could not be removed.
test('Queue Forecast: the × on a dependency in the waiting list sends depends <issue> remove <n>; Add dependency sends add', async () => {
  const d = waiting();
  d.panels.rules.data.open.issues = [{ issue: 24, title: 'Second half', priority: 'P2', labels: [], dependsOn: [7, 20, 50] }];
  const w = forecast(d);
  act(produced(w), 'waits-open').click();
  await settle();
  const row = () => produced(w).querySelector('.rules-wait[data-issue="24"]');
  const xs = Array.from(row().querySelectorAll('[data-act="dep-remove"]'));
  assert.deepEqual(xs.map((b) => b.textContent), ['× #7', '× #20', '× #50'], 'the numbers its Depends on: lines name, not what it waits on');
  w.reply = said(true, 'conveyor: #24 no longer depends on #50');
  xs[2].click();
  await settle(); await settle();
  assert.deepEqual(w.posts, [{ url: 'control', body: { action: 'depends', args: ['24', 'remove', '50'], repo: 'sample' } }]);
  act(row(), 'depends').click();
  await settle();
  const f = act(row(), 'dep-input');
  f.value = '#21, 22'; f.dispatchEvent(new w.Event('input'));
  act(row(), 'dep-add').click();
  await settle(); await settle();
  assert.deepEqual(w.posts[1], { url: 'control', body: { action: 'depends', args: ['24', 'add', '21', '22'], repo: 'sample' } });
});

// Bug: the Board's × came from what the card waits on (waitsFor), which names the open follow-ups of a dependency and
// leaves out a closed one: each × sent a removal the host refuses, and the number the issue's Depends on: line names
// (#50 here) had no ×.
test('Held & Queued: "Depends on…" offers a × for each number the issue\'s Depends on: lines name, and sends depends <issue> remove <n>', async () => {
  const d = full();
  d.panels.board.data.open = { count: 1, split: { queued: 0, you: 1, labelOrRule: 0, belt: 0 },
    held: [{ repo: 'sample', issue: 76, title: 'Split the PROD stack', url: `${P}/76`, priority: 'P2', labels: [], reasons: [{ kind: 'you' }, { kind: 'waits', waitsFor: [100101, 100102] }] }],
    issues: [{ issue: 76, title: 'Split the PROD stack', priority: 'P2', labels: [], dependsOn: [50] }] };
  const w = queue();
  deliver(w, d);
  act(bcard(w, 76), 'depends').click();
  await settle();
  const xs = Array.from(bcard(w, 76).querySelectorAll('[data-act="dep-remove"]'));
  assert.deepEqual(xs.map((b) => b.textContent), ['× #50'], 'the numbers its Depends on: line names, not the follow-ups it waits on');
  w.reply = said(true, 'conveyor: #76 no longer depends on #50');
  xs[0].click();
  await settle(); await settle();
  assert.deepEqual(w.posts, [{ url: 'control', body: { action: 'depends', args: ['76', 'remove', '50'], repo: 'sample' } }]);
});

// SPDX-License-Identifier: Apache-2.0
// Issue 409, the pause controls made clear: the pause controls named by scope and cost, and a paused loop saying who
// paused it and how to resume (UX10); a dependency's title beside its number and a cycle refused in plain words
// (UX19); one filter row, and a column the filter empties saying so with Clear (UX20). On Control Tower v2's page
// (v2.html), at Queue's view Held & Queued. Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { T0, deliver, next, settle, P, CONTROL, full, bcard, column, inCol, act, note, cases, record, ruled } from './dashboard-view.helpers.mjs';
import { $, shown, queue } from './dashboard-view.ct2-helpers.mjs';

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

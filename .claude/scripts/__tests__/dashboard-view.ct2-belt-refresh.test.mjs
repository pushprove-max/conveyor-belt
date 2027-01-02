// SPDX-License-Identifier: Apache-2.0
// What a refresh of the belt keeps and draws again on the page: the Card Inspector's review blocks (parts/belt-inspect.js
// drawReviews) and Belt 3D's open details (panels/belt3d.js details). Shared setup: dashboard-view.helpers.mjs and
// dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { cases, deliver, next, full, iso, settle, expand, P, T0, frames, trackOf, record } from './dashboard-view.helpers.mjs';
import { v2, live, two, shown, inspectSteps, key, $, coreOf } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);

test('Live Floor put the pause panel and help above the tiles and exposed Start over on each row', async () => {
  const w = v2({ query: '?tab=live&view=active' }), d = full(), c = d.panels.belt.data.cards[0];
  c.acts = ['shut', 'land'];
  d.panels.machine.data.projects[0].guard = 90;
  deliver(w, d);
  const belt = shown(w, 'belt'), bar = belt.querySelector(':scope > .panel-head');
  assert.equal(belt.firstElementChild.querySelector('.belt-overview').nextElementSibling.className, 'belt-usage-section');
  assert.equal(belt.firstElementChild.nextElementSibling, bar);
  assert.deepEqual(Array.from(bar.querySelectorAll('[data-belt-view], .board-acts [data-act]'),
    (x) => x.dataset.beltView || x.dataset.act), ['list', 'stages', 'pause', 'pause-timed', 'stop']);
  assert.equal(belt.querySelectorAll('.belt-overview .belt-sub').length, 4);
  assert.equal(belt.querySelectorAll('.slot-pips .used').length, 2);
  const usage = belt.querySelector('.belt-usage[data-cli="claude"]');
  assert.equal(usage.querySelector('.ct-meter-mark').style.left, '90%');
  assert.equal(usage.querySelector('.belt-usage-head').lastChild.textContent, 'Safe');
  const guide = bar.querySelector('.belt-guide');
  assert.ok(guide.hidden && !belt.querySelector(':scope > .help-line'));
  bar.querySelector('.belt-help').click();
  assert.ok(!guide.hidden && guide.textContent.includes('Fix N'));
  const row = bar.nextElementSibling.querySelector(`li[data-key*="${c.card}"]`);
  assert.deepEqual(Array.from(row.querySelectorAll('.card-acts button'), (b) => b.textContent), ['Inspect', 'Stop & keep']);
  row.querySelector('[data-act="inspect"]').click();
  $(w, '#card-inspect .insp-tabs [data-tab="seats"]').click();
  assert.ok($(w, '#card-inspect [data-act="skip-tests-land"]'));
  assert.equal($(w, '#card-inspect .card-acts .answer-note'), null);
  const start = $(w, '#card-inspect [data-act="start-over"]');
  let resolveStart;
  w.reply = new Promise((resolve) => { resolveStart = resolve; });
  start.click();
  assert.ok(!w.posts.some((p) => p.url === 'control'));
  start.click();
  assert.equal(start.textContent, 'Starting over');
  assert.ok(start.classList.contains('is-run'));
  resolveStart(new Response('started fresh', { status: 200, headers: { 'Content-Type': 'text/plain; charset=utf-8' } }));
  await settle();
  await settle();
  assert.equal(start.textContent, '✓ Started');
  assert.ok(start.classList.contains('is-ok'));
  assert.match(w.document.querySelector('#toast-stack .toast.ok').textContent, /started fresh/);
  w.reply = undefined;
  assert.deepEqual(w.posts.filter((p) => p.url === 'control').map((p) => p.body),
    [{ action: 'start-over', args: [c.card], repo: c.repo }]);
});

// Bug it catches (E10): list row and Card Inspector shared data-focus for stop-card, so resolving from the Inspector
// updated the background list button and left the Inspector button stuck on Stopping.
test('Card Inspector Stop, keep work keeps its own data-focus from the Belt list row', async () => {
  const w = v2({ query: '?tab=live&view=active' }), d = full(), c = d.panels.belt.data.cards[0];
  c.acts = ['shut'];
  deliver(w, d);
  const belt = shown(w, 'belt'), row = belt.querySelector(`li[data-key*="${c.card}"]`);
  const listStop = row.querySelector('[data-act="stop-card"]');
  row.querySelector('[data-act="inspect"]').click();
  $(w, '#card-inspect .insp-tabs [data-tab="seats"]').click();
  const inspStop = $(w, '#card-inspect [data-act="stop-card"]');
  assert.notEqual(inspStop.dataset.focus, listStop.dataset.focus);

  let resolveFail;
  w.reply = new Promise((resolve) => { resolveFail = resolve; });
  inspStop.click();
  inspStop.click();
  assert.equal(inspStop.textContent, 'Stopping');
  assert.ok(inspStop.classList.contains('is-run'));
  assert.equal(listStop.textContent, 'Stop & keep');
  assert.ok(!listStop.classList.contains('is-run'));
  resolveFail(new Response('busy', { status: 409, headers: { 'Content-Type': 'text/plain; charset=utf-8' } }));
  await settle();
  await settle();
  assert.equal(inspStop.textContent, 'Try again');
  assert.ok(!inspStop.classList.contains('is-run'));
  assert.match(inspStop.parentElement.querySelector(`.af-why[data-for-focus="${inspStop.dataset.focus}"]`).textContent, /Not done: busy/);
  assert.equal(listStop.textContent, 'Stop & keep');
  assert.equal(listStop.parentElement.querySelector('.af-why'), null);

  let resolveOk;
  w.reply = new Promise((resolve) => { resolveOk = resolve; });
  inspStop.click();
  inspStop.click();
  assert.equal(inspStop.textContent, 'Stopping');
  resolveOk(new Response('stopped and kept', { status: 200, headers: { 'Content-Type': 'text/plain; charset=utf-8' } }));
  await settle();
  await settle();
  assert.equal(inspStop.textContent, '✓ Stopped');
  assert.ok(inspStop.classList.contains('is-ok'));
  assert.equal(listStop.textContent, 'Stop & keep');
  assert.ok(!listStop.classList.contains('is-ok'));
  assert.match(w.document.querySelector('#toast-stack .toast.ok').textContent, /stopped and kept/);
  w.reply = undefined;
});

// Bug it catches (E1): onRetry captured detached button handles from the first cardActs() call, leaving rebuilt
// sibling buttons enabled while a retried Stop, keep work ran and after it succeeded.
test('Card Inspector Try again disables rebuilt sibling buttons during retry and after success', async () => {
  const w = v2({ query: '?tab=live&view=active' }), d = full(), c = d.panels.belt.data.cards[0];
  c.acts = ['shut'];
  deliver(w, d);
  shown(w, 'belt').querySelector(`li[data-key*="${c.card}"] [data-act="inspect"]`).click();
  $(w, '#card-inspect .insp-tabs [data-tab="seats"]').click();
  const actBtn = (act) => $(w, `#card-inspect .card-acts [data-act="${act}"]`);

  let resolveFirst;
  w.reply = new Promise((resolve) => { resolveFirst = resolve; });
  actBtn('stop-card').click();
  actBtn('stop-card').click();
  resolveFirst(new Response('busy', { status: 409, headers: { 'Content-Type': 'text/plain; charset=utf-8' } }));
  await settle();
  await settle();
  assert.equal(actBtn('stop-card').textContent, 'Try again');

  const d2 = structuredClone(d);
  d2.panels.belt.data.cards[0].acts = ['shut', 'land'];
  next(w, d2);
  assert.equal(actBtn('stop-card').textContent, 'Try again');
  assert.equal(actBtn('start-over').disabled, false);
  assert.equal(actBtn('skip-tests-land').disabled, false);

  let resolveRetryFail;
  w.reply = new Promise((resolve) => { resolveRetryFail = resolve; });
  actBtn('stop-card').click();
  assert.equal(actBtn('stop-card').textContent, 'Stopping');
  assert.equal(actBtn('stop-card').disabled, true);
  assert.equal(actBtn('start-over').disabled, true);
  assert.equal(actBtn('skip-tests-land').disabled, true);

  // Rebuild again while retry is in flight: new sibling stays disabled, and stop-card can still return to Try again.
  const d3 = structuredClone(d);
  d3.panels.belt.data.cards[0].acts = ['shut', 'land', 'fix'];
  next(w, d3);
  assert.equal(actBtn('stop-card').textContent, 'Stopping');
  assert.equal(actBtn('start-over').disabled, true);
  assert.equal(actBtn('skip-tests-land').disabled, true);
  assert.equal(actBtn('skip-tests-fix').disabled, true);

  resolveRetryFail(new Response('still busy', { status: 409, headers: { 'Content-Type': 'text/plain; charset=utf-8' } }));
  await settle();
  await settle();
  assert.equal(actBtn('stop-card').textContent, 'Try again');
  assert.equal(actBtn('stop-card').disabled, false);
  assert.equal(actBtn('start-over').disabled, false);
  assert.equal(actBtn('skip-tests-land').disabled, false);
  assert.equal(actBtn('skip-tests-fix').disabled, false);

  let resolveOk;
  w.reply = new Promise((resolve) => { resolveOk = resolve; });
  actBtn('stop-card').click();
  assert.equal(actBtn('stop-card').textContent, 'Stopping');
  assert.equal(actBtn('start-over').disabled, true);
  assert.equal(actBtn('skip-tests-land').disabled, true);
  assert.equal(actBtn('skip-tests-fix').disabled, true);
  resolveOk(new Response('stopped and kept', { status: 200, headers: { 'Content-Type': 'text/plain; charset=utf-8' } }));
  await settle();
  await settle();
  assert.equal(actBtn('stop-card').textContent, '✓ Stopped');
  assert.equal(actBtn('stop-card').disabled, true);
  assert.equal(actBtn('start-over').disabled, true);
  assert.equal(actBtn('skip-tests-land').disabled, true);
  assert.equal(actBtn('skip-tests-fix').disabled, true);
  w.reply = undefined;
});

// Bug it catches (F1): disabling rebuilt siblings before af.apply() leaves a previously refused button with
// afPhase="bad", no Try again label, and no onclick retry handler once the locking action fails without taken.
test('Card Inspector refused sibling rebuilt while another action runs keeps Try again handler after unlock', async () => {
  const w = v2({ query: '?tab=live&view=active' }), d = full(), c = d.panels.belt.data.cards[0];
  c.acts = ['shut'];
  deliver(w, d);
  shown(w, 'belt').querySelector(`li[data-key*="${c.card}"] [data-act="inspect"]`).click();
  $(w, '#card-inspect .insp-tabs [data-tab="seats"]').click();
  const actBtn = (act) => $(w, `#card-inspect .card-acts [data-act="${act}"]`);

  let resolveStopFail;
  w.reply = new Promise((resolve) => { resolveStopFail = resolve; });
  actBtn('stop-card').click();
  actBtn('stop-card').click();
  resolveStopFail(new Response('busy', { status: 409, headers: { 'Content-Type': 'text/plain; charset=utf-8' } }));
  await settle();
  await settle();
  assert.equal(actBtn('stop-card').textContent, 'Try again');

  let resolveStartFail;
  w.reply = new Promise((resolve) => { resolveStartFail = resolve; });
  actBtn('start-over').click();
  actBtn('start-over').click();
  assert.equal(actBtn('start-over').textContent, 'Starting over');
  assert.equal(actBtn('stop-card').disabled, true);

  const d2 = structuredClone(d);
  d2.panels.belt.data.cards[0].acts = ['shut', 'land'];
  next(w, d2);
  assert.equal(actBtn('stop-card').disabled, true);
  assert.equal(actBtn('stop-card').textContent, 'Try again');
  assert.ok(actBtn('stop-card').parentElement.querySelector(`.af-why[data-for-focus="${actBtn('stop-card').dataset.focus}"]`));
  assert.equal(actBtn('start-over').textContent, 'Starting over');
  assert.equal(actBtn('skip-tests-land').disabled, true);

  resolveStartFail(new Response('start busy', { status: 409, headers: { 'Content-Type': 'text/plain; charset=utf-8' } }));
  await settle();
  await settle();
  assert.equal(actBtn('stop-card').disabled, false);
  assert.equal(actBtn('stop-card').textContent, 'Try again');
  assert.equal(actBtn('stop-card').dataset.afRetry, '1');
  assert.equal(actBtn('skip-tests-land').disabled, false);

  let resolveStopOk;
  w.reply = new Promise((resolve) => { resolveStopOk = resolve; });
  actBtn('stop-card').click();
  assert.equal(actBtn('stop-card').textContent, 'Stopping');
  assert.equal(actBtn('stop-card').disabled, true);
  assert.equal(actBtn('start-over').disabled, true);
  assert.equal(actBtn('skip-tests-land').disabled, true);
  assert.deepEqual(w.posts.filter((p) => p.url === 'control').map((p) => p.body.action), ['stop-card', 'start-over', 'stop-card']);
  resolveStopOk(new Response('stopped and kept', { status: 200, headers: { 'Content-Type': 'text/plain; charset=utf-8' } }));
  await settle();
  await settle();
  assert.equal(actBtn('stop-card').textContent, '✓ Stopped');
  w.reply = undefined;
});

// Bug it catches (F2): re-enabling siblings only through document query in liveCardAct() misses buttons inside the
// detached cached S.actsBox after switching Inspector tabs, leaving Start over disabled on return.
test('Card Inspector failure while another Inspector tab is open re-enables cached sibling buttons', async () => {
  const w = v2({ query: '?tab=live&view=active' }), d = full(), c = d.panels.belt.data.cards[0];
  c.acts = ['shut'];
  deliver(w, d);
  shown(w, 'belt').querySelector(`li[data-key*="${c.card}"] [data-act="inspect"]`).click();
  const tab = (name) => $(w, `#card-inspect .insp-tabs [data-tab="${name}"]`);
  const actBtn = (act) => $(w, `#card-inspect .card-acts [data-act="${act}"]`);
  tab('seats').click();

  let resolveFail;
  w.reply = new Promise((resolve) => { resolveFail = resolve; });
  actBtn('stop-card').click();
  actBtn('stop-card').click();
  assert.equal(actBtn('start-over').disabled, true);

  tab('steps').click();
  assert.equal(w.document.querySelector('#card-inspect .card-acts'), null);
  resolveFail(new Response('busy', { status: 409, headers: { 'Content-Type': 'text/plain; charset=utf-8' } }));
  await settle();
  await settle();

  tab('seats').click();
  assert.equal(actBtn('start-over').disabled, false);
  actBtn('start-over').click();
  assert.equal(actBtn('start-over').getAttribute('aria-pressed'), 'true');
  w.reply = undefined;
});

// Bug it catches (F2): if c.acts changes while stop-card is pending and the user switches tabs before the HTTP 409
// arrives, cached rebuilt siblings stay disabled unless liveCardAct() checks the latest Inspector box.
test('Card Inspector failure while another tab is open re-enables siblings rebuilt before the tab switch', async () => {
  const w = v2({ query: '?tab=live&view=active' }), d = full(), c = d.panels.belt.data.cards[0];
  c.acts = ['shut'];
  deliver(w, d);
  shown(w, 'belt').querySelector(`li[data-key*="${c.card}"] [data-act="inspect"]`).click();
  const tab = (name) => $(w, `#card-inspect .insp-tabs [data-tab="${name}"]`);
  const actBtn = (act) => $(w, `#card-inspect .card-acts [data-act="${act}"]`);
  tab('seats').click();

  let resolveFail;
  w.reply = new Promise((resolve) => { resolveFail = resolve; });
  actBtn('stop-card').click();
  actBtn('stop-card').click();
  assert.equal(actBtn('start-over').disabled, true);

  const d2 = structuredClone(d);
  d2.panels.belt.data.cards[0].acts = ['shut', 'land'];
  next(w, d2);
  assert.equal(actBtn('start-over').disabled, true);
  assert.equal(actBtn('skip-tests-land').disabled, true);

  tab('steps').click();
  assert.equal(w.document.querySelector('#card-inspect .card-acts'), null);
  resolveFail(new Response('busy', { status: 409, headers: { 'Content-Type': 'text/plain; charset=utf-8' } }));
  await settle();
  await settle();

  tab('seats').click();
  assert.equal(actBtn('start-over').disabled, false);
  assert.equal(actBtn('skip-tests-land').disabled, false);
  w.reply = undefined;
});

test('List activity shows the session pulse and opens the same card, even after the worker changed tasks', () => {
  const w = v2({ query: '?tab=live&view=active' }), d = full(), c = d.panels.belt.data.cards[0];
  c.live = { action: 'Read: app.js', turns: 1 };
  d.panels.belt.data.pushes = [{ repo: c.repo, unpushed: [] }];
  deliver(w, d);
  const belt = shown(w, 'belt'), now = belt.querySelector('.belt-card .live-action');
  assert.match(belt.querySelector('.belt-limits').textContent, /All pushed/);
  const fresh = structuredClone(d);
  fresh.panels.belt.data.cards[0].live = { action: 'Edit: app.js', turns: 3 };
  next(w, fresh);
  now.click();
  assert.match($(w, '#live-activity .live-summary').textContent, /Editing app.js.*3 model replies/);
  $(w, '#live-activity [data-act="open-inspector"]').click();
  assert.equal($(w, '#card-inspect .track-detail').dataset.card, c.card);
});

test('On the Belt keeps seat limits visible in Stages and shows the two separate guard marks', () => {
  const w = v2({ query: '?tab=live&view=active' }), d = full(), board = d.panels.board.data;
  Object.assign(board.guard, { fiveHourReading: 31, fiveHourAt: 82, fiveHourResetsAt: iso(T0 + 3600000) });
  d.panels.machine.data.projects[0].guard = 90;
  board.control.judgeOn = true;
  board.modelSettings.judge = { agent: 'opencode', model: 'prov/m-2' };
  const c = d.panels.belt.data.cards[0];
  c.track.records = [{ name: 'building', state: 'done', model: 'test-model', effort: 'high', usd: 2 }];
  deliver(w, d);
  const belt = shown(w, 'belt'), strip = () => belt.querySelector('.belt-limits');
  assert.match(strip().textContent, /Claude CodeBuilder.*44%.*31%.*Resets/);
  assert.match(strip().textContent, /Codex CLIReviewer.*20%/);
  assert.match(strip().textContent, /OpenCodeJudge/);
  assert.deepEqual(Array.from(strip().querySelectorAll('.ct-meter-mark'), (e) => e.style.left), ['90%', '82%']);
  assert.match(belt.querySelector('.belt-models').textContent, /test-modelhigh\$2\.00/);
  belt.querySelector('[data-belt-view="stages"]').click();
  assert.match(strip().textContent, /OpenCodeJudge/);
  assert.equal(belt.querySelector('.belt-stages .tl-model').textContent, 'test-model');
});

test('Scoped Live Floor Loop status kept the UTC quiet-hours end after timezone and clock changes', () => {
  const w = v2({ query: '?tab=live&view=active&project=sample' }), d = two();
  d.panels.machine.data.projects[0].state = 'paused by quiet hours (until 11:00 UTC)';
  deliver(w, d);
  const status = () => shown(w, 'belt').querySelector('.belt-overview').textContent;
  assert.match(status(), /Paused by quiet hours \(until 6:00 AM EST\)/);
  const app = coreOf(w);
  app.change(() => { app.prefs.timezone = 'Asia/Tokyo'; });
  assert.match(status(), /until 8:00 PM GMT\+9/);
  app.change(() => { app.prefs.time = '24-hour'; });
  assert.match(status(), /until 20:00 GMT\+9/);
});

test('A loop state refresh keeps keyboard focus on Guard limits and translates unreadable settings', () => {
  const w = v2({ query: '?tab=live&view=active' }), d = full();
  deliver(w, d);
  const belt = shown(w, 'belt'), link = belt.querySelector('.belt-limits a');
  link.focus();
  const fresh = structuredClone(d);
  fresh.panels.machine.data.state = 'control record unreadable';
  fresh.panels.machine.data.projects[0].state = 'control record unreadable';
  next(w, fresh);
  assert.equal(w.document.activeElement, link);
  assert.match(belt.querySelector('.belt-overview').textContent, /Settings not read/);
});

test('Card Inspector filters proof by P level and Judge decision inline and keeps the selection in Reviews', async () => {
  const w = v2({ query: '?tab=live&view=active' }), d = full(), c = d.panels.belt.data.cards[0];
  const judge = { ran: true, accepted: 1, declined: 1 };
  Object.assign(c.reviews[0], { counts: { P1: 1, P2: 1 }, judge });
  const time = iso(T0 - 10000);
  c.track.records = [{ name: 'review 1 (NO-GO)', state: 'done', sec: 30, at: time, counts: c.reviews[0].counts, judge },
    { name: 'judge', state: 'done', sec: 10, at: time }];
  const findings = [{ sort: 'accepted', text: '[P1] src/a.sh:2 Missing file. Proof: `open` failed.' },
    { sort: 'declined', reason: 'Already fixed', text: '[P2] src/a.sh:3 Wrong name.' }];
  w.reviewsReply = { ok: true, json: async () => ({ reviews: [{ round: 1, time, findings }] }) };
  deliver(w, d);
  const det = inspectSteps(w, shown(w, 'belt').querySelector(`li[data-key*="${c.card}"]`));
  const press = (step, sort) => det.querySelector(`[data-review-step="${step}"] button[data-sort="${sort}"]`).click();
  press('review', 'P1');
  await settle();
  const items = () => det.querySelectorAll('.step-findings .dw-item');
  assert.equal(items().length, 1);
  assert.equal(items()[0].querySelector('[data-row="Reviewer"] code').textContent, 'open');
  items()[0].querySelector('.finding-lines').open = true;
  const fresh = structuredClone(d);
  fresh.panels.belt.data.cards[0].usd += 1;
  next(w, fresh);
  assert.ok(items()[0].querySelector('.finding-lines').open, 'A cost refresh must keep Reviewed lines open');
  assert.ok(items()[0].querySelector('[data-row="Fix"]'));
  press('review', 'all');
  assert.equal(items().length, 2);
  press('judge', 'declined');
  assert.equal(items().length, 1);
  assert.match(items()[0].querySelector('[data-row="Judge"]').textContent, /Already fixed/);
  det.querySelector('.step-findings .insp-judge-list > button').click();
  assert.ok($(w, '.insp-review button[data-sort="declined"][aria-expanded="true"]'));
  assert.match($(w, '.insp-review .insp-judge-list').textContent, /Wrong name/);
});

test('Card Inspector Pick for me previews formatted reasons and Discard removes the proposal', async () => {
  const w = v2({ query: '?tab=live&view=active' });
  deliver(w, full());
  shown(w, 'belt').querySelector('[data-act="inspect"]').click();
  $(w, '#card-inspect .insp-tabs [data-tab="seats"]').click();
  const seat = { model: 'example-model', why: 'Handles `diff` output.' };
  w.reply = { ok: true, text: async () => JSON.stringify({ builder: seat, reviewer: seat, judge: seat }) };
  $(w, '#card-inspect [data-act="seats-pick"]').click();
  await settle();
  await settle();
  assert.equal(w.document.querySelectorAll('#card-inspect .board-seat-pick code').length, 3);
  assert.ok($(w, '#card-inspect [data-act="seats-apply"]'));
  $(w, '#card-inspect [data-act="seats-discard"]').click();
  assert.equal($(w, '#card-inspect .board-seats-picked'), null);
});

test('Live Floor updates the open push as test files finish and leaves Tests at the hook', () => {
  const d = two(), part = d.panels.belt;
  const files = { done: [], chosen: ['a', 'b'], failed: [] };
  const pushing = { stage: 'tests', started: iso(T0 - 240000), updated: iso(T0 - 180000), files };
  part.data.pushes = [{ repo: 'sample', pushing, landed: [{ card: 'c1', title: null }],
    unpushed: [{ card: 'c1', issue: 1, since: iso(T0) }, { card: 'c2', issue: 2, since: iso(T0) }] }];
  pushing.cards = [{ card: 'c1' }, { card: 'c2' }];
  const w = live({ query: '?tab=overview', open: ['belt'] }, d);
  const row = shown(w, 'belt').querySelector('.pb-card'), bar = row.querySelector('progress');
  const fold = row.querySelector('details');
  assert.equal(bar.position, 0);
  assert.equal(fold.querySelector('.title').textContent, 'not known');
  part.data.pushes[0].unpushed[0].title = 'Update the Board';
  files.done.push('a');
  files.failed.push('a');
  w.sources[0].emit('panel', { id: 'belt', rev: 2, part, updatedAt: d.updatedAt });
  assert.equal(row.querySelector('progress'), bar);
  assert.equal(bar.position, 0.5);
  assert.match(row.textContent, /1 of 2 test files.*1 to check again/);
  assert.match(row.textContent, /No sign from the push for 3 min/);
  assert.equal(row.querySelector('details[open]'), fold);
  assert.deepEqual(Array.from(fold.querySelectorAll('.title'), el => el.textContent), ['not known', 'Update the Board']);
  delete pushing.cards;
  part.data.pushes[0].unreachable = true;
  pushing.stage = 'hook';
  w.sources[0].emit('panel', { id: 'belt', rev: 3, part, updatedAt: d.updatedAt });
  assert.equal(row.querySelector('details'), null, 'missing commit membership must remove both lists');
  assert.match(row.querySelector('.row-meta').textContent, /Push to GitHub/);
  assert.match(row.textContent, /Cannot reach the build machine/);
  assert.doesNotMatch(row.textContent, /No sign from the push/);
  assert.equal(row.querySelector('progress'), null);
  // The row used to disappear as soon as the last landing was pushed.
  const url = 'https://example.com/pull/42';
  const push = part.data.pushes[0];
  Object.assign(push, { pushing: null, unpushed: [], packLandAs: 'pr', landingPr: { number: 42, cards: 2, url } });
  w.sources[0].emit('panel', { id: 'belt', rev: 4, part, updatedAt: d.updatedAt });
  assert.equal(row.querySelector('a').href, url);
  Object.assign(push, { landingPr: null, landingMerged: { number: 42, merged: iso(T0) } });
  w.sources[0].emit('panel', { id: 'belt', rev: 5, part, updatedAt: d.updatedAt });
  assert.equal(row.querySelector('a'), null);
  assert.match(row.textContent, /Merged/);
});

// Bugs it catches (#4788): a waiting, running or failed push took the pull request and its link off the row, or drew it
// in the facts list, which does not look like Starts.
test('Live Floor links the pull request to merge in the last row before the folds', () => {
  const d = two(), part = d.panels.belt, url = 'https://example.com/pull/4701';
  const push = { repo: 'sample', unpushed: [{ card: 'c1', since: iso(T0) }], control: {},
    packLandAs: 'pr', packPrMerge: 'idle', landingPr: { number: 4701, cards: 58, url } };
  part.data.pushes = [push];
  const w = live({ query: '?tab=overview', open: ['belt'] }, d);
  const cards = [{ card: 'c1' }], states = [{}, { pushing: { stage: 'hook', started: iso(T0), cards } },
    { pushing: null, pushError: { kind: 'check', time: iso(T0), cards } }];
  for (const [i, state] of states.entries()) {
    Object.assign(push, state);
    w.sources[0].emit('panel', { id: 'belt', rev: 2 + i, part, updatedAt: d.updatedAt });
    const card = shown(w, 'belt').querySelector('.pb-card'), last = card.querySelector('details').previousElementSibling;
    const measures = [...card.querySelectorAll('.row-meta > .fact-measure')];
    assert.deepEqual(measures.map(el => el.firstElementChild.textContent), i ? ['To merge'] : ['Starts', 'To merge']);
    assert.equal(last, measures.at(-1).parentElement);
    assert.equal(last.querySelector('.fact-value').textContent, '#4701, 58 cards · Idle');
    assert.equal(last.querySelector('a').href, url);
  }
});

test('Live Floor Next push must follow timezone and clock changes instead of keeping Pulse UTC', () => {
  const d = full(), w = v2({ query: '?tab=live&view=active' });
  d.panels.belt.data.pushes = [{
    repo: 'sample', unpushed: [{ card: 'pending', since: iso(T0) }],
    control: { rules: { push: true, pushbatch: true, pushbatchwhen: '17:00' } },
  }];
  deliver(w, d);
  const starts = () => shown(w, 'belt').querySelector('.pb-card').textContent;
  assert.match(starts(), /StartsAt 12:00 PM EST/);
  const app = coreOf(w);
  app.change(() => { app.prefs.timezone = 'Asia/Tokyo'; });
  assert.match(starts(), /StartsAt 2:00 AM GMT\+9/);
  app.change(() => { app.prefs.time = '24-hour'; });
  assert.match(starts(), /StartsAt 02:00 GMT\+9/);
});

// Bug it catches: the Belt row put the age of the push beside the search, so a search of seconds looked like one of minutes.
test('Live Floor shows the time of the search beside it, not that of the push', () => {
  const d = two(), since = iso(T0 - 23000);
  d.panels.belt.data.pushes = [{ repo: 'sample', unpushed: [{ card: 'c1' }], pushing: { stage: 'search', started: iso(T0 - 960000), since,
    cards: [{ card: 'c1' }], files: { chosen: ['a'], done: [], failed: ['a'], now: 'a', started: since, run: 2, of: 6, commit: 'fb77d53dc01' } } }];
  const w = v2({ query: '?tab=overview', open: ['belt'] });
  next(w, d);
  const row = shown(w, 'belt').querySelector('.pb-card');
  assert.match(row.textContent, /run 2 of at most 6, at fb77d53dc/);
  assert.equal(row.querySelector('.row-meta > time[data-since]').dataset.since, since);
});

// A refresh used to leave one card for a landing and lose the rest of the push.
test('Live Floor keeps one push per project and sends Push now for the waiting project', async () => {
  const d = two(), belt = d.panels.belt.data;
  const batch = (repo, count, mark) => {
    const landed = Array.from({ length: count }, (_, i) => ({ repo, card: 'c' + i, issue: i + 1,
      time: iso(T0 - 60000), title: 'Change ' + i, usd: 2, track: trackOf('+++++' + mark, '') }));
    return { repo, landed, unpushed: landed, fullTest: { command: true } };
  };
  const run = batch('sample', 8, '>'), wait = batch('widgetshop', 4, '.');
  run.pushing = { cards: run.landed, started: iso(T0), sha: 'abcdef012', files: { done: ['a'], chosen: ['a', 'b'], failed: [] } };
  wait.control = { rules: { push: true, pushbatch: true, pushbatchwhen: 5 } };
  belt.pushes = [run, wait];
  belt.cards = [belt.cards[0], { ...run.landed[0], landed: true }];
  const w = v2({ query: '?tab=overview', open: ['belt'] });
  next(w, d);
  const panel = shown(w, 'belt'), rows = panel.querySelectorAll('.belt-card');
  assert.equal(rows.length, 3, panel.textContent);
  assert.equal(rows[0].querySelector('.step6:last-child .step-name').textContent, 'Land');
  const [, running, waiting] = rows;
  assert.deepEqual([running, waiting].map(r => r.querySelector('.project-tag').textContent), ['sample', 'widgetshop']);
  assert.equal(running.querySelectorAll('.pb-li').length, 8);
  assert.equal(running.querySelector('progress').position, 0.5);
  assert.match(running.textContent, /1 of 2 test files/);
  const started = running.querySelector('.fact-measure').textContent;
  assert.match(started, /^Started\d/);
  assert.match(waiting.textContent, /4 landings wait.*5 landings/);
  assert.equal(waiting.querySelectorAll('.pb-li').length, 4);
  const fold = running.querySelector('details');
  assert.ok(fold.open);
  fold.open = false;
  const failed = batch('sample', 7, '!');
  for (const c of failed.landed.slice(4)) c.track = trackOf('+++++.', '');
  failed.pushError = { kind: 'check', sha: 'abcdef012', started: run.pushing.started, time: iso(T0 + 60000), failedChecks: ['first.test'], fix: { state: 'build' } };
  belt.pushes[0] = failed;
  // Change Health on this refresh so Last push draws last and can steal the belt's confirmation.
  const health = d.panels.health.data.records;
  health.push({ ...health[0], ...wait });
  d.panels.landed.data.cards = failed.landed.map(c => ({ ...d.panels.landed.data.cards[0], ...c, pushed: false, step: 'landed' }));
  next(w, d);
  assert.equal(running.querySelector('details').open, false);
  assert.equal(running.querySelector('.fact-measure').textContent, started, 'failure must keep the push start time');
  assert.match(running.textContent, /Commitabcdef0.*first\.test.*Fix cardin Build.*In this push \(4\).*Waiting for the next push \(3\)/);
  w.reply = record({});
  const now = () => waiting.querySelector('[data-act="push-now"]');
  now().click();
  assert.match(now().textContent, /Click again to push now/);
  assert.equal(w.posts.filter(p => p.url === 'control').length, 0);
  now().click();
  await settle();
  assert.deepEqual(w.posts.filter(p => p.url === 'control').map(p => p.body), [{ repo: 'widgetshop', action: 'push-now', args: [] }]);
  const today = shown(w, 'landed');
  assert.doesNotMatch(today.textContent, /Push failed/);
  assert.match(today.textContent, /In this push/);
  assert.match(today.textContent, /Waits for the next push/);
});

// Bug it catches: the review block was keyed on the whole review, and the snapshot turns a NO-GO review's fixed from
// false to true once its fix starts (track.jq reviews), so the open Inspector put a new block in its place: the block
// flashed and a control in it lost the keyboard. No part of the block draws fixed.
test('Card Inspector: a review keeps its block when its fix starts', () => {
  const w = v2({ query: '?tab=overview', open: ['belt'] }), d = full(), c = d.panels.belt.data.cards[0];
  c.reviews[0].fixed = false;
  deliver(w, d);
  inspectSteps(w, shown(w, 'belt').querySelector(`li[data-key*="${c.card}"]`));
  $(w, '#card-inspect .insp-tabs [data-tab="reviews"]').click();
  const was = $(w, '#card-inspect .insp-body > section.insp-review');
  assert.ok(was, 'the Reviews tab draws the NO-GO review');
  const d2 = full();
  d2.panels.belt.data.cards[0].reviews[0].fixed = true;
  next(w, d2);
  assert.equal($(w, '#card-inspect .insp-body > section.insp-review'), was, 'the review block is the same node after its fix started');
});

// Bug it catches: a new review of the card changed its count of reviews, so the open review fold read its findings
// again and drew them anew: the Reviewed lines fold the reader had open came back closed.
test('Card Inspector: an open Reviewed lines stays open when a new review of the card finishes', async () => {
  const w = v2({ query: '?tab=overview', open: ['belt'] }), d = full(), c = d.panels.belt.data.cards[0];
  const finding = { text: '[P2] src/a.sh:2 The comment says adds two. Proof: the line prints the sum.' };
  w.reviewsReply = { ok: true, status: 200, json: () => Promise.resolve({ reviews: [{ round: c.reviews[0].round, time: '2026-11-09T01:15:00Z', findings: [finding] }] }) };
  deliver(w, d);
  inspectSteps(w, shown(w, 'belt').querySelector(`li[data-key*="${c.card}"]`));
  $(w, '#card-inspect .insp-tabs [data-tab="reviews"]').click();
  $(w, '#card-inspect section.insp-review details.review-fold').open = true;
  await settle(); await settle();
  const lines = () => $(w, '#card-inspect details.review-fold details.finding-lines');
  assert.ok(lines(), 'the finding shows its Reviewed lines');
  lines().open = true;
  await settle();
  const d2 = full(), c2 = d2.panels.belt.data.cards[0];
  c2.reviews.push({ ...c2.reviews[0], round: c2.reviews[0].round + 1, verdict: 'GO' });
  next(w, d2);
  await settle(); await settle(); await settle();
  assert.equal(w.reviewsAsks.length, 2, 'the new count reads the findings again');
  assert.ok(lines() && lines().open, 'the Reviewed lines the reader opened came back closed');
});

// Bug it catches: each Stages column kept its own list, so a card that moved from Build to Review was a new node and
// the Inspect button the Inspector was opened from left the page: Escape had no control to give the focus back to.
test('Stages: Escape gives the focus back to Inspect after the card moved to another column', () => {
  const w = v2({ query: '?tab=overview', open: ['belt'] }), step = (s) => { const d = full(); Object.assign(d.panels.belt.data.cards[0], { step: s, track: null }); return d; };
  const d = step('build'), c = d.panels.belt.data.cards[0];
  deliver(w, d);
  shown(w, 'belt').querySelector('[data-belt-view="stages"]').click();
  const go = shown(w, 'belt').querySelector(`.stage-col[data-stage="Build"] .pcard[data-key="${c.repo}:${c.card}"] .pcard-go`);
  assert.ok(go, 'the card is in Build');
  go.click();
  assert.equal($(w, '#card-inspect').hidden, false, 'Inspect opens the Card Inspector');
  next(w, step('review'));
  assert.ok(shown(w, 'belt').querySelector(`.stage-col[data-stage="Review"] .pcard[data-key="${c.repo}:${c.card}"]`), 'the card moved to Review');
  key(w, 'Escape');
  assert.equal(w.document.activeElement, go, 'the focus is not on the Inspect button the Inspector was opened from');
  assert.ok(go.isConnected, 'the Inspect button left the page');
});

test('Stages does not claim all landed cards were pushed when the push is unreadable', () => {
  const w = v2({ query: '?tab=overview', open: ['belt'] }), d = full();
  d.panels.belt.data.pushes = [{ repo: d.panels.belt.data.cards[0].repo, unpushed: null, pushing: { unknown: 'Cannot read push records' } }];
  deliver(w, d);
  shown(w, 'belt').querySelector('[data-belt-view="stages"]').click();
  assert.match(shown(w, 'belt').querySelector('.stage-push').textContent, /Cannot read push records/);
});

test('Stages moves a landed card out of Test and Land on the next refresh', () => {
  const w = v2({ query: '?tab=overview', open: ['belt'] }), d = full(), c = d.panels.belt.data.cards[0];
  Object.assign(c, { step: 'landing', landed: false, track: null });
  deliver(w, d);
  shown(w, 'belt').querySelector('[data-belt-view="stages"]').click();
  const stage = (name) => shown(w, 'belt').querySelector(`.stage-col[data-stage="${name}"] .pcard[data-key="${c.repo}:${c.card}"]`);
  assert.ok(stage('Land'));
  const landed = full();
  Object.assign(landed.panels.belt.data.cards[0], { step: 'push', landed: true, track: null });
  next(w, landed);
  assert.equal(stage('Test'), null);
  assert.equal(stage('Land'), null);
  assert.equal(shown(w, 'belt').querySelector('.stage-col[data-stage="Land"] .stage-n').textContent, '0');
});

// Belt 3D with its floor stubbed: no WebGL in jsdom, so the scene is a stub that hands the page its pick().
const SCENE = `HTMLCanvasElement.prototype.getContext = function (k) { return /webgl/.test(k) ? {} : null; };
  window.DASH_BELT3D_SCENE = { createScene(o) { window.b3pick = o.pick; return { frame() { return true; }, resize() {} }; } };`;

// Bug it catches: the open details' signature left out the state of each card the open card waits on, so when only
// #20 changed (picked: from Queued onto the belt) the details of #24, which waits on it, kept the Queued chip.
test('Belt 3D: open details show the new state of the card it waits on', async () => {
  const w = v2({ tab: 'belt3d', extra: SCENE }), d = full();
  expand(w, 'belt3d');
  deliver(w, d);
  await settle();  // the scene's module promise (load()) hands the page its pick()
  w.b3pick('sample#24');
  const chip = () => $(w, '.b3-detail .b3-dep .chip, .b3-detail .b3-dep [class*="chip"]');
  assert.equal(chip().textContent.trim(), 'Queued', 'before: #20 is queued');
  const d2 = full(), b = d2.panels.belt3d.data;
  b.queue.next.shift();
  b.belt.push({ repo: 'sample', card: 'c8-20', issue: 20, title: 'Next up', url: `${P}/20`, step: 'build', stepAt: iso(T0 - 60000), landed: false, waitsOn: null, usd: null, turns: null, reviews: [] });
  next(w, d2);
  assert.notEqual(chip().textContent.trim(), 'Queued', 'after #20 was picked, the details of #24 still say Queued');
  assert.match(chip().textContent, /Build/, 'the chip says the step #20 is in now');
});

// Bug it catches (#3550 E4 & E2): a scoped Board SSE event dropped widgetshop board data while Card Inspector was open
// on a widgetshop card (showing "Reading the Board data of widgetshop…"); once closed, later widgetshop updates must
// not keep fetching GET /part?tab=overview.
test('Card Inspector keeps other project seats visible across scoped Board updates and stops fetching once closed', async () => {
  const mkSnap = (rev, wRev) => {
    const d = two();
    d.panels.belt.data.cards[0].repo = 'widgetshop';
    d.panels.board.data = { ...d.panels.board.data, repo: 'sample', repos: ['sample', 'widgetshop'], others: {} };
    d.panels.rules.data = { ...d.panels.rules.data, repo: 'sample', repos: ['sample', 'widgetshop'], others: {} };
    delete d.panels.declined.data.heals;
    d.panels.declined.data.healsSummary = { active: 0, byRepo: {} };
    return {
      ...d,
      revsRun: 'run-a',
      revs: { ...Object.fromEntries(Object.keys(d.panels).map((k) => [k, 1])), board: rev },
      partRevs: { board: { sample: 1, widgetshop: wRev }, rules: { sample: 1, widgetshop: 1 }, declined: { heals: 1 } },
    };
  };
  const first = mkSnap(1, 1);
  const card = first.panels.belt.data.cards[0];
  const widgetBoard = (model) => {
    const b = { ...two().panels.board.data, repo: 'widgetshop', repos: ['sample', 'widgetshop'], others: {} };
    b.building = [{ repo: 'widgetshop', card: card.card, issue: card.issue, step: 'build', seats: { run: { builder: { model, effort: 'high', by: 'judge' } } } }];
    return b;
  };
  let curBoard = widgetBoard('gpt-v1');
  let releaseRefresh = null;
  let ovCalls = 0;
  const w = live({ query: '?tab=overview&view=active&repo=sample' }, first);
  w.partBody = (url) => (url === 'part?repo=widgetshop&tab=overview'
    ? { panels: { board: { error: null, data: curBoard }, rules: { error: null, data: { ...two().panels.rules.data, repo: 'widgetshop', others: {} } } } }
    : null);
  const baseFetch = w.fetch;
  w.fetch = (url, opt) => {
    if (url === 'part?repo=widgetshop&tab=overview') {
      ovCalls += 1;
      if (ovCalls === 2) return new Promise((r) => { releaseRefresh = () => r(baseFetch(url, opt)); });
    }
    return baseFetch(url, opt);
  };
  frames(w);

  // Open Card Inspector on the widgetshop card and switch to Seats & Actions.
  shown(w, 'belt').querySelector('[data-act="inspect"]').click();
  $(w, '#card-inspect .insp-tabs [data-tab="seats"]').click();
  await settle(); await settle();
  frames(w);
  assert.ok($(w, '#card-inspect .board-seats'), 'Card Inspector loaded widgetshop seats');
  assert.equal($(w, '#card-inspect .board-reading'), null, 'no reading placeholder after load');

  // Scoped Board event bumps widgetshop partRev: Inspector keeps seats visible during background refresh.
  w.partAsks = [];
  curBoard = widgetBoard('gpt-v2');
  const s2 = mkSnap(2, 2);
  w.sources[0].emit('panel', { id: 'board', rev: 2, partRevs: { sample: 1, widgetshop: 2 }, part: s2.panels.board, updatedAt: s2.updatedAt });
  await settle();
  frames(w);
  assert.equal($(w, '#card-inspect .board-reading'), null, 'Card Inspector does not revert to "Reading the Board data"');
  assert.ok($(w, '#card-inspect .board-seats'), 'Card Inspector keeps widgetshop seats visible while refreshing');
  assert.ok(releaseRefresh, 'background GET /part?repo=widgetshop&tab=overview started');
  releaseRefresh();
  await settle(); await settle();
  frames(w);
  assert.ok($(w, '#card-inspect .board-seats').textContent.includes('gpt-v2'), 'Card Inspector updates seats in place');

  // Close Card Inspector: a later widgetshop Board bump sends zero background tab=overview fetch.
  key(w, 'Escape');
  w.partAsks = [];
  const s3 = mkSnap(3, 3);
  w.sources[0].emit('panel', { id: 'board', rev: 3, partRevs: { sample: 1, widgetshop: 3 }, part: s3.panels.board, updatedAt: s3.updatedAt });
  await settle();
  assert.deepEqual((w.partAsks || []).filter((u) => u.includes('tab=overview')), [], 'closed Inspector sends zero background overview fetch');
});

// Bug it catches (h8a0e1f818b76, hf8aea850d074): a new dollar total changed the 'cost' key of pieces() (panels/belt.js),
// so pieces() replaced the whole .live-cost span, including the unchanged token tile.
test('On the belt: lint keeps its step while waiting for a slot and drops the wait on refresh', () => {
  const w = v2({ query: '?tab=overview', open: ['belt'] }), d = full(), c = d.panels.belt.data.cards[0];
  const action = 'waiting for a test slot (2 of 2 in use)';
  Object.assign(c, { step: 'lint', track: null, model: null, live: { turns: 0, action } });
  deliver(w, d);
  const row = () => shown(w, 'belt').querySelector(`li[data-key*="${c.card}"]`);
  assert.match(row().textContent, /lint/i);
  assert.ok(row().textContent.includes(action));
  const running = full();
  Object.assign(running.panels.belt.data.cards[0], { step: 'lint', track: null, model: null, live: null });
  next(w, running);
  assert.match(row().textContent, /lint/i);
  assert.ok(!row().textContent.includes(action));
});

test('On the belt: a cost refresh updates dollars in place and keeps .live-cost and its token tile', () => {
  const w = v2({ query: '?tab=overview', open: ['belt'] }), d = full(), c = d.panels.belt.data.cards[0];
  Object.assign(c, { reading: true, usd: 1.25, tokens: { claude: 1000, codex: 500 } });
  deliver(w, d);
  const row = shown(w, 'belt').querySelector(`li[data-key*="${c.card}"]`);
  const cost = row.querySelector('.live-cost'), num = cost.querySelector('.num'), tile = cost.lastChild;
  assert.ok(cost && num && tile, 'the belt row draws .live-cost with its dollar figure and token tile');
  assert.equal(num.textContent, '$1.25');
  const d2 = full();
  Object.assign(d2.panels.belt.data.cards[0], { reading: true, usd: 2.5, tokens: { claude: 1000, codex: 500 } });
  next(w, d2);
  assert.equal(row.querySelector('.live-cost'), cost, '.live-cost was replaced on a cost refresh');
  assert.equal(cost.querySelector('.num'), num, 'the dollar figure node was replaced');
  assert.equal(cost.lastChild, tile, 'the unchanged token tile was replaced');
  w.Date.now = () => T0 + 1000;
  w.frames.splice(0).forEach((fn) => fn());
  assert.equal(num.textContent, '$2.50', 'the dollar figure updated in place');
});

// Bug it catches (h8a0e1f818b76, hf8aea850d074): moving from Test to Land in the open Card Inspector called
// panel.replaceChildren() on Steps & Timeline, rebuilding details.track-detail and its timeline container.
test('Card Inspector: moving from Test to Land keeps the open timeline container and retimes the new step', () => {
  const w = v2({ query: '?tab=overview', open: ['belt'] });
  const snap = (records, since) => {
    const d = full(), c = d.panels.belt.data.cards[0];
    c.track = { ...c.track, at: records[records.length - 1].name, since, records };
    return d;
  };
  const d1 = snap([
    { name: 'building', state: 'done', sec: 120, at: iso(T0 - 240000) },
    { name: 'tests', state: 'now', sec: null, at: null },
  ], iso(T0 - 60000));
  const card = d1.panels.belt.data.cards[0].card;
  deliver(w, d1);
  inspectSteps(w, shown(w, 'belt').querySelector(`li[data-key*="${card}"]`));
  const track6 = $(w, '#card-inspect .insp-body > ol.track6');
  const det = $(w, '#card-inspect .insp-body > details.track-detail');
  const ol = det.querySelector(':scope > ol.timeline'), first = ol.children[0];
  assert.ok(track6 && det && ol && first, 'Steps & Timeline drew its track and timeline');
  const d2 = snap([
    { name: 'building', state: 'done', sec: 120, at: iso(T0 - 240000) },
    { name: 'tests', state: 'done', sec: 60, at: iso(T0 - 30000) },
    { name: 'landing', state: 'now', sec: null, at: null },
  ], iso(T0 - 30000));
  next(w, d2);
  assert.equal($(w, '#card-inspect .insp-body > ol.track6'), track6, 'track6 was replaced');
  assert.equal($(w, '#card-inspect .insp-body > details.track-detail'), det, 'details.track-detail was replaced');
  assert.equal(det.querySelector(':scope > ol.timeline'), ol, 'ol.timeline was replaced');
  assert.equal(ol.children[0], first, 'existing Build step row was replaced');
  assert.equal(ol.children.length, 3, 'Land step was added');
  assert.equal(typeof det.retime, 'function', 'kept timeline has retime for the running Land step');
  const landDur = ol.children[2].querySelector(':scope > .tl-dur');
  const before = landDur.textContent;
  w.Date.now = () => T0 + 90000;
  det.retime();
  assert.notEqual(landDur.textContent, before, 'retime updates the live Land step duration on the kept timeline');
});

// Bug it catches (#3636): Card Inspector keyed draw() on the whole card object, so volatile tokens/usd/live SSE ticks
// rebuilt .insp-card and detached open .board-seats <select> controls and Done-when DOM.
test('Card Inspector: volatile tokens/usd/live SSE updates keep Seats <select> and Done-when nodes while updating summary and Board seats', async () => {
  const mkSnap = (beltRev, boardRev, beltPatch, boardPatch) => {
    const d = full();
    const c = d.panels.belt.data.cards[0];
    Object.assign(c, {
      reading: true, usd: 1.25, tokens: { claude: 400000, codex: 12300 },
      live: { turns: 2, action: 'Read: app.js', lastOutputAt: iso(T0 - 30000) },
      doneWhen: { items: 2, met: 1, failed: [] },
    }, beltPatch);
    Object.assign(d.panels.board.data.review[0], { doneWhen: { items: 2, met: 1, failed: [] } }, boardPatch);
    return {
      ...d,
      revsRun: 'run-v',
      revs: { ...Object.fromEntries(Object.keys(d.panels).map((k) => [k, 1])), belt: beltRev, board: boardRev },
    };
  };
  const s1 = mkSnap(1, 1);
  const w = live({ query: '?tab=overview&view=active&repo=sample' }, s1);
  frames(w);

  // Open Card Inspector on c3-63, switch to Seats & Actions, and open Settings (<select> controls).
  shown(w, 'belt').querySelector('li[data-key="sample:c3-63"] [data-act="inspect"]').click();
  $(w, '#card-inspect .insp-tabs [data-tab="seats"]').click();
  $(w, '#card-inspect .board-seats [data-act="seats"]').click();
  const selectsBefore = Array.from(w.document.querySelectorAll('#card-inspect .board-seats select'));
  const inspTopBefore = $(w, '#card-inspect .insp-card .insp-top');
  assert.ok(selectsBefore.length >= 3, 'Seats & Actions Settings opened with <select> controls');
  selectsBefore[0].focus();
  assert.equal($(w, '#card-inspect .insp-card .live-action').textContent, 'now: Reading app.js');

  // Emit volatile-only Belt SSE tick (tokens, usd, live): <select> nodes stay identical and summary patches in place.
  const s2 = mkSnap(2, 1, {
    usd: 3.75, tokens: { claude: 520000, codex: 18000 },
    live: { turns: 5, action: 'Edit: app.js', lastOutputAt: iso(T0 - 2000) },
  });
  w.sources[0].emit('panel', { id: 'belt', rev: 2, part: s2.panels.belt, updatedAt: s2.updatedAt });
  frames(w);
  const selectsAfter = Array.from(w.document.querySelectorAll('#card-inspect .board-seats select'));
  assert.equal(selectsAfter.length, selectsBefore.length, 'same number of seat <select> controls');
  selectsBefore.forEach((sel, i) => {
    assert.equal(selectsAfter[i], sel, `seat <select> #${i} DOM node stayed identical across volatile tick`);
    assert.ok(sel.isConnected, `seat <select> #${i} remained connected`);
  });
  assert.equal(w.document.activeElement, selectsBefore[0], 'focus stayed on the open seat <select>');
  assert.equal($(w, '#card-inspect .insp-card .insp-top'), inspTopBefore, '.insp-card patched in place');
  assert.equal($(w, '#card-inspect .insp-card .live-action').textContent, 'now: Editing app.js');
  assert.match($(w, '#card-inspect .insp-card .insp-live').textContent, /5 model replies/);

  // Board-supplied seat change still updates Seats & Actions even when the Belt card is unchanged.
  const s3 = mkSnap(2, 2, {
    usd: 3.75, tokens: { claude: 520000, codex: 18000 },
    live: { turns: 5, action: 'Edit: app.js', lastOutputAt: iso(T0 - 2000) },
  }, { seats: { run: { builder: { model: 'gpt-6.1-sol', effort: 'high', by: 'judge' } } } });
  w.sources[0].emit('panel', { id: 'board', rev: 2, part: s3.panels.board, updatedAt: s3.updatedAt });
  await settle();
  frames(w);
  assert.match($(w, '#card-inspect .board-seats .board-seat[data-seat="builder"]').textContent, /gpt-6\.1-sol.*Judge's pick/);

  // Done-when tab also keeps its <details> node across volatile Belt SSE ticks.
  $(w, '#card-inspect .insp-tabs [data-tab="donewhen"]').click();
  await settle();
  const dwBefore = $(w, '#card-inspect .insp-body > details.board-donewhen');
  assert.ok(dwBefore, 'Done when tab drew its fold');
  const s4 = mkSnap(3, 2, {
    usd: 4.5, tokens: { claude: 610000, codex: 22000 },
    live: { turns: 7, action: 'Bash: npm test', lastOutputAt: iso(T0 - 1000) },
  }, { seats: { run: { builder: { model: 'gpt-6.1-sol', effort: 'high', by: 'judge' } } } });
  w.sources[0].emit('panel', { id: 'belt', rev: 3, part: s4.panels.belt, updatedAt: s4.updatedAt });
  frames(w);
  assert.equal($(w, '#card-inspect .insp-body > details.board-donewhen'), dwBefore, 'Done-when fold DOM node stayed identical across volatile tick');
  assert.equal($(w, '#card-inspect .insp-card .live-action').textContent, 'now: Running tests');

  // Switching to Steps & Timeline reflects the updated usd cost.
  $(w, '#card-inspect .insp-tabs [data-tab="steps"]').click();
  assert.match($(w, '#card-inspect .insp-body details.track-detail').textContent, /\$4\.50/);
});

// Bug it catches (#3636): On the belt ran ctx.list() on the hidden ul.rows.belt during Stages view on every refresh.
test('Stages: skips hidden Belt list reconciliation and renders fresh rows when switching back to List view', () => {
  const w = v2({ query: '?tab=overview', open: ['belt'] }), d1 = full();
  deliver(w, d1);
  const belt = shown(w, 'belt'), list = belt.querySelector('ul.rows.belt');
  assert.equal(list.hidden, false, 'starts in List view');
  assert.equal(list.querySelectorAll('li.belt-card').length, 2, 'List view renders both initial cards');

  // Switch to Stages view and open Card Inspector to ensure INSPECT.refresh stays active while list diffing is skipped.
  belt.querySelector('[data-belt-view="stages"]').click();
  assert.equal(list.hidden, true, 'List is hidden in Stages view');
  belt.querySelector('.belt-stages .pcard[data-key="sample:c3-63"] .pcard-go').click();
  assert.equal($(w, '#card-inspect').hidden, false, 'Card Inspector opened from Stages');

  // Update card 0, remove card 1, and add a new card while in Stages view.
  const d2 = full(), c0 = d2.panels.belt.data.cards[0];
  Object.assign(c0, {
    title: 'Updated while in stages', usd: 9.5, reading: true,
    live: { turns: 3, action: 'Bash: npm test', lastOutputAt: iso(T0 - 1000) },
  });
  d2.panels.belt.data.cards.splice(1, 1, {
    ...d2.panels.belt.data.cards[1], card: 'c9-99', issue: 99, title: 'Added while in stages',
  });
  next(w, d2);

  // Hidden list was NOT reconciled while in Stages view.
  assert.equal(list.querySelectorAll('li.belt-card').length, 2, 'hidden list kept its previous row count');
  assert.ok(list.querySelector('li[data-key="widgetshop:c4-5"]'), 'removed card still present in skipped hidden list');
  assert.equal(list.querySelector('li[data-key="widgetshop:c9-99"]'), null, 'new card not reconciled into hidden list');
  assert.match(list.querySelector('li[data-key="sample:c3-63"] .title').textContent, /Rebuild the dashboard/, 'hidden list row kept stale title');

  // Stages view and open Card Inspector both stayed fresh.
  assert.match(belt.querySelector('.belt-stages .pcard[data-key="sample:c3-63"]').textContent, /Updated while in stages/);
  assert.ok(belt.querySelector('.belt-stages .pcard[data-key="widgetshop:c9-99"]'), 'Stages view shows the new card');
  assert.equal(belt.querySelector('.belt-stages .pcard[data-key="widgetshop:c4-5"]'), null, 'Stages view dropped the removed card');
  assert.match($(w, '#card-inspect .insp-title').textContent, /Updated while in stages/);
  assert.equal($(w, '#card-inspect .insp-card .live-action').textContent, 'now: Running tests');

  // Switching back to List view reconciles and draws fresh rows.
  key(w, 'Escape');
  belt.querySelector('[data-belt-view="list"]').click();
  assert.equal(list.hidden, false, 'List is visible again');
  assert.equal(list.querySelector('li[data-key="widgetshop:c4-5"]'), null, 'removed card is gone after returning to List');
  assert.match(list.querySelector('li[data-key="sample:c3-63"] .title').textContent, /Updated while in stages/);
  assert.match(list.querySelector('li[data-key="widgetshop:c9-99"] .title').textContent, /Added while in stages/);
});

// Bug it catches (F3): gating observeBtn() on btn.isConnected inside ACT_FEEDBACK.apply() left IntersectionObserver
// on the detached old Stop & keep button when parts/belt-inspect.js created a fresh detached S.actsBox and called
// cardActs() before inserting the replacement button into the DOM.
test('Card Inspector Stop & keep transfers IntersectionObserver when snapshot replaces button in detached actsBox', async () => {
  const w = v2({ query: '?tab=live&view=active' }), d = full(), c = d.panels.belt.data.cards[0];
  c.acts = ['shut', 'land'];
  const observers = [];
  w.IntersectionObserver = class {
    constructor(cb) { this.cb = cb; this.targets = []; this.disconnected = false; observers.push(this); }
    observe(el) { this.targets.push(el); }
    disconnect() { this.disconnected = true; }
  };
  let resolveStop;
  try {
    deliver(w, d);
    shown(w, 'belt').querySelector(`li[data-key*="${c.card}"] [data-act="inspect"]`).click();
    $(w, '#card-inspect .insp-tabs [data-tab="seats"]').click();
    const stopBtn = () => $(w, '#card-inspect .card-acts [data-act="stop-card"]');
    const b1 = stopBtn();
    w.reply = new Promise((resolve) => { resolveStop = resolve; });
    b1.click();
    b1.click();
    assert.equal(b1.textContent, 'Stopping');
    const obs1 = observers.find((o) => o.targets.includes(b1));
    assert.ok(obs1, 'first Stop & keep button is observed');
    const d2 = full();
    d2.panels.belt.data.cards[0].acts = ['shut'];
    next(w, d2);
    const b2 = stopBtn();
    assert.notEqual(b2, b1, 'snapshot changing c.acts replaces the Stop & keep button');
    assert.equal(b2.textContent, 'Stopping', 'replacement button keeps running feedback');
    const obs2 = observers.find((o) => o.targets.includes(b2));
    assert.ok(obs2, 'replacement Stop & keep button gets observed despite detached apply()');
    assert.equal(obs1.disconnected, true, 'observer on detached old button is disconnected');
    obs1.cb([{ isIntersecting: false }]);
    assert.equal(w.document.querySelector('#toast-stack .toast.run'), null, 'stale detached observer does not spawn duplicate toast');
    obs2.cb([{ isIntersecting: false }]);
    assert.equal(w.document.querySelectorAll('#toast-stack .toast.run').length, 1, 'new observer shows toast when replacement scrolls out of view');
    obs2.cb([{ isIntersecting: true }]);
    assert.equal(w.document.querySelector('#toast-stack .toast.run'), null, 'new observer hides toast when replacement returns to view');
    resolveStop(new Response('stopped', { status: 200, headers: { 'Content-Type': 'text/plain; charset=utf-8' } }));
    await settle(); await settle();
    w.ACT_FEEDBACK.clear(`belt:${c.repo}:${c.card}:stop-card`);
  } finally {
    w.reply = undefined;
    delete w.IntersectionObserver;
  }
});

// Bug it catches (E10): drawPush patched the waiting batch push row without calling ACT_FEEDBACK.sync(li), so
// healthPair's immediate redraw wiped Pushing, Try again, and Started from the Push now button.
test('Belt waiting push Push now keeps Pushing, Try again, and Started across drawPush redraws', async () => {
  const d = full();
  d.panels.belt.data.pushes = [{
    repo: 'sample',
    unpushed: [{ card: 'pending', issue: 1, since: iso(T0) }],
    fullTest: { command: true },
    control: { rules: { push: true, pushbatch: true, pushbatchwhen: '17:00' } },
  }];
  const w = v2({ query: '?tab=live&view=active' });
  next(w, d);
  const pushBtn = () => shown(w, 'belt').querySelector('.pb-card [data-act="push-now"]');
  assert.ok(pushBtn(), 'Push now button rendered on waiting batch push row');
  let rejectPush;
  w.reply = { ok: false, status: 500, text: () => new Promise((r) => { rejectPush = () => r('push failed'); }) };
  pushBtn().click(); // arms Push now
  pushBtn().click(); // sends push-now and triggers healthPair's immediate redraw
  await settle();
  assert.match(pushBtn().textContent, /Pushing/, 'Push now keeps Pushing after drawPush patch');
  assert.ok(pushBtn().classList.contains('is-run'), 'Push now keeps is-run after drawPush patch');
  rejectPush();
  await settle(); await settle();
  assert.equal(pushBtn().textContent, 'Try again', 'Push now keeps Try again after refusal redraw');

  let resolvePush;
  w.posts.length = 0;
  w.reply = new Promise((r) => { resolvePush = r; });
  pushBtn().click();
  await settle();
  assert.equal(w.posts.length, 1, 'Try again sends one push-now POST');
  assert.match(pushBtn().textContent, /Pushing/, 'Push now keeps Pushing on retry');
  resolvePush(record({ mode: 'run' }));
  await settle(); await settle();
  assert.equal(pushBtn().textContent, '✓ Started', 'Push now keeps Started after completion redraw');
  assert.ok(pushBtn().classList.contains('is-ok'), 'Push now keeps is-ok after completion redraw');
});

// Bug it catches (F1): ACT_FEEDBACK.apply() ran before inserting card action buttons into box, dropping .af-why on redraw.
test('Belt card action refusal keeps .af-why beside Try again after switching List to Stages and back', async () => {
  const w = v2({ query: '?tab=live&view=active' }), d = full(), c = d.panels.belt.data.cards[0];
  c.acts = ['shut', 'land'];
  deliver(w, d);
  const belt = shown(w, 'belt');
  const stopBtn = () => belt.querySelector(`li[data-key*="${c.card}"] [data-act="stop-card"]`);
  w.reply = new Response('busy now', { status: 409, headers: { 'Content-Type': 'text/plain; charset=utf-8' } });
  stopBtn().click();
  stopBtn().click();
  await settle(); await settle();
  assert.equal(stopBtn().textContent, 'Try again');
  assert.match(stopBtn().parentElement.querySelector(`.af-why[data-for-focus="${stopBtn().dataset.focus}"]`)?.textContent || '', /Not done: busy now/);
  belt.querySelector('[data-belt-view="stages"]').click();
  const d2 = full();
  d2.panels.belt.data.cards[0].acts = ['shut'];
  next(w, d2);
  belt.querySelector('[data-belt-view="list"]').click();
  assert.equal(stopBtn().textContent, 'Try again');
  assert.match(stopBtn().parentElement.querySelector(`.af-why[data-for-focus="${stopBtn().dataset.focus}"]`)?.textContent || '', /Not done: busy now/);
});

// Bug it catches (F3): a taken 500 response on a Belt card action was prefixed with "Not done:".
test('Belt card action taken 500 omits Not done prefix', async () => {
  const w = v2({ query: '?tab=live&view=active' }), d = full(), c = d.panels.belt.data.cards[0];
  c.acts = ['shut'];
  deliver(w, d);
  const stopBtn = shown(w, 'belt').querySelector(`li[data-key*="${c.card}"] [data-act="stop-card"]`);
  w.reply = new Response('stopped and kept; ruling NOT logged', { status: 500, headers: { 'Content-Type': 'text/plain; charset=utf-8' } });
  stopBtn.click();
  stopBtn.click();
  await settle(); await settle();
  assert.equal(stopBtn.parentElement.querySelector(`.af-why[data-for-focus="${stopBtn.dataset.focus}"]`)?.textContent, 'stopped and kept; ruling NOT logged');
});

// Bug it catches (#4984): list() drew duplicate items, left earlier duplicate-key rows stuck in the DOM after
// redraw or card removal, and dropped keyboard focus when focus sat on a later duplicate copy.
test('Live Floor list draws one row per card, keeps focus on a later duplicate copy, preserves help lines, and clears removed cards', () => {
  const w = v2({ query: '?tab=live&view=active' }), d1 = full(), c0 = d1.panels.belt.data.cards[0];
  d1.panels.belt.data.cards = [{ ...c0, title: 'First copy' }, { ...c0, title: 'Second copy' }];
  deliver(w, d1);
  const belt = shown(w, 'belt'), ul = belt.querySelector('ul.rows.belt');
  assert.equal(ul.querySelectorAll('li.belt-card').length, 1);
  assert.match(ul.querySelector('li.belt-card .title').textContent, /First copy/);
  const kept = ul.querySelector('li.belt-card');

  const d2 = full();
  d2.panels.belt.data.cards = [{ ...d2.panels.belt.data.cards[0], title: 'Updated once' }];
  next(w, d2);
  assert.equal(ul.querySelectorAll('li.belt-card').length, 1);
  assert.equal(ul.querySelector('li.belt-card'), kept);
  assert.match(kept.querySelector('.title').textContent, /Updated once/);

  // Insert an earlier duplicate copy before kept so kept is the second copy; focus its issue link.
  // (A real duplicate made by list() holds Belt's own part keys on its nodes, so kept stays the live second copy.)
  const earlier = kept.cloneNode(true);
  ul.insertBefore(earlier, kept);
  const keptLink = kept.querySelector('a.issue');
  assert.ok(keptLink, 'second copy has an issue link');
  keptLink.focus();
  assert.equal(w.document.activeElement, keptLink);

  const d3 = full();
  d3.panels.belt.data.cards = [{ ...d3.panels.belt.data.cards[0], title: 'Still running' }];
  next(w, d3);
  assert.equal(ul.querySelectorAll('li.belt-card').length, 1);
  assert.equal(ul.querySelector('li.belt-card'), kept, 'focused second copy is kept');
  assert.equal(w.document.activeElement, keptLink, 'keyboard focus stays on the issue link');
  assert.match(kept.querySelector('.title').textContent, /Still running/);

  const d4 = full();
  d4.panels.belt.data.cards = [];
  next(w, d4);
  assert.equal(ul.querySelectorAll('li.belt-card').length, 0);

  // Check list() directly in jsdom with a real .help-line[data-help] child (app-feed's helpLines() strips
  // unlisted data-help nodes from a panel after render).
  const app = coreOf(w), box = w.document.createElement('ul');
  const help = w.document.createElement('p');
  help.className = 'help-line';
  help.dataset.help = 'belt';
  help.textContent = 'Help text';
  const row1 = w.document.createElement('li'); row1.dataset.key = 'c1'; row1.textContent = 'one';
  const row2 = w.document.createElement('li'); row2.dataset.key = 'c1'; row2.textContent = 'two';
  box.append(row1, help, row2);
  app.list(box, [{ id: 'c1', label: 'kept' }], (x) => x.id, (x) => { const li = w.document.createElement('li'); li.textContent = x.label; return li; }, (n, x) => { n.textContent = x.label; });
  assert.deepEqual(Array.from(box.children, (n) => [n.dataset.key || '', n.textContent]), [['c1', 'kept'], ['', 'Help text']]);
  app.list(box, [], (x) => x.id, () => w.document.createElement('li'));
  assert.deepEqual(Array.from(box.children), [help], 'help line stays after card leaves');
});

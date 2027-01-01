// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Plan destination (parts/plan-page.js): the plan the stepper shows once Start plan is taken.
// Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { deliver, next, settle, full, cases, advance, seen, cssAt, cssRule, read, $, frames, panel } from './dashboard-view.helpers.mjs';
import { v2, key, resizeTo, snap as liveSnap, coreOf, choose } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const SAVED = { decision: false, filed: false, mockup: false, review: false };
// A plan record as `conveyor.sh plan list` gives it (lib/planrun.sh plan.json, with spent).
const PLAN = { id: '0123456789ab', planRev: 1, cli: 'claude', model: 'claude-opus-5-5', effort: 'high', planusd: 5, state: 'done', run: 1, created: '2026-12-08T05:00:00Z', updated: '2026-12-08T05:01:00Z', reason: '', spent: 0.12, saved: SAVED };
const reply = (list) => () => ({ ok: true, status: 200, json: () => Promise.resolve(list) });

// Bug it catches: a start took the list's newest plan as the one it made, but two plans started in one second tie on
// created and `plan list` can sort an earlier one first, so the stepper showed another plan than the one started. It
// shows the plan of the id the POST returned.
test('Start plan opens the plan the server says it started, not the list\'s newest', async () => {
  const d = full();
  const rules = d.panels.rules.data;
  rules.repo = 'Workshop';
  rules.repos = ['Workshop', 'Studio'];
  rules.others = { Studio: { repo: 'Studio' } };
  const w = v2({ query: '?tab=plan' }), fetch = w.fetch, started = { ...PLAN, id: 'fedcba987654' };
  w.plansReply = reply([PLAN]);
  w.planPosts = [];
  w.fetch = (url, opt) => {
    if (opt?.method !== 'POST' || !/^api\/plans(\/|$)/.test(url)) return fetch(url, opt);
    w.planPosts.push(url);
    w.plansReply = reply([PLAN, started]);  // the list as the host reads it after the start, the tie sorted against it
    return Promise.resolve({ ok: true, status: 202, text: () => Promise.resolve(`{"plan":"${started.id}","run":1,"runId":"${started.id}.1"}`) });
  };
  deliver(w, d);
  await settle(); await settle();
  const choose = (id, label) => {
    const menu = $(w, id);
    menu.value = [...menu.options].find((o) => o.textContent === label).value;
    menu.dispatchEvent(new w.Event('change', { bubbles: true }));
  };
  choose('#plan-scope', 'Studio');
  await settle(); await settle();
  assert.equal($(w, '#plan-brief').value, '', 'the other project has its own form');
  choose('#plan-scope', 'Workshop');
  await settle(); await settle();
  choose('#plan-planner-model', 'claude-opus-5-5');
  choose('#plan-planner-effort', 'medium');
  const brief = $(w, '#plan-brief');
  brief.value = 'Add a retry list';
  brief.dispatchEvent(new w.Event('input', { bubbles: true }));
  assert.equal($(w, '#plan-start').textContent, 'Start planning → Paid run');
  assert.match($(w, '.composer-foot').textContent, /claude-opus-5-5 \(medium\)/);
  assert.deepEqual(w.planPosts, []);
  $(w, '#plan-start').click();
  await settle(); await settle();
  assert.deepEqual(w.planPosts, ['api/plans']);
  assert.match($(w, '.plan-head').textContent, /Plan fedcba987654/);
});

// An older plan with a saved decision, beside PLAN, the newest.
const OLDER = { ...PLAN, id: 'ba9876543210', created: '2026-12-07T05:00:00Z', saved: { ...SAVED, decision: true } };
// The page on Plan with the snapshot d and the plan list [PLAN, OLDER]. A POST to api/plans/<id>/… is kept in
// w.planPosts and answered 202 with run 2 of that plan; a read of a run's log is the shared fake server's (w.logReply).
async function page(d = full(), talk = null) {
  const w = v2({ query: '?tab=plan' }), fetch = w.fetch;
  w.plansReply = reply([PLAN, OLDER]);
  if (talk) w.talkReply = talk;  // the saved talk of a plan, by its read's address (the shared fake server's)
  w.planPosts = [];
  w.fetch = (url, opt) => {
    if (opt?.method !== 'POST' || !/^api\/plans(\/|$)/.test(url)) return fetch(url, opt);
    w.planPosts.push(url);
    const id = /^api\/plans\/([0-9a-f]{12})\//.exec(url)[1];
    return Promise.resolve({ ok: true, status: 202, text: () => Promise.resolve(`{"plan":"${id}","run":2,"runId":"${id}.2"}`) });
  };
  deliver(w, d);
  await settle(); await settle();
  $(w, '.saved-card .btn-primary').click();
  await settle(); await settle();
  return w;
}
test('a snapshot cannot replace live issues or erase refinement notes while Plan stays open', async () => {
  const d = full();
  const w = await page(d);
  $(w, '#plan-back').click();
  const fetch = w.fetch;
  w.fetch = (url, opt) => url === 'api/plans/issues?repo=sample'
    ? Promise.resolve(reply({ issues: [{ number: 41, title: 'Slow release note scan' }] })()) : fetch(url, opt);
  $(w, '#plan-src-issue').click();
  await settle();
  $(w, '[data-gh="41"]').click();
  const brief = $(w, '#gh-refine-note');
  brief.value = 'Half a brief'; brief.dispatchEvent(new w.Event('input', { bubbles: true }));
  const d2 = JSON.parse(JSON.stringify(d));
  d2.panels.rules.data.open = { count: 1, issues: [{ repo: 'sample', issue: 42, title: 'Flaky lock test', labels: [] }] };
  next(w, d2);
  await settle(); await settle();
  assert.equal($(w, '#gh-list').textContent, '#41 Slow release note scan');
  assert.equal($(w, '#gh-refine-note').value, 'Half a brief');
});

// ---- the plan list read again by the page itself ----
// The page on Plan with the plan list w.listNow (list, which the test changes as the host would); w.plansAsks lists
// the reads of it and w.logAsks the reads of a run's log (the shared fake server's). talk: the saved talk, {messages}.
async function onPlan(list, talk = null) {
  const d = full();
  const w = v2({ query: '?tab=plan' });
  if (talk) w.talkReply = () => talk;
  w.listNow = list;
  w.plansReply = () => reply(w.listNow)();
  deliver(w, d);
  await settle(); await settle();
  $(w, '.saved-card .btn-primary').click();
  await settle(); await settle();
  return w;
}
// The open plan and its question used to add a second main heading.
test('Plan keeps one main heading through Decisions and Back to the list', async () => {
  const w = await onPlan([DECIDED]);
  const headings = () => Array.from(w.document.querySelectorAll('h1'), (el) => el.id);
  $(w, '#plan-stage-2').click();
  assert.ok($(w, 'h2#plan-question'));
  assert.deepEqual(headings(), ['page-title']);
  $(w, '#plan-back').click();
  await settle();
  assert.equal($(w, '#page-title').textContent, '1. Brief & Plans');
  assert.equal($(w, '.plan-resume h2').textContent, 'Saved Plans');
  assert.deepEqual(headings(), ['page-title']);
});

const reads = (w) => w.plansAsks.length;
test('a stalled list body times out, then failed polls lock writes and back off until recovery', async () => {
  const w = await onPlan([PLAN]), good = w.plansReply;
  const rename = () => $(w, `#plan-rename-${PLAN.id}`);
  let signal;
  w.plansReply = (_, s) => {
    signal = s;
    return { ok: true, json: () => new Promise((resolve, reject) => s.addEventListener('abort', () => reject(s.reason))) };
  };
  advance(w, 30000); await settle();
  advance(w, 24999);
  assert.equal(signal.aborted, false);
  advance(w, 1); await settle();
  assert.equal(signal.aborted, true);
  assert.match($(w, '.plan-studio').textContent, /Plan list is stale/);
  assert.equal(rename().disabled, false);
  w.plansReply = () => ({ ok: false, status: 503, text: async () => 'Host busy' });
  for (const delay of [2000, 4000, 8000, 30000, 30000]) {
    const before = reads(w);
    advance(w, delay - 1);
    assert.equal(reads(w), before);
    advance(w, 1); await settle();
    assert.equal(reads(w), before + 1);
    assert.equal(rename().disabled, true);
  }
  w.plansReply = good;
  advance(w, 30000); await settle();
  assert.equal(rename().disabled, false);
  w.plansReply = () => ({ ok: false, status: 401, text: async () => 'Login required' });
  const before = w.navigations;
  advance(w, 30000); await settle();
  assert.equal(w.navigations, before + 1, 'an expired Plan GET must open login');
  const count = reads(w);
  advance(w, 2000); await settle();
  assert.equal(reads(w), count + 1, 'recovery reset the failure count');
});

const RUNNING = { ...PLAN, state: 'running', run: 2, decisions: [{ id: 'D-01', title: 'Store', options: [{ id: 'A', name: 'Files' }, { id: 'B', name: 'SQLite' }] }] };

// A stale list used to lose the selected plan and leave a stopped run on screen.
test('All Plans keeps the decision count, Planner menus follow the roster and Stop targets the polled run', async () => {
  const decisions = Array.from({ length: 5 }, (_, i) => ({ ...RUNNING.decisions[0], id: 'D-' + (i + 1), chosen: i < 4 ? 'A' : '' }));
  const p = { ...RUNNING, decisions, cli: 'codex', model: 'gpt-6.1-sol', effort: 'low' };
  const w = await onPlan([p]);
  const tabs = () => Array.from(w.document.querySelectorAll('#subribbon [role=tab]'));
  assert.deepEqual(tabs().map((b) => b.firstChild.textContent), ['1. Brief & Plans', '2. Decisions', '3. Draft & Review', '4. Preflight & File']);
  assert.equal(tabs()[1].querySelector('.sub-count').textContent, '4/5');
  assert.equal(tabs()[3].disabled, true);
  tabs()[0].click();
  assert.ok($(w, '.plan-resume'));
  tabs()[1].click();
  assert.ok($(w, '.plan-decisions'));
  assert.equal($(w, '#plan-stage-1, #plan-stage-3, #plan-stage-4, #plan-stage-5, #plan-show-chat, #plan-change-text'), null);
  tabs()[2].click();
  assert.match($(w, '#plan-document-view').textContent, /No draft yet/);
  const menu = (k) => $(w, '#plan-planner-' + k);
  const choose = (k, value) => {
    const el = menu(k);
    el.value = value;
    el.dispatchEvent(new w.Event('change'));
    assert.equal(menu(k).value, value);
  };
  choose('cli', 'claude');
  assert.deepEqual(Array.from(menu('model').options, (o) => o.value), full().panels.rules.data.modelSettings.builder.models.claude);
  choose('model', 'claude-opus-5-5');
  assert.deepEqual(Array.from(menu('effort').options, (o) => o.value), full().panels.rules.data.modelSettings.builder.clis.claude.efforts);
  choose('effort', 'high');
  w.listNow = [{ ...p, run: 3, planRev: 2 }];
  advance(w, 1999); await settle();
  assert.match($(w, '.run-banner').textContent, /run 2/);
  advance(w, 1); await settle(); await settle();
  assert.match($(w, '.run-banner').textContent, /run 3/);
  assert.equal(menu('cli').value, 'claude');
  const posts = [], fetch = w.fetch;
  w.fetch = (url, opt) => {
    if (!opt?.method || opt.method !== 'POST') return fetch(url, opt);
    posts.push([url, JSON.parse(opt.body)]);
    w.listNow = [{ ...p, state: 'stopped', run: 3, planRev: 3 }];
    return Promise.resolve({ ok: true, text: async () => 'Stopped' });
  };
  const stop = $(w, '.run-banner button');
  assert.equal(stop.textContent, 'Stop');
  stop.click();
  await settle(); await settle();
  assert.deepEqual(posts, [['api/plans/' + p.id + '/stop', { repo: 'sample', rev: 2, run: 3 }]]);
  assert.equal($(w, '.run-banner'), null);
});

// Bug it catches: a run's end event drew the page from the list it had and did not read it again, so the plan's state,
// its stages and a decision the run saved stayed old until a draw of the Board read the list, up to 45 seconds later.
test('the end event of a run reads the plan list again, and stage 2 shows the decision that read holds', async () => {
  const w = await onPlan([RUNNING]);
  $(w, '#plan-stage-2').click();
  assert.doesNotMatch($(w, '.plan-decisions').textContent, /Pager/);
  // Let the list timer finish with the run still active before delivering the end event.
  let finish;
  w.logReply = new Promise((resolve) => { finish = resolve; });
  advance(w, 2000);
  await settle(); await settle();
  w.listNow = [{ ...RUNNING, state: 'done', planRev: 2, decisions: [...RUNNING.decisions, { id: 'D-02', title: 'Pager', options: [{ id: 'A', name: 'Pages' }, { id: 'B', name: 'Scroll' }] }] }];
  const n = reads(w);
  finish({ events: [{ run: 2, kind: 'end', state: 'done', reason: null }], cursor: 4, more: false });
  await settle(); await settle(); await settle();
  assert.equal(reads(w) - n, 1, 'the end event makes one more read of api/plans');
  $(w, '#plan-dec-2').click();
  assert.match($(w, '.plan-decisions').textContent, /Pager/, 'the decision the read holds is shown');
});

// A failed refresh after a pick must block further writes on every stale row.
test('a failed read after a pick blocks another pick and sending stale choices', async () => {
  const dec = { decisions: [{ ...RUNNING.decisions[0], chosen: 'A' }], decisionNames: ['d1'] };
  const w = await onPlan([{ ...PLAN, ...dec }, { ...OLDER, ...dec }]), fetch = w.fetch, posts = [];
  w.fetch = (url, opt) => {  // a pick the host stores, or a turn it starts; the list read stays the shared fake's
    if (opt?.method !== 'POST') return fetch(url, opt);
    posts.push(url);
    return Promise.resolve({ ok: true, status: 200, text: () => Promise.resolve('conveyor: plan: the decision stored') });
  };
  const pickB = async () => { $(w, '#plan-stage-2').click(); $(w, '#plan-opt-B').click(); await settle(); await settle(); };
  const open = (id) => { $(w, '#plan-back').click(); $(w, `#plan-resume-${id}`).click(); };  // Saved plans, then plan id
  w.plansReply = () => ({ ok: false, status: 504, text: () => Promise.resolve('') });
  await pickB();
  open(OLDER.id); await pickB();
  assert.ok($(w, '#plan-opt-B').disabled);
  assert.deepEqual(posts, [`api/plans/${PLAN.id}/pick`], 'only the first pick used current data');
  open(PLAN.id); $(w, '#plan-stage-2').click(); $(w, '#plan-send-choices').click(); await settle();
  assert.deepEqual(posts.filter((u) => /\/step$/.test(u)), [], 'no turn naming the first plan\'s old option A');
  assert.ok($(w, '#plan-send-choices').disabled);
});

// jsdom has no layout or pseudo-elements, so check the card and step marker rules directly.
test('the brief stays left aligned and only a drag shows a dashed outline, with check marks on completed steps', () => {
  const box = cssRule('.new-plan');
  assert.equal(box['text-align'], 'left');
  assert.match(box.border, /solid/);
  const card = cssRule('.composer-card');
  assert.doesNotMatch([card.border, card.outline].join(' '), /dashed/);
  assert.match(cssRule('.composer-card.drag-over').outline, /dashed/);
  assert.match(cssRule('.sub-tab.done::before').content, /✓/);
});

test('Saved plans isolates projects and opens each saved plan and the inline draft without a write', async () => {
  const d = full(), rules = d.panels.rules.data, w = v2({ query: '?tab=plan' });
  const names = ['Remember queue filters', 'Show why a card waits', 'Group the build log by step', 'Keep the last search',
    'Fit the queue on a phone', 'Clear the queue filter', 'Keep filters between visits'];
  const rows = {
    Workshop: names.map((title, i) => ({ ...PLAN, id: `0123456789a${i}`, title })),
    Studio: [{ ...OLDER, title: 'Keep the queue filter in Studio' }],
    'Empty project': [],
  };
  rules.repo = 'Workshop';
  rules.repos = Object.keys(rows);
  rules.others = { 'Empty project': { repo: 'Empty project' } };
  // The live feed leaves the other project's Rules out until Plan asks for them.
  let available = false;
  w.partBody = (url) => available && url === 'part?repo=Studio&tab=rules' ? { panels: { rules: { data: { repo: 'Studio' } } } } : null;
  const writes = [], fetch = w.fetch;
  w.fetch = (url, opt) => {
    if (opt?.method && opt.method !== 'GET' && url.startsWith('api/plans')) writes.push(url);
    return fetch(url, opt);
  };
  w.plansReply = (url) => reply(rows[new URLSearchParams(url.split('?')[1]).get('repo')])();
  deliver(w, d);
  await settle(); await settle();
  const address = w.location.href;
  // A failed Rules read must not strand the user in Studio.
  for (const repo of ['Studio', 'Workshop', 'Studio', 'Empty project']) {
    const project = $(w, '#plan-scope');
    project.value = repo;
    project.dispatchEvent(new w.Event('change', { bubbles: true }));
    await settle(); await settle();
    if (repo === 'Studio') assert.ok(w.partAsks.includes('part?repo=Studio&tab=rules'));
    assert.equal(w.location.href, address, 'the global filter stays put');
    const pickers = w.document.querySelectorAll('select[aria-label="Plan project"]');
    assert.equal(pickers.length, 1, 'Saved Plans must not repeat the project picker');
    assert.equal(pickers[0].value, repo);
    if (!available) {
      assert.equal($(w, '#plan-retry').textContent, 'Retry list');
      available = true;
      continue;
    }
    assert.ok(pickers[0].closest('.plan-intro'));
    const layout = w.document.querySelectorAll('.composer-card, .plans-toolbar, .plans-grid');
    assert.deepEqual(Array.from(layout, (el) => el.matches('.composer-card') ? 'composer' : el.matches('.plans-toolbar') ? 'toolbar' : 'grid'),
      ['composer', 'toolbar', 'grid']);
    assert.equal($(w, '.plan-resume h1, .plan-resume #plan-new, #plan-empty-new'), null);
    assert.equal(Boolean($(w, 'details[open] > #plan-new')), rows[repo].length > 0,
      'saved plans must not hide the brief');
    assert.deepEqual(Array.from(w.document.querySelectorAll('.plan-resume-row .plan-title'), (b) => b.textContent), rows[repo].map((p) => p.title));
    for (const p of rows[repo]) {
      $(w, `#plan-resume-${p.id}`).click();
      assert.equal($(w, '.plan-head .plan-title').textContent, p.title);
      assert.ok($(w, '.plan-head').textContent.includes(p.id));
      assert.ok($(w, '.plan-decisions'));
      $(w, '#plan-back').click();
    }
    if (repo === 'Studio') continue;
    assert.equal($(w, '#plan-brief').value, '');
    assert.ok(!$(w, '.plan-decisions'));
    $(w, '#plan-back').click();
  }
  await settle();
  assert.deepEqual(writes, []);
});

test('Retry list reads rows again after failure, never reporting an empty project or enabling stale writes', async () => {
  const w = v2({ query: '?tab=plan' });
  w.plansReply = () => ({ ok: false, status: 503, text: async () => 'unavailable' });
  deliver(w, full());
  assert.match($(w, '.plan-resume').textContent, /Reading plans…/);
  const all = () => $(w, '#plan-filter-Active').textContent;
  assert.equal(all(), 'Active', 'a pending first read showed a false zero');
  await settle(); await settle();
  const failed = () => {
    assert.match($(w, '.plan-resume').textContent, /Could not read plans/);
    assert.doesNotMatch($(w, '.plan-resume').textContent, /No saved plans yet/);
    assert.ok($(w, '#plan-start').disabled, 'a failed list read must block the inline paid start');
  };
  failed();
  assert.equal(all(), 'Active', 'a failed first read showed a false zero');
  $(w, '#plan-brief').value = 'Keep this idea';
  $(w, '#plan-brief').dispatchEvent(new w.Event('input'));
  w.plansReply = reply([PLAN]);
  $(w, '#plan-retry').click();
  await settle(); await settle();
  assert.equal(reads(w), 2);
  assert.equal($(w, '#plan-brief').value, 'Keep this idea');
  assert.ok(!$(w, '#plan-start').disabled);
  assert.ok($(w, `#plan-resume-${PLAN.id}`));
  w.plansReply = reply(null);
  advance(w, 30000); await settle(); await settle();
  failed();
  assert.equal(all(), 'Active (1)', 'a failed refresh keeps the last known count');
  assert.ok($(w, `#plan-resume-${PLAN.id}`));
  w.plansReply = () => ({ ...reply([DECIDED])(), headers: new Map([['X-Plan-Access', 'read']]) });
  $(w, '#plan-retry').click();
  await settle(); await settle();
  assert.match($(w, '.plan-resume').textContent, /Read only/);
  assert.ok($(w, '#plan-start').disabled);
  $(w, `#plan-resume-${DECIDED.id}`).click();
  $(w, '#plan-dec-2').click();
  assert.equal($(w, '#plan-dec-2').getAttribute('aria-current'), 'step');
  assert.ok($(w, '#plan-opt-A').disabled);
  $(w, '#plan-dec-1').click();
  $(w, '#plan-dec-next').click();
  assert.equal($(w, '#plan-dec-2').getAttribute('aria-current'), 'step');
  $(w, '#plan-document').click();
  assert.ok($(w, '#plan-document-view'));
});

// Bug it catches: the page had no timer of its own, so a running plan, review or filing showed old data for 30 to 45
// seconds; or a timer that read every 2 seconds once each had ended, or read the list while the document was hidden.
test('the plan list is read every 2 s while a plan runs, every 30 s once none does, and not while hidden', async () => {
  const w = await onPlan([RUNNING]);
  w.listNow = [PLAN, OLDER];  // the run ends: the next read holds no plan running
  let n = reads(w);
  advance(w, 2000); await settle(); await settle();
  assert.equal(reads(w) - n, 1, 'a plan runs: 2 s make 1 read');
  n = reads(w);
  advance(w, 5000); await settle(); await settle();
  assert.equal(reads(w) - n, 0, 'each plan done: 5 s make 0 reads');
  advance(w, 25000); await settle(); await settle();
  assert.equal(reads(w) - n, 1, 'each plan done: 30 s make 1 read');
  seen(w, false);
  n = reads(w);
  advance(w, 60000); await settle(); await settle();
  assert.equal(reads(w) - n, 0, 'hidden: 60 s make 0 reads');
  seen(w, true); await settle(); await settle();
  assert.equal(reads(w) - n, 1, 'visible again: one read at once');
});

test('hiding Plan aborts the log and a visible tab resumes until an empty poll sees the finished run', async () => {
  const w = await onPlan([RUNNING]), fetch = w.fetch;
  let signal;
  w.fetch = (url, opt) => {
    if (url.includes('/log?')) signal = opt.signal;
    return fetch(url, opt);
  };
  w.logReply = { events: [{ run: 2, kind: 'start' }], cursor: 1 };
  advance(w, 2000); await settle();
  seen(w, false);
  assert.equal(signal.aborted, true);
  advance(w, 4000); await settle();
  assert.equal(w.logAsks.length, 2);
  w.logReply = { events: [], cursor: 1 };
  seen(w, true); await settle();
  assert.match(w.logAsks[2], /cursor=1$/);
  w.listNow = [{ ...RUNNING, state: 'done' }];
  for (let i = 0; i < 2; i++) { advance(w, 2000); await settle(); }
  const count = w.logAsks.length;
  advance(w, 4000); await settle();
  assert.equal(w.logAsks.length, count, 'a missing end event must not keep polling alive');
});

test('a failed chat turn in the list does not cancel the log read carrying its reason', async () => {
  const w = await onPlan([RUNNING]);
  const reason = 'the model gave no answer';
  let finish;
  w.logReply = new Promise((resolve) => { finish = resolve; });
  w.listNow = [{ ...RUNNING, state: 'failed', reason }];
  advance(w, 2000);
  await settle();
  assert.equal($(w, '.run-banner'), null, 'the list already shows the turn ended');
  finish({ events: [{ run: 2, kind: 'end', state: 'failed', reason }], cursor: 1 });
  await settle();
  assert.match($(w, '#plan-bar').textContent, /The run ended failed: the model gave no answer\./);
});

test('a mixed log page cannot move the cursor past the next run start', async () => {
  const w = await onPlan([RUNNING]);
  const start = { run: 3, kind: 'start', sharedAccount: true };
  w.logReply = { events: [{ run: 2, kind: 'end', state: 'done' }, start], cursor: 2 };
  advance(w, 2000); await settle();
  w.listNow = [{ ...RUNNING, run: 3 }];
  advance(w, 2000); await settle();
  assert.equal(w.logAsks.length, 3);
  assert.match(w.logAsks[2], /cursor=0$/);
  assert.ok($(w, '.plan-shared'), 'the new follower reads the shared account warning');
});

// Bug it catches: follow() was called from a send alone, so a page opened (or reloaded) on a plan that runs showed no
// answer of that run and no Stop beside it.
test('a page that opens on a running plan reads that run\'s log from cursor 0', async () => {
  const w = await onPlan([RUNNING]);
  assert.deepEqual(w.logAsks, [`api/plans/${PLAN.id}/log?repo=sample&cursor=0`]);
});

// ---- stage 2's header, rail and buttons (issue 3223) ----
const sha = (c) => c.repeat(64);
// A plan of 2 decisions saved as d1 and d2, a mockup version, and a review round whose accepted F1 names D-01, of the
// text d1 has now (the same sha256 in decisionShas and in the round's manifest). D-02 has no pick, so saved.decision
// is false, as plansaved() gives it (lib/planrun.sh plandecticked()).
const DECIDED = { ...PLAN, saved: { ...SAVED, decision: false, mockup: true, review: true }, mockups: [{ name: 'v1', sha256: sha('c') }],
  decisions: [{ id: 'D-01', title: 'Store', category: 'Data', chosen: 'A', options: [{ id: 'A', name: 'Files' }, { id: 'B', name: 'SQLite' }] },
    { id: 'D-02', title: 'Pager', category: 'Layout', options: [{ id: 'A', name: 'Pages' }, { id: 'B', name: 'Scroll' }] }],
  decisionNames: ['d1', 'd2'], decisionShas: [sha('a'), sha('b')],
  round: { round: 1, state: 'done', key: { planRev: 1 }, seats: [], decisionIds: { d1: 'D-01', d2: 'D-02' },
    manifest: [{ artifact: 'decision/d1', sha256: sha('a') }, { artifact: 'decision/d2', sha256: sha('b') }],
    findings: [{ id: 'F1', seat: 1, severity: 'P1', title: 'D-01 keeps no backup', disposition: { state: 'accept' } }] } };
test('decision actions stay in flow, the canvas excludes the subbar and categories stay quiet', async () => {
  const labels = ['Technical', 'Visual', 'Information Architecture', 'Interaction', 'Other'];
  const decisions = labels.map((category, i) => ({ ...DECIDED.decisions[1], id: 'D-0' + (i + 1), category }));
  const w = await onPlan([{ ...PLAN, decisions }]);
  $(w, '#plan-stage-2').click();
  const style = w.document.createElement('style');
  style.textContent = cssAt(1440);
  w.document.head.append(style);
  const canvas = $(w, '.plan-studio > .subbar + .plan-canvas');
  // A centered parent can move the whole header even when .plan-head itself starts at the left.
  const headerStyle = (sel) => w.getComputedStyle($(w, '.plan-studio ' + sel));
  assert.equal(headerStyle('#plan-question').fontSize, '14.5px', 'the decision question must not grow to page heading size');
  assert.equal(headerStyle('.subbar-inner').justifyContent, 'space-between');
  assert.notEqual(headerStyle('.subbar-nav').justifyContent, 'center');
  assert.equal(headerStyle('.plan-tools').width, '100%');
  assert.equal(w.getComputedStyle(canvas.closest('.panel')).maxWidth, '1328px');
  assert.equal(w.getComputedStyle(canvas).width, '100%');
  assert.equal(w.getComputedStyle(canvas.closest('.panel')).contain, 'none');
  const actions = canvas.querySelector('.plan-dec-actions');
  assert.equal(w.getComputedStyle(actions).display, 'flex');
  assert.ok(['', 'static'].includes(w.getComputedStyle(actions).position), 'quick picks must not cover the decision');
  for (const id of ['plan-customize', 'plan-more', 'plan-dec-prev', 'plan-dec-next', 'plan-send-choices', 'plan-dec-draft']) {
    assert.ok(actions.querySelector('#' + id), id + ' must share the decision action row');
  }
  labels.forEach((label, i) => {
    $(w, '#plan-dec-' + (i + 1)).click();
    const pill = $(w, '.plan-decisions .cat-pill');
    assert.equal(pill.textContent, label);
    assert.equal(w.getComputedStyle(pill).color, 'rgb(74, 82, 98)');
  });
});
test('All Plans keeps phone padding and Decisions highlights the saved column and wraps Clear pick', async () => {
  const choice = { ...DECIDED.decisions[0], recommended: 'B', comparison: [['Storage', 'Directory', 'Database']] };
  const w = await onPlan([{ ...PLAN, decisions: [choice] }]);
  // jsdom has no layout. Apply the media rules at the phone breakpoint to the rendered controls.
  const style = w.document.createElement('style');
  style.textContent = cssAt(550);
  w.document.head.append(style);
  const css = (sel) => w.getComputedStyle($(w, sel));
  $(w, '#plan-back').click();
  // Padding the header like a card indents Saved Plans past the search box on phones.
  assert.equal(css('.plan-resume-row').padding, '10px');
  assert.equal(css('.plan-filters').paddingLeft, '0px');
  // Custom filters lost the shared phone touch target.
  for (const id of ['filter-Active', 'filter-Archived', 'filter-Trash', 'query']) {
    assert.ok(parseFloat(css(`#plan-${id}`).minHeight) >= 44, id);
  }
  $(w, '#plan-stage-2').click();
  assert.ok($(w, '.compare-wrap'));
  const row = w.getComputedStyle($(w, '#plan-clear').parentElement);
  const chosen = css('.cmp-table td');
  assert.equal(chosen.backgroundColor, 'rgb(224, 243, 232)');
  assert.equal(css('.cmp-table td:last-child').backgroundColor, 'rgba(0, 0, 0, 0)');
  assert.equal(css('.badge-rec').backgroundColor, 'rgb(229, 235, 253)');
  assert.equal(chosen.fontWeight, '700');
  assert.deepEqual([row.display, row.flexWrap, row.gap], ['flex', 'wrap', row.getPropertyValue('--sp-2').trim()]);
});

const TALK = { messages: [{ run: 1, role: 'user', text: 'Plan it.' }, { run: 1, role: 'assistant', text: 'Two decisions.', usd: 0.06 },
  { run: 2, role: 'user', text: 'More.' }, { run: 2, role: 'assistant', text: 'Done.', usd: 0.10 }] };

test('long names and four choices keep the active decision, comparison scroll, note and return path on redraw', async () => {
  const options = [
    { id: 'A', name: 'Above the list', summary: 'The active filter stays visible.', cons: 'Uses one row.' },
    { id: 'B', name: 'In a menu', summary: 'Leaves room for more cards.', cons: 'A filter can be easy to miss.' },
    { id: 'C', name: 'Beside the count', summary: 'Shows why the count changed.', cons: 'Wraps on a phone.' },
    { id: 'D', name: 'Below the list', summary: 'Keeps the header short.', cons: 'Needs a scroll.' },
  ];
  const second = { id: 'D2', title: 'Where should the Clear filter button go?', chosen: 'B', options, comparison: [['Tradeoff', ...options.map((o) => o.cons)]] };
  const p = { ...PLAN, name: 'W'.repeat(80), saved: { ...SAVED, decision: true }, decisionNames: ['D1', 'D2'],
    decisions: [{ ...DECIDED.decisions[0], id: 'D1' }, second] };
  const w = await onPlan([p], TALK), style = w.document.createElement('style'), fetch = w.fetch;
  w.document.head.append(style);
  const click = (sel, label) => {
    const b = $(w, sel);
    const target = b.closest('.opt-card') || b;
    assert.equal(target.matches('[role=tab]') ? target.firstChild.textContent : target.textContent.trim(), label);
    b.focus(); b.click();
  };
  const labels = options.map((o) => `Option ${o.id} ${o.name} ${o.summary} Watch out for ${o.cons}`);
  const posts = [];
  w.fetch = (url, opt) => {
    if (!opt || url !== `api/plans/${p.id}/pick`) return fetch(url, opt);
    const { decision, option } = JSON.parse(opt.body);
    posts.push([decision, option]);
    second.chosen = option === 'none' ? null : option;
    p.planRev++;
    return Promise.resolve({ ok: true, text: async () => '' });
  };
  const pick = async (id, label) => {
    click(id, label);
    await settle(); await settle();
  };
  for (const [width, choice] of [[390, 'C'], [660, 'D'], [1280, 'C']]) {
    resizeTo(w, width, 900);
    // jsdom has no layout. Apply the matching media rules and check the grid and wrapping on the rendered controls.
    style.textContent = cssAt(width);
    const css = (sel) => w.getComputedStyle($(w, sel));
    // An unclosed Plan rule nested the rest of the sheet and stripped the Board header of its layout.
    assert.equal(css('.topbar').display, 'flex');
    // Only the selected shell tab is in the tab order. Left must still reach Brief.
    const current = $(w, '#plan-stage-2');
    assert.equal(current.tabIndex, 0);
    assert.equal($(w, '#plan-back').tabIndex, -1);
    current.focus();
    current.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'ArrowLeft', bubbles: true }));
    assert.equal(w.document.activeElement, $(w, '#plan-back'));
    assert.equal($(w, '#plan-back').tabIndex, 0);
    $(w, '#plan-stage-2').click();
    click('#plan-back', '1. Brief & Plans');
    assert.equal(w.document.activeElement.id, 'plan-brief', 'focus returns to the open composer');
    assert.equal($(w, '.plan-title').textContent, p.name);
    assert.equal(css('.plan-title').overflowWrap, 'anywhere');
    assert.equal(css('.plan-list-info').minWidth, '0px');
    assert.ok($(w, '#plan-brief'), 'All Plans includes the new idea composer');
    $(w, '.saved-card .btn-primary').click();
    $(w, '#plan-stage-2').click();
    assert.equal($(w, '.plan-head .plan-title').textContent, p.name);
    assert.equal(css('.plan-head .plan-title').overflowWrap, 'anywhere');
    if (width < 960) {
      assert.equal(css('#plan-back').minHeight, '44px');
      assert.equal(css('#plan-dec-custom').fontSize, '16px');
      assert.equal(css('.qp-btn').minWidth, '44px');
      assert.equal(css('.qp-btn').minHeight, '44px');
    }
    assert.equal(css('.plan-dec-rail').flexWrap, 'nowrap');
    assert.equal(css('.plan-dec-rail').overflowX, 'auto');
    assert.equal(css('#plan-dec-2').whiteSpace, 'nowrap');
    assert.equal(css('.plan-dec-row > span:last-child').textOverflow, 'ellipsis');
    click('#plan-dec-1', '#1 ✓ Store');
    assert.equal($(w, '#plan-question').textContent, 'Store');
    // jsdom has no layout. Place the second pill beyond the right edge of the new rail.
    const rect = w.Element.prototype.getBoundingClientRect;
    w.Element.prototype.getBoundingClientRect = function () {
      if (this.matches('.plan-dec-rail')) return { left: 0, width: 300 };
      if (this.id === 'plan-dec-2') return { left: 320 - this.parentElement.scrollLeft, width: 200 };
      return rect.call(this);
    };
    try { click('#plan-dec-2', `#2 ✓ ${second.title}`); }
    finally { w.Element.prototype.getBoundingClientRect = rect; }
    assert.equal($(w, '.plan-dec-rail').scrollLeft, 270, 'the new rail centers the active decision');
    assert.equal($(w, '#plan-question').textContent, second.title);
    $(w, '.compare-wrap').scrollLeft = 35;
    await pick(`#plan-opt-${choice}`, labels[options.findIndex((o) => o.id === choice)]);
    assert.equal($(w, '.compare-wrap').scrollLeft, 35, 'picking another option keeps the comparison in view');
    assert.deepEqual(Array.from(w.document.querySelectorAll('.opt-card'), (b) => b.textContent.trim()),
      labels.map((label, i) => options[i].id === choice ? label.replace(options[i].name, options[i].name + ' Chosen') : label));
    assert.equal(css('.opt-card').whiteSpace, 'normal');
    assert.equal(css('.plan-studio').overflowWrap, 'anywhere');
  }
  await pick('#plan-opt-C', labels[2].replace(options[2].name, options[2].name + ' Chosen'));
  const comparison = () => $(w, '.compare-wrap');
  assert.match(comparison().textContent, /Wraps on a phone\./);
  comparison().scrollLeft = 35;
  click('#plan-customize', 'Customize ▾');
  const note = $(w, '#plan-dec-custom');
  note.focus(); note.value = 'Keep it visible.'; note.setSelectionRange(2, 6);
  note.dispatchEvent(new w.Event('input', { bubbles: true }));
  advance(w, 30000); await settle(); await settle();
  assert.equal(comparison().querySelector('td.chosen-cell').textContent, options[2].cons);
  assert.equal(comparison().scrollLeft, 35);
  const kept = w.document.activeElement;
  assert.deepEqual([kept.id, kept.value, kept.selectionStart, kept.selectionEnd], ['plan-dec-custom', 'Keep it visible.', 2, 6]);
  click('#plan-send-choices', 'Send choices Paid run');
  assert.match($(w, 'dialog.plan-confirm').textContent, /Option C, changed: Keep it visible/);
  click('#plan-cancel', 'Cancel');
  assert.equal(w.document.activeElement.id, 'plan-send-choices');
  click('#plan-document', '3. Draft & Review');
  assert.ok($(w, '#plan-document-view'));
  $(w, '#plan-stage-2').click();
  await pick('#plan-clear', 'Clear pick');
  assert.equal($(w, '.opt-card button[aria-pressed="true"]'), null);
  assert.deepEqual(posts, [['D2', 'C'], ['D2', 'D'], ['D2', 'C'], ['D2', 'none']]);
});

test('a saved pick in revisit does not block sending its change with the other picks', async () => {
  const [first, second] = DECIDED.decisions;
  const w = await onPlan([{ ...DECIDED, saved: { ...DECIDED.saved, decision: true }, decisions: [first, { ...second, chosen: 'B' }] }], TALK);
  $(w, '#plan-stage-2').click();
  assert.match($(w, '#plan-dec-1').textContent, /revisit/);
  const note = $(w, '#plan-dec-custom');
  note.value = 'keep a backup';
  note.dispatchEvent(new w.Event('input', { bubbles: true }));
  $(w, '#plan-send-choices').click();
  assert.match($(w, '#plan-bar').textContent, /D-01 \(Store\): Option A, changed: keep a backup\s+D-02 \(Pager\): Option B/);
});

test('a live list refresh must not move focus from Planner to an armed paid action', async () => {
  const w = await onPlan([DECIDED, { ...RUNNING, id: OLDER.id }], TALK);
  $(w, '#plan-more').click();
  const field = '#plan-planner-model';
  $(w, field).focus();
  const before = reads(w);
  advance(w, 2000);
  await settle(); await settle();
  assert.equal(reads(w), before + 1);
  assert.ok($(w, '#plan-confirm'));
  assert.equal(w.document.activeElement, $(w, field));
});

test('Duplicate dismissals send nothing and duplicating a filed plan opens Decisions and sends picks only to the copy', async () => {
  const title = 'Remember queue filters', id = OLDER.id;
  const d2 = { id: 'D2', title: 'Where should Clear filter go?', recommended: 'A', chosen: 'A',
    options: [{ id: 'A', name: 'Above the list', summary: 'The active filter stays visible.', cons: 'Uses one row.' },
      { id: 'B', name: 'In a menu' }] };
  const p = { ...PLAN, name: title, title: 'Original brief', planRev: 34, saved: { ...SAVED, filed: true, decision: true },
    filing: { state: 'done', issues: [{ number: 42 }] }, decisions: [{ ...RUNNING.decisions[0], chosen: 'A' }, d2], decisionNames: ['d1', 'd2'] };
  const w = await onPlan([p]), fetch = w.fetch, posts = [];
  w.fetch = (url, opt) => {
    if (opt?.method !== 'POST' || !url.startsWith('api/plans/')) return fetch(url, opt);
    const body = JSON.parse(opt.body);
    posts.push([url, body]);
    if (url.endsWith('/copy')) {
      w.listNow = [p, { ...OLDER, name: body.name, spent: 0, decisions: p.decisions, decisionNames: p.decisionNames }];
    } else if (url === `api/plans/${id}/pick`) {
      w.listNow[1] = { ...w.listNow[1], planRev: 2, decisions: [p.decisions[0], { ...d2, chosen: body.option }] };
    }
    return Promise.resolve({ ok: true, status: 200, text: async () => id });
  };
  const duplicate = () => $(w, `#plan-copy-${p.id}`).click();
  for (const action of ['close', 'cancel']) {
    duplicate();
    assert.equal($(w, 'dialog[open] strong').textContent, title);
    assert.equal($(w, 'dialog[open] input').value, title + ' (Copy)');
    assert.match($(w, 'dialog[open]').textContent, /Drafts, reviews and issues stay here/);
    $(w, `#plan-${action}`).click();
    assert.equal(w.document.querySelector('dialog[open]'), null);
  }
  assert.deepEqual(posts, []);
  duplicate();
  assert.equal($(w, '#plan-save-name').textContent, 'Duplicate');
  $(w, '#plan-save-name').click();
  await settle(); await settle();
  assert.equal($(w, '.plan-head .plan-title').textContent, title + ' (Copy)');
  assert.equal($(w, '#plan-stage-2').getAttribute('aria-current'), 'step');
  assert.match($(w, '#plan-dec-2').textContent, /✓ Where should Clear filter go/);
  $(w, '#plan-dec-2').click();
  assert.match($(w, '.plan-dec-main').textContent, /Where should Clear filter go/);
  assert.match($(w, '#plan-opt-A').closest('.opt-card').textContent, /Above the list.*Recommended.*The active filter stays visible.*Uses one row/);
  $(w, '#plan-opt-A').click();
  await settle(); await settle();
  assert.equal($(w, '#plan-opt-A').getAttribute('aria-pressed'), 'true');
  $(w, '#plan-opt-B').click();
  await settle(); await settle();
  assert.equal($(w, '#plan-opt-B').getAttribute('aria-pressed'), 'true');
  assert.deepEqual(posts.map(([url, b]) => [url, b.rev, b.name || b.decision, b.option]), [
    [`api/plans/${p.id}/copy`, 34, title + ' (Copy)', undefined], [`api/plans/${id}/pick`, 1, 'd2', 'B']]);
});

// A refused rename could lose the typed name before the user can retry.
test('Rename dismissals send nothing, refusal keeps input and saved names reopen the original ID', async () => {
  const p = { ...PLAN, title: 'Remember queue filters' }, w = await onPlan([p, OLDER]);
  const fetch = w.fetch, posts = [], rename = () => $(w, `#plan-rename-${p.id}`).click();
  w.fetch = (url, opt) => {
    if (opt?.method !== 'POST' || !url.startsWith('api/plans/')) return fetch(url, opt);
    const body = JSON.parse(opt.body);
    posts.push([url, body]);
    if (posts.length === 1) return Promise.resolve({ ok: false, status: 409, text: async () => 'Refused' });
    w.listNow = [{ ...p, name: body.name, planRev: body.rev + 1 }, OLDER];
    return Promise.resolve({ ok: true, status: 200 });
  };
  rename();
  assert.equal($(w, 'dialog input').value, p.title);
  $(w, '#plan-close').click();
  rename();
  $(w, '#plan-cancel').click();
  assert.equal(w.document.querySelector('dialog'), null);
  assert.deepEqual(posts, []);
  rename();
  const save = async (name) => {
    $(w, 'dialog input').value = name;
    $(w, '#plan-save-name').click();
    await settle(); await settle();
  };
  const long = '🐈'.repeat(80);
  await save(long);
  assert.equal($(w, 'dialog input').value, long);
  assert.match($(w, 'dialog [role=alert]').textContent, /Refused/);
  await save(long);
  const title = () => $(w, '.plan-head .plan-title');
  assert.equal(title().textContent, long);
  rename();
  assert.equal($(w, 'dialog input').value, long);
  await save('Queue filters');
  assert.equal(title().textContent, 'Queue filters');
  assert.deepEqual(posts.map(([url, b]) => [url, b.rev, b.name]), [long, long, 'Queue filters'].map((name, i) =>
    [`api/plans/${p.id}/rename`, i === 2 ? 2 : 1, name]));
  $(w, '#plan-back').click();
  $(w, `#plan-resume-${p.id}`).click();
  assert.equal($(w, '.plan-head .plan-title').textContent, 'Queue filters');
  assert.ok($(w, `#plan-rename-${p.id}`));
});

test('Delete dismissals never write and Restore reopens the same plan with its original cost', async () => {
  const p = { ...PLAN, title: 'Queue filters for the old layout', spent: 0.32 }, w = await onPlan([p]);
  const fetch = w.fetch, posts = [], click = (id) => $(w, '#' + id).click();
  w.fetch = (url, opt) => {
    if (opt?.method !== 'POST' || !url.startsWith('api/plans/')) return fetch(url, opt);
    const body = JSON.parse(opt.body);
    posts.push([url, body.rev]);
    w.listNow = [{ ...p, planRev: body.rev + 1, deletedAt: url.endsWith('/delete') ? p.updated : null }];
    return Promise.resolve({ ok: true, status: 200 });
  };
  for (const dismiss of ['plan-cancel', 'plan-close']) {
    click('plan-header-more');
    click('plan-delete-' + p.id);
    const dialog = $(w, 'dialog');
    assert.equal(w.document.getElementById(dialog.getAttribute('aria-labelledby')).textContent, 'Delete plan',
      'the dialog must announce the action instead of the More menu');
    click(dismiss);
    assert.equal(w.document.querySelector('dialog'), null);
    assert.equal(w.document.activeElement.id, 'plan-header-more');
  }
  assert.deepEqual(posts, []);
  w.listNow = [{ ...p, planRev: 8 }];
  advance(w, 30000); await settle(); await settle();
  click('plan-delete-' + p.id);
  assert.match($(w, 'dialog').textContent, /revision 8.*No automatic purge/);
  assert.equal($(w, '#plan-confirm-trash').textContent, 'Move to Trash');
  click('plan-confirm-trash'); await settle(); await settle();
  assert.match(w.plansAsks.at(-1), /&includeTrash=1/);
  assert.match($(w, '.plan-trash-status').textContent, /Moved to Trash/);
  assert.ok($(w, 'section.new-plan #plan-brief'), 'moving the last plan to Trash must reveal the composer');
  assert.equal(w.document.querySelector('.plan-resume-row'), null);
  click('plan-filter-Trash');
  assert.equal($(w, '.plan-resume-row .plan-title').textContent, p.title);
  click('plan-restore-' + p.id);
  await settle(); await settle();
  assert.deepEqual(posts, [[`api/plans/${p.id}/delete`, 8], [`api/plans/${p.id}/restore`, 9]]);
  assert.equal($(w, '.plan-trash-status'), null, 'Restore still says to restore the plan');
  assert.equal($(w, '.plan-list-status h2').textContent, 'Trash is empty');
  click('plan-filter-Active');
  click('plan-resume-' + p.id);
  assert.match($(w, '.plan-tools').textContent, /\$0\.32/);
  assert.equal($(w, '.plan-head .plan-title').textContent, p.title);
});

// A successful write left stale counts and the old revision on the next action, including Undo.
test('Saved Plans rereads after each lifecycle POST and Undo uses the changed revision for five seconds', async () => {
  const p = { ...PLAN, title: 'Digest', description: 'Alerts', issueNum: 12 };
  const w = await onPlan([p, OLDER, { ...RUNNING, id: 'cccccccccccc' },
    { ...PLAN, id: 'aaaaaaaaaaaa', archivedAt: PLAN.updated }, { ...PLAN, id: 'bbbbbbbbbbbb', deletedAt: PLAN.updated }]);
  $(w, '#plan-back').click();
  const fetch = w.fetch, posts = [];
  w.fetch = (url, opt) => {
    if (opt?.method !== 'POST' || !url.startsWith('api/plans/')) return fetch(url, opt);
    posts.push([opt.method, url, JSON.parse(opt.body)]);
    return Promise.resolve({ ok: true, status: 200, text: async () => 'dddddddddddd' });
  };
  const click = (label, root = '.plan-resume') => {
    const buttons = $(w, root).querySelectorAll('button');
    const b = [...buttons].find((el) => el.textContent === label);
    assert.ok(b && !b.disabled, label);
    b.click();
  };
  const card = `.saved-card:has(#plan-title-${p.id})`;
  click('Archived (1)');
  assert.ok($(w, '#plan-unarchive-aaaaaaaaaaaa'));
  click('Trash (1)');
  assert.ok($(w, '#plan-purge-bbbbbbbbbbbb'));
  click('Active (3)');
  assert.equal($(w, card + ' .issue-pill').textContent, 'Refining #12');
  assert.ok($(w, '#plan-archive-cccccccccccc').disabled);
  click('Rename', card);
  assert.equal($(w, '.edit-form input').value, p.title);
  assert.equal($(w, '.edit-form textarea').value, 'Alerts');
  // A background refresh must not silently apply the open edit to a newer revision.
  w.listNow = [{ ...p, planRev: 2 }, ...w.listNow.slice(1)];
  advance(w, 2000); await settle(); await settle();
  assert.ok($(w, `#plan-save-${p.id}`).disabled);
  click('Cancel');
  assert.equal($(w, '.edit-form'), null);
  click('Rename', card);
  const fields = { name: 'Release', description: 'Send alerts' };
  for (const [key, value] of Object.entries(fields)) {
    const field = $(w, `#plan-${key}-${p.id}`);
    field.value = value;
    field.dispatchEvent(new w.Event('input'));
  }
  assert.deepEqual(posts, []);
  let current = w.listNow[0];
  const write = async (label, act, changes, body = {}) => {
    const before = reads(w), rev = current.planRev;
    if (act === 'copy') w.listNow = [...w.listNow, { ...current, id: 'dddddddddddd', name: body.name }];
    else {
      current = { ...current, ...changes, planRev: rev + 1 };
      w.listNow = w.listNow.filter((x) => x.id !== p.id);
      if (act !== 'purge') w.listNow.push(current);
    }
    click(label, label === 'Undo' ? '.toast-stack' : label === 'Save changes' ? '.edit-form'
      : act === 'purge' ? 'dialog' : card);
    await settle(); await settle();
    assert.deepEqual(posts.splice(0), [['POST', `api/plans/${p.id}/${act}`, { repo: 'sample', rev, ...body }]], label);
    assert.equal(reads(w), before + 1, label);
    assert.match(w.plansAsks.at(-1), /includeTrash=1/);
  };
  await write('Save changes', 'rename', fields, fields);
  assert.equal($(w, card + ' p').textContent, fields.description);
  await write('Duplicate', 'copy', {}, { name: 'Release (Copy)' });
  assert.equal($(w, '#plan-title-dddddddddddd').textContent, 'Release (Copy)');
  await write('Archive', 'archive', { archivedAt: p.updated });
  await write('Undo', 'unarchive', { archivedAt: null });
  await write('Archive', 'archive', { archivedAt: p.updated });
  advance(w, 4999);
  assert.ok($(w, '.toast-stack button'));
  advance(w, 1);
  assert.equal($(w, '.toast-stack button'), null);
  click('Archived (2)');
  await write('Unarchive', 'unarchive', { archivedAt: null });
  click('Active (4)');
  await write('Delete', 'delete', { deletedAt: p.updated });
  await write('Undo', 'restore', { deletedAt: null });
  await write('Delete', 'delete', { deletedAt: p.updated });
  click('Trash (2)');
  await write('Restore', 'restore', { deletedAt: null });
  click('Active (4)');
  await write('Delete', 'delete', { deletedAt: p.updated });
  click('Trash (2)');
  // Opening or dismissing Delete Forever must never send a request.
  const before = reads(w);
  for (const dismiss of ['Cancel', 'Escape']) {
    click('Delete forever', card);
    const dialog = $(w, 'dialog');
    assert.equal(dialog.querySelector('strong').textContent, fields.name);
    assert.match(dialog.textContent, /saved drafts and its screenshots will be permanently deleted/);
    assert.equal(w.document.activeElement, dialog.querySelector('#plan-cancel'));
    if (dismiss === 'Cancel') click('Cancel', 'dialog');
    else dialog.dispatchEvent(new w.Event('cancel', { cancelable: true }));
    await settle();
    assert.equal($(w, 'dialog'), null, dismiss);
    assert.deepEqual(posts, [], dismiss);
    assert.equal(reads(w), before, dismiss);
  }
  click('Delete forever', card);
  await write('Delete forever', 'purge', {});
  assert.equal($(w, `#plan-restore-${p.id}`), null);
  click('Active (3)');
  click('Open →', '.saved-card:has(#plan-title-dddddddddddd)');
  assert.equal($(w, '#plan-stage-2').getAttribute('aria-current'), 'step');
  assert.equal($(w, '.plan-head .plan-title').textContent, 'Release (Copy)');
});


test('Saved plans sorts independently of feed order, preserves ID input and clears a zero-match search', async () => {
  const w = await onPlan([{ ...OLDER, title: 'Alpha', updated: '2026-12-09T00:00:00Z' }, { ...PLAN, title: 'Zulu' },
    { ...PLAN, id: '111111111111', title: 'Beta', created: PLAN.updated, updated: PLAN.created },
    { ...PLAN, id: '222222222222', title: 'Hidden', deletedAt: PLAN.updated }]);
  $(w, '#plan-back').click();
  const titles = () => Array.from(w.document.querySelectorAll('.plan-title'), (b) => b.textContent);
  const change = (selector, value, event) => {
    const field = $(w, selector);
    field.value = value;
    field.dispatchEvent(new w.Event(event, { bubbles: true }));
  };
  assert.deepEqual(titles(), ['Alpha', 'Zulu', 'Beta']);
  const id = ' ' + PLAN.id.toUpperCase() + ' ';
  change('#plan-query', id, 'input');
  assert.equal($(w, '#plan-query').value, id);
  assert.deepEqual(titles(), ['Zulu']);
  change('#plan-query', 'alp', 'input');
  assert.deepEqual(titles(), ['Alpha']);
  $(w, '#plan-filter-Archived').click();
  assert.equal($(w, '.plan-list-status h2').textContent, 'No matching plans');
  assert.equal($(w, '#plan-clear').textContent, 'Clear search');
  $(w, '#plan-clear').click();
  assert.equal($(w, '#plan-query').value, '');
  assert.equal($(w, '.plan-list-status h2').textContent, 'No archived plans');
  assert.equal($(w, '#plan-clear'), null);
  $(w, '#plan-filter-Active').click();
  assert.deepEqual(titles(), ['Alpha', 'Zulu', 'Beta']);
});

// Bug it catches: stage 2 drew no category chip and a rail row of the title, marked an accepted finding's decision
// still decided (no "!" or "revisit"), showed More options with no cost.
test('stage 2 shows the category chip, revisit and open rows, the cost of More options', async () => {
  const w = await onPlan([DECIDED], TALK);
  $(w, '#plan-stage-2').click(); await settle();
  const sec = $(w, '.plan-decisions'), rows = Array.from(sec.querySelectorAll('.plan-dec-rail button'), (li) => li.textContent);
  assert.deepEqual(Array.from(sec.querySelectorAll('.cat-pill'), (c) => c.textContent), ['Data'], 'D-01 in view: its category as a chip');
  assert.deepEqual(rows, ['#1 ! revisit Store', '#2 Pager']);
  assert.equal($(w, '#plan-more').title, 'Generate 4 more options with the planner (paid run, ~$0.08)', 'the mean of runs of 0.06 and 0.10');
  $(w, '#plan-dec-2').click();
  assert.deepEqual(Array.from($(w, '.plan-decisions').querySelectorAll('.cat-pill'), (c) => c.textContent), ['Layout']);
  $(w, '#plan-more').click();
  assert.match($(w, '#plan-bar').textContent, /Confirm \(plan 0123456789ab at revision 1\):Ask the planner for 4 more visual options of D-02/);
  $(w, '#plan-cancel').click();
});

// Bug it catches (#3550 E4 & E2): scoped Rules SSE events dropped another project's Rules while Plan's picker still
// showed it (clearing armed confirmations and showing "Reading plans…"), and once Plan moved off that project, later
// updates must not keep fetching GET /part?tab=rules in the background.
test('Plan picker keeps other project workspace and armed confirmation across scoped Rules updates and stops fetching after moving off', async () => {
  const mkSnap = (rev, studioRev, tag) => {
    const d = full();
    d.panels.rules.data = { ...d.panels.rules.data, repo: 'Workshop', repos: ['Workshop', 'Studio'], others: {}, tag };
    d.panels.board.data = { ...d.panels.board.data, repo: 'Workshop', repos: ['Workshop', 'Studio'], others: {} };
    return {
      ...d,
      revsRun: 'run-a',
      revs: { ...Object.fromEntries(Object.keys(d.panels).map((k) => [k, 1])), rules: rev },
      partRevs: { rules: { Workshop: 1, Studio: studioRev }, board: { Workshop: 1, Studio: 1 }, declined: { heals: 1 } },
    };
  };
  let studioRules = { ...full().panels.rules.data, repo: 'Studio', customTag: 's1' };
  let releaseRefresh = null;
  let rulesCalls = 0;
  const w = v2({ query: '?tab=plan&project=Workshop&repo=Workshop', feed: true });
  w.plansReply = (url) => (url.includes('repo=Studio') ? reply([DECIDED])() : reply([])());
  w.partBody = (url) => (url === 'part?repo=Studio&tab=rules' ? { panels: { rules: { error: null, data: studioRules } } } : null);
  const baseFetch = w.fetch;
  w.fetch = (url, opt) => {
    if (url.includes('/talk')) return Promise.resolve(reply(TALK)());
    if (url === 'part?repo=Studio&tab=rules') {
      rulesCalls += 1;
      if (rulesCalls === 2) return new Promise((r) => { releaseRefresh = () => r(baseFetch(url, opt)); });
    }
    return baseFetch(url, opt);
  };
  w.sources[0].readyState = 1; w.sources[0].emit('open'); liveSnap(w, mkSnap(1, 1, 'w1'));
  await settle(); await settle();
  frames(w);

  // Pick Studio in Plan's local picker, open its saved plan, and arm a confirmation in stage 2.
  const scope = $(w, '#plan-scope');
  scope.value = 'Studio';
  scope.dispatchEvent(new w.Event('change', { bubbles: true }));
  await settle(); await settle();
  frames(w);
  assert.ok(panel(w, 'plan').querySelector('[data-repo="Studio"]'), 'Plan workspace mounted for Studio');
  $(w, `#plan-resume-${DECIDED.id}`).click();
  $(w, '#plan-stage-2').click();
  await settle();
  $(w, '#plan-dec-2').click();
  $(w, '#plan-more').click();
  assert.match($(w, '#plan-bar').textContent, /Confirm/, 'confirmation is armed before Rules update');

  // Scoped Rules event bumps Studio partRev: workspace and armed confirmation must survive while refreshing.
  w.partAsks = [];
  studioRules = { ...studioRules, customTag: 's2' };
  const s2 = mkSnap(2, 2, 'w1');
  w.sources[0].emit('panel', { id: 'rules', rev: 2, partRevs: { Workshop: 1, Studio: 2 }, part: s2.panels.rules, updatedAt: s2.updatedAt });
  frames(w);
  assert.ok(!panel(w, 'plan').textContent.includes('Reading plans'), 'Plan does not fall back to "Reading plans…"');
  assert.match($(w, '#plan-bar').textContent, /Confirm/, 'armed confirmation survives scoped Rules refresh');
  assert.ok(releaseRefresh, 'background GET /part?repo=Studio&tab=rules started');
  releaseRefresh();
  await settle(); await settle();
  assert.equal(coreOf(w).last.panels.rules.data.others.Studio.customTag, 's2', 'Studio Rules updated in place');

  // Move Plan picker back to Workshop: a later Studio Rules bump sends zero background fetch.
  $(w, '#plan-back').click();
  const scope2 = $(w, '#plan-scope');
  scope2.value = 'Workshop';
  scope2.dispatchEvent(new w.Event('change', { bubbles: true }));
  await settle();
  w.partAsks = [];
  const s3 = mkSnap(3, 3, 'w1');
  w.sources[0].emit('panel', { id: 'rules', rev: 3, partRevs: { Workshop: 1, Studio: 3 }, part: s3.panels.rules, updatedAt: s3.updatedAt });
  await settle();
  assert.deepEqual((w.partAsks || []).filter((u) => u.includes('tab=rules')), [], 'Plan off Studio sends zero background Rules fetch');
});

// Self-heals entry he9eee5de95d5. Bug it catches: after a lost copy reply (504 timeout), Duplicate was re-enabled at
// once without rereading the list, so a second click sent plan copy with the unchanged source planRev and made a
// second copy. Both the Duplicate dialog and Duplicate on Saved plans must refresh the list first, and Duplicate must stay
// disabled while Cancel/Escape still closes the dialog.
test('Lost copy reply refreshes the plan list before offering actions and keeps Duplicate disabled', async () => {
  const p = { ...PLAN, name: 'Keep one copy', planRev: 5 };
  const w = await onPlan([p]);
  const fetch = w.fetch, events = [];
  w.fetch = (url, opt) => {
    if (url.startsWith('api/plans?') && (!opt || !opt.method || opt.method === 'GET')) {
      events.push('reread');
      return fetch(url, opt);
    }
    if (opt && url === `api/plans/${p.id}/copy`) {
      events.push('copy');
      w.listNow = [p, { ...OLDER, name: 'Keep one copy (Copy)' }];
      return Promise.resolve({ ok: false, status: 504, text: async () => 'host did not answer in 30 s; the plan may or may not have changed' });
    }
    return fetch(url, opt);
  };
  $(w, `#plan-copy-${p.id}`).click();
  $(w, '#plan-save-name').click();
  await settle(); await settle();
  assert.deepEqual(events, ['copy', 'reread'], 'Duplicate 504 must reread the list before settling');
  assert.equal($(w, '#plan-save-name').disabled, true, 'Duplicate stays disabled after a lost copy reply');
  assert.equal($(w, 'dialog input').disabled, true, 'name input stays disabled after a lost copy reply');
  assert.equal($(w, '#plan-cancel').disabled, false, 'Cancel is enabled after reread finishes');
  assert.match($(w, 'dialog [role=status]').textContent, /may or may not have changed.*Check Saved plans/i);
  $(w, '#plan-save-name').click();
  await settle();
  assert.deepEqual(events, ['copy', 'reread'], 'clicking disabled Duplicate sends no second copy');
  // Escape (cancel event) still closes the dialog even though Save stays disabled.
  $(w, 'dialog').dispatchEvent(new w.Event('cancel', { cancelable: true }));
  assert.equal(w.document.querySelector('dialog'), null, 'Escape closes the dialog after a lost copy reply');
  // Duplicate from Saved plans list also rereads before clearing busy.
  $(w, '#plan-back').click();
  events.length = 0;
  $(w, `#plan-copy-${p.id}`).click();
  await settle(); await settle();
  assert.deepEqual(events, ['copy', 'reread'], 'Duplicate 504 on Saved plans must reread the list');
  // E4: with the card button visible, ACT_FEEDBACK shows the lost-reply message inline instead of a duplicate toast.
  assert.match($(w, `#plan-copy-${p.id}`).parentElement.querySelector('[role="status"]').textContent, /Check Saved plans/i);
  assert.equal($(w, '.toast-stack').textContent, '', 'no duplicate toast while the Duplicate button is visible');
});

// Bug it catches (#3598): clicking the last decision's dock button launched an unconfirmed paid POST /draft without
// seat or budget confirmation, ignored dr.reseat[plan.id] on draft and re-draft, and silently dropped unsent custom
// decision notes.
test('final decision Draft Plan confirms with reseated seat, budget and unsent note warning before posting', async () => {
  const decisions = [
    { id: 'D-01', title: 'Store', chosen: 'A', options: [{ id: 'A', name: 'Files' }, { id: 'B', name: 'SQLite' }] },
    { id: 'D-02', title: 'Layout', chosen: 'B', options: [{ id: 'A', name: 'Tabs' }, { id: 'B', name: 'Stack' }] },
  ];
  const base = { ...PLAN, planRev: 3, batch: null, decisions, decisionNames: ['d1', 'd2'],
    saved: { ...SAVED, decision: true } };
  const w = await onPlan([base]);
  const posts = [], fetch = w.fetch;
  w.logReply = { events: [{ run: 2, kind: 'end', state: 'done' }], cursor: 1 };
  w.fetch = (url, opt) => {
    if (opt?.method !== 'POST' || !/^api\/plans\//.test(url)) return fetch(url, opt);
    posts.push({ url, body: JSON.parse(opt.body) });
    return Promise.resolve({ ok: true, status: 202, text: async () => `{"plan":"${base.id}","run":2,"runId":"${base.id}.2"}` });
  };
  $(w, '#plan-dec-2').click();
  assert.equal($(w, '#plan-dec-next').textContent, 'Draft plan → Paid run');
  // Type an unsent custom note on D-02 and reseat the planner effort to medium.
  const note = $(w, '#plan-dec-custom');
  note.value = 'Keep cards compact';
  note.dispatchEvent(new w.Event('input', { bubbles: true }));
  const effort = $(w, '#plan-planner-effort');
  effort.value = 'medium';
  effort.dispatchEvent(new w.Event('change', { bubbles: true }));
  $(w, '#plan-dec-next').click();
  await settle();
  assert.deepEqual(posts, [], 'clicking Draft plan on the last decision never posts without confirmation');
  const dialog = $(w, 'dialog.plan-confirm');
  assert.ok(dialog, 'confirmation dialog opens on the Plan tab');
  assert.match(dialog.textContent, /claude · claude-opus-5-5 · medium/, 'confirmation shows the reseated seat');
  assert.match(dialog.textContent, /\$0\.12 spent of \$5\.00/, 'confirmation shows plan budget context');
  assert.match(dialog.textContent, /unsent note on D-02/, 'confirmation warns before dropping unsent customization');
  $(w, '#plan-confirm').click();
  await settle(); await settle();
  assert.deepEqual(posts, [{ url: `api/plans/${base.id}/draft`,
    body: { repo: 'sample', rev: 3, seat: { cli: 'claude', model: 'claude-opus-5-5', effort: 'medium' } } }]);

  // Re-draft after a batch exists also forwards a changed Planner seat.
  posts.length = 0;
  w.listNow = [{ ...base, planRev: 4, batchFresh: true, batch: [{ at: 1, title: 'T1', body: 'B1', ui: false,
    mockupLines: null, mockupRanges: null, batchMockup: null, seen: 'none', section: null, approved: false, benefit: 'ok' }] }];
  advance(w, 30000); await settle(); await settle();
  const effort2 = $(w, '#plan-planner-effort');
  effort2.value = 'low';
  effort2.dispatchEvent(new w.Event('change', { bubbles: true }));
  $(w, '#plan-rv-draft').click();
  assert.deepEqual(posts, [], 're-draft waits for confirmation');
  $(w, '#plan-confirm').click();
  await settle(); await settle();
  assert.deepEqual(posts, [{ url: `api/plans/${base.id}/draft`,
    body: { repo: 'sample', rev: 4, seat: { cli: 'claude', model: 'claude-opus-5-5', effort: 'low' } } }]);

  // Sending a custom note through Apply clears the unsent-note warning on a later draft.
  posts.length = 0;
  $(w, '#plan-stage-2').click();
  $(w, '#plan-dec-2').click();
  assert.equal($(w, '#plan-dec-next').textContent, 'View plan →', 'already-drafted plan shows View plan navigation');
  $(w, '#plan-apply').click();
  $(w, '#plan-confirm').click();
  await settle(); await settle();
  assert.equal($(w, '#plan-dec-custom').value, '', 'confirmed Apply clears the sent note');
  $(w, '#plan-dec-next').click();
  await settle();
  assert.equal($(w, 'dialog.plan-confirm'), null, 'View plan on an already-drafted plan navigates without arming');
  advance(w, 2500);
  await settle();
  $(w, '#plan-rv-draft').click();
  assert.doesNotMatch($(w, 'dialog.plan-confirm').textContent, /unsent note/i, 'sent note no longer warns');
  $(w, '#plan-cancel').click();

  // Invalid reseat surfaces the validation error in the bar without opening confirmation or posting.
  posts.length = 0;
  const model = $(w, '#plan-planner-model');
  model.value = '';
  model.dispatchEvent(new w.Event('change', { bubbles: true }));
  $(w, '#plan-rv-draft').click();
  assert.equal($(w, 'dialog.plan-confirm'), null, 'invalid reseat does not arm draft');
  assert.deepEqual(posts, [], 'invalid reseat sends no draft request');
  assert.match($(w, '#plan-bar').textContent, /Pick the Planner's CLI and model/);
});

// Bug it catches (#3598): picking options or typing notes on a brand-new plan with no draft and no review round
// unconditionally set st.stale = true and displayed "Review stale. Update the draft and review it again.".
test('picking options on a brand-new plan never shows Review stale, while prior draft and review show distinct chips', async () => {
  const decisions = [
    { id: 'D-01', title: 'Store', options: [{ id: 'A', name: 'Files' }, { id: 'B', name: 'SQLite' }] },
  ];
  const freshPlan = { ...PLAN, planRev: 1, batch: null, round: null, decisions, decisionNames: ['d1'] };
  const w = await onPlan([freshPlan]);
  const fetch = w.fetch;
  w.fetch = (url, opt) => {
    if (opt && url === `api/plans/${freshPlan.id}/pick`) {
      const body = JSON.parse(opt.body);
      w.listNow = [{ ...w.listNow[0], planRev: w.listNow[0].planRev + 1,
        decisions: [{ ...decisions[0], chosen: body.option }] }];
      return Promise.resolve({ ok: true, status: 200, text: async () => 'ok' });
    }
    return fetch(url, opt);
  };
  $(w, '#plan-opt-A').click();
  await settle(); await settle();
  const note = $(w, '#plan-dec-custom');
  note.value = 'Prefer local files';
  note.dispatchEvent(new w.Event('input', { bubbles: true }));
  assert.doesNotMatch($(w, '.plan-decisions').textContent, /Review stale|Draft stale/, 'brand-new plan shows no stale badge');

  // With a prior draft (no review round), changing a pick shows the draft-stale chip, not Review stale.
  w.listNow = [{ ...w.listNow[0], batch: [{ at: 1, title: 'T1', body: 'B1', ui: false, mockupLines: null,
    mockupRanges: null, batchMockup: null, seen: 'none', section: null, approved: false, benefit: 'ok' }] }];
  advance(w, 30000); await settle(); await settle();
  assert.doesNotMatch($(w, '.plan-decisions').textContent, /Review stale|Draft stale/, 'earlier picks on new plan did not poison stale state');
  $(w, '#plan-opt-B').click();
  await settle(); await settle();
  assert.match($(w, '.plan-decisions').textContent, /Draft stale\. Update the draft on the Plan tab\./);
  assert.doesNotMatch($(w, '.plan-decisions').textContent, /Review stale/);

  // With a completed review round, changing a pick shows the review-stale chip.
  w.listNow = [{ ...w.listNow[0], round: { round: 1, state: 'done', key: { planRev: 2 }, seats: [], findings: [] } }];
  advance(w, 30000); await settle(); await settle();
  $(w, '#plan-opt-A').click();
  await settle(); await settle();
  assert.match($(w, '.plan-decisions').textContent, /Review stale\. Update the draft and review it again\./);
});

// Bug it catches (#3600): an idle 30-second poll rebuilt .plan-studio and called replaceChildren(), snapping closed
// open <select> menus, clearing text selections, dropping focus, and reloading .opt-preview iframes.
test('idle 30-second poll preserves .plan-studio, open select, text selection, and preview iframe identity', async () => {
  const visualHtml = '<style>.box{color:red}</style><button class="box">Pick</button><svg viewBox="0 0 10 10"><circle r="4"/></svg>';
  const p = {
    ...PLAN,
    decisions: [{ id: 'D-01', title: 'Store', options: [{ id: 'A', name: 'Files', visualHtml }, { id: 'B', name: 'SQLite' }] }],
    decisionNames: ['d1'],
  };
  const w = await onPlan([p]);
  const studio = $(w, '.plan-studio');
  const select = $(w, '#plan-planner-model');
  const frame = $(w, '#plan-opt-A').closest('.opt-card').querySelector('.opt-preview iframe');
  assert.ok(frame, 'preview iframe mounted');
  select.focus();
  const range = w.document.createRange();
  const titleNode = $(w, '.plan-head .plan-title');
  range.selectNodeContents(titleNode);
  const sel = w.getSelection();
  sel.removeAllRanges();
  sel.addRange(range);
  const beforeReads = reads(w);

  advance(w, 30000);
  await settle(); await settle();
  assert.equal(reads(w), beforeReads + 1, '30-second idle poll ran');
  assert.equal($(w, '.plan-studio'), studio, 'unchanged idle poll does not replace .plan-studio');
  assert.equal($(w, '#plan-planner-model'), select, 'select menu node stays mounted');
  assert.equal(w.document.activeElement, select, 'select keeps focus across idle poll');
  assert.equal(w.getSelection().toString(), titleNode.textContent, 'text selection survives idle poll');
  const frameAfter = $(w, '#plan-opt-A').closest('.opt-card').querySelector('.opt-preview iframe');
  assert.equal(frameAfter, frame, 'preview iframe node stays mounted');
  assert.equal(frameAfter.getAttribute('sandbox'), '');
  assert.equal(frameAfter.getAttribute('inert'), '');
  assert.ok(frameAfter.srcdoc.startsWith(`<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:; base-uri 'none'">`));
  assert.ok(frameAfter.srcdoc.endsWith(visualHtml), 'visualHtml remains untouched');
});

// Bug it catches (#3600): a 2-second poll while running replaced .plan-studio on every tick (breaking <select> menus
// and reloading preview iframes), structural redraws on Decisions recreated unchanged preview iframes, and
// restoreFocus dropped focus on controls without an id.
test('live 2-second poll patches banner and spend in place, structural redraw reuses unchanged iframes and keeps non-id focus', async () => {
  const htmlA = '<style>div{padding:4px}</style><div class="a">Option A</div>';
  const htmlB1 = '<div class="b">B v1</div>';
  const htmlB2 = '<div class="b">B v2</div>';
  const t0 = new Date(Date.now() - 10000).toISOString();
  const tOut1 = new Date(Date.now() - 4000).toISOString();
  const makeRunning = (overrides = {}) => ({
    ...RUNNING,
    spent: 0.25,
    planusd: 5,
    decisions: [{ id: 'D-01', title: 'Store', options: [{ id: 'A', name: 'Files', visualHtml: htmlA }, { id: 'B', name: 'SQLite', visualHtml: htmlB1 }] }],
    decisionNames: ['d1'],
    live: { kind: 'start', run: 2, startedAt: t0, alive: true, lastOutputAt: tOut1, usd: 0.12 },
    ...overrides,
  });
  const w = await onPlan([makeRunning()]);
  const studio = $(w, '.plan-studio');
  const select = $(w, '#plan-planner-model');
  const banner = $(w, '.run-banner');
  const stopBtn = $(w, '.run-banner button');
  const frameA = $(w, '#plan-opt-A').closest('.opt-card').querySelector('.opt-preview iframe');
  const frameB = $(w, '#plan-opt-B').closest('.opt-card').querySelector('.opt-preview iframe');
  const spendText = () => $(w, '.plan-tools .fact-measure .fact-value').textContent;
  assert.equal(spendText(), '$0.37 / $5.00');
  select.focus();

  const tOut2 = new Date(w.Date.now() + 2000).toISOString();
  w.listNow = [makeRunning({ spent: 0.42, live: { kind: 'start', run: 2, startedAt: t0, alive: true, lastOutputAt: tOut2, usd: 0.29 } })];
  const beforeReads = reads(w);
  advance(w, 2000);
  await settle(); await settle();
  assert.ok(reads(w) > beforeReads, '2-second live poll ran');
  assert.equal($(w, '.plan-studio'), studio, 'live tick patches in place without replacing .plan-studio');
  assert.equal($(w, '#plan-planner-model'), select, 'select stays mounted across live tick');
  assert.equal(w.document.activeElement, select, 'select keeps focus across live tick');
  assert.equal($(w, '.run-banner'), banner, 'run banner stays mounted');
  assert.equal($(w, '.run-banner button'), stopBtn, 'stop button stays mounted');
  assert.equal($(w, '#plan-opt-A').closest('.opt-card').querySelector('.opt-preview iframe'), frameA, 'iframe A stays mounted');
  assert.match($(w, '.run-banner').textContent, /\$0\.29 so far/);
  assert.match($(w, '#plan-output-age').textContent, /0 s ago/);
  assert.equal(spendText(), '$0.71 / $5.00', 'spend updates in place');

  // Structural redraw (plan finishes, rev bumps, option B visualHtml changes): iframe A is reused, iframe B updates.
  w.listNow = [{
    ...makeRunning({
      state: 'done',
      planRev: 2,
      live: null,
      spent: 0.5,
      decisions: [{ id: 'D-01', title: 'Store', chosen: 'A', options: [{ id: 'A', name: 'Files', visualHtml: htmlA }, { id: 'B', name: 'SQLite', visualHtml: htmlB2 }] }],
    }),
  }];
  advance(w, 2000);
  await settle(); await settle();
  const reusedA = $(w, '#plan-opt-A').closest('.opt-card').querySelector('.opt-preview iframe');
  const updatedB = $(w, '#plan-opt-B').closest('.opt-card').querySelector('.opt-preview iframe');
  assert.equal(reusedA, frameA, 'structural redraw reuses unchanged preview iframe A');
  assert.equal(reusedA.getAttribute('sandbox'), '');
  assert.equal(reusedA.getAttribute('inert'), '');
  assert.ok(reusedA.srcdoc.endsWith(htmlA), 'reused iframe keeps exact visualHtml');
  assert.notEqual(updatedB, frameB, 'changed visualHtml replaces iframe B');
  assert.ok(updatedB.srcdoc.endsWith(htmlB2), 'updated iframe carries new visualHtml');

  // The issue disclosure on Step 4 must keep focus across a structural redraw even without an id.
  const batch = [{ at: 1, title: 'Task 1', body: 'Body text', ui: false, mockupLines: null, mockupRanges: null, batchMockup: null, seen: 'none', section: null, approved: false, benefit: 'ok' }];
  w.listNow = [{ ...w.listNow[0], planRev: 3, batch, batchFresh: true }];
  advance(w, 30000);
  await settle(); await settle();
  $(w, '#plan-file-step').click();
  await settle();
  const summary = $(w, '[data-markdown="@1"] summary');
  assert.equal(summary.id, '', 'summary control has no id');
  summary.focus();
  assert.equal(w.document.activeElement, summary);
  w.listNow = [{ ...w.listNow[0], planRev: 4 }];
  advance(w, 30000);
  await settle(); await settle();
  const nextSummary = $(w, '[data-markdown="@1"] summary');
  assert.equal(w.document.activeElement, nextSummary, 'non-id summary keeps focus after structural redraw');
});

// Bug it catches (#3605): clicking an option card or quick-pick waited for POST /pick and reread before highlighting,
// and failed picks did not roll back cleanly with an inline error.
test('optimistic pick highlights option card and quick-pick immediately before /pick returns and rolls back on error', async () => {
  const decisions = [
    { id: 'D-01', title: 'Store', chosen: 'A', options: [{ id: 'A', name: 'Files' }, { id: 'B', name: 'SQLite' }] },
    { id: 'D-02', title: 'Layout', chosen: '', options: [{ id: 'A', name: 'Tabs' }, { id: 'B', name: 'Stack' }] },
  ];
  const p = { ...PLAN, planRev: 1, decisions, decisionNames: ['d1', 'd2'] };
  const w = await onPlan([p]);
  const baseFetch = w.fetch;
  let finishPick;
  w.fetch = (url, opt) => {
    if (opt && url === `api/plans/${p.id}/pick`) {
      const body = JSON.parse(opt.body);
      return new Promise((resolve) => { finishPick = (ok, status, text, update) => { if (update) update(body); resolve({ ok, status, text: async () => text }); }; });
    }
    return baseFetch(url, opt);
  };
  $(w, '#plan-opt-B').click();
  assert.ok($(w, '#plan-opt-B').closest('.opt-card').classList.contains('chosen'), 'card B highlights immediately before /pick resolves');
  assert.doesNotMatch($(w, '#plan-bar').textContent, /Working…/, 'no bare Working… pill while picking');
  assert.equal($(w, '#quick-B').getAttribute('aria-busy'), 'true', 'quick-pick B shows ACT_FEEDBACK busy state');
  assert.ok($(w, '#quick-B').parentElement.querySelector('.af-ring'), 'quick-pick B shows shared feedback ring');
  assert.equal($(w, '#quick-B').getAttribute('aria-pressed'), 'true', 'quick-pick B highlights immediately');
  assert.equal($(w, '#plan-opt-A').closest('.opt-card').classList.contains('chosen'), false, 'card A clears immediately');
  finishPick(false, 409, 'rev mismatch');
  await settle(); await settle();
  assert.ok($(w, '#plan-opt-A').closest('.opt-card').classList.contains('chosen'), 'refusal rolls back highlight to saved option A');
  assert.equal($(w, '#plan-opt-B').closest('.opt-card').classList.contains('chosen'), false, 'refused option B un-highlights');
  assert.match($(w, '#plan-bar').textContent, /D-01: Option B was not stored: rev mismatch/);

  // Quick-pick on an undecided decision highlights immediately, turns Next Decision green, and persists after reread.
  $(w, '#plan-dec-2').click();
  assert.equal($(w, '#plan-dec-next').className, 'btn btn-sm', 'Next decision starts neutral on unpicked decision');
  $(w, '#quick-A').click();
  assert.ok($(w, '#plan-opt-A').closest('.opt-card').classList.contains('chosen'), 'quick-pick highlights card immediately');
  assert.equal($(w, '#plan-dec-next').className, 'btn btn-ok btn-sm', 'Next decision turns green optimistically');
  finishPick(true, 200, 'ok', () => {
    w.listNow = [{ ...p, planRev: 2, decisions: [decisions[0], { ...decisions[1], chosen: 'A' }] }];
  });
  await settle(); await settle();
  assert.ok($(w, '#plan-opt-A').closest('.opt-card').classList.contains('chosen'), 'saved pick stays highlighted after reread');
  // Bug it catches (#4645 E4): finishing ACT_FEEDBACK toggle before reread settled re-enabled #quick-B under read-only lock.
  const baseFetch2 = w.fetch;
  let finishPickRo;
  w.fetch = (url, opt) => {
    if (opt && url === `api/plans/${p.id}/pick`) {
      return new Promise((resolve) => { finishPickRo = () => resolve({ ok: true, status: 200, text: async () => 'ok' }); });
    }
    if (url.startsWith('api/plans?')) {
      return Promise.resolve({
        ok: true,
        status: 200,
        headers: new w.Headers({ 'X-Plan-Access': 'read' }),
        json: async () => w.listNow,
      });
    }
    return baseFetch2(url, opt);
  };
  $(w, '#quick-B').click();
  finishPickRo();
  await settle(); await settle();
  assert.equal($(w, '#quick-B').disabled, true, 'read-only lock keeps #quick-B disabled after toggle feedback finishes');
});

// Bug it catches (#3605): Decisions dock kept the hardcoded "Snooze 1 hour" placeholder, lacked Previous navigation,
// styled Next Decision green before a pick, left Apply/+ 4 More/Send choices unexplained, and blocked text selection
// inside option descriptions and tradeoffs.
test('Decisions dock clarifies controls, supports Previous navigation, and allows selecting card text without picking', async () => {
  const decisions = [
    {
      id: 'D-01', title: 'Store', chosen: '',
      options: [
        { id: 'A', name: 'Files', summary: 'Copyable description text.', pros: 'Fast local reads.', cons: 'No SQL queries.' },
        { id: 'B', name: 'SQLite', summary: 'Single database file.', pros: 'Indexed lookup.', cons: 'Binary file.' },
      ],
    },
    { id: 'D-02', title: 'Layout', chosen: 'A', options: [{ id: 'A', name: 'Tabs' }, { id: 'B', name: 'Stack' }] },
  ];
  const p = { ...PLAN, planRev: 1, decisions, decisionNames: ['d1', 'd2'] };
  const w = await onPlan([p]);
  const posts = [], baseFetch = w.fetch;
  w.fetch = (url, opt) => {
    if (opt && url === `api/plans/${p.id}/pick`) {
      const body = JSON.parse(opt.body);
      posts.push(body);
      w.listNow = [{ ...p, planRev: p.planRev + 1, decisions: [{ ...decisions[0], chosen: body.option }, decisions[1]] }];
      return Promise.resolve({ ok: true, status: 200, text: async () => 'ok' });
    }
    return baseFetch(url, opt);
  };

  assert.doesNotMatch($(w, '#plan-dec-custom').placeholder, /Snooze 1 hour/i, 'hardcoded Snooze placeholder is gone');
  assert.equal($(w, '#plan-dec-prev').textContent, '← Prev');
  assert.equal($(w, '#plan-dec-prev').disabled, true, 'Previous is disabled on Decision 1');
  assert.equal($(w, '#plan-dec-next').className, 'btn btn-sm', 'Next decision is neutral while unpicked');
  assert.match($(w, '#plan-apply').title, /with or without a choice.*paid run/i);
  assert.ok($(w, '#plan-more').classList.contains('btn-cost'), 'Get 4 more options shows cost cue');
  assert.match($(w, '.plan-dec-dock-help').textContent, /Send note.*change this decision.*Get 4 more options/i);
  const toggle = $(w, '#plan-customize'), panel = w.document.getElementById(toggle.getAttribute('aria-controls'));
  assert.equal(toggle.getAttribute('aria-expanded'), 'false');
  assert.ok(panel.hidden && panel.contains($(w, '#plan-dec-custom')) && panel.contains($(w, '#plan-apply')));
  assert.equal($(w, '#plan-more').closest('[hidden]'), null, 'more options must be available without Customize');
  toggle.click();
  assert.equal(toggle.getAttribute('aria-expanded'), 'true');
  assert.equal(panel.hidden, false);
  assert.equal($(w, '#plan-dec-custom').labels[0].textContent, 'Change this decision');
  assert.match($(w, '.plan-dec-send-note').textContent, /follow-up questions before drafting/i);
  assert.match($(w, '#plan-send-choices').title, /follow-up questions before drafting/i);

  // Apply works without a pick once text is entered.
  const input = $(w, '#plan-dec-custom');
  input.value = 'Keep the layout compact';
  input.dispatchEvent(new w.Event('input', { bubbles: true }));
  assert.equal($(w, '#plan-apply').disabled, false, 'Apply enables with tweak text even before picking');

  // Next Decision -> Previous navigates cleanly between Decision 1 and Decision 2.
  $(w, '#plan-dec-next').click();
  assert.equal($(w, '#plan-question').textContent, 'Layout');
  assert.equal($(w, '#plan-dec-prev').disabled, false, 'Previous enables on Decision 2');
  assert.equal($(w, '#plan-dec-next').className, 'btn btn-ok btn-sm', 'picked Decision 2 styles action green');
  $(w, '#plan-dec-prev').click();
  assert.equal($(w, '#plan-question').textContent, 'Store');

  // .opt-pick is scoped inside .opt-head, so .opt-what and .tradeoffs stay uncovered for text selection.
  const cardA = $(w, '#plan-opt-A').closest('.opt-card');
  assert.equal($(w, '#plan-opt-A').parentElement, cardA.querySelector('.opt-head'), '.opt-pick lives inside .opt-head');
  const desc = cardA.querySelector('.opt-what');
  const range = w.document.createRange();
  range.selectNodeContents(desc);
  const sel = w.getSelection();
  sel.removeAllRanges();
  sel.addRange(range);
  desc.click();
  cardA.querySelector('.tradeoffs').click();
  await settle();
  assert.deepEqual(posts, [], 'card click with non-empty text selection does not pick');

  // Explicit activation of .opt-pick still picks even while text is selected.
  $(w, '#plan-opt-A').click();
  await settle(); await settle();
  assert.equal(posts.length, 1);
  assert.equal(posts[0].option, 'A');

  // Normal card click on description/tradeoffs with empty selection picks the card.
  sel.removeAllRanges();
  const cardB = $(w, '#plan-opt-B').closest('.opt-card');
  cardB.querySelector('.opt-what').click();
  await settle(); await settle();
  assert.equal(posts.length, 2);
  assert.equal(posts[1].option, 'B');
});

// Bug it catches (#3605): Pick all Recommended could overwrite already-picked decisions, send parallel stale planRev
// requests, or fail to stop cleanly when one pick is refused.
test('Pick all Recommended saves recommended options on undecided decisions sequentially and stops cleanly on refusal', async () => {
  const makeDecs = (c1 = '', c2 = 'B', c3 = '', c4 = '') => [
    { id: 'D-01', title: 'Store', recommended: 'A', chosen: c1, options: [{ id: 'A', name: 'Files' }, { id: 'B', name: 'SQLite' }] },
    { id: 'D-02', title: 'Layout', recommended: 'A', chosen: c2, options: [{ id: 'A', name: 'Tabs' }, { id: 'B', name: 'Stack' }] },
    { id: 'D-03', title: 'Sync', recommended: '', chosen: c3, options: [{ id: 'A', name: 'Poll' }, { id: 'B', name: 'Push' }] },
    { id: 'D-04', title: 'Cache', recommended: 'B', chosen: c4, options: [{ id: 'A', name: 'Off' }, { id: 'B', name: 'On' }] },
  ];
  let rev = 1, state = makeDecs();
  const p = { ...PLAN, planRev: rev, decisions: state, decisionNames: ['d1', 'd2', 'd3', 'd4'] };
  const w = await onPlan([p]);
  const posts = [], baseFetch = w.fetch;
  let failSecond = false;
  w.fetch = (url, opt) => {
    if (opt && url === `api/plans/${p.id}/pick`) {
      const body = JSON.parse(opt.body);
      posts.push([body.decision, body.option, body.rev]);
      if (failSecond && body.decision === 'd4') return Promise.resolve({ ok: false, status: 409, text: async () => 'stale rev' });
      const idx = ['d1', 'd2', 'd3', 'd4'].indexOf(body.decision);
      state = state.map((d, i) => (i === idx ? { ...d, chosen: body.option } : d));
      rev += 1;
      w.listNow = [{ ...p, planRev: rev, decisions: state }];
      return Promise.resolve({ ok: true, status: 200, text: async () => 'ok' });
    }
    return baseFetch(url, opt);
  };

  assert.equal($(w, '#plan-pick-recommended').textContent, 'Pick all recommended');
  $(w, '#plan-pick-recommended').click();
  await settle(); await settle(); await settle(); await settle();
  assert.deepEqual(posts, [['d1', 'A', 1], ['d4', 'B', 2]], 'only undecided decisions with recommended option are picked with sequential revs');
  assert.equal($(w, '#plan-pick-recommended'), null, 'button disappears once no undecided recommended decisions remain');
  assert.equal($(w, '#plan-dec-2').title, 'D-02 · B', 'already-picked D-02 keeps user choice B');

  // Verify partial-failure stops cleanly and surfaces the error without rolling back earlier saved picks.
  posts.length = 0;
  failSecond = true;
  state = makeDecs('', 'B', '', '');
  rev += 1;
  w.listNow = [{ ...p, planRev: rev, decisions: state }];
  advance(w, 30000); await settle(); await settle();
  $(w, '#plan-pick-recommended').click();
  await settle(); await settle(); await settle(); await settle();
  assert.deepEqual(posts, [['d1', 'A', rev - 1], ['d4', 'B', rev]], 'first pick succeeded and bumped rev before second failed');
  assert.match($(w, '#plan-bar').textContent, /D-04: Option B was not stored: stale rev/);
  assert.equal($(w, '#plan-dec-1').title, 'D-01 · A', 'first saved pick stays stored');
});

// Bug it catches (#3606 D1, D2, D3): multi-project Plan showed both the scope chip menu and #plan-scope, allowed collapsing the
// sole Plan panel into a blank page, centered .plan-head on Decisions while left-aligning on Plan, narrowed .plan-doc
// to 820px against full-width Plan · current / Issues, repeated the Planner seat 4x, and rendered a `- ` icon inside
// the quiet plan ID chip.
test('Plan keeps one project switcher, prevents collapsing Plan, aligns header and document widths, and deduplicates model and ID chips', async () => {
  const d = full();
  d.panels.machine.data.repos = ['Workshop', 'Studio'];
  d.panels.rules.data.repo = 'Workshop';
  d.panels.rules.data.repos = ['Workshop', 'Studio'];
  d.panels.rules.data.others = { Studio: { ...d.panels.rules.data, repo: 'Studio' } };
  const batch = [{ at: 1, title: 'Task 1', body: 'Benefit: clear layout', ui: false, mockupLines: null, mockupRanges: null,
    batchMockup: null, seen: 'none', section: null, approved: false, benefit: 'ok' }];
  const plan = { ...PLAN, title: 'Streamline Plan', batchFresh: true, batch,
    decisions: [{ id: 'D-01', title: 'Layout', chosen: 'A', options: [{ id: 'A', name: 'One' }, { id: 'B', name: 'Two' }] }] };
  // Stale localStorage trying to collapse Plan must be ignored so Plan never opens blank.
  const w = v2({ query: '?tab=plan', store: { 'conveyor-board-layout-2': JSON.stringify({ tabs: { plan: { collapsed: ['plan'] } } }) } });
  const style = w.document.createElement('style');
  style.textContent = cssAt(1280);
  w.document.head.append(style);
  w.plansReply = reply([plan]);
  w.draftReply = () => ({ rev: plan.planRev, markdown: '# Plan\n\nBody text.', issues: [{ title: 'Task 1', body: 'Benefit: clear layout' }], mockup: null });
  deliver(w, d);
  await settle(); await settle();

  // Only the heading picks a project until the whole Board is filtered.
  assert.equal($(w, '#page-scope').hidden, false);
  assert.equal($(w, '#steer').hidden, true);
  assert.equal($(w, '#plan-scope'), null, 'local Plan project picker is omitted while scope chip menu is visible');
  $(w, '#page-scope').click();
  assert.equal($(w, '#steer').hidden, false, 'the scope chip opens the project menu');
  $(w, '#steer [data-act="steer-filter"]').click();
  await settle(); await settle();
  assert.equal($(w, '#page-scope').hidden, true, 'project choice hides once Show filters to one project');
  assert.ok($(w, '#plan-scope'), 'local Plan project picker appears once scope chip menu hides');

  // D1: Plan panel cannot be collapsed.
  const p = panel(w, 'plan');
  const fold = p.querySelector('.tool.collapse');
  assert.equal(p.dataset.collapsed, 'false', 'stale localStorage cannot collapse Plan');
  assert.equal(p.querySelector(':scope > .panel-body').hidden, false);
  assert.equal(fold.hidden, true, 'Collapse Plan button is hidden');
  assert.equal(fold.disabled, true, 'Collapse Plan button is disabled');
  fold.click();
  assert.equal(p.dataset.collapsed, 'false', 'clicking disabled collapse leaves Plan open');

  // Open plan -> Decisions: left-aligned header, plain ID chip without leading SVG dash, no duplicate seat chip.
  $(w, `#plan-resume-${plan.id}`).click();
  await settle(); await settle();
  const idChip = $(w, '.plan-head .plan-id-chip');
  assert.ok(idChip, 'plan ID chip renders');
  assert.equal(idChip.textContent, plan.id);
  assert.equal(idChip.querySelector('svg'), null, 'plan ID chip has no stray quiet dash icon');
  assert.equal($(w, '.plan-head .chip-info'), null, 'matching Planner seat is not repeated as a header chip');
  assert.notEqual(w.getComputedStyle($(w, '.plan-head')).justifyContent, 'center', 'Decisions header stays left-aligned');

  // Reseating in the Planner bar surfaces one concise recorded-seat chip in .plan-head without duplicating .plan-credit.
  const eff = $(w, '#plan-planner-effort');
  eff.value = 'medium';
  eff.dispatchEvent(new w.Event('change', { bubbles: true }));
  await settle();
  assert.equal($(w, '.plan-head .chip-info')?.textContent, 'claude · claude-opus-5-5 · high');

  // A second width cap on one card used to leave extra gutters inside the Plan panel.
  $(w, '#plan-document').click();
  await settle(); await settle();
  assert.notEqual(w.getComputedStyle($(w, '.plan-head')).justifyContent, 'center', 'Plan header stays left-aligned');
  assert.equal($(w, '.plan-credit'), null, 'IMPLEMENTATION PLAN omits redundant Planned with subtitle');
  for (const selector of ['.plan-doc', '.plan-source', '#plan-file-preview']) {
    if (selector === '#plan-file-preview') $(w, '#plan-file-step').click();
    const style = w.getComputedStyle($(w, selector));
    assert.equal(style.width, '100%', selector);
    assert.ok(['', 'none', '100%'].includes(style.maxWidth), selector + ' has a narrower cap');
  }
});

// Bug it catches (#3611): New Idea brief textarea ignored Cmd+Enter / Ctrl+Enter, submitted on blank brief or
// modified Shift+Ctrl+Enter, or showed no shortcut hint in the composer footer.
test('New Idea brief submits on Cmd+Enter and Ctrl+Enter when valid and shows a subtle shortcut hint', async () => {
  const w = v2({ query: '?tab=plan' }), fetch = w.fetch;
  let seq = 0;
  w.plansReply = reply([PLAN]);
  w.planPosts = [];
  w.fetch = (url, opt) => {
    if (!opt || url !== 'api/plans') return fetch(url, opt);
    const body = JSON.parse(opt.body);
    w.planPosts.push({ url, body });
    const id = seq++ === 0 ? 'fedcba987654' : 'abcdef123456';
    return Promise.resolve({ ok: true, status: 202, text: async () => `{"plan":"${id}","run":1,"runId":"${id}.1"}` });
  };
  deliver(w, full());
  await settle(); await settle();

  const hint = $(w, '.composer-foot .plan-key-hint');
  assert.ok(hint, 'composer footer shows shortcut hint');
  assert.match(hint.textContent, /⌘Enter.*Ctrl\+Enter/);

  const brief = $(w, '#plan-brief');
  // Blank brief: Cmd+Enter and Ctrl+Enter must not submit.
  brief.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Enter', metaKey: true, bubbles: true, cancelable: true }));
  brief.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Enter', ctrlKey: true, bubbles: true, cancelable: true }));
  await settle();
  assert.deepEqual(w.planPosts, [], 'blank brief does not submit on Cmd/Ctrl+Enter');

  // Non-blank brief: Shift+Ctrl+Enter does not submit; Ctrl+Enter submits and starts the plan.
  brief.value = 'Add keyboard shortcuts to Plan';
  brief.dispatchEvent(new w.Event('input', { bubbles: true }));
  assert.match($(w, '#plan-start').title, /Cmd\+Enter or Ctrl\+Enter/);
  brief.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Enter', ctrlKey: true, shiftKey: true, bubbles: true, cancelable: true }));
  await settle();
  assert.deepEqual(w.planPosts, [], 'Ctrl+Shift+Enter does not submit');

  const ev = new w.KeyboardEvent('keydown', { key: 'Enter', ctrlKey: true, bubbles: true, cancelable: true });
  brief.dispatchEvent(ev);
  await settle(); await settle();
  assert.equal(ev.defaultPrevented, true);
  assert.equal(w.planPosts.length, 1);
  assert.equal(w.planPosts[0].url, 'api/plans');
  assert.equal(w.planPosts[0].body.message, 'Add keyboard shortcuts to Plan');

  // Start ignores presses while it shows Started. Try Cmd+Enter after that interval.
  advance(w, 2500);
  $(w, '#plan-back').click();
  const brief2 = $(w, '#plan-brief');
  brief2.value = 'Second brief via Cmd+Enter';
  brief2.dispatchEvent(new w.Event('input', { bubbles: true }));
  const cmdEv = new w.KeyboardEvent('keydown', { key: 'Enter', metaKey: true, bubbles: true, cancelable: true });
  brief2.dispatchEvent(cmdEv);
  await settle(); await settle();
  assert.equal(cmdEv.defaultPrevented, true);
  assert.equal(w.planPosts.length, 2);
  assert.equal(w.planPosts[1].body.message, 'Second brief via Cmd+Enter');
});

// Bug it catches (#3611): Customize input ignored Cmd+Enter / Ctrl+Enter, ArrowLeft/ArrowRight did not step between decisions
// or fired inside fields/contenteditable/overlays/open dialogs, Alt+1 fired behind an open <dialog>, Decisions lacked
// subtle shortcut hints, or the ? Keyboard Shortcuts modal omitted Plan shortcuts.
test('Decisions support Cmd/Ctrl+Enter customize, guarded ArrowLeft/ArrowRight stepping, hints, and ? help entries', async () => {
  const decisions = [
    { id: 'D-01', title: 'Storage', options: [{ id: 'A', name: 'Files' }, { id: 'B', name: 'SQLite' }] },
    { id: 'D-02', title: 'Layout', options: [{ id: 'A', name: 'Tabs' }, { id: 'B', name: 'Stack' }] },
    { id: 'D-03', title: 'Export', options: [{ id: 'A', name: 'Markdown' }, { id: 'B', name: 'JSON' }] },
  ];
  const base = { ...PLAN, planRev: 3, batch: null, decisions, decisionNames: ['d1', 'd2', 'd3'] };
  const w = await onPlan([base]);
  const picks = [], fetch = w.fetch;
  w.fetch = (url, opt) => {
    if (opt && url === `api/plans/${base.id}/pick`) {
      picks.push(JSON.parse(opt.body));
      return Promise.resolve({ ok: true, status: 200, text: async () => 'ok' });
    }
    return fetch(url, opt);
  };

  // Subtle shortcut hint on Decisions stage.
  const decHint = $(w, '.plan-decisions .plan-dec-footer .plan-key-hint');
  assert.ok(decHint, 'Decisions shows subtle shortcut hint');
  assert.match(decHint.textContent, /Alt\+1.*Alt\+8.*←.*→.*⌘Enter.*Ctrl\+Enter/);
  assert.match($(w, '#plan-apply').title, /Cmd\+Enter or Ctrl\+Enter/);

  // ArrowLeft clamps at first decision; ArrowRight steps through all decisions and focuses #plan-question; ArrowRight clamps at last.
  assert.equal($(w, '#plan-question').textContent, 'Storage');
  const leftAtFirst = new w.KeyboardEvent('keydown', { key: 'ArrowLeft', bubbles: true, cancelable: true });
  w.document.body.dispatchEvent(leftAtFirst);
  assert.equal(leftAtFirst.defaultPrevented, false, 'ArrowLeft at first decision does not preventDefault');
  assert.equal($(w, '#plan-question').textContent, 'Storage');

  const right1 = new w.KeyboardEvent('keydown', { key: 'ArrowRight', bubbles: true, cancelable: true });
  w.document.body.dispatchEvent(right1);
  assert.equal(right1.defaultPrevented, true);
  assert.equal($(w, '#plan-question').textContent, 'Layout');
  assert.equal(w.document.activeElement, $(w, '#plan-question'));

  w.document.body.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'ArrowRight', bubbles: true, cancelable: true }));
  assert.equal($(w, '#plan-question').textContent, 'Export');

  const rightAtLast = new w.KeyboardEvent('keydown', { key: 'ArrowRight', bubbles: true, cancelable: true });
  w.document.body.dispatchEvent(rightAtLast);
  assert.equal(rightAtLast.defaultPrevented, false, 'ArrowRight at last decision does not preventDefault');
  assert.equal($(w, '#plan-question').textContent, 'Export');

  w.document.body.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'ArrowLeft', bubbles: true, cancelable: true }));
  assert.equal($(w, '#plan-question').textContent, 'Layout');

  // Guarded inside input, textarea, select, and [contenteditable], and with modifier keys.
  const custom = $(w, '#plan-dec-custom');
  custom.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'ArrowRight', bubbles: true, cancelable: true }));
  assert.equal($(w, '#plan-question').textContent, 'Layout', 'ignored inside input');

  const select = $(w, '#plan-planner-model');
  select.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'ArrowRight', bubbles: true, cancelable: true }));
  assert.equal($(w, '#plan-question').textContent, 'Layout', 'ignored inside select');

  const ta = w.document.createElement('textarea');
  const ce = w.document.createElement('div');
  ce.setAttribute('contenteditable', 'true');
  w.document.body.append(ta, ce);
  try {
    ta.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'ArrowRight', bubbles: true, cancelable: true }));
    ce.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'ArrowLeft', bubbles: true, cancelable: true }));
    assert.equal($(w, '#plan-question').textContent, 'Layout', 'ignored inside textarea and contenteditable');
  } finally {
    ta.remove();
    ce.remove();
  }
  w.document.body.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'ArrowRight', shiftKey: true, bubbles: true, cancelable: true }));
  w.document.body.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'ArrowLeft', altKey: true, bubbles: true, cancelable: true }));
  assert.equal($(w, '#plan-question').textContent, 'Layout', 'ignored with modifier keys');

  // Customize input: blank does nothing; non-blank Cmd+Enter and Ctrl+Enter arm Apply confirmation dialog.
  custom.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Enter', metaKey: true, bubbles: true, cancelable: true }));
  assert.equal($(w, 'dialog.plan-confirm'), null, 'blank customize note does not arm Apply');

  custom.value = 'Keep tabs compact';
  custom.dispatchEvent(new w.Event('input', { bubbles: true }));
  const cmdApply = new w.KeyboardEvent('keydown', { key: 'Enter', metaKey: true, bubbles: true, cancelable: true });
  custom.dispatchEvent(cmdApply);
  assert.equal(cmdApply.defaultPrevented, true);
  assert.ok($(w, 'dialog.plan-confirm[open]'), 'Cmd+Enter on customize input arms Apply confirmation dialog');

  // Number and dock shortcuts used to act behind native confirmation dialogs.
  for (const key of ['1', 'n', '?']) {
    const event = new w.KeyboardEvent('keydown', { key, bubbles: true, cancelable: true });
    $(w, '#plan-confirm').dispatchEvent(event);
    assert.equal(event.defaultPrevented, false, key);
  }
  // While an open <dialog> is active, ArrowLeft/ArrowRight and Alt+1 must not fire.
  w.document.body.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'ArrowRight', bubbles: true, cancelable: true }));
  w.document.body.dispatchEvent(new w.KeyboardEvent('keydown', { key: '¡', code: 'Digit1', altKey: true, bubbles: true, cancelable: true }));
  await settle();
  assert.equal($(w, '#plan-question').textContent, 'Layout', 'ArrowRight blocked while <dialog open> is active');
  assert.deepEqual(picks, [], 'Alt+1 blocked while <dialog open> is active');
  $(w, '#plan-cancel').click();
  assert.equal($(w, 'dialog.plan-confirm'), null);

  // Ctrl+Enter also arms Apply confirmation dialog.
  $(w, '#plan-dec-custom').dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Enter', ctrlKey: true, bubbles: true, cancelable: true }));
  assert.ok($(w, 'dialog.plan-confirm[open]'), 'Ctrl+Enter on customize input arms Apply confirmation dialog');
  $(w, '#plan-cancel').click();

  // Board ? Keyboard Shortcuts dialog opens, documents Plan shortcuts, and blocks ArrowLeft/ArrowRight while open.
  key(w, '?');
  assert.equal($(w, '#overlay-bg').hidden, false);
  assert.equal($(w, '#keys').hidden, false);
  const keysText = $(w, '#keys').textContent;
  assert.match(keysText, /Plan/);
  assert.match(keysText, /Alt\+1\s*–\s*Alt\+8/);
  assert.match(keysText, /←\s*\/\s*→/);
  assert.match(keysText, /⌘Enter\s*\/\s*Ctrl\+Enter/);

  w.document.body.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'ArrowRight', bubbles: true, cancelable: true }));
  assert.equal($(w, '#plan-question').textContent, 'Layout', 'ArrowRight blocked while #overlay-bg is visible');
  key(w, 'Escape');
  assert.equal($(w, '#keys').hidden, true);
});

// Bug it catches (#3610): running start/chat/draft plans showed no inline activity or collapsible event log, or
// 2-second live polls closed the open Activity drawer, lost focus, or reset the scrolling list back to the top.
test('running plan shows inline activity summary and collapsible Activity drawer that stays open and holds scroll across live polls', async () => {
  const t0 = new Date(Date.now() - 8000).toISOString();
  const makeRun = (activity, usd = 0.14) => ({
    ...RUNNING,
    live: { kind: 'start', run: 2, startedAt: t0, alive: true, lastOutputAt: new Date(Date.now() - 1000).toISOString(), usd, activity },
  });
  const w = await onPlan([makeRun({ phase: 'reading', reads: 4, recent: ['Searching planlive', 'Reading .claude/dashboard/parts/plan-file.js'] })]);
  assert.match($(w, '.run-banner').textContent, /Reading \.claude\/dashboard\/parts\/plan-file\.js · 4 reads/);
  assert.equal($(w, '.run-banner button').textContent, 'Stop', 'Stop remains the first button in the run banner');

  // Open the collapsible Activity drawer and verify log events + activity items render without remounting on poll.
  const details = $(w, '.run-banner .plan-activity');
  assert.ok(details, 'Activity disclosure renders inside run banner');
  assert.equal(details.open, false, 'Activity disclosure starts collapsed');
  details.open = true;
  details.dispatchEvent(new w.Event('toggle'));

  const manySaved = Array.from({ length: 16 }, (_, i) => ({ run: 2, kind: 'saved', time: t0, artifact: `decision/D-${i + 1}` }));
  w.logReply = {
    events: [
      { run: 2, kind: 'start', time: t0, cli: 'claude', model: 'claude-opus-5-5', effort: 'high' },
      ...manySaved,
      { run: 2, kind: 'note', time: t0, level: 'error', text: 'Skipped malformed block' },
    ],
    cursor: 18,
    more: false,
  };
  w.listNow = [makeRun({ phase: 'writing', reads: 12, recent: ['Reading .claude/dashboard/parts/plan-actions.js', 'Writing decisions.'] }, 0.28)];
  const studio = $(w, '.plan-studio');
  advance(w, 2000);
  await settle(); await settle();
  assert.equal($(w, '.plan-studio'), studio, 'live activity update patches in place');
  assert.equal($(w, '.run-banner .plan-activity'), details, 'Activity disclosure stays mounted');
  assert.equal(details.open, true, 'Activity disclosure stays open across live polls');
  assert.match($(w, '.run-banner').textContent, /Writing decisions\. · 12 reads/);
  const actText = details.textContent;
  assert.match(actText, /claude · claude-opus-5-5 · high/);
  assert.match(actText, /decision\/D-16/);
  assert.match(actText, /Skipped malformed block/);
  assert.match(actText, /Reading \.claude\/dashboard\/parts\/plan-actions\.js/);

  // Scroll the 20-item Activity list and verify both a 2-second live poll and a structural redraw keep scrollTop.
  const list = $(w, '.run-banner .plan-activity-list');
  assert.equal(list.querySelectorAll('.plan-activity-item').length, 20);
  list.scrollTop = 120;
  w.logReply = { events: [], cursor: 18, more: false };
  w.listNow = [makeRun({ phase: 'writing', reads: 13, recent: ['Reading .claude/dashboard/parts/plan-actions.js', 'Writing decisions.', 'Checking options.'] }, 0.31)];
  advance(w, 2000);
  await settle(); await settle();
  assert.equal($(w, '.run-banner .plan-activity-list'), list, 'Activity list node stays mounted across live polls');
  assert.equal(list.scrollTop, 120, 'Activity list keeps scroll position across live polls');
  w.listNow = [{ ...w.listNow[0], planRev: 2 }];
  advance(w, 2000);
  await settle(); await settle();
  assert.equal($(w, '.run-banner .plan-activity-list').scrollTop, 120, 'Activity list keeps scroll position across structural redraw');
});

// Bug it catches (#3610): finishing a run while on another Board tab or with the page hidden fired no completion
// toast or opted-in browser Notification, crashed when Notification was denied or unavailable, or failed to restart
// list polling after hiding and returning on another Board tab for a plan watched from the Plans list (no readLog).
test('run completion fires toast with Open action and opt-in browser Notification across tabs and hidden fallback', async () => {
  const t0 = new Date(Date.now() - 5000).toISOString();
  const runningDraft = {
    ...RUNNING,
    name: 'Activity feed',
    draftRun: 2,
    live: { kind: 'chat', run: 2, startedAt: t0, alive: true, lastOutputAt: t0, usd: 0.2, activity: { phase: 'reading', reads: 3, recent: ['Reading plan-actions.js'] } },
  };
  const w = await onPlan([runningDraft]);
  const calls = [];
  function FakeNotification(title, opts) {
    calls.push({ title, opts });
    this.close = () => {};
  }
  FakeNotification.permission = 'granted';
  FakeNotification.requestPermission = () => Promise.resolve('granted');
  w.Notification = FakeNotification;

  const toggle = $(w, '#plan-notify-toggle');
  assert.ok(toggle, 'Notify when done toggle renders on active run');
  assert.equal(toggle.checked, false);
  toggle.checked = true;
  toggle.dispatchEvent(new w.Event('change', { bubbles: true }));

  // Switch to another Board tab (Live Floor) while the draft run is active.
  $(w, '[data-nav="live"]').click();
  await settle();
  assert.equal(w.document.documentElement.dataset.ctDest, 'live');

  // Run finishes while viewing Live Floor.
  const finishedDraft = {
    ...runningDraft,
    state: 'done',
    planRev: 2,
    live: null,
    batch: [{ at: 1, title: 'Task 1', body: 'Body', ui: false, mockupLines: null, mockupRanges: null, batchMockup: null, seen: 'none', section: null, approved: false, benefit: 'ok' }],
    batchFresh: true,
  };
  w.listNow = [finishedDraft];
  w.logReply = { events: [{ run: 2, kind: 'end', state: 'done', reason: null }], cursor: 2, more: false };
  advance(w, 2000);
  await settle(); await settle(); await settle();

  const toast = $(w, '.toast-stack .toast');
  assert.ok(toast, 'completion toast appears even while on another Board tab');
  assert.match(toast.textContent, /Plan "Activity feed" draft ready/);
  const openBtn = toast.querySelector('button');
  assert.equal(openBtn.textContent, 'Open');
  assert.equal(calls.length, 1, 'opted-in browser Notification fired once');
  assert.equal(calls[0].title, 'Plan "Activity feed" draft ready');

  // Clicking Open switches back to Plan and opens the finished draft stage.
  openBtn.click();
  await settle(); await settle();
  assert.equal(w.document.documentElement.dataset.ctDest, 'plan');
  assert.ok($(w, '#plan-document-view'), 'Open jumps to 3. Draft & Review for a finished draft');

  // Plans list (unopened plan, so readLog does not follow it): switching to Live, hiding and showing the browser tab
  // must restart the list poll so the completion toast still fires when the plan later ends.
  const bgRun = { ...runningDraft, id: '112233445566', name: 'Background run', draftRun: null };
  const wList = v2({ query: '?tab=plan' });
  wList.listNow = [bgRun];
  wList.plansReply = () => reply(wList.listNow)();
  deliver(wList, full());
  await settle(); await settle();
  assert.deepEqual(wList.logAsks || [], [], 'Plans list does not start readLog for an unopened running plan');
  $(wList, '[data-nav="live"]').click();
  await settle();
  seen(wList, false);
  seen(wList, true);
  await settle(); await settle();
  wList.listNow = [{ ...bgRun, state: 'done', planRev: 2, live: null }];
  advance(wList, 2000);
  await settle(); await settle();
  assert.match($(wList, '.toast-stack .toast')?.textContent || '', /Plan "Background run" decisions ready/,
    'list poll restarted after hidden->visible on another Board tab');

  // Plans list (unopened plan, no readLog) with Notify when done checked: browser Notification fires even while hidden,
  // and polling stops once the run finishes.
  const hidRun = { ...runningDraft, id: '665544332211', name: 'Hidden list run', draftRun: null };
  const wHid = v2({ query: '?tab=plan' });
  const hidCalls = [];
  function HidNotification(title, opts) { hidCalls.push({ title, opts }); this.close = () => {}; }
  HidNotification.permission = 'granted';
  wHid.Notification = HidNotification;
  wHid.listNow = [hidRun];
  wHid.plansReply = () => reply(wHid.listNow)();
  deliver(wHid, full());
  await settle(); await settle();
  assert.deepEqual(wHid.logAsks || [], [], 'Plans list does not start readLog before hiding');
  const tHid = $(wHid, '#plan-notify-toggle');
  tHid.checked = true;
  tHid.dispatchEvent(new wHid.Event('change', { bubbles: true }));
  seen(wHid, false);
  wHid.listNow = [{ ...hidRun, state: 'done', planRev: 2, live: null }];
  advance(wHid, 2000);
  await settle(); await settle();
  assert.equal(hidCalls.length, 1, 'opted-in Notification fires while page is hidden for an unopened running plan');
  assert.equal(hidCalls[0].title, 'Plan "Hidden list run" decisions ready');
  const readsAfterDone = reads(wHid);
  advance(wHid, 6000);
  await settle(); await settle();
  assert.equal(reads(wHid), readsAfterDone, 'hidden polling stops once no plan is active');

  // Denied / unavailable Notification must fall back silently to the in-Board toast when hidden.
  const w2 = await onPlan([{ ...runningDraft, id: 'fedcba987654', name: 'Hidden run', draftRun: null }]);
  w2.Notification = undefined;
  const t2 = $(w2, '#plan-notify-toggle');
  t2.checked = true;
  t2.dispatchEvent(new w2.Event('change', { bubbles: true }));
  w2.listNow = [{ ...runningDraft, id: 'fedcba987654', name: 'Hidden run', draftRun: null, state: 'done', planRev: 2, live: null }];
  w2.logReply = { events: [{ run: 2, kind: 'end', state: 'done', reason: null }], cursor: 2, more: false };
  seen(w2, false);
  advance(w2, 2000);
  await settle(); await settle(); await settle();
  assert.match($(w2, '.toast-stack .toast').textContent, /Plan "Hidden run" decisions ready/);
});

// Bug it catches (#3644): filtering or clearing Saved Plans via #plan-query, filter pills, #plan-clear, or
// #plan-view-archived called api.refresh() and replaced .plan-studio, #plan-query, and attached screenshot <img> nodes
// on every keystroke, or left view.renderParts/renderSig stale so the next poll immediately rebuilt .plan-studio.
test('Saved Plans filtering patches .plans-grid in place and keeps .plan-studio, #plan-query, and screenshot <img> across polls', async () => {
  const activeA = { ...OLDER, id: 'aaaaaaaaaaaa', title: 'Alpha plan', updated: '2026-12-09T00:00:00Z' };
  const activeZ = { ...PLAN, id: 'bbbbbbbbbbbb', title: 'Zulu plan' };
  const archived = { ...PLAN, id: 'cccccccccccc', title: 'Old arch', archivedAt: PLAN.updated };
  const trashed = { ...PLAN, id: 'dddddddddddd', title: 'Discarded', deletedAt: PLAN.updated };
  const w = v2({ query: '?tab=plan' });
  w.listNow = [activeA, activeZ, archived, trashed];
  w.plansReply = () => reply(w.listNow)();
  deliver(w, full());
  await settle(); await settle();

  // Attach a screenshot in the New Idea composer so its <img> node identity is verified across filtering and polls.
  const fileInput = $(w, '.shot-bar input');
  Object.defineProperty(fileInput, 'files', { value: [new w.File(['shot'], 'ref.png', { type: 'image/png' })] });
  fileInput.dispatchEvent(new w.Event('change'));
  await settle(); await settle(); await settle();

  const titles = () => Array.from(w.document.querySelectorAll('.plan-title'), (el) => el.textContent);
  const typeQuery = (value) => {
    const field = $(w, '#plan-query');
    field.value = value;
    field.dispatchEvent(new w.Event('input', { bubbles: true }));
  };
  const studio = $(w, '.plan-studio'), query = $(w, '#plan-query'), grid = $(w, '.plans-grid'), shotImg = $(w, '.plan-thumb img');
  assert.ok(studio && query && grid && shotImg && shotImg.src, 'initial workspace, search input, grid, and screenshot mounted');
  const assertSame = (label, refs = { studio, query, grid, shotImg }) => {
    assert.equal($(w, '.plan-studio'), refs.studio, `${label}: .plan-studio preserved`);
    assert.equal($(w, '#plan-query'), refs.query, `${label}: #plan-query preserved`);
    assert.equal($(w, '.plans-grid'), refs.grid, `${label}: .plans-grid preserved`);
    assert.equal($(w, '.plan-thumb img'), refs.shotImg, `${label}: screenshot <img> preserved`);
    assert.equal(refs.shotImg.isConnected, true, `${label}: screenshot <img> stays connected`);
  };

  query.focus();
  typeQuery('alp');
  assert.deepEqual(titles(), ['Alpha plan']);
  assert.equal(w.document.activeElement, query, '#plan-query keeps focus while typing');
  assertSame('matching search');

  typeQuery('no-such-plan');
  assert.deepEqual(titles(), []);
  assert.equal($(w, '.plan-list-status h2').textContent, 'No matching plans');
  assert.equal($(w, '#plan-clear').textContent, 'Clear search');
  assertSame('zero-match search');

  $(w, '#plan-clear').click();
  assert.equal(query.value, '');
  assert.equal(w.document.activeElement, query, 'Clear search returns focus to #plan-query');
  assert.equal($(w, '#plan-clear'), null);
  assert.deepEqual(titles(), ['Alpha plan', 'Zulu plan']);
  assertSame('clear search');

  $(w, '#plan-filter-Archived').click();
  assert.equal($(w, '#plan-filter-Archived').getAttribute('aria-pressed'), 'true');
  assert.ok($(w, '#plan-filter-Archived').classList.contains('active'));
  assert.equal($(w, '#plan-filter-Active').getAttribute('aria-pressed'), 'false');
  assert.equal($(w, '#plan-filter-Active').classList.contains('active'), false);
  assert.equal($(w, '#plan-filter-Active').textContent, 'Active (2)');
  assert.equal($(w, '#plan-filter-Archived').textContent, 'Archived (1)');
  assert.equal($(w, '#plan-filter-Trash').textContent, 'Trash (1)');
  assert.deepEqual(titles(), ['Old arch']);
  assertSame('filter Archived');

  $(w, '#plan-filter-Trash').click();
  assert.equal($(w, '#plan-filter-Trash').getAttribute('aria-pressed'), 'true');
  assert.ok($(w, '.plan-trash-bar'), 'Trash bar appears in place');
  assert.ok($(w, '#plan-empty-trash'), 'Empty Trash button appears in place');
  assert.deepEqual(titles(), ['Discarded']);
  assertSame('filter Trash');

  // Subsequent idle poll must not rebuild .plan-studio because syncListFilter updated renderParts/renderSig.
  const beforeTrashPoll = reads(w);
  advance(w, 30000); await settle(); await settle();
  assert.equal(reads(w), beforeTrashPoll + 1, 'idle poll fetched plans while on Trash');
  assertSame('idle poll on Trash');

  $(w, '#plan-filter-Active').click();
  assert.equal($(w, '.plan-trash-bar'), null, 'Trash bar hides when leaving Trash');
  assert.deepEqual(titles(), ['Alpha plan', 'Zulu plan']);
  assertSame('return to Active');

  const beforeActivePoll = reads(w);
  advance(w, 30000); await settle(); await settle();
  assert.equal(reads(w), beforeActivePoll + 1, 'idle poll fetched plans after returning to Active');
  assertSame('idle poll on Active');

  // When Active becomes empty on a real list change, View Archived also patches in place and survives the next poll.
  w.listNow = [archived];
  advance(w, 30000); await settle(); await settle();
  const refs2 = { studio: $(w, '.plan-studio'), query: $(w, '#plan-query'), grid: $(w, '.plans-grid'), shotImg: $(w, '.plan-thumb img') };
  assert.equal($(w, '#plan-view-archived').textContent, 'View Archived');
  $(w, '#plan-view-archived').click();
  assert.equal($(w, '#plan-filter-Archived').getAttribute('aria-pressed'), 'true');
  assert.deepEqual(titles(), ['Old arch']);
  assertSame('View Archived empty-state action', refs2);
  const beforeArchPoll = reads(w);
  advance(w, 30000); await settle(); await settle();
  assert.equal(reads(w), beforeArchPoll + 1, 'idle poll fetched plans after View Archived');
  assertSame('idle poll after View Archived', refs2);
});

// Bug it catches (#3644): on narrow or coarse-pointer viewports, .gh-list and .gh-search-row input overflowed without
// min(..., 100%), .tradeoffs stayed 2 columns, .saved-card-foot stayed nowrap, and .saved-card .btn-xs kept 26px height.
test('Plan narrow and coarse CSS clamps GitHub inputs, stacks tradeoffs, wraps card footer, and enlarges card buttons', async () => {
  const decision = {
    id: 'D-01', title: 'Storage', category: 'Technical',
    options: [
      { id: 'A', name: 'Files', summary: 'Simple', pros: 'Fast local reads.', cons: 'Manual indexing.' },
      { id: 'B', name: 'SQLite', summary: 'Indexed', pros: 'Fast queries.', cons: 'Schema migrations.' },
    ],
  };
  const w = await onPlan([{ ...PLAN, decisions: [decision] }]);
  const fetch = w.fetch;
  w.fetch = (url, opt) => url === 'api/plans/issues?repo=sample'
    ? Promise.resolve(reply({ issues: [{ number: 12, title: 'Fix mobile wrap', labels: [] }] })()) : fetch(url, opt);
  // jsdom has no layout or media-query evaluation; apply cssAt() at desktop vs narrow widths and inspect parsed CSSOM for pointer: coarse.
  const baseCss = read('ct-base.css');
  const style = w.document.createElement('style');
  w.document.head.append(style);
  const cs = (sel) => w.getComputedStyle($(w, sel));

  $(w, '#plan-back').click();
  $(w, '#plan-src-issue').click();
  await settle();

  style.textContent = cssAt(1280);
  assert.equal(cs('.gh-list').gridTemplateColumns, 'repeat(auto-fill, minmax(min(280px, 100%), 1fr))');
  assert.equal(cs('.gh-search-row input').minWidth, 'min(240px, 100%)');
  assert.equal(cs('.saved-card-foot').flexWrap, 'nowrap');
  assert.equal(cs('.saved-card .btn-xs').minHeight, '26px');

  // Evaluate ct-base.css directly at 660px so ct-floor.css's 700px button rule cannot mask a missing ct-base.css rule.
  style.textContent = cssAt(660, baseCss);
  assert.equal(cs('.saved-card-foot').flexWrap, 'wrap');
  assert.ok(parseFloat(cs('.saved-card .btn-xs').minHeight) >= 44, 'narrow .saved-card .btn-xs gets touch height from ct-base.css');

  $(w, '.saved-card .btn-primary').click();
  $(w, '#plan-stage-2').click();
  style.textContent = cssAt(1280);
  assert.equal(cs('.tradeoffs').gridTemplateColumns, '1fr 1fr');
  style.textContent = cssAt(660);
  assert.equal(cs('.tradeoffs').gridTemplateColumns, '1fr');

  const raw = w.document.createElement('style');
  raw.textContent = baseCss;
  w.document.head.append(raw);
  const coarseBtn = Array.from(raw.sheet.cssRules)
    .filter((r) => r.type === 4 && /\(pointer:\s*coarse\)/.test(r.conditionText))
    .flatMap((r) => Array.from(r.cssRules))
    .find((r) => r.selectorText?.split(',').some((s) => s.trim() === '.saved-card .btn-xs'));
  assert.ok(coarseBtn && parseFloat(coarseBtn.style.minHeight) >= 44, 'ct-base.css enlarges .saved-card .btn-xs under pointer: coarse');
});

// Bug it catches (#3891): the open plan header omitted the project name before the plan id, so a plan made in another
// project's record looked identical to one in the intended project across Decisions, Draft & Review and Preflight & File.
test('plan header shows the plan project chip before the plan id on every stage', async () => {
  const d = full();
  const rules = d.panels.rules.data;
  rules.repo = 'Workshop';
  rules.repos = ['Workshop', 'Studio'];
  rules.others = { Studio: { repo: 'Studio' } };
  const batch = [{ at: 1, title: 'Task 1', body: 'Body text', ui: false, mockupLines: null, mockupRanges: null, batchMockup: null, seen: 'none', section: null, approved: false, benefit: 'ok' }];
  const plan = { ...PLAN, batch, batchFresh: true };
  const w = v2({ query: '?tab=plan' });
  w.plansReply = reply([plan]);
  deliver(w, d);
  await settle(); await settle();
  $(w, `#plan-resume-${plan.id}`).click();
  await settle(); await settle();

  for (const [sel, stage] of [['#plan-stage-2', '2. Decisions'], ['#plan-document', '3. Draft & Review'], ['#plan-file-step', '4. Preflight & File']]) {
    $(w, sel).click();
    await settle();
    const head = $(w, '.plan-head');
    const proj = head.querySelector('.plan-project-chip');
    const idChip = head.querySelector('.plan-id-chip');
    assert.ok(proj, `${stage}: project chip renders`);
    assert.ok(idChip, `${stage}: plan id chip renders`);
    assert.equal(proj.textContent, 'Workshop', `${stage}: shows project name`);
    assert.ok(proj.classList.contains('chip-quiet') && !proj.classList.contains('chip-warn') && !proj.classList.contains('chip-info'), `${stage}: uses quiet chip tone`);
    assert.equal(proj.querySelector('svg'), null, `${stage}: no leading icon`);
    assert.equal(proj.nextElementSibling, idChip, `${stage}: project chip sits directly before plan id chip`);
  }
});

// Bug it catches (#3891 E1): when Studio was selected on Plan, a plan was opened, and a later real server snapshot
// dropped Studio from repos (keeping Workshop in both repo and repos), Plan silently switched to Workshop's list
// instead of keeping the open plan read-only with "Studio (not on this Board)".
test('plan header marks a plan whose project is no longer in the host file as not on this Board', async () => {
  const d = full();
  d.panels.machine.data.repos = ['Workshop', 'Studio'];
  d.panels.rules.data.repo = 'Workshop';
  d.panels.rules.data.repos = ['Workshop', 'Studio'];
  d.panels.rules.data.others = { Studio: { ...d.panels.rules.data, repo: 'Studio' } };
  const batch = [{ at: 1, title: 'Task 1', body: 'Body text', ui: false, mockupLines: null, mockupRanges: null, batchMockup: null, seen: 'none', section: null, approved: false, benefit: 'ok' }];
  const plan = { ...PLAN, batch, batchFresh: true };
  const w = v2({ query: '?tab=plan&project=Workshop' });
  w.plansReply = reply([plan]);
  deliver(w, d);
  await settle(); await settle();
  const scope = $(w, '#plan-scope');
  scope.value = 'Studio';
  scope.dispatchEvent(new w.Event('change', { bubbles: true }));
  await settle(); await settle();
  $(w, `#plan-resume-${plan.id}`).click();
  await settle(); await settle();

  assert.equal($(w, '.plan-head .plan-project-chip')?.textContent, 'Studio');

  const studioCallsBefore = (w.plansAsks || []).filter((u) => u.includes('repo=Studio')).length;
  const stale = full();
  stale.panels.machine.data.repos = ['Workshop'];
  stale.panels.rules.data.repo = 'Workshop';
  stale.panels.rules.data.repos = ['Workshop'];
  stale.panels.rules.data.others = {};
  next(w, stale);
  await settle(); await settle();

  for (const [sel, stage] of [['#plan-stage-2', '2. Decisions'], ['#plan-document', '3. Draft & Review'], ['#plan-file-step', '4. Preflight & File']]) {
    $(w, sel).click();
    await settle();
    const proj = $(w, '.plan-head .plan-project-chip');
    const idChip = $(w, '.plan-head .plan-id-chip');
    assert.ok(proj, `${stage}: stale project chip renders`);
    assert.equal(proj.textContent, 'Studio (not on this Board)', `${stage}: names removed project`);
    assert.ok(proj.classList.contains('chip-warn'), `${stage}: stale project chip uses warn tone`);
    assert.equal(proj.nextElementSibling, idChip, `${stage}: stale project chip stays before plan id chip`);
  }
  for (const act of ['rename', 'move', 'copy', 'archive', 'delete']) {
    assert.equal($(w, `#plan-${act}-${plan.id}`).disabled, true, `${act} is disabled when project left the host file`);
  }
  assert.equal((w.plansAsks || []).filter((u) => u.includes('repo=Studio')).length, studioCallsBefore, 'no further Studio plan fetches after removal');

  // Leaving via 1. Brief returns to the live host project list.
  $(w, '#plan-back').click();
  await settle(); await settle();
  assert.equal(w.document.querySelector('.plan-studio')?.dataset.repo, 'Workshop');
});

// Bug it catches (#3891): Move to… was missing beside Rename, listed the current project, failed to POST {repo, to, rev},
// or stayed enabled when the plan had a filed issue or a run in progress.
test('plan header shows Move to… beside Rename and gates filed, running, and missing-host plans', async () => {
  const posts = [];
  const openWith = async (plan, repos = ['Workshop', 'Studio', 'Lab']) => {
    const d = full();
    d.panels.rules.data.repo = 'Workshop';
    d.panels.rules.data.repos = repos;
    d.panels.rules.data.others = Object.fromEntries(repos.filter((r) => r !== 'Workshop').map((r) => [r, { repo: r }]));
    const w = v2({ query: '?tab=plan' });
    const origFetch = w.fetch;
    w.fetch = async (url, init) => {
      if (init?.method === 'POST' && String(url).includes('/move')) {
        posts.push({ url: String(url), body: JSON.parse(init.body) });
        return { ok: true, status: 200, text: async () => `conveyor: plan ${plan.id} moved` };
      }
      return origFetch(url, init);
    };
    w.plansReply = reply([plan]);
    deliver(w, d);
    await settle(); await settle();
    $(w, `#plan-resume-${plan.id}`).click();
    await settle(); await settle();
    return w;
  };

  const w = await openWith({ ...PLAN });
  const renameBtn = $(w, `#plan-rename-${PLAN.id}`);
  const moveBtn = $(w, `#plan-move-${PLAN.id}`);
  assert.ok(moveBtn, 'Move to… button renders');
  assert.equal(moveBtn.textContent, 'Move to…');
  assert.equal(renameBtn.nextElementSibling, moveBtn, 'Move to… sits beside Rename');
  assert.equal(moveBtn.disabled, false);

  moveBtn.click();
  await settle();
  const sel = $(w, '#plan-move-to');
  assert.ok(sel, 'target project select renders');
  assert.deepEqual(Array.from(sel.options, (o) => o.value), ['Studio', 'Lab'], 'lists only the other projects');
  sel.value = 'Lab';
  $(w, '#plan-confirm-move').click();
  await settle(); await settle();
  assert.deepEqual(posts, [{ url: `api/plans/${PLAN.id}/move`, body: { repo: 'Workshop', to: 'Lab', rev: PLAN.planRev } }]);

  const wFiled = await openWith({ ...PLAN, filing: { state: 'done', running: false, issues: [{ at: 1, title: 'T', state: 'filed', number: 5 }] } });
  assert.equal($(wFiled, `#plan-move-${PLAN.id}`).disabled, true, 'filed plan disables Move to…');

  const wRunning = await openWith({ ...PLAN, state: 'running', live: { run: 1, kind: 'chat' } });
  assert.equal($(wRunning, `#plan-move-${PLAN.id}`).disabled, true, 'running plan disables Move to…');
});

function hostSnap(repos) {
  const d = full();
  d.panels.machine.data.repos = repos;
  d.panels.rules.data.repo = 'Workshop';
  d.panels.rules.data.repos = repos;
  d.panels.rules.data.others = Object.fromEntries(repos.filter((r) => r !== 'Workshop').map((r) => [r, { ...d.panels.rules.data, repo: r }]));
  return d;
}

test('steering away stops the previous project log even when both projects have the same plan ID', async () => {
  const w = v2({ query: '?tab=plan' });
  w.plansReply = reply([RUNNING]);
  deliver(w, hostSnap(['Workshop', 'Studio']));
  await settle();
  choose(w, '#plan-start-project', 'Workshop');
  $(w, `#plan-resume-${RUNNING.id}`).click();
  await settle();
  $(w, '#page-scope').click();
  $(w, '#steer [data-project="Studio"]').click();
  await settle();
  advance(w, 4000); await settle();
  assert.deepEqual(w.logAsks, [`api/plans/${RUNNING.id}/log?repo=Workshop&cursor=0`]);
  assert.equal($(w, '#plan-start-project').value, 'Studio', 'steering in the heading must select the saved list too');
  $(w, `#plan-resume-${RUNNING.id}`).click();
  await settle();
  assert.match(w.logAsks[1], /repo=Studio&cursor=0$/);
});

async function openStudioRunning(plan) {
  const w = v2({ query: '?tab=plan&project=Workshop' });
  w.listNow = [plan];
  w.plansReply = () => reply(w.listNow)();
  w.logReply = { events: [], cursor: 1, more: false };
  deliver(w, hostSnap(['Workshop', 'Studio']));
  await settle(); await settle();
  const scope = $(w, '#plan-scope');
  scope.value = 'Studio';
  scope.dispatchEvent(new w.Event('change', { bubbles: true }));
  await settle(); await settle();
  $(w, `#plan-resume-${plan.id}`).click();
  await settle(); await settle();
  return w;
}

// Bug it catches (follow-up of #3891): when view.missingHost made reading() false in readLog, readLog returned without
// clearing dr.live, so after the project returned and the run ended, followLive skipped that run and turnCannot kept
// refusing questions with "The planner is still writing its answer" until reload.
test('a running plan cleared by missingHost allows planner turns after the project returns and the run ends', async () => {
  const running = { ...RUNNING, live: { kind: 'chat', run: 2, alive: true, startedAt: new Date(Date.now() - 5000).toISOString() } };
  const w = await openStudioRunning(running);
  assert.deepEqual(w.logAsks, [`api/plans/${running.id}/log?repo=Studio&cursor=0`]);

  // Remove Studio from the host file and let readLog's timer fire while missingHost is true.
  next(w, hostSnap(['Workshop']));
  await settle(); await settle();
  assert.equal($(w, '.plan-head .plan-project-chip')?.textContent, 'Studio (not on this Board)');
  advance(w, 2000);
  await settle(); await settle();
  assert.equal(w.logAsks.length, 1, 'no log fetch runs while the project is missing from the host file');

  // Add Studio back and let the run finish.
  w.listNow = [{ ...running, state: 'done', planRev: 2, live: null }];
  next(w, hostSnap(['Workshop', 'Studio']));
  await settle(); await settle();
  advance(w, 2000);
  await settle(); await settle();
  assert.equal($(w, '.plan-head .plan-project-chip')?.textContent, 'Studio');

  const custom = $(w, '#plan-dec-custom');
  custom.value = 'Keep the compact layout';
  custom.dispatchEvent(new w.Event('input', { bubbles: true }));
  $(w, '#plan-apply').click();
  await settle();
  assert.doesNotMatch($(w, '#plan-bar')?.textContent || '', /still writing/i, 'turnCannot no longer blocks after missingHost clears dr.live');
  assert.ok($(w, '#plan-confirm'), 'Apply arms the planner turn confirmation once the run has ended');
});

// Bug it catches (follow-up of #3891): dropping dr.live on missingHost must preserve the saved log cursor and must not
// mark dr.ran, so if the project returns while the run is still active, followLive resumes reading /log from the saved
// cursor and clears dr.live when the end event arrives.
test('a running plan resumes log polling from its saved cursor when its project returns mid-run', async () => {
  const running = { ...RUNNING, live: { kind: 'chat', run: 2, alive: true, startedAt: new Date(Date.now() - 5000).toISOString() } };
  const w = await openStudioRunning(running);
  assert.deepEqual(w.logAsks, [`api/plans/${running.id}/log?repo=Studio&cursor=0`]);

  next(w, hostSnap(['Workshop']));
  await settle(); await settle();
  advance(w, 2000);
  await settle(); await settle();

  // Studio returns while run 2 is still active; the next log read should resume from cursor=1 and deliver end.
  w.logReply = { events: [{ run: 2, kind: 'end', state: 'done', reason: null }], cursor: 2, more: false };
  next(w, hostSnap(['Workshop', 'Studio']));
  await settle(); await settle();
  advance(w, 2000);
  await settle(); await settle();
  assert.deepEqual(w.logAsks, [
    `api/plans/${running.id}/log?repo=Studio&cursor=0`,
    `api/plans/${running.id}/log?repo=Studio&cursor=1`,
  ], 'followLive resumes /log from the saved cursor after missingHost clears dr.live');

  w.listNow = [{ ...running, state: 'done', planRev: 2, live: null }];
  advance(w, 2000);
  await settle(); await settle();
  const custom = $(w, '#plan-dec-custom');
  custom.value = 'Keep the compact layout';
  custom.dispatchEvent(new w.Event('input', { bubbles: true }));
  $(w, '#plan-apply').click();
  await settle();
  assert.doesNotMatch($(w, '#plan-bar')?.textContent || '', /still writing/i);
  assert.ok($(w, '#plan-confirm'));
});

// Bug it catches (#3905 D1): paint() in plan-page.js replaced .plan-studio via el.replaceChildren(studio) without
// saving/restoring window.scrollX/Y, so structural redraws on Brief, Draft, and File clamped scroll back to 0.
test('Plan paint() structural redraws preserve window.scrollX/Y on Brief, Draft, and File while scrollBar still reveals off-screen errors', async () => {
  const batch = [{ at: 1, title: 'Task 1', body: 'Body text', ui: false, mockupLines: null, mockupRanges: null, batchMockup: null, seen: 'none', section: null, approved: false, benefit: 'ok' }];
  const plan = { ...PLAN, batch, batchFresh: true };
  const w = v2({ query: '?tab=plan' });
  w.plansReply = reply([plan]);
  let sx = 0, sy = 0, clampOnReplace = false, clamped = 0;
  let barRect = { top: 40, bottom: 90 };
  const calls = [], intoView = [];
  Object.defineProperty(w, 'scrollX', { configurable: true, get: () => sx });
  Object.defineProperty(w, 'scrollY', { configurable: true, get: () => sy });
  w.scrollTo = (x, y) => { calls.push([x, y]); sx = x; sy = y; };
  const origReplace = w.Element.prototype.replaceChildren;
  const origRect = w.Element.prototype.getBoundingClientRect;
  const origIntoView = w.Element.prototype.scrollIntoView;
  w.Element.prototype.replaceChildren = function (...args) {
    if (clampOnReplace && this.closest?.('#panel-plan') && !this.matches?.('button, .af-why, .af-sum')) {
      sx = 0; sy = 0; clamped += 1;
    }
    return origReplace.apply(this, args);
  };
  w.Element.prototype.getBoundingClientRect = function () {
    if (this.id === 'plan-bar') return barRect;
    return origRect.call(this);
  };
  w.Element.prototype.scrollIntoView = function (opt) {
    if (this.id === 'plan-bar') intoView.push(opt);
    return origIntoView ? origIntoView.call(this, opt) : undefined;
  };
  const baseFetch = w.fetch;
  w.fetch = (url, opt) => {
    if (opt?.method === 'POST' && /^api\/plans\//.test(url)) {
      return Promise.resolve({ ok: false, status: 500, text: () => Promise.resolve('server exploded') });
    }
    return baseFetch(url, opt);
  };
  const assertRestored = (stage) => {
    assert.ok(clamped > 0, `${stage}: replaceChildren clamped scroll`);
    assert.equal(sx, 8, `${stage}: preserves window.scrollX`);
    assert.equal(sy, 360, `${stage}: preserves window.scrollY`);
    assert.deepEqual(calls.at(-1), [8, 360], `${stage}: calls window.scrollTo with saved coordinates`);
  };

  try {
    deliver(w, full());
    await settle(); await settle();
    assert.deepEqual(calls, [], 'at scroll (0, 0), initial Plan render never calls window.scrollTo');

    // Brief: structural redraw clamps and restores scroll.
    sx = 8; sy = 360; calls.length = 0; clamped = 0; clampOnReplace = true;
    $(w, '#plan-src-issue').click();
    await settle();
    assertRestored('Brief');

    // No scrollTo when redraw does not move scroll.
    clampOnReplace = false; calls.length = 0;
    $(w, '#plan-src-prompt').click();
    await settle();
    assert.deepEqual(calls, [], 'Brief: does not call window.scrollTo when scroll did not move');

    // Open plan and switch to Draft & Review; trigger a structural redraw via planRev bump.
    $(w, `#plan-resume-${plan.id}`).click();
    await settle(); await settle();
    $(w, '#plan-document').click();
    await settle();
    sx = 8; sy = 360; calls.length = 0; clamped = 0; clampOnReplace = true;
    w.plansReply = reply([{ ...plan, planRev: 2 }]);
    advance(w, 30000);
    await settle(); await settle();
    assertRestored('Draft & review');

    // Switch to Preflight & File; trigger a structural redraw via planRev bump.
    clampOnReplace = false;
    $(w, '#plan-file-step').click();
    await settle();
    sx = 8; sy = 360; calls.length = 0; clamped = 0; clampOnReplace = true;
    w.plansReply = reply([{ ...plan, planRev: 3 }]);
    advance(w, 30000);
    await settle(); await settle();
    assertRestored('Preflight & file');

    // On-screen fresh error banner keeps restored scroll and does not call scrollIntoView.
    sx = 8; sy = 360; calls.length = 0; clamped = 0; intoView.length = 0;
    barRect = { top: 40, bottom: 90 };
    $(w, '#plan-preflight').click();
    await settle(); await settle();
    assert.match($(w, '#plan-bar')?.textContent || '', /server exploded/, 'fresh error banner rendered');
    assert.equal(sy, 360, 'on-screen fresh error banner preserves restored scrollY');
    assert.deepEqual(intoView, [], 'on-screen fresh error banner does not call scrollIntoView');

    // Off-screen fresh error banner still calls scrollIntoView after restoring scroll.
    barRect = { top: -120, bottom: -40 };
    const dismiss = $(w, '#plan-note-dismiss');
    if (dismiss) dismiss.click();
    await settle();
    intoView.length = 0;
    sx = 8; sy = 360; calls.length = 0; clamped = 0;
    $(w, '#plan-preflight').click();
    await settle(); await settle();
    assert.match($(w, '#plan-bar')?.textContent || '', /server exploded/, 'second fresh error banner rendered');
    assert.deepEqual(intoView.map((o) => ({ block: o.block })), [{ block: 'nearest' }], 'off-screen fresh error banner calls scrollIntoView');
  } finally {
    w.Element.prototype.replaceChildren = origReplace;
    w.Element.prototype.getBoundingClientRect = origRect;
    w.Element.prototype.scrollIntoView = origIntoView;
  }
});

// Bug it catches (#3903): Edit limit beside Plan spend must save a new planusd via POST /budget without resuming.
test('Edit limit opens budget modal, supports quick-add buttons, and posts /budget without resuming', async () => {
  const plan = { ...PLAN, planRev: 2, spent: 0.12, planusd: 5, state: 'done' };
  const w = await onPlan([plan]);
  const posts = [], fetch = w.fetch;
  w.fetch = (url, opt) => {
    if (opt?.method !== 'POST' || !/^api\/plans\//.test(url)) return fetch(url, opt);
    posts.push({ url, body: JSON.parse(opt.body) });
    w.listNow = [{ ...plan, planRev: 3, planusd: 20 }];
    return Promise.resolve({ ok: true, status: 200, text: async () => 'conveyor: plan: budget updated' });
  };
  const edit = $(w, '#plan-budget-edit');
  assert.ok(edit && edit.textContent === 'Edit limit', 'Edit limit button sits beside Plan spend');
  assert.equal(edit.disabled, false);
  edit.click();
  const dialog = $(w, '#plan-budget-dialog');
  assert.ok(dialog?.open, 'budget dialog opens');
  assert.equal($(w, '#plan-budget-heading').textContent, 'Edit cost limit');
  assert.equal($(w, '#plan-budget-input').value, '5');
  assert.equal($(w, '#plan-budget-save').textContent, 'Save limit');
  $(w, '#plan-budget-add-5').click();
  $(w, '#plan-budget-add-10').click();
  assert.equal($(w, '#plan-budget-input').value, '20');
  $(w, '#plan-budget-save').click();
  await settle(); await settle();
  assert.deepEqual(posts, [{ url: `api/plans/${plan.id}/budget`, body: { repo: 'sample', rev: 2, usd: 20 } }]);
  assert.equal($(w, '#plan-budget-dialog'), null, 'dialog closes after saving');
  assert.match($(w, '.plan-tools .fact-measure .fact-value').textContent, /\$20\.00/);
  assert.match($(w, '#plan-bar').textContent, /updated to \$20\.00/i);
});

// Bug it catches (#3903): a capped plan hit a dead-end bar instead of prompting to raise the limit, saving /budget,
// refreshing planRev, and auto-resuming an unanswered turn with any changed Planner seat.
test('Raise limit & continue validates above spend, posts /budget, refreshes, and resumes on changed Planner seat', async () => {
  const capped = { ...PLAN, planRev: 3, spent: 5.12, planusd: 5, state: 'refused', reason: 'budget reached' };
  const w = await onPlan([capped]);
  const posts = [], fetch = w.fetch;
  w.logReply = { events: [{ run: 2, kind: 'end', state: 'done' }], cursor: 1 };
  w.fetch = (url, opt) => {
    if (opt?.method !== 'POST' || !/^api\/plans\//.test(url)) return fetch(url, opt);
    const body = JSON.parse(opt.body);
    posts.push({ url, body });
    if (url.endsWith('/budget')) {
      w.listNow = [{ ...capped, planRev: 4, planusd: body.usd, state: 'refused' }];
      return Promise.resolve({ ok: true, status: 200, text: async () => 'conveyor: plan: budget updated' });
    }
    w.listNow = [{ ...capped, planRev: 5, planusd: 16, state: 'running', run: 2 }];
    return Promise.resolve({ ok: true, status: 202, text: async () => `{"plan":"${capped.id}","run":2,"runId":"${capped.id}.2"}` });
  };
  assert.match($(w, '#plan-bar').textContent, /Cost limit reached/);
  assert.match($(w, '#plan-bar').textContent, /\$5\.12 spent of \$5\.00/);
  assert.equal($(w, '#plan-at-cap').textContent, 'New plan');
  const effort = $(w, '#plan-planner-effort');
  effort.value = 'medium';
  effort.dispatchEvent(new w.Event('change', { bubbles: true }));
  $(w, '#plan-budget-continue').click();
  const dialog = $(w, '#plan-budget-dialog');
  assert.ok(dialog?.open);
  assert.equal($(w, '#plan-budget-heading').textContent, "Raise this plan's cost limit and continue?");
  assert.equal($(w, '#plan-budget-input').value, '11');
  assert.match(dialog.textContent, /claude · claude-opus-5-5 · medium/);

  // Entering a limit at or below current spend shows an alert and posts nothing.
  const input = $(w, '#plan-budget-input');
  input.value = '5.12';
  input.dispatchEvent(new w.Event('input', { bubbles: true }));
  $(w, '#plan-budget-save').click();
  await settle();
  assert.match($(w, '#plan-budget-dialog [role="alert"]').textContent, /above.*\$5\.12/);
  assert.deepEqual(posts, []);

  // Raising above spend posts /budget, refreshes planRev to 4, then resumes with the changed Planner seat.
  const retryInput = $(w, '#plan-budget-input');
  retryInput.value = '11';
  retryInput.dispatchEvent(new w.Event('input', { bubbles: true }));
  $(w, '#plan-budget-add-5').click();
  assert.equal($(w, '#plan-budget-input').value, '16');
  $(w, '#plan-budget-save').click();
  await settle(); await settle(); await settle();
  assert.deepEqual(posts, [
    { url: `api/plans/${capped.id}/budget`, body: { repo: 'sample', rev: 3, usd: 16 } },
    { url: `api/plans/${capped.id}/resume`, body: { repo: 'sample', rev: 4, seat: { cli: 'claude', model: 'claude-opus-5-5', effort: 'medium' } } },
  ]);
  assert.equal($(w, '#plan-budget-dialog'), null);
});

// Bug it catches (#3903): a failed /budget POST must keep the dialog open with an error and never resume;
// a capped non-resumable (done) plan must save the new limit without posting /resume.
test('Raise limit & continue keeps dialog open on /budget error and skips /resume when plan is done', async () => {
  const capped = { ...PLAN, planRev: 1, spent: 5, planusd: 5, state: 'done' };
  const w = await onPlan([capped]);
  const posts = [], fetch = w.fetch;
  let failBudget = true;
  w.fetch = (url, opt) => {
    if (opt?.method !== 'POST' || !/^api\/plans\//.test(url)) return fetch(url, opt);
    const body = JSON.parse(opt.body);
    posts.push({ url, body });
    if (failBudget) return Promise.resolve({ ok: false, status: 409, text: async () => 'stale planRev' });
    w.listNow = [{ ...capped, planRev: 2, planusd: body.usd, state: 'done' }];
    return Promise.resolve({ ok: true, status: 200, text: async () => 'conveyor: plan: budget updated' });
  };
  $(w, '#plan-budget-continue').click();
  $(w, '#plan-budget-save').click();
  await settle(); await settle();
  assert.ok($(w, '#plan-budget-dialog')?.open, 'dialog stays open when /budget fails');
  assert.match($(w, '#plan-budget-dialog [role="alert"]').textContent, /stale planRev/);
  assert.equal(posts.length, 1);

  failBudget = false;
  $(w, '#plan-budget-save').click();
  await settle(); await settle();
  assert.deepEqual(posts.map((p) => p.url), [`api/plans/${capped.id}/budget`, `api/plans/${capped.id}/budget`]);
  assert.equal($(w, '#plan-budget-dialog'), null);
  assert.match($(w, '#plan-bar').textContent, /updated to \$10\.00/i);
});

// Bug it catches (#3903): Edit limit and Raise limit & continue must stay disabled while running or read-only.
test('Edit limit and Raise limit & continue are disabled while running or read-only', async () => {
  const w = await onPlan([{ ...RUNNING, spent: 5, planusd: 5 }]);
  assert.equal($(w, '#plan-budget-edit').disabled, true, 'Edit limit disabled while running');
  assert.equal($(w, '#plan-budget-continue').disabled, true, 'Raise limit & continue disabled while running');

  const ro = v2({ query: '?tab=plan' });
  ro.plansReply = () => ({ ok: true, status: 200, headers: { get: (k) => (k === 'X-Plan-Access' ? 'read' : null) },
    json: () => Promise.resolve([{ ...PLAN, spent: 5, planusd: 5, state: 'refused' }]) });
  deliver(ro, full());
  await settle(); await settle();
  $(ro, '.saved-card .btn-primary').click();
  await settle(); await settle();
  assert.equal($(ro, '#plan-budget-edit').disabled, true, 'Edit limit disabled in read-only mode');
  assert.equal($(ro, '#plan-budget-continue').disabled, true, 'Raise limit & continue disabled in read-only mode');
});

// Bug it catches (#4645 slice 1): Rename and Edit limit dialogs showed no ACT_FEEDBACK progress or lost entered text/toast detail.
test('Rename and Edit limit show action-specific ACT_FEEDBACK progress, retain values on refusal, and toast on close', async () => {
  const plan = { ...PLAN, title: 'Original plan', planRev: 2, spent: 1, planusd: 5 };
  const w = await onPlan([plan]);
  const fetch = w.fetch;
  let releasePost;
  w.fetch = (url, opt) => {
    if (opt?.method !== 'POST' || !/^api\/plans\//.test(url)) return fetch(url, opt);
    return new Promise((res) => { releasePost = res; });
  };
  $(w, `#plan-rename-${plan.id}`).click();
  const input = $(w, 'dialog input');
  input.value = 'Updated name';
  const saveName = $(w, '#plan-save-name');
  saveName.click();
  assert.ok(saveName.classList.contains('is-run'));
  assert.equal(saveName.textContent, 'Saving');
  releasePost({ ok: false, status: 409, text: async () => 'Name already used' });
  await settle();
  assert.equal($(w, 'dialog input').value, 'Updated name', 'refused rename keeps typed name');
  assert.equal(saveName.textContent, 'Try again');
  assert.match($(w, 'dialog [role="alert"]').textContent, /Name already used/);
  saveName.click();
  w.listNow = [{ ...plan, name: 'Updated name', planRev: 3 }];
  releasePost({ ok: true, status: 200, text: async () => 'ok' });
  await settle(); await settle();
  assert.equal(w.document.querySelector('dialog'), null, 'rename dialog closes on success');
  assert.match($(w, '#toast-stack .toast.ok').textContent, /Saved.*Renamed to "Updated name"/s);

  // Edit limit suppresses bare Working… chip while saving through ACT_FEEDBACK.
  $(w, '#plan-budget-edit').click();
  $(w, '#plan-budget-add-5').click();
  $(w, '#plan-budget-save').click();
  assert.ok($(w, '#plan-budget-save').classList.contains('is-run'));
  assert.equal($(w, '#plan-budget-save').textContent, 'Saving');
  assert.doesNotMatch($(w, '#plan-bar').textContent, /Working…/, 'no bare Working… chip during Edit limit save');
  w.listNow = [{ ...plan, name: 'Updated name', planRev: 4, planusd: 10 }];
  releasePost({ ok: true, status: 200, text: async () => 'ok' });
  await settle(); await settle();
  assert.equal($(w, '#plan-budget-dialog'), null);
  const toasts = Array.from(w.document.querySelectorAll('#toast-stack .toast.ok'));
  assert.match(toasts.at(-1).textContent, /Limit saved.*\$10\.00/s);
});

// Bug it catches (E3, E7, E9): dismissing failed/lost Rename/Move/Edit-limit dialogs left stale ACT_FEEDBACK state,
// archiving from More showed a bare Working… chip with no running toast, and local validation after a 409 in Edit limit
// showed both the validation error and the stale server refusal at once.
test('Plan dialogs clear failed/lost feedback on dismiss or local error, and More Archive shows toast instead of Working…', async () => {
  const plan = { ...PLAN, title: 'Open plan', planRev: 2, spent: 1, planusd: 5 };
  const w = await onPlan([plan]);
  const fetch = w.fetch;
  let releasePost;
  w.fetch = (url, opt) => {
    if (opt?.method !== 'POST' || !/^api\/plans\//.test(url)) return fetch(url, opt);
    return new Promise((res) => { releasePost = res; });
  };

  // E3: failed Rename cleared when user clicks Cancel.
  $(w, `#plan-rename-${plan.id}`).click();
  $(w, 'dialog input').value = 'New name';
  $(w, '#plan-save-name').click();
  releasePost({ ok: false, status: 409, text: async () => 'Rename conflict' });
  await settle();
  assert.equal(w.ACT_FEEDBACK.stateOf(`plan:sample:${plan.id}:rename:dlg`)?.phase, 'bad');
  $(w, '#plan-cancel').click();
  assert.equal(w.ACT_FEEDBACK.stateOf(`plan:sample:${plan.id}:rename:dlg`), null, 'Cancel clears failed rename state');

  // E9: local validation error after server refusal clears stale ACT_FEEDBACK state.
  $(w, '#plan-budget-edit').click();
  $(w, '#plan-budget-add-5').click();
  $(w, '#plan-budget-save').click();
  releasePost({ ok: false, status: 409, text: async () => 'Revision conflict' });
  await settle();
  assert.equal(w.ACT_FEEDBACK.stateOf(`plan:sample:${plan.id}:budget`)?.phase, 'bad');
  const bIn = $(w, '#plan-budget-input');
  bIn.value = '0';
  bIn.dispatchEvent(new w.Event('input'));
  $(w, '#plan-budget-save').click();
  assert.equal(w.ACT_FEEDBACK.stateOf(`plan:sample:${plan.id}:budget`), null, 'local validation error clears stale refusal state');
  const alerts = $(w, '#plan-budget-dialog').querySelectorAll('[role="alert"]');
  assert.equal(alerts.length, 1, 'only one alert renders after local validation error');
  assert.doesNotMatch(alerts[0].textContent, /Revision conflict/);

  // E3: lost Edit limit cleared when user clicks Cancel.
  const bIn2 = $(w, '#plan-budget-input');
  bIn2.value = '12';
  bIn2.dispatchEvent(new w.Event('input'));
  $(w, '#plan-budget-save').click();
  releasePost({ ok: false, status: 502, text: async () => 'bad gateway' });
  await settle(); await settle();
  assert.equal(w.ACT_FEEDBACK.stateOf(`plan:sample:${plan.id}:budget`)?.phase, 'lost');
  $(w, '#plan-cancel').click();
  assert.equal(w.ACT_FEEDBACK.stateOf(`plan:sample:${plan.id}:budget`), null, 'Cancel clears lost budget state');

  // E7: Archive from More popover shows Archiving toast and suppresses bare Working… chip in #plan-bar.
  $(w, '#plan-header-more').click();
  $(w, `#plan-archive-${plan.id}`).click();
  await settle();
  assert.doesNotMatch($(w, '#plan-bar').textContent, /Working…/, 'no bare Working… chip while archiving from More');
  assert.match($(w, '#toast-stack .toast.run')?.textContent || '', /Archiving/, 'Archiving toast appears when popover closes');
  w.listNow = [{ ...plan, planRev: 3, archivedAt: PLAN.updated }];
  releasePost({ ok: true, status: 200, text: async () => 'archived' });
  await settle(); await settle();
  assert.match(Array.from(w.document.querySelectorAll('#toast-stack .toast.ok')).at(-1).textContent, /Archived/);
});

// Bug it catches (#4645 E12): live-run banner updates replaced Stop with an unpainted button when live.usd changed,
// and rebar() replaced #plan-bar without re-syncing ACT_FEEDBACK retry state on Retry last turn.
test('live-run banner poll keeps Stopping feedback on Stop and closing a note keeps Try again on Retry', async () => {
  const liveRun = {
    ...RUNNING,
    live: { kind: 'plan', run: 2, startedAt: '2026-12-08T05:00:00Z', alive: true, lastOutputAt: '2026-12-08T05:00:10Z', usd: 0.10, activity: 'Reading repo' },
  };
  const w = await onPlan([liveRun]);
  const origFetch = w.fetch;
  let releaseStop;
  w.fetch = (url, opt) => {
    if (opt?.method === 'POST' && url.endsWith('/stop')) {
      return new Promise((resolve) => { releaseStop = resolve; });
    }
    return origFetch(url, opt);
  };
  const stopBtn = $(w, '.run-banner button');
  stopBtn.click();
  await settle();
  assert.equal($(w, '.run-banner button').getAttribute('aria-busy'), 'true');
  assert.match($(w, '.run-banner button').textContent, /Stopping/);
  assert.ok($(w, '.run-banner button').querySelector('.af-ring'));

  // Next poll changes live.usd (same renderSig, enters patchLive -> patchBanners).
  w.listNow = [{ ...liveRun, live: { ...liveRun.live, usd: 0.25 } }];
  advance(w, 2000);
  await settle(); await settle();
  const polledStop = $(w, '.run-banner button');
  assert.equal(polledStop.getAttribute('aria-busy'), 'true', 'patchBanners keeps aria-busy on Stop');
  assert.match(polledStop.textContent, /Stopping/, 'patchBanners keeps Stopping label');
  assert.ok(polledStop.querySelector('.af-ring'), 'patchBanners keeps .af-ring spinner');

  releaseStop({ ok: true, status: 200, text: async () => 'Stopped' });
  await settle(); await settle();

  // Closing the error note after a failed Retry triggers rebar() and must keep Try again on Retry.
  const stoppedPlan = { ...PLAN, state: 'stopped', run: 2, planRev: 4, reason: 'stopped by user' };
  const wRetry = await onPlan([stoppedPlan]);
  const origRetryFetch = wRetry.fetch;
  wRetry.fetch = (url, opt) => {
    if (opt?.method === 'POST' && url.endsWith('/resume')) {
      return Promise.resolve({ ok: false, status: 409, text: async () => 'Retry refused' });
    }
    return origRetryFetch(url, opt);
  };
  $(wRetry, `#plan-rerun-${stoppedPlan.id}`).click();
  $(wRetry, '#plan-confirm').click();
  await settle(); await settle();
  assert.equal($(wRetry, `#plan-rerun-${stoppedPlan.id}`).textContent, 'Try again');
  $(wRetry, '#plan-note-close').click();
  assert.equal($(wRetry, `#plan-rerun-${stoppedPlan.id}`).textContent, 'Try again', 'rebar() keeps Try again after closing note');
});

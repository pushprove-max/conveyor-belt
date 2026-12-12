// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Plan destination (parts/plan-page.js): the plan the stepper shows once Start plan is taken.
// Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { deliver, next, settle, full, cases, advance, seen, cssAt, $ } from './dashboard-view.helpers.mjs';
import { v2, key, resizeTo } from './dashboard-view.ct2-helpers.mjs';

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
    if (!opt || !/^api\/plans(\/|$)/.test(url)) return fetch(url, opt);
    w.planPosts.push(url);
    w.plansReply = reply([PLAN, started]);  // the list as the host reads it after the start, the tie sorted against it
    return Promise.resolve({ ok: true, status: 202, text: () => Promise.resolve(`{"plan":"${started.id}","run":1,"runId":"${started.id}.1"}`) });
  };
  deliver(w, d);
  await settle(); await settle();
  $(w, '#plan-new').click();
  const choose = (id, label) => {
    const menu = $(w, id);
    menu.value = [...menu.options].find((o) => o.textContent === label).value;
    menu.dispatchEvent(new w.Event('change', { bubbles: true }));
  };
  choose('#plan-project', 'Studio');
  await settle(); await settle();
  assert.equal($(w, '#plan-brief').value, '', 'the other project has its own form');
  choose('#plan-project', 'Workshop');
  await settle(); await settle();
  choose('#plan-planner-model', 'Claude · claude-opus-5-5');
  choose('#plan-planner-effort', 'medium');
  const brief = $(w, '#plan-brief');
  brief.value = 'Add a retry list';
  brief.dispatchEvent(new w.Event('input', { bubbles: true }));
  assert.equal($(w, '#plan-start').textContent, 'Check & start');
  $(w, '#plan-start').click();
  assert.match($(w, 'dialog.plan-confirm').textContent, /Workshop.*claude-opus-5-5 · medium.*Add a retry list.*\$5\.00/s);
  assert.deepEqual(w.planPosts, []);
  $(w, '#plan-confirm').click();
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
    if (!opt || !/^api\/plans(\/|$)/.test(url)) return fetch(url, opt);
    w.planPosts.push(url);
    const id = /^api\/plans\/([0-9a-f]{12})\//.exec(url)[1];
    return Promise.resolve({ ok: true, status: 202, text: () => Promise.resolve(`{"plan":"${id}","run":2,"runId":"${id}.2"}`) });
  };
  deliver(w, d);
  await settle(); await settle();
  $(w, '.plan-resume-row .btn').click();
  await settle(); await settle();
  return w;
}
const log = (w) => $(w, '#plan-chat-log').textContent;

// Bug it catches: the chat was one log for the project, so a plan opened from Saved plans showed the newest plan's
// question and answer under its own name. Each plan's chat shows its own lines only, and they come back with it.
test('a plan opened from Saved plans shows its own chat, not the plan in view before it', async () => {
  const w = await page();
  w.logReply = { events: [{ run: 2, kind: 'text', text: 'Keep the queue in files.' }, { run: 2, kind: 'end', state: 'done', reason: null }], cursor: 3, more: false };
  await chat(w, 'Where is the queue kept?');
  assert.deepEqual(w.planPosts, [`api/plans/${PLAN.id}/step`]);
  assert.match(log(w), /Where is the queue kept\?/);
  assert.match(log(w), /Keep the queue in files\./);
  $(w, '#plan-back').click();
  $(w, `#plan-resume-${OLDER.id}`).click();
  assert.match($(w, '#plan-chat .cli-title').textContent, /Plan chat · Plan ba9876543210/);
  assert.doesNotMatch(log(w), /Where is the queue kept|Keep the queue in files/, 'the newest plan\'s talk is not under the older plan');
  $(w, '#plan-prev').click();
  $(w, `#plan-resume-${PLAN.id}`).click();
  assert.match(log(w), /Where is the queue kept\?[\s\S]*Keep the queue in files\./, 'the newest plan\'s talk comes back with it');
});

// Bug it catches: the chat showed only the lines said since the page loaded, so a plan resumed after a reload had an
// empty chat. Its saved talk (GET api/plans/<id>/talk) comes first, read once a plan; a turn sent here before that
// read answers is not shown twice, and a message of another shape is left out.
test('a plan resumed after a reload shows its saved talk, once', async () => {
  let answer;
  const pending = new Promise((res) => { answer = res; });
  const saved = { [PLAN.id]: pending, [OLDER.id]: { messages: [{ run: 1, role: 'user', text: 'Plan the logout.' }, { run: 1, role: 'assistant', text: 'One decision: where it goes.' }, { run: 'x', role: 'user', text: 'Not a message.' }] } };
  const w = await page(full(), (url) => saved[/^api\/plans\/([0-9a-f]{12})\//.exec(url)[1]]);
  await chat(w, 'Where is the queue kept?');  // run 2 of PLAN, sent while its saved talk is still being read
  answer({ messages: [{ run: 1, role: 'user', text: 'Plan the queue.' }, { run: 1, role: 'assistant', text: 'Two options.' }, { run: 2, role: 'user', text: 'Where is the queue kept?' }] });
  await settle(); await settle();
  assert.match(log(w), /Plan the queue\.[\s\S]*Two options\.[\s\S]*Where is the queue kept\?/);
  assert.equal(log(w).split('Where is the queue kept?').length, 2, 'the turn sent here shows once');
  $(w, '#plan-back').click();
  $(w, `#plan-resume-${OLDER.id}`).click();
  await settle(); await settle();
  assert.match(log(w), /Plan the logout\.[\s\S]*One decision: where it goes\./);
  assert.doesNotMatch(log(w), /Not a message|Plan the queue/);
  $(w, '#plan-prev').click();
  $(w, `#plan-resume-${PLAN.id}`).click();
  await settle();
  assert.equal(log(w).split('Two options.').length, 2, 'opened again, the saved talk is not added again');
  assert.deepEqual(w.talkAsks.map((u) => /plans\/(\w+)\//.exec(u)[1]).sort(), [PLAN.id, OLDER.id].sort(), 'one read a plan');
});

// Line v typed in the chat (an input event), and sent with Enter when send.
async function chat(w, v, send = true) {
  const f = $(w, '#plan-chat-input');
  f.value = v; f.dispatchEvent(new w.Event('input', { bubbles: true }));
  if (send) {
    key(w, 'Enter', f);
    if ($(w, '#plan-confirm-title')?.textContent === 'Message') $(w, '#plan-confirm').click();
    await settle(); await settle();
  }
}

// Bug it catches: /stop armed a stop of the run the chat followed, of whatever plan, so with plan A still answering
// and plan B opened from Saved plans, /stop in B's chat sent A's id and rev and stopped A.
test('/stop in an opened plan\'s chat never arms a stop of the plan still answering', async () => {
  const w = await page();
  await chat(w, 'Where is the queue kept?');  // no log event comes: the turn of PLAN stays live
  assert.deepEqual(w.planPosts, [`api/plans/${PLAN.id}/step`]);
  $(w, '#plan-back').click();
  $(w, `#plan-resume-${OLDER.id}`).click();
  await chat(w, '/stop');
  assert.ok(!$(w, '#plan-confirm'), 'no stop is armed');
  assert.match(log(w), /No run of plan ba9876543210 is running\./);
  assert.deepEqual(w.planPosts, [`api/plans/${PLAN.id}/step`], 'nothing more is sent');
});

// Bug it catches: the chat text typed and not sent was one for the project, so it followed the operator into a plan
// opened after it, and Enter there sent it to that plan's planner, a paid turn.
test('an unsent chat line stays with its plan when another plan is opened', async () => {
  const w = await page();
  await chat(w, 'Half a question', false);
  $(w, '#plan-back').click();
  $(w, `#plan-resume-${OLDER.id}`).click();
  assert.equal($(w, '#plan-chat-input').value, '', 'the older plan\'s chat starts empty');
  key(w, 'Enter', $(w, '#plan-chat-input'));
  await settle();
  assert.deepEqual(w.planPosts, [], 'nothing goes to the older plan\'s planner');
  $(w, '#plan-prev').click();
  $(w, `#plan-resume-${PLAN.id}`).click();
  assert.equal($(w, '#plan-chat-input').value, 'Half a question', 'the text comes back with its plan');
});

// Bug it catches: the record menu was drawn once for the project in view, so an issue closed (gone from the next
// snapshot's Rules part) was still offered until another action drew the page again.
test('a new snapshot redraws the record menu while Plan stays open, and keeps the brief typed', async () => {
  const d = full();
  d.panels.rules.data.open = { count: 1, issues: [{ repo: 'sample', issue: 41, title: 'Slow release note scan', labels: [] }] };
  const w = await page(d);
  $(w, '#plan-back').click();
  $(w, '#plan-new').click();
  $(w, '#plan-src-issue').click();
  const brief = $(w, '#plan-brief');
  brief.value = 'Half a brief'; brief.dispatchEvent(new w.Event('input', { bubbles: true }));
  const d2 = JSON.parse(JSON.stringify(d));
  d2.panels.rules.data.open = { count: 1, issues: [{ repo: 'sample', issue: 42, title: 'Flaky lock test', labels: [] }] };
  next(w, d2);
  await settle(); await settle();
  assert.deepEqual(Array.from($(w, '#plan-record').options, (o) => o.textContent), ['Pick a record', '#42 Flaky lock test'], 'issue 41 closed, 42 opened');
  assert.equal($(w, '#plan-brief').value, 'Half a brief');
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
  $(w, '.plan-resume-row .btn').click();
  await settle(); await settle();
  return w;
}
const reads = (w) => w.plansAsks.length;
const RUNNING = { ...PLAN, state: 'running', run: 2, decisions: [{ id: 'D-01', title: 'Store', options: [{ id: 'A', name: 'Files' }, { id: 'B', name: 'SQLite' }] }] };

// Bug it catches: a run's end event drew the page from the list it had and did not read it again, so the plan's state,
// its stages and a decision the run saved stayed old until a draw of the Board read the list, up to 45 seconds later.
test('the end event of a run reads the plan list again, and stage 2 shows the decision that read holds', async () => {
  const w = await onPlan([RUNNING]);
  $(w, '#plan-stage-2').click();
  assert.doesNotMatch($(w, '.plan-decisions').textContent, /Pager/);
  w.listNow = [{ ...RUNNING, state: 'done', planRev: 2, decisions: [...RUNNING.decisions, { id: 'D-02', title: 'Pager', options: [{ id: 'A', name: 'Pages' }, { id: 'B', name: 'Scroll' }] }] }];
  w.logReply = { events: [{ run: 2, kind: 'end', state: 'done', reason: null }], cursor: 4, more: false };
  const n = reads(w);
  advance(w, 2000);  // the log's next read (LOG_MS), which holds the end event; the list's own timer is not due yet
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
    if (!opt) return fetch(url, opt);
    posts.push(url);
    return Promise.resolve({ ok: true, status: 200, text: () => Promise.resolve('conveyor: plan: the decision stored') });
  };
  const pickB = async () => { $(w, '#plan-stage-2').click(); $(w, '#plan-opt-B').click(); await settle(); await settle(); };
  const open = (id) => { $(w, '#plan-prev').click(); $(w, `#plan-resume-${id}`).click(); };  // Saved plans, then plan id
  w.plansReply = () => ({ ok: false, status: 504, text: () => Promise.resolve('') });
  await pickB();
  open(OLDER.id); await pickB();
  assert.ok($(w, '#plan-opt-B').disabled);
  assert.deepEqual(posts, [`api/plans/${PLAN.id}/pick`], 'only the first pick used current data');
  open(PLAN.id); $(w, '#plan-stage-2').click(); $(w, '#plan-send-choices').click(); await settle();
  assert.deepEqual(posts.filter((u) => /\/step$/.test(u)), [], 'no turn naming the first plan\'s old option A');
  assert.ok($(w, '#plan-send-choices').disabled);
});

test('Saved plans isolates projects and opens each title, Open and both blank forms without a write', async () => {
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
  const click = (label) => [...w.document.querySelectorAll('.plan-resume button')].find((b) => b.textContent === label).click();
  // A failed Rules read must not strand the user in Studio.
  for (const repo of ['Studio', 'Workshop', 'Studio', 'Empty project']) {
    const project = $(w, '#plan-project');
    project.value = repo;
    project.dispatchEvent(new w.Event('change', { bubbles: true }));
    await settle(); await settle();
    if (repo === 'Studio') assert.ok(w.partAsks.includes('part?repo=Studio&tab=rules'));
    assert.equal(w.location.href, address, 'the global filter stays put');
    assert.equal($(w, '#plan-project').value, repo);
    if (!available) {
      assert.equal($(w, '#plan-retry').textContent, 'Retry list');
      available = true;
      continue;
    }
    assert.equal($(w, '#plan-resume-name').textContent, `Saved plans ${rows[repo].length}`);
    assert.deepEqual(Array.from(w.document.querySelectorAll('.plan-resume-row .plan-title'), (b) => b.textContent), rows[repo].map((p) => p.title));
    for (const p of rows[repo]) {
      for (const label of p.title === names[0] ? [p.title, 'Open →'] : [p.title]) {
        click(label);
        assert.equal($(w, '.plan-head .plan-title').textContent, p.title);
        assert.ok($(w, '.plan-head').textContent.includes(p.id));
        assert.ok($(w, '.plan-decisions'));
        $(w, '#plan-back').click();
      }
    }
    if (repo === 'Studio') continue;
    click(rows[repo].length ? '+ New plan' : 'New plan');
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
  const all = () => $(w, '#plan-filter-All').textContent;
  assert.equal(all(), 'All', 'a pending first read showed a false zero');
  await settle(); await settle();
  const failed = () => {
    assert.match($(w, '.plan-resume').textContent, /Could not read plans/);
    assert.doesNotMatch($(w, '.plan-resume').textContent, /No saved plans yet/);
    assert.ok($(w, '#plan-new').disabled);
  };
  failed();
  assert.equal(all(), 'All', 'a failed first read showed a false zero');
  w.plansReply = reply([PLAN]);
  $(w, '#plan-retry').click();
  await settle(); await settle();
  assert.equal(reads(w), 2);
  assert.ok($(w, `#plan-resume-${PLAN.id}`));
  w.plansReply = reply(null);
  advance(w, 30000); await settle(); await settle();
  failed();
  assert.equal(all(), 'All 1', 'a failed refresh keeps the last known count');
  assert.ok($(w, `#plan-resume-${PLAN.id}`));
  w.plansReply = () => ({ ...reply([DECIDED])(), headers: new Map([['X-Plan-Access', 'read']]) });
  $(w, '#plan-retry').click();
  await settle(); await settle();
  assert.match($(w, '.plan-resume').textContent, /Read only/);
  assert.ok($(w, '#plan-new').disabled);
  $(w, `#plan-resume-${DECIDED.id}`).click();
  // Read-only members can still navigate decisions and close chat.
  assert.ok($(w, '#plan-chat-input').disabled);
  $(w, '#plan-dec-2').click();
  assert.equal($(w, '#plan-dec-2').getAttribute('aria-current'), 'step');
  assert.ok($(w, '#plan-opt-A').disabled);
  $(w, '#plan-dec-1').click();
  $(w, '#plan-dec-next').click();
  assert.equal($(w, '#plan-dec-2').getAttribute('aria-current'), 'step');
  $(w, '#plan-show-chat').click();
  assert.ok($(w, '#plan-chat').open);
  $(w, '#plan-chat-toggle').click();
  assert.ok(!$(w, '#plan-chat').open);
});

// Bug it catches: the page had no timer of its own, so a running plan, review or filing showed old data for 30 to 45
// seconds; or a timer that read every 5 seconds once each had ended, or read the list while the document was hidden.
test('the plan list is read every 5 s while a plan runs, every 30 s once none does, and not while hidden', async () => {
  const w = await onPlan([RUNNING]);
  w.listNow = [PLAN, OLDER];  // the run ends: the next read holds no plan running
  let n = reads(w);
  advance(w, 5000); await settle(); await settle();
  assert.equal(reads(w) - n, 1, 'a plan runs: 5 s make 1 read');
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
const TALK = { messages: [{ run: 1, role: 'user', text: 'Plan it.' }, { run: 1, role: 'assistant', text: 'Two decisions.', usd: 0.06 },
  { run: 2, role: 'user', text: 'More.' }, { run: 2, role: 'assistant', text: 'Done.', usd: 0.10 }] };

test('long names and four choices wrap without losing the comparison, note or return path on refresh', async () => {
  const options = [
    { id: 'A', name: 'Above the list', summary: 'The active filter stays visible.', cons: 'Uses one row.' },
    { id: 'B', name: 'In a menu', summary: 'Leaves room for more cards.', cons: 'A filter can be easy to miss.' },
    { id: 'C', name: 'Beside the count', summary: 'Shows why the count changed.', cons: 'Wraps on a phone.' },
    { id: 'D', name: 'Below the list', summary: 'Keeps the header short.', cons: 'Needs a scroll.' },
  ];
  const second = { id: 'D2', title: 'Where should Clear filter go?', chosen: 'B', options };
  const p = { ...PLAN, name: 'W'.repeat(80), saved: { ...SAVED, decision: true }, decisionNames: ['D1', 'D2'],
    decisions: [{ ...DECIDED.decisions[0], id: 'D1' }, second] };
  const w = await onPlan([p], TALK), style = w.document.createElement('style'), fetch = w.fetch;
  w.document.head.append(style);
  const click = (sel, label) => {
    const b = $(w, sel);
    assert.equal(b.textContent.trim(), label);
    b.focus(); b.click();
  };
  const labels = options.map((o) => `${o.id} · ${o.name} ${o.summary} ${o.cons}`);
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
    assert.equal($(w, '#plan-back').tabIndex, 0);
    click('#plan-back', '← Saved plans');
    assert.equal(w.document.activeElement.id, 'plan-project');
    assert.equal($(w, '.plan-title').textContent, p.name);
    assert.equal(css('.plan-title').overflowWrap, 'anywhere');
    assert.equal(css('.plan-list-info').flexBasis, width < 960 ? '100%' : '375px');
    assert.equal($(w, '#plan-brief'), null);
    $(w, '.plan-title').click();
    $(w, '#plan-stage-2').click();
    assert.equal($(w, '.plan-head .plan-title').textContent, p.name);
    assert.equal(css('.plan-head .plan-title').overflowWrap, 'anywhere');
    if (width < 960) assert.equal(css('#plan-back').minHeight, '44px');
    click('#plan-dec-1', 'D1 · A');
    assert.equal($(w, '#plan-question').textContent, 'Store');
    click('#plan-dec-2', `D2 · ${second.chosen}`);
    assert.equal($(w, '#plan-question').textContent, second.title);
    await pick(`#plan-opt-${choice}`, labels[options.findIndex((o) => o.id === choice)]);
    assert.deepEqual(Array.from(w.document.querySelectorAll('.opt-card'), (b) => b.textContent.trim()),
      labels.map((label, i) => label + (options[i].id === choice ? ' ✓ Saved' : '')));
    assert.equal(css('.opt-card').whiteSpace, 'normal');
    assert.equal(css('.plan-studio').overflowWrap, 'anywhere');
  }
  await pick('#plan-opt-C', labels[2] + ' ✓ Saved');
  click('#plan-dec-compare', 'Compare options');
  const comparison = () => $(w, '#plan-dec-compare').parentElement;
  assert.match(comparison().textContent, /Tradeoff · Wraps on a phone\./);
  comparison().scrollLeft = 35;
  const note = $(w, '#plan-dec-custom');
  note.focus(); note.value = 'Keep it visible.'; note.setSelectionRange(2, 6);
  note.dispatchEvent(new w.Event('input', { bubbles: true }));
  advance(w, 30000); await settle(); await settle();
  assert.ok(comparison().open);
  assert.equal(comparison().scrollLeft, 35);
  const kept = w.document.activeElement;
  assert.deepEqual([kept.id, kept.value, kept.selectionStart, kept.selectionEnd], ['plan-dec-custom', 'Keep it visible.', 2, 6]);
  click('#plan-send-choices', 'Send choices');
  assert.match($(w, 'dialog[open]').textContent, /Option C, changed: Keep it visible/);
  click('#plan-cancel', 'Cancel');
  assert.equal(w.document.activeElement.id, 'plan-send-choices');
  click('#plan-dec-lab', 'See mockup');
  assert.ok($(w, '.plan-mockup'));
  $(w, '#plan-stage-2').click();
  await pick('#plan-clear', 'Clear pick');
  assert.equal($(w, '.opt-card[aria-pressed="true"]'), null);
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

function serveMockup(w) {
  const fetch = w.fetch;
  w.fetch = (url, opt) => (!opt && /^plan\/mockup(-seen)?\?/.test(url) ? Promise.resolve({ ok: true, status: 200, text: () => Promise.resolve('<main></main>') }) : fetch(url, opt));
}

test('inspecting saved sections never writes or keeps old progress and the old original brief after refresh', async () => {
  let talk = TALK;
  const w = await page(full(), () => talk);
  serveMockup(w);
  const inspect = (label, n) => {
    const b = $(w, `#plan-stage-${n}`);
    assert.equal(b.getAttribute('aria-label'), label);
    b.click();
    assert.ok($(w, `.plan-stage[data-stage="${n}"]`), label);
  };
  const refresh = async (changes) => {
    w.plansReply = reply([{ ...DECIDED, ...changes }]);
    advance(w, 30000);
    await settle(); await settle();
  };
  const round = { ...DECIDED.round, findings: [] };
  const saved = { ...DECIDED.saved, decision: true };
  const decisions = DECIDED.decisions.map((d) => ({ ...d, chosen: 'A' }));
  await refresh({ saved, decisions, mockups: [{ name: 'v2', sha256: sha('c') }],
    round: { ...round, findings: [{ id: 'F1', seat: 1, severity: 'P0', title: 'Missing check' }] } });
  inspect('Decisions 2/2', 2);
  inspect('Mockup v2', 3);
  inspect('Review 1 P0', 4);
  await refresh({ round: null, saved: SAVED, mockups: [], decisions: decisions.map(({ chosen, ...d }) => d) });
  inspect('Review No round', 4);
  inspect('Decisions 0/2', 2);
  inspect('Mockup Optional', 3);
  $(w, '#plan-stage-1').click();
  assert.equal($(w, '#plan-original').textContent, 'Plan it.');
  assert.equal($(w, '#plan-brief'), null);
  talk = { messages: [{ run: 1, role: 'user', text: 'Updated brief.' }, ...TALK.messages] };
  await refresh({ planRev: 2, round: null });
  assert.equal($(w, '#plan-original').textContent, 'Updated brief.');
  assert.equal($(w, '#plan-see').textContent, 'See decisions');
  $(w, '#plan-see').click();
  assert.ok($(w, '.plan-decisions'));
  inspect('Decisions 1/2', 2);
  await refresh({ saved, decisions, round: { ...round, state: 'failed' } });
  inspect('Review Failed', 4);
  await refresh({ saved, decisions, round });
  inspect('Review 0 P0', 4);
  await refresh({ saved, decisions, round: { ...round, stale: true } });
  inspect('Review Stale', 4);
  assert.deepEqual(w.planPosts, []);
});

test('Chat leaves the section and filters intact and a disappearing plan cannot send its draft to another plan', async () => {
  const w = await page(full(), (url) => url.includes(PLAN.id) ? TALK : { messages: [{ role: 'user', run: 1, text: 'Other plan.' }] });
  $(w, '#plan-back').click();
  $(w, '#plan-filter-Needs-you').click();
  const q = $(w, '#plan-query');
  q.value = PLAN.id;
  q.dispatchEvent(new w.Event('input'));
  $(w, `#plan-resume-${PLAN.id}`).click();
  $(w, '#plan-stage-1').click();
  for (const label of ['Chat', 'Request a change', 'Chat · draft']) {
    if (label === 'Chat · draft') await chat(w, 'Unsent question', false);
    const b = $(w, label === 'Request a change' ? '#plan-change' : '#plan-show-chat');
    assert.equal(b.textContent, label);
    b.click();
    assert.equal(w.document.activeElement, $(w, '#plan-chat-input'));
    assert.ok($(w, '#plan-original'));
    assert.match(log(w), /Plan it/);
    assert.doesNotMatch(log(w), /Other plan/);
  }
  assert.equal($(w, '#plan-back').textContent, '← Saved plans');
  $(w, '#plan-back').click();
  assert.equal($(w, '#plan-query').value, PLAN.id);
  assert.ok($(w, '#plan-filter-Needs-you.active'));
  assert.equal(w.document.querySelectorAll('.plan-resume-row').length, 1);
  $(w, `#plan-resume-${PLAN.id}`).click();
  assert.ok($(w, '#plan-original'));
  assert.equal($(w, '#plan-chat-input').value, 'Unsent question');
  const form = $(w, '#plan-chat-form');
  w.plansReply = reply([OLDER]);
  advance(w, 30000); await settle(); await settle();
  assert.match($(w, '.plan-resume').textContent, /no longer available/);
  $(w, '#plan-clear').click();
  $(w, `#plan-resume-${OLDER.id}`).click();
  await settle(); await settle();
  form.dispatchEvent(new w.Event('submit', { cancelable: true }));
  assert.equal($(w, '#plan-chat-input').value, '');
  assert.match(log(w), /Other plan/);
  assert.doesNotMatch(log(w), /Plan it|Unsent question/);
  assert.deepEqual(w.planPosts, []);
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
    if (!opt || !url.startsWith('api/plans/')) return fetch(url, opt);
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
    assert.equal($(w, 'dialog[open] input').value, title + ' (copy)');
    assert.match($(w, 'dialog[open]').textContent, /Drafts, reviews and issues stay here/);
    $(w, `#plan-${action}`).click();
    assert.equal(w.document.querySelector('dialog[open]'), null);
  }
  assert.deepEqual(posts, []);
  $(w, '#plan-back').click();
  duplicate();
  assert.equal($(w, '#plan-save-name').textContent, 'Duplicate');
  $(w, '#plan-save-name').click();
  await settle(); await settle();
  assert.equal($(w, '.plan-head .plan-title').textContent, title + ' (copy)');
  assert.equal($(w, '#plan-stage-2').getAttribute('aria-current'), 'step');
  assert.match($(w, '#plan-dec-2').textContent, /D2 .* A$/);
  $(w, '#plan-dec-2').click();
  assert.match($(w, '.plan-dec-main').textContent, /Where should Clear filter go/);
  assert.match($(w, '#plan-opt-A').textContent, /Above the list.*The active filter stays visible.*Uses one row.*Recommended/);
  $(w, '#plan-opt-A').click();
  await settle(); await settle();
  assert.equal($(w, '#plan-opt-A').getAttribute('aria-pressed'), 'true');
  $(w, '#plan-opt-B').click();
  await settle(); await settle();
  assert.equal($(w, '#plan-opt-B').getAttribute('aria-pressed'), 'true');
  assert.deepEqual(posts.map(([url, b]) => [url, b.rev, b.name || b.decision, b.option]), [
    [`api/plans/${p.id}/copy`, 34, title + ' (copy)', undefined], [`api/plans/${id}/pick`, 1, 'd2', 'B']]);
});

// A refused rename could lose the typed name before the user can retry.
test('Rename dismissals send nothing, refusal keeps input and saved names reopen the original ID', async () => {
  const p = { ...PLAN, title: 'Remember queue filters' }, w = await onPlan([p, OLDER]);
  const fetch = w.fetch, posts = [], rename = () => $(w, `#plan-rename-${p.id}`).click();
  w.fetch = (url, opt) => {
    if (!opt || !url.startsWith('api/plans/')) return fetch(url, opt);
    const body = JSON.parse(opt.body);
    posts.push([url, body]);
    if (posts.length === 1) return Promise.resolve({ ok: false, status: 409, text: async () => 'Refused' });
    w.listNow = [{ ...p, name: body.name, planRev: body.rev + 1 }, OLDER];
    return Promise.resolve({ ok: true, status: 200 });
  };
  rename();
  assert.equal($(w, 'dialog input').value, p.title);
  $(w, '#plan-close').click();
  $(w, '#plan-back').click();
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
  const title = () => $(w, `#plan-title-${p.id}`);
  assert.equal(title().textContent, long);
  rename();
  assert.equal($(w, 'dialog input').value, long);
  await save('Queue filters');
  assert.equal(title().textContent, 'Queue filters');
  assert.deepEqual(posts.map(([url, b]) => [url, b.rev, b.name]), [long, long, 'Queue filters'].map((name, i) =>
    [`api/plans/${p.id}/rename`, i === 2 ? 2 : 1, name]));
  title().click();
  assert.equal($(w, '.plan-head .plan-title').textContent, 'Queue filters');
  assert.ok($(w, `#plan-rename-${p.id}`));
});

test('Delete dismissals never write and Restore reopens the same plan with its original cost', async () => {
  const p = { ...PLAN, title: 'Queue filters for the old layout', spent: 0.32 }, w = await onPlan([p]);
  const fetch = w.fetch, posts = [], click = (id) => $(w, '#' + id).click();
  w.fetch = (url, opt) => {
    if (!opt || !url.startsWith('api/plans/')) return fetch(url, opt);
    const body = JSON.parse(opt.body);
    posts.push([url, body.rev]);
    w.listNow = [{ ...p, planRev: body.rev + 1, deletedAt: url.endsWith('/delete') ? p.updated : null }];
    return Promise.resolve({ ok: true, status: 200 });
  };
  click('plan-back');
  for (const dismiss of ['plan-cancel', 'plan-close']) {
    click('plan-delete-' + p.id);
    click(dismiss);
    assert.equal(w.document.querySelector('dialog'), null);
  }
  assert.deepEqual(posts, []);
  w.listNow = [{ ...p, planRev: 8 }];
  advance(w, 30000); await settle(); await settle();
  click('plan-delete-' + p.id);
  assert.match($(w, 'dialog').textContent, /rev 8.*No automatic purge/);
  assert.equal($(w, '#plan-confirm-trash').textContent, 'Move to Trash');
  click('plan-confirm-trash'); await settle(); await settle();
  assert.match(w.plansAsks.at(-1), /&includeTrash=1/);
  assert.match($(w, '.plan-trash-status').textContent, /Moved to Trash/);
  assert.equal(w.document.querySelector('.plan-resume-row'), null);
  click('plan-filter-Trash');
  assert.match($(w, '.plan-resume-row').textContent, /Restore to open.*\$0\.32.*rev 9/);
  click('plan-restore-' + p.id);
  assert.equal($(w, '#plan-confirm-trash').textContent, 'Restore');
  assert.equal(posts.length, 1);
  click('plan-confirm-trash'); await settle(); await settle();
  assert.deepEqual(posts, [[`api/plans/${p.id}/delete`, 8], [`api/plans/${p.id}/restore`, 9]]);
  assert.equal($(w, '#plan-filter-All').getAttribute('aria-pressed'), 'true');
  assert.match($(w, '.plan-resume-row').textContent, /\$0\.32.*rev 10/);
  click('plan-title-' + p.id);
  assert.equal($(w, '.plan-head .plan-title').textContent, p.title);
});

// A done turn with one choice left disappeared from Needs you. Counts also have to follow reads, not the visible subset.
test('Saved plans filters keep unfinished choices and recount active and trashed rows after refresh', async () => {
  const batch = [1, 2].map((at) => ({ at, title: 'Part', body: 'Work', ui: false, mockupLines: null, mockupRanges: null,
    batchMockup: null, seen: 'none', section: null, approved: true, benefit: 'ok' }));
  const ready = { saved: { ...SAVED, decision: true, review: true, mockup: true }, batch, batchFresh: true };
  const trash = { deletedAt: PLAN.updated };
  const items = [{ ...ready, decisions: DECIDED.decisions }, {}, {}, {}, RUNNING, ready, { saved: { ...SAVED, filed: true } }, trash]
    .map((p, i) => ({ ...PLAN, ...p, id: 'abcdef00000' + i, title: 'Plan ' + i }));
  const w = await onPlan(items);
  $(w, '#plan-back').click();
  const labels = () => Array.from(w.document.querySelectorAll('.plan-filters button'), (b) => b.textContent);
  const check = (counts, groups) => {
    const names = ['All', 'Needs you', 'Running', 'Ready', 'Filed', 'Trash'].map((name, i) => name + ' ' + counts[i]);
    for (const [i, ids] of groups.entries()) {
      if (ids === null) continue;
      const button = Array.from(w.document.querySelectorAll('.plan-filters button')).find((b) => b.textContent === names[i]);
      button.click();
      assert.deepEqual(labels(), names);
      assert.equal($(w, '.plan-filters [aria-pressed=true]').textContent, names[i]);
      assert.deepEqual(Array.from(w.document.querySelectorAll('.plan-title'), (b) => b.textContent), ids.map((id) => items[id].title), names[i]);
    }
  };
  const refresh = async (list) => {
    w.listNow = list;
    advance(w, 30000); await settle(); await settle();
  };
  check([7, 4, 1, 1, 1, 1], [[0, 1, 2, 3, 4, 5, 6], [0, 1, 2, 3], [4], [5], [6], [7]]);
  $(w, '#plan-filter-Ready').click();
  $(w, '.plan-resume-row .btn').click();
  assert.equal($(w, '.plan-stage').dataset.stage, '5');
  assert.ok($(w, '#plan-preflight'));
  $(w, '#plan-back').click();
  await refresh([...items.slice(0, 7), { ...items[7], deletedAt: null }]);
  check([8, 5, 1, 1, 1, 0], [[0, 1, 2, 3, 4, 5, 6, 7], [0, 1, 2, 3, 7], null, null, null, []]);
  assert.equal($(w, '.plan-list-status h2').textContent, 'Trash is empty');
  await refresh(items.slice(0, 1));
  check([1, 1, 0, 0, 0, 0], [[0], [0], [], [], []]);
  await refresh([]);
  check([0, 0, 0, 0, 0, 0], [[], []]);
  await refresh(items.map((p, i) => i === 3 ? { ...p, ...trash } : p));
  check([6, 3, 1, 1, 1, 2], [[0, 1, 2, 4, 5, 6], [0, 1, 2], null, null, null, [3, 7]]);
});

test('Saved plans sorts independently of feed order, preserves ID input and clears a zero-match search and status', async () => {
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
  for (const [sort, expected] of [['Newest', ['Beta', 'Zulu', 'Alpha']], ['Last changed', ['Alpha', 'Zulu', 'Beta']], ['Name', ['Alpha', 'Beta', 'Zulu']]]) {
    change('#plan-sort', sort, 'change');
    assert.deepEqual(titles(), expected);
  }
  const id = ' ' + PLAN.id.toUpperCase() + ' ';
  change('#plan-query', id, 'input');
  assert.equal($(w, '#plan-query').value, id);
  assert.deepEqual(titles(), ['Zulu']);
  change('#plan-query', 'alp', 'input');
  assert.deepEqual(titles(), ['Alpha']);
  $(w, '#plan-filter-Filed').click();
  assert.equal($(w, '.plan-list-status h2').textContent, 'No matching plans');
  $(w, '#plan-clear').click();
  assert.equal($(w, '#plan-query').value, '');
  assert.deepEqual(titles(), ['Alpha', 'Beta', 'Zulu']);
});

// Bug it catches: stage 2 drew no category chip and a rail row of the title, marked an accepted finding's decision
// still decided (no "!" or "revisit"), showed More options with no cost, or had no See mockup to stage 3.
test('stage 2 shows the category chip, revisit and open rows, the cost of More options, and See mockup', async () => {
  const w = await onPlan([DECIDED], TALK);
  $(w, '#plan-stage-2').click(); await settle();
  const sec = $(w, '.plan-decisions'), rows = Array.from(sec.querySelectorAll('.plan-dec-rail li'), (li) => li.textContent);
  assert.deepEqual(Array.from(sec.querySelectorAll('.onboard-line .chip'), (c) => c.textContent), ['Data'], 'D-01 in view: its category as a chip');
  assert.deepEqual(rows, ['! D-01 · Data revisit', 'D-02 · Open']);
  assert.equal($(w, '#plan-more').textContent, 'More options (~$0.08)', 'the mean of runs of 0.06 and 0.10');
  $(w, '#plan-dec-2').click();
  assert.deepEqual(Array.from($(w, '.plan-decisions').querySelectorAll('.onboard-line .chip'), (c) => c.textContent), ['Layout']);
  $(w, '#plan-more').click();
  assert.match($(w, '#plan-bar').textContent, /Confirm \(plan 0123456789ab at rev 1\):Ask the planner for 2 more options of D-02/);
  $(w, '#plan-cancel').click();
  serveMockup(w);
  $(w, '#plan-dec-lab').click();
  assert.equal($(w, '.plan-decisions'), null, 'stage 2 is gone');
  assert.ok($(w, '.plan-stage[data-stage="3"]'), 'stage 3 is in view');
});

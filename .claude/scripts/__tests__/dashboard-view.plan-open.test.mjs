// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Plan destination (parts/plan-page.js): the plan the stepper shows once Start plan is taken.
// Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { deliver, next, settle, full, cases, advance, seen, $ } from './dashboard-view.helpers.mjs';
import { v2, key } from './dashboard-view.ct2-helpers.mjs';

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
  d.panels.rules.data.planModels = { claude: ['claude-opus-5-5'], codex: ['gpt-6.2-sol'] };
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
  const brief = $(w, '#plan-brief');
  brief.value = 'Add a retry list';
  brief.dispatchEvent(new w.Event('input', { bubbles: true }));
  $(w, '#plan-start').click();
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
  d.panels.rules.data.planModels = { claude: ['claude-opus-5-5'], codex: ['gpt-6.2-sol'] };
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
  return w;
}
const log = (w) => $(w, '#plan-chat-log').textContent;

// Bug it catches: the chat was one log for the project, so a plan opened from Saved plans showed the newest plan's
// question and answer under its own name. Each plan's chat shows its own lines only, and they come back with it.
test('a plan opened from Saved plans shows its own chat, not the plan in view before it', async () => {
  const w = await page();
  w.logReply = { events: [{ run: 2, kind: 'text', text: 'Keep the queue in files.' }, { run: 2, kind: 'end', state: 'done', reason: null }], cursor: 3, more: false };
  const f = $(w, '#plan-chat-input');
  f.value = 'Where is the queue kept?';
  f.dispatchEvent(new w.Event('input', { bubbles: true }));
  key(w, 'Enter', f);
  await settle(); await settle(); await settle();
  assert.deepEqual(w.planPosts, [`api/plans/${PLAN.id}/step`]);
  assert.match(log(w), /Where is the queue kept\?/);
  assert.match(log(w), /Keep the queue in files\./);
  $(w, `#plan-resume-${OLDER.id}`).click();
  assert.match($(w, '#plan-chat .cli-title').textContent, /plan ba9876543210/);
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
  if (send) { key(w, 'Enter', f); await settle(); await settle(); }
}

// Bug it catches: /stop armed a stop of the run the chat followed, of whatever plan, so with plan A still answering
// and plan B opened from Saved plans, /stop in B's chat sent A's id and rev and stopped A.
test('/stop in an opened plan\'s chat never arms a stop of the plan still answering', async () => {
  const w = await page();
  await chat(w, 'Where is the queue kept?');  // no log event comes: the turn of PLAN stays live
  assert.deepEqual(w.planPosts, [`api/plans/${PLAN.id}/step`]);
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
  $(w, '#plan-src-issue').click();
  const brief = $(w, '#plan-brief');
  brief.value = 'Half a brief'; brief.dispatchEvent(new w.Event('input', { bubbles: true }));
  const d2 = JSON.parse(JSON.stringify(d));
  d2.panels.rules.data.open = { count: 1, issues: [{ repo: 'sample', issue: 42, title: 'Flaky lock test', labels: [] }] };
  next(w, d2);
  await settle(); await settle();
  assert.deepEqual(Array.from($(w, '#plan-record').options, (o) => o.textContent), ['Choose a record…', '#42 Flaky lock test'], 'issue 41 closed, 42 opened');
  assert.equal($(w, '#plan-brief').value, 'Half a brief');
});

// ---- the plan list read again by the page itself ----
// The page on Plan with the plan list w.listNow (list, which the test changes as the host would); w.plansAsks lists
// the reads of it and w.logAsks the reads of a run's log (the shared fake server's). talk: the saved talk, {messages}.
async function onPlan(list, talk = null) {
  const d = full();
  d.panels.rules.data.planModels = { claude: ['claude-opus-5-5'], codex: ['gpt-6.2-sol'] };
  const w = v2({ query: '?tab=plan' });
  if (talk) w.talkReply = () => talk;
  w.listNow = list;
  w.plansReply = () => reply(w.listNow)();
  deliver(w, d);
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
  assert.match($(w, '.plan-decisions').textContent, /Pager/, 'the decision the read holds is shown');
});

// Bug it catches: the page kept the plan of a failed list read after a pick as one id, so a pick on a second plan
// whose read also failed (a 504 from the host) took its place, and Send choices on the first plan sent the planner its
// old option A, though the engine held B.
test('a failed list read after a pick on a second plan keeps Send choices held on the first', async () => {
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
  await pickB();  // PLAN, the newest, is in view on the first draw
  open(OLDER.id); await pickB();
  assert.deepEqual(posts, [`api/plans/${PLAN.id}/pick`, `api/plans/${OLDER.id}/pick`], 'B is stored on each plan');
  open(PLAN.id); $(w, '#plan-stage-2').click(); $(w, '#plan-dec-next').click(); await settle();
  assert.deepEqual(posts.filter((u) => /\/step$/.test(u)), [], 'no turn naming the first plan\'s old option A');
  assert.match($(w, '#plan-chat-log').textContent, /Choices not sent: the plan list read after the last pick failed/);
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

// Bug it catches: stage 2 drew no category chip and a rail row of the title, marked an accepted finding's decision
// still decided (no "!" or "revisit"), showed + More options with no cost, or had no Open Mockup lab to stage 3.
test('stage 2 shows the category chip, revisit and open rows, the cost of + More options, and Open Mockup lab', async () => {
  const w = await onPlan([DECIDED], TALK);
  $(w, '#plan-stage-2').click(); await settle();
  const sec = $(w, '.plan-decisions'), rows = Array.from(sec.querySelectorAll('.plan-dec-rail li'), (li) => li.textContent);
  assert.deepEqual(Array.from(sec.querySelectorAll('.onboard-line .chip'), (c) => c.textContent), ['Data'], 'D-01 in view: its category as a chip');
  assert.deepEqual(rows, ['! D-01 · Data revisit', '○ D-02 · Layout open']);
  assert.equal($(w, '#plan-more').textContent, '+ More options (~$0.08)', 'the mean of runs of 0.06 and 0.10');
  $(w, '#plan-dec-2').click();
  assert.deepEqual(Array.from($(w, '.plan-decisions').querySelectorAll('.onboard-line .chip'), (c) => c.textContent), ['Layout']);
  $(w, '#plan-more').click();
  assert.match($(w, '#plan-bar').textContent, /Confirm \(plan 0123456789ab at rev 1\):Ask the planner for 2 more options of D-02/);
  $(w, '#plan-cancel').click();
  const fetch = w.fetch;  // the lab reads its version's page (GET plan/mockup) and asks whether its frame was served
  w.fetch = (url, opt) => (!opt && /^plan\/mockup(-seen)?\?/.test(url) ? Promise.resolve({ ok: true, status: 200, text: () => Promise.resolve('<main></main>') }) : fetch(url, opt));
  $(w, '#plan-dec-lab').click();
  assert.equal($(w, '.plan-decisions'), null, 'stage 2 is gone');
  assert.ok($(w, '.plan-stage[data-stage="3"]'), 'stage 3 is in view');
});

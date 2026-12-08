// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Plan destination (parts/plan-page.js): the plan the stepper shows once Start plan is taken.
// Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { deliver, next, settle, full, cases, $ } from './dashboard-view.helpers.mjs';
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
const at = (w) => $(w, '.plan-studio [aria-current="step"]').dataset.stage;
const log = (w) => $(w, '#plan-chat-log').textContent;

// Bug it catches: Resume plan changed the plan in the header but left the operator on Start plan; it opens the plan
// at Decisions, as the mockup's onOpened does (M1906, M2564), and runs nothing.
test('Resume plan opens an older plan at Decisions and sends nothing', async () => {
  const w = await page();
  assert.equal(at(w), '1');
  $(w, `#plan-resume-${OLDER.id}`).click();
  assert.match($(w, '.plan-head').textContent, /Plan ba9876543210/);
  assert.equal(at(w), '2', 'the stepper is on Decisions');
  assert.ok($(w, '.plan-decisions'), 'Decisions is drawn');
  assert.deepEqual(w.planPosts, [], 'opening a plan runs nothing');
});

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
// snapshot's Board part) was still offered until another action drew the page again.
test('a new snapshot redraws the record menu while Plan stays open, and keeps the brief typed', async () => {
  const d = full();
  d.panels.board.data.open = { count: 1, issues: [{ repo: 'sample', issue: 41, title: 'Slow release note scan', labels: [] }] };
  const w = await page(d);
  $(w, '#plan-src-issue').click();
  const brief = $(w, '#plan-brief');
  brief.value = 'Half a brief'; brief.dispatchEvent(new w.Event('input', { bubbles: true }));
  const d2 = JSON.parse(JSON.stringify(d));
  d2.panels.board.data.open = { count: 1, issues: [{ repo: 'sample', issue: 42, title: 'Flaky lock test', labels: [] }] };
  next(w, d2);
  await settle(); await settle();
  assert.deepEqual(Array.from($(w, '#plan-record').options, (o) => o.textContent), ['Choose a record…', '#42 Flaky lock test'], 'issue 41 closed, 42 opened');
  assert.equal($(w, '#plan-brief').value, 'Half a brief');
});

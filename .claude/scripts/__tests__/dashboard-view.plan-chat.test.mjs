// SPDX-License-Identifier: Apache-2.0
// Plan's chat console (parts/plan-chat.js) on every stage of parts/plan-page.js, and its stage 2, Decisions
// (parts/plan-decisions.js): a chat command arms the same confirmation as its button, /model takes only a whole
// listed seat, other text is a planner turn read into the chat with Stop, and Alt+1 to Alt+4 (by e.code) pick an
// option as a click does. Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { deliver, settle, later, advance, full, cases, $ } from './dashboard-view.helpers.mjs';
import { v2, key, frameSeen } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
// Two decisions as a plan record holds them (parts/plan-decisions.js decisionsOf): D-01, of 4 options, with A chosen
// and B advised.
const DECISIONS = [
  { id: 'D-01', title: 'Store', summary: 'Where the queue is kept.', recommended: 'B', chosen: 'A',
    options: [{ id: 'A', name: 'Files', summary: 'One file a card.', pros: 'simple', cons: 'no locks', visual: 'table' }, { id: 'B', name: 'SQLite', pros: 'WAL', visual: 'split' },
      { id: 'C', name: 'Postgres' }, { id: 'D', name: 'Cloud', visual: 'sqlite' }],
    comparison: [['Setup', 'none', 'one file', 'a server', 'an account']] },
  { id: 'D-02', title: 'Layout', options: [{ id: 'A', name: 'Tabs' }, { id: 'B', name: 'Stack' }] },
];
const NONE = { decision: false, filed: false, mockup: false, review: false };
// A plan record as `conveyor.sh plan list` gives it (lib/planrun.sh plan.json, with spent, saved and decisions: each
// decision the plan saved, read as JSON, and null for one saved as text, plandecisions(); seatsMax, the most reviewers
// of a review).
const PLAN = { id: '0123456789ab', planRev: 1, cli: 'claude', model: 'claude-opus-5-5', effort: 'high', planusd: 5, state: 'done', run: 1,
  created: '2026-12-08T05:00:00Z', updated: '2026-12-08T05:01:00Z', reason: '', spent: 0.12, saved: NONE, decisions: [...DECISIONS, null],
  decisionNames: ['d1', 'd2', 'd3'], seatsMax: 6 };
// The page on Plan with the plan list plans. A POST to api/plans… is kept in w.planPosts and answered 202 with run 2
// of the plan it names (PLAN for a start), a pick with w.pickAnswer ([status, text], the host's line by default), a
// step with w.stepAnswer ([status, text]) when set; a
// read of a run's log is the shared fake server's (w.logReply, w.logAsks); talk, when given, is the saved talk
// (w.talkReply's messages) of the first read.
async function page(plans = [PLAN], talk = undefined, d = full()) {
  const { builder } = d.panels.rules.data.modelSettings;
  builder.clis.codex.models = ['gpt-6.2-sol'];
  const w = v2({ query: '?tab=plan' }), fetch = w.fetch;
  if (talk) w.talkReply = () => ({ messages: talk });
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve(plans) });
  w.planPosts = [];
  w.fetch = (url, opt) => {
    if (!opt || !/^api\/plans(\/|$)/.test(url)) return fetch(url, opt);
    w.planPosts.push({ url, body: JSON.parse(opt.body) });
    const id = (/^api\/plans\/([0-9a-f]{12})\//.exec(url) || [null, PLAN.id])[1];
    if (/\/pick$/.test(url)) {
      const [status, t] = w.pickAnswer || [200, `conveyor: plan ${id}: the decision stored`];
      return Promise.resolve({ ok: status === 200, status, text: () => Promise.resolve(t) });
    }
    if (/\/step$/.test(url) && w.stepAnswer) return Promise.resolve({ ok: false, status: w.stepAnswer[0], text: () => Promise.resolve(w.stepAnswer[1]) });
    return Promise.resolve({ ok: true, status: 202, text: () => Promise.resolve(`{"plan":"${id}","run":2,"runId":"${id}.2"}`) });
  };
  deliver(w, d);
  await settle(); await settle();
  if (plans.length) {
    $(w, '.plan-resume-row .btn').click();
    $(w, '#plan-stage-1').click();
    await settle(); await settle();
  } else $(w, '#plan-new').click();
  return w;
}
// Line v typed in the chat and sent with Enter.
async function chat(w, v) {
  const f = $(w, '#plan-chat-input');
  f.value = v; f.dispatchEvent(new w.Event('input', { bubbles: true }));
  key(w, 'Enter', $(w, '#plan-chat-input'));
  if ($(w, '#plan-confirm-title')?.textContent === 'Message') $(w, '#plan-confirm').click();
  await settle(); await settle();
}
const lastLine = (w) => Array.from(w.document.querySelectorAll('#plan-chat-log .cli-msg')).pop();
const barText = (w) => $(w, '#plan-bar').textContent;
const seat = (w) => $(w, '#plan-chat-model').value + ' ' + $(w, '#plan-chat-effort').value;
const pressed = (w) => Array.from(w.document.querySelectorAll('.opt-card[aria-pressed="true"]'), (b) => b.dataset.opt);
const chosenCol = (w) => Array.from(w.document.querySelectorAll('.cmp-table .chosen-cell'), (c) => c.textContent);
const alt = (w, n, target = w.document.body) => key(w, '¡', target, { altKey: true, code: `Digit${n}` });  // key: what a layout types; code: the place
const stale = (w) => /Review stale/.test($(w, '.plan-decisions').textContent);

test('Plan menus and /model keep roster-only Codex models and use each role’s CLI and effort lists', async () => {
  const d = full(), { builder, reviewer } = d.panels.rules.data.modelSettings;
  const model = 'gpt-6.3-astra';
  builder.allowed.codex.push(model);
  reviewer.clis.codex.models.push(model);
  reviewer.clis.codex.efforts = ['medium', 'high'];
  reviewer.allowed.claude.push('claude-opus-5-5');
  const w = await page([{ ...PLAN, saved: { ...NONE, decision: true, mockup: true } }], undefined, d);
  const check = (key, role) => {
    const menu = (kind) => $(w, `#plan-${key}-${kind}`);
    const values = (kind) => Array.from(menu(kind).options, (o) => o.value);
    const expected = Object.entries(role.clis).flatMap(([cli, of]) =>
      Array.from(w.CT_SHELL.roleModels(role, cli, of), (m) => cli + ' ' + m));
    assert.deepEqual(values('model').filter((v) => !v.endsWith(' *other')), expected, key);
    assert.ok(values('model').includes('codex ' + model), key);
    for (const [cli, of] of Object.entries(role.clis)) {
      const pick = menu('model');
      pick.value = expected.find((v) => v.startsWith(cli + ' '));
      pick.dispatchEvent(new w.Event('change', { bubbles: true }));
      assert.deepEqual(values('effort'), of.efforts, key + ' ' + cli);
    }
  };
  check('chat', builder);
  await chat(w, '/model codex ' + model + ' high');
  assert.equal(seat(w), 'codex ' + model + ' high');
  $(w, '#plan-stage-4').click();
  check('rv1', reviewer);
  $(w, '#plan-back').click();
  $(w, '#plan-new').click();
  check('planner', builder);
});

test('a saved chat seat whose model left the roster cannot send a turn', async () => {
  const w = await page([{ ...PLAN, cli: 'codex', model: 'gone' }]);
  assert.equal($(w, '#plan-chat-model').selectedOptions[0].textContent, 'Pick a model');
  await chat(w, 'Why B?');
  assert.match(lastLine(w).textContent, /a plan runs codex on gpt-6\.2-sol, not gone/);
  assert.deepEqual(w.planPosts, []);
});

// Bug it catches: /model matching a CLI, model or effort by its start (cod, gpt-6.2, lo), or putting a default in
// for one, so the Planner runs a model the owner never named.
test('/model takes only a whole listed CLI, model and effort, and clears the armed action', async () => {
  const w = await page();
  const was = seat(w);
  for (const [line, why] of [['/model codex gpt-6.2-sol', /Type \/model <cli> <model> <effort>/], ['/model cod gpt-6.2-sol low', /Unknown CLI "cod"/],
    ['/model codex gpt-6.2 low', /Model "gpt-6.2" is not listed for codex\. Listed: gpt-6\.2-sol/], ['/model codex gpt-6.2-sol lo', /Effort "lo" is not one/]]) {
    await chat(w, line);
    assert.ok(lastLine(w).classList.contains('error'), `${line}: refused`);
    assert.match(lastLine(w).textContent, why, line);
    assert.equal(seat(w), was, `${line}: the seat is not changed`);
  }
  const f = $(w, '#plan-chat-input');
  f.value = 'Plan it'; f.dispatchEvent(new w.Event('input', { bubbles: true }));
  key(w, 'Enter', f);
  assert.ok($(w, '#plan-confirm'), 'a message is armed');
  await chat(w, '/model codex gpt-6.2-sol low');
  assert.equal(seat(w), 'codex gpt-6.2-sol low');
  assert.ok(!$(w, '#plan-confirm'), 'the message armed on the old seat is gone');
});

// Bug it catches: a slash command the console does not know sent to the planner as a turn (or a /model look-alike
// read as /model), where it costs a run and answers nothing.
test('an unknown slash command is refused in the chat and nothing is sent', async () => {
  const w = await page();
  for (const line of ['/modelx codex gpt-6.2-sol low', '/foo']) {
    await chat(w, line);
    assert.ok(lastLine(w).classList.contains('error'));
    assert.match(lastLine(w).textContent, new RegExp(`Unknown command ${line.split(' ')[0]}\\. Type /help`));
  }
  assert.deepEqual(w.planPosts, []);
  assert.ok(!$(w, '#plan-confirm'));
});

// Bug it catches: a question that skips confirmation, an answer that never comes into the chat (or comes as
// markup), no Stop while it is written, or a Stop that stops at once and not by the shared confirmation; and a chat
// line that names a file and line (conveyor/lib/planrun.sh:29) throwing in the shared text part, so the page is not
// drawn again.
test('plain text is a planner turn sent after confirmation, its answer read into the chat as text, with Stop until its end', async () => {
  const w = await page();
  const q = 'What does conveyor/lib/planrun.sh:29 do?';
  w.logReply = { events: [{ run: 1, kind: 'text', text: 'an older run' }, { run: 2, kind: 'text', text: 'Pick <b>B</b> at `conveyor/lib/planrun.sh:30`' }], cursor: 9, more: false };
  const field = $(w, '#plan-chat-input');
  const type = (v) => { field.value = v; field.dispatchEvent(new w.Event('input', { bubbles: true })); };
  type('Old text');
  key(w, 'Enter', field);
  assert.match($(w, 'dialog.plan-confirm').textContent, /Old text/);
  const input = $(w, '#plan-chat-input');
  input.value = q;
  input.dispatchEvent(new w.Event('input', { bubbles: true }));
  assert.ok(!$(w, '#plan-confirm'), 'an edit must discard the pending message');
  const send = $(w, '#plan-chat-form button');
  assert.equal(send.textContent, 'Check & send');
  send.click();
  assert.match($(w, 'dialog.plan-confirm').textContent, /Final cost unknown.*\$0\.12.*\$5\.00/);
  assert.match($(w, 'dialog.plan-confirm').textContent, /planrun.sh:29/);
  assert.equal(w.planPosts.length, 0);
  const confirm = $(w, '#plan-confirm');
  assert.equal(confirm.textContent, 'Confirm and run');
  w.plansReply = () => ({ ok: true, json: async () => w.planPosts.length ? [{ ...PLAN, state: 'running', run: 2 }] : [PLAN] });
  confirm.click(); confirm.click();
  await settle(); await settle();
  assert.deepEqual(w.planPosts, [{ url: `api/plans/${PLAN.id}/step`, body: { repo: 'sample', message: q } }]);
  assert.ok(!$(w, '#plan-confirm'), 'a sent turn is no longer armed');
  const you = Array.from(w.document.querySelectorAll('#plan-chat-log .cli-msg.you')).pop();
  assert.deepEqual(Array.from(you.querySelectorAll('code'), (c) => c.textContent), ['conveyor/lib/planrun.sh:29'], 'the question is drawn, its path as code');
  const ans = lastLine(w);
  assert.ok(ans.classList.contains('planner'));
  assert.match(ans.textContent, /Pick <b>B<\/b> at conveyor\/lib\/planrun\.sh:30/);
  assert.ok(!ans.querySelector('b') && !/older run/.test(ans.textContent), 'only run 2\'s text, as text');
  $(w, '#plan-chat-stop').click();
  assert.match(barText(w), /Confirm \(plan 0123456789ab at rev 1\):Stop plan 0123456789ab, run 2/);
  assert.equal(w.planPosts.length, 1, 'Stop only arms');
  $(w, '#plan-cancel').click();
  const before = w.talkAsks.length;
  w.logReply = { events: [{ run: 2, kind: 'end', state: 'done', reason: null }], cursor: 10, more: false };
  later(w); await settle(); await settle();
  assert.match(w.logAsks.pop(), /cursor=9$/, 'the next read starts where the last ended');
  assert.ok(!$(w, '#plan-chat-stop'), 'Stop goes once the run ends');
  assert.equal(w.talkAsks.length, before + 1, 'the end of the turn reads saved talk even with a stale list');
});

// Issue 3237 (C5). Bug it catches: a line sent while the planner still writes went from the field into the chat as a
// line of yours, and was never sent, so it was lost.
test('a line sent while the planner writes stays typed, and is not drawn as sent', async () => {
  const w = await page();
  w.logReply = { events: [{ run: 2, kind: 'text', text: 'Thinking' }], cursor: 9, more: false };
  await chat(w, 'First question');
  await chat(w, 'Second question');
  assert.equal(w.planPosts.length, 1, 'the second line is not sent');
  assert.equal($(w, '#plan-chat-input').value, 'Second question', 'the line stays in the field');
  assert.match(lastLine(w).textContent, /The planner is still writing its answer/);
  assert.ok(!Array.from(w.document.querySelectorAll('#plan-chat-log .cli-msg.you'), (m) => m.textContent).some((t) => /Second question/.test(t)),
    'no line of yours for a line not sent');
});

// Follow-up of 3237 (F4). Bug it catches: a question the host refused (here as after a turn stopped before its answer
// was saved: the last turn has no answer) left the field cleared and the question drawn in the chat as sent.
test('a question the host refuses goes back to the field, and is not drawn as sent', async () => {
  const w = await page();
  w.stepAnswer = [409, `conveyor: the last turn of plan ${PLAN.id} has no answer: resume it (plan resume ${PLAN.id}); nothing started`];
  await chat(w, 'Next question');
  assert.equal(w.planPosts.length, 1, 'the question was sent to the host');
  assert.equal($(w, '#plan-chat-input').value, 'Next question', 'the refused question is back in the field');
  assert.match(lastLine(w).textContent, /has no answer: resume it/);
  assert.ok(!Array.from(w.document.querySelectorAll('#plan-chat-log .cli-msg.you'), (m) => m.textContent).some((t) => /Next question/.test(t)),
    'no line of yours for a question the host refused');
});

// Follow-up of 3237 (F2). Bug it catches: /model on an open Claude plan changed only the seat Start plan uses, so the
// next question went to the host with no seat and ran on Claude.
test('/model with a plan open sends the next question on that seat', async () => {
  const w = await page();
  await chat(w, '/model codex gpt-6.2-sol low');
  assert.match(lastLine(w).textContent, new RegExp(`The next question you send to plan ${PLAN.id} runs on it`));
  await chat(w, 'Why B?');
  assert.deepEqual(w.planPosts, [{ url: `api/plans/${PLAN.id}/step`, body: { repo: 'sample', message: 'Why B?', seat: { cli: 'codex', model: 'gpt-6.2-sol', effort: 'low' } } }]);
});

// Issue 3221. Bug it catches: the page joined a live turn's text events with a line break, where the engine joins them
// with nothing (planfinish(), lib/planrun.sh), so a list item cut by its events showed in pieces; and a fenced block
// still being written drawn as half a block. Events come in two reads, as the chat reads the log again.
test('a live answer joins its text events with nothing, and shows "writing a block" for a block not yet closed', async () => {
  const w = await page();
  w.logReply = { events: [{ run: 2, kind: 'text', text: '1. Fi' }, { run: 2, kind: 'text', text: 'rst it' }], cursor: 9, more: false };
  await chat(w, 'Show me.');
  w.logReply = { events: [{ run: 2, kind: 'text', text: 'em\n\n```plan\n- a' }], cursor: 10, more: false };
  later(w); await settle(); await settle();
  const body = () => lastLine(w).querySelector('.cli-msg-body');
  assert.deepEqual(Array.from(body().querySelectorAll('li'), (li) => li.textContent), ['First item'], 'one item, whole');
  assert.ok(!body().querySelector('pre') && !/- a/.test(body().textContent), 'the open block is not drawn');
  assert.equal(body().querySelector('.board-from').textContent, 'writing a block');
  w.logReply = { events: [{ run: 2, kind: 'text', text: '\n```' }], cursor: 11, more: false };
  later(w); await settle(); await settle();
  assert.equal(body().querySelector('pre').textContent, '- a', 'the closed block shows');
  assert.ok(!/writing a block/.test(body().textContent));
});

// Bug it catches: the Stop beside an answer armed on the newest plan, not on the older plan that writes the answer (a
// plan run again): the Board then says no run is active, or stops another plan's run. And a Stop beside run 2's answer
// that arms and sends run 3, started since in another session, once the list the Board reads holds run 3 before the
// chat reads run 2's end: the host then stops run 3. The stop names run 2, the run beside its Stop, so the host
// refuses it (`plan stop` stops only the live run it names).
test('Stop beside a rerun older plan\'s answer refuses a replacement run', async () => {
  const old = { ...PLAN, id: 'aaaaaaaaaaaa', planRev: 3, state: 'stopped', created: '2026-12-07T05:00:00Z' };
  const plans = [PLAN, old];
  const w = await page(plans);
  $(w, '#plan-back').click();
  $(w, `#plan-resume-${old.id}`).click();
  $(w, `#plan-rerun-${old.id}`).click();
  $(w, '#plan-confirm').click();
  await settle(); await settle(); await settle();
  assert.deepEqual(w.planPosts.map((p) => p.url), [`api/plans/${old.id}/resume`]);
  plans[1] = { ...old, state: 'running', run: 3, planRev: 4 };  // run 2 ended and run 3 started; the log poll has not seen run 2 end
  $(w, '#plan-chat-stop').click();
  assert.match(barText(w), /Stop plan aaaaaaaaaaaa, run 2/);
  assert.ok(!$(w, '#plan-confirm'));
  assert.deepEqual(w.planPosts.map((p) => p.url), [`api/plans/${old.id}/resume`]);
});

// Bug it catches: /stop typed in the chat while it follows run 2 of the plan in view, once the list holds run 3 (started
// since with `conveyor.sh plan step`) before the chat reads run 2's end: the bar named one run and the request sent
// run 3, so the host stopped the replacement. The Board drops the stale stop.
test('/stop refuses to stop a newer run than the one the chat follows', async () => {
  const plans = [{ ...PLAN }];
  const w = await page(plans);
  await chat(w, 'A question');
  plans[0] = { ...PLAN, state: 'running', run: 3, planRev: 2 };
  await chat(w, '/stop');
  assert.match(barText(w), /Stop plan 0123456789ab, run 2/);
  assert.ok(!$(w, '#plan-confirm'));
  assert.deepEqual(w.planPosts.map((p) => p.url), [`api/plans/${PLAN.id}/step`]);
});

// Bug it catches: a quick command that clears the question typed and not sent yet.
test('a quick command keeps the text typed in the chat', async () => {
  const w = await page();
  const f = $(w, '#plan-chat-input');
  f.value = 'Half a question'; f.dispatchEvent(new w.Event('input', { bubbles: true }));
  $(w, '[data-cli-cmd="/help"]').click();
  assert.match(lastLine(w).textContent, /Commands:/);
  assert.equal($(w, '#plan-chat-input').value, 'Half a question');
});

// Bug it catches: a chat command that runs at once, or arms another action than its button (a review, a mockup,
// more options or a filing sent with no confirmation bound to the plan's revision); a confirmed /review or
// /mockup sent as a plain planner turn, which saves no review and no mockup: a review goes to its own route with the
// seats Run review arms, a mockup to the route whose
// answer the engine saves as the plan's mockup; or /file armed past the gate that keeps File off (parts/plan-file.js
// gate: here, a plan with no batch).
test('more options, /review, /mockup and /file arm the same revision-bound confirmation as the buttons, and go to their routes', async () => {
  // Review plan is open: /review arms; batchFresh, so the review goes with no draft first
  const d = full(), { reviewer } = d.panels.rules.data.modelSettings;
  reviewer.allowed.codex = [];
  reviewer.clis.codex.models = ['gpt-6.2-sol'];
  const w = await page([{ ...PLAN, saved: { ...NONE, decision: true, mockup: true }, batchFresh: true }], undefined, d);
  await chat(w, '/review');  // The saved reviewer model has left the roster.
  assert.match(lastLine(w).textContent, /Reviewer 1 cannot start: a plan runs codex on gpt-6\.2-sol, not gpt-6\.1-sol/);
  $(w, '#plan-stage-4').click();
  const m = $(w, '#plan-rv1-model');
  assert.equal(m.selectedOptions[0].textContent, 'Pick a model');
  m.value = 'codex gpt-6.2-sol'; m.dispatchEvent(new w.Event('change', { bubbles: true }));
  $(w, '#plan-stage-2').click();
  $(w, '#plan-more').click();
  const button = barText(w);
  $(w, '#plan-cancel').click();
  await chat(w, 'more options');
  assert.equal(barText(w), button, 'more options arms what + More options arms');
  assert.match(button, /Confirm \(plan 0123456789ab at rev 1\):Ask the planner for 2 more options of D-01/);
  for (const [line, what] of [['/review', /Run plan review on plan 0123456789ab with 1 reviewer and the Judge/],
    ['/mockup', /for its mockup, saved as the plan's mockup/]]) {
    await chat(w, line);
    assert.match(barText(w), new RegExp(`Confirm \\(plan 0123456789ab at rev 1\\):.*${what.source}`), line);
  }
  await chat(w, '/file');
  assert.ok(lastLine(w).classList.contains('error'), '/file is refused while File is off');
  assert.match(lastLine(w).textContent, /Not armed: The plan has no batch the Board can read/);
  assert.ok(!$(w, '#plan-confirm'), 'editing the command clears the old action');
  assert.deepEqual(w.planPosts, [], 'nothing is sent before Confirm and run');
  for (const line of ['/review', '/mockup']) {
    await chat(w, line);
    $(w, '#plan-confirm').click();
    await settle(); await settle(); await settle();
  }
  assert.deepEqual(w.planPosts.map((p) => p.url), [`api/plans/${PLAN.id}/review`, `api/plans/${PLAN.id}/mockup`], 'the refused /file sends no filing');
  const [review, mockup] = w.planPosts;
  assert.deepEqual(review, { url: `api/plans/${PLAN.id}/review`, body: { repo: 'sample',
    seats: [{ cli: 'codex', model: 'gpt-6.2-sol', effort: 'medium', lens: 'scope' }], judge: { cli: 'claude', model: 'claude-opus-5-5', effort: 'medium' } } });
  assert.equal(mockup.url, `api/plans/${PLAN.id}/mockup`);
  assert.equal(mockup.body.message, 'Create mockup');
});

// The pick POSTs sent, as [decision, option, rev].
const picks = (w) => w.planPosts.filter((p) => /\/pick$/.test(p.url)).map((p) => [p.body.decision, p.body.option, p.body.rev]);
// The plan list the host gives once it stored option o of D-01 (one more planRev).
const chosen = (o) => () => ({ ok: true, status: 200, json: () => Promise.resolve([{ ...PLAN, planRev: 2, decisions: [{ ...DECISIONS[0], chosen: o }, DECISIONS[1], null] }]) });
const chip = (w, o) => /Saved/.test($(w, `#plan-opt-${o}`).textContent);

// Saved marks could get ahead of the reread, or a note could follow the screen position to another question.
test('Decisions rereads each pick and clear, focuses gaps and keeps unsent notes out of paid turns', async () => {
  const decisions = [
    { id: 'D1', title: 'How long should a filter last?', recommended: 'A', options: [
      { id: 'A', name: 'Only this tab', summary: 'Clears when the tab closes.', cons: 'No shared settings.' },
      { id: 'B', name: 'This device', summary: 'Keeps the filter after a restart.', cons: 'Other users here see it.' }] },
    { id: 'D2', title: 'Where should Clear filter go?', recommended: 'A', options: [
      { id: 'A', name: 'Above the list', summary: 'The active filter stays visible.', cons: 'Uses one row.' },
      { id: 'B', name: 'In a menu', summary: 'Leaves room for more cards.', cons: 'A filter can be easy to miss.' }] },
  ];
  const plan = { ...PLAN, decisions, decisionNames: ['one', 'two'] }, w = await page([structuredClone(plan)], [{ run: 1, role: 'user', text: 'A saved note.' }]);
  $(w, '#plan-stage-2').click();
  const click = (label) => {
    const b = Array.from(w.document.querySelectorAll('.plan-decisions button, .plan-decisions summary'))
      .find((el) => el.textContent.trim() === label);
    assert.ok(b && !b.disabled, label);
    b.click();
  };
  const focus = (label, i) => {
    click(label);
    assert.equal(w.document.activeElement.textContent, decisions[i].title, label);
  };
  let reads = 0;
  w.plansReply = () => ({ ok: true, json: async () => {
    reads++;
    return [{ ...plan, planRev: 1 + picks(w).length, decisions: decisions.map((d) => ({ ...d })) }];
  } });
  const save = async (label, i, option) => {
    const n = picks(w).length, before = reads, same = option === decisions[i].chosen;
    click(label);
    decisions[i].chosen = option;
    await settle(); await settle();
    assert.ok(reads > before, label);
    assert.equal(picks(w).length, n + Number(!same));
    if (!same) assert.deepEqual(picks(w).at(-1), [plan.decisionNames[i], option || 'none', n + 1]);
    assert.deepEqual(pressed(w), option ? [option] : []);
  };
  focus('D2 · Open', 1);
  click('Compare options');
  const details = $(w, '.plan-decisions details');
  assert.ok(details.open);
  assert.match(details.textContent, /Benefit · Leaves room for more cards.*Tradeoff · A filter can be easy to miss/);
  click('Compare options');
  assert.ok(!details.open);
  focus('D1 · Open', 0);
  await save('A · Only this tab Clears when the tab closes. No shared settings. Recommended', 0, 'A');
  assert.ok($(w, '#plan-send-choices').disabled);
  focus('Next open decision', 1);
  const menu = 'B · In a menu Leaves room for more cards. A filter can be easy to miss.';
  await save(menu, 1, 'B');
  const f = $(w, '#plan-dec-custom');
  assert.equal(f.maxLength, 800);
  f.value = 'Keep it visible.'; f.dispatchEvent(new w.Event('input', { bubbles: true }));
  focus('D1 · A', 0);
  assert.equal($(w, '#plan-dec-custom').value, '');
  await save('B · This device Keeps the filter after a restart. Other users here see it.', 0, 'B');
  focus('D2 · B', 1);
  assert.equal($(w, '#plan-dec-custom').value, 'Keep it visible.');
  await save(menu + ' ✓ Saved', 1, 'B');
  click('More options');
  assert.match(barText(w), /Ask the planner for 2 more options of D2/);
  assert.match(barText(w), /Final cost unknown/);
  $(w, '#plan-cancel').click();
  click('Send choices');
  assert.match(barText(w), /Keep it visible/);
  assert.match(barText(w), /Final cost unknown/);
  $(w, '#plan-cancel').click();
  click('Open chat');
  assert.ok($(w, '#plan-chat').open);
  assert.match($(w, '#plan-chat').textContent, /A saved note/);
  $(w, '#plan-chat-toggle').click();
  assert.equal(w.planPosts.length, picks(w).length, 'no paid request');
  await save('Clear pick', 1, undefined);
  await save('A · Above the list The active filter stays visible. Uses one row. Recommended', 1, 'A');
});

test('Send choices refuses a combined turn over the message limit before confirmation', async () => {
  const one = { ...DECISIONS[0], title: 'x'.repeat(20000) };
  const w = await page([{ ...PLAN, decisions: [one], decisionNames: ['d1'] }]);
  $(w, '#plan-stage-2').click();
  $(w, '#plan-send-choices').click();
  assert.match(barText(w), /Shorten the choices/);
  assert.ok(!$(w, '#plan-confirm'));
});

test('More options must show the isolated preview and tradeoffs and let Alt+8 pick the last card', async () => {
  const options = Array.from('ABCDEFGH', (id) => ({ id, name: id }));
  const visualHtml = '<section>Stack</section>';
  Object.assign(options[7], { visualHtml, worksWellWhen: ['Small', 'Narrow'], watchOutFor: ['Scrolling'] });
  const w = await page([{ ...PLAN, decisions: [{ ...DECISIONS[1], options }], decisionNames: ['d2'] }]);
  $(w, '#plan-stage-2').click();
  const frame = $(w, '#plan-opt-H iframe');
  assert.equal(frame.getAttribute('sandbox'), '');
  assert.ok(frame.srcdoc.includes(visualHtml));
  assert.match($(w, '#plan-opt-H .opt-pro').textContent, /Small.*Narrow/);
  assert.match($(w, '#plan-opt-H .opt-con').textContent, /Scrolling/);
  alt(w, 8);
  assert.deepEqual(picks(w), [['d2', 'H', 1]]);
  await settle();
});

// Bug it catches: a pick kept only in the page's memory, so the engine never had it (a reload, or the CLI's next
// `plan pick`, lost it); a card shown as Saved before the plan list read after the pick says so; Alt+n read by e.key
// (a layout's own character, here ¡), a key of the 4 that sends no pick or another card's option, or one let through
// from a field or an overlay; the comparison table's column left on the old option, or a review not marked stale by a
// new pick (or a click on the option already chosen sent as a pick); a card with no picture of its option's layout
// (the mockup's, between its head and its summary), or one whose picture is an empty frame, with none of its layout's
// blocks; and a decision saved as text (null in the plan list) shown, or dropped with no word.
test('stage 2 sends a click or Alt+1 to Alt+4 as `plan pick` and shows Saved from the list read after it', async () => {
  const w = await page();
  $(w, '#plan-stage-2').click();
  assert.match($(w, '.plan-decisions').textContent, /1 decision of the plan could not be read, so it is not shown\./);
  assert.deepEqual([pressed(w), chosenCol(w)], [['A'], ['A: Files', 'none']], 'the record\'s choice');
  // [visual, the picture's class, its blocks]: table 4 bars; split 2 panes of 3 and 2 blocks; grid 4 panes.
  assert.deepEqual(Array.from(w.document.querySelectorAll('.opt-card'), (c) => {
    const pic = c.children[1], mini = pic.firstElementChild;
    return [pic.dataset.visual, mini && mini.className, mini ? mini.querySelectorAll('span').length : 0];
  }), [['table', 'mini mini-table', 4], ['split', 'mini mini-split', 7], ['grid', 'mini mini-grid', 4], ['grid', 'mini mini-grid', 4]]);
  assert.ok($(w, '#plan-opt-A .opt-preview + .opt-what'), 'the picture sits before the summary');
  $(w, '#plan-opt-A').click();
  await settle();
  assert.deepEqual([picks(w), stale(w)], [[], false], 'the option already chosen sends nothing');
  w.plansReply = chosen('B');
  $(w, '#plan-opt-B').click();
  assert.deepEqual(w.planPosts, [{ url: `api/plans/${PLAN.id}/pick`, body: { repo: 'sample', decision: 'd1', option: 'B', rev: 1 } }],
    'the pick goes to the engine under the decision\'s saved name, on the planRev shown');
  assert.deepEqual([pressed(w), chip(w, 'B')], [['A'], false], 'no Saved until the list says so');
  await settle(); await settle();
  assert.deepEqual([pressed(w), chosenCol(w), chip(w, 'B'), chip(w, 'A')], [['B'], ['B: SQLite', 'one file'], true, false], 'the list read after the pick gives B');
  assert.ok(stale(w), 'a new pick marks the review stale');
  w.plansReply = () => chosen(picks(w).pop()[1])();  // the list gives the option the last pick stored, so each Alt+n is a new pick
  for (const n of [1, 4, 3, 2]) { alt(w, n); await settle(); await settle(); }
  assert.deepEqual(picks(w).slice(1), [['d1', 'A', 2], ['d1', 'D', 2], ['d1', 'C', 2], ['d1', 'B', 2]], 'Alt+n sends option n');
  alt(w, 1, $(w, '#plan-chat-input'));
  $(w, '#overlay-bg').hidden = false;
  alt(w, 1);
  await settle();
  assert.equal(picks(w).length, 5, 'not from a field, and not with an overlay open');
});

// Bug it catches: a pick the host refused (here its rev check: the plan changed since the list read) shown as Saved,
// or refused with no word, from a card's click or from the chat; and "Option C" typed in the chat kept in the page and
// not sent to the engine.
test('a pick the host refuses leaves the card as it was and says why in the chat', async () => {
  const w = await page();
  $(w, '#plan-stage-2').click();
  w.pickAnswer = [409, 'conveyor: plan 0123456789ab is at planRev 2, not 1: read it again'];
  $(w, '#plan-opt-B').click();
  await settle(); await settle();
  assert.deepEqual([picks(w), pressed(w), chip(w, 'B'), stale(w)], [[['d1', 'B', 1]], ['A'], false, false], 'the clicked card does not change');
  assert.ok(lastLine(w).classList.contains('error'), 'a refused click is an error line');
  assert.match(lastLine(w).textContent, /D-01: Option B was not stored: conveyor: plan 0123456789ab is at planRev 2, not 1/);
  await chat(w, 'Option C');
  await settle();
  assert.deepEqual(picks(w).slice(1), [['d1', 'C', 1]], 'Option C goes to the engine');
  assert.deepEqual([pressed(w), chip(w, 'C'), stale(w)], [['A'], false, false], 'the card does not change');
  assert.ok(lastLine(w).classList.contains('error'), 'an error line');
  assert.match(lastLine(w).textContent, /D-01: Option C was not stored: conveyor: plan 0123456789ab is at planRev 2, not 1/);
});

test('steering during the list read cannot drop a pick or send it to the new project', async () => {
  const d = full(), r = d.panels.rules.data;
  d.panels.machine.data.repos = ['sample', 'b'];
  r.repos = ['sample', 'b']; r.others = { b: { ...JSON.parse(JSON.stringify(r)), repo: 'b', repos: undefined, others: undefined } };
  const one = { ...PLAN, decisions: [{ ...DECISIONS[1], chosen: 'A' }], decisionNames: ['d1'] };
  const w = await page([one], undefined, d);
  $(w, '#plan-stage-2').click();
  let give;
  w.plansReply = () => ({ ok: true, status: 200, json: () => new Promise((resolve) => { give = resolve; }) });
  $(w, '#plan-opt-A').click();
  await settle();
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([]) });
  $(w, '[data-act="steer-project"][data-project="b"]').click();
  await settle(); await settle();
  assert.equal($(w, '.plan-studio').dataset.repo, 'b');
  give([{ ...one, planRev: 2, decisions: [{ ...DECISIONS[1], chosen: 'B' }] }]);
  await settle(); await settle();
  assert.deepEqual(w.planPosts, [{ url: `api/plans/${PLAN.id}/pick`, body: { repo: 'sample', decision: 'd1', option: 'A', rev: 2 } }]);
});

// Bugs it catches: (1) a click on the option the page shows as chosen dropped, when the engine already holds another
// (a `conveyor.sh plan pick` since the last read): the Board shows A and the engine keeps B. (2) Send choices let
// through after the pick's answer but before the list read after it ends, so the turn names the option from before.
test('a click on the option shown as chosen is sent when the list read again holds another, and Send choices waits for that read', async () => {
  const one = { ...PLAN, decisions: [{ ...DECISIONS[1], chosen: 'A' }], decisionNames: ['d1'] }, w = await page([one]);
  const listOf = (o) => [{ ...one, planRev: 2, decisions: [{ ...DECISIONS[1], chosen: o }] }];
  $(w, '#plan-stage-2').click();
  // The CLI stored B; after the Board's pick, the list gives the option that pick stored.
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve(listOf(picks(w).length ? picks(w).pop()[1] : 'B')) });
  $(w, '#plan-opt-A').click();
  await settle(); await settle();
  assert.deepEqual(picks(w), [['d1', 'A', 2]], 'A goes to the engine on the planRev read again');
  let give;
  w.plansReply = () => ({ ok: true, status: 200, json: () => new Promise((r) => { give = () => r(listOf('B')); }) });
  $(w, '#plan-opt-B').click();
  await settle(); await settle();
  assert.equal(picks(w).length, 2, 'B is sent, and its answer is in');
  assert.ok(give, 'the list read after the pick is in flight');
  $(w, '#plan-send-choices').click();
  await settle();
  assert.deepEqual(w.planPosts.filter((p) => /\/step$/.test(p.url)), [], 'no turn while that read is in flight');
  give(); await settle(); await settle();
  w.plansReply = () => ({ ok: true, json: async () => listOf('B') });
  $(w, '#plan-send-choices').click();
  $(w, '#plan-confirm').click();
  await settle();
  assert.match(w.planPosts.filter((p) => /\/step$/.test(p.url)).map((p) => p.body.message).join('\n'), /D-02 \(Layout\): Option B/);
});

// A failed refresh must block stale choices until Retry list reads the stored pick.
test('a failed list read disables picks and Send choices until Retry list succeeds', async () => {
  const one = { ...PLAN, decisions: [{ ...DECISIONS[1], chosen: 'A' }], decisionNames: ['d1'] }, w = await page([one]);
  const steps = () => w.planPosts.filter((p) => /\/step$/.test(p.url));
  $(w, '#plan-stage-2').click();
  w.plansReply = () => ({ ok: false, status: 504, text: () => Promise.resolve('') });
  $(w, '#plan-opt-B').click();
  await settle(); await settle();
  assert.deepEqual([picks(w), pressed(w)], [[['d1', 'B', 1]], ['A']], 'B is stored, and the list kept from before shows A');
  $(w, '#plan-send-choices').click();
  await settle();
  assert.deepEqual(steps(), [], 'no turn naming the old option');
  assert.ok($(w, '#plan-send-choices').disabled);
  $(w, '#plan-opt-A').click();
  await settle(); await settle();
  assert.equal(picks(w).length, 1, 'no pick on the old list');
  assert.ok($(w, '#plan-opt-A').disabled);
  assert.match($(w, '.plan-studio').textContent, /Could not read plans/);
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([{ ...one, planRev: 2, decisions: [{ ...DECISIONS[1], chosen: 'B' }] }]) });
  $(w, '#plan-retry').click();
  await settle(); await settle();
  $(w, '#plan-opt-A').click();  // a read that succeeds: the engine holds B, so A is sent
  await settle(); await settle();
  assert.deepEqual(picks(w).slice(1), [['d1', 'A', 2]]);
});

// A refresh during a pick must not send the choice to a newer plan started in another tab.
test('a click on the chosen card never sends a pick to a newer plan the read puts in view', async () => {
  const w = await page();
  const newer = { ...PLAN, id: 'fedcba987654', created: '2026-12-08T06:00:00Z', decisions: [{ ...DECISIONS[0], chosen: null }, DECISIONS[1], null] };
  $(w, '#plan-stage-2').click();
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([newer, PLAN]) });
  $(w, '#plan-opt-A').click();
  await settle(); await settle();
  assert.deepEqual(w.planPosts.filter((p) => /\/pick$/.test(p.url)).map((p) => p.url), [], 'the plan clicked holds A already; the newer plan is not changed');
});

// Bug it catches: a change typed to the option picked that leaves the last review shown as current.
test('a change typed to a decision marks the review stale', async () => {
  const w = await page();
  $(w, '#plan-stage-2').click();
  assert.ok(!stale(w));
  const f = $(w, '#plan-dec-custom');
  f.value = 'keep the old name'; f.dispatchEvent(new w.Event('input', { bubbles: true }));
  assert.ok(stale(w));
});

// Bugs it catches: (1) the saved talk was read once a page, so an answer saved after that read (a plan opened while it
// was answering) never showed, even after reopening; it is read again once the plan record changes. (2) The saved
// talk left out the owner's message of every run the chat followed, so the prompt of a turn not sent from the chat box
// (a confirmed mockup, Update mockup from open pins, Start plan) never showed. The answer the chat followed shows once:
// the saved answer is kept and the page's live line of that run is left out.
test('the chat reads the saved talk again when the plan changes, with a mockup turn\'s prompt and its answer once', async () => {
  const w = await page(), first = { run: 1, role: 'user', text: 'Plan the page.' };
  const ask = 'Create mockup';
  let talk = { messages: [first] };
  w.talkReply = () => talk;
  w.logReply = { events: [{ run: 2, kind: 'text', text: '<html>mock done</html>' }, { run: 2, kind: 'end', state: 'done', reason: null }], cursor: 3, more: false };
  await chat(w, '/mockup');
  $(w, '#plan-confirm').click();
  // The host as it is after the run: the plan record changed (planRev), the talk saved with run 1's answer and run 2.
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([{ ...PLAN, planRev: 2 }]) });
  talk = { messages: [first, { run: 1, role: 'assistant', text: 'One page, two panes.' }, { run: 2, role: 'user', text: ask },
    { run: 2, role: 'assistant', text: '<html>mock done</html>' }] };
  await settle(); await settle(); await settle(); await settle();
  const log = $(w, '#plan-chat-log').textContent;
  assert.deepEqual(w.planPosts, [{ url: `api/plans/${PLAN.id}/mockup`, body: { repo: 'sample', message: ask } }]);
  assert.equal(w.talkAsks.length, 2, 'the talk is read again once the plan record changed');
  assert.match(log, /Plan the page\.[\s\S]*One page, two panes\./, 'the answer saved since the first read shows');
  assert.equal(log.split('Plan the page.').length, 2, 'a saved line read again shows once');
  assert.ok(log.includes(ask), 'the saved prompt of the mockup turn shows');
  assert.equal(log.split('<html>mock done</html>').length, 2, 'the answer the chat followed shows once');
});

// Bugs it catches: (1) a run whose answer the chat followed only in part (its live reader moved on) hid the full
// answer saved since, so the chat kept the cut answer; (2) the saved talk was put before the page's own lines, so a
// turn sent with `conveyor.sh plan step` after one sent here showed before it.
test('the saved talk is the one record of a run: the full saved answer, every turn in run order', async () => {
  const w = await page(), r1 = [{ run: 1, role: 'user', text: 'Plan the queue.' }, { run: 1, role: 'assistant', text: 'Two options.' }];
  w.logReply = { events: [{ run: 2, kind: 'text', text: 'The first, as' }, { run: 2, kind: 'end', state: 'done', reason: null }], cursor: 2, more: false };
  // The host as the Board reads it after the turn: run 2 saved whole, and run 3 sent with `conveyor.sh plan step`.
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve(w.planPosts.length ? [{ ...PLAN, planRev: 3, run: 3 }] : [PLAN]) });
  w.talkReply = () => ({ messages: [...r1, { run: 2, role: 'user', text: 'Which one?' }, { run: 2, role: 'assistant', text: 'The first, as it is plain.' },
    { run: 3, role: 'user', text: 'And the locks?' }, { run: 3, role: 'assistant', text: 'None needed.' }] });
  await chat(w, 'Which one?');
  await settle(); await settle(); await settle(); await settle();
  const log = $(w, '#plan-chat-log').textContent;
  assert.match(log, /Plan the queue\.[\s\S]*Two options\.[\s\S]*Which one\?[\s\S]*The first, as it is plain\.[\s\S]*And the locks\?[\s\S]*None needed\./);
  assert.equal(log.split('The first, as').length, 2, 'the cut answer gives way to the saved one');
  assert.equal(log.split('Which one?').length, 2, 'the turn sent here shows once');
});

// Issue 3221. Bug it catches: the planner's answer drawn by the one-line reason part (fill), which cut "1. First item"
// at its ". " into "1." and a line of its own, and showed headings and tables as typed; or a planner's tag drawn as markup.
test('the planner\'s answer is drawn as Markdown: a numbered list, a table, a heading, and a script tag as text', async () => {
  const w = await page(), long = `# Big\n${'x'.repeat(200000)}`;
  w.logReply = { events: [{ run: 2, kind: 'end', state: 'done', reason: null }], cursor: 1, more: false };
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve(w.planPosts.length ? [{ ...PLAN, planRev: 2 }] : [PLAN]) });
  w.talkReply = () => ({ messages: [{ run: 2, role: 'user', text: 'Show me.' }, { run: 2, role: 'assistant', text: '1. First item\n2. Second item' },
    { run: 2, role: 'assistant', text: '## The store\n\n| Store | Locks |\n| --- | --- |\n| Files | no |\n| SQLite | yes |' },
    { run: 2, role: 'assistant', text: 'Run <script>alert(1)</script> now.' }, { run: 2, role: 'assistant', text: long }] });
  await chat(w, 'Show me.');
  await settle(); await settle(); await settle(); await settle();
  const [list, table, tag, big] = Array.from(w.document.querySelectorAll('#plan-chat-log .cli-msg.planner .cli-msg-body'));
  assert.deepEqual(Array.from(list.querySelectorAll('ol'), (o) => Array.from(o.children, (li) => li.textContent)), [['First item', 'Second item']]);
  assert.equal(table.querySelectorAll('table tbody tr').length, 2);
  assert.equal(table.querySelector('h2').textContent, 'The store');
  assert.equal(tag.textContent, 'Run <script>alert(1)</script> now.');
  assert.ok(!$(w, '#plan-chat script'), 'the chat holds no script element');
  assert.ok(!big.querySelector('h1') && big.textContent === long, 'an answer over 200,000 characters is plain text, whole');
});

// Issue 3221. Bug it catches: the blocks the engine saves from an answer drawn as raw JSON code, and its "[mockup v2
// saved]" as text, with no way to the stage that holds them; a block the engine did not save shown as saved: one its
// note names, one of a mockup or draft turn (which saves no decision), one in an HTML block (which the engine does not
// read); a decision block in a list item (which the engine reads) drawn as list text; or a link that opens another
// stage than its own while its stage is shut. Each run is one kind of turn, as planfinish() saves it.
test('saved decision, plan and issues blocks and a saved mockup show as links that open their stage', async () => {
  const w = await page(), json = (id, title) => JSON.stringify({ id, title, options: [{ id: 'A', name: 'Files' }, { id: 'B', name: 'SQLite' }] });
  const dec = (id, title) => `\`\`\`decision\n${json(id, title)}\n\`\`\``, draft = '```plan\n1. First step\n```\n\n```issues\n[{"title":"a"},{"title":"b"}]\n```';
  // D-02 first, so stage 2 opens on it: the link must move it to D-01. A fresh draft: its batch is stored (the plan
  // list's batch, planbatch()), and its review has not passed yet.
  const item = (at, title) => ({ at, title, body: '## Cause\nx', ui: false, mockupLines: null, mockupRanges: null, batchMockup: null, seen: 'none', section: null,
    approved: false, benefit: 'ok' });
  const sha = (c) => c.repeat(64), plan = { ...PLAN, planRev: 2, run: 6, draftRun: 6, saved: { decision: true, mockup: true, review: false, filed: false },
    decisions: [DECISIONS[1], DECISIONS[0]], decisionNames: ['d2', 'd1'], batch: [item(1, 'a'), item(2, 'b')], filing: null,
    mockups: [{ name: 'v1', sha256: sha('a') }, { name: 'v2', sha256: sha('b') }, { name: 'v3', sha256: sha('c') }] };
  const fetch = w.fetch, seen = frameSeen(w, () => 200);  // stage 3 reads its version's page, and its frame is served
  w.fetch = (url, opt) => seen(url, opt) || (!opt && /^plan\/mockup\?/.test(url) ? Promise.resolve({ ok: true, status: 200, text: () => Promise.resolve('<main></main>') }) : fetch(url, opt));
  w.logReply = { events: [{ run: 2, kind: 'end', state: 'done', reason: null }], cursor: 1, more: false };
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve(w.planPosts.length ? [plan] : [PLAN]) });
  w.talkReply = () => ({ messages: [{ run: 2, role: 'user', text: 'Decide.' },
    { run: 2, role: 'assistant', text: `1. The store:\n   \`\`\`decision\n   ${json('D-01', 'Store')}\n   \`\`\`\n\n${dec('D-02', 'Not kept')}\n\n${dec('D-09', 'Gone')}` },
    { run: 2, role: 'note', text: 'decision block 2 not saved: it does not have 2 to 4 options' },
    { run: 3, role: 'user', text: 'Mock it up.' }, { run: 3, role: 'assistant', text: `${dec('D-01', 'Store')}\n\nHere it is.\n\n[mockup v2 saved]` },
    { run: 4, role: 'user', text: 'Write the plan.' }, { run: 4, role: 'assistant', text: `${dec('D-01', 'Store')}\n\n${draft}` },  // an older draft turn
    { run: 5, role: 'user', text: 'Again.' }, { run: 5, role: 'assistant', text: `<details>\n${dec('D-01', 'Store')}\n</details>` },
    { run: 6, role: 'user', text: 'Write the plan.' }, { run: 6, role: 'assistant', text: draft }] });
  await chat(w, 'Decide.');
  await settle(); await settle(); await settle(); await settle();
  const bodies = Array.from(w.document.querySelectorAll('#plan-chat-log .cli-msg.planner .cli-msg-body')), [body, mock, old, html, fresh] = bodies;
  const btns = (t) => Array.from(w.document.querySelectorAll('#plan-chat-log button')).filter((b) => b.textContent === t), btn = (t) => btns(t)[0];
  assert.equal(bodies.length, 5);
  assert.ok(btn('Decision D-01: Store') && body.querySelector('ol li button'), 'the decision block in a list item is one button');
  assert.doesNotMatch(body.textContent, /"id":"D-01"/, 'and no JSON text of it');
  assert.match(body.querySelector('pre').textContent, /"id":"D-02"/, 'a block the engine noted as not saved stays code');
  assert.ok(!btn('Decision D-09: Gone') && /Decision D-09: Gone/.test(body.textContent), 'a decision the plan no longer has is plain text');
  for (const [b, what] of [[mock, 'a mockup turn'], [old, 'a draft turn'], [html, 'an HTML block']]) assert.match(b.querySelector('pre').textContent, /"id":"D-01"/, `a decision block of ${what} stays code`);
  assert.equal(btns('Decision D-01: Store').length, 1, 'no other block is a button of D-01');
  assert.ok(/Plan draft/.test(fresh.textContent) && fresh.querySelector('ol li').textContent === 'First step', 'the plan block as Markdown under Plan draft');
  // Bug it catches (review F2 of #3216): with the review not passed, stage 5 was shut and this line plain text, so the
  // drafted issues could not be seen while the review ran or after it failed.
  assert.ok(btn('Issues draft: 2 issues'), 'with no review passed yet, the stored batch opens stage 5: the line is its button');
  btn('Mockup v2').click();
  await settle(); await settle();
  assert.equal($(w, '#plan-mock-ver').value, 'v2', 'stage 3 at v2, not the newest v3');
  btn('Decision D-01: Store').click();
  await settle();
  assert.equal($(w, '.plan-decisions [aria-current="step"]').textContent, 'D-01 · A', 'stage 2 with D-01 in view, not the first decision D-02');
  assert.equal($(w, '#plan-question').textContent, 'Store', 'the chat link opens the saved question');
  btn('Issues draft: 2 issues').click();
  await settle(); await settle();
  assert.ok($(w, '.plan-stage[data-stage="5"]'), 'stage 5, with no review passed');
  assert.equal(w.document.querySelectorAll('#plan-file-preview .plan-file-issue').length, 2, 'it shows the 2 drafted issues');
});

// Bug it catches: a saved-talk read that failed was kept as the read of that plan record, so the chat never asked
// again (until the plan changed or the page loaded again) and stayed without its conversation.
test('a saved-talk read that failed is asked for again at the next draw, its error said once', async () => {
  const older = { ...PLAN, id: 'ba9876543210', created: '2026-12-07T05:00:00Z' }, w = await page([PLAN, older]), fetch = w.fetch;
  let down = true;
  w.talkReply = () => ({ messages: [{ run: 1, role: 'user', text: 'Plan the queue.' }, { run: 1, role: 'assistant', text: 'Two options.' }] });
  w.fetch = (url, opt) => (down && url.startsWith(`api/plans/${older.id}/talk?`) ? Promise.resolve({ ok: false, status: 504, json: () => Promise.resolve({}) }) : fetch(url, opt));
  $(w, '#plan-back').click();
  $(w, `#plan-resume-${older.id}`).click();  // the talk request times out over SSH
  await settle(); await settle();
  assert.doesNotMatch($(w, '#plan-chat-log').textContent, /Two options/);
  down = false;  // the host is reachable again: open the other plan, then resume this one
  $(w, '#plan-prev').click(); $(w, `#plan-resume-${PLAN.id}`).click();
  $(w, '#plan-prev').click(); $(w, `#plan-resume-${older.id}`).click();
  await settle(); await settle();
  const log = $(w, '#plan-chat-log').textContent;
  assert.match(log, /Plan the queue\.[\s\S]*Two options\./, 'the talk is read again once the host answers');
  assert.equal(log.split('could not read the saved talk').length, 2, 'the error is said once');
});

// Bug it catches: the console missing on a stage, an inline style, or user or model text drawn as markup; or the
// stepper's foot (Previous stage, Next stage) drawn above the chat on a stage, where the mockup has it under the chat
// on every stage (stages 1 to 4 had it above, so the Board's default view, stage 1, did not match the mockup).
test('the chat console shows on stages 1 to 5 above the foot, with no inline style, and draws typed text as text', async () => {
  const all = { decision: true, filed: true, mockup: true, review: true };
  const w = await page([{ ...PLAN, title: '<img src=x>', saved: all }]);
  for (const n of [1, 2, 3, 4, 5]) {
    $(w, `#plan-stage-${n}`).click();
    assert.ok($(w, `.plan-stage[data-stage="${n}"]`) && $(w, '#plan-chat #plan-chat-input'), `stage ${n}`);
    assert.ok($(w, '#plan-chat').compareDocumentPosition($(w, '#plan-next')) & w.Node.DOCUMENT_POSITION_FOLLOWING,
      `stage ${n}: the foot comes after the chat, as in the mockup`);
  }
  await chat(w, '/<i>x</i>');
  const p = $(w, '#panel-plan');
  assert.ok(!p.querySelector('#plan-chat img, #plan-chat i'));
  assert.match($(w, '#plan-chat').textContent, /<img src=x>[\s\S]*\/<i>x<\/i>/);
  assert.deepEqual(Array.from(p.querySelectorAll('[style]'), (e) => e.outerHTML.slice(0, 80)), []);
});

// Issue 3194. Bug it catches: a plan that runs on the cards' own Claude account (its start event's sharedAccount, on a
// host with one login) gave no word that it spends the limit that holds the cards back; or a run on an account of its
// own said it did. Review E1: the line was lost once the Board was reloaded, as only a live run's events set it (the
// plan list's sharedAccount is read here). Review E2: one flag for the project showed it on another plan.
test('a plan whose start event has sharedAccount says under the planner that it spends the cards\' usage limit, another does not', async () => {
  const shared = { ...PLAN, id: 'ba9876543210', created: '2026-12-07T05:00:00Z', sharedAccount: true };
  const other = { ...PLAN, id: 'cafe00000000', created: '2026-12-06T05:00:00Z', sharedAccount: false };
  const w = await page([{ ...PLAN, sharedAccount: false }, shared, other]);  // a new page: the Board as it is after a reload
  const line = () => $(w, '.plan-shared');
  const open = async (id) => {
    if ($(w, '#plan-prev')) $(w, '#plan-prev').click();
    $(w, `#plan-resume-${id}`).click(); await settle(); await settle();
  };
  await open(shared.id);
  assert.equal(line() && line().textContent, 'This plan spends the same Claude usage limit as the cards.', 'the listed sharedAccount shows after a reload');
  // The planner's chip is in the stepper's head: the line is the first under it.
  assert.ok(!line().previousElementSibling && line().parentElement.previousElementSibling.classList.contains('plan-stepper'), 'the line is under the planner');
  await open(PLAN.id);
  assert.ok(!line(), 'a plan the list gives no sharedAccount shows no line');
  w.logReply = { events: [{ run: 2, kind: 'start', cli: 'claude', sharedAccount: true }], cursor: 3, more: false };
  await chat(w, 'Second turn');
  assert.ok(line(), 'a live start event with sharedAccount shows the line before the list is read again');
  await open(other.id);
  assert.ok(!line(), 'the live start event of one plan shows no line on another');
});

// Review E4 of issue 3194. Bug it catches: the start event of run 2, kept from the live read, overrode the plan list's
// sharedAccount of run 3 of the same plan (started since with `conveyor.sh plan step`, on an account of its own), so
// the line said run 3 spends the cards' usage limit.
test('a kept start event of an older run says nothing of a newer run of the same plan in the plan list', async () => {
  const w = await page();
  // The host as the Board reads it after the turn: run 2 (the turn sent here) started on the cards' account, and run
  // 3 started since, with no sharedAccount.
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve(w.planPosts.length ? [{ ...PLAN, planRev: 3, run: 3, sharedAccount: false }] : [PLAN]) });
  w.logReply = { events: [{ run: 2, kind: 'start', cli: 'claude', sharedAccount: true }, { run: 2, kind: 'text', text: 'Run two answer.' }], cursor: 2, more: false };
  await chat(w, 'Second turn');
  await settle(); await settle();
  assert.match($(w, '#plan-chat-log').textContent, /Run two answer\./, 'run 2\'s log, with its start event, is read');
  assert.ok(!$(w, '.plan-shared'), 'run 3 in the plan list, with no sharedAccount, shows no line');
});

// Bug it catches: Send choices that sends a pick again (each pick went to the engine when it was clicked, so a second
// `plan pick` adds a planRev for no change), or a turn that leaves out the choice the plan saved or the change typed
// to it. With one decision saved as d1 and B chosen, Send choices sends one turn and no pick.
test('Send choices sends the choices the plan saved as one planner turn, and no pick', async () => {
  // The direct review link should open the review without posting a turn.
  const one = { ...PLAN, saved: { ...NONE, decision: true }, decisions: [{ ...DECISIONS[1], chosen: 'B' }], decisionNames: ['d1'] }, w = await page([one]);
  $(w, '#plan-stage-2').click();
  $(w, '#plan-dec-review').click();
  assert.ok($(w, '.plan-stage[data-stage="4"]'));
  $(w, '#plan-stage-2').click();
  const f = $(w, '#plan-dec-custom');
  f.value = 'keep two tabs'; f.dispatchEvent(new w.Event('input', { bubbles: true }));
  $(w, '#plan-send-choices').click();
  $(w, '#plan-confirm').click();
  await settle(); await settle(); await settle();
  assert.deepEqual(w.planPosts.map((p) => p.url), [`api/plans/${PLAN.id}/step`]);
  assert.match(w.planPosts[0].body.message, /D-02 \(Layout\): Option B, changed: keep two tabs/);
});

// Bug it catches: a running plan opened while the page followed another plan's run was never followed,
// as the page followed a live run only when it followed no log at all.
test('a running plan opened while another plan\'s run is followed has its own log read', async () => {
  const newer = { ...PLAN, state: 'running', run: 2 }, older = { ...PLAN, id: 'fedcba987654', state: 'running', run: 3, created: '2026-12-08T04:00:00Z' };
  const w = await page([newer, older]);
  assert.deepEqual(w.logAsks, [`api/plans/${PLAN.id}/log?repo=sample&cursor=0`], 'the newer plan is in view and followed');
  if ($(w, '#plan-prev')) $(w, '#plan-prev').click();
  $(w, `#plan-resume-${older.id}`).click(); await settle(); await settle();
  advance(w, 5000); await settle(); await settle();  // the page's own 5 s list read, while a plan runs
  assert.ok(w.logAsks.includes(`api/plans/${older.id}/log?repo=sample&cursor=0`), w.logAsks.join('\n'));
});

// Bug it catches: the page's timed list read drew the stepper again and gave the focus back to the Start plan brief
// or the chat draft with its caret at the end, so a key typed after it went to the end of the text, not where the
// caret was.
test('a timed list read keeps the caret where it was in the brief and in the chat draft', async () => {
  const w = await page([{ ...PLAN, state: 'running', run: 2 }]);
  $(w, '#plan-show-chat').click();
  for (const id of ['#plan-chat-input', '#plan-brief']) {
    if (id === '#plan-brief') {
      $(w, '#plan-back').click();
      $(w, '#plan-new').click();
    }
    const f = $(w, id);
    assert.ok(f, `${id} is on the page`);
    f.value = 'keep the queue'; f.dispatchEvent(new w.Event('input', { bubbles: true }));
    f.focus(); f.setSelectionRange(5, 8);
    advance(w, 5000); await settle(); await settle();  // the page's own 5 s list read, while a plan runs
    const g = $(w, id);
    assert.notEqual(g, f, `${id}: the read drew the field again`);
    assert.equal(w.document.activeElement, g, id);
    assert.deepEqual([g.value, g.selectionStart, g.selectionEnd], ['keep the queue', 5, 8], id);
  }
});

test('Close and section links leave chat without sending, and a refused reseated turn keeps later typing', async () => {
  const w = await page();
  for (const label of ['Close', 'Decisions', 'Mockup', 'Review', 'Issues']) {
    $(w, '#plan-show-chat').click();
    assert.ok($(w, '#plan-chat').open);
    [...w.document.querySelectorAll('#plan-chat button')].find((b) => b.textContent === label).click();
    assert.ok(!$(w, '#plan-chat').open);
    if (label !== 'Close') assert.ok($(w, '[aria-current="step"]').textContent.includes(label));
  }
  $(w, '#plan-show-chat').click();
  for (const [id, label] of [['model', 'Codex · gpt-6.2-sol'], ['effort', 'high']]) {
    const menu = $(w, '#plan-chat-' + id);
    menu.value = [...menu.options].find((o) => o.textContent === label).value;
    menu.dispatchEvent(new w.Event('change', { bubbles: true }));
  }
  const type = (value) => {
    const f = $(w, '#plan-chat-input');
    f.value = value; f.dispatchEvent(new w.Event('input', { bubbles: true }));
  };
  type('Keep the clear action visible.');
  $(w, '#plan-chat-form button').click();
  assert.deepEqual(w.planPosts, []);
  assert.match($(w, 'dialog.plan-confirm').textContent, /codex · gpt-6\.2-sol · high.*Final cost unknown/s);
  let release;
  const gate = new Promise((resolve) => { release = resolve; }), fetch = w.fetch;
  w.fetch = (url, opt) => opt && url.endsWith('/step') ? gate.then(() => fetch(url, opt)) : fetch(url, opt);
  w.stepAnswer = [409, 'Plan changed'];
  $(w, '#plan-confirm').click();
  await settle(); await settle();
  assert.equal($(w, '#plan-chat-input').value, 'Keep the clear action visible.');
  type('Later typing');
  release(); await settle(); await settle();
  assert.deepEqual(w.planPosts[0].body.seat, { cli: 'codex', model: 'gpt-6.2-sol', effort: 'high' });
  assert.match(lastLine(w).textContent, /Plan changed/);
  assert.equal($(w, '#plan-chat-input').value, 'Later typing');
});

// Issue 3222 (M1713-1738). Bug it catches: ArrowUp in the chat input that did not walk back through the lines sent
// from the page, or that walked while the input holds a line break (where it moves the caret). Review E5 of issue
// 3222: the second line sent has a line break, so a walk that stopped at any text with one was trapped on it once
// ArrowUp put it in the input.
test('ArrowUp twice after 2 lines sent with Send gives the first line, and ArrowDown goes back to the draft', async () => {
  // A plan whose each run ends at once: a line with no plan, or sent while a run is live, is refused and kept typed
  // (issue 3237 C5), and is no line sent.
  const w = await page();
  w.logReply = { events: [{ run: 2, kind: 'end', state: 'done', reason: null }], cursor: 1, more: false };
  for (const v of ['first line', 'second\nline']) {
    const f = $(w, '#plan-chat-input');
    f.value = v; f.dispatchEvent(new w.Event('input', { bubbles: true }));
    $(w, '#plan-chat-form button[type="submit"]').click();
    $(w, '#plan-confirm').click();
    await settle(); await settle(); await settle();
  }
  assert.equal(w.planPosts.length, 2, 'both lines are sent as turns');
  const f = $(w, '#plan-chat-input');
  assert.equal(f.value, '');
  key(w, 'ArrowUp', f);
  assert.equal($(w, '#plan-chat-input').value, 'second\nline');
  key(w, 'ArrowUp', f);
  assert.equal($(w, '#plan-chat-input').value, 'first line', 'the walk goes on past the line with a line break it put in');
  key(w, 'ArrowDown', f); key(w, 'ArrowDown', f);
  assert.equal($(w, '#plan-chat-input').value, '', 'the draft after the newest line');
  f.value = 'two\nlines'; f.dispatchEvent(new w.Event('input', { bubbles: true }));
  key(w, 'ArrowUp', f);
  assert.equal($(w, '#plan-chat-input').value, 'two\nlines', 'a line break keeps the arrows for the caret');
});

// Issue 3222 (M1684-1688). Bug it catches: a planner message with no cost of its run or no time, or a cost chip on a
// message whose talk line has no usd (a plan made before usd was written).
test('a planner message whose talk line has usd 0.08 shows the chip $0.08 and its time; one with no usd shows no chip', async () => {
  const w = await page([PLAN], [{ run: 1, role: 'user', text: 'Plan it.', time: '2026-12-08T05:00:10Z' },
    { run: 1, role: 'assistant', text: 'Two options.', time: '2026-12-08T05:01:20Z', usd: 0.08 },
    { run: 2, role: 'assistant', text: 'Older answer.', time: '2026-12-08T05:02:40Z' }]);
  const metas = Array.from(w.document.querySelectorAll('#plan-chat-log .cli-msg .cli-msg-meta'));
  assert.equal(metas.length, 3);
  assert.deepEqual(metas.map((m) => Array.from(m.querySelectorAll('.chip'), (c) => c.textContent)), [[], ['$0.08'], []]);
  // Each line's own minute and second (the tests' time zone is a whole hour off UTC), so one time on every line fails.
  assert.deepEqual(metas.map((m) => (m.querySelector('.cli-msg-when').textContent.match(/\d\d:\d\d(?=\D*$)/) || [''])[0]), ['00:10', '01:20', '02:40']);
});

// Bug it catches: the walk of ArrowUp was the project's, so ArrowDown in another plan's input put the first plan's draft
// in place of its own. Review E6 of issue 3222: a walk started in plan B took the place of plan A's, so back in plan A,
// ArrowDown gave plan B's draft and plan A's draft was lost.
test('ArrowDown in another plan\'s input keeps that plan\'s draft, never the draft typed in the plan before', async () => {
  const older = { ...PLAN, id: 'fedcba987654', created: '2026-12-08T04:00:00Z' };
  const w = await page([PLAN, older]);
  await chat(w, '/help');
  const type = (v) => { const f = $(w, '#plan-chat-input'); f.value = v; f.dispatchEvent(new w.Event('input', { bubbles: true })); };
  const open = async (id) => { if ($(w, '#plan-prev')) $(w, '#plan-prev').click(); $(w, `#plan-resume-${id}`).click(); await settle(); await settle(); };
  type('A draft'); key(w, 'ArrowUp', $(w, '#plan-chat-input'));
  assert.equal($(w, '#plan-chat-input').value, '/help');
  await open(older.id);
  type('B draft'); key(w, 'ArrowDown', $(w, '#plan-chat-input'));
  assert.equal($(w, '#plan-chat-input').value, 'B draft');
  key(w, 'ArrowUp', $(w, '#plan-chat-input'));
  assert.equal($(w, '#plan-chat-input').value, '/help', 'plan B walks the project\'s sent lines too');
  await open(PLAN.id);
  assert.equal($(w, '#plan-chat-input').value, '/help', 'plan A shows the line its walk put in');
  key(w, 'ArrowDown', $(w, '#plan-chat-input'));
  assert.equal($(w, '#plan-chat-input').value, 'A draft', 'plan A\'s draft, not plan B\'s');
});

// Bug it catches: a quick command sent while ArrowUp showed a sent line started the walk again, so ArrowDown no longer
// gave back the draft typed before ArrowUp.
test('a quick command sent after ArrowUp keeps the walk: ArrowDown still gives back the draft', async () => {
  const w = await page();
  await chat(w, '/help');
  const f = $(w, '#plan-chat-input');
  f.value = 'draft'; f.dispatchEvent(new w.Event('input', { bubbles: true }));
  key(w, 'ArrowUp', f);
  Array.from(w.document.querySelectorAll('#plan-chat .cli-chip')).find((b) => b.textContent === '/help').click();
  await settle();
  assert.equal($(w, '#plan-chat-input').value, '/help', 'a quick command leaves the field as it was');
  key(w, 'ArrowDown', $(w, '#plan-chat-input')); key(w, 'ArrowDown', $(w, '#plan-chat-input'));
  assert.equal($(w, '#plan-chat-input').value, 'draft');
});

// Bug it catches: a live answer showed the time the page began to follow its run, not the time of the run's start
// event.
test('a live answer of a run opened while it runs shows the time of its start event', async () => {
  const w = await page([{ ...PLAN, state: 'running', run: 2 }]);
  w.logReply = { events: [{ run: 2, kind: 'start', time: '2026-12-08T04:59:10Z' }, { run: 2, kind: 'text', text: 'Thinking.' }], cursor: 3, more: false };
  later(w); await settle(); await settle();
  const ans = lastLine(w);
  assert.match(ans.textContent, /Thinking\./);
  assert.match(ans.querySelector('.cli-msg-when').textContent, /59:10\D*$/);
});

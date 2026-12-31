// SPDX-License-Identifier: Apache-2.0
// Plan links: /?repo=<repo>&plan=<id>#plan/<step> opens a saved plan, or says why it does not.
import assert from 'node:assert/strict';
import { deliver, settle, full, cases, $ } from './dashboard-view.helpers.mjs';
import { v2, showAt } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);

const PLAN = { id: '0123456789ab', title: 'Newest plan', planRev: 1, cli: 'claude', model: 'claude-opus-5-5', effort: 'high', planusd: 5, state: 'done', run: 1,
  created: '2026-12-08T05:00:00Z', updated: '2026-12-08T05:01:00Z', reason: '', spent: 0.12 };
const LINKED = { ...PLAN, id: 'fedcba987654', title: 'Linked plan', batchFresh: true,
  batch: [{ at: 1, title: 'Add links', body: '## Done when\n- Shown.', ui: false, mockupLines: null, mockupRanges: null,
    batchMockup: null, seen: 'none', section: null, approved: false, benefit: 'ok' }] };
const TRASHED = { ...PLAN, id: 'aaaaaaaaaaaa', title: 'Trashed plan', deletedAt: PLAN.updated };
const GONE = 'bbbbbbbbbbbb';
const ok = (list) => ({ ok: true, status: 200, json: () => Promise.resolve(list) });

// Two projects: sample, which the server steers for none, holds PLAN alone; b holds all three plans.
function twoProjects() {
  const d = full(), r = d.panels.rules.data;
  d.panels.machine.data.repos = ['sample', 'b'];
  r.repos = ['sample', 'b'];
  r.others = { b: { ...JSON.parse(JSON.stringify(r)), repo: 'b', repos: undefined, others: undefined } };
  return d;
}
const plans = (url) => ok(url.includes('repo=b&') ? [PLAN, LINKED, TRASHED] : [PLAN]);
async function open(query, reply = plans) {
  const w = v2({ query });
  w.plansReply = reply;
  deliver(w, twoProjects());
  await settle(); await settle();
  return w;
}
const step = (w) => $(w, '#subribbon [aria-selected=true]').dataset.sub;
const param = (w, name) => new URL(w.location.href).searchParams.get(name);
function assertNotice(w, text) {
  const bar = $(w, '#plan-bar');
  assert.equal(bar.hidden, false);
  assert.equal(bar.dataset.tone, 'warn');
  assert.equal(bar.querySelector('.plan-bar-what').textContent, text);
  assert.equal(step(w), 'brief');
  assert.equal(w.document.documentElement.dataset.ctSub, 'brief');
  assert.equal(param(w, 'view'), 'brief');
  assert.equal(param(w, 'plan'), null);
  assert.equal($(w, '.plan-head .plan-id-chip'), null, 'no other plan opens in place of the linked one');
}

// Bug each catches: the link opens the first active plan (PLAN) or the default project (sample), or ignores its step.
for (const name of ['decisions', 'draft', 'file']) {
  test(`a plan link selects its project and opens its plan at ${name}`, async () => {
    const w = await open(`?repo=b&plan=${LINKED.id}#plan/${name}`);
    assert.equal($(w, '#page-scope').textContent, 'b');
    assert.equal($(w, '.plan-head .plan-id-chip').textContent, LINKED.id);
    assert.equal(step(w), name);
    assert.equal(param(w, 'plan'), null, 'a reload does not open the plan again');
  });
}

// Bug it catches: a File link to a plan with no draft and no filing record opens Draft & Review.
test('a plan link at file opens the File step of a plan with no draft', async () => {
  const w = await open(`?repo=b&plan=${PLAN.id}#plan/file`);
  assert.equal($(w, '.plan-head .plan-id-chip').textContent, PLAN.id);
  assert.equal(step(w), 'file');
  assert.equal(param(w, 'view'), 'file');
  assert.equal($(w, '#plan-file-preview').dataset.plan, PLAN.id);
  assert.match($(w, '#plan-file-reason').textContent, /Draft the issues before you file them\./);
  assert.ok(Array.from($(w, '#plan-file-bar').querySelectorAll('button')).every((b) => b.disabled), 'nothing to check or file yet');
  $(w, '#plan-document').click();
  assert.equal(step(w), 'draft');
  assert.equal($(w, '#plan-file-step').disabled, true, 'the tab is off again once the reader leaves the step');
});

// Bug it catches: a Brief link selects the first active plan, so the later steps open that one.
test('a plan link at brief selects its plan on the list', async () => {
  const w = await open(`?repo=b&plan=${LINKED.id}#plan/brief`);
  assert.equal(step(w), 'brief');
  assert.equal($(w, '#plan-subbar-target').textContent, LINKED.title);
  $(w, '#plan-stage-2').click();
  assert.equal($(w, '.plan-head .plan-id-chip').textContent, LINKED.id);
});

// Bug it catches: a Show filter in the address keeps the link on the filtered project.
test('a plan link opens its project over a Show filter that names another', async () => {
  const w = await open(`?project=sample&repo=b&plan=${LINKED.id}#plan/decisions`);
  assert.equal($(w, '.plan-head .plan-id-chip').textContent, LINKED.id);
  assert.equal(param(w, 'project'), null);
});

// Bug each catches: a link that cannot open says nothing, or another saved plan opens at the step it asked for.
for (const [why, repo, id, text] of [
  ['a trashed plan', 'b', TRASHED.id, `Plan ${TRASHED.id} is in Trash — restore it to open.`],
  ['a missing plan', 'b', GONE, `Plan ${GONE} was not found in b.`],
  ['a malformed plan ID', 'b', 'FEDCBA987654', 'The plan ID in this link is not valid.'],
  ['an unknown project', 'nope', LINKED.id, 'The project nope in this link is not on this Board.'],
]) {
  test(`a plan link to ${why} shows an amber notice on Brief & Plans`, async () => {
    const w = await open(`?repo=${repo}&plan=${id}#plan/decisions`);
    assertNotice(w, text);
  });
}

// Bug it catches: a first list read that fails uses up the link, or reports the plan as missing.
test('a plan link waits through a failed list read and opens after Retry list', async () => {
  let down = true;
  const w = await open(`?repo=b&plan=${LINKED.id}#plan/decisions`, (url) => (down
    ? { ok: false, status: 500, text: () => Promise.resolve('no list') } : plans(url)));
  assert.equal($(w, '.plan-head .plan-id-chip'), null);
  assert.equal($(w, '#plan-bar').hidden, true);
  assert.equal(param(w, 'plan'), LINKED.id);
  down = false;
  $(w, '#plan-retry').click();
  await settle(); await settle();
  assert.equal($(w, '.plan-head .plan-id-chip').textContent, LINKED.id);
  assert.equal(step(w), 'decisions');
});

// Bug it catches: the plan ID goes with the reader to another project, which reports it as missing there.
test('picking another project in Show before the list loads drops the link', async () => {
  let send;
  const w = await open(`?repo=b&plan=${LINKED.id}#plan/decisions`, (url) => (url.includes('repo=b&')
    ? new Promise((done) => { send = () => done(plans(url)); }) : plans(url)));
  assert.equal(param(w, 'plan'), LINKED.id);
  showAt(w, 'sample');
  await settle(); await settle();
  assert.equal(param(w, 'repo'), 'sample');
  assert.equal(param(w, 'plan'), null);
  send();
  await settle(); await settle();
  assert.equal($(w, '#plan-bar').hidden, true, 'no notice for a plan of the project left');
  assert.equal($(w, '#page-project').textContent, 'sample');
});

// Bug it catches: the link stays in the address after the reader leaves Plan, and opens the plan when they return.
test('leaving Plan before the list loads drops the link', async () => {
  const w = await open(`?repo=b&plan=${LINKED.id}#plan/decisions`, () => new Promise(() => {}));
  assert.equal(param(w, 'plan'), LINKED.id);
  $(w, '#nav-queue').click();
  assert.equal(param(w, 'plan'), null);
});

// SPDX-License-Identifier: Apache-2.0
// The saved document and its draft editor.
import assert from 'node:assert/strict';
import { deliver, settle, advance, tick, fullOn, cases, $, read, STUB_RO } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const full = () => fullOn('github');
const ID = '0123456789ab';
const SEE = '## What customers or staff will see';
const B1 = '## Cause\nThe plan needs one parent.\n\nBenefit: one place to follow the plan.\n\n## Done when\n- Each child is a part of it.';
// @2, a UI child with a visible change of wording see; its Done when has `Start` in backticks, kept as written.
const B2 = (see) => `## Cause\nNo start.\n\nBenefit: a plan can start.\n\n${SEE}\n${see}\n\nMockup lines: M1-5\n\n## Done when\n- The \`Start\` button shows.`;
const B3 = '## Cause\nA batch is lost.\n\nBenefit: Not measured.\n\n## Done when\n- The batch is kept.';
// Each issue as planbatch() gives it: the engine's own reading of its visible change (seen, section, approved), Benefit
// and UI child, with the ranges of a UI child in the mockup the batch names (v1), which the Board takes as given.
const item = (at, title, body, more) => ({ at, title, body, ui: false, mockupLines: null, mockupRanges: null, batchMockup: 'v1', seen: 'none', section: null,
  approved: false, benefit: 'ok', ...more });
const batch = (see) => [item(1, 'Plan stepper', B1), item(2, 'Start button', B2(see), { ui: true, mockupLines: 'Mockup lines: M1-5', mockupRanges: [[1, 5]], seen: 'change', section: see }),
  item(3, 'Plan batch store', B3, { benefit: 'hold' })];
const WORDS = 'A Start button shows on the Plan tab.';
const decisions = [{ id: 'D-01', title: 'Layout', options: [{ id: 'A', name: 'Rows' }, { id: 'B', name: 'Grid' }], chosen: 'B' }];
// A plan record as `conveyor.sh plan list` gives it (lib/planrun.sh planlist()): stages 1 to 4 saved, so stage 5 is
// open; its batch (planbatch()) and no filing yet (planfiling()).
const PLAN = { id: ID, planRev: 3, cli: 'claude', model: 'claude-opus-5-5', effort: 'high', planusd: 5, state: 'done', run: 1,
  created: '2026-12-08T05:00:00Z', updated: '2026-12-08T05:01:00Z', reason: '', spent: 0.12,
  saved: { decision: true, filed: false, mockup: true, review: true }, mockups: [], batch: batch(WORDS), filing: null };
const issue = (at, title, more) => ({ at, title, state: 'unfiled', url: null, number: null, ready: false, attached: at === 1 ? null : false, ui: at === 2, mockup: false, ...more });
async function page(plan, extra = '', draftReady, step = '#plan-document', d = full()) {
  const w = v2({ query: '?tab=plan', extra }), fetch = w.fetch;
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([plan]) });
  w.planPosts = [];
  w.draftReply = (url) => {
    w.draftReads = (w.draftReads || 0) + 1;
    assert.equal(url, `api/plans/${ID}/draft?repo=sample`);
    const issues = (plan.batch?.length === 1 ? plan.batch : batch(WORDS)).map(({ title, body }) => ({ title, body }));
    if (issues[2]) issues[2].body += '\nDepends on: @2\n';
    const draft = { rev: plan.planRev, markdown: '# Saved\n', issues, mockup: 'v1' };
    return draftReady ? draftReady.then(() => draft) : draft;
  };
  w.fetch = (url, opt) => {
    if (opt?.method !== 'POST' || !/^api\/plans\//.test(url)) return fetch(url, opt);
    assert.equal(opt.method, 'POST', url);
    w.planPosts.push({ url, body: JSON.parse(opt.body) });
    const a = w.editReply || { status: 200, text: 'OK' };
    return Promise.resolve({ ok: a.status === 200 || a.status === 202, status: a.status, text: () => Promise.resolve(a.text) });
  };
  deliver(w, d);
  await settle(); await settle();
  $(w, '.saved-card .btn-primary').click();
  $(w, step).click();
  await settle();
  return w;
}
const filePage = (plan, d) => page(plan, '', undefined, '#plan-file-step', d);
// Bug it catches (#4725): the update of a Linear plan's issue, and the receipt of its filing, named a GitHub issue and
// `#n`, and a filed issue opened a GitHub address made from its number.
test('a plan of a Linear project updates and files Linear issues by key', async () => {
  const plan = { ...PLAN, batchFresh: true, issueNum: 99, issueKey: 'ENG-99', issueUrl: 'https://example.com/ENG-99', issueTarget: 'linear:ENG' };
  const w = await page(plan, '', undefined, '#plan-document', fullOn('linear'));
  const go = $(w, '#btn-update-issue');
  assert.match(go.textContent, /Update Linear issue ENG-99/);
  assert.equal(go.disabled, false);
  assert.doesNotMatch(w.document.querySelector('#ct-plan, main').outerHTML, /GitHub issue/);
  go.click();
  assert.equal($(w, '#plan-confirm-title').textContent, 'Update Linear issue');
  const main = (await filePage(LINEAR_DONE, fullOn('linear'))).document.querySelector('#ct-plan, main');
  assert.deepEqual(linksOf(main), ['https://example.com/ENG-12', 'https://example.com/ENG-13', 'https://example.com/ENG-14']);
  assert.match(main.textContent, /ENG-13/);
  assert.doesNotMatch(main.outerHTML, /GitHub issue|#13\b|github\.com/);
});
const filed = (at, title, key) => issue(at, title, { state: 'filed', number: Number(key.slice(4)), key, url: `https://example.com/${key}`, ready: true, attached: at === 1 ? null : true });
const LINEAR_DONE = { ...PLAN, batchFresh: true, saved: { ...PLAN.saved, filed: true },
  filing: { state: 'done', reason: null, running: false, repo: 'linear:ENG', tracker: 'linear',
    issues: [filed(1, 'Plan stepper', 'ENG-12'), filed(2, 'Start button', 'ENG-13'), filed(3, 'Plan batch store', 'ENG-14')] } };
const linksOf = (main) => [...new Set([...main.querySelectorAll('a[href*="ENG-1"]')].map((a) => a.href))].sort();
// Bug it catches (#4725): once the project had moved to Local Markdown, the receipt of a Linear filing opened the
// project's own issue of the same number.
test('the receipt of a Linear filing links to Linear after the project moved to Local Markdown', async () => {
  const main = (await filePage(LINEAR_DONE, fullOn('local'))).document.querySelector('#ct-plan, main');
  assert.equal(main.querySelector('.local-issue-link'), null);
  assert.deepEqual(linksOf(main), ['https://example.com/ENG-12', 'https://example.com/ENG-13', 'https://example.com/ENG-14']);
});
// Bug it catches (#4725): a plan kept from when its project was on GitHub showed "Update GitHub issue #12" in a project
// that now uses Linear, and a stopped GitHub filing named "GitHub issue" in its badges' tips.
test('a GitHub plan kept in a project that moved to Linear opens and shows no GitHub issue', async () => {
  const plan = { ...PLAN, batchFresh: true, issueNum: 12, issueRepo: 'github.com/o/r' };
  const w = await page(plan, '', undefined, '#plan-document', fullOn('linear')), go = $(w, '#btn-update-issue');
  assert.match(go.textContent, /Update issue #12/);
  assert.equal(go.disabled, true);
  assert.match(go.title, /is in GitHub, but sample now keeps its issues in Linear/);
  assert.doesNotMatch(w.document.querySelector('#ct-plan, main').outerHTML, /GitHub issue/);
  const url = 'https://github.com/o/r/issues/12';
  const stopped = await filePage({ ...PLAN, batchFresh: true, filing: { state: 'stopped', reason: 'test', running: false, repo: 'https://github.com/o/r', digest: 'a'.repeat(64),
    issues: [issue(1, 'Plan stepper', { state: 'filed', number: 12, url, ready: true }), issue(2, 'Start button'), issue(3, 'Plan batch store')] } }, fullOn('linear'));
  const main = stopped.document.querySelector('#ct-plan, main');
  assert.match(main.textContent, /Created #12/);
  assert.doesNotMatch(main.outerHTML, /GitHub (sub-)?issue/);
});
test('Fix with the planner skips manual item checks and posts only raw issues without filing text or the plan', async () => {
  const draftPoints = [{ kind: 'benefit', issue: 3, line: null, text: 'Missing benefit' }];
  const w = await page({ ...PLAN, batchFresh: true, draftPoints: [...draftPoints, { kind: 'planItems', issue: 2 }] });
  assert.equal($(w, '#plan-point-1-edit').disabled, false);
  assert.equal(w.document.querySelector('#plan-point-1-repair'), null);
  const ask = $(w, '#plan-point-0-repair');
  assert.match(ask.textContent, /Fix with the planner/);
  assert.ok(ask.querySelector('.cost-hint').textContent);
  w.editReply = { status: 202, text: JSON.stringify({ plan: ID, run: 2 }) };
  ask.click();
  assert.deepEqual(w.planPosts, [{ url: `api/plans/${ID}/repair`, body: { repo: 'sample', rev: 3, draftPoints,
    issues: [{ at: 3, title: 'Plan batch store', body: B3 + '\nDepends on: @2\n' }] } }]);
  await settle();
});

test('an unanswered turn blocks a second paid repair but leaves manual edits available', async () => {
  const draftPoints = [{ kind: 'benefit', issue: 3, line: null, text: 'Missing benefit' }];
  const w = await page({ ...PLAN, state: 'stopped', batchFresh: true, draftPoints });
  assert.equal($(w, '#plan-point-0-repair').disabled, true);
  assert.equal($(w, '#plan-point-0-edit').disabled, false);
});

test('saved points hide check output and a choice refreshes only the remaining issue', async () => {
  const draftPoints = [{ kind: 'planItem', line: 7, issue: null, text: 'planissues **missing** /tmp/plan' },
    { kind: 'cause', issue: 2, line: null, text: 'conveyor: **Cause** missing in `/tmp/batch`' }];
  const plan = { ...PLAN, batchFresh: true, draftPoints };
  const w = await page(plan);
  assert.match($(w, '.plan-source').textContent, /Saved/);
  const box = $(w, '.plan-points'), fold = box.querySelector('details');
  assert.equal(fold.open, false);
  assert.match(fold.textContent, /Technical details.*planissues.*\/tmp\/plan/s);
  const visible = box.cloneNode(true);
  visible.querySelector('details').remove();
  assert.match(visible.textContent, /Your draft is saved. 2 things.*Line 7.*in no issue yet.*Start button.*Add a Cause section/s);
  assert.doesNotMatch(visible.textContent, /\/tmp|\*\*|`|planissues|conveyor/);
  assert.match($(w, '#plan-point-0-1').textContent, /Plan stepper/);
  assert.equal($(w, '#plan-point-0-leave').textContent, 'Leave it out');
  assert.equal($(w, '#plan-point-1-edit').textContent, 'Edit this issue');
  w.plansReply = () => ({ ok: true, status: 200, json: async () => [Object.assign(plan, { planRev: 4, draftPoints: draftPoints.slice(1) })] });
  $(w, '#plan-point-0-1').click();
  await settle(); await settle();
  assert.deepEqual(w.planPosts, [{ url: `api/plans/${ID}/choice`, body: { repo: 'sample', rev: 3, line: 7, choice: 1 } }]);
  assert.equal($(w, '.plan-points').querySelectorAll('.plan-point').length, 1);
  assert.match($(w, '.plan-points').textContent, /1 thing to fix.*Start button/s);
  $(w, '#plan-point-0-edit').click();
  await settle();
  assert.equal(w.document.activeElement.id, 'plan-edit-body-1');
  setEdit(w, 'body-1', B2('Revised wording'));
  $(w, '#plan-save-draft').click();
  await settle(); await settle();
  assert.equal(w.document.activeElement.id, 'plan-edit', 'saving a point must not jump to preflight');
});
test('Show more appears only while a point is clipped and Show less survives expansion', async () => {
  const w = await page({ ...PLAN, draftPoints: [{ kind: 'planItem', line: 7 }] }, STUB_RO);
  const words = $(w, '.plan-point-short'), more = $(w, '.plan-point-more');
  const resize = w.observers.find((o) => o.on.includes(words)).fn;
  let height = 20;
  Object.defineProperties(words, { clientHeight: { value: 20 }, scrollHeight: { get: () => height } });
  resize();
  assert.equal(more.hidden, true);
  height = 40;
  resize();
  assert.equal(more.hidden, false);
  more.click();
  height = 20;
  resize();
  assert.equal(more.hidden, false);
  assert.equal(more.textContent, 'Show less');
  more.click();
  assert.equal(more.hidden, true);
});
test('an earlier saved draft does not block retry of a stopped chat', async () => {
  const w = await page({ ...PLAN, run: 2, draftRun: 1, state: 'stopped' });
  $(w, `#plan-bar #plan-rerun-${ID}`).click();
  assert.ok($(w, '#plan-confirm'));
});
test('a chat that fails to launch after a draft offers retry without a Draft · done warning or paid Re-draft', async () => {
  const w = await page({ ...PLAN, run: 2, draftRun: 2, state: 'done', unanswered: true, batchFresh: true });
  assert.doesNotMatch($(w, '#plan-bar').textContent, /Draft ·/);
  assert.equal($(w, '#plan-rv-draft').disabled, true);
  $(w, `#plan-bar #plan-rerun-${ID}`).click();
  assert.ok($(w, '#plan-confirm'));
});
test('a dead mockup run offers retry even with an earlier draft', async () => {
  const w = await page({ ...PLAN, run: 2, draftRun: 1, state: 'running', mockupRun: 2,
    live: { kind: 'mockup', run: 2, alive: false } });
  assert.equal($(w, `.plan-bar-run #plan-rerun-${ID}`).disabled, false);
});
test('an old recovery error does not hide preflight for the newer checked draft', async () => {
  const w = await page({ ...PLAN, state: 'failed', draftRun: 1, batchFresh: true, draftPoints: [], recoveryError: 'Newer batch' });
  assert.match($(w, '.plan-points').textContent, /Ready to file/);
  assert.equal($(w, '#plan-go-file').disabled, false);
  assert.equal($(w, '#plan-recover'), null);
  assert.equal($(w, `#plan-rerun-${ID}`), null);
});
test('a saved batch does not hide retry when a re-draft stops before answering', async () => {
  const w = await page({ ...PLAN, run: 2, draftRun: 2, state: 'stopped', reason: 'Stopped' });
  $(w, `#plan-bar #plan-rerun-${ID}`).click();
  assert.ok($(w, '#plan-confirm'));
});
test('a stopped resend keeps the answer but resumes the unanswered turn instead of sending another message', async () => {
  const w = await page({ ...PLAN, batch: null, run: 2, draftRun: 2, state: 'stopped', reason: 'Stopped',
    lastAnswer: 'Keep these words', draftAnswered: false, draftPoints: [{ kind: 'unreadable', text: 'No plan block' }] });
  assert.ok($(w, `#plan-bar #plan-rerun-${ID}`));
  assert.match($(w, '#plan-bar').textContent, /Draft · Stopped/);
  assert.equal($(w, '#plan-resend').disabled, true);
  assert.match($(w, '.plan-points').textContent, /Keep these words.*Copy/s);
  w.editReply = { status: 202, text: JSON.stringify({ plan: ID, run: 3 }) };
  $(w, '#plan-rv-draft').click();
  $(w, '#plan-confirm').click();
  await settle();
  assert.equal(w.planPosts[0].url, `api/plans/${ID}/resume`);
});
test('an unreadable answer keeps the previous draft and offers resend instead of retry', async () => {
  const lastAnswer = 'Keep these words';
  const w = await page({ ...PLAN, state: 'failed', draftRun: 1, batchFresh: true, lastAnswer, draftAnswered: true,
    draftPoints: [{ kind: 'unreadable', text: 'No plan block' }] });
  assert.match($(w, '.plan-points').textContent, /Re-draft replaces.*Keep these words.*Copy.*Ask the planner to send it again/s);
  assert.equal($(w, `#plan-rerun-${ID}`), null);
  $(w, '#plan-rv-draft').click();
  assert.match($(w, '.plan-confirm').textContent, /Draft the issues.*replaces the existing draft/s);
  $(w, '#plan-cancel').click();
  w.editReply = { status: 202, text: JSON.stringify({ plan: ID, run: 2 }) };
  $(w, '#plan-resend').click();
  assert.equal(w.planPosts[0].url, `api/plans/${ID}/resend`);
});
test('a lost draft can be recovered without a paid run and then checked', async () => {
  const w = await page({ ...PLAN, batch: null, state: 'failed', draftRun: 1, recoverable: true });
  w.plansReply = () => ({ ok: true, status: 200, json: async () => [{ ...PLAN, planRev: 4, batchFresh: true, draftPoints: [] }] });
  $(w, '#plan-recover').click();
  await settle(); await settle();
  assert.equal(w.planPosts[0].url, `api/plans/${ID}/recover`);
  assert.match($(w, '.plan-points').textContent, /Ready to file/);
  assert.equal($(w, '#plan-ready-check'), null, 'Run preflight belongs on Step 4');
  $(w, '#plan-go-file').click();
  $(w, '#plan-preflight').click();
  assert.equal(w.planPosts[1].url, `api/plans/${ID}/preflight`);
});
test('a standalone draft opens filing confirmation without a parent chip or umbrella', async () => {
  const w = await filePage({ ...PLAN, batchFresh: true, batch: [item(1, 'Plan batch store', B3)] });
  const card = $(w, '.plan-file-issue');
  assert.match(card.textContent, /Issue 1/);
  assert.doesNotMatch(card.textContent, /@1/);
  assert.equal(card.querySelector('details.plan-file-md > summary').title, '');
  assert.ok(!card.classList.contains('plan-file-umbrella'));
  const file = $(w, '#plan-file');
  assert.equal(file.textContent, 'File 1 held issue');
  assert.match(file.title, /held.*Queue/i);
  file.click();
  await settle(); await settle();
  assert.equal(w.planPosts[0].url, `api/plans/${ID}/preflight`);
  assert.match($(w, '.plan-confirm').textContent, /1 standalone issue/);
});

function setEdit(w, id, value) {
  const input = $(w, `#plan-edit-${id}`);
  input.value = value;
  input.dispatchEvent(new w.Event('input'));
}

function escapeEditor(w, target = w.document.activeElement) {
  const event = new w.KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true });
  assert.equal(target.dispatchEvent(event), false, 'Escape must prevent native dialog dismissal');
}

test('Escape, Cancel and Close guard only changed fields and discard only on confirmation', async () => {
  const items = batch(WORDS);
  items[2].body += '\nDepends on: #202\nPlan: plan abcd';
  const w = await page({ ...PLAN, batch: items, batchFresh: true });
  assert.equal($(w, '#plan-document-view .plan-md').textContent, 'Saved');
  let discard = false, prompts = 0;
  w.confirm = () => { prompts++; return discard; };
  for (const [action, field] of [['close', 'body-2'], ['cancel', 'title-1'], ['escape', 'plan']]) {
    const dismiss = () => {
      if (action === 'escape') $(w, '.plan-edit-modal').dispatchEvent(new w.Event('cancel', { cancelable: true }));
      else $(w, `#plan-${action}`).click();
    };
    discard = false;
    prompts = 0;
    const reads = w.draftReads;
    $(w, '#plan-edit').click();
    await settle();
    assert.equal(w.draftReads, reads + 1);
    const input = $(w, '#plan-edit-body-2');
    assert.equal(input.value, B3 + '\nDepends on: @2\n');
    const original = $(w, `#plan-edit-${field}`).value;
    setEdit(w, field, 'local');
    if (action === 'escape') {
      escapeEditor(w);
      escapeEditor(w);
      assert.equal(prompts, 2, 'a second Escape must still ask before discarding');
      prompts = 0;
    }
    dismiss();
    assert.equal(prompts, 1);
    assert.equal($(w, `#plan-edit-${field}`).value, 'local');
    setEdit(w, field, original);
    dismiss();
    assert.equal(prompts, 1);
    assert.equal($(w, '#plan-edit-body-2'), null);
    $(w, '#plan-edit').click();
    await settle();
    setEdit(w, 'body-2', 'abandoned');
    discard = true;
    dismiss();
    assert.equal(prompts, 2);
    assert.equal($(w, '#plan-edit-body-2'), null);
  }
  assert.equal($(w, '#plan-document-view .plan-md').textContent, 'Saved');
  assert.deepEqual(w.planPosts, []);
});

test('draft reads show the reload hint instead of network and JSON errors', async () => {
  const w = await page({ ...PLAN, batchFresh: true });
  const hint = 'Could not read this revision. Reload the page to try again.';
  const fetch = w.fetch;
  w.fetch = () => Promise.reject(new TypeError('Failed to fetch'));
  $(w, '#plan-edit').click();
  await settle();
  assert.equal($(w, 'dialog [role="alert"]').textContent, hint);
  $(w, '#plan-close').click();
  w.fetch = fetch;
  w.draftReply = () => JSON.parse('<html>');
  w.plansReply = () => ({ ok: true, status: 200, json: async () => [{ ...PLAN, planRev: 4 }] });
  advance(w, 30000);
  await settle(); await settle();
  assert.ok($(w, '#plan-document-view').textContent.includes(hint));
});

test('Save draft keeps both edits on an uncovered control and shows the revision after correction', async () => {
  const w = await page({ ...PLAN, batchFresh: true });
  $(w, '#plan-edit').click();
  await settle();
  const bad = B2(WORDS).replace('M1-5', 'M1-2');
  setEdit(w, 'plan', '# Changed');
  setEdit(w, 'title-1', 'New title');
  setEdit(w, 'body-1', bad);
  w.editReply = { status: 409, text: 'mockup line 3: Send now' };
  $(w, '#plan-save-draft').click();
  await settle();
  const { url, body } = w.planPosts[0];
  assert.equal(url, `api/plans/${ID}/edit`);
  const issues = w.draftReply(`api/plans/${ID}/draft?repo=sample`).issues;
  issues[1] = { title: 'New title', body: bad };
  assert.deepEqual(body, { repo: 'sample', rev: 3, markdown: '# Changed', issues });
  assert.match($(w, 'dialog.plan-confirm [role=alert]').textContent, /mockup line 3/);
  assert.equal($(w, '#plan-edit-plan').value, '# Changed');
  assert.equal($(w, '#plan-edit-body-1').value, bad);
  assert.equal($(w, '#plan-document-view .plan-md').textContent, 'Saved');
  setEdit(w, 'body-1', B2(WORDS));
  w.editReply = { status: 200, text: 'Draft saved · rev 4' };
  $(w, '#plan-save-draft').click();
  await settle();
  assert.equal($(w, '#plan-edit-plan'), null);
  assert.match($(w, '#plan-bar').textContent, /Draft saved · revision 4/);
});

test('a stale save preserves all edits for copying and Load latest replaces the stale revision only on success', async () => {
  const plan = { ...PLAN, batchFresh: true };
  const w = await page(plan);
  $(w, '#plan-edit').click();
  await settle();
  setEdit(w, 'plan', '# Mine');
  setEdit(w, 'title-1', 'Mine');
  setEdit(w, 'body-2', 'Local body');
  w.editReply = { status: 409, text: 'Draft revision changed' };
  let prompts = 0;
  w.confirm = () => { prompts++; return false; };
  $(w, '#plan-save-draft').click();
  // Disabling the focused Save button leaves Escape targeting body in Chrome.
  escapeEditor(w, w.document.body);
  escapeEditor(w, w.document.body);
  assert.equal(prompts, 0);
  await settle();
  assert.match($(w, '.plan-edit-foot [role=alert]').textContent, /revision changed/);
  assert.equal(w.document.activeElement, $(w, '.plan-copy-edits'));
  escapeEditor(w);
  escapeEditor(w);
  assert.equal(prompts, 2, 'a second Escape after a conflict must still ask before discarding');
  assert.equal($(w, '#plan-edit-plan').value, '# Mine');
  assert.equal($(w, '#plan-edit-title-1').value, 'Mine');
  assert.equal($(w, '#plan-edit-body-2').value, 'Local body');
  setEdit(w, 'body-2', 'Still editing');
  let copied;
  Object.defineProperty(w.navigator, 'clipboard', { value: { writeText: async (text) => { copied = text; } } });
  $(w, '.plan-copy-edits').click();
  await settle();
  const { markdown, issues } = w.planPosts[0].body;
  issues[2].body = 'Still editing';
  assert.deepEqual(JSON.parse(copied), { markdown, issues });
  const load = $(w, '#plan-load-latest');
  load.click();
  await settle();
  assert.equal($(w, '#plan-edit-body-2').value, 'Still editing');
  w.confirm = () => true;
  const latest = { ...plan, planRev: 4, batch: [item(1, 'Latest', B1)] };
  w.plansReply = () => ({ ok: true, json: async () => [latest] });
  load.click();
  await settle(); await settle();
  assert.match($(w, '.plan-edit-foot [role=alert]').textContent, /Could not read/);
  assert.equal($(w, '#plan-edit-body-2').value, 'Still editing');
  w.draftReply = () => ({ rev: 4, markdown: '# Latest', issues: [{ title: 'Latest', body: B1 }], mockup: 'v1' });
  load.click();
  await settle(); await settle();
  assert.equal($(w, '#plan-edit-plan').value, '# Latest');
  assert.equal($(w, '#plan-edit-body-2'), null);
  setEdit(w, 'title-0', 'Merged');
  w.editReply = { status: 200, text: 'Draft saved · rev 5' };
  $(w, '#plan-save-draft').click();
  await settle();
  assert.deepEqual(w.planPosts[1].body, { repo: 'sample', rev: 4, markdown: '# Latest', issues: [{ title: 'Merged', body: B1 }] });
  assert.equal($(w, '.plan-edit-modal'), null);
  assert.ok(w.document.body.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true })),
    'the closed editor must release Escape');
});

for (const source of ['log', 'list', 'error']) {
  test(`Plan removes the stale draft launch banner on completion and keeps errors (${source})`, async () => {
    const plan = { ...PLAN, batch: null };
    const w = await page(plan);
    const bar = () => $(w, '#plan-bar').textContent;
    w.editReply = { status: 202, text: JSON.stringify({ plan: ID, run: 2 }) };
    $(w, '#plan-rv-draft').click();
    let state = 'running';
    w.plansReply = () => ({ ok: true, json: async () => [w.planPosts.length ? { ...plan, run: 2, state } : plan] });
    $(w, '#plan-confirm').click();
    await settle();
    assert.ok(bar().includes(`Started the draft of the issues of plan ${ID}, run 2.`));
    if (source === 'list') state = 'done';
    else if (source === 'log') w.logReply = { events: [{ run: 2, kind: 'end', state: 'done' }], cursor: 1 };
    else {
      state = 'stopped';
      w.logReply = { events: [{ run: 2, kind: 'end', state, reason: 'Cancelled' }], cursor: 1 };
    }
    advance(w, 2000);
    await settle();
    assert.doesNotMatch(bar(), /Started the draft/);
    if (source === 'error') assert.match(bar(), /The run ended stopped: Cancelled/);
  });
}

test('Plan lets a picked plan without a batch draft issues after confirmation', async () => {
  const w = await page({ ...PLAN, batch: null });
  assert.match($(w, '.plan-doc h2:last-of-type + p').textContent, /No draft yet.*Draft plan & issues/);
  const draft = $(w, '.plan-doc-head #plan-rv-draft.btn-ok');
  assert.equal(draft.textContent, 'Draft plan & issues Paid run');
  assert.equal(draft.disabled, false);
  assert.equal($(w, '#plan-document-view .plan-start-foot, #plan-file'), null);
  assert.equal($(w, '.plan-revise'), null);
  assert.equal($(w, '#plan-edit'), null);
  draft.click();
  assert.deepEqual(w.planPosts, []);
  $(w, '#plan-confirm').click();
  await settle();
  assert.deepEqual(w.planPosts, [{ url: `api/plans/${ID}/draft`, body: { repo: 'sample', rev: 3 } }]);
});

test('Draft Plan on the last decision confirms before posting while the Plan tab leaves drafting manual', async () => {
  const w = await page({ ...PLAN, batch: null, decisions });
  assert.deepEqual(w.planPosts, []);
  $(w, '#plan-stage-2').click();
  assert.equal($(w, '#plan-dec-next').textContent, 'Draft plan → Paid run');
  $(w, '#plan-dec-next').click();
  await settle();
  assert.ok($(w, '#plan-document-view'));
  assert.deepEqual(w.planPosts, [], 'Draft plan waits for confirmation');
  assert.ok($(w, 'dialog.plan-confirm'));
  $(w, '#plan-confirm').click();
  await settle();
  assert.deepEqual(w.planPosts, [{ url: `api/plans/${ID}/draft`, body: { repo: 'sample', rev: 3 } }]);
});

test('Revise plan keeps the instructions and planner seat on refusal and clears the field only on acceptance', async () => {
  const w = await page({ ...PLAN, batchFresh: true });
  const input = () => $(w, '#plan-revise-input');
  assert.equal(input().labels[0].textContent, 'Revise');
  const message = 'Split the last issue into two.';
  assert.equal($(w, '#plan-revise-send').disabled, true);
  input().value = message;
  input().dispatchEvent(new w.Event('input', { bubbles: true }));
  const effort = $(w, '#plan-planner-effort');
  effort.value = 'medium';
  effort.dispatchEvent(new w.Event('change', { bubbles: true }));
  w.editReply = { status: 409, text: 'Plan changed' };
  $(w, '#plan-revise-send').click();
  await settle();
  const seat = { cli: PLAN.cli, model: PLAN.model, effort: 'medium' };
  const post = { url: `api/plans/${ID}/draft`, body: { repo: 'sample', rev: PLAN.planRev, message, seat } };
  assert.deepEqual(w.planPosts, [post]);
  assert.equal(input().value, message);
  w.editReply = { status: 202, text: JSON.stringify({ plan: ID, run: 2 }) };
  input().dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Enter', ctrlKey: true, bubbles: true }));
  await settle();
  assert.deepEqual(w.planPosts, [post, post]);
  assert.equal(input().value, '');
  assert.equal(w.logAsks.length, 1);
});

test('a frozen draft stays readable without reopening the editor or allowing revisions', async () => {
  const w = await page({ ...PLAN, batchFresh: true, frozen: true });
  assert.equal($(w, '#plan-document-view .plan-md').textContent, 'Saved');
  assert.equal($(w, '#plan-revise-input, #plan-revise-send'), null);
  assert.equal($(w, '#plan-edit'), null);
  $(w, '#plan-file-step').click();
  assert.equal($(w, '.plan-file-issue [id^="plan-edit-issue-"]'), null, 'frozen cards cannot offer dead edits');
});

test('a refused draft shows the refusal without claiming there is no draft', async () => {
  const w = await page({ ...PLAN, batch: 'refused' });
  assert.doesNotMatch($(w, '.plan-doc').textContent, /No draft yet/);
  $(w, '#plan-file-step').click();
  assert.match($(w, '#plan-file-preview').textContent, /The stored batch is not one a filing takes/);
});

test('an outdated draft leaves a way to re-draft from Step 4 after the last approval', async () => {
  const w = await page({ ...PLAN, batchFresh: false, decisions }, '', null, '#plan-file-step');
  $(w, '#plan-file-yes-2').click();
  const bar = $(w, '#plan-file-bar');
  assert.match(bar.textContent, /outdated.*decisions or mockup changed/);
  bar.querySelector('#plan-rv-draft.btn-ok').click();
  assert.match($(w, '.plan-confirm').textContent, /Draft the issues.*replaces the existing draft/s);
  assert.equal(w.planPosts.length, 0);
});

test('an outdated draft at the cap explains the disabled header action, gates review until a round exists, and hides filing', async () => {
  let finishRead;
  const draftReady = new Promise((resolve) => { finishRead = resolve; });
  const w = await page({ ...PLAN, batchFresh: false, spent: PLAN.planusd }, '', draftReady);
  const draft = $(w, '.plan-doc-head #plan-rv-draft.btn-ok');
  assert.equal(draft.textContent, 'Re-draft plan & issues Paid run');
  assert.ok(draft.disabled);
  assert.match($(w, '.plan-doc-head').textContent, /reached its cap/);
  $(w, '#plan-file-step').click();
  assert.equal($(w, '#plan-file'), null);
  // An outdated draft has no File button, so the last approval must focus the bar.
  $(w, '#plan-file-yes-2').click();
  const bar = $(w, '#plan-file-preview .plan-file-pre');
  // Approval must keep @2's wording and must not leave preflight as the only explanation for missing filing buttons.
  const approved = $(w, '.plan-file-visible.approved');
  assert.ok(approved.textContent.includes(WORDS));
  assert.equal(approved.querySelector('#plan-file-yes-2').textContent, 'Approved ✓');
  assert.match(bar.textContent, /outdated.*decisions or mockup changed/);
  assert.ok(bar.querySelector('#plan-rv-draft.btn-ok').disabled);
  assert.match(bar.textContent, /reached its cap/);
  assert.equal(w.document.activeElement, bar);
  finishRead();
  await settle();
  assert.ok(!bar.isConnected, 'the saved draft must redraw the filing row');
  assert.equal(w.document.activeElement, $(w, '#plan-file-preview .plan-file-pre'), 'the redraw must keep focus on the bar');
  $(w, '#plan-document').click();
  const review = $(w, '.plan-doc-head #btn-open-drawer');
  assert.ok(review.disabled);
  assert.match(review.title, /Save a current draft to enable review/);
  const prior = { ...PLAN, batchFresh: false, spent: PLAN.planusd,
    round: { round: 1, state: 'done', key: { planRev: 3 }, seats: [], findings: [] } };
  const w2 = await page(prior);
  const review2 = $(w2, '.plan-doc-head #btn-open-drawer');
  assert.equal(review2.disabled, false);
  review2.click();
  assert.ok($(w2, '.plan-review-drawer[open] .plan-review'));
});

// Bug it catches (#3603): Review with Another Model stayed enabled before a draft existed or while a planner run was active.
test('Review with Another Model is disabled with a tooltip before a draft exists or while a planner run is active', async () => {
  const noDraft = await page({ ...PLAN, batch: null, batchFresh: false });
  const b1 = $(noDraft, '.plan-doc-head #btn-open-drawer');
  assert.ok(b1.disabled);
  assert.match(b1.title, /Save a current draft to enable review/);
  const active = await page({ ...PLAN, batchFresh: true, state: 'running', live: { kind: 'draft', run: 2 } });
  const b2 = $(active, '.plan-doc-head #btn-open-drawer');
  assert.ok(b2.disabled);
  assert.equal(b2.title, 'This plan is running.');
});

// Bug it catches (#3603): Edit draft opened an empty modal while /draft was in flight, and claimed a change needed another review.
test('Edit draft shows a loading indicator while fetching /draft, clears it on load or error, and states review is optional', async () => {
  const w = await page({ ...PLAN, batchFresh: true });
  let resolveDraft, rejectDraft;
  const origFetch = w.fetch;
  w.fetch = (url, opt) => {
    if (url === `api/plans/${ID}/draft?repo=sample`) {
      return new Promise((res, rej) => { resolveDraft = res; rejectDraft = rej; });
    }
    return origFetch(url, opt);
  };
  $(w, '#plan-edit').click();
  assert.match($(w, 'dialog.plan-confirm [role="status"]').textContent, /Loading saved draft/);
  const payload = w.draftReply(`api/plans/${ID}/draft?repo=sample`);
  resolveDraft({ ok: true, status: 200, json: async () => payload });
  await settle();
  assert.equal($(w, 'dialog.plan-confirm [role="status"]'), null);
  const info = $(w, 'dialog.plan-confirm .plan-name-info').textContent;
  assert.match(info, /Editing marks any prior review stale\. Review remains optional\. This does not run a model\./);
  assert.doesNotMatch(info, /A change needs another review/);
  $(w, '#plan-close').click();
  $(w, '#plan-edit').click();
  assert.match($(w, 'dialog.plan-confirm [role="status"]').textContent, /Loading saved draft/);
  rejectDraft(new TypeError('Failed to fetch'));
  await settle();
  assert.equal($(w, 'dialog.plan-confirm [role="status"]'), null);
  assert.match($(w, 'dialog.plan-confirm [role="alert"]').textContent, /Could not read this revision/);
});

test('saving unchanged fields through Rename and inline Edit keeps a valid Preflight', async () => {
  const w = await filePage({ ...PLAN, batchFresh: true, name: 'Saved', description: 'Details' });
  $(w, '#plan-preflight').click();
  await settle(); await settle();
  $(w, `#plan-rename-${ID}`).click();
  $(w, '#plan-save-name').click();
  await settle();
  $(w, '#plan-back').click();
  $(w, `#plan-edit-${ID}`).click();
  $(w, `#plan-save-${ID}`).click();
  await settle();
  $(w, `#plan-resume-${ID}`).click();
  $(w, '#plan-file-step').click();
  await settle();
  assert.deepEqual(w.planPosts.map(({ url }) => url.split('/').pop()), ['preflight', 'rename', 'rename']);
  $(w, '#plan-file-yes-2').click();
  assert.equal($(w, '#plan-file').disabled, false);
});

test('Plan refreshes the document and screenshots after drafting, keeps review optional and gates filing separately from issue updates', async () => {
  const plan = { ...PLAN, issueNum: 3334, name: 'Batch preview', batchFresh: true,
    decisions,
    shots: [{ id: '111111111111', name: 'before.png' }] };
  const w = await page(plan);
  assert.equal($(w, '.subbar h2').textContent, plan.name);
  assert.equal($(w, '.plan-doc-head').textContent.includes(plan.name), false, 'draft actions must not repeat the plan title');
  assert.equal($(w, '.plan-doc-head #plan-rv-draft.btn-quiet').textContent, 'Re-draft Paid run');
  assert.equal($(w, '.plan-summary .chosen').textContent, 'Option B: Grid');
  assert.equal($(w, '.plan-thumb img').alt, 'before.png');
  assert.equal($(w, '.plan-review-drawer'), null);
  $(w, '#plan-rv-draft').click();
  const read = w.draftReply;
  const after = { ...plan, planRev: 4, shots: [{ id: '222222222222', name: 'after.png' }] };
  w.draftReply = (url) => ({ ...read(url), rev: after.planRev, markdown: '# Revised' });
  w.plansReply = () => ({ ok: true, json: async () => [w.planPosts.length ? after : plan] });
  $(w, '#plan-confirm').click();
  await settle(); await settle();
  assert.equal($(w, '#plan-document-view .plan-md').textContent, 'Revised');
  assert.equal($(w, '#task-2 strong').textContent, '2. Start button');
  $(w, '.plan-thumb img').click();
  assert.equal($(w, '#shot-compare img').getAttribute('src'), `api/plans/${ID}/shots/222222222222?repo=sample`);
  $(w, '#shot-compare button').click();
  const press = (label) => [...w.document.querySelectorAll('.plan-doc-head button')].find((b) => b.textContent === label).click();
  press('Review with another model');
  assert.ok($(w, '.plan-review-drawer[open] .plan-review'));
  $(w, '#plan-review-close').click();
  assert.equal($(w, '.plan-review-drawer'), null);
  press('Update GitHub issue #3334');
  await settle();
  assert.equal(w.planPosts.length, 1, 'one click must not overwrite the issue body');
  assert.match($(w, '.plan-confirm').textContent, /Replace the body of GitHub issue sample#3334/);
  $(w, '#plan-confirm').click();
  await settle(); await settle();
  $(w, '#plan-file-step').click();
  assert.ok($(w, '#plan-file').disabled);
  $(w, '#plan-preflight').click();
  await settle(); await settle();
  assert.equal($(w, '#plan-confirm'), null);
  assert.match($(w, '.plan-file-pre').textContent, /Approve the visible change of @2 first/);
  assert.ok($(w, '#plan-file').disabled);
  $(w, '#plan-file-yes-2').click();
  $(w, '#plan-file').click();
  assert.match($(w, '.plan-confirm').textContent, /writes to GitHub/);
  $(w, '#plan-confirm').click();
  await settle();
  assert.deepEqual(w.planPosts, [
    { url: `api/plans/${ID}/draft`, body: { repo: 'sample', rev: 3 } },
    { url: `api/plans/${ID}/update-issue`, body: { repo: 'sample', rev: 4 } },
    { url: `api/plans/${ID}/preflight`, body: { repo: 'sample', rev: 4 } },
    { url: `api/plans/${ID}/file`, body: { repo: 'sample', rev: 4 } },
  ]);
});

test('a privacy refusal opens the named issue and lets the user retry before paying for another draft', async () => {
  const w = await filePage({ ...PLAN, batchFresh: true });
  w.editReply = { status: 409, text: 'conveyor: privacy: issue 2: the check flags a path in its title or body' };
  $(w, '#plan-preflight').click();
  await settle(); await settle();
  const step = $(w, '#plan-file-preview');
  const actions = [...step.querySelectorAll('button')].filter((b) => /^(Edit issue |Run preflight|Try again|Draft again)/.test(b.textContent));
  assert.deepEqual(actions.map((b) => b.id), ['plan-fix-2', 'plan-preflight', 'plan-file-draft']);
  assert.equal(actions[0].textContent, 'Edit issue 2');
  actions[0].click();
  await settle();
  assert.equal(w.document.activeElement.id, 'plan-edit-body-1');
  setEdit(w, 'body-1', B2('Revised wording'));
  w.editReply = null;
  $(w, '#plan-save-draft').click();
  await settle(); await settle();
  assert.equal(w.document.activeElement.id, 'plan-preflight', 'saving returns focus to retry');
  $(w, '#plan-preflight').click();
  await settle(); await settle();
  assert.deepEqual(w.planPosts.map(({ url }) => url.split('/').pop()), ['preflight', 'edit', 'preflight']);
  assert.equal($(w, '#plan-fix-2'), null);
  assert.match($(w, '#plan-preflight').textContent, /Preflight passed/);
  $(w, '.plan-file-issue[data-at="3"] #plan-edit-issue-3').click();
  await settle();
  assert.equal(w.document.activeElement.id, 'plan-edit-body-2');
});

test('Leaving Step 4 during automatic preflight cannot open a filing confirmation over the draft', async () => {
  const w = await filePage({ ...PLAN, batchFresh: true });
  $(w, '#plan-file-yes-2').click();
  $(w, '#plan-file').click();
  $(w, '#plan-document').click();
  await settle(); await settle();
  assert.deepEqual(w.planPosts.map(({ url }) => url.split('/').pop()), ['preflight']);
  assert.ok($(w, '.plan-doc'));
  assert.equal($(w, '#plan-confirm'), null);
});

test('One approval cannot unlock either filing action for two issues with the same wording', async () => {
  const items = batch(WORDS);
  items[2] = { ...items[1], at: 3, title: 'Another button' };
  const w = await page({ ...PLAN, batchFresh: true, batch: items });
  assert.ok($(w, '.plan-doc'));
  assert.equal($(w, '#plan-file-preview'), null, 'Step 3 must not render filing controls');
  $(w, '#plan-file-step').click();
  assert.equal($(w, '.plan-doc'), null, 'Step 4 must not repeat the draft and its actions');
  assert.equal($(w, '#plan-document-view').firstElementChild.id, 'plan-file-preview', 'Step 4 must not bury the approval gate under the draft');
  const filing = () => ['#plan-file', '#plan-file-queue'].map((id) => $(w, id).disabled);
  assert.deepEqual(filing(), [true, true]);
  $(w, '#plan-file-yes-2').click();
  assert.deepEqual(filing(), [true, true]);
  $(w, '#plan-preflight').click();
  await settle(); await settle();
  assert.deepEqual(filing(), [true, true]);
  $(w, '#plan-file-yes-3').click();
  assert.deepEqual(filing(), [false, false]);
});

test('File shows a preflight refusal and retries before offering confirmation without a review', async () => {
  const w = await filePage({ ...PLAN, batchFresh: true, saved: { ...PLAN.saved, review: false } });
  $(w, '#plan-file-yes-2').click();
  w.editReply = { status: 409, text: 'no test joins the plan batch from part 2 to part 3' };
  $(w, '#plan-file').click();
  await settle(); await settle();
  assert.match($(w, '.plan-file-refusal').textContent, /no test joins the plan batch/);
  assert.match($(w, '.plan-file-pre .chip').textContent, /Preflight failed/);
  assert.equal($(w, '#plan-confirm'), null);
  w.editReply = null;
  $(w, '#plan-file').click();
  await settle(); await settle();
  assert.match($(w, '.plan-confirm').textContent, /writes to GitHub/);
  assert.deepEqual(w.planPosts.map((p) => p.url), Array(2).fill(`api/plans/${ID}/preflight`));
});

test('Approving wording skips completed issues and only the last approval moves focus to File', async () => {
  const items = batch(WORDS);
  items[0] = item(1, 'Plan stepper', B2('Show steps.'), { seen: 'change', section: 'Show steps.' });
  const w = await page({ ...PLAN, batchFresh: true, batch: items });
  $(w, '#plan-file-step').click();
  $(w, '#plan-preflight').click();
  await settle(); await settle();
  $(w, '#plan-file-yes-1').click();
  assert.equal(w.document.activeElement.id, 'plan-file-yes-2');
  assert.equal($(w, '#announce').textContent, '1 approval remains.');
  $(w, '#plan-file-yes-2').click();
  assert.equal(w.document.activeElement, $(w, '#plan-file-preview #plan-file'));
  assert.equal($(w, '#announce').textContent, '0 approvals remain.');
});

async function confirmPendingFiling(w) {
  let finish;
  w.editReply = { status: 200, text: new Promise((resolve) => { finish = resolve; }) };
  $(w, '#plan-confirm').click();
  await settle();
  return finish;
}

test('Filing progress starts before the POST returns and keeps elapsed time across journal polls', async () => {
  const plan = { ...PLAN, batchFresh: true };
  const w = await filePage(plan);
  $(w, '#plan-preflight').click();
  await settle(); await settle();
  $(w, '#plan-file-yes-2').click();
  $(w, '#plan-file').click();
  const finish = await confirmPendingFiling(w);
  const row = () => $(w, '#plan-file-preview .plan-file-pre');
  assert.match(row().textContent, /Filing 1 of 3 · 0m 0s/);
  const issues = plan.batch.map((x) => issue(x.at, x.title));
  Object.assign(issues[0], { state: 'filed', number: 201, url: 'https://github.com/o/r/issues/201', ready: true });
  plan.filing = { state: 'filing', reason: null, running: true, issues };
  advance(w, 2000);
  await settle();
  assert.match(row().textContent, /Filing 2 of 3 · 0m 2s/);
  plan.filing = { state: 'done', reason: null, running: false, issues: issues.map((j, i) => ({
    ...j, state: 'filed', number: 201 + i, url: `https://github.com/o/r/issues/${201 + i}`, ready: true,
  })) };
  finish('OK');
  await settle(); await settle();
  assert.equal(row().querySelector('time'), null);
  assert.equal(row().querySelector('a').href, issues[0].url);
});

test('Plan continues a stopped filing without a new preflight or duplicate request', async () => {
  const issues = PLAN.batch.map((x) => issue(x.at, x.title));
  Object.assign(issues[0], { state: 'filed', number: 201, url: 'https://github.com/o/r/issues/201', ready: true });
  const w = await page({ ...PLAN, filing: { state: 'stopped', reason: 'timeout', running: false, issues } });
  assert.ok($(w, '.plan-doc-head #plan-rv-draft.btn-quiet').disabled);
  assert.ok($(w, '.plan-doc-head #btn-open-drawer'));
  $(w, '#plan-file-step').click();
  assert.equal($(w, '#plan-file-preview #plan-file.btn-ok').textContent, 'Continue filing');
  $(w, '#plan-file').click();
  assert.match($(w, '.plan-confirm').textContent, /2 of 3 issues left/);
  const finish = await confirmPendingFiling(w);
  // The previous stopped journal must not hide progress while Continue filing is pending.
  assert.match($(w, '.plan-file-pre').textContent, /Filing 2 of 3 · 0m 0s/);
  finish('OK');
  await settle();
  assert.deepEqual(w.planPosts, [{ url: `api/plans/${ID}/file`, body: { repo: 'sample', rev: 3 } }]);
});

test('Preflight queues behind the poll and ignores its obsolete plan list', async () => {
  const plan = { ...PLAN, batchFresh: true };
  const w = await filePage(plan), good = w.plansReply;
  let finish;
  w.plansReply = () => new Promise((resolve) => { finish = resolve; });
  advance(w, 30000); await settle();
  const count = w.plansAsks.length;
  w.plansReply = good;
  $(w, '#plan-preflight').click();
  await settle();
  assert.equal(w.planPosts[0].url, `api/plans/${ID}/preflight`);
  assert.equal(w.plansAsks.length, count, 'no parallel list read');
  finish({ ok: true, json: async () => [] });
  await settle();
  assert.equal(w.plansAsks.length, count + 1);
  assert.ok($(w, '#plan-file-yes-2'), 'the older empty list must not close the open plan');
});

test('Confirm refuses filing if another reviewer changes the result at the same revision', async () => {
  const plan = { ...PLAN, batchFresh: true };
  const w = await filePage(plan);
  $(w, '#plan-preflight').click();
  await settle(); await settle();
  $(w, '#plan-file-yes-2').click();
  $(w, '#plan-file').click();
  w.plansReply = () => ({ ok: true, json: async () => [{ ...plan, saved: { ...plan.saved, review: false } }] });
  $(w, '#plan-confirm').click();
  await settle(); await settle();
  assert.match($(w, '#plan-bar').textContent, /Cannot file issues\./);
  assert.deepEqual(w.planPosts.map((p) => p.url), [`api/plans/${ID}/preflight`]);
});

// Bug it catches (#3602): issue cards rendered two back-to-back disclosures when filed and draft bodies matched,
// Implementation Tasks displayed `Labels:` as the summary, `.plan-md .why-code` rendered italic, and Mockup controls
// rendered a blank header bar when a mockup had zero interactive controls or when a plan had no UI issues/mockup.
test('Plan deduplicates matching issue disclosures, renders label pills, styles .plan-md code upright, and handles empty mockup controls', async () => {
  const sha = 'a'.repeat(64);
  const labeled = 'Labels: area:board, bug\nDepends on: @1\n\nBenefit: Keeps task summaries readable.\n\n## Cause\nRaw Labels line showed up.';
  const items = [
    item(1, 'Deduplicate disclosures', labeled + '\n\nPlan: plan 0123456789ab', { batchMockup: 'v1', batchMockupSha: sha }),
    item(2, 'Substituted dep', '## Cause\nNeeds #1.\nDepends on: #202\n\nPlan: plan 0123456789ab', { batchMockup: 'v1', batchMockupSha: sha }),
  ];
  const plan = { ...PLAN, batchFresh: true, mockups: [{ name: 'v1', sha256: sha }], batch: items };
  const w = v2({ query: '?tab=plan' }), origFetch = w.fetch;
  const st = w.document.createElement('style');
  st.textContent = read('ct-base.css') + '\n' + read('ct-panels.css');
  w.document.head.append(st);
  w.plansReply = () => ({ ok: true, status: 200, json: async () => [plan] });
  w.draftReply = () => ({
    rev: plan.planRev,
    markdown: 'Check `.claude/scripts/__tests__/foo.test.mjs` and __init__.py and `codeSpan`.',
    mockup: 'v1',
    issues: [
      { title: items[0].title, body: labeled + '\n' },
      { title: items[1].title, body: '## Cause\nNeeds #1.\nDepends on: @1\n' },
    ],
  });
  w.fetch = (url, opt) => {
    if (url.startsWith('plan/mockup?')) {
      return Promise.resolve({ ok: true, status: 200, headers: new w.Headers({ 'Content-Type': 'text/plain' }), text: async () => '<div><p>Static preview only</p></div>' });
    }
    return origFetch(url, opt);
  };
  deliver(w, full());
  await settle(); await settle();
  $(w, '.saved-card .btn-primary').click();
  $(w, '#plan-file-step').click();
  await settle(); await settle();

  // 1. Issue disclosures: matching @1 shows one disclosure; differing @2 shows two with clear labels.
  const cards = w.document.querySelectorAll('.plan-file-issue');
  assert.deepEqual(Array.from(cards[0].querySelectorAll('details.plan-file-md > summary'), (s) => s.textContent),
    ['Issue body (as filed)']);
  assert.deepEqual(Array.from(cards[1].querySelectorAll('details.plan-file-md > summary'), (s) => s.textContent),
    ['Issue body (as filed)', 'Draft source Markdown (differs from filed body)']);

  $(w, '#plan-document').click();
  // 2. Plan Markdown inline code is non-italic monospace and __init__.py stays literal; .why-code outside .plan-md stays italic.
  const md = $(w, '#plan-document-view .plan-md');
  assert.equal(md.querySelectorAll('strong').length, 0);
  assert.ok(md.textContent.includes('__init__.py'));
  const mdCode = md.querySelector('code.why-code');
  assert.ok(mdCode);
  assert.equal(w.getComputedStyle(mdCode).fontStyle, 'normal');
  assert.match(w.getComputedStyle(mdCode).fontFamily, /var\(--mono\)|mono/i);
  const outside = w.document.createElement('code');
  outside.className = 'why-code';
  w.document.body.append(outside);
  assert.equal(w.getComputedStyle(outside).fontStyle, 'italic');
  outside.remove();

  // 3. Implementation Tasks row renders quiet label pills and a real summary, never `Labels:`.
  assert.deepEqual(Array.from(w.document.querySelectorAll('#task-1 .gh-label'), (el) => el.textContent), ['area:board', 'bug']);
  assert.equal($(w, '#task-1 > div').textContent, 'Keeps task summaries readable.');

  $(w, '#plan-file-step').click();
  // 4. Mockup controls with 0 matched controls shows the quiet empty note instead of a blank header.
  assert.match($(w, '.plan-file-controls').textContent, /No interactive controls detected in this mockup\./);

  // 5. A plan with no mockup and no UI issues omits the Mockup controls disclosure.
  const noUi = await filePage({ ...PLAN, batchFresh: true, mockups: [], batch: [item(1, 'Backend only', '## Cause\nNo UI.', { batchMockup: null })] });
  assert.equal($(noUi, '[data-markdown="controls"]'), null);
});

// Bug it catches (#3611): Edit draft opened in a narrow 570px confirmation dialog with 6-row textareas, had no live
// Markdown preview toggle, and ignored Cmd+Enter / Ctrl+Enter to save.
test('Edit draft opens in a wide modal with tall editors, live Write/Split Preview toggle, and Cmd/Ctrl+Enter save', async () => {
  const w = await page({ ...PLAN, batchFresh: true });
  const css = read('ct-base.css');
  const st = w.document.createElement('style');
  st.textContent = css + '\n' + read('ct-panels.css');
  w.document.head.append(st);
  // Stylesheet rule check: jsdom does not lay out or evaluate viewport @media breakpoints, and evaluates min() at its fixed 1024px width.
  assert.match(css, /dialog\.plan-confirm\.plan-edit-modal\s*\{[^}]*width:\s*min\(1120px,\s*94vw\);/);
  assert.match(css, /@media \(max-width:\s*900px\)\s*\{[^}]*\.plan-edit-split\.is-split\s*\{\s*grid-template-columns:\s*minmax\(0,\s*1fr\);/s);

  $(w, '#plan-edit').click();
  await settle();
  const dialog = $(w, 'dialog.plan-confirm.plan-edit-modal');
  assert.ok(dialog);
  assert.equal(w.getComputedStyle(dialog).width, `${Math.min(1120, w.innerWidth * 0.94)}px`);

  const planTa = $(w, '#plan-edit-plan'), bodyTa = $(w, '#plan-edit-body-0');
  assert.equal(planTa.rows, 16);
  assert.equal(bodyTa.rows, 12);
  assert.equal(w.getComputedStyle(planTa).resize, 'vertical');
  assert.equal(w.getComputedStyle(planTa).minHeight, '320px');
  assert.equal(w.getComputedStyle(bodyTa).resize, 'vertical');
  assert.equal(w.getComputedStyle(bodyTa).minHeight, '220px');

  const writeBtn = $(w, '#plan-edit-write'), splitBtn = $(w, '#plan-edit-split');
  const splitWrap = $(w, '.plan-edit-split-plan'), preview = $(w, '#plan-edit-preview');
  assert.equal(writeBtn.getAttribute('aria-pressed'), 'true');
  assert.equal(splitBtn.getAttribute('aria-pressed'), 'false');
  assert.equal(preview.hidden, true);
  assert.equal(splitWrap.classList.contains('is-split'), false);

  splitBtn.click();
  assert.equal(writeBtn.getAttribute('aria-pressed'), 'false');
  assert.equal(splitBtn.getAttribute('aria-pressed'), 'true');
  assert.equal(preview.hidden, false);
  assert.equal(splitWrap.classList.contains('is-split'), true);
  assert.equal(w.getComputedStyle(splitWrap).gridTemplateColumns, 'repeat(2, minmax(0px, 1fr))');
  assert.equal(preview.querySelector('.plan-md h2').textContent, 'Saved');

  planTa.value = '## Live heading\n\nUse `code` and **bold**.';
  planTa.dispatchEvent(new w.Event('input', { bubbles: true }));
  assert.equal(preview.querySelector('.plan-md h3').textContent, 'Live heading');
  assert.equal(preview.querySelector('.plan-md code.why-code').textContent, 'code');
  assert.equal(preview.querySelector('.plan-md strong').textContent, 'bold');

  bodyTa.value = '## Cause\nUpdated issue body.';
  bodyTa.dispatchEvent(new w.Event('input', { bubbles: true }));
  const bodyPreview = $(w, '#plan-edit-preview-body-0');
  assert.equal(bodyPreview.hidden, false);
  assert.equal(bodyPreview.querySelector('.plan-md h3').textContent, 'Cause');
  assert.match(bodyPreview.querySelector('.plan-md').textContent, /Updated issue body\./);

  planTa.value = '   ';
  planTa.dispatchEvent(new w.Event('input', { bubbles: true }));
  assert.match(preview.querySelector('.plan-md').textContent, /Nothing to preview yet\./);

  writeBtn.click();
  assert.equal(preview.hidden, true);
  assert.equal(splitWrap.classList.contains('is-split'), false);
  planTa.value = '# Edited in write';
  planTa.dispatchEvent(new w.Event('input', { bubbles: true }));
  splitBtn.click();
  assert.equal(preview.querySelector('.plan-md h2').textContent, 'Edited in write');

  // Plain Enter must not submit; Ctrl+Enter saves and surfaces errors; in-flight Cmd+Enter does not double-post; Cmd+Enter saves and closes.
  planTa.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Enter', bubbles: true }));
  await settle();
  assert.deepEqual(w.planPosts, []);

  w.editReply = { status: 409, text: 'Draft conflict' };
  planTa.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Enter', ctrlKey: true, bubbles: true }));
  await settle();
  assert.equal(w.planPosts.length, 1);
  assert.equal(w.planPosts[0].url, `api/plans/${ID}/edit`);
  assert.equal(w.planPosts[0].body.markdown, '# Edited in write');
  assert.match($(w, 'dialog.plan-confirm [role="alert"]').textContent, /Draft conflict/);
  assert.equal($(w, '#plan-save-draft').disabled, false);

  let releaseSave;
  const origFetch = w.fetch;
  w.fetch = (url, opt) => {
    if (opt?.method === 'POST' && url === `api/plans/${ID}/edit`) {
      w.planPosts.push({ url, body: JSON.parse(opt.body) });
      return new Promise((res) => { releaseSave = res; });
    }
    return origFetch(url, opt);
  };
  bodyTa.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Enter', metaKey: true, bubbles: true }));
  bodyTa.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Enter', metaKey: true, bubbles: true }));
  assert.equal(w.planPosts.length, 2);
  assert.equal($(w, '#plan-save-draft').disabled, true);
  assert.equal($(w, '#plan-save-draft').textContent, 'Saving');
  assert.equal($(w, '#plan-save-draft').getAttribute('aria-busy'), 'true');
  releaseSave({ ok: true, status: 200, text: async () => 'Draft saved · rev 4' });
  await settle(); await settle();
  assert.equal($(w, '#plan-edit-plan'), null);
  assert.match($(w, '#plan-bar').textContent, /Draft saved · revision 4/);
});

// Bug it catches (review E2 of #3600): renderKey omitted readDoc()'s private mockup cache, so when the mockup source
// read ended after the draft read (or on a filing-only plan with no batch list), paint() matched the old key and left
// the Mockup control map stuck on "Reading the mockup".
test('delayed mockup source read repaints the Mockup control map after draft read or filing-only view', async () => {
  const sha1 = 'd'.repeat(64), sha2 = 'e'.repeat(64);
  const withBatch = { ...PLAN, batchFresh: true, mockups: [{ name: 'v1', sha256: sha1 }] };
  const w = v2({ query: '?tab=plan' }), origFetch = w.fetch;
  let current = withBatch, resolveMockup;
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([current]) });
  w.draftReply = () => ({ rev: current.planRev, markdown: '# Saved\n', issues: current.batch.map(({ title, body }) => ({ title, body })), mockup: 'v1' });
  w.fetch = (url, opt) => {
    if (url.startsWith('plan/mockup?')) {
      return new Promise((resolve) => {
        resolveMockup = () => resolve({ ok: true, headers: new w.Headers({ 'Content-Type': 'text/plain' }), text: async () => '<button>Save</button>' });
      });
    }
    return origFetch(url, opt);
  };
  deliver(w, full());
  await settle(); await settle();
  $(w, '.saved-card .btn-primary').click();
  $(w, '#plan-file-step').click();
  await settle(); await settle();
  assert.match($(w, '.plan-file-controls').textContent, /Reading the mockup/, 'draft finished first while mockup read is still pending');
  resolveMockup();
  await settle(); await settle();
  assert.match($(w, '.plan-file-controls').textContent, /M1 button "Save"/, 'mockup control map repaints once delayed read resolves');
  const studio = $(w, '.plan-studio');
  advance(w, 30000); await settle(); await settle();
  assert.equal($(w, '.plan-studio'), studio, 'subsequent unchanged idle poll stays a no-op once mockup is ready');

  // Filing-only plan (no batch list, so only readDoc starts) also repaints when mockup arrives.
  current = { ...PLAN, planRev: 4, batch: null, filing: { state: 'done', reason: null, running: false, issues: [] }, mockups: [{ name: 'v2', sha256: sha2 }] };
  advance(w, 30000); await settle(); await settle();
  assert.match($(w, '.plan-file-controls').textContent, /Reading the mockup/, 'filing-only view waits for mockup read');
  resolveMockup();
  await settle(); await settle();
  assert.match($(w, '.plan-file-controls').textContent, /M1 button "Save"/, 'filing-only view repaints when mockup read completes');
});

// Bug it catches (#3607): Plan document hid Preflight away from File without green success styling or check breakdown,
// showed raw MOCKUPCTL/rev/mockup jargon without tooltips, and leaked @k jargon onto non-dependency disclosures.
test('Plan clarifies badges with tooltips, removes MOCKUPCTL, and unifies green Preflight status beside File', async () => {
  const sha = 'b'.repeat(64);
  const items = batch(WORDS).map((x) => ({ ...x, batchMockup: 'decisions', batchMockupSha: sha }));
  items[2] = { ...items[2], body: items[2].body + '\nDepends on: @2' };
  const plan = { ...PLAN, batchFresh: true, mockups: [{ name: 'decisions', sha256: sha }], batch: items };
  const w = v2({ query: '?tab=plan' }), origFetch = w.fetch;
  const st = w.document.createElement('style');
  st.textContent = read('ct-base.css');
  w.document.head.append(st);
  w.plansReply = () => ({ ok: true, status: 200, json: async () => [plan] });
  w.draftReply = () => ({
    rev: plan.planRev,
    markdown: '# Plan',
    mockup: 'decisions',
    issues: items.map(({ title, body }) => ({ title, body })),
  });
  w.fetch = (url, opt) => {
    if (url.startsWith('plan/mockup?')) {
      return Promise.resolve({ ok: true, status: 200, headers: new w.Headers({ 'Content-Type': 'text/plain' }), text: async () => '<button>Save</button>' });
    }
    if (opt?.method === 'POST' && /^api\/plans\//.test(url)) {
      return Promise.resolve({ ok: true, status: 200, text: async () => 'OK' });
    }
    return origFetch(url, opt);
  };
  // Bug it catches (#3925): without passing d: view.d into PLAN_FILE.el(), visibleRuleOf(undefined) gives null
  // and missing-section issues show "Visible change not stated" even when Approve visible changes is off.
  const snap = full();
  snap.panels.rules.data.control.rules.visible = false;
  deliver(w, snap);
  await settle(); await settle();
  $(w, '.saved-card .btn-primary').click();
  // Opening Step 4 directly used to lose focus when the saved draft replaced the heading.
  $(w, '#plan-file-step').click();
  const heading = $(w, '#plan-file-preview h2[tabindex="-1"]');
  assert.equal(w.document.activeElement, heading);
  await settle(); await settle();
  assert.equal(heading.isConnected, false, 'the draft read redrew Step 4');
  assert.equal(w.document.activeElement, $(w, '#plan-file-preview h2[tabindex="-1"]'));

  // Plain-English tooltips on Plan spend, File button, rev chip, badges, and Mockup control map.
  assert.match($(w, '.plan-tools .fact-measure').title, /\$5\.00.*stop/i);
  const bar = $(w, '#plan-file-preview .plan-file-pre');
  assert.equal(w.getComputedStyle(bar).position, 'sticky');
  // jsdom cannot resolve calc() here. A zero offset hides the bar behind the Board header.
  const rules = Array.from(st.sheet.cssRules);
  const sticky = rules.find((r) => r.selectorText === '.plan-file-preview .plan-file-pre');
  assert.equal(sticky.style.top, rules.find((r) => r.selectorText === '.onboard-rail').style.top);
  assert.equal(bar.querySelector('.chip').textContent, 'Not checked');
  assert.match(bar.textContent, /Held issues wait for release in Queue.*releases eligible issues/);
  const pre = bar.querySelector('#plan-preflight');
  assert.equal(pre.nextElementSibling, bar.querySelector('#plan-file'));
  assert.match(bar.querySelector('#plan-file').title, /held.*Queue/i);
  assert.ok(bar.querySelector('#plan-file-queue'));
  assert.equal(w.document.querySelectorAll('.plan-preflight-btn, #plan-file, #plan-file-queue').length, 3);
  const revChip = $(w, '#plan-file-preview .chip-info');
  assert.equal(revChip.title, 'Revision 3 of this plan');
  const controls = $(w, '.plan-file-controls');
  assert.equal(controls.querySelector('.why-label').textContent, 'Mockup control map');
  assert.doesNotMatch(controls.textContent, /MOCKUPCTL/);

  // Multi-issue batch with Depends on: @2 keeps @k tooltips only on dependency disclosures and clarifies badges.
  const cards = w.document.querySelectorAll('.plan-file-issue');
  assert.match(cards[0].querySelector('.chip-info').textContent, /@1 · Parent/);
  assert.equal(cards[0].querySelector('details.plan-file-md > summary').title, '');
  assert.match(cards[2].querySelector('details.plan-file-md > summary').title, /@k/);
  assert.equal(cards[1].querySelector('[data-state="mockup"]').textContent, 'Mockup attached');
  assert.match(cards[1].querySelector('[data-state="mockup"]').title, /decisions/);
  assert.doesNotMatch(cards[1].textContent, /Mockup decisions to register/);
  assert.match(cards[0].querySelector('[data-state="held"]').title, /held.*Queue/i);
  assert.equal(cards[0].querySelector('[data-state="visible"]').textContent, 'No approval needed');
  assert.match(cards[0].querySelector('[data-state="visible"]').title, /Approve visible changes is off/);

  // Clicking Preflight turns it green with the breakdown and approval blocker beside File.
  const idleBg = w.getComputedStyle(pre).backgroundColor;
  pre.click();
  await settle(); await settle();
  const passedBtn = $(w, '#plan-file-preview #plan-preflight');
  assert.equal(passedBtn.textContent, '✓ Preflight passed');
  assert.ok(passedBtn.classList.contains('is-passed'));
  const passedStyle = w.getComputedStyle(passedBtn);
  assert.notEqual(passedStyle.backgroundColor, idleBg);
  assert.equal(passedStyle.backgroundColor, 'rgb(224, 243, 232)');
  assert.equal(passedStyle.borderColor, 'rgb(21, 128, 61)');
  assert.equal(passedStyle.color, 'rgb(14, 101, 55)');
  assert.match($(w, '.plan-preflight-summary').textContent, /3 issues valid · 1 benefit hold · 1 visible change awaiting approval · all held on create/);
  assert.equal($(w, '.plan-file-pre .chip').textContent, 'Preflight passed');
  for (const id of ['plan-file', 'plan-file-queue']) {
    const btn = w.document.getElementById(id);
    assert.ok(btn.disabled);
    const reason = w.document.getElementById(btn.getAttribute('aria-describedby'));
    assert.ok(btn.parentElement.contains(reason) && !reason.hidden);
    assert.match(reason.textContent, /Approve the visible change of @2 first/);
  }
  $(w, '#plan-file-yes-2').click();
  assert.match($(w, '.plan-preflight-summary').textContent, /visible wording approved/);
  assert.match($(w, '.plan-file-pre').textContent, /3 issues valid · 1 benefit hold · visible wording approved · all held on create/);
});

// Bug it catches (E1-E7 of #3607): a stopped filing with a filed UI child showed "Mockup attached" / "once filed",
// single-issue maps showed "@1", and the Match dialog did not use the batch card’s position.
test('Plan uses filed mockup/attach badges on stopped filings and distinguishes standalone map labels from batch Match labels', async () => {
  const sha = 'c'.repeat(64);
  const oneUi = item(1, 'Single UI', B2(WORDS), { ui: true, mockupLines: 'Mockup lines: M1-1', mockupRanges: [[1, 1]], batchMockup: 'decisions', batchMockupSha: sha });
  const w1 = v2({ query: '?tab=plan' }), origFetch = w1.fetch;
  w1.plansReply = () => ({ ok: true, status: 200, json: async () => [{ ...PLAN, batchFresh: true, mockups: [{ name: 'decisions', sha256: sha }], batch: [oneUi] }] });
  w1.draftReply = () => ({ rev: PLAN.planRev, markdown: '# One', mockup: 'decisions', issues: [{ title: oneUi.title, body: oneUi.body }] });
  w1.fetch = (url, opt) => (url.startsWith('plan/mockup?')
    ? Promise.resolve({ ok: true, status: 200, headers: new w1.Headers({ 'Content-Type': 'text/plain' }), text: async () => '<button>Save</button>' })
    : origFetch(url, opt));
  deliver(w1, full());
  await settle(); await settle();
  $(w1, '.saved-card .btn-primary').click();
  $(w1, '#plan-file-step').click();
  await settle(); await settle();
  assert.equal($(w1, '.plan-file-ctl .chip-info').textContent, 'Issue 1');
  assert.doesNotMatch($(w1, '.plan-file-controls').textContent, /@1/);

  const issues = PLAN.batch.map((x) => issue(x.at, x.title));
  Object.assign(issues[0], { state: 'filed', number: 201, url: 'https://github.com/o/r/issues/201', ready: true });
  Object.assign(issues[1], { state: 'filed', number: 202, url: 'https://github.com/o/r/issues/202', ready: false, attached: false, ui: true, mockup: false });
  Object.assign(issues[2], { state: 'ambiguous' });
  const w2 = await filePage({ ...PLAN, filing: { state: 'stopped', reason: 'timeout', running: false, repo: 'https://github.com/o/r', digest: sha, issues } });
  const cards = w2.document.querySelectorAll('.plan-file-issue');
  assert.equal(cards[1].querySelector('[data-state="mockup"]').textContent, 'Mockup not registered yet');
  assert.match(cards[1].querySelector('[data-state="mockup"]').title, /was filed.*not registered/i);
  assert.equal(cards[1].querySelector('[data-state="attached"]').textContent, 'Not attached yet');
  assert.match(cards[1].querySelector('[data-state="attached"]').title, /was filed.*not attached/i);
  $(w2, '#plan-found').click();
  assert.equal($(w2, 'dialog.plan-confirm h2').textContent, 'Match @3');
  assert.equal($(w2, 'dialog.plan-confirm').getAttribute('aria-label'), 'Match @3');
});

// Bug it catches (#3599, #3606): during an in-flight draft run, the running banner said "The planner answers the chat"
// with a bare space before cli / model, Plan spend ignored live.usd, Implementation Tasks told the user to click a
// disabled Draft Plan & Issues button, and changing the Planner menus while running repeated the recorded seat in both
// .plan-head and .plan-bar-run in two different formats.
test('an in-flight draft run shows drafting status in the banner and tasks, single header seat chip when reseated, and live Plan spend', async () => {
  const drafting = { ...PLAN, batch: null, state: 'running', run: 2, draftRun: 2, spent: 0.12,
    live: { run: 2, kind: 'chat', startedAt: '2026-12-08T05:01:00Z', alive: true, lastOutputAt: '2026-12-08T05:01:55Z', usd: 1.26 } };
  const w = await page(drafting);
  const banner = $(w, '.plan-bar-run').textContent;
  assert.ok(banner.includes('Drafting the plan and issues'), 'banner reports drafting');
  assert.ok(!banner.includes('The planner answers the chat'), 'banner does not report chat');
  assert.ok(banner.includes('$1.26 so far'), 'banner shows live cost');
  assert.ok(!banner.includes('claude / claude-opus-5-5'), 'banner omits seat when it matches the Planner bar');
  assert.equal($(w, '.plan-head .chip-info'), null, 'header omits seat chip when it matches the Planner bar');
  const effort = $(w, '#plan-planner-effort');
  effort.value = 'medium';
  effort.dispatchEvent(new w.Event('change', { bubbles: true }));
  assert.equal($(w, '.plan-head .chip-info')?.textContent, 'claude · claude-opus-5-5 · high',
    'header shows single concise recorded-seat chip when Planner bar differs');
  assert.doesNotMatch($(w, '.plan-bar-run').textContent, /claude\s*[\/·]\s*claude-opus-5-5/,
    'running banner does not duplicate the recorded seat shown in .plan-head');
  const spend = () => [...w.document.querySelectorAll('.plan-tools .fact-measure')].find((m) => m.querySelector('.fact-label').textContent === 'Plan spend')?.querySelector('.fact-value').textContent;
  assert.equal(spend(), '$1.38 / $5.00', 'Plan spend includes live.usd');
  const taskMsg = $(w, '.plan-doc h2:last-of-type + p').textContent;
  assert.match(taskMsg, /Drafting the plan and issues/);
  assert.doesNotMatch(taskMsg, /No draft yet|Click Draft plan & issues/);
  assert.equal($(w, '#plan-rv-draft').disabled, true);
  // Once the draft finishes and spend is settled, Plan spend must not double-count a lingering live.usd.
  w.plansReply = () => ({ ok: true, status: 200, json: async () => [{ ...PLAN, state: 'done', run: 2, draftRun: 2, spent: 1.38, batchFresh: true, live: { ...drafting.live, alive: false } }] });
  advance(w, 2000);
  await settle(); await settle();
  assert.equal($(w, '.plan-bar-run'), null);
  assert.equal(spend(), '$1.38 / $5.00', 'settled draft spend is not double-counted');
});

// Bug it catches (#3611): Copy Markdown and Download .md stayed enabled or lacked explanatory tooltips when no saved Markdown was loaded.
test('Copy Markdown and Download .md disable with tooltips when no saved Markdown is loaded', async () => {
  const noDraft = await page({ ...PLAN, batch: null, batchFresh: false });
  assert.equal($(noDraft, '#plan-md-copy').disabled, true);
  assert.equal($(noDraft, '#plan-md-download').disabled, true);
  assert.equal($(noDraft, '#plan-md-copy').title, 'No saved plan Markdown is loaded.');
  assert.equal($(noDraft, '#plan-md-download').title, 'No saved plan Markdown is loaded.');
});

// Bug it catches (#3611): PLAN_LIST.lockRun clobbered the missing-Markdown tooltip on disabled Copy Markdown and Download .md buttons during an in-flight run.
test('in-flight run lock preserves the missing-Markdown tooltip on Copy Markdown and Download .md', async () => {
  const inFlight = await page({ ...PLAN, batch: null, batchFresh: false, state: 'running', live: { kind: 'draft', run: 2 } });
  assert.equal($(inFlight, '#plan-md-copy').disabled, true);
  assert.equal($(inFlight, '#plan-md-download').disabled, true);
  assert.equal($(inFlight, '#plan-md-copy').title, 'No saved plan Markdown is loaded.', 'lockRun must not clobber missing-Markdown tooltip');
  assert.equal($(inFlight, '#plan-md-download').title, 'No saved plan Markdown is loaded.', 'lockRun must not clobber missing-Markdown tooltip');
});

// Bug it catches (#3611): Copy Markdown and Download .md locked out in read-only mode, fetched /draft twice,
// lost their 2-second confirmation/error across polling redraws, or leaked Blob object URLs on Download .md.
test('Copy Markdown and Download .md work in read-only mode across redraws and revoke Blob URLs', async () => {
  const plan = { ...PLAN, name: 'Wide Editor / Copy: Plan?', batchFresh: true };
  const w = v2({ query: '?tab=plan' }), origFetch = w.fetch;
  let resolveDraft;
  w.plansReply = () => ({ ok: true, status: 200, headers: new w.Headers({ 'X-Plan-Access': 'read' }), json: async () => [plan] });
  w.fetch = (url, opt) => {
    if (url === `api/plans/${ID}/draft?repo=sample`) {
      w.draftReads = (w.draftReads || 0) + 1;
      return new Promise((res) => { resolveDraft = res; });
    }
    return origFetch(url, opt);
  };
  deliver(w, full());
  await settle(); await settle();
  $(w, '.saved-card .btn-primary').click();
  $(w, '#plan-document').click();
  assert.equal($(w, '#plan-md-copy').disabled, true);
  assert.equal($(w, '#plan-md-copy').title, 'Reading the saved draft…');
  assert.equal($(w, '#plan-rv-draft').disabled, true, 'read-only lock disables write actions');

  resolveDraft({ ok: true, status: 200, json: async () => ({ rev: plan.planRev, markdown: '# Saved\n',
    issues: batch(WORDS).map(({ title, body }) => ({ title, body })), mockup: 'v1' }) });
  await settle();
  assert.equal(w.draftReads, 1, 'header actions reuse readSource without an extra /draft fetch');
  assert.equal($(w, '#plan-md-copy').disabled, false, 'read-only mode keeps Copy Markdown enabled');
  assert.equal($(w, '#plan-md-download').disabled, false, 'read-only mode keeps Download .md enabled');
  assert.equal($(w, '#plan-edit').disabled, true, 'read-only mode keeps Edit draft disabled');

  const copied = [];
  Object.defineProperty(w.navigator, 'clipboard', { configurable: true, value: { writeText: async (s) => copied.push(s) } });
  advance(w, 29000);
  const asksBefore = w.plansAsks.length;
  $(w, '#plan-md-copy').click();
  await settle();
  assert.deepEqual(copied, ['# Saved\n']);
  assert.equal($(w, '#plan-md-copy').textContent, '✓ Copied');

  // Polling redraw at +1 s must preserve the 2-second confirmation; expiry at +2 s restores the label.
  advance(w, 1000);
  await settle(); await settle();
  assert.equal(w.plansAsks.length, asksBefore + 1, 'polling refresh ran during confirmation window');
  assert.equal($(w, '#plan-md-copy').textContent, '✓ Copied');
  assert.equal($(w, '#plan-md-copy').disabled, false);
  advance(w, 1000);
  assert.equal($(w, '#plan-md-copy').textContent, 'Copy Markdown');

  // Clipboard rejection and missing clipboard both surface inline error feedback for 2 seconds.
  Object.defineProperty(w.navigator, 'clipboard', { configurable: true, value: { writeText: () => Promise.reject(new Error('denied')) } });
  $(w, '#plan-md-copy').click();
  await settle();
  assert.equal($(w, '#plan-md-copy').textContent, 'Copy failed');
  assert.match($(w, '#plan-md-copy').title, /Could not copy Markdown/);
  advance(w, 2000);
  assert.equal($(w, '#plan-md-copy').textContent, 'Copy Markdown');

  Object.defineProperty(w.navigator, 'clipboard', { configurable: true, value: undefined });
  $(w, '#plan-md-copy').click();
  assert.equal($(w, '#plan-md-copy').textContent, 'Copy unavailable');
  assert.match($(w, '#plan-md-copy').title, /not available/);
  advance(w, 2000);
  assert.equal($(w, '#plan-md-copy').textContent, 'Copy Markdown');

  // Download .md creates a text/markdown;charset=utf-8 Blob URL, clicks a sanitized .md anchor, removes it, and revokes the URL.
  const events = [], origCreate = w.URL.createObjectURL, origRevoke = w.URL.revokeObjectURL, origClick = w.HTMLAnchorElement.prototype.click;
  let createdBlob = null, clicked = null;
  w.URL.createObjectURL = (blob) => { createdBlob = blob; events.push('create'); return 'blob:plan-md-1'; };
  w.URL.revokeObjectURL = (url) => { events.push(`revoke:${url}`); };
  w.HTMLAnchorElement.prototype.click = function () {
    clicked = { href: this.getAttribute('href'), download: this.download, connected: this.isConnected };
    events.push('click');
  };
  try {
    $(w, '#plan-md-download').click();
  } finally {
    w.URL.createObjectURL = origCreate;
    w.URL.revokeObjectURL = origRevoke;
    w.HTMLAnchorElement.prototype.click = origClick;
  }
  assert.equal(createdBlob.type, 'text/markdown;charset=utf-8');
  assert.equal(await createdBlob.text(), '# Saved\n');
  assert.deepEqual(clicked, { href: 'blob:plan-md-1', download: 'wide-editor-copy-plan.md', connected: true });
  assert.deepEqual(events, ['create', 'click', 'revoke:blob:plan-md-1']);
  assert.equal(w.document.querySelector('a[download]'), null, 'temporary download anchor is removed');
});

test('Copy Markdown repaints confirmation, error, and unavailable labels on step 3 (Draft & Review)', async () => {
  const plan = { ...PLAN, batchFresh: true };
  const w = v2({ query: '?tab=plan' });
  w.plansReply = () => ({ ok: true, status: 200, json: async () => [plan] });
  w.draftReply = () => ({ rev: plan.planRev, markdown: '# Saved\n',
    issues: batch(WORDS).map(({ title, body }) => ({ title, body })), mockup: 'v1' });
  deliver(w, full());
  await settle(); await settle();
  $(w, '.saved-card .btn-primary').click();
  $(w, '#plan-document').click();
  await settle(); await settle();
  assert.equal($(w, '#plan-document').getAttribute('aria-current'), 'step');
  assert.equal($(w, '#plan-md-copy').disabled, false);
  // A redraw must keep both exports and the copy feedback directly in the header.
  const exportsInHeader = () => {
    const row = $(w, '.plan-doc-head .plan-bar-row');
    assert.ok(row.querySelector(':scope > #plan-md-copy'));
    assert.ok(row.querySelector(':scope > #plan-md-download'));
  };
  exportsInHeader();

  const copied = [];
  Object.defineProperty(w.navigator, 'clipboard', { configurable: true, value: { writeText: async (s) => copied.push(s) } });
  $(w, '#plan-md-copy').click();
  await settle();
  assert.deepEqual(copied, ['# Saved\n']);
  exportsInHeader();
  assert.equal($(w, '#plan-md-copy').textContent, '✓ Copied');
  advance(w, 2000);
  assert.equal($(w, '#plan-md-copy').textContent, 'Copy Markdown');

  Object.defineProperty(w.navigator, 'clipboard', { configurable: true, value: { writeText: () => Promise.reject(new Error('denied')) } });
  $(w, '#plan-md-copy').click();
  await settle();
  assert.equal($(w, '#plan-md-copy').textContent, 'Copy failed');
  advance(w, 2000);
  assert.equal($(w, '#plan-md-copy').textContent, 'Copy Markdown');

  Object.defineProperty(w.navigator, 'clipboard', { configurable: true, value: undefined });
  $(w, '#plan-md-copy').click();
  assert.equal($(w, '#plan-md-copy').textContent, 'Copy unavailable');
  advance(w, 2000);
  assert.equal($(w, '#plan-md-copy').textContent, 'Copy Markdown');
});

// Bug it catches (#3599): clicking Run preflight gave no inline "Running preflight…" feedback on #plan-preflight
// while the request was in flight, and an off-screen preflight error was not scrolled into view.
test('#plan-preflight shows Running preflight… inline while running and scrolls off-screen preflight errors into view', async () => {
  const w = await filePage({ ...PLAN, batchFresh: true });
  const fetch = w.fetch;
  let finishPreflight = null;
  let preflightMode = 'ok';
  w.fetch = (url, opt) => {
    if (opt && url.endsWith('/preflight')) {
      return new Promise((resolve) => {
        finishPreflight = () => resolve(preflightMode === 'ok'
          ? { ok: true, status: 200, text: async () => 'OK' }
          : { ok: false, status: 500, text: async () => 'Validator crashed' });
      });
    }
    return fetch(url, opt);
  };
  let scrolls = 0;
  const origRect = w.HTMLElement.prototype.getBoundingClientRect;
  w.HTMLElement.prototype.getBoundingClientRect = function () {
    return this.id === 'plan-bar' ? { top: -120, bottom: -70, left: 0, right: 600, width: 600, height: 50 } : origRect.call(this);
  };
  w.HTMLElement.prototype.scrollIntoView = function () {
    if (this.id === 'plan-bar') scrolls += 1;
  };
  $(w, '#plan-preflight').click();
  assert.equal($(w, '#plan-preflight').textContent, 'Checking');
  assert.equal($(w, '#plan-preflight').disabled, true);
  assert.equal($(w, '#plan-preflight').getAttribute('aria-busy'), 'true');
  assert.ok($(w, '#plan-preflight').querySelector('.af-ring'));
  assert.equal($(w, '.plan-file-pre .chip').textContent, 'Checking');
  // Bug it catches (#4645 F1): busyReason() appended preflightSummary().label ("Running preflight…") to
  // #plan-file-reason alongside ACT_FEEDBACK's Checking button.
  assert.equal($(w, '#plan-file-reason').textContent, 'Approve the visible change of @2 first. The Board checks revision 3 with Preflight before filing.');
  assert.equal($(w, '#plan-bar').hidden, true, 'no bare Working… bar while preflight shows inline label');
  finishPreflight();
  await settle(); await settle();
  assert.equal($(w, '#plan-preflight').textContent, '✓ Preflight passed');
  assert.equal($(w, '#plan-preflight').getAttribute('aria-busy'), null);
  assert.equal(scrolls, 0, 'passing preflight does not scroll #plan-bar');
  // Bug it catches (#4645 E11): after the 2.5 s OK_MS timer cleared ACT_FEEDBACK state, paint() matched renderSig
  // and skipped rebuilding, leaving #plan-preflight reverted to "Run preflight".
  advance(w, 2500);
  assert.equal($(w, '#plan-preflight').textContent, '✓ Preflight passed', 'OK_MS expiry keeps Preflight passed label');
  // Re-running preflight when the server returns 500 shows Try again and scrolls the error notice into view.
  preflightMode = 'error';
  $(w, '#plan-preflight').click();
  assert.equal($(w, '#plan-preflight').textContent, 'Checking');
  assert.equal($(w, '#plan-file-reason').textContent, 'Approve the visible change of @2 first.', 'rerun after pass renders no progress text in #plan-file-reason');
  finishPreflight();
  await settle(); await settle();
  assert.equal($(w, '#plan-preflight').textContent, 'Try again');
  assert.equal($(w, '#plan-bar').dataset.tone, 'bad');
  assert.match($(w, '#plan-bar').textContent, /Validator crashed/);
  assert.ok($(w, '#plan-note-close'), 'preflight error notice has Close button');
  assert.equal(scrolls, 1, 'off-screen preflight error scrolls #plan-bar into view');
});

// Bug it catches (#3605): Settled Decisions rows on the Plan tab were static <div> elements, so users could not click
// a decision row to jump directly back to edit that decision (or navigate it in read-only mode).
test('clicking a Settled Decisions row on the Plan tab opens that decision directly on Decisions', async () => {
  const decisions = [
    { id: 'D-01', title: 'Store', chosen: 'A', options: [{ id: 'A', name: 'Files' }, { id: 'B', name: 'SQLite' }] },
    { id: 'D-02', title: 'Layout', chosen: 'B', options: [{ id: 'A', name: 'Tabs' }, { id: 'B', name: 'Grid' }] },
  ];
  const w = await page({ ...PLAN, batchFresh: true, decisions, decisionNames: ['d1', 'd2'] });
  const rows = Array.from(w.document.querySelectorAll('.plan-summary button.plan-file-dec'));
  assert.equal(rows.length, 2, 'each Settled decisions row renders as a button');
  assert.equal(rows[1].id, 'plan-settled-2');
  assert.equal(rows[1].dataset.decision, 'D-02');
  rows[1].click();
  assert.ok($(w, '.plan-decisions'), 'clicking row switches to Decisions stage');
  assert.equal($(w, '#plan-question').textContent, 'Layout', 'opens the clicked decision directly');
  assert.equal(w.document.activeElement, $(w, '#plan-question'), 'focuses the opened decision heading');

  // Read-only mode still permits jumping from Settled Decisions and navigating with Previous.
  w.plansReply = () => ({ ok: true, status: 200, headers: new w.Headers({ 'X-Plan-Access': 'read' }), json: async () => [{ ...PLAN, batchFresh: true, decisions, decisionNames: ['d1', 'd2'] }] });
  advance(w, 30000); await settle(); await settle();
  assert.equal($(w, '#plan-dec-prev').disabled, false, 'Previous stays enabled in read-only mode on Decision 2');
  $(w, '#plan-document').click();
  // The task shortcut must remain usable without write access and focus Step 4 without filing.
  $(w, '#plan-go-file').click();
  assert.equal($(w, '#plan-file-step').getAttribute('aria-current'), 'step');
  assert.equal(w.document.activeElement.id, 'plan-file-heading');
  assert.deepEqual(w.planPosts, []);
  $(w, '#plan-document').click();
  assert.equal($(w, '#plan-settled-1').disabled, false, 'Settled decisions rows stay clickable in read-only mode');
  $(w, '#plan-settled-1').click();
  assert.equal($(w, '#plan-question').textContent, 'Store');
});

// Bug it catches (#3611): Revise plan showed no shortcut hint or tooltip, accepted Shift+Ctrl+Enter or blank Cmd+Enter,
// or diverged from the shared Cmd/Ctrl+Enter submit rule.
test('Revise plan shows a subtle shortcut hint and guards Cmd+Enter against blank or shifted submits', async () => {
  const w = await page({ ...PLAN, batchFresh: true });
  const input = $(w, '#plan-revise-input');
  const send = $(w, '#plan-revise-send');
  const hint = $(w, '.plan-revise .plan-key-hint');
  assert.ok(hint, 'Revise plan shows shortcut hint');
  assert.match(hint.textContent, /⌘Enter.*Ctrl\+Enter/);
  assert.match(send.title, /Cmd\+Enter or Ctrl\+Enter/);

  input.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Enter', metaKey: true, bubbles: true, cancelable: true }));
  await settle();
  assert.deepEqual(w.planPosts, [], 'blank revise input does not submit on Cmd+Enter');

  input.value = 'Tighten the scope.';
  input.dispatchEvent(new w.Event('input', { bubbles: true }));
  input.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Enter', ctrlKey: true, shiftKey: true, bubbles: true, cancelable: true }));
  await settle();
  assert.deepEqual(w.planPosts, [], 'Ctrl+Shift+Enter does not submit revision');

  const cmdEv = new w.KeyboardEvent('keydown', { key: 'Enter', metaKey: true, bubbles: true, cancelable: true });
  input.dispatchEvent(cmdEv);
  await settle();
  assert.equal(cmdEv.defaultPrevented, true);
  assert.equal(w.planPosts.length, 1);
  assert.equal(w.planPosts[0].body.message, 'Tighten the scope.');
});

// Bug it catches (#3901): when a draft run failed, #plan-bar rendered both barReason() ("Draft · <reason>") and
// noteRow() ("The run ended failed: <reason>.") at the same time instead of restoring barReason() only after Close.
test('#plan-bar does not duplicate the draft failure reason while the run-end notice is open', async () => {
  const reason = 'the answer has no plan block';
  const plan = { ...PLAN, batch: null };
  const w = await page(plan);
  const bar = () => $(w, '#plan-bar').textContent;
  w.editReply = { status: 202, text: JSON.stringify({ plan: ID, run: 2 }) };
  let failed = false;
  w.plansReply = () => ({ ok: true, status: 200, json: async () => [failed
    ? { ...plan, run: 2, draftRun: 2, state: 'failed', reason }
    : w.planPosts.length ? { ...plan, run: 2, draftRun: 2, state: 'running' } : plan] });
  $(w, '#plan-rv-draft').click();
  $(w, '#plan-confirm').click();
  await settle();
  failed = true;
  w.logReply = { events: [{ run: 2, kind: 'end', state: 'failed', reason }], cursor: 1 };
  advance(w, 2000);
  await settle(); await settle();
  assert.match(bar(), /The run ended failed: the answer has no plan block\./);
  assert.doesNotMatch(bar(), /Draft · the answer has no plan block/);
  assert.ok($(w, `#plan-rerun-${ID}`), 'Retry last turn stays visible');
  $(w, '#plan-note-close').click();
  assert.doesNotMatch(bar(), /The run ended failed:/);
  assert.match(bar(), /Draft · the answer has no plan block/);
});

// Bug it catches (#3902): clicking Draft Plan & Issues after a failed draft sent POST /draft, which plango() refuses
// because the last turn has no answer, instead of resuming the failed draft (with any selected reseat).
test('Draft Plan & Issues resumes a failed draft instead of calling /draft and forwards a changed seat', async () => {
  const plan = { ...PLAN, batch: null, run: 2, draftRun: 2, state: 'failed', reason: 'the answer has no plan block' };
  const w = await page(plan);
  w.editReply = { status: 202, text: JSON.stringify({ plan: ID, run: 3 }) };
  const draftBtn = $(w, '#plan-rv-draft');
  assert.equal(draftBtn.disabled, false);
  const effort = $(w, '#plan-planner-effort');
  effort.value = 'medium';
  effort.dispatchEvent(new w.Event('change', { bubbles: true }));
  $(w, '#plan-rv-draft').click();
  const dialog = $(w, '.plan-confirm');
  assert.match(dialog.textContent, /Resume the unanswered draft/);
  assert.match(dialog.textContent, /claude · claude-opus-5-5 · medium/);
  $(w, '#plan-confirm').click();
  await settle();
  const seat = { cli: PLAN.cli, model: PLAN.model, effort: 'medium' };
  assert.deepEqual(w.planPosts, [{ url: `api/plans/${ID}/resume`, body: { repo: 'sample', rev: PLAN.planRev, seat } }]);
});

// Bug it catches (#3902): Retry last turn ignored dr.reseat[plan.id] in its cost cue, confirmation dialog, and POST body.
test('Retry last turn updates cost cue and confirmation seat, and sends seat on resume', async () => {
  const plan = { ...PLAN, batch: null, run: 2, draftRun: 1, state: 'failed', reason: 'turn failed', runUsd: 0.08 };
  const w = await page(plan);
  w.editReply = { status: 202, text: JSON.stringify({ plan: ID, run: 3 }) };
  assert.equal($(w, `#plan-rerun-${ID} .cost-hint`).textContent, '~$0.08');
  const effort = $(w, '#plan-planner-effort');
  effort.value = 'medium';
  effort.dispatchEvent(new w.Event('change', { bubbles: true }));
  assert.equal($(w, `#plan-rerun-${ID} .cost-hint`).textContent, 'Paid run');
  $(w, `#plan-rerun-${ID}`).click();
  assert.match($(w, '.plan-confirm').textContent, /claude · claude-opus-5-5 · medium/);
  $(w, '#plan-confirm').click();
  await settle();
  const seat = { cli: PLAN.cli, model: PLAN.model, effort: 'medium' };
  assert.deepEqual(w.planPosts, [{ url: `api/plans/${ID}/resume`, body: { repo: 'sample', rev: PLAN.planRev, seat } }]);
});

// Bug it catches (#3902): draftWhy() allowed Draft Plan & Issues when a non-draft turn was unanswered, firing a
// guaranteed-refused POST /draft instead of telling the user to retry the unanswered turn first.
test('Draft Plan & Issues is disabled with a clear message when a non-draft turn is unanswered', async () => {
  const plan = { ...PLAN, batch: null, run: 2, draftRun: 1, state: 'failed', reason: 'turn failed' };
  const w = await page(plan);
  const draftBtn = $(w, '#plan-rv-draft');
  assert.equal(draftBtn.disabled, true);
  assert.match($(w, '.plan-doc-head').textContent, /Retry the unanswered turn first\./);
  draftBtn.click();
  await settle();
  assert.equal($(w, '.plan-confirm'), null);
  assert.deepEqual(w.planPosts, []);
});

// Bug it catches (#3909): issue disclosures and ambiguous filing receipts rendered raw <pre class="plan-file-body">,
// .plan-file-body forced monospace pre-wrap, and taskRowEl() left inline Markdown markers literal with italic code.
test('issue disclosures, ambiguous receipts, and task summaries render formatted Markdown and preserve open state', async () => {
  const sha = 'a'.repeat(64);
  const filedBody = [
    'Benefit: Render **bold**, *italic*, `code`, and ~~old~~.',
    '',
    '## Cause',
    '> Quoted note',
    '- [x] Checked',
    '',
    '| Col | Val |',
    '| --- | --- |',
    '| A | B |',
    '',
    '<script>alert(1)</script>',
  ].join('\n');
  const draftBody = '## Draft\n**Different** source ~~text~~.';
  const batch = [item(1, 'Markdown task', filedBody + '\n\nPlan: plan 0123456789ab', { batchMockup: null })];
  const issues = batch.map((x) => ({ ...issue(x.at, x.title), state: 'ambiguous' }));
  const plan = { ...PLAN, batchFresh: true, batch, filing: { state: 'stopped', reason: 'timeout', running: false, repo: 'https://github.com/o/r', digest: sha, issues } };
  const w = v2({ query: '?tab=plan' });
  const st = w.document.createElement('style');
  st.textContent = read('ct-base.css') + '\n' + read('ct-panels.css');
  w.document.head.append(st);
  let batchFresh = true;
  w.plansReply = () => ({ ok: true, status: 200, json: async () => [{ ...plan, batchFresh }] });
  w.draftReply = () => ({ rev: plan.planRev, markdown: '# Plan', mockup: null, issues: [{ title: batch[0].title, body: draftBody }] });
  deliver(w, full());
  await settle(); await settle();
  $(w, '.saved-card .btn-primary').click();
  $(w, '#plan-document').click();
  await settle(); await settle();

  // Task summary renders inline Markdown with upright monospace inline code.
  const taskSummary = $(w, '#task-1 > div');
  assert.equal(taskSummary.querySelector('strong').textContent, 'bold');
  assert.equal(taskSummary.querySelector('em').textContent, 'italic');
  assert.equal(taskSummary.querySelector('del').textContent, 'old');
  const taskCode = taskSummary.querySelector('code.why-code');
  assert.equal(taskCode.textContent, 'code');
  assert.equal(w.getComputedStyle(taskCode).fontStyle, 'normal');

  $(w, '#plan-file-step').click();
  // Both issue disclosures render formatted Markdown inside div.plan-file-body, not raw <pre>.
  const disclosures = w.document.querySelectorAll('.plan-file-issue details.plan-file-md');
  assert.equal(disclosures.length, 2);
  assert.equal(w.document.querySelector('pre.plan-file-body'), null);
  const filedBox = disclosures[0].querySelector('div.plan-file-body');
  assert.ok(filedBox.querySelector('.plan-md h3.plan-md-h'));
  assert.ok(filedBox.querySelector('.plan-md blockquote'));
  assert.equal(filedBox.querySelector('.plan-md input.plan-md-check').checked, true);
  assert.ok(filedBox.querySelector('.plan-md .plan-md-table-wrap table.cmp-table'));
  assert.equal(filedBox.querySelector('script'), null);
  assert.match(filedBox.textContent, /<script>alert\(1\)<\/script>/);
  assert.notEqual(w.getComputedStyle(filedBox).whiteSpace, 'pre-wrap');

  const sourceBox = disclosures[1].querySelector('div.plan-file-body');
  assert.equal(sourceBox.querySelector('.plan-md strong').textContent, 'Different');
  assert.equal(sourceBox.querySelector('.plan-md del').textContent, 'text');

  // Ambiguous filing receipt renders formatted Markdown inside div.plan-file-body.
  const receiptBox = $(w, '.plan-file-receipt div.plan-file-body');
  assert.ok(receiptBox.querySelector('.plan-md h3.plan-md-h'));
  assert.equal(receiptBox.querySelector('.plan-md strong').textContent, 'bold');

  // Disclosure open state survives a polling redraw through hold().
  disclosures[0].open = true;
  disclosures[1].open = true;
  batchFresh = false;
  advance(w, 30000);
  await settle(); await settle();
  const nextDisclosures = w.document.querySelectorAll('.plan-file-issue details.plan-file-md');
  assert.notEqual(nextDisclosures[0], disclosures[0], 'redraw replaced the disclosure DOM nodes');
  assert.equal(nextDisclosures[0].open, true);
  assert.equal(nextDisclosures[1].open, true);
});

// Bug it catches (#3910): running review banners gated inline activity and the Activity drawer behind s.body.run,
// collided on dataset.activityKey with planner run N, leaked planner dr.liveEvents into review round N, showed
// "Waiting for planner activity…" when empty, or remounted the Activity drawer on live polls.
test('running review round banner shows live activity, isolates planner liveEvents, handles empty state, and patches in place', async () => {
  const t0 = new Date(Date.now() - 8000).toISOString();
  const t1 = new Date(Date.now() - 2000).toISOString();
  const t2 = new Date(Date.now() - 1000).toISOString();
  const seats = [
    { seat: 1, role: 'reviewer', cli: 'codex', model: 'gpt-6.1-sol', effort: 'low', lens: 'security', status: 'running', reason: null },
    { seat: 2, role: 'judge', cli: 'claude', model: 'claude-opus-5-5', effort: 'high', lens: null, status: 'running', reason: null },
  ];
  const plannerRun1 = {
    ...PLAN, state: 'running', run: 1, round: null,
    live: { kind: 'start', run: 1, startedAt: t0, alive: true, lastOutputAt: t1, usd: 0.05, activity: { phase: 'reading', reads: 1, recent: ['Reading planner.js'] } },
  };
  const reviewRound1 = (lastOutputAt, usd, activity, roundSeats = seats) => ({
    ...PLAN, state: 'done', run: 1,
    round: { round: 1, state: 'running', seats: roundSeats, findings: [], stale: false, staleWhy: null, reason: null },
    live: { kind: 'review', run: 1, startedAt: t0, alive: true, lastOutputAt, usd, activity },
  });
  let current = plannerRun1;
  const w = v2({ query: '?tab=plan' }), origFetch = w.fetch;
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([current]) });
  w.logReply = {
    events: [
      { run: 1, kind: 'start', time: t0, cli: 'claude', model: 'claude-opus-5-5', effort: 'high' },
      { run: 1, kind: 'note', time: t0, level: 'error', text: 'PLANNER_LEAK_TOKEN' },
    ],
    cursor: 2,
    more: false,
  };
  w.fetch = (url, opt) => {
    if (url.startsWith(`api/plans/${ID}/draft`)) {
      return Promise.resolve({ ok: true, status: 200, json: async () => ({ rev: PLAN.planRev, markdown: '# Saved\n', issues: [], mockup: 'v1' }) });
    }
    return origFetch(url, opt);
  };
  deliver(w, full());
  await settle(); await settle();
  $(w, '.saved-card .btn-primary').click();
  await settle(); await settle();
  assert.equal($(w, '.run-banner .plan-activity-list').dataset.activityKey, `${ID}:start:1`);

  // Transition to review round 1 (same numeric run as planner run 1).
  current = reviewRound1(t1, 0.23, { phase: 'reading', reads: 3, recent: ['[security] Reading auth.js', '[judge] Waiting'] });
  advance(w, 2000);
  await settle(); await settle();
  const banner = $(w, '.run-banner');
  assert.match(banner.textContent, /Review round 1 is running/);
  assert.match(banner.textContent, /last output \d+ s ago/);
  assert.match(banner.textContent, /\$0\.23 so far/);
  assert.match(banner.textContent, /\[judge\] Waiting · 3 reads/);
  assert.equal(banner.querySelector('button').id, `plan-stop-review-${ID}`);

  const details = banner.querySelector('.plan-activity');
  assert.ok(details, 'Activity drawer renders on running review banner');
  assert.equal(details.open, false);
  details.open = true;
  details.dispatchEvent(new w.Event('toggle'));
  const list = details.querySelector('.plan-activity-list');
  assert.equal(list.dataset.activityKey, `${ID}:review:1`);
  assert.match(details.textContent, /security · codex · gpt-6\.1-sol · low/);
  assert.match(details.textContent, /judge · claude · claude-opus-5-5 · high/);
  assert.ok(details.querySelector('time.plan-activity-time'), 'synthesized Start rows carry live.startedAt');
  assert.doesNotMatch(details.textContent, /PLANNER_LEAK_TOKEN/, 'planner liveEvents for run 1 do not leak into review round 1');

  // Live poll updates last output, spend, inline summary, and drawer items in place without remounting.
  const studio = $(w, '.plan-studio');
  list.scrollTop = 40;
  current = reviewRound1(t2, 0.41, { phase: 'writing', reads: 5, recent: ['[security] Reading auth.js', '[security] Writing answer'] });
  advance(w, 2000);
  await settle(); await settle();
  assert.equal($(w, '.plan-studio'), studio, 'review live poll patches in place');
  assert.equal($(w, '.run-banner .plan-activity'), details, 'Activity drawer stays mounted');
  assert.equal(details.open, true);
  assert.equal($(w, '.run-banner .plan-activity-list'), list, 'Activity list stays mounted');
  assert.equal(list.scrollTop, 40, 'Activity list keeps scrollTop');
  assert.match($(w, '.run-banner').textContent, /\$0\.41 so far/);
  assert.match($(w, '.run-banner').textContent, /\[security\] Writing answer · 5 reads/);
  assert.match(details.textContent, /\[security\] Writing answer/);
  assert.doesNotMatch(details.textContent, /PLANNER_LEAK_TOKEN/);

  // Empty seats and empty activity show reviewer-specific waiting text.
  current = reviewRound1(t2, 0.41, { phase: 'starting', reads: 0, recent: [] }, []);
  advance(w, 2000);
  await settle(); await settle();
  assert.equal($(w, '.run-banner .plan-activity-empty')?.textContent, 'Waiting for reviewer activity…');
});

// Bug it catches (#3926, D5): Plan page lacked the File and queue button beside the held button, omitted queue: true,
// failed to disable the queue button with the reason when the user may not release, left buttons enabled while filing
// runs, or kept the queue button on already-filed plans.
test('Plan shows File and queue button with counts, sends queue: true, disables without release right or while running, and hides once filed', async () => {
  const tip = 'Creates the GitHub issues and releases them, so Conveyor starts to build them when a slot is free.';
  const w = await filePage({ ...PLAN, batchFresh: true });
  const rowBtns = [...w.document.querySelectorAll('#plan-file-preview .plan-file-pre button')];
  const held = $(w, '#plan-file');
  const queue = $(w, '#plan-file-queue');
  assert.ok(held && queue, 'both filing buttons render');
  assert.equal(rowBtns.at(-2), held, 'held button sits before queue button at the end of the action row');
  assert.equal(rowBtns.at(-1), queue, 'queue button sits at the end of the action row');
  assert.equal(held.textContent, 'File 3 held issues');
  assert.equal(queue.textContent, 'File and queue 3 issues');
  assert.equal(queue.className, 'btn');
  assert.ok(queue.title.endsWith(tip));
  assert.ok(held.disabled && queue.disabled, 'neither filing path can start preflight before approval');

  $(w, '#plan-preflight').click();
  await settle(); await settle();
  $(w, '#plan-file-yes-2').click();
  $(w, '#plan-file-queue').click();
  assert.match($(w, '.plan-confirm h2').textContent, /File and queue 3 issues/);
  assert.doesNotMatch($(w, '.plan-confirm').textContent, /All stay held/);
  $(w, '#plan-confirm').click();
  await settle();
  assert.deepEqual(w.planPosts, [
    { url: `api/plans/${ID}/preflight`, body: { repo: 'sample', rev: 3 } },
    { url: `api/plans/${ID}/file`, body: { repo: 'sample', rev: 3, queue: true } },
  ]);

  // Single-issue count wording.
  const single = await filePage({ ...PLAN, batchFresh: true, batch: [item(1, 'Solo', B1)] });
  assert.equal($(single, '#plan-file').textContent, 'File 1 held issue');
  assert.equal($(single, '#plan-file-queue').textContent, 'File and queue 1 issue');

  // Person who may file (X-Plan-Access: write) but may not release (X-Plan-Release: read).
  const noRel = v2({ query: '?tab=plan' }), origFetch = noRel.fetch;
  noRel.plansReply = () => ({ ok: true, status: 200,
    headers: new noRel.Headers({ 'X-Plan-Access': 'write', 'X-Plan-Release': 'read' }),
    json: () => Promise.resolve([{ ...PLAN, batchFresh: true }]) });
  noRel.fetch = (url, opt) => (opt?.method !== 'POST' || !/^api\/plans\//.test(url) ? origFetch(url, opt)
    : Promise.resolve({ ok: true, status: 200, text: () => Promise.resolve('OK') }));
  deliver(noRel, full());
  await settle(); await settle();
  $(noRel, '.saved-card .btn-primary').click();
  $(noRel, '#plan-file-step').click();
  await settle();
  $(noRel, '#plan-file-yes-2').click();
  assert.equal($(noRel, '#plan-file').disabled, false);
  assert.equal($(noRel, '#plan-file-queue').disabled, true);
  assert.match($(noRel, '#plan-file-queue').title, /permission to release/i);
  const why = $(noRel, '#plan-file-queue').getAttribute('aria-describedby');
  assert.match(noRel.document.getElementById(why).textContent, /permission to release/i);

  // A live journal must show elapsed time even on a page opened after dispatch.
  const issues = PLAN.batch.map((x) => issue(x.at, x.title));
  const running = await filePage({ ...PLAN, filing: { state: 'filing', reason: null, running: true, queue: true, queued: null, issues } });
  assert.equal($(running, '#plan-file').disabled, true);
  assert.equal($(running, '#plan-file-queue').disabled, true);
  assert.equal($(running, '.plan-file-pre .chip').textContent, 'Filing 1 of 3');
  tick(running, 62000);
  assert.match($(running, '.plan-file-pre').textContent, /Filing 1 of 3 · 1m 2s/);

  // Finished batches must replace the disabled controls with links to every issue and Queue.
  const filed = issues.map((x, i) => ({ ...x, state: 'filed', number: 201 + i, url: `https://github.com/o/r/issues/${201 + i}`, ready: true, attached: i === 0 ? null : true, mockup: i === 1 }));
  const done = await filePage({ ...PLAN, filing: { state: 'done', reason: null, running: false, queue: false, queued: null, issues: filed } });
  assert.equal($(done, '#plan-file-queue'), null);
  assert.equal($(done, '.plan-file-pre .chip').textContent, 'Filed');
  assert.equal($(done, '.plan-file-pre button'), null);
  const links = [...done.document.querySelectorAll('.plan-file-pre a')];
  assert.deepEqual(links.slice(0, -1).map((a) => a.href), filed.map((j) => j.url));
  assert.equal(links.at(-1).textContent, 'Open Queue →');
  const dest = new URL(links.at(-1).href).searchParams;
  assert.equal(dest.get('tab'), 'overview');
  assert.equal(dest.get('view'), 'board');
});

// Bug it catches (#3926, D6): after a queued filing releases, child badges stayed "Held" instead of "Queued" (tone ok),
// parent did not say "Held as the parent", benefit-held child showed "Queued", or the receipt omitted "queued"/held note.
test('Plan queued filing shows Queued on released children, Held as the parent on parent, and queued receipt naming benefit hold', async () => {
  const issues = PLAN.batch.map((x, i) => issue(x.at, x.title, {
    state: 'filed', number: 201 + i, url: `https://github.com/o/r/issues/${201 + i}`,
    ready: true, attached: i === 0 ? null : true, mockup: i === 1,
  }));
  const w = await filePage({ ...PLAN, filing: { state: 'done', reason: null, running: false, queue: true, queued: '2026-12-21T23:00:00Z', issues } });
  const badge = (at) => $(w, `.plan-file-issue[data-at="${at}"] [data-state="held"]`);
  assert.equal(badge(1).textContent, 'Held as the parent');
  assert.equal(badge(2).textContent, 'Queued');
  assert.ok(badge(2).classList.contains('chip-ok'), 'Queued badge has tone ok');
  assert.equal(badge(3).textContent, 'Held');
  assert.ok(badge(3).classList.contains('chip-warn'), 'Benefit-held issue stays Held with warn tone');

  const receipt = $(w, '.plan-file-receipt').textContent;
  assert.match(receipt, /1 queued; held for no live benefit: @3 \(#203\)/);
  assert.match($(w, '.plan-file-record[data-at="1"]').textContent, /held as the parent/);
  assert.match($(w, '.plan-file-record[data-at="2"]').textContent, /queued/);
  assert.match($(w, '.plan-file-record[data-at="3"]').textContent, /held for no live benefit/);
  assert.equal($(w, '#plan-file-queue'), null);
});

// Bug it catches (#4002): the Plan page did not show the draftRepair notice when a draft's issues block had quotes repaired.
test('Plan document view shows draftRepair notice only when present', async () => {
  const repaired = await page({ ...PLAN, batchFresh: true, draftRepair: '10 quote marks repaired' });
  const bar = $(repaired, '.plan-draft-repair');
  assert.ok(bar, 'repair summary bar renders when draftRepair is set');
  assert.match(bar.textContent, /Draft repaired/);
  assert.match(bar.textContent, /10 quote marks repaired/);

  const clean = await page({ ...PLAN, batchFresh: true });
  assert.equal($(clean, '.plan-draft-repair'), null, 'no repair bar renders when draftRepair is absent');
});

// Bug it catches (#3926, E1): Found issue and Checked · no issue omitted queue: true when resuming a stopped queued
// filing, so the confirmation claimed "All stay held." and the server skipped the release-right check and ruling log.
test('Plan recovery buttons keep queue: true on a stopped queued filing and disable without release right', async () => {
  const sha = 'a'.repeat(64);
  const issues = PLAN.batch.map((x) => issue(x.at, x.title));
  Object.assign(issues[0], { state: 'filed', number: 201, url: 'https://github.com/o/r/issues/201', ready: true });
  Object.assign(issues[1], { state: 'ambiguous' });
  const stopped = { ...PLAN, filing: { state: 'stopped', reason: 'timeout', running: false,
    repo: 'https://github.com/o/r', digest: sha, queue: true, queued: null, issues } };
  const w = await filePage(stopped);
  $(w, '#plan-absent').click();
  assert.doesNotMatch($(w, '.plan-confirm').textContent, /All stay held/);
  assert.match($(w, '.plan-confirm').textContent, /parent stays held; eligible children are released/i);
  $(w, '#plan-confirm').click();
  await settle();
  assert.deepEqual(w.planPosts, [
    { url: `api/plans/${ID}/file`, body: { repo: 'sample', rev: 3, journalSha: sha, at: 2, resolution: 'absent', queue: true } },
  ]);

  const w2 = await filePage(stopped);
  $(w2, '#plan-found').click();
  const input = $(w2, 'dialog.plan-confirm input');
  input.value = 'https://github.com/o/r/issues/202';
  $(w2, '#plan-check-link').click();
  assert.doesNotMatch($(w2, '.plan-confirm').textContent, /All stay held/);
  $(w2, '#plan-confirm').click();
  await settle();
  assert.deepEqual(w2.planPosts, [
    { url: `api/plans/${ID}/file`, body: { repo: 'sample', rev: 3, journalSha: sha, at: 2, resolution: 'found', url: 'https://github.com/o/r/issues/202', queue: true } },
  ]);

  const noRel = v2({ query: '?tab=plan' }), origFetch = noRel.fetch;
  noRel.plansReply = () => ({ ok: true, status: 200,
    headers: new noRel.Headers({ 'X-Plan-Access': 'write', 'X-Plan-Release': 'read' }),
    json: () => Promise.resolve([stopped]) });
  noRel.fetch = (url, opt) => (opt?.method !== 'POST' || !/^api\/plans\//.test(url) ? origFetch(url, opt)
    : Promise.resolve({ ok: true, status: 200, text: () => Promise.resolve('OK') }));
  deliver(noRel, full());
  await settle(); await settle();
  $(noRel, '.saved-card .btn-primary').click();
  $(noRel, '#plan-file-step').click();
  await settle();
  assert.equal($(noRel, '#plan-found').disabled, true);
  assert.equal($(noRel, '#plan-absent').disabled, true);
  assert.match($(noRel, '#plan-found').title, /permission to release/i);
  assert.match($(noRel, '#plan-absent').title, /permission to release/i);

  // Bug it catches (#3926, E5): Continue filing tooltip said "held issues" on a stopped queued filing.
  const noAmbig = { ...stopped, filing: { ...stopped.filing, issues: [issues[0], issue(2, 'Second'), issue(3, 'Third')] } };
  const wTip = await filePage(noAmbig);
  assert.equal($(wTip, '#plan-file').textContent, 'Continue filing');
  assert.doesNotMatch($(wTip, '#plan-file').title, /held issues/i);
  assert.match($(wTip, '#plan-file').title, /eligible children are released/i);
});

// Bug it catches (#4645 slice 4): filing showed no shared ACT_FEEDBACK count/rows on #plan-file and issue cards
// as plan.filing updated, and showed a fake count when the filing record had no batch count.
test('Filing shows ACT_FEEDBACK count and per-card rows as plan.filing updates, and unnumbered ring with no count', async () => {
  const issues = PLAN.batch.map((x) => issue(x.at, x.title));
  const running = { ...PLAN, batchFresh: true, filing: { state: 'filing', reason: null, running: true, issues } };
  const w = await filePage(running);
  const fileBtn = () => $(w, '#plan-file');
  assert.equal(fileBtn().getAttribute('aria-busy'), 'true');
  assert.ok(fileBtn().querySelector('.af-ring'), 'filing button shows ring');
  assert.equal(fileBtn().textContent, 'Filing', '0 filed yet shows Filing without fabricating a count');
  assert.ok($(w, '.plan-file-issue[data-at="1"] .af-state'), 'issue 1 shows af-state row');
  assert.ok($(w, '.plan-file-issue[data-at="1"]').classList.contains('af-card'), 'issue card carries af-card for .af-card.is-now/is-bad styles');
  // Bug it catches (E10): syncFilingFb ran after studioEl, so initial reload drew issue 1 as Waiting until a later poll.
  assert.ok($(w, '.plan-file-issue[data-at="1"]').classList.contains('is-now'), 'issue 1 is active on initial draw');
  assert.ok($(w, '.plan-file-issue[data-at="1"] .af-state .af-ring'), 'issue 1 shows ring on initial draw');
  assert.match($(w, '.plan-file-issue[data-at="1"] .af-state').textContent, /Filing/);
  assert.ok($(w, '.plan-file-issue[data-at="2"]').classList.contains('is-wait'), 'issue 2 waits on initial draw');
  assert.match($(w, '.plan-file-issue[data-at="2"] .af-state').textContent, /Waiting/);
  assert.ok($(w, '.plan-file-issue[data-at="3"]').classList.contains('is-wait'), 'issue 3 waits on initial draw');
  assert.match($(w, '.plan-file-issue[data-at="3"] .af-state').textContent, /Waiting/);
  // Return freshly parsed objects (not mutating issues[0] in place) to match real GET api/plans polling.
  const polledIssues = issues.map((x, i) => (i === 0 ? { ...x, state: 'filed', number: 201, url: 'https://github.com/o/r/issues/201', ready: true } : { ...x }));
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([{ ...running, filing: { ...running.filing, issues: polledIssues } }]) });
  advance(w, 2000);
  await settle();
  assert.equal(fileBtn().textContent, 'Filing 1 of 3', 'button updates real count from filing record');
  assert.ok(fileBtn().querySelector('.af-fill'), 'fill bar shows when real count > 0');
  assert.match($(w, '.plan-file-issue[data-at="1"] .af-state').textContent, /Filed/);
  assert.equal($(w, '.plan-file-issue[data-at="1"] .af-state a').href, 'https://github.com/o/r/issues/201');
  assert.match($(w, '.plan-file-issue[data-at="2"] .af-state').textContent, /Filing/, 'issue 2 advances to Filing on the same poll');
  assert.match($(w, '.plan-file-issue[data-at="3"] .af-state').textContent, /Waiting/);
  // Stopped filing marks filed, failed, and not-sent rows cleanly.
  const stoppedIssues = [polledIssues[0], { ...polledIssues[1], state: 'ambiguous' }, { ...polledIssues[2], state: 'pending' }];
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([{ ...running, filing: { state: 'stopped', reason: 'GitHub timeout', running: false, issues: stoppedIssues } }]) });
  advance(w, 2000);
  await settle();
  assert.match($(w, '.plan-file-issue[data-at="2"] .af-state').textContent, /Not filed/);
  assert.match($(w, '.plan-file-issue[data-at="3"] .af-state').textContent, /Not sent/);
  // Unnumbered ring when batch/filing supplies no count (refused batch).
  const noCount = { ...PLAN, batch: 'refused', batchFresh: false, filing: { state: 'filing', reason: null, running: true, issues: [] } };
  const wNo = await filePage(noCount);
  const res = wNo.PLAN_ACTIONS || wNo.window.PLAN_ACTIONS;
  assert.deepEqual(Array.from(res.filingItemsOf(noCount).items), []);
  res.syncFilingFb('sample', noCount, {}, () => {});
  const st = wNo.window.ACT_FEEDBACK.stateOf(res.fileFbKey('sample', noCount.id));
  assert.equal(st.phase, 'run');
  assert.equal(st.total, 0);
  assert.equal(wNo.window.ACT_FEEDBACK.rules.runningLabel(st, wNo.window.ACT_FEEDBACK.rules.countsOf([], st.itemStates, 0)), 'Filing');
});

// Bug it catches (#4645 E2): passing preflight that was not kept (plan changed during run) set taken: true and
// permanently disabled #plan-preflight so the owner could not rerun it.
test('Passing preflight that is not kept leaves #plan-preflight enabled to rerun', async () => {
  const plan = { ...PLAN, batchFresh: true };
  const w = await filePage(plan);
  w.fetch = ((orig) => (url, opt) => {
    if (opt?.method === 'POST' && url.endsWith('/preflight')) {
      w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([{ ...plan, planRev: plan.planRev + 1 }]) });
      return Promise.resolve({ ok: true, status: 200, text: () => Promise.resolve('Valid') });
    }
    return orig(url, opt);
  })(w.fetch);
  $(w, '#plan-preflight').click();
  await settle(); await settle();
  const preBtn = $(w, '#plan-preflight');
  assert.equal(preBtn.disabled, false, '#plan-preflight stays enabled to rerun when result was not kept');
  assert.match($(w, '#plan-bar').textContent, /not kept/i);
});

// Bug it catches (#4645 E3): starting a queued filing from #plan-file-queue attached progress and retry state
// to #plan-file instead of #plan-file-queue.
test('Queued filing from #plan-file-queue attaches progress and retry state to #plan-file-queue', async () => {
  const plan = { ...PLAN, batchFresh: true };
  const w = await filePage(plan);
  $(w, '#plan-preflight').click();
  await settle(); await settle();
  $(w, '#plan-file-yes-2').click();
  let finish;
  w.editReply = { status: 409, text: new Promise((resolve) => { finish = resolve; }) };
  $(w, '#plan-file-queue').click();
  $(w, '#plan-confirm').click();
  await settle();
  assert.equal($(w, '#plan-file-queue').getAttribute('aria-busy'), 'true', '#plan-file-queue shows progress');
  assert.equal($(w, '#plan-file').getAttribute('aria-busy'), null, '#plan-file does not steal queued filing progress');
  finish('queue refused');
  await settle(); await settle();
  assert.equal($(w, '#plan-file-queue').dataset.afRetry, '1', 'retry attaches to #plan-file-queue');
  assert.equal($(w, '#plan-file').dataset.afRetry, undefined, '#plan-file does not receive queued retry');
});

// Bug it catches (#4645 E5): sibling Plan action buttons lacked dataset.focus so redraws dropped inline feedback.
test('Draft and update buttons keep dataset.focus across redraws', async () => {
  const w = await page({ ...PLAN, batchFresh: true, issueNum: 99 });
  assert.equal($(w, '#plan-rv-draft').dataset.focus, `plan:sample:${PLAN.id}:draft`);
  assert.equal($(w, '#btn-update-issue').dataset.focus, `plan:sample:${PLAN.id}:update-issue`);
  assert.equal($(w, '#plan-revise-send').dataset.focus, `plan:sample:${PLAN.id}:draft:revise`);
});

// Bug it catches (#4645 E9): #plan-file-draft lacked dataset.focus so redraws dropped its progress and retry state.
test('Draft again on a refused batch keeps progress and retry on #plan-file-draft across redraws', async () => {
  const w = await filePage({ ...PLAN, batchFresh: true });
  w.editReply = { status: 409, text: 'conveyor: privacy: issue 2: the check flags a path in its title or body' };
  $(w, '#plan-preflight').click();
  await settle(); await settle();
  const draftAgain = $(w, '#plan-file-draft');
  assert.equal(draftAgain.dataset.focus, `plan:sample:${PLAN.id}:draft:file`);
  assert.equal($(w, '#plan-rv-draft'), null, 'step 4 omits #plan-rv-draft');
  let finish;
  w.editReply = { status: 409, text: new Promise((resolve) => { finish = resolve; }) };
  draftAgain.click();
  $(w, '#plan-confirm').click();
  await settle();
  assert.equal($(w, '#plan-file-draft').getAttribute('aria-busy'), 'true', '#plan-file-draft keeps progress across redraw');
  assert.match($(w, '#plan-file-draft').textContent, /Starting draft/);
  finish('draft refused');
  await settle(); await settle();
  assert.equal($(w, '#plan-file-draft').dataset.afRetry, '1', '#plan-file-draft keeps retry across redraw');
});

// Bug it catches (#4645 E13): finishSendFb() checked if (!ok) before checking the filing record, so a stopped
// filing with an ambiguous issue or a lost reply after filing.state === 'done' clobbered per-card outcomes or ok state.
test('Stopped ambiguous filing and lost-reply completed filing preserve filing record outcomes', async () => {
  const plan = { ...PLAN, batchFresh: true };
  const w = await filePage(plan);
  $(w, '#plan-preflight').click();
  await settle(); await settle();
  $(w, '#plan-file-yes-2').click();
  const stoppedJournal = {
    state: 'stopped',
    running: false,
    reason: 'Issue 2 was ambiguous.',
    repo: 'https://github.com/example/repo',
    digest: 'a'.repeat(64),
    issues: [
      issue(1, 'Plan stepper', { state: 'filed', number: 101, url: 'https://github.com/example/repo/issues/101', ready: true }),
      issue(2, 'Start button', { state: 'ambiguous' }),
      issue(3, 'Plan batch store', { state: 'pending' }),
    ],
  };
  let releaseFile;
  const origFetch = w.fetch;
  w.fetch = (url, opt) => {
    if (opt?.method === 'POST' && url.endsWith('/file')) {
      return new Promise((resolve) => { releaseFile = resolve; });
    }
    return origFetch(url, opt);
  };
  $(w, '#plan-file').click();
  $(w, '#plan-confirm').click();
  await settle();
  w.plansReply = () => ({ ok: true, status: 200, json: async () => [{ ...plan, filing: stoppedJournal }] });
  releaseFile({ ok: false, status: 409, text: async () => 'Issue 2 was ambiguous.' });
  await settle(); await settle();
  const stStopped = w.window.ACT_FEEDBACK.stateOf(`plan:sample:${plan.id}:file`);
  assert.equal(stStopped?.phase, 'bad');
  assert.equal(stStopped?.customOutcomes, true, 'stopped filing keeps customOutcomes from filing record');
  assert.match(stStopped?.itemStates.get('2')?.reason || '', /GitHub did not return an issue link/);
  assert.equal(stStopped?.itemStates.get('3')?.state, 'not-sent');

  // Lost reply after filing.state === 'done' must keep phase === 'ok' instead of overwriting with 'lost'.
  const doneJournal = {
    state: 'done',
    running: false,
    reason: '',
    repo: 'https://github.com/example/repo',
    digest: 'b'.repeat(64),
    issues: [
      issue(1, 'Plan stepper', { state: 'filed', number: 101, url: 'https://github.com/example/repo/issues/101', ready: true }),
      issue(2, 'Start button', { state: 'filed', number: 102, url: 'https://github.com/example/repo/issues/102', ready: true }),
      issue(3, 'Plan batch store', { state: 'filed', number: 103, url: 'https://github.com/example/repo/issues/103', ready: true }),
    ],
  };
  const wDone = await filePage(plan);
  $(wDone, '#plan-preflight').click();
  await settle(); await settle();
  $(wDone, '#plan-file-yes-2').click();
  let rejectFile;
  const origDoneFetch = wDone.fetch;
  wDone.fetch = (url, opt) => {
    if (opt?.method === 'POST' && url.endsWith('/file')) {
      return new Promise((_, reject) => { rejectFile = reject; });
    }
    return origDoneFetch(url, opt);
  };
  $(wDone, '#plan-file').click();
  $(wDone, '#plan-confirm').click();
  await settle();
  wDone.plansReply = () => ({ ok: true, status: 200, json: async () => [{ ...plan, filing: doneJournal }] });
  rejectFile(new Error('network reset'));
  await settle(); await settle();
  const stDone = wDone.window.ACT_FEEDBACK.stateOf(`plan:sample:${plan.id}:file`);
  assert.equal(stDone?.phase, 'ok', 'lost reply after filing.state === done stays ok');
});

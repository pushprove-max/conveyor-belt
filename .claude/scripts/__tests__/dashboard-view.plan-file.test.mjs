// SPDX-License-Identifier: Apache-2.0
// Plan's stage 5, File held issues (parts/plan-file.js, drawn by parts/plan-page.js): the preview shows the batch
// validator's own refusal from Preflight (POST api/plans/<id>/preflight) and arms File only once it passed, a yes to a
// visible change holds only for the wording it was given to, and a filing that stopped part way shows its journal and
// what to do next. Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { deliver, next, settle, advance, full, cases, $ } from './dashboard-view.helpers.mjs';
import { v2, key } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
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
// A plan record as `conveyor.sh plan list` gives it (lib/planrun.sh planlist()): stages 1 to 4 saved, so stage 5 is
// open; its batch (planbatch()) and no filing yet (planfiling()).
const PLAN = { id: ID, planRev: 3, cli: 'claude', model: 'claude-opus-5-5', effort: 'high', planusd: 5, state: 'done', run: 1,
  created: '2026-12-08T05:00:00Z', updated: '2026-12-08T05:01:00Z', reason: '', spent: 0.12,
  saved: { decision: true, filed: false, mockup: true, review: true }, mockups: [], batch: batch(WORDS), filing: null };
const issue = (at, title, more) => ({ at, title, state: 'unfiled', url: null, number: null, ready: false, attached: at === 1 ? null : false, ui: at === 2, mockup: false, ...more });
// The journal of a filing that stopped part way (commands/plan-file.sh pfstop()): @1 filed, @2's create asked with no
// link (ambiguous), @3 not filed.
const STOPPED = { state: 'stopped', reason: 'planissues ended with exit 124: gh: timed out', running: false, issues: [
  issue(1, 'Plan stepper', { state: 'filed', url: 'https://github.com/o/r/issues/100101', number: 100101 }),
  issue(2, 'Start button', { state: 'ambiguous' }), issue(3, 'Plan batch store')] };
// The journal a filing that ended well leaves on plan p (commands/plan-file.sh writes state done): each issue filed
// and held.
const filed = (p, base = 100100) => ({ state: 'done', reason: null, running: false, issues: p.batch.map((x) =>
  issue(x.at, x.title, { state: 'filed', url: `https://github.com/o/r/issues/${base + x.at}`, number: base + x.at, ready: true, attached: x.at === 1 ? null : true, mockup: x.ui })) });
// A mockup version's text with 5 lines that MOCKUPCTL counts (2, 3, 5, 6 and 7), and the bodies of a batch whose @2
// and @3 build lines 2-3 and 5-6 of it: line 7 is in no range.
const MOCK = '<!doctype html>\n<h1>Inbox</h1>\n<button type="button">Send <b>now</b></button>\n<p>Text</p>\n<a href="#">Help</a>\n<div role="tab">Feed</div>\n<summary>More</summary>';
// The engine's ranges of each such line (mockupRanges, planbatch()).
const RANGES = { 'M2-3': [[2, 3]], 'M5–6': [[5, 6]], M2: [[2, 2]], 'M3, M5-7': [[3, 3], [5, 7]] };
const ui = (r) => ({ ui: true, mockupLines: `Mockup lines: ${r}`, mockupRanges: RANGES[r] });
const mapped = (r2, r3) => [item(1, 'Plan stepper', B1), item(2, 'Inbox', `${B1}\n\nMockup lines: ${r2}`, ui(r2)),
  item(3, 'Help', `${B1}\n\nMockup lines: ${r3}`, ui(r3))];
// The page on Plan's stage 5 with plan as the list's newest. A POST to api/plans… is kept in w.planPosts; a preflight
// is answered with w.preflight ({status, text}), any other with 200. After a File (POST …/file), the plan list holds
// the plan as filed, as the host's does. A read of a mockup is answered once hold resolves.
async function page(plan, hold = Promise.resolve(), label) {
  const w = v2({ query: '?tab=plan' }), fetch = w.fetch;
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([plan]) });
  w.planPosts = [];
  w.preflight = { status: 200, text: `conveyor: plan ${ID} passes each check of its filing; nothing filed` };
  w.draftReply = (url) => {
    w.draftReads = (w.draftReads || 0) + 1;
    assert.equal(url, `api/plans/${ID}/draft?repo=sample`);
    const issues = batch(WORDS).map(({ title, body }) => ({ title, body }));
    issues[2].body += '\nDepends on: @2\n';
    return { rev: plan.planRev, markdown: '# Saved\n', issues, mockup: 'v1' };
  };
  w.fetch = (url, opt) => {
    // GET plan/mockup&source=1: a mockup version's source (PLAN_MOCKUP.readDoc), counted in w.mockupReads, its name
    // kept in w.mockupNames; without it, the page as the server cleans it, which has no control (bug: the map counted
    // the cleaned page's lines).
    if (!opt && /^plan\/mockup\?/.test(url)) {
      const source = /&source=1$/.test(url);
      w.mockupReads = (w.mockupReads || 0) + (source ? 1 : 0);
      if (source) (w.mockupNames = w.mockupNames || []).push(new URLSearchParams(url.split('?')[1]).get('name'));
      return hold.then(() => ({ ok: true, status: 200, headers: new w.Headers({ 'Content-Type': `text/${source ? 'plain' : 'html'}; charset=utf-8` }),
        text: () => Promise.resolve(source ? MOCK : '<p>Text</p>') }));
    }
    if (!opt || !/^api\/plans\//.test(url)) return fetch(url, opt);
    w.planPosts.push({ url, body: JSON.parse(opt.body) });
    const a = /\/preflight$/.test(url) ? w.preflight : /\/edit$/.test(url) ? w.editReply : w.fileReply || { status: 200, text: 'done' };
    if (/\/file$/.test(url) && a.status === 200) {
      const was = w.plansReply;
      w.plansReply = () => ({ ...was(), json: () => was().json().then((l) => l.map((p) => ({ ...p, filing: filed(p, w.fileBase) }))) });
    }
    return Promise.resolve({ ok: a.status === 200, status: a.status, text: () => Promise.resolve(a.text) });
  };
  deliver(w, full());
  await settle(); await settle();
  $(w, '.plan-resume-row .btn').click();
  $(w, label ? `[aria-label="Issues ${label}"]` : '#plan-stage-5').click();
  await settle();
  return w;
}
test('Issues 3 issues keeps the saved @2 out of the filed preview and its footer out of the editor', async () => {
  const items = batch(WORDS);
  items[2].body += '\nDepends on: #202\nPlan: plan abcd';
  const w = await page({ ...PLAN, batch: items, batchFresh: true }, undefined, '3 issues');
  for (const [key, label, text] of [['plan', 'Read plan Markdown', '# Saved\n'], ['source-3', 'Issue Markdown', B3 + '\nDepends on: @2\n']]) {
    const d = $(w, `[data-markdown="${key}"]`);
    assert.equal(d.querySelector('summary').textContent, label);
    d.querySelector('summary').click();
    assert.ok(d.open);
    assert.equal(d.querySelector('pre').textContent, text);
  }
  // Neither dismissal may leak the abandoned buffer into the next read.
  for (const action of ['close', 'cancel', 'close']) {
    const reads = w.draftReads;
    $(w, '#plan-edit').click();
    await settle();
    assert.equal(w.draftReads, reads + 1);
    const input = $(w, '#plan-edit-body-2');
    assert.equal(input.value, B3 + '\nDepends on: @2\n');
    input.value = 'local';
    input.dispatchEvent(new w.Event('input'));
    $(w, `#plan-${action}`).click();
    assert.equal($(w, '#plan-edit-body-2'), null);
  }
  assert.equal($(w, '[data-markdown="source-3"][open] pre').textContent, B3 + '\nDepends on: @2\n');
  assert.equal($(w, '[data-markdown="@3"] pre').textContent, items[2].body);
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
  await preflight(w, 409, 'The plan changed');
  assert.ok($(w, '#plan-file-preview').textContent.includes(hint));
});

test('Save draft keeps both edits on an uncovered control and shows the revision after correction', async () => {
  const w = await page({ ...PLAN, batchFresh: true });
  const set = (id, value) => {
    const input = $(w, `#plan-edit-${id}`);
    input.value = value;
    input.dispatchEvent(new w.Event('input'));
  };
  $(w, '#plan-edit').click();
  await settle();
  const bad = B2(WORDS).replace('M1-5', 'M1-2');
  set('plan', '# Changed');
  set('title-1', 'New title');
  set('body-1', bad);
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
  assert.equal($(w, '[data-markdown=plan] pre').textContent, '# Saved\n');
  assert.equal($(w, '[data-markdown=source-2] pre').textContent, B2(WORDS));
  set('body-1', B2(WORDS));
  w.editReply = { status: 200, text: 'Draft saved · rev 4' };
  $(w, '#plan-save-draft').click();
  await settle();
  assert.equal($(w, '#plan-edit-plan'), null);
  assert.match($(w, '#plan-bar').textContent, /Draft saved · rev 4/);
});

test('Issues No draft explains the empty preview without offering edits', async () => {
  const w = await page({ ...PLAN, batch: null }, undefined, 'No draft');
  assert.match($(w, '#plan-file-preview').textContent, /Open Review to draft the issues/);
  assert.equal($(w, '#plan-edit'), null);
});

test('Issues Held reads the filed numbers and frozen source without reopening the editor', async () => {
  const w = await page({ ...PLAN, batchFresh: true, frozen: true, filing: filed(PLAN) }, undefined, 'Held');
  assert.equal(chip(w, 3, 'created'), 'Created #100103');
  assert.equal(chip(w, 3, 'held'), 'Held');
  assert.equal($(w, '[data-markdown="plan"] pre').textContent, '# Saved\n');
  assert.equal($(w, '#plan-edit'), null);
});

async function preflight(w, status, text) {
  w.preflight = { status, text };
  $(w, '#plan-preflight').click();
  // The answer, then the plan list read again (parts/plan-page.js preflight()).
  for (let i = 0; i < 6; i++) await settle();
}
const chip = (w, at, k) => $(w, `.plan-file-issue[data-at="${at}"] [data-state="${k}"]`).textContent;
const fileOff = (w) => $(w, '#plan-file').disabled;
const why = (w) => $(w, '#plan-file').nextElementSibling.textContent;

// Bug it catches: a refusal of the host's batch validator (409 from `plan preflight`) not shown, shown as a pass, or
// with the Board's own words in place of the validator's line; or File armed on a batch the preflight refused.
test('Preflight shows the batch validator\'s own refusal, and File stays off until it passes', async () => {
  const w = await page(PLAN);
  assert.equal($(w, '.plan-file-issue[data-at="2"] pre.plan-file-body').textContent, B2(WORDS), 'the body is the exact Markdown, backticks kept');
  assert.ok(fileOff(w), 'File is off before a preflight');
  await preflight(w, 409, 'conveyor: issue 2 has no "## Cause" section');
  assert.deepEqual(w.planPosts, [{ url: `api/plans/${ID}/preflight`, body: { repo: 'sample' } }]);
  assert.match($(w, '.plan-file-refusal').textContent, /^First refusal from the batch validator:conveyor: issue 2 has no "## Cause" section/);
  assert.ok(fileOff(w), 'File is off after a refusal');
  assert.equal(why(w), 'The preflight refused the batch: fix it, then run Preflight again.');
  await preflight(w, 200, `conveyor: plan ${ID} passes each check of its filing; nothing filed`);
  assert.ok(!$(w, '.plan-file-refusal'), 'a pass takes the refusal away');
  assert.equal($(w, '#plan-preflight').textContent, '✓ Preflight passed');
  await preflight(w, 409, 'Missing `Clear filter` on @3');
  assert.equal(w.planPosts.length, 3, 'the passed button checks again');
  assert.equal($(w, '.plan-file-refusal code').textContent, 'Clear filter');
  assert.equal($(w, '#plan-preflight').textContent, 'Run preflight');
});

// Bug it catches: the host's answer kept on the rev the page showed when Preflight was clicked, though another session
// stored a change first, so the host checked a later rev: its refusal (of a review the change made stale) shown as the
// old rev's; or a refusal that comes back after another session's Accept made the review stale (with no new rev)
// shown in no part of the page (stage 5 stays open on the plan's batch, and shows it).
test('a preflight answer of a plan that changed while it ran is not kept on the rev shown', async () => {
  const w = await page(PLAN);
  // Another session stores a decision artifact: the host is at rev 4, the page still shows rev 3.
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([{ ...PLAN, planRev: 4 }]) });
  await preflight(w, 409, 'conveyor: plan 0123456789ab: the plan changed after review round 1: planRev 3 then, 4 now');
  assert.ok(!$(w, '.plan-file-refusal'), 'no refusal is shown under rev 3');
  assert.match($(w, '#plan-bar').textContent, /The plan changed from rev 3 to rev 4 while Preflight ran/);
  assert.equal(why(w), 'Run Preflight on rev 4 first.');
  // Another review can supersede a pass in flight without a revision bump.
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([{ ...PLAN, planRev: 4, round: { round: 2, state: 'running', key: { planRev: 4 }, seats: [] } }]) });
  await preflight(w, 200, 'passes');
  assert.equal(why(w), 'The plan or review changed. Run preflight again.');
  assert.equal($(w, '#plan-preflight').textContent, 'Run preflight');
  // `plan decide <id> <finding> accept` in another session: the review is stale, the rev is still 4.
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([{ ...PLAN, planRev: 4, saved: { ...PLAN.saved, review: false } }]) });
  await preflight(w, 409, 'conveyor: plan 0123456789ab: its last review is stale');
  assert.ok($(w, '#plan-file-preview'), 'stage 5 stays open on the plan\'s batch');
  assert.ok(!$(w, '.plan-file-refusal'), 'a stale refusal cannot replace the current result');
  assert.match($(w, '#plan-bar').textContent, /its last review is stale/);
});

// Bug it catches: with File armed, a refused preflight after another session's Accept made the review stale (no new
// rev) dropped File with no line of why, or no part of the page showed the validator's words.
test('a refused preflight that drops an armed File keeps the validator\'s line in view', async () => {
  const w = await page(PLAN);
  await preflight(w, 200, 'passes');
  $(w, '#plan-file-yes-2').click();
  $(w, '#plan-file').click();
  assert.ok($(w, '#plan-confirm'), 'File is armed');
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([{ ...PLAN, saved: { ...PLAN.saved, review: false } }]) });
  // The refusal an Accept leads to: the review gate's (prvgate(), the first check of `plan preflight`), not an issue check.
  const stale = `conveyor: plan ${ID} may not be filed: review round 1 is stale: the finding F1 was accepted: the plan must change and be reviewed again; review it again (plan review), or decline each P0 with a reason (plan decide)`;
  await preflight(w, 409, stale);
  assert.ok(!$(w, '#plan-confirm'), 'File is no longer armed');
  assert.match($(w, '#plan-bar').textContent, /File is no longer armed/);
  const shown = $(w, '#plan-bar').textContent;
  assert.ok(shown.includes(stale), 'the bar explains the discarded refusal');
});

// A refused batch needs a new draft on the revision shown, with a replacement warning.
test('a refused preflight offers Draft again, sent on its rev', async () => {
  const w = await page(PLAN);
  assert.ok(!$(w, '#plan-file-draft'), 'no draft before a refusal');
  await preflight(w, 409, 'conveyor: issue 2: the wording of its Done when names no check');
  $(w, '#plan-file-draft').click();
  assert.match($(w, '#plan-bar .plan-bar-what').textContent, /saved picks, no mockup and chat.*replaces the existing draft/);
  const posts = w.planPosts.length;
  $(w, '#plan-confirm').click();
  await settle(); await settle(); await settle();
  assert.deepEqual(w.planPosts.slice(posts), [{ url: `api/plans/${ID}/draft`, body: { repo: 'sample', rev: 3 } }]);
});

// Bug it catches: a yes to a visible change kept by issue alone, so new wording of `## What customers or staff will
// see` stored after it was filed under the old yes; a redraw (the yes) that closes the open Markdown body and scrolls
// the preview back to its top; /file not arming File; or File, once on, not sent to the filing route, or left on
// once the batch is filed.
test('a change of the visible wording cancels its yes, and File stays off until it is approved again', async () => {
  const w = await page(PLAN);
  await preflight(w, 200, 'passes');
  assert.equal(chip(w, 2, 'visible'), 'Visible change needs your yes');
  assert.ok(fileOff(w));
  assert.equal(why(w), 'Approve the visible change of @2 first.');
  const yes = $(w, '#plan-file-yes-2');
  assert.equal(yes.textContent, 'Approve wording');
  assert.ok(yes.closest('.plan-file-visible').textContent.includes(WORDS));
  $(w, '.plan-file-issue[data-at="2"] details.plan-file-md').open = true;
  $(w, '#plan-file-preview').scrollTop = 40;
  $(w, '#plan-file-yes-2').click();
  assert.equal(chip(w, 2, 'visible'), 'Visible wording approved');
  assert.ok($(w, '.plan-file-issue[data-at="2"] details.plan-file-md').open, 'the redraw keeps @2\'s Markdown open');
  assert.equal($(w, '#plan-file-preview').scrollTop, 40, 'the redraw keeps the preview\'s scroll');
  assert.ok(!fileOff(w), 'File is on once the preflight passed and the wording is approved');
  // The planner stores new wording: the batch changes, and so the plan's planRev (`plan artifact`).
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([{ ...PLAN, planRev: 4, batch: batch('A Start button and a Stop button show.') }]) });
  w.clock += 60000;
  next(w, full());
  await settle(); await settle();
  assert.equal(chip(w, 2, 'visible'), 'Wording changed: approve it again');
  assert.equal($(w, '#plan-file-yes-2').textContent, 'Approve wording');
  await preflight(w, 200, 'passes');
  assert.ok(fileOff(w), 'the yes to the old wording does not arm File');
  assert.equal(why(w), 'Approve the visible change of @2 first.');
  $(w, '#plan-file-yes-2').click();
  assert.ok(!fileOff(w), 'a yes to the new wording turns File on');
  // The chat's /file, with the gate passed, arms the same File as the button; Cancel sends nothing.
  const posts = w.planPosts.length, f = $(w, '#plan-chat-input'), armed = () => $(w, '#plan-bar .plan-bar-what').textContent;
  f.value = '/file'; f.dispatchEvent(new w.Event('input', { bubbles: true }));
  key(w, 'Enter', f);
  await settle(); await settle();
  assert.equal(armed(), `File the held issues of plan ${ID}`, '/file arms File');
  $(w, '#plan-cancel').click();
  await settle();
  for (const action of ['close', 'cancel']) {
    const file = $(w, '#plan-file');
    assert.equal(file.textContent, 'File 3 held issues');
    file.click();
    assert.equal(armed(), `File the held issues of plan ${ID}`, 'the button arms the same File');
    assert.match($(w, 'dialog.plan-confirm').textContent, /File 3 held issues.*rev 4.*sample.*One parent and 2 children.*All stay held/);
    $(w, '#plan-' + action).click();
    assert.ok(!$(w, '#plan-confirm'));
    assert.equal(w.planPosts.length, posts, action + ' sent nothing');
  }
  $(w, '#plan-file').click();
  const confirm = $(w, '#plan-confirm');
  assert.equal(confirm.textContent, 'Confirm action');
  // An idle list used to wait 30 seconds for the journal while File was still posting.
  const fetch = w.fetch;
  let finish;
  w.fetch = (url, opt) => url.endsWith('/file') ? new Promise((resolve) => {
    const reply = fetch(url, opt);
    finish = () => resolve(reply);
  }) : fetch(url, opt);
  confirm.click();
  confirm.click();
  await settle();
  assert.equal(typeof finish, 'function', 'File is pending');
  advance(w, 5000);
  await settle(); await settle();
  assert.equal($(w, '.plan-file-record')?.textContent.includes('filed'), true, 'journal read before File answers');
  finish();
  await settle(); await settle(); await settle();
  // Review F3 of #3216: File named no rev, so a batch another session drafted again after this Confirm was filed.
  assert.deepEqual(w.planPosts.slice(posts), [{ url: `api/plans/${ID}/file`, body: { repo: 'sample', rev: 4 } }], 'Confirm sends File, on the rev confirmed, to the filing route');
  // The plan list read again holds the filed journal: File is off.
  assert.ok(fileOff(w), 'File is off once the batch is filed');
  assert.equal(why(w), 'The batch is filed.');
  assert.deepEqual(Array.from(w.document.querySelectorAll('.plan-file-record'), (row) => row.textContent),
    [1, 2, 3].map((n) => `@${n} filed https://github.com/o/r/issues/${100100 + n} · held${n === 1 ? '' : ' · attached to @1'}${n === 2 ? ' · mockup registered' : ''}`));
});

// Bug it catches: a filing that stopped part way shown as not filed (so filed again from @1), with no record of which
// issue may be on GitHub, or with no way on (`plan file --found` or `--not-filed`); or File left on while @2 is
// ambiguous, which the host refuses; or @1, filed but not yet held by the filing (ready false: a --found issue has no
// hold yet), shown as held.
test('a filing that stopped part way shows each issue\'s record and what to do next', async () => {
  const w = await page({ ...PLAN, filing: STOPPED });
  const recs = Array.from(w.document.querySelectorAll('.plan-file-record'), (r) => [r.dataset.at, r.textContent]);
  assert.deepEqual(recs, [['1', '@1 filed https://github.com/o/r/issues/100101 · hold not confirmed yet'], ['2', '@2 ambiguous: may be on GitHub'], ['3', '@3 not filed']]);
  const steps = $(w, '.plan-file-receipt').textContent;
  assert.match(steps, /The filing stopped: planissues ended with exit 124: gh: timed out/);
  assert.match(steps, /@2, "Start button", may be on GitHub/);
  const code = Array.from(w.document.querySelectorAll('.plan-file-step code'), (c) => c.textContent);
  assert.deepEqual(code, [`conveyor.sh plan file ${ID} --found <its link>`, `conveyor.sh plan file ${ID} --not-filed`], 'each way on is a code span, with no backticks');
  assert.deepEqual([chip(w, 1, 'created'), chip(w, 1, 'held'), chip(w, 2, 'created'), chip(w, 2, 'mockup'), chip(w, 3, 'benefit')],
    ['Created #100101', 'Hold not confirmed yet', 'Created? Look on GitHub', 'Mockup to register', 'Benefit hold: no live benefit']);
  assert.ok(fileOff(w) && $(w, '#plan-preflight').disabled, 'neither File nor Preflight runs while @2 is ambiguous');
  assert.equal(why(w), 'The filing stopped: say what GitHub holds for @2 first, as below.');
});

// Bug it catches: a stored batch that a filing does not take shown as no batch, with Preflight off, so the batch
// validator's refusal could not be seen.
test('a stored batch the filing refuses keeps Preflight on, and shows the validator\'s refusal', async () => {
  const w = await page({ ...PLAN, batch: 'refused' });
  // Issue 3237 (B13). Bug it catches: the stage button counted a refused batch, whose count is not known, as 0 issues.
  assert.match($(w, '#plan-stage-5').textContent, /Batch refused/, 'the File stage button says the batch is refused');
  assert.ok(!/\d issues/.test($(w, '#plan-stage-5').textContent), `the File stage button gives no count: ${$(w, '#plan-stage-5').textContent}`);
  assert.ok(!$(w, '#plan-preflight').disabled, 'Preflight runs on a refused batch');
  assert.match($(w, '#plan-file-preview').textContent, /Run preflight to see the batch validator's refusal/);
  await preflight(w, 409, `conveyor: the decision batch of plan ${ID} is not one JSON object`);
  assert.match($(w, '.plan-file-refusal').textContent, /is not one JSON object/);
  assert.ok(fileOff(w));
});

// Bug it catches: a journal still in state filing after its command died shown as a filing that runs now, with File off
// and no way on.
test('a filing whose command ended shows what to do next, and File goes on with it', async () => {
  const w = await page({ ...PLAN, filing: { state: 'filing', reason: null, running: false, issues: [
    issue(1, 'Plan stepper', { state: 'filed', url: 'https://github.com/o/r/issues/100101', number: 100101 }),
    issue(2, 'Start button', { state: 'pending' }), issue(3, 'Plan batch store', { state: 'pending' })] } });
  assert.match($(w, '.plan-file-receipt').textContent, /The filing command ended before the filing did\./);
  assert.ok(!fileOff(w), 'File goes on with the filing');
  assert.equal($(w, '#plan-file').textContent, 'Continue filing');
  // The confirmation used to count the filed parent again when resuming.
  $(w, '#plan-file').click();
  assert.equal($(w, '#plan-confirm-title').textContent, 'Continue filing');
  assert.match($(w, 'dialog.plan-confirm').textContent, /2 of 3 issues left to file\. All stay held/);
});

test('a wrong link leaves the frozen issue visible and a stale absence cannot settle the next create', async () => {
  const filing = { ...STOPPED, repo: 'https://github.com/o/r', digest: 'a'.repeat(64) };
  const plan = { ...PLAN, saved: { ...PLAN.saved, review: false }, batchFresh: false, filing };
  const w = await page(plan);
  const found = $(w, '#plan-found');
  assert.equal(found.textContent, 'Found issue');
  found.click();
  const input = $(w, 'dialog input[type=url]'), check = $(w, '#plan-check-link');
  assert.equal(check.textContent, 'Check link');
  input.value = 'https://github.com/o/other/issues/202';
  check.click();
  assert.ok(!$(w, '#plan-confirm'));
  input.value = filing.repo + '/issues/299';
  check.click();
  assert.match($(w, 'dialog.plan-confirm').textContent, /#299 for @2/);
  assert.equal(w.planPosts.length, 0);
  w.fileReply = { status: 409, text: '#299 is not @2' };
  $(w, '#plan-confirm').click();
  await settle(); await settle(); await settle();
  assert.deepEqual(w.planPosts.map((p) => p.body), [{ repo: 'sample', rev: 3, journalSha: filing.digest, at: 2, resolution: 'found', url: input.value }]);
  assert.equal($(w, '.plan-file-receipt pre').textContent, B2(WORDS));
  assert.match($(w, '.plan-file-receipt').textContent, /github.com\/o\/r.*Start button/);
  const absent = $(w, '#plan-absent');
  assert.equal(absent.textContent, 'Checked · no issue');
  absent.click();
  assert.match($(w, 'dialog.plan-confirm').textContent, /found no @2/);
  const later = { ...filing, digest: 'b'.repeat(64), issues: [...filed(plan).issues.slice(0, 2), issue(3, 'Plan batch store', { state: 'ambiguous' })] };
  w.plansReply = () => ({ ok: true, status: 200, json: async () => [{ ...plan, filing: later }] });
  $(w, '#plan-confirm').click();
  await settle(); await settle();
  assert.equal(w.planPosts.length, 1);
  assert.equal($(w, '.plan-file-receipt pre').textContent, B3);
  w.fileReply = null;
  $(w, '#plan-absent').click();
  $(w, '#plan-confirm').click();
  await settle(); await settle(); await settle();
  assert.deepEqual(w.planPosts[1].body, { repo: 'sample', rev: 3, journalSha: later.digest, at: 3, resolution: 'absent' });
  assert.equal(why(w), 'The batch is filed.');
});

test('Continue filing sends once after Close and Cancel and links each receipt to its held issue', async () => {
  const parent = filed(PLAN, 200).issues[0];
  const w = await page({ ...PLAN, filing: { ...STOPPED, issues: [parent, issue(2, 'Start button'), STOPPED.issues[2]] } });
  w.fileBase = 200;
  for (const action of ['close', 'cancel', 'confirm']) {
    const button = $(w, '#plan-file');
    assert.equal(button.textContent, 'Continue filing');
    button.click();
    assert.equal(w.planPosts.length, 0);
    $(w, '#plan-' + action).click();
    await settle(); await settle(); await settle();
  }
  assert.deepEqual(w.planPosts, [{ url: `api/plans/${ID}/file`, body: { repo: 'sample', rev: 3 } }]);
  // t_planfile checks the GitHub creates for this --rev request. The page only sees the returned receipts.
  const seen = [];
  for (const link of w.document.querySelectorAll('.plan-file-issue a.btn')) {
    link.addEventListener('click', (e) => { e.preventDefault(); seen.push([link.textContent, link.href]); });
    link.click();
  }
  assert.deepEqual(seen, [201, 202, 203].map((n) => [`View #${n}`, `https://github.com/o/r/issues/${n}`]));
  assert.equal(chip(w, 2, 'attached'), 'Attached to @1');
});

test('Issues opens Review, chat and each saved pick without keeping a superseded choice', async () => {
  const options = [{ id: 'A', name: 'Tabs' }, { id: 'B', name: 'Stack' }];
  let plan = { ...PLAN, batchFresh: true, batch: batch('The `Start` button shows.'),
    decisions: [{ id: 'D1', title: 'Store', chosen: 'A', options }, { id: 'D2', title: 'Layout', chosen: 'B', options }] };
  const w = await page(plan);
  const box = $(w, '#plan-file-preview');
  assert.ok(box.compareDocumentPosition($(w, '#plan-chat-log')) & w.Node.DOCUMENT_POSITION_FOLLOWING);
  assert.ok($(w, '#plan-chat-log').compareDocumentPosition($(w, '#plan-next')) & w.Node.DOCUMENT_POSITION_FOLLOWING);
  const v = $(w, '.plan-file-issue[data-at="2"] .plan-file-visible');
  assert.deepEqual(Array.from(v.querySelectorAll('code'), (c) => c.textContent), ['Start'], 'the wording\'s `Start` is a code span');
  assert.ok(!v.textContent.includes('`'), 'no backtick shows in the approval panel');
  $(w, '#plan-file-review').click();
  assert.match($(w, '.plan-review').textContent, /Current draft · 3 issues/);
  $(w, '#plan-rv-read').click();
  await preflight(w, 409, 'Missing control');
  assert.ok($(w, '.plan-file-refusal').compareDocumentPosition($(w, '.plan-file-issue')) & w.Node.DOCUMENT_POSITION_FOLLOWING);
  $(w, '#plan-file-fix').click();
  assert.equal(w.document.activeElement, $(w, '#plan-chat-input'));
  $(w, '#plan-chat-toggle').click();
  for (const [id, choice] of [['D1', 'A'], ['D2', 'B'], ['D2', 'A']]) {
    if (id === 'D2' && choice === 'A') {
      plan = { ...plan, planRev: 4, batch: batch('Stack changed to tabs.'),
        decisions: [plan.decisions[0], { ...plan.decisions[1], chosen: choice }] };
      w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([plan]) });
      await preflight(w, 200, 'passes');
    }
    assert.equal($(w, '[data-markdown="@2"] pre').textContent, plan.batch[1].body);
    const pick = $(w, '#plan-file-dec-' + id);
    assert.equal(pick.textContent, id + ' · ' + choice);
    pick.click();
    assert.equal($(w, '#plan-dec-' + id.slice(1)).getAttribute('aria-current'), 'step');
    assert.equal($(w, '#plan-opt-' + choice).getAttribute('aria-pressed'), 'true');
    $(w, '#plan-stage-5').click();
  }
});

// The Mockup control map card's rows, a row a control line of the newest mockup: its text and its chips.
const ctlRows = (w) => Array.from(w.document.querySelectorAll('.plan-file-controls .plan-file-ctl'), (r) =>
  [r.firstChild.textContent, Array.from(r.querySelectorAll('.chip'), (c) => c.textContent).join(' ')]);
const MAPPED = { ...PLAN, mockups: [{ name: 'v1', sha256: 'a'.repeat(64) }], batch: mapped('M2-3', 'M5–6'),
  decisions: [{ id: 'D-01', title: 'Store', options: [{ id: 'A', name: 'Tabs' }, { id: 'B', name: 'Stack' }] }] };

// Bug it catches: stage 5 with no Mockup control map, the map before the decisions card, a control line missed or
// mapped to the wrong issue, or a line in no issue's range shown with no "No issue" chip; or the lines counted in the
// page the server cleans (which here has none) rather than in the mockup's source.
test('the Mockup control map follows the decisions card, a row a control line with the @k whose range holds it', async () => {
  const w = await page(MAPPED);
  const card = $(w, '.plan-file-controls');
  assert.equal(card.previousElementSibling, $(w, '.plan-file-decisions'), 'the map is right under the decisions card');
  assert.equal(card.querySelector('.why-label').textContent, 'Mockup control map (verified MOCKUPCTL)');
  assert.deepEqual(ctlRows(w), [['M2 h1 "Inbox"', '@2'], ['M3 button "Send now"', '@2'], ['M5 a "Help"', '@3'],
    ['M6 div "Feed"', '@3'], ['M7 summary "More"', 'No issue']]);
  assert.ok(card.querySelector('[data-line="7"] .chip').className.includes('warn'), 'No issue is a warn chip');
});

// Bug it catches: the map or the decisions kept from the first draw when the plan list gives a batch of another
// revision and another choice (the timer's or Preflight's read of the list): the rows and the choice must be the new ones.
test('after the plan list changes the batch and a decision, the next draw shows the new rows and the new choice', async () => {
  const w = await page(MAPPED);
  assert.equal($(w, '.plan-file-dec').textContent, 'D-01 · openStore');
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([{ ...MAPPED, planRev: 4, batch: mapped('M2', 'M3, M5-7'),
    decisions: [{ ...MAPPED.decisions[0], chosen: 'B' }] }]) });
  await preflight(w, 200, 'passes');  // its answer reads the plan list again and draws the page
  assert.deepEqual(ctlRows(w), [['M2 h1 "Inbox"', '@2'], ['M3 button "Send now"', '@3'], ['M5 a "Help"', '@3'],
    ['M6 div "Feed"', '@3'], ['M7 summary "More"', '@3']]);
  assert.equal($(w, '.plan-file-dec').textContent, 'D-01 · BStore');
  assert.equal(w.mockupReads, 1, 'the same mockup version is read once');
});

// Bug it catches: a map with no word while its mockup is still read (or rows of no mockup), and no redraw once it is read.
test('the Mockup control map says "Reading the mockup" until the read ends, then draws its rows', async () => {
  let done;
  const w = await page(MAPPED, new Promise((r) => { done = r; }));
  assert.equal($(w, '.plan-file-controls .board-from').textContent, 'Reading the mockup');
  assert.equal(ctlRows(w).length, 0, 'no row before the mockup is read');
  done();
  for (let i = 0; i < 4; i++) await settle();
  assert.equal($(w, '.plan-file-controls .board-from'), null, 'the line goes once the mockup is read');
  assert.equal(ctlRows(w).length, 5);
});

// Bug it catches: the map read the newest mockup (v2, saved after the batch) in place of the v1 the batch names and
// the filing checks, so its rows and chips were of a mockup the filing never reads.
test('the Mockup control map reads the mockup the batch names, not a newer one', async () => {
  const w = await page({ ...MAPPED, mockups: [...MAPPED.mockups, { name: 'v2', sha256: 'b'.repeat(64) }] });
  assert.deepEqual(w.mockupNames, ['v1']);
  assert.equal(ctlRows(w).length, 5);
});

// Bug it catches: a plan with no mockup shown as one still read, or with rows.
test('the Mockup control map of a plan with no mockup says so and has no row', async () => {
  const w = await page(PLAN);
  assert.equal($(w, '.plan-file-controls .board-from').textContent, 'The plan has no mockup.');
  assert.equal(ctlRows(w).length, 0);
});

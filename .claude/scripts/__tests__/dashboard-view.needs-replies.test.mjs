// SPDX-License-Identifier: Apache-2.0
// Needs you (panels/needs.js) on Control Tower v2's page: what a reply of the build machine does to the drafts kept
// through a reload, and the walk-through of issues from others when the snapshot or Show changes under it. Each case
// names the bug it catches. Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { settle, deliver, next, full, cases } from './dashboard-view.helpers.mjs';
import { v2, $, shown, showAt, two } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const body = (w) => shown(w, 'needs');
// The drafts this tab keeps through a reload (parts/app-text.js keep(), kind 'draft').
const drafts = (w) => Object.keys((JSON.parse(w.sessionStorage.getItem('conveyor-board-kept') || '{}').items) || {}).filter((k) => k.startsWith('draft\n'));
const decision = (w) => body(w).querySelector('[data-group="decisions"] li');
const type = (w, f, text) => { f.value = text; f.dispatchEvent(new w.Event('input', { bubbles: true })); };
const flush = async () => { for (let i = 0; i < 5; i += 1) await settle(); };

// Bug it catches: every 5xx forgot the draft, so after a time-out that may have recorded nothing ("the answer may not
// be recorded") a reload lost the answer the owner typed.
test('Answer: a 500 that may not have recorded the answer keeps its draft', async () => {
  const w = v2({ open: ['needs'] });
  deliver(w, full());
  type(w, decision(w).querySelector('input.field'), 'Ship on Monday');
  w.replies = { answer: { ok: false, status: 500, text: () => Promise.resolve('decision.sh did not finish in 15 s; the answer may not be recorded') } };
  decision(w).querySelector('button.btn-primary').click();
  await flush();
  assert.equal(decision(w).querySelector('.answer-note').textContent, 'decision.sh did not finish in 15 s; the answer may not be recorded');
  assert.equal(drafts(w).length, 1, 'the typed answer is still kept as a draft');
});

// Bug it catches: Approve and Decline forgot their drafts only on a 2xx, so a decline the host did before its ruling
// log write failed (500 "...; ruling NOT logged") came back in the field after a reload, and the note said "Not done".
test('Decline: a 500 after the host declined forgets its drafts', async () => {
  const w = v2({ open: ['needs'] });
  deliver(w, full());
  const row = () => body(w).querySelector('li[data-key="waiting:c1-12"]');
  type(w, row().querySelector('input[aria-label="Why not, for #12"]'), 'Not this week');
  assert.equal(drafts(w).length, 1, 'the typed reason is kept as a draft');
  w.replies = { control: { ok: false, status: 500, text: () => Promise.resolve('declined #12; ruling NOT logged') } };
  row().querySelector('[data-act="decline"]').click();
  row().querySelector('[data-act="decline"]').click();
  await flush();
  assert.deepEqual(drafts(w), [], 'no draft is kept for a decline the host did');
  assert.equal(row().querySelector('.yes > .answer-note').textContent, 'declined #12; ruling NOT logged');
});

// One issue from outside on sample, held by holds.
const opened = (holds) => { const d = two(); d.panels.needs.data.cards.opened = [{ repo: 'sample', issue: 50, title: 'From outside', by: { role: 'outside', login: 'someone' }, holds }]; return d; };

// Bug it catches: an issue the newest snapshot no longer listed got the labels it had when the walk began (none), so
// the note said "Queued #50." though a label put on since could still hold it.
test('Walk-through: Queue #N of an issue the snapshot no longer lists does not say it is queued', async () => {
  const w = v2({ open: ['needs'] });
  deliver(w, opened([]));
  body(w).querySelector('[data-act="walk-read"]').click();
  const gone = two();
  gone.panels.needs.data.cards.opened = [];
  next(w, gone);
  body(w).querySelector('[data-act="walk-queue"]').click();
  await flush();
  assert.equal(body(w).querySelector('[data-group="opened"] .answer-note').textContent,
    'Released #50 from your hold. Needs you no longer lists it, so the Board cannot tell if a label keeps it out of the queue.');
});

// Bug it catches: Back and Forward changed Show without setProject(), so a walk-through of sample came back after
// Back to widgetshop and Forward to sample, while the Action Dock was closed.
test('Walk-through: a change of Show by Back and Forward ends it', () => {
  const w = v2({ open: ['needs'] }), dock = () => $(w, '#pill-needs');
  deliver(w, opened([]));
  showAt(w, 'sample');
  body(w).querySelector('[data-act="walk-read"]').click();
  assert.ok(body(w).querySelector('[data-act="walk-queue"]'), 'the walk-through shows its issue');
  shown(w, 'rules');
  dock().click();
  assert.equal(dock().getAttribute('aria-expanded'), 'false', 'the Action Dock is closed, so Needs you is not drawn');
  // A history move: the address changes with no setProject(), then the page hears popstate.
  const move = (repo) => {
    const u = new URL(w.location.href);
    u.searchParams.set('project', repo); u.searchParams.set('repo', repo);
    w.history.pushState(null, '', u.href);
    w.dispatchEvent(new w.PopStateEvent('popstate'));
  };
  move('widgetshop');
  move('sample');
  dock().click();
  assert.equal(body(w).querySelector('[data-act="walk-queue"]'), null, 'the walk-through ended');
});

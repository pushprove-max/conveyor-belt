// SPDX-License-Identifier: Apache-2.0
// Lazy /diff loading and rendering in Card Inspector's Diff tab (parts/belt-inspect.js) and Needs you's Inspect diff
// fold (panels/needs.js), reusing app-format.js's unifiedDiff().
import assert from 'node:assert/strict';
import { cases, deliver, next, full, settle, iso, T0, P } from './dashboard-view.helpers.mjs';
import { v2, shown, inspectSteps, $ } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);

const PATCH = [
  'diff --git a/src/app.js b/src/app.js',
  '--- a/src/app.js',
  '+++ b/src/app.js',
  '@@ -1,2 +1,3 @@',
  ' const a = 1;',
  '-const b = 2;',
  '+const b = 3;',
  '+const c = 4;',
].join('\n');

const diffOk = (overrides = {}) => ({
  ok: true,
  status: 200,
  json: () => Promise.resolve({
    card: 'c-diff',
    source: 'worktree',
    files: [{ path: 'src/app.js', added: 2, removed: 1 }],
    diff: PATCH,
    truncated: false,
    totalBytes: PATCH.length,
    ...overrides,
  }),
});

// Bug it catches: opening Card Inspector eagerly fetched /diff, SSE ticks refetched /diff, reopening Diff tab after
// the card's patch changed kept serving the stale first patch, or Diff tab skipped unifiedDiff(), source badge,
// file-change summary, or truncation notice.
test('Card Inspector Diff tab: lazy fetches on each open, renders summary, badge, truncation, and unifiedDiff, and skips SSE refetch', async () => {
  const w = v2({ query: '?tab=overview', open: ['belt'] }), d = full(), c = d.panels.belt.data.cards[0];
  let reply = diffOk({ source: 'worktree', truncated: true, totalBytes: 327680 });
  w.diffReply = () => reply;
  deliver(w, d);
  inspectSteps(w, shown(w, 'belt').querySelector(`li[data-key*="${c.card}"]`));
  assert.deepEqual(w.diffAsks || [], [], 'opening Steps & Timeline must not fetch /diff');

  $(w, '#card-inspect .insp-tabs [data-tab="diff"]').click();
  await settle();
  await settle();
  assert.deepEqual(w.diffAsks, [`diff?repo=${encodeURIComponent(c.repo)}&card=${encodeURIComponent(c.card)}`]);

  const view = $(w, '#card-inspect .insp-body .diff-view');
  assert.ok(view, 'Diff tab renders .diff-view');
  assert.match(view.querySelector('.diff-summary').textContent, /Live worktree/);
  assert.match(view.querySelector('.diff-stat').textContent, /1 file.*\+2.*-1/);
  assert.match(view.querySelector('.diff-truncated').textContent, /truncated.*320 KiB/i);
  assert.ok(view.querySelector('.diff-files .diff-file-path').textContent.includes('src/app.js'));
  assert.ok(view.querySelector('.diff-pane .diff-pane-head button'), 'unifiedDiff Copy diff button is rendered');
  assert.equal(view.querySelector('.diff-pane .d-add').textContent, '+const b = 3;');
  assert.equal(view.querySelector('.diff-pane .d-del').textContent, '-const b = 2;');
  assert.equal(view.querySelector('.diff-pane .d-hunk').textContent, '@@ -1,2 +1,3 @@');

  // Volatile SSE tick must not refetch or clear the open Diff tab.
  const d2 = full();
  d2.panels.belt.data.cards[0].usd = 9.99;
  next(w, d2);
  await settle();
  assert.equal(w.diffAsks.length, 1, 'SSE refresh must not refetch /diff');

  // Closing and reopening the Inspector fetches the latest patch instead of showing a stale cached copy.
  $(w, '#card-inspect [data-close-overlay]').click();
  const pending = Promise.withResolvers();
  reply = pending.promise;
  shown(w, 'belt').querySelector(`li[data-key*="${c.card}"] [data-act="inspect"]`).click();
  await settle();
  await settle();
  assert.equal(w.diffAsks.length, 2, 'reopening the Diff tab fetches /diff again');
  // A landing during a worktree read used to join that read and keep its old patch.
  const landed = full();
  landed.panels.belt.data.cards[0].landed = true;
  reply = diffOk({ source: 'landed', truncated: false, diff: PATCH.replace('+const b = 3;', '+const b = 9;') });
  next(w, landed);
  await settle();
  assert.equal(w.diffAsks.length, 3, 'landing requests a fresh patch while the old read is pending');
  pending.resolve(diffOk({ source: 'worktree', truncated: true }));
  await settle();
  assert.match($(w, '#card-inspect .diff-summary').textContent, /Landed commit/);
  assert.equal($(w, '#card-inspect .diff-truncated'), null, 'updated diff clears truncation notice');
  assert.equal($(w, '#card-inspect .diff-pane .d-add').textContent, '+const b = 9;');
});

// Bug it catches: Diff tab failed to show Kept patch / Landed commit badges, failed to handle source=none, or did not
// retry after a failed fetch or malformed payload.
test('Card Inspector Diff tab: handles source badges, none, malformed payload, and retry after error', async () => {
  const w = v2({ query: '?tab=overview', open: ['belt'] }), d = full(), c = d.panels.belt.data.cards[0];
  let reply = { ok: false, status: 500, text: () => Promise.resolve('boom') };
  w.diffReply = () => reply;
  deliver(w, d);
  inspectSteps(w, shown(w, 'belt').querySelector(`li[data-key*="${c.card}"]`));
  $(w, '#card-inspect .insp-tabs [data-tab="diff"]').click();
  await settle();
  await settle();
  assert.match($(w, '#card-inspect .diff-view').textContent, /The diff did not come: boom/);

  // Malformed response must be reported as an error rather than defaulted silently.
  $(w, '#card-inspect .insp-tabs [data-tab="steps"]').click();
  reply = { ok: true, status: 200, json: () => Promise.resolve({ source: 'weird', files: [] }) };
  $(w, '#card-inspect .insp-tabs [data-tab="diff"]').click();
  await settle();
  await settle();
  assert.equal(w.diffAsks.length, 2, 'reopening after error retries /diff');
  assert.match($(w, '#card-inspect .diff-view').textContent, /the answer did not read/);

  // Retry succeeds with Landed commit.
  $(w, '#card-inspect .insp-tabs [data-tab="steps"]').click();
  reply = diffOk({ source: 'landed', truncated: false });
  $(w, '#card-inspect .insp-tabs [data-tab="diff"]').click();
  await settle();
  await settle();
  assert.equal(w.diffAsks.length, 3, 'reopening after malformed reply retries /diff');
  assert.match($(w, '#card-inspect .diff-summary').textContent, /Landed commit/);
  assert.equal($(w, '#card-inspect .diff-truncated'), null, 'no truncation notice when truncated is false');

  // source=none on a different card shows No diff and no patch pane.
  const c2 = { ...c, card: 'c-none-diff' };
  d.panels.belt.data.cards.push(c2);
  next(w, d);
  reply = { ok: true, status: 200, json: () => Promise.resolve({ card: 'c-none-diff', source: 'none', files: [], diff: '', truncated: false, totalBytes: 0 }) };
  inspectSteps(w, shown(w, 'belt').querySelector(`li[data-key*="${c2.card}"]`));
  $(w, '#card-inspect .insp-tabs [data-tab="diff"]').click();
  await settle();
  await settle();
  assert.match($(w, '#card-inspect .diff-summary').textContent, /No diff/);
  assert.match($(w, '#card-inspect .diff-view').textContent, /No diff is available/);
  assert.equal($(w, '#card-inspect .diff-pane'), null, 'source=none renders no empty patch pane');
});

// Bug it catches: Needs you rows either omitted the collapsed Inspect diff fold on blocked/waiting cards, rendered a
// dead fold on real-shape pipeline items (which have no card id), eagerly fetched /diff, kept a stale patch when
// reopened, or lost open state on redraw.
test('Needs you Inspect diff fold: appears on blocked and waiting cards (not pipeline), refetches on reopen, and stays open on refresh', async () => {
  const w = v2({ query: '?tab=overview', open: ['needs'] }), d = full(), n = d.panels.needs.data.cards;
  const blocked = { repo: 'sample', card: 'c-blk', issue: 101, title: 'Blocked card', url: `${P}/101`, since: iso(T0 - 60000), reason: 'review 1 ended without one clear verdict', reviews: [], track: null };
  const waiting = { repo: 'sample', card: 'c-wait', issue: 102, title: 'Visible change', url: `${P}/102`, since: iso(T0 - 60000), sentence: 'Shows banner', files: { count: 1, paths: ['src/app.js'] }, reviews: [], track: null };
  const pipe = { repo: 'sample', issue: 103, title: 'Pipeline change', url: `${P}/103`, since: iso(T0 - 60000), cost: 'runs on all cards', parent: 99 };
  n.blocked = [blocked];
  n.waiting = [waiting];
  n.pipeline = [pipe];

  let blkReply = diffOk({ card: 'c-blk', source: 'kept', truncated: true, totalBytes: 300000 });
  w.diffReply = (url) => {
    if (url.includes('c-blk')) return blkReply;
    return diffOk({ card: 'c-wait', source: 'kept' });
  };
  deliver(w, d);
  await settle();

  const panel = shown(w, 'needs');
  const foldOf = (card) => panel.querySelector(`details.diff-fold[data-card="${card}"]`);
  const blkFold = foldOf('c-blk'), waitFold = foldOf('c-wait');
  assert.ok(blkFold && !blkFold.open, 'blocked card has collapsed Inspect diff fold');
  assert.ok(waitFold && !waitFold.open, 'waiting card has collapsed Inspect diff fold');
  assert.equal(panel.querySelectorAll('[data-group="pipeline"] details.diff-fold').length, 0, 'held pipeline issue has no card and no Inspect diff fold');
  assert.deepEqual(w.diffAsks || [], [], 'collapsed folds must not fetch /diff');

  // Toggle open blocked card fold.
  blkFold.open = true;
  blkFold.dispatchEvent(new w.Event('toggle'));
  await settle();
  await settle();
  assert.deepEqual(w.diffAsks, ['diff?repo=sample&card=c-blk']);
  assert.match(blkFold.querySelector('.diff-summary').textContent, /Kept patch/);
  assert.match(blkFold.querySelector('.diff-truncated').textContent, /truncated/i);
  assert.equal(blkFold.querySelector('.diff-pane .d-add').textContent, '+const b = 3;');

  // Refresh row: fold node and open state stay intact with no second fetch.
  const d2 = full();
  d2.panels.needs.data.cards.blocked = [{ ...blocked, title: 'Blocked card updated' }];
  d2.panels.needs.data.cards.waiting = [waiting];
  d2.panels.needs.data.cards.pipeline = [pipe];
  next(w, d2);
  await settle();
  assert.equal(foldOf('c-blk'), blkFold, 'refresh keeps the existing diff fold node');
  assert.equal(blkFold.open, true, 'refresh keeps the diff fold open');
  assert.equal(w.diffAsks.length, 1, 'refresh must not refetch /diff');

  // Close and reopen blocked fold after its patch changed: fetches fresh diff.
  blkFold.open = false;
  blkFold.dispatchEvent(new w.Event('toggle'));
  blkReply = diffOk({ card: 'c-blk', source: 'landed', truncated: false, diff: PATCH.replace('+const b = 3;', '+const b = 7;') });
  blkFold.open = true;
  blkFold.dispatchEvent(new w.Event('toggle'));
  await settle();
  await settle();
  assert.equal(w.diffAsks.length, 2, 'reopening the fold fetches /diff again');
  assert.match(blkFold.querySelector('.diff-summary').textContent, /Landed commit/);
  assert.equal(blkFold.querySelector('.diff-truncated'), null, 'reopened fold clears stale truncation notice');
  assert.equal(blkFold.querySelector('.diff-pane .d-add').textContent, '+const b = 7;');

  // Open waiting fold.
  waitFold.open = true;
  waitFold.dispatchEvent(new w.Event('toggle'));
  await settle();
  await settle();
  assert.match(waitFold.querySelector('.diff-summary').textContent, /Kept patch/);
  assert.equal(w.diffAsks.length, 3);
});

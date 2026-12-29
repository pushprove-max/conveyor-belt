// SPDX-License-Identifier: Apache-2.0
import assert from 'node:assert/strict';
import { cases, full, deliver, issuesP, next, produced, withOpen, settle } from './dashboard-view.helpers.mjs';
import { v2, shown } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const act = (root, key) => root.querySelector(`[data-act="${key}"]`);
const tool = (root, name) => [...root.querySelectorAll('.vfy-selbar button')].find((b) => b.textContent.startsWith(name));

test('Held & Queued: changing between equal-sized searches must not invert the old result', () => {
  const w = v2({ query: '?tab=overview&view=board' });
  deliver(w, full());
  const board = shown(w, 'board'), tools = board.querySelector('.queue-tools');
  const find = (q) => {
    const input = board.querySelector('[data-filter="text"]');
    input.value = q;
    input.dispatchEvent(new w.Event('input', { bubbles: true }));
  };
  find('#20');
  tool(tools, 'Select all').click();
  find('#21');
  tool(tools, 'Invert').click();
  assert.equal(board.querySelector('.board-selbar .sel-count').textContent, '2 selected');
  tool(tools, 'Clear').click();
  assert.equal(board.querySelector('.board-selbar'), null);
});

test('All Open Issues: filtered selection must count only eligible actions and keep hidden picks', () => {
  const w = v2({ query: '?tab=overview&view=issues' }), d = full(), r = d.panels.rules.data;
  r.open.issues = [...r.queue.slice(0, 2), r.open.held[0]];
  r.onBelt = [r.queue[0].issue];
  r.blocked = [r.queue[1]];
  deliver(w, d);
  shown(w, 'rules-issues');
  w.document.body.dispatchEvent(new w.KeyboardEvent('keydown', { key: '/', bubbles: true, cancelable: true }));
  assert.equal(w.document.activeElement, act(issuesP(w), 'iq'));
  const filter = act(issuesP(w), 'iprio');
  filter.value = 'P1';
  filter.dispatchEvent(new w.Event('change', { bubbles: true }));
  tool(issuesP(w), 'Select all').click();
  assert.equal(act(issuesP(w), 'bulk-release').textContent, 'Queue 1');
  const select = act(issuesP(w), 'iprio');
  select.value = 'P2';
  select.dispatchEvent(new w.Event('change', { bubbles: true }));
  tool(issuesP(w), 'Invert').click();
  assert.deepEqual(['hold', 'release', 'order', 'retry'].map((a) => act(issuesP(w), 'bulk-' + a).textContent),
    ['Hold 2', 'Queue 1', 'Order first 2', 'Retry 1']);
  tool(issuesP(w), 'Clear').click();
  assert.ok(act(issuesP(w), 'bulk-order').disabled);
});

test('A pending Hold must not lock local selection in either Queue list or column sorting', async () => {
  const w = v2({ query: '?tab=overview&view=issues' }), d = full(), r = d.panels.rules.data;
  r.open.issues = [...r.queue, ...r.open.held];
  deliver(w, d);
  shown(w, 'rules-issues');
  tool(issuesP(w), 'Select all').click();
  act(issuesP(w), 'bulk-hold').click();
  // run() draws the busy state synchronously, before the host promise can settle.
  assert.ok(act(issuesP(w), 'bulk-hold').disabled);
  act(issuesP(w), 'sort-priority').click();
  assert.equal(new URL(w.location.href).searchParams.get('isort'), 'priority');
  tool(issuesP(w), 'Clear').click();
  assert.equal(tool(issuesP(w), 'Clear').disabled, true);
  tool(issuesP(w), 'Invert').click();
  assert.match(tool(issuesP(w), 'Clear').textContent, /Clear \([1-9]/);
  w.document.querySelector('#subribbon [data-sub="forecast"]').click();
  tool(produced(w), 'Select all').click();
  assert.match(tool(produced(w), 'Clear').textContent, /Clear \([1-9]/);
  assert.ok(act(produced(w), 'bulk-hold').disabled);
  await settle();
});

// The old lists hid both the available filters and the current choice.
test('Queue filter buttons change the visible issues and umbrellas and keep the active choice', () => {
  const w = v2({ query: '?tab=overview&view=issues' });
  const d = withOpen({ umbrellas: [{ issue: 40, parts: ['#20'], closed: [], built: [], done: 0, all: 1 }] });
  const r = d.panels.rules.data;
  r.open.issues = r.queue.slice(0, 2).map((x, i) => ({ ...x, by: { role: i ? 'outside' : 'you' } }));
  deliver(w, d);
  const buttons = (root) => [...root.querySelectorAll('.rules-held-tools .seg button')];
  const list = shown(w, 'rules-issues');
  assert.deepEqual(buttons(list).map((b) => b.textContent), ['Anyone', 'You', 'Collaborators', 'Outside']);
  buttons(list)[1].click();
  assert.equal(new URL(w.location.href).searchParams.get('iby'), 'you');
  assert.equal(buttons(list)[1].getAttribute('aria-pressed'), 'true');
  assert.equal(list.querySelectorAll('.rules-issue').length, 1);
  const parents = shown(w, 'board').querySelector('.board-parents');
  assert.equal(buttons(parents).length, 3);
  buttons(parents)[1].click();
  assert.equal(parents.querySelector('.board-parent').hidden, true);
  buttons(parents)[0].click();
  assert.equal(parents.querySelector('.board-parent').hidden, false);
});

test('Umbrellas: identical waiting chips hide which selected part Queue held parts will release', () => {
  const w = v2({ query: '?tab=overview&view=umbrellas' });
  deliver(w, withOpen({ umbrellas: [{ issue: 40, parts: ['#76', '#20'], closed: [], built: [], done: 0, all: 2 }] }));
  const parents = shown(w, 'board').querySelector('.board-parents');
  parents.querySelector('summary').click();
  tool(parents, 'Select all').click();
  assert.equal(act(parents, 'part-release').textContent, 'Queue held parts (1)');
  assert.deepEqual([...parents.querySelectorAll('.board-part')].map((row) =>
    [row.dataset.part, row.querySelector('.chip').textContent]), [['#76', 'held'], ['#20', 'queued']]);
});

test('Umbrellas: a blocked child must not be retried by the first press or counted as a held part', () => {
  const w = v2({ query: '?tab=overview&view=umbrellas' });
  const data = withOpen({ umbrellas: [{ issue: 40, parts: ['#13', '#7', '#20', '#63'], built: ['#7'], closed: [], done: 1, all: 4, notClosed: 1 }] });
  deliver(w, data);
  const parents = shown(w, 'board').querySelector('.board-parents');
  assert.equal(w.document.querySelector('#panel-board-title').textContent, 'Umbrellas');
  assert.match(parents.textContent, /1 of 4 done, 1 not closed yet/);
  // A done-only bar hides building and blocked children and must leave room for waiting ones.
  assert.deepEqual([...parents.querySelectorAll('.board-parent-bar span')].map((s) => [s.className, s.style.flexGrow]),
    [['fill-landed', '1'], ['parent-building', '1'], ['parent-blocked', '1'], ['parent-other', '1']]);
  parents.querySelector('summary').click();
  tool(parents, 'Select all').click();
  const blocked = () => act(parents.querySelector('[data-part="#13"]'), 'pick-part');
  assert.ok(blocked().checked);
  blocked().focus();
  const update = structuredClone(data);
  update.panels.board.data.open.umbrellas[0].title = 'Updated title';
  next(w, update);
  assert.ok(parents.querySelector('details').open);
  assert.equal(w.document.activeElement, blocked());
  assert.ok(act(parents, 'part-release').disabled);
  act(parents, 'part-retry').click();
  assert.match(act(parents, 'part-retry').textContent, /Click again to retry 1/);
  assert.equal(w.posts.length, 0);
  tool(parents, 'Clear').click();
  assert.equal(blocked().checked, false);
  act(parents.querySelector('[data-part="#20"]'), 'part-card').click();
  assert.equal(w.document.documentElement.dataset.ctSub, 'board');
  assert.equal(w.document.querySelector('#panel-board-title').textContent, 'Held & Queued');
});

test('Forecast: an owner hold must prevent Queue anyway while leaving inline dependencies editable', async () => {
  const w = v2({ query: '?tab=overview&view=forecast' }), d = full(), r = d.panels.rules.data;
  r.forecast.pausesAt = 21;
  r.control.depGuard = false;
  r.open.issues = [...r.queue, ...r.open.held];
  r.waits.push({ ...r.held[0], waitsFor: [20] });
  deliver(w, d);
  shown(w, 'rules-produce');
  const wait = (n) => produced(w).querySelector(`.rules-wait[data-issue="${n}"]`);
  assert.match(produced(w).querySelector('.rules-warn').textContent, /90%.*#21/);
  assert.equal(produced(w).querySelector('.queue-pause').nextElementSibling.dataset.issue, '21',
    'a warning above the whole list loses the point where the guard stops the queue');
  assert.ok(act(wait(24), 'force'));
  assert.equal(act(wait(76), 'force'), null);
  const input = act(wait(76), 'dep-input');
  assert.match(input.placeholder, /Add dep/);
  input.value = '21';
  input.dispatchEvent(new w.Event('input', { bubbles: true }));
  tool(produced(w), 'Select all').click();
  assert.equal(act(produced(w), 'bulk-order').textContent, 'Order first 4');
  assert.equal(act(wait(24), 'dep-input').value, '');
  assert.equal(act(wait(76), 'dep-input').value, '21');
  act(wait(76), 'dep-add').click();
  await settle();
  assert.deepEqual(w.posts.map((p) => p.body.args), [['76', 'add', '21']]);
  act(produced(w), 'skip-rule').click();
  assert.equal(w.document.documentElement.dataset.ctDest, 'rules');
});

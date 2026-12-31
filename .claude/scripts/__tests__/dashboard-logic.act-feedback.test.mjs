// SPDX-License-Identifier: Apache-2.0
// Pure unit tests for ACT_FEEDBACK.rules (parts/act-feedback.js): counts, active filing row, partial-failure
// classification, retry keys, lost-answer/reload helpers and labels.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const win = {};
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/act-feedback-rules.js', import.meta.url), 'utf8'), { window: win });
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/act-feedback.js', import.meta.url), 'utf8'), { window: win });
const R = win.ACT_FEEDBACK.rules;

// Bug it catches: countsOf counted ahead of filed items or marked multiple rows as current.
test('countsOf tracks filed items, first unfiled row, fill percent and display count', () => {
  const items = ['6', '9', '10', '11', '12', '13'];
  const map = new Map([
    ['6', { state: 'filed', ref: '#106' }],
    ['9', { state: 'filed', ref: '#109' }],
  ]);
  const c = R.countsOf(items, map, 0);
  assert.equal(c.total, 6);
  assert.equal(c.filed, 2);
  assert.equal(c.showNum, 3);
  assert.equal(c.currentKey, '10');
  assert.equal(Math.round(c.fillPct), 33);
  assert.equal(R.runningLabel({ running: 'Filing' }, c), 'Filing 3 of 6');
  assert.equal(R.toastTitle({ phase: 'run', running: 'Filing', itemNoun: ['card', 'cards'] }, c), 'Filing cards: 3 of 6');
});

// Bug it catches: a partial refusal failed to separate filed, failing and unsent rows, or retried filed cards.
test('classifyPartial splits card 3 refusal into 2 filed, 1 not filed with reason, 1 not sent and retries last 2', () => {
  const items = ['1', '2', '3', '4'];
  const filed = new Map([['1', '#11'], ['2', '#12']]);
  const res = R.classifyPartial(items, (k) => (filed.has(k) ? { state: 'filed', ref: filed.get(k) } : null),
    'card 3 of the suite plan could not be filed: GitHub did not answer.', null);
  assert.equal(res.filedCount, 2);
  assert.equal(res.notFiledCount, 1);
  assert.equal(res.notSentCount, 1);
  assert.deepEqual(Array.from(res.retryKeys), ['3', '4']);
  assert.equal(res.itemStates.get('1').state, 'filed');
  assert.equal(res.itemStates.get('2').state, 'filed');
  assert.equal(res.itemStates.get('3').state, 'not-filed');
  assert.match(res.itemStates.get('3').reason, /GitHub did not answer/);
  assert.equal(res.itemStates.get('4').state, 'not-sent');
  assert.equal(res.summary, '2 filed, 1 not filed, 1 not sent');
  assert.equal(R.buttonRetryLabel({ hasRows: true }, { total: 4, retryKeys: res.retryKeys }), 'Try the 2 again');
  assert.equal(R.buttonRetryLabel({ hasRows: true }, { total: 4, retryKeys: ['1', '2', '3', '4'] }), 'Try again');
  assert.equal(R.buttonRetryLabel({ hasRows: false }, { total: 4, retryKeys: res.retryKeys }), 'Try again');
  assert.equal(R.toastTitle({ phase: 'bad', hasRows: false, running: 'Applying' }, { total: 4, filed: 0, notFiled: 1, notSent: 3 }), 'Applying failed');
  assert.equal(R.toastTitle({ phase: 'bad', hasRows: true }, { total: 4, filed: 2, notFiled: 1, notSent: 1 }), '2 filed, 2 not filed');
});

// Bug it catches: a reload with all cards filed or none filed falsely showed reload recovery Waiting chips.
test('hasReloadFiling is true only when some items are filed and some remain unfiled', () => {
  assert.equal(R.hasReloadFiling(['1', '2', '3'], () => null), false);
  assert.equal(R.hasReloadFiling(['1', '2', '3'], (k) => (k === '1' ? '#1' : null)), true);
  assert.equal(R.hasReloadFiling(['1', '2', '3'], (k) => `#${k}`), false);
});

// Bug it catches: parseFailedKey matched a card number not in the unfiled list.
test('parseFailedKey ignores card numbers already filed and picks the unfiled failing card', () => {
  assert.equal(R.parseFailedKey(['3', '4'], 'card 1 was ok; card 4 failed'), '4');
  assert.equal(R.parseFailedKey(['3', '4'], 'card 1 failed'), null);
});

// Bug it catches: single actions fell back to generic Working/Done instead of action-specific labels.
test('verbs maps actions and retry flags to action-specific running and done labels', () => {
  const V = win.ACT_FEEDBACK.verbs;
  assert.deepEqual(Array.from(V('retry', ['12'])), ['Retrying', 'Retried']);
  assert.deepEqual(Array.from(V('retry', ['12', '--fresh'])), ['Starting over', 'Started']);
  assert.deepEqual(Array.from(V('retry', ['12', '--land'])), ['Landing', 'Queued to land']);
  assert.deepEqual(Array.from(V('whole-dismiss', ['12'])), ['Dismissing', 'Dismissed']);
  assert.deepEqual(Array.from(V('card-issue', ['c1'])), ['Filing', 'Filed']);
  assert.deepEqual(Array.from(V('stop-card', ['c1'])), ['Stopping', 'Stopped']);
  assert.deepEqual(Array.from(V('undo-auto', ['r1'])), ['Undoing', 'Undone']);
  assert.deepEqual(Array.from(V('pause')), ['Pausing', 'Started']);
  assert.deepEqual(Array.from(V('stop')), ['Stopping', 'Stopped']);
  assert.deepEqual(Array.from(V('machine-pause')), ['Pausing', 'Started']);
  assert.deepEqual(Array.from(V('machine-resume')), ['Resuming', 'Started']);
  assert.deepEqual(Array.from(V('full-test')), ['Starting', 'Started']);
  assert.deepEqual(Array.from(V('full-test-push')), ['Starting', 'Started']);
  assert.deepEqual(Array.from(V('release-skip')), ['Starting', 'Started']);
  assert.deepEqual(Array.from(V('merge-pr')), ['Merging', 'Started']);
  assert.deepEqual(Array.from(V('skip-tests-land')), ['Stopping tests', 'Started']);
  assert.deepEqual(Array.from(V('skip-tests-fix')), ['Stopping tests', 'Started']);
  assert.deepEqual(Array.from(V('unknown-act')), ['Working', 'Done']);
});

// Bug it catches: custom action labels and skipped items were reported as "filed"/"not filed" or included in retry keys.
test('summaryText, countsOf and toastTitle honor itemWords and keep skipped items out of retryKeys', () => {
  const words = { done: 'held', notDone: 'not held', notSent: 'not sent', skipped: 'skipped' };
  const items = ['1', '2', '3', '4'];
  const map = new Map([
    ['1', { state: 'filed' }],
    ['2', { state: 'skipped', reason: 'already held' }],
    ['3', { state: 'not-filed', reason: 'refused' }],
    ['4', { state: 'waiting' }],
  ]);
  const c = R.countsOf(items, map, 0);
  assert.equal(c.filed, 1);
  assert.equal(c.skipped, 1);
  assert.equal(c.notFiled, 1);
  assert.equal(c.done, 2);
  assert.equal(c.showNum, 3);
  assert.deepEqual(Array.from(c.retryKeys), ['3']);
  assert.equal(R.summaryText(c.filed, c.notFiled, c.notSent, c.skipped, words), '1 held, 1 skipped, 1 not held');
  assert.equal(R.toastTitle({ phase: 'bad', hasRows: true, itemWords: words }, c), '1 held, 1 not held');
});

// Bug it catches: single multi-item requests with no confirmed snapshot marks falsely showed "1 of N" instead of an unnumbered ring.
test('realCountOnly shows unnumbered verb until confirmed items arrive, then counts confirmed items', () => {
  const zero = R.countsOf(['a', 'b', 'c'], new Map(), 0);
  assert.equal(R.runningLabel({ running: 'Filing', realCountOnly: true }, zero), 'Filing');
  assert.equal(R.toastTitle({ phase: 'run', running: 'Filing', realCountOnly: true, itemNoun: ['entry', 'entries'] }, zero), 'Filing entries');
  const two = R.countsOf(['a', 'b', 'c'], new Map([['a', { state: 'filed' }], ['b', { state: 'filed' }]]), 0);
  assert.equal(R.runningLabel({ running: 'Filing', realCountOnly: true }, two), 'Filing 2 of 3');
  assert.equal(R.toastTitle({ phase: 'run', running: 'Filing', realCountOnly: true, itemNoun: ['entry', 'entries'] }, two), 'Filing entries: 2 of 3');
});

// Bug it catches: a failed wave marked only its first item as failed and mislabelled non-filing actions as "filed".
test('classifyPartial marks every failedKeys entry with the failure reason and uses custom itemWords', () => {
  const items = ['e1', 'e2', 'e3', 'e4', 'e5'];
  const done = new Map([['e1', { state: 'filed', ref: '#301' }]]);
  const res = R.classifyPartial(items, (k) => done.get(k) || null, 'gh rate limit', null, ['e2', 'e3'], ['moved up', 'not moved up', 'not sent']);
  assert.equal(res.filedCount, 1);
  assert.equal(res.notFiledCount, 2);
  assert.equal(res.notSentCount, 2);
  assert.deepEqual(Array.from(res.retryKeys), ['e2', 'e3', 'e4', 'e5']);
  assert.equal(res.itemStates.get('e2').state, 'not-filed');
  assert.equal(res.itemStates.get('e3').state, 'not-filed');
  assert.equal(res.itemStates.get('e3').reason, 'gh rate limit');
  assert.equal(res.itemStates.get('e4').state, 'not-sent');
  assert.equal(res.summary, '1 moved up, 2 not moved up, 2 not sent');
  assert.equal(R.toastTitle({ phase: 'bad', hasRows: true, itemWords: ['moved up', 'not moved up', 'not sent'] },
    { total: 5, filed: 1, notFiled: 2, notSent: 2 }), '1 moved up, 4 not moved up');
});

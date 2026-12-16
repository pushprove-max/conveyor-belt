// SPDX-License-Identifier: Apache-2.0
import test from 'node:test';
import assert from 'node:assert/strict';
import vm from 'node:vm';
import { readFileSync } from 'node:fs';

const window = { document: {} };
window.window = window;
vm.runInNewContext(readFileSync(new URL('../../dashboard/app.js', import.meta.url), 'utf8'), window);
for (const file of ['app-text', 'app-followups', 'app-split', 'units-data']) {
  vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/' + file + '.js', import.meta.url), 'utf8'), window);
}

test('Pulse distinguishes split parts without numbering unrelated cards or invalid positions', () => {
  const { id } = window.UNITS;
  const name = 'Split part of #3409', part = { n: 2, of: 4 };
  assert.equal(id({ issue: 0, name, part }), 'Split part of #3409 (2 of 4)');
  assert.equal(id({ issue: 7, name, part }), '#7');
  assert.equal(id({ name: 'Split part of #0', part }), 'Split part of #0');
  for (const bad of [undefined, { n: 0, of: 4 }, { n: 5, of: 4 }, { n: 1.5, of: 4 }, { n: 2, of: '4' }]) {
    assert.equal(id({ name, part: bad }), name);
  }
});

test('card ages use Board units and missing times do not show NaN', () => {
  const building = [{ pickedAt: new Date(Date.now() - 300000).toISOString() }, {}];
  const { belt } = window.UNITS.read({ board: { data: { repo: 'one', building } } });
  assert.deepEqual(Array.from(belt, c => c.age), ['5 min', '—']);
});

test('without a track, engine step names still light the current bar and mark earlier steps done', () => {
  const building = ['brief', 'review', 'tests', 'waiting', 'landing', 'issue', 'unknown'].map(step => ({ step }));
  building[2].tests = { done: 2, of: 7 };
  const { belt } = window.UNITS.read({ board: { data: { repo: 'one', building } } });
  assert.deepEqual(Array.from(belt, c => c.bars.findIndex(b => b.state === 'now')), [0, 1, 3, 4, 4, 5, -1]);
  assert.equal(belt[1].bars[0].state, 'done');
  assert.match(belt[2].stepText, /^Test · step 4 of 6/);
  assert.equal(belt[2].progress.done, 2);
});

test('a listening waiter cannot hide a down watcher, but a starting watcher is healthy', () => {
  const watcher = { name: 'belt', state: 'down' };
  const foremen = [{ held: true, waiter: { running: true, state: 'listening' }, watchers: [watcher] }];
  const panels = { board: { data: { repo: 'one' } }, machine: { data: { foremen } } };
  const why = () => window.UNITS.read(panels).foremen[0].why;
  assert.equal(why(), 'belt watcher down');
  watcher.state = 'starting';
  assert.equal(why(), '');
});

test('Stop excludes cards kept running and stale or summary-only blocks cannot send another retry', () => {
  const repo = 'sample', card = 'saved';
  const panels = {
    board: { data: { repo, building: [{ card, stays: true }] } },
    belt: { data: { cards: [{ repo, card }, { repo, card: 'active' }] } },
    machine: { data: { projects: [{ repo, needs: [{ issue: 1 }] }] } },
    needs: { data: { cards: { blocked: [{ repo, card, issue: 2 }, { repo, issue: 3 }] }, retried: [{ repo, card }] } },
  };
  const view = window.UNITS.read(panels);
  assert.equal(view.groups[0].requeue, 1);
  assert.deepEqual(Array.from(view.needs.filter(c => c.actionable), c => c.issue), [3]);
});

test('a merged or malformed landing PR must not offer a merge', () => {
  const merge = landingPr => window.UNITS.read({ board: { data: { repo: 'one', landingPr } } }).mergePr;
  assert.equal(merge({ number: 12, merged: true }), null);
  assert.equal(merge({ number: '12' }), null);
  assert.equal(merge({ number: 12 }), 12);
});

test('a missing project cannot steer the primary record and a live push cannot start twice', () => {
  const data = { repo: 'one', control: { mode: 'pause' }, unpushed: [{}], pushing: {}, queue: null };
  const panels = { board: { data } };
  const read = (project) => window.UNITS.read(panels, project);
  assert.equal(read('two'), null);
  assert.equal(read().action, 'resume');
  assert.equal(read().counts[1], undefined, 'unknown queue should not read as empty');
  assert.equal(read().canPush, false);
  data.pushing.stale = true;
  assert.equal(read().canPush, true);
  data.fullTest = { command: true, running: { sha: 'abc' } };
  assert.equal(read().canPush, false, 'Push now must not interrupt a full test run');
  data.fullTest.running = null;
  assert.equal(read().canPush, true);
  data.unpushed = [];
  assert.equal(read().canPush, false);
});

test('the compact list excludes Foreman-owned blocks, forced waits and split parents from owner and landing totals', () => {
  const repo = 'one';
  const board = { repo, waits: [{ issue: 9, forced: true }, { issue: 8, waitsFor: [7] }],
    queue: Array.from({ length: 7 }, (_, i) => ({ issue: i + 1 })),
    blocked: [{ card: 'owned', foreman: { note: 'Checking' } }, { card: 'ask', foreman: { note: 'Confirm', ask: true } }],
    cards: [{ card: 'held', cardKind: 'followup', held: true }, { card: 'other', cardKind: 'slice' }] };
  const cards = [{ repo, step: 'closed', split: { result: 'split' } },
    { repo, card: 'new', rounds: [{ round: 1, verdict: 'NO-GO' }, { round: 2, verdict: 'GO' }] }];
  const view = window.UNITS.read({ board: { data: board }, landed: { data: { cards } } });
  const [g] = view.groups;
  assert.equal(g.has[0].card, 'owned');
  assert.equal(view.needs.length, 1);
  assert.equal(view.needs[0].card, 'ask');
  assert.equal(g.waits.length, 1);
  assert.equal(g.waits[0].issue, 8);
  assert.equal(g.ready.length, 5);
  assert.equal(g.ready.at(-1).issue, 5);
  assert.equal(g.follow.held, 1);
  assert.equal(g.follow.next, 0);
  assert.equal(view.total, 1);
  assert.equal(view.landed[0].verdict, 'GO r2');
});

// Bug it catches (units.js:149): failed or malformed GET /part replies were silently turned into null with no error
// reason or fault entry, hiding missing project parts on Pulse.
test('partReply rejects malformed or error /part payloads and read exposes filtered part faults', () => {
  const { partReply, read } = window.UNITS;
  assert.equal(partReply({ panels: { tests: { error: null, data: { repo: 'widgetshop', testMap: {} } } } }, 'tests', 'widgetshop').data.repo, 'widgetshop');
  assert.match(partReply(null, 'tests', 'widgetshop').error, /no parts/i);
  assert.match(partReply({ panels: [] }, 'tests', 'widgetshop').error, /no parts/i);
  assert.match(partReply({ panels: {} }, 'tests', 'widgetshop').error, /no tests part/i);
  assert.equal(partReply({ panels: { tests: { error: 'data.js has no tests part', data: null } } }, 'tests', 'widgetshop').error, 'data.js has no tests part');
  assert.match(partReply({ panels: { tests: { error: null, data: [] } } }, 'tests', 'widgetshop').error, /no tests data/i);
  assert.match(partReply({ panels: { tests: { error: null, data: { repo: 'sample' } } } }, 'tests', 'widgetshop').error, /another project/i);

  const panels = {
    board: { data: { repo: 'sample', others: { widgetshop: { repo: 'widgetshop' } } } },
  };
  assert.deepEqual(Array.from(read(panels).faults), []);
  const failed = new Map([
    ['tests widgetshop', { id: 'tests', repo: 'widgetshop', why: 'the Board holds no project widgetshop' }],
    ['board widgetshop', { id: 'board', repo: 'widgetshop', why: '' }],
  ]);
  const all = read(panels, null, failed);
  assert.deepEqual(Array.from(all.faults, (f) => [f.id, f.repo, f.label, f.why]), [
    ['tests', 'widgetshop', 'Tests', 'the Board holds no project widgetshop'],
    ['board', 'widgetshop', 'Board', 'Could not read part'],
  ]);
  assert.equal(all.groups.find((g) => g.repo === 'widgetshop').testsFault, 'the Board holds no project widgetshop');
  assert.equal(all.groups.find((g) => g.repo === 'sample').testsFault, '');
  assert.deepEqual(Array.from(read(panels, 'sample', failed).faults), []);
});

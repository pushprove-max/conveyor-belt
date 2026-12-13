// SPDX-License-Identifier: Apache-2.0
import test from 'node:test';
import assert from 'node:assert/strict';
import vm from 'node:vm';
import { readFileSync } from 'node:fs';

const window = {};
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/units-data.js', import.meta.url), 'utf8'), { window });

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

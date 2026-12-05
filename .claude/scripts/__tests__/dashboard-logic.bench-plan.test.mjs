// SPDX-License-Identifier: Apache-2.0
// Plan a run's Arm check report (checkSaid in parts/bench-plan.js), a function of data: the arms checked as listed now,
// whether the check's answer or a read after it is out, and the word for a state not kept. Loaded as the Board loads the
// part, with no page.
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import { fileURLToPath } from 'node:url';

const parts = {};
vm.runInNewContext(fs.readFileSync(path.join(path.dirname(fileURLToPath(import.meta.url)), '..', '..', 'dashboard', 'parts', 'bench-plan.js'), 'utf8'),
  { window: { DASH_APP: { part: (name, fn) => { parts[name] = fn; } } } });
const { checkSaid } = parts['bench-plan']({});
const arm = (label, state) => ({ label, state });
// As plain data of this realm: the part runs in its own context, whose objects deepEqual would not match.
const said = (...a) => { const r = checkSaid(...a); return r && JSON.parse(JSON.stringify(r)); };

// Bug it guards (F3 and F7 of the review of issue 2787): a check showed no report. With no arm listed (none checked, or
// each checked arm gone from the list), there is none: a report of no arm would name nothing.
test('checkSaid: no arm, no report', () => {
  assert.equal(checkSaid([], false, 'not kept'), null);
  assert.equal(checkSaid([], true, 'not kept'), null);
});

// Bug it guards: a report that said ready while the answer or a read after it is out, or while an arm is being checked,
// would call an arm ready before its check ended.
test('checkSaid: checking while sent, or while one of the arms is being checked', () => {
  assert.deepEqual(said([arm('Claude alone', 'ready'), arm('Claude + Caveman', 'changed')], true, 'not kept'), ['Checking Claude alone, Claude + Caveman (1 small task each).', '']);
  assert.deepEqual(said([arm('Claude alone', 'ready'), arm('Claude + Caveman', 'checking')], false, 'not kept'), ['Checking Claude alone, Claude + Caveman (1 small task each).', '']);
});

// Bug it guards: after the check, the report must say each arm's state as read, so an arm still not ready is not taken
// for ready: all ready is ok; else it names the ready ones and each one that is not, with its state's word and the
// tone of its chip (a state the page does not know is the word for not kept, quiet).
const facts = (ready, ...notReady) => ({ ready, notReady: notReady.map(([label, word, tone, why]) => ({ label, word, tone, why: why || '' })) });
test('checkSaid: after the check, ready, or which arms are not with their state', () => {
  assert.deepEqual(said([arm('Claude + Caveman', 'ready')], false, 'not kept'), ['Checked Claude + Caveman: ready.', 'ok']);
  assert.deepEqual(said([arm('Conveyor', 'ready'), arm('Claude + Caveman', 'expired'), arm('Codex alone', 'odd')], false, 'not kept'),
    ['Checked Conveyor, Claude + Caveman, Codex alone.', 'warn', facts(['Conveyor'], ['Claude + Caveman', 'expired', 'quiet'], ['Codex alone', 'not kept', 'quiet'])]);
  assert.deepEqual(said([arm('Claude + Caveman', 'changed')], false, 'not kept'), ['Checked Claude + Caveman.', 'warn', facts([], ['Claude + Caveman', 'changed', 'warn'])]);
});

// Bug it guards: a check that was admitted, then failed its preflight (swe_checkstate's failed, with its why), showed as
// "not kept", as a state the page did not know. It says failed with the why; with no why kept, or a blank one, failed alone.
test('checkSaid: a failed check says failed and why', () => {
  const failed = (why) => ({ label: 'Claude + Caveman', state: 'failed', why });
  assert.deepEqual(said([arm('Conveyor', 'ready'), failed('the image did not build')], false, 'not kept'),
    ['Checked Conveyor, Claude + Caveman.', 'warn', facts(['Conveyor'], ['Claude + Caveman', 'failed', 'bad', 'the image did not build'])]);
  assert.deepEqual(said([failed(null)], false, 'not kept'), ['Checked Claude + Caveman.', 'warn', facts([], ['Claude + Caveman', 'failed', 'bad'])]);
  assert.deepEqual(said([failed('  ')], false, 'not kept'), ['Checked Claude + Caveman.', 'warn', facts([], ['Claude + Caveman', 'failed', 'bad'])]);
  assert.deepEqual(said([{ label: 'Codex alone', state: 'changed', why: 'ignored' }], false, 'not kept'), ['Checked Codex alone.', 'warn', facts([], ['Codex alone', 'changed', 'warn'])], 'only a failed state says its why');
});

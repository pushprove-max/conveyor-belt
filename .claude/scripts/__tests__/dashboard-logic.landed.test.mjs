// SPDX-License-Identifier: Apache-2.0
// The rules of Landed today (panels/landed.js) that use no page, run as plain data: which card File on GitHub can
// file (DASH_LANDED_RULES).
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const win = { DASH_APP: { use: () => ({}), panel: () => {} } };
vm.runInNewContext(readFileSync(new URL('../../dashboard/panels/landed.js', import.meta.url), 'utf8'), { window: win, Map });
const { committed, fileable } = win.DASH_LANDED_RULES;
const landed = { step: 'landed', sha: 'abc123', issue: 0 };

// Bug it catches: a landed card whose record tcput() dropped (the snapshot gives it no body) showed File on GitHub,
// and `conveyor.sh cardissue` refused it (exit 2: no card the record keeps), so the button could never work.
test('fileable: a card whose record was dropped has no File on GitHub; one whose record is kept has it', () => {
  assert.equal(fileable(landed), false, 'record dropped: no body given');
  assert.equal(fileable({ ...landed, body: '' }), true, 'record kept, its text empty');
  assert.equal(fileable({ ...landed, body: 'the words' }), true, 'record kept');
});

// Bug it catches: a card that landed no commit (already fixed, or shut as done on main) offered File on GitHub,
// which `cardissue` files only for a landed line with a commit.
test('committed: only a landed line with a commit', () => {
  assert.equal(committed(landed), true);
  assert.equal(committed({ ...landed, sha: '' }), false, 'shut as done on main');
  assert.equal(committed({ ...landed, step: 'closed' }), false, 'already fixed');
  assert.equal(fileable({ ...landed, sha: '', body: 'x' }), false, 'a kept record with no commit');
});

// Bug it catches: a landed card whose filed line held only asked (what the owner's FILE answers filed) named no
// follow-up on its meta line, so the follow-up card's id was never shown; a card id has no #.
test('followNames: the review follow-ups, then the asked issue numbers and card ids', () => {
  const { followNames } = win.DASH_LANDED_RULES;
  // A copy: the panel's array is of the vm's realm, which deepEqual tells apart.
  assert.deepEqual([...followNames({ ...landed, asked: ['c20261211T013310-conveyor-belt-0'] })], ['c20261211T013310-conveyor-belt-0']);
  assert.deepEqual([...followNames({ ...landed, followups: [12], asked: [13, 'c20261211T013310-conveyor-belt-0'] })], ['#12', '#13', 'c20261211T013310-conveyor-belt-0']);
});

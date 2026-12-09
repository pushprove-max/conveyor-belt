// SPDX-License-Identifier: Apache-2.0
// The rules of On the belt's row that use no page (parts/belt-rules.js, window.BELT_RULES), run as plain data: the
// words of a waiting row (waitWords), what a row says in place of a model (idleWords) and the card the Card
// Inspector follows (sameCard).
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const win = {};
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/belt-rules.js', import.meta.url), 'utf8'), { window: win });
const R = win.BELT_RULES;
const NAMES = ['Build', 'Review', 'Fix', 'Test', 'Land', 'Push'];
const track = (label, land = {}) => ({ label, steps: NAMES.map((name, i) => (i === 4 ? { name, state: 'now', ...land } : { name, state: i < 2 ? 'done' : 'todo' })) });

// Bug it catches: landwait() (lib/claim.sh) writes a live waits.on, so the snapshot gives the row step "waiting", and
// the row said "Waiting on #N" in place of "Waiting for the landing turn" that its track names.
test('waitWords: a landing-turn wait says the track\'s words; a same-file wait names the card it waits on', () => {
  const on = { issue: 12, state: 'landing' };
  assert.equal(R.waitWords({ step: 'waiting', waitsOn: on, track: track('waiting for the landing turn', { ready: true }) }), 'waiting for the landing turn');
  assert.equal(R.waitWords({ step: 'waiting', waitsOn: on, track: track('landing') }), 'waiting on #12 (landing)', 'a wait at a claim: its track names the landing');
  assert.equal(R.waitWords({ step: 'waiting', waitsOn: null, track: { label: 'waiting for ' } }), 'waiting on a card', 'a label that names nothing, and no card');
});

// Bug it catches: the Card Inspector lost a card that a retry started again under a new card id, or followed a card of
// another project whose earlier attempts hold the same id.
test('sameCard: the same card, else its retry in the same project, else none', () => {
  const shown = { repo: 'a', card: 'c1' }, same = { repo: 'a', card: 'c1' }, retry = { repo: 'a', card: 'c2', earlier: [{ card: 'c1' }] };
  assert.equal(R.sameCard([retry, same], shown), same, 'the card itself first');
  assert.equal(R.sameCard([null, { repo: 'b', card: 'c9', earlier: [{ card: 'c1' }] }, retry], shown), retry);
  assert.equal(R.sameCard([{ repo: 'b', card: 'c1' }, { repo: 'a', card: 'c3', earlier: 'odd' }], shown), null);
  assert.equal(R.sameCard(undefined, shown), null);
});

// Bug it catches: after a GO, a card checking that its change still fits main has step "tests" (rowsview.py), so its
// row said "running tests" beside its getting-ready track; a Test step in work is no getting ready.
test('idleWords: a card getting ready to land runs no tests; one in its Test step runs them', () => {
  assert.equal(R.idleWords({ step: 'tests', track: track('checking that the change still fits main', { ready: true }) }), 'no AI model in this step');
  assert.equal(R.idleWords({ step: 'tests', track: track('tests after the rebuild') }), 'running tests', 'tests after a rebuild run on Land, not ready');
  assert.equal(R.idleWords({ step: 'tests', track: { steps: 'odd' } }), 'running tests', 'steps that are no list');
});

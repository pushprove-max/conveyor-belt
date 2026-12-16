// SPDX-License-Identifier: Apache-2.0
// The Release panel's words for an open run whose tests do not run (panels/release.js stateOf(), openSaid()): the
// chip and the line say "Suite running" only once the record has suiteStarted, and "Drafting notes" when the record
// says drafting. The panel file runs in a bare context with parts/release-skip.js and a DASH_APP that only takes the
// panel, so no page is built. The other rules of the panel: dashboard-logic.release.test.mjs.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const g = { DASH_APP: { panel: (mod) => { if (!g.mod) g.mod = mod; }, use: () => ({ diffPanel: () => ({}) }) } };
g.window = g;
vm.createContext(g);
for (const f of ['parts/release-skip.js', 'panels/release.js']) vm.runInContext(readFileSync(new URL(`../../dashboard/${f}`, import.meta.url), 'utf8'), g);
const { stateOf } = g.mod.rules;
const HEAD = 'b'.repeat(40), T = '2026-12-01T10:00:00Z';
const M = { tag: 'v1.2.0', next: '1.3.0', head: HEAD, written: ['1.3.0'], drafts: [] };
const rel = (o) => ({ kind: 'release', step: 'release-prep', version: '1.3.0', since: T, ended: null, state: 'running', sha: null, machine: null, ...o });
const said = (run) => { const s = stateOf(true, run, '1.3.0', M, null); return { chip: s.chip[0], suite: s.suite, doing: s.doing && s.doing.said }; };

// Bug it catches (review E1): a run that named its commit said "Suite running" though no test ran: release with a pass
// reused from release-prep's status (release() in release-prep.sh writes the commit and runs no suite), and
// release-prep with a full test run's pass reused whole on that commit (relsuite(), suitereuse() 3).
test('stateOf: an open run with its commit and no suiteStarted is not "Suite running"', () => {
  assert.deepEqual(said(rel({ step: 'release', sha: HEAD })), { chip: 'Release under way', suite: false, doing: 'checks main and makes the release' });
  assert.deepEqual(said(rel({ sha: HEAD, machine: { kind: 'local' } })), { chip: 'Setting up the suite', suite: false, doing: 'sets up the suite' });
  assert.deepEqual(said(rel({ sha: HEAD, machine: { kind: 'local' }, suiteStarted: T })), { chip: 'Suite running', suite: true, doing: null },
    'a suite whose tests started no longer says "Suite running"');
});

// Bug it catches (review E1, again): relsuite() writes suiteResult as the tests end but keeps suiteStarted, so a run that
// goes on after its suite (release's push and GitHub release, release-prep's status post) still said "Suite running".
test('stateOf: an open run whose suite has its result is not "Suite running"', () => {
  const ran = { sha: HEAD, machine: { kind: 'local' }, suiteStarted: T, suiteResult: 'passed', state: 'passed' };
  assert.deepEqual(said(rel({ ...ran, step: 'release' })), { chip: 'Release under way', suite: false, doing: 'checks main and makes the release' });
  assert.deepEqual(said(rel(ran)), { chip: 'Suite passed', suite: false, doing: 'ends its run: the suite passed' });
});

// Bug it catches (review E2): release-prep drafting over an empty docs/releases/<version>.md on main said
// "Checking main", as the snapshot lists that file as notes; the record's drafting (releaseprep()) says it drafts.
test('stateOf: a release-prep whose record says drafting says "Drafting notes", though main lists the notes file', () => {
  assert.deepEqual(said(rel({ drafting: true })), { chip: 'Drafting notes', suite: false, doing: 'drafts the notes' });
});

// Self-heals entry he950180148d6. Bug it catches: once suiteResult is set on an open run with no coverage mark (while
// release-prep posts its status to GitHub, or while release tags/publishes after its own suite), ran makes s.suite
// false so Full suite drew as todo instead of done (or failed).
test('stateOf: openSuiteState marks Full suite done or failed after suiteResult is set without a coverage mark', () => {
  const ran = { sha: HEAD, machine: { kind: 'local' }, suiteStarted: T, suiteResult: 'passed', state: 'passed' };
  assert.equal(stateOf(true, rel(ran), '1.3.0', M, null).openSuiteState, 'done', 'release-prep posting status after passed suite');
  assert.equal(stateOf(true, rel({ ...ran, step: 'release' }), '1.3.0', M, null).openSuiteState, 'done', 'release publishing after passed suite');
  assert.equal(stateOf(true, rel({ ...ran, suiteResult: 'failed', state: 'failed' }), '1.3.0', M, null).openSuiteState, 'failed', 'open run after failed suite');
  assert.equal(stateOf(true, rel({ ...ran, coverage: 'running' }), '1.3.0', M, null).openSuiteState, 'now', 'passed suite making coverage map');
  assert.equal(stateOf(true, rel({ sha: HEAD, suiteStarted: T }), '1.3.0', M, null).openSuiteState, 'now', 'suite currently running');
  assert.equal(stateOf(true, rel({}), '1.3.0', M, null).openSuiteState, 'todo', 'before suite starts');
});

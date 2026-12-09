// SPDX-License-Identifier: Apache-2.0
// The lines /units and the pane draw for a whole-suite run (suitesModel, hooks/sources.ts), read from one snapshot as
// the fetch gives it.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import './units-load.helpers.mjs'

const { boardOf, parseFetch, suitesModel } = await import('./sources.ts')
const { plain } = await import('./elements.ts')

const NOW = Date.UTC(2026, 11, 8, 18, 0, 0)
const ago = min => new Date(NOW - min * 60_000).toISOString()
const SNAP = {
  time: ago(0), day: '2026-12-08', needsYou: { waiting: [], blocked: [] }, belt: [], queue: { next: [] }, landed: [], health: {},
  cost: { today: 0, week: 0, perLanded: null, landedAfter: {}, unpricedSteps: 0 },
}
const fetchedOf = snap => `paths\t/r/ws\t/r/home\tbookstore\nfast\tnone\nhost\tbuildbox\tssh\t0\nbookstore\t${JSON.stringify(snap)}\n`
const linesOf = (suite, w) => {
  const s = { now: NOW, ...boardOf(parseFetch(fetchedOf({ ...SNAP, suites: [suite] }))), limit: null, fast: { state: 'unread' }, research: { state: 'none' } }
  return suitesModel(s, s.snap, w).map(plain)
}
// A release's suite on a box that reached its done step, still under way (no end yet): its counts are the suite's.
const RUN = { kind: 'release', version: '1.4.0', sha: 'abcdef0123', since: ago(30), ended: null, state: 'running', done: 1204, failed: 0,
  suiteResult: 'passed', machine: { kind: 'ssh', name: 'box', step: 'done' } }

// Bug it catches: at the supported 24 columns the live counts line `  1204 cases done · 0 failures` was joined on one
// line and cut to `0 f…`, and a rerun's progress line (`12 files done · 2 failed · moved …`) lost its end the same way.
// Each line now wraps between whole counts, cut nowhere. The first line (the suite's kind, commit and machine) is the
// callers' to cut at the width, as every other line too wide for the pane is.
test('a suite under way keeps its counts and a rerun its progress whole in a 24-column pane', () => {
  const [, ...counts] = linesOf(RUN, 24)
  // Every count stays, whole: a line lost (the cases done, the failures) fails as surely as one cut.
  assert.deepEqual(counts, ['  1204 cases done', '  0 failures'])
  const [, ...rerun] = linesOf({ ...RUN, machine: null, rerun: { round: 1, of: 2, files: { done: 12, failed: ['a.test.sh', 'b.test.sh'] }, at: ago(1) } }, 24)
  // The rerun's progress keeps its end too: its failed files and the time it last moved.
  assert.deepEqual(rerun, ['  failed cases again:', '  pass 1 of 2', '  12 files done', '  2 failed', '  moved 1m ago'])
})

// SPDX-License-Identifier: Apache-2.0
import { expect, test } from 'claude-code/testing'
import { boardOf, paneModel, parseFetch, parseLimit, tableText } from './sources'
import type { State } from './sources'
import { cols, plain } from './elements'

// The follow-ups in /units and its pane (#2004): the head's follow-ups figures, the follow-up count in ON THE BELT's head,
// and under QUEUE the follow-up cards to build next. Bug: /units showed none of them, so a belt of review follow-ups
// read as plain work and the next follow-up cards to build were not listed. The texts fed here are what the fetch prints.

const NOW = Date.UTC(2026, 10, 30, 14, 0, 0)
const FINDING = '[P1] [E1] conveyor/lib/x.sh:12 The `a b` check fails.'
const fu = (card: string, title: string, over: object = {}) =>
  ({ card, title, kind: 'Review follow-up of #17', cardKind: 'followup', priority: 'P2', held: false, waitsFor: [], rule: null, ...over })
// The snapshot of the Board's case (.claude/scripts/__tests__/dashboard-view.ct2-queue-4.test.mjs), as the
// snapshot gives it: 2 follow-up cards on the belt (c9-a has no issue, #41 is in review), one more that landed and
// waits for its push, and a card that is no follow-up. 3 queued follow-up cards with no issue (c9-z held, c9-y pinned
// first by the control record's order), c9-a again (on the belt: counted there once), c9-r that a rule skips, c9-w
// that waits on #20, c9-h held and skipped by a rule (in neither group, and not counted held), a queued card of
// another kind, and #20, a queued follow-up issue, beside a plain one.
const FU = {
  belt: [
    { card: 'c9-a', issue: 0, title: '[P2] a.sh:1 One.', step: 'build', followup: true, landed: false },
    { card: 'c9-l', issue: 0, title: '[P2] l.sh:1 Landed.', step: 'push', followup: true, landed: true },
    { card: 'c4-5', issue: 5, title: 'Plugin thing', step: 'build', followup: false, landed: false },
    { card: 'c9-41', issue: 41, title: 'Two', step: 'review', followup: true },
  ],
  queue: {
    next: [{ issue: 20, title: 'A follow-up issue', priority: 'P2', followup: true }, { issue: 51, title: 'Plain issue', priority: 'P3', followup: false }],
    cards: [fu('c9-x', FINDING, { priority: 'P1' }), fu('c9-z', '[P3] z.sh:3 Held one.', { held: true }), fu('c9-y', '[P2] y.sh:2 Pinned one.'),
      fu('c9-a', '[P2] a.sh:1 One.'), fu('c9-r', '[P2] r.sh:1 Skipped one.', { rule: 'follow-ups' }), fu('c9-w', '[P2] w.sh:1 Waiting one.', { waitsFor: [20] }),
      fu('c9-h', '[P2] h.sh:1 Held and skipped.', { held: true, rule: 'follow-ups' }), fu('c9-t', 'A test fix', { cardKind: 'test', kind: 'Test fix' })],
  },
  control: { order: ['c9-y'] },
}
const snapshot = (over: object = {}) => JSON.stringify({
  needsYou: { waiting: [], blocked: [] }, belt: [], queue: { next: [] }, landed: [], health: {}, cost: { today: 84.1 }, ...over,
})
const fetched = (records: [string, string][]) => `paths\t/r/ws\t/r/home\tbookstore\nfast\tnone\nhost\tbuildbox\tssh\t0\n${records.map(r => r.join('\t')).join('\n')}\n`
const LIMIT = parseLimit(JSON.stringify({ limit: { usedPct: 62, resetsAt: '2026-12-01T18:00:00Z' } }))
const state = (records: [string, string][]): State =>
  ({ now: NOW, ...boardOf(parseFetch(fetched(records))), limit: LIMIT, fast: { state: 'unread' }, research: { state: 'none' } })
const lines = (json: string, w: number) => tableText(state([['bookstore', json]]), w).split('\n')
const pane = (json: string, w: number) => paneModel(state([['bookstore', json]]), w, 0).map(plain)
// The figures the Board's split line gives for the same snapshot: 6 follow-up cards, 2 on the belt, 2 queued, 1 held.
const FIGURES = 'follow-ups 6 (2 on the belt · 2 queued · 1 held)'

// Bug it catches: no follow-ups figure in the head, or c9-a counted again in the queue (a sum of 7), or the landed
// card c9-l counted on the belt, or c9-h (held and skipped by a rule) counted held.
test('the head gives the follow-ups figures and ON THE BELT the follow-up cards on it, each card counted once', () => {
  const l = lines(snapshot(FU), 140)
  const limit = l.find(x => x.startsWith('weekly limit'))
  expect(limit?.endsWith(`4 on belt · 2 queued · ${FIGURES}`)).toBe(true)
  expect(l.find(x => x.startsWith('ON THE BELT'))).toMatch(/^ON THE BELT +bookstore · 4 building · 2 follow-ups$/)
})

// Two projects: each record counts its own follow-ups (a card id or an issue number is only one project's), and the
// head adds them up. Bug it also catches (#2877): each project's ON THE BELT head gives its own follow-up cards (2), not
// the sum of both (4).
test('with two projects the follow-ups figures add up both records, and each project\'s ON THE BELT head gives its own', () => {
  const l = tableText(state([['bookstore', snapshot(FU)], ['gadgetlab', snapshot({ ...FU, belt: FU.belt.slice(0, 3) })]]), 160).split('\n')
  expect(l.find(x => x.startsWith('weekly limit'))?.endsWith('follow-ups 11 (3 on the belt · 4 queued · 2 held)')).toBe(true)
  expect(l.filter(x => x.startsWith('ON THE BELT')).map(x => x.replace(/^ON THE BELT +/, '')), 'the two heads')
    .toEqual(['bookstore · 4 building · 2 follow-ups', 'gadgetlab · 3 building · 1 follow-up'])
})

// Bug it catches: the pinned card c9-y listed after c9-x, its pick order lost; or a row with its [P1] tag or place.
test('QUEUE lists the follow-up cards to build next, numbered in pick order, as the finding\'s words with the level right-aligned', () => {
  const w = 100, l = lines(snapshot(FU), w)
  const at = l.indexOf(' · follow-up cards: 2 to build next · 1 held')
  expect(at).toBeGreaterThan(l.findIndex(x => x.startsWith('QUEUE')))
  expect(l.slice(at + 1, at + 4)).toEqual([
    `${'   1 Pinned one.'.padEnd(w - 2)}P2`,
    `${'   2 The `a b` check fails.'.padEnd(w - 2)}P1`,
    '',
  ])
})

test('with 7 follow-up cards to build next QUEUE shows 5 rows and how many more', () => {
  const cards = Array.from({ length: 7 }, (_, i) => fu(`n${i + 1}`, `[P2] x.sh:${i + 1} Finding number ${i + 1}.`))
  const l = lines(snapshot({ queue: { next: [], cards } }), 100)
  const at = l.indexOf(' · follow-up cards: 7 to build next · 0 held')
  expect(at).toBeGreaterThan(-1)
  expect(l.slice(at + 1, at + 7).map(x => x.trimEnd().replace(/\s+P2$/, ''))).toEqual([
    '   1 Finding number 1.', '   2 Finding number 2.', '   3 Finding number 3.', '   4 Finding number 4.', '   5 Finding number 5.', '  +2 more follow-up cards',
  ])
})

// Bug it catches: in a 24-column pane the overflow row ` +10 more follow-up cards` (25 columns) was wider than the pane.
test('in a 24-column pane the row of how many more follow-up cards wraps at its words', () => {
  const cards = Array.from({ length: 15 }, (_, i) => fu(`n${i + 1}`, `[P2] x.sh:${i + 1} Finding ${i + 1}.`))
  const l = pane(snapshot({ queue: { next: [], cards } }), 24)
  const at = l.findIndex(x => x.startsWith(' +10'))
  expect(l.slice(at, at + 2)).toEqual([' +10 more follow-up', '   cards'])
  expect(l.filter(x => cols(x) > 24)).toEqual([])
})

// Bug it catches (#2004 review): `conveyor.sh snapshot` puts only the first ten queued issues in queue.next and the
// whole pick order in queue.order, so a count read from queue.next alone stopped at ten follow-up issues.
test('the follow-ups figure counts every queued follow-up issue of queue.order, not only the ten of queue.next', () => {
  const issues = Array.from({ length: 12 }, (_, i) => ({ issue: 100 + i, title: `Follow-up ${i}`, priority: 'P2', followup: true }))
  const l = lines(snapshot({ queue: { next: issues.slice(0, 10), order: issues } }), 160)
  expect(l.find(x => x.startsWith('weekly limit'))?.match(/follow-ups \d+/)?.[0]).toBe('follow-ups 12')
})

// Bug it catches: in a narrow view the figures were cut, or spread() dropped them whole beside the weekly limit.
test('in a narrow view the follow-ups figures go on a line of their own under the head, every figure whole', () => {
  const w = 50, l = lines(snapshot(FU), w)
  const at = l.findIndex(x => x.startsWith('weekly limit'))
  expect(l[at]?.endsWith('4 on belt · 2 queued')).toBe(true)
  expect(l[at + 1]).toBe(FIGURES)
  expect(l.every(x => cols(x) <= w)).toBe(true)
  expect(l.find(x => x.startsWith('ON THE BELT'))).toMatch(/^ON THE BELT +bookstore · 4 building · 2 follow-ups$/)
})

// Bug it catches (#2004, review): the pane drew its old count band and went from PICK ORDER to the count of cards
// with no GitHub issue, with no follow-ups figure and no follow-up card to build next.
test('the pane gives the follow-ups figures under its count band and the follow-up cards to build next after PICK ORDER', () => {
  const w = 100, l = pane(snapshot(FU), w)
  const band = l.findIndex(x => x.startsWith('4 ON BELT'))
  expect(l[band + 1]).toBe(FIGURES)
  const at = l.indexOf('· follow-up cards: 2 to build next · 1 held')
  expect(at).toBeGreaterThan(l.findIndex(x => x.startsWith('PICK ORDER')))
  expect(l.slice(at + 1, at + 3)).toEqual([`${'  1 Pinned one.'.padEnd(w - 2)}P2`, `${'  2 The `a b` check fails.'.padEnd(w - 2)}P1`])
})

test('with no follow-up card /units and its pane show none of the follow-up lines', () => {
  const plainSnap = snapshot({ belt: [FU.belt[2]], queue: { next: [FU.queue.next[1]], cards: [FU.queue.cards[7]] } })
  const l = lines(plainSnap, 140)
  expect(l.filter(x => /follow-up/.test(x))).toEqual([])
  expect(l.find(x => x.startsWith('ON THE BELT'))).toMatch(/^ON THE BELT +bookstore · 1 building$/)
  expect(pane(plainSnap, 100).filter(x => /follow-up/.test(x))).toEqual([])
})

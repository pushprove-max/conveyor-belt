// SPDX-License-Identifier: Apache-2.0
import { expect, test } from 'claude-code/testing'
import { boardOf, paneModel, parseFetch, parseLimit, tableText } from './sources'
import type { State } from './sources'
import { plain } from './elements'

// The METRICS lines of /units (#1774): the snapshot's metrics.rates and metrics.projection, and the limit file's
// projection, as two blocks under the head and above NEEDS YOU. The texts fed here are what the fetch prints.

const NOW = Date.UTC(2026, 10, 26, 14, 12, 0)
// 24 hourly buckets whose cards per hour go 0, 1, 2, 3 again and again, the dollars twice those; bucket 5 is idle.
const hourly = Array.from({ length: 24 }, (_, i) => (i === 5 ? { runningHours: 0, cardsPerHour: null, usdPerHour: null, perLandedUsd: null }
  : { runningHours: 1, cardsPerHour: i % 4, usdPerHour: (i % 4) * 2, perLandedUsd: (i % 4) * 2 }))
const H24 = { hours: 24, runningHours: 21, landed: 30, usd: 120, leftOut: 0, estimate: 0, cardsPerHour: 1.43, usdPerHour: 5.71, perLandedUsd: 4,
  totals: { cycleSec: { p50: 4800, p90: 9000 }, firstReviewPass: 0.625, blockRate: 0.04 },
  byStep: { build: { usd: 60 }, review: { usd: 36 }, judge: { usd: 12 }, fix: { usd: 12 } }, buckets: hourly,
  prev: { cardsPerHour: 1.3, usdPerHour: 6, perLandedUsd: 5 } }
// The 7 days: a step left out and one priced as an estimate, no totals, no period before, every day alike.
const D7 = { hours: 168, runningHours: 150, landed: 200, usd: 700, leftOut: 1, estimate: 1, cardsPerHour: 1.33, usdPerHour: 4.67, perLandedUsd: 3.5,
  byStep: { build: { usd: 350 } }, buckets: Array.from({ length: 7 }, () => ({ runningHours: 21, cardsPerHour: 1, usdPerHour: 4, perLandedUsd: 3 })) }
const METRICS = { rates: { h24: H24, d7: D7 }, projection: { queued: 9, queueEmptyHours: 6.3, dayUsdAtMidnight: 140.5 } }
const snapshot = (over: object = {}) => JSON.stringify({
  needsYou: { waiting: [], blocked: [] }, belt: [], queue: { next: [] }, landed: [], health: {}, cost: { today: 84.1 }, ...over,
})
const fetched = (records: [string, string][]) => `paths\t/r/ws\t/r/home\tbookstore\nfast\tnone\nhost\tbuildbox\tssh\t0\n${records.map(r => r.join('\t')).join('\n')}\n`
const LIMIT = parseLimit(JSON.stringify({ limit: { usedPct: 62, resetsAt: '2026-11-29T18:00:00Z' }, projection: { ptsPerHour: 0.31, projectedPct: 85.6, hoursToReset: 76 } }))
const state = (records: [string, string][], limit: State['limit'] = LIMIT): State =>
  ({ now: NOW, ...boardOf(parseFetch(fetched(records))), limit, fast: { state: 'unread' }, research: { state: 'none' } })
const lines = (s: State, w: number) => tableText(s, w).split('\n')
const metricsOf = (l: string[]) => l.filter(x => x.startsWith('METRICS'))

const BLOCK24 = [
  'METRICS  24h · per running hour · 21 of 24 h running · vs previous 24 hours',
  '  cards/h     1.43  ▲ 10%   ▁▃▆█▁ ▆█▁▃▆█▁▃▆█▁▃▆█▁▃▆█',
  '  cost/h     $5.71  ▼ 5%   ▁▃▆█▁ ▆█▁▃▆█▁▃▆█▁▃▆█▁▃▆█',
  '  per card   $4.00  ▼ 20%   ▁▃▆█▁ ▆█▁▃▆█▁▃▆█▁▃▆█▁▃▆█',
  '  30 landed · $120.00 · cycle 1h 20m · first review 62.5% · blocked 4%',
  '  build 50% · review 30% · judge 10% · fix 10% of the cost',
  '  projection  queue empty in about 6h 18m · day spend about $140.50 · weekly limit about 86% at the reset',
]
const BLOCK7 = [
  'METRICS  7d · per running hour · 150 of 168 h running · vs previous 7 days',
  '  cards/h     1.33   ▄▄▄▄▄▄▄',
  '  cost/h    ~$4.67+   ▄▄▄▄▄▄▄',
  '  per card  ~$3.50+   ▄▄▄▄▄▄▄',
  '  200 landed · ~$700.00+ · cycle – · first review – · blocked –',
  '  build 50% · review – · judge – · fix – of the cost',
]

// Bug (#1774): /units showed no rate per running hour, no cost per running hour and no trend. The two blocks come
// under the head and above NEEDS YOU, each with the fixture's figures, its change on the period before and a sparkline
// with a space for the idle bucket; the projection line, with the limit file's projected percent, is in the 24 hours only.
test('/units prints the METRICS lines of the 24 hours and the 7 days under the head and above NEEDS YOU', () => {
  const l = lines(state([['bookstore', snapshot({ metrics: METRICS })]]), 120)
  const at = l.indexOf(BLOCK24[0] as string), needs = l.findIndex(x => x.startsWith('NEEDS YOU'))
  expect(at).toBeGreaterThan(l.findIndex(x => x.startsWith('CONVEYOR')))
  expect(l.slice(at, at + BLOCK24.length + 1 + BLOCK7.length)).toEqual([...BLOCK24, '', ...BLOCK7])
  expect(needs).toBeGreaterThan(at + BLOCK24.length + BLOCK7.length)
  expect(l.filter(x => x.includes('projection'))).toHaveLength(1)
})

// The limit file's projection goes on the line; with no projection there (an older Board), the line leaves the weekly
// limit out, and a window with no running hour says so.
test('the projection line leaves out the weekly limit when the limit file gives no projection', () => {
  const noProj = parseLimit(JSON.stringify({ limit: { usedPct: 62, resetsAt: '2026-11-29T18:00:00Z' } }))
  expect(noProj).toEqual({ pct: 62, resetsAt: Date.UTC(2026, 10, 29, 18) })
  expect(LIMIT?.projectedPct).toBe(85.6)
  const l = lines(state([['bookstore', snapshot({ metrics: METRICS })]], noProj), 120)
  expect(l.filter(x => x.includes('projection'))).toEqual(['  projection  queue empty in about 6h 18m · day spend about $140.50'])
  // Bug: a limit file the Board wrote before the weekly reset still gave its projection after the reset had passed.
  const past = parseLimit(JSON.stringify({ limit: { usedPct: 62, resetsAt: '2026-11-26T14:00:00Z' }, projection: { projectedPct: 85.6 } }))
  const after = lines(state([['bookstore', snapshot({ metrics: METRICS })]], past), 120)
  expect(after.filter(x => x.includes('projection'))).toEqual(['  projection  queue empty in about 6h 18m · day spend about $140.50'])
  const idle = { ...H24, runningHours: 0, cardsPerHour: null, usdPerHour: null, perLandedUsd: null, buckets: [] }
  const none = lines(state([['bookstore', snapshot({ metrics: { rates: { h24: idle, d7: D7 }, projection: { queueEmptyHours: null, dayUsdAtMidnight: null } } })]], null), 120)
  const at = none.indexOf('METRICS  24h · per running hour · 0 of 24 h running · vs previous 24 hours')
  expect(none.slice(at + 1, at + 3)).toEqual(['  no running hours', '  projection  no running hours'])
})

// A sparkline is never cut: where it does not fit beside its figure, it goes on a line of its own. Bug: at 40 columns
// the projection's first figure went beside `projection` and was cut (`queue empty in about 6h 1…`); it now wraps whole.
test('in a narrow view a sparkline and the projection figures go whole on lines of their own', () => {
  const l = lines(state([['bookstore', snapshot({ metrics: METRICS })]]), 40)
  const at = l.indexOf('  cards/h     1.43  ▲ 10%')
  expect(at).toBeGreaterThan(-1)
  expect(l[at + 1]).toBe('    ▁▃▆█▁ ▆█▁▃▆█▁▃▆█▁▃▆█▁▃▆█')
  const p = l.indexOf('  projection')
  expect(l.slice(p, p + 4)).toEqual(['  projection', '  queue empty in about 6h 18m', '  day spend about $140.50', '  weekly limit about 86% at the reset'])
})

// Bug: a cost with a step left out (or priced as an estimate) is only part of the cost, so /units showed a fall
// (`▼ 50%`) that came from the unpriced step. As on the Board, the dollars get no change when either period has one;
// cards/h, which has no price, keeps its change.
test('cost/h and per card get no change on the period before when either period has a step left out', () => {
  const now = { ...H24, leftOut: 1 }, before = { ...H24, prev: { ...H24.prev, leftOut: 1 } }, guess = { ...H24, prev: { ...H24.prev, estimate: 2 } }
  for (const [name, h24] of [['current left out', now], ['previous left out', before], ['previous estimate', guess]] as const) {
    const l = lines(state([['bookstore', snapshot({ metrics: { ...METRICS, rates: { h24, d7: D7 } } })]]), 120)
    const at = l.findIndex(x => x.startsWith('METRICS  24h'))
    expect([name, l.slice(at + 1, at + 4).map(x => /[▲▼=] \d+%/.test(x))]).toEqual([name, [true, false, false]])
  }
})

// With more than one project, each project's blocks carry its name, in the host file's order; a project whose
// snapshot has no rates has none.
test('with two projects, the METRICS lines name the project and leave out the one with no rates', () => {
  const l = lines(state([['bakery', snapshot()], ['bookstore', snapshot({ metrics: METRICS })], ['gadgetlab', snapshot({ metrics: METRICS })]]), 120)
  expect(metricsOf(l).map(x => x.split(' · ')[0])).toEqual(['METRICS bookstore  24h', 'METRICS bookstore  7d', 'METRICS gadgetlab  24h', 'METRICS gadgetlab  7d'])
})

// Bug: a snapshot from an engine with no metrics.rates must show no METRICS lines (and a rates part this view does not
// read, as a missing window, none either); the pane never shows them.
test('no METRICS lines for a snapshot with no metrics.rates, and none in the pane', () => {
  for (const metrics of [undefined, { week: { cards: 3 } }, { rates: { h24: H24 } }, { rates: { h24: H24, d7: { ...D7, buckets: null } } }, { rates: [1] }]) {
    expect(metricsOf(lines(state([['bookstore', snapshot(metrics ? { metrics } : {})]]), 120))).toEqual([])
  }
  const pane = paneModel(state([['bookstore', snapshot({ metrics: METRICS })]]), 100, 0).map(plain)
  expect(pane.filter(x => x.includes('METRICS') || x.includes('cards/h'))).toEqual([])
})

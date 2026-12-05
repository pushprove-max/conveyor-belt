// SPDX-License-Identifier: Apache-2.0
import { expect, test } from 'claude-code/testing'
import { boardOf, paneModel, paneParts, parseFetch, parseLimit, tableText } from './sources'
import type { State } from './sources'
import { plain } from './elements'
import { RATES } from './fixtures/metrics-rates.mjs'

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
  '  previous period · 1.30 cards/h · $6.00 cost/h · $5.00 per card · – h running · – landed · – · cycle – · first review –',
  '  blocked –',
  '  cost by step · build $60.00, 50%, – per card · review $36.00, 30%, – per card · judge $12.00, 10%, – per card',
  '  fix $12.00, 10%, – per card',
  '  by project · bookstore 1.43 cards/h, $5.71 cost/h, $4.00 per card',
  '  projection  queue empty in about 6h 18m · day spend about $140.50 · weekly limit about 86% at the reset',
]
const BLOCK7 = [
  'METRICS  7d · per running hour · 150 of 168 h running · vs previous 7 days',
  '  cards/h     1.33   ▄▄▄▄▄▄▄',
  '  cost/h    ~$4.67+   ▄▄▄▄▄▄▄',
  '  per card  ~$3.50+   ▄▄▄▄▄▄▄',
  '  200 landed · ~$700.00+ · cycle – · first review – · blocked –',
  '  previous period · – cards/h · – cost/h · – per card · – h running · – landed · – · cycle – · first review –',
  '  blocked –',
  '  cost by step · build $350.00, 50%, – per card · review –, –, – per card · judge –, –, – per card',
  '  fix –, –, – per card',
  '  by project · bookstore 1.33 cards/h, ~$4.67+ cost/h, ~$3.50+ per card',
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
  expect(none.slice(at + 1, at + 2)).toEqual(['  no running hours'])
  expect(none.filter(x => x.startsWith('  projection'))).toEqual(['  projection  no running hours'])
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
// cards/h, which has no price, keeps its change. The current estimate case catches a rateBlock that compares a
// period with an estimated price and no unpriced step.
test('cost/h and per card get no change on the period before when either period has a step left out', () => {
  const now = { ...H24, leftOut: 1 }, before = { ...H24, prev: { ...H24.prev, leftOut: 1 } }, guess = { ...H24, prev: { ...H24.prev, estimate: 2 } }
  const nowGuess = { ...H24, estimate: 1 }
  for (const [name, h24] of [['current left out', now], ['current estimate', nowGuess], ['previous left out', before], ['previous estimate', guess]] as const) {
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

// Bug (#2880): the pane's head showed Day spend only, with no per-hour figures as the metrics mockup draws them. The
// head takes the 24 hours' cards and dollars per running hour from metrics.rates, the figures of the METRICS lines
// (1.43 cards/h, $5.71 cost/h in BLOCK24).
const paneTop = (s: State, w: number) => paneParts(s, w, 0).top.map(plain)
const RATE_TEXT = '1.43 / h Cards / running h · $5.71 / h Cost / running h'
test('the pane head shows Cards and Cost per running hour beside Day spend where the head row has room', () => {
  const top = paneTop(state([['bookstore', snapshot({ metrics: METRICS })]]), 100)
  expect(top[0]).toBe(` /units  buildbox${`${RATE_TEXT} · DAY SPEND $84.10`.padStart(100 - 17)}`)
  expect(top.filter(x => x.includes('/ h'))).toHaveLength(1)
})
// Bug: where the head row has no room, the figures must still show, on a line under the head, not cut off the row.
test('the pane head puts the per-hour figures on a line under the head where they do not fit beside Day spend', () => {
  const top = paneTop(state([['bookstore', snapshot({ metrics: METRICS })]]), 60)
  expect(top.slice(0, 2)).toEqual([` /units  buildbox${'DAY SPEND $84.10'.padStart(60 - 17)}`, ` ${RATE_TEXT}`])
})
// Bug: in a 24-column dock a figure wider than the pane must break at its spaces, never be cut.
test('the pane head breaks the per-hour figures at their spaces in a 24-column pane, with no text cut', () => {
  const top = paneTop(state([['bookstore', snapshot({ metrics: METRICS })]]), 24)
  const at = top.findIndex(x => x.startsWith(' 1.43')), end = top.findIndex(x => x.startsWith('─'))
  expect(top.every(x => x.length <= 24)).toBe(true)
  expect(top.slice(at, end).join(' ').split(/[ ·]+/).filter(Boolean)).toEqual(RATE_TEXT.split(/[ ·]+/))
})
// Bug: an idle 24 hours (metrics.jq gives null cards and dollars per hour) must show `–`, not `null` or `$NaN`.
test('the pane head shows – per hour for a 24-hour window with no running hours', () => {
  const idle = { ...H24, runningHours: 0, cardsPerHour: null, usdPerHour: null, perLandedUsd: null, buckets: [] }
  const top = paneTop(state([['bookstore', snapshot({ metrics: { ...METRICS, rates: { h24: idle, d7: D7 } } })]]), 100)
  expect(top[0]?.endsWith('– / h Cards / running h · – / h Cost / running h · DAY SPEND $84.10')).toBe(true)
})
// Bug: with two projects, the figures must say which project they belong to: one line each, led by its name, and
// none for the project with no rates.
test('with two projects with rates, the pane head has a line of figures for each, led by its name', () => {
  const top = paneTop(state([['bakery', snapshot()], ['bookstore', snapshot({ metrics: METRICS })], ['gadgetlab', snapshot({ metrics: { ...METRICS, rates: { h24: D7, d7: D7 } } })]]), 100)
  expect(top.filter(x => x.includes('/ h'))).toEqual([` bookstore · ${RATE_TEXT}`, ' gadgetlab · 1.33 / h Cards / running h · ~$4.67+ / h Cost / running h'])
})
// Bug it catches: on a host of two projects where only bookstore has rates, the head put bookstore's figures beside the
// Day spend of both (`DAY SPEND $168.20`) at 120 columns, as if they were the host's; and with bakery's snapshot not
// read it left out the name bookstore, here and in the METRICS heading (the projects were counted from the snapshots
// read). The figures go on a line of their own, led by bookstore, whether bakery's snapshot was read or not.
test('on a two-project host the one project with rates has a line of its own under the head, led by its name', () => {
  for (const [why, bakery] of [['bakery read', snapshot()], ['bakery not read', 'null']] as const) {
    const s = state([['bakery', bakery], ['bookstore', snapshot({ metrics: METRICS })]])
    const top = paneTop(s, 120)
    expect([top[0]?.includes('/ h'), top.filter(x => x.includes('/ h'))], `${why}: the head row has figures, and the lines with figures`).toEqual([false, [` bookstore · ${RATE_TEXT}`]])
    expect(metricsOf(lines(s, 240))[0], `${why}: the first METRICS heading`).toMatch(/^METRICS bookstore  24h · /)
  }
})
// Bug: a snapshot from an engine with no metrics.rates must show no per-hour figure in the head.
test('the pane head shows no per-hour figure for a snapshot with no metrics.rates', () => {
  expect(paneTop(state([['bookstore', snapshot()]]), 100).filter(x => x.includes('/ h'))).toEqual([])
})

// The Board's parts in /units (#2045), for the fixture the Board's test draws (hooks/fixtures/metrics-rates.mjs): the
// same numbers as its Previous period, Cost by step, Time in each step, By model and By project
// (.claude/scripts/__tests__/dashboard-view.metrics-rates.test.mjs). Bug it catches: /units gave only the rates per
// running hour, with no figure of the period before, no dollars by step, no time in each step, no model and no project.
// bakery has no rates: By project names it with no figures, as the Board does.
const PARTS = /^ {2}(previous period|cost by step|time in each step|by model|by project)\b/
test('the METRICS lines hold the Board\'s Previous period, Cost by step, Time in each step, By model and By project', () => {
  const l = lines(state([['bakery', snapshot()], ['bookstore', snapshot({ metrics: { rates: RATES } })]]), 240)
  const project = '  by project · bakery – cards/h, – cost/h, – per card'
  expect(l.filter(x => PARTS.test(x))).toEqual([
    '  previous period · 0.33 cards/h · $2.33 cost/h · $7.00 per card · 6 h running · 2 landed · $14.00 · cycle 1h 10m · first review 50% · blocked 33.3%',
    '  cost by step · build $12.00, 60%, $3.00 per card · review $4.00, 20%, $1.00 per card · judge $2.00, 10%, $0.50 per card · fix $2.00, 10%, $0.50 per card',
    '  time in each step (median / 90th percentile) · slot wait 2m / 10m · build 15m / 30m · review 8m / 16m · fix 5m / 20m · tests 6m / 12m · landing 1m / 5m · to push 3m / 10m',
    '  by model, per landed card · Opus 4.1 (build, fix) $4.00, 1.5M tokens, 80% · gpt-5-codex (review) $1.00, 400k tokens, 20%',
    `${project} · bookstore 0.50 cards/h, $2.50 cost/h, $5.00 per card`,
    '  previous period · 0.67 cards/h · $3.00 cost/h · $4.50 per card · 36 h running · 24 landed · $108.00 · cycle 50m · first review 60% · blocked 12%',
    '  cost by step · build $72.00, 60%, $2.40 per card · review $24.00, 20%, $0.80 per card · judge $12.00, 10%, $0.40 per card · fix $12.00, 10%, $0.40 per card',
    '  time in each step (median / 90th percentile) · slot wait 3m / 12m · build 20m / 40m · review 10m / 20m · fix 7m / 25m · tests 6m / 15m · landing 2m / 6m · to push 4m / 12m',
    '  by model, per landed card · Opus 4.1 (build, fix) $3.00, 1.2M tokens, 75% · gpt-5-codex (review) $1.00, 300k tokens, 25%',
    `${project} · bookstore 0.75 cards/h, $3.00 cost/h, $4.00 per card`,
  ])
  expect(l.filter(x => x.startsWith('  30 landed') || x.startsWith('  4 landed'))).toEqual([
    '  4 landed · $20.00 · cycle 50m · first review 75% · blocked 20%', '  30 landed · $120.00 · cycle 45m · first review 70% · blocked 9%'])
})

// Bug it catches (#2045): a window with no landed card gave no time in each step, or a time of 0, where the Board and
// the Desktop view say none for the median and the 90th percentile.
// Bug it catches: a window whose dollars are 0 (an idle snapshot gives `usd: 0` and step costs of 0) lost its cost by
// step line, where the Board and the Desktop view show each step's $0.00 with no share.
test('a window that cost nothing keeps its cost by step, with no share', () => {
  const zero = { usd: 0, perLandedUsd: 0 }
  const h24 = { ...RATES.h24, usd: 0, byStep: { build: zero, review: zero, judge: zero, fix: zero } }
  const l = lines(state([['bookstore', snapshot({ metrics: { rates: { ...RATES, h24 } } })]]), 240)
  expect(l.filter(x => x.startsWith('  cost by step'))[0]).toBe('  cost by step · build $0.00, –, $0.00 per card · review $0.00, –, $0.00 per card · judge $0.00, –, $0.00 per card · fix $0.00, –, $0.00 per card')
})

// Bug it catches: by project left out a project whose snapshot was not read, so it gave no sign that a project was
// missing; the Board and the Desktop view keep its row with no figures.
test('by project keeps a project whose snapshot was not read', () => {
  const l = lines(state([['bookstore', snapshot({ metrics: { rates: RATES } })], ['bakery', 'null']]), 240)
  expect(l.filter(x => x.startsWith('  by project'))[0]).toBe('  by project · bookstore 0.50 cards/h, $2.50 cost/h, $5.00 per card · bakery – cards/h, – cost/h, – per card')
})

test('a window with no landed card shows none for the median and the 90th percentile', () => {
  const l = lines(state([['bookstore', snapshot({ metrics: { rates: { ...RATES, h24: { ...RATES.h24, landed: 0 } } } })]]), 240)
  expect(l.filter(x => x.startsWith('  time in each step'))).toEqual(['  time in each step · median none · 90th percentile none',
    '  time in each step (median / 90th percentile) · slot wait 3m / 12m · build 20m / 40m · review 10m / 20m · fix 7m / 25m · tests 6m / 15m · landing 2m / 6m · to push 4m / 12m'])
})

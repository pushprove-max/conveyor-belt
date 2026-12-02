// SPDX-License-Identifier: Apache-2.0
// One record's metrics.rates (conveyor/jq/metrics.jq rates()), h24 and d7 each with the period before it (prev), as
// the snapshot gives them. The Board's Metrics panel test (.claude/scripts/__tests__/dashboard-view.metrics-rates.test.mjs),
// the /units test (hooks/units-metrics.test.tsx) and the Desktop view's test (desktop/units-mcp/view.test.mjs) each
// draw it and check the same figures: 4 cards landed in the 24 hours and 2 in the 24 hours before; 30 in the 7 days
// and 24 in the 7 days before.
const models = (opus, opusTokens, codex, codexTokens) => ({
  'claude-opus-4-1': { usd: opus, tokens: opusTokens, estimate: 0, leftOut: 0, steps: ['build', 'fix'] },
  'gpt-5-codex': { usd: codex, tokens: codexTokens, estimate: 0, leftOut: 0, steps: ['review'] },
})
const bucket = (start, runningHours, cardsPerHour, usdPerHour, perLandedUsd) =>
  ({ start, runningHours, cardsPerHour, usdPerHour, perLandedUsd })

export const RATES = {
  h24: {
    hours: 24, runningHours: 8, landed: 4, usd: 20, leftOut: 0, estimate: 0, cardsPerHour: 0.5, usdPerHour: 2.5, perLandedUsd: 5,
    totals: { cards: 5, landed: 4, blocked: 1, cycleSec: { p50: 3000, p90: 6600 }, firstReviewPass: 0.75, blockRate: 0.2,
      perLanded: { usd: 5, byModel: models(4, 1500000, 1, 400000) } },
    byStep: { build: { usd: 12, perLandedUsd: 3 }, review: { usd: 4, perLandedUsd: 1 }, judge: { usd: 2, perLandedUsd: 0.5 }, fix: { usd: 2, perLandedUsd: 0.5 } },
    stepSec: { slotWait: { p50: 120, p90: 600 }, build: { p50: 900, p90: 1800 }, review: { p50: 480, p90: 960 }, fix: { p50: 300, p90: 1200 },
      tests: { p50: 360, p90: 720 }, landing: { p50: 90, p90: 300 }, toPush: { p50: 180, p90: 600 }, queue: { p50: 3600, p90: 7200 } },
    buckets: [bucket('2026-11-09T05:00:00Z', 4, 0.5, 2.5, 5), bucket('2026-11-09T11:00:00Z', 4, 0.5, 2.5, 5)],
    prev: {
      hours: 24, runningHours: 6, landed: 2, usd: 14, leftOut: 0, estimate: 0, cardsPerHour: 0.333, usdPerHour: 2.3333, perLandedUsd: 7,
      totals: { cards: 3, landed: 2, blocked: 1, cycleSec: { p50: 4200, p90: 8400 }, firstReviewPass: 0.5, blockRate: 0.333 },
      byStep: { build: { usd: 8, perLandedUsd: 4 }, review: { usd: 3, perLandedUsd: 1.5 }, judge: { usd: 1, perLandedUsd: 0.5 }, fix: { usd: 2, perLandedUsd: 1 } },
      buckets: [bucket('2026-11-08T05:00:00Z', 3, 0.33, 2.33, 7), bucket('2026-11-08T11:00:00Z', 3, 0.33, 2.33, 7)],
    },
  },
  d7: {
    hours: 168, runningHours: 40, landed: 30, usd: 120, leftOut: 0, estimate: 0, cardsPerHour: 0.75, usdPerHour: 3, perLandedUsd: 4,
    totals: { cards: 33, landed: 30, blocked: 3, cycleSec: { p50: 2700, p90: 6000 }, firstReviewPass: 0.7, blockRate: 0.09,
      perLanded: { usd: 4, byModel: models(3, 1200000, 1, 300000) } },
    byStep: { build: { usd: 72, perLandedUsd: 2.4 }, review: { usd: 24, perLandedUsd: 0.8 }, judge: { usd: 12, perLandedUsd: 0.4 }, fix: { usd: 12, perLandedUsd: 0.4 } },
    stepSec: { slotWait: { p50: 180, p90: 720 }, build: { p50: 1200, p90: 2400 }, review: { p50: 600, p90: 1200 }, fix: { p50: 420, p90: 1500 },
      tests: { p50: 400, p90: 900 }, landing: { p50: 120, p90: 360 }, toPush: { p50: 240, p90: 720 }, queue: { p50: 5400, p90: 9000 } },
    buckets: [bucket('2026-11-03T05:00:00Z', 20, 0.75, 3, 4), bucket('2026-11-09T05:00:00Z', 20, 0.75, 3, 4)],
    prev: {
      hours: 168, runningHours: 36, landed: 24, usd: 108, leftOut: 0, estimate: 0, cardsPerHour: 0.667, usdPerHour: 3, perLandedUsd: 4.5,
      totals: { cards: 27, landed: 24, blocked: 3, cycleSec: { p50: 3000, p90: 6600 }, firstReviewPass: 0.6, blockRate: 0.12 },
      byStep: { build: { usd: 60, perLandedUsd: 2.5 }, review: { usd: 24, perLandedUsd: 1 }, judge: { usd: 12, perLandedUsd: 0.5 }, fix: { usd: 12, perLandedUsd: 0.5 } },
      buckets: [bucket('2026-10-27T05:00:00Z', 18, 0.67, 3, 4.5), bucket('2026-11-02T05:00:00Z', 18, 0.67, 3, 4.5)],
    },
  },
}

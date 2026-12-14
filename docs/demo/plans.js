// SPDX-License-Identifier: Apache-2.0
// Synthetic Plan workspace fixtures for example/acme-api (served by capture-board.js on /api/plans*).
const PLAN_ID = 'a1b2c3d4e5f6';
const PLAN_MOCKUP_SHA = '1'.repeat(64);
const PLAN_DECISION_SHAS = ['a'.repeat(64), 'b'.repeat(64), 'c'.repeat(64)];
const OPT_HTML_A = `<div style="width:100%;padding:14px 16px;background:#121622;border:1px solid #262e42;border-radius:10px;font-family:system-ui,sans-serif;color:#e8ecf4">
  <div style="display:flex;justify-content:space-between;align-items:center;margin-bottom:12px">
    <span style="font-size:11px;font-weight:700;letter-spacing:.06em;color:#9aa7bd;text-transform:uppercase">Fixed 60s Cadence</span>
    <span style="font-size:10.5px;font-weight:700;padding:2px 8px;border-radius:999px;background:rgba(248,113,113,.16);color:#ff8e85">Thundering herd risk</span>
  </div>
  <div style="display:grid;grid-template-columns:repeat(5,1fr);gap:6px;margin-bottom:14px">
    <div style="background:#1c2336;border:1px solid #2e3954;border-radius:6px;padding:7px 4px;text-align:center"><div style="font-size:10px;color:#8490a6">Try 1</div><div style="font-family:ui-monospace,monospace;font-size:12px;font-weight:700;color:#8fa8ff">1m</div></div>
    <div style="background:#1c2336;border:1px solid #2e3954;border-radius:6px;padding:7px 4px;text-align:center"><div style="font-size:10px;color:#8490a6">Try 2</div><div style="font-family:ui-monospace,monospace;font-size:12px;font-weight:700;color:#8fa8ff">2m</div></div>
    <div style="background:#1c2336;border:1px solid #2e3954;border-radius:6px;padding:7px 4px;text-align:center"><div style="font-size:10px;color:#8490a6">Try 3</div><div style="font-family:ui-monospace,monospace;font-size:12px;font-weight:700;color:#8fa8ff">3m</div></div>
    <div style="background:#1c2336;border:1px solid #2e3954;border-radius:6px;padding:7px 4px;text-align:center"><div style="font-size:10px;color:#8490a6">Try 4</div><div style="font-family:ui-monospace,monospace;font-size:12px;font-weight:700;color:#8fa8ff">4m</div></div>
    <div style="background:#1c2336;border:1px solid #2e3954;border-radius:6px;padding:7px 4px;text-align:center"><div style="font-size:10px;color:#8490a6">Try 5</div><div style="font-family:ui-monospace,monospace;font-size:12px;font-weight:700;color:#ff8e85">5m</div></div>
  </div>
  <svg width="100%" height="58" viewBox="0 0 360 58" style="display:block">
    <line x1="8" y1="50" x2="352" y2="50" stroke="#262e42" stroke-width="1"/>
    <rect x="44" y="10" width="18" height="40" rx="3" fill="#ff8e85" opacity=".82"/>
    <rect x="114" y="10" width="18" height="40" rx="3" fill="#ff8e85" opacity=".82"/>
    <rect x="184" y="10" width="18" height="40" rx="3" fill="#ff8e85" opacity=".82"/>
    <rect x="254" y="10" width="18" height="40" rx="3" fill="#ff8e85" opacity=".82"/>
    <rect x="324" y="10" width="18" height="40" rx="3" fill="#ff8e85" opacity=".82"/>
  </svg>
  <div style="display:flex;justify-content:space-between;font-size:10.5px;color:#8490a6;margin-top:6px"><span>Synchronized spikes on outages</span><span style="font-family:ui-monospace,monospace">Window: 5m</span></div>
</div>`;
const OPT_HTML_B = `<div style="width:100%;padding:14px 16px;background:#121622;border:1px solid #2b6b49;border-radius:10px;font-family:system-ui,sans-serif;color:#e8ecf4">
  <div style="display:flex;justify-content:space-between;align-items:center;margin-bottom:12px">
    <span style="font-size:11px;font-weight:700;letter-spacing:.06em;color:#6be09d;text-transform:uppercase">Exponential + Full Jitter</span>
    <span style="font-size:10.5px;font-weight:700;padding:2px 8px;border-radius:999px;background:rgba(107,224,157,.16);color:#6be09d">Peak load -72%</span>
  </div>
  <svg width="100%" height="96" viewBox="0 0 360 96" style="display:block">
    <path d="M12 78 C72 74, 128 58, 194 40 C248 25, 296 16, 348 12 L348 34 C296 38, 248 48, 194 60 C128 73, 72 82, 12 84 Z" fill="rgba(107,224,157,.16)"/>
    <path d="M12 81 C72 78, 128 65, 194 50 C248 36, 296 27, 348 22" fill="none" stroke="#6be09d" stroke-width="2.5"/>
    <circle cx="28" cy="79" r="4.5" fill="#6be09d"/><circle cx="88" cy="72" r="4.5" fill="#6be09d"/>
    <circle cx="164" cy="56" r="4.5" fill="#6be09d"/><circle cx="250" cy="36" r="4.5" fill="#6be09d"/>
    <circle cx="336" cy="24" r="4.5" fill="#6be09d"/>
    <text x="20" y="94" fill="#8490a6" font-size="10" font-family="ui-monospace,monospace">10s</text>
    <text x="76" y="94" fill="#8490a6" font-size="10" font-family="ui-monospace,monospace">32s</text>
    <text x="148" y="94" fill="#8490a6" font-size="10" font-family="ui-monospace,monospace">1m48s</text>
    <text x="234" y="94" fill="#8490a6" font-size="10" font-family="ui-monospace,monospace">6m10s</text>
    <text x="318" y="94" fill="#8490a6" font-size="10" font-family="ui-monospace,monospace">24m</text>
  </svg>
  <div style="display:flex;justify-content:space-between;font-size:10.5px;color:#9aa7bd;margin-top:8px"><span>Respects <code style="color:#e8ecf4">Retry-After</code> header</span><span style="font-family:ui-monospace,monospace;color:#6be09d">±25% jitter</span></div>
</div>`;
const OPT_HTML_C = `<div style="width:100%;padding:14px 16px;background:#121622;border:1px solid #262e42;border-radius:10px;font-family:system-ui,sans-serif;color:#e8ecf4">
  <div style="display:flex;justify-content:space-between;align-items:center;margin-bottom:12px">
    <span style="font-size:11px;font-weight:700;letter-spacing:.06em;color:#9aa7bd;text-transform:uppercase">Linear Step-Up (+30s)</span>
    <span style="font-size:10.5px;font-weight:700;padding:2px 8px;border-radius:999px;background:rgba(143,168,255,.16);color:#8fa8ff">Predictable SLA</span>
  </div>
  <svg width="100%" height="96" viewBox="0 0 360 96" style="display:block">
    <line x1="8" y1="80" x2="352" y2="80" stroke="#262e42" stroke-width="1"/>
    <rect x="24" y="64" width="44" height="16" rx="4" fill="#8fa8ff" opacity=".6"/>
    <rect x="92" y="52" width="44" height="28" rx="4" fill="#8fa8ff" opacity=".7"/>
    <rect x="160" y="40" width="44" height="40" rx="4" fill="#8fa8ff" opacity=".8"/>
    <rect x="228" y="28" width="44" height="52" rx="4" fill="#8fa8ff" opacity=".9"/>
    <rect x="296" y="16" width="44" height="64" rx="4" fill="#8fa8ff"/>
    <text x="34" y="94" fill="#8490a6" font-size="10" font-family="ui-monospace,monospace">30s</text>
    <text x="102" y="94" fill="#8490a6" font-size="10" font-family="ui-monospace,monospace">60s</text>
    <text x="170" y="94" fill="#8490a6" font-size="10" font-family="ui-monospace,monospace">90s</text>
    <text x="236" y="94" fill="#8490a6" font-size="10" font-family="ui-monospace,monospace">120s</text>
    <text x="304" y="94" fill="#8490a6" font-size="10" font-family="ui-monospace,monospace">150s</text>
  </svg>
  <div style="display:flex;justify-content:space-between;font-size:10.5px;color:#8490a6;margin-top:8px"><span>Deterministic retry intervals</span><span style="font-family:ui-monospace,monospace">Window: 7.5m</span></div>
</div>`;
const OPT_HTML_D = `<div style="width:100%;padding:14px 16px;background:#121622;border:1px solid #262e42;border-radius:10px;font-family:system-ui,sans-serif;color:#e8ecf4">
  <div style="display:flex;justify-content:space-between;align-items:center;margin-bottom:12px">
    <span style="font-size:11px;font-weight:700;letter-spacing:.06em;color:#f4c164;text-transform:uppercase">Per-Endpoint Circuit Breaker</span>
    <span style="font-size:10.5px;font-weight:700;padding:2px 8px;border-radius:999px;background:rgba(244,193,100,.16);color:#f4c164">Stateful</span>
  </div>
  <div style="display:flex;align-items:center;justify-content:space-between;gap:6px;margin:18px 0">
    <div style="flex:1;padding:10px 8px;border-radius:8px;background:rgba(107,224,157,.12);border:1px solid #2b6b49;text-align:center"><div style="font-size:11px;font-weight:700;color:#6be09d">CLOSED</div><div style="font-size:10px;color:#8490a6">normal flow</div></div>
    <span style="color:#8490a6">→</span>
    <div style="flex:1;padding:10px 8px;border-radius:8px;background:rgba(248,113,113,.14);border:1px solid #7f2d2d;text-align:center"><div style="font-size:11px;font-weight:700;color:#ff8e85">OPEN 5m</div><div style="font-size:10px;color:#8490a6">503 &gt; 40%</div></div>
    <span style="color:#8490a6">→</span>
    <div style="flex:1;padding:10px 8px;border-radius:8px;background:rgba(244,193,100,.14);border:1px solid #7c5c1f;text-align:center"><div style="font-size:11px;font-weight:700;color:#f4c164">HALF-OPEN</div><div style="font-size:10px;color:#8490a6">1 probe</div></div>
  </div>
  <div style="display:flex;justify-content:space-between;font-size:10.5px;color:#8490a6;margin-top:10px"><span>Requires Redis health counters</span><span style="font-family:ui-monospace,monospace">Higher ops cost</span></div>
</div>`;

const PLAN_BATCH = [
  {
    at: 1,
    title: 'Webhook retry backoff and dead-letter queue (umbrella)',
    body: '## Goal\nDeliver webhook retries reliably across transient receiver outages without exhausting worker slots.\n\n## Benefit\nCustomer webhook endpoints recover automatically from brief 5xx outages instead of silently dropping billing events.\n\n## Done when\n- Child issues @2 and @3 land and pass `test/webhooks.test.ts`.\n- `GET /webhooks/deliveries` reports attempt count and next retry timestamp.',
    ui: false, mockupLines: null, mockupRanges: null, batchMockup: null, batchMockupSha: null,
    seen: 'none', section: null, approved: true, benefit: 'ok',
  },
  {
    at: 2,
    title: 'Add exponential backoff worker with jitter and Retry-After support',
    body: '## Scope\nUpdate `src/webhooks/deliver.ts` and `src/webhooks/queue.ts` to schedule retries at `min(cap, base * 2^attempt)` with ±25% full jitter, honoring numeric `Retry-After` headers when present.\n\n## Benefit\nSpreads retry traffic smoothly after outages and respects receiver rate limits.\n\n## Done when\n- 5 attempts run across a ~30 min window with deterministic seeded jitter tests.\n- `Retry-After` overrides computed backoff up to the 1 hour cap.',
    ui: false, mockupLines: null, mockupRanges: null, batchMockup: null, batchMockupSha: null,
    seen: 'none', section: null, approved: true, benefit: 'ok',
  },
  {
    at: 3,
    title: 'Persist dead-letter deliveries and expose replay endpoint',
    body: '## Scope\nRecord exhausted deliveries in `webhook_dead_letters` with final HTTP status and response snippet, and add `POST /webhooks/deliveries/:id/replay`.\n\n## Benefit\nOperators can inspect and replay failed deliveries once a receiver recovers.\n\n## Done when\n- Exhausted deliveries transition to `dead_letter` after attempt 5.\n- Replaying resets attempt counter and preserves the original `X-Acme-Event-Id`.',
    ui: false, mockupLines: null, mockupRanges: null, batchMockup: null, batchMockupSha: null,
    seen: 'none', section: null, approved: true, benefit: 'ok',
  },
];

export const PLAN_SHOT_SVG = `<svg xmlns="http://www.w3.org/2000/svg" width="640" height="360" viewBox="0 0 640 360">
  <rect width="640" height="360" rx="14" fill="#0f131d"/>
  <rect x="16" y="16" width="608" height="328" rx="10" fill="#151b29" stroke="#263046" stroke-width="1.5"/>
  <text x="36" y="50" fill="#e8ecf4" font-family="system-ui,sans-serif" font-size="16" font-weight="700">Webhook Delivery Log · example/acme-api</text>
  <rect x="478" y="32" width="126" height="26" rx="13" fill="rgba(107,224,157,.16)" stroke="#2b6b49"/>
  <text x="541" y="49" text-anchor="middle" fill="#6be09d" font-family="ui-monospace,monospace" font-size="11" font-weight="700">Backoff: ±25%</text>
  <g font-family="ui-monospace,monospace" font-size="12">
    <rect x="36" y="74" width="568" height="44" rx="6" fill="#1b2335"/>
    <text x="52" y="101" fill="#6be09d">200 OK</text>
    <text x="130" y="101" fill="#e8ecf4">invoice.paid · evt_94a2</text>
    <text x="415" y="101" fill="#8490a6">attempt 1/5</text>
    <text x="530" y="101" fill="#6be09d">142 ms</text>
    <rect x="36" y="130" width="568" height="44" rx="6" fill="#1b2335"/>
    <text x="52" y="157" fill="#f4c164">503 RETRY</text>
    <text x="130" y="157" fill="#e8ecf4">order.created · evt_94a5</text>
    <text x="415" y="157" fill="#f4c164">next in 1m 48s</text>
    <text x="530" y="157" fill="#8490a6">try 3/5</text>
    <rect x="36" y="186" width="568" height="44" rx="6" fill="#1b2335"/>
    <text x="52" y="213" fill="#ff8e85">DLQ</text>
    <text x="130" y="213" fill="#e8ecf4">customer.updated · evt_93f1</text>
    <text x="415" y="213" fill="#ff8e85">exhausted</text>
    <rect x="522" y="196" width="68" height="24" rx="5" fill="#2a4fcf"/>
    <text x="556" y="212" text-anchor="middle" fill="#fff" font-size="11">Replay</text>
  </g>
  <path d="M40 310 C130 302, 220 282, 340 264 C440 250, 520 245, 600 240" fill="none" stroke="#8fa8ff" stroke-width="2.5"/>
  <text x="40" y="330" fill="#8490a6" font-family="system-ui,sans-serif" font-size="11">Reference screenshot · retry timeline &amp; dead-letter replay controls</text>
</svg>`;

export function plansFixture(wallStart = Date.now()) {
  const ago = (min) => new Date(wallStart - min * 60000).toISOString().replace(/\.\d{3}Z$/, 'Z');
  const mainPlan = {
    id: PLAN_ID,
    name: 'Add webhook retry backoff',
    description: 'Exponential retry schedule with full jitter, Retry-After support, and replayable dead-letter storage for failed webhook deliveries.',
    state: 'done',
    planRev: 4,
    run: 3,
    cli: 'claude',
    model: 'claude-opus-5-5',
    effort: 'high',
    spent: 1.42,
    planusd: 8.0,
    runUsd: 0.47,
    seatsMax: 2,
    created: ago(95),
    updated: ago(14),
    batchFresh: true,
    frozen: false,
    filing: null,
    saved: { decision: true, mockup: true, review: true, filed: false },
    shots: [{ id: 's1', name: 'webhook-delivery-log.svg' }],
    mockups: [{ name: 'v1', sha256: PLAN_MOCKUP_SHA }],
    decisionNames: ['backoff-schedule', 'dlq-handling', 'signature-rotation'],
    decisionShas: PLAN_DECISION_SHAS,
    decisions: [
      {
        id: 'D1',
        title: 'Choose retry backoff schedule for failed webhooks',
        summary: 'Pick how acme-api spaces retries when a customer webhook receiver returns 5xx or times out.',
        category: 'Technical',
        recommended: 'B',
        chosen: 'B',
        options: [
          {
            id: 'A', name: 'Fixed-Interval Retries', visual: 'table', visualHtml: OPT_HTML_A,
            summary: 'Retry every 60 seconds for 5 attempts with no jitter.',
            worksWellWhen: ['Receiver outages last under 2 minutes', 'Simple cron sweep is already in place'],
            watchOutFor: ['Synchronized retry bursts amplify outages', 'Ignores receiver Retry-After hints'],
          },
          {
            id: 'B', name: 'Exponential Backoff + Full Jitter', visual: 'swim', visualHtml: OPT_HTML_B,
            summary: 'Double the delay per attempt (10s → 24m) with ±25% random jitter and Retry-After support.',
            worksWellWhen: ['Hundreds of webhooks fail during one outage', 'Receivers enforce strict rate limits'],
            watchOutFor: ['Slightly harder to predict exact retry timestamp without logging next_attempt_at'],
          },
          {
            id: 'C', name: 'Linear Step-Up Queue', visual: 'grid', visualHtml: OPT_HTML_C,
            summary: 'Increase delay by a fixed +30s each attempt (30s, 60s, 90s, 120s, 150s).',
            worksWellWhen: ['Predictable 7.5 min total delivery SLA matters', 'Debugging retry order in logs'],
            watchOutFor: ['Too aggressive for 15-minute deploys', 'Still clusters retries across endpoints'],
          },
          {
            id: 'D', name: 'Adaptive Circuit Breaker', visual: 'split', visualHtml: OPT_HTML_D,
            summary: 'Track per-endpoint 5xx ratios and pause all deliveries for 5m when failures exceed 40%.',
            worksWellWhen: ['Multi-tenant fan-out has noisy broken endpoints'],
            watchOutFor: ['Requires shared Redis state across workers', 'More moving parts than #44 needs now'],
          },
        ],
        comparison: [
          ['Outage protection', 'Poor (synchronized bursts)', 'Strong (spreads load 72%)', 'Moderate', 'Strong (pauses endpoint)'],
          ['Total retry window', '5 minutes', '~30 minutes', '7.5 minutes', 'Dynamic'],
          ['Retry-After support', 'No', 'Yes (clamped to 1h)', 'Optional', 'Yes'],
          ['Implementation scope', 'Low (1 file)', 'Low–Medium (2 files)', 'Low (1 file)', 'High (Redis + state machine)'],
        ],
      },
      {
        id: 'D2',
        title: 'Dead-letter persistence and operator replay',
        summary: 'Decide where exhausted webhook deliveries go after attempt 5 and how operators replay them.',
        category: 'Information Architecture',
        recommended: 'A',
        chosen: 'A',
        options: [
          { id: 'A', name: 'Postgres dead_letter table + Replay API', visual: 'table', visualHtml: '', summary: 'Store failed payloads in webhook_dead_letters with POST /webhooks/deliveries/:id/replay.', worksWellWhen: ['Existing Postgres pool is already used'], watchOutFor: ['Add 30-day retention sweep'] },
          { id: 'B', name: 'Log-only dead letters', visual: 'grid', visualHtml: '', summary: 'Emit structured JSON logs with no replay endpoint.', worksWellWhen: ['Events are purely informational'], watchOutFor: ['Operators cannot replay billing events'] },
        ],
        comparison: [['Replayable', 'Yes (1 API call)', 'No (manual re-emit)']],
      },
      {
        id: 'D3',
        title: 'Preserve event ID and signature across retries',
        summary: 'Keep the same X-Acme-Event-Id across retries while re-signing timestamps for replay protection.',
        category: 'Technical',
        recommended: 'A',
        chosen: 'A',
        options: [
          { id: 'A', name: 'Stable Event-Id + fresh timestamp signature', visual: 'split', visualHtml: '', summary: 'Receivers deduplicate on X-Acme-Event-Id while fresh timestamps pass 5-minute replay windows.', worksWellWhen: ['Receivers validate signature timestamps'], watchOutFor: ['Must re-compute HMAC per attempt'] },
          { id: 'B', name: 'Reuse initial signed payload verbatim', visual: 'table', visualHtml: '', summary: 'Send identical headers on every retry.', worksWellWhen: ['Receivers do not check timestamp skew'], watchOutFor: ['Retries past 5m fail signature checks'] },
        ],
        comparison: [['Passes 5m skew checks', 'Yes', 'No']],
      },
    ],
    batch: PLAN_BATCH,
    round: {
      round: 1,
      state: 'done',
      key: { planRev: 4 },
      stale: false,
      seats: [{ seat: 1, role: 'reviewer', cli: 'codex', model: 'gpt-6.1-sol', effort: 'high', lens: 'general', status: 'ok' }],
      findings: [
        {
          id: 'F1',
          seat: 1,
          severity: 'P1',
          title: 'Cap concurrent retries per failing endpoint',
          detail: 'If one receiver stays 503 for 20 minutes, exponential retries still occupy worker slots across burst events. Limit each endpoint to 2 in-flight retries in @2.',
          quotes: [{ artifact: 'decision/batch', anchor: 'Add exponential backoff worker with jitter' }],
          decided: 0,
        },
        {
          id: 'F2',
          seat: 1,
          severity: 'P2',
          title: 'Send X-Acme-Attempt header on every delivery',
          detail: 'Receivers debugging retries benefit from a 1-based attempt number alongside X-Acme-Event-Id in @2 and @3.',
          quotes: [{ artifact: 'decision/batch', anchor: 'Persist dead-letter deliveries and expose replay endpoint' }],
          decided: 0,
        },
      ],
      decisionIds: { 'backoff-schedule': 'D1', 'dlq-handling': 'D2', 'signature-rotation': 'D3' },
      manifest: [
        { artifact: 'decision/backoff-schedule', sha256: PLAN_DECISION_SHAS[0] },
        { artifact: 'decision/dlq-handling', sha256: PLAN_DECISION_SHAS[1] },
        { artifact: 'decision/signature-rotation', sha256: PLAN_DECISION_SHAS[2] },
      ],
    },
  };
  const plan2 = {
    id: 'b2c3d4e5f6a1',
    name: 'Cache product search results',
    issueNum: 45,
    description: 'Add short-lived LRU response caching for GET /products/search with invalidation on catalog updates.',
    state: 'done',
    planRev: 2,
    run: 2,
    cli: 'claude',
    model: 'claude-sonnet-5-5',
    effort: 'high',
    spent: 0.68,
    planusd: 8.0,
    runUsd: 0.34,
    seatsMax: 2,
    created: ago(210),
    updated: ago(58),
    batchFresh: false,
    frozen: false,
    filing: null,
    saved: { decision: false, mockup: false, review: false, filed: false },
    shots: [{ id: 's1', name: 'search-latency.svg' }],
    mockups: [],
    decisionNames: ['cache-store', 'invalidation', 'ttl-policy'],
    decisionShas: ['d'.repeat(64), 'e'.repeat(64), 'f'.repeat(64)],
    decisions: [
      { id: 'D1', title: 'Cache backing store', summary: '', category: 'Technical', recommended: 'A', chosen: 'A',
        options: [{ id: 'A', name: 'In-process LRU', visual: 'grid', summary: '', pros: '', cons: '' }, { id: 'B', name: 'Redis cluster', visual: 'split', summary: '', pros: '', cons: '' }], comparison: [] },
      { id: 'D2', title: 'Catalog invalidation trigger', summary: '', category: 'Technical', recommended: 'A', chosen: 'A',
        options: [{ id: 'A', name: 'Event-driven purge', visual: 'swim', summary: '', pros: '', cons: '' }, { id: 'B', name: 'TTL expiry only', visual: 'table', summary: '', pros: '', cons: '' }], comparison: [] },
      { id: 'D3', title: 'Stale-while-revalidate window', summary: '', category: 'Technical', recommended: 'A', chosen: '',
        options: [{ id: 'A', name: '30s stale grace', visual: 'grid', summary: '', pros: '', cons: '' }, { id: 'B', name: 'Hard expiry', visual: 'table', summary: '', pros: '', cons: '' }], comparison: [] },
    ],
    batch: null,
    round: null,
  };
  const plan3 = {
    id: 'c3d4e5f6a1b2',
    name: 'Idempotency key middleware for /payments',
    issueNum: 47,
    description: 'Validate Idempotency-Key headers on POST /payments and return cached responses for matching payload hashes.',
    state: 'done',
    planRev: 1,
    run: 1,
    cli: 'antigravity',
    model: 'gemini-3.1-pro',
    effort: 'high',
    spent: 0.31,
    planusd: 8.0,
    runUsd: 0.31,
    seatsMax: 2,
    created: ago(420),
    updated: ago(190),
    batchFresh: false,
    frozen: false,
    filing: null,
    saved: { decision: false, mockup: false, review: false, filed: false },
    shots: [],
    mockups: [],
    decisionNames: ['key-scope', 'conflict-code'],
    decisionShas: ['2'.repeat(64), '3'.repeat(64)],
    decisions: [
      { id: 'D1', title: 'Key uniqueness scope', summary: '', category: 'Technical', recommended: 'A', chosen: 'A',
        options: [{ id: 'A', name: 'Account + Key', visual: 'table', summary: '', pros: '', cons: '' }, { id: 'B', name: 'Global Key', visual: 'grid', summary: '', pros: '', cons: '' }], comparison: [] },
      { id: 'D2', title: 'Payload mismatch response', summary: '', category: 'Technical', recommended: 'A', chosen: '',
        options: [{ id: 'A', name: '422 Unprocessable', visual: 'table', summary: '', pros: '', cons: '' }, { id: 'B', name: '409 Conflict', visual: 'table', summary: '', pros: '', cons: '' }], comparison: [] },
    ],
    batch: null,
    round: null,
  };
  const archivedPlan = {
    id: 'd4e5f6a1b2c3',
    name: 'Cursor pagination for /orders',
    description: 'Replace offset pagination on GET /orders with signed keyset cursors.',
    state: 'done',
    planRev: 3,
    run: 2,
    cli: 'claude',
    model: 'claude-opus-5-5',
    effort: 'high',
    spent: 1.15,
    planusd: 8.0,
    runUsd: 0.58,
    seatsMax: 2,
    created: ago(1440),
    updated: ago(960),
    archivedAt: ago(720),
    batchFresh: true,
    frozen: true,
    filing: null,
    saved: { decision: true, mockup: false, review: true, filed: true },
    shots: [],
    mockups: [],
    decisionNames: [],
    decisionShas: [],
    decisions: [],
    batch: null,
    round: null,
  };
  return [mainPlan, plan2, plan3, archivedPlan];
}

export const PLAN_DRAFTS = {
  [PLAN_ID]: {
    rev: 4,
    mockup: null,
    markdown: `## Overview\nAdd resilient retry delivery to \`src/webhooks/deliver.ts\` and \`src/webhooks/queue.ts\` using exponential backoff with ±25% full jitter, honoring numeric \`Retry-After\` headers.\n\n## Architecture\n- **Backoff schedule**: 5 attempts (` + '`10s`, `32s`, `1m 48s`, `6m 10s`, `24m`' + `), capped at 1 hour when \`Retry-After\` is supplied.\n- **Signing**: Keep \`X-Acme-Event-Id\` stable across attempts and re-sign \`X-Acme-Signature-256\` with a fresh timestamp.\n- **Dead-letter queue**: Persist exhausted deliveries in \`webhook_dead_letters\` with one-click replay via \`POST /webhooks/deliveries/:id/replay\`.`,
    issues: PLAN_BATCH.map(({ title, body }) => ({ title, body })),
  },
};

export const PLAN_TALK = {
  [PLAN_ID]: {
    messages: [
      { role: 'user', text: 'Design exponential retry backoff and dead-letter replay for failed webhooks.' },
      { role: 'assistant', text: 'Proposed 4 backoff schedules with visual previews and drafted 3 issues.', usd: 0.47 },
    ],
  },
};

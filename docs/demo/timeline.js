// SPDX-License-Identifier: Apache-2.0
// The demo's mock timeline: what the Board shows for an invented project, example/acme-api, while its cards advance
// on a clock. Nothing here is read from a real Conveyor, a real repository or a real machine: the issues, the host
// name and every figure are made up. capture-board.js serves snapshot(t) to the real Board page (.claude/dashboard)
// as its feed, and applies the page's control actions with act(); the snapshot has the shape dashboard.sh writes
// ({updatedAt, panels}, one part per panel).
//
// t is the story clock in seconds. One story second stands for SCALE seconds of a real card's time, so the times the
// Board prints (in step for 2 min, took 6 min) look like a real day's while the cards move in a few seconds.
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

// The kinds of Needs you, as dashboard.sh gives them: the Needs you panel lists only the kinds named here.
const NEEDS_KINDS = JSON.parse(fs.readFileSync(path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..', '..', '.claude', 'scripts', 'dashboard_needs.json'), 'utf8'));
export const REPO = 'acme-api';
export const URL = 'https://github.com/example/acme-api';
const SCALE = 30;
const HOST = 'acme-build';

// The issues. #41, #42 and #43 are the three filed in the demo's GitHub beat.
export const ISSUES = {
  38: 'Validate signup emails',
  39: 'Paginate /invoices',
  41: 'Rate-limit the login endpoint',
  42: 'Add cursor pagination to /orders',
  43: 'Return 404 for unknown customers',
  44: 'Retry failed webhook deliveries',
  45: 'Cache product search results',
  46: 'Log slow database queries',
  47: 'Add an idempotency key to POST /payments',
};

// Each card's steps: [story second it began, step]. A step is build, review<n>, fix<n>, tests, landing, push or
// landed; findings: the counts of each review round. #41 is the card the detail beat follows: review 1 finds a P1,
// the fix round runs, review 2 is clean, it lands. #44 is blocked from the start until the owner retries it.
const CARDS = [
  { issue: 42, steps: [[-14, 'build'], [-8, 'review1'], [-1, 'tests'], [2, 'landing'], [3.5, 'push'], [5, 'landed']], findings: { 1: [0, 0, 0, 0] }, sha: '4f2c9e1' },
  { issue: 41, steps: [[-6, 'build'], [1, 'review1'], [4.5, 'fix1'], [8, 'review2'], [10.5, 'tests'], [12.5, 'landing'], [14, 'push'], [15.5, 'landed']],
    findings: { 1: [0, 1, 1, 0], 2: [0, 0, 0, 0] }, sha: 'b81d07a', action: 'Read: src/routes/auth.ts' },
  { issue: 0, card: 'c20261115T090039-acme-api-p2', name: 'Split part of #39', part: { n: 2, of: 4 }, parent: 39,
    title: 'Add cursor query helper for /invoices', steps: [[-3, 'build'], [4, 'review1'], [8, 'tests'], [13, 'landing'], [15, 'push'], [17, 'landed']],
    findings: { 1: [0, 0, 0, 0] }, sha: '6a4d21e', action: 'Bash: npm test -- test/invoices.test.ts' },
  { issue: 0, card: 'c20261115T090039-acme-api-p3', name: 'Split part of #39', part: { n: 3, of: 4 }, parent: 39,
    title: 'Serialize next_cursor metadata in /invoices', steps: [[2, 'build'], [11.5, 'review1'], [14.5, 'tests'], [16.5, 'landing'], [17.5, 'push'], [19, 'landed']],
    findings: { 1: [0, 0, 0, 0] }, sha: '7e19c3b', action: 'Edit: src/routes/invoices.ts' },
  { issue: 43, steps: [[9.5, 'build'], [10.2, 'review1'], [11, 'tests'], [14, 'landing'], [16, 'push'], [17.5, 'landed']], findings: { 1: [0, 0, 0, 0] }, sha: '9ce3a52' },
];
const QUEUE = [45, 46, 47];
// The README's Belt 3D GIF (capture-board.js, belt3d): the story seconds from to to, in which #41 goes from Review
// back to Fix, #44 stays blocked and #42 and #41 land. At story second click.at, in #41's fix round and once #42's
// lane has gone (a lane moving under the pointer takes the click to another card), the pointer clicks #41's lane and
// its details stay open for openSec wall seconds.
export const BELT3D = { from: 0, to: 16, speed: 1.2, click: { issue: 41, at: 6.5, openSec: 3 } };
const LANDED_BEFORE = [{ issue: 39, ago: 3 * 3600, sha: '1d7e6b0' }, { issue: 38, ago: 5 * 3600, sha: 'e05a4c3' }];
const STEP_INDEX = { build: 0, review: 1, fix: 2, tests: 3, landing: 4, push: 5 };
const LABEL = { build: 'building', tests: 'tests', landing: 'landing', push: 'pushing' };

// The Tests page: the project's test files, as testspart() gives them. Two are slower than usual (orders: #42's
// pagination made it slower), one is flaky, the rest are fine. runs: [CPU s, clock s, issue,
// hours ago], newest first.
export const TEST_FILES = [
  { file: 'test/orders.test.ts', cpu: 9.4, median: 8, change: 0.18, slower: true, runs: [[9.4, 10.6, 42, 1], [7.9, 8.8, 39, 3], [7.8, 8.9, 38, 5]] },
  { file: 'test/payments.test.ts', cpu: 5.2, median: 5.1, change: 0.02, runs: [[5.2, 6.1, 42, 1], [5.1, 5.9, 39, 3]] },
  { file: 'test/search.test.ts', cpu: 4.1, median: 2.6, change: 0.58, slower: true, runs: [[4.1, 4.7, 42, 1], [3.9, 4.4, 39, 3], [2.6, 3.1, 38, 5]] },
  { file: 'test/auth.test.ts', cpu: 3.6, median: 3.5, change: 0.03, runs: [[3.6, 4.2, 42, 1], [3.5, 4, 39, 3]] },
  { file: 'test/webhooks.test.ts', cpu: 3, median: 3.1, change: -0.03, flaky: 2, runs: [[3, 3.8, 42, 1], [3.2, 3.9, 39, 3]] },
  { file: 'test/customers.test.ts', cpu: 2.4, median: 2.4, change: 0, runs: [[2.4, 2.9, 42, 1], [2.4, 2.8, 39, 3]] },
  { file: 'test/invoices.test.ts', cpu: 2, median: 2.1, change: -0.05, runs: [[2, 2.4, 42, 1], [2.1, 2.5, 39, 3]] },
  { file: 'test/customers-lookup.test.ts', cpu: 1.6, median: 1.6, change: 0, runs: [[1.6, 2, 42, 1], [1.6, 1.9, 39, 3]] },
];
// The answers of the two test actions the Tests beat runs: Explain the slowdown on orders, slower than usual, Judge
// this test on a second file. Each runs for ACTION_SEC story seconds, then shows its answer.
export const TEST_ANSWERS = {
  explain: { file: 'test/orders.test.ts', verdict: null, text: 'test/orders.test.ts went from 7.9 to 9.4 CPU s with #42 (Add cursor pagination to /orders), commit 4f2c9e1.\n'
    + 'Its new cases seed 5,000 orders in beforeEach, once for each of its 12 cases.\n'
    + 'Seed them once in beforeAll, or seed 60: no case reads more than 3 pages of 20.\n' },
  judge: { file: 'test/customers-lookup.test.ts', verdict: 'merge', text: 'It tests GET /customers/:id, as test/customers.test.ts does, and starts a server of its own.\n'
    + 'Only its 404 case is not in test/customers.test.ts. Move that case there and delete this file: one server start less, about 1.2 CPU s a run.\n'
    + 'VERDICT: merge\n' },
};
const ACTION_SEC = 2.5;
const TESTS_MODEL = { cli: 'claude', model: 'claude-sonnet-5-6', effort: 'high' };

const counts = (a) => (a ? { P0: a[0], P1: a[1], P2: a[2], P3: a[3] } : null);
const issueUrl = (n) => `${URL}/issues/${n}`;
const cardId = (n) => `c20261115T0900${String(n).padStart(2, '0')}-${REPO}-${n}`;

// The engine's default control record (conveyor/lib/control-defaults.json): it has every field the Rules pages read.
const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..', '..');
const CONTROL_DEFAULTS = JSON.parse(fs.readFileSync(path.join(ROOT, 'conveyor', 'lib', 'control-defaults.json'), 'utf8'));
// The pack schema's default split limits (conveyor/schema/pack.schema.json), so the demo never drifts from the engine.
const SPLIT_PROPS = JSON.parse(fs.readFileSync(path.join(ROOT, 'conveyor', 'schema', 'pack.schema.json'), 'utf8')).properties.split.properties;
const PACK_SPLIT = Object.fromEntries(['doneWhen', 'files', 'areas', 'chars', 'partFiles'].map((k) => [k, { n: SPLIT_PROPS[k].default, from: 'default', default: SPLIT_PROPS[k].default }]));
const EFFORTS = ['low', 'medium', 'high', 'xhigh', 'max'];
// What the Rules part carries beside the control record (dashboard_panels.sh rulesOf; snapmain.py out()).
const PACK = {
  repoUrl: URL, host: HOST, accounts: [], packLandAs: null, packPrMerge: null, pushCheck: true, lintCommands: null, presets: null,
  packReviews: { max: 3, min: 1, minorStop: true },
  reviewStops: { go: 34, newP2: 9, maxReviews: 3, repeat: 2, other: 2 }, // the last 50 cards
  packPick: {
    lists: {
      builder: { 'claude-sonnet-5-6': { min: 'medium', max: 'high' }, 'claude-opus-5-6': { min: 'high' }, 'gemini-3.1-pro': { min: 'medium', max: 'high' } },
      reviewer: { 'gpt-6.2-sol': { min: 'high' }, 'claude-opus-5-6': {} },
      judge: { 'claude-opus-5-6': { min: 'medium' } },
    },
    efforts: { claude: EFFORTS, codex: ['low', 'medium', 'high', 'xhigh'], antigravity: ['low', 'medium', 'high'] },
  },
  packSplit: PACK_SPLIT,
  standing: ['asked-fix', 'review-followup', 'fixed-block'],
  serena: { installed: true, path: '/usr/local/bin/serena', version: '0.9.1' },
  cores: { reserved: [0, 1], slots: 6 },
};

// The Declined part (dashboard_panels.sh, declined): the review findings not built, as the declined list holds them
// (declinedadd.sh), and the self-heals list (heals, conveyor/pylib/snapshot/heals.py). A line of the story (at: the
// story second its review ended) shows from then on; one from before it is hours ago (ago). n and more: the judge's
// numbers of the review's findings, this one and the others.
const DECLINED = [
  { id: 'd41a7c2e90b3', issue: 41, at: 4.5, by: 'judge', n: 3,
    finding: '[P2] src/routes/auth.ts:34 The login limiter keys on req.ip, so every client behind the load balancer shares one limit. Proof: two users logging in through the balancer both count against the same 5 tries.',
    why: 'cannot happen: F3 reads req.ip as the balancer\'s address, but src/app.ts:12 sets trust proxy, so req.ip is the client\'s address from X-Forwarded-For.',
    more: [[1, '[P1] src/routes/auth.ts:51 A failed login with an unknown email is not counted, so the limit never stops a guessing run on new emails. Proof: 50 tries with 50 made-up emails all get 401, none 429.'],
      [2, '[P2] src/routes/auth.ts:66 The 429 answer has no Retry-After header. Proof: test/auth.test.ts:88 reads only the status.']] },
  { id: 'd43e18b6f2c4', issue: 43, at: 11, by: 'judge', n: 1,
    finding: '[P3] src/routes/customers.ts:27 GET /customers/:id answers 404 for an id that is not a UUID; a malformed id should be 400.',
    why: 'not this change: F1 asks for a new rule for malformed ids; #43 asks for 404 for every unknown customer, which the change does.', more: [] },
  { id: 'd42c5f03a7e1', issue: 42, at: -1, by: 'code',
    finding: 'Hollow case of the test file test/orders.test.ts: returns an empty page past the last cursor',
    why: 'the judge\'s hollow check found it in a case the issue did not name and the change did not touch, so it does not block the card' },
  { id: 'd39b2d71e4f8', issue: 39, ago: 3.4, by: 'judge', n: 2,
    finding: '[P2] src/routes/invoices.ts:58 Each page runs a second COUNT(*) for its total. Proof: GET /invoices?cursor=… logs two queries.',
    why: 'rare case: F2 adds about 3 ms on the largest account (4,000 invoices), and the issue sets no time limit for a page.',
    more: [[1, '[P1] src/routes/invoices.ts:44 The cursor is not checked, so a cursor of another account reads its invoices. Proof: a cursor from account A on account B returns A\'s next page.']] },
  { id: 'd38f6a90c1d5', issue: 38, ago: 5.4, by: 'judge', n: 1,
    finding: '[P3] src/routes/signup.ts:19 The email check accepts an address that ends with a dot.',
    why: 'claim wrong: src/lib/email.ts:8 removes a trailing dot before the check, and test/signup.test.ts:44 covers it.', more: [] },
];
// The self-heals list: an entry is age days old (its time), seen again sightings times, last seen days ago. An entry
// leaves after HEAL_DAYS days unseen (rules.healsdays). Its heal is the tag the snapshot carries (healof(), heals.py).
const HEAL_DAYS = 30;
const HEALS = [
  { id: 'h1c42e07b9a3', issue: 42, area: 'area:routes', effect: 'self-heals', heal: 'again', age: 0.005,
    finding: '[P2] src/routes/orders.ts:112 The next cursor is made before soft-deleted orders are removed, so a page can hold 19 rows. Proof: delete one order of the first 20, then GET /orders.',
    why: 'The client asks for the next page again and gets the row there; no order is lost.' },
  { id: 'h2b39d1f6c08', issue: 39, area: 'area:routes', effect: 'self-heals', heal: 'text', age: 0.14,
    finding: '[P3] src/routes/invoices.ts:41 The error for a big page size says "at most 50" while the cap is 100.',
    why: 'Only the message is wrong: the cap of 100 works, and a client that sends 100 gets 100.' },
  { id: 'h3a27c5e81d4', issue: 27, area: 'area:routes', effect: 'cleanup', heal: 'docs', age: 12,
    finding: '[P3] src/routes/customers.ts:30 The comment above findCustomer says it returns null for an unknown id; it throws NotFoundError.',
    why: 'Cleanup: the comment is wrong and the code is right; fixing it changes nothing the route does.' },
  { id: 'h4d19f8a2b67', issue: 19, area: 'area:routes', effect: 'self-heals', heal: 'wait', age: 25,
    finding: '[P3] src/routes/search.ts:22 The first search after a deploy takes 2 s, over the client\'s 1.5 s limit, while the cache is cold.',
    why: 'The client waits and sends the search again; the second request reads the warm cache.' },
  { id: 'h5e33b6c0f12', issue: 33, area: 'area:db', effect: 'self-heals', heal: 'again', age: 6, sightings: 3, seen: 1,
    finding: '[P2] src/db/pool.ts:48 A connection the database closed is handed out once before the health check removes it.',
    why: 'The query fails once and the request runs again on a fresh connection (src/db/retry.ts:15).' },
  { id: 'h6f33a9d4e25', issue: 33, area: 'area:db', effect: 'self-heals', heal: 'extra', age: 9,
    finding: '[P3] src/db/migrate.ts:73 Each migration logs its name twice.', why: 'One extra log line a migration; no migration runs twice.' },
  { id: 'h7a12e5b8c39', issue: 12, area: 'area:db', effect: 'already guarded', age: 27,
    finding: '[P2] src/db/orders.ts:140 An order total can be read before its line items are written.',
    why: 'Already guarded: the totals are read in the same transaction as the line items (src/db/tx.ts:22).' },
  { id: 'h8b44c2d7e91', issue: 44, area: 'area:webhooks', effect: 'self-heals', heal: 'again', age: 0.01,
    finding: '[P2] src/webhooks/deliver.ts:91 A delivery that takes 10.2 s is marked failed at 10 s although the receiver got it.',
    why: 'The next retry sends the event again and the receiver drops the copy by its event id.' },
  { id: 'h9c27f1e3a56', issue: 27, area: 'area:webhooks', effect: 'cleanup', heal: 'docs', age: 15, sightings: 1, seen: 3,
    finding: '[P3] src/webhooks/sign.ts:18 The comment names the header X-Acme-Signature; the code sends x-acme-signature-256.',
    why: 'Cleanup: only the comment is wrong; the code sends the header the receivers check.' },
  { id: 'ha019d6b4c72', issue: 19, area: 'area:webhooks', effect: 'self-heals', heal: 'wait', age: 20,
    finding: '[P3] src/webhooks/queue.ts:55 A delivery queued during a restart is not sent until the next 60 s sweep.',
    why: 'The delivery waits for the next sweep, at most 60 s later, and is sent then.' },
];
const HEAL_DOCS = [
  { id: 'hb139e2f5d08', issue: 39, area: 'area:docs', effect: 'docs drift', heal: 'docs', age: 0.12,
    finding: '[P3] docs/api.md:120 The guide says GET /invoices returns every invoice; since #39 it returns pages of 50 with a next cursor.',
    why: 'The guide leaves out the paging the route does now.' },
  { id: 'hc242a7d1e93', issue: 42, area: 'area:docs', effect: 'docs drift', heal: 'docs', age: 0.004,
    finding: '[P3] README.md:64 The example for GET /orders uses ?page=2; the route takes ?cursor= now.',
    why: 'The README example sends the old query, and a client that copies it gets the first page every time.' },
];
// Entries that left the list: one moved up to harm (filed as #48, its card not ended), one expired.
const HEAL_DROPPED = [
  { id: 'hd333b8e6f14', issue: 33, area: 'area:db', effect: 'self-heals', age: 8, mark: { at: 2, why: 'harm', filed: 48, ended: false },
    finding: '[P1] src/db/pool.ts:61 A transaction that throws keeps its connection until the pool\'s 30 s idle timeout, so a burst of errors empties the pool.',
    why: 'The pool frees the connection after its idle timeout.' },
  { id: 'he412c9a7b05', issue: 12, area: 'area:routes', effect: 'self-heals', age: 31.5, mark: { at: 1.5, why: 'expired' },
    finding: '[P3] src/routes/health.ts:9 GET /health reports the cache as up for 5 s after it stops.', why: 'The next health check reports it right.' },
];

// The Metrics part (dashboard.sh, metrics; conveyor/jq/metrics.jq rates()). H24: the last 24 clock hours, oldest
// first, [landed, usd]; D7: the 7 days, oldest first, [landed, usd, running hours] ($61.30, 32 landed).
const H24 = [[1, 1.2], [0, 0.9], [1, 1.35], ...Array(12).fill([0, 0]), [0, 0.85], [1, 1.6], [1, 1.25], [0, 1.1], [1, 1.55], [0, 0.95], [1, 1.4], [0, 1.15], [1, 1.1]];
const H24_PREV = [[1, 1.1], [0, 0.8], [1, 1.2], ...Array(13).fill([0, 0]), [0, 0.9], [1, 1.4], [0, 1], [1, 1.3], [0, 0.9], [1, 1.2], [0, 0], [0, 0]];
const D7 = [[4, 7.6, 10], [5, 9.45, 11], [3, 6.1, 8], [6, 11.2, 12], [5, 8.95, 10], [4, 7.1, 9], [5, 10.9, 9]];
const PREV7 = [[3, 6.4, 9], [4, 8.1, 10], [5, 9.3, 11], [3, 5.9, 8], [4, 7.7, 10], [2, 4.2, 6], [4, 7.5, 9]];
const STEP_SHARE = { build: 0.52, review: 0.3, judge: 0.06, fix: 0.12 };
const ORIGINS = ['github-issue', 'split-slice', 'review-followup', 'main-red', 'release-fix', 'other'];
const r4 = (x, p = 4) => Math.round(x * 10 ** p) / 10 ** p;
const sumOf = (xs, k) => xs.reduce((a, x) => a + x[k], 0);
function fig(bs) {
  const rh = sumOf(bs, 'runningHours'), n = sumOf(bs, 'landed'), u = r4(sumOf(bs, 'usd'));
  return { runningHours: rh, landed: n, usd: u, leftOut: 0, estimate: 0, cardsPerHour: rh ? r4(n / rh, 3) : null, usdPerHour: rh ? r4(u / rh) : null, perLandedUsd: n ? r4(u / n) : null };
}
function mTotals(f, cyc, go, of) {
  const per = f.perLandedUsd || 0, m = (s, tokens, steps) => ({ usd: r4(per * s), leftOut: 0, estimate: 0, tokens, tokensLeftOut: 0, steps });
  return { cards: f.landed + 1, landed: f.landed, blocked: 1, leadSec: { p50: cyc + 540, p90: 2 * cyc + 900 }, cycleSec: { p50: cyc, p90: Math.round(cyc * 1.7) },
    firstReviewPass: r4(go / of, 3), firstReviewGo: go, firstReviewOf: of, findingsPerCard: 0.6, followupRate: 0.13, blockRate: r4(1 / (f.landed + 1), 3), blocks: { tests: 1 },
    rebuildRate: 0.06, testFailures: { card: 1, main: 0, flaky: 2, mainSec: 0 }, waitMaxSec: 0, limitPerCard: 0.9, loop: null, host: null,
    pushes: { ok: f.landed, failed: 0, sec: { p50: 14, p90: 22 }, failSec: { p50: null, p90: null } },
    perLanded: { usd: per, leftOut: 0, estimate: 0, tokens: 412000, tokensLeftOut: 0,
      byModel: { 'claude-sonnet-5-6': m(0.64, 301000, ['build', 'fix']), 'claude-opus-5-6': m(0.36, 111000, ['judge', 'review']) } } };
}
// A window of rates(): rows [landed, usd, running hours], bucket i starting at start(i); back: the period's length in ms.
function mWindow(rows, prevRows, start, back, cyc, go, of, extra) {
  const bs = rows.map(([landed, usd, runningHours], i) => ({ start: start(i), landed, usd, runningHours })), f = fig(bs);
  const pbs = prevRows.map(([landed, usd, runningHours], i) => ({ start: new Date(Date.parse(start(i)) - back).toISOString().replace(/\.\d{3}Z$/, 'Z'), landed, usd, runningHours })), pf = fig(pbs);
  const byStep = (x) => Object.fromEntries(Object.entries(STEP_SHARE).map(([k, s]) => [k, { usd: r4(x.usd * s), perLandedUsd: x.landed ? r4((x.usd * s) / x.landed) : null }]));
  const after = (n) => ({ 1: Math.round(n * 0.75), 2: n - Math.round(n * 0.75) - (n > 6 ? 1 : 0), 3: n > 6 ? 1 : 0, more: 0 });
  const hours = rows.length === 24 ? 24 : 168;
  return { hours, ...f, totals: mTotals(f, cyc, go, of), byStep: byStep(f), landedAfter: after(f.landed),
    buckets: bs.map((b) => ({ start: b.start, ...fig([b]), ...(b.runningHours ? { cycleSec: cyc, firstReviewPass: r4(go / of, 3), blockRate: 0 } : { cycleSec: null, firstReviewPass: null, blockRate: null }) })),
    stepSec: { slotWait: { p50: 40, p90: 210 }, build: { p50: Math.round(cyc * 0.42), p90: Math.round(cyc * 0.7) }, review: { p50: 220, p90: 380 }, fix: { p50: 300, p90: 480 },
      tests: { p50: 95, p90: 160 }, landing: { p50: 45, p90: 90 }, toPush: { p50: 40, p90: 75 }, queue: { p50: 900, p90: 3600 } },
    byOrigin: Object.fromEntries(ORIGINS.map((o) => [o, o === 'github-issue' ? { cards: f.landed + 1, landed: f.landed, blocked: 1, usd: f.usd } : { cards: 0, landed: 0, blocked: 0, usd: 0 }])),
    ...extra,
    prev: { hours, ...pf, totals: mTotals(pf, cyc + 120, go - 1, of), byStep: byStep(pf), landedAfter: after(pf.landed),
      buckets: pbs.map((b) => ({ start: b.start, runningHours: b.runningHours, cardsPerHour: fig([b]).cardsPerHour, usdPerHour: fig([b]).usdPerHour })) } };
}

// #41's last Done-when check, item by item, as GET /donewhen gives it (dashboard.sh --donewhen: {card, items: [{n,
// text, builder, reviewer}]}); capture-board.js answers it.
export const DONE_WHEN = { [cardId(41)]: { card: cardId(41), items: [
  { n: 1, text: 'POST /auth/login answers 429 with a Retry-After header after 5 failed logins from one IP in 15 minutes.',
    builder: 'D1 met: `src/routes/auth.ts` adds a limiter of 5 failures in 15 minutes by client IP. The test "blocks the sixth failed login" in `test/auth.test.ts` sends 6 bad logins and gets 429 with Retry-After: 900.',
    reviewer: 'holds' },
  { n: 2, text: 'A successful login clears the failure count of that IP.',
    builder: 'D2 met: `src/routes/auth.ts` resets the count on a 200. The test "a good login clears the count" sends 4 bad logins, 1 good, then 4 bad, and gets 401 each time, never 429.',
    reviewer: 'holds' },
  { n: 3, text: 'No other route is rate-limited.',
    builder: 'D3 met: the limiter is mounted on POST /auth/login only. The test "GET /orders is not limited" sends 20 requests and gets 200 for each.',
    reviewer: 'Holds for /orders. No test covers POST /auth/refresh, but `src/routes/auth.ts` mounts the limiter on the login route alone.' },
] } };
// The seats the Judge picked for #41 (cards.py seatsof()), each with its reason.
const SEATS = { 41: { mode: 'on',
  builder: { model: 'claude-sonnet-5-6', effort: 'high', why: 'One route and its tests, with a clear spec: Sonnet at high effort is enough.' },
  reviewer: { model: 'gpt-6.2-sol', effort: 'high', why: 'Rate limiting is security code: a bypass by header or a count that never resets needs a cross-family review.' },
  judge: { model: 'claude-opus-5-6', effort: 'medium', why: 'The findings will be about attack paths; medium effort is enough to weigh them.' },
  run: { builder: { model: 'claude-sonnet-5-6', effort: 'high', by: 'judge' }, reviewer: { model: 'gpt-6.2-sol', effort: 'high', by: 'judge' }, judge: { model: 'claude-opus-5-6', effort: 'medium', by: 'judge' } } } };

export { PLAN_DRAFTS, PLAN_SHOT_SVG, PLAN_TALK, plansFixture } from './plans.js';

export function createTimeline(wallStart = Date.now()) {
  // What the owner changed on the page (act): the control record the Rules pages read, the engine's defaults with the
  // demo's own choices.
  const control = { ...JSON.parse(JSON.stringify(CONTROL_DEFAULTS)), cap: 3, guard: 90, guard5h: 85,
    lanes: [['issue'], ['followup'], ['test', 'red']], laneLend: true,
    rules: { ...CONTROL_DEFAULTS.rules, followups: false, push: true, visible: true, pick: 'on', cardusd: 10, issueusd: 25, dayusd: 50 },
    model: { cli: 'claude', model: 'claude-sonnet-5-6', effort: 'high' }, reviewer: { cli: 'codex', model: 'gpt-6.2-sol', effort: 'high' }, judge: null, judgeOn: true, tests: TESTS_MODEL };
  let retriedAt = null; // the story second the owner retried #44
  const asked = []; // the test actions the owner ran: {id, how, at (story second)}, newest first
  let clock = 0;
  // The wall time of story second sec, as the page reads it now (the page counts times from its own clock).
  const iso = (sec) => new Date(Date.now() - (clock - sec) * SCALE * 1000).toISOString().replace(/\.\d{3}Z$/, 'Z');

  // The step a card is in at t, with the second it began and the steps before it.
  function where(card, t) {
    let i = -1;
    card.steps.forEach(([at], k) => { if (at <= t) i = k; });
    return i < 0 ? null : { i, step: card.steps[i][1], since: card.steps[i][0] };
  }
  function track(card, t) {
    const w = where(card, t);
    const done = card.steps.slice(0, w.i);
    const kind = (s) => s.replace(/\d+$/, '');
    const round = (s) => Number((/\d+$/.exec(s) || [0])[0]);
    const steps = ['Build', 'Review', 'Fix', 'Test', 'Land', 'Push'].map((name) => ({ name, state: 'todo', sec: null }));
    done.forEach(([at, s], k) => { const x = steps[STEP_INDEX[kind(s)]]; x.state = 'done'; x.sec = (x.sec || 0) + Math.round((card.steps[k + 1][0] - at) * SCALE); });
    const now = kind(w.step);
    if (now !== 'landed') steps[STEP_INDEX[now]].state = 'now';
    // A clean first review skips Fix once the card is past it (a landed card is past every step).
    if (!done.some(([, s]) => kind(s) === 'fix') && (now === 'landed' || STEP_INDEX[now] > 2)) steps[2].state = 'skipped';
    const reviews = done.filter(([, s]) => kind(s) === 'review').length;
    steps[1].n = Math.max(reviews, now === 'review' ? round(w.step) : 0); steps[1].of = 3;
    steps[2].n = done.filter(([, s]) => kind(s) === 'fix').length + (now === 'fix' ? 1 : 0);
    const label = now === 'review' ? `review ${round(w.step)} of 3` : now === 'fix' ? `fix ${round(w.step)}` : LABEL[now] || null;
    const detail = card.steps.map(([, s], k) => ({ name: s.replace(/(\d+)$/, ' $1'), state: k < w.i ? 'done' : k === w.i ? 'now' : 'todo', sec: k < w.i ? Math.round((card.steps[k + 1][0] - card.steps[k][0]) * SCALE) : null }));
    const tests = now === 'tests' ? { done: Math.min(64, Math.round((t - w.since) * 30)), of: 64, failed: 0 } : null;
    return { steps, at: now === 'landed' ? null : STEP_INDEX[now], label, since: iso(w.since), reason: null, files: now === 'tests' ? { run: 1, of: 2 } : null, tests, detail, detailAt: null };
  }
  function reviewsOf(card, t) {
    return card.steps.filter(([at, s], k) => /^review/.test(s) && card.steps[k + 1] && card.steps[k + 1][0] <= t).map(([at, s], k) => {
      const r = Number(s.slice(6)), c = card.findings[r];
      const go = c.every((x) => x === 0);
      return { round: r, verdict: go ? 'GO' : 'NO-GO', counts: counts(c), sec: 180 + r * 40, fixed: !go };
    });
  }
  // The steps a card has ended, as its track's records give them (conveyor/jq/track.jq): name, and at, when it ended.
  const RECORD = { build: 'building', tests: 'tests passed', landing: 'landing', push: 'push' };
  function records(card, t) {
    return card.steps.slice(0, where(card, t).i).map(([, s], k) => ({ name: RECORD[s] || s.replace(/(\d+)$/, ' $1'), at: iso(card.steps[k + 1][0]) }));
  }
  function usd(card, t) { const w = where(card, t); return Math.round(((t - card.steps[0][0]) * 0.11 + (w ? w.i * 0.2 : 0)) * 100) / 100; }

  // #44: blocked (its tests failed twice) until the owner's Retry; then back on the belt, building.
  const blockedCard = { issue: 44, steps: [[-40, 'build'], [-32, 'review1'], [-26, 'tests']], findings: { 1: [0, 0, 0, 0] } };
  function retried() { return retriedAt === null ? [] : [{ issue: 44, steps: [[retriedAt, 'build']], findings: {} }]; }

  function belt(t) {
    const all = CARDS.concat(retried()).filter((c) => where(c, t) && where(c, t).step !== 'landed');
    return all.map((c, idx) => {
      const w = where(c, t), tr = track(c, t), step = w.step.replace(/\d+$/, '');
      const live = { turns: Math.round((t - w.since) * 3) + 4, lastOutputAt: iso(t - 0.1), action: c.action || (step === 'build' || step === 'fix' ? 'Edit: src/routes.ts' : step === 'tests' ? 'Bash: npm test' : 'Read: src/routes.ts') };
      const id = c.card || cardId(c.issue);
      const url = c.issue > 0 ? issueUrl(c.issue) : c.parent ? issueUrl(c.parent) : null;
      return { repo: REPO, card: id, issue: c.issue, name: c.name || null, part: c.part || null, title: c.title || ISSUES[c.issue], url, parent: c.parent || null, step,
        lane: idx + 1, cardKind: 'issue',
        review: step === 'review' ? Number(w.step.slice(6)) : null, of: 3, stepAt: iso(w.since), landed: step === 'push', model: step === 'review' ? 'gpt-6.2-sol' : control.model.model, effort: 'high',
        tokens: { claude: Math.round((t - c.steps[0][0]) * 41000), codex: step === 'review' ? 18500 : 0 }, usd: usd(c, t), reading: true, live,
        reviews: reviewsOf(c, t), track: tr, doneWhen: c.issue === 41 && w.i > 0 ? { items: 3, met: 3, failed: [] } : null, seats: SEATS[c.issue] || null, start: iso(c.steps[0][0]), pickedAt: iso(c.steps[0][0]), priorSec: 0, totalSec: null };
    });
  }
  // An ISO time sec seconds before the demo began, as LANDED_BEFORE's times are; days(d), d days before it.
  const wall = (sec) => new Date(wallStart - sec * 1000).toISOString().replace(/\.\d{3}Z$/, 'Z');
  const days = (d) => wall(d * 86400);
  // The Declined part at t: the lines of the story whose review has ended, and the self-heals list.
  function declinedPart(t) {
    const lines = DECLINED.filter((x) => x.ago !== undefined || x.at <= t).map((x) => {
      const time = x.ago !== undefined ? wall(x.ago * 3600) : iso(x.at), judged = x.by === 'judge';
      return { repo: REPO, repoUrl: URL, id: x.id, time, card: cardId(x.issue), issue: x.issue, name: null, url: issueUrl(x.issue), finding: x.finding, by: x.by, why: x.why,
        built: null, dismissed: null, round: judged ? 1 : null,
        findings: judged ? x.more.concat([[x.n, x.finding]]).map(([n, finding]) => ({ n, finding })).sort((a, b) => a.n - b.n) : null, review: null };
    }).sort((a, b) => (a.time < b.time ? 1 : a.time > b.time ? -1 : 0));
    const base = (x) => ({ repo: REPO, repoUrl: URL, id: x.id, time: days(x.age), card: cardId(x.issue), issue: x.issue, url: issueUrl(x.issue), area: x.area, finding: x.finding, why: x.why, effect: x.effect });
    const newest = (xs) => xs.slice().sort((a, b) => a.age - b.age);
    const areas = (xs) => Object.entries(xs.reduce((o, x) => ({ ...o, [x.area]: (o[x.area] || 0) + 1 }), {})).map(([area, count]) => ({ area, count })).sort((a, b) => b.count - a.count);
    const entries = newest(HEALS).map((x) => ({ ...base(x), heal: x.heal || null, from: null,
      seen: x.seen === undefined ? null : days(x.seen), sightings: x.sightings || null, expired: null, file: /([A-Za-z0-9_./-]+):[0-9]+/.exec(x.finding)[1], check: null, fix: null }));
    const docs = newest(HEAL_DOCS).map((x) => ({ ...base(x), heal: x.heal }));
    const dropped = HEAL_DROPPED.map((x) => { const { at, ...mark } = x.mark, d = { time: days(at), ...mark };
      return { ...base(x), dropped: d, expired: null, left: d.time, seen: null, check: null, fix: null }; });
    return { lines, rest: [], heals: [{ repo: REPO, repoUrl: URL, sorted: { time: days(0.8), ended: days(0.8), items: 6, moved: 2 }, areas: areas(HEALS), days: HEAL_DAYS,
      check: null, fix: null, fixable: { ids: HEALS.filter((x) => x.effect === 'cleanup').map((x) => x.id), estimate: 0.1 },
      entries, docs: { areas: areas(HEAL_DOCS), entries: docs }, dropped }] };
  }
  // The Metrics part: acme-api's rates, its projection at the h24 rates and the weekly limit's readings since its reset
  // (84 h ago), as of the demo's start (wallStart).
  function metricsOf(today, l, queuedN) {
    const H = 3600000, D = 86400000, hr0 = Math.floor(wallStart / H) * H, mid = new Date(wallStart); mid.setHours(0, 0, 0, 0);
    const day0 = mid.getTime() - 6 * D, nowHour = new Date(wallStart).getHours(), left = 84, pts = 6.2;
    const stamp = (ms) => new Date(ms).toISOString().replace(/\.\d{3}Z$/, 'Z');
    const ymd = (ms) => { const d = new Date(ms); return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`; };
    const hrs = (pairs) => pairs.map(([n, u]) => [n, u, n || u ? 1 : 0]);
    const costly = l.slice().sort((a, b) => b.usd - a.usd).slice(0, 5).map((x) => ({ card: x.card, issue: x.issue, title: x.title, state: 'landed', verdict: 'GO', round: x.reviews,
      reviews: x.reviews, fixes: x.reviews - 1, rebuilds: 0, runs: 1, usdKnown: x.usd, notPriced: 0, estimate: false }));
    const lim = { costly, cardUsdLimit: control.rules.cardusd || null };
    const h24 = mWindow(hrs(H24), hrs(H24_PREV), (i) => stamp(hr0 - (23 - i) * H), D, 1500, 6, 8, lim);
    const d7 = mWindow(D7, PREV7, (i) => stamp(day0 + i * D), 7 * D, 1620, 25, 32, lim);
    const heat = D7.flatMap(([n, , rh], i) => {
      const end = i === 6 ? Math.min(24, nowHour + 1) : 24;
      const start = i === 6 ? Math.max(0, Math.min(9, end - rh)) : 9;
      const span = Math.max(0, Math.min(rh, end - start));
      return Array.from({ length: 24 }, (_, hour) => {
        if (i === 6 && hour > nowHour) return { day: ymd(day0 + i * D), hour, landed: null, running: null };
        const run = hour >= start && hour < start + span, k = hour - start;
        const landed = run && span > 0 ? Math.floor(((k + 1) * n) / span) - Math.floor((k * n) / span) : 0;
        return { day: ymd(day0 + i * D), hour, landed, running: run };
      });
    });
    const todayHeat = heat.slice(-24);
    const qh = queuedN ? r4(queuedN / h24.cardsPerHour, 3) : 0, toMid = (mid.getTime() + D - wallStart) / H;
    const rec = { repo: REPO, today: mTotals(fig([{ landed: 5, usd: today, runningHours: 9 }]), 1500, 4, 5), week: d7.totals, prev: d7.prev.totals, days: null, reviewerRates: null,
      slots: Array.from({ length: nowHour + 1 }, (_, hour) => ({ hour, slots: todayHeat[hour].running ? [2.4, 2.8, 3, 2.6, 2.2][hour % 5] : 0, cap: control.cap })),
      rates: { h24, d7, heat },
      projection: { queued: queuedN, queueEmptyHours: qh, queueEmptyAt: stamp(wallStart + qh * H), dayUsd: today, dayUsdAtMidnight: r4(today + h24.usdPerHour * toMid), yesterdayUsd: D7[5][1], limitPts24h: pts },
      toReset: { cards: Math.round(h24.cardsPerHour * left * 100) / 100, usd: Math.round(h24.usdPerHour * left * 100) / 100 } };
    const pph = r4(pts / h24.runningHours);
    return { records: [rec], limitProjection: { ptsPerHour: pph, projectedPct: Math.min(100, Math.round((31 + pph * left) * 10) / 10), hoursToReset: left },
      limitHistory: Array.from({ length: 8 }, (_, k) => ({ at: stamp(wallStart - (left - k * 12) * H), pct: Math.round((31 * k) / 7) })),
      cards: l.map((x) => ({ repo: REPO, card: x.card, issue: x.issue, title: x.title, url: x.url, state: 'landed', at: x.time,
        metrics: { queueSec: 600, slotSec: 40, buildSec: Math.round(x.tookSec * 0.45), reviewSec: 220 * x.reviews, fixSec: x.reviews > 1 ? 300 : null, testSec: 95, landSec: 45, pushSec: 40,
          leadSec: x.tookSec + 600, cycleSec: x.tookSec, runSec: x.tookSec, fixes: x.reviews - 1, testRuns: 1, reviews: x.reviews, firstReview: x.reviews > 1 ? 'NO-GO' : 'GO',
          findings: { P0: 0, P1: x.reviews > 1 ? 1 : 0, P2: x.reviews > 1 ? 1 : 0, P3: 0 }, rebuilds: 0, retries: 0, usd: x.usd, usdKnown: x.usd, unpriced: 0, estimate: false, timeline: [] } })),
      steps: [],
      compare: { projects: [{ repo: REPO, landed: 32, blocked: 1, firstGo: 0.781, leadSec: 2160, usd: 61.3, runHours: 69, cardsPerRunH: d7.cardsPerHour, usdPerRunH: d7.usdPerHour, perLandedUsd: 1.92 }],
        machine: { landed: 32, blocked: 1, firstGo: 0.781, leadSec: 2160, usd: 61.3, runHours: 69, cardsPerRunH: d7.cardsPerHour, usdPerRunH: d7.usdPerHour, perLandedUsd: 1.92 } } };
  }  // The part is built again only when a card lands, as a snapshot build reads the records again: between builds its
  // figures and times stay the same, and the page does not draw it again at each message of the feed.
  let metricsKept = null;
  function metricsPart(today, l, queuedN) {
    if (!metricsKept || metricsKept.n !== l.length) metricsKept = { n: l.length, part: metricsOf(today, l, queuedN) };
    return metricsKept.part;
  }

  function landed(t) {
    const now = CARDS.filter((c) => where(c, t) && where(c, t).step === 'landed').map((c) => {
      const at = c.steps[c.steps.length - 1][0];
      return { repo: REPO, card: c.card || cardId(c.issue), issue: c.issue, name: c.name || null, part: c.part || null, title: c.title || ISSUES[c.issue], url: c.issue > 0 ? issueUrl(c.issue) : c.parent ? issueUrl(c.parent) : null, step: 'landed', time: iso(at), start: iso(c.steps[0][0]),
        tookSec: Math.round((at - c.steps[0][0]) * SCALE), usd: usd(c, at), reviews: reviewsOf(c, at).length, rounds: reviewsOf(c, at), followups: [], sha: c.sha, pushed: true };
    }).reverse();
    const before = LANDED_BEFORE.map((x) => ({ repo: REPO, card: cardId(x.issue), issue: x.issue, title: ISSUES[x.issue], url: issueUrl(x.issue), step: 'landed',
      time: new Date(wallStart - x.ago * 1000).toISOString().replace(/\.\d{3}Z$/, 'Z'), start: new Date(wallStart - x.ago * 1000 - 1500000).toISOString().replace(/\.\d{3}Z$/, 'Z'),
      tookSec: 1500, usd: 1.85, reviews: 1, rounds: [{ round: 1, verdict: 'GO' }], followups: [], sha: x.sha, pushed: true }));
    return now.concat(before);
  }
  // The Tests part (dashboard.sh, tests): the files and figures, and each test action asked for, running until
  // ACTION_SEC after its ask, then done with its answer.
  function testsPart(t) {
    const files = TEST_FILES.map((f) => {
      const last = f.runs[0];
      return { file: f.file, cpu: f.cpu, median: f.median, usual: f.median, change: f.change,
        slower: f.slower === true, slowOnPurpose: null, flaky: f.flaky || 0, failedSteps: 0, issue: null, timedRuns: 6 + f.runs.length,
        lastRun: { cpu: last[0], sec: last[1], clockPerCpu: Math.round((last[1] / last[0]) * 100) / 100, time: iso(t - (last[3] * 3600) / SCALE) },
        runs: f.runs.map(([cpu, sec, n, h]) => ({ cpu, sec, card: cardId(n), time: iso(t - (h * 3600) / SCALE), issue: n, repo: REPO, url: issueUrl(n) })) };
    });
    const actions = asked.filter((a) => a.at <= t).map((a) => {
      const done = t >= a.at + ACTION_SEC, ans = TEST_ANSWERS[a.how];
      return { id: a.id, action: a.how, file: ans.file, project: REPO, start: iso(a.at), end: done ? iso(a.at + ACTION_SEC) : null, state: done ? 'done' : 'running',
        ...TESTS_MODEL, limit: 900, verdict: done ? ans.verdict : null, text: done ? ans.text : `${ans.text.split('\n')[0]}\n`, textCut: false };
    });
    return { repo: REPO, repos: [REPO], others: {},
      testMap: { state: 'made', sources: 42, tests: files.length, age: 0 },
      tests: { settings: { slowIssues: false, slower: { share: 0.25, runs: 3, minRuns: 5 }, files: {} },
        rules: { on: true, perDay: 3, maxOpen: 5, quietDays: 14, burst: true, list: [{ name: 'slower than usual', on: true, measure: 'usual', limit: 1.5, runs: 3, minRuns: 5 }], last: null, log: [] },
        files, slower: TEST_FILES.filter((f) => f.slower).map((f) => f.file),
        spine: { files: ['test/auth.test.ts', 'test/orders.test.ts', 'test/payments.test.ts'].map((file) => ({ file })), runs: 0 },
        totals: { files: files.length, slower: files.filter((f) => f.slower).length, steps: { count: 41, waitSec: 95, runSec: 2460 } } },
      testActions: { limit: 900, allowed: { claude: ['claude-opus-5-6', 'claude-sonnet-5-6'] }, actions },
      control: JSON.parse(JSON.stringify(control)), clis: { claude: { models: null, efforts: ['low', 'medium', 'high', 'xhigh', 'max'] } }, flaky: [] };
  }
  function queued() { return QUEUE.filter((n) => !control.held.includes(n)); }
  const item = (n, more = {}) => ({ repo: REPO, card: null, issue: n, title: ISSUES[n], url: issueUrl(n), ...more });
  const prio = { 45: 'P2', 46: 'P2', 47: 'P1' };

  // The Belt 3D part (dashboard.sh, belt3d), cut from the parts above: the belt with each card's track records, Needs
  // you, the queue and the cards landed today, each with its reviews, track and cost, and the deck's readouts.
  function belt3d(t, b, blocked, q, held, l, used) {
    const rounds = (rs) => rs.map((r) => ({ round: r.round, verdict: r.verdict, counts: r.counts }));
    const track3 = (tr) => ({ steps: tr.steps, at: tr.at, since: tr.since, tests: tr.tests, files: tr.files });
    const all = CARDS.concat(retried());
    const pick = (x) => ({ repo: x.repo, issue: x.issue, title: x.title, url: x.url });
    return { repos: [REPO], byRepo: {},
      belt: b.map((x) => ({ ...pick(x), card: x.card, step: x.step, stepAt: x.stepAt, landed: x.landed, waitsOn: null, usd: x.usd, turns: x.live.turns, reviews: rounds(x.reviews),
        track: { ...track3(x.track), records: records(all.find((c) => (c.card || cardId(c.issue)) === x.card), t) } })),
      queue: { next: q.map(pick), held: held.map((x) => ({ ...pick(x), waitsFor: [] })), waiting: [] },
      needs: blocked.map((x) => ({ ...pick(x), card: x.card, kind: 'blocked', reason: x.reason, since: x.since, reviews: rounds(x.reviews), usd: x.usd, track: x.track })),
      // A card landed in the story has its rounds and track; one landed earlier today had one clean review.
      landed: l.map((x) => {
        const c = CARDS.find((k) => k.issue === x.issue), end = c && c.steps[c.steps.length - 1][0];
        return { ...pick(x), card: x.card, time: x.time, usd: x.usd, reviews: c ? rounds(reviewsOf(c, end)) : [{ round: 1, verdict: 'GO', counts: counts([0, 0, 0, 0]) }], track: c ? track3(track(c, end)) : null };
      }),
      deck: { host: HOST, state: 'running', used, cap: control.cap } };
  }

  function snapshot(t) {
    clock = t;
    const dayStr = iso(t).slice(0, 10);
    const b = belt(t), l = landed(t);
    const blockedPrimary = retriedAt === null ? [{
      repo: REPO, repoUrl: URL, card: cardId(44), issue: 44, title: ISSUES[44], url: issueUrl(44),
      reason: 'The changed tests failed twice: test/webhooks.test.ts, retries stop after the first failure. The work is kept.', since: iso(-20),
      reviews: reviewsOf(blockedCard, 0), usd: 2.4,
      track: { steps: ['Build', 'Review', 'Fix', 'Test', 'Land', 'Push'].map((name, i) => ({ name, state: ['done', 'done', 'skipped', 'failed', 'todo', 'todo'][i], sec: [420, 210, null, 95, null, null][i] })), at: null, since: null, tests: { done: 64, of: 64, failed: 2 }, files: null },
      triage: {
        safe: true, guardrail: null,
        diag: 'test/webhooks.test.ts failed on retry backoff jitter bound (2/2 attempts). Kept delivery patch is intact; adding jitter tolerance unblocks.',
        ruling: { utc: '2026-11-14', question: '1st own-test block on webhook retries', answer: 'retry #44 with backoff scope note' },
        recommended: { label: 'Retry with kept work', action: 'retry', args: [44], why: 'Delivery code passed review; only the timing assertion needs a tolerance window.' },
        alternatives: [{ label: 'Retry fresh', action: 'retry', args: [44, '--fresh'] }, { label: 'Hold #44', action: 'unblock', args: [44] }],
        alwaysRule: { kind: 'first-test-retry', label: 'Auto-retry 1st own-test block with scope note' },
      },
    }] : [];
    const blockedOnMain = {
      repo: REPO, repoUrl: URL, card: cardId(38), issue: 38, title: ISSUES[38], url: issueUrl(38),
      onMain: true, since: iso(-12),
      reason: 'Commit e05a4c3 already landed all changes from this land-branch card onto main.',
      triage: {
        safe: true, guardrail: null,
        diag: 'Diff against main is empty after e05a4c3 landed. Safe to shut the duplicate card.',
        recommended: { label: 'Shut card', action: 'shut', args: [cardId(38)], why: 'All commits are already on main.' },
        alwaysRule: { kind: 'shut-on-main', label: 'Shut land-branch cards already on main' },
      },
    };
    const blockedPush = {
      repo: REPO, repoUrl: URL, card: cardId(42), issue: 42, title: ISSUES[42], url: issueUrl(42),
      push: true, since: iso(-4),
      unpushed: [{ sha: '4f2c9e1' }, { sha: '1d7e6b0' }],
      landingPr: { number: 48 },
      reason: 'Pre-push check timed out waiting for remote lock; branch is clean and ready.',
      triage: {
        safe: true, guardrail: null,
        diag: 'The changed tests and the tests that failed in the last push passed on conveyor/landing. The remote lock cleared. Ready to push 2 commits or merge PR #48.',
        recommended: { label: 'Push now', action: 'push-now', args: [], why: 'The push tests passed.' },
      },
    };
    const blocked = blockedPrimary.concat([blockedOnMain, blockedPush]);
    const asks = [{
      repo: REPO, repoUrl: URL, card: cardId(43), issue: 43, title: ISSUES[43], url: issueUrl(43),
      since: iso(-6),
      question: 'GET /customers/:id receives non-UUID IDs like "cust_legacy_9". Should malformed IDs return 404 (matching unknown customers) or 400 Bad Request?',
      options: ['Return 404 for all unknown or malformed IDs', 'Return 400 Bad Request for non-UUID IDs'],
      triage: {
        safe: false, guardrail: null,
        diag: 'Builder paused on status code ambiguity in src/routes/customers.ts. Precedent favors 404 so callers cannot probe ID formats.',
        ruling: { utc: '2026-11-10', question: 'Status code for invalid lookup keys', answer: 'Return 404 for all unknown or malformed IDs' },
        recommended: { label: 'Answer', action: 'answer', args: [], why: 'Matches precedent and #43 acceptance criteria.' },
      },
    }];
    const pipeline = [{
      repo: REPO, repoUrl: URL, issue: 51, title: 'Cache ast-grep binary path in review hook',
      url: issueUrl(51), since: iso(-9), parent: 42,
      cost: 'Touches conveyor/hooks/review-guard.sh (runs on every review round)',
      triage: {
        safe: false,
        guardrail: 'Pipeline file change — requires owner sign-off before entering queue.',
        diag: 'Auto-filed review follow-up edits a pipeline file. Held by guardrail.',
        recommended: { label: 'Release #51', action: 'release', args: ['51'] },
      },
    }];
    const shutDeps = [{
      repo: REPO, repoUrl: URL, issue: 49, dependency: 37, direct: true,
      title: 'Emit webhook retry metrics', url: issueUrl(49), since: iso(-14),
      reason: 'Issue #37 was closed without landing; #49 still lists Depends on: #37.',
      triage: {
        safe: true, guardrail: null,
        diag: 'Closed #37 is superseded by #44. Removing the stale dependency releases #49 into the queue.',
        recommended: { label: 'Remove dep #37 & release', action: 'depends', args: ['49', 'remove', '37'] },
      },
    }];
    const autopilot = {
      on: true,
      handledToday: 4,
      standing: ['review-retry', 'review-followup', 'shut-on-main'],
      reserved: [
        'Pipeline file changes (build, review, land, push scripts)',
        'Visible customer or staff UI changes without prior approval',
        'Closing or deleting GitHub issues on owner behalf',
        'Spending above per-card ($10) or daily ($50) dollar limits',
      ],
      recentRulings: [
        { id: 'acme-20261115-091204-a1b2-c3d4', time: `${dayStr}T09:12:04Z`, utc: `${dayStr}T09:12:04Z`, source: 'standing', question: 'Release follow-up #46 of approved card #42', answer: 'release #46' },
        { id: 'acme-20261115-094518-d5e6-f7a8', time: `${dayStr}T09:45:18Z`, utc: `${dayStr}T09:45:18Z`, source: 'standing', question: 'Release follow-up #47 of approved card #39', answer: 'release #47' },
        { id: 'acme-20261115-100311-b9c0-d1e2', time: `${dayStr}T10:03:11Z`, utc: `${dayStr}T10:03:11Z`, source: 'standing', question: 'Hold pipeline follow-up #51 pending owner check', answer: 'hold #51' },
        { id: 'acme-20261115-101842-e3f4-a5b6', time: `${dayStr}T10:18:42Z`, utc: `${dayStr}T10:18:42Z`, source: 'standing', question: 'Retry transient review format block on #41', answer: 'retry #41 (review 1)' },
        { id: 'acme-20261114-162210-11aa-22bb', time: '2026-11-14T16:22:10Z', utc: '2026-11-14T16:22:10Z', source: 'owner', question: '1st own-test block on webhook retries', answer: 'retry #44 with backoff scope note' },
        { id: 'acme-20261110-110500-33cc-44dd', time: '2026-11-10T11:05:00Z', utc: '2026-11-10T11:05:00Z', source: 'owner', question: 'Status code for invalid lookup keys', answer: 'Return 404 for all unknown or malformed IDs' },
      ],
    };
    const used = b.filter((c) => !c.landed).length;
    const landedToday = l.filter((x) => x.card && CARDS.some((c) => (c.card || cardId(c.issue)) === x.card)).length + LANDED_BEFORE.length;
    const today = Math.round((7.4 + b.reduce((s, c) => s + c.usd, 0)) * 100) / 100;
    const q = queued().map((n) => item(n, { priority: prio[n], followup: false, retried: false, areas: [] }));
    const held = control.held.map((n) => item(n));
    const lanes = (cards) => cards.map((c) => ({ repo: REPO, card: c.card, issue: c.issue, name: c.name, part: c.part, title: c.title, url: c.url, step: c.step, stepAt: c.stepAt, usd: c.usd, reading: true, review: c.review, of: 3, doneWhen: c.doneWhen, seats: c.seats }));
    const ALL_CLIS = {
      claude: { models: ['claude-opus-5-6', 'claude-sonnet-5-6', 'claude-haiku-5-6'], efforts: EFFORTS },
      codex: { models: ['gpt-6.2-sol', 'gpt-6.2-codex'], efforts: ['low', 'medium', 'high', 'xhigh'] },
      antigravity: { models: ['gemini-3.1-pro', 'gemini-3.1-flash'], efforts: ['low', 'medium', 'high'] },
    };
    const AGY_EFFORTS = { 'gemini-3.1-pro': ['low', 'medium', 'high'], 'gemini-3.1-flash': ['low', 'medium'] };
    const MODELS = { claude: ['claude-opus-5-6', 'claude-sonnet-5-6', 'claude-haiku-5-6'], codex: ['gpt-6.2-sol', 'gpt-6.2-codex'], antigravity: ['gemini-3.1-pro', 'gemini-3.1-flash'], opencode: [] };
    const models = {
      builder: { model: control.model.model, effort: control.model.effort, agent: control.model.cli || 'claude', modelFrom: 'control', effortFrom: 'control', choices: ['claude-opus-5-6', 'claude-sonnet-5-6', 'gpt-6.2-sol', 'gemini-3.1-pro'], efforts: EFFORTS,
        models: MODELS, clis: ALL_CLIS, modelEfforts: AGY_EFFORTS, missing: null },
      reviewer: { model: 'gpt-6.2-sol', effort: 'high', agent: 'codex', modelFrom: 'control', effortFrom: 'control', choices: ['gpt-6.2-sol', 'claude-opus-5-6', 'gemini-3.1-pro'], efforts: ['low', 'medium', 'high', 'xhigh'],
        models: MODELS, clis: ALL_CLIS, modelEfforts: AGY_EFFORTS, missing: null },
      judge: { model: 'claude-opus-5-6', effort: 'medium', agent: 'claude', modelFrom: 'seed', effortFrom: 'seed', choices: ['claude-opus-5-6', 'gpt-6.2-sol', 'gemini-3.1-pro'], efforts: EFFORTS, default: 'claude-opus-5-6',
        models: MODELS, clis: ALL_CLIS, modelEfforts: AGY_EFFORTS, missing: null },
    };
    const guard = { at: 90, reading: 31, readAt: iso(t - 1), missing: false };
    const unpushed = [
      { repo: REPO, card: cardId(42), issue: 42, title: ISSUES[42], sha: '4f2c9e1' },
      { repo: REPO, card: cardId(39), issue: 39, title: ISSUES[39], sha: '1d7e6b0' },
    ];
    const waits = [{ repo: REPO, issue: 49, title: 'Emit webhook retry metrics', waitsFor: [44] }];
    const ctl = JSON.parse(JSON.stringify(control));
    return {
      updatedAt: iso(t),
      panels: {
        machine: { error: null, data: { host: HOST, state: 'running', cap: 6, dayUsd: 150, used, todayUsd: today, todayLeftOut: 0, repos: [REPO],
          projects: [{ repo: REPO, state: 'running', reason: null, loop: true, mode: control.mode, cap: control.cap, used,
            needs: blockedPrimary.map((c) => item(c.issue, { card: c.card })), belt: b.map((c) => item(c.issue, { card: c.card, name: c.name, part: c.part, step: c.step })), queue: queued().map((n) => item(n)), held, waiting: waits,
            order: [], rules: ctl.rules, models: { builder: { model: control.model.model, effort: control.model.effort }, reviewer: { model: 'gpt-6.2-sol', effort: 'high' } },
            landedToday, todayUsd: today }],
          foremen: [{ projects: [REPO], held: true, session: 'claude-4a8f', waiter: { state: 'listening', pid: 41208, commit: 'b81d07a' }, watchers: [{ name: 'belt', state: 'up' }, { name: 'needs', state: 'up' }] }],
          foremenError: null } },
        board: { error: null, data: { repo: REPO, state: 'running', loop: true, commit: 'b81d07a6c4e2f19a0d3b5c7e9f1a2b3c4d5e6f70', control: ctl, cap: control.cap,
          guard, modelSettings: models, limit: { pct: 31, from: 'loop' }, held, queue: q, waits, skipped: [], issuesError: null,
          building: lanes(b.filter((c) => c.step !== 'review')), review: lanes(b.filter((c) => c.step === 'review')), waiting: [],
          blocked: blockedPrimary.map((c) => ({ repo: REPO, card: c.card, issue: c.issue, title: c.title, url: c.url, reason: 'tests failed twice', since: c.since })),
          landed: l.map((x) => ({ repo: REPO, card: x.card, issue: x.issue, name: x.name, part: x.part, title: x.title, url: x.url, step: 'landed', time: x.time, usd: x.usd, reviews: x.reviews, rounds: x.rounds, pushed: x.pushed })),
          today: { landed: landedToday, usd: today }, todayUsd: today, push: true, unpushed, landingPr: { number: 48, merged: false, url: `${URL}/pull/48` },
          pushLast: { sha: '4f2c9e1', ok: true, time: iso(t - 3) },
          fullTest: { command: true, why: null, running: null, last: { state: 'passed', ended: iso(t - 5) } },
          open: { count: q.length + held.length + used + blockedPrimary.length, split: { queued: q.length, you: held.length, labelOrRule: 0, belt: used }, issues: q.concat(held) } } },
        rules: { error: null, data: { ...PACK, repo: REPO, state: 'running', control: ctl, cap: control.cap, areaPrefix: 'area:', guard, modelSettings: models,
          limit: { pct: 31, from: 'loop' },
          held, queue: q, skipped: [], waits, cards: [], issuesError: null, building: used, lanesHeld: [1],
          forecast: { cards: 9, usd: 16.2, perCard: { usd: 1.8, pct: 0.6 }, guard: 90, reading: 31, pausesAt: null },
          open: { count: q.length + held.length + used, split: { queued: q.length, you: held.length, labelOrRule: 0, belt: used },
            held: held.map((x) => ({ ...x, priority: prio[x.issue], labels: [prio[x.issue]], reasons: [{ kind: 'you' }] })) } } },
        needs: { error: null, data: { cards: { waiting: [], blocked, asks, before: [], pipeline, farDeps: [], opened: [] }, cardsError: null, decisions: [], decisionsError: null, retrying: [], kinds: NEEDS_KINDS, entries: { shutDeps }, autopilot } },
        belt: { error: null, data: { cap: control.cap, cards: b } },
        queue: { error: null, data: { next: q.map((x) => ({ repo: REPO, issue: x.issue, title: x.title, priority: x.priority, followup: false, retried: false, url: x.url })), held: held.length, awaitingDeploy: [], issuesError: null } },
        landed: { error: null, data: { day: dayStr, cards: l } },
        declined: { error: null, data: declinedPart(t) },
        health: { error: null, data: { host: { name: HOST, reachable: true, error: null },
          records: [{ repo: REPO, loop: true, newest: iso(t - 0.5), stuck: [], unpushed: [], pushError: null, pushFailingSince: null, lastPushAt: iso(t - 4), gh: true, diskFreeKb: 400000000, builderCap: control.cap, models: {} }],
          limit: { usedPct: 31, goalPct: 43, underPts: 12, paceSec: 1, timeLeftSec: 302400, resetsAt: new Date(Date.now() + 302400000).toISOString().replace(/\.\d{3}Z$/, 'Z'), fiveHour: { usedPct: 38 }, codex: { usedPct: 19 }, reading: 'fresh' },
          limitError: null, limits: [{ repo: REPO, account: null, uses: ['build', 'review'], pct: 31, readAt: iso(t - 0.5), email: null }] } },
        lanes: { error: null, data: { records: [
          {
            repo: REPO,
            fast: {
              present: true, branch: 'fast/webhook-headers', ahead: 2,
              subject: 'Add x-acme-retry-after header to delivery logs', dirty: 0, tracked: 0,
              run: { startedAt: iso(t - 8), lastAt: iso(t - 0.5), active: true, topic: 'Claude Code · verify webhook header middleware' },
              landing: { state: 'belt', card: cardId(41), step: 'review', review: 2, of: 3, since: iso(t - 1) },
            },
            research: {
              present: true, branch: 'research/cursor-benchmarks', ahead: 1,
              subject: 'Compare keyset vs offset query plans on /orders', dirty: 1, tracked: 0,
              run: { startedAt: iso(t - 15), lastAt: iso(t - 2), active: false, topic: 'Codex · Antigravity SQL plan audit' },
            },
          },
        ], cardsError: null } },
        cost: { error: null, data: { cards: { day: dayStr, todayUsd: today, weekUsd: 61.3, perLandedUsd: 1.92, landedAfter: { 1: 3, 2: 1, 3: 0, more: 0 }, unpricedSteps: 0, perCard: [] }, cardsError: null,
          sessions: { todayUsd: today, todayComplete: true, weekUsd: 61.3 }, sessionsError: null } },
        metrics: { error: null, data: metricsPart(today, l, q.length) },
        tests: { error: null, data: testsPart(t) },
        belt3d: { error: null, data: belt3d(t, b, blockedPrimary, q, held, l, used) },
      },
    };
  }

  // A control action from the page (POST /control {action, args}): the new control record, as the host answers it,
  // or an Error with the host's refusal. A test action (testaction <judge | explain> <file>, or explain with --time: testAsk) answers as
  // `conveyor.sh testaction` does: a line, then the action's id; the demo has an answer for one file of each.
  // A test action's [how, file] from its arguments, in the two shapes `conveyor.sh testaction` takes
  // (lib/testaction.sh testaction()): <how> <file>, and explain --time <zone> <hours> <file>, as the Board sends an
  // explain (parts/tests-mutation.js actArgs). Any other shape is [], which act() refuses.
  const testAsk = (a) => (a.length === 2 ? a : a.length === 5 && a[0] === 'explain' && a[1] === '--time' ? [a[0], a[4]] : []);
  function act(action, args, t) {
    const a = (args || []).map(String);
    if (action === 'cap') control.cap = a[0] === 'off' ? 3 : Number(a[0]);
    else if (action === 'model') { if (a[0] !== 'default') control.model = { cli: a[0], model: a[1], effort: a[2] || control.model.effort }; }
    else if (action === 'hold') a.forEach((n) => { if (!control.held.includes(Number(n))) control.held.push(Number(n)); });
    else if (action === 'release') control.held = control.held.filter((n) => !a.includes(String(n)));
    else if (action === 'rules') a.forEach((kv) => { const [k, v] = kv.split('='); control.rules[k] = v === 'on' ? true : v === 'off' ? (typeof control.rules[k] === 'number' ? 0 : false) : Number.isNaN(Number(v)) ? v : Number(v); });
    else if (action === 'retry' && a[0] === '44') retriedAt = t;
    else if (action === 'testaction' && TEST_ANSWERS[testAsk(a)[0]] && TEST_ANSWERS[testAsk(a)[0]].file === testAsk(a)[1]) {
      const [how, file] = testAsk(a), id = (0x7e3a9c51d2b0 + asked.length).toString(16);
      asked.unshift({ id, how, at: t });
      return `conveyor: started ${how} of ${file}\n${id}`;
    } else return new Error(`the demo takes no ${action} ${a.join(' ')}`);
    return JSON.parse(JSON.stringify(control));
  }
  return { snapshot, act };
}

// SPDX-License-Identifier: Apache-2.0
// The Terminal page's made-up answers for stills.js: the sessions of two invented projects, the Foreman's chat, the
// Virtual Browser's page, and a second project for the Pulse dock. Nothing here reads a real Conveyor.
import { execFileSync } from 'node:child_process';
import { WebSocketServer } from 'ws';

const REPO = 'acme-api';
const FOREMAN = 'ct-demo-foreman';
// The Virtual Browser's next picture (a PNG or JPEG of an invented page) and its size, set by the still that shows it.
export const browserPage = { image: null, width: 0, height: 0, url: 'http://localhost:3000/orders' };

function sessions(ago) {
  const s = (id, repo, kind, cli, label, model, agentState, more = {}) => ({ id, repo, kind, cli, label, model, effort: 'high', mode: 'default',
    chatSupported: true, agentState, agentUpdatedAt: ago(40), createdAt: ago(5400), ...more });
  return [
    s(FOREMAN, REPO, 'foreman', 'claude', `${REPO} foreman`, 'claude-opus-5-6', 'working', { agentDetail: 'Bash: npm run test:orders', effort: 'medium' }),
    s('ct-demo-agy', REPO, 'research', 'antigravity', `${REPO} research lane`, 'gemini-4-neon', 'idle'),
    s('ct-demo-codex', REPO, 'research', 'codex', `${REPO} research lane`, 'gpt-6.2-sol', 'idle'),
    s('ct-demo-fast', REPO, 'fast', 'claude', `${REPO} fast lane`, 'claude-sonnet-5-6', 'done', { agentDoneAt: ago(420) }),
    s('ct-demo-web', 'acme-web', 'foreman', 'claude', 'acme-web foreman', 'claude-opus-5-6', 'idle'),
    s('ct-demo-web-codex', 'acme-web', 'research', 'codex', 'acme-web research lane', 'gpt-6.2-sol', 'working', { agentDetail: 'Reading src/checkout' }),
    s('ct-demo-web-open', 'acme-web', 'research', 'opencode', 'acme-web research lane', '', 'idle'),
  ];
}

function foremanEvents(ago) {
  let n = 0;
  const ev = (kind, sec, more) => { n += 1; return { id: `e${n}`, kind, ts: ago(sec), rev: 1, ...more }; };
  const tool = (sec, stepKind, label, input, output, durationSec, status = 'ok') => ev('tool', sec, { callId: `c${sec}`, tool: stepKind, stepKind, label, input, output, durationSec, status });
  return [
    ev('user', 600, { text: 'What happened to #44? The Board says it is blocked.' }),
    tool(590, 'run', 'Read the card record of #44', 'conveyor.sh card 44', 'blocked: tests failed twice', 2),
    tool(586, 'read', 'Read test/webhooks.test.ts', 'test/webhooks.test.ts', '', 1),
    tool(580, 'search', 'Search for the backoff jitter', 'rg jitter src/webhooks', 'src/webhooks/retry.ts:18', 1),
    ev('assistant', 560, { text: 'The build is good. One test is too strict: `test/webhooks.test.ts` wants each retry delay to be exact, but the code adds up to **10% jitter**.\n\n- The work is kept on the card branch.\n- A retry with a note about the jitter fixes only the test.\n\nDo you want me to retry it?' }),
    ev('user', 420, { text: 'Yes, retry it. Then file an issue for a rate limit on POST /orders.' }),
    tool(410, 'run', 'Retry #44 with its kept work', 'conveyor.sh retry 44', 'conveyor: #44 is queued again', 3),
    tool(396, 'read', 'Read src/routes/orders.ts', 'src/routes/orders.ts', '', 1),
    tool(380, 'search', 'Search for an existing limiter', 'rg -i "rate.?limit" src', 'src/middleware/rate-limit.ts', 1),
    tool(352, 'run', 'File the issue and add it to the queue', 'gh issue create --title "Rate limit POST /orders"', 'https://github.com/example/acme-api/issues/52', 4),
    ev('assistant', 340, { text: 'Done.\n\n| Issue | State | Next |\n|---|---|---|\n| #44 Webhook retries | queued again | builds when a slot is free |\n| #52 Rate limit POST /orders | queued, P2 | reuses `src/middleware/rate-limit.ts` |\n\n#41 is in review 2. One thing needs you: the push of #42 stopped, because the pre-push check timed out on a remote lock. The lock is gone now. Do you want me to push?' }),
    ev('user', 95, { text: 'Yes, but first check that the order tests still pass on main.' }),
    tool(80, 'run', 'Update the local copy of main', 'git pull --ff-only', 'Already up to date.', 2),
    tool(40, 'run', 'Run the order tests on main', 'npm run test:orders', '', 0, 'running'),
  ];
}

// The answer to GET (or the ticket's POST) /api/terms..., or null where the demo has none. Times count back from now.
export function termAnswer(pathname, now = Date.now()) {
  const ago = (sec) => new Date(now - sec * 1000).toISOString().replace(/\.\d{3}Z$/, 'Z');
  const list = sessions(ago);
  // A Foreman that asks a question waits for the answer.
  if (chatStory.blocked) Object.assign(list[0], { agentState: 'waiting', agentDetail: '' });
  if (pathname === '/api/terms') return { mode: 'admin', enrolled: true, unlocked: true, sessions: list, targets: [], foremen: [], researchClis: {} };
  if (pathname === '/api/terms/ticket') return { ticket: 'demo' };
  const chat = /^\/api\/terms\/([^/]+)\/chat$/.exec(pathname);
  if (!chat) return null;
  const me = list.find((x) => x.id === chat[1]) || list[0];
  const own = me.id !== FOREMAN ? { events: [] } : chatStory.blocked ? blockedChat(ago) : { events: foremanEvents(ago) };
  return { ...own, cursor: 'demo', hasMore: false, model: me.model, effort: me.effort, usage: { tokens: 184000, limit: 1000000 } };
}

// Which chat the Foreman's session shows: blocked, the still of a blocked card's report and question (foreman.png).
export const chatStory = { blocked: false };

function blockedChat(ago) {
  const tool = (id, sec, stepKind, label) => ({ id, kind: 'tool', ts: ago(sec), rev: 1, callId: id, tool: stepKind, stepKind, label, input: '', output: '', durationSec: 2, status: 'ok' });
  return {
    events: [
      tool('b1', 70, 'run', 'Read the card record of #44'),
      tool('b2', 60, 'read', 'Read test/webhooks.test.ts'),
      { id: 'b3', kind: 'assistant', ts: ago(40), rev: 1, text: '**#44 Retry failed webhook deliveries is blocked.** Its tests failed twice: `test/webhooks.test.ts` wants each retry delay to be exact, but the code adds up to 10% jitter.\n\nThe build and its review are good, and the work is kept.\n\n**I recommend a retry with the kept work**, with a note that the test must allow the jitter.' },
    ],
    prompt: { id: 'demo-question', rev: 1, kind: 'question', cli: 'claude', title: 'What should I do with #44?', choices: [
      { id: '1', label: 'Retry with the kept work (recommended)', description: 'Only the test changes. The review stays as it is.' },
      { id: '2', label: 'Retry fresh', description: 'Build #44 again from the issue.' },
      { id: '3', label: 'Hold #44', description: 'Leave it blocked until you look at it.' },
    ] },
  };
}

// The terminals' sockets: a terminal says nothing (the still shows its Chat); a Browser's gets its status, its one tab
// and one frame of browserPage, in the packet terminal-browser-input.js reads (the meta's length, the meta, the image).
export function termSockets() {
  const server = new WebSocketServer({ noServer: true });
  server.on('connection', (socket, req) => {
    if (!req.url.includes('/browser') || !browserPage.image) return;
    const say = (m) => socket.send(JSON.stringify(m));
    say({ type: 'status', running: true, profileLabel: `${REPO} profile` });
    say({ type: 'tabs', activeTargetId: 't1', tabs: [{ targetId: 't1', title: 'Orders - acme-api', url: browserPage.url }] });
    const { width, height, image } = browserPage;
    const meta = Buffer.from(JSON.stringify({ targetId: 't1', deviceWidth: width, deviceHeight: height, width, height }));
    const head = Buffer.alloc(4);
    head.writeUInt32BE(meta.length);
    socket.send(Buffer.concat([head, meta, image]));
  });
  return server;
}

// GET /api/clis on a one-machine install: four CLIs and the Compact at limits of three.
export function clisAnswer() {
  const cli = (version, latest, path) => ({ version, latest, path, state: version === latest ? 'up-to-date' : 'update-available', canUpdate: true, busyCards: [], busyProcesses: [] });
  const defaults = JSON.parse(execFileSync('python3', ['-B', '-c', 'import compact, json; print(json.dumps(compact.DEFAULTS))'],
    { cwd: new URL('../../conveyor/pylib/', import.meta.url), encoding: 'utf8' }));
  return { twoMachine: false, history: [], drift: { clis: {} },
    host: { clis: { claude: cli('2.4.0', '2.4.0', '/home/dev/.local/bin/claude'), codex: cli('0.160.0', '0.161.0', '/home/dev/.local/bin/codex'),
      antigravity: cli('1.9.2', '1.9.2', '/home/dev/.local/bin/agy'), opencode: cli('1.14.3', '1.14.3', '/home/dev/.local/bin/opencode') } },
    compact: Object.fromEntries(Object.entries(defaults).map(([name, limit]) => [name, { value: String(limit), default: String(limit) }])) };
}

// The page the Virtual Browser shows: an invented local page of acme-api.
export const ORDERS_HTML = `<!doctype html><meta charset="utf-8"><title>Orders - acme-api</title><style>
body{margin:0;font:16px/1.5 system-ui;background:#f6f7f9;color:#1c2330}header{background:#1f3a5f;color:#fff;padding:16px 32px;font-weight:700}
main{padding:28px 32px}h1{margin:0 0 16px;font-size:26px}.cards{display:flex;gap:16px;margin-bottom:20px}.cards div{flex:1;background:#fff;border:1px solid #dde2ea;border-radius:10px;padding:14px}
.cards b{display:block;font-size:24px}table{width:100%;border-collapse:collapse;background:#fff;border:1px solid #dde2ea}th,td{text-align:left;padding:12px 14px;border-bottom:1px solid #e6e9ef}
.ok{color:#127a45}.wait{color:#95600a}button{margin-top:18px;background:#2d62d6;color:#fff;border:0;border-radius:8px;padding:10px 18px;font:600 15px system-ui}</style>
<header>acme-api &middot; Orders</header><main><h1>Recent orders</h1>
<div class="cards"><div>Today<b>128</b></div><div>Open<b>14</b></div><div>Failed webhooks<b>2</b></div></div>
<table><tr><th>Order</th><th>Customer</th><th>Total</th><th>Status</th></tr>
<tr><td>#10482</td><td>customer-118@example.com</td><td>$84.00</td><td class="ok">Paid</td></tr>
<tr><td>#10481</td><td>customer-092@example.com</td><td>$19.50</td><td class="ok">Shipped</td></tr>
<tr><td>#10480</td><td>customer-057@example.com</td><td>$212.00</td><td class="wait">Waiting</td></tr>
<tr><td>#10479</td><td>customer-033@example.com</td><td>$47.25</td><td class="ok">Paid</td></tr>
<tr><td>#10478</td><td>customer-021@example.com</td><td>$63.10</td><td class="ok">Shipped</td></tr></table>
<button>Load older orders</button></main>`;

// A snapshot with Dead Code findings of the Code Audits, on Self-heals.
export function withAudit(snap) {
  const out = JSON.parse(JSON.stringify(snap));
  const id = '0123456789ab';
  const f = (kind, condition, n, name, path, title, caller) => ({ pairId: `${kind}:${String(n).repeat(16)}`, condition, cardN: n, scanId: id,
    kind: kind === 'orphan-module' ? 'File' : 'Function', fix: caller ? 'MOVE-TO-TESTS' : 'DELETE', summary: title, checked: 'No live reference in the repository',
    site: { path, startLine: 12, endLine: 24, quote: `export function ${name}(` }, ...(caller ? { caller: { path: caller, startLine: 8, endLine: 8, quote: `${name}()` } } : {}),
    card: { title, body: `${title}.` } });
  out.panels.declined.data.heals[0].deadcode = { run: { id, state: 'done', commit: 'b81d07a6c4e2f19a0d3b5c7e9f1a2b3c4d5e6f70' }, coverage: { scannedFiles: 214 }, dismissed: [], filed: [],
    open: [
      f('test-only-symbol', 'Test-only', 1, 'resetRateWindow', 'src/middleware/rate-limit.ts', 'Move resetRateWindow into the tests', 'test/rate-limit.test.ts'),
      f('unreferenced-symbol', 'Unreferenced', 2, 'formatLegacyId', 'src/routes/customers.ts', 'Remove the unused formatLegacyId'),
      f('unreferenced-symbol', 'Unreferenced', 3, 'toCsvRow', 'src/lib/export.ts', 'Remove the unused toCsvRow'),
      f('orphan-module', 'Unreferenced', 4, 'oldRetryQueue', 'src/webhooks/queue-v1.ts', 'Delete the orphan module queue-v1.ts'),
    ] };
  return out;
}

// The split parts shown as plain cards with their own numbers: a part's long name wraps in the narrow dock.
export function shortIds(node) {
  if (!node || typeof node !== 'object') return node;
  // Four cards run at once at times: the host has a slot for each.
  if (node.cap === 3) node.cap = 4;
  const n = { 'Add cursor query helper for /invoices': 53, 'Serialize next_cursor metadata in /invoices': 54 }[node.title];
  if (n) Object.assign(node, { issue: n, part: null, name: null, parent: null });
  Object.values(node).forEach(shortIds);
  return node;
}

// A snapshot with a second invented project, for the Pulse dock beside the Terminal: its cards at other steps.
// keep says which of the demo's blocked cards the still's story still has; by default the stopped push alone.
export function withSecondProject(snap, keep = (c) => c.push) {
  const out = JSON.parse(JSON.stringify(snap)), web = 'acme-web';
  const { machine, belt } = out.panels;
  const titles = [[108, 'Add address autocomplete to checkout', 'tests'], [111, 'Fix the total when a coupon is removed', 'fix1'], [112, 'Show order history on the account page', 'build']];
  const names = ['Build', 'Review', 'Fix', 'Test', 'Land', 'Push'];
  const from = belt.data.cards[0];
  const card = (issue) => `c20270101T120000-acme-web-${issue}`;
  const url = (issue) => `https://github.com/example/acme-web/issues/${issue}`;
  if (from) {
    titles.forEach(([issue, title, step], i) => {
      const at = { build: 0, fix1: 2, tests: 3 }[step];
      const now = from.track.steps[from.track.at].state;
      belt.data.cards.push({ ...from, repo: web, issue, title, card: card(issue), url: url(issue), step: step.replace(/\d+$/, ''), review: null, doneWhen: null, usd: [3.1, 2.2, 0.6][i], part: null, name: null,
        model: 'claude-sonnet-5-6', live: { ...from.live, action: ['Bash: npm test', 'Edit: src/cart/total.ts', 'Edit: src/account/history.tsx'][i] },
        track: { ...from.track, at, tests: null, files: null, steps: names.map((name, k) => ({ name, state: k < at ? 'done' : k === at ? now : 'todo', sec: k < at ? 240 - k * 40 : null })) } });
    });
  }
  const p = machine.data.projects[0];
  machine.data.repos.push(web);
  // Each project says what it has still to push: without it the dock's Push figure is "not known".
  Object.assign(p, { push: true, unpushed: out.panels.board.data.unpushed });
  machine.data.projects.push({ ...p, repo: web, used: titles.length, cap: 4, needs: [], held: [], waiting: [], landedToday: 3, todayUsd: 5.9, unpushed: [],
    pushLast: { sha: '9b7d3a2', ok: true, time: out.panels.board.data.pushLast?.time },
    queue: [{ repo: web, card: null, issue: 114, title: 'Lazy-load product images', url: url(114) }],
    belt: titles.map(([issue, title, step]) => ({ repo: web, card: card(issue), issue, title, step, url: url(issue) })) });
  machine.data.used += titles.length;
  // The chat's story: #44 is queued again, and the one thing that needs the person is the push of #42.
  const { cards, entries } = out.panels.needs.data;
  Object.assign(cards, { blocked: cards.blocked.filter(keep), asks: [], pipeline: [] });
  entries.shutDeps = [];
  out.panels.board.data.blocked = out.panels.board.data.blocked.filter(keep);
  p.needs = [];
  // The dock's hourly rates: each project needs its own.
  const records = out.panels.metrics.data.records;
  records.push({ ...records[0], repo: web });
  shortIds(out.panels);
  machine.data.foremen.push({ ...machine.data.foremen[0], projects: [web], session: 'claude-7c2d' });
  return out;
}

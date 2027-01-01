// SPDX-License-Identifier: Apache-2.0
// jsdom tests for Plan in the /terminal Chat view: the Open in Plan card, its address, and the addresses that get none;
// the → Plan button of a Markdown file link, its Send spec to Plan dialog, and the Plan page of Continue in….
import test, { after, before } from 'node:test';
import assert from 'node:assert/strict';
import { writeFileSync } from 'node:fs';
import { bootTerminalPage, jsonResp, loadLinksHelper, makeChatRouter } from './dashboard-view.terminal-helpers.mjs';
import { read, settle } from './dashboard-view.helpers.mjs';

const ORIGIN = 'https://localhost:8443'; // bootTerminalPage's own address
const PLAN = 'a7f3c912b401';
const LINK = `/?repo=web-app&plan=${PLAN}#plan/decisions`;

// What research-file --plan prints (plan() in conveyor/pylib/foreman/lane_files.py).
const PRINTED = `Plan ${PLAN} in web-app: created · rev 1\nCost: $0.00. No model ran.\nOpen in Plan: ${LINK}\n`;
// What printed it, as the server sends it.
const COMMAND = '"research-file" --plan spec.md --title "Review reports/mockup-demo.html" \\\n  --mockup "reports/login.html"';
// The rows of GET /api/plans?repo=web-app, with the fields of `plan list` that the card reads.
const rows = [{ id: PLAN, name: 'Auth redesign', title: 'Passkeys', spec: { name: 'spec.md', bytes: 4096 }, mockups: [{ name: 'v1' }], spent: 0 }];

const SPEC = 'reports/auth-spec.md';
const REAL = `/work/web-app/${SPEC}`;
const SHA = 'f'.repeat(64);
const MOCKUP = { name: 'auth-mockup.html', path: '/work/web-app/reports/auth-mockup.html', bytes: 39117, oversize: false };
const MOCKUP_PATH = 'reports/auth-mockup.html'; // MOCKUP, as an agent writes its path in Chat
const COMMAND_PATH = 'reports/login.html'; // the mockup that COMMAND names
// HTML files that no one names as a mockup: one that the spec names as a page, two with a mockup's name in another folder,
// and one with "mockup" in its name that the spec and the title in COMMAND only mention.
const PAGE_PATH = 'reports/auth.html';
const DOCS_PATH = 'docs/pages/login.html';
const OTHER_PATH = 'docs/auth-mockup.html';
const MENTION_PATH = 'reports/mockup-demo.html';
const SPEC_TEXT = '# Passkeys\n\nMockup: `auth-mockup.html`. Change `auth.html` to match the mockup. Ignore `mockup-demo.html`.\n';
const FILES = {
  'reports/test-synthesis.md': '# Combined review of the live tests',
  'reports/probe-results.md': '# Plan',
  'reports/login-spec.md': '# Review',
  'reports/issue-login.md': '# Login\n## Done when',
  'reports/notes.md': '# REVIEW of login\n## Acceptance criteria',
  'reports/inspect.md': '# Code-My-Spec\n~~~md\n## Done when\n~~~',
  'reports/draft.md': '```\n# Review\n```\n## 2. Implementation phases',
};
const SIZES = { [SPEC]: 18842, [REAL]: 18842, [MOCKUP_PATH]: MOCKUP.bytes, [COMMAND_PATH]: 1024, [PAGE_PATH]: 2048, [OTHER_PATH]: 3072,
  [MENTION_PATH]: 4096, [DOCS_PATH]: 2048, '/tmp/review/reports/login.html': 512, '/work/web-app/reports/login.html': 1024 };
// Each chip of the page's Chat, with plan the text of the → Plan button.
const chipsWith = (plan) => ['docs/old.markdownSize not read', `${MOCKUP_PATH}38.2 KiB · HTML mockup`, `${SPEC}18.4 KiB${plan}`,
  `${COMMAND_PATH}1.0 KiB · HTML mockup`];
// The end of the page's last message: links with no text of their own beside them.
const PLAIN_END = `, ${PAGE_PATH}, ${OTHER_PATH}, ${MENTION_PATH}, ${DOCS_PATH} and docs/run.txt.`;
const match = (over = {}) => ({ id: PLAN, rev: 4, title: 'Auth redesign', state: 'ready', name: 'auth-spec.md', sourcePath: REAL, inSync: false, ...over });
// A preview's answer, with the fields that _preview() in dashboard_server_term_plan.py gives.
const preview = (over = {}) => ({ repo: 'web-app', repos: ['api', 'web-app'], title: 'Passkeys',
  spec: { name: 'auth-spec.md', path: REAL, bytes: 18842, lines: 214, sha256: SHA,excerpt: '# Passkeys' },
  siblingMockups: [MOCKUP], matchingPlans: [], ...over });
const brief = { brief: '# Handoff to codex (lane-fast)\nProject: web-app', warnings: [],
  packet: { repo: 'web-app', gitSha: '39458ca7b0112233', changedFiles: [], originalTask: 'Redesign  the login\nwith passkeys' } };

// What the host answers, by a test: seed(body) for POST plan-seed, older for the pages of the transcript before the newest
// (cursor -> answer, 'b1' the first), brief for POST handoff, links (the path of a symlink -> the file it opens), and every
// body the page sent.
const host = { seed: null, older: null, brief, links: {}, sent: [], opened: [], tab: {} };

// A page with one Chat session, its user's role, and the host above.
async function boot({ role = 'admin', dead = false, id = 'ct-plan' } = {}) {
  const session = { id, kind: 'lane-fast', repo: 'web-app', label: 'web-app (claude)', cli: 'claude', owner: 'owner',
    attachedCount: 1, cols: 120, rows: 36, dead, chatSupported: true, agentState: 'idle' };
  const chat = makeChatRouter({
    sessions: [session],
    chatReplies: [(url) => {
      const before = new URL(url, ORIGIN).searchParams.get('before');
      if (before) return host.older[before];
      return jsonResp({ source: 'claude', cursor: 'c1', reset: false, hasMore: Boolean(host.older), beforeCursor: host.older && 'b1', events });
    }],
  });
  const events = [
    { id: 't0', kind: 'tool', stepKind: 'read', status: 'ok', label: 'auth.md', output: 'x' },
    { id: 't1', kind: 'tool', stepKind: 'run', status: 'ok', label: 'Send the spec to Plan', command: COMMAND, output: PRINTED },
    { id: 't2', kind: 'tool', stepKind: 'read', status: 'ok', label: 'notes.md', output: PRINTED.replaceAll(PLAN, 'b'.repeat(12)) },
    { id: 'a0', kind: 'assistant', text: 'Older notes: docs/old.markdown' },
    { id: 'a1', kind: 'assistant', text: `The plan is ready: ${LINK}` },
    { id: 'a2', kind: 'assistant', text: `I wrote ${MOCKUP_PATH}, ${SPEC}, ${COMMAND_PATH}${PLAIN_END}` },
  ];
  const page = await bootTerminalPage({
    width: 1280,
    fetchHandler: async (url, opts) => {
      if (url === '/me') return jsonResp({ user: 'owner', role });
      if (url === '/api/terms') {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: [session], foremen: [],
          targets: [{ kind: 'shell-local', repo: 'api', label: 'api shell' }, { kind: 'shell-local', repo: 'web-app', label: 'web-app shell' }] });
      }
      if (String(url).endsWith('/plan-seed')) {
        const body = JSON.parse(opts.body);
        host.sent.push(body);
        return host.seed(body);
      }
      if (String(url).endsWith('/handoff')) return jsonResp(host.brief);
      if (String(url).includes('/file?path=')) {
        // As TERM_SESSION_ID in dashboard_term_state.py: the real route refuses any other ID.
        if (!/^\/api\/terms\/[A-Za-z0-9][A-Za-z0-9._-]{0,63}\/file\?/.test(url)) return jsonResp('invalid terminal session id', 400);
        const path = new URL(url, ORIGIN).searchParams.get('path');
        const size = Object.hasOwn(FILES, path) ? 1024 : SIZES[path];
        if (!size) return jsonResp('File not found.', 404);
        const headers = new Headers({ 'X-File-Path': host.links[path] || (path.startsWith('/') ? path : `/work/web-app/${path}`) });
        return { ok: true, status: 200, headers, blob: async () => ({ size, text: async () => FILES[path] ?? SPEC_TEXT }) };
      }
      if (String(url).endsWith('/chat/send')) return jsonResp({ ok: true, submitted: true, cancelled: false, paneId: '%1' });
      if (!String(url).startsWith('/api/plans?')) return chat(url, opts);
      return new URL(url, ORIGIN).searchParams.get('repo') === 'web-app' ? jsonResp([...rows])
        : jsonResp('conveyor/host.json has no record', 409);
    },
    setup: (w) => {
      loadLinksHelper(w);
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
      w.open = (url) => { host.opened.push(url); return host.tab; };
    },
  });
  page.doc.querySelector(`#srail-list .sitem[data-session-id="${id}"]`).click();
  await settle();
  await settle();
  return page;
}

let page;
before(async () => { page = await boot(); });
after(() => page?.close());

const render = (text) => page.w.DASH_TERM_CHAT_MD.renderMarkdown(page.doc, text, { sessionId: 'ct-plan' });
const cardsIn = (root) => [...root.querySelectorAll('.chat-plan-card')].map((card) => ({
  title: card.querySelector('strong').textContent,
  id: card.querySelector('.chat-plan-id').textContent,
  repo: card.querySelector('.chat-plan-id').nextElementSibling.textContent,
  action: card.querySelector('a').textContent,
  href: card.querySelector('a').href,
}));
const card = (over = {}) => ({ title: 'Plan', id: PLAN, repo: 'web-app', action: 'Open in Plan →', href: ORIGIN + LINK, ...over });

const metaOf = (root) => [...root.querySelectorAll('.chat-plan-meta > span')].map((s) => s.textContent);
// Draws text on the page, where a card reads its plan's details, and gives the card's meta line.
async function metaOnPage(text) {
  const root = page.doc.body.appendChild(page.doc.createElement('div'));
  root.append(render(text));
  await settle();
  const meta = metaOf(root);
  root.remove();
  return meta;
}

// Bug it catches: the address a command printed stays dead text, its card hides in the closed fold of the steps, a file
// the agent only read makes a card, or the page's link routing opens this localhost Board in the Virtual Browser.
test('the address research-file prints is a card below the steps, and its button opens that address in a new tab', () => {
  const stream = page.doc.querySelector('.chat-stream');
  const printed = stream.querySelector('.chat-run');
  assert.deepEqual(cardsIn(printed), [card({ title: 'Auth redesign' })]);
  assert.equal(printed.querySelector('details .chat-plan-card'), null);
  assert.deepEqual(metaOf(printed), ['Spec imported', PLAN, 'web-app', 'spec.md (4.0 KiB) + v1 mockup', '$0.00 spent']);
  assert.equal(cardsIn(stream).length, 2, 'the message has its card too');
  const open = printed.querySelector('.chat-plan-card a');
  assert.equal(open.target, '_blank');
  const click = new page.w.MouseEvent('click', { bubbles: true, cancelable: true });
  open.dispatchEvent(click);
  assert.equal(click.defaultPrevented, false, 'the page must leave the click to the browser');
});

// Bug it catches: a card says there is no plan because the list it kept is older than the plan.
test('a plan made after the last read of the list shows its details', async () => {
  const id = 'c'.repeat(12);
  rows.push({ id, name: null, title: 'New', spec: null, mockups: [], spent: null });
  assert.deepEqual(await metaOnPage(LINK.replace(PLAN, id)), [id, 'web-app', 'Spend not priced yet']);
});

// Bug it catches: the card rounds the spec's size to 18 KiB, the command that made the plan hides in the closed fold or
// behind the tool's description, or taking it out of the fold puts it after a step that ran later.
test('the command that printed the plan shows directly above its card, and the spec size keeps one decimal', async () => {
  const run = page.doc.querySelector('.chat-stream .chat-run');
  assert.deepEqual([...run.children].map((el) => el.classList[0]), ['chat-run-fold', 'chat-step', 'chat-plan-card', 'chat-run-fold']);
  assert.deepEqual([...run.querySelectorAll('.chat-step')].map((el) => el.dataset.stepId), ['t0', 't1', 't2']);
  assert.deepEqual([...run.querySelectorAll('.chat-run-fold')].map((el) => el.dataset.runKey), ['run:t0', 'run:t2'], 'each fold opens by itself');
  assert.equal(run.querySelector('.is-plan .chat-step-label').textContent, COMMAND);
  const id = '5'.repeat(12);
  rows.push({ id, name: 'Sized', spec: { name: 'spec.md', bytes: 18842 }, mockups: [], spent: 0 });
  assert.equal((await metaOnPage(LINK.replace(PLAN, id))).at(-2), 'spec.md (18.4 KiB)');
});

// Bug it catches: during a planner turn the card leaves out the live spend that the Board's Saved Plan card adds.
test('the spend of a plan in a planner turn has its live spend', async () => {
  const id = '6'.repeat(12);
  rows.push({ id, name: 'Live', spec: null, mockups: [], spent: 1, state: 'running', run: 2, live: { kind: 'chat', run: 2, usd: 0.5 } });
  assert.equal((await metaOnPage(LINK.replace(PLAN, id))).at(-1), '$1.50 spent');
});

// Bug it catches: the card's button has link attributes of its own, which a change to Chat's safe links does not reach.
test('the button of the card is a safe link of Chat with the button class', () => {
  const real = page.w.DASH_TERM_CHAT_MD;
  const made = [];
  page.w.DASH_TERM_CHAT_MD = { ...real, makeSafeLink: (...args) => {
    made.push(real.makeSafeLink(...args));
    return made.at(-1);
  } };
  try {
    const open = render(LINK).querySelector('.chat-plan-card a');
    assert.equal(made.length, 1);
    assert.ok(open === made[0], 'the button must be the link that makeSafeLink() made');
    assert.equal(open.className, 'btn btn-primary');
  } finally {
    page.w.DASH_TERM_CHAT_MD = real;
  }
});

// Bug it catches: a message sent a minute later leaves the old plan name on a card that Chat keeps on the page.
test('a card on the page reads its plan again when Chat draws a new message after a minute', async () => {
  const kept = page.doc.querySelector('.chat-stream [data-group-key="a:a1"] .chat-plan-card');
  const name = () => kept.querySelector('strong').textContent;
  const { now } = page.w.Date;
  const was = rows[0].name;
  const say = async (text) => {
    const input = page.doc.querySelector('.chat-input');
    input.value = text;
    input.dispatchEvent(new page.w.Event('input', { bubbles: true }));
    input.dispatchEvent(new page.w.KeyboardEvent('keydown', { key: 'Enter', bubbles: true, cancelable: true }));
    await settle();
    assert.match(page.doc.querySelector('.chat-stream').textContent, new RegExp(text));
  };
  try {
    rows[0].name = 'Renamed';
    await say('within the minute');
    assert.equal(name(), was);
    page.w.Date.now = () => now() + 61000;
    await say('after the minute');
    assert.equal(name(), 'Renamed');
    assert.ok(kept.isConnected, 'Chat must keep the card, or this case does not test the kept card');
  } finally {
    page.w.Date.now = now;
    rows[0].name = was;
  }
});

// Bug it catches: a read that failed leaves the card waiting, or shows nothing of why.
test('a card whose details cannot be read says why', async () => {
  const gone = 'd'.repeat(12);
  assert.equal((await metaOnPage(LINK.replace(PLAN, gone))).at(-1), `Plan details not read: web-app has no plan ${gone}`);
  assert.equal((await metaOnPage(LINK.replace('web-app', 'other'))).at(-1), 'Plan details not read: conveyor/host.json has no record');
});

// Bug it catches: a form of the link that agents write gets no card, or its card shows or opens another plan or repo.
for (const [name, text, want, left] of [
  ['absolute in a sentence', `See ${ORIGIN}${LINK} now.`, card(), 'See  now.'],
  ['relative on a line of its own', `Ready:\n${LINK}\nDone.`, card(), 'Ready:\n\nDone.'],
  ['relative in a list', `- ${LINK}`, card(), ''],
  ['absolute with an uppercase scheme', `HTTPS${ORIGIN.slice(5)}${LINK}`, card(), ''],
  ['relative between spaces in bold text', `**Open ${LINK} now**`, card(), 'Open  now'],
  ['relative after a space in a quote', `> Ready:\n> ${LINK}`, card(), 'Ready:\n'],
  ['relative between spaces in a table cell', `| Plan |\n|---|\n| ${LINK} |`, card(), 'Plan'],
  ['relative at the line edges of a table with no outer pipes', `Plan | Note\n---|---\n${LINK} | new`, card(), 'PlanNotenew'],
  ['encoded repo', LINK.replace('web-app', 'web%5Fapp%2E2'),
    card({ repo: 'web_app.2', href: ORIGIN + LINK.replace('web-app', 'web%5Fapp%2E2') }), ''],
  ['Markdown link, its label as the title', `[Passkey **auth**](${LINK})`, card({ title: 'Passkey auth' }), ''],
  ['Markdown link whose label repeats the button', `[Open in Plan →](${ORIGIN}${LINK})`, card(), ''],
  ['code span', `\`${LINK}\``, card(), ''],
  ['code span with a space inside each backtick', `Plan: \` ${LINK} \``, card(), 'Plan: '],
  ['code span after a file path in parentheses and a space', `See (docs/board.md) \`${LINK}\``, card(), 'See (docs/board.md) '],
  ['absolute after a foreign address and a space', `https://example.com/path\`v<1\` ${ORIGIN}${LINK}`, card(), 'https://example.com/pathv<1 '],
]) {
  test(`Plan card: ${name}`, () => {
    const root = render(text);
    assert.deepEqual(cardsIn(root), [want]);
    root.querySelector('.chat-plan-card').remove();
    assert.equal(root.textContent, left);
  });
}

// Bug it catches: an address on another site, or one the Board cannot open, passes as a trusted Plan card.
for (const [name, url] of [
  ['another site', `https://evil.example.com${LINK}`],
  ['another port', `https://localhost:9443${LINK}`],
  ['another scheme', `http://localhost:8443${LINK}`],
  ['another site with no scheme', `evil.example.com${LINK}`],
  ['another site, after an apostrophe', `https://evil.example.com/path'${LINK}`],
  ['another site, in emphasis after an apostrophe', `https://evil.example.com/path'**${LINK}**`],
  ['another site with this Board after an apostrophe', `https://evil.example.com/path'${ORIGIN}${LINK}`],
  ['another site with no scheme but //, with this Board after an apostrophe', `//example.com/path'${ORIGIN}${LINK}`],
  ['another site by its host name, with this Board after an apostrophe', `example.com/path'${ORIGIN}${LINK}`],
  ['text after an apostrophe', `${LINK}'/x`],
  ['repo the Board refuses', LINK.replace('web-app', 'acme%2Fweb-app')],
  ['protocol-relative', `//evil.example.com${LINK}`],
  ['a user name in the address', `https://admin@localhost:8443${LINK}`],
  ['another path', `${ORIGIN}/login${LINK.slice(1)}`],
  ['short plan ID', LINK.replace(PLAN, 'a7f3c912b40')],
  ['plan ID not hexadecimal', LINK.replace(PLAN, 'a7f3c912b40g')],
  ['unknown step', LINK.replace('decisions', 'delete')],
  ['text after the step', `${LINK}/x`],
  ['no repo', LINK.replace('web-app', '')],
  ['a # in the repo', LINK.replace('web-app', 'web#app')],
  ['repo that does not decode', LINK.replace('web-app', '%E0%A4%A')],
  ['control character in the repo', LINK.replace('web-app', 'web%0Aapp')],
]) {
  test(`no Plan card: ${name}`, () => {
    for (const text of [url, `[Open in Plan →](${url})`, `\`${url}\``]) {
      const root = render(text);
      assert.deepEqual(cardsIn(root), [], text);
      assert.ok(root.textContent.trim(), `the text must stay: ${text}`);
    }
  });
}

// Bug it catches: Chat judges the text that touches an address, so the tail of another site's address gets a card.
// The owner's rule: an address that any text touches gets no card, also where that text is only a mark.
// A foreign site with no scheme catches a matcher that only looks for :// in the text that touches the address.
for (const [name, text] of [
  ['parentheses', `Ready (${LINK})`],
  ['a full stop', `See ${ORIGIN}${LINK}.`],
  ['a full stop after a code span', `\`${LINK}\`.`],
  ['curly quotes in bold text', `**“${LINK}”**`],
  ['bold marks', `**${LINK}**`],
  ['bold marks around a full address', `**${ORIGIN}${LINK}**`],
  ['bold marks around a code span', `**\`${LINK}\`**`],
  ['emphasis marks around a Markdown link', `*[Open](${LINK})*`],
  ['strikethrough marks at the end', `~~See ${ORIGIN}${LINK}~~`],
  ['angle brackets', `<${ORIGIN}${LINK}>`],
  ['the > of a quote', `>${LINK}`],
  ['the > of a quote before a code span', `>\`${LINK}\``],
  ['the > of the second line of a quote', `> Ready:\n>${ORIGIN}${LINK}`],
  ['the > of a quote inside a quote', `> >${LINK}`],
  ['the > of a quote, in bold text from the line before', `> **Ready:\n>${LINK} now**`],
  ['the > of a quote before a table with no outer pipes', `>${LINK} | new\n> ---|---`],
  ['the pipe before a table cell', `| Plan |\n|---|\n|${LINK} |`],
  ['the pipe after a table cell', `| Plan |\n|---|\n| ${LINK}|`],
  ['the pipe between two cells', `Plan | Note\n---|---\n${LINK}| new`],
  ['the pipe before a table heading', `|${LINK} |\n|---|`],
  ['a word before a code span', `Plan:\`${LINK}\``],
  ['a word after a Markdown link', `[Open](${LINK})now`],
  ['a foreign path before a Markdown link', `https://example.com/path'[Open](${ORIGIN}${LINK})`],
  ['a foreign address with one slash before a Markdown link', `http:/example.com/path'[Open](${ORIGIN}${LINK})`],
  ['a foreign path with no scheme before angle brackets', `example.com/path'<${ORIGIN}${LINK}>`],
  ['a code span with a < in a path with no scheme', `example.com/path\`v<1\`${ORIGIN}${LINK}`],
  ['a code span with a space', `https://example.com/path\`v 1\`${ORIGIN}${LINK}`],
  ['emphasis around the site and a code span with a space', `**https://example.com/path\`v 1\`**${ORIGIN}${LINK}`],
  ['emphasis with a space in the path', `https://example.com/path'**v 1**${ORIGIN}${LINK}`],
  ['a code span after the host name', `example.com\`/path\`${ORIGIN}${LINK}`],
  ['the tail in a code span', `https://example.com/path\`${ORIGIN}${LINK}\``],
  ['the tail after a path on a host with a one-word name', `intranet/path'${ORIGIN}${LINK}`],
  ['a code span inside emphasis in a path with no scheme', `example.com/path'**\`v1\`${ORIGIN}${LINK}**`],
  ['the tail in the label of a link that does not open', `https://example.com/path'[${ORIGIN}${LINK}](nowhere)`],
]) {
  test(`no Plan card for an address that other text touches: ${name}`, () => {
    const root = render(text);
    assert.deepEqual(cardsIn(root), []);
    assert.ok([root, ...root.querySelectorAll('a')].some((el) => el.textContent.includes(LINK) || el.href === ORIGIN + LINK), 'the address must stay');
  });
}

// Bug it catches: a refused address takes the marks after it as its own text, or a refused full address is no link.
test('text with an address that gets no card shows as it does for any other address', () => {
  const root = render(`${LINK}**bold** (${ORIGIN}${LINK}).`);
  assert.equal(root.textContent, `${LINK}bold (${ORIGIN}${LINK}).`);
  assert.equal(root.querySelector('strong').textContent, 'bold');
  assert.deepEqual([...root.querySelectorAll('a')].map((a) => [a.className, a.textContent]), [['chat-link', ORIGIN + LINK]]);
});

// ---- The → Plan button, the Send spec to Plan dialog and the Plan page of Continue in… ----

const $ = (id) => page.doc.getElementById(id);
const fire = (el, type) => el.dispatchEvent(new page.w.Event(type, { bubbles: true, cancelable: true }));
const created = (body) => jsonResp({ plan: PLAN, repo: body.repo, rev: 1, updated: Boolean(body.targetPlanId), url: LINK }, 201);
const answers = (got) => (body) => (body.preview ? jsonResp(got) : created(body));
const chips = (root) => [...root.querySelectorAll('.chat-spec')].map((chip) => chip.textContent);
const shown = (id) => !$(id).hidden;

// Opens the dialog from the button in Chat, with the host's answers.
async function openSend(seed) {
  Object.assign(host, { seed, sent: [], opened: [], tab: {} });
  page.doc.querySelector(`.chat-stream [data-plan-path="${SPEC}"] .chat-spec-plan`).click();
  await settle();
}
async function openPlanPage(seed) {
  Object.assign(host, { seed, sent: [], opened: [], tab: {} });
  page.doc.querySelector('.chat-handoff-btn').click();
  await settle();
  $('handoff-dest-plan').click();
  await settle();
}
async function send(form = 'form-plan-send') {
  fire($(form), 'submit');
  await settle();
}
async function pick(id, value) {
  $(id).value = value;
  fire($(id), 'change');
  await settle();
}
function type(id, text) {
  $(id).value = text;
  fire($(id), 'input');
}

// Bug it catches: a message drawn before the page knew the role never gets its button, a file that is not Markdown gets one,
// the size of the file is not shown, a size that could not be read looks like none, an HTML file that neither the spec nor
// the plan's command names as a mockup, such as docs/pages/login.html, gets a chip with its size and type, or a mockup
// linked before its spec stays a plain link.
test('an admin sees → Plan only on readable plans, never on reviews or results, even after redraw', async () => {
  const stream = page.doc.querySelector('.chat-stream');
  assert.deepEqual(chips(stream), chipsWith('→ Plan'));
  assert.ok(stream.textContent.includes(PLAIN_END), stream.textContent);
  assert.equal(stream.querySelector('.chat-spec-size').title, 'File not found.');
  const paths = Object.keys(FILES);
  const text = paths.join(', ');
  for (let draw = 0; draw < 2; draw += 1) {
    const root = page.w.DASH_TERM_CHAT_MD.renderMarkdown(page.doc, text, { sessionId: 'ct-plan', onSendToPlan() {} });
    page.doc.body.append(root);
    try {
      assert.equal(root.querySelector('.chat-spec-plan'), null);
      await settle();
      assert.deepEqual([...root.querySelectorAll('.chat-spec a')].map(a => a.textContent), paths);
      assert.deepEqual([...root.querySelectorAll('.chat-spec-size')].map(el => el.textContent), paths.map(() => '1.0 KiB'));
      assert.deepEqual([...root.querySelectorAll('.chat-spec-plan')].map(el => el.parentElement.dataset.planPath),
        ['reports/login-spec.md', 'reports/issue-login.md', 'reports/draft.md']);
    } finally {
      root.remove();
    }
  }
});

// Bug it catches: a word of the command that is not the plan's --mockup names a mockup, or a form of --mockup is missed.
for (const [name, command, want] of [
  ['only in the title', 'research-file --plan a.md --title "New --mockup x.html"', []],
  ['of an issue, not of the plan', 'research-file "Tabs" --mockup x.html; research-file --plan a.md', []],
  ['in a comment', 'research-file --plan a.md # --mockup x.html', []],
  ['with = and a space in the path', "research-file --plan=a.md --mockup='my files/x.html'", ['my files/x.html']],
  ['after a heredoc and a comment with an apostrophe', "cat > a.md <<'EOF'\nDon't --mockup y.html\nEOF\n# Don't wait\ncd . && research-file --plan a.md --mockup ./x.html", ['x.html']],
]) {
  test(`the mockup of a plan's command: ${name}`, () => {
    assert.deepEqual([...page.w.DASH_TERM_CHAT_PLAN.commandMockups(command)], want, command);
  });
}

// Bug it catches: the command's quoted path is split at its space, so the file it names stays a plain link, or the file
// whose name is only the part after the space is called the mockup; or a file that is no longer named keeps its chip.
test("a file:// link to the mockup of a plan's command, with a space in its path, says HTML mockup", async () => {
  const opts = { sessionId: 'ct-space' };
  const command = 'research-file --plan reports/spec.md --mockup "/work/web-app/reports/auth draft.html"';
  const root = page.doc.body.appendChild(page.doc.createElement('div'));
  root.append(
    page.w.DASH_TERM_CHAT_RUN.renderToolGroup(page.doc, [{ id: 's1', kind: 'tool', stepKind: 'run', status: 'ok', label: command, output: PRINTED }], opts),
    page.w.DASH_TERM_CHAT_MD.renderMarkdown(page.doc, '[the mockup](file:///work/web-app/reports/auth%20draft.html) and '
      + '[a page](file:///work/web-app/reports/draft.html)', opts),
  );
  await settle();
  const got = chips(root);
  page.w.DASH_TERM_CHAT_PLAN.noteMockups(page.doc, opts.sessionId, 's1', []);
  await settle();
  const message = root.lastElementChild.textContent;
  root.remove();
  assert.deepEqual(got, ['the mockupSize not read · HTML mockup']);
  assert.equal(message.trim(), 'the mockup and a page');
});

// Bug it catches: two paths with the same ending are treated as the same file, two paths to the same file are treated
// as different files, a read failure gives no reason, or the comparison uses a read from before a symlink was replaced.
for (const [id, name, mockup, linked, want, why, first] of [
  ['ct-kind-1', 'another file with the same path ending', '/tmp/review/reports/login.html', COMMAND_PATH, false, ''],
  ['ct-kind-2', 'the same file, from the root in the command', '/work/web-app/reports/login.html', COMMAND_PATH, true, ''],
  ['ct-kind-3', 'the same file, from the root in the link', COMMAND_PATH, '/work/web-app/reports/login.html', true, ''],
  ['ct-kind-4', 'a mockup that cannot be read', '/tmp/gone/reports/login.html', COMMAND_PATH, false, '/tmp/gone/reports/login.html: File not found.'],
  ['ct-kind-5', 'a file that replaced a symlink to the mockup', '/tmp/review/reports/login.html', COMMAND_PATH, false, '', '/tmp/review/reports/login.html'],
]) {
  test(`the mockup chip of a linked HTML file: ${name}`, async () => {
    const opts = { sessionId: id };
    const root = page.doc.body.appendChild(page.doc.createElement('div'));
    try {
      if (first) {
        host.links[linked] = first;
        page.w.DASH_TERM_CHAT_PLAN.noteMockups(page.doc, id, 'first', [linked]);
      }
      root.append(page.w.DASH_TERM_CHAT_MD.renderMarkdown(page.doc, `See ${linked} now.`, opts));
      await settle();
      if (first) {
        assert.match(chips(root).join('\n'), / · HTML mockup$/);
        delete host.links[linked];
        page.w.DASH_TERM_CHAT_PLAN.noteMockups(page.doc, id, 'first', []);
        await settle();
      }
      assert.deepEqual(chips(root), []);
      const command = `research-file --plan reports/spec.md --mockup ${mockup}`;
      root.append(page.w.DASH_TERM_CHAT_RUN.renderToolGroup(page.doc, [
        { id: 'k1', kind: 'tool', stepKind: 'run', status: 'ok', label: command, output: PRINTED }], opts));
      await settle();
      assert.deepEqual(chips(root), want ? [`${linked}1.0 KiB · HTML mockup`] : []);
      assert.equal(root.querySelector('.chat-html').title, why);
    } finally {
      delete host.links[linked];
      root.remove();
    }
  });
}

// Bug it catches: one form of a file link gets no button, or its button sends another path than its link opens.
for (const [name, text, path] of [
  ['plain text with a line', `See ${SPEC}:12.`, SPEC],
  ['code span', `\`${SPEC}\``, SPEC],
  ['Markdown link', `[the spec](${SPEC})`, SPEC],
  ['file address', `[the spec](file://${REAL})`, REAL],
]) {
  test(`→ Plan: ${name}`, async () => {
    const sent = [];
    const root = page.w.DASH_TERM_CHAT_MD.renderMarkdown(page.doc, text, { sessionId: 'ct-plan', onSendToPlan: (p) => sent.push(p) });
    page.doc.body.append(root);
    await settle();
    root.remove();
    root.querySelector('.chat-spec-plan').click();
    assert.deepEqual(sent, [path]);
    assert.equal(new URL(root.querySelector('.chat-spec a').href).searchParams.get('path'), path);
  });
}

// Bug it catches: a member, or the user of a session that has ended, gets a button whose request the host refuses, or does
// not see the sizes and which HTML file is a mockup, or gets a size and type beside an HTML file that is none.
for (const [name, opts] of [['a member', { role: 'member' }], ['a session that has ended', { dead: true }]]) {
  test(`no → Plan button for ${name}`, async () => {
    const other = await boot(opts);
    try {
      const stream = other.doc.querySelector('.chat-stream');
      assert.deepEqual(chips(stream), chipsWith(''));
      assert.ok(stream.textContent.includes(PLAIN_END), stream.textContent);
      assert.equal(stream.querySelector('.chat-spec-plan'), null);
      if (!opts.role) return;
      other.doc.querySelector('.chat-handoff-btn').click();
      await settle();
      assert.equal(other.doc.getElementById('handoff-dest-plan').disabled, true);
      assert.match(other.doc.getElementById('handoff-dest-note').textContent, /Only an admin/);
    } finally {
      other.close();
    }
  });
}

// The choice between a new plan and an existing one, as the user sees it: whether the row shows, then each button's text,
// whether it is the choice, and whether it is off.
const targets = (doc) => {
  const row = doc.getElementById('plan-send-target');
  return [!row.hidden, ...[...row.children].map((b) => [b.textContent, b.getAttribute('aria-pressed') === 'true', b.disabled])];
};

// A part of the page (an open dialog, or the whole body) as a page with no script, for a card's pictures: the Terminal
// page's styles, and what the user typed, checked and chose written as attributes.
function picturePage(live) {
  const copy = live.cloneNode(true);
  copy.querySelectorAll('script').forEach((el) => el.remove());
  const fields = copy.querySelectorAll('input, option');
  live.querySelectorAll('input, option').forEach((el, i) => {
    if (el.matches('option')) fields[i].toggleAttribute('selected', el.selected);
    else if (el.type === 'checkbox') fields[i].toggleAttribute('checked', el.checked);
    else fields[i].setAttribute('value', el.value);
  });
  const doc = live.ownerDocument;
  const css = [...doc.querySelectorAll('link[rel="stylesheet"]')].map((l) => read(l.getAttribute('href').slice(1))).join('\n');
  return `<!doctype html><html data-theme="dark"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width">
<style>${css}</style></head>${live === doc.body ? copy.outerHTML : `<body>${copy.outerHTML}</body>`}</html>`;
}

// Bug it catches: the page that the pictures of the dialog are taken from has no choice of a plan, as when its preview
// names no plan of the file; the choice is out of its place between the file and the title; sync goes off once a new plan
// is chosen; or the new plan is sent as a sync.
test('the pictured dialog has Create new plan chosen and Sync to existing available, and makes a new plan', async () => {
  await openSend(answers(preview({ matchingPlans: [match()] })));
  $('plan-send-target').children[0].click();
  const pictured = new page.w.DOMParser().parseFromString(picturePage($('modal-plan-send')), 'text/html');
  assert.deepEqual(targets(pictured), [true, ['Create new plan', true, false], [`Sync to existing (${PLAN})`, false, false]]);
  const order = [...pictured.querySelectorAll('#plan-send-file, #plan-send-target, #plan-send-title')].map((el) => el.id);
  assert.deepEqual(order, ['plan-send-file', 'plan-send-target', 'plan-send-title']);
  await send();
  assert.deepEqual(host.sent[1],
    { path: REAL, specSha256: SHA, repo: 'web-app', preview: false, title: 'Passkeys', includeMockupPath: MOCKUP.path });
});

// What a static page shows of an element, in order: its text, the value of each field, the chosen option of each list,
// and whether each box is checked. A hidden part shows nothing, and neither does the transparent list of a .wrap-select:
// the user reads the text below it.
function visibleParts(el) {
  if (el.nodeType === 3) return el.data.trim() ? [el.data.trim()] : [];
  if (el.nodeType !== 1 || el.hidden || el.matches('.wrap-select select, option:not([selected])')) return [];
  if (el.matches('input')) return [el.type === 'checkbox' ? el.hasAttribute('checked') : el.getAttribute('value')];
  return [...el.childNodes].flatMap(visibleParts);
}

// Bug it catches: the page that a card's pictures are taken from shows a Plan dialog closed, Continue in… on Another CLI,
// or a dialog without a field, value or button of the approved mockup.
// PLAN_DIALOG_PAGES=<folder> saves each page checked here as <id of the dialog>.html for the pictures. No browser runs here.
for (const [name, id, open, close, parts] of [
  ['Send spec to Plan', 'modal-plan-send', openSend, 'plan-send-cancel',
    ['Send spec to Plan', 'Close', 'auth-spec.md', '18.4 KiB · 214 lines', 'Create new plan', `Sync to existing (${PLAN})`,
      'Plan title', 'Passkeys', 'Project', 'web-app', true, 'Attach auto-detected mockup:', 'auth-mockup.html', '(38.2 KiB)',
      '$0.00 · no model run until confirmed', 'Cancel', 'Open in Plan →']],
  ['the Plan page of Continue in…', 'modal-handoff', openPlanPage, 'handoff-close',
    ['Continue in…', 'Target: Plan page', 'Close', 'Another CLI', 'Plan page', 'Spec source', `${SPEC} (18.4 KiB)`,
      'Plan title', 'Passkeys', 'Target project', 'web-app', true, 'Attach sibling HTML mockup:', 'auth-mockup.html', '(38.2 KiB)',
      'web-app · SHA 39458ca7b', 'Cancel', 'Open in Plan →']],
]) {
  test(`the picture of ${name} has each part of the approved mockup`, async () => {
    await open(answers(preview({ matchingPlans: [match()] })));
    if (id === 'modal-plan-send') $('plan-send-target').children[0].click(); // the mockup shows Create new plan chosen
    const html = picturePage($(id));
    $(close).click();
    const pictured = new page.w.DOMParser().parseFromString(html, 'text/html');
    assert.deepEqual(visibleParts(pictured.body), parts);
    if (process.env.PLAN_DIALOG_PAGES) writeFileSync(`${process.env.PLAN_DIALOG_PAGES}/${id}.html`, html);
  });
}

// Bug it catches: the pictures show the dialogs alone, without the Chat section of the approved mockup: the command, the
// imported Plan card below it, and the spec with its size and → Plan.
// PLAN_DIALOG_PAGES saves this page too, as chat.html. It is a page of its own, as the cases above send messages and rename
// the plan on the shared one.
test('the picture of Chat has the command, the imported Plan card below it and the link of the spec', async () => {
  const own = await boot();
  const html = picturePage(own.doc.body);
  own.close();
  const shown = visibleParts(new page.w.DOMParser().parseFromString(html, 'text/html').body);
  const from = (text, count) => shown.slice(shown.indexOf(text), shown.indexOf(text) + count);
  assert.deepEqual(from('Auth redesign', 7),
    ['Auth redesign', 'Spec imported', PLAN, 'web-app', 'spec.md (4.0 KiB) + v1 mockup', '$0.00 spent', 'Open in Plan →']);
  assert.ok(shown.slice(0, shown.indexOf('Auth redesign')).includes(COMMAND), 'the command is above the card');
  assert.deepEqual(from(SPEC, 3), [SPEC, '18.4 KiB', '→ Plan']);
  if (process.env.PLAN_DIALOG_PAGES) writeFileSync(`${process.env.PLAN_DIALOG_PAGES}/chat.html`, html);
});

// Bug it catches: the dialog writes before the user confirms, hides a fact of the file, or drops an edit of the user.
test('the dialog previews the file, then makes a new plan with the edited title and opens its address', async () => {
  await openSend(answers(preview()));
  assert.deepEqual(host.sent, [{ path: SPEC, preview: true }]);
  assert.equal($('plan-send-file').textContent, 'auth-spec.md');
  assert.equal($('plan-send-facts').textContent, '18.4 KiB · 214 lines');
  assert.equal($('plan-send-title').value, 'Passkeys');
  assert.equal($('plan-send-repo').value, 'web-app');
  assert.equal(shown('plan-send-target'), false, 'no plan to sync to');
  type('plan-send-title', '  Passkey login ');
  await send();
  assert.deepEqual(host.sent[1],
    { path: REAL, specSha256: SHA, repo: 'web-app', preview: false, title: 'Passkey login', includeMockupPath: MOCKUP.path });
  assert.deepEqual(host.opened, [LINK]);
  assert.equal(shown('modal-plan-send'), false);
});

// Bug it catches: a spec that differs makes a second plan, or the sync sends a title or mockup, which the host refuses.
test('a changed spec syncs to its plan by default, with a warning, and can make a new plan instead', async () => {
  await openSend(answers(preview({ matchingPlans: [match()] })));
  const [fresh, sync] = $('plan-send-target').children;
  assert.equal(sync.textContent, `Sync to existing (${PLAN})`);
  assert.equal(sync.getAttribute('aria-pressed'), 'true');
  assert.match($('plan-send-stale').textContent, /drafts and reviews become stale/);
  assert.deepEqual([shown('plan-send-stale'), shown('plan-send-insync'), shown('plan-send-mockups')], [true, false, false]);
  assert.equal($('plan-send-submit').textContent, 'Update & open Plan →');
  fresh.click();
  assert.deepEqual([shown('plan-send-stale'), shown('plan-send-mockups'), $('plan-send-title').value], [false, true, 'Passkeys']);
  sync.click();
  await send();
  assert.deepEqual(host.sent[1], { path: REAL, specSha256: SHA, repo: 'web-app', preview: false, targetPlanId: PLAN, targetRev: 4 });
});

// Bug it catches: a file edited after the preview updates a plan that the dialog showed as in sync, with no stale warning,
// or the new preview drops the target that the user chose.
for (const [name, target, warns] of [['a sync', 1, true], ['a new plan', 0, false]]) {
  test(`${name} of a file that changed after the preview shows the new preview and waits for the user`, async () => {
    const next = 'e'.repeat(64);
    let now = preview({ matchingPlans: [match({ inSync: true })] });
    await openSend((body) => {
      if (body.preview) return jsonResp(now);
      return body.specSha256 === now.spec.sha256 ? created(body) : jsonResp('The spec changed after the preview.', 409);
    });
    $('plan-send-target').children[target].click();
    now = preview({ matchingPlans: [match()] });
    now.spec.sha256 = next;
    await send();
    assert.equal($('plan-send-error').textContent, 'The spec changed after the preview.');
    assert.deepEqual([shown('plan-send-stale'), shown('plan-send-insync'), host.opened.length], [warns, false, 0]);
    assert.equal($('plan-send-target').children[target].getAttribute('aria-pressed'), 'true');
    await send();
    assert.deepEqual([host.sent.at(-1).specSha256, host.sent.at(-1).targetPlanId], [next, warns ? PLAN : undefined]);
    assert.deepEqual(host.opened, [LINK]);
  });
}

// Bug it catches: a spec that its plan already has shows the stale warning.
test('a spec that its plan already has shows Already in sync and no warning', async () => {
  await openSend(answers(preview({ matchingPlans: [match({ inSync: true })] })));
  assert.deepEqual([shown('plan-send-insync'), shown('plan-send-stale')], [true, false]);
  assert.equal($('plan-send-submit').textContent, 'Open in Plan →');
  $('plan-send-cancel').click();
});

// Bug it catches: the plan of another folder's file with the same name is offered, so a sync replaces that file's spec.
test('a plan that only has the same file name is not offered', async () => {
  const other = match({ id: 'c'.repeat(12), sourcePath: '/work/other/auth-spec.md' });
  await openSend(answers(preview({ matchingPlans: [other] })));
  assert.equal(shown('plan-send-target'), false);
  await send();
  assert.equal('targetPlanId' in host.sent[1], false);
  await openSend(answers(preview({ matchingPlans: [match(), other] })));
  assert.deepEqual([...$('plan-send-target').children].map((b) => b.textContent), ['Create new plan', `Sync to existing (${PLAN})`]);
  $('plan-send-cancel').click();
});

// Bug it catches: another project keeps the plans of the first one, or its preview drops the edited title, or attaches
// the mockup that the user took out.
test('another project is previewed again and keeps the edits', async () => {
  await openSend((body) => (body.preview
    ? jsonResp(preview({ repo: body.repo || 'web-app', matchingPlans: body.repo ? [] : [match()] })) : created(body)));
  $('plan-send-target').children[0].click();
  type('plan-send-title', 'Mine');
  $('plan-send-mockups').querySelector('input').click();
  await pick('plan-send-repo', 'api');
  assert.deepEqual(host.sent[1], { path: SPEC, preview: true, repo: 'api' });
  assert.equal(shown('plan-send-target'), false);
  await send();
  assert.deepEqual(host.sent[2], { path: REAL, specSha256: SHA, repo: 'api', preview: false, title: 'Mine' });
});

// Bug it catches: a mockup over the limit is sent, or is off with no reason.
test('an oversize mockup cannot be attached and says why', async () => {
  await openSend(answers(preview({ siblingMockups: [{ ...MOCKUP, oversize: true }] })));
  const box = $('plan-send-mockups').querySelector('input');
  assert.deepEqual([box.checked, box.disabled], [false, true]);
  assert.match($('plan-send-mockups').textContent, /auth-mockup\.html \(38\.2 KiB\) Too large/);
  await send();
  assert.equal('includeMockupPath' in host.sent[1], false);
});

// Bug it catches: a preview that failed closes the dialog, hides its reason, or can be submitted.
test('a preview error stays in the open dialog', async () => {
  await openSend(() => jsonResp('The spec is not UTF-8 text.', 400));
  assert.equal($('plan-send-error').textContent, 'Could not read the spec: The spec is not UTF-8 text.');
  assert.deepEqual([shown('modal-plan-send'), $('plan-send-submit').disabled], [true, true]);
  $('plan-send-close').click();
});

// Bug it catches: a refusal closes the dialog or stays hidden, or a submission with no project or title reaches the host.
test('field and submission errors stay in the open dialog, which can submit again', async () => {
  await openSend((body) => (body.preview ? jsonResp(preview({ repo: body.repo || null })) : jsonResp('the host is not reachable', 502)));
  await send();
  assert.equal($('plan-send-error').textContent, 'Choose a project.');
  await pick('plan-send-repo', 'api');
  type('plan-send-title', '   ');
  await send();
  assert.equal($('plan-send-error').textContent, 'Enter a title of 1 to 80 characters.');
  assert.equal(host.sent.filter((b) => !b.preview).length, 0);
  type('plan-send-title', 'Mine');
  await send();
  assert.equal($('plan-send-error').textContent, 'the host is not reachable');
  assert.deepEqual([shown('modal-plan-send'), $('plan-send-submit').disabled, host.opened.length], [true, false, 0]);
  $('plan-send-close').click();
});

// Bug it catches: a blocked tab loses the plan, or a second submission makes a second plan.
test('a blocked tab leaves the plan card in the dialog', async () => {
  await openSend(answers(preview()));
  host.tab = null;
  await send();
  assert.deepEqual(cardsIn($('plan-send-result')).map((c) => c.href), [ORIGIN + LINK]);
  assert.equal($('plan-send-submit').disabled, true);
  $('plan-send-close').click();
});

// Bug it catches: a plan saved after the user closed the dialog opens a tab over their work, or is never mentioned.
test('a submission that ends after the dialog closed shows a notice and opens no tab', async () => {
  let finish;
  await openSend((body) => (body.preview ? jsonResp(preview()) : new Promise((done) => { finish = () => done(created(body)); })));
  await send();
  $('plan-send-close').click();
  finish();
  await settle();
  assert.deepEqual(host.opened, []);
  assert.match($('term-notice-text').textContent, new RegExp(`Plan ${PLAN} in web-app is saved`));
});

// Bug it catches: a dialog closed while its submission still runs forgets it, so the same source sent again from the reopened
// dialog makes a second plan.
for (const [name, open, close, form, error, result] of [
  ['Send spec to Plan', openSend, 'plan-send-cancel', 'form-plan-send', 'plan-send-error', 'plan-send-result'],
  ['Continue in…', openPlanPage, 'handoff-cancel', 'form-handoff', 'handoff-plan-error', 'handoff-plan-result'],
]) {
  test(`${name} opened again during a submission waits for it and sends no second one`, async () => {
    const posted = [];
    const seed = (body) => {
      if (body.preview) return jsonResp(preview());
      return new Promise((done) => { posted.push((answer) => done(answer || created(body))); });
    };
    await open(seed);
    await send(form);
    $(close).click();
    await open(seed);
    await send(form);
    assert.equal(posted.length, 1, 'sent again while the first runs');
    posted[0]();
    await settle();
    assert.deepEqual(cardsIn($(result)).map((c) => c.href), [ORIGIN + LINK]);
    await send(form);
    assert.equal(posted.length, 1, 'sent again after the first was saved');
    // A submission that failed saved nothing, so the reopened dialog can send.
    $(close).click();
    await open(seed);
    await send(form);
    $(close).click();
    await open(seed);
    posted[1](jsonResp('the host is not reachable', 502));
    await settle();
    assert.equal($(error).textContent, '');
    await send(form);
    assert.equal(posted.length, 3);
    posted[2]();
    await settle();
    assert.deepEqual(host.opened, [LINK]);
  });
}

// Bug it catches: a save that ends while the reopened dialog is still on Another CLI is forgotten, so Plan page lets the
// same source make a second plan, at once or after the user looked at another source.
for (const source of [`file:${SPEC}`, 'brief']) {
  test(`Continue in… opened again during a save that ends before Plan page is selected does not send again: ${source}`, async () => {
    let finish;
    await openPlanPage((body) => (body.preview ? jsonResp(preview()) : new Promise((done) => { finish = () => done(created(body)); })));
    await pick('handoff-plan-source', source);
    await send('form-handoff');
    $('handoff-cancel').click();
    page.doc.querySelector('.chat-handoff-btn').click();
    await settle();
    finish();
    await settle();
    $('handoff-dest-plan').click();
    await settle();
    await pick('handoff-plan-source', 'file:docs/old.markdown');
    await pick('handoff-plan-source', source);
    await send('form-handoff');
    assert.equal(host.sent.filter((b) => !b.preview).length, 1, 'sent again after the first was saved');
    assert.deepEqual(cardsIn($('handoff-plan-result')).map((c) => c.href), [ORIGIN + LINK]);
    $('handoff-cancel').click();
  });
}

// Bug it catches: the reopened dialog takes a spec that changed since the save for the saved one, as its path or its kind is
// the same, so it links to the old plan and the user cannot send the new text.
for (const source of [`file:${SPEC}`, 'brief']) {
  test(`Continue in… opened again during a save lets the user send a spec that changed since: ${source}`, async () => {
    let spec = preview().spec;
    let finish;
    await openPlanPage((body) => {
      if (body.preview) return jsonResp(preview({ spec }));
      return finish ? created(body) : new Promise((done) => { finish = () => done(created(body)); });
    });
    try {
      await pick('handoff-plan-source', source);
      await send('form-handoff');
      $('handoff-cancel').click();
      page.doc.querySelector('.chat-handoff-btn').click();
      await settle();
      finish();
      await settle();
      spec = { ...spec, sha256: 'e'.repeat(64) };
      host.brief = { ...brief, brief: '# Handoff to claude (lane-fast)\nProject: web-app' };
      $('handoff-dest-plan').click();
      await settle();
      await pick('handoff-plan-source', source);
      assert.deepEqual(cardsIn($('handoff-plan-result')), [], 'the old plan shows for the new text');
      assert.equal($('handoff-submit').disabled, false);
      await send('form-handoff');
      const sent = host.sent.filter((b) => !b.preview).map((b) => b.specSha256 || b.markdown);
      assert.deepEqual(sent, source === 'brief' ? [brief.brief, host.brief.brief] : [SHA, spec.sha256]);
    } finally {
      host.brief = brief;
      $('handoff-cancel').click();
    }
  });
}

// Bug it catches: changed files that Git could not read show as 0 changed files, or the Plan page sends the brief without
// its list and does not say so.
test('changed files that could not be read are told on both pages of Continue in…', async () => {
  const warning = 'Git could not read the changed files, so their list is missing: fatal: index file corrupt';
  host.brief = { ...brief, warnings: [warning], packet: { ...brief.packet, changedFiles: null } };
  try {
    await openPlanPage(answers(preview()));
    assert.match($('handoff-meta').textContent, /changed files not read$/);
    assert.equal($('handoff-warnings').textContent, warning);
    assert.equal($('handoff-plan-error').textContent, '', 'a file source has no list of changed files');
    await pick('handoff-plan-source', 'brief');
    assert.equal($('handoff-plan-error').textContent, warning);
    assert.equal($('handoff-submit').disabled, false);
  } finally {
    host.brief = brief;
    $('handoff-cancel').click();
  }
});

// Bug it catches: the closed Spec source field draws its file in a select, which cuts a long path and its size on a phone.
// jsdom has no layout, so the test reads the text and the style that let it wrap.
test('the Spec source field shows its whole file and size in text that wraps', async () => {
  const style = page.doc.head.appendChild(page.doc.createElement('style'));
  style.textContent = read('terminal.css');
  try {
    await openPlanPage(answers(preview()));
    const select = $('handoff-plan-source');
    const text = select.parentElement.querySelector('.wrap-select-text');
    assert.equal(text.textContent, `${SPEC} (18.4 KiB)`);
    const css = page.w.getComputedStyle(text);
    assert.equal(css.getPropertyValue('overflow-wrap'), 'anywhere');
    assert.notEqual(css.whiteSpace, 'nowrap');
    assert.equal(page.w.getComputedStyle(select).opacity, '0', 'the cut text of the select shows too');
    await pick('handoff-plan-source', 'brief');
    assert.equal(text.textContent, 'Extracted session summary brief');
  } finally {
    style.remove();
    $('handoff-cancel').click();
  }
});

// Bug it catches: a title field that stops at 80 UTF-16 units, which is 40 emoji, where the server takes 80 characters.
test('both title fields take 80 characters, emoji too', async () => {
  // jsdom does not apply maxlength to a typed value, so the fields themselves are checked for it.
  for (const id of ['plan-send-title', 'handoff-plan-title']) assert.equal($(id).maxLength, -1, id);
  await openSend(answers(preview()));
  type('plan-send-title', '🚀'.repeat(81));
  await send();
  assert.equal($('plan-send-error').textContent, 'Enter a title of 1 to 80 characters.');
  type('plan-send-title', '🚀'.repeat(80));
  await send();
  assert.equal(host.sent[1].title, '🚀'.repeat(80));
});

// Bug it catches: a spec that only an older message links is missing from the list, or a page that cannot be read is not told.
test('the Plan page lists the files of every page of the transcript', async () => {
  const say = (id, text, more) => jsonResp({ source: 'claude', cursor: 'c1', reset: false, hasMore: Boolean(more), beforeCursor: more || null,
    events: [{ id, kind: 'assistant', text }] });
  host.older = { b1: say('o2', `Then ${SPEC} and docs/second.md`, 'b2'), b2: say('o1', 'First docs/first.md') };
  const options = () => [...$('handoff-plan-source').options].map((o) => o.textContent);
  try {
    await openPlanPage(answers(preview()));
    await settle();
    assert.deepEqual(options(), [`${SPEC} (18.4 KiB)`, 'docs/old.markdown', 'docs/second.md', 'docs/first.md', 'Extracted session summary brief']);
    assert.equal(shown('handoff-plan-read'), false);
    $('handoff-cancel').click();
    host.older.b2 = jsonResp('the transcript is gone', 404);
    await openPlanPage(answers(preview()));
    await settle();
    assert.deepEqual(options().slice(2), ['docs/second.md', 'Extracted session summary brief']);
    assert.match($('handoff-plan-read').textContent, /a Markdown file can be missing here: the transcript is gone/);
  } finally {
    host.older = null;
    $('handoff-cancel').click();
  }
});

// Bug it catches: Continue in… is off for a session of the build host, so its spec and its brief cannot be sent to Plan.
test('a remote session sends a file and its brief from Continue in…, and no CLI handoff', async () => {
  const other = await boot({ id: 'host-ct-plan' });
  const get = (id) => other.doc.getElementById(id);
  const submit = async () => { get('form-handoff').dispatchEvent(new other.w.Event('submit', { bubbles: true, cancelable: true })); await settle(); };
  try {
    Object.assign(host, { seed: answers(preview()), sent: [], opened: [], tab: {} });
    assert.equal(get('btn-more-handoff').disabled, false);
    for (const source of [`file:${SPEC}`, 'brief']) {
      other.doc.querySelector('.chat-handoff-btn').click();
      await settle();
      assert.match(get('handoff-blocked').textContent, /not supported for remote sessions/);
      assert.equal(get('handoff-submit').disabled, true);
      get('handoff-dest-plan').click();
      await settle();
      get('handoff-plan-source').value = source;
      get('handoff-plan-source').dispatchEvent(new other.w.Event('change', { bubbles: true }));
      await settle();
      await submit();
    }
    assert.deepEqual(host.sent.filter((b) => !b.preview).map((b) => b.path || b.markdown), [REAL, brief.brief]);
    assert.deepEqual(host.opened, [LINK, LINK]);
  } finally {
    other.close();
  }
});

// Bug it catches: the Plan page misses a file of the transcript, sends another source or project, or starts a CLI.
test('the Plan page of Continue in… sends a Markdown file of the transcript', async () => {
  await openPlanPage(answers(preview()));
  assert.deepEqual([...$('handoff-plan-source').options].map((o) => o.textContent),
    [`${SPEC} (18.4 KiB)`, 'docs/old.markdown', 'Extracted session summary brief']);
  assert.equal($('handoff-target-chip').textContent, 'Target: Plan page');
  assert.equal($('handoff-plan-foot').textContent, 'web-app · SHA 39458ca7b');
  assert.match($('handoff-plan-mockups').textContent, /Attach sibling HTML mockup: auth-mockup\.html/);
  await pick('handoff-plan-repo', 'api');
  type('handoff-plan-title', 'From Chat');
  await send('form-handoff');
  assert.deepEqual(host.sent, [{ path: SPEC, preview: true },
    { path: REAL, specSha256: SHA, repo: 'api', preview: false, title: 'From Chat', includeMockupPath: MOCKUP.path }]);
  assert.deepEqual(host.opened, [LINK]);
  assert.equal(shown('modal-handoff'), false);
});

// Bug it catches: the brief is sent as a path or with the mockup of the file before it, or the dialog cannot go back to
// a CLI handoff.
test('the Plan page of Continue in… sends the session brief, and Another CLI still hands off', async () => {
  await openPlanPage(answers(preview()));
  await pick('handoff-plan-source', 'brief');
  assert.equal($('handoff-plan-title').value, 'Redesign the login');
  assert.equal(shown('handoff-plan-mockups'), false);
  $('handoff-dest-cli').click();
  assert.equal($('handoff-submit').textContent, 'Open in Codex');
  await send('form-handoff');
  const posts = page.calls.filter((c) => String(c.url).endsWith('/handoff')).map((c) => JSON.parse(c.opts.body));
  assert.deepEqual(posts.at(-1), { targetCli: 'codex', targetLane: 'lane-fast', preview: false, brief: brief.brief });
  $('handoff-dest-plan').click();
  await send('form-handoff');
  assert.deepEqual(host.sent.at(-1), { markdown: brief.brief, repo: 'web-app', preview: false, title: 'Redesign the login' });
});

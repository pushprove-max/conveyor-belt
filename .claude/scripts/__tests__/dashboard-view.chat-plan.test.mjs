// SPDX-License-Identifier: Apache-2.0
// jsdom tests for Plan links in the /terminal Chat view: the Open in Plan card, its address, and the addresses that get none.
import test, { after, before } from 'node:test';
import assert from 'node:assert/strict';
import { bootTerminalPage, jsonResp, loadLinksHelper, makeChatRouter } from './dashboard-view.terminal-helpers.mjs';
import { settle } from './dashboard-view.helpers.mjs';

const ORIGIN = 'https://localhost:8443'; // bootTerminalPage's own address
const PLAN = 'a7f3c912b401';
const LINK = `/?repo=web-app&plan=${PLAN}#plan/decisions`;

// What research-file --plan prints (plan() in conveyor/pylib/foreman/lane_files.py).
const PRINTED = `Plan ${PLAN} in web-app: created · rev 1\nCost: $0.00. No model ran.\nOpen in Plan: ${LINK}\n`;
// The rows of GET /api/plans?repo=web-app, with the fields of `plan list` that the card reads.
const rows = [{ id: PLAN, name: 'Auth redesign', title: 'Passkeys', spec: { name: 'spec.md', bytes: 4096 }, mockups: [{ name: 'v1' }], spent: 0 }];

let page;
before(async () => {
  const chat = makeChatRouter({
    sessions: [{ id: 'ct-plan', kind: 'lane-fast', repo: 'web-app', label: 'web-app (claude)', cli: 'claude', owner: 'owner',
      attachedCount: 1, cols: 120, rows: 36, dead: false, chatSupported: true, agentState: 'idle' }],
    chatReplies: [{ source: 'claude', cursor: 'c1', reset: false, events: [
      { id: 't1', kind: 'tool', stepKind: 'run', status: 'ok', label: 'research-file --plan spec.md', output: PRINTED },
      { id: 't2', kind: 'tool', stepKind: 'read', status: 'ok', label: 'notes.md', output: PRINTED.replaceAll(PLAN, 'b'.repeat(12)) },
      { id: 'a1', kind: 'assistant', text: `The plan is ready: ${LINK}` },
    ] }],
  });
  page = await bootTerminalPage({
    width: 1280,
    fetchHandler: (url, opts) => {
      if (!String(url).startsWith('/api/plans?')) return chat(url, opts);
      return new URL(url, ORIGIN).searchParams.get('repo') === 'web-app' ? jsonResp([...rows])
        : jsonResp('conveyor/host.json has no record', 409);
    },
    setup: (w) => {
      loadLinksHelper(w);
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
    },
  });
  page.doc.querySelector('#srail-list .sitem[data-session-id="ct-plan"]').click();
  await settle();
  await settle();
});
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

// Bug it catches: a read that failed leaves the card waiting, or shows nothing of why.
test('a card whose details cannot be read says why', async () => {
  const gone = 'd'.repeat(12);
  assert.equal((await metaOnPage(LINK.replace(PLAN, gone))).at(-1), `Plan details not read: web-app has no plan ${gone}`);
  assert.equal((await metaOnPage(LINK.replace('web-app', 'other'))).at(-1), 'Plan details not read: conveyor/host.json has no record');
});

// Bug it catches: a form of the link that agents write gets no card, or its card shows or opens another plan or repo.
for (const [name, text, want, left] of [
  ['absolute with a full stop', `See ${ORIGIN}${LINK}.`, card(), 'See .'],
  ['relative in parentheses', `Ready (${LINK})`, card(), 'Ready ()'],
  ['absolute with an uppercase scheme', `HTTPS${ORIGIN.slice(5)}${LINK}`, card(), ''],
  ['relative in bold quotes', `"**${LINK}**"`, card(), '""'],
  ['encoded repo', LINK.replace('web-app', 'web%5Fapp%2E2'),
    card({ repo: 'web_app.2', href: ORIGIN + LINK.replace('web-app', 'web%5Fapp%2E2') }), ''],
  ['Markdown link, its label as the title', `[Passkey **auth**](${LINK})`, card({ title: 'Passkey auth' }), ''],
  ['Markdown link whose label repeats the button', `[Open in Plan →](${ORIGIN}${LINK})`, card(), ''],
  ['code span', `\`${LINK}\``, card(), ''],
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

// SPDX-License-Identifier: Apache-2.0
// jsdom tests for Account & Security → Connectors (parts/ct-connectors.js) and its wiring in parts/ct-account.js.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { v2, $ } from './dashboard-view.ct2-helpers.mjs';
import { settle } from './dashboard-view.helpers.mjs';

function jsonReply(data, status = 200) {
  return {
    ok: status >= 200 && status < 300,
    status,
    headers: { get: (k) => (String(k).toLowerCase() === 'content-type' ? 'application/json' : '') },
    json: async () => data,
    text: async () => JSON.stringify(data),
  };
}

function connectorFixture(overrides = {}) {
  const defaults = [
    {
      provider: 'telegram',
      label: 'Telegram',
      enabled: true,
      origin: 'https://board.example.ts.net',
      defaultRepo: 'sample',
      credentials: { botToken: { configured: true, hint: '••••7890' } },
      toggles: { notifications: true, richContent: true, decisionReplies: true, commands: false, directApprovals: false },
      paired: { peerId: '@dev_owner', chatId: '42', user: 'alice', pairedAt: '2026-12-30T10:00:00Z' },
      lastStatus: { ok: true, status: 'ok', reason: 'Connected', at: '2026-12-30T10:05:00Z' },
      wsprotoAvailable: true,
      wsprotoNote: '',
    },
    {
      provider: 'slack',
      label: 'Slack',
      enabled: true,
      origin: '',
      defaultRepo: '',
      credentials: {
        botToken: { configured: true, hint: '••••xoxb' },
        appToken: { configured: true, hint: '••••xapp' },
      },
      toggles: { notifications: true, richContent: false, decisionReplies: false, commands: false, directApprovals: false },
      paired: null,
      lastStatus: { ok: true, status: 'ok', reason: 'Ready to pair', at: '2026-12-30T10:05:00Z' },
      wsprotoAvailable: true,
      wsprotoNote: '',
    },
    {
      provider: 'discord',
      label: 'Discord',
      enabled: false,
      origin: '',
      defaultRepo: '',
      credentials: { botToken: { configured: false, hint: '' } },
      toggles: { notifications: true, richContent: false, decisionReplies: false, commands: false, directApprovals: false },
      paired: null,
      lastStatus: null,
      wsprotoAvailable: true,
      wsprotoNote: '',
    },
    {
      provider: 'imessage',
      label: 'iMessage',
      enabled: false,
      origin: '',
      defaultRepo: '',
      credentials: { dbPath: { configured: false, hint: '' } },
      toggles: { notifications: true, richContent: false, decisionReplies: false, commands: false, directApprovals: false },
      paired: null,
      lastStatus: { ok: false, status: 'fda-missing', reason: 'unable to open database file', at: '2026-12-30T10:05:00Z' },
      wsprotoAvailable: true,
      wsprotoNote: '',
    },
  ];
  return defaults.map((it) => (overrides[it.provider] ? { ...it, ...overrides[it.provider] } : it));
}

function makeConnectorsPage({ me, connectors, onPost }) {
  const calls = [];
  const items = connectors.map((c) => structuredClone(c));
  const w = v2({ query: '?tab=overview' });
  w.fetch = async (url, opts = {}) => {
    const method = (opts.method || 'GET').toUpperCase();
    const body = opts.body ? JSON.parse(opts.body) : null;
    calls.push({ method, url: String(url), body });
    if (url === 'me') return jsonReply(me);
    if (url === 'users') return jsonReply({ me: me.user, users: [me], noLoginHere: true });
    if (url === '/api/connectors' && method === 'GET') {
      return jsonReply({ connectors: items.map((c) => structuredClone(c)) });
    }
    if (String(url).startsWith('/api/connectors/') && method === 'POST') {
      if (onPost) {
        const custom = onPost(String(url), body, items);
        if (custom) return custom;
      }
      const target = items.find((c) => c.provider === body.provider);
      if (url === '/api/connectors/toggles') {
        Object.assign(target.toggles, body.toggles);
        return jsonReply({ provider: target.provider, toggles: { ...target.toggles } });
      }
      if (url === '/api/connectors/configure') {
        if (typeof body.enabled === 'boolean') target.enabled = body.enabled;
        if (typeof body.origin === 'string') target.origin = body.origin;
        if (typeof body.defaultRepo === 'string') target.defaultRepo = body.defaultRepo;
        if (body.credentials) {
          for (const [k, v] of Object.entries(body.credentials)) {
            target.credentials[k] = v ? { configured: true, hint: `••••${v.slice(-4)}` } : { configured: false, hint: '' };
          }
        }
        return jsonReply(structuredClone(target));
      }
      if (url === '/api/connectors/pair') {
        return jsonReply({ provider: body.provider, code: 'AbCdEf123456', expiresAt: new Date(w.Date.now() + 600_000).toISOString() });
      }
      if (url === '/api/connectors/test') {
        target.lastStatus = { ok: true, status: 'ok', reason: 'Connected as bot', at: new Date().toISOString() };
        return jsonReply({ ok: true, status: 'ok', reason: 'Connected as bot', sent: Boolean(target.paired) });
      }
      if (url === '/api/connectors/revoke') {
        target.paired = null;
        return jsonReply({ ok: true, provider: body.provider, revoked: true });
      }
    }
    return jsonReply({}, 404);
  };
  return { w, calls, items };
}

const ADMIN = { user: 'alice', role: 'admin', local: false, created: '2026-01-01T00:00:00Z', devices: [] };
const LOCAL = { user: 'local', role: 'admin', local: true, created: '2026-01-01T00:00:00Z', devices: [] };
const MEMBER = { user: 'bob', role: 'member', local: false, created: '2026-01-01T00:00:00Z', devices: [] };

// Bug it catches: Connectors tab shown to members, omitted for admins or LOCAL, or fetching /api/connectors before the tab opens.
test('Connectors tab: visible to admins and LOCAL, omitted for members, and fetches lazily on open', async () => {
  const memberPage = makeConnectorsPage({ me: MEMBER, connectors: connectorFixture() });
  try {
    await memberPage.w.CT_ACCOUNT.open(null, 'me');
    await settle();
    assert.equal($(memberPage.w, '#acc-tab-connectors'), null, 'member must not see Connectors tab');
    assert.equal(memberPage.calls.some((c) => c.url === '/api/connectors'), false, 'member must never fetch /api/connectors');
    assert.deepEqual(Array.from(memberPage.w.CT_ACCOUNT.rules.tabsOf(MEMBER), ([id]) => id), ['me', 'voice']);
  } finally {
    memberPage.w.close();
  }

  const localPage = makeConnectorsPage({ me: LOCAL, connectors: connectorFixture() });
  try {
    assert.ok(localPage.w.CT_ACCOUNT.rules.tabsOf(LOCAL).some(([id]) => id === 'connectors'), 'LOCAL must include connectors tab');
    await localPage.w.CT_ACCOUNT.open(null, 'users');
    await settle();
    assert.ok($(localPage.w, '#acc-tab-connectors'), 'LOCAL must render Connectors tab button');
    assert.equal(localPage.calls.some((c) => c.url === '/api/connectors'), false, 'must not fetch before tab is clicked');
    $(localPage.w, '#acc-tab-connectors').click();
    await settle();
    assert.equal(localPage.calls.filter((c) => c.url === '/api/connectors' && c.method === 'GET').length, 1, 'opens and fetches /api/connectors lazily');
  } finally {
    localPage.w.close();
  }
});

// Bug it catches: one of the 4 providers missing, wrong status chip across Connected/Pairing/Needs FDA/Off,
// or missing remediation notices for wsproto, Full Disk Access, and iMessage on Linux.
test('Connectors cards: renders all 4 providers across Connected, Pairing, Needs FDA, Off and remediation notices', async () => {
  const page = makeConnectorsPage({ me: ADMIN, connectors: connectorFixture() });
  try {
    await page.w.CT_ACCOUNT.open(null, 'connectors');
    await settle();
    const expected = [
      ['telegram', 'connected', 'Connected'],
      ['slack', 'pairing', 'Pairing'],
      ['discord', 'off', 'Off'],
      ['imessage', 'fda-missing', 'Needs FDA'],
    ];
    for (const [id, key, label] of expected) {
      const btn = $(page.w, `#conn-select-${id}`);
      assert.ok(btn, `missing selector button for ${id}`);
      assert.equal(btn.dataset.connStatus, key, `${id} status key`);
      assert.ok(btn.textContent.includes(label), `${id} label should include ${label}, got ${btn.textContent}`);
    }
    assert.ok($(page.w, '#account-body').textContent.includes('Paired · @dev_owner'), 'Telegram shows paired peer');

    $(page.w, '#conn-select-imessage').click();
    await settle();
    const fdaNote = $(page.w, '#conn-remediation-imessage');
    assert.ok(fdaNote, 'iMessage FDA remediation banner must show');
    assert.match(fdaNote.textContent, /Full Disk Access/, 'FDA remediation names Full Disk Access');
    assert.match(fdaNote.textContent, /chat\.db/, 'FDA remediation names chat.db');
  } finally {
    page.w.close();
  }

  const envPage = makeConnectorsPage({
    me: ADMIN,
    connectors: connectorFixture({
      slack: {
        ...connectorFixture()[1],
        wsprotoAvailable: false,
        wsprotoNote: 'wsproto is not installed in the Board Python environment; run /conveyor-belt:setup to enable Slack and Discord outbound WebSockets',
      },
      imessage: {
        ...connectorFixture()[3],
        lastStatus: { ok: false, status: 'unsupported-os', reason: 'iMessage connector requires a macOS host', at: '2026-12-30T10:05:00Z' },
      },
    }),
  });
  try {
    await envPage.w.CT_ACCOUNT.open(null, 'connectors');
    await settle();
    assert.equal($(envPage.w, '#conn-select-slack').dataset.connStatus, 'wsproto-missing');
    $(envPage.w, '#conn-select-slack').click();
    await settle();
    assert.match($(envPage.w, '#conn-remediation-slack').textContent, /\/conveyor-belt:setup/, 'wsproto notice names setup command');

    assert.equal($(envPage.w, '#conn-select-imessage').dataset.connStatus, 'unavailable');
    $(envPage.w, '#conn-select-imessage').click();
    await settle();
    assert.match($(envPage.w, '#conn-remediation-imessage').textContent, /macOS host/, 'Linux notice explains iMessage requires macOS');
  } finally {
    envPage.w.close();
  }
});

// Bug it catches: capability tier switches updating more than one flag, sending `as`, or failing to reflect server toggles.
test('Connectors capability tiers: toggles all 4 tiers independently via POST /api/connectors/toggles', async () => {
  const page = makeConnectorsPage({ me: ADMIN, connectors: connectorFixture() });
  try {
    await page.w.CT_ACCOUNT.open(null, 'connectors');
    await settle();
    const tiers = [
      ['richContent', false],
      ['decisionReplies', false],
      ['commands', true],
      ['directApprovals', true],
    ];
    for (const [tier, expected] of tiers) {
      const sw = $(page.w, `#conn-tier-telegram-${tier}`);
      assert.ok(sw, `missing switch for ${tier}`);
      sw.checked = expected;
      sw.dispatchEvent(new page.w.Event('change', { bubbles: true }));
      await settle();
    }
    const posts = page.calls.filter((c) => c.url === '/api/connectors/toggles');
    assert.equal(posts.length, 4, 'one POST per tier switch');
    tiers.forEach(([tier, expected], i) => {
      assert.deepEqual(posts[i].body, { provider: 'telegram', toggles: { [tier]: expected } }, `tier ${tier} updates independently without as`);
      assert.equal($(page.w, `#conn-tier-telegram-${tier}`).getAttribute('aria-checked'), String(expected));
    });
  } finally {
    page.w.close();
  }
});

// Bug it catches: saved token echoed into input.value, untouched secret wiped on Save, or `as` sent to /api/connectors/configure.
test('Connectors credentials: masks saved tokens, preserves untouched secrets, clears explicitly, and never sends as', async () => {
  const page = makeConnectorsPage({ me: ADMIN, connectors: connectorFixture() });
  try {
    await page.w.CT_ACCOUNT.open(null, 'connectors');
    await settle();
    const tokenIn = $(page.w, '#conn-cred-telegram-botToken');
    assert.equal(tokenIn.type, 'password');
    assert.equal(tokenIn.value, '', 'saved token must never populate input.value');
    assert.match(tokenIn.placeholder, /••••7890/, 'placeholder shows masked hint only');
    assert.equal(page.w.document.body.textContent.includes('1234567890'), false, 'raw token never appears');

    // E1: clicking the label or Saved chip must target the input, never the Clear button.
    const clearBtn = $(page.w, '#conn-clear-telegram-botToken');
    assert.equal(clearBtn.closest('label'), null, 'Clear button must not sit inside a label');
    assert.equal(tokenIn.labels.length, 1, 'credential input must have one associated label');
    assert.equal(tokenIn.labels[0].htmlFor, tokenIn.id, 'credential label must target the input');
    assert.equal(tokenIn.labels[0].contains(clearBtn), false, 'credential label must not wrap Clear button');
    tokenIn.value = 'draft-secret-123';
    tokenIn.dispatchEvent(new page.w.Event('input', { bubbles: true }));
    tokenIn.labels[0].click();
    tokenIn.labels[0].querySelector('.chip').click();
    await settle();
    assert.equal($(page.w, '#conn-cred-telegram-botToken').value, 'draft-secret-123', 'clicking label or Saved chip preserves draft token');
    assert.equal($(page.w, '#conn-clear-telegram-botToken').textContent, 'Clear', 'clicking label or Saved chip does not mark Clear');
    tokenIn.value = '';
    tokenIn.dispatchEvent(new page.w.Event('input', { bubbles: true }));

    $(page.w, '#conn-repo-telegram').value = 'other-repo';
    $(page.w, '#conn-repo-telegram').dispatchEvent(new page.w.Event('input', { bubbles: true }));
    $(page.w, '#conn-form-telegram').dispatchEvent(new page.w.Event('submit', { bubbles: true, cancelable: true }));
    await settle();
    const save1 = page.calls.filter((c) => c.url === '/api/connectors/configure').at(-1);
    assert.equal(save1.body.as, undefined, 'must not send sentFor().as');
    assert.equal(save1.body.credentials, undefined, 'blank untouched token must be omitted so server keeps it');
    assert.equal(save1.body.defaultRepo, 'other-repo');

    $(page.w, '#conn-clear-telegram-botToken').click();
    await settle();
    $(page.w, '#conn-form-telegram').dispatchEvent(new page.w.Event('submit', { bubbles: true, cancelable: true }));
    await settle();
    const save2 = page.calls.filter((c) => c.url === '/api/connectors/configure').at(-1);
    assert.deepEqual(save2.body.credentials, { botToken: '' }, 'explicit Clear sends empty string');
  } finally {
    page.w.close();
  }
});

// Bug it catches: pairing code not displayed, Test swallowing 502 JSON error reason, or Revoke acting on one click instead of two.
test('Connectors actions: generates pairing code, reports 502 Test errors, and revokes on second click', async () => {
  let failTest = true;
  const page = makeConnectorsPage({
    me: ADMIN,
    connectors: connectorFixture(),
    onPost(url) {
      if (url === '/api/connectors/test' && failTest) {
        return jsonReply({ ok: false, status: 'conflict', reason: 'Webhook is active; deleteWebhook first', sent: false }, 502);
      }
      return null;
    },
  });
  try {
    await page.w.CT_ACCOUNT.open(null, 'connectors');
    await settle();

    $(page.w, '#conn-pair-telegram').click();
    await settle();
    assert.equal($(page.w, '#conn-pair-code-telegram').textContent, 'AbCdEf123456', 'shows issued pairing code');
    assert.match($(page.w, '#conn-pair-timer-telegram').textContent, /Expires in \d+:\d{2}/, 'shows live countdown');

    $(page.w, '#conn-test-telegram').click();
    await settle();
    assert.match($(page.w, '#account-body').textContent, /deleteWebhook first/, 'shows 502 JSON failure reason');
    assert.equal($(page.w, '#conn-select-telegram').dataset.connStatus, 'conflict');

    failTest = false;
    $(page.w, '#conn-test-telegram').click();
    await settle();
    assert.match($(page.w, '#account-body').textContent, /Test message sent/, 'shows test pass note');

    const revBtn = $(page.w, '#conn-revoke-telegram');
    revBtn.click();
    assert.equal(page.calls.some((c) => c.url === '/api/connectors/revoke'), false, 'first click only arms Revoke');
    revBtn.click();
    await settle();
    assert.equal(page.calls.filter((c) => c.url === '/api/connectors/revoke').length, 1, 'second click revokes');
    assert.equal($(page.w, '#conn-revoke-telegram').disabled, true, 'Revoke disabled once unpaired');
  } finally {
    page.w.close();
  }
});

// Bug it catches: E2 — pairing countdown tick calling full draw() and destroying the armed Revoke button or
// leaving the countdown frozen after switching to another Account tab and back.
test('Connectors pairing countdown updates in place without disarming Revoke and restarts on tab return', async () => {
  const page = makeConnectorsPage({ me: ADMIN, connectors: connectorFixture() });
  const started = [];
  const cleared = [];
  const origSet = page.w.setInterval.bind(page.w);
  const origClear = page.w.clearInterval.bind(page.w);
  page.w.setInterval = (fn, ms) => { const id = origSet(fn, ms); started.push({ id, fn, ms }); return id; };
  page.w.clearInterval = (id) => { cleared.push(id); origClear(id); };
  try {
    await page.w.CT_ACCOUNT.open(null, 'connectors');
    await settle();
    started.length = 0;

    $(page.w, '#conn-pair-telegram').click();
    await settle();
    assert.equal($(page.w, '#conn-pair-timer-telegram').textContent, 'Expires in 10:00');
    assert.equal(started.length, 1, 'starts one pairing countdown interval');
    assert.equal(started[0].ms, 1000, 'pairing countdown ticks every second');

    // Arm Revoke, tick 1 second in place, and verify the same button node fires Revoke on second click.
    const revBtn = $(page.w, '#conn-revoke-telegram');
    revBtn.click();
    assert.equal(page.calls.some((c) => c.url === '/api/connectors/revoke'), false, 'first click only arms Revoke');
    page.w.clock += 1000;
    started[0].fn();
    assert.equal($(page.w, '#conn-pair-timer-telegram').textContent, 'Expires in 9:59', 'countdown updates in place');
    assert.equal($(page.w, '#conn-revoke-telegram'), revBtn, 'tick must not replace the armed Revoke button');

    // Leaving Connectors stops the interval; returning shows fresh time and restarts it.
    $(page.w, '#acc-tab-me').click();
    await settle();
    assert.ok(cleared.includes(started[0].id), 'leaving Connectors clears the countdown interval');
    page.w.clock += 5000;
    $(page.w, '#acc-tab-connectors').click();
    await settle();
    assert.equal($(page.w, '#conn-pair-timer-telegram').textContent, 'Expires in 9:54', 'returning shows updated remaining time');
    assert.equal(started.length, 2, 'returning restarts the countdown interval');

    // Expiry updates timer, selector button and summary chip in place without replacing Revoke.
    const revAfterReturn = $(page.w, '#conn-revoke-telegram');
    revAfterReturn.click();
    page.w.clock += 594_000;
    started[1].fn();
    assert.equal($(page.w, '#conn-pair-timer-telegram').textContent, 'Expired', 'expired countdown shows Expired');
    assert.equal($(page.w, '#conn-select-telegram').dataset.connStatus, 'connected', 'expired pairing restores connected status on selector');
    assert.match($(page.w, '#conn-status-chip-telegram').textContent, /Paired · @dev_owner/, 'expired pairing restores paired chip');
    assert.equal($(page.w, '#conn-revoke-telegram'), revAfterReturn, 'expiry tick must not replace the armed Revoke button');
    assert.ok(cleared.includes(started[1].id), 'expiry stops the countdown interval');

    revAfterReturn.click();
    await settle();
    assert.equal(page.calls.filter((c) => c.url === '/api/connectors/revoke').length, 1, 'second click after tick still revokes');
  } finally {
    page.w.close();
  }
});

// Bug it catches: ct-account.js or ct-connectors.js exceeding the 1000-line file limit.
test('Account connectors scripts stay within the 1000-line limit', () => {
  for (const name of ['ct-account.js', 'ct-connectors.js']) {
    const lines = readFileSync(new URL(`../../dashboard/parts/${name}`, import.meta.url), 'utf8').split('\n').length;
    assert.ok(lines <= 1000, `${name} has ${lines} lines (> 1000)`);
  }
});

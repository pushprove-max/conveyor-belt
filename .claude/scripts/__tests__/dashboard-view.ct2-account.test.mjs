// SPDX-License-Identifier: Apache-2.0
// The Account dialog on the page (parts/ct-account.js): what it shows after a write to the account. Shared setup:
// dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { advance, cases, deliver, full, saved, settle, STORE } from './dashboard-view.helpers.mjs';
import { v2, $ } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const flush = async () => { for (let i = 0; i < 6; i += 1) await settle(); };

test('An unavailable stored timezone must report the problem instead of breaking Board startup', () => {
  const w = v2({ store: { [STORE]: JSON.stringify({ timezone: 'Invalid/Zone' }) } });
  assert.match($(w, '#toast-stack').textContent, /Cannot use the saved timezone.*Auto is on/);
  assert.equal(w.DASH_APP.timezone().id, 'America/New_York');
  w.close();
});

test('Timezone changes must update the clock and account dates, persist across visits and reset to the browser zone', async () => {
  const w = v2(), date = '2026-01-31T22:45:00Z';
  deliver(w, full());
  w.meReply = { ok: true, json: async () => ({ user: 'member', role: 'member', created: date, devices: [] }) };
  await w.CT_ACCOUNT.open();
  const facts = () => $(w, '.acc-facts').textContent;
  assert.equal($(w, '#acct-tz-select').value, 'America/New_York');
  assert.match(facts(), /01\/31\/2026, 5:45 PM/);
  $(w, '#acct-tz-Manual').click();
  const select = $(w, '#acct-tz-select');
  select.value = w.Intl.supportedValuesOf('timeZone').find((id) => /^Asia\/Kath?mandu$/.test(id));
  select.dispatchEvent(new w.Event('change'));
  assert.match(facts(), /02\/01\/2026, 4:30 AM/);
  assert.match($(w, '#clock').textContent, /10:45:00 PM GMT\+5:45/);
  assert.equal(saved(w).timezone, select.value);
  const next = v2({ store: { [STORE]: w.localStorage.getItem(STORE) } });
  assert.equal(next.DASH_APP.stamp(Date.parse(date), { date: true }), '02/01/2026, 4:30 AM');
  $(next, '#customize-open').click();
  for (const value of ['24-hour', 'dd/mm/yyyy']) {
    const input = $(next, `#customize input[value="${value}"]`);
    input.checked = true;
    input.dispatchEvent(new next.Event('change', { bubbles: true }));
  }
  assert.equal(next.DASH_APP.stamp(Date.parse(date), { date: true }), '01/02/2026, 04:30');
  assert.match($(next, '#clock').textContent, /22:45:00 GMT\+5:45/);
  $(w, '#acct-tz-Auto').click();
  assert.equal(saved(w).timezone, '');
  assert.match(facts(), /01\/31\/2026, 5:45 PM/);
  next.close();
  w.close();
});

// Bug it catches: Re-enroll authenticator, then Turn off authenticator codes: the server drops the pending secret with
// the codes, but the dialog kept the setup's QR and Verify & enable, whose code the server then refused ("no
// authenticator setup is under way").
test('Account: Turn off authenticator codes during a re-enroll takes the setup off the dialog', async () => {
  const w = v2({ query: '?tab=overview' }), base = w.fetch, me = { user: 'ann', role: 'member', created: '2026-01-01T00:00:00Z', mfa: true, devices: [] };
  const json = (x) => Promise.resolve({ ok: true, status: 200, headers: { get: () => 'application/json' }, json: () => Promise.resolve(x) });
  w.fetch = (url, opt) => {
    if (url !== 'me') return base(url, opt);
    if (!opt) return json(me);
    const { action } = JSON.parse(opt.body);
    if (action === 'mfa-setup') return json({ secret: 'ABCDEFGHIJKLMNOP' });
    assert.equal(action, 'mfa-off', `the dialog sent ${opt.body}`);
    me.mfa = false;
    return json({});
  };
  w.CT_ACCOUNT.open();
  await flush();
  const press = async (label) => { const b = $(w, `#account-body button[aria-label="${label}"]`); assert.ok(b, `no ${label}`); b.click(); b.click(); await flush(); };
  await press('Re-enroll your authenticator');
  assert.ok($(w, '#acc-mfa-code'), 'the re-enroll setup shows its code field');
  await press('Turn off your authenticator codes');
  assert.equal($(w, '#acc-mfa-code'), null, 'the setup the server dropped is still on the dialog');
  assert.ok(Array.from(w.document.querySelectorAll('#account-body button')).some((b) => b.textContent === 'Set up authenticator'), 'a new setup can start');
});

// Bug it catches (h114cbfbc368e): confirming Turn off then Re-enroll before Turn off answers sent both requests
// concurrently with the same raised st.offs, so a late mfa-setup reply after mfa-off restored the deleted setup.
test('Account: confirming Turn off blocks Re-enroll while mfa-off is in flight and leaves no deleted setup on screen', async () => {
  const w = v2({ query: '?tab=overview' }), base = w.fetch, me = { user: 'ann', role: 'member', created: '2026-01-01T00:00:00Z', mfa: true, devices: [] };
  const json = (x) => ({ ok: true, status: 200, headers: { get: () => 'application/json' }, json: () => Promise.resolve(x) });
  const sent = [];
  let finishOff, finishSetup;
  w.fetch = (url, opt) => {
    if (url !== 'me') return base(url, opt);
    if (!opt) return Promise.resolve(json(me));
    const { action } = JSON.parse(opt.body);
    sent.push(action);
    if (action === 'mfa-off') return new Promise((res) => { finishOff = () => { me.mfa = false; res(json({})); }; });
    if (action === 'mfa-setup') return new Promise((res) => { finishSetup = () => res(json({ secret: 'DELETEDKEY123456' })); });
    return Promise.resolve(json({}));
  };
  w.CT_ACCOUNT.open();
  await flush();
  const clickTwice = (label) => { const b = $(w, `#account-body button[aria-label="${label}"]`); assert.ok(b, `no ${label}`); b.click(); b.click(); };
  clickTwice('Turn off your authenticator codes');
  assert.equal($(w, '#account-body button[aria-label="Re-enroll your authenticator"]').disabled, true, 'Re-enroll is disabled while mfa-off is in flight');
  clickTwice('Re-enroll your authenticator');
  assert.deepEqual(sent, ['mfa-off'], 'Re-enroll must not send mfa-setup while mfa-off is in flight');
  finishOff();
  await flush();
  if (finishSetup) { finishSetup(); await flush(); }
  assert.equal($(w, '#acc-mfa-code'), null, 'no deleted setup should be shown after mfa-off completes');
});

// ---- Remote access (Tailscale Serve & 3-step QR pairing) ----
const resJson = (status, data) => Promise.resolve({
  ok: status >= 200 && status < 300,
  status,
  headers: { get: (k) => (/^content-type$/i.test(k) ? 'application/json' : '') },
  json: () => Promise.resolve(data),
  text: () => Promise.resolve(JSON.stringify(data)),
});
const baseStatus = (over = {}) => ({
  installed: true, path: '/usr/local/bin/tailscale', running: true, backendState: 'Running',
  fqdn: 'studio.example.ts.net', magicDns: true, certDomains: ['studio.example.ts.net'],
  certReady: true, ready: true, enabled: false, origin: null, port: null, ownedPort: null,
  ports: { '443': { port: 443, status: 'free', owned: false, conflict: false, funnel: false, detail: null }, '8443': { port: 8443, status: 'free', owned: false, conflict: false, funnel: false, detail: null } },
  funnelActive: false, tcpForwardAlert: false, alerts: [], statusError: null, serveError: null, activePairing: null,
  ...over,
});
const sampleQr = { matrix: [[1, 0, 1], [0, 1, 0], [1, 1, 1]], size: 3 };
const samplePair = (over = {}) => ({
  code: 'K7QM4RDX', expiresAt: new Date(Date.now() + 600_000).toISOString(),
  url: 'https://studio.example.ts.net/login?pair=1#pair=K7QM4RDX',
  user: 'admin', role: 'admin', terminalsAllowed: true, qr: sampleQr,
  ...over,
});
const mockAccount = (w, { me, users, onRemote }) => {
  const base = w.fetch, calls = [];
  w.fetch = (url, opt) => {
    const method = (opt && opt.method) || 'GET';
    const headers = opt && opt.headers;
    const body = opt && opt.body ? JSON.parse(opt.body) : undefined;
    calls.push({ url, method, headers, body });
    if (url === 'me') return resJson(200, me);
    if (url === 'users' && method === 'GET') return resJson(200, typeof users === 'function' ? users() : users);
    if (url === 'users' && method === 'POST') return resJson(200, {});
    if (url.startsWith('/api/remote')) return onRemote(url, method, body, calls);
    return base(url, opt);
  };
  return calls;
};

// Bug it catches: GET /api/remote firing eagerly on every Account open or being exposed to members.
test('Remote access: fetches /api/remote lazily only when Remote access tab opens, and omits tab for members', async () => {
  const wm = v2({ query: '?tab=overview' });
  const mCalls = mockAccount(wm, { me: { user: 'bob', role: 'member', created: '2026-01-01T00:00:00Z', devices: [] }, users: null, onRemote: () => resJson(200, baseStatus()) });
  wm.CT_ACCOUNT.open();
  await flush();
  assert.equal($(wm, '#acc-tab-remote'), null, 'member must not see Remote access tab');
  assert.equal(mCalls.some((c) => c.url.startsWith('/api/remote')), false, 'member must not fetch /api/remote');
  wm.close();

  const wa = v2({ query: '?tab=overview' });
  const aCalls = mockAccount(wa, {
    me: { user: 'admin', role: 'admin', created: '2026-01-01T00:00:00Z', devices: [] },
    users: { me: 'admin', users: [{ user: 'admin', role: 'admin', password: true, mfa: false, devices: [] }], noLoginHere: true },
    onRemote: () => resJson(200, baseStatus({ installed: false })),
  });
  wa.CT_ACCOUNT.open();
  await flush();
  assert.equal(aCalls.some((c) => c.url === '/api/remote'), false, 'must not fetch /api/remote before tab opens');
  $(wa, '#acc-tab-remote').click();
  await flush();
  assert.equal(aCalls.filter((c) => c.url === '/api/remote').length, 1, 'fetches /api/remote when tab opens');
  wa.close();
});

// Bug it catches: missing download links/install command, missing HTTPS CT-log note, or swallowed statusError/serveError.
test('Remote access: renders Not installed, Not signed in, HTTPS certs off, and CLI errors visibly', async () => {
  let reply = baseStatus({ installed: false });
  const w = v2({ query: '?tab=overview' });
  mockAccount(w, {
    me: { user: 'admin', role: 'admin', created: '2026-01-01T00:00:00Z', devices: [] },
    users: { me: 'admin', users: [{ user: 'admin', role: 'admin', password: true, mfa: false, devices: [] }], noLoginHere: true },
    onRemote: () => resJson(200, reply),
  });
  w.CT_ACCOUNT.open(null, 'remote');
  await flush();
  const body = () => $(w, '#account-body');
  const hrefs = () => Array.from(body().querySelectorAll('a[href]')).map((a) => a.getAttribute('href'));
  assert.ok(hrefs().includes('https://tailscale.com/download/mac'));
  assert.ok(hrefs().includes('https://tailscale.com/download/linux'));
  assert.ok(hrefs().includes('https://tailscale.com/download'));
  assert.match(body().textContent, /curl -fsSL https:\/\/tailscale\.com\/install\.sh \| sh/);

  reply = baseStatus({ running: false, backendState: 'NeedsLogin', statusError: 'tailscale status failed: socket missing', serveError: 'tailscale serve failed: permission denied' });
  $(w, '#acc-remote-check').click();
  await flush();
  assert.match(body().textContent, /sudo tailscale up/);
  assert.match(body().textContent, /socket missing/);
  assert.match(body().textContent, /permission denied/);

  reply = baseStatus({ magicDns: false, certReady: false });
  $(w, '#acc-remote-check').click();
  await flush();
  assert.ok(hrefs().includes('https://login.tailscale.com/admin/dns'));
  assert.ok(hrefs().includes('https://tailscale.com/kb/1153/enabling-https'));
  assert.match(body().textContent, /Certificate Transparency/);
  w.close();
});

// Bug it catches: sentFor().as leaked into POST /api/remote (400), missing Linux operator command, or silent 443 -> 8443 without opt-in warning.
test('Remote access: handles Ready -> Linux operator -> Busy 443 -> Use port 8443 -> Connected without sending as field', async () => {
  let state = baseStatus();
  let enableAttempt = 0;
  const w = v2({ query: '?tab=overview' });
  const calls = mockAccount(w, {
    me: { user: 'admin', role: 'admin', created: '2026-01-01T00:00:00Z', devices: [] },
    users: { me: 'admin', users: [{ user: 'admin', role: 'admin', password: true, mfa: false, devices: [{ id: 'a9f2c1', label: 'Safari on iPhone', created: '2026-01-01T00:00:00Z', used: '2026-01-02T00:00:00Z', current: false }] }], noLoginHere: true },
    onRemote: (url, method, body) => {
      if (url === '/api/remote' && method === 'GET') return resJson(200, state);
      if (url === '/api/remote' && method === 'POST' && body.action === 'enable') {
        assert.equal('as' in body, false, 'POST /api/remote must not include sentFor().as');
        enableAttempt += 1;
        if (enableAttempt === 1) return resJson(403, { ok: false, error: 'Access denied: serve config', permissionRequired: true, command: 'sudo tailscale set --operator=$USER' });
        if (enableAttempt === 2) return resJson(409, { ok: false, error: 'Port 443 is already in use.', portConflict: 443, funnel: false });
        assert.equal(body.allowPort8443, true);
        state = baseStatus({ enabled: true, origin: 'https://studio.example.ts.net:8443', port: 8443, ownedPort: 8443 });
        return resJson(200, { ok: true, enabled: true, origin: state.origin, port: 8443 });
      }
      return resJson(400, { error: 'unexpected' });
    },
  });
  w.CT_ACCOUNT.open(null, 'remote');
  await flush();
  assert.match($(w, '#account-body').textContent, /studio\.example\.ts\.net/);

  $(w, '#acc-remote-on').click();
  await flush();
  assert.match($(w, '#account-body').textContent, /sudo tailscale set --operator=\$USER/);

  $(w, '#acc-remote-check').click();
  await flush();
  $(w, '#acc-remote-on').click();
  await flush();
  assert.match($(w, '#account-body').textContent, /share cookies across ports/i);

  $(w, '#acc-remote-8443').click();
  await flush();
  assert.ok($(w, '#account-body .chip.chip-ok'), 'Connected badge must use .chip-ok styling');
  assert.match($(w, '#account-body').textContent, /https:\/\/studio\.example\.ts\.net:8443/);
  assert.match($(w, '#account-body').textContent, /Safari on iPhone/);
  const rev = $(w, '#account-body button[aria-label="Revoke the device Safari on iPhone (a9f2c1) of admin"]');
  assert.ok(rev, 'Revoke button rendered for trusted device');
  rev.click();
  rev.click();
  await flush();
  const revCall = calls.find((c) => c.url === 'users' && c.method === 'POST');
  assert.equal(revCall.body.action, 'revoke');
  assert.equal(revCall.body.user, 'admin');
  assert.equal(revCall.body.device, 'a9f2c1');
  w.close();
});

// Bug it catches: Funnel or raw TCP alert leaving Pair a device enabled, using wrong chip class, or omitting the right removal command.
test('Remote access: Funnel and raw TCP alerts suspend pairing, use chip-bad, show removal commands, and offer Turn off', async () => {
  let alertState = baseStatus({ enabled: true, origin: 'https://studio.example.ts.net', port: 443, ownedPort: 443, funnelActive: true, alerts: ['Tailscale Funnel is enabled on this machine.'] });
  const w = v2({ query: '?tab=overview' });
  mockAccount(w, {
    me: { user: 'admin', role: 'admin', created: '2026-01-01T00:00:00Z', devices: [] },
    users: { me: 'admin', users: [{ user: 'admin', role: 'admin', password: true, mfa: false, devices: [] }], noLoginHere: true },
    onRemote: () => resJson(200, alertState),
  });
  w.CT_ACCOUNT.open(null, 'remote');
  await flush();
  const text = $(w, '#account-body').textContent;
  assert.match(text, /Public exposure detected/);
  assert.ok($(w, '#account-body .chip.chip-bad'), 'Public exposure detected chip must use .chip-bad styling');
  assert.match(text, /Pairing suspended/);
  assert.match(text, /tailscale funnel --https=443 off/);
  assert.equal($(w, '#acc-pair-open'), null, 'pairing button must be suspended during Funnel alert');
  assert.ok(Array.from(w.document.querySelectorAll('#account-body button')).some((b) => b.textContent === 'Turn off remote access'));

  alertState = baseStatus({
    enabled: true, origin: 'https://studio.example.ts.net', port: 443, ownedPort: 443,
    tcpForwardAlert: true, alerts: ['Raw --tcp forward on port 9000 points directly to the Board port (127.0.0.1:8790).'],
  });
  $(w, '#acc-remote-check').click();
  await flush();
  const tcpText = $(w, '#account-body').textContent;
  assert.match(tcpText, /tailscale serve --tcp=9000 off/);
  assert.doesNotMatch(tcpText, /tailscale serve --https=9000 off/);
  w.close();
});

// Bug it catches: 0-user LOCAL onboarding missing, multi-admin Pair as missing, or 401 mfaRequired redirecting to /login instead of showing inline prompt.
test('Remote access: handles 0-user onboarding, multi-admin Pair as, and inline MFA 401 without redirect', async () => {
  let users = [];
  let redirected = false;
  const w0 = v2({ query: '?tab=overview' });
  mockAccount(w0, {
    me: { user: 'this device', role: 'admin', local: true },
    users: () => ({ me: 'this device', users, noLoginHere: true }),
    onRemote: (url, method, body) => {
      if (url === '/api/remote' && method === 'GET') return resJson(200, baseStatus({ enabled: true, origin: 'https://studio.example.ts.net', port: 443 }));
      if (url === '/api/remote/pair' && method === 'POST') {
        assert.equal('as' in body, false, 'POST /api/remote/pair must not include sentFor().as');
        assert.deepEqual(body, { createAdmin: { user: 'owner', password: 'correct-horse-battery' } });
        users = [{ user: 'owner', role: 'admin', password: true, mfa: false, devices: [] }];
        return resJson(200, samplePair({ user: 'owner' }));
      }
      return resJson(400, { error: 'unexpected' });
    },
  });
  w0.CT_ACCOUNT.open(null, 'remote');
  await flush();
  $(w0, '#acc-pair-open').click();
  await flush();
  $(w0, '#acc-pair-new-user').value = 'owner';
  $(w0, '#acc-pair-new-pw').value = 'correct-horse-battery';
  $(w0, '#acc-pair-new-pw2').value = 'correct-horse-battery';
  $(w0, '#account-body form').dispatchEvent(new w0.Event('submit', { bubbles: true, cancelable: true }));
  await flush();
  assert.ok($(w0, '#acc-qr-pair'), 'pairing QR appears after inline admin creation');
  w0.close();

  const wm = v2({ query: '?tab=overview' });
  wm.DASH_APP.goLogin = (r) => { redirected = true; return r; };
  let pairTries = 0;
  mockAccount(wm, {
    me: { user: 'this device', role: 'admin', local: true },
    users: { me: 'this device', users: [
      { user: 'alice', role: 'admin', password: true, mfa: false, devices: [] },
      { user: 'bob', role: 'admin', password: true, mfa: false, devices: [] },
    ], noLoginHere: true },
    onRemote: (url, method, body) => {
      if (url === '/api/remote' && method === 'GET') return resJson(200, baseStatus({ enabled: true, origin: 'https://studio.example.ts.net', port: 443 }));
      if (url === '/api/remote/pair' && method === 'POST') {
        pairTries += 1;
        assert.equal(body.asUser, 'bob');
        if (pairTries === 1) return resJson(401, { error: 'authenticator code required', mfaRequired: true });
        assert.equal(body.code, '123456');
        return resJson(200, samplePair({ user: 'bob', terminalsAllowed: false }));
      }
      return resJson(400, { error: 'unexpected' });
    },
  });
  wm.CT_ACCOUNT.open(null, 'remote');
  await flush();
  $(wm, '#acc-pair-open').click();
  await flush();
  const sel = $(wm, '#acc-pair-as');
  sel.value = 'bob';
  sel.dispatchEvent(new wm.Event('change'));
  $(wm, '#account-body form').dispatchEvent(new wm.Event('submit', { bubbles: true, cancelable: true }));
  await flush();
  assert.equal(redirected, false, '401 mfaRequired must not redirect to /login');
  assert.ok($(wm, '#acc-pair-mfa'), 'inline MFA input shown after 401 mfaRequired');
  $(wm, '#acc-pair-mfa').value = '123456';
  $(wm, '#account-body form').dispatchEvent(new wm.Event('submit', { bubbles: true, cancelable: true }));
  await flush();
  assert.match($(wm, '#acc-pair-security').textContent, /with no terminal access/);
  wm.close();
});

// Bug it catches: Step 1 leaking URLs/tailnet jargon, missing store links/QRs, canvas QR not drawing, missing security disclosure, or Cancel not sending DELETE.
test('Remote access: 3-step QR pairing draws canvas QRs, hides jargon in Step 1, discloses access, and cancels via DELETE', async () => {
  const w = v2({ query: '?tab=overview' });
  const fills = [];
  w.HTMLCanvasElement.prototype.getContext = function getCtx(k) {
    if (k !== '2d') return null;
    return { fillStyle: '', fillRect: (...args) => fills.push(args) };
  };
  const calls = mockAccount(w, {
    me: { user: 'admin', role: 'admin', created: '2026-01-01T00:00:00Z', mfa: false, devices: [] },
    users: { me: 'admin', users: [{ user: 'admin', role: 'admin', password: true, mfa: false, devices: [] }], noLoginHere: true },
    onRemote: (url, method) => {
      if (url === '/api/remote' && method === 'GET') return resJson(200, baseStatus({ enabled: true, origin: 'https://studio.example.ts.net', port: 443 }));
      if (url === '/api/remote/pair' && method === 'POST') return resJson(200, samplePair({ terminalsAllowed: true }));
      if (url === '/api/remote/pair' && method === 'DELETE') return resJson(200, { ok: true, cancelled: 1 });
      return resJson(400, { error: 'unexpected' });
    },
  });
  w.CT_ACCOUNT.open(null, 'remote');
  await flush();
  $(w, '#acc-pair-open').click();
  await flush();

  const step1 = w.document.querySelectorAll('.acc-step-item')[0];
  assert.doesNotMatch(step1.textContent, /https?:\/\/|tailnet|magicdns|ts\.net/i, 'Step 1 prose must stay jargon- and URL-free');
  const step1Hrefs = Array.from(step1.querySelectorAll('a[href]')).map((a) => a.getAttribute('href'));
  assert.ok(step1Hrefs.includes('https://apps.apple.com/app/tailscale/id1475387142'));
  assert.ok(step1Hrefs.includes('https://play.google.com/store/apps/details?id=io.tailscale.ipn'));
  assert.ok(step1Hrefs.includes('https://tailscale.com/download'));
  assert.ok($(w, '#account-body .chip.chip-ok'), 'pair guide Connected badge must use .chip-ok styling');
  assert.ok(fills.length > 1, 'pairing canvas QR must draw onto 2d context');
  assert.match($(w, '#account-body').textContent, /K7QM-4RDX/);
  assert.match($(w, '#acc-pair-ttl').textContent, /Expires in \d+:\d{2}/);
  assert.match($(w, '#acc-pair-security').textContent, /1 year and can open terminals on this computer/);

  const beforeStore = fills.length;
  $(w, '#acc-pair-store-qrs').click();
  await flush();
  assert.ok($(w, '#acc-qr-ios') && $(w, '#acc-qr-android'), 'store download canvas QRs toggle open');
  assert.ok(fills.length > beforeStore + 10, 'store download QRs must render onto canvas');

  $(w, '#acc-pair-cancel').click();
  await flush();
  const delCall = calls.find((c) => c.url === '/api/remote/pair' && c.method === 'DELETE');
  assert.ok(delCall, 'Cancel must call DELETE /api/remote/pair');
  assert.equal(delCall.headers && delCall.headers['Content-Type'], 'application/json', 'DELETE /api/remote/pair must send Content-Type: application/json for server own_page() check');
  w.close();
});

// Bug it catches: managed install UI missing mockup states, showing non-login.tailscale.com links, skipping two-click Remove, or failing to switch to manual links.
test('Remote access: managed install renders install, progress, waiting-signin, failed, and managed connected states', async () => {
  let reply = baseStatus({ installed: false, installSupported: true, platform: 'Darwin', install: null });
  const w = v2({ query: '?tab=overview' });
  const calls = mockAccount(w, {
    me: { user: 'admin', role: 'admin', created: '2026-01-01T00:00:00Z', devices: [] },
    users: { me: 'admin', users: [{ user: 'admin', role: 'admin', password: true, mfa: false, devices: [] }], noLoginHere: true },
    onRemote: (url, method, body) => {
      if (url === '/api/remote' && method === 'GET') return resJson(200, reply);
      if (url === '/api/remote/install' && method === 'POST') {
        reply = baseStatus({ installed: false, installSupported: true, platform: 'Darwin', install: { status: 'running', step: 1, detail: 'Installing Tailscale with Homebrew', active: true } });
        return resJson(202, { ok: true, install: reply.install });
      }
      if (url === '/api/remote/install/cancel' && method === 'POST') {
        reply = baseStatus({ installed: false, installSupported: true, platform: 'Darwin', install: null });
        return resJson(200, { ok: true, cancelled: true });
      }
      if (url === '/api/remote/remove' && method === 'POST') {
        reply = baseStatus({ installed: false, installSupported: true, platform: 'Darwin', managed: false, install: null });
        return resJson(200, { ok: true, removed: true });
      }
      return resJson(400, { error: 'unexpected', url, method, body });
    },
  });
  w.CT_ACCOUNT.open(null, 'remote');
  await flush();
  assert.match($(w, '#account-body').textContent, /No administrator password is needed/);
  assert.match($(w, '#account-body').textContent, /What this does on this computer/);
  $(w, '#acc-remote-install').click();
  await flush();
  assert.match($(w, '#account-body').textContent, /Step 1 of 4/);
  assert.match($(w, '#account-body').textContent, /Get Tailscale/);

  // Reload with waiting-signin and non-login.tailscale.com link must hide the link.
  reply = baseStatus({ installed: true, managed: true, install: { status: 'waiting-signin', step: 3, authUrl: 'https://evil.example/login', active: true } });
  w.CT_ACCOUNT.open(null, 'remote');
  await flush();
  assert.match($(w, '#account-body').textContent, /Waiting for you/);
  assert.equal($(w, '#acc-remote-signin'), null, 'non-login.tailscale.com link must not render');

  // Valid login.tailscale.com link renders cleanly.
  reply = baseStatus({ installed: true, managed: true, install: { status: 'waiting-signin', step: 3, authUrl: 'https://login.tailscale.com/a/ok123', active: true } });
  w.CT_ACCOUNT.open(null, 'remote');
  await flush();
  assert.equal($(w, '#acc-remote-signin').getAttribute('href'), 'https://login.tailscale.com/a/ok123');
  assert.doesNotMatch($(w, '#account-body').textContent, /This is a new link\./);

  // Replaced expired link shows the notice only when a valid link is present.
  reply = baseStatus({ installed: true, managed: true, install: { status: 'waiting-signin', step: 3, authUrl: null, authUrlReplaced: true, active: true } });
  w.CT_ACCOUNT.open(null, 'remote');
  await flush();
  assert.doesNotMatch($(w, '#account-body').textContent, /This is a new link\./);

  reply = baseStatus({ installed: true, managed: true, install: { status: 'waiting-signin', step: 3, authUrl: 'https://login.tailscale.com/a/new456', authUrlReplaced: true, active: true } });
  w.CT_ACCOUNT.open(null, 'remote');
  await flush();
  assert.equal($(w, '#acc-remote-signin').getAttribute('href'), 'https://login.tailscale.com/a/new456');
  assert.match($(w, '#account-body').textContent, /This is a new link\. The one before it no longer works\./);
  $(w, '#acc-remote-cancel').click();
  await flush();
  assert.ok(calls.some((c) => c.url === '/api/remote/install/cancel' && c.method === 'POST'));

  // Failed Install step shows "Not installed" and offers Try again and Install it myself.
  reply = baseStatus({ installed: false, installSupported: true, platform: 'Darwin', install: { status: 'failed', failedStep: 1, error: 'no network connection.' } });
  w.CT_ACCOUNT.open(null, 'remote');
  await flush();
  assert.match($(w, '#account-body').textContent, /Not installed/);
  assert.match($(w, '#account-body').textContent, /no network connection\./);
  $(w, '#acc-remote-manual').click();
  await flush();
  assert.match($(w, '#account-body').textContent, /curl -fsSL https:\/\/tailscale\.com\/install\.sh \| sh/);

  // Failed Sign in step shows "Not connected" (not "Not installed").
  reply = baseStatus({ installed: true, managed: true, installSupported: false, running: false, install: { status: 'failed', failedStep: 3, error: 'sign-in rejected.' } });
  w.CT_ACCOUNT.open(null, 'remote');
  await flush();
  assert.match($(w, '#account-body').textContent, /Not connected/);
  assert.doesNotMatch($(w, '#account-body').textContent, /Not installed/);
  assert.match($(w, '#account-body').textContent, /sign-in rejected\./);

  // E4: failure at step 2 with installed: true and installSupported: false still opens manual links and offers Back.
  reply = baseStatus({ installed: true, managed: true, installSupported: false, running: false, install: { status: 'failed', failedStep: 2, error: 'launchctl exited 5' } });
  w.CT_ACCOUNT.open(null, 'remote');
  await flush();
  $(w, '#acc-remote-manual').click();
  await flush();
  assert.match($(w, '#account-body').textContent, /curl -fsSL https:\/\/tailscale\.com\/install\.sh \| sh/);
  const backBtn = [...$(w, '#account-body').querySelectorAll('button')].find((b) => b.textContent === 'Back');
  assert.ok(backBtn, 'Back button must show after opening manual links from step 2-4 failure');
  backBtn.click();
  await flush();
  assert.match($(w, '#account-body').textContent, /launchctl exited 5/);

  // E1: stale needs-action port-busy clears when port 443 is free or remote access is enabled, and Cancel leaves port-busy.
  reply = baseStatus({
    installed: true, managed: true, running: true, magicDns: true, certReady: true, fqdn: 'studio.example.ts.net', enabled: false,
    ports: { '443': { port: 443, status: 'conflict' }, '8443': { port: 8443, status: 'free' } },
    install: { status: 'needs-action', step: 4, reason: 'port-busy', portConflict: 443 },
  });
  w.CT_ACCOUNT.open(null, 'remote');
  await flush();
  assert.match($(w, '#account-body').textContent, /Port 443 is already in use/);
  const cancelBusy = [...$(w, '#account-body').querySelectorAll('button')].find((b) => b.textContent === 'Cancel');
  cancelBusy.click();
  await flush();
  assert.doesNotMatch($(w, '#account-body').textContent, /Port 443 is already in use/);
  reply = baseStatus({
    installed: true, managed: true, running: true, magicDns: true, certReady: true, fqdn: 'studio.example.ts.net', enabled: true,
    origin: 'https://studio.example.ts.net:8443', port: 8443,
    ports: { '443': { port: 443, status: 'conflict' }, '8443': { port: 8443, status: 'owned' } },
    install: { status: 'needs-action', step: 4, reason: 'port-busy', portConflict: 443 },
  });
  w.CT_ACCOUNT.open(null, 'remote');
  await flush();
  assert.doesNotMatch($(w, '#account-body').textContent, /Port 443 is already in use/);
  assert.match($(w, '#account-body').textContent, /Connected/);

  // Connected managed state has Pair a phone, Turn off, and two-click Remove Tailscale.
  reply = baseStatus({ installed: true, managed: true, enabled: true, origin: 'https://studio.example.ts.net', port: 443, install: { status: 'connected', step: 4 } });
  w.CT_ACCOUNT.open(null, 'remote');
  await flush();
  assert.match($(w, '#account-body').textContent, /Pair a phone/);
  const rm = $(w, '#acc-remote-remove');
  assert.ok(rm, 'Remove Tailscale shown for managed install');
  rm.click();
  assert.equal(calls.some((c) => c.url === '/api/remote/remove'), false, 'Remove Tailscale asks once before sending');
  rm.click();
  await flush();
  assert.equal(calls.filter((c) => c.url === '/api/remote/remove').length, 1);
  w.close();
});

// Bug it catches: step 4 certificate wait detail missing in progress card or Turn on remote access button not showing wait text.
test('Remote access: managed certificate wait shows in step 4 and Turn on remote access button', async () => {
  let resolveEnable;
  let reply = baseStatus({
    installed: true, managed: true, running: true, magicDns: true, certReady: true,
    fqdn: 'studio.example.ts.net', enabled: false,
    install: { status: 'running', step: 4, detail: 'Getting the certificate from Tailscale', active: true },
  });
  const w = v2({ query: '?tab=overview' });
  mockAccount(w, {
    me: { user: 'admin', role: 'admin', created: '2026-01-01T00:00:00Z', devices: [] },
    users: { me: 'admin', users: [{ user: 'admin', role: 'admin', password: true, mfa: false, devices: [] }], noLoginHere: true },
    onRemote: (url, method) => {
      if (url === '/api/remote' && method === 'GET') return resJson(200, reply);
      if (url === '/api/remote' && method === 'POST') {
        return new Promise((resolve) => { resolveEnable = resolve; });
      }
      return resJson(400, { error: 'unexpected' });
    },
  });
  w.CT_ACCOUNT.open(null, 'remote');
  await flush();
  assert.match($(w, '#account-body').textContent, /Getting the certificate from Tailscale/);

  // Managed ready state: clicking Turn on remote access shows wait text in the button until POST resolves.
  reply = baseStatus({
    installed: true, managed: true, running: true, magicDns: true, certReady: true,
    fqdn: 'studio.example.ts.net', enabled: false, install: null,
  });
  w.CT_ACCOUNT.open(null, 'remote');
  await flush();
  const go = $(w, '#acc-remote-on');
  assert.equal(go.textContent, 'Turn on remote access');
  go.click();
  await flush();
  assert.equal($(w, '#acc-remote-on').textContent, 'Getting the certificate from Tailscale');
  assert.equal($(w, '#acc-remote-on').disabled, true);
  resolveEnable(resJson(502, { ok: false, error: 'Tailscale did not provide an HTTPS certificate in time.' }));
  await flush();
  assert.equal($(w, '#acc-remote-on').textContent, 'Turn on remote access');
  assert.match($(w, '#account-body').textContent, /Tailscale did not provide an HTTPS certificate in time\./);
  w.close();
});

// Bug it catches: Account actions missing shared button feedback, wiping typed passwords/codes/usernames on failure,
// leaking secrets into feedback messages/state, closing dialogs on failure, dropping twice() confirmation, or rendering
// raw backticks in a revoked device message.
test('Account actions use shared button feedback, retain typed inputs on failure, keep secrets out of state, and preserve confirmations', async () => {
  const w = v2({ query: '?tab=overview' }), base = w.fetch;
  let me = { user: 'admin', role: 'admin', created: '2026-01-01T00:00:00Z', mfa: false, devices: [{ id: 'd1', label: '`laptop`', created: '2026-01-01T00:00:00Z', used: '2026-01-02T00:00:00Z', current: true }] };
  let users = {
    me: 'admin',
    noLoginHere: true,
    users: [
      { user: 'admin', role: 'admin', password: true, mfa: false, devices: [] },
      { user: 'bob', role: 'member', password: true, mfa: false, devices: [] },
    ],
  };
  let resolveRm;
  const userCalls = [];
  const textRes = (status, text) => Promise.resolve({ ok: status >= 200 && status < 300, status, headers: { get: () => 'text/plain' }, text: () => Promise.resolve(text) });
  w.fetch = (url, opt) => {
    if (url === 'me' && !opt) return resJson(200, me);
    if (url === 'users' && !opt) return resJson(200, users);
    if (url === 'logout') return textRes(500, 'logout refused');
    if (url === 'me' && opt) {
      const b = JSON.parse(opt.body);
      if (b.action === 'password') return textRes(400, 'wrong current password');
      if (b.action === 'mfa-setup') return resJson(200, { secret: 'ABCDEFGHIJKLMNOP' });
      if (b.action === 'mfa-on') return textRes(400, 'bad code');
      if (b.action === 'revoke') {
        me = { ...me, devices: [] };
        return resJson(200, {});
      }
    }
    if (url === 'users' && opt) {
      const b = JSON.parse(opt.body);
      userCalls.push(b);
      if (b.action === 'add') return textRes(409, 'user already exists');
      if (b.action === 'no-login-here') return textRes(500, 'cannot save setting');
      if (b.action === 'remove') return new Promise((res) => { resolveRm = () => res(textRes(500, 'remove blocked')); });
    }
    return base(url, opt);
  };
  w.CT_ACCOUNT.open();
  await flush();

  // Change password: no .acc-err line, retains typed passwords, keeps secret out of feedback and storage.
  assert.equal($(w, '.acc-err'), null, 'superseded .acc-err removed from password card');
  $(w, '#acc-pw-cur').value = 'old-secret-pw';
  $(w, '#acc-pw-new').value = 'new-secret-pw';
  $(w, '#acc-pw-cfm').value = 'new-secret-pw';
  const pwBtn = $(w, '[data-focus="account:me:password"]');
  pwBtn.closest('form').dispatchEvent(new w.Event('submit', { bubbles: true, cancelable: true }));
  await flush();
  assert.equal($(w, '#account').hidden, false, 'dialog stays open on failed password change');
  assert.equal(pwBtn.textContent, 'Try again');
  assert.match($(w, '.af-why[data-for-focus="account:me:password"]').textContent, /wrong current password/);
  assert.equal($(w, '#acc-pw-cur').value, 'old-secret-pw', 'retains current password input');
  assert.equal($(w, '#acc-pw-new').value, 'new-secret-pw', 'retains new password input');
  assert.equal($(w, '#acc-pw-cfm').value, 'new-secret-pw', 'retains confirm password input');
  const pwState = JSON.stringify(w.ACT_FEEDBACK.stateOf('account:me:password'));
  assert.doesNotMatch(pwState + $(w, '.af-why[data-for-focus="account:me:password"]').textContent, /old-secret-pw|new-secret-pw/);

  // Logout failure uses shared button feedback and keeps dialog open.
  const outBtn = $(w, '[data-focus="account:me:logout"]');
  outBtn.click();
  await flush();
  assert.equal(outBtn.textContent, 'Try again');
  assert.match($(w, '.af-why[data-for-focus="account:me:logout"]').textContent, /logout refused/);

  // MFA verify failure retains typed code and keeps code out of feedback state.
  $(w, '[data-focus="account:me:mfa-start"]').click();
  await flush();
  $(w, '#acc-mfa-code').value = '654321';
  const mfaBtn = $(w, '[data-focus="account:me:mfa-on"]');
  mfaBtn.closest('form').dispatchEvent(new w.Event('submit', { bubbles: true, cancelable: true }));
  await flush();
  assert.equal($(w, '#acc-mfa-code').value, '654321', 'retains typed MFA code on failure');
  assert.equal(mfaBtn.textContent, 'Try again');
  assert.match($(w, '.af-why[data-for-focus="account:me:mfa-on"]').textContent, /bad code/);
  assert.doesNotMatch(JSON.stringify(w.ACT_FEEDBACK.stateOf('account:me:mfa-on')) + $(w, '.af-why[data-for-focus="account:me:mfa-on"]').textContent, /654321/);

  // Own-device revoke removes the row and renders backtick name as <code> in the shared toast.
  $(w, '[data-focus="account:me:revoke:d1"]').click();
  await flush();
  const revToast = [...$(w, '#toast-stack').querySelectorAll('.toast.ok')].find((el) => /Revoked/.test(el.textContent));
  assert.ok(revToast, 'shows Revoked toast after device row leaves');
  assert.equal(revToast.querySelector('code')?.textContent, 'laptop', 'backtick device name renders as code span');
  assert.doesNotMatch(revToast.textContent, /`/);

  // Users tab: Add user failure retains typed name and role; Remove keeps twice() confirmation and shows Removing -> Try again.
  $(w, '#acc-tab-users').click();
  await flush();
  $(w, '#acc-new-user').value = 'alice';
  const addBtn = $(w, '[data-focus="account:users:add"]');
  addBtn.closest('form').dispatchEvent(new w.Event('submit', { bubbles: true, cancelable: true }));
  await flush();
  assert.equal($(w, '#acc-new-user').value, 'alice', 'retains typed username on failure');
  assert.equal(addBtn.textContent, 'Try again');
  assert.match($(w, '.af-why[data-for-focus="account:users:add"]').textContent, /user already exists/);

  const rmBtn = $(w, '[data-focus="account:users:bob:remove"]');
  rmBtn.click();
  assert.equal(userCalls.some((c) => c.action === 'remove'), false, 'first click only arms confirmation');
  rmBtn.click();
  assert.match(rmBtn.textContent, /Removing/);
  assert.equal(rmBtn.disabled, true);
  resolveRm();
  await flush();
  assert.equal(rmBtn.textContent, 'Try again');
  assert.match($(w, '.af-why[data-for-focus="account:users:bob:remove"]').textContent, /remove blocked/);

  // No login on this device: first click snaps back with warning; second click fails inline and snaps back.
  $(w, '#acc-tab-nologin').click();
  await flush();
  const sw = $(w, '#acc-nologin');
  sw.checked = false;
  sw.dispatchEvent(new w.Event('change'));
  assert.equal($(w, '#acc-nologin').checked, true, 'first click snaps back on with warning');
  assert.match($(w, '#account-body').textContent, /Lockout warning/);
  const sw2 = $(w, '#acc-nologin');
  sw2.checked = false;
  sw2.dispatchEvent(new w.Event('change'));
  await flush();
  assert.equal($(w, '#acc-nologin').checked, true, 'failed save snaps switch back on');
  assert.match($(w, '.af-why[data-for-focus="account:nologin"]').textContent, /cannot save setting/);
  w.close();
});

// Bug it catches: clicking Try again on a twice() button arming twice() instead of retrying cleanly, single non-MFA
// admin pairing omitting shared feedback on #acc-pair-open, Show on an Account toast doing nothing across tabs or when
// #account is closed, Cancel on pairSetupCard leaving a stale error toast, and remote Revoke omitting keepDom.
test('Account retry skips twice(), remote pair open uses shared feedback, Show navigates back, and Cancel clears stale pairing errors', async () => {
  const w = v2({ query: '?tab=overview' }), base = w.fetch;
  const me = { user: 'admin', role: 'admin', created: '2026-01-01T00:00:00Z', mfa: false, devices: [] };
  const users = {
    me: 'admin',
    noLoginHere: true,
    users: [
      { user: 'admin', role: 'admin', password: true, mfa: false, devices: [] },
      { user: 'bob', role: 'member', password: true, mfa: false, devices: [{ id: 'b1', label: 'phone', created: '2026-01-01T00:00:00Z', used: '2026-01-02T00:00:00Z' }] },
    ],
  };
  const remoteState = { installed: true, running: true, magicDns: true, certReady: true, fqdn: 'box.tail.ts.net', enabled: true, origin: 'https://box.tail.ts.net', managed: false };
  let pairResolve, pairCalls = 0, rmCalls = 0, revCalls = 0;
  const textRes = (status, text) => Promise.resolve({ ok: status >= 200 && status < 300, status, headers: { get: () => 'text/plain' }, text: () => Promise.resolve(text) });
  w.fetch = (url, opt) => {
    const method = (opt && opt.method) || 'GET';
    if (url === 'me' && method === 'GET') return resJson(200, me);
    if (url === 'users' && method === 'GET') return resJson(200, users);
    if (url === '/api/remote' && method === 'GET') return resJson(200, remoteState);
    if (url === '/api/remote/pair' && method === 'POST') {
      pairCalls += 1;
      if (pairCalls === 1) return new Promise((res) => { pairResolve = () => res(textRes(500, 'pair failed')); });
      return textRes(500, 'pair failed again');
    }
    if (url === 'me' && method === 'POST') return textRes(400, 'wrong password');
    if (url === 'users' && method === 'POST') {
      const b = JSON.parse(opt.body);
      if (b.action === 'remove') { rmCalls += 1; return textRes(500, 'remove blocked'); }
      if (b.action === 'revoke') { revCalls += 1; return textRes(500, 'revoke blocked'); }
    }
    return base(url, opt);
  };

  w.CT_ACCOUNT.open();
  await flush();

  // E5: fail password update on Your account, switch to Users tab, click Show -> returns to Your account.
  $(w, '#acc-pw-cur').value = 'old-pw';
  $(w, '#acc-pw-new').value = 'new-pw-123';
  $(w, '#acc-pw-cfm').value = 'new-pw-123';
  $(w, '[data-focus="account:me:password"]').closest('form').dispatchEvent(new w.Event('submit', { bubbles: true, cancelable: true }));
  await flush();
  $(w, '#acc-tab-users').click();
  const pwToast = Array.from($(w, '#toast-stack').querySelectorAll('.toast.bad')).find((el) => /wrong password/.test(el.textContent));
  assert.ok(pwToast, 'switching tabs after password failure spawns a bad toast');
  Array.from(pwToast.querySelectorAll('button')).find((b) => b.textContent === 'Show').click();
  assert.equal($(w, '#acc-tab-me').getAttribute('aria-selected'), 'true', 'Show switches back to Your account tab');
  assert.ok($(w, '[data-focus="account:me:password"]'), 'Show reveals password submit button');

  // E5: closing #account and clicking Show reopens #account on the action's tab.
  w.CT_OVERLAYS.close(false);
  assert.equal($(w, '#account').hidden, true);
  w.ACT_FEEDBACK.onSnapshot();
  const pwToast2 = Array.from($(w, '#toast-stack').querySelectorAll('.toast.bad')).find((el) => /wrong password/.test(el.textContent));
  assert.ok(pwToast2, 'closing Account after failure shows a bad toast');
  Array.from(pwToast2.querySelectorAll('button')).find((b) => b.textContent === 'Show').click();
  await flush();
  assert.equal($(w, '#account').hidden, false, 'Show reopens Account dialog');
  assert.equal($(w, '#acc-tab-me').getAttribute('aria-selected'), 'true', 'Show opens the original tab');

  // E2: clicking Try again on a twice() Remove button does not arm twice().
  $(w, '#acc-tab-users').click();
  await flush();
  const rmBtn = $(w, '[data-focus="account:users:bob:remove"]');
  rmBtn.click();
  rmBtn.click();
  await flush();
  assert.equal(rmCalls, 1);
  assert.equal(rmBtn.textContent, 'Try again');
  rmBtn.click();
  assert.equal(rmBtn.hasAttribute('data-armed'), false, 'Try again must not arm twice()');
  assert.equal(rmBtn.getAttribute('aria-pressed'), 'false', 'Try again must not set aria-pressed=true');
  assert.equal(rmBtn.getAttribute('aria-label'), 'Remove bob', 'Try again must not overwrite aria-label');
  await flush();
  assert.equal(rmCalls, 2, 'Try again sends the retry request');
  assert.equal(rmBtn.textContent, 'Try again');

  // E2 + E3: Remote access tab — Revoke keeps live button on failure and retries without arming; #acc-pair-open uses shared feedback.
  $(w, '#acc-tab-remote').click();
  await flush();
  const revBtn = $(w, '[data-focus="account:users:bob:revoke:b1"]');
  revBtn.click();
  revBtn.click();
  await flush();
  assert.equal(revCalls, 1);
  assert.equal(revBtn.isConnected, true, 'remote Revoke keeps live button on failure (keepDom)');
  assert.equal(revBtn.textContent, 'Try again');
  revBtn.click();
  assert.equal(revBtn.hasAttribute('data-armed'), false, 'remote Revoke Try again must not arm twice()');
  await flush();
  assert.equal(revCalls, 2, 'remote Revoke Try again retries on the live button');

  const pairBtn = $(w, '#acc-pair-open');
  pairBtn.click();
  assert.equal(pairBtn.disabled, true, '#acc-pair-open disables while creating pairing code');
  assert.match(pairBtn.textContent, /Creating/);
  pairBtn.click();
  assert.equal(pairCalls, 1, 'double-click on #acc-pair-open sends only one POST');
  pairResolve();
  await flush();
  assert.equal(pairBtn.textContent, 'Try again');
  assert.match($(w, '.af-why[data-for-focus="account:remote:pair-open"]').textContent, /pair failed/);
  assert.equal($(w, '.acc-err'), null, 'no superseded .acc-err shown for #acc-pair-open failure');
  w.close();
});

// Bug it catches: clicking Cancel on pairSetupCard after a failed pairing submit spawning a persistent error toast.
test('Remote access: Cancel on pairSetupCard clears stale pairing feedback', async () => {
  const w = v2({ query: '?tab=overview' }), base = w.fetch;
  const me = { user: 'local', role: 'admin', local: true, created: '2026-01-01T00:00:00Z', mfa: false, devices: [] };
  const users = { me: 'local', noLoginHere: true, users: [] };
  const remoteState = { installed: true, running: true, magicDns: true, certReady: true, fqdn: 'box.tail.ts.net', enabled: true, origin: 'https://box.tail.ts.net', managed: false };
  w.fetch = (url, opt) => {
    const method = (opt && opt.method) || 'GET';
    if (url === 'me' && method === 'GET') return resJson(200, me);
    if (url === 'users' && method === 'GET') return resJson(200, users);
    if (url === '/api/remote' && method === 'GET') return resJson(200, remoteState);
    return base(url, opt);
  };
  w.CT_ACCOUNT.open(null, 'remote');
  await flush();
  $(w, '#acc-pair-open').click();
  await flush();
  const createBtn = $(w, '[data-focus="account:remote:pair-create"]');
  $(w, '#acc-pair-new-user').value = 'bad user!';
  createBtn.closest('form').dispatchEvent(new w.Event('submit', { bubbles: true, cancelable: true }));
  await flush();
  assert.equal(w.ACT_FEEDBACK.isActive('account:remote:pair-create'), true);
  const cancelBtn = Array.from($(w, '#account-body').querySelectorAll('button')).find((b) => b.textContent === 'Cancel');
  cancelBtn.click();
  assert.equal(w.ACT_FEEDBACK.isActive('account:remote:pair-create'), false, 'Cancel clears pair-create feedback');
  const stale = Array.from($(w, '#toast-stack').querySelectorAll('.toast.bad')).find((el) => /user name/.test(el.textContent));
  assert.equal(stale, undefined, 'Cancel does not leave an error toast for the cancelled form');
  w.close();
});

// Bug it catches (#4645 F2): promoting bob reused focus key account:users:bob:role with keepDom: true, so OK_MS
// clearState and keepDom onDraw overwrote the new Make member button label back to Make admin.
test('Account users: role change keeps Make member label after OK_MS expires', async () => {
  const w = v2({ query: '?tab=overview' }), base = w.fetch;
  const me = { user: 'admin', role: 'admin', created: '2026-01-01T00:00:00Z', mfa: false, devices: [] };
  let bobRole = 'member';
  const rolePosts = [];
  w.fetch = (url, opt) => {
    const method = (opt && opt.method) || 'GET';
    if (url === 'me' && method === 'GET') return resJson(200, me);
    if (url === 'users' && method === 'GET') {
      return resJson(200, {
        me: 'admin',
        noLoginHere: true,
        users: [
          { user: 'admin', role: 'admin', password: true, mfa: false, devices: [] },
          { user: 'bob', role: bobRole, password: true, mfa: false, devices: [] },
        ],
      });
    }
    if (url === 'users' && method === 'POST') {
      const body = JSON.parse(opt.body);
      if (body.action === 'role' && body.user === 'bob') {
        rolePosts.push(body.role);
        bobRole = body.role;
        return resJson(200, {});
      }
    }
    return base(url, opt);
  };
  w.CT_ACCOUNT.open(null, 'users');
  await flush();
  const roleBtn = () => $(w, '[data-user="bob"] [data-focus^="account:users:bob:role"]');
  assert.equal(roleBtn().textContent, 'Make admin');
  roleBtn().click();
  assert.deepEqual(rolePosts, [], 'first click arms confirmation');
  roleBtn().click();
  await flush();
  assert.deepEqual(rolePosts, ['admin']);
  assert.equal(roleBtn().textContent, 'Make member', 'promoted Admin user shows Make member right after reload');
  advance(w, 2500);
  await flush();
  assert.equal(roleBtn().textContent, 'Make member', 'OK_MS expiry must not restore pre-change Make admin label');
  roleBtn().click();
  roleBtn().click();
  await flush();
  assert.deepEqual(rolePosts, ['admin', 'member'], 'clicking Make member demotes bob to member');
  w.close();
});

// Bug it catches: ct-account.js or ct-account-remote.js exceeding the 1000-line file limit.
test('Account scripts stay within the 1000-line limit', () => {
  for (const name of ['ct-account.js', 'ct-account-remote.js']) {
    const lines = readFileSync(new URL(`../../dashboard/parts/${name}`, import.meta.url), 'utf8').split('\n').length;
    assert.ok(lines <= 1000, `${name} has ${lines} lines (> 1000)`);
  }
});

// SPDX-License-Identifier: Apache-2.0
// The Board's login page (login.html, login.js) in jsdom, one page for the file: where signing in goes, the alert
// through a switch of code kind, and the User field's limit.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createRequire } from 'node:module';
import { read } from './dashboard-view.helpers.mjs';

const { JSDOM } = createRequire(import.meta.url)('jsdom');
const settle = () => new Promise((r) => setTimeout(r, 0));
// The server sent a signed-out release-notes link here, with the Board address in ?next= and the anchor kept.
const PAGE = 'https://studio.example.com/login?next=%2F%3Fproject%3Dacme%252Fapp%26version%3D1.2.0#release-notes';
// The login answers, in turn, that each case sets for its own submits (so a case passes when run alone); GET /me is a
// 401 (signed out), so the page stays.
const replies = [];
const answer = (...list) => replies.splice(0, replies.length, ...list);
const w = new JSDOM(read('login.html'), { url: PAGE, runScripts: 'outside-only' }).window;
w.fetch = async (url, opt) => {
  if (!opt) return { ok: false, status: 401 };
  const { status, text, headers } = replies.shift();
  return new Response(text, { status, headers });
};
for (const script of w.document.querySelectorAll('script[src]:not([src="login.js"])')) w.eval(read(script.getAttribute('src')));
// jsdom's location.assign cannot be replaced and does not navigate, so login.js runs with a window whose location
// is a stand-in at the same address that records where the page goes.
const went = [], at = new URL(PAGE);
const location = { origin: at.origin, hostname: at.hostname, search: at.search, hash: at.hash, assign: (u) => went.push(u), replace: (u) => went.push(u) };
w.loginWindow = new Proxy(w, { get: (t, k) => (k === 'location' ? location : Reflect.get(t, k)) });
w.eval(`(function (window) {\n${read('login.js')}\n}(loginWindow));`);
const byId = (id) => w.document.getElementById(id);

const forbidden = { status: 403, text: '<html>Forbidden</html>', headers: { 'Content-Type': 'text/html;charset=utf-8' } };

test('login hides the origin guard HTML and shows a plain device name refusal', async () => {
  answer(forbidden, { status: 400, text: 'Check the device name.' });
  byId('login-user').value = 'ana';
  for (const message of ['The server refused the request (HTTP 403).', 'Check the device name.']) {
    byId('login-secret').value = 'example password';
    byId('login-password').dispatchEvent(new w.Event('submit', { cancelable: true }));
    await settle();
    assert.equal(byId('login-error').textContent, message);
  }
});

test('password setup hides the origin guard HTML and shows a plain refusal', async () => {
  const server = read('../scripts/dashboard_server_base.py');
  const page = /SETUP_PAGE = b'''([\s\S]*?)'''/.exec(server)[1];
  const dom = new JSDOM(page, { url: 'https://studio/setup', runScripts: 'outside-only' }).window;
  try {
    const replies = [forbidden, { status: 400, text: 'Check the password.' }];
    dom.fetch = async () => {
      const reply = replies.shift();
      return new Response(reply.text, reply);
    };
    for (const script of dom.document.scripts) dom.eval(script.src ? read(script.getAttribute('src').slice(1)) : script.textContent);
    for (const message of ['The server refused the request (HTTP 403).', 'Check the password.']) {
      await dom.f.onsubmit(new dom.Event('submit'));
      assert.equal(dom.m.textContent, message);
    }
  } finally {
    dom.close();
  }
});

// Bug it catches: signing in always opened the Board's start, so a signed-out Board link (a release's notes, with its
// project, version and anchor) lost the address it was opened at. An address off this server is never followed.
test('backTo: signing in goes back to the address the server sent here from, with its anchor', () => {
  const { backTo } = w.DASH_LOGIN;
  assert.equal(backTo('?next=%2F%3Fproject%3Dacme%252Fapp%26version%3D1.2.0', '#release-notes'), '/?project=acme%2Fapp&version=1.2.0#release-notes');
  assert.equal(backTo('', '#panel-board'), '/#panel-board', 'no next: the Board start, the anchor kept');
  // A tab or a new line inside the leading slashes: the browser drops it and would go to that host.
  assert.deepEqual(['?next=%2F%2Fevil.example.com', '?next=https%3A%2F%2Fevil.example.com', '?next=%2F%5Cevil.example.com', '?next=%2F%09%2Fevil.example.com',
    '?next=%2F%0A%5Cevil.example.com'].map((s) => backTo(s, '')), ['/', '/', '/', '/', '/'], 'an address off this server');
  // Bug it catches: "/..//host" parses on this origin to the path "//host", which location.assign reads as that host.
  assert.deepEqual(['?next=%2F..%2F%2Fevil.example.com', '?next=%2F..%2F%5Cevil.example.com'].map((s) => backTo(s, '')), ['/', '/'],
    'a parent segment before two slashes');
});

// Bug it catches: after a refused authenticator code, Use a recovery code showed the empty recovery field under the
// old "wrong code" alert.
test('switching the kind of code clears the refusal of the code before', async () => {
  answer({ status: 202, text: '' }, { status: 401, text: 'wrong code' }); // the password asks a code; the code is wrong
  byId('login-user').value = 'ana'; byId('login-secret').value = 'a long password';
  byId('login-password').dispatchEvent(new w.Event('submit', { cancelable: true }));
  await settle();
  byId('login-code-input').value = '123456';
  byId('login-code').dispatchEvent(new w.Event('submit', { cancelable: true }));
  await settle();
  assert.equal(byId('login-error').textContent, 'wrong code', 'the refusal shows first');
  byId('login-recovery').click();
  assert.deepEqual([byId('login-error').hidden, byId('login-error').textContent], [true, ''], 'the switch cleared it');
});

// Bug it catches (hbe2d342434cc): an in-flight code refusal still cleared input and called say() after the user
// switched code kind (authenticator -> recovery or recovery -> authenticator), putting the error under the other field.
test('a pending code refusal does not appear under the other code kind after switching', async () => {
  const realFetch = w.fetch;
  try {
    for (const startRecovery of [false, true]) {
      let resolvePost;
      w.fetch = () => new Promise((r) => { resolvePost = r; });
      if ((byId('login-code').dataset.recovery === 'on') !== startRecovery) byId('login-recovery').click();
      byId('login-code-input').value = startRecovery ? '0000-0000-0000-0000' : '123456';
      byId('login-code').dispatchEvent(new w.Event('submit', { cancelable: true }));
      byId('login-recovery').click();
      const typed = startRecovery ? '654321' : '1111-2222-3333-4444';
      byId('login-code-input').value = typed;
      resolvePost({ status: 401, text: () => Promise.resolve('wrong code') });
      await settle();
      assert.deepEqual([byId('login-error').hidden, byId('login-error').textContent], [true, ''], `stale refusal leaked (from recovery=${startRecovery})`);
      assert.equal(byId('login-code-input').value, typed, `stale refusal wiped input typed after switch (from recovery=${startRecovery})`);
    }
  } finally {
    w.fetch = realFetch;
  }
});

// Bug it catches: a successful login always opened '/', so a signed-out release-notes link lost its project, version
// and anchor. The code step is answered 200, through the page's own submit. It sets its own reply, as a rerun of this
// case alone (the project runner's --test-name-pattern) has no case before it to use up the earlier replies.
test('a successful login goes to the Board address the server sent here from', async () => {
  answer({ status: 200, text: 'ok' });
  byId('login-code-input').value = '0000-0000-0000-0000';
  byId('login-code').dispatchEvent(new w.Event('submit', { cancelable: true }));
  await settle();
  assert.deepEqual(went, ['/?project=acme%2Fapp&version=1.2.0#release-notes']);
});

// Bug it catches: the User field took any length, so a pasted 41st character sent a name the server cannot register.
// jsdom does not cut typed text at maxlength, so the field's limit is read and held to the server's USER pattern.
test('the User field takes no more characters than a user name can have', () => {
  const server = read('../scripts/dashboard_server_base.py');
  const most = Number(/^USER = re\.compile\(r'\^\[[^\]]+\]\{1,(\d+)\}\$'\)/m.exec(server)[1]);
  assert.equal(byId('login-user').maxLength, most);
});

// Bug it catches: when /login?next=/terminal loaded for a pp_device-only or loopback browser, login.js fetched /me
// (which returned 200) and immediately redirected back to /terminal instead of letting the user obtain a pp_session.
test('login page for /terminal does not auto-redirect when /me succeeds', async () => {
  for (const url of [
    'https://studio.example.com/login?next=%2Fterminal',
    'https://studio.example.com/login?next=%2Fterminal%3Fpulse%3D1',
  ]) {
    const dom = new JSDOM(read('login.html'), { url, runScripts: 'outside-only' }).window;
    const moved = [];
    let meCalls = 0;
    dom.fetch = (reqUrl) => {
      if (reqUrl === '/me') meCalls += 1;
      return Promise.resolve({ ok: true, status: 200, json: () => Promise.resolve({ user: 'max' }) });
    };
    dom.DASH_FOCUS = { focusInto() {}, focusQuiet() {} };
    const u = new URL(url);
    const loc = { origin: u.origin, hostname: u.hostname, search: u.search, hash: u.hash, assign: (p) => moved.push(p), replace: (p) => moved.push(p) };
    dom.loginWindow = new Proxy(dom, { get: (t, k) => (k === 'location' ? loc : Reflect.get(t, k)) });
    dom.eval(`(function (window) {\n${read('login.js')}\n}(loginWindow));`);
    await settle();
    assert.deepEqual([meCalls, moved], [0, []], url);
  }
});

function mountLogin(url, fetchImpl) {
  const dom = new JSDOM(read('login.html'), { url, runScripts: 'outside-only' }).window;
  const moved = [];
  let meCalls = 0;
  dom.fetch = (reqUrl, opt) => {
    if (!opt && reqUrl === '/me') meCalls += 1;
    return fetchImpl(reqUrl, opt);
  };
  dom.DASH_FOCUS = { focusInto() {}, focusQuiet() {} };
  const u = new URL(url);
  const loc = { origin: u.origin, hostname: u.hostname, search: u.search, hash: u.hash, assign: (p) => moved.push(p), replace: (p) => moved.push(p) };
  dom.loginWindow = new Proxy(dom, { get: (t, k) => (k === 'location' ? loc : Reflect.get(t, k)) });
  dom.eval(`(function (window) {\n${read('login.js')}\n}(loginWindow));`);
  return { dom, moved, getMeCalls: () => meCalls };
}

// Bug it catches (#4621): pp_device-only /login?next=/?tab=terminal&session=ct-1 fetched /me and auto-redirected
// instead of staying on the login form and returning to the requested Board session after sign-in.
test('login page for /?tab=terminal&session=ct-1 stays on form and returns after sign-in', async () => {
  const url = 'https://studio.example.com/login?next=%2F%3Ftab%3Dterminal%26session%3Dct-1';
  const { dom, moved, getMeCalls } = mountLogin(url, (_reqUrl, opt) => (
    opt ? Promise.resolve(new Response('ok', { status: 200 }))
      : Promise.resolve({ ok: true, status: 200, json: () => Promise.resolve({ user: 'max' }) })
  ));
  try {
    await settle();
    assert.deepEqual([getMeCalls(), moved], [0, []], 'must stay on login form when /me succeeds');
    dom.document.getElementById('login-user').value = 'max';
    dom.document.getElementById('login-secret').value = 'example password';
    dom.document.getElementById('login-password').dispatchEvent(new dom.Event('submit', { cancelable: true }));
    await settle();
    assert.deepEqual(moved, ['/?tab=terminal&session=ct-1'], 'must return to the requested Board URL after sign-in');
  } finally {
    dom.close();
  }
});

// Bug it catches (#4621): pp_device-only /login?next=/index.html?tab=terminal&session=ct-1 fetched /me and
// auto-redirected instead of staying on the login form and returning to the requested Board session after sign-in.
test('login page for /index.html?tab=terminal&session=ct-1 stays on form and returns after sign-in', async () => {
  const url = 'https://studio.example.com/login?next=%2Findex.html%3Ftab%3Dterminal%26session%3Dct-1';
  const { dom, moved, getMeCalls } = mountLogin(url, (_reqUrl, opt) => (
    opt ? Promise.resolve(new Response('ok', { status: 200 }))
      : Promise.resolve({ ok: true, status: 200, json: () => Promise.resolve({ user: 'max' }) })
  ));
  try {
    await settle();
    assert.deepEqual([getMeCalls(), moved], [0, []], 'must stay on login form when /me succeeds');
    dom.document.getElementById('login-user').value = 'max';
    dom.document.getElementById('login-secret').value = 'example password';
    dom.document.getElementById('login-password').dispatchEvent(new dom.Event('submit', { cancelable: true }));
    await settle();
    assert.deepEqual(moved, ['/index.html?tab=terminal&session=ct-1'], 'must return to the requested Board URL after sign-in');
  } finally {
    dom.close();
  }
});

// Bug it catches (#4621): matching tab=terminal too broadly would disable auto-redirect for non-terminal Board links
// on trusted devices.
test('login page for /?tab=live&session=ct-1 still auto-redirects when /me succeeds', async () => {
  const url = 'https://studio.example.com/login?next=%2F%3Ftab%3Dlive%26session%3Dct-1';
  const { dom, moved, getMeCalls } = mountLogin(url, () => (
    Promise.resolve({ ok: true, status: 200, json: () => Promise.resolve({ user: 'max' }) })
  ));
  try {
    await settle();
    assert.deepEqual([getMeCalls(), moved], [1, ['/?tab=live&session=ct-1']]);
  } finally {
    dom.close();
  }
});

// Bug it catches (#4621): URLSearchParams.get('tab') reads the first tab value, so /?tab=&tab=terminal is not a
// terminal tab and must still auto-redirect (matching Python keep_blank_values=True).
test('login page for /?tab=&tab=terminal still auto-redirects when /me succeeds', async () => {
  const url = 'https://studio.example.com/login?next=%2F%3Ftab%3D%26tab%3Dterminal';
  const { dom, moved, getMeCalls } = mountLogin(url, () => (
    Promise.resolve({ ok: true, status: 200, json: () => Promise.resolve({ user: 'max' }) })
  ));
  try {
    await settle();
    assert.deepEqual([getMeCalls(), moved], [1, ['/?tab=&tab=terminal']]);
  } finally {
    dom.close();
  }
});

function mountPairLogin(url, opts = {}) {
  const dom = new JSDOM(read('login.html'), { url, runScripts: 'outside-only' }).window;
  const moved = [];
  const replaced = [];
  const calls = [];
  const copied = [];
  const u = new URL(url);
  const loc = {
    origin: u.origin,
    hostname: u.hostname,
    pathname: u.pathname,
    search: u.search,
    hash: u.hash,
    assign: (p) => moved.push(p),
    replace: (p) => moved.push(p),
  };
  const hist = {
    replaceState: (_state, _title, nextUrl) => {
      replaced.push(nextUrl);
      const parsed = new URL(nextUrl, u.origin);
      loc.pathname = parsed.pathname;
      loc.search = parsed.search;
      loc.hash = parsed.hash;
    },
  };
  const ua = opts.ua || 'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 Chrome/126.0.0.0 Mobile Safari/537.36';
  Object.defineProperty(dom.navigator, 'userAgent', { configurable: true, value: ua });
  Object.defineProperty(dom.navigator, 'standalone', { configurable: true, value: Boolean(opts.standalone) });
  Object.defineProperty(dom.navigator, 'maxTouchPoints', { configurable: true, value: opts.maxTouchPoints || 0 });
  Object.defineProperty(dom.navigator, 'clipboard', {
    configurable: true,
    value: { writeText: (t) => { copied.push(t); return Promise.resolve(); } },
  });
  dom.matchMedia = (q) => ({ matches: Boolean(opts.standalone && q === '(display-mode: standalone)'), addEventListener() {} });
  if (opts.pushManager) dom.pushManager = opts.pushManager;
  if (opts.Notification) dom.Notification = opts.Notification;
  dom.DASH_FOCUS = { focusInto: (el) => { if (el && typeof el.focus === 'function') el.focus(); }, focusQuiet() {} };
  dom.fetch = (reqUrl, init) => {
    const method = (init && init.method) || 'GET';
    const body = init && init.body ? JSON.parse(init.body) : null;
    calls.push({ url: String(reqUrl), method, body });
    return opts.fetchImpl ? opts.fetchImpl(String(reqUrl), method, body) : Promise.resolve({ ok: false, status: 401, text: async () => '' });
  };
  dom.eval(read('parts/ct-push.js'));
  dom.loginWindow = new Proxy(dom, {
    get: (t, k) => (k === 'location' ? loc : k === 'history' ? hist : Reflect.get(t, k)),
  });
  dom.eval(`(function (window) {\n${read('login.js')}\n}(loginWindow));`);
  return { dom, moved, replaced, calls, copied, loc };
}

// Bug it catches (#4637): leaving #pair= in location.hash lets redirects/history leak the one-time token,
// or redeeming on GET burns the code before the user confirms.
test('login strips #pair= via history.replaceState on load with zero GET redemption or /me auto-redirect', async () => {
  const url = 'https://studio.example.ts.net/login?pair=1&next=%2F%3Ftab%3Dlive#pair=K7QM4RDX';
  const { dom, replaced, calls, moved, loc } = mountPairLogin(url);
  try {
    await settle();
    assert.deepEqual(replaced, ['/login?pair=1&next=%2F%3Ftab%3Dlive']);
    assert.equal(loc.hash, '');
    assert.deepEqual(calls, [], 'zero /login POST or /me GET on load');
    assert.deepEqual(moved, [], 'no auto-redirect when pairing');
    assert.equal(dom.document.querySelector('[style]'), null, 'CSP style-src self: zero inline style attributes');
  } finally {
    dom.close();
  }
});

// Bug it catches (#4637): iPhone Safari must show the 3-step Home Screen guide and copy the code without consuming it,
// while Just use Safari switches to the confirmation card without redeeming until confirmed.
test('iPhone Safari shows 3-step Home Screen guide, copies code without redeeming, and offers Just use Safari', async () => {
  const iosUa = 'Mozilla/5.0 (iPhone; CPU iPhone OS 18_4 like Mac OS X) AppleWebKit/605.1.15 Version/18.4 Mobile/15E148 Safari/604.1';
  const url = 'https://studio.example.ts.net/login?pair=1#pair=K7QM4RDX';
  const { dom, calls, copied } = mountPairLogin(url, { ua: iosUa, standalone: false });
  try {
    const view = dom.document.getElementById('pair-view');
    assert.equal(view.hidden, false);
    assert.equal(view.dataset.state, 'safari');
    assert.equal(dom.document.getElementById('login-title').textContent, 'Install Conveyor on iPhone');
    assert.equal(dom.document.getElementById('pair-code-display').textContent, 'K7QM-4RDX');
    assert.equal(view.querySelectorAll('.pair-step-item').length, 2);
    dom.document.getElementById('pair-copy-btn').click();
    await settle();
    assert.deepEqual(copied, ['K7QM-4RDX']);
    assert.deepEqual(calls, [], 'Copy code must not redeem the code');
    dom.document.getElementById('pair-just-safari').click();
    assert.equal(view.dataset.state, 'confirm');
    assert.equal(dom.document.getElementById('login-title').textContent, 'Trust this device?');
    assert.deepEqual(calls, [], 'Just use Safari must not redeem until Trust this device is pressed');
  } finally {
    dom.close();
  }
});

// Bug it catches (#4637): iPhone Home Screen app starts at / -> /login?next=%2F with no #pair= or ?pair=1; it must
// default to the code form, post {pair, label} to /login, then allow enabling Web Push and opening Conveyor.
test('iPhone standalone PWA defaults to pairing code form, posts {pair, label}, enables push, and opens Conveyor', async () => {
  const iosUa = 'Mozilla/5.0 (iPhone; CPU iPhone OS 18_4 like Mac OS X) AppleWebKit/605.1.15 Version/18.4 Mobile/15E148 Safari/604.1';
  const pubKey = 'BEl62iUYgUivxIkv69yViEuiBIa-Ib9-SkvMeAtA3LFgDzkrxZJjSgSnfckjBJuBkr3qBUYIHBQFLXYp5Nksh8U';
  let permAsked = 0;
  let subOpts = null;
  const { dom, calls, moved } = mountPairLogin('https://studio.example.ts.net/login?next=%2F', {
    ua: iosUa,
    standalone: true,
    Notification: { permission: 'default', requestPermission: async () => { permAsked += 1; return 'granted'; } },
    pushManager: {
      getSubscription: async () => null,
      subscribe: async (o) => {
        subOpts = o;
        return { toJSON: () => ({ endpoint: 'https://web.push.apple.com/sub-1', keys: { p256dh: pubKey, auth: 'AAAAAAAAAAAAAAAAAAAAAA' } }) };
      },
    },
    fetchImpl: async (u, m) => {
      if (u === '/login' && m === 'POST') return new Response('ok', { status: 200 });
      if (u === '/me' && m === 'GET') return new Response(JSON.stringify({ user: 'admin' }), { status: 200, headers: { 'Content-Type': 'application/json' } });
      if (u === '/api/push/key' && m === 'GET') return new Response(JSON.stringify({ publicKey: pubKey }), { status: 200, headers: { 'Content-Type': 'application/json' } });
      if (u === '/api/push/subscribe' && m === 'POST') return new Response(JSON.stringify({ ok: true }), { status: 200, headers: { 'Content-Type': 'application/json' } });
      return new Response('', { status: 404 });
    },
  });
  try {
    const view = dom.document.getElementById('pair-view');
    assert.equal(view.dataset.state, 'code');
    assert.equal(dom.document.getElementById('pair-submit-btn').textContent, 'Trust this iPhone');
    dom.document.getElementById('pair-code-input').value = 'k7qm-4rdx';
    dom.document.getElementById('pair-label-input').value = 'My iPhone';
    dom.document.getElementById('pair-code-form').dispatchEvent(new dom.Event('submit', { cancelable: true }));
    await settle();
    assert.deepEqual(calls[0], { url: '/login', method: 'POST', body: { pair: 'K7QM4RDX', label: 'My iPhone' } });
    assert.equal(view.dataset.state, 'connected');
    assert.equal(dom.document.getElementById('pair-connected-chip').textContent, '● Connected as admin');
    assert.ok(dom.localStorage.getItem('conveyor-board-login'), 'records login marker');
    dom.document.getElementById('pair-enable-push').click();
    await settle();
    assert.equal(permAsked, 1);
    assert.equal(subOpts.userVisibleOnly, true);
    const subCall = calls.find((c) => c.url === '/api/push/subscribe');
    assert.equal(subCall.method, 'POST');
    assert.equal(subCall.body.endpoint, 'https://web.push.apple.com/sub-1');
    assert.deepEqual(
      JSON.parse(dom.localStorage.getItem('conveyor-board-layout-2')).notify,
      { enabled: true, sound: false, events: { needs: true, suite: true, idle: false, terminal: false } },
      'enabling push saves notify prefs to localStorage so Preferences and in-Board alerts match the server',
    );
    assert.equal(dom.document.getElementById('pair-push-status').textContent, 'Push notifications enabled.');
    dom.document.getElementById('pair-open-board').click();
    assert.deepEqual(moved, ['/']);
  } finally {
    dom.close();
  }
});

// Bug it catches (#4637): Android/desktop browsers must see the 1-tap Trust this device confirmation card and submit
// {pair, label} on click, or return to the password form on Cancel.
test('Android browser shows 1-tap trust confirmation and submits {pair, label} without auto-redeeming', async () => {
  const url = 'https://studio.example.ts.net/login?pair=1#pair=K7QM4RDX';
  const { dom, calls } = mountPairLogin(url, {
    fetchImpl: async (u, m) => (u === '/login' && m === 'POST' ? new Response('ok', { status: 200 }) : new Response('{}', { status: 200 })),
  });
  try {
    const view = dom.document.getElementById('pair-view');
    assert.equal(view.dataset.state, 'confirm');
    assert.match(view.textContent, /studio\.example\.ts\.net/);
    assert.match(view.textContent, /Trusted for 1 year \(revocable\)/);
    assert.equal(dom.document.getElementById('pair-label-input').value, 'Chrome on Android');
    assert.equal(calls.length, 0);
    dom.document.getElementById('pair-confirm-form').dispatchEvent(new dom.Event('submit', { cancelable: true }));
    await settle();
    assert.deepEqual(calls[0], { url: '/login', method: 'POST', body: { pair: 'K7QM4RDX', label: 'Chrome on Android' } });
    assert.equal(view.dataset.state, 'connected');
  } finally {
    dom.close();
  }
  const cancelled = mountPairLogin(url);
  try {
    const view = cancelled.dom.document.getElementById('pair-view');
    cancelled.dom.document.getElementById('pair-cancel-btn').click();
    assert.equal(view.hidden, true);
    assert.equal(cancelled.dom.document.getElementById('login-password').hidden, false);
    assert.deepEqual(cancelled.calls, [], 'Cancel must return to password form without redeeming');
  } finally {
    cancelled.dom.close();
  }
});

// Bug it catches (#4637): expired or invalid pairing codes must show recovery actions (Enter a new code / Sign in with password).
test('expired pairing code shows warning callout and recovery buttons', async () => {
  const url = 'https://studio.example.ts.net/login?pair=1#pair=BADCODE1';
  const { dom } = mountPairLogin(url, {
    fetchImpl: async () => new Response('invalid or expired pairing code', { status: 401 }),
  });
  try {
    const view = dom.document.getElementById('pair-view');
    assert.equal(view.dataset.state, 'confirm');
    dom.document.getElementById('pair-confirm-form').dispatchEvent(new dom.Event('submit', { cancelable: true }));
    await settle();
    assert.equal(view.dataset.state, 'expired');
    assert.match(dom.document.getElementById('pair-expired-msg').textContent, /expired or was already used/i);
    dom.document.getElementById('pair-new-code').click();
    assert.equal(view.dataset.state, 'code');
    assert.equal(dom.document.getElementById('pair-code-input').value, '');
    dom.document.getElementById('pair-use-password').click();
    assert.equal(view.hidden, true);
    assert.equal(dom.document.getElementById('login-password').hidden, false);
  } finally {
    dom.close();
  }
});

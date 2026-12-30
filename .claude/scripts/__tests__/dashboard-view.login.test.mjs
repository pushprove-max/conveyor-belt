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

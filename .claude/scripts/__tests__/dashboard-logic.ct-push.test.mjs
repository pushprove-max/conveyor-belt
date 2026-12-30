// SPDX-License-Identifier: Apache-2.0
// Pure unit tests for shared Web Push helpers (parts/ct-push.js, window.CT_PUSH).
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const src = readFileSync(new URL('../../dashboard/parts/ct-push.js', import.meta.url), 'utf8');
const plain = (x) => JSON.parse(JSON.stringify(x));

function makePush({ fetch, pushManager, now } = {}) {
  const ctx = {
    window: {
      atob: (s) => Buffer.from(s, 'base64').toString('binary'),
      fetch: fetch || (async () => ({ ok: true, status: 200, text: async () => '{}' })),
      pushManager: pushManager ?? { subscribe: async () => ({}), getSubscription: async () => null },
    },
    Date: now ? { now } : Date,
  };
  vm.runInNewContext(src, ctx);
  return ctx.window.CT_PUSH;
}

// Bug it catches (F1): readReply or replyReason mishandling JSON, plain-text, empty, or json()-only responses.
test('readReply and replyReason handle JSON, plain-text, empty, and json()-only replies', async () => {
  const push = makePush();

  const jsonReply = await push.readReply({
    ok: true,
    status: 200,
    text: async () => JSON.stringify({ ok: true, message: 'Created' }),
  });
  assert.deepEqual(plain(jsonReply), {
    ok: true,
    status: 200,
    data: { ok: true, message: 'Created' },
    text: '{"ok":true,"message":"Created"}',
  });
  assert.equal(push.replyReason(jsonReply), 'Created');

  const textReply = await push.readReply({
    ok: false,
    status: 500,
    text: async () => 'disk full',
  });
  assert.deepEqual(plain(textReply), { ok: false, status: 500, data: null, text: 'disk full' });
  assert.equal(push.replyReason(textReply), 'disk full');

  const emptyReply = await push.readReply({
    ok: false,
    status: 502,
    text: async () => '',
  });
  assert.deepEqual(plain(emptyReply), { ok: false, status: 502, data: null, text: '' });
  assert.equal(push.replyReason(emptyReply), 'HTTP 502');

  const jsonOnlyReply = await push.readReply({
    ok: false,
    status: 400,
    json: async () => ({ message: 'bad payload' }),
  });
  assert.deepEqual(plain(jsonOnlyReply), { ok: false, status: 400, data: { message: 'bad payload' }, text: '' });
  assert.equal(push.replyReason(jsonOnlyReply), 'bad payload');

  const badJsonOnly = await push.readReply({
    ok: false,
    status: 0,
    json: async () => { throw new Error('boom'); },
  });
  assert.deepEqual(plain(badJsonOnly), { ok: false, status: 0, data: null, text: '' });
  assert.equal(push.replyReason(badJsonOnly), 'HTTP 0');
});

// Bug it catches (F2): urlBase64ToUint8Array corrupting URL-safe (-, _) unpadded base64 VAPID keys.
test('urlBase64ToUint8Array decodes unpadded URL-safe base64 to exact bytes', () => {
  const push = makePush();
  // [0xfb, 0xef, 0xbe, 0xff, 0x00] -> standard base64 "++--/wA=" -> URL-safe unpadded "--_-_wA"
  const expected = new Uint8Array([0xfb, 0xef, 0xbe, 0xff, 0x00]);
  const b64url = Buffer.from(expected).toString('base64').replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
  assert.ok(!b64url.includes('='));
  assert.ok(b64url.includes('-') && b64url.includes('_'));
  assert.deepEqual(Array.from(push.urlBase64ToUint8Array(b64url)), Array.from(expected));
});

// Bug it catches (F2): loadPushKey failing to cache bytes or losing the error reason on failure.
test('loadPushKey caches decoded key bytes and exposes last error on failure', async () => {
  let calls = 0;
  let mode = 'http-fail';
  const expected = new Uint8Array([4, 251, 255, 1, 2]);
  const keyB64 = Buffer.from(expected).toString('base64').replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
  const push = makePush({
    fetch: async (url) => {
      assert.equal(url, '/api/push/key');
      calls += 1;
      if (mode === 'http-fail') return { ok: false, status: 503, text: async () => 'keys disabled' };
      if (mode === 'throw') throw new Error('offline');
      if (mode === 'missing-key') return { ok: true, status: 200, text: async () => '{}' };
      return { ok: true, status: 200, text: async () => JSON.stringify({ publicKey: keyB64 }) };
    },
  });

  assert.equal(await push.loadPushKey(), null);
  assert.equal(push.keyBytes(), null);
  assert.equal(push.keyError(), 'keys disabled');

  mode = 'throw';
  assert.equal(await push.loadPushKey(), null);
  assert.equal(push.keyError(), 'offline');

  mode = 'missing-key';
  assert.equal(await push.loadPushKey(), null);
  assert.equal(push.keyError(), '{}');

  mode = 'ok';
  const bytes = await push.loadPushKey();
  assert.deepEqual(Array.from(bytes), Array.from(expected));
  assert.equal(push.keyBytes(), bytes);
  assert.equal(push.keyError(), '');

  const beforeRepeat = calls;
  const cached = await push.loadPushKey();
  assert.equal(cached, bytes);
  assert.equal(calls, beforeRepeat, 'second loadPushKey must return cached bytes without fetching');
});

// Bug it catches (F3): post dropping Content-Type, JSON body serialization, or keepalive option.
test('post sends JSON body with Content-Type header and passes keepalive through', async () => {
  const seen = [];
  const push = makePush({
    fetch: async (path, init) => {
      seen.push({ path, init });
      return { ok: true, status: 200, text: async () => JSON.stringify({ ok: true }) };
    },
  });

  const r1 = await push.post('/api/push/prefs', { endpoint: 'e1', prefs: { enabled: true } });
  assert.equal(r1.ok, true);
  assert.equal(seen[0].path, '/api/push/prefs');
  assert.equal(seen[0].init.method, 'POST');
  assert.equal(seen[0].init.headers['Content-Type'], 'application/json');
  assert.deepEqual(JSON.parse(seen[0].init.body), { endpoint: 'e1', prefs: { enabled: true } });
  assert.equal(seen[0].init.keepalive, undefined);

  await push.post('/api/push/viewing', { endpoint: 'e1', sessionId: null }, { keepalive: true });
  assert.equal(seen[1].init.keepalive, true);
  assert.equal(seen[1].init.headers['Content-Type'], 'application/json');
  assert.deepEqual(JSON.parse(seen[1].init.body), { endpoint: 'e1', sessionId: null });
});

// Bug it catches (F4): reportViewing flooding same-session repeats within 5s or suppressing changed/keepalive reports.
test('reportViewing throttles same session within 5s and sends changed, expired, keepalive, or reset reports at once', async () => {
  let clock = 10_000;
  const sent = [];
  const sub = { endpoint: 'https://push.example/1' };
  const push = makePush({
    now: () => clock,
    fetch: async (path, init) => {
      sent.push({ path, body: JSON.parse(init.body), keepalive: Boolean(init.keepalive) });
      return { ok: true, status: 200, text: async () => '{}' };
    },
  });

  assert.equal(push.VIEWING_REPEAT_MS, 5000);
  push.reportViewing(null, 's1');
  assert.equal(sent.length, 0);
  assert.equal(push.hasViewing(), false);

  push.reportViewing(sub, 's1');
  assert.equal(sent.length, 1);
  assert.deepEqual(sent[0], { path: '/api/push/viewing', body: { endpoint: sub.endpoint, sessionId: 's1' }, keepalive: false });
  assert.equal(push.hasViewing(), true);

  // Repeat within 5s is suppressed.
  clock += 4999;
  push.reportViewing(sub, 's1');
  assert.equal(sent.length, 1);

  // Keepalive sends at once even within 5s.
  push.reportViewing(sub, 's1', true);
  assert.equal(sent.length, 2);
  assert.equal(sent[1].keepalive, true);

  // Changed session sends at once.
  push.reportViewing(sub, 's2');
  assert.equal(sent.length, 3);
  assert.equal(sent[2].body.sessionId, 's2');

  // Once 5s elapses, same session sends again.
  clock += 5000;
  push.reportViewing(sub, 's2');
  assert.equal(sent.length, 4);

  // After resetViewing(), same session sends at once even at the same clock.
  push.resetViewing();
  assert.equal(push.hasViewing(), false);
  push.reportViewing(sub, 's2');
  assert.equal(sent.length, 5);

  // Clearing session sends null once and suppresses repeated null.
  push.reportViewing(sub, null);
  assert.equal(sent.length, 6);
  assert.equal(sent[5].body.sessionId, null);
  assert.equal(push.hasViewing(), false);
  clock += 10_000;
  push.reportViewing(sub, null);
  assert.equal(sent.length, 6);
});

// SPDX-License-Identifier: Apache-2.0
// The Account & Security dialog's rules (parts/ct-account.js, window.CT_ACCOUNT.rules), with no page: the tabs of each
// kind of account, the tab shown, the last-admin and own-row guard and the user name check. What the dialog does with
// them: dashboard-view.ct2-account.test.mjs.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { test } from 'node:test';

const SRC = fs.readFileSync(new URL('../../dashboard/parts/ct-account.js', import.meta.url), 'utf8');
// With no DASH_APP the file gives its rules alone.
const R = (() => { const win = {}; new Function('window', SRC)(win); return win.CT_ACCOUNT.rules; })();
const ids = (me) => R.tabsOf(me).map(([id]) => id);

// Bugs it catches: a member given the Users or No login tab, an answer with no role (or none at all) read as an
// admin, and "this device" opened on its own account, which has nothing to manage.
test('tabsOf: an admin, this device, a member and an odd answer', () => {
  assert.deepEqual(R.tabsOf({ role: 'admin' }).map(([, t]) => t), ['Your account', 'Users (Admin)', 'No login on this device']);
  assert.deepEqual(R.tabsOf({ role: 'admin', local: true }).map(([, t]) => t), ['Users', 'No login on this device', 'Your account']);
  assert.deepEqual(ids({ role: 'member' }), ['me']);
  assert.deepEqual(ids({ role: 'member', local: true }), ['me'], 'local alone gives no admin tab');
  assert.deepEqual(ids({ role: 'admin', local: 'yes' }), ['me', 'users', 'nologin'], 'only local === true is this device');
  for (const odd of [null, undefined, 'admin', {}, []]) assert.deepEqual(ids(odd), ['me'], JSON.stringify(odd));
});

// Bug it catches: a tab kept after the account changed (a member left on Users after an admin made them member).
test('tabOf: the tab asked for when the account has it, else its first', () => {
  assert.equal(R.tabOf({ role: 'admin' }, 'nologin'), 'nologin');
  assert.equal(R.tabOf({ role: 'member' }, 'users'), 'me');
  assert.equal(R.tabOf({ role: 'admin', local: true }, null), 'users');
  assert.equal(R.tabOf({ role: 'admin' }, 'login'), 'me', 'a tab no account has');
});

// Bugs it catches: the last admin left with Make member or Remove (counting "1 or fewer" rows, or only your own row),
// a guard that counts members as admins, and the own-row guard given to another user of the same name's prefix.
test('guardOf: last is the one admin of the list; self is the user logged in', () => {
  const max = { user: 'max', role: 'admin' }, ann = { user: 'ann', role: 'member' }, bo = { user: 'bo', role: 'admin' };
  assert.deepEqual(R.guardOf(max, [max, ann], 'ann'), { last: true, self: false });
  assert.deepEqual(R.guardOf(ann, [max, ann], 'max'), { last: false, self: false }, 'a member is never the last admin');
  assert.deepEqual(R.guardOf(max, [max, bo], 'max'), { last: false, self: true });
  assert.deepEqual(R.guardOf({ user: 'ma', role: 'admin' }, [max, bo], 'max'), { last: false, self: false });
  assert.deepEqual(R.guardOf(max, [max, null, 'x'], 'this device'), { last: true, self: false }, 'odd rows are not admins');
  assert.deepEqual(R.guardOf(max, null, null), { last: false, self: false }, 'no list: no admin is counted');
});

// Bug it catches: a name the server's user rule refuses (dashboard_server_base.py USER) sent, or one it takes refused.
test('nameOk: 1 to 40 letters, digits, ., _ or -', () => {
  for (const ok of ['a', 'ann.b_c-1', 'A'.repeat(40)]) assert.equal(R.nameOk(ok), true, ok);
  for (const bad of ['', 'A'.repeat(41), 'ann smith', 'ann/x', 'añn', ' ann', null, 7]) assert.equal(R.nameOk(bad), false, String(bad));
});

// Bug it catches: a device the server labelled "device" (it was given no label) named "the device device", or a label
// that only holds the word drawn as unnamed. account.js reads this same rule.
test('unnamed: no label, an empty one or "device" in any case; any other label names the device', () => {
  for (const d of [{}, { label: null }, { label: '' }, { label: 'device' }, { label: 'Device' }]) assert.equal(R.unnamed(d), true, JSON.stringify(d));
  for (const d of [{ label: 'Chrome on Mac' }, { label: 'my device' }, { label: 7 }]) assert.equal(R.unnamed(d), false, JSON.stringify(d));
});

// Bug it catches: a write that does not name the user the page shows, so the server acts for whoever's cookie the
// browser sends now (an admin who logged in in another tab) and the tab draws that user's secret for the shown one.
test('sentFor: the body with as, the shown user\'s name and created; no account read, the body as it is', () => {
  const body = { action: 'mfa-setup' };
  assert.deepEqual(R.sentFor({ user: 'ann', role: 'member', created: '2026-11-01T10:00:00Z' }, body),
    { action: 'mfa-setup', as: { user: 'ann', created: '2026-11-01T10:00:00Z' } });
  assert.deepEqual(body, { action: 'mfa-setup' }, 'the body given is not changed');
  assert.deepEqual(R.sentFor({ user: 'this device', role: 'admin', local: true }, { action: 'add', user: 'bo', role: 'member' }),
    { action: 'add', user: 'bo', role: 'member', as: { user: 'this device', created: null } }, 'no created: null, as the server keeps it');
  assert.deepEqual(R.sentFor({ user: 'ann', created: 7 }, body).as, { user: 'ann', created: null }, 'an odd created');
  for (const odd of [null, undefined, 'ann', {}, { user: 7 }]) assert.deepEqual(R.sentFor(odd, body), body, JSON.stringify(odd));
});

// Bug it catches: the setup's QR asked with no user named, so a member's wizard whose setup answer came after an admin
// logged in in another tab got the admin's pending secret as a QR (the server refuses a QR for another user).
test('qrSrc: the QR address names the shown user and created, as the server reads them', () => {
  const q = (src) => { assert.match(src, /^me\/qr\?/); return Object.fromEntries(new URLSearchParams(src.slice('me/qr?'.length))); };
  assert.deepEqual(q(R.qrSrc({ user: 'ann b&c', role: 'member', created: '2026-11-01T10:00:00+00:00' }, 5)),
    { user: 'ann b&c', created: '2026-11-01T10:00:00+00:00', t: '5' }, 'a name and created that need escaping');
  assert.deepEqual(q(R.qrSrc({ user: 'this device', role: 'admin', local: true }, 6)), { user: 'this device', t: '6' }, 'no created: none sent');
  for (const odd of [null, undefined, {}, { user: 7 }]) assert.deepEqual(q(R.qrSrc(odd, 7)), { t: '7' }, `${JSON.stringify(odd)}: no user, which the server refuses`);
});

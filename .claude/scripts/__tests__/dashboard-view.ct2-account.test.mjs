// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Account & Security dialog (parts/ct-account.js, index.html #account) on its page, in jsdom: the
// last-admin guard, the second click of Reset password and of a user's device Revoke, the views of a member and of
// "this device", the authenticator setup kept over a read of the account, the No login on this device switch that
// snaps back, the user name check and Log out; the setup link's Copy and Dismiss, field names, local times in the
// Preferences' Time and Date, one line per trusted device, and the second click of each user action. Its rules with
// no page: dashboard-logic.ct2-account.test.mjs. Shared
// setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { isDeepStrictEqual } from 'node:util';
import { deliver, full, cases, STORE, T0 } from './dashboard-view.helpers.mjs';
import { v2, $ } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const json = (d, status = 200) => ({ ok: status < 400, status, headers: { get: () => 'application/json' }, json: () => Promise.resolve(d), text: () => Promise.resolve(JSON.stringify(d)) });
// The page's reads and writes are promises: each turn lets them all settle.
const turn = async () => { await new Promise((ok) => setImmediate(ok)); await new Promise((ok) => setImmediate(ok)); };
const ME = { user: 'max', role: 'admin', created: '2026-11-01T10:00:00Z', lastLogin: '2026-11-09T16:00:00Z', mfa: false, password: true, devices: [] };
const user = (name, role, more = {}) => ({ user: name, role, created: '2026-11-01T10:00:00Z', lastLogin: null, mfa: false, password: true, devices: [], ...more });

// index.html with the dialog opened from the strip's Account button. GET me and GET users answer w.me and w.users (the
// test changes them for the next read; w.reads lists the reads); each POST to me, users or logout is kept in w.sent
// and answered by w.answer(url, body), {done: action} by default. A write to me or users names the user the page shows
// (as, kept in w.as): it is kept with no as only when as is the user and created of the last GET me answered, so each
// body check also fails on a write that names no user or another one. o: more of boot()'s options (store: what an
// earlier visit left in localStorage).
async function page(me, users = null, o = {}) {
  const w = v2({ tab: 'overview', ...o });
  deliver(w, full());
  Object.assign(w, { me, users, reads: [], sent: [], as: [], shown: {}, answer: (url, b) => json({ done: b.action }) });
  const base = w.fetch;
  w.fetch = (url, opt) => {
    if (opt && opt.method === 'POST' && ['me', 'users', 'logout'].includes(url)) {
      const { as, ...b } = JSON.parse(opt.body);
      const named = url === 'logout' ? as === undefined : isDeepStrictEqual(as, { user: w.shown.user, created: w.shown.created ?? null });
      w.sent.push([url, named ? b : { ...b, as: as === undefined ? 'no as' : as }]); w.as.push(as);
      return Promise.resolve(w.answer(url, b));
    }
    if (url === 'me') w.shown = w.me;
    if (url === 'me' || url === 'users') { w.reads.push(url); return Promise.resolve(json(url === 'me' ? w.me : w.users)); }
    return base(url, opt);
  };
  $(w, '#btn-account').click();
  await turn();
  return w;
}
const tabs = (w) => Array.from(w.document.querySelectorAll('#account-body [role="tab"]'), (b) => b.textContent);
const go = async (w, id) => { $(w, `#acc-tab-${id}`).click(); await turn(); };
const card = (w, name) => $(w, `#account-body [data-user="${name}"]`);
const labels = (el) => Array.from(el.querySelectorAll('button'), (b) => b.textContent);
const named = (el, text) => Array.from(el.querySelectorAll('button')).find((b) => b.textContent === text);
// The next GET of path waits: it is asked of the server (w.me or w.users read) only when the returned function runs.
function hold(w, path) {
  const f = w.fetch;
  let go = null;
  w.fetch = (url, opt) => {
    if (url !== path || opt) return f(url, opt);
    w.fetch = f;
    return new Promise((ok) => { go = () => ok(f(url)); });
  };
  return () => go();
}

// Bugs it catches: the last admin offered Make member or Remove (either leaves the Board with no admin), a guard that
// counts admins as "1 or fewer" of the whole list rather than the admins, and your own row's Make member and Remove
// that act (either shuts you out).
test('Users: the last admin has no Make member and no Remove; your own row has them off; another user has both', async () => {
  const w = await page(ME, { me: 'max', users: [user('max', 'admin'), user('ann', 'member')], noLoginHere: true });
  assert.deepEqual(tabs(w), ['Your account', 'Users (Admin)', 'No login on this device'], 'an admin\'s own account leads');
  await go(w, 'users');
  assert.deepEqual(labels(card(w, 'max')), ['Reset password'], 'the one admin: neither Make member nor Remove');
  assert.match(card(w, 'max').textContent, /Last admin account: Make member and Remove are not offered/);
  assert.deepEqual(labels(card(w, 'ann')), ['Make admin', 'Reset password', 'Remove']);
  assert.ok(!labels(card(w, 'ann')).some((t) => /Make|Remove/.test(t) && named(card(w, 'ann'), t).disabled), 'and they act');
  // A second admin: max is no longer the last, but is the user logged in, so both are drawn and off.
  w.users = { me: 'max', users: [user('max', 'admin'), user('bo', 'admin')], noLoginHere: true };
  named(card(w, 'ann'), 'Reset password').click(); named(card(w, 'ann'), 'Click again: reset the password of ann; their sessions end').click();
  await turn();
  assert.deepEqual(labels(card(w, 'max')), ['Make member', 'Reset password', 'Remove']);
  assert.deepEqual(['Make member', 'Remove'].map((t) => named(card(w, 'max'), t).disabled), [true, true], 'off on your own row');
  assert.deepEqual(['Make member', 'Remove'].map((t) => named(card(w, 'bo'), t).disabled), [false, false]);
  assert.ok(card(w, 'max').textContent.includes('you') && !card(w, 'bo').textContent.includes('you'), 'only your row has the you chip');
});

// Bugs it catches: a Reset password or a device's Revoke that acts on one slip of the mouse (it ends the user's
// sessions or device, and cannot be undone); a reset whose setup link (its only copy) is not shown under its user; a
// device line that drops its hex id or This device (the server marks it only on the signed-in user's own device), and
// a user waiting for the link with no chip that says so. The notice under Add user: a reset's new link drawn only in
// the user's row, which can be below the fold. A used link: a link still offered (under Add user or the user's row)
// after its user set a password with it, which /setup then refuses.
test('Users: Reset password and a device Revoke act on a second click; the link, hex id, This device and Waiting show', async () => {
  const dev = { id: 'ab12cd34', label: 'Chrome on Mac', created: '2026-11-02T10:00:00Z', used: null, current: false };
  const mine = { id: 'ff00ee11', label: 'device', created: '2026-11-02T10:00:00Z', used: null, current: true };
  const list = { me: 'max', users: [user('max', 'admin', { devices: [mine] }), user('ann', 'member', { password: false, devices: [dev] })], noLoginHere: true };
  const w = await page(ME, list);
  await go(w, 'users');
  const ann = card(w, 'ann');
  assert.match(ann.textContent, /Waiting for its setup link/);
  assert.match(card(w, 'max').querySelector('.acc-dev').textContent, /^deviceff00ee11This deviceRevoke$/, 'your device: its name, its hex id, This device, Revoke');
  assert.match(ann.querySelector('.acc-dev').textContent, /^Chrome on Macab12cd34Revoke$/, 'another user\'s device: no This device');
  const reset = named(ann, 'Reset password');
  reset.click();
  assert.deepEqual(w.sent, [], 'the first click sends nothing');
  assert.equal(reset.textContent, 'Click again: reset the password of ann; their sessions end');
  w.answer = () => json({ link: '/setup#tok1', expires: 1001 });
  w.users = { ...list, users: [list.users[0], { ...list.users[1], setupExpires: 1001 }] };
  reset.click();
  await turn();
  assert.deepEqual(w.sent, [['users', { action: 'reset', user: 'ann' }]]);
  assert.match(card(w, 'ann').querySelector('.acc-link').textContent, /^24h setup link: https:\/\/dash\.test\/setup#tok1/, 'the link, under ann');
  assert.match($(w, '#account-body .acc-fresh').textContent, /^24-hour one-time setup link for annhttps:\/\/dash\.test\/setup#tok1CopyDismiss$/, 'and under Add user');
  w.sent = []; w.answer = (url, b) => json({ done: b.action });
  const revoke = card(w, 'ann').querySelector('.acc-dev button');
  assert.equal(revoke.getAttribute('aria-label'), 'Revoke the device Chrome on Mac (ab12cd34) of ann');
  revoke.click();
  assert.deepEqual(w.sent, [], 'the first click of Revoke sends nothing');
  // ann has set her password with the link since: the read after the revoke says so.
  w.users = { ...list, users: [list.users[0], user('ann', 'member')] };
  revoke.click();
  await turn();
  assert.deepEqual(w.sent, [['users', { action: 'revoke', user: 'ann', device: 'ab12cd34' }]]);
  assert.deepEqual([card(w, 'ann').querySelector('.acc-link'), $(w, '#account-body .acc-fresh')], [null, null], 'the used link is offered no more');
});

// Bug it catches: a used setup link offered again when, with no read of /users between, its user set a password with
// it and another admin reset that password: the user waits for a link again, so "no password" cannot tell this link
// from the new one, and /setup refuses this one.
test('Users: a link set and reset again unseen is offered no more: the server lists another live link', async () => {
  const list = { me: 'max', users: [user('max', 'admin'), user('ann', 'member', { password: false, setupExpires: 1001 })], noLoginHere: true };
  const w = await page(ME, list);
  await go(w, 'users');
  w.answer = () => json({ link: '/setup#tok1', expires: 1001 });
  named(card(w, 'ann'), 'Reset password').click(); named(card(w, 'ann'), 'Click again: reset the password of ann; their sessions end').click();
  await turn();
  assert.ok(card(w, 'ann').querySelector('.acc-link'), 'the link, while it is the live one');
  w.users = { ...list, users: [list.users[0], user('ann', 'member', { password: false, setupExpires: 2002 })] };
  await w.CT_ACCOUNT.open();
  await go(w, 'users');
  assert.match(card(w, 'ann').textContent, /Waiting for its setup link/);
  assert.deepEqual([card(w, 'ann').querySelector('.acc-link'), $(w, '#account-body .acc-fresh')], [null, null], 'neither under ann nor under Add user');
});

// Bugs it catches: a read of the account that gives another user (a log out and a login as them in another tab) and
// still shows the last user's recovery codes or the setup links that user was given, and a dialog that draws the last
// user's recovery codes when it opens, before /me says who is logged in now, or when a read of max's account started
// before the dialog was closed answers after ann has opened it.
test('a read that gives another user drops the setup under way and the setup links', async () => {
  const list = { me: 'max', users: [user('max', 'admin'), user('ann', 'member', { password: false, setupExpires: 1002 })], noLoginHere: true };
  const w = await page(ME, list);
  w.answer = (url, b) => json(b.action === 'mfa-setup' ? { secret: 'JBSWY3DPEHPK3PXP' } : b.action === 'mfa-on' ? { recovery: ['1111-2222-3333-4444'] } : { link: '/setup#tok2', expires: 1002 });
  w.me = { ...ME, mfa: true };
  named($(w, '#account-body'), 'Set up authenticator').click();
  await turn();
  $(w, '#acc-mfa-code').value = '123456';
  $(w, '#acc-mfa-code').form.dispatchEvent(new w.Event('submit', { cancelable: true }));
  await turn();
  assert.ok($(w, '#account-body .acc-codes'), 'max\'s recovery codes');
  await go(w, 'users');
  named(card(w, 'ann'), 'Reset password').click(); named(card(w, 'ann'), 'Click again: reset the password of ann; their sessions end').click();
  await turn();
  assert.ok(card(w, 'ann').querySelector('.acc-link'), 'the link max was given');
  // max's dialog opens again and its /users answer is late; max logs out, ann logs in and opens the dialog, and max's
  // late answer comes before ann's /me.
  const late = hold(w, 'users');
  w.CT_ACCOUNT.open();
  await turn();
  w.me = { ...ME, user: 'ann', role: 'member' };
  const annMe = hold(w, 'me');
  const opening = w.CT_ACCOUNT.open();
  assert.match($(w, '#account-body').textContent, /^Reading the account…$/, 'nothing of max\'s account before /me answers');
  late();
  await turn();
  assert.match($(w, '#account-body').textContent, /^Reading the account…$/, 'max\'s late read does not draw his account for ann');
  annMe();
  await opening;
  assert.equal($(w, '#account-body .acc-codes'), null, 'ann is not shown max\'s recovery codes');
  w.me = ME;
  await w.CT_ACCOUNT.open();
  await go(w, 'users');
  assert.deepEqual([$(w, '#account-body .acc-wiz'), card(w, 'ann').querySelector('.acc-link')], [null, null], 'dropped, not hidden');
});

// Bugs it catches: a write's answer that comes after another user has logged in and opened Account, after their /me
// read: max's Verify & enable answer that draws his recovery codes for ann, his Set up authenticator answer that draws
// his secret for ann, and his Reset password answer whose setup link is kept and offered to bo, another admin.
test('a late answer to the last user\'s write shows the next user none of it', async () => {
  const list = { me: 'max', users: [user('max', 'admin'), user('ann', 'member', { password: false, setupExpires: 1002 })], noLoginHere: true };
  const w = await page(ME, list);
  const ann = { ...ME, user: 'ann', role: 'member' }, body = () => $(w, '#account-body');
  let release = null;
  const late = (d) => new Promise((ok) => { release = () => ok(json(d)); });
  w.answer = () => json({ secret: 'JBSWY3DPEHPK3PXP' });
  named(body(), 'Set up authenticator').click();
  await turn();
  w.answer = () => late({ recovery: ['1111-2222-3333-4444'] });
  $(w, '#acc-mfa-code').value = '123456';
  $(w, '#acc-mfa-code').form.dispatchEvent(new w.Event('submit', { cancelable: true }));
  await turn();
  w.me = ann;
  await w.CT_ACCOUNT.open();
  release();
  await turn();
  assert.equal(body().querySelector('.acc-wiz'), null, 'max\'s recovery codes are not drawn for ann');
  assert.doesNotMatch(body().textContent, /1111-2222/);
  w.me = ME;
  await w.CT_ACCOUNT.open();
  w.answer = () => late({ secret: 'JBSWY3DPEHPK3PXP' });
  named(body(), 'Set up authenticator').click();
  w.me = ann;
  await w.CT_ACCOUNT.open();
  release();
  await turn();
  assert.equal(body().querySelector('.acc-wiz'), null, 'max\'s secret is not drawn for ann');
  assert.doesNotMatch(body().textContent, /JBSW/);
  w.me = ME;
  await w.CT_ACCOUNT.open();
  await go(w, 'users');
  w.answer = () => late({ link: '/setup#tok9', expires: 1002 });
  named(card(w, 'ann'), 'Reset password').click(); named(card(w, 'ann'), 'Click again: reset the password of ann; their sessions end').click();
  w.me = { ...ME, user: 'bo' };
  w.users = { ...list, me: 'bo', users: [...list.users, user('bo', 'admin')] };
  await w.CT_ACCOUNT.open();
  release();
  await turn();
  await go(w, 'users');
  assert.deepEqual([card(w, 'ann').querySelector('.acc-link'), body().querySelector('.acc-fresh')], [null, null], 'max\'s setup link is not offered to bo');
});

// Bug it catches: Account that tells users apart by name alone. An admin's recovery codes are left in the dialog; the
// account is removed and a new member account is made with the same name. The new user (another created) opens Account
// in the same tab and must not see the codes.
test('a new account with the last user\'s name drops the setup under way', async () => {
  const w = await page(ME, { me: 'max', users: [user('max', 'admin')], noLoginHere: true });
  w.answer = (url, b) => json(b.action === 'mfa-setup' ? { secret: 'JBSWY3DPEHPK3PXP' } : { recovery: ['1111-2222-3333-4444'] });
  named($(w, '#account-body'), 'Set up authenticator').click();
  await turn();
  $(w, '#acc-mfa-code').value = '123456';
  $(w, '#acc-mfa-code').form.dispatchEvent(new w.Event('submit', { cancelable: true }));
  await turn();
  assert.ok($(w, '#account-body .acc-codes'), 'max\'s recovery codes');
  w.me = { ...ME, role: 'member', created: '2026-12-01T09:00:00Z' };
  await w.CT_ACCOUNT.open();
  assert.match($(w, '#account-body .acc-facts').textContent, /RoleMember/, 'the new max\'s account is drawn');
  assert.equal($(w, '#account-body .acc-wiz'), null, 'the removed admin\'s recovery codes are not');
});

// Bug it catches: a member shown the Users or No login on this device tab (or the Board asking /users, which the
// server refuses a member) because the dialog drew the admin's tabs before or without reading the role.
test('a member: Your account alone, no read of /users', async () => {
  const w = await page({ ...ME, user: 'ann', role: 'member' });
  assert.deepEqual(tabs(w), ['Your account']);
  assert.deepEqual(w.reads, ['me'], '/users is never asked');
  assert.match($(w, '#account-body .acc-facts').textContent, /^Userann.*RoleMember/);
  assert.equal($(w, '#account-body [data-user]'), null);
});

// Bug it catches: a tab still showing a member's Account after an admin logged in in another tab sent Set up
// authenticator with the admin's cookie and no user named, so the server answered the admin's new secret and the
// dialog drew it for the member, with no late answer and no reopen. The stub server acts as the real one: a write
// naming another user than its login (max) is refused, one naming no user acts for the login.
test('a member\'s tab sends Set up authenticator for the member: with an admin\'s cookie it is refused, no secret shows', async () => {
  const w = await page({ ...ME, user: 'ann', role: 'member' });
  w.answer = () => (w.as.at(-1) && w.as.at(-1).user !== 'max'
    ? { ok: false, status: 409, headers: { get: () => 'text/plain' }, text: () => Promise.resolve('another user is logged in now: open Account again') }
    : json({ secret: 'JBSWY3DPEHPK3PXP' }));
  named($(w, '#account-body'), 'Set up authenticator').click();
  await turn();
  assert.deepEqual(w.sent, [['me', { action: 'mfa-setup' }]]);
  assert.deepEqual(w.as, [{ user: 'ann', created: ME.created }], 'the write names the member shown');
  assert.equal($(w, '#account-body .acc-wiz'), null, 'the admin\'s secret is not drawn');
  assert.doesNotMatch($(w, '#account-body').textContent, /JBSW/);
  assert.match($(w, '#toast-stack').textContent, /Authenticator codes not set up: another user is logged in now/, 'a silent refusal: the member is not told why');
});

// Bug it catches: "this device" (no login, on the machine the Board runs on) shown a password form and devices it does
// not have, or its own account first when it has nothing to manage there.
test('this device: Users leads, and Your account shows its name alone with no password form', async () => {
  const w = await page({ user: 'this device', role: 'admin', local: true }, { me: 'this device', users: [user('max', 'admin')], noLoginHere: true });
  assert.deepEqual(tabs(w), ['Users', 'No login on this device', 'Your account']);
  assert.equal($(w, '#acc-tab-users').getAttribute('aria-selected'), 'true', 'Users is open first');
  assert.ok(card(w, 'max'), 'the users are drawn');
  await go(w, 'me');
  const body = $(w, '#account-body');
  assert.match(body.textContent, /this device.*Admin.*Opened on the machine the Board runs on: no login is needed here\./);
  assert.equal(body.querySelector('input[type="password"]'), null);
  assert.equal(named(body, 'Log out'), undefined);
});

// Bug it catches: the setup's QR asked with no user named, so the server drew the pending secret of whoever's cookie
// the browser sends now (an admin who logged in in another tab) in the member's wizard.
test('the setup\'s QR names the user shown', async () => {
  const w = await page(ME, { me: 'max', users: [user('max', 'admin')], noLoginHere: true });
  w.answer = () => json({ secret: 'JBSWY3DPEHPK3PXP' });
  named($(w, '#account-body'), 'Set up authenticator').click();
  await turn();
  const q = new URLSearchParams($(w, '#account-body img.mfa-qr').getAttribute('src').replace(/^me\/qr\?/, ''));
  assert.deepEqual([q.get('user'), q.get('created')], ['max', ME.created]);
});

// Bugs it catches: a read of the account (here the one after a device is revoked) that draws the dialog again from
// /me and drops the authenticator setup under way: its secret and the code typed are lost, or the recovery codes,
// which are shown this once, go before Done.
test('the authenticator setup under way stays as it is over each read of the account', async () => {
  const w = await page({ ...ME, devices: [{ id: 'ff01', label: 'device', created: null, used: null }] }, { me: 'max', users: [user('max', 'admin')], noLoginHere: true });
  w.answer = (url, b) => json(b.action === 'mfa-setup' ? { secret: 'JBSWY3DPEHPK3PXP' } : { done: b.action });
  named($(w, '#account-body'), 'Set up authenticator').click();
  await turn();
  const code = $(w, '#acc-mfa-code');
  code.value = '12';
  named($(w, '#account-body'), 'Revoke').click();
  await turn();
  assert.deepEqual(w.sent.at(-1), ['me', { action: 'revoke', device: 'ff01' }]);
  assert.equal(w.reads.filter((r) => r === 'me').length, 2, 'the account was read again');
  assert.equal($(w, '#acc-mfa-code'), code, 'the same code field, drawn again in place');
  assert.equal(code.value, '12', 'with what was typed');
  assert.match($(w, '.acc-wiz').textContent, /JBSW Y3DP EHPK 3PXP/);
  const recovery = Array.from({ length: 10 }, (_, i) => `AAAA-000${i}`);
  w.answer = (url, b) => json(b.action === 'mfa-on' ? { recovery } : { done: b.action });
  w.me = { ...ME, mfa: true, devices: [] };
  code.value = '123456';
  code.form.dispatchEvent(new w.Event('submit', { cancelable: true }));
  await turn();
  assert.deepEqual(w.sent.at(-1), ['me', { action: 'mfa-on', code: '123456' }]);
  assert.deepEqual(Array.from(w.document.querySelectorAll('.acc-codes li'), (li) => li.textContent), recovery, 'the codes, after the read that says MFA is on');
  assert.match($(w, '#account-body .acc-facts').textContent, /MFAAuthenticator on/);
  $(w, '#acc-mfa-done').click();
  assert.equal($(w, '.acc-wiz'), null, 'Done ends it');
});

// Bugs it catches: no Re-enroll authenticator while the codes are on (the mockup's action, so a lost phone needs a
// turn off and a new setup by hand), one that acts on one click, and one that turns the codes off before the new
// setup is verified, so its Cancel leaves the account with no codes (the old authenticator and recovery codes stop).
// Also the password notes promising a new login where a trusted device stays logged in.
test('Your account: Re-enroll authenticator starts a new setup on a second click, and its Cancel leaves the codes on', async () => {
  const w = await page({ ...ME, mfa: true }, { me: 'max', users: [user('max', 'admin')], noLoginHere: true });
  assert.match($(w, '#account-body .acc-notes').textContent, /A new password ends your sessions\. A trusted device stays logged in: revoke it/);
  w.answer = (url, b) => {
    if (b.action === 'mfa-off') w.me = { ...ME, mfa: false };
    return json(b.action === 'mfa-setup' ? { secret: 'JBSWY3DPEHPK3PXP' } : { done: b.action });
  };
  const again = named($(w, '#account-body'), 'Re-enroll authenticator');
  assert.ok(named($(w, '#account-body'), 'Turn off authenticator codes'), 'beside Turn off authenticator codes');
  again.click();
  assert.deepEqual(w.sent, [], 'the first click sends nothing');
  again.click();
  await turn(); await turn();
  assert.deepEqual(w.sent, [['me', { action: 'mfa-setup' }]], 'a new setup alone: the codes in use stay until it is verified');
  assert.match($(w, '#account-body .acc-wiz').textContent, /JBSW Y3DP EHPK 3PXP/);
  named($(w, '#account-body .acc-wiz'), 'Cancel').click();
  await w.CT_ACCOUNT.open();
  assert.deepEqual([w.sent.length, $(w, '#account-body .acc-wiz')], [1, null], 'Cancel sends nothing and ends the setup');
  assert.match($(w, '#account-body .acc-facts').textContent, /MFAAuthenticator on/, 'the codes are still on');
});

// Bugs it catches: one slip of the switch that turns No login on this device off (it can lock the owner out of the
// Board on its own machine), and a first click that leaves the switch drawn off while nothing was sent.
test('No login on this device: the first click snaps the switch back on with a warning; the second sends it', async () => {
  const w = await page(ME, { me: 'max', users: [user('max', 'admin')] });
  await go(w, 'nologin');
  let sw = $(w, '#acc-nologin');
  assert.deepEqual([sw.getAttribute('role'), sw.checked, sw.getAttribute('aria-checked')], ['switch', true, 'true'], 'no value stored reads as on');
  sw.checked = false; sw.dispatchEvent(new w.Event('change'));
  await turn();
  sw = $(w, '#acc-nologin');
  assert.deepEqual(w.sent, [], 'the first click sends nothing');
  assert.deepEqual([sw.checked, sw.getAttribute('aria-checked')], [true, 'true'], 'snapped back on');
  // The server asks a code only of a user with codes on: a warning that every login needs one is wrong.
  assert.match($(w, '#account-body [role="alert"]').textContent, /^Lockout warning: the switch snapped back ON\. .*a password too, and an authenticator code from a user with codes on\./);
  w.users = { me: 'max', users: [user('max', 'admin')], noLoginHere: false };
  sw.checked = false; sw.dispatchEvent(new w.Event('change'));
  await turn();
  assert.deepEqual(w.sent, [['users', { action: 'no-login-here', on: false }]]);
  assert.deepEqual([$(w, '#acc-nologin').checked, $(w, '#account-body [role="alert"]')], [false, null], 'drawn again from the server: off');
});

// Bugs it catches: Add user sending a name the server's user rule refuses (a space, a 41st character), so the admin
// reads a server error, or a name the rule takes refused here; and a new user's setup link (its only copy) not shown
// under Add user, where the admin just pressed, but only in the user's row, which can be below the fold.
test('Add user: a name of 1 to 40 letters, digits, ., _ or - is sent, and its setup link shows under Add user', async () => {
  const w = await page(ME, { me: 'max', users: [user('max', 'admin')], noLoginHere: true });
  await go(w, 'users');
  const name = $(w, '#acc-new-user');
  assert.equal(name.maxLength, 40);
  const add = async (v) => { $(w, '#acc-new-user').value = v; $(w, '#account-body .acc-add').dispatchEvent(new w.Event('submit', { cancelable: true })); await turn(); };
  await add('ann smith');
  await add('a'.repeat(41));
  assert.deepEqual(w.sent, [], 'neither is sent');
  assert.match($(w, '#toast-stack').textContent, /A user name has 1 to 40 characters/);
  w.answer = () => json({ link: '/setup#tok3', expires: 1003 });
  w.users = { me: 'max', users: [user('max', 'admin'), user('ann.b_c-1', 'member', { password: false, setupExpires: 1003 })], noLoginHere: true };
  await add('ann.b_c-1');
  assert.deepEqual(w.sent, [['users', { action: 'add', user: 'ann.b_c-1', role: 'member' }]]);
  assert.match($(w, '#account-body .acc-fresh').textContent, /^24-hour one-time setup link for ann\.b_c-1https:\/\/dash\.test\/setup#tok3CopyDismiss$/);
});

// Bug it catches: Log out that only leaves the page, so the browser's login stays good on the server.
test('Log out ends the login on the server, then opens the login page', async () => {
  const w = await page(ME, { me: 'max', users: [user('max', 'admin')], noLoginHere: true });
  w.answer = () => ({ ok: true, status: 200, headers: { get: () => 'text/plain; charset=utf-8' }, text: () => Promise.resolve('ok') });
  named($(w, '#account-body'), 'Log out').click();
  await turn();
  assert.deepEqual(w.sent, [['logout', {}]]);
  assert.equal(w.navigations, 1, 'the page goes to /login');
});

// Bugs it catches: a refused change that leaves the switch drawn as asked (the page then says a login is asked here
// when it is not), with no word of the refusal; a turn on that waits for a second click; and a switch with no name.
test('No login on this device: turning it on takes one click, and a refused change puts the switch back with the refusal', async () => {
  const w = await page(ME, { me: 'max', users: [user('max', 'admin')], noLoginHere: false });
  await go(w, 'nologin');
  const sw = $(w, '#acc-nologin');
  assert.equal(w.document.querySelector(`label[for="acc-nologin"]`).textContent, 'No login on this device', 'the switch is named');
  assert.equal(sw.checked, false);
  w.answer = () => ({ ok: false, status: 403, headers: { get: () => 'text/plain' }, text: () => Promise.resolve('only an admin manages users') });
  sw.checked = true; sw.dispatchEvent(new w.Event('change'));
  await turn();
  assert.deepEqual(w.sent, [['users', { action: 'no-login-here', on: true }]], 'one click sends it');
  assert.equal($(w, '#acc-nologin').checked, false, 'a refused change is undone on the page');
  assert.match($(w, '#toast-stack').textContent, /Not done: only an admin manages users/);
});

// Bug it catches: "this device" that turned No login on this device off stayed on the page, whose next read the
// server refuses: the page goes to the login.
test('this device: No login on this device turned off sends the page to the login', async () => {
  const w = await page({ user: 'this device', role: 'admin', local: true }, { me: 'this device', users: [user('max', 'admin')], noLoginHere: true });
  await go(w, 'nologin');
  const base = w.fetch;
  w.fetch = (url, opt) => (url === 'me' && !opt ? Promise.resolve({ ok: false, status: 401, text: () => Promise.resolve('log in') }) : base(url, opt));
  for (let i = 0; i < 2; i += 1) { const sw = $(w, '#acc-nologin'); sw.checked = false; sw.dispatchEvent(new w.Event('change')); await turn(); }
  assert.deepEqual(w.sent, [['users', { action: 'no-login-here', on: false }]]);
  assert.equal(w.navigations, 1, 'sent to the login');
});

// Bugs it catches: a setup link (its only copy) with no Copy, one that copies another text, or one that does not say it
// copied; the link in the add's notification, gone at the next message; a link that another account write, or the read
// after it, clears; and a Dismiss that does not take it away, or that a later write brings back.
test('Users: a setup link under its user has Copy, stays over another write, and Dismiss takes it away for good', async () => {
  const list = { me: 'max', users: [user('max', 'admin')], noLoginHere: true };
  const w = await page(ME, list);
  await go(w, 'users');
  const copied = [];
  Object.defineProperty(w.navigator, 'clipboard', { configurable: true, value: { writeText: (t) => { copied.push(t); return Promise.resolve(); } } });
  w.answer = () => json({ link: '/setup#tok-ana', expires: 1001 });
  w.users = { ...list, users: [user('ana', 'member', { password: false, setupExpires: 1001 }), user('max', 'admin')] };
  $(w, '#acc-new-user').value = 'ana';
  $(w, '#account-body .acc-add').dispatchEvent(new w.Event('submit', { cancelable: true }));
  await turn();
  const box = () => card(w, 'ana').querySelector('.acc-link');
  assert.equal(box().querySelector('.setup-link-url').textContent, 'https://dash.test/setup#tok-ana');
  const told = $(w, '#toast-stack').textContent;
  assert.match(told, /The setup link for ana is under Add user and under their name/, 'the add is confirmed');
  assert.doesNotMatch(told, /setup#|tok-ana/, 'the notification does not carry the link');
  const copy = named(box(), 'Copy');
  copy.click();
  await turn();
  assert.deepEqual(copied, ['https://dash.test/setup#tok-ana'], 'Copy puts the link on the clipboard');
  assert.equal(copy.textContent, 'Copied', 'Copy says it is done');
  // Another account write (No login on this device turned on again) and the read of the users that follows it.
  const other = async () => {
    await go(w, 'nologin'); const sw = $(w, '#acc-nologin'), [sent, reads] = [w.sent.length, w.reads.length]; sw.checked = true; sw.dispatchEvent(new w.Event('change')); await turn();
    assert.deepEqual([w.sent.slice(sent), w.reads.length > reads], [[['users', { action: 'no-login-here', on: true }]], true], 'this write sent, and a read after it');
    await go(w, 'users');
  };
  await other();
  assert.ok(box(), 'kept over another write and its read');
  named(box(), 'Dismiss').click();
  assert.equal(box(), null, 'Dismiss takes it away');
  await other();
  assert.equal(box(), null, 'and another write does not bring it back');
});

// The links are kept by user name, and a name the server allows can be an Object.prototype name. Bugs: `__proto__`'s
// link went to the prototype setter and its box read "[object Object]"; `constructor` got a box with no link given.
test('Users: a user named __proto__ gets its own setup link, and constructor gets no box', async () => {
  const ctor = user('constructor', 'member', { password: false, setupExpires: 5 });
  const list = { me: 'max', users: [user('max', 'admin'), ctor], noLoginHere: true };
  const w = await page(ME, list);
  await go(w, 'users');
  assert.equal(card(w, 'constructor').querySelector('.acc-link'), null, 'no link was given to constructor');
  w.answer = () => json({ link: '/setup#tok-proto', expires: 1004 });
  w.users = { ...list, users: [...list.users, user('__proto__', 'member', { password: false, setupExpires: 1004 })] };
  $(w, '#acc-new-user').value = '__proto__';
  $(w, '#account-body .acc-add').dispatchEvent(new w.Event('submit', { cancelable: true }));
  await turn();
  const box = card(w, '__proto__').querySelector('.acc-link');
  assert.ok(box, 'the box is under __proto__');
  assert.equal(box.querySelector('.setup-link-url').textContent, 'https://dash.test/setup#tok-proto');
  assert.equal(card(w, 'constructor').querySelector('.acc-link'), null, 'still none for constructor');
});

// Bug it catches: a password or add-user field named only by its hint text, which a phone user loses on the first key.
test('Account: each field of Your account and Add user has its name shown beside it', async () => {
  const w = await page(ME, { me: 'max', users: [user('max', 'admin')], noLoginHere: true });
  const names = () => Array.from(w.document.querySelectorAll('#account-body input:not([role="switch"]), #account-body select'),
    (f) => [f.id || f.tagName, f.closest('label.field-label')?.firstChild.textContent]);
  assert.deepEqual(names(), [['acc-pw-cur', 'Current password'], ['acc-pw-new', 'New password (min 8 chars)'], ['acc-pw-cfm', 'Confirm new password']]);
  await go(w, 'users');
  assert.deepEqual(names(), [['acc-new-user', 'Username'], ['SELECT', 'Role']]);
});

// Times are local, as on the rest of the Board: no "UTC", the time of day in the Preferences' Time and the date, when
// it is not today, in their Date. Bug it catches: a UTC stamp, or a time in the browser's style whatever the owner chose.
const today = new Date(T0); today.setHours(9, 5, 0, 0);
const older = new Date(today.getFullYear(), today.getMonth(), today.getDate() - 40, 14, 49);
const timed = { ...ME, created: older.toISOString(), lastLogin: today.toISOString() };
const p2 = (n) => String(n).padStart(2, '0');
const [mm, dd, yyyy] = [p2(older.getMonth() + 1), p2(older.getDate()), older.getFullYear()];
const facts = (w) => Object.fromEntries(Array.from(w.document.querySelectorAll('#account-body .acc-facts dt'), (dt) => [dt.textContent, dt.nextElementSibling.textContent]));
test('Your account: times in local time, with the date when not today, in the default 12-hour Time and mm/dd/yyyy Date', async () => {
  const w = await page(timed, { me: 'max', users: [timed], noLoginHere: true });
  assert.doesNotMatch(w.document.getElementById('account-body').textContent, /UTC|T\d\d:\d\d/);
  assert.deepEqual([facts(w).Created, facts(w)['Last login']], [`${mm}/${dd}/${yyyy}, 2:49 PM`, '9:05 AM']);
});

test('Your account: times and dates follow the Preferences\' 24-hour Time and dd/mm/yyyy Date', async () => {
  const w = await page(timed, { me: 'max', users: [timed], noLoginHere: true }, { store: { [STORE]: JSON.stringify({ time: '24-hour', date: 'dd/mm/yyyy' }) } });
  assert.deepEqual([facts(w).Created, facts(w)['Last login']], [`${dd}/${mm}/${yyyy}, 14:49`, '09:05']);
});

// Bug it catches: trusted devices in one sentence with one Revoke for all of them, or no time of when each was used.
test('Your account: one line per trusted device, with when it was trusted and last used, and its own Revoke', async () => {
  const at = (h) => { const d = new Date(T0); d.setHours(h, 0, 0, 0); return d.toISOString(); };
  const devs = [{ id: 'd1', label: 'Safari on iPhone', created: at(8), used: at(10) }, { id: 'd2', label: 'Chrome on Mac', created: at(9), used: null }];
  const w = await page({ ...ME, devices: devs }, { me: 'max', users: [user('max', 'admin', { devices: devs })], noLoginHere: true });
  const lines = Array.from(w.document.querySelectorAll('#account-body .acc-dev-row'));
  assert.deepEqual(lines.map((l) => [l.querySelector('.acc-dev-name').textContent, l.querySelector('.acc-when').textContent, labels(l)]), [
    ['Safari on iPhone', 'trusted 8:00 AM, last used 10:00 AM', ['Revoke']], ['Chrome on Mac', 'trusted 9:00 AM, last used not recorded', ['Revoke']]]);
  named(lines[1], 'Revoke').click();
  await turn();
  assert.deepEqual(w.sent, [['me', { action: 'revoke', device: 'd2' }]], 'that device alone');
  await go(w, 'users');
  assert.ok(labels(card(w, 'max')).includes('Revoke devices (2)'), 'Revoke for all of them stays in Users');
});

// Bugs it catches: devices that read alike (two that login.js named "Chrome on Windows", or a label typed as a copy of
// another device's shown name), so the one in use could not be told apart before a Revoke; and an unnamed device's
// Revoke named "Revoke the device device (<id>)", not by its id alone.
test('Every device reads apart by its id, the one in use is marked, no Revoke says "device device"', async () => {
  const dev = (id, label, current) => ({ id, label, created: null, used: null, current });
  const devs = [dev('a1b2c3', 'device', true), dev('d4e5f6', 'Chrome on Windows', false), dev('g7h8i9', 'Chrome on Windows', false),
    dev('j1k2l3', 'Chrome on Windows (d4e5f6)', false)];
  const w = await page({ ...ME, devices: devs }, { me: 'max', users: [user('max', 'admin', { devices: devs })], noLoginHere: true });
  const own = Array.from(w.document.querySelectorAll('#account-body .acc-dev-row'), (l) => l.querySelector('button').getAttribute('aria-label'));
  const shown = ['a1b2c3', 'Chrome on Windows (d4e5f6)', 'Chrome on Windows (g7h8i9)', 'Chrome on Windows (d4e5f6) (j1k2l3)'];
  assert.deepEqual(own, shown.map((n) => `Revoke the device ${n}`), 'Your account');
  assert.equal(new Set(own).size, devs.length, `no two devices read alike: ${own}`);
  // Bug it catches: rows that look alike on screen (their ids hidden, by `hidden`, aria-hidden or a class such as
  // sr-only) while each Revoke's name differs. jsdom lays nothing out, so each part of a row's title (no chip) must be
  // drawn with exactly the classes that show it: its name, then its id.
  const titles = Array.from(w.document.querySelectorAll('#account-body .acc-dev-row .acc-dev-name'), (n) => Array.from(n.parentNode.children)
    .filter((c) => !c.classList.contains('chip')).map((c) => [c.className, c.hidden || c.hasAttribute('aria-hidden'), c.textContent]));
  const title = (name, id) => [['acc-dev-name', false, name], ['ct-mono ct-muted', false, id]];
  assert.deepEqual(titles, [title('device', 'a1b2c3'), title('Chrome on Windows', 'd4e5f6'), title('Chrome on Windows', 'g7h8i9'), title('Chrome on Windows (d4e5f6)', 'j1k2l3')], 'each row shows its id');
  assert.deepEqual(Array.from(w.document.querySelectorAll('#account-body .acc-dev-row'), (l) => !!l.textContent.includes('This device')), [true, false, false, false]);
  await go(w, 'users');
  const theirs = Array.from(card(w, 'max').querySelectorAll('.acc-dev button'), (b) => b.getAttribute('aria-label'));
  assert.deepEqual(theirs, shown.map((n) => `Revoke the device ${n} of max`), 'the Users panel');
});

// Bug it catches (review of #2640): a device named with a word in backticks showing the backticks in the device lists,
// in the Users panel's Revoke confirmation and in its success message, where the Board shows a code span; and a chip of
// the dialog with no icon, where every chip of the Board carries one.
test('A device name in backticks shows as code in both device lists and in Revoke\'s words, and each chip carries its icon', async () => {
  const mine = { ...ME, devices: [{ id: 'a1b2c3', label: 'Work `laptop`', created: null, used: null, current: true }] };
  const w = await page(mine, { me: 'max', users: [user('max', 'admin', { devices: mine.devices })], noLoginHere: true });
  const asCode = (el, where) => {
    assert.doesNotMatch(el.textContent, /`/, `${where}: no backtick in "${el.textContent}"`);
    assert.deepEqual(Array.from(el.querySelectorAll('code'), (c) => c.textContent), ['laptop'], `${where}: the code span`);
  };
  const chips = () => Array.from(w.document.querySelectorAll('#account-body .chip'));
  asCode($(w, '#account-body .acc-dev-name'), 'Your account');
  assert.ok(chips().length && chips().every((c) => c.querySelector('svg')), 'Your account\'s chips carry their icons');
  await go(w, 'users');
  asCode(card(w, 'max').querySelector('.acc-dev > span'), 'Users');
  assert.ok(chips().length && chips().every((c) => c.querySelector('svg')), 'Users\' chips carry their icons');
  const revoke = card(w, 'max').querySelector('.acc-dev button');
  revoke.click();
  await turn();
  asCode(revoke, 'the confirmation');
  revoke.click();
  await turn();
  assert.deepEqual(w.sent, [['users', { action: 'revoke', user: 'max', device: 'a1b2c3' }]]);
  const told = $(w, '#toast-stack').lastElementChild;
  asCode(told, 'the success message');
  assert.equal(told.textContent, 'The device Work laptop (a1b2c3) of max is revoked.');
});

// Bug (issue 407): a Users action that asked in a browser dialog, which looks like nothing else on the Board and blocks
// the page, or acted on one click. Each acts on a second click whose words say what it ends; the first sends nothing.
test('Users: Remove and the other user actions act on a second click that names the consequence', async () => {
  const kim = user('kim', 'member', { mfa: true, devices: [{ id: 'd1', label: 'phone', created: null }] });
  const w = await page(ME, { me: 'max', users: [user('max', 'admin'), kim], noLoginHere: true });
  w.confirm = () => { throw new Error('no browser dialog'); };
  await go(w, 'users');
  const btn = (label) => card(w, 'kim').querySelector(`button[aria-label="${label}"]`);
  // Each action: the words of its first click, and what its second click sends. Each is sent and checked in turn (a
  // done action reads the users again and draws kim's row anew), so one that stops at its words fails here.
  const acts = [
    ['Make kim admin', 'Click again: make kim admin; their sessions end', { action: 'role', user: 'kim', role: 'admin' }],
    ['Reset the password of kim', 'Click again: reset the password of kim; their sessions end', { action: 'reset', user: 'kim' }],
    ['Turn off the authenticator codes of kim', 'Click again: turn off the authenticator codes of kim', { action: 'mfa-off', user: 'kim' }],
    ['Revoke every device of kim', 'Click again: revoke every trusted device of kim', { action: 'revoke', user: 'kim', device: 'all' }],
    ['Remove kim', 'Click again: remove kim; their sessions and devices end at once', { action: 'remove', user: 'kim' }],
  ];
  for (const [label, ask, body] of acts) {
    const b = btn(label);
    b.click();
    await turn();
    assert.deepEqual(w.sent, [], `${label}: the first click sends nothing`);
    assert.equal(b.textContent, ask, label);
    b.click();
    await turn();
    assert.deepEqual(w.sent, [['users', body]], `${label}: the second click sends it`);
    w.sent.length = 0;
  }
});

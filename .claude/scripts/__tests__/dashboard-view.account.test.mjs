// SPDX-License-Identifier: Apache-2.0
// The account page (account.html, account.js): "No login on this device" in a panel of its own, the account of
// "this device", the setup link's box, visible field names, local times, the guarded controls and one line per
// trusted device. Shared setup: dashboard-view.helpers.mjs.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createRequire } from 'node:module';
import { isDeepStrictEqual } from 'node:util';
import { read } from './dashboard-view.helpers.mjs';

const { JSDOM, VirtualConsole } = createRequire(import.meta.url)('jsdom');
const settle = () => new Promise((r) => setTimeout(r, 0));
const json = (d, status = 200) => Promise.resolve({ ok: status < 400, status, headers: { get: () => 'application/json' }, json: () => Promise.resolve(d) });
const LINE = 'Opening the Board on the machine it runs on needs no login. Other devices on the network always log in.';

// page(me, users, layout, late) -- account.html with app.js (its shared time formatter) and account.js run on it; GET me and
// users answer these, every POST is kept in w.posts and answered by w.answer (200 by default). A write names the user
// the page shows (as, kept in w.as): it is kept with no as only when as is the user and created of the last GET me
// answered, so each body check also fails on a write that names no user or another one. layout: the Board's kept
// layout and settings (Customize) in this browser. w.navigations counts the page leaving (jsdom does not navigate).
// A browser dialog (confirm()) throws: the page has none (issue 407).
async function page(me, users, layout, late) {
  const virtualConsole = new VirtualConsole();
  const dom = new JSDOM(read('account.html'), { url: 'https://localhost:8443/account.html', runScripts: 'outside-only', virtualConsole });
  const w = dom.window;
  if (layout) w.localStorage.setItem('conveyor-board-layout-2',JSON.stringify(layout));
  w.navigations = 0;
  virtualConsole.on('jsdomError', (e) => { if (/navigation/.test(e.message)) w.navigations += 1; else throw e; });
  w.posts = []; w.as = []; w.shown = {};
  w.answer = () => json({ done: 'no-login-here' });
  w.fetch = (url, opt) => {
    if (opt && opt.method === 'POST') {
      const { as, ...b } = JSON.parse(opt.body);
      const named = isDeepStrictEqual(as, { user: w.shown.user, created: w.shown.created ?? null });
      w.posts.push([url, named ? b : { ...b, as: as === undefined ? 'no as' : as }]); w.as.push(as);
      return w.answer();
    }
    if (url !== 'me') return json(users());
    const r = me();
    Promise.resolve(r).then((x) => (x && x.ok && x.json ? x.json() : null)).then((d) => { if (d) w.shown = d; });
    return r;
  };
  w.confirm = () => { throw new Error('no browser dialog'); };
  w.eval(read('app.js'));
  // app.js's parts, as boot.js loads them: account.js draws its text with their shared text parts (DASH_APP.text).
  // late: they load after account.js has its answers, as on a slow network; w.loadParts() loads them and fires load.
  // jsdom fires its own load with no regard to them, where a browser holds it for the scripts boot.js adds: held here.
  const parts = () => w.DASH_APP.parts.forEach((src) => w.eval(read(src)));
  if (late) {
    w.addEventListener('load', (e) => { if (!w.DASH_APP.text) e.stopImmediatePropagation(); });
    w.loadParts = () => { parts(); w.dispatchEvent(new w.Event('load')); };
  } else parts();
  w.eval(read('parts/ct-account.js'));  // account.html loads it before account.js: its rules.unnamed
  w.eval(read('account.js'));
  await settle(); await settle();
  return w;
}
const sw = (w) => w.document.querySelector('#here-body input[role="switch"]');
const flip = async (w, s, on) => { s.checked = on; s.dispatchEvent(new w.Event('change')); await settle(); await settle(); };
const admin = { user: 'max', role: 'admin', created: null, lastLogin: null, mfa: false, password: true, devices: [] };
const buttons = (el) => Array.from(el.querySelectorAll('button'), (b) => b.textContent);
const rowOf = (w, name) => Array.from(w.document.querySelectorAll('#users-body > ul > li')).find((li) => li.querySelector('.title').textContent.startsWith(name));

// The Users panel is hidden as served, and account.js shows it only to an admin: a member never sees it while /me is
// on its way. Bug: a page that drew the panel before /me answered showed every member the users' controls.
test('the Users panel stays hidden until /me answers', async () => {
  const w = await page(() => new Promise(() => {}), () => ({ me: 'max', users: [] }));
  assert.equal(w.document.getElementById('panel-users').hidden, true);
});

// The switch an admin uses to turn it off or on, with its one line, in its own panel (not under Add user, where it read
// as part of adding a user); on when the store has no value for it. Turning it off takes a second click: the first
// says what it means and sends nothing. Bugs: a switch drawn off when nothing is stored, so the page says a login is
// asked here when it is not; a single slip of the switch locking the owner out of the Board on its own machine.
test('"No login on this device": its own panel, on when no value is stored, a second click to turn it off, sends the change', async () => {
  let setting;
  const w = await page(() => json(admin), () => ({ me: 'max', users: [admin], ...(setting === undefined ? {} : { noLoginHere: setting }) }));
  const s = sw(w), d = w.document;
  assert.ok(s, 'the switch is drawn in its own panel');
  assert.equal(d.getElementById('panel-here').hidden, false);
  assert.equal(d.getElementById('panel-here-title').textContent, 'No login on this device');
  assert.equal(d.querySelector('#users-body input[role="switch"]'), null, 'not in the Users panel');
  assert.equal(s.type, 'checkbox');
  // Bug: the panel's body said its heading again, beside the switch. The heading names the switch instead.
  assert.doesNotMatch(d.getElementById('here-body').textContent, /No login on this device/, 'the body does not repeat the heading');
  assert.equal(s.getAttribute('aria-labelledby'), 'panel-here-title');
  assert.ok(s.closest('.row').textContent.includes(LINE), 'its line is under it');
  assert.equal(s.checked, true, 'no value stored reads as on');
  // Issue 407: it cannot be undone from here (this device is then logged out), so it is marked as a final control and
  // acts on a second click whose words name the consequence; no browser dialog.
  assert.equal(s.dataset.guard, 'final');
  const warn = s.closest('.row').querySelector('.warn-note');
  assert.equal(warn.hidden, true, 'no warning before the switch is touched');
  await flip(w, s, false);
  assert.deepEqual(w.posts, [], 'the first click sends nothing');
  assert.equal(s.checked, true, 'and leaves the switch on');
  assert.equal(warn.hidden, false);
  assert.match(warn.textContent, /^You will need your password and code on the machine the Board runs on from now on\./);
  setting = false;
  await flip(w, s, false);
  assert.deepEqual(w.posts, [['users', { action: 'no-login-here', on: false }]], 'the second click sends the change to /users');
  assert.equal(sw(w).checked, false, 'drawn again from the server: off');
  // Turning it on needs no second click. A refused change puts the switch back as it was, with the refusal in the note.
  w.answer = () => Promise.resolve({ ok: false, status: 403, headers: { get: () => 'text/plain' }, text: () => Promise.resolve('only an admin manages users') });
  const off = sw(w);
  await flip(w, off, true);
  assert.deepEqual(w.posts[1], ['users', { action: 'no-login-here', on: true }]);
  assert.equal(off.checked, false, 'a refused change is undone on the page');
  assert.match(w.document.getElementById('note').textContent, /only an admin manages users/);
});

// "this device" has no password, authenticator or devices: its account is its name, the Users panel leads the page, and
// turning the setting off (two clicks, the warning naming this machine) sends it to the login (its next request is a
// 401). Bug: on the Board's own machine the page led with an account that has nothing to manage.
test('Account of this device: the Users panel leads, its name only, and the login once the setting is off', async () => {
  let off = false;
  const local = { user: 'this device', role: 'admin', local: true };
  const w = await page(() => (off ? Promise.resolve({ ok: false, status: 401, text: () => Promise.resolve('log in') }) : json(local)), () => ({ me: 'this device', users: [admin] }));
  const me = w.document.getElementById('me-body');
  assert.deepEqual(Array.from(w.document.querySelectorAll('main > section'), (p) => p.id), ['panel-users', 'panel-here', 'panel-me'], 'Users first');
  assert.equal(me.querySelector('.title').textContent, 'this device');
  assert.equal(me.querySelectorAll('input, button').length, 0, 'no password, authenticator or device controls');
  assert.doesNotMatch(me.textContent, /password|MFA|authenticator|device:/i);
  assert.equal(w.document.getElementById('panel-users').hidden, false, 'an admin: the Users panel is shown');
  off = true;
  const s = sw(w);
  await flip(w, s, false);
  assert.match(s.closest('.row').querySelector('.warn-note').textContent, /on this machine from now on/, 'jsdom is no Mac: "this machine"');
  await flip(w, s, false);
  assert.equal(w.navigations, 1, 'sent to the login');
});

// A member is shown neither the Users panel nor the switch's panel.
test('A member sees neither the Users panel nor "No login on this device"', async () => {
  const w = await page(() => json({ ...admin, user: 'ana', role: 'member' }), () => { throw new Error('a member never asks for /users'); });
  assert.equal(w.document.getElementById('panel-users'), null);
  assert.equal(w.document.getElementById('panel-here'), null);
});

// Bug it catches: the page still shows a member after an admin logged in in another tab; Turn on authenticator codes
// went with the admin's cookie and no user named, so the server started the admin's setup and the page drew the
// admin's secret for the member. The stub server acts as the real one: a write naming another user than its
// login (max) is refused, one naming no user acts for the login.
test('A member\'s page sends Turn on authenticator codes for the member: with an admin\'s cookie it is refused, no secret shows', async () => {
  const w = await page(() => json({ ...admin, user: 'ana', role: 'member', created: '2026-11-01T10:00:00Z' }), () => { throw new Error('a member never asks for /users'); });
  w.answer = () => (w.as.at(-1) && w.as.at(-1).user !== 'max'
    ? Promise.resolve({ ok: false, status: 409, headers: { get: () => 'text/plain' }, text: () => Promise.resolve('another user is logged in now: open Account again') })
    : json({ secret: 'JBSWY3DPEHPK3PXP' }));
  Array.from(w.document.querySelectorAll('button')).find((b) => b.textContent === 'Turn on authenticator codes').click();
  await settle(); await settle();
  assert.deepEqual(w.posts, [['me', { action: 'mfa-setup' }]]);
  assert.deepEqual(w.as, [{ user: 'ana', created: '2026-11-01T10:00:00Z' }], 'the write names the member shown');
  assert.doesNotMatch(w.document.body.textContent, /JBSW/, 'the admin\'s secret is not drawn');
  assert.match(w.document.body.textContent, /Authenticator codes not set up: another user is logged in now/);
});

// Bug it catches: the setup's QR asked with no user named, so the server drew the pending secret of whoever's cookie
// the browser sends now (an admin who logged in in another tab) on the member's page.
test('The setup\'s QR names the user the page shows', async () => {
  const w = await page(() => json({ ...admin, user: 'ana', role: 'member', created: '2026-11-01T10:00:00Z' }), () => { throw new Error('a member never asks for /users'); });
  w.answer = () => json({ secret: 'JBSWY3DPEHPK3PXP' });
  Array.from(w.document.querySelectorAll('button')).find((b) => b.textContent === 'Turn on authenticator codes').click();
  await settle(); await settle();
  const q = new URLSearchParams(w.document.querySelector('img.mfa-qr').getAttribute('src').replace(/^me\/qr\?/, ''));
  assert.deepEqual([q.get('user'), q.get('created')], ['ana', '2026-11-01T10:00:00Z']);
});

// A new user's setup link, and a reset's, is the only copy: it is shown in a box of its own under that user, saying it
// works once for 24 hours, with Copy, and stays through the reload that follows and later ones until Dismiss. Bug: the
// link was a sentence in the one-line note, gone at the next message, with no way to copy it on a phone.
test('Users panel: a setup link in its own box under the user, with Copy, kept until dismissed', async () => {
  let users = [admin];
  const w = await page(() => json(admin), () => ({ me: 'max', users }));
  w.answer = () => { users = [{ ...admin, user: 'ana', role: 'member', password: false }, admin]; return json({ link: '/setup#tok-ana' }); };
  const copied = [];
  Object.defineProperty(w.navigator, 'clipboard', { value: { writeText: (t) => { copied.push(t); return Promise.resolve(); } } });
  const add = w.document.querySelector('#users-body form');
  add.querySelector('input[name="user"]').value = 'ana';
  add.dispatchEvent(new w.Event('submit', { cancelable: true }));
  await settle(); await settle(); await settle();
  assert.deepEqual(w.posts, [['users', { action: 'add', user: 'ana', role: 'member' }]]);
  const box = rowOf(w, 'ana').querySelector('.setup-link');
  assert.ok(box, 'the link is in a box in the new user\'s row');
  assert.equal(box.querySelector('.setup-link-url').textContent, 'https://localhost:8443/setup#tok-ana');
  assert.match(box.textContent, /works once, for 24 hours/);
  assert.deepEqual(buttons(box), ['Copy', 'Dismiss']);
  assert.doesNotMatch(w.document.getElementById('note').textContent, /setup#/, 'the note does not carry the link');
  box.querySelector('button').click();
  await settle();
  assert.deepEqual(copied, ['https://localhost:8443/setup#tok-ana'], 'Copy puts the link on the clipboard');
  assert.match(w.document.getElementById('note').textContent, /copied/);
  // Another action (the switch turned on again) reloads the panel: the box is still there.
  w.answer = () => json({ done: 'no-login-here' });
  w.document.querySelector('#here-body input').dispatchEvent(new w.Event('change'));
  await settle(); await settle(); await settle();
  assert.equal(w.posts.length, 2, 'the other action was sent');
  assert.ok(rowOf(w, 'ana').querySelector('.setup-link'), 'kept through a reload');
  rowOf(w, 'ana').querySelector('.setup-link button[aria-label^="Dismiss"]').click();
  assert.equal(rowOf(w, 'ana').querySelector('.setup-link'), null, 'Dismiss takes it away');
  w.document.querySelector('#here-body input').dispatchEvent(new w.Event('change'));
  await settle(); await settle(); await settle();
  assert.equal(rowOf(w, 'ana').querySelector('.setup-link'), null, 'and it does not come back');
});

// The links are kept by user name, and a name the server allows can be an Object.prototype name. Bugs: `__proto__`'s
// link went to the prototype setter and its box read "[object Object]"; `constructor` got a box with no link given.
test('Users panel: a user named __proto__ gets its own setup link, and constructor gets no box', async () => {
  const proto = { ...admin, user: '__proto__', role: 'member', password: false };
  const ctor = { ...admin, user: 'constructor', role: 'member', password: false };
  let users = [admin, ctor];
  const w = await page(() => json(admin), () => ({ me: 'max', users }));
  assert.equal(rowOf(w, 'constructor').querySelector('.setup-link'), null, 'no link was given to constructor');
  w.answer = () => { users = [admin, ctor, proto]; return json({ link: '/setup#tok-proto' }); };
  const add = w.document.querySelector('#users-body form');
  add.querySelector('input[name="user"]').value = '__proto__';
  add.dispatchEvent(new w.Event('submit', { cancelable: true }));
  await settle(); await settle(); await settle();
  const box = rowOf(w, '__proto__').querySelector('.setup-link');
  assert.ok(box, 'the box is under __proto__');
  assert.equal(box.querySelector('.setup-link-url').textContent, 'https://localhost:8443/setup#tok-proto');
  assert.equal(rowOf(w, 'constructor').querySelector('.setup-link'), null, 'still none for constructor');
});

// Every field has its name shown beside it, not only as grey hint text that goes on typing; the page says
// "Authenticator codes" as the login page does, never "MFA". Bug: password and add-user fields named only by their
// placeholder, which a phone user loses on the first key.
test('Account page: each field has a visible name, and the words are "authenticator codes", not "MFA"', async () => {
  const w = await page(() => json(admin), () => ({ me: 'max', users: [admin, { ...admin, user: 'ana', role: 'member', mfa: true }] }));
  const d = w.document;
  const named = Array.from(d.querySelectorAll('main input:not([role="switch"]), main select'), (f) => [f.name || f.tagName, f.closest('label.field-label')?.firstChild.textContent]);
  assert.deepEqual(named, [['old', 'Current password'], ['new', 'New password'], ['again', 'New password again'], ['user', 'New user name'], ['SELECT', 'Role']]);
  for (const f of d.querySelectorAll('main input, main select')) assert.equal(f.placeholder || '', '', `${f.name} has no hint text in place of its name`);
  assert.doesNotMatch(d.querySelector('main').textContent, /MFA/);
  assert.match(d.getElementById('me-body').textContent, /Authenticator codes off/);
  assert.ok(buttons(d).includes('Turn on authenticator codes'));
  assert.ok(buttons(rowOf(w, 'ana')).includes('Turn off authenticator codes'));
});

// Times are local, as on the Board's main page: no "UTC", the time of day in the Board's default Time (12-hour), the
// date when it is not today in its default Date (mm/dd/yyyy). Bug: every time on the page was a UTC stamp that
// disagreed with the rest of the Board.
const today = new Date(); today.setHours(9, 5, 0, 0);
const older = new Date(today.getFullYear(), today.getMonth(), today.getDate() - 40, 14, 49);
const timed = { ...admin, created: older.toISOString(), lastLogin: today.toISOString() };
const p2 = (n) => String(n).padStart(2, '0');
const [mm, dd, yyyy] = [p2(older.getMonth() + 1), p2(older.getDate()), older.getFullYear()];
test('Account page: times in local time, with the date when not today', async () => {
  const w = await page(() => json(timed), () => ({ me: 'max', users: [timed] }));
  const text = w.document.querySelector('main').textContent;
  assert.doesNotMatch(text, /UTC|T\d\d:\d\d/);
  assert.ok(text.includes('Last login 9:05 AM'), `today: the time alone (${text})`);
  assert.ok(text.includes(`Created ${mm}/${dd}/${yyyy}, 2:49 PM`), 'another day: the date and time');
});

// Issue 458: the Time and Date set in Customize (kept with the Board's layout in this browser) are the account page's
// too. Bug it catches: a page that writes its own times in the browser's style, whatever the owner chose.
test('Account page: times and dates follow Customize\'s 24-hour Time and dd/mm/yyyy Date', async () => {
  const w = await page(() => json(timed), () => ({ me: 'max', users: [timed] }), { time: '24-hour', date: 'dd/mm/yyyy' });
  const text = w.document.querySelector('main').textContent;
  assert.ok(text.includes('Last login 09:05'), `today: the time alone, 24-hour (${text})`);
  assert.ok(text.includes(`Created ${dd}/${mm}/${yyyy}, 14:49`), `another day: dd/mm/yyyy and 24-hour (${text})`);
});

// Make member and Remove can shut you, or every admin, out: neither is on your own row or on the last admin's. Bug:
// both were offered on every row, your own included, behind a browser dialog alone.
test('Users panel: no Make member or Remove on your own row or on the last admin', async () => {
  const ana = { ...admin, user: 'ana', role: 'member' }, bo = { ...admin, user: 'bo' };
  let w = await page(() => json(admin), () => ({ me: 'max', users: [ana, admin] }));
  assert.deepEqual(buttons(rowOf(w, 'max')), ['Reset password'], 'your own row (and the last admin)');
  assert.deepEqual(buttons(rowOf(w, 'ana')), ['Make admin', 'Reset password', 'Remove'], 'a member');
  w = await page(() => json(admin), () => ({ me: 'max', users: [ana, bo, admin] }));
  assert.deepEqual(buttons(rowOf(w, 'bo')), ['Make member', 'Reset password', 'Remove'], 'another admin, not the last');
  assert.deepEqual(buttons(rowOf(w, 'max')), ['Reset password'], 'your own row, with another admin');
  w = await page(() => json({ user: 'this device', role: 'admin', local: true }), () => ({ me: 'this device', users: [ana, admin] }));
  assert.deepEqual(buttons(rowOf(w, 'max')), ['Reset password'], 'the last admin, seen from this device');
});

// Each trusted device on a line of its own: its name, when it was trusted and last used (local time), and a Revoke of
// its own that revokes that device alone. Bug: nine devices all named "device" in one sentence, with only "Revoke
// devices" for all of them.
test('Users panel: one line per trusted device, with its last use and its own Revoke', async () => {
  const at = (h) => { const d = new Date(); d.setHours(h, 0, 0, 0); return d.toISOString(); };
  const devs = [{ id: 'd1', label: 'Safari on iPhone', created: at(8), used: at(10) }, { id: 'd2', label: 'Chrome on Mac', created: at(9), used: null }];
  const ana = { ...admin, user: 'ana', role: 'member', devices: devs };
  const w = await page(() => json(admin), () => ({ me: 'max', users: [ana, admin] }));
  const lines = Array.from(rowOf(w, 'ana').querySelectorAll('ul.devices > li'));
  const time = (iso) => new Date(iso).toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' });
  assert.deepEqual(lines.map((li) => [li.querySelector('.title').textContent, li.querySelector('.foot').textContent, buttons(li)]), [
    ['Safari on iPhone (d1)', `trusted ${time(devs[0].created)}, last used ${time(devs[0].used)}`, ['Revoke']],
    ['Chrome on Mac (d2)', `trusted ${time(devs[1].created)}, last used not recorded`, ['Revoke']]]);
  // Revoke acts on a second click that names the device and its user (issue 407: no browser dialog).
  const revoke = lines[1].querySelector('button');
  assert.equal(revoke.dataset.guard, 'final');
  revoke.click();
  await settle();
  assert.deepEqual(w.posts, [], 'the first click sends nothing');
  assert.equal(revoke.textContent, 'Click again: revoke the device Chrome on Mac (d2) of ana');
  revoke.click();
  await settle();
  assert.deepEqual(w.posts, [['users', { action: 'revoke', user: 'ana', device: 'd2' }]], 'that device alone');
  assert.ok(buttons(rowOf(w, 'ana')).includes('Revoke devices'), 'Revoke for all of them stays');
});

// Every device reads with its own id: a device given no name at login (the server labels it "device") as its id, any
// other as "<label> (<id>)", so no label makes two devices read alike: not two that login.js named "Chrome on Windows",
// and not a label typed as a copy of another device's shown name. The one in use is marked "This device", and no Revoke
// says "the device device". Bugs: such devices read alike, so the one in use could not be told apart before a Revoke,
// and each unnamed device's Revoke was named "Revoke the device device".
test('Every device reads apart by its id, the one in use is marked, no Revoke says "device device"', async () => {
  const dev = (id, label, current) => ({ id, label, created: null, used: null, current });
  const devs = [dev('a1b2c3', 'device', true), dev('d4e5f6', 'Chrome on Windows', false), dev('g7h8i9', 'Chrome on Windows', false),
    dev('j1k2l3', 'Chrome on Windows (d4e5f6)', false)];
  const mine = { ...admin, devices: devs };
  const w = await page(() => json(mine), () => ({ me: 'max', users: [mine] }));
  const shown = ['a1b2c3', 'Chrome on Windows (d4e5f6)', 'Chrome on Windows (g7h8i9)', 'Chrome on Windows (d4e5f6) (j1k2l3)'];
  const names = shown.map((n) => `Revoke the device ${n}`);
  const labels = Array.from(w.document.querySelectorAll('button[aria-label^="Revoke the device"]'), (b) => b.getAttribute('aria-label'));
  assert.deepEqual(labels, [...names, ...names], 'Your account, then the Users panel');
  const lines = Array.from(w.document.querySelectorAll('#me-body ul.devices > li'), (li) => [li.querySelector('.title').textContent, Array.from(li.querySelectorAll('.chip'), (c) => c.textContent)]);
  assert.deepEqual(lines, [['device a1b2c3', ['This device']], ...shown.slice(1).map((n) => [n, []])]);
  assert.equal(new Set(lines.map(([t]) => t)).size, devs.length, 'no two devices read alike');
  const other = rowOf(w, 'max').querySelectorAll('ul.devices button')[2];
  other.click();
  await settle();
  assert.equal(other.textContent, 'Click again: revoke the device Chrome on Windows (g7h8i9) of max');
  // The armed Revoke forgets its first click after a while: its timer ends with the page.
  w.close();
});

// Bugs it catches (review of #2640): a device named with a word in backticks showed the backticks, in both device lists,
// in the Users panel's Revoke confirmation and in its success note, where the Board shows a code span; and the page's
// chips, "This device" too, were its own copy with no icon, where every chip of the Board carries one.
test('A device name in backticks shows as code in every place, and each chip carries its icon', async () => {
  const mine = { ...admin, devices: [{ id: 'a1b2c3', label: 'Work `laptop`', created: null, used: null, current: true }] };
  const w = await page(() => json(mine), () => ({ me: 'max', users: [mine] }));
  const asCode = (el, where) => {
    assert.doesNotMatch(el.textContent, /`/, `${where}: no backtick in "${el.textContent}"`);
    assert.deepEqual(Array.from(el.querySelectorAll('code'), (c) => c.textContent), ['laptop'], `${where}: the code span`);
  };
  for (const li of w.document.querySelectorAll('ul.devices > li')) {
    asCode(li.querySelector('.title'), li.closest('.panel').id);
    const chip = li.querySelector('.chip');
    assert.equal(chip.textContent, 'This device');
    assert.ok(chip.querySelector('svg.ico'), `${li.closest('.panel').id}: "This device" carries its icon`);
  }
  assert.equal(w.document.querySelectorAll('ul.devices > li').length, 2, 'Your account, then the Users panel');
  assert.ok(Array.from(w.document.querySelectorAll('.row-meta .chip')).every((c) => c.querySelector('svg.ico')), 'the role and authenticator chips carry theirs');
  const revoke = rowOf(w, 'max').querySelector('ul.devices button');
  revoke.click();
  await settle();
  asCode(revoke, 'the confirmation');
  w.answer = () => json({ done: 'revoke' });
  revoke.click();
  await settle(); await settle();
  assert.deepEqual(w.posts, [['users', { action: 'revoke', user: 'max', device: 'a1b2c3' }]]);
  asCode(w.document.getElementById('note'), 'the success note');
  assert.equal(w.document.getElementById('note').textContent, 'The device Work laptop (a1b2c3) of max is revoked.');
});

// Bug it catches (review of #2640): /me and users answered before boot.js had loaded the shared text parts, so drawing
// a device's name called a renderer that was not there and the device lists stayed empty. The page waits for them.
test('Answers that come before the shared text parts load are drawn once they load', async () => {
  const mine = { ...admin, devices: [{ id: 'a1b2c3', label: 'Work `laptop`', created: null, used: null, current: true }] };
  const w = await page(() => json(mine), () => ({ me: 'max', users: [mine] }), null, true);
  assert.equal(w.document.querySelectorAll('ul.devices > li').length, 0, 'nothing drawn before the text parts load');
  w.loadParts();
  await settle(); await settle();
  const titles = Array.from(w.document.querySelectorAll('ul.devices > li .title'));
  assert.equal(titles.length, 2, 'Your account, then the Users panel');
  titles.forEach((t) => assert.deepEqual(Array.from(t.querySelectorAll('code'), (c) => c.textContent), ['laptop'], `the code span in "${t.textContent}"`));
});

// The account page's head is the Board's: the User Guide link as on the Board, and Account marked as the page shown.
// Bug: the account page's menu had no User Guide.
test('Account page head: Account is the current page, and User Guide is there', async () => {
  const w = await page(() => json(admin), () => ({ me: 'max', users: [admin] }));
  const head = w.document.querySelector('header.top');
  assert.equal(head.querySelector('a[href="account.html"]').getAttribute('aria-current'), 'page');
  const guide = Array.from(head.querySelectorAll('a')).find((a) => a.textContent === 'User Guide');
  assert.ok(guide, 'User Guide is in the head');
  assert.equal(guide.getAttribute('href'), 'guide.html');
});

// Bug (issue 407): every Users action asked in a browser dialog, which looks like nothing else on the Board and blocks
// the page. Each acts on a second click whose words say what it ends; the first sends nothing.
test('Users panel: Remove and the other user actions act on a second click that names the consequence', async () => {
  const other = { user: 'kim', role: 'member', created: null, lastLogin: null, mfa: true, password: true, devices: [{ id: 'd1', label: 'phone', created: null }] };
  const w = await page(() => json(admin), () => ({ me: 'max', users: [admin, other] }));
  w.confirm = () => { throw new Error('no browser dialog'); };
  const row = () => Array.from(w.document.querySelectorAll('#users-body .row')).find((r) => r.querySelector('.title') && r.querySelector('.title').textContent === 'kim');
  const btn = (label) => row().querySelector(`button[aria-label="${label}"]`);
  const asks = {
    'Make kim admin': 'Click again: make kim admin; their sessions end',
    'Reset the password of kim': 'Click again: reset the password of kim; their sessions end',
    'Turn off the authenticator codes of kim': 'Click again: turn off the authenticator codes of kim',
    'Revoke every device of kim': 'Click again: revoke every trusted device of kim',
    'Remove kim': 'Click again: remove kim; their sessions and devices end at once',
  };
  for (const [label, ask] of Object.entries(asks)) {
    assert.equal(btn(label).dataset.guard, 'final', label);
    btn(label).click();
    await settle();
    assert.deepEqual(w.posts, [], `${label}: the first click sends nothing`);
    assert.equal(btn(label).textContent, ask);
  }
  btn('Remove kim').click();
  await settle(); await settle();
  assert.deepEqual(w.posts, [['users', { action: 'remove', user: 'kim' }]], 'the second click sends it');
  // The other armed buttons forget their first click after a while (their timers end with the page).
  w.close();
});

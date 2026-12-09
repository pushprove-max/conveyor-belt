// SPDX-License-Identifier: Apache-2.0
// The Account dialog's rules that use no page (parts/ct-account.js, window.CT_ACCOUNT.rules), run as plain data.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const win = {};
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/ct-account.js', import.meta.url), 'utf8'), { window: win, document: undefined });
const R = win.CT_ACCOUNT.rules;

// Bug it catches: a setup link given this visit showed after it was used or replaced: only the link the server still
// lists for its user (setupExpires the same as the link's exp) shows.
test('linkOf: the link shows while the server lists it; used, replaced, missing or for no such user it does not', () => {
  const links = Object.assign(Object.create(null), { bo: { url: 'https://example.com/setup/1', exp: 100 } });
  assert.equal(R.linkOf([{ user: 'bo', setupExpires: 100 }], links, 'bo'), 'https://example.com/setup/1');
  assert.equal(R.linkOf([{ user: 'bo', setupExpires: 200 }], links, 'bo'), null, 'replaced by another reset');
  assert.equal(R.linkOf([{ user: 'bo' }], links, 'bo'), null, 'used: no live link');
  assert.equal(R.linkOf([{ user: 'cy', setupExpires: 100 }], links, 'cy'), null, 'no link given this visit');
  assert.equal(R.linkOf(null, links, 'bo'), null, 'no users read');
  assert.equal(R.linkOf([{ user: '__proto__', setupExpires: 100 }], links, '__proto__'), null, 'a user named __proto__');
});

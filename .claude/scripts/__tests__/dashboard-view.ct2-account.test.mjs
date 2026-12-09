// SPDX-License-Identifier: Apache-2.0
// The Account dialog on the page (parts/ct-account.js): what it shows after a write to the account. Shared setup:
// dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { cases, settle } from './dashboard-view.helpers.mjs';
import { v2, $ } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const flush = async () => { for (let i = 0; i < 6; i += 1) await settle(); };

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

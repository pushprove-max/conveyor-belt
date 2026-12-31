// SPDX-License-Identifier: Apache-2.0
// The Account dialog's rules that use no page (parts/ct-account.js, window.CT_ACCOUNT.rules), run as plain data.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const win = { atob };
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/ct-account.js', import.meta.url), 'utf8'), { window: win, document: undefined, URL });
const R = win.CT_ACCOUNT.rules;
const plain = (x) => JSON.parse(JSON.stringify(x));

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

// Bug it catches: Remote access, Voice, or Connectors tab missing for admins/LOCAL, admin tabs leaked to members, or displacing the default first tab.
test('tabsOf: includes remote and connectors for admins/LOCAL and voice for signed-in users, preserves defaults', () => {
  const adminTabs = plain(R.tabsOf({ role: 'admin', local: false }));
  assert.deepEqual(adminTabs.map(([id]) => id), ['me', 'users', 'nologin', 'remote', 'voice', 'connectors']);
  assert.deepEqual(adminTabs[3], ['remote', 'Remote access']);
  assert.deepEqual(adminTabs[4], ['voice', 'Voice']);
  assert.deepEqual(adminTabs[5], ['connectors', 'Connectors']);
  const localTabs = plain(R.tabsOf({ role: 'admin', local: true }));
  assert.deepEqual(localTabs.map(([id]) => id), ['users', 'nologin', 'me', 'remote', 'voice', 'connectors']);
  assert.deepEqual(localTabs[3], ['remote', 'Remote access']);
  assert.deepEqual(localTabs[4], ['voice', 'Voice']);
  assert.deepEqual(localTabs[5], ['connectors', 'Connectors']);
  assert.deepEqual(plain(R.tabsOf({ role: 'member' })), [['me', 'Your account'], ['voice', 'Voice']]);
  assert.deepEqual(plain(R.tabsOf(null)), [['me', 'Your account']]);
});

// Bug it catches: pairing code shown without its visual XXXX-XXXX split or countdown showing negative/unpadded seconds.
test('formatPairCode and formatCountdown: formats 8-char codes and clamps countdowns cleanly', () => {
  assert.equal(R.formatPairCode('k7qm4rdx'), 'K7QM-4RDX');
  assert.equal(R.formatPairCode('K7QM-4RDX'), 'K7QM-4RDX');
  assert.equal(R.formatPairCode('short'), 'short');
  assert.equal(R.formatCountdown(582000), '9:42');
  assert.equal(R.formatCountdown(61000), '1:01');
  assert.equal(R.formatCountdown(0), '0:00');
  assert.equal(R.formatCountdown(-5000), '0:00');
});

// Bug it catches: bit-order mismatch while unpacking static store download QR matrices.
test('decodeQrBits: unpacks MSB-first base64 bits into a square 0/1 matrix', () => {
  // 3x3 = 9 bits: 101 010 111 -> 10101011 10000000 = 0xAB 0x80
  const b64 = Buffer.from([0xab, 0x80]).toString('base64');
  assert.deepEqual(plain(R.decodeQrBits(b64, 3)), [[1, 0, 1], [0, 1, 0], [1, 1, 1]]);
  assert.deepEqual(plain(R.decodeQrBits('', 0)), []);
});

// Bug it catches: Remote access state precedence hiding Funnel/TCP exposure alerts or jumping past setup prerequisites.
test('remoteStateOf: ranks exposure alerts and setup prerequisites ahead of connected/ready', () => {
  const ready = { installed: true, running: true, magicDns: true, certReady: true, fqdn: 'box.example.ts.net', enabled: false };
  assert.equal(R.remoteStateOf(null, {}), 'error');
  assert.equal(R.remoteStateOf({ ...ready, enabled: true, funnelActive: true }, {}), 'alert');
  assert.equal(R.remoteStateOf({ ...ready, tcpForwardAlert: true }, {}), 'alert');
  assert.equal(R.remoteStateOf({ ...ready, installed: false }, {}), 'not-installed');
  assert.equal(R.remoteStateOf({ ...ready, running: false }, {}), 'not-signed-in');
  assert.equal(R.remoteStateOf({ ...ready, certReady: false }, {}), 'https-off');
  assert.equal(R.remoteStateOf({ ...ready, magicDns: false }, {}), 'https-off');
  assert.equal(R.remoteStateOf(ready, { operatorCmd: 'sudo tailscale set --operator=$USER' }), 'operator');
  assert.equal(R.remoteStateOf(ready, { portConflict: { port: 443 } }), 'port-busy');
  assert.equal(R.remoteStateOf(ready, {}), 'ready');
  assert.equal(R.remoteStateOf({ ...ready, enabled: true }, {}), 'connected');
});

// Bug it catches: Connected view dropping trusted devices across multiple users or crashing when /users is absent.
test('trustedRowsOf: flattens devices across users and ignores empty/malformed entries', () => {
  assert.deepEqual(plain(R.trustedRowsOf(null)), []);
  const rows = plain(R.trustedRowsOf({ users: [{ user: 'admin', role: 'admin', devices: [{ id: 'a1' }] }, { user: 'bob', role: 'member', devices: [{ id: 'b2' }, {}] }] }));
  assert.deepEqual(rows.map((r) => [r.user, r.role, r.device.id]), [['admin', 'admin', 'a1'], ['bob', 'member', 'b2']]);
});

// Bug it catches: managed Tailscale install states missing or non-login.tailscale.com sign-in links accepted.
test('remoteStateOf and installAuthUrl: handles managed install flow and allows only login.tailscale.com links', () => {
  const base = { installed: false, installSupported: true, running: false, magicDns: false, certReady: false, fqdn: null, enabled: false };
  assert.equal(R.remoteStateOf(base, {}), 'install');
  assert.equal(R.remoteStateOf(base, { showManualInstall: true }), 'not-installed');
  assert.equal(R.remoteStateOf({ ...base, install: { status: 'running', step: 1 } }, {}), 'installing');
  assert.equal(R.remoteStateOf({ ...base, install: { status: 'waiting-signin', step: 3 } }, {}), 'waiting-signin');
  assert.equal(R.remoteStateOf({ ...base, install: { status: 'failed', failedStep: 1 } }, {}), 'install-failed');
  assert.equal(R.remoteStateOf({ ...base, install: { status: 'failed', failedStep: 1 } }, { showManualInstall: true }), 'not-installed');
  // E4: step 2-4 failure still shows manual links when installed is true and installSupported is false.
  const step2Fail = { installed: true, managed: true, installSupported: false, running: false, magicDns: false, certReady: false, fqdn: null, enabled: false, install: { status: 'failed', failedStep: 2, error: 'launchctl exited 5' } };
  assert.equal(R.remoteStateOf(step2Fail, { showManualInstall: true }), 'not-installed');
  // E1: live status overrides stale needs-action install records.
  const liveReady = { installed: true, managed: true, running: true, magicDns: true, certReady: true, fqdn: 'box.example.ts.net', enabled: false };
  assert.equal(R.remoteStateOf({ ...liveReady, install: { status: 'needs-action', reason: 'https-off' } }, {}), 'ready');
  assert.equal(R.remoteStateOf({ ...liveReady, install: { status: 'needs-action', reason: 'port-busy' } }, {}), 'ready');
  assert.equal(R.remoteStateOf({ ...liveReady, enabled: true, install: { status: 'needs-action', reason: 'port-busy' } }, { portConflict: { port: 443 } }), 'connected');
  assert.equal(R.installAuthUrl('https://login.tailscale.com/a/abc123'), 'https://login.tailscale.com/a/abc123');
  assert.equal(R.installAuthUrl('https://login.tailscale.com.evil.example/a/abc'), null);
  assert.equal(R.installAuthUrl('http://login.tailscale.com/a/abc'), null);
  assert.equal(R.installAuthUrl('https://evil.example/a/abc'), null);
  // Failed chip label: "Not installed" only when Tailscale is absent.
  assert.equal(R.installFailedLabel({ installed: false, install: { status: 'failed', failedStep: 1 } }), 'Not installed');
  assert.equal(R.installFailedLabel({ installed: false, install: { status: 'failed', failedStep: 2 } }), 'Not installed');
  assert.equal(R.installFailedLabel({ installed: true, install: { status: 'failed', failedStep: 2 } }), 'Not connected');
  assert.equal(R.installFailedLabel({ installed: true, install: { status: 'failed', failedStep: 3 } }), 'Not connected');
  assert.equal(R.installFailedLabel({ installed: false, install: { status: 'failed', failedStep: 3 } }), 'Not connected');
  assert.equal(R.installFailedLabel({ installed: true, install: { status: 'failed', failedStep: 4 } }), 'Not connected');
});

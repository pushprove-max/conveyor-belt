// SPDX-License-Identifier: Apache-2.0
// Unit tests for shared remote check warning and link rules (parts/remote-ci.js, DASH_REMOTE_CI).
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const src = readFileSync(new URL('../../dashboard/parts/remote-ci.js', import.meta.url), 'utf8');
const ctx = { globalThis: null };
ctx.globalThis = ctx;
vm.runInNewContext(src, ctx);
const api = ctx.DASH_REMOTE_CI;

const SHA = 'a3f9c21000000000000000000000000000000001';
const REPO = 'https://github.com/example/app';
const RUN_URL = 'https://github.com/example/app/actions/runs/1002';

const ci = (o = {}) => ({
  mode: 'on', sha: SHA, names: ['ci-gate'], state: 'red',
  reason: 'ci-gate failed', url: RUN_URL, checks: [], unpushed: 0, ...o,
});

// Bug caught: non-https URLs, short/invalid SHAs, or blank check names leaked into links or labels.
test('DASH_REMOTE_CI sanitizes URLs, SHAs, names, and commit checks fallback', () => {
  assert.equal(api.httpsUrl(RUN_URL), RUN_URL);
  assert.equal(api.httpsUrl('javascript:alert(1)'), '');
  assert.equal(api.httpsUrl('http://github.com/example/app'), '');
  assert.equal(api.sha7(SHA), 'a3f9c21');
  assert.equal(api.sha7('not-a-sha'), '');
  assert.deepEqual(Array.from(api.ciNames({ names: ['ci-gate', ' ', 42, 'e2e'] })), ['ci-gate', 'e2e']);
  assert.equal(api.commitChecksUrl(REPO, ci({ url: '' })), `${REPO}/commit/${SHA}`);
  assert.equal(api.commitChecksUrl(REPO, ci({ url: 'javascript:alert(1)' })), `${REPO}/commit/${SHA}`);
  assert.equal(api.commitChecksUrl('http://example.com/r', ci({ url: '' })), '');
});

// Bugs caught: a check that needs the user, whose fix card landed or ended, or that got no card, read as a fix card in
// work; a count that was not read showed as a number; two checks' rows did not say which is whose.
test('DASH_REMOTE_CI repairRows says what was done about each failed check', () => {
  const rows = (checks, repair = { maxFixes: 2 }, at = null) => Array.from(api.repairRows(ci({ repair: { enabled: true, checks, ...repair } }), () => at));
  const check = (o) => ({ status: 'open', card: 'c-7f21', landedInRow: 0, needsYou: false, url: RUN_URL, reason: '', ...o });
  const one = (o, ...more) => { const [r] = rows({ build: check(o) }, ...more); return [r.chip, r.tone, r.card, r.text]; };
  const at = { title: 'build fails', chip: 'Building', tone: 'info' };
  assert.deepEqual(one({}, undefined, at), ['Building', 'info', 'c-7f21', 'Fix card c-7f21: "build fails". Fix 1 of 2 for this check.']);
  assert.deepEqual(one({ landedInRow: null }), ['Open', 'info', null, 'Fix card c-7f21.']);
  assert.equal(one({ landedInRow: 1 }, {})[3], 'Fix card c-7f21. Fix 2 for this check.');
  assert.deepEqual(one({ status: 'waiting-push' }, undefined, at),
    ['Landed', 'info', null, 'Fix card c-7f21: "build fails". Fix 1 of 2 for this check. It landed and waits for the next push.']);
  assert.deepEqual(one({ status: 'filed-before' }).slice(0, 3), ['Ended', 'warn', null]);
  const limit = ['Needs you', 'warn', null, '2 fix cards landed and build still fails. It waits for you.'];
  assert.deepEqual(one({ status: 'limit', card: null, landedInRow: 2, needsYou: true }), limit);
  assert.deepEqual(one({ status: 'off', card: null, landedInRow: 2, needsYou: true }), limit);
  assert.deepEqual(one({ status: 'off', card: null, reason: 'automatic check repair is off' }), ['Off', 'warn', null, 'automatic check repair is off.']);
  assert.deepEqual(one({ status: 'error', card: null, reason: 'cannot lock x.' }), ['No fix card', 'warn', null, 'cannot lock x.']);
  assert.deepEqual(rows({ build: check({ status: 'green', card: null }), lint: check({ status: 'pending', card: null }) }), []);
  assert.deepEqual(rows({ build: check(), lint: check({ card: 'c-8' }) }).map((r) => r.text.split('.')[0]), ['build: Fix card c-7f21', 'lint: Fix card c-8']);
  assert.deepEqual(Array.from(api.repairRows(ci(), () => null)), []);
});

// Bug caught: a green check beside the failed one was named as failed.
test('DASH_REMOTE_CI redNames gives the failed checks alone', () => {
  const names = ['build', 'smoke'], checks = [{ name: 'build', state: 'red' }, { name: 'smoke', state: 'green' }];
  assert.deepEqual(Array.from(api.redNames(ci({ names, checks }))), ['build']);
  assert.deepEqual(Array.from(api.redNames(ci({ names }))), []);
  assert.deepEqual(Array.from(api.redNames(ci())), ['ci-gate']);
});

// Bug caught: green/off/unconfigured/none showed warnings, or red/pending/missing/unavailable/unknown lost their status, link, or required-check note.
test('DASH_REMOTE_CI ciWarning suppresses non-warning states and formats non-green warnings', () => {
  for (const okCi of [null, undefined, { mode: 'unconfigured' }, { mode: 'off' }, ci({ state: 'green' }), ci({ state: 'none', sha: '' })]) {
    assert.equal(api.ciWarning(okCi, REPO), null);
  }

  const red = api.ciWarning(ci({ state: 'red' }), REPO);
  assert.equal(red.tone, 'bad');
  assert.equal(red.chip, 'Remote checks failed');
  assert.equal(red.linkLabel, 'View failed run');
  assert.equal(red.url, RUN_URL);
  assert.equal(red.note, 'GitHub blocks this only if the check is required there.');
  assert.match(red.text, /ci-gate failed on a3f9c21\./);
  assert.match(api.ciWarningText(red), /Remote checks failed · ci-gate failed on a3f9c21\. GitHub blocks this only if the check is required there\. View failed run: https:\/\/github\.com\/example\/app\/actions\/runs\/1002/);

  const redNoUrl = api.ciWarning(ci({ state: 'red', url: '' }), REPO);
  assert.equal(redNoUrl.linkLabel, 'Open commit checks');
  assert.equal(redNoUrl.url, `${REPO}/commit/${SHA}`);

  const pend = api.ciWarning(ci({ state: 'pending', url: 'https://github.com/example/app/actions/runs/1001' }), REPO);
  assert.equal(pend.tone, 'info');
  assert.equal(pend.chip, 'Remote checks running');
  assert.equal(pend.linkLabel, 'View run');

  const miss = api.ciWarning(ci({ state: 'missing', url: '' }), REPO);
  assert.equal(miss.tone, 'warn');
  assert.equal(miss.chip, 'Remote checks missing');
  assert.equal(miss.linkLabel, 'Open commit checks');
  assert.equal(miss.url, `${REPO}/commit/${SHA}`);

  const unav = api.ciWarning(ci({ state: 'unavailable', url: '', names: [], reason: 'rate limit' }), REPO);
  assert.equal(unav.tone, 'warn');
  assert.equal(unav.chip, 'Remote checks unavailable');
  assert.match(unav.text, /Could not read checks on a3f9c21 \(rate limit\)\./);

  const unk = api.ciWarning({ mode: 'unknown', state: 'unknown', reason: 'remote CI status is unavailable' }, REPO);
  assert.equal(unk.tone, 'warn');
  assert.equal(unk.chip, 'Remote checks unknown');
  assert.equal(unk.url, '');
  assert.match(unk.text, /remote CI status is unavailable\./);
});

// Bug caught: fillCiWarningDetail dropped backtick rendering or <code> spans for check names and short SHA.
test('DASH_REMOTE_CI fillCiWarningDetail emits code spans and passes untrusted reason through fillText', () => {
  const mk = (tag, cls, text) => ({ tag, cls, text, kids: [], append(...xs) { this.kids.push(...xs); } });
  const w = api.ciWarning(ci({ state: 'red' }), REPO);
  const el = mk('span');
  api.fillCiWarningDetail(el, mk, w);
  assert.deepEqual(el.kids.filter((k) => k && k.tag === 'code').map((k) => k.text), ['ci-gate', 'a3f9c21']);

  const filled = [];
  const u = api.ciWarning({ mode: 'unknown', state: 'unknown', reason: 'missing `ci` feed' }, REPO);
  api.fillCiWarningDetail(mk('span'), mk, u, (_target, s) => filled.push(s));
  assert.deepEqual(filled, ['missing `ci` feed.']);

  // Bug caught: fillCiWarningDetail hid w.reason when state was unavailable and names was non-empty.
  const namedReasons = [];
  const unavNamed = api.ciWarning(ci({ state: 'unavailable', url: '', names: ['ci-gate'], reason: 'API `rate limit`' }), REPO);
  const unavEl = mk('span');
  api.fillCiWarningDetail(unavEl, mk, unavNamed, (_target, s) => namedReasons.push(s));
  assert.deepEqual(namedReasons, ['API `rate limit`']);
  assert.ok(unavEl.kids.includes(' (') && unavEl.kids.includes(')'));
  assert.deepEqual(unavEl.kids.filter((k) => k && k.tag === 'code').map((k) => k.text), ['ci-gate', 'a3f9c21']);

  const dupReasons = [];
  const unavDup = api.ciWarning(ci({ state: 'unavailable', url: '', names: ['ci-gate'], reason: 'ci-gate could not be read on a3f9c21.' }), REPO);
  api.fillCiWarningDetail(mk('span'), mk, unavDup, (_target, s) => dupReasons.push(s));
  assert.deepEqual(dupReasons, []);
});

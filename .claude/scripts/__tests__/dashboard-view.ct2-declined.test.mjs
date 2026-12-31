// SPDX-License-Identifier: Apache-2.0
// The Declined panel on the clock: its counts follow a line that leaves the panel though no row of it is drawn, and a
// row drawn again in place by the clock still hides its buttons once its finding is filed. Shared setup:
// dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { settle, cases, full, deliver, next, clone, tick, iso, T0, TAB, act, P } from './dashboard-view.helpers.mjs';
import { v2, shown, key } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const DAY = 86400000, KEEP = 7 * DAY;
// An open line of the sample project, its time given.
const line = (id, time) => ({ repo: 'sample', id, time: iso(time), card: `c-${id}`, issue: 63, url: `${P}/63`, finding: `[P1] b.txt:2 finding ${id}`, by: 'judge', why: 'not now', built: null, dismissed: null });
async function opened(lines, rest = [], d = full()) {
  const w = v2({ tab: TAB('declined') });
  d.panels.declined.data = { lines, rest };
  deliver(w, d);
  await settle();
  return [w, shown(w, 'declined'), d];
}

test('Preamble must stay out of Open and its bulk targets but remain reachable by address', async () => {
  const prose = { ...line('intro', T0), finding: '**Confirmations**', why: 'claim wrong: This line is introductory prose that makes no claim.' };
  const [w, p] = await opened([prose, line('a', T0)]);
  assert.equal(act(p, 'declined-panel').textContent, 'Open ≤7d (1)');
  assert.equal(act(p, 'dismiss-every').textContent, 'Dismiss all (1)');
  assert.doesNotMatch(p.textContent, /Confirmations/);
  act(p, 'declined-all').click();
  assert.match(w.location.search, /declined=all/);
  assert.match(p.textContent, /Confirmations/);
  act(p, 'declined-panel').click();
  assert.doesNotMatch(w.location.search, /declined=/);
  assert.doesNotMatch(p.textContent, /Confirmations/);
});

test('Equal line ids across projects must not share a checkbox, detail or build target', async () => {
  const other = { ...line('a', T0), repo: 'other', finding: '[P2] src/b.js:7 Lost `id`. Proof: See `diff`.', review: iso(T0) };
  const [w, p] = await opened([line('a', T0), other]);
  const [a, b] = p.querySelectorAll('.declined-summary input');
  assert.equal(a.closest('.declined-summary').querySelector('.chip-warn').textContent, 'P1');
  const checked = () => [a.checked, b.checked];
  const tool = (n) => p.querySelectorAll('.declined-selection button')[n];
  a.click();
  assert.deepEqual(checked(), [true, false]);
  tool(1).click();
  assert.deepEqual(checked(), [false, true]);
  tool(0).click();
  assert.deepEqual(checked(), [true, true]);
  tool(2).click();
  assert.deepEqual(checked(), [false, false]);
  const card = b.closest('.declined-summary');
  assert.match(card.textContent, /P2.*other.*by judge.*7 d 0 h left.*Lost id.*src\/b.js:7/);
  const excerpts = [{ at: 'src/b.js:7', review: other.review, from: 6, lines: ['if (ok)', 'return id;', 'return null;'] }];
  w.excerptsReply = { ok: true, json: async () => ({ excerpts }) };
  card.querySelector('.declined-pick').click();
  const detail = card.nextElementSibling.firstChild;
  assert.equal(detail.hidden, false);
  assert.match(detail.textContent, /Reviewer proof.*See diff.*Why it was declined.*Reviewed lines/);
  assert.equal(detail.querySelector('.row-main > .chip-warn').textContent, 'P2');
  assert.equal(detail.querySelector('.sha-chip').textContent, 'other · src/b.js:7');
  assert.equal(detail.querySelector('.finding-lines').open, true);
  await settle();
  assert.deepEqual(w.excerptsAsks, ['excerpts?repo=other&card=c-a']);
  assert.match(detail.textContent, /7 return id;/);
  // The highlight must follow the cited line number, even when the excerpt starts mid-file.
  assert.deepEqual([...detail.querySelectorAll('.is-cited')].map(row => row.textContent), ['7 return id;']);
  act(detail, 'build').click();
  assert.equal(w.posts.length, 0);
  act(detail, 'build').click();
  await settle();
  assert.deepEqual(w.posts.map((x) => x.body), [{ action: 'build', args: ['a'], repo: 'other' }]);
});

test('Show every line must not blank the selection count or detach later updates', async () => {
  const [, p] = await opened([line('a', T0), line('b', T0)]);
  const count = () => p.querySelector('.declined-dock .sel-count').textContent;
  p.querySelector('.declined-summary input').click();
  act(p, 'declined-all').click();
  assert.equal(count(), '1 declined findings selected');
  p.querySelector('.declined-summary input:not(:checked)').click();
  assert.equal(count(), '2 declined findings selected');
});

test('A refused dismissal must not empty Reviewed lines or a redraw reopen a closed fold', async () => {
  const review = iso(T0);
  const [w, p, d] = await opened([line('a', T0), { ...line('b', T0), review }]);
  const excerpts = [{ at: 'b.txt:2', review, from: 2, lines: ['return id;'] }];
  w.excerptsReply = { ok: true, json: async () => ({ excerpts }) };
  w.reply = { ok: false, status: 409, text: async () => 'refused' };
  p.querySelectorAll('.declined-pick')[1].click();
  await settle();
  const fold = () => p.querySelector('.finding-lines');
  assert.match(fold().textContent, /return id;/);
  const dismiss = act(fold().closest('li'), 'dismiss');
  dismiss.click();
  dismiss.click();
  await settle();
  assert.match(p.textContent, /Not dismissed: refused/);
  assert.equal(fold().open, true);
  assert.match(fold().textContent, /return id;/);
  fold().open = false;
  const updated = clone(d);
  updated.panels.declined.data.lines[1].why = 'changed reason';
  next(w, updated);
  await settle();
  assert.match(p.textContent, /changed reason/);
  assert.equal(fold().open, false);
});

test('Dismiss selected cannot reuse confirmation after swapping projects or send unchecked lines', async () => {
  const [w, p] = await opened([line('a', T0), { ...line('a', T0), repo: 'other' }, line('b', T0)]);
  const [a, other] = p.querySelectorAll('.declined-summary input');
  const dock = p.querySelector('.declined-dock');
  a.click();
  assert.equal(dock.hidden, false);
  assert.equal(dock.querySelector('.sel-count').textContent, '1 declined findings selected');
  const dismiss = act(dock, 'dismiss-selected');
  assert.equal(dismiss.textContent, 'Dismiss 1');
  dismiss.click();
  dock.querySelector('.sel-clear').click();
  assert.equal(a.checked, false);
  assert.equal(dock.hidden, true);
  other.click();
  dismiss.click();
  assert.equal(w.posts.length, 0);
  dismiss.click();
  await settle();
  assert.deepEqual(w.posts.map((x) => x.body), [{ action: 'dismiss', args: ['a'], repo: 'other' }]);
  assert.equal(dock.hidden, true);
});

test('Dismiss all shown cannot send hidden rows or reuse confirmation from Dismiss all, and history has no actions', async () => {
  const lines = Array.from({ length: 6 }, (_, i) => line(`d${i}`, T0 - i * 60000));
  const dismissed = { ...line('old', T0), dismissed: { by: 'you', time: iso(T0) } };
  const [w, p] = await opened(lines, [dismissed, { ...line('built', T0), built: 99 }]);
  const history = p.querySelector('details.declined-dismissed');
  assert.equal(history.querySelector('summary').textContent, 'Dismissed (1)');
  assert.equal(history.querySelector('.answer'), null);
  const all = act(p, 'dismiss-every'), shownOnly = act(p, 'dismiss-all');
  assert.equal(all.textContent, 'Dismiss all (6)');
  assert.equal(shownOnly.textContent, 'Dismiss all shown (5)');
  all.click();
  shownOnly.click();
  assert.equal(all.getAttribute('aria-pressed'), 'false');
  assert.equal(w.posts.length, 0);
  shownOnly.click();
  await settle();
  assert.deepEqual(w.posts.map((x) => x.body.args), [lines.slice(0, 5).map((x) => x.id)]);
  act(p, 'declined-all').click();
  await settle();
  assert.equal(act(p, 'dismiss-every'), null);
  assert.equal(p.querySelector('.is-done .answer'), null);
});

test('An unselected finding keeps its own issue link and live expiry warning while its detail is hidden', async () => {
  const second = { ...line('b', T0 - KEEP + 15 * DAY / 24), issue: 64, url: `${P}/64` };
  const [w, p] = await opened([line('a', T0), second]);
  const item = p.querySelector('.declined-picks > li:nth-child(2)');
  assert.equal(item.querySelector('.declined-pick').getAttribute('aria-pressed'), 'false');
  assert.equal(item.querySelector('a.issue').href, second.url);
  assert.equal(item.querySelector('a.issue').textContent, '#64');
  assert.equal(item.querySelector('.expires').textContent, 'Expires in 15 h 00 min');
  tick(w, 60000);
  assert.equal(item.querySelector('.expires').textContent, 'Expires in 14 h 59 min');
});

test('A new finding above a focused issue link must not send keyboard focus back to the page', async () => {
  const second = { ...line('b', T0 - 2000), issue: 64, url: `${P}/64` };
  const [w, p, data] = await opened([line('a', T0 - 1000), second]);
  const link = p.querySelector('.declined-picks > li:nth-child(2) a.issue');
  link.focus();
  const updated = clone(data);
  updated.panels.declined.data.lines.unshift(line('new', T0));
  next(w, updated);
  await settle();
  assert.equal(p.querySelector('.declined-picks > li:nth-child(3) a.issue'), link);
  assert.equal(w.document.activeElement, link);
});

test('Escape returns focus to the local issue button in the list and detail after a redraw', async () => {
  const data = full();
  data.panels.health.data.records[0].trackerType = 'local';
  const [w, p] = await opened([line('a', T0)], [], data);
  const updated = clone(data);
  updated.panels.declined.data.lines[0].why = 'updated reason';
  next(w, updated);
  await settle();
  for (const area of ['.declined-picks', 'ul.rows']) {
    const button = p.querySelector(`${area} button.local-issue-link`);
    button.focus();
    // jsdom does not generate the native button click on Enter.
    if (key(w, 'Enter', button)) button.click();
    await settle();
    assert.ok(w.document.querySelector('.local-issue-drawer').contains(w.document.activeElement));
    key(w, 'Escape', w.document.activeElement);
    assert.ok(w.document.activeElement === button, `focus lost in ${area}`);
  }
});

test('Selecting a finding keeps both open lines in the bulk action and hides the previous detail', async () => {
  const [w, p] = await opened([line('a', T0), line('b', T0 - 1000)]);
  const picks = p.querySelectorAll('.declined-pick');
  const details = p.querySelectorAll('ul.rows > li.row');
  assert.deepEqual([...details].map((row) => row.hidden), [false, true]);
  picks[1].click();
  assert.deepEqual([...details].map((row) => row.hidden), [true, false]);
  assert.equal(picks[1].getAttribute('aria-pressed'), 'true');
  assert.equal(act(p, 'dismiss-all').textContent, 'Dismiss all shown (2)');
  assert.equal(w.posts.length, 0);
});

// Bug it guards: the clock checked only the rows drawn, so a line beyond the first page that left the panel stayed in
// Open ≤7d (and the heading's and Dismiss all's counts) until the next snapshot.
test('Show every line: a line not drawn that leaves the panel leaves Open ≤7d on the clock', async () => {
  // Five rows a page, newest first: the sixth, the one that leaves in 30 minutes, is not drawn.
  const lines = [0, 1, 2, 3, 4].map((i) => line(`d${i}`, T0 - i * 3600000)).concat(line('d5', T0 - KEEP + 1800000));
  const [w, p] = await opened(lines);
  act(p, 'declined-all').click();
  await settle();
  assert.equal(act(p, 'declined-panel').textContent, 'Open ≤7d (6)');
  tick(w, 1800000);
  await settle();
  assert.equal(act(p, 'declined-panel').textContent, 'Open ≤7d (5)');
});

// Bug it guards: a row the clock drew again in place (its "Expires in" note came) kept its buttons, which took the new
// draw's handlers; on filing, those handlers hid the copies off the page, and the buttons on it stayed shown.
test('Build this finding: filed after the clock drew its row again, its buttons on the page are hidden', async () => {
  // The line comes within 2 days of leaving one minute from now: the clock draws its row again.
  const [w, p] = await opened([line('d0', T0 - 5 * DAY + 60000)]);
  const b = act(p, 'build');
  tick(w, 120000);
  await settle();
  assert.match(p.querySelector('.rows > .row > .row-main > .expires').textContent, /^Expires in /, 'the row was drawn again with its warning');
  assert.equal(act(p, 'build'), b, 'the button is the node it was');
  b.click(); b.click();
  await settle(); await settle();
  assert.deepEqual(w.posts.map((x) => x.body.action), ['build']);
  assert.equal(act(p, 'build').hidden, true, 'Build is hidden');
  assert.equal(act(p, 'dismiss').hidden, true, 'Dismiss is hidden');
});

// Bug it catches (#3640): Declined rebuilt indexOf() on redraws of the same (lines, rest), evaluated near() three times
// on every new row, and stored full historical finding/why text inside li.sig; and a compact signature still needs to
// invalidate a kept row in place when a referenced historical finding or known path changes.
test('Historical references: reuses index on redraw, evaluates near() once on new rows, keeps li.sig compact and invalidates in place', async () => {
  const repoUrl = 'https://github.com/example/sample';
  const curWhy = 'Repeats `a.js:10` from earlier.';
  const cur = {
    ...line('cur', T0 - 3600000), repoUrl,
    finding: '[P1] src/cur.js:5 Current claim.', why: curWhy,
  };
  const refOld = {
    ...line('ref1', T0 - 9 * DAY), repoUrl, issue: 41,
    finding: '[P1] src/a.js:10 Earlier claim. Proof: REF_PROOF_MARKER.', why: 'REF_WHY_MARKER',
  };
  const otherOld = {
    ...line('oth1', T0 - 10 * DAY), repoUrl, issue: 42,
    finding: '[P2] src/a.js:99 UNRELATED_FINDING_MARKER.', why: 'UNRELATED_WHY_MARKER',
  };
  // Beyond the 5-row first page in Show every line so redraws never call near() for it; only indexOf() scans it.
  const pagedRest = [1, 2, 3, 4].map((i) => ({
    ...line(`pad${i}`, T0 - (11 + i) * DAY), repoUrl, issue: 50 + i,
    finding: `[P3] src/a.js:${100 + i} Padded old ${i}.`, why: 'old',
  }));
  const offPageOld = {
    ...line('off1', T0 - 20 * DAY), repoUrl, issue: 59,
    finding: '[P3] src/a.js:200 OFFPAGE_INDEX_PROBE.', why: 'old',
  };

  const w = v2({ tab: TAB('declined') }), d = full();
  const seenPaths = [];
  const origPathsIn = w.DASH_APP.text.pathsIn;
  w.DASH_APP.text.pathsIn = (s) => { seenPaths.push(s); return origPathsIn(s); };

  d.panels.declined.data = { lines: [cur], rest: [refOld, otherOld, ...pagedRest, offPageOld] };
  deliver(w, d);
  await settle();
  const p = shown(w, 'declined');

  // New row calls near() once (not three times): only near() passes cur.why to pathsIn().
  assert.equal(seenPaths.filter((s) => s === curWhy).length, 1, 'new row evaluates near() once, not three times');
  assert.equal(seenPaths.filter((s) => s === offPageOld.finding).length, 1, 'indexOf() scans rest entry once on first render');

  const row = p.querySelector('.rows > li[data-key="sample:cur"]');
  assert.ok(row, 'row is rendered');
  assert.doesNotMatch(row.sig, /UNRELATED_FINDING_MARKER|UNRELATED_WHY_MARKER|REF_PROOF_MARKER|REF_WHY_MARKER/,
    'li.sig omits unreferenced historical findings and full proof/why text');
  const link = row.querySelector('.why-at');
  assert.equal(link.title, 'Declined on #41: [P1] src/a.js:10 Earlier claim.');

  // Redraws of the exact same (lines, rest) reuse memoized indexOf().
  seenPaths.length = 0;
  act(p, 'declined-all').click();
  await settle();
  act(p, 'declined-panel').click();
  await settle();
  assert.equal(seenPaths.filter((s) => s === offPageOld.finding).length, 0, 'redraws of the same (lines, rest) reuse memoized indexOf()');

  // Open the explanation, then deliver an unrelated historical edit (same path): row, li.sig, and explanation stay intact.
  const openLink = row.querySelector('.why-at');
  openLink.click();
  assert.equal(row.querySelector('.finding-said').hidden, false, 'explanation opens on click');
  const sigBefore = row.sig;
  const dSame = clone(d);
  dSame.panels.declined.data.rest[1].finding = '[P2] src/a.js:99 Unrelated updated.';
  dSame.panels.declined.data.rest[1].why = 'Unrelated why updated.';
  next(w, dSame);
  await settle();
  assert.equal(p.querySelector('.rows > li[data-key="sample:cur"]'), row, 'row node is kept');
  assert.equal(row.sig, sigBefore, 'unrelated historical edit does not invalidate li.sig');
  assert.equal(row.querySelector('.finding-said').hidden, false, 'open explanation stays open');

  // Referenced historical finding edit (first sentence + name) invalidates li.sig and updates the opener in place.
  const dChanged = clone(dSame);
  dChanged.panels.declined.data.rest[0].name = 'Main is red (abc)';
  dChanged.panels.declined.data.rest[0].finding = '[P1] src/a.js:10 Revised claim. Proof: new.';
  next(w, dChanged);
  await settle();
  assert.equal(p.querySelector('.rows > li[data-key="sample:cur"]'), row, 'row node is patched in place');
  assert.notEqual(row.sig, sigBefore, 'referenced finding edit invalidates li.sig');
  assert.equal(row.querySelector('.why-at').title, 'Declined on Main is red (abc): [P1] src/a.js:10 Revised claim.');

  // Adding a second path ending in /a.js makes short path a.js:10 ambiguous and invalidates li.sig via knownDigest.
  const dAmbig = clone(dChanged);
  dAmbig.panels.declined.data.rest.push({
    ...line('oth2', T0 - 11 * DAY), repoUrl, issue: 43,
    finding: '[P2] other/a.js:5 Ambiguous path.', why: 'other',
  });
  next(w, dAmbig);
  await settle();
  assert.equal(p.querySelector('.rows > li[data-key="sample:cur"]'), row, 'row node stays in place');
  assert.equal(row.querySelector('.why-at'), null, 'short path a.js:10 unlinks when kin adds an ambiguous path');
});

// Bug it catches (D1): bulk dismiss across two projects with one refusing did not advance the button count per answer,
// dropped refusal reasons on the remaining rows, or resent already-dismissed rows on Retry.
test('Dismiss 5 findings across 2 projects with 1 refusing advances count, shows row reasons, and retries only refused rows', async () => {
  const rowsData = [
    line('s1', T0),
    line('s2', T0 - 1000),
    { ...line('o1', T0 - 2000), repo: 'other' },
    { ...line('o2', T0 - 3000), repo: 'other' },
    { ...line('o3', T0 - 4000), repo: 'other' },
  ];
  const [w, p] = await opened(rowsData);
  for (const box of p.querySelectorAll('.declined-summary input')) box.click();
  const dock = p.querySelector('.declined-dock');
  const dismissBtn = () => act(dock, 'dismiss-selected');
  assert.equal(dismissBtn().textContent, 'Dismiss 5');
  const pending = new Map();
  w.fetch = async (url, init) => {
    const body = JSON.parse(init.body);
    w.posts.push({ url, body });
    return new Promise((resolve) => pending.set(body.repo, resolve));
  };
  dismissBtn().click();
  dismissBtn().click();
  await settle();
  assert.match(dismissBtn().textContent, /Dismissing 1 of 5/);
  assert.doesNotMatch(p.textContent, /Sending…/);
  // Rows immediately show Dismissing state while requests are in flight (E6).
  Array.from(p.querySelectorAll('.declined-picks > li')).forEach((li) => {
    assert.ok(li.classList.contains('is-now'), 'in-flight row is marked is-now immediately');
    assert.match(li.querySelector('.af-state').textContent, /Dismissing/);
    assert.equal(li.querySelectorAll('.declined-location').length, 1, 'updatePick keeps a single location line (E1)');
  });
  // Project sample (2 findings) answers ok first: count advances to 3 of 5.
  pending.get('sample')({ ok: true, status: 200, text: async () => 'ok' });
  await settle(); await settle();
  assert.match(dismissBtn().textContent, /Dismissing 3 of 5/);
  assert.equal(dismissBtn().querySelector('.af-fill').style.width, '40%');
  // Project other (3 findings) refuses.
  pending.get('other')({ ok: false, status: 409, text: async () => 'repo locked' });
  await settle(); await settle();
  assert.equal(dismissBtn().textContent, 'Try the 3 again');
  assert.equal(dock.querySelector('.af-sum').textContent, '2 dismissed, 3 not dismissed');
  assert.match(w.ACT_FEEDBACK.stateOf('declined:bulk:dismiss-selected').reason, /repo locked/, 'multi-item fail reason keeps refusal detail (E10)');
  const refusedRows = Array.from(p.querySelectorAll('.declined-picks > li'));
  assert.equal(refusedRows.length, 3, 'succeeded sample rows left, refused other rows remain');
  refusedRows.forEach((li) => {
    assert.ok(li.classList.contains('is-bad'), 'refused row is marked is-bad');
    assert.match(li.querySelector('.af-why').textContent, /Not dismissed: repo locked/);
    assert.equal(li.querySelectorAll('.declined-location').length, 1, 'refusal redraw does not duplicate .declined-location (E1)');
  });
  // Retry sends only the 3 refused rows from project other.
  w.posts.length = 0;
  w.fetch = async (url, init) => {
    const body = JSON.parse(init.body);
    w.posts.push({ url, body });
    return { ok: true, status: 200, text: async () => 'ok' };
  };
  dismissBtn().click();
  await settle(); await settle();
  assert.deepEqual(w.posts.map((x) => x.body), [{ action: 'dismiss', args: ['o1', 'o2', 'o3'], repo: 'other' }]);
  assert.equal(dock.hidden, true, 'dock hides once retry dismisses the remaining rows');
  assert.match(w.document.querySelector('#toast-stack').textContent, /3 dismissed/);
});

// Bug it catches (D2): Build this finding and single Dismiss showed "Sending…" or hid the build machine result when
// the row left or hid its buttons instead of using shared ACT_FEEDBACK and its toast.
test('Build this finding and single Dismiss show action-specific progress and result in shared feedback when row hides or leaves', async () => {
  const [w, p] = await opened([line('b1', T0), line('d1', T0 - 1000)]);
  let resolveBuild;
  w.fetch = async (url, init) => {
    w.posts.push({ url, body: JSON.parse(init.body) });
    return new Promise((resolve) => { resolveBuild = resolve; });
  };
  const buildBtn = act(p, 'build');
  buildBtn.click(); buildBtn.click();
  await settle();
  assert.match(buildBtn.textContent, /Filing/);
  assert.doesNotMatch(p.textContent, /Sending…/);
  resolveBuild({ ok: true, status: 200, text: async () => 'Filed as #77.' });
  await settle(); await settle();
  assert.equal(act(p, 'build').hidden, true);
  const toast1 = w.document.querySelector('#toast-stack').textContent;
  assert.match(toast1, /Filed/);
  assert.match(toast1, /Filed as #77\./);

  let resolveDismiss;
  w.fetch = async (url, init) => {
    w.posts.push({ url, body: JSON.parse(init.body) });
    return new Promise((resolve) => { resolveDismiss = resolve; });
  };
  p.querySelectorAll('.declined-pick')[1].click();
  const detail = p.querySelectorAll('ul.rows > li.row')[1];
  const dismissBtn = act(detail, 'dismiss');
  dismissBtn.click(); dismissBtn.click();
  await settle();
  assert.match(dismissBtn.textContent, /Dismissing/);
  assert.doesNotMatch(p.textContent, /Sending…/);
  resolveDismiss({ ok: true, status: 200, text: async () => 'Dismissed on host.' });
  await settle(); await settle();
  const toast2 = w.document.querySelector('#toast-stack').textContent;
  assert.match(toast2, /Dismissed/);
  assert.match(toast2, /Dismissed on host\./);
});

// Bug it catches (E11, E12): under All projects with currentRepo() === 'sample', another project's Build/Dismiss/Retry
// buttons failed to paint Try again + reason, and changing selection after a partial failure kept Try the N again.
test('All projects paints refused other-repo buttons and changing selection clears failed bulk feedback', async () => {
  const [w, p] = await opened([
    line('s1', T0),
    { ...line('o1', T0 - 1000), repo: 'other' },
    { ...line('o2', T0 - 2000), repo: 'other' },
  ]);
  assert.equal(w.CT_OVERLAYS.currentRepo(), 'sample');
  w.fetch = async (url, init) => {
    const body = JSON.parse(init.body);
    w.posts.push({ url, body });
    return body.repo === 'other'
      ? { ok: false, status: 409, text: async () => 'other locked' }
      : { ok: true, status: 200, text: async () => 'ok' };
  };
  // Single Build and single Dismiss on repo 'other' must paint Try again and inline reason (E11).
  p.querySelectorAll('.declined-pick')[1].click();
  const otherDetail = p.querySelectorAll('ul.rows > li.row')[1];
  act(otherDetail, 'build').click();
  act(otherDetail, 'build').click();
  await settle(); await settle();
  assert.equal(act(otherDetail, 'build').textContent, 'Try again');
  assert.match(otherDetail.querySelector('.af-why').textContent, /other locked/);
  act(otherDetail, 'dismiss').click();
  act(otherDetail, 'dismiss').click();
  await settle(); await settle();
  assert.equal(act(otherDetail, 'dismiss').textContent, 'Try again');
  assert.match(otherDetail.querySelector('.af-why').textContent, /other locked/);
  // Bulk dismiss partial failure leaves other's 2 rows with Try the 2 again, then changing selection resets it (E12).
  for (const box of p.querySelectorAll('.declined-summary input')) box.click();
  const dock = p.querySelector('.declined-dock');
  act(dock, 'dismiss-selected').click();
  act(dock, 'dismiss-selected').click();
  await settle(); await settle();
  assert.equal(act(dock, 'dismiss-selected').textContent, 'Try the 2 again');
  w.posts.length = 0;
  p.querySelectorAll('.declined-summary input')[0].click();
  await settle();
  assert.equal(w.ACT_FEEDBACK.stateOf('declined:bulk:dismiss-selected'), null, 'selection change clears failed bulk state');
  assert.equal(act(dock, 'dismiss-selected').textContent, 'Dismiss 1');
  act(dock, 'dismiss-selected').click();
  await settle();
  assert.equal(w.posts.length, 0, 'first click after selection change only arms');
});

// Bug it catches (F2): clicking Clear in .declined-dock (or changing selection) after a partial bulk dismiss failure
// cleared ACT_FEEDBACK state without redrawing the pick list, leaving .is-bad and .af-state stuck on remaining rows.
test('Clear in declined-dock after partial bulk dismiss removes is-bad and af-state from remaining rows immediately', async () => {
  const rowsData = [
    line('s1', T0),
    line('s2', T0 - 1000),
    { ...line('o1', T0 - 2000), repo: 'other' },
    { ...line('o2', T0 - 3000), repo: 'other' },
    { ...line('o3', T0 - 4000), repo: 'other' },
  ];
  const [w, p] = await opened(rowsData);
  for (const box of p.querySelectorAll('.declined-summary input')) box.click();
  const dock = p.querySelector('.declined-dock');
  w.fetch = async (url, init) => {
    const body = JSON.parse(init.body);
    w.posts.push({ url, body });
    return body.repo === 'other'
      ? { ok: false, status: 409, text: async () => 'repo locked' }
      : { ok: true, status: 200, text: async () => 'ok' };
  };
  act(dock, 'dismiss-selected').click();
  act(dock, 'dismiss-selected').click();
  await settle(); await settle();
  const refusedBefore = Array.from(p.querySelectorAll('.declined-picks > li'));
  assert.equal(refusedBefore.length, 3);
  refusedBefore.forEach((li) => {
    assert.ok(li.classList.contains('is-bad'), 'precondition: refused row has is-bad');
    assert.ok(li.querySelector('.af-state'), 'precondition: refused row has .af-state');
  });
  dock.querySelector('.sel-clear').click();
  await settle();
  assert.equal(w.ACT_FEEDBACK.stateOf('declined:bulk:dismiss-selected'), null, 'Clear removes bulk feedback state');
  assert.equal(dock.hidden, true, 'Clear hides dock');
  const rowsAfter = Array.from(p.querySelectorAll('.declined-picks > li'));
  assert.equal(rowsAfter.length, 3);
  rowsAfter.forEach((li) => {
    assert.equal(li.classList.contains('is-bad'), false, 'Clear removes is-bad without waiting for next snapshot');
    assert.equal(li.querySelector('.af-state'), null, 'Clear removes .af-state chip without waiting for next snapshot');
  });
  // Changing selection via checkbox after a second partial refusal also clears .is-bad and .af-state immediately.
  for (const box of p.querySelectorAll('.declined-summary input')) box.click();
  act(dock, 'dismiss-selected').click();
  act(dock, 'dismiss-selected').click();
  await settle(); await settle();
  assert.ok(p.querySelector('.declined-picks > li.is-bad'), 'precondition: second refusal marks row is-bad');
  p.querySelector('.declined-summary input').click();
  await settle();
  p.querySelectorAll('.declined-picks > li').forEach((li) => {
    assert.equal(li.classList.contains('is-bad'), false, 'selection change removes is-bad without next snapshot');
    assert.equal(li.querySelector('.af-state'), null, 'selection change removes .af-state without next snapshot');
  });
});

// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Diff Scan view (index.html, parts/release-scan.js): each warning's Dismiss, which asks a reason
// and sends release-scan-dismiss, the Dismissed Warnings list with each reason and Keep (release-scan-keep), and the
// phone layout (stacked rows, the Id a no-wrap chip), the line on what the warnings mean with the kinds legend, and the
// check boxes with the bar's File a fix card (release-scan-file). The nightly chip at its head: ct2-tests-nightly.
// Shared setup: dashboard-view.helpers.mjs (TA.snap(): the Tests part) and dashboard-view.ct2-helpers.mjs (index.html).
import assert from 'node:assert/strict';
import { deliver, next, settle, cases, panel, cssAt, act, TA, key } from './dashboard-view.helpers.mjs';
import { v2, flat } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const SLEEP = { kind: 'pattern', id: 'test-sleep', severity: null, file: 'conveyor/tests/a.test.sh', line: 12, summary: 'sleep 2 in a test file' };
const REAL = { kind: 'trap', id: 'raw-realpath', severity: null, file: 'bin/x.sh', line: 3, summary: 'realpath in a shell script' };
const SHA = 'c'.repeat(40);
// The snapshot whose project (sample) has a diff scan with the warnings items and the dismissed ones gone; since: the
// time its release-prep run began (the run record in suites), none for no run record; base: the tag it scanned from.
function scan(items, gone = [], since = null, base = 'v1.2.0') {
  const d = TA.snap(), rec = d.panels.release.data.records[0];
  rec.release.patternWarnings = { sha: SHA, baseTag: base, count: items.length, items,
    dismissed: gone.length, dismissedItems: gone, dismissError: null, error: null };
  if (since) rec.suites = [{ kind: 'release', since, patternWarnings: rec.release.patternWarnings }];
  return d;
}
function page(d, width = 1440) {
  const w = v2({ query: '?tab=tests&view=diffscan', width });
  deliver(w, d);
  return w;
}
const view = (w) => panel(w, 'release-diffscan');
test('Diff Scan at 390 px keeps 12 warnings above the Release Tier notice instead of covering it', () => {
  const d = scan(Array.from({ length: 12 }, (_, i) => ({ ...SLEEP, line: i + 1 })));
  d.panels.tests.data.tests.releaseTier = { files: 40, lastWhole: '2026-12-28T12:00:00Z', staleDays: 14 };
  const w = page(d, 390);
  const style = w.document.createElement('style');
  style.textContent = cssAt(390);
  w.document.head.append(style);
  assert.match(view(w).querySelector('.tests-release').textContent, /^Release Tier: 40 files/);
  const count = w.document.querySelector('#page-title + .panel-count');
  assert.equal(count.textContent, '12 warnings');
  assert.equal(w.getComputedStyle(count.parentElement).flexWrap, 'wrap');
  assert.notEqual(w.getComputedStyle(count.closest('.panel-head')).position, 'absolute');
  assert.notEqual(w.getComputedStyle(view(w).querySelector('.panel-head')).position, 'absolute',
    'the scan header must not float over the first notice');
});
const rows = (w) => Array.from(view(w).querySelectorAll('tr.release-scan-row'));
const ids = (w) => rows(w).map((r) => r.querySelector('.release-scan-id').textContent);
const sent = async (w, fn) => { fn(); await settle(); await settle(); return w.posts.splice(0).map((p) => [p.url, p.body]); };
const fold = (w) => view(w).querySelector('details.release-scan-dismissed');

// Bug it catches: Dismiss that sends with no reason (the host refuses it, or a warning is dismissed with no why); one
// that sends another action, or drops the id, file, line or reason; a row that stays in the table once it is sent;
// no dismissed list, or one without the reason or Keep; a Keep that sends nothing or leaves the row out.
test('Diff Scan: Dismiss asks a reason, sends release-scan-dismiss, and the row moves to Dismissed Warnings with Keep', async () => {
  const w = page(scan([SLEEP, REAL]));
  assert.deepEqual(ids(w), ['test-sleep', 'raw-realpath'], `the table: ${view(w).innerHTML.slice(0, 600)}`);
  rows(w).forEach((r) => assert.ok(act(r, 'release-scan-dismiss-open').classList.contains('btn-quiet'), `no quiet Dismiss: ${r.outerHTML}`));
  assert.equal(fold(w), null, 'a dismissed list with nothing dismissed');
  assert.deepEqual(await sent(w, () => act(rows(w)[0], 'release-scan-dismiss-open').click()), [], 'the first click sent');
  const field = rows(w)[0].querySelector('input.release-scan-why');
  assert.ok(field, `the first click opened no reason field: ${rows(w)[0].outerHTML}`);
  assert.equal(field.maxLength, 200);
  assert.deepEqual(await sent(w, () => act(rows(w)[0], 'release-scan-dismiss').click()), [], 'Dismiss with an empty reason sent');
  assert.match(flat(view(w)), /Not dismissed: give the reason test-sleep at conveyor\/tests\/a\.test\.sh:12 is a false hit/);
  assert.deepEqual(ids(w), ['test-sleep', 'raw-realpath'], 'a row left with an empty reason');
  const f = rows(w)[0].querySelector('input.release-scan-why');
  f.value = '  it waits on purpose '; f.dispatchEvent(new w.Event('input'));
  const posts = await sent(w, () => act(rows(w)[0], 'release-scan-dismiss').click());
  // Review of #3054 (F2, F5; review E3): --sha and --base name the scan the form was drawn on, so the host refuses it
  // once a scan of another commit or tag ran.
  assert.deepEqual(posts, [['control', { action: 'release-scan-dismiss', args: ['test-sleep', 'conveyor/tests/a.test.sh', '12', '--why', 'it waits on purpose', '--sha', SHA, '--base', 'v1.2.0'], repo: 'sample' }]]);
  assert.deepEqual(ids(w), ['raw-realpath'], 'the dismissed row stayed in the table');
  const det = fold(w);
  assert.ok(det, `no dismissed list: ${view(w).innerHTML.slice(0, 800)}`);
  assert.equal(det.querySelector('summary').textContent, 'Dismissed Warnings (1)');
  const li = det.querySelector('li.release-scan-gone');
  assert.equal(li.querySelector('.chip-info')?.textContent, 'Pattern', 'Dismiss stringified the kind chip');
  assert.match(flat(li), /test-sleep.*conveyor\/tests\/a\.test\.sh:12.*Reason: it waits on purpose/);
  const keep = act(li, 'release-scan-keep');
  assert.ok(keep && keep.textContent === 'Keep', `no Keep: ${li.outerHTML}`);
  assert.deepEqual(await sent(w, () => keep.click()), [['control', { action: 'release-scan-keep', args: ['test-sleep', 'conveyor/tests/a.test.sh', '12', '--sha', SHA, '--base', 'v1.2.0'], repo: 'sample' }]]);
  assert.deepEqual(ids(w).sort(), ['raw-realpath', 'test-sleep'], 'Keep did not put the row back');
  assert.equal(fold(w), null, 'the dismissed list stayed after Keep');
});

// Bug it catches: a refused dismiss that leaves the row out of the table as if it were dismissed; a warning the scan
// dismissed already that shows in the table, or in the list without the reason the store keeps (dismissedItems' why).
test('Diff Scan: a refused Dismiss puts the row back; the scan\'s dismissed warnings show their reason', async () => {
  const w = page(scan([SLEEP], [{ ...REAL, why: 'portable here' }]));
  assert.deepEqual(ids(w), ['test-sleep']);
  assert.equal(fold(w).querySelector('summary').textContent, 'Dismissed Warnings (1)');
  assert.match(flat(fold(w)), /raw-realpath.*bin\/x\.sh:3.*Reason: portable here.*Keep/);
  w.reply = { ok: false, status: 409, text: () => Promise.resolve('conveyor: release-scan: the last diff scan holds no warning test-sleep at conveyor/tests/a.test.sh:12; nothing changed') };
  act(rows(w)[0], 'release-scan-dismiss-open').click();
  const f = rows(w)[0].querySelector('input.release-scan-why');
  f.value = 'on purpose'; f.dispatchEvent(new w.Event('input'));
  assert.equal((await sent(w, () => act(rows(w)[0], 'release-scan-dismiss').click())).length, 1);
  assert.deepEqual(ids(w), ['test-sleep'], 'a refused dismiss left the row out');
  assert.equal(rows(w)[0].querySelector('input.release-scan-why').value, 'on purpose', 'the reason typed was lost');
  assert.match(flat(view(w)), /Not done: .*holds no warning/);
  assert.equal(fold(w).querySelector('summary').textContent, 'Dismissed Warnings (1)');
});

// Bug it catches: on a phone the table kept five columns and broke an id such as test-sleep inside its word: the rows
// must carry the stacked-row classes the 700 px rules lay out (jsdom lays nothing out, so the rules are read at each
// width: cssAt), the Id a no-wrap quiet chip, and each control 44 px high.
test('Diff Scan at 390 px: the rows are stacked rows and the Id chip does not wrap', () => {
  const w = page(scan([SLEEP, REAL]), 390);
  const t = view(w).querySelector('table.release-scan-table');
  assert.ok(t, `no Diff Scan table: ${view(w).innerHTML.slice(0, 600)}`);
  const localSearch = view(w).querySelector('.vfy-search');
  key(w, w.document.body, '/');
  assert.equal(w.document.activeElement, localSearch, 'slash left Diff Scan for the Board');
  assert.equal(rows(w).length, 2);
  rows(w).forEach((r) => {
    const chip = r.querySelector('.release-scan-idcell > span');
    assert.deepEqual(chip && [...chip.classList], ['chip', 'chip-quiet', 'release-scan-id'], r.outerHTML);
    ['release-scan-kind', 'release-scan-at', 'release-scan-sum', 'release-scan-acts'].forEach((c) => assert.ok(r.querySelector(`td.${c}`), `no ${c}: ${r.outerHTML}`));
  });
  const stacked = (width) => /\.release-scan-table tr\.release-scan-row \{[^}]*display: flex;[^}]*flex-wrap: wrap;/.test(cssAt(width));
  assert.equal(stacked(390), true, 'at 390 px the rows are not stacked');
  assert.equal(stacked(1440), false, 'at 1440 px the rows are stacked');
  assert.match(cssAt(390), /\.release-scan-row > \.release-scan-at, \.release-scan-row > \.release-scan-sum, \.release-scan-row > \.release-scan-acts \{[^}]*flex-basis: 100%;/);
  assert.match(cssAt(390), /\.release-scan-btn, \.release-scan-dismissed > summary \{ min-height: 44px; \}/);
});

// Bug it catches (review E1): the Id's nowrap rule lost to `.row .chip { white-space: normal; overflow-wrap: anywhere }`,
// so the Id still broke inside its word: the sheet of each width is applied and the chip's computed style read.
for (const width of [390, 1440]) {
  test(`Diff Scan at ${width} px: the Id chip's computed style does not wrap`, () => {
    const w = page(scan([SLEEP], [{ ...REAL, why: 'portable' }]), width);
    const st = w.document.createElement('style'); st.textContent = cssAt(width); w.document.head.append(st);
    const chips = Array.from(view(w).querySelectorAll('.release-scan-id'));
    assert.equal(chips.length, 2, 'the table row and the dismissed row each have an Id chip');
    chips.forEach((c) => assert.deepEqual([w.getComputedStyle(c).whiteSpace, w.getComputedStyle(c).overflowWrap], ['nowrap', 'normal'], c.outerHTML));
  });
}

// Bug it catches (review E1): at phone width the whole table head was hidden, and with it the one check box that
// checks or clears all the rows; the column names stay hidden. The sheet of each width is applied and each one's
// computed display read up the tree.
for (const width of [390, 1440]) {
  test(`Diff Scan at ${width} px: the head's check-all box is shown`, () => {
    const w = page(scan([SLEEP, REAL]), width);
    const st = w.document.createElement('style'); st.textContent = cssAt(width); w.document.head.append(st);
    const shown = (x) => { for (let e = x; e && e !== w.document.body; e = e.parentElement) if (w.getComputedStyle(e).display === 'none') return false; return true; };
    const all = view(w).querySelector('thead input[data-act="release-scan-pick-all"]');
    assert.ok(all && shown(all), `the check-all box is hidden at ${width} px: ${all && all.closest('thead').outerHTML}`);
    const named = Array.from(view(w).querySelectorAll('thead th')).filter((th) => th.textContent === 'Kind');
    assert.equal(shown(named[0]), false, `warning cards show a Kind column heading at ${width} px`);
    const kind = view(w).querySelector('.release-scan-kind');
    assert.ok(kind && shown(kind), `the warning card's kind is hidden at ${width} px`);
  });
}

// Bug it catches (review E2, #3054): keeping the last dismissed warning put its row back with no line on what the
// warnings mean and no legend, as those went by the scan's count (0) and not by the rows the table shows.
test('Diff Scan: Keep of the only dismissed warning draws its row with the line and the legend', async () => {
  const w = page(scan([], [{ ...SLEEP, why: 'on purpose' }]));
  assert.ok(!flat(view(w)).includes(MEANS), 'the line with no warning in the table');
  await sent(w, () => act(fold(w), 'release-scan-keep').click());
  assert.deepEqual(ids(w), ['test-sleep']);
  assert.ok(flat(view(w)).includes(MEANS), `no line on what the warnings mean after Keep: ${flat(view(w)).slice(0, 600)}`);
  assert.deepEqual(legend(w), ['Pattern one of the patterns file.']);
});

// Bug it catches (review E3): the Board said it filed every warning checked, when the command left out one that a card
// filed from another tab already held: the receipt is the command's own answer.
test('Diff Scan: File a fix card says what the command filed and what it left out', async () => {
  const w = page(scan([SLEEP, REAL]));
  w.reply = TA.reply('conveyor: release-scan: filed 42 with 1 warning; already in a card, so left out: test-sleep at conveyor/tests/a.test.sh:12 (in card 41)');
  const all = view(w).querySelector('input[data-act="release-scan-pick-all"]');
  all.checked = true; all.dispatchEvent(new w.Event('change')); await settle();
  act(view(w), 'release-scan-file').click();
  assert.equal((await sent(w, () => act(view(w), 'release-scan-file').click())).length, 1);
  const said = flat(view(w));
  assert.match(said, /Filed 42 with 1 warning; already in a card, so left out: test-sleep at conveyor\/tests\/a\.test\.sh:12 \(in card 41\)/, said.slice(0, 900));
  assert.ok(!/for 2 warnings/.test(said), `the Board claims both were filed: ${said.slice(0, 900)}`);
});

// Bug it catches (review E2): Keep on a row dismissed here, after a scan of the same commit moved it to
// dismissedItems, left it under Dismissed Warnings once the command succeeded.
test('Diff Scan: Keep after a scan of the same commit lists the dismissed warning puts it back in the table', async () => {
  const w = page(scan([SLEEP, REAL]));
  act(rows(w)[0], 'release-scan-dismiss-open').click();
  const f = rows(w)[0].querySelector('input.release-scan-why');
  f.value = 'on purpose'; f.dispatchEvent(new w.Event('input'));
  assert.equal((await sent(w, () => act(rows(w)[0], 'release-scan-dismiss').click())).length, 1);
  next(w, scan([REAL], [{ ...SLEEP, why: 'on purpose' }]));
  await settle();
  assert.deepEqual(ids(w), ['raw-realpath']);
  const posts = await sent(w, () => act(fold(w), 'release-scan-keep').click());
  assert.equal(posts[0][1].action, 'release-scan-keep');
  assert.deepEqual(ids(w).sort(), ['raw-realpath', 'test-sleep'], 'Keep did not put the row back');
  assert.equal(fold(w), null, 'the kept warning stayed in the dismissed list');
});

// Bug it catches (review of #3054, F1): the page's own Dismiss won over every later scan, so after another tab's Keep
// and a new scan of the same commit (a new release-prep run) the warning stayed hidden here until a reload.
test('Diff Scan: a new scan of the same commit wins over what this page sent', async () => {
  const w = page(scan([SLEEP, REAL], [], '2026-12-07T10:00:00Z'));
  act(rows(w)[0], 'release-scan-dismiss-open').click();
  const f = rows(w)[0].querySelector('input.release-scan-why');
  f.value = 'on purpose'; f.dispatchEvent(new w.Event('input'));
  assert.equal((await sent(w, () => act(rows(w)[0], 'release-scan-dismiss').click())).length, 1);
  assert.deepEqual(ids(w), ['raw-realpath']);
  next(w, scan([REAL], [{ ...SLEEP, why: 'on purpose' }], '2026-12-07T11:00:00Z'));
  await settle();
  assert.deepEqual(ids(w), ['raw-realpath'], 'the scan that lists the dismissal showed the row');
  // Another tab kept it, and release-prep scanned the same commit again: the warning is back in its items.
  next(w, scan([SLEEP, REAL], [], '2026-12-07T12:00:00Z'));
  await settle();
  assert.deepEqual(ids(w), ['test-sleep', 'raw-realpath'], 'the page kept hiding a warning the new scan gives');
  assert.equal(fold(w), null, 'the warning the new scan gives stayed in the dismissed list');
});

// Bug it catches (review E5): a scan recorded before this page's Dismiss (or Keep), which read the store before it,
// undid the page's display once it arrived: the page dropped its marks on any new scan. A mark now holds until a
// scan's record agrees with it (the command moves the warning in the record), and then the record wins.
test('Diff Scan: a scan recorded before this page\'s Dismiss or Keep does not undo it', async () => {
  const w = page(scan([SLEEP, REAL], [], '2026-12-07T10:00:00Z'));
  act(rows(w)[0], 'release-scan-dismiss-open').click();
  const f = rows(w)[0].querySelector('input.release-scan-why');
  f.value = 'on purpose'; f.dispatchEvent(new w.Event('input'));
  assert.equal((await sent(w, () => act(rows(w)[0], 'release-scan-dismiss').click())).length, 1);
  next(w, scan([SLEEP, REAL], [], '2026-12-07T11:00:00Z'));
  await settle();
  assert.deepEqual(ids(w), ['raw-realpath'], 'the scan recorded before the dismiss showed the dismissed row again');
  next(w, scan([REAL], [{ ...SLEEP, why: 'on purpose' }], '2026-12-07T11:00:00Z'));
  await settle();
  assert.deepEqual(ids(w), ['raw-realpath']);
  // Another tab kept it: the record the page agreed with now wins over the page's old Dismiss.
  next(w, scan([REAL, SLEEP], [], '2026-12-07T11:00:00Z'));
  await settle();
  assert.deepEqual(ids(w), ['raw-realpath', 'test-sleep'], 'the page kept hiding a warning another tab kept');
  // Keep: a scan recorded before it, still listing the warning dismissed, leaves it in the table.
  const k = page(scan([REAL], [{ ...SLEEP, why: 'on purpose' }], '2026-12-07T10:00:00Z'));
  assert.equal((await sent(k, () => act(fold(k), 'release-scan-keep').click())).length, 1);
  next(k, scan([REAL], [{ ...SLEEP, why: 'on purpose' }], '2026-12-07T11:00:00Z'));
  await settle();
  assert.deepEqual(ids(k).sort(), ['raw-realpath', 'test-sleep'], 'the scan recorded before the keep hid the kept row');
  assert.equal(fold(k), null);
});

// The snapshot of scan(items, gone) whose record has the rev rev (each dismiss, keep or scan writes a new one).
const atRev = (rev, items, gone = []) => { const d = scan(items, gone); d.panels.release.data.records[0].release.patternWarnings.rev = rev; return d; };
// Bug it catches (self-heals entry h27342e18a7a2): Keep, clicked from the dismissed list before a refresh, on the record
// from before this page's Dismiss agreed with that record and dropped its mark; the next snapshot, read between the
// Dismiss and the Keep, then hid the kept warning again until a later one. Each answer names the rev its write gave the
// record, as the command's does: the case fails when the page does not take the Keep's rev from its answer (review E8).
const answer = (rev) => TA.reply(`conveyor: release-scan: done (the run's record: rev ${rev})`);
test('Diff Scan: a snapshot read between this page\'s Dismiss and Keep does not hide the kept warning', async () => {
  const w = page(atRev(1, [SLEEP, REAL]));
  act(rows(w)[0], 'release-scan-dismiss-open').click();
  const f = rows(w)[0].querySelector('input.release-scan-why');
  f.value = 'on purpose'; f.dispatchEvent(new w.Event('input'));
  w.reply = answer(2);
  assert.equal((await sent(w, () => act(rows(w)[0], 'release-scan-dismiss').click())).length, 1);
  w.reply = answer(3);
  assert.equal((await sent(w, () => act(fold(w), 'release-scan-keep').click())).length, 1);
  assert.deepEqual(ids(w).sort(), ['raw-realpath', 'test-sleep'], 'Keep did not put the row back');
  next(w, atRev(2, [REAL], [{ ...SLEEP, why: 'on purpose' }]));  // the Dismiss's record, read before the Keep's write
  await settle();
  assert.deepEqual(ids(w).sort(), ['raw-realpath', 'test-sleep'], 'the record of the Dismiss hid the kept warning');
  next(w, atRev(3, [REAL, SLEEP]));  // the Keep's record
  await settle();
  // Another tab dismissed it since: the page holds no mark past its own Keep's record, so the store wins.
  next(w, atRev(4, [REAL], [{ ...SLEEP, why: 'again' }]));
  await settle();
  assert.deepEqual(ids(w), ['raw-realpath'], 'the page kept its mark past the record of its own Keep');
});

// Bug it catches (self-heals entry h351b0aaf5965): Dismiss at rev 1, then Keep before rev 2 arrives whose HTTP 200
// body is lost. Redrawing against rev 1 dropped the Keep mark, so rev 2 moved the warning back to the dismissed list.
test('Diff Scan: Keep with a lost HTTP 200 body still holds across rev 1 and Dismiss rev 2', async () => {
  const w = page(atRev(1, [SLEEP, REAL]));
  act(rows(w)[0], 'release-scan-dismiss-open').click();
  const f = rows(w)[0].querySelector('input.release-scan-why');
  f.value = 'on purpose'; f.dispatchEvent(new w.Event('input'));
  w.reply = answer(2);
  assert.equal((await sent(w, () => act(rows(w)[0], 'release-scan-dismiss').click())).length, 1);
  w.reply = { ok: true, status: 200, text: () => Promise.reject(new Error('stream cut')) };
  assert.equal((await sent(w, () => act(fold(w), 'release-scan-keep').click())).length, 1);
  assert.deepEqual(ids(w).sort(), ['raw-realpath', 'test-sleep'], 'Keep did not show the warning');
  next(w, atRev(2, [REAL], [{ ...SLEEP, why: 'on purpose' }]));
  await settle();
  assert.deepEqual(ids(w).sort(), ['raw-realpath', 'test-sleep'], 'Dismiss rev 2 hid the kept warning after Keep lost its reply body');
  next(w, atRev(3, [REAL, SLEEP]));
  await settle();
  next(w, atRev(4, [REAL], [{ ...SLEEP, why: 'again' }]));
  await settle();
  assert.deepEqual(ids(w), ['raw-realpath'], 'the Keep mark outlived rev 3');
});

// Bug it catches (self-heals entry h18c4f8c270fd): a duplicate Dismiss refused after Keep was clicked while Dismiss
// was pending ran mark()'s undo and deleted Keep's mark (and reopened the reason field), so a stale snapshot hid it.
test('Diff Scan: a refused Dismiss does not erase a newer Keep mark', async () => {
  const w = page(atRev(1, [SLEEP, REAL]));
  act(rows(w)[0], 'release-scan-dismiss-open').click();
  const f = rows(w)[0].querySelector('input.release-scan-why');
  f.value = 'on purpose'; f.dispatchEvent(new w.Event('input'));
  let endDismiss, endKeep;
  w.reply = new Promise((r) => { endDismiss = r; });
  act(rows(w)[0], 'release-scan-dismiss').click();
  await settle();
  w.reply = new Promise((r) => { endKeep = r; });
  act(fold(w), 'release-scan-keep').click();
  await settle();
  endDismiss({ ok: false, status: 400, text: () => Promise.resolve('already dismissed') });
  await settle(); await settle();
  endKeep(answer(3));
  await settle(); await settle();
  next(w, atRev(2, [REAL], [{ ...SLEEP, why: 'other tab' }]));
  await settle();
  assert.deepEqual(ids(w).sort(), ['raw-realpath', 'test-sleep'], 'refused Dismiss erased Keep mark and let stale rev 2 hide the warning');
  assert.equal(view(w).querySelector('input.release-scan-why'), null, 'refused Dismiss reopened the reason field after Keep superseded it');
  // When Keep is also refused after Dismiss was refused, undo skips the undone Dismiss mark instead of restoring it.
  const w2 = page(atRev(1, [SLEEP, REAL]));
  act(rows(w2)[0], 'release-scan-dismiss-open').click();
  const f2 = rows(w2)[0].querySelector('input.release-scan-why');
  f2.value = 'on purpose'; f2.dispatchEvent(new w2.Event('input'));
  let endD2, endK2;
  w2.reply = new Promise((r) => { endD2 = r; });
  act(rows(w2)[0], 'release-scan-dismiss').click();
  await settle();
  w2.reply = new Promise((r) => { endK2 = r; });
  act(fold(w2), 'release-scan-keep').click();
  await settle();
  endD2({ ok: false, status: 400, text: () => Promise.resolve('already dismissed') });
  await settle(); await settle();
  endK2({ ok: false, status: 400, text: () => Promise.resolve('not dismissed') });
  await settle(); await settle();
  assert.deepEqual(ids(w2).sort(), ['raw-realpath', 'test-sleep'], 'refused Keep restored the already-refused Dismiss mark');
});

// Bug it catches (review E7): the connection dropped while the answer's words came, so the mark waited for an answer
// for good, and a later record (another tab's Keep) never showed the warning back in this tab until a reload.
test('Diff Scan: a Dismiss whose answer\'s words are lost does not hold the page\'s mark for good', async () => {
  const w = page(atRev(1, [SLEEP, REAL]));
  act(rows(w)[0], 'release-scan-dismiss-open').click();
  const f = rows(w)[0].querySelector('input.release-scan-why');
  f.value = 'on purpose'; f.dispatchEvent(new w.Event('input'));
  w.reply = { ok: true, status: 200, text: () => Promise.reject(new Error('the connection dropped')) };
  assert.equal((await sent(w, () => act(rows(w)[0], 'release-scan-dismiss').click())).length, 1);
  assert.deepEqual(ids(w), ['raw-realpath']);
  next(w, atRev(3, [SLEEP, REAL]));  // another tab kept it since
  await settle();
  assert.deepEqual(ids(w).sort(), ['raw-realpath', 'test-sleep'], 'the mark of the lost answer hid a warning another tab kept');
});

// Bug it catches (self-heals entry h1033b43113e7): after `release`, whose run record keeps no diff scan, the row said
// "No diff scan yet" though release-prep had scanned before it.
test('Diff Scan: after a release run the row names that run, not "No diff scan yet"', () => {
  const d = TA.snap(), rec = d.panels.release.data.records[0];
  rec.release.patternWarnings = null;
  rec.suites = [{ kind: 'release', step: 'release', version: '1.3.0', since: '2026-12-07T10:00:00Z', patternWarnings: null }];
  const t = flat(view(page(d)));
  assert.ok(!t.includes('No diff scan yet'), `the row says no scan ran: ${t}`);
  assert.match(t, /release 1\.3\.0/, `the row does not name the release run: ${t}`);
});

// Bug it catches (review E4): a scan of the same commit from a new tag kept an open Dismiss form open, whose reason,
// typed for the line the old tag had, was then sent with the new tag, so the command saved it against another line.
test('Diff Scan: a scan from another tag closes an open Dismiss form', async () => {
  const w = page(scan([SLEEP], [], '2026-12-07T10:00:00Z', 'v1.0.0'));
  act(rows(w)[0], 'release-scan-dismiss-open').click();
  const f = rows(w)[0].querySelector('input.release-scan-why');
  f.value = 'for the old line'; f.dispatchEvent(new w.Event('input'));
  next(w, scan([SLEEP], [], '2026-12-07T11:00:00Z', 'v1.0.1'));
  await settle();
  assert.equal(rows(w)[0].querySelector('input.release-scan-why'), null, 'the form of the scan from v1.0.0 stayed open');
  act(rows(w)[0], 'release-scan-dismiss-open').click();
  assert.equal(rows(w)[0].querySelector('input.release-scan-why').value, '', 'the old reason carried over to the new scan');
});

// Bug it catches (review E4): a dismissed warning's reason drawn as raw text, not by the Board's text formatter, so a
// code span in it showed its backticks.
test('Diff Scan: a dismissed reason is drawn by the Board\'s text formatter', () => {
  const w = page(scan([SLEEP], [{ ...REAL, why: 'waits for `waitpid`' }]));
  const reason = fold(w).querySelector('.release-scan-reason');
  assert.ok(reason && !reason.textContent.includes('`'), `the backticks show: ${reason && reason.outerHTML}`);
  assert.equal(reason.querySelector('code') && reason.querySelector('code').textContent, 'waitpid', reason.outerHTML);
});

const MEANS = 'These warnings do not stop a release. File a fix card for the real ones and dismiss the false ones.';
const heads = (w) => Array.from(view(w).querySelectorAll('table.release-scan-table th')).map((x) => x.textContent);
const legend = (w) => Array.from(view(w).querySelectorAll('.release-scan-legend > li')).map(flat);
// Bug it catches (#3054): a view of warnings with no line on what they mean, a legend of every kind (or of none) in place
// of the kinds the table holds, in other words than lib/relscan.sh's; a row with no check box or no Dismiss; an empty
// Severity column when no warning has a severity, or no dash in a row with none when one does; the line on no warnings.
test('Diff Scan: the "do not stop a release" line, the legend of the kinds present, a check box and Dismiss on each row', () => {
  const w = page(scan([SLEEP, REAL]));
  assert.ok(flat(view(w)).includes(MEANS), `no line on what the warnings mean: ${flat(view(w)).slice(0, 600)}`);
  assert.deepEqual(legend(w), ['Trap a pattern built into commitaudit.py.', 'Pattern one of the patterns file.']);
  assert.equal(view(w).querySelector('.vfy-search').placeholder, 'Filter warnings (/)');
  // A grey legend or plain row loses the warning kind's colour.
  for (const selector of ['.release-scan-legend .chip', '.release-scan-kind .chip']) {
    assert.deepEqual(Array.from(view(w).querySelectorAll(selector), (c) => [c.textContent, c.classList[1]]).sort(),
      [['Pattern', 'chip-info'], ['Trap', 'chip-bad']]);
  }
  rows(w).forEach((r) => {
    const box = r.querySelector('label.sh-pick > input[type="checkbox"][data-act="release-scan-pick"]');
    assert.ok(box, `no check box: ${r.outerHTML}`);
    assert.ok(act(r, 'release-scan-dismiss-open'), `no Dismiss: ${r.outerHTML}`);
  });
  assert.ok(view(w).querySelector('thead label.sh-pick > input[data-act="release-scan-pick-all"]'), 'no check box in the table head');
  assert.ok(!heads(w).includes('Severity'), `a Severity column with no severity: ${heads(w)}`);
  assert.equal(view(w).querySelector('.release-scan-sev'), null, 'a severity cell with no severity');
});

// Bug it catches (#3054): a legend of every kind in place of those the table holds; no Severity column when a warning
// has one, or a blank in place of the dash in a row with none.
test('Diff Scan: with a severity, the Severity column and a dash in a row with none', () => {
  // Cascade must remain informational even if the scan supplies a line and id.
  const casc = { kind: 'cascade', id: 'burst', severity: 'P1', file: 'bin/y.sh', line: 12, summary: 'findings in a burst' };
  const w = page(scan([SLEEP, casc]));
  assert.deepEqual(legend(w), ['Pattern one of the patterns file.', 'Cascade a file whose review findings came in a burst.']);
  assert.ok(heads(w).includes('Severity'), `no Severity column with a severity: ${heads(w)}`);
  assert.deepEqual(rows(w).map((r) => r.querySelector('.release-scan-sev').textContent), ['—', 'P1']);
  assert.equal(rows(w)[1].querySelector('input[type=checkbox]'), null);
  assert.doesNotMatch(rows(w)[1].textContent, /Dismiss/);
});

// Bug it catches (#3054): the line on what the warnings mean drawn for a scan with no warning.
test('Diff Scan: no "do not stop a release" line with no warning', () => {
  assert.ok(!flat(view(page(scan([])))).includes(MEANS), 'the line with no warning');
});

// Bug it catches (self-heals entry hf6be0bfe0ecb): with every kept row dismissed and more warnings than the scan
// keeps, the row said "1 more not shown here" without the line that warnings do not stop a release.
test('Diff Scan: the "do not stop a release" line stays while warnings not shown remain', () => {
  const d = scan([], [{ ...SLEEP, why: 'x' }]);
  d.panels.release.data.records[0].release.patternWarnings.count = 1;
  const t = flat(view(page(d)));
  assert.match(t, /1 more not shown here/);
  assert.ok(t.includes(MEANS), `no "do not stop a release" line with a warning not shown: ${t}`);
});

test('Active Warnings clears the kind filter without losing the search', () => {
  const w = page(scan([SLEEP, REAL, { ...REAL, file: 'conveyor/tests/b.test.sh' }]));
  TA.type(view(w).querySelector('.vfy-search'), 'conveyor/tests');
  const pick = (selector, label) => [...view(w).querySelectorAll(selector)].find((b) => b.textContent.startsWith(label)).click();
  pick('.vfy-tab-pill', 'Pattern');
  assert.deepEqual(ids(w), ['test-sleep']);
  pick('.vfy-kpi', 'Active Warnings');
  assert.deepEqual(ids(w), ['test-sleep', 'raw-realpath']);
});

test('Diff Scan pages warnings without excluding the next page from Select all visible', () => {
  const w = page(scan(Array.from({ length: 51 }, (_, i) => ({ ...SLEEP, line: i + 1 }))));
  assert.equal(rows(w).length, 50);
  view(w).querySelector('.vfy-selbar button').click();
  assert.equal(view(w).querySelector('.sh-bar-n').textContent, '51 selected');
  act(view(w), 'list-more').click();
  assert.equal(rows(w).length, 51);
  assert.ok(act(rows(w)[50], 'release-scan-pick').checked);
});

test('Diff Scan bulk picks skip filed warnings, invert only matches and keep hidden picks in the dock', () => {
  const w = page(scan([SLEEP, { ...REAL, severity: 'P1' }, { ...REAL, line: 8, filed: 42 }]));
  const bar = () => view(w).querySelector('.vfy-selbar');
  assert.equal(bar().firstChild.textContent, 'Select all visible (2)');
  bar().firstChild.click();
  TA.type(view(w).querySelector('.vfy-search'), 'REALPATH');
  assert.equal(rows(w).length, 2);
  assert.ok(rows(w)[0].matches('.vfy-card.sev-P1'));
  bar().children[1].click();
  assert.equal(view(w).querySelector('.vfy-dock .sh-bar-n').textContent, '1 selected');
  act(view(w), 'release-scan-reset').click();
  assert.equal(rows(w).length, 3);
  [...view(w).querySelectorAll('.rules-tog')].find((b) => b.textContent === 'Pattern 1').click();
  assert.deepEqual(ids(w), ['test-sleep']);
  assert.ok(act(rows(w)[0], 'release-scan-pick').checked);
  bar().querySelectorAll('button')[2].click();
  assert.equal(view(w).querySelector('.vfy-dock'), null);
});

test('Diff Scan files the hidden selection and leaves out a warning filed during the search', async () => {
  const w = page(scan([SLEEP, REAL]));
  view(w).querySelector('.vfy-selbar button').click();
  TA.type(view(w).querySelector('.vfy-search'), 'realpath');
  next(w, scan([SLEEP, { ...REAL, filed: 42 }]));
  await settle();
  const posts = await sent(w, () => {
    act(view(w), 'release-scan-file').click();
    act(view(w), 'release-scan-file').click();
  });
  assert.deepEqual(posts.map(([, body]) => body.args), [['test-sleep:conveyor/tests/a.test.sh:12']]);
});

// Bug it catches (#3054): no bar or a wrong count with rows checked; File a fix card that files on the first click
// (it spends a card), sends nothing on the second, sends another action or not both warnings; a filed warning with a
// check box (it would go in a second card) or without the chip of its card.
test('Diff Scan: two rows checked show "2 selected"; File a fix card sends release-scan-file on the second click', async () => {
  const w = page(scan([SLEEP, REAL, { ...SLEEP, line: 40, filed: 'c20261207T1-sample-3' }]));
  const pick = (r) => r.querySelector('input[data-act="release-scan-pick"]');
  assert.equal(pick(rows(w)[2]), null, `a filed warning has a check box: ${rows(w)[2].outerHTML}`);
  const chip = rows(w)[2].querySelector('.release-scan-filed');
  assert.equal(chip && chip.textContent, 'in card c20261207T1-sample-3', rows(w)[2].outerHTML);
  assert.equal(view(w).querySelector('.sh-bar'), null, 'a bar with nothing checked');
  for (const i of [0, 1]) { const b = pick(rows(w)[i]); b.checked = true; b.dispatchEvent(new w.Event('change')); await settle(); }
  const bar = view(w).querySelector('.sh-bar');
  assert.ok(bar, `no bar with two rows checked: ${view(w).innerHTML.slice(0, 600)}`);
  assert.equal(bar.querySelector('.sh-bar-n').textContent, '2 selected');
  const file = act(bar, 'release-scan-file');
  assert.ok(file.classList.contains('btn-primary') && act(bar, 'release-scan-clear'), bar.outerHTML);
  assert.deepEqual(await sent(w, () => act(view(w), 'release-scan-file').click()), [], 'the first click sent');
  assert.equal(act(view(w), 'release-scan-file').textContent, 'Click again to file 1 fix card');
  const posts = await sent(w, () => act(view(w), 'release-scan-file').click());
  assert.deepEqual(posts, [['control', { action: 'release-scan-file', args: ['test-sleep:conveyor/tests/a.test.sh:12', 'raw-realpath:bin/x.sh:3'], repo: 'sample' }]]);
  assert.equal(view(w).querySelector('.sh-bar'), null, 'the bar stayed after the card was filed');
});

// Bug it catches: the head's check box that checks only one row, or clears none; Clear that leaves the rows checked.
test('Diff Scan: the head check box checks and clears all rows; Clear clears them', async () => {
  const w = page(scan([SLEEP, REAL]));
  const all = () => view(w).querySelector('input[data-act="release-scan-pick-all"]');
  all().checked = true; all().dispatchEvent(new w.Event('change')); await settle();
  assert.equal(view(w).querySelector('.sh-bar-n').textContent, '2 selected');
  all().checked = false; all().dispatchEvent(new w.Event('change')); await settle();
  assert.equal(view(w).querySelector('.sh-bar'), null, 'the head check box cleared no row');
  all().checked = true; all().dispatchEvent(new w.Event('change')); await settle();
  act(view(w), 'release-scan-clear').click(); await settle();
  assert.equal(view(w).querySelector('.sh-bar'), null, 'Clear left rows checked');
});

// Bug it catches (D5): Release scan Dismiss, Keep, and File a fix card lacked shared ACT_FEEDBACK progress/result
// toasts, failed to show refusal reasons once beside Try again, or re-armed instead of retrying directly.
test('Diff Scan: Dismiss, Keep, and File a fix card show shared feedback, restore on refusal, and retry directly', async () => {
  const w = page(scan([SLEEP], [{ ...REAL, why: 'portable' }]));
  let resolveReq;
  w.fetch = async (url, init) => {
    w.posts.push({ url, body: JSON.parse(init.body) });
    return new Promise((resolve) => { resolveReq = resolve; });
  };
  // Dismiss: optimistic row move shows toast progress, refusal restores row/reason with Try again, retry succeeds.
  act(rows(w)[0], 'release-scan-dismiss-open').click();
  const f = rows(w)[0].querySelector('input.release-scan-why');
  f.value = 'false hit'; f.dispatchEvent(new w.Event('input'));
  act(rows(w)[0], 'release-scan-dismiss').click();
  await settle();
  assert.match(w.document.querySelector('#toast-stack').textContent, /Dismissing/);
  assert.doesNotMatch(flat(view(w)), /Sending…/);
  resolveReq({ ok: false, status: 409, text: async () => 'scan changed' });
  await settle(); await settle();
  assert.equal(act(rows(w)[0], 'release-scan-dismiss').textContent, 'Try again');
  assert.match(rows(w)[0].querySelector('.af-why').textContent, /Not done: scan changed/);
  assert.equal(w.document.querySelectorAll('#toast-stack .toast.bad').length, 0, 'no duplicate error toast while live Try again is in view (E3)');
  w.posts.length = 0;
  w.fetch = async (url, init) => {
    w.posts.push({ url, body: JSON.parse(init.body) });
    return { ok: true, status: 200, text: async () => 'ok' };
  };
  act(rows(w)[0], 'release-scan-dismiss').click();
  await settle(); await settle();
  assert.equal(w.posts.length, 1, 'Try again retried directly without re-arming');
  assert.match(w.document.querySelector('#toast-stack').textContent, /Dismissed/);

  // Keep: refusal restores row in Dismissed Warnings with Try again.
  w.fetch = async (url, init) => {
    w.posts.push({ url, body: JSON.parse(init.body) });
    return new Promise((resolve) => { resolveReq = resolve; });
  };
  act(fold(w), 'release-scan-keep').click();
  await settle();
  assert.match(w.document.querySelector('#toast-stack').textContent, /Keeping/);
  resolveReq({ ok: false, status: 409, text: async () => 'keep refused' });
  await settle(); await settle();
  assert.equal(act(fold(w), 'release-scan-keep').textContent, 'Try again');
  assert.match(fold(w).querySelector('.af-why').textContent, /Not done: keep refused/);
  assert.equal(w.document.querySelectorAll('#toast-stack .toast.bad').length, 0, 'no duplicate Keep error toast while live Try again is in view (E3)');

  // File a fix card: refusal restores selection bar with Try again, and retry sends directly.
  const w2 = page(scan([SLEEP, REAL]));
  const pick = w2.document.querySelector('input[data-act="release-scan-pick"]');
  pick.checked = true; pick.dispatchEvent(new w2.Event('change')); await settle();
  w2.fetch = async (url, init) => {
    w2.posts.push({ url, body: JSON.parse(init.body) });
    return new Promise((resolve) => { resolveReq = resolve; });
  };
  act(view(w2), 'release-scan-file').click();
  act(view(w2), 'release-scan-file').click();
  await settle();
  assert.match(w2.document.querySelector('#toast-stack').textContent, /Filing/);
  resolveReq({ ok: false, status: 500, text: async () => 'github down' });
  await settle(); await settle();
  const bar = view(w2).querySelector('.sh-bar');
  assert.ok(bar, 'refusal restored selection bar');
  assert.equal(act(bar, 'release-scan-file').textContent, 'Try again');
  assert.match(bar.querySelector('.af-why').textContent, /Not done: github down/);
  assert.equal(w2.document.querySelectorAll('#toast-stack .toast.bad').length, 0, 'no duplicate File error toast while live Try again is in view (E3)');
  w2.posts.length = 0;
  w2.fetch = async (url, init) => {
    w2.posts.push({ url, body: JSON.parse(init.body) });
    return { ok: true, status: 200, text: async () => 'conveyor: release-scan: filed 99 with 1 warning' };
  };
  act(bar, 'release-scan-file').click();
  await settle(); await settle();
  assert.equal(w2.posts.length, 1, 'Try again filed directly without re-arming');
  assert.match(w2.document.querySelector('#toast-stack').textContent, /Filed/);
});

// Bug it catches (E11, E12): under All projects with currentRepo() === 'sample', another project's Diff Scan buttons
// skipped painting Try again + reason, and changing checkboxes after a refused File bypassed the two-click guard.
test('Diff Scan: other-repo actions paint refusals under All projects and changing picks clears failed File state', async () => {
  const d = scan([SLEEP]);
  const otherRec = structuredClone(d.panels.release.data.records[0]);
  otherRec.repo = 'other';
  otherRec.release.patternWarnings = { sha: SHA, baseTag: 'v1.2.0', count: 2, items: [SLEEP, REAL],
    dismissed: 1, dismissedItems: [{ ...REAL, line: 9, why: 'portable' }], dismissError: null, error: null };
  d.panels.release.data.records.push(otherRec);
  const w = page(d);
  assert.equal(w.CT_OVERLAYS.currentRepo(), 'sample');
  w.fetch = async (url, init) => {
    w.posts.push({ url, body: JSON.parse(init.body) });
    return { ok: false, status: 409, text: async () => 'other refused' };
  };
  const otherCard = () => Array.from(view(w).querySelectorAll('ul.rows > li'))[1];
  const otherRow = () => otherCard().querySelector('.release-scan-row');
  const otherFold = () => otherCard().querySelector('details.release-scan-dismissed');
  const otherBar = () => Array.from(view(w).querySelectorAll('.sh-bar')).find((b) => b.textContent.includes('other'));
  // Dismiss refusal on repo 'other' paints inline Try again + reason (E11).
  act(otherRow(), 'release-scan-dismiss-open').click();
  const why = otherRow().querySelector('input.release-scan-why');
  why.value = 'false hit'; why.dispatchEvent(new w.Event('input'));
  act(otherRow(), 'release-scan-dismiss').click();
  await settle(); await settle();
  assert.equal(act(otherRow(), 'release-scan-dismiss').textContent, 'Try again');
  assert.match(otherRow().querySelector('.af-why').textContent, /other refused/);
  // Keep refusal on repo 'other' paints inline Try again + reason (E11).
  act(otherFold(), 'release-scan-keep').click();
  await settle(); await settle();
  assert.equal(act(otherFold(), 'release-scan-keep').textContent, 'Try again');
  assert.match(otherFold().querySelector('.af-why').textContent, /other refused/);
  // File a fix card refusal on warning A paints Try again on repo 'other' (E11), then changing selection clears it (E12).
  const otherPicks = () => Array.from(otherCard().querySelectorAll('input[data-act="release-scan-pick"]'));
  otherPicks()[0].checked = true; otherPicks()[0].dispatchEvent(new w.Event('change')); await settle();
  act(otherBar(), 'release-scan-file').click();
  act(otherBar(), 'release-scan-file').click();
  await settle(); await settle();
  assert.equal(act(otherBar(), 'release-scan-file').textContent, 'Try again');
  assert.match(otherBar().querySelector('.af-why').textContent, /other refused/);
  // Uncheck A and check B: clears failed File feedback and re-arms the two-click spend guard (E12).
  otherPicks()[0].checked = false; otherPicks()[0].dispatchEvent(new w.Event('change')); await settle();
  otherPicks()[1].checked = true; otherPicks()[1].dispatchEvent(new w.Event('change')); await settle();
  assert.equal(w.ACT_FEEDBACK.stateOf('release-scan:other:file:all'), null, 'selection change clears failed File state');
  assert.equal(act(otherBar(), 'release-scan-file').textContent, 'File a fix card');
  w.posts.length = 0;
  act(otherBar(), 'release-scan-file').click();
  await settle();
  assert.equal(w.posts.length, 0, 'first click after selection change only arms spend guard');
});

// Bug it catches (F1): Diff Scan dismiss/keep/fileCard called ACT_FEEDBACK.sync(document) instead of syncing only
// the Diff Scan panel, repainting Needs you's disabled Run 0 Safe Recommended (taken 5xx failure) as enabled Try again.
test('Diff Scan Dismiss, Keep, and File a fix card do not sync ACT_FEEDBACK across the whole document', async () => {
  const d = scan([SLEEP, REAL], [{ ...REAL, line: 9, why: 'portable' }]);
  const cards = d.panels.needs.data.cards.blocked;
  cards.length = 0;
  cards.push({
    repo: 'sample', since: d.updatedAt, issue: 31, card: 'c4-31', title: 'Card 31',
    triage: { safe: true, recommended: { action: 'shut', args: ['c4-31'] } },
  });
  const w = v2({ query: '?tab=tests&view=diffscan', open: ['needs'] });
  deliver(w, d);
  await settle();
  w.fetch = async (url, init) => {
    const body = JSON.parse(init.body);
    w.posts.push({ url, body });
    if (body.action === 'shut') {
      return { ok: false, status: 500, text: async () => 'done, but ruling NOT logged' };
    }
    return { ok: true, status: 200, text: async () => 'ok' };
  };
  const runSafe = () => w.document.querySelector('#btn-run-safe');
  runSafe().click();
  await settle(); await settle();
  assert.equal(runSafe().disabled, true, 'taken 5xx leaves Run 0 Safe Recommended disabled');
  assert.equal(runSafe().textContent, 'Run 0 Safe Recommended');
  const docSyncs = [];
  const origSync = w.ACT_FEEDBACK.sync;
  w.ACT_FEEDBACK.sync = function (root) {
    if (root === w.document) docSyncs.push(root);
    return origSync.call(this, root);
  };
  try {
    // Dismiss
    act(rows(w)[0], 'release-scan-dismiss-open').click();
    const f = rows(w)[0].querySelector('input.release-scan-why');
    f.value = 'false hit'; f.dispatchEvent(new w.Event('input'));
    act(rows(w)[0], 'release-scan-dismiss').click();
    await settle(); await settle();
    assert.equal(runSafe().disabled, true, 'Dismiss must not re-enable #btn-run-safe');
    assert.equal(runSafe().textContent, 'Run 0 Safe Recommended', 'Dismiss must not relabel #btn-run-safe');
    // Keep
    act(fold(w), 'release-scan-keep').click();
    await settle(); await settle();
    assert.equal(runSafe().disabled, true, 'Keep must not re-enable #btn-run-safe');
    assert.equal(runSafe().textContent, 'Run 0 Safe Recommended', 'Keep must not relabel #btn-run-safe');
    // File a fix card
    const pick = view(w).querySelector('input[data-act="release-scan-pick"]');
    pick.checked = true; pick.dispatchEvent(new w.Event('change')); await settle();
    act(view(w), 'release-scan-file').click();
    act(view(w), 'release-scan-file').click();
    await settle(); await settle();
    assert.equal(runSafe().disabled, true, 'File a fix card must not re-enable #btn-run-safe');
    assert.equal(runSafe().textContent, 'Run 0 Safe Recommended', 'File a fix card must not relabel #btn-run-safe');
    assert.equal(docSyncs.length, 0, 'Diff Scan actions must not call ACT_FEEDBACK.sync(document)');
  } finally {
    w.ACT_FEEDBACK.sync = origSync;
  }
});

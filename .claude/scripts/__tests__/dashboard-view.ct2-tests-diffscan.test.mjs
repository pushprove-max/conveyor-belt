// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Diff Scan view (index.html, parts/release-scan.js): each warning's Dismiss, which asks a reason
// and sends release-scan-dismiss, the "N dismissed ›" list with each reason and Keep (release-scan-keep), and the
// phone layout (stacked rows, the Id a no-wrap chip). The nightly chip at its head: ct2-tests-nightly-noscan.
// Shared setup: dashboard-view.helpers.mjs (TA.snap(): the Tests part) and dashboard-view.ct2-helpers.mjs (index.html).
import assert from 'node:assert/strict';
import { deliver, next, settle, cases, panel, cssAt, act, TA } from './dashboard-view.helpers.mjs';
import { v2, flat } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const SLEEP = { kind: 'pattern', id: 'test-sleep', severity: null, file: 'conveyor/tests/a.test.sh', line: 12, summary: 'sleep 2 in a test file' };
const REAL = { kind: 'trap', id: 'raw-realpath', severity: null, file: 'bin/x.sh', line: 3, summary: 'realpath in a shell script' };
// The snapshot whose project (sample) has a diff scan with the warnings items and the dismissed ones gone.
function scan(items, gone = []) {
  const d = TA.snap();
  d.panels.release.data.records[0].release.patternWarnings = { sha: 'c'.repeat(40), baseTag: 'v1.2.0', count: items.length, items,
    dismissed: gone.length, dismissedItems: gone, dismissError: null, error: null };
  return d;
}
function page(d, width = 1440) {
  const w = v2({ query: '?tab=tests&view=diffscan', width });
  deliver(w, d);
  return w;
}
const view = (w) => panel(w, 'release-diffscan');
const rows = (w) => Array.from(view(w).querySelectorAll('tr.release-scan-row'));
const ids = (w) => rows(w).map((r) => r.querySelector('.release-scan-id').textContent);
const sent = async (w, fn) => { fn(); await settle(); await settle(); return w.posts.splice(0).map((p) => [p.url, p.body]); };
const fold = (w) => view(w).querySelector('details.release-scan-dismissed');

// Bug it catches: Dismiss that sends with no reason (the host refuses it, or a warning is dismissed with no why); one
// that sends another action, or drops the id, file, line or reason; a row that stays in the table once it is sent;
// no "1 dismissed ›" list, or one without the reason or Keep; a Keep that sends nothing or leaves the row out.
test('Diff Scan: Dismiss asks a reason, sends release-scan-dismiss, and the row moves to "1 dismissed" with Keep', async () => {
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
  assert.deepEqual(posts, [['control', { action: 'release-scan-dismiss', args: ['test-sleep', 'conveyor/tests/a.test.sh', '12', '--why', 'it waits on purpose'], repo: 'sample' }]]);
  assert.deepEqual(ids(w), ['raw-realpath'], 'the dismissed row stayed in the table');
  const det = fold(w);
  assert.ok(det, `no dismissed list: ${view(w).innerHTML.slice(0, 800)}`);
  assert.equal(det.querySelector('summary').textContent, '1 dismissed ›');
  const li = det.querySelector('li.release-scan-gone');
  assert.match(flat(li), /test-sleep.*conveyor\/tests\/a\.test\.sh:12.*Reason: it waits on purpose/);
  const keep = act(li, 'release-scan-keep');
  assert.ok(keep && keep.textContent === 'Keep', `no Keep: ${li.outerHTML}`);
  assert.deepEqual(await sent(w, () => keep.click()), [['control', { action: 'release-scan-keep', args: ['test-sleep', 'conveyor/tests/a.test.sh', '12'], repo: 'sample' }]]);
  assert.deepEqual(ids(w).sort(), ['raw-realpath', 'test-sleep'], 'Keep did not put the row back');
  assert.equal(fold(w), null, 'the dismissed list stayed after Keep');
});

// Bug it catches: a refused dismiss that leaves the row out of the table as if it were dismissed; a warning the scan
// dismissed already that shows in the table, or in the list without the reason the store keeps (dismissedItems' why).
test('Diff Scan: a refused Dismiss puts the row back; the scan\'s dismissed warnings show their reason', async () => {
  const w = page(scan([SLEEP], [{ ...REAL, why: 'portable here' }]));
  assert.deepEqual(ids(w), ['test-sleep']);
  assert.equal(fold(w).querySelector('summary').textContent, '1 dismissed ›');
  assert.match(flat(fold(w)), /raw-realpath.*bin\/x\.sh:3.*Reason: portable here.*Keep/);
  w.reply = { ok: false, status: 409, text: () => Promise.resolve('conveyor: release-scan: the last diff scan holds no warning test-sleep at conveyor/tests/a.test.sh:12; nothing changed') };
  act(rows(w)[0], 'release-scan-dismiss-open').click();
  const f = rows(w)[0].querySelector('input.release-scan-why');
  f.value = 'on purpose'; f.dispatchEvent(new w.Event('input'));
  assert.equal((await sent(w, () => act(rows(w)[0], 'release-scan-dismiss').click())).length, 1);
  assert.deepEqual(ids(w), ['test-sleep'], 'a refused dismiss left the row out');
  assert.equal(rows(w)[0].querySelector('input.release-scan-why').value, 'on purpose', 'the reason typed was lost');
  assert.match(flat(view(w)), /Not done: .*holds no warning/);
  assert.equal(fold(w).querySelector('summary').textContent, '1 dismissed ›');
});

// Bug it catches: on a phone the table kept five columns and broke an id such as test-sleep inside its word: the rows
// must carry the stacked-row classes the 700 px rules lay out (jsdom lays nothing out, so the rules are read at each
// width: cssAt), the Id a no-wrap quiet chip, and each control 44 px high.
test('Diff Scan at 390 px: the rows are stacked rows and the Id chip does not wrap', () => {
  const w = page(scan([SLEEP, REAL]), 390);
  const t = view(w).querySelector('table.release-scan-table');
  assert.ok(t, `no Diff Scan table: ${view(w).innerHTML.slice(0, 600)}`);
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
  assert.match(cssAt(390), /\.release-scan-table thead \{ display: none; \}/);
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

// Bug it catches (review E2): Keep on a row dismissed here, after a scan of the same commit moved it to
// dismissedItems, left it under "1 dismissed ›" once the command succeeded.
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

// Bug it catches (review E4): a dismissed warning's reason drawn as raw text, not by the Board's text formatter, so a
// code span in it showed its backticks.
test('Diff Scan: a dismissed reason is drawn by the Board\'s text formatter', () => {
  const w = page(scan([SLEEP], [{ ...REAL, why: 'waits for `waitpid`' }]));
  const reason = fold(w).querySelector('.release-scan-reason');
  assert.ok(reason && !reason.textContent.includes('`'), `the backticks show: ${reason && reason.outerHTML}`);
  assert.equal(reason.querySelector('code') && reason.querySelector('code').textContent, 'waitpid', reason.outerHTML);
});

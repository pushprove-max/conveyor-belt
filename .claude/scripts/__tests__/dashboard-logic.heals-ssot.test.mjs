// SPDX-License-Identifier: Apache-2.0
// Pure data rules of the Self-heals SSOT Drift view (parts/heals-ssot.js): normalization, condition sorting and
// filtering, LCS line diffing for verified code quotes, card edit and dismiss validation, ssot-file argument
// construction, multi-scan batch grouping, partial-failure parsing, running step progress, truncated coverage text,
// and optimistic local overlay pruning.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const load = (f) => readFileSync(new URL(`../../dashboard/parts/${f}`, import.meta.url), 'utf8');
const parts = {}, win = { DASH_APP: { part: (name, fn) => { parts[name] = fn; }, filingLimits: { title: 200, body: 2500, said: 300 } } };
const cx = vm.createContext({ window: win, Uint16Array });
vm.runInContext(load('heals-ssot.js'), cx);
const ssot = parts['heals-ssot']();
const plain = (v) => JSON.parse(JSON.stringify(v));

const RUN = '0123456789ab';
const P1 = 'diverged-contract:1111111111111111';
const P2 = 'wrapper-bypass:2222222222222222';
const P3 = 'duplicate-helper:3333333333333333';

// Bug it catches: malformed or missing ssot payloads crashed the view, or open findings rendered out of wave order
// (Diverged -> Bypass -> Exact copy) or leaked across condition filters.
test('normalizeSsot, sortOpen, and filterOpen handle malformed payloads and order by condition', () => {
  assert.deepEqual(plain(ssot.normalizeSsot(null)), { present: false, run: null, coverage: null, open: [], dismissed: [], filed: [] });
  const norm = ssot.normalizeSsot({
    run: { id: RUN, state: 'done' },
    open: [{ pairId: P3, condition: 'Exact copy' }, 'bad', { pairId: P1, condition: 'Diverged' }, { pairId: P2, condition: 'Bypass' }],
    dismissed: [{ pairId: 7 }],
    filed: [{ pairId: P2, status: 'Verified' }],
  });
  assert.equal(norm.present, true);
  assert.deepEqual(plain(ssot.sortOpen(norm.open).map((x) => x.pairId)), [P1, P2, P3]);
  assert.deepEqual(plain(ssot.filterOpen(norm.open, 'Bypass').map((x) => x.pairId)), [P2]);
  assert.equal(norm.dismissed.length, 0);
  assert.equal(norm.filed.length, 1);
});

// Bug it catches: side-by-side quote diffing falsely highlighted identical lines on Exact copy or missed shifted
// differing lines on Diverged quotes.
test('diffQuotes highlights differing lines with real line numbers and leaves exact copies unmarked', () => {
  const same = ssot.diffQuotes('a\nb\nc', 'a\nb\nc', 10, 40);
  assert.deepEqual(plain(same.canonical), [
    { line: 10, text: 'a', diff: false },
    { line: 11, text: 'b', diff: false },
    { line: 12, text: 'c', diff: false },
  ]);
  assert.equal(same.copy.every((l) => l.diff === false), true);
  assert.equal(same.copy[0].line, 40);

  const div = ssot.diffQuotes('const x = 1;\nreturn x;\n}', 'const x = 1;\nconst y = 2;\nreturn x + y;\n}', 5, 20);
  assert.deepEqual(plain(div.canonical.map((l) => [l.line, l.diff])), [[5, false], [6, true], [7, false]]);
  assert.deepEqual(plain(div.copy.map((l) => [l.line, l.diff])), [[20, false], [21, true], [22, true], [23, false]]);
  assert.deepEqual(plain(ssot.diffQuotes('', null)), { canonical: [], copy: [] });
});

// Bug it catches (E1, E4): hardcoded filing limits drifted from panels/tests.js (DASH_APP.filingLimits), invalid
// edits bypassed client checks, buildFileArgs omitted --edit/--prio/--held/--queue, or groupBatchByScan dropped draft priority.
test('validateCardEdit, validateDismissReason, buildFileArgs, and groupBatchByScan follow DASH_APP.filingLimits and draft priority', () => {
  assert.equal(ssot.validateCardEdit('', 'body').ok, false);
  assert.equal(ssot.validateCardEdit('line1\nline2', 'body').ok, false);
  assert.equal(ssot.validateCardEdit('x'.repeat(201), 'body').ok, false);
  assert.equal(ssot.validateCardEdit('ok', '').ok, false);
  assert.equal(ssot.validateCardEdit('ok', 'x'.repeat(2501)).ok, false);
  assert.equal(ssot.validateCardEdit('ok', 'good\n## Done when\n- done').ok, true);

  assert.equal(ssot.validateDismissReason('   ').ok, false);
  assert.equal(ssot.validateDismissReason('a\nb').ok, false);
  assert.equal(ssot.validateDismissReason('x'.repeat(301)).ok, false);
  assert.equal(ssot.validateDismissReason('Intentional parallel').ok, true);

  // Changing DASH_APP.filingLimits changes validation and title slicing immediately (no hardcoded 200/2500/300 copy).
  const prevLimits = win.DASH_APP.filingLimits;
  try {
    win.DASH_APP.filingLimits = { title: 10, body: 15, said: 8 };
    assert.equal(ssot.validateCardEdit('12345678901', 'body').ok, false);
    assert.equal(ssot.validateCardEdit('1234567890', '1234567890123456').ok, false);
    assert.equal(ssot.validateDismissReason('123456789').ok, false);
    assert.equal(ssot.cardFileInfo({ pairId: P1, scanId: RUN, cardN: 1, summary: '123456789012345' }, null).origTitle, '1234567890');
  } finally {
    win.DASH_APP.filingLimits = prevLimits;
  }

  const built = ssot.buildFileArgs(RUN, [
    { cardN: 1, origTitle: 'Orig', origBody: 'Body', title: 'Edited', body: 'New body\n## Done when\n- x' },
    { cardN: 2, origTitle: 'Same', origBody: 'SameBody', title: 'Same', body: 'SameBody' },
  ], { prio: 'P1', mode: 'queue' });
  assert.equal(built.ok, true);
  assert.deepEqual(plain(built.args), [RUN, '--cards', '1,2', '--prio', 'P1', '--queue', '--edit', '1', 'Edited', 'New body\n## Done when\n- x']);

  // Batch grouping preserves edited draft priority and groups only cards sharing both scanId and prio.
  const batch = ssot.groupBatchByScan([
    { pairId: P1, condition: 'Diverged', scanId: RUN, cardN: 1, card: { title: 'T1', body: 'B1' } },
    { pairId: P2, condition: 'Bypass', scanId: RUN, cardN: 2, card: { title: 'T2', body: 'B2' } },
    { pairId: P3, condition: 'Exact copy', scanId: RUN, cardN: 3, card: { title: 'T3', body: 'B3' } },
  ], null, (item, info) => ({ title: info.origTitle, body: info.origBody, prio: item.pairId === P1 ? 'P0' : 'P2' }));
  assert.equal(batch.unfileable.length, 0);
  assert.deepEqual(plain(batch.groups.map((g) => ({ scanId: g.scanId, prio: g.prio, ns: g.entries.map((e) => e.cardN) }))), [
    { scanId: RUN, prio: 'P0', ns: [1] },
    { scanId: RUN, prio: 'P2', ns: [2, 3] },
  ]);
});

// Bug it catches (E2): partial filing failure (card 1 filed, card 2 failed) or filed-but-not-queued warning lost track of
// which cards succeeded, duplicated filed lines into the error text, or left filed cards selected for double filing.
test('parseFileResult separates filed cards from error lines and detects queue warnings', () => {
  const partial = ssot.parseFileResult(
    'Card 1, wave 1: https://github.com/example/sample/issues/91\nconveyor: card 2 failed\nconveyor: it and the cards after it were not filed',
    false, [1, 2],
  );
  assert.deepEqual(plain(partial.filedNs), [1]);
  assert.deepEqual(plain(partial.remainingNs), [2]);
  assert.equal(partial.refs.get(1), 'https://github.com/example/sample/issues/91');
  assert.equal(partial.filedSummary, 'Card 1, wave 1: https://github.com/example/sample/issues/91');
  assert.equal(partial.errorText, 'conveyor: card 2 failed; conveyor: it and the cards after it were not filed');
  assert.equal(partial.queueWarn, false);

  const qWarn = ssot.parseFileResult(
    'Card 3, wave 1: https://github.com/example/sample/issues/92\nconveyor: #92 is filed, but could not be queued',
    false, [3],
  );
  assert.deepEqual(plain(qWarn.filedNs), [3]);
  assert.deepEqual(plain(qWarn.remainingNs), []);
  assert.equal(qWarn.filedSummary, 'Card 3, wave 1: https://github.com/example/sample/issues/92');
  assert.equal(qWarn.errorText, 'conveyor: #92 is filed, but could not be queued');
  assert.equal(qWarn.queueWarn, true);
});

// Bug it catches (E3): runningSteps read previous audit coverage before pre-scan finished, truncated coverage banner
// omitted counts or truncation reason, or applyLocal failed to clear optimistic overrides once the snapshot caught up.
test('coverageNote, runningSteps, and applyLocal report honest truncation, active-run steps, and prune confirmed overrides', () => {
  assert.equal(ssot.coverageNote({ truncated: false }), null);
  const msg = ssot.coverageNote({
    scannedFiles: 40, candidateGroupsTotal: 25, includedGroups: 10,
    truncated: true, truncationReason: 'max_groups', skipped: { vendored: 4, binary: 0 },
  });
  assert.match(msg, /judged 10 of 25 candidate groups across 40 scanned files/);
  assert.match(msg, /candidate group limit reached/);
  assert.match(msg, /4 vendored/);

  assert.equal(ssot.runningSteps({ state: 'queued', coverage: null }).pct, 0.1);
  const preScan = ssot.runningSteps({ state: 'running', coverage: null });
  assert.equal(preScan.pct, 0.3);
  assert.equal(preScan.steps[0].status, 'Running');
  assert.equal(preScan.steps[1].status, 'Waiting');
  const judging = ssot.runningSteps({ state: 'running', coverage: { scannedFiles: 12, includedGroups: 3 } });
  assert.equal(judging.pct, 0.6);
  assert.equal(judging.steps[0].status, 'Done');
  assert.equal(judging.steps[1].status, 'Running');

  const local = { dismissed: new Map([[P1, { why: 'ok', at: '2026-12-17T00:00:00Z' }]]), restored: new Set([P2]), filed: new Map([[P3, { ref: 55 }]]) };
  const before = ssot.applyLocal({ open: [{ pairId: P1 }, { pairId: P3 }], dismissed: [{ pairId: P2 }], filed: [] }, local);
  assert.deepEqual(plain(before.open.map((x) => x.pairId)), [P2]);
  assert.deepEqual(plain(before.dismissed.map((x) => x.pairId)), [P1]);
  assert.deepEqual(plain(before.filed.map((x) => [x.pairId, x.filedIssue])), [[P3, 55]]);

  // Once snapshot confirms the transitions, local overrides prune cleanly.
  ssot.applyLocal({ open: [{ pairId: P2 }], dismissed: [{ pairId: P1 }], filed: [{ pairId: P3, status: 'Filed' }] }, local);
  assert.equal(local.dismissed.size, 0);
  assert.equal(local.restored.size, 0);
  assert.equal(local.filed.size, 0);
});

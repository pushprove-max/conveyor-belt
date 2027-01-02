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
win.DASH_APP.use = (name, shared) => parts[name](shared);
vm.runInContext(load('heals-quotes.js'), cx);
vm.runInContext(load('heals-coverage.js'), cx);
vm.runInContext(load('heals-audit-tabs.js'), cx);
vm.runInContext(load('heals-audit-batch.js'), cx);
vm.runInContext(load('heals-codeaudit.js'), cx);
vm.runInContext(load('heals-ssot.js'), cx);
vm.runInContext(load('heals-fallbacks.js'), cx);
vm.runInContext(load('heals-guards.js'), cx);
const ssot = parts['heals-ssot']();
const tabs = parts['heals-audit-tabs']({ inst: { deps: {}, ui: {}, cfg: {} }, filedStates: ssot.filedStates });
const plain = (v) => JSON.parse(JSON.stringify(v));

const RUN = '0123456789ab';

test('fallback filters use their own severity order, tones and filing priorities', () => {
  const audit = parts['heals-fallbacks']();
  const rows = ['Silent degrade', 'Masks missing', 'Hides failure'].map((condition, i) => ({ condition, pairId: String(i) }));
  const prios = { 'Hides failure': 1, 'Masks missing': 2, 'Silent degrade': 3 };
  assert.deepEqual(plain(audit.sortOpen(rows, prios).map(({ condition }) =>
    [condition, audit.condTone(condition), audit.defaultPrio(condition)])), [
    ['Hides failure', 'bad', 'P1'],
    ['Masks missing', 'warn', 'P2'],
    ['Silent degrade', 'quiet', 'P3'],
  ]);
});

test('a held-only audit cannot queue or change SSOT priorities and filing mode', () => {
  const other = parts['heals-codeaudit']({ cfg: {
    name: 'Guard', forceHeld: true, conditions: [{ label: 'Diverged', priority: 'P0' }],
  } });
  const args = (pane) => plain(pane.buildFileArgs(RUN, [{ cardN: 1 }], { mode: 'queue' }).args);
  assert.deepEqual(args(other), [RUN, '--cards', '1', '--held']);
  assert.deepEqual(args(ssot), [RUN, '--cards', '1', '--queue']);
  assert.equal(other.defaultPrio('Diverged'), 'P0');
  assert.equal(ssot.defaultPrio('Diverged'), 'P1');
});
const P1 = 'diverged-contract:1111111111111111';
const P2 = 'wrapper-bypass:2222222222222222';
const P3 = 'duplicate-helper:3333333333333333';

test('title edits cannot file a cut body from a finding or a batch run card', () => {
  const card = { title: 'Original', body: 'Preview…', bodyCut: true };
  const run = { id: RUN, cards: [{ ...card, pairId: P2, n: 2 }] };
  const items = [{ pairId: P1, scanId: RUN, cardN: 1, card }, { pairId: P2 }];
  const info = ssot.cardFileInfo(items[0], run);
  assert.match(ssot.buildFileArgs(RUN, [{ ...info, title: 'Edited', body: card.body }]).error, /without edits/);
  const [{ entries }] = ssot.groupBatchByScan(items, run).groups;
  const original = ssot.buildFileArgs(RUN, entries, { batch: true });
  assert.deepEqual(plain(original.args), [RUN, '--cards', '1,2', '--batch']);
  entries.find(e => e.cardN === 2).title = 'Edited';
  assert.match(ssot.buildFileArgs(RUN, entries, { batch: true }).error, /without edits/);
});

test('capped counts retain hidden rows when a visible finding moves to dismissed', () => {
  const data = ssot.normalizeSsot({ open: [{ pairId: P1 }, { pairId: P2 }], openTotal: 350,
    dismissed: [{ pairId: P3 }], dismissedTotal: 125, filed: [{ pairId: 'other' }], filedTotal: 105 });
  const local = { dismissed: new Map([[P1, { why: 'intentional' }]]), restored: new Set(), filed: new Map() };
  const moved = ssot.applyLocal(data, local);
  assert.equal(ssot.auditLabel(moved, 'open'), '1 of 349');
  assert.equal(ssot.auditLabel(moved, 'dismissed'), '2 of 126');
  assert.equal(ssot.auditLabel(moved, 'filed'), '1 of 105');
});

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
  const ssotPrios = { Diverged: 1, Bypass: 2, 'Exact copy': 3 };
  assert.deepEqual(plain(ssot.sortOpen(norm.open, ssotPrios).map((x) => x.pairId)), [P1, P2, P3]);
  assert.deepEqual(plain(ssot.filterOpen(norm.open, 'Bypass', '', false, ssotPrios).map((x) => x.pairId)), [P2]);
  assert.deepEqual(plain(ssot.filterOpen(norm.open, 'P1', '', false, ssotPrios)), [], 'priority must not match a condition');
  assert.equal(norm.dismissed.length, 0);
  assert.equal(norm.filed.length, 1);
});

test('search respects the condition and finds caller code even when other findings have no caller', () => {
  const audit = parts['heals-fallbacks']();
  const rows = [
    { pairId: P1, condition: 'Hides failure', caller: { quote: 'save(data)' } },
    { pairId: P2, condition: 'Hides failure' },
    { pairId: P3, condition: 'Masks missing', summary: 'Save settings' },
  ];
  assert.deepEqual(plain(audit.filterOpen(rows, 'Hides failure', ' SAVE ')), [rows[0]]);
});

// Bug it catches (#4673): filterOpen ignored checked/mismatch/effect callouts and coverageNote lacked quota text.
test('filterOpen searches checked, mismatch, and effect fields and coverageNote formats quota truncation', () => {
  const audit = parts['heals-fallbacks']();
  const rows = [
    { pairId: P1, condition: 'Hides failure', checked: 'Verified token expiry' },
    { pairId: P2, condition: 'Hides failure', mismatch: 'Schema omits timeout' },
    { pairId: P3, condition: 'Hides failure', effect: 'Silent retry loop' },
  ];
  assert.deepEqual(plain(audit.filterOpen(rows, 'Hides failure', 'token expiry')), [rows[0]]);
  assert.deepEqual(plain(audit.filterOpen(rows, 'Hides failure', 'omits timeout')), [rows[1]]);
  assert.deepEqual(plain(audit.filterOpen(rows, 'Hides failure', 'retry loop')), [rows[2]]);
  const note = audit.coverageNote({ truncated: true, truncationReason: 'quota', includedGroups: 2, candidateGroupsTotal: 5, scannedFiles: 10 });
  assert.match(note, /scanner selection limit reached/);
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
  assert.deepEqual(Array.from(qWarn.queueFailedRefs), ['#92']);
  assert.deepEqual(Array.from(partial.queueFailedRefs), []);

  const localQWarn = ssot.parseFileResult(
    'Batch 1 (cards 1,2): c20270101T000001-sample-0\nBatch 2 (cards 3): c20270101T000002-sample-0\nconveyor: card c20270101T000002-sample-0 is filed, but could not be queued',
    false, [1, 2, 3],
  );
  assert.equal(localQWarn.queueWarn, true);
  assert.deepEqual(Array.from(localQWarn.queueFailedRefs), ['c20270101T000002-sample-0']);

  // #4968 E2: queue failure and filing failure in one reply stay split into separate error texts.
  const bothErr = ssot.parseFileResult(
    'Batch 1 (cards 1): #501\nconveyor: #501 is filed, but could not be queued: release it\nconveyor: batch 2 failed: rate limit\nconveyor: it and the batches after it were not filed',
    false, [1, 2],
  );
  assert.equal(bothErr.queueWarn, true);
  assert.equal(bothErr.queueErrorText, 'conveyor: #501 is filed, but could not be queued: release it');
  assert.equal(bothErr.fileErrorText, 'conveyor: batch 2 failed: rate limit; conveyor: it and the batches after it were not filed');
  assert.doesNotMatch(bothErr.queueErrorText, /rate limit/);
  assert.doesNotMatch(bothErr.fileErrorText, /could not be queued/);
  assert.equal(bothErr.queueErrorByRef.get('#501'), 'conveyor: #501 is filed, but could not be queued: release it');

  // #4968 E6: already-filed cards are tracked in beforeNs so the receipt never treats them as newly queued.
  const prior = ssot.parseFileResult(
    'Card 1: filed before as #501\nCard 2, wave 1: https://github.com/example/sample/issues/502',
    true, [1, 2],
  );
  assert.deepEqual(plain(prior.filedNs), [1, 2]);
  assert.deepEqual(plain(prior.beforeNs), [1]);
  assert.deepEqual(plain(prior.remainingNs), []);

  // F3: record-write failure attribution applies only to the affected batch/card, or all cards when unattributed.
  const batchLost = ssot.parseFileResult(
    `Batch 1 (cards 1,2): c111\nBatch 2 (cards 3,4): c222\n` +
    `conveyor: batch 2 (cards 3,4) of the SSOT audit ${RUN} is filed as c222, but the record could not keep it: the batches after it were not filed, and a run again files it twice`,
    false, [1, 2, 3, 4],
  );
  assert.deepEqual(plain(batchLost.filedNs), [1, 2, 3, 4]);
  assert.deepEqual(plain(batchLost.recordLostNs), [3, 4]);
  assert.deepEqual(Array.from(batchLost.recordLostRefs), ['c222']);
  assert.equal(batchLost.recordLostAll, false);

  const cardLost = ssot.parseFileResult(
    `Card 1, wave 1: https://github.com/example/sample/issues/501\nCard 2, wave 1: https://github.com/example/sample/issues/502\n` +
    `conveyor: card 2 of the SSOT audit ${RUN} is filed as #502, but its finding could not be set filed in /tmp/store`,
    false, [1, 2],
  );
  assert.deepEqual(plain(cardLost.recordLostNs), [2]);
  assert.deepEqual(Array.from(cardLost.recordLostRefs), ['#502']);
  assert.equal(cardLost.recordLostAll, false);

  const allLost = ssot.parseFileResult(
    'Card 1, wave 1: c111\nCard 2, wave 1: c222\nconveyor: the record could not keep it',
    false, [1, 2],
  );
  assert.deepEqual(plain(allLost.recordLostNs), [1, 2]);
  assert.equal(allLost.recordLostAll, true);

  const okIgnored = ssot.parseFileResult(
    'Card 1, wave 1: c111\nconveyor: the record could not keep it',
    true, [1],
  );
  assert.deepEqual(plain(okIgnored.recordLostNs), []);
  assert.equal(okIgnored.recordLostAll, false);
});

// Bug it catches (#3694): multi-select ssot-file args omitted --batch for 2+ cards or sent --batch for 1 card, or
// parseFileResult failed to parse Batch <k> (cards <n1,n2,...>): <ref> lines (including partial batch failures) or
// accepted malformed batch lines.
test('buildFileArgs and parseFileResult handle --batch mode and Batch output lines', () => {
  const e1 = { cardN: 1, origTitle: 'T1', origBody: 'B1', title: 'T1', body: 'B1' };
  const e2 = { cardN: 2, origTitle: 'T2', origBody: 'B2', title: 'T2', body: 'B2' };
  const multi = ssot.buildFileArgs(RUN, [e1, e2], { prio: 'P1', mode: 'held', batch: true });
  assert.equal(multi.ok, true);
  assert.deepEqual(plain(multi.args), [RUN, '--cards', '1,2', '--batch', '--prio', 'P1', '--held']);

  const single = ssot.buildFileArgs(RUN, [e1], { prio: 'P1', mode: 'held', batch: true });
  assert.equal(single.ok, true);
  assert.deepEqual(plain(single.args), [RUN, '--cards', '1', '--prio', 'P1', '--held']);

  const parsed = ssot.parseFileResult('Batch 1 (cards 1,2): #42', true, [1, 2]);
  assert.deepEqual(plain(parsed.filedNs), [1, 2]);
  assert.deepEqual(plain(parsed.remainingNs), []);
  assert.equal(parsed.refs.get(1), '#42');
  assert.equal(parsed.refs.get(2), '#42');
  assert.equal(parsed.filedSummary, 'Batch 1 (cards 1,2): #42');

  const mixed = ssot.parseFileResult(
    'Card 1: filed before as #40\nBatch 1 (cards 2,3): https://github.com/example/sample/issues/95\nBatch 2 (cards 4): c20261218T120000-sample-0',
    true, [1, 2, 3, 4],
  );
  assert.deepEqual(plain(mixed.filedNs), [1, 2, 3, 4]);
  assert.deepEqual(plain(mixed.remainingNs), []);
  assert.equal(mixed.refs.get(1), '#40');
  assert.equal(mixed.refs.get(2), 'https://github.com/example/sample/issues/95');
  assert.equal(mixed.refs.get(3), 'https://github.com/example/sample/issues/95');
  assert.equal(mixed.refs.get(4), 'c20261218T120000-sample-0');

  const partial = ssot.parseFileResult(
    'Batch 1 (cards 1,2): https://github.com/example/sample/issues/95\nconveyor: batch 2 failed\nconveyor: it and the batches after it were not filed',
    false, [1, 2, 3, 4],
  );
  assert.deepEqual(plain(partial.filedNs), [1, 2]);
  assert.deepEqual(plain(partial.remainingNs), [3, 4]);
  assert.equal(partial.refs.get(1), 'https://github.com/example/sample/issues/95');
  assert.equal(partial.refs.get(2), 'https://github.com/example/sample/issues/95');
  assert.equal(partial.errorText, 'conveyor: batch 2 failed; conveyor: it and the batches after it were not filed');

  const malformed = ssot.parseFileResult(
    'Batch 0 (cards 1,2): #42\nBatch 1 (cards 0): #42\nBatch 1 (cards 1,2):',
    false, [1, 2],
  );
  assert.deepEqual(plain(malformed.filedNs), []);
  assert.deepEqual(plain(malformed.remainingNs), [1, 2]);
});

// Bug it catches (E1, E3, #3691): runningSteps read previous audit coverage before pre-scan finished or omitted wave
// progress, coverageNote repeated "Truncated coverage", leaked raw camelCase keys, max_batches /
// max_batches_and_max_bytes tokens, or "watermark" jargon, or broke singular/plural labels, or applyLocal failed
// to clear optimistic overrides once the snapshot caught up.
test('coverageNote, runningSteps, and applyLocal report plain truncation, wave progress, and prune confirmed overrides', () => {
  assert.equal(ssot.coverageNote(null), null);
  assert.equal(ssot.coverageNote({ truncated: false }), null);
  const msg = ssot.coverageNote({
    scannedFiles: 40, candidateGroupsTotal: 25, includedGroups: 10,
    truncated: true, truncationReason: 'max_groups',
    skipped: { nonSource: 226, symlinks: 1, fixtures: 7, parseErrors: 1, vendored: 4, binary: 2, generated: 3, nonRegular: 1, tooLarge: 2, customKind: 2, ignoredZero: 0 },
  });
  assert.match(msg, /^Included 10 of 25 candidate groups \(candidate group limit reached\)\./);
  assert.doesNotMatch(msg, /Truncated coverage|scanned files|Skipped:/i);
  assert.doesNotMatch(msg, /watermark/i);
  assert.match(msg, /Groups beyond the limit were not reviewed yet\./);

  const pluralMsg = ssot.coverageNote({
    scannedFiles: 1, candidateGroupsTotal: 1, includedGroups: 1,
    truncated: true, truncationReason: 'max_bytes',
    skipped: { symlinks: 2, fixtures: 1, parseErrors: 3 },
  });
  assert.match(pluralMsg, /^Included 1 of 1 candidate group \(dossier byte limit reached\)\./);
  assert.doesNotMatch(pluralMsg, /scanned file|Skipped:/i);
  const noSkip = ssot.coverageNote({ scannedFiles: 12, candidateGroupsTotal: 8, includedGroups: 4, truncated: true, truncationReason: 'max_groups', skipped: {} });
  assert.doesNotMatch(noSkip, /Skipped:/);
  const waveMsg = ssot.coverageNote({
    scannedFiles: 80, candidateGroupsTotal: 450, includedGroups: 400,
    truncated: true, truncationReason: 'max_batches', skipped: {},
  });
  assert.match(waveMsg, /\(wave limit reached\)/);
  assert.doesNotMatch(waveMsg, /max_batches/);
  const waveBytesMsg = ssot.coverageNote({
    scannedFiles: 80, candidateGroupsTotal: 450, includedGroups: 380,
    truncated: true, truncationReason: 'max_batches_and_max_bytes', skipped: {},
  });
  assert.match(waveBytesMsg, /\(wave and dossier byte limits reached\)/);
  assert.doesNotMatch(waveBytesMsg, /max_batches_and_max_bytes/);

  assert.equal(ssot.runningSteps({ state: 'queued', coverage: null }).pct, null);
  const preScan = ssot.runningSteps({ state: 'running', coverage: null });
  assert.equal(preScan.pct, null);
  assert.equal(preScan.steps[0].status, 'Running');
  assert.equal(preScan.steps[1].status, 'Waiting');
  const judging = ssot.runningSteps({ state: 'running', coverage: { scannedFiles: 12, includedGroups: 3 } });
  assert.equal(judging.pct, null);
  assert.equal(judging.steps[0].status, 'Scanned');
  assert.equal(judging.steps[1].status, 'Running');
  assert.match(judging.steps[1].desc, /Read-only model reviews candidate groups/);

  // A wave number never establishes the percentage reviewed.
  const w1 = ssot.runningSteps({ state: 'running', coverage: { scannedFiles: 12, includedGroups: 9 }, batch: 1, batches: 3 });
  const w2 = ssot.runningSteps({ state: 'running', coverage: { scannedFiles: 12, includedGroups: 9 }, batch: 2, batches: 3 });
  const w3 = ssot.runningSteps({ state: 'running', coverage: { scannedFiles: 12, includedGroups: 9 }, batch: 3, batches: 3 });
  assert.equal(w1.steps[1].desc, 'Reviewing wave 1 of 3…');
  assert.equal(w2.steps[1].desc, 'Reviewing wave 2 of 3…');
  assert.equal(w3.steps[1].desc, 'Reviewing wave 3 of 3…');
  assert.deepEqual([w1.pct, w2.pct, w3.pct], [null, null, null]);
  const overWave = ssot.runningSteps({ state: 'running', coverage: { scannedFiles: 12, includedGroups: 9 }, batch: 5, batches: 3 });
  assert.equal(overWave.steps[1].desc, 'Reviewing wave 3 of 3…');
  assert.equal(overWave.pct, null);
  assert.equal(ssot.runningSteps({ state: 'running', coverage: { scannedFiles: 12, reviewedPairs: 1, remainingPairs: 3 }, batch: 1, batches: 1 }).pct, 0.25);
  assert.equal(ssot.runningSteps({ state: 'running', coverage: { scannedFiles: 12, reviewedPairs: 2, remainingPairs: 0 }, batch: 0, batches: 3 }).pct, 0.99);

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

// Bug it catches (#3691): bare 12-hex run IDs displayed raw in start/stop notes, transient start notes cleared before
// the new run arrived or lingered after it started, or invalid --area paths bypassed client-side validation.
test('formatRunNote, shouldClearStartNote, and validateArea format status notes, clear stale start notes, and guard --area', () => {
  assert.equal(ssot.formatRunNote('24af1fe4f1f2', false), 'SSOT audit started.');
  assert.equal(ssot.formatRunNote('24af1fe4f1f2', true), 'SSOT audit stop requested.');
  assert.equal(ssot.formatRunNote('', false), 'SSOT audit started.');
  assert.equal(ssot.formatRunNote('conveyor: the test action 24af1fe4f1f2 is stopped', true), 'conveyor: the test action 24af1fe4f1f2 is stopped');

  const pending = { repo: 'sample', runId: RUN, prevId: 'aaaaaaaaaaaa' };
  assert.equal(ssot.shouldClearStartNote(pending, null), false);
  assert.equal(ssot.shouldClearStartNote(pending, { id: 'aaaaaaaaaaaa', state: 'done' }), false);
  assert.equal(ssot.shouldClearStartNote(pending, { id: 'bbbbbbbbbbbb', state: 'running' }), false, 'another running audit is not this start');
  const noId = { ...pending, runId: null, at: Date.parse('2026-10-01T12:00:00.450Z') };
  assert.equal(ssot.shouldClearStartNote(noId, { id: pending.prevId, state: 'queued' }), false, 'stale queued snapshot');
  assert.equal(ssot.shouldClearStartNote(noId, { id: RUN, start: '2026-10-01T11:59:59Z' }), false, 'scan already finished before this click');
  assert.equal(ssot.shouldClearStartNote(noId, { id: RUN, start: '2026-10-01T12:00:00Z' }), true, 'scan records round down to whole seconds');
  assert.equal(ssot.shouldClearStartNote(noId, { id: RUN, asked: Date.parse('2026-10-01T11:59:59Z') * 1000, start: '2026-10-01T12:00:00Z' }), false, 'microsecond asked before start time');
  assert.equal(ssot.shouldClearStartNote(noId, { id: RUN, asked: Date.parse('2026-10-01T12:00:00Z') * 1000 + 250, start: '2026-10-01T11:59:59Z' }), true, 'microsecond asked at start time');
  const cov = parts['heals-coverage']();
  const baseRun = { id: '111111111111', state: 'running', start: '2026-10-01T12:00:00Z', asked: 1790856000000100 };
  const newerRun = { id: '222222222222', state: 'running', start: '2026-10-01T12:00:00Z', asked: 1790856000000200 };
  assert.equal(cov.isNewer(baseRun, newerRun), true, 'breaks start tie using microsecond asked');
  assert.equal(cov.isNewer(newerRun, baseRun), false);
  assert.equal(cov.stale(newerRun, baseRun), true, 'older asked in same start second is stale');
  assert.equal(cov.stale(baseRun, newerRun), false);
  assert.equal(cov.isNewer({ ...baseRun, asked: '2026-10-01T12:00:00.100Z' }, { ...newerRun, asked: '2026-10-01T12:00:00.200Z' }), true);
  assert.match(cov.describe({ state: 'running' }, { candidateGroupsTotal: 1, handledGroups: 0, reviewedGroups: 0, remainingGroups: 1, reviewedPairs: 0, remainingPairs: 1 }, null, { unavailable: true }), /^Status unavailable\./);
  assert.match(cov.describe({ state: 'queued' }, undefined, null, { unavailable: true }), /^Status unavailable\./);
  assert.equal(ssot.shouldClearStartNote(pending, { id: RUN, state: 'queued' }), true);
  assert.equal(ssot.shouldClearStartNote(pending, { id: RUN, state: 'running' }), true);
  assert.equal(ssot.shouldClearStartNote(pending, { id: RUN, state: 'done' }), true);

  assert.deepEqual(plain(ssot.validateArea('')), { ok: true, area: '' });
  assert.deepEqual(plain(ssot.validateArea('   ')), { ok: true, area: '' });
  assert.deepEqual(plain(ssot.validateArea(' src/api ')), { ok: true, area: 'src/api' });
  assert.deepEqual(plain(ssot.validateArea('src/api/')), { ok: true, area: 'src/api/' });
  assert.deepEqual(plain(ssot.validateArea('app/[slug]')), { ok: true, area: 'app/[slug]' });
  for (const bad of ['/etc/passwd', '-flag', 'src/../etc', 'src//api', 'src/./api', '.', 'src/has space', 'a'.repeat(201)]) {
    assert.equal(ssot.validateArea(bad).ok, false, `must reject invalid area ${bad}`);
  }
});

// Bug it catches (#4957): Filed & Landed conflated Landed entries with Verified fixes, hid partial counts behind a cap,
// or dropped optimistic local filings from filedCounts.
test('filedCountsOf and filedSummary distinguish landed awaiting verification from verified fixes', () => {
  const cmd = 'conveyor.sh deadcode-audit verify';
  const landed66 = Array.from({ length: 66 }, (_, i) => ({ pairId: `unreferenced-symbol:${i}`, status: 'Landed' }));
  const s66 = tabs.filedSummary({ open: [], filed: landed66 }, cmd);
  assert.deepEqual(plain(s66.counts), { Filed: 0, Landed: 66, Verified: 0, 'Still present': 0, 'Could not verify': 0 });
  assert.equal(s66.status, '66 awaiting verify');
  assert.equal(s66.tone, 'warn');
  assert.match(s66.sub, /0 filed · 66 landed awaiting verification · 0 verified · 0 still present · 0 could not verify/);
  assert.match(s66.sub, /`conveyor\.sh deadcode-audit verify`/);
  assert.doesNotMatch(s66.sub, /automatically/i);

  const mixed = tabs.filedSummary({
    filedCounts: { Filed: 2, Landed: 3, Verified: 1, 'Still present': 1, 'Could not verify': 1 },
  }, cmd);
  assert.equal(mixed.status, '1 still present');
  assert.equal(mixed.tone, 'bad');
  assert.match(mixed.sub, /2 filed · 3 landed awaiting verification · 1 verified · 1 still present · 1 could not verify/);

  const allVer = tabs.filedSummary({
    filedCounts: { Filed: 0, Landed: 0, Verified: 4, 'Still present': 0, 'Could not verify': 0 },
  }, cmd);
  assert.equal(allVer.status, 'All verified');
  assert.equal(allVer.tone, 'ok');
  assert.doesNotMatch(allVer.sub, /automatically/i);
  assert.match(allVer.sub, /Run `conveyor\.sh deadcode-audit verify <pair id>` to recheck a verified fix\./);

  // Unknown statuses never count as Verified, and missing status matches row display ("Filed").
  assert.deepEqual(plain(tabs.filedCountsOf({ filed: [{ pairId: 'a' }, { pairId: 'b', status: 'Pending' }] })),
    { Filed: 1, Landed: 0, Verified: 0, 'Still present': 0, 'Could not verify': 0 });

  // Capped snapshot without filedCounts refuses to report misleading partial counts.
  const capped = tabs.filedSummary({ filed: landed66.slice(0, 50), hidden: { filed: 16 } }, cmd);
  assert.equal(capped.counts, null);
  assert.equal(capped.tone, 'quiet');
  assert.doesNotMatch(capped.sub, /0 verified/);

  // Invalid filedCounts is rejected rather than defaulting.
  assert.equal(tabs.filedCountsOf({ filedCounts: { Filed: 0, Landed: -1, Verified: 0, 'Still present': 0, 'Could not verify': 0 } }), null);

  // Empty store shows None and explains explicit verification.
  const empty = tabs.filedSummary({ filed: [] }, cmd);
  assert.equal(empty.status, 'None');
  assert.equal(empty.tone, 'quiet');

  // Multi-project summing combines all projects' counts accurately.
  const multi = tabs.filedCountsOf({ projects: [
    { filedCounts: { Filed: 1, Landed: 2, Verified: 0, 'Still present': 0, 'Could not verify': 0 } },
    { filedCounts: { Filed: 0, Landed: 4, Verified: 3, 'Still present': 1, 'Could not verify': 0 } },
  ] });
  assert.deepEqual(plain(multi), { Filed: 1, Landed: 6, Verified: 3, 'Still present': 1, 'Could not verify': 0 });

  // Optimistic local filing increments a shallow copy of filedCounts.Filed without mutating the snapshot object.
  const rawCounts = { Filed: 1, Landed: 2, Verified: 0, 'Still present': 0, 'Could not verify': 0 };
  const norm = ssot.normalizeSsot({ open: [{ pairId: P1 }], filed: [], filedCounts: rawCounts });
  const local = { dismissed: new Map(), restored: new Set(), filed: new Map([[P1, { ref: '#10' }]]) };
  const applied = ssot.applyLocal(norm, local);
  assert.equal(rawCounts.Filed, 1);
  assert.equal(applied.filedCounts.Filed, 2);
});

// Bug it catches (#4968): split batch state regressed confirmed refs on stale reads or partial failure, emitted
// duplicate card refs and "0 issues" for local cards, used speculative counts instead of active group + confirmed count,
// or mixed queue failures into not-filed outcomes.
test('auditBatch keeps confirmed refs monotonic, deduplicates cards, omits 0 issues for local cards, and separates queue failure', () => {
  const ab = win.DASH_APP.auditBatch;
  const plural = (n, one, many) => `${n} ${n === 1 ? one : many}`;
  const ids = Array.from({ length: 8 }, (_, i) => `undisposed-listener:${String(i + 1).repeat(16)}`);
  const entries = new Map(ids.map((id, i) => [id, { item: { pairId: id }, scanId: RUN, cardN: i + 1, mode: 'queue' }]));
  const groups = [
    { scanId: RUN, mode: 'queue', entries: [0, 1, 2].map((i) => entries.get(ids[i])) },
    { scanId: RUN, mode: 'queue', entries: [3, 4, 5, 6, 7].map((i) => entries.get(ids[i])) },
  ];
  const b = ab.create({ repo: 'sample', groups, allIds: ids, entries });
  assert.equal(ab.progressNote(b), 'group 1 of 2');
  assert.equal(ab.headline(b, ab.summarize(b), plural), 'Filing group 1 of 2 · 0 of 8 saved');

  // Groups of 1, 1, 2, 3, 1 across 5 distinct local cards.
  const cardOf = ['c1', 'c2', 'c3', 'c3', 'c4', 'c4', 'c4', 'c5'];
  for (let i = 0; i < 3; i += 1) ab.recordConfirmed(b, ids[i], cardOf[i], 'queued');
  b.activeGroup = 1;
  // Stale live read for first 3 cards must never downgrade 'queued' back to 'saved', and confirms 4 more.
  ab.reconcileLive(b, (pid) => {
    const idx = ids.indexOf(pid);
    return idx >= 0 && idx < 7 ? { state: 'filed', ref: cardOf[idx] } : null;
  });
  assert.equal(b.confirmed.get(ids[0]).status, 'queued');
  assert.equal(b.confirmed.get(ids[6]).status, 'saved');
  assert.equal(ab.headline(b, ab.summarize(b), plural), 'Filing group 2 of 2 · 7 of 8 saved');
  // Partial failure / unsent calls must ignore already confirmed IDs.
  assert.equal(ab.recordFailed(b, ids[6], 'timeout'), false);
  assert.equal(ab.recordUnsent(b, ids[0]), false);
  assert.deepEqual(ab.outstandingIds(b), [ids[7]]);

  ab.recordConfirmed(b, ids[3], 'c3', 'queued');
  ab.recordConfirmed(b, ids[4], 'c4', 'queued');
  ab.recordConfirmed(b, ids[5], 'c4', 'queued');
  ab.recordConfirmed(b, ids[6], 'c4', 'queued');
  ab.recordConfirmed(b, ids[7], 'c5', 'queued');
  b.phase = 'ok';
  b.activeGroup = -1;
  const sum = ab.summarize(b);
  assert.equal(sum.confirmed, 8);
  assert.equal(sum.uniqueCards, 5);
  assert.equal(sum.issueCount, 0);
  assert.equal(ab.headline(b, sum, plural), '8 findings queued in 5 cards');
  assert.equal(ab.totalsText(sum, plural), '8 findings filed in 5 cards');
  assert.equal(ab.refsLine(sum, plural), 'c1 (1 finding), c2 (1 finding), c3 (2 findings), c4 (3 findings), c5 (1 finding)');
  assert.doesNotMatch(ab.refsLine(sum, plural), /Batch|undisposed-listener|0 issues/);

  // Queue failure stays distinct from filing failure and never regresses to saved or queued.
  const b2 = ab.create({ repo: 'sample', groups: [groups[0]], allIds: ids.slice(0, 3), entries });
  ab.recordConfirmed(b2, ids[0], '#501', 'queued');
  ab.recordConfirmed(b2, ids[1], '#502', 'queue-failed', { reason: 'release #502' });
  ab.recordConfirmed(b2, ids[1], '#502', 'saved');
  ab.recordFailed(b2, ids[2], 'network error');
  b2.phase = 'partial';
  const sum2 = ab.summarize(b2);
  assert.equal(sum2.queued, 1);
  assert.equal(sum2.queueFailed, 1);
  assert.equal(sum2.failed, 1);
  assert.equal(sum2.issueCount, 2);
  assert.equal(ab.headline(b2, sum2, plural), '1 queued, 1 not queued, 1 not filed');
  assert.equal(ab.totalsText(sum2, plural), '2 findings filed in 2 cards · 2 issues');
  const om = ab.outcomesMap(b2);
  assert.equal(om.get(ids[1]).doneChip, 'Not queued');
  assert.equal(om.get(ids[1]).tone, 'warn');
  assert.equal(om.get(ids[1]).reason, 'release #502');
  assert.equal(om.get(ids[2]).state, 'not-filed');
  assert.deepEqual(ab.outstandingIds(b2), [ids[2]]);
  // #4968 E9: failReason omits the receipt's card list.
  const reason2 = ab.failReason(b2, sum2, plural);
  assert.match(reason2, /2 findings filed in 2 cards · 2 issues/);
  assert.match(reason2, /release #502/);
  assert.match(reason2, /network error/);
  assert.doesNotMatch(reason2, /#501|1 finding/);
  // #4968 E7 & E8: retry preserves earlier queue failure alongside a second one, and clears filing failure once confirmed.
  const b2Retry = ab.create({ repo: 'sample', groups: [groups[0]], allIds: [ids[2]], entries, prev: b2 });
  assert.deepEqual(plain(ab.queueErrors(b2Retry)), ['release #502']);
  assert.equal(b2Retry.confirmed.get(ids[0]).status, 'queued');
  assert.equal(b2Retry.confirmed.get(ids[1]).status, 'queue-failed');
  ab.recordFailed(b2Retry, ids[2], 'HTTP 504');
  assert.deepEqual(plain(ab.filingErrors(b2Retry)), ['HTTP 504']);
  ab.recordConfirmed(b2Retry, ids[2], '#503', 'queue-failed', { reason: 'release #503' });
  assert.deepEqual(plain(ab.queueErrors(b2Retry)), ['release #502', 'release #503']);
  assert.deepEqual(plain(ab.filingErrors(b2Retry)), []);
});

// Bug it catches (#4963): costDisplay must distinguish zero, sub-cent, estimated, waiting, pending, partial and unavailable pricing,
// and costKey must track cost updates without changing progressKey (which drives review progress age).
test('costDisplay and costKey distinguish all cost states without altering progressKey', () => {
  const cov = parts['heals-coverage']();
  const baseRun = { id: RUN, state: 'running', start: '2027-01-02T05:00:00Z', batch: 1, batches: 3 };
  const money = (v, est) => `${est ? '~' : ''}$${v.toFixed(2)}`;

  // progressKey stays invariant on cost-only changes while costKey changes.
  const pk0 = cov.progressKey(baseRun);
  const pk1 = cov.progressKey({ ...baseRun, cost: { usd: 0.12, state: 'estimated', freshness: 'live', estimated: true, model: 'm1' } });
  assert.equal(pk0, pk1);
  assert.notEqual(
    cov.costKey({ ...baseRun, cost: { usd: 0.12, state: 'estimated', model: 'm1' } }),
    cov.costKey({ ...baseRun, cost: { usd: 0.25, state: 'estimated', model: 'm1' } }),
  );
  assert.notEqual(
    cov.costKey({ ...baseRun, cost: { usd: 0.12, state: 'estimated', model: 'm1' } }),
    cov.costKey({ ...baseRun, cost: { usd: 0.12, state: 'estimated', model: 'm2' } }),
  );

  assert.equal(cov.costDisplay(null, true, money), null);
  assert.equal(cov.costDisplay({ usd: 0, state: 'exact', estimated: false, pendingCall: false }, false, money).label, '$0.00');
  assert.equal(cov.costDisplay({ usd: 0.0023, state: 'exact', estimated: false, pendingCall: false }, false, money).label, '<$0.01');
  const nearCent = cov.costDisplay({ usd: 0.0099998, state: 'exact', estimated: false, pendingCall: false }, false, money);
  assert.equal(nearCent.label, '<$0.01');
  assert.equal(nearCent.title, '$0.0099998');
  assert.equal(cov.costDisplay({ usd: 0.0004, state: 'estimated', estimated: true, pendingCall: false }, true, money).label, '~<$0.01 est.');
  assert.equal(cov.costDisplay({ usd: 0.42, state: 'estimated', estimated: true, pendingCall: false }, true, money).label, '~$0.42 est.');
  assert.equal(cov.costDisplay({ usd: null, state: 'waiting', pendingCall: false }, true, money).label, 'Waiting for usage');
  assert.equal(cov.costDisplay({ usd: null, state: 'pending', pendingCall: true }, true, money).label, 'Active call pending');
  assert.equal(cov.costDisplay({ usd: 0.15, state: 'partial', pendingCall: true }, true, money).label, '$0.15 · active call pending');
  assert.equal(cov.costDisplay({ usd: 0.15, state: 'partial', pendingCall: false, unpriced: 1 }, false, money).label, '$0.15 · partial');
  assert.equal(cov.costDisplay({ usd: null, state: 'unavailable', unpriced: 1 }, false, money).label, 'Pricing unavailable');
  // Bug it catches (#4963 E17): unreadable usage snapshot must show Usage unavailable with its reason, not Waiting for usage.
  const errDisp = cov.costDisplay({ usd: null, state: 'error', error: 'Cannot read usage snapshot' }, true, money);
  assert.equal(errDisp.label, 'Usage unavailable');
  assert.equal(errDisp.tone, 'warn');
  assert.equal(errDisp.title, 'Cannot read usage snapshot');
  assert.notEqual(
    cov.costKey({ ...baseRun, cost: { usd: null, state: 'error', error: 'a' } }),
    cov.costKey({ ...baseRun, cost: { usd: null, state: 'error', error: 'b' } }),
  );

  // Bug it catches (#4963 E6, E17, F2): delayed snapshots must not roll back a newer cost/model or clear a usage
  // read error; only a fresh host progress read clears an error.
  const newer = { id: RUN, cost: { seq: 3, liveBytes: 400, usd: 0.45, state: 'estimated', freshness: 'live', model: 'm2', updatedAt: '2027-01-02T05:00:10Z' } };
  const errRun = { id: RUN, cost: { seq: 0, state: 'error', freshness: 'error', error: 'unreadable' } };
  assert.equal(cov.costStale(newer, errRun), false);
  assert.equal(cov.costStale(errRun, newer), true);
  assert.equal(cov.costStale(errRun, newer, { fresh: true }), false);
  assert.equal(cov.costStale(newer, { id: RUN, cost: null }), true);
  assert.equal(cov.costStale(newer, { id: RUN, cost: { seq: 2, liveBytes: 500, usd: 0.12, freshness: 'live', model: 'm1' } }), true);
  assert.equal(cov.costStale(newer, { id: RUN, cost: { seq: 3, liveBytes: 200, usd: 0.12, freshness: 'live', model: 'm1' } }), true);
  assert.equal(cov.costStale(newer, { id: RUN, cost: { seq: 4, liveBytes: 100, usd: 0.50, freshness: 'final', model: 'm2' } }), false);
  // Writer race within the same wave: a higher seq saved from earlier event bytes (or pending before usage) must not roll back live progress.
  const liveWave = { id: RUN, cost: { seq: 2, liveBytes: 400, usd: 0.45, attempts: 1, completed: 0, state: 'estimated', freshness: 'live', model: 'm1', updatedAt: '2027-01-02T05:00:10Z' } };
  assert.equal(cov.costStale(liveWave, { id: RUN, cost: { seq: 3, liveBytes: 100, usd: 0.12, attempts: 1, completed: 0, freshness: 'live', model: 'm1', updatedAt: '2027-01-02T05:00:11Z' } }), true);
  // Same-wave race where both writer and progress stat'd the same bytes before parsing (E1),
  // or writer stat'd more bytes after parsing earlier usage than progress parsed (E6).
  assert.equal(cov.costStale(liveWave, { id: RUN, cost: { seq: 3, liveBytes: 400, usd: 0.12, attempts: 1, completed: 0, freshness: 'live', model: 'm1', updatedAt: '2027-01-02T05:00:11Z' } }), true);
  assert.equal(cov.costStale(liveWave, { id: RUN, cost: { seq: 3, liveBytes: 500, usd: 0.12, attempts: 1, completed: 0, freshness: 'live', model: 'm1', updatedAt: '2027-01-02T05:00:11Z' } }), true);
  assert.equal(cov.costStale(liveWave, { id: RUN, cost: { seq: 2, liveBytes: 400, usd: 0.12, attempts: 1, completed: 0, freshness: 'live', model: 'm1', updatedAt: '2027-01-02T05:00:11Z' } }), true);
  assert.equal(cov.costStale(liveWave, { id: RUN, cost: { seq: 2, liveBytes: 500, usd: 0.12, attempts: 1, completed: 0, freshness: 'live', model: 'm1', updatedAt: '2027-01-02T05:00:11Z' } }), true);
  assert.equal(cov.costStale(liveWave, { id: RUN, cost: { seq: 3, liveBytes: 500, usd: null, attempts: 1, completed: 0, freshness: 'pending', model: 'm1', updatedAt: '2027-01-02T05:00:11Z' } }), true);
  assert.equal(cov.costStale(liveWave, { id: RUN, cost: { seq: 3, liveBytes: 400, usd: null, attempts: 1, completed: 0, freshness: 'pending', model: 'm1', updatedAt: '2027-01-02T05:00:11Z' } }), true);
  assert.equal(cov.costStale(liveWave, { id: RUN, cost: { seq: 3, liveBytes: 0, usd: null, attempts: 1, completed: 0, freshness: 'pending', model: 'm1', updatedAt: '2027-01-02T05:00:11Z' } }), true);
  assert.equal(cov.costStale(liveWave, { id: RUN, cost: { seq: 3, liveBytes: 0, usd: null, attempts: 2, completed: 1, freshness: 'pending', model: 'm2' } }), false);
  assert.equal(cov.costStale(liveWave, { id: RUN, cost: { seq: 3, liveBytes: 450, usd: 0.50, attempts: 1, completed: 0, freshness: 'live', model: 'm1' } }), false);
  // A higher-seq final snapshot may still replace a lower-seq final snapshot (e.g. repricing).
  assert.equal(cov.costStale(
    { id: RUN, cost: { seq: 3, usd: 0.50, attempts: 1, completed: 1, freshness: 'final', model: 'm1' } },
    { id: RUN, cost: { seq: 4, usd: 0.45, attempts: 1, completed: 1, freshness: 'final', model: 'm1' } },
  ), false);
  assert.equal(cov.costStale(
    { id: RUN, cost: { usd: 0.45, freshness: 'live', model: 'm2', updatedAt: '2027-01-02T05:00:10Z' } },
    { id: RUN, cost: { usd: 0.12, freshness: 'live', model: 'm1', updatedAt: '2027-01-02T05:00:05Z' } },
  ), true);
  assert.equal(cov.costStale(
    { id: RUN, cost: { usd: 0.45, freshness: 'live', model: 'm2' } },
    { id: RUN, cost: { usd: 0.12, freshness: 'live', model: 'm1' } },
  ), true);
  assert.equal(cov.costStale(newer, { id: 'eeeeeeeeeeee', cost: { seq: 1, usd: 0.01 } }), false);
});

// Bug it catches (#4971): sortOpen ignored priority ties/recency, used localeCompare instead of code-unit order, or
// disagreed with CA_PRIORITY (e.g. guards Contradicts guard vs Breaks feature) while defaultPrio stayed unchanged.
test('sortOpen and filterOpen align on priorities, recency ties, unknown fallback and preserve defaultPrio', () => {
  const oldAt = '2026-12-01T00:00:00Z';
  const midAt = '2026-12-05T00:00:00Z';
  const newAt = '2026-12-09T00:00:00Z';
  const ssotPrios = { Diverged: 1, Bypass: 2, 'Exact copy': 3 };
  const norm = ssot.normalizeSsot({
    priorities: ssotPrios,
    open: [
      { pairId: 'duplicate-helper:0000000000000002', condition: 'Exact copy', writtenAt: newAt },
      { pairId: 'duplicate-helper:0000000000000001', condition: 'Exact copy', writtenAt: newAt },
      { pairId: 'duplicate-helper:0000000000000003', condition: 'Exact copy', writtenAt: midAt },
      { pairId: 'duplicate-helper:0000000000000004', condition: 'Exact copy', writtenAt: oldAt },
      { pairId: 'diverged-contract:0000000000000001', condition: 'Diverged', writtenAt: oldAt },
      { pairId: 'duplicate-helper:0000000000000009', condition: 'Unknown', writtenAt: newAt },
    ],
  });
  assert.deepEqual(plain(norm.priorities), ssotPrios);
  assert.deepEqual(plain(ssot.sortOpen(norm.open, norm.priorities).map(x => x.pairId)), [
    'diverged-contract:0000000000000001',
    'duplicate-helper:0000000000000001',
    'duplicate-helper:0000000000000002',
    'duplicate-helper:0000000000000003',
    'duplicate-helper:0000000000000004',
    'duplicate-helper:0000000000000009',
  ]);
  assert.deepEqual(plain(ssot.filterOpen(norm.open, 'Exact copy', '', false, norm.priorities).map(x => x.pairId)), [
    'duplicate-helper:0000000000000001',
    'duplicate-helper:0000000000000002',
    'duplicate-helper:0000000000000003',
    'duplicate-helper:0000000000000004',
  ]);
  // Code-unit tie-break matches Python ('_' < 'a' in ASCII, unlike localeCompare).
  assert.deepEqual(plain(ssot.sortOpen([
    { pairId: 'a', condition: 'Exact copy', writtenAt: newAt },
    { pairId: '_', condition: 'Exact copy', writtenAt: newAt },
  ], ssotPrios).map(x => x.pairId)), ['_', 'a']);

  // Guards uses CA_PRIORITY for ordering without changing its filing defaultPrio.
  const guards = parts['heals-guards']();
  const guardPrios = { 'Breaks feature': 1, 'Contradicts guard': 2, 'False positive': 3 };
  const guardRows = [
    { pairId: 'guard-contradiction:0000000000000001', condition: 'Contradicts guard', writtenAt: newAt },
    { pairId: 'guard-blocks-feature:0000000000000002', condition: 'Breaks feature', writtenAt: oldAt },
    { pairId: 'guard-false-positive:0000000000000003', condition: 'False positive', writtenAt: newAt },
  ];
  assert.deepEqual(plain(guards.sortOpen(guardRows, guardPrios).map(x => x.pairId)), [
    'guard-blocks-feature:0000000000000002',
    'guard-contradiction:0000000000000001',
    'guard-false-positive:0000000000000003',
  ]);
  // Without priorities, sortOpen does not silently fall back to cfg.conditions[].priority.
  assert.deepEqual(plain(guards.sortOpen(guardRows).map(x => x.pairId)), [
    'guard-contradiction:0000000000000001',
    'guard-false-positive:0000000000000003',
    'guard-blocks-feature:0000000000000002',
  ]);
  assert.equal(guards.defaultPrio('Contradicts guard'), 'P1');
  assert.equal(guards.defaultPrio('False positive'), 'P2');

  // Batch filing order stays on condition order rather than display recency tie-breaks.
  const otherRun = 'abcdef012345';
  const perf = parts['heals-codeaudit']({
    cfg: {
      name: 'Performance', prefix: 'perf',
      conditions: [
        { label: 'Measured hot', priority: 'P1' },
        { label: 'Repeated work', priority: 'P2' },
        { label: 'Startup work', priority: 'P2' },
        { label: 'Large input', priority: 'P3' },
      ],
    },
  });
  const perfBatch = perf.groupBatchByScan([
    { pairId: 'eager-startup:0000000000000001', condition: 'Startup work', writtenAt: newAt, scanId: otherRun, cardN: 1, card: { title: 'S', body: 'B' } },
    { pairId: 'quadratic-lookup:0000000000000002', condition: 'Repeated work', writtenAt: oldAt, scanId: RUN, cardN: 2, card: { title: 'R', body: 'B' } },
  ], null, null);
  assert.deepEqual(plain(perfBatch.groups.map(g => g.scanId)), [RUN, otherRun]);
});

// Bug it catches (#4966): coverage accounting ignored interrupted and never-submitted pairs, double-counted
// explicit timed_out entries, or inferred bogus counts on resumed runs where submittedPairs < reviewedPairs.
test('heals-coverage accounting separates reviewed, invalid, interrupted and never submitted out of 415', () => {
  const cov = parts['heals-coverage']();
  const baseRun = {
    id: '19bf9ffee313', state: 'timed out', commit: '1'.repeat(40),
    canContinue: false, checkpointReason: 'The current revision differs from the saved revision.',
  };
  const baseCov = {
    scannedFiles: 120, candidateGroupsTotal: 415, handledGroups: 0, includedGroups: 415,
    reviewedGroups: 199, remainingGroups: 216, submittedPairs: 240, reviewedPairs: 199, remainingPairs: 216,
    truncated: false, truncationReason: null,
  };
  // Historical record shape: only 1 invalid_output recorded in unjudged; 40 submitted-unreviewed inferred interrupted.
  const onlyInvalid = [{ pairId: 'swallowed-error:0000000000000001', cause: 'invalid_output' }];
  const a1 = cov.accounting(baseRun, baseCov, onlyInvalid);
  assert.deepEqual(plain(a1), {
    expected: 415, reviewed: 199, remaining: 216, submitted: 240,
    invalid: 1, interrupted: 40, neverSubmitted: 175, otherUnjudged: 0,
  });
  assert.equal(a1.reviewed + a1.invalid + a1.interrupted + a1.neverSubmitted, 415);

  // New record shape: 1 invalid_output + 40 explicit timed_out entries must never double-count interrupted.
  const withExplicit = [
    ...onlyInvalid,
    ...Array.from({ length: 40 }, (_, i) => ({ pairId: `swallowed-error:${String(i + 2).padStart(16, '0')}`, cause: 'timed_out' })),
  ];
  const a2 = cov.accounting(baseRun, baseCov, withExplicit);
  assert.deepEqual(plain(a2), plain(a1));

  // Incomplete coverage summary includes all counts and actionable revision-changed reason.
  const desc = cov.describe(baseRun, baseCov, null, { unjudged: onlyInvalid });
  assert.match(desc, /Reviewed 199 of 415 pairs\. 216 remaining/);
  assert.match(desc, /1 invalid output\./);
  assert.match(desc, /40 interrupted\./);
  assert.match(desc, /175 never submitted\./);
  assert.match(desc, /revision differs/i);
  assert.match(desc, /cannot be credited to the new revision/i);

  // Resumed run where submittedPairs < reviewedPairs must not infer bogus interrupted/neverSubmitted counts.
  const resumed = cov.accounting(
    { ...baseRun, state: 'stopped', resumedFrom: 'aaaaaaaaaaaa' },
    { ...baseCov, submittedPairs: 40, reviewedPairs: 199, remainingPairs: 216 },
    onlyInvalid,
  );
  assert.equal(resumed.invalid, 1);
  assert.equal(resumed.interrupted, 0);
  assert.equal(resumed.neverSubmitted, null);

  // Non-timeout refused items are classified as otherUnjudged, not interrupted.
  const refused = cov.accounting(
    { ...baseRun, state: 'failed' },
    baseCov,
    [...onlyInvalid, ...Array.from({ length: 40 }, (_, i) => ({ pairId: `r:${i}`, cause: 'refused' }))],
  );
  assert.equal(refused.interrupted, 0);
  assert.equal(refused.otherUnjudged, 40);
  assert.equal(refused.neverSubmitted, 175);
});

test('emptyNotice distinguishes filed results from no findings yet (#4970)', () => {
  const fallbacks = parts['heals-fallbacks']();
  const inv = [{ pairId: 'swallowed-error:0000000000000001', cause: 'invalid_output' }];
  const filed18 = Array.from({ length: 18 }, (_, i) => ({ pairId: `p:${i}`, status: 'Filed' }));
  const afterFile = fallbacks.emptyNotice({ run: { id: RUN, state: 'failed' }, open: [], filed: filed18, dismissed: [], unjudged: inv });
  assert.equal(afterFile.filedN, 18);
  assert.match(afterFile.text, /No open .* remain\./);
  assert.match(afterFile.text, /18 findings are in Filed & Landed\./);
  assert.match(afterFile.text, /Review incomplete: 1 unjudged\./);
  assert.match(afterFile.text, /1 invalid output\./);
  assert.doesNotMatch(afterFile.text, /confirmed yet/i);

  const pagedAfterFile = fallbacks.emptyNotice({ run: { id: RUN, state: 'done' }, open: [], filed: [], hidden: { filed: 18 }, dismissed: [], unjudged: [] });
  assert.equal(pagedAfterFile.filedN, 18);
  assert.match(pagedAfterFile.text, /18 findings are in Filed & Landed\./);
  assert.doesNotMatch(pagedAfterFile.text, /Review incomplete/);

  const noFindings = fallbacks.emptyNotice({ run: { id: RUN, state: 'failed' }, open: [], filed: [], dismissed: [], unjudged: inv });
  assert.equal(noFindings.filedN, 0);
  assert.match(noFindings.text, /Review incomplete: 1 unjudged\. No open .* confirmed yet\./);

  const clean = fallbacks.emptyNotice({ run: { id: RUN, state: 'done' }, open: [], filed: [], dismissed: [], unjudged: [] });
  assert.equal(clean.filedN, 0);
  assert.match(clean.text, /^No open .* findings\.$/);
});

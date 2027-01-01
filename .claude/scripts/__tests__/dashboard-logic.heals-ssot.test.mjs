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
vm.runInContext(load('heals-codeaudit.js'), cx);
vm.runInContext(load('heals-ssot.js'), cx);
vm.runInContext(load('heals-fallbacks.js'), cx);
const ssot = parts['heals-ssot']();
const plain = (v) => JSON.parse(JSON.stringify(v));

const RUN = '0123456789ab';

test('fallback filters use their own severity order, tones and filing priorities', () => {
  const audit = parts['heals-fallbacks']();
  const rows = ['Silent degrade', 'Masks missing', 'Hides failure'].map((condition, i) => ({ condition, pairId: String(i) }));
  assert.deepEqual(plain(audit.sortOpen(rows).map(({ condition }) =>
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
  assert.deepEqual(plain(ssot.sortOpen(norm.open).map((x) => x.pairId)), [P1, P2, P3]);
  assert.deepEqual(plain(ssot.filterOpen(norm.open, 'Bypass').map((x) => x.pairId)), [P2]);
  assert.deepEqual(plain(ssot.filterOpen(norm.open, 'P1')), [], 'priority must not match a condition');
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
  assert.match(note, /quota limit reached/);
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
  assert.match(msg, /^Judged 10 of 25 candidate groups across 40 scanned files \(candidate group limit reached\)\./);
  assert.doesNotMatch(msg, /Truncated coverage/i);
  assert.doesNotMatch(msg, /watermark/i);
  assert.match(msg, /Groups beyond the limit were not reviewed yet\./);
  assert.match(msg, /226 non-source/);
  assert.match(msg, /1 symlink\b/);
  assert.match(msg, /7 fixtures/);
  assert.match(msg, /1 parse error\b/);
  assert.match(msg, /4 vendored/);
  assert.match(msg, /2 binary/);
  assert.match(msg, /3 generated/);
  assert.match(msg, /1 non-regular/);
  assert.match(msg, /2 too large/);
  assert.match(msg, /2 custom kind/);
  assert.doesNotMatch(msg, /nonSource|parseErrors|1 symlinks|ignoredZero/);

  const pluralMsg = ssot.coverageNote({
    scannedFiles: 1, candidateGroupsTotal: 1, includedGroups: 1,
    truncated: true, truncationReason: 'max_bytes',
    skipped: { symlinks: 2, fixtures: 1, parseErrors: 3 },
  });
  assert.match(pluralMsg, /^Judged 1 of 1 candidate group across 1 scanned file \(dossier byte limit reached\)\./);
  assert.match(pluralMsg, /2 symlinks/);
  assert.match(pluralMsg, /1 fixture\b/);
  assert.match(pluralMsg, /3 parse errors/);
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

  assert.equal(ssot.runningSteps({ state: 'queued', coverage: null }).pct, 0.1);
  const preScan = ssot.runningSteps({ state: 'running', coverage: null });
  assert.equal(preScan.pct, 0.3);
  assert.equal(preScan.steps[0].status, 'Running');
  assert.equal(preScan.steps[1].status, 'Waiting');
  const judging = ssot.runningSteps({ state: 'running', coverage: { scannedFiles: 12, includedGroups: 3 } });
  assert.equal(judging.pct, 0.6);
  assert.equal(judging.steps[0].status, 'Done');
  assert.equal(judging.steps[1].status, 'Running');
  assert.match(judging.steps[1].desc, /Read-only model reviews candidate groups/);

  // Multi-wave runs show wave progress in step 2 and scale pct across waves; single-wave/invalid values fall back cleanly.
  const w1 = ssot.runningSteps({ state: 'running', coverage: { scannedFiles: 12, includedGroups: 9 }, batch: 1, batches: 3 });
  const w2 = ssot.runningSteps({ state: 'running', coverage: { scannedFiles: 12, includedGroups: 9 }, batch: 2, batches: 3 });
  const w3 = ssot.runningSteps({ state: 'running', coverage: { scannedFiles: 12, includedGroups: 9 }, batch: 3, batches: 3 });
  assert.equal(w1.steps[1].desc, 'Reviewing wave 1 of 3…');
  assert.equal(w2.steps[1].desc, 'Reviewing wave 2 of 3…');
  assert.equal(w3.steps[1].desc, 'Reviewing wave 3 of 3…');
  assert.ok(w1.pct > 0.3 && w1.pct < w2.pct && w2.pct < w3.pct && w3.pct <= 0.85, 'wave progress scales monotonically');
  const overWave = ssot.runningSteps({ state: 'running', coverage: { scannedFiles: 12, includedGroups: 9 }, batch: 5, batches: 3 });
  assert.equal(overWave.steps[1].desc, 'Reviewing wave 3 of 3…');
  assert.equal(overWave.pct, 0.85);
  assert.equal(ssot.runningSteps({ state: 'running', coverage: { scannedFiles: 12, includedGroups: 3 }, batch: 1, batches: 1 }).pct, 0.6);
  assert.equal(ssot.runningSteps({ state: 'running', coverage: { scannedFiles: 12, includedGroups: 3 }, batch: 0, batches: 3 }).pct, 0.6);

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

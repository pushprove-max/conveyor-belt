// SPDX-License-Identifier: Apache-2.0
// The batch sheet's pure logic (parts/heals-cards.js and parts/heals-sheet.js): wave partitioning (> 400, file
// cohesion), sequential wave --count, per-wave titles, partial wave failure retention, sheet quick-keep, smart
// selection, per-project action chunking, harm cap guardrails, and unanswered-filing judgment (listNow and
// judgeFiling), called with plain data.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const load = (f) => readFileSync(new URL(`../../dashboard/parts/${f}`, import.meta.url), 'utf8');
const parts = {}, win = { DASH_APP: { part: (name, fn) => { parts[name] = fn; } } };
const cx = vm.createContext({ window: win, WeakMap });
vm.runInContext(load('heals-audit.js'), cx);
vm.runInContext(load('heals-cards.js'), cx);
vm.runInContext(load('heals-sheet.js'), cx);
const cards = parts['heals-cards']();
const { listNow, judgeFiling } = parts['heals-sheet']({});
const plain = (x) => JSON.parse(JSON.stringify(x));

// A GET part?tab=heals answer for project sample: the list's entries left (ids), batched and the dropped record.
const answer = (ids, batched, dropped) => ({ panels: { declined: { error: null, data: { heals: [{ repo: 'sample', readAt: '2026-12-10T10:00:00Z',
  entries: ids.map((id) => ({ id })), batched, dropped, docs: { entries: [], batched: {} } }] } } } });
const SH = { repo: 'sample', list: 'batch' };

// Bug it catches: a batch card that landed before the list was read again has its entries moved to the dropped record
// (healsbatchgone(), why fixed, filed: its card id); the sheet counted only the list's batched, so it said 1 of 3 entries
// were filed in 1 card, and that the landed card's entries left with no batch card. A hand drop (why dropped) is no filing.
test('judgeFiling: entries a landed batch card moved to the dropped record count as filed, in their own card', () => {
  const now = listNow(answer([], { bug1: 101 }, [
    { id: 'bug2', dropped: { time: '2026-12-10T09:59:00Z', why: 'fixed', filed: 'c-landed', batch: 102 } },
    { id: 'cln', dropped: { time: '2026-12-10T09:59:00Z', why: 'dropped' } },
  ]), SH);
  // A JSON copy: the part runs in its own realm, whose arrays deepEqual does not match with this one's.
  assert.deepEqual(plain(judgeFiling(['bug1', 'bug2', 'cln'], now)), { gone: ['bug1', 'bug2', 'cln'], filed: ['bug1', 'bug2'], cards: 2, still: 0 });
});

const mkRow = (id, place, repo = 'sample') => ({ key: `${repo}:${id}`, place, e: { id, repo } });

// Bug it catches: keeping > 400 entries either failed server validation (> 400 IDs in one POST) or naively sliced
// entries across waves, splitting entries from the same file into different waves instead of preserving file cohesion.
test('partitionWaves: groups by primary file first, preserves file cohesion across <= 400 waves, and splits > 400 single files', () => {
  assert.deepEqual(plain(cards.partitionWaves([])), []);
  // Interleaved entries across three files: a.js (250), b.js (250), c.js (100) -> 600 entries.
  // File cohesion keeps a.js and c.js together in wave 1 (350) and b.js intact in wave 2 (250).
  const mixed = [];
  for (let i = 0; i < 250; i += 1) {
    mixed.push(mkRow(`a${i}`, `src/a.js:${i + 1}-${i + 5}`));
    mixed.push(mkRow(`b${i}`, `src/b.js:${i + 1}`));
    if (i < 100) mixed.push(mkRow(`c${i}`, `src/c.js:${i + 1}`));
  }
  const waves = cards.partitionWaves(mixed);
  assert.equal(waves.length, 2, 'packs 600 entries into 2 waves');
  assert.ok(waves.every((w) => w.length >= 1 && w.length <= 400), 'every wave is <= 400');
  assert.equal(waves[0].length + waves[1].length, 600, 'no entry lost or duplicated');
  assert.equal(waves[0][0].e.id, 'a0', 'preserves first input entry as wave 1 item 0');
  // Every file with <= 400 entries appears in exactly one wave.
  const waveFiles = waves.map((w) => new Set(w.map((r) => cards.primaryFileOf(r))));
  assert.deepEqual([...waveFiles[0]].sort(), ['src/a.js', 'src/c.js']);
  assert.deepEqual([...waveFiles[1]].sort(), ['src/b.js']);

  // Single file exceeding 400 (450 entries) slices into 400 + 50, and a trailing 100-entry file shares wave 2.
  const big = [
    ...Array.from({ length: 450 }, (_, i) => mkRow(`big${i}`, `src/big.js:${i + 1}`)),
    ...Array.from({ length: 100 }, (_, i) => mkRow(`sm${i}`, `src/small.js:${i + 1}`)),
  ];
  const bigWaves = cards.partitionWaves(big);
  assert.deepEqual(plain(bigWaves.map((w) => w.length)), [400, 150]);
  assert.ok(bigWaves[0].every((r) => cards.primaryFileOf(r) === 'src/big.js'));
  assert.equal(bigWaves[1].filter((r) => cards.primaryFileOf(r) === 'src/small.js').length, 100);
});

// Bug it catches: countOf refused > 400 sets instead of summing sequential file-grouped wave counts, or kept asking
// later waves after a wave failed or after filing started.
test('countOf: chunks > max entries sequentially across waves, sums counts, and stops on failure or active filing', async () => {
  const wasMax = win.DASH_APP.healsMax.batch;
  win.DASH_APP.healsMax.batch = 3;
  try {
    const items = [mkRow('h1', 'a.js:1'), mkRow('h2', 'b.js:1'), mkRow('h3', 'a.js:9'), mkRow('h4', 'b.js:9'), mkRow('h5', 'c.js:1')];
    const asks = [], progress = [];
    const sh = { list: 'batch', repo: 'sample', area: 'area:board' };
    let busy = false;
    const post = (_url, body) => {
      asks.push([...body.args]);
      return Promise.resolve({ ok: true, status: 200, text: () => Promise.resolve(String(asks.length === 1 ? 2 : 3)) });
    };
    const redraw = () => { if (sh.count && sh.count.flying) progress.push([sh.count.wave, sh.count.waves]); };
    assert.equal(cards.countOf(sh, items, () => busy, post, redraw), null);
    await new Promise((r) => setTimeout(r, 0));
    assert.equal(asks.length, 2, '5 items with max 3 sends 2 sequential wave counts');
    assert.deepEqual(asks[0], ['batch', 'area:board', '--count', 'h1', 'h3', 'h5'], 'wave 1 keeps a.js together plus fitting c.js');
    assert.deepEqual(asks[1], ['batch', 'area:board', '--count', 'h2', 'h4'], 'wave 2 keeps b.js together');
    assert.deepEqual(progress, [[2, 2]], 'reports live wave progress before wave 2');
    assert.equal(cards.countOf(sh, items, () => busy, post, redraw), 5, 'returns summed card count across waves');

    // A set at the limit asks once without splitting into waves.
    const oneAsks = [], shOne = { list: 'batch', repo: 'sample', area: 'area:board' };
    assert.equal(cards.countOf(shOne, items.slice(0, 3), false, (_u, body) => {
      oneAsks.push([...body.args]);
      return Promise.resolve({ ok: true, status: 200, text: () => Promise.resolve('1') });
    }, () => {}), null);
    await new Promise((r) => setTimeout(r, 0));
    assert.equal(oneAsks.length, 1, '3 items with max 3 sends 1 ask');
    assert.equal(oneAsks[0].length, 3 + 3);

    // Wave 1 fails -> wave 2 is never asked and count stays null.
    const shFail = { list: 'docs', repo: 'sample', area: 'area:docs' };
    const failAsks = [];
    cards.countOf(shFail, items, false, (_u, body) => {
      failAsks.push([...body.args]);
      return Promise.resolve({ ok: false, status: 500, text: () => Promise.resolve('err') });
    }, () => {});
    await new Promise((r) => setTimeout(r, 0));
    assert.equal(failAsks.length, 1, 'stops after wave 1 failure');
    assert.equal(failAsks[0][0], 'docs', 'uses docs subcommand for docs sheets');
    assert.equal(shFail.count.n, null);

    // Filing starts mid-count -> wave 2 is aborted without sending.
    const shAbort = { list: 'batch', repo: 'sample', area: 'area:board' };
    const abortAsks = [];
    let resolveW1;
    cards.countOf(shAbort, items, () => busy, (_u, body) => {
      abortAsks.push([...body.args]);
      return new Promise((r) => { resolveW1 = r; });
    }, () => {});
    busy = true;
    resolveW1({ ok: true, status: 200, text: () => Promise.resolve('2') });
    await new Promise((r) => setTimeout(r, 0));
    assert.equal(abortAsks.length, 1, 'aborts wave 2 when filing starts');
    assert.equal(shAbort.count.flying, false);
  } finally {
    win.DASH_APP.healsMax.batch = wasMax;
  }
});

// Bug it catches: partial wave failure either lost unfiled entries, re-sent already-filed wave 1 entries, or failed
// to preserve previously unchecked entries in the sheet.
test('runWaves and retainUnfiled: reports live wave progress and retains only unfiled entries on partial failure or no answer', async () => {
  const waves = [
    [mkRow('h1', 'a.js:1'), mkRow('h2', 'a.js:2')],
    [mkRow('h3', 'b.js:1'), mkRow('h4', 'b.js:2')],
    [mkRow('h5', 'c.js:1')],
  ];
  let shKeys = ['sample:h1', 'sample:h2', 'sample:h3', 'sample:h4', 'sample:h5', 'sample:off1'];
  let shKeep = new Set(['sample:h1', 'sample:h2', 'sample:h3', 'sample:h4', 'sample:h5']);
  const seenProgress = [], sentWaves = [];

  const out = await cards.runWaves(waves, async (wave, idx) => {
    sentWaves.push(idx);
    if (idx === 0) return { ok: true, said: 'filed #101' };
    return { ok: false, said: 'rate limited' };
  }, {
    onProgress: (n, total) => seenProgress.push(`Wave ${n} of ${total}`),
    onWaveOk: (wave) => {
      const next = cards.retainUnfiled(shKeys, shKeep, wave.map((r) => r.key));
      shKeys = next.keys;
      shKeep = next.keep;
    },
  });

  assert.deepEqual(seenProgress, ['Wave 1 of 3', 'Wave 2 of 3']);
  assert.deepEqual(sentWaves, [0, 1], 'wave 3 is never sent after wave 2 fails');
  assert.equal(out.status, 'failed');
  assert.equal(out.filedWaves, 1);
  assert.equal(out.filedItems.length, 2);
  assert.equal(out.remainingItems.length, 3);
  assert.equal(out.error, 'rate limited');
  assert.deepEqual(plain(shKeys), ['sample:h3', 'sample:h4', 'sample:h5', 'sample:off1'], 'drops filed wave 1 and keeps unfiled + unchecked');
  assert.deepEqual([...shKeep], ['sample:h3', 'sample:h4', 'sample:h5'], 'unchecked entry stays unchecked');

  // Unanswered wave 2 stops before wave 3 and separates pendingWave from laterItems.
  const noAns = await cards.runWaves(waves, async (_wave, idx) => (idx === 0 ? { ok: true, said: 'ok' } : { noAnswer: true }));
  assert.equal(noAns.status, 'no-answer');
  assert.equal(noAns.waveIndex, 1);
  assert.deepEqual(noAns.pendingWave.map((r) => r.e.id), ['h3', 'h4']);
  assert.deepEqual(noAns.laterItems.map((r) => r.e.id), ['h5']);
});

// Bug it catches: sheet quick-keep buttons miscounted First 100 / First 400 / All / None or re-checked unchecked rows
// when trimming an over-400 kept set with Keep first 400.
test('quickKeep: First 100, First 400, All, None, and Keep first 400 on a kept subset', () => {
  const keys = Array.from({ length: 520 }, (_, i) => `sample:h${i}`);
  assert.equal(cards.quickKeep(keys, 'first100').size, 100);
  assert.equal(cards.quickKeep(keys, 'first400').size, 400);
  assert.equal(cards.quickKeep(keys, 'all').size, 520);
  assert.equal(cards.quickKeep(keys, 'none').size, 0);
  assert.equal(cards.quickKeep(keys.slice(0, 30), 'first100').size, 30, 'caps cleanly when fewer than 100 exist');
  // Trimming a 450-item kept subset (starting at h50) keeps h50..h449 without re-checking h0..h49.
  const keptSubset = keys.slice(50, 500);
  const trimmed = [...cards.quickKeep(keptSubset, 'first400')];
  assert.equal(trimmed.length, 400);
  assert.equal(trimmed[0], 'sample:h50');
  assert.equal(trimmed[399], 'sample:h449');
});

// Bug it catches: Select visible page dropped off-page checks or misreported indeterminate state, or First 400 / All
// matching / Clear selected the wrong slice across paginated matching rows.
test('pickKeys and visiblePageState: visible page toggle preserves off-page picks; First 400, All matching and Clear act on matching rows', () => {
  const all = Array.from({ length: 520 }, (_, i) => `sample:h${i}`);
  const page1 = all.slice(0, 100);
  const offPage = new Set(['sample:h450']);

  // Checking visible page adds page1 while keeping off-page h450.
  const afterOn = cards.pickKeys(offPage, page1, all, 'page-on');
  assert.equal(afterOn.size, 101);
  assert.equal(afterOn.has('sample:h450'), true);
  assert.deepEqual(plain(cards.visiblePageState(afterOn, page1)), { count: 100, checked: true, indeterminate: false });

  // Unchecking one visible row sets indeterminate.
  afterOn.delete('sample:h0');
  assert.deepEqual(plain(cards.visiblePageState(afterOn, page1)), { count: 100, checked: false, indeterminate: true });

  // Unchecking visible page clears page1 while preserving off-page h450.
  const afterOff = cards.pickKeys(afterOn, page1, all, 'page-off');
  assert.deepEqual([...afterOff], ['sample:h450']);
  assert.deepEqual(plain(cards.visiblePageState(afterOff, page1)), { count: 100, checked: false, indeterminate: false });

  // First 400 replaces selection with a single clean 400-entry wave (even when off-page rows were checked).
  const first400 = cards.pickKeys(new Set(['sample:h519']), page1, all, 'first400');
  assert.equal(first400.size, 400);
  assert.equal(first400.has('sample:h0'), true);
  assert.equal(first400.has('sample:h519'), false);

  // All matching selects all 520; Clear empties selection.
  assert.equal(cards.pickKeys(first400, page1, all, 'all').size, 520);
  assert.equal(cards.pickKeys(first400, page1, all, 'clear').size, 0);
});

// Bug it catches: a multi-wave filing sent the same title with the whole kept count to every wave (colliding issue
// titles and wrong counts per wave), or pushed a long custom title past healsbatch's 200-character --title cap.
test('waveTitle: gives each wave its own wave number and count, distinguishes custom wave titles, and stays <= 200 chars', () => {
  assert.equal(cards.waveTitle({ docs: false, areaName: 'Board', customTitle: null, waveIndex: 0, totalWaves: 1, waveCount: 5 }),
    'Self-heals batch: Board (5 entries)');
  assert.equal(cards.waveTitle({ docs: true, areaName: '', customTitle: null, waveIndex: 0, totalWaves: 1, waveCount: 1 }),
    'Docs sweep: no area (1 entry)');
  assert.equal(cards.waveTitle({ docs: false, areaName: 'Board', customTitle: null, waveIndex: 0, totalWaves: 2, waveCount: 250 }),
    'Self-heals batch: Board (wave 1 of 2, 250 entries)');
  assert.equal(cards.waveTitle({ docs: false, areaName: 'Board', customTitle: null, waveIndex: 1, totalWaves: 2, waveCount: 170 }),
    'Self-heals batch: Board (wave 2 of 2, 170 entries)');
  assert.equal(cards.waveTitle({ docs: true, areaName: 'Board', customTitle: null, waveIndex: 1, totalWaves: 2, waveCount: 1 }),
    'Docs sweep: Board (wave 2 of 2, 1 entry)');
  assert.equal(cards.waveTitle({ docs: false, areaName: 'Board', customTitle: '  Fix lint  ', waveIndex: 0, totalWaves: 1, waveCount: 5 }),
    'Fix lint');
  assert.equal(cards.waveTitle({ docs: false, areaName: 'Board', customTitle: 'Fix lint', waveIndex: 0, totalWaves: 2, waveCount: 250 }),
    'Fix lint (wave 1 of 2)');
  assert.equal(cards.waveTitle({ docs: false, areaName: 'Board', customTitle: 'Fix lint', waveIndex: 1, totalWaves: 2, waveCount: 170 }),
    'Fix lint (wave 2 of 2)');
  assert.equal(cards.waveTitle({ docs: false, areaName: 'Board', customTitle: '   ', waveIndex: 0, totalWaves: 2, waveCount: 10 }), '');
  const longCustom = `${'x'.repeat(190)} trailing`;
  const capped = cards.waveTitle({ docs: false, areaName: 'Board', customTitle: longCustom, waveIndex: 0, totalWaves: 2, waveCount: 250 });
  assert.ok(capped.length <= 200, `expected <= 200 chars, got ${capped.length}`);
  assert.equal(capped, capped.trim(), 'capped wave title has no leading/trailing spaces');
  assert.ok(capped.endsWith(' (wave 1 of 2)'), `keeps wave suffix: ${capped}`);
});

// Bug it catches: send() action chunking sent > cap IDs in one control POST or mixed two projects into one request.
test('actionWaves: chunks drop, harm, fixed and again rows per project by the action cap', () => {
  const rows = [
    ...Array.from({ length: 450 }, (_, i) => mkRow(`h${i}`, `a.js:${i}`, 'sample')),
    ...Array.from({ length: 12 }, (_, i) => mkRow(`o${i}`, `b.js:${i}`, 'other')),
  ];
  const dropSteps = cards.actionWaves(rows, win.DASH_APP.healsMax.drop);
  assert.deepEqual(plain(dropSteps.map(([repo, xs]) => [repo, xs.length])), [['sample', 400], ['sample', 50], ['other', 12]]);
  const harmSteps = cards.actionWaves(rows.slice(445), win.DASH_APP.healsMax.harm);
  assert.deepEqual(plain(harmSteps.map(([repo, xs]) => [repo, xs.length])), [['sample', 5], ['other', 10], ['other', 2]]);
  const againSteps = cards.actionWaves(rows.slice(0, 3), 1);
  assert.deepEqual(plain(againSteps.map(([repo, xs]) => [repo, xs.length])), [['sample', 1], ['sample', 1], ['sample', 1]]);
  assert.deepEqual(plain(cards.actionWaves(rows.slice(0, 2)).map(([repo, xs]) => [repo, xs.length])), [['sample', 1], ['sample', 1]]);
  assert.deepEqual(plain(cards.actionWaves([], 400)), []);
});

// Bug it catches: bulk selection > 10 entries allowed Move up to harm to submit past healsMax.harm (10), or Trim to 10
// failed to keep the first 10 selected entries in order.
test('harmGuard and trimKeys: allows <= 10, blocks > 10 with max 10 hint, and trims to first 10', () => {
  assert.deepEqual(plain(cards.harmGuard(10)), { over: false, max: 10, excess: 0, hint: '' });
  const over = cards.harmGuard(13);
  assert.equal(over.over, true);
  assert.equal(over.max, 10);
  assert.equal(over.excess, 3);
  assert.match(over.hint, /max 10/);

  const ordered = Array.from({ length: 15 }, (_, i) => `sample:h${i}`);
  const trimmed = [...cards.trimKeys(ordered)];
  assert.equal(trimmed.length, 10);
  assert.deepEqual(trimmed, ordered.slice(0, 10));
});

// SPDX-License-Identifier: Apache-2.0
// The Commit patterns box's rules that use no page (parts/tests-patterns.js landedRow(), effLine() and patternRow()):
// the Recurrence text and the Outcome chip of a landed pattern from its tracked entry (psnap(), pylib/snapshot/suite.py),
// the box's line of how many counted landed patterns are Lower after, the drawer's Matches chip of a matched
// pattern, a card's similar-rule note under its title, the pattern's Also fits line with the sample commits, and the
// patterns of the tiers and of the Closed and Earlier patterns folds (openOf(), closedOf(), earlierOf()). The part is run in a bare context that gives it only DASH_APP.part, so no page is built.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

let api = null;
// The store's patterns that tests() gives: none, unless a case sets them.
let storePatterns = [];
// num, obj, list and plural as panels/tests.js gives them to the part; tests(), field(), button(), filedOf() (no card
// filed) and editor() as stubs, with the patterns of storePatterns in the store, for patternRow().
const shared = {
  S: {}, ACTS: {},
  tests: () => ({ patternScan: { patterns: storePatterns } }),
  field: () => ({}), button: (_, cls, act) => ({ cls, dataset: { act } }), filedOf: () => null,
  editor: () => ({ cls: 'editor' }), editOf: () => null,
  plural: (k, one, many) => `${k} ${k === 1 ? one : many}`,
  num: (v) => (typeof v === 'number' && Number.isFinite(v) ? v : null),
  obj: (v) => (v && typeof v === 'object' && !Array.isArray(v) ? v : null),
  list: (v) => (Array.isArray(v) ? v : []),
};
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/tests-patterns.js', import.meta.url), 'utf8'),
  { window: { DASH_APP: { part: (name, fn) => { api = fn(shared); } } } });
const X = { id: 'p', signature: 'gnu-only-call', signatureKnown: true };
test('proposalRows: searching a local edit must not select sibling cards or sort unknown rates first', () => {
  const pats = [{ id: 'a', tier: 'LINT', severity: 'P1' }, { id: 'b', tier: 'REFACTOR', severity: 'P3', baselinePerWeek: 2 }];
  const cards = [{ n: 3, pattern: 'a' }, { n: 1, pattern: 'a' }, { n: 2, pattern: 'b' }];
  const edits = new Map([[3, { title: 'Edited text' }]]);
  const ids = (f) => Array.from(api.proposalRows(pats, cards, edits, f), (r) => r.c.n);
  assert.deepEqual(ids({}), [2, 1, 3]);
  assert.deepEqual(ids({ sort: 'number' }), [1, 2, 3]);
  assert.deepEqual(ids({ sort: 'severity' }), [1, 3, 2]);
  assert.deepEqual(ids({ query: 'EDITED', tier: 'LINT' }), [3]);
  assert.equal(api.proposalRows(pats, cards, edits, { query: 'edited' })[0].pairing,
    'Multi-card pattern (1 of 2 · paired with #1)', 'search must not hide the paired card number');
  assert.deepEqual(ids({ query: 'edited', tier: 'REFACTOR' }), []);
});

test('impactRow: a zero baseline cannot give a percentage change', () => {
  const t = { before: { hits: 0, exposed: 40 }, after: { hits: 1, exposed: 50 }, outcome: 'Not lower after' };
  assert.equal(api.impactRow(X, t).rate, '0 of 40 → 1 of 50');
});
const row = (t) => ({ ...api.landedRow(t, X) });
// A plain-data node for ctx.h in the patternRow() cases: its parts kept in kids, its attributes and events dropped.
const node = (tag, cls, text) => ({ tag, cls, text, dataset: {}, kids: [], setAttribute() {}, addEventListener() {},
  append(...k) { this.kids.push(...k); } });

// Bug it catches (issue 3094): a landed pattern shown with the two rates a week of other counts (the model's number
// before, the code's after) and Helped, not the hits and exposed commits the counter counted on each side.
test('landedRow: a counted pattern shows its hits of exposed commits on each side and its outcome', () => {
  assert.deepEqual(row({ id: 'p', before: { hits: 2, exposed: 50 }, after: { hits: 0, exposed: 120 }, outcome: 'Lower after', estimate: null }),
    { rate: '2 of 50 commits before, 0 of 120 after', word: 'Lower after', tone: 'ok' });
});

// Bug it catches: a record kept with only the old rates a week shown as a count (or as Waiting for commits), not as
// an estimate.
test('landedRow: a record with only the old rates shows them as an estimate', () => {
  assert.deepEqual(row({ id: 'p', before: null, after: null, outcome: null, estimate: { baselinePerWeek: 2, afterPerWeek: 0.5 } }),
    { rate: 'Before → After: 2 → 0.5 a week, estimate', word: 'Estimate', tone: 'quiet' });
});

// Bug it catches: a count the time limit ended shown as Waiting for commits, or with numbers it does not have.
test('landedRow: a count the time limit ended shows that state and no numbers', () => {
  assert.deepEqual(row({ id: 'p', before: null, after: null, outcome: 'Rate not available: time limit', estimate: null }),
    { rate: 'No numbers: the count was ended', word: 'Rate not available: time limit', tone: 'quiet' });
});

// Bug it catches: a count the time limit ended taken as a counted landed pattern in the box's line, so one such
// pattern read "Lower after: 0 of 1 counted landed pattern" while the table shows no numbers for it.
test('effLine: a count the time limit ended is not a counted landed pattern', () => {
  const ended = { id: 'e', before: null, after: null, outcome: 'Rate not available: time limit', estimate: null };
  assert.equal(api.effLine([ended]), 'No landed pattern has a count after it yet.');
  assert.equal(api.effLine([ended, { id: 'p', before: { hits: 2, exposed: 50 }, after: { hits: 0, exposed: 120 }, outcome: 'Lower after' }]),
    'Lower after: 1 of 1 counted landed pattern.');
});

// Bug it catches (issue 3094): the drawer's row of a pattern whose MATCH line the scan tested on its proof commits
// has no Matches chip (or one that says "proven"), or a pattern with no matchProof (not matched, or no MATCH line)
// gets one anyway. patternRow() is run with a ctx of plain objects: chip() gives {chip, tone}, so the row's chips are
// read with no page.
test('patternRow: a matched pattern has the Matches chip of its proof commits, another pattern none', () => {
  shared.S.ctx = { h: node, chip: (chip, tone) => ({ chip, tone }), text: { fill: (el) => el } };
  const chips = (p) => api.patternRow({ id: 's' }, { severity: 'P2', target: 'a.sh', summary: 's', ...p }, [], { why: new Map() }, '')
    .kids[0].kids.filter((k) => k && k.chip && k.chip.startsWith('Matches'));
  assert.deepEqual(chips({ id: 'm', match: 'x', matchGlob: '*.sh', matchProof: { shows: 2, of: 3 } }),
    [{ chip: 'Matches 2 of 3 proof commits', tone: 'ok' }]);
  assert.deepEqual(chips({ id: 'n', match: null, matchProof: null }), []);
});

// Bug it catches (issue 3093): the drawer shows no recent commit that a pattern's detector also fits, shows a wrong
// count or head, leaves out the time-limit ending or the sample's file and line, draws a sample commit with no link to
// it, links a sample's file and line to HEAD (where the line may have moved or gone) and not to the sample's own
// commit, or draws an Also fits line for a pattern with alsoFits null. fill() keeps its text on the plain object; the
// links are the real text part's (parts/app-text.js codeEl() and linkTo(), on plain-data nodes), so no page is built.
test('patternRow: the Also fits line and its linked sample commits, the 0-hit line, the time-limit ending, none for null', () => {
  const app = { h: node, bind: (f) => f() };
  vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/app-text.js', import.meta.url), 'utf8'),
    { window: { DASH_APP: { core: (fn) => Object.assign(app, fn(app)) } } });
  shared.S.ctx = { h: node, chip: (chip, tone) => ({ chip, tone }), text: { ...app.findingText, fill: (el, s) => Object.assign(el, { said: s }) } };
  const head = 'abcdef0123456789abcdef0123456789abcdef01', repo = 'https://github.com/example/repo';
  const sha = (d) => d.repeat(40), sample = [['1', 'a.sh', 4], ['2', 'src/b.sh', 9], ['3', 'c.sh', 12]].map(([d, file, line]) => ({ sha: sha(d), file, line }));
  const also = (alsoFits) => api.patternRow({ id: 's' }, { id: 'p', severity: 'P2', target: 'a.sh', summary: 's', alsoFits }, [], { why: new Map() }, repo)
    .kids.find((k) => k && k.dataset && k.dataset.item === 'also');
  const ul = also({ hits: 3, commits: 500, days: 3, partial: false, head, sample });
  assert.equal(ul.kids[0].said, 'Also fits 3 of the 500 commits through abcdef0 (3 days)');
  assert.deepEqual(ul.kids.slice(1).map((li) => [li.kids[0].href, li.kids[0].kids[0].text, li.kids[2].href, li.kids[2].kids[0].text]), [
    [`${repo}/commit/${sha('1')}`, '1111111', `${repo}/blob/${sha('1')}/a.sh#L4`, 'a.sh:4'],
    [`${repo}/commit/${sha('2')}`, '2222222', `${repo}/blob/${sha('2')}/src/b.sh#L9`, 'src/b.sh:9'],
    [`${repo}/commit/${sha('3')}`, '3333333', `${repo}/blob/${sha('3')}/c.sh#L12`, 'c.sh:12']]);
  const none = also({ hits: 0, commits: 500, days: 3, partial: false, head, sample: [] });
  assert.deepEqual(none.kids.map((k) => k.said), ['Fits no other commit of the 500 through abcdef0 (3 days)']);
  assert.equal(also({ hits: 1, commits: 40, days: 0.5, partial: true, head, sample: sample.slice(0, 1) }).kids[0].said,
    'Also fits 1 of the 40 commits through abcdef0 (0.5 days), stopped at the time limit');
  assert.equal(also(null), undefined);
});

// Bug it catches (issue 3092): a card whose RULE is like a rule the project has (its note, psnotes(),
// lib/patternscan.sh) shows no note in the drawer, or shows it somewhere other than under its title (after the body,
// or on another card, or not at all on a card that has proof commits), or a card with no note gets an empty line.
// The card's row is drawn by patternRow() with a ctx of plain nodes; fill() keeps its text, so the row's parts are
// read in order with no page.
test('patternRow: a card\'s similar-rule note shows under its title, a card with no note has none', () => {
  shared.S.ctx = { h: node, chip: (chip, tone) => ({ chip, tone }), textRows: (s, cls) => node('div', cls, s),
    text: { fill: (el, s) => { el.text = s; return el; } } };
  const NOTE = 'Similar to a rule you have, in `.conveyor/rules/a.md`: Never call sed -i.';
  const SHA = 'abc1234def5678abc1234def5678abc1234def56';
  const cards = [{ n: 1, title: 'Lint sed', pattern: 'p', proof: [SHA], body: 'B1', note: NOTE },
    { n: 2, title: 'Other', pattern: 'p', proof: [], body: 'B2', note: null }];
  const ul = api.patternRow({ id: 's' }, { id: 'p', severity: 'P2', target: 'a.sh', summary: 's' }, cards,
    { why: new Map(), edits: new Map(), cards: new Set() }, '').kids.find((k) => k && k.cls === 'tests-list tests-patterns-cards');
  const parts = (li) => li.kids.filter((k) => k && typeof k === 'object').map((k) => [k.cls, k.text]);
  const [one, two] = ul.kids.map(parts);
  const at = (xs, cls) => xs.findIndex(([c]) => c === cls);
  // The diagnosis and rule overlap must precede proof and actions.
  assert.deepEqual(one.slice(at(one, 'vfy-title'), at(one, 'why-block tests-patterns-body')), [
    ['vfy-title', undefined], ['tests-patterns-summary', 's'], ['tests-fact tests-patterns-note', undefined], ['vfy-footer', undefined]]);
  assert.deepEqual(ul.kids[0].kids.find((k) => k.cls === 'tests-fact tests-patterns-note').kids.map((k) => k.text), ['Rule overlap: ', NOTE]);
  assert.equal(ul.kids[0].kids[1].kids[1].text, 'Lint sed');
  const proof = ul.kids[0].kids.find((k) => k.cls === 'vfy-footer').kids[0];
  assert.deepEqual(proof.kids.map((k) => k.text), ['Proof:', SHA.slice(0, 7)]);
  assert.equal(at(two, 'tests-fact tests-patterns-note'), -1);
});

// Bug it catches (issue 3258): a card of a pattern that a scan closed could be checked and edited, and so sent in the
// filing request, which the build machine refuses (psheld(), lib/patternscan.sh); and the row did not say why. The
// row of a closed pattern must show Closed with its reason, no Dismiss row, and a card with its box off and no editor;
// the same card of a proposed pattern can be chosen and edited.
test('patternRow: a card of a closed pattern can be neither chosen nor edited, and the row shows Closed with the reason', () => {
  shared.S.ctx = { h: node, chip: (chip, tone) => ({ chip, tone }), textRows: (s, cls) => node('div', cls, s),
    text: { fill: (el, s) => { el.text = s; return el; } } };
  const WHY = 'its target gone/a.sh is no longer in the project';
  const draw = () => api.patternRow({ id: 's' }, { id: 'p', severity: 'P2', target: 'gone/a.sh', summary: 's' },
    [{ n: 1, title: 'Lint it', pattern: 'p', proof: [], body: 'B', note: null }],
    { why: new Map(), edits: new Map(), cards: new Set([1]) }, '');
  const card = (row) => row.kids.find((k) => k && k.cls === 'tests-list tests-patterns-cards').kids[0];
    const hasEditor = (row) => card(row).kids.find((k) => k.cls === 'vfy-footer').kids.some((k) => k.cls === 'editor');
  try {
    storePatterns = [{ id: 'p', status: 'closed', closedReason: WHY }];
    const shut = draw(), box = card(shut).kids.find((k) => k && k.tag === 'input');
    assert.equal(box.disabled, true);
    assert.equal(box.checked, false);
    assert.equal(hasEditor(shut), false);
    const canDismiss = (row) => row.kids[0].kids.some((k) => k?.dataset?.act === 'pattern-dismiss');
    assert.equal(canDismiss(shut), false);
    assert.deepEqual(shut.kids[0].kids.filter((k) => k && (k.chip === 'Closed' || k.cls === 'tests-patterns-why')).map((k) => k.chip || k.text),
      ['Closed', WHY]);
    storePatterns = [{ id: 'p', status: 'proposed', closedReason: null }];
    const open = draw();
    assert.equal(canDismiss(open), true);
    assert.equal(card(open).kids.find((k) => k && k.tag === 'input').disabled, false);
    assert.equal(hasEditor(open), true);
  } finally { storePatterns = []; }
});

// Bug it catches (issue 3259): the Closed patterns fold listed the store's closed patterns in the store's order (the
// order the scans last wrote them), not the newest closedAt first, or a pattern of another status; and the drawer's
// tiers kept a closed pattern of the scan. Bug it catches (review of 3255, F2): the fold kept only the newest 50, so
// with 66 closed patterns 16 were on no part of the Board.
test('closedOf: every closed pattern, newest closedAt first; openOf: the scan\'s patterns but the closed ones', () => {
  const at = (n) => new Date(Date.UTC(2026, 0, 1) + n * 86400000).toISOString();
  const xs = [{ id: 'p', status: 'proposed', closedAt: at(99) }, { id: 'd', status: 'dismissed' },
    ...Array.from({ length: 66 }, (_, n) => ({ id: `c${n}`, status: 'closed', closedAt: at((n * 7) % 66) })), { id: 'u', status: 'closed', closedAt: null }];
  const ids = api.closedOf(xs).map((x) => x.id), want = Array.from({ length: 66 }, (_, n) => n).sort((a, b) => ((b * 7) % 66) - ((a * 7) % 66)).map((n) => `c${n}`);
  assert.deepEqual(ids, [...want, 'u'], 'store of 66 dated closed patterns, one undated, a proposed and a dismissed one');
  assert.deepEqual(api.openOf([{ id: 'p' }, { id: 'c0' }, { id: 'd' }], xs).map((x) => x.id), ['p', 'd'], 'scan patterns p, c0 (closed) and d (dismissed)');
});

// Bug it catches (review of 3255, F1): a pattern of the store still proposed that the newest scan does not give (a
// legacy proposal of an older scan, not yet closed by the age rule) was on no part of the Board.
test('earlierOf: the store\'s proposed, filed and dismissed patterns the newest scan does not give, newest written first', () => {
  const xs = [{ id: 'legacy-a', status: 'proposed' }, { id: 'kept', status: 'proposed' }, { id: 'old-filed', status: 'filed' },
    { id: 'shut', status: 'closed' }, { id: 'done', status: 'landed' }, { id: 'no', status: 'dismissed' }, { id: 'legacy-b', status: 'proposed' }, 'bad'];
  assert.deepEqual(api.earlierOf({ patterns: [{ id: 'kept', summary: 'Kept.', target: 'a.sh' }] }, xs).map((x) => x.id), ['legacy-b', 'no', 'old-filed', 'legacy-a'],
    'newest scan gives kept; the store also holds legacy-a, legacy-b (proposed), old-filed, no (dismissed), shut (closed), done (landed)');
  assert.deepEqual(api.earlierOf(null, xs).map((x) => x.id), ['legacy-b', 'no', 'old-filed', 'kept', 'legacy-a'], 'no scan ended done');
});

// The bug: psstore() keeps a landed status when a new scan gives the same id again, and openOf() kept that pattern in
// its tier, so the drawer showed it in its tier and in the Landed patterns table both.
test('openOf: a landed pattern that a new scan gives again is in no tier', () => {
  const xs = [{ id: 'l', status: 'landed' }, { id: 'f', status: 'filed' }];
  assert.deepEqual(api.openOf([{ id: 'l' }, { id: 'f' }, { id: 'n' }], xs).map((x) => x.id), ['f', 'n'], 'scan patterns l (landed), f (filed) and n (not stored)');
});

test('openRows excludes gone and just dropped entries without losing stale entries beyond the model sample', () => {
  const l = { dropStale: [{ id: 'gone' }, { id: 'both', reason: 'scan' }],
    selfHeals: { dropStale: [{ id: 'both' }, { id: 'extra' }, { id: 'done' }] } };
  const pk = { done: new Set(['done']) };
  const rows = api.openRows(l, 'drop', pk, ['both', 'extra', 'done']);
  assert.deepEqual(Array.from(rows, (x) => x.id), ['both', 'extra']);
  assert.equal(rows[0].reason, 'scan');
  assert.equal(api.openRows(l, 'drop', pk, []).length, 0);
});

// Self-heals entry hd8dcb105a481. Bug it catches: clusterPart() checked only in-memory pk.batched, so reloading the
// page cleared pk.batched and offered "Batch-fix cluster" again for entries the engine already recorded as batched.
test('clusterState: a cluster whose entries are already batched stays filed after reload and partial clusters send only open ids', () => {
  const plain = (v) => JSON.parse(JSON.stringify(v));
  const pk = { batched: new Set() };
  const c = { id: 'dup-cluster', area: 'area:engine', ids: ['h111111111111', 'h222222222222'] };
  assert.deepEqual(plain(api.clusterState(c, pk, { h111111111111: 'c-1', h222222222222: 'c-1' })),
    { done: true, openIds: [] }, 'all cluster ids batched in snapshot after reload');
  assert.deepEqual(plain(api.clusterState(c, pk, { h111111111111: 'c-1' })),
    { done: false, openIds: ['h222222222222'] }, 'one id already batched leaves only the open id');
  assert.deepEqual(plain(api.clusterState(c, pk, null)),
    { done: false, openIds: ['h111111111111', 'h222222222222'] }, 'older snapshot without healsBatched');
  assert.deepEqual(plain(api.clusterState({ id: 'empty-c', area: 'area:engine', ids: [] }, pk, { h111111111111: 'c-1' })),
    { done: false, openIds: [] }, 'empty cluster is not marked batched by unrelated entries');
  pk.batched.add('dup-cluster');
  assert.deepEqual(plain(api.clusterState(c, pk, null)),
    { done: true, openIds: [] }, 'in-memory pk.batched still marks cluster filed before next snapshot');
});

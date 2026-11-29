// SPDX-License-Identifier: Apache-2.0
// The Self-heals batch sheet's count of the cards it files (parts/heals-cards.js), by the rule of healsgroups()
// (lib/heals.sh): 10 entries a card at most, grouped by the file each finding names, a group that does not fit
// starting the next card; and the note after filing, which names each card filed. Shared setup:
// dashboard-view.helpers.mjs.
import assert from 'node:assert/strict';
import { T0, iso, boot, panel, deliver, full, settle, cases } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);
const DAY = 86400000;
const REPO = 'https://github.com/example/sample-project';
const entry = (id, over) => ({ repo: 'sample', repoUrl: REPO, id, card: `c3-${id.slice(-2)}`, issue: 63, from: 'review', seen: null, sightings: null,
  area: 'area:engine', effect: 'self-heals', why: 'the next turn picks it up', ...over });
// Four files, soonest to leave first, each entry's file as the snapshot gives it: x/a.sh 6 entries, x/b.sh 6, x/c.sh 3,
// x/d.sh 3. Packed: [a6], [b6 c3], [d3]: 3 cards, where 18 entries alone (or all in the group of no file) make 2 and
// the files 4.
const SAYS = { a: (i) => `[P2] x/a.sh:${i + 1} a late read`, b: (i) => `[P2] x/b.sh:${i + 1} a late read. Proof: x/a.sh:1`,
  c: () => '[P3] `x/c.sh` drops a line', d: () => '[P3] the loop in x/d.sh runs once more' };
const SIZES = { a: 6, b: 6, c: 3, d: 3 };
let at = 29;
const ENTRIES = Object.entries(SIZES).flatMap(([f, n]) => Array.from({ length: n }, (_, i) =>
  entry(`h00000000${f}${String(i).padStart(4, '0')}`, { time: iso(T0 - at-- * DAY / 2), finding: SAYS[f](i), file: `x/${f}.sh` })));
const page = (w) => panel(w, 'selfheals');
const q = (w, sel) => page(w).querySelector(sel);
const queue = (w) => q(w, '[data-act="sheet-queue"]');

// Bugs it catches: the button said the entries kept ("File and queue · 18 entries"), not the cards that `heals batch`
// files, so the owner could not see that one sheet files several cards; the count must not be the entries over 10 (2)
// nor the files (4); and after filing, the note ran the host's lines for each card together with no break.
test('Batch sheet: the button counts the batch cards of the entries kept across files, and the note names each card filed', async () => {
  const w = boot({ tab: 'selfheals' }), data = full();
  data.panels.declined.data.heals = [{ repo: 'sample', repoUrl: REPO, sorted: null, days: 30, areas: [], entries: ENTRIES, dropped: [], docs: { areas: [], entries: [] } }];
  deliver(w, data);
  q(w, '.sh-area-batch').click();
  assert.equal(queue(w).textContent, 'File 3 batch cards and queue', 'the sheet of x/a.sh 6, x/b.sh 6, x/c.sh 3 and x/d.sh 3 entries');
  // Three x/b.sh entries left out: [a6 b3], [c3 d3] is 2 cards; all left out, 0 and the button is off.
  for (const e of ENTRIES.slice(6, 9)) {
    const b = q(w, `.sh-sheet-row[data-key="sample:${e.id}"] .sh-check`); b.checked = false; b.dispatchEvent(new w.Event('change', { bubbles: true }));
  }
  assert.equal(queue(w).textContent, 'File 2 batch cards and queue', 'x/b.sh 3 entries left out of the 6');
  w.reply = { ok: true, status: 200, text: () => Promise.resolve('conveyor: filed #71 with 6 findings of area:engine\nconveyor: filed #72 with 9 findings of area:engine\n') };
  queue(w).click(); queue(w).click();
  await settle();
  assert.equal(q(w, '.sh-note').textContent, 'Filed: conveyor: filed #71 with 6 findings of area:engine; conveyor: filed #72 with 9 findings of area:engine');
});

// Bugs it catches, on odd entries: a root file the map names (README.md), cited with no line in some findings and with
// a line in others, read as two groups (the Board parsed the finding itself, with no map: 3 cards where the engine
// files 2); a file's group of more than 10 not cut into cards of 10, its last part then not filled by the next group;
// an entry of no file (file null, missing or empty) put in a group of its own kind, so the groups of no file split and
// pack into the card before; an entry with no date not packed last; no entries not 0 cards.
test('Batch sheet: cardsOf groups by the file the snapshot gives, cuts a group of more than 10 and packs an undated entry last', () => {
  const w = boot({ tab: 'selfheals' }), { cardsOf } = w.DASH_APP.use('heals-cards');
  const e = (id, finding, day, file) => ({ id, finding, time: day === null ? null : iso(T0 - day * DAY), ...(file === undefined ? {} : { file }) });
  // Arrays of this realm: the window's own fail a strict deep equal of the same ids.
  const ids = (cs) => Array.from(cs, (c) => Array.from(c, (x) => x.id));
  const run = (n, p, from, finding, file) => Array.from({ length: n }, (_, i) => e(`${p}${i}`, finding(i), from - i, file));
  const readme = [...run(6, 'tick', 30, () => '[P3] `README.md` names an old default', 'README.md'),
    ...run(6, 'line', 24, (i) => `[P2] README.md:${i + 1} a stale example`, 'README.md')];
  const docs = [...run(5, 'doc', 18, () => '[P3] docs/setup.md:2 a stale step', 'docs/setup.md'), e('undated', 'x/z.sh:1 late', null, 'x/z.sh')];
  assert.deepEqual(ids(cardsOf([...docs, ...readme])), [readme.slice(0, 10).map((x) => x.id), ['line4', 'line5', ...docs.map((x) => x.id)]],
    'README.md 12 entries (6 cited in backticks with no line, 6 with a line), docs/setup.md 5, x/z.sh 1 with no date');
  // x/g.sh 5, then 6 of no file, 2 each of file null, no file key and file '': [g5], [none6]; split by kind, [g5 2 2], [2].
  const nofile = [null, undefined, ''].flatMap((f, k) => run(2, `none${k}-`, 25 - 2 * k, () => 'a wrong word', f));
  const g = run(5, 'g', 40, (i) => `x/g.sh:${i + 1} late`, 'x/g.sh');
  assert.deepEqual(ids(cardsOf([...nofile, ...g])), [g.map((x) => x.id), nofile.map((x) => x.id)],
    'x/g.sh 5 entries, then 6 of no file: 2 with file null, 2 with no file, 2 with file empty');
  assert.deepEqual(ids(cardsOf([])), [], 'no entry kept');
});

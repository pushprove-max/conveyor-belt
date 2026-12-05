// SPDX-License-Identifier: Apache-2.0
// Needs you's Retry fresh and Change Done-when on a blocked split part (panels/needs.js, parts/needs-amend.js), in
// Control Tower v2's Action Dock (index.html): the part is named and sent by its card id, as POST /control retry <card id>
// --fresh and part <card id> amend <items>. A split part's name on the belt, in Needs you and in Landed, with its place
// (<n>/<of>) (parts/app-text.js issueLink()). Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { T0, iso, clone, deliver, next, settle, full, cases } from './dashboard-view.helpers.mjs';
import { v2, shown } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const CARD = 'c20261130T010000-sample-0';
const blocked = (name, more = {}) => {
  const data = full();
  data.panels.needs.data.cards.blocked.push({ repo: 'sample', card: CARD, issue: 0, name, title: 'Pay page: totals', reason: 'review: asked for changes twice', since: iso(T0), url: null, waitsOn: null, ...more });
  return data;
};
// The part's row in Needs you as the dock shows it (shown() throws when the page hides the panel).
const partRow = (w) => shown(w, 'needs').querySelector(`li[data-key="blocked:${CARD}"]`);

// Bug: Needs you offered a blocked split part no way to change its Done-when items or to retry it without its kept
// work, so its next build ran against the old items: the owner had to use the command line.
test('v2 Needs you: a blocked split part is retried fresh and its Done-when changed, by its card id', async () => {
  const w = v2({ list: ['needs'] });
  deliver(w, blocked('Split part of #12'));
  const fresh = () => partRow(w).querySelector('button[data-act="fresh"]');
  fresh().click();
  await settle();
  assert.equal(fresh().textContent, 'Click again to retry Split part of #12 without its kept work');
  fresh().click();
  await settle();
  assert.deepEqual(w.posts.splice(0), [{ url: 'control', body: { action: 'retry', args: [CARD, '--fresh'], repo: 'sample' } }]);
  const d = v2({ list: ['needs'] });
  deliver(d, blocked('Split part of #12'));
  const box = partRow(d).querySelector('.part-amend');
  const items = box.querySelector('textarea'), change = box.querySelector('button[data-act="part-amend"]'), note = box.querySelector('.answer-note');
  // Odd data the server refuses is not sent, and the note names why: no item, and a line that is not one item.
  for (const [value, said] of [['', 'Not sent: write at least one item: a line that starts with a dash and a space.'],
    ['\n  \n', 'Not sent: write at least one item: a line that starts with a dash and a space.'],
    ['- The page loads.\nIt shows the total.', 'Not sent: line 2 is not one item: start it with a dash and a space, and use no tab.'],
    ['- The page loads.\t', 'Not sent: line 1 is not one item: start it with a dash and a space, and use no tab.']]) {
    items.value = value;
    change.click();
    await settle();
    assert.deepEqual(d.posts, [], `items ${JSON.stringify(value)} are not sent`);
    assert.equal(note.textContent, said, `the note for items ${JSON.stringify(value)}`);
  }
  // Two items, with a blank line between them, go whole; the part stays blocked, with its buttons.
  items.value = '- The page loads.\n\n- It shows the total.';
  change.click();
  await settle();
  assert.deepEqual(d.posts.splice(0), [{ url: 'control', body: { action: 'part', args: [CARD, 'amend', '- The page loads.\n\n- It shows the total.'], repo: 'sample' } }]);
  assert.equal(note.textContent, 'Done-when changed. Retry or Retry fresh builds Split part of #12 against the new items.');
  assert.ok(!box.closest('li').classList.contains('is-pending'), 'an amended part is still blocked: its row is not greyed');
  // The host's refusal (the part was picked meanwhile) is shown, and the button can be used again.
  d.reply = { ok: false, status: 400, text: () => Promise.resolve('conveyor: card c20261130T010000-sample-0 is building') };
  change.click();
  await settle();
  assert.equal(d.posts.length, 1, 'the refused change was sent');
  assert.equal(note.textContent, 'Not done: conveyor: card c20261130T010000-sample-0 is building');
  assert.equal(change.disabled, false);
  // Bug: a refusal that quotes a form in backticks showed the backticks as plain text, not as the Board's code span.
  d.reply = { ok: false, status: 400, text: () => Promise.resolve('conveyor: item 1 has over 1000 characters; write each as `- <text>`') };
  change.click();
  await settle();
  assert.equal(note.textContent, 'Not done: conveyor: item 1 has over 1000 characters; write each as - <text>', 'the refusal is shown with no backticks');
  assert.deepEqual([...note.querySelectorAll('code.why-code')].map((x) => x.textContent), ['- <text>'], 'the quoted form is a code span');
});

// Bug: a part blocked on a sibling shut without landing (waitsOn) offered Retry fresh, but `retry` of the part retries
// the sibling (lib/issues.sh retry(), partsib()), so --fresh dropped the sibling's kept work, not the part's.
test('v2 Needs you: a split part that waits on a shut sibling has Retry but no Retry fresh', () => {
  const w = v2({ list: ['needs'] });
  deliver(w, blocked('Split part of #12', { waitsOn: 'c20261130T000000-sample-0' }));
  const row = partRow(w);
  assert.ok(row.querySelector('button[data-act="retry"]'), 'it still has Retry');
  assert.equal(row.querySelector('button[data-act="fresh"]'), null);
  assert.ok(row.querySelector('.part-amend'), 'it still has Change Done-when');
});

// Bug: a part blocked on a shut sibling after the last snapshot came from the live records with no waitsOn at all, and
// Needs you took that for "waits on none": it offered Retry fresh, which dropped the sibling's kept work. A row that
// does not say what it waits on has Retry only.
test('v2 Needs you: a split part row with no waitsOn has Retry but no Retry fresh', () => {
  const w = v2({ list: ['needs'] });
  const data = blocked('Split part of #12', { fromRecords: true });
  delete data.panels.needs.data.cards.blocked.at(-1).waitsOn;
  deliver(w, data);
  const row = partRow(w);
  assert.ok(row.querySelector('button[data-act="retry"]'), 'it still has Retry');
  assert.equal(row.querySelector('button[data-act="fresh"]'), null);
});

// Bug catch: another card with no issue (a main-red fix card) offers neither: partamend() refuses any card that is no split part.
test('v2 Needs you: a blocked main-red fix card has no Retry fresh and no Change Done-when', () => {
  const w = v2({ list: ['needs'] });
  deliver(w, blocked('Main is red (abcdef123456)'));
  const row = partRow(w);
  assert.ok(row.querySelector('button[data-act="retry"]'), 'it still has Retry');
  assert.equal(row.querySelector('button[data-act="fresh"]'), null);
  assert.equal(row.querySelector('.part-amend'), null);
});

// Bug: the belt, Needs you and Landed named every split part of #1453 "Split part of #1453", so the owner could not
// tell its parts apart (which one is blocked, which is building). A row with part: {n, of} shows its place; a row with
// no part key, or with a part the Board cannot read, shows the name as it was. On v2 the belt is Live Floor's On the
// Belt and Landed its Landed Today; shown() opens each view in turn.
test('v2: the belt, Needs you and Landed show a split part as Split part of #<n> (<n>/<of>) when its row has part', () => {
  const w = v2({ list: ['belt', 'needs', 'landed'] });
  const data = blocked('Split part of #1453', { part: { n: 2, of: 3 } });
  // Needs you shows 5 blocked rows at first (its rows step): the list is this part and its 4 copies only. A copy
  // with part undefined has no part key at all (JSON drops it), as a row from an engine that sends no part.
  const odd = [[undefined, 'c9-1'], [null, 'c9-2'], [{ n: 4, of: 3 }, 'c9-3'], [{ n: '2', of: 3 }, 'c9-4']];
  const cards = data.panels.needs.data.cards, part = cards.blocked.at(-1);
  cards.blocked = clone([part, ...odd.map(([p, card]) => ({ ...part, card, part: p }))]);
  assert.ok(!('part' in cards.blocked[1]), 'the first copy has no part key');
  const belt = data.panels.belt.data.cards, first = belt[0];
  belt.push({ ...first, card: 'c9-10', issue: 0, name: 'Split part of #1453', part: { n: 2, of: 3 }, url: null },
    { ...first, card: 'c9-11', issue: 0, name: 'Split part of #1453', url: null },
    { ...first, card: 'c9-12', issue: 0, name: 'Main is red (abc)', part: { n: 1, of: 2 }, url: null },
    { ...first, card: 'c9-13', issue: 0, name: 'Split part of #1453', part: { n: 0, of: 3 }, url: null });
  const landed = data.panels.landed.data.cards, done = landed[0];
  landed.unshift({ ...done, card: 'c9-20', issue: 0, name: 'Split part of #1453', part: { n: 3, of: 3 }, url: null },
    { ...done, card: 'c9-21', issue: 0, name: 'Split part of #1453', url: null });
  deliver(w, data);
  const link = (id, key) => shown(w, id).querySelector(`li[data-key="${key}"] .issue`).textContent;
  assert.equal(link('belt', 'sample:c9-10'), 'Split part of #1453 (2/3)');
  assert.equal(link('belt', 'sample:c9-11'), 'Split part of #1453', 'a belt row with no part');
  assert.equal(link('belt', 'sample:c9-12'), 'Main is red (abc)', 'part is read only on a split part');
  assert.equal(link('belt', 'sample:c9-13'), 'Split part of #1453', 'a belt row with part {n: 0, of: 3}');
  assert.equal(link('needs', `blocked:${CARD}`), 'Split part of #1453 (2/3)');
  for (const [p, card] of odd) assert.equal(link('needs', `blocked:${card}`), 'Split part of #1453', `a Needs you row with part ${JSON.stringify(p)}`);
  assert.equal(link('landed', 'sample/c9-20'), 'Split part of #1453 (3/3)');
  assert.equal(link('landed', 'sample/c9-21'), 'Split part of #1453', 'a Landed row with no part');
  // The belt draws its link again when only the part changed (its key holds part).
  const later = clone(data);
  later.panels.belt.data.cards.find((c) => c.card === 'c9-11').part = { n: 3, of: 3 };
  next(w, later);
  assert.equal(link('belt', 'sample:c9-11'), 'Split part of #1453 (3/3)');
});

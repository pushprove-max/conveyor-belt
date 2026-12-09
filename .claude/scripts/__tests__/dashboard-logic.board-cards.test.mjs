// SPDX-License-Identifier: Apache-2.0
// The Board cards part's "Waiting on" chip (parts/board-cards.js waitingChip), run with plain-data stand-ins for the
// page's parts: each part it draws is an object that says which part made it, so no page is needed. And the Undo of a
// queue move (parts/board-rows.js pinsBack), with the send it makes caught.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const src = readFileSync(new URL('../../dashboard/parts/board-cards.js', import.meta.url), 'utf8');
const parts = {};
vm.runInNewContext(src, { window: { DASH_APP: { part: (name, fn) => { parts[name] = fn; } } } });
const el = () => ({ kids: [], dataset: {}, append(...x) { this.kids.push(...x); } });
// issueRef reads "#N" and "tools #7"; it cannot read "tools #0" (GitHub has no issue 0), as parts/app-facts.js.
const ctx = {
  h: el,
  chip: (text) => ({ chip: text }),
  issueLink: (x) => ({ link: x.name || `#${x.issue}` }),
  text: {
    issueRef: (_url, r) => (typeof r === 'number' ? { issue: r } : r === 'tools #7' ? { issue: 7, name: r } : null),
    named: (kind, text) => ({ named: kind, text }),
    names: (list, _kind, part) => ({ list: list.map(part) }),
  },
};
const issues = (xs) => (Array.isArray(xs) ? xs : []);
const { waitingChip } = parts['board-cards']({ S: { ctx, d: {} }, issues, slicesOf: () => [], partChip: (x) => ({ part: x }) });

// Bug it catches: a same-owner reference that issueRef cannot read ("tools #0": GitHub rejects issue 0, and the wait
// stays) was drawn as a card chip, as if it named a card. A card id stays a card chip and a read issue a link.
test('waitingChip: an issue reference it cannot read is its text, a card id a card chip, a read issue a link', () => {
  const card = 'c20261101T000000-tools-1';
  const c = waitingChip([12], 'https://github.com/o/r/issues/1', [{ issue: 12, state: `waiting for tools #0, ${card}, tools #7` }]);
  const twelve = c.kids.find((x) => x && x.list).list[0];
  const names = twelve.kids.find((x) => x && x.list).list;
  // Made plain first: the part's arrays and objects are of the vm's realm, which deepEqual tells apart.
  assert.deepEqual(JSON.parse(JSON.stringify(names)), ['tools #0', { named: 'card', text: card }, { link: 'tools #7' }]);
});

// Bug it would catch: the Undo of a queue move that pinned 51 issues, with no pins before, sends only the first unpin
// of 50 (the host takes at most 50 a request), so #51 stays pinned. Each unpin waits for the one before.
test('pinsBack: the Undo of a move that pinned 51 issues unpins all 51, 50 a request', async () => {
  const rows = {};
  vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/board-rows.js', import.meta.url), 'utf8'),
    { window: { DASH_APP: { part: (name, fn) => { rows[name] = fn; } } } });
  const sent = [], moved = Array.from({ length: 51 }, (_, i) => String(i + 1));
  const { pinsBack } = rows['board-rows']({ S: { d: { repo: 'r' } }, issues, ctl: () => ({ order: [] }), say: () => {},
    send: (action, ns) => { sent.push([action, [...ns]]); return Promise.resolve(true); } });
  await pinsBack([], moved, 'r');
  assert.deepEqual(sent, [['unpin', moved.slice(0, 50)], ['unpin', ['51']]]);
});

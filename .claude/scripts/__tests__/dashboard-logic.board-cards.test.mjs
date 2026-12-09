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

// Bug it catches: pickState took the guard and the daily limit from a control answer (a Rules save of the guard, or a
// Hold after `control rules dayusd=20`) while the state, today's spend and the guard's reading were still the older
// snapshot's, so the bar said "$9.20 reached 90% of $20.00", or "paused at 90%" at a reading of 62%. The state the
// snapshot gave is said with that snapshot's own guard and limit: a daily-limit pause through pausedSaid, a weekly
// guard pause through the snapshot's own guard line (guardSaid, which a guard of 90% against the snapshot's 50% skips).
test('pickState: a snapshot state is said with that snapshot\'s guard and limit, not a newer answer\'s', () => {
  let said = null;
  const pausedSaid = (st, repo, guard, reason, o) => { said = { st, guard, limit: o.limit, reading: o.reading }; return 'line'; };
  const num = (v) => (typeof v === 'number' && Number.isFinite(v) ? v : null);
  // The newer answer (a guard of 90%, a limit of $20) came after a snapshot read with a guard of 50% and a limit of $10.
  const stateOf = (state) => {
    said = null;
    const S = { ctx: { pausedSaid }, ctl: { mode: 'run', guard: 90, rules: { dayusd: 20 } },
      d: { repo: 'sample', state, reason: null, todayUsd: 9.2, guard: { at: 50, reading: 62, said: 'paused at the weekly guard of 50%: the reading is 62%' },
        control: { mode: 'run', guard: 50, rules: { dayusd: 10 } } } };
    return parts['board-cards']({ S, num, ctl: () => S.ctl || S.d.control }).pickState();
  };
  assert.equal(stateOf('paused by daily limit').st, 'paused by daily limit');
  assert.deepEqual(said, { st: 'paused by daily limit', guard: 50, limit: 10, reading: 62 });
  assert.deepEqual(JSON.parse(JSON.stringify(stateOf('paused by guard'))),
    { st: 'paused by guard', why: 'Paused at the weekly guard of 50%: the reading is 62%.' });
  assert.equal(said, null, 'the guard pause is not said again with the newer guard of 90%');
});

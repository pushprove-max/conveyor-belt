// SPDX-License-Identifier: Apache-2.0
// The batch sheet's judgment of a filing that got no answer (parts/heals-sheet.js listNow and judgeFiling), called
// with plain data: which kept entries were filed, and in how many cards. The drawn notes are in
// dashboard-view.ct2-heals-queue.test.mjs.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const parts = {}, win = { DASH_APP: { part: (name, fn) => { parts[name] = fn; } } };
vm.runInContext(readFileSync(new URL('../../dashboard/parts/heals-sheet.js', import.meta.url), 'utf8'), vm.createContext({ window: win }));
const { listNow, judgeFiling } = parts['heals-sheet']({});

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
  assert.deepEqual(JSON.parse(JSON.stringify(judgeFiling(['bug1', 'bug2', 'cln'], now))), { gone: ['bug1', 'bug2', 'cln'], filed: ['bug1', 'bug2'], cards: 2, still: 0 });
});

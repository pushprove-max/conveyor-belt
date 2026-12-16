// SPDX-License-Identifier: Apache-2.0
// The batch sheet's judgment of a filing that got no answer (parts/heals-sheet.js listNow and judgeFiling), called with
// plain data, for an entry that left the list because main fixed it, not because a batch card took it.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const parts = {}, win = { DASH_APP: { part: (name, fn) => { parts[name] = fn; } } };
vm.runInContext(readFileSync(new URL('../../dashboard/parts/heals-sheet.js', import.meta.url), 'utf8'), vm.createContext({ window: win }));
const { listNow, judgeFiling } = parts['heals-sheet']({});

// Bug it catches: healsfixed() drops an entry with why fixed and filed (the card whose fix landed), as a batch card's end
// does, with batch false on the current engine and no batch field on an older build machine. A sheet that still showed
// that entry files nothing, because the filing refuses the missing id. Checking batch !== false counted the older
// engine's fix as a batch filing and said Filed. Only a drop with a batch id (healsbatchgone()) counts as filed.
test('judgeFiling: an entry another card fixed (batch false or missing batch from an older engine) is not counted as filed', () => {
  const dropped = [
    { id: 'bug1', dropped: { time: '2026-12-10T09:59:00Z', why: 'fixed', filed: 'c-other', batch: false } },
    { id: 'bug2', dropped: { time: '2026-12-10T09:59:00Z', why: 'fixed', filed: 'c-landed', batch: 'abcabcabcabc' } },
    { id: 'bug3', dropped: { time: '2026-12-10T09:59:00Z', why: 'fixed', filed: 'c-old-engine' } },
    { id: 'bug4', dropped: { time: '2026-12-10T09:59:00Z', why: 'fixed', filed: 'c-num', batch: 42 } },
  ];
  const now = listNow({ panels: { declined: { error: null, data: { heals: [{ repo: 'sample', readAt: '2026-12-10T10:00:00Z',
    entries: [], batched: {}, dropped, docs: { entries: [], batched: {} } }] } } } }, { repo: 'sample', list: 'batch' });
  // A JSON copy: the part runs in its own realm, whose arrays deepEqual does not match with this one's.
  assert.deepEqual(JSON.parse(JSON.stringify(judgeFiling(['bug1', 'bug2', 'bug3', 'bug4'], now))),
    { gone: ['bug1', 'bug2', 'bug3', 'bug4'], filed: ['bug2', 'bug4'], cards: 2, still: 0 });
});

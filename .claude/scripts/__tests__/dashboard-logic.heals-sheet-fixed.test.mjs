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
// does, but with batch false (healsgone(), lib/heals.sh). A sheet that still showed that entry files nothing, because
// the filing refuses the missing id. But the note counted the other card's fix as a filing and said Filed. The entry
// that a batch card's end dropped (batch: its batched) still counts.
test('judgeFiling: an entry another card fixed (a fixed drop with batch false) is not counted as filed', () => {
  const dropped = [
    { id: 'bug1', dropped: { time: '2026-12-10T09:59:00Z', why: 'fixed', filed: 'c-other', batch: false } },
    { id: 'bug2', dropped: { time: '2026-12-10T09:59:00Z', why: 'fixed', filed: 'c-landed', batch: 'abcabcabcabc' } },
  ];
  const now = listNow({ panels: { declined: { error: null, data: { heals: [{ repo: 'sample', readAt: '2026-12-10T10:00:00Z',
    entries: [], batched: {}, dropped, docs: { entries: [], batched: {} } }] } } } }, { repo: 'sample', list: 'batch' });
  // A JSON copy: the part runs in its own realm, whose arrays deepEqual does not match with this one's.
  assert.deepEqual(JSON.parse(JSON.stringify(judgeFiling(['bug1', 'bug2'], now))), { gone: ['bug1', 'bug2'], filed: ['bug2'], cards: 1, still: 0 });
});

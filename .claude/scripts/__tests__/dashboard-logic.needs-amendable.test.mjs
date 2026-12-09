// SPDX-License-Identifier: Apache-2.0
// Which blocked split part Needs you offers Change Done-when, data alone (parts/needs-amend.js amendable()). The part
// file is run in a bare context that gives it only DASH_APP.part, so no page is built.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import vm from 'node:vm';

let api = null;
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/needs-amend.js', import.meta.url), 'utf8'),
  { window: { DASH_APP: { part: (name, fn) => { api = fn({}); } } } });

// Bug it catches: a part drawn from the records while the snapshot is behind (fromRecords) has no part, so a part cut
// from a grown change could not be told apart and had the box, which partamendon() (conveyor/lib/partwait.sh) refuses.
test('amendable: a part with no place from the snapshot has no Change Done-when', () => {
  assert.equal(api.amendable({ name: 'Split part of #1453', issue: 0, fromRecords: true }), false);
});

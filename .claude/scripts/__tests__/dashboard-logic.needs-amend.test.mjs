// SPDX-License-Identifier: Apache-2.0
// Needs you's Change Done-when check, data alone (parts/needs-amend.js whyNot(), amendable() and amendDone()): the
// items whyNot() lets the page send are the ones the server's part_ok() takes. The part file is run in a bare context
// that gives it only DASH_APP.part, so no page is built.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import vm from 'node:vm';

let api = null;
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/needs-amend.js', import.meta.url), 'utf8'),
  { window: { DASH_APP: { part: (name, fn) => { api = fn({}); } } } });

// Bug it catches: a pasted no-break space passed the page's check (it looked only for control characters), and the
// server's isprintable() refused it with a bare 400 that named no line.
test('whyNot: a line with a no-break space is refused by its line; plain spaces are sent', () => {
  assert.equal(api.whyNot('- Keep the total.\n- Keep the total.'), 'line 2 is not one item: start it with a dash and a space, and use no tab and only plain spaces');
  assert.equal(api.whyNot('- Keep the total.\n\n- Keep the count.'), '');
});

// Bug it catches: a pasted line of only U+FEFF was taken for a blank line (JavaScript's trim() drops it), but the
// server's part_ok() keeps it (Python's strip() does not) and refused it with a bare 400 that named no line.
test('whyNot: a line of only a byte order mark is refused by its line; a line of Python whitespace is still blank', () => {
  const bom = String.fromCharCode(0xfeff), wide = String.fromCharCode(0x3000);
  assert.equal(api.whyNot(`- Keep the total.\n${bom}`), 'line 2 is not one item: start it with a dash and a space, and use no tab and only plain spaces');
  assert.equal(api.whyNot(`- Keep the total.\n ${wide}\r\n- Keep the count.`), '');
});

// Bug it catches: a part cut from a grown change had the box too, and the engine refused each change of it, as no
// split line names that part (partamendon(), conveyor/lib/partwait.sh).
test('amendable: a part cut from a grown change has no Change Done-when; a split part has it', () => {
  assert.equal(api.amendable({ name: 'Split part of #1453', part: { n: 3, of: 3, grown: true } }), false);
  assert.equal(api.amendable({ name: 'Split part of #1453', part: { n: 2, of: 3 } }), true);
});

// Bug it catches: a part drawn from the records while the snapshot is behind (fromRecords) with no part cannot tell a
// grown cut apart, so it has no box; an ordinary split part that carries its part on a fromRecords row keeps the box.
test('amendable: a part with no place from the snapshot has no Change Done-when; a fromRecords part with place has it', () => {
  assert.equal(api.amendable({ name: 'Split part of #1453', issue: 0, fromRecords: true }), false);
  assert.equal(api.amendable({ name: 'Split part of #1453', issue: 0, fromRecords: true, part: { n: 2, of: 3 } }), true);
  assert.equal(api.amendable({ name: 'Split part of #1453', issue: 0, fromRecords: true, part: { n: 3, of: 3, grown: true } }), false);
});

// Bug it catches: the note after Change Done-when told the owner to use Retry fresh on a part that waits on a shut
// sibling, whose row has no Retry fresh (panels/needs.js hasFresh).
test('amendDone: the note names Retry fresh only for a part whose row has it', () => {
  assert.equal(api.amendDone('Split part of #7', false), 'Done-when changed. Retry builds Split part of #7 against the new items.');
  assert.equal(api.amendDone('Split part of #7', true), 'Done-when changed. Retry or Retry fresh builds Split part of #7 against the new items.');
});

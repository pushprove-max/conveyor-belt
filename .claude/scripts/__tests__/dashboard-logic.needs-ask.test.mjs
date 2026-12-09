// SPDX-License-Identifier: Apache-2.0
// The words of a card that asks the owner (parts/needs-ask.js) that use no page, run as plain data: what its row says
// once an answer is taken (sentNote).
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const parts = {};
const win = { DASH_APP: { part: (name, make) => { parts[name] = make(); } } };
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/needs-ask.js', import.meta.url), 'utf8'), { window: win });
const { sentNote } = parts['needs-ask'];

// Bug it catches: an answer the host took was said to make the card go on, though askowner() blocks the card when the
// session that asked has spent its dollar limit (t_decisionusd): the note promised a build that did not resume.
test('sentNote: names the option and that a spent dollar limit blocks the card', () => {
  const s = sentNote(1);
  assert.match(s, /^Sent option 2\./);
  assert.match(s, /dollar limit is spent: then it blocks/, s);
  assert.doesNotMatch(s, /leaves Needs you/, 'a blocked card stays in Needs you');
});

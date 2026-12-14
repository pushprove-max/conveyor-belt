// SPDX-License-Identifier: Apache-2.0
// The chat's read of the blocks the engine saved from a planner's answer (parts/plan-md.js, window.PLAN_MD), called
// with plain data. Its other cases are in dashboard-logic.plan.test.mjs.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

// The answers hold no code span, so a pattern that never matches stands in for the shared text part's.
const ctx = { window: { DASH_APP: { text: { CODE: /(?!)/, unpad: (c) => c } } } };
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/plan-md.js', import.meta.url), 'utf8'), ctx);
// An element maker of plain objects (app.js h()'s shape, with a click hook), and the labels of the buttons drawn.
const h = (tag, cls, text) => {
  const kids = text == null ? [] : [String(text)];
  return { tag, kids, append: (...xs) => { kids.push(...xs); }, addEventListener() {} };
};
const text = (n) => (typeof n === 'string' ? n : n.kids.map(text).join(''));
const buttons = (n) => (typeof n === 'string' ? [] : [...(n.tag === 'button' ? [text(n)] : []), ...n.kids.flatMap(buttons)]);

// Review E6 of issue 3221's follow-up. Bug it catches: a line the engine's fence reader may read in another way (an
// HTML comment, a fence after "1. ") after the last block made every block of the answer code, so the decision the
// engine saved before it had no button. A block after such a line still shows as code.
test('PLAN_MD.el: an odd line after a saved block leaves that block its button, and a block after it code', () => {
  const dec = (id) => `\`\`\`decision\n${JSON.stringify({ id, title: 'Store', options: [{ id: 'A', name: 'Files' }, { id: 'B', name: 'SQLite' }] })}\n\`\`\``;
  const to = { kind: 'talk', notSaved: new Set(), decisions: new Map([['D-01', 'Store'], ['D-02', 'Store']]), decision: () => {} };
  const one = ['Decision D-01: Store'];
  assert.deepEqual(buttons(ctx.window.PLAN_MD.el(h, `${dec('D-01')}\n\n<!-- end -->`, to)), one, 'a comment last');
  assert.deepEqual(buttons(ctx.window.PLAN_MD.el(h, `${dec('D-01')}\n\nAn example:\n\n1. \`\`\`json\n   {}\n   \`\`\``, to)), one, 'a fence after "1. " last');
  assert.deepEqual(buttons(ctx.window.PLAN_MD.el(h, `${dec('D-01')}\n\n<pre>\n\n${dec('D-02')}\n</pre>`, to)), one, 'D-02 in the pre block is code');
});
// Review F2 of issue 3221's second follow-up. Bug it catches: after "-" and five spaces the chat put the item's text
// at column 6, so a decision fence indented six spaces under it was a block with a D-01 button. The engine
// (pylib/fences.py item()) puts one space on the marker and reads that fence as indented code: it saved no block.
test('PLAN_MD.el: a fence under an item whose marker has five spaces after it is no saved block', () => {
  const dec = `\`\`\`decision\n${JSON.stringify({ id: 'D-01', title: 'Store', options: [{ id: 'A', name: 'Files' }, { id: 'B', name: 'SQLite' }] })}\n\`\`\``;
  const to = { kind: 'talk', notSaved: new Set(), decisions: new Map([['D-01', 'Store']]), decision: () => {} };
  const said = `-     Example\n${dec.replace(/^/gm, '      ')}\n<!-- end -->`;
  assert.deepEqual(buttons(ctx.window.PLAN_MD.el(h, said, to)), []);
  // An empty bullet keeps the paragraph open, so 2. cannot turn the indented example into a saved decision.
  const example = `- \n 2. Example\n${dec.replace(/^/gm, '      ')}`;
  assert.deepEqual(buttons(ctx.window.PLAN_MD.el(h, example, to)), []);
});

// SPDX-License-Identifier: Apache-2.0
// The plain-data rules of parts/app-parts.js, run with no page: waitLine(), the shared Wait-line helper for the Board
// and Rules panels.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const read = (f) => readFileSync(new URL(`../../dashboard/${f}`, import.meta.url), 'utf8');

// Bug it catches: Board and Rules each duplicated wait/clearWait and the Wait string literal instead of sharing one
// DASH_APP.waitLine helper, so wording or kept-Undo changes could drift between panels.
test('app-parts: waitLine shares the Wait text, preserves Undo across repeated waits, and clears via clear(where)', async () => {
  const ctlOut = new Set();
  const win = {
    EventTarget: { prototype: { addEventListener() {}, removeEventListener() {} } },
    Element: function Element() {},
    DASH_APP: {
      core: (fn) => fn({ bind() {} }),
      control: { out: (r) => ctlOut.has(r) },
    },
  };
  vm.runInNewContext(read('parts/app-parts.js'), { window: win, document: { addEventListener() {} } });
  const { waitLine } = win.DASH_APP;
  assert.equal(typeof waitLine, 'function', 'DASH_APP.waitLine must be exposed by parts/app-parts.js');
  assert.equal(waitLine.text, 'Wait: the build machine did not answer the last change yet.');

  const S = { d: { repo: 'sample' }, from: 'board', said: null, out: new Set() };
  let guardSay = false;
  const cleared = [];
  const say = (text, undo, where = S.from, repo = S.d && S.d.repo) => {
    if (guardSay) return;
    S.said = { text, undo: undo || null, where, repo };
  };
  const { wait, clearWait } = waitLine(S, say, (where) => cleared.push(where));

  const undoFn = () => {};
  say('Done. The Board shows it in about a minute.', undoFn, 'board', 'sample');
  ctlOut.add('sample');
  assert.equal(await wait(), false);
  assert.equal(S.said.text, waitLine.text);
  assert.equal(S.said.undo, undoFn);
  assert.equal(S.said.waiting, 'sample');
  assert.equal(S.said.was, 'Done. The Board shows it in about a minute.');
  // Second wait while already waiting keeps the original `was`, not the Wait text.
  assert.equal(await wait('sample'), false);
  assert.equal(S.said.was, 'Done. The Board shows it in about a minute.');
  assert.equal(S.said.undo, undoFn);

  // clearWait ignores another repo and stays waiting while control.out or S.out is still active.
  clearWait('other');
  assert.equal(S.said.waiting, 'sample');
  clearWait('sample');
  assert.equal(S.said.waiting, 'sample', 'stays waiting while control.out(sample) is true');
  ctlOut.delete('sample');
  S.out.add('sample');
  clearWait('sample');
  assert.equal(S.said.waiting, 'sample', 'stays waiting while S.out has sample');
  S.out.delete('sample');
  clearWait('sample');
  assert.equal(S.said.text, 'Done. The Board shows it in about a minute.');
  assert.equal(S.said.undo, undoFn);
  assert.equal(S.said.waiting, undefined);

  // Without an Undo (or on a different panel), wait() drops the other panel's Undo and clearWait() calls clear(where).
  S.from = 'board-loop';
  assert.equal(await wait('sample'), false);
  assert.equal(S.said.undo, null);
  assert.equal(S.said.was, '');
  clearWait('sample');
  assert.equal(S.said, null);
  assert.deepEqual(cleared, ['board-loop']);

  // When say() declines to overwrite S.said (e.g. another repo's line kept on screen), S.said is not mutated.
  say('Widgetshop done.', undoFn, 'board', 'widgetshop');
  S.from = 'board';
  guardSay = true;
  assert.equal(await wait('sample'), false);
  assert.equal(S.said.text, 'Widgetshop done.');
  assert.equal(S.said.waiting, undefined);
});

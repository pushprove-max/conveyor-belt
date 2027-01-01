// SPDX-License-Identifier: Apache-2.0
// Plain unit tests of the side strip's rules (parts/ct-side-strip.js, #4836): which screens have the strip, and what a
// frame gets of it. The file stops after its rules on a page with no Board and no frame, as here.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const window = { frameElement: null };
const document = { documentElement: { classList: { contains: () => false } } };
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/ct-side-strip.js', import.meta.url), 'utf8'), { window, document });
const { isSideStrip, frameStrip } = window.CT_SIDE_STRIP_RULES;

// Bug it catches: a phone in landscape, an open Duo or a plain phone lost its right inset, so text went under the camera.
test('only a tall screen with a wide inset on the right alone has the side strip', () => {
  const duo = { width: 461, height: 678, left: 0, right: 84 };
  assert.equal(isSideStrip(duo), true);
  assert.equal(isSideStrip({ ...duo, right: 0 }), false, 'no right inset');
  assert.equal(isSideStrip({ ...duo, right: 59 }), false, 'a right inset under 60');
  assert.equal(isSideStrip({ ...duo, left: 84 }), false, 'equal insets');
  assert.equal(isSideStrip({ ...duo, width: 678, height: 461 }), false, 'wider than high');
});

// Bug it catches: Pulse, in a frame that ends above the status line, added the bottom inset a second time, or a frame
// kept the whole corner clear though part of it is above the frame.
test('a frame gets the part of the strip it lies under', () => {
  const view = { width: 461, height: 678 }, strip = { right: 84, bottom: 34, clear: 176 };
  const given = (right, top, bottom) => ({ ...frameStrip(strip, { right, top, bottom }, view) });
  assert.deepEqual(given(461, 94, 678), { right: 84, bottom: 34, clear: 82 }, 'the Terminal page');
  assert.deepEqual(given(461, 232, 620), { right: 84, bottom: 0, clear: 0 }, 'a frame under the corner, above the last row');
  assert.deepEqual(given(377, 94, 678), { right: 0, bottom: 34, clear: 82 }, 'a frame left of the strip');
  assert.equal(frameStrip(null, { right: 461, top: 94, bottom: 678 }, view), null, 'no strip on the page that holds it');
});

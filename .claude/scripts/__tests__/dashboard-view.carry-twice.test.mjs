// SPDX-License-Identifier: Apache-2.0
// A two-click button (app.js twice) that a redraw keeps (parts/app-parts.js patch: the kept button takes the new
// copy's handlers, carry). Its own file: dashboard-inplace.test.mjs, which tests patch, is over the 600-line limit.
// Shared setup: dashboard-view.ct2-helpers.mjs (index.html's page) and dashboard-view.helpers.mjs (its clock).
import assert from 'node:assert/strict';
import { advance, cases } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);

// Bug it catches: the kept Start's timer put its label back on the discarded copy (carry passed no replaceChildren to
// the page's button), so when the window ended the button on the page still said "Click again to start", and the next
// click only armed it again.
test('a two-click button kept through a redraw shows its label again when its arm window ends', () => {
  const w = v2(), d = w.document, box = d.createElement('div');
  let app = null, went = 0;
  w.DASH_APP.core((a) => { app = a; return {}; });
  d.body.append(box);
  const draw = () => {
    const b = d.createElement('button');
    b.className = 'btn'; b.type = 'button'; b.textContent = 'Start';
    return [app.twice(b, 'spend', 'Click again to start', () => { went += 1; })];
  };
  app.patch(box, draw());
  const b = box.firstElementChild;
  app.patch(box, draw());
  assert.equal(box.firstElementChild, b, 'the redraw kept the button');
  b.click();
  assert.equal(b.textContent, 'Click again to start', 'the first click arms the button on the page');
  advance(w, 5000);
  assert.equal(b.textContent, 'Start', 'the window ended: the page\'s button says Start again');
  assert.equal(b.getAttribute('aria-pressed'), 'false');
  b.click();
  assert.equal(went, 0, 'a click after the window arms it again, and does not start');
});

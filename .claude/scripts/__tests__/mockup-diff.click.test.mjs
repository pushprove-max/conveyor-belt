// SPDX-License-Identifier: Apache-2.0
// click() of mockup-diff.mjs, the --mockup-click and --page-click flags. Bugs it catches: click() took a control the
// Board marks aria-disabled="true" (the Tests page's off menu items, which ignore a click), and a link to another
// page, which jsdom does not open: each time the command went on and compared the view from before the click. Also
// items() of a done Plan stage button, which click() names by either label.
// (The flags' own run through the CLI is in conveyor/tests/plansafe.test.sh, t_mockupdiffclick.)
import assert from 'node:assert/strict';
import { JSDOM, VirtualConsole } from 'jsdom';
import { click, items } from '../mockup-diff.mjs';
import { cases } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);

const page = () => new JSDOM(
  `<div role="menu"><div role="menuitem" aria-disabled="true"><button>Mark as slow on purpose</button></div></div>
   <a href="index.html">Compare All 3</a><a href="#sec">Jump</a><h2 id="sec">Sec</h2>`,
  { url: 'file:///tmp/mock.html', pretendToBeVisual: true, virtualConsole: new VirtualConsole() },
).window;

test('a control under aria-disabled="true" is refused, not clicked', async () => {
  const w = page();
  try {
    await assert.rejects(click(w, ['Mark as slow on purpose'], '--page-click', 'the page'),
      { message: /^--page-click "Mark as slow on purpose": only a disabled control of the page / });
  } finally { w.close(); }
});

test('a link to another page is refused; a link within the page is clicked', async () => {
  const w = page();
  try {
    await assert.rejects(click(w, ['Compare All 3'], '--mockup-click', 'the mockup'),
      { message: /^--mockup-click "Compare All 3": the link of the mockup opens another page \(index\.html\)/ });
    await click(w, ['Jump'], '--mockup-click', 'the mockup');
    assert.equal(w.location.hash, '#sec');
  } finally { w.close(); }
});

// Bug it catches: a done Plan stage button (the Board draws the tick in place of its number) was listed as
// "✓ Decisions" while the mockup's, not done, was "2 Decisions", so the comparison put each in its own page only.
// Both now list by data-stage number and name, and a click still takes the label with the tick.
test('a done Plan stage button lists by its data-stage number and still takes a click by its tick', async () => {
  const w = new JSDOM(
    '<button data-stage="2"><span>✓</span><div><div>Decisions</div><div>2/2 decided</div></div></button>',
    { url: 'file:///tmp/page.html', pretendToBeVisual: true, virtualConsole: new VirtualConsole() },
  ).window;
  try {
    let n = 0;
    w.document.querySelector('button').addEventListener('click', () => { n += 1; });
    assert.deepEqual(items(w.document), [{ kind: 'button', text: '2 Decisions' }]);
    await click(w, ['✓ Decisions', '2 Decisions'], '--page-click', 'the page');
    assert.equal(n, 2, 'each label clicked the stage button');
  } finally { w.close(); }
});

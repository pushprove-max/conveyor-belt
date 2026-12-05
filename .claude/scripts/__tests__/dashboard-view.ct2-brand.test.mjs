// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's top left (issue 2872, .claude/dashboard/index.html): the old Board's logo and the name "Conveyor" on
// its moving belt (ct-shell.css, "the name's belt"), not the text "Control Tower v2", and the link still opens Live Floor.
// Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { createRequire } from 'node:module';
import { cases, deliver, full } from './dashboard-view.helpers.mjs';
import { V2, v2, $ } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);

// Bugs it catches: index.html drawing its own still brand and "Control Tower v2" in place of the old Board's animated
// logo, a belt part (a roller, the parcel) left out so ct-shell.css draws no moving belt, and a gradient id that clashes
// with another on the page. The page's markup only: no script changes the brand.
test('index.html: the top left is the logo and the name Conveyor on its belt, with no Control Tower v2 text', () => {
  const { JSDOM } = createRequire(import.meta.url)('jsdom');
  const doc = new JSDOM(V2).window.document;
  const top = doc.querySelector('header.topbar');
  const brand = top.querySelector('a.ct-brand.brand');
  assert.ok(brand, 'the brand link has the class brand, so ct-shell.css draws the belt');
  assert.ok(brand.querySelector(':scope > svg.brand-mark'), 'the logo mark');
  const word = brand.querySelector(':scope > .word');
  assert.equal(word.querySelector('.w').textContent, 'Conveyor');
  assert.deepEqual([word.querySelectorAll('.belt').length, word.querySelectorAll('.roller').length, word.querySelectorAll('.lane > .parcel').length], [1, 2, 1], 'one belt, two rollers, one parcel');
  assert.equal(brand.textContent.replace(/\s+/g, ' ').trim(), 'Conveyor', 'no subtitle after the name');
  assert.doesNotMatch(top.textContent, /Control Tower/);
  const ids = Array.from(doc.querySelectorAll('[id]'), (e) => e.id);
  assert.equal(ids.filter((id) => id === brand.querySelector('linearGradient').id).length, 1, 'the gradient id is the only one of its name');
});

// Bugs it catches: the new brand losing its href or data-nav, so a click no longer opens Live Floor (Overview), and the
// old "Control Tower v2" title left on the link.
test('v2 page: the brand link opens Live Floor from another destination and its title is Conveyor Board', () => {
  const w = v2({ tab: 'tests' });
  deliver(w, full());
  const brand = $(w, '.ct-brand');
  assert.deepEqual([brand.getAttribute('href'), brand.dataset.nav, brand.title], ['index.html?tab=overview', 'live', 'Conveyor Board']);
  $(w, '#nav-tests').click();
  assert.equal(w.DASH_APP.tab, 'tests');
  brand.querySelector('.w').click();
  const now = Array.from(w.document.querySelectorAll('#top-nav [aria-current="page"]'), (b) => b.dataset.nav);
  assert.deepEqual([now, w.DASH_APP.tab, new URL(w.location.href).searchParams.get('tab')], [['live'], 'overview', 'overview'], w.location.href);
});

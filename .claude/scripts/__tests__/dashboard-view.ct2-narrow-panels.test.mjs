// SPDX-License-Identifier: Apache-2.0
// Panels in a narrow place (issue 1430) on Control Tower v2's page, which loads ct-shell.css (index.html), its shell's
// section setting none of these rules: the Metrics charts in a very narrow panel, the Release changes in its Small column and
// the Rules' produce tiles and lanes in a small panel. jsdom lays nothing out and reads no @container rule, so each
// case reads the rule of ct-shell.css that sets it: no width, scrollWidth or computed grid can be measured here.
import assert from 'node:assert/strict';
import { css, cases } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);
// The declarations of the first rule whose selector list is exactly `sel`, at the start of a line (no layout: see above).
const rule = (sel, from = css) => (from.match(new RegExp(`(?:^|\\n)\\s*${sel.replace(/[.[\]"=()>*]/g, (m) => `\\${m}`)}\\s*\\{([^}]*)\\}`)) || [])[1] || '';

// Bug it guards: the chart track was at least 240px, so below a 290px viewport (a fold phone's 280px cover screen) it
// overflowed the panel. The track is at most the panel's width.
test('v2 Metrics: a chart track is never wider than its panel (minmax(min(240px, 100%), 1fr))', () => {
  assert.match(rule('.metric-charts'), /grid-template-columns: repeat\(auto-fit, minmax\(min\(240px, 100%\), 1fr\)\)/);
});

// Bug it guards: a change's title was cut with "…" on one line, though the Release panel is Small by default and its
// header says every line wraps in that column.
test('v2 Release: a change\'s title wraps, and is never cut with an ellipsis', () => {
  const r = rule('.release-change-title');
  assert.ok(r, 'the rule of a change\'s title');
  assert.doesNotMatch(r, /white-space: nowrap|text-overflow: ellipsis/);
  assert.match(r, /white-space: normal/);
  assert.match(r, /overflow-wrap: anywhere/);
});

// Bug it guards: the four tiles of What these rules produce were four across in a small panel (a third of a 1280px
// window, about 57px a tile), so "waiting on another card" wrapped a word a line. By the panel's own width, a small
// panel lays them two across.
test('v2 Rules: the produce tiles go two across in a small produce panel, by the panel\'s own width', () => {
  assert.match(rule('.panel[data-panel="rules-produce"] > .panel-body'), /container: rules-produce \/ inline-size/);
  const q = /@container rules-produce \(max-width: (\d+)px\) \{([^@]*?)\}\s*\}/.exec(css);
  assert.ok(q, 'a container rule of the produce panel');
  assert.ok(Number(q[1]) >= 400, `a 400px panel is within it: ${q[1]}px`);
  assert.match(q[2], /\.rules-stats \{ grid-template-columns: repeat\(2, minmax\(0, 1fr\)\);/);
});

// Bug it guards: on a phone the lanes stayed side by side, each 82vw wide, so a row wider than the screen cut each
// kind's chip and put its × off screen. At 720px or less they stack, one lane a row, and a kind's name wraps inside
// its chip, so a long name never pushes the chip wider than the lane (no layout: see above).
test('v2 Rules: the lanes stack one a row on a screen 720px wide or less, a kind\'s name wraps in its chip and its buttons stay in it', () => {
  const q = /@media \(max-width: 720px\) \{\n((?:  [^\n]*\n)*?)\}/.exec(css.slice(css.indexOf('/* On a phone the lanes stack')));
  assert.ok(q, 'a 720px media rule for the lanes');
  assert.match(rule('.lanes-grid', q[1]), /grid-template-columns: 1fr;/);
  const name = rule('.lanes-body .lanes-tok > span:not(.lanes-rank)');
  assert.match(name, /min-width: 0;/, 'a kind\'s name can shrink below its own width');
  assert.match(name, /overflow-wrap: anywhere;/, 'a kind\'s name wraps inside its chip');
  // Bug it guards (issue 1871 review): the wide-screen block sets nowrap on the same selector, so a nowrap in any
  // other rule of a kind's name (the shared rule, the phone block, a later copy) stops it wrapping on a phone.
  const wide = /@media \(min-width: 721px\) \{\n(?:  [^\n]*\n)*?\}/.exec(css);
  assert.ok(wide, 'a wide-screen media rule for the lanes');
  const elsewhere = (css.slice(0, wide.index) + css.slice(wide.index + wide[0].length))
    .match(/\.lanes-body \.lanes-tok > span:not\(\.lanes-rank\)\s*\{[^}]*\}/g) || [];
  assert.ok(elsewhere.length, 'a rule of a kind\'s name outside the wide-screen block');
  // Bug it catches too: only "white-space: nowrap" with one space was refused, so "white-space:nowrap;" or
  // "white-space: pre;" in the shared rule stopped the wrap and passed. Only the values that wrap are allowed.
  for (const r of elsewhere) {
    const ws = Array.from(r.matchAll(/white-space\s*:\s*([^;}]*)/g), (m) => m[1].trim());
    assert.deepEqual(ws.filter((v) => !/^(normal|pre-wrap|pre-line|break-spaces)$/.test(v)), [],
      `a kind's name wraps on a phone, so no rule outside the wide-screen block sets a white-space that does not wrap: ${r}`);
    assert.doesNotMatch(r, /text-wrap(-mode)?\s*:\s*nowrap/, `a kind's name wraps on a phone, so no rule outside the wide-screen block sets text-wrap nowrap: ${r}`);
  }
});

// Bug it guards (issue 1871): with 9 lanes on a wide screen each lane was about 200px (minmax(150px, 1fr)), so "Review
// follow-ups" wrapped to three lines, the × of a chip was cut off by the lane's overflow: hidden and the header's count
// read "6 kir". The chip-in-lane rules were only in the phone block. A lane is at least 260px, a chip keeps inside its
// lane on every screen, its name keeps to one line above 720px, and the count never wraps (no layout: see above).
test('v2 Rules: on a wide screen a lane fits each chip on one line with its ↑ ↓ ×, and its count whole', () => {
  assert.match(rule('.lanes-grid'), /grid-template-columns: repeat\(auto-fill, minmax\(260px, 1fr\)\)/);
  assert.match(rule('.lanes-body .lanes-tok'), /max-width: 100%/, 'a chip is never wider than its lane, on any screen');
  assert.match(rule('.lanes-body .lanes-btn'), /flex: none/, 'the ↑ ↓ × never shrink, on any screen');
  const q = /@media \(min-width: 721px\) \{\n((?:  [^\n]*\n)*?)\}/.exec(css);
  assert.ok(q, 'a wide-screen media rule for the lanes');
  assert.match(rule('.lanes-body .lanes-tok > span:not(.lanes-rank)', q[1]), /white-space: nowrap;/, 'a kind\'s name keeps to one line on a wide screen');
  assert.match(rule('.lanes-top > .rules-what'), /white-space: nowrap;/, 'the header\'s count never wraps');
});

// Bug it guards (issue 1873): the grid kept one column per lane (repeat(var(--n)), so 10 lanes of 260px made a row
// about 2,700px wide and on a 2,000px screen the last lanes sat behind a sideways scroll. The columns now fill the
// panel's width and the next lanes wrap to a new row, with no sideways scroll (no layout: see above).
test('v2 Rules: the lanes wrap onto more rows when they do not fit the panel, with no sideways scroll', () => {
  const grid = rule('.lanes-grid');
  assert.match(grid, /repeat\(auto-fill, /, 'the columns fill the panel\'s width and wrap');
  assert.doesNotMatch(grid, /var\(--n/, 'no column per lane');
  assert.doesNotMatch(grid, /overflow-x/, 'no sideways scroll');
});

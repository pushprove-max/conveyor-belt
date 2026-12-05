// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Tests pages on a phone (issue 556): the figures, the filters and the table ran past the panel to
// about 1,120 px, and the File column was squeezed to one letter a line. index.html loads app.css for these rules. jsdom
// lays nothing out and the owner allows no browser test, so these cases read app.css, as the other Board layout tests do.
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const css = fs.readFileSync(path.join(path.dirname(fileURLToPath(import.meta.url)), '../../dashboard/app.css'), 'utf8')
  .replace(/\/\*[\s\S]*?\*\//g, '');

// A phone's width in px. These cases read the rules that apply at it.
const PHONE = 390;
// Each style rule of app.css with the at-rules it sits in: [{ sels, body, at: ['@media (max-width: 700px)', ...] }].
function parse(sheet) {
  const out = [], at = [];
  let sels = null;
  for (const [, text, ch] of sheet.matchAll(/([^{}]*)([{}])/g)) {
    if (ch === '{') { if (text.trim().startsWith('@')) at.push(text.trim()); else sels = text; }
    else if (sels !== null) { out.push({ sels, body: text, at: [...at] }); sels = null; }
    else at.pop();
  }
  return out;
}
const rules = parse(css);
// The Board's named containers, each the body of one panel: { name: the panel's id }, from the rules of app.css that
// make a panel's body a container (`.panel[data-panel="<id>"] > .panel-body { container: <name> / inline-size; }`).
const CONTAINERS = Object.fromEntries([...css.matchAll(/\.panel\[data-panel="([a-z-]+)"\]\s*>\s*\.panel-body\s*\{\s*container:\s*([a-z][a-z0-9-]*)\s*\/\s*inline-size;?\s*\}/g)]
  .map(([, panel, name]) => [name, panel]));
// Whether at-rule q holds on a phone for an element drawn in the panel with id `panel` (tests or tests-settings, PART
// in panels/tests.js). Only the shapes known here are read: a @media or @container of (min-width: Npx) and
// (max-width: Npx) parts joined by "and" (a container with no name is taken as the phone's width; a named one is too
// when it is the body of that panel, and never holds when it is another panel's, as the element is not in it), and a
// @media of prefers-color-scheme: dark or prefers-reduced-motion: reduce (a phone at its default: no). Any other
// throws with it: a word after @media (not, only, screen), a container name of not, and, or, only or none among them,
// and a container name that no panel body of app.css is.
function holds(q, panel) {
  const m = /^@(media|container(?: (?!(?:not|and|or|only|none) )[a-z][a-z0-9-]*)?) (\(.+)$/.exec(q);
  const [kind, name] = m ? m[1].split(' ') : [];
  if (kind === 'media' && /^\((prefers-color-scheme: dark|prefers-reduced-motion: reduce)\)$/.test(m[2])) return false;
  const parts = m ? m[2].split(' and ').map((p) => /^\((min|max)-width: (\d+)px\)$/.exec(p)) : [null];
  if (parts.some((p) => !p) || (name && !Object.hasOwn(CONTAINERS, name))) throw new Error(`app.css: an at-rule these cases cannot read: ${q}`);
  if (name && CONTAINERS[name] !== panel) return false;
  return parts.every(([, k, n]) => (k === 'min' ? PHONE >= Number(n) : PHONE <= Number(n)));
}
// The declarations on a phone of every rule (of `from`, parse() of a sheet) whose selector list names `sel` exactly,
// for `sel` drawn in the panel `panel`, merged in order (a later one wins): a rule in an at-rule that does not hold
// there is left out.
function decls(sel, panel = 'tests', from = rules) {
  const out = {};
  for (const { sels, body, at } of from) {
    if (!sels.split(',').map((s) => s.trim()).includes(sel)) continue;
    if (at.some((q) => q.startsWith('@keyframes')) || !at.every((q) => holds(q, panel))) continue;
    for (const d of body.split(';')) {
      const i = d.indexOf(':');
      if (i > 0) out[d.slice(0, i).trim()] = d.slice(i + 1).trim();
    }
  }
  return out;
}
// The Tests page's own grid containers: each selector of the form .tests or .tests-<word> in a rule that sets
// display: grid.
const grids = () => [...new Set([...css.matchAll(/([^{}]+)\{([^{}]*)\}/g)]
  .filter(([, , body]) => /(^|;)\s*display:\s*grid\s*(;|$)/.test(body))
  .flatMap(([, sels]) => sels.split(',').map((s) => s.trim()))
  .filter((s) => /^\.tests(-[a-z-]+)?$/.test(s)))].sort();
const shrinks = (sel, panel, from) => /^minmax\(0,[^)]*\)$/.test(decls(sel, panel, from)['grid-template-columns'] || '');

// Bug: .tests had no column template, so its one column took the min-content width of the table. .tests-scroll grew
// to the table's full width, its overflow-x never took effect, and the whole page scrolled sideways.
test('Tests on a phone: .tests has one column of minmax(0, 1fr), so the table scrolls inside .tests-scroll and not the page', () => {
  assert.equal(decls('.tests').display, 'grid');
  assert.equal(decls('.tests')['grid-template-columns'], 'minmax(0, 1fr)');
  assert.equal(decls('.tests-scroll')['overflow-x'], 'auto');
});

// Bug: .tests-name had overflow-wrap: anywhere and no least width, so the browser shrank the File column first, to
// one letter, and each row was about 600 px tall.
test('Tests on a phone: the File column (.tests-name) is at least 20ch wide', () => {
  const m = /^(\d+(?:\.\d+)?)ch$/.exec(decls('.tests-name')['min-width'] || '');
  assert.ok(m, `.tests-name min-width in ch: ${decls('.tests-name')['min-width']}`);
  assert.ok(Number(m[1]) >= 20, `.tests-name min-width ${m[0]} is under 20ch`);
});

// Bug (issue 2679): on a phone each figure's heading shows over it (data-label), and a figure cell (.tests-num) is
// nowrap, so "Against its median" ran past its third of a 320px phone. The label wraps at its words there.
test('Tests on a phone: a figure\'s label over it wraps at its words', () => {
  const label = decls('.tests-files .tests-table td[data-label]::before');
  assert.equal(label.content, 'attr(data-label)');
  assert.equal(label['white-space'], 'normal', `.tests-files .tests-table td[data-label]::before white-space: ${label['white-space']}`);
});

// The same fault one level down: a grid that holds a <pre>, a table or a sideways-scrolling block, with no shrinkable
// column, grows to its widest line and runs past the panel. Each grid of the Tests page is named here with what it
// holds; a new one fails the last assertion until it is put in one list or the other.
const HOLDS = {
  '.tests': 'the figures, the filters, .tests-scroll with the table, and Auto-file with its preview table',
  '.tests-more': 'an opened row: its tabs and their panes',
  '.tests-pane': 'a tab\'s pane of an opened row: .tests-overview, .tests-acts or the Timeline',
  '.tests-overview': 'the Overview of an opened row: the diagnosis, .tests-acts, the tiles and the latest events',
  '.tests-acts': 'the actions of a row, .tests-preview and .tests-box',
  '.tests-box': 'the progress output, <pre class="tests-out">',
  '.tests-debug-cols': 'a debug run\'s reports, each a .tests-box with its diff in a <pre>',
  '.tests-preview': 'the text fields of an issue, a close or a case kept off',
  '.tests-rule': 'the fields of one auto-file rule',
  '.tests-speed': 'the Suite speed box: a running plan\'s .tests-box with its <pre>, and the plan\'s drawer',
  '.tests-speed-plan': 'the drawer of a plan: its settings and .tests-speed-cards',
  '.tests-speed-cards': 'the cards of a plan, each with its title and text fields',
  '.tests-patterns': 'the Commit patterns box: a running scan\'s .tests-box with its <pre>, and the scan\'s drawer',
  '.tests-patterns-drawer': 'the drawer of a scan: its patterns, each with its cards\' text, title and text fields',
};
// The panels a grid of HOLDS is drawn in, where not the Tests panel only: the panels' box (.tests, rootOf in
// parts/tests-rows.js) and Auto-file (autofile in parts/tests-actions.js) are in Test settings. A phone override must
// apply in each of them.
const DRAWN_IN = { '.tests': ['tests', 'tests-settings'], '.tests-preview': ['tests', 'tests-settings'], '.tests-rule': ['tests-settings'] };
const TEXT_ONLY = {
  '.tests-results-list': 'one line of text an action or an Optimize issue',
  '.tests-runs': 'one line of text a run or an event',
  '.tests-tiles': 'six tiles of text, one with small bars',
  '.tests-list': 'one line of text a file',
  '.tests-auto-log': 'one line of text an event',
};
test('Tests on a phone: each grid on the Tests page that holds a table, a <pre> or a scrolling block has a shrinkable column', () => {
  for (const sel of Object.keys(HOLDS)) {
    for (const panel of DRAWN_IN[sel] || ['tests']) {
      assert.equal(decls(sel, panel).display, 'grid', `${sel} is a grid in ${panel}`);
      assert.ok(shrinks(sel, panel), `${sel} (${HOLDS[sel]}) has one column of minmax(0, …) in ${panel}`);
    }
  }
  assert.deepEqual(grids(), [...Object.keys(HOLDS), ...Object.keys(TEXT_ONLY)].sort(), 'every grid of the Tests page is in HOLDS or TEXT_ONLY');
});

// Bug: holds() dropped any word after @media, so `@media not (max-width: 700px)` read as a phone rule and a rule that
// never applies on a phone passed these cases. A word it cannot read now throws, with the at-rule in the error.
test('Tests on a phone: holds() refuses an at-rule with a word it cannot read, and reads the shapes it knows', () => {
  for (const q of ['@media not (max-width: 700px)', '@media only screen and (max-width: 700px)', '@media screen (max-width: 700px)',
    '@container not (max-width: 700px)', '@container none (max-width: 700px)', '@media', '@media (max-width: 700px) or (min-width: 1px)']) {
    assert.throws(() => holds(q), (e) => e.message.includes(q), `holds(${JSON.stringify(q)}) throws and names it`);
  }
  assert.equal(holds('@media (max-width: 700px)'), true, 'holds("@media (max-width: 700px)")');
  assert.equal(holds('@media (min-width: 701px)'), false, 'holds("@media (min-width: 701px)")');
  assert.equal(holds('@media (min-width: 380px) and (max-width: 700px)'), true, 'holds("@media (min-width: 380px) and (max-width: 700px)")');
  assert.equal(holds('@container test-settings (max-width: 520px)', 'tests-settings'), true, 'holds("@container test-settings (max-width: 520px)", "tests-settings")');
  // Bug: any Tests page panel's container held, so it held for a grid of the Tests panel, which is not in Test
  // settings' body: an override there applies nowhere on that grid.
  assert.equal(holds('@container test-settings (max-width: 520px)', 'tests'), false, 'holds("@container test-settings (max-width: 520px)", "tests")');
  assert.equal(holds('@container (max-width: 380px)'), false, 'holds("@container (max-width: 380px)")');
  // Bug: a named container was taken as the phone's width whatever panel it is, so a phone override of a Tests page
  // grid put under `@container rules-panel (...)`, the Rules panel's body, passed these cases and applied nowhere on
  // the Tests page. A container that is no panel body of app.css is a name not read, so it throws.
  assert.equal(holds('@container rules-panel (max-width: 520px)', 'tests'), false, 'holds("@container rules-panel (max-width: 520px)", "tests"): the Rules panel holds nothing of the Tests page');
  assert.throws(() => holds('@container tests-nowhere (max-width: 520px)'), (e) => e.message.includes('@container tests-nowhere (max-width: 520px)'),
    'holds("@container tests-nowhere (max-width: 520px)") throws and names it');
  assert.equal(holds('@media (prefers-color-scheme: dark)'), false, 'holds("@media (prefers-color-scheme: dark)")');
});

// Bug: the .tests-debug-cols phone override moved into `@container test-settings (...)` still passed, though the
// debug grid is drawn in the Tests panel (parts/tests-debug.js), not in Test settings' body, so the override applies
// nowhere on it. This runs that sheet.
test('Tests on a phone: a phone override of a Tests panel grid under Test settings\' container does not count', () => {
  const from = '@media (max-width: 700px) { .tests-debug-cols {', to = '@container test-settings (max-width: 520px) { .tests-debug-cols {';
  assert.ok(css.includes(from), `app.css has "${from}"`);
  const moved = parse(css.replace(from, to));
  assert.ok(shrinks('.tests-debug-cols', 'tests'), '.tests-debug-cols shrinks in tests with app.css as it is');
  assert.equal(shrinks('.tests-debug-cols', 'tests', moved), false, `.tests-debug-cols with its override moved to "${to}"`);
});

// Bug (issue 74): a judge's text ran the page's width in a monospace box. jsdom lays nothing out, so this reads the
// rule: the formatted text (.tests-md) is at most 80ch wide and keeps the page's font.
test('Tests results: a judge\'s formatted text is at most 80ch wide, in the page\'s font', () => {
  assert.equal(decls('.tests-md')['max-width'], '80ch');
  assert.equal(decls('.tests-md')['font-family'], undefined, 'no font of its own');
});

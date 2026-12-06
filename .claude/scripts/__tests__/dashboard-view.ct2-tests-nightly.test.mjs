// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Tests page head (index.html): the nightly run's notice, a chip with the snapshot's words
// (tests.nightlyOff: the pack names test.main and the rule nightly is off) in a link to that rule on the Rules tab; and
// the Release Tier's line (tests.releaseTier, with a Card Spine), a warning when the last whole run is old.
// Shared setup: dashboard-view.helpers.mjs (TA.snap(): the Tests part) and dashboard-view.ct2-helpers.mjs (index.html).
import assert from 'node:assert/strict';
import { deliver, next, cases, panel, TA, T0 } from './dashboard-view.helpers.mjs';
import { v2, live } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const { snap, tp } = TA;
const WORDS = 'test.main is set, but the nightly run is off (rules.nightly): the whole test on main runs only when you start it';
const withWords = (words) => { const d = snap(); if (words) d.panels.tests.data.tests.nightlyOff = words; return d; };
// The Test Map & Suite Speed view, which draws no File Explorer figures, with one project picked by Show.
const show = (words) => { const w = v2({ query: '?tab=tests&view=map&project=sample' }); deliver(w, withWords(words)); return w; };

// Bug it catches: a project whose whole suite no longer runs by itself sees no word of it on the Tests page (the chip
// drawn with the File Explorer's figures alone, so missing from the other views), or sees a chip whose link, opened in
// a new tab, drops the picked project or does not lead to the rule that turns the nightly run on, or sees one with no
// notice in the snapshot.
test('Tests page head: the nightly notice is a chip linked to the rule in each view, and none without it', () => {
  const w = show(WORDS), a = tp(w).querySelector('a.tests-nightly');
  assert.ok(a, `no nightly chip in the Test Map view's head: ${tp(w).outerHTML.slice(0, 600)}`);
  assert.equal(a.parentElement.firstElementChild, a, `the chip is not the page's first part: ${a.parentElement.outerHTML.slice(0, 600)}`);
  assert.equal(a.textContent, WORDS);
  assert.ok(a.querySelector('.chip, [class*="chip"]'), `the words are not drawn as a chip: ${a.outerHTML}`);
  const url = new URL(a.href, 'https://board.example.com/');
  assert.deepEqual(['tab', 'rule', 'project', 'repo'].map((k) => url.searchParams.get(k)), ['rules', 'nightly', 'sample', 'sample'],
    `the chip's link: ${a.href}`);
  // The next snapshot, with the rule turned on (no nightlyOff), on the same page: the chip goes.
  next(w, withWords(null));
  assert.equal(tp(w).querySelector('.tests-nightly'), null, 'a chip with no nightlyOff in the snapshot');
});

// The views that show no Tests panel: the chip heads that view's own panel, and goes with the next snapshot that has
// no nightlyOff. Views whose words differ only in the panel id and query.
const shownIn = (view, id) => {
  const w = v2({ query: `?tab=tests&view=${view}` }); deliver(w, withWords(WORDS));
  const p = panel(w, id), a = p.querySelector('a.tests-nightly');
  assert.ok(a, `no nightly chip in the ${view} view's panel ${id}: ${p.outerHTML.slice(0, 600)}`);
  // Heads the view: no element with text comes before the chip in the panel's body.
  const before = Array.from(p.querySelector('.panel-body').querySelectorAll('*'))
    .filter((x) => !x.contains(a) && (x.compareDocumentPosition(a) & w.Node.DOCUMENT_POSITION_FOLLOWING) && x.textContent.trim());
  assert.deepEqual(before.map((x) => x.outerHTML.slice(0, 120)), [], `the chip is not the first part of ${id}`);
  assert.equal(a.textContent, WORDS);
  assert.equal(new URL(a.href, 'https://board.example.com/').searchParams.get('rule'), 'nightly', `the chip's link: ${a.href}`);
  // The next snapshot turns the rule on and changes nothing else of the view's own part: the chip goes all the same.
  next(w, withWords(null));
  assert.equal(p.querySelector('.tests-nightly'), null, `a chip in ${id} with no nightlyOff in the snapshot`);
};
// Bug it catches: Test Settings & Auto-file shows the tests-settings panel alone, so with test.main set and the
// nightly rule off it says nothing of the nightly run.
test('Test Settings view: the nightly chip heads the settings panel', () => shownIn('settings', 'tests-settings'));
// Bug it catches: Diff Scan shows the release-diffscan panel alone, drawn from the Release part, so it showed no chip,
// or kept a stale one when only the Tests part changed.
test('Diff Scan view: the nightly chip heads the Diff Scan panel', () => shownIn('diffscan', 'release-diffscan'));
// Bug it catches: with both Tests panels collapsed, the live feed defers each Tests event (app-feed.js defer) and no
// Tests panel draws, so Diff Scan kept the chip of a nightly rule that was turned on since.
test('Diff Scan view: a Tests event takes the chip away while both Tests panels are collapsed', () => {
  // Reduced motion: a collapse hides the body at once, with no fold timer to run.
  const d = withWords(WORDS), w = live({ query: '?tab=tests&view=diffscan', reducedMotion: true }, d);
  const p = panel(w, 'release-diffscan');
  assert.ok(p.querySelector('a.tests-nightly'), `no nightly chip before the rule changed: ${p.outerHTML.slice(0, 600)}`);
  for (const id of ['tests', 'tests-settings']) {
    const t = panel(w, id);
    t.querySelector('.tool.collapse').click();
    assert.equal(t.querySelector('.panel-body').hidden, true, `${id} is not collapsed`);
  }
  const later = new Date(Date.parse(d.updatedAt) + 60000).toISOString();
  w.sources[0].emit('panel', { id: 'tests', part: withWords(null).panels.tests, updatedAt: later });
  assert.equal(p.querySelector('.tests-nightly'), null, 'Diff Scan kept the chip after a Tests event with no nightlyOff');
});

// Bug it catches: with a Card Spine, the Tests page head says nothing of the Release Tier, or draws its line in the
// normal colour when the last whole run is over 14 days old (staleDays), so files no card runs go unrun unseen; or
// draws it as a warning for a run 2 days old; or draws a line for a project with no Spine (no releaseTier).
const tier = (days) => {
  const d = snap();
  if (days !== null) d.panels.tests.data.tests.releaseTier = { files: 5, lastWhole: new Date(T0 - days * 86400000).toISOString(), staleDays: 14 };
  return d;
};
test('Tests page head: the Release Tier line warns for a last whole run 20 days ago, not 2 days ago, and is none with no Spine', () => {
  const w = v2({ query: '?tab=tests&view=map&project=sample' });
  deliver(w, tier(20));
  const old = tp(w).querySelector('.tests-release');
  assert.ok(old, `no Release Tier line in the Tests page head: ${tp(w).outerHTML.slice(0, 600)}`);
  assert.match(old.textContent, /^Release Tier: 5 files, last whole run \d\d\/\d\d\/2026$/);
  assert.ok(old.classList.contains('chip-warn'), `a run 20 days ago is not drawn in the warning colour: ${old.outerHTML}`);
  next(w, tier(2));
  const fresh = tp(w).querySelector('.tests-release');
  assert.ok(fresh && fresh.classList.contains('chip-quiet'), `a run 2 days ago is not drawn in the normal colour: ${fresh && fresh.outerHTML}`);
  next(w, tier(null));
  assert.equal(tp(w).querySelector('.tests-release'), null, 'a Release Tier line with no releaseTier in the snapshot');
});

// The views that show no Tests panel draw the Release Tier's line in their own panel, as a warning for a run 20 days ago.
const tierIn = (view, id) => {
  const w = v2({ query: `?tab=tests&view=${view}` }); deliver(w, tier(20));
  const p = panel(w, id), el = p.querySelector('.tests-release');
  assert.ok(el && el.classList.contains('chip-warn'), `no Release Tier warning in the ${view} view's panel ${id}: ${p.outerHTML.slice(0, 600)}`);
};
// Bug it catches: Test Settings & Auto-file shows the tests-settings panel alone, which drew the nightly chip but no
// Release Tier line.
test('Test Settings view: the Release Tier line heads the settings panel', () => tierIn('settings', 'tests-settings'));
// Bug it catches: Diff Scan shows the release-diffscan panel alone, which drew the nightly chip but no Release Tier line.
test('Diff Scan view: the Release Tier line heads the Diff Scan panel', () => tierIn('diffscan', 'release-diffscan'));

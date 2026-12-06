// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Diff Scan view (index.html), drawn from the Release part: the nightly run's chip (tests.nightlyOff,
// of the Tests part) heads it with no project that releases with Conveyor too, and follows a live part of Tests alone.
// The other views: ct2-tests-nightly.
// Shared setup: dashboard-view.helpers.mjs (TA.snap(): the Tests part) and dashboard-view.ct2-helpers.mjs (index.html).
import assert from 'node:assert/strict';
import { deliver, next, cases, panel, TA } from './dashboard-view.helpers.mjs';
import { v2, live } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const WORDS = 'test.main is set, but the nightly run is off (rules.nightly): the whole test on main runs only when you start it';
// The snapshot with no project that releases (release.records empty), and the chip's words or none.
const withRelease = (words) => {
  const d = TA.snap();
  if (words) d.panels.tests.data.tests.nightlyOff = words;
  return d;
};
const noRelease = (words) => {
  const d = withRelease(words);
  d.panels.release.data.records = [];
  return d;
};

// Bug it catches: with no project that releases with Conveyor, Diff Scan drew its empty state alone (the Board's
// empty(), not the render that adds the chip), so a project with test.main set and the nightly rule off saw no notice
// there; or the chip stayed after a snapshot that turned the rule on and left the Release part as it was.
test('Diff Scan with no project that releases: the nightly chip heads the empty state, and goes with the rule on', () => {
  const w = v2({ query: '?tab=tests&view=diffscan' });
  deliver(w, noRelease(WORDS));
  const p = panel(w, 'release-diffscan'), body = p.querySelector('.panel-body'), a = body.querySelector('a.tests-nightly');
  assert.ok(a, `no nightly chip in the empty Diff Scan: ${p.outerHTML.slice(0, 600)}`);
  assert.equal(a.textContent, WORDS);
  const empty = body.querySelector('.state-empty');
  assert.ok(empty && /No project releases with Conveyor/.test(empty.textContent), `the empty state went: ${body.outerHTML.slice(0, 600)}`);
  assert.ok(a.compareDocumentPosition(empty) & w.Node.DOCUMENT_POSITION_FOLLOWING, `the chip is not above the empty state: ${body.outerHTML.slice(0, 600)}`);
  next(w, noRelease(null));
  assert.equal(body.querySelector('.tests-nightly'), null, 'a chip in the empty Diff Scan with no nightlyOff in the snapshot');
});

// Bug it catches: on the live Board, turning the nightly rule on changes the Tests part alone, and the live feed draws
// only the panels of the part it sends, so Diff Scan (drawn from the Release part) kept the chip that says it is off.
test('Diff Scan on the live feed: the chip goes when one live part of Tests alone turns the rule on', () => {
  const w = live({ query: '?tab=tests&view=diffscan' }, withRelease(WORDS));
  const p = panel(w, 'release-diffscan');
  assert.ok(p.querySelector('.panel-body a.tests-nightly'), `no nightly chip in Diff Scan: ${p.outerHTML.slice(0, 600)}`);
  assert.ok(p.querySelector('.release-scan-view'), `Diff Scan draws no project row: ${p.outerHTML.slice(0, 600)}`);
  const d = withRelease(null);
  w.sources[0].emit('panel', { id: 'tests', part: d.panels.tests, updatedAt: '2026-12-06T17:00:00Z' });
  assert.equal(p.querySelector('.tests-nightly'), null, `a chip in Diff Scan after the Tests part alone turned the rule on: ${p.outerHTML.slice(0, 600)}`);
});

// Bug it catches: heads() drew Diff Scan again only when the notices' words changed, so a Tests draw for another
// project (same words, a link with another ?repo=) left the old project's link, which opens that project's rule.
test('Diff Scan draws again when a head notice keeps its words but links to another project', () => {
  const w = v2({ query: '?tab=tests&view=diffscan' });
  deliver(w, withRelease(WORDS));
  const p = panel(w, 'release-diffscan');
  assert.ok(p.querySelector('.panel-body a.tests-nightly'), `no nightly chip in Diff Scan: ${p.outerHTML.slice(0, 600)}`);
  const chip = () => {
    const a = w.document.createElement('a');
    a.className = 'tests-nightly'; a.href = '?view=rules&rule=nightly&repo=other-project'; a.textContent = WORDS;
    return [a];
  };
  w.DASH_APP.use('release-scan').heads(chip);
  const a = p.querySelector('.panel-body a.tests-nightly');
  assert.ok(a && /repo=other-project/.test(a.getAttribute('href')), `Diff Scan kept the old link: ${a && a.getAttribute('href')}`);
});

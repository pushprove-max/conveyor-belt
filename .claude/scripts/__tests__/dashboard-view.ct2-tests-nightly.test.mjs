// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Tests page head (index.html): the nightly run's notice, a chip with the snapshot's words
// (tests.nightlyOff: the pack names test.main and the rule nightly is off) in a link to that rule on the Rules tab; and
// the Release Tier's line (tests.releaseTier, with a Card Spine), a warning when the last whole run is old. Diff Scan's
// chip with no project that releases with Conveyor, and on a live part of Tests alone.
// Shared setup: dashboard-view.helpers.mjs (TA.snap(): the Tests part) and dashboard-view.ct2-helpers.mjs (index.html).
import assert from 'node:assert/strict';
import { deliver, next, tick, settle, cases, panel, TA, T0 } from './dashboard-view.helpers.mjs';
import { v2, live, showAt, shown } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const { snap, tp } = TA;

test('Tests head drops no tests yet when the project gains a command', () => {
  const w = v2({ query: '?tab=tests&project=sample' }), d = snap();
  d.panels.tests.data.tests.noTestsYet = true;
  deliver(w, d);
  assert.match(tp(w).textContent, /no tests yet/);
  next(w, snap());
  assert.doesNotMatch(tp(w).textContent, /no tests yet/);
});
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
  assert.equal(w.document.getElementById('page-title').textContent, 'Test Map & Suite Speed');
  assert.equal(tp(w).querySelector('.vfy-head > a.tests-nightly:first-child'), a, 'the notice comes first without a second title');
  assert.equal(a.textContent, 'Nightly off');
  assert.equal(a.title, WORDS);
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
  assert.equal(w.document.getElementById('page-title').textContent, w.document.getElementById('sub-' + view).firstChild.textContent);
  assert.equal(p.querySelector('.vfy-head > a.tests-nightly:first-child'), a, `the notice comes first without a second title in ${id}`);
  assert.equal(a.textContent, 'Nightly off');
  assert.equal(a.title, WORDS);
  assert.equal(new URL(a.href, 'https://board.example.com/').searchParams.get('rule'), 'nightly', `the chip's link: ${a.href}`);
  // The next snapshot turns the rule on and changes nothing else of the view's own part: the chip goes all the same.
  next(w, withWords(null));
  assert.equal(p.querySelector('.tests-nightly'), null, `a chip in ${id} with no nightlyOff in the snapshot`);
  if (view === 'diffscan') assert.equal(p.querySelector('.vfy-head'), null, 'no empty row after the last notice goes');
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
  const d = withWords(WORDS), w = live({ pair: ['tests', 'tests-settings'], query: '?tab=tests&view=diffscan', reducedMotion: true }, d);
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
// Bug it catches: the reply to a Tests action sent before that Tests event drew the Tests part again, and gave Diff
// Scan the head notices of the older part the collapsed panels still held, so the chip came back.
test('Diff Scan view: a Tests action\'s reply after that event does not bring the nightly chip back', async () => {
  const d = TA.snap({ acts: [TA.rec()] });
  d.panels.tests.data.tests.nightlyOff = WORDS;
  const w = live({ pair: ['tests', 'tests-settings'], query: '?tab=tests&view=history', reducedMotion: true }, d);
  TA.tp(w).querySelector('[data-act="tab-history-actions"]').click();
  let answer;
  w.replies = { control: new Promise((r) => { answer = r; }) };
  TA.tp(w).querySelector('[data-act="stop"]').click();
  const p = shown(w, 'release-diffscan');
  for (const id of ['tests', 'tests-settings']) panel(w, id).querySelector('.tool.collapse').click();
  w.sources[0].emit('panel', { id: 'tests', part: TA.snap({ acts: [TA.rec()] }).panels.tests, updatedAt: new Date(Date.parse(d.updatedAt) + 60000).toISOString() });
  assert.equal(p.querySelector('.tests-nightly'), null, 'Diff Scan kept the chip after a Tests event with no nightlyOff');
  answer(TA.reply('stop sent'));
  await settle(); await settle(); await settle();
  assert.equal(p.querySelector('.tests-nightly'), null, 'the Stop reply brought back the chip of the older Tests part');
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
  assert.match(old.textContent, /^Release Tier: 5 files · last whole run \d\d\/\d\d\/2026$/);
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

// A view left open as the last whole run passes 14 days, with no new Tests part: the clock's tick alone turns the line
// to a warning.
const agedIn = (view, id) => {
  const w = v2({ query: `?tab=tests&view=${view}&project=sample` }); deliver(w, tier(13.99));
  const line = () => panel(w, id).querySelector('.tests-release');
  assert.ok(line() && line().classList.contains('chip-quiet'), `a run 13.99 days ago is not drawn in the normal colour: ${line() && line().outerHTML}`);
  tick(w, 3600000);
  assert.ok(line() && line().classList.contains('chip-warn'), `the line kept the normal colour after the run passed 14 days: ${line() && line().outerHTML}`);
};
// Bug it catches: an unchanged Tests part draws nothing and no Tests panel had a tick, so an open Test Map kept the
// normal colour after the limit until the Tests part changed.
test('Test Map view: the Release Tier line turns to a warning as the clock passes 14 days', () => agedIn('map', 'tests'));
// Bug it catches: Diff Scan drew its head again only when the notices' words changed, and the warning changes only
// the colour, so it kept the normal one.
test('Diff Scan view: the Release Tier line turns to a warning as the clock passes 14 days', () => agedIn('diffscan', 'release-diffscan'));

// The snapshot with no project that releases with Conveyor (release.records empty), and the chip's words or none.
const noRelease = (words) => { const d = withWords(words); d.panels.release.data.records = []; return d; };

// Bug it catches: with no project that releases with Conveyor, Diff Scan drew its empty state alone (the Board's
// empty(), not the render that adds the chip), so a project with test.main set and the nightly rule off saw no notice
// there; or the chip stayed after a snapshot that turned the rule on and left the Release part as it was.
test('Diff Scan with no project that releases: the nightly chip heads the empty state, and goes with the rule on', () => {
  const w = v2({ query: '?tab=tests&view=diffscan' });
  deliver(w, noRelease(WORDS));
  const p = panel(w, 'release-diffscan'), body = p.querySelector('.panel-body'), a = body.querySelector('a.tests-nightly');
  assert.ok(a, `no nightly chip in the empty Diff Scan: ${p.outerHTML.slice(0, 600)}`);
  assert.equal(a.textContent, 'Nightly off');
  assert.equal(a.title, WORDS);
  const empty = body.querySelector('.state-empty');
  assert.ok(empty && /No project releases with Conveyor/.test(empty.textContent), `the empty state went: ${body.outerHTML.slice(0, 600)}`);
  assert.ok(a.compareDocumentPosition(empty) & w.Node.DOCUMENT_POSITION_FOLLOWING, `the chip is not above the empty state: ${body.outerHTML.slice(0, 600)}`);
  next(w, noRelease(null));
  assert.equal(body.querySelector('.tests-nightly'), null, 'a chip in the empty Diff Scan with no nightlyOff in the snapshot');
});

// Bug it catches: on the live Board, turning the nightly rule on changes the Tests part alone, and the live feed draws
// only the panels of the part it sends, so Diff Scan (drawn from the Release part) kept the chip that says it is off.
test('Diff Scan on the live feed: the chip goes when one live part of Tests alone turns the rule on', () => {
  const w = live({ query: '?tab=tests&view=diffscan' }, withWords(WORDS));
  const p = panel(w, 'release-diffscan');
  assert.ok(p.querySelector('.panel-body a.tests-nightly'), `no nightly chip in Diff Scan: ${p.outerHTML.slice(0, 600)}`);
  assert.ok(p.querySelector('.release-scan-view'), `Diff Scan draws no project row: ${p.outerHTML.slice(0, 600)}`);
  const d = withWords(null);
  w.sources[0].emit('panel', { id: 'tests', part: d.panels.tests, updatedAt: '2026-12-06T17:00:00Z' });
  assert.equal(p.querySelector('.tests-nightly'), null, `a chip in Diff Scan after the Tests part alone turned the rule on: ${p.outerHTML.slice(0, 600)}`);
});

// Bug it catches (self-heals entry hf506d81ca8b6): Scope picked a project whose Tests part had not come, and Diff Scan
// kept the nightly chip of the project shown before, whose plain click opens the rule of the project picked.
test('Diff Scan after Scope picks another project: no head notice of the project shown before', () => {
  const d = withWords(WORDS), m = d.panels.machine.data;
  m.repos = ['sample', 'widgetshop']; m.projects.push({ ...m.projects[0], repo: 'widgetshop' });
  d.panels.tests.data.repos = ['sample', 'widgetshop'];
  const w = v2({ query: '?tab=tests&view=diffscan&project=sample' });
  deliver(w, d);
  const p = panel(w, 'release-diffscan');
  assert.ok(p.querySelector('a.tests-nightly'), `no nightly chip of sample: ${p.outerHTML.slice(0, 600)}`);
  showAt(w, 'widgetshop');
  assert.equal(p.querySelector('a.tests-nightly'), null, `sample's chip under widgetshop: ${p.outerHTML.slice(0, 600)}`);
});

// Bug it catches: heads() drew Diff Scan again only when the notices' words changed, so a Tests draw for another
// project (same words, a link with another ?repo=) left the old project's link, which opens that project's rule.
test('Diff Scan draws again when a head notice keeps its words but links to another project', () => {
  const w = v2({ query: '?tab=tests&view=diffscan' });
  deliver(w, withWords(WORDS));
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

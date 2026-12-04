// SPDX-License-Identifier: Apache-2.0
// The Release panel's notes part (#release-notes, parts/release-notes.js): the release notes of the version in the
// field, read from the server (GET release-notes), shown under step 1; Edit opens them in a text box, Save writes the
// text back (POST release-notes), Cancel drops the edit, and the style check's findings show under the box without
// stopping the Save. Shared setup: dashboard-view.helpers.mjs.
import assert from 'node:assert/strict';
import { boot, deliver, next, full, panel, act, settle, cases, cssAt, STORE, T0, iso, clone } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);
const page = () => boot({ list: ['release'], open: ['release'] });
const HEAD = 'b'.repeat(40);
// The plugin's next version 1.1.0: a draft of it in the state folder (drafted), or (onMain) notes of it on main only.
function data(drafted = true) {
  const d = full();
  d.panels.release.data.records = [{ repo: 'plugin', url: 'https://github.com/example/plugin', suiteMachine: null, suites: [],
    release: { tag: 'v1.0.0', count: 2, next: '1.1.0', notes: !drafted, written: drafted ? ['1.0.0'] : ['1.0.0', '1.1.0'], drafts: drafted ? ['1.1.0'] : [], head: HEAD, releases: true, commits: [] } }];
  return d;
}
const DRAFT = '## Fixed\n- The Board shows `conveyor.sh release` again.\nThanks to everyone.\n';
const notesOf = (w) => panel(w, 'release').querySelector('#release-notes');
const typeIn = (w, box, text) => { box.value = text; box.dispatchEvent(new w.Event('input')); };
// Edit reads the notes again (GET release-notes), then opens the box.
async function editOpened(w) { act(notesOf(w), 'notes-edit').click(); await settle(); await settle(); await settle(); }
async function opened(w, drafted, text = DRAFT) {
  w.notesBody = () => ({ source: drafted ? 'draft' : 'main', text });
  deliver(w, data(drafted));
  await settle(); await settle();
  return notesOf(w);
}

// Bug this guards (#2148): the draft release-prep saved in the state folder could be read only on the build machine;
// the Release panel must show it under step 1, read from the server for the version in the field.
test('the draft in the state folder shows under step 1, as headings, list items and code spans', async () => {
  const w = page();
  const part = await opened(w, true);
  assert.deepEqual(w.notesAsks, ['release-notes?repo=plugin&version=1.1.0'], 'the notes of the version in the field are read once');
  assert.ok(part && part.closest('[data-step="release-notes"]'), 'the part #release-notes is in step 1');
  assert.equal(part.querySelector('.release-notes-head').textContent, 'Fixed');
  assert.match(part.querySelector('.release-notes-list li').textContent, /The Board shows conveyor\.sh release again\./);
  assert.equal(part.querySelector('.release-notes-list code, .release-notes-list .notes-at').textContent, 'conveyor.sh release', 'text in backticks is a code span, without its backticks');
  assert.match(part.querySelector('.release-notes-text').textContent, /Thanks to everyone\./);
});

// Bug this guards (#2148): a version whose notes are already on main (committed by hand) has no draft; the part must
// show main's file, so the owner can edit it too.
test('a version with notes on main only shows main\'s file', async () => {
  const w = page();
  const part = await opened(w, false, 'Notes on main.\n');
  assert.ok(part, 'the part shows for notes on main');
  assert.equal(part.querySelector('.release-notes-text').textContent, 'Notes on main.');
});

// Bug this guards: Cancel must drop the edit: nothing is sent, and the notes shown are the ones read.
test('Edit opens a text box with the notes; Cancel drops the edit and sends nothing', async () => {
  const w = page();
  await opened(w, true);
  await editOpened(w);
  const box = notesOf(w).querySelector('textarea.release-notes-edit');
  assert.equal(box.value, DRAFT, 'the box holds the notes as read');
  typeIn(w, box, 'Something else.');
  act(notesOf(w), 'notes-cancel').click();
  await settle();
  assert.equal(notesOf(w).querySelector('textarea'), null, 'the box is closed');
  assert.match(notesOf(w).querySelector('.release-notes-text').textContent, /Thanks to everyone\./, 'the notes read show again');
  assert.deepEqual(w.posts, [], 'Cancel sends nothing');
});

// Bug this guards (#2148): Save must write the edited text through the server route, and the style check's findings
// must show under the box as lines to look at, never as a refused Save.
test('Save sends the text to release-notes; the style check findings show under the box and the Save stands', async () => {
  const w = page();
  await opened(w, true);
  await editOpened(w);
  typeIn(w, notesOf(w).querySelector('textarea'), '### Fix #12\nIssue #12 is fixed.');
  const findings = ['release/1.1.0.md:1: a ### heading: ### Fix #12', 'release/1.1.0.md:1: an issue or pull request number: ### Fix #12'];
  w.replies = { 'release-notes': { ok: true, status: 200, json: () => Promise.resolve({ checked: true, findings }) } };
  act(notesOf(w), 'notes-save').click();
  await settle(); await settle(); await settle();
  assert.deepEqual(w.posts.map((p) => [p.url, p.body]), [['release-notes', { repo: 'plugin', version: '1.1.0', text: '### Fix #12\nIssue #12 is fixed.' }]]);
  const part = notesOf(w);
  assert.equal(part.querySelector('textarea'), null, 'a saved edit closes the box');
  assert.match(part.querySelector('.release-notes-text').textContent, /Issue #12 is fixed\./, 'the text saved shows');
  const check = part.querySelector('.release-notes-check');
  // Bug: the findings were counted as lines; the check can find two breaks on one line (### Fix #12).
  assert.match(check.textContent, /^Saved\. The style check found 2 breaks of the notes style\./);
  // Both findings are on line 1, and each shows its own text: a count of the lines (1) or empty items fails here.
  assert.deepEqual(Array.from(check.querySelectorAll('.release-notes-findings li.why-block'), (li) => li.textContent), findings, 'one item a finding, with its text');
  assert.equal(w.notesAsks.length, 2, 'read to show, and again on Edit; the text saved is shown as sent, not read again');
});

// Bug this guards: Edit opened the text the panel read when it was drawn, so a Save from a second tab was lost when this
// tab saved over it. Edit reads the notes again and opens the box with what the build machine holds now.
test('Edit opens the notes as the build machine holds them now, not as first shown', async () => {
  const w = page();
  await opened(w, true);
  w.notesBody = () => ({ source: 'draft', text: 'Saved from another tab.\n' });
  await editOpened(w);
  assert.equal(notesOf(w).querySelector('textarea').value, 'Saved from another tab.\n');
  assert.equal(w.notesAsks.length, 2, 'Edit read the notes again');
});

// Bug this guards: a version typed in the field drew its row again without the #release-notes address, so the
// /units pane's link found no notes until the next full draw of the panel.
test('a version typed in the field keeps the #release-notes address on the notes', async () => {
  const w = page();
  await opened(w, true);
  const field = panel(w, 'release').querySelector('[data-field="version"]');
  field.value = '1.1.0 '; field.dispatchEvent(new w.Event('input'));
  await settle(); await settle();
  assert.ok(notesOf(w), 'the notes of the version typed still carry the id release-notes');
  assert.equal(panel(w, 'release').querySelectorAll('#release-notes').length, 1, 'one part has the id');
});

// The /units pane's link: ?notesOf=<project>&notes=<version>#release-notes. Two projects, plugin then other, next 1.1.0 and
// its draft each, and the draft 1.2.0 in the projects `has` names; the page boots on the link's address with Release
// collapsed by default (at the length `rows` when given), and each scroll is kept as the node scrolled to, with
// whether the panel was cut to its length then (jsdom has no scrollIntoView). The frames run once the data is drawn.
function linkData(has) {
  const d = data(true), rec = d.panels.release.data.records[0];
  const drafted = (repo) => ({ ...rec.release, drafts: has.includes(repo) ? ['1.1.0', '1.2.0'] : ['1.1.0'] });
  d.panels.release.data.records = ['plugin', 'other'].map((repo) => ({ ...rec, repo, release: drafted(repo) }));
  return d;
}
function linkBoot(query, rows, feed = false) {
  const store = rows ? { [STORE]: JSON.stringify({ tabs: { overview: { lengths: { release: rows } } } }) } : {};
  const w = boot({ list: ['release'], query, store, feed });
  w.scrolled = [];
  w.Element.prototype.scrollIntoView = function () { w.scrolled.push({ node: this, cut: panel(w, 'release').querySelector('.panel-body').classList.contains('scrolls') }); };
  w.notesBody = () => ({ source: 'draft', text: DRAFT });
  return w;
}
async function linkOpened(query, d, rows) {
  const w = linkBoot(query, rows);
  deliver(w, d);
  await settle(); await settle();
  while (w.frames.length) w.frames.shift()();
  return w;
}
const fieldOf = (w, repo) => panel(w, 'release').querySelector(`[data-project="${repo}"] [data-field="version"]`).value;

// Bug this guards: the /units pane's link opened the Board with Release collapsed (closed by default) and the next version in
// the field, so the owner saw neither the draft it named nor its notes, and the page did not go to them. And (E1) the
// one scroll ran as the panel was drawn, before arrange() cut it to its length: with Release at one row, the notes of
// the second project were left below the cut.
test('the /units pane\'s link opens the collapsed Release panel at the named project\'s draft and scrolls to its notes once', async () => {
  const w = await linkOpened('?notesOf=other&notes=1.2.0#release-notes', linkData(['plugin', 'other']), 1);
  const p = panel(w, 'release');
  assert.equal(p.dataset.collapsed, 'false', 'the panel that declares the anchor release-notes is open at start');
  assert.deepEqual([fieldOf(w, 'plugin'), fieldOf(w, 'other')], ['1.1.0', '1.2.0'], 'the named project shows the draft; the other keeps its next version, though it has that draft too');
  const notes = notesOf(w);
  assert.ok(notes && notes.closest('[data-project="other"]'), 'the id release-notes is on the named project\'s notes');
  assert.equal(p.querySelectorAll('#release-notes').length, 1, 'one part has the id');
  assert.deepEqual(w.scrolled, [{ node: notes, cut: true }], 'the page scrolls to those notes once they are drawn and the panel is cut to its one row');
  next(w, linkData(['plugin', 'other']));
  await settle(); await settle();
  while (w.frames.length) w.frames.shift()();
  assert.equal(w.scrolled.length, 1, 'a later draw does not scroll the page again');
  assert.equal(fieldOf(w, 'other'), '1.2.0', 'a later draw keeps the version the link put in');
});

// Bug this guards: the named project first came in a live panel event, and the page began to scroll before the next
// frame. arrangeSoon() then held arrange() until the scroll ended (app-hold.js), but the notes scroll ran two frames
// after the draw, before Release was cut to its one row, so the notes were left below the cut.
test('a /units pane\'s link to a project that first comes in a live event scrolls to its notes after the cut a scroll held', async () => {
  const w = linkBoot('?notesOf=other&notes=1.2.0#release-notes', 1, true), es = w.sources[0], d = linkData(['other']);
  const first = clone(d);
  first.panels.release.data.records = first.panels.release.data.records.filter((r) => r.repo === 'plugin');
  es.readyState = 1; es.emit('open');
  es.emit('snapshot', Object.assign(first, { revs: { release: 1 } }));
  await settle(); await settle();
  while (w.frames.length) w.frames.shift()();
  assert.equal(notesOf(w), null, 'the snapshot has no project other, so no notes to scroll to yet');
  es.emit('panel', { id: 'release', part: d.panels.release, rev: 2, updatedAt: iso(T0) });
  w.dispatchEvent(new w.Event('scroll'));
  await settle(); await settle();
  while (w.frames.length) w.frames.shift()();
  assert.deepEqual(w.scrolled, [], 'no scroll while arrange() waits for the page scroll to end');
  // A click ends the hold at once (app-hold.js release), which runs the held arrange().
  w.document.body.dispatchEvent(new w.Event('click', { bubbles: true }));
  while (w.frames.length) w.frames.shift()();
  assert.deepEqual(w.scrolled, [{ node: notesOf(w), cut: true }], 'the one scroll runs after arrange() cut Release to its one row');
});

// Bug this guards: with no ?notesOf=, the link's version must go to each project whose draft it is, and never to a
// project with no such draft in the state folder (a stale link), which keeps its next version. And (E2) the id went to
// the first project's notes, of its own next version, not to the notes of the draft the link names.
test('with no ?notesOf=, the link\'s version goes to each project that has its draft, and the id to its notes', async () => {
  const w = await linkOpened('?notes=1.2.0#release-notes', linkData(['other']));
  assert.deepEqual([fieldOf(w, 'plugin'), fieldOf(w, 'other')], ['1.1.0', '1.2.0']);
  assert.ok(notesOf(w).closest('[data-project="other"]'), 'the id is on the notes of the draft 1.2.0, not on plugin\'s notes of 1.1.0');
});

// Bug this guards: with no ?notesOf= and two projects that have the link's draft, linked() filled only the first
// one's field; the case above gives one project the draft, so it passed.
test('with no ?notesOf=, the link\'s version goes to every project that has its draft, not the first only', async () => {
  const w = await linkOpened('?notes=1.2.0#release-notes', linkData(['plugin', 'other']));
  assert.deepEqual([fieldOf(w, 'plugin'), fieldOf(w, 'other')], ['1.2.0', '1.2.0']);
});

// Bug this guards: a Save the server refuses must keep the owner's text in the open box and say why.
test('a refused Save keeps the box open with the text and says why', async () => {
  const w = page();
  await opened(w, true);
  await editOpened(w);
  typeIn(w, notesOf(w).querySelector('textarea'), 'My edit.');
  w.replies = { 'release-notes': { ok: false, status: 409, text: () => Promise.resolve('the state folder could not be named') } };
  act(notesOf(w), 'notes-save').click();
  await settle(); await settle(); await settle();
  assert.equal(notesOf(w).querySelector('textarea').value, 'My edit.');
  assert.match(notesOf(w).querySelector('.release-notes-check').textContent, /^Not saved: the state folder could not be named/);
});

// The phone, tablet and desktop layouts. jsdom lays nothing out, so each width's styles (cssAt) are read as computed.
test('the part has phone, tablet and desktop layouts', async () => {
  const w = page();
  await opened(w, true);
  await editOpened(w);
  const style = w.document.createElement('style');
  w.document.head.append(style);
  const at = (width) => {
    style.textContent = cssAt(width);
    const box = w.getComputedStyle(notesOf(w).querySelector('textarea')), acts = w.getComputedStyle(notesOf(w).querySelector('.release-notes-acts'));
    return { height: parseFloat(box.height), font: box.fontSize, acts: acts.flexDirection };
  };
  const phone = at(375), tablet = at(800), desktop = at(1440);
  assert.deepEqual([phone.font, phone.acts], ['16px', 'column'], 'a phone: a font no phone zooms in on, each button the width of the step');
  assert.deepEqual([tablet.acts, desktop.acts], ['row', 'row'], 'a tablet and a desktop: the buttons in a row');
  assert.ok(phone.height < tablet.height && tablet.height < desktop.height,
    `the box has fewer lines on a smaller screen: phone ${phone.height}, tablet ${tablet.height}, desktop ${desktop.height}`);
});

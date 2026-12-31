// SPDX-License-Identifier: Apache-2.0
import assert from 'node:assert/strict';
import { advance, cases, clone, full, openEvery, settle, trackOf } from './dashboard-view.helpers.mjs';
import { live, shown, snap } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);

test('Landed never says Not filed when the filing timed out', async () => {
  const data = full(), landed = data.panels.landed.data;
  landed.cards = [{ ...landed.cards[0], issue: 0, url: null, repoUrl: 'https://github.com/example/project',
    step: 'landed', sha: 'abc', body: 'Work', card: 'fix', name: 'Main is red (abc)' }];
  const w = live({ query: '?tab=overview&view=landed', open: ['landed'] }, data);
  w.replies = { control: new Promise(() => {}) };
  shown(w, 'landed').querySelector('[data-act="card-issue"]').click();
  advance(w, (w.DASH_LIMITS.default + 10) * 1000);
  await settle();
  const text = shown(w, 'landed').textContent;
  assert.match(text, /No answer from the Board/);
  assert.doesNotMatch(text, /Not filed/);
  assert.equal(shown(w, 'landed').querySelector('.row-record .board-from'), null);
});

// Bug it catches (#4644 slice 2): Landed card-issue showed a legacy "Asking the build machine…" line instead of
// Filing in the pressed button and Filed + host answer in the shared toast.
test('Landed Save a record shows Filing in the button, then Filed and host answer in the shared message', async () => {
  const data = full(), landed = data.panels.landed.data;
  landed.cards = [{ ...landed.cards[0], issue: 0, url: null, repoUrl: 'https://github.com/example/project',
    step: 'landed', sha: 'abc', body: 'Work', card: 'fix', name: 'Main is red (abc)' }];
  const w = live({ query: '?tab=overview&view=landed', open: ['landed'] }, data);
  let resolvePost;
  w.reply = new Promise((resolve) => { resolvePost = resolve; });
  const btn = shown(w, 'landed').querySelector('[data-act="card-issue"]');
  btn.click();
  assert.equal(btn.textContent, 'Filing');
  assert.ok(btn.classList.contains('is-run'));
  assert.equal(btn.disabled, true);
  assert.equal(shown(w, 'landed').querySelector('.row-record .board-from'), null);
  resolvePost(new Response('https://github.com/example/project/issues/88', { status: 200, headers: { 'Content-Type': 'text/plain; charset=utf-8' } }));
  await settle();
  await settle();
  assert.equal(btn.textContent, '✓ Filed');
  assert.ok(btn.classList.contains('is-ok'));
  const toast = w.document.querySelector('#toast-stack .toast.ok');
  assert.ok(toast);
  assert.match(toast.textContent, /Filed:.*issues\/88/);
});

test('Landed links the split parent instead of offering to file a duplicate and keeps earlier filings', () => {
  const data = full(), landed = data.panels.landed.data;
  const repoUrl = 'https://github.com/example/project';
  const card = { ...landed.cards[0], issue: 0, url: null, repoUrl, step: 'landed', sha: 'abc', body: 'Work' };
  const split = { ...card, name: 'Split part of #42' };
  landed.cards = [
    { ...split, part: { n: 2, of: 3 } },
    { ...split, card: 'filed', filed: 75, filedUrl: repoUrl + '/issues/75' },
    { ...split, card: 'offline', repoUrl: null },
    { ...card, card: 'fix', name: 'Main is red (abc)' },
  ];
  landed.count = landed.cards.length;
  const w = live({ query: '?tab=overview&view=landed', open: ['landed'] }, data);
  const [part, filed, offline, fix] = shown(w, 'landed').querySelectorAll('ul.rows > li.row');
  const name = part.querySelector('.row-main .issue');
  assert.equal(name.textContent, 'Split part of #42 (2 of 3)');
  assert.equal(name.querySelector('a').textContent, '#42');
  assert.equal(name.querySelector('a').href, repoUrl + '/issues/42');
  assert.equal(filed.querySelector('a.issue-link').textContent, 'Filed as #75');
  assert.equal(filed.querySelector('a.issue-link').href, repoUrl + '/issues/75');
  assert.equal(offline.querySelector('.row-main .issue').textContent, split.name);
  assert.equal(offline.querySelector('.row-main a.issue'), null);
  for (const row of [part, filed, offline]) assert.equal(row.querySelector('[data-act="card-issue"]'), null);
  const save = fix.querySelector('[data-act="card-issue"]');
  assert.ok(save);
  assert.equal(save.textContent, 'Save a record on GitHub');
  assert.equal(fix.querySelector('.row-record-help').textContent,
    "Makes a closed issue with this card's text and commit, so you can find it on GitHub later. It does not start new work.");
});

test('Landed today keeps notes and rollout visible and preserves diagnostics, card text and focus when push finishes', () => {
  const data = full(), { cards } = data.panels.landed.data, card = cards[0];
  const notes = { status: 'ok', built: ['Adds <search>.', 'Shows results.'], decisions: [{ kind: 'Default', text: 'Search all cards.' }] };
  Object.assign(card, {
    issue: 0, body: 'Find **cards**', pushed: false, releaseNotes: notes,
    reviews: 1, rounds: data.panels.belt3d.data.landed[0].reviews.slice(0, 1),
    doneWhen: { items: 2, met: 2, failed: [] },
    track: trackOf('+++++>', '', { records: [{ name: 'landing', state: 'done', sec: 60, at: card.time }] }),
  });
  Object.assign(data.panels.board.data.landed[0], { issue: 0, doneWhen: card.doneWhen });
  cards.push({ ...card, card: 'plain', releaseNotes: { ...notes, decisions: [] } },
    { ...card, card: 'failed', releaseNotes: { status: 'failed', reason: 'The model timed out.' } },
    { ...card, card: 'bad', releaseNotes: {} });
  data.panels.landed.data.count = cards.length;
  const w = live({ query: '?tab=overview&view=landed', open: ['landed'] }, data);
  const panel = shown(w, 'landed');
  const rows = () => panel.querySelectorAll('ul.rows > li.row');
  const [row, , plain, failed, bad] = rows();
  const built = () => row.querySelector('.row-meta + .landed-notes > .landed-built');
  assert.equal(built().querySelector('.landed-notes-label').textContent, 'What it built');
  assert.deepEqual(Array.from(built().querySelectorAll('li'), (li) => li.textContent), notes.built);
  const decisions = built().nextElementSibling;
  assert.equal(decisions.querySelector('.landed-notes-label').textContent, 'Decisions & other changes');
  assert.equal(decisions.querySelector('.landed-dec-tag').textContent, 'Default');
  assert.equal(decisions.querySelector('li').textContent, 'Default Search all cards.');
  assert.ok(plain.querySelector('.landed-built'));
  assert.equal(plain.querySelector('.landed-decisions'), null);
  assert.match(failed.querySelector(':scope > .landed-notes-failed').textContent, /Release notes not written.*The model timed out/);
  assert.match(bad.querySelector('.landed-notes-failed').textContent, /Release notes data could not be read/);
  const details = row.querySelector('details.landed-build-details'), record = row.querySelector('.row-record > details.row-body');
  assert.equal(details.open, false);
  assert.match(details.firstChild.textContent, /^Build details/);
  const rollout = details.previousElementSibling;
  assert.ok(rollout.matches('.landed-rollout'));
  assert.equal(rollout.querySelector('strong').textContent, '⚠ Before deploy · Rollout action');
  assert.equal(rollout.querySelector('code').textContent, card.rollout[0].place);
  assert.deepEqual([...rollout.querySelectorAll('.landed-rollout-row')].map((r) => [...r.children].map((x) => x.textContent)),
    [['Action', card.rollout[0].action], ['Without it', card.rollout[0].fails]]);
  assert.match(row.querySelector('.row-main').textContent, /In this push/);
  details.firstChild.click();
  assert.ok(details.open);
  assert.ok(details.querySelector('.reviews > li'));
  assert.match(details.textContent, /1 became a follow-up/);
  assert.match(details.querySelector('.board-foot .board-donewhen').textContent, /2 of 2 met/);
  const track = details.querySelector('details.track-detail');
  openEvery(w, track);
  assert.ok(track.querySelector('.timeline'));
  assert.equal(record.firstChild.textContent, 'Card text');
  record.firstChild.click();
  assert.equal(record.querySelector('strong').textContent, 'cards');
  const focus = track.firstChild;
  focus.focus();
  const updated = clone(data);
  Object.assign(updated.panels.landed.data.cards[0], {
    pushed: true, releaseNotes: { ...notes, built: ['Searches by title.'], decisions: [] },
  });
  snap(w, updated);
  assert.equal(rows()[0], row);
  assert.equal(built().querySelector('li').textContent, 'Searches by title.');
  assert.equal(row.querySelector('.landed-decisions'), null);
  assert.match(row.querySelector('.row-main').textContent, /Landed and pushed/);
  assert.equal(details.previousElementSibling.querySelector('.landed-rollout-row span').textContent, card.rollout[0].action);
  for (const fold of [details, track, record]) assert.ok(fold.isConnected && fold.open);
  assert.equal(w.document.activeElement, focus);
});

// Bug it catches (E7): switching views on the same tab hid #panel-landed with [data-ct-off], suppressing the
// running toast and leaving Show unable to return to Landed Today.
test('Landed card-issue shows running toast on same-tab view switch and Show returns to Landed Today', async () => {
  const data = full(), landed = data.panels.landed.data;
  landed.cards = [{ ...landed.cards[0], issue: 0, url: null, repoUrl: 'https://github.com/example/project',
    step: 'landed', sha: 'abc', body: 'Work', card: 'fix', name: 'Main is red (abc)' }];
  const w = live({ query: '?tab=overview&view=landed', open: ['landed'] }, data);
  let resolvePost;
  w.reply = new Promise((resolve) => { resolvePost = resolve; });
  const btn = shown(w, 'landed').querySelector('[data-act="card-issue"]');
  btn.click();
  assert.equal(w.document.querySelector('#toast-stack .toast.run'), null);
  w.CT_OVERLAYS.go('live', 'active');
  await settle();
  assert.ok(w.document.getElementById('panel-landed').hasAttribute('data-ct-off'));
  const toast = w.document.querySelector('#toast-stack .toast.run');
  assert.ok(toast, 'running toast shown when Landed is hidden under data-ct-off');
  const showBtn = [...toast.querySelectorAll('button')].find((b) => b.textContent === 'Show');
  assert.ok(showBtn);
  showBtn.click();
  await settle();
  assert.equal(w.document.documentElement.dataset.ctSub, 'landed');
  assert.equal(w.document.getElementById('panel-landed').hasAttribute('data-ct-off'), false);
  resolvePost(new Response('https://github.com/example/project/issues/88', { status: 200, headers: { 'Content-Type': 'text/plain; charset=utf-8' } }));
  await settle();
  await settle();
});
